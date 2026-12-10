#!/usr/bin/env sh
# uses 图唯一来源（T-51a/T-58a 共用；禁在 check-modules.sh / dep-closure.sh 内另写第二套提取）
#
# 接口（root 缺省＝本脚本上一级目录＝仓库根；也可传 src 目录本身）：
#   sh scripts/uses-graph.sh units [root]
#       每行 `unit<TAB>相对路径`（unit＝src/*.pas 的 basename 去 .pas）
#   sh scripts/uses-graph.sh edges [root]
#       每行 `unit<TAB>dep`：单元 → 依赖名（code888.* 经归一落到已存在单元名；
#       含 nextpas.core.* 与 RTL 单元名）；自引用边已剔除；去重、LC_ALL=C 排序
#   sh scripts/uses-graph.sh closure <unit...> [root]
#       传递闭包（仅 code888 单元、含自身、去重、稳定排序）；参数末尾若是
#       含 src/ 的目录则视为 root
#   sh scripts/uses-graph.sh deps <file> [root]
#       单个 .pas/.lpr 的依赖名（同一剥离/正则；T-58a 用 lpr 播种的复用口）
#
# 环境：
#   USES_GRAPH_EDGES=<file>  已提取的边文件复用口（dep-closure.sh all 用它避免每 target 重扫）
#
# 提取语义（本脚本＝唯一提取源；check-modules.sh / dep-closure.sh 只消费，不再自带解析）：
#   1. 单遍词法剥离：{ … } / (* … *) / // 注释与 Pascal 单引号字符串（含双单引号转义）
#   2. 取词：code888\.[a-z0-9._]+ | nextpas\.core\.[a-z0-9._]+ | \b(Classes|SysUtils|Math|StrUtils|DateUtils|Process)\b
#      （字符类须含 0-9 与 _：漏 0-9 会把 code888.tools.k8 截成 code888.tools；
#        漏 _ 会把 nextpas.core.tui.widget.input_editor 截成 …widget.input——两者都会
#        造出假边并让 dep-closure 漏编译单元，见 T-51a/T-58a 证据日志）
#   3. 尾点剥离（所有依赖）：限定引用 `nextpas.core.base.TFoo` 取词止于大写，
#      会残留尾点 `nextpas.core.base.`；剥离后与真实单元名合一（规则/白名单只见真名）
#   4. code888.* 归一＝canon_code888 同形：去尾点后逐级上剥直到命中 src/<unit>.pas；
#      无命中回「去尾点原值」（与 check-modules.sh 的 UNKNOWN-DEP 口径一致）
#   注释/字符串剥离为单遍顺序扫描（ObjFPC 嵌套注释按匹配栈关闭）；历史等价性：与 check-modules.sh 旧内联
#   两阶段版全量边集逐行 diff 零差异（旧版删除前，证据 build/logs/t51a-equiv-edges.txt）。
#   自引用（unit → unit）与 check-modules.sh 主循环同形剔除（closure 仍含自身）。
# 性能：全仓单次提取约 0.2 s（deps() 两阶段版约 10 s，原因是缓冲区反复 substr）。
set -u

SELF_DIR=$(cd "$(dirname "$0")" && pwd)

usage() {
  cat >&2 <<'EOF'
用法:
  sh scripts/uses-graph.sh units [root]
  sh scripts/uses-graph.sh edges [root]
  sh scripts/uses-graph.sh closure <unit...> [root]
  sh scripts/uses-graph.sh deps <file> [root]
root 缺省＝脚本上一级目录（仓库根），也可传 src 目录本身。
EOF
}

default_root() {
  (cd "$SELF_DIR/.." && pwd)
}

# 接受 repo root 或 src 目录本身
resolve_root() {
  p="$1"
  if [ -d "$p/src" ]; then printf '%s' "$p"; return 0; fi
  case "$p" in
    */src) if [ -d "$p" ]; then printf '%s' "${p%/src}"; return 0; fi ;;
  esac
  printf '%s' "$p"
}

require_root() {
  [ -d "$1/src" ] || { echo "uses-graph: 无 src 目录: $1/src（root 应为仓库根或 src 本身）" >&2; return 2; }
}

units_of_root() {
  root="$1"
  found=0
  for f in "$root"/src/*.pas; do
    [ -e "$f" ] || continue
    found=1
    b=${f##*/}
    b=${b%.pas}
    printf '%s\tsrc/%s.pas\n' "$b" "$b"
  done
  [ "$found" -eq 1 ] || { echo "uses-graph: src 下无 *.pas: $root/src" >&2; return 2; }
}

