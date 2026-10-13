#!/usr/bin/env sh
# 全量锁守卫（资源节流）：test/check/bench/smoke/stress/purge 默认无 FULL=1 即 exit 1 拒绝。
# 全量须经顶层：子构建/脚本不得直跑全量，须经 make FULL=1 <target>。
# 用法：sh scripts/full-guard.sh <kind> [detail]
#   kind: test|check|bench|smoke|stress|purge|release|e2e
#   FULL=1 时 exit 0 放行；否则打印可用子集命令后 exit 1。
#   FULL 显式下传：调用方须 FULL=$(FULL) 透传子 make。
set -u
KIND="${1:-}"
DETAIL="${2:-}"
if [ "${FULL:-}" = "1" ]; then exit 0; fi
echo "FULL-GUARD: refuse $KIND $DETAIL (need FULL=1)" >&2
echo "可用子集命令（日常，无需 FULL=1）：" >&2
case "$KIND" in
  test)
    echo "  make test TEST_ONLY=protocol        # 模块子集过滤（空格分隔多模块）" >&2
    echo "  make test-quick MOD=protocol        # 秒级快跑目标" >&2
    echo "  make test-parallel MOD=protocol JOBS=4  # 受控并行（编译仍串行）" >&2
    echo "收尾全量：FULL=1 make test | FULL=1 make test-full" >&2
    ;;
  check)
    echo "  make check-modules | make check-duplication | make docs-check | make check-core" >&2
    echo "  make check-quick                    # 静态门禁子集" >&2
    echo "收尾全量：FULL=1 make check-full" >&2
    ;;
  bench)
    echo "  make bench-quick                    # 秒级快跑（单 bench 小窗）" >&2
    echo "  BENCH_MIN_MS=50 make bench-quick    # 降窗快跑" >&2
    echo "收尾全量：FULL=1 make bench-check | FULL=1 make bench-slow" >&2
    ;;
  smoke)
    echo "  make smoke-quick                    # 冒烟子集透传（--quick）" >&2
    echo "  python3 scripts/smoke_tui.py --quick --only round1" >&2
    echo "收尾全量：FULL=1 make smoke-tui" >&2
    ;;
  stress)
    echo "  make stress-quick                   # 日常小轮（2 进程 x 5 key）" >&2
    echo "  sh scripts/stress_setmeta.sh 2 5    # 小轮直跑（上限内）" >&2
    echo "收尾全量：FULL=1 make stress-setmeta" >&2
    ;;
  purge)
    echo "  make clean                          # 只清二进制与临时，保留共享缓存" >&2
    echo "收尾全量：FULL=1 make purge           # 全清（持锁独占）" >&2
    ;;
  release|e2e)
    echo "  make test-quick MOD=protocol | make check-quick | make bench-quick" >&2
    echo "收尾全量：FULL=1 make $KIND $DETAIL" >&2
    ;;
  *)
    echo "  make test-quick | make check-quick | make bench-quick | make smoke-quick | make stress-quick" >&2
    echo "收尾全量：FULL=1 make $KIND $DETAIL" >&2
    ;;
esac
exit 1
