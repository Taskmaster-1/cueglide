import Foundation
import Security

// The provider is fixed for a session. Changing providers requires fresh consent.
@MainActor
final class ScreenControl {
  // What the user agrees to. A change here asks everyone again.
  private static let terms = "2"
  private let provider: ScreenProvider
  // The user wants a question before every step, not just the risky ones.
  private let carefully: Bool
  var available: Bool { provider != .local }
  // Naming a control or speaking a text is approval enough, unless it is risky.
  var trustsDirectCommands: Bool { !carefully }
  // Who plans this drawing, if it is one for the web.
  func drawingProvider(for request: String) -> ScreenProvider? {
    [.chatgpt, .claude].contains(provider) && BrowserDrawing.matches(request) ? provider : nil
  }
  private let consent: URL
  private var key: Task<String?, Never>?
  private var current: ScreenAgent?
  private var paired = false

  init(
    provider: ScreenProvider = .active, consent: URL? = nil, agent: ScreenAgent? = nil,
    carefully: Bool = ScreenOption.askEveryStep.isOn
  ) {
    self.provider = provider
    self.carefully = carefully
    self.consent = consent ?? provider.consent
    current = agent
  }

  var isOn: Bool {
    if provider == .claude { return paired }
    return available && (try? String(contentsOf: consent, encoding: .utf8)) == Self.terms
  }

  func agree(_ review: Review) async throws {
    let destination: String
    switch provider {
    case .chatgpt:
      destination = "OpenAI through your signed-in Codex client. ChatGPT usage limits apply."
    case .claude:
      guard ClaudeBridge.listening else {
        throw TaskFailure("Ask Claude Code to call cueglide_listen, then try again.")
      }
      destination =
        "the waiting Claude Code session. Only confirm if you started it. Its transcript settings apply."
    case .api: destination = "OpenAI under your API key. API charges apply."
    default: throw TaskFailure("Screen control is off.")
    }
    let rule =
      carefully
      ? "It asks before every click and text entry."
      : "It clicks and types by itself, and asks before it sends, pays, deletes, installs or runs "
        + "anything."
    try await review(
      """
      Let Cueglide see and use your screen for requests like this?
      Your words, display images, and the text and controls of the front window go to \
      \(destination) \(rule) Say “stop” at any time.
      """)
    if provider == .claude {
      paired = true
      return
    }
    let folder = consent.deletingLastPathComponent()
    do {
      try FileManager.default.createDirectory(
        at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      try Data(Self.terms.utf8).write(to: consent)
    } catch { throw TaskFailure("Couldn’t save your choice.") }
  }

  static func forget() -> Bool {
    do { try ScreenProvider.local.save() } catch { return false }
    return ModelKey.forget()
  }

  // Connecting takes a moment, so it starts while the user is still speaking.
  func warm() { Task { try? await agent().warm() } }

  func finishRequest() {
    // A future MCP listener might belong to a different Claude Code session.
    if provider == .claude {
      paired = false
      current = nil
    }
  }

  func agent() async throws -> ScreenAgent {
    guard isOn else { throw TaskFailure("Screen control needs consent.") }
    if let current { return current }
    if provider == .chatgpt || provider == .claude {
      let agent = ScreenAgent(
        desktop: MacDesktop(), model: try SubscriptionModel(provider, carefully: carefully),
        ears: Computer.ears, emit: { emit($0, $1) })
      current = agent
      return agent
    }
    // macOS may ask the user to unlock the key. Don't hold up other commands.
    let loading = key ?? Task.detached { ModelKey.load() }
    key = loading
    guard let secret = await loading.value else {
      key = nil
      throw TaskFailure("Couldn’t read your OpenAI key. Allow access or add it again.")
    }
    if let current { return current }
    let agent = ScreenAgent(
      desktop: MacDesktop(), model: ModelSocket(key: secret, carefully: carefully),
      ears: Computer.ears,
      emit: { emit($0, $1) })
    current = agent
    return agent
  }
}

// The key lives in the login keychain. A development run can use the
// environment instead, where an empty key turns screen control off.
enum ModelKey {
  private static let item: [String: Any] = [
    kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "Cueglide",
    kSecAttrAccount as String: "OpenAI API key",
  ]

  private static let environment = ProcessInfo.processInfo.environment["OPENAI_API_KEY"]

  // Looks only for the entry. Reading the key itself can make macOS ask first.
  static var isSaved: Bool {
    if let environment { return !environment.isEmpty }
    return SecItemCopyMatching(item as CFDictionary, nil) == errSecSuccess
  }

  static func load() -> String? {
    if let environment { return environment.isEmpty ? nil : environment }
    let query = item.merging([kSecReturnData as String: true]) { $1 }
    var result: CFTypeRef?
    guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
      let data = result as? Data, !data.isEmpty
    else { return nil }
    return String(decoding: data, as: UTF8.self)
  }

  static func forget() -> Bool {
    let status = SecItemDelete(item as CFDictionary)
    return status == errSecSuccess || status == errSecItemNotFound
  }

  private static func save(_ key: String) -> Bool {
    let entry = item.merging([kSecValueData as String: Data(key.utf8)]) { $1 }
    return forget() && SecItemAdd(entry as CFDictionary, nil) == errSecSuccess
  }

  static func isValid(_ key: String) -> Bool {
    (20...400).contains(key.count)
      && key.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "-_.".contains($0)) }
  }

  // Typed or pasted without being shown, and never passed as an argument.
  static func ask() -> Bool {
    print("OpenAI API key: ", terminator: "")
    fflush(stdout)
    var original = termios()
    let terminal = tcgetattr(STDIN_FILENO, &original) == 0
    if terminal {
      var silent = original
      silent.c_lflag &= ~tcflag_t(ECHO)
      tcsetattr(STDIN_FILENO, TCSANOW, &silent)
    }
    let key = readLine()?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    if terminal { tcsetattr(STDIN_FILENO, TCSANOW, &original) }
    print("")
    guard isValid(key) else {
      print("That doesn’t look like an API key. Nothing was saved.")
      return false
    }
    guard save(key) else {
      print("Couldn’t save the key to your keychain.")
      return false
    }
    do { try ScreenProvider.api.save() } catch {
      print("Saved the key. Select OpenAI API key in Cueglide.")
      return false
    }
    print("Saved to your keychain. Cueglide uses it from your next request.")
    return true
  }
}
