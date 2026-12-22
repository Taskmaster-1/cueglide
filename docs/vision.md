# Point to a label

Say **“Point to…”** or **“Where is…”** to highlight a named control in the active window through macOS Accessibility. If a name appears more than once, describe its position.

| Say | What Cueglide looks for |
| --- | --- |
| “Where is the second Save button?” | The second Save button in reading order, from left to right across each row and then down. |
| “Point to the rightmost Save” | The Save control whose center is farthest to the right. |
| “Point to Save above Cancel” | The closest Save above a unique Cancel in the same column. |
| “Point to Save to the left of Cancel” | The closest Save to the left of a unique Cancel in the same row. |
| “Point to Save near my cursor” | The Save control closest to the pointer when lookup starts, within 180 screen points. |

A complete label takes priority. For example, “Last Name” matches a field with that label before interpreting “last” as a position. Ordinals run from first through tenth and include last. Near ties, missing anchors, indistinguishable positions and unqualified duplicates stop lookup. The outline lets clicks through and disappears if the target moves.

For text drawn on screen, say **“Look on screen for Continue below Project Atlas”**. This requires Screen Recording access and a separate confirmation for each image. The same positions work with complete English text lines. Omit control types such as “button” unless they are part of the printed text. Move the pointer into the active window before asking for a nearby label. Cueglide remembers the position while you confirm.

Visual lookup processes one image of the active window locally with Apple Vision. It never clicks, saves the image or sends recognized text to the planner. Moving content can make the highlight stale. Try again once the view settles.

Run `scripts/test-desktop --vision` to check resolution rules and OCR using a generated image, then verify capture or permission handling in a temporary app.
