#!/usr/bin/env sh
# 性能回归门（nextpas.core.bench 输出解析 + 阈值断言）
# 阈值依据：5 轮实测最小值 ×5（docs/tui/PERFORMANCE.md §4.1 验收线已内含，
# 收紧后仍保留 ≥4× 实测余量，挡 10× 级结构性回归，不因本机负载抖动误报）。
# 用法：make bench-check（先编译 bench）或
#   BENCH_MIN_MS=100 build/bin/bench_phase1 | scripts/bench-check.sh
set -u

# 断言表：用例名子串 → 上限（µs/op）。负值 = 下限（Kops/s）。
# 阈值依据：5 轮实测最值 ×5（证据 bench-raw-*-r[1-5].log），
# 相对实测最差值保留 ≥4× 余量，挡结构性回归而不因本机抖动误报。
# FoldStreamDeltas 例外 2500（B123）：1632 在共享机负载下已误报（2000.00；
# 负载实测 644–859，10ms 窗口下 stddev 爆 10–70×）——2500 = 事件值 +25%，
# 相对典型值仍挡 ≥7× 结构性回归，相对最坏观测噪声有 2.9× 余量。
THR="
tui.DiffInto.single-dirty:10
tui.DiffInto.idle-zero:1
tui.DiffInto.full-change:318
tui.Buffer.SetString.full:280
tui.Scrollback.viewport-100k:754
tui.Render.stream-append:5000
tui.Scrollback.append-throughput:-0.044
tui.AnsiBackend.DrawPatches.full:1000
tui.AnsiParse.throughput:-0.043
tui.StatusStripEscapes.throughput:50
tui.ThemeValidate.throughput:1480
tui.Complete.path-filter-2k:21
protocol.MakeTextMessage:200
runtime.RunTurn.FoldStreamDeltas:2500
git.DiffEx.two-file:12700
git.Blame.small:12650
session.Compact.1000-msgs:18500
permission.Decide.exec-hot:3054
config.Reload.3layer:8600
server.JsonRpc.roundtrip:9550
# B134：5 个无阈值项补齐（此前 no-threshold 即放行，结构性回归不可见）。
# 依据：300ms 门窗 5 轮最差值 ×5（证据 b134-phase1/tui-r[1-5].log + b131 门窗样本）：
# deltas 最差 110.20→550；single-cell 最差 9.89→50；multi-dirty10 最差 42.55→215；
# viewport-10k 最差 4.98ms→25000（轮均值 3.97–4.98，±11%，5× 余量）；
# CSI-only 最差 6.86→35。相对最差值余量 5.0×，挡 ≥10× 级结构性回归。
provider.Fake.ChatCompletion.deltas:550
tui.Buffer.SetString.single-cell:50
tui.DiffInto.multi-dirty10:215
tui.Scrollback.viewport-10k:25000
tui.AnsiParse.CSI-only:35
# P1（surpass-final §5）：steer 帧延迟 + prune 规划吞吐（200ms 门窗 5 轮最差值 ×5；
# 证据 bench-phase1-r[1-5].log：steer 最差 1.07ms→5350；prune 最差 1.35ms→6750）。
runtime.Steer.submit-drain:5350
runtime.Compact.prune-plan:6750
# P1 perf-harness（Glob 10k + JoinLines 10k + 导出 10k 行线性钉子）：
# 300ms 门窗单轮实测 ×5（上取整到 5ms/100µs 档；证据 bench-p1-perf-harness-r1.log，
# k22 基线 + 负载约 27 的共享机，stddev 大故单轮取整偏保守）：
# glob 最差 20.08ms→105000；joinlines（ToolGlob 公开满宽 1000 行）最差 21.30ms→110000；
# export-markdown-10k 最差 965.64µs→5000。相对实测余量 ≥5.1×，挡 ≥10× 级结构性回归。
# JoinLines 为 tools.search 实现私函数，本钉经公开调用方 ToolGlob 驱动（见
# bench_phase1.lpr 注释）；core FsGlob 尾部插入排序 O(n²) 故 fixture 取
# 8999 不命中 + 1001 命中稀疏设计（gdb 实证全命中 10k 下 SortStrings 数秒；
# 全命中排序线性化属 core 反哺任务，不在本文件范围）。
tools.Glob.10k-files:105000
tools.JoinLines.10k:110000
tui.SessionExport.markdown-10k:5000
# 并发调度四刀（D37/E1-E3）：200ms 门窗 bench_sched 5 轮最差值 ×5
#（证据 /tmp/schedf-r[1-5] + bench_phase1 全套两轮交叉：
# decide 最差 897.8ns→5；gate-fast 最差 44.27µs→225；
# burst-50 最差 9.21ms→46500；flock 最差 336.00µs→1680。
# 全套交叉轮：decide 605.9ns、gate 28.80µs、burst 4.55ms、flock 257.94µs，
# 均在阈值内。相对最差值余量 5.0×，挡 ≥10× 级结构性回归）。
sched.Decide.50-agents:5
sched.Gate.fast-path:225
sched.Gate.burst-50:46500
sched.Flock.read-write:1680
# E4/C1 端到端组合（server gate FIFO × sched 门全局峰值；4 会话 × 2 turn）：
# 200ms 门窗 bench_sched 5 轮最差值 ×5（证据 /tmp/combo-r[1-5]：
# 最差 1.62ms→8100；余量 5.0×，挡 ≥10× 级结构性回归；
# 口径 = 8 turn 全完成 + 峰值 ≤8 + 排空零残留，单 op 含义见 PERFORMANCE §4.1b）。
server.MultiSession.gate-combo:8100
"
fail=0
matched=0

