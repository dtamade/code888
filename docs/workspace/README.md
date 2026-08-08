# workspace/README.md

> **状态**：M6 DONE · 门测 `make test-workspace` · 权威 [`CONTRACT`](./CONTRACT.md) · 进度 [`../plans/ROADMAP.md`](../plans/ROADMAP.md) §1.3
> code888/workspace — Workspace 域导航（Phase 0）

## 1. 模块职责

Workspace 是 code888 的**物理根与编排平面**：持有逻辑根 / cwd、编排 git · worktree · permission 三子模块，并通过 **Command / Event 总线**与 runtime / session / tools 交互。它是「我在哪里、树长什么样、这一刀能不能砍」的唯一真相源。

具体职责：

1. **逻辑根与身份** — 维护 workspace 身份、信任等级、当前绑定树（main 或 session worktree）；**逻辑根 = 当前绑定树**。
2. **Command 总线** — 接收并校验 `WorkspaceCommand`，分派到 worktree / git / permission；Agent **不 chdir**，**Workspace 拥有 cwd**（D15）。
3. **Event 总线** — 将子模块结果归一为 `WorkspaceEvent`，推入可观测事件流（D7：Event 为主，快照为辅）。
4. **Worktree 编排** — 经 worktree 子模块驱动 create / bind / apply / remove；至多一个 active worktree。
5. **Git 只读门面编排** — 经 git 子模块暴露 Status / Diff / Commit 结构；不直连 libgit2。
6. **权限裁决编排** — 经 permission 子模块对 `PermissionClass` 做 `Decide`；不看工具名。

**禁止**：

- Agent / tools / runtime **直接 chdir** 或改进程 cwd
- Surface（cli / tui）绕过 Command 总线操作 worktree 物理路径
- 在父模块内实现 libgit2 细节、隔离策略细节、裁决策略细节（分属三子模块）
- Cancel Agent 时偷偷 `RemoveWorktree`；Cancel Workspace 时偷偷杀 Agent（D16）

---

## 2. 核心概念

### 2.1 逻辑根（Logical Root）

| 概念 | 定义 |
|------|------|
| 物理路径 | 磁盘上的某棵树（main checkout 或 `.code888/worktrees/<id>`） |
| 逻辑根 | Workspace **当前绑定**的那棵树；所有相对路径解析相对此根 |
| cwd 所有权 | 仅 Workspace 可变「当前工作语义」；Agent 只读逻辑根快照 |

不变量：**逻辑根 = 当前绑定树**。绑定 main → 逻辑根 = main；绑定 session worktree → 逻辑根 = 该 worktree。

### 2.2 WorkspaceCommand（入站命令）

上层（主要是 runtime）**只发命令，不改 cwd**。命令族与 design-conventions 对齐：

```pascal
// 伪代码：命令 op 族（WorktreeOp / WorkspaceOp 语义合一由父模块编排）
type WorkspaceOp = (
  Attach,            // 附着到仓库 / 路径
  Trust,             // 信任等级变更
  CreateWorktree,    // 创建托管 worktree
  BindWorktree,      // none | id
  Apply,             // commits | patch（L1/L2）；L3 dirty 默认关
  SyncDirty,         // 脏状态同步（受策略约束）
  RemoveWorktree,    // 移除托管 worktree
  RefreshStatus,     // 刷新 git 状态
  CancelOp           // 取消进行中的 workspace 操作（≠ 丢 Agent）
);

type WorkspaceCommand = record
  op           : WorkspaceOp
  name         : string          // worktree 名 / 操作名
  ref          : string          // git ref
  materializer : string          // linked | copy | cow | auto
  apply_mode   : ApplyMode       // commits | patch（及可选 dirty）
  target_id    : string          // BindWorktree(id) 等
end;
```

### 2.3 WorkspaceEvent（出站事件）

