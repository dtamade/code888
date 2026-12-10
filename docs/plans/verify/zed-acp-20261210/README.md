# I01a real-client evidence — Zed 1.32.0 handshake, prompt, permission, write

- date: 2026-12-10 21:10–21:13 (+0800)
- binary: `build/bin/code888 acp` at `35223254` + I01a-b slice
- client: Zed 1.32.0 (`/home/dtamade/.local/bin/zed`), ACP over stdio
- isolation: `--user-data-dir=<scratch>/zed-iso/data99` + `XDG_CONFIG_HOME=<scratch>/zed-iso/config`
  on a private `Xvfb :99` (the shared `:1` desktop had overlapping windows).
  **The user's global `~/.config/zed/settings.json` and running Zed instance were not modified.**

## Setup (isolated)

Zed's `--user-data-dir` config lives at `<data>/config/settings.json` (this was the
missing piece during the first probes; `$XDG_CONFIG_HOME/zed/settings.json` is not read
when `--user-data-dir` is set). Entry:

```json
"agent_servers": {
  "code888": {
    "type": "custom",
    "command": "/home/dtamade/projects/code888/build/bin/code888",
    "args": ["acp"],
    "env": {
      "HOME": "<scratch>/zed-iso/home",
      "CODE888_HOME": "<scratch>/zed-iso/home/.code888",
      "CODE888_ACP_PROVIDER": "replay",
      "CODE888_REPLAY_FIXTURE": "<scratch>/zed-iso/zed-acp-seq.json"
    }
  }
}
```

Isolated `CODE888_HOME/config.toml`:

```toml
model = "fake-model"
permission.profile = "workspace"
permission.rules = ["confirm WriteFile \"zed-approved.txt\""]
```

Replay fixture: response 1 = text delta + `WriteFile` tool_use (`zed-approved.txt`,
content `zed-write-ok`) + `message_end(tool_calls)`; response 2 = `done` + stop.

## Observed

1. `+` → External Agents → `code888` created a thread; Zed spawned
   `build/bin/code888 acp` (PID observed) and our host created session
   `acp-01a26015a25179df9e144ecbfcfff5c0` under the isolated `CODE888_HOME`.
   Screenshot: `01-thread-created.png`.
2. Prompt `write it` → Zed showed the approval card
   “WriteFile: permission policy requires confirmation” with
   **Allow once / Always allow / Reject** — driven by our
   `session/request_permission` request. Screenshot: `02-permission-request.png`.
3. Click **Allow once** → assistant text `done`, project panel shows
   `zed-approved.txt`; on disk:
   `12 bytes`, content `zed-write-ok` (2026-12-10 21:13).
   Screenshot: `03-approved-and-written.png`.
4. Session events excerpt: `session-events-excerpt.jsonl` (tool_use/tool_result,
   usage, turn tail). Screenshots are cropped to the agent thread + project
   panel; the settings pane (scratch paths) was excluded.

## Not exercised here (honest)

- Zed UI **cancel** button and **thread restore/resume**: covered at the wire level by
  `make check-acp` (delayed-turn cancel → `stopReason:"cancelled"`; `session/load`).
  A dedicated Zed cancel/restore capture remains a follow-up.
- Tool-call lifecycle cards (`tool_call` / `tool_call_update` session updates) are not
  emitted yet; only the permission request carries `toolCall`. Editors still render the
  approval card and final text, but not a in-progress tool list.
