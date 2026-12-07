#!/usr/bin/env sh
# 全量须经顶层：make FULL=1 <target>；禁直跑全量（资源节流）。
# core 跟随门（口径见 docs/nextpas-core-bridge.md §2.4）：
#   开发口径 = 直接消费最新 nextpas.core main，不锁 rev。本门四分工：
#     ① 检出存在性/完整性（core/src + base/test/bench 三 facade）缺失即红；
#     ② 记录 NEXTPAS_CORE.rev 三键（origin/rev/date）可解析，缺/坏即红（发布取码依赖）；
#     ③ 检出事实（rev/branch/date/src 脏数 + 相对 origin/main 领先落后）打印并写
#        build/core-head.txt 证据。
#     ④ **能力硬门（T-01）**：本仓消费的 core 能力（scripts/core-required-symbols.txt）必须在
#        检出里存在；缺任一 → 红（含「缺什么 + 需要哪个 rev + 怎么修」）。这是 G-02 的正面修法：
#        「app 已消费、缺省检出无该能力」必须在门禁期拦下，而不是留给编译期。
#        实现两臂（预算 ≤200 ms，实测见 build/logs/t01-verify-*.txt）：单元臂＝
#        `<core>/src/<unit>.pas` 存在性 + 该文件内声明串；符号臂＝先在同一批文件里找，残留才全树
#        扫 `*.pas`/`*.inc`；符号用 `-w` 卡词边界（防 `TAgentError` 被 `TAgentErrorCode` 前缀误命中）。
#   HEAD 与记录 rev 不一致属常态（记录 = 最近一次全量验证点），只报 note，永不因此红。
#   CRLF 容错：记录文件在 Windows 检出（autocrlf）下可能变 CRLF，三键解析剥尾 CR（.gitattributes 另钉 LF）。
# 用法: sh scripts/check-core.sh [nextpas-core-root]
#   root 缺省取 $NEXTPAS_CORE，否则专用 main 检出，再退 sibling ../nextPas/core、$HOME/projects/nextPas/core。
#   清单可覆盖：CORE_REQUIRED_SYMBOLS=<path>（负向自检接缝，见 T-01 卡）。
set -u

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
REVFILE="$ROOT/NEXTPAS_CORE.rev"
fail=0
TABX=$(printf '\t')

# 临时区（能力门的一次性扫描文件）；EXIT/INT/TERM 一律清理，且不改变本脚本退出码。
TMPD=$(mktemp -d "${TMPDIR:-/tmp}/check-core.XXXXXX" 2>/dev/null) || TMPD=""
trap 'if [ -n "${TMPD:-}" ]; then rm -rf "$TMPD"; fi' EXIT INT TERM

say() { printf '%s\n' "$*"; }
bad() { printf 'FAIL: %s\n' "$*"; fail=1; }

# core 检出解析（脚本侧单源＝scripts/core-resolve.sh，与 Makefile 缺省链同序）
if [ "${1:-}" != "" ]; then
  CORE="$1"
elif [ "${NEXTPAS_CORE:-}" != "" ]; then
  CORE="$NEXTPAS_CORE"
else
  CORE=$(sh "$ROOT/scripts/core-resolve.sh" 2>/dev/null || true)
fi
if [ -z "${CORE:-}" ]; then
  if [ -d "$ROOT/../nextPas/core/src" ]; then
    CORE="$ROOT/../nextPas/core"
  else
    CORE="$HOME/projects/nextPas/core"
  fi
fi
CORE_SRC="$CORE/src"

# 1. 存在性/完整性
[ -d "$CORE_SRC" ] || bad "nextpas.core src missing: $CORE_SRC (set NEXTPAS_CORE to the nextPas/core root)"
[ -f "$CORE_SRC/nextpas.core.base.pas" ] || bad "nextpas.core.base.pas not found under $CORE_SRC"
[ -f "$CORE_SRC/nextpas.core.test.pas" ] || bad "nextpas.core.test.pas missing"
[ -f "$CORE_SRC/nextpas.core.bench.pas" ] || bad "nextpas.core.bench.pas missing"

# 2. 记录文件三键（origin/rev/date；发布取码与离线映射读它）
rec_origin=""; rec_rev=""; rec_date=""
if [ ! -f "$REVFILE" ]; then
  bad "NEXTPAS_CORE.rev missing: $REVFILE (last-verified core rev record; see docs/nextpas-core-bridge.md §2.4)"
