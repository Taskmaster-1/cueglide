import AppKit
import Carbon
import ScreenCaptureKit

// Everything the agent can see or do. Tests supply a pretend screen.
@MainActor
protocol ScreenDesktop: AnyObject {
  // The time, the app in front and where the user is pointing.
  var setting: String { get }
  var layout: KeyLayout { get }
  // What the user did with the mouse and keyboard since the last picture.
  var activity: UserInput.Activity { get }
  // Forget input that was expected, such as a click on Confirm.
  func settled()
  // Wait until the user stops. True if they did more than move the pointer.
  func rest() async throws -> Bool
  func look() async throws -> ScreenPicture
  // Changes count from the given moment, or from now.
  func settle(_ pace: ScreenPace, since: TimeInterval) async throws
  // A good part of the screen looks different since the last picture, and has
  // come to rest again.
  var isOutdated: Bool { get }
  func shifted(_ pixel: CGPoint) -> Bool
  func covered(_ pixel: CGPoint, in picture: ScreenPicture) -> Bool
  func dragWindow(_ path: [CGPoint], in picture: ScreenPicture) -> DragWindow?
  func target(_ pixel: CGPoint, in picture: ScreenPicture) async -> ScreenTarget
  func focus() -> ScreenFocus
  func perform(
    _ action: ScreenAction, in picture: ScreenPicture, keepGoing: @escaping () -> Bool
  ) async throws
  // Call this right before a step that can change the window, with the lines of
  // the plan that come after it.
  func start(before rest: ArraySlice<ControlStep>, visit: WindowWatch.Visit)
  // Waits for a control that isn’t on the picture’s list.
  func find(_ step: ControlStep, keepGoing: @escaping () -> Bool) async throws -> FoundControl
  // Waits for a text that the last step brings up.
  func see(_ text: String, keepGoing: @escaping () -> Bool) async throws
  // Waits for the page that the last step asked for. False if it didn’t come.
  func arrives(keepGoing: @escaping () -> Bool) async throws -> Bool
  // Is the window with this list still the one in front?
  func isInFront(_ outline: Outline) -> Bool
  // Works a control and checks the result. A menu item has none.
  func operate(_ step: ControlStep, on found: FoundControl?, keepGoing: @escaping () -> Bool)
    async throws
  // What the front window says, including the parts out of view.
  func text() -> String
  // The part of it that the user has selected.
  func selection() -> String
  func openApp(_ name: String) async throws
  // Opens a page, or brings back the tab with that page if it may be reused.
  // True means that it was open already.
  func openPage(_ url: URL?, reusing: Bool) async throws -> Bool
  func close() async
}

extension ScreenDesktop {
  var isOutdated: Bool { false }

  func settle(_ pace: ScreenPace) async throws {
    try await settle(pace, since: ProcessInfo.processInfo.systemUptime)
  }

  // Typing can start as soon as another field has the focus.
  func settle(_ pace: ScreenPace, orNewFieldAfter old: ScreenFocus) async throws {
    let start = ProcessInfo.processInfo.systemUptime
    while ProcessInfo.processInfo.systemUptime - start < pace.react {
      let focus = focus()
      if focus.isEditor, let field = focus.element, field != old.element { return }
      try await Task.sleep(for: .milliseconds(15))
    }
    try await settle(pace, since: start)
  }
}

// A subscription drag must stay inside the same unobstructed window. Check
// the whole stroke's bounding box, including gaps between its vertices.
struct DragWindow: Equatable {
  let id: CGWindowID
  let frame: CGRect

  func contains(_ path: [CGPoint], excluding obstacles: [CGRect]) -> Bool {
    var bounds = CGRect.null
    for point in path {
      bounds = bounds.union(CGRect(origin: point, size: .zero))
    }
    let area = bounds.insetBy(dx: -1, dy: -1)
    return frame.contains(area) && !obstacles.contains { $0.intersects(area) }
  }
}

@MainActor
final class MacDesktop: ScreenDesktop {
  let layout = KeyLayout()
  private let screen = LiveScreen()
  private let hands = Hands.shared
  private let system = AXUIElementCreateSystemWide()
  private var watched: (id: CGDirectDisplayID, frame: CGRect, hidden: Set<pid_t>)?
  private var seen: CGImage?
  private var user = UserInput()
  private lazy var watch = WindowWatch(
    front: { [unowned self] in window().map { .init(access: $0.access, window: $0.window) } },
    lastChange: { [screen] in screen.lastChange })
  private static var editors: [String: Bool] = [:]

