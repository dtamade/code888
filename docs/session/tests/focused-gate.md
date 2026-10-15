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

## 1. 域矩阵（9 子域；`tests/session/test_session.lpr` 单文件 157 用例（2026-10-09 `grep -c "T.Test("` 实测；156 为 2026-10-07 时点值），权威数见 `make test-session` 输出；本轮 +1 L3/T5 fail-open）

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
- 接线确认：`make test-session` 全量包含本用例（156 之一）；`test-full` 收尾复跑见 §4

## 3. 依赖与守卫门

- `sh scripts/check-modules.sh` exit 0（含 W2 三守卫：S2 层环、C1 写侧、S20 单入口 + W7 `ListSessions/FtsShouldUseIndex` TUI 面断言）
- 写侧 `WriteFileText` 在 `session.index`/`session.checkpoint` 零命中（派生缓存全 `WriteAtomic`）
- `docs-check` exit 0；`type Session = record` 字面在 `docs/session/` 实现文档零命中（仅本行自指）
- shard 头注 132→141 已过期（`scripts/run-session-shards.sh` 头注，session 外范围本任务不动）；现行 `grep -c "T.Test("`=156，权威数见 `make test-session` 输出，总数断言见 `gen-test-count``

## 4. 收尾复跑

- `make test-session` 全量绿（156，失败 0）→ `make test-runtime test-tui test-server` 受影响面绿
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

本文件为 session 模块 focused gate 唯一规范。所有 P0（D-core/D-checkpoint/D-export/D-migration/D-W1/§3）用例必须通过后方可进入下一阶段。
