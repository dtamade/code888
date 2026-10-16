# focused-gate.md

> code888/session — 单元门测试（W6 收口版；旧 Phase 0 的 40 用例映射见末节）

## 目标

验证 [CONTRACT.md](../CONTRACT.md) 与 [ARCHITECTURE.md](../ARCHITECTURE.md) 的现实现：

- `TSession = class` / `SessionSnapshot` / Budget / 绑定 / 事件 WAL / 压缩 fold
- **消息轨追加为主**、**快照 SnapshotOf 全量口径**、**不持有物理树**
- `EBudgetExhausted` / `ESessionOpFailed` / `ESessionCorrupt(line)` 错误形状
- 依赖朝内：类型用 protocol，落盘经 `nextpas.core.*` facade；session 不 uses runtime 实现
- W0–W5 收口行为：原子发布、torn-tail 愈合、单源收敛（kind/barrier/search/谓词）、
  去重 helper、前向冻结（replay/FTS/两遍/export/fork 小步）

## 前置条件

- 工具链 FPC 3.3.1+；`NEXTPAS_CORE` 指向 core 检出（跟随最新 main；`NEXTPAS_CORE.rev` 只记录最近验证 rev，见 bridge §2.4）
- 测试隔离：真实临时目录（`GetTempDir` + 随机后缀）+ 真实临时 git 仓；无网络大模型
- 已读 CONTRACT §2 / §6 全节与 ARCHITECTURE §5–§7
- 单入口：`make test-session`（全量二进制为权威门；`scripts/run-session-shards.sh`
  仅 INFO 复核分片过滤器，不判红）

---

## 1. 域矩阵（9 子域；`tests/session/test_session.lpr` 单文件 207 T.Test entries（2026-10-17 合流树 `grep -c "T.Test("` 复验=207；二进制实报 207 passed（round-835-merged-suites.log）；207 为合流树逐名对账重数值，206 为 R741/R748 台账值，R708–R748 逐刀增量见文末台账，193 为 2026-10-15 时值（R707 复验 193/0/0，EffectiveShareMode env覆盖 +1），192 为 R705 值，191 为 R704 值，190 为 R5 值，186 为 Y-series 收口值），权威数见 `make test-session` 输出；S2 +3（jsonl 流/愈合/回退）、S3 +1（导出早停诚实）、Y-T1 尾后终端 +1、Y-T4 空工作区 +1、Y-T2 空参守卫 +1、S-T1 分页边腿 +1、Y-T5 增量直驱 +1、S4 改 1（F-99 真源直扫）、R705 +1（ByTexts fail-closed）、R707 +1（EffectiveShareMode env覆盖））

### D-core：消息轨 / Load-List / Budget / 绑定 / 快照 / 只读 cursor（约 58）

