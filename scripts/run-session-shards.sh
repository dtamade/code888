#!/usr/bin/env sh
# session 分片跑器（N6/W6）：全量单进程跑一次（132 用例）为权威；分片逐片复核仅指名，
# 不作绿门（CkTempHome 用 Random(1000000) 取名，多进程复跑存在跨片目录碰撞，
# 同名 session 目的是隔离，复跑反而把残留计入本片；见 `index one: expected 1 actual 2`）。
# 用法：sh scripts/run-session-shards.sh [bin]；单入口 `make test-session` 保留。
# 子域（filter 为大小写敏感子串匹配，见 core test.output MatchesFilter）：
# ckpt（20，CKPT 大写零命中）+ K98/K99/K100/B27/move/sanitize/export/share/index/presence/phase/fts。
# 用法：sh scripts/run-session-shards.sh [bin]；单入口 `make test-session` 保留。
set -u
BIN="${1:-build/bin/test_session}"
fail=0
echo "SESSION-SHARD: full run (authoritative)"
if "$BIN" >/dev/null 2>&1; then
  echo "SESSION-SHARD: PASS full"
else
  echo "SESSION-SHARD: FAIL full"
  exit 1
fi
ran=0
for shard in "ckpt" "K98" "K99" "K100" "B27" "move" "sanitize" "export" "share" "index" "presence" "phase" "fts"; do
  out=$("$BIN" --filter="$shard" 2>&1) || {
    echo "SESSION-SHARD: INFO $shard non-zero (multi-process resue, see header; authoritative = full)"
    continue
  }
  # 零命中片（恰为 `0 passed, 0 failed` 整行）跳过，不判红
  if echo "$out" | grep -q "^  0 passed, 0 failed"; then
    echo "SESSION-SHARD: SKIP $shard (no match)"
    continue
  fi
  ran=$((ran + 1))
  echo "SESSION-SHARD: PASS $shard"
done
echo "SESSION-SHARD: ran=$ran fail=$fail"
exit "$fail"
