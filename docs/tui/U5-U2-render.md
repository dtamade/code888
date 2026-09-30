# U5 渲染抽象收敛 + U2 后台 worker 决策纯面（Wave 9 本刀）

> 范围：U5 契约先行（本刀）→ U2 消费契约（本刀只落地决策纯面与回退语义）。
> 改动域 exclusive：`src/code888.tui.scrollback.layout.pas`、`src/code888.tui.mermaid.pas`（门面）、
> `tests/tui/test_layout.lpr`、`tests/tui/test_mermaid.lpr`。未动 CONTRACT、render.pas、projection.pas。

## 1. 对照短表（借鉴/拒绝/理由；实现不 uses 对照仓）

| # | 对照项 | 借鉴 | 拒绝/理由 |
|---|--------|------|-----------|
| G1 | grok `renderable.rs` 契约：`trait Renderable { fn render; fn desired_height(width)->u16 }` + 注释“should be efficient (ideally O(1)) as it may be called frequently during scroll position calculations” + 对象安全（异构集合） | 本刀 U5 取契约形：`ScrollbackDesiredHeight` 为 O(1) 常数求和（内容缓存行 + 装饰行），宽仅契约对齐；注释写明不扫行 | 拒照搬 trait 对象装箱：Pascal 侧用记录既有 `RowCount/RowOffsets` 代际缓存之和挂入契约，不新增接口层；`Paragraph::line_count` 不稳定故不直实现一节同样不搬（本仓 wrap 语义另有门测锁定） |
| C1 | codex `HistoryCell` 在途合并：`StreamingAgentTailCell`（未落盘表尾暂存 active_cell 槽，定稿转 committed）+ 转录覆盖层缓存位移动画 tick | 本刀 U5 取思想：流式尾部走“在途位 + 落盘转正”两态，高度期望只对已提交行负责；在途位不计入 `ScrollbackDesiredHeight` 输入 | 拒照搬超链接行/段落重排实现（HyperlinkParagraph/scroll 语义）：本仓块行已是 `TAnsiLine` + wrap 缓存，重排路径不动 |
| G2 | grok `xai-grok-mermaid/engine.rs`：`RenderLimits { max_source_bytes: 64*1024 }` + `render_checked`（超限不进引擎 + `catch_unwind` 转 `MermaidError::Panic`） | 本刀 U2 取两则：64KiB 输入上限单源（`kMermaidWorkerMaxSrcBytes = 64*1024`）+ 先限后渲（`MermaidInputRefused` 与 `TuiMermaidLimitsOk` 同源复用，不复制阈值） | 拒照搬 `catch_unwind` 裸吞错：Pascal 侧为异常隔离 + 超时杀，禁裸 catch 吞错（上报走既有 diag 通道，后刀） |
| G3 | grok `mermaid_worker.rs`：`RENDER_TIMEOUT 3s / OPEN_RENDER_TIMEOUT 20s` + `timeout_for(quality)` 分档 + `run_with_timeout` 真进程 kill + 失败回退代码块 | 本刀 U2 取三则：超时按像素档单源常量（小档 3s 锚终端档，大档 20s 锚 open 档，中档 10s 本仓插值）+ `MermaidWorkerTimeoutMs` 单调档 + 失败回退同步落源语义保持 | 拒照搬 mmdc/Chromium 光栅管线与 `MAX_OUTPUT_MEGAPIXELS 32` 数值：本仓为 Unicode 盒绘图，三重封顶沿既有 `MAX_COLS/ROWS/PIXELS=200/60/48000` 单源不变 |
| G4 | grok `edit_highlight_worker.rs`：首漆 hunk-only（UI 线程）+ 全文件升级 off-thread + 超帽留旧 | 本刀 U2 取升级路径语义：同步路径保留为回退，重活 offload 判据先行，真 worker 排后刀 | 拒照搬 syntect 全文遍与 caps 数值：edit-highlight 真 worker 与上限数进后刀，不在本刀编造数值 |
| G5 | grok `scrollbar.rs`：ratatui-core scratch buffer 局部渲染后取 cell | 本刀 U5 取对等语义：`ScrollbackClipRange` 为视口区间与 `[0,ATotal)` 求交（部分可见裁剪书面化），调用方只画交集 | 拒照搬整屏虚拟滚动实现：现有 wrap 代际缓存与脏 diff 语义零变，只新增纯面 |

对照仓版本锚点沿 `docs/remediation.md §0`（pager + render + pty-harness + shell 实测基线）。

