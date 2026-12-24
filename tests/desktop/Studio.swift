import AppKit

// A photo, paper to draw on and a button that asks for a file. They show if the
// real mouse, pictures of the real screen and macOS’s own file chooser work.
@MainActor
final class Studio: NSObject, Scene {
  final class Paper: NSView {
    var strokes: [[NSPoint]] = []
    private var moves = 0
    override var isFlipped: Bool { true }

    private func add(_ event: NSEvent) {
      strokes[strokes.count - 1].append(convert(event.locationInWindow, from: nil))
      needsDisplay = true
    }
    override func mouseDown(with event: NSEvent) {
      strokes.append([])
      add(event)
    }
    override func mouseDragged(with event: NSEvent) {
      add(event)
      // Now and then it is busy, like any app.
      moves += 1
      if moves % 40 == 0 { Thread.sleep(forTimeInterval: 0.25) }
    }
    override func mouseUp(with event: NSEvent) { add(event) }

    override func draw(_ dirty: NSRect) {
      NSColor.white.setFill()
      bounds.fill()
      NSColor.black.setStroke()
      for stroke in strokes {
        let path = NSBezierPath()
        path.lineWidth = 1.5
        path.move(to: stroke[0])
        for point in stroke.dropFirst() { path.line(to: point) }
        path.stroke()
      }
    }
  }

  // A head and shoulders, from the top left, in parts of the photo.
  static let shapes = [
    CGRect(x: 0.28, y: 0.12, width: 0.44, height: 0.44),
    CGRect(x: 0.16, y: 0.64, width: 0.68, height: 0.26),
  ]

  let window = NSWindow(
    contentRect: NSRect(x: 0, y: 0, width: 880, height: 500), styleMask: [.titled],
    backing: .buffered, defer: false)
  let photo = NSImageView(frame: NSRect(x: 20, y: 90, width: 300, height: 390))
  let paper = Paper(frame: NSRect(x: 350, y: 90, width: 510, height: 390))
  let chosen = NSTextField(labelWithString: "Nothing chosen")
  private var file: URL?
  private var presses = 0

  override init() {
    super.init()
    window.title = "Cueglide test · photo and paper"
    let button = NSButton(title: "Choose file", target: self, action: #selector(choose))
    button.frame = NSRect(x: 14, y: 30, width: 140, height: 32)
    chosen.frame = NSRect(x: 180, y: 36, width: 660, height: 20)
    photo.image = NSImage(size: photo.frame.size, flipped: true, drawingHandler: Self.paint)
    photo.setAccessibilityLabel("Photo of a person")
    for view in [photo, paper, button, chosen] as [NSView] { window.contentView!.addSubview(view) }
    window.center()
    window.makeKeyAndOrderFront(nil)
  }

  private static func paint(_ frame: NSRect) -> Bool {
    NSColor(white: 0.9, alpha: 1).setFill()
    frame.fill()
    let parts = shapes.map { part in
      NSRect(
        x: part.minX * frame.width, y: part.minY * frame.height, width: part.width * frame.width,
        height: part.height * frame.height)
    }
    NSColor(red: 0.8, green: 0.55, blue: 0.4, alpha: 1).setFill()
    NSBezierPath(ovalIn: parts[0]).fill()
    NSColor(red: 0.2, green: 0.35, blue: 0.6, alpha: 1).setFill()
    parts[1].fill()
    return true
  }

  @objc private func choose() {
    presses += 1
    // Longer than Cueglide waits for an answer.
    Thread.sleep(forTimeInterval: 0.5)
    let panel = NSOpenPanel()
    panel.beginSheetModal(for: window) { [weak self] answer in
      guard let self, answer == .OK, let url = panel.url else { return }
      file = url
      chosen.stringValue = url.lastPathComponent
    }
  }

  // From the top left of the main display, like the mouse and the pictures.
  private func place(_ view: NSView) -> [Double] {
    let frame = window.convertToScreen(view.convert(view.bounds, to: nil))
    let height = NSScreen.screens[0].frame.height
    return [frame.minX, height - frame.maxY, frame.width, frame.height].map(Double.init)
  }

  // How far a picture is from the photo, from 0 to 1, and its size.
  private func compare(_ path: String) -> [String: Any] {
    func pixels(_ image: NSImage?) -> [UInt8] {
      let (width, height) = (150, 195)
      var bytes = [UInt8](repeating: 0, count: width * height * 4)
      let context = CGContext(
        data: &bytes, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
      if let picture = image?.cgImage(forProposedRect: nil, context: nil, hints: nil) {
        context.interpolationQuality = .high
        context.draw(picture, in: CGRect(x: 0, y: 0, width: width, height: height))
      }
      return bytes
    }
    let image = NSImage(contentsOfFile: path)
    let (one, two) = (pixels(image), pixels(photo.image))
    let sum = zip(one, two).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }
    let bitmap = image?.representations.first
    return [
      "difference": Double(sum) / Double(one.count * 255), "width": bitmap?.pixelsWide ?? 0,
      "height": bitmap?.pixelsHigh ?? 0,
    ]
  }

  func report(_ command: String) -> [String: Any] {
    if command.hasPrefix("compare ") { return compare(String(command.dropFirst(8))) }
    let scale = window.backingScaleFactor
    return [
      "photo": place(photo), "paper": place(paper), "scale": Double(scale),
      "screen": [NSScreen.screens[0].frame.width, NSScreen.screens[0].frame.height],
      "shapes": Self.shapes.map { [$0.minX, $0.minY, $0.width, $0.height] },
      "strokes": paper.strokes.map { $0.map { [$0.x, $0.y] } }, "file": file?.path ?? "",
      "presses": presses,
    ]
  }
}

// Stands in for Cueglide’s own panel, which lies on top of everything.
@MainActor
final class Cover: NSObject, Scene {
  let panel: NSPanel

  // From the top left of the main display.
  init(over place: String) {
    let part = place.split(separator: ",").map { Double($0)! }
    let frame = NSRect(
      x: part[0], y: NSScreen.screens[0].frame.height - part[1] - part[3], width: part[2],
      height: part[3])
    panel = NSPanel(
      contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
      defer: false)
    panel.backgroundColor = .black
    panel.level = .floating
    panel.ignoresMouseEvents = true
    panel.orderFrontRegardless()
  }

  func report(_ command: String) -> [String: Any] { [:] }
}
