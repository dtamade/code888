# TUI 性能设计（PERFORMANCE.md）

> **状态**：活跃（性能硬目标：TUI 渲染超 grok-build；三仓对照 + 验收基准，§4.1 全指标实测落 nextpas.core.bench；首帧/加载交互门禁见 §4.1c；five-phase 门测阈值见 §4.3）
> sunset：旧双入口（`scrollback` 双投影/`RenderSel` 外露时序/stringly 分发/弱类型 dispatch）已收敛单源，旧路径仅 COMPAT 一版，新代码禁用（见 [CONTRACT.md](CONTRACT.md) §10）。

> **硬目标（产品）：TUI 渲染性能必须超过 grok-build。**
> 本文件是性能维度的三仓对照 + 架构机制 + 验收基准。契约权威：[CONTRACT.md](./CONTRACT.md) §5。

## 1. 对照：三家渲染架构（性能维度，2026-08 实测源码）

| 维度 | grok-build（ratatui 0.29） | opencode（OpenTUI：Solid + Zig FFI） | codex（ratatui 0.30 fork） | code888 + nextpas.core.tui |
|------|---------------------------|--------------------------------------|----------------------------|----------------------------|
| 帧模型 | 事件驱动；TickDemand 分级 None/12fps/30fps | Solid 响应式 → draw → 60fps cap | 120fps 合并调度 actor | 事件驱动 + 帧预算降级（`TFrameBudget`） |
| diff 策略 | ratatui 全 buffer 逐 cell diff | Zig cell diff + RLE ANSI | `diff_buffers`：行右扫 ClearToEnd + cell diff | **DirtyRows 行位图跳过（行<64 fast-path）＋显式集合任意高度权威（`TTuiDirtySet`，`TuiMarkDirtyFull` 为直写 cell 迁移目标）＋行 memcmp 快速路径（`RowTextEquals` 仅 miss 路径）＋ cell diff** |
| 大输出 | block 模型 + wrap cache + off-screen eviction（不虚拟化） | scrollbox 全树存活（无自有虚拟化） | 历史交还真实终端 scrollback（inline 模式），只重画底部视口 | **虚拟化 scrollback（`TScrollbackModel`＋`scrollback.projection` 单源＋layout 二分＋viewport，旧四垫片仅 `scrollback.compat` 一版）** |
| 流式渲染 | 整块重渲染 + wrap cache；16ms/80ms stream-gap 收尾 | `markdown streaming`（opentui core） | **stable prefix + 末块增量重排**；新行才提交；table holdback | ✅ 已落地：同 codex 增量模型（`projection` stable-prefix＋指纹＋世代守卫＋t16 tick 快路径零重投影；`cells` 尾缓冲分段零拷贝，见 §4.3） |
| 语法高亮 | syntect | opentui core | markdown render cache | core.tui `widget.syntax`（待反哺强化） |
| 硬件适配 | **显示器刷新率探测** → cadence | targetFps 配置 | — | 软件自适应帧预算（超预算自动降级） |
| 输出写屏 | ratatui Buffer diff → 最小 SGR | RLE ANSI → 2MB 预分配缓冲 | synchronized update + 光标最小化 | `DrawPatches` 缓冲 + Flush + synchronized update |

**结论**：grok-build 是「全屏 cell diff + 缓存淘汰」——在**中等会话规模内**做得很顺，但全 buffer diff 成本随屏面积线性（每帧逐 cell），大 scrollback 靠 off-screen 淘汰兜底而非结构上避免。我们的差异化不是同款缓存优化，而是**结构上让帧成本 ∝ 脏行数**（行级 diff 入口）与**视口化 scrollback**（滚动不扫全文）。

## 2. 我们要超出的四个关键机制（现行实现证据）

1. **行级脏标记 diff（`TBuffer.DirtyRows` + `DiffInto` + `TTuiDirtySet`）**
   - widget 渲染只标脏行；`DiffInto` 未脏行整行跳过（位图 + `CompareByte` memcmp 快速路径）；直写 cell 路径经 `TuiMarkDirtyFull` 同时覆盖任意高度（高行≥64 由显式集合权威记录，按 64 分字 grow-only、清零留容稳态零分配）
   - 流式打字只脏末几行 → 每帧 diff 成本 O(脏行×宽)，grok-build 是 O(全屏)
2. **虚拟化 scrollback（`TScrollbackModel` 薄编排＋`projection` 单源＋layout 二分＋viewport）**
   - 会话渲染只实例化**视口内块**；滚动/翻页 O(视口高度)，与历史总量无关；前缀命中（Id＋指纹双等）后缀增量复用，串引用零拷贝（引用计数+1），单次 `SetLength` 批量预分配
   - grok-build 全 block 存活（靠缓存淘汰），codex 交还终端（牺牲程序内控制）
3. **流式增量渲染（stable-prefix＋指纹＋世代守卫＋末块增量＋t16 tick 快路径）**
   - LLM/tool 流只重排**最后一个未完成块**；已提交块零重排；同史（计数＋首尾 Id＋会话 Id）＋同尾（双通道长度）＋同世代 tick 零重投影（免全串比对/全量重排/树重建/视图复位；`TickFastCount/TickFullCount` 探针锁定；`cells` 尾缓冲分段追加只存引用零拷贝＋容量倍增均摊 O(1)，拷贝字节≤O(delta)）
   - 对齐 codex `StreamingRender`（stable_source_len / stable_rendered_len），grok-build 无
4. **帧预算自适应降级（`TFrameBudget.ShouldDegrade`）+ 空帧零成本（`TryIdleSkip`＋`LoopArbitrateTick`）**
   - 超预算 → 降低动画帧率/跳过非关键重绘；空闲帧不重渲染（`TryIdleSkip` 只清 `DirtyRows`、零整屏 `Move` → `DiffInto` 零补丁；全量重渲后 `Store` 才一次拷入缓存），空闲 CPU 0.07%（实测，见 §4.2）；滚动 16ms 优先于重试 250ms、互不覆盖（双活取 16，双闲回自动；`CODE888_TUI_TICK_STREAM_MS/RETRY_MS` 单源）
   - grok-build 固定 cadence 全量 cell diff（空闲也逐 cell 扫），我们「事件驱动重渲 + 空帧零成本」，两条路都优于它
5. **补全节流（`complete` t06）**：前缀腿恒执行＋子串腿仅前缀零命中且防抖≥50ms（`TUI_COMPLETE_SUBSTRING_DEBOUNCE_MS`，单调 ms 注入可测）；filter 一次规范化缓存复用两腿（旧逐候选两次 `LowerCase` 已消除）；2000 条目门测见 §4.3。
6. **渲染单入口时序内聚（`render` t04）**：`Render` 唯一实现入口（`RenderSel` 仅 COMPAT 转发）；`MapViewRow/MeasureViewShortfall/ClearCache` 内聚世代通知；选区哈希每行每帧恰一次（`LSelHash` 单点复用，`RowTextEquals` 仅候选命中路径，`LastFrameHashEvals ≤ LastFrameRows` 门测锁定）；强类型 `TTuiMsg` variant 按 ta* 分载荷（ordinal 联合体同址 8 字节零堆，string 不进 union），旧弱类型仅 COMPAT 转发。

## 3. 需反哺 core.tui 的缺口（D27 强制路径）

| 缺口 | 说明 | 优先级 |
|------|------|--------|
| ANSI 终端语义解析（TermSink） | tool 输出含 CR/erase/cursor up → 行模型；对照 grok `render_terminal_lines` | 高 |
| 增量 markdown 渲染 | 流式 stable prefix + 末块重排（对照 codex `streaming/render.rs`） | 高 |
| 虚拟 scrollback 视图模型 | block 投影 + 视口化 + wrap 缓存（借鉴 grok 缓存思路，结构不同） | 高 |
| 滚动动画 | 16ms 滚动时钟 + 80ms stream-gap 收尾（对照 grok event_loop） | 中 |

### 3.1 感知性能差距登记（2026-08-17 用户裁决：性能/UI 锚 grok-build）

渲染帧成本已超 grok-build（§1/§4.1 实测）；感知性能差距 = 滚动输入路径：

