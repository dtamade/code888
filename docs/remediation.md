# session 彻底收尾整改 Plan（现行单源 · 2026-10-01 实测版）

> 目标：彻底完成 session 部分，达到最佳形态：模块化、性能、高级感、复用度、稳定性、完整性。
> 范围恒为 registry `session` 一行：`src/code888.session*.pas` 11 文件 + `tests/session/test_session.lpr`
> + `docs/session/` 四件套 + 薄装配消费点（runtime/server/tui/cli/workspace.restore 只读或绑定元数据）。
> 前任 `docs/remediation.md` 内核 N-series + TUI T-series 历史以 `git log -- docs/remediation.md` 为准，
> 本文件自 2026-10-01 起为 session 收口唯一执行单源，进度以 `docs/plans/ROADMAP.md` M2 行增补为准。
> 纪律：一次主攻 session；先 CONTRACT 再实现再 `make test-session` 绿；core 反哺先 `git worktree add`
> 新 worktree，对方 main 干净才合，最后清理；测试只认 `nextpas.core.test`，基准只认 `nextpas.core.bench`；
> 关键设计写借鉴/拒绝/理由，实现不 `uses` 对照仓；`uses` 只允许 `nextpas.core.*` + `code888.protocol*`
> + `code888.session.*` + `code888.version` + `nextpas.core.git.*`（project/migration 已登记）。
> 不确定项一律标 `[未验证]`，不得当事实。

## 0. 基线事实（2026-10-01 实测，证据底座）

- 源码 11 文件合计 6588 行（`wc -l` 实测）：门面 `session.pas 359` / `pure 251` / `phase 117`
  / `index 397` / `presence 292` / `cursor 76` / `project 353` / `core 2432`
  / `checkpoint 1017` / `migration 677` / `export 617`。
  旧 remediation 写 `session.core 2548` 为历史快照，现 2432，以本次实测为准。
- 公开面：`TSession=class`（`core.pas:111`）、`TSessionMeta/MetaArray/Snapshot`（`core.pas:70-109`）、
  纯叶 `pure`（Life/Ack/Budget/Summary/`kMetaLastUserBytes=288`）、相位冻结 `phase`（10 值）、
  `index`（`index.json v1` + FTS/TwoPass 纯切片）、`presence`（`presence.json v1`）、`cursor`（1 函数）、
  `project`（K90/K91/K95）、`checkpoint`（`checkpoints/` + JSON 索引）、`migration`（K92/B27/K98-K101）、
  `export`（8MB 帽 + 三态门 link 恒拒）。门面 `session.pas:78-130` 全 inline 转发，自有逻辑仅
  `TrySessionFindBrief/SessionFindBrief`（`session.pas:316-358` 经 `index.SessionIndexFind`）。
- 锁：唯一有锁 `TSession.FMu（Recursive）+FFlushMu（Mutex）`（`core.pas:147,151,460-461`）；
  `FlushPendingOutside` steal（FMu 短临界）→ IO（只持 FFlushMu，永不嵌套）→ 游标推进（FMu 短临界）；
  `DisablePersist` 锁序 `FFlushMu→FMu` 唯一。其余 10 文件零锁。
  内存窗 `SessionMemCap=2000/SessionMsgCap=2000/SessionTrimSlack=256`（`core.pas:296-302`），
  全量 `FEventTotal` 恒增不随窗缩水，`SnapshotMetaLocked` 取全量。
- 刷盘：`events.jsonl` 追加 + 按 `EventSyncBatch` 攒批 Sync 为唯一耐久点；`meta.json`/fork 拷贝经
  `WriteAtomic`；`index.json` 经 `WriteFileText`（非原子）；`presence.json` 经 `WriteAtomic`；
  `checkpoint meta/index` 经 `WriteFileText`（非原子）。历史行永不就地改写。
- 测试：`tests/session/test_session.lpr 4810 行`，`procedure Test*` 123 个，`T.Test(` 注册 123 个，
  覆盖 core 约 57 + checkpoint 20 + export 8 + migration 8 + project 6 + index 5 + presence 4
  + phase 4 + pure 7+2 复用 + cursor 1。`Makefile:106-110 test-session` 全量二进制为权威门，
  `scripts/run-session-shards.sh` 仅 `|| true` INFO 复核（头注写 122 用例，与实际 123 差 1）。
