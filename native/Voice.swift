@preconcurrency import AVFoundation
import Foundation

func emit(_ type: String, _ text: String = "") {
  var message = ["type": type]
  if !text.isEmpty || type == "final" { message["text"] = text }
  guard var data = try? JSONEncoder().encode(message) else { return }
  data.append(10)
  FileHandle.standardOutput.write(data)
}

// AVAudioEngine serializes calls to this tap. Never send the original tap
// buffer out of that callback, as the engine can reuse it immediately.
final class Resampler: @unchecked Sendable {
  private let converter: AVAudioConverter
  private let target: AVAudioFormat
  init?(from source: AVAudioFormat, to target: AVAudioFormat) {
    guard let converter = AVAudioConverter(from: source, to: target) else { return nil }
    self.converter = converter
    self.target = target
    converter.primeMethod = .none
  }

  func copy(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
    let frames = ceil(Double(buffer.frameLength) * target.sampleRate / buffer.format.sampleRate)
    guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: UInt32(frames) + 32) else {
      return nil
    }
    var offset: AVAudioFrameCount = 0
    var error: NSError?
    let state = converter.convert(to: out, error: &error) { packets, status in
      let count = min(packets, buffer.frameLength - offset)
      guard count > 0,
        let slice = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: count)
      else {
        status.pointee = .noDataNow
        return nil
      }
      slice.frameLength = count
      let stride = Int(buffer.format.streamDescription.pointee.mBytesPerFrame)
      for (src, dst) in zip(
        UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList),
        UnsafeMutableAudioBufferListPointer(slice.mutableAudioBufferList))
      {
        memcpy(dst.mData!, src.mData!.advanced(by: Int(offset) * stride), Int(count) * stride)
      }
      offset += count
      status.pointee = .haveData
      return slice
    }
    return state == .error || out.frameLength == 0 ? nil : out
  }

  static func check() {
    let source = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
    let target = AVAudioFormat(
      commonFormat: .pcmFormatInt16, sampleRate: 16000,
      channels: 1, interleaved: false)!
    let buffer = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: 4800)!
    buffer.frameLength = 4800
    for channel in 0..<2 {
      for i in 0..<4800 { buffer.floatChannelData![channel][i] = 0.2 * sin(Float(i) / 8) }
    }
    let resampler = Resampler(from: source, to: target)!
    let converted = resampler.copy(buffer)!
    precondition((1500...1650).contains(converted.frameLength))
    precondition((0..<1000).contains { converted.int16ChannelData![0][$0] > 50 })
    precondition(resampler.copy(buffer) != nil)
  }
}

// Aggregate 50 ms of mono PCM per meter update. No samples leave the helper.
struct Meter {
  private var energy: Float = 0
  private var count = 0

  mutating func read(_ buffer: AVAudioPCMBuffer) -> Int? {
    guard let samples = buffer.floatChannelData?[0] else { return nil }
    for i in 0..<Int(buffer.frameLength) {
      energy += samples[i] * samples[i]
    }
    count += Int(buffer.frameLength)
    guard count >= 800 else { return nil }
    defer {
      energy = 0
      count = 0
    }
    let rms = sqrt(energy / Float(count))
    guard rms.isFinite else { return 0 }
    return Int(min(100, max(0, 100 + 40 * log10(max(rms, 0.0001)))))
  }
}

func listen(_ recognizer: EnglishStream, dictation: Bool) async throws {
  guard await AVCaptureDevice.requestAccess(for: .audio) else {
    emit("error", "Allow microphone access in System Settings › Privacy & Security.")
    return
  }
  let engine = AVAudioEngine()
  let input = engine.inputNode
  let source = input.outputFormat(forBus: 0)
  guard source.sampleRate > 0, source.channelCount > 0,
    let converter = Resampler(from: source, to: EnglishStream.format)
  else { throw StreamError.input }
  // Nil stands for a new start. What came before it was said before it.
  let (audio, queue) = AsyncThrowingStream<AVAudioPCMBuffer?, Error>.makeStream(
    bufferingPolicy: .bufferingOldest(96))
  let activity = recognizer.activity
  DispatchQueue.global().async {
    // EOF means the owner quit. Finish drains already captured speech only
    // when the panel asked for it explicitly.
    while let line = readLine() {
      switch line {
      case "finish" where dictation: queue.finish()
      case "again": queue.yield(nil)
      case "busy": activity.isBusy.store(true, ordering: .relaxed)
      case "free": activity.isBusy.store(false, ordering: .relaxed)
      default: break
      }
    }
    exit(0)
  }
  input.installTap(onBus: 0, bufferSize: 1024, format: source) { buffer, _ in
    guard let copy = converter.copy(buffer) else { return }
    if case .dropped = queue.yield(copy) {
      // Never act on a phrase after losing an unknown section of speech.
      queue.finish(throwing: StreamError.overflow)
    }
  }
  defer {
    input.removeTap(onBus: 0)
    engine.stop()
  }
  try engine.start()
  emit("ready")
  for try await buffer in audio {
    if let buffer {
      try await recognizer.feed(buffer)
    } else {
      try recognizer.restart()
      emit("ready")
    }
  }
  engine.stop()
  try await recognizer.finish()
  emit("done")
}

