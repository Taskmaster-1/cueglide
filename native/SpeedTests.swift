import AppKit
import ApplicationServices

// Times whole plans of the real agent on a page that nobody sees. The page is in
// another process, so every step goes through Accessibility, as it does in use.
// scripts/test-speed starts both. The model and the pictures are left out.
@MainActor
enum SpeedTests {
  static func run(_ pid: pid_t) async throws {
    let app = try HiddenApp(
      try await observe("The test page isn’t running.", timeout: 8) {
        NSRunningApplication(processIdentifier: pid)
      })
    func tell(_ message: [String: Any]) throws {
      print(String(decoding: try JSONSerialization.data(withJSONObject: message), as: UTF8.self))
      fflush(stdout)
    }
    // Each line is an address the page is on its way to, or a plan to run there.
    while let line = readLine() {
      let desktop = HiddenDesktop(app)
      if line.hasPrefix("http") {
        let outline = try await observe("The page didn’t load.", timeout: 8) {
          desktop.outline.flatMap {
            $0.page?.address == line && $0.page?.isLoaded == true ? $0 : nil
          }
        }
        try tell(["controls": outline.text])
        continue
      }
      let inbox = Inbox()
      let model = FixedPlan(line.replacingOccurrences(of: "\\n", with: "\n"))
      let emit: (String, String) -> Void = { type, _ in
        if type == "review" { inbox.push("confirm") }
      }
      let ears = Ears(inbox: inbox, emit: emit, playing: { false })
      let agent = ScreenAgent(
        desktop: desktop, model: model, ears: ears, emit: emit,
        limits: .init(turns: 2, seconds: 30))
      let start = ProcessInfo.processInfo.systemUptime
      let answer = try await agent.run("Do it.")
      let time = ProcessInfo.processInfo.systemUptime - start
      try tell(["seconds": time, "answer": answer, "problem": model.problem])
    }
  }
}

// Writes the same plan every time. Anything after it means that a line failed.
@MainActor
private final class FixedPlan: ScreenModel {
  let reviewsActions = false
  private let steps: String
  private var turns = 0
  private(set) var problem = ""
  init(_ steps: String) { self.steps = steps }
  func warm() {}
  func interrupt() {}
  func close() {}
  func respond(_ input: [[String: Any]], drafting: @escaping @MainActor (String) -> Void)
    async throws -> ScreenReply
  {
    turns += 1
    guard turns > 1 else {
      return ScreenReply(calls: [.tool(id: "plan", name: "controls", arguments: ["steps": steps])])
    }
    let parts = input.first?["output"] as? [[String: Any]]
    problem = parts?.first?["text"] as? String ?? "The plan didn’t finish."
    return ScreenReply(text: "Stopped.")
  }
}

// The app is never in front, and a browser without windows lists none. Keys go
// to its process and nowhere else.
@MainActor
private final class HiddenApp: DesktopAccess {
  private let base: MacAccess
  private let pid: pid_t
  private var window: AXUIElement?
  private var focused: AXUIElement?
  private var heard: [AXUIElement] = []

  init(_ app: NSRunningApplication) throws {
    (base, pid) = (try MacAccess(app), app.processIdentifier)
    let end = ProcessInfo.processInfo.systemUptime + 12
    while window == nil, ProcessInfo.processInfo.systemUptime < end {
      // It answers nothing until it has started.
      if base.attribute(root, "AXEnhancedUserInterface") as? Bool != true { listen() }
      CFRunLoopRunInMode(.defaultMode, 0.05, true)
      let listed = base.attribute(root, kAXWindowsAttribute) as? [AXUIElement] ?? []
      window = (listed + heard.compactMap(window(of:))).first(where: hasPage)
      heard.removeAll()
    }
    guard window != nil else { throw TaskFailure("The test page can’t be read.") }
  }