  // MARK: Watching

  // Password managers and sign-in codes never enter a picture, and are never clicked.
  private static let secretive = [
    "1password", "onepassword", "bitwarden", "com.apple.passwords", "com.apple.keychainaccess",
    "dashlane", "lastpass", "keepass", "strongbox", "proton.pass", "nordpass", "enpass",
    "keepersecurity", "roboform", "authy",
  ]
  static func isHidden(_ bundle: String?) -> Bool {
    let name = bundle?.lowercased() ?? ""
    return name == "io.github.taskmaster-1.cueglide" || secretive.contains(where: name.contains)
  }

  private func hiddenApps() -> Set<pid_t> {
    let apps = NSWorkspace.shared.runningApplications.filter { Self.isHidden($0.bundleIdentifier) }
    return Set(apps.map(\.processIdentifier)).union([getppid(), getpid()])
  }

  // Front to back. Needs no permission, and window titles are not included.
  private func windows() -> [(owner: pid_t, app: String, layer: Int, frame: CGRect, id: CGWindowID)]
  {
    let list =
      CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
      as? [[String: Any]] ?? []
    return list.compactMap { window in
      guard let owner = window[kCGWindowOwnerPID as String] as? pid_t,
        let bounds = window[kCGWindowBounds as String] as? NSDictionary,
        let frame = CGRect(dictionaryRepresentation: bounds),
        (window[kCGWindowAlpha as String] as? Double ?? 1) > 0
      else { return nil }
      return (
        owner, window[kCGWindowOwnerName as String] as? String ?? "",
        window[kCGWindowLayer as String] as? Int ?? 0, frame,
        window[kCGWindowNumber as String] as? CGWindowID ?? kCGNullWindowID
      )
    }
  }

  // The display with the window in use, or else the one with the pointer.
  private func activeDisplay() -> CGDirectDisplayID {
    let pid = front()?.processIdentifier
    let window = windows().first { $0.owner == pid && $0.layer == 0 }?.frame
    let point =
      window.map { CGPoint(x: $0.midX, y: $0.midY) } ?? CGEvent(source: nil)?.location ?? .zero
    var id = CGMainDisplayID()
    var count: UInt32 = 0
    CGGetDisplaysWithPoint(point, 1, &id, &count)
    return count > 0 ? id : CGMainDisplayID()
  }

  private func follow() async throws {
    let id = activeDisplay()
    let hidden = hiddenApps()
    if let watched, watched.id == id, watched.hidden == hidden { return }
    guard CGPreflightScreenCaptureAccess() else {
      CGRequestScreenCaptureAccess()
      throw TaskFailure(
        "Allow Cueglide in System Settings → Privacy & Security → Screen Recording, then reopen it."
      )
    }
    do {
      let content = try await SCShareableContent.excludingDesktopWindows(
        false, onScreenWindowsOnly: true)
      guard let display = content.displays.first(where: { $0.displayID == id }) else {
        throw TaskFailure("Couldn’t find the active display.")
      }
      let frame = CGDisplayBounds(id)
      // Starting again drops frames from before a private app was left out.
      try await screen.start(
        SCContentFilter(
          display: display,
          excludingApplications: content.applications.filter { hidden.contains($0.processID) },
          exceptingWindows: []),
        size: ScreenPicture.size(for: frame.size))
      watched = (id, frame, hidden)
    } catch let failure as TaskFailure { throw failure } catch {
      throw TaskFailure("Couldn’t watch the screen. Check Screen Recording access.")
    }
  }

