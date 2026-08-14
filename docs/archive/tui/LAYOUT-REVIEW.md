> **状态**：历史（设计审查记录，2026-08-09 已闭环）· 现行设计见 `../../tui/LAYOUT.md`。
>
# LAYOUT 设计审查记录（2026-08-09）

> 一审：对 `LAYOUT.md` v1（7564470）的审查，产出 P0×5 / P1×7 / P2×6。
> 结论：v1 存在 P0 级设计矛盾（slash 菜单与 narrow 折叠冲突、复制链基于过时
> core 假设、Ctrl+C 语义冲突、引用不存在的块类型、composer 点击定位假设不成立）。
> 修订见 `LAYOUT.md` v2（本记录之后一提交）。

## P0 — 设计矛盾 / 事实错误（已全部修复）

| # | 问题 | 修订 |
|---|------|------|
| P0-1 | §5 引用不存在的 `sbThinking` 块（模型仅 6 kind） | Thinking 归入 sbAgent，`···` 前缀弱化；不引入新 kind（S4 契约不变） |
| P0-2 | §6.4 假设 core 缺剪贴板抽象——实际 core 已有 `TClipboard/cmOSC52/Detect/GetOSC52Copy` | §6 复制链改为「code888 直接调用 core TClipboard」；反哺点只剩选区模型 |
| P0-3 | §6.3 假设 core 支持点击定位光标——core 只有字符→列（CursorCol），无逆映射 | 明确 S13 需实现全角感知列→光标逆映射（可反哺 core） |
| P0-4 | narrow 折叠提示行 vs slash 菜单画在提示行（S7 现状）——矛盾 | slash 菜单改「覆盖 scrollback 底部弹出层」，独立于 Hint rect，各档可用 |
| P0-5 | §6.4 Ctrl+C 复制与 S7 Ctrl+C 中断冲突 | 复制统一 `Ctrl+Shift+C`；Ctrl+C 语义不变；冲突经焦点模型消除 |

## P1 — 定义缺口（已补齐）

| # | 问题 | 修订 |
|---|------|------|
| P1-1 | 右栏面板 = 产品面变更，CONTRACT §4 三区未覆盖 | 新增 §9 契约同步：右栏 = Scrollback 装饰扩展，CONTRACT 措辞补充 |
| P1-2 | 面板开关无入口（无命令/键位/状态位） | `/panels` 命令 + `taTogglePanels` + `TTuiState.PanelsVisible`（默认开） |
| P1-3 | 焦点模型缺失（Ctrl+C/Enter 展开/拖选分派都依赖） | 新增 §6 焦点模型：tmNormal 下焦点 ∈ {composer, scrollback}，Tab 切换，Esc 回 composer |
| P1-4 | TTuiSideInfo 虚构记录——TTuiStatusInfo 已含 Budget/Context 数据 | S11 数据源复用 TTuiStatusInfo；扩展字段仅 Model/RecentTools（T1 后填） |
| P1-5 | S9 取代 app 旧 TuiLayout 缺迁移步骤 | S9 切片补「迁移 session/test_app 调用方」 |
| P1-6 | 双击/自动滚屏需时钟，纯状态机假设不成立 | 声明时钟来源 = AppLoop OnTick；坐标状态纯函数，时间判定注入；自动滚屏降级为可选 |
| P1-7 | 目标 4「原生习惯」vs「释放不复制」冲突 | 采纳释放即复制（xterm/tmux 习惯）；Shift+拖选抑制；Ctrl+Shift+C 仍可用 |

## P2 — 优化（已采纳）

| # | 问题 | 修订 |
|---|------|------|
| P2-1 | bpWide=160 与容纳判定（W≥105）双重标准 | bpWide 语义改为「尝试侧栏」，启用与否由 `TuiTrySide` 判定 |
| P2-2 | 门测仅 8 样例，目标 1 是全局属性 | 补全尺寸扫描属性测试 W∈[20,300]×H∈[5,60] |
| P2-3 | tall TopPad 32 行起 1 行留白成本>收益 | 阈值提到 ≥48 |
| P2-4 | short 底部合并行内容分配未定义 | 明确左 prompt+输入 / 右 state 缩略、截断优先级 |
| P2-5 | 折叠块边界无约定 | 块边界 = `TScrollbackViewLine.Kind` 变化处（wrap 多行同 Kind 算一块） |
| P2-6 | 双击字符集未决 | 默认 ASCII 词 + CJK 逐字符（对齐 core `ColWidthUpTo`） |

