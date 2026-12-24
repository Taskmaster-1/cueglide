import Foundation
import os

// The user runs the interactive Claude Code client. Its MCP tool waits for a
// request from the same Cueglide installation. Nothing listens on the network.
enum ClaudeBridge {
  private static let path: String = {
    #if COMPUTER_TESTS
      if let dir = ProcessInfo.processInfo.environment["CUEGLIDE_TEST_MCP_DIR"] {
        return URL(fileURLWithPath: dir).appendingPathComponent("cueglide-mcp.sock").path
      }
    #endif
    return FileManager.default.temporaryDirectory.appendingPathComponent("cueglide-mcp.sock").path
  }()
  static var listening: Bool {
    guard FileManager.default.fileExists(atPath: path) else { return false }
    let lock = open(path + ".lock", O_RDONLY | O_NOFOLLOW)
    guard lock >= 0 else { return false }
    defer { Darwin.close(lock) }
    return flock(lock, LOCK_SH | LOCK_NB) != 0 && errno == EWOULDBLOCK
  }

  static var executable: String {
    var name = [CChar](repeating: 0, count: 4096)
    guard proc_pidpath(getpid(), &name, UInt32(name.count)) > 0 else { return "" }
    return String(cString: name)
  }
  private static let unavailable = TaskFailure(
    "In Claude Code, call cueglide_listen first. See Cueglide’s screen settings.")

