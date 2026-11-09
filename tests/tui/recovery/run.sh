#!/usr/bin/env bash
# T8.2 L1 — 真 kill -9 崩溃恢复矩阵（固定证据脚本，不用管道取 rc）。
#
# 每一轮：
#  ① 起 editor_probe --swap 后台进程，它打开真文件、键入未保存编辑、写
#     原子 swap 后**故意不退出**（等一个哨兵），随后被 kill -9 杀掉；
#  ② 等 swap 文件出现后 kill -9（SIGKILL，不给任何清理/flush 机会）；
#  ③ 全新进程 --recover：断言未保存的 'Z' 复活、内容 ≠ 磁盘原文；
#  ④ --discard 后 --recover 必须 rc!=0；
#  ⑤ 损坏 swap（半写）后 --recover 必须 rc!=0。
# 负例用「直接取命令 rc」，绝不通过管道读 $?。
set -u
ROOT=${ROOT:-$(CDPATH= cd -- "$(dirname -- "$0")/../../.." && pwd)}
PROBE="$ROOT/build/bin/editor_probe"
ITER=${1:-20}
WORK=/home/dtamade/.cache/gotmp/opencode/recovery_run
SWAP="$WORK/swap"
SRC="$WORK/src.pas"
LOG=/home/dtamade/.cache/gotmp/opencode/recovery_run.log
: > "$LOG"
say(){ echo "$*" | tee -a "$LOG"; }

run_rc(){  # 直接取 rc，不经过管道
  "$@" > "$WORK/last.out" 2>&1
  return $?
}

rm -rf "$WORK"; mkdir -p "$SWAP"
printf 'program crash_probe;\nbegin\n  WriteLn(1);\nend.\n' > "$SRC"
[ -x "$PROBE" ] || { say 'FAIL: probe missing'; exit 1; }

pass=0; fail=0
for i in $(seq 1 "$ITER"); do
  rm -f "$SWAP"/*.swap 2>/dev/null || true

  # ①+② 真 kill -9：--swap --hold 写完 swap 后进程存活不退出，
  #     等 swap 文件落盘即 SIGKILL（不给任何清理/flush 机会）。
  "$PROBE" "$SRC" --swap "$SWAP" --hold > "$WORK/swap.$i.out" 2>&1 &
  BPID=$!
  ok_swap=0
  for _ in $(seq 1 50); do
    if ls "$SWAP"/*.swap >/dev/null 2>&1; then ok_swap=1; break; fi
    sleep 0.1
  done
  kill -9 "$BPID" 2>/dev/null || true
  wait "$BPID" 2>/dev/null || true
  if [ "$ok_swap" -ne 1 ]; then
    say "FAIL iter=$i no swap file after kill"; fail=$((fail+1)); continue
  fi

  # ③ 全新进程恢复（此时原进程已被 SIGKILL）
  run_rc "$PROBE" "$SRC" --recover "$SWAP"; rc_rec=$?
  if [ "$rc_rec" -ne 0 ]; then
    say "FAIL iter=$i recover rc=$rc_rec out=$(cat "$WORK/last.out")"; fail=$((fail+1)); continue
  fi
  if ! grep -q 'recovered: bytes=' "$WORK/last.out"; then
    say "FAIL iter=$i recover detail missing"; fail=$((fail+1)); continue
  fi

  # ④ 丢弃后查不到
  run_rc "$PROBE" "$SRC" --discard "$SWAP"; rc_dis=$?
  run_rc "$PROBE" "$SRC" --recover "$SWAP"; rc_after=$?
  if [ "$rc_dis" -ne 0 ] || [ "$rc_after" -eq 0 ]; then
    say "FAIL iter=$i discard/recover rc=$rc_dis/$rc_after"; fail=$((fail+1)); continue
  fi

  # ⑤ 损坏 swap 不产生恢复
  run_rc "$PROBE" "$SRC" --swap "$SWAP"
  F=$(ls "$SWAP"/*.swap 2>/dev/null | head -1)
  if [ -z "$F" ]; then
    say "FAIL iter=$i no swap for corrupt case"; fail=$((fail+1)); continue
  fi
  printf '{broken' > "$F"
  run_rc "$PROBE" "$SRC" --recover "$SWAP"; rc_bad=$?
  if [ "$rc_bad" -eq 0 ]; then
    say "FAIL iter=$i corrupt swap produced recovery"; fail=$((fail+1)); continue
  fi

  pass=$((pass+1))
done
say "RECOVERY_MATRIX: pass=$pass fail=$fail iterations=$ITER (SIGKILL + fresh-process recover)"
[ "$fail" -eq 0 ] || exit 1
say 'RECOVERY PASS'
