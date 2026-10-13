#!/usr/bin/env bash
# 全量须经顶层：make FULL=1 <target>；禁直跑全量（资源节流）。
# check-bounded-retry.sh — 无界循环/忙等 lint（plan §8.2）。
# 测试与pv端重试必须有界（计数器cap + 超时/jitter），否则一个hang用例吃满核数小时
# （实证：test_pp888_subscription 空转 2.7h，test_zg888_gateway 含 while True）。
#
# 注意：本脚本现阶段只做“发现并报告”，尚未接入 hygiene（接入前先修完存量，
# 否则全仓红）。存量用 scripts/bounded-retry-allow.txt 逐条备案（文件:行 + 理由）。
#
# 用法：./scripts/check-bounded-retry.sh [--selftest] [DIR...]（默认 tests/ src/ scripts/）
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
ALLOW="${ALLOW:-$ROOT/scripts/bounded-retry-allow.txt}"

if [ "${1:-}" = "--selftest" ]; then
  T="$(mktemp -d "${TMPDIR:-/tmp}/bounded-retry-self.XXXXXX")"
  trap 'rm -rf "$T"' EXIT
  mkdir -p "$T/tests"
  printf 'while True do\n  Work;\n' > "$T/tests/hang.lpr"
  printf 'for i := 1 to 3 do\n  if Fail then Break;\n' > "$T/tests/ok.lpr"
  printf 'Sleep(0);\n' > "$T/tests/busy.lpr"
  out="$(bash "$0" "$T/tests" 2>&1)"; rc=$?
  fail=0
  echo "$out" | grep -q "hang.lpr" || { echo "selftest: while-True detected ... FAIL" >&2; fail=1; }
  echo "$out" | grep -q "busy.lpr" || { echo "selftest: Sleep(0) detected ... FAIL" >&2; fail=1; }
  echo "$out" | grep -q "ok.lpr" && { echo "selftest: bounded-for clean ... FAIL" >&2; fail=1; }
  [ "$rc" -eq 1 ] || { echo "selftest: exit code ... FAIL (want 1, got $rc)" >&2; fail=1; }
  # allowlist 生效：备案后同一命中不再报（自检树在ROOT外，rel为绝对路径，照写）
  printf '%s:自检备案\n' "$T/tests/hang.lpr" > "$T/allow.txt"
  ALLOW="$T/allow.txt" bash "$0" "$T/tests" 2>/dev/null | grep -q "hang.lpr" && { echo "selftest: allowlist suppresses ... FAIL" >&2; fail=1; }
  [ "$fail" -ne 0 ] && { echo "bounded-retry SELFTEST RED" >&2; exit 1; }
  echo "bounded-retry SELFTEST GREEN"
  exit 0
fi

DIRS="${*:-tests src scripts}"
hits=0
# 允许跨目录调用：相对ROOT换算显示路径，便于与allowlist比对
while IFS= read -r f; do
  rel="${f#$ROOT/}"
  ln=0
  while IFS= read -r line; do
    ln=$((ln + 1))
    hit=""
    case "$line" in
      *while\ True\ do*) hit="unbounded-while-True";;
      *until\ False*|*until\ FALSE*) hit="until-False";;
      *Sleep\(0\)*) hit="busy-Sleep(0)";;
    esac
    if [ -n "$hit" ]; then
      # allowlist 匹配“相对路径前缀”（备案到文件粒度即可，行号变了不扰民）
      if [ -f "$ALLOW" ] && grep -qF "${rel%%:*}" "$ALLOW" 2>/dev/null; then continue; fi
      echo "UNBOUNDED: $rel:$ln [$hit] :: $(printf '%s' "$line" | cut -c1-120)"
      hits=$((hits + 1))
    fi
  done < "$f"
done <<EOF
$(cd "$ROOT" && for d in $DIRS; do [ -d "$d" ] && find "$d" -type f \( -name '*.pas' -o -name '*.lpr' -o -name '*.inc' \) 2>/dev/null; done)
EOF
if [ "$hits" -ne 0 ]; then
  echo "bounded-retry: $hits unbounded loop(s); add // bounded:<reason> or fix with cap+jitter+timeout" >&2
  exit 1
fi
echo "bounded-retry OK"
