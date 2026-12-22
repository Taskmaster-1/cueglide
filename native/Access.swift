import AppKit
import ApplicationServices

// All cross-process calls live here. Tests supply a local accessibility tree.
@MainActor
protocol DesktopAccess {
  var root: AXUIElement { get }
  var name: String { get }
  var active: Bool { get }
  func attribute(_ element: AXUIElement, _ key: String) -> CFTypeRef?
  func attributes(_ element: AXUIElement, _ keys: [String]) -> [String: CFTypeRef]?
  func branch(_ item: AXUIElement, menu: Bool) -> (String, [AXUIElement])?
  func canEdit(_ field: AXUIElement) -> Bool
  func canSetValue(_ item: AXUIElement) -> Bool
  func write(_ element: AXUIElement, _ key: String, _ value: CFTypeRef) -> Bool
  func substring(_ field: AXUIElement, _ range: CFRange) -> String?
  func press(_ target: AXUIElement) -> Bool
  func typeCharacter(_ character: Character) throws
  func hit(_ point: CGPoint) -> AXUIElement?
  func scroll(_ point: CGPoint, pixels: Int32) throws
}

@MainActor
struct MacAccess: DesktopAccess {
  private let owner: NSRunningApplication
  let root: AXUIElement
  let name: String
  var active: Bool {
    !owner.isTerminated && NSWorkspace.shared.frontmostApplication == owner
  }

  init(_ owner: NSRunningApplication) throws {
    guard AXIsProcessTrusted() else {
      throw TaskFailure("Allow Cueglide in System Settings → Privacy & Security → Accessibility.")
    }
    self.owner = owner
    name = owner.localizedName ?? "the current app"
    root = AXUIElementCreateApplication(owner.processIdentifier)
    AXUIElementSetMessagingTimeout(root, 0.25)
  }

  func attribute(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success else {
      return nil
    }
    return value
  }

  // Keep related checks in the same AX request. Optional attributes can be
  // unsupported, but a timeout must never be treated as a negative answer
  // to a protection check.
  func attributes(_ element: AXUIElement, _ keys: [String]) -> [String: CFTypeRef]? {
    var results: CFArray?
    guard
      AXUIElementCopyMultipleAttributeValues(element, keys as CFArray, [], &results) == .success,
      let values = results as? [AnyObject], values.count == keys.count
    else { return nil }
    var snapshot: [String: CFTypeRef] = [:]
    for (key, value) in zip(keys, values) {
      if value is NSNull { continue }
      var error = AXError.success
      if read(value, .axError, into: &error) {
        guard error == .attributeUnsupported || error == .noValue else { return nil }
        continue
      }
      snapshot[key] = value
    }
    return snapshot
  }

  // One cross-process request per node in the common case. Values and
  // selected text are deliberately absent from this lookup.
  func branch(_ item: AXUIElement, menu: Bool) -> (String, [AXUIElement])? {
    let keys =
      menu
      ? [kAXRoleAttribute, kAXChildrenAttribute]
      : [kAXRoleAttribute, kAXVisibleChildrenAttribute, kAXChildrenAttribute]
    var results: CFArray?
    guard AXUIElementCopyMultipleAttributeValues(item, keys as CFArray, [], &results) == .success,
      let values = results as? [AnyObject], values.count == keys.count,
      let role = values[0] as? String
    else { return readBranch(item, menu: menu) }
    if role == kAXTextFieldRole || role == kAXTextAreaRole { return (role, []) }
    for value in values.dropFirst() {
      if let children = value as? [AXUIElement] { return (role, children) }
    }
    return (role, [])
  }

  func canSetValue(_ item: AXUIElement) -> Bool {
    var settable: DarwinBoolean = false
    return AXUIElementIsAttributeSettable(item, kAXValueAttribute as CFString, &settable)
      == .success && settable.boolValue
  }

  func canEdit(_ field: AXUIElement) -> Bool {
    var canWrite: DarwinBoolean = false
    return AXUIElementIsAttributeSettable(field, kAXSelectedTextAttribute as CFString, &canWrite)
      == .success && canWrite.boolValue
  }