# 行格式:  name  N iters  X.XX <ns|µs|ms>/op  Y <ops|Kops|Mops>/s  Z stddev
# 上限一律折算为 µs/op 比较，下限一律折算为 Kops/s 比较。
parse_and_check() {
  name=$1; per=$2; perunit=$3; rate=$4; rateunit=$5
  [ -z "$per" ] && return
  case "$perunit" in
    ns/op) us=$(awk "BEGIN{printf \"%.3f\", $per/1000}") ;;
    ms/op) us=$(awk "BEGIN{printf \"%.0f\", $per*1000}") ;;
    *) us=$per ;;
  esac
  case "$rateunit" in
    ops/s) kops=$(awk "BEGIN{printf \"%.3f\", $rate/1000}") ;;
    Mops/s) kops=$(awk "BEGIN{printf \"%.0f\", $rate*1000}") ;;
    *) kops=$rate ;;
  esac
  # 找到断言（-F 固定串，避免用例名里的 . 被当正则）
  thr=$(printf '%s\n' "$THR" | grep -F "$name:" | cut -d: -f2 | head -1)
  if [ -z "$thr" ]; then
    printf '  %-40s %10.2f %-5s (no-threshold)\n' "$name" "$per" "$perunit"
    return
  fi
  matched=1
  case "$thr" in
    -*)
      lim=${thr#-}
      if awk "BEGIN{exit !($kops >= $lim)}"; then
        printf '  %-40s %10.2f Kops/s  PASS (>=%s)\n' "$name" "$kops" "$lim"
      else
        printf '  %-40s %10.2f Kops/s  FAIL (>=%s)\n' "$name" "$kops" "$lim"
        fail=1
      fi ;;
    *)
      if awk "BEGIN{exit !($us <= $thr)}"; then
        printf '  %-40s %10.2f µs/op  PASS (<=%s µs)\n' "$name" "$us" "$thr"
      else
        printf '  %-40s %10.2f µs/op  FAIL (<=%s µs)\n' "$name" "$us" "$thr"
        fail=1
      fi ;;
  esac
}

tmp=$(mktemp)
trap 'rm -f "$tmp"' EXIT
awk 'NF>=7 && $3=="iters" { print $1, $4, $5, $6, $7 }' > "$tmp"
while read -r name per perunit rate rateunit; do
  parse_and_check "$name" "$per" "$perunit" "$rate" "$rateunit"
done < "$tmp"

if [ "$fail" -ne 0 ]; then
  echo "bench-check: FAILED (见上)"
  exit 1
fi
if [ "$matched" -eq 0 ]; then
  echo "bench-check: 未匹配任何断言（bench 输出为空？）"
  exit 2
fi
echo "bench-check: 全部断言通过"
exit 0