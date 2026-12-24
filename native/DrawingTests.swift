import AppKit

// A drawing from request to file, on a pretend page with scripted plans. No
// browser, network, microphone or LinkedIn.
private func expect(
  _ value: Bool, _ about: @autoclosure () -> String = "", line: UInt = #line
) {
  if !value { fatalError("Drawing test failed on line \(line). \(about())") }
}

@MainActor
private final class PretendPage: DrawingPage {
  let personalBrowsers = ["com.brave.Browser"]
  var log: [String] = []
  var visited: [URL] = []
  var tool = "Pencil"
  var origin = CGPoint(x: 100, y: 80)
  var size = CGSize(width: 400, height: 300)
  var marks: [[CGPoint]] = []
  var touched = 0
  var isClosed = false
  // Runs while a stroke is under way.
  var midway: ((Int) -> Void)?
  var results: [AgentJSON] = []
  var photos: [AgentJSON] = []

  var interrupted: Bool { touched > 0 }
  func settled() { touched = max(0, touched - 1) }
  func show() {}
  func close() { isClosed = true }
  func pause(_ milliseconds: Int) async throws { await Task.yield() }
  func prepare(_ url: URL) { prepared.append(url) }
  var prepared: [URL] = []
  func navigate(_ url: URL) async throws {
    expect(BrowserSession.allowed(url), url.absoluteString)
    visited.append(url)
  }
  func check() throws {}

  func read(_ expression: String) throws -> AgentJSON {
    if expression.contains("b_algo") { return ["rows": results] }
    if expression.contains("items") { return ["items": photos] }
    if expression.contains("scrollIntoView") { return ["ok": true] }
    if expression.contains("aria-checked=true") {
      guard expression.contains("title=\"\(tool)\"") else { return [:] }
      return ["x": origin.x, "y": origin.y, "w": size.width, "h": size.height]
    }
    pointing = expression.contains("title=\"Ink pen\"") ? "Ink pen" : "Pencil"
    return ["x": CGFloat(10), "y": CGFloat(10), "w": CGFloat(30), "h": CGFloat(30)]
  }
  private var pointing = ""
  func click(_ point: CGPoint) throws {
    tool = pointing
    log.append("select \(tool)")
  }

  func drag(_ path: [CGPoint], step: CGFloat, keepGoing: () -> Bool) async throws -> Bool {
    marks.append(path.map { CGPoint(x: $0.x - origin.x, y: $0.y - origin.y) })
    log.append("stroke")
    midway?(marks.count)
    return keepGoing()
  }

  func snapshot(_ area: CGRect, png: Bool, isPhoto: Bool) throws -> Data {
    let image = NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height),
      bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
      colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: image)
    NSColor.white.setFill()
    CGRect(origin: .zero, size: size).fill()
    NSColor.black.setStroke()
    for mark in marks {
      let line = NSBezierPath()
      line.lineWidth = 4
      for (index, point) in mark.enumerated() {
        if index == 0 { line.move(to: point) } else { line.line(to: point) }
      }
      line.stroke()
    }
    NSGraphicsContext.restoreGraphicsState()
    return image.representation(using: png ? .png : .jpeg, properties: [:])!
  }
}

@MainActor
private final class Easel {
  typealias Step = BrowserDrawing.Step
  let page = PretendPage()
  let inbox = Inbox()
  var events: [String] = []
  // What the user answers to each question, and what the model plans.
  var answers: [String] = []
  var plans: [[Step]] = []
  var asked: [String] = []
  var visits: [URL] = []
  var header: BrowserTabs.Header?
  var thinking: ((Int) -> Void)?
  // What the photo consists of, and how large the face in it is.
  var lines: [[CGPoint]] = []
  var face: () -> CGFloat? = { 0.4 }
  let folder = FileManager.default.temporaryDirectory.appending(
    path: "cueglide-drawing-\(UUID().uuidString)")
  private(set) lazy var ears = Ears(
    inbox: inbox, emit: { [unowned self] in heard($0, $1) }, playing: { false })

  private func heard(_ type: String, _ text: String) {
    events.append("\(type) \(text)")
    if type == "review", !answers.isEmpty { inbox.push(answers.removeFirst()) }
  }

