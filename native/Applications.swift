import AppKit

// Only labels and positions in this session's catalog cross the pipe.
// Application URLs and running process identities stay with this helper.
@MainActor
enum Applications {
  private struct Label: Encodable {
    let name: String
    let aliases: [String]
    let identifier: String
    let running: Bool
    let folder: String
  }

  private struct Target {
    let label: Label
    let url: URL
    let fileID: NSObject
    let running: NSRunningApplication?
  }

  private struct Icon: Encodable {
    let index: Int
    let pixels: Data
  }

  private static func send<T: Encodable>(_ type: String, _ value: T) {
    guard let data = try? JSONEncoder().encode(value) else { return }
    var message = Data("{\"type\":\"\(type)\",\"text\":".utf8)
    message.append(data)
    message.append(Data("}\n".utf8))
    FileHandle.standardOutput.write(message)
  }

  // Ask Foundation for the local, user and system application roots. This
  // includes OS-mounted applications. Don't descend into packages or links.
  private static var cachedPaths: (expires: TimeInterval, urls: Set<URL>)?

  static func prepareCatalog() { _ = installed() }

  private static func installed() -> Set<URL> {
    let now = ProcessInfo.processInfo.systemUptime
    if let cache = cachedPaths, cache.expires > now { return cache.urls }
    let files = FileManager.default
    let roots = files.urls(
      for: .applicationDirectory,
      in: [.userDomainMask, .localDomainMask, .systemDomainMask])
    var urls = Set<URL>()
    for root in roots {
      guard
        let items = files.enumerator(
          at: root.resolvingSymlinksInPath(),
          includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isPackageKey],
          options: [.skipsHiddenFiles, .skipsPackageDescendants])
      else { continue }
      for case let url as URL in items {
        guard
          let values = try? url.resourceValues(forKeys: [
            .isDirectoryKey, .isSymbolicLinkKey, .isPackageKey,
          ]),
          values.isDirectory == true, values.isSymbolicLink != true
        else { continue }
        if url.pathExtension.lowercased() == "app" {
          items.skipDescendants()
          urls.insert(url.resolvingSymlinksInPath())
        } else if values.isPackage == true {
          items.skipDescendants()
        }
      }
    }
    // Reuse only paths. Running instances and bundle identities are checked live.
    cachedPaths = (now + 15, urls)
    return urls
  }

  private static func target(_ url: URL, running: NSRunningApplication?) -> Target? {
    guard
      let fileID = try? url.resourceValues(forKeys: [.fileResourceIdentifierKey])
        .fileResourceIdentifier as? NSObject,
      let info = NSDictionary(contentsOf: url.appendingPathComponent("Contents/Info.plist")),
      info["CFBundlePackageType"] as? String == "APPL" || running != nil,
      let identifier = info["CFBundleIdentifier"] as? String,
      !identifier.isEmpty, identifier != "io.github.taskmaster-1.cueglide",
      (info["LSUIElement"] as? NSNumber)?.boolValue != true,
      (info["LSBackgroundOnly"] as? NSNumber)?.boolValue != true
    else { return nil }
    let names = [
      running?.localizedName, info["CFBundleDisplayName"] as? String,
      url.deletingPathExtension().lastPathComponent, info["CFBundleName"] as? String,
    ]
    .compactMap { $0 }.filter {
      !$0.isEmpty && $0.rangeOfCharacter(from: .controlCharacters) == nil && !$0.contains("$(")
    }
    guard let name = names.first else { return nil }
    let label = Label(
      name: name, aliases: Array(Set(names.dropFirst()).subtracting([name])).sorted(),
      identifier: identifier, running: running != nil,
      folder: (url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath)
    return Target(label: label, url: url, fileID: fileID, running: running)
  }

  private static func catalog(runningOnly: Bool = false) -> [Target] {
    var running = [URL: NSRunningApplication]()
    for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
      if let url = app.bundleURL, url.pathExtension.lowercased() == "app" {
        running[url.resolvingSymlinksInPath()] = app
      }
    }
    // Switching only needs live processes. Avoid walking the Applications folders.
    let urls = runningOnly ? Set(running.keys) : installed().union(running.keys)
    return urls.compactMap { target($0, running: running[$0]) }
      .sorted { $0.label.name.localizedStandardCompare($1.label.name) == .orderedAscending }
  }

  private static func current(_ entry: Target) -> Bool {
    let url = entry.url
    guard url.resolvingSymlinksInPath().path == url.path,
      let fresh = target(url, running: entry.running)
    else { return false }
    return fresh.label.identifier == entry.label.identifier && fresh.fileID == entry.fileID
  }

  private static func icon(for entry: Target, index: Int) {
    let side = 96
    let image = NSWorkspace.shared.icon(forFile: entry.url.path)
    image.size = NSSize(width: side, height: side)
    guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
      let bitmap = CGContext(
        data: nil, width: side, height: side, bitsPerComponent: 8,
        bytesPerRow: side * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
      let bytes = bitmap.data?.assumingMemoryBound(to: UInt8.self)
    else {
      send("appicon", Icon(index: index, pixels: Data()))
      return
    }
    bitmap.draw(cg, in: CGRect(x: 0, y: 0, width: side, height: side))
    // Rune expects straight alpha.
    for i in stride(from: 0, to: side * side * 4, by: 4) {
      let a = Int(bytes[i + 3])
      if a == 0 || a == 255 { continue }
      for j in i...i + 2 { bytes[j] = UInt8(clamping: Int(bytes[j]) * 255 / a) }
    }
    send("appicon", Icon(index: index, pixels: Data(bytes: bytes, count: side * side * 4)))
  }

  // macOS quits an app that has nothing open, and goes on listing it as running.
  // Only opening it again brings it back.
  static func isAsleep(_ app: NSRunningApplication) -> Bool {
    guard !app.isTerminated, let known = app.executableURL else { return false }
    var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
    guard proc_pidpath(app.processIdentifier, &path, UInt32(path.count)) > 0 else { return true }
    return String(cString: path) != known.resolvingSymlinksInPath().path
  }

  private static func perform(_ action: String, on entry: Target) async throws
    -> NSRunningApplication
  {
    guard current(entry) else {
      throw TaskFailure("This app changed. Reopen Apps to refresh.")
    }
    let activated: NSRunningApplication
    let initial = NSWorkspace.shared.frontmostApplication
    let isAsleep = entry.running.map(isAsleep) == true
    let isLaunch = isAsleep || action != "switch" && entry.running == nil
    if !isLaunch {
      guard let app = entry.running, !app.isTerminated,
        app.bundleIdentifier == entry.label.identifier,
        app.bundleURL?.resolvingSymlinksInPath().path == entry.url.path
      else {
        throw TaskFailure("Couldn’t switch. Check that the app is still running.")
      }
      // Activation is asynchronous. Send one request, then rely on the
      // observed foreground identity even during an in-flight transition.
      if NSWorkspace.shared.frontmostApplication != app { _ = app.activate(options: []) }
      activated = app
    } else {
      do {
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        activated = try await NSWorkspace.shared.openApplication(
          at: entry.url, configuration: config)
      } catch {
        throw TaskFailure("macOS couldn’t open the selected app.")
      }
    }
    // What comes next is often about a page in it.
    PageAccess.shared.open(activated)
    defer { PageAccess.shared.open(activated) }
    var observed = initial == activated
    // An app can take a while to start.
    return try await observe(
      "macOS didn’t confirm the app came to the front.", timeout: isLaunch ? 5 : 1.2
    ) {
      guard !activated.isTerminated, activated.bundleIdentifier == entry.label.identifier,
        activated.bundleURL?.resolvingSymlinksInPath().path == entry.url.path
      else { throw TaskFailure("The app changed during launch.") }
      guard NSWorkspace.shared.frontmostApplication == activated, activated.isActive else {
        observed = false
        return nil
      }
      // Confirm focus again on the next poll after an actual switch.
      if observed { return activated }
      observed = true
      return nil
    }
  }

  // What people call an app when they leave out its maker, year or kind.
  static func shortNames(_ name: String) -> Set<String> {
    let extra: Set = ["microsoft", "google", "adobe", "browser", "us"]
    let known = [
      "visual studio code": ["vscode", "code"],
      "system settings": ["settings", "preferences", "systempreferences"],
    ]
    let words = Risk.words(name)
    let short = words.filter { !extra.contains($0) && !$0.allSatisfy(\.isNumber) }
    return Set(
      [words.joined(), short.joined()] + (known[words.joined(separator: " ")] ?? [])
    ).subtracting([""])
  }

  // What people may call any of the apps here, without spaces.
  static func names() -> Set<String> {
    catalog().reduce(into: []) { names, app in
      for name in [app.label.name] + app.label.aliases { names.formUnion(shortNames(name)) }
    }
  }

  private static func matching(_ value: String, runningOnly: Bool) -> [Target] {
    let normalized = { (s: String) in s.lowercased().filter { !$0.isWhitespace } }
    let name = normalized(value)
    let apps = catalog(runningOnly: runningOnly)
    let exact = apps.filter { app in
      ([app.label.name] + app.label.aliases).contains { normalized($0) == name }
    }
    guard exact.isEmpty else { return exact }
    // “The Calculator app” or “Word”, as long as only one app fits.
    var words = Risk.words(value)
    if ["the", "my"].contains(words.first) { words.removeFirst() }
    if ["app", "application"].contains(words.last) { words.removeLast() }
    let short = words.joined()
    let close = apps.filter { app in
      ([app.label.name] + app.label.aliases).contains { shortNames($0).contains(short) }
    }
    return close.count == 1 ? close : []
  }

  static func recognizes(_ name: String) -> Bool {
    !matching(name, runningOnly: false).isEmpty
  }

  static func running(_ name: String) -> NSRunningApplication? {
    let matches = matching(name, runningOnly: true)
    return matches.count == 1 ? matches[0].running : nil
  }

  // In the default browser, or in the one that was named.
  static func open(_ page: URL, in browser: String? = nil) async throws {
    let config = NSWorkspace.OpenConfiguration()
    config.activates = true
    let app: NSRunningApplication
    OwnTabs.shared.note()
    await OwnTabs.shared.settled()
    do {
      if let browser {
        let matches = matching(browser, runningOnly: false)
        guard matches.count == 1 else { throw TaskFailure("Several apps match that name.") }
        app = try await NSWorkspace.shared.open(
          [page], withApplicationAt: matches[0].url, configuration: config)
      } else {
        app = try await NSWorkspace.shared.open(page, configuration: config)
      }
    } catch let failure as TaskFailure { throw failure } catch {
      throw TaskFailure("Couldn’t open that page.")
    }
    OwnTabs.shared.expect()
    await follow(app)
  }

  // Gets a browser ready for what comes next, which is meant for its new page.
  static func follow(_ app: NSRunningApplication) async {
    // One that was just launched only listens once it is in front.
    PageAccess.shared.open(app)
    defer { PageAccess.shared.open(app) }
    // A slow launch is not a failure.
    try? await observe("", timeout: 2) { app.isActive ? () : nil }
  }

  static func command(_ request: Request, review: Review) async throws -> NSRunningApplication {
    let onlyRunning = request.intent == .activate
    let matches = matching(request.value, runningOnly: onlyRunning)
    guard !matches.isEmpty else {
      throw TaskFailure(
        onlyRunning ? "No running app matches that name." : "No exact app match. Say the full name."
      )
    }
    guard matches.count == 1, let app = matches.first else {
      throw TaskFailure("Several apps match. Use Apps to choose.")
    }
    if request.inferred {
      try await review("\(onlyRunning ? "Switch to" : "Open") \(app.label.name)?")
    }
    return try await perform(onlyRunning ? "switch" : "open", on: app)
  }

  static func check() {
    let apps = catalog()
    precondition(!apps.isEmpty)
    precondition(Set(apps.map { $0.url.path }).count == apps.count)
    precondition(apps.contains { current($0) })
    precondition(!isAsleep(.current))
  }

  static func run() async {
    let apps = catalog()
    send("catalog", apps.map(\.label))
    while let line = await Task.detached(operation: { readLine() }).value {
      let parts = line.split(separator: " ")
      guard parts.count == 2, let index = Int(parts[1]), apps.indices.contains(index) else {
        emit("error", "Choose an app again.")
        return
      }
      switch parts[0] {
      case "icon": icon(for: apps[index], index: index)
      case "open", "switch":
        do {
          _ = try await perform(String(parts[0]), on: apps[index])
          emit("done")
        } catch {
          emit("error", (error as? TaskFailure)?.message ?? "Couldn’t activate this app.")
        }
        return
      default:
        emit("error", "Unsupported app request.")
        return
      }
    }
  }
}
