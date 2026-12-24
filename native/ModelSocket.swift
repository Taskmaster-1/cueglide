import Foundation

// One turn from the model: steps to take, or closing words when it is finished.
struct ScreenReply {
  enum Call {
    case computer(id: String, actions: [ScreenAction?], checks: [[String: Any]])
    case tool(id: String, name: String, arguments: [String: Any])
  }
  var calls: [Call] = []
  var text = ""
}

@MainActor
protocol ScreenModel: AnyObject {
  var reviewsActions: Bool { get }
  func warm()
  // Takes only what is new since the last turn. While a reply that starts with
  // a plan is being written, `drafting` gets all of its complete lines so far.
  func respond(_ input: [[String: Any]], drafting: @escaping @MainActor (String) -> Void)
    async throws -> ScreenReply
  // A question about the world, without a picture. Nil if it needs the screen
  // after all, or if this model can't look things up.
  func answer(_ question: String, about: String) async throws -> String?
  // The user said something new. If the model can stop the reply it is writing,
  // `respond` and `answer` then throw `Interrupted`.
  func interrupt()
  // The conversation goes on after that, so it costs next to nothing.
  var survivesInterrupts: Bool { get }
  // The request is done and needs no further reply.
  func finish()
  func close()
}

extension ScreenModel {
  var survivesInterrupts: Bool { false }
  func respond(_ input: [[String: Any]]) async throws -> ScreenReply {
    try await respond(input) { _ in }
  }
  func answer(_ question: String, about: String) async throws -> String? { nil }
  func finish() {}
}

// The service holds a conversation only for as long as its connection lives.
struct ConversationLost: Error {
  // What the model wrote down for the next one, if it knew that this one ends.
  var notes = ""
}

struct Interrupted: Error {
  // The conversation goes on, and it holds what the model was told last.
  let isRemembered: Bool
}

// OpenAI's Responses API over one WebSocket. Later turns send just the new
// picture. Nothing is stored on the server once the connection closes.
@MainActor
final class ModelSocket: ScreenModel {
  let reviewsActions: Bool
  static let model = "gpt-6.1-terra"
  nonisolated static let address = URL(string: "wss://api.openai.com/v1/responses")!

  private let url: URL
  private let key: String
  private let patience: Duration
  private let session: URLSession
  private var task: URLSessionWebSocketTask?
  private var previous: String?
  // Questions about the world have a conversation of their own, which can
  // search the web and never sees a picture.
  private let web: ModelSocket?
  private var asked: [[String: Any]] = []
  private var stop: (() -> Void)?

  init(
    key: String, url: URL = ModelSocket.address, patience: Duration = .seconds(45),
    carefully: Bool = false, isWeb: Bool = false
  ) {
    self.key = key
    reviewsActions = carefully
    self.url = url
    self.patience = patience
    session = URLSession(configuration: .ephemeral)
    web = isWeb ? nil : ModelSocket(key: key, url: url, patience: patience, isWeb: true)
  }

  func warm() {
    _ = connect()
    web?.warm()
  }

  func close() {
    drop()
    web?.close()
    asked = []
  }

  private func drop() {
    task?.cancel(with: .goingAway, reason: nil)
    task = nil
    previous = nil
  }

  func interrupt() {
    stop?()
    web?.interrupt()
  }

  func answer(_ question: String, about: String) async throws -> String? {
    guard let web else { return nil }
    func message(_ role: String, _ text: String) -> [String: Any] {
      ["type": "message", "role": role, "content": text]
    }
    let input = [message("developer", about), message("user", question)]
    var reply: ScreenReply
    // After a lost connection, tell it again what was asked before.
    do { reply = try await web.respond(input) } catch is ConversationLost {
      reply = try await web.respond(asked + input)
    }
    guard let answer = Lookup.answer(in: reply.text) else { return nil }
    asked = (asked + [message("user", question), message("assistant", answer)]).suffix(6).map { $0 }
    return answer
  }

