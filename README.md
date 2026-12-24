<p align="center">
  <img src="docs/logo.png" width="54" alt="Cueglide's floating voice button">
</p>

<h1 align="center">Cueglide</h1>
<p align="center"><strong>Click once. Say what to do. Watch it happen on your Mac.</strong></p>

Cueglide lets you control your Mac by voice. Open apps, fill fields and edit text locally, or connect ChatGPT or Claude for tasks that need a view of your screen.

Click the floating logo or press **Control + Option + Space**. When the bars turn mint, say your request in English and pause. You can stop to think in the middle of a sentence. Dots mean Cueglide is working. A check means the action finished.

<p align="center">
  <img src="docs/listening.png" width="54" alt="Mint bars show microphone activity">
  &nbsp;&nbsp;&nbsp;
  <img src="docs/review.png" width="364" alt="A short confirmation asks whether to click Export">
</p>

[Build on macOS](#build-on-macos) · [Connect ChatGPT or Claude](#connect-chatgpt-or-claude) · [Voice commands](#give-cueglide-a-goal) · [Check the build](#check-the-build) · [Task timings](#screen-task-timings)

## Build on macOS

This development build targets Apple Silicon and macOS 26 or later. Install full Xcode with the macOS 26 SDK, rustup and Python 3. Rust 1.99.1 is pinned. The first build downloads Rust dependencies and about 297 MB of speech assets. The SDK and speech model are verified against pinned SHA-256 digests.

~~~sh
scripts/build-app
open target/Cueglide.app
~~~

Click the logo, allow microphone access and say **“Open Calculator”**. For named controls and text edits, enable **Accessibility** in **System Settings → Privacy & Security**. New installs start in **Local only** unless you already have an OpenAI API key configured. You can open apps, use named controls and dictate on your Mac without a provider account.

## Connect ChatGPT or Claude

For tasks like **“What does this error mean?”** or **“Find the cheapest direct flight to Goa on Friday”**, Cueglide can share your screen with a model. **You can use your existing ChatGPT or Claude subscription without an API key.** Your plan limits and workspace policies apply.

1. In **System Settings → Privacy & Security**, grant Cueglide **Accessibility** and **Screen Recording** access. Reopen Cueglide.
2. Right-click the logo, click the gear beside **Apps**, choose a provider under **Screen control** and click **Save**.
3. Follow the sign-in steps for your provider below. Close any private windows on the active display before approving screen sharing.

| Provider | How to start |
| --- | --- |
| **ChatGPT via Codex** | Install the Codex CLI, run `codex login` and choose ChatGPT. Check `codex login status`, then speak to Cueglide. It uses `gpt-6.1-terra` at ChatGPT’s Fast speed if your account has it, which uses more of your plan. A setting switches to standard speed. |
| **Claude Code via MCP** | Sign in to Claude Code. From a trusted folder, run the command shown after saving. Ask Claude Code to call `cueglide_listen`, approve the tool if prompted and speak to Cueglide within 90 seconds. Keep the terminal open and request a new listener for each task. |

**Auto** uses a waiting Claude Code session first, then an installed Codex CLI, then **Local only**. It never selects API billing or retries a failed request with another provider. The optional **OpenAI API key** mode uses `gpt-6.1-terra` through the separately billed Responses API. See the [provider setup guide](docs/screen.md#choose-a-provider) for commands and key storage.

### While Cueglide works

<p align="center"><img src="docs/working.png" width="340" alt="Cueglide shows the current step, Clicking Compose"></p>

Simple commands run locally first. With screen control enabled, more complex requests or failed commands can use the selected provider. Questions about the world get an answer from the web, without a picture of your screen. Cueglide asks for sharing permission separately for each provider. **Images can include other windows on the active display.** [See what leaves your Mac](docs/screen.md#what-leaves-your-mac).

- **A whole job at once.** The model sees the controls of the front window by name and number, and can plan a complete form or several pages in one reply. [How it works a window](docs/screen.md#how-it-works-a-window).
- **It asks before risky steps.** Cueglide clicks and types by itself, and [asks before](docs/screen.md#what-it-asks-first) it sends, pays, deletes, installs or runs anything. To approve every step, turn on **Ask me before every click and text entry** under **Screen control**.
- **[Reuse browser tabs](docs/screen.md#browser-tabs).** A site opens in the Brave, Chrome or Edge window where you have it open already, so you stay signed in. macOS asks once whether Cueglide may control that browser. Without it, pages open in your default browser.
- **[Draw on the web](docs/screen.md#browser-drawing).** Try **“Find a real photo of Albert Einstein and draw a portrait using an ink pen.”** In subscription mode Cueglide searches for a reference, selects the tool in a fresh Sketchpad window, draws the lines of that photo and saves the result to `~/Pictures/Cueglide`. It stops if it cannot verify a suitable reference. This is for requests that name a website or ask for a photo of someone. Other drawings are made in the app you are using.
- **[Draw what is on your screen](docs/screen.md#draw-or-drag).** With a photo open, say **“Draw this in Excalidraw.”** Cueglide keeps a sharp picture of it and draws its real lines with the mouse. It draws from imagination too, as in **“Draw a house with a tree.”**
- **[Keep or attach a picture](docs/screen.md#pictures-and-files).** Say **“Take a screenshot of this photo and put it on my desktop”** or **“Attach it here.”** Cueglide itself is never in the picture.
- **Change your mind.** Say **“Actually, make it Saturday”** to stop the remaining steps and start on the new request, or **“Stop”** to end the task. Completed actions stay in place.
- **Stay nearby.** The checks can miss something. Avoid tasks you couldn’t undo.

## Say it and it happens

These need no model and no account, so they start as soon as you stop speaking. Join them with **“and”** or **“then”**.

| Say | What happens |
| --- | --- |
| “Open YouTube and search for lofi beats” | Opens the results in your browser. Works for about 80 sites, from Gmail and Google Maps to GitHub and Amazon. |
| “Search Google for flights to Goa” | Searches the web. |
| “New tab”, “Go back”, “Copy that”, “Undo” | Presses the shortcut for it in the app in front. |
| “Close the tabs you opened” | Closes the browser tabs that Cueglide opened, and leaves yours. |
| “Turn the volume down a bit”, “Mute”, “Pause the music” | Changes the sound. |
| “Put this window on the left”, “Full screen”, “Hide this app” | Arranges windows. |
| “Open Wi-Fi settings”, “Open Downloads” | Opens that page of System Settings, or that folder. |

A key that could send or delete something asks first. When you close or quit something, the app itself asks about unsaved work.

## Give Cueglide a goal

The examples below use **Local only**.

[Natural commands](docs/understanding.md) · [Point to controls](docs/vision.md) · [Fill browser fields](docs/web.md) · [Planning during speech](docs/streaming.md)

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

Try **“Focus Search then type summer holidays”** in an app with a field named Search. Cueglide finds the field, checks it has focus and types the text. It stays in the field for you to review or submit.

Say up to twelve steps in one phrase, using **“then”** between steps. For example, **“Switch to Calendar then scroll down”** brings a running app forward and scrolls its active window. Use a name that matches what your Mac shows. Typing and rewriting finish the sequence. Everything after **“type”** is literal text, including words like **“then click”**.

| Say | What happens |
| --- | --- |
| “Open Calculator” | Opens an exact match from the apps on your Mac. |
| “Switch to Calendar” | Brings the running app forward and checks that it became active. |
| “Scroll down” | Scrolls the active window and looks for movement in the requested direction. |
| “Focus Search” | Moves to a uniquely named editable field and verifies focus. |
| “Check Spelling” | Turns on a checkbox. If it’s already checked, leaves it alone. |
| “Uncheck Spelling” | Turns it off and reads the state back. |
| “Click Export” | Finds a matching control in the window and presses it. |
| “Choose New Tab” | Finds a named menu item in the active app and chooses it. |
| “Type see you tomorrow” | Inserts the text at the cursor or replaces the selection. |
| “Make this shorter” | Rewrites selected text locally and shows the proposed replacement. |

Commands that name an app or a control, or hold the exact text, run immediately. Risky ones such as Send or Delete, rewrites and actions inferred by the local language model need confirmation, and so does everything if you turn on **Ask me before every click and text entry**. Review covers only the action and text shown. A matching creation command can include the full text in the same review. Cueglide only uses that combined approval for a single newly focused, empty native editor. Other destinations require separate review or stop the task. Review the target or wording, then say **“confirm”** or click **Confirm**. Say **“cancel”** to dismiss it. The review expires after 20 seconds.

Click the logo or use the shortcut again to stop a task. Actions already sent to macOS can’t be recalled. Drag the logo to move it. Right-click for the optional editor, app search and **Quit**.

After **“Point to Spelling”**, say **“Turn it on”**. You can also say **“Click that”** or **“Focus it”** for a compatible control. This works only on the next turn within 60 seconds, in the same window, with the same accessible control and position. Every change needs confirmation. A visual text lookup cannot authorize a follow-up action.

## Save a routine for one app

Say **“Save workflow setup as check Spelling then focus Search”**. Review the exact steps and app before saving. Say **“Run workflow setup”** in that same app to review and replay it, or **“Forget workflow setup”** to remove it. Each click, menu choice or checkbox change still needs fresh confirmation. Focus and scrolling can run under the overview approval.

Each app can have up to 32 named routines of up to eleven direct steps. Use named controls, menu items and scrolling. Text insertion, rewrites, app switching, visual lookup and model-generated actions are excluded. Only explicitly saved names and step descriptions are stored, in plain text under `~/Library/Application Support/Cueglide/Workflows`. Avoid sensitive names. For browsers, the scope is the whole browser application, including different sites. Check the active tab before confirming.

## What Cueglide can reach

- **Microphone** is requested when you start listening. The speech model loads in advance with the microphone off. Single-command mode closes the microphone while working. Hands-free mode also listens for interruptions.
- **Accessibility** is needed for scrolling, controls and text in other apps. Chromium browsers and Electron apps describe their pages only while something asks for it, so Cueglide [switches that on](docs/screen.md#how-it-works-a-window) for a session and off again after it. Enable Cueglide in **System Settings → Privacy & Security → Accessibility** for those actions. App discovery, switching and the built-in draft work without it.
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

## Processing and privacy

[Rune](https://github.com/anomalyco/rune) draws the floating control. A Swift helper streams audio through [Moonshine Medium Streaming](https://github.com/moonshine-ai/moonshine/releases/tag/v0.1.6). If macOS has its own English speech model, that one hears each sentence again as a whole. Comparing the two gets more words right. Cueglide doesn’t download that model. Command audio passes through a high-pass filter for rumble and a soft gate for quiet background noise. Other voices can still be recognized. Only a completed phrase can trigger a task. The language model can propose a supported action, and the native helper resolves the target.

- **Local only** keeps speech, planning and visual lookup on your Mac. Only an explicit visual lookup captures the active window. Selecting this mode clears saved screen sharing approvals.
- **Screen control** can send your transcribed request, display images, the names of controls and the text of the front window, active app name, local time and region, pointer position and short failure notes to the selected provider. The provider can search the web for an answer. Audio stays on your Mac. The connected client may retain transcripts and images.
- **Local storage** includes workflows you save. Cueglide keeps no audio recordings or automatic transcript files. Browser drawings save a PNG of the paper, and a screenshot you ask for goes where you say. A picture to attach is written to a temporary folder. Once it is a day old, Cueglide deletes it the next time you attach one. Other screen images are transient. For follow-ups, a helper can stay idle for up to a minute with the microphone off. It keeps a field and window reference, range, character count, text digest and last rewrite instruction.
- **Text edits** use Accessibility directly. A fresh editing session can warm up while you speak. **Copy** writes to the clipboard. **Open in TextEdit** passes plain text through `open -e -f`, which may create a temporary file.

## Check the build

~~~sh
scripts/check
scripts/build-app
CUEGLIDE_TEST_HELPER=target/Cueglide.app/Contents/MacOS/cueglide-helper scripts/test-voice
~~~

These checks run without a provider account.

- `scripts/check` covers Rust formatting, tests, Clippy, native command routing, selections, app discovery and audio conversion. A simulated app tests delayed controls, changed selections, ambiguous labels, checkbox state and unverified clicks. Screen tests use a simulated desktop, a scripted model and a local server, including a Claude MCP exchange.
- `scripts/test-speed` times whole plans on a local page that stays out of sight, in Safari’s engine and in Chromium. Run `scripts/check` first and allow Accessibility for your terminal.
- `scripts/build-app` packages the app and checks its signature.
- `scripts/test-voice` replays synthesized English speech without a microphone or external app actions. It covers hands-free interruption, two-step commands, confirmation, background noise, draft correction, app switching and a [chart edit](docs/studio.md).

### Live checks on a development Mac

Build the app first and allow Accessibility. These opt-in tests bring temporary test windows to the front. Leave them focused until they close. They use generated input and programmatic approvals, so timings exclude listening and human review.

| Command | What it checks |
| --- | --- |
| `scripts/test-desktop` | Switches apps, scrolls, changes a checkbox and fills Search. Replaces a button during review and checks for fresh approval, one card and the exact dictated text. |
| `scripts/test-desktop --model` | Tests the live planner and both rewrite follow-ups. Requires Apple Intelligence. Results vary with model and OS versions. |
| `scripts/test-desktop --phrasing` | Checks common paraphrases, guidance and a follow-up. |
| `scripts/test-desktop --preview` | Times the first model proposal with and without a stable partial transcript. |
| `scripts/test-desktop --vision` | Checks text recognition and coordinates on a generated image. Tries a temporary window only if Screen Recording access is already available. |
| `scripts/test-desktop --typing` | Measures verified native field edits at 15 and 60 seconds. |
| `scripts/test-desktop --studio` | Takes a sharp picture of a photo in a test window, draws its lines there with the mouse and picks two files in the file chooser. Needs `scripts/check` first, and Screen Recording access for your terminal. A stand-in answers for ChatGPT. It also runs on GitHub. |

The browser test uses Node.js and Playwright Core only to host and inspect a local page in an isolated offline Chromium window. The built Cueglide helper sends the characters. The timed run measures accepted characters in the first 15 seconds and verifies the full passage.

~~~sh
npm install --prefix target/browser --no-save playwright-core@1.63.0
node target/browser/node_modules/playwright-core/cli.js install chromium
scripts/test-browser --timed
~~~

For a manual test, open a disposable document. Select a sentence, say “make this shorter” and review the proposal. Change the selection before confirming and verify that the original text stays intact. Repeat without changing the selection and verify the replacement.

### Optional provider tests

After `scripts/check`, choose a probe below. Both count toward your plan limits and use a generated card. They check a proposed action and a follow-up without capturing your display or controlling your Mac.

- **ChatGPT** — Run `target/debug/cueglide-helper --test-subscription chatgpt` after signing in to Codex.
- **Claude** — Run `target/debug/cueglide-helper --claude` and ask Claude Code to call `cueglide_listen`. In a second terminal, run `target/debug/cueglide-helper --test-subscription claude`.

**Live display test with an API key.** `scripts/test-desktop --screen` automatically approves screen sharing, sends display images to OpenAI and controls a temporary window. Run it only on a display safe to share. API charges apply.

### What Cueglide adds to the model’s reply

`scripts/test-speed` on an M5, from the finished plan to the checked result. The page takes part of that time itself. The model’s reply, listening and your answers to questions come on top.

| Plan | The page itself | Safari’s engine | Chromium |
| --- | ---: | ---: | ---: |
| Fill in 29 entries and save | – | 1.0 s | 1.0 s |
| Write and send a message in a dialog | 0.6 s | 0.9 s | 0.9 s |
| Copy a link from a menu | 0.3 s | 0.5 s | 0.4 s |
| Follow a link to a slow page and fill it in | 1.0 s | 1.2 s | 1.2 s |

### Screen task timings

[PR #17](https://github.com/Taskmaster-1/cueglide/pull/17) compared the same task in a temporary Mac app before and after Cueglide began grouping steps. Both providers checked Spelling, filled Search, created exactly one card and changed the day to Friday when interrupted.

| Provider | Before grouping steps | After grouping steps | Action confirmations |
| --- | ---: | ---: | ---: |
| ChatGPT via Codex | 24.2 s | 14.9 s | 5 → 4 |
| Claude Code via MCP | 17.8 s | 9.9 s | 6 → 4 |

These are single successful runs for each version and provider. The test used the app’s own rendered image, scripted corrections and automated confirmations, with Claude already listening. Timings exclude full display capture, speech recognition and human review. Model, network and app response times vary.
