import AppKit
import Carbon

// One step the model asked for. Points are pixels in the picture it was shown.
enum ScreenAction: Equatable {
  enum Button: String { case left, right, wheel, back, forward }
  case click(Button, CGPoint, [String])
  case doubleClick(CGPoint, [String])
  case drag([CGPoint], [String])
  case move(CGPoint)
  case scroll(CGPoint, CGFloat, CGFloat, [String])
  case press([String])
  case type(String)
  case wait
  case look

  init?(_ item: [String: Any]) {
    func number(_ value: Any?) -> CGFloat? {
      guard let value = value as? NSNumber, value.doubleValue.isFinite else { return nil }
      return CGFloat(value.doubleValue)
    }
    func point(_ value: Any?) -> CGPoint? {
      if let pair = value as? [Any], pair.count >= 2 {
        guard let x = number(pair[0]), let y = number(pair[1]) else { return nil }
        return CGPoint(x: x, y: y)
      }
      guard let map = value as? [String: Any], let x = number(map["x"]), let y = number(map["y"])
      else { return nil }
      return CGPoint(x: x, y: y)
    }
    let keys = item["keys"] as? [String] ?? []
    switch item["type"] as? String {
    case "click":
      guard let at = point(item), let button = Button(rawValue: item["button"] as? String ?? "left")
      else { return nil }
      self = .click(button, at, keys)
    case "double_click":
      guard let at = point(item) else { return nil }
      self = .doubleClick(at, keys)
    case "drag":
      let path = (item["path"] as? [Any] ?? []).map(point)
      guard path.count >= 2, path.allSatisfy({ $0 != nil }) else { return nil }
      self = .drag(path.compactMap { $0 }, keys)
    case "move":
      guard let at = point(item) else { return nil }
      self = .move(at)
    case "scroll":
      guard let at = point(item) else { return nil }
      self = .scroll(at, number(item["scroll_x"]) ?? 0, number(item["scroll_y"]) ?? 0, keys)
    case "keypress":
      guard !keys.isEmpty else { return nil }
      self = .press(keys)
    case "type":
      guard let text = item["text"] as? String else { return nil }
      self = .type(text)
    case "wait": self = .wait
    case "screenshot": self = .look
    default: return nil
    }
  }

  // Every point an action touches, so none can fall outside the picture.
  var points: [CGPoint] {
    switch self {
    case .click(_, let at, _), .doubleClick(let at, _), .move(let at), .scroll(let at, _, _, _):
      return [at]
    case .drag(let path, _): return path
    case .press, .type, .wait, .look: return []
    }
  }
}

// Key names from the model, resolved against the user's keyboard layout.
struct Chord: Equatable {
  enum Key: Equatable {
    case code(CGKeyCode)
    case text(Character)
  }
  var flags: CGEventFlags = []
  var keys: [Key] = []
  // What the keys say, wherever they sit on this keyboard.
  private(set) var letters: Set<Character> = []

  private static let modifiers: [String: CGEventFlags] = [
    "CMD": .maskCommand, "COMMAND": .maskCommand, "META": .maskCommand, "SUPER": .maskCommand,
    "CTRL": .maskControl, "CONTROL": .maskControl, "ALT": .maskAlternate,
    "OPTION": .maskAlternate, "OPT": .maskAlternate, "SHIFT": .maskShift,
    "FN": .maskSecondaryFn,
  ]
  private static let named: [String: Int] = [
    "ENTER": kVK_Return, "RETURN": kVK_Return, "TAB": kVK_Tab, "SPACE": kVK_Space,
    "ESC": kVK_Escape, "ESCAPE": kVK_Escape, "BACKSPACE": kVK_Delete,
    "DELETE": kVK_ForwardDelete, "DEL": kVK_ForwardDelete, "HOME": kVK_Home, "END": kVK_End,
    "PAGEUP": kVK_PageUp, "PAGEDOWN": kVK_PageDown, "UP": kVK_UpArrow, "DOWN": kVK_DownArrow,
    "LEFT": kVK_LeftArrow, "RIGHT": kVK_RightArrow, "ARROWUP": kVK_UpArrow,
    "ARROWDOWN": kVK_DownArrow, "ARROWLEFT": kVK_LeftArrow, "ARROWRIGHT": kVK_RightArrow,
    "F1": kVK_F1, "F2": kVK_F2, "F3": kVK_F3, "F4": kVK_F4, "F5": kVK_F5, "F6": kVK_F6,
    "F7": kVK_F7, "F8": kVK_F8, "F9": kVK_F9, "F10": kVK_F10, "F11": kVK_F11, "F12": kVK_F12,
  ]