  // Anything a page tells about its fields leads to the window it is in.
  private func listen() {
    var observer: AXObserver?
    AXObserverCreate(
      pid,
      { _, element, _, app in
        guard let app else { return }
        let hidden = Unmanaged<HiddenApp>.fromOpaque(app).takeUnretainedValue()
        MainActor.assumeIsolated { hidden.heard.append(element) }
      }, &observer)
    guard let observer else { return }
    let me = Unmanaged.passUnretained(self).toOpaque()
    for name in [
      kAXFocusedUIElementChangedNotification, kAXValueChangedNotification,
      kAXSelectedTextChangedNotification, "AXLoadComplete",
    ] {
      AXObserverAddNotification(observer, root, name as CFString, me)
    }
    CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
    listener = observer
    _ = base.write(root, "AXEnhancedUserInterface", kCFBooleanTrue)
  }
  private var listener: AXObserver?

  private func window(of element: AXUIElement) -> AXUIElement? {
    var item: AXUIElement? = element
    while let next = item {
      if base.attribute(next, kAXRoleAttribute) as? String == kAXWindowRole { return next }
      item = base.attribute(next, kAXParentAttribute).map { $0 as! AXUIElement }
    }
    return nil
  }
  private func hasPage(_ window: AXUIElement) -> Bool {
    OutlineReader(access: self, bounds: .infinite).page(in: window)?.address.hasPrefix("http")
      == true
  }

  var root: AXUIElement { base.root }
  let name = "Test page"
  let active = true
  func attribute(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
    guard element == root else { return base.attribute(element, key) }
    switch key {
    case kAXFocusedWindowAttribute: return window
    case kAXFocusedUIElementAttribute: return base.attribute(element, key) ?? focused
    default: return base.attribute(element, key)
    }
  }
  func attributes(_ element: AXUIElement, _ keys: [String]) -> [String: CFTypeRef]? {
    base.attributes(element, keys)
  }
  func branch(_ item: AXUIElement, menu: Bool) -> (String, [AXUIElement])? {
    base.branch(item, menu: menu)
  }
  func canEdit(_ field: AXUIElement) -> Bool { base.canEdit(field) }
  func canSetValue(_ item: AXUIElement) -> Bool { base.canSetValue(item) }
  func write(_ element: AXUIElement, _ key: String, _ value: CFTypeRef) -> Bool {
    let isDone = base.write(element, key, value)
    if isDone, key == kAXFocusedAttribute { focused = element }
    return isDone
  }
  func substring(_ field: AXUIElement, _ range: CFRange) -> String? {
    base.substring(field, range)
  }
  func press(_ target: AXUIElement) -> Bool { base.press(target) }
  var isChromium: Bool { base.isChromium }
  func perform(_ action: String, on item: AXUIElement) -> Bool { base.perform(action, on: item) }
  func search(_ page: AXUIElement, for query: PageQuery) -> [AXUIElement]? {
    base.search(page, for: query)
  }
  func text(of page: AXUIElement) -> String? { base.text(of: page) }
  func selection(on page: AXUIElement) -> (text: String, ends: [AXUIElement])? {
    base.selection(on: page)
  }
  func hit(_ point: CGPoint) -> AXUIElement? { nil }
  func scroll(_ point: CGPoint, pixels: Int32) async throws {}
  func typeCharacter(_ character: Character) throws { typeGroup(String(character)) }
  func typeGroup(_ text: String) { send(text == " " ? 49 : 0, text: Array(text.utf16)) }
  func press(_ keys: [String]) throws {
    guard let chord = Chord(keys, layout: KeyLayout()) else { throw TaskFailure("Unknown key.") }
    for case .code(let code) in chord.keys { send(code, chord.flags) }
  }
  private func send(_ code: CGKeyCode, _ flags: CGEventFlags = [], text: [UniChar] = []) {
    for isDown in [true, false] {
      let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: isDown)
      event?.flags = flags
      if !text.isEmpty {
        event?.keyboardSetUnicodeString(stringLength: text.count, unicodeString: text)
      }
      event?.postToPid(pid)
    }
  }
}

// What the agent sees and does there, without the display, the mouse or the user.
@MainActor
private final class HiddenDesktop: ScreenDesktop {
  private let app: HiddenApp
  private let watch: WindowWatch
  init(_ app: HiddenApp) {
    self.app = app
    watch = WindowWatch(
      front: { OutlineReader.front(app).map { .init(access: app, window: $0) } },
      lastChange: { 0 })
  }

