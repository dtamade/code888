#!/usr/bin/env sh
# 全量须经顶层：make FULL=1 <target>；禁直跑全量（资源节流）。
# TUI 套件清单集合相等断言（E3-T9 / F27）：
#   scripts/tui-suites.txt == Makefile `test-tui` ∪ `test-tui-nested` 两目标的套件集合，
#   且 scripts/run-tui-shards.sh 只读该文件、不内嵌第二份套件列表。
# 用法：sh scripts/tui-suites-check.sh；任一不等即打印缺/多（逐项）并 exit 1。
set -u

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
LIST="$ROOT/scripts/tui-suites.txt"
SHARDS="$ROOT/scripts/run-tui-shards.sh"
MK="$ROOT/Makefile"
fail=0

tmpd=$(mktemp -d "${TMPDIR:-/tmp}/tui-suites-check.XXXXXX") || {
  echo "FAIL: mktemp -d failed" >&2
  exit 1
}
trap 'rm -rf "$tmpd"' EXIT HUP INT TERM

say() { printf '%s\n' "$*"; }
bad() { printf 'FAIL: %s\n' "$*"; fail=1; }

for f in "$LIST" "$SHARDS" "$MK"; do
  [ -f "$f" ] || bad "missing file: $f"
done
[ "$fail" -eq 0 ] || { say "tui-suites-check: FAILED"; exit 1; }

# 1. 唯一来源清单：去注释/空行/空白后排序去重。
sed -e 's/#.*//' "$LIST" | sed -e 's/[[:space:]]//g' | grep -v '^$' | sort -u > "$tmpd/list.txt"
n_list=$(wc -l < "$tmpd/list.txt" | tr -d ' ')
[ "$n_list" -gt 0 ] || bad "scripts/tui-suites.txt is empty"

# 2. Makefile 两目标块（目标行 + tab 缩进配方）提取套件名并集。
#    目标块在首个非 tab 行（下一条规则）终止；两目标存在性由 n_make=0 兜底判红。
awk '
  /^test-tui:|^test-tui-nested:/ { inblk = 1; print; next }
  inblk && $0 !~ /^\t/ { inblk = 0 }
  inblk { print }
' "$MK" | grep -o 'test_[a-z0-9_]*' | sort -u > "$tmpd/make.txt"
n_make=$(wc -l < "$tmpd/make.txt" | tr -d ' ')
[ "$n_make" -gt 0 ] || bad "Makefile targets test-tui/test-tui-nested not parsed (missing suites?)"

# 3. 集合相等：逐项打印缺/多。
if ! cmp -s "$tmpd/make.txt" "$tmpd/list.txt"; then
  bad "scripts/tui-suites.txt != Makefile test-tui ∪ test-tui-nested"
  missing=$(comm -23 "$tmpd/make.txt" "$tmpd/list.txt")
  extra=$(comm -13 "$tmpd/make.txt" "$tmpd/list.txt")
  if [ -n "$missing" ]; then
    say "MISSING (in Makefile, absent from tui-suites.txt):"
    printf '%s\n' "$missing" | sed 's/^/  - /'
  fi
  if [ -n "$extra" ]; then
    say "EXTRA (in tui-suites.txt, absent from Makefile):"
    printf '%s\n' "$extra" | sed 's/^/  + /'
  fi
fi

# 4. 分片脚本只读清单，不得残留套件字面列表。
if grep -q 'tui-suites\.txt' "$SHARDS"; then
  :
else
  bad "scripts/run-tui-shards.sh does not reference scripts/tui-suites.txt"
fi
if grep -n 'test_[a-z_]' "$SHARDS" > "$tmpd/shards.txt"; then
  bad "scripts/run-tui-shards.sh embeds suite literals (second source; must read scripts/tui-suites.txt)"
  sed 's/^/  /' "$tmpd/shards.txt"
fi

if [ "$fail" -eq 0 ]; then
  say "PASS: tui-suites-check ($n_list suites: tui-suites.txt == Makefile test-tui ∪ test-tui-nested; run-tui-shards.sh reads the list)"
  exit 0
fi
say "tui-suites-check: FAILED"
exit 1
