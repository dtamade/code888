# session/README.md

> **状态**：M2 DONE · 门测 `make test-session` · 权威 [`CONTRACT`](./CONTRACT.md) · 进度 [`../plans/ROADMAP.md`](../plans/ROADMAP.md) §1.3
> code888/session — 会话导航（Phase 0）

## 1. 模块职责

session 是 code888 的**会话管理核心**，位于五平面第 3 层（Session · Hooks · Tools · Workspace 一带）。它维护一轮（或多轮）对话的**可变真相源**，并向 Surface / runtime 提供**只读快照**。

```
Surfaces (cli / tui / server)
    ↓
Runtime  (状态机：RunTurn / Cancel / SnapshotOf)
    ↓
★ session（消息轨 · Budget · 绑定 · 事件队列 · 快照）
    ↓ 类型
Protocol
    ↓ 绑定
Workspace (worktree 生命周期；session 不持有物理树)
```

**核心职责**：

- **消息轨维护**：历史以追加为主；压缩是显式 Meta 动作
- **Budget 计数**：token 与工具调用次数；取消时原子释放
- **绑定关系**：Session ↔ active worktree **至多一对一**；只记逻辑根
- **快照接口**：`SnapshotOf()` → immutable `SessionSnapshot`（供 TUI/UI）
- **事件队列**：`EventQueue` 向 runtime / hooks 提供有序事实流
- **压缩入口**：`Compactor`；压缩保留 Meta，不静默篡改审计语义

**明确不负责**：

- 不直接 chdir、不操作 git、不管理 worktree 物理路径
- 不实现 agent 状态机推进（属 runtime）
- 不调用 provider、不执行 tools
- 不解析 CLI argv、不画 TUI

## 2. 核心概念

### 2.1 Session

完整可变状态容器：

| 字段 | 说明 |
|------|------|
| `id` | 会话唯一标识 |
| `messages` | 消息历史（追加为主） |
| `context` | 当前上下文 |
| `budget` | Budget 计数器 |
| `permissions` | 权限集合 |
| `events` | 事件队列 |
| `state` | 与 runtime 对齐的 `AgentState` 镜像/协同字段 |
| `compact` | 压缩策略入口 |

### 2.2 SessionSnapshot

面向 TUI/UI 的**只读快照**：

| 字段 | 说明 |
|------|------|
| `id` | 会话标识 |
| `messages` | 消息副本（不可变语义） |
| `budget` | 预算快照 |
| `state` | 当前 AgentState |
| `root` | **逻辑根** Path，非物理 worktree 路径 |

不变量：`SnapshotOf()` 必须 immutable；与后续 Session 变更隔离。

### 2.3 Budget

资源计量：

- `remainingTokens` / `remainingToolCalls`
- 扣减与取消释放必须原子
- `BudgetExhausted` **必须**携带剩余 token 与工具数

### 2.4 绑定关系

- 一个 Session **至多**一个 active worktree
- Session 只维护绑定与逻辑根；物理树归 workspace
- 解绑 → 会话可进入 Suspended（见 ARCHITECTURE 生命周期）

### 2.5 EventQueue

- FIFO；不丢不重排
- 事件只携带事实（MessageAppended / BudgetExhausted / ToolCompleted …）
- 不携带可执行业务闭包

### 2.6 Compactor

- 压缩必须显式触发（Meta）
- 保留 `CompactMeta`；原消息标记而非无审计删除

## 3. 公开入口（+ 类型速查）

### 3.1 导航级入口（实现阶段 API 形状）

| 入口 | 说明 |
|------|------|
| `TSession.Create(AId, ARoot)` | 创建会话，messages 空，合理初始 state |
| `session.SnapshotOf(StateName)`（runtime 侧旧名 `GetState()`；session 域唯一入口） | 返回 immutable `SessionSnapshot` |
| `session.RecordMessage(msg, source)`（= `AppendMessage(msg)` + `message_appended` 事件；非别名） | 追加消息；历史不原地改写 |
| `session.AppendEvent(ev)` | 追加事件；锁内入队 + 锁外刷盘 |
| `session.BindWorktree(id)` | 一对一绑定；更新逻辑根 |
| `session.UnbindWorktree()` | 解绑；可 Suspended |
| `session.Compact()` | 显式压缩 Meta 路径 |
| Budget 扣减 / `AtomicRelease` | 与取消路径配合 |
| `session.GetEvent(Index)` / `EventCount`（历史别名 `EventQueue Read`） | 有序事实 |

