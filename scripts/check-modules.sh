#!/usr/bin/env sh
# 模块化守护（module-registry.md + design-conventions §0.2/§3 的可执行检查）
# 规则：
#   1. 依赖朝内 —— 低层单元不得 uses 高层单元（分层见 layer()，与 module-registry 对齐）
#   2. code888.protocol 四子单元内聚 —— types 零 code888 依赖；
#      validate/codec 仅 types；fold 仅 types+validate；门面仅四子单元；
#      子单元互指/回指门面/外层一律红（见 proto_denied()；四单元独立编译、无循环）
#   3. 禁止 FPC RTL 单元 —— Classes/SysUtils/Math/StrUtils/DateUtils/Process 不得出现在 uses
#      （范围：src + programs + tests + benchmarks；唯一豁免见 RTL_EXEMPT：
#       tests/provider/test_provider.lpr 的 SysUtils 仅 B10 异类异常替身，测试专用）
#   4. core 门面 TC-DEP —— http 仅 provider；git.libgit2 注册不入 cli/tui/server；
#      git 不入 protocol/config/hooks/cli/server/tools/permission；
#      core.tui 仅 tui；fs 不入 protocol/permission（见 core_denied()，与 bridge §7.1 对齐）
# 用法: scripts/check-modules.sh [repo-root]  (默认取脚本所在目录的上级)
set -u

ROOT="${1:-$(cd "$(dirname "$0")/.." && pwd)}"
SRC="$ROOT/src"
# K0.1 豁免表：B10 异类异常替身必须真正属于另一异常族，测试专用，不进产品路径
RTL_EXEMPT="tests/provider/test_provider.lpr"
fail=0

# 分层（权威映射见 docs/plans/layer-mapping.md；数字仅表序，同层互用合法。
# 注：本函数数字（0 protocol → 4 表层）与 registry 表 L1/L2/L3 编号相反、
# 方向一致（均为依赖朝内）；行为判定以本脚本 exit code 为准）
# protocol* 统一 0 仅表外层最内；子域内序见 proto_rank()，
# 子域 allowlist 见 proto_denied()（四单元独立编译、无循环、越层必红）。
# 裁决：version=1 底座（零依赖，被所有外层依赖）；promptlib=4 表层
# （依赖 tools.skill 中性类型，被 tui 消费，故必须外于 tools）；shared=1
# 纯函数底座（含 shared.tokens，经 version D1-D4，被 tui/server 消费）。
layer() {
  case "$1" in
    code888.protocol*)                       echo 0 ;;
    code888.session*|code888.provider*|code888.config*|code888.hooks*|code888.version*|code888.shared*) echo 1 ;;
    code888.workspace*|code888.tools*)       echo 2 ;;
    code888.runtime*)                        echo 3 ;;
    code888.cli*|code888.tui*|code888.server*|code888.promptlib*) echo 4 ;;
    *)                                       echo 9 ;;
  esac
}

# code888 依赖归一化（deps 正则在实现体全限定名处截断：
# types.TMessage → "types." 尾点；cpAlwaysStop → "types.cp" 小写后缀）。
# 去尾点后逐级上剥直到命中 src/<unit>.pas；无命中返回去尾点原值交 UNKNOWN-DEP。
canon_code888() {
  d="$1"
  while case "$d" in *.) true;; *) false;; esac; do d="${d%.}"; done
  orig="$d"
  while [ -n "$d" ]; do
    if [ -f "$SRC/$d.pas" ]; then printf '%s' "$d"; return; fi
    case "$d" in *.*) d="${d%.*}";; *) break;; esac
  done
  printf '%s' "$orig"
}

# protocol 子域内序（types 0 → validate/codec 1 → fold 2 → 门面 3；仅报错可视化）
proto_rank() {
  case "$1" in
    code888.protocol.types) echo 0 ;;
    code888.protocol.validate|code888.protocol.codec) echo 1 ;;
    code888.protocol.fold) echo 2 ;;
    code888.protocol) echo 3 ;;
    *) echo 9 ;;
  esac
}

