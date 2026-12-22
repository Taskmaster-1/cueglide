import CoreGraphics
import Foundation
import Vision

enum WindowText {
  // Vision returns normalized bottom-left coordinates. Accessibility uses
  // top-left screen points, independently of the window's backing scale.
  static func locate(_ query: String, in image: CGImage, frame: CGRect) throws -> CGRect? {
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.usesLanguageCorrection = false
    request.recognitionLanguages = ["en-US"]
    try VNImageRequestHandler(cgImage: image).perform([request])
    let matches = (request.results ?? []).filter { observation in
      guard let line = observation.topCandidates(1).first, line.confidence >= 0.7 else {
        return false
      }
      return line.string.trimmingCharacters(in: .whitespacesAndNewlines)
        .localizedCaseInsensitiveCompare(query) == .orderedSame
    }
    guard matches.count == 1, let box = matches.first?.boundingBox else { return nil }
    let rect = CGRect(
      x: frame.minX + box.minX * frame.width,
      y: frame.minY + (1 - box.maxY) * frame.height,
      width: box.width * frame.width,
      height: box.height * frame.height)
    guard !rect.isEmpty, frame.contains(rect) else { return nil }
    return rect
  }
}

// Match complete labels only. A position disambiguates repeated controls,
// and is never a substitute for the name. Both APIs use top-left screen points.
enum LabelQuery {
  enum Failure: Error { case ambiguous }

  private enum Position {
    case ordinal(Int), last, left, right, top, bottom, cursor
    case relative(String, String)
  }

  private static func parse(_ name: inout String, guidance: Bool) -> Position? {
    let words = name.lowercased().split(separator: " ")
    guard words.count > 1, let first = words.first else { return nil }
    let numbers = [
      "first", "second", "third", "fourth", "fifth", "sixth", "seventh", "eighth", "ninth", "tenth",
    ]
    let prefixes: [String: Position] = [
      "leftmost": .left, "rightmost": .right, "topmost": .top, "bottommost": .bottom,
      "top": .top, "bottom": .bottom, "last": .last,
    ]
    if let position = numbers.firstIndex(of: String(first)).map(Position.ordinal)
      ?? prefixes[String(first)]
    {
      name = String(name.dropFirst(first.count + 1))
      return position
    }
    var suffixes: [(String, Position)] = [
      (" on the left", .left), (" on the right", .right),
      (" at the top", .top), (" at the bottom", .bottom),
    ]
    if guidance {
      for word in ["the cursor", "my cursor", "the pointer", "my pointer"] {
        suffixes.append((" near " + word, .cursor))
        suffixes.append((" closest to " + word, .cursor))
      }
    }
    for (suffix, position) in suffixes where name.lowercased().hasSuffix(suffix) {
      name.removeLast(suffix.count)
      return position
    }
    if guidance {
      for relation in ["above", "below", "to the left of", "to the right of"] {
        if let range = name.range(of: " \(relation) ", options: .caseInsensitive) {
          let anchor = String(name[range.upperBound...])
          name = String(name[..<range.lowerBound])
          return .relative(relation, anchor)
        }
      }
    }
    return nil
  }

  private static let types = [
    " button": ["AXButton", "AXMenuButton", "AXPopUpButton"],
    " field": ["AXTextField", "AXTextArea"], " checkbox": ["AXCheckBox"],
    " link": ["AXLink"], " menu item": ["AXMenuItem"],
  ]

  static func hasQualifiers(_ query: String) -> Bool {
    var name = query.lowercased()
    return name.hasPrefix("the ") || types.keys.contains(where: { name.hasSuffix($0) })
      || parse(&name, guidance: false) != nil
  }