```pascal
type WorkspaceEvent = record
  case kind : EventKind of
    Attached
    TrustChanged
    RootChanged { old, new : Path; kind: main | worktree }
    WorktreeProgress { phase: string; percent: integer? }
    WorktreeReady { id: string; path: string; base_ref: string }
    WorktreeOpFailed { op: string; error: string; recovery: string }
    ApplyPreview
    ApplyCompleted
    ApplyNeedsResolve
    StatusChanged
end;
```

事件只携带**事实**，不携带处理逻辑；订阅方（runtime / session / hooks / tui）自行反应。

### 2.4 WorkspaceSnapshot

```pascal
type WorkspaceSnapshot = record
  root     : Path            // 逻辑根
  state    : WorktreeState   // 见 worktree CONTRACT
  git_root : Path            // 仓库根（可能与逻辑根不同）
  trust    : TrustLevel
  active_wt: string          // 空 = 绑定 main / 无隔离树
end;
```

快照是辅；主路径仍是 Event 流（D7）。

### 2.5 子模块分工（父模块编排）

| 子模块 | 父模块如何用 | 子模块不做什么 |
|--------|--------------|----------------|
| [git/](git/README.md) | Open 当前逻辑根上的只读 Status/Diff/Log | 不做 lifecycle / 裁决 |
| [worktree/](worktree/README.md) | 状态机 + isolation / apply_mode + 托管目录 | 不拥有 cwd；不 chdir |
| [permission/](permission/README.md) | `Decide(ToolSpec)` 只看 class | 不执行工具 |

---

## 3. 公开入口

| 入口 | 签名（伪代码） | 说明 |
|------|----------------|------|
| 命令执行 | `procedure ExecuteCommand(cmd: WorkspaceCommand)` | 入站总线；校验后分派 |
| 事件订阅 | `procedure Subscribe(handler: WorkspaceEventHandler)` | 出站总线 |
| 快照 | `function Snapshot: WorkspaceSnapshot` | 只读辅路径 |
| 逻辑根 | `function LogicalRoot: Path` | Agent 只读此值 |
| 权限 | `function Decide(spec: ToolSpec): PermissionDecision` | 委托 permission |
| Git 查询 | `function Status / Diff / Log …` | 委托 git（路径相对逻辑根） |

实现 unit 命名建议：`code888.workspace`（编排）+ `code888.workspace.git` / `.worktree` / `.permission`。

完整字段、错误与不变量见 **[CONTRACT.md](CONTRACT.md)**。架构与状态机见 **[ARCHITECTURE.md](ARCHITECTURE.md)**。

---

## 4. 典型用法

### 4.1 Runtime 附着并绑定 main

```pascal
// Agent 不 chdir；只发命令
workspace.ExecuteCommand(WorkspaceCommand{
  op: Attach,
  name: 'main',
  ref: '',
  materializer: 'auto',
  apply_mode: commits
});
// 期待 WorkspaceEvent.Attached + 可选 RootChanged
```

### 4.2 创建隔离 worktree 并绑定

```pascal
workspace.ExecuteCommand(WorkspaceCommand{
  op: CreateWorktree,
  name: 'session-abc',
  ref: 'HEAD',
  materializer: 'linked',   // 托管于 .code888/worktrees/
  apply_mode: commits
});
// WorktreeProgress → WorktreeReady
workspace.ExecuteCommand(WorkspaceCommand{
  op: BindWorktree,
  target_id: 'session-abc'
});
// RootChanged { kind: worktree }；LogicalRoot 切换
```

### 4.3 Apply（L1 commits 主路径）

```pascal
workspace.ExecuteCommand(WorkspaceCommand{
  op: Apply,
  apply_mode: commits,      // L1 主；patch = L2 次；dirty = L3 默认关
  name: 'session-abc'
});
// ApplyPreview → ApplyCompleted | ApplyNeedsResolve | WorktreeOpFailed
```

### 4.4 取消语义（D16）