  var files: [URL] {
    (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil))
      ?? []
  }
  var questions: [String] { events.filter { $0.hasPrefix("review") } }

  func run(_ request: String, rounds: Int = 8) async throws -> BrowserDrawing.Outcome {
    let setting = BrowserDrawing.Setting(
      plan: { [unowned self] text, _ in
        asked.append(text)
        thinking?(asked.count)
        guard !plans.isEmpty else { throw TaskFailure("The provider disconnected.") }
        return plans.removeFirst()
      },
      open: { [unowned self] in page },
      approve: { [unowned self] in try await ears.approve($0) },
      visit: { [unowned self] url, _, _, _ in
        visits.append(url)
        return header
      },
      emit: { [unowned self] in heard($0, $1) }, face: { [unowned self] _ in face() },
      trace: { [lines] _ in lines }, folder: folder, rounds: rounds)
    defer { expect(page.isClosed || page.log.isEmpty) }
    return try await BrowserDrawing(setting, ears: ears).run(request)
  }

  func answer(_ request: String, rounds: Int = 8, line: UInt = #line) async throws -> String {
    guard case .answer(let text) = try await run(request, rounds: rounds) else {
      expect(false, "No answer to “\(request)”", line: line)
      return ""
    }
    return text
  }

  func failure(_ request: String, line: UInt = #line) async -> String {
    do { _ = try await run(request) } catch let failure as TaskFailure {
      return failure.message
    } catch { return "\(error)" }
    expect(false, "“\(request)” went through", line: line)
    return ""
  }

  static func step(_ action: String, _ text: String = "") -> Step {
    Step(action: action, text: text, x: 0, y: 0, dy: 0)
  }
  static func stroke(_ y: Int) -> Step {
    Step(action: "drag", text: "300,\(y)", x: 20, y: y, dy: 0)
  }
  static let done = [step("finish", "Done")]
}

@MainActor
enum DrawingTests {
  static func run() async throws {
    routing()
    try subjects()
    try await interruptions()
    try await endings()
    try await changes()
    try await photos()
    try await visits()
    try await handingOver()
    try await cleaning()
  }

  private static func routing() {
    let apps: Set = ["freeform", "figma", "sketch", "safari", "notes", "pencil"]
    func matches(_ text: String) -> Bool {
      BrowserDrawing.matches(text) { apps.contains($0) }
    }
    for text in [
      "Draw mountains with a pencil on a website",
      "Find a real photo of Albert Einstein and draw a portrait using an ink pen",
      "Find a photo of Alex Lee who works at Acme and draw a sketch with a pen",
      "Look up a picture of Ada Lovelace, then sketch her",
      "Please search for a photo of Marie Curie and make a pencil drawing",
      "Draw Albert Einstein from a real photo", "Sketch a cat online",
      "Can you draw a house in the browser?", "Go to a drawing website and draw a boat",
      "Use a website to draw a cat", "Draw a tree in Chrome", "Draw a bridge in Sketchpad",
    ] {
      expect(matches(text), text)
    }
    for text in [
      "Find the results of the Champions League draw", "Draw a picture of a cat in Freeform",
      "Draw a box in Figma with the pen tool", "Search for the Sketch app and download it",
      "Open Sketch and find the picture of the logo", "Draw a picture of a cat",
      "Make a sketch of the Mona Lisa", "Look up how to draw up a will",
      "Find the sketch I sent to Priya yesterday", "Draw a line under the title with a pen",
      "Open the photo of Sam and draw a circle around the dog",
      "Look at the picture and draw a box around the dog",
      "Find a picture of a cat online and draw a hat on it",
      "Find the photo on my desktop and draw it", "Draw a box on the website",
      "Find a photo of Albert Einstein and draw him in Freeform",
      "Find a photo of Albert Einstein and draw him on the canvas",
      "Draw a circle in the browser window", "Draw a cat in Safari", "Draw a cat with Notes",
      "Search the web for a picture of the prize draw", "Find images of sunsets and draw up a list",
      "Draw a diagram of the way from the browser to the server", "Draw this on a website",
      "How do I sketch online?", "Don't draw on a website", "Type draw a cat on a website",
      "Open Sample, draw this photo on the paper and attach it", "",
    ] {
      expect(!matches(text), text)
    }
    for (text, wants) in [
      ("Draw mountains with a pencil on a website", false),
      ("Draw a person on a website", false), ("Sketch a portrait of a king online", false),
      ("Find a photo of Ana Lopez and draw her on a website", true),
      ("Draw Ana Lopez online, based on a photo", true),
    ] {
      expect(BrowserDrawing.needsPhoto(text) == wants, text)
    }
  }

