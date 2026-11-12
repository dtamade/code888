# TUI 响应式布局与交互设计（M13 · LAYOUT）

> 状态：活跃（设计 v2 基线 + S19/S20/三列/左树增量已合入实现，2026-10-01 回写）· 实现切片见 §10 · 变更走 git + 本文件先行
> 权威实现落点：`code888.tui.layout`（断点/面板/选区纯函数）+ core.tui 渲染管线（S2–S5）
> 关联：CONTRACT §4（契约同步见 §9）· docs/nextpas-core-bridge.md · docs/tui/PERFORMANCE.md
> 视图系统（面板/块渲染器/子代理）：`VIEWS.md`（本文件是布局层，VIEWS 是内容层）
> 审查记录：[`../archive/tui/LAYOUT-REVIEW.md`](../archive/tui/LAYOUT-REVIEW.md)（P0×5 / P1×7 / P2×6，v1→v2 修订对照）

## 0. 设计目标（验收标准）

1. **任意终端尺寸可读**：80×24 经典尺寸、≥200 列宽屏、≤40 行竖屏都完整可用，
   信息不溢出、不错位。
2. **宽屏收益明确**：宽屏多出的列用于「上下文面板」，不是拉伸消息行宽。
3. **小屏不丢信息**：折叠的是装饰（提示行/面板/边距），不折叠语义载荷。
4. **鼠标可选中/复制**：拖选/双击/三击选文本，释放即复制（终端原生习惯）。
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
`sideW ≥ 24`、`主列净宽 = W − 1 − sideW − 2×2 ≥ 80` 唯一决定（W ≥ 127 起可用；
`W=121 → sideW=40/主列净宽=76<80`、`W=126 → 79<80` 为反例，`W=127 → 42/80` 恰好放下，
见门测 `test_layout` 容纳边界）。净宽口径与 `TuiColumnBudget` 同式单源，语义单一，无双重标准。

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
W=200 H=60  → wide+tall       宽屏：主列 + 右栏（tall 需 H≥48，§2.2）
W=90  H=10  → normal+short    宽不足 + 矮：无面板、底部单行
```

### 2.4 short 底部合并行（P2-4 + t13x 合并行真相）

一行两用，从左到右：`❯` + 输入文本优先，右侧留 arm/召回后缀（与 Hint 分支同判据顺序：
arm 确认优先，其次空文有槽召回；实现 `session.frame.pas:286-310 TFrameCtl.Composer` 合并行分支，
串单源在 escarm，`ClipToWidth` 显示列收敛）；编辑器区保底 `kMergedMinEdit=8` 列，
行过窄时无提示、只剩 `❯` + 输入（t13x 门测 `70` 列窄/短两例锁定，`test_session`）。
布局只保底行（`Composer.Height=1` 贴底），行内拼装归帧实现，门测见 `test_session` 双向引用。

## 3. 布局结构（TTuiLayout 记录）

```pascal
TTuiLayout = record
  Scrollback: TRect;   { 消息列表区 }
  Side: TRect;         { 右栏面板；不可用为空矩形（W=0） }
  Tree: TRect;         { 左会话树；仅 wide 且 TreeWanted，不可用为空矩形（W=0） }
  Status: TRect;       { 状态条（容器内状态行）；short 为空（并入 composer） }
  Composer: TRect;     { 输入区（容器内）；short/narrow = 单行无边框 }
  Workbench: TRect;    { 工作台容器外框（含边框）；narrow/short 为空 }
  Subview: TRect;      { 子视图内容区（切换条下方）；narrow/short 为空 }
  Confirm: TRect;      { R-B33 权限操作台：docked 在 workbench 上方，
                         无确认时为空矩形；narrow/short 贴 composer 上方 }
  Hint: TRect;         { workbench 提示行；narrow/short 为空 }
  PadL, PadR: Integer; { 留白诊断字段（narrow=0，其余=2）；换行宽度以 Scrollback.Width 为准 }
  Breakpoint: TTuiBreakpoint;   { bpNarrow/bpNormal/bpWide }
  HeightClass: TTuiHeightClass; { hcShort/hcNormal/hcTall }
  TopPad: Integer;     { tall：1 }
