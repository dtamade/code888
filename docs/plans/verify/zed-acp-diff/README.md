# ACP applied diff — real Zed evidence

- Time: 2026-12-11 06:44–06:56 (+0800); baseline `57587aa6` plus R24 changes.
- Zed 1.32.0, actual `build/bin/code888 acp`, replay provider and production tools.
- Private Xvfb `:107`; user data and fixture config under ignored `build/zed-acp-r24/`.
  Inherited HOME/config/cache/toolchain defaults. Global Zed settings and other processes unchanged.
- Replay inputs: `replay-fixture.json`. Session-owned results: `tool-events.jsonl`.

## Write and delete interaction

1. New external code888 thread, type `show write and delete diff`, submit.
2. Click **Allow once** for WriteFile (`01-permission.png`).
3. Zed renders red `before zed` and green `after zed`, plus a red deleted
   `remove this` line in ApplyPatch (`02-applied-diffs.png`).
4. Actual disk: `change.txt` = `after zed\n`, `remove.txt` absent. Operation
   metadata and images in committed tool events match these operations.

## Cancellation exposed a follow-up defect

A separate `code888-cancel` external agent uses fake provider with 3000 ms delay.
Submit `cancel slow turn`, click the square stop button (`03-before-cancel.png`
→ `04-cancelled.png`). Persisted state is Cancelled (`cancel-events.jsonl`).
Submit `continue after cancellation`: Zed accepts a second bubble but no assistant
text appears (`05-followup-missing.png`), and no second user event is persisted.
Host Prompt consumes the previous CancelEvent at next admission and returns early.
This is tracked as **I01a-f**, with a real permission-barrier CLI regression first.

Cross-process Zed history restoration is still unverified. Restart reopened an
empty external thread; the existing fresh-process wire load/resume gates validate
runtime restoration and successful prompting. They do not prove UI history replay.
Client-specific `_meta` labels are not asserted; standard diff text was observed.
