import AppKit
import ApplicationServices

// The handles are opaque identities only. All reads/writes use the local tree.
// No AX queries, permission prompts, model calls or live apps in these tests.
@MainActor
private final class SampleApp: DesktopAccess {
  let root = AXUIElementCreateApplication(10001)
  let window = AXUIElementCreateApplication(10002)
  let field = AXUIElementCreateApplication(10003)
  let checkbox = AXUIElementCreateApplication(10004)
  let button = AXUIElementCreateApplication(10005)
  let second = AXUIElementCreateApplication(10006)
  let bar = AXUIElementCreateApplication(10007)
  let menu = AXUIElementCreateApplication(10008)
  let name = "Sample"
  var active = true
  var focused: AXUIElement?
  var moved = false
  var replacement = ""
  var selected = "before"
  var checked = false
  var duplicate = false
  var secure = false
  var hiddenReads = 0
  var readbackDelay = 0
  var changedOnPress = true
  var expanded = false
  var position = 0.5
  var exposesBar = true
  var actions: [String] = []
  var reviews: [String] = []

  func attribute(_ item: AXUIElement, _ key: String) -> CFTypeRef? {
    if item == root {
      switch key {
      case kAXFocusedWindowAttribute: return moved ? second : window
      case kAXFocusedUIElementAttribute: return focused
      case kAXMenuBarAttribute: return menu
      default: return nil
      }
    }
    switch key {
    case kAXRoleAttribute:
      if item == window { return kAXWindowRole as CFString }
      if item == field { return kAXTextFieldRole as CFString }
      if item == checkbox { return kAXCheckBoxRole as CFString }
      if item == menu { return kAXMenuItemRole as CFString }
      return kAXButtonRole as CFString
    case kAXChildrenAttribute where item == window:
      if hiddenReads > 0 {
        hiddenReads -= 1
        return [] as NSArray
      }
      return (duplicate ? [button, second] : [button, field, checkbox]) as NSArray
    case kAXTitleAttribute:
      if item == button || item == second { return "Options" as CFString }
      if item == menu { return "New Tab…" as CFString }
      if item == checkbox { return "Spelling" as CFString }
      return nil
    case kAXSubroleAttribute where secure && item == field:
      return kAXSecureTextFieldSubrole as CFString
    case kAXPlaceholderValueAttribute where item == field: return "Search" as CFString
    case kAXWindowAttribute: return window
    case kAXPositionAttribute:
      var origin = CGPoint.zero
      return AXValueCreate(.cgPoint, &origin)
    case kAXSizeAttribute:
      var size = CGSize(width: 100, height: 100)
      return AXValueCreate(.cgSize, &size)
    case kAXSelectedTextRangeAttribute:
      var range = CFRange(location: 0, length: selected.utf16.count)
      return AXValueCreate(.cfRange, &range)
    case kAXSelectedTextAttribute: return selected.isEmpty ? nil : selected as CFString
    case kAXExpandedAttribute where item == button: return NSNumber(value: expanded)
    case kAXValueAttribute where item == checkbox: return NSNumber(value: checked)
    case kAXValueAttribute where item == bar: return NSNumber(value: position)
    case kAXVerticalScrollBarAttribute where exposesBar: return bar
    default: return nil
    }
  }

  func branch(_ item: AXUIElement, menu: Bool) -> (String, [AXUIElement])? {
    readBranch(item, menu: menu)
  }

  func canEdit(_ field: AXUIElement) -> Bool { field == self.field }

  func write(_ element: AXUIElement, _ key: String, _ value: CFTypeRef) -> Bool {
    guard element == field else { return false }
    if key == kAXFocusedAttribute {
      focused = element
      actions.append("focus")
      return true
    }
    if key == kAXSelectedTextAttribute, let text = value as? String {
      replacement = text
      actions.append("edit")
      return true
    }
    return false
  }

  func substring(_ field: AXUIElement, _ range: CFRange) -> String? {
    if readbackDelay > 0 {
      readbackDelay -= 1
      return nil
    }
    return field == self.field && range.length == replacement.utf16.count ? replacement : nil
  }

