# TUI 体验层设计（M13 · UX）

> 状态：活跃（设计 v1，2026-08-09）· 动画/代码高亮/slash 高级感/复用/选择深化
> 关联：`LAYOUT.md`（布局/选择状态机）· `VIEWS.md`（块渲染器/面板）· PERFORMANCE.md（预算）
> 权威落点：动画 → `code888.tui.motion`（+core 反哺）；高亮 → `code888.tui.syntax`；
> slash 渲染器 → VIEWS.md 块/面板体系

## 0. 设计目标

1. **动画克制而有感**：只用「颜色缓动 + 字符动画」两类；预算受限、可关、不干扰交互。
2. **代码块可读**：语法级高亮 + 极性安全（换主题依然可读）+ 行级增量缓存（性能达标）。
3. **一切可复用**：样式/行流/组件/布局四层复用——新面板 = 拼装组件，新块 = 注册渲染器。
4. **slash 有高级感**：分组/图标/描述/fuzzy 命中高亮/Tab 补全——比三仓更精致的命令面。
5. **选择与体验正交**：选择优先于动画（选区激活暂停动画），高亮叠加于语法色。

## 1. 动画系统

### 1.1 原则

- 动画 = **时间驱动颜色/样式插值**（颜色缓动）+ 字符动画（spinner/进度）；
  不移动 cell、不改变布局（布局动画成本 > 收益，拒绝——LAYOUT.md §1）。
- 时钟 = AppLoop OnTick（与选区 §7.2 同一注入源）；动画推进函数纯：
  `TMotionFrame(tick: QWord; period: Double; phase: Double) → t ∈ [0,1]`。
- **节拍（t13d 实测补齐，2026-09-28）**：时钟源 ≠ 帧节拍。动画门开
  （`AnimationsEnabled ∧ TuiTurnActive(Status.State)`）时 `TuiAppLoop.Render`
  向 core 布一帧请求（`TApp.RequestAnimationFrame`），轮询超时落到
  `CODE888_TUI_TICK_ANIM_MS = 1000 div kMotionFps = 66ms`；门关即断链，回落
  `CODE888_TUI_TICK_IDLE_MS = 2000ms`。**不变式：节拍 ≥ 标称 fps**——步长一旦
  整除 shimmer(2s)/breathing(1s) 周期，两个连续场会永久停在相位 0
  （66ms × 15 = 990µs，刻意不整除）。此前无任何东西布请求，节拍塌到 2000ms，
  实测 spinner 每 2s 倒跳 2 格、shimmer/呼吸恒为相位 0；机制与证据见
  PERFORMANCE.md §4.2.1。
- **预算**：动画行数上限 `kMotionMaxRows = 8`；帧率上限 `kMotionFps = 15`
  （grok 默认 30fps「smoother but more CPU」——我们预算更紧，config.rs 对照）；
  动画总成本 ≤ 渲染预算 20%（PERFORMANCE.md 约束）。
- **交互优先**：选区激活/scrollback 焦点 → 动画暂停（或降到 4fps）；
  动画行不遮挡光标。⚠ **未接线**：`SessionViewAnimGate` 当前只读
  `AnimEnabled ∧ ¬ScrollDrag ∧ TurnActive` 三项，**不含选区**；本条与 §5
  「选区激活 → 全动画暂停」均尚未实现（见 §1.5）。
- **可关**：`/animations`（或 config）；关闭时退化为静态样式/字符提示。
  门谓词已接线（关 → 不布帧请求，空闲 CPU 回到 0.5 tick/s），但 `/animations`
  命令本身尚未落地。

### 1.2 颜色缓动基础设施（core 反哺候选）

```pascal
{ 颜色混合（对齐 grok render/color.rs blend 族） }
function TColorBlend(AFrom, ATo: TRGBColor; t: Single): TRGBColor;

{ 缓动函数表（cos = codex shimmer 的 0.5(1+cos) 语义） }
TEasing = (eLinear, eInOut, eCosine);

{ 色板缓存：cos 表预计算，避免每帧算三角函数 }
TMotionPalette = record  ... end;
```

- 真彩探测（codex shimmer `has_16m`）：无真彩 → `nearest_indexed` 色板降级
  （grok color.rs 语义）或纯字符动画（spinner）。
- 颜色解析统一 `resolve_to_rgb`（grok 语义）；混合只发生在 RGB 空间。

### 1.3 内置动画清单

| 动画 | 触发 | 表现 | 预算 |
|------|------|------|------|
| 流式光标 | 流式输出中 | `▍` 呼吸（1s 周期 cos 明暗） | 1 行 |
| 状态 shimmer | running | 状态文本微光扫描（2s 周期，band=5；codex shimmer 语义） | 1 行 |
| 新消息 fade | 消息块进入 | accent 30% → 正常（2s ease-in-out） | ≤ 当前流式块 |
| 新内容指示 | follow 时新行到达 | `▼ N new` 闪 2 次后静态 | 1 行 |
| 运行中 spinner | 工具运行 | `⠋⠙⠹` 8 帧字符动画（无真彩回退） | 1 行 |

