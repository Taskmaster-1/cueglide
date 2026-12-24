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

  // Places on the display for one pixel.
  var unit: CGSize {
    CGSize(width: display.width / size.width, height: display.height / size.height)
  }
  // An area of the picture on the display, and the other way around.
  func frame(_ area: CGRect) -> CGRect {
    CGRect(
      x: display.minX + area.minX * unit.width, y: display.minY + area.minY * unit.height,
      width: area.width * unit.width, height: area.height * unit.height)
  }
  func area(_ frame: CGRect) -> CGRect {
    CGRect(
      x: (frame.minX - display.minX) / unit.width, y: (frame.minY - display.minY) / unit.height,
      width: frame.width / unit.width, height: frame.height / unit.height)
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
  var quiet: TimeInterval
  let limit: TimeInterval
  // Then also wait while the window's page is loading.
  var loads = false
  // Something that was moving before, like a video, says nothing about the step.
  var skipsMotion = true
  static let between = ScreenPace(react: 0.25, quiet: 0.08, limit: 0.7)
  static let result = ScreenPace(react: 0.35, quiet: 0.14, limit: 1.6, loads: true)
  static let patient = ScreenPace(
    react: 2, quiet: 0.3, limit: 3, loads: true, skipsMotion: false)
  // The app has already confirmed the change. Only the picture has to catch up.
  static let known = ScreenPace(react: 0.06, quiet: 0.05, limit: 0.3)

  // A page often has to ask its server first, and comes in several parts. Looking
  // too soon costs a whole turn.
  var onPage: ScreenPace {
    var pace = self
    if loads { (pace.react, pace.quiet) = (max(react, 0.8), max(quiet, 0.2)) }
    return pace
  }

  // Between two steps of one reply. What they aim at was in the picture already,
  // so only a step that can change the view needs a real pause.
  static func between(_ last: ScreenAction, _ next: ScreenAction) -> ScreenPace? {
    switch last {
    case .move, .wait, .look: return nil
    case .type:
      // The arrow keys pick from a list of suggestions, which has to come up first.
      if case .press(let keys) = next, keys.contains(where: isArrow) { return .between }
      return .known
    case .press(let keys): return keys.allSatisfy(isPlain) ? .known : .between
    default: return .between
    }
  }

  private static func isArrow(_ key: String) -> Bool {
    ["UP", "DOWN", "ARROWUP", "ARROWDOWN"].contains(key.uppercased())
  }

  // Moves within what is there. Return, Escape, Space and shortcuts can do more.
  private static func isPlain(_ key: String) -> Bool {
    isArrow(key)
      || ["TAB", "SHIFT", "LEFT", "RIGHT", "ARROWLEFT", "ARROWRIGHT", "HOME", "END", "BACKSPACE"]
        .contains(key.uppercased())
  }

  func isOver(start: TimeInterval, changed: TimeInterval, now: TimeInterval) -> Bool {
    if now - start >= limit { return true }
    return changed >= start ? now - changed >= quiet : now - start >= react
  }
}

// Every fourth pixel of a frame, each way, to find out what looks different.
// macOS only tells which parts were drawn again, and with a small spinner that
// can be a whole window.
struct ScreenSample {
  private static let step = 4
  // Blocks of 16 by 16 pixels.
  private static let side = 4
  let columns: Int
  let rows: Int
  private let values: [UInt8]

  init?(_ frame: CVPixelBuffer) {
    CVPixelBufferLockBaseAddress(frame, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(frame, .readOnly) }
    guard let base = CVPixelBufferGetBaseAddress(frame) else { return nil }
    let columns = CVPixelBufferGetWidth(frame) / Self.step
    let rows = CVPixelBufferGetHeight(frame) / Self.step
    let length = CVPixelBufferGetBytesPerRow(frame)
    values = [UInt8](unsafeUninitializedCapacity: columns * rows) { values, count in
      for row in 0..<rows {
        let line = base.advanced(by: row * Self.step * length)
        // Green says the most about how bright a pixel is.
        for column in 0..<columns {
          values[row * columns + column] = line.load(
            fromByteOffset: column * Self.step * 4 + 1, as: UInt8.self)
        }
      }
      count = columns * rows
    }
    (self.columns, self.rows) = (columns, rows)
  }

