import AppKit
import ApplicationServices
import ImageIO
import Synchronization

private func expect(
  _ value: Bool, _ about: @autoclosure () -> String = "", line: UInt = #line
) {
  if !value { fatalError("Picture test failed on line \(line). \(about())") }
}

// Parts of the screen that are kept, drawn or attached. Files go to a temporary
// folder that stands in for the user's own, and the file chooser is pretend.
@MainActor
enum PictureTests {
  static func run() async throws {
    let home = URL.temporaryDirectory.appending(path: "cueglide-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: home) }
    try files(home)
    try await drawings(home)
    places()
    giving()
    try marks()
    gaps()
    try await pen()
    try await choosing()
  }

  // A face of three thick lines on white.
  static func sketch(_ size: Int = 160) -> CGImage {
    let context = CGContext(
      data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpace(name: CGColorSpace.sRGB)!,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let box = CGRect(x: 0, y: 0, width: size, height: size)
    context.setFillColor(CGColor(gray: 1, alpha: 1))
    context.fill(box)
    context.setLineWidth(CGFloat(size) / 24)
    context.strokeEllipse(in: box.insetBy(dx: box.width / 8, dy: box.width / 8))
    for x in [0.38, 0.62] {
      context.strokeEllipse(
        in: CGRect(x: x * box.width - 5, y: box.width * 0.6, width: 10, height: 10))
    }
    return context.makeImage()!
  }

  private static func problem(_ work: () throws -> Void) -> String {
    do { try work() } catch { return (error as? TaskFailure)?.message ?? "\(error)" }
    return ""
  }

  private static func files(_ home: URL) throws {
    let files = FileManager.default
    for name in ["Desktop", "Documents/Work", ".ssh", "Library/Mail", "Elsewhere"] {
      try files.createDirectory(
        at: home.appending(path: name), withIntermediateDirectories: true)
    }
    for name in ["Documents/CV.pdf", ".ssh/id", "Library/Mail/Letter.txt", "Documents/.secret"] {
      try Data("text".utf8).write(to: home.appending(path: name))
    }
    try files.createSymbolicLink(
      at: home.appending(path: "Desktop/Away"),
      withDestinationURL: home.appending(path: "Elsewhere"))
    let temporary = home.appending(path: "Private")
    let pictures = Pictures(home: home, folder: temporary, trace: { _ in [] })
    func exists(_ path: String) -> Bool {
      files.fileExists(atPath: home.appending(path: path).path)
    }
    func type(_ url: URL) -> String {
      CGImageSourceCreateWithURL(url as CFURL, nil).flatMap(CGImageSourceGetType) as String? ?? ""
    }

    // Without a path it stays in memory. A file chooser gets a private copy.
    expect(
      try pictures.add(sketch(), as: "Photo") == "Photo"
        && !files.fileExists(atPath: temporary.path))
    let own = try pictures.file("photo")
    expect(own.isNew)
    pictures.begin()
    expect(try !pictures.file("photo").isNew)
    expect(own.isOwn && own.url.path.hasPrefix(temporary.path) && type(own.url) == "public.png")
    expect(try own.url.lastPathComponent == "Photo.png" && pictures.file("Photo").url == own.url)
    let folder = try files.attributesOfItem(atPath: own.url.deletingLastPathComponent().path)
    expect(folder[.posixPermissions] as? Int == 0o700)

    // The user gets a file where they want it, and never loses another one.
    expect(try pictures.add(sketch(), as: "~/Desktop/Photo.png") == "Photo.png")
    expect(try pictures.add(sketch(), as: "~/Desktop/Photo.png") == "Photo 2.png")
    expect(try pictures.add(sketch(), as: "~/Documents/Work/Face.jpg") == "Face.jpg")
    expect(try pictures.add(sketch(), as: "~/Desktop/Version 1.2") == "Version 1.2.png")
    expect(exists("Desktop/Photo.png") && exists("Desktop/Photo 2.png"))
    expect(type(home.appending(path: "Documents/Work/Face.jpg")) == "public.jpeg")
    let face = try pictures.file("Face")
    expect(face.isOwn && face.url.path.hasSuffix("Documents/Work/Face.jpg"))
    for path in [
      "/etc/Photo.png", "~/Photo.png", "~/.ssh/Photo.png", "~/Library/Photo.png",
      "~/Desktop/../.ssh/Photo.png", "~/Desktop/.Photo.png", "~/Desktop/Away/Photo.png",
    ] {
      let problem = problem { _ = try pictures.add(sketch(), as: path) }
      expect(problem.hasPrefix("a file can go to"), path + " " + problem)
    }
    expect(problem { _ = try pictures.add(sketch(), as: "~/Desktop/None/Photo.png") } != "")

    // A file of the user's can be attached, but nothing they keep out of sight.
    let mine = try pictures.file("~/Documents/CV.pdf")
    expect(!mine.isOwn && mine.url.lastPathComponent == "CV.pdf")
    for path in [
      "~/.ssh/id", "~/Library/Mail/Letter.txt", "~/Documents/.secret", "~/Documents",
      "~/Documents/None.pdf", "~/Desktop/../.ssh/id",
    ] {
      expect(problem { _ = try pictures.file(path) }.hasPrefix("there is no file"), path)
    }
    expect(problem { _ = try pictures.file("CV") }.hasPrefix("there is no picture called “CV”."))

    // The oldest one makes room.
    for name in ["A", "B", "C", "D"] { _ = try pictures.add(sketch(), as: name) }
    expect(problem { _ = try pictures.file("Face") } != "")
    // A form can still need what an earlier session gave it, but not for days.
    for isOld in [false, true] {
      let next = Pictures(home: home, folder: temporary, trace: { _ in [] })
      _ = try next.add(sketch(), as: "Photo")
      if isOld {
        try files.setAttributes(
          [.modificationDate: Date(timeIntervalSinceNow: -2 * 24 * 3600)],
          ofItemAtPath: own.url.deletingLastPathComponent().path)
      }
      let new = try next.file("Photo").url
      expect(files.fileExists(atPath: own.url.path) != isOld)
      expect(files.fileExists(atPath: new.path) && new != own.url)
    }
  }

  private static func drawings(_ home: URL) async throws {
    let count = Mutex(0)
    let folder = home.appending(path: "Private")
    func pictures() -> Pictures {
      Pictures(home: home, folder: folder) { image in
        count.withLock { $0 += 1 }
        return [[.zero, CGPoint(x: 1, y: CGFloat(image.width) / 1000)]]
      }
    }
    // Its lines get a head start, and are worked out once.
    let own = pictures()
    _ = try own.add(sketch(100), as: "Photo")
    for name in ["photo", "Photo.png"] {
      let (lines, ratio) = try await own.lines(name)
      // Only the part with lines in it, a tenth of the height here.
      expect(lines == [[.zero, CGPoint(x: 1, y: 1)]] && ratio == 10, "\(lines) \(ratio)")
    }
    expect(count.withLock { $0 } == 1)
    // A screenshot for the user usually isn’t drawn.
    _ = try own.add(sketch(200), as: "~/Desktop/Mine.png")
    try await Task.sleep(for: .milliseconds(20))
    expect(count.withLock { $0 } == 1)
    for _ in 0..<2 {
      expect(try await own.lines("Mine").ratio == 5)
    }
    expect(count.withLock { $0 } == 2)

    // Two pictures of one name. The path says which one.
    _ = try own.add(sketch(300), as: "Mine")
    expect(try await own.lines("~/Desktop/Mine.png").ratio == 5)
    expect(try own.file("~/Desktop/Mine.png").isOwn == false && own.file("Mine").isOwn)
    let other = pictures()
    expect(try await other.lines("~/Desktop/Mine.png").ratio == 5)
    for name in ["Mona", "~/Documents/CV.pdf", "~/Desktop/None.png"] {
      do {
        _ = try await other.lines(name)
        expect(false, name)
      } catch is TaskFailure {}
    }
  }

  private static func places() {
    let area = CGRect(x: 100, y: 0, width: 1000, height: 600)
    // A portrait goes next to the panel in the corner, and a wide picture above it.
    let panel = CGRect(x: 760, y: 500, width: 400, height: 150)
    func space(_ ratio: CGFloat, _ obstacles: CGRect...) -> CGRect? {
      Pictures.space(in: area, besides: obstacles, ratio: ratio)
    }
    expect(space(1) == area)
    expect(space(0.8, panel) == CGRect(x: 100, y: 0, width: 660, height: 600))
    expect(space(2, panel) == CGRect(x: 100, y: 0, width: 1000, height: 500))
    // The buttons along the top and the left.
    let buttons = (0..<12).map { CGRect(x: 400 + $0 * 40, y: 10, width: 36, height: 36) }
    let sides = (0..<8).map { CGRect(x: 110, y: 100 + $0 * 40, width: 36, height: 36) }
    let free = Pictures.space(in: area, besides: buttons + sides + [panel], ratio: 0.8)
    expect(free == CGRect(x: 146, y: 46, width: 614, height: 554), "\(String(describing: free))")
    expect(space(1, area.insetBy(dx: -5, dy: -5)) == nil)

    let lines = [[CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 1)], [], [CGPoint(x: 0.5, y: 0.5)]]
    expect(
      Pictures.fit(lines, ratio: 0.5, into: area) == [
        [CGPoint(x: 450, y: 0), CGPoint(x: 750, y: 600)], [CGPoint(x: 600, y: 300)],
      ])

    // A small person in a large photo fills the paper too. One straight line has no
    // shape to go by.
    let person = [[CGPoint(x: 0.5, y: 0.25), CGPoint(x: 0.75, y: 0.75)]]
    let (part, ratio) = Pictures.trim(person, ratio: 1.5)
    expect(part == [[.zero, CGPoint(x: 1, y: 1)]] && ratio == 0.75, "\(part) \(ratio)")
    let flat = [[CGPoint(x: 0.2, y: 0.5), CGPoint(x: 0.9, y: 0.5)]]
    expect(Pictures.trim(flat, ratio: 1.5) == (flat, 1.5) && Pictures.trim([], ratio: 2) == ([], 2))

    // The model is off by a few pixels. The page knows where the photo ends.
    let photo = CGRect(x: 200, y: 200, width: 300, height: 300)
    expect(Pictures.snap(photo.insetBy(dx: 12, dy: 20), to: photo) == photo)
    for other in [
      CGRect(x: 220, y: 220, width: 80, height: 80), CGRect(x: 0, y: 0, width: 900, height: 900),
      CGRect(x: 600, y: 200, width: 300, height: 300),
    ] { expect(Pictures.snap(other, to: photo) == nil, "\(other)") }
  }

  // Lines that are as thin as the thinnest pen.
  private static func marks() throws {
    func page(_ draw: (CGContext) -> Void) -> CGImage {
      let context = CGContext(
        data: nil, width: 300, height: 200, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
      context.setFillColor(CGColor(gray: 1, alpha: 1))
      context.fill(CGRect(x: 0, y: 0, width: 300, height: 200))
      // Counted from the top, like the picture.
      context.translateBy(x: 0, y: 200)
      context.scaleBy(x: 1, y: -1)
      context.setLineWidth(1)
      context.setStrokeColor(CGColor(gray: 0.3, alpha: 1))
      draw(context)
      return context.makeImage()!
    }
    let line = [CGPoint(x: 40, y: 50), CGPoint(x: 120, y: 60), CGPoint(x: 200, y: 150)]
    let empty = page { _ in }
    func marked(_ shift: CGFloat) -> CGImage {
      page { context in
        context.addLines(between: line.map { CGPoint(x: $0.x + shift, y: $0.y) })
        context.strokePath()
      }
    }
    func shows(_ line: [CGPoint], _ before: CGImage, _ after: CGImage) -> Bool {
      Pixels.shows(line, before, after) != nil
    }
    expect(shows(line, empty, marked(0)) && shows(line, empty, marked(3)))
    expect(!shows(line, empty, empty) && !shows(line, marked(0), marked(0)))
    expect(!shows(line, empty, marked(30)))
    // A box, such as a selection, is no line.
    let box = page { $0.stroke(CGRect(x: 40, y: 50, width: 160, height: 100)) }
    expect(!shows(line, empty, box))
    // Whether one is still there, on paper of any color. Another line that crosses
    // it is not enough.
    expect(Pixels.has(line, marked(0)) && Pixels.has(line, marked(3)))
    expect(!Pixels.has(line, empty) && !Pixels.has(line, marked(30)) && !Pixels.has(line, box))
    let dark = page { context in
      context.setFillColor(gray: 0.1, alpha: 1)
      context.fill(CGRect(x: 0, y: 0, width: 300, height: 200))
      context.setStrokeColor(gray: 0.8, alpha: 1)
      context.addLines(between: line)
      context.strokePath()
    }
    expect(Pixels.has(line, dark) && !Pixels.has(line.map { CGPoint(x: $0.x, y: 190) }, dark))
    // A yellow pen on white.
    let yellow = page { context in
      context.setLineWidth(3)
      context.setStrokeColor(red: 1, green: 0.95, blue: 0.3, alpha: 1)
      context.addLines(between: line)
      context.strokePath()
    }
    expect(Pixels.has(line, yellow))
    // At the very edge, and off it.
    let edge = [CGPoint(x: 0, y: 0), CGPoint(x: 299, y: 199)]
    let across = page { context in
      context.addLines(between: edge)
      context.strokePath()
    }
    expect(shows(edge, empty, across))
    expect(!shows([CGPoint(x: 900, y: 900)], empty, across))
    expect(Pixels.has(edge, across) && !Pixels.has([CGPoint(x: 900, y: 900)], across))
    let beyond = [CGPoint(x: 200, y: 100), CGPoint(x: 330, y: 180)]
    let most = page { context in
      context.addLines(between: beyond)
      context.strokePath()
    }
    expect(shows(beyond, empty, most) && !shows(beyond, most, most))

    // Squares on the paper are no lines, once it knows the pen.
    func squared(_ draw: (CGContext) -> Void) -> CGImage {
      page { context in
        context.saveGState()
        context.setStrokeColor(gray: 0.85, alpha: 1)
        for x in stride(from: 0, to: 300, by: 20) {
          context.stroke(CGRect(x: x, y: -1, width: 20, height: 300))
          context.stroke(CGRect(x: -1, y: x, width: 400, height: 20))
        }
        context.restoreGState()
        draw(context)
      }
    }
    let squares = squared { _ in }
    let drawn = squared { context in
      context.addLines(between: line)
      context.strokePath()
    }
    let pen = Pixels.shows(line, squares, drawn) ?? 0
    expect(pen > 100 && Pixels.has(line, drawn, pen: pen) && !Pixels.has(line, squares, pen: pen))
    expect(Pixels.gaps(in: line, drawn, pen: pen).isEmpty)
    expect(Pixels.gaps(in: line, squares, pen: pen) == [line])
  }

  // Which words hand over a picture of the screen without another question.
  private static func giving() {
    func gives(_ said: String, _ last: String = "") -> Bool {
      Giving(Risk.words(said)).hasPicture(after: Risk.words(last))
    }
    for said in [
      "Add the photo here", "Put the picture in my story", "Send Ana the photo",
      "Upload this photo to the sketch site", "Attach a screenshot of the chart",
      "Take a screenshot of the chart and attach it to the email", "Drop the photo here",
      "Open Paper, draw this photo there and attach it", "Can you upload that picture, please?",
      "Take a screenshot and send it to Ana", "Screenshot the chart and send it to Ana",
      "Find a photo of Einstein and share it with Ana", "Look at this photo and post it",
      "Crop the logo and insert it at the top", "Email the picture of the chart to Sam",
      "Search for this photo on Google", "Search Google for this image", "Use this photo",
      "Convert this photo to a sketch", "Turn this picture into a sketch",
      "Fill in the form with my name and add this photo", "Attach my CV and the photo",
    ] { expect(gives(said), said) }
    for said in [
      "Fill in this form", "Look at this photo", "Don’t add a photo", "Save this photo",
      "Search for a photo of the Eiffel Tower", "Search for the photo of Ana", "Upload it here",
      "Change the image size", "Add the photo size", "Use the photo filter", "Put this there",
      "Message Ana about the photo", "Message Ana about the new photo", "Share the photo album",
      "Send Ana a message that the photo is nice", "Post a comment on the photo",
      "Send me a photo of the chart", "Open Ana’s post with the photo", "Draw this photo",
      "Open the email with the photo", "Write Ana that the photo is nice and send it",
      "Reply to the comment on the photo and send it", "Submit the form and open the photo",
      "Save this photo, but don’t upload it",
    ] { expect(!gives(said), said) }
    let shot = "Take a screenshot of the chart"
    for said in [
      "Upload it here", "Send it to Ana", "Now put it in the post", "Attach the file",
      "Upload that", "Add it to my story", "Use it as my avatar", "Send Ana this",
    ] {
      expect(gives(said, shot), said)
      expect(!gives(said) && !gives(said, "Write Ana that the photo is nice"), said)
    }
    for said in [
      "Search for flights to Lima", "Add milk to my list", "Turn it off", "Turn it on",
      "Send a message that it works", "If it works, send Ana a message", "Post this comment",
      "Search for it", "Message Ana", "Don’t send it", "Upload the form and open it",
    ] { expect(!gives(said, shot), said) }
  }

  // A busy app takes in only some points of a line and goes straight on from there.
  private static func gaps() {
    let circle = (0...40).map { step in
      let angle = Double(step) / 20 * .pi
      return CGPoint(x: 150 + 80 * cos(angle), y: 100 + 80 * sin(angle))
    }
    func paper(_ lines: [[CGPoint]]) -> CGImage {
      let context = CGContext(
        data: nil, width: 300, height: 200, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
      context.setFillColor(gray: 1, alpha: 1)
      context.fill(CGRect(x: 0, y: 0, width: 300, height: 200))
      context.concatenate(CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: 200))
      context.setStrokeColor(gray: 0, alpha: 1)
      for line in lines {
        context.addLines(between: line)
        context.strokePath()
      }
      return context.makeImage()!
    }
    expect(Pixels.gaps(in: circle, paper([circle])).isEmpty)
    // Hardly to be seen.
    expect(Pixels.gaps(in: circle, paper([Array(circle[...10] + circle[12...])])).isEmpty)
    let cut = Array(circle[...10] + circle[20...])
    let gaps = Pixels.gaps(in: circle, paper([cut]))
    expect(gaps.count == 1 && gaps[0].count > 7, "\(gaps)")
    // The rest is there with it, and it keeps to the line.
    expect(Pixels.gaps(in: circle, paper([cut] + gaps)).isEmpty)
    expect(gaps[0].allSatisfy { abs(hypot($0.x - 150, $0.y - 100) - 80) < 1 })
    expect(Pictures.length(gaps) < 126 && Pictures.length(gaps) > 60)
    let straight = [CGPoint(x: 20, y: 10), CGPoint(x: 280, y: 10)]
    let halves = [[straight[0], CGPoint(x: 140, y: 10)], [CGPoint(x: 156, y: 10), straight[1]]]
    expect(Pixels.gaps(in: straight, paper(halves)).isEmpty)
    // The end, the start, both, and a short line that is missing altogether.
    let arc = Array(circle[...20])
    expect(Pixels.gaps(in: arc, paper([Array(arc[...10])])).map(\.last) == [arc[20]])
    expect(Pixels.gaps(in: arc, paper([Array(arc[10...])])).map(\.first) == [arc[0]])
    expect(Pixels.gaps(in: arc, paper([Array(arc[7...13])])).count == 2)
    let short = [CGPoint(x: 20, y: 20), CGPoint(x: 26, y: 22)]
    expect(Pixels.gaps(in: short, paper([circle])) == [short])
    let dot = [CGPoint(x: 20, y: 20)]
    expect(Pixels.gaps(in: dot, paper([circle])) == [dot + dot])
  }

  private static func pen() async throws {
    var events: [(type: CGEventType, at: CGPoint, time: TimeInterval)] = []
    func hands() -> Hands {
      Hands { events.append(($0.type, $0.location, ProcessInfo.processInfo.systemUptime)) }
    }
    let line = (0..<12).map { CGPoint(x: 100 + $0 * 10, y: 50) }
    let frame = 0.006
    func draw(_ line: [CGPoint], with hands: Hands, while keepGoing: () -> Bool) async throws -> Int
    {
      events = []
      return try await hands.stroke(line, frame: .seconds(frame), keepGoing: keepGoing)
    }
    // Down once and up once, and no two points in one frame.
    expect(try await draw(line, with: hands()) { true } == 12)
    expect(events.map(\.at) == [line[0]] + line + [line[11]])
    expect(
      events.map(\.type) == [.mouseMoved, .leftMouseDown]
        + Array(repeating: .leftMouseDragged, count: 11) + [.leftMouseUp])
    let times = events.dropFirst(2).dropLast().map(\.time)
    expect(zip(times, times.dropFirst()).allSatisfy { $1 - $0 > frame / 3 }, "\(times)")
    expect(times.last! - times.first! > frame * 9.5, "\(times)")
    // An app that is busy gets the next point when it is back.
    events = []
    var asked: [CGPoint] = []
    let done = try await hands().stroke(
      line, frame: .seconds(frame),
      taken: { point in
        expect(events.last?.at == point && events.count == asked.count + 2)
        asked.append(point)
        if asked.count == 4 { try? await Task.sleep(for: .milliseconds(80)) }
      }, keepGoing: { true })
    expect(done == 12 && asked == Array(line.dropLast()), "\(asked)")
    expect(events.map(\.at) == [line[0]] + line + [line[11]])
    expect(events[5].time - events[4].time > 0.07, "\(events.map(\.time))")
    // It lets go where it is, and says how far it got.
    expect(try await draw(line, with: hands()) { events.count < 6 } == 5)
    expect(events.count == 7 && events.last?.type == .leftMouseUp && events.last?.at == line[4])
    expect(try await draw(line, with: hands()) { false } == 0 && events.isEmpty)
    expect(try await draw([line[0]], with: hands()) { true } == 1 && events.count == 3)
    // The panel went away while the pen was down.
    let stopped = hands()
    do {
      _ = try await draw(line, with: stopped) {
        if events.count == 6 { stopped.stop() }
        return true
      }
      expect(false)
    } catch is TaskFailure {}
    expect(events.count == 7 && events.last?.type == .leftMouseUp)
  }

  // The window that macOS shows for choosing a file, as far as it matters here.
  private static func choosing() async throws {
    typealias Node = SampleForm.Node
    let file = URL(filePath: "/Users/ana/Documents/CV.pdf")
    @MainActor
    final class Chooser {
      let button = Node(kAXButtonRole, "Open")
      let search = Node(kAXTextFieldRole)
      let sheet: Node
      let app: SampleForm
      let path = Node(kAXTextFieldRole)
      var goes = true
      // Those that fail shouldn’t take long. The others can, on a busy Mac.
      var patience = 5.0
      // The user takes over after that many characters.
      var stops = Int.max
      var has = "/Users/ana/Documents/CV.pdf"
      // What Return selects in the list of files.
      var selects: () -> Void = {}
      // Where the keys for a path lead, and what the field adds to one.
      var field: Node?
      var rest = ""
      var keys: [String] = []

      init(isSheet: Bool) {
        search.about[kAXSubroleAttribute] = "AXSearchField" as CFString
        button.about[kAXIdentifierAttribute] = "OKButton" as CFString
        button.about[kAXEnabledAttribute] = kCFBooleanFalse
        sheet = Node(
          isSheet ? kAXSheetRole : kAXGroupRole, "", [Node(kAXGroupRole, "", [search, button])])
        sheet.about[kAXIdentifierAttribute] = "open-panel" as CFString
        app = SampleForm([Node(kAXButtonRole, "Upload"), sheet])
        app.focused = search
        field = path
        button.action = { [unowned self] in app.window.children.removeAll { $0 === self.sheet } }
      }

      func press(_ names: [String]) {
        keys.append(names.joined(separator: "+"))
        switch names {
        case ["CMD", "SHIFT", "G"]: app.focused = field
        case ["DELETE"]: path.text = String(path.text.prefix(path.selection.location))
        case ["CMD", "A"]: path.text = ""
        case ["ENTER"]:
          app.focused = search
          selects()
          if path.text == has { button.about[kAXEnabledAttribute] = kCFBooleanTrue }
        default: break
        }
      }

      func pick(_ file: URL) async throws -> String {
        let chooser = FileChooser(
          access: app, focused: { self.app.focused?.element },
          keepGoing: { self.goes && self.path.text.count < self.stops },
          press: { self.press($0) },
          type: {
            // The field isn't part of the window here.
            self.path.text.append($0)
            self.path.selection = NSRange(location: self.path.text.utf16.count, length: 0)
            if self.path.text == file.path { self.path.text += self.rest }
          }, patience: patience)
        do { try await chooser.pick(file) } catch let failure as TaskFailure {
          return failure.message
        }
        return ""
      }
    }

    for isSheet in [true, false] {
      let chooser = Chooser(isSheet: isSheet)
      chooser.app.window.children.append(chooser.path)
      let problem = try await chooser.pick(file)
      expect(problem == "" && chooser.keys == ["CMD+SHIFT+G", "ENTER"], problem)
      expect(chooser.app.log == ["press Open"] && chooser.path.text == file.path)
    }
    // Not there, not in this folder, and no field to type in.
    let none = Chooser(isSheet: true)
    none.app.window.children.removeAll()
    none.patience = 0.2
    expect(try await none.pick(file).hasPrefix("no file chooser is open."))
    let gone = Chooser(isSheet: true)
    gone.app.window.children.append(gone.path)
    gone.has = ""
    gone.patience = 0.2
    expect(try await gone.pick(file) == "the file chooser doesn’t take “CV.pdf”.")
    let longer = Chooser(isSheet: true)
    longer.app.window.children.append(longer.path)
    longer.rest = " (old).pdf"
    expect(try await longer.pick(file) == "")
    expect(longer.keys == ["CMD+SHIFT+G", "DELETE", "ENTER"] && longer.path.text == file.path)
    let stuck = Chooser(isSheet: true)
    stuck.app.window.children.append(stuck.path)
    stuck.button.action = {}
    stuck.patience = 0.2
    expect(try await stuck.pick(file) == "the file chooser is still open.")
    // Without a field for a path, nothing may be typed: not in the field the
    // user was in, and not in a search.
    let page = Node(kAXTextFieldRole, "Name")
    for (before, after) in [(false, false), (true, true), (true, false)] {
      let odd = Chooser(isSheet: true)
      odd.app.window.children += [page, odd.path]
      odd.app.focused = before ? page : nil
      odd.field = after ? page : before ? nil : odd.search
      odd.patience = 0.2
      expect(try await odd.pick(file).hasPrefix("the file chooser opened no field for a path."))
      expect(odd.path.text == "" && odd.keys == ["CMD+SHIFT+G"])
    }
    // The user goes first.
    let taken = Chooser(isSheet: true)
    taken.goes = false
    expect(try await taken.pick(file) == "the user took over.")
    // That can leave the field open, with half a path in it.
    let again = Chooser(isSheet: true)
    again.app.window.children.append(again.path)
    again.stops = 6
    expect(try await again.pick(file) == "the user took over." && again.path.text == "/Users")
    again.stops = .max
    expect(try await again.pick(file) == "" && again.path.text == file.path)
    expect(again.keys == ["CMD+SHIFT+G", "CMD+A", "ENTER"], "\(again.keys)")

    // Another file was selected, so an enabled button proves nothing.
    for (role, list) in [
      (kAXOutlineRole, kAXSelectedRowsAttribute), (kAXListRole, kAXSelectedChildrenAttribute),
    ] {
      for (name, isRight) in [("Old.pdf", false), ("CV.pdf", true)] {
        let other = Chooser(isSheet: true)
        other.app.window.children.append(other.path)
        other.button.about[kAXEnabledAttribute] = kCFBooleanTrue
        let rows = ["Old.pdf", name].map { name in
          let text = Node(kAXStaticTextRole)
          text.about[kAXValueAttribute] = name as CFString
          return Node(kAXRowRole, "", [Node(kAXCellRole, "", [text])])
        }
        let files = Node(role, "", rows)
        files.about[list] = [rows[0].element] as NSArray
        other.sheet.children.append(files)
        other.selects = {
          Task {
            try? await Task.sleep(for: .milliseconds(50))
            files.about[list] = [rows[1].element] as NSArray
          }
        }
        if !isRight { other.patience = 0.2 }
        let problem = try await other.pick(file)
        expect(problem == (isRight ? "" : "the file chooser doesn’t take “CV.pdf”."), problem)
        expect(other.app.log == (isRight ? ["press Open"] : []))
      }
    }
  }
}
