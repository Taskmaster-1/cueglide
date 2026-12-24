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
    var data = try JSONSerialization.data(withJSONObject: value, options: .withoutEscapingSlashes)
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

// One ephemeral thread per helper. The installed Codex owns sign-in and
// token refresh. Only final structured messages can propose native actions.
final class CodexThread {
  let process = Process()
  let pipe: AgentPipe
  private var nextID = 0
  private var thread = ""

  init() throws {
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

  private func call(_ method: String, _ params: AgentJSON) throws -> AgentJSON {
    nextID += 1
    try pipe.send(["id": nextID, "method": method, "params": params])
    while true {
      let value = try receive()
      guard value["id"] as? Int == nextID else { continue }
      guard let result = value["result"] as? AgentJSON else {
        throw TaskFailure(
          "Codex couldn’t complete \(method). Check your CLI version and ChatGPT sign-in.")
      }
      return result
    }
  }

  func start(drawing: Bool = false) throws {
    _ = try call(
      "initialize", ["clientInfo": ["name": "cueglide", "title": "Cueglide", "version": "0.1.0"]])
    try pipe.send(["method": "initialized"])
    let account = try call("account/read", ["refreshToken": false])["account"] as? AgentJSON
    guard account?["type"] as? String == "chatgpt" else {
      throw TaskFailure("Run codex login and sign in with ChatGPT. No screen image was sent.")
    }
    let result = try call(
      "thread/start",
      [
        "ephemeral": true, "sandbox": "read-only", "approvalPolicy": "never",
        "modelProvider": "openai",
        "baseInstructions": drawing ? BrowserDrawing.instructions : SubscriptionModel.instructions,
        "cwd": process.currentDirectoryURL!.path,
      ])
    guard result["modelProvider"] as? String == "openai",
      let info = result["thread"] as? AgentJSON, let id = info["id"] as? String
    else {
      throw TaskFailure("Couldn’t start an OpenAI thread in Codex.")
    }
    thread = id
  }

  func turn(_ text: String, image: String?) throws -> Data {
    pipe.deadline = Date().addingTimeInterval(90)
    var inputs: [AgentJSON] = [["type": "text", "text": text]]
    if let image { inputs.append(["type": "image", "url": image, "detail": "original"]) }
    let result = try call(
      "turn/start",
      [
        "threadId": thread, "input": inputs,
        "outputSchema": SubscriptionModel.schema, "effort": "low",
      ])
    guard let turn = result["turn"] as? AgentJSON, let id = turn["id"] as? String else {
      throw TaskFailure("Codex did not start the screen task.")
    }
    var answer: String?
    while true {
      let event = try receive()
      guard let params = event["params"] as? AgentJSON,
        params["threadId"] as? String == thread
      else { continue }
      switch event["method"] as? String {
      case "item/completed":
        if params["turnId"] as? String == id, let item = params["item"] as? AgentJSON,
          item["type"] as? String == "agentMessage"
        {
          answer = item["text"] as? String
        }
      case "turn/completed":
        guard let completed = params["turn"] as? AgentJSON, completed["id"] as? String == id else {
          continue
        }
        guard completed["status"] as? String == "completed", let answer else {
          throw TaskFailure("Codex did not finish. Check your ChatGPT usage limits and connection.")
        }
        return Data(answer.utf8)
      default: continue
      }
    }
  }
}