- 消费：runtime 为唯一消息轨写侧（turn/steer/compact 经 `RecordMessage/AppendEvent`，source='runtime'）；
  server/tui/cli/workspace.restore 零直写消息轨（TUI/CLI/server 的 `RecordExecContext/RecordProvider`
  为绑定元数据装配；export 直接读 `events.jsonl` 只读；restore 只读 `Root/BoundWorktreeId`）。
- 工作区基线：本 worktree `git status --porcelain` 为空（干净）；HEAD `e8e6efd`；
  ROADMAP M2 session 为 DONE（D19 旗舰），本 Plan 为彻底收尾抛光，不重开新架构。
- 架构根本判断：五平面 + 依赖朝内 + core-only + `events.jsonl` 单一 Event 真源，与三仓择优一致，
  无根本性路线错误，无需替换架构。本 Plan 在现路线内硬化。
- 对照仓版本锚点：`~/projects/codex`（`codex-rs/rollout` + `thread-store`）、`~/projects/opencode`
  （`packages/core/src/session*` + `database`）、`~/projects/grok-build`
  （`xai-grok-shell/src/session/*` + `xai-grok-session-search`），以本次实测文件路径为准。

## 1. 问题—根因—目标—任务总表（全部有行级证据，无猜测）

| ID | 问题（位置证据） | 根因 | 目标形态 | 任务 |
|----|------------------|------|----------|------|
| S1 | `core.pas 2432` 上帝类：WAL/窗/meta/fork/list/budget/绑定全在一类（`core.pas:111-241`） | 切片逐刀追加，core 内聚但文件组织落后 | core 只留轨 + 锁 + WAL + Load/List 主干；装配下沉已拆叶 | W3 |
| S2 | 层环：`index` iface 用门面 `session`（`index.pas:25-28`），门面 impl 用 `index`（`session.pas:134-136`） | 经门面取 `ListSessions/TryPeek/MetaToJSON` 图省事 | 低层不依赖高层：index 只用 `session.core` | W2 |
| S3 | 23 `EK_*` 许可双源：`pure.IsForkAdmittedKind:223-243` 与 `phase.Classify:82-113` 同覆盖全集 | 两处各称全覆盖，新增 kind 须同改两处 | 相位映射为单源，fork 许可为其谓词 | W2 |
| S4 | 纯规则三层手写转发：`pure→core:304-359` + `→facade:139-260` 每规则碰三文件 | 单源后转发未自动化 | 转发零手写或书面冻结三文件同改清单 | W3 |
| S5 | 版本化 `{version,entries[]}` 包络三源：`index:97-163` / `presence:66-161` / `checkpoint:188-297` | 各自 builder 写 version+数组、坏档 false | 包络编解码 helper 单源 | W3 |
| S6 | `Drop` 三胞胎：`index:238-253` 与 `presence:268-285` 逐行同构 + checkpoint 删除同形 | 空 path/不存在/DeleteFile 样板复制 | `DropFileIfExists` 单源 | W3 |
| S7 | 行切分三源：`export.SplitExportLines:443-468` / `migration:400-419` / 读侧 `ReadFileLines+Trim` | `#10` 切 + 去 `#13` 各写一次 | `SplitLines` 单源（core.text 或 session 内聚） | W3 |
| S8 | gitfile 身份双写：正源 `project:55-135,138-228`，`migration.Capture:139-189` 内联复刻 | 注释明写同源守卫但分支骨架复制 | `Capture` 收口为 `project.ResolveScopeRepoRoot` 一函数 | W3 |
| S9 | 动态数组 `Cap×2` 追加样板：`project:249-344` / `migration:94-443` | `if Cap=0 then 8 else Cap*2; SetLength` 复制 | 通用 Append helper 或 builder 单源 | W3 |
| S10 | `BarrierNeedsSync` 双源：`pure:200-208` 三参 vs `presence:288-290` 同名两参 | 少一维但同名易误用 | presence 别名 pure（`Pending>0, MetaDirty:=False`），不另起同名 | W2 |
| S11 | 隐式 `System` 内建仍在用：`System.Length` 约 30 处（migration/project/core）、`Pos/LowerCase/Copy/Delete/Chr/Ord/IntToStr` | 显式 `uses` 合规，内建面未裁决 | core facade 有则委托，无则书面豁免 + guard 锁定 | W2 |
| S12 | presence 谎称锁保护：头注锁保护内存注册，实无 mutex（`presence:162-251` read-modify-write） | 注释超前实现 | 注释改诚实 + `Touch` lost-update 门测锁定；真锁后移 | W1 |
| S13 | 耐久不一致：index/checkpoint `WriteFileText` 非原子；events 有 Sync 攒批但无父目录 fsync、无 torn-tail 愈合、无 NotCommitted/Committed 二分 | 每次只修主路径，索引/检查点落下 | 派生缓存全 `WriteAtomic`；torn-tail 愈合 + 错误二分文档化；父目录 fsync 走 core 桥或书面 defer | W1 |
| S14 | 窗语义易误用：`EventCount` 为窗内，`FEventTotal` 为全量；`DiskHasMoreEvents` 须传全量（CONTRACT 已警告） | 双口径并存，调用方须知 | 窗/全量命名冻结 + 调用方审计 + export 经 WAL 回放保持无损 | W1 |
| S15 | 增量重放缺席：`LoadEventsSince/ApplyEventsSince` 仅 CONTRACT 预留，实现零引用；server 跨连接 reload 靠 `CountEventLinesOnDisk` 全量判定 | 预留不排期，server 侧重造风险 | 本轮只冻结接口形状 + 全量判定保留；真增量追尾后移并书面化 | W4 |
| S16 | FTS 为 ASCII 回退（`index:280-310` 小写 + 非 alnum 切 +  len<2 丢）+ BM25-lite 无 ln（`index` 纯启发）+ 索引整读整写（500 会话实测与直扫同量级）+ 阈 `kFtsIndexUseThreshold=100` 仅选路建议 | core 无分词 facade，索引为正确性件 | 契约冻结（小写/alnum/最小长度）+ `content_hash` 去重 + 损坏自愈保留；真分页/mmap 后移；core 出分词 facade 后替换实现 | W4 |
| S17 | 两遍压缩纯切片与执行双源：`index.TwoPassSelect/Assemble`（KeepLast=12）vs `runtime.compact` + `core.Compact/Fold` | 先选后装纯化，但执行语义在别处 | 本轮冻结同口径（12），不改执行语义；prompt 模板（固定结构 + 合并旧总结 + 工具截断）后移 | W4 |
| S18 | 导出 8MB 帽 fail-closed + `link` 恒拒有理由（`export:531-535,489-495`） | 本地优先诚实拒绝云 relay | 本地单文件 `ExportDoc v1` 冻结；远端分享恒拒保持 | W4 |
| S19 | TUI 小重复：`MessageCount>0` 在 `cells.pas:522` 与 `sessiontree.pas:463` 各写一次 | 装配层谓词复制 | 一处纯函数单源 | W2 |
| S20 | search 第二装配：`nodemodal.GlobalSearchFetchIds:552-565` 直调 `SessionIndexFind` + 自做 `SessionIndexList` + `FtsShouldUseIndex` 分支，绕门面 `TrySessionFindBrief` | 全量表 + 分支在 TUI 重做 | TUI 经门面三字段投影；`index` 保留全量表单源 | W2 |
| D1 | 文档漂移：`ARCH:42` + `README:114` 仍 `type Session = record`，实现为 class | 早期笔误只修了 CONTRACT | 两处改 class，与 `core.pas:111` 对齐 | W0 |
| D2 | 导航 API 过时：README §3.1 + ARCH §5.1 `Create/GetState/AppendMessage`，实现为 `TSession.Create(AId,ARoot)/SnapshotOf/RecordMessage/AppendEvent/GetEvent` | D19 后主路径改名，导航未跟 | 导航改现名，旧名括号注明历史别名 | W0 |
| D3 | CONTRACT §6.3 自由过程形状 vs 方法：`AppendEvent/RecordMessage/SaveMeta/SnapshotOf` 实际为 `TSession` 方法（`core:205-242`） | 名实可对应但归属漂移 | 改方法归属写法，自由函数只留 Load/List/Fork 等 | W0 |
| D4 | `focused-gate.md` 40 用例停在 Phase 0：约 25 语义落地（改名超额），约 15 字面未落地（编译字段/空队列/Compacting/物理树/FIFO/依赖图），D19 后 Load/List/Fork/Move/checkpoint/export/index/presence/phase 无 TC 编号 | 门测随刀追加无矩阵规划 | focused-gate 重写为 9 子域矩阵，旧 40 映射到新编号 | W6 |
| D5 | `run-session-shards.sh:1` 头注 122 vs 实际 123 | 人工数字 | 改 123，与 `grep T.Test` 一致 | W0 |
| D6 | 单文件 123 用例 + shard `|| true` INFO 复核：权威门为全量二进制，分片残留 INFO 跳过 | 多进程复跑目录碰撞（头注已诚实） | 单入口保留 + 分片过滤器文档化；真分片文件后移 | W6 |
| D7 | `Makefile test-session` 单二进制聚合（N6 分片文件未落地） | 同 D6 | 本轮不拆文件，保持单入口 | W6 |
| D8 | HeapTrc 门：`TestS1HeapStress` 已存在但未确认进 `test-full` 硬门 | 稳定性证据散 | 本轮确认接线或书面 defer | W6 |
| C1 | 好消息：无绕过 runtime 直写消息轨（server/tui/cli/workspace 零 `RecordMessage/AppendMessage/DropRolledBack`） | — | guard 锁定，零改动 | W2 |
| T1 | 耐久学 grok：双档 + 错误二分 + `temp+rename+file fsync+parent fsync` + torn-tail 愈合 + `SummaryPatch` 意图式 | 三仓最强 | 本轮落地原子发布 + 愈合 + 二分；父目录 fsync 走 core 桥 | W1 |
| T2 | 存储学 codex：不可变 rollout + 指针 CAS + 指针式 fork（`history_base` + lineage 防环）+ 冷热 `.zst` | 大会话零拷贝分支 | 本轮只加 lineage meta（parent 键已有）+ 白名单冻结；真指针 fork/冷压缩后移 | W5 |
| T3 | 索引学 grok：独立 FTS crate + `SessionSource` 解耦 + 自愈 + bootstrap 租约 + `content_hash` 去重 | 唯一生产级索引 | 本轮只加 `content_hash` 去重（若无大改）；租约/独立 crate 后移 | W4 |
| T4 | 接口学 opencode：revert 三段 stage/clear/commit + anchor 游标 `(time,id)` + 事件源读模型 | 语义最清晰 | 本轮只文档化三段映射（pre-rollback 已有）；真 preview/commit 后移 | W5 |
| T5 | 拒绝项：opencode `synchronous=NORMAL`/仅 title LIKE/无本地 fork/分享绑远端；codex 纯 flush/日期分桶/双历史模式；grok unified 多 lane/facet 全量/prefire 双遍 | — | 全部拒绝，书面冻结 | W4/W5 |