| 门测 | 断言 |
|------|------|
| FUNC create append order / record atomic | `TestCreateAndAppend`, `TestRecordMessageAtomic`：追加 +1，既有不变 |
| FUNC fork to branch point | `TestForkSession`：分支点 message.id（含）复制 + `parent_session_id` |
| INV snapshot immutable | `TestSnapshotImmutableDeep`：持有快照期间改 Session，快照不变 |
| FUNC budget reserve/commit/release + pure B102 | `TestBudgetReserveCommitRelease`, `TestBudgetPureRules` |
| EDGE budget negative / ERR not found / EDGE empty id / bounds | `TestBudgetRejectNegative`, `TestLoadNotFound`, `TestEmptyIdRejected`, `TestSessionBoundsRejectOutOfRange` |
| D19 persist load list rebuild | `TestPersistLoadList`：`events.jsonl` 权威重建 |
| FUNC encode / DEP no SysUtils / CODEC meta | `TestEncodeWorkspaceKey`, `TestNoSysUtils`, `TestMetaCodecRoundTrip` |
| D19 compact fold / meta on append / multi chain | `TestCompactSurvivesLoad`, `TestMetaUpdatesOnAppend`, `TestMultiCompactThenAppendSurvivesLoad` |
| D23 open-or-create + title seed / NewSessionId | `TestOpenOrCreateAndTitleSeed`, `TestNewSessionIdShape` |
| EDGE dangerous id / require ctx / recent limit / flip | `TestRejectDangerousSessionId`, `TestRequireValidSessionId`, `TestListSessionsRecentLimit`, `TestFindRecentFlipsOnAppend` |
| terminate / title flush / seq restore / by-id newest | `TestTerminateEventSurvivesLoad`, `TestSetTitleFlushesMeta`, `TestLoadRestoresSeqNoCollision`, `TestLoadSessionByIdPicksNewestBucket` |
| budget commit event / peek / bind-unbind load | `TestBudgetCommitEmitsEvent`, `TestPeekSessionMeta`, `TestBindUnbindSurvivesLoad` |
| bind persist / hidden / delete / K84 rename | `TestBindPersistInMeta`, `TestHiddenFilteredFromList`, `TestDeleteSessionRemovesDir`, `TestK84RenameSessionDisk` |
| ERR corrupt line / readonly / blank lines / unreadable fail-open | `TestCorruptLineNumber`, `TestAppendReadonlyFails`, `TestBlankLinesInEventsSkipped`, `TestEventLinesUnreadableFailOpen`（L3/T5：events 被目录占位/meta 损坏一律 0/False 不抛） |
| K87 interleave / concurrent stress / terminated rename | `TestK87InterleavedMetaSnapshot`, `TestK87ConcurrentAppendTitleStress`, `TestK87RenameTerminatedRaises` |
| R3 L1a 只读 cursor | `TestEventCursorFind`：`m2/m3` 行位递增、未知 id 即 0（CONTRACT §6.3 只读语义：物理行 1-based 含空白、0 不抛、遇坏即止、不愈合 torn-tail、非窗口下标） |

### D-checkpoint：多域检查点（20 + M-P2F1 FTS 5）

`TestCkptTrailOnly`, `TestCkptWatermark`, `TestCkptIndexRebuild`, `TestCkptCorruptIndex`,
`TestCkptSessionMismatch`, `TestCkptNonPersisted`, `TestCkptSnapshotRestore`,
`TestCkptCreatedRemoved`, `TestCkptDeletedRecreated`, `TestCkptUntrackedAfterRemoved`,
`TestCkptPatchTruncated`, `TestCkptRollbackTurns`, `TestCkptRollbackClamp`,
`TestCkptRollbackInvalid`, `TestCkptFoldOnLoad`, `TestCkptNoUserTurns`,
`TestCkptArchiveSelf`, `TestCkptArchiveChild`, `TestCkptRollbackToNewer`, `TestCkptCount`,
`TestCkptFtsFindByLabel`, `TestCkptFtsAndOr`, `TestCkptFtsMissingRebuilds`,
`TestCkptFtsCorruptFallsBack`, `TestCkptFtsEmptyIsList`
（M-P2F1 R-G29：label + 文件 relpath 摘要倒排 + `fts.json` 缓存 + 缺失重建 + 损坏线性回退 fail-open；快照文件内容不进索引）

### D-export：脱敏导出 + 分享三态（8）

`TestExportSanitizeJsonPair`, `TestExportSanitizeEnvPair`, `TestExportSanitizeBearerPkey`,
`TestExportSanitizeClean`, `TestExportSanitizedRoundtrip`, `TestExportRawKeeps`,
`TestExportMissing`, `TestExportShareModes`
（本地 `ExportDoc v1` + 8MB 帽 + link 恒拒冻结，见 CONTRACT §6.3.3）

### D-export-paged：分页导出包络 + 早停诚实 + 尾后终端（Y-T1，3）

`TestExportPagedKeyset`, `TestExportPagedEarlyStopHonest`, `TestExportPagedBeyondTail`
（`ExportSessionToJsonPaged`：`afterSeq/limit` keyset + `events_count/total/more/next_seq` 包络；
`Next=after+本页行数`，`More=total>Next`；尾后终端页空行 + `more=false` + `next` 回显 `afterSeq`；
窗内坏 fail-closed，窗外 torn-tail 自愈，全量整文件校验；见 CONTRACT §6.3.3）

### D-migration：随迁三段 + move（8）