end;
```

> `PadL/PadR` 去向（L6 书面保留）：诊断只写字段，渲染与换行不读（换行走 `Scrollback.Width`，净宽口径已在列预算内扣掉）；
> 保留理由是门测点断 + 诊断可读，删除会丢 `narrow=0/余=2` 的可观测性。`MainX/SideX` 同理为诊断保留恒值/装配中间值。

生成函数：`TuiLayout(W, H, SideWanted, InputLines=1, SubviewActive=True,
ConfirmLines=0) → TTuiLayout` / `TuiLayoutTree(W, H, SideWanted, TreeWanted,
InputLines=1, SubviewActive=True, ConfirmLines=0) → TTuiLayout`（纯函数，
无 IO、无状态）。`SubviewActive` 为 False（composer 态）时子视图区 0 行，
容器收成 5 行（R-B28）；`ConfirmLines` > 0 时权限操作台先占高（按屏幕钳制），
剩余高度给 scrollback。

- 要点：
- `Side` 只在 `可容纳（TuiTrySide 判定）且 SideWanted` 时非空。
- 纵向和双模式：容器模式 `TopPad + Scrollback + Hint + Confirm + Workbench = H`
  （无确认时 `Confirm` 空）；降级模式（narrow/short 无容器）
  `TopPad + Scrollback + Status + Confirm + Composer = H`；
  容器内自上而下 = 顶边 + 输入区 + 状态行 + 切换条 + 子视图区 + 底边
  （门测 `test_layout` 全尺寸扫描锁定）；子视图区 **0..M 行**：composer 态
  0 行（容器 5 行），slash/todo/plan/subagents 激活时 1..kSubviewMaxH 行
  （R-B28 起按状态动态）。`Confirm` 紧贴 `Workbench` 顶边，不覆盖消息区、
  不压 composer（R-B33）。
- `Breakpoint` 字段仅供诊断/测试（布局渲染只消费 rect；bpWide = 容纳判定成功，
  与 §2.1 语义一致）。
- 不变量可全尺寸扫描断言（门测，§10 S9）。
- 宽高分流（L5）：变宽才需重算 wrap + 重钉逻辑行锚点（`TuiSizeClassChanged` 纯判据），
  仅变高保持偏移不重排；`repin` 单一契约 = 宽变重钉逻辑行、高变保持偏移、modal 居中钳制
  （状态在调用方 model/viewport，布局层无状态）。

## 4. 右栏面板（wide 专属）

> 注：本节只定右装饰栏。左会话树见 `SESSION-TREE.md`（常驻导航，非装饰扩展）；
> 两栏同为 wide 专属、窄屏整体隐藏、可独立开关。三列宽度由**列预算单源**
> `TuiColumnBudget` 一次算清，**导航优先于装饰**：左树先占 32 列，右栏只从
> 剩余宽度里取（封顶 `min(W div 3, 44)` = **只缩不涨**，下限 24），给不出
> 24 就整块不给（`SideW=0`）。装配层 `TuiLayoutTree` 只把预算铺成 rect。
> 帧装配单源 `SessionViewFrameRender` 收 `ATreeWanted`，布局走 `TuiLayoutTree`：
> 树占主列左 32 列、主列区 rect 右移收窄、右栏不动；`Tree` 为空矩形时左树段
> 零成本跳过，窄屏主列不右移。
> 窄屏抽屉（L4，已落地）：`Tree` 为空矩形是几何真相（不占列、不挤主列），peek 能力由覆盖层实现——
> 树以主列区（Scrollback）dim 底 + `ModalGeom` 左钉盒（`kTreeW+2` 宽，与 Recent/补全浮层同形，
> 不进布局 rect —— `TTuiLayout` 值语义只写 cell 不动布局）覆盖主列，`Ctrl+B` 开关、
> 开时 `Esc` 关 / `Tab` 环内吞（树本身无 Tab 环，`SESSION-TREE.md §6`）、`Enter` 复用树恢复语义
> （成功恢复顺手关）；宽屏回内联自动关；开关是会话瞬态（不进 reducer，与视口同帧自愈）；
> 内容复用 `TreeRenderPanel`（导航经 `VisRows` 自动跟抽屉行数，光标即 reducer 同一个 `Tree.Sel`）；
> 关闭擦除：旧盒区回底色一次 + 关后首帧可能需再渲一帧收敛（视口文本缓存行号键，生产 loop 逐帧即收敛）。
> 几何仍由布局判据驱动（`TuiTryTree/TuiColumnBudget`），抽屉开关是交互态，与 rect 单源不冲突。
>
> **主列左缘（`Scrollback.X`）是消息域的唯一列基准**（左树在场 = 32，否则 0）：
> - 绘制：`TScrollbackRenderer.Render(..., ALeftX, AColWidth)` → 行拼装
>   （sticky 行 / 视图行 / 选区反色）与图片居中同口径偏移；文本列算术
>   （列映射、选区 run）仍以 0 为基准，不受偏移影响。
> - 换行宽度 = 主列宽（`SessionViewWrapWidth(Scrollback.Width)`），不再按
>   整屏宽折行——否则文本会折进右栏被面板盖住。
> - 命中：悬停 / 单击 / 选区起落的 buffer 列先减左缘再查模型
>   （`SessionViewLocatePos` 收 `ALeftX`）；左缘之下的点击不命中消息。
>   链接 span 是 buffer 绝对列（含左缘偏移，`link.pas` 回扫 buffer），命中用原始 AX；
>   mermaid/node span 是逻辑文本列，命中用 LCol（wrap 续段 `LCol=AX-ALeftX+k*WrapWidth`，
>   用 LCol 必错；有树裸 LCol 左偏 32）。两系并存是存储语义决定的，不是漂移。
> - 左缘随帧落账（`TuiSession.FMainX`，`FrameViewportCb` 内），首帧前为 0。
> - 钳制选择表（fail-safe 有意，非漂移）：非法换行宽（`W≤1` + 滚动条）回退约定宽 100
>  （`scrollback.model`，防窄到 0/负时重排爆炸）；折叠摘要宽 `Width-8` 下钳 16（窄屏保可读标题）；
>   高度在 Make 前由分轨分支保证非负（`TestScan W20-300×H5-60` 锁定）；窄阈值三分工
>   （事件层 `<2` / 内容层 `<16×<8` / 树层 `<8`）；浮层字面（56/64/76）收敛见 L3。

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

### 4.4 开关交互（P1-2；v3 对齐 opencode 开关语义，未引入双层）

- 面板可见性 = **单个布尔**（`TTuiState.PanelsVisible`，`app.pas:189`；
  初值 `True`，`app.pas:409`）。`/panels`（`tcPanels`，`app.pas:844`）与
  `taTogglePanels`（`app.pas:1141-1142`）都是同一句取反，无偏好/临时之分。
- 窄屏自动隐藏不靠模式分支，靠几何门控：`TuiColumnBudget` 算出
  `Side.Width = 0` 时面板渲染直接返回（`session.frame.pas:183-184`）。
  宽屏默认显示（`PanelsVisible` 初值），resize 窄了自动消失，拉宽又回来——
  行为上等价于 opencode 的 `auto` 档，但**只有一层状态**。
- 面板**只读**：无焦点、无 Tab 循环（见 §6 焦点模型——最小化交互面）。

> 曾在此处定义过 `TTuiPanelsMode = (pmAuto, pmHidden)` 双层（持久偏好 +
> 临时覆盖，对齐 opencode `sidebar: "auto"|"hide"` + `sidebarOpen`，
> session/index.tsx:256-278），2026-09-28 订正为单布尔：右栏是只读装饰、
> 无焦点（§4.6/§6），没有 opencode 那种「子会话强制无栏 + 临时 peek」
> 场景；引入第二层只会增加「偏好与实际显示不一致」的解释成本，且持久化
> 需要 config 键 + 落盘 + 迁移，目前无用户需求。`§10 S11` 从来只写单布尔，
> 以 §10 为准，本节已向它对齐。

对比（v3 超越点）：opencode 固定侧栏宽 42（窄屏不可用）；我们的弹性宽度
`min(W div 3, 44) ≥ 24` 让 127 列以上即可用窄栏——同样三态信号，
但**宽度弹性**是我们超越 opencode 的点。

### 4.5 与三仓对照

- **codex**：`side_by_side_layout_widths(content_w, min_w, gap)` → `Option<(list, side)>`——
  采纳其「min 门槛 + 不足则整体不并排」的启发式（我们放行更多：任何时刻都可开关）。
- **opencode**：右侧插件侧栏（files/lsp/context 抽屉）——采纳其「元信息放右侧、可开关」，
  拒绝其插件动态注册（我们固定 3 面板，产品面稳定）。
- **grok**：无侧栏、单列 + padding——采纳其「内容不拉伸」哲学；
  拒绝其「宽屏完全不利用」的浪费。

### 4.6 三列仲裁：导航优先于装饰（`TuiColumnBudget`）

三列同开时宽度只够两列，**谁让谁**由 `TuiColumnBudget` 单源定：

```text
1. 非 wide（TuiTrySide 净宽门失败）  → 全不给，单列
2. 树 wanted 且 TuiTryTree(整宽)    → TreeW = 32      （导航先占）
3. 右栏 = clamp(剩余 − 1 − 80 − 2×2, 24, min(W div 3, 44))
   给得出 → SideW 取之（只缩不涨）；给不出 → SideW = 0（整块不给）
   （单列门与本函数同式单源：主列净宽 = W − 1 − sideW − 2×2 ≥ 80；
   无树时同样消费预算，121–126 无右栏单列，见门测容纳边界）
4. MainW = 剩余 − 1 − SideW（无右栏时 = 整宽），再由装配扣掉左树 32
```

| W | 树 | 主列 | 右栏 | 说明 |
|---|----|------|------|------|
| ≤ 126 | — | W | 0 | 非 wide（`bpNormal`） |
| 127–140 | 32 | W−32 | 0 | 树与右栏放不下 80 净宽，右栏整块让出 |
| 141–160 | 32 | 84 | W−117 | 右栏从 24 长到 43 |
| ≥ 161 | 32 | W−77 | 44 | 右栏到顶，与旧行为一致 |

- **改这条的起因**（2026-09-27 现状取证）：旧规则右栏先按 `min(W div 3, 44)`
  拿宽，主列扣 32 后不足 80 就**把树静默挤掉**。实测 design4 定稿宽
  **152×36 左 108 列全空、树不出现**，右栏四块还是 `model — / session — /
  ▸ — / ░░░` 的空占位——最该在的导航没了，最不该占 44 列的装饰占着。
- **三仓对照（谁让谁）**：codex `list_selection_view.rs:83`
  `side_by_side_layout_widths` 先算侧板、**最后**才校验主列表
  `MIN_LIST_WIDTH_FOR_SIDE`，不过就返回 `None` → 降级成
  `ThemePreviewNarrowRenderable`（紧凑堆叠版），主列表永远拿满宽。
  采纳「**二级面板让位、一级面板保底**」的主次关系与「纯函数单源」形态；
  差别在 codex 侧板是**丢弃**（返回 None），我们让右栏**先收到 24 宽下限**
  再丢——`kSideMinW=24` 本就是为窄栏设的契约，四面板栈在 24–44 列仍成立
  （实测右栏多为空占位，收窄的信息损失远小于丢导航）。
  grok-build pager 无常驻左栏（picker 覆盖层替代），其宽度纪律散在
  `min_width` 守卫（`area.width < min_width` 就不画）——形态照抄、**优先级
  照抄不得**：那正是本条病因（装不下就不画，且画的是装饰）。opencode TUI
  会话列表是 `width="100%"` 覆盖层，无固定三列预算，只借「宽度由父级分配
  而非硬编码」这一条。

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

### 5.1 折叠规则（v3：阈值配置化，对齐 grok `group_max_visible`）

折叠阈值集中在布局/scrollback 配置常量表（对齐 grok ScrollbackDisplayConfig
`group_max_visible`，config.rs:165），单点修改：

```pascal
kFoldToolResultRows = 8;   { 单块 > 8 行折叠 }
kFoldGroupMax       = 10;  { 连续同 kind 块 ≥ 10 折叠为 ▸ N more（grok 默认） }
{ Agent-思考阈值无集中常量：硬编码 2（scrollback.viewport.pas:239-240
  `if ABlock.IsThink then Exit(2)`）。曾有 kFoldThinkRows = 2，类型收敛时
  随 types.pas 的常量表一起被收掉（现仅剩上两项），行为未变。 }