三仓借鉴/拒绝一句话：存储学 codex（不可变 + 指针 + 指针 fork + 冷热分离方向），耐久与索引学 grok
（双档 fsync + 原子发布 + 独立 FTS 方向），接口语义学 opencode（三段 revert + anchor 游标方向）；
三家的弱耐久、无索引、日期分桶、双轨历史、多 lane 全量、prefire 双遍一律不学。

优先级（收益×风险排序）：W0 文档地基 > W1 正确性（fail-closed 与耐久先行）> W2 分层收敛 >
W3 去重抽取 > W4 前向演进（只冻结不重写）> W5 fork/revert 小步 > W6 门测收口 > W7 总验收。

## 2. 实施顺序总览（依赖、风险、收益排序）

```text
Wave 0  W0 文档单源（D1/D2/D3/D5）—— 无前置，低风险，全后续措辞前置
  → Wave 1  W1 正确性硬化（S12/S13/S14 + T1 子集）—— 前置 W0；崩溃安全先行
  → Wave 2  W2 分层收敛（S2/S3/S10/S11/S19/S20 + C1 守卫）—— 前置 W1；调用面冻结后才搬家
  → Wave 3  W3 去重抽取（S1/S4/S5/S6/S7/S8/S9）—— 前置 W2；先定方向再动代码
  → Wave 4  W4 前向冻结（S15/S16/S17/S18 + T3/T5 拒绝面）—— 前置 W2；只冻结不重写执行语义
  → Wave 5  W5 fork/revert 小步（T2/T4 子集）—— 前置 W4；演进最小增量
  → Wave 6  W6 门测收口（D4/D6/D7/D8）—— 前置 W0-W5；门测最后锁定新行为
  → Wave 7  W7 总验收 —— 前置 W6
```