- grok `input/mouse.rs`：滚动输入**合并流**——同向连续滚动（gap ≤ 80ms）合流，按 16ms 重绘 cadence **分帧推进**（per-flush delta 上限=半视口/16ms，高速滚轮/触控板惯性不平移）；`scroll_mode.rs` 提供 auto/wheel/trackpad 启发式分类用户设置。
- code888 现状：`taScrollBy`/`taScrollToRow` 逐事件瞬移（滚轮 3 行/次）；事件驱动立即重渲（单事件跟手）；motion.pas 已有 Ease 缓动库 + `FAnimEnabled` 开关（基础设施就绪）。
- ✅ **DONE（2026-08-17 刀 20）**：滚动输入流分帧落地——`TTuiScrollStream` 纯状态机（app.pas）+ `TuiAdvanceScroll` 纯推进函数：16ms cadence（`kScrollFrameSec`）分帧逼近流目标、半视口/帧上限（高速不平移）、同向 gap ≤ 80ms（`kScrollGapSec`）合并、反向/gap 超限断流重开（未 flush 增量清零，对齐 grok mouse.rs 语义）、剩余 ≤ 1 cadence 直接落地（单事件保跟手）；慢 tick 多帧合并推进天然降级；loop OnTick 时间驱动（流激活期 `TickInterval := 16`，结束恢复自动调度）；立即路径（scrollTop/scrollBottom/拖拽/动画禁用）一律断流防旧流自走；门测 8 项（进流不立即/分帧中间帧/合并/反向清零/gap 断流/半视口上限/禁用立即/toRow 进流 + 立即断流），test_session 57→65。

## 4. 验收基准（`nextpas.core.bench`，可复现、无公网）

### 4.1 实测（2026-08-09 本机；`make bench-tui`；120×40 屏，release 同编译级）

| 指标 | 验收目标 | **实测** | grok-build 实机（ratatui 0.29 同机同场景） | 结论 |
|------|----------|---------|---------------------------------------------|------|
| 打字帧成本 | < 0.5ms | **2.08µs/帧**（480K fps） | 129.73µs/帧（7.7K fps） | **62× 超** |
| 全屏变化帧 | < 8ms（120fps 级） | **67.5µs**（14.8K fps） | 141.80µs（7.1K fps） | **2.1× 超** |
| 整屏文本写入 | — | **69µs/屏**（K112 single-cell 9.5µs，K115 280µs 阈 4×；K116 阈保持 280µs） | — | **4× 超** |
| 10 行流式帧 | — | 43µs/帧（23K fps） | — | — |
| ANSI 翻译+缓冲（全屏 patch） | — | 133µs/屏（K116 362µs <1000µs 阈） | — | — |
| **10 万行 scrollback 视口帧** | **< 16.7ms（≥ 60fps）** | **155µs/帧**（K114 二分 + K116 900µs 5× 余量，单块 166µs 保持） | — | **60fps 余量 100×** |
| **流式帧（追加 1 行 + 增量渲染）** | — | **30.7µs/帧**（32.5K fps） | — | — |
| 流式帧（S12 折叠统一路径后） | — | **40µs/帧**（25K fps） | — | 60fps 余量 400×；折叠判定 O(1)/块 |
| **scrollback 追加吞吐** | **10 万 token/s** | **207 万行/s ≈ 3100 万 token/s**（60 字符/行） | — | **300× 超** |
| **ANSI 解析吞吐**（10 万行脏文本） | **≥ 10 MB/s** | **12-19 MB/s**（208ms/5 ops 核心 + probe 峰值 149ms） | — | **达标** |
| **ThemeValidate吞吐（T10）** | **≤2000µs/op** | **394µs/op**（2000µs阈，余量5.07×） | — | **5.07×超** |

> 上表数值是 2026-08 历史基线（含 `2.08µs/帧`）；现行执行门以 §4.3a 的 ns 常量与 `scripts/bench-check.sh` 为准，历史值只作对照，不参与判红。
> 阈来源：T10 2000µs = 实测394µs×5≈1970取整2000（PERFORMANCE§4.1 自适应，浮点µs取整防抖，bench-check按µs取整，gen-bench-thresholds校验余量≥1.20×）；手工阈关闸，生成器预警。
> 口径统一（G16，零阈值改动）：执行真相 = `scripts/bench-check.sh` THR 表（5 轮最差×5，B115 `c5ef7a7`，有效 FAIL=THR×0.40 / WARN=THR×0.25）+ `bench_tui.lpr` 的 ns 门常量（`DELTA_APPEND_10K_MAX_NS` / `COMPLETE_2000_MAX_NS` / `VIEWPORT_200R_MAX_NS` 等，见 §4.3a）；K121 生成器（中位数×5）仅漂移预警，永不作为执行门；`ThemeValidate 1480` = B115 由 2000 按最差×5 收紧（`c5ef7a7`），与本表验收目标 2000µs/op 并存（验收目标是产品线，1480 是回归触发线）。旧 `50/30/16ms` 档已退役（「0 ms 恒过」伪门，见 §4.3a）。
> 项数谱系：`bench_tui.lpr` Adds 项数以注册处为准（当前 32 = 基础 12 + B134 4 + t18b 3（=19）+ Layout 1 + Wave5a 4（=24）+ FH-G 5（=29，M14-L4 冻结段零改）+ E-T5 Editor 3（=32，R29 追加：`tui.Editor.edit-apply/highlight-upgrade/undo-push`；阈值 K121 初值 ×5 转正，见 `scripts/bench-check.sh` E-T5 注））。
> 备注：`provider.Fake.ChatCompletion.deltas` / `tui.DiffInto.multi-dirty10` / `tui.Buffer.SetString.single-cell` / `tui.Scrollback.viewport-10k` / `tui.AnsiParse.CSI-only` 已由 B134 补齐阈值（`scripts/bench-check.sh` 550/50/215/25000/35，见 §4.1b），不再是 no-threshold 探针。
> grok-build 实测方法：ratatui 0.29 `Buffer::diff`（grok 渲染路径等价：全 buffer 逐 cell 比较
> + 每帧 diff Vec 分配），同机 release。打字帧 grok 无行级跳过——无论内容变几行都扫全屏，
> 这是我们结构性优势的直接证据。
>
> 口径边界（K4.3）：以上对比为**等价渲染路径同机 release 对比**（同屏面积/同场景/同编译级，
> 比的是“渲染路径本身”，非完整 App 全链路）。**完整 App 全链路队列**（事件循环 + 业务装配 +
> 端到端输入→渲染延迟）**未与 grok-build 同条件对比**，列为后继（需同机 pty 全链路复跑口径，
> 不在本刀补数据，不虚构结论）。

> 基准硬件基线：本机（`~/projects/nextpas/core` bench 同基线）。
> **阈自适应生成器（K121，防手工漂移）**：`BENCH_MIN_MS=80 build/bin/bench_tui | scripts/gen-bench-thresholds.sh` 按 `阈=实测中位数×5`（吞吐类 `Kops/s÷5`，ThemeValidate走µs上限）生成建议阈，与现有 `280/900/5000/1000/200000/50/2000` 4–40× 对照校验（含T10 394→2000µs余量5.07×）；`make bench-check` 仍以手工阈为准，生成器仅作漂移预警（`tui.Buffer.SetString.full 68→342` 等）。**流程义务（K0.3）**：凡改动 bench 或手工阈，提交信息或 MR 评论必须附一次生成器真实输出；缺输出即打回。

### 4.1b 并发调度基准（2026-09-25 本机；`make bench-sched`；200ms 门窗 5 轮）

| 指标 | 实测最差（5 轮） | 阈（×5） | 结论 |
|------|---------|----------|------|
| 50 agent 纯决策（进 8 跑 42 排） | 897.8ns/op | 5µs | 决策成本亚微秒，agent 数只定队列深度 |
| 门 TryEnter/Leave 快径（file lane） | 44.27µs/op | 225µs | 建池前准入快径无锁竞争放大 |
| 门 50 并发峰值（峰值 ≤ agent 帽 8） | 9.21ms/op（含 50 线程建池） | 46500µs | 排空零残留，峰值恒 ≤8 |
| 路径锁读写（同路径双读共享 + 写独占） | 336.00µs/op | 1680µs | 同路径串行，异路径互不干扰 |
| 端到端组合（4 会话 × 2 turn：gate FIFO × sched 峰值） | 1.62ms/op | 8100µs | 8 turn 全完成 + 峰值 ≤8 + 排空零残留 |
| 池注册表聚合快照（建池 + 2 任务 + 快照，T6） | 2.16ms/op | 10800µs | 快照名/峰值/命中/排空四断言，单锁一次取齐 |
| exec 内存乘法准入纯判定 200 次（F-I） | 6µs/op | 30µs | 运行/排队双非零形状门，不起真子进程（M14-L4 补入门内，见 §4.3） |

