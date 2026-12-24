import AppKit

/// Finds a page among the tabs that are open, so that it comes up in the window
/// where the user is signed in. It asks the browser itself, which takes a few
/// milliseconds, and can't run anything inside a page.
enum BrowserTabs {
  static let ids = ["com.brave.Browser", "com.google.Chrome", "com.microsoft.edgemac"]

  struct Match: Equatable, Sendable {
    let id: String
    let reused: Bool
    let window: String
    // The number of the tab, if this opened a new one.
    var tab: String?
  }

  struct Window {
    let id: String
    let isNormal: Bool
  }

  // Windows come from front to back. The tests bring a pretend browser.
  protocol Browser {
    var id: String { get }
    var isInFront: Bool { get }
    func addresses() throws -> [[String]]
    func windows() throws -> [Window]
    func title(of tab: Int, in window: String) throws -> String
    func select(_ tab: Int, in window: String) throws
    func add(_ address: String, to window: String) throws
    func raise(_ window: String) throws
    // The numbers of the tabs in each window.
    func tabs() throws -> [[String]]
    func close(_ tab: String, inWindowAt index: Int) throws
  }

  // MARK: Choosing a tab

  // “https://example.org”, or nothing for a page that isn't on the web.
  private static func site(_ address: String) -> Substring {
    let start =
      ["https://", "http://"].first { address.prefix($0.count).lowercased() == $0 }?.count
    guard let start else { return "" }
    let rest = address.dropFirst(start)
    return address[..<(rest.firstIndex { "/?#".contains($0) } ?? rest.endIndex)]
  }

  // Two addresses of the same page give the same key.
  private static func key(_ address: String, isProfile: Bool) -> String {
    if isProfile, let url = URL(string: address), let page = BrowserSearch.profile(url) {
      return page.absoluteString.lowercased()
    }
    let site = site(address)
    let rest = address[site.endIndex...]
    return site.lowercased() + (rest.isEmpty ? "/" : rest)
  }