```

- **块边界 = `TScrollbackViewLine.Kind` 变化处**（wrap 多行同 Kind 算一块，P2-5）。
- ToolResult > `kFoldToolResultRows`：折叠为 8 行 + 尾行 `… N more（Enter 展开）`。
- 连续同 kind 的 ToolResult 块 ≥ `kFoldGroupMax` 折叠为一个 `▸ N more` 头
  （展开 = 逐块展开）；0 = 禁用（对齐 grok）。
- 折叠只影响**渲染层视口映射**，不改变模型 TotalRows（虚拟滚动定位不受折叠影响；
  对比 codex TranscriptAreaRenderable 每帧重算 overflow——我们前缀和 O(1) 定位）。
- 折叠状态属于 `TTuiState`（`FoldSet`），与消息模型解耦——模型保持纯内容。
- 展开交互：scrollback 焦点下 `Enter`（焦点模型 §6）。

### 5.2 slash 菜单（P0-4 修复 + 双路径真相）

- slash 菜单双路径（实现 `session.view.slash.pas:276-280 SessionViewSlashMenuRender` 单源分支）：
  工作台激活（`Subview.Height > 0`）→ 内嵌子视图区（`Subview` rect 内，不遮消息区）；
  否则（narrow/short 无容器）→ 覆盖 scrollback 底部 3 行弹出层（`Scrollback.Bottom-3` 起，不占布局 rect）。
- 弹出层位置（覆盖支） = `scrollback 底部 3 行`（若 scrollback 高度 < 3 则占满其下沿）。
- 菜单内容 = 过滤输入 + 匹配命令列表；列表超出行数可翻页（PageUp/Down）。
- 弹出层打开时 **composer 输入状态保留**（对齐 codex view_stack：composer 不因
  弹层销毁，Esc 关闭后恢复输入，bottom_pane/mod.rs:222-226）——S7 迁移时确认。
- 独立于 Hint 行 → narrow/short 档均可用（Hint 折叠不再影响 slash 菜单）。
- S7 现状迁移：`RenderComposer` 的 slash 分支移到独立 `RenderSlashMenu`。

### 5.3 sticky headers（v3 新增，汲取 grok `sticky_headers`）

滚动经过 User 块时，其块头行（`❯ …`）**钉在视口顶部**（冻结行语义，
对齐 grok ScrollbackDisplayConfig `sticky_headers`，config.rs:157）：

- 触发：视口顶部之上最近存在 User 块头（滚动离开其内容区但未滚回其下方）。
- 呈现：视口首行 = 该 User 块头（覆盖原内容行，原内容行在 sticky 消失后恢复）。
- 替换：滚动到下一个 User 块头时替换；滚回该块下方时消隐。
- 与折叠正交：sticky 只影响视口行映射（不改变 TotalRows、不动 FoldSet）。
- 实现成本：每帧一次「视口顶部最近 User 块」查询（块表有序，可二分）；
  S12 与折叠同批改造视口映射。
- 超越点：grok 此功能存在但无测试；我们随视口映射纯函数 + 门测覆盖。

## 6. 焦点模型（P1-3）

tmNormal 下焦点 ∈ {composer, scrollback}：

| 焦点 | 进入 | 退出 | 专属键 |
|------|------|------|--------|
| composer（默认） | 启动/Esc/点击 composer 区 | Tab → scrollback | 全部输入键；Enter 发送 |
| scrollback | Tab / 点击消息区 | Tab / Esc → composer | PageUp/Home 滚动；Enter 展开折叠行 |

- **鼠标点击即切焦点**（与拖选一致）：点击消息区 → 焦点切 scrollback 并开始选区；
  点击 composer 区 → 焦点回 composer。
- **Ctrl+C 三级阶梯（t13q 定案）**，逐级更不可逆的排在后面：
  ① **编辑器有选区 → 复制**（选区是最近、最局部、后果最小的对象，与 t13n 的
  Esc 选区段同一条原则；锚 opencode `util/selection.ts:53-60` 的「有选区就
  复制并 stopPropagation」）；② **无选区且 turn 在飞 → 中断当前运行**；③ 无选区
  且无 turn → 什么都不做（穿到编辑器，它是空操作）。
  **本条订正了本文件此前的一处「文档写了、实现没做」**：原文写「Ctrl+C 语义不
  随焦点变化：始终 = 中断当前运行；复制统一 `Ctrl+Shift+C`」——实测 `efCancelRun`
  只有 `/cancel` 与 Esc→`etTask` 两个来源，Ctrl+C **既不中断也没有复制**，
  `Ctrl+Shift+C` 更是从未接线。两条都按上面的阶梯落地了（阶梯第二级正是原文
  承诺的那条），`Ctrl+Shift+C` 则**不做**：三仓没有一家用它，而「有选区才复制」
  已经覆盖了「复制到系统剪贴板」这个需求，多一个键位只会多一处要记住的东西。

- **Ctrl+C 的路由闸（t13s）**——阶梯本体 t13q 就写好了，但**真终端里收不到这个
  键**：`nextpas.core.tui.event.pas:213-225` 的 `IsQuit` 把 Ctrl+C 与 Ctrl+Q
  一律判退出（裸 q/Q 与 Esc 被特意排除，Ctrl+C 没有），而
  `TApp.DispatchInputStep`（`app.pas:470-479`）**先问 `IsQuitEvent`、真就
  `RequestQuit`**，事件根本到不了会话。code888 的 `TuiAppLoop` 覆写了
  `HandleEvent` / `OnTick` / `Render`，**唯独没覆写 `IsQuitEvent`**（它是
  virtual）。修法 = 覆写它：**阶梯会接住**（有 composer 选区 **或** turn 在飞）
  时不判退出，让事件继续下沉；两者皆假时沿 core 原义（退出）。
  - **逃生阀必须留着**：全都不接的话用户就再也退不出应用。除这一格之外还有两条
    无条件退出路径——**Ctrl+Q**（core 原义，与 grok-build 把 `Quit` 独立到
    `ctrl+q` 同形）与 `/quit`。本仓不做双击确认：codex 已把它关掉，注释写着
    「requiring a double press to quit feels janky in practice」。
  - 判据纯函数 `SessionCtrlCNotQuit`（`code888.tui.session.input`，**与阶梯同处
    同形**：bare Ctrl+C、修饰键必须恰好是 `[kmCtrl]`，Shift+Ctrl+C 不抢），
    会话窄口 `TuiSession.GrabsCtrlCFromQuit` 取两个事实（**判据单源在纯面、事实
    取数在会话**——两处各算一次必然漂移），loop 侧公开探针 `QuitEventForTest`
    供门测**直驱真对象**（仿既有 `IdleTimeoutForTest` 形状）。
  - **t13q 的门测为什么没抓到**：它把按键注入在 session 层
    （`KeyPreEdit` → 键段执行），结构上就在 core 这一层之下。这与 t13q 当初那条
    「注入点必须与生产路径同语义」互补：**门测要覆盖事件被路由到哪一层**，只覆盖
    「被路由到之后做什么」是不够的。
  - **三仓对照（AGENTS.md §0.3，六个问题）**：**三家都没有「分发之前的一把退出
    硬判断」**——codex `keymap.rs:2219-2226` 的保留键 `fixed.interrupt_or_quit =
    Ctrl+C` 与 `fixed.quit = Ctrl+D` 是**普通动作**，退出只是
    `AppEvent::Exit` 一条普通事件（`chatwidget.rs:1378-1381`）；grok 的 `Quit`
    与 `CopyBlockContent` / `CancelTurn` 在**同一个** `ActionDef` 表
    （`actions/defaults.rs:767-780`，键是 `ctrl+q`）；opencode
    `app_exit: keybind("ctrl+c,ctrl+d,<leader>q")` 与 `input_clear: ctrl+c` 在
    **同一张** `Definitions` 表（`keybind.ts:48,161`）。⇒ 本仓的病根不是「缺抢占
    钩子」，而是 **core 把退出放在了三仓都没有的层次**；本刀覆写 `IsQuitEvent` 是
    必要条件，「阶梯会接住才让开」补上了「让开之后必须真有人接」这一半——
    opencode 的 interceptor 正是这个形状（`util/selection.ts:52-64`「接住才
    `stopPropagation`，接不住就放行」；`app.tsx:424-432` 以 `priority: 1` 挂在
    分发之前）。焦点感知三家都有显式判据：codex 三态 `CancellationEvent`
    （`bottom_pane/mod.rs:188-194`）、grok `When` 枚举 + 逐层冒泡
    （`actions/mod.rs:146-169`）、opencode 绑定级 `enabled: () => focused &&
    input === ""`（`app.tsx:977-985`）——本仓的「有选区 or turn 在飞」与之同形。
  - **一条并行的产品差异（本刀不做）**：grok 把 Quit 独立到 Ctrl+Q、opencode 三个
    并列退出键、codex 另有 Ctrl+D——把退出从 Ctrl+C 上彻底挪开是更彻底的解法，
    但那是**动 core 的产品决策**，v1 沿 core 原义（Ctrl+Q 兜底）。
- slash 菜单打开时独占输入（与 tmSlashMenu 并存规则不变）。
- 面板无焦点（只读），不做 Tab 循环——最小交互面。

## 7. 文本选择与复制（鼠标 + 键盘）

### 7.1 目标与边界

- 目标：拖选/双击/三击选中，**释放即复制**（xterm/tmux 原生习惯）。
- 边界：不抢滚动（滚轮/Shift+滚轮转给 scrollback 滚动）；选区只存在于 scrollback 区。

### 7.2 选区状态机（坐标部分纯函数）

**选择模式枚举（v3 新增，汲取 grok `TextSelection` 防漂移设计）**：

```pascal
TTuiSelectionMode = (smFlash, smHold, smWordSelect);
```

统一约束「高亮生命周期 + 双击动作 + 复制时机」三个维度（grok text_selection.rs
的核心思想：单一枚举让三者在编译期无法漂移）：

| 模式 | 高亮生命周期 | 双击动作 | 释放复制 |
|------|-------------|----------|----------|
| smFlash | 短暂高亮后清除 | 折叠切换 | 不自动 |
| smHold | 保持至 Esc/点击/滚动 | 折叠切换 | 不自动 |
| smWordSelect（默认） | 保持至消除 | 选词/三击选行 | **自动** |

- 默认 `smWordSelect`（终端习惯优先，对齐 §0 目标 4）；模式为用户设置
  （config，未来 slash 命令切换）。
- 状态机行为按模式分派；坐标操作仍为纯函数。

```pascal
TTextSelection = record
  Active: Boolean;
  Anchor: TPosition;   { 按下起点（逻辑行, 列） }
  Head:   TPosition;   { 当前终点 }
  // 逻辑行 = 模型行（非 wrap 行）；列 = 该行列号
  // t13p：本 record 仍是**纯坐标**，块身份与行内容指纹由 TPointerCtl 另存
  //       （见下「锚定」段）——坐标纯函数不该知道模型。
