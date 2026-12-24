import AppKit
import ApplicationServices

// Only reads the requests. Nothing here opens a page, presses a key or changes
// the sound.
@MainActor
enum InstantTests {
  private static func expect(
    _ value: Bool, _ about: @autoclosure () -> String = "", line: UInt = #line
  ) {
    if !value { fatalError("Instant test failed on line \(line). \(about())") }
  }

  private static func describe(_ step: Instant) -> String {
    switch step {
    case .page(let url, _, let browser):
      url.absoluteString + (browser.map { " in \($0)" } ?? "")
    case .folder(let url, _): "folder " + url.lastPathComponent
    case .settings(let pane, _): "settings " + pane
    case .press(let keys, let times):
      keys.joined(separator: " ") + (times > 1 ? " x\(times)" : "")
    case .find(let words): "find " + words
    case .usual(let phrase): "usual " + phrase
    case .hide(let app): "hide " + (app ?? "front")
    case .quit(let app): "quit " + (app ?? "front")
    case .closeTabs: "close tabs"
    case .volume(.to(let level)): "volume \(level)"
    case .volume(.by(let step)): "volume by \(step)"
    case .volume(.mute(let on)): on ? "mute" : "unmute"
    case .brightness(let step): "brightness \(step)"
    case .media(let media): "\(media)"
    case .window(let spot): "window \(spot)"
    }
  }

  private static let apps = [
    "notes", "slack", "safari", "music", "google chrome", "chrome", "mail",
  ]

  // The steps, then whatever is left after an arrow.
  private static func read(
    _ text: String, bundle: String = "com.example.sample", window: String = "", role: String = "",
    region: String = "US", hasTabs: Bool = true
  ) -> String {
    let setting = Instant.Setting(
      focus: { ScreenFocus(bundle: bundle, window: window, role: role) },
      installed: { apps.contains($0.lowercased()) }, hasTabs: { hasTabs }, region: region)
    guard let plan = Instant.plan(text, in: setting) else { return "" }
    return (plan.steps.map(describe) + (plan.rest.isEmpty ? [] : ["→ " + plan.rest]))
      .joined(separator: " | ")
  }

  static func run() async throws {
    sites()
    searches()
    chains()
    keys()
    tabs()
    names()
    sound()
    places()
    leftAlone()
    try await windows()
  }

  private static func sites() {
    let youtube = "https://www.youtube.com"
    for text in [
      "Open YouTube.", "open you tube", "Go to YouTube",
      "Hey, can you open YouTube for me, please?",
      "go to the YouTube website", "open YouTube in a new tab", "pull up YouTube",
    ] { expect(read(text) == youtube, "\(text): \(read(text))") }
    expect(read("open Gmail") == "https://mail.google.com")
    expect(read("open hacker news") == "https://news.ycombinator.com")
    expect(read("open Google Maps") == "https://www.google.com/maps")
    // An app wins over the site of the same name, unless the site is meant.
    expect(read("open Slack") == "")
    expect(read("go to Slack") == "https://app.slack.com/client")
    expect(read("open Slack in Chrome") == "https://app.slack.com/client in Chrome")
    expect(read("open Discord") == "https://discord.com/app")
    // The store for the user's country.
    expect(read("open Amazon", region: "IN") == "https://www.amazon.in")
    expect(read("open Amazon") == "https://www.amazon.com")

    expect(read("open github.com") == "https://github.com")
    expect(
      read("Go to GitHub dot com slash openai slash codex.") == "https://github.com/openai/codex")
    expect(read("go to news.ycombinator.com") == "https://news.ycombinator.com")
    expect(read("open localhost 3000") == "http://localhost:3000")
    // Files are not addresses, and neither is anything with a password in it.
    for text in ["open readme.md", "open main.py", "open report.pdf", "go to user:pass@site.com"] {
      expect(read(text) == "", text)
    }
    expect(read("create a new Google Doc") == "https://docs.google.com/document/create")
    expect(read("open a new Google sheet") == "https://docs.google.com/spreadsheets/create")
  }

