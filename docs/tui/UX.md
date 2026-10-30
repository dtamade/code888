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
5. **选择与体验正交**：高亮叠加于语法色且**不依赖动画**——本仓动画面与选区
   零重叠，选区激活不暂停任何东西（t13i 三仓对照定案，见 §1.5）。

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
- **预算**：**只卡节拍**——帧率上限 `kMotionFps = 15`（grok 默认 30fps
  「smoother but more CPU」——我们预算更紧，config.rs 对照）；动画总成本
  ≤ 渲染预算 20%（PERFORMANCE.md 约束）。**不卡动画行数**：`kMotionMaxRows=8`
  与判据 `MotionFrameOK` 已于 t13i 退役（三仓皆无行数上限，理由见 §1.4）。
- **交互优先**：动画行**永不遮挡光标**——本仓动画面是状态行（固定容器行），
  选区在 scrollback 正文，两者零重叠，结构性满足，无需运行时判据。
  **选区激活不暂停动画**（t13i 三仓对照后的定案，见 §1.5）。真实存在的
  交互抑制只有一条：拖拽滚动条期间停动画（`SessionViewAnimGate` 的
  `¬ScrollDrag`）——此时用户手在滑块上，视觉噪声是真的。
- **可关**：`/animations [on|off]`（t13j 已落地）：无参 = 切换，带参 = 显式
  on/off，非法参数只回用法、**不翻转状态**。开关的**单源在 reducer**
  （`TTuiState.AnimationsEnabled`），渲染侧直读、不存镜像，所以命令返回后
  下一帧即新形态，无需 effect 回灌；反馈复用 `efStatusNote`（状态行提示行）。
  关 → 不布帧请求，空闲 CPU 回到 0.5 tick/s（已由端到端门测锁住：
  `anim toggle end-to-end (t13j)` 走真命令路断言 poll 从 66ms 回落到 2000ms）。
- **关闭后的静态回退已核实（t13i）**：本仓唯一调用点是状态行，关掉后画的是
  **纯 Dim 文本、无 spinner 字形、无 shimmer 扫描带、无 `▍` 光标**。这与 codex
  状态行逐字一致（`ReducedMotionIndicator::Hidden => None`，`motion.rs:46`；
  断言 `renders_without_spinner_when_animations_disabled`，
  `status_indicator_widget.rs:393-415`）+ 其 shimmer 的 `MotionMode::Reduced`
  纯文本分支（`motion.rs:56-60`）。**按调用点分别指定回退**是三家共识：codex
  三套（无字形 / 静态 `•` / 纯文本）、opencode 两套（`⋯` / `[⋯]`），
  无一用单一全局回退。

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

**落点一栏是 t13i 实测的真相**：全仓逐帧变样式的只有状态行，所以前三个动画
（流式光标 / 状态 shimmer / spinner）**同处一行**、共用一个动画门；后两个
（新消息 fade / 新内容指示）已全链消费（P2-169）：fade 由 scrollback 块出生
毫秒驱动（`TuiMotionFade`），`▼N new` 在 workbench Hint 锚行闪 2 次
（4 × 200ms）后静态常显（`TuiNewCountText`，文案与静态回底提示同源
`▼N new（Ctrl+L 回底）`）；窄屏/矮屏无 Hint 行，退回主列首行静态提示。
ReducedMotion 渲染侧已接（spinner 静态字形 + 动画门关闭），偏好键
`tui.reduced_motion` 经 launch 首帧前注入（P2-170）。
t13i 实测时全仓逐帧变样式的只有状态行，`kMotionMaxRows` 自然永不触发——这
正是它被退役的依据；P2-169 后 fade 块与 Hint 锚行也进入动画集合，仍按节拍
治理、不设行数预算（§1.4）。

| 动画 | 触发 | 表现 | 落点 | 状态 |
|------|------|------|------|------|
| 流式光标 | 流式输出中 | `▍` 呼吸（1s 周期 cos 明暗） | 状态行 | ✅ 已实现 |
| 状态 shimmer | running | 状态文本微光扫描（2s 周期，band=5；codex shimmer 语义） | 状态行 | ✅ 已实现 |
| 运行中 spinner | 工具运行 | `⠋⠙⠹⠸⠼⠴⠦⠧` 8 帧字符动画（无真彩回退；ReducedMotion 时首帧静态） | 状态行 | ✅ 已实现 |
| 新消息 fade | 消息块进入 | 首 300ms 线性 0→1（终态恒全亮，对比度矩阵不受影响） | scrollback `BornMs` + rowrender 预混（anim `TuiMotionFade`） | ✅ 已实现（P2-169） |
| 新内容指示 | follow 时新行到达 | `▼N new`（闪 2 次后静态） | workbench Hint 锚行（anim `TuiNewCountText`）；窄/矮屏主列首行静态 | ✅ 已实现（P2-169） |

