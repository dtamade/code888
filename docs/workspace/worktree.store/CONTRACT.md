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
   **R900 修订（2026-11-03）**：「读失败」分两档——**临时性失败**（锁/IO 竞态，`Load`
   异常路径）维持原 fail-closed 不变；**确定性损坏**（JSON 解析不过）先走 §3.15
   `LoadOrRebuild` 自愈（磁盘扫描重建），重建也失败才回落原 fail-closed。理由：
   损坏表上「保持损坏」没有任何用户价值（所有写路径永久被拒，直至手工修 JSON），
   而重建表来自磁盘事实、不含损坏文件里的任何条目——「不静默覆空表」的原始
   顾虑（丢条目）在重建路径上不成立（重建表非空表）。原门测
   `upsert/delete load failure fail-closed` 同步修订：断言从「损坏文件原样保留」
   改为「自愈后可写 + 文件重建为合法 JSON」；「不覆写」语义移交给 §3.14
   「坏文件保留备查」的注记（重建**成功**即覆写为好表——这正是恢复的本义）。
7. **GC 安全**：`Touch` miss → False；liveness 判定由调用方经 `worktree.util` 扫描（空扫描 False 熔断见 util CONTRACT §4）。
8. **meta_version 兼容与迁移**：`GetMeta(meta_version)` 无文件/无键/非法（含负数钳 0）→ `'0'`（旧档缺省 0 兼容读）；首个 `SetMeta` 在锁内读旧版 OldVer（缺省/损坏按 0）→ NewVer=OldVer+1 落盘，损坏重建 OldVer 归 0 并记 DEBUG（META_PARSE_EX）。
9. **SetMeta 原子 CAS**：`SetMeta` 持 `WORKTREE_META_LOCK_NAME` OpenLocked 排他锁（内核 flock 阻塞排队，用户态仅对瞬时失败指数退避重试，总预算 `WORKTREE_META_LOCK_MAX_WAIT_MS`），锁内仅读-改-写 + `WriteAtomic` 落盘（META_CAS/META_PARSE_EX 日志释锁后补记，不放大临界区）；并发 `SetMeta` 互斥序列化、零丢更新；每次版本 +1 并记 DEBUG（META_CAS，含 key/old_ver/new_ver/rebuilt）；预算耗尽/锁不可用才记 WARN（META_LOCK_EX，含 waited_ms），mkdir/save 异常记 WARN（META_SAVE_EX），均不抛异常。
10. **版本保留字**：`WORKTREE_META_VERSION_KEY` 只由 CAS 递增维护；`SetMeta` 外部直写该键一律拒绝（记 DEBUG META_VERSION_GUARD，不落盘），调用方不得依赖直写生效。
11. **主表跨进程锁**：`Upsert/Delete/Touch/CollectGarbage/RebuildFromDisk` 落盘段持 `worktrees.store.lock`（`OpenLocked` 排他，预算 `WORKTREE_STORE_LOCK_MAX_WAIT_MS=30000`，瞬时失败指数退避封顶 100ms）；锁内仅读-改-写 + `WriteAtomic`；拿不到锁记 WARN（`STORE_LOCK_EX`）并返 False（fail-closed，不静默丢更新）。
12. **主表失败语义**：`Delete` 读失败返 False + WARN（`STORE_DELETE_LOAD_EX`），与 `Upsert` 对称；`Find` 读失败返 False 且置 `LastError`，`List` 读失败返空且置 `LastError`；新增 `TryFind/TryList` 显错面（`out AError`），调用方（restore ghost 分流）按显错区分空表与读失败。`LastError` 为建议性（同实例多线程并发写不加锁；跨线程判定以 `TryFind/TryList` 的 `out AError` 为准）。**R900**：`TryFind/TryList` 的「读失败」面现指「重建也失败」（确定性损坏已先自愈，见 §3.15）；显错面语义不变——空表与真失败仍可区分。
13. **时间单源**：`CreatedAt/LastAccessedAt` 与 GC/TTL 比较一律 wall-clock Unix 毫秒（`WorktreeNowMs` 经 `core.time.offsetdatetime`）；单调 tick 仅用于锁等待计时，不进落盘字段；**tick 旧档祖父化**：`LastAccessedAt < 10^12`（wall-clock 纪元前，不可能为真 wall 值）视为升级前 tick 戳，GC 永不按过期回收（下次 `Touch` 自然换新戳），防升级后首轮 GC 误清空全表。
14. **版本冻结手册**：schema 保持 v1；未来升版须配 `MigrateStoreV1ToV2`（缺省宽容 + 双向往返 pin）方可合入；version 缺失/≠1 保持 fail-closed；损坏恢复手册 = `RebuildFromDisk` 重建 + 坏文件保留备查（不覆写）。
15. **R900 损坏自愈接线（2026-11-03）**：第 14 条的「损坏恢复手册」此前在产品路径上**无调用点**（`Load` 失败一律 fail-closed；实测：`worktrees.json` 损坏后 `worktree list` 丢真实 worktree、`create` 被拒、`remove` 报 unknown id，除非手工修 JSON）。两条自愈缝：`LoadOrRebuild`（**未持锁**语境；内部走 `RebuildFromDisk` 会拿主锁）与 `LoadOrRebuildLocked`（**持锁**语境变体；只扫描 + Save，**不拿锁**）。**死锁警示（首版实测）**：`RebuildFromDisk` 的 `AcquireStoreLock` 对同进程重入不计数——`flock` EXCLUSIVE 在持锁语境下再次请求直接阻塞，`Upsert/Delete/Touch/GC` 锁内路径接 `LoadOrRebuild` 即自锁挂死（dbg3 探针复现，sigsuspend 挂点）；故锁内一律走 Locked 变体。接线面：读路径 `TryList`（CLI `worktree list`）/`TryFind` → `LoadOrRebuild`；写路径 `Upsert`/`Delete`/`Touch`/`CollectGarbage` → `LoadOrRebuildLocked`；`ScanOrphans` 只读语义不变。重建写回的表只含磁盘扫描所得——损坏文件里的条目不会「复活」。
16. **R900 语义修订**：§3.6/§3.12 的「读失败 fail-closed」收窄为「**重建也失败**才 fail-closed」；确定性损坏（JSON 解析不过）先自愈。门测同步修订：`upsert/delete load failure fail-closed`（`test_worktree_store` **28/0/0**）断言改为「自愈后可写/幂等 miss + 文件重建为合法 JSON」；`tryfind trylist error surface` 的「损坏即显错」改为「自愈后 miss 不显错」。负控：`TryList` 改回直 `Load` → 自愈腿红 55/1。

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

