# Troubleshooting

## `code888 doctor` shows a config error

A broken `~/.code888/config.toml` is reported by `doctor`; `--help` and
`version` still work. Fix the TOML, or move the file aside and re-run.

## Provider fails immediately

- `error: ... requires CODE888_..._API_KEY`: set the key or use
  `provider.key_file` (mode 0600).
- `provider mismatch`: the session recorded a different provider. Start a new
  session with `-s <new-id>` or use the recorded provider.
- Network errors include the endpoint in the TUI failure line; check
  `provider.base_url` and the key file.

## Writes/exec are denied

Set `permission.profile = "workspace"` in the **user** config
(`~/.code888/config.toml`). Project-layer `permission.profile` is refused.
`tools.exec_allowlist` defaults to empty, which denies Exec.

## Daemon problems

```bash
code888 daemon status
code888 doctor --format json
```

- Non-loopback binds are refused by design in 0.2.0.
- `server.auth` must be `0600`; loosen permissions cause startup refusal.
- Use `--uds <path>` with a `0700` parent directory for local control.

## TUI says `[failed]`

Exit and run:

```bash
code888 session verify --session <id>
code888 session recover --session <id>
```

The TUI failure line names the session load error; `verify` gives the
per-facet detail.

## Where are the logs?

Sessions live under `~/.code888/sessions/<workspace-key>/<id>/`:
`events.jsonl`, `meta.json`, `.run/journal.jsonl`, `.replay/`, `.audit/`.
Crash dumps, when produced, are under `~/.code888/crashes/`.

## Report a bug

Include `code888 version --format json`, platform, the failing command, and a
redacted `session export`. Security issues follow `SECURITY.md`.
