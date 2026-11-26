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
    StatusChanged   // 状态机迁移（wekStatusChanged；实现齐全）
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
   **H9（2026-11-26 全仓审查，GC 自死锁）**：`CollectGarbage` 先
   `AcquireLock(LockFile)` 拿跨进程 flock，再对每个过期条目调 `RemoveWorktree`
   —— 而后者**再次** `AcquireLock` 同一把 flock。`flock(LOCK_EX)` 对同进程的
   第二次 open 是**阻塞**的 ⇒ 只要存在过期条目，GC 就在第二次 flock 永久阻塞，
   `.lock` 永不释放，之后 Create/Remove/Apply 全部挂死（S7 取消令牌也检查不到，
   因为它只在拿到锁后检查）。修法：抽 `RemoveWorktreeLocked`（不取锁实现体），
   公开 `Remove` 取锁后转发，GC 直接调 Locked。
   门：`TestGCExpiredEntryNoSelfDeadlock`（过期 + creator 已死 ⇒ GC 必须返回；
   **旧实现该门 60s 超时 RC=124**，负控同样 RC=124 重现）。
   > 门测踩坑：条目时间戳必须是 **wall-clock** 且早于
   > `WORKTREE_WALL_CLOCK_CUTOFF_MS` 一分钟以上——设成 `1` 会被「tick 旧档
   > 祖父化」跳过，GC 根本不走到删除步（门假绿）。
   **H10（2026-11-26 全仓审查，主分支静默污染）**：L1 commits **必须提交到
   工作树自己的分支**。旧实现用 `FWtExt`（`FRepo as IGitWorktreeExt`，而
   `FRepo` 是 `GitMainRoot` 打开的**主仓**）直接 `CommitOnHead`，且与 L2 不同
   **不校验 `FActivePath`** ⇒ 无活动绑定时把主工作树里所有已 staged 的无关
   改动提交到主仓当前分支（生成 `code888 apply (L1 commits)`），工作树零提交。
   修法：① 无活动绑定即 fail-closed（`recAttachFirst`）；② 提交改走
   `git -C <FActivePath> commit`（CLI 语义正确：工作树提交不动主仓 HEAD）。
   **实测边界**：即便在**工作树路径**另开 core 仓库句柄，其 `CommitOnHead`
   仍会让主仓 HEAD 前进（libgit2 侧 worktree index/HEAD 解析，属 core 域）——
   故本层不用该 API，改用 CLI，并已把该发现记录为待反哺 core 项。
   门：`TestApplyCommitsDoesNotCommitMainRepo`（无绑定 fail-closed + 有绑定
   时主仓 HEAD 不前移）与改写后的 `TestApplyL1Commits`（提交消息落在工作树
   分支、主仓仍是 seed）。
5. **L1 + L2 同为 Phase4 必达**（D26）；细节见 `workspace/worktree` CONTRACT
6. 托管 worktree 于项目内 `.code888/worktrees/<id>/`（D14 / D26）
7. **worktree trust 沿主仓根继承**（2026-08-14 对照登记）：绑定 worktree 时 trust 从主仓（`.git` 指针文件 `gitdir: ` 行回解主仓，**零 git 调用**）继承——不在 worktree 内重建信任源；**拒绝** folder_trust 自研（codex 主仓信任继承语义，code888 以「读 .git 指针文件」纯文本解析实现，维护 core-only 纪律）
8. **项目 config.toml 在 worktree 内生效**：`<worktree>/.code888/config.toml` 参与层链（环境 > --config > 项目级 > 用户级），与主仓配置同层级
9. **hooks 取主仓仓库层**：workspace 事件（`attached`/`trust_changed`/…）的仓库层 hook 配置以**主仓**为准，worktree 不重复注册
10. 任何改动前必须先读此 CONTRACT
11. **woBindWorktree 恢复路径注入**（2026-08-16，M7×D19 刀 2）：`Command.Path` 非空时优先作为绑定后逻辑根（恢复已有托管树场景，不经过 CreateWorktree）；否则用创建流程 pending 路径；两者皆空保持主仓根。状态迁移不变（纯数据面根更新）。**D2 咽喉校验**：显式 `Path` 须绝对路径 + 已知 `FGitRoot` 时须落其内（`..`/逃逸 fail-closed，返 False + `OpFailed` 事件，状态不变）；存在性由调用方（restore）前置检查，不在本咽喉。
12. **worktree op 标签文面单源**（2026-10-16，R831）：`code888.workspace.worktree` 接口新增 6 个 op 标签常量 —— `kWorktreeOpCreateWorktree` / `kWorktreeOpRemoveWorktree` / `kWorktreeOpApply` / `kWorktreeOpAdoptOrphan` / `kWorktreeOpSnapshotWorktree` / `kWorktreeOpRehydrateFromSnapshot`。此前 `MakeFailed` / `CheckCancelled` / `AFailed.Op` 处 79 处手写 op 字面量全部收敛为常量引用（字节文本零变），单次使用的 `'CreateSubagentWorktree'` / `'BindWorktree'` 保持字面量。**为什么是契约**：`TWorktreeOpFailed.Op` 经 `MakeWorktreeOpFailedEvent` 上浮到父编排层事件、并拼进人类可读消息（`Op + ': ' + Error`），是对外文面；手写漂移即事件面漂移。测试双保险：`tests/workspace/test_worktree.lpr` 钉 6 常量全文 + 6 条真实失败腿的 `Failed.Op` 归属（failing-first 红转绿）。

