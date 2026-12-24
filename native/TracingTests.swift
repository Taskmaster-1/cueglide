import CoreGraphics

// A simple picture, drawn here, becomes strokes. How a photo looks is judged by eye.
private func expect(
  _ value: Bool, _ about: @autoclosure () -> String = "", line: UInt = #line
) {
  if !value { fatalError("Tracing test failed on line \(line). \(about())") }
}

private let ring = CGRect(x: 12, y: 20, width: 96, height: 96)
private let box = CGRect(x: 14, y: 200, width: 92, height: 300)

// Black on white, counted from the top like the strokes. It is narrow, because a build
// without optimization takes its time for every pixel.
private func picture(_ width: Int, _ height: Int = 600, _ draw: (CGContext) -> Void) -> CGImage {
  let context = CGContext(
    data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
    space: CGColorSpace(name: CGColorSpace.sRGB)!,
    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
  context.translateBy(x: 0, y: CGFloat(height))
  context.scaleBy(x: 1, y: -1)
  context.setFillColor(gray: 1, alpha: 1)
  context.fill(CGRect(x: 0, y: 0, width: width, height: height))
  context.setFillColor(gray: 0, alpha: 1)
  context.setLineWidth(4)
  draw(context)
  return context.makeImage()!
}

// Lifting the pen counts as one more point.
private func cost(_ strokes: [[CGPoint]]) -> Int { strokes.reduce(0) { $0 + $1.count + 1 } }

enum TracingTests {
  static func run() async throws {
    let image = picture(120) {
      $0.strokeEllipse(in: ring)
      $0.fill(box)
    }
    let start = ContinuousClock.now
    let strokes = try Tracing.strokes(of: image, points: 160)
    expect(ContinuousClock.now - start < .seconds(30))
    // There is more to draw than there is time for.
    expect((130...160).contains(cost(strokes)), "\(cost(strokes))")
    shapes(strokes)
    expect(try Tracing.strokes(of: image, points: 160) == strokes)
    try pale()
    try jacket()
    blank()
  }

  // The strokes lie on the ring and go all the way around it. The box is hatched, and
  // what is white stays empty.
  private static func shapes(_ strokes: [[CGPoint]]) {
    expect(strokes.allSatisfy { $0.count > 1 })
    var isDrawn = [Bool](repeating: false, count: 12)
    var hatching = 0
    for point in strokes.joined() {
      expect((0...1).contains(point.x) && (0...1).contains(point.y), "\(point)")
      let place = CGPoint(x: point.x * 120, y: point.y * 600)
      let (x, y) = (place.x - ring.midX, place.y - ring.midY)
      if place.y > 160 {
        expect(box.insetBy(dx: -5, dy: -5).contains(place), "\(place)")
        hatching += box.insetBy(dx: 10, dy: 10).contains(place) ? 1 : 0
      } else {
        expect(abs(hypot(x, y) - ring.width / 2) < 5, "\(place)")
        isDrawn[min(11, Int((atan2(y, x) / .pi + 1) * 6))] = true
      }
    }
    expect(!isDrawn.contains(false), "\(isDrawn)")
    expect(hatching > 20, "\(hatching)")
  }

  // A face as bright as it gets, in front of a wall that is brighter still. Its outline
  // goes all the way around.
  private static func pale() throws {
    let face = CGRect(x: 84, y: 47, width: 132, height: 172)
    let image = picture(300, 390) {
      $0.setFillColor(gray: 0.9, alpha: 1)
      $0.fill(CGRect(x: 0, y: 0, width: 300, height: 390))
      $0.setFillColor(red: 0.8, green: 0.55, blue: 0.4, alpha: 1)
      $0.fillEllipse(in: face)
      $0.setFillColor(red: 0.2, green: 0.35, blue: 0.6, alpha: 1)
      $0.fill(CGRect(x: 48, y: 250, width: 204, height: 101))
    }
    var isDrawn = [Bool](repeating: false, count: 12)
    for stroke in try Tracing.strokes(of: image) {
      for (a, b) in zip(stroke, stroke.dropFirst()) {
        for part in stride(from: 0, through: 1, by: 0.1) {
          let x = ((a.x + (b.x - a.x) * part) * 300 - face.midX) / face.width
          let y = ((a.y + (b.y - a.y) * part) * 390 - face.midY) / face.height
          if abs(hypot(x, y) - 0.5) < 0.05 {
            isDrawn[min(11, Int((atan2(y, x) / .pi + 1) * 6))] = true
          }
        }
      }
    }
    expect(!isDrawn.contains(false), "\(isDrawn)")
  }

  // Too much to hatch in the time that is left. All of it or nothing is hatched, not
  // the upper half.
  private static func jacket() throws {
    let jacket = CGRect(x: 20, y: 60, width: 260, height: 300)
    let image = picture(300, 390) { $0.fill(jacket) }
    var counts: [Int] = []
    for time in [30, 60, 120, 1000] {
      let strokes = try Tracing.strokes(of: image, points: time)
      expect(cost(strokes) <= time)
      var isHatched = [Bool](repeating: false, count: 9)
      for stroke in strokes {
        for (a, b) in zip(stroke, stroke.dropFirst()) {
          for part in stride(from: 0, through: 1, by: 0.02) {
            let x = ((a.x + (b.x - a.x) * part) * 300 - jacket.minX) / jacket.width
            let y = ((a.y + (b.y - a.y) * part) * 390 - jacket.minY) / jacket.height
            guard (0.1..<0.9).contains(x), (0.1..<0.9).contains(y) else { continue }
            isHatched[Int((x - 0.1) / 0.8 * 3) + 3 * Int((y - 0.1) / 0.8 * 3)] = true
          }
        }
      }
      counts.append(isHatched.count { $0 })
    }
    expect(counts.allSatisfy { $0 == 0 || $0 == 9 } && counts.last == 9, "\(counts)")
  }

  private static func blank() {
    do {
      let strokes = try Tracing.strokes(of: picture(40) { _ in })
      expect(false, "\(strokes.count) strokes")
    } catch {
      expect((error as? TaskFailure)?.message == "There’s nothing to draw in this picture.")
    }
  }
}
