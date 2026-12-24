import Foundation

// Requests whose words already say everything: a site, a search, a key, the
// volume, a window. No model is asked, so they start when the user stops
// speaking. Anything less clear is left to the usual route.
enum Instant: Equatable {
  enum Volume: Equatable { case to(Int), by(Int), mute(Bool) }
  enum Media: Equatable { case play, pause, next, previous }
  enum Spot: Equatable {
    case left, right, top, bottom, whole, center, fullScreen(Bool), minimized, closed
  }

  // An address, what to call it, and the browser if the user named one.
  case page(URL, String, browser: String? = nil)
  case folder(URL, String)
  case settings(String, String)
  case press([String], times: Int = 1)
  case find(String)
  case volume(Volume)
  case brightness(Int)
  case media(Media)
  case window(Spot)
  // The app in front, unless one is named.
  case hide(String?)
  case quit(String?)
  // The browser tabs that Cueglide opened.
  case closeTabs
  // A command that names an app or a control. It runs as it always has.
  case usual(String)

  // What the panel shows, and what a model hears about it when more is to come.
  var label: String {
    switch self {
    case .page(_, let name, _), .folder(_, let name): return "Opening \(name)"
    case .settings(_, let name): return "Opening \(name) settings"
    case .press(let keys, let times):
      return "Pressing \(ScreenAgent.name(keys))" + (times > 1 ? " \(times) times" : "")
    case .find(let words): return "Finding “\(words)”"
    case .volume(.mute(let on)): return on ? "Muting" : "Turning the sound on"
    case .volume(.to(let level)): return "Setting the volume to \(level)%"
    case .volume(.by(let step)): return "Turning the volume \(step > 0 ? "up" : "down")"
    case .brightness(let step): return "Turning the brightness \(step > 0 ? "up" : "down")"
    case .media(.play): return "Playing"
    case .media(.pause): return "Pausing"
    case .media(.next): return "Skipping ahead"
    case .media(.previous): return "Skipping back"
    case .window(.minimized): return "Minimizing the window"
    case .window(.closed): return "Closing the window"
    case .window: return "Moving the window"
    case .hide(let app): return "Hiding \(app ?? "this app")"
    case .quit(let app): return "Quitting \(app ?? "this app")"
    case .closeTabs: return "Closing the tabs I opened"
    case .usual(let phrase): return "“\(phrase)”"
    }
  }
}

// MARK: Reading a request

extension Instant {
  struct Plan: Equatable {
    var steps: [Instant] = []
    // What is left for the usual route, in the user's own words.
    var rest = ""
    // The part of it that got a head start, such as the search before a choice.
    var started = ""
  }

  // What the words are read against. Only looked up when a phrase needs it.
  struct Setting {
    var focus: () -> ScreenFocus = { ScreenFocus() }
    var installed: (String) -> Bool = { _ in false }
    // Whether tabs that Cueglide opened are still there.
    var hasTabs: () -> Bool = { false }
    var region = Locale.current.region?.identifier ?? ""
  }

  // The steps that can run right away, up to the first one that can't. What
  // comes after that gets a head start.
  static func plan(_ text: String, in setting: Setting) -> Plan? {
    guard text.utf8.count <= 1000 else { return nil }
    var plan = Plan(rest: tidy(text))
    while !plan.rest.isEmpty, plan.steps.count < ComputerTask.maxSteps {
      let isLater = !plan.steps.isEmpty
      // “Open Notes and Calendar” says “open” once.
      if let (step, rest) = first(plan.rest, isLater, in: setting)
        ?? (plan.steps.last?.isOpening == true
          ? first("open " + plan.rest, isLater, in: setting) : nil)
      {
        plan.steps.append(step)
        plan.rest = tidy(rest)
        continue
      }
      // “Play lofi beats on YouTube” takes a search, and then a choice.
      let starts = ranges(of: joint, in: plan.rest).map {
        tidy(String(plan.rest[..<$0.lowerBound]))
      }
      for phrase in starts + [plan.rest] {
        guard let step = opening(phrase, in: setting) else { continue }
        plan.steps.append(step)
        plan.started = phrase
        break
      }
      break
    }
    // Commands that always ran on this Mac still do so by themselves.
    let isUsual = plan.steps.allSatisfy { if case .usual = $0 { true } else { false } }
    let known = isUsual && plan.rest.isEmpty ? (try? ComputerTask.clauses(text))?.count : nil
    return plan.steps.isEmpty || known == plan.steps.count ? nil : plan
  }

  // What these words do if they are one clear command, whatever app it is for.
  // The names of the apps are as in Applications.names.
  static func known(_ phrase: String, apps: Set<String>) -> Instant? {
    for bundle in ["com.google.Chrome", "com.apple.finder"] {
      let setting = Setting(
        focus: { ScreenFocus(bundle: bundle) },
        installed: { name in
          let words = Risk.words(name).filter { !["the", "my", "app", "application"].contains($0) }
          return apps.contains(words.joined())
        })
      if let step = read(phrase, in: setting) ?? usual(phrase, in: setting) { return step }
    }
    return nil
  }

  var isOpening: Bool {
    switch self {
    case .page, .folder: true
    case .usual(let phrase): [.open, .activate].contains(Request.direct(phrase)?.intent)
    default: false
    }
  }

  private static let joint = #",?\s+(?:and then|then|after that|and)\s+|,\s+"#

