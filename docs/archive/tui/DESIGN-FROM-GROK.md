> **状态**：历史（曾对照 grok-build 的 UX 灵感附录，非 CONTRACT 替代件）· 现行设计见 `../../tui/DESIGN.md`。
>
# TUI 可选 UX 附录（曾对照 grok-build）

> **非依赖、非 CONTRACT 替代件。**  
> 实现底座 = **nextpas.core.tui**；agent 发令 = **runtime**（D27）。  
> 本文只整理 Scrollback / Composer / slash 等**交互灵感**；写代码不 `uses` grok。  
> 缺口 **反哺 core.tui**。契约权威：[CONTRACT.md](../../tui/CONTRACT.md)。

---

## 1. 目标与边界

| 目标 | 说明 |
|------|------|
| **产品心智** | 用户打开 TUI：scrollback + composer + slash + 会话恢复 + 流式对话（**CONTRACT §4 必达**） |
| **本附录角色** | 可选展开与历史对照；**冲突时以 CONTRACT + core 为准** |
| **不复制** | 不移植 Rust/ratatui；不引入外部仓业务类型 |
| **超越**（后相） | 见文末；Phase 6 先满足 CONTRACT 三区+slash，再谈增强 |

仍服从：

- **D21**：Agent 写路径只经 runtime  
- **D27**：呈现经 core.tui；通用能力反哺  
- **D19/D23**：会话目录与 `-c/-r/-s` / picker  
- **phase1.md**：P1 **不实现** TUI  

---

## 2. grok-build 结构速写（我们学什么）

### 2.1 仓库切分

| grok 模块 | 职责 | code888 对应 |
|-----------|------|----------------|
| `xai-grok-pager` | TUI 应用：事件环、dispatch、slash、会话 UI | `code888.tui`（应用 + 粘合） |
| `xai-grok-pager-render` | 主题、语法、终端、渲染原语 | **nextpas.core.tui**（+ 反哺） |
| `xai-grok-shell` | agent 后端、会话、工具 | `runtime` / `session` / `tools`… |
| `scrollback/` | 对话块、滚动、选中、折叠 | tui 内 **Scrollback** 子系统（视图模型） |
| `slash/` | 命令注册、别名、fuzzy、Builtin vs Agent | tui **SlashRegistry** |
| `input/` | 行编辑、快捷键归一 | core.tui Input/InputEditor + tui 键位表 |
| `app/dispatch` | **Action → 同步状态 + Effect 列表**（可单测、无 IO） | tui **Dispatch**（同不变量） |
| `app/effects` | Effect → 异步任务 | tui 调 runtime / session API |
| `app/event_loop` | select! 事件泵 | `RunTui` 主循环（core.tui App） |

### 2.2 屏幕分区（灵感）

```text
┌─────────────────────────────────────────────┐
│  optional: sticky turn header / title       │  ← grok sticky
├─────────────────────────────────────────────┤
│                                             │
│  SCROLLBACK（对话流，可滚动/选中/折叠）        │  ← 主视口
│   · UserPrompt 块                           │
│   · AgentMessage 块（markdown/代码）         │
│   · Thinking 块（可折叠）                    │
│   · ToolCall 块                             │
│   · System / 错误 / 进度                     │
│                                             │
├─────────────────────────────────────────────┤
│  STATUS（model / state / budget / root）    │  ← 状态栏
├─────────────────────────────────────────────┤
│  COMPOSER（多行输入 / slash 菜单 / @ 补全）   │  ← 底部
└─────────────────────────────────────────────┘
```

code888 Phase 6 **必须**具备这三带：**Scrollback · Status · Composer**。  
Welcome / home 屏、dashboard 等可后移，但 `/home` 语义可保留为「回欢迎/清会话 UI」。

### 2.3 数据流（Action/Effect 灵感）

```text
终端事件 (key/mouse/resize)
    → 归一化 InputEvent
    → Dispatch(Action)     // 纯同步：改 UI state，产出 Effects
    → 执行 Effects         // 仅此处碰 runtime/session/fs 列表
    → 若 Snapshot 变 → 投影为 Scrollback 条目 → core.tui 绘制
```

**Dispatch 不变量（code888 采纳）：**

- Dispatch **不**直接 IO / 网络 / 终端  
- 异步与 agent 调用是 **Effect**，可测、可假 

**code888 映射：**

| Effect 类 | 落地 |
|-----------|------|
| `RunTurn(text\|message)` | `runtime.RunTurnText/Message` |
| `CancelTurn` | `runtime.Cancel` |
| `LoadSession(id)` | session.Load + runtime.BindSession |
| `ListSessions` | session.ListSessions → 填充 picker |
| `SaveMeta` / 刷新 | session（若已落盘） |
| `Quit` | 退出 RunTui，恢复终端 |

### 2.4 Scrollback 块类型

