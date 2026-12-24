import Accelerate
import CoreGraphics
import Vision
import simd

// Turns a picture into pen strokes, in the order a person would draw them.
//
// First the picture becomes a drawing in ink: lines where the light changes, and
// black for brows, pupils and lips. Then a pen follows that ink. The strokes that
// say the most for their time are drawn, and what is dark gets hatched with the
// time that is left.
enum Tracing {
  // Points from 0 to 1 across and down the picture. Lifting the pen counts as one
  // more, because it takes about as long.
  static func strokes(of image: CGImage, points budget: Int = 1000) throws -> [[CGPoint]] {
    let scale = min(640 / CGFloat(image.height), 960 / CGFloat(image.width))
    let w = max(8, Int(CGFloat(image.width) * scale))
    let h = max(8, Int(CGFloat(image.height) * scale))
    let gray = Field(w, h) {
      let all = CGRect(x: 0, y: 0, width: w, height: h)
      $0.fill(all)
      $0.draw(image, in: all)
    }
    let subject = Subject(image, gray)
    let ink = Ink(gray, subject)

    // Lines come first, but where it is dark they leave time for the shading.
    let hurry = 1400 / Float(max(budget, 1))
    let lines = trace(ink, subject, slack: min(1.4, max(0.6, hurry.squareRoot())))
    let dark = Field(w, h) { ink.tone[$0] * max(0.4, subject.head[$0]) }.sum * 0.018
    var left = min(budget, Int(max(0.66 * Float(budget), Float(budget) - dark)))
    let chosen = fit(lines, in: &left)
    let drawn = arrange(chosen)
    left = budget - drawn.reduce(0) { $0 + $1.count + 1 }
    let shades = shade(ink, subject, around: chosen, in: &left)
    guard !lines.isEmpty || !shades.isEmpty else {
      throw TaskFailure("There’s nothing to draw in this picture.")
    }
    return (drawn + arrange(shades)).map { path in
      path.map { p in
        let part = simd_clamp(p / Spot(Float(w), Float(h)), Spot(0, 0), Spot(1, 1))
        return CGPoint(x: CGFloat(part.x), y: CGFloat(part.y))
      }
    }
  }
}

private typealias Spot = SIMD2<Float>

private struct Stroke {
  // Every pixel on the way, and the points that are enough to draw it.
  let path: [Spot]
  let points: [Spot]
  // Outlines first, then features, hair, clothes, and the shading of the head and
  // of the rest.
  let turn: Int
  // What it adds to the picture for its time.
  let value: Float
}

// 1 halfway between inside and outside, and 0 on both sides.
private func halfway(_ share: Float) -> Float { 4 * share * (1 - share) }

// From 0 at the first value to 1 at the second.
private func ramp(_ value: Float, _ low: Float, _ high: Float) -> Float {
  min(1, max(0, (value - low) / (high - low)))
}

// MARK: What to draw

private struct Face {
  // From the brows to the chin, and with all of its hair.
  let box: CGRect
  let head: CGRect
  let skin: [CGPoint]
  let pupils: [CGPoint]
  // The eyes, brows and lips, and the base of the nose.
  let parts: [[CGPoint]]

  init?(_ seen: VNFaceObservation, _ w: Int, _ h: Int) {
    guard let marks = seen.landmarks else { return nil }
    let lists = [
      marks.leftEye, marks.rightEye, marks.leftEyebrow, marks.rightEyebrow, marks.outerLips,
      marks.nose, marks.faceContour, marks.leftPupil, marks.rightPupil,
    ].map { $0?.pointsInImage(imageSize: CGSize(width: w, height: h)) ?? [] }
    guard lists.allSatisfy({ !$0.isEmpty }) else { return nil }
    box = VNImageRectForNormalizedRect(seen.boundingBox, w, h)
    let (size, jaw) = (box.height, lists[6])
    head = box.insetBy(dx: -size * 0.38, dy: -size * 0.35).offsetBy(dx: 0, dy: size * 0.22)
    skin = jaw + [jaw[jaw.count - 1], jaw[0]].map { CGPoint(x: $0.x, y: $0.y + size * 0.4) }
    pupils = lists[7] + lists[8]
    parts = lists[..<5] + [Array(lists[5].dropFirst(2).dropLast())]
  }
}

