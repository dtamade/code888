# workspace/git ARCHITECTURE.md

> code888/workspace/git — **nextpas.core.git 之上**的只读语义架构（Phase 0）

## 1. 模块位置

```
Surfaces → Runtime → Workspace 父（编排 / 逻辑根 / cwd）
                          │
          ┌───────────────┼────────────────┐
          ▼               ▼                ▼
     worktree/      ★ git/（本模块）   permission/
     lifecycle      core.git 语义包装    Decide
     + 策略         Status/Diff/Commit
                          │
                          ▼
                 nextpas.core.git   ← code888 唯一 uses
                          │
                          ▼
                 （core 内部：libgit2 等；code888 不直链）
```

`workspace/git` 是 workspace 域 L3 子模块，**只读语义门面**：

- **上**：父 workspace、tools、worktree（查询）消费结构类型
- **下**：**仅** `nextpas.core.git`；D11 禁止直链 libgit2；CLI 若有则仅 core 内 fallback
- **横向**：不依赖 permission；不实现 worktree 状态机

**核心原则**：只暴露门面 + 结构类型；错误统一 `EGitError`；不拥有 cwd；不 chdir。

---

## 2. 核心职责

| 职责 | 说明 |
|------|------|
| 打开/关闭仓库 | `OpenRepository` / `IGitRepository.Close`；句柄所有权在接口实现 |
| Status | 索引 + workdir 双视角 `GitStatusEntry` |
| Diff / DiffEx / DiffWorkdir | 结构化 `GitDiff.hunks`，非终端染色串；DiffEx = 树间参数化，DiffWorkdir = 工作区参数化（`--unified=N` / 路径过滤；后者 T7.4 L1） |
| Blame / BlameLine | 逐行归属，透传 core `TGitBlame`（M5+）；BlameLine 单行归属 + 作者/摘要（T7.4 L2，慢，须异步） |
| Log/Commit | `GitCommit` 列表；OID 冻结为小写 40hex（全长，与 core `OIDString` 对齐） |
| 错误映射 | core.git 错误 → `EGitError` |
| 线程边界文档化 | 单实例不跨线程共享（默认） |

**禁止**：

- CreateWorktree / Remove / Bind（本模块无 `Apply`；`Apply` 两义消歧：
  worktree 生命周期 `Apply(AMode)` 主源见 [worktree CONTRACT](../worktree/CONTRACT.md)，
  跨目录落盘 `ApplyChangeSnapshot` 主源见 [session-migration](../../session-migration/CONTRACT.md)，两处互链）
- Decide / 白名单 / 看工具名
- 修改进程 cwd
- 在门面内实现「智能提交」「自动 stash」等 agent 策略
- 把 CLI 文本解析结果冒充为默认结构主路径（除非 fallback 显式开启且测试隔离）

---

## 3. 核心类型

与 [CONTRACT.md](CONTRACT.md) 一致。

```pascal
type GitStatusEntry = record
  path    : string;
  index   : GitStatusKind;
  workdir : GitStatusKind;
end;

type GitDiff = record
  hunks : array of Hunk;
end;

type GitCommit = record
  id      : string;    // 冻结为小写 40hex（全长 OID，与 core OIDString 对齐）
  message : string;
  author  : string;
  date    : string;
end;

type IGitRepository = interface
  function Status: TArray<GitStatusEntry>;
  function Diff(ref: string): GitDiff;
  function DiffEx(oldRef, newRef: string; unified: integer; paths: array of string): GitDiff;  // M5+
  function DiffWorkdir(ref: string; unified: integer; paths: array of string): GitDiff;  // T7.4 L1
  function Blame(path: string): TGitBlame;  // M5+（core 类型）
  function BlameLine(path: string; line: integer; out info: TGitBlameLineInfo): boolean;  // T7.4 L2
  function Log(count: integer): TArray<GitCommit>;
  procedure Close;
end;
```

### 3.1 类型角色

| 类型 | 架构角色 | 消费者 |
|------|----------|--------|
| `IGitRepository` | 句柄所有权边界 | 父 workspace、tools |
| `GitStatusEntry` | Status 原子行 | RefreshStatus、工具、TUI |
| `GitDiff` / `Hunk` | 差异结构 | Apply 预览只读侧、工具 |
| `GitCommit` | 历史只读 | Log 工具、UI |
| `EGitError` | 唯一错误族 | 全体调用方 |

