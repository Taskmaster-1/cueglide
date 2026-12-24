# Let Cueglide use your screen

With screen control on, Cueglide can do things that need eyes. It watches the display you are working on, decides what to do, uses the mouse and keyboard, and looks again until the task is done. You can keep talking while it works.

<p align="center"><img src="working.png" width="340" alt="A small panel shows the current step: Clicking Compose"></p>

| Say | What happens |
| --- | --- |
| “Find the cheapest direct flight to Goa on Friday” | Opens a browser, searches and reads the results. It asks before booking. |
| “Reply to Sam that I’m ten minutes late” | Writes the message, shows you the text and asks before sending it. |
| “Actually, make it fifteen” | Pauses as soon as you speak, then changes what it was doing. |
| “What does this error mean?” | Looks at the screen and answers. |
| “Draw this photo in Excalidraw” | Opens the page and draws the lines of the photo with the mouse. |
| “Attach my CV here” | Picks the file in the file chooser. It asks if you didn’t name the file. |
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

Many pages fill in bit by bit. Cueglide takes the picture once the page has settled and the app responds. If a good part of it still changes before the model has written anything, the model gets a new picture instead of answering about the old one.

If you say something new, Cueglide stops the plan and drops the reply that is being written. Claude Code can’t be interrupted, so there it waits for the reply and ignores it.

Chrome, Brave, Edge and other Chromium browsers, and apps built on Electron, describe their pages only on request. Cueglide asks for that when you start speaking and takes it back when it closes, up to a minute after the last task. The browser may use a little more memory meanwhile.

## Browser tabs

When a screen task opens a web address, Cueglide checks normal windows in running instances of Brave, Chrome and Edge. If the page itself is open, that tab comes to the front as you left it. If the task goes on to work on the page, it gets a new tab in the same window instead, and yours stays as it is. Otherwise the new tab goes to a window with other tabs of that site. Pages like an inbox or dashboard are clues to a signed-in session. A page can have expired, or a different account may be active. Check which account is showing. If there is no match or macOS denies Automation access, pages open in your default browser. Quick commands such as “Open Gmail” look in your default browser only.

Cueglide asks the browser itself, which takes a few hundredths of a second. After the first task that opens a page, macOS asks you whether Cueglide may control that browser. Your answer counts from then on. Tab matching skips private windows and does not read cookies, passwords or history. The addresses and titles of your tabs stay on your Mac. Ordinary screen tasks can still share the resulting display with the provider. A page opens without a question, unless you chose to approve every step. Cueglide always asks before it opens someone’s LinkedIn profile, unless your request mentions LinkedIn. The person may see your visit.

Cueglide remembers which tabs came up through its own steps. Say **“Close the tabs you opened”** and it closes those. A tab that you opened, or that came up while you were clicking or typing, counts as yours. So does everything a browser brings back when it starts.

## Browser drawing