  init?(_ names: [String], layout: KeyLayout) {
    // Models write chords both as ["CMD", "L"] and as ["CMD+L"].
    let parts = names.flatMap { name in
      name.count > 1 && name.contains("+")
        ? name.split(separator: "+").map(String.init) + (name.hasSuffix("+") ? ["+"] : [])
        : [name]
    }
    func name(_ part: String) -> String { part.uppercased().filter { !"_- ".contains($0) } }
    let plain = parts.filter { part in
      guard let flag = Self.modifiers[name(part)] else { return true }
      flags.insert(flag)
      return false
    }
    for part in plain {
      if var code = Self.named[name(part)] {
        // The key labelled “delete” on a Mac erases backwards in a shortcut.
        if code == kVK_ForwardDelete, !flags.isDisjoint(with: [.maskCommand, .maskAlternate]) {
          code = kVK_Delete
        }
        keys.append(.code(CGKeyCode(code)))
      } else if part == " " {
        keys.append(.code(CGKeyCode(kVK_Space)))
      } else if part.count == 1, let character = part.first {
        let letter = flags.isEmpty ? character : Character(character.lowercased())
        letters.insert(Character(character.lowercased()))
        if let (code, shift) = layout.find(letter) {
          if shift { flags.insert(.maskShift) }
          keys.append(.code(code))
        } else if flags.isEmpty {
          keys.append(.text(character))
        } else {
          return nil
        }
      } else {
        return nil
      }
    }
    guard !keys.isEmpty else { return nil }
  }

  func contains(_ code: Int) -> Bool { keys.contains(.code(CGKeyCode(code))) }
}

struct KeyLayout {
  private var table: [Character: (CGKeyCode, Bool)] = [:]

  init(_ entries: [Character: (CGKeyCode, Bool)]) { table = entries }

  // Shortcuts follow the letters printed on the user's keyboard, not US positions.
  @MainActor
  init() {
    guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
      let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData)
    else { return }
    let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
    data.withUnsafeBytes { bytes in
      guard let layout = bytes.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return }
      for shift in [false, true] {
        for code in 0..<UInt16(51) {
          var dead: UInt32 = 0
          var length = 0
          var units = [UniChar](repeating: 0, count: 4)
          let state = UInt32(shift ? shiftKey >> 8 : 0) & 0xFF
          guard
            UCKeyTranslate(
              layout, code, UInt16(kUCKeyActionDown), state, UInt32(LMGetKbdType()),
              OptionBits(kUCKeyTranslateNoDeadKeysMask), &dead, units.count, &length, &units)
              == noErr, length == 1,
            let text = String(utf16CodeUnits: units, count: 1).first, table[text] == nil,
            WebTyping.printable(text)
          else { continue }
          table[text] = (CGKeyCode(code), shift)
        }
      }
    }
  }

  func find(_ character: Character) -> (CGKeyCode, Bool)? { table[character] }
}

// The only place that posts input. The end of the control pipe calls `stop` from
// another thread: it lets go of anything held down and refuses everything after.
final class Hands: @unchecked Sendable {
  static let shared = Hands()
  private let lock = NSLock()
  private let send: (CGEvent) -> Void
  private var stopped = false
  private var held: (CGMouseButton, CGPoint)?

  // Events posted for the session never touch the hardware counters, which is
  // how the user's own mouse and keyboard can be told apart from these.
  init(send: @escaping (CGEvent) -> Void = Hands.send) { self.send = send }

  private static func send(_ event: CGEvent) {
    // Play and brightness keys are only noticed where hardware input arrives.
    let isSpecial = event.type.rawValue == NSEvent.EventType.systemDefined.rawValue
    event.post(tap: isSpecial ? .cghidEventTap : .cgSessionEventTap)
  }

  // What is held down changes together with the event, so a stop that arrives
  // between a press and its release always knows there is something to let go.
  private func post(_ event: CGEvent?, holding: (CGMouseButton, CGPoint)? = nil) throws {
    try lock.withLock {
      guard !stopped, let event else { throw TaskFailure("Stopped.") }
      send(event)
      if [.leftMouseUp, .rightMouseUp, .otherMouseUp].contains(event.type) { held = nil }
      if let holding { held = holding }
    }
  }

  func stop() {
    lock.withLock {
      stopped = true
      guard let (button, point) = held else { return }
      held = nil
      Self.mouse(button, .up, at: point).map(send)
    }
  }

  private enum Phase { case down, drag, up }