### 3.2 与父类型的边界

- **不**定义 `WorkspaceCommand`（父模块）
- **不**定义 `WorktreeState`（worktree）
- Status 结果可被父模块包装为 `StatusChanged` 事件，但事件类型不属 git

---

## 4. 数据流

```mermaid
flowchart TD
    CALL[调用方 path] --> OPEN[OpenRepository]
    OPEN -->|失败| ERR[EGitError]
    OPEN -->|成功| REPO[IGitRepository 持有句柄]
    REPO --> ST[Status]
    REPO --> DF[Diff ref]
    REPO --> LG[Log count]
    ST --> CORE[nextpas.core.git]
    DF --> CORE
    LG --> CORE
    CORE --> LIB[core 内部绑定 e.g. libgit2]
    ST --> SE[array of GitStatusEntry]
    DF --> GD[GitDiff]
    LG --> GC[array of GitCommit]
    REPO --> CL[Close 释放句柄]
    CL --> DEAD[再调用 → EGitError]
```

### 4.1 Status 内部流（概念）

```mermaid
sequenceDiagram
    participant WS as workspace 父
    participant G as workspace/git
    participant C as nextpas.core.git
    Note over C: 内部绑定；code888 不见 libgit2

    WS->>G: Open(LogicalRoot)
    G->>C: repository_open
    C-->>G: ok
    WS->>G: Status
    G->>C: status_list
    C-->>G: 映射 GitStatusKind
    G-->>WS: GitStatusEntry[]
    WS->>G: Close
    G->>C: free
```

### 4.2 Diff 数据流

```mermaid
flowchart LR
    R[ref 字符串] --> N{规范化 OID/revparse}
    N -->|失败| E[EGitError]
    N -->|成功| D[生成 diff]
    D --> H[填充 Hunk 数组]
    H --> O[GitDiff]
```

DiffEx（M5+）：`TGitDiffOptions`（unified 行数 / pathspec 过滤）组装后走 core `IGitRepositoryExt.DiffWithOptions`（tree-to-tree），扁平化复用 `FlattenDiff`；`Blame` 走 core `Blame`（libgit2 `git_blame_file`，空路径/无历史 → 空 hunks 非异常）。

### 4.3 Fallback 路径（非默认）

```mermaid
flowchart TD
    A[Open/Status 请求] --> B{主路径 core.git}
    B -->|可用| C[结构类型返回]
    B -->|不可用且 core 允许 fallback| D[core 内 git CLI]
    D --> E[解析为同一结构类型]
    D -->|解析失败| F[EGitError]
    B -->|不可用且禁止 fallback| F
```

架构约束：fallback **不得**成为无开关的隐式默认；focused-gate 主路径测 **core.git 语义**（不测 code888 直链 libgit2）。

---

## 5. 邻模块交界

| 邻模块 | 方向 | 协议 | 说明 |
|--------|------|------|------|
| [父 workspace](../ARCHITECTURE.md) | ← | Open/Status/Diff/Log | RefreshStatus、Snapshot.git_root |
| [worktree](../worktree/ARCHITECTURE.md) | ← 只读 | Status/Diff | lifecycle 写操作不走本模块 |
| [permission](../permission/ARCHITECTURE.md) | 无 | — | 互不 uses |
| `tools` | ← | 结构类型 | 语义工具输出 |
| `runtime` | 间接 | — | 不直连 git |
| `nextpas.core.git` | ↓ | 绑定 API | 可反哺通用能力 |
| `protocol` | 无强依赖 | — | 不把 GitCommit 塞进 protocol |

### 5.1 依赖方向

```
tools / workspace 父 / worktree(只读)
        ↓
  workspace/git
        ↓
  nextpas.core.git  （内部可有 libgit2；code888 不直链）
```

- **禁止** git → runtime / session / permission / cli
- **禁止** git 修改 LogicalRoot
- module-registry：`workspace/git` L3，允许 nextpas.core.git，truth=**focused-runtime**

