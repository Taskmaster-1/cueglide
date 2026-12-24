import AppKit

// Choices that are on or off, kept as empty files next to the provider.
enum ScreenOption: String, CaseIterable {
  case askEveryStep = "Ask before every step"
  case standardSpeed = "Standard ChatGPT speed"

  private var file: URL { ScreenProvider.folder.appending(path: rawValue) }

  var isOn: Bool {
    // Test processes choose for themselves. They never read the user's choice.
    let name = self == .askEveryStep ? "CUEGLIDE_ASK" : "CUEGLIDE_STANDARD_SPEED"
    if let choice = ProcessInfo.processInfo.environment[name] { return choice == "1" }
    return FileManager.default.fileExists(atPath: file.path)
  }

  var title: String {
    switch self {
    case .askEveryStep: "Ask me before every click and text entry"
    case .standardSpeed: "Save plan usage with slower ChatGPT replies"
    }
  }

  func set(_ on: Bool) throws {
    guard on != FileManager.default.fileExists(atPath: file.path) else { return }
    if on { try Data().write(to: file) } else { try FileManager.default.removeItem(at: file) }
  }
}

enum ScreenProvider: String, CaseIterable {
  case local, auto, chatgpt, claude, api

  static let folder = URL.applicationSupportDirectory.appending(path: "Cueglide")
  static let preference = folder.appending(path: "Screen provider")
  static var selected: Self {
    if let value = try? String(contentsOf: preference, encoding: .utf8) {
      return Self(rawValue: value) ?? .local
    }
    // Preserve an existing, explicit API setup on upgrade.
    return ModelKey.isSaved ? .api : .local
  }

  static var codex: URL? {
    #if COMPUTER_TESTS
      if let path = ProcessInfo.processInfo.environment["CUEGLIDE_TEST_CODEX"] {
        return URL(fileURLWithPath: path)
      }
    #endif
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    return [
      "\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin",
      "\(home)/.codex/packages/standalone/current/bin",
      "/Applications/Codex.app/Contents/Resources",
    ].map { URL(fileURLWithPath: $0 + "/codex") }
      .first { FileManager.default.isExecutableFile(atPath: $0.path) }
  }

  static func resolve(_ choice: Self, listening: Bool, installed: Bool) -> Self {
    guard choice == .auto else { return choice }
    if listening { return .claude }
    return installed ? .chatgpt : .local
  }

  static var active: Self {
    let env = ProcessInfo.processInfo.environment
    // Test processes must never pick up the user's subscription settings.
    if env["CUEGLIDE_LOCAL_ONLY"] == "1" || env["OPENAI_API_KEY"] == "" { return .local }
    return resolve(selected, listening: ClaudeBridge.listening, installed: codex != nil)
  }

  var title: String {
    switch self {
    case .local: "Local only"
    case .auto: "Auto"
    case .chatgpt: "ChatGPT via Codex"
    case .claude: "Claude Code via MCP"
    case .api: "OpenAI API key"
    }
  }

  var consent: URL {
    Self.folder.appending(
      path: self == .api ? "Screen control allowed" : "Screen control allowed - \(rawValue)")
  }

  func save() throws {
    try FileManager.default.createDirectory(
      at: Self.folder, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    try rawValue.write(to: Self.preference, atomically: true, encoding: .utf8)
    for other in Self.allCases where other != self {
      if FileManager.default.fileExists(atPath: other.consent.path) {
        try FileManager.default.removeItem(at: other.consent)
      }
    }
  }

  @MainActor static func settings() {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    app.finishLaunching()
    let alert = NSAlert()
    alert.messageText = "Screen control"
    alert.informativeText = """
      Simple commands run on your Mac. For other tasks, choose who can receive your words and screen images after you confirm.

      Auto uses a waiting Claude Code session first, then Codex if installed. It never selects paid API access.

      Sign in with ChatGPT in Codex, or start the Cueglide tool in Claude Code. Subscription limits apply.
      """
    let picker = NSPopUpButton()
    picker.addItems(withTitles: allCases.map(\.title))
    picker.selectItem(withTitle: selected.title)
    let boxes = ScreenOption.allCases.map { option in
      let box = NSButton(checkboxWithTitle: option.title, target: nil, action: nil)
      box.state = option.isOn ? .on : .off
      return box
    }
    let form = NSStackView(views: [picker] + boxes)
    form.orientation = .vertical
    form.alignment = .leading
    form.frame.size = form.fittingSize
    alert.accessoryView = form
    alert.addButton(withTitle: "Save")
    alert.addButton(withTitle: "Cancel")
    app.activate(ignoringOtherApps: true)
    guard alert.runModal() == .alertFirstButtonReturn else { return }
    let choice = allCases[picker.indexOfSelectedItem]
    let status = NSAlert()
    status.messageText = choice.title
    do {
      try choice.save()
      for (option, box) in zip(ScreenOption.allCases, boxes) { try option.set(box.state == .on) }
      switch choice {
      case .claude:
        status.informativeText =
          "In Terminal, run the command below. Ask Claude Code to call cueglide_listen, then speak to Cueglide."
        let command = ClaudeBridge.executable.replacingOccurrences(of: "'", with: "'\\''")
        let field = NSTextField(wrappingLabelWithString: "'\(command)' --claude")
        field.isSelectable = true
        field.preferredMaxLayoutWidth = 310
        field.frame.size = field.fittingSize
        status.accessoryView = field
      case .chatgpt where codex == nil:
        status.informativeText =
          "Install the Codex CLI and sign in with ChatGPT before using screen control."
      case .api where !ModelKey.isSaved:
        status.informativeText = "Run cueglide-helper --key in Terminal to save an API key."
      default: return
      }
    } catch {
      status.informativeText =
        "Couldn’t update screen control. Check your Application Support folder."
    }
    status.runModal()
  }
}