  private static func mouse(
    _ button: CGMouseButton, _ phase: Phase, at point: CGPoint, count: Int64 = 1,
    flags: CGEventFlags = []
  ) -> CGEvent? {
    let types: (CGEventType, CGEventType, CGEventType)
    switch button {
    case .left: types = (.leftMouseDown, .leftMouseDragged, .leftMouseUp)
    case .right: types = (.rightMouseDown, .rightMouseDragged, .rightMouseUp)
    default: types = (.otherMouseDown, .otherMouseDragged, .otherMouseUp)
    }
    let type = phase == .down ? types.0 : phase == .drag ? types.1 : types.2
    guard
      let event = CGEvent(
        mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: button)
    else { return nil }
    event.setIntegerValueField(.mouseEventClickState, value: count)
    event.flags = flags
    return event
  }

  func move(to point: CGPoint, flags: CGEventFlags = []) throws {
    let event = CGEvent(
      mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left)
    event?.flags = flags
    try post(event)
  }

  @MainActor
  func click(
    _ button: ScreenAction.Button, at point: CGPoint, times: Int64 = 1, flags: CGEventFlags = []
  ) async throws {
    let button: CGMouseButton =
      switch button {
      case .left: .left
      case .right: .right
      case .wheel: .center
      case .back: CGMouseButton(rawValue: 3)!
      case .forward: CGMouseButton(rawValue: 4)!
      }
    // Give hover states a moment. Some menus only accept a click after one.
    try move(to: point, flags: flags)
    try await Task.sleep(for: .milliseconds(24))
    for count in 1...times {
      try post(
        Self.mouse(button, .down, at: point, count: count, flags: flags), holding: (button, point))
      try? await Task.sleep(for: .milliseconds(18))
      try post(Self.mouse(button, .up, at: point, count: count, flags: flags))
    }
  }

  @MainActor
  func drag(_ path: [CGPoint], flags: CGEventFlags = [], keepGoing: () -> Bool) async throws {
    guard let first = path.first, let last = path.last else { return }
    guard keepGoing() else { throw TaskFailure("Interrupted.") }
    try move(to: first)
    try await Task.sleep(for: .milliseconds(24))
    guard keepGoing() else { throw TaskFailure("Interrupted.") }
    try post(Self.mouse(.left, .down, at: first, flags: flags), holding: (.left, first))
    // Let go wherever the pointer is when a drag is interrupted.
    var current = first
    do {
      try await Task.sleep(for: .milliseconds(90))
      for next in path.dropFirst() {
        let start = current
        let steps = max(1, Int((hypot(next.x - start.x, next.y - start.y) / 14).rounded(.up)))
        for step in 1...steps {
          guard keepGoing() else { throw TaskFailure("Interrupted.") }
          let part = CGFloat(step) / CGFloat(steps)
          current = CGPoint(
            x: start.x + (next.x - start.x) * part, y: start.y + (next.y - start.y) * part)
          try post(
            Self.mouse(.left, .drag, at: current, flags: flags), holding: (.left, current))
          try await Task.sleep(for: .milliseconds(7))
        }
      }
      try await Task.sleep(for: .milliseconds(90))
    } catch {
      try post(Self.mouse(.left, .up, at: current, flags: flags))
      throw error
    }
    try post(Self.mouse(.left, .up, at: last, flags: flags))
  }

  // One stroke of a pen. A page looks at the pointer once for every frame it
  // draws, so a point that comes sooner would be lost. So would one that comes
  // before the app has `taken` the last one. Lifting the pen takes almost no time.
  // Returns how many points it got to.
  @MainActor
  func stroke(
    _ path: [CGPoint], frame: Duration, taken: (CGPoint) async -> Void = { _ in },
    keepGoing: () -> Bool
  ) async throws -> Int {
    guard let first = path.first, keepGoing() else { return 0 }
    let clock = ContinuousClock()
    let lift = Duration.milliseconds(4)
    try move(to: first)
    try await Task.sleep(for: lift, tolerance: .zero)
    try post(Self.mouse(.left, .down, at: first), holding: (.left, first))
    var next = clock.now + lift
    var (count, current) = (1, first)
    do {
      for point in path.dropFirst() {
        try await Task.sleep(until: next, tolerance: .zero, clock: clock)
        await taken(current)
        guard keepGoing() else { break }
        current = point
        try post(Self.mouse(.left, .drag, at: point), holding: (.left, point))
        count += 1
        // After a hold-up, it goes on at the same pace.
        next = max(next + frame, clock.now + frame / 2)
      }
      try await Task.sleep(for: lift, tolerance: .zero)
    } catch {
      try post(Self.mouse(.left, .up, at: current))
      throw error
    }
    try post(Self.mouse(.left, .up, at: current))
    try await Task.sleep(for: lift, tolerance: .zero)
    return count
  }

