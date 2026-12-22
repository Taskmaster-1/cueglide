import AppKit

// Exercise real local text recognition without capturing any desktop pixels.
@main
struct ReadLabel {
  static func selectors() throws {
    // The traversal order is deliberately different from the layout.
    let labels = ["Save", "Save", "Save", "Cancel", "Last Name", "Name"]
    let roles = ["AXButton", "AXButton", "AXButton", "AXButton", "AXTextField", "AXTextField"]
    let boxes = [(10, 95), (110, 9), (10, 10), (110, 95), (120, 150), (120, 230)].map {
      CGRect(x: $0.0, y: $0.1, width: 75, height: 30)
    }
    func match(_ query: String, pointer: CGPoint? = nil, guidance: Bool = true) -> Int? {
      try? LabelQuery.resolve(
        query, labels: labels, roles: roles, pointer: pointer, guidance: guidance
      ) {
        boxes[$0]
      }
    }
    precondition(
      LabelQuery.candidates("the second Save button") == [
        "the second Save button", "second Save button", "Save button", "Save",
      ])
    precondition(match("Save") == nil && match("the first Save") == 2)
    precondition(match("the second Save button") == 1 && match("last Save") == 0)
    precondition(match("fourth Save") == nil && match("second Save link") == nil)
    precondition(match("Save on the left") == nil && match("rightmost Save") == 1)
    precondition(match("Last Name") == 4 && match("the Last Name") == 4)
    precondition(match("Save above Cancel") == 1 && match("Save to the left of Cancel") == 0)
    precondition(match("Save below Cancel") == nil && match("Cancel below Save") == nil)
    precondition(match("Save near my cursor", pointer: .init(x: 44, y: 94)) == 0)
    precondition(match("Save near the pointer", pointer: .init(x: 98, y: 19)) == nil)
    precondition(match("Save near the pointer", pointer: .init(x: 600, y: 600)) == nil)
    precondition(match("Save above Cancel", guidance: false) == nil)
    precondition(match("Save near my cursor", pointer: .zero, guidance: false) == nil)
    do {
      _ = try LabelQuery.resolve("second Save", labels: labels) { _ in boxes[0] }
      fatalError("Overlapping controls have no unique order.")
    } catch LabelQuery.Failure.ambiguous {}
  }

  @MainActor static func main() throws {
    try selectors()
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
    let first = try WindowText.locate("Continue below Project Atlas", in: image, frame: frame)
    let second = try WindowText.locate("the second Continue", in: image, frame: frame)
    let near = try WindowText.locate(
      "Continue near the cursor", in: image, frame: frame, pointer: CGPoint(x: -722, y: 430))
    guard let first, let second, let near,
      first.contains(CGPoint(x: -722, y: 305)), second.contains(CGPoint(x: -722, y: 430)),
      near.contains(CGPoint(x: -722, y: 430))
    else { fatalError("Expected first, second and nearest matches on the left display.") }
    guard let hit, hit.contains(CGPoint(x: -722, y: 200)), duplicate == nil, partial == nil else {
      fatalError("Expected one exact label on the left display and no ambiguous match.")
    }
    print(
      "Verified exact labels, visual order, relative positions, cursor distance and ambiguity checks"
    )
  }
}
