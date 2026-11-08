#!/usr/bin/env sh
# R944：core 检出解析必须单源（scripts/core-resolve.sh）。
#
# 缺陷形状（G-02 复现）：release-check.sh 第 7 节与 check-core-negatives.sh
# 各自复制了一套旧解析链，缺省落到 `<parent>/nextPas/core`（core main
# 本体，多人共享、常有他人在途脏文件）；而 Makefile `NEXTPAS_CORE ?=` 与
# scripts/core-resolve.sh 同序地优先选 `.worktrees/code888-core-main/core`
# 干净消费检出。发布门因此会对「别人的脏树」误报 core tree dirty，
# 且发布包内嵌的 NEXTPAS_CORE.rev 复现判据落在错误的树上。
#
# 本门断言：两脚本不得再出现旧链的判别字面，必须经 core-resolve.sh
# 取路径。退出 0 = 收敛；1 = 仍有复制链（点名文件+行）。
set -u

ROOT="${1:-$(cd "$(dirname "$0")/.." && pwd)}"
fail=0

for f in scripts/release-check.sh scripts/check-core-negatives.sh; do
  p="$ROOT/$f"
  [ -f "$p" ] || { echo "check-core-resolve-single: missing $f"; fail=1; continue; }
  # 旧链判别字面（存在性判断 + 直接赋 main 本体路径）
  bad=$(grep -nE 'ROOT/\.\./nextPas/core/src|HOME/projects/nextPas/core"|CORESRC="\$ROOT' "$p" || true)
  if [ -n "$bad" ]; then
    echo "check-core-resolve-single: $f still has a private resolve chain:"
    echo "$bad" | sed 's/^/  /'
    fail=1
  fi
  # 必须引用单源
  if ! grep -q 'core-resolve.sh' "$p"; then
    echo "check-core-resolve-single: $f does not use scripts/core-resolve.sh"
    fail=1
  fi
done

if [ "$fail" -ne 0 ]; then
  echo "check-core-resolve-single: FAIL"
  exit 1
fi
echo "check-core-resolve-single: PASS (release-check + check-core-negatives use the single resolver)"
exit 0
