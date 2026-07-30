# workspace ARCHITECTURE.md

> code888/workspace — Workspace 域架构总览（Phase 0）

## 1. 模块位置

```
Surfaces (cli / tui / server) → Runtime（只发 WorkspaceCommand，不 chdir）
                                    ↓
┌─ ★ workspace 父：Command/Event 总线 · 逻辑根 · cwd ─────────────────┐
│   worktree/（lifecycle+策略） · git/（门面） · permission/（Decide）   │
│                    → WorkspaceEvent / Snapshot                         │
└────────────────────────────────┬──────────────────────────────────────┘
                                 ↓
                    nextpas.core.*  ·  protocol 类型
```

workspace 位于五平面第 3 层，是 **cwd / 逻辑根唯一所有者**，并编排三子模块。

- **上层**：runtime 发令；tools 经 Decide；session 读绑定/快照
- **下层**：经 git 子模块用 core.git；不直链 libgit2
- **横向**：Surface 经 runtime 间接触达

**核心原则**：逻辑根 = 当前绑定树；Agent 不 chdir；Workspace 拥有 cwd；Cancel 双向分离（D15/D16）。

---

## 2. 核心职责

| 职责 | 说明 |
|------|------|
| Command 总线 | 校验并分派 `WorkspaceCommand`；拒非法 op×state |
| Event 总线 | 归一为 `WorkspaceEvent`；FIFO；可回放 |
| 逻辑根 | Attach/Bind 后更新；相对路径皆相对此根 |
| 子模块编排 | worktree 状态机；git Status/Diff；`permission.Decide` |
| 快照辅路径 | `WorkspaceSnapshot` 非主控制面（D7） |
| 取消 | `CancelOp` 只停 workspace 在途操作 |

**禁止**：父内实现 libgit2/hunk/白名单细节；Agent chdir；Cancel 级联删树或杀 Agent；主路径「野生」worktree（须 `.code888/worktrees/`）。

---

## 3. 核心类型

与 [CONTRACT.md](CONTRACT.md) 对齐；此处只标架构角色。

```pascal
type WorkspaceCommand = record
  op           : WorkspaceOp  // Attach|Trust|CreateWorktree|BindWorktree|
                              // Apply|SyncDirty|RemoveWorktree|RefreshStatus|CancelOp
  name, ref, materializer, target_id : string  // materializer: linked|copy|cow|auto
  apply_mode   : ApplyMode    // commits(L1)|patch(L2)|dirty(L3 默认关)
end;

type WorkspaceEvent = record
  case kind : EventKind of
    Attached | TrustChanged | StatusChanged
    RootChanged { old, new: Path; kind: main | worktree }
    WorktreeProgress { phase: string; percent: integer? }
    WorktreeReady { id, path, base_ref: string }
    WorktreeOpFailed { op, error, recovery: string }
    ApplyPreview | ApplyCompleted | ApplyNeedsResolve
end;

type WorkspaceSnapshot = record
  root, git_root : Path
  state : WorktreeState
  trust : TrustLevel
  active_wt : string
end;
```

| 类型 | 架构角色 | 主消费者 |
|------|----------|----------|
| `WorkspaceCommand` | 入站控制面 | runtime → workspace |
| `WorkspaceEvent` | 出站可观测 | runtime/session/hooks/tui |
| `WorkspaceSnapshot` | 辅快照 | UI / 诊断 |
| `WorktreeState` | 状态机值（worktree 维护） | 父投影到 Snapshot |
| `PermissionDecision` | 裁决结果 | tools/runtime |
| `GitStatusEntry` 等 | 只读结构 | git → RefreshStatus |

**子模块边界**：父=总线+逻辑根；git=`IGitRepository`+结构类型+`EGitError`；worktree=状态机+isolation/apply_mode+托管目录；permission=`Decide`（只看 class）。

---

## 4. 数据流

```mermaid
flowchart TD
    RT[runtime] -->|WorkspaceCommand| BUS[Command 总线]
    BUS --> VAL{op × state}
    VAL -->|非法| FAIL[WorktreeOpFailed]
    VAL -->|合法| DISP{分派}
    DISP --> CORE[父核心 / Trust / Refresh]
    DISP --> WT[worktree/]
    DISP --> GIT[git/]
    DISP --> PERM[permission.Decide]
    WT --> EV[Event 总线]
    GIT --> EV
    CORE --> EV
    EV --> RT
    EV --> SESS[session / hooks / tui]
    PERM -->|PermissionDecision| RT
    CORE --> LR[LogicalRoot / cwd]
```

### 4.1 Create + Bind

```mermaid
sequenceDiagram
    participant RT as runtime
    participant WS as workspace 父
    participant WT as worktree/
    participant GIT as git/

    RT->>WS: CreateWorktree
    WS->>WT: CreatingWT
    WT-->>WS: Progress / Ready
    WS-->>RT: WorktreeProgress / Ready
    RT->>WS: BindWorktree(id)
    WS->>WT: BoundWorktree
    WS->>WS: LogicalRoot := path
    WS-->>RT: RootChanged(worktree)
    opt RefreshStatus
        WS->>GIT: Status
        WS-->>RT: StatusChanged
    end
```

### 4.2 Apply（L1 主）

```mermaid
flowchart LR
    A[Apply] --> B{mode}
    B -->|commits L1| C[提交级]
    B -->|patch L2| D[补丁级]
    B -->|dirty L3| E{默认关?}
    E -->|关| F[OpFailed]
    E -->|显式开| G[SyncDirty 路径]
    C --> H[Preview]
    D --> H
    G --> H
    H --> I{冲突?}
    I -->|是| J[NeedsResolve]
    I -->|否| K[ApplyCompleted]
```

