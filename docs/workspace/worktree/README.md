# workspace/worktree/README.md

> **状态**：M7 DONE（S1-S38）· 门测 `make test-worktree` · 权威 [`CONTRACT`](./CONTRACT.md) · 进度 [`../../plans/ROADMAP.md`](../../plans/ROADMAP.md) §1.3
> code888/workspace/worktree — Worktree 生命周期与策略导航（Phase 0）

## 1. 模块职责

`workspace/worktree` 负责 **Git worktree 的生命周期状态机**与**策略面**：`isolation`、`apply_mode`、`materializer`，以及项目内**托管目录** `.code888/worktrees/`（D14）。它是「树怎么长出来、怎么绑、怎么把变更应用回去、怎么拆」的实现点；**不**拥有 cwd（cwd 与逻辑根由[父 workspace](../README.md) 拥有）。

核心职责：

| 职责 | 说明 |
|------|------|
| 生命周期 | Create / Bind / Apply / Remove / List（经父 Command 触发） |
| 状态机 | `WorktreeState`：Detached…Gone（见 CONTRACT） |
| isolation | 默认 **none**（D12 Subagent）；可选独立 worktree |
| apply_mode | **L1 commits 主 / L2 patch 次 / L3 dirty 默认关**（D13） |
| materializer | linked \| copy \| cow \| auto |
| 托管目录 | 所有 session worktree 落在 `.code888/worktrees/<id>/` |
| 事件产出 | Progress / Ready / OpFailed / Apply*（由父归一为 WorkspaceEvent） |

**不做**：

- 不 chdir、不持有进程 cwd
- 不直接链 libgit2（经 [git/](../git/README.md) 只读 + core worktree API）
- 不做 `Decide` 权限裁决（[permission/](../permission/README.md)）
- 不因 Cancel Agent 自动删树；Cancel 本模块 op ≠ 杀 Agent（D16）
- 不做性能魔法（COW 选择是策略枚举，不是本模块 benchmark 职责）

---

## 2. 核心概念

### 2.1 WorktreeState

```pascal
type WorktreeState = (
  Detached,       // 未附着
  Attaching,      // 附着中
  BoundMain,      // 逻辑语义绑在 main（由父投影逻辑根）
  BoundWorktree,  // 绑在隔离 worktree
  CreatingWT,     // 创建中
  Applying,       // Apply 中
  NeedsResolve,   // 冲突待解决
  Removing,       // 移除中
  Gone            // 已移除
);
```

### 2.2 isolation

| 值 | 含义 | 典型场景 |
|----|------|----------|
| `none` | **不**建隔离树；操作落在当前逻辑根（常为 main） | **Subagent 默认**；简单只读任务 |
| `worktree` | 创建托管 worktree，物理隔离 | 风险写、并行实验 |

约束：isolation 在 **Create** 时确定，运行期不随意热切换（需显式 Remove + 再 Create）。

### 2.3 apply_mode（D13）

| 层级 | 模式 | 默认 | 说明 |
|------|------|------|------|
| L1 | `commits` | **主路径** | 以提交为单位应用回目标 |
| L2 | `patch` | 次 | 以补丁/hunk 应用 |
| L3 | `dirty` | **默认关** | 脏工作区同步；需显式打开 |

> 注意：L1/L2/L3 **不是**「复制文件 / cherry-pick / merge」的随意别名；以 CONTRACT 与 design-conventions D13 为准。

### 2.4 materializer

```pascal
// linked | copy | cow | auto
// auto：由实现按 FS 能力选择；门测需可注入
```

### 2.5 托管目录（D14）

```
<code888 项目根>/
  .code888/
    worktrees/
      <worktree-id>/     # 唯一托管位置（主路径）
        … 工作树内容 …
```

禁止主路径把 session worktree 建到任意用户目录而不登记托管前缀。

### 2.6 WorktreeCommand / Event

与父模块命令总线对齐的载荷（可由父 `WorkspaceCommand` 映射而来）：

```pascal
type WorktreeCommand = record
  op           : WorktreeOp;
  name         : string;
  ref          : string;
  materializer : string;      // linked | copy | cow | auto
  apply_mode   : ApplyMode;   // commits | patch | dirty?
end;

// 事件 kind 与父 WorkspaceEvent 对齐：
// Attached, TrustChanged, RootChanged, Progress, Ready,
// OpFailed, ApplyPreview, ApplyCompleted, ApplyNeedsResolve
```

---

## 3. 公开入口

| 入口（伪代码） | 说明 |
|----------------|------|
| `Handle(cmd: WorktreeCommand)` | 状态机入口；由父 ExecuteCommand 调用 |
| `function State: WorktreeState` | 当前状态 |
| `function ActiveId: string` | 当前 active worktree id；空表示无隔离 active |
| `function ManagedPath(id): Path` | 解析 `.code888/worktrees/<id>` |
| `ListManaged: TArray<…>` | 列出托管树（只读元数据） |

