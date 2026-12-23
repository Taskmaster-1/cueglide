import Foundation

typealias Review = @MainActor (String) async throws -> Void

// Poll only observations. Never replay a press, scroll or edit after dispatch.
@MainActor
func observe<T>(
  _ failure: String, timeout: TimeInterval = 1.2, read: () throws -> T?
) async throws -> T {
  try await observe(TaskFailure(failure), timeout: timeout, read: read)
}

@MainActor
func observe<T>(
  _ failure: TaskFailure, timeout: TimeInterval, read: () throws -> T?
) async throws -> T {
  let deadline = ProcessInfo.processInfo.systemUptime + timeout
  var delay = 16
  while true {
    try Task.checkCancellation()
    if let result = try read() { return result }
    guard ProcessInfo.processInfo.systemUptime < deadline else { throw failure }
    try await Task.sleep(for: .milliseconds(delay))
    delay = min(96, delay * 2)
  }
}

struct ComputerTask {
  static let maxSteps = 12
  let steps: [Request]

  // Parse the entire utterance before touching an app. Once literal dictation
  // starts, even a phrase like "then click Send" belongs to the text.
  static func clauses(_ text: String) throws -> [String] {
    let separator = try NSRegularExpression(pattern: #"(?i)\s+(and then|then|and)\s+"#)
    var start = text.startIndex
    var result: [String] = []
    for match in separator.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
      guard let range = Range(match.range, in: text) else { continue }
      let clause = String(text[start..<range.lowerBound])
      let intent = Request.direct(clause)?.intent
      // “Show me how to check Spelling then click Options” is one request
      // for guidance. Never turn a later clause into an independent action.
      if intent == .insert || intent == .rewrite || intent == .goal || intent == .locate
        || intent == .visualLookup
      {
        break
      }
      let rest = String(text[range.upperBound...])
      // Keep app names like "Maps and Routes" intact.
      if text[range].lowercased().trimmingCharacters(in: .whitespaces) == "and"
        && Request.direct(rest) == nil
      {
        continue
      }
      result.append(clause)
      guard result.count < maxSteps else { throw TaskFailure("Try \(maxSteps) steps or fewer.") }
      start = range.upperBound
    }
    result.append(String(text[start...]))
    return result
  }

  static func parse(_ text: String) async throws -> ComputerTask {
    let phrases = try clauses(text)
    var steps: [Request] = []
    for phrase in phrases {
      let request: Request
      if let direct = Request.direct(phrase) {
        request = direct
      } else {
        request = try await LocalModel.interpret(phrase)
      }
      guard request.intent != .unsupported else {
        throw TaskFailure("Couldn’t understand step \(steps.count + 1). Try naming the action.")
      }
      steps.append(request)
    }
    if let i = steps.firstIndex(where: { $0.intent == .goal }) {
      guard i == steps.count - 1,
        i == 0 || (i == 1 && [.open, .activate].contains(steps[0].intent))
      else {
        throw TaskFailure("Say one goal at a time.")
      }
    }
    return ComputerTask(steps: steps)
  }

  @MainActor
  func execute(
    advance: () async throws -> Void,
    review: @escaping Review,
    action: (Request, Review) async throws -> Void
  ) async throws {
    for (i, request) in steps.enumerated() {
      let prefix = steps.count == 1 ? "" : "\(i + 1) of \(steps.count) · "
      do {
        try Task.checkCancellation()
        if i != 0 { try await advance() }
        try await action(request) { message in try await review(prefix + message) }
      } catch var failure as TaskFailure {
        failure.message = prefix + failure.message
        // The rest is still to be done.
        if i < steps.count - 1 { failure.isOutcome = false }
        throw failure
      }
    }
  }
}
