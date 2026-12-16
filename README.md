<p align="center">
  <img src="docs/logo.png" width="54" alt="Cueglide's floating voice button">
</p>

<h1 align="center">Cueglide</h1>
<p align="center"><strong>Click once. Say what to do. Watch it happen on your Mac.</strong></p>

Cueglide sits at the edge of your screen. Click the logo or press **Control + Option + Space**, then speak one English command. When the bars turn mint, the microphone is listening. Pause after your request. The logo shows dots while Cueglide works and a check when the action finishes.

<p align="center">
  <img src="docs/listening.png" width="54" alt="Mint bars show microphone activity">
  &nbsp;&nbsp;&nbsp;
  <img src="docs/review.png" width="364" alt="A short confirmation asks whether to click Export">
</p>

## Try it

| Say | What happens |
| --- | --- |
| “Open Calculator” | Opens an exact match from the apps on your Mac. |
| “Switch to Calendar” | Brings the running app forward and checks that it became active. |
| “Scroll down” | Sends a scroll to the center of the active window. |
| “Click Export” | Finds a matching control in the window and asks before pressing it. |
| “Choose New Tab” | Finds a named menu item in the active app and asks before choosing it. |
| “Type see you tomorrow” | Previews the text to insert at the cursor or replace the selection. |
| “Make this shorter” | Rewrites selected text locally and shows the proposed replacement. |

Clear app and scroll commands run immediately. Clicks, menu choices, edits and any action inferred by the local language model need confirmation. Review the target or wording, then say **“confirm”** or click **Confirm**. Say **“cancel”** to dismiss it. The review expires after 20 seconds.

Click the logo or use the shortcut again to stop listening. Actions already sent to macOS can’t be recalled. Drag the logo to move it. Right-click for the optional editor, app search and **Quit**.

## What Cueglide can reach

- **Microphone** is requested when you start listening. The speech model loads in advance with the microphone off. Each command and confirmation gets its own audio stream.
- **Accessibility** is needed for scrolling, controls and text in other apps. Enable Cueglide in **System Settings → Privacy & Security → Accessibility** for those actions. App discovery, switching and the built-in draft work without it.
- **Apple Intelligence** handles less predictable phrasing and rewrites when the on-device model is available. Common commands work without it. This build handles one action per request.
- **App support** depends on the app’s macOS Accessibility interface. Use an exact, unique name for a control. Focus a standard editable text field first for typing, or select a short passage for a rewrite. Protected fields are excluded. Some custom views, web content and menus expose too little information to act on.

Cueglide checks the foreground app and window again before a click or edit. A changed control or selection cancels the request. After editing, it tries to read the replacement back. If the app can’t verify the edit, check the field before retrying. A scroll or button press can be accepted even if the visible page doesn’t change.

<details>
<summary><strong>Dictate and correct a draft</strong></summary>

Right-click the logo or say **“show draft”**. Click **Dictate** or press **⇧⌘D** with the editor active. You can also say **“start dictation”** from the logo.

<img src="docs/voice-panel.png" width="570" alt="A dictated note after replacing Friday with Monday">

- Say “Let’s meet on Friday”, pause, then “Replace Friday with Monday”. Use “undo” or “redo” to step through edits.
- “Actually, let’s meet at noon” replaces the last dictated phrase. A manual edit clears that target.
- “New paragraph” and “new line” add line breaks. “Type stop” writes the word. “Stop” ends dictation.
- **⇧⌘C** copies the whole draft. **⌘↩** opens a new TextEdit document. The draft stays in memory until you quit. Click **−** to return to the logo.

</details>

<details>
<summary><strong>Find an app by typing</strong></summary>

Right-click the logo and choose **Apps**. Type part of the name, use **↑** and **↓** to choose a match, then press **Return**. In this view, **Speak** lets you preview a request, correct it and say **“open it”**.

<img src="docs/apps-panel.png" width="570" alt="Local app search showing Calculator and its macOS icon">

Cueglide searches the system, local and user Applications folders, including nested folders, and adds regular running apps from other locations. Reopen **Apps** to refresh the list. The native helper rechecks the bundle before launching or switching. Spoken names come from the app and its aliases.

</details>

## Build on macOS

This development build targets Apple Silicon and macOS 26 or later. Install full Xcode with the macOS 26 SDK, rustup and Python 3. Rust 1.99.1 is pinned. The first build downloads Rust dependencies and about 297 MB of speech assets. The SDK and speech model are verified against pinned SHA-256 digests.

~~~sh
scripts/build-app
open target/Cueglide.app
~~~

## Local processing

[Rune](https://github.com/anomalyco/rune) draws the floating control. A Swift helper streams audio through [Moonshine Medium Streaming](https://github.com/moonshine-ai/moonshine/releases/tag/v0.1.6). Command audio passes through a high-pass filter for rumble and a soft gate for quiet background noise. Other voices can still be recognized. Only a completed phrase can trigger a task. The language model can propose a supported action, and the native helper resolves the target.

The packaged app uses no API key or screen recording. It keeps no recording or transcript history on disk. Editing in another app uses Accessibility directly. **Copy** writes to the clipboard. **Open in TextEdit** passes plain text through `open -e -f`, which may create a temporary file.

## Check the build

~~~sh
scripts/check
scripts/build-app
CUEGLIDE_TEST_HELPER=target/Cueglide.app/Contents/MacOS/cueglide-helper scripts/test-voice
~~~

The checks cover Rust formatting, tests, Clippy, native command routing, selection checks, app discovery, audio conversion and signing. The voice tests synthesize English speech to files and replay it without a microphone or external app actions. They include a command mixed with hum and hiss, noise alone, a draft correction, a change of app and a [chart edit](docs/studio.md).

For a manual test, open a disposable document. Select a sentence, say “make this shorter” and review the proposal. Change the selection before confirming and verify that the original text stays intact. Repeat without changing the selection and verify the replacement.