  func write(_ element: AXUIElement, _ key: String, _ value: CFTypeRef) -> Bool {
    AXUIElementSetAttributeValue(element, key as CFString, value) == .success
  }

  func substring(_ field: AXUIElement, _ range: CFRange) -> String? {
    var range = range
    var result: CFTypeRef?
    guard let value = AXValueCreate(.cfRange, &range),
      AXUIElementCopyParameterizedAttributeValue(
        field, kAXStringForRangeParameterizedAttribute as CFString, value, &result
      ) == .success
    else { return nil }
    return result as? String
  }

  func press(_ target: AXUIElement) -> Bool {
    AXUIElementPerformAction(target, kAXPressAction as CFString) == .success
  }

  func typeCharacter(_ character: Character) throws {
    let units = Array(String(character).utf16)
    let modifiers: CGEventFlags = [.maskControl, .maskAlternate, .maskCommand, .maskShift]
    let key: CGKeyCode = character == " " ? 49 : 0
    guard (1...20).contains(units.count), WebTyping.printable(character),
      CGEventSource.flagsState(.combinedSessionState).intersection(modifiers).isEmpty,
      let down = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: true),
      let up = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: false),
      active
    else { throw TaskFailure("Typing stopped. Check the field and release modifier keys.") }
    // The public action takes one printable character, never a key code or a shortcut.
    // Events go only to the foreground process which owns the reviewed field.
    for event in [down, up] {
      event.flags = []
      event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
      event.postToPid(owner.processIdentifier)
    }
  }

  func hit(_ point: CGPoint) -> AXUIElement? {
    var item: AXUIElement?
    guard AXUIElementCopyElementAtPosition(root, Float(point.x), Float(point.y), &item) == .success
    else { return nil }
    return item
  }

  func scroll(_ point: CGPoint, pixels: Int32) throws {
    guard active,
      let event = CGEvent(
        scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
        wheel1: pixels, wheel2: 0, wheel3: 0)
    else { throw TaskFailure("Couldn’t scroll this window.") }
    event.location = point
    event.postToPid(owner.processIdentifier)
  }
}

extension DesktopAccess {
  func attributes(_ element: AXUIElement, _ keys: [String]) -> [String: CFTypeRef]? {
    var snapshot: [String: CFTypeRef] = [:]
    for key in keys { snapshot[key] = attribute(element, key) }
    return snapshot
  }

  func readBranch(_ item: AXUIElement, menu: Bool) -> (String, [AXUIElement])? {
    guard let role = attribute(item, kAXRoleAttribute) as? String else { return nil }
    if role == kAXTextFieldRole || role == kAXTextAreaRole { return (role, []) }
    let children =
      (menu ? nil : attribute(item, kAXVisibleChildrenAttribute) as? [AXUIElement])
      ?? attribute(item, kAXChildrenAttribute) as? [AXUIElement] ?? []
    return (role, children)
  }

  func element(_ parent: AXUIElement, _ key: String) -> AXUIElement? {
    guard let value = attribute(parent, key), CFGetTypeID(value) == AXUIElementGetTypeID() else {
      return nil
    }
    return (value as! AXUIElement)
  }

  func read<T>(_ item: CFTypeRef?, _ type: AXValueType, into output: inout T) -> Bool {
    guard let item, CFGetTypeID(item) == AXValueGetTypeID() else { return false }
    let value = item as! AXValue
    guard AXValueGetType(value) == type else { return false }
    return withUnsafeMutablePointer(to: &output) { AXValueGetValue(value, type, $0) }
  }

  func frame(_ item: AXUIElement) -> CGRect? {
    var origin = CGPoint.zero
    var size = CGSize.zero
    guard read(attribute(item, kAXPositionAttribute), .cgPoint, into: &origin),
      read(attribute(item, kAXSizeAttribute), .cgSize, into: &size),
      size.width > 0, size.height > 0
    else { return nil }
    return CGRect(origin: origin, size: size)
  }
}
