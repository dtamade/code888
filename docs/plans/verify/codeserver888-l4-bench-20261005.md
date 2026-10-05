# codeServer888 L4 bench 对标报告（2026-10-05）

> 主源 `docs/plans/codeServer888.md` §8 / §9c / §12-L4 收敛证据。本轮只钉本地引擎成本，不卡 hub。
> 旧报告 `codeserver888-l4-bench-20261002.md` 为档案不动；本报告为 2026-10-05 新跑收敛。
> 范围：只碰 `benchmarks/`（只读执行）+ 阈值脚本（只读执行）+ 报告文档；`src/`、`tests/`、CONTRACT、Makefile 零改。
> 验收轮（2026-10-05 晚）：`NEXTPAS_CORE=<pin-1e22f5e> BENCH_MIN_MS=300 BENCH_REPEAT=3 timeout 3600
> make bench-check` 单次全量 EXIT 0，5 腿各 3 轮，`bench-check: 全部断言通过` 共 5 次；
> 合计通过 48 行，WARN 1 行（`tui.DiffInto.multi-dirty10 55.54µs`，紧门 86，20% 级可见非红），失败 0，
> `no-threshold` 9 行仅打印。本节以下各数均为该验收轮合成判读值。

## 0. Hypothesis / Change / Before / After / Decision / Notes

| Hypothesis | Change | Before (20261002) | After (本轮) | Decision | Notes |
|---|---|---|---|---|---|
| 阈值零改下三口径仍绿 | 零改重跑默认门 | 全绿（3 轮取优） | 全量单次 EXIT 0（5 腿各 3 轮，48 通过 WARN 1 失败 0） | keep（阈值零改纪律继续） | 快体进门，重型波形备查；WARN 按 3 轮取优判定 |

## 1. 六要素留痕

- 同数据：`bench_phase1` 固定负载 + 三口径固定波形（`bench_turn` N 会话各一 turn / `bench_reactor` 256 连接 / `bench_sched` 5 项）。
- 预热：`BENCH_MIN_MS=300` 采样窗（Makefile L377-381；B123：100ms 窗调度毛刺误报，300ms 稀释 3×）。
- 多轮统计：`BENCH_REPEAT=3` 取最优（`scripts/bench-repeat.sh` 全 53 行；各轮原文进 stderr，合成判读进 stdout）。
- 固定优化：同一 FPC 构建旗标（`$(FPC) $(FPC_FLAGS)`，`FPC_MODE=-MObjFPC -Sh -O1 -gl -Sg`，FPC 3.3.1，见 Makefile L7-12）。
- CPU 亲和：未绑核（本机 44 核共享机，load 波动；判据取 3 轮最优降误报，持续性结构回归仍每轮红）。
- 环境：本机 44 核 Linux + FPC 3.3.1；core pin `1e22f5e49f2167215100021f2a2047526e03bb6e date 2026-10-04`
 （`check-core-pin: PASS`）；本仓 HEAD `22eda96`；开工 load 约 68（超核），收敛时约 14–21；
  `/` 使用率约 90–91%；门禁日志落 goal SCRATCH `l4-bench-check.log`，合成判读行本节收录。

## 2. 三口径实测

| 口径 | 结论 | 证据 |
|---|---|---|
| turn 吞吐 | 快体三行全 PASS（验收轮 `Stats 49.89µs≤350` / `Gate 106.63µs≤950` / `Retry 299.88µs≤2500`）；波形小探针 N=64 fake 300ms→墙钟 2417ms、PoolStarted 峰值 13、吞吐 26 turn/s（高负载机读数，仅记录不设新门；全波形 N=64/128/256 大探针引用 20261002 结论 `ceil(N/44)×单turn`、饱和约 137 turn/s） | `bench_turn` 快体（`bench_turn.lpr:292-307`）；波形 `RunWave:72-188` |
| reactor 三事上限 | 快体 `peak-workers 49.28µs≤250` PASS；重型 256×4×8：responses 1024/1024、elapsed 23ms、43326–44521 rps、peak_threads 10；F2 差值 `frames=1025 readKB=90 perWake=1 drainSub=257 drainPeak=7 pumpCalls=1281 pumpPartial=0 watchPeak=0 sweepN=5 sweepAvg=170`；**不拆 reactor** | `bench_reactor` 快体（`:125-137`）+ 重型（`:159-340`，`Peak<=MaxWorkers+24` 自断言 PASS） |
| TUI 帧成本 | `bench_tui` 24 行 23 PASS 1 WARN（`multi-dirty10 55.54µs≤215`，紧门 86 可见非红；余下 `SetString.full 366.02µs≤2050` / `viewport-100k 152.80µs≤754` / `stream-append 1210µs≤10500` / `viewport-10k 5110µs≤25000` / `Layout.assemble 2820µs≤17000` / F 系列 4 项远低于 50000） | `docs/tui/PERFORMANCE.md` §4.1（THR=5 轮最差×5）+ t18b 双门 |

- `bench_turn_real`（H1+SSE 真实端点）为三口径外补充口径：快体两行全 PASS
 （验收轮 `Feeder 67.29µs≤350` / `AsyncPending 54.46µs≤300`），FAST 快体绿不替代 `bench_turn` 波形结论。
