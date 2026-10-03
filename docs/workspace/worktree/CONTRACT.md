# workspace/worktree CONTRACT.md

> code888/workspace/worktree — worktree lifecycle 契约（Phase 0）  
> 决策 **D12 / D13 / D14 / D26**（apply L1+L2 同为 Phase4 必达；isolation 默认 none；托管 .code888/worktrees/；materializer 默认 auto，linked 优先）。

## 1. 模块职责

管理 worktree lifecycle（create/apply/remove/list + 策略 + isolation）。
CLI 面（B172）：`worktree apply <id> [--mode commits|patch|dirty|three_way]`
经 Find + `BindWorktree`（新鲜进程 active 为空，从注册表恢复指定 id 的
active；未知 id 绑定失败）后 `Apply`；缺省 commits（L1 为主）。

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
  apply_mode : ApplyMode     // commits | patch | three_way（S23；dirty 为 L3 内部态）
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
  （B158：linked 树内启动经 `GitMainRoot` common-dir 归一主仓，注册表只在主仓一份）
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
- **可用性判定（B5，永久）**：`ResolveName` 走 `ListWorktrees` 名单成员检查，不用 `LookupWorktree` 异常码——native/libgit2 未命中码曾不一致（core 已对齐 `GitErrorNotFound=-3`，见 ROADMAP B5），名单检查跨后端一致故永久保留不回退（双保险）；名单不可读保守视为未注册，真冲突由后继 `AddWorktree` 诚实失败。

## 5c. 持久化与取消（S4/S7 强化）

- **注册表持久化（S4）**：`.code888/worktrees.json` JSON 存储（TWorktreeStore）
  Load/Save/Upsert/Delete/Find/List/Touch + RebuildFromDisk 兜底恢复。
  CreateWorktree 成功 → 锁内 Upsert（materialize 与 Upsert 同一 `.lock` 临界区——
  锁外 Upsert 时并发 Remove/GC 可插空删同名再建致删后复活；Upsert 读失败
  fail-closed → Create 整体失败 + 清理已落盘树，不留无登记 worktree）；RemoveWorktree 成功 → Delete。
  对照 opencode SQLite ~/.project-directories / grok SQLite ~/.grok/worktrees.db。
  超越：托管在仓库内（.code888/），自包含不依赖家目录；disk-scan 兜底。
  **B24 加固**：`ParseJson` 坏条目压实——解析失败槽位直接丢弃（此前留默认空
  条目污染列表；对照 SQLite 行级完整性粒度：坏行隔离、好行保留、Load 照常成功）。
- **CancelToken（S7）**：`SetCancelToken(IAsyncCancellationToken)` 注入；
  CreateWorktree/RemoveWorktree/Apply 关键阶段 `CheckCancelled`；
  post-materialize cancel 检测（grok 亮点：builder Ok 但 token trip 仍清理）；
  `CleanupAfterCancel` 清理半成品 + prune + store delete

## 5d. GC 与日志（S9/S10 强化）

- **GC（S9）**：`CollectGarbage(maxAgeMs, kinds[], out collected[])` 按 last_accessed + kind 过期清理；
  `ScanOrphans(out orphans[])` 扫描磁盘有但注册表无的 worktree（带 .git 文件）。
  对照 grok gc_worktrees_mgmt + auto_gc + cleanup_orphaned_overlay_snapshots
- **结构化日志（S10）**：`LogEvent(level, event, id, detail)` JSONL 追加到
  `.code888/worktrees.log`。非关键路径，失败不阻塞。
  对照 grok structured logging (level/event/payload)
  超越：日志在仓库内，自包含

## 5e. S11/S12/S13 实现状态

- **L2 patch（S11）**：**已实现** — `git diff <base_ref> HEAD` 生成 patch，存 `.code888/patches/<name>.patch`
  对照 codex apply_patch（文本 patch 提取/应用）。超越：patch 在仓库内自包含，不依赖家目录
  用 git CLI（git diff），与 copy/cow/remove 兜底的 git CLI 路径一致
- **copy materializer（S12）**：**已实现** — `git clone --local`（独立 .git，hardlink 优化）
  对照 grok CreationMode::Standalone。超越：用 git 自带 --local hardlink，无需 core.fs CoW syscall
