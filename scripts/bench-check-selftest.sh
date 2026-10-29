#!/usr/bin/env sh
# T-17 负向红证（§G6.2 第 5 条）：每条门限都必须能红。
#
# 1) 逐条合成：把该条目推到阈值外侧 1%（max 超上限 / min 破下限），断言 rc=1；
#    再给一个阈值内侧 50% 的值，断言 rc=0（无假红）。
# 2) 真退化注入：跑真实 bench（BENCH_INJECT_DEGRADE=3 仅缩放 bench_stats.inc 的
#    输出统计，不触碰被测逻辑），断言管道 rc=1；不注入时 rc=0。
#
# 用法：sh scripts/bench-check-selftest.sh [--skip-live]
set -u

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
BC="$ROOT/scripts/bench-check.sh"
[ -f "$BC" ] || { echo "bench-check-selftest: missing $BC" >&2; exit 2; }

DUMP=$(mktemp) || exit 2
LIST=$(mktemp) || exit 2
trap 'rm -f "$DUMP" "$LIST"' EXIT INT TERM HUP
sh "$BC" --dump-gates > "$DUMP" || { echo "bench-check-selftest: dump-gates failed" >&2; exit 2; }

awk -F'|' '!/^CAL_/ && !/^#/ && $1 != "name" && NF >= 10 { print $1, $2, $3, $4 }' "$DUMP" > "$LIST"
TOTAL=$(wc -l < "$LIST" | tr -d ' ')
[ "$TOTAL" -gt 0 ] || { echo "bench-check-selftest: empty gate table" >&2; exit 2; }
echo "selftest: $TOTAL gates"

fail=0
n=0

while IFS=' ' read -r name kind thr cls; do
  n=$((n + 1))
  if [ "$kind" = "min" ]; then
    bad=$(awk "BEGIN{printf \"%.6f\", $thr * 0.99}")
    good=$(awk "BEGIN{printf \"%.6f\", $thr * 1.50}")
  else
    bad=$(awk "BEGIN{printf \"%.6f\", $thr * 1.01}")
    good=$(awk "BEGIN{printf \"%.6f\", $thr * 0.50}")
  fi
  line="BENCHSTAT $name median_us=$bad p95_us=$bad p99_us=$bad mean_us=$bad samples=10 iters=1"
  out=$(printf '%s\n' "$line" | sh "$BC" 2>&1)
  rc=$?
  if [ "$rc" -ne 1 ]; then
    echo "  FAIL-TEETH $name (rc=$rc, want 1)" >&2
    fail=1
  elif ! printf '%s\n' "$out" | grep -q "FAIL"; then
    echo "  FAIL-TEETH $name (no FAIL status)" >&2
    fail=1
  fi

  line="BENCHSTAT $name median_us=$good p95_us=$good p99_us=$good mean_us=$good samples=10 iters=1"
  out=$(printf '%s\n' "$line" | sh "$BC" 2>&1)
  rc=$?
  if [ "$rc" -ne 0 ]; then
    echo "  FAIL-FALSE-RED $name (rc=$rc, want 0)" >&2
    fail=1
  fi
done < "$LIST"

# 未登记行必须红：严格单源。
out=$(printf 'BENCHSTAT tui.NoSuchMetric median_us=1.0 p95_us=1.0 p99_us=1.0 mean_us=1.0 samples=10 iters=1\n' | sh "$BC" 2>&1)
rc=$?
if [ "$rc" -ne 1 ] || ! printf '%s\n' "$out" | grep -q 'UNREGISTERED'; then
  echo "  FAIL-UNREGISTERED (rc=$rc, want 1 + UNREGISTERED)" >&2
  fail=1
fi

# 只有均值行（旧 bench 未接 BENCHSTAT）必须红，禁止静默退化为均值门。
out=$(printf 'runtime.Legacy 10 iters 12.500 us/op 80.000 Kops/s 0.000 stddev\n' | sh "$BC" 2>&1)
rc=$?
if [ "$rc" -ne 1 ] || ! printf '%s\n' "$out" | grep -q 'UNREGISTERED'; then
  echo "  FAIL-MEAN-ONLY (rc=$rc, want 1 + UNREGISTERED)" >&2
  fail=1
fi

# 真退化注入（端到端：真 bench → bench_stats.inc → bench-check）。
if [ "${1:-}" != "--skip-live" ]; then
  BIN="$ROOT/build/bin/bench_reactor"
  if [ ! -x "$BIN" ]; then
    echo "selftest: building bench_reactor" >&2
    make -C "$ROOT" bench-reactor-bin >/dev/null || { echo "selftest: build failed" >&2; exit 2; }
  fi
  out=$(BENCH_MIN_MS=300 BENCH_FAST=1 "$BIN" 2>/dev/null | sh "$BC" 2>&1)
  rc=$?
  if [ "$rc" -ne 0 ]; then
    echo "  FAIL-LIVE-GREEN (rc=$rc, want 0)" >&2
    printf '%s\n' "$out" | tail -5 >&2
    fail=1
  fi
  out=$(BENCH_MIN_MS=300 BENCH_FAST=1 BENCH_INJECT_DEGRADE=3 "$BIN" 2>/dev/null | sh "$BC" 2>&1)
  rc=$?
  if [ "$rc" -ne 1 ]; then
    echo "  FAIL-LIVE-INJECT (rc=$rc, want 1)" >&2
    fail=1
  fi
fi

if [ "$fail" -ne 0 ]; then
  echo "bench-check-selftest: FAILED"
  exit 1
fi
echo "bench-check-selftest: PASS ($TOTAL gates, teeth + false-red + unregistered + mean-only + live inject)"
exit 0