| grok 块 | code888 投影源 | 备注 |
|---------|----------------|------|
| UserPrompt | role=user Message | |
| AgentMessage | role=assistant text/image Parts | Markdown + 代码 |
| Thinking | thinking Part | 默认可折叠 |
| ToolCall / ToolResult | tool_use / tool_result | 卡片式，不执行工具 |
| System / error | Event 或 runtime 错误 | |

实现：`ScrollbackEntry` = 稳定 id + 块类型 + 折叠/原始 md 开关 + 布局缓存。  
**大列表** → core `TVirtualList` / `TScrollView`（见 core-tui-gap）。

### 2.5 Slash

**双来源（学 grok Builtin vs Acp）：**

| 来源 | 例 | 处理 |
|------|-----|------|
| **TuiBuiltin** | `/quit` `/help` `/theme` `/vim-mode`（后） | tui 本地 Effect |
| **AgentBuiltin** | `/compact` `/model`（后） `/new` 清会话 | runtime/session Effect |
| **动态**（后移） | skills / MCP 广告命令 | 注册表可扩展，P6 可不做 |

**Phase 6 必达 slash 集（与 CONTRACT 对齐；砍掉计费/游戏等专有项）：**

| 命令 | 别名 | 语义 |
|------|------|------|
| `/help` | | 列出命令 |
| `/new` | `/clear` | 新会话（Bind 新 id；对齐 D23 默认新建） |
| `/resume` | | **打开会话 picker**（D27） |
| `/continue` | | 最近会话（D23 `-c` 语义） |
| `/quit` | `/exit` | 退出 TUI |
| `/cancel` | | runtime.Cancel |
| `/compact` | | session Meta 压缩（若未实现则明确「未实现」提示，不崩溃） |
| `/status` | `/session-info` `/info` | 展示 id/state/budget/root |
| `/copy` | | 复制最近 assistant 文本（系统剪贴板经 core 若有） |
| `/export` | | 导出对话（后可文件；最小可先剪贴板/stdout） |
| `/rename` | `/title` | 改 meta 标题 |
| `/home` | `/welcome` | 回欢迎/空会话 UI（可选实现） |

**交互：** 输入 `/` → fuzzy 菜单 → 选中执行；`takes_args` 的命令进入参数模式。  
实现：core `TCommandPalette` 可作菜单壳；匹配逻辑可先简单前缀，再 fuzzy。

### 2.6 快捷键（Phase 6 最小）

| 键 | 动作 | grok 对应 |
|----|------|-----------|
| Enter | 发送（单行或提交） | Enter |
| Shift+Enter / Alt+Enter | 换行 | 同 |
| Ctrl+C / Esc | Cancel | 同 |
| Ctrl+D / Ctrl+Q | 退出（可确认） | 同 |
| PageUp/Down | scrollback 翻页 | 同 |
| Up/Down（scroll 焦点） | 选条目 | simple mode |
| Ctrl+R | 历史（可后移） | 同 |
| Tab | 焦点 composer / 补全 | 简化 |

**Vim mode**（`j/k` 等）：**Phase 6.x 可选**，配置项预留，不挡 P6 MVP。

### 2.7 会话恢复 UI（/resume + sessions）

- Picker 数据：`ListSessions(workspace-key)` + `meta.json` 字段（标题、更新时间、模型）  
- 行为：选中 → Load + Bind（D19/D21/D23）  
- 空列表：明确空态  
- 与 cli `-r/-c/-s` **同一套 session API**，禁止 TUI 自扫盘  

### 2.8 渲染分层（对照用）

| 层 | 灵感侧（可选） | code888 |
|----|----------------|---------|
| 终端/缓冲/样式/语法 | （外部 pager-render 类） | **core.tui** |
| 块排版、选区、sticky | scrollback 类 | tui.scrollback（视图） |
| 业务 dispatch | Action/Effect 类 | tui.dispatch |
| Agent | 外部 shell 类 | **runtime**（不进 tui 内核） |

流式：只消费 Snapshot/事件增量，**不**解析 SSE（D27/D28）。

---

## 3. code888 模块内建议布局（实现期）

```text
code888.tui.*
  app          — RunTui 主循环、ScreenMode（Session / Picker / Welcome）
  dispatch     — Action → UIState + Effects（纯同步）
  effects      — 执行 Effects → runtime/session
  scrollback   — Entry/Block 投影与滚动状态
  composer     — 输入绑定 InputEditor、slash 触发
  slash        — Registry + triggers + 必达命令表
  status       — 状态栏投影
  theme        — 薄包装 core theme / ChatTheme
  project      — Snapshot → ScrollbackEntry[] （唯一 agent 感知投影）
```

**禁止** tui unit `uses` workspace/git/provider.http。

---

## 4. 与 core.tui 的控件配方（落地时）

