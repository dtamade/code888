#!/bin/sh
# check-editor-memory.sh — R882 T1.4 编辑器内存门。
#
# 两种模式（同一探针 / 同一夹具）：
#   （缺省）峰值门：1MiB 文件 + 20 次编辑 → MemoryBytes 峰值 ≤ 6× 文件字节
#   --leak       泄漏门：1MiB 文件打开/编辑/关闭 100 轮 → 末轮 RSS ≤ 首轮 ×1.05
#
# 口径：MemoryBytes = core 正文+撤销史 + app 镜像/行表/命中集/wrap 缓存
# （高亮 token 缓存归 core 内部，不计；见 PERFORMANCE §4.4.1）。
#
# 用法：
#   sh scripts/check-editor-memory.sh
#   sh scripts/check-editor-memory.sh --leak
#   EDITOR_MEM_ROUNDS=3 EDITOR_MEM_KEYS=20 sh scripts/check-editor-memory.sh
# 退出：0=过；1=缺产物/探针失败/超门；2=用法错误。

set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
MODE=${1:-}
case "$MODE" in
  ""|--leak) ;;
  *) echo "usage: sh scripts/check-editor-memory.sh [--leak]" >&2; exit 2 ;;
esac

PROBE=${EDITOR_PROBE:-"$ROOT/build/bin/editor_probe"}
FIXTURE=${EDITOR_1M_FIXTURE:-"$ROOT/build/fixtures/e3-1m.pas"}

[ -x "$PROBE" ] || {
  echo "check-editor-memory: FAIL: probe missing ($PROBE); run make editor-probe" >&2
  exit 1
}
[ -f "$FIXTURE" ] || {
  echo "check-editor-memory: FAIL: fixture missing ($FIXTURE); run make editor-fixtures" >&2
  exit 1
}

if [ "$MODE" = "--leak" ]; then
  ROUNDS=${EDITOR_MEM_LEAK_ROUNDS:-100}
  KEYS=1
  JSON=$("$PROBE" "$FIXTURE" --mem --rounds "$ROUNDS" --keys "$KEYS" --json) || {
    echo "check-editor-memory: FAIL: probe exit $?" >&2
    exit 1
  }
  python3 - "$ROUNDS" "$JSON" <<'PY'
import json
import sys

rounds = int(sys.argv[1])
row = json.loads(sys.argv[2])
detail = dict(part.split("=", 1) for part in row["detail"].split())
first = int(detail["rss_first_kb"])
last = int(detail["rss_last_kb"])
limit = int(first * 1.05)
if row.get("verdict") != "ok":
    print(f"FAIL leak: verdict={row.get('verdict')} detail={row.get('detail')}")
    sys.exit(1)
if last > limit:
    print(f"FAIL leak: rss_last {last}KB > rss_first {first}KB ×1.05 = {limit}KB")
    sys.exit(1)
print(f"OK   leak: {rounds} open/edit/close rounds, rss {first}->{last}KB "
      f"(limit {limit}KB)")
PY
  exit $?
fi

ROUNDS=${EDITOR_MEM_ROUNDS:-3}
KEYS=${EDITOR_MEM_KEYS:-20}
JSON=$("$PROBE" "$FIXTURE" --mem --rounds "$ROUNDS" --keys "$KEYS" --json) || {
  echo "check-editor-memory: FAIL: probe exit $?" >&2
  exit 1
}
python3 - "$FIXTURE" "$JSON" <<'PY'
import json
import os
import sys

fixture = sys.argv[1]
size = os.path.getsize(fixture)
limit = size * 6
row = json.loads(sys.argv[2])
detail = dict(part.split("=", 1) for part in row["detail"].split())
peak = int(detail["peak_bytes"])
content = int(detail["content_bytes"])
if row.get("verdict") != "ok":
    print(f"FAIL mem: verdict={row.get('verdict')} detail={row.get('detail')}")
    sys.exit(1)
if content != size:
    print(f"FAIL mem: content_bytes {content} != fixture {size}")
    sys.exit(1)
if peak > limit:
    print(f"FAIL mem: peak {peak} > 6×{size} = {limit}")
    sys.exit(1)
print(f"OK   mem: peak={peak} bytes ({peak / size:.2f}× file), limit 6× = {limit}")
PY
