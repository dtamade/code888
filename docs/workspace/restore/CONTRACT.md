# workspace/restore CONTRACT.md

> code888/workspace/restore — 恢复域契约（M7×D19）

## 1. 职责

会话 → 工作树恢复装配（`RestoreSessionWorkspace`）：给定时会话的 `BoundWorktreeId` / `Root` / `ProjectId`，解析并重建可绑定的工作树逻辑根，供 cli `code888 -r` / TUI `Resume` 复用。只读查询 `worktree.store` 注册表与 `workspace/git` 的 `OpenRepository` 适配，不创建新树。

## 2. 公开接口

```pascal
function RestoreSessionWorkspace(const Sess: TSession; out Ws: TWorkspace;
  out AError, ANote: string): Boolean;
// 成功：Ws 就绪（wsBoundMain / wsBoundWorktree），ANote 可为绑定失效提示（ghost）；
// 失败：False + AError（root 空 / 非 git / Attach 失败），Ws=nil；
// ghost / 非 git / 空 Root 均在此契约显式覆盖（ARCHITECTURE §8）。
```

## 3. 不变量

1. 只读：不 `CreateWorktree` / 不改 `sessions` / 不 chdir，cwd 仍由 `workspace` 拥有。
2. 输入为 `TSession` 快照（`BoundWorktreeId`/`Root`/`ProjectId`），输出为 `TWorkspace` 实例 + `AError`/`ANote`，失败返回 `False`（上层显式告知，不抛）。
3. ghost/非 git/空 Root 全覆盖：`BoundWorktreeId` 失效→`True`+`wsBoundMain`+`ANote` 降级；非 git→`False`+`AError`；空 Root→`False`+`AError='session has no logical root'`。
4. 依赖通过参数注入：`IWorktreeStore` 只读查询，`IGitManager` 仅 `OpenRepository` 适配（bridge §4 允许的 git facade）。
5. 无独立持久：结果不落盘，由调用方经 `workspace.Dispatch(BindWorktree Path=...)` 落 `woBindWorktree`（CONTRACT §3 不变量 11）。
6. 跨模块方向朝内：`restore → session + workspace + workspace/git + worktree.store`，禁止反向依赖。
