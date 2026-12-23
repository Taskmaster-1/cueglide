import AppKit
import ApplicationServices
import CryptoKit

// A verified range may be used for a short follow-up, never the original
// document, the full transcript or an approval.
struct EditReceipt {
  let window: AXUIElement
  let field: AXUIElement
  let range: CFRange
  let count: Int
  let digest: SHA256.Digest
  let instruction: String?
  let expires: TimeInterval
  var fresh: Bool { ProcessInfo.processInfo.systemUptime < expires }

  func matches(_ text: String) -> Bool {
    text.utf16.count == range.length && SHA256.hash(data: Data(text.utf8)) == digest
  }
}

// Stored only for the next turn, in the same helper as the original outline.
// A visual text match cannot produce a reference or authorize an action.
struct ControlReference {
  let window: AXUIElement
  let control: FocusedWindow.Control
  let bounds: CGRect
  let query: String
  let expires: TimeInterval

  @MainActor
  func verify(in surface: FocusedWindow) throws {
    try surface.checkFocus()
    guard expires > ProcessInfo.processInfo.systemUptime, surface.window == window,
      surface.access.frame(control.node) == bounds,
      try surface.controls(menu: false).contains(where: {
        $0.node == control.node && $0.label == control.label && $0.role == control.role
      })
    else { throw TaskFailure("That control changed. Point to it again.") }
  }

  static func action(_ phrase: String) -> Intent? {
    guard let named = Request.direct(phrase),
      [.click, .focus, .check, .uncheck].contains(named.intent),
      ["it", "that", "this"].contains(named.value.lowercased())
    else { return nil }
    return named.intent
  }

  @MainActor
  func follow(_ action: Intent, in surface: FocusedWindow, review: Review) async throws {
    try verify(in: surface)
    let name = control.label == query ? "“\(query)”" : "“\(control.label)” (\(query))"
    let verb: String
    let expected: Bool?
    switch action {
    case .click where !control.isField && control.role != kAXCheckBoxRole:
      verb = "Click"
      expected = nil
    case .focus where control.isField:
      verb = "Focus"
      expected = nil
    case .check, .uncheck:
      guard control.role == kAXCheckBoxRole, let state = surface.checked(control.node) else {
        throw TaskFailure("Point to a checkbox first.")
      }
      if state == (action == .check) { return }
      verb = action == .check ? "Check" : "Uncheck"
      expected = !state
    default:
      throw TaskFailure("Name the action and control directly.")
    }
    try await review("\(verb) \(name) in \(surface.access.name)?")
    try verify(in: surface)
    if let expected {
      guard surface.checked(control.node) == !expected, surface.access.press(control.node) else {
        throw TaskFailure("That option changed or couldn’t be set.")
      }
      try await observe("Couldn’t verify the change.") { () -> Void? in
        try surface.checkFocus()
        return surface.checked(control.node) == expected ? () : nil
      }
    } else if action == .focus {
      try await surface.focus(control)
    } else {
      try await surface.pressOnce(control.node)
    }
  }
}

