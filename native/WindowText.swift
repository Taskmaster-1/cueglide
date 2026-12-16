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
