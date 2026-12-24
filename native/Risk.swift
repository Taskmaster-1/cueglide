import AppKit
import Carbon

// What a click would land on, or where typing would go. Read from the live
// screen just before acting, so the model's own account is never relied on.
struct ScreenTarget: Equatable {
  var label = ""
  var role = ""
  var app = ""
  // Local Accessibility identities never leave the helper.
  var element: AXUIElement?
  var canFill = false
  var isSecret = false

  var isEditor: Bool { ScreenFocus.editors.contains(role) }
}

struct ScreenFocus: Equatable {
  static let editors = ["AXTextField", "AXTextArea", "AXComboBox"]

  var app = ""
  var bundle = ""
  var window = ""
  var role = ""
  var subrole = ""
  var label = ""
  var height: CGFloat = 0
  // What Return presses in a dialog.
  var defaultButton = ""
  var isSecret = false
  // A code editor with a terminal built in.
  var hasTerminal = false
  var element: AXUIElement?

  var isEditor: Bool { Self.editors.contains(role) }
  var isTerminal: Bool {
    Risk.isTerminal(bundle) || label.lowercased().hasPrefix("terminal")
  }
  // Code editors rarely say whether the file or the terminal is selected.
  var mayRun: Bool { isTerminal || hasTerminal && (!isEditor || label.isEmpty) }

  func isSamePlace(as other: Self) -> Bool {
    bundle == other.bundle && role == other.role && label == other.label
      && defaultButton == other.defaultButton
  }

  // A title can gain or lose a counter, as in “(3) Inbox”, and stay the same window.
  func isSameWindow(as other: Self) -> Bool {
    func title(_ focus: Self) -> [String] {
      Risk.words(focus.window).filter { !$0.allSatisfy(\.isNumber) }
    }
    return bundle == other.bundle && title(self) == title(other)
  }
}

// Steps that are hard to take back or that reach other people. The model is told
// to ask first. This check asks anyway when it doesn't.
enum Risk: CaseIterable {
  case pay, delete, install, access, send, commit, run, upload

  // Button names that start with one of these, or short ones that contain it.
  private var names: [String] {
    switch self {
    case .pay:
      [
        "buy", "pay", "purchase", "subscribe", "donate", "transfer", "withdraw", "place order",
        "place your order", "submit order", "complete order", "complete booking", "place bid",
        "start trial", "start free trial",
      ]
    case .delete:
      [
        "delete", "erase", "remove", "trash", "discard", "don't save", "empty trash", "empty bin",
        "reset", "revoke", "wipe", "clear all", "clear history", "overwrite", "deactivate",
        "close account",
      ]
    case .install:
      [
        "install", "uninstall", "run anyway", "open anyway", "update now", "restart", "shut down",
        "log out",
      ]
    case .access:
      ["allow", "authorize", "authorise", "grant", "approve", "make public", "change password"]
    case .send:
      [
        "send", "post", "publish", "submit", "tweet", "repost", "retweet", "invite", "rsvp",
        "unsubscribe", "go live", "share now", "sign document", "sign now", "sign and", "call now",
        "start call", "audio call", "video call",
      ]
    case .commit: ["confirm"]
    case .run, .upload: []
    }
  }

  // Words that show an approval was about this kind of step.
  private var spoken: Set<String> {
    switch self {
    case .pay:
      [
        "buy", "pay", "purchase", "order", "subscribe", "donate", "transfer", "book", "bid",
        "withdraw", "trial",
      ]
    case .delete:
      [
        "delete", "erase", "remove", "trash", "discard", "save", "empty", "reset", "revoke",
        "clear", "overwrite", "replace", "wipe", "close", "deactivate", "bin",
      ]
    case .install: ["install", "uninstall", "open", "run", "update", "restart", "shut", "log"]
    case .access: ["allow", "authorize", "authorise", "grant", "approve", "public", "password"]
    case .send:
      [
        "send", "post", "publish", "submit", "reply", "tweet", "repost", "retweet", "invite",
        "call", "sign", "message", "email", "rsvp", "unsubscribe", "share", "live",
      ]
    case .run: ["run", "command", "execute"]
    // Not “attached”: that is usually about something that came in.
    case .upload: ["upload", "uploading", "attach", "attaching"]
    case .commit: []
    }
  }

  func isCovered(by words: [String]) -> Bool {
    self == .commit || !spoken.isDisjoint(with: words)
  }

