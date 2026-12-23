import AppKit
import Carbon
import JavaScriptCore
import Network

// No screen capture, input events, permission prompts, keychain access or
// outside connections here. The desktop and the model are both pretend.
@MainActor
private final class PretendDesktop: ScreenDesktop {
  var setting = "App in front: Sample."
  let layout = KeyLayout([
    "a": (0, false), "l": (37, false), "v": (9, false), "q": (12, false), "d": (2, false),
    "+": (24, true),
  ])
  var activity = UserInput.Activity.none
  var acted = true
  var target = ScreenTarget(label: "Options", role: "AXButton", app: "Sample")
  var focused = ScreenFocus(app: "Sample", bundle: "com.example.sample", role: "AXTextField")
  var isCovered = false
  var window: DragWindow? = DragWindow(id: 1, frame: CGRect(x: 0, y: 0, width: 2000, height: 1200))
  func dragWindow(_ path: [CGPoint], in picture: ScreenPicture) -> DragWindow? {
    isCovered ? nil : window
  }
  var shifts = 0
  var log: [String] = []
  var pictures = 0
  var closed = 0
  var problem: String?
  var pace = Duration.zero
  // Lets a test speak or change the screen at an exact moment.
  var during: (ScreenAction) -> Void = { _ in }
  var asked: () -> Void = {}
  var at: (CGPoint) -> ScreenTarget? = { _ in nil }

  func settled() { activity = .none }
  func rest() async throws -> Bool {
    log.append("rest")
    activity = .none
    return acted
  }
  func look() async throws -> ScreenPicture {
    pictures += 1
    return ScreenPicture(
      jpeg: Data("picture \(pictures)".utf8), size: CGSize(width: 1000, height: 600),
      display: CGRect(x: 0, y: 0, width: 2000, height: 1200))
  }
  func settle(_ pace: ScreenPace) async throws {}
  func shifted(_ pixel: CGPoint) -> Bool {
    shifts -= 1
    return shifts >= 0
  }
  func covered(_ pixel: CGPoint, in picture: ScreenPicture) -> Bool { isCovered }
  func target(_ pixel: CGPoint, in picture: ScreenPicture) async -> ScreenTarget {
    asked()
    return at(pixel) ?? target
  }
  func focus() -> ScreenFocus { focused }
  func perform(
    _ action: ScreenAction, in picture: ScreenPicture, keepGoing: @escaping () -> Bool
  ) async throws {
    if let problem { throw TaskFailure(problem) }
    during(action)
    if pace > .zero { try await Task.sleep(for: pace) }
    switch action {
    case .click(_, let at, _): log.append("click \(Int(at.x)),\(Int(at.y))")
    case .type(let text): log.append("type \(text)")
    case .press(let keys): log.append("press " + keys.joined(separator: "+"))
    default: log.append("\(action)".components(separatedBy: "(")[0])
    }
  }
  func openApp(_ name: String) async throws {
    guard name != "Missing" else { throw TaskFailure("No exact app match.") }
    log.append("open \(name)")
  }
  func openPage(_ url: URL?) async throws { log.append("open \(url?.absoluteString ?? "nothing")") }
  func close() async { closed += 1 }
}

@MainActor
private final class PretendModel: ScreenModel {
  var reviewsActions = false
  var turns: [() throws -> ScreenReply] = []
  var inputs: [[[String: Any]]] = []
  var closed = 0
  func warm() {}
  func close() { closed += 1 }
  func respond(_ input: [[String: Any]]) async throws -> ScreenReply {
    inputs.append(input)
    return try turns.removeFirst()()
  }

  // Everything the model was told on one turn, without the pictures.
  func told(_ turn: Int) -> String {
    inputs[turn].map { item in
      let parts = item["content"] as? [[String: Any]] ?? item["output"] as? [[String: Any]] ?? []
      let text = parts.compactMap { $0["text"] as? String }.joined(separator: " ")
      let plain = item["content"] as? String ?? item["output"] as? String ?? ""
      return "\(item["role"] ?? item["type"] ?? ""): \(text)\(plain)"
    }.joined(separator: "\n")
  }
}

@MainActor
private final class Stage {
  let desktop = PretendDesktop()
  let model = PretendModel()
  let inbox = Inbox()
  var events: [String] = []
  var playing = false
  // What the user answers when a question appears.
  var answers: [String] = []
  private(set) lazy var ears = Ears(
    inbox: inbox, emit: { [unowned self] in heard($0, $1) }, playing: { [unowned self] in playing })
  private(set) lazy var agent = ScreenAgent(
    desktop: desktop, model: model, ears: ears, emit: { [unowned self] in heard($0, $1) },
    limits: .init(turns: 6, seconds: 30))

  private func heard(_ type: String, _ text: String) {
    events.append(text.isEmpty ? type : "\(type) \(text)")
    if type == "review", !answers.isEmpty { inbox.push(answers.removeFirst()) }
  }

  func plan(_ replies: () throws -> ScreenReply...) { model.turns = replies }
  func run(_ words: String = "do it all") async throws -> String { try await agent.run(words) }
  var reviews: [String] {
    events.filter { $0.hasPrefix("review ") }.map { String($0.dropFirst(7)) }
  }
}

private func steps(_ actions: ScreenAction?..., checks: [[String: Any]] = []) -> ScreenReply {
  ScreenReply(calls: [.computer(id: "call", actions: actions, checks: checks)])
}
private func tool(_ name: String, _ arguments: [String: Any]) -> ScreenReply {
  ScreenReply(calls: [.tool(id: "tool", name: name, arguments: arguments)])
}
private func words(_ text: String) -> ScreenReply { ScreenReply(text: text) }
private let button = ScreenAction.click(.left, CGPoint(x: 10, y: 20), [])
private func expect(
  _ value: Bool, _ about: @autoclosure () -> String = "", line: UInt = #line
) {
  if !value { fatalError("Screen test failed on line \(line). \(about())") }
}

