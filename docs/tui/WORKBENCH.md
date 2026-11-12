# 工作台面板设计（M13 · WORKBENCH）

> 状态：活跃（设计 v1，2026-08-09）· 底部交互容器：输入 + 命令 + 任务 + 子代理
> 关联：LAYOUT.md（底部区 rect）· VIEWS.md（子视图复用）· UX.md（配色/动画）
> 权威落点：core `widget.panel`（WithBorderSet=Rounded）+ `widget.input_editor`（多行）
> + `widget.command_palette` / `widget.list`；code888 只做组合与主题

## 0. 设计目标

1. **交互集中**：输入/命令/todo/子代理全部收进一个「工作台」容器——消息区
   保持纯阅读，交互区自成一体。
2. **圆角高级感**：Rounded 边框容器（core 已备字形），内容内缩、分节清晰。
3. **明暗配比科学**：主题层级 + 亮度差/对比度规则——不是玄学「好看」，
   是可复现的数值规范。
4. **多行输入落地**：composer 迁到 core `IInputEditor`（CONTRACT「多行输入」
   兑现：undo/redo/选区复制粘贴/多行）。
5. **一切复用 core**：圆角=core borders；容器=core panel；输入=core input_editor；
   slash 列表=core command_palette；todo/子代理=core list——code888 只做组合。

## 1. 结构

```
╭─ 工作台 · composer ─────────────────────────────╮
│ ❯ 多行输入区（IInputEditor；Shift+Enter 换行）    │
│   Enter 发送 · Esc 取消 · / 命令 · Ctrl+L 回底    │   ← 状态行（紧凑）
├── [composer] [slash] [todo] [plan] [subagents] ──┤   ← 子视图切换条
│  （展开时）子视图内容                              │
╰──────────────────────────────────────────────────╯
```

- **容器**：core panel widget + `WithBorderSet(Rounded)`；标题嵌入顶边
  （`╭─ 工作台 · <active> ─`）。
- **常驻区**：输入区（1..N 行，随内容增行）+ 状态行（1 行）。
- **子视图区**（切换条下方，0..M 行）：slash / todo / plan / subagents 之一；
  切换条 Tab 键循环，激活项 accent 高亮。
- 底部高度动态：`Workbench.Height = ComposerLines + 2(上下边框) +
  1(状态行) + 1(切换条) + M(子视图)`（有界：`kWorkbenchMaxH`，超出
  scrollback 压缩优先于工作台）。**M=0 是合法常态**（R-B28）：composer 态
  不预留空子视图区，容器 5 行；slash/todo/plan/subagents 激活才占 M 行。
  `/help` 走 12 行 overlay，不占子视图区（`Subview` 保持 composer）。

## 2. 圆角容器规范

- 字形：core `BORDER_ROUNDED_TL/TR/BL/BR` + `─ │`（borders.pas，已备）。
- 内缩：内容距边框 **1 列**（`panel.Inner(1)` 语义）。
- 分节：子视图切换条 = panel 的 HSep（`WithHSepStartCol`）+ 标签行
  （`├── [a] [b] ─` 结构）。
- 标题嵌入：顶边 `╭─ 工作台 · composer ─`（标题后补 `─` 至右角）。
- 角落无字符重叠（panel 绘制器保证）；N 格宽以下不画角（防挤，
  对齐 LAYOUT.md 断点：narrow 时工作台降级为无边框输入行）。
- 性能：边框静态（非动画区），走 S5 增量行框架一次性绘制。
- **四边闭合（R-B27 起为硬不变量）**：`TRect.Right` 是 `X + Width`
  （**不含**右边界），右角/右竖边一律落 `Right-1`；顶/底边按**显示列**
  补 `─`（`─` 3 字节 ≠ 3 列）；内层内容只清/写内区 `X+1..Right-2`；
  帧末 `TFrameCtl.WorkbenchBorder` 重压左右 chrome（切换条行 `├`/`┤`，
  其余 `│`），子视图/菜单任何清屏都不能咬出缺口。

## 3. 配色与明暗配比（高级感核心）

### 3.1 主题层级（暗色主题示例）

| 层 | 角色 | 示例（暗） | 亮度定位 |
|----|------|-----------|----------|
| bg0 | 主区背景（scrollback 底） | #0f1115 | 最暗 |
| surface | 工作台容器底 | #181c24 | bg0 上提 ≥6% L |
| border | 工作台边框 | #2a3140 | surface 与 bg0 之间偏 surface |
| fg0 | 主文本（输入/消息） | #e6e8ee | 对比 bg0 ≥ 7:1 |
| fg1 | 次级（状态行/标签未激活/提示） | #9aa4b5 | 对比 bg0 ≥ 4.5:1 |
| accent | 焦点（激活标签/选中行/光标） | #6ea8fe | 色相自由，亮度 ≥ fg1 |
| error | 错误 | #e06c75 | 对比 bg0 ≥ 4.5:1 |

