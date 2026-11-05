#!/bin/sh
# check-editor-1m.sh — 1MiB 编辑器性能门（T1.2 基线 → T2.9 产品门）。
#
# 单源输入：build/fixtures/e3-1m.pas（T1.1 生成，精确 1048576 字节）。
# 每次运行 = editor_probe 各模式 --json（预热由探针内部完成；--rounds 取 5）。
# T2.9 门限 = 产品目标（typing p50 ≤500µs/p99 ≤1ms、open/save 50/100ms、
# scroll p99 ≤2ms）；其余模式保留 T1.2 实测 ×1.5 回归线。
# 稳定性门 = 同一模式 3 次运行，p50/p99 的 max/min ≤1.15（T2.9 口径）。
#
# 用法：
#   sh scripts/check-editor-1m.sh                  # 12 模式门限判定（红即 exit 1）
#   sh scripts/check-editor-1m.sh --bench          # 只跑并打印 JSON（不判定）
#   sh scripts/check-editor-1m.sh --only complete  # 单模式门（T1.3 两个门目标）
#   sh scripts/check-editor-1m.sh --stability      # type/open/save/scroll ×3 波动门
#   EDITOR_1M_ROUNDS=3 sh scripts/check-editor-1m.sh
# 退出：0=全过；1=缺产物/探针失败/超阈/波动超限；2=用法错误。

set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
MODE=${1:-}
ONLY=
case "$MODE" in
  ""|--bench|--stability) ;;
  --only)
    ONLY=${2:-}
    [ -n "$ONLY" ] || {
      echo "usage: sh scripts/check-editor-1m.sh [--bench|--only <mode>|--stability]" >&2
      exit 2
    }
    ;;
  *) echo "usage: sh scripts/check-editor-1m.sh [--bench|--only <mode>|--stability]" >&2; exit 2 ;;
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
  _run_name=$1
  shift
  if "$PROBE" "$FIXTURE" "$@" --json --rounds "$ROUNDS" > "$TMP/$_run_name.json"; then
    :
  else
    rc=$?
    echo "check-editor-1m: FAIL $_run_name: probe exit $rc"
    fail=1
  fi
}

if [ "$MODE" = "--stability" ]; then
  for name in type open save scroll; do
    for r in 1 2 3; do
      case "$name" in
        type) run "stab_${name}_${r}" --type ;;
        open) run "stab_${name}_${r}" --open ;;
        save) run "stab_${name}_${r}" --save "$TMP/stab_save_${r}.pas" ;;
        scroll) run "stab_${name}_${r}" --scroll 100 ;;
      esac
    done
  done
elif [ -n "$ONLY" ]; then
  case "$ONLY" in
    complete) run complete --complete ;;
    theme-cycle) run theme-cycle --theme-cycle 10 ;;
    find-regex) run find-regex --find 'FixtureVal0000[12]' --regex ;;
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
  # T4.1：正则版各一轮（remediation §2413 要求字面量与正则各一轮）。
  # 形状 'FixtureVal0000[12]' = 走 core NFA（非纯字面量 Teddy 快路径）、
  # 低命中（2 处、不触 10000 截断帽）；1MiB 单次正则 ≤50ms（卡片 :1645）。
  run find-regex --find 'FixtureVal0000[12]' --regex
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

python3 - "$TMP" "$ONLY" "$MODE" <<'PY'
import json
import pathlib
import sys

tmp = pathlib.Path(sys.argv[1])
only = sys.argv[2] if len(sys.argv) > 2 else ""
mode = sys.argv[3] if len(sys.argv) > 3 else ""

