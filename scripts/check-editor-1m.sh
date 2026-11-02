#!/bin/sh
# check-editor-1m.sh — R882 T1.2 1MiB 编辑器基线门（M-E2 首版：实测 ×1.5）。
#
# 单源输入：build/fixtures/e3-1m.pas（T1.1 生成，精确 1048576 字节）。
# 每次运行 = editor_probe 各模式 --json（预热由探针内部完成；--rounds 取 5）。
# 门限 = 2026-11-02 本机实测 p50/p99 × 1.5（见 THR 表注释）；T2.9 接管后收紧。
#
# 用法：
#   sh scripts/check-editor-1m.sh                 # 全模式门限判定（红即 exit 1）
#   sh scripts/check-editor-1m.sh --bench         # 只跑并打印 JSON（不判定）
#   sh scripts/check-editor-1m.sh --only complete # 单模式门（T1.3 两个门目标）
#   EDITOR_1M_ROUNDS=3 sh scripts/check-editor-1m.sh
# 退出：0=全过；1=缺产物/探针失败/超阈；2=用法错误。

set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
MODE=${1:-}
ONLY=
case "$MODE" in
  ""|--bench) ;;
  --only)
    ONLY=${2:-}
    [ -n "$ONLY" ] || {
      echo "usage: sh scripts/check-editor-1m.sh [--bench|--only <mode>]" >&2
      exit 2
    }
    ;;
  *) echo "usage: sh scripts/check-editor-1m.sh [--bench|--only <mode>]" >&2; exit 2 ;;
esac

PROBE=${EDITOR_PROBE:-"$ROOT/build/bin/editor_probe"}
FIXTURE=${EDITOR_1M_FIXTURE:-"$ROOT/build/fixtures/e3-1m.pas"}
ROUNDS=${EDITOR_1M_ROUNDS:-5}

[ -x "$PROBE" ] || {
  echo "check-editor-1m: FAIL: probe missing ($PROBE); run make editor-probe" >&2
  exit 1
}
[ -f "$FIXTURE" ] || {
  echo "check-editor-1m: FAIL: fixture missing ($FIXTURE); run make editor-fixtures" >&2
  exit 1
}

TMP=$(mktemp -d "${TMPDIR:-/tmp}/editor-1m.XXXXXX")
trap 'rm -rf "$TMP"' EXIT INT TERM

fail=0
run() {
  name=$1
  shift
  if "$PROBE" "$FIXTURE" "$@" --json --rounds "$ROUNDS" > "$TMP/$name.json"; then
    :
  else
    rc=$?
    echo "check-editor-1m: FAIL $name: probe exit $rc"
    fail=1
  fi
}

if [ -n "$ONLY" ]; then
  case "$ONLY" in
    complete) run complete --complete ;;
    theme-cycle) run theme-cycle --theme-cycle 10 ;;
    *) echo "check-editor-1m: unknown --only mode: $ONLY" >&2; exit 2 ;;
  esac
else
  run open --open
  run type --type
  run undo --undo
  run redo --redo
  run scroll --scroll 100
  run wrap --wrap
  run find --find FixtureVal00001
  run replace --replace FixtureVal00001 FixtureVal99999
  run save --save "$TMP/save.pas"
  run mem --mem
  run complete --complete
  run theme-cycle --theme-cycle 10
fi

if [ "$MODE" = "--bench" ]; then
  for f in "$TMP"/*.json; do
    [ -f "$f" ] && cat "$f"
  done
  exit "$fail"
fi

python3 - "$TMP" "$ONLY" <<'PY'
import json
import pathlib
import sys

tmp = pathlib.Path(sys.argv[1])
only = sys.argv[2] if len(sys.argv) > 2 else ""

# mode: (p50_max_us, p99_max_us, note)
# 首版门限 = 2026-11-02 本机实测 × 1.5（实测值写在 note 里）；T2.9 收紧。
THR = {
    "open":        (16000, 16500, "measured p50 10500 / p99 10900"),
    "type":        (2900, 3600, "measured p50 1900 / p99 2400"),
    "undo":        (13500, 14000, "measured p50 9000 / p99 9300"),
    "redo":        (14500, 15000, "measured p50 9700 / p99 9900"),
    "scroll":      (2000, 2300, "measured p50 1300 / p99 1500"),
    "wrap":        (15600, 16100, "measured p50 10400 / p99 10700"),
    "find":        (53600, 54600, "measured p50 35700 / p99 36400"),
    "replace":     (19400, 19500, "measured p50 12900 / p99 13000"),
    "save":        (100, 140, "measured p50 60 / p99 90"),
    "complete":    (7200, 7500, "measured p50 4800 / p99 5000"),
    "theme-cycle": (1600, 1650, "measured p50 1030 / p99 1080"),
}

failed = 0
for name in THR:
    if only and name != only:
        continue
    path = tmp / f"{name}.json"
    p50_max, p99_max, note = THR[name]
    if not path.exists():
        print(f"FAIL {name}: no JSON")
        failed += 1
        continue
    try:
        row = json.loads(path.read_text(encoding="utf-8"))
    except json.JSONDecodeError as exc:
        print(f"FAIL {name}: bad JSON ({exc})")
        failed += 1
        continue
    if row.get("verdict") != "ok":
        print(f"FAIL {name}: verdict={row.get('verdict')} detail={row.get('detail')}")
        failed += 1
        continue
    p50, p99, n = row["p50_us"], row["p99_us"], row["n"]
    bad = []
    if p50 > p50_max:
        bad.append(f"p50 {p50}>{p50_max}")
    if p99 > p99_max:
        bad.append(f"p99 {p99}>{p99_max}")
    if n <= 0:
        bad.append("n=0")
    if bad:
        print(f"FAIL {name}: " + ", ".join(bad))
        failed += 1
    else:
        print(f"OK   {name}: p50={p50} p99={p99} n={n} (gate {p50_max}/{p99_max}; {note})")

# mem 模式：内容字节必须与夹具一致（RSS 门在 T1.4）。
mem = tmp / "mem.json"
if only and only != "mem":
    mem = None
if mem is not None and not mem.exists():
    print("FAIL mem: no JSON")
    failed += 1
elif mem is not None:
    row = json.loads(mem.read_text(encoding="utf-8"))
    detail = row.get("detail", "")
    if row.get("bytes") != 1048576 or "content_bytes=1048576" not in detail:
        print(f"FAIL mem: bytes={row.get('bytes')} detail={detail}")
        failed += 1
    else:
        print(f"OK   mem: rss_kb={row.get('rss_kb')} detail={detail}")

if failed:
    print(f"check-editor-1m: FAILED ({failed} mode(s))")
    sys.exit(1)
print("check-editor-1m: PASS" + (f" ({only})" if only else " (12 modes)"))
PY
