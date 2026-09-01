# workspace/restore ARCHITECTURE.md

> code888/workspace/restore — 恢复装配架构（M7×D19）

## 1. 模块位置

```
session (Root/BoundWorktreeId) ──┐
worktree.store (Find只读) ───────┼─► ★ restore ──► TWorkspace (Attach+Bind)
git/OpenRepository 适配 ──────────┘         │
                                           ▼
                                   WorkspaceEvent / Snapshot
                                           │
                                    nextpas.core.git
```

`workspace/restore` 是 workspace 域 L3 子模块，**只读装配层**：

- **上**：`cli` / `tui` 调用 `RestoreSessionWorkspace`（会话已 Load 后的编排）
- **下**：仅 `session`（输入）、`workspace`（TWorkspace）、`workspace/git`（OpenRepository 适配）、`workspace/worktree.store`（Find 只读）
- **横向**：不依赖 `permission` / `runtime` 实现

**核心原则**：只读查询 + `TWorkspace` 编排；不创建树、不落盘绑定、不 chdir。

---

## 2. 核心职责

| 职责 | 说明 |
|------|------|
| 主仓 Attach | `TWorkspace.Create(nil, @AttachFuncOpenRepository)` → `Dispatch(woAttach Path=Session.Root)` |
| 绑定恢复 | `TWorktreeStore.Find` 只读；存活 → `woBindWorktree(TargetId+Path)`；失效 → Notereg + 保持主仓根 |
| 错误收敛 | Attach 失败从 `wekWorktreeOpFailed` 事件取 `OpName+Error`；Root 空直接 `AError` |
| 适配 | `OpenRepository` 异常 → `TAttachFunc` 布尔（`ARoot/AError`） |

**禁止**：CreateWorktree / Apply / Remove；Decide；chdir；直链 libgit2。

---

## 3. 核心类型

与 [CONTRACT.md](CONTRACT.md) 一致。

```pascal
function RestoreSessionWorkspace(const Sess: TSession; out Ws: TWorkspace;
  out AError, ANote: string): Boolean;
```

- 成功：`Ws` 就绪（`wsBoundMain` 或 `wsBoundWorktree`），`ANote` 可为绑定失效提示
- 失败：`False` + `AError`（root 空 / 非 git / Attach 失败）

### 3.1 类型角色

| 类型 | 架构角色 | 消费者 |
|------|----------|--------|
| `TSession` | 输入快照（Root/ProjectId/BoundWorktreeId） | restore |
| `TWorkspace` | 输出装配体（逻辑根载体） | cli/TUI 共用 |
| `TWorktreeStore` | 注册表只读（Path 注入源） | restore |
| `IGitRepository` (适配内) | git 打开验证 | AttachFunc |

---

## 4. 数据流

```mermaid
flowchart TD
    SESS[TSession.Root] --> ATTACH[Dispatch woAttach Path=Root]
    ATTACH -->|失败| ERR[AError]
    ATTACH -->|成功| WS[TWorkspace wsBoundMain]
    WS --> BIND{BoundWorktreeId?}
    BIND -->|空| DONE[完成 wsBoundMain]
    BIND -->|非空| FIND[TWorktreeStore.Find]
    FIND -->|命中| BIND2[Dispatch woBindWorktree TargetId+Path]
    BIND2 --> OK[wsBoundWorktree Root=托管树]
    FIND -->|未命中| NOTE[ANote: no longer registered]
    NOTE --> DONE
```

### 4.1 Attach 时序

```mermaid
sequenceDiagram
    participant R as restore
    participant WS as TWorkspace
    participant G as OpenRepository适配
    participant C as nextpas.core.git
    R->>WS: Create(nil, @AttachFunc)
    R->>WS: Dispatch(woAttach Path=Sess.Root)
    WS->>G: OpenRepository(Path)
    G->>C: repository_open
    C-->>G: ok/EGitError
    G-->>WS: ARoot/AError
    WS-->>R: Attached 或 WorktreeOpFailed
```

### 4.2 绑定恢复分支

```mermaid
flowchart LR
    A[Find BoundId] -->|命中| B[BindWorktree Path=Store.Path]
    A -->|未命中| C[Note 降级]
    B --> D[State=wsBoundWorktree]
    C --> E[State=wsBoundMain]
```

---

## 5. 邻模块交界

| 邻模块 | 方向 | 协议 | 说明 |
|--------|------|------|------|
| [父 workspace](../ARCHITECTURE.md) | → | TWorkspace/Command | Attach+Bind 装配 |
| [git](../git/ARCHITECTURE.md) | → 只读 | OpenRepository 适配 | 适配留本层 |
| [worktree](../worktree/ARCHITECTURE.md) | → 只读 | Store Find | 不经 lifecycle |
| `session` | → 只读 | TSession 快照 | Root/Bound 读 |
| `nextpas.core.git` | ↓ | 经 git 适配 | 不直链 |

### 5.1 依赖方向

```
cli/tui ─► restore ─► workspace + session + git(适配) + worktree.store
```

- restore **禁止** `uses runtime` 实现；只读 session 快照
- 细节：[git/ARCHITECTURE.md](../git/ARCHITECTURE.md) · [worktree/ARCHITECTURE.md](../worktree/ARCHITECTURE.md)

---

## 6. 状态机（装配结果）

restore 不另造状态机；结果投影 `TWorkspace.State`：

```mermaid
stateDiagram-v2
    [*] --> [*] : Sess.Root 非空?
    [*] --> 失败: Root 空→AError
    失败 --> [*]
    尝试: Attach
    尝试 --> BoundMain: Attach成功
    尝试 --> 失败: Attach失败(AError)
    BoundMain --> BoundWorktree: Find命中+Bind成功
    BoundMain --> BoundMain: 未命中(ANote)
    BoundWorktree --> [*]
    BoundMain --> [*]
```

---

## 7. 不变量

1. **只读**：不 `CreateWorktree` / 不改 `sessions` / 不 chdir。
2. 输入为 `TSession` 快照，输出为逻辑根字符串/Ws，失败不抛而是 `AError`。
3. 依赖注入：`IWorktreeStore` 只读、`IGitManager` 仅 `OpenRepository` 适配。
4. 无独立持久：结果不落盘，由调用方 `Dispatch(BindWorktree Path=...)` 落不变量 11。
5. 跨模块方向朝内：`restore → session + workspace + workspace/git + worktree.store`，禁止反向。

---

## 8. 错误与恢复

| 场景 | 输出 |
|------|------|
| `Sess.Root=''` | `False, AError='session has no logical root'` |
| 非 git 目录 / 仓库不存在 | `False, AError='Not a git repository: …'`（经 EGitError） |
| 绑定存活 | `True, wsBoundWorktree, Root=托管树, Active=Id` |
| 绑定失效 | `True, wsBoundMain, ANote='bound worktree <id> no longer registered'` |

本文件作为 workspace/restore 架构文档。实现与 [tests/focused-gate.md](tests/focused-gate.md) 必须与此对齐。
