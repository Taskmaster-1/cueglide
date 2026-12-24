import AppKit
import ApplicationServices

private func expect(
  _ value: Bool, _ about: @autoclosure () -> String = "", line: UInt = #line
) {
  if !value { fatalError("Watch test failed on line \(line). \(about())") }
}

// Waits for a pretend window that changes in the meantime. Nothing here asks macOS anything.
@MainActor
enum WatchTests {
  private typealias Node = SampleForm.Node

  static func run() async throws {
    try await controls()
    try await pages()
    try await texts()
    names()
  }

  private static func page(_ address: String, _ children: [Node], loaded: Bool = true) -> Node {
    let page = Node("AXWebArea", "", children)
    page.about["AXURL"] = URL(string: address)! as NSURL
    page.about["AXLoaded"] = loaded as NSNumber
    page.frame = CGRect(x: 0, y: 0, width: 400, height: 300)
    return page
  }

  @MainActor
  private final class Stage {
    let app: SampleForm
    // When the picture last changed.
    var changed: TimeInterval = 0
    var goes = true
    var isThere = true
    private(set) lazy var watch = WindowWatch(
      front: { [unowned self] in
        isThere ? .init(access: app, window: OutlineReader.front(app)!) : nil
      }, lastChange: { [unowned self] in changed },
      patience: .init(
        still: 0.15, calm: 0.06, visit: 0.6, total: 0.5, load: 0.15, settle: 0.08),
      clock: .init(now: { [unowned self] in now }, pause: { [unowned self] in pass($0) }))

    init(_ children: [Node]) { app = SampleForm(children) }

    // Time passes only while the watch waits.
    private(set) var now: TimeInterval = 1000
    private var changes: [(time: TimeInterval, change: () -> Void)] = []
    func after(_ seconds: Double, _ change: @escaping () -> Void) {
      changes.append((now + seconds, change))
    }
    private func pass(_ seconds: TimeInterval) {
      now += seconds
      for next in changes.filter({ $0.time <= now }) {
        next.change()
        changed = next.time
      }
      changes.removeAll { $0.time <= now }
    }

    // The label and place of what was found, or why nothing was, and how long it took.
    func find(_ step: ControlStep) async throws -> (
      element: AXUIElement?, problem: String, time: TimeInterval
    ) {
      let start = now
      do {
        let found = try await watch.find(step) { self.goes }
        expect(found.app == "Sample")
        return (found.control.element, "", now - start)
      } catch let failure as TaskFailure { return (nil, failure.message, now - start) }
    }
    func see(_ text: String) async throws -> String {
      do { try await watch.see(text) { self.goes } } catch let failure as TaskFailure {
        return failure.message
      }
      return ""
    }
  }

  private static func controls() async throws {
    // A menu that opens a moment after the press.
    let share = Node(kAXButtonRole, "Share")
    let menu = Stage([share])
    let copy = Node(kAXMenuItemRole, "Copy link")
    menu.watch.start(before: [.press("Copy link")], visit: .none)
    menu.after(0.05) { menu.app.window.children.append(Node(kAXMenuRole, "", [copy])) }
    var result = try await menu.find(.press("Copy link"))
    expect(result.element == copy.element && (0.05..<0.2).contains(result.time), "\(result)")

    // Nothing by that name. It gives up soon, and sooner if nothing was pressed.
    menu.changed = 0
    menu.watch.start(before: [.press("Export")], visit: .none)
    result = try await menu.find(.press("Export"))
    expect(result.problem == "there is no “Export”." && result.time > 0.14, "\(result)")
    menu.watch.start(from: nil)
    result = try await menu.find(.press("Export"))
    expect(result.element == nil && (0.05..<0.14).contains(result.time), "\(result)")
    // One that is there needs no wait, only a second look.
    result = try await menu.find(.press("copy link"))
    expect(result.element == copy.element && result.time < 0.06, "\(result)")
    // Speaking or taking the mouse stops it.
    menu.goes = false
    result = try await menu.find(.press("Copy link"))
    expect(result.problem == "the user took over.")
    menu.goes = true
    menu.isThere = false
    expect(try await menu.find(.press("Copy link")).problem == "there is no window to work in.")

    // “Next” is on this page and on the one after it. Only the new one counts.
    let first = Node(kAXButtonRole, "Next")
    let second = Node(kAXButtonRole, "Next")
    let street = Node(kAXTextFieldRole, "Street address")
    let form = Stage([page("https://shop.example/1", [first])])
    form.watch.start(before: [.fill("Street", "Main St 5"), .press("Next")], visit: .none)
    form.after(0.05) {
      form.app.window.children = [page("https://shop.example/2", [street, second])]
    }
    expect(try await form.find(.press("Next")).element == second.element)
    // A field goes by the first words of its name. A button doesn’t.
    result = try await form.find(.fill("Street", ""))
    expect(result.element == street.element, "\(result)")
    expect(try await form.find(.press("Street")).problem == "there is no “Street”.")
    // The same button can also stay, and then it counts after a moment.
    form.changed = 0
    form.watch.start(before: [.press("Next")], visit: .none)
    result = try await form.find(.press("Next"))
    expect(result.element == second.element && result.time > 0.08, "\(result)")

    // A button can be there before it can be used, or twice.
    second.about[kAXEnabledAttribute] = kCFBooleanFalse
    form.after(0.05) { second.about[kAXEnabledAttribute] = kCFBooleanTrue }
    form.watch.start(from: nil)
    result = try await form.find(.press("Next"))
    expect(result.element == second.element && result.time > 0.05, "\(result)")
    form.app.window.children = [page("https://shop.example/3", [first, second])]
    expect(
      try await form.find(.press("Next")).problem
        == "there are 2 controls named “Next”. Use their numbers.")
    // The one in view is meant.
    first.frame.origin.y = 4000
    expect(try await form.find(.press("Next")).element == second.element)
    // A field is not a button, whatever it is called.
    expect(try await form.find(.fill("Next", "a")).problem == "there is no “Next”.")
  }

