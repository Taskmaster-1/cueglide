import AppKit

// A visible, disposable browser with a private pipe. Never attach to an existing
// profile or expose a debugging port. The model never supplies scripts or URLs.
@MainActor
final class BrowserSession: DrawingPage {
  // Snapshot before launching our disposable instance. A browser with no
  // open LinkedIn tab can still hold a signed-in session.
  let personalBrowsers: [String]
  private let process = Process()
  private let pipe: AgentPipe
  private let folder = FileManager.default.temporaryDirectory.appending(
    path: "Cueglide-Browser-" + UUID().uuidString)
  private var sequence = 0
  private var session = ""
  private var tab = ""
  // A page that loads in a tab behind this one.
  private var next: (url: URL, tab: String, session: String)?
  private var expected: URL?
  private var closed = false
  private var input = UserInput()

  // The user can keep working in other apps while a public search is running.
  var interrupted: Bool {
    if NSWorkspace.shared.frontmostApplication?.processIdentifier != process.processIdentifier {
      input.reset()
    }
    return input.activity == .input
  }
  func settled() { input.reset() }
  func pause(_ milliseconds: Int) async throws {
    try await Task.sleep(for: .milliseconds(milliseconds))
  }

  // Tests bring their own program, which stays out of sight.
  init(_ program: URL? = nil, _ options: [String] = []) throws {
    let workspace = NSWorkspace.shared
    let ids = BrowserTabs.ids
    let preferred = workspace.urlForApplication(toOpen: URL(string: "https://example.org")!)
      .flatMap { Bundle(url: $0)?.bundleIdentifier }
    let order = ids.filter { $0 == preferred } + ids.filter { $0 != preferred }
    personalBrowsers = order.filter {
      !NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty
    }
    guard
      let bin = program
        ?? order.compactMap({ workspace.urlForApplication(withBundleIdentifier: $0) })
        .compactMap({ Bundle(url: $0)?.executableURL }).first
    else { throw TaskFailure("Browser drawing needs Brave, Chrome or Edge on this Mac.") }
    let input = Pipe()
    let output = Pipe()
    process.executableURL = URL(filePath: "/bin/sh")
    process.arguments =
      [
        "-c", #"exec "$@" 3<&0 4>&1 </dev/null >/dev/null"#, "cueglide-browser",
        bin.path, "--remote-debugging-pipe", "--user-data-dir=" + folder.path,
        "--no-first-run", "--no-default-browser-check", "--disable-sync", "--disable-extensions",
        "--disable-notifications", "--window-position=35,30", "--window-size=1240,820",
      ] + options + ["about:blank"]
    process.standardInput = input
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    process.environment = ProcessInfo.processInfo.environment.filter {
      ["HOME", "PATH", "TMPDIR", "LANG", "USER", "LOGNAME", "__CF_USER_TEXT_ENCODING"].contains(
        $0.key)
    }
    pipe = AgentPipe(output.fileHandleForReading, input.fileHandleForWriting, delimiter: 0)
    try FileManager.default.createDirectory(
      at: folder, withIntermediateDirectories: false,
      attributes: [.posixPermissions: 0o700])
    do {
      try process.run()
      try Self.tidy(folder, after: process.processIdentifier)
      _ = try call("Browser.setDownloadBehavior", ["behavior": "deny"])
      let targets = try call("Target.getTargets")["targetInfos"] as? [AgentJSON] ?? []
      guard let target = targets.first(where: { $0["type"] as? String == "page" }),
        let id = target["targetId"] as? String
      else { throw TaskFailure("No browser tab available.") }
      (tab, session) = (id, try attach(id))
      _ = try call("Page.bringToFront")
      show()
      self.input.reset()
    } catch {
      close()
      throw TaskFailure("Couldn’t start an isolated drawing tab in \(bin.lastPathComponent).")
    }
  }

