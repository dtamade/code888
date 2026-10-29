#!/usr/bin/env sh
# 全量须经顶层：make FULL=1 <target>；禁直跑全量（资源节流）。
# TUI 分片汇总（K0c）：逐二进制运行，任一红即停并指名到二进制。
# 套件清单唯一来源：scripts/tui-suites.txt（E3-T9）；本脚本不含第二份列表，
# 清单漂移由 scripts/tui-suites-check.sh 断言。
# 用法：sh scripts/run-tui-shards.sh [bin_dir]；单入口 `make test-tui` 保留。
set -u
BIN_DIR="${1:-build/bin}"
LIST="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)/tui-suites.txt"
if [ ! -f "$LIST" ]; then
  echo "TUI-SHARD: FAIL suite list missing: $LIST" >&2
  exit 2
fi
fail=0
ran=0
while IFS= read -r b || [ -n "$b" ]; do
  b=$(printf '%s' "$b" | sed -e 's/#.*//' -e 's/[[:space:]]//g')
  [ -n "$b" ] || continue
  if [ ! -x "$BIN_DIR/$b" ]; then
    echo "TUI-SHARD: SKIP $b (not built)"
    continue
  fi
  ran=$((ran + 1))
  if "$BIN_DIR/$b" >/dev/null 2>&1; then
    echo "TUI-SHARD: PASS $b"
  else
    echo "TUI-SHARD: FAIL $b"
    fail=1
    break
  fi
done < "$LIST"
echo "TUI-SHARD: ran=$ran fail=$fail"
if [ "$ran" -eq 0 ]; then echo "TUI-SHARD: FAIL ran=0 vacuum pass (no binaries built, need make test-tui binaries first)" >&2; exit 2; fi
exit "$fail"