  private static func subjects() throws {
    for (text, request) in [
      ("Albert Einstein|", "Find a photo of Albert Einstein looking at the camera and draw it"),
      ("Ada Lovelace|", "Find a picture of Ada Lovelace at her desk and draw it"),
      ("Ada Lovelace|", "Find a picture of Ada Lovelace and draw her at night"),
      ("Alex Lee|Acme", "Find a photo of Alex Lee at Acme and draw it"),
    ] {
      expect((try? BrowserSearch.Subject(text, request: request)) != nil, request)
    }
    // Without the employer it could find someone else with the same name.
    for request in [
      "Find a photo of Alex Lee at Acme and draw it",
      "Find a photo of Alex Lee who works for Acme and draw it",
      "Find a photo of Alex Lee, an engineer at Acme, and draw it",
    ] {
      expect((try? BrowserSearch.Subject("Alex Lee|", request: request)) == nil, request)
    }
  }

  private static func interruptions() async throws {
    // Coughs while it plans and while it draws. They cost no stroke.
    let noisy = Easel()
    noisy.plans = [[Easel.stroke(40), Easel.stroke(80)], [Easel.stroke(120)], Easel.done]
    noisy.thinking = { [unowned noisy] _ in
      noisy.inbox.push("hold")
      noisy.inbox.push("resume")
    }
    noisy.page.midway = { [unowned noisy] _ in
      noisy.inbox.push("hold")
      Task { noisy.inbox.push("resume") }
    }
    let answer = try await noisy.answer("Draw hills on a website")
    expect(answer.hasPrefix("Drew 3 strokes with Pencil.") && noisy.page.marks.count == 3, answer)
    expect(noisy.asked.count == 3 && noisy.files.count == 1)
    expect(noisy.page.marks[1] == [CGPoint(x: 20.5, y: 80.5), CGPoint(x: 300.5, y: 80.5)])

    // A click in that window lets go of the pencil. Then it looks again, also
    // when the page was scrolled in the meantime.
    let shared = Easel()
    shared.plans = [[Easel.stroke(40), Easel.stroke(80)], [Easel.stroke(120)], Easel.done]
    shared.page.midway = { [unowned shared] count in
      guard count == 1 else { return }
      shared.page.touched = 2
      shared.page.origin.y += 30
    }
    let after = try await shared.answer("Draw hills on a website")
    expect(after.hasPrefix("Drew 2 strokes") && shared.asked.count == 3, after)
    expect(shared.events.contains("step Paused while you use this window"))
    expect(shared.page.marks[1][0] == CGPoint(x: 20.5, y: 120.5))
  }

  private static func endings() async throws {
    // Each round is on disk before the next plan, in case the panel ends it.
    let stopped = Easel()
    var sizes: [Int] = []
    stopped.plans = [[Easel.stroke(40)], [Easel.stroke(80)], Easel.done]
    stopped.thinking = { [unowned stopped] _ in
      sizes.append(stopped.files.first.flatMap { try? Data(contentsOf: $0).count } ?? 0)
    }
    _ = try await stopped.answer("Draw hills on a website")
    expect(sizes.count == 3 && sizes[0] == 0 && sizes[1] > 0 && sizes[2] > sizes[1], "\(sizes)")

    // The limit, a lost provider and a page that changed keep what is there.
    let slow = Easel()
    slow.plans = [[Easel.stroke(40)], [Easel.stroke(80)]]
    let answer = try await slow.answer("Draw hills on a website", rounds: 2)
    expect(
      answer.contains("stopped after 2 strokes")
        && answer.contains(slow.files[0].lastPathComponent), answer)
    let lost = Easel()
    lost.plans = [[Easel.stroke(40)]]
    let message = await lost.failure("Draw hills on a website")
    expect(message.hasPrefix("The provider disconnected. What was drawn so far is in"), message)
    expect(lost.files.count == 1)
    let resized = Easel()
    resized.plans = [[Easel.stroke(40)], [Easel.stroke(80)]]
    resized.page.midway = { [unowned resized] _ in resized.page.size.width = 380 }
    let change = await resized.failure("Draw hills on a website")
    expect(change.hasPrefix("The canvas changed size. What was drawn so far is in"), change)
    // Also strokes from a round that was cut short.
    let halfway = Easel()
    halfway.plans = [[Easel.stroke(40), Easel.stroke(80)]]
    halfway.page.midway = { [unowned halfway] _ in halfway.page.tool = "Eraser" }
    expect(await halfway.failure("Draw hills on a website").contains("What was drawn so far"))
    expect(halfway.page.marks.count == 1 && halfway.files.count == 1)
    // Nothing was drawn, so there is nothing to keep.
    let early = Easel()
    expect(await early.failure("Draw hills on a website") == "The provider disconnected.")
    expect(early.files.isEmpty)
  }