  static func resolve(
    _ query: String, labels: [String], roles: [String]? = nil, pointer: CGPoint? = nil,
    guidance: Bool = false, frame: (Int) -> CGRect?
  ) throws -> Int? {
    guard roles == nil || roles?.count == labels.count else { throw Failure.ambiguous }
    let trim =
      roles == nil
      ? CharacterSet.whitespacesAndNewlines
      : .whitespacesAndNewlines.union(CharacterSet(charactersIn: "…."))
    func matches(_ name: String) -> [Int] {
      guard !name.isEmpty else { return [] }
      return labels.indices.filter {
        labels[$0].trimmingCharacters(in: trim).localizedCaseInsensitiveCompare(name)
          == .orderedSame
      }
    }
    func unique(_ indices: [Int]) throws -> Int? {
      guard indices.count < 2 else { throw Failure.ambiguous }
      return indices.first
    }
    var name = query.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    if let literal = try unique(matches(name)) { return literal }
    if name.lowercased().hasPrefix("the ") {
      name.removeFirst(4)
      if let literal = try unique(matches(name)) { return literal }
    }
    let position = parse(&name, guidance: guidance)
    var hits = matches(name)
    if hits.isEmpty, let roles {
      for (suffix, allowed) in types where name.lowercased().hasSuffix(suffix) {
        hits = matches(String(name.dropLast(suffix.count))).filter { allowed.contains(roles[$0]) }
        break
      }
    }
    guard let position else { return try unique(hits) }
    guard !hits.isEmpty else { return nil }
    func bounds(_ index: Int) throws -> CGRect {
      guard let rect = frame(index), !rect.isEmpty, !rect.isInfinite, !rect.isNull,
        rect.midX.isFinite, rect.midY.isFinite
      else { throw Failure.ambiguous }
      return rect
    }
    let boxes = try hits.map { (index: $0, box: try bounds($0)) }
    // Allow small bounding-box jitter in OCR and Accessibility coordinates.
    func nearest(_ score: (CGRect) -> CGFloat) throws -> Int? {
      let ranked = boxes.map { ($0.index, score($0.box)) }.sorted { $0.1 < $1.1 }
      guard let best = ranked.first, best.1.isFinite else { return nil }
      if ranked.count > 1 && ranked[1].1 - best.1 < 4 { throw Failure.ambiguous }
      return best.0
    }
    switch position {
    case .left: return try nearest { $0.midX }
    case .right: return try nearest { -$0.midX }
    case .top: return try nearest { $0.midY }
    case .bottom: return try nearest { -$0.midY }
    case .cursor:
      guard let pointer else { return nil }
      return try nearest {
        let distance = hypot(
          max(0, abs(pointer.x - $0.midX) - $0.width / 2),
          max(0, abs(pointer.y - $0.midY) - $0.height / 2))
        return distance <= 180 ? distance : .infinity
      }
    case .relative(let relation, let label):
      guard let index = try unique(matches(label)) else { return nil }
      let anchor = try bounds(index)
      return try nearest { box in
        let sameColumn = box.maxX > anchor.minX && box.minX < anchor.maxX
        let sameRow = box.maxY > anchor.minY && box.minY < anchor.maxY
        switch relation {
        case "above" where sameColumn && box.maxY <= anchor.minY: return anchor.minY - box.maxY
        case "below" where sameColumn && box.minY >= anchor.maxY: return box.minY - anchor.maxY
        case "to the left of" where sameRow && box.maxX <= anchor.minX:
          return anchor.minX - box.maxX
        case "to the right of" where sameRow && box.minX >= anchor.maxX:
          return box.minX - anchor.maxX
        default: return .infinity
        }
      }
    case .ordinal, .last:
      // Group by row before sorting horizontally. Independent pairwise y
      // tolerances would yield a non-transitive sort on staggered rows.
      let sorted = boxes.sorted { $0.box.midY < $1.box.midY }
      var remaining = sorted[...]
      var order: [Int] = []
      while let first = remaining.first {
        let row = remaining.prefix {
          $0.box.midY - first.box.midY <= min(first.box.height, $0.box.height) / 2
        }.sorted { $0.box.midX < $1.box.midX }
        for (a, b) in zip(row, row.dropFirst()) where b.box.midX - a.box.midX < 4 {
          throw Failure.ambiguous
        }
        order.append(contentsOf: row.map(\.index))
        remaining = remaining.dropFirst(row.count)
      }
      if case .ordinal(let index) = position {
        return order.indices.contains(index) ? order[index] : nil
      }
      return order.last
    }
  }
}