### 4.3 Decide（不 chdir）

```mermaid
sequenceDiagram
    participant RT as runtime
    participant WS as workspace
    participant P as permission/
    RT->>WS: Decide(ToolSpec)
    Note over WS,P: 只提取 PermissionClass
    WS->>P: Decide(class, ctx)
    P-->>RT: PermissionDecision
    alt allowed
        RT->>RT: tools.execute 相对 LogicalRoot
    else denied
        RT->>RT: ToolResult [Authorizing]
    end
```

---

## 5. 邻模块交界

| 邻模块 | 方向 | 协议 | 说明 |
|--------|------|------|------|
| `runtime` | ←命令 / →事件 | Command / Event | 发令；不 chdir |
| `session` | ↔ | 绑定 id、Snapshot | Cancel 不纠缠 |
| `tools` | ←间接 | Decide + 逻辑根路径 | 不直连 worktree |
| `hooks` | →事件 | Event 总线 | 只听 |
| `protocol` | ←类型 | PermissionClass / Event 语义 | 命令细节在 workspace |
| `config` | ←配置 | 信任、白名单、L3 开关 | 不拥有 cwd |
| `git/` | ↓子 | Status/Diff/Log | 只读；`EGitError` |
| `worktree/` | ↓子 | lifecycle + 策略 | 状态机 |
| `permission/` | ↓子 | Decide | 只看 class |
| `nextpas.core` | ↓ | git/fs | 可反哺 |
| cli/tui/server | 间接 | 经 runtime | 禁止直操 |

### 5.1 依赖方向

```
runtime / session / tools
        ↓  Command / Decide / Snapshot
     workspace 父 → git · worktree · permission
        ↓
   nextpas.core · protocol 类型
```

- 父 **禁止** uses runtime 实现；子模块 **禁止** 循环依赖抢 cwd
- 细节：[git/ARCHITECTURE.md](git/ARCHITECTURE.md) · [worktree/ARCHITECTURE.md](worktree/ARCHITECTURE.md) · [permission/ARCHITECTURE.md](permission/ARCHITECTURE.md)

---

## 6. 状态机（父投影）

父**不另造**枚举；投影 worktree 的 `WorktreeState` + 在途 op。

```mermaid
stateDiagram-v2
    [*] --> Detached
    Detached --> Attaching : Attach
    Attaching --> BoundMain : 成功
    Attaching --> Detached : OpFailed
    BoundMain --> CreatingWT : CreateWorktree
    CreatingWT --> BoundMain : 失败/未 Bind/CancelOp
    CreatingWT --> BoundWorktree : Ready+Bind
    BoundMain --> BoundWorktree : Bind(id)
    BoundWorktree --> BoundMain : Bind(none)
    BoundWorktree --> Applying : Apply
    BoundMain --> Applying : Apply
    Applying --> NeedsResolve : 冲突
    NeedsResolve --> Applying : 继续
    Applying --> BoundWorktree : Completed/CancelOp
    Applying --> BoundMain : Completed 回主
    BoundWorktree --> Removing : Remove
    Removing --> Gone : 完成
    Gone --> BoundMain : 回 main
    BoundMain --> BoundMain : Refresh/Trust
    BoundWorktree --> BoundWorktree : Refresh/Trust
```

### 6.1 CancelOp

| 在途 | 效果 | 不做 |
|------|------|------|
| CreatingWT | 中止；清理半成品 | 不杀 Agent |
| Applying | 中止；或留 NeedsResolve | 不自动 Remove |
| Removing | 中止；树可能仍在 | 不推进 Agent |
| 无在途 | 幂等 no-op | — |

**Cancel Agent ≠ 丢树**（runtime 取消 turn 不得隐式 Remove）。  
**Cancel Workspace ≠ 丢 Agent**（`CancelOp` 不得要求终止会话）。

---

## 7. 不变量

### 7.1 逻辑根与 cwd

1. **逻辑根 = 当前绑定树**
2. **Workspace 拥有 cwd**；独占更新工作目录语义
3. **Agent 不 chdir**；只读 LogicalRoot / Snapshot
4. 工具相对路径相对逻辑根

### 7.2 取消（D16）

5. **Cancel Agent ≠ 丢树**
6. **Cancel Workspace ≠ 丢 Agent**
7. `CancelOp` 仅作用于 workspace 在途 op

### 7.3 Subagent / 隔离（D12）

8. **Subagent 默认 isolation = none**
9. 至多一个 **active** worktree

### 7.4 Apply / 托管（D13/D14）

10. Apply：L1 `commits` 主；L2 `patch` 次；L3 `dirty` **默认关**
11. 托管目录 **`.code888/worktrees/`**
12. materializer ∈ { linked, copy, cow, auto }

### 7.5 权限与 Git

13. **permission 只看 PermissionClass，不看工具名**
14. **git 只暴露门面 + 结构类型**；错误 **`EGitError`**
15. 错误不吞语义：git→EGitError；worktree→OpFailed+recovery；permission→Denied(name,class)

### 7.6 总线与工程

16. Event 只含事实；FIFO；失败含 **op+error+recovery**
17. 快照非唯一控制面（D7）
18. 改前读 CONTRACT；补丁不跨模块；通用能力反哺 core

---

## 8. 错误与恢复

| 来源 | 形状 | 父行为 |
|------|------|--------|
| git | `EGitError` | 上抛或映射 OpFailed |
| worktree | OpFailed+recovery | 进 Event 总线 |
| permission | Denied(name,class) | 不伪装成 git 错 |
| 非法命令 | 校验失败 | OpFailed（如「先 Attach」） |

---

本文件作为 workspace 域架构文档。实现与 focused-gate 必须与此对齐。