end;
```

操作：
- `SelBegin(pos)` / `SelExtend(pos)` / `SelClear`：坐标纯函数，可单测。
- `SelText(model, sel) → string`：跨行拼文本（逻辑行间换行、wrap 续行不换行）。
- `SelWord(pos)` / `SelLine(pos)`：双击/三击。**t13l 改**：词边界从「ASCII 词 + CJK
  逐字符」改为 **tmux 词分隔语义下的同类连续段**——CJK 与 ASCII 词同类，连成一段
  且与相邻 ASCII 相连（`'a界b'` 是一个词）。锚 grok-build
  `classify_grapheme` / `word_boundaries_at_col`（`text_selection.rs:1176-1240`）与其
  `word_boundaries_consecutive_wide_chars`（`:2473-2478`）、`'a界b' → 0..4`
  （`:2464-2471`）。**拒绝 codex 的 Unicode 分词**（`split_word_bound_indices`，
  `textarea.rs:67`）：UAX #29 把 CJK 逐字当独立词，得到的正是要去掉的行为。

**锚定：块身份 + 行内容指纹（t13p）**。`Anchor/Head` 只有 `Y`（全局逻辑行）时，
内容一重排，选区就指向**另一段话**，而高亮照画、复制也照取——实测换会话后
`'ELTA'`(D1-DELTA) 变成 `'A8'`(OMEGA8)，同一坐标、完全无关的内容。所以起锚时除
行号外另记三样，**都在 `TPointerCtl` 自持**（选区本就明确不进 reducer）：

| 记什么 | 答什么 | 失配时 |
|--------|--------|--------|
| 块号 + 块内行（`BlockIdentityOfLogicalRow`） | 同一块里的同一行**位置** | 块没了 / 行挪出本块 → 整条清 |
| 该行整行文本（`FSelAnchorLine` / `FSelHeadLine`） | **还是不是同一段话** | 那一行内容变了 → 整条清 |

- **换算成对**：`BlockIdentityOfLogicalRow`（行 → 身份）与 `ResolveBlockRow`
  （身份 → 行）互为逆，判据必须一致——那边用 `ScrollBackBlockForLogical` 定位，
  这边用**同一个函数反查**「解算出来的行仍属本块」。只判全局行数上界是不够的：
  块折叠后行数变少，块内行会越出本块落进**后面的块**，解算照样「成功」。
- **内容指纹是必需的，不是锦上添花**：门测当场抓到只做块身份时，选区在
  mermaid 块折叠后被挪到摘要行（期望 `''`、实际 `' merma'`）——块还在、行还在
  本块内，但已经不是那几行 art 了。
- **守卫用模型既有的 `Generation`**：它按定义只在**全量重排**时增（快照 / 换宽 /
  mermaid 重投影 / 折叠键），流式追加不增——因为流式只动尾块、上方映射本就不变。
  于是稳态每帧只是一次 `Int64` 比较（O(1)），代价只在世代变化那一次付。
- **重锚挂在读面**（`FrameParams` 取选区前 + `SelectedText` 内），不挂「模型每次
  变更时」：后者会漏——新增一条投影路径忘了调，症状恰恰是那条用户看得见又说不
  清的坏状态。挂读面上则结构上不可能漏。锚 grok-build ListPane 的惰性重解析
  （`list_pane/state/methods.rs:725-736`）。

时间依赖声明（P1-6）：双击判定（两次 mkDown 间隔 < 500ms）与拖拽到边缘自动滚屏
需要时钟。**t13m 已落地边缘自滚**（原文把它列为「可选特性、T1 后可裁剪」，现为已实现）：
- **arm 在指针移动、apply 在 tick**。方向/速度只由 `MouseDrag` 写入，tick 侧
  （`TickAutoScroll`）**只读不回写**——回写会在边界上自激来回抖。锚 grok-build
  不变式「direction is only ever written by motion handlers」及其 PTY 回归
  `drag_autoscroll_no_bounce_pty.rs`。
- **不靠记录 mkDown 时刻**：自滚只需要「最近一次指针位置」，由拖拽事件带来的
  `(LastX, LastY)` 提供；时钟用于节拍（16ms 滚动档），不参与几何判定。
- **每拍：先滚、再用同一指针位置重新命中选区头**（`agent_view/selection.rs:296-310`），
  视口动了同一个 buffer 行已指着另一条逻辑行，不重命中就「滚了但选区不动」。
- **自滚直接改 offset、不走 `taScrollBy`**（与本仓滑块拖拽同法）：reducer 的
  动画滚动流会把「每拍 N 行」摊成 16ms 分帧、偏移不当场变，动画默认开时自滚会卡死。
- 边缘带 **2 行**（绝对常量，不随视口缩放）、速度阶梯 **1/2/3/5 行/拍**（硬上限 5）、
  撞到内容尽头即钳住不动、松手无条件撤销且**无惯性滑行**。

**清除选区的键路由（t13n）**：选区是 `TPointerCtl` 自持的瞬态态、**明确不进
reducer**（见该单元字段注），所以 `TEscapeState` 学不到 `SelectionActive`。
因此不扩 `code888.tui.escape`，而是在 `KeyOp` 里**新加一段**「选区段」，位置在
**所有模态段之下、编辑器段之上**：

```
modal … → subview(检索/审阅) → todo → selection(t13n) → preedit → 编辑器段
                                  ↘ 都没接住 ⇒ taEscape ⇒ code888.tui.escape
                                     modal > task > composer > none
