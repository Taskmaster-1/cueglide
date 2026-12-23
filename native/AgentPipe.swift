import Foundation

typealias AgentJSON = [String: Any]

// Providers use newline framing, Chromium uses NUL. Keep pictures off the
// command line and filesystem. Bound both directions, including stalled writes.
final class AgentPipe {
  let input: FileHandle
  let output: FileHandle
  private var buffer = Data()
  private let delimiter: UInt8
  private let limit = 24 << 20
  private let lost = TaskFailure("The provider disconnected or timed out. Start a new session.")
  var deadline = Date().addingTimeInterval(90)

  init(_ input: FileHandle, _ output: FileHandle, delimiter: UInt8 = 10) {
    self.delimiter = delimiter
    self.input = input
    self.output = output
    for handle in [input, output] {
      let fd = handle.fileDescriptor
      _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
      _ = fcntl(fd, F_SETNOSIGPIPE, 1)
    }
  }

  private func wait(_ fd: Int32, _ events: Int32) throws {
    var p = pollfd(fd: fd, events: Int16(events), revents: 0)
    let remaining = deadline.timeIntervalSinceNow
    guard remaining > 0, poll(&p, 1, Int32(remaining * 1000)) > 0,
      p.revents & p.events != 0
    else { throw lost }
  }

  func send(_ value: AgentJSON) throws {
    // In a fixed order, because the model writes the parts of a step in the order
    // of the schema. A plan can only start early if “action” comes first.
    var data = try JSONSerialization.data(
      withJSONObject: value, options: [.withoutEscapingSlashes, .sortedKeys])
    guard data.count <= limit else { throw TaskFailure("Screen image is too large.") }
    data.append(delimiter)
    let fd = output.fileDescriptor
    try data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
      var offset = 0
      while offset < bytes.count {
        try wait(fd, POLLOUT)
        let n = Darwin.write(fd, bytes.baseAddress! + offset, bytes.count - offset)
        if n < 0 && (errno == EAGAIN || errno == EINTR) { continue }
        guard n > 0 else { throw lost }
        offset += n
      }
    }
  }

  func read() throws -> AgentJSON {
    let fd = input.fileDescriptor
    var block = [UInt8](repeating: 0, count: 65536)
    var scanned = buffer.startIndex
    while true {
      if let end = buffer[scanned...].firstIndex(of: delimiter) {
        let data = buffer[..<end]
        buffer.removeSubrange(...end)
        guard let object = try JSONSerialization.jsonObject(with: data) as? AgentJSON else {
          throw lost
        }
        return object
      }
      scanned = buffer.endIndex
      try wait(fd, POLLIN)
      let n = Darwin.read(fd, &block, block.count)
      if n < 0 && (errno == EAGAIN || errno == EINTR) { continue }
      guard n > 0, buffer.count + n <= limit else { throw lost }
      buffer.append(contentsOf: block.prefix(n))
    }
  }
}

// Stops one reply that is still being written. The user can speak at any
// moment, while another thread waits for that reply.
final class Stopper: @unchecked Sendable {
  private let lock = NSLock()
  private var stopped = false
  private var action: (() -> Void)?
  var isStopped: Bool { lock.withLock { stopped } }

  func stop() {
    lock.withLock {
      stopped = true
      action?()
      action = nil
    }
  }

  // How to stop it, once there is something to stop.
  func arm(_ action: @escaping () -> Void) {
    lock.withLock { if stopped { action() } else { self.action = action } }
  }

  // Waits for an action that is under way, so nothing else is sent meanwhile.
  func disarm() { lock.withLock { action = nil } }
}

// One Codex per helper, with a conversation about the screen and another for
// web lookups. A drawing in the browser gets a Codex of its own. The installed
// Codex owns sign-in and token refresh. Only final structured messages can
// propose native actions.
final class CodexClient {
  enum Topic { case screen, web, drawing }

  // The quickest model that understands pictures.
  private static let model = "gpt-6.1-terra"
  let process = Process()
  let pipe: AgentPipe
  private let main: Topic
  private var nextID = 0
  private var replies: [Int: AgentJSON] = [:]
  private var threads: [Topic: String] = [:]
  // Nil when this account or client can't use that model. Then the user's own
  // Codex settings choose one, and nothing is looked up on the web.
  private var speed: String?
  var canSearch: Bool { threads[.web] != nil }