else
  # CRLF 容错：Windows 检出（autocrlf）可能给三键带尾 CR；.gitattributes 已钉 LF，此处再剥一层。
  rec_origin=$(sed -n 's/^origin=//p' "$REVFILE" | head -n 1 | tr -d '\r')
  rec_rev=$(sed -n 's/^rev=//p' "$REVFILE" | head -n 1 | tr -d '\r')
  rec_date=$(sed -n 's/^date=//p' "$REVFILE" | head -n 1 | tr -d '\r')
  if [ -z "$rec_origin" ] || printf '%s' "$rec_origin" | grep -q '[[:space:]]'; then
    bad "rev record: origin must be a non-empty URL without whitespace"
  else
    case "$rec_origin" in
      *"://"*|*"@"*) :;;
      *) bad "rev record: origin not a remote URL: $rec_origin";;
    esac
  fi
  case "$rec_rev" in
    ????????????????????????????????????????)
      case "$rec_rev" in
        *[!0-9a-f]*) bad "rev record: rev must be 40 lowercase hex chars";;
      esac;;
    *) bad "rev record: rev must be 40 lowercase hex chars (full hash, no branch/abbrev)";;
  esac
  case "$rec_date" in
    [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]) :;;
    *) bad "rev record: date must be YYYY-MM-DD";;
  esac
fi

# 3. 检出事实（报告 + 证据；报告式不等断言）
head=""; branch=""; cdate=""; dirty=""; diverge=""
if [ ! -d "$CORE_SRC" ]; then
  say "note: core src missing, checkout facts skipped"
elif ! command -v git >/dev/null 2>&1; then
  say "note: git not found; checkout facts skipped"
else
  if git -C "$CORE_SRC" rev-parse --git-dir >/dev/null 2>&1; then
    head=$(git -C "$CORE_SRC" rev-parse HEAD 2>/dev/null || true)
    branch=$(git -C "$CORE_SRC" rev-parse --abbrev-ref HEAD 2>/dev/null || true)
    cdate=$(git -C "$CORE_SRC" log -1 --format=%cd --date=short 2>/dev/null || true)
    dirty=$(git -C "$CORE_SRC" status --porcelain -- . 2>/dev/null | wc -l | tr -d ' ')
    diverge=$(git -C "$CORE_SRC" rev-list --left-right --count origin/main...HEAD 2>/dev/null || true)
  else
    say "note: no git metadata under $CORE_SRC (archive/export tree); rev/branch/date unknown"
    head="none"; branch="none"; cdate="none"; dirty="unknown"
  fi
fi
if [ -z "$head" ]; then head="none"; fi
if [ -z "$branch" ]; then branch="none"; fi
if [ -z "$cdate" ]; then cdate="none"; fi
if [ -z "$dirty" ]; then dirty="none"; fi
if [ -z "$diverge" ]; then diverge="none"; fi
dirty_src=$(printf '%s' "$dirty" | cut -f1)
behind=$(printf '%s' "$diverge" | cut -f1)
ahead=$(printf '%s' "$diverge" | cut -f2)

say "core src         : $CORE_SRC"
say "checkout rev     : $head"
say "checkout branch  : $branch (date $cdate)"
say "src dirty files  : $dirty_src"
if [ "$behind" = "none" ] || [ "$ahead" = "none" ]; then
  say "vs origin/main   : unknown (origin/main ref absent in this checkout)"
else
  say "vs origin/main   : behind $behind / ahead $ahead"
fi
say "recorded rev     : ${rec_rev:-none} (${rec_date:-none})"
if [ "$head" != "none" ] && [ -n "$rec_rev" ] && [ "$head" != "$rec_rev" ]; then
  if [ "${CORE_PIN:-}" = "1" ]; then
    bad "CORE_PIN=1: checkout rev $head != recorded rev $rec_rev (checkout the recorded rev or refresh with make core-record after a green FULL run)"
  else
    say "note: checkout != recorded rev (expected: record = last verified point; refresh after a green FULL run: make core-record)"
  fi
fi
if [ "${CORE_PIN:-}" = "1" ] && [ "${dirty_src:-0}" != "0" ] && [ "$dirty_src" != "unknown" ]; then
  bad "CORE_PIN=1: core src has $dirty_src dirty files (release build requires a clean core checkout)"
fi