```

- 有活动选区时 Esc 在本段被吃掉，清完即返回，**不产生 effect**（清选区是纯会话侧
  瞬态，无副作用出口）。
- 模态段仍优先：残留选区不该把人困在对话框里。
- 本段拦截后 Esc 不会变成 `taEscape`，`code888.tui.escape` 的 `modal > task >
  composer > none` 判定不受影响。
- 锚 opencode `util/selection.ts:65-70`（选区激活时 Esc 走 `clearSelection` +
  `preventDefault` + `stopPropagation`，被选区吞掉）。**只取 Esc 这一条**：它
  「任何非选区键都清选区」的做法会与 composer 抢键。grok-build 不做（选区持久）、
  codex 无自绘选区。

**t13v：选区段扩成两格阶梯（纯决策 `SessionSelEscOp`）**。t13n 只认 scrollback
一个，composer 自己的选区完全没人管——于是 composer 里选着一段字（Ctrl+A 或
Shift+移动）按 Esc，直接掉进 t13o 的 `etComposer` 把**整条草稿**清掉：单按 Esc
就丢数据，比 t13o 修的那个还要疼。形态（`sseClearEditor / sseClearScrollback /
ssePass`）落在 `code888.tui.session.input`，键路 `KeySelection` 只是执行。
**composer 排第一**：它的选区是用户此刻看得见的高亮，先清它每一按都有可见反馈；
scrollback 残留多半是早先鼠标拖出来的，先清它会给出看不见反馈的空按——正是
t13n 立段时明令避免的「暗改」。两者都无 ⇒ `ssePass`，Esc 继续走 taEscape 阶梯
（t13o 的清全文等）。**修饰键不设限**：`code888.tui.input.pas:91` 把 kcEsc 映射
成 `taEscape` 时根本不看修饰键，段里若只认裸 Esc，Shift+Esc 会绕过选区直落
「清全文」——比现在更危险（门测钉了 Shift/Alt/Ctrl+Esc 同例）。锚 grok-build
`prompt_widget/mod.rs:1755-1762`（裸 Esc → `textarea.clear_selection()`，三家里
唯一把「清选区」写成独立 Esc 分支的；codex 的 composer 压根没有选区对象
`textarea.rs:127-145`，opencode 走全局 intercept + `stopPropagation`）。
执行端是 core 反哺回来的 `IInputEditor.ClearSelection`（公开面，文本/光标/
撤销栈三者不动——core 门测钉住「Undo 能一步跨过它撤到更早的编辑」）。清完不需
额外重绘：`TuiAppLoop.HandleEvent`（`loop.pas:303-305`）对任何非鼠标移动输入都
先 `RequestRedraw` 再分发，一条更宽的不变量兜住了 grok 专门记账的
`dropped_highlight`。

**composer 档为什么必须出一个效果（t13o）**：`etComposer` 那一档改的是 reducer
里的**镜像** `Composer.Input.Text`，而屏幕上真字在 core 的 `IInputEditor` 里、
由 session 持有——reducer 是纯函数、拿不到那个句柄。改前 reducer 清完镜像就收工，
于是产生一个**用户完全看不见的半动作**：字还在屏上，而判据 `ComposerDirty` 读镜像、
已经变假，第二次 Esc 连镜像路径都走不到（探针实测：Esc 后 `EditorContent='abc'`
仍在、`Mirror=''`；再敲字变 `'abcxy'`，旧草稿其实一直没走）。修法是让那一档**同时出
`efComposerClear`**，由 loop 的 `EffectToPort` 调 `TuiSession.ClearComposer` →
`TPasteCtl.Clear`（`FEditor.Clear` + `SyncComposer`）。**不变式：镜像的每一次写入
都必须配一次编辑器写入**——`SyncComposer` 之后镜像再次等于编辑器真值，两份真相
不可能分家。补全面板开着时 Esc 走面板段就返回、到不了这一档，所以「面板开着时
Esc 只关面板、输入框一字不少」这条既有门测继续成立。

**t13w：Esc 双击确认 + 草稿进槽（stash）**：t13o 的单按即清改成两按——第一按只
标记（arm，不删字、零 effect），800ms 内第二按才真清（`kEscArmTTL = 0.8`，与
grok `ESC_DOUBLE_PRESS_TTL` 同值）。判据纯面 `code888.tui.session.escarm`
（零状态零副作用；时间由调用方按会话时钟 `FClock.NowSec` 传入——门测经
`SetNowSeconds` 注入，真机由 loop 每拍 `ElapsedMs/1000` 泵入，同源时钟判据自洽）：
turn 在飞 / 文本空 ⇒ 放行原阶梯（兼解陈旧标记）；已标记未过期 ⇒ 发射；其余 ⇒
标记。发射走会话侧直写（进槽 + `ReplaceContent('',0)` + `SyncComposer`，零
effect、不派 `taEscape`），reducer 的 `etComposer` 分支此时镜像已空、是 no-op
一致性兜底；清走 `ReplaceContent`（单步 undo，Ctrl+Z 复活），不用 core `Clear`
（不压栈）。Ctrl+S 是 stash 开关：有字⇒进槽清空，无字有槽⇒召回清槽，其余吞键
（防编辑器插控制字符）。他键/鼠标解标记，过期自动失效；槽是内存单槽（覆盖写，
只存全文、光标不存，图片占位符随文进出）。**提示面在状态行后缀**：arm 有效时
后缀换成确认提示，composer 空且有槽时换成召回提示（`TEscHintFn` 只读投影，
会话 `EscHintProj` 按时钟现算；下游 `StatusLineRender` 按 span 钳制，不溢出）。
`TFrameCtl.Hint` 的同形分支保留但结构上不可达——工作台激活时它首行即退，而
arm 只在 composer 档有意义（探针实测：旧后缀仍在即红）。**t13x**：narrow/short
下状态行并入 composer 行、无独立后缀面——那一档的 arm 面已由 `TFrameCtl.Composer`
合并行分支承接（`❯` + 输入优先，右侧留确认/召回后缀，判据与 Hint 分支同序；
布局见 §2.4，门测 `TestEscArmMergedRowNarrow/Short`）。

### 7.3 鼠标行为表（事件路由在 TuiSession/AppLoop）

| 输入 | 行为 |
|------|------|
| 左键按下（scrollback 区） | 开始选区；已有选区 → 重选 |
| 左键单击（mermaid 块内） | **刀 47 图交互**：affordance 行 label 区 [0,12) → **整图折叠切换**（摘要行 `◇ mermaid ▸ N 行`）；节点盒（含边框）→ **复制节点标签**（刀 37 同剪贴板通道，FClipboard latch）；按钮区 [12,25) → 复制源码（刀 37）；按钮右侧空白 → 清 latch 无操作 |
| 左键拖拽 | 选区随光标扩展（行尾自动滚屏可选） |
| 左键释放 | **复制入剪贴板**（仅 smWordSelect，P1-7/§7.2）；其他模式仅定格 |
| 双击 | 选中当前单词 |
| 三击 | 选中整行 |
| 左键按下（composer 区） | 移动输入光标（见下） |
| 滚轮 | scrollback 滚动 3 行；Shift+滚轮横向 |
| Shift+拖选 | 扩选（键盘锚定，不触发释放复制） |
| 鼠标移动（无键） | **hover 高亮（刀 44）**：mermaid affordance `[Copy Source]` 按钮 BOLD+UNDERLINED（锚 grok `paint_diagram_affordances` button_hover）；目标/行未变不重渲（S45：1003 全运动跟踪事件风暴防护）；**链接 hover（刀 46）**：命中 OSC 8 链接 span 加粗强调（scan 单写入者全量重写；跨链接移动重渲）；**节点 hover（刀 47）**：命中 mermaid 节点盒（整盒含边框）BOLD 高亮（scan 单写入者全量重写；跨节点移动重渲；链接节点内优先） |

hover 语义（刀 44）：core `TTerminalOptions` 默认 `tmMouseFull`（DECSET 1003+1006）
早已请求全运动跟踪，parser 已产 `mkMoved`（SGR bit5+button=3，mbNone）——code888
侧零反哺。`TuiSession.ApplyMouse` 返回「画面可能已变」：mkMoved 分支命中测试
（`LocateViewPos` 单源映射，与单击同判定）→ `htNone`/`htMermaidButton`，仅
目标/行变化才请求重渲；渲染后置 `ApplyHoverHighlight` 剥/加对称幂等写按钮段
（命中 AddMod BOLD+UNDERLINED / 未命中 SubMod 剥——renderer 行缓存以文本为
键，样式变化不失效缓存，剥/加对称防滞留高亮）。

链接 hover（刀 46）：`TuiScanLinksHover` 是链接样式**唯一写入者**——loop 在 session.Render
之后每帧带 hover 坐标（`HoverBufferRow/Col` = 视口 + `FViewTop` → buffer 绝对，无 hover
= -1/-1）全量重写所有链接 cell：命中 +Bold、未命中 -Bold（都保留下划线 + Link 色）——
天然自愈无滞留、无旧行记账（剥 mbBold 安全：src 里 mbBold 只被 hover 机制使用、渲染器
不产 bold、按钮 hover 在非链接 cell）。事件时命中判定走 `FLinkSpans`（loop scan 后注入，
滞后一帧自校正）+ `FHoverLinkIdx` 跨链接移动重渲（同行目标/行都变，仅凭目标+行判定
会漏）；与按钮 hover 同交互语言（目标/行未变不重渲），OSC 8 包裹由输出层保持完整。

节点 hover 与整图折叠（刀 47）：`CollectNodeHits` 产每节点每盒行命中 span
（`TMermaidNodeHit{Row,ColFrom,ColTo,NodeIdx,Caption}`；**整盒含边框 = 命中区**）→
投影复制进 `TScrollbackBlock.MermaidNodeHits`（折叠/off/回退清空）。hover 判定 =
`TuiMermaidNodeHit`（Row 匹配 + 列 ∈ [ColFrom,ColTo)），渲染后置 `ApplyNodeHoverHighlight`
扫描全量重写可见节点 cell：命中 +Bold / 未命中 -Bold（BOLD 唯一强调，链接节点内优先、
按钮不参与）——同刀 46 scan 哲学自愈无记账；`FHoverNodeIdx` 仅供 mkMoved 重渲判定
（节点内移动/空白移动零重渲）。折叠 = 单击 affordance 行 label 区 [0,12)：`TTuiState.
MermaidFoldKeys` 存内容指纹（fence 源串，**不持久化**——resume 全展开）→
`SetMermaidFoldKeys` 全块重投影为 1 行摘要 `◇ mermaid   ▸ N 行`（N = art 行数）+ 原
affordance 行；节点单击 → 复制 Caption（刀 37 剪贴板通道同款 latch，`NodeCopyPayload`
供测试；发布层 `Detect` 已接线：`ApplyClipboard` 调 `TClipboard.Detect`，launch 启动装配，统一出口 `CopyToClipboard` 全路径收敛）

坐标约定（刀 45）：终端鼠标事件 = 屏幕绝对 0-based（core SGR 1-based → 0-based）。
`TuiSession.ApplyMouse` 入口按滚动区屏幕首行（`Scrollback.Y`，tall TopPad=1 否则 0）
**一次性换算为视口相对 Y**——选区/拖选/连击/hover/模态单击/滚动条槽位全管线统一
视口系（0 = 滚动区首行）；滚动条槽位 rect 同系存储（Render 记录；渲染仍用 buffer
坐标）。normal 模式两者相等（行为不变）；tall 模式修复系统性偏 1 行（刀 44 挂账
收口；锚 grok `app/mouse.rs`：事件保持屏幕坐标、命中处按区域 rect
`mouse.row - area.y` 换算——code888 单鼠标区域 → 入口单点换算等价更集中）。
hover 纵向离开（按钮行 → 下行普通行）经 `FHoverBtnRow` 渲染记账 + `StripHoverButton`
剥旧加亮行（横向离开同行原地剥；纵向离开必须记账，剥前仍验证该行是 affordance
行防覆写）。

composer 点击定位（P0-3）：core `TInputState` 只有字符→列（`CursorCol`），
**无列→光标逆映射**。S13 需实现全角感知的列→字符索引映射
（可用二分 + core `ColWidthUpTo`；列为 core 反哺候选）。

性能（P2-2 补充）：选区高亮 = 渲染层「反色覆盖」后处理，走 S5 增量行框架——
拖拽中只重写选区涉及的行，不做全屏重绘；bench 加选择场景（S13 后跑）。

### 7.4 复制协议（P0-2 修订 · 刀 48 收口）

- 触发面：选区释放（smWordSelect）、模态拷贝/导出、mermaid [Copy Source]、节点点击——
  五路径统一收敛 `TuiSession.CopyToClipboard`（**单一 TClipboard 构造点**）。
- core `TClipboard`（cmOSC52/cmExternal/cmNone + `Detect` + `GetOSC52Copy`，
  nextpas.core.tui.clipboard）——code888 只做粘合，**无需反哺剪贴板**。
- **发布层注入（刀 48 写下的，t13r 才真接上）**：`LaunchTui` 装配点
  `Sess.ApplyClipboard(ResolvePresentation(ACfgObj).Clipboard)`（nil → csAuto）
  ——csAuto → `TClipboard.Detect.Method`
  （TERM_PROGRAM/TERM 判 OSC52：iTerm/kitty/alacritty/WezTerm/tmux/screen，否则
  wl-copy/xclip/xsel/pbcopy → cmExternal；探测失败 → cmNone）；csOsc52/csExternal
  显式强制（探测不可靠环境手动钉死）；csOff → cmNone 静默。cli schema 枚举
  auto/osc52/external/off，坏值退出码 3。
  **订正**：刀 48 只建了会话侧的缝（`ApplyClipboard`）与 cli schema，`launch.pas`
  里那行一直**写死 `csAuto`**，`ParseClipboardSetting` 全仓零生产调用点——本条
  承诺的「用配置钉死通道」从未接线（t13r 补上，见下段）。

**发布层呈现配置装配面（t13r）**——六个呈现键一次性接线，装配点唯一入口：

- **形状**：config `clipboard` + `status_line{,_items,_padding,_command,
  _refresh}` 六键经 `code888.tui.launch.ResolvePresentation(ACfgObj)` 一次算成
  record `TTuiPresentationCfg`（纯函数、字段恒非空），装配点只做分发到三条
  **早已建好且已门测**的会话缝：`ApplyClipboard` / `ApplyStatusLine` /
  `ConfigureStatusCommand`。
- **为什么是「一次灌齐」而不是各处逐键 setter**：与 runtime 侧同款
  （`code888.runtime.config.ApplyRuntimeConfig` 一次灌 bundle），并经三仓对照
  确认——grok `load_initial_ui_config`（`OnceLock` 单次快照 + 启动点一次
  assign，注释明写「A second read could answer the two differently」）、
  codex `ChatWidgetInit.config`（启动点克隆一次、之后只读）、opencode
  `TuiConfig.get()`（promise 复用，只 load 一次）。三家**都是**启动点一次灌齐 +
  之后只读，没有一家是逐键 setter 散在各处；本仓的伤口恰恰出在散的那一侧。
- **缺省逐字段复刻「无配置启动」现状**：csAuto / slmBuiltin / 显式缺省六段（T-23 追加 `model`）/
  padding 0 / 命令 `''` / 刷新 10s。段集铺**显式**缺省而非 nil，是为了让 record
  成为全函数（`ApplyStatusLine` 不必依赖渲染侧「空 = 全套兜底」那条分支）——
  两者渲染逐字节相同、`slCommand` 活性门同样为假，现状行为零变化。
- **坏值一律 fail-safe 缺省**（对齐既有 `ParseStatusLineMode` /
  `ParseClipboardSetting` 的 fail-safe 口径）。但**五个标量键的坏值根本到不了
  这里**——cli schema 已按枚举/区间拦在启动前（退出码 3）；真正需要解析侧开口子
  的是 `status_line_items`：`cvStrArray` 不校验元素，坏段名被静默丢弃就等于
  「配了却什么都没变」。
- **降级必须让用户看见**（三仓零容忍静默降级：grok 画成状态行的一行 problem、
  opencode logWarning 后降级、codex 已知键坏值干脆拒启动）。故 record 带
  `Problem` 字段，装配点 `WriteLn(StdErr, 'warning: ' + …)`——位置就在信任档位
  确认那段 `WriteLn` 旁边（首帧之前、终端还没进 alt screen，写出去不会被帧覆盖）。
  文案带丢弃数与合法段名清单。
- **钳制在 Int64 空间先钳后转**：`GetInt` 回 Int64，直接窄转 Integer 会在越界值
  上静默截断。padding 钳 0..16、刷新秒钳 1..86400（与 schema 同区间，两侧都钳
  幂等不冲突）。刷新秒下界尤其要紧：0 会让外部命令进程被活性门每 tick 拉起。
- **门测两面**：纯函数面（test_phase1，真实 TOML 经 `TConfig` 直驱，六键齐配 /
  缺键 / 坏值 / 越界 / nil 五组）+ **源文本面**（test_runner 扫 `launch.pas`
  剥注释后的文本，判据 = 三个注入点**存在**、都**不带写死缺省**、且装配点确实
  调了解析）。后者不是多余的：把三处注入换回写死缺省，纯函数门测**照样全绿**
  ——负例 ① 实测正是如此（phase1 绿 / runner 红），六个键会重新变成没人读的死键。
- **载荷上限（锚 codex OSC52_MAX_RAW_BYTES）**：`kOsc52MaxBytes = 100000`——仅
  cmOSC52 限（编码前拒绝防淹没终端），cmExternal 不限；空串恒不可复制；
  判定 = 纯函数 `TuiClipboardEligible(AMethod, AText)`。
- **测试钩子**：`FCopySink`（core 直写 fd1 不可测）——测试注入捕获载荷，与
  ClipboardMethod 注入同风格；nil = core 真发射。
- tmux E2E 实证（刀 48）：节点点击 → buffer 'A'；[Copy Source] → fence 源码；
  纯文本拖选 → 'world'；`clipboard="off"` → 静默。坑：tmux `set-clipboard external`
  只转发终端**不入 paste buffer**（读回需 `on`）。
- 选区为空 → 复制早退（静默——单击清选区属交互噪声，出提示反成噪音）。
- **结果反馈（刀 50）**：`CopyToClipboard` 单一咽喉出瞬态 hint（状态行前插
  段，`kCopyHintSeconds = 2.0`，新替旧）。文案 = 纯函数 `TuiCopyHintText`
  （grok `ClipboardDelivery` 三态本地化）：cmOSC52 发射成功 → `已复制 N 字节
  · 请验证粘贴`（OSC52 写 fd1 后终端支持未知 = Unverified）；cmExternal →
  `✓ 已复制 N 字节`；eligible 而发射失败 → `复制失败`；不合格且非 cmNone
  （唯一原因 = 超 kOsc52MaxBytes）→ `已取消：超 100000 字节上限`；空载荷与
  cmNone（显式 off / 探测失败）→ 静默。生命周期：`FCopyHint/FCopyHintUntil`
  + `AdvanceCopyHint(ANowSec)` 恰到期翻转返回 True（loop OnTick 借此置重渲，
  同刀 20 流推进范式；空闲 cadence 200ms 内消失）；渲染双守卫（非空 + 未
  过期），slmOff 整行留白契约优先不出 hint。锚 grok show_toast（90 tick@
  30fps≈3s、prompt 上方 overlay、sanitize）——差异：code888 状态行即 banner
  等位物（刀 40 同源），前插瞬态段避免第二 overlay 层；2.0s 收紧减少常驻行
  占用。
- **导出契约（刀 49）**：`SelText(ALines, ASel)` 的 ALines = **相对行数组**——
  ALines[0] 对应归一化 `Anchor.Y` 所在逻辑行，可长于选区跨度（Head 行后截断）；
  实现相对下标遍历 + 绝对逻辑行（Anchor.Y+I）判首/末行边界。缺陷复盘：实现曾以
  绝对逻辑行号索引相对数组——选区首行 = 逻辑行 0 时两者巧合重合（全部既有门测
  恰好锚行 0），首行 ≠ 0（如 mermaid art 块相邻行）导出恒空、复制静默跳过。
  锚 grok `reconstruct_selection_text`：行自带 block_line_idx 身份，成员判定按
  绝对行号，不靠数组位置巧合。同刀加固：`MouseToLogical` 改 Boolean + out
  （TPosition 字段 Word，旧 -1 哨兵回绕 65535 使调用方 `LP.Y < 0` 死检查恒假；
  下游行界守卫 containment 故无行为面，编译 range-check 警告随之清零）。
- **DCS passthrough 信封（刀 53）**：`TClipboard.TmuxPassthrough`（core 反哺
  `117edf807`，worktree `backfeed/clipboard-dcs` 合并）——`Detect` 探 TMUX 环境
  变量（直接终端是 tmux pane）；`Osc52Sequence(Text, Passthrough)` 纯函数：False =
  现款 OSC52（ST 终止）逐字节不变，True = `\ePtmux;\e\e]52;c;<b64>\a\e\\`（翻倍
  ESC + 内层 BEL 终止 + ST 收尾，锚 grok `clipboard.rs osc52_sequence` 逐字节）。
  code888 侧：`TuiBuildClipboard` 构造单点（纯函数）+ session `FClipboardTmux`
  镜像 Detect（`ApplyClipboard` 显式 osc52 在 tmux 内同样启用信封——穿透需求
  独立于 setting 选择）。tmux E2E 实证（tmux 3.5a）：节点点击复制 → pane 输出流
  字节级吻合锚格式、外层终端收到内层 OSC52 载荷（`QQ==` = 'A'）、屏面零垃圾
  （同步更新序列包裹流转）。

**读入侧与编辑器选区集成（t13q）**——上面前五条全是**写出**，本条补另一半：

- **读文本只能走外部命令**：OSC 52 的**读**（`ESC ]52;c;?` 问询）在 codex /
  opencode / grok-build 里**全部零命中**——它是终端→应用的异步回送，没有请求-
  响应语义、需终端显式授权、绝大多数终端默认禁用。落地为新单元
  `code888.tui.cliptext`，链序与 `code888.tui.clipimage` 同形：Wayland
  `wl-paste -t text/plain` → X11 `xclip -selection clipboard -t text/plain -o`
  → macOS `pbpaste -Prefer txt`（`-Prefer txt` 对齐框架 API 的「要纯文本」语义）。
  **只读 CLIPBOARD、绝不回退 PRIMARY**（锚 grok 用户指南的明文规定：XWayland 下
  会把「鼠标选中的文字」当成剪贴板内容贴进来）。
- **每条链都带 deadline**（`RunTimeout` + `CODE888_TUI_CLIP_READ_MS = 1500`），
  不是调优项而是必需项——子进程读的是外部工具，没有 deadline 会在工具挂起时把
  UI 线程一起冻住（锚 grok 对所有剪贴板子进程的明文要求）。
- **注入点与生产链同语义**：`GClipboardTextReader` 返回什么，出口就怎么处理什么
  （剥尾随换行做在 `ReadClipboardText` 出口，**不是**生产链内部）。第一版把剥换行
  放在 `ChainRead` 里、注入点直接返回原串，门测当场抓到差异——**「注入点是测试
  后门、语义可以不同」很有诱惑力，代价是门测从此只能验证自己写的那套**。
- **Ctrl+V 判据：先文本、再图片**（grok 三段式 `clipboard/mod.rs:842-853` 的简化
  版）。顺序不取 opencode 的「图片先」：编码 agent 里从浏览器复制一段文字是最常见
  的粘贴，图片先要白付 2–4 次外部命令失败，而它的图片路径还只认 PNG（比本仓现有
  链更窄）。**不抄 grok 的完整三段式**：它靠 mime 列表判断与散文启发式（≥4096 字节
  或 >4 行就不必起子进程），本仓的外部命令链拿不到 mime 列表，退化到「文本本身像
  不像一条本地图片路径」——这条判据刀 57 已经建好（`SessionViewLooksLikeImagePath`），
  直接复用。**体积上限 `CODE888_TUI_CLIP_PASTE_MAX_BYTES = 65536`，超限拒绝并落
  提示**（锚 codex `clipboard_copy.rs:488-493` 的 reject-don't-truncate：截断出来的
  半段文本粘进 composer 比不粘更坏）。
- **编辑器选区接上系统剪贴板**：core 的 `IInputEditor` 明写「选区读写(宿主剪贴板
  集成用)」的 `HasSelection` / `SelectedText` / `DeleteSelected`，此前在 `src/`
  里**零调用点**——输入框里选中一段按 Ctrl+C，复制停在编辑器内部缓冲区，粘不到
  别处。现在 `TPasteCtl.CopySelectionToClipboard` / `CutSelectionToClipboard` 走与
  scrollback 选区复制**同一条** `TClipboard` 出口；剪切 = 复制 + `DeleteSelected`
  （入撤销栈，单步 Undo 恢复），删完照例回同步镜像。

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
| S12 消息折叠 + sticky | FoldSet + Kind 边界视口映射截断 + scrollback 焦点 Enter 展开 + **折叠阈值常量表**（§5.1）+ **sticky headers**（§5.3） | session + scrollback（只读映射） | 折叠行数/展开/阈值配置/粘性头钉顶断言 |
| S13 文本选择 | 选区状态机 + **选择模式枚举（smFlash/smHold/smWordSelect）** + 鼠标路由 + 释放即复制（word_select）+ 列→光标逆映射 + AppLoop 时钟注入 | selection 单元（code888）+ core 反哺候选 | 选区跨行/双击/模式分派/复制协议断言 |

每切片独立绿门；不阻塞；顺序执行（S9 是唯一前置）。

## 11. 三仓深度对照与超越点（v3）

> 本轮（v3）对照三仓**实现源码**逐点核查，汲取 5 项，明确 5 个超越点。

### 11.1 汲取清单（已落入正文）

| # | 汲取 | 来源（证据） | 落点 |
|---|------|--------------|------|
| 1 | 面板可见性开关语义（未引入 `auto/hide` 双层，见 §4.4） | opencode `sidebar: "auto"\|"hide"` + `sidebarOpen`（session/index.tsx:256-278） | §4.4 |
| 2 | 折叠阈值配置化（`group_max_visible` 默认 10，0=禁用） | grok `ScrollbackDisplayConfig.group_max_visible`（config.rs:165） | §5.1 |
| 3 | sticky headers（用户块头滚动钉顶） | grok `sticky_headers`（config.rs:157） | §5.3 |
| 4 | 选择模式三态枚举（生命周期+双击+复制 防漂移） | grok `TextSelection: flash/hold/word_select`（text_selection.rs） | §7.2 |
| 5 | 弹出层打开时 composer 输入保留 | codex `view_stack`（bottom_pane/mod.rs:222-226） | §5.2 |

### 11.2 超越点（三仓都没有的）

| # | 超越点 | 对比证据 |
|---|--------|----------|
| 1 | **全尺寸属性测试**：W∈[20,300]×H∈[5,60] 机器断言布局不变量 | 三仓均无布局不变量测试（grok 无测试；codex renderable_tests 仅单例） |
| 2 | **纯函数布局 + 纯状态机选择**（可单测、可重入、时钟注入） | grok 直接改 terminal 状态；codex 渲染耦合测量 |
| 3 | **弹性面板宽 min(W div 3, 44) ≥ 24**——127 列起可用窄栏（净宽口径） | opencode 固定 42（窄屏不可用）；codex Half 无下界 |
| 4 | **折叠与虚拟滚动正交**：TotalRows 不变 + 前缀和 O(1) 定位 | codex TranscriptAreaRenderable 每帧重算 overflow（rendering.rs:82-87） |
| 5 | **选择行为编译期防漂移**（三态枚举约束）**+ 坐标纯函数可测** | grok 枚举防漂移但无纯状态机；codex 无模式概念 |

### 11.3 明确拒绝（留证）

- 拒绝 opencode 插件动态侧栏（feature-plugins 注册制）：产品面固定 3 面板，
  不做运行时插件（§4.5）。
- 拒绝 codex 弹层栈（`view_stack` 多层嵌套）：我们只有 slash 菜单一层弹层
  （§5.2），不需要栈（§7 可重构性）。
- 拒绝 codex `desired_height` 运行时测量布局：我们纯函数 rect 集（§1），
  测量式布局引入时序依赖，破坏可重入。



## L6 卫生与 tall 收益（本轮书面）

- 死码：`kComposerH` 已删（容器化残留零读方）；`MainX` 恒 0 / `SideX` 装配中间值书面保留为诊断字段；
  `PadL/PadR` 只写诊断字段书面保留（换行走 `Scrollback.Width`，净宽已在预算内扣除）。
- 三 `*.layout.pas` 同名隔离：屏分区（`tui.layout`）/ wrap 行号（`scrollback.layout`）/ mermaid rank 盒
  （`mermaid.layout`）仅名字碰撞，零共享代码，不改名（改名需 deprecated 一版，收益不足）。
-Tall 收益书面 defer：可视行缓存 / 折叠摘要行数随高度放大不进本轮，后续任务另立项。

## 12. 未决问题（实现时定，不阻塞设计）

1. 拖拽边缘自动滚屏：已落地（t13m，见 §7.2；本条关闭）。
2. 四击选块是否值得做（成本/收益）。
3. 释放即复制的防误触：是否需要「复制后状态行反馈」（建议要，1 行提示）。
4. 选择模式切换入口：slash 命令（`/selection word_select`）还是设置文件——
   实现时按 config 现状定（v3 倾向 config，S13 前确认）。