逻辑根切换的**对外发布**由父模块 `RootChanged` 完成；worktree 报告 Ready/路径，**不**自己改 Agent 视图以外的进程 cwd。

详见 **[CONTRACT.md](CONTRACT.md)**、**[ARCHITECTURE.md](ARCHITECTURE.md)**。

Unit：`code888.workspace.worktree`。

---

## 4. 典型用法

### 4.1 默认 isolation=none（Subagent）

```pascal
// 父 session 派生子 agent 时
// isolation 默认 none → 不发 CreateWorktree
// 子 agent 与父共享 LogicalRoot
```

### 4.2 创建并就绪

```pascal
Handle(WorktreeCommand{
  op: CreateWorktree,
  name: 'sess-1',
  ref: 'HEAD',
  materializer: 'linked',
  apply_mode: commits
});
// state: CreatingWT → 事件 Ready
// path = <root>/.code888/worktrees/sess-1
```

### 4.3 绑定（父更新逻辑根）

```pascal
Handle(WorktreeCommand{ op: BindWorktree, name: 'sess-1' });
// state → BoundWorktree
// 父模块：LogicalRoot := ManagedPath('sess-1'); 发 RootChanged
```

### 4.4 Apply L1

```pascal
Handle(WorktreeCommand{
  op: Apply,
  name: 'sess-1',
  apply_mode: commits
});
// Applying → ApplyPreview → ApplyCompleted
// 冲突 → NeedsResolve + ApplyNeedsResolve
```

### 4.5 L3 dirty 默认拒绝

```pascal
Handle(WorktreeCommand{ op: Apply, apply_mode: dirty });
// 默认配置下 → OpFailed（策略关闭），不进入成功 ApplyCompleted
```

### 4.6 Remove 与 Cancel

```pascal
Handle(WorktreeCommand{ op: RemoveWorktree, name: 'sess-1' });
// Removing → Gone；清理托管目录

// CancelOp：中止 Creating/Applying/Removing 在途
// 不删除「已 Ready 且用户未要求 Remove」的树（与 D16 一致）
```

### 4.7 只读配合 git

```pascal
// Apply 前父模块可：
// git.Open(ManagedPath(id)).Status / Diff
// worktree 不在内部直链 libgit2
```

---

## 5. 依赖与边界

```
父 workspace（Command 总线 / 逻辑根 / cwd）
        ↓ WorktreeCommand
   workspace/worktree（本模块：状态机 + 策略 + 托管目录）
        ↓ 只读查询
   workspace/git
        ↓
   nextpas.core.git（worktree add/remove 等）
```

| 邻模块 | 方向 | 说明 |
|--------|------|------|
| [父 workspace](../README.md) | ← 命令 / → 事件 | 唯一对外控制面 |
| [git/](../git/README.md) | → 只读 | Status/Diff；不写 lifecycle 到 git 门面 |
| [permission/](../permission/README.md) | 无直接 | 创建树前的权限由 runtime 经 Decide |
| `session` | 间接 | 绑定 id；Cancel 分离 |
| `runtime` | 间接 | 只发父 Command |

**边界摘要**：

- 逻辑根 = 当前绑定树 → **父**发布；worktree 提供 path/id
- Agent 不 chdir；本模块也不 chdir
- Cancel Agent ≠ 丢树；Cancel Workspace op ≠ 丢 Agent

### 5.1 补丁规则

1. 先读 CONTRACT
2. 状态迁移必须更新 ARCHITECTURE 状态图与 focused-gate
3. 不把裁决/CLI 解析塞进状态机
4. 托管路径算法变更属破坏性变更

---

## 6. 相关文档

| 文档 | 用途 |
|------|------|
| [CONTRACT.md](CONTRACT.md) | 状态、命令、事件、不变量 |
| [ARCHITECTURE.md](ARCHITECTURE.md) | 状态机、策略、数据流、邻接 |
| [tests/focused-gate.md](tests/focused-gate.md) | ≥20 TC 生命周期门测 |
| [../README.md](../README.md) | 父编排 |
| [../git/README.md](../git/README.md) | 只读门面 |
| [../permission/README.md](../permission/README.md) | Decide |
| [../../design-conventions.md](../../design-conventions.md) | D12–D16 |
| [../../module-registry.md](../../module-registry.md) | L3 source-contract（D26） |
| [../../session/README.md](../../session/README.md) | 绑定与会话（若存在） |

---

本文件作为 workspace/worktree 导航。类型名与 CONTRACT 一致；与父模块及兄弟模块互相链接。