  func look() async throws -> ScreenPicture {
    guard AXIsProcessTrusted() else {
      throw TaskFailure("Allow Cueglide in System Settings → Privacy & Security → Accessibility.")
    }
    let session = CGSessionCopyCurrentDictionary() as? [String: Any]
    guard session?["CGSSessionScreenIsLocked"] as? Bool != true else {
      throw TaskFailure("Stopped, because the Mac is locked.")
    }
    // A stuck app must not hold up the task. Local commands keep their own limits.
    AXUIElementSetMessagingTimeout(system, 0.25)
    // A picture without the controls of its page would cost a whole extra turn.
    try await PageAccess.shared.ready(front())
    try await follow()
    let deadline = ProcessInfo.processInfo.systemUptime + 3
    var frame = try screen.take()
    while frame == nil {
      guard ProcessInfo.processInfo.systemUptime < deadline else {
        throw TaskFailure("Couldn’t see the screen. Try again.")
      }
      try await Task.sleep(for: .milliseconds(15))
      frame = try screen.take()
    }
    guard let frame, let watched else { throw TaskFailure("Couldn’t see the screen. Try again.") }
    user.reset()
    let image = try Pixels.image(frame)
    seen = image
    let jpeg = Task.detached { try Pixels.jpeg(image) }
    var picture = ScreenPicture(
      jpeg: Data(), size: CGSize(width: image.width, height: image.height), display: watched.frame)
    picture.outline = outline(in: picture)
    watch.start(from: picture.outline)
    picture.jpeg = try await jpeg.value
    return picture
  }

  // The window in front, unless it belongs to a private app or to a terminal,
  // where typing means something else.
  private func window() -> (access: MacAccess, window: AXUIElement, app: NSRunningApplication)? {
    guard let app = front(), !hiddenApps().contains(app.processIdentifier),
      !Risk.isTerminal(app.bundleIdentifier ?? ""), let access = try? MacAccess(app),
      let window = OutlineReader.front(access)
    else { return nil }
    return (access, window, app)
  }

  private func outline(in picture: ScreenPicture) -> Outline? {
    guard let (access, window, app) = window() else { return nil }
    var (found, complete, page) = OutlineReader(access: access, bounds: picture.display)
      .read(window)
    if Self.isCodeEditor(app) {
      // One of these can be a terminal.
      found.removeAll {
        $0.role == kAXTextAreaRole
          && ($0.label.isEmpty || $0.label.lowercased().hasPrefix("terminal"))
      }
    }
    let title = access.attribute(window, kAXTitleAttribute) as? String ?? ""
    return Outline(
      app: access.name, title: title, window: window, page: page, found: found, complete: complete
    ) { picture.pixel($0) }
  }

  func text() -> String {
    guard let (access, window, _) = window() else { return "" }
    return OutlineReader(access: access, bounds: .infinite).text(window)
  }

  func selection() -> String {
    guard let (access, window, _) = window() else { return "" }
    return OutlineReader(access: access, bounds: .infinite)
      .selection(window, focused: element(system, kAXFocusedUIElementAttribute))
  }

  func settle(_ pace: ScreenPace, since: TimeInterval) async throws {
    let pace = watch.hasPage ? pace.onPage : pace
    try await screen.settle(pace, since: since)
    while pace.loads, watch.isLoading(since: since) {
      try await Task.sleep(for: .milliseconds(40))
      try await screen.settle(pace, since: since)
    }
  }

  var isOutdated: Bool { screen.drift > 0.1 }

  private var latest: CGImage? { (try? screen.latest()).flatMap { try? Pixels.image($0) } }

  func shifted(_ pixel: CGPoint) -> Bool {
    guard let seen, let latest else { return false }
    return Pixels.differ(seen, latest, near: pixel)
  }

  func close() async {
    watched = nil
    seen = nil
    AXUIElementSetMessagingTimeout(system, 0)
    await screen.stop()
    BrowserTabs.askForNextTime()
  }

  // MARK: The user

  var activity: UserInput.Activity { user.activity }

  func settled() { user.reset() }

  func rest() async throws -> Bool {
    let start = ProcessInfo.processInfo.systemUptime
    var last = start
    var acted = false
    while ProcessInfo.processInfo.systemUptime - last < 0.8 {
      let now = ProcessInfo.processInfo.systemUptime
      guard now - start < 45 else {
        throw Pause("You’re using the Mac, so I stopped. Say “continue” when you’re ready.")
      }
      if user.activity != .none {
        acted = acted || user.activity == .input
        last = now
        user.reset()
      }
      try await Task.sleep(for: .milliseconds(100))
    }
    return acted
  }

