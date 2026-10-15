#!/usr/bin/env sh
# 全量须经顶层：make FULL=1 <target>；禁直跑全量（资源节流）。
# SetMeta 跨进程并发压测（P0-G5 钉子 harness）
# 目标：多进程并发 SetMeta 零丢更新（阈值 LOST=0，meta_version == 总写次数）。
# 原理：N 进程 × M 去重 key 并发写同一 repo 的 worktrees.meta.json；
#   SetMeta 持 worktrees.meta.lock 排他锁做读-改-写 + WriteAtomic，
#   正确时所有 key 齐全且 meta_version == N*M；任一缺失/版本不符即 FAIL。
# 用法：scripts/stress_setmeta.sh [nprocs=8] [per=20]
# 退出码：0=PASS（零丢失），1=FAIL（含编译/运行/校验任一失败）。
# 只用 nextpas.core.test 外的真实 SetMeta 路径；不引公网，不碰 core main。
set -u

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC_DIR="$ROOT/src"
NEXTPAS_CORE="${NEXTPAS_CORE:-$(cd "$ROOT/../nextPas/core" 2>/dev/null && pwd)}"
if [ ! -d "$NEXTPAS_CORE/src" ]; then
  # 兼容小写 sibling 布局（Makefile 默认 $(ROOT)/../nextPas/core）
  if [ -d "$ROOT/../nextPas/core/src" ]; then
    NEXTPAS_CORE="$ROOT/../nextPas/core"
  # 纵深布局（grok worktree 等）退 $HOME 检出（与 Makefile 缺省、check-core.sh 同序）
  elif [ -d "$HOME/projects/nextPas/core/src" ]; then
    NEXTPAS_CORE="$HOME/projects/nextPas/core"
  fi
fi
if [ $# -ge 1 ] && [ -z "$1" ]; then echo "STRESS FAIL: nprocs 空输入" >&2; exit 2; fi
if [ $# -ge 2 ] && [ -z "$2" ]; then echo "STRESS FAIL: per 空输入" >&2; exit 2; fi
NPROCS="${1:-8}"
NPER="${2:-20}"

fail() { FAILED=1; echo "STRESS-SETMETA FAIL: $1" >&2; exit 1; }

case "$NPROCS" in ''|*[!0-9]*) echo "STRESS FAIL: nprocs 非数字/空输入: $NPROCS" >&2; exit 2 ;; esac
case "$NPER" in ''|*[!0-9]*) echo "STRESS FAIL: per 非数字/空输入: $NPER" >&2; exit 2 ;; esac
[ "$NPROCS" -ge 1 ] 2>/dev/null && [ "$NPROCS" -le 16 ] 2>/dev/null || { echo "STRESS FAIL: 非法并发数 nprocs=$NPROCS (需 1..16)" >&2; exit 2; }
[ "$NPER" -ge 1 ] 2>/dev/null && [ "$NPER" -le 100 ] 2>/dev/null || { echo "STRESS FAIL: 非法轮数 per=$NPER (需 1..100)" >&2; exit 2; }
[ "$NPROCS" -ge 1 ] 2>/dev/null || fail "nprocs>=1"
[ "$NPER" -ge 1 ] 2>/dev/null || fail "per>=1"
[ -d "$SRC_DIR" ] || fail "src 缺失: $SRC_DIR"
[ -f "$SRC_DIR/code888.workspace.worktree.store.pas" ] || fail "store 单元缺失"
[ -d "$NEXTPAS_CORE/src" ] || fail "NEXTPAS_CORE 缺失: $NEXTPAS_CORE (export NEXTPAS_CORE=...)"
command -v fpc >/dev/null 2>&1 || { echo "STRESS FAIL: fpc 缺二进制" >&2; exit 2; }
command -v python3 >/dev/null 2>&1 || { echo "STRESS FAIL: python3 缺二进制" >&2; exit 2; }

TMPD="$(mktemp -d "${TMPDIR:-/tmp}/setmeta-stress-XXXXXX")" || { echo "STRESS-SETMETA FAIL: mktemp 失败" >&2; exit 2; }
FAILED=0
cleanup() { if [ "$FAILED" = "0" ]; then rm -rf "$TMPD"; else echo "STRESS evidence kept at $TMPD" >&2; fi; }
trap 'cleanup' EXIT INT TERM
REPO="$TMPD/repo"
# worker 单元缓存复用 build/lib-stress（持久）：新鲜空缓存下全量重编 core
# 单元会触发 ppcx64 内部 AV（nextpas.core.text.* 编译期崩溃，见门测日志）；
# 复用持久缓存后仅增量编译 worker 本体（0.9s），语义不变（仍走真实 SetMeta）。
touch "$ROOT/build/.build.lock" 2>/dev/null || true
flock -s "$ROOT/build/.build.lock" sh -c 'mkdir -p "$0/build/lib-stress"' "$ROOT" 2>/dev/null || true
LIBD="$ROOT/build/lib-stress"
if ! mkdir -p "$LIBD" 2>/dev/null; then
  LIBD="$TMPD/lib"
  mkdir -p "$REPO" "$LIBD" || fail "mkdir 失败"
