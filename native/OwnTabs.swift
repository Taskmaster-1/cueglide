import AppKit

// Which browser tabs came up through Cueglide's own steps, so that it can close
// those again and leave the user's alone. When in doubt, a tab is the user's.
@MainActor
final class OwnTabs {
  // The tabs of each browser, by the number that the browser gives them.
  typealias Tabs = [String: Set<String>]

  static let shared = OwnTabs(
    list: { await BrowserTabs.all() }, shut: { await BrowserTabs.close($0) },
    isTouched: {
      var user = UserInput()
      return {
        defer { user.reset() }
        return user.activity == .input
      }
    }())

  // The tests bring pretend browsers and a pretend user.
  private let list: () async -> Tabs
  private let shut: (Tabs) async -> Void
  // Whether the user clicked, typed or scrolled since the last time it was asked.
  private let isTouched: () -> Bool
  private var known: Tabs = [:]
  private var mine: Tabs = [:]
  private var last: Task<Void, Never>?

  init(
    list: @escaping () async -> Tabs, shut: @escaping (Tabs) async -> Void,
    isTouched: @escaping () -> Bool
  ) {
    self.list = list
    self.shut = shut
    self.isTouched = isTouched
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
    let isMine = !isTouched() && isMine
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
    var isNew = false
    for (browser, tabs) in await list() {
      // A browser that has just started brings back what the user had open.
      let known = known[browser] ?? []
      let new = known.isEmpty ? [] : tabs.subtracting(known)
      isNew = isNew || !new.isEmpty
      mine[browser] = mine[browser, default: []].intersection(tabs).union(isMine ? new : [])
      self.known[browser] = tabs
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
