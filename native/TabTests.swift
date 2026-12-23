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
}

enum TabTests {
  static func check() {
    pages()
    profiles()
    trouble()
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
