<p align="center">
  <img src="docs/logo.png" width="54" alt="Cueglide's floating voice button">
</p>

<h1 align="center">Cueglide</h1>
<p align="center"><strong>Click once. Say what to do. Watch it happen on your Mac.</strong></p>

Cueglide sits at the edge of your screen. Click the logo or press **Control + Option + Space**, then say what you want in one English phrase. When the bars turn mint, the microphone is listening. Pause after your request. The logo shows dots while Cueglide works and a check when the action finishes.

<p align="center">
  <img src="docs/listening.png" width="54" alt="Mint bars show microphone activity">
  &nbsp;&nbsp;&nbsp;
  <img src="docs/review.png" width="364" alt="A short confirmation asks whether to click Export">
</p>

[Use your whole screen](docs/screen.md) · [Natural commands](docs/understanding.md) · [Point to controls](docs/vision.md) · [Fill browser fields](docs/web.md) · [Planning during speech](docs/streaming.md)

## Let it see and work

Right-click the logo and choose **⚙ → Screen control**. Choose **ChatGPT via Codex** to use your existing ChatGPT sign-in, or **Claude Code via MCP** to connect an interactive Claude Code session. You can also use your own OpenAI API key. New installations without a configured key start in **Local only**.

> “Find the cheapest direct flight to Goa on Friday.”<br>
> “Actually, make it Saturday.”

Cueglide asks before sharing your words and display images with a provider. Subscription mode also asks before each proposed click, shortcut or text entry. [Turn it on, and see what it sends and what it asks first](docs/screen.md).

The rest of this page describes Cueglide in Local only mode, where everything stays on your Mac.

## Give Cueglide a goal

Try **“Open Notes and create a new note with Meeting agenda”**. Cueglide looks for a matching control or menu item, previews the action, waits for a new empty editor and verifies the text it writes. The words after “with” are the content. Cueglide doesn't look up an agenda on your calendar.

| Say | What to expect |
| --- | --- |
| “Search for summer holidays” | Finds or opens Search, then fills an empty field. You submit the search. |
| “Help me make a new card and put Meeting agenda in the Body field” | Asks the local model to choose a control, checks what changed, then looks for the newly visible field. The app needs to expose those controls. |
| “Make it shorter” | Revises your selection or the last verified edit if the cursor is still at its end and the text is unchanged. |
| “Do the same here” | Applies the most recent rewrite instruction to a new selection. |
| “Actually, type Friday afternoon” | During review, cancels the pending request and starts a fresh one. |

By default, click the logo for each follow-up. Edit context lasts up to **60 seconds** and clears on cancellation, failure or an unrelated command.

### Stay hands-free

Click once, say **“keep listening”** and pause. When the mint ring appears, say your first request. Cueglide returns to listening after each successful task. Say **“actually, …”** to replace a request in progress or **“stop”** to end the session. You can also click the logo or use the shortcut to stop immediately. Speech recognition takes time and actions already sent to an app stay in place.

The microphone stays available while Cueglide works in this mode. Each review starts a fresh audio stream, so wait for the review before saying “confirm”. A session closes after **12 seconds** waiting for a new request, a failed task or **two minutes** total. Repeating “keep listening” does not extend that two-minute limit.

### Find something on screen

- **“Point to New Card”** briefly outlines a matching accessible control. The outline lets clicks pass through and leaves the pointer in place.
- **“Look on screen for Project Atlas”** is a separate, optional visual lookup. It needs macOS Screen Recording access and asks before reading one image of the active window. Apple Vision checks for a unique, exact English text line on this Mac. Recognized text stays out of the planner and lookup never clicks the match. The feature stops if the window changes or it cannot isolate a single window.

## Name the steps yourself

Try **“Focus Search then type summer holidays”** in an app with a field named Search. Cueglide finds the field, checks it has focus, and shows the proposed text. Say **“confirm”** to insert it. The text stays in the field for you to review or submit.

Say up to twelve steps in one phrase, using **“then”** between steps. For example, **“Switch to Calendar then scroll down”** brings a running app forward and scrolls its active window. Use a name that matches what your Mac shows. Typing and rewriting finish the sequence. Everything after **“type”** is literal text, including words like **“then click”**.

