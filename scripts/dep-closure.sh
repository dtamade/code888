#!/usr/bin/env sh
# T-58a per-target 编译闭包生成器（T-58 卡；uses 图唯一来源 scripts/uses-graph.sh，禁第二套解析）
#
# 用法:
#   sh scripts/dep-closure.sh [target] [--out <path>] [--format plain|make]
#   sh scripts/dep-closure.sh --all --format make [--prev <old-fragment>] [--out <path>]
#   sh scripts/dep-closure.sh --list-targets
#
# --all：一次解析 Makefile 与 uses 图，为每个「产物名 → lpr」输出
#   `CLOSURE_<name> := <repo 相对闭包文件，空格分隔>` 与
#   `CLOSURE_STAMP_<name> := sha256(路径+size+ns-mtime)`（T-58b Makefile include 片段）。
#   与单 target 共用同一 closure_of_roots；图只提取一次，避免 49 次重复解析。
# --prev：增量复用旧片段。结构输入（Makefile/图生成器/源文件数/目标集合）未变时，
#   按 target 指纹复用未受影响清单，只对含变更文件的 target 重求闭包（0.2–4 s）。
# target（缺省 code888）两种形态：
#   · Makefile 目标名：入口 lpr 由 Makefile 数据驱动解析（无硬编码 lpr 清单）——
#       (a) 含 .lpr 的行 → 「产物名 → lpr」映射：产物名取同行 $(BIN_DIR)/<name>
#           （如 test_session），无则取 lpr basename；code888 即由
#           `$(BIN_DIR)/code888 … $(PROG_DIR)/code888.lpr` 配方行落映射。
#       (b) `name: prereqs` 规则行 → 「目标 → 先决条件」映射；聚合目标（test-runtime /
#           test-tui / bench-phase1 …）按先决条件里的 $(BIN_DIR)/<name> 与嵌套目标名
#           递归展开，成员 lpr 全部作根；target 名按原样与 `-`→`_` 双形匹配。
#   · 显式 lpr 路径（含 `/` 或以 .lpr 结尾）：该文件即根；仓库根取最近的含 src/ 的祖先。
#
# 输出:
#   plain（缺省）：repo 相对路径一行一个（LC_ALL=C 排序），末行 `# closure: N files`
#   --format make：空格分隔单行（无注释行），供 T-58b 直接替换 Makefile:37 的 CODE888_SRC_ALL
#   --out <path> ：把打印内容同时落盘（相对路径按仓库根解析；目录自动创建）
#
# 闭包口径:
#   根 lpr --uses-graph.sh deps--> code888.* 单元 --uses-graph.sh closure--> 传递闭包 -->
#   src/<unit>.pas；另含根 lpr 自身、{$I} 引用的仓库内 .inc、lpr 目录下的本地 helper
#   单元（lpr 的非 code888 uses 名解析为 <dir>/<name>.pas，递归同目录 helper）。
#   core 单元与 FPC RTL 不入闭包（经 -Fu/-Fi 外部解析）。
# 退出码: 0 成功；2 参数/target/lpr/图失败（任一环节缺失即显式报错，不静默漏文件）
set -u

SELF_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
ROOT=$(CDPATH= cd -- "$SELF_DIR/.." && pwd)
TABX=$(printf '\t')
SRC="$ROOT/src"
GRAPH="$SELF_DIR/uses-graph.sh"
MAKEFILE="$ROOT/Makefile"

die() {
  echo "dep-closure: $1" >&2
  exit 2
}

usage() {
  cat >&2 <<'EOF'
用法:
  sh scripts/dep-closure.sh [target] [--out <path>] [--format plain|make]
  sh scripts/dep-closure.sh --all --format make [--prev <old-fragment>] [--out <path>]
  sh scripts/dep-closure.sh --list-targets
target 缺省 code888；target 可为 Makefile 目标名或显式 .lpr 路径。
--all：每个产物名两行（供 Makefile include）：`CLOSURE_<name> := <闭包文件>` +
      `CLOSURE_STAMP_<name> := <指纹>`。
--prev：复用旧片段中未受影响的 target（含变更文件的 target 才重求闭包）。
输出（plain）：repo 相对路径一行一个（排序），末行 `# closure: N files`。
EOF
}