- **cow materializer（S12cow）**：**已实现** — core.fs `CloneFile`/`CopyTree`（CoW 优先回退）
  反哺 nextPas: `platform_fs_clone_file`（Linux FICLONE / macOS clonefile / 回退 copy）
  对照 btrfs/APFS CoW。超越：跨平台 CoW 抽象，无平台分支
- **subagent worktree 池（S13）**：**已实现** — `CreateSubagentWorktree` + `ListWorktrees` + `FindWorktree`
  主 active 机制保留，子代理 worktree 并行存在（WtKind=wkSubagent），GC 按 kind 过期
  对照 grok WorktreeKind::Subagent。超越：主/子代理分离，主 active 不被子代理抢占
  **池化预研（2026-08-14 对照登记，M8 子代理控制面后移候选）**：
  - **有界预填**：上限 N 个就绪 worktree 常驻（`runtime.subagent_worktree_pool`，M9 env 可覆写），随用随取、异步回填
  - **`.ready → .claimed` 原子认领**：就绪树写 `.ready` marker，认领原子改名 `.claimed`（同目录 rename 原子性）——**marker 置于托管树外**（`.code888/worktrees/.pool/`），不污染树内 git 状态
  - **CreatorPid 保活**：认领者写 `CreatorPid`，与 S14 liveness guard（`IsProcessAlive`）衔接——认领者死亡 → 树回收回池或 GC
  - 与 S2 跨进程 flock（`.code888/worktrees/.lock`）衔接：预填/认领/回填全程持锁短临界

## 5f. S14-S33 深化项实现状态

### S14-S23 第一轮深化（对照三家）
- **GC liveness guard（S14）**：**已实现** — `CreatorPid` + `IsProcessAlive` + `/proc/*/cwd`
  反哺 nextPas：`IsProcessAlive`/`CurrentPid`/`platform_process_signal_pid`（core `3fc357c99`）
  对照 grok live_process_cwds + is_guarded。fail-closed（探活失败保守不误删）
- **auto_gc + 双 throttle（S15）**：**已实现** — `MaybeAutoGc(maxAge, throttleMs, kinds, collected)`
  meta KV stamp 持久化（`GetMeta`/`SetMeta` → `.code888/worktrees.meta.json`）
  对照 grok maybe_auto_gc + META_LAST_AUTO_GC_AT。GC Err 不 stamp；未来 stamp 视为 due
- **per-kind TTL（S16）**：**已实现** — `CollectGarbageEx(default, maxAgeByKind, skipKinds, collected)`
  `TWorktreeKind` 加 `wkManual`（never expire）。`TKindMaxAge` record + `TKindMaxAgeArray`
  对照 grok max_age_by_kind + skip_kinds。effective_max_age 三级优先级
- **接口面 + 日志对称 + version 校验（S17）**：**已实现**
  `IWorktreeRegistry` 接口（List/Find/CollectGarbage/CollectGarbageEx/MaybeAutoGc/RefreshOnBoot）
  `WORKTREE_STORE_SCHEMA_VERSION` 校验。全 op START/OK/ERROR 对称日志
  对照 grok WorktreeRegistry trait + schema_version + structured logging
- **启动对账 refresh（S18）**：**已实现** — `RefreshOnBoot(out TRefreshResult)`
  清理 stale + 报告 orphan + git prune。`TRefreshResult` 结构化报告
  对照 grok rebuild_worktree_db + opencode refreshAfterBoot
- **stale git worktree prune（S19）**：**已实现** — `PruneStaleGitWorktrees`
  `git worktree prune --dry-run -v`（计数）+ `git worktree prune`（清理）
  对照 grok prune_stale_git_worktrees。集成到 RefreshOnBoot
- **ENOSPC 处理（S20）**：**已实现** — `recNoSpace` recovery + `IsEnospcError` + `DiskFreeBytes`
  MaterializeLinked except 捕获 ENOSPC → recNoSpace。`df -B1` 查可用空间
  对照 grok ENOSPC 处理。超越：pre-check proactive 空间检查
