#!/usr/bin/env sh
# 全量须经顶层：make FULL=1 <target>；禁直跑全量（资源节流）。
# worktrees.json 主表跨进程并发压测（D1 钉子 harness）
# 目标：多进程并发 Upsert 零丢更新（阈值 LOST=0，条目数 == NPROCS*NPER）。
# 原理：N 进程 × M 去重 id 并发 Upsert 同一 repo 的 worktrees.json；
#   Upsert 持 worktrees.store.lock 排他锁做读-改-写 + WriteAtomic，
#   正确时全部 id 齐全；任一缺失即 FAIL（last-writer-wins 即现形）。
# 用法：scripts/stress_store_upsert.sh [nprocs=6] [per=10]
# 退出码：0=PASS（零丢失），1=FAIL（含编译/运行/校验任一失败）。
set -u

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC_DIR="$ROOT/src"
NEXTPAS_CORE="${NEXTPAS_CORE:-$(cd "$ROOT/../nextPas/core" 2>/dev/null && pwd)}"
if [ ! -d "$NEXTPAS_CORE/src" ]; then
  if [ -d "$ROOT/../nextPas/core/src" ]; then
    NEXTPAS_CORE="$ROOT/../nextPas/core"
  # 纵深布局（grok worktree 等）退 $HOME 检出（与 Makefile 缺省、check-core.sh 同序）
  elif [ -d "$HOME/projects/nextPas/core/src" ]; then
    NEXTPAS_CORE="$HOME/projects/nextPas/core"
  fi
fi
if [ $# -ge 1 ] && [ -z "$1" ]; then echo "STRESS FAIL: nprocs 空输入" >&2; exit 2; fi
if [ $# -ge 2 ] && [ -z "$2" ]; then echo "STRESS FAIL: per 空输入" >&2; exit 2; fi
NPROCS="${1:-6}"
NPER="${2:-10}"

fail() { FAILED=1; echo "STRESS-STORE-UPSERT FAIL: $1" >&2; exit 1; }

case "$NPROCS" in ''|*[!0-9]*) echo "STRESS FAIL: nprocs 非数字/空输入: $NPROCS" >&2; exit 2 ;; esac
case "$NPER" in ''|*[!0-9]*) echo "STRESS FAIL: per 非数字/空输入: $NPER" >&2; exit 2 ;; esac
[ "$NPROCS" -ge 1 ] 2>/dev/null && [ "$NPROCS" -le 16 ] 2>/dev/null || { echo "STRESS FAIL: 非法并发数 nprocs=$NPROCS (需 1..16)" >&2; exit 2; }
[ "$NPER" -ge 1 ] 2>/dev/null && [ "$NPER" -le 100 ] 2>/dev/null || { echo "STRESS FAIL: 非法轮数 per=$NPER (需 1..100)" >&2; exit 2; }
[ "$NPROCS" -ge 1 ] 2>/dev/null || fail "nprocs>=1"
[ -d "$SRC_DIR" ] || fail "src 缺失: $SRC_DIR"
[ -f "$SRC_DIR/code888.workspace.worktree.store.pas" ] || fail "store 单元缺失"
[ -d "$NEXTPAS_CORE/src" ] || fail "NEXTPAS_CORE 缺失: $NEXTPAS_CORE (export NEXTPAS_CORE=...)"
command -v fpc >/dev/null 2>&1 || { echo "STRESS FAIL: fpc 缺二进制" >&2; exit 2; }
command -v python3 >/dev/null 2>&1 || { echo "STRESS FAIL: python3 缺二进制" >&2; exit 2; }

TMPD="$(mktemp -d "${TMPDIR:-/tmp}/store-upsert-stress-XXXXXX")" || { echo "STRESS-STORE-UPSERT FAIL: mktemp 失败" >&2; exit 2; }
FAILED=0
cleanup() { if [ "$FAILED" = "0" ]; then rm -rf "$TMPD"; else echo "STRESS evidence kept at $TMPD" >&2; fi; }
trap 'cleanup' EXIT INT TERM
REPO="$TMPD/repo"
touch "$ROOT/build/.build.lock" 2>/dev/null || true
flock -s "$ROOT/build/.build.lock" sh -c 'mkdir -p "$0/build/lib-stress"' "$ROOT" 2>/dev/null || true
LIBD="$ROOT/build/lib-stress"
if ! mkdir -p "$LIBD" 2>/dev/null; then
  LIBD="$TMPD/lib"
  mkdir -p "$REPO" "$LIBD" || fail "mkdir 失败"
else
  mkdir -p "$REPO" || fail "mkdir 失败"
  if [ ! -f "$LIBD/nextpas.core.base.ppu" ] && [ -f "$ROOT/build/lib/nextpas.core.base.ppu" ]; then
    cp -n "$ROOT/build/lib/"*.ppu "$LIBD/" 2>/dev/null || true
    cp -n "$ROOT/build/lib/"*.o "$LIBD/" 2>/dev/null || true
  fi