else
  mkdir -p "$REPO" || fail "mkdir 失败"
  # 首轮播种：门测顺序保证先行套件已把 core 单元编入 build/lib；
  # 干净检出下 lib-stress 为空时拷入复用，避免空缓存全量重编触发 ppcx64 AV。
  if [ ! -f "$LIBD/nextpas.core.base.ppu" ] && [ -f "$ROOT/build/lib/nextpas.core.base.ppu" ]; then
    cp -n "$ROOT/build/lib/"*.ppu "$LIBD/" 2>/dev/null || true
    cp -n "$ROOT/build/lib/"*.o "$LIBD/" 2>/dev/null || true
  fi
fi

# worker：单进程写 NPER 个去重 key（key=w<wid>_k<j>），经真实 TWorktreeStore.SetMeta。
cat > "$TMPD/setmeta_worker.lpr" <<'EOF'
program setmeta_worker;
{$mode objfpc}{$H+}
uses
  nextpas.core.fs,
  nextpas.core.text.conv,
  code888.workspace.worktree.store;
var
  Repo, Wid: string;
  N, J: Integer;
  Store: TWorktreeStore;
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
    for J := 0 to N - 1 do
      Store.SetMeta('w' + Wid + '_k' + IntToStr(Int64(J)), 'v' + Wid + '_' + IntToStr(Int64(J)));
  finally
    Store.Free;
  end;
end.
EOF

CORE_SRC="$NEXTPAS_CORE/src"
if ! fpc -MObjFPC -Sh -O1 -gl -FU"$LIBD" -FE"$TMPD" \
  "-Fu$SRC_DIR" "-Fu$CORE_SRC" "-Fi$CORE_SRC" \
  "-o$TMPD/setmeta_worker" "$TMPD/setmeta_worker.lpr" >/dev/null 2>"$TMPD/build.log"; then
  sed 's/^/worker-build: /' "$TMPD/build.log" >&2
  fail "worker 编译失败"
fi
[ -x "$TMPD/setmeta_worker" ] || fail "worker 二进制缺失"

# 并发启动 NPROCS 个 worker（每进程后台，免串行掩盖竞态；PID 逐个 wait 收退出码）。
PIDS=""
i=0
while [ "$i" -lt "$NPROCS" ]; do
  "$TMPD/setmeta_worker" "$REPO" "$i" "$NPER" >"$TMPD/w$i.log" 2>&1 &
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
# 复核：worker 日志非空即计失败（SetMeta 成功路径静默，日志兜底异常输出）。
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
if ! python3 - "$REPO/.code888/worktrees.meta.json" <<'PYEOF'
import json, os, sys
meta_path = sys.argv[1]
expected = int(os.environ['STRESS_EXPECTED'])
nprocs = int(os.environ['STRESS_NPROCS'])
nper = int(os.environ['STRESS_NPER'])
try:
    with open(meta_path, 'r', encoding='utf-8') as f:
        doc = json.load(f)
except Exception as e:
    print('STRESS-SETMETA FAIL: meta 文件不可读: %s (%s)' % (meta_path, e))
    sys.exit(1)
if not isinstance(doc, dict):
    print('STRESS-SETMETA FAIL: meta 根非对象')
    sys.exit(1)
ver = doc.get('meta_version', None)
if ver != expected:
    print('STRESS-SETMETA FAIL: meta_version=%r 期望=%d (丢 %d 次递增)' % (ver, expected, expected - (ver if isinstance(ver, int) else 0)))
    sys.exit(1)
missing = []
wrong = []
for i in range(nprocs):
    for j in range(nper):
        k = 'w%d_k%d' % (i, j)
        want = 'v%d_%d' % (i, j)
        if k not in doc:
            missing.append(k)
        elif doc[k] != want:
            wrong.append(k)
if missing or wrong:
    print('STRESS-SETMETA FAIL: missing=%d wrong=%d (阈值 0)' % (len(missing), len(wrong)))
    print('  missing 样例: %s' % (missing[:5],))
    print('  wrong 样例: %s' % (wrong[:5],))
    sys.exit(1)
print('STRESS-SETMETA PASS: nprocs=%d per=%d total=%d lost=0 meta_version=%d' % (nprocs, nper, expected, ver))
PYEOF
then
  fail "校验未通过（阈值零丢更新）"
fi

echo "STRESS-SETMETA PASS: nprocs=$NPROCS per=$NPER total=$EXPECTED lost=0"
