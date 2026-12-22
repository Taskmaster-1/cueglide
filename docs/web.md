# Filling an empty web field

Focus an empty web input or textarea and say **“Fill field with Friday at four.”** Check the proposed text and the field, then confirm. Words after “with” are literal, even if they sound like commands. This uses one macOS Accessibility value change. It sends no keyboard events and needs no browser extension, clipboard or network access.

Use **“Type Friday at four”** for a selection, for text at the caret, or for controls that require individual keystrokes. Both paths accept one printable line of up to 1,800 UTF-16 code units. Neither path presses Return.

After confirmation, direct fill allows 100 ms for pending browser accessibility changes, then checks the field, focus, protection, selection and empty value again. It verifies the complete result and never retries a write. This check cannot be atomic with a web page update. Leave the field alone during fill, and check the result if the site modifies input, changes focus or reports an error. Some sites save or submit automatically on any field change.

Run `scripts/test-browser` after building the app. The offline tests verify one input change with zero keys, exact Unicode, literal command words, occupied and protected fields, and changes to focus or contents during review. Timings measure confirmation through verification, excluding speech recognition and human review.