fi

cat > "$TMPD/upsert_worker.lpr" <<'EOF'
program upsert_worker;
{$mode objfpc}{$H+}
uses
  nextpas.core.fs,
  nextpas.core.text.conv,
  code888.workspace.worktree.store;
var
  Repo, Wid: string;
  N, J: Integer;
  Store: TWorktreeStore;
  E: TWorktreeEntry;
  Ok: Boolean;
begin
  if ParamCount < 3 then
    Halt(2);
  Repo := ParamStr(1);
  Wid := ParamStr(2);
  N := StrToIntDef(ParamStr(3), -1);
  if (Repo = '') or (Wid = '') or (N < 0) then
    Halt(2);
  Store := TWorktreeStore.Create(Repo);
  try
    Ok := True;
    for J := 0 to N - 1 do
    begin
      E.Id := 'w' + Wid + '_k' + IntToStr(Int64(J));
      E.Path := '/repo/w' + Wid + '_k' + IntToStr(Int64(J));
      E.BaseRef := 'b';
      E.Materializer := 'linked';
      E.CreatedAt := 1;
      E.LastAccessedAt := 2;
      E.WtKind := wkMain;
      E.CreatorPid := 0;
      if not Store.Upsert(E) then
        Ok := False;
    end;
    if not Ok then
      Halt(1);
  finally
    Store.Free;
  end;
end.
EOF

CORE_SRC="$NEXTPAS_CORE/src"
if ! fpc -MObjFPC -Sh -O1 -gl -FU"$LIBD" -FE"$TMPD" \
  "-Fu$SRC_DIR" "-Fu$CORE_SRC" "-Fi$CORE_SRC" \
  "-o$TMPD/upsert_worker" "$TMPD/upsert_worker.lpr" >/dev/null 2>"$TMPD/build.log"; then
  sed 's/^/worker-build: /' "$TMPD/build.log" >&2
  fail "worker 编译失败"
fi
[ -x "$TMPD/upsert_worker" ] || fail "worker 二进制缺失"

PIDS=""
i=0
while [ "$i" -lt "$NPROCS" ]; do
  "$TMPD/upsert_worker" "$REPO" "$i" "$NPER" >"$TMPD/w$i.log" 2>&1 &
  PIDS="$PIDS $!"
  i=$((i + 1))
done

BAD=0
for p in $PIDS; do
  if ! wait "$p"; then
    echo "worker pid $p 退出码非零" >&2
    BAD=$((BAD + 1))
  fi
done
i=0
while [ "$i" -lt "$NPROCS" ]; do
  if [ -s "$TMPD/w$i.log" ]; then
    echo "worker $i log:" >&2
    sed 's/^/  /' "$TMPD/w$i.log" >&2
    BAD=$((BAD + 1))
  fi
  i=$((i + 1))
done
[ "$BAD" -eq 0 ] || fail "$BAD 个 worker 异常"

EXPECTED=$((NPROCS * NPER))
export STRESS_EXPECTED="$EXPECTED" STRESS_NPROCS="$NPROCS" STRESS_NPER="$NPER"
if ! python3 - "$REPO/.code888/worktrees.json" <<'PYEOF'
import json, os, sys
store_path = sys.argv[1]
expected = int(os.environ['STRESS_EXPECTED'])
nprocs = int(os.environ['STRESS_NPROCS'])
nper = int(os.environ['STRESS_NPER'])
try:
    with open(store_path, 'r', encoding='utf-8') as f:
        doc = json.load(f)
except Exception as e:
    print('STRESS-STORE-UPSERT FAIL: store 文件不可读: %s (%s)' % (store_path, e))
    sys.exit(1)
entries = doc.get('worktrees', None)
if not isinstance(entries, list):
    print('STRESS-STORE-UPSERT FAIL: worktrees 非数组')
    sys.exit(1)
ids = set()
for e in entries:
    if isinstance(e, dict) and 'id' in e:
        ids.add(e['id'])
missing = []
for i in range(nprocs):
    for j in range(nper):
        k = 'w%d_k%d' % (i, j)
        if k not in ids:
            missing.append(k)
if missing or len(ids) != expected:
    print('STRESS-STORE-UPSERT FAIL: got=%d expected=%d missing=%d (阈值 0)' % (len(ids), expected, len(missing)))
    print('  missing 样例: %s' % (missing[:5],))
    sys.exit(1)
print('STRESS-STORE-UPSERT PASS: nprocs=%d per=%d total=%d lost=0' % (nprocs, nper, expected))
PYEOF
then
  fail "校验失败"
fi
echo "STRESS-STORE-UPSERT PASS: nprocs=$NPROCS per=$NPER total=$EXPECTED lost=0"
