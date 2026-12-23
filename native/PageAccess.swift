import AppKit
import ApplicationServices

// Browsers built on Chromium, and apps built on Electron, describe their pages
// to Accessibility only after something asks. Cueglide asks when the user is
// about to speak, and takes that back when the helper ends.
final class PageAccess: @unchecked Sendable {
  // The attribute that each of them listens to.
  enum Engine: String {
    case chromium = "AXEnhancedUserInterface"
    case electron = "AXManualAccessibility"
  }

  static let shared = PageAccess(
    read: { pid, key in
      var value: CFTypeRef?
      let result = AXUIElementCopyAttributeValue(app(pid, 0.1), key as CFString, &value)
      return result == .cannotComplete ? nil : value as? Bool == true
    },
    write: { pid, key, on in
      // Chromium reports a failure here, and does it anyway.
      AXUIElementSetAttributeValue(app(pid, on ? 0.1 : 0.03), key as CFString, on as CFBoolean)
    })

  // Both engines wait two seconds, in case whoever asked changes its mind.
  static let delay = 2.1

  private struct Asked {
    let engine: Engine
    let time: TimeInterval
    // Its page was there after the wait.
    var isReady = false
  }

  private let lock = NSLock()
  private var asked: [pid_t: Asked] = [:]
  private let read: (pid_t, String) -> Bool?
  private let write: (pid_t, String, Bool) -> Void

  // `read` gives nothing if the app doesn’t answer in time.
  init(read: @escaping (pid_t, String) -> Bool?, write: @escaping (pid_t, String, Bool) -> Void) {
    self.read = read
    self.write = write
  }

  private static func app(_ pid: pid_t, _ limit: Float) -> AXUIElement {
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, limit)
    return app
  }

  // MARK: Which apps

  // Chromium keeps its page helpers inside its own framework. Electron apps
  // have them next to it.
  static func engine(of bundle: URL) -> Engine? {
    func list(_ folder: URL) -> [String] {
      (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
    }
    let folder = bundle.appending(path: "Contents/Frameworks")
    let frameworks = list(folder).filter { $0.hasSuffix(".framework") }
    if frameworks.contains("Electron Framework.framework") { return .electron }
    let isChromium = frameworks.contains { name in
      list(folder.appending(path: name + "/Helpers")).contains {
        $0.hasSuffix("(Renderer).app")
      }
    }
    return isChromium ? .chromium : nil
  }

  @MainActor private static var engines: [URL: Engine?] = [:]

  // Code editors change how they look when something reads their window.
  @MainActor
  static func engine(of app: NSRunningApplication) -> Engine? {
    guard let bundle = app.bundleURL, !MacDesktop.isCodeEditor(app),
      !MacDesktop.isHidden(app.bundleIdentifier)
    else { return nil }
    if let known = engines[bundle] { return known }
    let engine = engine(of: bundle)
    engines[bundle] = engine
    return engine
  }

  // MARK: Asking

  // Only a session is sure to call `close` in the end.
  @MainActor var isInSession = false

  @MainActor
  func open(_ app: NSRunningApplication?) {
    guard isInSession, let app, !app.isTerminated, AXIsProcessTrusted(),
      let engine = Self.engine(of: app)
    else { return }
    open(app.processIdentifier, engine)
  }

  func open(
    _ pid: pid_t, _ engine: Engine, now: TimeInterval = ProcessInfo.processInfo.systemUptime
  ) {
    guard lock.withLock({ asked[pid] }) == nil else { return }
    // If it is on already, a screen reader or another tool needs it. Then it
    // isn’t Cueglide’s to end.
    guard read(pid, engine.rawValue) == false else { return }
    lock.withLock { asked[pid] = Asked(engine: engine, time: now) }
    write(pid, engine.rawValue, true)
  }

  // How long until its pages can be read.
  func wait(
    for pid: pid_t, now: TimeInterval = ProcessInfo.processInfo.systemUptime
  ) -> TimeInterval {
    lock.withLock { asked[pid] }.map { max(0, $0.time + Self.delay - now) } ?? 0
  }

  // Asks if nobody did yet, and gives the app the time it takes.
  @MainActor
  func ready(_ app: NSRunningApplication?) async throws {
    open(app)
    guard let app, case let pid = app.processIdentifier,
      lock.withLock({ asked[pid]?.isReady }) == false
    else { return }
    let time = wait(for: pid)
    if time > 0 { try await Task.sleep(for: .seconds(time)) }
    // A long page arrives a little later. Some windows have none.
    if let access = try? MacAccess(app) {
      try? await observe("", timeout: 0.5) { Self.hasPage(access) ? () : nil }
    }
    lock.withLock { asked[pid]?.isReady = true }
  }

  @MainActor
  static func hasPage(_ access: any DesktopAccess) -> Bool {
    var queue = [access.element(access.root, kAXFocusedWindowAttribute)].compactMap { $0 }
    var next = 0
    while next < min(queue.count, 400) {
      let item = queue[next]
      next += 1
      guard let (role, children) = access.branch(item, menu: false) else { continue }
      if role == "AXWebArea", !children.isEmpty { return true }
      queue += children
    }
    return false
  }

  // While this is on, macOS can animate a window that is told to move, which
  // then ends up in the wrong place.
  func pause(_ pid: pid_t) {
    guard let engine = lock.withLock({ asked.removeValue(forKey: pid) })?.engine else { return }
    write(pid, engine.rawValue, false)
  }

  // Also called from outside the main thread, as the helper ends.
  func close() {
    let all = lock.withLock { () -> [pid_t: Asked] in
      defer { asked = [:] }
      return asked
    }
    for (pid, request) in all { write(pid, request.engine.rawValue, false) }
  }
}
