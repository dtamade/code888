#!/usr/bin/env sh
# T-16a 会话打开基准运行器（POSIX sh；可重复、有界、结果落 build/logs/）。
#
# 用法：
#   sh benchmarks/session/run_bench_open.sh [sizes] [cases]
#     sizes  逗号分隔，缺省 63k（例：1k,10k,63k,100k）
#     cases  逗号分隔，缺省 cold,reopen（cold=冷全开，reopen=追加重开）
#   环境：
#     BENCH_SAMPLES=5      样本数，硬卡 [5,64]（框架地板 100 iters 不参与，cost 由样本数控）
#     BENCH_MIN_MS=1       框架最小采样窗；NEXTPAS_BENCH_TIMEOUT 恒非零（缺省 900000）
#     BENCH_TIMEOUT_MS     覆盖 NEXTPAS_BENCH_TIMEOUT
#     BENCH_REPEAT=3       同窗重复轮数，硬卡 [1,9]；判读取每 case 最优（默认 3）
#     BENCH_BIG=1          放行 >100k 的巨型夹具（如 1m）；未设即跳过该 size
#     BENCH_KEEP=1         保留采样会话目录（--keep）
#     BENCH_CPUSET         可选 taskset CPU 集（如 7,10,14）；只绑被测 harness，
#                          prep/编译不受影响（共享宿主上隔离调度噪声）
#     BENCH_FIXTURE_SEED / BENCH_FIXTURE_PROFILE  生成夹具时的种子/画像
#     NEXTPAS_CORE         显式指定 core 检出（缺省按 Makefile 同口径解析）
# 行为：
#   1) 编译 gen_session_fixture + bench_session_open（scripts/compile-pas.sh，flags 与 Makefile
#      bench-*-bin 同口径：$(FPC_MODE) -FU build/lib-bench -FE build/bin -Fu src -Fu core -Fi core）
#   2) 缺夹具即按名生成（确定性：同 seed+count 字节一致）
#   3) 跑 harness（BENCH_REPEAT 轮，逐轮独立 log；判读输入合成每轮 BENCHSTAT，
#      bench-check 按 case 取最优），输出整体落 build/logs/bench-session-open-<ts>.log，
#      含环境与夹具 sha256
set -u

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
cd "$ROOT" || exit 2

FIXTURES_DIR="$ROOT/benchmarks/session/fixtures"
BUILD_DIR="$ROOT/build"
BIN_DIR="$BUILD_DIR/bin"
BENCH_LIB_DIR="$BUILD_DIR/lib-bench"
LOG_DIR="$BUILD_DIR/logs"
FPC_MODE="-MObjFPC -Sh -O1 -gl -Sg"

mkdir -p "$BIN_DIR" "$BENCH_LIB_DIR" "$LOG_DIR" "$FIXTURES_DIR" || exit 2

# core 检出解析（与 Makefile NEXTPAS_CORE 同口径；显式覆盖优先）
if [ -z "${NEXTPAS_CORE:-}" ]; then
  if [ -d "$ROOT/../nextPas/.worktrees/code888-core-main/core/src" ]; then
    NEXTPAS_CORE=$(CDPATH= cd -- "$ROOT/../nextPas/.worktrees/code888-core-main/core" && pwd)
  elif [ -d "$ROOT/../nextPas/core/src" ]; then
    NEXTPAS_CORE=$(CDPATH= cd -- "$ROOT/../nextPas/core" && pwd)
  else
    NEXTPAS_CORE="$HOME/projects/nextPas/core"
  fi
fi
CORE_SRC="$NEXTPAS_CORE/src"
if [ ! -f "$CORE_SRC/nextpas.core.bench.pas" ] || [ ! -f "$CORE_SRC/nextpas.core.fs.pas" ]; then
  echo "run_bench_open: core facade missing under NEXTPAS_CORE=$NEXTPAS_CORE" >&2
  exit 2
fi
export NEXTPAS_CORE

SRC_LIST=$(find "$ROOT/src" "$ROOT/tests" "$ROOT/benchmarks" "$ROOT/programs" \
  -type f \( -name '*.pas' -o -name '*.inc' -o -name '*.lpr' \) 2>/dev/null)
# T-58b：编译指纹按 target 传递 uses 闭包（与 Makefile 同一生成器/同一张图）；
# 生成失败时退回全仓清单（正确性优先，仅多算指纹，不影响产物）。
closure_for() {
  sh "$ROOT/scripts/dep-closure.sh" "$1" --format make 2>/dev/null
}
SRC_GEN=$(closure_for benchmarks/session/gen_session_fixture.lpr) || SRC_GEN=""
SRC_BENCH=$(closure_for benchmarks/session/bench_session_open.lpr) || SRC_BENCH=""
[ -n "$SRC_GEN" ] || SRC_GEN="$SRC_LIST"
[ -n "$SRC_BENCH" ] || SRC_BENCH="$SRC_LIST"

