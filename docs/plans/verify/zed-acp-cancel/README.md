# Zed cancellation followed by a new prompt

- 2026-12-11 07:07–07:08 (+0800), Zed 1.32.0, real code888 ACP host with R25 changes.
- Same private Xvfb :107 and ignored project build user-data-dir as R24.
  HOME/config/cache/toolchain defaults inherited; user global settings unchanged.
- External code888-cancel agent uses fake provider with 3000 ms delay, no public LLM.
- Type `cancel corrected slow turn`, submit, click square stop (`01-active.png`).
- Type `continue corrected turn` in the same thread, submit. Zed renders `fake-reply`
  (`02-continued.png`). `events.jsonl` records Cancelled then a second user,
  a new Preparing/Inferring cycle, assistant reply and Idle.
- R24 captured the same interaction losing its next turn; this run confirms it
  now executes and renders. Cross-process UI history restoration remains unverified.
- The assistant event carries cancelled=true while the final state is Idle; its
  provider/runtime flag origin is a separate observation to diagnose after V02.