  private static func changes() async throws {
    // New words reach the next plan, and one that is out of date is not drawn.
    let changed = Easel()
    changed.plans = [
      [Easel.stroke(40)], [Easel.stroke(80)], [Easel.stroke(120), Easel.stroke(160)], Easel.done,
    ]
    changed.thinking = { [unowned changed] count in
      if count == 2 { changed.inbox.push("say\tActually, use a pen and add a moon") }
    }
    let answer = try await changed.answer("Draw hills on a website with a pencil")
    expect(answer.hasPrefix("Drew 3 strokes with Ink pen."), answer)
    expect(!changed.asked[1].contains("moon") && changed.asked[2].contains("add a moon"))
    expect(changed.page.marks.map { Int($0[0].y) } == [40, 120, 160])
    expect(changed.page.log == ["select Pencil", "stroke", "select Ink pen", "stroke", "stroke"])

    // Between two strokes of one plan, too.
    let midway = Easel()
    midway.plans = [[Easel.stroke(40), Easel.stroke(80)], [Easel.stroke(120)], Easel.done]
    midway.page.midway = { [unowned midway] count in
      if count == 1 { midway.inbox.push("say\tMake it bigger") }
    }
    _ = try await midway.answer("Draw hills on a website")
    expect(midway.page.marks.map { Int($0[0].y) } == [40, 120])
    expect(midway.asked[1].contains("Make it bigger"))

    // Something else entirely goes to the agent that sees the screen.
    let other = Easel()
    other.plans = [[Easel.stroke(40)], [Easel.stroke(80)], [Easel.step("skip")]]
    other.thinking = { [unowned other] count in
      if count == 2 { other.inbox.push("say\tActually, open my mail") }
    }
    guard case .elsewhere(let said, let note) = try await other.run("Draw hills on a website")
    else {
      return expect(false)
    }
    expect(said == ["Draw hills on a website", "Actually, open my mail"])
    expect(
      note?.contains("after 1 stroke.") == true
        && note?.contains(other.files[0].lastPathComponent) == true)
    // It can't give up on its own.
    let lazy = Easel()
    lazy.plans = [[Easel.step("skip")], [Easel.stroke(40)], Easel.done]
    expect(try await lazy.answer("Draw hills on a website").hasPrefix("Drew 1 stroke with"))

    // No person to look for. The other agent can find pictures of anything.
    let cat = Easel()
    cat.plans = [[Easel.step("skip")]]
    guard case .elsewhere(let words, nil) = try await cat.run("Find a photo of a cat and draw it")
    else { return expect(false) }
    expect(words == ["Find a photo of a cat and draw it"] && cat.page.visited.isEmpty)
  }

