import AppKit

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
    let picker = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 300, height: 28))
    picker.addItems(withTitles: allCases.map(\.title))
    picker.selectItem(withTitle: selected.title)
    alert.accessoryView = picker
    alert.addButton(withTitle: "Save")
    alert.addButton(withTitle: "Cancel")
    app.activate(ignoringOtherApps: true)
    guard alert.runModal() == .alertFirstButtonReturn else { return }
    let choice = allCases[picker.indexOfSelectedItem]
    let status = NSAlert()
    status.messageText = choice.title
    do {
      try choice.save()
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