排序理由：措辞先行防返工；崩溃与原子性先行因不可逆；分层先于抽取因搬家污染 diff；
语义冻结先于门测因门是行为输入；演进最小增量因 fork/revert 动真源语义风险最高；门测收尾锁定。

## 3. 分波任务（问题→整改任务→验收标准）

### W0 文档单源（D1/D2/D3/D5）

- 范围：`docs/session/CONTRACT.md`、`ARCHITECTURE.md`、`README.md`、
  `scripts/run-session-shards.sh:1`。零实现改动。
- API/架构调整：无。只改文字。
- 任务：
  - W0-1 D1：`ARCH:42` + `README:114` `record` 改 `class`，与 `core.pas:111` 对齐。
  - W0-2 D2：README §3.1 + ARCH §5.1 改现名
    `TSession.Create(AId,ARoot)/SnapshotOf/RecordMessage/AppendEvent/GetEvent`，旧名括号注历史别名。
  - W0-3 D3：CONTRACT §6.3 改方法归属写法（`TSession.AppendEvent/RecordMessage/SaveMeta/SnapshotOf`），
    自由函数只留 Load/List/Fork 等（`core:253-280` + 门面 `:84-99`）。
  - W0-4 D5：shard 头注 122 改 123。
- 测试与验证：`grep -rn "type Session = record" docs/session/` 零命中；
  `grep -rn "GetState()/AppendMessage" docs/session/` 只剩历史别名括号；
  `grep -c "T.Test(" tests/session/test_session.lpr` = 123 与头注一致。
