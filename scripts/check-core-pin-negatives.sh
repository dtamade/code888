#!/usr/bin/env sh
# 全量须经顶层：make FULL=1 <target>；禁直跑全量（资源节流）。
# pin 反例门（check-core-pin.sh 的可执行反例覆盖；见 NEXTPAS_CORE.pin）：
# valid pin 须 PASS；missing / malformed / drifted 三探针须 fail-closed（exit 非零）。
# 探针自建暂存仅删自身产物（禁 destructive git：不碰 core 工作树内容，只读 rev-parse）。
# 暂存尊重 TMPDIR（共享 /tmp 满时仍可跑）；用法: sh scripts/check-core-pin-negatives.sh [nextpas-core-root]
set -u

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
PIN_SCRIPT="$ROOT/scripts/check-core-pin.sh"
CORE="${1:-${NEXTPAS_CORE:-$ROOT/../nextPas/core}}"
fail=0

say() { printf '%s\n' "$*"; }
bad() { printf 'FAIL: %s\n' "$*"; fail=1; }

[ -x "$PIN_SCRIPT" ] || { bad "pin script missing: $PIN_SCRIPT"; echo "check-core-negatives: FAILED"; exit 1; }

# 1. valid pin 须 PASS
if out=$(sh "$PIN_SCRIPT" "$CORE" 2>&1); then
  say "ok: valid pin PASS"
else
  bad "valid pin should PASS (rc=$?)"; printf '%s\n' "$out" | head -5
fi

# 探针布局：check-core-pin.sh 以自身路径推导 ROOT，故拷贝脚本到假根下再跑
run_probe() {
  name="$1"
  D=$(mktemp -d "${TMPDIR:-/tmp}/pin-neg-XXXXXX") || { bad "probe $name: mktemp failed"; return; }
  mkdir -p "$D/root/scripts"
  cp "$PIN_SCRIPT" "$D/root/scripts/" || { bad "probe $name: cp failed"; rm -rf "$D"; return; }
  case "$name" in
    missing) : ;;
    malformed) printf 'garbage line\n' > "$D/root/NEXTPAS_CORE.pin" ;;
    drifted)
      printf 'origin=https://github.com/dtamade/nextPas.git\nrev=0000000000000000000000000000000000000000\ndate=2026-09-24\n' > "$D/root/NEXTPAS_CORE.pin" ;;
  esac
  if out=$(cd "$D/root" && sh scripts/check-core-pin.sh "$CORE" 2>&1); then
    bad "probe $name should fail closed (rc=0)"; printf '%s\n' "$out" | head -3
  else
    say "ok: probe $name fail-closed"
  fi
  rm -rf "$D"
}

run_probe missing
run_probe malformed
run_probe drifted

if [ "$fail" -ne 0 ]; then
  echo "check-core-negatives: FAILED"
  exit 1
fi
echo "check-core-negatives: PASS (valid + missing/malformed/drifted)"
