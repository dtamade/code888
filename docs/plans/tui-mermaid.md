# 消息流 mermaid 渲染面（刀 24）— 设计定案

> **档案。执行入口只剩 docs/remediation.md + docs/plans/ROADMAP.md，本档不指导开工。**


> 状态：**已实现（2026-08-18）**。登记：next-plans 刀 5（✅DONE）。
> 背景：差距面「mermaid 渲染·大」（刀 23 收口登记）。消息流中 LLM 输出的 ` ```mermaid ` 围栏目前以源码文本呈现，不可读。

## 1. 需求

- agent 消息流中的 ` ```mermaid ` 围栏块渲染为 **Unicode 盒绘图 art**（内联可见，无需外部工具）
- 三类高频图型：`flowchart/graph`、`sequenceDiagram`、`stateDiagram`（锚 grok 首版范围）
- 不支持的图型 / 解析失败 / 超限 → **源码落框 fallback**（锚 grok fallback）
- 盒绘图行**不参与列宽 wrap**（宁截断不碎裂）

## 2. 三家对照（关键设计 · 强制）

| 仓 | 实现 | 借鉴 / 拒绝 |
|----|------|-------------|
| `~/projects/grok-build`（锚） | `xai-grok-markdown/src/mermaid.rs`（**5237 行**自包含渲染器：parse graph/state/class/er/sequence + dagre 式分层布局（rank/barycenter/交叉计数/松弛）+ TD/LR 双流向 + 总线布线 + 掩码盒绘；超限 `Oversize{Width,Cells}` → fallback 源码落框）+ `mermaid_content.rs`（affordance 行 `◇ mermaid [Open Image] [Copy Image Path] [Copy Source]`，点击才懒渲染 PNG，子进程隔离 + 磁盘缓存 + `xai-grok-mermaid` 引擎） | **借鉴**：三图型范围 + 盒绘 art + 布局骨架 + 超限 fallback 语义；盒绘 canvas 掩码字型表 |
| `~/projects/codex` | 无 mermaid 渲染 | 拒绝 |
| `~/projects/opencode` | 仅文件类型图标 `mermaid.svg`（非渲染） | 拒绝 |

**关键决策**：

- **D1 图型范围**：`graph/flowchart` + `sequenceDiagram` + `stateDiagram`（grok 首版即此三型，class/er 为后扩）。`classDiagram`/`erDiagram`/含 `subgraph` 分组 → **fallback 源码框**（首刀不做，挂账）。
- **D2 渲染位置**：**消息投影层**（`scrollback.ProjectMessage`/`AppendLines` → `ApplyMermaidFences`：扫描块内 ` ```mermaid ` 围栏区间，闭合区间行替换为 art 行（含 fence 行；art 行标 `blhNoWrap`），区间外行原文；无闭合围栏 → 整块原文；失败/超限 → `TuiMermaidRender` 内 fallback 源码框）。**实现修正（vs 初稿）“blockrender 渲染器层”**：`ViewportLinesFold` 的 wrap/RowOffsets 以**模型行**为源，且渲染器行流行数必须与模型行恒等（视口行 `LogicalLine` 索引行流）；art 行数与源码行数不同，故渲染点提前到投影——与 grok 的 markdown 渲染层（进 scrollback 之前）同位置。blockrender 职责收敛为透传（`RenderMermaidBlock` 保留模型 `LineHints` 到行流）。
- **D3 宽度模型**：渲染器签名不带宽度上下文（不破坏 8 个现有渲染器/注册表），art 按内部 `kMermaidMaxWidth = 100` 列渲染，标签按 `kMermaidLabelWidth = 24` 显示列截断（锚 grok fit_label；截断保图），**整图超 100 列 → fallback 源码**（锚 grok `max_width → Oversize::Width → fallback`）；art 行标新 Hint `blhNoWrap`——wrap 层对 no-wrap 行不切分（整行一段，超出视口列由终端截断；宁截断不碎裂，scrollback `WrappedRowCount`/`ViewportLinesFold` 同步认 hint（模型行级 `LineHints` 平行数组；TAnsiLine 属 core 不可扩）。
- **D4 layout**：flowchart = rank（BFS 最长路径分层）+ barycenter 排序 + 交叉计数 + 松弛定位 + 垂直总线布线（TD；LR 首刀不做，挂账）——裁剪自 grok dagre 式，画质「可读优先」；sequence = 参与者列 + 消息箭头 + note（over/left/right of）—（**activate/deactivate 激活条未做**，关键字整行跳过，挂账）；state = 复用 flowchart layout（`[*] --> A` 迁移 + 边标签）。
- **D5 盒绘**：Canvas 掩码（每 cell 位掩码 → 盒绘字型表，含粗/点线变体与翻转字型）、节点盒（方/圆角/菱形/状如 grok Shape 子集）。
- **D6 不做的（挂账）**：PNG/SVG 渲染（无解码器/编码器——刀 23 裁定）；affordance 行 Open/Copy（无 OS 打开机制，link_opener 挂账）；懒渲染子进程/磁盘缓存（需外部 mermaid 引擎）；class/er/subgraph/LR 布局；交互（图上 hover/点击）。

## 3. 模块改动

- `code888.tui.mermaid`（新，纯函数，禁 RTL）：源 → `TMermaidArt`（行数组 + OK/TooWide/Fallback 状态）。内部：三型解析器 + layout（flowchart/sequence/state）+ canvas 盒绘 + fallback 框。canvas 为「cell = 位置锚 + 文本串 + 线掩码」双层模型：文本按显示宽占多 cell（`CvSet` 边界裁剪）、`CvToLines` 输出文本后按显示宽跳过后续 cell（中文双宽对齐）。
- `code888.tui.scrollback`：`TBlockLineHint` 加 `blhNoWrap`；`TScrollbackBlock` 加 `LineHints` 平行数组；`ApplyMermaidFences`（投影渲染，见 D2）；`WrappedRowCount`/`ViewportLinesFold` wrap 分支认 hint（no-wrap 行恒 1 段）；`AppendLines` 同步 hint + 围栏重扫。
- `code888.tui.blockrender`：`SubKindOf(sbAgent)` 探测（扫描 Lines 任一 ` ```mermaid ` 起始行）+ 新内置渲染器 `RenderMermaidBlock`（透传模型行 + 保留 `LineHints` 到行流 hint）。
- 渲染层/选择层对 blhNoWrap 行行为保持（透明；超宽行 buffer 截断不折行）。

## 4. 测试

- `tests/tui/test_mermaid`（新）：图型判定 / 三型盒绘断言（框角/菱形/箭头/边标签/参与者/note）/ fallback（不支持图型/超限/空源）/ 中文显示宽对齐。
- `test_scrollback`：mermaid 围栏投影（闭合→art 替换 + hint + 窄宽不折；未闭合→原文）。
- `test_blockrender`：mermaid subkind 探测 + 渲染器行流透传。
- `test_render`：集成一处——art 行渲染不碎裂、盒角/箭头入 buffer。

## 5. 挂账（后续候选）

1. classDiagram / erDiagram / subgraph 分组 / LR 布局
2. ~~PNG 渲染~~（❌ B72 NO-GO 归档，见 tui-mermaid-ext.md §8.1）
3. affordance 行（Open/Copy——link_opener 机制落地后）
4. 图上 hover/点击交互