## 7. R749 注册表不可读文案单源（2026-10-15；只增不改旧节）

> 范围：`workspace.worktree.store` 七腿 `'registry unreadable'` 手写（TryFind/TryList 各一腿 + Upsert/Delete/Touch/GC/Rebuild 各一腿 FLastError），改词须七改。收敛：立本单元 `kWorktreeRegistryUnreadableText` 叶常量唯一文本环 + `WorktreeRegistryUnreadableText` 纯函数（同单元内，零新依赖边），七腿同词消费 + 门测 store 直测一腿（纯面全串钉住）；wire 零变 + 钉住腿（改词即红）；回归即门。

- 落点：workspace 单模块（src 单文件 worktree.store + tests 单文件 test_worktree_store + CONTRACT R749 + focused-gate R749 注记；server/runtime/cli/tools/tui/protocol/session 零改动；core 零改动）。
- 门测：`test_worktree_store` 15/0/0 + check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## 8. R758 主表 save/lock 文案单源（2026-10-16；只增不改旧节）

> 范围：`workspace.worktree.store` 十一腿 `'store save failed'` / `'store lock unavailable'` 手写（Save 异常明细一腿 + 五处 Upsert/Delete/Touch/GC/Rebuild Save 失败腿 + 五处锁不可用腿 FLastError），改词须十一改。收敛：立本单元 `kWorktreeStoreSaveFailedText` / `kWorktreeStoreLockUnavailableText` 叶常量唯一文本环 + `WorktreeStoreSaveFailedText` / `WorktreeStoreLockUnavailableText` / `WorktreeStoreSaveFailedDetailText(AErr)` 三纯函数（同单元内，零新依赖边），十一腿同词消费 + 门测 store 直测三腿（纯面全串钉住）；wire 零变 + 钉住腿（改词即红）；回归即门。

