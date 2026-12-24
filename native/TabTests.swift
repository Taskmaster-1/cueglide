import Foundation

// Which tab or window a page goes to, with pretend browsers. No Apple event
// is sent and no browser is touched.
private func expect(
  _ value: Bool, _ about: @autoclosure () -> String = "", line: UInt = #line
) {
  if !value { fatalError("Tab test failed on line \(line). \(about())") }
}

private final class PretendBrowser: BrowserTabs.Browser {
  struct Window {
    let id: String
    var tabs: [String]
    var mode = "normal"
    var title = ""
  }

  let id: String
  var isInFront = false
  var list: [Window]
  var log: [String] = []
  var questions = 0
  // Runs after the first question, as if the user did something meanwhile.
  var meanwhile: (() -> Void)?
  var refuses: Set<String> = []

  init(_ id: String, _ windows: [Window]) {
    self.id = id
    list = windows
  }

  private func answer(_ name: String) throws {
    questions += 1
    if refuses.contains(name) { throw TaskFailure("Timed out.") }
  }
  private func place(_ window: String) -> Int { list.firstIndex { $0.id == window }! }

  func addresses() throws -> [[String]] {
    try answer("addresses")
    defer {
      meanwhile?()
      meanwhile = nil
    }
    return list.map(\.tabs)
  }
  func windows() throws -> [BrowserTabs.Window] {
    try answer("windows")
    return list.map { .init(id: $0.id, isNormal: $0.mode == "normal") }
  }
  func title(of tab: Int, in window: String) throws -> String {
    try answer("title")
    return list[place(window)].title
  }
  func select(_ tab: Int, in window: String) throws {
    try answer("select")
    log.append("select \(tab) in \(window)")
  }
  func add(_ address: String, to window: String) throws {
    try answer("add")
    list[place(window)].tabs.append(address)
    log.append("add to \(window)")
  }
  func raise(_ window: String) throws {
    try answer("raise")
    log.append("raise \(window)")
  }
  // The address stands for the number of a tab here.
  func tabs() throws -> [[String]] {
    try answer("tabs")
    return list.map(\.tabs)
  }
  func close(_ tab: String, inWindowAt index: Int) throws {
    try answer("close")
    guard let place = list[index].tabs.firstIndex(of: tab) else { throw TaskFailure("Not there.") }
    list[index].tabs.remove(at: place)
    if list[index].tabs.isEmpty { list.remove(at: index) }
  }
}

enum TabTests {
  static func run() async {
    pages()
    profiles()
    trouble()
    closing()
    await own()
  }

  private static func open(
    _ address: String, _ browsers: PretendBrowser..., isProfile: Bool = false,
    skipping: Set<String> = [], reusing: Bool = true
  ) -> String? {
    BrowserTabs.open(
      URL(string: address)!, in: browsers, isProfile: isProfile, skipping: skipping,
      reusing: reusing
    ).map { $0.window + ($0.reused ? " again" : " new") }
  }

  private static func pages() {
    func shop() -> PretendBrowser {
      PretendBrowser(
        "shop",
        [
          .init(id: "1", tabs: ["chrome://newtab/", "https://shop.example/a?id=1"]),
          .init(id: "2", tabs: ["https://shop.example/settings", "HTTPS://Shop.example"]),
        ])
    }
    // The page itself, a window with a page for people who are signed in, or
    // another one of that site.
    var browser = shop()
    expect(open("https://shop.example/a?id=1", browser) == "shop/1 again")
    expect(browser.log == ["select 1 in 1", "raise 1"])
    browser = shop()
    expect(open("https://shop.example/", browser) == "shop/2 again")
    expect(open("https://shop.example/a?id=2", browser) == "shop/2 new")
    expect(browser.log == ["select 1 in 2", "raise 2", "add to 2", "raise 2"])
    expect(browser.list[1].tabs.last == "https://shop.example/a?id=2")
    // A task that goes on to work on the page leaves the user's own tab alone.
    browser = shop()
    expect(open("https://shop.example/a?id=1", browser, reusing: false) == "shop/2 new")
    expect(browser.log == ["add to 2", "raise 2"])

    // Another site takes one question and changes nothing.
    for address in [
      "https://other.example/", "http://shop.example/", "https://shop.example:8080/",
      "https://shop.example.evil.example/", "https://a.shop.example/",
    ] {
      browser = shop()
      expect(open(address, browser) == nil && browser.questions == 1, address)
      expect(browser.log.isEmpty, address)
    }
    let odd = PretendBrowser(
      "odd",
      [
        .init(
          id: "1",
          tabs: ["", "data:text/html,https://shop.example/", "https://shop.example@evil.example/"])
      ])
    expect(open("https://shop.example/", odd) == nil && odd.questions == 1)
    // Neither do private windows and pages that ask to sign in.
    let closed = PretendBrowser(
      "closed",
      [
        .init(id: "1", tabs: ["https://shop.example/"], mode: "incognito"),
        .init(id: "2", tabs: ["https://shop.example/login?next=1"]),
        .init(id: "3", tabs: ["https://shop.example/"], title: "Log in · Shop"),
      ])
    expect(open("https://shop.example/", closed) == nil && closed.log.isEmpty)

    // Of two browsers, the page itself counts most and then the one in front.
    let (first, second) = (shop(), shop())
    second.isInFront = true
    expect(open("https://shop.example/a?id=3", first, second) == "shop/2 new")
    expect(first.log.isEmpty && !second.log.isEmpty)
    let front = PretendBrowser("front", [.init(id: "1", tabs: ["https://shop.example/inbox"])])
    front.isInFront = true
    expect(open("https://shop.example/a?id=1", front, shop()) == "shop/1 again")
  }

