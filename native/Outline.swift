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
    // Where a link goes.
    var address = ""
  }

  // The web page in a window. Its address is only compared, never passed on.
  struct Page: Equatable {
    let element: AXUIElement
    var address = ""
    var isLoaded = true

    // Chromium draws parts of its own window with pages too, such as the
    // suggestions under the address bar or a side panel.
    var isInternal: Bool {
      let url = URL(string: address)
      return url?.host()?.hasSuffix(".top-chrome") == true
        || ["devtools", "chrome-extension"].contains(url?.scheme)
    }

    func isSame(as other: Page?) -> Bool {
      element == other?.element && address == other?.address
    }

    // To another page, not to a place on this one.
    func isLeft(by link: Control) -> Bool {
      func place(_ address: String) -> Substring { address.prefix { $0 != "#" } }
      return link.kind == .link && link.address.hasPrefix("http")
        && place(link.address) != place(address)
    }
  }

  let app: String
  let window: AXUIElement
  let page: Page?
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
    app: String, title: String = "", window: AXUIElement, page: Page? = nil, found: [Control],
    complete: Bool = true, pixel: (CGPoint) -> CGPoint?
  ) {
    self.app = app
    self.window = window
    self.page = page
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
    if page?.isLoaded == false { lines.append("The page is still loading.") }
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
    kAXPlaceholderValueAttribute, kAXHelpAttribute, "AXProtectedContent", "AXURL",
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
    if kind == .link { control.address = (about["AXURL"] as? URL)?.absoluteString ?? "" }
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

  // What a page says about itself. Firefox doesn’t say whether it has loaded.
  private func page(_ item: AXUIElement) -> Outline.Page {
    let about = access.attributes(item, ["AXURL", "AXLoaded"]) ?? [:]
    return Outline.Page(
      element: item, address: (about["AXURL"] as? URL)?.absoluteString ?? "",
      isLoaded: about["AXLoaded"] as? Bool != false)
  }

  // Nothing while one page makes way for the next.
  func page(in window: AXUIElement) -> Outline.Page? {
    var queue = [window]
    var next = 0
    var other: Outline.Page?
    while next < min(queue.count, 400) {
      let item = queue[next]
      next += 1
      guard let (role, children) = access.branch(item, menu: false) else { continue }
      if role == "AXWebArea", !children.isEmpty {
        let page = page(item)
        guard page.isInternal else { return page }
        other = other ?? page
        continue
      }
      queue += children
    }
    return other
  }

  // In the order the app gives, which is the order for reading. With a name,
  // only what could go by that name, and without what it holds.
  func read(_ window: AXUIElement, named name: String? = nil) -> (
    found: [Outline.Control], complete: Bool, page: Outline.Page?
  ) {
    let deadline = ProcessInfo.processInfo.systemUptime + budget
    var isLate: Bool { ProcessInfo.processInfo.systemUptime > deadline }
    var found: [Outline.Control] = []
    var seen: Set<AXUIElement> = []
    var isComplete = true
    var page: Outline.Page?
    var room = 400
    let word = name.flatMap { Risk.words($0).max { $0.count < $1.count } } ?? ""

    func add(_ item: AXUIElement, in clip: CGRect, onWeb: Bool) {
      guard seen.insert(item).inserted, var control = control(item, onWeb: onWeb) else { return }
      let isUnnamed = control.label.isEmpty
      guard !isUnnamed || control.kind == .field else { return }
      control.isVisible =
        !control.frame.isNull
        && clip.contains(CGPoint(x: control.frame.midX, y: control.frame.midY))
      if !control.isVisible, isUnnamed { return }
      if name != nil {
        found.append(control)
        return
      }
      control.state = state(control)
      if control.kind == .option { control.group = group(of: control) }
      found.append(control)
    }

    var stack: [(item: AXUIElement, clip: CGRect, onWeb: Bool)] = [
      (window, access.frame(window)?.intersection(bounds) ?? bounds, false)
    ]
    while let (item, clip, onWeb) = stack.popLast() {
      guard !isLate, room > 0 else { return (found, false, page) }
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
        if page?.isInternal != false, !children.isEmpty {
          let new = self.page(item)
          if page == nil || !new.isInternal { page = new }
        }
        var isEmpty = true
        for (kind, inView) in [
          (PageQuery.Kind.controls, true), (.fields, false), (.controls, false),
        ] {
          let query = PageQuery(kind: kind, text: word, isVisible: inView)
          let hits = access.search(item, for: query) ?? []
          isEmpty = isEmpty && hits.isEmpty
          isComplete = isComplete && hits.count < query.limit
          for hit in hits {
            guard !isLate else { return (found, false, page) }
            add(hit, in: inView ? clip : .null, onWeb: true)
          }
        }
        if !isEmpty { continue }
      }
      stack += children.reversed().map { ($0, clip, onWeb || role == "AXWebArea") }
    }
    return (found, isComplete, page)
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
      let text = Self.plain(text ?? "")
      // A label is often repeated by the control next to it.
      guard !text.isEmpty, parts.last != text else { return }
      parts.append(text)
      length += text.count
    }
    // The address of a page is no part of its text.
    var skipsFields = page(in: window)?.address.hasPrefix("http") == true
    var stack = [window]
    while let item = stack.popLast(), length < Self.longest,
      ProcessInfo.processInfo.systemUptime < deadline
    {
      guard let (role, children) = access.branch(item, menu: false) else { continue }
      switch role {
      case "AXWebArea":
        let whole =
          access.isChromium
          ? pieces(on: item, until: deadline).map(joined) : access.text(of: item)
        if let whole, !whole.isEmpty {
          add(whole)
          longFields(on: item, besides: whole).forEach(add)
          continue
        }
        skipsFields = false
      case kAXStaticTextRole, "AXHeading":
        let value = access.attribute(item, kAXValueAttribute) as? String
        if let text = value ?? access.attribute(item, kAXTitleAttribute) as? String, !text.isEmpty {
          add(text)
          continue
        }
      case kAXTextFieldRole, kAXTextAreaRole:
        guard !skipsFields, let control = control(item), !control.isSecret else { continue }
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
    return Self.short(parts.joined(separator: "\n"))
  }

  // What the user has selected, in a field or on a page.
  func selection(_ window: AXUIElement, focused: AXUIElement?) -> String {
    if let focused, let control = control(focused) {
      guard !control.isSecret else { return "" }
      let text = access.attribute(focused, kAXSelectedTextAttribute) as? String ?? ""
      if !text.isEmpty { return Self.short(Self.plain(text)) }
    }
    guard let page = page(in: window), let selected = access.selection(on: page.element) else {
      return ""
    }
    var text = selected.text
    if access.isChromium, selected.ends.count == 2, selected.ends[0] != selected.ends[1],
      var pieces = pieces(
        on: page.element, between: selected.ends, until: ProcessInfo.processInfo.systemUptime + 1),
      let first = pieces.first?.text, let last = pieces.last
    {
      // Only parts of the first and the last one may be selected.
      pieces[0].text =
        first.indices.lazy.map { String(first[$0...]) }.first(where: text.hasPrefix) ?? ""
      if last.element == selected.ends[1] {
        pieces[pieces.count - 1].text =
          (0...last.text.count).reversed().lazy.map { String(last.text.prefix($0)) }
          .first(where: text.hasSuffix) ?? ""
      }
      text = joined(pieces)
    }
    return Self.short(Self.plain(text))
  }

  // MARK: Pages in Chromium

  // It gives the text of a page without anything between the parts, so 12 and
  // 34 in two cells would read 1234. Here each part comes with its place.
  private struct Piece {
    let element: AXUIElement
    var text: String
    let block: AXUIElement?
    var frame = CGRect.zero
    // What is out of view lies on the edge of the view, with no size.
    var isPlaced: Bool { frame.width > 1 }
    var isInView: Bool { frame.height > 1 }
  }

  // In the order for reading. Nothing if one of the two ends is not a piece.
  private func pieces(
    on page: AXUIElement, between ends: [AXUIElement] = [], until deadline: TimeInterval
  ) -> [Piece]? {
    guard var items = access.search(page, for: PageQuery(kind: .texts, limit: 20_000)) else {
      return nil
    }
    if let first = ends.first, let last = ends.last {
      guard let start = items.firstIndex(of: first), let end = items.lastIndex(of: last),
        start <= end
      else { return nil }
      items = Array(items[start...end])
    }
    var pieces: [Piece] = []
    var length = 0
    let keys = [kAXValueAttribute, kAXParentAttribute, kAXPositionAttribute, kAXSizeAttribute]
    for item in items {
      guard length < Self.longest, ProcessInfo.processInfo.systemUptime < deadline else { break }
      guard let about = access.attributes(item, keys) else { continue }
      // A line break is a piece without a text.
      let text = about[kAXValueAttribute] as? String ?? ""
      var piece = Piece(
        element: item, text: text.isEmpty ? "\n" : text,
        block: about[kAXParentAttribute].map { $0 as! AXUIElement })
      _ = access.read(about[kAXPositionAttribute], .cgPoint, into: &piece.frame.origin)
      _ = access.read(about[kAXSizeAttribute], .cgSize, into: &piece.frame.size)
      pieces.append(piece)
      length += text.count
    }
    return pieces
  }

  private func joined(_ pieces: [Piece]) -> String {
    var text = pieces.first?.text ?? ""
    for (last, next) in zip(pieces, pieces.dropFirst()) { text += gap(last, next) + next.text }
    return text
  }

  // What a person sees between two pieces: nothing within a sentence, a space
  // before the next column, or else a new line.
  private func gap(_ last: Piece, _ next: Piece) -> String {
    // Where a sentence goes on in another style, there is a space or a mark.
    let first = next.text.first
    let goesOn =
      last.text.last?.isWhitespace == true || first?.isWhitespace == true
      || first?.isPunctuation == true
    let isSameBlock = last.block == next.block
    if goesOn, isSameBlock { return "" }
    if last.isPlaced, next.isPlaced {
      let space = next.frame.minX - last.frame.maxX
      let isSameLine =
        last.isInView && next.isInView
        ? next.frame.minY < last.frame.maxY - 2
        : space <= 2 || [last, next].allSatisfy { role($0.block) == kAXCellRole }
      if isSameLine, space > 2 { return "\t" }
      if isSameLine, space >= -3 {
        // Cells without a margin, or a power of ten.
        let areNumbers = last.text.last?.isNumber == true && first?.isNumber == true
        return areNumbers && !isSameBlock ? " " : ""
      }
    }
    return goesOn && paragraph(last) == paragraph(next) ? "" : "\n"
  }

  private func role(_ item: AXUIElement?) -> String? {
    item.flatMap { access.attribute($0, kAXRoleAttribute) as? String }
  }

  // A link is a part of the paragraph around it.
  private func paragraph(_ piece: Piece) -> AXUIElement? {
    guard let block = piece.block, role(block) == "AXLink" else { return piece.block }
    return access.element(block, kAXParentAttribute)
  }

  // MARK: Fields on a page

  // The list of controls has the short ones, and some are a part of the text.
  private func longFields(on page: AXUIElement, besides text: String) -> [String] {
    (access.search(page, for: PageQuery(kind: .fields)) ?? []).compactMap { item in
      guard let control = control(item), control.kind == .field, !control.isSecret,
        let count = access.attribute(item, kAXNumberOfCharactersAttribute) as? Int, count > 400,
        let value = access.attribute(item, kAXValueAttribute) as? String,
        !Self.sticks(String(value.prefix(80)), in: text)
      else { return nil }
      return "The field “\(control.label)” holds:\n\(value.prefix(Self.longest))"
    }
  }

  // Without marks that could pass for the tags around it.
  private static func plain(_ text: String) -> String {
    text.replacingOccurrences(of: "\u{FFFC}", with: " ")
      .replacingOccurrences(of: "<", with: "‹").replacingOccurrences(of: ">", with: "›")
      .split(whereSeparator: \.isNewline)
      .map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
      .filter { !$0.isEmpty }.joined(separator: "\n")
  }

  private static func short(_ text: String) -> String {
    text.count > longest ? text.prefix(longest) + "\n(The rest is cut off.)" : text
  }
}