- 落点：workspace 单模块（src 单文件 worktree.store + tests 单文件 test_worktree_store + CONTRACT R758 + focused-gate R758 注记；server/runtime/cli/tools/tui/protocol/session 零改动；core 零改动）。
- 门测：`test_worktree_store` 16/0/0 + check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## 9. R759 主表 aborted 文案单源（2026-10-16；只增不改旧节）

> 范围：`workspace.worktree.store` 九腿 `'<op> aborted: <reason>'` 手写（upsert/delete/touch/rebuild/gc 五 op × lock 不可用 + delete/touch/gc 读失败 + upsert 读失败带 `(no partial overwrite)` 后缀），改词须九改。收敛：立本单元 `kWorktreeStoreAbortedInfixText` / `kWorktreeStoreNoPartialOverwriteSuffixText` 双叶常量唯一文本环 + `WorktreeStoreAbortedText(AOp,AReason)` / `WorktreeStoreAbortedNoOverwriteText(AOp,AReason)` 双纯函数（同单元内，零新依赖边；reason 入参复用 R749/R758 纯函数，同词不直拼），九腿同词消费 + 门测 store 直测一腿（五纯面全串钉住）；wire 零变 + 钉住腿（改中缀/后缀即红）；回归即门。

- 落点：workspace 单模块（src 单文件 worktree.store + tests 单文件 test_worktree_store + CONTRACT R759 + focused-gate R759 注记；server/runtime/cli/tools/tui/protocol/session 零改动；core 零改动）。
- 门测：`test_worktree_store` 17/0/0 + check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## 10. R760 kind 编解码双表单源（2026-10-16；只增不改旧节）

> 范围：`workspace.worktree.store` kind 五字面双表手写（`WorktreeKindToStr` 五返回 + `TryStrToWorktreeKind` 五比较，共享五 kind 名），改词须十改。收敛：立本单元 `kWorktreeKind*Text` 五叶常量唯一文本环，双腿同词消费 + 门测 store 直测一腿（五常量全串钉住 + ToStr 消费叶）；wire 零变 + 钉住腿；回归即门。

- 落点：workspace 单模块（src 单文件 worktree.store + tests 单文件 test_worktree_store + CONTRACT R760 + focused-gate R760 注记；server/runtime/cli/tools/tui/protocol/session 零改动；core 零改动）。
- 门测：`test_worktree_store` 18/0/0 + check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## 11. R761 materializer 双腿单源（2026-10-16；只增不改旧节）

> 范围：`workspace.worktree.store` materializer 双腿手写（Rebuild 落盘 `'linked'` + ScanOrphans `'unknown'`），改词须两改。收敛：立本单元 `kWorktreeMaterializerLinkedText` / `kWorktreeMaterializerUnknownText` 双叶常量唯一文本环（域内单源；`unknown` 与 kind 域值同形但域不同，不复用 kind 叶），双腿同词消费 + 门测 store 直测一腿（双常量全串钉住）；wire 零变 + 钉住腿；回归即门。

- 落点：workspace 单模块（src 单文件 worktree.store + tests 单文件 test_worktree_store + CONTRACT R761 + focused-gate R761 注记；server/runtime/cli/tools/tui/protocol/session 零改动；core 零改动）。
- 门测：`test_worktree_store` 19/0/0 + check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## 12. R762 条目 JSON 键双表同源（2026-10-16；只增不改旧节）