# 绝对路径 → repo 相对路径（repo 外路径原样返回）
rel() {
  case "$1" in
    "$ROOT"/*) printf '%s' "${1#"$ROOT"/}" ;;
    *) printf '%s' "$1" ;;
  esac
}

# ---------------------------------------------------------------- Makefile 解析
# 输出 1（--mode namemap）：`产物名<TAB>repo 相对 lpr`
# 输出 1（--mode rules）  ：`目标名<TAB>先决条件（空格分隔，未展开）`
# 变量展开表取自 Makefile 自身赋值；ROOT 一律钉到真实仓库根（Makefile 里是 $(abspath .)）
scan_makefile() {
  mode="$1"
  awk -v rootabs="$ROOT" -v mode="$mode" '
    function expand(v,   i, pre, post, j, name, rounds) {
      rounds = 0
      while (rounds < 64) {
        i = index(v, "$(")
        if (i == 0) return v
        pre = substr(v, 1, i - 1)
        post = substr(v, i + 2)
        j = index(post, ")")
        if (j == 0) return v
        name = substr(post, 1, j - 1)
        post = substr(post, j + 1)
        if (name in var) v = pre var[name] post
        else return pre "$(" name ")" post
        rounds++
      }
      return v
    }
    # 从含 .lpr 的行里取出 lpr 路径 token（向左吃路径字符）
    function lpr_token(line,   p, i, head, c) {
      p = index(line, ".lpr")
      if (p == 0) return ""
      head = substr(line, 1, p - 1)
      i = length(head)
      while (i > 0) {
        c = substr(head, i, 1)
        if (c ~ /[A-Za-z0-9_.()$\/-]/) i--; else break
      }
      return substr(head, i + 1) ".lpr"
    }
    NR == FNR {
      if ($0 ~ /^[A-Za-z_][A-Za-z0-9_]*[ \t]*:?=/) {
        eq = index($0, "=")
        name = substr($0, 1, eq - 1)
        sub(/[ \t]*:?[ \t]*$/, "", name)
        if (name ~ /^[A-Z_][A-Z0-9_]*$/) {
          val = substr($0, eq + 1)
          sub(/^[ \t]*/, "", val)
          var[name] = val
        }
      }
      next
    }
    NR != FNR && FNR == 1 { var["ROOT"] = rootabs }
    mode == "rules" {
      line = $0
      if (match(line, /^[A-Za-z_][A-Za-z0-9_.-]*[ \t]*:/) == 0) next
      colon = index(line, ":")
      if (substr(line, colon + 1, 1) == "=") next   # := 赋值，不是规则
      tgt = substr(line, 1, colon - 1)
      sub(/[ \t]*$/, "", tgt)
      pre = substr(line, colon + 1)
      sub(/^[ \t]*/, "", pre)
      sub(/[ \t]*#.*$/, "", pre)
      if (pre == "") next
      if (!(tgt in rules)) rulen[tgt] = 0
      rules[tgt] = tgt
      rulen[tgt]++
      rpre[tgt, rulen[tgt]] = pre
      next
    }
    {
      line = $0
      sub(/[ \t]*#.*$/, "", line)
      tok = lpr_token(line)
      if (tok == "") {
        # .pas 程序入口（compile-pas.sh <name> <out> <root>.pas，如 examples/hello.pas）；
        # 数据驱动取 argv，不硬编码路径。单元 .pas 不会被编译配方这样直接引用。
        if (match(line, /compile-pas\.sh[ \t]+[^ \t]+[ \t]+[^ \t]+[ \t]+[^ \t]+/) == 0) next
        split(substr(line, RSTART, RLENGTH), av, /[ \t]+/)
        name = av[2]
        p = expand(av[4])
        if (p !~ /\.pas$/) next
      } else {
        p = expand(tok)
        # 名字：同行 $(BIN_DIR)/<name>；无则 lpr basename
        name = ""
        if (match(line, /\$\(BIN_DIR\)\/[A-Za-z0-9_.-]+/) > 0) {
          name = substr(line, RSTART, RLENGTH)
          sub(/.*\//, "", name)
        } else {
          name = p
          sub(/.*\//, "", name)
          sub(/\.lpr$/, "", name)
        }
      }
      if (name == "") next
      if (p !~ /^\//) p = rootabs "/" p
      sub(/^\.\//, "", p)
      if (index(p, rootabs "/") == 1) p = substr(p, length(rootabs) + 2)
      if (p ~ /^\$\(/) next    # 未展开变量，跳过
      seen[name, p] = 1
    }
    END {
      if (mode == "rules") {
        for (t in rules) {
          s = ""
          for (i = 1; i <= rulen[t]; i++) {
            if (s != "") s = s " "
            s = s rpre[t, i]
          }
          print t "\t" s
        }
      } else {
        for (k in seen) {
          split(k, a, SUBSEP)
          print a[1] "\t" a[2]
        }
      }
    }
  ' "$MAKEFILE" "$MAKEFILE" | LC_ALL=C sort -u
}

# target → 根 lpr 列表（repo 相对，去重排序）。递归展开聚合目标。
resolve_targets() {
  want="$1"
  [ -f "$MAKEFILE" ] || die "Makefile 缺失: $MAKEFILE"
  names=$(scan_makefile namemap) || die "Makefile 产物名扫描失败"
  rules=$(scan_makefile rules) || die "Makefile 规则扫描失败"
  [ -n "$names" ] || die "Makefile 未扫到任何 .lpr 产物（Makefile 形态变更？）"

  lookup_name() {
    printf '%s\n' "$names" | awk -F'\t' -v k="$1" '$1 == k { print $2 }'
  }
  lookup_rule() {
    printf '%s\n' "$rules" | awk -F'\t' -v k="$1" '$1 == k { print $2 }'
  }

  queue="$want"
  case "$want" in *-*) queue="$queue $(printf '%s' "$want" | tr '-' '_')" ;; esac
  visited=""
  roots=""
  while [ -n "$queue" ]; do
    set -- $queue
    t="$1"
    shift
    queue="$*"
    case " $visited " in *" $t "*) continue ;; esac
    visited="$visited $t"
    # 直接命中产物名
    hit=$(lookup_name "$t")
    [ -n "$hit" ] && roots="$roots $hit"
    # 规则先决条件展开
    pre=$(lookup_rule "$t")
    [ -z "$pre" ] && continue
    for tok in $pre; do
      case "$tok" in
        *'.lpr'*)
          e=$(printf '%s' "$tok" | sed -e "s|\$(ROOT)|$ROOT|g" -e "s|\$(PROG_DIR)|$ROOT/programs|g" \
            -e "s|\$(TEST_DIR)|$ROOT/tests/phase1|g" -e "s|\$(PROTO_TEST_DIR)|$ROOT/tests/protocol|g" \
            -e "s|\$(SESS_TEST_DIR)|$ROOT/tests/session|g")
          case "$e" in
            /*) roots="$roots $(rel "$e")" ;;
            *)  roots="$roots $e" ;;
          esac
          ;;
        *'$(BIN_DIR)'*|*'$(BENCH_LIB_DIR)'*)
          n=$(printf '%s' "$tok" | sed -e 's|.*/||')
          h=$(lookup_name "$n")
          [ -n "$h" ] && roots="$roots $h"
          ;;
        *'$('*) : ;;
        *)
          case " $visited " in *" $tok "*) ;; *) queue="$queue $tok" ;; esac
          ;;
      esac
    done
  done
  printf '%s\n' $roots | LC_ALL=C sort -u
}

