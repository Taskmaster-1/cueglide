import AppKit
import ApplicationServices

private func expect(
  _ value: Bool, _ about: @autoclosure () -> String = "", line: UInt = #line
) {
  if !value { fatalError("Page test failed on line \(line). \(about())") }
}

// Long web pages, and the browsers that have to open them up first.
@MainActor
enum PageTests {
  private typealias Node = SampleForm.Node

  static func run() async throws {
    asking()
    try engines()
    reading()
    try await clicking()
    try await scrolling()
    try await outcomes()
  }

  private static func asking() {
    // The third app doesn’t answer.
    var on: [pid_t: Bool] = [1: false, 2: true]
    var log: [String] = []
    let access = PageAccess(
      read: { pid, _ in on[pid] },
      write: { pid, key, value in
        on[pid] = value
        log.append("\(key) \(pid) \(value)")
      })
    for pid in 1...3 { access.open(pid_t(pid), .chromium, now: 100) }
    access.open(1, .chromium, now: 101)
    expect(log == ["AXEnhancedUserInterface 1 true"], "\(log)")
    expect(abs(access.wait(for: 1, now: 100.5) - (PageAccess.delay - 0.5)) < 0.001)
    expect([1, 2, 3].allSatisfy { access.wait(for: $0, now: 103) == 0 })
    expect([2, 3].allSatisfy { access.wait(for: $0, now: 100) == 0 })
    // It answers now.
    on[3] = false
    access.open(3, .electron, now: 104)
    access.pause(1)
    access.pause(2)
    expect(access.wait(for: 1, now: 104) == 0 && access.wait(for: 3, now: 104) > 2)
    access.open(1, .chromium, now: 105)
    expect(access.wait(for: 1, now: 105) > 2)
    log = []
    access.close()
    access.close()
    // What was on before stays on.
    expect(
      log.sorted() == ["AXEnhancedUserInterface 1 false", "AXManualAccessibility 3 false"],
      "\(log)")
    expect(on == [1: false, 2: true, 3: false])
  }

  private static func engines() throws {
    let files = FileManager.default
    let folder = files.temporaryDirectory.appending(path: "cueglide-pages-\(UUID().uuidString)")
    defer { try? files.removeItem(at: folder) }
    func engine(_ paths: String...) throws -> PageAccess.Engine? {
      let app = folder.appending(path: UUID().uuidString + ".app")
      for path in paths {
        try files.createDirectory(
          at: app.appending(path: "Contents/Frameworks/" + path), withIntermediateDirectories: true)
      }
      return PageAccess.engine(of: app)
    }
    let browser = "Any Framework.framework/Helpers/Any Helper (Renderer).app"
    expect(try engine(browser, "Sparkle.framework") == .chromium)
    expect(try engine("Core.framework/Helpers/Any (Renderer).app") == .chromium)
    expect(
      try engine("Electron Framework.framework/Helpers", "Any Helper (Renderer).app") == .electron)
    expect(try engine("Sparkle.framework/Helpers/Any Helper.app") == nil)
    expect(try engine() == nil)
  }

  // A page of stories under a few buttons, with a form at its end.
  private static func page(
    stories: Int = 700,
    _ prepare: (SampleForm, @escaping (String) -> Node) -> Void = { _, _ in }
  ) -> SampleForm {
    func item(_ role: String, _ name: String, _ y: CGFloat) -> Node {
      let node = Node(role, name)
      node.frame = CGRect(x: 10, y: y, width: 80, height: 20)
      return node
    }
    let top = [
      item(kAXButtonRole, "Options", 10), item(kAXButtonRole, "Sign-in", 40),
      item("AXLink", "Reviews (1,234)", 70), item(kAXButtonRole, "Reply", 100),
    ]
    let middle = (0..<stories).map { item("AXLink", "Story \($0)", 130 + CGFloat($0) * 30) }
    let end = 130 + CGFloat(stories) * 30
    let form = [
      item(kAXButtonRole, "Reply", end), item(kAXTextAreaRole, "Your comment", end + 30),
      item(kAXButtonRole, "Quote", end + 60), item(kAXButtonRole, "Quote", end + 90),
      item(kAXButtonRole, "Post comment", end + 120),
    ]
    let web = Node("AXWebArea", "News", top + middle + form)
    web.frame = CGRect(x: 0, y: 0, width: 400, height: 300)
    let app = SampleForm([Node(kAXGroupRole, "", [web])])
    app.page = web
    app.length = end + 150 - 300
    prepare(app) { name in
      (top + middle + form).first { $0.about[kAXTitleAttribute] as? String == name }!
    }
    return app
  }