private struct Subject {
  // What belongs to it. The background is left out, and so is a web page around the
  // photo.
  let mask: Field
  let frame: Field
  let isPerson: Bool
  let head: Field
  let skin: Field
  // The pupils, with the size of the iris.
  let eyes: [(center: Spot, size: Float)]
  // Eyes, brows, nose and mouth.
  let detail: Field
  // The outlines of the body and the face.
  let rim: Field
  // The middle of the largest face, and how far its eyes are apart.
  let middle: Spot
  let gap: Float

  init(_ image: CGImage, _ gray: Field) {
    let (w, h) = (gray.w, gray.h)
    let handler = VNImageRequestHandler(cgImage: image)
    let marks = VNDetectFaceLandmarksRequest()
    try? handler.perform([marks])
    let faces = (marks.results ?? []).compactMap { Face($0, w, h) }

    // The person, or else what is in front, or else all of it.
    let person = VNGeneratePersonSegmentationRequest()
    person.outputPixelFormat = kCVPixelFormatType_OneComponent32Float
    if !faces.isEmpty { try? handler.perform([person]) }
    let body = Field(person.results?.first?.pixelBuffer, w, h)
    isPerson = body != nil
    let front = VNGenerateForegroundInstanceMaskRequest()
    if !isPerson { try? handler.perform([front]) }
    let thing = front.results?.first.flatMap {
      try? $0.generateScaledMaskForImage(forInstances: $0.allInstances, from: handler)
    }
    mask = body?.withoutCrumbs() ?? Field(thing, w, h)?.filled() ?? Field(w, h) { _ in 1 }

    // Vision counts from the bottom, like CoreGraphics.
    func spot(_ p: CGPoint) -> Spot { Spot(Float(p.x), Float(h) - Float(p.y)) }
    let box = faces.map(\.box).max { $0.height < $1.height }
    middle = spot(CGPoint(x: box?.midX ?? CGFloat(w) / 2, y: box?.midY ?? CGFloat(h) / 2))
    gap = Float(box?.height ?? 140) * 0.42
    eyes = faces.flatMap { face in face.pupils.map { (spot($0), Float(face.box.height) / 24) } }
    frame = faces.isEmpty ? Field(w, h) { _ in 1 } : gray.photo(around: middle)
    func paint(_ blur: Float, _ draw: (CGContext, Face) -> Void) -> Field {
      Field(w, h) { context in for face in faces { draw(context, face) } }.blurred(blur)
    }
    head = paint(3) { $0.fillEllipse(in: $1.head) }
    skin = paint(gap * 0.06) {
      $0.addLines(between: $1.skin)
      $0.fillPath()
    }
    detail = paint(gap * 0.12) { context, face in
      context.setLineWidth(face.box.height * 0.13)
      for part in face.parts where !part.isEmpty {
        context.addLines(between: part + [part[0]])
        context.drawPath(using: .fillStroke)
      }
    }
    let (outer, inner) = (mask.blurred(3), skin.blurred(3))
    rim = Field(w, h) { max(halfway(outer[$0]), halfway(inner[$0])) }
  }
}

// MARK: The picture in ink

private struct Ink {
  // What the pen should leave on the paper, and the parts of it that are filled.
  let sheet: Field
  let solid: Field
  // How much darker it is than right beside it.
  let depth: Field
  // How dark the shading is.
  let tone: Field
  // The picture itself, from the darkest to the brightest part of the subject.
  let light: Field
  // Lines follow the light, and the edge of the subject where both sides are as light.
  let guide: Field

