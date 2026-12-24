import AppKit
import ApplicationServices

// A control that a plan names, with the app and the window it is in.
struct FoundControl {
  let control: Outline.Control
  let app: String
  let window: AXUIElement
}

// Follows what a step does to the window in front, through Accessibility: which
// page it shows, whether that has loaded, and what is new in it. The next step
// can start as soon as its control is there, without another look by the model.
@MainActor
final class WindowWatch {
  struct Front {
    let access: any DesktopAccess
    let window: AXUIElement
  }

  // Does the step lead to another page? Asking for an address always does.
  enum Visit: Equatable {
    case none, likely
    case certain(URL)

    var isCertain: Bool { self != .none && self != .likely }
  }

  // In seconds.
  struct Patience {
    // For something that isn’t there, after the last change on screen.
    var still = 1.2
    // The same, when no step has changed anything.
    var calm = 0.3
    // For a page that was asked for.
    var visit = 5.0
    // For anything else, even if the window never stops changing.
    var total = 3.0
    // For a page to finish loading once its control is there.
    var load = 1.0
    // Until a control that was there before the step counts.
    var settle = 0.25
  }

  // A test brings its own, so that nothing depends on how busy the Mac is.
  struct Clock {
    var now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    var pause: (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }
  }

  // The window right before the last step.
  private struct Mark {
    var time: TimeInterval
    // Before a step, and not only the window in the last picture.
    var isStep = true
    var visit = Visit.none
    var window: AXUIElement?
    var page: Outline.Page?
    var known: Set<AXUIElement> = []
    var shown: Set<String> = []
    // What a browser showed as it came to the front.
    var first: Outline.Page?
  }

  private let front: () -> Front?
  // When the picture last changed by more than a cursor or a small spinner.
  private let lastChange: () -> TimeInterval
  private let patience: Patience
  private let clock: Clock
  private var mark: Mark?

  init(
    front: @escaping () -> Front?, lastChange: @escaping () -> TimeInterval,
    patience: Patience = Patience(), clock: Clock = Clock()
  ) {
    self.front = front
    self.lastChange = lastChange
    self.patience = patience
    self.clock = clock
  }

  private var now: TimeInterval { clock.now() }
  private func reader(_ front: Front) -> OutlineReader {
    OutlineReader(access: front.access, bounds: .infinite)
  }
  private func page(_ front: Front) -> Outline.Page? { reader(front).page(in: front.window) }

  var hasPage: Bool { mark?.page != nil }

  // The window as the model saw it.
  func start(from outline: Outline?) {
    mark = outline.map {
      Mark(time: now, isStep: false, window: $0.window, page: $0.page)
    }
  }

  // Call this right before a step that can change the window, with the lines
  // that come after it.
  func start(before rest: ArraySlice<ControlStep>, visit: Visit) {
    var next = Mark(time: now, visit: visit)
    if let front = front() {
      let reader = reader(front)
      next.window = front.window
      next.page = reader.page(in: front.window)
      let names = rest.compactMap(\.name)
      if !names.isEmpty {
        let found = reader.read(front.window, named: names.count == 1 ? names[0] : "").found
        next.known = Set(found.map(\.element))
      }
      for case .see(let text) in rest where reader.shows(text, in: front.window) {
        next.shown.insert(text)
      }
    }
    next.time = now
    mark = next
  }

  // MARK: Pages

  // A page can go on loading advertisements long after it is there. One that
  // has changed and then stopped is as good as loaded.
  private func isStill(since start: TimeInterval) -> Bool {
    let last = lastChange()
    return last > start && now - last > 0.6
  }

  // Is this the page that the step asked for, and not the one before it? A
  // browser can come to the front with an old page, and an address can lead on
  // to another site.
  private func isThere(_ page: Outline.Page, _ mark: Mark) -> Bool {
    guard page.address.hasPrefix("http"), !page.isSame(as: mark.page) else { return false }
    guard case .certain(let wanted) = mark.visit else { return true }
    func site(_ host: String?) -> String {
      (host ?? "").split(separator: ".").suffix(2).joined(separator: ".")
    }
    return site(URL(string: page.address)?.host()) == site(wanted.host())
      || !page.isSame(as: mark.first)
  }

