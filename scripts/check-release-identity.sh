#!/usr/bin/env sh
# check-release-identity.sh — 二进制构建身份与 git/core/FPC 单源一致。
#
# 用法: sh scripts/check-release-identity.sh [--bin <path>] [--release]
#   缺省 bin=build/bin/code888（开发二进制；只做身份一致性，不要求 strip）
#   --release: 额外要求 build/dist 路径、非 debug_info、干净树、通道 rc/stable。
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
BIN="$ROOT/build/bin/code888"
RELEASE=0
while [ "$#" -gt 0 ]; do
  case "$1" in
    --bin) shift; BIN="${1:-}";;
    --bin=*) BIN="${1#--bin=}";;
    --release) RELEASE=1;;
    *) echo "check-release-identity: unknown arg: $1" >&2; exit 2;;
  esac
  shift
done
[ -x "$BIN" ] || { echo "FAIL: binary missing/not executable: $BIN" >&2; exit 1; }

json=$("$BIN" version --format json 2>/dev/null) || {
  echo "FAIL: $BIN version --format json failed" >&2; exit 1;
}

python3 - "$ROOT" "$BIN" "$json" "$RELEASE" <<'PY'
import json, re, subprocess, sys, pathlib
root, bin_path, raw, release = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4] == "1"
try:
    j = json.loads(raw)
except Exception as e:
    print(f"FAIL: version json parse: {e}")
    sys.exit(1)
fail = []
def need(k, v):
    if j.get(k) != v:
        fail.append(f"{k}: got {j.get(k)!r}, want {v!r}")
def git(*args):
    return subprocess.check_output(["git", "-C", root, *args], text=True).strip()
try:
    head = git("rev-parse", "HEAD")
except Exception as e:
    print(f"FAIL: git HEAD: {e}")
    sys.exit(1)
need("commit", head)
need("version", re.search(r"CODE888_VERSION = '([^']+)'", (pathlib.Path(root)/"src"/"code888.version.pas").read_text()).group(1))
try:
    fpc = subprocess.check_output(["fpc", "-iV"], text=True).strip()
    need("fpc", fpc)
except Exception:
    fail.append("fpc: cannot read fpc -iV")
core_rev = None
try:
    core = subprocess.check_output(["sh", str(pathlib.Path(root)/"scripts"/"core-resolve.sh")], text=True).strip()
    if core:
        core_rev = subprocess.check_output(["git", "-C", core, "rev-parse", "HEAD"], text=True).strip()
except Exception:
    pass
core_head = pathlib.Path(root)/"build"/"core-head.txt"
if core_rev is None and core_head.exists():
    m = re.search(r"^core_rev=([0-9a-f]+)$", core_head.read_text(), re.M)
    if m:
        core_rev = m.group(1)
if core_rev is None:
    rev_file = pathlib.Path(root)/"NEXTPAS_CORE.rev"
    if rev_file.exists():
        m = re.search(r"^rev=([0-9a-f]{40})$", rev_file.read_text(), re.M)
        if m:
            core_rev = m.group(1)
if core_rev:
    need("core_rev", core_rev)
else:
    fail.append("core_rev: cannot resolve core checkout/record")
if j.get("channel") not in ("dev", "rc", "stable"):
    fail.append(f"channel: got {j.get('channel')!r}")
if not isinstance(j.get("dirty"), bool):
    fail.append("dirty: not bool")
if release:
    if "/dist/" not in bin_path.replace("\\", "/"):
        fail.append("release binary must live under build/dist")
    dirty = git("status", "--porcelain")
    if dirty:
        fail.append("release build requires a clean git tree")
    if j.get("channel") not in ("rc", "stable"):
        fail.append("release build requires channel rc|stable")
    out = subprocess.run(["file", bin_path], capture_output=True, text=True).stdout
    if "debug_info" in out or "not stripped" in out:
        fail.append("release binary still has debug_info/not stripped")
if fail:
    print("FAIL: check-release-identity")
    for f in fail:
        print("  -", f)
    sys.exit(1)
print(f"PASS: check-release-identity ({j['version']} {j['channel']} {j['commit_short']} core {j['core_short']} fpc {j['fpc']})")
PY