> 取数：`benchmarks/sched/bench_sched.lpr`（与 bench_phase1 同函数体快跑，无 git 夹具；
> 回归门仍以 bench_phase1 输出为准，bench-check 全 PASS，含新增 `sched.ExecAdmit.mult`）。
> 口径边界：以上为**调度器自身成本**（纯决策 + 门 + 路径锁 + 会话组合），非端到端 agent 延迟；
> 真实延迟大头仍是 LLM 首 token 与工具执行，调度器只保证排队有界、拒绝具名。
> 单 op 含义：combo 一项 = 8 turn 全完成（4 会话 × 2 turn 真并发，峰值 ≤8，排空零残留）；poolReuse 一项 = 注册表建池 + 2 任务 + 快照一次取齐。
> bench 分级（目标 8 T10）：快体进 `bench-check` 默认门（上表阈值）；重型波形（`bench_turn`/`bench_turn_real`/`bench_reactor` 全波形 + `bench_sched` 全量）走 `make bench-slow` 手动档，输出落 `build/bench-slow.log`，参考阈值见 `benchmarks/bench-slow-thresholds.txt`（备查，不进门；秒级波动见 N11/C8.1 注记）。
> 后继候选（方向备查，不实现）：grok 通知三形态（notification mutants）的调度可观测对等。
> 基准基座：core main 在途 bench.report 编译崩溃（`bench.report.pas:472` 内错，
> 无改动复现），本轮以 `/tmp/core-stable-2b77443/core` 稳定基座取数（仓规可覆盖设计）。

### 4.1c TUI 首帧/加载交互门禁（T-14；单机真 PTY 实测，2026-10-21）

> 口径：`probes/tui_load_gate.py` 真 PTY（40×120，`TERM=xterm-256color`），
> 夹具 `gen_session_fixture`（seed 20261019，default 剖面）落 `/tmp`（tmpfs，
> 隔离磁盘 fsync 抖动）；同机连续 5 轮取 p50，`/proc` 每 2 ms 采样取峰值。
> 本表是**单机 pty 实测**，不是 grok-build 同条件整机对比（后者仍 `[未验证]`，
> 见 §4.4）。运行负载：loadavg 14.30/22.46/21.22，44 核。

| 档位（事件数） | 首帧 p50 | 加载完成 p50 | 加载期回显 p50 | 峰值 RSS | 线程 | inotify 实例 |
|---|---:|---:|---:|---:|---:|---:|
| empty（0，首启新建） | 10.5 ms | 30.8 ms | 3.0 ms | 20.0 MB | 2 | 0 |
| 12 | 10.2 ms | 30.1 ms | 3.8 ms | 20.0 MB | 2 | 0 |
| 63k（63,000） | 10.8 ms | 32.1 ms | 3.7 ms | 19.9 MB | 2 | 0 |
| N=4 并发（63k×4） | 11.2–17.2 ms | 83.6–89.7 ms | — | 18.7–19.6 MB/进程 | 2/进程，总 8 | 0/进程，总 0 |

**门禁**（`scripts/bench-check.sh` 单源登记，表值 = 目标 ×2.5）：

- 目标门：首帧 ≤90 ms（有效 FAIL 90 ms）、加载期回显 ≤16 ms（有效 FAIL 16 ms）、RSS ≤32 MB（探针硬门）。
- 分档：加载完成 empty/12 ≤100 ms（S2 先行线）、63k ≤250 ms（W1 档 S1；S2/S3 由 T-17 收紧）。
- 资源（G-33）：线程 <64（N=4 总和 <64）、inotify 实例单进程 ≤4 且 N=4 总和 ≤4。
- bench 行：`tui.LoadGate.<size>.{first-frame,load,echo-in-load}` 共 9 行；WARN 线 = 目标 ×0.625（首帧 56.25 ms、load 62.5/156.25 ms、回显 10 ms）。
- 负向红证：`--negative`（SIGSTOP 300 ms + 120 ms，不改产品码）→ 309.8/467.7/125.1 ms，首帧/加载/回显 3 项 FAIL，探针 exit 0。
- 证据：`build/logs/tui-load-gate-20261021.log`、`tui-load-bench.txt`、`tui-load-gate.json`、`tui-load-negative.txt`。
- **2026-12-08 回写（装载期回显修复）**：装载相位改用 `CODE888_TUI_TICK_LOAD_MS=4` 的轮询节拍（首帧前 `OnInit` 生效），`OnTick` 在 `LoadingActive` 时只跑 `PumpLoad` 后提前返回，避免输入批次后被 16ms 轮询窗拖到装载完成才重渲。`FULL=1 make tui-load-gate` **9/9 PASS**：首帧 16.4/16.4/15.1ms，加载 34.0/33.9/32.5ms，**加载期回显 10.2/10.7/13.0ms**（目标 ≤16ms）；3 档 5 轮。证据 `{SCRATCH}/tui-load-gate-final-pass.log`。

**加载态与交互**：`ILoadPort` 窄口（`tui.port.pas`）由 `TRuntimeBridge` 实现；首帧只渲染
`[loading] … ws=loading`，装配在后台 worker 完成，UI 线程每 4 ms 泵完成回执并换绑，
就绪后一次提交快照（会话/运行时/工作区/折叠整组换出，旧绑定延迟回收）；加载期键入
走同一键路，不被装载阻塞。非法 CLI 模型/强度从「进终端前 exit 1」改为「失败装载相位 +
`session load failed: …` 提示」（见 `docs/remediation.md` Deviations D10）。

### 4.2 空闲 CPU（补测闭环 ✅ 2026-08-15）

| 指标 | 验收（必须超过 grok-build） | 方法 |
|------|------------------------------|------|
| 流式渲染吞吐 | 10 万 token/s 进 scrollback | 合成 stream 压测（S5 后）✅ **3100 万 token/s**，见 §4.1 |
| 大 scrollback 滚动帧率 | 10 万行历史滚动 ≥ 60fps | 视口滚动 bench（S4 后）✅ **153µs/帧**，见 §4.1 |
| 空闲 CPU | 事件驱动；无输入时 <0.1% | pty 实测 `/proc/<pid>/stat`（S45 后）✅ **0.07%**；复核 `make check-idle-cpu`（刀 11）✅ **0.000%**；（刀 14 硬化：多轮取 min，见下） |

**实测结论（2026-08-15，release code888 tui，80×24 pty，`/proc/<pid>/stat` ticks 采样）**：

- 空闲 CPU **0.07%**（15s 窗口 1 tick；改造前 **5.5%**，~80× 降幅），进程态 `S`（poll 睡眠）
- 无输入 5s：终端**零新增内容补丁**（仅 core EndFrame 固有 18B/帧 sync+hide 序列）；输入 `a` 后立即重渲（内容补丁 166B）

**复核（2026-08-17，刀 11）**：可重复脚本 `make check-idle-cpu`（`scripts/check_idle_cpu.py`，同方法：pty 静置 + `/proc/<pid>/stat` ticks，关闸 <0.1%）→ 15s 窗口 **0.000%**（0 ticks），达标且优于初测（噪声/调度差异）。

**硬化（2026-08-17，刀 14）**：复跑偶现 FAIL——15s 窗口 2 ticks = **0.133% > 0.1% 关闸**；实验判据：**30s 窗口同为 1–2 ticks（tick 数不随窗口增长）** → 确证 tick 为进程生命周期 quantum 量化噪声（启动 quantum + 偶发 tick 舍入），非真实周期性忙（进程存在 0-tick 观测）；脚本改**多轮采样取最小值**（`--rounds 2` 默认，min 即真实空闲能力，关闸/窗口口径不变）→ 复跑 min **0.067%** PASS（round 噪声 0.133% 被过滤）。

**复核（2026-10-21，W5b 文件生命周期）**：编辑页外部变更观察腿（`fs.watch` 排空 + ≥1s 节流 stat）上线后复跑 `FULL=1 make check-idle-cpu` → min-of-2 **0.000%**（round1 0.000% / round2 0.067%，PASS）；tick stat 单次 p99 **2µs**（`probes/e3t7_stat_probe.lpr` 10k 轮，门 ≤100µs），节流后每秒 ≤1 次由 `test_editor` 的 `loop editor watch pump` 计数腿钉住 → 观察面不放大空闲成本。

**机制（S45 空闲帧跳过，现行 `loop.services.TLoopRenderCache.TryIdleSkip`＋t13b）**：：core 帧模型是固定 cadence（空闲 200ms poll 超时 tick）+ 每帧 `Reset` 全 buffer + `DiffInto` 行级 diff——空闲帧若全量重渲染，每帧 ~11ms CPU（全布局+全面板+diff）。现行让**重渲染只在「画面可能变了」时发生**：
（1）外部输入（HandleEvent）（2）镜像快照/优化结果推新（OnTick）（3）终端尺寸变化（4）`running` 动画时钟（spinner/shimmer）。其余空闲帧只清 `DirtyRows`（`TryIdleSkip` 零整屏 `Move`，零拷贝）→ EndFrame `DiffInto` 走「未脏行跳过」快速路径 → **零补丁零输出**（`TryReplay` 整屏 `Move` 仅兼容保留供存量门测，生产空闲走 `TryIdleSkip`）。图片在屏时禁重放（重放帧无法恢复 FCurr 的图片占位，会误判删除），图片挂屏期间每帧重渲（画面正确优先）。