  init(_ gray: Field, _ subject: Subject) {
    let (w, h, skin, detail) = (gray.w, gray.h, subject.skin, subject.detail)
    let mask = Field(w, h) { subject.mask[$0] * subject.frame[$0] }
    let white = gray.level(0.98) { mask[$0] > 0.6 } ?? 1
    let black = min(white - 0.2, gray.level(0.02) { mask[$0] > 0.6 } ?? 0)
    let light = gray.map { ramp($0, black, white) }.blurred(0.5)

    // Skin of any colour stays white. Hair and clothes are shaded from a middle
    // grey on, and in a face only what is much darker, like a beard.
    let paper = max(0.25, light.level(0.6) { skin[$0] > 0.5 && detail[$0] < 0.5 } ?? 0.8)
    let tone = Field(w, h) { i in
      let from = 0.25 + 0.25 * skin[i]
      return ramp(1 - light[i] / paper, from, from + 0.35) * mask[i]
    }.blurred(1.4)

    // Brows, pupils and lips are darker than what is right beside them.
    let (near, change) = light.surroundings(subject.gap * 0.12)
    let depth = Field(w, h) { max(0, near[$0] - light[$0]) / (change[$0] + 0.03) }
    let solid = Field(w, h) { ramp(depth[$0], 0.5, 1) * min(1, detail[$0] * 1.5) * mask[$0] }
    (self.light, self.tone, self.depth, self.solid) = (light, tone, depth, solid)

    // Fine lines in the face, and strong ones everywhere. Light hair isn’t shaded, so
    // its strands are lines too, even faint ones.
    let (fine, strong) = (light.lines(0.9), light.lines(1.8))
    let (contrast, edge) = (light.surroundings(20).spread, subject.mask.blurred(1.5))
    let line = Field(w, h) { i in
      let bare: Float = (1 - skin[i]) * (1 - tone[i])
      let hair: Float = 2 * subject.head[i] * mask[i] * bare
      let least: Float = 0.06 - 0.045 * min(1, hair)
      let dark: Float = max(fine[i] * (0.4 + detail[i] + hair), strong[i])
      return dark / (contrast[i] + least) * ramp(edge[i], 0.2, 0.45)
    }
    guide = Field(w, h) { light[$0] - 0.1 * edge[$0] }
    // The edge of the subject, where the picture itself has no line.
    let nearby = line.blurred(4)
    sheet = Field(w, h) { i in
      let missing: Float = max(0, 1 - nearby[i] * 5)
      let bare: Float = 0.3 * pow(halfway(edge[i]), 3) * missing
      let lines: Float = ramp(max(line[i], bare), 0.03, 0.12)
      return max(solid[i], lines * subject.frame[i])
    }
  }
}

// MARK: The pen

// Follows the flow both ways. A line is kept on its ridge.
private func follow(
  _ start: Spot, _ flow: Flow, ridge: Field?, _ isFree: (Spot) -> Bool
) -> [Spot] {
  var path = [start]
  for side in [Float(1), -1] {
    var (p, way, misses) = (start, flow[start] * side, 0)
    for _ in 0..<250 {
      p += way
      let next = flow.on(p, way)
      // A sharp turn or the end of the paper ends the stroke.
      guard simd_dot(next, way) > 0.88, flow.sine.contains(p) else { break }
      way = next
      if let ridge {
        let across = Spot(way.y, -way.x)
        let (a, b) = (ridge[p - across], ridge[p + across])
        let bend = a + b - 2 * ridge[p]
        if bend < 0 { p += across * max(-0.5, min(0.5, (a - b) / bend / 2)) }
      }
      misses = isFree(p) ? 0 : misses + 1
      // Once around is enough.
      let isAround = path.dropLast(12).contains { simd_distance_squared($0, p) < 3 }
      guard misses < (ridge == nil ? 4 : 9), !isAround else { break }
      path.append(p)
    }
    path.removeLast(min(misses, path.count - 1))
    path.reverse()
  }
  return path
}

// Strokes along the flow where it is dark, the darkest places first, each with some
// room around it. Lines are followed, and areas are hatched.
private func cover(
  _ dark: Field, _ flow: Flow, over level: Float, room: Field, least: Int, isLine: Bool = false,
  _ clear: inout Field
) -> [[Spot]] {
  var paths: [[Spot]] = []
  func add(_ p: Spot) {
    guard dark.contains(p), dark[p] > level, clear[p] > room[p] * 0.95 else { return }
    let path = follow(p, flow, ridge: isLine ? dark : nil) {
      dark[$0] > level * 0.65 && clear[$0] > room[$0] * 0.65
    }
    guard path.count > least else { return }
    clear.approach(path)
    paths.append(path)
  }
  let seeds = dark.data.indices.filter { dark[$0] > level }.filter { i in
    let (p, across) = (dark.spot(i), flow.across(dark.spot(i)))
    return !isLine || dark[i] >= max(dark[p + across], dark[p - across])
  }
  var next = 0
  for seed in seeds.sorted(by: { dark[$0] > dark[$1] }) {
    add(dark.spot(seed))
    // Each hatching line leads to the ones beside it, so that they come out even.
    while !isLine, next < paths.count {
      for (index, p) in paths[next].enumerated() where index % 3 == 1 {
        add(p + flow.across(p) * room[p])
        add(p - flow.across(p) * room[p])
      }
      next += 1
    }
  }
  return paths
}

