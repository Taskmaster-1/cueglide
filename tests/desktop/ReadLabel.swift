import AppKit

// Exercise real local text recognition without capturing any desktop pixels.
@main
struct ReadLabel {
  @MainActor static func main() throws {
    let sample = NSImage(size: NSSize(width: 720, height: 400))
    sample.lockFocus()
    NSColor.white.setFill()
    CGRect(origin: .zero, size: sample.size).fill()
    let style: [NSAttributedString.Key: Any] = [
      .font: NSFont.systemFont(ofSize: 32, weight: .medium),
      .foregroundColor: NSColor.black,
    ]
    for (text, y) in [("Project Atlas", 315), ("Continue", 205), ("Continue", 80)] {
      (text as NSString).draw(at: CGPoint(x: 60, y: y), withAttributes: style)
    }
    sample.unlockFocus()
    let image = sample.cgImage(forProposedRect: nil, context: nil, hints: nil)!
    let frame = CGRect(x: -850, y: 133, width: 720, height: 400)
    let hit = try WindowText.locate("project atlas", in: image, frame: frame)
    let duplicate = try WindowText.locate("Continue", in: image, frame: frame)
    let partial = try WindowText.locate("Project", in: image, frame: frame)
    guard let hit, hit.contains(CGPoint(x: -722, y: 200)), duplicate == nil, partial == nil else {
      fatalError("Expected one exact label on the left display and no ambiguous match.")
    }
    print("Local OCR found the exact label, mapped its bounds and rejected ambiguous and partial text")
  }
}