### 3.2 明暗配比规则（可复现）

1. 相邻层亮度差（L 通道）：bg0→surface ≥ 6%、surface→border ≥ 3%、
   border→fg1 ≥ 20%（保证边框「存在但不抢」）。
2. 对比度：主文本 ≥ 7:1；次级 ≥ 4.5:1（WCAG AA）。
3. **焦点策略**：accent 只用于「边框高亮 + 激活标签 + 选中行 + 光标」，
   不用大色块背景（高级感 = 克制；大面积 accent 背景是「廉价感」来源）。
4. 明暗比（容器内）：surface 区内文本亮度 > 边框 > 容器底——
   输入区最亮（活动焦点），子视图区其次，状态行最暗。
5. 深/浅主题同一规则集（亮度差与对比度是主题无关度量）——
   主题切换不破坏配比（与 UX.md 极性安全同源）。

### 3.3 激活/悬停态

- 激活子视图标签：accent 底 20% 混入 surface + accent 文字（无边框变化）。
- 未激活：fg1 文字 + hover（键盘导航无 hover 概念，跳过）。
- 输入区有焦点：边框 accent 弱化（accent 40% 混入 border）——焦点可见性
  在边框而非内部大色块。

### 3.4 ThemeValidate 完整阈值矩阵（57 项，T01 溯源）

> **溯源**：grok 仅有主题系统（5 套 hue + token）无可复现阈值；阈值自创于本文件 §3 明暗配比科学。三仓对照见 `reference-codebases.md` §3.2 Theme 阈值行。

| 分级 | 项 | 阈值 | 门 | 说明 |
|------|----|------|----|------|
| T02 薄余量 | 语法/语义 8 项（str-num 1.01 / kw-op 1.005 / str-text 1.02 / ok-warn 1.01 等） | **1.005-1.02** | **warn**（日志不阻断） | 实测 minima *0.99 收敛；硬门仅 WCAG 3.00/7.00:1 保持 fail-closed |
| T03 语法互区分 | kw-type 1.06 / str-type 1.04 / type-op 1.05 / kw-num 1.07 / num-op 1.03 / kw-str 1.10 | **1.03-1.10** | **hard fail-closed** | 实测 minima *0.99 收敛（原 1.10 统一收敛细分） |
| T04 语义分级 | Primary/Secondary 1.03 / Primary/Accent 1.06 / Secondary/Accent 1.15 | **1.03/1.06/1.15** | **hard fail-closed** | 语义主次强调互区分（Obsidian pri-acc 校色至 1.43） |
| T04 语义分级 | Ok/Warn/Err/Info 互区分 + Warn-Err 1.32 / Info-Warn 1.16 等 14 项 | **1.01-1.08** | **warn** | 其余语义互区分 warn（pri-err 1.04 / pri-info 1.06 / acc-ok 1.02 等实测收敛） |
| T05 交互 | Hover 0.02 / Selection 0.015 / Disabled 0.01 / PopupBg 0.003 + sel-dis 1.01 | **1.01-1.08** | **warn** | RelativeLuminance 差值阈精确 0.01，sel-dis 收敛至 1.01 |
| WCAG 硬门 | Surface 0.025 / RowFocus 0.045 / Border / Text 7.00:1 / Soft 4.50:1 | — | **hard fail-closed** | 明暗配比 §3.2 原硬门保持 |
| T10 吞吐 | ThemeValidate | **2000µs** | **hard** | `bench_tui`/`bench-check`/`PERFORMANCE.md` §4.1 三处对齐，阈=实测×5 |

与 `DESIGN.md` §9、`CONTRACT.md` §5、`PERFORMANCE.md` §4.1 阈值表一致；`ThemeValidate` 纯函数 + 1e-9 epsilon 比对。

## 4. 子视图详设

| 子视图 | 数据/组件 | 交互 | 进入 |
|--------|-----------|------|------|
| composer | core `IInputEditor`（多行/undo/redo/选区复制粘贴） | 全编辑键；Enter 发送、Shift+Enter 换行 | 默认 |
| slash | core `command_palette`（fuzzy + 分组 + 选中高亮） | ↑↓ 导航、Enter 执行、Tab 补全 | 输入 `/` |
| todo | `TodoItem{status, content}` 列表（core list）；刀 22 起四态显式清单 | 只读展示（勾选交互未来） | Tab / `/todo` |
| plan | 最近 plan 工具内容（`Plan: string` 投影）；刀 22 | 只读展示（多行截断） | Tab / `/plan` |
| subagents | `TSubagentInfo` 列表（VIEWS.md §3） | 只读（点击聚焦主区未来） | Tab / `/sub` |

