#!/usr/bin/env sh
# 全量须经顶层：make FULL=1 <target>；禁直跑全量（资源节流）。
# 测试计数单源（见 docs/testing.md + docs/plans/ROADMAP.md §8）
# 规则：轻门 `make test` 仅聚合 test-* 目标，不含 bench/smoke/e2e；
# 重门 `make test-full` = 轻门 + 重型（bench-check/smoke-tui/check-idle-cpu/check-server-e2e/stress-setmeta/check-cancel-feeder）。
# 计数法遵 design-conventions §6.3：T.Test( 注册条目数；套件 = 去重 test_* 二进制数。
# 用法：sh scripts/gen-test-count.sh [--check]
#   无参打印计数；--check 另校验轻重分离 + testing 无手写数字（红即 exit 1）。
set -u

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
MK="$ROOT/Makefile"
TESTING="$ROOT/docs/testing.md"
fail=0

say() { printf '%s\n' "$*"; }
bad() { printf 'FAIL: %s\n' "$*"; fail=1; }

[ -f "$MK" ] || { bad "Makefile missing: $MK"; echo "gen-test-count: FAILED"; exit 1; }
[ -d "$ROOT/tests" ] || { bad "tests dir missing"; echo "gen-test-count: FAILED"; exit 1; }

# 1. 轻门目标：`^test:` 行中 test-* 词（guards 不计）。
#    若该行用变量拼接（TEST_SELECTED + TEST_ONLY 过滤），则解析 TEST_ALL 定义行，
#    保持“默认全量”口径与直接写法一致。
#    P2-90：test 经 gate-run 锁下钻 test-inner（配方行）后，`^test:` 行无字面
#    目标——跟随内聚目标 `^test-inner:` 行（配方跟随，见 Makefile test/test-inner）。
#    注：依赖行配方（@gate-run…）在下一行，`^test:` 本行恒空——空即跟随。
testline_targets=$(sed -n 's/^test:[[:space:]]*//p' "$MK")
if [ -z "$testline_targets" ]; then testline_targets=$(sed -n 's/^test-inner:[[:space:]]*//p' "$MK"); fi
case "$testline_targets" in *'$('*)
  testline_targets=$(sed -n 's/^TEST_ALL[[:space:]]*[^=]*=[[:space:]]*//p' "$MK")
esac
light=$(printf '%s' "$testline_targets" | tr ' ' '\n' | grep '^test-' | tr '\n' ' ')
light_n=$(printf '%s' "$light" | tr ' ' '\n' | grep -c '^test-')
[ "$light_n" -gt 0 ] || bad "no light test-* targets in ^test: line"

# 2. 轻门不得含重型（bench/smoke/e2e 系；按与第 1 步同口径解析）
testline=$(printf '%s' "$testline_targets")
case "$testline" in
  *bench-check*|*smoke-tui*|*smoke*|*check-idle*|*check-server*|*e2e*|*stress-setmeta*|*check-cancel-feeder*|*cancel-feeder*) bad "light ^test: must not contain bench/smoke/e2e/stress/cancel-feeder" ;;
esac

# 3. 重门存在且聚合重型六件（含 stress-setmeta 与 check-cancel-feeder 两钉子）
#    P2-90：test-full 经 gate-run 锁下钻 test-full-inner（配方行）后，
#    `^test-full:` 行无字面依赖——跟随内聚目标 `^test-full-inner:` 行（配方跟随）。
#    注：依赖行配方（@gate-run…）在下一行，`^test-full:` 本行恒空——空即跟随。
fullline=$(sed -n '/^test-full:/p' "$MK" | head -n 1)
if [ "$fullline" = "test-full:" ]; then fullline=$(sed -n '/^test-full-inner:/p' "$MK" | head -n 1); fi
[ -n "$fullline" ] || bad "test-full target missing in Makefile"
case "$fullline" in *test*) :;; *) bad "test-full must depend on test";; esac
for h in bench-check smoke-tui check-idle-cpu check-server-e2e stress-setmeta check-cancel-feeder; do
  case "$fullline" in *"$h"*) :;; *) bad "test-full missing heavy: $h";; esac
done

# 4. 套件数：Makefile 去重 test_* 二进制（bench_* 不计）
bins=$(grep -o '\$(BIN_DIR)/test_[A-Za-z0-9_]*' "$MK" | sed 's|.*\/||' | sort -u)
bin_n=$(printf '%s\n' "$bins" | grep -c '^test_')
[ "$bin_n" -gt 0 ] || bad "no test_* binaries found in Makefile"

# 5. 条目数：tests/**/*.lpr 的 T.Test( 注册数（design-conventions §6.3）
entries=$(grep -r --include='*.lpr' -o 'T\.Test(' "$ROOT/tests" 2>/dev/null | wc -l)
entries=$(printf '%s' "$entries" | tr -d ' ')
case "$entries" in ''|*[!0-9]*) bad "cannot count T.Test entries";; *) :;; esac

say "light_targets=$light_n"
say "light_binaries=$bin_n"
say "ttest_entries=$entries"
say "light_list=$light"

if [ "${1:-}" = "--check" ]; then
  # testing.md 不得含手写数字（门测目标/二进制/条目数只准出现在 ROADMAP §8）
  if grep -Eq '[0-9]+ *(个测试二进制|门测目标|条 T\.Test|套件| passed)' "$TESTING" 2>/dev/null; then
    bad "docs/testing.md contains handwritten counts (see ROADMAP §8)"
    grep -En '[0-9]+ *(个测试二进制|门测目标|条 T\.Test|套件| passed)' "$TESTING"
  fi
fi

if [ "$fail" -ne 0 ]; then
  echo "gen-test-count: FAILED"
  exit 1
fi
[ "${1:-}" = "--check" ] && say "gen-test-count: PASS"