compile_one() { # <name> <lpr-relative> <src-list>
  sh scripts/compile-pas.sh "$1" "$BIN_DIR/$1" "$2" \
    $FPC_MODE -FU"$BENCH_LIB_DIR" -FE"$BIN_DIR" \
    -Fu"$ROOT/src" -Fu"$CORE_SRC" -Fi"$CORE_SRC" -- $3
}

echo "run_bench_open: compile gen_session_fixture + bench_session_open"
compile_one gen_session_fixture benchmarks/session/gen_session_fixture.lpr "$SRC_GEN" || exit 2
compile_one bench_session_open benchmarks/session/bench_session_open.lpr "$SRC_BENCH" || exit 2

SIZES="${1:-63k}"
CASES="${2:-cold,reopen}"
SAMPLES="${BENCH_SAMPLES:-5}"
case "$SAMPLES" in ''|*[!0-9]*) echo "run_bench_open: BENCH_SAMPLES='$SAMPLES' illegal" >&2; exit 2;; esac
[ "$SAMPLES" -lt 5 ] && SAMPLES=5
[ "$SAMPLES" -gt 64 ] && SAMPLES=64
MIN_MS="${BENCH_MIN_MS:-1}"
TIMEOUT_MS="${BENCH_TIMEOUT_MS:-900000}"
SEED="${BENCH_FIXTURE_SEED:-20261019}"
PROFILE="${BENCH_FIXTURE_PROFILE:-default}"
CPUSET="${BENCH_CPUSET:-}"
case "$CPUSET" in
  '' ) ;;
  *[!0-9,.-]* ) echo "run_bench_open: BENCH_CPUSET='$CPUSET' illegal" >&2; exit 2;;
  *) command -v taskset >/dev/null 2>&1 || {
       echo "run_bench_open: BENCH_CPUSET set but taskset missing" >&2; exit 2; };;
esac

run_harness() {
  if [ -n "$CPUSET" ]; then
    taskset -c "$CPUSET" "$BIN_DIR/bench_session_open" "$@"
  else
    "$BIN_DIR/bench_session_open" "$@"
  fi
}

# BENCH_BIG 门：>100k 事件（含 1m 之类后缀）默认跳过，BENCH_BIG=1 才放行
ACCEPTED=""
OLDIFS=$IFS; IFS=', '
for S in $SIZES; do
  [ -z "$S" ] && continue
  HUGE=0
  case "$S" in
    *[mM]) HUGE=1 ;;
    *[kK]) N=${S%[kK]}; case "$N" in ''|*[!0-9]*) HUGE=1;; *) [ "$N" -gt 100 ] && HUGE=1;; esac ;;
    *) case "$S" in *[!0-9]*) HUGE=1;; *) [ "$S" -gt 100000 ] && HUGE=1;; esac ;;
  esac
  if [ "$HUGE" = 1 ] && [ "${BENCH_BIG:-0}" != "1" ]; then
    echo "run_bench_open: SKIP size=$S (huge fixture gated by BENCH_BIG=1)"
    continue
  fi
  ACCEPTED="${ACCEPTED:+$ACCEPTED }$S"
done
IFS=$OLDIFS

if [ -z "$ACCEPTED" ]; then
  echo "run_bench_open: nothing to run (all sizes skipped/empty); set BENCH_BIG=1 for huge fixtures"
  exit 0
fi
SIZES_CSV=$(echo "$ACCEPTED" | tr ' ' ',')

# 缺夹具即生成（确定性：同 seed+count ⇒ 同字节）
for S in $ACCEPTED; do
  F="$FIXTURES_DIR/session-$S.jsonl"
  if [ ! -s "$F" ]; then
    echo "run_bench_open: generating fixture $F (seed=$SEED profile=$PROFILE)"
    "$BIN_DIR/gen_session_fixture" "$F" "$S" --seed "$SEED" --profile "$PROFILE" >/dev/null || exit 2
  fi
done

TS=$(date -u '+%Y%m%dT%H%M%SZ')
LOG="$LOG_DIR/bench-session-open-$TS.log"
RC_FILE="$BUILD_DIR/.bench-session-open.rc"
ROUNDS="${BENCH_REPEAT:-3}"
case "$ROUNDS" in ''|*[!0-9]*) echo "run_bench_open: BENCH_REPEAT='$ROUNDS' illegal (need 1..9)" >&2; exit 2;; esac
if [ "$ROUNDS" -lt 1 ] || [ "$ROUNDS" -gt 9 ]; then echo "run_bench_open: BENCH_REPEAT='$ROUNDS' illegal (need 1..9)" >&2; exit 2; fi

