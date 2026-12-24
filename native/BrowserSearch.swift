import Foundation

// A search result can nominate a public profile. Only a second check on
// the profile page can supply evidence for an actual reference image.
@MainActor
enum BrowserSearch {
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
        !fields[1].isEmpty || !Self.namesEmployer(of: fields[0], in: request),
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

    // “Ana Lopez at Acme” names an employer that the lookup must not lose.
    // “Ana Lopez looking at the camera” or “at a desk” doesn’t.
    private static func namesEmployer(of name: String, in request: String) -> Bool {
      let line = Risk.words(request).joined(separator: " ")
      guard let place = line.range(of: Risk.words(name).joined(separator: " ")) else {
        return false
      }
      let rest = line[place.upperBound...]
      return rest.firstMatch(of: #/^ (?:who |that )?(?:is )?(?:works|working|employed)\b/#) != nil
        || rest.firstMatch(
          of:
            #/^(?: (?!and\b|then\b|draw\b|sketch\b|\w+ing\b)[\w']+){0,4} at (?!(?:an?|the|his|her|their|my|night|home|work|school|age)\b|\d)/#
        ) != nil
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

    // A handle refines the query. It never replaces the name
    // and affiliation checks on the resulting photograph.
    func followUp(_ clue: String) -> URL? {
      guard (2...55).contains(clue.count), !Risk.holdsPrivateNumber(clue),
        clue.allSatisfy({ $0.isLetter || $0.isNumber || "-_ ".contains($0) })
      else { return nil }
      let refined = ["\"" + name + "\"", context, "\"" + clue + "\"", "photo"].joined(
        separator: " ")
      return lookup("https://www.bing.com/images/search", refined)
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

  // Photo agencies print their name across their pictures.
  nonisolated static func isAgency(_ host: String) -> Bool {
    [
      "123rf", "agefotostock", "alamy", "bridgeman", "depositphotos", "dreamstime", "gettyimages",
      "granger", "istockphoto", "mediastorehouse", "shutterstock", "stock.adobe",
    ].contains { host.contains($0) }
  }

  nonisolated static func profile(_ url: URL) -> URL? {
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

  // Follow the first relevant result immediately. Never issue a secondary
  // directory search just to confirm an already identified profile.
  static func firstProfile(for subject: Subject, rows: (URL) async throws -> [AgentJSON])
    async throws -> URL?
  {
    for page in [subject.web, subject.profiles] {
      for row in try await rows(page) {
        guard let label = row["text"] as? String, subject.relevant(label),
          let link = row["url"] as? String, let profile = destination(link)
        else { continue }
        return profile
      }
    }
    return nil
  }

  static func firstProfile(
    for subject: Subject, on browser: DrawingPage, check: BrowserDrawing.Check,
    say: (String) -> Void
  ) async throws -> URL? {
    try await firstProfile(for: subject) { page in
      try await check()
      say("Searching \(page.host ?? "the web") for \(subject.name) at \(subject.context)")
      do { try await browser.navigate(page) } catch { return [] }
      try await check()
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
      return data["rows"] as? [AgentJSON] ?? []
    }
  }
}
