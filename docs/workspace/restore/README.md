# workspace/restore/README.md

> **状态**：M7 DONE（S1-S7）· 门测 `make test-workspace` · 权威 [`CONTRACT`](./CONTRACT.md) · 进度 [`../../plans/ROADMAP.md`](../../plans/ROADMAP.md) §1.3
> code888/workspace/restore — 会话 → 工作树恢复装配（M7×D19）

## 1. 模块职责

`workspace/restore` 负责 **会话 → 工作树恢复装配**（`RestoreSessionWorkspace`）：给定 `TSession` 的 `Root` / `BoundWorktreeId` / `ProjectId`，只读查询 `worktree.store` 注册表与 `workspace/git` 的 `OpenRepository` 适配，重建可绑定的工作树逻辑根，供 `cli -r` / TUI `Resume` 复用。**不创建新树、不改 sessions、不 chdir**。

核心职责：

1. **主仓根恢复** — 以 `Session.Root` 原样 Attach（`TWorkspace.Create` + `woAttach Path=Root`），失败映射为可用 `AError`；注册表查询另用 `GitMainRoot` 归一后的主仓根（linked 树内恢复不读错位置）。
2. **绑定恢复** — 只读 `TWorktreeStore.Find(BoundWorktreeId)`，存活且托管树目录存在则 `woBindWorktree(TargetId+Path)` 注入托管树路径；失效（未注册/目录失踪）则保持主仓根并附 `ANote` 显式告知。
3. **只读查询** — 不注入完整 `IWorktreeLifecycle`，不执行 `CreateWorktree` / `Apply`；Store 只读，git 仅 `OpenRepository` 适配。
4. **输出分离** — 成功返回 `TWorkspace`（调用方 `Free`），失败返回 `False + Error`；成功时 `ANote` 可携带降级提示。

**不做**：

- 创建/删除 worktree（属 [worktree/](../worktree/README.md)）
- 直接链 libgit2（经 [git/](../git/README.md) 适配）
- 权限裁决（属 [permission/](../permission/README.md)）
- 拥有 cwd / 逻辑根（属 [父 workspace](../README.md)）
- 落盘新绑定（由调用方经 `workspace.Dispatch(BindWorktree)` 落不变量 11）

---

## 2. 核心概念

### 2.1 RestoreSessionWorkspace

```pascal
function RestoreSessionWorkspace(const Sess: TSession; out Ws: TWorkspace;
  out AError, ANote: string): Boolean;
```

- 输入：`TSession` 快照（`Root` 必填，空 → `AError`）
- 输出：`Ws` 就绪（`wsBoundMain` 或 `wsBoundWorktree` + `Root=托管树路径`），`ANote` 绑定失效降级提示；失败 `Ws=nil + AError`。

### 2.2 适配层

`AttachFuncOpenRepository` 将 `OpenRepository` 异常通道转为 `TAttachFunc` 布尔 shapes，适配留在本层（git 子模块不反向 `uses` 父层）。

### 2.3 与逻辑根的关系

- restore **不拥有** cwd；成功后逻辑根由返回的 `Ws.Root` 体现，调用方决定是否 `SetLogicalRoot`。
- 绑定注入优先使用 `BoundWorktreeId` 对应的注册表 `Path`（`woBindWorktree` 显式 `Path` 优先）。

---

## 3. 公开入口

| 入口 | 说明 |
|------|------|
| `RestoreSessionWorkspace` | 会话 → 工作树恢复装配；详见 [CONTRACT](./CONTRACT.md) |

完整不变量见 **[CONTRACT.md](CONTRACT.md)**。架构见 **[ARCHITECTURE.md](ARCHITECTURE.md)**。

Unit：`code888.workspace.restore`。

---

## 4. 典型用法

### 4.1 CLI -r 恢复

```pascal
var
  Ws: TWorkspace;
  Err, Note: string;
begin
  if RestoreSessionWorkspace(Sess, Ws, Err, Note) then
  try
    WriteLn('workspace: attached ', Ws.Root, ' (', WorktreeStateToStr(Ws.State), ')');
    if Note <> '' then
      WriteLn('workspace: ', Note);
  finally
    Ws.Free;
  end
  else
    WriteLn('workspace: unavailable: ', Err);
end;
```

### 4.2 TUI Resume

```pascal
// TRuntimeBridge.NewBound 内同步调用 RestoreSessionWorkspace；
// 成功 → Ws 存桥上并渲染 ws=bound_worktree；失败 → Ws=nil + error 段提示，会话仍可用
```

---

## 5. 依赖与边界

```
session ──┐
          ├─► restore ──► workspace (TWorkspace + TAttachFunc适配)
worktree.store ─┘                │
                                 ├─► git/OpenRepository (适配)
                                 └─► core.git (经 git 门面)
```

| 邻模块 | 方向 | 说明 |
|--------|------|------|
| [父 workspace](../README.md) | ← 调用 | 提供 TWorkspace 装配 |
| [git/](../git/README.md) | → 只读 | OpenRepository 适配 |
| [worktree/](../worktree/README.md) | → 只读 | Store Find 查询 |
| `session` | → 只读 | Root / BoundWorktreeId |
| `nextpas.core.git` | ↓ | 经 git 适配间接 |

**依赖方向**：restore → session + workspace + workspace/git + worktree.store，禁止反向依赖。

---

## 6. 相关文档

| 文档 | 用途 |
|------|------|
| [CONTRACT.md](CONTRACT.md) | 公开接口、不变量 |
| [ARCHITECTURE.md](ARCHITECTURE.md) | 位置、数据流、邻接 |
| [tests/focused-gate.md](tests/focused-gate.md) | 恢复装配门测 |
| [../README.md](../README.md) | 父编排与逻辑根 |
| [../git/README.md](../git/README.md) | 只读门面 |
| [../worktree/README.md](../worktree/README.md) | worktree 托管与 Store |
| [../../session/README.md](../../session/README.md) | 会话落盘 D19 |
| [../../design-conventions.md](../../design-conventions.md) | D15–D16 逻辑根/Cancel |
| [../../module-registry.md](../../module-registry.md) | L3 登记 |
