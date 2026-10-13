#!/usr/bin/env sh
# 全量须经顶层：make FULL=1 <target>；禁直跑全量（资源节流）。
# test-tui 分片汇总（K0c）：逐二进制运行，任一红即停并指名到二进制。
# 用法：sh scripts/run-tui-shards.sh [bin_dir]；单入口 `make test-tui` 保留。
set -u
BIN_DIR="${1:-build/bin}"
fail=0
ran=0
for b in test_tui_theme test_scrollback test_render test_layout test_link test_img \
         test_scroll test_modal test_sessiontree test_selection test_tree \
         test_tui_session test_tui_sel_session test_tui_blockrender test_tui_mermaid \
         test_tui_motion test_tui_syntax test_tui_slash test_tui_review test_complete \
         test_promptlib test_app test_foldpersist test_memo test_loop test_statusproc \
         test_input test_runner test_terminal test_dirty; do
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
done
echo "TUI-SHARD: ran=$ran fail=$fail"
if [ "$ran" -eq 0 ]; then echo "TUI-SHARD: FAIL ran=0 vacuum pass (no binaries built, need make test-tui binaries first)" >&2; exit 2; fi
exit "$fail"