  // The longest start of the request that is one clear command, so “salt and
  // pepper” stays together, and what follows it.
  private static func first(_ text: String, _ isLater: Bool, in setting: Setting)
    -> (Instant, String)?
  {
    if let step = read(text, in: setting) ?? (isLater ? usual(text, in: setting) : nil) {
      return (step, "")
    }
    for joint in ranges(of: joint, in: text).reversed() {
      let start = tidy(String(text[..<joint.lowerBound]))
      if let step = read(start, in: setting) ?? usual(start, in: setting) {
        return (step, String(text[joint.upperBound...]))
      }
      // Whatever follows depends on the choice, so all of it is still to do.
      if opening(start, in: setting) != nil { return nil }
    }
    return nil
  }

  private static func usual(_ phrase: String, in setting: Setting) -> Instant? {
    guard let request = Request.direct(phrase) else { return nil }
    switch request.intent {
    case .open, .activate: return setting.installed(request.value) ? .usual(phrase) : nil
    case .click, .focus, .menu, .check, .uncheck, .scrollDown, .scrollUp:
      // “Click it” needs to know what “it” is, and a long name is not a name.
      let isName = ControlReference.action(phrase) == nil && Risk.words(request.value).count <= 6
      return isName ? .usual(phrase) : nil
    default: return nil
    }
  }

  private static let opens =
    "(?:open|open up|go to|visit|launch|bring up|pull up|show me|take me to|navigate to)"

  // One whole command, or nothing.
  static func read(_ phrase: String, in setting: Setting) -> Instant? {
    let words = plain(phrase)
    guard !words.isEmpty else { return nil }
    return sound(words, in: setting) ?? key(phrase, words, in: setting)
      ?? window(phrase, words, in: setting) ?? place(words, in: setting)
      ?? search(phrase, in: setting) ?? site(phrase, in: setting) ?? travel(phrase)
  }

  // MARK: Words

