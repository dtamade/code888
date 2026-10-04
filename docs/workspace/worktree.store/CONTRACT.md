# worktree.store CONTRACT.md

> code888/workspace.worktree.store — 注册表持久化契约（L3，S4）
> Truth **source-contract**。

## 1. 模块职责

`.code888/` 内自包含持久化：注册表读写、disk-scan 重建、按 kind GC、orphan 扫描、
结构化日志、meta KV、快照/恢复、三方对账。崩溃不损坏（WriteAtomic），坏条目压实（Load 照常 True）。

## 2. 公开表面

```pascal
const WORKTREE_STORE_SCHEMA_VERSION = 1;
type TWorktreeKind = (wkUnknown, wkMain, wkSubagent, wkFork, wkManual);
type TWorktreeEntry = record Id, Path, BaseRef, Materializer: string;
  CreatedAt, LastAccessedAt: UInt64; WtKind: TWorktreeKind; CreatorPid: Int32; end;
type TKindMaxAge / TRefreshResult / TWorktreeSnapshot = ...;  // 见源码
type TWorktreeStore = class ... // Load/Save/Upsert/Delete/Find/List/Touch/
//  RebuildFromDisk/CollectGarbage(+Ex)/ScanOrphans/LogEvent/GetMeta/SetMeta
type IWorktreeRegistry = interface ... // List/Find/GC/GCEx/MaybeAutoGc/RefreshOnBoot
```

## 3. 不变量

1. **版本门**：JSON 无 version 或 version ≠ 1 → `Load` False（迁移靠版本号，不静默兼容）。
2. **坏条目压实**：id/path 皆空 → 剔除，`Load` 仍 True（好条目不受牵连）。
3. **缺省宽容**：其余缺失字段走缺省（kind 未知→wkMain，数字→0），旧文件可读。
4. **原子写**：`Save` 经 WriteAtomic（临时文件 + rename），半写不可见。
5. **meta 缺键**：`GetMeta` 缺键/坏文件 → `''`，不抛异常。
6. **失败语义**：`Load`/`Save` 异常 → 记 WARN 日志 + False（S35：caller 看返回值，不吞无声）。
   `Upsert` 读失败 fail-closed：`Load` False 即直接 False + `STORE_UPSERT_LOAD_EX` WARN，
   不静默覆空表（读失败 + Save 成功即全表丢失一条；读-改-写唯读可降级，写不可）。
7. **GC 安全**：`Touch` miss → False；liveness 判定由调用方经 `worktree.util` 扫描（空扫描 False 熔断见 util CONTRACT §4）。
8. **meta_version 兼容与迁移**：`GetMeta(meta_version)` 无文件/无键/非法（含负数钳 0）→ `'0'`（旧档缺省 0 兼容读）；首个 `SetMeta` 在锁内读旧版 OldVer（缺省/损坏按 0）→ NewVer=OldVer+1 落盘，损坏重建 OldVer 归 0 并记 DEBUG（META_PARSE_EX）。
9. **SetMeta 原子 CAS**：`SetMeta` 持 `WORKTREE_META_LOCK_NAME` OpenLocked 排他锁（内核 flock 阻塞排队，用户态仅对瞬时失败指数退避重试，总预算 `WORKTREE_META_LOCK_MAX_WAIT_MS`），锁内仅读-改-写 + `WriteAtomic` 落盘（META_CAS/META_PARSE_EX 日志释锁后补记，不放大临界区）；并发 `SetMeta` 互斥序列化、零丢更新；每次版本 +1 并记 DEBUG（META_CAS，含 key/old_ver/new_ver/rebuilt）；预算耗尽/锁不可用才记 WARN（META_LOCK_EX，含 waited_ms），mkdir/save 异常记 WARN（META_SAVE_EX），均不抛异常。
10. **版本保留字**：`WORKTREE_META_VERSION_KEY` 只由 CAS 递增维护；`SetMeta` 外部直写该键一律拒绝（记 DEBUG META_VERSION_GUARD，不落盘），调用方不得依赖直写生效。
11. **主表跨进程锁**：`Upsert/Delete/Touch/CollectGarbage/RebuildFromDisk` 落盘段持 `worktrees.store.lock`（`OpenLocked` 排他，预算 `WORKTREE_STORE_LOCK_MAX_WAIT_MS=30000`，瞬时失败指数退避封顶 100ms）；锁内仅读-改-写 + `WriteAtomic`；拿不到锁记 WARN（`STORE_LOCK_EX`）并返 False（fail-closed，不静默丢更新）。
12. **主表失败语义**：`Delete` 读失败返 False + WARN（`STORE_DELETE_LOAD_EX`），与 `Upsert` 对称；`Find` 读失败返 False 且置 `LastError`，`List` 读失败返空且置 `LastError`；新增 `TryFind/TryList` 显错面（`out AError`），调用方（restore ghost 分流）按显错区分空表与读失败。`LastError` 为建议性（同实例多线程并发写不加锁；跨线程判定以 `TryFind/TryList` 的 `out AError` 为准）。
13. **时间单源**：`CreatedAt/LastAccessedAt` 与 GC/TTL 比较一律 wall-clock Unix 毫秒（`WorktreeNowMs` 经 `core.time.offsetdatetime`）；单调 tick 仅用于锁等待计时，不进落盘字段；**tick 旧档祖父化**：`LastAccessedAt < 10^12`（wall-clock 纪元前，不可能为真 wall 值）视为升级前 tick 戳，GC 永不按过期回收（下次 `Touch` 自然换新戳），防升级后首轮 GC 误清空全表。
14. **版本冻结手册**：schema 保持 v1；未来升版须配 `MigrateStoreV1ToV2`（缺省宽容 + 双向往返 pin）方可合入；version 缺失/≠1 保持 fail-closed；损坏恢复手册 = `RebuildFromDisk` 重建 + 坏文件保留备查（不覆写）。

## 4. 编解码契约

- `WorktreeEntryToJson`/`WorktreeEntryFromJson` 共用 8 核心字段映射（id/path/base_ref/
  materializer/created_at/last_accessed_at/kind/creator_pid），注册表与快照同一份代码，禁三处漂移。
- kind 编解码全表往返；未知串 → False（out 置 wkUnknown）。

## 5. 变更政策

- 加字段：schema 版本必升 + 旧版读路径（缺省宽容）+ 双向往返 pin。
- 改 GC/对账语义 → 先改门测再改实现；`test_worktree` 集成侧同步跑。
- 删 API 前全仓 grep 零引用。

## 6. 升格记录

- 2026-09-11：四件套补齐 + `make test-worktree-store` 5/5 绿 → Truth 由待定升格为
  source-contract；附带修正 `WorktreeEntryFromJson` 头注释夸大（“任一字段缺失 False”
  实为“id/path 皆空 False”，实现正确，注释错，已改注释 + 门测钉真实契约）。
