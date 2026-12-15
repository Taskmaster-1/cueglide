# Cueglide

A voice-controlled desktop agent for macOS. Tell it what you want to do, watch the changes on screen, and correct it mid-task.

**Status** · Planning. There is no runnable app yet.

## First milestone

Try one interaction in a sample chart editor.

1. Say “Make this a bar chart and move the legend below.”
2. While the chart changes, say “Actually, put the legend on the right.”
3. Check that the chart stays a bar chart and the legend moves straight to the right.

The test passes when the correction cancels the pending move, a late response cannot put the legend below, and Stop prevents further actions.

## Design goals

- Make voice the primary input, with typing available when speaking is inconvenient.
- Offer one recommended model and a simple setup.
- Check the current screen and the latest instruction before acting.
- Show when the microphone and screen are active. Keep the user in control of both.
- Use fictional content in examples and tests.