  private static func searches() {
    let lofi = "https://www.youtube.com/results?search_query=lofi%20beats"
    for text in [
      "search YouTube for lofi beats", "Search for lofi beats on YouTube.",
      "open YouTube and search for lofi beats", "go to YouTube, then search for lofi beats",
      "Open YouTube, and search lofi beats.", "on YouTube, search for lofi beats",
      "look up lofi beats on YouTube",
    ] { expect(read(text) == lofi, "\(text): \(read(text))") }
    let google = "https://www.google.com/search?q=flights%20to%20Goa"
    for text in [
      "google flights to Goa", "search the web for flights to Goa",
      "search for flights to Goa online", "open a new tab and search for flights to Goa",
      "Search Google for flights to Goa.", "look up flights to Goa on the internet",
    ] { expect(read(text) == google, "\(text): \(read(text))") }
    expect(read("open Safari and search for flights to Goa") == google + " in Safari")
    expect(read("search for flights to Goa in Chrome") == google + " in Chrome")
    // “And” belongs to the words, and marks and signs survive the trip.
    expect(
      read("search Amazon for salt and pepper shakers", region: "IN")
        == "https://www.amazon.in/s?k=salt%20and%20pepper%20shakers")
    expect(
      read("search GitHub for C++ & Rust = fun #1")
        == "https://github.com/search?q=C%2B%2B%20%26%20Rust%20%3D%20fun%20%231")
    // A name in someone's mail can be looked up. A description takes reading.
    expect(read("search Gmail for invoice") == "https://mail.google.com/mail/u/0/#search/invoice")
    expect(
      read("search Gmail for emails from Sam")
        == "https://mail.google.com/mail/u/0/#search/from%3A%28Sam%29"
    )
    expect(read("search Gmail for the last invoice from Sam") == "")
    expect(
      read("directions to Pune by train")
        == "https://www.google.com/maps/dir/?api=1&destination=Pune&travelmode=transit")
    expect(
      read("get walking directions from the hotel to Marine Drive")
        == "https://www.google.com/maps/dir/?api=1&origin=the%20hotel&destination=Marine%20Drive"
        + "&travelmode=walking")
  }

  private static func chains() {
    let lofi = "https://www.youtube.com/results?search_query=lofi%20beats"
    // The model gets a head start, and the whole request.
    expect(
      read("search YouTube for lofi beats and play the first one") == lofi
        + " | → play the first one")
    expect(
      read("open YouTube, search for lofi beats, then open the second video")
        == lofi + " | → open the second video")
    expect(
      read("play lofi beats on YouTube") == lofi + " | → play lofi beats on YouTube")
    expect(
      read("Open Notes and write a poem about rain")
        == "usual Open Notes | → write a poem about rain")
    expect(
      read("find the cheapest USB cable on Amazon and add it to my cart")
        == "https://www.amazon.com/s?k=the%20cheapest%20USB%20cable"
        + " | → find the cheapest USB cable on Amazon and add it to my cart")
    expect(
      read("open Gmail and tell me what’s new")
        == "https://mail.google.com | → tell me what’s new")
    expect(
      read("open YouTube, Gmail and Slack")
        == "https://www.youtube.com | https://mail.google.com | usual open Slack")
    expect(read("open Notes and Mail") == "usual open Notes | usual open Mail")
    expect(read("select all and copy") == "CMD A | CMD C")
    expect(
      read("click Save and close this window") == "usual click Save | window closed")
    expect(
      read("turn on Bluetooth")
        == "settings com.apple.BluetoothSettings | → turn on Bluetooth")
    // Without a model, the list of results is as far as it goes.
    for (text, started) in [
      ("Play lofi beats on YouTube.", "Play lofi beats on YouTube"),
      ("Open Notes and play lofi beats on YouTube", "play lofi beats on YouTube"),
      ("Play lofi beats on YouTube and close this tab", "Play lofi beats on YouTube"),
      ("Open Gmail and tell me what’s new", ""),
    ] {
      let setting = Instant.Setting(installed: { apps.contains($0.lowercased()) }, region: "US")
      let plan = Instant.plan(text, in: setting)
      expect(plan?.started == started, "\(text): \(plan?.started ?? "no plan")")
      expect((plan?.rest == started) == (!started.isEmpty && !text.contains("close")), text)
    }
    // These always ran on this Mac, and still go the same way.
    for text in ["open Notes then scroll down", "scroll down", "click Save", "open Notes"] {
      expect(read(text) == "", text)
    }
  }

