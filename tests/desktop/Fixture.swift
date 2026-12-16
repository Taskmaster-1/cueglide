import AppKit

@MainActor
final class Workspace: NSObject {
  let window = NSWindow(
    contentRect: NSRect(x: 0, y: 0, width: 420, height: 310),
    styleMask: [.titled], backing: .buffered, defer: false)
  let search = NSTextView(frame: NSRect(x: 16, y: 222, width: 388, height: 32))
  let editor = NSTextView(frame: NSRect(x: 16, y: 14, width: 388, height: 56))
  let check = NSButton(checkboxWithTitle: "Spelling", target: nil, action: nil)
  let scroller = NSScrollView(frame: NSRect(x: 16, y: 84, width: 388, height: 122))
  private var create = NSButton()
  var created = 0
  override init() {
    super.init()
    window.title = "Cueglide test · temporary workspace"
    create = NSButton(title: "New Card", target: self, action: #selector(newCard))
    create.frame = NSRect(x: 12, y: 264, width: 130, height: 32)
    check.frame = NSRect(x: 166, y: 264, width: 180, height: 32)
    search.setAccessibilityLabel("Search")
    search.isAutomaticSpellingCorrectionEnabled = false
    search.isAutomaticTextReplacementEnabled = false
    search.textContainer?.containerSize = NSSize(width: 380, height: 1_000_000)
    editor.setAccessibilityLabel("Body")
    editor.isHidden = true
    scroller.scrollerStyle = .legacy
    scroller.hasVerticalScroller = true
    let list = NSTextView(frame: NSRect(x: 0, y: 0, width: 350, height: 1800))
    list.isEditable = false
    list.string = (1...100).map { "Sample row \($0)" }.joined(separator: "\n")
    scroller.documentView = list
    for view in [create, check, search, scroller, editor] as [NSView] {
      window.contentView!.addSubview(view)
    }
    if CommandLine.arguments.contains("--typing") {
      window.title = "Cueglide · 60-second typing test"
      search.frame = NSRect(x: 16, y: 16, width: 388, height: 278)
      search.isVerticallyResizable = true
      let area = NSScrollView(frame: search.frame)
      area.hasVerticalScroller = true
      area.documentView = search
      window.contentView!.addSubview(area)
    }
    window.center()
    window.makeKeyAndOrderFront(nil)
    window.makeFirstResponder(create)
  }
  @objc func newCard() {
    created += 1
    window.title = "Card \(created)"
    editor.isHidden = false
    editor.string = ""
    window.makeFirstResponder(editor)
  }
  func report(_ command: String) {
    if command == "swap" {
      let original = create
      create = NSButton(title: original.title, target: self, action: #selector(newCard))
      create.frame = original.frame.offsetBy(dx: 8, dy: 0)
      window.contentView!.replaceSubview(original, with: create)
    }
    if command == "select" {
      window.makeFirstResponder(search)
      search.selectAll(nil)
    }
    var state = snapshot()
    state["active"] = NSApp.isActive
    print(String(decoding: try! JSONSerialization.data(withJSONObject: state), as: UTF8.self))
    fflush(stdout)
  }

  func snapshot() -> [String: Any] {
    [
      "cards": created, "body": editor.string, "search": search.string,
      "checked": check.state == .on, "scrolled": scroller.contentView.bounds.origin.y > 0,
    ]
  }

  func finish() {
    print(String(decoding: try! JSONSerialization.data(withJSONObject: snapshot()), as: UTF8.self))
    fflush(stdout)
    NSApp.terminate(nil)
  }
}

@main struct Demo {
  @MainActor static func main() {
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    let workspace = Workspace()
    DispatchQueue.main.asyncAfter(deadline: .now() + 80) { workspace.finish() }
    DispatchQueue.global().async {
      while let command = readLine(), command != "done" {
        DispatchQueue.main.async { workspace.report(command) }
      }
      DispatchQueue.main.async { workspace.finish() }
    }
    app.run()

  }
}
