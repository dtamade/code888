# TUI 响应式布局与交互设计（M13 · LAYOUT）

> 状态：设计定稿（2026-08-09）· 实现切片见 §8 · 变更走 git + 本文件先行
> 权威实现落点：`code888.tui.layout`（断点/面板/选区纯函数）+ core.tui 渲染管线（S2–S5）
> 关联：CONTRACT §4 · docs/nextpas-core-bridge.md · docs/tui/PERFORMANCE.md

## 0. 设计目标（验收标准）

1. **任意终端尺寸可读**：80×24 经典尺寸、≥200 列宽屏、≤40 行竖屏都完整可用，
   信息不溢出、不错位。
2. **宽屏收益明确**：宽屏多出的列用于「上下文面板」，不是拉伸消息行宽。
3. **小屏不丢信息**：折叠的是装饰（提示行/面板/边距），不折叠语义载荷。
4. **鼠标可选中/复制**：拖选/双击/三击选文本，复制进系统剪贴板，与终端原生习惯一致。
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
| `narrow` | `W < 80` | 单列、无左右边距、无面板、无 composer 提示行（slash 菜单仍可用） |
| `normal` | `80 ≤ W < 160` | 单列 + 左右 2 列边距 + composer 提示行 |
| `wide` | `W ≥ 160` | normal 基础上启用右栏（§4），主列收窄到 `W − gap − sideW` |

### 2.2 高度档

| 档位 | 条件 | 行为 |
|------|------|------|
| `short` | `H < 16` | 状态条并入 composer 行（底部一行两用）；composer 单行；提示行折叠 |
| `normal` | `16 ≤ H < 32` | 标准：状态条 1 行 + composer 2 行 |
| `tall` | `H ≥ 32` | 顶部留白 1 行（对应 grok outer_vpad 的呼吸感） |

### 2.3 组合示例

```
W=70  H=20  → narrow+normal   窄但常规高度：满宽单列
W=50  H=10  → narrow+short    极小屏：只保留消息 + 单行底部栏
W=120 H=24  → normal+normal   经典
W=200 H=40  → wide+tall       宽屏：主列 + 右栏 + 顶部留白
W=90  H=10  → normal+short    宽不足 + 矮：无面板、底部单行
```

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

要点：
- `Side` 只在 `wide 且 SideWanted 且可容纳` 时非空；容纳判定 = codex 启发式：
  `sideW = min(W div 3, 44)`；`sideW ≥ 24 且主列 = W − 1 − sideW ≥ 80`。
- `Status`/`Composer`/`Hint` 永远不重叠、Sum(高) + TopPad = H（可断言）。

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

### 4.3 数据源与可扩展性

- 面板数据 = `TTuiSideInfo` 纯记录（Budget/Model/SessionId/RecentTools 环形缓冲 3 项）。
- 新面板 = 在记录加字段 + 栈表加一项 + 渲染器加一个 if（每面板自包含绘制函数）。

### 4.4 与三仓对照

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
| Thinking | `···` 前缀行 | Dim | 思考块首行弱化；>2 行折叠为 `··· 展开` |
| ToolCall | `▶ name` | Dim | 工具名一行 |
| ToolResult | 无 | Soft | 输出文本；>8 行折叠为 8 行 + `… N more（Enter 展开）` |
| Error | `✗ ` | Err | 工具失败 |
| System | `· ` | Info | 系统提示 |

折叠规则：
- 连续同 kind 的 ToolResult 块 ≥ 4 个折叠为一个 `▸ N more` 头（展开 = 逐块展开）。
- 折叠只影响**渲染层视口映射**，不改变模型 TotalRows（虚拟滚动定位不受折叠影响）。
- 折叠状态属于 `TTuiState`（`FoldSet`），与消息模型解耦——模型保持纯内容。

## 6. 文本选择与复制（鼠标 + 键盘）

### 6.1 目标与边界

- 目标：拖选/双击/三击选中，`Ctrl+Shift+C` 复制；行为与终端原生选择习惯一致。
- 边界：不抢滚动（滚轮/Shift+滚轮转给 scrollback 滚动）；选区只存在于 scrollback 区。

### 6.2 选区状态机（纯状态，可单测）

```pascal
TTextSelection = record
  Active: Boolean;
  Anchor: TPosition;   { 按下起点（逻辑行, 列） }
  Head:   TPosition;   { 当前终点 }
  // 逻辑行 = 模型行（非 wrap 行）；列 = 该行列号
end;
```

