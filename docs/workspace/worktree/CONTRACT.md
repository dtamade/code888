# workspace/worktree CONTRACT.md

> code888/workspace/worktree — worktree lifecycle 契约（Phase 0）  
> 决策 **D12 / D13 / D14 / D26**（apply L1+L2 同为 Phase4 必达；isolation 默认 none；托管 .code888/worktrees/；materializer 默认 auto，linked 优先）。

## 1. 模块职责

管理 worktree lifecycle（create/apply/remove/list + 策略 + isolation）。

## 2. 公开状态

```pascal
type WorktreeState = enum {
  Detached
  Attaching
  BoundMain
  BoundWorktree
  CreatingWT
  Applying
  NeedsResolve
  Removing
  Gone
}
```

## 3. 公开类型

```pascal
type WorktreeCommand = record
  op : WorktreeOp
  name : string
  ref : string
  materializer : string      // linked | copy | cow | auto
  apply_mode : ApplyMode     // commits | patch
end;

type WorktreeEvent = record
  case kind : EventKind of
    Attached
    TrustChanged
    RootChanged { old, new, kind: main | worktree }
    Progress { phase: string; percent: integer? }
    Ready { id: string; path: string; base_ref: string }
    OpFailed { op: string; error: string }
    ApplyPreview | ApplyCompleted | ApplyNeedsResolve
end;
```

## 4. 不变量

1. 至多一个 active worktree
2. 逻辑根 = 当前绑定树（Main 或 SessionWorktree）
3. Workspace 拥有 cwd；Agent 不直接 chdir
4. Cancel Workspace op 不会丢 Agent
5. Apply = L1 commits 为主；L2 patch 次；L3 dirty 默认关
6. **L1+L2 同为 Phase4 必达**（D26）
7. isolation 默认 none；create 时可选 worktree 隔离；Subagent 默认 none
8. 托管 `.code888/worktrees/<id>/`（D14）；materializer 默认 auto，linked 优先
9. **路径遍历/symlink 逃逸防护（S1）**：所有路径必须校验在托管目录内
10. **跨进程 advisory lock（S2）**：Create/Remove 操作前获取 `.code888/worktrees/.lock`
11. **结构化错误（S3）**：lifecycle 方法返回 TWorktreeOpFailed（含 recovery 枚举 + conflict[]）
12. **Remove 三级降级（S5）**：libgit2 prune → 强制删 → git CLI --force
13. **碰撞解析（S6）**：超阈值用 name-<uuid8>；lock 内 double-check
14. 任何改动前必须先读此 CONTRACT

## 5. 错误契约

- `WorktreeOpFailed` 必须包含操作名、错误描述、恢复建议枚举（S3 强化）
- 冲突时填充 `Conflicts[]`（TFileConflict[]）并进入 `NeedsResolve` 状态
- 恢复建议枚举 `TWorktreeRecovery`：recNone/recRetryWithForce/recResolveConflicts/
  recEnableDirty/recCheckPermissions/recAttachFirst/recRegisterLifecycle/recVerifyRef
- 父编排层可直接根据 recovery 枚举驱动交互工作流（三仓对照超越点）

## 5a. 安全与并发契约（S1/S2 强化）

- **路径遍历防护（S1）**：所有 worktree 路径必须通过 `IsPathInManagedBase` 校验，
  解析后路径仍须位于 `.code888/worktrees/` 内。对照 opencode FSUtil.contains / grok dunce::canonicalize
- **symlink 逃逸防护（S1）**：托管目录内 symlink 指向外部 = 拒绝
- **跨进程 advisory lock（S2）**：CreateWorktree/RemoveWorktree 在操作前获取
  `.code888/worktrees/.lock` 独占锁（flock LOCK_EX）。
  三仓全缺：codex 无 worktree；opencode 仅进程内 KeyedMutex；grok 明确注释 NOT cross-process

## 5b. Remove 降级与碰撞解析（S5/S6 强化）

- **Remove 三级降级（S5）**：libgit2 prune → 强制删目录（RemoveAll）→ git CLI --force 兜底
  capture-first 顺序：先删文件再 prune 元数据。对照 opencode git worktree remove --force / grok btrfs delete + fallback
- **碰撞解析（S6）**：name→name-2→...→name-20→name-<uuid8>（超阈值随机后缀）
  在 lock 内 double-check。对照 grok resolve_label_collision + auto_label fallback

## 6. 开发契约

- 改前读本 CONTRACT
- 补丁只在现有模块里加字段/方法，绝不跨模块塞逻辑
- 核心能力若在 nextpas.core 更合适，必须反哺

---

本文件作为 workspace/worktree 层稳定契约。
