# Cueglide

Find a Mac app by voice or dictate a note while you work. Cueglide floats above your other windows and transcribes English on your Mac.

<img src="docs/voice-panel.png" width="570" alt="Cueglide showing a sample draft after replacing Friday with Monday, with controls to dictate, undo, copy and open in TextEdit.">

## Open or switch apps

Press **Control + Option + Space** while Cueglide is running to bring up **Apps** and start listening. You can also click **Apps** to search with the keyboard and choose **Speak** when you want the microphone.

<img src="docs/apps-panel.png" width="570" alt="Cueglide showing Calculator’s macOS icon and a preview awaiting confirmation.">

1. Say **“Open Calculator.”** Check the name and icon.
2. Change your mind with **“Actually, open Calendar.”** Pause for the new preview.
3. Say **“Open it”** or click **Open**. Cueglide stops listening before handing the request to macOS. **“Cancel”** or **Esc** returns to your draft.

**“Switch to”** only selects a running app. A spoken request needs an exact name or an alternate name supplied by the app. The preview expires after 15 seconds. For partial names or multiple matches, type a few letters, use **↑** and **↓** to choose, then press **Return** in the search field. In the draft editor, “Open Calendar” is ordinary dictation.

### How discovery works

Each time you enter Apps, Cueglide asks macOS for the system, local and user Applications folders. It checks nested folders, skips hidden entries and package contents, and adds regular running apps from other locations. Reopen Apps after installing or quitting an app to refresh the list. An app stored elsewhere may need to be running to appear.

The catalog and icons stay on your Mac. The native helper receives an operation and an index into its own list, rechecks the selected bundle and only then requests the launch or switch. The command never supplies a file, URL, shell script or draft to the target. **Open in TextEdit** is a separate action that explicitly passes your draft.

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

The packaged app needs no API key, screen capture or Accessibility access. It keeps no recording or transcript history on disk. Copy writes to the system clipboard. Opening in TextEdit passes the draft to macOS as plain text through `open -e -f`. macOS may create a temporary file, and TextEdit manages the document from there. Cueglide does not read or modify existing TextEdit documents.

## Check the build

```sh
scripts/check
scripts/build-app
CUEGLIDE_TEST_HELPER=target/Cueglide.app/Contents/MacOS/cueglide-helper scripts/test-voice
```

The checks cover Rust formatting, tests, Clippy, native app discovery, audio conversion and bundle signing. The voice script generates eight files with the macOS Samantha voice. It replays a draft correction, a change of app and a [chart edit](docs/studio.md). The app test reads the actual local catalog and disconnects the launcher before replay. Tests use no microphone, playback or API calls.

For a manual check, launch Cueglide and use the global shortcut from another app. Confirm that “Switch to” brings a running app forward, and that “Cancel” keeps the previous draft intact. The screenshots above were rendered from the packaged app with sample text and a local search.