> 运行时对外常用的 `SnapshotOf()` 也出现在 runtime CONTRACT；runtime 委托 session 生成快照（runtime 侧旧名 `GetState()`；session 域唯一入口为 `SnapshotOf`）。

### 3.2 公开类型速查

```pascal
type TSession = class              // 实现为 class（与 code888.session.core.pas:111 对齐；早期文档笔误为 record）
  id          : string
  messages    : array of Message     // 历史追加为主
  context     : Context
  budget      : Budget
  permissions : Permissions
  events      : EventQueue
  state       : AgentState
  compact     : Compactor            // 压缩策略入口
end;

type SessionSnapshot = record
  id       : string
  messages : array of Message
  budget   : Budget
  state    : AgentState
  root     : Path                    // 逻辑根
end;
```

### 3.3 错误契约速查

| 错误 | 必须包含 |
|------|----------|
| `BudgetExhausted` | 剩余 token、剩余工具数 |
| `SessionOpFailed` | 恢复建议 |

完整不变量与开发契约见 **[CONTRACT.md](CONTRACT.md)**。数据流与状态机见 **[ARCHITECTURE.md](ARCHITECTURE.md)**。

### 3.4 完整历史页（R33 前置能力）

`OpenSessionHistoryReader` 面向需要超过内存 2000 条消息窗的只读调用方。reader 打开时固定 `events.jsonl` 的字节前缀，按同一 compact/rollback reducer 生成完整存活 transcript；`ReadPage` 再按消息数和 payload 源字节预算解码。每页上限为 256 条和 4 MiB，cursor 只属于对应 reader，失败不会推进 cursor。ACP `session/load` 已在 R36 借用同一 reader 两遍读取：全部页面预检成功后逐批重物化发送；reader存活期覆盖计划与发送，预算分层/响应边界见 [`../ide/ACP.md`](../ide/ACP.md)。新建空会话尚无 WAL 时，meta 中两个显式整数计数均为 0 才能读出空页；缺失/损坏 meta 或非空会话丢失 WAL 会失败。读取保持零写盘，既有配置和存储格式可直接使用。

复用归属：session facade 导出 `TSessionHistoryMessageList`、`kSessionHistoryMaxPageMessages` 和 `kSessionHistoryMaxPageBytes`；调用方使用这些同源页类型/常量，并持有 reader 至全部页面消费完成。新增显示端可复用此入口，ACP 的全量预检和 wire 投影归 ACP 模块。

## 4. 典型用法

### 4.1 创建与追加

```pascal
var s := TSession.Create('chat-001', '/proj/a');
s.RecordMessage(userMsg, 'demo');
s.RecordMessage(assistantMsg, 'demo');
// messages 只增不改；压缩另走 Compact
```

### 4.2 只读快照供 TUI

```pascal
var snapshot: TSessionSnapshot;
snapshot := s.SnapshotOf('');
// 允许：TUI.RenderSnapshot(snapshot)
// 禁止：通过 snapshot 写回 s.messages
RenderSnapshot(snapshot);
```

### 4.3 绑定 worktree

```pascal
s.BindWorktree('wt-main');
// snapshot.root 反映逻辑根
// 物理路径与 cwd 仍由 workspace 拥有（D15）

s.UnbindWorktree();
// 生命周期上可 Suspended；可再次 Bind 恢复
```

### 4.4 Budget 与取消

```pascal
if not Budget.TryReserve(s.budget, needTokens) then
  raise BudgetExhausted.Create(s.budget.remainingTokens,
                               s.budget.remainingToolCalls);

// 用户取消 / runtime.Cancel：
Budget.AtomicRelease(s.budget);  // 原子释放预留
```

