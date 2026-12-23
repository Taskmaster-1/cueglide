# Natural commands and repeated controls

Cueglide can match the following requests directly against visible controls. It checks the current state before a checkbox change and reads back the result. It asks first when it had to work out what you mean, and before risky steps.

| Try saying | What happens |
| --- | --- |
| “Help me turn on the spelling option” | Matches a checkbox named Spelling. |
| “Can you make sure spell check is enabled?” | Uses the current state and leaves an enabled checkbox alone. |
| “Turn spelling off” | Finds the checkbox and turns it off. |
| “Show me how to turn on Spelling” | Highlights Spelling. A guidance request never toggles the setting. |
| “Click the second Options button” | Orders matching buttons by visual row, then from left to right. |
| “Click Options on the right” | Selects the rightmost visible match. |
| “Focus the last Search field” | Moves to the last of the matching fields. |
| “Find hotels in Paris” | Keeps “hotels in Paris” together unless Paris matches a Mac app. |
| “Find errors in this paragraph” | Previews corrections to selected text or a verified recent edit. |
| “Make this a bar chart and move the legend below” | Asks the local planner to find the relevant controls. Success depends on which controls the application exposes. |

The checker accepts a small set of equivalents for spelling, autocorrection and dark mode. Literal labels take priority. It also accepts the transliterated endings “on karo”, “off karo” and “band karo” on named checkboxes. Speech recognition remains English and may mistranscribe these phrases.

For repeated labels, use first through tenth, last, leftmost, rightmost, topmost or bottommost. If Cueglide asks, it shows the actual label and the positional phrase. A tie, a replaced target or changed positions during review stops the action. A label chosen by the language model is treated literally. Only an explicit named request can select by position. This feature uses macOS Accessibility and requires no image capture.

If a phrase ending in “in …” really names an app, Cueglide checks the app catalog and asks before opening it. Say “Open Maps and search for hotels in Paris” to explicitly separate the app and query.

Run `scripts/check` for simulated controls, reordered targets, stale reviews, alternate phrasings and app-name disambiguation.
