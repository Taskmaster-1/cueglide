import AppKit
import ImageIO

// Parts of the screen that the user wants drawn, attached or kept as a file.
// They stay in memory until something needs a file.
@MainActor
final class Pictures {
  typealias Lines = [[CGPoint]]
  private struct Picture {
    let title: String
    let image: CGImage
    var lines: Task<Lines, Error>?
    var file: URL?
    var isNew = true
  }

  private let home: URL
  private let folder: URL
  private let trace: @Sendable (CGImage) throws -> Lines
  private var isClean = false
  private var all: [Picture] = []

  // The tests bring their own folders and simple lines.
  init(
    home: URL = .homeDirectory,
    folder: URL = .temporaryDirectory.appending(path: "Cueglide pictures"),
    trace: @escaping @Sendable (CGImage) throws -> Lines = { try Tracing.strokes(of: $0) }
  ) {
    self.home = home.resolvingSymlinksInPath()
    self.folder = folder
    self.trace = trace
  }

  private static func title(_ name: String) -> String {
    let file = (name as NSString).lastPathComponent as NSString
    let isPicture = ["png", "jpg", "jpeg"].contains(file.pathExtension.lowercased())
    return isPicture ? file.deletingPathExtension : file as String
  }
  private static func isPath(_ name: String) -> Bool { name.contains("/") }

  // “photo” and “Photo.png” are the same picture. A path means just that file.
  private func index(of name: String) -> Int? {
    if Self.isPath(name) {
      let url = expand(name)
      return all.firstIndex { $0.file == url }
    }
    let title = Self.title(name).lowercased()
    return all.firstIndex { $0.title.lowercased() == title }
  }

  private func start(_ image: CGImage) -> Task<Lines, Error> {
    Task.detached(priority: .userInitiated) { [trace] in try trace(image) }
  }

  // A new request starts. Those that are here came with an earlier one.
  func begin() { for index in all.indices { all[index].isNew = false } }

  // With a path for a name, the user gets a file. Returns what it is called.
  func add(_ image: CGImage, as name: String) throws -> String {
    var picture = Picture(title: Self.title(name), image: image)
    if Self.isPath(name) {
      picture.file = try keep(image, at: name)
    } else {
      // The page to draw on usually comes next, so this gets a head start.
      picture.lines = start(image)
    }
    all.removeAll { $0.title.lowercased() == picture.title.lowercased() }
    all.append(picture)
    // Sharp pictures are large, and the older ones have been used by now.
    if all.count > 4 { all.removeFirst() }
    return picture.file?.lastPathComponent ?? picture.title
  }

  // MARK: Files

  private func expand(_ path: String) -> URL {
    let rest = path.hasPrefix("~/") ? home.appending(path: path.dropFirst(2)) : nil
    return (rest ?? URL(filePath: path)).standardizedFileURL.resolvingSymlinksInPath()
  }

  private static let types = ["png": "public.png", "jpg": "public.jpeg", "jpeg": "public.jpeg"]

  // Only where people keep such files, and never in place of another one.
  private func keep(_ image: CGImage, at path: String) throws -> URL {
    let isKnown = Self.types[(path as NSString).pathExtension.lowercased()] != nil
    let url = expand(isKnown ? path : path + ".png")
    let folder = url.deletingLastPathComponent().resolvingSymlinksInPath()
    let isAllowed = ["Desktop", "Documents", "Downloads", "Pictures"].contains { name in
      let place = home.appending(path: name).resolvingSymlinksInPath().pathComponents
      let rest = folder.pathComponents.dropFirst(place.count) + [url.lastPathComponent]
      return folder.pathComponents.starts(with: place) && !rest.contains { $0.hasPrefix(".") }
    }
    guard isAllowed else {
      throw TaskFailure("a file can go to ~/Desktop, ~/Documents, ~/Downloads or ~/Pictures.")
    }
    var next = url
    for count in 2..<100 where FileManager.default.fileExists(atPath: next.path) {
      let name = url.deletingPathExtension().lastPathComponent
      next = url.deletingLastPathComponent().appending(
        path: "\(name) \(count).\(url.pathExtension)")
    }
    try write(image, to: next)
    return next
  }

  private func write(_ image: CGImage, to url: URL) throws {
    let data = NSMutableData()
    let type = Self.types[url.pathExtension.lowercased()] ?? "public.png"
    guard let output = CGImageDestinationCreateWithData(data, type as CFString, 1, nil) else {
      throw TaskFailure("Couldn’t make a file of this picture.")
    }
    CGImageDestinationAddImage(
      output, image, [kCGImageDestinationLossyCompressionQuality: 0.92] as CFDictionary)
    do {
      guard CGImageDestinationFinalize(output) else { throw TaskFailure("") }
      try (data as Data).write(to: url, options: .withoutOverwriting)
    } catch {
      throw TaskFailure("“\(url.lastPathComponent)” couldn’t be saved there.")
    }
  }

  private func isHidden(_ url: URL) -> Bool {
    let parts = url.pathComponents
    return parts.contains { $0.hasPrefix(".") }
      || url.path.hasPrefix(home.appending(path: "Library").path + "/")
  }