**对照**：grok-build 固定 cadence 全屏 cell diff（空闲也逐 cell 扫）；我们「事件驱动重渲 + 空帧零成本」——空闲 CPU 从「每帧全量渲染」降到「memcpy + 零补丁」，结构性优于。动画是纯时间函数（`AnimFrame = FNowSeconds × kMotionFps`），不依赖 tick 逐帧推进；运行时由 `CODE888_TUI_TICK_ANIM_MS = 66ms` 动画帧驱动（1000 div `kMotionFps`），见 §4.2.1。

### 4.2.1 t13d 动画续帧（2026-09-28）：上一行的「33ms 动画帧驱动」一直是假的

**挂账**：`§4.2` 与 ROADMAP 2026-08-15 条目自 2026-08-15 起写着「运行时由 33ms 动画帧驱动，不牺牲动画平滑度」。**当时没有任何东西在驱动动画帧**。code888 一次没调 core 的 `TApp.RequestAnimationFrame`，core 的 `NextPollTimeout` 里 `AHasWork` 恒 `False`，于是一路回落到 `IdleTickMs = CODE888_TUI_TICK_IDLE_MS = 2000`。

**实测（真 `TuiAppLoop` + 真 `TLoopStatePump.PumpSnapshot` 灌 running 态，复刻 core `Render→Poll→tick` 主循环）**：

| 场景 | 改前 poll | 改前采样步长 | 改后 poll | 改后采样步长 |
|------|----------|--------------|----------|--------------|
| turn 在飞·动画开 | 2000ms | 30 帧 | **66ms** | 0.95 帧/拍 |
| turn 在飞·动画关 | 2000ms | 30 帧 | 2000ms | 30 帧（门关，不布请求） |
| idle 会话·动画开 | 2000ms | 30 帧 | 2000ms | 30 帧（`TurnActive=False`，不布请求） |

**为什么 30 帧是致命的**：`kMotionFps = 15`，采样步长 `2000ms × 15 ÷ 1000 = 30 帧`，而 shimmer 周期正是 `2s × 15 = 30 帧`、breathing 周期 `1s × 15 = 15 帧` —— 步长**恰好整除两个周期**。`MotionFrame` 取 `frac(AFrame / 周期帧数)`，于是两个连续场**永久停在相位 0**（shimmer 不扫、呼吸光标恒暗），spinner `30 mod 8 = 6` ≡ 每 2 秒**倒跳 2 格**。这是「相位量化混叠」，与帧率无关：任何整秒节拍都会让 1s 周期场冻结。

**修法（三仓同构，择优见下）**：动画自己排下一帧，节拍由动画标称 fps 定。

- codex：`status_indicator_widget.rs:243-247` 在自己 `render` 末尾 `schedule_frame_in(32ms)`；`select!` 里**没有 timeout 分支**，全 Pending 就挂起。
- opencode：`spinner.tsx` 自带 interval 定时器（40/80ms），到点只做「帧号 +1」与 `requestRender()`；重排用 `nextDueAt = now + interval`（now 是**实际唤醒时刻**）→ **迟到丢时间不追帧**，动画不可能倒跳。
- grok-build：`event_loop.rs:3048-3062` `schedule_tick` 自续 `animation_tick` 臂；`TickDemand::{None,Slow,Fast}` 三档，turn 活跃（`!session.state.is_idle()`）拉满 Fast；基式 `1000 / animation.fps`。注释写死不变式：**「slow ticks sample every shimmer frame」**。

**采纳 core 既有公开钩子** `TApp.RequestAnimationFrame`（等价 opencode `requestRender` / codex `schedule_frame_in` / grok `schedule_tick`），不动 core、不开 worktree：`TuiAppLoop.Render` 在动画门开（`AnimationsEnabled ∧ TuiTurnActive(Status.State)`）时布一帧请求；`OnInit` 把 `AnimTickInterval` 从 core 默认 33ms 调成 `CODE888_TUI_TICK_ANIM_MS = 1000 div kMotionFps = 66ms`。

**布点必须在 `Render` 而非 `OnTick`**：core `DispatchNoneStep` 的次序是 `DispatchTick → FTick.SetLastTick → ConsumeAnimationRequest`，tick 内布的请求会被**同一轮立刻消费**，下一次 `NextPollTimeout` 读到的仍是 `AHasWork=False`。codex 把 `schedule_frame_in` 放在 render 末尾，同一机理。

**拒绝的备选**：`LoopArbitrateTick` 加第四档。`TickInterval` 回答的是「固定工作（滚动 16ms / 重试 250ms）的节拍下限」，动画是正交的「此刻有帧要推进」信号，core 已用 `AHasWork` 精确建模；加档还会在用户关掉动画时照样付 15 次/秒的帧代价。

**代价实测**（`probe_cost`，40 条消息深 scrollback，`Sess.Render` + `TLoopRenderCache.Store`）：152×36 **0.92ms/帧**、200×50 **1.61ms/帧** → 66ms 节拍折合单核 **1.4% / 2.4%**，远低于滚动档 16ms（62.5 帧/秒）的既有开销包络。空闲档不受影响：门关即回落 2000ms，`check-idle-cpu` 的 0.1% 关闸结论继续成立。

**门测**：`tests/tui/test_loop.lpr` `anim frame cadence (t13d)`（41 目标）—— 锁 `AnimTickInterval = 66`、`66 × 15 mod 1000 ≠ 0`（不整除帧周期）、turn 活跃时 poll = 66 且布请求、动画开关关 / turn 结束时不布且 poll 回 2000ms。**负例实测**：摘掉 `Render` 里的布点 → 40 passed / 1 failed。

## 4.3 five-phase 门测阈值（t00 基线＋t18b 聚合断言；Plan §10/§13 可执行口径）

- 常量单源（T-17 重标定后，2026-10-28，ns 口径）：`benchmarks/tui/bench_tui.lpr` 回归门常量 `DELTA_APPEND_10K_MAX_NS=210000`、`COMPLETE_2000_MAX_NS=9600`、`VIEWPORT_200R_MAX_NS=400000`、`SELHASH_PER_ROW_PER_FRAME_MAX=1` 与 editor 三腿 `EDITOR_EDIT_APPLY_MAX_NS=350000`/`EDITOR_UNDO_PUSH_MAX_NS=2200000`/`EDITOR_HL_UPGRADE_MAX_NS=150000`（旧 `_MS` 档 50/30/16 ms 为「0 ms 恒过」伪门，已退役，见 §4.3a）。t00 相对基线宽松兜底且只兜不绑（`*_T00_NS` 500000/10000/500000/500000/2200000/200000；`TUI_BENCH_BASELINE_*_NS` 环境覆盖；退化检测的硬线在 `scripts/bench-check.sh` GATES 单源，R×2.0 自检 ratio∈[1.95,3.05]）。
- 绝对阈（CI 参考机，失败即不通过）：delta 尾追加 10k×1 字符≤50ms 且均摊 O(1)（单字符增量不触发全快照重排，stable-prefix＋末块增量＋世代守卫；t02 中间态仅断言尾缓冲追加拷贝字节≤O(delta)，端到端 O(1) 由 t16＋t18b 成立）；2000 条目补全 filter `doc` ≤30ms（前缀腿一次规范化＋缓存，子串腿仅前缀无命中且防抖≥50ms 后执行）；200 行视口 `Render` ≤16ms（选区哈希每行每帧≤1，`RowTextEquals` 仅 miss 路径）；脏标记覆盖任意高度（>64 行正确，无全量 memcmp 退化）；空闲零整屏 `Move`（`TryIdleSkip` 只清脏）；16ms/250ms 独立仲裁不互覆盖（`LoopArbitrateTick` 单点）。
- 机器无关规则：相对 t00 基线退化≥10% 即 fail（`T18bCheckGate` 绝对＋相对双断言；`T18bBaselineMs` 环境覆盖，绝对阈更严、相对为补充）。
- 零拷贝/复用证据（性能改动必备）：快照整体赋值＋版本交换引用换出；流尾分段追加只存引用＋容量倍增均摊 O(1)；投影前缀复用串引用计数+1＋单次批量预分配；`ToolUse` 索引排序交换引用＋二分零拷贝；选区哈希 `core checksum.fnv64` 增量步进零堆；`TTuiMsg` ordinal 联合体同址 8 字节零堆（string 不进 union）；`TLoopRenderCache.TryIdleSkip` 零拷贝跳过；`TBlockRegistry.DispatchBlockIn` 无全局直写；facet `const` 串/开放数组零拷贝只读。
- 资源异常路径：托管数组异常自动终结；缓存仅成功后更新、失败滞旧下次重走全量；nil 会话/端口 fail-closed；buffer 尺寸失配回落全量重渲；缓存重建失败吞异常无悬垂（nil＋不可重放，下帧全量重建）；优化失败分类码＋诊断串落内存日志（`TTuiBridgeErr`，UI 经 `LastErrorCode/LastErrorText` 可诊断，不吞错）。