> 范围：`workspace.worktree.store` 条目 8 核心键双表手写（`WorktreeEntryToJson` 八 `B.Key` + `WorktreeEntryFromJson` 八 `ObjectGet`，`§4` 宣称共用实为双写），改键须两改。收敛：立本单元 `kWorktreeKey*` 八叶常量唯一文本环，双表同词消费 + 门测 store 直测一腿（八常量全串钉住）；wire 零变 + 钉住腿；回归即门。

- 落点：workspace 单模块（src 单文件 worktree.store + tests 单文件 test_worktree_store + CONTRACT R762 + focused-gate R762 注记；server/runtime/cli/tools/tui/protocol/session 零改动；core 零改动）。
- 门测：`test_worktree_store` 20/0/0 + check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## 13. R763 日志级别十九腿单源（2026-10-16；只增不改旧节）

> 范围：`workspace.worktree.store` 十九腿 `'WARN'` / `'DEBUG'` 手写（LogEvent 级别十六 WARN + 三 DEBUG），改词须十九改。收敛：立本单元 `kWorktreeLogWarnText` / `kWorktreeLogDebugText` 双叶常量唯一文本环 + `WorktreeLogWarnText` / `WorktreeLogDebugText` 双纯函数（同单元内，零新依赖边），十九腿同词消费 + 门测 store 直测一腿（双常量+双纯面全串钉住）；wire 零变 + 钉住腿；回归即门。

- 落点：workspace 单模块（src 单文件 worktree.store + tests 单文件 test_worktree_store + CONTRACT R763 + focused-gate R763 注记；server/runtime/cli/tools/tui/protocol/session 零改动；core 零改动）。
- 门测：`test_worktree_store` 21/0/0 + check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## 14. R764 注册表 version/worktrees 键双表同源（2026-10-16；只增不改旧节）

> 范围：`workspace.worktree.store` 注册表两键双表手写（`BuildJson` 两 `B.Key` + `ParseJson` 两 `ObjectGet`），改键须两改。收敛：立本单元 `kWorktreeStoreKeyVersion` / `kWorktreeStoreKeyWorktrees` 双叶常量唯一文本环，双表同词消费 + 门测 store 直测一腿（双常量全串钉住）；wire 零变 + 钉住腿；回归即门。

- 落点：workspace 单模块（src 单文件 worktree.store + tests 单文件 test_worktree_store + CONTRACT R764 + focused-gate R764 注记；server/runtime/cli/tools/tui/protocol/session 零改动；core 零改动）。
- 门测：`test_worktree_store` 22/0/0 + check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## 15. R765 操作名五叶单源（2026-10-16；只增不改旧节）

> 范围：`workspace.worktree.store` aborted 九腿 op 入参五字面手写（upsert/delete/touch/rebuild/gc），改名须九改。收敛：立本单元 `kWorktreeOp*Text` 五叶常量唯一文本环，九腿同词消费 + 门测 store 直测一腿（五常量全串钉住 + 纯函数消费叶）；wire 零变 + 钉住腿；回归即门。

- 落点：workspace 单模块（src 单文件 worktree.store + tests 单文件 test_worktree_store + CONTRACT R765 + focused-gate R765 注记；server/runtime/cli/tools/tui/protocol/session 零改动；core 零改动）。
- 门测：`test_worktree_store` 23/0/0 + check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## 16. R766 事件名十三叶单源（2026-10-16；只增不改旧节）

> 范围：`workspace.worktree.store` 十九腿 LogEvent 事件名手写（STORE_* 八种 + META_* 五种，共十三 distinct，十九腿），改名须十九改。收敛：立本单元 `kWorktreeEvent*` 十三叶常量唯一文本环，十九腿同词消费 + 门测 store 直测一腿（十三常量全串钉住）；wire 零变 + 钉住腿；回归即门。

