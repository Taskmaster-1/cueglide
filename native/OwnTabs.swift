import AppKit

// Which browser tabs came up through Cueglide's own steps, so that it can close
// those again and leave the user's alone. When in doubt, a tab is the user's.
@MainActor
final class OwnTabs {
  // The tabs of each browser, by the number that the browser gives them.
  typealias Tabs = [String: Set<String>]

  // One that is running. After it was quit and opened again it has another name,
  // because its tabs have other numbers then.
  struct Browser {
    // Nil if it doesn’t answer.
    var tabs: Set<String>?
    // It may still be bringing back what the user had open.
    var isStarting = false
  }

  static let shared = OwnTabs(
    list: { await BrowserTabs.all() }, shut: { await BrowserTabs.close($0) },
    quiet: { UserInput.quiet })

  // The tests bring pretend browsers and a pretend user.
  private let list: () async -> [String: Browser]
  private let shut: (Tabs) async -> Void
  // How long ago the user last clicked, typed or scrolled.
  private let quiet: () -> TimeInterval
  private let now: () -> TimeInterval
  // The tabs of each browser when it last answered.
  private var known: [String: (tabs: Set<String>, at: TimeInterval)] = [:]
  // Those that didn’t answer when everything new was the user’s.
  private var missed: Set<String> = []
  private var mine: Tabs = [:]
  private var last: Task<Void, Never>?

  init(
    list: @escaping () async -> [String: Browser], shut: @escaping (Tabs) async -> Void,
    quiet: @escaping () -> TimeInterval,
    now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
  ) {
    self.list = list
    self.shut = shut
    self.quiet = quiet
    self.now = now
  }

  var count: Int { mine.values.reduce(0) { $0 + $1.count } }

  // One question after the other, and nobody has to wait for them.
  private func next(_ work: @escaping @MainActor () async -> Void) {
    let before = last
    last = Task {
      await before?.value
      await work()
    }
  }

  func settled() async { await last?.value }

  // Compares the tabs there are now with those of the last time.
  func note(isMine: Bool = true) {
    next { [self] in await update(isMine: isMine) }
  }

  // A page was just asked for. Its tab can take a moment to come up.
  func expect() {
    next { [self] in
      for _ in 0..<12 {
        if await update(isMine: true) { return }
        try? await Task.sleep(for: .milliseconds(80))
      }
    }
  }

  func add(_ tab: String, in browser: String) {
    next { [self] in
      mine[browser, default: []].insert(tab)
      known[browser]?.tabs.insert(tab)
    }
  }

  // True if there is a new one.
  @discardableResult
  private func update(isMine: Bool) async -> Bool {
    let start = now()
    let browsers = await list()
    let (end, quiet) = (now(), quiet())
    // Whatever was open in one that was quit is gone.
    known = known.filter { browsers[$0.key] != nil }
    mine = mine.filter { browsers[$0.key] != nil }
    missed.formIntersection(browsers.keys)
    var isNew = false
    for (name, browser) in browsers {
      guard let tabs = browser.tabs else {
        if !isMine { missed.insert(name) }
        continue
      }
      // Those that were there when it was first seen are the user’s.
      let (before, checked) = known[name] ?? ([], start)
      let new = before.isEmpty ? [] : tabs.subtracting(before)
      isNew = isNew || !new.isEmpty
      // A tab takes a moment to come up after the click or key that opened it.
      let isMine =
        isMine && !browser.isStarting && !missed.contains(name) && quiet > end - checked + 1
      missed.remove(name)
      mine[name] = mine[name, default: []].intersection(tabs).union(isMine ? new : [])
      known[name] = (tabs, start)
    }
    return isNew
  }

  // A page can ask the user first, such as about a text that isn't saved. Then
  // its tab is left.
  func close() async -> (closed: Int, left: Int) {
    note()
    await settled()
    let count = count
    guard count > 0 else { return (0, 0) }
    await shut(mine)
    for round in 0..<10 {
      if round > 0 { try? await Task.sleep(for: .milliseconds(50)) }
      note(isMine: false)
      await settled()
      if self.count == 0 { break }
    }
    return (count - self.count, self.count)
  }
}