### 1.4 性能（与 S5 增量框架）

- 动画行 = 每帧重算该行样式并写 buffer（S5 行缓存按帧失效）；
  静态行零成本。
- `kMotionMaxRows=8` 超限 → 最老动画行立即定格（不排队、不抢占）。⚠ **未接线**：
  判据 `MotionFrameOK(AActiveRows)`（及旧名转发 `MotionBudgetOK`）在
  `src/` 内**零调用点**，是死代码；且「动画行数」的计数面尚不存在（状态行是
  单行固定动画，不经过逐行预算）。见 §1.5。
- 实测代价（`probe_cost`，40 条消息深 scrollback，`Sess.Render` +
  `TLoopRenderCache.Store`）：152×36 **0.92ms/帧**、200×50 **1.61ms/帧**
  → 66ms 节拍折合单核 1.4% / 2.4%。

### 1.5 已知缺口（文档先行、实现未跟上，2026-09-28 核对）

| 条目 | 文档位置 | 现状 | 证据 |
|------|----------|------|------|
| 动画节拍 | §1.1 | ✅ 已接线（t13d） | PERFORMANCE.md §4.2.1 |
| 行数预算冻结 | §1.1 / §1.4 | ❌ 死代码 | `MotionFrameOK` 在 `src/` 零调用点 |
| 选区激活 → 动画暂停 | §1.1 / §5 | ❌ 未实现 | `SessionViewAnimGate` 无选区入参 |
| `/animations` 命令 | §1.1 | ❌ 未落地 | 门谓词已接线，命令面无 |
| 呼吸光标周期 1s | §1.3 | ⚠ 相位量化混叠风险 | 相位经 `Trunc(sec×fps)` 量化成帧号再取 `frac(idx/周期帧)`；整秒节拍必冻结（66ms 已规避，改节拍需复核） |

## 2. 代码高亮块优化

### 2.1 现状与差距

- 已有：S3 ANSI 语义解析（终端色）；S4 块模型；VIEWS.md diff 渲染器（特征识别）。
- 差距：**语法级高亮**（` ```python ` 围栏、工具输出按语言着色）。

### 2.2 方案

- **轻量内置引擎**（Pascal 生态无 syntect，不引入 C 绑定——留证）：
  `TBlockSyntaxEngine`：语言 → 行级 token 流（标识符/关键字/字符串/注释/数字），
  支持子集：diff、shell、json、yaml、pascal、python（按优先级落地）。
- 检测：` ```lang ` 围栏（AI 输出惯例）→ 语言；工具结果按工具名/文件名
  （bash→shell，read/write *.json→json，git diff→diff）。
- 高亮在 **wrap 前**做（token 行 → wrap 保留样式，S4 RowOffsets 兼容）。

### 2.3 极性安全（对齐 grok syntax.rs `polarity_safe`）

- 语法色映射时**钳制亮度**：色相保留、亮度保证与背景对比 ≥ 阈值
  （grok「never_emits_white_or_black」语义）；深/浅主题均可读。
- 语法色 = 主题扩展 `TTuiTheme.SyntaxPalette`（与主题系统复用，换主题自动生效）。

### 2.4 行级增量缓存（性能）

- 缓存 key = (语言, 行哈希, wrap 宽)；与 S5 行缓存融合（同 key 同输出）。
- 缓存命中 → 零 token 计算；流式增量行只高亮新增部分。
- 验收：10 万行 JSON 块视口帧不劣于 S6 基准（PERFORMANCE §4.1 全指标保持）。

## 3. 复用体系（四层）

| 层 | 复用物 | 消费方 |
|----|--------|--------|
| 样式 | ThemeStyleXxx（已有）+ SyntaxPalette + 预计算动画色板 | 所有渲染器 |
| 行流 | 块渲染器 → `TScrollbackViewLine`（VIEWS.md §2）→ diff/折叠/动画/粘性头统一消费 | 主区流水线 |
| 组件 | `TuiProgressBar` / `TuiListView` / `TuiSpinner` / `TuiStatusDot` / `TuiFadeText`（纯函数组件，消费 rect） | 面板（Budget/Tools/Subagents）、覆盖层（slash 列表） |
| 布局 | 面板栈分配 + 覆盖层 rect（LAYOUT.md §3/VIEWS.md §1） | 全部区域 |

- 新面板 = 拼装组件（Budget = TuiProgressBar；Subagents = TuiListView + StatusDot）；
  新块 = 注册渲染器；新增界面元素 = 注册组件——三跳不改管线。

## 4. slash 高级感设计

### 4.1 命令表元数据（S7 命令表扩展）

```pascal
TuiCommandMeta = record
  Name: string; Group: TGroup; Icon: string; Desc: string;
end;
// 组：会话（↻ resume / ＋ new）/ 运行（▶ continue / ✕ cancel）/ 视图（⊞ panels / ⚙ status）/ 设置（☰ compact / ? help / ✕ quit）
```