- 落点：workspace 单模块（src 单文件 worktree.store + tests 单文件 test_worktree_store + CONTRACT R766 + focused-gate R766 注记；server/runtime/cli/tools/tui/protocol/session 零改动；core 零改动）。
- 门测：`test_worktree_store` 24/0/0 + check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## 17. R767 路径段六叶单源（2026-10-16；只增不改旧节）

> 范围：`workspace.worktree.store` 路径段手写（`.code888` 六腿 + `worktrees` / `worktrees.json` / `worktrees.log` / `worktrees.log.lock` / `worktrees.meta.json` 各腿，PathJoin 组装），改名须多改。收敛：立本单元 `kWorktreeDotDirName` / `kWorktreeManagedDirName` / `kWorktreeStoreFileName` / `kWorktreeLogFileName` / `kWorktreeLogLockFileName` / `kWorktreeMetaFileName` 六叶常量唯一文本环，七处 PathJoin 组装腿同词消费 + 门测 store 直测一腿（六常量全串钉住）；wire 零变 + 钉住腿；回归即门。

- 落点：workspace 单模块（src 单文件 worktree.store + tests 单文件 test_worktree_store + CONTRACT R767 + focused-gate R767 注记；server/runtime/cli/tools/tui/protocol/session 零改动；core 零改动）。
- 门测：`test_worktree_store` 25/0/0 + check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## 18. R768 日志键与明细前缀单源（2026-10-16；只增不改旧节）

> 范围：`workspace.worktree.store` 日志五键（ts/level/event/id/detail）+ 三明细（store load failed / rebuild from disk failed / reserved key write ignored）手写。收敛：立本单元 `kWorktreeLogKey*` 五叶 + `kWorktreeStoreLoadFailedPrefix` / `kWorktreeRebuildFailedPrefix` / `kWorktreeReservedKeyIgnoredText` 三叶唯一文本环，同词消费 + 门测 store 直测一腿（八常量全串钉住）；wire 零变 + 钉住腿；回归即门。

- 落点：workspace 单模块（src 单文件 worktree.store + tests 单文件 test_worktree_store + CONTRACT R768 + focused-gate R768 注记；server/runtime/cli/tools/tui/protocol/session 零改动；core 零改动）。
- 门测：`test_worktree_store` 26/0/0 + check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## 19. R769 元明细前缀五叶单源（2026-10-16；只增不改旧节）

> 范围：`workspace.worktree.store` 元明细五手写（meta mkdir failed / meta save failed / meta lock not lockable / meta lock busy / waited_ms 中缀）。收敛：立本单元五叶常量唯一文本环，同词消费 + 门测 store 直测一腿（五常量全串钉住）；wire 零变 + 钉住腿；回归即门。

- 落点：workspace 单模块（src 单文件 worktree.store + tests 单文件 test_worktree_store + CONTRACT R769 + focused-gate R769 注记；server/runtime/cli/tools/tui/protocol/session 零改动；core 零改动）。
- 门测：`test_worktree_store` 27/0/0 + check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## 20. R770 校验名与明细片段单源（2026-10-16；只增不改旧节）

> 范围：`workspace.worktree.store` 校验名（.git/HEAD）三腿 + CAS 明细片段（key=/old_ver=/new_ver=/rebuilt=1）四片段手写。收敛：立本单元 `kWorktreeGitFileName` / `kWorktreeHeadFileName` / `kWorktreeDetail*` 六叶常量唯一文本环，同词消费 + 门测 store 直测一腿（六常量全串钉住）；wire 零变 + 钉住腿；回归即门。

- 落点：workspace 单模块（src 单文件 worktree.store + tests 单文件 test_worktree_store + CONTRACT R770 + focused-gate R770 注记；server/runtime/cli/tools/tui/protocol/session 零改动；core 零改动）。
- 门测：`test_worktree_store` 28/0/0 + check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。
