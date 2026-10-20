#!/usr/bin/env sh
# T-58a per-target 编译闭包生成器（T-58 卡；uses 图唯一来源 scripts/uses-graph.sh，禁第二套解析）
#
# 用法:
#   sh scripts/dep-closure.sh [target] [--out <path>] [--format plain|make]
#   sh scripts/dep-closure.sh --list-targets
#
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
  sh scripts/dep-closure.sh --list-targets
target 缺省 code888；target 可为 Makefile 目标名或显式 .lpr 路径。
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
      if (tok == "") next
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
cleanup() {
  [ -n "$EDGES_FILE" ] && rm -f "$EDGES_FILE"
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
            echo "dep-closure: 未登记单元（无 src/$tok.pas）: $(rel "$lpr") uses $tok" >&2
            return 2
          fi
          ;;
        nextpas.core.*|Classes|SysUtils|Math|StrUtils|DateUtils|Process) : ;;
        *) # 同目录 helper 单元（tests/<dir>/xxx.pas 等）
          h=$(local_helper_of "$dir" "$tok")
          [ -n "$h" ] && printf '%s\n' "$h" >> "$WORK/helpers" ;;
      esac
    done
    [ -n "$seeds" ] || { echo "dep-closure: lpr 无 code888 单元播种: $(rel "$lpr")" >&2; return 2; }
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
  --list-targets|list-targets) cmd_list_targets ;;
  --help|-h|help) usage ;;
  '') cmd_list ;;   # 无参：target 缺省 code888（cmd_list 内 target=${target:-code888}）
  *) cmd_list "$cmd" "$@" ;;
esac
