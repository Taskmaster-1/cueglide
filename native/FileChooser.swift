import ApplicationServices
import Foundation

// Picks a file in the window that macOS shows for choosing one. It is the same
// window in every app, and each step is checked in it.
@MainActor
struct FileChooser {
  let access: any DesktopAccess
  let focused: () -> AXUIElement?
  let keepGoing: () -> Bool
  let press: ([String]) throws -> Void
  let type: (Character) throws -> Void
  // How long each step may take.
  var patience: TimeInterval = 3

  // A window of its own, or a part of the one that asks for the file.
  private var panel: AXUIElement? {
    func isOne(_ item: AXUIElement) -> Bool {
      access.attribute(item, kAXIdentifierAttribute) as? String == "open-panel"
    }
    let windows = access.attribute(access.root, kAXWindowsAttribute) as? [AXUIElement] ?? []
    for window in [OutlineReader.front(access)].compactMap({ $0 }) + windows {
      if isOne(window) { return window }
      let parts = access.attribute(window, kAXChildrenAttribute) as? [AXUIElement] ?? []
      if let sheet = parts.first(where: isOne) { return sheet }
    }
    return nil
  }

  private func button(in panel: AXUIElement) -> AXUIElement? {
    var queue = [panel]
    var next = 0
    while next < min(queue.count, 200) {
      let item = queue[next]
      next += 1
      if access.attribute(item, kAXIdentifierAttribute) as? String == "OKButton" { return item }
      guard let (role, parts) = access.branch(item, menu: false),
        ![kAXOutlineRole, kAXBrowserRole, kAXListRole, kAXTableRole].contains(role)
      else { continue }
      queue += parts
    }
    return nil
  }

  private func wait<T>(for value: () -> T?) async throws -> T? {
    let end = ProcessInfo.processInfo.systemUptime + patience
    while true {
      try Task.checkCancellation()
      guard keepGoing() else { throw TaskFailure("the user took over.") }
      if let value = value() { return value }
      guard ProcessInfo.processInfo.systemUptime < end else { return nil }
      try await Task.sleep(for: .milliseconds(20))
    }
  }

  // Nil as long as the panel has nothing to open.
  private func opener(in panel: AXUIElement) -> AXUIElement? {
    guard let button = button(in: panel),
      access.attribute(button, kAXEnabledAttribute) as? Bool != false
    else { return nil }
    return button
  }

  // Is this what is selected in the panel? A list of files can be long, so only
  // what is selected there gets a closer look.
  private func isSelected(_ file: URL, in panel: AXUIElement) -> Bool {
    let names = [file.lastPathComponent, FileManager.default.displayName(atPath: file.path)]
    func isNamed(_ item: AXUIElement, _ depth: Int = 0) -> Bool {
      let texts = [kAXValueAttribute, kAXTitleAttribute, kAXDescriptionAttribute].compactMap {
        access.attribute(item, $0) as? String
      }
      if !names.filter(texts.contains).isEmpty { return true }
      let parts = access.attribute(item, kAXChildrenAttribute) as? [AXUIElement] ?? []
      return depth < 4 && parts.prefix(12).contains { isNamed($0, depth + 1) }
    }
    var queue = [panel]
    var next = 0
    while next < min(queue.count, 300) {
      let item = queue[next]
      next += 1
      for list in [kAXSelectedRowsAttribute, kAXSelectedChildrenAttribute] {
        let selected = access.attribute(item, list) as? [AXUIElement] ?? []
        if selected.count == 1, isNamed(selected[0]) { return true }
      }
      if let (role, parts) = access.branch(item, menu: false), role != kAXOutlineRole {
        queue += parts.prefix(40)
      }
    }
    return false
  }

  // The field for a path that an interrupted attempt has left open.
  private static var leftover: AXUIElement?

  func pick(_ file: URL) async throws {
    guard let panel = try await wait(for: { panel }) else {
      throw TaskFailure("no file chooser is open. Press the button that opens it first.")
    }
    // Then something else is selected already, or a folder will do as well.
    let wasReady = opener(in: panel) != nil
    let before = focused()
    var field = before == Self.leftover ? before : nil
    if field == nil {
      // These keys open a field for a path.
      try press(["CMD", "SHIFT", "G"])
      field = try await wait { () -> AXUIElement? in
        guard let item = focused(), item != before,
          let role = access.attribute(item, kAXRoleAttribute) as? String,
          ScreenFocus.editors.contains(role),
          access.attribute(item, kAXSubroleAttribute) as? String != "AXSearchField"
        else { return nil }
        return item
      }
    }
    // One can be open already if the user interrupted this at the wrong moment.
    guard let field else {
      throw TaskFailure(
        "the file chooser opened no field for a path. If there is one already, press ESC once and "
          + "try again.")
    }
    Self.leftover = field
    func written() -> String { access.attribute(field, kAXValueAttribute) as? String ?? "" }
    if !written().isEmpty { try press(["CMD", "A"]) }
    for character in file.path {
      guard keepGoing(), focused() == field else { throw TaskFailure("the user took over.") }
      try type(character)
      try await Task.sleep(for: .microseconds(1800))
    }
    _ = try await wait { written().hasPrefix(file.path) ? true : nil }
    // It may have added the rest of a longer name.
    if written() != file.path, written().hasPrefix(file.path) { try press(["DELETE"]) }
    try press(["ENTER"])
    // The field goes away, and the file is selected in the list.
    let choice = try await wait { () -> AXUIElement? in
      guard focused() != field, let button = opener(in: panel),
        !wasReady || isSelected(file, in: panel)
      else { return nil }
      return button
    }
    guard let choice else {
      throw TaskFailure("the file chooser doesn’t take “\(file.lastPathComponent)”.")
    }
    guard access.press(choice), try await wait(for: { self.panel == nil ? true : nil }) != nil
    else {
      throw TaskFailure("the file chooser is still open.")
    }
  }
}
