#!/usr/bin/env bash
# 全量须经顶层：make FULL=1 <target>；禁直跑全量（资源节流）。
# gate-run.sh — 并发配额与桌面保留包装器（plan §10）。
# 重目标（test-full/gate/gate-report/bench-avg/stress）独占排队 + 降权；
# 轻目标（单FOCUS测试/build）共享并发。判据零改动，只管“什么时候跑”。
#
# 用法：
#   scripts/gate-run.sh --heavy -- make gate
#   scripts/gate-run.sh --light -- make test FOCUS=tests/m1 F=test_gateway
#   scripts/gate-run.sh --selftest
#
# 破格：load超限时`--force --reason "..."`可破格并记录（与bench-avg写闸门同口径）。
set -u
LOCK="${PASCAL_GATE_LOCK:-/tmp/pascal-gate.lock}"
MODE="light"
FORCE=0
REASON=""
SELFTEST=0
while [ $# -gt 0 ]; do
  case "$1" in
    --heavy) MODE="heavy"; shift;;
    --light) MODE="light"; shift;;
    --force) FORCE=1; shift;;
    --reason) REASON="${2:-}"; shift 2;;
    --selftest) SELFTEST=1; shift;;
    --) shift; break;;
    *) break;;
  esac
done

run_selftest() {
  local fail=0
  # 1) 锁文件可建可加锁
  if ( flock -n "$LOCK" true ) 2>/dev/null; then
    echo "selftest: lock-acquire ... PASS"
  else
    echo "selftest: lock-acquire ... FAIL" >&2; fail=1
  fi
  # 2) load guard解析：人工load桩
  if PASCAL_TEST_LOAD=99.0 bash "$0" --heavy -- true 2>/dev/null; then
    echo "selftest: high-load-refuses ... FAIL (should refuse)" >&2; fail=1
  else
    echo "selftest: high-load-refuses ... PASS"
  fi
  if PASCAL_TEST_LOAD=0.1 bash "$0" --heavy -- true 2>/dev/null; then
    echo "selftest: low-load-passes ... PASS"
  else
    echo "selftest: low-load-passes ... FAIL" >&2; fail=1
  fi
  # 3) 自检桩只覆盖锁与load两门；--force/--reason语义由load_guard保证
  if [ "$fail" -ne 0 ]; then echo "gate-run SELFTEST RED" >&2; return 1; fi
  echo "gate-run SELFTEST GREEN"
  return 0
}
if [ "$SELFTEST" = "1" ]; then run_selftest; exit $?; fi

if [ $# -eq 0 ]; then echo "gate-run: no command (see header)" >&2; exit 2; fi

# ---- 重入（plan §10.1）：祖先 wrapper 已持锁时（同树 sub-make 下钻，
# 如 gate→test→bench 全包 heavy），直接放行。排他锁对自己再加锁会自死锁，
# 故用环境变量逐代传递（sub-$(MAKE) 自动继承 exported vars）。
if [ "${GATE_RUN_HELD:-}" = "1" ]; then exec "$@"; fi
export GATE_RUN_HELD=1

# ---- load guard（只拦heavy；PASCAL_TEST_LOAD为自检桩，生产永不设置）----
load_guard() {
  local load nproc thr
  if [ -n "${PASCAL_TEST_LOAD:-}" ]; then
    load="$PASCAL_TEST_LOAD"
  elif [ -f /proc/loadavg ]; then
    load="$(awk '{print $1}' /proc/loadavg)"
  else
    load="$(uptime | sed -E 's/.*load average[s]?: *([0-9.]+).*/\1/')"
  fi
  nproc="$(nproc 2>/dev/null || echo 44)"
  thr="$(awk -v n="$nproc" 'BEGIN{printf "%d", n*0.7}')"
  [ "$thr" -lt 1 ] && thr=1
  local load_int="${load%%.*}"
  case "$load_int" in ''|*[!0-9]*) echo "gate-run: cannot read load, refusing heavy" >&2; return 1;; esac
  if [ "$load_int" -ge "$thr" ]; then
    if [ "$FORCE" = "1" ] && [ -n "$REASON" ]; then
      echo "gate-run: load $load >= $thr FORCED (reason: $REASON)" >&2
      return 0
    fi
    echo "gate-run: load $load >= $thr, heavy queued refused; retry later or --force --reason \"...\"" >&2
    return 1
  fi
  return 0
}

# ---- 桌面保留：重目标绑核+降权（<=4核机器不绑，只nice）----
renice_self() {
  local nproc cores
  nproc="$(nproc 2>/dev/null || echo 44)"
  renice -n 19 -p $$ >/dev/null 2>&1 || true
  command -v ionice >/dev/null 2>&1 && ionice -c3 -p $$ >/dev/null 2>&1 || true
  if [ "$nproc" -gt 4 ] && command -v taskset >/dev/null 2>&1; then
    cores="4-$((nproc - 1))"
    taskset -cpa "$cores" $$ >/dev/null 2>&1 || true
    echo "gate-run: desktop-reserved cores=$cores (0-3 interactive)" >&2
  fi
}

if [ "$MODE" = "heavy" ]; then
  load_guard || exit 1
  renice_self
  exec flock "$LOCK" "$@"
else
  # 轻目标：共享锁，最多4并行由调用方自觉（FOCUS单测）；此处只保证互斥段有序。
  exec flock -s "$LOCK" "$@"
fi

# 注：配方含 $(MAKE) 时 make -n 会真 spawn wrapper（make 递归语义），
# 但只闪一下锁+renice 瞬态进程，所有实活靠 MAKEFLAGS -n 正确空转；高负载下
# make -n 可能被 load-guard 拒绝，属预期行为（会告诉你现在跑不动）。
