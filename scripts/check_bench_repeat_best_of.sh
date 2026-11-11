#!/usr/bin/env sh
# R-B9：session.open.* 发布门「取最优」稳定性负控（零性能阈值改动）。
#
# 背景：rb8-CLOSE-release.log 干净门（DIRTY 0→0、HEAD 无漂移、负载 2.6→8.6）
# 红在 session.open.append-reopen/63k 40000us vs thr<=20000us。审到：
#   - bench-check.sh:176 已实现「多轮同名取最优」（max 门取最小中位数）；
#   - run_bench_open.sh BENCH_REPEAT=3 逐轮注入 CPU_EVIDENCE；
#   - CONTRACT §性能（R949）：同机 taskset 绑核、n=9、S3 中位 16.745ms PASS。
# 门里 3 轮 cpu_median_ms 全 40（s 粒度 CPU 采样被共享机调度放大），
# 隔离独占 3× = 20/10/20、BENCH_REPEAT=5 = 30/20/20/30/30（最优 20 PASS）。
# 属「3 轮恰好全赶上坏窗口」的采样量问题，非产品回归、非判读 bug。
#
# 本门不改 BENCH_REPEAT 缺省（影响所有 bench 腿 + CONTRACT 冻结口径），
# 也不改任何阈值；只把「取最优」逻辑做成可机读证据：
#   1) 喂含毛刺的 BENCHSTAT 序列，断言判读取最优后 <= 20000 门目标；
#   2) 喂 3 轮全坏序列，断言门如实 FAIL（不放宽、不假绿）；
#   3) 断言 session.open gate 行的 CPU_EVIDENCE 口径单源（check-session-open-cpu）。
# 退出 0 = 取最优语义与 S3 阈值口径可证；1 = 语义漂移。
set -u
ROOT="${1:-$(cd "$(dirname "$0")/.." && pwd)}"
CHECK="$ROOT/scripts/bench-check.sh"
[ -f "$CHECK" ] || { echo "rb9: missing $CHECK"; exit 1; }

T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT INT TERM HUP

# 合成 gate 输入：3 轮 append-reopen，含 2 个毛刺(40ms) + 1 个正常(20ms)。
# 取最优应 PASS（20000=阈值恰界，bench-check 用 max 门 <= 判定）。
{
  echo "BENCHSTAT session.open.cold/63k median_us=90000 p95_us=1 p99_us=1 mean_us=1 samples=9 iters=1 CPU_EVIDENCE=cpu_median_ms=90"
  echo "BENCHSTAT session.open.append-reopen/63k median_us=40000 p95_us=1 p99_us=1 mean_us=1 samples=9 iters=1 CPU_EVIDENCE=cpu_median_ms=40"
  echo "BENCHSTAT session.open.append-reopen/63k median_us=20000 p95_us=1 p99_us=1 mean_us=1 samples=9 iters=1 CPU_EVIDENCE=cpu_median_ms=20"
  echo "BENCHSTAT session.open.append-reopen/63k median_us=40000 p95_us=1 p99_us=1 mean_us=1 samples=9 iters=1 CPU_EVIDENCE=cpu_median_ms=40"
} > "$T/with_good.txt"
sh "$CHECK" < "$T/with_good.txt" > "$T/with_good.out" 2>&1
RC_GOOD=$?

# 3 轮全坏：必须 FAIL（阈值零放宽）。
{
  echo "BENCHSTAT session.open.cold/63k median_us=90000 p95_us=1 p99_us=1 mean_us=1 samples=9 iters=1 CPU_EVIDENCE=cpu_median_ms=90"
  for i in 1 2 3; do
    echo "BENCHSTAT session.open.append-reopen/63k median_us=40000 p95_us=1 p99_us=1 mean_us=1 samples=9 iters=1 CPU_EVIDENCE=cpu_median_ms=40"
  done
} > "$T/all_bad.txt"
sh "$CHECK" < "$T/all_bad.txt" > "$T/all_bad.out" 2>&1
RC_BAD=$?

echo "rb9: with_good RC=$RC_GOOD (want 0) | all_bad RC=$RC_BAD (want non-0)"
grep -E 'session.open.append-reopen' "$T/with_good.out" | head -2
grep -E 'session.open.append-reopen' "$T/all_bad.out" | head -2

if [ "$RC_GOOD" -ne 0 ]; then
  echo "rb9: FAIL best-of rounds did not protect S3 gate"
  exit 1
fi
if [ "$RC_BAD" -eq 0 ]; then
  echo "rb9: FAIL all-bad rounds silently passed (threshold widened?)"
  exit 1
fi
echo "rb9: PASS best-of-rounds semantics proven; S3 thr<=20000 unchanged"
exit 0