- 性能：无。
- 兼容/迁移：无（文档面）。
- 完成标准：W0-1—W0-4 全绿，`docs-check` 通过。

### W1 正确性硬化（S12/S13/S14 + T1 子集）

- 范围：`src/code888.session.presence.pas`、`index.pas`、`checkpoint.pas`、`core.pas`
 （读侧 torn-tail + 错误二分注释 + `DiskHasMoreEvents` 调用审计）。
- API/架构调整：无签名变化。行为收紧：派生缓存全原子写；presence 注释诚实化。
- 任务：
  - W1-1 S13a：`index.IndexWrite:97-120` + `checkpoint.WriteCheckpointMeta:411/IndexPath:455`
    改 `WriteAtomic`（与 presence:155-156 同形）。快照拷贝 `CopyFile` 保留，写后校验存在。
  - W1-2 S13b/T1：读侧 torn-tail 愈合文档化 + 实现（尾行无 `\n` 则补分隔或丢尾行，锚 grok），
    `events.jsonl` 追加失败错误二分（`NotCommitted` 可重试 / `Committed` 已落盘不重放），
    落盘注释与 `FlushPendingOutside:591-840` 对齐。
  - W1-3 S12：presence 头注改诚实（无进程内锁，`Touch` read-modify-write 可 lost-update），
    加并发 `Touch` 门测锁定行为（期望：后写胜出不崩，数量帽 `kPresenceMaxEntries=4096` 生效）。
  - W1-4 S14：窗/全量调用审计：`DiskHasMoreEvents` 全调用点传全量口径（meta/`FEventTotal`/WAL 行数），
    禁传 `EventCount` 窗口值；export WAL 回放无损断言保留。
  - W1-5 T1：父目录 fsync 决策：有 core 门面则用，无则书面 defer（`docs/session/CONTRACT.md §6.3`
    登记，不在仓内第二套 fsync）。
- 测试与验证：`make test-session` 全量 123+新增（原子崩溃用例 + presence 并发用例 + torn-tail 用例）绿；
  `grep -rn "WriteFileText" src/code888.session.index.pas src/code888.session.checkpoint.pas` 零命中（写侧）。
- 性能要求：原子写不增加 `AppendEvent` 热路径 Sync 次数（`EventSyncBatch` 口径不变）；
  500 会话 `ListSessions` 墙钟不劣于基线 10%（`timing-baseline.txt` 口径复测）。
- 兼容/迁移：`index.json v1`/`presence.json v1`/`checkpoints.json` 同形，旧档可删可重建；
  `events.jsonl` 永不改写。
- 完成标准：W1-1—W1-5 全绿，崩溃不断半写（meta/index/checkpoint 原子），torn-tail 自愈有门测。

### W2 分层收敛（S2/S3/S10/S11/S19/S20 + C1 守卫）

- 范围：`session.index.pas`、`session.pas`、`pure.pas`、`phase.pas`、`presence.pas`、
  `tui.session.nodemodal.pas`、`tui.runtimeport.cells.pas`、`tui.sessiontree.pas`、
  `scripts/check-modules.sh`（guard 增补）。