## 2. worker 二选一裁决书（线程 vs 子进程）

- 裁决：缺省子进程隔离。
- 理由一（沿 grok 思想）：`panic = "abort"` profile 下 `catch_unwind` 为 no-op，引擎 panic 会带走整 pager；
  同步渲染无法自我超时，只有外部主体能执行 wall-clock kill。grok 因此把渲染放进短命子进程
  （pager 重 exec 自身 `__mermaid-render`，父进程 `run_with_timeout` 杀死并回收整个进程组）。
- 理由二（Pascal 成本）：短命子进程在 Pascal 侧同样低成本，且天然复用既有“失败回退代码块/旧高亮”
  语义；线程 worker 在 abort 下同样会被带走，且超时杀不掉失控渲染。
- 备选（线程）去向：`edit_highlight_worker` 式单线程 + mpsc + tick 轮询仍可作为轻量升级通道的备选实现，
  但不做缺省——缺省必须是隔离性最强的子进程。
- 本刀边界（诚实声明，不算 defer 逃避）：只落地决策纯面与回退语义——
  `MermaidWorkerShouldOffload`（超封顶或源码超 64KiB 即 offload）、
  `MermaidWorkerTimeoutMs`（像素档超时毫秒单源）、
  `MermaidInputRefused`（调 `TuiMermaidLimitsOk` 同一单源）；渲染入口只加一行决策调用注释装配，
  同步渲染保持，offload=true 时走同一同步回退并记因（记因后刀沿既有 diag 通道）。
  真 worker（子进程 spawn/超时 kill/失败回退端到端）+ edit-highlight 后台升级排后刀。
  本刀真交付：决策 + 超时 + 回退门测（见 §4），非书面逃避。

## 3. U5 契约（本刀新增纯面，零行为变更）

- `ScrollbackDesiredHeight(AContentRows, AChromeRows, AWidth)`：O(1) 常数求和，不扫行。
  内容行 = wrap 代际缓存已算好的行数（`RowCount/RowOffsets`），装饰行覆盖条目渲染器组装
  （accent 列 + padding + 内容 + vpad）；宽非法 `<=0` 回退 `kDefaultWrapWidth` 约定值且不影响高度；
  负数输入钳 0。旧函数零改。
- `ScrollbackClipRange(ATotal, AViewH, AFirst, out VFirst, VCount)`：部分可见裁剪，
  视口区间与 `[0,ATotal)` 求交；零/负视口、零总数、完全越界回空（`VFirst=0,VCount=0`）。
- 常数时间不断言 wall-clock（防 flaky）：门测以纯算术等价式证明无逐行扫描
 （10 行与 100000 行的高度差恒等于行数差），见 §4 与门测注释。

## 4. 验收证据

- 编译：`make dirs check-core` 后按任务 flags 分别编译 `build/bin/test_layout` 与 `build/bin/test_mermaid`。
- 运行：两门测全绿；`make check-modules` 绿。
- 日志：`/tmp/grok-goal-65aff363b286/implementer/u5u2-compile.log`、同目录 `u5u2-test.log`。
- 门测名单：
  - test_layout 新增 2 项：`scrollback desired height O(1) (U5)`（8 断言：算术等价 + 大 entry + 非法宽回退 + 负钳制）、
    `scrollback clip range (U5)`（11 断言：正常/尾钳/越界空/负首部/全上越空/零负视口空/零总数空）。
  - test_mermaid 新增 2 项：`worker offload/refuse (U2)`（10 断言：超列/超行 offload、小图同步、源码超 64KiB offload、
    64KiB 整同步、拒绝三判据与 LimitsOk 一致）、`worker timeout tiers (U2)`（5 断言：两级单调 + 正数 + 非法回小档 + 确定性）。
- 结果（2026-09-30 实测）：`test_layout` 11 通过 / 0 失败 / 0 跳过；
  `test_mermaid` 35 通过 / 0 失败 / 0 跳过；`fpc` 两次编译 exit 0；
  `make check-modules` exit 0（219 单元依赖朝内 + RTL 干净 + T2/T4 单源守卫全过）。
  常数时间证明方式：纯算术等价式（10 行与 100000 行高度差恒等于行数差），未做 wall-clock 断言（防 flaky，诚实记录）。

## 5. 偏离

