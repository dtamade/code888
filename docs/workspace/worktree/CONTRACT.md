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
9. 任何改动前必须先读此 CONTRACT

## 5. 错误契约

- `WorktreeOpFailed` 必须包含操作名和恢复建议
- 冲突时进入 `NeedsResolve` 状态

## 6. 开发契约

- 改前读本 CONTRACT
- 补丁只在现有模块里加字段/方法，绝不跨模块塞逻辑
- 核心能力若在 nextpas.core 更合适，必须反哺

---

本文件作为 workspace/worktree 层稳定契约。
