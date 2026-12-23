import AppKit
import ApplicationServices

// Works one listed control and checks the result in the app itself. Every
// failure says what happened, for the model to read.
@MainActor
struct ControlHands {
  let access: any DesktopAccess
  let window: AXUIElement
  // False once the user speaks or uses the mouse or keyboard.
  let keepGoing: () -> Bool
  let press: ([String]) throws -> Void
  // Clicks if nothing of another app is in the way.
  let click: (CGPoint) async throws -> Bool

  private var reader: OutlineReader { OutlineReader(access: access, bounds: .infinite) }

  func carryOut(_ step: ControlStep, on control: Outline.Control?) async throws {
    switch step {
    case .menu(let path): return try await pick(path)
    case .key, .open, .see, .read, .confirm, .say: throw TaskFailure("that needs another way.")
    case .fill, .add, .press, .set, .choose: break
    }
    guard let listed = control else { throw TaskFailure("there is no control with that number.") }
    var control = try check(listed)
    // A button can take a moment to notice what was just filled in.
    if !control.isEnabled,
      try await wait(0.6, for: { reader.control(listed.element)?.isEnabled != false })
    {
      control = try check(listed)
    }
    guard control.isEnabled else { throw TaskFailure("it’s disabled.") }
    switch step {
    case .fill(_, let text): try await write(text, into: control, replacing: true)
    case .add(_, let text): try await write(text, into: control, replacing: false)
    case .set(_, let on): try await set(control, on)
    case .choose(_, let option): try await choose(option, from: control)
    case .press: try await activate(control)
    case .key, .menu, .open, .see, .read, .confirm, .say: break
    }
  }

  private func wait(_ seconds: TimeInterval, for done: () -> Bool) async throws -> Bool {
    let end = ProcessInfo.processInfo.systemUptime + seconds
    while !done() {
      guard ProcessInfo.processInfo.systemUptime < end else { return false }
      try await Task.sleep(for: .milliseconds(2))
    }
    return true
  }

  private func proceed() throws {
    try Task.checkCancellation()
    guard keepGoing() else { throw TaskFailure("the user took over.") }
    guard access.active, OutlineReader.front(access) == window else {
      throw TaskFailure("another window came to the front.")
    }
  }

  // The same control must still be there. A new one with its name won’t do.
  private func check(_ listed: Outline.Control) throws -> Outline.Control {
    try proceed()
    guard var now = reader.control(listed.element, onWeb: listed.onWeb), now.kind == listed.kind,
      now.label == listed.label
    else { throw TaskFailure("it’s gone or has changed.") }
    guard !now.isSecret else { throw TaskFailure("the user has to fill that in.") }
    now.isVisible = listed.isVisible
    return now
  }

  // MARK: Text

  private func isFocused(_ control: Outline.Control) -> Bool {
    access.element(access.root, kAXFocusedUIElementAttribute) == control.element
  }

  private func focus(_ control: Outline.Control) async throws {
    if isFocused(control) { return }
    if access.write(control.element, kAXFocusedAttribute, kCFBooleanTrue),
      try await wait(0.5, for: { isFocused(control) })
    {
      return
    }
    // Some apps only react to the mouse.
    guard try await point(at: control), try await wait(0.5, for: { isFocused(control) }) else {
      throw TaskFailure("it can’t be selected.")
    }
  }

  private func count(_ control: Outline.Control) -> Int? {
    access.attribute(control.element, kAXNumberOfCharactersAttribute) as? Int
      ?? (access.attribute(control.element, kAXValueAttribute) as? String)?.utf16.count
  }

  private func value(_ control: Outline.Control) -> String? {
    guard count(control) ?? 0 <= 20_000 else { return nil }
    return access.attribute(control.element, kAXValueAttribute) as? String
  }

  // Fields format what is typed, such as a phone number, and editors curl
  // quotes. `kept` is what was there before, when the text was only added.
  static func holds(_ value: String, _ text: String, kept: String? = nil) -> Bool {
    func plain(_ text: String) -> String { text.filter { $0.isLetter || $0.isNumber } }
    let (now, new, old) = (plain(value), plain(text), plain(kept ?? ""))
    if new.isEmpty {
      return kept == nil ? value.trimmed == text.trimmed : value.contains(text.trimmed)
    }
    return kept == nil ? now == new : now.contains(new) && now.count == new.count + old.count
  }

  private func select(_ control: Outline.Control, _ count: Int) async throws {
    var all = CFRange(location: 0, length: count)
    var now = CFRange()
    if let range = AXValueCreate(.cfRange, &all),
      access.write(control.element, kAXSelectedTextRangeAttribute, range),
      try await wait(
        0.2,
        for: {
          access.read(
            access.attribute(control.element, kAXSelectedTextRangeAttribute), .cfRange, into: &now)
            && now.location == 0 && now.length >= count
        })
    {
      return
    }
    try press(["CMD", "A"])
    try await Task.sleep(for: .milliseconds(30))
  }