- 无：未动 CONTRACT.md、render.pas、projection.pas；未加新 `.lpr`；src 内无 `Classes/SysUtils`；
  新函数 `Scrollback*` / `MermaidWorker*` 前缀；超时中档 10s 为本仓插值已在 §2 与代码注释诚实声明。

## 6. B-wire 生产接线（本刀；§3 纯面全部接入真实路径）

| # | 接线点 | 结论 |
|---|--------|------|
| B1 | 门面 `TuiMermaidRender`（`src/code888.tui.mermaid.pas:182`）早期分支：有效行数（跳注释/空行）+ 单行显示列（`kMermaidMaxWidth` 封顶）+ 源字节 → `MermaidWorkerShouldOffload` → 真则直回 `FallbackArt(ASrc, True)`，跳过 parse/layout | 真接入。列估计不用源行字节 `Length`：render 把标签截断至 `kMermaidLabelWidth`，源行长无法预测列数（既有 `oversize` 长标签/CJK 用例会误伤），改显示列封顶估计，见偏离 |
| B2 | `RenderToolBlock`（`src/code888.tui.blockrender.pas:298`）：`ToolName<>''` 且空行 → 单行 `BlockFallbackText`；否则逐行 `BlockVteVisible` 后流转，Hint 律不变 | 真接入。`test_blockrender` 既有 SGR 期望均为 `BlockVteVisible` 直调，与行流转无冲突，旧断言零改 |
| B3 | `ViewportFacade.Build`（`src/code888.tui.scrollback.viewport.pas:299`）：入口 `ScrollbackClipRange(TotalRows→Int 封顶, AHeight, AViewRow0)` 求交，`VCount=0` 直回 0；span 顶边框 `+2` 改经 `ScrollbackDesiredHeight(内容行, 2, 宽)` 单源求和 | 真接入。裁剪与既有 `AHeight<=0` 早退/`FindBlockForRow` 越界行为一致（越界本就回 0）；`DesiredHeight` 此处为唯一自然高度求和点（内容行 + 顶/底两边框行），无第二调用点 |
| B4 | `ScrollbackBuildSnapshot` 增量前缀路径：稳定边界/尾段经 `ScrollbackCheckpointTail` 单源钳制（`LTailFirst/LTailCount` 替代手写 `LKeep`/`K`） | 真接入。`CheckpointTail` 即稳定前缀语义的函数化，替换后分支条件逐分支一致 |
| B5 | `ScrollbackCheckpointIsFrozen` 接入 `TScrollbackRenderer.MapViewRow` 滞留帧守卫（`src/code888.tui.render.pas`）：`(AGen<>FLastGen)` 改经 `IsFrozen(FLastCount, FLastCount, FLastGen, AGen)` 单源 + 首行比对保留 | 真接入。滞留帧整体即稳定前缀（stable=total=末帧行数，计数恒非负），世代一致即判据全部 live 部分；与旧条件逐值一致，零行为变化。`MapViewRow` 生产调用方：`session.view.coord` + `session.pointerctl`×2（鼠标命中真实路径），既有 `TestChromeMapViewRow`（含世代失配/首行失配分支）即集成覆盖 |

行为变化声明：仅“超限大图不再烧 CPU，直接 TooWide 落源”（B1；与三重封顶语义同形，
`FallbackArt(ASrc, True)` 与 render 超限路径逐字节一致）。B2 空行坏元数据旧路径产空行流，
现产单行 fallback 占位（坏元数据不炸，行数 0→1）；B3/B4 零行为变化（同值替换）。

门测（append，旧测试零改）：`test_mermaid` +1（`facade offload fallback`，4 断言）、
`test_blockrender` +1（`toolblock fallback+vte wiring`，4 断言）、`test_scrollback` +2
（`viewport clip out-of-range` 1 断言 + `checkpoint incremental tail` 3 断言）、
`test_render` +1（`tool vte wired render`，1 断言）。
结果（2026-09-30 实测）：`test_tui_mermaid` 36 / `test_tui_blockrender` 13 /
`test_scrollback` 38 / `test_render` 25 通过，0 失败；`check-modules` exit 0；
日志 `/tmp/grok-goal-65aff363b286/implementer/b-render-compile.log`、`b-render-test.log`。

偏离：B1 列估计未按任务书字面取“行最大 Length”（字节长误伤既有长标签/CJK 用例，
`oversize` 实测变红后修正）；B5 初稿未接（后补：`MapViewRow` 滞留守卫单源化，见上表）。
未动 CONTRACT/remediation/plan；src 无 `Classes/SysUtils`。
