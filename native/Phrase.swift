@preconcurrency import AVFoundation
import Speech

struct SpokenLine {
  let id: UInt64
  let text: String
  let start: Double
  let isComplete: Bool
}

// People stop to think in the middle of a sentence, and the recognizer ends a
// line at each of those stops. This puts the lines of a sentence together
// again. All times are in seconds of sound.
struct Phrase {
  enum Event: Equatable {
    case onset
    case partial(String)
    case final(String)
  }

  // Nil between two phrases.
  private(set) var start: Double?
  // A line has just ended, so the words so far need another look.
  private(set) var isPausing = false
  private var lines: [String] = []
  // The line that is being spoken.
  private var current: UInt64?
  private var shown = ""
  // Everything so far, and when the last of it was added.
  private var words = ""
  private var since = 0.0
  // When it is over, unless more comes first.
  private var end: Double?

  // What the first recognizer made of the lines, one by one.
  var draft: String { lines.filter { !$0.isEmpty }.joined(separator: " ") }

  mutating func add(_ line: SpokenLine) -> [Event] {
    var events: [Event] = []
    if current != line.id {
      (current, shown, end) = (line.id, "", nil)
      if start == nil {
        start = line.start
        events = [.onset]
      }
    }
    if line.isComplete {
      lines.append(line.text)
      (current, isPausing) = (nil, true)
    } else if !line.text.isEmpty, line.text != shown {
      shown = line.text
      events.append(.partial(draft.isEmpty ? shown : draft + " " + shown))
    }
    return events
  }

  // All the lines so far, heard as one sentence.
  mutating func understand(_ text: String, at now: Double, isBusy: Bool) -> [Event] {
    isPausing = false
    if text != words { (words, since) = (text, now) }
    guard current == nil, let start else { return [] }
    let isLong = now - start > 25
    let patience = isLong ? 0 : Self.patience(after: words, isBusy: isBusy)
    // Noises in the room can’t hold it up for long.
    end = min(now + patience, since + 2.5)
    return wait(until: now)
  }

  mutating func wait(until now: Double) -> [Event] {
    guard let end, now >= end else { return [] }
    return finish()
  }

  mutating func finish() -> [Event] {
    guard start != nil else { return [] }
    let said = words
    self = Phrase()
    return [.final(said)]
  }

  // How much longer to wait for more. A request that sounds finished starts at
  // once. While a task runs, new words make it think again, so they had better
  // be all of them.
  static func patience(after text: String, isBusy: Bool) -> Double {
    let words = Risk.words(text)
    if words.isEmpty || stops.contains(words.joined(separator: " ")) { return 0 }
    return isUnfinished(text) ? 1.2 : isBusy ? 0.9 : 0
  }

  // The second recognizer is better when someone pauses, and it has several
  // guesses. The one that is closest to what the first one heard counts. A short
  // command can sound like something else to either of them, so whoever heard a
  // command is right, and a “stop” counts in any case.
  static func choose(_ first: String, _ second: [String]?, apps: Set<String> = []) -> String {
    guard let second, let best = second.first else { return first }
    let (words, heard) = (Risk.words(first), Risk.words(best))
    if stops.union(["no", "wait", "pause"]).contains(words.joined(separator: " ")) { return first }
    // Nothing at all was only a noise.
    let isShort = heard.count < 2 && complete.isSuperset(of: heard)
    if isShort || Instant.known(best, apps: apps) != nil { return best }
    if Instant.known(first, apps: apps) != nil { return first }
    func distance(_ guess: String) -> Int {
      let change = Risk.words(guess).difference(from: words)
      return max(change.insertions.count, change.removals.count)
    }
    let closest = second.min { distance($0) < distance($1) }!
    // “Open Slack” rather than “Open sec”.
    guard distance(closest) > 0, heard.count <= 6 else { return closest }
    return second.first { Instant.known($0, apps: apps)?.isOpening == true } ?? closest
  }

  static func isUnfinished(_ text: String) -> Bool {
    let words = Risk.words(text)
    guard let last = words.last else { return false }
    if text.hasSuffix(",") || text.hasSuffix("…") || text.hasSuffix("-") { return true }
    if words.count == 1 { return !complete.contains(last) }
    if joints.contains(last) || openings.contains(words.joined(separator: " ")) { return true }
    let before = words.dropLast()
    switch last {
    // “A website that”, but not “close that”.
    case "that": return before.count > 2 && !beforeThat.contains(before.last!)
    // “Click on”, but not “turn it on” or “zoom in”.
    case "on", "in": return !before.allSatisfy { !takesPlace.contains($0) }
    // “Put the photo”, but where?
    default: return words[0] == "put" && places.isDisjoint(with: before + [last])
    }
  }

