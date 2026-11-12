# TUI 视图系统设计（M13 · VIEWS）

> 状态：活跃（设计 v1，2026-08-09）· 布局见 `LAYOUT.md`（本文件是其内容层：面板与块渲染）
> 关联：LAYOUT.md §3（区域 rect）· CONTRACT §4 · S4 块模型（`code888.tui.scrollback`）
> 审查：[`../archive/tui/LAYOUT-REVIEW.md`](../archive/tui/LAYOUT-REVIEW.md)（三审覆盖本文件）

## 0. 设计目标

1. **块渲染模块化**：每种块（thinking/工具/diff/写文件/改文件/读文件…）是独立
   渲染器，注册即用——新增块类型零改动渲染管线。
2. **面板灵活**：区域固定（主区/右栏/底部/覆盖层），面板视图可插拔（编译期
   注册）；新增面板 = 注册一个视图，不动布局引擎。
3. **渲染高效**：所有块渲染器输出**标准行流**（`TScrollbackViewLine`），由
   既有 S5 增量 diff 引擎统一消费——块类型不感知 diff，diff 不感知块类型。
4. **子代理可观测**：子代理列表面板展示运行中/已完成子代理（名称/状态/进度）。
5. **一切纯函数可单测**：渲染器 = 块数据 → 行流；面板 = 数据 → 视图行。

## 1. 区域-面板模型

```
┌───────────────────────────────────────────┐
│ 主区（ScrollbackView）                     │
│   └ 块渲染器注册表按块分发                  │
├──────────────┬────────────────────────────┤
│ 底部          │ 右栏（wide；面板栈）        │
│ Status       │  Budget / Context / Tools  │
│ Composer     │  / Subagents               │
├──────────────┴────────────────────────────┤
│ 覆盖层（临时视图，渲染覆盖主区底部）        │
│  SlashMenu · SessionPicker · Confirm(未来) │
└───────────────────────────────────────────┘
```

### 1.1 原则

- **区域固定**：主区/右栏/底部/覆盖层（来自 LAYOUT.md rect 集；CONTRACT 三区不变）。
- **面板可插拔**：面板 = (数据模型, 渲染器, 可选交互)；注册到区域；
  空数据面板自动隐藏（LAYOUT.md §4.2）。
- **覆盖层 = 临时视图**：渲染时覆盖、关闭恢复（slash 菜单已按此设计；
  tmSessionPicker 对齐同一机制）；覆盖层持有者打开时独占输入。
- 布局引擎产出 rect，面板渲染器消费 rect——两者通过 rect 解耦。

## 2. 块渲染器体系（模块化核心）

### 2.1 协议与注册表

```pascal
{ 块渲染器：块数据 → 渲染行流（纯函数，无 IO、无状态） }
TBlockRenderProc = function(const AB: TScrollbackBlock;
  const ATheme: TTuiTheme; var ALines: array of TScrollbackViewLine): Integer;

{ 注册表：按 (Kind, SubKind) 分发；SubKind = '' 匹配该 Kind 任意块 }
procedure RegisterBlockRenderer(AKind: TScrollbackKind;
  const ASubKind: string; ARenderer: TBlockRenderProc);
```

- 分发：`块 → (Kind, Title/特征) → 渲染器`；未命中 → 内置默认（text）。
- 渲染器只写 `BlockIndex + Text` 行流；样式经主题（行级样式在 S5 渲染时
  按行特征选择——diff 行染色等由渲染器标记行特征）。
- 行流之上：折叠（§5.1 阈值）、sticky headers（§5.3）**对任意块类型通用**
  ——作用于行流，不感知渲染器。

### 2.2 内置渲染器

| 渲染器 | 触发（Kind + 特征） | 视觉规范 | 折叠 |
|--------|---------------------|----------|------|
| text | sbAgent / sbUser | 现状（§5 表） | — |
| thinking | sbAgent + IsThink 标记（K68：纯思考块；混文本块恒展开） | `···` 首行 Dim；内容弱化；折叠摘要 `… Thought for X.Xs（Enter 展开）`（grok collapsed 头锚；时长缺测回退 `… Thought`）。**`··· ` 的 4 显示列计入首段换行预算**（R-B29：`ScrollbackFirstPrefixW` 单源，布局行数与 viewport 切片同源扣减；续段选区用段内行首列） | >2 行 |
| tool | sbToolCall/sbToolResult（默认工具） | `▶ name` 头 Dim；结果 Soft | >8 行/组 |
| diff | sbToolResult + 内容含 diff 标记 | `-` 行 DiffDel 色、`+` 行 DiffAdd 色、`@@` 行 DiffInfo；头 `▶ diff` | >8 行 |

