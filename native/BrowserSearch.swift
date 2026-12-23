import Foundation

// A search result can nominate a public profile. Only a second check on
// the profile page can supply evidence for an actual reference image.
@MainActor
struct BrowserSearch {
  struct Subject {
    let name: String
    let context: String
    init(_ description: String, request: String) throws {
      let fields = description.split(separator: "|", omittingEmptySubsequences: false)
        .map { $0.trimmingCharacters(in: .whitespaces) }
      let words = Risk.words(request)
      guard fields.count == 2, fields[0].contains(where: { $0.isLetter }), description.count <= 120,
        fields.allSatisfy({ $0.isEmpty || $0.contains(where: { $0.isLetter }) }),
        !Risk.holdsPrivateNumber(description),
        !request.lowercased().contains(" at ") || !fields[1].isEmpty,
        !request.lowercased().contains(" works for ") || !fields[1].isEmpty,
        fields.allSatisfy({ Set(Risk.words($0)).isSubset(of: Set(words)) }),
        fields.allSatisfy({ $0.allSatisfy { $0.isLetter || $0.isNumber || " .-'’".contains($0) } }),
        fields.allSatisfy({ $0.isEmpty || request.localizedCaseInsensitiveContains($0) })
      else {
        throw TaskFailure(
          "I need the person’s name and any identifying organization to look up a photo.")
      }
      name = fields[0]
      context = fields[1]
    }
    func lookup(_ base: String, _ query: String, users: Bool = false) -> URL {
      var parts = URLComponents(string: base)!
      parts.queryItems =
        (users ? [URLQueryItem(name: "type", value: "users")] : []) + [
          URLQueryItem(name: "q", value: query)
        ]
      return parts.url!
    }
    var web: URL { lookup("https://www.bing.com/search", "\"" + name + "\" \"" + context + "\"") }
    var profiles: URL {
      lookup("https://github.com/search", "\"" + name + "\" in:fullname", users: true)
    }
    var query: String { [name, context, "photo"].filter { !$0.isEmpty }.joined(separator: " ") }
    var search: URL {
      var parts = URLComponents(string: "https://www.bing.com/images/search")!
      parts.queryItems = [URLQueryItem(name: "q", value: query)]
      return parts.url!
    }
    var article: URL {
      URL(string: "https://en.wikipedia.org/wiki/")!.appending(
        path: name.replacingOccurrences(of: " ", with: "_"))
    }

    // A handle or job title refines the query. It never replaces the name
    // and affiliation checks on the resulting photograph.
    func followUp(_ clue: String) -> URL? {
      guard (2...55).contains(clue.count), !Risk.holdsPrivateNumber(clue),
        clue.allSatisfy({ $0.isLetter || $0.isNumber || "-_ ".contains($0) })
      else { return nil }
      let refined = ["\"" + name + "\"", context, "\"" + clue + "\"", "photo"].joined(
        separator: " ")
      return lookup("https://www.bing.com/images/search", refined)
    }

    func role(from headline: String) -> String? {
      guard relevant(name + " " + headline),
        let index = headline.firstIndex(where: { "@|".contains($0) })
      else { return nil }
      let role = headline[..<index].trimmingCharacters(in: .whitespaces)
      guard role.split(separator: " ").count <= 5, role.allSatisfy({ $0.isLetter || $0 == " " }),
        followUp(role) != nil
      else { return nil }
      return role
    }

    func relevant(_ caption: String) -> Bool {
      var terms = Set(Risk.words(caption))
      // Companies often use “ExampleHQ” as their public handle.
      if !context.isEmpty && terms.contains(context.lowercased() + "hq") {
        terms.insert(context.lowercased())
      }
      let excluded: Set<String> = [
        "cartoon", "render", "avatar", "animation", "animated", "illustration",
        "sketch", "drawing", "caricature", "synthetic", "generated", "midjourney", "deepfake",
        "painting", "logo",
      ]
      return terms.isDisjoint(with: excluded)
        && terms.isDisjoint(with: ["cgi", "anime", "dalle", "vector"])
        && caption.localizedCaseInsensitiveContains(name)
        && Set(Risk.words(name + " " + context)).isSubset(of: terms)
    }
  }

  static func profile(_ url: URL) -> URL? {
    guard url.scheme == "https", url.port == nil, url.user == nil, url.password == nil,
      let host = url.host
    else { return nil }
    let parts = url.path.split(separator: "/")
    guard let slug = parts.last, (1...100).contains(slug.count),
      slug.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" })
    else { return nil }
    switch host {
    case "github.com":
      guard parts.count == 1,
        !["settings", "search", "login", "logout", "join", "notifications", "new", "account"]
          .contains(slug.lowercased())
      else { return nil }
    case "in.linkedin.com", "www.linkedin.com":
      guard parts.count == 2, parts[0] == "in" else { return nil }
    default: return nil
    }
    var components = URLComponents()
    components.scheme = "https"
    components.host = host == "in.linkedin.com" ? "www.linkedin.com" : host
    components.path = "/" + parts.joined(separator: "/")
    return components.url
  }

  // Bing wraps organic results in tracking links. Resolve the destination
  // locally, discard tracking parameters, and only visit allowed profile paths.
  static func destination(_ text: String) -> URL? {
    guard let link = URL(string: text) else { return nil }
    if let target = profile(link) { return target }
    guard link.host == "www.bing.com", link.path == "/ck/a",
      let encoded = URLComponents(url: link, resolvingAgainstBaseURL: false)?.queryItems?.first(
        where: { $0.name == "u" })?.value,
      encoded.hasPrefix("a1")
    else { return nil }
    var base64 = String(encoded.dropFirst(2)).replacingOccurrences(of: "-", with: "+")
      .replacingOccurrences(of: "_", with: "/")
    while base64.count % 4 != 0 { base64 += "=" }
    guard let bytes = Data(base64Encoded: base64), let raw = String(data: bytes, encoding: .utf8),
      let url = URL(string: raw)
    else { return nil }
    return profile(url)
  }

  struct Leads {
    var profiles = [URL]()
    var roles = [String]()
  }

  func profiles(for subject: Subject, in browser: BrowserSession, check: () throws -> Void)
    async throws -> Leads
  {
    var results = Leads()
    for page in [subject.web, subject.profiles] {
      try check()
      emit("step", "Searching \(page.host ?? "the web") for \(subject.name) at \(subject.context)")
      do { try await browser.navigate(page) } catch { continue }
      try check()
      try browser.check()
      let data = try browser.read(
        #"""
        (() => {
          const github=location.host==='github.com';
          const selector=github?'[data-testid="results-list"]>div':'#b_results .b_algo';
          const rows=[...document.querySelectorAll(selector)].slice(0,15).map(el=>({
            text:el.innerText.slice(0,550), url:el.querySelector(github?'a[href]':'h2 a')?.href
          }));
          return {rows};
        })()
        """#)
      for row in data["rows"] as? [AgentJSON] ?? [] {
        guard let label = row["text"] as? String, subject.relevant(label),
          let link = row["url"] as? String, let profile = Self.destination(link),
          !results.profiles.contains(profile)
        else { continue }
        results.profiles.append(profile)
        if profile.host == "www.linkedin.com" {
          for line in label.components(separatedBy: .newlines) {
            let suffix = line.components(separatedBy: " - ").last ?? line
            if let role = subject.role(from: suffix) {
              results.roles.append(role)
              break
            }
          }
        }
        if results.profiles.count == 3 { return results }
      }
    }
    return results
  }
}