  var outline: Outline? {
    guard let window = OutlineReader.front(app) else { return nil }
    let read = OutlineReader(access: app, bounds: .infinite).read(window)
    return Outline(app: app.name, window: window, page: read.page, found: read.found) { $0 }
  }
  func look() async throws -> ScreenPicture {
    let outline = outline
    watch.start(from: outline)
    let size = CGSize(width: 1000, height: 600)
    return ScreenPicture(
      jpeg: Data(), size: size, display: CGRect(origin: .zero, size: size), outline: outline)
  }
  func start(before rest: ArraySlice<ControlStep>, visit: WindowWatch.Visit) {
    watch.start(before: rest, visit: visit)
  }
  func find(_ step: ControlStep, keepGoing: @escaping () -> Bool) async throws -> FoundControl {
    try await watch.find(step, keepGoing)
  }
  func see(_ text: String, keepGoing: @escaping () -> Bool) async throws {
    try await watch.see(text, keepGoing)
  }
  func arrives(keepGoing: @escaping () -> Bool) async throws -> Bool {
    try await watch.arrives(keepGoing)
  }
  func isInFront(_ outline: Outline) -> Bool { watch.isInFront(outline) }
  func operate(_ step: ControlStep, on found: FoundControl?, keepGoing: @escaping () -> Bool)
    async throws
  {
    guard let window = found?.window ?? OutlineReader.front(app) else {
      throw TaskFailure("there is no window to work in.")
    }
    let hands = ControlHands(
      access: app, window: window, keepGoing: keepGoing, press: app.press, click: { _ in false })
    try await hands.carryOut(step, on: found?.control)
  }

  let setting = "App in front: Test page."
  let layout = KeyLayout()
  let activity = UserInput.Activity.none
  func settled() {}
  func rest() async throws -> Bool { false }
  // Without pictures, take the longest that a screen without a reaction gets.
  func settle(_ pace: ScreenPace, since: TimeInterval) async throws {
    try await Task.sleep(for: .seconds(pace.react))
  }
  func shifted(_ pixel: CGPoint) -> Bool { false }
  func covered(_ pixel: CGPoint, in picture: ScreenPicture) -> Bool { false }
  func dragWindow(_ path: [CGPoint], in picture: ScreenPicture) -> DragWindow? { nil }
  func target(_ pixel: CGPoint, in picture: ScreenPicture) async -> ScreenTarget {
    ScreenTarget(app: app.name)
  }
  func focus() -> ScreenFocus { ScreenFocus(app: app.name) }
  func perform(_ action: ScreenAction, in picture: ScreenPicture, keepGoing: @escaping () -> Bool)
    async throws
  { throw TaskFailure("Only controls can be used here.") }
  func text() -> String { "" }
  func selection() -> String { "" }
  func openApp(_ name: String) async throws { throw TaskFailure("There is only this page.") }
  func openPage(_ url: URL?, reusing: Bool) async throws -> Bool {
    throw TaskFailure("There is only this page.")
  }
  func closeTabs() async -> (closed: Int, left: Int) { (0, 0) }
  func capture(_ area: CGRect, in picture: ScreenPicture) async throws -> CGImage {
    throw TaskFailure("Only controls can be used here.")
  }
  func space(in area: CGRect, of picture: ScreenPicture, ratio: CGFloat) -> CGRect? { nil }
  func draw(_ line: [CGPoint], in picture: ScreenPicture, keepGoing: @escaping () -> Bool)
    async throws -> Int
  { 0 }
  func shows(_ line: [CGPoint]) async throws -> Bool { false }
  func kept(_ lines: [[CGPoint]]) -> Int { 0 }
  func gaps(in lines: [[CGPoint]]) async throws -> [[CGPoint]] { [] }
  func choose(_ file: URL, keepGoing: @escaping () -> Bool) async throws {
    throw TaskFailure("Only controls can be used here.")
  }
  func close() async {}
}