### 4.5 显式压缩

```pascal
// 不可静默压缩；须 Meta + 可观测
s.Compact();  // 生成 CompactMeta，标记范围，保留可审计性
```

### 4.6 事件队列

```pascal
s.events.Enqueue(MakeEvent('MessageAppended', source, ts));
ev := s.events.Read();  // FIFO
// hooks / runtime 消费事实，自行决定策略
```

## 5. 依赖与边界

### 5.1 允许依赖

| 邻模块 | 说明 |
|--------|------|
| `protocol` | `Message` / `Part` / `Event` / 相关类型 |
| `workspace` | **仅绑定关系**（Bind/Unbind、逻辑根），不 chdir/git 细节下沉到 session 实现乱调 |

### 5.2 禁止

| 禁止项 | 说明 |
|--------|------|
| 直接文件系统/git 业务 | 物理树与 cwd 属 workspace |
| 直接 tools / provider | 经 runtime |
| 被 protocol 反向依赖 | 依赖只朝内 |
| 快照可变写回 | SnapshotOf 必须 immutable |

### 5.3 邻模块交互一览

| 邻模块 | 方向 | 协议 | 说明 |
|--------|------|------|------|
| runtime | 上层 | AppendMessage / GetState / Budget / Events | 推进会话的主调用方 |
| tools | 上层查询 | Permissions | 执行前问权限集 |
| hooks | 双向事件 | EventQueue | 钩子写入/消费事实 |
| tui / server | 只读 | Snapshot | 渲染与推送 |
| protocol | 下层类型 | Message 等 | 纯数据 |
| workspace | 绑定 | BindWorktree | 一对一 |

### 5.4 依赖方向

```
runtime / tools / hooks / tui
        ↓
     session
     ↙    ↘
protocol   workspace（仅 bind）
```

module-registry：session 公开 facade；实现依赖以 protocol 为主，绑定触达 workspace。

## 6. 相关文档

| 文档 | 用途 |
|------|------|
| [CONTRACT.md](CONTRACT.md) | 类型、不变量、错误契约（改代码前必读） |
| [ARCHITECTURE.md](ARCHITECTURE.md) | 位置、数据流、时序、生命周期、邻接、不变量分组 |
| [tests/focused-gate.md](tests/focused-gate.md) | 编译/功能/边界/错误/不变量/依赖门测 |
| [../protocol/README.md](../protocol/README.md) | Message / Part / Budget 字段语义 |
| [../runtime/CONTRACT.md](../runtime/CONTRACT.md) | RunTurn / GetState / Cancel |
| [../tui/README.md](../tui/README.md) | 快照渲染消费方 |
| [../workspace/](../workspace/) | worktree 绑定与逻辑根 |
| [../design-conventions.md](../design-conventions.md) | D1/D7/D15/D16；文档契约 §6.1 外部参考 |
| [../reference-codebases.md](../reference-codebases.md) | 可选：会话文件 UX 灵感（**D19 已冻结**；非必读） |
| [../module-registry.md](../module-registry.md) | owner 与允许依赖 |
| [../architecture/overview.md](../architecture/overview.md) | 五平面总图 |

### 6.1 开发指南

1. 改动前读 `CONTRACT.md`；只在 session 内加字段/方法
2. 持久化以 **D19 / CONTRACT §6** 为准；可选灵感见 [`../reference-codebases.md`](../reference-codebases.md) §3.1（冲突扔掉灵感）
3. 不把 runtime 状态机塞进 session；通用队列/快照工具可评估反哺 core
4. 新增事件须带时间戳与来源（D7）；P0 gate 通过后再扩 Phase
5. 实现时 `AppendEvent` / `LoadSession` 对齐 `events.jsonl`  
6. Phase：0 文档 → 1+ 与 runtime 空转联调 → 落盘实现 → 6 TUI 深消费 Snapshot

---

本文件作为 session 层导航。后续所有模块契约都必须与此对齐。
