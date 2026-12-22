# Planning during speech

When the floating button is listening, stable partial phrases can prepare local work. An app name warms the installed-path cache. A rewrite warms the editor. A longer “help me” goal can start one on-device decision using visible controls after 160 ms without a replacement hint. A changing request cancels obsolete work. No partial can send a click, enter text, authorize capture or confirm an action. With [screen control](screen.md) on, goals go to the model that sees the screen, so no on-device decision starts early.

While a goal changes, the helper can reuse control labels and identities in the same window for up to 750 ms. It subscribes to Accessibility notifications for focus, layout, movement, titles, resizing and destruction where available. An event invalidates the cached tree. Each preview reranks controls for the new words and rereads focus and state. A missing notification can make a preview obsolete, so the helper discards the cache when the final phrase arrives and never uses cached controls to dispatch actions.

The final transcript still goes through the full command parser. To reuse a proposal the text must match, the active window must be identical, and a fresh scan must have the same ordered control identities and properties. A proposal expires after two seconds and can be consumed once. Failed or stale predictions fall back to normal planning. Later actions and reviews use the usual checks. The helper keeps no completed model transcripts between requests.

## Measure the first proposal

On a development Mac with Apple Intelligence and Accessibility enabled, run `scripts/build-app` and `scripts/test-desktop --preview`. The fixture takes focus for six trials. It waits 850 ms in each trial, providing a matching partial at the beginning of three trials. It measures from the final text to the first correct proposal and approves nothing. This measures overlap with a simulated pause, excluding speech recognition, human approval and execution. Actual benefit depends on partial stability and hardware. Run `scripts/check` for deterministic cancellation, stale identity, changed state and single-use tests.