  // The blocks that look different, joined along each row, in pixels.
  func changes(since old: ScreenSample) -> [CGRect] {
    let size = CGFloat(Self.side * Self.step)
    guard columns == old.columns, rows == old.rows else {
      return [CGRect(x: 0, y: 0, width: columns * Self.step, height: rows * Self.step)]
    }
    var changes: [CGRect] = []
    values.withUnsafeBufferPointer { new in
      old.values.withUnsafeBufferPointer { old in
        for top in stride(from: 0, to: rows, by: Self.side) {
          var differs = [Bool](repeating: false, count: (columns + Self.side - 1) / Self.side)
          for row in top..<min(top + Self.side, rows) {
            let start = row * columns
            guard memcmp(new.baseAddress! + start, old.baseAddress! + start, columns) != 0 else {
              continue
            }
            for column in 0..<columns
            where abs(Int(new[start + column]) - Int(old[start + column])) > 6 {
              differs[column / Self.side] = true
            }
          }
          var first: Int?
          for (block, isDifferent) in (differs + [false]).enumerated() {
            if isDifferent { first = first ?? block }
            guard !isDifferent, let start = first else { continue }
            first = nil
            changes.append(
              CGRect(
                x: CGFloat(start) * size, y: CGFloat(top / Self.side) * size,
                width: CGFloat(block - start) * size, height: size))
          }
        }
      }
    }
    return changes
  }
}

// Where on the display something changed lately, on a coarse grid.
struct ScreenMotion {
  private static let columns = 16, rows = 10
  private static let slot = 0.1, slots = 6
  private struct Frame {
    let time: TimeInterval
    // The share of the display that changed, for each cell that did.
    let cells: [Int: CGFloat]
    let isWhole: Bool
  }
  private var frames: [Frame] = []

  // Nil if all of it is new.
  mutating func add(_ dirty: [CGRect]?, in size: CGSize, at time: TimeInterval) {
    frames.removeAll { time - $0.time > 4 }
    frames.append(
      Frame(time: time, cells: Self.cells(of: dirty ?? [], in: size), isWhole: dirty == nil))
  }

  // How much of the display these are, without the parts that keep moving.
  func area(of dirty: [CGRect], in size: CGSize, at time: TimeInterval) -> CGFloat {
    let moving = moving(before: time)
    return Self.cells(of: dirty, in: size).reduce(0) {
      $0 + (moving.contains($1.key) ? 0 : $1.value)
    }
  }

  private static func cells(of dirty: [CGRect], in size: CGSize) -> [Int: CGFloat] {
    guard size.width > 0, size.height > 0 else { return [:] }
    let cell = CGSize(
      width: size.width / CGFloat(Self.columns), height: size.height / CGFloat(Self.rows))
    var cells: [Int: CGFloat] = [:]
    for rect in dirty.map({ $0.intersection(CGRect(origin: .zero, size: size)) })
    where !rect.isEmpty {
      for row in Int(rect.minY / cell.height)...min(Int(rect.maxY / cell.height), Self.rows - 1) {
        for column
          in Int(rect.minX / cell.width)...min(Int(rect.maxX / cell.width), Self.columns - 1)
        {
          let area = CGRect(
            x: CGFloat(column) * cell.width, y: CGFloat(row) * cell.height, width: cell.width,
            height: cell.height
          ).intersection(rect)
          cells[row * Self.columns + column, default: 0] +=
            area.width * area.height / (size.width * size.height)
        }
      }
    }
    return cells
  }

