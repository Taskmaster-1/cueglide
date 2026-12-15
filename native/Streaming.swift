@preconcurrency import AVFoundation
import Foundation

enum StreamError: Error {
  case model, stream, input, overflow
}

// Use one instance per listening session. Only the consumer of the audio queue
// touches the stream. The microphone tap never runs the recognizer.
final class EnglishStream {
  let model: Int32
  let stream: Int32
  static let format = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
  private var meter: Meter?
  private var current: UInt64?
  private var previous: String = ""

  init(directory: URL, studio: Bool) throws {
    meter = studio ? nil : Meter()
    model = cue_load_speech(directory.path, studio ? 1 : 0)
    guard model >= 0 else { throw StreamError.model }
    stream = moonshine_create_stream(model, 0)
    guard stream >= 0, moonshine_start_stream(model, stream) == 0 else {
      if stream >= 0 { _ = moonshine_free_stream(model, stream) }
      moonshine_free_transcriber(model)
      throw StreamError.stream
    }
  }

  deinit {
    _ = moonshine_free_stream(model, stream)
    moonshine_free_transcriber(model)
  }

  func feed(_ buffer: AVAudioPCMBuffer) throws {
    guard let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 else {
      throw StreamError.input
    }
    if let level = meter?.read(buffer) {
      FileHandle.standardOutput.write(Data("{\"type\":\"level\",\"text\":\(level)}\n".utf8))
    }
    guard
      moonshine_transcribe_add_audio_to_stream(
        model, stream, samples, UInt64(buffer.frameLength), 16000, 0) == 0
    else { throw StreamError.stream }
    try readLines()
  }

  func finish() throws {
    guard moonshine_stop_stream(model, stream) == 0 else { throw StreamError.stream }
    try readLines()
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
      if current != line.id {
        current = line.id
        previous = ""
        emit("onset")
      }
      let text =
        line.text.map { String(cString: $0) }?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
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

func playFixture(_ path: String, into recognizer: EnglishStream) throws {
  let file = try AVAudioFile(forReading: URL(fileURLWithPath: path))
  guard file.length > 0,
    let converter = Resampler(from: file.processingFormat, to: EnglishStream.format),
    let source = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 1024)
  else { throw StreamError.input }
  while file.framePosition < file.length {
    try file.read(into: source)
    if let output = converter.copy(source) { try recognizer.feed(output) }
  }
  // End the phrase through normal silence detection, as a live mic would.
  let silence = AVAudioPCMBuffer(pcmFormat: EnglishStream.format, frameCapacity: 512)!
  silence.frameLength = 512
  silence.floatChannelData![0].initialize(repeating: 0, count: 512)
  for _ in 0..<20 { try recognizer.feed(silence) }
}