  func press(_ target: AXUIElement) -> Bool {
    if target == checkbox {
      actions.append("toggle")
      checked.toggle()
    } else if target == button {
      actions.append("press")
      if changedOnPress { expanded.toggle() }
    } else if target == menu {
      actions.append("menu")
      focused = field
    } else {
      return false
    }
    return true
  }

  func hit(_ point: CGPoint) -> AXUIElement? { field }

  func scroll(_ point: CGPoint, pixels: Int32) throws {
    position += pixels < 0 ? 0.2 : -0.2
    actions.append("scroll")
  }

  func run(_ text: String, onReview: @escaping @MainActor () -> Void = {}) async throws {
    let task = try await ComputerTask.parse(text)
    let context = try FocusedWindow(access: self)
    try await task.execute(
      advance: { self.actions.append("next") },
      review: { message in
        self.reviews.append(message)
        onReview()
      }
    ) { request, review in
      try await context.perform(request, review: review)
    }
  }
}

@MainActor
enum ComputerTests {
  static func expectFailure(_ fragment: String, action: () async throws -> Void) async throws {
    do {
      try await action()
      preconditionFailure("Expected task failure")
    } catch let error as TaskFailure {
      precondition(error.message.contains(fragment), error.message)
    }
  }

  static func run() async throws {
    let plan = try await ComputerTask.parse(
      "Open Maps and Routes, then focus Search and type bread and cheese then click Go")
    precondition(plan.steps.map(\.intent) == [.open, .focus, .insert])
    precondition(plan.steps.first?.value == "Maps and Routes")
    precondition(plan.steps.last?.value == "bread and cheese then click Go")
    try await expectFailure("five steps") {
      _ = try await ComputerTask.parse(
        "scroll down then scroll up then scroll down then scroll up then scroll down then scroll up"
      )
    }

    let app = SampleApp()
    app.hiddenReads = 1
    app.readbackDelay = 1
    try await app.run("Click Options then check Spelling then focus Search and type lunch tomorrow")
    precondition(app.actions == ["press", "next", "toggle", "next", "focus", "next", "edit"])
    precondition(app.reviews.count == 3 && app.reviews.last!.hasPrefix("4 of 4"))
    precondition(app.replacement == "lunch tomorrow" && app.checked)
    try await app.run("Turn on Spelling")
    precondition(app.actions.count == 7 && app.reviews.count == 3)
    try await app.run("Uncheck Spelling")
    precondition(!app.checked && app.actions.last == "toggle")

    let menu = SampleApp()
    menu.selected = ""
    try await menu.run("Choose New Tab then type Hello")
    precondition(menu.actions == ["menu", "next", "edit"])
    let scrolling = SampleApp()
    try await scrolling.run("Scroll down then scroll up")
    precondition(scrolling.actions == ["scroll", "next", "scroll"])
    scrolling.exposesBar = false
    try await expectFailure("Can’t verify") {
      try await scrolling.run("Scroll up then click Options")
    }
    precondition(scrolling.actions.last == "scroll" && scrolling.reviews.isEmpty)

    let stale = SampleApp()
    try await expectFailure("window changed") {
      try await stale.run("Click Options") { stale.moved = true }
    }
    stale.moved = false
    try await expectFailure("app changed") {
      try await stale.run("Check Spelling") { stale.active = false }
    }
    precondition(stale.actions.isEmpty)
    let field = SampleApp()
    field.focused = field.field
    try await expectFailure("Selection changed") {
      try await field.run("Type hello") { field.selected = "change" }
    }
    field.secure = true
    try await expectFailure("editable") { try await field.run("Type hello") }
    precondition(field.actions.isEmpty && field.reviews.count == 1)
    let ambiguous = SampleApp()
    ambiguous.duplicate = true
    try await expectFailure("Several") { try await ambiguous.run("Click Options") }
    precondition(ambiguous.actions.isEmpty && ambiguous.reviews.isEmpty)
    let unchanged = SampleApp()
    unchanged.changedOnPress = false
    try await expectFailure("1 of 2") {
      try await unchanged.run("Click Options then check Spelling")
    }
    precondition(unchanged.actions == ["press"] && unchanged.reviews.count == 1)
  }
}
