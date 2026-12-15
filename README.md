# Cueglide

Dictate a note, fix a phrase by voice, then open the draft in TextEdit. Cueglide floats above your other Mac windows and transcribes English on your device.

<img src="docs/voice-panel.png" width="570" alt="Cueglide showing a sample draft after replacing Friday with Monday, with controls to dictate, undo, copy and open in TextEdit.">

## Try one correction

Click **Dictate** or press **⇧⌘D** with the panel active. Allow microphone access the first time. Wait for **Listening** and pause between phrases.

| Say | Watch for |
| --- | --- |
| “Let’s meet on Friday.” | A live caption settles into the draft. |
| “Replace Friday with Monday.” | Only the day changes. |
| “Undo that.” | Friday comes back. |
| “Stop.” | The microphone switches off. |

Press **⌘↩** to open the text in a separate TextEdit document, or **⇧⌘C** to copy the whole draft. You can also type or paste text into the panel. The draft lives in memory until you quit. Save anything you want to keep in TextEdit.

## Editing by voice

- **“Actually, let’s meet at noon.”** replaces the last dictated phrase. A manual edit clears that target.
- **“Replace … with …”** changes a single whole word or phrase. If two passages match, include more surrounding words.
- **“New paragraph”** and **“new line”** add line breaks. **“Undo”** and **“redo”** share the editor’s history.
- **“Type stop”** writes the word instead of ending the session.
- **“Open in TextEdit”** turns off the microphone for review. Click **Open in TextEdit** or press **⌘↩** to confirm.

The **Stop** button finishes the current phrase. **Esc** immediately discards unfinished speech and keeps the completed draft. Hiding or closing the panel stops listening.

## Build on macOS

This is a development build for Apple Silicon and macOS 26 or later. Install full Xcode with the macOS 26 SDK, rustup and Python 3. Rust 1.99.1 is pinned. The first build fetches Rust dependencies and about 297 MB of speech assets. The build checks the SDK and model against pinned SHA-256 digests.

```sh
scripts/build-app
open target/Cueglide.app
```

## What runs locally

[Rune](https://github.com/anomalyco/rune) draws the panel. A Swift helper reads microphone audio only on request and streams it through [Moonshine Medium Streaming](https://github.com/moonshine-ai/moonshine/releases/tag/v0.1.6). Rust applies a small set of editing commands to completed phrases. The meter follows audio levels. Partial captions never edit the draft.

The packaged app needs no API key, screen capture or Accessibility access. It keeps no recording or transcript history on disk. Copy writes to the system clipboard. Opening in TextEdit passes the draft to macOS as plain text through `open -f`. macOS may create a temporary file, and TextEdit manages the document from there. Cueglide does not read or modify existing TextEdit documents.

## Check the build

```sh
scripts/check
scripts/build-app
CUEGLIDE_TEST_HELPER=target/Cueglide.app/Contents/MacOS/cueglide-helper scripts/test-voice
```

The checks cover Rust formatting, tests, Clippy, native audio conversion and bundle signing. The voice script synthesizes eight local audio files with the macOS Samantha voice and replays three sessions through the model. It checks the Friday correction, spoken stop and undo, plus the two [Studio experiments](docs/studio.md). These tests use no microphone, playback or API calls. Test the microphone and TextEdit handoff manually with the steps above.

The image shows sample text rendered by the packaged app. Reproduce it with `target/Cueglide.app/Contents/MacOS/Cueglide --scene draft --scale 2 --snap target/voice-panel.png`.
