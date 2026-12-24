import Foundation

// Synchronous pipe I/O stays off the UI actor. Only plain data crosses back.
actor ProviderSession {
  private let topic: CodexClient.Topic
  private var codex: CodexClient?
  private var claude: AgentPipe?

  init(_ topic: CodexClient.Topic = .screen) { self.topic = topic }

  func prepare() throws {
    guard codex == nil else { return }
    var client = try CodexClient(topic)
    do { try client.start() } catch is CodexClient.Outdated {
      client = try CodexClient(topic, isOld: true)
      do { try client.start() } catch is CodexClient.Outdated {
        throw TaskFailure("Codex didn’t start. Update the Codex CLI.")
      }
    }
    codex = client
  }

  func turn(
    _ provider: ScreenProvider, text: String, image: String?, stopper: Stopper,
    drafting: @escaping @Sendable (String) -> Void = { _ in }
  ) throws -> Data {
    if provider == .chatgpt {
      if let codex, !codex.process.isRunning {
        self.codex = nil
        throw ConversationLost()
      }
      try prepare()
      return try codex!.turn(topic, text, image: image, stopper: stopper, drafting: drafting)
    }
    if claude == nil { claude = try ClaudeBridge.take() ?? ClaudeBridge.connect() }
    let pipe = claude!
    pipe.deadline = Date().addingTimeInterval(90)
    var content: [AgentJSON] = [["type": "text", "text": text]]
    if let image, let comma = image.firstIndex(of: ",") {
      content.append([
        "type": "image", "mimeType": "image/jpeg",
        "data": String(image[image.index(after: comma)...]),
      ])
    }
    try pipe.send(["content": content])
    let reply = try pipe.read()
    if SubscriptionModel.finished(reply) { claude = nil }
    return try JSONSerialization.data(withJSONObject: reply)
  }

  // Codex keeps a second conversation for these. Claude Code answers in the
  // one it has, and its next reply waits for the picture if it needs one.
  func answer(_ provider: ScreenProvider, _ question: String, stopper: Stopper) throws -> String? {
    if provider == .claude {
      let text = "developer: \(Lookup.withoutPicture)\n\(question)"
      let reply = try SubscriptionModel.decode(
        turn(provider, text: text, image: nil, stopper: stopper))
      return reply.calls.isEmpty ? reply.text : nil
    }
    try prepare()
    guard let codex, codex.canSearch else { return nil }
    let answer = try codex.turn(.web, question, stopper: stopper)
    return Lookup.answer(in: String(decoding: answer, as: UTF8.self))
  }

  // Claude Code is still waiting for the result of its last step.
  func finish() {
    let done = "Every line worked, and the user has your answer. " + ClaudeBridge.farewell
    try? claude?.send(["finished": true, "content": [["type": "text", "text": done]]])
    claude = nil
  }

  // Claude Code still waits for the result of its last step. Whoever goes on
  // with the request answers it there.
  func handOver() {
    if let claude { ClaudeBridge.leave(claude) }
    claude = nil
  }
}

@MainActor
final class SubscriptionModel: ScreenModel {
  let reviewsActions: Bool
  private let provider: ScreenProvider
  private var session = ProviderSession()
  private var stopper = Stopper()

  init(_ provider: ScreenProvider, carefully: Bool = false) throws {
    guard [.chatgpt, .claude].contains(provider) else {
      throw TaskFailure("Choose a subscription provider.")
    }
    self.provider = provider
    reviewsActions = carefully
  }

  func warm() {
    guard provider == .chatgpt else { return }
    // No transcript or image is sent during setup. The actor serializes
    // preparation with the first real turn.
    Task { [session] in try? await session.prepare() }
  }
  func close() { session = ProviderSession() }
  func finish() {
    guard provider == .claude else { return }
    Task { [session] in await session.finish() }
  }
  // Claude Code can't be stopped halfway. Its reply is dropped when it comes.
  func interrupt() { stopper.stop() }
  var survivesInterrupts: Bool { provider == .chatgpt }
  func answer(_ question: String, about: String) async throws -> String? {
    stopper = Stopper()
    return try await session.answer(
      provider, "developer: \(about)\nuser: \(question)", stopper: stopper)
  }

