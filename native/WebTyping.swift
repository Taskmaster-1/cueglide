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

  private func verifyField(_ field: AXUIElement) throws {
    try checkFocus()
    guard focused == field, regularField(field), access.canEdit(field) else {
      throw TaskFailure("The active field changed. Typing stopped.")
    }
  }

  func webText(_ field: AXUIElement, _ range: CFRange) throws -> String? {
    try verifyField(field)
    if let value = access.substring(field, range) { return value }
    // Some web views only expose a value for the entire short field.
    guard let count = access.attribute(field, kAXNumberOfCharactersAttribute) as? Int,
      count <= 4096, range.location >= 0, range.length <= count,
      range.location <= count - range.length,
      let value = access.attribute(field, kAXValueAttribute) as? String,
      value.utf16.count == count
    else { return nil }
    return (value as NSString).substring(
      with: NSRange(location: range.location, length: range.length))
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
      try verifyField(field)
      var caret = CFRange()
      guard
        access.read(access.attribute(field, kAXSelectedTextRangeAttribute), .cfRange, into: &caret),
        caret.location == cursor, caret.length == selectionLength,
        expectedCount == access.attribute(field, kAXNumberOfCharactersAttribute) as? Int
      else { throw TaskFailure("The cursor moved. Typing stopped.") }

      let letter = String(character)
      let inserted = CFRange(location: cursor, length: letter.utf16.count)
      let next = cursor + inserted.length
      let nextCount = expectedCount.map { $0 - selectionLength + inserted.length }
      try access.typeCharacter(character)
      // Wait only for acknowledgement, never resend input on a timeout.
      let start = ProcessInfo.processInfo.systemUptime
      while true {
        try verifyField(field)
        var current = CFRange()
        if access.read(
          access.attribute(field, kAXSelectedTextRangeAttribute), .cfRange, into: &current),
          current.location == next, current.length == 0,
          access.attribute(field, kAXNumberOfCharactersAttribute) as? Int == nextCount,
          try webText(field, inserted) == letter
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