  init(_ main: Topic = .screen) throws {
    self.main = main
    guard let codex = ScreenProvider.codex else {
      throw TaskFailure("Install the Codex CLI and sign in with ChatGPT.")
    }
    let writer = Pipe()
    let reader = Pipe()
    process.executableURL = codex
    process.arguments =
      [
        "app-server", "--listen", "stdio://", "-c", "model_provider=\"openai\"",
        "-c", "forced_login_method=\"chatgpt\"", "-c", "web_search=\"disabled\"", "-c",
        "mcp_servers={}",
        "-c", "history.persistence=\"none\"",
      ]
      + [
        "shell_tool", "unified_exec", "apps", "plugins", "computer_use", "multi_agent",
        "multi_agent_v2", "hooks", "memories", "skill_mcp_dependency_install",
      ].flatMap { ["--disable", $0] }
    process.currentDirectoryURL = FileManager.default.temporaryDirectory
    var env = ProcessInfo.processInfo.environment
    for key in [
      "OPENAI_API_KEY", "CODEX_API_KEY", "OPENAI_BASE_URL", "ANTHROPIC_API_KEY",
      "CODEX_THREAD_ID", "CODEX_INTERNAL_ORIGINATOR_OVERRIDE",
    ] { env[key] = nil }
    process.environment = env
    process.standardInput = writer
    process.standardOutput = reader
    process.standardError = FileHandle.nullDevice
    try process.run()
    pipe = AgentPipe(reader.fileHandleForReading, writer.fileHandleForWriting)
  }

  deinit {
    try? pipe.output.close()
    if process.isRunning { process.terminate() }
  }

  private func receive() throws -> AgentJSON {
    let value = try pipe.read()
    if value["method"] != nil && value["id"] != nil {
      throw TaskFailure("Codex requested a separate tool or permission. Stopped.")
    }
    return value
  }

  private func send(_ method: String, _ params: AgentJSON) throws -> Int {
    nextID += 1
    try pipe.send(["id": nextID, "method": method, "params": params])
    return nextID
  }

  // Several requests can be on their way at once. Nil if this one was refused.
  private func result(of id: Int) throws -> AgentJSON? {
    while replies[id] == nil {
      let value = try receive()
      if let id = value["id"] as? Int { replies[id] = value }
    }
    return replies.removeValue(forKey: id)?["result"] as? AgentJSON
  }

  func start() throws {
    let hello = try send(
      "initialize", ["clientInfo": ["name": "cueglide", "title": "Cueglide", "version": "0.1.0"]])
    guard try result(of: hello) != nil else {
      throw TaskFailure("Codex didn’t start. Update the Codex CLI.")
    }
    try pipe.send(["method": "initialized"])
    let account = try send("account/read", ["refreshToken": false])
    let models = try send("model/list", ["limit": 100])
    let user = try result(of: account)?["account"] as? AgentJSON
    guard user?["type"] as? String == "chatgpt" else {
      throw TaskFailure("Run codex login and sign in with ChatGPT. No screen image was sent.")
    }
    let list = try result(of: models)?["data"] as? [AgentJSON] ?? []
    if let model = list.first(where: { $0["model"] as? String == Self.model }) {
      let speeds = (model["serviceTiers"] as? [AgentJSON] ?? []).map { $0["id"] as? String }
      let isFast = speeds.contains("priority") && !ScreenOption.standardSpeed.isOn
      speed = isFast ? "priority" : "default"
    }
    try open()
  }

  // Every conversation starts empty.
  private func open() throws {
    threads = [:]
    let topics = speed == nil || main == .drawing ? [main] : [main, .web]
    let started = try topics.map { topic in
      let rules =
        switch topic {
        case .screen: SubscriptionModel.instructions
        case .web: Lookup.instructions
        case .drawing: BrowserDrawing.instructions
        }
      var params: AgentJSON = [
        "ephemeral": true, "sandbox": "read-only", "approvalPolicy": "never",
        "modelProvider": "openai", "cwd": process.currentDirectoryURL!.path,
        "baseInstructions": rules,
      ]
      if let speed {
        params["model"] = Self.model
        params["serviceTier"] = speed
        // Text on the screen could try to steer a search, so that one only
        // reaches pages that are in the search index.
        let search: [Topic: String] = [.screen: "indexed", .web: "live"]
        params["config"] = ["web_search": search[topic] ?? "disabled"]
      }
      return (topic, try send("thread/start", params))
    }
    for (topic, id) in started {
      guard let reply = try result(of: id), reply["modelProvider"] as? String == "openai" else {
        continue
      }
      threads[topic] = (reply["thread"] as? AgentJSON)?["id"] as? String
    }
    guard threads[main] == nil else { return }
    guard speed != nil else { throw TaskFailure("Couldn’t start an OpenAI thread in Codex.") }
    speed = nil
    try open()
  }