  nonisolated static let instructions =
    ScreenAgent.instructions + """


      # Steps
      Work only through Cueglide, without files or shell commands. The one other tool you may use
      is a web search. Every reply is a list of steps. A step has an action, and text, x, y and
      dy. Use zero for unused numbers and an empty string for unused text.
      - controls: carry out a plan. In text, write one of these on each line:
      \(ControlStep.help)
      - open_url: text is a full https address. open_app: text is the app's name. read: get all the
      text of the front window. In a plan, use its open and read lines instead.
      - confirm: text is the exact step and its effect. Put it right before that one step.
      - click, double_click, move: at x,y in the picture.
      - fill: click an empty field at x,y and type text in it. type: type text at the cursor.
      - keypress: text has the keys, such as CMD+L.
      - scroll: at x,y by dy pixels, positive for down.
      - drag: hold the left button from x,y through the points in text, such as
      "210,140 225,150 240,145". At most 127 points and 4096 pixels in all, inside one window. Draw
      with long continuous lines, look at the result, then add the details.
      - wait: look again in a moment.
      - finish: text is your answer to the user. Always end with it, or with a say line.
      Give one step in each reply. Only click and fill can go together, up to 4 of them, when all
      their targets are in the picture now. A button that changes the view comes last.
      """
  // Claude Code gets one description for every kind of task.
  nonisolated static let toolInstructions =
    instructions + """

      - subject, photo, skip: only for a drawing in the browser. The messages about one say so. Then
      go by them, and not by the rules above.
      """

  // For the last reply of a conversation that has become too long.
  nonisolated static let farewell = """
    developer: This conversation has become long, so a new one takes over after this reply. It gets \
    the user's words, a list of the steps so far and a new picture. Give your next step as usual. \
    In summary, write down whatever else it needs for the request, in at most 200 words: names, \
    numbers and addresses you found, what you decided and what is left to do. Leave it empty if \
    there is nothing.
    """
  nonisolated static func notes(in reply: Data) -> String {
    let reply = (try? JSONSerialization.jsonObject(with: reply)) as? AgentJSON
    return String((reply?["summary"] as? String ?? "").prefix(4000))
  }

  // Without a topic it has the steps of all of them.
  nonisolated static func schema(for topic: CodexClient.Topic?, isLast: Bool = false) -> AgentJSON {
    let drawing = ["subject", "photo", "skip"]
    let screen = [
      "controls", "open_url", "open_app", "read", "confirm", "click", "double_click", "drag",
      "fill", "type", "keypress", "move", "scroll", "wait", "finish",
    ]
    let actions =
      topic == .drawing ? ["drag", "finish"] + drawing : topic == nil ? screen + drawing : screen
    let integer = ["type": "integer"]
    let step: AgentJSON = [
      "type": "object", "additionalProperties": false,
      "properties": [
        "action": ["type": "string", "enum": actions] as AgentJSON,
        "text": ["type": "string"], "x": integer, "y": integer, "dy": integer,
      ] as AgentJSON, "required": ["action", "text", "x", "y", "dy"],
    ]
    var parts: AgentJSON = [
      "steps": ["type": "array", "items": step, "minItems": 1, "maxItems": 4] as AgentJSON
    ]
    // The model writes this after the steps, so that a plan can start early.
    if isLast { parts["summary"] = ["type": "string"] }
    return [
      "type": "object", "additionalProperties": false, "properties": parts,
      "required": parts.keys.sorted(),
    ]
  }

  nonisolated static func finished(_ value: AgentJSON) -> Bool {
    guard let steps = value["steps"] as? [AgentJSON], steps.count == 1 else { return false }
    return steps[0]["action"] as? String == "finish"
  }

  // Do not forward the Responses API envelope or duplicate image data in text.
  static func unpack(_ input: [AgentJSON]) -> (String, String?) {
    var lines: [String] = []
    var image: String?
    func add(_ text: String, from role: String) {
      // What comes from the screen must not look like something the user said.
      let isScreen = text.hasPrefix("<controls") || text.hasPrefix("<text")
      lines.append(isScreen ? text : "\(role): \(text)")
    }
    for item in input {
      let role = item["role"] as? String ?? "result"
      let parts = item["content"] as? [AgentJSON] ?? item["output"] as? [AgentJSON] ?? []
      if let text = item["content"] as? String ?? item["output"] as? String {
        add(text, from: role)
      }
      for part in parts {
        if let text = part["text"] as? String { add(text, from: role) }
        if let url = part["image_url"] as? String { image = url }
      }
      if let output = item["output"] as? AgentJSON, let url = output["image_url"] as? String {
        image = url
        lines.append("result: The picture shows the screen after the last step.")
      }
    }
    return (lines.joined(separator: "\n"), image)
  }

  struct Proposal: Codable {
    let action: String
    let text: String
    let x: Int
    let y: Int
    let dy: Int
  }

  struct Plan: Codable { let steps: [Proposal] }