  private static func ranges(of pattern: String, in text: String) -> [Range<String.Index>] {
    let search = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive)
    return search?.matches(in: text, range: NSRange(text.startIndex..., in: text))
      .compactMap { Range($0.range, in: text) } ?? []
  }

  // The parts of a phrase that fits a pattern from start to end.
  private static func parts(_ text: String, _ pattern: String) -> [String]? {
    let search = try? NSRegularExpression(pattern: "^(?:\(pattern))$", options: .caseInsensitive)
    guard let match = search?.firstMatch(in: text, range: NSRange(text.startIndex..., in: text))
    else { return nil }
    return (1..<match.numberOfRanges).map { index in
      Range(match.range(at: index), in: text).map { clean(String(text[$0])) } ?? ""
    }
  }

  private static func clean(_ text: String) -> String {
    text.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".,?!;")))
  }

  // Leaves out what people say around a request.
  private static func tidy(_ text: String) -> String {
    let before =
      "actually|hey|hi|ok|okay|so|um|uh|well|now|please|just|quickly|can you|could you|would you"
      + "|will you|i want you to|i want to|i'd like to|i’d like to|let's|let’s|go ahead and|then|and"
    let after = "please|for me|thanks|thank you|instead"
    var text = clean(text)
    while true {
      let start = ranges(of: "^(?:\(before)),?\\s+", in: text).first?.upperBound ?? text.startIndex
      var next = clean(String(text[start...]))
      let end = ranges(of: ",?\\s+(?:\(after))$", in: next).first?.lowerBound ?? next.endIndex
      next = clean(String(next[..<end]))
      if next == text { return text }
      text = next
    }
  }

  // “Close this tab” and “close the tab” are the same command.
  private static func plain(_ phrase: String) -> String {
    let small: Set = ["the", "a", "an", "this", "that", "it", "my", "current"]
    return Risk.words(phrase).filter { !small.contains($0) }.joined(separator: " ")
  }

  private static func number(_ text: String) -> Int? {
    let ones = [
      "zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten",
      "eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen",
      "nineteen",
    ]
    let tens = ["twenty", "thirty", "forty", "fifty", "sixty", "seventy", "eighty", "ninety"]
    let whole = ["half": 50, "full": 100, "max": 100, "maximum": 100, "hundred": 100]
    if let value = Int(text) ?? whole[text] ?? ones.firstIndex(of: text) { return value }
    let words = text.split(separator: " ").map(String.init)
    guard let ten = words.first.flatMap(tens.firstIndex(of:)), words.count <= 2 else { return nil }
    let one = words.count == 2 ? ones[..<10].firstIndex(of: words[1]) : 0
    return one.map { (ten + 2) * 10 + $0 }
  }

  // MARK: Sound and light

  private static let calls = [
    "us.zoom", "com.microsoft.teams", "com.apple.facetime", "com.cisco.webex", "com.hnc.discord",
  ]

  private static func sound(_ words: String, in setting: Setting) -> Instant? {
    let volume = "(?:volume|sound|audio)"
    if let level = parts(
      words, "(?:set |change |turn |put )?\(volume)(?: up| down)?(?: to| at)? (.+?)(?: percent)?")?
      .first.flatMap(number), (0...100).contains(level)
    {
      return .volume(.to(level))
    }
    if let level = parts(
      words,
      "turn (?:up|down) \(volume) to (.+?)(?: percent)?|(full|max|maximum|half) \(volume)")?
      .joined(), let level = number(level), (0...100).contains(level)
    {
      return .volume(.to(level))
    }
    if let change = parts(
      words, "(increase|raise|decrease|lower|reduce) \(volume) by (.+?)(?: percent)?"),
      let step = number(change[1]), (1...100).contains(step)
    {
      return .volume(.by(["increase", "raise"].contains(change[0]) ? step : -step))
    }
    if parts(words, "(?:mute|silence)(?: \(volume)| mac| computer| everything)|turn off \(volume)")
      != nil
    {
      return .volume(.mute(true))
    }
    if parts(words, "unmute(?: \(volume)| mac| computer)?|turn on \(volume)") != nil {
      return .volume(.mute(false))
    }
    // In a call, “mute” means the microphone.
    if words == "mute" {
      let focus = setting.focus()
      let inCall =
        calls.contains(where: focus.bundle.lowercased().hasPrefix)
        || Risk.words(focus.window).contains("meet")
      return inCall ? nil : .volume(.mute(true))
    }

    let size = "( little| bit| little bit| lot| slightly| way)*"
    let rising = "up|increase|raise|boost"
    let falling = "down|decrease|lower|reduce"
    for (thing, isSound) in [
      ("(?:volume|sound|audio|music)", true), ("(?:screen )?brightness", false),
    ] {
      for (verb, sign) in [(rising, 1), (falling, -1)] {
        let end = sign > 0 ? "up" : "down"
        // “Turn it up” is about the sound.
        let ways =
          "(?:turn )?(?:\(verb))\(size) \(thing)\(size)"
          + "|(?:turn )?\(thing)\(size) \(end)\(size)"
          + (isSound ? "|turn\(size) \(end)\(size)" : "")
        guard let how = parts(words, ways)?.joined(separator: " ") else { continue }
        return adjusted(isSound, sign, how)
      }
    }
    let comparisons = [
      "louder": (true, 1), "quieter": (true, -1), "softer": (true, -1), "brighter": (false, 1),
      "dimmer": (false, -1),
    ]
    if let found = parts(
      words,
      "(?:make |turn )?(?:screen )?\(size) ?(\(comparisons.keys.sorted().joined(separator: "|")))"),
      let word = found.last, let (isSound, sign) = comparisons[word]
    {
      return adjusted(isSound, sign, found[0])
    }

    let song = "(?: music| song| video| track| playback| podcast| movie)"
    if parts(words, "pause\(song)?") != nil { return .media(.pause) }
    if parts(words, "(?:resume|unpause|continue|keep playing)\(song)|unpause|play\(song)?") != nil {
      return .media(.play)
    }
    if parts(words, "(?:play |skip to |go to )?next (?:song|track)|skip(?: song| track)?") != nil {
      return .media(.next)
    }
    if parts(words, "(?:play |go back to |go to )?(?:previous|last) (?:song|track)") != nil {
      return .media(.previous)
    }
    return nil
  }

  private static func adjusted(_ isSound: Bool, _ sign: Int, _ how: String) -> Instant {
    let isLot = how.contains("lot") || how.contains("way")
    let isLittle = !how.trimmingCharacters(in: .whitespaces).isEmpty && !isLot
    return isSound
      ? .volume(.by(sign * (isLot ? 30 : isLittle ? 6 : 12)))
      : .brightness(sign * (isLot ? 6 : isLittle ? 1 : 3))
  }

  // MARK: Keys

  private static let shortcuts: [String: String] = [
    "copy": "CMD+C", "copy text": "CMD+C", "copy selection": "CMD+C", "cut": "CMD+X",
    "cut selection": "CMD+X", "paste": "CMD+V", "paste here": "CMD+V", "undo": "CMD+Z",
    "undo last change": "CMD+Z", "redo": "CMD+SHIFT+Z", "select all": "CMD+A",
    "select everything": "CMD+A", "select all text": "CMD+A", "save": "CMD+S",
    "save file": "CMD+S", "save document": "CMD+S", "save changes": "CMD+S", "print": "CMD+P",
    "print page": "CMD+P", "print document": "CMD+P", "zoom in": "CMD++", "zoom out": "CMD+-",
    "reset zoom": "CMD+0", "actual size": "CMD+0", "take screenshot": "CMD+SHIFT+3",
    "lock screen": "CMD+CTRL+Q", "lock mac": "CMD+CTRL+Q", "lock computer": "CMD+CTRL+Q",
    "hide other apps": "CMD+ALT+H", "hide everything else": "CMD+ALT+H",
  ]
  // Only in a browser. Elsewhere the same words can mean something else.
  private static let browsing: [String: String] = [
    "reopen tab": "CMD+SHIFT+T", "reopen closed tab": "CMD+SHIFT+T",
    "reopen last tab": "CMD+SHIFT+T", "refresh": "CMD+R", "refresh page": "CMD+R",
    "reload": "CMD+R", "reload page": "CMD+R", "go to address bar": "CMD+L",
    "focus address bar": "CMD+L", "bookmark page": "CMD+D", "next tab": "CTRL+TAB",
    "go to next tab": "CTRL+TAB", "switch to next tab": "CTRL+TAB",
    "previous tab": "CTRL+SHIFT+TAB", "go to previous tab": "CTRL+SHIFT+TAB",
    "switch to previous tab": "CTRL+SHIFT+TAB", "go to last tab": "CMD+9",
    "go back": "CMD+[", "back": "CMD+[", "go back page": "CMD+[", "previous page": "CMD+[",
    "go forward": "CMD+]", "forward": "CMD+]", "new private window": "CMD+SHIFT+N",
    "open new private window": "CMD+SHIFT+N", "new incognito window": "CMD+SHIFT+N",
    "open new incognito window": "CMD+SHIFT+N", "open private window": "CMD+SHIFT+N",
    "open incognito window": "CMD+SHIFT+N",
  ]
  private static let tabs: [String: String] = [
    "new tab": "CMD+T", "open new tab": "CMD+T", "open tab": "CMD+T", "close tab": "CMD+W",
    "new window": "CMD+N", "open new window": "CMD+N",
  ]
  private static let finder: [String: String] = [
    "go back": "CMD+[", "back": "CMD+[", "go forward": "CMD+]", "forward": "CMD+]",
    "new folder": "CMD+SHIFT+N", "create new folder": "CMD+SHIFT+N",
    "make new folder": "CMD+SHIFT+N",
  ]

  private static let named: [String: String] = [
    "enter": "ENTER", "return": "ENTER", "escape": "ESC", "esc": "ESC", "tab": "TAB",
    "space": "SPACE", "spacebar": "SPACE", "space bar": "SPACE", "delete": "BACKSPACE",
    "backspace": "BACKSPACE", "forward delete": "DELETE", "home": "HOME", "end": "END",
    "page up": "PAGEUP", "page down": "PAGEDOWN", "up": "UP", "down": "DOWN", "left": "LEFT",
    "right": "RIGHT", "up arrow": "UP", "down arrow": "DOWN", "left arrow": "LEFT",
    "right arrow": "RIGHT", "arrow up": "UP", "arrow down": "DOWN", "arrow left": "LEFT",
    "arrow right": "RIGHT",
  ]
  private static let modifiers: [String: String] = [
    "command": "CMD", "cmd": "CMD", "⌘": "CMD", "control": "CTRL", "ctrl": "CTRL",
    "option": "ALT", "alt": "ALT", "opt": "ALT", "shift": "SHIFT",
  ]

  private static func key(_ phrase: String, _ words: String, in setting: Setting) -> Instant? {
    func keys(_ chord: String) -> Instant {
      // The last part can itself be a plus sign.
      let parts = chord.split(separator: "+").map(String.init)
      return .press(chord.hasSuffix("++") ? parts + ["+"] : parts)
    }
    // On a page, “save” is a button more often than the page itself.
    if let chord = shortcuts[words],
      chord != "CMD+S" || !Risk.isBrowser(setting.focus().bundle)
    {
      return keys(chord)
    }
    if [browsing, tabs, finder].contains(where: { $0[words] != nil }) {
      let bundle = setting.focus().bundle
      if Risk.isBrowser(bundle), let chord = browsing[words] ?? tabs[words] {
        let isFirefox = bundle.lowercased().hasPrefix("org.mozilla")
        return keys(isFirefox && chord == "CMD+SHIFT+N" ? "CMD+SHIFT+P" : chord)
      }
      if bundle == "com.apple.finder", let chord = finder[words] ?? tabs[words] {
        return keys(chord)
      }
      return Risk.isTerminal(bundle) ? tabs[words].map(keys) : nil
    }
    if let index = parts(words, "(?:go to |switch to |open )?tab(?: number)? (.+)")?.first
      .flatMap(number), (1...8).contains(index), Risk.isBrowser(setting.focus().bundle)
    {
      return .press(["CMD", "\(index)"])
    }
    if let end = parts(
      words,
      "(?:scroll |go |jump )(?:all way )?(?:to )?(top|bottom)(?: of page)?|scroll all way (up|down)"
    )?
    .joined() {
      // In a document the keys also move the cursor there. A page just scrolls.
      let isDocument = setting.focus().role == "AXTextArea"
      let isTop = ["top", "up"].contains(end)
      return .press(isDocument ? ["CMD", isTop ? "UP" : "DOWN"] : [isTop ? "HOME" : "END"])
    }
    if let words = parts(
      phrase, "(?:find|search for|look for) (.+) (?:in|on) (?:this|the) (?:web ?)?page")?
      .first, !words.isEmpty, words.count <= 80
    {
      return .find(words)
    }
    guard
      let said = parts(
        phrase, "(?:press|hit|tap) (?:the )?(.+?)(?: key)?(?: (once|twice|.+ times))?")
    else { return nil }
    let count = said[1].lowercased().replacingOccurrences(of: " times", with: "")
    let times = count.isEmpty || count == "once" ? 1 : count == "twice" ? 2 : number(count) ?? 0
    guard (1...30).contains(times) else { return nil }
    return chord(said[0]).map { .press($0, times: times) }
  }

  // “Command shift T”, “⌘K” or the name of a key. A bare letter is no command.
  private static func chord(_ text: String) -> [String]? {
    var rest = text.lowercased().replacingOccurrences(of: "⌘", with: "command ")
    for mark in ["+", "-", " and "] where rest.count > 1 {
      rest = rest.replacingOccurrences(of: mark, with: " ")
    }
    var words = rest.split(separator: " ").map(String.init)
    var keys: [String] = []
    while let modifier = words.first.flatMap({ modifiers[$0] }) {
      if !keys.contains(modifier) { keys.append(modifier) }
      words.removeFirst()
    }
    let name = words.joined(separator: " ")
    if let key = named[name] { return keys + [key] }
    if name.first == "f", let index = Int(name.dropFirst()), (1...12).contains(index) {
      return keys + ["F\(index)"]
    }
    let marks = ["comma": ",", "period": ".", "slash": "/", "plus": "+", "minus": "-"]
    let digit = number(name).flatMap { (0...9).contains($0) ? "\($0)" : nil }
    guard !keys.isEmpty, let key = marks[name] ?? digit ?? (name.count == 1 ? name : nil) else {
      return nil
    }
    return keys + [key.uppercased()]
  }

  // MARK: Windows and apps

  private static func window(_ phrase: String, _ words: String, in setting: Setting) -> Instant? {
    let window = "(?: window| app)?"
    let to = "(?:to |on |into )?"
    let spots: [(String, Spot)] = [
      ("(?:move|put|snap|tile|dock)\(window) \(to)left(?: half| side)?", .left),
      ("(?:move|put|snap|tile|dock)\(window) \(to)right(?: half| side)?", .right),
      ("(?:move|put|snap|tile|dock)\(window) \(to)top half", .top),
      ("(?:move|put|snap|tile|dock)\(window) \(to)bottom half", .bottom),
      ("maximize\(window)|make window (?:bigger|as big as possible)|fill screen", .whole),
      ("center window|(?:move|put) window \(to)(?:center|middle)", .center),
      ("(?:make |go |enter )?(?:window |app )?full ?screen(?: mode)?", .fullScreen(true)),
      ("(?:exit|leave|get out of|turn off) full ?screen(?: mode)?", .fullScreen(false)),
      ("minimize\(window)", .minimized), ("close window", .closed),
    ]
    for (pattern, spot) in spots where parts(words, pattern) != nil { return .window(spot) }
    let tabs =
      "close(?: all| those| these| of| browser| new| only)* tabs(?: which)?"
      + " (?:you|you've|cueglide)(?: have| had| has| just| already)* (?:opened|open|made|created)"
      + "(?: up| just now| now| today| so far| in browser)*"
    if parts(words, tabs) != nil { return setting.hasTabs() ? .closeTabs : nil }
    if parts(words, "hide (?:app|window)") != nil { return .hide(nil) }
    if parts(words, "(?:quit|close|exit) app") != nil { return .quit(nil) }
    // The app has to be running under that name, which is checked when it runs.
    guard let said = parts(phrase, "(hide|quit|close|exit) (?:the )?(.+?)(?: app)?"),
      setting.installed(said[1])
    else { return nil }
    return said[0].lowercased() == "hide" ? .hide(said[1]) : .quit(said[1])
  }

  // MARK: Folders and settings

  private static let folders: [String: FileManager.SearchPathDirectory] = [
    "downloads": .downloadsDirectory, "documents": .documentDirectory,
    "desktop": .desktopDirectory, "pictures": .picturesDirectory, "movies": .moviesDirectory,
    "music": .musicDirectory, "applications": .applicationDirectory,
  ]

  private static let panes: [String: String] = [
    "wi fi": "com.apple.wifi-settings-extension", "bluetooth": "com.apple.BluetoothSettings",
    "network": "com.apple.Network-Settings.extension",
    "vpn": "com.apple.NetworkExtensionSettingsUI.NESettingsUIExtension",
    "privacy": "com.apple.settings.PrivacySecurity.extension",
    "storage": "com.apple.settings.Storage",
    "sound": "com.apple.Sound-Settings.extension",
    "display": "com.apple.Displays-Settings.extension",
    "battery": "com.apple.Battery-Settings.extension",
    "keyboard": "com.apple.Keyboard-Settings.extension",
    "trackpad": "com.apple.Trackpad-Settings.extension",
    "mouse": "com.apple.Mouse-Settings.extension",
    "notification": "com.apple.Notifications-Settings.extension",
    "focus": "com.apple.Focus-Settings.extension",
    "accessibility": "com.apple.Accessibility-Settings.extension",
    "appearance": "com.apple.Appearance-Settings.extension",
    "wallpaper": "com.apple.Wallpaper-Settings.extension",
    "dock": "com.apple.Desktop-Settings.extension",
    "lock screen": "com.apple.Lock-Screen-Settings.extension",
    "login item": "com.apple.LoginItems-Settings.extension",
    "date and time": "com.apple.Date-Time-Settings.extension",
    "language": "com.apple.Localization-Settings.extension",
    "sharing": "com.apple.Sharing-Settings.extension",
    "printer": "com.apple.Print-Scan-Settings.extension",
    "screen time": "com.apple.Screen-Time-Settings.extension",
    "software update": "com.apple.Software-Update-Settings.extension",
    "time machine": "com.apple.Time-Machine-Settings.extension",
    "user": "com.apple.Users-Groups-Settings.extension",
    "siri": "com.apple.Siri-Settings.extension",
    "spotlight": "com.apple.Spotlight-Settings.extension",
    "control center": "com.apple.ControlCenter-Settings.extension",
    "touch id": "com.apple.Touch-ID-Settings.extension",
    "internet account": "com.apple.Internet-Accounts-Settings.extension",
  ]
  private static let paneNames = [
    "wifi": "wi fi", "wireless": "wi fi", "privacy and security": "privacy",
    "security": "privacy", "audio": "sound", "volume": "sound", "screen": "display",
    "monitor": "display", "power": "battery", "background": "wallpaper",
    "desktop and dock": "dock", "time": "date and time", "date": "date and time",
    "region": "language", "language and region": "language", "users and groups": "user",
    "startup": "login item", "touchpad": "trackpad", "dark mode": "appearance",
    "fingerprint": "touch id", "update": "software update", "system update": "software update",
  ]

  private static func place(_ words: String, in setting: Setting) -> Instant? {
    if let said = parts(words, "\(opens) (.+?)( folder)?|(.+?) folder") {
      let name = said[0].isEmpty ? said[2] : said[0]
      if let folder = folders[name.lowercased()],
        !said[1].isEmpty || !said[2].isEmpty || name != "desktop" && !setting.installed(name),
        let url = FileManager.default.urls(
          for: folder, in: name == "applications" ? .localDomainMask : .userDomainMask
        ).first
      {
        return .folder(url, name.capitalized)
      }
    }
    let settings = "(?:system )?(?:settings|preferences|setting)"
    if parts(words, "(?:\(opens) )?(?:system|mac) \(settings)|\(opens) settings") != nil {
      return .settings("", "System")
    }
    guard
      let said = parts(
        words, "(?:\(opens) )?(.+?) \(settings)|\(opens) \(settings) (?:for|to) (.+)")
    else { return nil }
    let spoken = (said[0].isEmpty ? said[1] : said[0]).lowercased()
    let single = spoken.hasSuffix("s") ? String(spoken.dropLast()) : spoken
    guard
      let name = [paneNames[spoken], spoken, single].compactMap({ $0 }).first(where: {
        panes[$0] != nil
      }), let pane = panes[name]
    else { return nil }
    return .settings(
      pane, ["wi fi": "Wi-Fi", "vpn": "VPN", "touch id": "Touch ID"][name] ?? name.capitalized)
  }

  // MARK: The web

  struct Site {
    let name: String
    let home: String
    // Goes before the words of a search.
    var search: String?
    // What is found there belongs to the user, and their words describe it.
    var isPersonal = false
  }

  // Names, the address, and how a search starts.
  private static let addresses = """
    Google|www.google.com|www.google.com/search?q=
    Google Images|images.google.com|www.google.com/search?udm=2&q=
    Google Maps|www.google.com/maps|www.google.com/maps/search/
    Google News|news.google.com|news.google.com/search?q=
    Google Flights|www.google.com/travel/flights|www.google.com/travel/flights?q=
    Google Hotels|www.google.com/travel/search|www.google.com/travel/search?q=
    Google Scholar|scholar.google.com|scholar.google.com/scholar?q=
    Google Translate|translate.google.com
    Google Docs|docs.google.com/document
    Google Sheets|docs.google.com/spreadsheets
    Google Slides|docs.google.com/presentation
    Google Forms|docs.google.com/forms
    Google Drive|drive.google.com|drive.google.com/drive/search?q=|personal
    Google Calendar|calendar.google.com|calendar.google.com/calendar/u/0/r/search?q=|personal
    Google Photos|photos.google.com|photos.google.com/search/|personal
    Google Meet|meet.google.com
    Google Keep|keep.google.com
    Gmail,Google Mail|mail.google.com|mail.google.com/mail/u/0/#search/|personal
    YouTube|www.youtube.com|www.youtube.com/results?search_query=
    YouTube Music|music.youtube.com|music.youtube.com/search?q=
    Wikipedia|en.wikipedia.org|en.wikipedia.org/w/index.php?search=
    Amazon|www.amazon.com|www.amazon.com/s?k=
    eBay|www.ebay.com|www.ebay.com/sch/i.html?_nkw=
    Etsy|www.etsy.com|www.etsy.com/search?q=
    Walmart|www.walmart.com|www.walmart.com/search?q=
    Target|www.target.com|www.target.com/s?searchTerm=
    Best Buy|www.bestbuy.com|www.bestbuy.com/site/searchpage.jsp?st=
    Flipkart|www.flipkart.com|www.flipkart.com/search?q=
    Zomato|www.zomato.com
    Swiggy|www.swiggy.com
    Uber|www.uber.com
    GitHub|github.com|github.com/search?q=
    Stack Overflow|stackoverflow.com|stackoverflow.com/search?q=
    Hacker News|news.ycombinator.com|hn.algolia.com/?q=
    Product Hunt|www.producthunt.com|www.producthunt.com/search?q=
    Hugging Face|huggingface.co|huggingface.co/models?search=
    npm|www.npmjs.com|www.npmjs.com/search?q=
    PyPI|pypi.org|pypi.org/search/?q=
    MDN|developer.mozilla.org|developer.mozilla.org/en-US/search?q=
    Vercel|vercel.com
    Linear|linear.app
    Figma|www.figma.com/files
    Notion|www.notion.so
    Trello|trello.com
    Canva|www.canva.com
    Slack|app.slack.com/client
    Discord|discord.com/app
    WhatsApp,WhatsApp Web|web.whatsapp.com
    Outlook|outlook.live.com/mail/
    iCloud|www.icloud.com
    Reddit|www.reddit.com|www.reddit.com/search/?q=
    X,Twitter|x.com|x.com/search?q=
    LinkedIn|www.linkedin.com|www.linkedin.com/search/results/all/?keywords=
    Instagram,Insta|www.instagram.com|www.instagram.com/explore/search/keyword/?q=
    Facebook|www.facebook.com|www.facebook.com/search/top?q=
    TikTok|www.tiktok.com|www.tiktok.com/search?q=
    Pinterest|www.pinterest.com|www.pinterest.com/search/pins/?q=
    Twitch|www.twitch.tv|www.twitch.tv/search?term=
    Quora|www.quora.com|www.quora.com/search?q=
    Medium|medium.com|medium.com/search?q=
    Substack|substack.com|substack.com/search/
    Netflix|www.netflix.com|www.netflix.com/search?q=
    Prime Video|www.primevideo.com|www.primevideo.com/search?phrase=
    Spotify|open.spotify.com|open.spotify.com/search/
    IMDb|www.imdb.com|www.imdb.com/find/?q=
    Booking,Booking.com|www.booking.com|www.booking.com/searchresults.html?ss=
    Tripadvisor|www.tripadvisor.com|www.tripadvisor.com/Search?q=
    New York Times,NY Times|www.nytimes.com|www.nytimes.com/search?query=
    BBC,BBC News|www.bbc.com/news|www.bbc.co.uk/search?q=
    CNN|www.cnn.com|www.cnn.com/search?q=
    ChatGPT|chatgpt.com|chatgpt.com/?q=
    Claude|claude.ai|claude.ai/new?q=
    Perplexity|www.perplexity.ai|www.perplexity.ai/search?q=
    DuckDuckGo|duckduckgo.com|duckduckgo.com/?q=
    Bing|www.bing.com|www.bing.com/search?q=
    Wolfram Alpha|www.wolframalpha.com|www.wolframalpha.com/input?i=
    Internet Archive|archive.org|archive.org/search?query=
    """

  private static func key(_ name: String) -> String {
    name.lowercased().filter { $0.isLetter || $0.isNumber }
  }

  private static let sites: [String: Site] = {
    var sites: [String: Site] = [:]
    for line in addresses.split(separator: "\n") {
      let parts = line.split(separator: "|").map(String.init)
      let names = parts[0].split(separator: ",").map(String.init)
      let site = Site(
        name: names[0], home: parts[1], search: parts.count > 2 ? parts[2] : nil,
        isPersonal: parts.count > 3)
      for name in names { sites[key(name)] = site }
    }
    return sites
  }()

  private static let stores = [
    "IN": "in", "GB": "co.uk", "DE": "de", "FR": "fr", "IT": "it", "ES": "es", "CA": "ca",
    "JP": "co.jp", "AU": "com.au", "BR": "com.br", "MX": "com.mx", "NL": "nl", "AE": "ae",
    "SA": "sa", "SG": "sg", "SE": "se", "PL": "pl", "TR": "com.tr", "BE": "com.be", "IE": "ie",
  ]

  private static func address(_ text: String, words: String = "", in setting: Setting) -> URL? {
    var allowed = CharacterSet.alphanumerics
    allowed.insert(charactersIn: "-._~")
    let place = text.replacingOccurrences(
      of: "www.amazon.com", with: "www.amazon." + (stores[setting.region] ?? "com"))
    guard let words = words.addingPercentEncoding(withAllowedCharacters: allowed) else {
      return nil
    }
    return URL(string: "https://" + place + words)
  }

  private static func known(_ name: String) -> Site? {
    var name = name.lowercased()
    for prefix in ["the ", "my "] where name.hasPrefix(prefix) { name.removeFirst(prefix.count) }
    for suffix in [" website", " site", " homepage", " home page", " dot com", ".com"]
    where name.hasSuffix(suffix) {
      name.removeLast(suffix.count)
      break
    }
    return sites[key(name)]
  }

  // An address someone would say out loud. “Readme.md” is a file.
  private static let endings: Set = [
    "com", "org", "net", "io", "ai", "dev", "app", "co", "edu", "gov", "in", "uk", "us", "ca",
    "de", "fr", "jp", "au", "eu", "me", "tv", "info", "xyz", "tech", "so", "gg", "fm", "news",
    "blog", "shop", "store", "cloud", "site", "online", "page", "link", "design",
  ]

  static func domain(_ text: String) -> (URL, String)? {
    if let port = parts(text, #"local ?host(?: port|:)? ?(\d{2,5})"#)?.first {
      return URL(string: "http://localhost:\(port)").map { ($0, "localhost:\(port)") }
    }
    var said = text.replacingOccurrences(of: "https://", with: "", options: .caseInsensitive)
    for (word, mark) in [(" dot ", "."), (" slash ", "/")] {
      said = said.replacingOccurrences(of: word, with: mark, options: .caseInsensitive)
    }
    guard let host = said.split(separator: "/").first?.lowercased(),
      parts(said, #"(?:[a-z0-9-]+\.)+[a-z]{2,}(?:/[a-z0-9._~/-]*)?"#) != nil,
      endings.contains(String(host.split(separator: ".").last ?? ""))
    else { return nil }
    return URL(string: "https://" + host + said.dropFirst(host.count)).map { ($0, host) }
  }

  // “In Safari” names a browser. “In a new tab” is how pages open anyway.
  private static func browser(_ phrase: String, in setting: Setting) -> (String, String?) {
    if let said = parts(phrase, "(.+) in (?:a|another) new (?:browser )?tab") {
      return (said[0], nil)
    }
    guard let said = parts(phrase, "(.+) (?:in|on|with|using) (?:my |the )?(.+)") else {
      return (phrase, nil)
    }
    if said[1].lowercased() == "browser" { return (said[0], nil) }
    return browsers.contains(key(said[1])) && setting.installed(said[1])
      ? (said[0], said[1]) : (phrase, nil)
  }
  private static let browsers: Set = [
    "safari", "chrome", "googlechrome", "brave", "bravebrowser", "firefox", "edge",
    "microsoftedge", "arc", "comet", "opera", "vivaldi", "dia", "zen", "orion", "atlas",
    "chatgptatlas", "chromium",
  ]

  private static func site(_ phrase: String, in setting: Setting) -> Instant? {
    let (phrase, browser) = browser(phrase, in: setting)
    let new = "(?:create|make|start|open|new)(?: me)?(?: an?)?(?: new| blank| empty)* google"
    for (noun, kind) in [
      ("doc|document", "document"), ("sheet|spreadsheet", "spreadsheets"),
      ("slides|slide deck|presentation", "presentation"), ("form", "forms"),
    ] where parts(phrase, "\(new) (?:\(noun))") != nil {
      return address("docs.google.com/\(kind)/create", in: setting).map {
        .page($0, "a new Google \(noun.split(separator: "|")[0])", browser: browser)
      }
    }
    guard let name = parts(phrase, "\(opens) (.+)")?.first else { return nil }
    if let (url, host) = domain(name) { return .page(url, host, browser: browser) }
    // “Open Slack” is the app when there is one. “Go to” means the site.
    let isApp = parts(phrase, "(?:open|open up|launch|bring up|pull up) (.+)") != nil
    guard let site = known(name), browser != nil || !isApp || !setting.installed(name),
      let url = address(site.home, in: setting)
    else { return nil }
    return .page(url, site.name, browser: browser)
  }

  private static func results(
    _ words: String, on site: Site, _ browser: String?, in setting: Setting
  ) -> Instant? {
    guard let start = site.search, isQuery(words) else { return nil }
    var query = words
    if site.isPersonal {
      // Their mail and files are searched by the words in them. A description
      // like “the last invoice from Sam” takes someone who can read it.
      if site.name == "Gmail", let sender = parts(words, "(?:emails? |messages? |mail )?from (.+)")
      {
        query = "from:(\(sender[0]))"
      }
      let vague: Set = [
        "the", "my", "a", "an", "last", "latest", "recent", "newest", "first", "yesterday", "today",
        "tomorrow", "week", "month", "from", "about", "with", "that", "to",
      ]
      let said = Risk.words(query.replacingOccurrences(of: "from:", with: ""))
      guard said.count <= 4, vague.isDisjoint(with: said) else { return nil }
    }
    return address(start, words: query, in: setting).map {
      .page($0, "\(site.name) results for “\(words)”", browser: browser)
    }
  }

  // “Salt and pepper” is a search. “Shoes and sort by price” is two requests.
  static func isQuery(_ words: String) -> Bool {
    let verbs =
      "open|click|play|watch|tell|show|find|get|buy|add|sort|filter|send|save|download|read|pick"
      + "|choose|select|compare|summarize|summarise|copy|write|book|order|scroll|go|check|give|let"
      + "|make|close|look|see|use|put|email|message|reply|start|subscribe|like|share|post|type|press"
    return !words.isEmpty && words.count <= 200
      && ranges(of: #"(?:^|\s)then\s|,?\s+and (?:\#(verbs))\s"#, in: words + " ").isEmpty
  }

  // A search with its own address, however it was put.
  private static func search(_ phrase: String, in setting: Setting) -> Instant? {
    func on(_ name: String, _ words: String) -> Instant? {
      if let site = known(name) { return results(words, on: site, nil, in: setting) }
      guard browsers.contains(key(name)), setting.installed(name), let google = sites["google"]
      else { return nil }
      return results(words, on: google, name, in: setting)
    }
    let web = "(?:the )?(?:web|internet|google|browser)|online"
    if let words = parts(
      phrase,
      "(?:search|look up|browse) (?:on |in )?(?:\(web)) for (.+)|(?:google|web search)(?: for)? (.+)"
        + "|(?:search|look)(?: up)?(?: for)? (.+?) (?:on (?:the )?(?:web|internet)|online)"
    )?.first(where: { !$0.isEmpty }), sites[key("google " + words)] == nil,
      !setting.installed("google " + words)
    {
      return on("google", words)
    }
    // “Open YouTube and search for lofi beats”
    if let said = parts(
      phrase,
      "\(opens) (.+?),?(?: and then| then| and|,) (?:search|look)(?: it)?(?: for| up)? (.+)"),
      !said[0].isEmpty
    {
      if ["new tab", "a new tab", "browser", "my browser", "the browser"].contains(
        said[0].lowercased())
      {
        return on("google", said[1])
      }
      // An app's own search is a job for the usual route.
      if !setting.installed(said[0]) || browsers.contains(key(said[0])) {
        return on(said[0], said[1])
      }
      return nil
    }
    // “Search YouTube for lofi beats”
    if let said = parts(phrase, "(?:search|look|check)(?: on| in)? (.+?) for (.+)"),
      let step = on(said[0], said[1])
    {
      return step
    }
    // “Search for lofi beats on YouTube” and “on YouTube, search for lofi beats”
    if let said = parts(phrase, "(?:search|look)(?: up)?(?: for)? (.+) (?:on|in|with|using) (.+)") {
      return on(said[1], said[0])
    }
    return parts(phrase, "(?:on|in) (.+?),? (?:search|look)(?: for| up)? (.+)")
      .flatMap { on($0[0], $0[1]) }
  }

  // The first half of a request that ends with a choice only eyes can make.
  private static func opening(_ phrase: String, in setting: Setting) -> Instant? {
    if let said = parts(
      plain(phrase),
      "(?:turn|switch) (?:on|off) (.+)|(?:turn|switch) (.+) (?:on|off)|(?:enable|disable) (.+)"),
      let name = said.first(where: { !$0.isEmpty }),
      ["wifi", "wi fi", "bluetooth"].contains(name)
    {
      return place("\(name) settings", in: setting)
    }
    guard
      let said = parts(
        phrase,
        "(?:play|watch|find|listen to|put on|show me|get|buy|order|find me|get me)(?: me)? (.+)"
          + " (?:on|from) (.+)"),
      let site = known(said[1]), !site.isPersonal
    else { return nil }
    return results(said[0], on: site, nil, in: setting)
  }

  private static func travel(_ phrase: String) -> Instant? {
    let ways = "driving|walking|cycling|biking|transit|train|bus|foot|bike|car|public transport"
    guard
      let said = parts(
        phrase,
        "(?:(?:get|show|give|find)(?: me)? )?(?:the )?(?:(\(ways)) )?directions(?: from (.+?))? to"
          + " (.+?)(?: (?:by|on) (\(ways)))?")
    else { return nil }
    let destination = said[2]
    var link = URLComponents(string: "https://www.google.com/maps/dir/")!
    var items = [URLQueryItem(name: "api", value: "1")]
    if !said[1].isEmpty { items.append(URLQueryItem(name: "origin", value: said[1])) }
    items.append(URLQueryItem(name: "destination", value: destination))
    let modes = [
      "walking": "walking", "foot": "walking", "cycling": "bicycling", "biking": "bicycling",
      "bike": "bicycling", "transit": "transit", "train": "transit", "bus": "transit",
      "public transport": "transit", "driving": "driving", "car": "driving",
    ]
    if let mode = modes[(said[0] + said[3]).lowercased()] {
      items.append(URLQueryItem(name: "travelmode", value: mode))
    }
    link.queryItems = items
    guard isQuery(destination), let url = link.url else { return nil }
    return .page(url, "directions to \(destination)")
  }
}
