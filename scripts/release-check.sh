#!/usr/bin/env sh
# 全量须经顶层：make FULL=1 <target>；禁直跑全量（资源节流）。
# 发布验收常驻门（重型）：make release-check 先跑 test-full（含 bench-check/smoke-tui/check-idle-cpu/check-server-e2e），
# 本脚本只做入口构建 + version/--help 双跑一致 + 模块门复核 + 安装路径冒烟，不重复单列重型。
# 收紧（release-gate-tighten-last）：PREFIX/DESTDIR 暂存安装 version 一致 + package tar 内容/解包/可复现 +
# core worktree 只读干净检查 + 节级红即停并打印回滚指引；禁 destructive git（无 reset --hard/-f/clean/worktree remove/prune）。
# 用法：make release-check（重型，分钟级；迭代期用轻门 make test）
set -u
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
BIN="$ROOT/build/bin/code888"
fail=0

say() { printf '%s\n' "$*"; }
# 红即停：节末 stop_if_red 发现 fail 即按回滚指引退出，不进入下一节
rollback_hint() { printf 'ROLLBACK: 红即停；先 git status --short 定位本轮变更，revert 本任务变更集后再二分（禁 destructive git）\n'; }
bad() { printf 'FAIL: %s\n' "$*"; rollback_hint; fail=1; }
stop_if_red() { if [ "$fail" -ne 0 ]; then echo "release-check: FAILED"; exit 1; fi; }

# 自建暂存统一清理（仅删本脚本 mktemp 产物；不碰 git/core 工作树内容）
inst=""; stage=""; pkgdir=""
cleanup() { [ -n "$inst" ] && [ -d "$inst" ] && rm -rf "$inst"; [ -n "$stage" ] && [ -d "$stage" ] && rm -rf "$stage"; [ -n "$pkgdir" ] && [ -d "$pkgdir" ] && rm -rf "$pkgdir"; }
trap 'cleanup' EXIT INT TERM

# 1. 入口构建：零警告零提示（强制重编入口两单元，其余用缓存）
# 良性行过滤（三类，均非编译告警）：
#   a) check-core 的 rev 漂移 note —— 脚本 108 行口径：记录 rev 只作最近验证点，漂移只报 note 不判红；
#   b) make 回显的 compile-pas 命令行 —— 含 `code888.tools.errors.pas` 子串，会被 "error" 误伤；
#   c) dep-closure 闭包生成器的 `skip unknown code888 unit` note（dep-closure.sh:299）——
#      测试 .lpr 里的非 code888 单元名，属既有良性输出；R945 前漏过滤，
#      每次触发都误报 `entry build not warning-free` 使发布门红即停。
# 过滤表达式的单点真源由 scripts/check-release-filter.sh 反向核对（双向：
# 三类良性不得命中、真 Warning/Error/Fatal/Hint 仍须命中）。
benign='^(note: checkout != recorded rev|sh scripts/compile-pas\.sh |dep-closure: note: skip unknown code888 unit)'
alert_re='warning|note:|error|fatal|hint'
touch "$ROOT/programs/code888.lpr" "$ROOT/src/code888.cli.pas"
if ! out=$(make -C "$ROOT" code888 2>&1); then
  bad "entry build failed"; printf '%s\n' "$out"
elif printf '%s\n' "$out" | grep -vE "$benign" | grep -qiE "$alert_re"; then
  bad "entry build not warning-free"; printf '%s\n' "$out" | grep -vE "$benign" | grep -iE "$alert_re"
else
  say "ok: entry build warning-free"
fi
stop_if_red

# 2. version 双跑一致 + 内容形状
v1=$("$BIN" version 2>&1); v2=$("$BIN" version 2>&1)
if [ "$v1" != "$v2" ] || [ -z "$v1" ]; then
  bad "version double-run mismatch"
elif ! printf '%s' "$v1" | grep -Eq "^code888 [0-9]+\.[0-9]+\.[0-9]+ \(phase[0-9]+\)$"; then
  bad "version shape unexpected: $v1"
else
  say "ok: version double-run identical ($v1)"
fi
stop_if_red

# 3. --help 双跑一致 + 非空
h1=$("$BIN" --help 2>&1); h2=$("$BIN" --help 2>&1)
if [ "$h1" != "$h2" ] || [ -z "$h1" ]; then
  bad "help double-run mismatch"
else
  say "ok: help double-run identical ($(printf '%s' "$h1" | wc -l) lines)"
fi
stop_if_red

# 4. 模块门 + 文档门
if make -C "$ROOT" check-modules >/dev/null 2>&1; then
  say "ok: check-modules"
else
  bad "check-modules"
fi
if make -C "$ROOT" docs-check >/dev/null 2>&1; then
  say "ok: docs-check"
else
  bad "docs-check"
fi
stop_if_red

# 5. 安装路径冒烟：拷出构建树仍可跑
inst=$(mktemp -d)
cp "$BIN" "$inst/code888"
iv=$("$inst/code888" version 2>&1)
if [ "$iv" = "$v1" ]; then
  say "ok: install-path smoke ($inst)"
else
  bad "install-path version mismatch: $iv"
fi
stop_if_red

