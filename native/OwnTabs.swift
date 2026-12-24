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
  private var known: Tabs = [:]
  private var mine: Tabs = [:]
  private var checked = -TimeInterval.infinity
  private var last: Task<Void, Never>?

  init(
    list: @escaping () async -> [String: Browser], shut: @escaping (Tabs) async -> Void,
    quiet: @escaping () -> TimeInterval
  ) {
    self.list = list
    self.shut = shut
    self.quiet = quiet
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
      known[browser]?.insert(tab)
    }
  }

  // True if there is a new one.
  @discardableResult
  private func update(isMine: Bool) async -> Bool {
    let start = ProcessInfo.processInfo.systemUptime
    let browsers = await list()
    // A tab takes a moment to come up after the click or key that opened it.
    let since = ProcessInfo.processInfo.systemUptime - checked + 1
    let isMine = isMine && quiet() > since
    checked = start
    // Whatever was open in one that was quit is gone.
    known = known.filter { browsers[$0.key] != nil }
    mine = mine.filter { browsers[$0.key] != nil }
    var isNew = false
    for (name, browser) in browsers {
      guard let tabs = browser.tabs else { continue }
      // Those that were there when it was first seen are the user’s.
      let known = known[name] ?? []
      let new = known.isEmpty ? [] : tabs.subtracting(known)
      isNew = isNew || !new.isEmpty
      mine[name] = mine[name, default: []].intersection(tabs)
        .union(isMine && !browser.isStarting ? new : [])
      self.known[name] = tabs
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