  // Keep the wire format shared by Codex and MCP. Parse only unsigned pixel
  // pairs, with a bounded cost even for a path that doubles back on itself.
  nonisolated static func stroke(from start: CGPoint, through text: String) -> [CGPoint]? {
    let pairs = text.split(separator: " ")
    guard (1...127).contains(pairs.count) else { return nil }
    var points = [start]
    var last = start
    var length: CGFloat = 0
    for pair in pairs {
      let xy = pair.split(separator: ",", omittingEmptySubsequences: false)
      guard xy.count == 2, xy.allSatisfy({ $0.utf8.allSatisfy { (48...57).contains($0) } }),
        let x = UInt16(xy[0]), let y = UInt16(xy[1])
      else { return nil }
      let point = CGPoint(x: Int(x), y: Int(y))
      length += hypot(point.x - last.x, point.y - last.y)
      guard length <= 4096 else { return nil }
      points.append(point)
      last = point
    }
    // A closed outline is valid, a click disguised as a drag is not.
    return points.contains { hypot($0.x - start.x, $0.y - start.y) >= 4 } ? points : nil
  }

  nonisolated static func decode(_ data: Data) throws -> ScreenReply {
    let bad = TaskFailure("The provider returned an unsupported step. Stopped.")
    guard var steps = (try? JSONDecoder().decode(Plan.self, from: data))?.steps,
      (1...4).contains(steps.count)
    else { throw bad }
    func tool(_ name: String, _ arguments: AgentJSON) -> ScreenReply.Call {
      .tool(id: UUID().uuidString, name: name, arguments: arguments)
    }
    // A question belongs to the one step after it.
    var calls: [ScreenReply.Call] = []
    if steps.count == 2, steps[0].action == "confirm", !steps[0].text.isEmpty {
      calls = [tool("confirm", ["step": steps.removeFirst().text])]
    }
    if steps.count == 1, let step = steps.first, step.text.utf8.count <= 12_000 {
      let key: String? =
        switch step.action {
        case "controls": "steps"
        case "open_url": "url"
        case "open_app": "name"
        case "confirm": "step"
        default: nil
        }
      if step.action == "read" { return ScreenReply(calls: calls + [tool("read", [:])]) }
      if let key {
        guard !step.text.isEmpty else { throw bad }
        return ScreenReply(calls: calls + [tool(step.action, [key: step.text])])
      }
    }
    // Links to its sources make an answer longer than any other step.
    if calls.isEmpty, steps.count == 1, let step = steps.first, step.action == "finish",
      !step.text.isEmpty, step.text.utf8.count <= 6000
    {
      return ScreenReply(text: step.text)
    }
    var actions: [ScreenAction?] = []
    for p in steps {
      guard steps.count == 1 || ["click", "fill"].contains(p.action),
        (0...65535).contains(p.x), (0...65535).contains(p.y),
        (-2400...2400).contains(p.dy), p.text.utf8.count <= 1500
      else { throw bad }
      let at = CGPoint(x: p.x, y: p.y)
      let action: ScreenAction
      switch p.action {
      case "click": action = .click(.left, at, [])
      case "double_click": action = .doubleClick(at, [])
      case "drag":
        guard p.dy == 0, let path = stroke(from: at, through: p.text) else { throw bad }
        action = .drag(path, [])
      case "move": action = .move(at)
      case "scroll" where p.dy != 0: action = .scroll(at, 0, CGFloat(p.dy), [])
      case "type", "fill":
        guard !p.text.isEmpty, !p.text.contains(where: { $0.isNewline }),
          !p.text.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
        else { throw bad }
        if p.action == "fill" { actions.append(.click(.left, at, [])) }
        action = .type(p.text)
      case "keypress":
        let keys = p.text.split(separator: "+").map(String.init)
        guard (1...5).contains(keys.count), keys.allSatisfy({ !$0.isEmpty && $0.count <= 16 })
        else {
          throw bad
        }
        action = .press(keys)
      case "wait": action = .wait
      default: throw bad
      }
      actions.append(action)
    }
    calls.append(.computer(id: UUID().uuidString, actions: actions, checks: []))
    return ScreenReply(calls: calls)
  }

  // Claude Code sends each step in one piece, so it has nothing to say meanwhile.
  func respond(_ input: [AgentJSON], drafting: @escaping @MainActor (String) -> Void) async throws
    -> ScreenReply
  {
    let (text, image) = Self.unpack(input)
    stopper = Stopper()
    let data = try await session.turn(provider, text: text, image: image, stopper: stopper) {
      lines in
      DispatchQueue.main.async { MainActor.assumeIsolated { drafting(lines) } }
    }
    return try Self.decode(data)
  }
}