```pascal
// Cancel Agent：runtime 停 turn；workspace 树保留
// Cancel Workspace 操作：
workspace.ExecuteCommand(WorkspaceCommand{ op: CancelOp, name: 'Apply' });
// 只中止进行中的 workspace 操作；不丢 Agent 会话
```

### 4.5 权限裁决（编排入口）

```pascal
decision := workspace.Decide(ToolSpec{
  name: 'WriteFile',          // 仅错误信息用
  class: Write,               // Decide 只看此字段
  input: schema,
  sideeffect: StateChange
});
if not decision.allowed then
  raise EPermissionDenied.Create(decision.reason);
```

### 4.6 Subagent 默认 isolation=none（D12）

```pascal
// 派生 subagent 时不自动 CreateWorktree
// isolation 默认 none → 共享父逻辑根
// 仅显式策略要求时才 CreateWorktree + BindWorktree
```

---

## 5. 依赖与边界

```
Surfaces (cli / tui / server)
        ↓
     runtime  ──WorkspaceCommand──►  workspace（本模块）
        ↑                              │
   WorkspaceEvent                      ├── git/
   / Snapshot                          ├── worktree/
                                       └── permission/
                                              ↓
                                       nextpas.core.git / fs
```

| 邻模块 | 交互 | 说明 |
|--------|------|------|
| **runtime** | 发 `WorkspaceCommand`；收 Event | 不 chdir、不直连 git |
| **session** | 绑定关系、快照 | Cancel 分离；不 entanglement 杀树 |
| **tools** | 经 runtime / Decide | 工具不直接操作 worktree |
| **hooks** | 订阅 Event | 不改命令语义 |
| **protocol** | 共享 Message/Event/PermissionClass 语义 | 命令细节属 workspace |
| **config** | 信任默认、白名单策略来源 | 不反向拥有 cwd |
| **git/** | 子模块 | 只读门面 |
| **worktree/** | 子模块 | lifecycle + 策略 |
| **permission/** | 子模块 | Decide |

**依赖方向**：

- workspace **允许**依赖 protocol 类型 + nextpas.core.git（见 module-registry）
- workspace **禁止**反向依赖 runtime / tools / provider 实现细节
- 通用 git/worktree 能力可反哺 `nextpas.core`；本域只保留 agent 编排语义

### 5.1 补丁规则

1. 改动前必读 [CONTRACT.md](CONTRACT.md)
2. 只在现有模块加字段/方法，不跨模块塞逻辑
3. 命令/事件增删须同步 ARCHITECTURE、focused-gate、design-conventions
4. 子模块契约变更由父 README「相关文档」互链保持一致

---

## 6. 相关文档

| 文档 | 用途 |
|------|------|
| [CONTRACT.md](CONTRACT.md) | 公开类型、不变量、错误（改代码前必读） |
| [ARCHITECTURE.md](ARCHITECTURE.md) | 位置、数据流、状态机、邻接、不变量分组 |
| [tests/focused-gate.md](tests/focused-gate.md) | 编译 / 命令 / 事件 / 取消 / 逻辑根门测 |
| [git/README.md](git/README.md) | core.git 语义包装 + Status/Diff/Commit |
| [worktree/README.md](worktree/README.md) | lifecycle + isolation/apply_mode + 托管目录 |
| [permission/README.md](permission/README.md) | Decide 只看 PermissionClass |
| [../design-conventions.md](../design-conventions.md) | D11–D17、Command/Event 族 |
| [../module-registry.md](../module-registry.md) | owner / 允许依赖 / truth level |
| [../architecture/overview.md](../architecture/overview.md) | 五平面总图 |
| [../protocol/README.md](../protocol/README.md) | PermissionClass / Event 基础语义 |
| [../runtime/README.md](../runtime/README.md) | 发令方状态机 |

---

本文件作为 workspace 域导航。父模块与子模块互相链接；类型名以各 CONTRACT 为准。
