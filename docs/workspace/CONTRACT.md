# workspace CONTRACT.md

> code888/workspace — Workspace 域契约（Phase 0）

## 1. 模块职责

管理 workspace 身份、git + worktree 生命周期、权限裁决。

## 2. 公开接口

```pascal
type WorkspaceCommand = record
  op : WorktreeOp
  name : string
  ref : string
  materializer : string
  apply_mode : ApplyMode
end;

type WorkspaceEvent = record
  case kind : EventKind of
    Attached
    TrustChanged
    RootChanged { old, new, kind: main | worktree }
    Progress { phase: string; percent: integer? }
    Ready { id: string; path: string; base_ref: string }
    OpFailed { op: string; error: string }
    ApplyPreview | ApplyCompleted | ApplyNeedsResolve
end;

type WorkspaceSnapshot = record
  root : Path
  state : WorktreeState
  git_root : Path
end;

## 6. 开发示例

```pascal
command := WorkspaceCommand{
  op: "Attach",
  name: "main-worktree"
}
```
```

## 3. 不变量

1. 逻辑根 = 当前绑定树
2. Workspace 拥有 cwd；Agent 不直接 chdir
3. Subagent 默认 isolation = none（D12 / D26）
4. Apply = L1 commits 为主；L2 patch 次；L3 dirty 默认关
5. **L1 + L2 同为 Phase4 必达**（D26）；细节见 `workspace/worktree` CONTRACT
6. 托管 worktree 于项目内 `.code888/worktrees/<id>/`（D14 / D26）
7. 任何改动前必须先读此 CONTRACT

## 4. 开发契约

- 任何改动前必须先读此 CONTRACT
- 补丁只能在现有模块里加字段/方法，绝不跨模块塞逻辑
- 核心能力若在 nextpas.core 更合适，必须反哺

---

本文件作为 workspace 域稳定契约。后续所有模块契约都必须与此对齐。