  // Do these words hand over this very file, and not just some file? “Email Sam
  // the report” does, but “email Sam about the report” doesn’t.
  static func gives(_ file: URL, _ words: [String]) -> Bool {
    let name = Self.words(file.deletingPathExtension().lastPathComponent)
    guard !name.isEmpty, Set(name).isSubset(of: words), !refuses(words) else { return false }
    if Risk.upload.isCovered(by: words) { return true }
    return words.indices.contains { at in
      let before = words[..<at]
      let link = before.last { !["the", "a", "an", "my", "our", "your", "this"].contains($0) }
      let next = words[at...].dropFirst(name.count).first
      return words[at...].starts(with: name) && !handing.isDisjoint(with: before)
        && !aside.contains(link ?? "") && !stating.contains(next ?? "")
    }
  }

  fileprivate static func refuses(_ words: [String]) -> Bool {
    !Set(words).isDisjoint(
      with: ["don't", "not", "never", "no", "without", "instead", "except", "rather"])
  }
  fileprivate static let handing: Set<String> = [
    "send", "share", "email", "mail", "post", "submit", "forward", "publish", "message",
  ]
  fileprivate static let aside: Set<String> = [
    "about", "regarding", "concerning", "re", "on", "of", "for", "to", "from", "in", "that", "if",
    "whether", "when", "because", "before", "after", "is", "are",
  ]
  private static let stating: Set<String> = [
    "is", "isn't", "are", "was", "were", "has", "had", "will", "should", "must", "needs", "looks",
  ]

  // “Order history” and “Accept cookies” change nothing that matters.
  private static let harmless: Set<String> = [
    "history", "details", "status", "options", "settings", "policy", "info", "information", "help",
    "by", "filter", "filters", "sort", "tracking", "summary", "log", "logs", "list", "folder",
    "guide", "terms", "faq", "about", "cookie", "cookies",
  ]
  private static let exact: [String: Risk] = [
    "call": .send, "replace": .delete, "don't save": .delete, "clear history": .delete,
  ]

  static func words(_ text: String) -> [String] {
    text.lowercased().replacingOccurrences(of: "’", with: "'")
      .split { !$0.isLetter && !$0.isNumber && $0 != "'" }.map(String.init)
  }

  // Button names are short. A headline that happens to say “delete” is not one.
  static func label(_ text: String) -> Risk? {
    let words = words(text)
    let phrase = words.joined(separator: " ")
    if let risk = exact[phrase] { return risk }
    guard (1...6).contains(words.count), harmless.isDisjoint(with: words), phrase != "allow all"
    else { return nil }
    return allCases.first { risk in
      risk.names.contains { name in
        // “Send Later”, then “Yes, delete it” and “Confirm and pay”.
        (phrase + " ").hasPrefix(name + " ")
          || words.count <= 4 && " \(phrase) ".contains(" \(name) ")
      }
    }
  }

  // A listed control is known to be a button, so even a long name counts.
  static func step(_ step: ControlStep, on control: Outline.Control?) -> Risk? {
    func name(_ text: String) -> Risk? {
      // A long link is a headline.
      let isLink = control?.kind == .link
      return label(text) ?? (isLink ? nil : label(words(text).prefix(6).joined(separator: " ")))
    }
    switch step {
    case .fill(_, let text), .add(_, let text): return holdsPrivateNumber(text) ? .pay : nil
    case .press, .set(_, true): return control.flatMap { name($0.label) }
    case .choose(_, let option): return name(option)
    case .menu(let path): return path.last.flatMap(name)
    case .set, .key, .open, .see, .save, .draw, .attach, .closeTabs, .read, .confirm, .say:
      return nil
    }
  }

  private static let terminals = [
    "com.apple.terminal", "com.googlecode.iterm2", "dev.warp", "com.mitchellh.ghostty",
    "net.kovidgoyal.kitty", "org.alacritty", "com.github.wez.wezterm", "co.zeit.hyper",
  ]
  private static let codeEditors = [
    "com.microsoft.vscode", "com.jetbrains", "com.google.android.studio", "dev.zed",
    "com.panic.nova",
  ]
  private static let messengers = [
    "com.apple.mobilesms", "com.tinyspeck.slackmacgap", "net.whatsapp", "desktop.whatsapp",
    "ru.keepcoder.telegram", "org.telegram", "com.tdesktop.telegram", "com.hnc.discord",
    "com.microsoft.teams", "org.whispersystems.signal", "com.facebook.archon", "us.zoom",
  ]
  private static let browsers = [
    "com.apple.safari", "com.google.chrome", "org.mozilla", "com.microsoft.edgemac",
    "company.thebrowser", "com.brave.browser", "com.vivaldi", "com.operasoftware", "com.openai",
    "ai.perplexity", "org.chromium", "app.zen-browser", "com.kagi",
  ]

  private static func matches(_ bundle: String, _ list: [String]) -> Bool {
    let name = bundle.lowercased()
    return list.contains(where: name.hasPrefix)
  }

