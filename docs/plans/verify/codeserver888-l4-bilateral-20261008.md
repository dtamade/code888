# codeServer888 L4 双边见证报告（首份，2026-10-08）

> 主源 `docs/plans/codeServer888.md` §8 / §9c / §12-L4；B 章 T-B1/A-B1。
> 本报告只补双边数与见证，不设新门，不判胜负；本仓阈值零改动。

## 1. 六要素留痕（双边）

- 同数据：本仓 `bench_phase1` 固定负载 + 三口径固定波形（`bench_turn` N 会话各一 turn / `bench_reactor` 256 连接 / `bench_sched` 8 项）；grok-build 对端 `pager/benches/render.rs`（per-frame + setup 不计入 + `REVEAL 3000`）/ `resize.rs`（120×50 + `TURNS 400` ~3200 entries/5MB）/ `search.rs`（`CORPUS 30000`）/ `shell/benches/session_list.rs`（3000 workspaces/9864 summaries）。
- 预热：本仓 `BENCH_MIN_MS=300` 采样窗；对端 criterion 默认预热（`render.rs` setup 闭包外置）。
- 多轮统计：本仓 `BENCH_REPEAT=3` 取最优；对端 criterion 多采样（`session_list.rs` 4–8 分钟）。
- 固定优化：本仓 FPC `-MObjFPC -Sh -O1 -gl -Sg`（FPC 3.3.1）；对端 `cargo bench` release profile（edition 2024，criterion 0.6）。
- CPU 亲和：未绑核（本机 44 核共享机，load 见本节环境行；判据取多轮最优降误报）。
- 环境：本机 44 核 Linux；本仓 core pin `rev=6deec8ca137230b4731c46e27e7c7fc019ee9481 date=2026-10-08`（`NEXTPAS_CORE.pin:45-49`，d2679918→6deec8ca13 SortFlat 链接修复跟进：`SortFlat` 去 inline，本仓冷树全量链接恢复；前序 d2679918 WS 升级修复跟进：`WsAppendChunk` 去 inline，本仓 test_http 8 处 loopback dial-up 根因）；本仓 HEAD 见签出；对端 rev `f0e3be1100ef5252488e3be8bb0e91cf68d8c305`（`git -C ~/projects/grok-build rev-parse HEAD`）；对端构建 `CARGO_TARGET_DIR` 外置（见 §3）。

## 2. 双边数表（首份，不判胜负）

| 口径 | 本仓数（L4 基线） | 对端数（同机见证） | 结论 |
|---|---|---|---|
| turn 吞吐 | 快体 `Stats/Gate/Retry` + `Feeder/AsyncPending` 全 PASS（`bench-check.sh:153-169` THR `350/950/2500/350/300`）；波形 `ceil(N/44)×单turn` N=256→1865ms 饱和约 137 turn/s（L4-20261002）；小探针 N=64→2417ms/峰值 13/26 turn/s 仅记录（L4-20261005） | 无同口径数（`grep bench_turn\|bench_reactor\|perWake\|pumpPartial ~/projects/grok-build` 零命中；对端 turn 面为会话级 spawn 单层 `admission.rs DEFAULT_MAX_CONCURRENT=32` + hub-sdk 三级 `1024/16/256/3s -32016`，非 turn 吞吐 bench） | 只补数，不判胜负 |
| reactor 三事上限 | 快体 `peak-workers ≤250` PASS；重型 256×4×8 `responses 1024/1024 elapsed 23ms 43326–44521 rps peak_threads 10`；F2 `perWake=1/drainSub=连接数+1/pumpPartial=0/watchPeak=0` 不拆 reactor | 无同口径数（对端为瘦 `tokio::select!` + `RESIZE_DEBOUNCE=16ms`，无 perWake/pumpPartial/watchPeak 量表） | 只补数，不判胜负 |
| TUI 帧成本 | `bench_tui` 29 Adds（12+4+3+1+4+5 谱系）+ t18b 三门 `50/30/16ms`；等价渲染路径同机 release 对比打字 62×超/全屏 2.1×超（PERFORMANCE §4.1） | 对端 criterion 四基准存在（render/resize/search/edit_highlight）+ PTY `--write-baseline/--baseline + >15% p99` 门；同口径 per-frame 数待 `--write-baseline` 落盘后另刀补 | 只补存在性，不判胜负 |

## 3. 见证证据（对照仓零改动）

- 对端编译见证：`CARGO_TARGET_DIR=/home/dtamade/.cache/gotmp/grok-goal-f7cf74762db9/implementer/grok-bench-target timeout 550 cargo bench -p xai-grok-pager --bench render --no-run --manifest-path ~/projects/grok-build/Cargo.toml` EXIT 0（`render` bench 可编译；产物仅落外置 target，见 `release/.fingerprint/xai-grok-pager-render-*`；6.1G）。
- 对照仓干净：`git -C ~/projects/grok-build status --porcelain` 空；`git -C ~/projects/grok-build rev-parse HEAD` = `f0e3be1100ef5252488e3be8bb0e91cf68d8c305`。
- 本仓复验：`BENCH_MIN_MS=300 build/bin/bench_phase1` + `scripts/bench-check.sh`（r2 全绿：19 PASS 2 WARN 0 FAIL，`sched.ExecAdmit.mult 4.52µs≤30` PASS；r1 `git.Blame.small` 单轮 FAIL 经 r2 转绿，属共享机负载抖动，非结构回归；full bench-check r2 五腿全 `全部断言通过` BENCHCHECK_EXIT=0，见 full.log）。
- 阈值零改：`git diff -- scripts/bench-check.sh benchmarks/tui/bench_tui.lpr` 数值行空（仅注释/头注/Add 行变更）；`benchmarks/bench-slow-thresholds.txt` 仅首行注记追加。

## 4. 诚实行（未比项，不虚构）

- 完整 App 全链路队列（事件循环 + 业务装配 + 端到端输入→渲染延迟）未与 grok-build 同条件对比（沿 `PERFORMANCE.md:80-81` 口径边界，需同机 pty 全链路复跑，另刀）。
- 对端 `session_list` 4–8 分钟重基准未跑门（Non-goals 明示）；对端 per-frame 绝对数待 `--write-baseline` 落盘后另刀补。
- 本报告不判双边胜负；双边胜负待六要素全对齐 + 大语料固定（PERFORMANCE §4.5 三档）+ 基线 JSON 落盘后另刀判。