  private static func keys() {
    let brave = "com.brave.Browser"
    expect(read("new tab", bundle: brave) == "CMD T" && read("new tab") == "")
    expect(read("close this tab", bundle: "com.apple.Safari") == "CMD W")
    expect(read("Go back.", bundle: brave) == "CMD [" && read("go back") == "")
    expect(read("go back", bundle: "com.apple.finder") == "CMD [")
    expect(read("switch to tab three", bundle: brave) == "CMD 3")
    expect(read("reopen the closed tab", bundle: brave) == "CMD SHIFT T")
    expect(read("open a new private window", bundle: "org.mozilla.firefox") == "CMD SHIFT P")
    expect(read("new tab", bundle: "com.apple.Terminal") == "CMD T")
    expect(read("refresh the page", bundle: "com.apple.Terminal") == "")
    expect(read("copy that") == "CMD C" && read("Undo it, please.") == "CMD Z")
    expect(read("zoom in") == "CMD +" && read("save") == "CMD S")
    // On a page, “save” means a button.
    expect(read("save", bundle: brave) == "")
    expect(read("press enter") == "ENTER" && read("hit the escape key") == "ESC")
    expect(read("press down three times") == "DOWN x3" && read("press tab twice") == "TAB x2")
    expect(read("Press Command Shift T.") == "CMD SHIFT T")
    expect(read("press ⌘K") == "CMD K" && read("press command plus") == "CMD +")
    expect(read("press option F4") == "ALT F4" && read("press command 1") == "CMD 1")
    // A button, a bare letter, and a silly number of presses are not keys.
    for text in ["press Save", "press Q", "press tab 500 times", "press command save"] {
      expect(read(text) == "", text)
    }
    expect(read("scroll to the top", bundle: brave) == "HOME")
    expect(read("go to the bottom", role: "AXTextArea") == "CMD DOWN")
    expect(read("find refund policy on this page") == "find refund policy")
  }

  private static func tabs() {
    for text in [
      "Close the tabs you opened.", "close all the tabs that you have opened",
      "can you close all of those tabs you’ve just opened please", "close the new tabs you made",
      "Close all the browser tabs which you opened for me",
    ] {
      expect(read(text) == "close tabs", "\(text): \(read(text))")
      // The model can look for them.
      expect(read(text, hasTabs: false) == "", text)
    }
    for text in ["close the tabs", "close all tabs", "close the tab you opened"] {
      expect(read(text) == "", "\(text): \(read(text))")
    }
    expect(
      read("close the tabs you opened and open Gmail") == "close tabs | https://mail.google.com")
  }

  private static func names() {
    for (name, said) in [
      ("Microsoft Word", "word"), ("Google Chrome", "chrome"), ("zoom.us", "zoom"),
      ("Visual Studio Code", "vscode"), ("Adobe Photoshop 2026", "photoshop"),
      ("Brave Browser", "brave"), ("System Settings", "settings"),
    ] { expect(Applications.shortNames(name).contains(said), name) }
    // A maker or a year alone is not a name.
    expect(!Applications.shortNames("Google Chrome").contains("google"))
    expect(Applications.shortNames("1984") == ["1984"])
  }