@main
struct Voice {
  static func main() async {
    let args = CommandLine.arguments
    guard let mode = args.dropFirst().first else { exit(2) }
    if mode == "--draw" {
      guard args.count == 4, let provider = ScreenProvider(rawValue: args[2]),
        [.chatgpt, .claude].contains(provider),
        ProcessInfo.processInfo.environment["CUEGLIDE_LOCAL_ONLY"] != "1",
        ProcessInfo.processInfo.environment["OPENAI_API_KEY"] != ""
      else {
        emit("error", "Usage: --draw chatgpt|claude 'request' with remote providers enabled")
        exit(2)
      }
      do {
        switch try await BrowserDrawing.run(args[3], provider: provider, ears: nil) {
        case .answer(let answer): emit("answer", answer)
        case .elsewhere:
          throw TaskFailure("Name one person whose photo to look for, or leave the photo out.")
        }
      } catch let failure as TaskFailure {
        emit("error", failure.message)
        exit(1)
      } catch {
        emit("error", "Drawing stopped.")
        exit(1)
      }
      return
    }
    if mode == "--control" || mode == "--session" {
      await Computer.run(session: mode == "--session")
      return
    }
    #if COMPUTER_TESTS
      if mode == "--test-subscription", args.count >= 3,
        let provider = ScreenProvider(rawValue: args[2])
      {
        do {
          if args.last == "drawing" {
            try await ScreenTests.draw(provider)
          } else if args.count > 3 {
            try await ScreenTests.ask(provider, args[3])
          } else {
            try await ScreenTests.probe(provider)
          }
        } catch let failure as TaskFailure {
          print(failure.message)
          exit(1)
        } catch {
          print("Provider test failed.")
          exit(1)
        }
        return
      }
      if mode == "--session-rehearsal" {
        await ScreenTests.rehearse()
        return
      }
      if mode == "--test-speed", args.count == 3, let pid = pid_t(args[2]) {
        do { try await SpeedTests.run(pid) } catch {
          print((error as? TaskFailure)?.message ?? "\(error)")
          exit(1)
        }
        return
      }
    #endif
    if mode == "--apps" {
      await Applications.run()
      return
    }
    if mode == "--providers" {
      ScreenProvider.settings()
      return
    }
    if mode == "--claude-mcp" {
      ClaudeBridge.serve()
      return
    }
    if mode == "--claude" { exit(ClaudeBridge.launch()) }
    if mode == "--key" { exit(ModelKey.ask() ? 0 : 1) }
    if mode == "--forget-key" {
      let gone = ScreenControl.forget()
      print(gone ? "Removed. Everything stays on this Mac." : "Couldn’t remove the key.")
      exit(gone ? 0 : 1)
    }
    if mode == "--self-test" {
      Resampler.check()
      SpeechFilter.check()
      Applications.check()
      Computer.check()
      #if COMPUTER_TESTS
        // They don’t depend on each other. With names, only those run.
        let parts: [(name: String, run: @MainActor () async throws -> Void)] = [
          ("phrase", PhraseTests.run), ("computer", ComputerTests.run),
          ("instant", InstantTests.run), ("outline", OutlineTests.run), ("page", PageTests.run),
          ("watch", WatchTests.run), ("screen", ScreenTests.run), ("tabs", TabTests.run),
          ("pictures", PictureTests.run), ("drawing", DrawingTests.run),
          ("tracing", TracingTests.run),
        ]
        let names = args.dropFirst(2)
        do {
          for part in parts where names.isEmpty || names.contains(part.name) {
            try await part.run()
          }
        } catch {
          fatalError("Computer task checks failed: \(error)")
        }
      #endif
      #if STUDIO
        Planner.check()
      #endif
      emit("ok")
      return
    }
    #if STUDIO
      if mode == "--plan" {
        await Planner.run()
        return
      }
    #endif
    let binary = URL(fileURLWithPath: args[0]).standardizedFileURL
    let base = binary.deletingLastPathComponent()
    let resource =
      base.lastPathComponent == "MacOS"
      ? base.deletingLastPathComponent().appendingPathComponent("Resources/English")
      : base.deletingLastPathComponent().appendingPathComponent("moon/medium")
    do {
      let isCommand = mode == "--standby" || mode == "--command-file"
      let second = isCommand ? await SecondEar() : nil
      let recognizer = try EnglishStream(
        directory: resource, studio: mode == "--listen" || mode == "--file", command: isCommand,
        second: second)
      Task { await second?.warm() }
      switch mode {
      case "--probe": emit("installed")
      case "--standby":
        // Park the loaded model behind a pipe. Microphone access is
        // requested only after an explicit user gesture sends "listen".
        emit("warm")
        guard readLine() == "listen" else { return }
        try await listen(recognizer, dictation: true)
      case "--file", "--draft-file", "--command-file":
        guard args.count >= 3 else { exit(2) }
        var paths = args.dropFirst(2)
        var frames: AVAudioFrameCount = 1024
        if mode == "--command-file" && paths.first == "--frames" {
          guard paths.count >= 3, let size = AVAudioFrameCount(args[3]),
            (128...4096).contains(size)
          else { exit(2) }
          frames = size
          paths = paths.dropFirst(2)
        }
        if mode == "--command-file" && paths.first == "--busy" {
          recognizer.activity.isBusy.store(true, ordering: .relaxed)
          paths = paths.dropFirst()
        }
        emit("ready")
        for path in paths {
          if path == "--again" {
            try recognizer.restart()
            emit("ready")
          } else {
            try await playFixture(path, into: recognizer, frames: frames)
          }
        }
        try await recognizer.finish()
        if mode != "--file" { emit("done") }
      case "--listen", "--dictate": try await listen(recognizer, dictation: mode == "--dictate")
      default: exit(2)
      }
    } catch StreamError.model {
      emit("error", "English speech model unavailable. Rebuild the app.")
      exit(1)
    } catch {
      emit("error", "Speech stopped. Check the audio input and try again.")
      exit(1)
    }
  }
}
