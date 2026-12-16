import AppKit
import ApplicationServices

// Keep native references for the duration of one explicit command only.
// No clipboard, global key injection, background polling or screenshots.
@MainActor
struct FocusedWindow {
  private let owner: NSRunningApplication
  private let app: AXUIElement
  private let window: AXUIElement
  private let name: String

  private static func attribute(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success else {
      return nil
    }
    return value
  }

  private static func element(_ parent: AXUIElement, _ key: String) -> AXUIElement? {
    guard let value = attribute(parent, key), CFGetTypeID(value) == AXUIElementGetTypeID() else {
      return nil
    }
    return (value as! AXUIElement)
  }

  private static func read<T>(_ item: CFTypeRef?, _ type: AXValueType, into output: inout T) -> Bool
  {
    guard let item, CFGetTypeID(item) == AXValueGetTypeID() else { return false }
    let value = item as! AXValue
    guard AXValueGetType(value) == type else { return false }
    return withUnsafeMutablePointer(to: &output) { AXValueGetValue(value, type, $0) }
  }

  private static func frame(_ item: AXUIElement) -> CGRect? {
    var origin = CGPoint.zero
    var size = CGSize.zero
    guard read(attribute(item, kAXPositionAttribute), .cgPoint, into: &origin),
      read(attribute(item, kAXSizeAttribute), .cgSize, into: &size),
      size.width > 0, size.height > 0
    else { return nil }
    return CGRect(origin: origin, size: size)
  }

  init(_ owner: NSRunningApplication) throws {
    guard AXIsProcessTrusted() else {
      throw TaskFailure("Allow Cueglide in System Settings → Privacy & Security → Accessibility.")
    }
    self.owner = owner
    name = owner.localizedName ?? "the current app"
    app = AXUIElementCreateApplication(owner.processIdentifier)
    AXUIElementSetMessagingTimeout(app, 0.25)
    guard let window = Self.element(app, kAXFocusedWindowAttribute) else {
      throw TaskFailure("No accessible window in this app.")
    }
    self.window = window
    try checkFocus()
  }

  private func checkFocus() throws {
    guard !owner.isTerminated, NSWorkspace.shared.frontmostApplication == owner,
      let focused = Self.element(app, kAXFocusedWindowAttribute), CFEqual(focused, window)
    else { throw TaskFailure("The active window changed. Try again.") }
  }

  private func control(named label: String, menu: Bool) throws -> AXUIElement {
    guard let bounds = Self.frame(window) else { throw TaskFailure("Can’t inspect this window.") }
    let start = ProcessInfo.processInfo.systemUptime
    let root = menu ? Self.element(app, kAXMenuBarAttribute) : window
    guard let root else { throw TaskFailure("This app has no readable menu bar.") }
    var queue = [root]
    var cursor = 0
    var match: AXUIElement?
    let roles: Set<String> = [
      kAXButtonRole, kAXCheckBoxRole, kAXRadioButtonRole, kAXPopUpButtonRole,
      kAXMenuButtonRole, "AXLink",
    ]
    while cursor < queue.count {
      guard ProcessInfo.processInfo.systemUptime - start < 1.8 else {
        throw TaskFailure("This window took too long to inspect.")
      }
      let item = queue[cursor]
      cursor += 1
      guard let role = Self.attribute(item, kAXRoleAttribute) as? String else { continue }
      if role == kAXTextFieldRole || role == kAXTextAreaRole { continue }
      if menu ? role == kAXMenuItemRole : roles.contains(role) {
        let title = Self.attribute(item, kAXTitleAttribute) as? String ?? ""
        let text =
          title.isEmpty ? (Self.attribute(item, kAXDescriptionAttribute) as? String ?? "") : title
        guard Self.matches(label, text),
          Self.attribute(item, kAXEnabledAttribute) as? Bool != false,
          Self.attribute(item, "AXHidden") as? Bool != true,
          menu || Self.isVisible(item, in: bounds)
        else { continue }
        try Self.record(item, into: &match)
        continue
      }
      // Limit both traversal and time spent waiting on another app.
      let children =
        (menu ? nil : Self.attribute(item, kAXVisibleChildrenAttribute) as? [AXUIElement])
        ?? Self.attribute(item, kAXChildrenAttribute) as? [AXUIElement] ?? []
      guard queue.count + children.count <= 600 else {
        throw TaskFailure("Too many controls. Narrow the active window.")
      }
      queue.append(contentsOf: children)
    }
    guard let match else { throw TaskFailure("Couldn’t find that control in \(name).") }
    return match
  }

  private static func record(_ candidate: AXUIElement, into result: inout AXUIElement?) throws {
    guard result == nil else {
      throw TaskFailure("Several controls match. Choose one manually.")
    }
    result = candidate
  }

  private static func isVisible(_ item: AXUIElement, in bounds: CGRect) -> Bool {
    guard let rect = frame(item) else { return false }
    return bounds.contains(CGPoint(x: rect.midX, y: rect.midY))
  }