### 4.2 渲染规范（SlashMenu = TuiListView 组件 + 元数据）

```
/ fi
  ⚙ 会话                     ← 组头（Dim 小字，sticky）
  ↻ resume         续跑会话   ← 选中行：accent 底 + ▸；命中子串反色
  ＋ new           新会话
  ⚙ 视图
  ⊞ panels         面板开关   ← 描述右对齐（宽裕时）
  ✕ quit           退出
  no matching commands      ← 空态
```

- **fuzzy 高亮**：输入子序列匹配（f-i → fixture…），命中字符反色——「高级感」核心。
- **分组 + 粘性组头**：组头滚动固定（复用 §5.3 sticky 机制）。
- **图标列**：视觉索引（Dim 前缀）。
- 交互：↑↓ 导航（已有）、Enter 执行（已有）、**Tab = 补全当前选中命令名**（新）。
- 动画：打开 80ms fade-in（预算内）；选中移动跳变（无动画，省预算）。
- 空态 + 无匹配提示。

## 5. 鼠标选择深化（LAYOUT.md §7 补丁）

| 深化点 | 规则 |
|--------|------|
| 选择 vs 动画 | 选区激活 → 全动画暂停（4fps 降频）；选区内行高亮优先于动画色 |
| 选择 vs 语法色 | 反色覆盖在语法色之上（语法色不干扰选区可读性） |
| 双击语义 | 扩展到代码 token 边界（字符串/标识符整体选中；P2-6 之上） |
| 复制格式 | 纯文本（默认）；富文本（ANSI 保留）列为可选（未决） |
| 滚动时选区 | 模型坐标锚定（滚动不丢）；视口外部分不渲染（无溢出指示，简洁） |
| **行基单源** | 选区坐标是**全局逻辑行**（`ScrollbackLogicalBase(Blocks, Block) + Row`），写入侧（鼠标命中）与渲染侧（`AddSelRunsToLine`）必须用**同一个函数**做基。t13e 修的就是两侧基不同导致的「滚动后高亮整片消失、剪贴板却正确」——选区与滚动可以各自演化，但**行基只能有一处定义** |

## 6. 三仓对照与超越点

| 维度 | grok | opencode | codex | 我们 |
|------|------|----------|-------|------|
| 动画 | fade/blend + 30fps 配置 | 前端过渡 | shimmer（cos 扫描）+ pets | **预算受限（≤8 行/15fps）+ 交互暂停 + 可关** |
| 高亮 | syntect + polarity_safe | shiki（web） | syntect | **轻量内置引擎 + 极性安全 + 行级缓存**（无 C 依赖） |
| slash | —（无命令面） | 命令式输入 | bottom_pane 列表 | **分组/图标/描述/fuzzy 高亮/Tab 补全** |
| 复用 | 渲染配置 | 组件树 | Renderable trait | **四层复用（样式/行流/组件/布局）** |

超越点：
1. **动画预算治理**（行数上限 + fps 上限 + 交互暂停 + 可关）——三仓只有 codex
   `animations_enabled` 一个开关，无预算治理。
2. **极性安全**（grok 有但映射硬编码；我们做成主题字段随主题走）。
3. **slash fuzzy 命中高亮 + 分组粘性头**——三仓命令面均为简单列表。
4. **四层复用**：codex trait 只复用了「渲染单元」；我们样式/行流/组件/布局四层
   各自可替换。

明确拒绝：codex pets（吉祥物动画，超出产品面）；C 绑定语法引擎
（tree-sitter/syntect——维护与移植成本，留证在 §2.2）。

## 7. 切片

| 切片 | 内容 | 门测 |
|------|------|------|
| S16 动画系统 | TColorBlend/缓动表/色板缓存 + 内置动画（流式光标/状态 shimmer/新消息 fade/新内容指示/spinner）+ 预算与开关 | 动画帧 t 推进断言、色板缓存、预算超限定格、关闭降级 |
| S17 代码高亮 | TBlockSyntaxEngine（diff/shell/json/yaml/pascal/python 子集）+ 围栏/工具名检测 + 极性安全 + 行级缓存 | token 流断言、极性钳制、缓存命中、wrap 保留样式、10 万行性能 |
| S18 slash 高级感 | 命令元数据（组/图标/描述）+ fuzzy 匹配高亮 + 分组粘性头 + Tab 补全 + 空态 | fuzzy 命中、分组顺序、补全、粘性头复用 |

S16 依赖 S10（OnTick 时钟）；S17 依赖 S4/S14（行流协议）；S18 依赖 S14（ListView 组件）。

## 8. 未决问题

1. 富文本复制（ANSI 保留）做不做——按复制链实现成本定（S13 后）。
2. 语法引擎语言集扩展节奏（先 6 种还是先 3 种）——按围栏出现频率定。
3. 动画默认开/关——建议默认开（预算内），`/animations` 可关。
