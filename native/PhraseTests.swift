import Foundation

// How the lines of a sentence come together again. Runs without any sound.
enum PhraseTests {
  // Lines as the recognizer sends them, with the pause before each.
  private static func say(
    _ lines: [(pause: Double, text: String)], isBusy: Bool = false, then rest: Double = 5
  ) -> [String] {
    var phrase = Phrase()
    var heard: [String] = []
    var now = 0.0
    var id: UInt64 = 0
    func note(_ events: [Phrase.Event]) {
      for event in events {
        switch event {
        case .onset: heard.append("(")
        case .partial(let text): heard.append("~" + text)
        case .final(let text): heard.append(text + String(format: " @%.1f)", now))
        }
      }
    }
    func pass(_ seconds: Double) {
      let end = now + seconds
      while now < end - 0.001 {
        now += 0.1
        note(phrase.wait(until: now))
      }
    }
    for line in lines {
      pass(line.pause)
      id += 1
      note(phrase.add(SpokenLine(id: id, text: "", start: now, isComplete: false)))
      now += 0.5
      note(phrase.add(SpokenLine(id: id, text: line.text, start: now, isComplete: true)))
      note(phrase.understand(phrase.draft, at: now, isBusy: isBusy))
    }
    pass(rest)
    return heard
  }

  static func run() async throws {
    // A finished request starts at once. Nothing is lost if there is more.
    precondition(say([(0, "Open Calculator.")]) == ["(", "Open Calculator. @0.5)"])
    precondition(
      say([(0, "Open Brave."), (0.6, "And go to YouTube.")])
        == ["(", "Open Brave. @0.5)", "(", "And go to YouTube. @1.6)"])
    // One that can’t be finished waits for the rest, but not forever.
    precondition(
      say([(0, "Find me"), (0.9, "a research paper")])
        == ["(", "Find me a research paper @1.9)"])
    precondition(say([(0, "Go to any website that.")]) == ["(", "Go to any website that. @1.7)"])
    // New words make a running task think again, so it gets all of them at once.
    precondition(
      say(
        [(0, "Like his college,"), (0.6, "you can find it"), (0.8, "there.")], isBusy: true)
        == ["(", "Like his college, you can find it there. @3.8)"])
    precondition(say([(0, "Stop.")], isBusy: true) == ["(", "Stop. @0.5)"])
    // A cough is over at once. After words, it doesn’t change or end them.
    precondition(say([(0, "")]) == ["(", " @0.5)"])
    precondition(
      say([(0, "Draw it by hand"), (0.4, ""), (0.4, "in front of me")], isBusy: true)
        == ["(", "Draw it by hand in front of me @3.2)"])
    precondition(
      say([(0, "Close these")] + Array(repeating: (0.5, ""), count: 9), isBusy: true).first {
        $0.hasPrefix("Close")
      } == "Close these @3.0)")

    // Partial words show the whole sentence so far, and only when they change.
    var phrase = Phrase()
    func line(_ id: UInt64, _ text: String, _ isComplete: Bool = false) -> [Phrase.Event] {
      phrase.add(SpokenLine(id: id, text: text, start: 0, isComplete: isComplete))
    }
    precondition(line(1, "Find") == [.onset, .partial("Find")])
    precondition(line(1, "Find") == [])
    precondition(line(1, "Find me", true) == [] && phrase.isPausing)
    precondition(phrase.understand("Find me", at: 0, isBusy: false) == [])
    precondition(line(2, "a cat") == [.partial("Find me a cat")])
    // The next line can begin before the last one was looked at.
    precondition(line(2, "a cat", true) == [] && line(3, "") == [])
    precondition(phrase.understand("Find me a cat", at: 9, isBusy: false) == [])
    precondition(phrase.wait(until: 99) == [])
    precondition(phrase.finish() == [.final("Find me a cat")] && phrase.finish() == [])

    // Two recognizers, and what counts. The second one can have several guesses.
    for (first, second, words) in [
      ("Open brief", ["Open Brave", "Open brief"], "Open Brave"),
      ("Open Brave.", ["Open brief."], "Open Brave."),
      ("Undo.", ["And do.", "Undo"], "Undo."), ("Undo.", ["Condo."], "Undo."),
      ("Save.", ["Safe."], "Save."), ("On do", ["Undo.", "On do."], "Undo."),
      ("I like tea", ["I like tee.", "I like tea."], "I like tea."),
      ("I like T", ["I like tee.", "I like tea."], "I like tee."),
      ("play lo-fi beats now", ["Play Lo 5 beads.", "Play lo-fi beads."], "Play lo-fi beads."),
      ("Open sack", ["Open sec.", "Open Notes."], "Open Notes."),
      ("Open sec", ["Open sec.", "Open Notes."], "Open sec."),
      ("Great", ["Great.", "Quit."], "Great."), ("Grate", ["Great.", "Quit."], "Great."),
      ("Stop", nil, "Stop"), ("Stop.", [""], "Stop."), ("Stop", ["Shop"], "Stop"),
      ("No", [""], "No"), ("Wait.", ["Wade."], "Wait."), ("Yes", [""], ""),
      ("Shop", ["Stop.", "Shop."], "Stop."), ("Conform", ["Confirm.", "Conform."], "Confirm."),
      ("Never mine", ["Never mind.", "Never mine."], "Never mind."),
      ("Yes", ["Guess"], "Guess"), ("Yes", ["Guess", "Yes."], "Yes."), ("Thank you.", [""], ""),
    ] as [(String, [String]?, String)] {
      let chosen = Phrase.choose(first, second, apps: ["brave", "notes"])
      precondition(chosen == words, "\(first): \(chosen)")
    }
    precondition(
      SecondEar.guesses([["Open", "Open"], [" sec.", " sec.", " Slack."], [" Now"]])
        == ["Open sec. Now", "Open Slack. Now"])
    precondition(SecondEar.guesses([]) == [""])

    for text in [
      "Open", "Find me", "Search for", "Inference",
      "Take a screenshot of this image and just click on",
      "Put the photo", "Go to any website that", "So,", "And then", "Look in", "Move it to the",
    ] { precondition(Phrase.isUnfinished(text), text) }
    for text in [
      "Open Calculator.", "Close that.", "Turn it on", "Zoom in", "Log in", "Yes.", "Confirm",
      "Scroll down", "Put the photo beside it", "Draw a cat", "Do it like that.", "Undo", "Go back",
      "What’s going on", "Close this one also",
    ] { precondition(!Phrase.isUnfinished(text), text) }

    let installed = ["en_AU", "en_GB", "en_IN", "en_US", "de_DE"].map { Locale(identifier: $0) }
    func choice(_ languages: [String], _ region: String) -> String? {
      SecondEar.choose(from: installed, languages: languages, region: .init(region))?.identifier
    }
    precondition(choice(["en-IN"], "IN") == "en_IN" && choice(["hi-IN", "en-GB"], "IN") == "en_GB")
    precondition(choice(["hi-IN"], "IN") == "en_IN" && choice(["fr-FR"], "FR") == "en_US")
    precondition(SecondEar.choose(from: [Locale(identifier: "de_DE")]) == nil)
  }
}