### 1.4 性能（与 S5 增量框架）

- 动画行 = 每帧重算该行样式并写 buffer（S5 行缓存按帧失效）；
  静态行零成本。
- **动画面不按行数设预算**（t13i 实测，P2-169 后仍成立）：t13i 时全仓逐帧变
  样式的 cell 只有状态行那两处（`view.status.pas` 呼吸底色 + 呼吸 `▍`，都在
  `ALayout.Status.Y`）；P2-169 把动画集合扩到「视口内 fade 块行 + Hint 锚行」，
  但两者都由时钟驱动、按帧重算样式，没有「超限淘汰最老动画行」的语义——「动画
  行数上限 8，超限定格最老行」这条策略在本仓**没有承载面**。**已退役**
  `kMotionMaxRows` / `MotionFrameOK` / 旧名转发 `MotionBudgetOK`。
- **三仓对照（t13i 逐条查证）**：codex 唯一的动画量级常量是
  `MAX_ANIMATION_FPS=60.0` 与 `MAX_PET_FRAMES=256`（`pets/model.rs:29-30`），
  **不数行**；opencode 只有全局 `maxFps=30`（`bg-pulse.tsx:76-87`），
  `MAX_ANIM|ANIM_BUDGET|activeRows|animatedRows` 全零命中；grok-build 的
  `PaintedAnimations{spinner,blink}` 是**布尔**，头注写死「投影但未绘制的行不
  计入」（`dashboard/animation.rs:1-8,27-30`），动画集合本身无界
  （`scrollback/state/mod.rs:64,69`）。**三家一致：卡节拍，不卡行数。**
- **超限时三家的统一策略是「视口剔除 + 全局节奏降级」，不是拒绝/丢弃/截断**：
  codex `pager_overlay.rs:812`；grok-build `needs_animation()`（`state/mod.rs:
  477-479`，注释原话「Redrawing an otherwise static screen at ~30fps is pure
  waste: the frame diff would be empty」）+ `TickDemand::{Fast,Slow,None}` /
  `SLOW_TICK_INTERVAL=83ms`。**视口剔除对本仓天然成立**：fade 只在
  `PaintContentRow` 对可见行预混、离屏块零成本；Hint 锚行恒在视口内。
- 实测代价（`probe_cost`，40 条消息深 scrollback，`Sess.Render` +
  `TLoopRenderCache.Store`）：152×36 **0.92ms/帧**、200×50 **1.61ms/帧**
  → 66ms 节拍折合单核 1.4% / 2.4%。

### 1.5 已知缺口（文档先行、实现未跟上，2026-09-28 核对）

| 条目 | 文档位置 | 现状 | 证据 |
|------|----------|------|------|
| 动画节拍 | §1.1 | ✅ 已接线（t13d） | PERFORMANCE.md §4.2.1 |
| 行数预算冻结 | §1.1 / §1.4 | ✅ 已退役（t13i） | 无承载面 + 三仓皆无行数上限；常量与判据一并删除，§1.4 改写为「只卡节拍」 |
| 选区激活 → 动画暂停 | §1.1 / §5 | ❌ **规则本身被三仓否决**（t13i） | codex 无自绘选区、opencode 动画照跑、grok-build 反向（选区**加**快 tick）；本仓动画行固定在状态行、与选区零重叠，暂停即在用户最需要进度时把进度掐掉 |
| `/animations` 命令 | §1.1 | ✅ 已落地（t13j） | 解析/切换/显式值/非法参/幂等/前导空格 + 表与枚举集合相等 + 端到端布帧门回落 2000ms |
| 呼吸光标周期 1s | §1.3 | ⚠ 相位量化混叠风险 | 相位经 `Trunc(sec×fps)` 量化成帧号再取 `frac(idx/周期帧)`；整秒节拍必冻结（66ms 已规避，改节拍需复核） |

## 2. 代码高亮块优化

### 2.1 现状与差距

