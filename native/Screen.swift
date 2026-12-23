import AppKit
import ScreenCaptureKit
import VideoToolbox
import Vision

// What the model sees, with what is needed to turn its pixels into places on the display.
struct ScreenPicture {
  var jpeg: Data
  let size: CGSize
  let display: CGRect
  // The controls of the front window, when the app describes them.
  var outline: Outline?

  var url: String { "data:image/jpeg;base64," + jpeg.base64EncodedString() }

  func place(_ pixel: CGPoint) -> CGPoint? {
    guard pixel.x >= 0, pixel.y >= 0, pixel.x <= size.width, pixel.y <= size.height else {
      return nil
    }
    let x = min(pixel.x, size.width - 1) + 0.5
    let y = min(pixel.y, size.height - 1) + 0.5
    return CGPoint(
      x: display.minX + x * display.width / size.width,
      y: display.minY + y * display.height / size.height)
  }

  func pixel(_ place: CGPoint) -> CGPoint? {
    guard display.contains(place) else { return nil }
    return CGPoint(
      x: ((place.x - display.minX) * size.width / display.width).rounded(.down),
      y: ((place.y - display.minY) * size.height / display.height).rounded(.down))
  }

  // About 1600 pixels across suits the model. Small text stops being readable
  // much below 0.85 of a point, so a very wide display gets a bigger picture.
  static func size(for display: CGSize) -> CGSize {
    let scale = min(1, max(1600 / display.width, 0.85))
    return CGSize(
      width: (display.width * scale).rounded(), height: (display.height * scale).rounded())
  }
}

// How long to give the screen: to react at all, to stop moving, and in total.
struct ScreenPace {
  var react: TimeInterval
  let quiet: TimeInterval
  let limit: TimeInterval
  // Then also wait while the window's page is loading.
  var loads = false
  static let between = ScreenPace(react: 0.25, quiet: 0.08, limit: 0.7)
  static let result = ScreenPace(react: 0.35, quiet: 0.14, limit: 1.6, loads: true)
  static let patient = ScreenPace(react: 2, quiet: 0.3, limit: 3, loads: true)
  // The app has already confirmed the change. Only the picture has to catch up.
  static let known = ScreenPace(react: 0.06, quiet: 0.05, limit: 0.3)

  // A page often has to ask its server first. Looking too soon costs a whole turn.
  var onPage: ScreenPace {
    var pace = self
    if loads { pace.react = max(react, 0.8) }
    return pace
  }

  func isOver(start: TimeInterval, changed: TimeInterval, now: TimeInterval) -> Bool {
    if now - start >= limit { return true }
    return changed >= start ? now - changed >= quiet : now - start >= react
  }
}

// Watches one display for as long as a task runs. Only the newest frame is kept,
// in memory. macOS shows its recording indicator the whole time.
final class LiveScreen: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
  private let lock = NSLock()
  private let queue = DispatchQueue(label: "cueglide.screen", qos: .userInteractive)
  private var stream: SCStream?
  private var frame: CVPixelBuffer?
  private var changed: TimeInterval = 0
  private var failure: TaskFailure?

  func start(_ filter: SCContentFilter, size: CGSize) async throws {
    await stop()
    let config = SCStreamConfiguration()
    config.width = Int(size.width)
    config.height = Int(size.height)
    config.minimumFrameInterval = CMTime(value: 1, timescale: 30)
    config.pixelFormat = kCVPixelFormatType_32BGRA
    config.colorSpaceName = CGColorSpace.sRGB
    config.queueDepth = 5
    config.showsCursor = false
    config.capturesAudio = false
    let stream = SCStream(filter: filter, configuration: config, delegate: self)
    try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
    lock.withLock {
      self.stream = stream
      failure = nil
    }
    do { try await stream.startCapture() } catch {
      lock.withLock { self.stream = nil }
      throw error
    }
  }

  func stop() async {
    let old = lock.withLock {
      defer {
        stream = nil
        frame = nil
        changed = 0
      }
      return stream
    }
    try? await old?.stopCapture()
  }

  // A blinking cursor or a small spinner is not the screen reacting.
  static func matters(_ dirty: [CGRect], in size: CGSize) -> Bool {
    let area = dirty.reduce(0) { $0 + $1.width * $1.height }
    return dirty.isEmpty || area > size.width * size.height * 0.004
  }

  func stream(
    _ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType
  ) {
    guard type == .screen, sample.isValid, let pixels = sample.imageBuffer,
      let info =
        (CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
        as? [[SCStreamFrameInfo: Any]])?.first,
      let status = info[.status] as? Int, status == SCFrameStatus.complete.rawValue
    else { return }
    let dirty = (info[.dirtyRects] as? [CFDictionary] ?? []).compactMap {
      CGRect(dictionaryRepresentation: $0)
    }
    let size = CGSize(width: CVPixelBufferGetWidth(pixels), height: CVPixelBufferGetHeight(pixels))
    let matters = Self.matters(dirty, in: size)
    lock.withLock {
      guard stream === self.stream else { return }
      if frame == nil || matters { changed = ProcessInfo.processInfo.systemUptime }
      frame = pixels
    }
  }

  func stream(_ stream: SCStream, didStopWithError error: Error) {
    // Stopping the recording from the menu bar is the user saying stop.
    let ended = (error as NSError).code == SCStreamError.userStopped.rawValue
    lock.withLock {
      guard stream === self.stream else { return }
      failure = TaskFailure(
        ended ? "Stopped from the menu bar." : "Couldn’t keep watching the screen. Try again.")
      self.stream = nil
    }
  }

  var lastChange: TimeInterval { lock.withLock { changed } }

  func latest() throws -> CVPixelBuffer? {
    try lock.withLock {
      if let failure { throw failure }
      return frame
    }
  }

  func settle(_ pace: ScreenPace, since start: TimeInterval) async throws {
    while true {
      let changed = try lock.withLock {
        if let failure { throw failure }
        return self.changed
      }
      let now = ProcessInfo.processInfo.systemUptime
      if pace.isOver(start: start, changed: changed, now: now) { return }
      try await Task.sleep(for: .milliseconds(12))
    }
  }
}