  var setting: String {
    let app = front()
    let time = Date.now.formatted(date: .complete, time: .shortened)
    var text = "Local time: \(time). App in front: \(app?.localizedName ?? "none")."
    if Self.isHidden(app?.bundleIdentifier) {
      text += " It is private, so it isn’t in the picture."
    }
    if let watched, let at = CGEvent(source: nil)?.location {
      let picture = ScreenPicture(
        jpeg: Data(), size: ScreenPicture.size(for: watched.frame.size), display: watched.frame)
      if let pixel = picture.pixel(at) {
        text += " The user’s pointer is at (\(Int(pixel.x)), \(Int(pixel.y)))."
      }
    }
    return text
  }

  // MARK: What is there

  private func read(_ item: AXUIElement, _ key: String) -> CFTypeRef? {
    var value: CFTypeRef?
    return AXUIElementCopyAttributeValue(item, key as CFString, &value) == .success ? value : nil
  }

  private func element(_ item: AXUIElement, _ key: String) -> AXUIElement? {
    guard let value = read(item, key), CFGetTypeID(value) == AXUIElementGetTypeID() else {
      return nil
    }
    return (value as! AXUIElement)
  }

  private func name(_ item: AXUIElement, _ keys: [String]) -> String {
    keys.lazy.compactMap { self.read(item, $0) as? String }.first { !$0.isEmpty } ?? ""
  }

  private func app(owning item: AXUIElement) -> NSRunningApplication? {
    var pid: pid_t = 0
    return AXUIElementGetPid(item, &pid) == .success
      ? NSRunningApplication(processIdentifier: pid) : nil
  }

  private func front() -> NSRunningApplication? {
    element(system, kAXFocusedApplicationAttribute).flatMap(app)
      ?? NSWorkspace.shared.frontmostApplication
  }

  // The Dock and menu bar own see-through windows the size of the display.
  private func top(_ point: CGPoint) -> (owner: pid_t, app: String)? {
    let overlays = ["Dock", "Window Server", "Notification Center", "Control Center"]
    return windows().first { $0.frame.contains(point) && !overlays.contains($0.app) }
      .map { ($0.owner, $0.app) }
  }

  func covered(_ pixel: CGPoint, in picture: ScreenPicture) -> Bool {
    guard let point = picture.place(pixel), let top = top(point) else { return false }
    return hiddenApps().contains(top.owner)
  }

  func dragWindow(_ path: [CGPoint], in picture: ScreenPicture) -> DragWindow? {
    let list = windows()
    guard let owner = front()?.processIdentifier, !hiddenApps().contains(owner),
      let index = list.firstIndex(where: { $0.owner == owner && $0.layer == 0 }),
      list[index].id != kCGNullWindowID, let seen, let latest,
      seen.width == latest.width, seen.height == latest.height
    else { return nil }
    let window = DragWindow(id: list[index].id, frame: list[index].frame)
    let points = path.compactMap(picture.place)
    // Ignore only the system's transparent full-display overlays.
    let obstacles = list[..<index].filter {
      !($0.frame.contains(picture.display) && ["Dock", "Window Server"].contains($0.app))
    }.map(\.frame)
    guard points.count == path.count, window.contains(points, excluding: obstacles),
      !path.contains(where: { Pixels.differ(seen, latest, near: $0) })
    else { return nil }
    return window
  }

  private static let fields = [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole]
  private static let controls =
    fields + [
      kAXButtonRole, kAXMenuItemRole, kAXMenuBarItemRole, kAXPopUpButtonRole, kAXMenuButtonRole,
      kAXCheckBoxRole, kAXRadioButtonRole, "AXLink",
    ]