| UI 区 | 推荐 core 控件 | 来源 gap |
|-------|----------------|----------|
| 主循环 | `TApp` + ext | core-tui-gap |
| 消息区 | `TScrollView` / `TVirtualList` + Paragraph/Markdown | full/ext |
| 代码 | Markdown fenced + `syntax` Highlighter | 反哺 T1 |
| Composer | `TInputEditor`（多行）/ `TInput`（MVP） | full/core |
| Slash 菜单 | `TCommandPalette` 或 List+Modal | full |
| Picker | List/VirtualList + Modal/Dialog | ext/full |
| Status | `TStatusBar` | full |
| 分栏（后） | `TSplitPane` | ext |

默认 **`uses nextpas.core.tui.ext`**，按需 full。

---

## 5. Phase 切分（避免一次做满）

| 阶段 | 交付 | 产品意图 |
|------|------|----------|
| **P6a（建议先做）** | 三区布局 + 单行/多行发送 + 流式刷新 + `/help` `/cancel` `/quit` `/status` | 能对话的壳 |
| **P6b** | 完整 slash 表 + `/resume` picker + `/new` | 会话产品 |
| **P6c** | 折叠 thinking/tool、选区复制、sticky、简单 mode 导航 | scrollback 质感 |
| **P6d+** | Vim mode、@ 文件引用、外部编辑器、diff 视图 | 增强 |

**D27 契约仍写「完整 slash + picker」** 为 Phase 6 **目标**；实现可用 P6a→P6b 关门，与 phase1「窄 DoD」同哲学。  
若需把 P6a 写成正式 DoD，另开 `plans/phase6.md`。

---

## 6. 明确不从 grok 照搬（第一期）

| grok 能力 | code888 态度 |
|-----------|----------------|
| 计费 / upsell / CTA | 不做 |
| gboom 小游戏 / 额外键盘层 | 不做 |
| Leader cluster / 多 pager 进程 | 不做（多 Session 见 server D24） |
| 完整 ACP 客户端复杂度 | server 另路径；TUI 可后接 |
| 外置 skills 进 slash | 后移 |
| ratatui / crossterm | 用 core.tui |
| 与 shell 进程缠绕的权限 UI 全套 | 最小确认后移 |

---

## 7. 超越路线图（后相，不挡 P6）

在 **CONTRACT 三区 + slash 可用之后** 再做增强，避免骨架未稳就「创新」：

| 方向 | 说明 | 依赖 |
|------|-----------|------|
| **逻辑根 / worktree 状态真源** | 更深集成 D15/D26，UI 不骗 cwd | workspace |
| **events.jsonl 为权威回放** | 与 D19 一致，resume 不丢 Event | session |
| **core.tui 性能反哺** | 虚拟列表 stick、代码围栏高亮一站式 | 反哺 T1/T2 |
| **PermissionClass 可视化** | 比工具名更干净的权限 UX | D6/D25 |
| **多 Session 与 LSP 池一致** | D24 sessionId 与 TUI picker 统一 | server |
| **可测 Dispatch 占比** | 扩大单测覆盖 | — |
| **更少历史包袱** | 无 ratatui 双栈、无多年兼容分支 | 绿色田 |

口号：**CONTRACT first，core.tui 性能；再谈增强。**

---

## 8. 验收对照（设计层）

设计完成（本文 + CONTRACT）当且仅当：

- [x] 三区布局写入 CONTRACT  
- [x] Action/Effect/Dispatch 不变量写明  
- [x] Scrollback 块类型对齐 Part  
- [x] Slash 双来源 + 必达表  
- [x] Picker = session API  
- [x] 控件映射到 core.tui  
- [x] 超越项单列后相  
- [ ] 实现：见 Phase 6 / phase6.md（未写）

---

## 9. 相关文档

| 文档 | 用途 |
|------|------|
| [CONTRACT.md](../../tui/CONTRACT.md) | D27 硬约束 |
| [ARCHITECTURE.md](../../tui/ARCHITECTURE.md) | 模块位置 |
| [README.md](../../tui/README.md) | 导航 |
| [tests/focused-gate.md](../../tui/tests/focused-gate.md) | TC-D27-* |
| [../plans/core-tui-gap.md](../../plans/core-tui-gap.md) | core 控件对照 |
| [../plans/phase1.md](../../archive/plans/phase1.md) | P1 不做 TUI |
| [../reference-codebases.md](../../reference-codebases.md) | grok/codex 索引 |
| grok `xai-grok-pager` user-guide 03/04/17 | 交互与会话 |
| grok `app/mod.rs` 注释、`dispatch/`、`scrollback/`、`slash/` | 架构 |

---

**维护：** grok 大改交互时，更新 §2 对照表；code888 实现偏离时，先改本文再改代码。  
**超越**只通过 §7 清单推进，并尽量反哺 core.tui，而不是加厚 code888 私有引擎。