  private static let stops: Set = ["stop", "stop listening", "cancel", "never mind", "nevermind"]
  private static func list(_ words: String) -> Set<String> {
    Set(words.split(separator: " ").map(String.init))
  }
  // Nobody ends a request with one of these.
  private static let joints = list(
    "a an the my your his her their our and or but so because which who whose to of for from "
      + "with by into onto about like than as at near between if unless until will would should "
      + "i'm it's let's i we uh um uhm")
  // Any other word on its own is only the beginning, or the end, of a sentence.
  private static let complete = list(
    "stop cancel confirm apply yes yeah yep ok okay sure thanks undo redo save copy paste cut "
      + "delete enter return escape back forward next previous refresh reload play pause mute "
      + "unmute louder quieter continue again quit done screenshot hello hi")
  private static let openings: Set = [
    "find me", "show me", "tell me", "give me", "get me", "help me", "can you", "could you",
    "you can", "i want", "you have", "and then", "okay so", "ok so", "so now", "go ahead and",
  ]
  private static let beforeThat = list(
    "do like close open click is was see about after before with on delete save copy hide show")
  private static let takesPlace = list("click tap press type put look search write")
  private static let places = list(
    "in into on onto to at beside below above under over next near behind back down up away here "
      + "there together off")
}

// macOS has a more accurate recognizer, which needs whole sentences. It takes
// less than a tenth of a second for one, so it hears a phrase again at each
// pause. It works on this Mac, like the first one.
final class SecondEar: Sendable {
  private static let format = AVAudioFormat(
    commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true)!
  private let locale: Locale
  // What the apps here are called. Looking that up takes a moment.
  private let names = Task { @MainActor in Applications.names() }
  var apps: Set<String> { get async { await names.value } }

  // Nil if macOS has no English model yet. Nothing is downloaded for this.
  init?() async {
    guard SpeechTranscriber.isAvailable else { return nil }
    let installed = await SpeechTranscriber.installedLocales
    guard let locale = Self.choose(from: installed) else { return nil }
    self.locale = locale
  }

  // The English that the user is most likely to speak.
  static func choose(
    from installed: [Locale], languages: [String] = Locale.preferredLanguages,
    region: Locale.Region? = Locale.current.region
  ) -> Locale? {
    let english = installed.filter { $0.language.languageCode == .english }
      .sorted { $0.identifier < $1.identifier }
    let regions =
      languages.map { Locale(identifier: $0) }.filter { $0.language.languageCode == .english }
      .map(\.region) + [region, .unitedStates]
    for region in regions where region != nil {
      if let match = english.first(where: { $0.region == region }) { return match }
    }
    return english.first
  }

  // The first use loads the model, so that happens before anyone speaks.
  func warm() async { _ = try? await transcribe([Float](repeating: 0, count: 8000)) }

  // Its guesses, the best one first. Nil if it isn’t there in time.
  func words(in sound: [Float], limit: Duration = .milliseconds(400)) async -> [String]? {
    let (answers, answer) = AsyncStream<[String]?>.makeStream()
    let work = Task { answer.yield(try? await transcribe(sound)) }
    let clock = Task {
      try? await Task.sleep(for: limit)
      answer.yield(nil)
    }
    defer {
      work.cancel()
      clock.cancel()
    }
    for await words in answers { return words }
    return nil
  }

  private func transcribe(_ sound: [Float]) async throws -> [String] {
    let transcriber = SpeechTranscriber(
      locale: locale, transcriptionOptions: [], reportingOptions: [.alternativeTranscriptions],
      attributeOptions: [])
    let analyzer = SpeechAnalyzer(
      modules: [transcriber],
      options: .init(priority: .userInitiated, modelRetention: .processLifetime))
    guard
      await SpeechAnalyzer.bestAvailableAudioFormat(
        compatibleWith: [transcriber], considering: Self.format) == Self.format,
      let buffer = AVAudioPCMBuffer(
        pcmFormat: Self.format, frameCapacity: AVAudioFrameCount(sound.count))
    else { throw StreamError.input }
    buffer.frameLength = AVAudioFrameCount(sound.count)
    for (index, sample) in sound.enumerated() {
      buffer.int16ChannelData![0][index] = Int16(max(-1, min(1, sample)) * 32767)
    }
    let (input, feed) = AsyncStream<AnalyzerInput>.makeStream()
    feed.yield(AnalyzerInput(buffer: buffer))
    feed.finish()
    async let parts = transcriber.results.reduce(into: [[String]]()) {
      if $1.isFinal { $0.append(([$1.text] + $1.alternatives).map { String($0.characters) }) }
    }
    do {
      guard let end = try await analyzer.analyzeSequence(input) else { throw StreamError.input }
      try await analyzer.finalizeAndFinish(through: end)
    } catch {
      await analyzer.cancelAndFinishNow()
      throw error
    }
    return Self.guesses(try await parts)
  }

  // It hears a sentence in parts and has several guesses for each. After the best
  // one for all of them come those that differ in one part.
  static func guesses(_ parts: [[String]]) -> [String] {
    let best = parts.map { $0[0] }
    let ranks = 0..<(parts.map(\.count).max() ?? 1)
    let all = ranks.flatMap { rank in
      parts.indices.filter { parts[$0].count > rank }.map { at in
        best[..<at] + [parts[at][rank]] + best[(at + 1)...]
      }
    }
    var known: Set<String> = []
    return ([best[...]] + all).map {
      $0.joined().split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }.filter { known.insert($0).inserted }
  }
}