# ---------------------------------------------------------------- 闭包
EDGES_FILE=""
NAMES_TMP=""
ALL_OUT_TMP=""
BATCH_DIR=""
cleanup() {
  [ -n "$EDGES_FILE" ] && rm -f "$EDGES_FILE"
  [ -n "$NAMES_TMP" ] && rm -f "$NAMES_TMP"
  [ -n "$ALL_OUT_TMP" ] && rm -f "$ALL_OUT_TMP"
  [ -n "$BATCH_DIR" ] && rm -rf "$BATCH_DIR"
  [ -n "${WORK:-}" ] && rm -rf "$WORK"
  return 0
}
trap cleanup EXIT INT TERM

need_graph() {
  [ -f "$GRAPH" ] || die "uses 图提取器缺失: $GRAPH（唯一提取源，缺失即无法生成闭包）"
  if [ -z "$EDGES_FILE" ]; then
    EDGES_FILE=$(mktemp "${TMPDIR:-/tmp}/dep-closure-edges.XXXXXX") || die "mktemp 失败"
    sh "$GRAPH" edges "$ROOT" > "$EDGES_FILE" || die "uses-graph.sh edges 失败: $ROOT"
  fi
}

# 目录下的本地 helper 单元（非 code888 的 uses 名 → <dir>/<name>.pas）；同目录递归。
local_helper_of() {   # $1=目录 $2=token
  d="$1"; tok="$2"
  [ -f "$d/$tok.pas" ] && printf '%s\n' "$d/$tok.pas"
}