`TestK98CaptureAndApply`, `TestK98GuardsDiscard`, `TestK99MoveWithChanges`,
`TestK100MoveOutcomeAndAudit`（三态 + 审计）, `TestK101BinaryMigration`,
`TestK101NativeBinaryMigration`, `TestK92MoveSessionDomain`, `TestB27MoveCorruptRollsBack`
（W3 S8：capture 同源守卫单源 `ResolveScopeRepoRoot`；S7：apply 行切分单源 `SplitSessionLines`）

### D-project：身份两级 + 登记表（4+）

`TestK90ResolveProjectKeys`, `TestK91ProjectRegistry`, `TestK91MetaProjectIdBackfill`,
`TestWorktreeIdentityParsing`, `TestK95WorktreeCommonDir`, `TestK95RealSubmoduleIndependent`
（W3 S9：Cap×2 追加单源 `AppendPairGrow/AppendStrGrow`）

### D-index：外置索引 + FTS/两遍纯切片（12 + M-P2F2 打分排序 2）

`TestK63IndexParity`, `TestK63IndexExternal`, `TestK63IndexCorrupt`, `TestK63IndexIncremental`,
`TestK63IndexFind`, `TestTryFindBriefErrVsEmpty`, `TestFtsTokenize`, `TestFtsScore`,
`TestFtsRebuildRecallLocation`, `TestFtsDamagedRebuildRealPath`, `TestTwoPassPure`, `TestTwoPassRealPath`,
`TestFtsRankedRareFirst`, `TestFtsRankedEmptyIsList`
（W1：写侧 `WriteAtomic`；W2：低层直连 `session.core`，TUI 经门面；W3 S6：删文件单源 `DropFileIfExists`；
M-P2F2 R-G30：同召回集 + BM25-lite 降序 + 召回帽，零分保序缀尾，空即全量）

### D-health：索引健康快照 + Stale/Mismatch/越窗（S-T6 + Y-T4，4）

`TestSIndexHealth`, `TestIndexHealthMismatch`, `TestIndexHealthStale`, `TestIndexHealthLongWindowWarn`
（`SessionIndexHealth` 只读无锁快照 fail-open 不抛：`Stale`=索引缺失/版本错/损坏，
`Mismatch`=前 32 抽样 `meta.event_count` vs WAL 非空行背离数（含>2000 越窗告警），
`Skipped/Unchanged`=抽样外跳过/抽样内一致数，超限即 `ReachedCap`；见 CONTRACT §6.2 Y-T4 行）

### D-search：双通道选路 + 阈值 + 帽（F + S-T4 + Y-T2，10）

`TestFThresholdPredicate99_100_101`, `TestFSearchBelow99WalksTrueSource`, `TestFSearchAt100Indexed`,
`TestFSearchEmptyQueryNoIO`, `TestFGlobalSearchFacade`, `TestSFtsQueryShaping`, `TestSCkptTokenizeSingleSource`,
`TestTryFindBriefRoutesByThreshold`, `TestFindRankedCapsAt50`, `TestTryFindBriefEmptyHomeKey`
（`TrySessionFindBrief`：空 query 走分页首面；未达阈（<100）走真源单快照同谓词同帽，
达阈走索引缓存路；空 home/key 即 Err 不抛；`FindRanked` 打分传递 + 50 帽；
阈值只选路不抑制结果；见 CONTRACT §6.6.2）

### D-paged：事件真分页 + 索引边车流式分页（S-T1 + Y-T1，6）

`TestSPageCursorRoundTrip`, `TestSEventListPaged`, `TestSEventListPagedEdges`,
`TestIndexPagedJsonlStreams`, `TestIndexPagedJsonlHealsTornTail`, `TestIndexPagedJsonlMissingFallsBack`
（`SessionEventListPaged`：`afterSeq` 追尾行位 1-based + `limit+1` 探边早停 + `limit<=0` 即全量 +
读错 fail-open 空页；`Next=after+本页行数`，尾后/非法即空页 + `next` 回显 `afterSeq` + `more=false`，
与导出分页同约定；`SessionIndexListPaged`：`(updated_at DESC,id DESC)` 稳定序 + 不透明 keyset cursor
（非法即首面）+ jsonl 单遍流式早停 + stale 退回 json 兼容路；见 CONTRACT §6.2 S-T1/Y-T1 行）