  private static func pages() async throws {
    let next = Node(kAXButtonRole, "Save")
    let old = page("https://mail.example/inbox", [Node("AXLink", "Home")])
    let new = page("https://www.example.com/new", [next], loaded: false)
    let stage = Stage([old])
    let wanted = WindowWatch.Visit.certain(URL(string: "https://example.com/new")!)

    func visit(_ visit: WindowWatch.Visit) async throws -> (came: Bool, time: TimeInterval) {
      stage.watch.start(before: [], visit: visit)
      let start = stage.now
      return (try await stage.watch.arrives { true }, stage.now - start)
    }
    // The old page, then none, then the new one, which takes a moment to load.
    stage.after(0.05) { stage.app.window.children = [] }
    stage.after(0.1) { stage.app.window.children = [new] }
    stage.after(0.2) { new.about["AXLoaded"] = true as NSNumber }
    var result = try await visit(wanted)
    expect(result.came && result.time > 0.2, "\(result)")
    expect(stage.watch.hasPage)

    // The first control of a page that is still loading is there too early.
    stage.app.window.children = [old]
    new.about["AXLoaded"] = false as NSNumber
    stage.watch.start(before: [.press("Save")], visit: wanted)
    stage.after(0.05) { stage.app.window.children = [new] }
    stage.after(0.12) { new.about["AXLoaded"] = true as NSNumber }
    let found = try await stage.find(.press("Save"))
    expect(found.element == next.element && found.time > 0.12, "\(found)")
    // Loading can end long after it would have given up on a missing control.
    stage.app.window.children = [old]
    new.about["AXLoaded"] = false as NSNumber
    stage.watch.start(before: [.press("Save")], visit: .likely)
    stage.after(0.18) { stage.app.window.children = [new] }
    stage.after(0.28) { new.about["AXLoaded"] = true as NSNumber }
    let late = try await stage.find(.press("Save"))
    expect(late.element == next.element && late.time > 0.27, "\(late)")
    // But not for long.
    new.about["AXLoaded"] = false as NSNumber
    let slow = try await stage.find(.press("Save"))
    expect(slow.element == next.element && (0.14..<0.4).contains(slow.time), "\(slow)")

    // It is there and loaded, but nothing is on it yet.
    let frame = Node(kAXGroupRole)
    let empty = page("https://www.example.com/new", [frame])
    stage.app.window.children = [old]
    stage.after(0.03) { stage.app.window.children = [empty] }
    stage.after(0.2) { frame.children = [next] }
    result = try await visit(wanted)
    expect(result.came && (0.2..<0.3).contains(result.time), "\(result)")
    // Some pages stay that way.
    frame.children = []
    stage.app.window.children = [old]
    stage.after(0.03) { stage.app.window.children = [empty] }
    result = try await visit(wanted)
    expect(result.came && (0.48..<0.6).contains(result.time), "\(result)")

    // It never comes, or an error does.
    new.about["AXLoaded"] = true as NSNumber
    result = try await visit(wanted)
    expect(!result.came && result.time > 0.55, "\(result)")
    stage.after(0.05) {
      stage.app.window.children = [page("chrome-error://chromewebdata/", [next])]
    }
    expect(try await !visit(wanted).came)
    // A browser comes to the front with its old page first. The address leads on to another site.
    stage.app.window.children = [Node(kAXButtonRole, "Reply")]
    let tab = page("https://news.example.org/", [next])
    stage.after(0.02) { stage.app.window.children = [tab] }
    stage.after(0.12) {
      stage.app.window.children = [page("https://login.example.net/", [next])]
    }
    result = try await visit(wanted)
    expect(result.came && result.time > 0.12, "\(result)")
    // A link that opened something on the same page instead.
    stage.after(0.02) { stage.app.window.children[0].children.append(Node(kAXButtonRole, "OK")) }
    result = try await visit(.likely)
    expect(!result.came, "\(result)")

    let list = Outline(
      app: "Sample", window: stage.app.window.element, page: .init(element: tab.element), found: []
    ) { $0 }
    expect(!stage.watch.isInFront(list))
    stage.app.window.children = [tab]
    expect(stage.watch.isInFront(list))
    let here = Outline.Page(element: tab.element, address: "https://example.com/a?b=1#top")
    func leaves(_ address: String, _ kind: Outline.Kind = .link) -> Bool {
      here.isLeft(
        by: .init(element: tab.element, role: "", kind: kind, label: "", address: address))
    }
    // Chromium’s own window has pages as well. The one in the tab is meant.
    let bar = page(
      "chrome://omnibox-popup.top-chrome/omnibox_popup.html", [Node(kAXButtonRole, "Dismiss")])
    let settings = page("chrome://settings/", [Node(kAXButtonRole, "Reset")])
    for (shown, wanted) in [([bar, tab], tab), ([bar, settings], settings), ([bar], bar)] {
      let browser = SampleForm(shown)
      let reader = OutlineReader(access: browser, bounds: .infinite, budget: 9)
      let window = OutlineReader.front(browser)!
      expect(reader.page(in: window)?.element == wanted.element)
      expect(reader.read(window).page?.element == wanted.element)
      expect(reader.page(in: window)?.isInternal == (shown.count == 1))
    }
    expect(leaves("https://example.com/b") && leaves("http://other.example"))
    expect(!leaves("https://example.com/a?b=1#end") && !leaves("") && !leaves("mailto:a@b.c"))
    expect(!leaves("https://example.com/b", .button))
  }