| Say | What happens |
| --- | --- |
| “Open Calculator” | Opens an exact match from the apps on your Mac. |
| “Switch to Calendar” | Brings the running app forward and checks that it became active. |
| “Scroll down” | Scrolls the active window and looks for movement in the requested direction. |
| “Focus Search” | Moves to a uniquely named editable field and verifies focus. |
| “Check Spelling” | Asks before turning on a checkbox. If it’s already checked, leaves it alone. |
| “Uncheck Spelling” | Turns it off after confirmation and reads the state back. |
| “Click Export” | Finds a matching control in the window and asks before pressing it. |
| “Choose New Tab” | Finds a named menu item in the active app and asks before choosing it. |
| “Type see you tomorrow” | Previews the text to insert at the cursor or replace the selection. |
| “Make this shorter” | Rewrites selected text locally and shows the proposed replacement. |

Explicit app, field focus and scroll commands run immediately. Clicks, checkbox changes, menu choices, edits and actions inferred by the local language model need confirmation. Review covers only the action and text shown. A matching creation command can include the full text in the same review. Cueglide only uses that combined approval for a single newly focused, empty native editor. Other destinations require separate review or stop the task. Review the target or wording, then say **“confirm”** or click **Confirm**. Say **“cancel”** to dismiss it. The review expires after 20 seconds.

Click the logo or use the shortcut again to stop a task. Actions already sent to macOS can’t be recalled. Drag the logo to move it. Right-click for the optional editor, app search and **Quit**.

After **“Point to Spelling”**, say **“Turn it on”**. You can also say **“Click that”** or **“Focus it”** for a compatible control. This works only on the next turn within 60 seconds, in the same window, with the same accessible control and position. Every change needs confirmation. A visual text lookup cannot authorize a follow-up action.

## Save a routine for one app

Say **“Save workflow setup as check Spelling then focus Search”**. Review the exact steps and app before saving. Say **“Run workflow setup”** in that same app to review and replay it, or **“Forget workflow setup”** to remove it. Each click, menu choice or checkbox change still needs fresh confirmation. Focus and scrolling can run under the overview approval.

Each app can have up to 32 named routines of up to eleven direct steps. Use named controls, menu items and scrolling. Text insertion, rewrites, app switching, visual lookup and model-generated actions are excluded. Only explicitly saved names and step descriptions are stored, in plain text under `~/Library/Application Support/Cueglide/Workflows`. Avoid sensitive names. For browsers, the scope is the whole browser application, including different sites. Check the active tab before confirming.

## What Cueglide can reach

- **Microphone** is requested when you start listening. The speech model loads in advance with the microphone off. Single-command mode closes the microphone while working. Hands-free mode also listens for interruptions.
- **Accessibility** is needed for scrolling, controls and text in other apps. Enable Cueglide in **System Settings → Privacy & Security → Accessibility** for those actions. App discovery, switching and the built-in draft work without it.
- **Apple Intelligence** handles less predictable phrasing and rewrites when the on-device model is available. Common commands work without it.
- **App support** depends on the app’s macOS Accessibility interface. Use an exact, unique name for a control. Focus a standard editable text field first for typing, or select a short passage for a rewrite. Protected fields are excluded. Some custom views, web content and menus expose too little information to act on.

### How a task proceeds

Ordinary actions use macOS Accessibility and require no screen capture. Direct commands and exact creation or search matches skip model generation. App switching uses the live process list. The helper caches installed app paths for 15 seconds and rechecks the bundle before activation.

For open-ended tasks, start with **“Help me…”**. The on-device planner considers up to 32 controls at a time, using their labels, roles and states. It can request a menu inspection, wait briefly, or propose a single action. Cueglide validates the control against the current window. Text for a planned insertion must occur in your request. The planner receives no document body or text field values. Each new decision uses a fresh observation. A task has a twelve-step budget including any initial app switch. On crowded screens, matching labels and the focused field get priority. If a decision stalls while the interface loads, Cueglide can inspect again and reconsider when the available controls change. The planner permits up to four verified scrolls in one direction and stops if it tries to reverse direction. The model can misunderstand a goal or finish early, so check the proposed action and result.