  // True while the page a step asked for is on its way or still loading.
  func isLoading(since start: TimeInterval) -> Bool {
    guard var mark else { return false }
    let time = now - start
    guard time < (mark.visit.isCertain ? patience.visit : patience.total) else { return false }
    // A browser that is only starting has no window yet.
    guard let front = front() else { return mark.visit.isCertain && time < patience.total }
    guard let page = page(front) else {
      // Between two pages there is none for a moment. Some browsers never tell.
      if mark.visit.isCertain { return time < 1.5 }
      return mark.page != nil && front.window == mark.window && !isStill(since: start)
    }
    if mark.first == nil {
      mark.first = page
      self.mark = mark
    }
    let isHere = mark.visit == .none || isThere(page, mark)
    if mark.visit.isCertain, !isHere { return true }
    if !isHere || !page.isLoaded, !isStill(since: start) { return true }
    return mark.visit != .none && isHere && time < patience.total && isBare(page, front.access)
  }

  // A new page is there for a moment before there is anything on it.
  private func isBare(_ page: Outline.Page, _ access: any DesktopAccess) -> Bool {
    [.texts, .controls].allSatisfy {
      access.search(page.element, for: PageQuery(kind: $0, limit: 1))?.isEmpty == true
    }
  }

  // Did the page come that a step asked for?
  func arrives(_ keepGoing: () -> Bool) async throws -> Bool {
    guard let start = mark?.time else { return false }
    while isLoading(since: start) {
      guard keepGoing() else { return false }
      try await clock.pause(0.03)
    }
    guard let mark, let page = front().flatMap(page) else { return false }
    return isThere(page, mark)
  }

  // The numbers on this list still stand for what is in front.
  func isInFront(_ outline: Outline) -> Bool {
    guard let front = front(), front.window == outline.window else { return false }
    return outline.page == nil || page(front)?.element == outline.page?.element
  }

  // MARK: What is new

  private enum Look<T> {
    case found(T)
    // It is there, but can’t be used yet.
    case soon(String)
    case missing(String)
  }

  // Looks again and again. Gives up when nothing has changed for a while.
  private func wait<T>(_ keepGoing: () -> Bool, for look: (Front) -> Look<T>) async throws -> T {
    let start = now
    var problem = "there is no window to work in."
    while true {
      try Task.checkCancellation()
      guard keepGoing() else { throw TaskFailure("the user took over.") }
      var isClose = false
      if let front = front() {
        switch look(front) {
        case .found(let result): return result
        case .soon(let reason): (problem, isClose) = (reason, true)
        case .missing(let reason): problem = reason
        }
      }
      let moved = max(mark?.isStep == true ? mark!.time : 0, lastChange())
      let limit = moved > start - patience.total ? patience.still : patience.calm
      let isOver = !isClose && now - max(moved, start) > limit
      if isOver || now - start > patience.total, !isLoading(since: start) {
        throw TaskFailure(problem)
      }
      try await clock.pause(0.02)
    }
  }

  // The control this step names, once it is there, stays in place and can be used.
  func find(_ step: ControlStep, _ keepGoing: () -> Bool) async throws -> FoundControl {
    let name = Outline.clean(step.name ?? "")
    var last: Outline.Control?
    var seen: TimeInterval?
    return try await wait(keepGoing) { front -> Look<FoundControl> in
      var page: Outline.Page?
      var hits: [Outline.Control] = []
      // Browsers can look for a name, but some of them miss a field’s hint.
      for query in [name, ""] where hits.isEmpty {
        let reading = reader(front).read(front.window, named: query)
        page = reading.page
        hits = Self.named(
          name, among: reading.found.filter { step.suits($0.kind) }, isField: step.isForField)
      }
      let isElsewhere =
        front.window != mark?.window || page.map { !$0.isSame(as: mark?.page) } == true
      var usable = hits.filter { isElsewhere || mark?.known.contains($0.element) != true }
      // One that was there before counts once the step had time to replace it.
      if usable.isEmpty, let mark, now - max(mark.time, lastChange()) > 0.08,
        now - mark.time > patience.settle,
        mark.visit == .none || mark.visit == .likely && isStill(since: mark.time)
      {
        usable = hits
      }
      let inView = usable.filter(\.isVisible)
      if !inView.isEmpty { usable = inView }
      guard usable.count < 2 else {
        return .missing("there are \(usable.count) controls named “\(name)”. Use their numbers.")
      }
      guard let control = usable.first else { return .missing("there is no “\(name)”.") }
      guard control.isEnabled else { return .missing("“\(name)” is disabled.") }
      defer { last = control }
      seen = seen ?? now
      let isReady = page?.isLoaded != false || now - seen! > patience.load
      guard isReady, control.element == last?.element, control.frame == last?.frame else {
        return .soon("“\(name)” keeps moving.")
      }
      return .found(FoundControl(control: control, app: front.access.name, window: front.window))
    }
  }