### D-incr：写路径增量 upsert + fork 子女复用（Y-T5 + F，3）

`TestSessionIndexUpdateDirect`, `TestFListForkChildren`, `TestFForkPreview`
（`SessionIndexUpdate` 单 peek 单 upsert：未知/空参即 False 不抛，成功后快照与真源一致且总数不变；
读侧缺失/版本错/损坏即全量重建；新建/fork/rename 成功后增量 upsert，失败降级重建不变；
`ListForkChildren` 复用索引快照（空/未知 parent 即空）；批量归档路径不接防 `O(n²)` 写放大；
见 CONTRACT §6.2 Y-T5 行 + §6.6.2 写路径结论）

### D-presence：活跃注册（6）

`TestK610PresenceRound`, `TestK610PresenceCorrupt`, `TestK610PresenceStale`,
`TestW1PresenceTouchHonest`（串行 upsert 语义）/`TestW1PresenceCapTrims`（5000→4096 纯裁剪直驱）/`TestW1PresenceParallelTouch`（4 线程真并发，后写胜出不崩；真锁后移）
（W1：注释诚实化；W2：屏障委托 pure；W3 S6：删文件单源）

### D-pure-phase：纯规则 + 相位冻结（10+）

`TestPhaseOrdinalsFrozen`, `TestPhaseStrRoundtrip`, `TestPhaseClassifiesAllKinds`,
`TestPhaseUnknownExplicit`, `TestAckPure`, `TestOwnerOnlyPure`, `TestForkAdmitted`,
`TestFlushAndAckRealPath`, `TestPresenceBarrier`, `TestW2ForkAdmitsEqualsKnownPhase`,
`TestW2BarrierAliasEqualsPure`, `TestW2SessionMetaHasMessages`
（W2：fork 许可 = 相位已知谓词，单源）

### D-W1：耐久与口径（6+W7 9）

`TestW1TornTailHeals`（尾行截断 + 文件无换行结尾即丢尾自愈 + 落盘截断防粘连）,
`TestW1TornTailMidFileStillCorrupt`（中段/完整坏行仍 Corrupt）,
`TestW7TornTailWithNewlineStillCorrupt`（换行结尾截断仍 Corrupt + 行号）,
`TestW7TornHealThenAppend`（愈合后追加无粘连）,
`TestW7ForkRejectsUnknownKindRealPath`（非许可 kind 真路径拒绝 + 无残留）,
`TestW7CorruptMetaTolerated`（坏 meta 宽容 + 事件重放）,
`TestW7BalancedBracesAdversarial`（配平谓词对抗）,
`TestW7PresenceOverwriteAndEmptyGuards`（心跳覆盖 + 空参守卫）,
`TestW7ArchiveTargetExistsNoHalfMove`（归档预检无半搬迁）,
`TestW7CheckpointStagingIsolated`（暂存按检查点隔离）,
`TestW7PayloadCorruptHasLineNo`（载荷坏带行号）,
`TestW1WindowVsTotalSemantics`（400 阈下全量语义 + 2300 截窗 hazard：窗口 < 全量；`DiskHasMoreEvents` 传窗口真、传全量假；server 游标禁传窗口）,
`TestS1HeapStress`（见下）

---

## 2. 压力与 HeapTrc 门（S1；`TestS1HeapStress`）

- 默认 `1000` 追加 `× 4` 线程（`CODE888_SESS_STRESS_N` 可调；`<=0` 回落默认；上限钳 `100000`）
- 真实 `TSession` 路径（内存轨 + `FlushAndAck` 查询形），终态计数精确 + meta 可解析
- `-gh` 构建下 `unfreed` 须为 0（HeapTrc 门由调用方构建旗标触发，测试本体不绑 `-gh`）
- 接线确认：`make test-session` 全量包含本用例（207 T.Test entries 之一，2026-10-17 合流树复验，二进制口径 207 passed（round-835-merged-suites.log）；193 为 2026-10-15 时值（R707），192 为 R705 值，191 为 R704 值，156 为旧值）；`test-full` 收尾复跑见 §4