// A small spiral where the eye is darkest. It makes the drawing look at you, while
// lines side by side would be a closed eye.
private func pupil(_ eye: (center: Spot, size: Float), _ ink: Ink, _ subject: Subject) -> [Spot]? {
  let near = ink.depth.data.indices.map(ink.depth.spot).filter {
    simd_distance($0, eye.center) < eye.size * 1.2 + 1
  }
  let weight = near.reduce(Float(0)) { $0 + ink.depth[$1] }
  guard eye.size > 1.5, weight > Float(near.count) * 0.05 else { return nil }
  let center = near.reduce(Spot(0, 0)) { $0 + $1 * ink.depth[$1] } / weight
  func way(_ i: Int) -> Spot { Spot(cos(Float(i) * .pi / 3), sin(Float(i) * .pi / 3)) }
  // Seen from the side, a face has only one eye.
  let isInside = (0..<6).map { center + way($0) * eye.size * 2.6 }.allSatisfy {
    subject.mask[$0] * subject.frame[$0] > 0.5
  }
  guard isInside else { return nil }
  let size = min(3.6, max(2.2, eye.size * 0.8))
  return (0...14).map { i in
    let reach: Float = min(1, 0.2 + Float(i) / 11)
    return center + way(i) * size * reach
  }
}

// The pupils, the black parts and the lines. Most of the points go to the face.
private func trace(_ ink: Ink, _ subject: Subject, slack: Float) -> [Stroke] {
  let (sheet, detail, head) = (ink.sheet, subject.detail, subject.head)
  // Outside the head one line is enough where the picture has two.
  let room = Field(sheet.w, sheet.h) { 4.4 - 2 * head[$0] - 0.5 * detail[$0] }
  var clear = sheet.map { _ in 30 }
  let pupils = subject.eyes.compactMap { pupil($0, ink, subject) }
  for path in pupils { clear.approach(path) }
  let solids = cover(
    ink.solid.blurred(1.1), Flow(ink.solid.blurred(1.5), over: 4), over: 0.65,
    room: sheet.map { _ in 1.7 }, least: 3, &clear)
  let lines = cover(
    sheet.blurred(1), Flow(ink.guide, over: 2.2), over: 0.4, room: room, least: 3, isLine: true,
    &clear)
  // Where light meets dark, like at the hair, a line says more.
  let change = ink.light.surroundings(4).spread
  let strokes = (solids + lines).compactMap { path -> Stroke? in
    let value = path.reduce(Float(0)) { sum, p in
      sum + sheet[p] * (1 + 5 * detail[p] + 1.2 * head[p] + subject.rim[p] + 8 * change[p])
    }
    let (care, inHead) = (detail.mean(path), subject.isPerson ? head.mean(path) : 1)
    // Only features are made of very short lines.
    guard value > 9, Float(path.count) > 12 * (1 - care) else { return nil }
    var points = simplify(smooth(path, 5), slack * (0.7 - 0.25 * care - 0.15 * inHead))
    let turn = care > 0.45 ? 1 : inHead < 0.5 ? 3 : subject.rim.mean(path) > 0.4 ? 0 : 2
    // Drawing pages smooth a line, and round off what has few points.
    if turn == 1 {
      points =
        zip(points, points.dropFirst()).flatMap { a, b in
          let steps = max(1, (simd_distance(a, b) / (6 * slack)).rounded(.up))
          return stride(from: 0, to: steps, by: 1).map { a + (b - a) * $0 / steps }
        } + [points[points.count - 1]]
    }
    // One long stroke is better than several short ones.
    return Stroke(path: path, points: points, turn: turn, value: value / Float(points.count + 3))
  }
  return pupils.map { Stroke(path: $0, points: $0, turn: 1, value: .infinity) } + strokes
}