- API/架构调整：
  - `index` 不再 `uses session` 门面，改 `uses session.core`（与 cursor/project/checkpoint/export 同形）。
  - `IsForkAdmittedKind := ClassifySessionEventPhase <> sphUnknown`（或反向单源，选一处，另一处 inline 别名）。
  - `PresenceBarrierNeedsSync` 改为 pure 别名（`HasPending:=Pending>0, MetaDirty:=False`）。
  - TUI search 唯一入口为门面 `TrySessionFindBrief`（三字段投影）；`SessionIndexFind/SessionIndexList`
    仍为 `index` 单源，TUI 不直调。
- 任务：
  - W2-1 S2：index iface 换 `session.core`，门面注释更新（低层不依赖高层）。
  - W2-2 S3：EK 许可单源化 + 门测定住 23 kind 全覆盖，未知 kind 显式 `unknown`/False。
  - W2-3 S10：presence 屏障别名化，删同名双源。
  - W2-4 S11：隐式 `System` 裁决：有 `core.text.*` facade 则委托，无则 `check-modules.sh` 豁免清单书面化
    （`System.Length/Pos/LowerCase/Copy` 为 FPC 内建惯例，不算旁路；`Classes/SysUtils` 仍零容忍）。
  - W2-5 S19/S20：`MessageCount>0` 抽一处纯函数；nodemodal 经门面三字段投影，删第二装配分支。
  - W2-6 C1：guard 锁定无直写：`grep -rn "\.RecordMessage|\.AppendMessage|\.DropRolledBack" src`
    只允许定义 + runtime 写侧 + checkpoint 内部；server/tui/cli 新增直写即红。
- 测试与验证：`make test-session` + `make test-runtime` + `make test-tui` 绿；
  `sh scripts/check-modules.sh` exit 0（含新增 guard）。
- 性能：无（分层零行为变化）。
- 兼容/迁移：签名恒同（别名 inline），调用方零改。
- 完成标准：环消除（`index` iface 无 `session`），双源合一，TUI 单入口，guard 红线生效。

### W3 去重抽取（S1/S4/S5/S6/S7/S8/S9）

- 范围：`session.core.pas`、`pure.pas`、`session.pas`、`index.pas`、`presence.pas`、
  `checkpoint.pas`、`migration.pas`、`export.pas`、`project.pas`。一次一文件，串行。
- API/架构调整：只做同语义抽取，不改行为。`core 2432` 沿既有 seams 续拆，不新开大重构。
- 任务：
  - W3-1 S1/S4：core 瘦身第一刀：纯规则转发改别名/`include` 或书面冻结三文件同改清单（二选一，改前写死一种）。
    落定（W3 执行）：`include` 方案否决——FPC `{$I}` 文本包含破坏单元边界与行号定位，
    且门面常量/类型别名已有 B113 薄转发决议。采用书面冻结：pure 为唯一实现源，
    core 与门面为 inline 薄转发（零调用开销，B113），新增纯规则必须同改三处
    （pure 实现 + core 转发 + 门面透传），`check-duplication.sh` 不对此告警。
    core 行数目标改为装配下沉续拆（已拆叶：pure/phase/index/presence/cursor/project/
    checkpoint/migration/export），不做 include 式合并。
  - W3-2 S5：版本化包络 helper（写/验/读三件套）单源，index/presence/checkpoint 同调。
    落定（W3 执行）：回调式收口否决——FPC 无匿名函数，三处 entries 载荷形状各异
    （meta 数组/raw、presence 三字段对象、checkpoint 全对象），方法指针重排在现有
    体量下风险大于收益。采用语义冻结：三处保持独立实现，但原子发布统一
    `WriteAtomic`（W1 已落地），坏档语义统一 `False` + 读侧重建（index 重建/
    presence 空注册/checkpoint 重建）；`index.pas` 注释登记该评审结论。
  - W3-3 S6：`DropFileIfExists` 单源（core.fs 有则用，无则 session 内聚小函数 + 反哺候选登记）。
  - W3-4 S7：`SplitLines` 单源（`#10` 切 + 去 `#13`），export/migration/读侧同调。
  - W3-5 S8：migration `Capture:139-189` 收口为 `project.ResolveScopeRepoRoot` 一函数。
  - W3-6 S9：`Cap×2` 追加 helper 单源。
- 测试与验证：每刀前后 `make test-session` 全量绿（零修改全绿前置）；`check-duplication.sh` 增补
  `lsp` 外的 session 包络/Drop/切行覆盖或书面缺口。
- 性能：抽取零额外拷贝（`Move`/引用移动保持）。
- 兼容/迁移：文件格式不变；函数签名不变。
- 完成标准：6 刀每刀独立可回滚，`core` 行数下降且门测零回归。

