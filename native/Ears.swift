import CoreAudio
import Foundation

// One thread reads the control pipe for the life of the helper, so a running
// task can hear a correction while it waits for the model or for an app.
final class Inbox: @unchecked Sendable {
  static let shared = Inbox()
  private let lock = NSLock()
  private var lines: [String] = []
  private var ended = false
  private var waiting: CheckedContinuation<String?, Never>?

  // A session belongs to the panel. If the panel stops it or goes away, let go
  // of the mouse and end at once, whatever was in progress.
  func read(session: Bool) {
    Thread.detachNewThread { [self] in
      while let line = readLine() { push(line) }
      if session {
        Hands.shared.stop()
        PageAccess.shared.close()
        _exit(0)
      }
      end()
    }
  }

  private func hand(_ line: String?) {
    let waiter = lock.withLock { () -> CheckedContinuation<String?, Never>? in
      defer { waiting = nil }
      if line == nil { ended = true } else if waiting == nil { lines.append(line!) }
      return waiting
    }
    waiter?.resume(returning: line)
  }

  func push(_ line: String) { hand(line) }
  func end() { hand(nil) }

  func next() async -> String? {
    await withCheckedContinuation { continuation in
      let ready: String?? = lock.withLock {
        if !lines.isEmpty { return .some(lines.removeFirst()) }
        if ended { return .some(nil) }
        waiting = continuation
        return nil
      }
      if let ready { continuation.resume(returning: ready) }
    }
  }

  func take() -> String? { lock.withLock { lines.isEmpty ? nil : lines.removeFirst() } }
}

// What the user says while something is running. Speaking pauses it. Words
// change it. The panel sends:
//   hold, wait, resume   speech began, it opens with a cue word, it was nothing
//   say, reply           a finished phrase, or one that answers a question
//   confirm              the Confirm button
@MainActor
final class Ears {
  private let inbox: Inbox
  private let emit: (String, String) -> Void
  private let playing: () -> Bool
  private var words: [String] = []
  private var pausedUntil: TimeInterval = 0
  private var hinted = false
  // The last answer, while no task is running.
  private var resting: String?

  init(
    inbox: Inbox = .shared, emit: @escaping (String, String) -> Void,
    playing: @escaping () -> Bool = { Speaker.isPlaying }
  ) {
    self.inbox = inbox
    self.emit = emit
    self.playing = playing
  }

  private static let cues: Set<String> = [
    "actually", "no", "wait", "instead", "stop", "hey", "cueglide",
  ]
  private static let approvals: Set<String> = ["confirm", "apply", "apply it", "do it"]
  private static let nods: Set<String> = [
    "yes", "yeah", "yep", "ok", "okay", "sure", "go ahead", "yes please",
  ]

  private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

  // The microphone also hears a video, a song or a call. While the Mac is
  // playing sound, only words that open with a cue count as the user's.
  func accepts(_ text: String) -> Bool {
    Self.cues.contains(Risk.words(text).first ?? "") || !playing()
  }

  // Returns false for a line that has nothing to do with speech.
  @discardableResult
  func hear(_ line: String) -> Bool {
    switch line {
    // If the phrase never arrives, it was a noise.
    case "hold": if !playing() { pausedUntil = now + 12 }
    case "wait": pausedUntil = now + 12
    case "resume": pausedUntil = 0
    case _ where line.hasPrefix("say\t") || line.hasPrefix("reply\t"):
      let text = String(line.drop { $0 != "\t" }.dropFirst())
      pausedUntil = 0
      emit("heard", "")
      if accepts(text) {
        words.append(text)
        emit("step", "“\(text)”")
      } else if !hinted {
        hinted = true
        let hint = "Sound is playing. Start with “actually”."
        if let resting {
          emit("answer", resting.isEmpty ? hint : resting + "\n" + hint)
        } else {
          pausedUntil = now + 1.5
          emit("step", hint)
        }
      }
    default: return false
    }
    return true
  }

  private func drain() { while let line = inbox.take() { hear(line) } }

  // True while nobody is speaking and nothing new was said.
  var quiet: Bool {
    drain()
    return words.isEmpty && now >= pausedUntil
  }

