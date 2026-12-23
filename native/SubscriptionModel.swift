import Foundation

// Synchronous pipe I/O stays off the UI actor. Only plain data crosses back.
private actor ProviderSession {
  private var codex: CodexThread?
  private var claude: AgentPipe?

  func prepare() throws {
    guard codex == nil else { return }
    let client = try CodexThread()
    try client.start()
    codex = client
  }

  func turn(_ provider: ScreenProvider, text: String, image: String?) throws -> Data {
    if provider == .chatgpt {
      try prepare()
      return try codex!.turn(text, image: image)
    }
    if claude == nil { claude = try ClaudeBridge.connect() }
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

  // Claude Code is still waiting for the result of its last step.
  func finish() {
    let done = "Every line worked, and the user has your answer. " + ClaudeBridge.farewell
    try? claude?.send(["finished": true, "content": [["type": "text", "text": done]]])
    claude = nil
  }
}

@MainActor
final class SubscriptionModel: ScreenModel {
  let reviewsActions: Bool
  private let provider: ScreenProvider
  private var session = ProviderSession()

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

  nonisolated static let instructions =
    ScreenAgent.instructions + """


      # Steps
      Work only through Cueglide, without files or shell commands. Every reply is a list of
      steps. A step has an action, and text, x, y and dy. Use zero for unused numbers and an
      empty string for unused text.
      - controls: work the numbered controls. In text, write one line for each:
      \(ControlStep.help)
      - open_url: text is a full https address. open_app: text is the app's name.
      - read: get all the text of the front window.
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
  nonisolated static var schema: AgentJSON {
    let integer = ["type": "integer"]
    let step: AgentJSON = [
      "type": "object", "additionalProperties": false,
      "properties": [
        "action": [
          "type": "string",
          "enum": [
            "controls", "open_url", "open_app", "read", "confirm", "click", "double_click", "drag",
            "fill", "type", "keypress", "move", "scroll", "wait", "finish",
          ],
        ],
        "text": ["type": "string"], "x": integer, "y": integer, "dy": integer,
      ] as AgentJSON, "required": ["action", "text", "x", "y", "dy"],
    ]
    let sequence: AgentJSON = ["type": "array", "items": step, "minItems": 1, "maxItems": 4]
    return [
      "type": "object", "additionalProperties": false, "properties": ["steps": sequence],
      "required": ["steps"],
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
  private static func stroke(from start: CGPoint, through text: String) -> [CGPoint]? {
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

  static func decode(_ data: Data) throws -> ScreenReply {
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
    var actions: [ScreenAction?] = []
    for p in steps {
      guard steps.count == 1 || ["click", "fill"].contains(p.action),
        (0...65535).contains(p.x), (0...65535).contains(p.y),
        (-2400...2400).contains(p.dy), p.text.utf8.count <= 1500
      else { throw bad }
      let at = CGPoint(x: p.x, y: p.y)
      let action: ScreenAction
      switch p.action {
      case "finish" where !p.text.isEmpty && calls.isEmpty: return ScreenReply(text: p.text)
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

  func respond(_ input: [AgentJSON]) async throws -> ScreenReply {
    let (text, image) = Self.unpack(input)
    let data = try await session.turn(provider, text: text, image: image)
    return try Self.decode(data)
  }
}