  // The file for a chooser, whether it is one of these pictures, and whether that
  // came with this request.
  func file(_ name: String) throws -> (url: URL, isOwn: Bool, isNew: Bool) {
    let files = FileManager.default
    if let index = index(of: name) {
      let isNew = all[index].isNew
      if let file = all[index].file, files.isReadableFile(atPath: file.path) {
        return (file, true, isNew)
      }
      if !isClean { clean() }
      isClean = true
      let place = folder.appending(path: UUID().uuidString)
      try? files.createDirectory(
        at: place, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      let url = place.appending(path: all[index].title + ".png")
      try write(all[index].image, to: url)
      all[index].file = url
      return (url, true, isNew)
    }
    guard Self.isPath(name) else { throw missing(name) }
    let url = expand(name)
    var isFolder: ObjCBool = false
    guard !isHidden(url), files.fileExists(atPath: url.path, isDirectory: &isFolder),
      !isFolder.boolValue
    else { throw TaskFailure("there is no file “\(name)” to attach.") }
    return (url, false, false)
  }

  // A page can read a file long after it was picked, even when Cueglide has been
  // restarted. After a day it is of no use any more.
  private func clean() {
    let files = FileManager.default
    let places = try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
    for place in places ?? [] {
      let about = try? files.attributesOfItem(atPath: place.path)
      let date = about?[.modificationDate] as? Date ?? .distantPast
      if date.timeIntervalSinceNow < -24 * 3600 { try? files.removeItem(at: place) }
    }
  }

  private func missing(_ name: String) -> TaskFailure {
    TaskFailure("there is no picture called “\(name)”. Save it first, or give the path of a file.")
  }

  // MARK: Drawing

  // The strokes that draw it, and how wide it is for its height.
  func lines(_ name: String) async throws -> (lines: Lines, ratio: CGFloat) {
    guard let index = index(of: name) else { return try await lines(ofFile: name) }
    let lines = all[index].lines ?? start(all[index].image)
    all[index].lines = lines
    let image = all[index].image
    return Self.trim(try await lines.value, ratio: CGFloat(image.width) / CGFloat(image.height))
  }

  // A picture that the user has as a file.
  private func lines(ofFile name: String) async throws -> (lines: Lines, ratio: CGFloat) {
    guard Self.isPath(name) else { throw missing(name) }
    let url = try file(name).url
    let options =
      [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 2000,
      ] as CFDictionary
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
      let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options)
    else { throw TaskFailure("“\(url.lastPathComponent)” isn’t a picture.") }
    let lines = try await start(image).value
    return Self.trim(lines, ratio: CGFloat(image.width) / CGFloat(image.height))
  }

  // Only the part with lines in it. A small person in a large photo should fill
  // the paper too.
  nonisolated static func trim(_ lines: Lines, ratio: CGFloat) -> (lines: Lines, ratio: CGFloat) {
    let (across, down) = (lines.joined().map(\.x), lines.joined().map(\.y))
    guard let left = across.min(), let right = across.max(), let top = down.min(),
      let bottom = down.max(), right - left > 0.05, bottom - top > 0.05
    else { return (lines, ratio) }
    let (width, height) = (right - left, bottom - top)
    let part = lines.map { line in
      line.map { CGPoint(x: ($0.x - left) / width, y: ($0.y - top) / height) }
    }
    return (part, ratio * width / height)
  }

  // A model is off by a little. This takes the edges of the photo itself, unless
  // that is another one, or much larger than what was meant.
  static func snap(_ area: CGRect, to photo: CGRect) -> CGRect? {
    let both = area.intersection(photo)
    guard !both.isEmpty else { return nil }
    let (common, all) = (both.width * both.height, area.union(photo))
    return common >= 0.6 * all.width * all.height ? photo : nil
  }

  static func length(_ lines: [[CGPoint]]) -> CGFloat {
    var sum: CGFloat = 0
    for line in lines {
      for (start, end) in zip(line, line.dropFirst()) {
        sum += hypot(end.x - start.x, end.y - start.y)
      }
    }
    return sum
  }

  // As large as it fits, in the middle.
  static func fit(_ lines: [[CGPoint]], ratio: CGFloat, into area: CGRect) -> [[CGPoint]] {
    let width = min(area.width, area.height * ratio)
    let place = CGRect(
      x: area.midX - width / 2, y: area.midY - width / ratio / 2, width: width,
      height: width / ratio)
    return lines.filter { !$0.isEmpty }.map { line in
      line.map {
        CGPoint(x: place.minX + $0.x * place.width, y: place.minY + $0.y * place.height)
      }
    }
  }

  // The part of an area, free of all these, where a picture gets the largest.
  static func space(in area: CGRect, besides obstacles: [CGRect], ratio: CGFloat) -> CGRect? {
    func size(_ part: CGRect) -> CGFloat { min(part.width, part.height * ratio) }
    var best: CGRect?
    func search(_ area: CGRect, _ rest: ArraySlice<CGRect>) {
      guard area.width > 0, area.height > 0, best.map({ size(area) > size($0) }) ?? true else {
        return
      }
      guard let next = rest.firstIndex(where: { $0.intersects(area) }) else {
        best = area
        return
      }
      let other = rest[next].intersection(area)
      let parts = [
        CGRect(x: area.minX, y: area.minY, width: other.minX - area.minX, height: area.height),
        CGRect(x: other.maxX, y: area.minY, width: area.maxX - other.maxX, height: area.height),
        CGRect(x: area.minX, y: area.minY, width: area.width, height: other.minY - area.minY),
        CGRect(x: area.minX, y: other.maxY, width: area.width, height: area.maxY - other.maxY),
      ]
      for part in parts.sorted(by: { size($0) > size($1) }) { search(part, rest[(next + 1)...]) }
    }
    search(area, obstacles[...])
    return best
  }
}