// Lines side by side where it is dark, as close together as there is time for.
private func shade(
  _ ink: Ink, _ subject: Subject, around lines: [Stroke], in left: inout Int
) -> [Stroke] {
  var clear = ink.tone.map { _ in 30 }
  for line in lines { clear.approach(line.path) }
  // They may nearly touch the lines, but not each other.
  clear = clear.map { $0 + 1.5 }
  var result: [Stroke] = []
  for inHead in [true, false] {
    let tone = Field(clear.w, clear.h) {
      (subject.head[$0] > 0.5) == inHead ? ink.tone[$0] : 0
    }
    // Along strands of hair, and across clothes at a slant.
    let flow =
      inHead
      ? Flow(ink.light, over: max(3, subject.gap * 0.08)) : Flow(ink.light, over: 14, slant: 2.4e-3)
    // Hair takes more points than clothes, where the lines are long and straight.
    let apart = tone.sum * (inHead ? 0.09 : 0.04) / Float(max(1, left))
    var room = min(max(apart, inHead ? 4.2 : 6), inHead ? 10 : subject.isPerson ? 11 : 15)
    // A jacket hatched halfway looks torn. Its lines get further apart until there
    // is time for all of them, or it stays white.
    while room < 22 {
      var next = clear
      let paths = cover(
        tone, flow, over: 0.15, room: tone.map { room / (0.4 + 0.6 * $0) },
        least: inHead ? 9 : 14, &next)
      // When time runs out in the hair, the darkest parts near the face are done.
      let strokes = paths.map { path in
        let far = path.reduce(0) { $0 + simd_distance($1, subject.middle) } / Float(path.count)
        return Stroke(
          path: path, points: simplify(smooth(path, 16), 0.9), turn: inHead ? 4 : 5,
          value: -far - 3 * subject.gap * (1 - tone.mean(path)))
      }
      let time = strokes.reduce(0) { $0 + $1.points.count + 1 }
      if inHead || time <= left {
        clear = next
        result += fit(strokes, in: &left)
        break
      }
      room *= max(1.2, Float(time) / Float(max(1, left)))
    }
  }
  return result
}

// MARK: Putting it together

// As many as there is time for, the best ones first.
private func fit(_ strokes: [Stroke], in left: inout Int) -> [Stroke] {
  strokes.sorted { $0.value > $1.value }.filter { stroke in
    let isFitting = stroke.points.count + 1 <= left
    left -= isFitting ? stroke.points.count + 1 : 0
    return isFitting
  }
}

// A steady hand. The ends stay where they are.
private func smooth(_ path: [Spot], _ times: Int) -> [Spot] {
  var path = path
  for _ in 0..<times {
    let last = path
    for i in path.indices.dropFirst().dropLast() {
      let sides: Spot = last[i - 1] + last[i + 1]
      path[i] = (sides + 2 * last[i]) / 4
    }
  }
  return path
}

// Leaves out points that the line would nearly go through anyway.
private func simplify(_ path: [Spot], _ slack: Float) -> [Spot] {
  let (a, b) = (path[0], path[path.count - 1])
  let length = max(simd_distance_squared(a, b), 1e-6)
  let off = path.map { simd_distance($0, a + (b - a) * ramp(simd_dot($0 - a, b - a), 0, length)) }
  let worst = off.indices.max { off[$0] < off[$1] }!
  if off[worst] <= slack { return [a, b] }
  return simplify(Array(path[...worst]), slack).dropLast() + simplify(Array(path[worst...]), slack)
}

// From the face to the shading, always on to the nearest stroke.
private func arrange(_ strokes: [Stroke]) -> [[Spot]] {
  var rest = strokes
  var result: [[Spot]] = []
  var pen = Spot(0, 0)
  while let turn = rest.map(\.turn).min() {
    func way(_ i: Int) -> Float {
      min(simd_distance(rest[i].points[0], pen), simd_distance(rest[i].points.last!, pen))
    }
    let next = rest.indices.filter { rest[$0].turn == turn }.min { way($0) < way($1) }!
    var path = rest.remove(at: next).points
    if simd_distance(path[0], pen) > simd_distance(path.last!, pen) { path.reverse() }
    // Where one goes on from the other, the pen stays down.
    if simd_distance(path[0], pen) < 4, let last = result.last, last.count + path.count <= 100 {
      result[result.count - 1] += path
    } else {
      result.append(path)
    }
    pen = path.last!
  }
  return result
}

// MARK: Pictures as numbers

private struct Field {
  let w: Int
  let h: Int
  var data: [Float]