  private static func reading() {
    let app = page()
    let reader = OutlineReader(
      access: app, bounds: CGRect(x: 0, y: 0, width: 800, height: 600), budget: 9)
    let window = OutlineReader.front(app)!
    let (found, isComplete, _) = reader.read(window)
    let list = Outline(app: "Sample", window: window, found: found, complete: isComplete) { $0 }
    let lines = list.text.components(separatedBy: "\n")
    expect(
      Array(lines[1...4]) == [
        "1 button “Options”", "2 button “Sign-in”", "3 link “Reviews (1,234)”", "4 button “Reply”",
      ], list.text)
    // The form at the end is more useful than hundreds of links before it.
    let away = lines.firstIndex(of: "Out of view, but you can use these too:")!
    expect(lines[away - 1].hasSuffix("“Story 5”"), lines[away - 1])
    expect(lines[away + 1].hasSuffix("field “Your comment” empty"), lines[away + 1])
    expect(lines[away + 2].hasSuffix("“Story 6”"), lines[away + 2])
    expect(!isComplete && lines.contains("There are more controls."))
    let short = page(stories: 3)
    let all = OutlineReader(access: short, bounds: .infinite, budget: 9).read(short.window.element)
    expect(all.complete && all.found.count == 12 && all.found.filter(\.isVisible).count == 10)
    expect(all.found.allSatisfy(\.onWeb))
    expect(PageAccess.hasPage(app) && PageAccess.hasPage(short))
    // Not there yet, and not there at all.
    short.page!.children = []
    expect(!PageAccess.hasPage(short) && !PageAccess.hasPage(SampleForm([])))
  }

  // What was done, or how it failed.
  private static func say(
    _ text: String, to app: SampleForm, answer: () -> Void = {}
  ) async throws -> (log: [String], failure: TaskFailure?) {
    app.log = []
    let surface = try FocusedWindow(access: app)
    surface.patience = 0.05
    do {
      try await surface.perform(Request.direct(text)!) { _ in answer() }
      return (app.log, nil)
    } catch let failure as TaskFailure { return (app.log, failure) }
  }

  private static func clicking() async throws {
    // A click that opens something. None of the 700 stories is in the way.
    let app = page { app, find in
      find("Options").action = {
        let item = Node(kAXMenuItemRole, "Archive")
        item.frame = CGRect(x: 200, y: 10, width: 80, height: 20)
        item.action = { [weak item] in item?.parent?.children.removeAll { $0 === item } }
        item.parent = app.page
        app.page!.children.append(item)
      }
      let post = find("Post comment")
      post.about[kAXEnabledAttribute] = kCFBooleanTrue
      post.action = { [weak post] in post?.about[kAXEnabledAttribute] = kCFBooleanFalse }
    }
    expect(try await say("Click Options", to: app).failure == nil)
    var (log, failure) = try await say("Click Archive", to: app)
    expect(log == ["press Archive"] && failure == nil, "\(log) \(failure?.message ?? "")")
    // Pages write names their own way. A click without an effect is still a click.
    for (phrase, name) in [
      ("Click sign in", "Sign-in"), ("Click the reviews link", "Reviews (1,234)"),
      ("Click reviews", "Reviews (1,234)"), ("Click Reply", "Reply"),
    ] {
      (log, failure) = try await say(phrase, to: app)
      expect(log == ["press \(name)"] && failure?.isUnseen == true, "\(phrase) \(log)")
    }
    for phrase in ["Click Rev", "Click Sign", "Click Story", "Click Reviews of hotels"] {
      (log, failure) = try await say(phrase, to: app)
      expect(log.isEmpty && failure?.isUnseen == false, "\(phrase) \(log)")
    }
    // Several with one name, and none of them in view.
    for phrase in ["Click Quote", "Click the second Quote button"] {
      (log, failure) = try await say(phrase, to: app)
      expect(log.isEmpty && failure?.message.contains("Several") == true, "\(phrase) \(log)")
    }
    expect(app.scrolled == 0)
    (log, failure) = try await say("Click Post comment", to: app)
    expect(log == ["show Post comment", "press Post comment"] && failure == nil, "\(log)")
    expect(app.scrolled > 20_000)
    // Now that they can be seen, the second one is a clear request.
    (log, failure) = try await say("Click the second Quote button", to: app)
    expect(log == ["press Quote"] && failure?.isUnseen == true, "\(log)")
    (log, failure) = try await say("Focus Your comment", to: app)
    expect(app.focused?.about[kAXTitleAttribute] as? String == "Your comment")
    // A page that changes between the question and the click.
    let moving = page(stories: 3)
    (log, failure) = try await say("Click Options", to: moving) {
      moving.page!.children.removeFirst()
    }
    expect(log.isEmpty && failure != nil, "\(log)")
  }

  private static func scrolling() async throws {
    let app = page(stories: 12)
    expect(try await say("Scroll down", to: app).failure == nil)
    expect(app.scrolled == 225, "\(app.scrolled)")
    expect(try await say("Scroll down", to: app).failure == nil)
    var failure = try await say("Scroll down", to: app).failure
    expect(failure?.isOutcome == true && failure?.message.contains("the end") == true)
    expect(try await say("Scroll up", to: app).failure == nil)
    // Nothing to go by. The wheel was turned all the same.
    let blank = page(stories: 0)
    blank.page!.children = []
    failure = try await say("Scroll up", to: blank).failure
    expect(blank.log == ["scroll"] && failure?.isUnseen == true && failure?.isOutcome == false)
  }

  // An end of the page settles a request only if nothing else was asked for.
  private static func outcomes() async throws {
    var end = TaskFailure("Already there.")
    end.isOutcome = true
    for (text, failing, isSettled) in [
      ("Scroll down", 0, true), ("Scroll down then click Save", 0, false),
      ("Click Save then scroll down", 1, true),
    ] {
      var step = -1
      do {
        try await ComputerTask.parse(text).execute(advance: {}, review: { _ in }) { _, _ in
          step += 1
          if step == failing { throw end }
        }
        expect(false, text)
      } catch let failure as TaskFailure { expect(failure.isOutcome == isSettled, text) }
    }
  }
}