Each step checks its result before continuing. After a click, Cueglide looks for a changed button state, window, window title or newly focused field. Those are signs that the app responded. They cannot prove a downstream operation finished. An edit gets read back. A scroll needs an observable vertical scrollbar. On a slow interface, Cueglide checks again briefly and never repeats the action automatically.

If a goal’s control disappears before a click, Cueglide can look again and request fresh approval for its replacement. It stops on ambiguous targets, unexpected app changes or unverified effects. Earlier changes stay in place.

For an empty, editable browser field, say **“Fill field with Friday at four”** for one reviewed write with full readback. This uses macOS Accessibility and sends no individual keystrokes. Some pages require keyboard events or update the field while you work. [Learn when to use direct fill](docs/web.md).

**“Type…”** uses individual printable characters directed to the active app. Cueglide checks the field, caret and readback as it goes. Web edits are single-line. If a page clears the field after each word, rejects a character or moves focus, typing stops. Inspect any partial text before retrying.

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

In Local only mode, speech and screen processing stay on this Mac and only an explicit visual lookup can capture the current window. [Screen control](docs/screen.md) sends your words and pictures of the display to your selected provider while a task runs. Cueglide saves no screen images, audio recordings or automatic transcript history. Workflows you explicitly save persist on this Mac. Native text edits use Accessibility directly. A successful turn can keep a helper idle for up to one minute with the microphone off. Follow-ups use a field and window reference, a range, a character count, a digest of the verified text and the last rewrite instruction. A fresh editing session can warm up while you speak. **Copy** writes to the clipboard. **Open in TextEdit** passes plain text through `open -e -f`, which may create a temporary file.

## Check the build

~~~sh
scripts/check
scripts/build-app
CUEGLIDE_TEST_HELPER=target/Cueglide.app/Contents/MacOS/cueglide-helper scripts/test-voice
~~~

The checks cover Rust formatting, tests, Clippy, native command routing, selection checks, app discovery, audio conversion and signing. The native task tests use a simulated app to check delayed controls, changed selections, ambiguous labels, checkbox state and unverified clicks. The voice tests synthesize English speech to files and replay it without a microphone or external app actions. Screen control is tested with a pretend desktop, a scripted model and a local server, without contacting OpenAI. The voice tests include a hands-free session with a spoken interruption, a two-step request and confirmation, a command mixed with hum and hiss, noise alone, a draft correction, a change of app and a [chart edit](docs/studio.md).

### Live checks on a development Mac

Build the app first and allow Accessibility. These opt-in tests bring temporary test windows to the front. Leave them focused until they close. They use generated input and programmatic approvals, so timings exclude listening and human review.

~~~sh
scripts/test-desktop
scripts/test-desktop --model
scripts/test-desktop --phrasing
scripts/test-desktop --preview
scripts/test-desktop --vision
scripts/test-desktop --typing
scripts/test-desktop --screen
~~~

The first run switches between two temporary apps, scrolls, changes a checkbox and fills Search. It feeds synthesized speech through the packaged recognizer and replaces a button during review. It checks for fresh approval, one created card and the exact dictated text. The model run requires Apple Intelligence and checks the live planner and both rewrite follow-ups. Results can vary with model and OS versions. The phrasing run verifies common paraphrases, guidance and a follow-up. The preview run times the first model proposal with and without a stable partial transcript. The vision run checks exact recognition and coordinate mapping on a generated image, then tries the temporary test window only if Screen Recording access is already available. The typing run measures verified native field edits at 15 and 60 seconds. The optional screen run exercises the API-key mode and [sends pictures of your display](docs/screen.md) to OpenAI. The separate subscription probes use generated cards only.

The browser test uses Node.js and Playwright Core only to host and inspect a local page in an isolated offline Chromium window. The built Cueglide helper sends the characters. The timed run measures accepted characters in the first 15 seconds and verifies the full passage.

~~~sh
npm install --prefix target/browser --no-save playwright-core@1.63.0
node target/browser/node_modules/playwright-core/cli.js install chromium
scripts/test-browser --timed
~~~

For a manual test, open a disposable document. Select a sentence, say “make this shorter” and review the proposal. Change the selection before confirming and verify that the original text stays intact. Repeat without changing the selection and verify the replacement.