- **池化 adopt（S21）**：**已实现** — `AdoptOrphan(id, failed)`
  orphan → store 注册（WtKind=wkUnknown, CreatorPid=0）。幂等 + 安全检查
  对照 grok adopt_orphaned_worktree
- **Snapshot/Rehydrate（S22）**：**已实现** — `SnapshotWorktree` + `RehydrateFromSnapshot`
  `.code888/snapshots/<id>.json`，含 HEAD ref 校验
  对照 grok snapshot_worktree/rehydrate_from_snapshot
  **隔离判据消歧（2026-08-14 登记，P2）**：物理 worktree 隔离已成立（每子代理独立托管树 + 独立 .git 指针）→ **声明不引入** opencode 式私有 gitdir 文件级快照（copied gitdir）；理由 = 多一层 gitdir 副本与现有 `git clone --local` copy materializer 冲突，且托管树外 GC 已覆盖；若未来需要跨机器迁移再另行对照。
- **Apply 三方合并（S23→S24）**：**已实现（S24 补完 S23 占位）**
  原 S23 仅"取 diff --name-only"，直接返回 True 占位
  S24 补 `DoThreeWayMerge`：
  - `git show <base>:<path>` → base；worktree file = ours；`git show HEAD:<path>` → theirs
  - `git merge-file --diff3 ours base theirs`（exit 0=干净 1=冲突 >1=错误）
  - 冲突填 `TFileConflict[Path/BaseRef/OursRef/TheirsRef/ConflictType]`
    ConflictType: modify/modify, add/modify, delete/modify, add/add
  - 有冲突 → recResolveConflicts，填 `AFailed.Conflicts`
  对照 grok apply_three_way_merge（git merge-file --diff3）。D26 Apply 策略补齐

### S25-S33 第二轮打磨（审查发现）
- **Save/LogEvent/SetMeta 原子化（S25）**：**已实现**
  `WriteFileText` → `WriteAtomic`（tmp + rename，防半写）
  `StringToBytes` helper：string → TBytes
  LogEvent 加 `worktrees.log.lock` flock 序列化 append
  修复 CONTRACT §5c 声称 WriteAtomic 但代码未实现的失真
- **Upsert/Delete 返回值检查（S26）**：**已实现**
  6 处丢失返回值：清理/辅助路径记 WARN 不阻塞；adopt/rehydrate 核心路径返回失败
- **ResolveName 异常反逻辑修复（S27）**：**已实现**
  原 except 直接 Exit 视为"可用"——任何 IO/权限错误被误判
  修复：`on EGitError do if ErrorCode <> -3 (ENOTFOUND) then raise; Exit`
  非 EGitError 异常保守 raise
- **Apply/SnapshotWorktree 加锁（S28）**：**已实现**
  原 Apply/SnapshotWorktree 未加锁 → 与并发 Remove/GC 竞争
  AcquireLock + try-finally 保护所有写状态操作
- **空 except 块治理（S29）**：**已实现**
  12+ 个空 except 块改为 `on E: Exception do LogEvent('DEBUG/WARN', ...)` 不阻塞
  已治理：RemoveWithLibgit2/ForceRm/GitForce/HeadCommit/Cow/Copy rev-parse
- **接口面扩展 II（S30）**：**已实现**
  新 `IWorktreeLifecycleExt` 接口（SetCancelToken/CreateSubagentWorktree/
  AdoptOrphan/SnapshotWorktree/RehydrateFromSnapshot/IsEnospcError/
  DiskFreeBytes/PruneStaleGitWorktrees/GetActiveName/GetActivePath）
  TWorktreeLifecycle 实现 IWorktreeLifecycle + IWorktreeRegistry + IWorktreeLifecycleExt 三接口
  对照 grok 单一 trait 全方法集，code888 三层接口按职责分层
- **进度事件（S31）**：**deferred** — 父模块 TWorkspace 职责
  worktree lifecycle 通过 LogEvent 提供阶段信号，父层消费并 `MakeWorktreeProgressEvent` 发射
  ARCHITECTURE L83 ApplyPreview 同属父层职责
- **文档纠偏（S32）**：**已实现**
  - CONTRACT §5f S23 占位失真修复 → S24 补完
  - ARCHITECTURE.md ApplyMode 补 amThreeWay
  - focused-gate.md 测试矩阵扩展（32 → 50+ 用例覆盖 S12-S30）