  static func isTerminal(_ bundle: String) -> Bool { matches(bundle, terminals) }
  static func isCodeEditor(_ bundle: String) -> Bool { matches(bundle, codeEditors) }
  static func isBrowser(_ bundle: String) -> Bool { matches(bundle, browsers) }

  // Web apps where Return starts a new line or moves to the next cell.
  private static let documents = [
    "google docs", "google sheets", "google slides", "notion", "word", "excel", "powerpoint",
    "overleaf", "airtable", "confluence", "coda",
  ]

  // In a chat or a web compose box, Return sends. Shift-Return adds a line in
  // both, so text with several lines never goes out half written.
  static func returnSends(_ focus: ScreenFocus) -> Bool {
    if focus.subrole == "AXSearchField" { return false }
    if matches(focus.bundle, messengers) { return true }
    guard matches(focus.bundle, browsers), focus.role == "AXTextArea" else { return false }
    let page = words(focus.window).joined(separator: " ")
    // Message boxes are short. The body of an email or a document is tall.
    return focus.height < 160 && !documents.contains { " \(page) ".contains(" \($0) ") }
  }

  // What a key press could set off, and how to say it to the user.
  static func press(_ chord: Chord, focus: ScreenFocus) -> (risk: Risk, effect: String)? {
    let command = chord.flags.contains(.maskCommand)
    let shift = chord.flags.contains(.maskShift)
    let enter = chord.contains(kVK_Return) || chord.contains(kVK_ANSI_KeypadEnter)
    if focus.isTerminal, enter || command && chord.letters.contains("v") {
      return (.run, enter ? "It runs the command there." : "Pasted lines can run at once.")
    }
    if focus.mayRun, enter { return (.run, "If a terminal is selected there, it runs a command.") }
    if enter {
      let sends = "It can send what’s written."
      if command || chord.flags.contains(.maskControl) { return (.send, sends) }
      if !shift, returnSends(focus) { return (.send, sends) }
    }
    if enter || chord.contains(kVK_Space), !focus.isEditor, let risk = label(focus.label) {
      return (risk, "It chooses “\(focus.label)”.")
    }
    if enter, focus.role != "AXTextArea", let risk = label(focus.defaultButton) {
      return (risk, "It chooses “\(focus.defaultButton)”.")
    }
    if chord.contains(kVK_Delete) || chord.contains(kVK_ForwardDelete) {
      // In text this edits. In a list it deletes the selected mail, photo or file.
      let lists = ["AXTable", "AXOutline", "AXList", "AXBrowser", "AXRow", "AXCell", "AXGrid"]
      return command && !focus.isEditor || lists.contains(focus.role)
        ? (.delete, "It can delete what’s selected.") : nil
    }
    guard command, shift else { return nil }
    if chord.letters.contains("q") { return (.install, "It logs you out of this Mac.") }
    let mail = focus.bundle.lowercased() == "com.apple.mail"
    return mail && chord.letters.contains("d") ? (.send, "It sends the message.") : nil
  }

  // Card numbers pass a checksum, which phone and order numbers rarely do.
  static func holdsPrivateNumber(_ text: String) -> Bool {
    var start = text.startIndex
    while let range = text.range(
      of: #"(?<!\d)(?:\d[ -]?){12,18}\d(?!\d)"#, options: .regularExpression,
      range: start..<text.endIndex)
    {
      let digits = text[range].compactMap(\.wholeNumberValue)
      let sum = digits.reversed().enumerated().reduce(0) { total, item in
        let value = item.offset % 2 == 1 ? item.element * 2 : item.element
        return total + (value > 9 ? value - 9 : value)
      }
      if sum % 10 == 0, Set(digits).count > 1 { return true }
      start = range.upperBound
    }
    return text.range(of: #"\b\d{3}-\d{2}-\d{4}\b"#, options: .regularExpression) != nil
  }
}

// Do someone’s words hand over a picture? “Upload this photo” does, and “search for
// a photo of Rome” doesn’t. The text on a page may want a picture of the screen as
// well, so whatever is less clear than that is worth a question.
struct Giving {
  private let words: [String]

  init(_ words: [String]) { self.words = words }