  // Something new was said and nobody has taken it yet.
  var hasWords: Bool {
    drain()
    return !words.isEmpty
  }

  // Waits out a sentence in progress. True if it was only a noise.
  func isClear() async throws -> Bool {
    while !quiet, words.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
    return words.isEmpty
  }

  // Wait out a sentence in progress, then hand over what was said.
  func listen() async throws -> [String] {
    _ = try await isClear()
    defer { words = [] }
    return words
  }

  // A turn starts with “begin”, or with words said while the last answer was
  // showing. Returns those words, or nothing yet, or nil when it is all over.
  func opening(after answer: String) async -> String? {
    hinted = false
    resting = answer
    defer { resting = nil }
    while let line = await inbox.next() {
      if line == "begin" { return "" }
      guard hear(line) else { return nil }
      pausedUntil = 0
      if !words.isEmpty { return words.removeFirst() }
    }
    return nil
  }

  // The request itself. After a click it comes as it is. Hands-free it is
  // speech like any other, because a video could have said it.
  func request(preview: (String) -> Void) async -> String {
    resting = ""
    defer { resting = nil }
    while let line = await inbox.next() {
      if line.hasPrefix("preview\t") {
        preview(String(line.dropFirst(8)))
      } else if !hear(line) {
        return line
      } else if !words.isEmpty {
        return words.removeFirst()
      }
    }
    return ""
  }

  // Between two steps of a local command.
  func next() async throws {
    while let line = await inbox.next() {
      if line == "next" { break }
      guard hear(line) else { throw TaskFailure.cancelled }
    }
    guard words.isEmpty else { throw TaskFailure("The user said something else.") }
  }

  // Approval is the Confirm button, or the word said after the question was
  // shown. Anything else the user says is a change of plan.
  func approve(_ question: String) async throws -> Bool {
    emit("review", question)
    while let line = await inbox.next() {
      if line == "confirm" { return true }
      if line.hasPrefix("reply\t") {
        let text = String(line.dropFirst(6))
        let reply = Risk.words(text).joined(separator: " ")
        let clear = !playing()
        if clear && Self.approvals.contains(reply) {
          emit("heard", "")
          return true
        }
        if !clear && !Self.cues.contains(Risk.words(text).first ?? "") {
          // A page could say “confirm” out loud. Over sound, only a click counts.
          emit("heard", "")
          emit("review", question + "\nSound is playing, so click Confirm.")
          continue
        }
        if Self.nods.contains(reply) {
          emit("heard", "")
          emit("review", question)
          continue
        }
      }
      guard hear(line) else { throw TaskFailure.cancelled }
      if !words.isEmpty { return false }
    }
    throw TaskFailure.cancelled
  }
}

enum Speaker {
  private static func read(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector)
    -> UInt32?
  {
    var address = AudioObjectPropertyAddress(
      mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain)
    var value: UInt32 = 0
    var size = UInt32(MemoryLayout<UInt32>.size)
    return AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr
      ? value : nil
  }

  private static func parent(of pid: pid_t) -> pid_t {
    var info = proc_bsdinfo()
    let size = Int32(MemoryLayout<proc_bsdinfo>.size)
    return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size
      ? pid_t(bitPattern: info.pbi_ppid) : 0
  }

  // The output device also counts as running while a headset's microphone is
  // on, so ask which apps are playing and leave out Cueglide's own helpers.
  static var isPlaying: Bool {
    let system = AudioObjectID(kAudioObjectSystemObject)
    guard let output = read(system, kAudioHardwarePropertyDefaultOutputDevice), output != 0,
      read(output, kAudioDevicePropertyDeviceIsRunningSomewhere) != 0
    else { return false }
    var address = AudioObjectPropertyAddress(
      mSelector: kAudioHardwarePropertyProcessObjectList,
      mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr else {
      return true
    }
    var apps = [AudioObjectID](
      repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
    guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &apps) == noErr else {
      return true
    }
    return apps.contains { app in
      guard read(app, kAudioProcessPropertyIsRunningOutput) == 1 else { return false }
      let pid = pid_t(bitPattern: read(app, kAudioProcessPropertyPID) ?? 0)
      return pid != getpid() && parent(of: pid) != getppid()
    }
  }
}
