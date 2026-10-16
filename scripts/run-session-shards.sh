#!/usr/bin/env sh
# 全量须经顶层：make FULL=1 <target>；禁直跑全量（资源节流）。
# session 分片跑器（N6/W6）：全量单进程跑一次（207 用例，2026-10-17 合流树复验同步）为权威；分片逐片复核仅指名，
# 复检恒跑（无跳过旋钮）（CkTempHome 用 Random(1000000) 取名，多进程复跑存在跨片目录碰撞，
# 同名 session 目的是隔离，复跑反而把残留计入本片；见 `index one: expected 1 actual 2`）。
# 注意：碰撞根因（非唯一 temp 命名）未修，本脚本现为 fail-closed（失败即红+打印尾部100行证据）；
# flake 嫌疑先按真红 triage，证据见上。
# 用法：sh scripts/run-session-shards.sh [bin]；单入口 `make test-session` 保留。
# 子域（filter 为大小写敏感子串匹配，见 core test.output MatchesFilter）：
# ckpt（20，CKPT 大写零命中）+ K98/K99/K100/B27/move/sanitize/export/share/index/presence/phase/fts。
# 用法：sh scripts/run-session-shards.sh [bin]；单入口 `make test-session` 保留。
set -u
BIN="${1:-build/bin/test_session}"
fail=0
echo "SESSION-SHARD: full run (authoritative)"
full_out=$("$BIN" 2>&1) || {
  echo "SESSION-SHARD: FAIL full (authoritative)"
  echo "$full_out" | tail -n 100
  exit 1
}
echo "SESSION-SHARD: PASS full"
ran=0
for shard in "ckpt" "K98" "K99" "K100" "B27" "move" "sanitize" "export" "share" "index" "presence" "phase" "fts"; do
  out=$("$BIN" --filter="$shard" 2>&1) || {
    echo "SESSION-SHARD: FAIL $shard non-zero (复检恒跑，无跳过旋钮)"
    echo "$out" | tail -n 100
    fail=1
    continue
  }
  # 零命中片（恰为 `0 passed, 0 failed` 整行）即红（空参数真空通过，复检恒跑）
  if echo "$out" | grep -q "^  0 passed, 0 failed"; then
    echo "SESSION-SHARD: FAIL $shard zero-match (空参数真空通过，复检恒跑)"
    echo "$out" | tail -n 100
    fail=1
    continue
  fi
  ran=$((ran + 1))
  echo "SESSION-SHARD: PASS $shard"
done
echo "SESSION-SHARD: ran=$ran fail=$fail"
exit "$fail"
