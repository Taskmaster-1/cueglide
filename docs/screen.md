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

Simple commands like “Open Notes” or “Search YouTube for lofi beats” still run on your Mac, without a model. A question about the world, such as “Who won the match last night?”, is answered from a web search, without a picture of your screen. Everything else goes to the screen agent.

## How it works a window

With each picture the model gets a numbered list of the controls in the front window. It answers with a plan, one step on each line, and Cueglide carries it out through macOS Accessibility:

```
open https://mail.google.com/mail/?view=cm&fs=1&to=ana@example.com&su=Lunch&body=Lunch%20is%20off.
confirm Send “Lunch is off.” to ana@example.com
press "Send"
see "Message sent"
say Sent.
```

So a whole form, or a job over several pages, can take one reply. The first lines start while the model is still writing the rest. Cueglide waits for each control to turn up and for a page to load, checks the text it filled in, and stops at the first line that doesn’t work. Then the model gets a new picture. Where an app doesn’t describe its controls, the model points at places in the picture instead.

If you say something new, Cueglide stops the plan and drops the reply that is being written. Claude Code can’t be interrupted, so there it waits for the reply and ignores it.

Chrome, Brave, Edge and other Chromium browsers, and apps built on Electron, describe their pages only on request. Cueglide asks for that when you start speaking and takes it back when it closes, up to a minute after the last task. The browser may use a little more memory meanwhile.

## Draw or drag

With **ChatGPT via Codex** or **Claude Code via MCP**, open a blank canvas, select the pencil and say **“Make a sketch of the Mona Lisa on this blank canvas.”** For a single drag, try **“Drag the slider to halfway.”**

Cueglide keeps the left mouse button down along the path, releases it and looks at the result before planning another stroke. Say **“stop”** to interrupt. The drawing app can keep partial strokes. It asks before it drops something on the Trash or a similar target. If you chose to approve every step, each review shows the app, the number of points and the start and end of one drag, so a detailed sketch takes many confirmations.

Keep the drawing area clear, including the space between the start and end points. Move the floating logo aside before starting. When it asks about a drag, Cueglide also checks that the whole path fits inside one unobstructed window. Each gesture is limited to 128 points and 4,096 pixels of travel in the screen image.

## Choose a provider

Right-click the Cueglide logo, click the gear next to **Apps**, choose a provider and save. Finish the current task before switching. Give Cueglide **Accessibility** and **Screen Recording** access in **System Settings → Privacy & Security** to use the screen agent. Reopen it after changing Mac permissions.