- 已有：S3 ANSI 语义解析（终端色）；S4 块模型；VIEWS.md diff 渲染器（特征识别）。
- 差距：**语法级高亮**（` ```python ` 围栏、工具输出按语言着色）。

### 2.2 方案

- **轻量内置引擎**（Pascal 生态无 syntect，不引入 C 绑定——留证）：
  `TBlockSyntaxEngine`：语言 → 行级 token 流（标识符/关键字/字符串/注释/数字），
  支持子集：diff、shell、json、yaml、toml、pascal、python、markdown（按优先级落地；
  toml 另对位 core `TTomlHighlighter` 升级面，yaml 留首屏——E-EDITOR2 T3
  错位裁决，见 `code888.tui.editor.highlight`）。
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
| 选择 vs 动画 | **互不干涉**（t13i 定案）：动画面是状态行固定容器行，选区在 scrollback 正文，零重叠，选区激活**不**暂停动画。三仓印证：codex 无自绘选区；opencode 动画照跑直接重绘覆盖；grok-build 反向——活动选区是**加**快 tick 的理由（`app_view.rs:5697`），因为它的选区高亮本身是 150ms 过期定时器（`agent_view/selection.rs:46-59`）。codex 唯一「冻结整屏保选区」（`onboarding_screen.rs:224-231`）门控于登录页可复制码，**不是**选区信号 |
| 选择 vs 语法色 | 反色覆盖在语法色之上（语法色不干扰选区可读性） |
| 双击语义 | **t13l 已落地**：词 = tmux 词分隔语义下的**同类连续段**（空白/分隔符/词 三分类），CJK 与 ASCII 词同类——连成一段且与相邻 ASCII 相连。锚 grok-build `word_boundaries_at_col`（`text_selection.rs:1186-1240`）。**未做**：代码 token 边界（字符串/标识符整体选中）——那是「分隔符表换成语言词法」，与本条是两件事，仍在 P2-6 之上 |
| 复制格式 | 纯文本（默认）；富文本（ANSI 保留）列为可选（未决） |
| 滚动时选区 | 模型坐标锚定（滚动不丢）；视口外部分不渲染（无溢出指示，简洁） |
| **行基单源** | 选区坐标是**全局逻辑行**（`ScrollbackLogicalBase(Blocks, Block) + Row`），写入侧（鼠标命中）与渲染侧（`AddSelRunsToLine`）必须用**同一个函数**做基。t13e 修的就是两侧基不同导致的「滚动后高亮整片消失、剪贴板却正确」——选区与滚动可以各自演化，但**行基只能有一处定义** |
| **边缘拖选自滚**（t13m） | 拖选时指针进入视口上下 **2 行**边缘带即自滚，速度按「越过带外沿的距离」取阶梯 **1/2/3/5 行/拍**（硬上限 5）。**arm 在指针移动、apply 在 tick**：tick 只读方向/速度、绝不回写——回写会在边界上自激来回抖。**滚完用同一指针位置重新命中选区头**，选区随视口一起长。松手无条件撤销、无惯性滑行。锚 grok-build `compute_autoscroll`/`tick_drag_autoscroll`（三仓里**只有它实现了**：codex 无鼠标输入、opencode 全委托未安装的 `@opentui/core`） |
| **字节↔列换算单源**（t13k） | 选区坐标是**显示列**，字符串切片是**字节**，两套坐标在连击选区与剪贴板导出三处交汇。规则**成对且方向不可反**：起点向下取整到字形**首**列（`ColForBytePos`）、尾端向上取整到字形**末**之后（`BytePosAfterCol`，含则含全，半个 UTF-8 序列进剪贴板是坏数据）。锚 grok-build `endpoint_start_col` / `endpoint_end_col`（`text_selection.rs:979-987`）。纯 ASCII 行字节==列 ⇒ 缺陷完全隐形，**门测必须带 CJK 数据** |
| **Esc 清选区**（t13n） | 有活动选区时 Esc **只**清选区、不往下走——键路在**所有模态段之下、编辑器段之上**新增「选区段」截住，Esc 于是根本不会变成 `taEscape`。模态段仍优先（残留选区不该把人困在对话框里），但选区抢在「取消运行」「清 composer」之前。代价是 turn 在飞时 Esc 变两按（第一按清选区，有可见反馈）。锚 opencode `util/selection.ts:65-70`（选区激活时 Esc 被选区吞掉）；**grok-build 不做**（其选区是持久态，`keep_text_selection` + 150ms 高亮过期），codex 无自绘选区——三家一对多，选 opencode 因为它合本仓「Esc 逐层后退」的既有模型 |
| **选区锚定**（t13p） | 选区不只存**全局逻辑行**，另存**块身份（块号 + 块内行）+ 该行整行文本指纹**。内容重排后按块身份重锚，**块还在、那一行内容没变 → 选区跟着文字走**（行号变了、高亮跟着走，用户看到的是同一段话还在原地被选中）；块没了 / 行挪出本块 / 那一行内容变了 → **整条清掉**，绝不留「高亮画在无关内容上」的悬空态。改前只存全局逻辑行，实测换会话后同一坐标从 `'ELTA'` 变成 `'A8'`。守卫用模型既有的 `Generation`（只在**全量重排**时增，流式追加不增——上方映射本就不变），且重锚挂在**读面**（取选区前）而不是「模型变更时」——后者会漏，漏掉的症状恰是那条坏状态 | 本仓自研（无稳定 id 时内容指纹是唯一可靠的同一性判据）。三仓对照：grok-build 的文本选区在这块**零覆盖、连重映射都没有**（`content_generation` 只被搜索索引消费，`search.rs:61-77`），能抄的只有它 ListPane 那套「按稳定 id 惰性重解析」骨架（`list_pane/state/methods.rs:725-736`）+ 三条测试；它的 `SelectionEndpoint{block_line_idx, col}`（`text_selection.rs:227-231`）正是本刀采纳的坐标分层，但**外层它仍用位置索引 `entry_idx`**，仓里明明有 `EntryId(u64)`（`entry.rs:26-30`）却没用在选区上——那是它残留的同一缺陷，本仓不引入这一层；codex 无自绘选区；opencode 委托未安装的 `@opentui/core`（cannot verify） |

## 6. 三仓对照与超越点

| 维度 | grok | opencode | codex | 我们 |
|------|------|----------|-------|------|
| 动画 | fade/blend + 30fps 配置 | 前端过渡 | shimmer（cos 扫描）+ pets + `MAX_ANIMATION_FPS=60` | **节拍受限（15fps）+ 拖拽期抑制 + 可关**（三仓皆不卡行数） |
| 高亮 | syntect + polarity_safe | shiki（web） | syntect | **轻量内置引擎 + 极性安全 + 行级缓存**（无 C 依赖） |
| slash | —（无命令面） | 命令式输入 | bottom_pane 列表 | **分组/图标/描述/fuzzy 高亮/Tab 补全** |
| 复用 | 渲染配置 | 组件树 | Renderable trait | **四层复用（样式/行流/组件/布局）** |

超越点：
1. **动画节拍治理**（fps 上限 + 拖拽期抑制 + 可关）——**t13i 订正超越点 1**：
   原写「行数上限 + fps 上限 + 交互暂停 + 可关」，其中**行数上限与选区暂停
   两条都站不住**：三仓一致不卡行数（§1.4），选区暂停无人做且 grok-build
   反向（§5）。真正可超越 codex 的是**关掉动画后按调用点分别给静态回退**——
   codex 三套回退各调用点自选（`motion.rs:46-47,56-60`：无字形 / 静态 `•` /
   纯文本），opencode 两套（`⋯` / `[⋯]`），无一用单一全局回退。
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
| S17 代码高亮 | TBlockSyntaxEngine（diff/shell/json/yaml/toml/pascal/python/markdown 子集）+ 围栏/工具名检测 + 极性安全 + 行级缓存 | token 流断言、极性钳制、缓存命中、wrap 保留样式、10 万行性能 |
| S18 slash 高级感 | 命令元数据（组/图标/描述）+ fuzzy 匹配高亮 + 分组粘性头 + Tab 补全 + 空态 | fuzzy 命中、分组顺序、补全、粘性头复用 |

S16 依赖 S10（OnTick 时钟）；S17 依赖 S4/S14（行流协议）；S18 依赖 S14（ListView 组件）。

## 8. 未决问题

1. 富文本复制（ANSI 保留）做不做——按复制链实现成本定（S13 后）。
2. 语法引擎语言集扩展节奏（先 6 种还是先 3 种）——按围栏出现频率定。
3. 动画默认开/关——建议默认开（预算内），`/animations` 可关。