  init(_ w: Int, _ h: Int, _ value: (Int) -> Float) {
    (self.w, self.h) = (w, h)
    data = (0..<w * h).map(value)
  }
  // Drawn in white.
  init(_ w: Int, _ h: Int, _ draw: (CGContext) -> Void) {
    var bytes = [UInt8](repeating: 0, count: w * h)
    bytes.withUnsafeMutableBytes {
      let context = CGContext(
        data: $0.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
        space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
      context.setFillColor(gray: 1, alpha: 1)
      context.setStrokeColor(gray: 1, alpha: 1)
      context.interpolationQuality = .high
      draw(context)
    }
    self.init(w, h) { Float(bytes[$0]) / 255 }
  }
  // Vision answers with a mask of its own size. One that is nearly empty is none.
  init?(_ mask: CVPixelBuffer?, _ w: Int, _ h: Int) {
    guard let mask, CVPixelBufferGetPixelFormatType(mask) == kCVPixelFormatType_OneComponent32Float
    else { return nil }
    CVPixelBufferLockBaseAddress(mask, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(mask, .readOnly) }
    let scaled = Buffer(width: w, height: h)
    Buffer(referencing: mask, planeIndex: 0).scale(destination: scaled)
    // Where it isn’t sure, the edge is a wide band. It should be a line.
    (self.w, self.h, data) = (w, h, scaled.array.map { ramp($0, 0.4, 0.6) })
    if sum < Float(w * h) * 0.015 { return nil }
  }

  subscript(i: Int) -> Float { data[i] }
  // Between the pixels.
  subscript(p: Spot) -> Float {
    let q = simd_clamp(p, Spot(0, 0), Spot(Float(w), Float(h)) - 1.001)
    let (i, part) = (Int(q.y) * w + Int(q.x), simd_fract(q))
    return (data[i] * (1 - part.x) + data[i + 1] * part.x) * (1 - part.y)
      + (data[i + w] * (1 - part.x) + data[i + w + 1] * part.x) * part.y
  }
  func spot(_ i: Int) -> Spot { Spot(Float(i % w), Float(i / w)) }
  func contains(_ p: Spot) -> Bool {
    p.x > 2 && p.y > 2 && p.x < Float(w) - 3 && p.y < Float(h) - 3
  }
  var sum: Float { data.reduce(0, +) }
  func mean(_ path: [Spot]) -> Float { path.reduce(0) { $0 + self[$1] } / Float(path.count) }
  // The value that this share of the spots is below.
  func level(_ share: Float, _ isPart: (Int) -> Bool) -> Float? {
    let part = stride(from: 0, to: data.count, by: 7).filter(isPart).map { data[$0] }.sorted()
    return part.isEmpty ? nil : part[Int(Float(part.count - 1) * share)]
  }
  func map(_ change: (Float) -> Float) -> Field { Field(w, h) { (i: Int) in change(data[i]) } }

  private typealias Buffer = vImage.PixelBuffer<vImage.PlanarF>
  func blurred(_ sigma: Float) -> Field {
    let reach = Int((sigma * 3).rounded(.up))
    let bell = (-reach...reach).map { exp(-Float($0 * $0) / (2 * sigma * sigma)) }
    let kernel = vDSP.divide(bell, vDSP.sum(bell))
    let (size, target) = (vImage.Size(width: w, height: h), Buffer(width: w, height: h))
    Buffer(pixelValues: data, size: size).separableConvolve(
      horizontalKernel: kernel, verticalKernel: kernel, edgeMode: .extend, destination: target)
    var result = self
    result.data = target.array
    return result
  }
  // The mean around each spot, and how much it varies there.
  func surroundings(_ sigma: Float) -> (mean: Field, spread: Field) {
    let (mean, power) = (blurred(sigma), map { $0 * $0 }.blurred(sigma))
    return (mean, Field(w, h) { max(0, power[$0] - mean[$0] * mean[$0]).squareRoot() })
  }
  // Where it is darker than on both sides.
  func lines(_ sigma: Float) -> Field {
    let (narrow, wide) = (blurred(sigma), blurred(sigma * 1.6))
    return Field(w, h) { wide[$0] - narrow[$0] }
  }

  // Every spot that can be reached from the first ones over open spots.
  func reach(from first: [Int], _ isOpen: (Int) -> Bool) -> [Bool] {
    var isReached = [Bool](repeating: false, count: w * h)
    var next = first
    while let i = next.popLast() {
      guard data.indices.contains(i), !isReached[i], isOpen(i) else { continue }
      isReached[i] = true
      // Not from the end of a row to the start of the next one.
      next += [i - 1, i + 1, i - w, i + w].filter { abs($0 % w - i % w) < 2 }
    }
    return isReached
  }
  // The spots near the edge of the picture.
  func border(_ share: Float) -> [Int] {
    let edge = share * Float(min(w, h))
    return data.indices.filter { i in
      let p = spot(i)
      return min(p.x, p.y, Float(w - 1) - p.x, Float(h - 1) - p.y) <= edge
    }
  }
  // What a shape surrounds belongs to it.
  func filled() -> Field {
    let isOutside = reach(from: border(0)) { data[$0] < 0.5 }
    return Field(w, h) { isOutside[$0] ? data[$0] : 1 }
  }
  // Leaves out what is tiny next to the largest part, like a cup on the table.
  func withoutCrumbs() -> Field {
    var parts: [[Int]] = []
    var isSeen = data.map { $0 <= 0.5 }
    for start in data.indices where !isSeen[start] {
      var part: [Int] = []
      var next = [start]
      isSeen[start] = true
      while let i = next.popLast() {
        part.append(i)
        for j in [i - 1, i + 1, i - w, i + w]
        where data.indices.contains(j) && abs(j % w - i % w) < 2 && !isSeen[j] {
          isSeen[j] = true
          next.append(j)
        }
      }
      parts.append(part)
    }
    let largest = parts.map(\.count).max() ?? 0
    var result = self
    for i in parts.filter({ $0.count * 20 < largest }).joined() { result.data[i] = 0 }
    return result
  }
  // A web page has one colour around a photo, which is a circle or a square with an
  // edge that isn’t worth drawing. In front of a plain wall a person has another shape.
  func photo(around middle: Spot) -> Field {
    let corners = [w + 1, 2 * w - 2, w * (h - 2) + 1, w * (h - 1) - 2].map { data[$0] }
    let isPage = data.map { gray in corners.contains { abs($0 - gray) < 0.01 } }
    let page = reach(from: border(0.12)) { isPage[$0] }
    let photo = reach(from: [Int(middle.y) * w + Int(middle.x)]) { !page[$0] }
    let spots = data.indices.filter { photo[$0] }.map(spot)
    let low = spots.reduce(middle, simd_min)
    let high = spots.reduce(middle, simd_max)
    func place(_ i: Int) -> Spot { abs(spot(i) - (low + high) / 2) / ((high - low) / 2 + 0.5) }
    for far in [{ simd_length(place($0)) }, { place($0).max() }] as [(Int) -> Float] {
      let full = data.indices.filter { far($0) <= 1 }
      let both = full.count { photo[$0] }
      if both * 20 > (full.count + spots.count - both) * 17 {
        return Field(w, h) { ramp(1 - far($0), 0.03, 0.05) }
      }
    }
    let isPlain = corners.allSatisfy { abs($0 - corners[0]) < 0.01 }
    return Field(w, h) { isPlain && page[$0] ? 0 : 1 }
  }

  // As a map of how far it is to the nearest stroke, it takes in one more.
  mutating func approach(_ path: [Spot]) {
    for p in path {
      for y in max(0, Int(p.y) - 16)...min(h - 1, Int(p.y) + 16) {
        for x in max(0, Int(p.x) - 16)...min(w - 1, Int(p.x) + 16) {
          data[y * w + x] = min(data[y * w + x], simd_distance(p, Spot(Float(x), Float(y))))
        }
      }
    }
  }
}

// The direction of the lines, as twice the angle, so that opposite ones add up.
private struct Flow {
  let cosine: Field
  let sine: Field

  // Where there is no direction, lines have the slant of a right hand.
  init(_ light: Field, over reach: Float, slant: Float = 1e-5) {
    func slope(_ step: Spot) -> Field {
      Field(light.w, light.h) { light[light.spot($0) + step] - light[light.spot($0) - step] }
    }
    let (x, y) = (slope(Spot(1, 0)), slope(Spot(0, 1)))
    cosine = Field(x.w, x.h) { y[$0] * y[$0] - x[$0] * x[$0] }.blurred(reach)
    sine = Field(x.w, x.h) { -2 * x[$0] * y[$0] - slant }.blurred(reach)
  }

  subscript(p: Spot) -> Spot {
    let (c, s) = (cosine[p], sine[p])
    let part = c / max(hypot(c, s), 1e-12)
    let y = max(0, (1 - part) / 2).squareRoot()
    return Spot(max(0, (1 + part) / 2).squareRoot(), s < 0 ? -y : y)
  }
  func across(_ p: Spot) -> Spot { Spot(self[p].y, -self[p].x) }
  // The same way as before, not back.
  func on(_ p: Spot, _ way: Spot) -> Spot { simd_dot(self[p], way) < 0 ? -self[p] : self[p] }
}
