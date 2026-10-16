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
   注册表命中但托管树目录失踪按 ghost 同口径降级（`wsBoundMain`+`ANote`，不悬空逻辑根）。
   Store 查询用 `GitMainRoot` 归一后的主仓根（linked 树内 `Session.Root` 指向托管树时
   注册表仍只在主仓一份；归一失败回 `Session.Root`）；Attach 仍用 `Session.Root` 原样，
   不因归一篡改 worktree 内会话的逻辑根语义。
4. 依赖通过参数注入：`IWorktreeStore` 只读查询，`IGitManager` 仅 `OpenRepository` 适配（bridge §4 允许的 git facade）。
5. 无独立持久：结果不落盘，由调用方经 `workspace.Dispatch(BindWorktree Path=...)` 落 `woBindWorktree`（CONTRACT §3 不变量 11）。
6. 跨模块方向朝内：`restore → session + workspace + workspace/git + worktree.store`，禁止反向依赖。
7. **ghost 三分型（D2 冻结，D1 补刀细化文件占位）**：`ANote` 带稳定前缀——
   `ghost: not-registered`（注册表无此 id）、`ghost: dir-missing`（条目在但目录失踪）、
   `ghost: worktree-mismatch`（目录在但缺 `.git`/HEAD，或路径为文件占位）。
8. **trust 不恢复（D2 裁决）**：恢复后恒 `tlUntrusted`；生效档位由调用方经
   `ConfirmTrustedProfile/ResolveTrustedProfileOverride` 另行确认（见 `tui.launch.policy`）。
   意图：fail-closed，恢复链路不猜信任。
9. **句柄验证-使用分离（D2 冻结残留）**：`AttachFunc` 打开即弃句柄，后续操作重开；
   删仓竞态窗口由 Attach 失败 + `DoBindWorktree` 咽喉校验收束，不复用句柄（保持适配层无状态）。

## 7. R751 恢复五字面单源（2026-10-15；只增不改旧节）

> 范围：`workspace.restore` 五字面手写（`session has no logical root` 空根一腿 + `attach failed` 一腿 + `bind failed for bound worktree ` 前缀一腿 + `empty start path` 一腿 + `not a git repository: ` 前缀一腿），改词须五改。收敛：立本单元 `kRestoreNoRootText`/`kRestoreAttachFailedText` 双叶常量 + `kRestoreBindFailedPrefix`/`kRestoreEmptyStartText`/`kRestoreNotGitPrefix` 三前缀唯一文本环 + `RestoreNoRootText`/`RestoreAttachFailedText`/`RestoreBindFailedText`/`RestoreEmptyStartText`/`RestoreNotGitText` 五纯函数（同单元内，零新依赖边），五腿同词消费 + 门测 workspace 直测一腿（`test_workspace` +1：五纯面全串钉住）；wire 零变 + 钉住腿（改词即红）；回归即门。

- 落点：workspace 单模块（src 单文件 restore + tests 单文件 test_workspace + CONTRACT R751 + focused-gate R751 注记；server/runtime/cli/tools/tui/protocol/session 零改动；core 零改动）。
- 门测：`test_workspace` 全绿 + check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## R754 幽灵分类文案单源（2026-10-15；只增不改旧节）

> 范围：`workspace.restore` ClassifyGhostEntry 五腿 `'ok'/'dir-missing'/'worktree-mismatch'` 手写（三处返回 + 一处比较 + 一处结果赋值，共享三分型），改词须五改。收敛：立本单元 `kGhostOkText`/`kGhostDirMissingText`/`kGhostMismatchText` 三叶常量唯一文本环 + `GhostOkText`/`GhostDirMissingText`/`GhostMismatchText` 三纯函数（同单元内，零新依赖边），五腿同词消费 + 门测 workspace 直测一腿（`test_workspace` +1：三纯面全串钉住）；wire 零变 + 钉住腿（改词即红）；回归即门。

- 落点：workspace 单模块（src 单文件 restore + tests 单文件 test_workspace + CONTRACT R754 + focused-gate R754 注记；server/runtime/cli/tools/tui/protocol/session 零改动；core 零改动）。
- 门测：`test_workspace` 全绿 + check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## R755 幽灵附注文案单源（2026-10-15；只增不改旧节）

> 范围：`workspace.restore` RestoreSessionWorkspace 双腿 `'ghost: …'` 手写（存活失效一腿 + 未注册一腿，共享前缀/中缀），改词须两改。收敛：立本单元 `kGhostPrefix`/`kGhostBoundInfix` 双叶常量唯一文本环 + `GhostNoteText`/`GhostNotRegisteredText` 双纯函数（同单元内，零新依赖边），两腿同词消费 + 门测 workspace 直测一腿（`test_workspace` +1：双纯面全串钉住）；wire 零变 + 钉住腿（改词即红）；回归即门。

- 落点：workspace 单模块（src 单文件 restore + tests 单文件 test_workspace + CONTRACT R755 + focused-gate R755 注记；server/runtime/cli/tools/tui/protocol/session 零改动；core 零改动）。
- 门测：`test_workspace` 全绿 + check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## R771 校验文件名双叶单源（2026-10-16；只增不改旧节）

> 范围：`workspace.restore` ClassifyGhostEntry 双腿 `'.git'` / `'HEAD'` 手写（存在校验两处），改名须两改。收敛：立本单元 `kRestoreGitFileName` / `kRestoreHeadFileName` 双叶常量唯一文本环，双腿同词消费 + 门测 workspace 直测一腿（双常量全串钉住）；wire 零变 + 钉住腿；回归即门。

- 落点：workspace 单模块（src 单文件 restore + tests 单文件 test_workspace + CONTRACT R771 + focused-gate R771 注记；server/runtime/cli/tools/tui/protocol/session 零改动；core 零改动）。
- 门测：`test_workspace` 60/0/0 + check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## 4. 咽喉校验（D2，`DoBindWorktree`）

`TargetId` 非空 + `Path` 非空时：`Path` 须绝对路径 + `DirectoryExists` +
已知 `FGitRoot` 时须落其内（`..`/symlink 逃逸 fail-closed，返 False + `OpFailed` 事件）。
`FGitRoot` 未知时只做绝对+存在两项。调用方（restore）的前置检查不替代本咽喉。
