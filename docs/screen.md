# Let Cueglide use your screen

With screen control on, Cueglide can do things that need eyes. It watches the display you are working on, decides what to do, uses the mouse and keyboard, and looks again until the task is done. You can keep talking while it works.

<p align="center"><img src="working.png" width="340" alt="A small panel shows the current step: Clicking Compose"></p>

| Say | What happens |
| --- | --- |
| “Find the cheapest direct flight to Goa on Friday” | Opens a browser, searches and reads the results. It asks before booking. |
| “Reply to Sam that I’m ten minutes late” | Writes the message, shows you the text and asks before sending it. |
| “Actually, make it fifteen” | Pauses as soon as you speak, then changes what it was doing. |
| “What does this error mean?” | Looks at the screen and answers. |
| “Where do I change the page size?” | Moves the pointer there and explains. |
| “Stop” | Ends the task at once and lets go of the mouse and keyboard. |

Simple commands like “Open Notes” still start on your Mac. A task that needs more context, or a direct command that fails, can use the screen agent. In subscription mode Cueglide can plan up to four steps from one picture. It checks visible targets before acting and looks again when the view changes. Check the target before you approve a click, keystroke or text insertion. Moving the pointer, scrolling and waiting can happen without a prompt.

If you ask to fill a named, empty field, one confirmation can cover both focusing it and entering the displayed text. Cueglide checks the actual Accessibility control again after focus moves. If the field, app or window changes, the rest of that plan stops. Other clicks retain their own reviews. Keyboard shortcuts and actions identified as risky require separate steps.

## Draw or drag

With **ChatGPT via Codex** or **Claude Code via MCP**, open a blank canvas, select the pencil and say **“Make a sketch of the Mona Lisa on this blank canvas.”** For a single drag, try **“Drag the slider to halfway.”**

Each review shows the app, number of points and the start and end of one drag. Cueglide keeps the left mouse button down along the path, releases it and looks at the result before planning another stroke. A detailed sketch can take many confirmations. Say **“stop”** to interrupt. The drawing app can keep partial strokes.

Keep the drawing area clear, including the space between the start and end points. Move the floating logo aside before starting. Cueglide checks that the whole path fits inside one unobstructed foreground window and rechecks the window and targets after approval. Cross-window drops are unsupported. Each gesture is limited to 128 points and 4,096 pixels of travel in the screen image.

## Choose a provider

Right-click the Cueglide logo, click the gear next to **Apps**, choose a provider and save. Finish the current task before switching. Give Cueglide **Accessibility** and **Screen Recording** access in **System Settings → Privacy & Security** to use the screen agent. Reopen it after changing Mac permissions.

