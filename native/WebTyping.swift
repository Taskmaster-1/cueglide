import AppKit
import ApplicationServices

enum WebTyping {
  static func printable(_ character: Character) -> Bool {
    character.unicodeScalars.allSatisfy { scalar in
      !CharacterSet.controlCharacters.contains(scalar)
        && !CharacterSet.newlines.contains(scalar)
        && !(0xF700...0xF8FF).contains(scalar.value)
    }
  }

  static func validate(_ text: String) throws {
    guard !text.isEmpty, text.utf16.count <= 1800,
      text.allSatisfy({ printable($0) && String($0).utf16.count <= 20 })
    else {
      throw TaskFailure("Use a shorter single line of printable text.")
    }
  }
}

extension FocusedWindow {
  func isWebField(_ field: AXUIElement) -> Bool {
    var item = field
    for _ in 0..<32 {
      guard let parent = access.element(item, kAXParentAttribute), parent != item, parent != window
      else {
        return false
      }
      if access.attribute(parent, kAXRoleAttribute) as? String == "AXWebArea" { return true }
      item = parent
    }
    return false
  }

  private struct WebField {
    let selection: CFRange?
    let count: Int?
  }

  // Read metadata only. Never include the value or selected text in these
  // batches: establish focus, editability and protection before any readback.
  private func verifyField(_ field: AXUIElement) throws -> WebField {
    guard let window, access.active,
      let focus = access.attributes(
        access.root, [kAXFocusedWindowAttribute, kAXFocusedUIElementAttribute]),
      let parent = focus[kAXFocusedWindowAttribute], CFEqual(parent, window),
      let active = focus[kAXFocusedUIElementAttribute], CFEqual(active, field),
      let info = access.attributes(
        field,
        [
          kAXRoleAttribute, kAXSubroleAttribute, "AXProtectedContent", kAXEnabledAttribute,
          kAXWindowAttribute, kAXSelectedTextRangeAttribute, kAXNumberOfCharactersAttribute,
        ]),
      let role = info[kAXRoleAttribute] as? String,
      [kAXTextFieldRole, kAXTextAreaRole].contains(role),
      info[kAXSubroleAttribute] as? String != kAXSecureTextFieldSubrole,
      info["AXProtectedContent"] as? Bool != true,
      info[kAXEnabledAttribute] as? Bool != false,
      let containing = info[kAXWindowAttribute], CFEqual(containing, window),
      access.canEdit(field), access.active
    else { throw TaskFailure("The active field changed. Typing stopped.") }
    var range = CFRange()
    let valid = access.read(info[kAXSelectedTextRangeAttribute], .cfRange, into: &range)
    return WebField(
      selection: valid ? range : nil, count: info[kAXNumberOfCharactersAttribute] as? Int)
  }

  func webText(_ field: AXUIElement, _ range: CFRange) throws -> String? {
    let verified = try verifyField(field)
    return readWebText(field, range, verified: verified)
  }

  private func readWebText(_ field: AXUIElement, _ range: CFRange, verified: WebField) -> String? {
    if let value = access.substring(field, range) { return value }
    // Some web views only expose a value for the entire short field.
    guard let count = verified.count,
      count <= 4096, range.location >= 0, range.length <= count,
      range.location <= count - range.length,
      let value = access.attribute(field, kAXValueAttribute) as? String,
      value.utf16.count == count
    else { return nil }
    return (value as NSString).substring(
      with: NSRange(location: range.location, length: range.length))
  }

  // Explicit bulk input only. Unlike typing, this has no keyboard events.
  // Never retry a dispatched write, even if the browser reports an error.
  func fillOnWeb(_ text: String, field: AXUIElement) async throws {
    try WebTyping.validate(text)
    guard isWebField(field), access.canSetValue(field) else {
      throw TaskFailure("This field doesn't support direct fill. Use “type” instead.")
    }
    // Chromium publishes focus and value changes to AX asynchronously. Let
    // an update initiated during review propagate, then take a fresh snapshot.
    try await Task.sleep(for: .milliseconds(100))
    let before = try verifyField(field)
    guard before.count == 0, before.selection?.location == 0, before.selection?.length == 0,
      access.attribute(field, kAXValueAttribute) as? String == ""
    else { throw TaskFailure("Fill needs an empty field. Nothing written.") }
    guard access.write(field, kAXValueAttribute, text as CFString) else {
      throw TaskFailure("Couldn’t confirm the fill. Check the field before retrying.")
    }
    try await observe("Fill sent. Check the field before retrying.") { () -> Void? in
      let after = try verifyField(field)
      guard after.count == text.utf16.count,
        let value = access.attribute(field, kAXValueAttribute) as? String,
        value.utf8.elementsEqual(text.utf8)
      else { return nil }
      return ()
    }
  }

  func typeOnWeb(_ text: String, field: AXUIElement, range: CFRange, count: Int?) async throws {
    try WebTyping.validate(text)
    guard isWebField(field) else { throw TaskFailure("The web field changed.") }
    var cursor = range.location
    var selectionLength = range.length
    var expectedCount = count
    var lastProgress = ProcessInfo.processInfo.systemUptime
    for character in text {
      try Task.checkCancellation()
      let before = try verifyField(field)
      guard let caret = before.selection, caret.location == cursor,
        caret.length == selectionLength, expectedCount == before.count
      else { throw TaskFailure("The cursor moved. Typing stopped.") }

      let letter = String(character)
      let inserted = CFRange(location: cursor, length: letter.utf16.count)
      let next = cursor + inserted.length
      let nextCount = expectedCount.map { $0 - selectionLength + inserted.length }
      try access.typeCharacter(character)
      // Wait only for acknowledgement, never resend input on a timeout.
      let start = ProcessInfo.processInfo.systemUptime
      while true {
        try Task.checkCancellation()
        let after = try verifyField(field)
        if let current = after.selection, current.location == next, current.length == 0,
          after.count == nextCount, readWebText(field, inserted, verified: after) == letter
        {
          break
        }
        guard ProcessInfo.processInfo.systemUptime - start < 0.32 else {
          throw TaskFailure("The page didn’t confirm a character. Check the field before retrying.")
        }
        try await Task.sleep(for: .milliseconds(2))
      }
      cursor = next
      selectionLength = 0
      expectedCount = nextCount
      if ProcessInfo.processInfo.systemUptime - lastProgress >= 0.5 {
        emit("typing")
        lastProgress = ProcessInfo.processInfo.systemUptime
      }
    }
  }
}
