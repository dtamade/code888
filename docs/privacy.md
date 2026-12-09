# Privacy

code888 is local-first. It does not send telemetry, analytics, or usage data to
the project. Network traffic happens only for the providers, MCP servers, LSP
servers, and update checks that you configure.

## What stays local

- Sessions: `~/.code888/sessions/<workspace-key>/<id>/` (`events.jsonl`,
  `meta.json`, `index`, `.run/journal.jsonl`, `.replay/`, `.audit/`).
- Config and credentials: `~/.code888/config.toml`, `provider.key_file`,
  `server.auth`.
- Crash dumps and doctor bundles (redacted, `0600` where applicable).
- Workspace files and tool outputs.

## What leaves the machine

- Prompt/messages/tool schemas sent to the **provider you configured**.
- MCP/LSP/HTTP requests to the **servers you configured**.
- Update-check (D03, 0.3.0) requests the configured update feed; it sends no
  session content.
- Nothing else by default. There is no project-operated telemetry endpoint.

## Export and sharing

- `code888 export --session <id>` redacts known secret shapes by default.
- `--raw` disables redaction and may include prompts, keys, tokens, file
  contents, and tool output. Treat `--raw` exports as secrets.
- `--share-link` is refused; no hosted share is created in 0.2.0.

## Retention

- Sessions remain until you delete them (`session delete`/`session gc` or the
  TUI picker). GC never deletes a session held by a live process (active lease),
  and destructive calls require `--yes`; `--dry-run` writes nothing.
- Delete/GC actions are audited in `~/.code888/sessions/gc-audit.jsonl` (mode
  0600) with timestamp, session id, byte count, reason, and result.
- `doctor --bundle` creates a temporary archive; delete it after use.
- Uninstalling code888 keeps `~/.code888`; remove it manually to erase user data.

## Contact

Privacy questions follow the security reporting path in `SECURITY.md`.