  // A photo has its lines already, so nobody has to think them up.
  private static func photos() async throws {
    let request = "Find a photo of Ada Lovelace and draw it with a pencil"
    func easel(_ count: Int = 150) -> Easel {
      let easel = Easel()
      easel.plans = [
        [Easel.step("subject", "Ada Lovelace|")], [Easel.step("photo", "Named there")],
      ]
      easel.page.photos = [
        [
          "caption": "Ada Lovelace, photograph", "source": "https://example.org/ada",
          "x": CGFloat(10), "y": CGFloat(10), "w": CGFloat(200), "h": CGFloat(100),
        ]
      ]
      easel.lines = (0..<count).map { line in
        [0, 1].map { CGPoint(x: $0, y: CGFloat(line) / CGFloat(count - 1)) }
      }
      return easel
    }
    let whole = easel()
    let answer = try await whole.answer(request)
    expect(answer.hasPrefix("Drew 150 strokes with Pencil. Reference from example.org."), answer)
    // Two questions about the photo and none about the drawing.
    expect(whole.asked.count == 2 && whole.files.count == 1 && whole.page.marks.count == 150)
    // As large as it fits on the paper of 400 by 300, in the shape of the photo.
    expect(whole.page.marks[0] == [CGPoint(x: 8, y: 6), CGPoint(x: 392, y: 6)])
    expect(whole.page.marks[149] == [CGPoint(x: 8, y: 294), CGPoint(x: 392, y: 294)])
    expect(whole.events.contains("step Drawing with Pencil · line 61 of 150"))

    // Words in the middle go to the model, which can let the rest be drawn.
    for last in [60, 70] {
      let changed = easel()
      changed.page.midway = { [unowned changed] count in
        if count == last { changed.inbox.push("say\tUse the pen for the rest") }
      }
      changed.plans += [[Easel.step("photo")]]
      let mixed = try await changed.answer(request)
      expect(mixed.hasPrefix("Drew 150 strokes with Ink pen.") && changed.asked.count == 3, mixed)
      expect(changed.asked[2].contains("\(150 - last) of 150 lines are left"), changed.asked[2])
      let pencil = changed.page.log.prefix { $0 != "select Ink pen" }
      expect(pencil.filter { $0 == "stroke" }.count == last)
    }
    // Or go on by itself, or stop there.
    let own = easel()
    own.page.midway = { [unowned own] count in
      if count == 20 { own.inbox.push("say\tThat’s enough, just add a hat") }
    }
    own.plans += [[Easel.stroke(40)], Easel.done]
    expect(try await own.answer(request).hasPrefix("Drew 21 strokes") && own.asked.count == 4)

    // The best photo comes first: one face, not a small one, and no name of an
    // agency across it. The page to draw on loads meanwhile.
    let several = easel()
    several.page.photos = ["www.alamy.com", "small.example", "group.example", "good.example"].map {
      host in
      var photo = several.page.photos[0]
      photo["source"] = "https://\(host)/ada"
      return photo
    }
    var faces: [CGFloat?] = [0.4, 0.1, nil, 0.4]
    several.face = { faces.removeFirst() }
    several.plans = [several.plans[0], [Easel.step("skip")], several.plans[1]]
    let chosen = try await several.answer(request)
    expect(chosen.contains("Reference from www.alamy.com."), chosen)
    expect(several.asked[1].contains("good.example") && several.asked[2].contains("alamy"))
    expect(several.page.prepared == several.page.visited.suffix(1), "\(several.page.prepared)")
    let plain = Easel()
    plain.plans = [[Easel.stroke(40)], Easel.done]
    _ = try await plain.answer("Draw hills on a website")
    expect(plain.page.prepared.isEmpty)

    // The user touches the window while the very first line is drawn.
    let early = easel()
    early.page.midway = { [unowned early] count in
      if count == 1 { early.page.touched = 2 }
    }
    let begun = try await early.answer(request)
    expect(begun.hasPrefix("Drew 150 strokes") && early.page.marks.count == 151, begun)

    // A cough costs nothing. A line that was cut short is drawn again.
    let shared = easel()
    shared.page.midway = { [unowned shared] count in
      if count == 30 {
        shared.inbox.push("hold")
        Task { shared.inbox.push("resume") }
      }
      if count == 65 { shared.page.touched = 2 }
    }
    let after = try await shared.answer(request)
    expect(after.hasPrefix("Drew 150 strokes") && shared.page.marks.count == 151, after)
    expect(shared.asked.count == 2 && shared.page.marks[64] == shared.page.marks[65])

    // Without any lines the model draws it, as before.
    let none = easel()
    none.lines = []
    none.plans += [[Easel.stroke(40)], Easel.done]
    expect(try await none.answer(request).hasPrefix("Drew 1 stroke with") && none.asked.count == 4)
  }