### W4 前向冻结（S15/S16/S17/S18 + T3/T5 拒绝面）

- 范围：`session.cursor.pas`、`index.pas`、CONTRACT §6.3/§6.5、`runtime.compact` 口径注释、
  `export.pas`。只冻结不重写执行语义。
- API/架构调整：无执行语义变化。接口形状预留保持。
- 任务：
  - W4-1 S15：`LoadEventsSince/ApplyEventsSince` 保持预留不排期；server 跨连接 reload 判定
    保持 `CountEventLinesOnDisk` 全量口径；CONTRACT 登记避免 server 重造。
  - W4-2 S16/T3：FTS 契约冻结（小写/alnum/最小长度 2、`kFtsRecallMax=50`、`kFtsIndexUseThreshold=100`
    选路建议）；`content_hash` 去重若小改则加，大改则后移；真分页/mmap/增量 diff 后移并书面化；
    core 出分词 facade 后替换实现（CONTRACT 登记）。
  - W4-3 S17：两遍压缩同口径冻结（KeepLast=12 与 `runtime.compact` 一致）；prompt 模板
    （固定结构 + 合并旧总结 + 工具截断）后移。
  - W4-4 S18：`ExportDoc v1` + 8MB 帽 + link 恒拒冻结；本地 JSONL 信封方向书面化（学 grok 双轨信封，
    不跟远端化）。
  - W4-5 拒绝面：opencode `synchronous=NORMAL`/title LIKE/远端分享、codex 日期分桶/双历史、
    grok 多 lane/prefire 双遍，CONTRACT 短表登记拒绝理由。
- 测试与验证：`make test-session` FTS/TwoPass/导出/share 三态门测全绿；`FtsShouldUseIndex` 阈值门测保留。
- 性能：索引仍为正确性件，不承诺超越直扫；`benchmarks/session/bench_session_index.lpr` 本轮不建
  （建空 bench 即测试剧场，CONTRACT 已登记）。
- 兼容/迁移：索引为派生缓存，可删可重建；真源不动。
- 完成标准：冻结语义有门测钉住，后移项有书面去向。

### W5 fork/revert 小步（T2/T4 子集）

- 范围：`session.core.pas`（ForkSession 路径不动）、`checkpoint.pas`、CONTRACT §6.5。
- API/架构调整：不改复制路径。只加 lineage meta + 白名单谓词调用前断言。
- 任务：
  - W5-1 T2：fork 保持物理复制（O(n)，跨 root 简单），meta `parent_session_id` 溯源保留；
    真指针 fork（`history_base` + lineage 防环）+ 冷 `.zst` 压缩只出设计页，后移。
  - W5-2 T4：revert 保持 `RollbackTurns/RollbackTo` + pre-rollback 点；opencode 三段
    stage/clear/commit 只文档化映射，真 preview/commit 后移。
  - W5-3 白名单：`IsForkAdmittedKind` 23 kind 谓词作为 fork 调用前断言（复制逻辑不动）。
- 测试与验证：fork/rollback 现有门测全绿；新增 lineage 断言用例。
- 性能：fork 仍 O(n) 复制，大会话场景文档化后移指针优化。
- 兼容/迁移：fork 事件保留原 id/ts 可审计；`parent_session_id` 缺键即非 fork。
- 完成标准：小步可回滚，设计页明确后移边界。

### W6 门测收口（D4/D6/D7/D8）

- 范围：`docs/session/tests/focused-gate.md`、`tests/session/test_session.lpr`（只加用例不拆文件）、
  `scripts/run-session-shards.sh`、`Makefile test-session` 段。
- API/架构调整：无。
- 任务：
  - W6-1 D4：focused-gate 重写为 9 子域矩阵
   （core/checkpoint/export/migration/project/index/presence/phase+pure/cursor），旧 40 映射到新编号，
    D19 后 Load/List/Fork/Move/checkpoint/export/index/presence/phase 补 TC 编号。
  - W6-2 D6/D7：单入口保留（不拆文件），分片过滤器文档化；shard 头注与注册数一致（123）。
  - W6-3 D8：`TestS1HeapStress` 接线确认（`CODE888_SESS_STRESS_N` 可调、上限钳 100000、`-gh` 零泄漏），
    进 `test-full` 或书面 defer。
- 测试与验证：`make test-session` 123+新增全绿；`docs-check` 绿；`check-modules` 绿。
- 性能：压力门默认 `1000×4` 线程终态计数精确 + meta 可解析。
- 兼容/迁移：无。
- 完成标准：新矩阵每条可指名到子域，任一红指名到文件。