# mode: (p50_max_us, p99_max_us, note)
# T2.9：typing ≤500µs/1ms、open/save 50/100ms、scroll p99 ≤2ms；
# 其余 = T1.2 实测 ×1.5（回归线，不随 T2.9 收紧）。
# 2026-11-05 实测（共享 44 核机，schedutil 1.2GHz 相位）：
# type 385-406/456-493、open 7383/8699、save 727/798、scroll 282/363。
THR = {
    "open":        (50000, 100000, "T2.9 target; measured 7383/8699"),
    "type":        (500, 1000, "T2.9 target; measured 385-406/456-493"),
    "undo":        (1000, 2000, "probe undo+render; bench undo-push median <=200us; measured 361/476"),
    "redo":        (1000, 2000, "probe redo+render; measured 379/411"),
    "scroll":      (1000, 2000, "T2.8 p99 <=2ms; measured 282/363"),
    "wrap":        (15600, 16100, "T1.2 x1.5; measured 7369/7900"),
    "find":        (53600, 54600, "T1.2 x1.5; measured 43912/45670"),
    # T4.1 正则门：卡片 :1645 1MiB 查找 ≤50ms（字面量与正则各一轮）。
    # 典型 NFA 形状实测 26523/27016us；万命中截断形状实测 ~57-59ms 属
    # 截断特例（core FindAll(10001) 逐命中 NFA），在 progress/CONTRACT
    # 如实记录，不设硬门、不静默放宽。
    "find-regex":  (50000, 50000, "T4.1 card 1MiB regex <=50ms; measured 26523/27016"),
    "replace":     (19400, 19500, "T1.2 x1.5; measured 11170/11715"),
    "save":        (50000, 100000, "T2.9 target (no fsync); measured 727/798"),
    "complete":    (7200, 7500, "T1.3 x1.5; measured 3144/3218"),
    "theme-cycle": (1600, 1650, "T1.3 x1.5; measured 234/252"),
}

failed = 0


def load(name):
    path = tmp / f"{name}.json"
    if not path.exists():
        print(f"FAIL {name}: no JSON")
        return None
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except json.JSONDecodeError as exc:
        print(f"FAIL {name}: bad JSON ({exc})")
        return None


if mode == "--stability":
    for name in ("type", "open", "save", "scroll"):
        rows = []
        for r in (1, 2, 3):
            row = load(f"stab_{name}_{r}")
            if row is None or row.get("verdict") != "ok":
                failed += 1
                break
            rows.append(row)
        if len(rows) != 3:
            continue
        bad = []
        for metric in ("p50_us", "p99_us"):
            vals = [row[metric] for row in rows]
            lo, hi = min(vals), max(vals)
            ratio = (hi / lo) if lo > 0 else 1.0
            flag = "OK" if ratio <= 1.15 else "FAIL"
            print(f"{flag:4s} {name}.{metric}: {vals} max/min={ratio:.3f} (<=1.15)")
            if ratio > 1.15:
                bad.append(metric)
        if bad:
            failed += 1
    if failed:
        print(f"check-editor-1m stability: FAILED ({failed} mode(s))")
        sys.exit(1)
    print("check-editor-1m stability: PASS (4 modes x3 runs, max/min <=1.15)")
    sys.exit(0)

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

# mem 模式：内容字节必须与夹具一致；峰值 ≤ 6× 内容（T2.9 内存门）。
mem = tmp / "mem.json"
if only and only != "mem":
    mem = None
if mem is not None and not mem.exists():
    print("FAIL mem: no JSON")
    failed += 1
elif mem is not None:
    row = json.loads(mem.read_text(encoding="utf-8"))
    detail = row.get("detail", "")
    peak = 0
    for part in detail.replace(",", " ").split():
        if part.startswith("peak_bytes="):
            try:
                peak = int(part.split("=", 1)[1])
            except ValueError:
                peak = 0
    if row.get("bytes") != 1048576 or "content_bytes=1048576" not in detail:
        print(f"FAIL mem: bytes={row.get('bytes')} detail={detail}")
        failed += 1
    elif peak <= 0 or peak > 6 * 1048576:
        print(f"FAIL mem: peak_bytes={peak} > 6x1048576 detail={detail}")
        failed += 1
    else:
        print(f"OK   mem: peak_bytes={peak} (<=6x) rss_kb={row.get('rss_kb')} detail={detail}")

if failed:
    print(f"check-editor-1m: FAILED ({failed} mode(s))")
    sys.exit(1)
print("check-editor-1m: PASS" + (f" ({only})" if only else f" ({len(THR)} modes)"))
PY