# 4. 能力硬门（T-01）：本仓消费的 core 能力必须在检出里存在
#    清单第 1 列＝固定串（`unit nextpas.core.x;` 或符号名），第 2 列 rev 仅 advisory 追溯。
#    两臂实现（预算 ≤200 ms；实测 gate total 见 build/logs/t01-verify-*.txt）：
#      单元臂＝`<core>/src/<unit>.pas` 存在性（与编译器同口径：-Fu 路径上找 <unit>.pas）
#             + 该文件内声明串（一次批量 grep，读 91 文件 ≈3.6 MB，≈8 ms）。
#      符号臂＝先在单元臂同一批文件里找（≈11 ms；符号多在其归属单元里）→ 残留符号才全树扫
#             `*.pas`/`*.inc`（≈150 ms；常态残留 0 ⇒ 零成本）。符号一律 `-w` 卡词边界。
#    为什么不用 `git grep`：本机实测 `git grep -o -F -f`（121 串）0.66 s，超卡预算 3×；
#    GNU `grep -F -f` 同树 0.14 s，且「有/无 git 元数据」同一形态（导出树不再另走分支）。
#    缺项比对＝整行集合运算（一次 awk），不逐条 fork；报错文本点名「缺什么 + 需要哪个 rev + 怎么修」。
SYMFILE=${CORE_REQUIRED_SYMBOLS:-$ROOT/scripts/core-required-symbols.txt}
sym_total=0; sym_missing=0; sym_mode="skipped"; unit_n=0; sym_n=0
if [ ! -f "$SYMFILE" ]; then
  bad "capability list missing: $SYMFILE (app 消费的 core 能力清单；口径见 docs/nextpas-core-bridge.md §2.4)"
elif [ ! -d "$CORE_SRC" ]; then
  say "note: capability gate skipped (core src missing)"
elif [ -z "$TMPD" ]; then
  bad "capability gate: cannot create temp dir (mktemp -d failed)"
else
  # 过滤注释/空行；entries 保留三列（pat/rev/note）供报错，pats 只取固定串供扫描。
  awk -F"$TABX" '/^[[:space:]]*#/ { next } /^[[:space:]]*$/ { next } $1 != "" { print }' "$SYMFILE" > "$TMPD/entries"
  sym_total=$(wc -l < "$TMPD/entries" | tr -d ' ')
  if [ "$sym_total" -eq 0 ]; then
    bad "capability list has no entries: $SYMFILE"
  else
    sym_mode="units+symbols"
    awk -F"$TABX" '$1 ~ /^unit / { print $1 }' "$TMPD/entries" | LC_ALL=C sort -u > "$TMPD/unitpats"
    awk -F"$TABX" '$1 !~ /^unit / { print $1 }' "$TMPD/entries" | LC_ALL=C sort -u > "$TMPD/sympats"
    unit_n=$(wc -l < "$TMPD/unitpats" | tr -d ' ')
    sym_n=$(wc -l < "$TMPD/sympats" | tr -d ' ')

    # 单元臂 1：文件存在性（逐条 [ -f ]，无 fork）
    : > "$TMPD/unitfiles"; : > "$TMPD/files_absent"
    while IFS= read -r pat; do
      u=${pat#unit }; u=${u%;}
      if [ -f "$CORE_SRC/$u.pas" ]; then printf '%s\n' "$CORE_SRC/$u.pas" >> "$TMPD/unitfiles"
      else printf '%s\n' "$pat" >> "$TMPD/files_absent"; fi
    done < "$TMPD/unitpats"

    # 单元臂 2：声明串（一次批量 grep；xargs 分批，前提＝core 源码路径无空格）
    : > "$TMPD/found_units"
    if [ -s "$TMPD/unitfiles" ]; then
      xargs grep -hoF -f "$TMPD/unitpats" < "$TMPD/unitfiles" 2>/dev/null | LC_ALL=C sort -u > "$TMPD/found_units"
    fi

    # 符号臂 1：单元臂同一批文件（常态即覆盖全部符号 ⇒ 第二步零成本）
    : > "$TMPD/found_syms"
    if [ -s "$TMPD/unitfiles" ] && [ -s "$TMPD/sympats" ]; then
      xargs grep -hoF -w -f "$TMPD/sympats" < "$TMPD/unitfiles" 2>/dev/null | LC_ALL=C sort -u > "$TMPD/found_syms"
    fi
    # 符号臂 2：残留符号（不在单元臂文件里的）全树扫 *.pas/*.inc
    awk 'FILENAME==ARGV[1]{seen[$0]=1;next} !($0 in seen){print}' "$TMPD/found_syms" "$TMPD/sympats" > "$TMPD/syms_left"
    if [ -s "$TMPD/syms_left" ]; then
      grep -rhoF -w -f "$TMPD/syms_left" --include='*.pas' --include='*.inc' "$CORE_SRC" 2>/dev/null >> "$TMPD/found_syms"
      LC_ALL=C sort -u -o "$TMPD/found_syms" "$TMPD/found_syms"
    fi
    # 残留数为 1 时 `-f` 仍是从文件读模式集——显式传文件，无单串歧义。

    # 缺项集合（整行集合运算，一次 awk；缺项=清单 − 命中集）
    awk 'FILENAME==ARGV[1]{seen[$0]=1;next} !($0 in seen){print}' "$TMPD/found_units" "$TMPD/unitpats" > "$TMPD/miss_units"
    awk 'FILENAME==ARGV[1]{seen[$0]=1;next} !($0 in seen){print}' "$TMPD/found_syms" "$TMPD/sympats" > "$TMPD/miss_syms"
    cat "$TMPD/miss_units" "$TMPD/miss_syms" | LC_ALL=C sort -u > "$TMPD/missing"
    sym_missing=$(wc -l < "$TMPD/missing" | tr -d ' ')

    if [ "$sym_missing" -gt 0 ]; then
      # 报错文本（缺什么 + advisory rev + 说明 + 修法线索）：三类各一次 awk join，不逐条 fork
      awk 'FILENAME==ARGV[1]{a[$0]=1;next} !($0 in a){print}' "$TMPD/files_absent" "$TMPD/miss_units" > "$TMPD/decl_absent"
      : > "$TMPD/msgs"
      if [ -s "$TMPD/files_absent" ]; then
        awk -F"$TABX" 'FILENAME==ARGV[1]{m[$0]=1;next} ($1 in m){u=$1; sub(/^unit /,"",u); sub(/;$/,"",u);
          printf "core capability missing: %s%s%s；单元文件 %s.pas 不在检出里\n", $1, ($2!=""?"（advisory 期望 rev " $2 "）":""), ($3!=""?" — " $3:""), u}' \
          "$TMPD/files_absent" "$TMPD/entries" >> "$TMPD/msgs"
      fi
      if [ -s "$TMPD/decl_absent" ]; then
        awk -F"$TABX" 'FILENAME==ARGV[1]{m[$0]=1;next} ($1 in m){u=$1; sub(/^unit /,"",u); sub(/;$/,"",u);
          printf "core capability missing: %s%s%s；单元文件 %s.pas 在，但声明串不在（文件被改写？）\n", $1, ($2!=""?"（advisory 期望 rev " $2 "）":""), ($3!=""?" — " $3:""), u}' \
          "$TMPD/decl_absent" "$TMPD/entries" >> "$TMPD/msgs"
      fi
      if [ -s "$TMPD/miss_syms" ]; then
        awk -F"$TABX" 'FILENAME==ARGV[1]{m[$0]=1;next} ($1 in m){printf "core capability missing: %s%s%s\n", $1, ($2!=""?"（advisory 期望 rev " $2 "）":""), ($3!=""?" — " $3:"")}' \
          "$TMPD/miss_syms" "$TMPD/entries" >> "$TMPD/msgs"
      fi
      while IFS= read -r line; do
        [ -n "$line" ] && bad "$line"
      done < "$TMPD/msgs"
    fi
    say "capabilities     : checked $sym_total (units $unit_n + symbols $sym_n, scan $sym_mode), missing $sym_missing"
    if [ "$sym_missing" -gt 0 ]; then
      say "hint: 缺能力＝缺省检出落后，或该能力被改名/删除。修法：① core 侧补齐并落 origin/main"
      say "      （core 改动走 worktree，见 AGENTS.md #7）；② 若能力已改名，改本仓调用点并同步"
      say "      scripts/core-required-symbols.txt（清单只登记本仓真实消费面）。"
    fi
  fi
