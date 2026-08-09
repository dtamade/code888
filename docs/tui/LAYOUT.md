# TUI 响应式布局与交互设计（M13 · LAYOUT）

> 状态：设计 v2（2026-08-09，一审修订）· 实现切片见 §10 · 变更走 git + 本文件先行
> 权威实现落点：`code888.tui.layout`（断点/面板/选区纯函数）+ core.tui 渲染管线（S2–S5）
> 关联：CONTRACT §4（契约同步见 §9）· docs/nextpas-core-bridge.md · docs/tui/PERFORMANCE.md
> 审查记录：`LAYOUT-REVIEW.md`（P0×5 / P1×7 / P2×6，v1→v2 修订对照）

## 0. 设计目标（验收标准）

1. **任意终端尺寸可读**：80×24 经典尺寸、≥200 列宽屏、≤40 行竖屏都完整可用，
   信息不溢出、不错位。
2. **宽屏收益明确**：宽屏多出的列用于「上下文面板」，不是拉伸消息行宽。
3. **小屏不丢信息**：折叠的是装饰（提示行/面板/边距），不折叠语义载荷。
4. **鼠标可选中/复制**：拖选/双击/三击选文本，释放即复制（终端原生习惯），
   `Ctrl+Shift+C` 手动复制兜底。
5. **一切布局是纯函数**：`F(宽, 高, 选项) → rect 集合`，可单测、可重入、无隐藏状态。

## 1. 布局哲学

- **单列流式优先**：消息列表永远是单列（对话可读性 > 分栏）。
- **面板是可选项**：任何面板在宽/高不足时整体隐藏，绝不让内容被挤坏。
- **断点驱动**：布局由 `(W, H)` 分类函数推出区间，一次算完整屏 rect 集，
  渲染层只消费 rect——**没有散落的 if**。
- **常量表化**：所有间距/断点/宽度上限集中在布局单元顶部 const 段
  （对应 grok `LayoutConfig` / codex gap 常量），改一处全局生效。

## 2. 断点系统

宽度三档 × 高度三档，正交组合（收敛为 6 种实际布局）。

### 2.1 宽度档

| 档位 | 条件 | 行为 |
|------|------|------|
| `narrow` | `W < 80` | 单列、无左右边距、无面板、无 composer 提示行；slash 菜单走弹出层（§5.2） |
| `normal` | `80 ≤ W` | 单列 + 左右 2 列边距 + composer 提示行 |
| `wide` | `W ≥ 80 且可容纳侧栏` | **尝试**启用右栏；实际启用由 `TuiTrySide` 判定（§3 要点），`bpWide` 只是尝试标志 |

说明（P2-1）：不设硬编码 160 断点——「宽屏」由容纳判定 `sideW = min(W div 3, 44)`、
`sideW ≥ 24`、`主列 = W − 1 − sideW ≥ 80` 唯一决定（W ≥ 105 起可用）。语义单一，无双重标准。

### 2.2 高度档

| 档位 | 条件 | 行为 |
|------|------|------|
| `short` | `H < 16` | 状态条并入 composer 行（底部一行两用，§2.4）；composer 单行；提示行折叠 |
| `normal` | `16 ≤ H < 48` | 标准：状态条 1 行 + composer 2 行 |
| `tall` | `H ≥ 48` | 顶部留白 1 行（呼吸感；阈值 ≥48 保证留白成本 < 2%） |

### 2.3 组合示例

```
W=70  H=20  → narrow+normal   窄但常规高度：满宽单列
W=50  H=10  → narrow+short    极小屏：只保留消息 + 单行底部栏
W=120 H=24  → normal+normal   经典
W=200 H=40  → wide+tall       宽屏：主列 + 右栏
W=90  H=10  → normal+short    宽不足 + 矮：无面板、底部单行
```

### 2.4 short 底部合并行（P2-4）

一行两用，从左到右：`❯ prompt + 输入文本` 优先，右侧 `state 缩略`；
总宽不足 40 列时只保留 `❯ prompt`（截断输入）；中间用空白分隔，不叠加。

## 3. 布局结构（TTuiLayout 记录）

```pascal
TTuiLayout = record
  Scrollback: TRect;   { 消息列表区 }
  Side: TRect;         { 右栏面板；不可用为空矩形（W=0） }
  Status: TRect;       { 状态条；short 为空（并入 composer） }
  Composer: TRect;     { 输入行 }
  Hint: TRect;         { composer 提示行；narrow/short 为空 }
  Breakpoint: TTuiBreakpoint;   { bpNarrow/bpNormal/bpWide }
  HeightClass: TTuiHeightClass; { hcShort/hcNormal/hcTall }
  TopPad: Integer;     { tall：1 }
end;
```