- **macOS libproc + 非 Linux IsWorktreeInUse（S33）**：**已实现**
  non-Linux 平台 `IsWorktreeInUse` 返回 True（fail-closed 保守，不误删）
  macOS 可扩展 `libproc` 实现（占位留 hooks）

### S34-S35 第三轮审查（fail-closed + silent except）
- **HEAD ref 校验 fail-closed 链式（S34）**：**已实现（审查发现真 bug）**
  SnapshotWorktree git rev-parse 失败时不再写空 HeadRef snapshot（→ 失败 recVerifyRef）
  RehydrateFromSnapshot 看到 snapshot 空 head_ref 失败（legacy/corrupted）
  RehydrateFromSnapshot 当前 git rev-parse 失败时不再放行（→ 失败 recVerifyRef）
  修复链式 fail-open：snapshot git 失败 → 空 head_ref → rehydrate 静默跳过校验
- **silent except 补 LogEvent（S35）**：**已实现**
  Load/Save/ScanOrphans/GetMeta/AcquireLock silent except 加 LogEvent（WARN/DEBUG）
  异常 message 落到 `.code888/worktrees.log` 可观测；
  补 store.pas uses nextpas.core.exception（原缺）

### S37-S38 第四轮审查（状态机安全 + 可观测性）
- **Dispatch 状态回滚防状态机卡死（S37）**：**已实现（审查发现真 bug）**
  case 块无 try-except 保护，lifecycle 抛非预期异常时 FState 卡在
  wsCreatingWT/wsApplying/wsRemoving 等 transient 状态，CanDispatch 拒绝
  后续 op，状态机不可恢复。
  修复：try-except 包裹 case 块，保存 OldState，异常时 FState := OldState
  + Fail 记录事件（不 re-raise，返回 False 转为 op 失败）
  补 workspace.pas uses nextpas.core.exception
- **TWorkspaceSnapshot 加 PendingWt 字段（S38）**：**已实现**
  Snapshot 原不含 PendingWtId/Path/BaseRef，caller 看到 wsCreatingWT
  但无法知道哪个 worktree 在创建中。
  修复：TWorkspaceSnapshot 加三个 pending 字段 + Snapshot 填充 +
  BindWorktree 路径补清空 pending（原 unbind 清、bind 不清）

### S39 守卫纯面拆分（N5；`code888.workspace.worktree.guard` 单源）

- `ResolveGuardPath` + 托管前缀双参判定 `IsPathInManagedBase(AManagedBase, APath)` +
  `IsEnospcError` + `DiskFreeBytes(ARepoRoot, APath)` 实现单源 =
  `code888.workspace.worktree.guard`（ws-base 叶；仅 `nextpas.core.*` + `permission`
  前缀原语 + `worktree.util` 工具路径单源，永不反指 `worktree`）；
  `TWorktreeLifecycle.IsPathInManagedBase` 经 `EnsureManagedBase` 组装基址后委托，
  `TWorktreeExtImpl.IsEnospcError`/`DiskFreeBytes` 仅 `inline` 薄转发（含 `FOwner=nil` 守卫）。
- 保留/拆分：实例方法签名恒同（纯面为新增双参形）；S1/S20 语义不变；门测定点不变。

## 6. 开发契约

- 改前读本 CONTRACT
- 补丁只在现有模块里加字段/方法，绝不跨模块塞逻辑
- 核心能力若在 nextpas.core 更合适，必须反哺
- 反哺落地（B159 登记，B160 已合入 core 主线 `b17d4f9e`）：core libgit2 `AddWorktree`
  忽略 `ARef`（nil opts；native 后端校验）——revparse+peel 定 commit、缺失建分支、
  经 `git_worktree_add_options` 传入；合入后主线验证 core 门测 `test_git` 21/0 +
  `test_git_pure_manager` 18/0，code888 `test-git` 27/0 + `test-worktree` 53/0；
  worktree 与分支已清理；
  当前产品边界 `MaterializeLinked` ref 预校验兜底保持，后端对齐合入后可退役

---

本文件作为 workspace/worktree 层稳定契约。
