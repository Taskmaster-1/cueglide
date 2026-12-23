import AppKit
import ApplicationServices

// The controls of the front window, as numbered lines next to the picture. With
// them the model can fill in a whole form in one reply, and each step is checked
// in the app itself instead of on another picture.
struct Outline {
  enum Kind: String {
    case field, checkbox, option, tab, choice, button, link
    case item = "menu item"

    init?(role: String, subrole: String) {
      switch role {
      case kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole: self = .field
      case kAXCheckBoxRole: self = .checkbox
      case kAXRadioButtonRole: self = subrole == "AXTabButton" ? .tab : .option
      case kAXPopUpButtonRole: self = .choice
      case kAXButtonRole, kAXMenuButtonRole, kAXDisclosureTriangleRole: self = .button
      case "AXLink": self = .link
      case kAXMenuItemRole: self = .item
      default: return nil
      }
    }

    // Worth listing even when they are scrolled out of view.
    var isInput: Bool { [.field, .checkbox, .option, .choice].contains(self) }
  }

  struct Control: Equatable {
    let element: AXUIElement
    let role: String
    let kind: Kind
    let label: String
    var isSecret = false
    var isEnabled = true
    // In a web page, where text has to arrive as key presses.
    var onWeb = false
    var frame = CGRect.null
    var isVisible = true
    // What it holds or how it is set, as far as the model may know.
    var state = ""
    // The question that an option answers.
    var group = ""
  }

  let app: String
  let window: AXUIElement
  private(set) var controls: [Int: Control] = [:]
  private(set) var text = ""

  static let most = 150

  // Labels come from the page. They can't pose as anything but a label.
  static func clean(_ text: String, _ limit: Int = 60) -> String {
    let line = String(
      String.UnicodeScalarView(
        text.unicodeScalars.filter {
          $0.properties.generalCategory != .format
            && (!CharacterSet.controlCharacters.contains($0) || $0.properties.isWhitespace)
        })
    ).split(whereSeparator: \.isWhitespace).joined(separator: " ")
      .replacingOccurrences(of: "<", with: "‹").replacingOccurrences(of: ">", with: "›")
      .replacingOccurrences(of: "“", with: "\"").replacingOccurrences(of: "”", with: "\"")
    return line.count > limit ? line.prefix(limit - 1) + "…" : line
  }

  // `pixel` turns a place on the display into one in the picture.
  init(
    app: String, title: String = "", window: AXUIElement, found: [Control], complete: Bool = true,
    pixel: (CGPoint) -> CGPoint?
  ) {
    self.app = app
    self.window = window
    let shown = found.filter(\.isVisible)
    let away = found.filter { !$0.isVisible }
    // What is in view comes first, then the rest of the form.
    let ranked = shown + away.filter(\.kind.isInput) + away.filter { !$0.kind.isInput }
    let listed = ranked.prefix(Self.most)
    var names: [String: Int] = [:]
    for control in listed { names["\(control.kind) \(control.label)", default: 0] += 1 }
    var lines: [String] = []
    var isAway = false
    for (index, control) in listed.enumerated() {
      if !control.isVisible, !isAway {
        isAway = true
        lines.append("Out of view, but you can use these too:")
      }
      var line = "\(index + 1) \(control.kind.rawValue)"
      if !control.label.isEmpty { line += " “\(control.label)”" }
      if !control.group.isEmpty { line += " for “\(control.group)”" }
      // The place tells apart controls that share a name.
      if control.label.isEmpty || names["\(control.kind) \(control.label)", default: 0] > 1,
        control.isVisible,
        let at = pixel(CGPoint(x: control.frame.midX, y: control.frame.midY))
      {
        line += " at \(Int(at.x)),\(Int(at.y))"
      }
      if !control.state.isEmpty { line += " " + control.state }
      if control.isSecret { line += " only the user can fill in" }
      if !control.isEnabled { line += " disabled" }
      lines.append(line)
      controls[index + 1] = control
    }
    if listed.count < found.count || !complete { lines.append("There are more controls.") }
    guard !lines.isEmpty else { return }
    text =
      "<controls app=\"\(Self.clean(app))\" window=\"\(Self.clean(title))\">\n"
      + lines.joined(separator: "\n") + "\n</controls>"
  }
}

// Reads what Accessibility says about one window, within a short time.
@MainActor
struct OutlineReader {
  let access: any DesktopAccess
  // The part of the desktop that is in the picture.
  let bounds: CGRect
  var budget: TimeInterval = 0.25