  // An exact name wins. A field may go by the first words of a longer one.
  static func named(_ name: String, among found: [Outline.Control], isField: Bool = false)
    -> [Outline.Control]
  {
    let words = Risk.words(name)
    for fits: (Outline.Control) -> Bool in [
      { FocusedWindow.matches(name, $0.label) }, { FocusedWindow.resembles(name, $0.label) },
      { isField && !words.isEmpty && Risk.words($0.label).starts(with: words) },
    ] {
      let hits = found.filter(fits)
      if !hits.isEmpty { return hits }
    }
    return []
  }

  // Returns once the window shows this text. What was there before the step says
  // nothing about it.
  func see(_ text: String, _ keepGoing: () -> Bool) async throws {
    try await wait(keepGoing) { front -> Look<Void> in
      guard reader(front).shows(text, in: front.window) else {
        return .missing("“\(Outline.clean(text))” didn’t show up.")
      }
      let isNew =
        mark?.shown.contains(text) != true || front.window != mark?.window
        || page(front).map { !$0.isSame(as: mark?.page) } == true
      return isNew
        ? .found(())
        : .missing("“\(Outline.clean(text))” was there before, so it proves nothing.")
    }
  }
}

extension OutlineReader {
  // Does the window show this text in any one place? Only the words count.
  func shows(_ text: String, in window: AXUIElement) -> Bool {
    let words = Risk.words(text).joined(separator: " ")
    func has(_ other: String?) -> Bool {
      guard let other else { return false }
      if words.isEmpty { return other.contains(text) }
      return " \(Risk.words(other).joined(separator: " ")) ".contains(" \(words) ")
    }
    func names(_ item: AXUIElement, isText: Bool = true) -> Bool {
      if let control = control(item) { return has(control.label) || has(contents(control)) }
      return isText
        && [kAXValueAttribute, kAXTitleAttribute, kAXDescriptionAttribute].contains {
          has(access.attribute(item, $0) as? String)
        }
    }
    let deadline = ProcessInfo.processInfo.systemUptime + budget
    if has(access.attribute(window, kAXTitleAttribute) as? String) { return true }
    var stack = [window]
    while let item = stack.popLast(), ProcessInfo.processInfo.systemUptime < deadline {
      guard let (role, children) = access.branch(item, menu: false) else { continue }
      if role == "AXWebArea" {
        // This also finds “Order 12” in “Order 123”.
        let query = PageQuery(kind: .anything, text: text, isVisible: true, limit: 5)
        if let hits = access.search(item, for: query) {
          if hits.contains(where: { names($0) }) { return true }
          // A page can also split a sentence over several elements.
          let whole = access.text(of: item)
          if has(whole) || access.isChromium && Self.sticks(text, in: whole ?? "") { return true }
          continue
        }
      }
      if names(item, isText: [kAXStaticTextRole, "AXHeading"].contains(role)) { return true }
      stack += children.reversed()
    }
    return false
  }

  // Chromium puts nothing between the parts of a page, so other words can stick
  // to the ends of this text. A longer number is another number, though.
  static func sticks(_ text: String, in page: String) -> Bool {
    let words = Risk.words(text)
    guard words.count > 1, let first = words[0].first, let last = words[words.count - 1].last
    else { return false }
    let whole = Risk.words(page).joined()
    var start = whole.startIndex
    while let hit = whole.range(of: words.joined(), range: start..<whole.endIndex) {
      let isLonger =
        first.isNumber && whole[..<hit.lowerBound].last?.isNumber == true
        || last.isNumber && whole[hit.upperBound...].first?.isNumber == true
      if !isLonger { return true }
      start = whole.index(after: hit.lowerBound)
    }
    return false
  }
}