@MainActor
final class FocusedWindow {
  var pointed: ControlReference?
  var previous: EditReceipt?
  private(set) var receipt: EditReceipt?
  let access: any DesktopAccess
  var window: AXUIElement?
  var pinnedField: AXUIElement?
  // How long to look for the effect of a click.
  var patience = 1.2
  private var currentWindow: AXUIElement? {
    access.element(access.root, kAXFocusedWindowAttribute)
  }
  var focused: AXUIElement? {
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

  func checkFocus() throws {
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

  func regularField(_ item: AXUIElement) -> Bool {
    guard let role = access.attribute(item, kAXRoleAttribute) as? String,
      [kAXTextFieldRole, kAXTextAreaRole].contains(role),
      access.attribute(item, kAXSubroleAttribute) as? String != kAXSecureTextFieldSubrole,
      access.attribute(item, "AXProtectedContent") as? Bool != true,
      access.attribute(item, kAXEnabledAttribute) as? Bool != false,
      let parent = access.element(item, kAXWindowAttribute), parent == window
    else { return false }
    return true
  }

  private func label(_ item: AXUIElement, field: Bool) -> String {
    for key in [kAXTitleAttribute, kAXDescriptionAttribute] {
      if let text = access.attribute(item, key) as? String, !text.isEmpty { return text }
    }
    guard field else { return "" }
    if let label = access.element(item, kAXTitleUIElementAttribute),
      let title = access.attribute(label, kAXValueAttribute) as? String, !title.isEmpty
    {
      return title
    }
    return access.attribute(item, kAXPlaceholderValueAttribute) as? String ?? ""
  }

  // Many pages add the shortcut to a name: “Send (⌘Enter)”, “Play (k)” or “Mute
  // keyboard shortcut m”.
  private static let shortcut = try? NSRegularExpression(
    pattern: #"\s*(?:\((?:[^()]*[⌘⌥⌃⇧][^()]*|[a-z]|esc|enter|space|"#
      + #"(?:ctrl|cmd|alt|option|shift)\s*\+[^()]*)\)|,?\s*keyboard shortcut .*)$"#,
    options: .caseInsensitive)

  private static func withoutShortcut(_ label: String) -> String {
    guard label.contains("(") || label.localizedCaseInsensitiveContains("shortcut") else {
      return label
    }
    let label = Outline.clean(label, 400)
    let whole = NSRange(label.startIndex..., in: label)
    return shortcut?.stringByReplacingMatches(in: label, range: whole, withTemplate: "") ?? label
  }

  // Small differences in how a page writes a name: “Sign-in”, “Reviews (1,234)”
  // or “Inbox, 3 unread”.
  static func resembles(_ name: String, _ label: String) -> Bool {
    let bare = withoutShortcut(label)
    if matches(name, bare) { return true }
    let (name, label) = (Risk.words(name), Risk.words(bare))
    let countable: Set = [
      "unread", "new", "item", "items", "result", "results", "message", "messages", "selected",
      "notification", "notifications", "total",
    ]
    return !name.isEmpty && label.starts(with: name)
      && label.dropFirst(name.count).allSatisfy { countable.contains($0) || $0.first!.isNumber }
  }

  struct Control {
    let node: AXUIElement
    let role: String
    let label: String
    // On a web page, what is out of view can be used but has no real place.
    var isInView = true
    var isField: Bool { role == kAXTextFieldRole || role == kAXTextAreaRole }
    var isMenu: Bool { role == kAXMenuItemRole }
  }

  // A positional request is bound to both the selected element and the
  // arrangement of matching controls. A relayout invalidates the preview.
  private struct NamedTarget: Equatable {
    let node: AXUIElement
    let role: String
    let label: String
    let frames: [CGRect]
    let qualifier: String

    var description: String { "“\(label)”" + qualifier }
  }

  private func control(_ request: Request) throws -> NamedTarget? {
    let names = request.spokenTarget ? LabelQuery.candidates(request.value) : [request.value]
    let aliases =
      request.spokenTarget && [.check, .uncheck].contains(request.intent)
      ? Request.toggleAliases(request.value) : []
    let ambiguous = TaskFailure("Several controls match. Choose one manually.")
    let isLoose = request.spokenTarget && request.intent != .menu
    var items = try controls(
      menu: request.intent == .menu, matching: request, labels: names + aliases,
      fits: isLoose ? Self.resembles : Self.matches)
    let exactly = items.filter { item in
      (names + aliases).contains { Self.matches($0, item.label) }
    }
    if !exactly.isEmpty { items = exactly }
    guard !items.isEmpty else { return nil }
    guard items.count == 1 || items.allSatisfy(\.isInView) else { throw ambiguous }
    func target(_ item: Control, frames: [CGRect] = [], qualifier: String = "") -> NamedTarget {
      NamedTarget(
        node: item.node, role: item.role, label: item.label,
        frames: frames, qualifier: qualifier)
    }

    if exactly.isEmpty {
      guard items.count == 1 else { throw ambiguous }
      return target(items[0])
    }
    let exact = items.filter { Self.matches(request.value, $0.label) }
    guard exact.count <= 1 else { throw ambiguous }
    if let hit = exact.first { return target(hit) }
    guard request.spokenTarget else { return nil }

    if names.count > 1 {
      let boxes = items.map { access.frame($0.node) }
      guard boxes.allSatisfy({ $0 != nil }) else { throw TaskFailure("The controls moved.") }
      do {
        if let index = try LabelQuery.resolve(
          request.value, labels: items.map(\.label),
          roles: items.map(\.role), frame: { boxes[$0] })
        {
          return target(
            items[index], frames: boxes.compactMap { $0 }, qualifier: " (\(request.value))")
        }
      } catch LabelQuery.Failure.ambiguous { throw ambiguous }
    }
    let alternatives = items.filter { item in
      aliases.contains { Self.matches($0, item.label) }
    }
    guard alternatives.count <= 1 else { throw ambiguous }
    return alternatives.first.map { target($0) }
  }

  func controls(
    menu: Bool, matching request: Request? = nil, labels: [String]? = nil,
    fits: @MainActor (String, String) -> Bool = matches, budget: TimeInterval = 1.8
  ) throws
    -> [Control]
  {
    try checkFocus()
    let labels = labels ?? request.map { [$0.value] }
    let root = menu ? access.element(access.root, kAXMenuBarAttribute) : window
    guard let root else { return [] }
    let bounds = menu ? nil : access.frame(root)
    let roles: Set<String>
    switch request?.intent {
    case nil where menu: roles = [kAXMenuItemRole]
    case nil:
      roles = [
        kAXTextFieldRole, kAXTextAreaRole, kAXButtonRole, kAXCheckBoxRole, kAXRadioButtonRole,
        kAXPopUpButtonRole,
        kAXMenuButtonRole, "AXLink",
      ]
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
    var matches: [Control] = []
    let deadline = ProcessInfo.processInfo.systemUptime + budget
    func checkTime() throws {
      guard ProcessInfo.processInfo.systemUptime < deadline else {
        throw TaskFailure("This window took too long to inspect.")
      }
    }
    // Web apps have menus of their own, inside the page.
    let webRoles = request?.intent == .click ? roles.union([kAXMenuItemRole]) : roles
    func add(_ item: AXUIElement, _ role: String, onWeb: Bool = false, inView: Bool = true) {
      let field = role == kAXTextFieldRole || role == kAXTextAreaRole
      guard (onWeb ? webRoles : roles).contains(role), !field || regularField(item) else { return }
      let title = label(item, field: field)
      guard labels?.contains(where: { fits($0, title) }) ?? true,
        access.attribute(item, kAXEnabledAttribute) as? Bool != false,
        access.attribute(item, "AXHidden") as? Bool != true
      else { return }
      if !menu, inView {
        guard let rect = access.frame(item), let bounds,
          bounds.contains(CGPoint(x: rect.midX, y: rect.midY))
        else { return }
      }
      matches.append(Control(node: item, role: role, label: title, isInView: inView))
    }
    // The browser looks for plain text, and pages differ in how they write a
    // name. Its longest word is enough to go by.
    let clues: Set<String>? = labels.map { names in
      Set(
        names.map { name in
          let words = Goal.key(name).components(separatedBy: " ")
          let longest = words.max { $0.count < $1.count } ?? ""
          return longest.isEmpty ? name : longest
        })
    }
    // A browser goes through its own page much faster, however long that is.
    // What is out of view only counts if nothing in view has the name.
    func search(_ page: AXUIElement) throws -> Bool {
      for inView in clues == nil ? [true] : [true, false] {
        let before = matches.count
        var seen: Set<AXUIElement> = []
        for clue in clues ?? [""] {
          let query = PageQuery(text: clue, isVisible: inView, limit: 300)
          guard let hits = access.search(page, for: query) else { return false }
          for hit in hits where seen.insert(hit).inserted {
            try checkTime()
            guard let role = access.attribute(hit, kAXRoleAttribute) as? String else { continue }
            add(hit, role, onWeb: true, inView: inView)
          }
        }
        if matches.count > before { break }
      }
      return true
    }
    while cursor < queue.count {
      try checkTime()
      let item = queue[cursor]
      cursor += 1
      guard let (role, children) = access.branch(item, menu: menu) else { continue }
      if !menu, role == "AXWebArea", try search(item) { continue }
      add(item, role)
      if !menu && roles.contains(role) { continue }
      guard queue.count + children.count <= 600 else {
        throw TaskFailure("Too many controls. Narrow the active window.")
      }
      queue.append(contentsOf: children)
    }
    try checkFocus()
    return matches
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
    let web = isWebField(original.field)
    func readPrevious(_ range: CFRange) throws -> String? {
      web ? try webText(original.field, range) : access.substring(original.field, range)
    }
    let replacement: String
    var followUp: EditReceipt?
    if request.intent == .rewrite {
      var source = original.text
      if source.isEmpty, let prior = previous, prior.fresh, prior.field == original.field,
        prior.window == window, prior.count == original.count,
        original.range.location == prior.range.location + prior.range.length,
        let verified = try readPrevious(prior.range), prior.matches(verified)
      {
        source = verified
        followUp = prior
      }
      guard !source.isEmpty else { throw TaskFailure("Select the text you want to edit.") }
      replacement = try await LocalModel.rewrite(source, instruction: request.value)
    } else {
      replacement = request.value
    }
    guard !replacement.isEmpty else { throw TaskFailure("Say what to type.") }
    if web { try WebTyping.validate(replacement) }
    if request.fill {
      guard web, original.count == 0, original.range.location == 0, original.range.length == 0,
        access.canSetValue(original.field)
      else { throw TaskFailure("Focus an empty web field that allows direct fill.") }
    }
    let verb =
      request.fill
      ? "Fill empty field"
      : followUp != nil
        ? "Revise last edit"
        : web
          ? (original.text.isEmpty ? "Type" : "Type over selection")
          : (original.text.isEmpty ? "Insert" : "Replace selection")
    try await review("\(verb) in \(access.name)?\n\(replacement)")
    try checkFocus()
    guard original.stillMatches(try selection()) else {
      throw TaskFailure("Selection changed. Nothing written.")
    }
    if let prior = followUp {
      var range = prior.range
      try checkFocus()
      guard prior.fresh, let current = try readPrevious(range), prior.matches(current),
        let value = AXValueCreate(.cfRange, &range),
        access.write(prior.field, kAXSelectedTextRangeAttribute, value)
      else {
        throw TaskFailure("Last edit changed. Select the text again.")
      }
      let selected = try selection()
      guard selected.field == prior.field, selected.range.location == range.location,
        prior.matches(selected.text)
      else { throw TaskFailure("Couldn’t verify the last edit.") }
    }
    try checkFocus()
    if request.fill {
      try await fillOnWeb(replacement, field: original.field)
    } else if web {
      try await typeOnWeb(
        replacement, field: original.field, range: followUp?.range ?? original.range,
        count: original.count)
    } else {
      guard access.write(original.field, kAXSelectedTextAttribute, replacement as CFString) else {
        throw TaskFailure("The app didn’t accept this edit.")
      }
    }
    let range = CFRange(
      location: followUp?.range.location ?? original.range.location, length: replacement.utf16.count
    )
    try await observe("Edit sent. Check the result in \(access.name).") { () -> Void? in
      try checkFocus()
      let result =
        web ? try webText(original.field, range) : access.substring(original.field, range)
      return result == replacement ? () : nil
    }
    if let window,
      let count = access.attribute(original.field, kAXNumberOfCharactersAttribute) as? Int
    {
      receipt = EditReceipt(
        window: window, field: original.field, range: range, count: count,
        digest: SHA256.hash(data: Data(replacement.utf8)),
        instruction: request.intent == .rewrite ? request.value : nil,
        expires: ProcessInfo.processInfo.systemUptime + 60)
    }
  }

  func checked(_ item: AXUIElement) -> Bool? {
    guard let value = access.attribute(item, kAXValueAttribute) as? NSNumber,
      value.intValue == 0 || value.intValue == 1
    else { return nil }
    return value.boolValue
  }

  private func namedAction(_ request: Request, review: Review) async throws {
    let hit = try await observe("Couldn’t find “\(request.value)” in \(access.name).") {
      try control(request)
    }
    try checkFocus()
    let target = hit.node
    let desired: Bool?
    let verb: String
    switch request.intent {
    case .focus:
      if request.inferred || !hit.qualifier.isEmpty {
        try await review("Focus \(hit.description) in \(access.name)?")
        guard try control(request) == hit else { throw TaskFailure("The field changed.") }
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
    try await review("\(verb) \(hit.description) in \(access.name)?")
    guard try control(request) == hit else { throw TaskFailure("The control changed.") }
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

  // The web page that an item is part of.
  private func page(around item: AXUIElement?) -> AXUIElement? {
    var item = item
    for _ in 0..<80 {
      guard let next = item, next != window else { return nil }
      if access.attribute(next, kAXRoleAttribute) as? String == "AXWebArea" { return next }
      item = access.element(next, kAXParentAttribute)
    }
    return nil
  }

  // What is in view on a page, and where. It moves with the page, and changes
  // when something opens.
  private struct Landmark: Equatable {
    let item: AXUIElement
    let place: CGPoint?
  }

  private func landmarks(_ page: AXUIElement?) -> [Landmark] {
    let query = PageQuery(kind: .anything, isVisible: true, limit: 120)
    let hits = page.flatMap { access.search($0, for: query) } ?? []
    return hits.map { Landmark(item: $0, place: access.frame($0)?.origin) }
  }

  func pressOnce(_ target: AXUIElement) async throws {
    let before = state(target)
    let page = page(around: target)
    var old = landmarks(page)
    // The user should see what is clicked and what comes of it.
    if page != nil, !old.contains(where: { $0.item == target }),
      access.perform("AXScrollToVisible", on: target)
    {
      _ = try? await observe("", timeout: 0.25) { () -> Void? in
        old = landmarks(page)
        return old.contains { $0.item == target } ? () : nil
      }
    }
    let oldFocus = focused
    let title = window.flatMap { access.attribute($0, kAXTitleAttribute) as? String }
    try checkFocus()
    guard access.press(target) else { throw TaskFailure("The app declined the click.") }
    var unseen = TaskFailure("Click sent. Couldn’t verify a change in \(access.name).")
    unseen.isUnseen = true
    try await observe(unseen, timeout: patience) { () -> Void? in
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
      return page != nil && landmarks(page) != old ? () : nil
    }
    pinnedField = nil
  }

  private func scroll(_ request: Request, review: Review) async throws {
    let down = request.intent == .scrollDown
    var atTheEdge = TaskFailure("Already at the \(down ? "end" : "start") of the page.")
    atTheEdge.isOutcome = true
    var unseen = TaskFailure("Scroll sent. Can’t verify the position in this app.")
    unseen.isUnseen = true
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
    var contentHeight: CGFloat = 0
    var viewportHeight = bounds.height
    for _ in 0..<16 {
      guard let item = node, item != window else { break }
      if let bar = access.element(item, kAXVerticalScrollBarAttribute) {
        scrollBar = bar
        viewportHeight = access.frame(item)?.height ?? bounds.height
        break
      }
      contentHeight = max(contentHeight, access.frame(item)?.height ?? 0)
      node = access.element(item, kAXParentAttribute)
    }
    func position() -> Double? {
      guard let bar = scrollBar else { return nil }
      return (access.attribute(bar, kAXValueAttribute) as? NSNumber)?.doubleValue
    }
    // Some apps hit-test the window itself until the first layout pass.
    if scrollBar == nil,
      let children = access.attribute(window, kAXChildrenAttribute) as? [AXUIElement]
    {
      for child in children.prefix(64) {
        if let rect = access.frame(child), rect.contains(point),
          let bar = access.element(child, kAXVerticalScrollBarAttribute)
        {
          scrollBar = bar
          viewportHeight = rect.height
          break
        }
      }
    }
    let before = position()
    let page = before == nil ? page(around: access.hit(point)) : nil
    let old = landmarks(page)
    let pixels = min(720, viewportHeight * 0.75)
    try checkFocus()
    if let bar = scrollBar, let before, (0...1).contains(before),
      access.attribute(bar, kAXRoleAttribute) as? String == kAXScrollBarRole,
      access.canSetValue(bar)
    {
      let delta = contentHeight > viewportHeight ? pixels / (contentHeight - viewportHeight) : 0.15
      let next = min(1, max(0, before + (down ? delta : -delta)))
      guard next != before else { throw atTheEdge }
      try checkFocus()
      guard access.write(bar, kAXValueAttribute, NSNumber(value: next)) else {
        throw TaskFailure("This app didn’t accept the scroll.")
      }
    } else {
      try await access.scroll(point, pixels: Int32(pixels) * (down ? -1 : 1))
    }
    guard let before else {
      guard !old.isEmpty else { throw unseen }
      return try await observe(atTheEdge, timeout: 0.6) { () -> Void? in
        try checkFocus()
        return landmarks(page) != old ? () : nil
      }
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
    case .locate, .visualLookup: try await locate(request, review: review)
    case .insert, .rewrite: try await edit(request, review: review)
    default: throw TaskFailure("Unsupported operation.")
    }
  }
}