- 子视图数据流：todo/plan/subagents 来自 runtime 快照投影（T1 后填；空态隐藏）。
  - todo（刀 22）：**显式优先**——最近一次 `todo` 工具调用（全量替换清单，
    items[{content, status}]，四态 pending/in_progress/completed/cancelled）
    解析为清单；从未调用过 → 回退未配对 tool_use 派生（进行中工具视图）。
    glyph 锚 grok minimal todo.rs：`□` 待办 · `▶` 进行中 · `✓` 完成 · `✗` 取消。
  - plan（刀 22）：`plan` 工具提交的最近计划全文（声明式，无批准 gate；
    approve/revise 循环属行为层待需求驱动）。
- slash 双路径以 `LAYOUT.md §5.2` 为主源（工作台激活时内嵌子视图区，否则覆盖 scrollback 底部）：
  本节“内嵌”指激活支；覆盖层保留给 SessionPicker 等全局模态 + 无容器时的 slash 回退支。

## 5. 布局影响（LAYOUT.md 增量）

- 底部区：`Composer` rect 语义升级为 `Workbench` rect（动态高）。
- `Workbench.Height = 输入行数 + 3（边框 2 + 状态行 1） + 1（切换条） + 子视图行数`，
  `Bottom = Workbench + Hint(1)`，`Scrollback = H − TopPad − Bottom`（实现 `layout.pas:260,263,318`，门测 `120×24+1行→WB=8`）；
  上界 `min(H div 3, kWorkbenchMaxH=12) − frames − tabbar − 1` 双重钳制；超出 → 子视图内部滚动（core list 自带）。
- short 档：子视图折叠（底部合并 1 行，无容器）；narrow 档：去边框单行输入（§2）。
- scrollback 高 = H − TopPad − WorkbenchH（随输入行增长实时压缩）。
- 门测扩展：布局不变量加入 Workbench 动态高（§10 S9 属性测试补场景）。

## 6. 与右栏分工

| 区域 | 角色 | 内容 |
|------|------|------|
| 右栏（wide） | **只读元信息** | Budget / Context / Tools（运行中概览） |
| 工作台（底部） | **全部交互** | 输入 / 命令 / todo / 子代理详情 |

- 子代理从右栏移入工作台子视图（右栏 Tools 保留运行中工具流；
  子代理**列表**归工作台）——VIEWS.md §3 位置修订。

## 7. 三仓对照与超越点

| 维度 | grok | opencode | codex | 我们 |
|------|------|----------|-------|------|
| 底部容器 | 无 | footer 组件 | `bottom_pane`（composer+status+footer+approvals 组合，view_stack 弹层） | **工作台**：容器 + 子视图切换条 + 内嵌 slash + todo/子代理 |
| 圆角 | 方角框 | — | 方角 | **Rounded 边框**（core 已备字形） |
| 配色 | 主题色板 | 主题变量 | ratatui 主题 | **明暗配比数值规范**（亮度差/对比度/焦点克制） |
| 多行输入 | 单行 | textarea | chat composer（多行） | core `IInputEditor`（undo/redo/选区）复用 |

超越点：
1. **子视图切换条容器**（composer/slash/todo/subagents 一处切换）——
   codex bottom_pane 无标签切换；opencode 分散在 footer/sidebar。
2. **明暗配比数值化**（≥6% L 差 / 7:1 / 4.5:1 / accent 克制）——
   三仓主题系统均无量化的层次规则。
3. **slash 内嵌工作台**（不遮消息）——三仓 slash/palette 均为浮层。
4. **圆角容器**：core 已备字形零成本；grok/codex 均为方角（视觉差异点）。

明确拒绝：codex `view_stack` 多层弹层栈（工作台内嵌 + 单层覆盖层够用）；
opencode 分散式插件侧栏（todo 归工作台，右栏只留只读）。

## 8. 切片

| 切片 | 内容 | 门测 |
|------|------|------|
| S19 工作台容器 | Workbench rect（LAYOUT 增量）+ Rounded 容器 + 配色层级（明暗配比断言）+ composer 迁 IInputEditor | 动态高/边框绘制/配色数值（亮度差/对比度）断言；多行输入（undo/选区/Shift+Enter） |
| S20 子视图 | slash 内嵌改造（LAYOUT.md §5.2 更新）+ todo 子视图 + subagents 子视图（VIEWS.md 位置修订）+ 切换条 | 切换/空态/内嵌 slash 不遮消息断言 ✅（test_session 20/20：Tab 循环、todo/subagents 空态+注入、slash 内嵌不遮消息/状态/输入/切换条） |

S19 依赖 S10（会话接入）+ core widget 能力；S20 依赖 S14（list 组件复用）与 S15 数据源。

## 9. 未决问题

1. 切换条在 narrow 档的呈现（去边框后如何提示子视图存在）——建议字符标签行。
2. todo 勾选交互（只读 vs 可勾选）——刀 22 落定「显式清单 + 只读展示」；
   勾选/批准等**交互语义**（todo 状态由 agent 侧工具更新，plan 批准循环）
   归行为层，待需求驱动。
3. `kWorkbenchMaxH` 具体值（建议 H div 3，上限 12 行）——实现时定。
