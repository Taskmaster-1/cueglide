import AppKit
import ApplicationServices
import ScreenCaptureKit

extension FocusedWindow {
  // An outline never takes the keyboard, moves the pointer, or clicks.
  private func highlight(_ rect: CGRect, in frame: CGRect, target: AXUIElement? = nil) async throws
  {
    try checkFocus()
    guard let window, access.frame(window) == frame, let primary = NSScreen.screens.first else {
      throw TaskFailure("The window moved. Try again.")
    }
    // Keep this session helper out of the regular app activation cycle so
    // showing a panel cannot take over a later switch command.
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let cocoa = NSRect(
      x: rect.minX, y: primary.frame.maxY - rect.maxY,
      width: rect.width, height: rect.height)
    let panel = NSPanel(
      contentRect: cocoa.insetBy(dx: -7, dy: -6),
      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    panel.backgroundColor = .clear
    panel.isOpaque = false
    panel.hasShadow = false
    panel.ignoresMouseEvents = true
    panel.hidesOnDeactivate = false
    panel.level = .floating
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
    let outline = NSView(frame: NSRect(origin: .zero, size: panel.frame.size))
    outline.wantsLayer = true
    outline.layer?.cornerRadius = 9
    outline.layer?.borderWidth = 3
    let accent = NSColor(srgbRed: 0.42, green: 0.26, blue: 0.98, alpha: 1)
    outline.layer?.borderColor = accent.cgColor
    outline.layer?.backgroundColor = accent.withAlphaComponent(0.10).cgColor
    panel.contentView = outline
    panel.orderFrontRegardless()
    defer { panel.orderOut(nil) }
    for _ in 0..<14 {
      try await Task.sleep(for: .milliseconds(100))
      try checkFocus()
      guard access.frame(window) == frame else { throw TaskFailure("The window moved.") }
      if let target, access.frame(target) != rect { throw TaskFailure("The control moved.") }
    }
  }

  private func verifyWindow(_ frame: CGRect) throws {
    try checkFocus()
    guard let window, access.frame(window) == frame else {
      throw TaskFailure("The window moved. Try again.")
    }
    if let field = focused,
      access.attribute(field, kAXSubroleAttribute) as? String == kAXSecureTextFieldSubrole
        || access.attribute(field, "AXProtectedContent") as? Bool == true
    {
      throw TaskFailure("Leave the protected field before using visual lookup.")
    }
  }

  // Only an explicit visual request plus a separate approval reaches this
  // path. No desktop-wide capture, saved images or recognized text in prompts.
  private func visualMatch(_ query: String, frame: CGRect, pointer: CGPoint?, review: Review)
    async throws -> CGRect
  {
    try verifyWindow(frame)
    guard CGPreflightScreenCaptureAccess() else {
      throw TaskFailure(
        "Visual lookup needs Screen Recording access. Try “point to” for accessible controls.")
    }
    try await review(
      "Read one image of the active \(access.name) window to locate “\(query)” on this Mac?")
    try verifyWindow(frame)
    var pid: pid_t = 0
    guard AXUIElementGetPid(access.root, &pid) == .success, pid > 0 else {
      throw TaskFailure("Couldn’t identify this app.")
    }
    let content = try await SCShareableContent.excludingDesktopWindows(
      true, onScreenWindowsOnly: true)
    let candidates = content.windows.filter {
      $0.owningApplication?.processID == pid && $0.windowLayer == 0
        && abs($0.frame.minX - frame.minX) <= 1 && abs($0.frame.minY - frame.minY) <= 1
        && abs($0.frame.width - frame.width) <= 1 && abs($0.frame.height - frame.height) <= 1
    }
    guard candidates.count == 1, let owner = candidates.first else {
      throw TaskFailure("Couldn’t isolate the active window.")
    }
    try verifyWindow(frame)
    let filter = SCContentFilter(desktopIndependentWindow: owner)
    let config = SCStreamConfiguration()
    config.showsCursor = false
    config.ignoreShadowsSingleWindow = true
    config.includeChildWindows = false
    let scale = min(CGFloat(filter.pointPixelScale), 3072 / max(frame.width, frame.height))
    config.width = max(1, Int((frame.width * scale).rounded()))
    config.height = max(1, Int((frame.height * scale).rounded()))
    let image = try await SCScreenshotManager.captureImage(
      contentFilter: filter, configuration: config)
    try verifyWindow(frame)
    guard let rect = try WindowText.locate(query, in: image, frame: frame, pointer: pointer) else {
      throw TaskFailure("Couldn’t find one clear match for “\(query)”.")
    }
    return rect
  }

  func pointTarget(_ query: String, pointer: CGPoint?) throws -> (Control, CGRect) {
    let items = try controls(menu: false)
    let index = try? LabelQuery.resolve(
      query, labels: items.map(\.label), roles: items.map(\.role), pointer: pointer, guidance: true
    ) { access.frame(items[$0].node) }
    guard let index, let bounds = access.frame(items[index].node) else {
      throw TaskFailure("No unique control. Try “look on screen for \(query)”.")
    }
    return (items[index], bounds)
  }

  func locate(_ request: Request, review: Review) async throws {
    guard let window, let frame = access.frame(window), request.value.count <= 100,
      !request.value.isEmpty
    else { throw TaskFailure("Name a short label in the active window.") }
    // Save the pointer before the user moves it to approve a visual lookup.
    let location = CGEvent(source: nil)?.location
    let pointer = location.flatMap { frame.contains($0) ? $0 : nil }
    if request.intent == .visualLookup {
      let rect = try await visualMatch(
        request.value, frame: frame, pointer: pointer, review: review)
      try verifyWindow(frame)
      try await highlight(rect, in: frame)
    } else {
      let (target, bounds) = try pointTarget(request.value, pointer: pointer)
      try await highlight(bounds, in: frame, target: target.node)
      pointed = ControlReference(
        window: window, control: target, bounds: bounds, query: request.value,
        expires: ProcessInfo.processInfo.systemUptime + 60)
    }
  }
}