生成函数：`TuiLayout(W, H, Options) → TTuiLayout`（纯函数，无 IO、无状态）。

- 要点：
- `Side` 只在 `可容纳（TuiTrySide 判定）且 SideWanted` 时非空。
- `Status`/`Composer`/`Hint` 永远不重叠、Sum(高) + TopPad = H（可断言）。
- `Breakpoint` 字段仅供诊断/测试（布局渲染只消费 rect；bpWide = 容纳判定成功，
  与 §2.1 语义一致）。
- 不变量可全尺寸扫描断言（门测，§10 S9）。

## 4. 右栏面板（wide 专属）

### 4.1 布局

```
┌──────────────────────────────┬─────────────┐
│  Scrollback（消息列表）        │  ┌─ Budget ─┐│
│                              │  │ ▓▓░░ 62% ││
│                              │  └──────────┘│
│                              │  ┌─ Context ┐│
│                              │  │ model    ││
│                              │  │ session  ││
│                              │  └──────────┘│
│                              │  ┌─ Tools ──┐│
│                              │  │ ▸ bash   ││
│                              │  │ ▸ read   ││
│                              │  └──────────┘│
├──────────────────────────────┴─────────────┤
│ Status │ Composer                           │
└─────────────────────────────────────────────┘
```

### 4.2 面板栈规则

- 右栏 = 垂直栈；从上到下：Budget → Context → Tools。
- 每面板有最小宽 24 与最小高（标题 + 1 行内容）；**放不下则整块隐藏**。
- 面板之间 1 空行分隔；标题行用 Dim 样式 + `┌─ Title ─┐` 形式（弱装饰，不抢消息区焦点）。
- 空数据面板不显示（Budget 在 tokens=0 时隐藏；Tools 在无调用时隐藏）。

### 4.3 数据源（P1-4）

- **复用 `TTuiStatusInfo`**（已有 State/SessionId/Root/TokensUsed/TokensLimit/BudgetPct，
  app.pas）：Budget 面板 = BudgetPct/TokensUsed/Limit；Context = SessionId/Root。
- 扩展记录 `TTuiSideExt` 只含缺口字段：`Model: string`、`RecentTools: 环形缓冲 3 项`。
  RecentTools 是运行中工具事件流（需 T1 真终端集成后由 runtime 快照填充；此前为空态）。
- 新面板 = 记录加字段 + 栈表加一项 + 渲染器加一个 if（每面板自包含绘制函数）。

### 4.4 开关交互（P1-2）

- `/panels` 命令（slash 表新增 `tcPanels`）+ `taTogglePanels` action +
  `TTuiState.PanelsVisible: Boolean`（默认 true）。
- 折叠后回到无右栏渲染（normal 语义），状态持久（resize 不丢）。
- 面板**只读**：无焦点、无 Tab 循环（见 §6 焦点模型——最小化交互面）。

### 4.5 与三仓对照

- **codex**：`side_by_side_layout_widths(content_w, min_w, gap)` → `Option<(list, side)>`——
  采纳其「min 门槛 + 不足则整体不并排」的启发式（我们放行更多：任何时刻都可开关）。
- **opencode**：右侧插件侧栏（files/lsp/context 抽屉）——采纳其「元信息放右侧、可开关」，
  拒绝其插件动态注册（我们固定 3 面板，产品面稳定）。
- **grok**：无侧栏、单列 + padding——采纳其「内容不拉伸」哲学；
  拒绝其「宽屏完全不利用」的浪费。

## 5. 消息列表安排（scrollback 视觉规范）

基于 S4 块投影（sbUser/sbAgent/sbToolCall/sbToolResult/sbError/sbSystem）：

| 块 | 前缀 | 样式 | 说明 |
|----|------|------|------|
| User | `❯ ` | User 前景 | 用户消息，块头左侧竖线强调 |
| Agent | 无 | Text | 助手正文，块间空 1 行 |
| Agent-思考 | `···` 首行 | Dim | 思考内容归入 Agent 块（**模型无 sbThinking**，P0-1），首行弱化；>2 行折叠（§5.1） |
| ToolCall | `▶ name` | Dim | 工具名一行 |
| ToolResult | 无 | Soft | 输出文本；>8 行折叠为 8 行 + `… N more` |
| Error | `✗ ` | Err | 工具失败 |
| System | `· ` | Info | 系统提示 |

### 5.1 折叠规则