  static func matches(_ label: String, _ name: String) -> Bool {
    let trimmed = name.trimmingCharacters(
      in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "….")))
    return !label.isEmpty && !trimmed.isEmpty
      && trimmed.localizedCaseInsensitiveCompare(label) == .orderedSame
  }

  private struct Selection {
    let field: AXUIElement
    let text: String
    let range: CFRange
    let count: Int?

    func stillMatches(_ current: Selection) -> Bool {
      CFEqual(field, current.field) && text.utf8.elementsEqual(current.text.utf8)
        && range.location == current.range.location && range.length == current.range.length
        && count == current.count
    }
  }

  static func check() {
    // Local handles only. Never query the desktop or ask for permission in tests.
    let field = AXUIElementCreateApplication(getpid())
    let other = AXUIElementCreateSystemWide()
    var match: AXUIElement?
    do {
      try record(field, into: &match)
      precondition(match != nil)
      try record(other, into: &match)
      preconditionFailure("Ambiguous control accepted")
    } catch {
      precondition(match != nil)
    }
    func sample(_ target: AXUIElement, _ text: String, _ start: Int, _ count: Int) -> Selection {
      Selection(
        field: target, text: text, range: CFRange(location: start, length: text.utf16.count),
        count: count)
    }
    let original = sample(field, "alpha", 2, 18)
    precondition(original.stillMatches(sample(field, "alpha", 2, 18)))
    precondition(!original.stillMatches(sample(other, "alpha", 2, 18)))
    precondition(!original.stillMatches(sample(field, "gamma", 2, 18)))
    precondition(!original.stillMatches(sample(field, "alpha", 3, 18)))
    precondition(!original.stillMatches(sample(field, "alpha", 2, 21)))
  }

  private func selection() throws -> Selection {
    guard let field = Self.element(app, kAXFocusedUIElementAttribute),
      let parent = Self.element(field, kAXWindowAttribute), CFEqual(parent, window),
      let role = Self.attribute(field, kAXRoleAttribute) as? String,
      [kAXTextFieldRole, kAXTextAreaRole].contains(role),
      Self.attribute(field, kAXSubroleAttribute) as? String != kAXSecureTextFieldSubrole,
      Self.attribute(field, "AXProtectedContent") as? Bool != true,
      Self.attribute(field, kAXEnabledAttribute) as? Bool != false
    else { throw TaskFailure("Focus a regular editable text field first.") }
    var canWrite: DarwinBoolean = false
    var range = CFRange()
    guard
      AXUIElementIsAttributeSettable(field, kAXSelectedTextAttribute as CFString, &canWrite)
        == .success,
      canWrite.boolValue,
      Self.read(Self.attribute(field, kAXSelectedTextRangeAttribute), .cfRange, into: &range),
      range.location >= 0, (0...4000).contains(range.length),
      let text = Self.attribute(field, kAXSelectedTextAttribute) as? String,
      text.utf16.count == range.length
    else {
      throw TaskFailure("This selection can’t be edited. Try a shorter selection in a text field.")
    }
    return Selection(
      field: field, text: text, range: range,
      count: Self.attribute(field, kAXNumberOfCharactersAttribute) as? Int)
  }

  private func edit(_ request: Request) async throws {
    let original = try selection()
    let replacement: String
    if request.intent == .rewrite {
      guard !original.text.isEmpty else { throw TaskFailure("Select the text you want to edit.") }
      replacement = try await LocalModel.rewrite(original.text, instruction: request.value)
    } else {
      replacement = request.value
    }
    guard !replacement.isEmpty else { throw TaskFailure("Say what to type.") }
    let verb = original.text.isEmpty ? "Insert" : "Replace selection"
    try await Computer.review("\(verb) in \(name)?\n\(replacement)")
    try checkFocus()
    let current = try selection()
    guard original.stillMatches(current) else {
      throw TaskFailure("Selection changed. Nothing written.")
    }
    try checkFocus()
    guard
      AXUIElementSetAttributeValue(
        original.field, kAXSelectedTextAttribute as CFString,
        replacement as CFString) == .success
    else {
      throw TaskFailure("The app didn’t accept this edit.")
    }
    var range = CFRange(location: original.range.location, length: replacement.utf16.count)
    var readback: CFTypeRef?
    if let value = AXValueCreate(.cfRange, &range),
      AXUIElementCopyParameterizedAttributeValue(
        original.field, kAXStringForRangeParameterizedAttribute as CFString,
        value, &readback) == .success,
      let text = readback as? String, text == replacement
    {
      return
    }
    throw TaskFailure("Edit sent. Check the result in \(name).")
  }

  func perform(_ request: Request) async throws {
    switch request.intent {
    case .click, .menu:
      let menu = request.intent == .menu
      let target = try control(named: request.value, menu: menu)
      let verb = menu ? "Choose" : "Click"
      try await Computer.review("\(verb) “\(request.value)” in \(name)?")
      try checkFocus()
      let fresh = try control(named: request.value, menu: menu)
      try checkFocus()
      guard CFEqual(fresh, target),
        AXUIElementPerformAction(fresh, kAXPressAction as CFString) == .success
      else { throw TaskFailure("The control changed or didn’t accept the click.") }
    case .scrollDown, .scrollUp:
      let down = request.intent == .scrollDown
      if request.inferred {
        try await Computer.review("Scroll \(down ? "down" : "up") in \(name)?")
      }
      guard let bounds = Self.frame(window),
        let scroll = CGEvent(
          scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
          wheel1: Int32(min(720, bounds.height * 0.7)) * (down ? -1 : 1), wheel2: 0, wheel3: 0)
      else { throw TaskFailure("Couldn’t scroll this window.") }
      scroll.location = CGPoint(x: bounds.midX, y: bounds.midY)
      try checkFocus()
      scroll.postToPid(owner.processIdentifier)
    case .insert, .rewrite: try await edit(request)
    default: throw TaskFailure("Unsupported operation.")
    }
  }
}
