import AppKit
import ApplicationServices

@MainActor
final class FocusedWindow {
  private let access: any DesktopAccess
  private var window: AXUIElement?
  private var pinnedField: AXUIElement?
  private var currentWindow: AXUIElement? {
    access.element(access.root, kAXFocusedWindowAttribute)
  }
  private var focused: AXUIElement? {
    access.element(access.root, kAXFocusedUIElementAttribute)
  }

  init(access: any DesktopAccess) throws {
    self.access = access
    try checkApp()
    window = currentWindow
  }

  private func checkApp() throws {
    guard access.active else { throw TaskFailure("The active app changed. Task stopped.") }
  }

  private func checkFocus() throws {
    try checkApp()
    guard currentWindow == window else {
      throw TaskFailure("The active window changed. Task stopped.")
    }
  }

  static func matches(_ label: String, _ name: String) -> Bool {
    let trimmed = name.trimmingCharacters(
      in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "….")))
    return !label.isEmpty && !trimmed.isEmpty
      && trimmed.localizedCaseInsensitiveCompare(label) == .orderedSame
  }

  private func regularField(_ item: AXUIElement) -> Bool {
    guard let role = access.attribute(item, kAXRoleAttribute) as? String,
      [kAXTextFieldRole, kAXTextAreaRole].contains(role),
      access.attribute(item, kAXSubroleAttribute) as? String != kAXSecureTextFieldSubrole,
      access.attribute(item, "AXProtectedContent") as? Bool != true,
      access.attribute(item, kAXEnabledAttribute) as? Bool != false,
      let parent = access.element(item, kAXWindowAttribute), parent == window
    else { return false }
    return true
  }

  private func named(_ item: AXUIElement, _ name: String, field: Bool) -> Bool {
    for key in [kAXTitleAttribute, kAXDescriptionAttribute] {
      if let text = access.attribute(item, key) as? String, !text.isEmpty {
        return Self.matches(name, text)
      }
    }
    guard field else { return false }
    if let label = access.element(item, kAXTitleUIElementAttribute),
      let title = access.attribute(label, kAXValueAttribute) as? String, !title.isEmpty
    {
      return Self.matches(name, title)
    }
    return Self.matches(name, access.attribute(item, kAXPlaceholderValueAttribute) as? String ?? "")
  }

  private func control(_ request: Request) throws -> AXUIElement? {
    try checkFocus()
    let menu = request.intent == .menu
    let field = request.intent == .focus
    let root = menu ? access.element(access.root, kAXMenuBarAttribute) : window
    guard let root else { return nil }
    let bounds = menu ? nil : access.frame(root)
    let roles: Set<String>
    switch request.intent {
    case .menu: roles = [kAXMenuItemRole]
    case .focus: roles = [kAXTextFieldRole, kAXTextAreaRole]
    case .check, .uncheck: roles = [kAXCheckBoxRole]
    default:
      roles = [
        kAXButtonRole, kAXCheckBoxRole, kAXRadioButtonRole, kAXPopUpButtonRole,
        kAXMenuButtonRole, "AXLink",
      ]
    }
    var queue = [root]
    var cursor = 0
    var match: AXUIElement?
    let deadline = ProcessInfo.processInfo.systemUptime + 1.8
    while cursor < queue.count {
      guard ProcessInfo.processInfo.systemUptime < deadline else {
        throw TaskFailure("This window took too long to inspect.")
      }
      let item = queue[cursor]
      cursor += 1
      guard let (role, children) = access.branch(item, menu: menu) else { continue }
      if roles.contains(role), !field || regularField(item),
        named(item, request.value, field: field),
        access.attribute(item, kAXEnabledAttribute) as? Bool != false,
        access.attribute(item, "AXHidden") as? Bool != true
      {
        if !menu {
          guard let rect = access.frame(item), let bounds,
            bounds.contains(CGPoint(x: rect.midX, y: rect.midY))
          else { continue }
        }
        guard match == nil else {
          throw TaskFailure("Several controls match. Choose one manually.")
        }
        match = item
      }
      if !menu && roles.contains(role) { continue }
      guard queue.count + children.count <= 600 else {
        throw TaskFailure("Too many controls. Narrow the active window.")
      }
      queue.append(contentsOf: children)
    }
    return match
  }

  private struct Selection {
    let field: AXUIElement
    let text: String
    let range: CFRange
    let count: Int?

    func stillMatches(_ current: Selection) -> Bool {
      field == current.field && text.utf8.elementsEqual(current.text.utf8)
        && range.location == current.range.location && range.length == current.range.length
        && count == current.count
    }
  }

  private func selection() throws -> Selection {
    guard let field = focused, pinnedField == nil || field == pinnedField,
      regularField(field), access.canEdit(field)
    else { throw TaskFailure("Focus a regular editable text field first.") }
    var range = CFRange()
    guard
      access.read(access.attribute(field, kAXSelectedTextRangeAttribute), .cfRange, into: &range),
      range.location >= 0, (0...4000).contains(range.length),
      let text = range.length == 0
        ? "" : access.attribute(field, kAXSelectedTextAttribute) as? String,
      text.utf16.count == range.length
    else { throw TaskFailure("This selection can’t be edited. Try a shorter selection.") }
    return Selection(
      field: field, text: text, range: range,
      count: access.attribute(field, kAXNumberOfCharactersAttribute) as? Int)
  }

  private func edit(_ request: Request, review: Review) async throws {
    // A newly opened window may publish its field just after becoming active.
    // Once we have a target, never wait for a different one to take its place.
    if pinnedField == nil && focused == nil {
      _ = try await observe("Focus an editable text field first.") {
        try checkFocus()
        return focused
      }
    }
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
    try await review("\(verb) in \(access.name)?\n\(replacement)")
    try checkFocus()
    guard original.stillMatches(try selection()) else {
      throw TaskFailure("Selection changed. Nothing written.")
    }
    try checkFocus()
    guard access.write(original.field, kAXSelectedTextAttribute, replacement as CFString) else {
      throw TaskFailure("The app didn’t accept this edit.")
    }
    let range = CFRange(location: original.range.location, length: replacement.utf16.count)
    try await observe("Edit sent. Check the result in \(access.name).") { () -> Void? in
      try checkFocus()
      return access.substring(original.field, range) == replacement ? () : nil
    }
  }

  private func checked(_ item: AXUIElement) -> Bool? {
    guard let value = access.attribute(item, kAXValueAttribute) as? NSNumber,
      value.intValue == 0 || value.intValue == 1
    else { return nil }
    return value.boolValue
  }

  private func namedAction(_ request: Request, review: Review) async throws {
    let target = try await observe("Couldn’t find “\(request.value)” in \(access.name).") {
      try control(request)
    }
    try checkFocus()
    let desired: Bool?
    let verb: String
    switch request.intent {
    case .focus:
      if request.inferred {
        try await review("Focus “\(request.value)” in \(access.name)?")
        guard try control(request) == target else { throw TaskFailure("The field changed.") }
      }
      try checkFocus()
      if focused != target && !access.write(target, kAXFocusedAttribute, kCFBooleanTrue) {
        throw TaskFailure("Couldn’t focus that field.")
      }
      try await observe("The field didn’t receive focus.") { () -> Void? in
        try checkFocus()
        return focused == target ? () : nil
      }
      pinnedField = target
      return
    case .check, .uncheck:
      desired = request.intent == .check
      guard let current = checked(target) else { throw TaskFailure("Can’t read that checkbox.") }
      if current == desired { return }
      verb = current ? "Uncheck" : "Check"
    default:
      desired = nil
      verb = request.intent == .menu ? "Choose" : "Click"
    }
    try await review("\(verb) “\(request.value)” in \(access.name)?")
    guard try control(request) == target else { throw TaskFailure("The control changed.") }
    try checkFocus()
    if let desired {
      guard let current = checked(target) else { throw TaskFailure("Can’t read that checkbox.") }
      if current == desired { return }
      guard access.press(target) else { throw TaskFailure("The app declined the change.") }
      try await observe("The checkbox didn’t change. Check the app.") { () -> Void? in
        try checkFocus()
        return checked(target) == desired ? () : nil
      }
      return
    }
    try await pressOnce(target)
  }

  // Track observable state, never the contents of surrounding text fields.
  private struct ButtonState {
    let enabled: Bool?
    let selected: Bool?
    let expanded: Bool?
    let value: Int?
    let title: String?

    // An attribute timing out is not evidence that the button changed state.
    func changed(from previous: Self) -> Bool {
      func differs<T: Equatable>(_ before: T?, _ after: T?) -> Bool {
        guard let before, let after else { return false }
        return before != after
      }
      return differs(previous.enabled, enabled) || differs(previous.selected, selected)
        || differs(previous.expanded, expanded) || differs(previous.value, value)
        || differs(previous.title, title)
    }
  }

  private func state(_ target: AXUIElement) -> ButtonState {
    ButtonState(
      enabled: access.attribute(target, kAXEnabledAttribute) as? Bool,
      selected: access.attribute(target, kAXSelectedAttribute) as? Bool,
      expanded: access.attribute(target, kAXExpandedAttribute) as? Bool,
      value: access.attribute(target, kAXValueAttribute) as? Int,
      title: access.attribute(target, kAXTitleAttribute) as? String)
  }

  private func pressOnce(_ target: AXUIElement) async throws {
    let before = state(target)
    let oldFocus = focused
    let title = window.flatMap { access.attribute($0, kAXTitleAttribute) as? String }
    try checkFocus()
    guard access.press(target) else { throw TaskFailure("The app declined the click.") }
    try await observe("Click sent. Couldn’t verify a change in \(access.name).") { () -> Void? in
      try checkApp()
      let observedWindow = currentWindow
      if let next = observedWindow, next != window {
        window = next
        return ()
      }
      guard let window, observedWindow == window else { return nil }
      if let title, let newTitle = access.attribute(window, kAXTitleAttribute) as? String,
        newTitle != title
      {
        return ()
      }
      if let field = focused, field != oldFocus, regularField(field) { return () }
      if let after = access.attribute(target, kAXRoleAttribute) as? String, !after.isEmpty,
        state(target).changed(from: before)
      {
        return ()
      }
      return nil
    }
    pinnedField = nil
  }

  private func scroll(_ request: Request, review: Review) async throws {
    let down = request.intent == .scrollDown
    if request.inferred {
      try await review("Scroll \(down ? "down" : "up") in \(access.name)?")
    }
    try checkFocus()
    guard let window, let bounds = access.frame(window) else {
      throw TaskFailure("Can’t scroll this window.")
    }
    let point = CGPoint(x: bounds.midX, y: bounds.midY)
    var node = access.hit(point)
    var scrollBar: AXUIElement?
    for _ in 0..<16 {
      guard let item = node, item != window else { break }
      if let bar = access.element(item, kAXVerticalScrollBarAttribute) {
        scrollBar = bar
        break
      }
      node = access.element(item, kAXParentAttribute)
    }
    func position() -> Double? {
      guard let bar = scrollBar else { return nil }
      return (access.attribute(bar, kAXValueAttribute) as? NSNumber)?.doubleValue
    }
    let before = position()
    try checkFocus()
    try access.scroll(point, pixels: Int32(min(720, bounds.height * 0.7)) * (down ? -1 : 1))
    guard let before else {
      throw TaskFailure("Scroll sent. Can’t verify the position in this app.")
    }
    try await observe("No movement detected. Check the page.") { () -> Void? in
      try checkFocus()
      guard let after = position() else { return nil }
      return (down ? after > before : after < before) ? () : nil
    }
  }

  func perform(_ request: Request, review: Review) async throws {
    if window == nil && request.intent != .menu {
      window = try await observe("No accessible window in this app.") {
        try checkApp()
        return currentWindow
      }
    }
    try checkFocus()
    switch request.intent {
    case .click, .menu, .focus, .check, .uncheck:
      try await namedAction(request, review: review)
    case .scrollDown, .scrollUp: try await scroll(request, review: review)
    case .insert, .rewrite: try await edit(request, review: review)
    default: throw TaskFailure("Unsupported operation.")
    }
  }
}
