# Quickstart (10 minutes)

## 1. Verify the binary

```bash
code888 version
code888 version --format json
code888 doctor --format json
```

## 2. First fake turn (no network/key)

```bash
code888 analyze "hello"
```

The default provider is `fake` until a real provider key/config exists. Use
`--provider fake` to force it.

## 3. First-run wizard / provider login

```bash
code888 init                         # detect host, choose provider/model/profile,
                                     # atomically write ~/.code888/config.toml, fake smoke
code888 login openai                 # hidden TTY input; key never enters argv
code888 auth status --format json    # source/healthy/scopes/expires_at, no secret
code888 analyze --provider openai_compat "hello"
```

`login` writes the key to the OS keyring, or to a 0600 file under
`~/.code888/secrets/` when no keyring is available. Automation can pipe the
key via `--api-key-stdin`; `CODE888_SECRETS_BACKEND=file` forces the file
backend. `logout openai` deletes the local credential; `auth migrate-keyring`
moves file fallback secrets into the keyring.

Environment variables and `provider.key_file` remain supported and take
precedence over login storage:

```toml
# ~/.code888/config.toml
provider.model = "gpt-4o-mini"
provider.key_file = "/home/you/.code888/openai.key"   # chmod 600
permission.profile = "workspace"
```

```bash
chmod 600 ~/.code888/openai.key
printf '%s' 'sk-...' > ~/.code888/openai.key
code888 analyze --provider openai_compat "hello"
```

`provider.key_file` must be `0600`; the project layer cannot set
`provider.key_file` or `provider.base_url`.

## 4. First agent edit in the TUI

```bash
code888 tui
```

- `Alt+PgUp/PgDn` focuses the file pane; `Enter` opens a file.
- Edit and `Ctrl+S` to save.
- `/palette` opens the command palette in any terminal.
- Ask the agent to change the file; a diff review panel appears. Use the
  review keys shown in the panel to accept/reject hunks.
- If writes are denied, set `permission.profile = "workspace"` in the **user**
  config (project-layer `permission.profile` is refused).

The TUI asks `y/N` once when a trust profile is configured; answering `N` falls
back to read-only for that run.

## 5. Verify the session

```bash
code888 session list
code888 session verify --session <id>
code888 session replay <id> --verify
```

`session verify` checks events/meta/index/flightrec/journal/tool-ledger;
`session replay --verify` re-folds the recorded model stream offline.

## Need help?

- `code888 --help`
- `code888 doctor`
- `docs/user/troubleshooting.md`