  private static func closing() {
    let browser = PretendBrowser(
      "shop",
      [
        .init(id: "1", tabs: ["https://shop.example/a", "https://a.example/"]),
        .init(id: "2", tabs: ["https://b.example/"]),
        .init(id: "3", tabs: ["https://c.example/", "https://d.example/"]),
      ])
    // The number of a new tab, before its window comes to the front.
    let match = BrowserTabs.open(URL(string: "https://shop.example/new")!, in: [browser])
    expect(match?.tab == "https://shop.example/new", "\(match as Any)")
    let again = BrowserTabs.open(URL(string: "https://shop.example/a")!, in: [browser])
    expect(again?.reused == true && again?.tab == nil)
    browser.refuses = ["tabs"]
    let unsure = BrowserTabs.open(URL(string: "https://shop.example/b")!, in: [browser])
    expect(unsure != nil && unsure?.tab == nil)

    // A window goes with its last tab, and the others must not suffer for it.
    BrowserTabs.close(["https://a.example/"], in: browser)
    expect(browser.list[0].tabs.contains("https://a.example/"))
    browser.refuses = []
    BrowserTabs.close(
      ["https://a.example/", "https://b.example/", "https://d.example/", "https://e.example/"],
      in: browser)
    expect(browser.list.map(\.id) == ["1", "3"] && browser.list[1].tabs == ["https://c.example/"])
    expect(!browser.list[0].tabs.contains("https://a.example/") && browser.list[0].tabs.count == 3)
  }

  // Which tabs are Cueglide’s own.
  @MainActor
  private static func own() async {
    var open: OwnTabs.Tabs = ["one": ["1", "2"]]
    var (silent, starting): (Set<String>, Set<String>) = ([], [])
    var (quiet, now) = (60.0, 100.0)
    var stays: Set<String> = []
    var questions = 0
    // What happens before the browsers are asked again.
    var events: [Int: () -> Void] = [:]
    let tabs = OwnTabs(
      list: {
        questions += 1
        events[questions]?()
        return open.reduce(into: [:]) { all, browser in
          all[browser.key] = OwnTabs.Browser(
            tabs: silent.contains(browser.key) ? nil : browser.value,
            isStarting: starting.contains(browser.key))
        }
      },
      shut: { list in
        for (browser, tabs) in list { open[browser]?.subtract(tabs.subtracting(stays)) }
      },
      quiet: { quiet }, now: { now })
    func note(isMine: Bool = true) async -> Int {
      tabs.note(isMine: isMine)
      await tabs.settled()
      return tabs.count
    }
    // What was there before is the user’s, and so is what they open themselves.
    expect(await note() == 0)
    open["one"] = ["1", "2", "3"]
    expect(await note() == 1)
    // They pressed a key half a second ago, just before the last look.
    open["one"] = ["1", "2", "3", "4"]
    quiet = 0.5
    expect(await note() == 1)
    quiet = 60
    open["one"] = ["1", "2", "3", "4", "5"]
    expect(await note(isMine: false) == 1)
    // A browser that starts brings back the user’s tabs. A page can be known
    // to be in a new one there all the same.
    open["two"] = ["7", "8"]
    expect(await note() == 1)
    open["three"] = ["1", "9"]
    tabs.add("9", in: "three")
    expect(await note() == 2)
    // One that doesn’t answer has not lost its tabs. Those that the user opened
    // meanwhile are theirs, however long ago that was.
    silent = ["three"]
    open["three"]?.insert("20")
    (now, quiet) = (110, 5)
    expect(await note() == 2)
    (now, quiet, silent) = (112, 7, [])
    expect(await note() == 2)
    silent = ["three"]
    open["three"]?.insert("21")
    (now, quiet) = (120, 60)
    expect(await note(isMine: false) == 2)
    silent = []
    expect(await note() == 2)
    open["three"]?.insert("22")
    expect(await note() == 3)
    open["three"] = ["1", "9"]
    expect(await note() == 2)
    // One that starts can bring back its tabs one after the other.
    open["four"] = ["1"]
    starting = ["four"]
    expect(await note() == 2)
    open["four"] = ["1", "2", "3"]
    expect(await note() == 2)
    starting = []
    open["four"] = ["1", "2", "3", "4"]
    expect(await note() == 3)
    // One that was quit takes its tabs with it.
    open["four"] = nil
    expect(await note() == 2)
    // The user closed one of them.
    open["one"] = ["1", "2", "4", "5"]
    expect(await note() == 1)

    // A page that was asked for takes a moment, and then it counts.
    questions = 0
    events[3] = { open["one"]?.insert("6") }
    tabs.expect()
    await tabs.settled()
    expect(tabs.count == 2 && questions == 3, "\(questions)")
    // Meanwhile the user can open one as well.
    events[5] = {
      quiet = 0
      open["one"]?.insert("11")
    }
    tabs.expect()
    await tabs.settled()
    expect(tabs.count == 2 && questions == 5, "\(questions)")
    (events, quiet) = ([:], 60)

    // Only those are closed. One asks the user first.
    open["one"]?.insert("10")
    stays = ["9"]
    var result = await tabs.close()
    expect(result == (2, 1) && open["one"] == ["1", "2", "4", "5", "11"], "\(result) \(open)")
    expect(open["two"] == ["7", "8"] && open["three"] == ["1", "9"])
    stays = []
    result = await tabs.close()
    expect(result == (1, 0) && open["three"] == ["1"])
    questions = 0
    result = await tabs.close()
    expect(result == (0, 0) && questions == 1)
  }

