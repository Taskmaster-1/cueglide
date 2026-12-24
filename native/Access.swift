import AppKit
import ApplicationServices

// What to look for on a web page. The browser itself goes through the page.
struct PageQuery {
  // Fields are the text fields and checkboxes, without the buttons and links.
  // Texts are the parts that a page’s text consists of. Frames are pages in it.
  enum Kind { case controls, fields, texts, frames, anything }
  var kind = Kind.controls
  // Part of a name.
  var text = ""
  var isVisible = false
  var limit = 400
}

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
  // A page in this app can’t tell a press request from a click with the mouse,
  // and its text comes without anything between one part and the next.
  var isChromium: Bool { get }
  func perform(_ action: String, on item: AXUIElement) -> Bool
  // The controls and links of a web page in one request, or nothing if the app can’t.
  func search(_ page: AXUIElement, for query: PageQuery) -> [AXUIElement]?
  // All the text of a web page, scrolled into view or not.
  func text(of page: AXUIElement) -> String?
  // What is selected there, and the elements in which that starts and ends.
  func selection(on page: AXUIElement) -> (text: String, ends: [AXUIElement])?
  func typeCharacter(_ character: Character) throws
  // At most 20 UTF-16 units, posted as one key press.
  func typeGroup(_ text: String) throws
  func hit(_ point: CGPoint) -> AXUIElement?
  func scroll(_ point: CGPoint, pixels: Int32) async throws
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

  // False if the app can’t be asked, or is busy for longer than that.
  static func answers(_ app: pid_t, within seconds: Float) async -> Bool {
    await Task.detached(priority: .userInitiated) {
      let app = AXUIElementCreateApplication(app)
      AXUIElementSetMessagingTimeout(app, seconds)
      var role: CFTypeRef?
      return AXUIElementCopyAttributeValue(app, kAXRoleAttribute as CFString, &role) == .success
    }.value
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

  func press(_ target: AXUIElement) -> Bool { perform(kAXPressAction, on: target) }

  var isChromium: Bool { PageAccess.engine(of: owner) != nil }

  // An app that is busy, or that opens a dialog first, answers too late. It has got
  // the request all the same, and a second one would press the button again.
  func perform(_ action: String, on item: AXUIElement) -> Bool {
    let result = AXUIElementPerformAction(item, action as CFString)
    return result == .success || result == .cannotComplete
  }

  func search(_ page: AXUIElement, for wanted: PageQuery) -> [AXUIElement]? {
    let keys: [String] =
      switch wanted.kind {
      case .controls: ["AXControlSearchKey", "AXLinkSearchKey"]
      case .fields: ["AXTextFieldSearchKey", "AXCheckBoxSearchKey"]
      case .texts: ["AXStaticTextSearchKey"]
      case .frames: ["AXFrameSearchKey"]
      case .anything:
        ["AXStaticTextSearchKey", "AXControlSearchKey", "AXLinkSearchKey", "AXGraphicSearchKey"]
      }
    var query: [String: Any] = [
      "AXDirection": "AXDirectionNext", "AXImmediateDescendantsOnly": false,
      "AXResultsLimit": wanted.limit, "AXVisibleOnly": wanted.isVisible, "AXSearchKey": keys,
    ]
    if !wanted.text.isEmpty { query["AXSearchText"] = wanted.text }
    var result: CFTypeRef?
    guard
      AXUIElementCopyParameterizedAttributeValue(
        page, "AXUIElementsForSearchPredicate" as CFString, query as CFDictionary, &result)
        == .success
    else { return nil }
    return result as? [AXUIElement]
  }

  func text(of page: AXUIElement) -> String? {
    func whole(_ page: AXUIElement) -> String? {
      // Safari’s range for the page itself can stop short at a frame.
      guard let start = attribute(page, "AXStartTextMarker"),
        let end = attribute(page, "AXEndTextMarker"),
        [start, end].allSatisfy({ CFGetTypeID($0) == AXTextMarkerGetTypeID() })
      else { return nil }
      let range = AXTextMarkerRangeCreate(nil, start as! AXTextMarker, end as! AXTextMarker)
      return ask(page, "AXStringForTextMarkerRange", range) as? String
    }
    guard let text = whole(page) else { return nil }
    // Chromium includes what is in the frames.
    let frames = isChromium ? [] : search(page, for: PageQuery(kind: .frames, limit: 20)) ?? []
    return ([text] + frames.compactMap(whole)).joined(separator: "\n")
  }

  func selection(on page: AXUIElement) -> (text: String, ends: [AXUIElement])? {
    guard let range = attribute(page, "AXSelectedTextMarkerRange"),
      CFGetTypeID(range) == AXTextMarkerRangeGetTypeID(),
      let text = ask(page, "AXStringForTextMarkerRange", range) as? String
    else { return nil }
    guard isChromium, !text.isEmpty else { return (text, []) }
    let markers = range as! AXTextMarkerRange
    let ends = [
      AXTextMarkerRangeCopyStartMarker(markers), AXTextMarkerRangeCopyEndMarker(markers),
    ].compactMap { ask(page, "AXUIElementForTextMarker", $0) }
    return (text, ends.map { $0 as! AXUIElement })
  }

  private func ask(_ page: AXUIElement, _ key: String, _ value: CFTypeRef) -> CFTypeRef? {
    // A long page takes longer than one of its buttons.
    AXUIElementSetMessagingTimeout(page, 1)
    defer { AXUIElementSetMessagingTimeout(page, 0) }
    var result: CFTypeRef?
    return AXUIElementCopyParameterizedAttributeValue(page, key as CFString, value, &result)
      == .success ? result : nil
  }

  func typeCharacter(_ character: Character) throws { try typeGroup(String(character)) }

  func typeGroup(_ text: String) throws {
    let units = Array(text.utf16)
    let modifiers: CGEventFlags = [.maskControl, .maskAlternate, .maskCommand, .maskShift]
    let key: CGKeyCode = text == " " ? 49 : 0
    guard (1...20).contains(units.count), text.allSatisfy(WebTyping.printable),
      CGEventSource.flagsState(.combinedSessionState).intersection(modifiers).isEmpty,
      let down = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: true),
      let up = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: false),
      active
    else { throw TaskFailure("Typing stopped. Check the field and release modifier keys.") }
    // The public action takes printable characters, never a key code or a shortcut.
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

  // The wheel turns what is under the pointer, so the pointer goes there and back.
  func scroll(_ point: CGPoint, pixels: Int32) async throws {
    guard active else { throw TaskFailure("Couldn’t scroll this window.") }
    let pointer = CGEvent(source: nil)?.location
    try await Hands.shared.scroll(at: point, dx: 0, dy: CGFloat(-pixels))
    if let pointer { try Hands.shared.move(to: pointer) }
  }
}

extension DesktopAccess {
  var isChromium: Bool { false }
  func perform(_ action: String, on item: AXUIElement) -> Bool { false }
  func search(_ page: AXUIElement, for query: PageQuery) -> [AXUIElement]? { nil }
  func text(of page: AXUIElement) -> String? { nil }
  func selection(on page: AXUIElement) -> (text: String, ends: [AXUIElement])? { nil }
  func typeGroup(_ text: String) throws { for letter in text { try typeCharacter(letter) } }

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
