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
private func picture(_ width: Int, _ draw: (CGContext) -> Void) -> CGImage {
  let context = CGContext(
    data: nil, width: width, height: 600, bitsPerComponent: 8, bytesPerRow: 0,
    space: CGColorSpace(name: CGColorSpace.sRGB)!,
    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
  context.translateBy(x: 0, y: 600)
  context.scaleBy(x: 1, y: -1)
  context.setFillColor(gray: 1, alpha: 1)
  context.fill(CGRect(x: 0, y: 0, width: width, height: 600))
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

  private static func blank() {
    do {
      let strokes = try Tracing.strokes(of: picture(40) { _ in })
      expect(false, "\(strokes.count) strokes")
    } catch {
      expect((error as? TaskFailure)?.message == "There’s nothing to draw in this picture.")
    }
  }
}
