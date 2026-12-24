import Foundation

// Finds the lines of a plan in a reply that is still being written. The reply is
// JSON and comes a few letters at a time.
struct ReplyDraft {
  // What comes before the plan: a list whose first step is one, or the
  // arguments of the tool for it.
  private static let list =
    #/^\s*\{\s*"steps"\s*:\s*\[\s*\{\s*"action"\s*:\s*"controls"\s*,(?:\s*"(?:dy|x|y)"\s*:\s*-?\d+\s*,)*\s*"text"\s*:\s*"/#
  private static let call = #/^\s*\{\s*"steps"\s*:\s*"/#

  private let isCall: Bool
  private var bytes: [UInt8] = []
  private var start: Int?
  private var next = 0
  // Where the last complete line ends.
  private var end = 0
  private var isEscaped = false
  private var isOver = false

  init(isCall: Bool = false) { self.isCall = isCall }

  // Returns all complete lines so far when there is a new one.
  mutating func add(_ part: String) -> String? {
    guard !isOver else { return nil }
    bytes += Array(part.utf8)
    if start == nil {
      let text = String(decoding: bytes, as: UTF8.self)
      guard let match = try? (isCall ? Self.call : Self.list).prefixMatch(in: text) else {
        isOver = bytes.count > 400
        return nil
      }
      let count = text[match.range].utf8.count
      (start, next, end) = (count, count, count)
    }
    let before = end
    while next < bytes.count, !isOver {
      switch bytes[next] {
      case UInt8(ascii: "n") where isEscaped: end = next - 1
      case UInt8(ascii: "\"") where !isEscaped: isOver = true
      default: break
      }
      isEscaped = !isEscaped && bytes[next] == UInt8(ascii: "\\")
      next += 1
    }
    guard end > before, let start else { return nil }
    let quote = Data([UInt8(ascii: "\"")])
    let text = quote + bytes[start..<end] + quote
    return try? JSONSerialization.jsonObject(with: text, options: .fragmentsAllowed) as? String
  }
}

// The lines of a plan. The model can still be writing it.
@MainActor
final class PlanFeed {
  private(set) var steps: [ControlStep] = []
  // Nothing can be added any more.
  private(set) var isOver = false
  private var problem: String?
  // None of the lines that are left may run.
  var isStopped: Bool { problem != nil }
  static let replaced =
    "Your reply had two messages, and only the start of the first one ran."

  init(_ steps: [ControlStep]) {
    self.steps = steps
    isOver = true
  }

  init() {}

  // All complete lines so far. One that isn’t a step ends the plan, and the
  // whole reply will tell what is wrong with it.
  func add(_ text: String) {
    guard !isOver else { return }
    var whole: [ControlStep] = []
    for line in ControlStep.lines(text) {
      guard whole.count < ControlStep.most, let step = ControlStep.step(line) else { break }
      whole.append(step)
    }
    // The model can write a second message. Its lines must not follow the first one’s.
    if whole.starts(with: steps) {
      steps = whole
    } else if !steps.starts(with: whole) {
      stop(Self.replaced)
    }
  }

  // The reply is complete.
  func finish(_ text: String) {
    guard !isOver else { return }
    do {
      let whole = try ControlStep.parse(text)
      if whole.starts(with: steps) { steps = whole } else { problem = Self.replaced }
    } catch { problem = (error as? TaskFailure)?.message ?? "the plan can’t be read." }
    isOver = true
  }

  func stop(_ reason: String) {
    guard !isOver else { return }
    problem = reason
    isOver = true
  }

  // The line at this place, once it is there. Nil after the last one.
  func step(_ index: Int) async throws -> ControlStep? {
    while true {
      if let problem { throw TaskFailure(problem) }
      if index < steps.count {
        // Nothing may follow these two, and that shows only at the end.
        switch steps[index] {
        case .say, .read: if isOver { return steps[index] }
        default: return steps[index]
        }
      } else if isOver {
        return nil
      }
      try await Task.sleep(for: .milliseconds(5))
    }
  }

  // Waits until the line after this one is known, if there is one.
  func next(after index: Int) async throws {
    while !isOver, steps.count <= index + 1 { try await Task.sleep(for: .milliseconds(5)) }
  }
}