  // Many fields select everything as they get the cursor.
  private func keepContents(of control: Outline.Control) async throws {
    var range = CFRange()
    guard
      access.read(
        access.attribute(control.element, kAXSelectedTextRangeAttribute), .cfRange, into: &range),
      range.length > 0
    else { return }
    range = CFRange(location: range.location + range.length, length: 0)
    if let end = AXValueCreate(.cfRange, &range),
      access.write(control.element, kAXSelectedTextRangeAttribute, end),
      try await wait(
        0.2,
        for: {
          access.read(
            access.attribute(control.element, kAXSelectedTextRangeAttribute), .cfRange, into: &range
          ) && range.length == 0
        })
    {
      return
    }
    try press(["RIGHT"])
    try await Task.sleep(for: .milliseconds(30))
  }

  private func write(_ text: String, into control: Outline.Control, replacing: Bool) async throws {
    guard control.kind == .field else { throw TaskFailure("it isn’t a text field.") }
    if replacing, value(control) == text { return }
    // Nobody means to replace a whole document this way.
    guard !replacing || count(control) ?? 0 <= 2000 else {
      throw TaskFailure("it holds a long text. Select the part to change on the picture.")
    }
    let hadCursor = isFocused(control)
    try await focus(control)
    let before = value(control)
    if !replacing, !hadCursor { try await keepContents(of: control) }
    func landed(_ seconds: TimeInterval) async throws -> Bool {
      // Nothing to compare with. The next picture has to show it.
      guard let before else { return true }
      return try await wait(seconds) {
        value(control).map { Self.holds($0, text, kept: replacing ? nil : before) } == true
      }
    }
    func clear() async throws {
      guard replacing, let count = count(control), count > 0 else { return }
      try await select(control, count)
      if text.isEmpty { try press(["BACKSPACE"]) }
    }
    try await clear()
    // Mac apps take the whole text at once. Web pages only notice key presses.
    if !control.onWeb, !text.isEmpty, access.canEdit(control.element),
      access.write(control.element, kAXSelectedTextAttribute, text as CFString),
      try await landed(0.25)
    {
      return
    }
    try await type(text, into: control)
    if try await landed(0.35) { return }
    // A field that handles every key by itself can miss keys sent in groups.
    if replacing, !text.isEmpty {
      try await clear()
      try await type(text, into: control, slowly: true)
      if try await landed(0.5) { return }
    }
    let now = Outline.clean(value(control) ?? "")
    throw TaskFailure(now.isEmpty ? "the text didn’t arrive." : "it now holds “\(now)”.")
  }

  // At most 20 units each, without splitting what the user sees as one character.
  static func groups(_ text: String) -> [String] {
    var groups: [String] = []
    for character in text {
      let units = String(character).utf16.count
      if let last = groups.last, last.utf16.count + units <= 20 {
        groups[groups.count - 1].append(character)
      } else {
        groups.append(String(character))
      }
    }
    return groups
  }

  // The next group waits until the last one is in the field. A page that falls
  // behind would otherwise mix up their order.
  private func type(_ text: String, into control: Outline.Control, slowly: Bool = false)
    async throws
  {
    var misses = slowly ? 3 : 0
    for (index, line) in text.components(separatedBy: "\n").enumerated() {
      // Return alone would send a message in many chats.
      if index > 0 {
        try proceed()
        try press(["SHIFT", "ENTER"])
        try await Task.sleep(for: .milliseconds(20))
      }
      for group in Self.groups(line) {
        try proceed()
        guard isFocused(control) else { throw TaskFailure("the cursor moved to another field.") }
        guard misses < 3 else {
          for letter in group {
            try access.typeCharacter(letter)
            try await Task.sleep(for: .milliseconds(3))
          }
          continue
        }
        let before = count(control)
        try access.typeGroup(group)
        guard let before else {
          try await Task.sleep(for: .milliseconds(15))
          continue
        }
        // The first group can replace a selection, so any change counts there.
        let expected = before + group.utf16.count
        let isIn = try await wait(0.2) {
          guard let now = count(control) else { return false }
          return now >= expected || now < before
        }
        if !isIn { misses += 1 }
      }
    }
  }

  // MARK: Clicks

  // Clicks the middle of a control if that is what is really there.
  private func point(at control: Outline.Control) async throws -> Bool {
    guard !control.frame.isEmpty else { return false }
    let middle = CGPoint(x: control.frame.midX, y: control.frame.midY)
    var hit = access.hit(middle)
    for _ in 0..<6 {
      guard let item = hit else { return false }
      if item == control.element { return try await click(middle) }
      hit = access.element(item, kAXParentAttribute)
    }
    return false
  }