| Mode | Behavior |
| --- | --- |
| Local only | Keeps speech, planning and visual lookup on this Mac. Choosing it removes saved screen approvals. |
| Auto | Uses a waiting Claude Code session first, then the installed Codex CLI, otherwise Local only. It never chooses API billing or retries a failed request through another provider. |
| ChatGPT via Codex | Uses the [Codex app server](https://learn.chatgpt.com/docs/app-server) and your ChatGPT plan. Run `codex login` and sign in with ChatGPT. The helper checks the account type before sending any image. |
| Claude Code via MCP | Connects to a tool in the official, interactive Claude Code client. Follow the steps below. |
| OpenAI API key | Uses the Responses API with `gpt-6.1-terra`. OpenAI bills API usage separately. |

**ChatGPT** requires a recent Codex CLI in `~/.local/bin`, Homebrew, the standalone installation or Codex.app. Check `codex login status`. Cueglide uses `gpt-6.1-terra` with ChatGPT’s Fast speed when your account offers them. Fast replies sooner and [uses more of your plan](https://learn.chatgpt.com/docs/agent-configuration/speed). To avoid that, turn on **Save plan usage with slower ChatGPT replies** under **Screen control**. Otherwise the installed client’s own settings choose the model. It runs ephemeral read-only threads. Codex and Claude Code are subject to plan limits and workspace policies. Neither requires pasting a subscription token into Cueglide.

**Claude Code** works through [MCP](https://code.claude.com/docs/en/mcp). Sign in directly in the unmodified Claude Code client. The launcher checks for Claude account sign-in with `claude auth status`. Check your workspace’s usage and billing limits before continuing.

1. In Terminal, from a folder you trust, run `target/Cueglide.app/Contents/MacOS/cueglide-helper --claude` or use the full command shown in settings. This starts Claude Code with the Cueglide tools for this session.
2. Ask Claude Code to **call cueglide_listen**. Approve the tool there if prompted. Within 90 seconds, switch back to the app you want to work in and speak to Cueglide.
3. Confirm sharing in Cueglide only if you started that listener. Claude Code proposes actions via `cueglide_step`. Keep its terminal open and check for tool permission prompts. A finished task closes the connection. Ask Claude Code to listen again for a new task.

**API access** is optional. Run `target/Cueglide.app/Contents/MacOS/cueglide-helper --key` to store a key in the login keychain and select API mode. An existing key remains usable on upgrade. In API mode `OPENAI_API_KEY` overrides the saved key. An explicitly empty value disables all remote providers. Run `cueglide-helper --forget-key` to remove the key and return to Local only.

## What leaves your Mac

During a task, your selected provider can receive the following information.

- what you said, as text
- pictures of the display with your active window, after each group of steps
- the names and states of the controls in the front window, and what its shorter text fields hold, including parts that are out of view
- the text of the front window or page, or what you have selected, when your request is about it or the model asks for it
- the name of the app in front, the local time and where your pointer is
- for a question about the world, your question, the local time, your time zone and your Mac’s region setting. The model can also search the web while it works on your screen. It is told to keep private details out of a search.
- short notes about steps that didn’t work

Audio stays on your Mac. Cueglide asks for permission separately for each provider. API and ChatGPT approvals persist until you switch modes. Claude Code connects through a local, same-user socket.

Cueglide keeps no picture or transcript files. The connected client may keep a transcript, including screen images. Its settings and workspace retention policies apply. API mode sets `store: false`. OpenAI’s own [data policy](https://developers.openai.com/api/docs/guides/your-data) still applies.

Password managers are left out of every picture and are never clicked. Anything else on that display can be seen, so close what you don’t want to share. macOS shows its recording indicator the whole time.

## What it asks first

With every provider, Cueglide clicks and types by itself, and asks before steps that are hard to undo. To approve each click and text entry, turn on **Ask me before every click and text entry** under **Screen control**.

The model is told to ask before it sends, posts, buys, deletes, installs, runs a command or changes sharing and security settings. Cueglide also checks by itself, whatever the model says. It reads the name of the button and the field in use, and asks you before:

- buttons such as Send, Pay, Delete, Install or Allow, and dropping something on the Trash
- Return in a chat, a terminal, or a code editor that might have its terminal selected
- typing a card number or a Social Security number

It never types into a password field. You sign in and solve CAPTCHAs yourself.

Say **“confirm”** or click **Confirm**. An approval covers one step of the kind it described, in the same window. Saying anything else changes the plan. If the button changed while you were deciding, Cueglide looks again.

These checks can miss something. A web page can also try to trick the model with text of its own. Stay close, and don’t use screen control for things you couldn’t undo.

## While it works

- **The microphone stays on** during a task and for 12 to 30 seconds after an answer, so you can just go on talking. Click the logo to end it sooner.
- **While your Mac plays sound**, a video could be mistaken for you. Start with “actually”, “no”, “wait”, “stop” or “hey”, and approve with the button. Headphones don’t change this.
- **Use the mouse or keyboard** whenever you like. Cueglide waits until you have finished, then looks again.
- **A task stops** after 15 minutes or 80 turns. Say “continue” to go on.

## How it is tested

`scripts/check` runs these rules against a pretend desktop, a scripted model and a local server, and rehearses a whole session between the panel and the helper. It also tests the local Claude MCP interface and a stand-in for Codex. No provider account is used.

To test a real subscription after `scripts/check`, run `target/debug/cueglide-helper --test-subscription chatgpt`. For Claude Code, launch `target/debug/cueglide-helper --claude`, ask it to call `cueglide_listen`, then run `target/debug/cueglide-helper --test-subscription claude` from another terminal. Both probes consume plan usage, use a generated image and check a proposed action and a follow-up. They never capture the display or post input.

`scripts/test-desktop --screen` tests the API-key version only. It sends display images to OpenAI and controls a temporary Mac window. Run only with a configured API key on a display safe to share.
