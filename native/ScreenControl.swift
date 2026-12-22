import Foundation
import Security

// Screen control needs two things from the user: their own OpenAI key, and
// their word that pictures of the screen may go there. Without both, every
// request stays on this Mac.
@MainActor
final class ScreenControl {
  nonisolated static let consentFile = URL.applicationSupportDirectory
    .appending(path: "Cueglide/Screen control allowed")

  let hasKey: Bool
  private let consent: URL
  private var key: Task<String?, Never>?
  private var current: ScreenAgent?

  init(
    hasKey: Bool = ModelKey.isSaved, consent: URL = ScreenControl.consentFile,
    agent: ScreenAgent? = nil
  ) {
    self.hasKey = hasKey
    self.consent = consent
    current = agent
  }

  var isOn: Bool { hasKey && FileManager.default.fileExists(atPath: consent.path) }

  func agree(_ review: Review) async throws {
    try await review(
      """
      Let Cueglide see and use your screen for requests like this?
      While it works, your words and pictures of your screen go to OpenAI under your API key. \
      Password managers are left out. Say “stop” at any time.
      """)
    let folder = consent.deletingLastPathComponent()
    do {
      try FileManager.default.createDirectory(
        at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      try Data().write(to: consent)
    } catch { throw TaskFailure("Couldn’t save your choice.") }
  }

  static func forget() -> Bool {
    let files = FileManager.default
    if files.fileExists(atPath: consentFile.path) { try? files.removeItem(at: consentFile) }
    return ModelKey.forget() && !files.fileExists(atPath: consentFile.path)
  }

  // Connecting takes a moment, so it starts while the user is still speaking.
  func warm() { Task { try? await agent().warm() } }

  func agent() async throws -> ScreenAgent {
    if let current { return current }
    // macOS may ask the user to unlock the key. Don't hold up other commands.
    let loading = key ?? Task.detached { ModelKey.load() }
    key = loading
    guard let secret = await loading.value else {
      key = nil
      throw TaskFailure("Couldn’t read your OpenAI key. Allow access or add it again.")
    }
    if let current { return current }
    let agent = ScreenAgent(
      desktop: MacDesktop(), model: ModelSocket(key: secret), ears: Computer.ears,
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
    print("Saved to your keychain. Cueglide uses it from your next request.")
    return true
  }
}
