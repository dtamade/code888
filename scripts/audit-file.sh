#!/usr/bin/env sh
# 全量逐文件审计 · 单文件快审证据（复用既有能力，不造第二套框架）
# 用法: sh scripts/audit-file.sh <src/xxx.pas>
# 输出: 该文件的 5 维机器指标；人工结合上下文判 REVIEWED / FIXED。
# 复用: check-modules.sh(分层/allowlist) / check-followup.sh(后刀) /
#       gen-test-count.sh(计数) / 本仓 Makefile 门(稳定性)。
set -u
F="${1:-}"
[ -n "$F" ] && [ -f "$F" ] || { echo "usage: sh scripts/audit-file.sh <src/xxx.pas>"; exit 2; }
U=$(basename "$F" .pas)
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cd "$ROOT" || exit 2

echo "=== AUDIT $U ==="
echo "[规模] lines=$(wc -l < "$F") funcs=$(grep -cE '^(function|procedure) ' "$F") types=$(grep -cE '^  T[A-Za-z].*=' "$F")"
echo "[模块化] layer=$(awk -F'\t' -v u="$U" '$2==u{print $1; exit}' scripts/audit-manifest.tsv) deps=$(sed -n '/^uses/,/;/p' "$F" | grep -c '^  [a-zA-Z]' || true)"
echo "[完整性] TODO/FIXME/后刀=$(grep -ciE 'TODO|FIXME|FOLLOW-UP|后刀' "$F" || true) deprecated=$(grep -ci 'deprecated' "$F" || true)"
echo "[复用度] 手写JSON拼接=$(grep -cE "\"'\{' \+|\+'\"'\"" "$F" || true) 同单元重复函数=$(grep -E '^(function|procedure) ' "$F" | awk '{print $2}' | sort | uniq -d | wc -l)"
echo "[性能] SetLength_in_loop=$(grep -c 'SetLength' "$F" || true) JsonParse=$(grep -c 'JsonParse(' "$F" || true)"
echo "[稳定性] 专属门测引用=$(grep -rl "$U" tests/ --include='*.lpr' 2>/dev/null | wc -l)"
# 后刀门（全仓单源，复用）
sh scripts/check-followup.sh >/dev/null 2>&1 && echo "[门] check-followup=PASS" || echo "[门] check-followup=FAIL"
echo "=== END $U ==="