### 5.2 职责对照（防漂移）

| 能力 | git | worktree | 父 workspace |
|------|-----|----------|--------------|
| Status/Diff/Log | ✅ | 只读消费 | 编排事件 |
| Create/Remove WT | ❌ | ✅ | 发令 |
| cwd / 逻辑根 | ❌ | ❌ | ✅ |
| Decide | ❌ | ❌ | 委托 permission |

---

## 6. 状态机（句柄生命周期）

git 模块**没有** worktree 业务状态机；仅有**仓库句柄**生命周期：

```mermaid
stateDiagram-v2
    [*] --> Closed : 无实例
    Closed --> Open : OpenRepository 成功
    Closed --> Closed : Open 失败（抛 EGitError，无实例或立即不可用）
    Open --> Open : Status / Diff / Log
    Open --> Closed : Close
    Closed --> Closed : Close 冻结为幂等 no-op（第二次 no-op，不抛）
    Open --> Faulted : 底层致命错误（可选实现）
    Faulted --> Closed : Close
    note right of Open
      Close 后进入 Closed
      再 Status → EGitError
    end note
```

### 6.1 与父 WorktreeState 的关系

- 父/worktree 的 `Applying` / `BoundWorktree` **不**映射为 git 内部状态
- git 只回答「该 path 上仓库此刻只读视图」
- 绑定切换后，父模块应 **Close 旧 repo 或 Open 新 path**，避免句柄指向过期树

---

## 7. 不变量

### 7.1 门面与类型

1. **只暴露 core.git 之上的门面 + 结构类型**（Status/Diff/Commit）；不泄漏 libgit2 类型
2. 公开失败路径使用 **`EGitError`**（或子类），不泄露无包装裸错误作为契约
3. `IGitRepository` **委托** core 句柄（对外不暴露底层指针）
4. `Close` 冻结为幂等 no-op：第二次 `Close` 为 no-op，不抛；`Close` 后其余方法再调 → `EGitError`（前缀 `closed:`）

### 7.2 数据约定

5. Commit ID 冻结为小写 40hex（全长 OID，与 core `OIDString` 对齐）
6. `GitDiff` 以 hunk 结构为准，不以 ANSI 文本为准
7. `Status` 同时表达 index 与 workdir 两侧 kind

### 7.3 与系统不变量对齐

8. **不 chdir**；不拥有逻辑根（逻辑根 = 父绑定树）
9. **不**因 Cancel Agent / Cancel Workspace 自动 Close 以外的策略（Close 由调用方生命周期管理）
10. **不**实现 isolation/apply_mode（worktree）；`Apply` 两义消歧见 §2（worktree `Apply(AMode)` ↔ session-migration `ApplyChangeSnapshot`，各指对方主源）
11. **不**看工具名做 Status 过滤（permission 才裁决）

### 7.4 工程

12. 主路径 **core.git**（D11）；CLI fallback 仅 core 内、显式、可测、非默认
13. 实例默认不跨线程共享
14. 改动前读 CONTRACT；通用能力反哺 nextpas.core.git
15. 仓库不存在 / 路径非 git → `EGitError`

### 7.5 错误分类（架构建议）

| 情形 | 错误 |
|------|------|
| path 不是仓库 | EGitError (NotARepository) |
| Close 后再用 | EGitError (Closed) |
| 非法 ref / OID | EGitError (InvalidRef) |
| 底层 OOM / 损坏 | EGitError (Backend) |

实现可用枚举码或消息前缀；focused-gate 至少锁定「仓库不存在」与「Closed」。

---

## 8. 性能与扩展备注（非状态机）

- Status 在大仓库可能昂贵：调用方（父/tools）负责节流；git 门面不隐藏「每次全量扫描」成本
- blame/show 等只读 API 已落地（Blame M5+）：保持结构类型 + `EGitError`，不引入写工作流
- 写操作（commit/add）若 Phase 后续需要：单独评估是否仍属 git 门面或升到 worktree/tools——**不得** silently 塞进 Status

---

本文件作为 workspace/git 架构文档。实现与 [tests/focused-gate.md](tests/focused-gate.md) 必须与此对齐。