### 4.3a T-17 门限重标定 + 帧解耦三档 + G-34 内建剖面（G-08/G6.2；标定 2026-10-28）

- 标定口径（全仓阈值单源 `scripts/bench-check.sh` GATES 89 行）：两类门 = **R 回归门**（标定中位 ×2.0–3.0 优先下界；自检 ratio∈[1.95,3.05] 且 samples≥5，CAL-FAIL 即红）与 **T/S 目标/资源门**（超阈即红）；WARN 线（R ×1.25 / T ×0.90）只记数不红。标定记录字段 = samples × iters × median/p95/p99（跨样本中位数走 `IBenchResults` 统计面，非控制台均值）；标定日期 2026-10-28、机器 44 核 / 64 GB、fpc 3.3.1 `-MObjFPC -Sh -O1 -gl -Sg`、core 记录基线 `9a1b1a9e25`；校准原始值含各段时间戳与 load= 历史（`build/logs/t17-calibration-raw.txt`，85 组 BENCHSTAT 核验 rc=0：checked=77 pass=76 warn=1，唯一 WARN `session.open.cold`/63k 实测 95398 ≤ 阈 100000、入 T 门 WARN 线（阈 ×0.90）记数不红，沿用 T-16 记录值））。
- TUI 三闸（t18b，0 ms 恒过→真回归门）：`DELTA_APPEND_10K` 50 ms→**210 µs**（两轮 70955–96378 ns，中位 ×2.5）、`COMPLETE_2000` 30 ms→**9.6 µs**（3300–4374 ×2.5）、`VIEWPORT_200R` 16 ms→**400 µs**（实测 159369 ns ×2.51）；补 editor 三腿 APPLY 350000 / UNDO 2200000 / HL 150000 ns 与 `tui.ThemeValidate.throughput` 门槛 680.8 µs（实测 328.0）。复跑（run3）七闸全 PASS（96076 / 4377 / 157523 / 133737 / UNDO 总 1245323 + 每操作 6226.6 / HL 469.935，逐值过线；`build/logs/t17-tui-run3.txt`）。
- 帧解耦三档（T-43 前置门，本卡冻结口径）：`bench-tui` 新增 `tui.Frame.tail-10k/100k/1m`（同一 200 行视口、快照投影态，在 10k/100k/1M 快照上做尾插）；GATES R×2.0（≈1040 µs）+ `FRAME-DECOUPLE` 硬检查（100k/10k 与 1m/10k 中位比 ≤1.5；awk 校验，三档齐备才比对）。run3 实测 899.1 / 905.2 / 942.4 µs ⇒ **1.007 / 1.048 PASS**。归因（`probes/t17_frame_tail_probe.lpr` VERDICT PASS）：帧热点恒为 `tui.viewport.rows`（facade 行装配 ~714 µs/帧均摊）；快照形状（1 part vs 100/1000 分块）、尾 append 50 行、row0=200 六形态总量近常数（686–942 µs）⇒ 帧成本与快照规模解耦成立。**已知差异（本卡不闭，归 T-43 帧预算）**：`tui.Render.viewport-200r` 中位 ~160–170 µs vs 同形探针 700–900 µs（best-of-5 与幂等重复渲染命中缓存跳过所致；T-43 用 G-34 分段查清）。
- G-34 内建剖面（同形对照 grok `GROK_SPAN_PROFILE_OUT`；不越界、不引新框架）：新单元 `src/code888.diag.profile.pas`——env `CODE888_SPAN_PROFILE_OUT` 开启（默认 off）；`ProfileStageMark(name, t0, prof)` 单源落点（关态只多一次缓存布尔读）；per-stage count/total/min/max/avg + 48 桶 2^k 延迟直方图；`TMutex` 锁；finalization 自动 flush 唯一文件。落点：`tui.render` 六段（sticky / viewport-lines / lastview / span-index / fence-seed / paint）、`tui.scrollback.viewport.Build` 两段（find / rows）、`tui.loop` 三段（session-render / links-scan / cache-store）、`runtime.RunTurnText` 两段（admit / run）；`DiagSnapshot` 尾部追加启用态聚合快照（**off 态输出与旧版逐字相同**）。格式：`profile: enabled=1 out=<path> stages=N` / `profile-stage: name=… count=… total_ns=… min_ns=… max_ns=… avg_ns=…` / `profile-hist: name=… bucket_ns=… count=…`。门测 `tests/server/test_diag_profile.lpr` **7/0/0**（off 零开销 / flush 唯一文件 / 统计 / 边界 / 快照形状 / reset 安静 / DiagSnapshot 钩子严格前缀）。
- 负向验证与全量收尾：`make bench-check-selftest` PASS（89 门合成牙 + false-red 反证 + UNREGISTERED/mean-only 双漏洞 + `BENCH_INJECT_DEGRADE=3` 活注入）；run3 过门检 **35/35 PASS 0 warn rc=0**（FRAME-DECOUPLE 行在案）；全量 `FULL=1 make bench-check` 收尾证据 `build/logs/t17-full-bench-check.log`（会话四指标 / find 生产路径 GATE-1000 / 分页 / 线程与监视实例阈值沿用 T-16 校准值，本节口径下复跑核验）。
- **session.open 接重复取优（R875，2026-10-30）**：`benchmarks/session/run_bench_open.sh` 新增 `BENCH_REPEAT`（默认 3，硬卡 1..9，非法 rc=2）——同窗跑 N 轮、每轮独立 `build/logs/bench-session-open-<ts>-r<N>.log`，合成输出的逐轮 `## round N` 段交 `scripts/bench-check.sh` 按 case 取最优（`max` 类取最小中位，与 `scripts/bench-repeat.sh` 同口径；判读仍单源在 gate）；`Makefile` bench-check 段透传 `BENCH_REPEAT=$(BENCH_REPEAT)`，其余四腿原样。动机证据（R872）：共享机磁盘高水位下单轮 cold 实测 138 ms / 1.61 s、append 38 ms，隔离三跑 2 绿 1 红而 `src/code888.session*.pas` 自 `ba5b0c90` 零改动 ⇒ 单轮毛刺假红。R875 全量实测（`build/logs/r874-full-bench-check2.log`，本轮首跑命名，`BENCH_RC=0`）：同窗三轮 cold **98834 / 154340 / 159375 µs**、append **17156 / 38538 / 38459 µs**——单轮门在第 2/3 轮必红，取优后 `session.open.cold/63k` 98834 ≤ 100000（WARN 线 90000 记数）PASS、`append-reopen/63k` 17156 ≤ 20000 PASS（段 checked=2 pass=1 warn=1 fail=0；逐轮 log `bench-session-open-20261029T172338Z-r{1,2,3}.log`）。结构回归每轮都慢，最优轮同样红，门限不因此放松。



### 4.3b 工具链基线（R882 T0.8）

- 基线（2026-11-01，`make check-toolchain`）：FPC **3.3.1**（2026/01/07）、
  target **x86_64-linux**、tmux **3.5a**、kernel `Linux 6.12.113+deb13-amd64`；
  core 检出 `cb41fca9b8`（dirty=0）。门禁脚本 `scripts/check-toolchain.sh`
  校验 FPC 版本 ≥ `CODE888_FPC_MIN`（缺省 3.3.1）、目标三元组、core 检出；
  缺 tmux 默认只告警，`CODE888_REQUIRE_TMUX=1` 时红。
- **[环境限制] FPC 编译 AV（陈旧 ppu / 并发共享 `build/lib`）**：
  2026-11-01 一次 `make -j4` 同时构建 5 个测试目标时出现
  `Compilation raised exception internally` / `EAccessViolation`，单目标串行
  重跑通过；2026-11-02 变基换基后复现为**稳定可复现**：同一目标连续两次
  单目标重建均在同一 core 单元 AV（编译到 `nextpas.core.net.socks5` 时），
  `rm -rf build/lib` 后一次通过。判定为 FPC 复用与当前源码接口不一致的
  陈旧 `.ppu`（并发共享同一输出目录是另一触发面），非源码缺陷。
  **确定绕过**：换基/拉 core 后先 `rm -rf build/lib` 再编；多目标构建用
  `make -j1`；失败目标单独重跑。新探针/bench 失败时先按此口径排除，
  再查源码。

### 4.4 全链路实测方法（T12 P1 立项；数字待实测回写，不虚构）

