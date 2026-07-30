# session CONTRACT.md

> code888/session — 会话契约（Phase 0）  
> 决策 **D19 / D21**（[`../design-conventions.md`](../design-conventions.md)）。  
> 可选灵感：[`../reference-codebases.md`](../reference-codebases.md) §3.1（非依赖）。

## 1. 模块职责

维护消息轨、绑定关系、Budget 计数、快照接口，以及**会话持久化 / resume** 的域内契约（布局见 §6）。

运行时状态机在 `runtime`：**Turn 期间由 runtime 持有并调用本模块**（D21）。  
本模块拥有 Session **类型、Event 追加、落盘与 Load/List**；不直接 chdir、不操作 git。

## 2. 公开类型

```pascal
type Session = record
  id      : string
  messages : array of Message     // 历史追加为主；可由 events 重建
  context  : Context
  budget   : Budget
  permissions : Permissions
  events   : EventQueue
  state    : AgentState
  compact  : Compactor            // 压缩策略入口
end;

type SessionSnapshot = record
  // 只读快照，用于 TUI/UI
  id        : string
  messages  : array of Message
  budget    : Budget
  state     : AgentState
  root      : Path              // 逻辑根
end;
```

## 3. 不变量

1. 历史追加为主；压缩是显式 Meta 动作  
2. 一个 Session 至多绑定一个 active worktree  
3. 快照 `GetState()` 必须是 immutable  
4. Budget 必须支持取消时原子释放资源  
5. **持久化权威日志为 `events.jsonl`**（D7 / D19）；resume 以重放 Event 为主，Message 轨可派生  
6. **会话目录按 workspace 逻辑根分桶**，不按易变进程 cwd 分桶（D15 / D19）  
7. Cancel Agent ≠ 删除会话目录；归档/删除为显式操作（对齐 D16 精神）  
8. 任何层改动必须先读此 CONTRACT  

## 4. 错误契约

- `BudgetExhausted` 必须包含剩余 token 和工具数  
- `SessionOpFailed` 必须包含恢复建议  
- `SessionNotFound` / `SessionCorrupt`：resume 找不到或 JSONL 无法解析时，须可区分  

## 5. 开发契约

- 任何改动前必须先读此 CONTRACT  
- 补丁只能在现有模块里加字段/方法，绝不跨模块塞逻辑  
- 核心能力若在 nextpas.core 更合适，必须反哺  
- 改磁盘布局：同步 D19、`reference-codebases.md` §3.1.3、本 §6  

## 6. 持久化布局（D19 冻结）

### 6.1 家目录

| 项 | 值 |
|----|-----|
| 默认根 | `~/.code888/` |
| 覆盖 | 环境变量 `CODE888_HOME`（若设则替代 `~/.code888`） |
| 会话根 | `$CODE888_HOME/sessions/`（未设 env 时即 `~/.code888/sessions/`） |

**不**使用 `~/.grok` / `~/.codex` 写生产数据。

### 6.2 分桶与路径

```text
$CODE888_HOME/sessions/<workspace-key>/<session-id>/
  meta.json                 # 索引：标题、时间、模型、逻辑根、parent、计数
  events.jsonl              # ★ resume 权威：protocol Event 追加流
  messages.jsonl            # 可选缓存：派生 Message 轨（可重建则允许缺省）
  bindings.json             # worktree / 逻辑根绑定快照（服从 D14–D16）
  subagents/                # 可选：子会话目录（isolation 默认 none，D12）
  # 后相（未冻结文件名，禁止 Phase 0 当成必选）：
  #   plan.json, rewind_points.jsonl, signals.json, feedback.jsonl, …
```

| 段 | 含义 |
|----|------|
| `workspace-key` | 由 **Workspace 逻辑根** 稳定编码（路径规范化 + 百分号编码或短哈希；实现二选一须在实现期写死一种） |
| `session-id` | 新建会话唯一 id（建议 UUIDv7 或等价可排序 id） |

**对照**：

| | grok-build | codex | **code888（D19）** |
|--|------------|-------|---------------------|
| 家目录 | `~/.grok` | `~/.codex` | **`~/.code888` + `CODE888_HOME`** |
| 分桶 | encoded-cwd | 日期 YYYY/MM/DD | **workspace 逻辑根 key** |
| 形态 | 每会话一目录、多文件 | 单文件 rollout | **每会话一目录** |
| 权威日志 | `updates.jsonl` | 混合 RolloutItem | **`events.jsonl`（Event）** |

### 6.3 持久化 API 边界（语义，Phase 实现再落签名）

```pascal
// 语义契约（名称可在实现期微调，职责不可改）
procedure AppendEvent(session: Session; ev: Event);
function  LoadSession(workspaceKey, sessionId: string): Session;
function  ListSessions(workspaceKey: string): array of SessionMeta;
procedure SaveMeta(session: Session);
function  SnapshotOf(session: Session): SessionSnapshot;  // 不可变深快照，供 runtime.GetState
```

- **Append-only** 写 `events.jsonl`；禁止就地改写历史行（压缩以 Meta Event 表达，D7）  
- `LoadSession` / resume：读 `meta.json` + 重放 `events.jsonl`  
- 列表：扫 `meta.json`（或将来索引）；**不**把整段 jsonl 当列表主路径  
- 物理 IO **只**经 `nextpas.core.fs` + `nextpas.core.json`；**会话语义**留在 session 模块 
- **D21**：Surface 经 runtime 间接写 Session；禁止 Turn 中途旁路改 `messages`  

### 6.4 与 runtime 交界（D21）

| 动作 | 调用方 | session 职责 |
|------|--------|--------------|
| 新建/Load | Surface 或启动器 | 返回 `Session` 值/句柄 |
| Bind | runtime | （无强制 API；所有权在 runtime） |
| RunTurn 中 AppendEvent | runtime | 追加 Event + 内存一致 |
| GetState | runtime → SnapshotOf | 深快照 |
| Cancel | runtime | 记 Event + SaveMeta；**不**删目录 |

### 6.5 明确后移（非 D19 必选）

- rewind 文件快照、feedback、compaction_checkpoints 目录结构  
- state_db 类二级索引（可学 codex，等列表规模需要再加）  
- CLI 旗标语义已 **D23** 冻结（见 [`../cli/CONTRACT.md`](../cli/CONTRACT.md) §6）；本模块提供 Load/List/「最近」序（`meta.json` 更新时间）  
- 按**标题**模糊 resume（grok 能力）**后移**  

---

本文件作为 session 层稳定契约。后续所有模块契约都必须与此对齐。