# 5b. PREFIX/DESTDIR 暂存安装 version 一致（不改默认构建路径；异常路径走统一 trap 清理）
stage=$(mktemp -d)
if ! make -C "$ROOT" install DESTDIR="$stage" PREFIX=/usr/local >/dev/null 2>&1; then
  bad "make install DESTDIR-stage failed"
elif [ ! -x "$stage/usr/local/bin/code888" ]; then
  bad "DESTDIR-stage payload missing: $stage/usr/local/bin/code888"
else
  sv=$("$stage/usr/local/bin/code888" version 2>&1)
  if [ "$sv" = "$v1" ]; then
    say "ok: PREFIX/DESTDIR stage version identical ($sv)"
  else
    bad "DESTDIR-stage version mismatch: $sv vs $v1"
  fi
fi
stop_if_red

# 6. package tar：产物存在 + 成员齐 + 解包 version 一致 + 重打逐字节可复现
#    （Makefile 以 GZIP=-n/--sort-name/--mtime=<NEXTPAS_CORE.rev date> 固定时间戳，见 release-pack-min）
if ! make -C "$ROOT" package >/dev/null 2>&1; then
  bad "make package failed"
else
  pkg=""
  for f in "$ROOT"/build/code888-*.tar.gz; do [ -e "$f" ] && pkg="$f"; done
  if [ -z "${pkg:-}" ]; then
    bad "package tarball missing under $ROOT/build"
  else
    members=$(tar -tzf "$pkg" 2>&1)
    for m in code888 LICENSE CHANGELOG.md NEXTPAS_CORE.rev; do
      printf '%s\n' "$members" | grep -qx "$m" || bad "package member missing: $m ($pkg)"
    done
    pkgdir=$(mktemp -d)
    if ! tar -xzf "$pkg" -C "$pkgdir" 2>&1; then
      bad "package tarball extract failed: $pkg"
    elif [ ! -x "$pkgdir/code888" ]; then
      bad "package payload not executable after extract: $pkg"
    else
      pv=$("$pkgdir/code888" version 2>&1)
      if [ "$pv" = "$v1" ]; then
        say "ok: package payload version identical ($pv)"
      else
        bad "package payload version mismatch: $pv vs $v1"
      fi
    fi
    s1=$(sha256sum "$pkg" 2>/dev/null | cut -d' ' -f1)
    if ! make -C "$ROOT" package >/dev/null 2>&1; then
      bad "make package rebuild failed"
    else
      pkg2=""
      for f in "$ROOT"/build/code888-*.tar.gz; do [ -e "$f" ] && pkg2="$f"; done
      s2=$(sha256sum "$pkg2" 2>/dev/null | cut -d' ' -f1)
      if [ -n "${s1:-}" ] && [ "$s1" = "$s2" ]; then
        say "ok: package reproducible byte-identical (sha256 $s1)"
      else
        bad "package not reproducible: $s1 vs $s2"
      fi
    fi
  fi
fi
stop_if_red

# 7. core worktree 只读干净检查（禁 destructive git：本节仅 status/worktree list 读检查，
#    清理仅限本脚本自建暂存；core 侧残留 worktree 由归属方按 AGENTS.md#7 流程清理，本门只红不删）
#    发布期严格性（承 pin 时代口径）：发布包内嵌 `NEXTPAS_CORE.rev` 的 rev/date，
#    只有「干净检出 / 有 git 元数据」才保证该记录能从 origin/main 复现——脏树或 tar 树在此红属预期。
#    日常开发不受本节约束（开发口径跟随最新 main，见 docs/nextpas-core-bridge.md §2.4）。
# 解析单源：scripts/core-resolve.sh（与 Makefile `NEXTPAS_CORE ?=` 同序，
# 优先 .worktrees/code888-core-main/core 干净消费检出）。R944 前此处自带
# 一套回退到 main 本体的私有链，发布门会误判他人在途脏文件；收敛后
# 显式 $NEXTPAS_CORE 覆盖仍由解析器内部处理（最高优先）。
CORESRC=$(sh "$ROOT/scripts/core-resolve.sh" 2>/dev/null || true)
if [ -z "$CORESRC" ]; then
  bad "core root unresolved (core-resolve.sh returned empty)"
fi
COREROOT=""
if command -v git >/dev/null 2>&1 && [ -d "$CORESRC" ]; then
  COREROOT=$(git -C "$CORESRC" rev-parse --show-toplevel 2>/dev/null || true)
fi
if [ -z "${COREROOT:-}" ]; then
  bad "core root unresolved (NEXTPAS_CORE=$CORESRC)"
else
  wt_before=$(git -C "$COREROOT" worktree list 2>&1)
  if git -C "$COREROOT" status --porcelain 2>/dev/null | grep -q .; then
    git -C "$COREROOT" status --porcelain 2>/dev/null | head -n 10
    bad "core tree dirty ($COREROOT)"
  else
    say "ok: core tree clean ($COREROOT)"
  fi
  wt_after=$(git -C "$COREROOT" worktree list 2>&1)
  if [ -n "$wt_before" ] && [ "$wt_before" = "$wt_after" ]; then
    say "ok: core worktree list stable ($(printf '%s\n' "$wt_after" | wc -l) entries, read-only)"
  else
    bad "core worktree list changed during gate"
  fi
fi
stop_if_red

if [ "$fail" -ne 0 ]; then
  echo "release-check: FAILED"
  exit 1
fi
echo "release-check: PASS"