With ChatGPT via Codex or Claude Code connected, try **“Draw mountains with a pencil on a website”** or **“Find a real photo of Albert Einstein and draw his portrait with an ink pen.”** You need Brave, Chrome or Edge. Your request has to name a website or ask for a photo of a person. “Draw a cat in Freeform” is an ordinary screen task, and so is a drawing from a photo of anything else. The dedicated drawing task works in a temporary browser profile. It opens [Sketchpad](https://wavespeed.ai/free-tools/sketchpad), selects Pencil or Ink pen, then draws by holding and moving the mouse on the paper. With a photo, it draws the photo’s own lines, which are worked out on your Mac. The model only plans strokes if there is no photo or you ask for a change, up to four per picture. These strokes run without individual approval. Noise, or a click of yours in that window, only pauses it. Say something like **“make the moon bigger”** or **“use a pen”** to change the rest, or **“stop”** to end it. The paper is saved as a PNG file under `~/Pictures/Cueglide` after each round of strokes, so a drawing that ends early isn’t lost. The temporary window closes when the task ends, and its profile is deleted.

For a photo lookup, include a full name and, if relevant, an employer. Cueglide searches Bing and checks the first matching profile immediately. It searches the GitHub user directory only if the web results contain no matching profile. For a name without an employer it may also check Wikipedia.

Cueglide asks before it opens a LinkedIn profile in your own browser. The person may see your visit, and LinkedIn [doesn’t allow tools that automate its site](https://www.linkedin.com/help/linkedin/answer/a1341387) and can restrict accounts for it. If you say no, the search goes on without LinkedIn.

If you agree, and with Accessibility and Automation access, Cueglide checks the exact LinkedIn profile tab first, then a LinkedIn window. If LinkedIn is closed, it can open the profile in a new tab in a normal browser window that was already running. Cueglide checks for signed-in controls and a matching headline. If verification fails, it tries other eligible windows, up to five attempts. If none works, it stops. A visit can appear in your account activity. On a match it checks the profile picture, labeled activity images and direct GitHub profile links in About or Featured. Photos may come from LinkedIn’s media host. After finding LinkedIn it skips general image searches. It never attaches the drawing debugger to your personal profile.

The provider receives the request, candidate photo crops with source context and pictures of the drawing area. A single detected face, a matching caption and a model review reduce mistakes. They cannot prove identity or rule out every synthetic image. Photos with one large face come first, and those of picture agencies last, because they have a name printed across them. When no candidate passes, Cueglide stops before drawing. Sign-in walls, site changes and missing image labels can prevent a match.

After building the app, you can run the same live task directly. This command starts provider sharing and web access immediately. It asks in the terminal before it opens LinkedIn. Use `claude` with a waiting MCP session, or `chatgpt` with a signed-in Codex CLI.

```sh
target/Cueglide.app/Contents/MacOS/cueglide-helper --draw chatgpt 'Draw mountains with a pencil on a website'
```

## Draw or drag

Open a photo and say **“Draw this in Excalidraw.”** The model marks the photo in its picture of the screen. Cueglide takes a sharp picture of just that part and turns it into about 150 strokes on your Mac, the face first and the shading last. Then it opens the page, and the model picks the pen and the free space. Cueglide draws all strokes with the mouse without asking the model again. That works best with one person or thing in the photo. Small faces, white hair and several people come out rough.

The pen waits while the app is busy, and whatever still didn’t come out is drawn again. If you use the mouse, or say something else, it waits and then goes on where it was. If you cleared the page or undid some lines meanwhile, it draws those again. It stops if another window comes in the way or if nothing shows up on the canvas, for example because no pen is selected.

For anything else, select the pencil on a blank canvas and say **“Draw a house with a tree.”** Then the model makes up the lines itself. For a single drag, try **“Drag the slider to halfway.”** Cueglide keeps the left mouse button down along the path, releases it and looks at the result before planning another stroke. Say **“stop”** to interrupt. The drawing app can keep partial strokes. It asks before it drops something on the Trash or a similar target. If you chose to approve every step, each review shows the app, the number of points and the start and end of one drag, so a detailed sketch takes many confirmations.

Keep the drawing area clear, including the space between the start and end points. Move the floating logo aside before starting. When it asks about a drag, Cueglide also checks that the whole path fits inside one unobstructed window. Each gesture is limited to 128 points and 4,096 pixels of travel in the screen image.

## Pictures and files

**“Take a screenshot of this photo and put it on my desktop”** saves only the photo, as sharp as your display shows it and without Cueglide’s own panel. Files can go to your Desktop, Documents, Downloads or Pictures folder. Cueglide never replaces an existing file. If the name is taken, it adds a number.

**“Attach it here”** picks that picture in the file chooser of the app or page. It works with your own files too, as in **“Upload CV Lima.pdf.”** It asks first unless your words are about just that: a picture, as in **“Add the photo here”**, or a file by its name. It never picks hidden files or anything in your Library folder. Many sites upload a file as soon as it is picked.

## Choose a provider

Right-click the Cueglide logo, click the gear next to **Apps**, choose a provider and save. Finish the current task before switching. Give Cueglide **Accessibility** and **Screen Recording** access in **System Settings → Privacy & Security** to use the screen agent. Reopen it after changing Mac permissions.

| Mode | Behavior |
| --- | --- |
| Local only | Keeps speech, planning and visual lookup on this Mac. Choosing it removes saved screen approvals. |
| Auto | Uses a waiting Claude Code session first, then the installed Codex CLI, otherwise Local only. It never chooses API billing or retries a failed request through another provider. |
| ChatGPT via Codex | Uses the [Codex app server](https://learn.chatgpt.com/docs/app-server) and your ChatGPT plan. Run `codex login` and sign in with ChatGPT. The helper checks the account type before sending any image. |
| Claude Code via MCP | Connects to a tool in the official, interactive Claude Code client. Follow the steps below. |
| OpenAI API key | Uses the Responses API with `gpt-6.1-terra`. OpenAI bills API usage separately. |

**ChatGPT** requires a recent Codex CLI in `~/.local/bin`, Homebrew, the standalone installation or Codex.app. Check `codex login status`. Cueglide uses `gpt-6.1-terra` with ChatGPT’s Fast speed when your account offers them. Fast replies sooner and [uses more of your plan](https://learn.chatgpt.com/docs/agent-configuration/speed). To avoid that, turn on **Save plan usage with slower ChatGPT replies** under **Screen control**. Otherwise the installed client’s own settings choose the model. It runs ephemeral read-only threads. Your own MCP servers, plugins, hooks and notifications for Codex stay out of them. Every picture stays in a conversation and counts again with each reply. So once one gets long, the model writes short notes and Cueglide goes on in a new one. Codex and Claude Code are subject to plan limits and workspace policies. Neither requires pasting a subscription token into Cueglide.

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
- the text of a web page, or of an app that is built like one, including parts that are out of view. In other apps, the text of the front window when your request is about it or the model asks for it
- what you have selected, when your request could be about it
- the name of the app in front, the local time and where your pointer is
- for a question about the world, your question, the local time, your time zone and your Mac’s region setting. The model can also search the web while it works on your screen. It is told to keep private details out of a search.
- short notes about steps that didn’t work

Audio stays on your Mac. Cueglide asks for permission separately for each provider. API and ChatGPT approvals persist until you switch modes. Claude Code connects through a local, same-user socket.

Cueglide saves the finished paper from a browser drawing, and a screenshot where you asked for one. It holds up to four pictures for drawing or attaching in memory, and writes one to a temporary folder when it attaches it. It deletes that file the next time it attaches one, if a day has passed. It keeps no other pictures or transcript files. The connected client may keep a transcript, including screen images. Its settings and workspace retention policies apply. API mode sets `store: false`. OpenAI’s own [data policy](https://developers.openai.com/api/docs/guides/your-data) still applies.

Password managers are left out of every picture and are never clicked. Anything else on that display can be seen, so close what you don’t want to share. macOS shows its recording indicator the whole time.

## What it asks first

With every provider, Cueglide clicks and types by itself, and asks before steps that are hard to undo. To approve each click and text entry, turn on **Ask me before every click and text entry** under **Screen control**.

The model is told to ask before it sends, posts, buys, deletes, installs, runs a command or changes sharing and security settings. Cueglide also checks by itself, whatever the model says. It reads the name of the button and the field in use, and asks you before:

- buttons such as Send, Pay, Delete, Install or Allow, and dropping something on the Trash
- Return in a chat, a terminal, or a code editor that might have its terminal selected
- typing a card number or a Social Security number
- picking a file that you haven’t named, or that you haven’t agreed to

It never types into a password field. You sign in and solve CAPTCHAs yourself.

It doesn’t ask about what you have just told it to do if that can be undone, such as saving a screenshot, closing its own tabs or clearing a drawing it made.

Say **“confirm”** or click **Confirm**. An approval covers one step of the kind it described, in the same window. If something you agreed to delete is still there, Cueglide can try another way within a minute without a second question. Saying anything else changes the plan. If the button changed while you were deciding, Cueglide looks again.

These checks can miss something. A web page can also try to trick the model with text of its own. Stay close, and don’t use screen control for things you couldn’t undo.

## While it works

- **The microphone stays on** during a task and for 12 to 30 seconds after an answer, so you can just go on talking. Click the logo to end it sooner. After a quick command it listens for about three more seconds, in case the sentence goes on.
- **Take your time to speak.** If a sentence sounds unfinished, Cueglide waits a little for the rest. “Um” or “okay” on its own changes nothing.
- **While your Mac plays sound**, a video could be mistaken for you. Start with “actually”, “no”, “wait”, “stop” or “hey”, and approve with the button. Headphones don’t change this.
- **Use the mouse or keyboard** whenever you like. Cueglide waits until you have finished, then looks again.
- **A task stops** after 15 minutes or 80 turns. Say “continue” to go on.

## How it is tested

`scripts/check` runs these rules against a pretend desktop, a scripted model and a local server, and rehearses a whole session between the panel and the helper. It also tests the local Claude MCP interface and a stand-in for Codex. No provider account is used.

To test a real subscription after `scripts/check`, run `target/debug/cueglide-helper --test-subscription chatgpt`. For Claude Code, launch `target/debug/cueglide-helper --claude`, ask it to call `cueglide_listen`, then run `target/debug/cueglide-helper --test-subscription claude` from another terminal. Both probes consume plan usage, use a generated image and check a proposed action and a follow-up. They never capture the display or post input.

`scripts/test-desktop --studio` uses the real screen, mouse and file chooser with a small test window. A stand-in for Codex sends the plans, and nothing leaves your Mac. The checks on GitHub run it for every pull request and keep a picture of the result, so you don’t have to give up your screen for it.

`scripts/test-desktop --screen` tests the API-key version only. It sends display images to OpenAI and controls a temporary Mac window. Run only with a configured API key on a display safe to share.