- **块边界 = `TScrollbackViewLine.Kind` 变化处**（wrap 多行同 Kind 算一块，P2-5）。
- Agent-思考 > 2 行：折叠为 2 行 + `··· 展开`（思考内容归 Agent 块，§5 表格）。
- ToolResult > 8 行：折叠为 8 行 + 尾行 `… N more（Enter 展开）`。
- 连续同 kind 的 ToolResult 块 ≥ 4 个折叠为一个 `▸ N more` 头（展开 = 逐块展开）。
- 折叠只影响**渲染层视口映射**，不改变模型 TotalRows（虚拟滚动定位不受折叠影响）。
- 折叠状态属于 `TTuiState`（`FoldSet`），与消息模型解耦——模型保持纯内容。
- 展开交互：scrollback 焦点下 `Enter`（焦点模型 §6）。

### 5.2 slash 菜单（P0-4 修复）

- slash 菜单**不再是 composer 第二行**——改为覆盖 scrollback 底部的弹出层
  （1-2 行，渲染时覆盖，不占布局 rect）。
- 弹出层位置 = `scrollback 底部 2 行`（若 scrollback 高度 < 3 则占满其下沿）。
- 菜单内容 = 过滤输入 + 匹配命令列表；列表超出行数可翻页（PageUp/Down）。
- 独立于 Hint 行 → narrow/short 档均可用（Hint 折叠不再影响 slash 菜单）。
- S7 现状迁移：`RenderComposer` 的 slash 分支移到独立 `RenderSlashMenu`。

## 6. 焦点模型（P1-3）

tmNormal 下焦点 ∈ {composer, scrollback}：

| 焦点 | 进入 | 退出 | 专属键 |
|------|------|------|--------|
| composer（默认） | 启动/Esc/点击 composer 区 | Tab → scrollback | 全部输入键；Enter 发送 |
| scrollback | Tab / 点击消息区 | Tab / Esc → composer | PageUp/Home 滚动；Enter 展开折叠行 |

- **鼠标点击即切焦点**（与拖选一致）：点击消息区 → 焦点切 scrollback 并开始选区；
  点击 composer 区 → 焦点回 composer。
- **Ctrl+C 语义不随焦点变化**：始终 = 中断当前运行（S7 不变）。复制统一
  `Ctrl+Shift+C`（§7.4），焦点无关，消除冲突（P0-5）。
- slash 菜单打开时独占输入（与 tmSlashMenu 并存规则不变）。
- 面板无焦点（只读），不做 Tab 循环——最小交互面。

## 7. 文本选择与复制（鼠标 + 键盘）

### 7.1 目标与边界

- 目标：拖选/双击/三击选中，**释放即复制**（xterm/tmux 原生习惯）；`Ctrl+Shift+C` 兜底。
- 边界：不抢滚动（滚轮/Shift+滚轮转给 scrollback 滚动）；选区只存在于 scrollback 区。

### 7.2 选区状态机（坐标部分纯函数）

```pascal
TTextSelection = record
  Active: Boolean;
  Anchor: TPosition;   { 按下起点（逻辑行, 列） }
  Head:   TPosition;   { 当前终点 }
  // 逻辑行 = 模型行（非 wrap 行）；列 = 该行列号
end;
```

操作：
- `SelBegin(pos)` / `SelExtend(pos)` / `SelClear`：坐标纯函数，可单测。
- `SelText(model, sel) → string`：跨行拼文本（逻辑行间换行、wrap 续行不换行）。
- `SelWord(pos)` / `SelLine(pos)`：双击/三击（词边界 = ASCII 词 + CJK 逐字符，P2-6）。

时间依赖声明（P1-6）：双击判定（两次 mkDown 间隔 < 500ms）与拖拽到边缘自动滚屏
需要时钟——**由 AppLoop OnTick 注入**（AppLoop 记录上次 mkDown 时刻并驱动边缘滚动）；
状态机本身不持时钟。自动滚屏为可选特性（T1 后可裁剪）。

### 7.3 鼠标行为表（事件路由在 TuiSession/AppLoop）

| 输入 | 行为 |
|------|------|
| 左键按下（scrollback 区） | 开始选区；已有选区 → 重选 |
| 左键拖拽 | 选区随光标扩展（行尾自动滚屏可选） |
| 左键释放 | **复制入剪贴板**（P1-7）；Shift+拖选 抑制自动复制 |
| 双击 | 选中当前单词 |
| 三击 | 选中整行 |
| 左键按下（composer 区） | 移动输入光标（见下） |
| 滚轮 | scrollback 滚动 3 行；Shift+滚轮横向 |
| Shift+拖选 | 扩选（键盘锚定，不触发释放复制） |