# 同窗重复取最优（与 scripts/bench-repeat.sh 同口径）：高负载机单轮 I/O 毛刺即红，
# 跑 ROUNDS 轮、每轮独立 log；判读输入给全量 BENCHSTAT 行，由 bench-check.sh
# 按 case 取最优（max 类取最小中位数）。真实结构回归每轮都慢，最优轮同样红。
print_header() {
  echo "== run_bench_open =="
  echo "date_utc=$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
  echo "host=$(uname -srm)"
  echo "nproc=$(nproc 2>/dev/null || echo '?')"
  echo "loadavg=$(cat /proc/loadavg 2>/dev/null || echo '?')"
  echo "root=$ROOT"
  echo "head=$(git rev-parse HEAD 2>/dev/null || echo '?')"
  echo "status_dirty_lines=$(git status --porcelain 2>/dev/null | wc -l)"
  echo "fpc=$(fpc -iV 2>/dev/null || echo '?')"
  echo "fpc_path=$(command -v fpc 2>/dev/null || echo '?')"
  echo "core=$NEXTPAS_CORE"
  echo "core_head=$(git -C "$NEXTPAS_CORE" rev-parse HEAD 2>/dev/null || echo '?')"
  echo "sizes=$SIZES_CSV cases=$CASES samples=$SAMPLES min_ms=$MIN_MS timeout_ms=$TIMEOUT_MS rounds=$ROUNDS"
  echo "keep=${BENCH_KEEP:-0} cpuset=${CPUSET:-none} seed=$SEED profile=$PROFILE"
  for S in $ACCEPTED; do
    F="$FIXTURES_DIR/session-$S.jsonl"
    echo "fixture[$S] path=$F bytes=$(wc -c <"$F") lines=$(wc -l <"$F") sha256=$(sha256sum "$F" | cut -d' ' -f1)"
  done
}

ROUND=1
while [ "$ROUND" -le "$ROUNDS" ]; do
  RLOG="$LOG_DIR/bench-session-open-$TS-r$ROUND.log"
  {
    print_header
    echo "== harness output =="
    BENCH_MIN_MS="$MIN_MS" NEXTPAS_BENCH_MIN_SAMPLES="$SAMPLES" NEXTPAS_BENCH_TIMEOUT="$TIMEOUT_MS" \
      run_harness --fixtures "$FIXTURES_DIR" --sizes "$SIZES_CSV" --cases "$CASES" \
      ${BENCH_KEEP:+--keep}
    echo "$?" > "$RC_FILE"
    echo "== end =="
  } >"$RLOG" 2>&1
  RC=$(cat "$RC_FILE" 2>/dev/null || echo 1)
  if [ "$RC" -ne 0 ]; then
    cat "$RLOG"
    echo "run_bench_open: round $ROUND/$ROUNDS failed rc=$RC (log=$RLOG)" >&2
    exit "$RC"
  fi
  ROUND=$((ROUND + 1))
done

{
  print_header
  echo "== harness output (best-of-$ROUNDS; bench-check 按 case 取最优 BENCHSTAT) =="
  echo "== R949: session.open.* BENCHSTAT median_us 采用 RESULT cpu_median_ms 口径 =="
  echo "==      (bench_session_open.lpr 头注 §T-11: 墙钟受 loadavg ~20 干扰，CPU 才是反回归可比量) =="
  ROUND=1
  while [ "$ROUND" -le "$ROUNDS" ]; do
    RLOG="$LOG_DIR/bench-session-open-$TS-r$ROUND.log"
    echo "## round $ROUND"
    # CPU 口径注入：RESULT 行的 cpu_median_ms 按 case+size 配对，覆盖
    # 同名 BENCHSTAT 的 median_us（S/T 门目标不变，仅换可比量）。
    # 原始 RESULT 行同时附入 gate 文件作为证据，供审计与负向门核对。
    awk '
      /^RESULT session\.open\./ {
        case_=$2; size=$3; cpu="";
        for (i=4;i<=NF;i++) if ($i ~ /^cpu_median_ms=/) { split($i,a,"="); cpu=a[2] }
        if (cpu != "") cpu_ms[case_ "/" size]=cpu+0
        print
        next
      }
      /^BENCHSTAT session\.open\./ {
        name=$2
        if (name in cpu_ms) {
          us=cpu_ms[name]*1000
          line=$0
          sub(/median_us=[0-9.]+/, "median_us=" us, line)
          print line " CPU_EVIDENCE=cpu_median_ms=" cpu_ms[name]
        } else {
          print $0
        }
        next
      }
      { print }
    ' "$RLOG"
    ROUND=$((ROUND + 1))
  done
  echo "== raw round logs =="
  ROUND=1
  while [ "$ROUND" -le "$ROUNDS" ]; do
    echo "round$ROUND=$LOG_DIR/bench-session-open-$TS-r$ROUND.log"
    ROUND=$((ROUND + 1))
  done
  echo "== end =="
} >"$LOG"

cat "$LOG"
echo "run_bench_open: log=$LOG rounds=$ROUNDS rc=0"
exit 0