  private static let signIn = try! Regex<Substring>(
    #"(?i)(?:^|/)(?:login|logout|authwall|signin|signup|checkpoint)(?:[/?#]|$)"#)
  private static let signInTitle = try! Regex<Substring>(
    #"(?i)sign in|sign up|log in|join linkedin"#)
  // Pages that only someone who is signed in gets to see.
  private static let personal = try! Regex<Substring>(
    #"(?i)^https?://[^/]+/(?:feed|messaging|notifications|inbox|dashboard|settings|mynetwork)(?:[/?#]|$)"#
  )

  // Brings back the page itself if it is open and may be reused. Otherwise it
  // gets a new tab next to others of that site. Private windows don't count.
  // A LinkedIn profile can also go to a window without that site.
  static func open(
    _ url: URL, in browsers: [any Browser], isProfile: Bool = false, skipping: Set<String> = [],
    reusing: Bool = true
  ) -> Match? {
    let wanted = key(url.absoluteString, isProfile: isProfile)
    let site = site(url.absoluteString).lowercased()
    var best:
      (score: Int, browser: any Browser, tabs: [[String]], index: Int, window: String, tab: Int?)?
    for browser in browsers {
      guard let tabs = try? browser.addresses() else { continue }
      let hits = tabs.map { list in
        list.indices.filter {
          Self.site(list[$0]).lowercased() == site
            || isProfile && key(list[$0], isProfile: true) == wanted
        }
      }
      // Most often this site isn't open, and that one question was enough.
      guard isProfile || !hits.allSatisfy(\.isEmpty), let windows = try? browser.windows(),
        windows.count == tabs.count
      else { continue }
      for (index, window) in windows.enumerated() where window.isNormal {
        guard !skipping.contains(browser.id + "/" + window.id) else { continue }
        var exact: Int?
        var (isOpen, isPersonal, asksToSignIn) = (false, false, false)
        for tab in hits[index] {
          let address = tabs[index][tab]
          let isExact = key(address, isProfile: isProfile) == wanted
          let title = isExact ? (try? browser.title(of: tab, in: window.id)) ?? "" : ""
          if address.contains(signIn) || title.contains(signInTitle) {
            asksToSignIn = true
            continue
          }
          isOpen = true
          if address.contains(personal) { isPersonal = true }
          if isExact, reusing { exact = tab }
        }
        let wasTried = skipping.contains { $0.hasPrefix(browser.id + "/") }
        guard isOpen || isProfile && !asksToSignIn && !wasTried else { continue }
        let score =
          isOpen
          ? (exact == nil ? 0 : 4) + (isPersonal ? 2 : 0) + (browser.isInFront ? 1 : 0) : -1
        if best == nil || score > best!.score {
          best = (score, browser, tabs, index, window.id, exact)
        }
      }
    }
    // The windows must not have changed places since the first question.
    guard let best, (try? best.browser.addresses()) == best.tabs else { return nil }
    var match = Match(
      id: best.browser.id, reused: best.tab != nil, window: best.browser.id + "/" + best.window)
    do {
      if let tab = best.tab {
        try best.browser.select(tab, in: best.window)
      } else {
        try best.browser.add(url.absoluteString, to: best.window)
        // It goes to the end, and the window has not moved yet.
        if let now = try? best.browser.tabs(), now.count == best.tabs.count,
          now[best.index].count == best.tabs[best.index].count + 1
        {
          match.tab = now[best.index].last
        }
      }
    } catch { return nil }
    try? best.browser.raise(best.window)
    return match
  }

  // From the back, because a window is gone with its last tab.
  static func close(_ tabs: Set<String>, in browser: any Browser) {
    guard let windows = try? browser.tabs() else { return }
    for (index, window) in windows.enumerated().reversed() {
      for tab in window where tabs.contains(tab) {
        try? browser.close(tab, inWindowAt: index)
      }
    }
  }

  // MARK: Asking the browser

  // One Apple event for each question or command.
  private final class Remote: Browser {
    let id: String
    let isInFront: Bool
    // macOS has not asked the user about this browser yet.
    private(set) var isUnasked = false
    private let target: Item
    private let patience: TimeInterval

    init(_ app: (id: String, pid: pid_t), front: pid_t?, patience: TimeInterval) {
      id = app.id
      isInFront = app.pid == front
      target = Item(processIdentifier: app.pid)
      self.patience = patience
    }

    // Shows macOS's question and waits for the answer.
    func ask() {
      _ = AEDeterminePermissionToAutomateTarget(
        target.aeDesc!, AEEventClass(typeWildCard), AEEventID(typeWildCard), true)
    }

    @discardableResult
    private func send(_ name: String, _ values: [String: Item], within limit: TimeInterval) throws
      -> Item?
    {
      let event = Item(
        eventClass: Item.code("core"), eventID: Item.code(name), targetDescriptor: target,
        returnID: AEReturnID(kAutoGenerateReturnID),
        transactionID: AETransactionID(kAnyTransactionID))
      for (key, value) in values { event.setParam(value, forKeyword: Item.code(key)) }
      // It must not show the question here, where a page is waiting to open.
      let silently = Item.SendOptions(rawValue: UInt(kAEDoNotPromptForUserConsent))
      let reply: Item
      do {
        reply = try event.sendEvent(
          options: [.waitForReply, .neverInteract, silently], timeout: limit)
      } catch {
        if (error as NSError).code == errAEEventWouldRequireUserConsent { isUnasked = true }
        throw error
      }
      if let code = reply.paramDescriptor(forKeyword: Item.code("errn"))?.int32Value, code != 0 {
        throw NSError(domain: NSOSStatusErrorDomain, code: Int(code))
      }
      return reply.paramDescriptor(forKeyword: Item.code("----"))
    }

    private func get(_ object: Item) throws -> Item {
      guard let value = try send("getd", ["----": object], within: patience) else {
        throw NSError(domain: NSOSStatusErrorDomain, code: Int(errAEDescNotFound))
      }
      return value
    }

    private func set(_ property: String, of window: String, to value: Int) throws {
      let object = Item.property(property, of: .window(window))
      try send("setd", ["----": object, "data": Item(int32: Int32(value))], within: 2)
    }

    func addresses() throws -> [[String]] {
      try get(.property("URL ", of: .every("CrTb", of: .every("cwin")))).items.map {
        $0.items.map { $0.stringValue ?? "" }
      }
    }

    func windows() throws -> [Window] {
      try get(.property("pALL", of: .every("cwin"))).items.map { window in
        Window(
          id: window.forKeyword(Item.code("ID  "))?.stringValue ?? "",
          isNormal: window.forKeyword(Item.code("mode"))?.stringValue == "normal")
      }
    }

    func title(of tab: Int, in window: String) throws -> String {
      let tab = Item.object("CrTb", "indx", Item(int32: Int32(tab + 1)), of: .window(window))
      return try get(.property("pnam", of: tab)).stringValue ?? ""
    }

    func select(_ tab: Int, in window: String) throws { try set("acTI", of: window, to: tab + 1) }

    func add(_ address: String, to window: String) throws {
      let end = Item.record([
        "kobj": .every("CrTb", of: .window(window)), "kpos": Item(enumCode: Item.code("end ")),
      ]).coerce(toDescriptorType: Item.code("insl"))!
      try send(
        "crel",
        [
          "kocl": Item(typeCode: Item.code("CrTb")), "insh": end,
          "prdt": .record(["URL ": Item(string: address)]),
        ], within: 2)
    }

    func tabs() throws -> [[String]] {
      try get(.property("ID  ", of: .every("CrTb", of: .every("cwin")))).items.map {
        $0.items.compactMap(\.stringValue)
      }
    }

    func close(_ tab: String, inWindowAt index: Int) throws {
      let window = Item.object("cwin", "indx", Item(int32: Int32(index + 1)))
      try send("clos", ["----": .object("CrTb", "ID  ", Item(string: tab), of: window)], within: 2)
    }

    func raise(_ window: String) throws {
      _ = try? send(
        "setd",
        ["----": .property("pmnd", of: .window(window)), "data": Item(boolean: false)], within: 1)
      try set("pidx", of: window, to: 1)
    }
  }

  // The browser that opens the user's links, if it is one of these.
  @MainActor static var usual: String? {
    NSWorkspace.shared.urlForApplication(toOpen: URL(string: "https://example.org")!)
      .flatMap { Bundle(url: $0)?.bundleIdentifier }.flatMap { ids.contains($0) ? $0 : nil }
  }

  // macOS asks the user once whether Cueglide may do this in a browser.
  enum Consent {
    // Do without, ask once the task is over, or wait for the answer.
    case skip, later, now
  }

  @MainActor private static var unasked: [String: pid_t] = [:]
  @MainActor private static var asked: Set<String> = []

  // In the middle of a task, the question would cover the page.
  @MainActor
  static func askForNextTime() {
    for app in unasked where asked.insert(app.key).inserted {
      Thread.detachNewThread { Remote((app.key, app.value), front: nil, patience: 0).ask() }
    }
    unasked = [:]
  }

  // The window for a web drawing is a second copy of the browser. The user's
  // own was there first.
  @MainActor
  private static func running(_ browsers: [String]) -> [(id: String, pid: pid_t)] {
    browsers.compactMap { id in
      NSRunningApplication.runningApplications(withBundleIdentifier: id)
        .min { ($0.launchDate ?? .distantPast) < ($1.launchDate ?? .distantPast) }
        .map { (id: id, pid: $0.processIdentifier) }
    }
  }

  private static func name(_ app: (id: String, pid: pid_t)) -> String { "\(app.id) \(app.pid)" }

  @MainActor
  static func all() async -> [String: OwnTabs.Browser] {
    let apps = running(ids)
    guard !apps.isEmpty else { return [:] }
    let starting = apps.map(\.pid).filter {
      let launch = NSRunningApplication(processIdentifier: $0)?.launchDate
      return launch.map { -$0.timeIntervalSinceNow < 15 } ?? false
    }
    return await Task.detached(priority: .userInitiated) {
      apps.reduce(into: [:]) { all, app in
        let tabs = try? Remote(app, front: nil, patience: 0.5).tabs()
        all[name(app)] = OwnTabs.Browser(
          tabs: tabs.map { Set($0.joined()) }, isStarting: starting.contains(app.pid))
      }
    }.value
  }

  @MainActor
  static func close(_ tabs: OwnTabs.Tabs) async {
    let apps = running(ids)
    await Task.detached(priority: .userInitiated) {
      for app in apps {
        if let ids = tabs[name(app)] {
          close(ids, in: Remote(app, front: nil, patience: 0.5))
        }
      }
    }.value
  }

  // Nil means that no window fits, so the page has to open the usual way.
  @MainActor
  static func open(
    _ url: URL, in browsers: [String] = ids, isProfile: Bool = false,
    skipping: Set<String> = [], reusing: Bool = true, consent: Consent = .later
  ) async -> Match? {
    guard ["https", "http"].contains(url.scheme), url.host?.isEmpty == false,
      url.user == nil, url.password == nil, !isProfile || BrowserSearch.profile(url) == url
    else { return nil }
    let apps = running(browsers)
    guard !apps.isEmpty else { return nil }
    let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
    let (match, missing) = await Task.detached(priority: .userInitiated) {
      let remotes = apps.map { Remote($0, front: front, patience: consent == .now ? 3 : 0.5) }
      if consent == .now { for remote in remotes { remote.ask() } }
      let match = open(
        url, in: remotes, isProfile: isProfile, skipping: skipping, reusing: reusing)
      return (match, remotes.filter(\.isUnasked).map(\.id))
    }.value
    if consent == .later {
      for app in apps where missing.contains(app.id) { unasked[app.id] = app.pid }
    }
    guard let match, let pid = apps.first(where: { $0.id == match.id })?.pid,
      let app = NSRunningApplication(processIdentifier: pid)
    else { return nil }
    if let tab = match.tab { OwnTabs.shared.add(tab, in: name((match.id, pid))) }
    _ = app.activate(options: [])
    await Applications.follow(app)
    return match
  }
}

private typealias Item = NSAppleEventDescriptor

// Names in Apple events have four letters.
extension NSAppleEventDescriptor {
  fileprivate static func code(_ name: String) -> FourCharCode {
    name.utf8.reduce(0) { $0 << 8 | FourCharCode($1) }
  }

  fileprivate static func record(_ values: [String: Item]) -> Item {
    let record = Item.record()
    for (key, value) in values { record.setDescriptor(value, forKeyword: code(key)) }
    return record
  }

  fileprivate static func object(
    _ kind: String, _ form: String, _ value: Item, of container: Item = .null()
  ) -> Item {
    record([
      "want": Item(typeCode: code(kind)), "form": Item(enumCode: code(form)), "seld": value,
      "from": container,
    ]).coerce(toDescriptorType: code("obj "))!
  }

  fileprivate static func every(_ kind: String, of container: Item = .null()) -> Item {
    var all = code("all ")
    return object(
      kind, "indx", Item(descriptorType: code("abso"), bytes: &all, length: 4)!, of: container)
  }

  fileprivate static func property(_ name: String, of object: Item) -> Item {
    Item.object("prop", "prop", Item(typeCode: code(name)), of: object)
  }

  fileprivate static func window(_ id: String) -> Item {
    object("cwin", "ID  ", Item(string: id))
  }

  fileprivate var items: [Item] {
    numberOfItems > 0 ? (1...numberOfItems).compactMap { atIndex($0) } : []
  }
}

extension BrowserTabs {
  struct Header {
    let photos: [URL]
    let links: [URL]
  }

  // A matching tab title is only a lead. Require a signed-in navigation
  // control and a matching headline on the actual profile before using it.
  @MainActor
  static func header(
    _ url: URL, for subject: BrowserSearch.Subject, browsers: [String],
    check: BrowserDrawing.Check
  ) async throws -> Header? {
    guard url.host == "www.linkedin.com", AXIsProcessTrusted() else { return nil }
    var attempted = Set<String>()
    while attempted.count < 5 {
      try await check()
      guard
        let match = await open(
          url, in: browsers, isProfile: true, skipping: attempted, consent: .now),
        attempted.insert(match.window).inserted
      else { break }
      if let header = try await inspect(match, url: url, subject: subject, check: check) {
        return header
      }
      emit("step", "Couldn’t verify this LinkedIn session. Checking other open windows.")
    }
    return nil
  }

  @MainActor
  private static func inspect(
    _ match: Match, url: URL, subject: BrowserSearch.Subject,
    check: BrowserDrawing.Check
  ) async throws -> Header? {
    emit(
      "step",
      match.reused
        ? "Reusing the LinkedIn profile tab" : "Opened LinkedIn in an existing browser window")
    for _ in 0..<8 {
      try await Task.sleep(for: .milliseconds(450))
      try await check()
      for owner in NSRunningApplication.runningApplications(withBundleIdentifier: match.id) {
        guard let access = try? MacAccess(owner),
          let window = access.attribute(access.root, "AXFocusedWindow"),
          CFGetTypeID(window) == AXUIElementGetTypeID()
        else { continue }
        let selected = window as! AXUIElement
        guard let title = access.attribute(selected, "AXTitle") as? String,
          title.localizedCaseInsensitiveContains(subject.name)
        else { continue }
        if let header = readHeader(selected, access: access, subject: subject, url: url) {
          return header
        }
      }
    }
    return nil
  }

  @MainActor
  private static func readHeader(
    _ window: AXUIElement, access: MacAccess,
    subject: BrowserSearch.Subject, url: URL
  ) -> Header? {
    var count = 0
    var foundName = false
    var photos: [URL] = []
    var links: [URL] = []
    var matched = false
    var signedIn = false
    var lastProfileLink = -100
    var inAbout = false
    var inActivity = false
    var headline: String?
    var page: AXUIElement?
    func visit(_ node: AXUIElement, inside: Bool) {
      guard count < 1200, headline == nil || (signedIn && matched) else { return }
      count += 1
      let role = access.attribute(node, "AXRole") as? String
      if role == "AXWebArea" {
        guard !inside, let actual = access.attribute(node, "AXURL") as? URL,
          BrowserSearch.profile(actual) == url
        else { return }
        page = node
      } else if inside && role == "AXLink", let link = access.attribute(node, "AXURL") as? URL {
        if link.host == "www.linkedin.com" && link.scheme == "https" {
          if ["/feed", "/messaging", "/mynetwork", "/notifications", url.path + "/edit/intro"]
            .contains(link.path)
          {
            signedIn = true
          }
          if BrowserSearch.profile(link) == url { lastProfileLink = count }
        }
        if inAbout, let profile = BrowserSearch.profile(link), profile.host == "github.com",
          !links.contains(profile), links.count < 2
        {
          links.append(profile)
        }
      } else if inside && headline != nil && role == "AXHeading" {
        let section = access.attribute(node, "AXTitle") as? String ?? ""
        inAbout = ["About", "Featured"].contains(section)
        inActivity = ["Activity", "Featured"].contains(section)
      } else if inside && headline == nil && role == "AXStaticText",
        let text = access.attribute(node, "AXValue") as? String, !text.isEmpty
      {
        if foundName {
          headline = text
          matched = subject.relevant(subject.name + " " + text)
        } else if text.caseInsensitiveCompare(subject.name) == .orderedSame {
          foundName = true
        }
      } else if inside && foundName && role == "AXImage",
        let alt = access.attribute(node, "AXDescription") as? String,
        let image = access.attribute(node, "AXURL") as? URL, validPhoto(image)
      {
        if image.path.contains("/profile-displayphoto-"), count - lastProfileLink <= 6,
          alt.localizedCaseInsensitiveContains(subject.name),
          !photos.contains(where: { $0.path.contains("/profile-displayphoto-") })
        {
          photos.append(image)
        } else if inActivity && image.path.contains("/feedshare-") && subject.relevant(alt),
          !photos.contains(image), photos.count < 4
        {
          photos.append(image)
        }
      }
      for child in access.attribute(node, "AXChildren") as? [AXUIElement] ?? [] {
        visit(child, inside: inside || role == "AXWebArea")
      }
    }
    visit(window, inside: false)
    if signedIn, let page, let headline,
      let actual = access.attribute(page, "AXURL") as? URL,
      BrowserSearch.profile(actual) == url,
      subject.relevant(subject.name + " " + headline)
    {
      return Header(photos: photos, links: links)
    }
    return nil
  }

  // Any address of a personal page on LinkedIn, also one with a country.
  static func isProfile(_ url: URL) -> Bool {
    guard let host = url.host()?.lowercased() else { return false }
    return (host == "linkedin.com" || host.hasSuffix(".linkedin.com"))
      && ["/in/", "/pub/"].contains(where: url.path().lowercased().hasPrefix)
  }

  static func validPhoto(_ url: URL) -> Bool {
    url.scheme == "https" && url.host == "media.licdn.com" && url.user == nil && url.password == nil
      && url.port == nil && url.path.hasPrefix("/dms/image/")
      && (url.path.contains("/profile-displayphoto-") || url.path.contains("/feedshare-"))
  }

  private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(
      _ session: URLSession, task: URLSessionTask,
      willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
      completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
      completionHandler(nil)
    }
  }

  @MainActor
  static func photo(_ url: URL) async throws -> Data? {
    guard validPhoto(url) else { return nil }
    let config = URLSessionConfiguration.ephemeral
    config.httpCookieStorage = nil
    config.urlCredentialStorage = nil
    config.timeoutIntervalForResource = 6
    let session = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
    defer { session.invalidateAndCancel() }
    let (bytes, reply) = try await session.bytes(from: url)
    guard (reply as? HTTPURLResponse)?.statusCode == 200, reply.mimeType == "image/jpeg"
    else { return nil }
    var data = Data()
    for try await byte in bytes {
      guard data.count < 4_000_000 else { return nil }
      data.append(byte)
    }
    guard let bitmap = NSBitmapImageRep(data: data), (90...2048).contains(bitmap.pixelsWide),
      (90...2048).contains(bitmap.pixelsHigh), let cg = bitmap.cgImage
    else { return nil }
    return NSBitmapImageRep(cgImage: cg).representation(using: .jpeg, properties: [:])
  }
}