## 二审结论

> 2026-08-09：v2 已覆盖全部 18 项修订（P0×5 / P1×7 / P2×6），自审补丁 6 处
> （Agent-思考折叠规则入 §5.1、slash 弹出层翻页、鼠标点击切焦点、Breakpoint
> 诊断语义、选区高亮性能句、CONTRACT 同提交落地）。13 项关键断言全通过。
> CONTRACT §4 已同步（右栏装饰扩展条款 + slash 表 tcPanels）。
> 二审未发现新的 P0/P1 级问题。

## 三审（v3 三仓对照深化，2026-08-09）

> 对照三仓实现源码逐点核查（grok text_selection/config、opencode sidebar、
> codex bottom_pane/rendering），汲取 5 项、明确 5 个超越点、3 项拒绝留证
> （LAYOUT.md §11）。11 项关键断言全通过；未发现新的 P0/P1 级问题。

| # | 汲取（来源） | 落点 |
|---|--------------|------|
| 1 | 三态面板信号 auto/hide+toggle（opencode session/index.tsx:249-268） | §4.4 |
| 2 | 折叠阈值配置化 group_max_visible=10（grok config.rs:165） | §5.1 |
| 3 | sticky headers 滚动钉顶（grok config.rs:157） | §5.3 |
| 4 | 选择模式三态防漂移（grok text_selection.rs） | §7.2 |
| 5 | 弹出层打开 composer 输入保留（codex bottom_pane/mod.rs:222-226） | §5.2 |

| # | 超越点（三仓均无） |
|---|---------------------|
| 1 | 全尺寸属性测试（布局不变量机器断言） |
| 2 | 纯函数布局 + 纯状态机选择（可单测/可重入/时钟注入） |
| 3 | 弹性面板宽 24-44（opencode 固定 42 窄屏不可用） |
| 4 | 折叠与虚拟滚动正交（前缀和 O(1)；codex 每帧重算 overflow） |
| 5 | 选择行为编译期防漂移 + 坐标纯函数可测 |

拒绝留证：opencode 插件动态侧栏、codex 弹层栈、codex desired_height 运行时测量
（LAYOUT.md §11.3）。

## 四审（v4 视图系统，2026-08-09）

> 新增 `VIEWS.md`（面板系统 + 块渲染器注册表 + 子代理面板 + 覆盖层）：
> 8 项关键断言全通过；三仓对照（块渲染：codex Renderable trait 测量时序 vs
> 我们纯函数行流注册表；面板：opencode 运行时插件 vs 编译期注册；子代理：
> opencode dialog vs 右栏栈面板）。未发现 P0/P1 级问题。
> 切片：S14 块渲染器体系、S15 子代理面板（独立绿门）。

## 五审（v5 体验层，2026-08-09）

> 新增 `UX.md`（动画系统/代码高亮/slash 高级感/四层复用/选择深化）：
> 12 项关键断言全通过；对照素材（grok color.rs blend/fade_region/nearest_indexed +
> syntax.rs polarity_safe；codex shimmer.rs cos 扫描 + has_16m 探测；codex
> animations_enabled）全部来自源码证据。超越点 4 项（动画预算治理/极性安全主题化/
> slash fuzzy+粘性组头/四层复用）；拒绝留证（codex pets、C 绑定语法引擎）。
> 切片 S16-S18。未发现 P0/P1 级问题。

## 六审（v6 工作台 + 滚动，2026-08-09）

> 新增 `WORKBENCH.md`（圆角容器/明暗配比数值规范/子视图切换条/多行输入迁
> core IInputEditor）与 `SCROLL.md`（统一滚动：core IScrollbar 数学复用/
> 键位全景/拖拽/自动隐藏规则化）。两者均以 core 现有能力为权威落点
> （borders.Rounded、panel WithBorderSet、scrollbar HitAt/OffsetFromDragY）。
> 未发现 P0/P1 级问题。切片 S19-S21。

## 七审（v7 响应树，2026-08-09）

> 新增 `TREE.md`：响应树 = 投影期派生索引（protocol/块流零改动，纯函数可测）、
> 归属规则（turn 语义 + 续跑隐式根）、两级折叠（树级语义 + kind 级装饰）、
> 对话模态（子树摘要/拷贝/导出 Markdown）、可挖掘方向清单（统计/对比/搜索/分叉）。
> 9 项关键断言全通过；未发现 P0/P1 级问题。切片 S22。
