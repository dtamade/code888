# TUI 性能设计（PERFORMANCE.md）

> **硬目标（产品）：TUI 渲染性能必须超过 grok-build。**
> 本文件是性能维度的三仓对照 + 架构机制 + 验收基准。契约权威：[CONTRACT.md](./CONTRACT.md) §5。

## 1. 对照：三家渲染架构（性能维度，2026-08 实测源码）

| 维度 | grok-build（ratatui 0.29） | opencode（OpenTUI：Solid + Zig FFI） | codex（ratatui 0.30 fork） | code888 + nextpas.core.tui |
|------|---------------------------|--------------------------------------|----------------------------|----------------------------|
| 帧模型 | 事件驱动；TickDemand 分级 None/12fps/30fps | Solid 响应式 → draw → 60fps cap | 120fps 合并调度 actor | 事件驱动 + 帧预算降级（`TFrameBudget`） |
| diff 策略 | ratatui 全 buffer 逐 cell diff | Zig cell diff + RLE ANSI | `diff_buffers`：行右扫 ClearToEnd + cell diff | **DirtyRows 行位图跳过（前 64 行）+ 行 memcmp 快速路径 + cell diff** |
| 大输出 | block 模型 + wrap cache + off-screen eviction（不虚拟化） | scrollbox 全树存活（无自有虚拟化） | 历史交还真实终端 scrollback（inline 模式），只重画底部视口 | **虚拟化 scrollback（`IVirtualList` 按需取行）** |
| 流式渲染 | 整块重渲染 + wrap cache；16ms/80ms stream-gap 收尾 | `markdown streaming`（opentui core） | **stable prefix + 末块增量重排**；新行才提交；table holdback | 需反哺：同 codex 增量模型（见 §3） |
| 语法高亮 | syntect | opentui core | markdown render cache | core.tui `widget.syntax`（待反哺强化） |
| 硬件适配 | **显示器刷新率探测** → cadence | targetFps 配置 | — | 软件自适应帧预算（超预算自动降级） |
| 输出写屏 | ratatui Buffer diff → 最小 SGR | RLE ANSI → 2MB 预分配缓冲 | synchronized update + 光标最小化 | `DrawPatches` 缓冲 + Flush + synchronized update |

**结论**：grok-build 是「全屏 cell diff + 缓存淘汰」——在**中等会话规模内**做得很顺，但全 buffer diff 成本随屏面积线性（每帧逐 cell），大 scrollback 靠 off-screen 淘汰兜底而非结构上避免。我们的差异化不是同款缓存优化，而是**结构上让帧成本 ∝ 脏行数**（行级 diff 入口）与**视口化 scrollback**（滚动不扫全文）。

## 2. 我们要超出的四个关键机制

1. **行级脏标记 diff（已有：`TBuffer.DirtyRows` + `DiffInto`）**
   - widget 渲染只标脏行；`DiffInto` 未脏行整行跳过（位图 + `CompareByte` memcmp 快速路径）
   - 流式打字只脏末几行 → 每帧 diff 成本 O(脏行×宽)，grok-build 是 O(全屏)
2. **虚拟化 scrollback（`IVirtualList` + block 投影）**
   - 会话渲染只实例化**视口内块**；滚动/翻页 O(视口高度)，与历史总量无关
   - grok-build 全 block 存活（靠缓存淘汰），codex 交还终端（牺牲程序内控制）
3. **流式增量渲染（stable prefix + 末块增量）**
   - LLM/tool 流只重排**最后一个未完成块**；已提交块零重排
   - 对齐 codex `StreamingRender`（stable_source_len / stable_rendered_len），grok-build 无
4. **帧预算自适应降级（已有：`TFrameBudget.ShouldDegrade`）**
   - 超预算 → 降低动画帧率/跳过非关键重绘；空闲零 tick（事件驱动）
   - grok-build 固定 cadence（探测显示器），我们动态按实测预算，两条路都优于它

## 3. 需反哺 core.tui 的缺口（D27 强制路径）

| 缺口 | 说明 | 优先级 |
|------|------|--------|
| ANSI 终端语义解析（TermSink） | tool 输出含 CR/erase/cursor up → 行模型；对照 grok `render_terminal_lines` | 高 |
| 增量 markdown 渲染 | 流式 stable prefix + 末块重排（对照 codex `streaming/render.rs`） | 高 |
| 虚拟 scrollback 视图模型 | block 投影 + 视口化 + wrap 缓存（借鉴 grok 缓存思路，结构不同） | 高 |
| 滚动动画 | 16ms 滚动时钟 + 80ms stream-gap 收尾（对照 grok event_loop） | 中 |

## 4. 验收基准（`nextpas.core.bench`，可复现、无公网）

| 指标 | 验收（必须超过 grok-build） | 方法 |
|------|------------------------------|------|
| 流式渲染吞吐 | 10 万 token/s 进 scrollback（≥grok 实测 1.5×） | 合成 stream 压测 `RenderSnapshot` |
| 大 scrollback 滚动帧率 | 10 万行历史滚动 ≥ 60fps（grok 同规模 <30fps 退化） | bench 滚动视口帧耗时 |
| 打字帧成本 | 单行增量帧 < 0.5ms（grok 全屏 diff 同场景 ≥ 2ms） | bench `DiffInto` 脏行 vs 全屏 |
| 空闲 CPU | 事件驱动零 tick；无输入时 <0.1% | `top`/bench 空闲循环 |
| 帧预算 | 平均帧 < 8ms（120fps 级）；超预算自动降级 | `TFrameBudget` 统计 |
| ANSI 解析吞吐 | 100 MB/s（grok `render_terminal_lines` 对标） | bench 解析管线 |

> 基准硬件基线：本机（`~/projects/nextpas/core` bench 同基线）。对比数值以同一仓库源码实测为准，落 `docs/plans/core-tui-gap.md` 或本文件附录。

## 5. 里程碑顺序（M13 切片）

1. **S2 渲染管线压测**：`DiffInto`/`DrawPatches` 基准 → 摸清底座上限（现有）
2. **S3 TermSink ANSI 解析反哺 core**（对照 grok `render_terminal_lines`）
3. **S4 虚拟 scrollback 视图模型**（block 投影 + `IVirtualList`）
4. **S5 流式增量渲染**（stable prefix + 末块；对齐 codex）
5. **S6 基准验收**：§4 六项指标落 `nextpas.core.bench`，超 grok-build 后关闸

## 6. 边界（不变量）

- 渲染/解析全部在 core.tui 侧（D27）；code888.tui 只做快照 → 视图模型投影
- 禁 FPC RTL；禁引 grok/opencode/codex 代码（只对照方法）
- 门测不依赖公网 LLM；bench 用合成流