  private static func sound() {
    for (text, step) in [
      ("volume up", "volume by 12"), ("turn it down a bit", "volume by -6"),
      ("turn the volume way up", "volume by 30"), ("make it louder", "volume by 12"),
      ("quieter", "volume by -12"), ("Set the volume to 30%.", "volume 30"),
      ("volume twenty five percent", "volume 25"), ("full volume", "volume 100"),
      ("lower the volume by 20 percent", "volume by -20"), ("mute", "mute"),
      ("turn the volume up to 60", "volume 60"), ("unmute", "unmute"),
      ("turn off the sound", "mute"), ("make the screen brighter", "brightness 3"),
      ("turn the brightness down a lot", "brightness -6"), ("dimmer", "brightness -3"),
      ("pause the video", "pause"), ("pause", "pause"), ("play music", "play"),
      ("skip this song", "next"), ("next track", "next"), ("previous song", "previous"),
    ] { expect(read(text) == step, "\(text): \(read(text))") }
    // In a call, that is the microphone. The Mac itself is never switched off.
    expect(read("mute", bundle: "us.zoom.xos") == "")
    expect(read("mute", bundle: "com.brave.Browser", window: "Meet - Standup") == "")
    for text in ["mute me", "set the volume to 300", "turn off the computer", "resume", "continue"]
    {
      expect(read(text) == "", "\(text): \(read(text))")
    }
  }

  private static func places() {
    expect(read("open my downloads folder") == "folder Downloads")
    expect(read("open downloads") == "folder Downloads")
    // Music is an app here, and “show my desktop” means something else.
    expect(read("open music") == "", read("open music"))
    expect(read("open the music folder") == "folder Music", read("open the music folder"))
    expect(read("show me the desktop") == "")
    let wifi = "settings com.apple.wifi-settings-extension"
    expect(read("open Wi-Fi settings") == wifi && read("open settings for wifi") == wifi)
    expect(read("go to display settings") == "settings com.apple.Displays-Settings.extension")
    expect(
      read("open the notifications settings")
        == "settings com.apple.Notifications-Settings.extension")
    expect(read("open system settings") == "settings " && read("open billing settings") == "")
    expect(read("maximize this window") == "window whole")
    expect(read("move this window to the left half") == "window left")
    expect(read("put the window on the right") == "window right")
    expect(read("exit full screen") == "window fullScreen(false)")
    expect(read("make this full screen") == "window fullScreen(true)")
    expect(read("minimize") == "window minimized" && read("close window") == "window closed")
    expect(read("quit Slack") == "quit Slack" && read("quit this app") == "quit front")
    expect(read("hide Notes") == "hide Notes" && read("close the menu") == "")
  }

  // Everything that needs eyes, a choice or a second look at what was meant.
  private static func leftAlone() {
    for text in [
      "search for summer holidays", "search for hotels in Paris", "what is this error",
      "reply to Sam that I’m late", "help me tidy this up", "type open YouTube",
      "type hello and press enter", "make this shorter", "stop", "don’t open YouTube",
      "open my last email from Sam", "open the second video", "close it", "delete that",
      "find the email about flights in Gmail", "take me to the airport", "do the same here",
      "click it", "where is Search", "go to the next page", "how do I open YouTube",
      "create a new card with Meeting agenda", "open the file from Sam on my desktop",
      "search for the invoice on my computer", "shut down", "restart the Mac", "empty the trash",
      "navigate to the billing page", "send it", "submit", "yes", "confirm", "",
    ] { expect(read(text) == "", "\(text): \(read(text))") }
    expect(read(String(repeating: "open YouTube and ", count: 90)) == "")
  }

  private static func windows() async throws {
    let screen = CGRect(x: 100, y: 25, width: 1501, height: 900)
    let window = CGRect(x: 300, y: 200, width: 700, height: 500)
    let left = Instant.frame(.left, of: window, on: screen)
    let right = Instant.frame(.right, of: window, on: screen)
    expect(left.union(right) == screen && left.maxX == right.minX && left.minY == 25)
    let top = Instant.frame(.top, of: window, on: screen)
    let bottom = Instant.frame(.bottom, of: window, on: screen)
    expect(top.union(bottom) == screen && top.maxY == bottom.minY)
    expect(Instant.frame(.whole, of: window, on: screen) == screen)
    let center = Instant.frame(.center, of: window, on: screen)
    expect(center.size == window.size && abs(center.midX - screen.midX) <= 1)
    let huge = CGRect(x: 0, y: 0, width: 5000, height: 5000)
    expect(Instant.frame(.center, of: huge, on: screen) == screen)
    // Reading the level is harmless. It is missing on displays without one.
    expect(Speaker.level.map { (0...1).contains($0) } ?? true)
  }
}
