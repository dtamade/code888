#!/usr/bin/env sh
# 模块化守护（module-registry.md + design-conventions §0.2/§3 的可执行检查）
# 规则：
#   1. 依赖朝内 —— 低层单元不得 uses 高层单元（分层见 layer()，与 module-registry 对齐）
#   2. code888.protocol 是纯数据底座 —— 不得依赖任何其它 code888 单元
#   3. 禁止 FPC RTL 单元 —— Classes/SysUtils/Math/StrUtils/DateUtils/Process 不得出现在 uses
# 用法: scripts/check-modules.sh [repo-root]  (默认取脚本所在目录的上级)
set -u

ROOT="${1:-$(cd "$(dirname "$0")/.." && pwd)}"
SRC="$ROOT/src"
fail=0

# 分层（与 module-registry 对齐；数字仅表序，同层互用合法）
layer() {
  case "$1" in
    code888.protocol*)                       echo 0 ;;
    code888.session*|code888.provider*|code888.config*|code888.hooks*|code888.version*) echo 1 ;;
    code888.workspace*|code888.tools*)       echo 2 ;;
    code888.runtime*)                        echo 3 ;;
    code888.cli*|code888.tui*|code888.server*|code888.promptlib*) echo 4 ;;
    *)                                       echo 9 ;;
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
    | grep -oE "code888\.[a-z.]+|\b(Classes|SysUtils|Math|StrUtils|DateUtils|Process)\b" \
    | sort -u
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
    [ "$dep" = "$unit" ] && continue   # 自引用
    case "$dep" in
      Classes|SysUtils|Math|StrUtils|DateUtils|Process)
        # 白名单：nextpas.core.math 前缀（纯 facade，经 \bMath\b 误命中需排除，见 T02 risk）
        if [ "$dep" = "Math" ] && grep -qi "nextpas\.core\.math" "$f"; then
          continue
        fi
        echo "RTL-LEAK: $unit -> $dep  (禁止 FPC RTL，见设计公约 §0.2)"
        fail=1; continue ;;
    esac
    dlayer=$(layer "$dep")
    if [ "$dlayer" = 9 ]; then
      echo "UNKNOWN-DEP: $unit -> $dep 未映射分层"
      fail=1; continue
    fi
    if [ "$unit" = "code888.protocol" ]; then
      echo "PROTOCOL-DEP: code888.protocol 依赖 $dep（纯数据底座零依赖）"
      fail=1; continue
    fi
    if [ "$ulayer" -lt "$dlayer" ]; then
      echo "REVERSE-DEP: $unit(L$ulayer) -> $dep(L$dlayer) 低层引用高层，违反依赖朝内"
      fail=1
    fi
  done
done

if [ "$fail" -eq 0 ]; then
  echo "check-modules: $(ls "$SRC"/*.pas | wc -l | tr -d ' ') 单元依赖方向朝内、RTL 干净"
fi
exit "$fail"