#!/usr/bin/env sh
# 全量须经顶层：make FULL=1 <target>；禁直跑全量（资源节流）。
# 生成 bench-check 建议阈值（中位数 *5 自适应，防手工漂移）
# 用法：BENCH_MIN_MS=80 build/bin/bench_tui 2>&1 | scripts/gen-bench-thresholds.sh
# 输出：建议的 THR 行（可直接贴入 scripts/bench-check.sh）
set -eu
awk '
  $3=="iters" {
    name=$1; per=$4; perunit=$5; rate=$6; rateunit=$7;
    # 上限一律折算 µs/op（ns/ms/op 归一），下限一律折算 Kops/s
    # （ops/s÷1000，Mops/s×1000），与 bench-check.sh 同口径。
    if (perunit=="ns/op") per=per/1000; else if (perunit=="ms/op") per=per*1000;
    if (rateunit=="ops/s") rate=rate/1000; else if (rateunit=="Mops/s") rate=rate*1000;
    # 自适应：上限阈 = per * 5，下限阈 = rate / 5
    thr=int(per*5+0.5); if (thr<1) thr=1;
    kth=rate/5;
    if (index(name,"throughput")>0 && name!="tui.ThemeValidate.throughput" && name!="tui.StatusStripEscapes.throughput") {
      printf "%s:-%.3f  # %.3f Kops/s *0.2\n", name, kth, rate
    } else {
      printf "%s:%d  # %.3f µs/op *5\n", name, thr, per
    }
  }'
