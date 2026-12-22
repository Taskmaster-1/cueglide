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
  var separated = false
  var reversed = false
  var swapped = false
  var showFieldAfterPress = false
  var secure = false
  var windowReads = 0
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
      windowReads += 1
      if hiddenReads > 0 {
        hiddenReads -= 1
        return [] as NSArray
      }
      if showFieldAfterPress && !expanded { return [button, checkbox] as NSArray }
      return (duplicate ? [button, second] : [swapped ? second : button, field, checkbox])
        as NSArray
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
      if separated && item == (reversed ? button : second) { origin.x = 60 }
      return AXValueCreate(.cgPoint, &origin)
    case kAXSizeAttribute:
      var size = CGSize(width: separated && item != window ? 30 : 100, height: 100)
      return AXValueCreate(.cgSize, &size)
    case kAXNumberOfCharactersAttribute where item == field:
      return NSNumber(value: max(selected.utf16.count, replacement.utf16.count))
    case kAXSelectedTextRangeAttribute:
      var range = CFRange(location: 0, length: selected.utf16.count)
      return AXValueCreate(.cfRange, &range)
    case kAXSelectedTextAttribute: return selected.isEmpty ? nil : selected as CFString
    case kAXExpandedAttribute where item == button || item == second:
      return NSNumber(value: expanded)
    case kAXValueAttribute where item == checkbox: return NSNumber(value: checked)
    case kAXValueAttribute where item == bar: return NSNumber(value: position)
    case kAXVerticalScrollBarAttribute where exposesBar: return bar
    default: return nil
    }
  }

  func branch(_ item: AXUIElement, menu: Bool) -> (String, [AXUIElement])? {
    readBranch(item, menu: menu)
  }

  func canSetValue(_ item: AXUIElement) -> Bool { false }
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
    } else if target == second && duplicate {
      actions.append("second")
      expanded.toggle()
    } else if target == second && swapped {
      actions.append("replacement")
      focused = field
    } else if target == menu {
      actions.append("menu")
      focused = field
    } else {
      return false
    }
    return true
  }

  func typeCharacter(_ character: Character) throws {
    preconditionFailure("Native fields must use direct Accessibility edits.")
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

  private static func goals() async throws {
    let goal = try Goal.parse("Open Sample and create a new card with Lunch then click Send")!
    precondition(goal.app?.value == "Sample" && goal.kind == .create && goal.target == "card")
    precondition(goal.body == "Lunch then click Send")
    let compound = try await ComputerTask.parse(
      "Switch to Sample then help me prepare a card and type Welcome")
    precondition(compound.steps.map(\.intent) == [.activate, .goal])
    let delayed = SampleApp()
    delayed.selected = ""
    delayed.hiddenReads = 1
    let search = try Goal.parse("Search for summer holidays")!
    let page = try FocusedWindow(access: delayed)
    try await page.pursue(search, advance: {}, review: { delayed.reviews.append($0) })
    precondition(delayed.actions == ["focus", "edit"] && delayed.replacement == search.target)
    precondition(page.receipt?.fresh == true && page.receipt?.matches(search.target) == true)
    precondition(page.receipt?.matches("edited by user") == false)

    let dynamic = SampleApp()
    dynamic.selected = ""
    dynamic.showFieldAfterPress = true
    try await FocusedWindow(access: dynamic).pursueLive(
      "Prepare a search for red shoes", limit: 5,
      advance: { dynamic.actions.append("next") }, review: { dynamic.reviews.append($0) }
    ) { _, controls, history in
      if history.isEmpty {
        precondition(!controls.contains { $0.label == "Search" })
        return LiveStep(action: .press, id: 1, text: "", finalAction: true)
      }
      precondition(controls.first?.expanded == true && history == ["press Options"])
      let entry = controls.first { $0.label == "Search" }!
      precondition(entry.empty == true)
      return LiveStep(action: .enter, id: entry.id, text: "red shoes", finalAction: true)
    }
    precondition(dynamic.actions == ["press", "next", "focus", "edit"])
    precondition(dynamic.replacement == "red shoes" && dynamic.reviews.count == 2)

    // An identically named replacement needs a fresh decision AND fresh review.
    let stale = SampleApp()
    try await FocusedWindow(access: stale).pursueLive(
      "Bring up Options", limit: 4, advance: {},
      review: { message in
        stale.reviews.append(message)
        stale.swapped = true
      }
    ) { _, _, history in
      LiveStep(action: history.isEmpty ? .press : .done, id: 1, text: "", finalAction: false)
    }
    precondition(stale.actions == ["replacement"] && stale.reviews.count == 2)

    let toggle = SampleApp()
    try await expectFailure("already changed") {
      try await FocusedWindow(access: toggle).pursueLive(
        "Enable Spelling", limit: 4, advance: {},
        review: { toggle.reviews.append($0) }
      ) { _, controls, _ in
        let entry = controls.first { $0.label == "Spelling" }!
        return LiveStep(
          action: entry.checked == true ? .uncheck : .check,
          id: entry.id, text: "", finalAction: false)
      }
    }
    precondition(toggle.actions == ["toggle"] && toggle.checked && toggle.reviews.count == 1)

    for invalid in [
      LiveStep(action: .enter, id: 2, text: "invented", finalAction: true),
      LiveStep(action: .press, id: 2, text: "", finalAction: false),
      LiveStep(action: .press, id: -1, text: "", finalAction: false),
      LiveStep(action: .done, id: 0, text: "", finalAction: true),
    ] {
      let unsafe = SampleApp()
      unsafe.selected = ""
      try await expectFailure("No clear next step") {
        try await FocusedWindow(access: unsafe).pursueLive(
          "Enter lunch", limit: 4,
          advance: {}, review: { unsafe.reviews.append($0) }
        ) { _, _, _ in invalid }
      }
      precondition(unsafe.reviews.isEmpty && unsafe.actions.isEmpty)
    }
    for payload in ["line\nbreak", "tab\t", "\u{F700}", String(repeating: "a", count: 1801)] {
      try await expectFailure("printable") { try WebTyping.validate(payload) }
    }
  }

  private static func references() async throws {
    let app = SampleApp()
    let surface = try FocusedWindow(access: app)
    let (control, bounds) = try surface.pointTarget("Spelling", pointer: nil)
    let item = ControlReference(
      window: app.window, control: control, bounds: bounds,
      query: "Spelling", expires: ProcessInfo.processInfo.systemUptime + 60)
    precondition(ControlReference.action("Turn it on") == .check)
    precondition(ControlReference.action("Type it") == nil)
    try await item.follow(.check, in: surface) { app.reviews.append($0) }
    precondition(app.checked && app.reviews == ["Check “Spelling” in Sample?"])
    let (button, frame) = try surface.pointTarget("Options", pointer: nil)
    let reference = ControlReference(
      window: app.window, control: button, bounds: frame,
      query: "Options", expires: ProcessInfo.processInfo.systemUptime + 60)
    try await expectFailure("control changed") {
      try await reference.follow(.click, in: surface) { _ in app.swapped = true }
    }
    try await expectFailure("control changed") {
      let expired = ControlReference(
        window: app.window, control: control, bounds: bounds,
        query: "Spelling", expires: 0)
      try await expired.follow(.uncheck, in: surface) { _ in preconditionFailure() }
    }
    precondition(app.actions == ["toggle"])
  }

  private static func workflows() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = WorkflowStore(directory: dir)
    let app = SampleApp()
    let surface = try FocusedWindow(access: app)
    let review: Review = { app.reviews.append($0) }
    let save = try Workflow.Command.parse(
      "Save workflow Setup as check Spelling then focus Search")!
    let run = try Workflow.Command.parse("Run workflow setup.")!
    let forget = try Workflow.Command.parse("Forget workflow setup")!
    for source in [
      "type secrets", "click it", "open Notes", "look on screen for Save", "help me make a card",
    ] {
      try await expectFailure("Save only") {
        _ = try Workflow.Command.parse("Save workflow test as " + source)
      }
    }
    try await expectFailure("window changed") {
      _ = try await store.handle(
        save, bundle: "app", appName: "Test", review: { _ in app.moved = true },
        verify: surface.checkFocus)
    }
    app.moved = false
    precondition(!FileManager.default.fileExists(atPath: dir.path))
    _ = try await store.handle(
      save, bundle: "app", appName: "Test", review: review, verify: surface.checkFocus)
    try await expectFailure("No workflow") {
      _ = try await store.handle(
        run, bundle: "other", appName: "Test", review: review, verify: surface.checkFocus)
    }
    let plan = try await store.handle(
      run, bundle: "app", appName: "Test", review: review, verify: surface.checkFocus)!
    precondition(app.actions.isEmpty && app.reviews.count == 2)
    try await plan.execute(advance: {}, review: review) { step, ask in
      try await surface.perform(step, review: ask)
    }
    precondition(app.actions == ["toggle", "focus"] && app.reviews.count == 3)
    _ = try await store.handle(
      forget, bundle: "app", appName: "Test", review: review, verify: surface.checkFocus)
    try await expectFailure("No workflow") {
      _ = try await store.handle(
        run, bundle: "app", appName: "Test", review: review, verify: surface.checkFocus)
    }
  }

  private static func previewCache() throws {
    let app = SampleApp()
    let surface = try FocusedWindow(access: app)
    let cache = PreviewControls()
    defer { cache.stop() }
    let (first, _) = try surface.snapshot("Options", menu: false, previewCache: cache)
    app.checked = true
    let (_, second) = try surface.snapshot("Spelling", menu: false, previewCache: cache)
    precondition(app.windowReads == 1 && first.first?.node == app.button)
    precondition(second.first { $0.label == "Spelling" }?.checked == true)
    // A missed notification still cannot make a stale observation executable.
    app.swapped = true
    let (final, _) = try surface.snapshot("Options", menu: false)
    precondition(final.first?.node == app.second && app.windowReads == 2)
    cache.invalidate()
    let (updated, _) = try surface.snapshot("Options", menu: false, previewCache: cache)
    precondition(updated.first?.node == app.second && app.windowReads == 3)
    app.moved = true
    do {
      _ = try surface.snapshot("Options", menu: false, previewCache: cache)
      preconditionFailure("Reused a tree from another window")
    } catch let error as TaskFailure { precondition(error.message.contains("window changed")) }
  }

  private static func previews() async throws {
    try previewCache()
    let goal = "Help me open the Options pane"
    for change in ["none", "wording", "replacement", "state", "cancel"] {
      let app = SampleApp()
      let surface = try FocusedWindow(access: app)
      let preview = PlanningPreview()
      var started = false
      preview.schedule(goal, delay: .zero, surface: { surface }) { _, _, _ in
        started = true
        return LiveStep(action: .press, id: 1, text: "", finalAction: false)
      }
      try await observe("Preview did not start.") { started ? () : nil }
      precondition(app.actions.isEmpty && app.reviews.isEmpty)
      if change == "replacement" { app.swapped = true }
      if change == "state" { app.checked = true }
      if change == "cancel" { preview.clear() }
      let final = change == "wording" ? goal + " instead" : goal
      preview.finish(final)
      let (items, visible) = try surface.snapshot(final, menu: false)
      let prediction = await preview.consume(
        final, surface: surface, items: items, visible: visible)
      precondition((prediction?.action == .press) == (change == "none"))
      let twice = await preview.consume(final, surface: surface, items: items, visible: visible)
      precondition(twice == nil && app.actions.isEmpty && app.reviews.isEmpty)
    }
  }

  private static func recovery() async throws {
    let app = SampleApp()
    app.hiddenReads = 1
    app.selected = ""
    app.position = 0.1
    app.showFieldAfterPress = true
    let surface = try FocusedWindow(access: app)
    let items =
      (0..<50).map {
        FocusedWindow.Control(node: app.button, role: kAXButtonRole, label: "Option \($0)")
      } + [FocusedWindow.Control(node: app.checkbox, role: kAXCheckBoxRole, label: "Spelling")]
    let relevant = FocusedWindow.shortlist(items, goal: "Enable spelling", focus: nil)
    precondition(relevant.count == 32 && relevant.first?.node == app.checkbox)

    var observations = 0
    try await surface.pursueLive(
      "Find red shoes", limit: ComputerTask.maxSteps,
      advance: {}, review: { app.reviews.append($0) }
    ) { _, items, history in
      observations += 1
      if items.isEmpty {
        return LiveStep(action: .stop, id: 0, text: "", finalAction: false)
      }
      let action: LiveAction
      let label: String
      switch history.count {
      case 0...2:
        action = .scrollDown
        label = ""
      case 3:
        action = .press
        label = "Options"
      case 4:
        action = .check
        label = "Spelling"
      case 5:
        action = .focus
        label = "Search"
      default:
        action = .enter
        label = "Search"
      }
      return LiveStep(
        action: action, id: items.first { $0.label == label }?.id ?? 0,
        text: action == .enter ? "red shoes" : "", finalAction: action == .enter)
    }
    precondition(observations == 8 && app.replacement == "red shoes")
    precondition(app.actions == ["scroll", "scroll", "scroll", "press", "toggle", "focus", "edit"])

    let stalled = SampleApp()
    try await expectFailure("Scrolling stopped") {
      try await FocusedWindow(access: stalled).pursueLive(
        "Find a control", limit: 8,
        advance: {}, review: { stalled.reviews.append($0) }
      ) { _, _, history in
        LiveStep(
          action: history.isEmpty ? .scrollDown : .scrollUp, id: 0, text: "", finalAction: false)
      }
    }
    precondition(stalled.actions == ["scroll"] && stalled.reviews.count == 1)
  }

  private static func understanding() async throws {
    for phrase in [
      "Check Spelling", "Turn on Spelling", "Help me turn on the spelling option",
      "Turn on spell check", "Enable the spelling option",
      "Can you make sure spelling is enabled?", "Spelling on karo",
    ] {
      let app = SampleApp()
      try await app.run(phrase)
      precondition(app.checked && app.actions == ["toggle"])
      precondition(app.reviews == ["Check “Spelling” in Sample?"])
      try await app.run(phrase)
      precondition(app.actions == ["toggle"] && app.reviews.count == 1)
      try await app.run("Ensure that Spelling is disabled")
      precondition(!app.checked && app.reviews.last == "Uncheck “Spelling” in Sample?")
    }
    let city = try Goal.parse("Find hotels in Paris") { $0 == "Maps" }
    precondition(city?.target == "hotels in Paris" && city?.app == nil)
    let named = try Goal.parse("Find hotels in Paris in Maps") { $0 == "Maps" }
    precondition(named?.target == "hotels in Paris" && named?.app?.value == "Maps")
    precondition(named?.app?.inferred == true)
    let proof = "Find errors in this paragraph"
    let proofGoal = try Goal.parse(proof)
    precondition(proofGoal == nil && Request.direct(proof)?.intent == .rewrite)
    let guide = "Show me how to turn on Spelling"
    let guideGoal = try Goal.parse(guide)
    precondition(guideGoal == nil && Request.direct(guide)?.intent == .locate)
    precondition(Request.direct(guide)?.value == "Spelling")
    let tutorial = try await ComputerTask.parse(guide + " then click Options")
    precondition(tutorial.steps.map(\.intent) == [.locate])
    let chart = try await ComputerTask.parse("Make this a bar chart and move the legend below")
    precondition(chart.steps.count == 1 && chart.steps.first?.intent == .goal)
    precondition(Request.direct("Make this shorter")?.intent == .rewrite)
    precondition(Request.direct("Type Spelling on karo.")?.value == "Spelling on karo.")
    precondition(Request.direct("Don't check Spelling") == nil)

    let pair = SampleApp()
    pair.duplicate = true
    pair.separated = true
    try await pair.run("Click the second Options button")
    precondition(pair.actions == ["second"] && pair.reviews.count == 1)
    precondition(pair.reviews[0].contains("second Options button"))
    try await pair.run("Click Options on the left")
    precondition(pair.actions == ["second", "press"])
    try await expectFailure("control changed") {
      try await pair.run("Click the rightmost Options button") { pair.reversed = true }
    }
    precondition(pair.actions == ["second", "press"])
    pair.separated = false
    try await expectFailure("Several") { try await pair.run("Click the second Options button") }
    precondition(pair.reviews.count == 3 && pair.actions.count == 2)
  }

  static func run() async throws {
    try await understanding()
    try await goals()
    try await recovery()
    try await previews()
    try await workflows()
    try await references()
    let plan = try await ComputerTask.parse(
      "Open Maps and Routes, then focus Search and type bread and cheese then click Go")
    precondition(plan.steps.map(\.intent) == [.open, .focus, .insert])
    precondition(plan.steps.first?.value == "Maps and Routes")
    precondition(plan.steps.last?.value == "bread and cheese then click Go")
    let longest = Array(repeating: "scroll down", count: ComputerTask.maxSteps).joined(
      separator: " then ")
    let full = try await ComputerTask.parse(longest)
    precondition(full.steps.count == 12)
    try await expectFailure("12 steps") {
      _ = try await ComputerTask.parse(longest + " then scroll down")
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
