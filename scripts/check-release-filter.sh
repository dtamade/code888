#!/usr/bin/env sh
# R945：release-check.sh 第 1 节「零警告」过滤的双向门。
#
# 缺陷形状：第 1 节把 make code888 输出里所有含 `note:` 的行当编译告警，
# but scripts/dep-closure.sh:299 的
#   `dep-closure: note: skip unknown code888 unit '…' (tests/…)`
# 是依赖闭包生成器的既有良性 note（测试 .lpr 里的非 code888 单元名），
# 每次触发都会误报 `entry build not warning-free`，使发布门红即停。
#
# 本门双向断言：
#   - 三类良性行（check-core rev 漂移 note / compile-pas 回显 / dep-closure note）
#     过 release-check.sh 的 benign 过滤后**不得**命中告警正则；
#   - 真实 Warning / Error / Fatal 行仍**必须**命中（防把过滤放宽成全放行）。
# 退出 0 = 双向成立；1 = 过滤漏良性或误放真告警（点名行）。
set -u

ROOT="${1:-$(cd "$(dirname "$0")/.." && pwd)}"
P="$ROOT/scripts/release-check.sh"
[ -f "$P" ] || { echo "check-release-filter: missing $P"; exit 1; }

# 从脚本里取当前 benign 与 alert_re 表达式（单点真源，不在本门复制第二套）
BENIGN=$(sed -n "s/^benign='\(.*\)'$/\1/p" "$P" | head -1)
ALERT=$(sed -n "s/^alert_re='\(.*\)'$/\1/p" "$P" | head -1)
if [ -z "$BENIGN" ] || [ -z "$ALERT" ]; then
  echo "check-release-filter: FAIL (benign/alert_re expression not found)"
  exit 1
fi

fail=0
probe() { # probe <want: clean|alert> <line>
  want=$1; line=$2
  hit=$(printf '%s\n' "$line" | grep -vE "$BENIGN" | grep -qiE "$ALERT" && echo yes || echo no)
  if [ "$want" = clean ] && [ "$hit" = yes ]; then
    echo "check-release-filter: benign line misjudged as alert: $line"; fail=1
  elif [ "$want" = alert ] && [ "$hit" = no ]; then
    echo "check-release-filter: real alert wrongly filtered: $line"; fail=1
  fi
}

probe clean "note: checkout != recorded rev (expected: record = last verified point)"
probe clean "sh scripts/compile-pas.sh code888 build/bin/code888 programs/code888.lpr"
probe clean "dep-closure: note: skip unknown code888 unit 'code888.phase1' (tests/phase1/test_phase1.lpr)"
probe alert "code888.cli.pas(123,4) Warning: Local variable foo does not seem to be initialized"
probe alert "code888.cli.pas(9,2) Error: Identifier not found X"
probe alert "Fatal: Compilation aborted"

if [ "$fail" -ne 0 ]; then
  echo "check-release-filter: FAIL"
  exit 1
fi
echo "check-release-filter: PASS (3 benign ignored, 3 real alerts still caught)"
exit 0