# 空格分隔单元名集合（供 awk -v 传参做存在性判定，等价 canon_code888 的 -f 探测）
unit_list() {
  for f in "$1"/src/*.pas; do
    [ -e "$f" ] || continue
    b=${f##*/}
    printf '%s ' "${b%.pas}"
  done
}

# Pascal comments and quoted strings share one scanner, so comment markers in
# literals cannot swallow code and metadata strings cannot create dependency edges.
scan_files() {
  awk '
    BEGIN { quote = sprintf("%c", 39) }
    FNR == 1 {
      u = FILENAME; sub(/.*\//, "", u); sub(/\.pas$/, "", u)
      print "@@" u
      depth = 0; quoted = 0
    }
    {
      out = ""
      for (i = 1; i <= length($0); i++) {
        ch = substr($0, i, 1); pair = substr($0, i, 2)
        if (depth > 0) {
          if (ch == "{") stack[++depth] = 1
          else if (pair == "(*") { stack[++depth] = 2; i++ }
          else if (stack[depth] == 1 && ch == "}") depth--
          else if (stack[depth] == 2 && pair == "*)") { depth--; i++ }
          continue
        }
        if (quoted) {
          if (ch == quote) {
            if (substr($0, i + 1, 1) == quote) i++
            else quoted = 0
          }
          continue
        }
        if (ch == quote) { quoted = 1; out = out " "; continue }
        if (ch == "{") { stack[++depth] = 1; out = out " "; continue }
        if (pair == "(*") { stack[++depth] = 2; i++; out = out " "; continue }
        if (pair == "//") break
        out = out ch
      }
      print out
    }
  ' "$@"
}

# 与 check-modules.sh deps() 同正则；`^@@…` 是分隔符分支（锚定行首，不干扰依赖词）
grep_tokens() {
  grep -oE "^@@[A-Za-z0-9._]+|code888\.[a-z0-9._]+|nextpas\.core\.[a-z0-9._]+|\b(Classes|SysUtils|Math|StrUtils|DateUtils|Process)\b"
}

tag_unit() {
  awk '/^@@/ { u = substr($0, 3); next } { if (u == "") next; print u "\t" $0 }'
}

# canon_code888 同形归一；stdin 支持两种形：`dep` 或 `unit<TAB>dep`
canon_filter() {
  units=$(unit_list "$1")
  awk -v units="$units" '
    function canon(d,    p, i, orig) {
      while (d ~ /\.$/) d = substr(d, 1, length(d) - 1)
      if (d !~ /^code888\./) return d
      orig = d
      while (1) {
        if (d in have) return d
        p = 0
        for (i = length(d); i >= 1; i--) if (substr(d, i, 1) == ".") { p = i; break }
        if (p == 0) return orig
        d = substr(d, 1, p - 1)
      }
    }
    BEGIN { n = split(units, a, " "); for (i = 1; i <= n; i++) have[a[i]] = 1 }
    {
      t = index($0, "\t")
      if (t == 0) { print canon($0); next }
      u = substr($0, 1, t - 1)
      d = canon(substr($0, t + 1))
      if (u == d) next
      print u "\t" d
    }
  '
}

edges_of_root() {
  root="$1"
  scan_files "$root"/src/*.pas | grep_tokens | tag_unit | canon_filter "$root" | LC_ALL=C sort -u
}

deps_of_file() {
  root="$1"; file="$2"
  dir=${file%/*}
  [ "$dir" = "$file" ] && dir=.
  self=${file##*/}; self=${self%.pas}; self=${self%.lpr}
  # 注释剥离一次，两路提取共用（同目录 helper 判定必须与 grep_tokens 同口径，
  # 否则注释里提到的单元名会变成假依赖）。
  body=$(scan_files "$file" | grep -v '^@@' || true)
  helpers=""
  # 同目录本地 helper 单元（tests/<dir>/*.pas 等）：grep_tokens 只认命名空间前缀
  # （code888.* / nextpas.core.* / RTL 名单），裸单元名 test_daemon_fixture 这一类
  # 从来不会被提取 ⇒ dep-closure 的闭包漏掉他们 ⇒ 改 helper 后 make 仍报「无需做任何事」，
  # 门测/负控跑的都是旧二进制（T-3 实测：改 test_daemon_fixture 后 make -q rc=0）。
  # 这里按本文件所在目录精确取同类 .pas 名，与 dep-closure local_helper_of 同语义。
  # 用 awk 单遍判断而非 for+printf|grep：后者在 grep 提前退出时给上游写端 SIGPIPE，
  # 表现为 `printf: I/O error`（判据仍对，但 stderr 噪声会污染门禁日志）。
  for p in "$dir"/*.pas; do
    [ -e "$p" ] || continue
    b=${p##*/}; b=${b%.pas}
    [ "$b" = "$self" ] && continue
    # 单元名可含点（tuitest.fakeport）：按「完整标识符」判等，不能按非字母数字拆词
    # ——拆词会把 tuitest.fakeport 切成 tuitest + fakeport，恒不命中（T-3 首版实测漏检）。
    if awk -v w="$b" 'BEGIN{f=0} index($0,w){n=split($0,a,/[^A-Za-z0-9_.]+/); for(i=1;i<=n;i++) if(a[i]==w){f=1; exit}} END{exit(f?0:1)}' <<EOF
