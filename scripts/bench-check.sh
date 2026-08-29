#!/usr/bin/env sh
# 性能回归门（nextpas.core.bench 输出解析 + 阈值断言）
# 阈值依据：docs/tui/PERFORMANCE.md §4.1 验收线（含 5-20× 余量），
# 宽松到能挡「结构性回归（10-100× 倒退）」，不会因本机负载抖动误报。
# 用法：make bench-check（先编译 bench）或
#   BENCH_MIN_MS=100 build/bin/bench_phase1 | scripts/bench-check.sh
set -u

# 断言表：用例名子串 → 上限（µs/op）。负值 = 下限（Kops/s）。
THR="
tui.DiffInto.single-dirty:50
tui.DiffInto.idle-zero:1000
tui.DiffInto.full-change:500
tui.Buffer.SetString.full:280
tui.Scrollback.viewport-100k:900
tui.Render.stream-append:5000
tui.Scrollback.append-throughput:-5
tui.AnsiBackend.DrawPatches.full:1000
tui.AnsiParse.throughput:200000
tui.StatusStripEscapes.throughput:50
tui.ThemeValidate.throughput:2000
protocol.MakeTextMessage:200
runtime.RunTurn.FoldStreamDeltas:5000
git.DiffEx.two-file:20000
git.Blame.small:15000
session.Compact.1000-msgs:30000
permission.Decide.exec-hot:5000
config.Reload.3layer:15000
server.JsonRpc.roundtrip:15000
"
fail=0
matched=0

# 行格式:  name  N iters  X.XX µs/op  Y Kops/s  Z stddev
#          name  N iters  X.XX ms/op   Y ops/s   Z stddev
parse_and_check() {
  name=$1; per=$2; unit=$3; kops=$4
  [ -z "$per" ] && return
  if [ "$unit" = "ms/op" ]; then us=$(awk "BEGIN{printf \"%.0f\", $per*1000}"); else us=$per; fi
  # 找到断言（-F 固定串，避免用例名里的 . 被当正则）
  thr=$(printf '%s\n' "$THR" | grep -F "$name:" | cut -d: -f2 | head -1)
  if [ -z "$thr" ]; then
    printf '  %-40s %10.2f %-5s (no-threshold)\n' "$name" "$per" "$unit"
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
awk 'NF>=7 && $3=="iters" { print $1, $4, $5, $6 }' > "$tmp"
while read -r name per unit kops; do
  parse_and_check "$name" "$per" "$unit" "$kops"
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