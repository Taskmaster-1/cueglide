import AppKit

// Only the in-memory fixture is allowed. No voice, model, site or external account.
func emit(_ kind: String, _ text: String = "") { fatalError("Unexpected helper message") }

@main
struct Typing {
  @MainActor static func main() async throws {
    let args = CommandLine.arguments
    guard args.count == 3, let pid = Int32(args[1]), args[2].hasPrefix("CueglideLab"),
      let owner = NSRunningApplication(processIdentifier: pid),
      owner.bundleIdentifier == "local.test." + args[2],
      owner.bundleURL?.resolvingSymlinksInPath()
        == URL(
          fileURLWithPath:
            "target/desktop-tests/\(args[2]).app", isDirectory: true
        ).resolvingSymlinksInPath(),
      owner.activate(options: [])
    else { throw TaskFailure("Expected the temporary test fixture.") }
    try await observe("Fixture not active") { () -> Void? in
      NSWorkspace.shared.frontmostApplication == owner ? () : nil
    }
    let access = try MacAccess(owner)
    let surface = try FocusedWindow(access: access)
    try await surface.perform(Request(intent: .focus, value: "Search")) { _ in
      throw TaskFailure("Unexpected review.")
    }
    guard let field = surface.focused else { throw TaskFailure("No test field.") }
    let phrase = Array("the quick brown fox jumps over the lazy dog and runs back to the river ")
    var typed = ""
    var count = 0
    var durations: [Double] = []
    var seconds = 15
    let start = ProcessInfo.processInfo.systemUptime
    while seconds <= 60 {
      let before = ProcessInfo.processInfo.systemUptime
      guard surface.focused == field,
        access.attribute(field, kAXNumberOfCharactersAttribute) as? Int == count
      else { throw TaskFailure("The fixture changed. Stopping.") }
      let next = String(phrase[count % phrase.count])
      try await surface.perform(Request(intent: .insert, value: next)) { message in
        guard access.active, surface.focused == field, message == "Insert in \(args[2])?\n\(next)"
        else { throw TaskFailure("Unexpected target.") }
      }
      let now = ProcessInfo.processInfo.systemUptime
      typed += next
      count += 1
      durations.append((now - before) * 1000)
      if now - start >= Double(seconds) {
        guard let result = access.substring(field, CFRange(location: 0, length: count)),
          typed == result
        else { throw TaskFailure("Full text mismatch.") }
        let completed = count - 1
        let times = durations.dropLast().sorted()
        print(
          "seconds", seconds, "verified characters", completed, "WPM",
          Double(completed) * 12.0 / Double(seconds),
          "median ms", times[times.count / 2], "p95 ms", times[times.count * 95 / 100],
          "full text match", true)
        fflush(stdout)
        seconds = seconds == 15 ? 60 : 61
      }
    }
  }
}