| Mode | Behavior |
| --- | --- |
| Local only | Keeps speech, planning and visual lookup on this Mac. Choosing it removes saved screen approvals. |
| Auto | Uses a waiting Claude Code session first, then the installed Codex CLI, otherwise Local only. It never chooses API billing or retries a failed request through another provider. |
| ChatGPT via Codex | Uses the [Codex app server](https://learn.chatgpt.com/docs/app-server) and your ChatGPT plan. Run `codex login` and sign in with ChatGPT. The helper checks the account type before sending any image. |
| Claude Code via MCP | Connects to a tool in the official, interactive Claude Code client. Follow the steps below. |
| OpenAI API key | Uses the Responses API with `gpt-6.1-terra`. OpenAI bills API usage separately. |

**ChatGPT** requires a recent Codex CLI in `~/.local/bin`, Homebrew, the standalone installation or Codex.app. Check `codex login status`. The installed client chooses the available model. It runs an ephemeral read-only thread. Codex and Claude Code are subject to plan limits and workspace policies. Neither requires pasting a subscription token into Cueglide.

**Claude Code** works through [MCP](https://code.claude.com/docs/en/mcp). Sign in directly in the unmodified Claude Code client. The launcher checks for Claude account sign-in with `claude auth status`. Check your workspace’s usage and billing limits before continuing.

1. In Terminal, from a folder you trust, run `target/Cueglide.app/Contents/MacOS/cueglide-helper --claude` or use the full command shown in settings. This starts Claude Code with the Cueglide tools for this session.
2. Ask Claude Code to **call cueglide_listen**. Approve the tool there if prompted. Within 90 seconds, switch back to the app you want to work in and speak to Cueglide.
3. Confirm sharing in Cueglide only if you started that listener. Claude Code proposes actions via `cueglide_step`. Keep its terminal open and check for tool permission prompts. A finished task closes the connection. Ask Claude Code to listen again for a new task.

**API access** is optional. Run `target/Cueglide.app/Contents/MacOS/cueglide-helper --key` to store a key in the login keychain and select API mode. An existing key remains usable on upgrade. In API mode `OPENAI_API_KEY` overrides the saved key. An explicitly empty value disables all remote providers. Run `cueglide-helper --forget-key` to remove the key and return to Local only.

## What leaves your Mac

During a task, your selected provider can receive the following information.

- what you said, as text
- pictures of the display with your active window, after each group of steps
- the name of the app in front, the local time and where your pointer is
- short notes about steps that didn’t work

Audio stays on your Mac. Cueglide asks for permission separately for each provider. API and ChatGPT approvals persist until you switch modes. Claude Code connects through a local, same-user socket.

Cueglide keeps no picture or transcript files. The connected client may keep a transcript, including screen images. Its settings and workspace retention policies apply. API mode sets `store: false`. OpenAI’s own [data policy](https://developers.openai.com/api/docs/guides/your-data) still applies.

Password managers are left out of every picture and are never clicked. Anything else on that display can be seen, so close what you don’t want to share. macOS shows its recording indicator the whole time.

## What it asks first

In API mode, the model is told to ask before it sends, posts, buys, deletes, installs, runs a command or changes sharing and security settings. Cueglide also checks by itself, whatever the model says. It reads the button under the pointer and the field in use, and asks you before:

- buttons such as Send, Pay, Delete, Install or Allow, and dropping something on the Trash
- Return in a chat, a terminal, or a code editor that might have its terminal selected
- typing a card number or a Social Security number

It never types into a password field. You sign in and solve CAPTCHAs yourself.

Say **“confirm”** or click **Confirm**. In API mode, a model-requested approval can cover a subsequent action in the same risk category for up to one minute. Saying anything else changes the plan. If the button changed while you were deciding, Cueglide looks again.

These checks can miss something. A web page can also try to trick the model with text of its own. Stay close, and don’t use screen control for things you couldn’t undo.

## While it works

- **The microphone stays on** during a task and for 12 to 30 seconds after an answer, so you can just go on talking. Click the logo to end it sooner.
- **While your Mac plays sound**, a video could be mistaken for you. Start with “actually”, “no”, “wait”, “stop” or “hey”, and approve with the button. Headphones don’t change this.
- **Use the mouse or keyboard** whenever you like. Cueglide waits until you have finished, then looks again.
- **A task stops** after 15 minutes or 80 turns. Say “continue” to go on.

## How it is tested

`scripts/check` runs these rules against a pretend desktop, a scripted model and a local server, and rehearses a whole session between the panel and the helper. It also tests the local Claude MCP interface. No provider account is used.

To test a real subscription after `scripts/check`, run `target/debug/cueglide-helper --test-subscription chatgpt`. For Claude Code, launch `target/debug/cueglide-helper --claude`, ask it to call `cueglide_listen`, then run `target/debug/cueglide-helper --test-subscription claude` from another terminal. Both probes consume plan usage, use a generated image and check a proposed action and a follow-up. They never capture the display or post input.

`scripts/test-desktop --screen` tests the API-key version only. It sends display images to OpenAI and controls a temporary Mac window. Run only with a configured API key on a display safe to share.