@MainActor
enum ScreenTests {
  // Explicit opt-in only. No display capture, microphone, or desktop actions.
  static func probe(_ provider: ScreenProvider) async throws {
    let model = try SubscriptionModel(provider)
    let image = NSImage(size: NSSize(width: 400, height: 150), flipped: false) { rect in
      NSColor.white.setFill()
      rect.fill()
      ("LIME 472" as NSString).draw(
        at: NSPoint(x: 35, y: 40),
        withAttributes: [
          .font: NSFont.systemFont(ofSize: 62), .foregroundColor: NSColor.black,
        ])
      return true
    }
    guard let bitmap = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
      throw TaskFailure("Couldn’t render the test card.")
    }
    let url = "data:image/jpeg;base64," + (try Pixels.jpeg(bitmap)).base64EncodedString()
    let first = try await model.respond([
      [
        "role": "user",
        "content": [
          [
            "type": "input_text",
            "text":
              "Test only. Read the card. Propose a type action with only the exact text on the card. No input will be posted.",
          ],
          ["type": "input_image", "image_url": url],
        ],
      ]
    ])
    guard case .computer(_, let actions, _)? = first.calls.first,
      actions == [.type("LIME 472")]
    else { throw TaskFailure("Unexpected response to card.") }
    let second = try await model.respond([
      [
        "role": "user",
        "content": [
          [
            "type": "input_text",
            "text": "Simulation complete. Finish with the same card text as your entire answer.",
          ]
        ],
      ]
    ])
    guard second.calls.isEmpty, second.text == "LIME 472" else {
      throw TaskFailure("Unexpected follow-up.")
    }
    print("Passed synthetic image, action and follow-up for " + provider.title)
  }

  static func run() async throws {
    actions()
    try chords()
    risks()
    pictures()
    try await input()
    try await tasks()
    try await speech()
    try await approvals()
    try await safety()
    try await recovery()
    try await listening()
    routing()
    try await subscriptions()
    try await batches()
    try await strokes()
    try await browserDrawing()
    try await connection()
  }

  private static func actions() {
    func read(_ item: [String: Any]) -> ScreenAction? { ScreenAction(item) }
    let at = CGPoint(x: 4, y: 5)
    expect(read(["type": "click", "x": 4, "y": 5]) == .click(.left, at, []))
    expect(
      read(["type": "click", "button": "right", "x": 4, "y": 5, "keys": ["SHIFT"]])
        == .click(.right, at, ["SHIFT"]))
    expect(read(["type": "click", "button": "sixth", "x": 4, "y": 5]) == nil)
    expect(read(["type": "click", "x": 4]) == nil)
    expect(read(["type": "click", "x": Double.nan, "y": 1]) == nil)
    expect(
      read(["type": "drag", "path": [["x": 4, "y": 5], ["x": 4.0, "y": 5.0]]])
        == .drag([at, at], []))
    expect(read(["type": "drag", "path": [["x": 4, "y": 5]]]) == nil)
    expect(read(["type": "scroll", "x": 4, "y": 5, "scroll_y": 30]) == .scroll(at, 0, 30, []))
    expect(read(["type": "keypress", "keys": ["ENTER"]]) == .press(["ENTER"]))
    expect(read(["type": "keypress", "keys": [String]()]) == nil)
    expect(read(["type": "type", "text": "hi"]) == .type("hi"))
    expect(read(["type": "screenshot"]) == .look && read(["type": "wait"]) == .wait)
    expect(read(["type": "run_shell", "text": "ls"]) == nil)
  }

  private static func chords() throws {
    let layout = PretendDesktop().layout
    func chord(_ keys: String...) -> Chord? { Chord(keys, layout: layout) }
    expect(chord("CMD", "L") == chord("CMD+L") && chord("cmd", "l")?.keys == [.code(37)])
    expect(chord("CMD", "L")?.flags == .maskCommand && chord("CMD", "L")?.letters == ["l"])
    expect(chord("CTRL", "SHIFT", "TAB")?.flags == [.maskControl, .maskShift])
    expect(chord("CMD", "+")?.flags == [.maskCommand, .maskShift])
    expect(chord("ENTER")?.contains(kVK_Return) == true)
    expect(chord("PAGE_DOWN")?.contains(kVK_PageDown) == true)
    expect(chord("CMD", "DELETE")?.contains(kVK_Delete) == true)
    expect(chord("DELETE")?.contains(kVK_ForwardDelete) == true)
    expect(chord("é")?.keys == [.text("é")])
    expect(chord("CMD", "é") == nil && chord("HYPER") == nil && chord("CMD") == nil)
    // The real keyboard has every letter somewhere, whatever the layout.
    let real = KeyLayout()
    expect("abcdefghijklmnopqrstuvwxyz".allSatisfy { real.find($0) != nil })
  }

  private static func risks() {
    let risky: [(String, Risk)] = [
      ("Send", .send), ("Send Now", .send), ("Post", .send), ("Submit application", .send),
      ("Delete", .delete), ("Yes, delete it", .delete), ("Don’t Save", .delete),
      ("Move to Trash", .delete), ("Buy now", .pay), ("Place your order", .pay),
      ("Pay $42.10", .pay), ("Confirm and pay", .pay), ("Install", .install), ("Allow", .access),
      ("Unsubscribe", .send), ("Confirm", .commit), ("Start free trial", .pay),
    ]
    for (label, risk) in risky { expect(Risk.label(label) == risk, label) }
    for label in [
      "", "Save", "Open", "Cancel", "Search", "Next", "Reply", "Order history",
      "Accept all cookies",
      "Allow all", "Sort by", "Payment details", "Posts", "Sender", "Add to cart",
      "How we removed the most common causes of delay",
    ] { expect(Risk.label(label) == nil, label) }

    let layout = PretendDesktop().layout
    func press(_ keys: [String], _ focus: ScreenFocus) -> Risk? {
      Risk.press(Chord(keys, layout: layout)!, focus: focus)?.risk
    }
    let chat = ScreenFocus(bundle: "com.tinyspeck.slackmacgap", role: "AXTextArea")
    let page = ScreenFocus(bundle: "com.apple.Safari", role: "AXTextArea", height: 40)
    var mail = page
    mail.height = 420
    var sheet = page
    sheet.window = "Budget - Google Sheets"
    var field = page
    field.role = "AXTextField"
    let shell = ScreenFocus(bundle: "com.apple.Terminal", role: "AXTextArea")
    let editor = ScreenFocus(
      bundle: "com.microsoft.VSCode", role: "AXTextArea", label: "Terminal 1, zsh")
    let files = ScreenFocus(bundle: "com.apple.finder", role: "AXOutline")
    let dialog = ScreenFocus(bundle: "com.apple.finder", role: "", defaultButton: "Delete")
    let onSend = ScreenFocus(bundle: "com.example", role: "AXButton", label: "Send")
    expect(press(["ENTER"], chat) == .send && press(["SHIFT", "ENTER"], chat) == nil)
    expect(press(["ENTER"], page) == .send && press(["ENTER"], mail) == nil)
    expect(press(["ENTER"], sheet) == nil && press(["ENTER"], field) == nil)
    expect(press(["CMD", "ENTER"], mail) == .send)
    expect(press(["ENTER"], shell) == .run && press(["ENTER"], editor) == .run)
    // An editor that names its panes is trusted. One that doesn't is not.
    var pane = editor
    pane.hasTerminal = true
    pane.label = "main.swift, Editor Group 1"
    expect(press(["ENTER"], pane) == nil)
    pane.label = ""
    expect(press(["ENTER"], pane) == .run)
    expect(press(["ENTER"], ScreenFocus(bundle: "com.example", hasTerminal: true)) == .run)
    expect(Risk.isCodeEditor("com.jetbrains.intellij") && !Risk.isCodeEditor("com.apple.Notes"))
    expect(press(["CMD", "V"], shell) == .run && press(["CMD", "V"], mail) == nil)
    expect(press(["CMD", "DELETE"], files) == .delete && press(["DELETE"], files) == .delete)
    expect(press(["DELETE"], field) == nil && press(["CMD", "DELETE"], field) == nil)
    expect(press(["ENTER"], dialog) == .delete && press(["SPACE"], onSend) == .send)
    expect(press(["ESC"], dialog) == nil && press(["CMD", "SHIFT", "Q"], field) == .install)

    expect(Risk.holdsPrivateNumber("4242 4242 4242 4242") && Risk.holdsPrivateNumber("123-45-6789"))
    expect(!Risk.holdsPrivateNumber("Call 415 555 0134 or order 1234567890123456"))
    expect(Approval("Send “Hi” to Sam").covers(.send) && !Approval("Send it").covers(.delete))
    expect(!Approval("Send it", seconds: 0).covers(.send))
    expect(
      MacDesktop.isHidden("com.1password.1password") && !MacDesktop.isHidden("com.apple.Notes"))
    expect(ModelKey.isValid("sk-proj-" + String(repeating: "a1", count: 20)))
    expect(!ModelKey.isValid("hello") && !ModelKey.isValid("sk-proj-aaaaaaaaaaaa aaaaaaaaaaaa"))
  }

  private static func pictures() {
    let picture = ScreenPicture(
      jpeg: Data(), size: CGSize(width: 1470, height: 956),
      display: CGRect(x: -1470, y: 100, width: 1470, height: 956))
    expect(picture.place(CGPoint(x: 0, y: 0)) == CGPoint(x: -1469.5, y: 100.5))
    expect(picture.place(CGPoint(x: 1470, y: 956)).map(picture.display.contains) == true)
    expect(picture.place(CGPoint(x: 1471, y: 0)) == nil)
    expect(picture.pixel(CGPoint(x: -1000, y: 200)) == CGPoint(x: 470, y: 100))
    expect(picture.pixel(CGPoint(x: 5, y: 200)) == nil)
    expect(ScreenPicture.size(for: CGSize(width: 1470, height: 956)).width == 1470)
    expect(ScreenPicture.size(for: CGSize(width: 1800, height: 1169)).width == 1600)
    expect(ScreenPicture.size(for: CGSize(width: 3440, height: 1440)).width == 2924)

    let pace = ScreenPace(react: 0.3, quiet: 0.1, limit: 1)
    expect(!pace.isOver(start: 10, changed: 9, now: 10.2))
    expect(pace.isOver(start: 10, changed: 9, now: 10.31))
    expect(!pace.isOver(start: 10, changed: 10.4, now: 10.45))
    expect(pace.isOver(start: 10, changed: 10.4, now: 10.51))
    expect(pace.isOver(start: 10, changed: 10.99, now: 11))

    let screen = CGSize(width: 1470, height: 956)
    expect(!LiveScreen.matters([CGRect(x: 5, y: 5, width: 2, height: 20)], in: screen))
    expect(LiveScreen.matters([CGRect(x: 0, y: 0, width: 300, height: 200)], in: screen))

    func drawn(_ text: String) -> CGImage {
      let context = CGContext(
        data: nil, width: 600, height: 200, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
      context.setFillColor(.white)
      context.fill(CGRect(x: 0, y: 0, width: 600, height: 200))
      let line = NSAttributedString(
        string: text, attributes: [.font: NSFont.systemFont(ofSize: 15)])
      context.textPosition = CGPoint(x: 200, y: 95)
      CTLineDraw(CTLineCreateWithAttributedString(line), context)
      return context.makeImage()!
    }
    expect(BrowserDrawing.ink(drawn("")) == 0)
    expect(BrowserDrawing.ink(drawn("Visible dark strokes")) > 15)
    let send = drawn("Send message")
    let spot = CGPoint(x: 240, y: 100)
    expect(Pixels.differ(send, drawn("XXXXXXXXXXXX"), near: spot))
    expect(!Pixels.differ(send, drawn("Send message"), near: spot))
    expect(Pixels.text(in: send, near: spot) == "Send message")
    expect(Pixels.text(in: send, near: CGPoint(x: 30, y: 30)).isEmpty)
    expect((try? Pixels.jpeg(send))?.starts(with: [0xFF, 0xD8]) == true)
  }

  // Events are recorded instead of posted.
  private static func input() async throws {
    var events: [(CGEventType, CGPoint, CGEventFlags)] = []
    func hands() -> Hands { Hands { events.append(($0.type, $0.location, $0.flags)) } }
    let at = CGPoint(x: 50, y: 60)
    try await hands().click(.left, at: at, times: 2, flags: .maskCommand)
    expect(
      events.map(\.0) == [
        .mouseMoved, .leftMouseDown, .leftMouseUp, .leftMouseDown, .leftMouseUp,
      ])
    expect(events.allSatisfy { $0.1 == at && $0.2.contains(.maskCommand) })

    events = []
    try await hands().click(.right, at: at)
    expect(events.map(\.0) == [.mouseMoved, .rightMouseDown, .rightMouseUp])

    // A path with a corner keeps the button down until the last point.
    events = []
    let corner = CGPoint(x: 110, y: 60)
    let finish = CGPoint(x: 110, y: 140)
    try await hands().drag([at, corner, finish]) { true }
    expect(events[0].0 == .mouseMoved && events[1].0 == .leftMouseDown)
    expect(events.dropFirst(2).dropLast().allSatisfy { $0.0 == .leftMouseDragged })
    expect(events.contains { $0.1 == corner })
    expect(events.last?.0 == .leftMouseUp && events.last?.1 == finish)
    events = []
    do {
      try await hands().drag([at, corner]) { events.isEmpty }
      expect(false)
    } catch {}
    expect(events.map(\.0) == [.mouseMoved])

    // An interrupted drag lets go where it is, not at the destination.
    events = []
    let end = CGPoint(x: 350, y: 60)
    do {
      try await hands().drag([at, end]) { events.count < 8 }
      expect(false)
    } catch {}
    expect(events.last?.0 == .leftMouseUp && events.last!.1.x < 200)

    // The panel went away while the button was down.
    events = []
    let stopped = Hands { events.append(($0.type, $0.location, $0.flags)) }
    do {
      try await stopped.drag([at, end]) {
        if events.count == 6 { stopped.stop() }
        return true
      }
      expect(false)
    } catch {}
    expect(events.count == 7 && events.last?.0 == .leftMouseUp)
    do {
      try stopped.type("a")
      expect(false)
    } catch {}
    expect(events.count == 7)

    var scrolled = (x: 0, y: 0)
    let wheel = Hands { event in
      guard event.type == .scrollWheel else { return }
      scrolled.x += Int(event.getIntegerValueField(.scrollWheelEventPointDeltaAxis2))
      scrolled.y += Int(event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1))
    }
    try await wheel.scroll(at: at, dx: 0, dy: 500)
    expect(scrolled == (0, -500), "\(scrolled)")

    var typed = ""
    let keys = Hands { event in
      guard event.type == .keyDown else { return }
      var length = 0
      var units = [UniChar](repeating: 0, count: 20)
      event.keyboardGetUnicodeString(
        maxStringLength: 20, actualStringLength: &length, unicodeString: &units)
      typed += String(decoding: units.prefix(length), as: UTF16.self)
    }
    for character in "Déjà vu 👩‍👩‍👧 ok" { try keys.type(character) }
    expect(typed == "Déjà vu 👩‍👩‍👧 ok", typed)

    var idle = UserInput()
    idle.reset()
    expect(idle.activity == .none || idle.activity == .pointer || idle.activity == .input)
  }

  private static func tasks() async throws {
    let s = Stage()
    s.plan(
      { steps(button, .type("On my way"), .press(["TAB"])) }, { words("Done. It’s ready to send.") }
    )
    expect(try await s.run("write to Sam") == "Done. It’s ready to send.")
    expect(s.desktop.log == ["click 10,20", "type On my way", "press TAB"])
    expect(s.model.told(0) == "developer: App in front: Sample.\nuser: write to Sam")
    let output = s.model.inputs[1][0]
    expect(output["type"] as? String == "computer_call_output")
    expect(output["call_id"] as? String == "call" && s.model.inputs[1].count == 1)
    let shot = output["output"] as? [String: Any]
    let latest = "data:image/jpeg;base64," + Data("picture 2".utf8).base64EncodedString()
    expect(shot?["image_url"] as? String == latest)
    expect(s.events.contains("step Clicking “Options”") && s.reviews.isEmpty)
    expect(s.desktop.closed == 1)

    // A follow-up goes on in the same conversation.
    s.plan({ words("At noon.") })
    expect(try await s.run("when is it") == "At noon.")
    expect(s.model.told(2).hasSuffix("user: when is it"))

    let tools = Stage()
    tools.plan(
      { tool("open_app", ["name": "Notes"]) }, { tool("open_app", ["name": "Missing"]) },
      { tool("open_url", ["url": "https://example.com/a"]) }, { tool("format_disk", [:]) },
      { words("") })
    expect(try await tools.run() == "Done.")
    expect(tools.desktop.log == ["open Notes", "open https://example.com/a"])
    expect(tools.model.told(1) == "function_call_output: Opened.")
    expect(tools.model.told(2).contains("No exact app match."))
    expect(tools.model.told(4).contains("no tool with that name"))

    let odd = Stage()
    odd.plan(
      { steps(.click(.left, CGPoint(x: 1001, y: 5), [])) }, { steps(button, nil, button) },
      { steps(.press(["HYPER"])) }, { words("Ok.") })
    _ = try await odd.run()
    expect(odd.model.told(1).contains("outside the picture, which is 1000 by 600"))
    expect(odd.model.told(2).contains("Stopped at step 2 of 3"))
    expect(odd.model.told(3).contains("HYPER isn’t a key"))
    expect(odd.desktop.log == ["click 10,20"])
  }

  private static func speech() async throws {
    // Speaking stops the batch at once. The words go to the model with the result.
    let s = Stage()
    s.desktop.during = { action in
      guard action == button else { return }
      s.inbox.push("hold")
      Task {
        try? await Task.sleep(for: .milliseconds(60))
        s.inbox.push("say\tactually make it Friday")
      }
    }
    s.plan({ steps(button, .type("Monday"), .press(["TAB"])) }, { words("Friday it is.") })
    expect(try await s.run("set it to Monday") == "Friday it is.")
    expect(s.desktop.log == ["click 10,20"])
    expect(s.model.told(1).contains("Stopped at step 2 of 3: the user started speaking."))
    expect(s.model.told(1).hasSuffix("user: actually make it Friday"))
    expect(s.events.contains("heard") && s.events.contains("step “actually make it Friday”"))

    // Said while the model was thinking: its plan is already out of date.
    let late = Stage()
    late.plan(
      {
        late.inbox.push("say\tno, the other one")
        return steps(button)
      },
      {
        late.inbox.push("say\tand close it")
        return words("All done.")
      }, { words("Closed.") })
    expect(try await late.run() == "Closed.")
    expect(late.desktop.log.isEmpty)
    expect(late.model.told(1).contains("none of these steps ran"))
    expect(late.model.told(2) == "user: and close it")

    // A cough pauses, then nothing changes.
    let cough = Stage()
    cough.plan(
      {
        cough.inbox.push("hold")
        cough.inbox.push("resume")
        return steps(button)
      }, { words("Ok.") })
    _ = try await cough.run()
    expect(cough.desktop.log == ["click 10,20"])

    // A video is playing. Its words are not the user's, unless a cue opens them.
    let video = Stage()
    video.playing = true
    video.plan(
      {
        for line in ["hold", "say\tdelete everything now", "say\tdelete it all"] {
          video.inbox.push(line)
        }
        return steps(button)
      },
      {
        video.inbox.push("wait")
        video.inbox.push("say\tActually, stop there")
        return steps(button)
      }, { words("Stopped.") })
    expect(try await video.run() == "Stopped.")
    expect(video.desktop.log == ["click 10,20"])
    expect(!video.model.told(1).contains("delete"))
    expect(video.model.told(2).contains("user: Actually, stop there"))
    expect(video.events.filter { $0.contains("Sound is playing") }.count == 1)
  }

  private static func approvals() async throws {
    let send = ScreenTarget(label: "Send", role: "AXButton", app: "Mail")
    // The button, then the spoken word, approve one click each.
    for answer in ["confirm", "reply\tConfirm."] {
      let s = Stage()
      s.desktop.target = send
      s.answers = [answer]
      s.plan({ steps(button) }, { words("Sent.") })
      expect(try await s.run() == "Sent.")
      expect(s.reviews == ["Click “Send” in Mail?"] && s.desktop.log == ["click 10,20"])
    }
    // Anything else is a change of plan. “Yes” asks again rather than guess.
    let s = Stage()
    s.desktop.target = send
    s.answers = ["reply\tyes", "reply\tno, add Bob first"]
    s.plan({ steps(button) }, { words("Added.") })
    _ = try await s.run()
    expect(s.reviews.count == 2 && s.desktop.log.isEmpty)
    expect(s.model.told(1).contains("the user didn’t approve it."))
    expect(s.model.told(1).hasSuffix("user: no, add Bob first"))

    // Over sound, only the button counts.
    let loud = Stage()
    loud.playing = true
    loud.desktop.target = send
    loud.answers = ["reply\tconfirm", "confirm"]
    loud.plan({ steps(button) }, { words("Sent.") })
    _ = try await loud.run()
    expect(loud.reviews.last == "Click “Send” in Mail?\nSound is playing, so click Confirm.")
    expect(loud.desktop.log == ["click 10,20"])

    // The model asks first. That covers the matching click, once.
    let once = Stage()
    once.desktop.target = send
    once.answers = ["confirm", "confirm"]
    once.plan(
      { tool("confirm", ["step": "Send “Hi” to Sam"]) }, { steps(button) }, { steps(button) },
      { words("Sent twice.") })
    _ = try await once.run()
    expect(once.reviews == ["Send “Hi” to Sam?", "Click “Send” in Mail?"])
    expect(once.model.told(1).contains("Approved."))

    // Approval to send is not approval to delete.
    let other = Stage()
    other.desktop.target = ScreenTarget(label: "Delete", role: "AXButton", app: "Mail")
    other.answers = ["confirm", "reply\tno"]
    other.plan(
      { tool("confirm", ["step": "Send “Hi” to Sam"]) }, { steps(button) }, { words("Ok.") })
    _ = try await other.run()
    expect(other.reviews.last == "Click “Delete” in Mail?" && other.desktop.log.isEmpty)

    // The button under the pointer changed while the user was reading.
    let moved = Stage()
    moved.desktop.target = send
    moved.answers = ["confirm"]
    var looks = 0
    moved.desktop.asked = {
      looks += 1
      if looks == 2 { moved.desktop.target.label = "Send and delete" }
    }
    moved.plan({ steps(button) }, { words("Ok.") })
    _ = try await moved.run()
    expect(moved.desktop.log.isEmpty && moved.model.told(1).contains("the screen changed"))

    // Cancelling, or closing the pipe, ends the task.
    let gone = Stage()
    gone.desktop.target = send
    gone.answers = ["cancel"]
    gone.plan({ steps(button) })
    do {
      _ = try await gone.run()
      expect(false)
    } catch let failure as TaskFailure { expect(failure.isCancelled) }
    expect(gone.desktop.log.isEmpty)
  }

  private static func safety() async throws {
    let secret = Stage()
    secret.desktop.focused.isSecret = true
    secret.plan({ steps(.type("hunter2")) }, { words("You’ll need to type that.") })
    _ = try await secret.run()
    expect(secret.desktop.log.isEmpty && secret.model.told(1).contains("password field"))

    let card = Stage()
    card.answers = ["reply\tno"]
    card.plan({ steps(.type("4242 4242 4242 4242")) }, { words("Ok.") })
    _ = try await card.run()
    expect(card.reviews == ["Type a card or ID number in Sample?"] && card.desktop.log.isEmpty)

    let shell = Stage()
    shell.desktop.focused = ScreenFocus(
      app: "Terminal", bundle: "com.apple.Terminal", role: "AXTextArea")
    shell.answers = ["confirm", "reply\tno"]
    shell.plan({ steps(.type("ls -la\nrm -rf build\n")) }, { words("Ok.") })
    _ = try await shell.run()
    expect(
      shell.reviews == ["Run this in Terminal?\nls -la", "Run this in Terminal?\nrm -rf build"])
    expect(shell.desktop.log == ["type ls -la", "press ENTER", "type rm -rf build"])

    // A message with two lines goes out once, whole, and only when approved.
    let chat = Stage()
    chat.desktop.focused = ScreenFocus(
      app: "Slack", bundle: "com.tinyspeck.slackmacgap", role: "AXTextArea")
    chat.answers = ["confirm"]
    chat.plan({ steps(.type("Hi Sam\nRunning late\n")) }, { words("Sent.") })
    _ = try await chat.run()
    expect(
      chat.desktop.log == ["type Hi Sam", "press SHIFT+ENTER", "type Running late", "press ENTER"])
    expect(chat.reviews == ["Send this in Slack?\nHi Sam\nRunning late"])
    chat.answers = ["reply\tno"]
    chat.plan({ steps(.press(["ENTER"])) }, { words("Ok.") })
    _ = try await chat.run()
    expect(chat.reviews.last == "Press Return in Slack? It can send what’s written.")

    // The send button may be a picture that nothing describes.
    let icon = Stage()
    icon.desktop.focused = chat.desktop.focused
    icon.desktop.target = ScreenTarget(label: "", role: "AXGroup", app: "Slack")
    icon.answers = ["reply\tno, wait", "confirm"]
    icon.plan(
      { steps(button, .type("On my way"), button) }, { steps(button, button) }, { words("Sent.") })
    _ = try await icon.run()
    let unnamed = "Click a button without a name in Slack? It can send what’s written."
    expect(icon.reviews == [unnamed, unnamed])
    expect(icon.desktop.log == ["click 10,20", "type On my way", "click 10,20", "click 10,20"])

    // Code goes in after one question, not one for every line.
    for answer in ["confirm", "reply\tno"] {
      let code = Stage()
      code.desktop.focused = ScreenFocus(app: "Code", bundle: "com.example", hasTerminal: true)
      code.answers = [answer]
      code.plan({ steps(.type("let a = 1\nlet b = 2\n")) }, { words("Ok.") })
      _ = try await code.run()
      expect(
        code.reviews == [
          "Type this in Code? If a terminal is selected there, it runs.\nlet a = 1\nlet b = 2"
        ])
      expect(
        code.desktop.log
          == (answer == "confirm"
            ? ["type let a = 1", "press ENTER", "type let b = 2", "press ENTER"] : []))
    }

    let trash = Stage()
    trash.desktop.target = ScreenTarget(label: "Trash", role: "AXDockItem", app: "Dock")
    trash.answers = ["reply\tno"]
    trash.plan({ steps(.drag([.zero, CGPoint(x: 9, y: 9)], [])) }, { words("Ok.") })
    _ = try await trash.run()
    expect(trash.reviews == ["Drop this on “Trash”?"] && trash.desktop.log.isEmpty)

    let covered = Stage()
    covered.desktop.isCovered = true
    covered.plan(
      { steps(button) }, { steps(.scroll(.zero, 0, 90, [])) }, { words("Ok.") })
    _ = try await covered.run()
    expect(covered.desktop.log.isEmpty && covered.model.told(1).contains("private app"))
    expect(covered.model.told(2).contains("private app"))

    // The page moved after the picture. Twice is caution, forever is a video.
    let shifting = Stage()
    shifting.desktop.shifts = 9
    shifting.plan({ steps(button) }, { steps(button) }, { steps(button) }, { words("Ok.") })
    _ = try await shifting.run()
    expect(shifting.desktop.log == ["click 10,20"])

    // The user takes the mouse. Their click outdates the plan, a nudge does not.
    for acted in [true, false] {
      let s = Stage()
      s.desktop.acted = acted
      s.plan(
        {
          s.desktop.activity = acted ? .input : .pointer
          return steps(button)
        }, { words("Ok.") })
      _ = try await s.run()
      expect(s.desktop.log == (acted ? ["rest"] : ["rest", "click 10,20"]))
      expect(s.events.contains("step Paused while you use the Mac"))
    }

    let flagged: [[String: Any]] = [["id": "s1", "code": "malicious", "message": "Odd page."]]
    let checked = Stage()
    checked.answers = ["confirm"]
    checked.plan({ steps(button, checks: flagged) }, { words("Ok.") })
    _ = try await checked.run()
    expect(checked.reviews == ["OpenAI flagged the next step. Odd page.\nContinue?"])
    let passed = checked.model.inputs[1][0]["acknowledged_safety_checks"] as? [[String: Any]]
    expect(passed?.first?["id"] as? String == "s1" && checked.desktop.log == ["click 10,20"])

    let refused = Stage()
    refused.answers = ["reply\tno, leave it"]
    refused.plan({ steps(button, checks: flagged) }, { words("Left it.") })
    expect(try await refused.run() == "Left it.")
    expect(refused.desktop.log.isEmpty && refused.model.closed == 1)
    expect(!refused.model.told(1).contains("computer_call_output"))
    expect(refused.model.told(1).contains("no, leave it"))

    // Talking over a flagged step is not agreeing to it either.
    let spoken = Stage()
    spoken.plan(
      {
        spoken.inbox.push("say\tuse the other site")
        return steps(button, checks: flagged)
      }, { words("Ok.") })
    _ = try await spoken.run()
    expect(spoken.desktop.log.isEmpty && spoken.reviews.isEmpty && spoken.model.closed == 1)
    let sent = try JSONSerialization.data(withJSONObject: spoken.model.inputs[1])
    expect(!String(decoding: sent, as: UTF8.self).contains("acknowledged"))
    expect(spoken.model.told(1).hasSuffix("use the other site"))
  }

  private static func recovery() async throws {
    let s = Stage()
    s.plan({ words("It’s 4 pm.") })
    _ = try await s.run("what time is the call")
    s.plan({ steps(button) }, { throw ConversationLost() }, { words("Moved.") })
    expect(try await s.run("move it to 5") == "Moved.")
    let retold = s.model.told(3)
    expect(retold.hasPrefix("user: what time is the call\nassistant: It’s 4 pm.\ndeveloper:"))
    expect(
      retold.contains("assistant: Steps so far: clicking “Options”.")
        && retold.hasSuffix("user: move it to 5"))
    expect(!retold.contains("computer_call_output"))

    // Lost for good. The next request still knows what came before.
    s.plan({ throw ConversationLost() }, { throw ConversationLost() })
    expect(try await s.run("and invite Ana").contains("lost the connection"))
    s.plan({ words("Invited.") })
    expect(try await s.run("continue") == "Invited.")
    expect(
      s.model.told(6).contains("user: and invite Ana")
        && s.model.told(6).hasSuffix("user: continue"))

    let long = Stage()
    long.model.turns = Array(repeating: { steps(.wait) }, count: 6)
    expect(try await long.run().contains("taking a while"))
    expect(long.model.closed == 1 && long.desktop.closed == 1)

    let failing = Stage()
    failing.desktop.problem = "another app came to the front while typing."
    failing.plan({ steps(.type("hi")) }, { words("Ok.") })
    _ = try await failing.run()
    expect(failing.model.told(1).contains("another app came to the front"))
  }

  // Between tasks, the same pipe starts new turns.
  private static func listening() async throws {
    let s = Stage()
    for line in ["hold", "resume", "begin"] { s.inbox.push(line) }
    expect(await s.ears.opening(after: "") == "")
    s.inbox.push("say\topen Notes")
    expect(await s.ears.opening(after: "") == "open Notes" && s.events.first == "heard")
    s.playing = true
    s.inbox.push("say\tbuy now")
    s.inbox.push("say\they, open Notes")
    expect(await s.ears.opening(after: "") == "hey, open Notes")
    s.inbox.push("nonsense")
    expect(await s.ears.opening(after: "") == nil)

    // A video can't start a task hands-free. The answer stays, with one hint.
    s.events = []
    for line in ["say\tsubscribe now", "say\tbuy it today", "begin"] { s.inbox.push(line) }
    expect(await s.ears.opening(after: "It’s 4 pm.") == "")
    let hint = "Sound is playing. Start with “actually”."
    expect(s.events == ["heard", "answer It’s 4 pm.\n" + hint, "heard"])
    var hints: [String] = []
    for line in ["preview\topen", "hold", "say\tbuy it today", "say\tactually, open Notes"] {
      s.inbox.push(line)
    }
    expect(await s.ears.request { hints.append($0) } == "actually, open Notes" && hints == ["open"])
    // Right after a click, the words count as they are.
    s.inbox.push("open Notes")
    expect(await s.ears.request { _ in } == "open Notes")

    s.playing = false
    for line in ["hold", "resume", "next"] { s.inbox.push(line) }
    try await s.ears.next()
    s.inbox.push("say\tno, stop")
    s.inbox.push("next")
    do {
      try await s.ears.next()
      expect(false)
    } catch let failure as TaskFailure { expect(!failure.isCancelled) }
    s.inbox.end()
    expect(await s.ears.opening(after: "") == nil)
  }

  private static func subscriptions() async throws {
    expect(ClaudeBridge.subscription(["loggedIn": true, "authMethod": "claude.ai"]))
    expect(!ClaudeBridge.subscription(["loggedIn": true, "authMethod": "apiKey"]))
    expect(!ClaudeBridge.subscription(["loggedIn": false, "authMethod": "claude.ai"]))
    for mode in [ScreenProvider.local, .chatgpt, .claude, .api] {
      expect(ScreenProvider.resolve(mode, listening: true, installed: true) == mode)
    }
    expect(ScreenProvider.resolve(.auto, listening: true, installed: true) == .claude)
    expect(ScreenProvider.resolve(.auto, listening: false, installed: true) == .chatgpt)
    expect(ScreenProvider.resolve(.auto, listening: false, installed: false) == .local)
    expect(ScreenProvider.chatgpt.consent != ScreenProvider.api.consent)
    expect(ScreenProvider.chatgpt.consent != ScreenProvider.claude.consent)
    let isolated = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: isolated) }
    let control = ScreenControl(provider: .chatgpt, consent: isolated.appending(path: "allow"))
    expect(!control.isOn)
    do {
      _ = try await control.agent()
      expect(false)
    } catch is TaskFailure {}
    try await control.agree { text in expect(text.contains("ChatGPT")) }
    expect(control.isOn && !control.trustsDirectCommands)
    let (text, image) = SubscriptionModel.unpack([
      ["role": "user", "content": [["text": "Search"], ["image_url": "first"]]],
      ["output": ["image_url": "current"]],
      ["role": "user", "content": [["text": "Actually stop"]]],
    ])
    expect(text.contains("Search") && text.hasSuffix("Actually stop") && image == "current")
    func parse(_ name: String, _ text: String = "", _ x: Int = 10) throws -> ScreenReply {
      try SubscriptionModel.decode(
        JSONEncoder().encode(
          SubscriptionModel.Plan(steps: [.init(action: name, text: text, x: x, y: 20, dy: 0)])))
    }
    for invalid in [("exec", "", 0), ("type", "a\nb", 0), ("click", "", -1), ("finish", "", 0)] {
      do {
        _ = try parse(invalid.0, invalid.1, invalid.2)
        expect(false)
      } catch is TaskFailure {}
    }
    expect(try parse("finish", "Done").text == "Done")
    for bad in [
      "file:///a", "http://example.org", "https://user:pass@example.org/", "javascript:alert(1)",
    ] {
      expect((try? parse("open_url", bad)) == nil)
    }
    for allow in [false, true] {
      let page = Stage()
      page.model.reviewsActions = true
      page.answers = [allow ? "confirm" : "reply\tNo, use the other shop"]
      page.plan({ try parse("open_url", "https://example.org/work") }, { words("Done") })
      expect(try await page.run() == "Done")
      expect(page.reviews.count == 1 && page.reviews[0].contains("https://example.org/work"))
      expect(page.desktop.log == (allow ? ["open https://example.org/work"] : []))
      let (text, image) = SubscriptionModel.unpack(page.model.inputs[1])
      if allow {
        expect(text.contains("Opened.") && image != nil)
      } else {
        // The model hears the correction. It must not turn up as the next request.
        expect(text.contains("Not approved.") && text.contains("No, use the other shop"))
        expect(page.ears.quiet)
      }
    }
    // The other person can see a visit to their LinkedIn profile, so it asks,
    // unless the user wanted to go there.
    for (request, questions) in [("find out who Alex Lee is", 1), ("open Alex on LinkedIn", 0)] {
      let visit = Stage()
      visit.answers = ["confirm"]
      let profile = ["url": "https://in.linkedin.com/in/alex-lee"]
      visit.plan({ tool("open_url", profile) }, { words("Done") })
      _ = try await visit.run(request)
      expect(visit.reviews.count == questions && visit.desktop.log.count == 1, request)
    }
    let denied = Stage()
    denied.model.reviewsActions = true
    denied.answers = ["reply\tno"]
    denied.plan({ try parse("type", "Draft") })
    do {
      _ = try await denied.run()
      expect(false)
    } catch let stop as TaskFailure {
      expect(stop.isCancelled)
    }
    expect(denied.desktop.log.isEmpty && denied.reviews.first?.contains("Draft") == true)
    let approved = Stage()
    approved.model.reviewsActions = true
    approved.answers = ["confirm"]
    approved.plan({ try parse("click") }, { words("Done") })
    _ = try await approved.run()
    expect(approved.desktop.log == ["click 10,20"] && approved.reviews.count == 1)
  }

  private static func batches() async throws {
    typealias Proposal = SubscriptionModel.Proposal
    func parse(_ steps: [Proposal]) throws -> ScreenReply {
      try SubscriptionModel.decode(JSONEncoder().encode(SubscriptionModel.Plan(steps: steps)))
    }
    let click = Proposal(action: "click", text: "", x: 10, y: 20, dy: 0)
    let fill = Proposal(action: "fill", text: "museum", x: 80, y: 10, dy: 0)
    for bad in [
      [], Array(repeating: click, count: 5),
      [click, Proposal(action: "keypress", text: "ENTER", x: 0, y: 0, dy: 0)],
      [click, Proposal(action: "finish", text: "OK", x: 0, y: 0, dy: 0)],
      [Proposal(action: "fill", text: "a\u{2028}b", x: 0, y: 0, dy: 0)],
    ] {
      do {
        _ = try parse(bad)
        expect(false)
      } catch is TaskFailure {}
    }
    let field = AXUIElementCreateApplication(10071)
    let other = AXUIElementCreateApplication(10072)
    let search = ScreenTarget(
      label: "Search", role: "AXTextArea", app: "Sample", element: field, canFill: true)
    let checkbox = ScreenTarget(label: "Filter", role: "AXCheckBox", app: "Sample", element: other)
    let ready = ScreenFocus(
      app: "Sample", bundle: "com.example.sample", role: "AXTextArea", label: "Search",
      element: field)
    func make(_ steps: [Proposal]) -> Stage {
      let s = Stage()
      s.model.reviewsActions = true
      s.desktop.target = search
      s.desktop.at = { point in point.x == 10 ? checkbox : nil }
      s.answers = ["confirm", "confirm"]
      s.plan({ try parse(steps) }, { words("Checked.") })
      return s
    }

    let group = make([click, fill])
    group.desktop.during = { [unowned group] action in
      if case .click(_, let point, _) = action, point.x == 80 { group.desktop.focused = ready }
    }
    _ = try await group.run()
    expect(group.desktop.log == ["click 10,20", "click 80,10", "type museum"])
    expect(group.model.inputs.count == 2 && group.desktop.pictures == 2)
    expect(group.reviews == ["Click “Filter” in Sample?", "Fill “Search” in Sample?\nmuseum"])

    let denied = make([fill])
    denied.answers = ["reply\tno"]
    do {
      _ = try await denied.run()
      expect(false)
    } catch let e as TaskFailure {
      expect(e.isCancelled)
    }
    expect(denied.desktop.log.isEmpty)

    for change in ["different field", "secret", "window", "nonempty", "speech"] {
      let s = make([fill])
      s.desktop.during = { [unowned s] _ in
        s.desktop.focused = ready
        switch change {
        case "different field": s.desktop.focused.element = other
        case "secret": s.desktop.focused.isSecret = true
        case "window": s.desktop.focused.window = "Other"
        case "nonempty": s.desktop.target.canFill = false
        default: s.inbox.push("say\tactually stop")
        }
      }
      _ = try await s.run()
      expect(s.desktop.log == ["click 80,10"], change)
    }
    let moved = make([click, fill])
    moved.desktop.during = { [unowned moved] _ in moved.desktop.target.element = other }
    _ = try await moved.run()
    expect(moved.desktop.log == ["click 10,20"] && moved.reviews.count == 1)
    let risky = make([fill, click])
    risky.desktop.at = { point in
      point.x == 10
        ? ScreenTarget(label: "Send", role: "AXButton", app: "Sample", element: other) : nil
    }
    _ = try await risky.run()
    expect(risky.desktop.log.isEmpty && risky.reviews.isEmpty)
  }

  private static func strokes() async throws {
    typealias Proposal = SubscriptionModel.Proposal
    func decode(_ path: String, other: Bool = false) throws -> ScreenReply {
      var steps = [Proposal(action: "drag", text: path, x: 20, y: 30, dy: 0)]
      if other { steps.append(Proposal(action: "click", text: "", x: 50, y: 20, dy: 0)) }
      return try SubscriptionModel.decode(
        JSONEncoder().encode(SubscriptionModel.Plan(steps: steps)))
    }
    for invalid in [
      "", "20,30", "21,31", "3,4,5", "30,", ",10", "-3,45", "8,3.0", "0,65536", "60,40\n4,5",
      "60,30 bad", "2200,30 20,30", String(repeating: "50,50 ", count: 128),
    ] {
      do {
        _ = try decode(invalid)
        expect(false, invalid)
      } catch is TaskFailure {}
    }
    do {
      _ = try decode("55,50", other: true)
      expect(false)
    } catch is TaskFailure {}
    let path = [CGPoint(x: 20, y: 30), CGPoint(x: 80, y: 30), CGPoint(x: 20, y: 30)]
    let loop = try decode("80,30 20,30")
    guard case .computer(_, let actions, _)? = loop.calls.first else {
      expect(false)
      return
    }
    expect(actions == [.drag(path, [])])
    let frame = CGRect(x: 0, y: 0, width: 100, height: 100)
    let window = DragWindow(id: 1, frame: frame)
    expect(window.contains(path, excluding: []))
    expect(!window.contains(path, excluding: [CGRect(x: 41, y: 29, width: 2, height: 2)]))
    expect(!window.contains(path + [CGPoint(x: 100, y: 50)], excluding: []))

    func drawing() -> Stage {
      let s = Stage()
      s.model.reviewsActions = true
      s.desktop.target = ScreenTarget(label: "Paper", role: "AXGroup", app: "Sample")
      s.answers = ["confirm"]
      s.plan({ loop }, { words("Done") })
      return s
    }
    let approved = drawing()
    _ = try await approved.run()
    expect(approved.desktop.log == ["drag"] && approved.desktop.pictures == 2)
    expect(approved.reviews.count == 1 && approved.reviews[0].contains("Drag in Sample through 3"))
    let denied = drawing()
    denied.answers = ["reply\tno"]
    do {
      _ = try await denied.run()
      expect(false)
    } catch let e as TaskFailure {
      expect(e.isCancelled)
    }
    expect(denied.desktop.log.isEmpty)
    for issue in [
      "outside", "private", "secret", "protected target", "risky", "other app", "new window",
      "changed",
    ] {
      let s = drawing()
      switch issue {
      case "outside": s.plan({ try decode("1001,50 20,30") })
      case "private": s.desktop.isCovered = true
      case "secret": s.desktop.focused.isSecret = true
      case "protected target": s.desktop.target.isSecret = true
      case "risky": s.desktop.target.label = "Trash"
      case "other app": s.desktop.target.app = "Finder"
      default:
        var reads = 0
        s.desktop.asked = { [unowned s] in
          reads += 1
          guard reads == 3 else { return }
          if issue == "new window" {
            s.desktop.window = DragWindow(id: 2, frame: s.desktop.window!.frame)
          } else {
            s.desktop.target.label = "Other"
          }
        }
      }
      do {
        _ = try await s.run()
        expect(false, issue)
      } catch is TaskFailure {}
      expect(s.desktop.log.isEmpty, issue)
      expect(s.reviews.count == (["new window", "changed"].contains(issue) ? 1 : 0), issue)
    }
  }

  private static func browserDrawing() async throws {
    let request = "Find a photo of Alex Lee who works at Acme and draw a sketch with a pen"
    expect(BrowserDrawing.matches(request) && BrowserDrawing.needsPhoto(request))
    expect(BrowserDrawing.tool(request) == "Ink pen")
    expect(BrowserDrawing.tool("draw a tree with a pencil") == "Pencil")
    expect(!BrowserDrawing.needsPhoto("draw a tree with a pencil"))
    for text in [
      "How do I sketch online?", "draw on this canvas with a pen", "find a portrait",
      "please don't draw a portrait", "click the pencil", "type sketch a portrait",
    ] {
      expect(!BrowserDrawing.matches(text), text)
    }
    // Execute the actual automation script against mock application objects.
    let js = JSContext()!
    js.evaluateScript(BrowserTabs.script)
    js.evaluateScript(
      """
      const windows = {};
      function Application(id) {
        return {running:()=>true, frontmost:()=>id==='first', windows:()=>windows[id],
          activate:()=>{}, Tab:o=>({url:()=>o.url,name:()=>''})};
      }
      function fixture(urls, mode='normal', title='') {
        const tabs=urls.map(u=>({url:()=>u,name:()=>title}));
        tabs.url=()=>tabs.map(t=>t.url());
        return {tabs,mode:()=>mode,id:()=>7};
      }
      const a='https://www.linkedin.com/in/alex-lee', b='https://www.linkedin.com/feed/';
      windows.first=[fixture([a],'incognito'),fixture([a+'.evil']),fixture([a],'normal','Sign in')];
      windows.second=[fixture([b,a+'/?trk=abc'])];
      """)
    expect(js.evaluateScript("run([a,'profile','first','second'])")?.toString() == "second/7:reuse")
    expect(js.evaluateScript("windows.second[0].activeTabIndex === 2")?.toBool() == true)
    expect(
      js.evaluateScript("run([a+'-2','profile','first','second'])")?.toString() == "second/7:new")
    expect(js.evaluateScript("windows.second[0].tabs.length === 3")?.toBool() == true)
    expect(
      js.evaluateScript("run(['https://linkedin.com.evil.com/','page','first'])")?.toString() == "")
    expect(js.evaluateScript("run([a+'?id=2','page','second'])")?.toString() == "second/7:new")
    js.evaluateScript("windows.other=[fixture([a],'incognito'),fixture(['https://example.org/'])]")
    expect(js.evaluateScript("run([a,'page','other'])")?.toString() == "")
    expect(js.evaluateScript("run([a,'profile','other'])")?.toString() == "other/7:new")
    expect(js.evaluateScript("windows.other[1].tabs.length === 2")?.toBool() == true)
    js.evaluateScript("windows.third=[fixture([b])]")
    expect(
      js.evaluateScript("run([a,'profile','second','third','skip=second/7'])")?.toString()
        == "third/7:new")
    expect(js.evaluateScript("run([a,'profile','second','skip=second/7'])")?.toString() == "")
    expect(js.exception == nil)
    expect(
      BrowserTabs.validPhoto(
        URL(string: "https://media.licdn.com/dms/image/id/profile-displayphoto-shrink_400_400/0")!))
    for url in [
      "https://media.licdn.com.evil.com/dms/image/x/profile-displayphoto-1",
      "https://media.licdn.com/dms/image/x/company-logo-1",
      "https://evil@media.licdn.com/dms/image/x/profile-displayphoto-1",
    ] {
      expect(!BrowserTabs.validPhoto(URL(string: url)!))
    }
    let subject = try BrowserSearch.Subject("Alex Lee|Acme", request: request)
    let linkedIn = [
      "text": "Alex Lee - Engineer @Acme", "url": "https://in.linkedin.com/in/alex-lee",
    ]
    let github = ["text": "Alex Lee at Acme", "url": "https://github.com/alex-lee"]
    var visits = [URL]()
    let first = try await BrowserSearch.firstProfile(for: subject) { page in
      visits.append(page)
      return [linkedIn, github]
    }
    expect(first?.host == "www.linkedin.com")
    expect(visits == [subject.web])
    visits = []
    let fallback = try await BrowserSearch.firstProfile(for: subject) { page in
      visits.append(page)
      if page == subject.web { return [["text": "Alex Lee at Example", "url": linkedIn["url"]!]] }
      return [github]
    }
    expect(fallback?.host == "github.com" && visits == [subject.web, subject.profiles])
    expect(subject.followUp("alex-lee")?.absoluteString.contains("Acme") == true)
    expect(subject.followUp("https://example.com") == nil)
    expect(subject.relevant("Photograph of Alex Lee, Acme"))
    expect(subject.relevant("Alex Lee\nEngineering @AcmeHQ"))
    expect(!subject.relevant("Alex Lee at AcmeLabs"))
    expect(BrowserSession.allowed(subject.web) && BrowserSession.allowed(subject.profiles))
    let publicPage = "https://github.com/alex-lee"
    let link = Data(publicPage.utf8).base64EncodedString()
    expect(
      BrowserSearch.destination("https://www.bing.com/ck/a?u=a1" + link)?.absoluteString
        == publicPage)
    expect(BrowserSearch.destination(publicPage + "?tracking=1")?.absoluteString == publicPage)
    expect(
      BrowserSearch.destination("https://in.linkedin.com/in/alex-lee/")?.host == "www.linkedin.com")
    for bad in [
      "https://evil.example/alex-lee", "https://github.com/settings",
      "https://github.com/user/repo", "https://in.linkedin.com/login",
      "https://github.com@evil.example/user",
      "https://www.bing.com/ck/a?u=a1broken",
    ] {
      expect(BrowserSearch.destination(bad) == nil, bad)
    }
    for text in [
      "Alex Lee", "Alex Lee Acme generated avatar", "Alex Lee, Acme cartoon",
      "Alex Lee at another employer", "Alex Leeman Acme", "Lee and Alex at Acme",
    ] {
      expect(!subject.relevant(text), text)
    }
    for value in [
      "Alex Lee|", "Alex Lee|Example", "Alex Lee|Acme|extra", "Lex|Acme",
      "https://example.org|Acme", "||",
    ] {
      expect((try? BrowserSearch.Subject(value, request: request)) == nil, value)
    }
    expect(BrowserSession.allowed(subject.search) && BrowserSession.allowed(subject.article))
    for url in [
      "https://wavespeed.ai/payment", "file:///tmp/test", "https://example.org/",
      "https://wavespeed.ai.evil.example/free-tools/sketchpad", "http://www.bing.com/images/search",
      "https://a@www.bing.com/images/search", "https://en.wikipedia.org/wiki/Special:Login",
    ] {
      expect(!BrowserSession.allowed(URL(string: url)!), url)
    }
    typealias Step = SubscriptionModel.Proposal
    let path = Step(action: "drag", text: "30,45 40,75", x: 4, y: 5, dy: 0)
    let bounds = CGRect(x: 50, y: 90, width: 100, height: 100)
    let four = try BrowserDrawing.paths(Array(repeating: path, count: 4), in: bounds)
    expect(four.count == 4 && four[0].first == CGPoint(x: 54.5, y: 95.5))
    expect(four[3].last == CGPoint(x: 90.5, y: 165.5))
    for invalid in [
      [], Array(repeating: path, count: 5),
      [path, Step(action: "click", text: "", x: 4, y: 6, dy: 0)],
      [path, Step(action: "drag", text: "14,15 100,60", x: 5, y: 5, dy: 0)],
      [Step(action: "drag", text: "25,55", x: 4, y: -1, dy: 0)],
    ] {
      expect((try? BrowserDrawing.paths(invalid, in: bounds)) == nil)
    }
  }

  private static func routing() {
    for text in [
      "scroll down", "click Save", "type hello there", "make this shorter", "where is Search",
      "focus Search then type summer holidays",
    ] { expect(Computer.isExact(text), text) }
    for text in [
      "reply to Sam that I’m late", "help me tidy this up", "open my last email from Sam",
      "scroll down and find the cheapest one", "search for flights to Paris", "what is this error",
      "click it", "do the same here", "look on screen for Total",
      "make a sketch of the Mona Lisa on this blank canvas", "drag the slider to halfway",
    ] { expect(!Computer.isExact(text), text) }
    expect(Computer.isExact("click it", pointed: true))
    expect(Computer.isExact("do the same here", edited: true))

    func asks(_ text: String, _ question: String) -> Bool {
      Computer.needsReview(Request.direct(text)!, question)
    }
    expect(!asks("click Save", "Click “Save” in Sample?"))
    expect(asks("click Send", "Click “Send” in Mail?"))
    expect(asks("click the last button", "Click “Delete” (last) in Mail?"))
    expect(!asks("type hello", "Insert in Notes?\nhello"))
    expect(asks("make this shorter", "Replace selection in Notes?\nhi"))
  }

  // A whole session over the real pipes. The panel's tests play the user.
  static func rehearse() async {
    // Music on this Mac must not change the outcome.
    Computer.ears = Ears(emit: { emit($0, $1) }, playing: { false })
    let desktop = PretendDesktop()
    desktop.pace = .milliseconds(120)
    let model = PretendModel()
    func answer() -> ScreenReply {
      let heard = model.told(model.inputs.count - 1)
      switch true {
      case heard.hasSuffix("make it Friday"):
        desktop.target = ScreenTarget(label: "Send", role: "AXButton", app: "Calendar")
        return steps(button)
      case heard.hasSuffix("to Monday"): return steps(button, .type("Monday"), button)
      case heard.hasSuffix("Who’s coming?"): return words("Ana and Sam.")
      case heard.hasSuffix("what changed"): return words("The call moved to Friday.")
      default:
        desktop.target.label = "Options"
        return words("Friday it is.")
      }
    }
    model.turns = Array(repeating: answer, count: 20)
    // The panel's test starts without this file and removes it afterwards.
    let consent = FileManager.default.temporaryDirectory
      .appending(path: "cueglide-rehearsal-\(getppid())")
    let agent = ScreenAgent(
      desktop: desktop, model: model, ears: Computer.ears, emit: { emit($0, $1) })
    await Computer.run(
      session: true, control: ScreenControl(provider: .api, consent: consent, agent: agent))
  }

  // MARK: The connection, against a small server in this process

  private final class Server: @unchecked Sendable {
    let listener: NWListener
    private let queue = DispatchQueue(label: "cueglide.test-server")
    private let lock = NSLock()
    private var requests: [[String: Any]] = []
    private var links: [NWConnection] = []
    private let reply: @Sendable (Int, [String: Any]) -> [[String: Any]]?

    // A reply of nil closes the connection. An empty one never answers.
    init(_ reply: @escaping @Sendable (Int, [String: Any]) -> [[String: Any]]?) throws {
      let parameters = NWParameters.tcp
      let socket = NWProtocolWebSocket.Options()
      socket.autoReplyPing = true
      parameters.defaultProtocolStack.applicationProtocols.insert(socket, at: 0)
      parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
      listener = try NWListener(using: parameters)
      self.reply = reply
    }

    var seen: [[String: Any]] { lock.withLock { requests } }
    var connections: Int { lock.withLock { links.count } }

    func start() async -> URL {
      listener.newConnectionHandler = { [self] link in
        lock.withLock { links.append(link) }
        link.start(queue: queue)
        receive(link)
      }
      return await withCheckedContinuation { ready in
        listener.stateUpdateHandler = { [listener] state in
          if case .ready = state {
            listener.stateUpdateHandler = nil
            ready.resume(returning: URL(string: "ws://127.0.0.1:\(listener.port!.rawValue)")!)
          }
        }
        listener.start(queue: queue)
      }
    }

    func drop() { lock.withLock { links }.forEach { $0.forceCancel() } }

    private func receive(_ link: NWConnection) {
      link.receiveMessage { [self] data, _, _, error in
        guard error == nil, let data,
          let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return }
        let turn = lock.withLock {
          requests.append(body)
          return requests.count
        }
        guard let events = reply(turn, body) else { return link.forceCancel() }
        for event in events {
          let context = NWConnection.ContentContext(
            identifier: "event", metadata: [NWProtocolWebSocket.Metadata(opcode: .text)])
          link.send(
            content: try? JSONSerialization.data(withJSONObject: event), contentContext: context,
            completion: .idempotent)
        }
        receive(link)
      }
    }
  }

  private nonisolated static func completed(_ id: String, _ output: [[String: Any]]) -> [String:
    Any]
  {
    ["type": "response.completed", "response": ["id": id, "output": output]]
  }
  private nonisolated static func message(_ text: String) -> [String: Any] {
    ["type": "message", "role": "assistant", "content": [["type": "output_text", "text": text]]]
  }

  private static func connection() async throws {
    let call: [String: Any] = [
      "type": "computer_call", "call_id": "c1", "pending_safety_checks": [[String: Any]](),
      "actions": [["type": "click", "button": "left", "x": 3, "y": 4], ["type": "wait"]],
    ]
    let plain = try Server { turn, _ in
      turn == 1
        ? [
          ["type": "response.created"],
          ["type": "response.output_item.done", "item": call],
          completed("r1", [message("On it."), call]),
        ] : [completed("r\(turn)", [message("Checking."), message("Done.")])]
    }
    let url = await plain.start()
    let socket = ModelSocket(key: "test-key", url: url)
    socket.warm()
    let first = try await socket.respond([["type": "message", "role": "user", "content": "hi"]])
    guard case .computer("c1", let actions, _)? = first.calls.first else {
      return expect(false, "No computer call")
    }
    expect(actions == [.click(.left, CGPoint(x: 3, y: 4), []), .wait] && first.text == "On it.")
    let second = try await socket.respond([["type": "computer_call_output", "call_id": "c1"]])
    expect(second.text == "Done." && second.calls.isEmpty && plain.connections == 1)
    let (one, two) = (plain.seen[0], plain.seen[1])
    expect(one["type"] as? String == "response.create" && one["previous_response_id"] == nil)
    expect(one["model"] as? String == "gpt-6.1-terra" && one["store"] as? Bool == false)
    expect(two["previous_response_id"] as? String == "r1")
    expect((two["input"] as? [Any])?.count == 1 && two["instructions"] != nil)

    // The connection dropped while nothing was going on.
    plain.drop()
    try await Task.sleep(for: .milliseconds(80))
    do {
      _ = try await socket.respond([])
      expect(false)
    } catch is ConversationLost {}
    expect(try await socket.respond([]).text == "Done." && plain.connections == 2)
    expect(plain.seen.last?["previous_response_id"] == nil)

    func failure(_ events: [[String: Any]]?, patience: Duration = .seconds(5)) async throws -> Error
    {
      let server = try Server { _, _ in events }
      let socket = ModelSocket(key: "test-key", url: await server.start(), patience: patience)
      do {
        _ = try await socket.respond([])
        fatalError("Expected a failure")
      } catch { return error }
    }
    func problem(_ code: String) -> [[String: Any]] {
      [["type": "error", "status": 400, "error": ["code": code, "message": "Details."]]]
    }
    expect(try await failure(problem("previous_response_not_found")) is ConversationLost)
    expect(try await failure(problem("websocket_connection_limit_reached")) is ConversationLost)
    let quota = try await failure(problem("insufficient_quota")) as? TaskFailure
    expect(quota?.message.contains("out of credit") == true)
    let unknown = try await failure(problem("other")) as? TaskFailure
    expect(unknown?.message.hasSuffix("Details.") == true)
    let cut = try await failure([["type": "response.incomplete", "response": [String: Any]()]])
    expect((cut as? Pause)?.message.contains("partway") == true)
    let slow = try await failure([], patience: .milliseconds(150))
    expect((slow as? Pause)?.message.contains("too long") == true)
    let closed = try await failure(nil)
    expect(closed is Pause || closed is ConversationLost, "\(closed)")

    // A bad key is refused before the connection opens.
    let web = try NWListener(
      using: {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        return parameters
      }())
    let port: UInt16 = await withCheckedContinuation { ready in
      web.newConnectionHandler = { link in
        link.start(queue: .global())
        link.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, _, _ in
          let asked = data.map { String(decoding: $0, as: UTF8.self) } ?? ""
          let status = asked.contains("Authorization: Bearer test-key") ? "401 No" : "500 Missing"
          link.send(
            content: Data("HTTP/1.1 \(status)\r\nContent-Length: 0\r\n\r\n".utf8),
            completion: .contentProcessed { _ in link.cancel() })
        }
      }
      web.stateUpdateHandler = { state in
        if case .ready = state {
          web.stateUpdateHandler = nil
          ready.resume(returning: web.port!.rawValue)
        }
      }
      web.start(queue: .global())
    }
    do {
      let socket = ModelSocket(key: "test-key", url: URL(string: "ws://127.0.0.1:\(port)")!)
      _ = try await socket.respond([])
      expect(false)
    } catch let failure as TaskFailure {
      expect(failure.message.contains("didn’t accept the API key"), failure.message)
    }
    expect(JSONSerialization.isValidJSONObject(ModelSocket.request([], previous: nil)))
  }
}