  private static let about = [
    kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute,
    kAXEnabledAttribute, kAXPositionAttribute, kAXSizeAttribute, kAXTitleUIElementAttribute,
    kAXPlaceholderValueAttribute, kAXHelpAttribute, "AXProtectedContent",
  ]

  // Everything but the contents, which are read only once a field is known to be public.
  func control(_ item: AXUIElement, onWeb: Bool = false) -> Outline.Control? {
    guard let about = access.attributes(item, Self.about),
      let role = about[kAXRoleAttribute] as? String
    else { return nil }
    let subrole = about[kAXSubroleAttribute] as? String ?? ""
    guard let kind = Outline.Kind(role: role, subrole: subrole) else { return nil }
    func text(_ key: String) -> String? {
      (about[key] as? String).map { Outline.clean($0) }.flatMap { $0.isEmpty ? nil : $0 }
    }
    var label = text(kAXTitleAttribute) ?? text(kAXDescriptionAttribute)
    if label == nil, let title = about[kAXTitleUIElementAttribute],
      CFGetTypeID(title) == AXUIElementGetTypeID()
    {
      let title = title as! AXUIElement
      label = [kAXValueAttribute, kAXTitleAttribute].lazy
        .compactMap { self.access.attribute(title, $0) as? String }
        .map { Outline.clean($0) }.first { !$0.isEmpty }
    }
    label = label ?? text(kAXPlaceholderValueAttribute) ?? text(kAXHelpAttribute)
    var control = Outline.Control(element: item, role: role, kind: kind, label: label ?? "")
    control.isSecret =
      subrole == kAXSecureTextFieldSubrole || about["AXProtectedContent"] as? Bool == true
    control.isEnabled = about[kAXEnabledAttribute] as? Bool != false
    control.onWeb = onWeb
    var origin = CGPoint.zero
    var size = CGSize.zero
    if access.read(about[kAXPositionAttribute], .cgPoint, into: &origin),
      access.read(about[kAXSizeAttribute], .cgSize, into: &size)
    {
      control.frame = CGRect(origin: origin, size: size)
    }
    return control
  }

  // What a field holds. Long texts are not read, and private ones never are.
  func contents(_ control: Outline.Control, limit: Int = 400) -> String? {
    guard control.kind == .field, !control.isSecret else { return nil }
    if let count = access.attribute(control.element, kAXNumberOfCharactersAttribute) as? Int {
      if count == 0 { return "" }
      guard count <= limit else { return nil }
    } else if control.role == kAXTextAreaRole {
      return nil
    }
    return access.attribute(control.element, kAXValueAttribute) as? String ?? ""
  }

  func isOn(_ control: Outline.Control) -> Bool? {
    guard let value = access.attribute(control.element, kAXValueAttribute) as? NSNumber,
      [0, 1].contains(value.intValue)
    else { return nil }
    return value.boolValue
  }

  // The picture shows what is in view. Of the rest, only say whether it is filled in.
  private func state(_ control: Outline.Control) -> String {
    switch control.kind {
    case .field:
      guard !control.isSecret else { return "" }
      guard let contents = contents(control) else { return "holds a long text" }
      let holds = Outline.clean(contents)
      return holds.isEmpty ? "empty" : control.isVisible ? "holds “\(holds)”" : "filled in"
    case .checkbox, .option, .tab: return isOn(control).map { $0 ? "on" : "off" } ?? ""
    case .choice:
      let value = access.attribute(control.element, kAXValueAttribute) as? String ?? ""
      let set = Outline.clean(value)
      return set.isEmpty || set == control.label ? "" : "set to “\(set)”"
    case .button, .link, .item: return ""
    }
  }

  // “Yes” and “No” mean little without the question above them.
  private func group(of control: Outline.Control) -> String {
    var item = access.element(control.element, kAXParentAttribute)
    for _ in 0..<4 {
      guard let parent = item,
        let about = access.attributes(
          parent, [kAXRoleAttribute, kAXTitleAttribute, kAXDescriptionAttribute]),
        let role = about[kAXRoleAttribute] as? String,
        [kAXRadioGroupRole, kAXGroupRole].contains(role)
      else { return "" }
      for key in [kAXTitleAttribute, kAXDescriptionAttribute] {
        let name = Outline.clean(about[key] as? String ?? "")
        if !name.isEmpty { return name }
      }
      item = access.element(parent, kAXParentAttribute)
    }
    return ""
  }

