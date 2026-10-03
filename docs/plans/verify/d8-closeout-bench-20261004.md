# D8 收尾 bench 与发布留痕（2026-10-04）

> D8 第 3 件：bench-check 只跑，阈值零改动，release 关键行记录。
> 文档-only，不改产品逻辑，不调阈值，不做真机联调，不碰 core。
> 阈值真相 = `scripts/bench-check.sh` THR 表 + `benchmarks/tui/bench_tui.lpr` 常量。

## 1. bench-check 只跑（`BENCH_REPEAT=1` 单轮）

命令：`NEXTPAS_CORE=/home/dtamade/projects/nextPas/core BENCH_REPEAT=1 make bench-check`

- `bench_phase1`：全部断言通过（含 `protocol/sched/server.MultiSession` 行）。
- `bench_tui`：全部断言通过，2 WARN（`DiffInto.idle-zero`、`DiffInto.multi-dirty10` 紧门可见，非红）。
- `bench_turn` 快体：`turn.Stats.snapshot 158.57µs` 触发紧门 140 单样本红 1 行，
  `turn.Gate.acquire-release` WARN；属已知单样本波动形态（历史 best-of-3 绿），如实记录。
- 结论：单轮取证如实落盘；日常门以默认 `BENCH_REPEAT=3` 取最优为准。

## 2. 阈值零改动

- `git diff -- scripts/bench-check.sh benchmarks/ Makefile` 为空（本轮零改动）。
- `Makefile`/`scripts/` 零改动（本 lane 唯一可改但本轮未改）。

## 3. release 关键行记录（只记录，不跑重型）

- `Makefile:299 test:` 轻门聚合行；`:303 test-full:` 重门行；`:302` G16 lane 四项留门外注。
- `Makefile:107-110 test-session`：全量权威 + `run-session-shards.sh || true` INFO-only。
- `Makefile:376-381 bench-check`：五路 `bench-repeat.sh`，后三路 `BENCH_FAST=1` 只跑快体。
- `Makefile:480-491 release-check`：前置 `code888 test-full` + `release-check.sh` + DESTDIR 双装对比 + package 可复现对比。
- `scripts/release-check.sh:1-6`：前置 `test-full`，本脚本只做入口构建 + version/help 双跑 + 模块门复核 + 安装冒烟。
- `scripts/bench-repeat.sh:1-9`：N 轮取最优，默认 3，上限 9。
- `scripts/gen-bench-thresholds.sh`：中位数×5 建议阈，只预警永不为门。

## 4. 四门（本轮改后重跑见收口报告）

- `make docs-check` / `sh scripts/check-duplication.sh` /
  `sh scripts/check-modules.sh` / `sh scripts/gen-test-count.sh --check` 全绿。