## 3. 依赖与守卫门

- `sh scripts/check-modules.sh` exit 0（含 W2 三守卫：S2 层环、C1 写侧、S20 单入口 + W7 `ListSessions/FtsShouldUseIndex` TUI 面断言）
- 写侧 `WriteFileText` 在 `session.index`/`session.checkpoint` 零命中（派生缓存全 `WriteAtomic`）
- `docs-check` exit 0；`type Session = record` 字面在 `docs/session/` 实现文档零命中（仅本行自指）
- shard 头注已对齐 207 entries（2026-10-17 合流树同步 `scripts/run-session-shards.sh` 头注 206→207；二进制实报 207 passed，见 round-835-merged-suites.log）；现行 `grep -c "T.Test("`=207（2026-10-17 复验；193 为 2026-10-15 时值（R707 EffectiveShareMode env覆盖 +1），191 为 2026-10-14（R59）时值），权威数见 `make test-session` 输出，总数断言见 `gen-test-count``

## 4. 收尾复跑

- `make test-session` 全量绿（207 entries / 二进制 207 passed，失败 0，2026-10-17 合流树复验（round-835-merged-suites.log）；193 为 2026-10-15 时值（R707），192 为 R705 值，191 为 R704 值，156 为旧全量值）→ `make test-runtime test-tui test-server` 受影响面绿
  → 全量 `make test` 收尾一次（日常增量，收尾扩大范围）
- 性能：500 会话 `ListSessions` 墙钟不劣于基线 10%（`docs/plans/verify/timing-baseline.txt` 口径复测）
- 兼容：旧档（无 `last_user_text`/`rounds`/`parent_session_id`/`project_id`）Load 宽容；
  `index.json`/`presence.json` 可删可重建后 `ListSessions` 一致

---

## 附：旧 Phase 0 四十用例映射（D4 关闭）

| 旧编号 | 归属 | 说明 |
|--------|------|------|
| TC-COMPILE-001/002 | D-core | 模块独立编译 + protocol 依赖（`make test-session` 编译即门） |
| TC-COMPILE-003/004 | D-core | 字段完整性（`TSession=class` + Snapshot 字段；W0 已对齐文档） |
| TC-FUNC-001/002/003 | D-core | 创建 + `RecordMessage` 追加（旧名 `Create/AppendMessage`，历史别名见 README/ARCH） |
| TC-FUNC-004 | D-core | `TestCompactMeta`（显式 Compact Meta 路径） |
| TC-FUNC-005/006/007 | D-core | `SnapshotOf` 快照 + 隔离 + 逻辑根（旧名 `GetState`，历史别名见 README/ARCH） |
| TC-FUNC-008/009/010 | D-core | Budget 初始化/扣减/取消释放 |
| TC-FUNC-011/012/013 | D-core | `TestBindOneActive` + 绑定持久/解绑（单活跃；替换策略显式） |
| TC-FUNC-014/015 | D-core | `TestEventCursorFind` + ts/source（D7） |
| TC-EDGE-001..007 | D-core | 空 id / 零工具 / 负构造 / terminated 写 / compact 中写（串行化）/ 空队列游标 / 未绑定 root |
| TC-ERR-001/002/003 | D-core | 耗尽携带量 / 失败含恢复建议 / 绑定缺失可诊断 |
| TC-INV-001/002 | D-core | 追加为主 + 压缩 Meta |
| TC-INV-003 | D-core | 快照 immutable |
| TC-INV-004/005 | D-core | 单活跃 + 不持有物理树 |
| TC-INV-006/007 | D-core | 事件纯数据 + 有序 |
| TC-DEP-001..004 | §3 | 落盘 core-only / 无 provider 执行 / registry 一致 / 不反向依赖 runtime |
| D19/D21/D23 增补 | D-core/D-index/D-presence | Load/List/Fork/Move/checkpoint/export/index/presence/phase（旧矩阵缺失，本轮补齐编号为子域名） |

> **R723 capture 非仓文案单源（2026-10-15）**：`test_session` 193→194（+1 `capture-notgit single-source`：纯面全串钉住 + 非仓真路等值；wire 零变）。
>
> **R726 git 恢复失败文案单源（2026-10-15）**：`test_session` 194→195（+1 `ckpt-gitrestore single-source`：纯面全串钉住；wire 零变）。
>
> **R727 无可丢文案单源（2026-10-15）**：`test_session` 195→196（+1 `ckpt-nothingtodrop single-source`：纯面全串钉住；wire 零变）。
>
> **R728 FTS 损坏文案单源（2026-10-15）**：`test_session` 196→197（+1 `ckpt-ftscorrupt single-source`：纯面全串钉住；wire 零变）。
>
> **R733 超限 kind 单源（2026-10-15）**：`test_session` 197→198（+1 `capture-toolarge single-source`：纯面全串钉住；wire 零变）。
>
> **R734 应用 kind 双单源（2026-10-15）**：`test_session` 198→199（+1 `apply-kinds single-source`：双纯面全串钉住；wire 零变）。
>
> **R735 丢弃非仓文案单源（2026-10-15）**：`test_session` 199→200（+1 `discard-notgit single-source`：纯面全串钉住；wire 零变）。
>
> **R736 应用非仓文案单源（2026-10-15）**：`test_session` 200→201（+1 `apply-notgit single-source`：纯面全串钉住；wire 零变）。
>
> **R737 应用脏目标文案单源（2026-10-15）**：`test_session` 201→202（+1 `apply-dirty-texts single-source`：双纯面全串钉住；wire 零变）。
>
> **R738 无管理者后缀单源（2026-10-15）**：`test_session` 202→203（+1 `no-manager-texts single-source`：三纯面全串钉住；wire 零变）。
>
> **R739 应用二进制前缀单源（2026-10-15）**：`test_session` 203→204（+1 `apply-binary-texts single-source`：三纯面全串钉住；wire 零变）。
>
> **R740 捕获前缀文案单源（2026-10-15）**：`test_session` 204→205（+1 `capture-prefix-texts single-source`：双纯面全串钉住；wire 零变）。
>
> **R741 检查点前缀文案单源（2026-10-15）**：`test_session` 205→206（+1 `ckpt-prefix-texts single-source`：双纯面全串钉住；wire 零变）。
>
> **R742 会话守卫文案单源（2026-10-15）**：`test_session` 206→206（同腿扩展断言：`CkptText` 双纯面扩展钉住；wire 零变）。
>
> **R743 提交审计文案单源（2026-10-15）**：`test_session` 206→206（同腿扩展断言：`CkptFailText` 双纯面扩展钉住；wire 零变）。
>
> **R744 归档三腿文案单源（2026-10-15）**：`test_session` 206→206（同腿扩展断言：`CkptFailText` 三纯面扩展钉住；wire 零变）。
>
> **R745 文件恢复三腿文案单源（2026-10-15）**：`test_session` 206→206（同腿扩展断言：`CkptFailText`/`CkptText` 三纯面扩展钉住；wire 零变）。
>
> **R746 索引守卫文案单源（2026-10-15）**：`test_session` 206→206（同腿扩展断言：`CkptText` 双纯面扩展钉住；wire 零变）。
>
> **R747 零散守卫五腿文案单源（2026-10-15）**：`test_session` 206→206（同腿扩展断言：`CkptText` 五纯面扩展钉住；wire 零变）。
>
> **R748 索引归档五腿文案单源（2026-10-15）**：`test_session` 206→206（同腿扩展断言：`CkptText`/`CkptFailText` 五纯面扩展钉住；wire 零变）。
>
> **合流树逐名重数（2026-10-17）**：`test_session` 206→207（合流树相对合流前主线 174 逐名对账 +33 → 207；二进制实报 207/0/0，round-835-merged-suites.log；R741/R748 台账值 206）。

本文件为 session 模块 focused gate 唯一规范。所有 P0（D-core/D-checkpoint/D-export/D-migration/D-W1/§3）用例必须通过后方可进入下一阶段。
