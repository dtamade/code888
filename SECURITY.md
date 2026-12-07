# Security Policy

## Supported versions

| Version | Security fixes |
|---|---|
| 0.2.x | yes |
| 0.1.x | EOL at 0.2.0 release |

## Reporting a vulnerability

Report privately to the repository owner (security review role in
`docs/plans/RELEASE-0.2.0.md`). Do not open a public issue for an exploitable
finding. Include affected version (`code888 version --format json`), platform,
reproduction steps, and impact. Acknowledgment target: 3 business days.

## Threat model (0.2.0)

In scope:

- Local CLI/TUI user on a single machine.
- Daemon bound to loopback/UDS only.
- Provider/MCP/LSP outbound HTTP(S) and stdio.
- Workspace tools (`read_file`, `write_file`, `exec`, `grep`, `git`, worktree)
  under the permission profile.
- Session/config files under `~/.code888`.
- Release artifact supply chain (tar.gz/checksums/signature/SBOM).

Out of scope for 0.2.0:

- Public internet inbound, non-loopback plaintext LAN, multi-tenant isolation.
- Remote/mobile clients, TLS termination, hub/codelink relay.
- Enterprise MDM/tenant policy.
- macOS/Windows OS sandbox equivalence.

## Security defaults

- Daemon binds `127.0.0.1` or UDS. Non-loopback binds are refused in 0.2.0;
  TLS/remote are 0.3 work.
- `server.auth` is `0600`; token comparison is constant-time; permissions looser
  than `0600` refuse startup.
- `session/create` root must be under `--allowed-root`; remote clients cannot
  request `full-access` / `sandbox=none`.
- `file://` injection resolves real paths, rejects `..`/symlink escapes, and
  caps reads.
- Exec allowlist checks argument paths where applicable; child environment is
  scrubbed; workspace sandbox fails closed when bwrap/Landlock is unavailable.
- Session events use a single writer/file lock; sessions/meta/journal are `0600`
  under a `0700` home.
- `approval/request` + `approval/decide` gate write/exec; timeout and disconnect
  fail closed.
- Provider keys come from env or `provider.key_file` (`0600`), never project
  layer. `export` redacts by default; `--raw` is explicit.
- Release artifacts ship with SHA256SUMS (outer + in-package), minisign
  signature, SBOM, and a sanitized `build-info.json`.

## Secret handling

- Do not commit API keys, tokens, private keys, or `server.auth`.
- Use `provider.key_file` or environment variables; never paste keys into
  prompts or session exports.
- `doctor --bundle` redacts known secret shapes; review before attaching to an
  issue.
- If a key leaks, rotate it at the provider and replace `server.auth` / key file.

## Dependency and release security

- `nextpas.core` is consumed via facades; core changes follow AGENTS.md §7
  (isolated worktree, upstream merge, symbol registration).
- Release builds are pinned to `NEXTPAS_CORE.rev` and FPC 3.3.1.
- `check-licenses` verifies the core MIT text and third-party notices.
- SBOM is CycloneDX JSON; signatures are minisign by default (LR-00 decision).