  private func activate(_ control: Outline.Control) async throws {
    // The next picture has to show what came of it.
    if control.onWeb, !control.isVisible {
      _ = access.perform("AXScrollToVisible", on: control.element)
    }
    // Pages often listen for the mouse itself. Apps handle a press request, and
    // so do the browsers that turn it into everything a mouse would do.
    if control.onWeb, !access.isChromium, control.kind != .checkbox, control.kind != .option {
      if try await point(at: control) { return }
      if access.perform("AXScrollToVisible", on: control.element) {
        try await Task.sleep(for: .milliseconds(60))
        if let moved = reader.control(control.element, onWeb: true),
          try await point(at: moved)
        {
          return
        }
      }
    }
    if access.press(control.element) { return }
    guard try await point(at: control) else { throw TaskFailure("it can’t be clicked.") }
  }

  private func set(_ control: Outline.Control, _ on: Bool) async throws {
    guard [.checkbox, .option, .tab].contains(control.kind), let now = reader.isOn(control) else {
      throw TaskFailure("it has no on and off.")
    }
    if now == on { return }
    guard on || control.kind == .checkbox else {
      throw TaskFailure("check another option instead.")
    }
    try await activate(control)
    // Never press twice. That could undo a change that was only slow to show.
    guard try await wait(0.8, for: { reader.isOn(control) == on }) else {
      throw TaskFailure("it didn’t change.")
    }
  }

  // MARK: Menus

  private func title(_ item: AXUIElement) -> String {
    [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute].lazy
      .compactMap { self.access.attribute(item, $0) as? String }.first { !$0.isEmpty } ?? ""
  }

  private func children(_ item: AXUIElement, _ role: String) -> [AXUIElement] {
    (access.attribute(item, kAXChildrenAttribute) as? [AXUIElement] ?? []).filter {
      access.attribute($0, kAXRoleAttribute) as? String == role
    }
  }

  private func find(_ name: String, among items: [AXUIElement]) throws -> AXUIElement {
    let named = items.map { ($0, title($0)) }.filter { !$0.1.isEmpty }
    let exact = named.filter { FocusedWindow.matches(name.trimmed, $0.1) }
    let close = named.filter { $0.1.localizedCaseInsensitiveContains(name) }
    if let hit = exact.first ?? (close.count == 1 ? close.first : nil) { return hit.0 }
    let names = named.prefix(40).map { Outline.clean($0.1, 40) }.joined(separator: ", ")
    throw TaskFailure("there is no “\(Outline.clean(name))”. It has: \(names).")
  }

  private func choose(_ option: String, from control: Outline.Control) async throws {
    guard control.kind == .choice else { throw TaskFailure("it isn’t a list to pick from.") }
    func isChosen() -> Bool {
      (access.attribute(control.element, kAXValueAttribute) as? String)
        .map { FocusedWindow.matches(option.trimmed, $0) } == true
    }
    if isChosen() { return }
    if control.onWeb {
      // A closed list on a page follows what is typed.
      try await focus(control)
      for letter in option {
        try proceed()
        guard isFocused(control) else { break }
        try access.typeCharacter(letter)
        try await Task.sleep(for: .milliseconds(3))
      }
      guard try await wait(0.4, for: isChosen) else {
        let now = access.attribute(control.element, kAXValueAttribute) as? String ?? ""
        throw TaskFailure(
          "no option “\(Outline.clean(option))” was picked. It’s set to “\(Outline.clean(now))”. "
            + "Press it to see the options.")
      }
      return
    }
    guard access.press(control.element) else { throw TaskFailure("it can’t be opened.") }
    var menu: AXUIElement?
    _ = try await wait(0.8) {
      menu = children(control.element, kAXMenuRole).first
      return menu.map { !children($0, kAXMenuItemRole).isEmpty } == true
    }
    guard let menu else { throw TaskFailure("its list didn’t open.") }
    do {
      let item = try find(option, among: children(menu, kAXMenuItemRole))
      guard access.press(item) else { throw TaskFailure("that option can’t be picked.") }
    } catch {
      _ = access.perform(kAXCancelAction, on: menu)
      throw error
    }
    guard try await wait(0.8, for: isChosen) else { throw TaskFailure("it didn’t change.") }
  }

  // Menu commands work without opening the menu on screen.
  private func pick(_ path: [String]) async throws {
    try proceed()
    guard let bar = access.element(access.root, kAXMenuBarAttribute) else {
      throw TaskFailure("this app has no menu bar.")
    }
    var item = try find(path[0], among: children(bar, kAXMenuBarItemRole))
    for name in path.dropFirst() {
      guard let menu = children(item, kAXMenuRole).first else {
        throw TaskFailure("“\(title(item))” has no items.")
      }
      item = try find(name, among: children(menu, kAXMenuItemRole))
    }
    guard access.attribute(item, kAXEnabledAttribute) as? Bool != false else {
      throw TaskFailure("“\(title(item))” is disabled.")
    }
    guard access.press(item) else { throw TaskFailure("“\(title(item))” can’t be picked.") }
  }
}

extension String {
  fileprivate var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