# protocol 子域 allowlist（回 0=命中禁止，调用方报错；回非0=允许；与 core_denied 同形）
proto_denied() {
  unit="$1"; dep="$2"
  case "$unit" in
    code888.protocol.types)
      case "$dep" in code888.*) return 0;; esac
      return 1 ;;
    code888.protocol.validate|code888.protocol.codec)
      case "$dep" in code888.protocol.types) return 1;; code888.*) return 0;; esac
      return 1 ;;
    code888.protocol.fold)
      case "$dep" in code888.protocol.types|code888.protocol.validate) return 1;; code888.*) return 0;; esac
      return 1 ;;
    code888.protocol)
      case "$dep" in code888.protocol.types|code888.protocol.validate|code888.protocol.fold|code888.protocol.codec) return 1;; code888.*) return 0;; esac
      return 1 ;;
    *) return 1 ;;
  esac
}

# 提取单元的全部依赖引用（整文件缓冲，剥离 { } / (* *) / // 注释；含实现体全限定名）
deps() {
  awk '
    { buf = buf $0 "\n" }
    END {
      while (match(buf, /\{[^}]*\}/)) buf = substr(buf, 1, RSTART-1) substr(buf, RSTART+RLENGTH)
      while (match(buf, /\(\*(\*|[^*])*\*\)/)) buf = substr(buf, 1, RSTART-1) substr(buf, RSTART+RLENGTH)
      n = split(buf, lines, "\n")
      for (i = 1; i <= n; i++) { sub(/\/\/.*$/, "", lines[i]); print lines[i] }
    }
  ' "$1" \
    | grep -oE "code888\.[a-z.]+|nextpas\.core\.[a-z0-9.]+|\b(Classes|SysUtils|Math|StrUtils|DateUtils|Process)\b" \
    | sort -u
}

# TC-DEP core 门面 allowlist（bridge §4/§7.1 可执行版；改 uses 先改本文与注册表）
# core_denied: 回 0 = 命中禁止（调用方报错），回非 0 = 允许
core_denied() {
  unit="$1"; dep="$2"
  case "$dep" in
    nextpas.core.http*)
      # 出站唯一 provider（D18）+ tools.fetch 唯一收敛（K3；借 opencode fetch 形，拒云 relay）
      case "$unit" in code888.provider*|code888.tools.fetch) return 1 ;; esac
      return 0 ;;
    nextpas.core.git.libgit2*)
      # factory 注册归 workspace.git / runtime / worktree / session 侧持有；
      # cli/tui/server 不得直链注册
      case "$unit" in
        code888.cli*|code888.tui*|code888.server*) return 0 ;;
      esac
      return 1 ;;
    nextpas.core.git*)
      case "$unit" in
        code888.protocol*|code888.config|code888.hooks*|code888.cli*|\
        code888.server*|code888.tools*|code888.workspace.permission) return 0 ;;
      esac
      return 1 ;;
    nextpas.core.tui*)
      case "$unit" in code888.tui*) return 1 ;; esac
      return 0 ;;
    nextpas.core.fs*)
      case "$unit" in
        code888.protocol*|code888.workspace.permission) return 0 ;;
      esac
      return 1 ;;
    *) return 1 ;;
  esac
}