  // A sheet blocks the window under it.
  static func front(_ access: any DesktopAccess) -> AXUIElement? {
    guard
      var window = access.element(access.root, kAXFocusedWindowAttribute)
        ?? access.element(access.root, kAXMainWindowAttribute)
    else { return nil }
    for _ in 0..<4 {
      let children = access.attribute(window, kAXChildrenAttribute) as? [AXUIElement] ?? []
      guard
        let sheet = children.first(where: {
          access.attribute($0, kAXRoleAttribute) as? String == kAXSheetRole
        })
      else { break }
      window = sheet
    }
    return window
  }

  // In the order the app gives, which is the order for reading.
  func read(_ window: AXUIElement) -> (found: [Outline.Control], complete: Bool) {
    let deadline = ProcessInfo.processInfo.systemUptime + budget
    var isLate: Bool { ProcessInfo.processInfo.systemUptime > deadline }
    var found: [Outline.Control] = []
    var seen: Set<AXUIElement> = []
    var isComplete = true
    var room = 400

    func add(_ item: AXUIElement, in clip: CGRect, onWeb: Bool) {
      guard seen.insert(item).inserted, var control = control(item, onWeb: onWeb) else { return }
      let isUnnamed = control.label.isEmpty
      guard !isUnnamed || control.kind == .field else { return }
      control.isVisible =
        !control.frame.isNull
        && clip.contains(CGPoint(x: control.frame.midX, y: control.frame.midY))
      if !control.isVisible, isUnnamed { return }
      control.state = state(control)
      if control.kind == .option { control.group = group(of: control) }
      found.append(control)
    }

    var stack: [(item: AXUIElement, clip: CGRect, onWeb: Bool)] = [
      (window, access.frame(window)?.intersection(bounds) ?? bounds, false)
    ]
    while let (item, clip, onWeb) = stack.popLast() {
      guard !isLate, room > 0 else { return (found, false) }
      guard let (role, children) = access.branch(item, menu: false) else { continue }
      var clip = clip
      if Outline.Kind(role: role, subrole: "") != nil {
        add(item, in: clip, onWeb: onWeb)
        room -= 1
        // An open pop-up has its menu inside.
        guard [kAXPopUpButtonRole, kAXMenuButtonRole].contains(role) else { continue }
      }
      if role == kAXScrollAreaRole, let frame = access.frame(item) {
        clip = clip.intersection(frame)
      }
      // Browsers can list the controls of a page in one go. What is in view comes
      // first, and then the fields, so a long page can’t crowd them out.
      if role == "AXWebArea" {
        var isEmpty = true
        for (kind, inView) in [
          (PageQuery.Kind.controls, true), (.fields, false), (.controls, false),
        ] {
          let query = PageQuery(kind: kind, isVisible: inView)
          let hits = access.search(item, for: query) ?? []
          isEmpty = isEmpty && hits.isEmpty
          isComplete = isComplete && hits.count < query.limit
          for hit in hits {
            guard !isLate else { return (found, false) }
            add(hit, in: inView ? clip : .null, onWeb: true)
          }
        }
        if !isEmpty { continue }
      }
      stack += children.reversed().map { ($0, clip, onWeb || role == "AXWebArea") }
    }
    return (found, isComplete)
  }
}

extension OutlineReader {
  static let longest = 24_000

  // What a person would read in this window from top to bottom, including the
  // parts of a page that are out of view.
  func text(_ window: AXUIElement) -> String {
    let deadline = ProcessInfo.processInfo.systemUptime + 1.2
    var parts: [String] = []
    var length = 0
    func add(_ text: String?) {
      let lines = (text ?? "").replacingOccurrences(of: "\u{FFFC}", with: " ")
        .replacingOccurrences(of: "<", with: "‹").replacingOccurrences(of: ">", with: "›")
        .split(whereSeparator: \.isNewline)
        .map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
        .filter { !$0.isEmpty }
      let text = lines.joined(separator: "\n")
      // A label is often repeated by the control next to it.
      guard !text.isEmpty, parts.last != text else { return }
      parts.append(text)
      length += text.count
    }
    var stack = [window]
    while let item = stack.popLast(), length < Self.longest,
      ProcessInfo.processInfo.systemUptime < deadline
    {
      guard let (role, children) = access.branch(item, menu: false) else { continue }
      switch role {
      case "AXWebArea":
        if let page = access.text(of: item), !page.isEmpty {
          add(page)
          continue
        }
      case kAXStaticTextRole, "AXHeading":
        let value = access.attribute(item, kAXValueAttribute) as? String
        if let text = value ?? access.attribute(item, kAXTitleAttribute) as? String, !text.isEmpty {
          add(text)
          continue
        }
      case kAXTextFieldRole, kAXTextAreaRole:
        guard let control = control(item), !control.isSecret else { continue }
        let count = access.attribute(item, kAXNumberOfCharactersAttribute) as? Int ?? 0
        add(
          count > Self.longest
            ? access.substring(item, CFRange(location: 0, length: Self.longest))
            : access.attribute(item, kAXValueAttribute) as? String)
        continue
      default: break
      }
      stack += children.reversed()
    }
    let text = parts.joined(separator: "\n")
    return text.count > Self.longest ? text.prefix(Self.longest) + "\n(The rest is cut off.)" : text
  }
}

