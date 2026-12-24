import AppKit
import AudioToolbox
import Carbon

// Carries out what `Instant` read. Keys go through the same checks as every
// other key press, and everything here can be undone or is asked about first.
extension Instant {
  // The tests listen in here instead of touching the Mac.
  @MainActor static var act: (Instant, Review, Bool) async throws -> Void = {
    try await $0.carryOut(review: $1, carefully: $2)
  }

  @MainActor
  private func carryOut(review: Review, carefully: Bool) async throws {
    switch self {
    case .usual: throw TaskFailure("That needs the usual route.")
    case .page(let url, _, let browser):
      // In the window that has this site already. A new search gets a new tab.
      if browser == nil, let usual = BrowserTabs.usual,
        await BrowserTabs.open(
          url, in: [usual], reusing: url.query() == nil, consent: .skip) != nil
      {
        return
      }
      try await Applications.open(url, in: browser)
    case .folder(let url, let name):
      guard NSWorkspace.shared.open(url) else { throw TaskFailure("Couldn’t open \(name).") }
    case .settings(let pane, let name):
      guard let url = URL(string: "x-apple.systempreferences:\(pane)"), NSWorkspace.shared.open(url)
      else { throw TaskFailure("Couldn’t open \(name) settings.") }
    case .press(let keys, let times):
      try await Self.press(keys, times: times, review: review, carefully: carefully)
    case .find(let words):
      let desktop = MacDesktop()
      let before = desktop.focus()
      try await Self.press(["CMD", "F"], review: review, carefully: carefully)
      let field = try await observe("This app didn’t open its search.") {
        let focus = desktop.focus()
        return focus.isEditor && focus.element != before.element ? focus : nil
      }
      guard !field.isSecret, field.bundle == before.bundle else {
        throw TaskFailure("The active app changed. Task stopped.")
      }
      for character in words {
        try Hands.shared.type(character)
        try await Task.sleep(for: .milliseconds(2))
      }
    case .volume(let volume):
      guard Speaker.change(volume) else {
        throw TaskFailure("This sound output has no volume control on the Mac.")
      }
    case .brightness(let steps):
      for _ in 0..<abs(steps) {
        try Hands.shared.press(steps > 0 ? .brighter : .dimmer)
        try await Task.sleep(for: .milliseconds(20))
      }
    case .media(let media):
      // One key plays and pauses. It must not start what it was meant to stop.
      guard media != .pause || Speaker.isPlaying else { throw TaskFailure("Nothing is playing.") }
      let key: Hands.Special =
        media == .next ? .next : media == .previous ? .previous : .play
      try Hands.shared.press(key)
    case .window(let spot): try await Self.arrange(spot)
    case .hide(let name): try Self.app(name).hide()
    case .quit(let name):
      let app = try Self.app(name)
      let title = app.localizedName ?? "this app"
      if carefully { try await review("Quit \(title)?") }
      // The app itself asks about work that isn’t saved.
      guard app.terminate() else { throw TaskFailure("Couldn’t quit \(title).") }
    case .closeTabs:
      if carefully { try await review("Close the browser tabs I opened?") }
      let left = await OwnTabs.shared.close().left
      guard left == 0 else {
        throw TaskFailure("\(left == 1 ? "One page asks" : "\(left) pages ask") something first.")
      }
    }
  }

  @MainActor
  private static func press(
    _ keys: [String], times: Int = 1, review: Review, carefully: Bool
  ) async throws {
    let desktop = MacDesktop()
    guard let chord = Chord(keys, layout: desktop.layout) else {
      throw TaskFailure("This keyboard has no \(ScreenAgent.name(keys)).")
    }
    let focus = desktop.focus()
    let risk = Risk.press(chord, focus: focus)
    if risk != nil || carefully {
      let effect = risk.map { " " + $0.effect } ?? ""
      try await review("Press \(ScreenAgent.name(keys)) in \(focus.app)?\(effect)")
      guard desktop.focus().isSamePlace(as: focus) else {
        throw TaskFailure("Something else was selected in the meantime. Task stopped.")
      }
    }
    for index in 0..<times {
      if index > 0 { try await Task.sleep(for: .milliseconds(30)) }
      try Hands.shared.press(chord)
    }
  }

  @MainActor
  private static func app(_ name: String?) throws -> NSRunningApplication {
    let app = name.map(Applications.running) ?? NSWorkspace.shared.frontmostApplication
    guard let app else { throw TaskFailure("\(name ?? "That app") isn’t running.") }
    return app
  }

  // MARK: Windows

  // Screens measure from the bottom left, windows from the top left.
  static func frame(_ spot: Spot, of window: CGRect, on screen: CGRect) -> CGRect {
    let (half, high) = ((screen.width / 2).rounded(), (screen.height / 2).rounded())
    switch spot {
    case .left: return CGRect(x: screen.minX, y: screen.minY, width: half, height: screen.height)
    case .right:
      return CGRect(
        x: screen.minX + half, y: screen.minY, width: screen.width - half, height: screen.height)
    case .top: return CGRect(x: screen.minX, y: screen.minY, width: screen.width, height: high)
    case .bottom:
      return CGRect(
        x: screen.minX, y: screen.minY + high, width: screen.width, height: screen.height - high)
    case .center:
      let size = CGSize(
        width: min(window.width, screen.width), height: min(window.height, screen.height))
      return CGRect(
        origin: CGPoint(
          x: (screen.midX - size.width / 2).rounded(), y: (screen.midY - size.height / 2).rounded()),
        size: size)
    case .whole, .fullScreen, .minimized, .closed: return screen
    }
  }