操作（全部纯函数）：
- `SelBegin(pos)`：起点
- `SelExtend(pos)`：拖拽更新终点
- `SelWord(pos)` / `SelLine(pos)` / `SelBlock(pos)`：双击/三击/四击（可选）
- `SelText(model, sel) → string`：跨行拼文本（逻辑行间换行、wrap 续行不换行）
- `SelClear`

### 6.3 鼠标行为表（事件路由在 TuiSession/AppLoop）

| 输入 | 行为 |
|------|------|
| 左键按下（scrollback 区） | 开始选区；已有选区 → 重选 |
| 左键拖拽 | 选区随光标扩展（行尾自动滚屏） |
| 左键释放 | 选区定格（不自动复制） |
| 双击 | 选中当前单词（ASCII 单词 = `[A-Za-z0-9_-]` 连续） |
| 三击 | 选中整行 |
| 左键按下（composer 区） | 移动输入光标（core TInputState 已有） |
| 滚轮 | scrollback 滚动 3 行；Shift+滚轮横向 |
| 左键按下+Shift | 从 Anchor 扩选（键盘锚定） |

### 6.4 复制协议

- `Ctrl+Shift+C`（或 `Ctrl+C` 当选区非空）：触发复制。
- 复制链（core 反哺目标，见 docs/nextpas-core-bridge.md）：
  1. 首选 OSC 52（`\e]52;c;<base64>\e\\`）——无头环境可用；
  2. 无头/终端不支持 → 写到 `TClipboard` 抽象（core 提供接口，code888 只调用）；
  3. 选区为空 → 提示（状态行 `nothing to copy`）。

### 6.5 三仓对照

- **grok**：自有 selection（块级选择、边框式高亮）——采纳其「选择是块级概念」，
  拒绝其独占宽度的高亮（我们用反色，不额外占列）。
- **codex**：`clipboard_copy.rs` / `mouse.rs`（依赖 OS 剪贴板回调）——采纳「OSC 优先 +
  OS 剪贴板回退」；拒绝其把剪贴板耦合进渲染器。
- **opencode**：浏览器剪贴板 API——不适用，不采纳。
- **core 反哺**：core 目前有 `NativeSelectionWheel`（原生轮）与鼠标协议解析，
  但缺「选区模型 + 渲染高亮 + 双击/三击语义」——这些应落在 core（`nextpas.core.tui.selection`），
  code888 只做「选区 → 复制动作」粘合。这是 D27 反哺路径的实例。

## 7. 可重构性与扩展点

- 断点常量表（§2）是唯一布局开关；改断点 = 改常量，不动渲染代码。
- 新增面板 = `TTuiSideInfo` 加字段 + 栈表加一项（§4.3），不动布局引擎。
- 新增消息块类型 = S4 模型加 kind + §5 表加一行，不动渲染管线。
- 选区语义与渲染解耦：状态机纯函数（§6.2），高亮是渲染层「反色覆盖」。
- 所有 rect 计算可断言（不重叠、Sum = 全屏），门测覆盖。

## 8. 实现切片（代码库现状 → 目标）

| 切片 | 内容 | 落点 | 门测 |
|------|------|------|------|
| S9 布局引擎 | 断点 + TTuiLayout + 右栏容纳判定 | `code888.tui.layout`（新建）| test_layout 8 项：档位矩阵/容纳判定/不重叠 |
| S10 会话接入 | TuiSession 消费 TTuiLayout（Side/Hint/Status 各轨渲染） | session + render | test_session 扩展：wide/narrow/short 各渲染断言 |
| S11 右栏面板 | TTuiSideInfo + 三面板绘制 | session（面板函数独立） | 面板数据/隐藏规则断言 |
| S12 消息折叠 | FoldSet + 视口映射截断 | session + scrollback（只读映射） | 折叠行数/展开断言 |
| S13 文本选择 | 选区状态机 + 鼠标路由 + 复制链 | selection 单元（code888）+ core 反哺 | 选区跨行/双击/复制协议断言 |

每切片独立绿门；不阻塞；顺序执行（S9 是唯一前置）。

## 9. 未决问题（实现时定，不阻塞设计）

1. 双击「单词」的字符集（ASCII 够不够，还是含 CJK）。
2. 四击选块是否值得做（成本/收益）。
3. tall 档 TopPad 是否需要随 H 增长（现在固定 1）。
