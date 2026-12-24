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

  func pick(_ file: URL) async throws {
    guard let panel = try await wait(for: { panel }) else {
      throw TaskFailure("no file chooser is open. Press the button that opens it first.")
    }
    let before = focused()
    // These keys open a field for a path.
    try press(["CMD", "SHIFT", "G"])
    let field = try await wait { () -> AXUIElement? in
      guard let item = focused(), item != before,
        let role = access.attribute(item, kAXRoleAttribute) as? String,
        ScreenFocus.editors.contains(role),
        access.attribute(item, kAXSubroleAttribute) as? String != "AXSearchField"
      else { return nil }
      return item
    }
    guard let field else { throw TaskFailure("the file chooser has no field for a path.") }
    for character in file.path {
      guard keepGoing(), focused() == field else { throw TaskFailure("the user took over.") }
      try type(character)
      try await Task.sleep(for: .microseconds(1800))
    }
    func written() -> String { access.attribute(field, kAXValueAttribute) as? String ?? "" }
    _ = try await wait { written().hasPrefix(file.path) ? true : nil }
    // It may have added the rest of a longer name.
    if written() != file.path, written().hasPrefix(file.path) { try press(["DELETE"]) }
    try press(["ENTER"])
    // The field goes away, and the file is selected in the list.
    let choice = try await wait { () -> AXUIElement? in
      guard focused() != field, let button = button(in: panel),
        access.attribute(button, kAXEnabledAttribute) as? Bool != false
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
