@preconcurrency import AVFoundation
import Foundation
import Synchronization

enum StreamError: Error {
  case model, stream, input, overflow
}

// Each command gets a fresh filter. At 16 kHz this two-pole high-pass
// removes low-frequency rumble. The soft gate follows the quiet floor
// between words without dropping samples or delaying speech onset.
struct SpeechFilter {
  private var x1: Float = 0, x2: Float = 0, y1: Float = 0, y2: Float = 0
  private var floor: Float = 0.0015
  private var gain: Float = 1

  mutating func apply(_ samples: UnsafeMutablePointer<Float>, count: Int) {
    guard count > 0 else { return }
    var power: Float = 0
    for i in 0..<count {
      let x = samples[i]
      let y = 0.972614 * (x - 2 * x1 + x2) + 1.944478 * y1 - 0.945978 * y2
      x2 = x1
      x1 = x
      y2 = y1
      y1 = y
      samples[i] = y
      power += y * y
    }
    let rms = sqrt(power / Float(count))
    let step = rms < floor ? Float(0.15) : 0.015
    floor = min(0.006, max(0.0003, floor + step * (min(rms, floor * 2) - floor)))
    let target = max(0.18, min(1, rms / floor - 0.8))
    let rate: Float = target > gain ? 0.06 : 0.002
    for i in 0..<count {
      gain += rate * (target - gain)
      samples[i] *= gain
    }
  }

  static func check() {
    func energy(_ frequency: Float) -> Float {
      var filter = SpeechFilter()
      var samples = (0..<1600).map { 0.1 * sin(2 * Float.pi * frequency * Float($0) / 16000) }
      samples.withUnsafeMutableBufferPointer { filter.apply($0.baseAddress!, count: $0.count) }
      return samples.suffix(1000).reduce(0) { $0 + $1 * $1 }
    }
    precondition(energy(50) < 0.5 && energy(1000) > 4)
  }
}

// Whether a task is running. The panel says so while Cueglide listens.
final class Activity: Sendable {
  let isBusy = Atomic(false)
}

// Use one instance per listening session. Only the consumer of the audio queue
// touches the stream. The microphone tap never runs the recognizer.
final class EnglishStream {
  let model: Int32
  private var stream: Int32
  static let format = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
  let activity = Activity()
  private var meter: Meter?
  private var filter: SpeechFilter?
  private var commandFrame: AVAudioPCMBuffer?
  private var current: UInt64?
  private var previous: String = ""
  private let second: SecondEar?
  private var phrase = Phrase()
  // The sound of the phrase, and how many samples came before that.
  private var sound: [Float] = []
  private var gone = 0
  private var now: Double { Double(gone + sound.count) / Self.format.sampleRate }

  init(directory: URL, studio: Bool, command: Bool = false, second: SecondEar? = nil) throws {
    self.second = second
    if command {
      filter = SpeechFilter()
      // Microphones deliver different buffer sizes. Keep the noise gate and
      // streaming decoder on the same 20 ms cadence for live and replay audio.
      guard let frame = AVAudioPCMBuffer(pcmFormat: Self.format, frameCapacity: 320) else {
        throw StreamError.input
      }
      commandFrame = frame
    }
    meter = studio ? nil : Meter()
    model = cue_load_speech(directory.path, studio ? 1 : 0)
    guard model >= 0 else { throw StreamError.model }
    guard let stream = Self.start(model) else {
      moonshine_free_transcriber(model)
      throw StreamError.stream
    }
    self.stream = stream
  }

  private static func start(_ model: Int32) -> Int32? {
    let stream = moonshine_create_stream(model, 0)
    if stream >= 0, moonshine_start_stream(model, stream) == 0 { return stream }
    if stream >= 0 { _ = moonshine_free_stream(model, stream) }
    return nil
  }

  // Forgets everything it heard so far, even half a sentence.
  func restart() throws {
    guard let next = Self.start(model) else { throw StreamError.stream }
    _ = moonshine_free_stream(model, stream)
    stream = next
    phrase = Phrase()
    commandFrame?.frameLength = 0
    (sound, gone) = ([], 0)
  }

  deinit {
    _ = moonshine_free_stream(model, stream)
    moonshine_free_transcriber(model)
  }