  // Why Codex gave up, or a fresh start if that can help.
  private func failure(_ turn: AgentJSON?) throws -> Error {
    let info = (turn?["error"] as? AgentJSON)?["codexErrorInfo"]
    let detail = (info as? AgentJSON)?.first
    let status = (detail?.value as? AgentJSON)?["httpStatusCode"] as? Int
    let kind = info as? String ?? detail?.key ?? "other"
    if status == 429 || ["usageLimitExceeded", "rateLimitExceeded"].contains(kind) {
      return TaskFailure("Your ChatGPT plan has reached its limit for now. Try again later.")
    }
    if status == 401 || kind == "unauthorized" {
      return TaskFailure("Your ChatGPT sign-in has ended. Run codex login, then try again.")
    }
    if speed != nil, ["modelNotFound", "badRequest", "other"].contains(kind) {
      speed = nil
    } else if kind != "contextWindowExceeded" {
      return TaskFailure("Codex did not finish. Check your ChatGPT usage limits and connection.")
    }
    try open()
    return ConversationLost()
  }

  func turn(
    _ topic: Topic, _ text: String, image: String? = nil, stopper: Stopper,
    drafting: (String) -> Void = { _ in }
  ) throws -> Data {
    pipe.deadline = Date().addingTimeInterval(topic == .web ? 45 : 90)
    guard let thread = threads[topic] else { throw ConversationLost() }
    var inputs: [AgentJSON] = [["type": "text", "text": text]]
    if let image { inputs.append(["type": "image", "url": image, "detail": "original"]) }
    var params: AgentJSON = ["threadId": thread, "input": inputs, "effort": "low"]
    if topic != .web { params["outputSchema"] = SubscriptionModel.schema(for: topic) }
    let started = try result(of: send("turn/start", params))?["turn"] as? AgentJSON
    guard let id = started?["id"] as? String else { throw try failure(started) }
    stopper.arm { [pipe] in
      // The reply to this is of no interest, so it has no number.
      try? pipe.send([
        "id": "stop", "method": "turn/interrupt", "params": ["threadId": thread, "turnId": id],
      ])
    }
    defer { stopper.disarm() }
    var answer: String?
    // The last message counts. Codex may say of an earlier one that it isn’t it.
    var asides: Set<String> = []
    var draft = (item: "", reply: ReplyDraft())
    do {
      while true {
        let event = try receive()
        guard let params = event["params"] as? AgentJSON,
          params["threadId"] as? String == thread
        else { continue }
        switch event["method"] as? String {
        case "item/started":
          if params["turnId"] as? String == id, let item = params["item"] as? AgentJSON,
            let name = item["id"] as? String, let phase = item["phase"] as? String,
            phase != "final_answer"
          {
            asides.insert(name)
          }
        case "item/agentMessage/delta":
          guard params["turnId"] as? String == id, let item = params["itemId"] as? String,
            !asides.contains(item), let part = params["delta"] as? String
          else { continue }
          if draft.item != item { draft = (item, ReplyDraft()) }
          if let lines = draft.reply.add(part) { drafting(lines) }
        case "item/completed":
          if params["turnId"] as? String == id, let item = params["item"] as? AgentJSON,
            item["type"] as? String == "agentMessage"
          {
            answer = item["text"] as? String
          }
        case "turn/completed":
          guard let completed = params["turn"] as? AgentJSON, completed["id"] as? String == id
          else { continue }
          if completed["status"] as? String == "interrupted", stopper.isStopped {
            throw Interrupted(isRemembered: true)
          }
          guard completed["status"] as? String == "completed", let answer else {
            throw try failure(completed)
          }
          return Data(answer.utf8)
        default: continue
        }
      }
    } catch let late as TaskFailure where topic == .web && pipe.deadline < .now {
      // The screen's own conversation goes on without it.
      pipe.deadline = Date().addingTimeInterval(2)
      _ = try? send("turn/interrupt", ["threadId": thread, "turnId": id])
      throw late
    }
  }
}
