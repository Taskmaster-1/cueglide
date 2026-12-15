# Studio experiments

The separate `studio` binary keeps the original chart editor and app launcher available for development. Run it from the repository root after installing the [build prerequisites](../README.md#build-on-macos).

```sh
scripts/check
source scripts/common
cargo run --locked --bin studio
```

## Interrupt a chart edit

![Sample chart with the legend moved to the right](chart.png)

Type a command or start voice and say “Make this a bar chart and move the legend below.” During the five-second pause, say “Actually, put the legend on the right.” The bars stay in place. The second request changes where the legend lands. Choose **Instant edits** to skip the pause. The chart uses fictional data.

## Confirm a Mac app

![Preview of a request to open Calculator](apps.png)

Choose **Mac apps** or say “Open Calculator.” Say “Actually, open Calendar.” Check the preview, then say “Open it” or click the confirmation button. The preview expires after 12 seconds. **Esc**, **Cancel** or “Stop” discards a pending request. A launch already handed to macOS cannot be canceled.

Studio only launches Calculator, Calendar, Notes, Reminders, TextEdit and Music. It passes no files, URLs or other arguments.

## Optional cloud requests

Studio’s chart commands work locally. The optional **Try Terra** fallback requires `OPENAI_API_KEY` in the launching shell and confirmation in Studio. When enabled, unmatched typed chart commands or completed transcripts and chart settings go to the OpenAI Responses API using `gpt-6.1-terra`. API charges can apply. Audio stays local. Stop cannot retract a request already sent. The packaged Cueglide app excludes this planner.
