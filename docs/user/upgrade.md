# Upgrade 0.2.0 → 0.3.0（开发线）

> 0.3.0 尚未发布；以下为发布后的迁移路径。0.3.0 目前没有破坏性变更。

## Package upgrade

```bash
install.sh --from code888-0.3.0.tar.gz --prefix "$HOME/.local" --pubkey code888.pub
code888 version
```

Upgrading keeps `~/.code888/config.toml`, sessions and credentials.

## Migration checks

```bash
code888 config migrate --dry-run
code888 config migrate --write
code888 session migrate --session <id>
code888 session migrate --session <id> --write
code888 doctor --format json
code888 session verify --session <id>
```

### Session retention (0.3.0)

0.2.0 sessions are readable and can be removed with the 0.3.0 commands:

```bash
code888 session gc --dry-run --older-than 30d   # preview only, zero writes
code888 session gc --older-than 30d --yes       # delete inactive old sessions
code888 session delete <id> --yes               # delete one inactive session
```

Active sessions (live `.session.lock` lease) and sessions with unknown age are
never deleted; destructive calls require `--yes`. A 0600 audit log is written to
`~/.code888/sessions/gc-audit.jsonl`.

0.2.0 会话/配置可读；`session_format=1` 继续；未来格式拒绝。
`permission.profile` 继续有效并映射到 0.3.0 权限模式。
0.3.0 的远程/TLS/配对为显式开启；默认仍只绑 loopback/UDS。

## Rollback

0.3.0 未改变 0.2.0 会话格式；回滚用 0.2.0 包重装。若已使用 0.3.0 新事件，
旧版本可能忽略未知事件；先备份 `~/.code888`。

---

# Upgrade 0.1.0 → 0.2.0（历史）

> 0.2.0 已发布（tag `v0.2.0`）；保留本节追溯。

0.2.0 is a **Local GA** release. Back up `~/.code888` before upgrading.

## Package upgrade

```bash
install.sh --from code888-0.2.0.tar.gz --prefix "$HOME/.local" --pubkey code888.pub
code888 version
```

Upgrading keeps `~/.code888/config.toml`, sessions and credentials.

## Migration checks

```bash
code888 config migrate --dry-run     # report schema_version and unknown keys
code888 config migrate --write       # add schema_version = 1 (writes a .bak)
code888 session migrate --session <id>          # dry-run legacy session meta
code888 session migrate --session <id> --write  # add session_format = 1
code888 doctor --format json
code888 session verify --session cli-analyze
```

0.2.0 refuses a future `session_format`; there is no silent downgrade.

- Config files without `schema_version` are treated as version 1.
  `config migrate --write` adds `schema_version = 1` and keeps a 0600 `.bak`.
- `permission.profile` missing from user config now behaves as `read-only`
  from 0.2.0. Write an explicit value (`workspace` or `full-access`) in the
  **user** config.
- Unknown config keys are counted by `config migrate`; `strict` validation
  fails them in CI.
- Session meta gains `session_format=1`; future formats are refused.
- Non-loopback daemon binds are refused. Remote/TLS/mobile are 0.3 work.
- `?auth_token=` query tokens are disabled; use `Authorization: Bearer`.
- Remote client requests cannot widen `root`/`profile`/`sandbox`; use
  `--allowed-root` on the daemon.

## Rollback

0.2.0 writes `session_format=1`. 0.1.0 may not read new sessions; export or back
up before rolling back. Reinstall the previous package with `install.sh --from`.