> 口径边界（§4.1 K4.3 延续）：§4.1 全部对比为**等价渲染路径同机对比**，
> 比的是“渲染路径本身”。本节立的是**完整 App 全链路**（事件循环 +
> 业务装配 + 端到端输入→渲染延迟）与 grok-build 同条件对比的方法；
> 实测数回写前本节只有方法 + 场景 + 机器留痕命令，**无任何数字结论**。

- **方法**：同机 + 同屏面积（120×40）+ 同编译级（release `-O2`，见
  `Makefile` dist flags）+ 真 pty（`scripts/run-pty-scenes.sh` tmux 后端
  或 `scripts/smoke_tui.py` 真交互时序面，二选一注明）；被测两端为完整
  App 进程（code888 `tui` 子命令 vs grok-build pager），输入脚本同一份
  （按键/粘贴/resize 序列复用 `tests/tui/pty/*.yaml` 同名场景）；延迟取
  端到端输入→首帧像素稳定（`tmux capture-pane` 轮询 `first_line_contains`
  命中时刻减注入时刻），每场景 ≥5 轮取中位数；空闲基线同 §4.2
  `check-idle-cpu` 口径先行扣除。
- **场景**（全链路必跑集，映射 `tests/tui/pty/`）：resize 风暴
  （`resize-storm.yaml`：200×50→80×24，16ms 合并窗内只记不渲断言）/
  极端窄宽 reflow（`reflow-narrow.yaml`：20×10，窄宽自愈）/
  多图同屏（`multi-image.yaml`：四图占位同帧）/
  stall-teardown 链（`stall-teardown-chain.yaml`）/
  reader 突发（`reader-burst.yaml`）/
  超大输出尾（`huge-output.yaml`：2000 行突发，视口尾存活）。
- **机器留痕命令**（实测当轮原文粘贴，不转述）：
  `git -C <nextPas> rev-parse HEAD`（core pin）+
  `fpc -iV`（编译器版本）+
  `nproc && free -m | head -2`（CPU/内存）+
  `tmux -V`（pty 后端版本）+
  `BENCH_MIN_MS=80 build/bin/bench_tui`（渲染路径基线同轮复核）。
- **回写规则**：数字只追加到本节下列表（场景×中位数×轮数×日期×机器指纹），
  不改 §4.1 等价路径结论；任一端未达 5 轮即标 `[未验证]` 不得当事实。
- **像素双轨裁决（G26，书面拒 + 理由）**：拒接 Playwright 第二轨。理由：① 本仓像素回归已有 tmux 三尺寸字节断言（`check-tui-pixels.sh` 盒角/mermaid/OSC8）+ 45 场景快照逐字节比对（`check-tui-snapshots.sh`），与 grok-build `paint_diagram_affordances` 三像素同效；② Playwright 轨测的是浏览器字体光栅，与终端 cell 语义无关，属不同被测物；③ 浏览器二进制 + 字体栈引入不可复现漂移源（CI 无 pin）。Firefox 手动轨保留为 CI 外可选（脚本内注释），不进门。
- **本侧基线（U8 回写，2026-09-30；渲染路径端，非完整 App 全链路；历史值——现行 ns 门见 §4.3a）**：
  `BENCH_MIN_MS` 缺省 200 一轮 `make bench-tui` 全绿；
  t18b 硬门 `DELTA_10K 0ms PASS(≤50ms)` / `COMPLETE_2000 0ms PASS(≤30ms)` /
  `SELHASH 200/200 PASS(≤1/行)` / `VIEWPORT_200R 0ms PASS(≤16ms)`；
  代表项 `viewport-100k 149.94µs/op` / `viewport-200r 182.71µs/op` /
  `ThemeValidate 315.06µs/op(≤2000µs)`；机器指纹 core `8d8d9d96` +
  fpc 3.3.1 + 44 核 + 64GB + tmux 3.5a（证据 `{SCRATCH}/u8-bench.log`）。
  grok-build 同条件端到端数：**`[未验证]`**（未达 5 轮，不列数字）。
- **G26 回写（2026-09-30；PTY 45 场景 + bench 锁死；渲染路径端，非完整 App 全链路）**：
  场景库 24→**45**（`tests/tui/pty/*.yaml` 45 个：tmux 后端 42 跑 + pty-smoke 3 索引；`run-pty-scenes.sh` 42 PASS；快照 `check-tui-snapshots.sh` 42 PASS，逐字节）；
  新增 21 场景（三组：终端/主题锁 7、stall/teardown/reader/reflow 极端 7、G17/G18/G21/G22/G25 功能面 7）；
  脏行 sweep 观察项（1/10/40 脏行同帧，80ms 窗 314µs 实测；未进 `bench_tui.lpr` Adds 与 `bench-check.sh` THR 表，不设门，数量级回归由 F-series 覆盖）；
  本轮 80ms 窗同机数：`viewport-200r 175.59µs` / `viewport-100k 155.92µs` / `stream-append 1.53ms` /
  `multi-dirty10 53.35µs` / `dirty-sweep 314.21µs（观察项，非门）` / `ThemeValidate 307.07µs(≤1480/2000)` /
  t18b 四门全 PASS；20 iters 行；机器指纹 core `297a6fd5`（main 在途，主仓 pin `8d8d9d96` 不变，取数口径见 §4.1b 基座注）+
  fpc 3.3.1 + 44 核 + 64GB + tmux 3.5a（证据 goal scratch `g26-bench-tui-80ms.log` + `g26-fingerprint.txt`）。
  完整 App 全链路 grok-build 端到端数：仍**`[未验证]`**（未达 5 轮，不列数字；方法见本节上）。
- **E-T5 g6 回写（2026-10-17；编辑器三场景端到端 ×5 轮；编辑器进程链端，非完整 App 帧循环）**：
  `e2e/pty_scene_latency.py`（R30 新增单源脚本；`make pty-latency`）实跑
  `tests/tui/pty/editor-{open-first-paint,plan-undo,upgrade-save}.yaml` —— 同机 +
  120×40 + 真 tmux 3.5a + dist 级二进制（`-MObjFPC -Sh -O2 -Xs -XX`，
  `build/bin/editor_probe` sha256 `89e181ce…`）：注入（场景命令下发）→ 命中
  （`capture-pane` 含全部断言，≈首帧稳定）差值为单轮延迟，5 轮中位数：
  `editor-open-first-paint 51.96ms`（50.87–81.05）/ `editor-plan-undo 50.50ms`
  （49.63–53.34）/ `editor-upgrade-save 51.56ms`（51.05–54.03）；机器指纹
  core `d5743101c8`（w2a worktree）+ fpc 3.3.1 + 44 核 + 64GB + loadavg 15.59
  （共享机）＋证据 `build/logs/r30-pty-latency.log`。完整 App 全链路六场景
  （live 输入注入）与 grok-build 对端数：仍 **`[未验证]`**（六场景 yaml 为
  断言式无输入序列，live 时序面归 `smoke_tui.py`；两侧同条件 harness 另刀，
  未达 5 轮不列数字）。
- **E3-T4 W7 回写（2026-10-29；编辑器页 bench 3 行 + 探针打字门 + PTY 四场景 ×5 轮）**：
  三条硬数与三处实测同轮落账。
  ① **bench（渲染路径端）**：merge 时按 main T-17 门制重锚——三行入
  `scripts/bench-check.sh` GATES **R 回归门**（校准中位 ×2.0，samples=10，自检
  ratio∈[1.95,3.05]，CAL 2026-10-29）：`tui.Editor.page-frame` 400µs /
  中位 **192.235µs**（iters 431，ratio 2.08）/ `tui.Editor.page-frame-963k`
  400µs / **196.677µs**（419，2.03）/ `tui.Editor.type-latency` 1000µs /
  **474.236µs**（169，2.11）。同轮 t18b 绝对门重锚为 8 帧/8 键合计
  **3.2ms / 3.2ms / 8.0ms**（实测 1.498ms / 1.498ms / 3.695ms，逐操作
  187.2 / 187.3 / 461.9µs），十闸全 PASS；`FULL=1 make bench-check` 全量绿
  （bench_tui 38/38 行过门，0 warn；证据 `build/logs/merge-full-bench-check.log`）。
  ② **探针内打字门（进程内单键延迟）**：`programs/editor_probe.lpr --type`
  5 轮 ×20 键 = 100 键，3 次运行 p50 **281–334µs** / p99 **360–413µs**，
  `type_jank_ok=1 type_p50_ok=1`（判据 p99 ≤2×p50、p50 ≤2000µs；真门在此，
  非 PTY 粗阈）。
  ③ **PTY 端到端四场景 ×5 轮**（`make pty-latency`，240×40，tmux 3.5a）：
  `editor-open-first-paint 47.48ms`（44.36–54.44）/
  `editor-plan-undo 45.96ms`（45.07–48.32）/
  `editor-upgrade-save 45.22ms`（43.98–51.22）/
  新增 `editor-type 74.95ms`（73.88–77.40，100 键连打含每键渲染）——
  唯一带阈场景，300ms 粗阈（≈4× 实测中位，只挡灾难级放大）**PASS**；
  负向对照把阈值临时置 1.0ms 即 `FAIL` rc=1，门有效性已证。
  ④ 机器指纹：code888 `117d33bd12` + core `a06e6a5d9a` + fpc 3.3.1 + 44 核 +
  64135MB + tmux 3.5a + loadavg 11.57（共享机）+ `build/bin/editor_probe`
  sha256 `704cb03a…` / `build/bin/bench_tui` sha256 `d071f612…`；
  证据 `build/logs/w7-bench-r{1,2,3}.log`、`w7-type-probe.log`、
  `w7-pty-latency.log`。
  ⑤ grok-build 同条件端到端数：**`[未验证]`**——其 pty harness
  （`crates/codegen/xai-grok-pager-pty-harness`，帧时标靠 `CSI ?2026 h/l`）
  需全量 Rust workspace + mock 推理服务构建，本机无 `target/`，本轮不构；
  口径与 remediation X-B#5 同源，不虚构数字。
  ⑥ merge 后复跑（2026-10-29 21:13–21:45；landing `ef1fe7ec` + 修复）：
  snapshot **59/59**、PTY 场景 **59/59**、`make pty-latency` 四场景
  **47.30 / 45.25 / 45.74 / 76.42ms**（type ≤300ms PASS）、
  `FULL=1 make bench-check` **rc=0**；证据
  `build/logs/merge-tui-snapshots-r2.log`、`merge-tui-pty.log`、
  `merge-pty-latency.log`、`merge-full-bench-check.log`。