fi

mkdir -p "$ROOT/build" 2>/dev/null || true
{
  echo "core_root=$CORE_SRC"
  echo "core_rev=$head"
  echo "core_branch=$branch"
  echo "core_date=$cdate"
  echo "core_src_dirty=$dirty_src"
  echo "core_vs_origin_main=behind=$behind ahead=$ahead"
  echo "record_rev=${rec_rev:-none}"
  echo "record_date=${rec_date:-none}"
  echo "record_origin=${rec_origin:-none}"
  echo "policy=follow-latest-main"
  echo "required_symbols_checked=$sym_total"
  echo "required_symbols_units=$unit_n"
  echo "required_symbols_symbols=$sym_n"
  echo "required_symbols_missing=$sym_missing"
  echo "required_symbols_scan=$sym_mode"
  echo "required_symbols_list=$SYMFILE"
  echo "capability_gate=$(if [ "$sym_missing" -eq 0 ]; then echo pass; else echo fail; fi)"
  echo "gate=capability hard gate (symbols) + report-only (rev drift; see docs/nextpas-core-bridge.md §2.4)"
} > "$ROOT/build/core-head.txt" 2>/dev/null || say "note: cannot write build/core-head.txt"

if [ "$fail" -ne 0 ]; then
  echo "check-core: FAILED"
  exit 1
fi
say "check-core: PASS (follow latest main; checkout $head [$branch] @ $cdate, src dirty $dirty_src; record ${rec_rev:-none}; capabilities checked $sym_total = units $unit_n + symbols $sym_n [scan $sym_mode], missing $sym_missing)"