  func feed(_ buffer: AVAudioPCMBuffer) async throws {
    guard let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 else {
      throw StreamError.input
    }
    guard let frame = commandFrame else { return try transcribe(buffer) }
    var offset: AVAudioFrameCount = 0
    while offset < buffer.frameLength {
      let length = min(frame.frameCapacity - frame.frameLength, buffer.frameLength - offset)
      frame.floatChannelData![0].advanced(by: Int(frame.frameLength)).update(
        from: samples.advanced(by: Int(offset)), count: Int(length))
      offset += length
      frame.frameLength += length
      if frame.frameLength == frame.frameCapacity { try await listen(to: frame) }
    }
  }

  private func listen(to frame: AVAudioPCMBuffer) async throws {
    sound += UnsafeBufferPointer(start: frame.floatChannelData![0], count: Int(frame.frameLength))
    try transcribe(frame)
    frame.frameLength = 0
    let wasOpen = phrase.start != nil
    if phrase.isPausing {
      let draft = phrase.draft
      let guesses = draft.isEmpty ? nil : await second?.words(in: sound)
      let words = Phrase.choose(draft, guesses, apps: await second?.apps ?? [])
      tell(phrase.understand(words, at: now, isBusy: activity.isBusy.load(ordering: .relaxed)))
    }
    tell(phrase.wait(until: now))
    let rate = Int(Self.format.sampleRate)
    if let start = phrase.start {
      // The first sound of a phrase comes a little before its line.
      drop(until: Int((start - 0.3) * Double(rate)))
    } else {
      // The next phrase must not begin with the end of this one.
      drop(until: gone + sound.count - (wasOpen ? rate / 10 : rate))
    }
  }

  private func drop(until start: Int) {
    guard start > gone else { return }
    sound.removeFirst(start - gone)
    gone = start
  }

  private func tell(_ events: [Phrase.Event]) {
    for event in events {
      switch event {
      case .onset: emit("onset")
      case .partial(let text): emit("partial", text)
      case .final(let text): emit("final", text)
      }
    }
  }

  private func transcribe(_ buffer: AVAudioPCMBuffer) throws {
    let samples = buffer.floatChannelData![0]
    filter?.apply(samples, count: Int(buffer.frameLength))
    if let level = meter?.read(buffer) {
      FileHandle.standardOutput.write(Data("{\"type\":\"level\",\"text\":\(level)}\n".utf8))
    }
    guard
      moonshine_transcribe_add_audio_to_stream(
        model, stream, samples, UInt64(buffer.frameLength), 16000, 0) == 0
    else { throw StreamError.stream }
    try readLines()
  }

  func finish() async throws {
    if let frame = commandFrame, frame.frameLength > 0 { try await listen(to: frame) }
    guard moonshine_stop_stream(model, stream) == 0 else { throw StreamError.stream }
    try readLines()
    if phrase.isPausing { tell(phrase.understand(phrase.draft, at: now, isBusy: false)) }
    tell(phrase.finish())
  }

  private func readLines() throws {
    var result: UnsafeMutablePointer<transcript_t>?
    guard moonshine_transcribe_stream(model, stream, 0, &result) == 0 else {
      throw StreamError.stream
    }
    guard let transcript = result?.pointee else { return }
    // The next API call invalidates the transcript. Copy only the changed text.
    for line in UnsafeBufferPointer(start: transcript.lines, count: Int(transcript.line_count))
    where line.is_updated != 0 || line.is_new != 0 {
      let text =
        line.text.map { String(cString: $0) }?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      if commandFrame != nil {
        tell(
          phrase.add(
            SpokenLine(
              id: line.id, text: text, start: Double(line.start_time),
              isComplete: line.is_complete != 0)))
        continue
      }
      if current != line.id {
        current = line.id
        previous = ""
        emit("onset")
      }
      if line.is_complete != 0 {
        emit("final", text)
        current = nil
      } else if !text.isEmpty && text != previous {
        emit("partial", text)
        previous = text
      }
    }
  }
}

func playFixture(
  _ path: String, into recognizer: EnglishStream, frames: AVAudioFrameCount = 1024
) async throws {
  let file = try AVAudioFile(forReading: URL(fileURLWithPath: path))
  guard file.length > 0,
    let converter = Resampler(from: file.processingFormat, to: EnglishStream.format),
    let source = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames)
  else { throw StreamError.input }
  while file.framePosition < file.length {
    try file.read(into: source)
    if let output = converter.copy(source) { try await recognizer.feed(output) }
  }
  // End the phrase through normal silence detection, as a live mic would.
  let silence = AVAudioPCMBuffer(pcmFormat: EnglishStream.format, frameCapacity: 512)!
  silence.frameLength = 512
  silence.floatChannelData![0].initialize(repeating: 0, count: 512)
  for _ in 0..<20 { try await recognizer.feed(silence) }
}