$body
EOF
    then helpers="$helpers $b"; fi
  done
  {
    printf '%s\n' "$body" | grep_tokens
    [ -n "$helpers" ] && for h in $helpers; do printf '%s\n' "$h"; done
  } | canon_filter "$root" | LC_ALL=C sort -u
}

# 传递闭包：优先用 USES_GRAPH_EDGES 复用已提取边文件
closure_of() {
  root="$1"; shift
  seeds=""
  for a in "$@"; do
    case "$a" in
      code888.*) seeds="$seeds $a" ;;
      *) echo "uses-graph: 非法单元名（须形如 code888.x）: $a" >&2; return 2 ;;
    esac
  done
  if [ -n "${USES_GRAPH_EDGES:-}" ]; then
    [ -f "$USES_GRAPH_EDGES" ] || { echo "uses-graph: USES_GRAPH_EDGES 文件不存在: $USES_GRAPH_EDGES" >&2; return 2; }
    edges_file="$USES_GRAPH_EDGES"; own=0
  else
    edges_file=$(mktemp "${TMPDIR:-/tmp}/uses-graph.XXXXXX") || { echo "uses-graph: mktemp 失败" >&2; return 2; }
    own=1
    edges_of_root "$root" > "$edges_file" || { rm -f "$edges_file"; return 2; }
  fi
  awk -v seeds="$seeds" '
    { if ($0 == "") next; u = $1; adj[u, ++cnt[u]] = $2 }
    END {
      m = split(seeds, s, " ")
      for (i = 1; i <= m; i++) if (s[i] != "") q[++qh] = s[i]
      while (qi < qh) {
        u = q[++qi]
        if (u in seen) continue
        seen[u] = 1
        for (j = 1; j <= cnt[u]; j++) {
          x = adj[u, j]
          if (x ~ /^code888\./ && !(x in seen)) q[++qh] = x
        }
      }
      for (k in seen) print k
    }
  ' "$edges_file" | LC_ALL=C sort
  rc=$?
  [ "$own" -eq 1 ] && rm -f "$edges_file"
  return "$rc"
}

cmd="${1:-}"
[ -n "$cmd" ] || { usage; exit 2; }
shift

case "$cmd" in
  units)
    root=$(resolve_root "${1:-$(default_root)}")
    require_root "$root" || exit 2
    units_of_root "$root" ;;
  edges)
    root=$(resolve_root "${1:-$(default_root)}")
    require_root "$root" || exit 2
    edges_of_root "$root" ;;
  deps)
    file="${1:-}"
    [ -n "$file" ] || { usage; exit 2; }
    [ -f "$file" ] || { echo "uses-graph: 文件不存在: $file" >&2; exit 2; }
    root=$(resolve_root "${2:-$(default_root)}")
    require_root "$root" || exit 2
    deps_of_file "$root" "$file" ;;
  closure)
    [ "$#" -ge 1 ] || { usage; exit 2; }
    root=$(default_root)
    args=""
    for a in "$@"; do
      if [ -d "$a" ] && [ -d "$a/src" ]; then root=$(resolve_root "$a"); else args="$args $a"; fi
    done
    set -- $args
    [ "$#" -ge 1 ] || { echo "uses-graph: closure 需至少一个单元名" >&2; exit 2; }
    require_root "$root" || exit 2
    closure_of "$root" "$@" ;;
  *)
    usage; exit 2 ;;
esac