  private func connect() -> URLSessionWebSocketTask {
    if let task, task.state == .running, task.closeCode == .invalid { return task }
    drop()
    var request = URLRequest(url: url)
    request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
    let task = session.webSocketTask(with: request)
    task.maximumMessageSize = 16 << 20
    task.resume()
    self.task = task
    return task
  }

  func respond(_ input: [[String: Any]], drafting: @escaping @MainActor (String) -> Void)
    async throws -> ScreenReply
  {
    let continuing = previous != nil
    let reused = task != nil
    let task = connect()
    if continuing, previous == nil { throw ConversationLost() }
    let body = try JSONSerialization.data(
      withJSONObject: Self.request(input, previous: previous, isWeb: web == nil),
      // The service can reuse what it knows of a request that starts the same way.
      options: [.withoutEscapingSlashes, .sortedKeys])
    // This ends the conversation too. Waiting for the rest would take longer.
    var stopped = false
    stop = {
      stopped = true
      task.cancel(with: .goingAway, reason: nil)
    }
    defer { stop = nil }
    // Covers a stalled connection, a stalled upload and a stalled reply alike.
    var late = false
    func timer() -> Task<Void, Error> {
      Task {
        try await Task.sleep(for: patience)
        late = true
        task.cancel(with: .goingAway, reason: nil)
      }
    }
    var watch = timer()
    defer { watch.cancel() }
    var items: [[String: Any]] = []
    var draft: ReplyDraft?
    do {
      try await task.send(.string(String(decoding: body, as: UTF8.self)))
      while true {
        let data: Data
        switch try await task.receive() {
        case .string(let text): data = Data(text.utf8)
        case .data(let bytes): data = bytes
        @unknown default: continue
        }
        watch.cancel()
        watch = timer()
        guard let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
          continue
        }
        let response = event["response"] as? [String: Any]
        switch event["type"] as? String {
        case "response.output_item.added":
          let item = event["item"] as? [String: Any]
          let isFirst = !items.contains { ($0["type"] as? String)?.hasSuffix("_call") == true }
          let isPlan = isFirst && item?["name"] as? String == "controls"
          draft = isPlan ? ReplyDraft(isCall: true) : nil
        case "response.function_call_arguments.delta":
          if let lines = draft?.add(event["delta"] as? String ?? "") { drafting(lines) }
        case "response.output_item.done":
          if let item = event["item"] as? [String: Any] { items.append(item) }
        case "response.completed":
          previous = response?["id"] as? String
          let output = response?["output"] as? [[String: Any]] ?? []
          return Self.reply(output.isEmpty ? items : output)
        case "response.incomplete":
          // Half a plan is not safe to run.
          drop()
          throw Pause("The model stopped partway. Try a smaller request.")
        case "response.failed": throw failure(response?["error"] as? [String: Any])
        case "error": throw failure(event["error"] as? [String: Any] ?? event)
        default: continue
        }
      }
    } catch  where error is TaskFailure || error is Pause || error is ConversationLost {
      throw error
    } catch {
      let status = (task.response as? HTTPURLResponse)?.statusCode
      drop()
      if stopped { throw Interrupted(isRemembered: false) }
      if late { throw Pause("The model took too long. Say “continue” to try again.") }
      if let status, status != 101 { throw Self.refusal(status) }
      // An idle connection can drop without notice. That is worth one new try.
      if continuing || reused { throw ConversationLost() }
      throw Pause("I couldn’t reach OpenAI. Check your connection, then say “continue”.")
    }
  }

  private func failure(_ error: [String: Any]?) -> Error {
    drop()
    switch error?["code"] as? String {
    case "previous_response_not_found", "websocket_connection_limit_reached", "server_error":
      return ConversationLost()
    case "invalid_api_key": return Self.refusal(401)
    case "insufficient_quota": return TaskFailure("Your OpenAI account is out of credit.")
    case "rate_limit_exceeded": return Self.refusal(429)
    case "model_not_found": return Self.refusal(403)
    default:
      let detail = (error?["message"] as? String ?? "").prefix(120)
      return TaskFailure("The model couldn’t continue. \(detail)")
    }
  }

  private static func refusal(_ status: Int) -> TaskFailure {
    switch status {
    case 401: TaskFailure("OpenAI didn’t accept the API key. Add it again.")
    case 403, 404: TaskFailure("This OpenAI key can’t use \(model).")
    case 429: TaskFailure("OpenAI’s limit for this key was reached. Try again soon.")
    default: TaskFailure("OpenAI isn’t available right now. Try again soon.")
    }
  }

  private static func function(_ name: String, _ about: String, _ field: String, _ hint: String)
    -> [String: Any]
  {
    [
      "type": "function", "name": name, "description": about, "strict": true,
      "parameters": [
        "type": "object", "additionalProperties": false, "required": [field],
        "properties": [field: ["type": "string", "description": hint]],
      ],
    ]
  }

  static let tools: [[String: Any]] = [
    ["type": "computer"],
    function(
      "confirm", "Ask the user to approve one step, right before taking it.", "step",
      "The exact step and its effect, such as: Send “On my way” to Sam in Messages"),
    function(
      "controls",
      "Carry out a plan. Write one of these on each line:\n"
        + ControlStep.help, "steps", "The lines, in order"),
    [
      "type": "function", "name": "read", "strict": true,
      "description": "Get all the text of the front window, including what is out of view.",
      "parameters": [
        "type": "object", "additionalProperties": false, "required": [String](),
        "properties": [String: Any](),
      ] as [String: Any],
    ],
    function(
      "open_app", "Open or switch to an app on this Mac. Quicker than Spotlight.", "name",
      "The app’s name, such as Safari"),
    function(
      "open_url", "Open a web page in the user’s default browser.", "url",
      "A full http or https address"),
  ]

  static func request(_ input: [[String: Any]], previous: String?, isWeb: Bool = false)
    -> [String: Any]
  {
    var body: [String: Any] = [
      "type": "response.create", "model": model, "store": false, "input": input,
      "instructions": isWeb ? Lookup.instructions : ScreenAgent.instructions,
      "tools": isWeb ? [["type": "web_search"]] : tools, "parallel_tool_calls": false,
      "reasoning": ["effort": "low"], "max_output_tokens": isWeb ? 4000 : 8000,
    ]
    if let previous { body["previous_response_id"] = previous }
    return body
  }

  // The service lists the pages an answer came from. Any the text doesn't link
  // to already go at its end.
  private static func words(_ part: [String: Any]) -> String? {
    guard var text = part["text"] as? String else { return part["refusal"] as? String }
    var sites: Set<String> = []
    for note in part["annotations"] as? [[String: Any]] ?? [] where sites.count < 2 {
      guard note["type"] as? String == "url_citation", let address = note["url"] as? String,
        let site = URL(string: address)?.host(), !text.contains(address),
        sites.insert(site).inserted
      else { continue }
      text += " [\(site)](\(address))"
    }
    return text
  }

  static func reply(_ output: [[String: Any]]) -> ScreenReply {
    var reply = ScreenReply()
    for item in output {
      let id = item["call_id"] as? String
      switch item["type"] as? String {
      case "computer_call":
        guard let id else { continue }
        let actions = item["actions"] as? [[String: Any]] ?? []
        reply.calls.append(
          .computer(
            id: id, actions: actions.map(ScreenAction.init),
            checks: item["pending_safety_checks"] as? [[String: Any]] ?? []))
      case "function_call":
        guard let id, let name = item["name"] as? String else { continue }
        let text = Data((item["arguments"] as? String ?? "").utf8)
        let values = try? JSONSerialization.jsonObject(with: text) as? [String: Any]
        reply.calls.append(.tool(id: id, name: name, arguments: values ?? [:]))
      case "message":
        // Later messages replace earlier remarks. The last one is the answer.
        reply.text = (item["content"] as? [[String: Any]] ?? []).compactMap(words).joined()
      default: continue
      }
    }
    reply.text = reply.text.trimmingCharacters(in: .whitespacesAndNewlines)
    return reply
  }
}
