# codeServer888 L4 bench 对标报告（2026-10-02）

> 主源 §8/§9c/§12-L4 收敛证据。本轮只钉本地引擎成本，不卡 hub。

## 1. 六要素留痕

- 同数据：`bench_phase1` 固定负载 + 三口径固定波形（`bench_turn` N 会话各一 turn / `bench_reactor` 256 连接 / `bench_sched` 5 项）。
- 预热：`BENCH_MIN_MS=300` 采样窗（Makefile L377-381；B123：100ms 窗调度毛刺误报，300ms 稀释 3×）。
- 多轮统计：`BENCH_REPEAT=3` 取最优（`scripts/bench-repeat.sh` 全 53 行；各轮原文进 stderr，合成判读进 stdout）。
- 固定优化：同一 FPC 构建旗标（`$(FPC) $(FPC_FLAGS)`，见 Makefile bench 配方）。
- CPU 亲和：未绑核（本机 44 核共享机，load 波动；判据取 3 轮最优降误报，持续性结构回归仍每轮红）。
- 环境：本机 44 核 Linux + FPC 构建；完整日志见 goal SCRATCH `bench-check.log`。

## 2. 三口径实测

| 口径 | 结论 | 证据 |
|---|---|---|
| turn 吞吐 | `ceil(N/44)×单turn`；fake 300ms 下 N=64→670ms、128→1005ms、256→1865ms；饱和约 137 turn/s | CONTRACT §C8.1（daemon.pas 注记）；`bench_turn` 波形 |
| reactor 三事上限 | frames 恒等请求数（一帧不丢）；perWake=1；pumpPartial=0、watchPeak=0；64→128 翻倍吞吐基本持平、线程恒 10；**不拆 reactor** | CONTRACT §F2；`bench_reactor` f2 行 |
| TUI 帧成本 | `bench_tui` 19 项 + t18b ms 硬门；阈值常量见 `benchmarks/tui/bench_tui.lpr` L82-90 | `docs/tui/PERFORMANCE.md` §4.1（THR=5 轮最差×5） |

## 3. 门禁结果

- `make bench-check`：全绿（`bench-check: 全部断言通过`；phase1 快体 + tui + turn/turn_real/reactor FAST 快体）。
- 阈值零改动：本轮 `git diff --stat -- scripts/bench-check.sh benchmarks/tui/bench_tui.lpr` 为空（执行真相即双源：`bench-check.sh` THR 表 + `bench_tui.lpr` 常量；`benchmarks/` 内无独立阈值文件）。
- `bench_turn_real`（H1+SSE 真实端点）为三口径外补充口径，FAST 快体绿不替代 `bench_turn` 波形结论。
- `bench_sched` 二进制不在 `bench-check` 依赖内；sched 门经 `bench_phase1` 同函数体交叉输出等效覆盖（Makefile L320-322 注）。

## 4. grok-build 对标声明（诚实口径）

grok-build 侧无同机可跑二进制，本次为**单边基线报告**，非双边胜负结论。
三仓对照只借布局（codex 出站穿透 + 双循环读写分离 / opencode 同仓 server+cli + 调用点配额 / grok-build leader 独立进程 + 三级准入 + 具名 shed），不抄包名与 API，实现不 `uses` 对照仓。