// One line of a plan.
enum ControlStep: Equatable {
  // A control by its number on the list, or by its name if it isn’t there yet.
  enum Target: Equatable, CustomDebugStringConvertible, ExpressibleByIntegerLiteral,
    ExpressibleByStringLiteral
  {
    case number(Int)
    case name(String)

    init(integerLiteral id: Int) { self = .number(id) }
    init(stringLiteral name: String) { self = .name(name) }

    var debugDescription: String {
      switch self {
      case .number(let id): "\(id)"
      case .name(let name): "“\(name)”"
      }
    }
  }

  case fill(Target, String)
  // Types at the cursor and keeps what the field already holds.
  case add(Target, String)
  case press(Target)
  case set(Target, Bool)
  case choose(Target, String)
  case key([String])
  case menu([String])
  // A web address, or the name of an app.
  case open(String)
  // Goes on once the window shows this text.
  case see(String)
  // Keeps a sharp picture of a part of the screen, for one of the next two.
  case save(CGRect, String)
  // Draws the lines of such a picture with the mouse.
  case draw(String, CGRect)
  // Picks it, or a file, where the app asks for one.
  case attach(String)
  // Closes the browser tabs that Cueglide opened.
  case closeTabs
  // Hands the text of the window to the model.
  case read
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
    press "Copy link" or fill "Subject" Lunch - use its name in quotes for a control that isn’t on \
    the list yet because an earlier line brings it up. Cueglide waits for it.
    key ENTER or key CMD+S - press keys.
    menu File > Export as PDF - pick from the app’s menu bar.
    open https://www.bbc.com/news, open Notes or open Wi-Fi settings - go to a page or an app. Use \
    names after it.
    see "Message sent" - wait until the window shows this text, which wasn’t there before.
    save 412,180 760,610 as Photo - keep a sharp picture of what lies between these two corners in \
    the newest picture, without Cueglide in it, to draw or attach later. If the user wants a \
    screenshot, name it like ~/Desktop/Photo.png. Never take one with keys or by dragging.
    draw Photo in 300,200 900,800 - draw the real lines of that picture with the mouse, as large as \
    fits between these corners. Select a pen or pencil first. Use it for every photo or picture the \
    user wants drawn or sketched by hand, and don’t make up lines for one yourself.
    attach Photo - once a file chooser is open, pick that picture, or a file such as \
    ~/Documents/CV.pdf.
    close tabs - close the browser tabs you opened for the user, and no others.
    confirm Send “On my way” to Sam - ask the user, right before the step that does it.
    say All 12 entries are in. - end with this answer if every line before it worked. After a \
    press, key or menu line it needs a see line, or you get a picture first.
    read - end with all the text of the window, for you.
    """

  static let most = 80

  static func lines(_ text: String) -> [String] {
    text.split(whereSeparator: \.isNewline)
      .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
  }

  static func parse(_ text: String) throws -> [ControlStep] {
    let lines = lines(text)
    guard (1...most).contains(lines.count) else {
      throw TaskFailure("Write 1 to \(most) lines, one step on each.")
    }
    return try lines.enumerated().map { index, line in
      guard let step = step(line) else {
        throw TaskFailure("“\(Outline.clean(line))” isn’t a step. The steps are:\n\(help)")
      }
      if index < lines.count - 1 {
        if case .say = step { throw TaskFailure("Nothing can follow a line that starts with say.") }
        if step == .read { throw TaskFailure("Nothing can follow a read line.") }
      }
      return step
    }
  }

  // A name in quotes and what follows it. The name can hold quotes itself.
  private static func quoted(_ text: String) -> (name: String, rest: String)? {
    guard let first = text.first, "\"“".contains(first) else { return nil }
    let body = text.dropFirst()
    func end(_ marks: String) -> String.Index? {
      body.indices.first { at in
        let next = body.index(after: at)
        return marks.contains(body[at]) && (next == body.endIndex || body[next] == " ")
      }
    }
    guard let end = (first == "“" ? end("”") : nil) ?? end("\"”") else { return nil }
    let name = body[..<end].trimmingCharacters(in: .whitespaces)
    guard (1...200).contains(name.count) else { return nil }
    return (name, String(body[body.index(after: end)...].dropFirst()))
  }

  static func step(_ line: String) -> ControlStep? {
    let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
    let verb = parts[0].lowercased()
    guard parts.count == 2 else { return verb == "read" ? .read : nil }
    let rest = parts[1].trimmingCharacters(in: .whitespaces)
    func target() -> (Target, String)? {
      if let (name, text) = quoted(rest) { return (.name(name), text) }
      let digits = rest.prefix { $0.isASCII && $0.isNumber }
      guard let id = Int(digits) else { return nil }
      let text = rest.dropFirst(digits.count)
      guard text.isEmpty || text.first == " " else { return nil }
      return (.number(id), String(text.dropFirst()))
    }
    func literal(_ text: String) -> String { text.replacingOccurrences(of: "\\n", with: "\n") }
    func area(_ corners: Substring...) -> CGRect? {
      let at = corners.compactMap { Double($0) }
      let area = CGRect(x: at[0], y: at[1], width: at[2] - at[0], height: at[3] - at[1])
        .standardized
      return min(area.width, area.height) >= 16 ? area : nil
    }
    func title(_ text: Substring) -> String? {
      let name = quoted(String(text)).flatMap { $0.rest.isEmpty ? $0.name : nil } ?? String(text)
      return (1...300).contains(name.count) ? name : nil
    }
    switch verb {
    case "fill", "add":
      guard let (control, text) = target(), text.count <= 6000 else { return nil }
      guard verb == "fill" || !text.isEmpty else { return nil }
      return verb == "fill" ? .fill(control, literal(text)) : .add(control, literal(text))
    case "press", "click", "check", "uncheck":
      // Without quotes, the rest of the line is the name.
      let isName = rest.first.map { !$0.isNumber && !"\"“".contains($0) } == true
      guard let (control, text) = isName ? (.name(rest), "") : target(), text.isEmpty else {
        return nil
      }
      return ["press", "click"].contains(verb) ? .press(control) : .set(control, verb == "check")
    case "choose":
      guard let (control, text) = target(), !text.isEmpty, text.count <= 200 else { return nil }
      return .choose(control, text)
    case "key":
      let keys = rest.split(separator: "+").map(String.init)
      return (1...5).contains(keys.count) && keys.allSatisfy { $0.count <= 16 } ? .key(keys) : nil
    case "menu":
      let path = rest.components(separatedBy: ">").map {
        $0.trimmingCharacters(in: .whitespaces)
      }
      return (2...5).contains(path.count) && path.allSatisfy { !$0.isEmpty } ? .menu(path) : nil
    case "open": return rest.count <= 2000 ? .open(rest) : nil
    case "see":
      let text = quoted(rest).flatMap { $0.rest.isEmpty ? $0.name : nil } ?? rest
      return text.count <= 200 ? .see(text) : nil
    case "save":
      guard let match = rest.wholeMatch(of: #/(\d{1,5}),(\d{1,5}) (\d{1,5}),(\d{1,5}) as (.+)/#),
        let area = area(match.1, match.2, match.3, match.4), let name = title(match.5)
      else { return nil }
      return .save(area, name)
    case "draw":
      guard let match = rest.wholeMatch(of: #/(.+) in (\d{1,5}),(\d{1,5}) (\d{1,5}),(\d{1,5})/#),
        let area = area(match.2, match.3, match.4, match.5), let name = title(match.1)
      else { return nil }
      return .draw(name, area)
    case "attach": return title(rest[...]).map { .attach($0) }
    case "close": return rest.lowercased() == "tabs" ? .closeTabs : nil
    case "confirm": return rest.isEmpty ? nil : .confirm(String(rest.prefix(600)))
    case "say": return .say(literal(rest))
    default: return nil
    }
  }

  var target: Target? {
    switch self {
    case .fill(let control, _), .add(let control, _), .press(let control), .set(let control, _),
      .choose(let control, _):
      return control
    case .key, .menu, .open, .see, .save, .draw, .attach, .closeTabs, .read, .confirm, .say:
      return nil
    }
  }

  // The name of a control that has to turn up first.
  var name: String? {
    if case .name(let name) = target { return name }
    return nil
  }

  // What kind of control this step is for.
  func suits(_ kind: Outline.Kind) -> Bool {
    switch self {
    case .fill, .add: return kind == .field
    case .set: return [.checkbox, .option, .tab].contains(kind)
    case .choose: return kind == .choice
    default: return true
    }
  }

  // Works something that holds a value, and only that.
  var isForField: Bool {
    switch self {
    case .fill, .add, .choose: return true
    default: return false
    }
  }

  var text: String? {
    switch self {
    case .fill(_, let text), .add(_, let text): return text
    default: return nil
    }
  }

  // These don’t need the window to stop moving first.
  var waitsItself: Bool {
    switch self {
    case .open, .see, .attach, .closeTabs: return true
    default: return name != nil
    }
  }

  // Filling in and picking change a value. These can change the whole window.
  var changesView: Bool {
    switch self {
    case .press, .key, .menu, .open, .attach, .closeTabs: return true
    default: return false
    }
  }
}