  func target(_ pixel: CGPoint, in picture: ScreenPicture) async -> ScreenTarget {
    var target = ScreenTarget()
    guard let point = picture.place(pixel) else { return target }
    var hit: AXUIElement?
    if AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &hit) == .success,
      let item = hit
    {
      // A web page can belong to a helper process with a name of its own.
      let owner = app(owning: item)
      if owner?.activationPolicy != .prohibited { target.app = owner?.localizedName ?? "" }
      // A click often lands on the text or icon inside a button.
      for _ in 0..<5 {
        guard let item = hit, let role = read(item, kAXRoleAttribute) as? String else { break }
        let isField = Self.fields.contains(role)
        let isControl = Self.controls.contains(role)
        let label = name(
          item,
          [kAXTitleAttribute, kAXDescriptionAttribute] + (isField ? [] : [kAXValueAttribute])
            + (isControl && !isField ? [kAXHelpAttribute] : []))
        if !label.isEmpty, target.label.isEmpty || isControl { target.label = label }
        target.role = role
        if isControl {
          target.element = item
          if isField {
            target.isSecret =
              read(item, kAXSubroleAttribute) as? String == kAXSecureTextFieldSubrole
              || read(item, "AXProtectedContent") as? Bool == true
            if !target.isSecret {
              target.canFill = read(item, kAXNumberOfCharactersAttribute) as? Int == 0
            }
          }
          break
        }
        hit = element(item, kAXParentAttribute)
      }
    }
    if target.app.isEmpty { target.app = top(point)?.app ?? "" }
    if target.label.isEmpty, !target.isEditor, let latest {
      target.label = await Task.detached { Pixels.text(in: latest, near: pixel) }.value
    }
    return target
  }

  // VS Code and the many editors built from it all contain this file.
  static func isCodeEditor(_ app: NSRunningApplication?) -> Bool {
    guard let app, let bundle = app.bundleIdentifier else { return false }
    if let known = editors[bundle] { return known }
    let file = app.bundleURL?.appending(path: "Contents/Resources/app/product.json").path
    let isOne =
      Risk.isCodeEditor(bundle) || file.map(FileManager.default.fileExists(atPath:)) == true
    editors[bundle] = isOne
    return isOne
  }

  func focus() -> ScreenFocus {
    // Outside a task, nothing else limits how long a stuck app can take.
    let isAlone = watched == nil
    if isAlone { AXUIElementSetMessagingTimeout(system, 0.25) }
    defer { if isAlone { AXUIElementSetMessagingTimeout(system, 0) } }
    var focus = ScreenFocus()
    let app = front()
    focus.app = app?.localizedName ?? "the current app"
    focus.bundle = app?.bundleIdentifier ?? ""
    focus.hasTerminal = Self.isCodeEditor(app)
    let field = element(system, kAXFocusedUIElementAttribute)
    if let field {
      focus.element = field
      focus.role = read(field, kAXRoleAttribute) as? String ?? ""
      focus.subrole = read(field, kAXSubroleAttribute) as? String ?? ""
      focus.label = name(field, [kAXTitleAttribute, kAXDescriptionAttribute])
      focus.isSecret =
        focus.subrole == kAXSecureTextFieldSubrole
        || read(field, "AXProtectedContent") as? Bool == true
      var size = CGSize.zero
      if let value = read(field, kAXSizeAttribute), CFGetTypeID(value) == AXValueGetTypeID(),
        AXValueGetValue(value as! AXValue, .cgSize, &size)
      {
        focus.height = size.height
      }
    }
    // Password fields switch on secure input even in apps that describe nothing.
    if focus.role.isEmpty, IsSecureEventInputEnabled(), !focus.isTerminal { focus.isSecret = true }
    let owner = app.map { AXUIElementCreateApplication($0.processIdentifier) }
    if let panel = field.flatMap({ element($0, kAXTopLevelUIElementAttribute) })
      ?? owner.flatMap({ element($0, kAXFocusedWindowAttribute) })
    {
      focus.window = name(panel, [kAXTitleAttribute])
      if let button = element(panel, kAXDefaultButtonAttribute) {
        focus.defaultButton = name(button, [kAXTitleAttribute, kAXDescriptionAttribute])
      }
    }
    return focus
  }

  // MARK: Acting

  func perform(
    _ action: ScreenAction, in picture: ScreenPicture, keepGoing: @escaping () -> Bool
  ) async throws {
    func place(_ pixel: CGPoint) throws -> CGPoint {
      guard let point = picture.place(pixel) else { throw TaskFailure("Outside the picture.") }
      return point
    }
    func flags(_ keys: [String]) throws -> CGEventFlags {
      guard !keys.isEmpty else { return [] }
      guard let chord = Chord(keys + ["SPACE"], layout: layout) else {
        throw TaskFailure("Unknown key.")
      }
      return chord.flags
    }
    switch action {
    case .click(let button, let at, let keys):
      try await hands.click(button, at: place(at), flags: flags(keys))
    case .doubleClick(let at, let keys):
      try await hands.click(.left, at: place(at), times: 2, flags: flags(keys))
    case .drag(let path, let keys):
      let owner = NSWorkspace.shared.frontmostApplication
      try await hands.drag(path.map(place), flags: flags(keys)) {
        keepGoing() && self.activity == .none && NSWorkspace.shared.frontmostApplication == owner
      }
    case .move(let at): try hands.move(to: place(at))
    case .scroll(let at, let dx, let dy, let keys):
      let unit = picture.display.width / picture.size.width
      try await hands.scroll(at: place(at), dx: dx * unit, dy: dy * unit, flags: flags(keys))
    case .press(let keys):
      guard let chord = Chord(keys, layout: layout) else { throw TaskFailure("Unknown key.") }
      try hands.press(chord)
    case .type(let text):
      let owner = front()
      for (index, character) in text.enumerated() {
        guard keepGoing() else { throw TaskFailure("Interrupted.") }
        // Something else came to the front. The rest was not meant for it.
        if index > 0, index.isMultiple(of: 24), front() != owner {
          throw TaskFailure("another app came to the front while typing.")
        }
        try hands.type(character)
        try await Task.sleep(for: .microseconds(1800))
      }
    case .wait: try await settle(.patient)
    case .look: break
    }
  }

  func start(before rest: ArraySlice<ControlStep>, visit: WindowWatch.Visit) {
    watch.start(before: rest, visit: visit)
  }

  func find(_ step: ControlStep, keepGoing: @escaping () -> Bool) async throws -> FoundControl {
    try await watch.find(step) { keepGoing() && activity != .input }
  }

  func see(_ text: String, keepGoing: @escaping () -> Bool) async throws {
    try await watch.see(text) { keepGoing() && activity != .input }
  }

  func arrives(keepGoing: @escaping () -> Bool) async throws -> Bool {
    try await watch.arrives { keepGoing() && activity != .input }
  }

  func isInFront(_ outline: Outline) -> Bool { watch.isInFront(outline) }

  func operate(_ step: ControlStep, on found: FoundControl?, keepGoing: @escaping () -> Bool)
    async throws
  {
    guard let app = front(), !hiddenApps().contains(app.processIdentifier) else {
      throw TaskFailure("that app is private.")
    }
    let access = try MacAccess(app)
    guard let window = found?.window ?? OutlineReader.front(access) else {
      throw TaskFailure("there is no window to work in.")
    }
    let hands = ControlHands(
      access: access, window: window,
      keepGoing: { keepGoing() && self.activity == .none },
      press: { keys in
        guard let chord = Chord(keys, layout: self.layout) else {
          throw TaskFailure("Unknown key.")
        }
        try self.hands.press(chord)
      },
      click: { point in
        guard self.top(point)?.owner == app.processIdentifier else { return false }
        try await self.hands.click(.left, at: point)
        return true
      })
    try await hands.carryOut(step, on: found?.control)
  }

  func openApp(_ name: String) async throws {
    guard (1...100).contains(name.count) else { throw TaskFailure("No app has that name.") }
    // “Wi-Fi settings” is a page of System Settings.
    if case .settings(let pane, let label)? = Instant.read("open \(name)", in: .init()) {
      guard let url = URL(string: "x-apple.systempreferences:\(pane)"), NSWorkspace.shared.open(url)
      else { throw TaskFailure("Couldn’t open \(label) settings.") }
      try await observe("System Settings didn’t open.", timeout: 3) {
        front()?.bundleIdentifier == "com.apple.systempreferences" ? () : nil
      }
      return
    }
    _ = try await Applications.command(Request(intent: .open, value: name)) { _ in }
  }

  func openPage(_ url: URL?, reusing: Bool) async throws -> Bool {
    guard let url, ["http", "https"].contains(url.scheme?.lowercased()),
      url.host()?.isEmpty == false, url.absoluteString.count <= 2000
    else { throw TaskFailure("Only a full web address can be opened.") }
    guard let tab = await BrowserTabs.open(url, reusing: reusing) else {
      try await Applications.open(url)
      return false
    }
    // Nothing is about to load, so there is nothing to wait for.
    if tab.reused { watch.start(before: [], visit: .none) }
    return tab.reused
  }
}