  private static func endpoint(server: Bool) throws -> FileHandle {
    var address = sockaddr_un()
    let length = MemoryLayout<sockaddr_un>.size
    address.sun_len = UInt8(length)
    address.sun_family = sa_family_t(AF_UNIX)
    let bytes = Array(path.utf8) + [UInt8(0)]
    guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else { throw unavailable }
    withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { throw unavailable }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    let result = withUnsafePointer(to: &address) { ptr in
      ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        server ? Darwin.bind(fd, $0, socklen_t(length)) : Darwin.connect(fd, $0, socklen_t(length))
      }
    }
    guard result == 0 else { throw unavailable }
    return handle
  }

  private static func verify(_ handle: FileHandle) throws -> AgentPipe {
    var pid: pid_t = 0
    var uid: uid_t = 0
    var gid: gid_t = 0
    var length = socklen_t(MemoryLayout.size(ofValue: pid))
    var name = [CChar](repeating: 0, count: 4096)
    let fd = handle.fileDescriptor
    guard getpeereid(fd, &uid, &gid) == 0, uid == geteuid(),
      getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &pid, &length) == 0,
      proc_pidpath(pid, &name, UInt32(name.count)) > 0,
      String(cString: name) == executable
    else { throw unavailable }
    return AgentPipe(handle, handle)
  }

  static func connect() throws -> AgentPipe { try verify(endpoint(server: false)) }

  // A conversation that one part of a task leaves for the next one.
  private static let left = OSAllocatedUnfairLock<AgentPipe?>(uncheckedState: nil)
  static func leave(_ pipe: AgentPipe) { left.withLockUnchecked { $0 = pipe } }
  static func take() -> AgentPipe? {
    left.withLockUnchecked { pipe in
      defer { pipe = nil }
      return pipe
    }
  }

  private static func acceptRequest() throws -> AgentPipe {
    // Serialize listeners and clear a stale socket left after an abrupt quit.
    let lock = open(path + ".lock", O_RDWR | O_CREAT | O_NOFOLLOW, 0o600)
    guard lock >= 0 else { throw unavailable }
    defer { Darwin.close(lock) }
    guard flock(lock, LOCK_EX | LOCK_NB) == 0 else { throw unavailable }
    unlink(path)
    let server = try endpoint(server: true)
    defer { unlink(path) }
    let fd = server.fileDescriptor
    defer { try? server.close() }
    guard chmod(path, 0o600) == 0, listen(fd, 1) == 0 else { throw unavailable }
    var descriptors = [
      pollfd(fd: fd, events: Int16(POLLIN), revents: 0),
      pollfd(fd: STDIN_FILENO, events: 0, revents: 0),
    ]
    guard poll(&descriptors, 2, 90000) > 0, descriptors[0].revents & Int16(POLLIN) != 0 else {
      throw unavailable
    }
    let client = accept(fd, nil, nil)
    guard client >= 0 else { throw unavailable }
    return try verify(FileHandle(fileDescriptor: client, closeOnDealloc: true))
  }

  // Ask the official client for its sign-in mode. Never open its credential
  // store or silently launch a separately billed API/provider configuration.
  static func subscription(_ status: AgentJSON) -> Bool {
    status["loggedIn"] as? Bool == true && status["authMethod"] as? String == "claude.ai"
  }

  private static func signedIn() -> Bool {
    let status = Process()
    let output = Pipe()
    status.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    status.arguments = ["claude", "auth", "status", "--json"]
    status.standardOutput = output
    status.standardInput = FileHandle.nullDevice
    do { try status.run() } catch { return false }
    let data = output.fileHandleForReading.readDataToEndOfFile()
    status.waitUntilExit()
    guard status.terminationStatus == 0,
      let account = try? JSONSerialization.jsonObject(with: data) as? AgentJSON
    else { return false }
    return subscription(account)
  }

  static func launch() -> Int32 {
    guard signedIn() else {
      print("Sign in to Claude Code with your Claude account, then try again.")
      return 1
    }
    let binary = executable
    guard !binary.isEmpty else { return 1 }
    let config = [
      "mcpServers": ["cueglide": ["command": binary, "args": ["--claude-mcp"]] as AgentJSON]
    ]
    guard let data = try? JSONSerialization.data(withJSONObject: config) else { return 1 }
    // Keep the interactive client in the foreground terminal process group.
    let args = [
      "env", "claude", "--strict-mcp-config", "--mcp-config", String(decoding: data, as: UTF8.self),
      "--tools", "WebSearch", "--allowedTools", "WebSearch", "--append-system-prompt",
      "When the user wants Cueglide, call cueglide_listen. After each result use cueglide_step until finish.",
    ]
    var argv = args.map { strdup($0) } + [nil]
    defer { for arg in argv { free(arg) } }
    _ = execv("/usr/bin/env", &argv)
    return 1
  }

  static let farewell = "Wait for the user to request another session."

  static func serve() {
    var session: AgentPipe?
    while let line = readLine() {
      guard let request = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? AgentJSON,
        let id = request["id"]
      else { continue }
      let params = request["params"] as? AgentJSON ?? [:]
      var response: AgentJSON = ["jsonrpc": "2.0", "id": id]
      var result: AgentJSON = [:]
      switch request["method"] as? String {
      case "initialize":
        result = [
          "protocolVersion": "2025-06-18", "capabilities": ["tools": AgentJSON()],
          "serverInfo": ["name": "cueglide", "version": "0.1.0"],
        ]
      case "ping": break
      case "tools/list":
        result = [
          "tools": [
            [
              "name": "cueglide_listen",
              "description":
                "Wait up to 90 seconds for the user to speak to Cueglide. Only start when requested.",
              "inputSchema": [
                "type": "object", "properties": AgentJSON(), "additionalProperties": false,
              ] as AgentJSON,
            ],
            [
              "name": "cueglide_step", "description": SubscriptionModel.toolInstructions,
              "inputSchema": SubscriptionModel.schema(for: nil),
            ],
          ] as [AgentJSON]
        ]
      case "tools/call":
        do {
          switch params["name"] as? String {
          case "cueglide_listen" where session == nil: session = try acceptRequest()
          case "cueglide_step":
            guard let pipe = session, let args = params["arguments"] as? AgentJSON else {
              throw unavailable
            }
            try pipe.send(args)
            if SubscriptionModel.finished(args) {
              session = nil
              result = [
                "content": [
                  [
                    "type": "text",
                    "text": "Finished. " + farewell,
                  ]
                ]
              ]
              break
            }
          default: throw unavailable
          }
          if let pipe = session {
            pipe.deadline = Date().addingTimeInterval(120)
            result = try pipe.read()
            if result.removeValue(forKey: "finished") != nil { session = nil }
          }
        } catch {
          session = nil
          result = [
            "isError": true,
            "content": [
              [
                "type": "text",
                "text": "No active Cueglide task. Ask the user before listening again.",
              ]
            ],
          ]
        }
      default: response["error"] = ["code": -32601, "message": "Method not found"] as AgentJSON
      }
      if response["error"] == nil { response["result"] = result }
      guard
        let bytes = try? JSONSerialization.data(
          withJSONObject: response, options: .withoutEscapingSlashes)
      else { return }
      print(String(decoding: bytes, as: UTF8.self))
      fflush(stdout)
    }
  }
}