- `bench_sched` 二进制不在 `bench-check` 依赖内；sched 门经 `bench_phase1` 同函数体交叉输出等效覆盖
 （Makefile L320-322 注）：验收轮 phase1 侧 6 行全 PASS（`Decide 0.59µs≤5` / `Gate.fast 25.66µs≤225` /
  `burst 3340µs≤46500` / `Flock 408.54µs≤1680` / `gate-combo 533.25µs≤8100` / `poolReuse 95.87µs≤10800`）；
  另轻量快跑交叉 `BENCH_MIN_MS=200 build/bin/bench_sched`：7 项量级一致
  （`Decide 613.9ns` / `fast-path 26.75µs` / `burst 3.66ms` / `Team.pool-stats 369.51µs` /
  `Flock 447.23µs` / `combo 561.65µs` / `poolReuse 96.14µs`），`Team.pool-stats` 无阈值行原样 `no-threshold` 记录。

## 3. 门禁结果

- `make bench-check`（`NEXTPAS_CORE=<pin-1e22f5e>`，`BENCH_MIN_MS=300 BENCH_REPEAT=3`）单次全量：
  5 腿各 3 轮原文进 stderr、合成判读进 stdout，`bench-check: 全部断言通过` 共 5 次，EXIT 0
  （完整日志 goal SCRATCH `l4-bench-check-full.log`）。
  合计通过 48 行（各腿合成判读去重后行数），WARN 1 行（`tui.DiffInto.multi-dirty10` 紧门可见，
  20% 级可见非红），失败 0，跳过 0
 （`no-threshold` 9 行仅打印不计失败，`Team.pool-stats` 在列）。
  先前 `timeout 1200` 中断的分腿补跑结论被本次单次全量取代，不再作为门禁依据。
- 阈值零改动：`git diff --stat -- scripts/bench-check.sh benchmarks/ scripts/bench-repeat.sh
  scripts/gen-bench-thresholds.sh` 为空 + `git diff -- benchmarks/bench-slow-thresholds.txt` 为空
 （执行真相即双源：`bench-check.sh` THR 表 + `bench_tui.lpr` 常量；`benchmarks/` 内无独立阈值文件）。
- D8 单轮红闭环：`turn.Stats.snapshot` 验收轮 49.89µs（远低于紧门 87.5µs），D8 单样本 158.57µs
  波动关闭。
- 补刀复核（2026-10-05 晚，槽位空闲后单轮复验）：phase1 单轮 1 WARN（`sched.Flock.read-write 428.58µs`，
  紧门 672，20% 级可见非红）+ 全断言通过；tui 单轮 24 PASS、1 WARN（`DiffInto.multi-dirty10 55.79µs`，
  紧门 86）+ 全断言通过。WARN 均为紧门可见、硬门远余量，无结构回归。

## 4. grok-build 对标声明（诚实口径）

grok-build 侧无同机可跑二进制，本次为**单边基线报告**，非双边胜负结论。
三仓对照只借布局（codex 出站穿透 + 双循环读写分离 / opencode 同仓 server+cli + 调用点配额 / grok-build leader 独立进程 + 三级准入 + 具名 shed），不抄包名与 API，实现不 `uses` 对照仓。

## 附录 A. TBench 计时窗只读审计（codex `with_inputs` 对照，一行结论）

结论：三口径快体均为“夹具在计时窗外建一次、窗内只测本体”，与 codex `with_inputs` 不计入测量同形；
`bench_sched` 的 `Team.pool-stats` 例外在窗内建 team（`bench_sched.lpr:274-312` echo 2 输入快迭代），
属有意快迭代取数，不改 bench。
行号：`bench_tui.lpr:333-352`（2000 串建一次）/ `:533-543`（`BenchMinDuration` 窗）；
`bench_phase1.lpr:850-853`（四夹具窗外一次）/ `:882-887`（sched 六行）；`bench_sched.lpr:314-322`（窗）；
`bench_turn.lpr:214-231`（`TSessionGateTable.Create` 在窗内，200 次往返均摊，纯开销本体）；
`bench_turn_real.lpr:84-95`（纯读数无夹具）。
本轮零改 bench 文件（`git diff -- benchmarks/` 空）。

## 附录 B. 缺席矩阵与 D1–D6 重入条件

- D1 双边：重入需 `cargo build --release -j8` 同机编出 grok 对等二进制 + 同六要素 + 版本 pin。
- D2 结构化：per-platform 基线 JSON + `BENCHMARK JSON` 行 + 机器指纹另刀。
- D3 规则：改阈值附三轮原文 + 生成器输出 + `--write-baseline/--baseline` 语义另刀。
- D4 全链路：PTY 全链路复跑按 `PERFORMANCE §4.4` 另刀。
- D5 三池/Team/F-series 基线回写另刀。
- D6 CI 单轮省时间另刀。
- 慢波形：`make bench-slow` 全波形本轮未跑（T10 手动档备查），`bench-slow-thresholds.txt` 零改。
