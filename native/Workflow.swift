import AppKit

// A saved workflow contains only an explicit sequence of navigation commands.
// Re-parse on load so a saved string can never bypass today's action policy.
struct Workflow {
  let name: String
  let source: String
  let plan: ComputerTask

  init(name: String, source: String) throws {
    guard name == (try Self.key(name)), source.count <= 800,
      source.rangeOfCharacter(from: .controlCharacters) == nil
    else { throw TaskFailure("Choose a shorter workflow.") }
    let phrases = try ComputerTask.clauses(source)
    // Reserve the first step for the overview and approval of the sequence.
    guard phrases.count < ComputerTask.maxSteps else {
      throw TaskFailure("Use at most eleven steps in a saved workflow.")
    }
    let steps = try phrases.map { phrase -> Request in
      guard let request = Request.direct(phrase), !request.inferred,
        [.click, .focus, .check, .uncheck, .menu, .scrollUp, .scrollDown].contains(request.intent),
        !["it", "that", "this"].contains(request.value.lowercased())
      else { throw TaskFailure("Save only named controls, menu choices and scroll steps.") }
      return request
    }
    self.name = name
    self.source = source
    self.plan = ComputerTask(steps: steps)
  }

  static func key(_ text: String) throws -> String {
    let name = Request.clean(text).lowercased()
    guard (1...48).contains(name.count),
      name.allSatisfy({ $0.isLetter || $0.isNumber || $0 == " " })
    else { throw TaskFailure("Use a short workflow name with letters or numbers.") }
    return name
  }

  enum Command {
    case save(Workflow)
    case run(String)
    case forget(String)

    static func parse(_ text: String) throws -> Self? {
      let phrase = Request.clean(text)
      for verb in ["save", "run", "forget"] {
        let prefix = verb + " workflow"
        guard phrase.lowercased() == prefix || phrase.lowercased().hasPrefix(prefix + " ") else {
          continue
        }
        let rest = String(phrase.dropFirst(prefix.count + 1))
        if verb == "save" {
          guard let separator = rest.range(of: " as ", options: .caseInsensitive) else {
            throw TaskFailure("Say “save workflow” followed by a name, “as” and the steps.")
          }
          return .save(
            try Workflow(
              name: Workflow.key(String(rest[..<separator.lowerBound])),
              source: String(rest[separator.upperBound...])))
        }
        let name = try Workflow.key(rest)
        return verb == "run" ? .run(name) : .forget(name)
      }
      return nil
    }
  }
}

@MainActor
struct WorkflowStore {
  let directory: URL

  static var local: Self {
    Self(directory: URL.applicationSupportDirectory.appending(path: "Cueglide/Workflows"))
  }

  // Each bundle gets its own namespace. No file paths come from speech.
  func handle(
    _ command: Workflow.Command, bundle: String, appName: String,
    review: Review, verify: () throws -> Void
  ) async throws -> ComputerTask? {
    guard !bundle.isEmpty, bundle.allSatisfy({ $0.isLetter || $0.isNumber || ".-_".contains($0) })
    else { throw TaskFailure("Cannot identify this app.") }
    let file = directory.appendingPathComponent(bundle + ".json")
    let files = FileManager.default
    let original = files.fileExists(atPath: file.path) ? try Data(contentsOf: file) : nil
    var entries =
      try original.map { try JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
    func lookup(_ name: String) throws -> Workflow {
      guard let source = entries[name] else {
        throw TaskFailure("No workflow with that name in this app.")
      }
      return try Workflow(name: name, source: source)
    }
    switch command {
    case .save(let workflow):
      let verb = entries[workflow.name] == nil ? "Save" : "Replace"
      guard entries.count < 32 || entries[workflow.name] != nil else {
        throw TaskFailure("Forget a workflow before adding another.")
      }
      try await review("\(verb) “\(workflow.name)” on this Mac for \(appName)?\n\(workflow.source)")
      entries[workflow.name] = workflow.source
    case .forget(let name):
      let workflow = try lookup(name)
      try await review("Forget “\(name)” in \(appName)?\n\(workflow.source)")
      entries.removeValue(forKey: name)
    case .run(let name):
      let workflow = try lookup(name)
      try await review("Run “\(name)” in \(appName)?\n\(workflow.source)")
      try verify()
      return workflow.plan
    }
    try verify()
    try files.createDirectory(
      at: directory, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    let current = files.fileExists(atPath: file.path) ? try Data(contentsOf: file) : nil
    guard current == original else { throw TaskFailure("Workflows changed. Try again.") }
    try JSONEncoder().encode(entries).write(to: file, options: .atomic)
    return nil
  }
}
