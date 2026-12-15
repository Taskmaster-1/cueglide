# Cueglide

Edit a chart by voice or ask to open a Mac app. Correct a request while it’s pending. Cueglide is a native macOS prototype built with Rust, [Rune](https://github.com/anomalyco/rune) and Swift. The sample chart uses fictional data.

![Cueglide with the bar chart preserved and the legend moved to the right](docs/chart.png)

## Try it

Use an Apple Silicon Mac with macOS 26 or later, full Xcode with the macOS 26 SDK or newer, rustup and Python 3. The build pins Rust 1.99.1. The first build downloads Cargo dependencies, the Moonshine SDK and its English speech model. The speech assets total about 297 MB. Downloads are checked against pinned SHA-256 digests and kept under `target/`.

```sh
scripts/build-app
open target/Cueglide.app
```

1. Click **Start voice**, grant microphone access and wait for **Listening**. You can also type or click the two example commands without using a microphone.
2. Say “Make this a bar chart and move the legend below.”
3. While the countdown is visible, say “Actually, put the legend on the right.”
4. The bars should stay in place and the legend should move straight to the right. Say “Stop,” click **Stop** or press **Esc** to end listening and cancel pending work.

**Guided edits** gives you five seconds between a chart change and a legend move. Click that button to switch to **Instant edits**. You can also say “line chart,” “hide the legend,” “move the legend left,” “undo” or “reset.” Undo restores the previous edit. Reset restores the initial chart.

## Open a Mac app

Choose **Mac apps** or say “Open Calculator.” In the preview you can change your mind by saying “Actually, open Calendar.” Check the displayed name, then say “Open it” or click the confirmation button. The preview expires after 12 seconds. Click Cancel, press Esc or say “Stop” to discard it. Say “Show chart” to return to the editor.

![Calculator selected with a time-limited confirmation button](docs/apps.png)

This shortcut only opens Calculator, Calendar, Notes, Reminders, TextEdit or Music. Each name maps to a fixed system application. It cannot pass a URL, file, text or shell command to the target. Voice stops before the launch request. Stop cannot undo a launch that was already handed to macOS.

## How voice works

The app bundles [Moonshine Medium Streaming](https://github.com/moonshine-ai/moonshine/releases/tag/v0.1.6) with its integrated Silero voice detector. The Swift helper processes microphone audio on device. Detected speech interrupts pending work. Partial text appears while you speak and can trigger Stop. Only a completed phrase may change the chart. Each delayed step checks the current instruction and chart state again before applying the change.

The microphone starts only on request. Closing the app or stopping the session releases it. Normal use writes no transcript, recording or screenshot files. The app has no screen capture or Accessibility permission requirement.

Local chart commands need no account. **Try Terra** is an optional, session-only fallback for unrecognized chart phrases. The Mac apps page handles its requests locally. Launch the executable `target/Cueglide.app/Contents/MacOS/Cueglide` from a shell with `OPENAI_API_KEY` already set and confirm in the app. While enabled in Chart studio, unmatched typed commands or completed transcripts and the chart settings go to OpenAI’s Responses API using `gpt-6.1-terra`. API charges can apply. Audio stays local. Stop cancels outstanding edits but cannot retract API requests already sent.

## Check the build

```sh
scripts/check
scripts/build-app
CUEGLIDE_TEST_HELPER=target/Cueglide.app/Contents/MacOS/cueglide-helper scripts/test-voice
```

The first command runs formatting, Rust tests, Clippy and synthetic native checks. The build verifies the local ad hoc signature. The separate voice tests use macOS’s Samantha voice to create six audio fixtures under `target/voice-fixtures`. Two sessions exercise the bundled recognizer. One verifies the chart correction and Stop. The other checks that only the corrected app reaches the launcher. Tests use a simulated launcher and need no microphone, playback or API calls.

The app is a development build. It supports the sample chart and six app shortcuts. A general desktop planner and screen understanding remain future work.
