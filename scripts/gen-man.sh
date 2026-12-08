#!/usr/bin/env sh
# gen-man.sh — 生成发布用 man page（LR-12）。
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
BIN="${1:-$ROOT/build/dist/code888}"
OUT="${2:-$ROOT/build/dist/man/code888.1}"
[ -x "$BIN" ] || { echo "FAIL: binary missing: $BIN" >&2; exit 1; }
ver=$("$BIN" version | sed 's/^code888 //')
mkdir -p "$(dirname "$OUT")"
cat > "$OUT" <<EOF
.TH CODE888 1 "2026-12-07" "code888 $ver" "User Commands"
.SH NAME
code888 \- local-first AI coding agent runtime
.SH SYNOPSIS
.B code888
[\fIsession-flags\fR] \fIcommand\fR [\fIoptions\fR]
.SH DESCRIPTION
code888 runs a local AI coding agent with a terminal UI, a CLI, and a
loopback/UDS daemon. Sessions are append-only JSONL under
\fB~/.code888/sessions\fR and can be verified/replayed offline.
.SH COMMANDS
.TP
.B version
Print version and build identity. Use \fB--format json\fR for machine output.
.TP
.B analyze \fIprompt\fR
Run one analysis turn. \fB--provider\fR selects the model provider.
.TP
.B tui
Run the interactive TUI.
.TP
.B doctor
Environment self-check. Use \fB--format json\fR.
.TP
.B session list|state|verify|replay|export|rewind|recover
Inspect and maintain sessions.
.TP
.B server daemon [--uds PATH]
Run the local daemon. 0.3.0 binds loopback/UDS by default; remote requires explicit TLS + pairing.
.TP
.B completion bash|zsh
Print shell completion.
.SH OPTIONS
.TP
.B --config PATH
Load an explicit config file.
.TP
.B --format plain|json|jsonl
Output format for commands that support it.
.TP
.B --provider NAME
Model provider (fake|anthropic|openai|openai_compat|openai_responses|replay).
.SH FILES
.TP
.I ~/.code888/config.toml
User configuration.
.TP
.I ~/.code888/sessions/
Session data.
.TP
.I ~/.code888/server.auth
Daemon bearer token (0600).
.SH SECURITY
0.3.0 binds loopback/UDS by default; non-loopback binds require explicit TLS + pairing. See
\fBSECURITY.md\fR and \fBdocs/privacy.md\fR in the distribution.
.SH SEE ALSO
.BR code888 (1),
.I docs/user-guide.md
EOF
echo "PASS: man -> $OUT"