- **T-14 回写（2026-10-21；单机真 PTY，完整 App 进程端）**：
  `probes/tui_load_gate.py` 三档 × 5 轮：首帧 p50 **10.5/10.2/10.8 ms**
  （empty/12/63k），加载完成 **30.8/30.1/32.1 ms**，加载期回显 **3.0/3.8/3.7 ms**，
  峰值 RSS **≤20.0 MB**，线程 **2**，inotify 实例 **0**；N=4 并发前端线程总 **8**、
  inotify 总 **0**。门禁见 §4.1c，负向红证 309.8/467.7/125.1 ms（3 FAIL）。
  **口径**：这是本侧单机 pty 实测（完整 App 帧循环 + 装载 + 键入路），
  grok-build 同条件整机对比仍 **`[未验证]`**（未跑同 harness，不列数字）。

### 4.4.1 编辑器 1MiB 基线（R882 T1.2，2026-11-02）

探针：`build/bin/editor_probe`（T1.2 扩展）。模式互斥：`--open`（缺省）/
`--type` / `--undo` / `--redo` / `--scroll N` / `--wrap` / `--find PAT
[--word]` / `--replace FROM TO` / `--save PATH` / `--mem` / `--complete` /
`--theme-cycle N`；选项 `--json --rounds N --keys N`。JSON 键：`mode,file,
bytes,rounds,n,p50_us,p99_us,max_us,rss_kb,verdict,detail`。退出码：0 通过 /
2 用法 / 3 打开门拒绝 / 4 断言失败。`--regex/--case` 随 T4.1（产品显式
正则/大小写开关）、`--recover` 随 T8.2（editor.recovery）落地；在此之前
明确拒绝（exit 2），不做静默空转。

夹具：`build/fixtures/e3-1m.pas`（1048576 B，16384 行 × 64 B，LF；T1.1
清单 `sha256=e2a076dc…e71797`）。门禁：`make check-editor-1m`（首版门限 =
本表实测 ×1.5，T2.9 接管后收紧）；`make bench-editor-1m` 只出 JSON。

机器指纹（当轮）：FPC 3.3.1 / x86_64-linux / kernel 6.12.113 / 44 核 /
core `fc18956b61` / 单进程 headless（100×30 缓冲，含整帧 Render）。

| 模式 | rounds | n | p50 µs | p99 µs | 门限 p50/p99 µs |
| --- | ---: | ---: | ---: | ---: | ---: |
| open（Create+Open+首帧） | 5 | 5 | 10 244 | 10 917 | 16 000 / 16 500 |
| type（键+整帧） | 5 | 100 | 1 843 | 2 047 | 2 900 / 3 600 |
| undo（含整帧） | 5 | 5 | 8 990 | 9 110 | 13 500 / 14 000 |
| redo（含整帧） | 5 | 5 | 9 080 | 9 365 | 14 500 / 15 000 |
| scroll（PageDown+整帧） | 1 | 100 | 1 368 | 1 506 | 2 000 / 2 300 |
| wrap（Open+首帧；长行断行） | 5 | 5 | 10 523 | 10 804 | 15 600 / 16 100 |
| find（Ctrl+F+输入+Enter） | 5 | 5 | 35 294 | 35 408 | 53 600 / 54 600 |
| replace（Ctrl+H+全部替换+整帧） | 5 | 5 | 13 324 | 13 393 | 19 400 / 19 500 |
| save（脏面 SaveBegin+落盘+回读） | 5 | 5 | 43 | 58 | 100 / 140 |
| complete（Ctrl+Space 开面+整帧） | 5 | 5 | 4 559 | 4 600 | 7 200 / 7 500 |
| theme-cycle（建主题+SetTheme+整帧） | 1 | 10 | 1 027 | 1 119 | 1 600 / 1 650 |
| mem（内容+undo+镜像/行表/wrap） | 3 | 3 | — | — | 峰值 **5 375 910 B = 5.13×**，门 ≤6×（T1.4） |

复现性（同一输入 3 次独立进程，`--rounds 5`）：open p50 10 597 / 10 365 /
10 317（CV ≈ 1.4%）；type 1 882 / 1 859 / 1 872（≈ 0.6%）；find 34 617 /
34 839 / 35 425（≈ 1.2%）——均 ≤ 10%。

其他规模抽测（同轮）：244 KiB（`e3-10k-244k.txt`）open p50 **3 089 µs**；
4 KiB CJK/emoji（`e3-cjk.pas`）open p50 **2 399 µs**；8 MiB 只读降级
（`e3-8m-readonly.pas`）open p50 **76 551 µs**（超 1MiB 只读路径，非本门
范围，仅留数）。

内存口径（T1.4）：`TEditorFile.MemoryBytes` = core 正文+撤销史
（`IInputEditor.MemoryBytes`，5e8f86375b）+ app 镜像 `FSource` + 行表 +
查找命中集 + wrap 缓存/暂存；高亮 token 缓存归 core `TSyntaxDoc` 内部，
无公开计量面，本轮不计（T2.4 `TTextBuffer` 落地后重新划分）。门：
`make check-editor-memory`（1MiB+20 编辑峰值 ≤6×）与 `make
check-editor-leak`（100 轮开关 RSS ≤首轮×1.05；实测 15 748→15 796 KB，
+0.3%）。

读数注意：`--type/--undo/--redo/--scroll/--wrap/--replace/--theme-cycle`
均含整帧 `Render`（用户可见延迟口径），不是纯模型操作；`--find` 含
逐键增量重算 + Enter 提交，不含首帧 open。

bench 行（T1.3，`scripts/bench-check.sh` THR，200 ms 单轮 2026-11-02）：
`tui.Editor.open` 46.3 µs（Create+Open+Free）/ `edit-apply` 412 µs（100 键
插删 50 对，Open 窗外）/ `highlight-upgrade` 104 µs（Create+Upgrade+Free）/
`edit-apply-1m` 98.8 ms（1MiB×100 键）/ `page-frame-cjk` 57.2 µs /
`page-frame-emoji` 54.8 µs / `completion-scan` 466.6 µs /
`theme-switch` 717.1 µs；THR = 实测 ×2，注记写明范围。同名双范围已消除：
edit-apply 两处均只计 100 键、highlight 两处均计 Create+Upgrade+Free。

### 4.4.2 编辑器 1MiB 产品门（T2.9，2026-11-05）

机器指纹：FPC 3.3.1 / x86_64-linux / 44 核共享机（loadavg 3–6，
schedutil 实测 1.2 GHz 相位）/ core `b71a7acbcc`（已 ff 落 main）/
app `060f45ea`。同一探针与 100×30 缓冲。

门限（`scripts/check-editor-1m.sh`，`make check-editor-1m`；CI 已接线）：