> 收敛注：`file_write/file_edit/file_read` 三渲染器已删除（与 `CONTRACT.md §10` 非 COMPAT 零检出对齐），文件类统一走 tool 通用渲染器。

### 2.3 SubKind 判定（模型侧，S4 增量）

- 投影时从工具名推断 SubKind 写进 `TScrollbackBlock.Title`
  （Title 字段已存在）：`write→file_write`、`edit→file_edit`、
  `read→file_read`、其他→''（tool 通用）。
  兼容注：该三值仅旧构造兼容（渲染统一走 tool 通用渲染器，不建独立渲染器，
  与 §2.2 收敛注 + `CONTRACT.md §10` 非 COMPAT 零检出对齐）。
- diff 判定在**渲染器分发**（内容特征，不进模型）：
  结果行 `---`/`+++`/`@@` 前缀占比 ≥ 1 行且工具为 bash/git 类 → diff 渲染器。
- 思考判定：part 类型（pkThinking，协议已有）→ 块 IsThink 标记
  （K68：折叠/装饰判定权威——Title 自 K67 起承载粗体头提取结果，
  字面 'thinking' 仅渲染分发层旧构造兼容）；块内并入 pkText 即置回
  False（**折叠不吞正文**——混文本块恒展开）；流式尾块 = 直播区豁免
  折叠。时长：TPart.DurationMs（K68 协议字段，runtime 实时测量首段
  思考窗口墙钟，0=未知不显示）。（保持 sbAgent kind，LAYOUT.md P0-1
  决策不变）。

### 2.4 自定义块（扩展路径）

```pascal
{ 用户/未来内置新增块：注册渲染器 + 可选 subkind 映射 }
RegisterBlockRenderer(sbToolResult, 'linter', @RenderLinterBlock);
```

- 无需改模型枚举、无需改渲染管线、无需改 diff 引擎。
- 折叠/粘性头/主题自动生效（行流协议统一）。

### 2.5 超越点（对照 codex Renderable trait）

- codex `Renderable`（render/desired_height/cursor_pos）是**布局单元**抽象，
  耦合「测量-放置-绘制」时序；我们是**块→行流**纯函数 + 注册表，
  无测量时序，diff 引擎统一消费——聊天场景更贴，且可单测。

## 3. 子代理列表面板（SubagentsPanel）

### 3.1 数据模型

```pascal
TSubagentStatus = (ssRunning, ssDone, ssFailed);
TSubagentInfo = record
  Id: string;        { subagent-<n> }
  Name: string;      { 任务摘要（首行截断） }
  Status: TSubagentStatus;
  TokensUsed: Int64;
  StartedAt: Double; { 秒；相对时钟 }
end;
```

- 数据源：runtime 快照的 subagent 事件流（**T1 真终端集成后填充**；
  S11 先空态/静态注入用于门测）。
- 容量：最多显示 8 条（超出滚动；环形缓冲 32）。
- P2-7 后台归并：`TuiSubagentsMergeJobs`（`job:` 回注 tool_result 配
  `background:true` 的 run_agent 调用；配对行状态跟终态走 + 名称 ` (bg)`
  溯源；前景项同名 Id 永不误配；未配对/空回注即原样。见 §3.4）。

### 3.2 渲染规范

```
┌─ Subagents ─────────────────┐
│ ● agent-fix-build  42s      │  ●=running(green) ○=done(dim) ✗=failed(Err)
│ ○ agent-search-api 1m 3s    │
│ ✗ agent-tests     12s       │
└─────────────────────────────┘
```

- 每行：状态点 + 名称（截断）+ 耗时；运行中显示动态耗时（OnTick 刷新）。
- 右栏第 4 面板（栈顶，Tools 之下）；空数据隐藏。

### 3.3 交互（最小）