  // Cells that changed in most of the moments right before, the last one included.
  private func moving(before start: TimeInterval) -> Set<Int> {
    var seen: [Int: Set<Int>] = [:]
    for frame in frames where frame.time < start && !frame.isWhole {
      let slot = Int((start - frame.time) / Self.slot)
      guard slot < Self.slots else { continue }
      for cell in frame.cells.keys { seen[cell, default: []].insert(slot) }
    }
    return Set(seen.filter { $0.value.count >= 4 && $0.value.contains(0) }.keys)
  }

  // When something last changed that wasn't moving before. Zero if nothing did.
  // A blinking cursor or a small spinner is not the screen reacting.
  func lastChange(since start: TimeInterval) -> TimeInterval {
    let moving = moving(before: start)
    let frame = frames.last { frame in
      guard frame.time >= start else { return false }
      let area = frame.cells.reduce(0) { $0 + (moving.contains($1.key) ? 0 : $1.value) }
      return frame.isWhole || area > 0.004
    }
    return frame?.time ?? 0
  }
}

// Watches one display for as long as a task runs. Only the newest frame is kept,
// in memory. macOS shows its recording indicator the whole time.
final class LiveScreen: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
  private let lock = NSLock()
  private let queue = DispatchQueue(label: "cueglide.screen", qos: .userInteractive)
  private var stream: SCStream?
  private var frame: CVPixelBuffer?
  private var sample: ScreenSample?
  // What the last picture showed.
  private var taken: (sample: ScreenSample, time: TimeInterval)?
  private var changed: TimeInterval = 0
  private var motion = ScreenMotion()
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
        sample = nil
        taken = nil
        changed = 0
        motion = ScreenMotion()
      }
      return stream
    }
    try? await old?.stopCapture()
  }

  // A blinking cursor or a small spinner is not the screen reacting.
  static func matters(_ dirty: [CGRect], in size: CGSize) -> Bool {
    dirty.reduce(0) { $0 + $1.width * $1.height } > size.width * size.height * 0.004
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
    let next = ScreenSample(pixels)
    // Only this queue adds one.
    let last = lock.withLock { self.sample }
    let dirty = last.flatMap { last in next?.changes(since: last) }
    let size = CGSize(width: CVPixelBufferGetWidth(pixels), height: CVPixelBufferGetHeight(pixels))
    let matters = dirty.map { Self.matters($0, in: size) } ?? true
    lock.withLock {
      guard stream === self.stream else { return }
      let now = ProcessInfo.processInfo.systemUptime
      if matters { changed = now }
      motion.add(dirty, in: size, at: now)
      (frame, self.sample) = (pixels, next)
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

  // The same, for a picture. `drift` counts from here.
  func take() throws -> CVPixelBuffer? {
    try lock.withLock {
      if let failure { throw failure }
      taken = sample.map { ($0, ProcessInfo.processInfo.systemUptime) }
      return frame
    }
  }

  // How much of the display looks different since the last picture was taken.
  // Nothing as long as it goes on changing.
  var drift: CGFloat {
    let (sample, taken, motion, size) = lock.withLock {
      let size = frame.map {
        CGSize(width: CVPixelBufferGetWidth($0), height: CVPixelBufferGetHeight($0))
      }
      return (self.sample, self.taken, self.motion, size ?? .zero)
    }
    guard let sample, let taken else { return 0 }
    let now = ProcessInfo.processInfo.systemUptime
    let last = motion.lastChange(since: taken.time)
    guard last > 0, now - last > 0.2 else { return 0 }
    return motion.area(of: sample.changes(since: taken.sample), in: size, at: now)
  }

  func settle(_ pace: ScreenPace, since start: TimeInterval) async throws {
    while true {
      let changed = try lock.withLock {
        if let failure { throw failure }
        return pace.skipsMotion ? motion.lastChange(since: start) : self.changed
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

  // Is there something new along this line? Then this is how much it stands out.
  static func shows(_ line: [CGPoint], _ before: CGImage, _ after: CGImage) -> Int? {
    let area = surroundings(of: line, in: before)
    guard before.width == after.width, before.height == after.height,
      let old = gray(before, area), let new = gray(after, area), old.count == new.count
    else { return nil }
    let marks = marks(along: spots(on: line).map(\.point), in: area) {
      Int(new[$0]) - Int(old[$0])
    }
    guard isEnough(marks.map { $0 > faint }) else { return nil }
    return marks.sorted()[marks.count / 2]
  }

  // Where on this line is there still something on the paper? The color that is
  // most common around it is the paper. Squares on it are paler than the pen.
  private static func marks(
    of line: [CGPoint], _ image: CGImage, pen: Int
  ) -> [(point: CGPoint, isCorner: Bool, isMarked: Bool)] {
    let area = surroundings(of: line, in: image)
    let spots = spots(on: line)
    guard let pixels = gray(image, area) else {
      return spots.map { ($0.point, $0.isCorner, false) }
    }
    var counts = [Int](repeating: 0, count: 256)
    for pixel in pixels { counts[Int(pixel)] += 1 }
    let paper = counts.indices.max { counts[$0] < counts[$1] }!
    let marks = marks(along: spots.map(\.point), in: area) { Int(pixels[$0]) - paper }
    return zip(spots, marks).map { ($0.point, $0.isCorner, $1 > max(faint, pen / 3)) }
  }

  static func has(_ line: [CGPoint], _ image: CGImage, pen: Int = 0) -> Bool {
    isEnough(marks(of: line, image, pen: pen).map(\.isMarked))
  }

  // The parts of a line that aren’t on the paper, as lines of their own. A corner
  // that an app has rounded off isn’t missing.
  static func gaps(in line: [CGPoint], _ image: CGImage, pen: Int = 0) -> [[CGPoint]] {
    let marks = marks(of: line, image, pen: pen)
    var gaps: [[CGPoint]] = []
    var start = 0
    while let first = marks[start...].firstIndex(where: { !$0.isMarked }) {
      let end = marks[first...].firstIndex { $0.isMarked } ?? marks.count
      let part = marks[max(0, first - 1)...min(end, marks.count - 1)]
      if end - first > 4 || end - first == marks.count {
        let corners = part.dropFirst().dropLast().filter(\.isCorner)
        gaps.append(([part.first!] + corners + [part.last!]).map(\.point))
      }
      start = end
    }
    return gaps
  }

  private static let reach = 4
  private static let faint = 12

  private static func surroundings(of line: [CGPoint], in image: CGImage) -> CGRect {
    let box = line.reduce(CGRect.null) { $0.union(CGRect(origin: $1, size: .zero)) }
    return box.insetBy(dx: -CGFloat(reach + 1), dy: -CGFloat(reach + 1)).integral
      .intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
  }

  private static func isEnough(_ marks: [Bool]) -> Bool {
    marks.count(where: \.self) * 2 >= marks.count
  }

  // One every three pixels.
  private static func spots(on line: [CGPoint]) -> [(point: CGPoint, isCorner: Bool)] {
    var spots = [(point: line[0], isCorner: true)]
    for (start, end) in zip(line, line.dropFirst()) {
      let steps = max(1, Int(hypot(end.x - start.x, end.y - start.y) / 3))
      for step in 1...steps {
        let part = CGFloat(step) / CGFloat(steps)
        let point = CGPoint(
          x: start.x + (end.x - start.x) * part, y: start.y + (end.y - start.y) * part)
        spots.append((point, step == steps))
      }
    }
    return spots
  }

  // The largest difference near each of them. This looks a little to both sides,
  // because apps smooth what is drawn by hand.
  private static func marks(
    along points: [CGPoint], in area: CGRect, _ difference: (Int) -> Int
  ) -> [Int] {
    let (width, height) = (Int(area.width), Int(area.height))
    return points.map { point in
      let x = min(max(0, Int(point.x - area.minX)), width - 1)
      let y = min(max(0, Int(point.y - area.minY)), height - 1)
      var most = 0
      for row in max(0, y - reach)...min(height - 1, y + reach) {
        for column in max(0, x - reach)...min(width - 1, x + reach) {
          most = max(most, abs(difference(row * width + column)))
        }
      }
      return most
    }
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
