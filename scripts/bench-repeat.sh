#!/usr/bin/env sh
# 全量须经顶层：make FULL=1 <target>；禁直跑全量（资源节流）。
# bench 双轨重复取最优（高负载机单轮调度毛刺即红，重复 N 轮取每用例最优再判）。
# 用法：BENCH_MIN_MS=300 BENCH_REPEAT=3 sh scripts/bench-repeat.sh build/bin/bench_phase1
# 规则：跑 BENCH_REPEAT 轮（默认 3），每用例取最优值（上限取最小 µs/op，下限取最大
# Kops/s），合成一份 bench 输出再过 bench-check.sh；仍挡持续性结构回归
# （真回归每轮都慢，最优轮同样红）。
# 退出码 = bench-check.sh 退出码；各轮原始输出进 stderr（排错用），合成判读进 stdout。
set -u

BIN="${1:-}"
[ -n "$BIN" ] || { echo "bench-repeat: usage: bench-repeat.sh <bench-binary>" >&2; exit 2; }
[ -x "$BIN" ] || { echo "bench-repeat: not executable: $BIN" >&2; exit 2; }

N="${BENCH_REPEAT:-3}"
case "$N" in ''|*[!0-9]*) echo "bench-repeat: 非法轮数 BENCH_REPEAT=$N (需 1..9)" >&2; exit 2;; esac
if [ "$N" -lt 1 ] || [ "$N" -gt 9 ] 2>/dev/null; then echo "bench-repeat: 非法轮数 BENCH_REPEAT=$N (需 1..9)" >&2; exit 2; fi

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
tmpdir=$(mktemp -d) || { echo "bench-repeat: mktemp failed" >&2; exit 2; }
FAILED=0
cleanup_repeat() { if [ "$FAILED" = "0" ]; then rm -rf "$tmpdir"; else echo "bench-repeat evidence kept at $tmpdir" >&2; fi; }
trap 'cleanup_repeat' EXIT INT TERM HUP

i=1
while [ "$i" -le "$N" ]; do
  if ! "$BIN" 2>/dev/null > "$tmpdir/round$i.txt"; then
    echo "bench-repeat: $BIN round $i failed" >&2
    FAILED=1
    exit 1
  fi
  echo "bench-repeat: round $i done ($BIN)" >&2
  i=$((i + 1))
done

# 合成最优：同名用例取最优行（µs/op 取最小；ns/ms 归一到 µs 比较）。
# 非 iters 行（标题/t18b-gate 行）取各轮首次出现顺序原文。
# 注意：bench 输出含 UTF-8（µ），mawk 按字节切分会把 $5 切成 "M-BM-5s/op"；
# 故用例名用 $1、数值用 $4 定位，单位用整行匹配（/ns\/op/、/ms\/op/）判定。
awk '
  $3=="iters" {
    name=$1; per=$4+0; line=$0;
    us=per; if (line ~ /ns\/op/) us=per/1000; else if (line ~ /ms\/op/) us=per*1000;
    if (!(name in best) || us < best_us[name]) { best[name]=$0; best_us[name]=us; }
    if (!seen[name]++) order[++n_order]=name;
    next
  }
  !seen_line[$0]++ { other[++n_other]=$0 }
  END {
    for (i=1; i<=n_other; i++) {
      nf=split(other[i], f);
      if (!(nf>=3 && f[3]=="iters")) print other[i];
    }
    for (i=1; i<=n_order; i++) print best[order[i]];
  }
' "$tmpdir"/round*.txt | sh "$ROOT/scripts/bench-check.sh"
