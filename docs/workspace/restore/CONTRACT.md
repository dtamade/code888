# workspace/restore CONTRACT.md

> code888/workspace/restore — 恢复域契约（M7×D19）

## 1. 职责

会话 → 工作树恢复装配（`RestoreSessionWorkspace`）：给定时会话的 `BoundWorktreeId` / `Root` / `ProjectId`，解析并重建可绑定的工作树逻辑根，供 cli `code888 -r` / TUI `Resume` 复用。只读查询 `worktree.store` 注册表与 `workspace/git` 的 `OpenRepository` 适配，不创建新树。

## 2. 公开接口

```pascal
function RestoreSessionWorkspace(const ASession: TSession; const AStore: IWorktreeStore;
  const AGit: IGitManager): string; // 返回逻辑根（主仓根或托管树路径），''=不可恢复
procedure RequireRestoreDeps(const AStore, AGit); // 缺依赖 raise EInvalidArgument
```

## 3. 不变量

1. 只读：不 `CreateWorktree` / 不改 `sessions` / 不 chdir，cwd 仍由 `workspace` 拥有。
2. 输入为 `TSession` 快照（`BoundWorktreeId`/`Root`/`ProjectId`），输出为逻辑根字符串，失败返回 ''（上层映射为 `OpFailed`）。
3. 依赖通过参数注入：`IWorktreeStore` 只读查询，`IGitManager` 仅 `OpenRepository` 适配（bridge §4 允许的 git facade）。
4. 无独立持久：结果不落盘，由调用方经 `workspace.Dispatch(BindWorktree Path=...)` 落 `woBindWorktree`（CONTRACT §3 不变量 11）。
5. 跨模块方向朝内：`restore → session + workspace + workspace/git + worktree.store`，禁止反向依赖。