- 只读（无焦点）；点击选中 → 主区滚动到对应子代理块（未来，Enter 展开其
  上下文块）。当前版本：无交互（数据展示）。

## 4. 覆盖层（临时视图）

| 视图 | 触发 | 渲染 | 关闭 |
|------|------|------|------|
| SlashMenu | 输入 `/` | scrollback 底部 2 行弹出层（LAYOUT.md §5.2） | Esc/Enter |
| SessionPicker | tmSessionPicker（已有）/`/resume` | 主区覆盖列表（会话名/meta） | Esc/选中 |
| Confirm（未来） | 破坏性操作 | 覆盖层 | 确认/取消 |

- 共同机制：持有者打开时独占输入；composer 输入保留（LAYOUT.md §5.2）；
  关闭恢复下层视图。
- tmSessionPicker 当前在 TTuiMode 已占位（app.pas:59）——本设计将其
  对齐覆盖层机制（S14 统一）。

## 5. 数据流与填充点

```
runtime 快照 ──→ 面板数据（纯投影）
                    ├─ Budget/Context ← TTuiStatusInfo（已有，LAYOUT.md §4.3）
                    ├─ Tools ← 工具事件流（T1 后）
                    └─ Subagents ← 子代理事件流（T1 后）
scrollback 块 ──→ 块渲染器（注册表分发）──→ 行流 ──→ S5 增量 diff ──→ buffer
```

- S11 前：Budget/Context 有真实数据；Tools/Subagents 空态（隐藏）。
- 投影函数纯：快照 → 面板数据记录，可单测。

## 6. 门测与切片

| 切片 | 内容 | 门测 |
|------|------|------|
| S14 块渲染器体系 | 注册表 + 内置渲染器（text/tool/diff/thinking）+ SubKind 投影（S4 增量，`file_write/file_edit/file_read` 三值仅旧构造兼容，渲染走 tool 通用）+ 覆盖层统一机制（slash/picker） | 每渲染器行流断言（样式标记/折叠/空块）；注册表分发（未命中→默认）；diff 特征识别 |
| S15 子代理面板 | TSubagentInfo 投影 + SubagentsPanel 渲染 + 空态隐藏 | 面板行流/状态点/截断/空态断言 |
| P2-7 后台归并 | `TuiSubagentsMergeJobs` 纯归并（`job:` 回注配后台调用） | `test_session` 归并 1 项（配对 done/失败 failed/前景不动/坏串不动/空表不动/原数组不动） |

切片独立绿门；S14 依赖 S12（折叠通用化作用于行流）与 S10（会话接入）；
S15 依赖 S11（右栏面板栈）。

## 7. 三仓对照与超越点

| 维度 | grok | opencode | codex | 我们 |
|------|------|----------|-------|------|
| 块渲染 | block + 渲染配置 | 组件按消息类型渲染 | Renderable trait（测量-放置-绘制） | **块→行流注册表**（纯函数、无测量时序） |
| 面板 | 无侧栏 | feature-plugin 插件侧栏 | bottom_pane view_stack | 区域固定 + 面板编译期注册（不搞运行时插件） |
| 子代理 | — | subagent dialog/timeline | 线程/代理状态 | SubagentsPanel（右栏栈第 4 位） |

超越点：
1. **块渲染 = 纯函数行流注册表**——codex trait 耦合时序、opencode 耦合组件树、
   grok 无注册概念；我们新增块 = 注册一个函数。
2. **diff/文件类块由渲染器特征识别**（不进模型）——模型保持纯数据，
   视觉语义全部在渲染层，可替换。
3. **折叠/粘性头/主题对任意块通用**（行流协议统一）——codex 每块自渲染。

明确拒绝：opencode 运行时插件侧栏（同 LAYOUT.md §11.3）。

## 8. 未决问题

1. diff 特征识别阈值：结果行含 ≥1 行 `---/+++/@@` 前缀即判 diff，
   还是要求占比（如 ≥30%）——实现时定（倾向后者，避免误判）。
2. SubagentsPanel 点击跳转主区：T1 后按 runtime 关联信息定。
3. 自定义块渲染器的用户 API 形态：注册函数 vs 类继承——实现时定
   （倾向函数注册，最小）。