  @MainActor
  static func arrange(
    _ spot: Spot, access: (any DesktopAccess)? = nil, screens: [CGRect]? = nil
  ) async throws {
    guard let front = NSWorkspace.shared.frontmostApplication else {
      throw TaskFailure("No active app. Try again.")
    }
    if access == nil { PageAccess.shared.pause(front.processIdentifier) }
    let access = try access ?? MacAccess(front)
    guard let window = access.element(access.root, kAXFocusedWindowAttribute) else {
      throw TaskFailure("\(access.name) has no window to move.")
    }
    let fullScreen = "AXFullScreen"
    let isFull = access.attribute(window, fullScreen) as? Bool == true
    switch spot {
    case .fullScreen(let on):
      guard isFull == on || access.write(window, fullScreen, on as CFBoolean) else {
        throw TaskFailure("This window can’t change to full screen.")
      }
    case .minimized:
      guard access.write(window, kAXMinimizedAttribute, true as CFBoolean) else {
        throw TaskFailure("This window can’t be minimized.")
      }
    case .closed:
      guard let button = access.element(window, kAXCloseButtonAttribute), access.press(button)
      else { throw TaskFailure("This window has no close button.") }
    default:
      guard !isFull else { throw TaskFailure("Leave full screen first.") }
      let screens = screens ?? visibleScreens()
      guard let old = access.frame(window),
        let screen = screens.first(where: { $0.contains(CGPoint(x: old.midX, y: old.midY)) })
          ?? screens.first
      else { throw TaskFailure("Couldn’t find this window’s display.") }
      let new = frame(spot, of: old, on: screen)
      // Some apps keep a minimum size, so the place comes last as well as first.
      var (origin, size) = (new.origin, new.size)
      guard let place = AXValueCreate(.cgPoint, &origin),
        let extent = AXValueCreate(.cgSize, &size),
        access.write(window, kAXPositionAttribute, place)
      else { throw TaskFailure("This window can’t be moved.") }
      _ = access.write(window, kAXSizeAttribute, extent)
      _ = access.write(window, kAXPositionAttribute, place)
    }
  }

  // Without the menu bar and the Dock.
  @MainActor
  private static func visibleScreens() -> [CGRect] {
    guard let primary = NSScreen.screens.first else { return [] }
    return NSScreen.screens.map { screen in
      var area = screen.visibleFrame
      area.origin.y = primary.frame.maxY - area.maxY
      return area
    }
  }
}

// MARK: Volume

extension Speaker {
  private static func output() -> AudioObjectID? {
    var address = AudioObjectPropertyAddress(
      mSelector: kAudioHardwarePropertyDefaultOutputDevice,
      mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var device = AudioObjectID(kAudioObjectUnknown)
    var size = UInt32(MemoryLayout<AudioObjectID>.size)
    let status = AudioObjectGetPropertyData(
      AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device)
    return status == noErr && device != kAudioObjectUnknown ? device : nil
  }

  private static func property(_ selector: AudioObjectPropertySelector)
    -> AudioObjectPropertyAddress
  {
    AudioObjectPropertyAddress(
      mSelector: selector, mScope: kAudioDevicePropertyScopeOutput,
      mElement: kAudioObjectPropertyElementMain)
  }

  // The same level the menu bar shows, from 0 to 1.
  static var level: Float? {
    guard let device = output() else { return nil }
    var address = property(kAudioHardwareServiceDeviceProperty_VirtualMainVolume)
    var value: Float32 = 0
    var size = UInt32(MemoryLayout<Float32>.size)
    return AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr
      ? value : nil
  }

  private static func set(_ level: Float) -> Bool {
    guard let device = output() else { return false }
    var address = property(kAudioHardwareServiceDeviceProperty_VirtualMainVolume)
    var value = Float32(min(1, max(0, level)))
    let size = UInt32(MemoryLayout<Float32>.size)
    return AudioObjectSetPropertyData(device, &address, 0, nil, size, &value) == noErr
  }

  private static func mute(_ on: Bool) -> Bool {
    guard let device = output() else { return false }
    var address = property(kAudioDevicePropertyMute)
    var value: UInt32 = on ? 1 : 0
    let size = UInt32(MemoryLayout<UInt32>.size)
    return AudioObjectSetPropertyData(device, &address, 0, nil, size, &value) == noErr
  }

  static func change(_ volume: Instant.Volume) -> Bool {
    switch volume {
    case .mute(let on): return mute(on)
    case .to(let percent):
      guard set(Float(percent) / 100) else { return false }
      _ = mute(percent == 0)
      return true
    case .by(let step):
      guard let level else { return false }
      let new = level + Float(step) / 100
      guard set(new) else { return false }
      _ = mute(new <= 0)
      return true
    }
  }
}