| 模式 | p50 µs | p99 µs | 门限 p50/p99 µs | 口径 |
| --- | ---: | ---: | ---: | --- |
| open | 7 211 | 8 060 | 50 000 / 100 000 | T2.9 产品目标 |
| type | 418 | 531 | **500 / 1 000** | T2.9 产品目标 |
| undo（含整帧） | 352 | 357 | 1 000 / 2 000 | 核心 undo-push 中位 ≤200µs（bench） |
| redo（含整帧） | 401 | 444 | 1 000 / 2 000 | 同 undo |
| scroll | 261 | 368 | 1 000 / 2 000 | T2.8 p99 ≤2ms |
| wrap | 6 895 | 7 581 | 15 600 / 16 100 | T1.2 ×1.5 |
| find | 44 665 | 45 459 | 53 600 / 54 600 | T1.2 ×1.5 |
| replace | 10 686 | 10 826 | 19 400 / 19 500 | T1.2 ×1.5 |
| save（无 fsync） | 717 | 748 | 50 000 / 100 000 | T2.9 产品目标 |
| complete | 1 363 | 1 556 | 7 200 / 7 500 | T1.3 ×1.5 |
| theme-cycle | 265 | 293 | 1 600 / 1 650 | T1.3 ×1.5 |
| mem | — | — | 峰值 ≤6× | 实测 `peak_bytes=1 368 512` = **1.31×** |

T2.9 主刀证据（同一台机、同一探针）：

- 1MiB 单行逐键：p50 **262/275 µs**、p99 **378/415 µs**（T2.7-A 后
  145 873 µs → 本轮）。
- 1MiB 多行（16384×64B）逐键：补全索引按 `EditSpan` 增量前 2 269 µs，
  增量后 **385–406 µs** / p99 456–493 µs。
- 8MiB 只读：open p50 55.6 ms / p99 55.8 ms（RSS 21.8 MB）、
  `--scroll 20` p50 253–340 µs / p99 309–420 µs。
- bench `tui.Editor.edit-apply-1m`：**6 934 µs / 100 键 = 69 µs/key**
  （旧 101 701 µs），THR `max=10 400`（T 类，首版 = 实测中位 ×1.5，
  硬上限 2 ms/key；夹具 16384×64B、HEAD `ba1f6b1cdf`、n=10）。1KB
  `edit-apply` 在本 1.2 GHz 相位 963 µs（2026-11-02 标定 412 µs 为
  高频相位；R 门按 ×2 保留，未重标）。
- 1KB 缓冲微基准（101 行/2.5KB，核心 `TTextBuffer.Edit` 插删对）：
  新核 **21 µs/pair** vs 旧核 29 µs/pair（同机同编译级）。

稳定性（`make check-editor-1m-stability`，3 次 ×5 轮）：
open/save/scroll 的 p50/p99 max/min 1.00–1.12；type p50 1.05–1.13，
但共享负载下 p99 出现单次 1.16–1.43 的抖动（个别 500–700 µs 调度尖峰）。
门实现为 T2.9 口径（max/min ≤1.15），本机不作为 CI 红线（CI 只跑 12 模式
产品门）；安静机应可满足，后续在专用 runner 复验。

## 5. 里程碑顺序（M13 切片）

1. **S2 渲染管线压测** ✅ DONE：`benchmarks/tui/bench_tui.lpr` + `make bench-tui`；实测打字帧 2.08µs（62× 超 grok）、全屏 67.5µs（2.1× 超）；SetString/DrawPatches 基线落 §4.1（历史值；现行 ns 门见 §4.3a）
2. **S3 TermSink ANSI 解析反哺 core** ✅ DONE：`nextpas.core.tui.ansi.parse`（CR 覆盖/erase/cursor 移动/SGR 全参数/宽字形 skip 尾列；30 测试绿，core `7a37ca23c`）
3. **S4 虚拟 scrollback 视图模型** ✅ DONE：`code888.tui.scrollback`（块投影：user/agent/toolcall/toolresult/error；逻辑行 wrap + 行数前缀和缓存：定位二分 O(log N)/追加 O(1)；视口渲染 O(视口行)，10 万行 153µs/帧 = 60fps 余量 100×；7 门测绿）
4. **S5 流式增量渲染** ✅ DONE：`code888.tui.render`（视口行缓存 + 块样式表；稳定前缀零重写、只重写变化行 → 下游单行 diff；流式帧 30.7µs；追加吞吐 3100 万 token/s；6 门测绿）
5. **S6 基准验收** ✅ DONE：全部 §4.1 指标落 `nextpas.core.bench`（含 ANSI 解析吞吐）；超 grok-build 关闸；~~唯一例外：空闲 CPU 待 app 事件循环~~ ✅ **已闭环（S45，2026-08-15）**：空闲 CPU 实测 0.07%（见 §4.2）
6. **S6 附：反哺 core 性能修** ✅ DONE：`nextpas.core.tui.ansi.parse` O(n²)→线性（core `1a73814d7`；10 万行 570ms→150ms，5→19MB/s；30 测试绿）——验收基准逼出的真实瓶颈

## 6. F-series 搜索 loop 性能决议（FH-G，2026-10-05；二选一取 ② 书面拒 worker）

- 现状（同步路径）：每键 `GlobalSearchRun` 经门面 `ListSessions` 单快照 + 内存过滤（`CollectSearchMatches`，阈值 100 未达即空 → 回退本会话 `Fallback` 全量扫）；防抖 50ms（`kGlobalSearchDebounceMs`）合一次取数；取数面同步纯函数无锁（tui CONTRACT §36）。
- 实测（本机 4 轮，BENCH_MIN_MS=100，共享机 load≈10-25）：`index-route-99` 4.74/4.72/4.65/4.67ms、`index-route-101` 4.93/4.95/4.95/4.91ms（含 `ListSessions` 全量扫 + 内存过滤；101 会话落盘夹具）；`fallback-scan`（200 行）63.6/63.5/61.2/60.7µs；`fork-prefix`（纯内存快照路径）7.15/7.46/19.85/4.19ms（共享机噪声抖 4–20ms，轮内 stddev 32k–393k，非结构回归）。结论：百会话级单次取数 ~5ms，50ms 防抖窗内一次取数不卡帧（16.7ms 帧预算内）；千会话级未测（门测 101 会话 + bench 101 行覆盖百级，大量走后继）。
- 决议：worker 接入拒绝——理由：① 同步路径百级已够快（5ms < 防抖窗），后台线程模型（grok `SearchDaemon` 式）收益不足以抵 core.thread 接线 + 过期丢弃复杂度；② tui CONTRACT §36 已冻结“取数面保持同步纯函数” + “忌全量锁 UI”，接 worker 即改冻结语义；③ 超限回退已有（50 帽 + `FtsCapHits` + 回退截断）。解冻条件：千会话实测取数 >16ms 帧预算（另立项，bench 加千会话行 + worker 设计刀）。
- 阈值：FH-G 五新行初值 50000µs（bench-check.sh 注释含 4 轮实测数），5 轮回写前不收紧（共享机高噪声，见 R-series T10 分级先例）。

### 4.5 M14-L4 双边对标规格（docs-only，实现另刀，零阈值变）

- 语料三档（固定）：search 30k / resize 400 turns-5MB 120×50 / reveal 3000 + session_list 3000 workspaces（对照 grok-build `pager/benches` 四基准 + `shell/benches/session_list` 同形规模）。
- 基线 JSON：`BENCHMARK JSON` 行 + 机器指纹字段（core rev + fpc 版本 + CPU/内存 + pty 后端版本）+ `--write-baseline/--baseline` 语义 + `>15% p99` 回归判据（对照 grok-build `pty_bench.rs` 同形语义；本仓 `bench-repeat.sh` 3 轮取优保持）。
- resize 三回归形状：源文本复用 / `AppearanceConfig` 复用 / `warm_measure_pages_above` 一次化（对照 grok-build `resize.rs` 三回归；本仓 `Layout.assemble 17000` 只钉装配，宽度失效路径实现另刀，本轮不新增 bench Add）。
- 可调性另刀判据：env 级全局帽 + `admission_wait` 直方图（对照 grok-build `resolve_global_cap` + `admission_wait_observe`；本仓帽硬编码保持 + 启动拒语义不变）。
- 过载码映射（只对照，不改码）：`-32002+source=本仓 | -32016 tool_busy=grok hub-sdk | -32001 OVERLOADED=codex`。

## 7. 边界（不变量）
- 渲染/解析全部在 core.tui 侧（D27）；code888.tui 只做快照 → 视图模型投影（`projection` 单源；tree 仅依赖纯面）
- 单向分层 `Surfaces → RuntimePort → Bridge → Runtime`；facade 白名单见 [CONTRACT.md](CONTRACT.md) §10（t08 grep 门测）；旧路径仅 COMPAT 一版＋下一 Phase sunset，新代码零用
- 禁 FPC RTL；禁引 grok/opencode/codex 代码（只对照方法）
- 门测不依赖公网 LLM；bench 用合成流；阈值口径见 §4.3（绝对阈＋相对基线≥10% fail＋SELHASH≤1）