for f in "$SRC"/*.pas; do
  unit=$(basename "$f" .pas)
  ulayer=$(layer "$unit")
  if [ "$ulayer" = 9 ]; then
    echo "UNKNOWN-LAYER: $unit 未映射分层，请登记 module-registry 后补 layer()"
    fail=1
    continue
  fi
  for dep in $(deps "$f"); do
    case "$dep" in code888.*) dep=$(canon_code888 "$dep");; esac
    [ -z "$dep" ] && continue
    [ "$dep" = "$unit" ] && continue   # 自引用（含归一后自指）
    case "$dep" in
      nextpas.core.*)
        if core_denied "$unit" "$dep"; then
          echo "CORE-DEP: $unit -> $dep 越权（bridge §4/§7.1 登记外 core 门面）"
          fail=1
        fi
        continue ;;
      Classes|SysUtils|Math|StrUtils|DateUtils|Process)
        # 白名单：nextpas.core.math 前缀（纯 facade，经 \bMath\b 误命中需排除，见 T02 risk）
        if [ "$dep" = "Math" ] && grep -qi "nextpas\.core\.math" "$f"; then
          continue
        fi
        echo "RTL-LEAK: $unit -> $dep  (禁止 FPC RTL，见设计公约 §0.2)"
        fail=1; continue ;;
    esac
    # protocol 子域内聚：四单元独立编译、无循环、越层必红（先于外层判定）
    case "$unit" in
      code888.protocol|code888.protocol.*)
        case "$dep" in
          code888.*)
            if [ ! -f "$SRC/$dep.pas" ]; then
              echo "UNKNOWN-DEP: $unit -> $dep 未映射分层"
              fail=1; continue
            fi
            if proto_denied "$unit" "$dep"; then
              echo "PROTOCOL-SUB-DEP: $unit(R$(proto_rank "$unit")) -> $dep(R$(proto_rank "$dep")) 越层/循环/越权（types零依赖；validate/codec仅types；fold仅types+validate；门面仅四子单元）"
              fail=1
            fi
            continue ;;
        esac
        ;;
    esac
    dlayer=$(layer "$dep")
    if [ "$dlayer" = 9 ]; then
      echo "UNKNOWN-DEP: $unit -> $dep 未映射分层"
      fail=1; continue
    fi
    if [ "$ulayer" -lt "$dlayer" ]; then
      echo "REVERSE-DEP: $unit(L$ulayer) -> $dep(L$dlayer) 低层引用高层，违反依赖朝内"
      fail=1
    fi
  done
done

if [ "$fail" -eq 0 ]; then
  echo "check-modules: $(ls "$SRC"/*.pas | wc -l | tr -d ' ') 单元依赖方向朝内、RTL 干净、core 门面 TC-DEP 收敛"
fi
# K0.1：RTL 检查扩大到 programs/tests/benchmarks（仅 RTL 维，不做分层判定）
# 注：字符串字面量先剥离（门测断言文本含 SysUtils 字样，如 'no SysUtils path'，非依赖）
TMPF=$(mktemp) || { echo "TMP-FAIL: mktemp 失败，无法执行 RTL 扫描"; exit 1; }
[ -n "$TMPF" ] || { echo "TMP-FAIL: mktemp 返回空，无法执行 RTL 扫描"; exit 1; }
trap 'rm -f "$TMPF"' EXIT INT TERM
for f in "$ROOT"/programs/*.lpr "$ROOT"/programs/*.pas "$ROOT"/benchmarks/*/*.lpr "$ROOT"/tests/*.lpr "$ROOT"/tests/*/*.lpr "$ROOT"/tests/*/*/*.lpr; do
  [ -e "$f" ] || continue
  rel="${f#$ROOT/}"
  case " $RTL_EXEMPT " in
    *" $rel "*) continue ;;
  esac
  sed "s/'\([^']\|''\)*'//g" "$f" > "$TMPF"
  for dep in $(deps "$TMPF"); do
    case "$dep" in
      Classes|SysUtils|Math|StrUtils|DateUtils|Process)
        if [ "$dep" = "Math" ] && grep -qi "nextpas\.core\.math" "$f"; then
          continue
        fi
        echo "RTL-LEAK: $rel -> $dep  (禁止 FPC RTL，见设计公约 §0.2)"
        fail=1 ;;
    esac
  done
done
rm -f "$TMPF"
trap - EXIT INT TERM

if [ "$fail" -eq 0 ]; then
  echo "check-modules: programs/tests/benchmarks RTL 干净（豁免：$RTL_EXEMPT）"
fi
exit "$fail"