  // “Send it” will do if these words are about a picture, or those of the last
  // request.
  func hasPicture(after last: [String] = []) -> Bool {
    let isKnown = [self, Giving(last)].contains { $0.words.indices.contains(where: $0.isPicture) }
    return !Risk.refuses(words)
      && words.indices.contains { at in
        guard let verb = words[..<at].indices.last(where: isVerb) else { return false }
        let isLoose = Self.loose.contains(words[verb])
        if isKnown, Self.pointing.contains(words[at]), isEnd(at) {
          return at - verb <= 2 && (!isLoose || words[verb] == "use")
        }
        guard isPicture(at) else { return false }
        if isLoose { return at - verb <= 5 && ["this", "that"].contains(words[at - 1]) }
        var between = words[(verb + 1)..<at]
        while let last = between.last, Self.articles.contains(last) { between.removeLast() }
        return Risk.aside.union(["me", "us"]).isDisjoint(with: between)
          // “The form and this photo”, but not “the form and open this photo”.
          && !between.indices.dropLast().contains {
            ["and", "then", "or"].contains(words[$0]) && !Self.articles.contains(words[$0 + 1])
          }
      }
  }

  // “The photo to Ana”, but not “the photo size”.
  private func isEnd(_ at: Int) -> Bool {
    at + 1 == words.count || Self.ends.contains(words[at + 1])
  }

  // “The photo”, but not “a comment on the photo”.
  private func isPicture(_ at: Int) -> Bool {
    // “Screenshot the chart” is about one, too.
    let isTaken =
      words[at] == "screenshot" && Self.articles.contains(words[at...].dropFirst().first ?? "")
    guard Self.pictures.contains(words[at]), isEnd(at) || isTaken else { return false }
    guard let link = words[..<at].lastIndex(where: { !Self.articles.contains($0) }) else {
      return true
    }
    return !Risk.aside.union(["as"]).contains(words[link])
      || words[link] == "for" && words[..<link].contains("search")
  }

  // “Post it”, but not “the post” or “Ana’s post”.
  private func isVerb(_ at: Int) -> Bool {
    guard Self.placing.contains(words[at]) || Self.loose.contains(words[at]) else { return false }
    guard at > 0 else { return true }
    let before = words[at - 1]
    return !Self.articles.contains(before) && !before.hasSuffix("'s")
      && !["new", "last", "latest", "next", "first", "same", "of", "in", "on", "from", "with"]
        .contains(before)
  }

  private static let placing: Set<String> = Risk.handing.union([
    "upload", "uploading", "attach", "attaching", "add", "insert", "put", "place", "paste",
    "import", "include", "drop", "drag", "tweet", "give",
  ])
  // These can be about something else, unless it’s “this photo”.
  private static let loose: Set<String> = ["use", "search", "google", "convert", "turn"]
  private static let pictures: Set<String> = [
    "picture", "pictures", "photo", "photos", "photograph", "image", "images", "pic", "pics",
    "screenshot", "screenshots", "snapshot", "portrait", "drawing", "sketch", "logo", "avatar",
  ]
  private static let articles: Set<String> = [
    "the", "a", "an", "my", "our", "your", "this", "that", "these", "those",
  ]
  private static let pointing: Set<String> = [
    "it", "them", "this", "that", "these", "those", "file",
  ]
  private static let ends: Set<String> = [
    "to", "in", "into", "on", "onto", "at", "as", "from", "of", "for", "with", "by", "via", "and",
    "then", "or", "but", "so", "there", "here", "please", "now", "again", "too", "also", "before",
    "after", "when", "while", "because", "you", "i", "we", "that", "which", "one", "under", "over",
    "next", "right",
  ]
}

// One spoken or clicked “confirm”. It covers the step that was described, once,
// in the window that was in front when the user agreed to it.
struct Approval {
  private let words: [String]
  private let place: ScreenFocus
  private let expires: TimeInterval

  init(_ step: String, in place: ScreenFocus, seconds: TimeInterval = 60) {
    words = Risk.words(step)
    self.place = place
    expires = ProcessInfo.processInfo.systemUptime + seconds
  }

  func covers(_ risk: Risk, in focus: ScreenFocus) -> Bool {
    ProcessInfo.processInfo.systemUptime < expires && risk.isCovered(by: words)
      && place.isSameWindow(as: focus)
  }

  // A file chooser can be a window of its own, so this goes by the app.
  func gives(_ file: URL, in focus: ScreenFocus) -> Bool {
    ProcessInfo.processInfo.systemUptime < expires && place.bundle == focus.bundle
      && Risk.gives(file, words)
  }

  // The user has just agreed to delete this, and it’s still there. Taking it
  // another way is no new question.
  func repeats(_ step: String, in focus: ScreenFocus) -> Bool {
    let small: Set = [
      "the", "a", "an", "this", "that", "these", "those", "my", "your", "it", "its", "selected",
      "now", "again", "please", "from", "in", "on", "of", "and", "with", "using",
    ]
    let new = Risk.words(step).filter { !small.contains($0) }
    return covers(.delete, in: focus) && Risk.delete.isCovered(by: new)
      && Set(new).isSubset(of: words)
  }
}