  private static func visits() async throws {
    let request = "Find a photo of Alex Lee who works at Acme and draw it"
    let profile = "https://www.linkedin.com/in/alex-lee"
    func easel(_ answer: String, _ plans: [[Easel.Step]] = []) -> Easel {
      let easel = Easel()
      easel.answers = [answer]
      easel.plans = [[Easel.step("subject", "Alex Lee|Acme")]] + plans
      easel.page.results = [["text": "Alex Lee - Engineer at Acme", "url": profile]]
      return easel
    }
    // Nothing opens before the user agrees, and the question names the page.
    let agreed = easel("confirm")
    let missing = await agreed.failure(request)
    expect(agreed.questions.count == 1 && agreed.questions[0].contains(profile))
    expect(agreed.questions[0].contains("may see your visit"))
    expect(
      agreed.visits.map(\.absoluteString) == [profile] && missing.contains("LinkedIn"), missing)
    // A no leaves LinkedIn out, and the search goes on with the other sites.
    for reply in ["reply\tno", "reply\tNo, skip LinkedIn", "reply\tdon't open it"] {
      let refused = easel(reply)
      let message = await refused.failure(request)
      expect(message.hasPrefix("I couldn’t verify a matching photograph of Alex Lee."), message)
      expect(refused.visits.isEmpty && refused.questions.count == 1 && refused.asked.count == 1)
      expect(refused.page.visited.contains { $0.path == "/images/search" })
      expect(refused.ears.quiet)
    }
    // Other words start the search again. LinkedIn stays out of it.
    let changed = easel(
      "reply\tNo, find Sam Roe who works at Acme", [[Easel.step("subject", "Sam Roe|Acme")]])
    changed.page.results.append([
      "text": "Sam Roe - Designer at Acme", "url": "https://www.linkedin.com/in/sam-roe",
    ])
    let other = await changed.failure(request)
    expect(other.contains("Sam Roe") && changed.visits.isEmpty, other)
    expect(changed.questions.count == 1 && changed.asked[1].contains("find Sam Roe"))

    for (address, isProfile) in [
      (profile, true), ("https://in.linkedin.com/in/alex-lee?x=1", true),
      ("https://linkedin.com/in/alex", true), ("https://www.linkedin.com/feed/", false),
      ("https://notlinkedin.com/in/alex", false), ("https://example.org/in/alex", false),
    ] {
      expect(BrowserTabs.isProfile(URL(string: address)!) == isProfile, address)
    }
  }

  // Claude Code waits for the result of its last step. Whoever goes on with
  // the request has to answer in the same conversation.
  private static func handingOver() async throws {
    let (steps, results) = (Pipe(), Pipe())
    let claude = AgentPipe(results.fileHandleForReading, steps.fileHandleForWriting)
    func plan(_ action: String) throws {
      try claude.send(["steps": [["action": action, "text": "", "x": 0, "y": 0, "dy": 0]]])
    }
    ClaudeBridge.leave(AgentPipe(steps.fileHandleForReading, results.fileHandleForWriting))
    let drawing = ProviderSession(.drawing)
    try plan("skip")
    _ = try await drawing.turn(
      .claude, text: "Whose photo is it?", image: nil, stopper: Stopper())
    expect(ClaudeBridge.take() == nil)
    await drawing.handOver()
    try plan("wait")
    _ = try await ProviderSession().turn(
      .claude, text: "Here is the screen.", image: nil, stopper: Stopper())
    for text in ["Whose photo is it?", "Here is the screen."] {
      let content = try claude.read()["content"] as? [AgentJSON]
      expect(content?.first?["text"] as? String == text, text)
    }
  }

  // The profile folder goes away with the browser, whoever closes it.
  private static func cleaning() async throws {
    let files = FileManager.default
    let folder = files.temporaryDirectory.appending(path: "cueglide-tidy-\(UUID().uuidString)")
    try files.createDirectory(at: folder, withIntermediateDirectories: true)
    try Data("page".utf8).write(to: folder.appending(path: "Cache"))
    let browser = Process()
    browser.executableURL = URL(filePath: "/bin/sleep")
    browser.arguments = ["30"]
    try browser.run()
    try BrowserSession.tidy(folder, after: browser.processIdentifier)
    try await Task.sleep(for: .milliseconds(700))
    expect(files.fileExists(atPath: folder.path))
    browser.terminate()
    for _ in 0..<60 where files.fileExists(atPath: folder.path) {
      try await Task.sleep(for: .milliseconds(50))
    }
    expect(!files.fileExists(atPath: folder.path))
  }
}