  private static func texts() async throws {
    let note = Node(kAXStaticTextRole)
    let stage = Stage([Node(kAXButtonRole, "Send"), note])
    stage.watch.start(before: [.see("Message sent")], visit: .none)
    stage.after(0.05) { note.about[kAXValueAttribute] = "✓ Message  sent." as CFString }
    expect(try await stage.see("message sent") == "")
    // It has to be new to say anything about the step.
    stage.changed = 0
    stage.watch.start(before: [.see("Message sent"), .see("Presented")], visit: .none)
    expect(
      try await stage.see("Message sent")
        == "“Message sent” was there before, so it proves nothing."
    )
    expect(try await stage.see("Presented") == "“Presented” didn’t show up.")
    note.about[kAXValueAttribute] = "Represented" as CFString
    expect(try await stage.see("Presented") == "“Presented” didn’t show up.")
    // On a new page everything is new.
    let shown = Node(kAXButtonRole, "Message sent")
    stage.app.window.children = [page("https://mail.example/1", [shown])]
    stage.watch.start(before: [.see("Message sent")], visit: .none)
    stage.after(0.03) {
      stage.app.window.children = [page("https://mail.example/2", [shown])]
    }
    expect(try await stage.see("Message sent") == "")
    // Chromium runs the parts of a page together. A longer number is another number.
    stage.app.isChromium = true
    func piece(_ text: String) -> Node {
      let piece = Node(kAXStaticTextRole)
      piece.about[kAXValueAttribute] = text as CFString
      return piece
    }
    let parts = ["Reports", "Link ", "copied", "Entry 1", "Order 123", "Paid 7", "12"].map(piece)
    stage.app.window.children = [page("https://mail.example/3", parts)]
    stage.watch.start(from: nil)
    expect(try await stage.see("Link copied") == "")
    expect(try await stage.see("Order 123") == "")
    expect(try await stage.see("Order 12") == "“Order 12” didn’t show up.")
    expect(try await stage.see("Paid 71") == "“Paid 71” didn’t show up.")
    stage.app.isChromium = false
    // What a password field holds is never read. The pretend app checks that.
    let secret = Node(kAXTextFieldRole, "Password")
    secret.about[kAXSubroleAttribute] = kAXSecureTextFieldSubrole as CFString
    stage.app.window.children = [secret]
    stage.watch.start(from: nil)
    expect(try await stage.see("hunter2") == "“hunter2” didn’t show up.")
    expect(try await stage.see("Password") == "")
  }

  private static func names() {
    func best(_ name: String, _ labels: String..., kind: Outline.Kind = .button) -> [String] {
      WindowWatch.named(
        name,
        among: labels.map {
          .init(element: AXUIElementCreateApplication(1), role: "", kind: kind, label: $0)
        }, isField: kind == .field
      ).map(\.label)
    }
    expect(best("Send", "Send feedback", "Send") == ["Send"])
    expect(best("Send", "Send feedback").isEmpty)
    expect(best("Send", "Send (⌘Enter)", "Send feedback") == ["Send (⌘Enter)"])
    expect(best("Play", "Play (k)", "Play all") == ["Play (k)"])
    expect(best("Mute", "Mute keyboard shortcut m") == ["Mute keyboard shortcut m"])
    expect(best("To", "To recipients", "Topic", kind: .field) == ["To recipients"])
    expect(best("+", "+", "-") == ["+"] && best("", "Save").isEmpty)
    // A year or a file type in brackets is part of the name.
    expect(best("Report", "Report (final)").isEmpty)
  }
}
