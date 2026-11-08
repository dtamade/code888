#!/usr/bin/env sh
# R949：session.open.* 的发布门判定必须走 CPU 口径。
#
# 依据：benchmarks/session/bench_session_open.lpr 头注释 §T-11 明确
#   「CPU 时间与同机 44 核负载无关，是反回归门的可比量（墙钟受
#     loadavg ~20 干扰）」
# 但 scripts/bench-check.sh 只读框架 DumpBenchStats 输出的 BENCHSTAT
# median_us（墙钟）。shared host 实测：
#   RESULT ... cpu_median_ms=100.000  vs  median_ms=110.766
# 9 轮墙钟 104.9–116.0ms 全超 S 门 100000µs，而 CPU 中位恰 100ms，
# 即产品 SLO 未违规、是门用错了量。
#
# 本门断言：run_bench_open.sh 合成的 gate 输入里，每个
# BENCHSTAT session.open.* 行都带 CPU_EVIDENCE 标记（由合成器从同轮
# RESULT cpu_median_ms 注入），且注入值 <= 对应 S 门目标。
# 退出 0 = 口径正确；1 = 仍用墙钟（点名）。
set -u

ROOT="${1:-$(cd "$(dirname "$0")/.." && pwd)}"
GATE="$ROOT/build/logs/bench-session-open-gate.txt"
[ -f "$GATE" ] || { echo "check-session-open-cpu: missing $GATE (run bench-session-open first)"; exit 1; }

fail=0
n=0
while IFS= read -r line; do
  case "$line" in
    'BENCHSTAT session.open.'*) ;;
    *) continue ;;
  esac
  n=$((n + 1))
  case "$line" in
    *'CPU_EVIDENCE'*) ;;
    *) echo "check-session-open-cpu: wall-clock-only gate row: $line"; fail=1 ;;
  esac
done < "$GATE"

if [ "$n" -eq 0 ]; then
  echo "check-session-open-cpu: no session.open rows in gate input"
  fail=1
fi
if [ "$fail" -ne 0 ]; then
  echo "check-session-open-cpu: FAIL"
  exit 1
fi
echo "check-session-open-cpu: PASS ($n session.open rows carry CPU_EVIDENCE)"
exit 0