  // LinkedIn has several addresses for one profile, and a window without
  // LinkedIn can still be signed in.
  private static func profiles() {
    let page = "https://www.linkedin.com/in/alex-lee"
    let feed = "https://www.linkedin.com/feed/"
    let first = PretendBrowser(
      "first",
      [
        .init(id: "7", tabs: [page], mode: "incognito"), .init(id: "8", tabs: [page + ".evil"]),
        .init(id: "9", tabs: [page], title: "Sign in"),
      ])
    first.isInFront = true
    let second = PretendBrowser("second", [.init(id: "7", tabs: [feed, page + "/?trk=abc"])])
    expect(open(page, first, second, isProfile: true) == "second/7 again")
    expect(second.log == ["select 1 in 7", "raise 7"])
    expect(open(page + "-2", first, second, isProfile: true) == "second/7 new")
    expect(second.list[0].tabs.count == 3)
    let other = PretendBrowser(
      "other",
      [
        .init(id: "6", tabs: [page], mode: "incognito"),
        .init(id: "7", tabs: ["https://example.org/"]),
      ])
    expect(open(page, other) == nil)
    expect(open(page, other, isProfile: true) == "other/7 new")
    // Windows that were tried already, and then any other browser.
    let third = PretendBrowser("third", [.init(id: "7", tabs: [feed])])
    let tried: Set = ["second/7"]
    expect(open(page, second, third, isProfile: true, skipping: tried) == "third/7 new")
    expect(open(page, second, isProfile: true, skipping: tried) == nil)
    second.list.append(.init(id: "8", tabs: ["https://example.org/"]))
    expect(open(page, second, isProfile: true, skipping: tried) == nil)
  }

  private static func trouble() {
    let page = "https://shop.example/a"
    func shop() -> PretendBrowser {
      PretendBrowser(
        "shop",
        [
          .init(id: "1", tabs: ["https://shop.example/b"]),
          .init(id: "2", tabs: ["https://example.org/"], mode: "incognito"),
        ])
    }
    // Windows that change places meanwhile could be mistaken for one another.
    var browser = shop()
    browser.list[0].mode = "incognito"
    browser.list[1].mode = "normal"
    browser.meanwhile = { [unowned browser] in browser.list.swapAt(0, 1) }
    expect(open(page, browser) == nil && browser.log.isEmpty)
    browser = shop()
    browser.meanwhile = { [unowned browser] in
      browser.list.append(.init(id: "3", tabs: ["https://example.org/"]))
    }
    expect(open(page, browser) == nil && browser.log.isEmpty)
    // One that doesn't answer, or may not be asked, leaves it to the others.
    for question in ["addresses", "windows"] {
      let (silent, other) = (shop(), shop())
      silent.refuses = [question]
      expect(open(page, silent) == nil && silent.log.isEmpty, question)
      expect(open(page, silent, other) == "shop/1 new" && !other.log.isEmpty, question)
    }
    // The page is there now. Opening it once more would leave two of them.
    browser = shop()
    browser.refuses = ["raise"]
    expect(open(page, browser) == "shop/1 new")
    browser.refuses = ["add"]
    expect(open("https://shop.example/c", browser) == nil)
  }
}
