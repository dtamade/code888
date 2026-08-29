#!/usr/bin/env sh
# 生成 bench-check 建议阈值（中位数 *5 自适应，防手工漂移）
# 用法：BENCH_MIN_MS=80 build/bin/bench_tui 2>&1 | scripts/gen-bench-thresholds.sh
# 输出：建议的 THR 行（可直接贴入 scripts/bench-check.sh）
set -eu
awk '
  $3=="iters" {
    name=$1; per=$4; unit=$5;
    if (unit=="ms/op") per=per*1000;
    # 自适应：阈 = per * 5（5× 余量，与现有 4-40× 对齐，取下整）
    thr=int(per*5+0.5);
    # 下限类（Kops/s）反向：thr = kops /5
    # 仅对吞吐类做下限
    if (name=="tui.Scrollback.append-throughput") {
      # kops 在 $6
      kops=$6; thr=int(kops/5+0.5); if(thr<5) thr=5;
      printf "%s:-%d  # %.2f Kops/s *0.2\n", name, thr, kops
    } else if (name=="tui.ThemeValidate.throughput") {
      # T10 ThemeValidate 吞吐为 µs/op 上限（≤5.00µs），非 Kops 下限
      printf "%s:%d  # %.2f µs/op *5\n", name, thr, per
    } else if (index(name,"throughput")>0) {
      # 其他吞吐类若需可扩展（Kops/s 下限）
      kops=$6; thr=int(kops/5+0.5);
      printf "%s:-%d  # %.2f Kops/s *0.2\n", name, thr, kops
    } else {
      printf "%s:%d  # %.2f µs/op *5\n", name, thr, per
    }
  }'