## 4. 开发契约

- 任何改动前必须先读此 CONTRACT
- 补丁只能在现有模块里加字段/方法，绝不跨模块塞逻辑
- 核心能力若在 nextpas.core 更合适，必须反哺

## 5. 实现记录

### M6 编排层（2026-08-02）

unit `code888.workspace`（~500 行）实现纯逻辑编排层：

- **状态机**：`TWorktreeState`（9 态）× `TWorkspaceOp`（9 op）`CanDispatch` 转换表（fail-closed：非法 op×state -> OpFailed）
- **Command/Event 总线**：FIFO 队列，可回放；失败事件含 `op+error+recovery`（D7.6）
- **TWorkspace 编排器**：`Dispatch(Cmd)` 校验→分派→产生 Event；`PopEvent`/`ClearEvents`
- **逻辑根**：Attach/Bind/Unbind/Remove 后自动更新；Agent 不 chdir（D7.1-3）
- **CancelOp 双向分离**（D16）：CreatingWT→中止+清理半成品（不杀 Agent）；Applying→留 bound（不自动 Remove）；Removing→留 bound_wt（不推进 Agent）；无在途→幂等 no-op
- **IWorktreeLifecycle 接口注入**：nil=stub（所有 worktree op 返回 OpFailed "lifecycle not available"）；实现由 worktree 子模块提供（core.git 写能力反哺后填充）
- **TAttachFunc 回调注入**：nil=stub（Attach 返回 OpFailed "attach handler not registered"）；实现由上层调用 `code888.workspace.git.OpenRepository`
- **L3 dirty 默认关**（D26）：SyncDirty -> OpFailed "L3 dirty mode disabled by default"
- **Apply 冲突检测**：lifecycle.Apply 返回 False 且 Error 含 "conflict" -> NeedsResolve；否则 -> OpFailed

三仓对照超越点：
- codex/grok/opencode **均无**显式状态机 + 事件总线 + CancelOp 双向分离
- codex 让 agent 自己 chdir；code888 禁止（逻辑根唯一所有权）
- grok 有 worktree+apply 但命令式调用，无 FIFO 事件可回放

门测 **56** 绿（枚举编解码往返 + CanDispatch 全组合 + Command/Event 构造 + stub/mock 路径 + 状态机转换 + CancelOp 语义 + 非法 op×state + FIFO + 完整生命周期 + S8 事件序列化 + S31 进度弧 + S37 回滚 + S38 pending 可见性 + hooks 接线 + D2 绑定咽喉 + 恢复路径注入）。

core.git 阻塞：worktree lifecycle 实际 IO（create/remove/apply）需 core.git 补 worktree/commit-create/branch-create/diff facade（反哺候选）。

---

本文件作为 workspace 域稳定契约。后续所有模块契约都必须与此对齐。
## hooks 接线（M10 S3）

- `SetHookRegistry(hooks)`：注入 hooks 注册表（不 owns；nil=关闭，默认零行为变化）
- `Emit` 是全部 workspace 事件的唯一入口；触发 `htWorkspaceEvent`，kind = 事件名（`attached`/`trust_changed`/`status_changed`/…），payload = 序列化事件；Session=nil（workspace 无会话引用）
