# Upgrade 0.1.0 → 0.2.0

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
