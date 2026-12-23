import AppKit

/// Use normal browser controls for personal windows. The script returns only
/// the browser ID and whether it reused a tab. It cannot run JS in a page.
enum BrowserTabs {
  static let ids = ["com.brave.Browser", "com.google.Chrome", "com.microsoft.edgemac"]

  struct Match: Sendable {
    let id: String
    let reused: Bool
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
      for (const id of argv.slice(2)) {
        try {
          const browser = Application(id);
          if (!browser.running()) continue;
          for (const win of browser.windows()) {
            if (win.mode() !== 'normal') continue;
            const urls = win.tabs.url();
            let exact = -1, site = false, session = false;
            for (let i=0; i<urls.length; i++) {
              const u = urls[i] || '';
              const same = (u.match(/^https?:\/\/[^/?#]+/i)||[''])[0].toLowerCase() === origin;
              if (!same && !(profile && key(u) === key(wanted))) continue;
              if (/(?:^|\/)(login|logout|authwall|signin|signup|checkpoint)(?:[/?#]|$)/i.test(u)) continue;
              if (key(u) === key(wanted) && /sign in|sign up|log in|join linkedin/i.test(win.tabs[i].name())) continue;
              site = true;
              if (/^https?:\/\/[^/]+\/(feed|messaging|notifications|inbox|dashboard|settings|mynetwork)(?:[/?#]|$)/i.test(u)) session = true;
              if (key(u) === key(wanted)) {
                exact = i;
              }
            }
            if (!site) continue;
            const score = (exact >= 0 ? 4 : 0) + (session ? 2 : 0) + (browser.frontmost() ? 1 : 0);
            if (!best || score > best.score) best = {id,browser,win,exact,score};
          }
        } catch (_) {}
      }
      if (!best) return '';
      const {id,browser,win,exact} = best;
      if (win.mode() !== 'normal') return '';
      if (exact >= 0) {
        if (key(win.tabs[exact].url()) !== key(wanted)) return '';
        win.activeTabIndex = exact + 1;
      } else {
        win.tabs.push(browser.Tab({url:wanted}));
      }
      win.index = 1;
      browser.activate();
      return id + (exact >= 0 ? ':reuse' : ':new');
    }
    """#

  @MainActor
  static func open(_ url: URL, profile: Bool = false) async -> Match? {
    guard ["https", "http"].contains(url.scheme), url.host?.isEmpty == false,
      url.user == nil, url.password == nil,
      !profile || BrowserSearch.profile(url) == url
    else { return nil }
    let running = ids.filter {
      !NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty
    }
    guard !running.isEmpty else { return nil }
    return await Task.detached(priority: .userInitiated) {
      let process = Process()
      let output = Pipe()
      process.executableURL = URL(filePath: "/usr/bin/osascript")
      let input = Pipe()
      let arguments = [url.absoluteString, profile ? "profile" : "page"] + running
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
      guard process.terminationStatus == 0,
        let id = running.first(where: {
          value == $0 + ":reuse" || value == $0 + ":new"
        })
      else { return nil }
      return Match(id: id, reused: value.hasSuffix(":reuse"))
    }.value
  }
}

extension BrowserTabs {
  struct Header {
    let headline: String
    let photo: URL?
  }

  // Read only the heading and the immediately adjacent profile fields on the
  // exact LinkedIn page. Never use a photo from the navigation bar or feed.
  @MainActor
  static func header(_ url: URL, for subject: BrowserSearch.Subject) async throws -> Header? {
    guard url.host == "www.linkedin.com", AXIsProcessTrusted(),
      let match = await open(url, profile: true)
    else { return nil }
    emit(
      "step",
      match.reused
        ? "Reusing the LinkedIn profile tab" : "Opened a profile in the existing LinkedIn window")
    for _ in 0..<8 {
      try await Task.sleep(for: .milliseconds(450))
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
    var photo: URL?
    var headline: String?
    var page: AXUIElement?
    func visit(_ node: AXUIElement, inside: Bool) {
      guard count < 210, headline == nil else { return }
      count += 1
      let role = access.attribute(node, "AXRole") as? String
      if role == "AXWebArea" {
        guard !inside, let actual = access.attribute(node, "AXURL") as? URL,
          BrowserSearch.profile(actual) == url
        else { return }
        page = node
      } else if inside && role == "AXStaticText",
        let text = access.attribute(node, "AXValue") as? String, !text.isEmpty
      {
        if foundName {
          headline = text
        } else if text.caseInsensitiveCompare(subject.name) == .orderedSame {
          foundName = true
        }
      } else if inside && foundName && role == "AXImage",
        let alt = access.attribute(node, "AXDescription") as? String,
        alt.caseInsensitiveCompare(subject.name) == .orderedSame,
        let image = access.attribute(node, "AXURL") as? URL, validPhoto(image)
      {
        photo = image
      }
      for child in access.attribute(node, "AXChildren") as? [AXUIElement] ?? [] {
        visit(child, inside: inside || role == "AXWebArea")
      }
    }
    visit(window, inside: false)
    if let page, let headline,
      let actual = access.attribute(page, "AXURL") as? URL,
      BrowserSearch.profile(actual) == url,
      subject.relevant(subject.name + " " + headline)
    {
      return Header(headline: headline, photo: photo)
    }
    return nil
  }

  static func validPhoto(_ url: URL) -> Bool {
    url.scheme == "https" && url.host == "media.licdn.com" && url.user == nil && url.password == nil
      && url.port == nil && url.path.hasPrefix("/dms/image/")
      && url.path.contains("/profile-displayphoto-")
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