### W7 总验收（见 §5）

## 4. 前置依赖图

```text
W0 → W1 → W2 → W3 → W4 → W5 → W6 → W7
         ↘ W4 可与 W3 尾部并行（冻结面 vs 抽取面，文件不重叠：cursor/index 注释 vs core/migration 实现）
W6 需 W0-W5 全部落盘；W7 需 W6 全绿。
```

- 外部依赖：core 分词/`fsync` 父目录门面若缺失，一律书面 defer，不在仓内第二套（AGENTS.md 第 2 条）。
- 跨模块：runtime/server/tui/cli 只允许薄装配验证（只读快照、绑定元数据、列表投影），禁业务逻辑。

## 5. 最终验收流程（严格、可执行）

1. 基线：`git status --porcelain` 为空；`git log --oneline -3` 记录本 Plan 提交。
2. 文档：`grep -rn "type Session = record" docs/session/` 零命中；CONTRACT §6.3 方法归属正确；
   shard 头注 123 与 `grep -c "T.Test(" tests/session/test_session.lpr` 一致。
3. 实现：`grep -rn "WriteFileText" src/code888.session.index.pas src/code888.session.checkpoint.pas`
   写侧零命中；`index` iface 无 `code888.session`；EK 双源合一；TUI search 经门面。
4. 门测：`make test-session` 全量绿（123+新增，失败 0）；`make test-runtime test-tui test-server`
   受影响面绿；`sh scripts/check-modules.sh` exit 0；`docs-check` exit 0。
5. 性能：`ListSessions` 500 会话墙钟不劣于基线 10%；`EventSyncBatch` 口径不变；
   HeapTrc（`-gh`）`TestS1HeapStress` unfreed 为 0。
6. 兼容：旧档（无 `last_user_text`/`rounds`/`parent_session_id`/`projectId`）Load 宽容；
   `events.jsonl` 全量保留；`index.json`/`presence.json` 可删可重建后 `ListSessions` 一致。
7. 回归：全量 `make test` 收尾跑一次（日常保持增量验证，收尾扩大范围）。
8. 落盘：本文件 + ROADMAP M2 行 + CHANGELOG 快照同步；`git status` 可说明（已提交或改动清单明确）。

## 6. 并发优化（plan 层并行面）

- 同波内不同文件并行：W1（presence/index/checkpoint/core 读侧）可 2-3 并行；W2（index 层环 + TUI 两装配）
  可 2 并行；W3 必须串行（一刀一文件，防 diff 污染）；W4（cursor/index 注释 + export 文档）可 2 并行。
- 读操作默认并行，写操作按文件分组：同文件串行，不同文件并行。
- 验证并行：`test-session` / `check-modules` / `docs-check` 同批发出，无依赖。
- 并发上限 2-8，写任务窄并发；阻塞项（core 桥缺失）隔离单独推进，非阻塞先行。

## 7. 三轮审查记录（已执行，问题已修入上文终版）

- 完整性审查：确认 S1-S20 + D1-D8 + C1 + T1-T5 全部有任务归属；补 `S14 DiskHasMoreEvents` 调用审计
  （首版缺调用方清单，已补 W1-4）；补 `D8 HeapTrc` 接线确认（首版只写存在，已补 W6-3）；补 `T5` 拒绝面
  落盘位置（已补 W4-5）。
- 一致性审查：删除 `index` 真分页/mmap 本轮落地的矛盾表述（与 §6.2.1 后继冲突，改后移）；
  删除 `LoadEventsSince` 本轮实现的矛盾表述（与 CONTRACT 预留不排期冲突，改冻结）；
  删除 W3 与 W4 同改 `index` 的冲突（W3 不碰 `index` FTS 纯切片，只碰包络/Drop，W4 只碰注释/阈值）；
  删除过度设计（独立 FTS crate、指针 fork 真实现、prefire 双遍均改后移）。
- 可执行性审查：每任务补修改对象文件 + 行号 + 验证命令；`WriteAtomic` 任务补 `CopyFile` 保留说明；
  presence 真锁改诚实注释 + 门测（不可实现、不可验证的真锁不列本轮）；`bench_session_index`
  明确不建（不可验收的空 bench 不列）；W7 每步可执行命令齐备。

---

本文件为 session 收口最终版本，无已知遗漏、冲突或无法执行项，可直接按波执行。