composer 点击定位（P0-3）：core `TInputState` 只有字符→列（`CursorCol`），
**无列→光标逆映射**。S13 需实现全角感知的列→字符索引映射
（可用二分 + core `ColWidthUpTo`；列为 core 反哺候选）。

性能（P2-2 补充）：选区高亮 = 渲染层「反色覆盖」后处理，走 S5 增量行框架——
拖拽中只重写选区涉及的行，不做全屏重绘；bench 加选择场景（S13 后跑）。

### 7.4 复制协议（P0-2 修订）

- `Ctrl+Shift+C`（或选区释放）：触发复制。
- core **已实现** `TClipboard`（cmOSC52/cmExternal/cmNone + `Detect` + `GetOSC52Copy`，
  nextpas.core.tui.clipboard）——code888 只做「选区 → 调用 core 复制」粘合，
  **无需反哺剪贴板**。
- 选区为空 → 状态行提示 `nothing to copy`。

### 7.5 与三仓对照

- **grok**：自有 selection（块级选择、边框式高亮）——采纳其「选择是块级概念」，
  拒绝其独占宽度的高亮（我们用反色，不额外占列）。
- **codex**：`clipboard_copy.rs` / `mouse.rs`（OS 剪贴板回调）——采纳「OSC 优先 +
  OS 剪贴板回退」；拒绝其把剪贴板耦合进渲染器。
- **opencode**：浏览器剪贴板 API——不适用，不采纳。
- **core 反哺（保留项）**：core 缺「选区模型 + 渲染高亮 + 双击/三击语义」——
  `nextpas.core.tui.selection` 仍是反哺候选；剪贴板部分已存在，不重复。

## 8. 可重构性与扩展点

- 断点常量表（§2）是唯一布局开关；改断点 = 改常量，不动渲染代码。
- 新增面板 = 记录加字段 + 栈表加一项（§4.3），不动布局引擎。
- 新增消息块类型 = S4 模型加 kind + §5 表加一行，不动渲染管线。
- 选区坐标语义与时间判定解耦（§7.2），渲染高亮 = 「反色覆盖」后处理。
- 所有 rect 计算可断言（不重叠、Sum = 全屏），门测覆盖。

## 9. 契约同步（P1-1）

- CONTRACT §4 三区骨架**语义不变**；右栏 = Scrollback 的**装饰扩展**
  （元信息展示，不承载对话语义、不改变消息流）。
- 修订动作（**随本文档同一提交落地**）：
  - CONTRACT §4 补「Scrollback 区允许右侧装饰扩展（面板），仅宽屏启用、可开关、
    不可承载对话语义」；
  - CONTRACT §4.1 slash 命令表新增 `tcPanels`（§4.4）。

## 10. 实现切片（代码库现状 → 目标）

| 切片 | 内容 | 落点 | 门测 |
|------|------|------|------|
| S9 布局引擎 | 断点 + TTuiLayout + `TuiTrySide` 容纳判定；**迁移 app/session/test_app 旧 TuiLayout 调用**（P1-5） | `code888.tui.layout`（新建）| test_layout：档位矩阵 + 容纳判定 + **全尺寸扫描属性测试**（W∈[20,300]×H∈[5,60] 不重叠/Sum=全屏）（P2-2） |
| S10 会话接入 | TuiSession 消费 TTuiLayout（Side/Hint/Status 各轨渲染）+ slash 菜单迁移到弹出层（§5.2） | session + render | test_session 扩展：wide/narrow/short 各渲染断言 |
| S11 右栏面板 | 数据源 = TTuiStatusInfo + TTuiSideExt（仅 Model/RecentTools）；`/panels` + `taTogglePanels` + PanelsVisible | session（面板函数独立）+ app | 面板数据/隐藏规则/开关断言 |
| S12 消息折叠 | FoldSet + Kind 边界视口映射截断 + scrollback 焦点 Enter 展开 | session + scrollback（只读映射） | 折叠行数/展开断言 |
| S13 文本选择 | 选区状态机 + 鼠标路由 + 释放即复制 + 列→光标逆映射 + AppLoop 时钟注入 | selection 单元（code888）+ core 反哺候选 | 选区跨行/双击/复制协议断言 |

每切片独立绿门；不阻塞；顺序执行（S9 是唯一前置）。

## 11. 未决问题（实现时定，不阻塞设计）

1. 拖拽边缘自动滚屏：做（T1 后）还是裁剪——实现时按成本定。
2. 四击选块是否值得做（成本/收益）。
3. 释放即复制的防误触：是否需要「复制后状态行反馈」（建议要，1 行提示）。