  // The panel can end this helper at any moment. A small script stays behind,
  // waits for the browser to close and deletes what it stored.
  static func tidy(_ folder: URL, after browser: pid_t) throws {
    let script = Process()
    script.executableURL = URL(filePath: "/bin/sh")
    script.arguments = [
      "-c",
      #"""
      trap '' HUP INT TERM
      while kill -0 "$1" 2>/dev/null; do
        kill -0 "$2" 2>/dev/null || { left=$((left + 1)); [ "$left" -lt 20 ] || kill -9 "$1"; }
        sleep 0.5
      done
      rm -rf -- "$3"
      """#, "cueglide-tidy", String(browser), String(getpid()), folder.path,
    ]
    script.standardInput = FileHandle.nullDevice
    script.standardOutput = FileHandle.nullDevice
    script.standardError = FileHandle.nullDevice
    try script.run()
  }

  func show() {
    NSRunningApplication(processIdentifier: process.processIdentifier)?.activate(options: [])
  }

  func close() {
    guard !closed else { return }
    closed = true
    try? pipe.output.close()
    if process.isRunning { process.terminate() }
    // The CLI exits immediately after the task. Finish cleanup before returning.
    let deadline = Date().addingTimeInterval(3)
    while process.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.02) }
    if !process.isRunning { try? FileManager.default.removeItem(at: folder) }
  }

  // The answer to this comes along with the one to the next call.
  private func send(_ method: String, _ params: AgentJSON) throws {
    sequence += 1
    var command: AgentJSON = ["id": sequence, "method": method, "params": params]
    if !session.isEmpty && !method.hasPrefix("Target.") { command["sessionId"] = session }
    pipe.deadline = Date().addingTimeInterval(15)
    try pipe.send(command)
  }

  private func call(_ method: String, _ params: AgentJSON = [:]) throws -> AgentJSON {
    try send(method, params)
    while true {
      let result = try pipe.read()
      guard result["id"] as? Int == sequence else { continue }
      guard let value = result["result"] as? AgentJSON else {
        throw TaskFailure("The browser couldn’t complete \(method).")
      }
      return value
    }
  }

  private func attach(_ tab: String) throws -> String {
    let result = try call("Target.attachToTarget", ["targetId": tab, "flatten": true])
    guard let session = result["sessionId"] as? String else {
      throw TaskFailure("No browser tab available.")
    }
    return session
  }

  // It is only quicker this way. Without it, the page loads when it is needed.
  func prepare(_ url: URL) {
    guard next == nil, Self.allowed(url),
      let made = try? call(
        "Target.createTarget", ["url": url.absoluteString, "background": true]),
      let tab = made["targetId"] as? String
    else { return }
    if let session = try? attach(tab) {
      next = (url, tab, session)
    } else {
      _ = try? call("Target.closeTarget", ["targetId": tab])
    }
  }

  // Only fixed expressions in the app use this interface. Page text is data.
  func read(_ expression: String) throws -> AgentJSON {
    let result = try call("Runtime.evaluate", ["expression": expression, "returnByValue": true])
    guard let object = result["result"] as? AgentJSON, let value = object["value"] as? AgentJSON
    else { throw TaskFailure("The page changed. Stopped.") }
    return value
  }

  func navigate(_ url: URL) async throws {
    guard Self.allowed(url) else { throw TaskFailure("That site is outside the drawing task.") }
    expected = url
    var isPrepared = next?.url == url
    func load() async throws {
      // A connection that breaks off often works the second time.
      for wait in [0, 500] {
        try await pause(wait)
        if try call("Page.navigate", ["url": url.absoluteString])["errorText"] == nil { return }
      }
      throw TaskFailure("The browser couldn’t load the page.")
    }
    if let next, isPrepared {
      let old = tab
      (tab, session) = (next.tab, next.session)
      self.next = nil
      _ = try call("Page.bringToFront")
      _ = try? call("Target.closeTarget", ["targetId": old])
    } else {
      try await load()
    }
    for attempt in 0..<60 {
      try await Task.sleep(for: .milliseconds(isPrepared && attempt == 0 ? 50 : 250))
      guard let info = try? read("({url:location.href, ready:document.readyState})"),
        let address = info["url"] as? String, let final = URL(string: address),
        info["ready"] as? String != "loading"
      else { continue }
      if final.host == url.host && final.path == url.path {
        if !isPrepared || attempt > 0 { try await Task.sleep(for: .milliseconds(1400)) }
        return
      }
      // It didn’t get through in the background.
      if isPrepared, final.scheme != "about" || attempt > 4 {
        isPrepared = false
        try await load()
        continue
      }
      // Skip login walls and redirects. Never interact with them.
      if attempt > 6 { break }
    }
    throw TaskFailure("The page didn’t load. Check the browser connection.")
  }

  static func allowed(_ url: URL) -> Bool {
    guard url.scheme == "https", url.user == nil, url.password == nil, url.port == nil else {
      return false
    }
    switch url.host {
    case "www.bing.com": return ["/images/search", "/search"].contains(url.path)
    case "github.com":
      if url.path == "/search" {
        return URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.contains(
          URLQueryItem(name: "type", value: "users")) == true
      }
      return BrowserSearch.profile(url) != nil
    case "in.linkedin.com", "www.linkedin.com": return BrowserSearch.profile(url) != nil
    case "en.wikipedia.org": return url.path.hasPrefix("/wiki/") && !url.path.contains(":")
    case "wavespeed.ai": return url.path == "/free-tools/sketchpad"
    default: return false
    }
  }

  func check() throws {
    let info = try read("({url:location.href, visible:!document.hidden})")
    if info["visible"] as? Bool != true {
      // macOS also marks a fully covered window hidden. The private pipe
      // still addresses only our tab. Stop if another tab was opened.
      let targets = try call("Target.getTargets")["targetInfos"] as? [AgentJSON] ?? []
      let count = targets.count { $0["type"] as? String == "page" }
      guard count == (next == nil ? 1 : 2) else {
        throw TaskFailure("The browser switched tabs. Stopped.")
      }
    }
    guard let address = info["url"] as? String,
      let url = URL(string: address), Self.allowed(url), url.host == expected?.host,
      url.path == expected?.path
    else { throw TaskFailure("The active page changed. Stopped.") }
  }

  func snapshot(_ area: CGRect, png: Bool, isPhoto: Bool) throws -> Data {
    try check()
    // Over the paper, the page shows a pointer that would be in the picture.
    if !isPhoto { try mouse("mouseMoved", CGPoint(x: 1, y: 1), down: false) }
    var params: AgentJSON = ["format": png ? "png" : "jpeg", "captureBeyondViewport": false]
    if !png { params["quality"] = 88 }
    let offset = try read("({x:scrollX,y:scrollY,density:devicePixelRatio})")
    // A photo has more pixels than an ordinary display shows of it.
    let density = offset["density"] as? CGFloat ?? 1
    params["clip"] = [
      "x": area.minX + (offset["x"] as? CGFloat ?? 0),
      "y": area.minY + (offset["y"] as? CGFloat ?? 0), "width": area.width,
      "height": area.height, "scale": isPhoto ? max(1, 2 / density) : 1,
    ]
    guard let encoded = try call("Page.captureScreenshot", params)["data"] as? String,
      let data = Data(base64Encoded: encoded)
    else { throw TaskFailure("Couldn’t capture the browser tab.") }
    return data
  }

  // The page answers a movement with its next frame. It asks for all the points in
  // between, so there is no need to wait for that every time.
  private func mouse(_ type: String, _ point: CGPoint, down: Bool, waits: Bool = true) throws {
    let event: AgentJSON = [
      "type": type, "x": point.x, "y": point.y,
      "button": "left", "buttons": down ? 1 : 0, "clickCount": type == "mouseMoved" ? 0 : 1,
    ]
    if waits {
      _ = try call("Input.dispatchMouseEvent", event)
    } else {
      try send("Input.dispatchMouseEvent", event)
    }
  }

  func click(_ point: CGPoint) throws {
    try check()
    try mouse("mousePressed", point, down: true)
    try mouse("mouseReleased", point, down: false)
  }

  func drag(_ path: [CGPoint], step: CGFloat, keepGoing: () -> Bool) async throws -> Bool {
    guard let first = path.first, keepGoing() else { return false }
    try check()
    var here = first
    try mouse("mouseMoved", first, down: false, waits: false)
    try mouse("mousePressed", first, down: true, waits: false)
    // By then the page has taken in the whole line.
    defer { try? mouse("mouseReleased", here, down: false) }
    let clock = ContinuousClock()
    var due = clock.now
    for point in path.dropFirst() {
      let origin = here
      let count = max(1, Int(ceil(hypot(point.x - origin.x, point.y - origin.y) / step)))
      for n in 1...count {
        guard keepGoing() else { return false }
        let part = CGFloat(n) / CGFloat(count)
        here = CGPoint(
          x: origin.x + part * (point.x - origin.x), y: origin.y + part * (point.y - origin.y))
        try mouse("mouseMoved", here, down: true, waits: false)
        due = max(due, clock.now - .milliseconds(4)) + .milliseconds(4)
        try await Task.sleep(until: due, tolerance: .zero, clock: clock)
      }
    }
    return true
  }
}