enum Pixels {
  static func image(_ buffer: CVPixelBuffer) throws -> CGImage {
    var image: CGImage?
    VTCreateCGImageFromCVPixelBuffer(buffer, options: nil, imageOut: &image)
    guard let image else { throw TaskFailure("Couldn’t read the screen.") }
    return image
  }

  // As readable as PNG at this quality, smaller, and several times faster to make.
  static func jpeg(_ image: CGImage) throws -> Data {
    let data = NSMutableData()
    guard
      let output = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil)
    else { throw TaskFailure("Couldn’t read the screen.") }
    CGImageDestinationAddImage(
      output, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
    guard CGImageDestinationFinalize(output) else { throw TaskFailure("Couldn’t read the screen.") }
    return data as Data
  }

  private static func gray(_ image: CGImage, _ area: CGRect) -> [UInt8]? {
    let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
    guard let part = image.cropping(to: area.intersection(bounds)) else { return nil }
    var pixels = [UInt8](repeating: 0, count: part.width * part.height)
    let drawn = pixels.withUnsafeMutableBytes { bytes in
      let context = CGContext(
        data: bytes.baseAddress, width: part.width, height: part.height, bitsPerComponent: 8,
        bytesPerRow: part.width, space: CGColorSpaceCreateDeviceGray(),
        bitmapInfo: CGImageAlphaInfo.none.rawValue)
      context?.draw(part, in: CGRect(x: 0, y: 0, width: part.width, height: part.height))
      return context != nil
    }
    return drawn ? pixels : nil
  }

  // Did the spot the model chose change after it looked? Pages shift while loading.
  static func differ(_ before: CGImage, _ after: CGImage, near point: CGPoint) -> Bool {
    let area = CGRect(x: point.x - 26, y: point.y - 13, width: 52, height: 26).integral
    guard before.width == after.width, before.height == after.height,
      let old = gray(before, area), let new = gray(after, area), old.count == new.count,
      !old.isEmpty
    else { return false }
    let total = zip(old, new).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }
    return Double(total) / Double(old.count) > 10
  }

  // Many apps describe their buttons poorly or not at all. Read what is written there.
  static func text(in image: CGImage, near point: CGPoint) -> String {
    let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
    let area = CGRect(x: point.x - 170, y: point.y - 28, width: 340, height: 56)
      .integral.intersection(bounds)
    guard let part = image.cropping(to: area) else { return "" }
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.usesLanguageCorrection = false
    try? VNImageRequestHandler(cgImage: part).perform([request])
    let at = CGPoint(x: point.x - area.minX, y: point.y - area.minY)
    let near = (request.results ?? []).compactMap { line -> (String, CGFloat)? in
      let box = VNImageRectForNormalizedRect(line.boundingBox, part.width, part.height)
      let rect = CGRect(
        x: box.minX, y: CGFloat(part.height) - box.maxY, width: box.width, height: box.height)
      // Allow for the padding around a button's name.
      guard rect.insetBy(dx: -26, dy: -12).contains(at) else { return nil }
      return line.topCandidates(1).first.map { ($0.string, abs(rect.midY - at.y)) }
    }
    return near.min { $0.1 < $1.1 }?.0 ?? ""
  }
}
