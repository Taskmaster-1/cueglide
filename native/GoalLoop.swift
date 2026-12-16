import AppKit
import ApplicationServices

extension FocusedWindow {
  private func unique(_ choices: [Control]) throws -> Control? {
    guard choices.count <= 1 else {
      throw TaskFailure("Several controls match. Name one directly.")
    }
    return choices.first
  }

  private func searchField(in controls: [Control]) throws -> Control? {
    try unique(
      controls.filter {
        $0.isField
          && (["search", "search field", "find", "find field"].contains(Goal.key($0.label))
            || access.attribute($0.node, kAXSubroleAttribute) as? String == kAXSearchFieldSubrole)
      })
  }

  private func button(for goal: Goal, in controls: [Control]) async throws -> Control? {
    let candidates = controls.filter {
      !$0.isField && $0.role != kAXCheckBoxRole && !$0.label.isEmpty && $0.label.count <= 96
        && $0.label.rangeOfCharacter(from: .controlCharacters) == nil
    }
    for label in goal.labels {
      if let hit = try unique(candidates.filter({ Goal.key($0.label) == label })) {
        return hit
      }
    }
    // Only plausible controls can go to the local ranker. No raw text fields,
    // window titles or user content from a document appear in its input.
    let related = candidates.filter { candidate in
      let words = Goal.key(candidate.label).split(separator: " ")
      switch goal.kind {
      case .create:
        return ["new", "create", "add", "compose"].contains(String(words.first ?? ""))
          && (words.count == 1
            || words.contains(where: Goal.key(goal.target).split(separator: " ").contains))
      case .search: return words.contains("find") || words.contains("search")
      case .show:
        return words.contains(where: Goal.key(goal.target).split(separator: " ").contains)
          || (Goal.key(goal.target) == "settings" && words.contains("preferences"))
      }
    }
    guard let index = try await LocalModel.choose(goal.labels[0], labels: related.map(\.label))
    else {
      return nil
    }
    let selected = related[index]
    return try unique(candidates.filter { Goal.key($0.label) == Goal.key(selected.label) })
  }

  func focus(_ target: Control) async throws {
    try checkFocus()
    guard regularField(target.node), access.canEdit(target.node) else {
      throw TaskFailure("That field isn’t editable.")
    }
    if focused != target.node && !access.write(target.node, kAXFocusedAttribute, kCFBooleanTrue) {
      throw TaskFailure("Couldn’t focus the field.")
    }
    try await observe("Couldn’t verify focus.") { () -> Void? in
      try checkFocus()
      return focused == target.node ? () : nil
    }
    pinnedField = target.node
  }

  func empty(_ field: AXUIElement) -> Bool {
    regularField(field) && access.canEdit(field)
      && access.attribute(field, kAXNumberOfCharactersAttribute) as? Int == 0
  }

  // An observation may be repeated. A dispatched click is never replayed.
  // An exact create command can preview both the button and the complete
  // literal together. Its approval is valid only for a single new native editor.
  func pursue(_ goal: Goal, advance: () async throws -> Void, review: Review) async throws {
    let limit = goal.app == nil ? 5 : 4
    var pressed = false
    var reviewedBody: String?
    var previousFields: [AXUIElement] = []
    var previousWindow: AXUIElement?
    var attempts = 0
    var initialField: AXUIElement?
    var initialCount: Int?
    while attempts < limit {
      if attempts > 0 { try await advance() }
      attempts += 1
      try Task.checkCancellation()
      if window == nil {
        window = access.element(access.root, kAXFocusedWindowAttribute)
      }
      try checkFocus()
      let visible = try controls(menu: false)
      var field: Control?
      var payload: String?
      if goal.kind == .search {
        field = try searchField(in: visible)
        if pressed && field == nil {
          field = try await observe("Search opened, but no editable search field appeared.") {
            try searchField(in: controls(menu: false))
          }
        }
        payload = goal.target
      } else if pressed && goal.kind == .create {
        // A pre-existing blank field is not evidence of a new document.
        field = try await observe("Couldn’t verify a new empty editor. Check the app.") {
          try checkFocus()
          if let current = focused, empty(current),
            window != previousWindow || !previousFields.contains(current)
              || (initialField == current && (initialCount ?? 0) > 0)
          {
            return Control(node: current, role: kAXTextAreaRole, label: "")
          }
          let fresh = try controls(menu: false).filter {
            $0.isField && $0.role == kAXTextAreaRole && !previousFields.contains($0.node)
              && empty($0.node)
          }
          return try unique(fresh)
        }
        payload = goal.body
        if payload == nil { return }
      }
      if let field, let payload {
        let newlyFocused = focused == field.node && !previousFields.contains(field.node)
        try await focus(field)
        guard empty(field.node) else {
          throw TaskFailure("This field already contains text. Nothing written.")
        }
        let request = Request(intent: .insert, value: payload)
        if let reviewedBody, reviewedBody == payload, newlyFocused, !isWebField(field.node) {
          let editors = try controls(menu: false).filter {
            $0.role == kAXTextAreaRole && !previousFields.contains($0.node) && empty($0.node)
          }
          if editors.count == 1 && editors.first?.node == field.node {
            try await perform(request) { _ in
              try checkFocus()
              guard focused == field.node, empty(field.node), !isWebField(field.node) else {
                throw TaskFailure("The new editor changed. Nothing written.")
              }
            }
            return
          }
        }
        try await perform(request, review: review)
        return
      }
      guard !pressed else { throw TaskFailure("Couldn’t verify the result. Check the app.") }
      var target = try await button(for: goal, in: visible)
      if target == nil {
        target = try await button(for: goal, in: controls(menu: true))
      }
      guard let target else {
        if attempts == 1 {
          try await Task.sleep(for: .milliseconds(75))
          continue
        }
        throw TaskFailure("No matching control in \(access.name). Try naming a button.")
      }
      try checkFocus()
      let verb = target.isMenu ? "Choose" : "Click"
      let action = "\(verb) “\(target.label)” in \(access.name)"
      let body =
        goal.kind == .create && goal.labels.contains(Goal.key(target.label)) ? goal.body : nil
      if let body {
        try await review("\(action) and fill the new editor?\n\(body)")
      } else {
        try await review("\(action)?")
      }
      let fresh = try controls(menu: target.isMenu)
      let current = try unique(
        fresh.filter {
          $0.role == target.role && Goal.key($0.label) == Goal.key(target.label)
        })
      // A moved button can be found again, but an old approval cannot be reused.
      guard current?.node == target.node else { continue }
      previousFields = (target.isMenu ? try controls(menu: false) : fresh).filter(\.isField).map(
        \.node)
      previousWindow = window
      initialField = focused
      if let initialField, regularField(initialField) {
        initialCount = access.attribute(initialField, kAXNumberOfCharactersAttribute) as? Int
      }
      try await pressOnce(target.node)
      pressed = true
      reviewedBody = body
      if goal.kind == .show { return }
    }
    throw TaskFailure("The view kept changing. Task stopped.")
  }
}