# 主闭包计算：$@ = 根 lpr 绝对路径；stdout = repo 相对文件清单（排序去重）
closure_of_roots() {
  need_graph
  # 批量模式（--all）每 target 复用同一进程：上一轮工作区先清掉，避免临时目录堆积。
  [ -n "${WORK:-}" ] && rm -rf "$WORK"
  WORK=$(mktemp -d "${TMPDIR:-/tmp}/dep-closure-work.XXXXXX") || die "mktemp -d 失败"
  : > "$WORK/files"
  for lpr in "$@"; do
    [ -f "$lpr" ] || die "lpr 不存在: $(rel "$lpr")"
    dir=${lpr%/*}
    printf '%s\n' "$lpr" >> "$WORK/files"
    seeds=""
    deps=$(sh "$GRAPH" deps "$lpr" "$ROOT") || die "uses-graph.sh deps 失败: $(rel "$lpr")"
    for tok in $deps; do
      case "$tok" in
        code888.*)
          if [ -f "$SRC/$tok.pas" ]; then
            seeds="$seeds $tok"
          else
            # 字符串字面量/测试数据里的伪 unit（如 test_runner 断言 'code888.tui.scrollback'）：
            # 闭包只收可编译单元；若确为漏登记 uses，fpc 会在该 target 编译期显式报错。
            echo "dep-closure: note: skip unknown code888 unit '$tok' ($(rel "$lpr"))" >&2
          fi
          ;;
        nextpas.core.*|Classes|SysUtils|Math|StrUtils|DateUtils|Process) : ;;
        *) # 同目录 helper 单元（tests/<dir>/xxx.pas 等）
          h=$(local_helper_of "$dir" "$tok")
          [ -n "$h" ] && printf '%s\n' "$h" >> "$WORK/helpers" ;;
      esac
    done
    [ -n "$seeds" ] || {
      # core-only 探针（如 e3t7_stat_probe）：没有 app 单元可入闭包，闭包 = lpr 自身；
      # 该 target 的编译配方用 $(CODE888_SRC_ALL) 兜底，不因无播种而失败。
      echo "dep-closure: note: lpr 无 code888 单元播种（core-only）: $(rel "$lpr")" >&2
      continue
    }
    # 传递闭包（USES_GRAPH_EDGES 复用同一张图，禁二次解析）
    if ! USES_GRAPH_EDGES="$EDGES_FILE" sh "$GRAPH" closure $seeds "$ROOT" >> "$WORK/units"; then
      echo "dep-closure: uses-graph.sh closure 失败: $(rel "$lpr")" >&2
      return 2
    fi
  done
  # helper 工作队列（lpr → helper → helper 递归；helper 依赖的 code888 单元并入播种）
  : > "$WORK/pending"
  [ -f "$WORK/helpers" ] && LC_ALL=C sort -u "$WORK/helpers" > "$WORK/pending"
  while [ -s "$WORK/pending" ]; do
    h=$(head -n 1 "$WORK/pending")
    sed '1d' "$WORK/pending" > "$WORK/pending.tmp" && mv "$WORK/pending.tmp" "$WORK/pending"
    [ -n "$h" ] || continue
    printf '%s\n' "$h" >> "$WORK/files"
    hd=${h%/*}
    hdeps=$(sh "$GRAPH" deps "$h" "$ROOT") || die "uses-graph.sh deps 失败: $(rel "$h")"
    more=""
    for tok in $hdeps; do
      case "$tok" in
        code888.*) [ -f "$SRC/$tok.pas" ] && more="$more $tok" ;;
        nextpas.core.*|Classes|SysUtils|Math|StrUtils|DateUtils|Process) : ;;
        *)
          x=$(local_helper_of "$hd" "$tok")
          if [ -n "$x" ] && ! grep -qxF "$x" "$WORK/pending" 2>/dev/null \
             && ! grep -qxF "$x" "$WORK/files" 2>/dev/null; then
            printf '%s\n' "$x" >> "$WORK/pending"
          fi
          ;;
      esac
    done
    if [ -n "$more" ]; then
      USES_GRAPH_EDGES="$EDGES_FILE" sh "$GRAPH" closure $more "$ROOT" >> "$WORK/units" \
        || die "uses-graph.sh closure 失败: $(rel "$h")"
    fi
  done
  if [ -s "$WORK/units" ]; then
    LC_ALL=C sort -u "$WORK/units" | while IFS= read -r u; do
      [ -n "$u" ] || continue
      if [ -f "$SRC/$u.pas" ]; then printf '%s\n' "$SRC/$u.pas" >> "$WORK/files"
      else echo "dep-closure: 闭包内单元未登记: $u" >&2; return 2; fi
    done || return 2
  fi
  # {$I} 引用（仓库内）：一次 grep 全量命中，逐个按 源文件目录 → src → 仓库根 解析
  LC_ALL=C sort -u "$WORK/files" > "$WORK/files.u"
  if [ "${INCLUDE_INCS:-1}" = "1" ]; then
    # shellcheck disable=SC2046
    if grep -oH -E '\{\$I(NCLUDE)?[ \t]+[^}]*\}' $(cat "$WORK/files.u") > "$WORK/incs" 2>/dev/null; then
      while IFS= read -r line; do
        f=${line%%:*}
        tok=${line#*:}
        tok=$(printf '%s' "$tok" | sed -e 's/^{\$I\(NCLUDE\)\{0,1\}[ \t]*//' -e 's/[ \t]*}$//')
        [ -n "$tok" ] || continue
        case "$tok" in /*) cand="$tok" ;; *) cand="" ;; esac
        for base in "${f%/*}" "$SRC" "$ROOT"; do
          [ -f "$base/$tok" ] && { cand="$base/$tok"; break; }
        done
        [ -n "$cand" ] && case "$cand" in "$ROOT"/*) printf '%s\n' "$cand" >> "$WORK/files" ;; esac
      done < "$WORK/incs"
    fi
  fi
  LC_ALL=C sort -u "$WORK/files" | while IFS= read -r f; do
    rel "$f"
    echo
  done
}

cmd_list() {
  target=""
  format="plain"
  out=""
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --format)
        [ "$#" -ge 2 ] || die "--format 缺参数"
        format="$2"; shift 2 ;;
      --format=*) format="${1#--format=}"; shift ;;
      --out)
        [ "$#" -ge 2 ] || die "--out 缺参数"
        out="$2"; shift 2 ;;
      --out=*) out="${1#--out=}"; shift ;;
      -*) die "未知参数: $1（用法见 --help）" ;;
      *)
        [ -z "$target" ] || die "多余参数: $1"
        target="$1"; shift ;;
    esac
  done
  case "$format" in plain|make) ;; *) die "未知 --format: $format（plain|make）" ;; esac
  target=${target:-code888}

  roots=""
  case "$target" in
    */*|*.lpr)
      # 显式 lpr 路径：root 取最近的含 src/ 的祖先
      [ -f "$target" ] || die "lpr 不存在: $target"
      d=${target%/*}
      lpr="$(CDPATH= cd -- "$d" && pwd)/${target##*/}"
      up=$lpr
      while [ "$up" != "/" ] && [ ! -d "$up/src" ]; do up=${up%/*}; done
      [ -d "$up/src" ] || die "找不到含 src/ 的仓库根（lpr=$target）"
      if [ "$up" != "$ROOT" ]; then
        ROOT="$up"; SRC="$ROOT/src"; MAKEFILE="$ROOT/Makefile"
        case "$lpr" in "$ROOT"/*) r=$(rel "$lpr") ;; *) r="$lpr" ;; esac
      else
        r=$(rel "$lpr")
      fi
      roots="$r"
      ;;
    *)
      roots=$(resolve_targets "$target") || exit 2
      ;;
  esac
  [ -n "$roots" ] || die "target 未解析到任何 lpr: $target（Makefile 里无对应产物/规则，或不是 .lpr 路径）"

  abs=""
  for r in $roots; do
    case "$r" in /*) abs="$abs $r" ;; *) abs="$abs $ROOT/$r" ;; esac
  done
  # shellcheck disable=SC2086
  files=$(closure_of_roots $abs) || exit 2
  [ -n "$files" ] || die "闭包为空: target=$target"
  n=$(printf '%s\n' $files | grep -c .)

  if [ "$format" = "make" ]; then
    text=$(printf '%s ' $files | sed 's/ $//')
  else
    text=$(printf '%s\n' $files)
    text="$text
# closure: $n files"
  fi
  printf '%s\n' "$text"
  if [ -n "$out" ]; then
    case "$out" in /*) ;; *) out="$ROOT/$out" ;; esac
    mkdir -p "$(dirname -- "$out")" || die "创建输出目录失败: $(dirname -- "$out")"
    printf '%s\n' "$text" > "$out" || die "写文件失败: $out"
  fi
}

# 批量片段（T-58b）：一次图提取，输出每个产物名的闭包变量 + 闭包指纹。
# 增量复用：--prev 旧片段若目标集合/源文件数/Makefile/图生成器未变，则按「旧闭包文件的
# stat 指纹（路径+size+ns-mtime）」逐 target 判定——未受影响的 target 直接复用旧清单，
# 只有含变更文件的 target 重新求闭包。内容/uses 改动均使所在 target 重算，正确性不降。
cmd_all() {
  format=""
  out=""
  prev=""
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --format)
        [ "$#" -ge 2 ] || die "--format 缺参数"
        format="$2"; shift 2 ;;
      --format=*) format="${1#--format=}"; shift ;;
      --out)
        [ "$#" -ge 2 ] || die "--out 缺参数"
        out="$2"; shift 2 ;;
      --out=*) out="${1#--out=}"; shift ;;
      --prev)
        [ "$#" -ge 2 ] || die "--prev 缺参数"
        prev="$2"; shift 2 ;;
      --prev=*) prev="${1#--prev=}"; shift ;;
      -*) die "未知参数: $1（用法见 --help）" ;;
      *) die "--all 不接受位置参数: $1" ;;
    esac
  done
  case "$format" in
    ''|make) : ;;
    plain) die "--all 只支持 --format make（变量片段）" ;;
    *) die "未知 --format: $format（make）" ;;
  esac

  cd "$ROOT" || die "无法进入仓库根: $ROOT"
  names=$(scan_makefile namemap) || die "Makefile 产物名扫描失败"
  [ -n "$names" ] || die "Makefile 未扫到任何 .lpr 产物（Makefile 形态变更？）"
  dup=$(printf '%s\n' "$names" | cut -f1 | LC_ALL=C sort | uniq -d)
  [ -z "$dup" ] || die "产物名重复（无法生成唯一闭包变量）: $(printf '%s ' $dup)"
  need_graph

  NAMES_TMP=$(mktemp "${TMPDIR:-/tmp}/dep-closure-names.XXXXXX") || die "mktemp 失败"
  ALL_OUT_TMP=$(mktemp "${TMPDIR:-/tmp}/dep-closure-all.XXXXXX") || die "mktemp 失败"
  BATCH_DIR=$(mktemp -d "${TMPDIR:-/tmp}/dep-closure-batch.XXXXXX") || die "mktemp -d 失败"
  printf '%s\n' "$names" > "$NAMES_TMP"
  : > "$ALL_OUT_TMP"

  src_count=$(find "$ROOT/src" "$ROOT/tests" "$ROOT/benchmarks" "$ROOT/programs" -type f \
    \( -name '*.pas' -o -name '*.inc' -o -name '*.lpr' \) 2>/dev/null | grep -c .)

  # 旧片段：路径归一 + 可复用性前置判定（任一结构输入变了就整体重算）。
  old=""
  if [ -n "$prev" ]; then
    case "$prev" in /*) old="$prev" ;; *) old="$ROOT/$prev" ;; esac
    [ -f "$old" ] || old=""
  fi
  force_all=0
  if [ -z "$old" ]; then
    force_all=1
  else
    [ "$MAKEFILE" -nt "$old" ] && force_all=1
    [ "$GRAPH" -nt "$old" ] && force_all=1
    [ "$SELF_DIR/dep-closure.sh" -nt "$old" ] && force_all=1
    old_count=$(sed -n 's/^# sources: //p' "$old" | head -n 1)
    [ "$old_count" = "$src_count" ] || force_all=1
    newvars=$(printf '%s\n' "$names" | cut -f1 | sed 's/[^A-Za-z0-9_]/_/g' | LC_ALL=C sort -u)
    oldvars=$(awk -F' := ' '/^CLOSURE_[A-Za-z0-9_]* :=/ && $1 !~ /^CLOSURE_STAMP_/ { sub(/^CLOSURE_/, "", $1); print $1 }' "$old" | LC_ALL=C sort -u)
    [ "$newvars" = "$oldvars" ] || force_all=1
  fi

  # 指纹：manifest（相对路径 + size + ns-mtime）→ sha256；一批 target 共用一次 awk + 一次 sha256sum。
  # $1 = 源目录（内含 <key>.files）；$2 = manifest 输出目录；写入 <key>.manifest（缺失文件标 MISSING）。
  make_manifests() {
    mkdir -p "$2" || die "mkdir 失败: $2"
    # shellcheck disable=SC2046
    awk -F'\t' -v statf="$BATCH_DIR/statmap" -v outdir="$2" '
      FILENAME == statf { st[$1] = $2 "\t" $3; next }
      {
        n = FILENAME; sub(/.*\//, "", n); sub(/\.files$/, "", n)
        if ($0 in st) print $0 "\t" st[$0] > (outdir "/" n ".manifest")
        else print $0 "\tMISSING" > (outdir "/" n ".manifest")
      }
    ' "$BATCH_DIR/statmap" "$1"/*.files
  }

  # 读取 manifest 目录下的 sha256，输出 `key<TAB>hash`。
  hash_manifests() {
    # shellcheck disable=SC2046
    ( cd "$1" && sha256sum $(printf '%s\n' *.manifest) ) | awk '
      { n = $2; sub(/^.*\//, "", n); sub(/\.manifest$/, "", n); print n "\t" $1 }
    '
  }

  mkdir -p "$BATCH_DIR/old"
  dirty_list=" "
  if [ "$force_all" = 0 ]; then
    awk -F' := ' '/^CLOSURE_[A-Za-z0-9_]* :=/ && $1 !~ /^CLOSURE_STAMP_/ { sub(/^CLOSURE_/, "", $1); print $1 "\t" $2 }' "$old" > "$BATCH_DIR/old.raw"
    while IFS="$TABX" read -r var files; do
      [ -n "$var" ] || continue
      printf '%s\n' $files > "$BATCH_DIR/old/$var.files"
    done < "$BATCH_DIR/old.raw"
    sed -n 's/^CLOSURE_STAMP_\([A-Za-z0-9_]*\) := \(.*\)$/\1\t\2/p' "$old" > "$BATCH_DIR/old.stamps"
    cat "$BATCH_DIR"/old/*.files | LC_ALL=C sort -u > "$BATCH_DIR/old.union"
    : > "$BATCH_DIR/statmap"
    if [ -s "$BATCH_DIR/old.union" ]; then
      # shellcheck disable=SC2046
      stat -c '%n	%s	%y' $(sed "s|^|$ROOT/|" "$BATCH_DIR/old.union") 2>/dev/null | sed "s|^$ROOT/||" >> "$BATCH_DIR/statmap" || true
    fi
    make_manifests "$BATCH_DIR/old" "$BATCH_DIR/oldman"
    hash_manifests "$BATCH_DIR/oldman" > "$BATCH_DIR/old.hashes"
    # 旧指纹 vs 当前 stat 指纹：一次 awk 求出全部脏 target（含旧片段缺指纹者）。
    awk -F'\t' '
      FILENAME == ARGV[1] { old[$1] = $2; next }
      { if (($1 in old) && old[$1] == $2) next; print $1 }
    ' "$BATCH_DIR/old.stamps" "$BATCH_DIR/old.hashes" > "$BATCH_DIR/dirty"
    while IFS= read -r var; do
      [ -n "$var" ] && dirty_list="$dirty_list$var "
    done < "$BATCH_DIR/dirty"
  fi

  # 阶段 1：逐 target 复用或重算 uses 闭包（暂不展开 {$I}；跨 target 共用一次 inc 扫描）。
  : > "$BATCH_DIR/index"
  idx=0
  any_recomputed=0
  recomp=""
  while IFS="$TABX" read -r name lpr; do
    [ -n "$name" ] || continue
    case "$lpr" in /*) abs="$lpr" ;; *) abs="$ROOT/$lpr" ;; esac
    idx=$((idx + 1))
    var=$(printf '%s' "$name" | sed 's/[^A-Za-z0-9_]/_/g')
    if [ "$force_all" = 0 ] && [ -f "$BATCH_DIR/old/$var.files" ]; then
      case "$dirty_list" in
        *" $var "*) ;;   # 含变更文件 → 重算
        *)
          cp "$BATCH_DIR/old/$var.files" "$BATCH_DIR/$idx.files"
          printf '%s\t%s\n' "$idx" "$name" >> "$BATCH_DIR/index"
          continue ;;
      esac
    fi
    any_recomputed=1
    recomp="$recomp $idx"
    INCLUDE_INCS=0
    files=$(closure_of_roots "$abs") || exit 2
    INCLUDE_INCS=1
    [ -n "$files" ] || die "闭包为空: $name（$lpr）"
    printf '%s\n' $files > "$BATCH_DIR/$idx.files"
    printf '%s\t%s\n' "$idx" "$name" >> "$BATCH_DIR/index"
  done < "$NAMES_TMP"

  # 阶段 2：仅对重算 target 做 {$I} 展开（复用 target 的旧清单本就含 inc）。
  # incmap 支持嵌套 {$I}：每轮只扫描上一轮新发现的 inc 文件，最多 4 轮。
  if [ "$any_recomputed" = 1 ]; then
    : > "$BATCH_DIR/incmap"
    : > "$BATCH_DIR/scan"
    for i in $recomp; do
      while IFS= read -r f; do
        printf '%s/%s\n' "$ROOT" "$f"
      done < "$BATCH_DIR/$i.files"
    done > "$BATCH_DIR/scan"
    LC_ALL=C sort -u -o "$BATCH_DIR/scan" "$BATCH_DIR/scan"
    round=0
    while [ -s "$BATCH_DIR/scan" ] && [ "$round" -lt 4 ]; do
      round=$((round + 1))
      # shellcheck disable=SC2046
      grep -oH -E '\{\$I(NCLUDE)?[ \t]+[^}]*\}' $(cat "$BATCH_DIR/scan") > "$BATCH_DIR/incs" 2>/dev/null || true
      while IFS= read -r line; do
        f=${line%%:*}
        tok=${line#*:}
        tok=$(printf '%s' "$tok" | sed -e 's/^{\$I\(NCLUDE\)\{0,1\}[ \t]*//' -e 's/[ \t]*}$//')
        [ -n "$tok" ] || continue
        case "$tok" in /*) cand="$tok" ;; *) cand="" ;; esac
        for base in "${f%/*}" "$SRC" "$ROOT"; do
          [ -f "$base/$tok" ] && { cand="$base/$tok"; break; }
        done
        if [ -n "$cand" ]; then
          case "$cand" in "$ROOT"/*) printf '%s\t%s\n' "$(rel "$f")" "$(rel "$cand")" >> "$BATCH_DIR/incmap" ;; esac
        fi
      done < "$BATCH_DIR/incs"
      LC_ALL=C sort -u -o "$BATCH_DIR/incmap" "$BATCH_DIR/incmap"
      # 下一轮：只扫新出现的 inc 文件（找嵌套 include）。
      awk -F'\t' -v root="$ROOT" '{ print root "/" $2 }' "$BATCH_DIR/incmap" \
        | LC_ALL=C sort -u > "$BATCH_DIR/incfiles"
      : > "$BATCH_DIR/next"
      comm -13 "$BATCH_DIR/scan" "$BATCH_DIR/incfiles" 2>/dev/null \
        | while IFS= read -r f; do
            case "$f" in *.inc) printf '%s\n' "$f" ;; esac
          done > "$BATCH_DIR/next" || true
      mv "$BATCH_DIR/next" "$BATCH_DIR/scan"
    done

    # 回填 inc（含嵌套）并排序（重算 target）。
    for i in $recomp; do
      snap="$BATCH_DIR/$i.files"
      awk -F'\t' -v snap="$snap" '
        FILENAME == snap { seen[$0] = 1; order[++n] = $0; next }
        { inc[$1] = inc[$1] " " $2 }
        END {
          for (k = 1; k <= n; k++) {
            f = order[k]
            if (!(f in inc)) continue
            m = split(inc[f], a, " ")
            for (j = 1; j <= m; j++)
              if (a[j] != "" && !(a[j] in seen)) { seen[a[j]] = 1; order[++n] = a[j] }
          }
          for (k = 1; k <= n; k++) print order[k]
        }
      ' "$snap" "$BATCH_DIR/incmap" | LC_ALL=C sort -u > "$snap.new"
      mv "$snap.new" "$snap"
    done
  fi

  # 最终指纹：全量清单 union 一次性 stat，再一批 manifest + sha256。
  cat "$BATCH_DIR"/*.files | sed "s|^|$ROOT/|" | LC_ALL=C sort -u > "$BATCH_DIR/final.union"
  : > "$BATCH_DIR/statmap"
  if [ -s "$BATCH_DIR/final.union" ]; then
    # shellcheck disable=SC2046
    stat -c '%n	%s	%y' $(cat "$BATCH_DIR/final.union") 2>/dev/null | sed "s|^$ROOT/||" >> "$BATCH_DIR/statmap" || true
  fi
  make_manifests "$BATCH_DIR" "$BATCH_DIR/finalman"
  hash_manifests "$BATCH_DIR/finalman" > "$BATCH_DIR/final.hashes"

  {
    echo "# generated by scripts/dep-closure.sh --all --format make; do not edit."
    echo "# sources: $src_count"
    echo "# CLOSURE_<binary> := <repo-relative transitive uses closure (lpr + units + inc/helpers)>"
    echo "# CLOSURE_STAMP_<binary> := sha256(closure path+size+ns-mtime); enables incremental reuse"
  } >> "$ALL_OUT_TMP"
  # 单 awk 产出全部变量行：避免 80× (awk/cat/printf) 子进程。
  awk -F'\t' -v batch="$BATCH_DIR" '
    FILENAME == ARGV[1] { order[++n] = $1; name[$1] = $2; next }
    FILENAME == ARGV[2] { stamp[$1] = $2; next }
    END {
      for (k = 1; k <= n; k++) {
        i = order[k]
        if (!(i in stamp) || stamp[i] == "") {
          print "dep-closure: 闭包指纹缺失: " name[i] > "/dev/stderr"
          bad = 1
          continue
        }
        path = batch "/" i ".files"
        files = ""
        while ((getline line < path) > 0) files = files line " "
        close(path)
        sub(/ $/, "", files)
        var = name[i]
        gsub(/[^A-Za-z0-9_]/, "_", var)
        print "CLOSURE_" var " := " files
        print "CLOSURE_STAMP_" var " := " stamp[i]
      }
      if (bad) exit 3
    }
  ' "$BATCH_DIR/index" "$BATCH_DIR/final.hashes" >> "$ALL_OUT_TMP" || die "闭包片段生成失败（指纹缺失）"

  if [ -n "$out" ]; then
    case "$out" in /*) ;; *) out="$ROOT/$out" ;; esac
    mkdir -p "$(dirname -- "$out")" || die "创建输出目录失败: $(dirname -- "$out")"
    cp -f "$ALL_OUT_TMP" "$out" || die "写文件失败: $out"
  else
    cat "$ALL_OUT_TMP"
  fi
}

cmd_list_targets() {
  [ -f "$MAKEFILE" ] || die "Makefile 缺失: $MAKEFILE"
  [ -f "$GRAPH" ] || die "uses 图提取器缺失: $GRAPH"
  rules=$(scan_makefile rules) || die "Makefile 规则扫描失败"
  printf '%s\n' "$rules" | while IFS='	' read -r t _; do
    [ -n "$t" ] || continue
    case "$t" in .*) continue ;; esac
    out=$(resolve_targets "$t" 2>/dev/null) || continue
    [ -n "$out" ] || continue
    n=$(printf '%s\n' $out | grep -c .)
    printf '%s\tlprs=%s\t%s\n' "$t" "$n" "$(printf '%s ' $out)"
  done
}

cmd="${1:-}"
if [ -n "$cmd" ]; then shift; fi
case "$cmd" in
  --all|all) cmd_all "$@" ;;
  --list-targets|list-targets) cmd_list_targets ;;
  --help|-h|help) usage ;;
  '') cmd_list ;;   # 无参：target 缺省 code888（cmd_list 内 target=${target:-code888}）
  *) cmd_list "$cmd" "$@" ;;
esac
