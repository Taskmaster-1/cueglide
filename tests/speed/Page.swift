import AppKit
import WebKit

// Shows a page with Safari's engine in a window beyond the edge of every
// display. It never comes to the front. Ends when its input closes.
final class FarWindow: NSWindow {
  override func constrainFrameRect(_ frame: NSRect, to screen: NSScreen?) -> NSRect { frame }
}

@main struct Page {
  @MainActor static func main() {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let window = FarWindow(
      contentRect: NSRect(x: -9000, y: -9000, width: 900, height: 700), styleMask: [.titled],
      backing: .buffered, defer: false)
    let page = WKWebView(frame: window.contentView!.bounds)
    window.contentView = page
    page.load(URLRequest(url: URL(string: CommandLine.arguments[1])!))
    window.orderBack(nil)
    DispatchQueue.global().async {
      while readLine() != nil {}
      exit(0)
    }
    app.run()
  }
}
