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

Commands that name an exact app, control or text, like “Open Notes” or “Click Export”, still run on your Mac without the model. They no longer ask first, unless the button could send, buy, delete, install or allow something. Rewrites still show you the new text.

## Turn it on

You need an [OpenAI API key](https://platform.openai.com/api-keys) with access to `gpt-6.1-terra`. OpenAI bills your account for each task.

1. Run `target/Cueglide.app/Contents/MacOS/cueglide-helper --key` and paste the key. It is saved in your login keychain.
2. Make any request that needs the screen. Cueglide asks once whether it may see and use it.
3. Allow Cueglide under **System Settings → Privacy & Security** in both **Accessibility** and **Screen Recording**, then reopen it.

`cueglide-helper --forget-key` removes the key and your answer, and everything stays on your Mac again. macOS may ask you to unlock the key again after you rebuild the app.

If `OPENAI_API_KEY` is set where you launch Cueglide, it is used instead of the saved key. An empty value turns screen control off.

## What leaves your Mac

While a task runs, OpenAI receives:

- what you said, as text
- pictures of the display with your active window, after each group of steps
- the name of the app in front, the local time and where your pointer is
- short notes about steps that didn’t work

Nothing is sent before you ask for something or after the task ends, and audio never leaves your Mac. Cueglide does connect to OpenAI as soon as you start a request, so that the first step comes sooner.

Cueglide keeps no pictures or transcripts. It asks OpenAI not to store the conversation. OpenAI’s own [data policy](https://developers.openai.com/api/docs/guides/your-data) still applies.

Password managers are left out of every picture and are never clicked. Anything else on that display can be seen, so close what you don’t want to share. macOS shows its recording indicator the whole time.

## What it asks first

The model is told to ask before it sends, posts, buys, deletes, installs, runs a command or changes sharing and security settings. Cueglide also checks by itself, whatever the model says. It reads the button under the pointer and the field in use, and asks you before:

- buttons such as Send, Pay, Delete, Install or Allow, and dropping something on the Trash
- Return in a chat, a terminal, or a code editor that might have its terminal selected
- typing a card number or a Social Security number

It never types into a password field. You sign in and solve CAPTCHAs yourself.

Say **“confirm”** or click **Confirm**. One approval covers one step and expires after a minute. Saying anything else changes the plan. If the button changed while you were deciding, Cueglide looks again.

These checks can miss something. A web page can also try to trick the model with text of its own. Stay close, and don’t use screen control for things you couldn’t undo.

## While it works

- **The microphone stays on** during a task and for 12 to 30 seconds after an answer, so you can just go on talking. Click the logo to end it sooner.
- **While your Mac plays sound**, a video could be mistaken for you. Start with “actually”, “no”, “wait”, “stop” or “hey”, and approve with the button. Headphones don’t change this.
- **Use the mouse or keyboard** whenever you like. Cueglide waits until you have finished, then looks again.
- **A task stops** after 15 minutes or 80 turns. Say “continue” to go on.

## How it is tested

`scripts/check` runs these rules against a pretend desktop, a scripted model and a local server, and rehearses a whole session between the panel and the helper. It never contacts OpenAI.

`scripts/test-desktop --screen` is the real thing. It opens a temporary window, gives the model two short tasks and checks the result. It needs your key, takes over the screen for about a minute and sends pictures of it to OpenAI. Run it from an app that has Accessibility and Screen Recording access, such as Terminal.