  @MainActor
  func scroll(at point: CGPoint, dx: CGFloat, dy: CGFloat, flags: CGEventFlags = []) async throws {
    try move(to: point)
    let steps = max(1, min(40, Int((max(abs(dx), abs(dy)) / 90).rounded(.up))))
    var sent = (x: 0, y: 0)
    for step in 1...steps {
      let part = CGFloat(step) / CGFloat(steps)
      let next = (x: Int((dx * part).rounded()), y: Int((dy * part).rounded()))
      // The model counts down and right as positive. Wheel events are the reverse.
      let event = CGEvent(
        scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
        wheel1: Int32(sent.y - next.y), wheel2: Int32(sent.x - next.x), wheel3: 0)
      event?.location = point
      event?.flags = flags
      try post(event)
      sent = next
      try await Task.sleep(for: .milliseconds(9))
    }
  }

  func press(_ chord: Chord) throws {
    for key in chord.keys {
      switch key {
      case .text(let character): try type(character)
      case .code(let code):
        for down in [true, false] {
          let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)
          event?.flags = chord.flags.union(Self.extra(code))
          try post(event)
        }
      }
    }
  }

  // The keys printed with symbols: play, skip and brightness.
  enum Special: Int {
    case brighter = 2
    case dimmer = 3
    case play = 16
    case next = 17
    case previous = 18
  }

  func press(_ key: Special) throws {
    for state in [0xA, 0xB] {
      let event = NSEvent.otherEvent(
        with: .systemDefined, location: .zero, modifierFlags: .init(rawValue: UInt(state << 8)),
        timestamp: 0, windowNumber: 0, context: nil, subtype: 8,
        data1: key.rawValue << 16 | state << 8, data2: -1)
      try post(event?.cgEvent)
    }
  }

  // Real arrow and function keys carry these flags, and some apps check for them.
  private static func extra(_ code: CGKeyCode) -> CGEventFlags {
    switch Int(code) {
    case kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow:
      return [.maskSecondaryFn, .maskNumericPad]
    case kVK_Home, kVK_End, kVK_PageUp, kVK_PageDown, kVK_ForwardDelete, kVK_F1, kVK_F2, kVK_F3,
      kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10, kVK_F11, kVK_F12:
      return .maskSecondaryFn
    default: return []
    }
  }

  func type(_ character: Character) throws {
    if character.isNewline || character == "\t" {
      let code = CGKeyCode(character == "\t" ? kVK_Tab : kVK_Return)
      return try press(Chord(flags: [], keys: [.code(code)]))
    }
    let units = Array(String(character).utf16)
    let code: CGKeyCode = character == " " ? CGKeyCode(kVK_Space) : 0
    // One event carries at most 20 units, enough for any ordinary emoji.
    for start in stride(from: 0, to: units.count, by: 20) {
      let part = Array(units[start..<min(units.count, start + 20)])
      for down in [true, false] {
        let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)
        event?.flags = []
        event?.keyboardSetUnicodeString(stringLength: part.count, unicodeString: part)
        try post(event)
      }
    }
  }
}

extension Chord {
  init(flags: CGEventFlags, keys: [Key]) {
    self.flags = flags
    self.keys = keys
  }
}

// Physical input only. The agent steps aside while the user is at the controls.
struct UserInput {
  // Moving the pointer changes nothing on screen. A click, key or scroll might.
  enum Activity { case none, pointer, input }
  private typealias Counts = (moves: UInt32, inputs: UInt32)
  private static let inputs: [CGEventType] = [
    .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel,
  ]
  private var mark = Self.read()

  private static func read() -> Counts {
    func total(_ types: [CGEventType]) -> UInt32 {
      types.reduce(0) { $0 &+ CGEventSource.counterForEventType(.hidSystemState, eventType: $1) }
    }
    return (
      total([.mouseMoved, .leftMouseDragged, .rightMouseDragged]), total(inputs)
    )
  }

  mutating func reset() { mark = Self.read() }

  // How long ago the user last clicked, typed or scrolled.
  static var quiet: TimeInterval {
    inputs.map { CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: $0) }.min()!
  }

  // A bumped desk makes a few moves. Taking the mouse makes dozens.
  var activity: Activity {
    let now = Self.read()
    return now.inputs != mark.inputs ? .input : now.moves &- mark.moves > 8 ? .pointer : .none
  }
}