// One line of a plan for the listed controls.
enum ControlStep: Equatable {
  case fill(Int, String)
  // Types at the cursor and keeps what the field already holds.
  case add(Int, String)
  case press(Int)
  case set(Int, Bool)
  case choose(Int, String)
  case key([String])
  case menu([String])
  // Asks the user about the step after it.
  case confirm(String)
  // The answer to give when every step before it is known to have worked.
  case say(String)

  static let help = """
    fill 3 Ana Gomez - replace what field 3 holds. Write \\n for a line break.
    add 5 See you at noon. - type in field 5 at the cursor and keep what it holds.
    check 7 or uncheck 7 - set a checkbox, or check an option.
    choose 9 India - pick from choice 9.
    press 12 - click button, link, tab or menu item 12.
    key ENTER or key CMD+S - press keys.
    menu File > Export as PDF - pick from the app’s menu bar.
    confirm Send “On my way” to Sam - ask the user, right before the step that does it.
    say All 12 entries are in. - end with this answer if every line before it worked.
    """

  static let most = 80

  static func parse(_ text: String) throws -> [ControlStep] {
    let lines = text.split(whereSeparator: \.isNewline)
      .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    guard (1...most).contains(lines.count) else {
      throw TaskFailure("Write 1 to \(most) lines, one step on each.")
    }
    return try lines.enumerated().map { index, line in
      guard let step = step(line) else {
        throw TaskFailure("“\(Outline.clean(line))” isn’t a step. The steps are:\n\(help)")
      }
      if case .say = step, index < lines.count - 1 {
        throw TaskFailure("Nothing can follow a line that starts with say.")
      }
      return step
    }
  }

  private static func step(_ line: String) -> ControlStep? {
    let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
    guard parts.count == 2 else { return nil }
    let rest = parts[1].trimmingCharacters(in: .whitespaces)
    func target() -> (Int, String)? {
      let digits = rest.prefix { $0.isASCII && $0.isNumber }
      guard let id = Int(digits) else { return nil }
      let text = rest.dropFirst(digits.count)
      guard text.isEmpty || text.first == " " else { return nil }
      return (id, String(text.dropFirst()))
    }
    func literal(_ text: String) -> String { text.replacingOccurrences(of: "\\n", with: "\n") }
    switch parts[0].lowercased() {
    case "fill", "add":
      guard let (id, text) = target(), text.count <= 6000 else { return nil }
      let isFill = parts[0].lowercased() == "fill"
      guard isFill || !text.isEmpty else { return nil }
      return isFill ? .fill(id, literal(text)) : .add(id, literal(text))
    case "press", "check", "uncheck":
      guard let (id, text) = target(), text.isEmpty else { return nil }
      return parts[0].lowercased() == "press"
        ? .press(id) : .set(id, parts[0].lowercased() == "check")
    case "choose":
      guard let (id, text) = target(), !text.isEmpty, text.count <= 200 else { return nil }
      return .choose(id, text)
    case "key":
      let keys = rest.split(separator: "+").map(String.init)
      return (1...5).contains(keys.count) && keys.allSatisfy { $0.count <= 16 } ? .key(keys) : nil
    case "menu":
      let path = rest.components(separatedBy: ">").map {
        $0.trimmingCharacters(in: .whitespaces)
      }
      return (2...5).contains(path.count) && path.allSatisfy { !$0.isEmpty } ? .menu(path) : nil
    case "confirm": return rest.isEmpty ? nil : .confirm(String(rest.prefix(600)))
    case "say": return .say(literal(rest))
    default: return nil
    }
  }

  var id: Int? {
    switch self {
    case .fill(let id, _), .add(let id, _), .press(let id), .set(let id, _), .choose(let id, _):
      return id
    case .key, .menu, .confirm, .say: return nil
    }
  }

  var text: String? {
    switch self {
    case .fill(_, let text), .add(_, let text): return text
    default: return nil
    }
  }

  // Filling in and picking change a value. These can change the whole window.
  var changesView: Bool {
    switch self {
    case .press, .key, .menu: return true
    default: return false
    }
  }
}
