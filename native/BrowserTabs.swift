import AppKit

/// Use normal browser controls for personal windows. The script returns only
/// browser and window IDs and whether it reused a tab. It cannot run JS in a page.
enum BrowserTabs {
  static let ids = ["com.brave.Browser", "com.google.Chrome", "com.microsoft.edgemac"]

  struct Match: Sendable {
    let id: String
    let reused: Bool
    let window: String
  }

  static let script = #"""
    function run(argv) {
      if (argv.length === 0) {
        ObjC.import('Foundation');
        const data = $.NSFileHandle.fileHandleWithStandardInput.readDataToEndOfFile;
        argv = JSON.parse(ObjC.unwrap($.NSString.alloc.initWithDataEncoding(data, $.NSUTF8StringEncoding)));
      }
      const wanted = argv[0], profile = argv[1] === 'profile';
      const origin = wanted.match(/^https?:\/\/[^/?#]+/i)[0].toLowerCase();
      function key(s) {
        if (profile && /^https:\/\/(www\.|in\.)?linkedin\.com\/in\/[a-z0-9_-]+\/?([?#]|$)/i.test(s))
          return s.split(/[?#]/)[0].replace(/\/$/,'').replace(/^https:\/\/(www\.|in\.)?/i,'https://').toLowerCase();
        return s.replace(/^https?:\/\/[^/?#]+/i, m => m.toLowerCase()).replace(/^(https?:\/\/[^/?#]+)$/i,'$1/');
      }
      let best = null;
      const skipped=argv.filter(v=>v.startsWith('skip='));
      for (const id of argv.slice(2).filter(v=>!v.startsWith('skip='))) {
        try {
          const browser = Application(id);
          if (!browser.running()) continue;
          for (const win of browser.windows()) {
            if (win.mode() !== 'normal') continue;
            const token = id + '/' + win.id();
            if (skipped.includes('skip='+token)) continue;
            const urls = win.tabs.url();
            let exact = -1, site = false, session = false, login = false;
            for (let i=0; i<urls.length; i++) {
              const u = urls[i] || '';
              const same = (u.match(/^https?:\/\/[^/?#]+/i)||[''])[0].toLowerCase() === origin;
              if (!same && !(profile && key(u) === key(wanted))) continue;
              if (/(?:^|\/)(login|logout|authwall|signin|signup|checkpoint)(?:[/?#]|$)/i.test(u)) { login = true; continue; }
              if (key(u) === key(wanted) && /sign in|sign up|log in|join linkedin/i.test(win.tabs[i].name())) { login = true; continue; }
              site = true;
              if (/^https?:\/\/[^/]+\/(feed|messaging|notifications|inbox|dashboard|settings|mynetwork)(?:[/?#]|$)/i.test(u)) session = true;
              if (key(u) === key(wanted)) {
                exact = i;
              }
            }
            if (!site && (!profile || login || skipped.some(s=>s.startsWith("skip="+id+"/")))) continue;
            const score = !site ? -1 : (exact >= 0 ? 4 : 0) + (session ? 2 : 0) + (browser.frontmost() ? 1 : 0);
            if (!best || score > best.score) best = {id,browser,win,exact,score,token};
          }
        } catch (_) {}
      }
      if (!best) return '';
      const {id,browser,win,exact,token} = best;
      if (win.mode() !== 'normal' || token !== id + '/' + win.id()) return '';
      if (exact >= 0) {
        if (key(win.tabs[exact].url()) !== key(wanted)) return '';
        win.activeTabIndex = exact + 1;
      } else {
        win.tabs.push(browser.Tab({url:wanted}));
      }
      win.index = 1;
      browser.activate();
      return token + (exact >= 0 ? ':reuse' : ':new');
    }
    """#

  @MainActor
  static func open(_ url: URL, profileBrowsers: [String]? = nil, skipping: Set<String> = []) async
    -> Match?
  {
    let profile = profileBrowsers != nil
    guard ["https", "http"].contains(url.scheme), url.host?.isEmpty == false,
      url.user == nil, url.password == nil,
      !profile || BrowserSearch.profile(url) == url
    else { return nil }
    let running = (profileBrowsers ?? ids).filter {
      !NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty
    }
    guard !running.isEmpty else { return nil }
    return await Task.detached(priority: .userInitiated) {
      let process = Process()
      let output = Pipe()
      process.executableURL = URL(filePath: "/usr/bin/osascript")
      let input = Pipe()
      let arguments =
        [url.absoluteString, profile ? "profile" : "page"] + running + skipping.map { "skip=" + $0 }
      guard let data = try? JSONEncoder().encode(arguments) else { return nil }
      process.arguments = ["-l", "JavaScript", "-e", script]
      process.standardInput = input
      process.standardOutput = output
      process.standardError = FileHandle.nullDevice
      do {
        try process.run()
        try input.fileHandleForWriting.write(contentsOf: data)
        try input.fileHandleForWriting.close()
      } catch {
        if process.isRunning { process.terminate() }
        return nil
      }
      let timeout = Date().addingTimeInterval(12)
      while process.isRunning && Date() < timeout { try? await Task.sleep(for: .milliseconds(50)) }
      guard !process.isRunning else {
        process.terminate()
        return nil
      }
      let value = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        .trimmingCharacters(in: .whitespacesAndNewlines)
      let parts = value.split(separator: ":")
      guard process.terminationStatus == 0, parts.count == 2,
        let id = running.first(where: { parts[0].hasPrefix($0 + "/") }),
        Int(parts[0].dropFirst(id.count + 1)) != nil,
        ["reuse", "new"].contains(String(parts[1]))
      else { return nil }
      return Match(id: id, reused: parts[1] == "reuse", window: String(parts[0]))
    }.value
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
      guard let match = await open(url, profileBrowsers: browsers, skipping: attempted),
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
