# M14-L5-⑤ isReplay租户级计数后续打磨 Plan（F-series · 2026-10-08 · 打磨单源）

> 关系声明（一事一主源）：本文件内已有一章 `# M14-L5-⑤ isReplay 租户级计数整改 Plan（T-series · 2026-10-07）` 为**实施主源**（T-A..T-H 已按 ROADMAP §8 2026-10-07 记录落地：`SetStatTenant` 透传 + 去重改记 `('local',FTenant)` + 溢出共享读 + 快照行 + shed additive + 未知串记数 + `test_http` +6 + gated5 升级 + `test_agent` +1），该章保持不动。本章（F-series）是其**后续打磨单源**，只收敛打磨项 F-G1..F-G11（诊断标签消歧/修整单源/守卫/口径冻结/contention 补强/测量占位），不重复 T-A..T-H 实施内容，不与 T-series 章竞争“实施单源”。
> 目标：本地 `('local', tenant)` 去重计数的可诊断性、可守卫性与交接明确性收敛到最佳形态；行为零变，形状冻结（stats 64 键 / audit 256 环 / additive shed / fail-open 去重 / 引擎无影子桶），真桶并发（2 租户×128 + A 超限 B 100%）仍沿 `codeServer888.md` §13.1⑤另刀重入。
> 锚点：`docs/plans/codeServer888.md` §13.1⑤/§13.1a⑤/§13.2/§13.3；`docs/plans/ROADMAP.md` §8:1196-⑤（DEFERRED 口径主源）；`docs/server/CONTRACT.md` §9.4 出站 link 行 + M14-L5-⑤行（`:355`）；`docs/server/tests/focused-gate.md` `:262/:264/:266`；`docs/nextpas-core-bridge.md` TQ1（`:986`）；`docs/server/diag-coverage.md` relay 可审行。
> 范围冻结（主模块恒为 `server`，先读 CONTRACT 再实现再 `tests/server` 绿）：允许改 `src/code888.server.relay.stats.pas`（注释/T-F 标签消歧）、`src/code888.server.daemon.pas`（注释/锁名限定注记，不改逻辑）、`src/code888.server.relay.link.pas`（头注，不改逻辑）或新增 `NormalizeTenant` 纯面单源（见 T-F2 裁决二选一）、`tests/server/test_http.lpr`（⑤段增量：分租户 isReplay contention + 口径钉住）、`scripts/check-duplication.sh`（tenant/replay/stats 新规则）、指针文档（server-CONTRACT ⑤行 / focused-gate / diag-coverage / codeServer888 §13.2 注记）。越界禁区（另刀，只留重入判据）：core QUIC/桶/DB 实现（零 core 改动，本轮不开 worktree）、跨主机组网、真 hub 双端、真重连时序、审计 DB 落盘（沿 §13.1①②③④⑥）、`runtime/session/tools/tui/cli` 业务、滑动窗口/衰减/持久化计数（T-F 冻结保持，窗口均值列后继）。
> 纪律：底层只 `nextpas.core.*` facade，禁 RTL 直用；一次主攻一个模块；关键设计写借鉴/拒绝/理由，实现不 `uses` 对照仓；本轮 core 零改动不开 worktree。
> 前任本文件 M14-L5-③章（2026-10-07）与 M14-L3/内核/TUI/L/H/R/D/F 章保持不动，历史以 `git log -- docs/remediation.md` 为准。本章是 ⑤ 现行单源，执行只认本章。

## F0. 基线事实（2026-10-08 只读证据，不猜）

- 计数链三层（`src/code888.server.relay.stats.pas`）：纯 `RelayStatsAddIsReplay`（`:136-140`）→ 表 `RelayStatsTableAddIsReplay`（`:211-220`，`StatsEnsure` 满 64 键 `DroppedKeys++` 并忽略新键，既有键照常累加）→ 共享 `RelayStatsRecordIsReplay`（`:277-285`，`StatsMu` 自锁短临界）。唯一生产调用 `src/code888.server.agent.pas:2942` 去重短路分支内 `RelayStatsRecordIsReplay(kRelayStatsLocalTransport, FTenant)`，随后 `RelayAuditEmit(rakDedup,…)`（`:2943`）再回 `{"deduped":true}`。
- 去重判定 `ResumeReplayShouldDedup = AIsReplay and (ACursor > 0)`（`agent.pas:2863-2866` inline，只读纯面）；解析 `HandleTurnRun`（`:2921-2933`，`replay` 须对象、`cursor` 须 int、`isReplay` 须 bool，否则缺省不进 dedup）+ 二次门 `SessionEventCursorFind(ReplayIdForCursor='rm'+cursor) > 0`（`:2936-2937`）；全 fail-open（精确 id 未命中但 `CountEventLinesOnDisk >= cursor` 即 `RecordReplayFallback` 后重跑，不吞请求，`:2955-2961`；回退计数器与 `IsReplayDeduped` 为两个计数器）。
- 租户透传 `ResolveRelayOutboundWithEnv` Trim（`link.pas:512-523`）→ `GDaemonStatTenant := LRelay.Tenant`（`daemon.pas:3160,3196`）→ `SetStatTenant(GDaemonStatTenant)`（`:1470,2318`）→ `TAgentServer.SetStatTenant: FTenant := Trim`（`agent.pas:856-859`，注释声明与 `LinkStatTenant` 同源）→ 去重记 `('local', FTenant)`；空串 `''` 为本地聚合键（`stats.pas:11-13`）。`LinkStatTenant := Trim(GLinkCfg.Tenant)`（`link.pas:215-217`）；`RelayLinkRecordLocalShed` 未知串 no-op 前记 `RelayStatsRecordUnknownTransport`（`:675-687`，不建空桶）。
- 锁序冻结 `LinkMu` 外层→`StatsMu/AuditMu` 内层单向（`link.pas:26-28`；`stats.pas:24-25`）；`Record*/Snapshot/Reset/DroppedKeys/KeyCount/Unknown*` 全部自锁短临界（`stats.pas:256-359` 8 处；`audit.pas:186-253` 6 处）；`AvgHandshakeMs = Total div Handshakes` 零握手返 0（`:148-153`，仅握手成功轮喂数，建连失败只审计无计数）。
- 门测 6+1+gated5（`tests/server/test_http.lpr` + `test_agent.lpr`）：T-A 双租户隔离（`:359-438`）、T-A空 空回退（`:440-493`）、T-C shed additive（`:2553-2571`）、T-B 溢出 surfacing（`:2632-2659`）、T-F 未知串记数（`:2661-2680`）、T-E④ 审计映射（`:3941-3948`，完整六→四在 `TestRelayLocalClosedLoop:2703-2709`）、T-D 租户等式行（`test_agent.lpr:545-559`，等式纯算另属 R3 L3b `:3778-3786`）；gated5 `TestReentryTenantScale`（`:3792-3938`，缺席 Skip，在场 4 线程×轮数 hammer + 真 Handle 去重隔离，耗时只记不卡）。
- 三方一致：CONTRACT `:355`（语义单源）/ codeServer888 §13.1⑤ DoD + §13.1a⑤ toward-DoD 表（`:247-260`）/ focused-gate `:262/:264/:266`（口径注记 + ⑤增量 + gated5 规模映射冻结），同名同数同 Skip 同 defer 措辞；DoD（2 租户×128 真桶并发，A 超限 B 100%）与 toward-DoD（线程×轮数计数层并发证据）分层清晰。`check-duplication.sh:1-430` 零 `tenant|replay|relay|stats` 规则；`benchmarks/` 零 `RelayStats/Audit/isReplay/租户` bench。
- 三仓对照结论（只读对照仓源码，实现不 uses）：codex 加权+提醒窗已借（`WeightedTokens Output×4+Input` + 每窗一次 `budget_warning`），per-stream cursor+ack 修剪为后继方向本刀拒绝照搬；opencode durable admission（admit→promote）与活/久流分离已借（`TSessionGateTable` FIFO + 看门狗 + cursor 归内核 hub 只透传），拒绝 SQLite 无界总线与 Effect 纤程；grok 内容寻址去重思想与重放预算帽已借（`ReplayIdForCursor` 单源 + 非 rm 回退 fail-open + 256ch 截断标记），拒绝整 turn veto 丢弃；估算/计费/去重三权分立 + 本地闭环可告警计数（64 键表+256 环+快照行+`DroppedKeys/DroppedOldest/UnknownTransport` 配对）为三家均无同形表的超越点（`reference-codebases.md:790-796` 已登记，复核仍成立）。
- 架构根本性判断：单机引擎 + hub 权威桶（64+32/s）+ 本地同形前置计数的分层正确（Pascal 单机常驻 + 薄 hub 定位；bridge TQ1 引擎永不建影子桶冻结）。**本轮不改技术路线**，只做可诊断性/可守卫性/交接明确性收敛。

## F1. 问题—根因—目标总表（全部有行级证据，每行必有任务与验收）

| ID | 问题（证据） | 根因 | 目标形态 | 任务→验收 |
|----|--------------|------|----------|------------|
| F-G1 | T-F 标签一词三义：窗口冻结（`stats.pas:16`）/ 复杂度界同形（`:21`，并列 H-T8）/ 未知串拒绝计数（`:100`；`audit.pas:14` 又称复杂度 T-F 同形），追查须以行号消歧 | T-series/F-series 标签复用未命名空间 | T-F 消歧为三具名（T-Fwin 窗口冻结 / T-Fcost 复杂度预算 / T-Funk 未知串拒绝），头注逐处改名 + 本章术语表冻结 | T-F1→A-F1 |
| F-G2 | `Trim` 防御性重复 4 处 + `Effective` 三路径各调一次：`Resolve:512-523` → `LinkStatTenant:217` → `SetStatTenant:859` → `RecordLocalShed:686`（另 `relay.pas:343-344,363` shed/拨号头内 Trim）；`LinkStatTransport/DialOnce` 快照 vs 看守 `:299-300` 快照 vs `:979` 直调，键推导一致但改一处须三处同改 | ingress 已修整，下游纯构造重复 Trim；归一函数缺席 | `NormalizeTenant` 纯面单源（二选一裁决：A 抽函数并四处改调，或 B 书面冻结“下游 Trim 为幂等防御、单源为 setter/getter”；本章按 A 立项，B 为回退）+ `Effective` 调用点注释指向单源 | T-F2→A-F2 |
| F-G3 | `GStatsMu/StatsMu` 同名双实例：`relay.stats.pas:108,113-118`（租户统计表）vs `daemon.pas:560,680-684`（turn 埋点），不同表不同锁，死锁排查须认文件前缀 | 命名巧合，未加域限定 | 注释域限定（两处头注互指“非彼锁”）或 daemon 侧改名（`GTurnStatsMu`；改名需全文件引用同改，门测复核），本章按注释限定立项、改名列备选 | T-F1→A-F1 |
| F-G4 | `check-duplication.sh` 零 `tenant|replay|relay|stats` 规则（`:1-430` 实测）：租户修整/计数单源/快照口径无守护 | 规则只到 15 类用量/路径/token/重试/JSON/取消/退避/预算等，未覆盖 ⑤ | 新增 ⑤ 规则组（NormalizeTenant 单源 + `RecordIsReplay('local',…)` 唯一生产调用 + `DroppedKeys/DroppedOldest/UnknownTransport` 配对 + shed additive 原形钉住），红即停 | T-F3→A-F3 |
| F-G5 | 口径误读三风险：42 规范 vs 75 注册（focused-gate `:262`）/ 旧数 trail `39/50/62/68`（CONTRACT `:354`）/ hammer 总量精确易误作分租户 contention（hammer isReplay 记 `('local','')` 聚合 `:3776`，e2e 才记分租户 `:3927-3928`）/ 审计 2:1:1 为发射配比非残留构成 | 快照数字手改 + 口径说明分散 | 口径冻结注记（focused-gate ⑤增量行 + CONTRACT ⑤行尾各加 3 行：规范/注册定义 + hammer 聚合声明 + 2:1:1 发射配比声明），数字 trail 保留但标时点 | T-F4→A-F4 |
| F-G6 | hammer 未对分租户 isReplay 加压：gated5 contention 锤 `RecordHandshake/Shed/Reconnect('wss',tenant)` 分租户，但 `RecordIsReplay('local','')` 走聚合总量（`:3776,3860`）；T-A 已证隔离但 contention 维度缺分租户 isReplay | 先行总量精确，分租户 contention 未补 | gated5 内加分租户 isReplay contention 断言（偶 scale-a / 奇 scale-b 各记 `('local',tenant)`，总量 = 聚合 + 分租户可加；或新增常驻小用例直锤 `TableAddIsReplay` 双键并发等价），toward-DoD 边界文案不变 | T-F5→A-F5 |
| F-G7 | shed 记数产品接线悬空：`RelayLinkRecordLocalShed` 产品调用零处（仅门测直调 `:340-349,2244-2253`）、daemon shed 只发帧体未接记数；`rakRoute/rakShed` 有形无产品发射（codeServer888 `:301` 已冻结随①） | 载荷转发后继归入①（§13.4），记数接线随转发刀 | 书面冻结接线判据（CONTRACT shed 行 + codeServer888 §13.2 尾各加 1 行：本地 D37 记数接线点 + 出站 `tenant-relay` 随①发射），本轮不接线不动发射 | T-F4→A-F4 |
| F-G8 | kill-9 计数丢失未声明：真相经 `events.jsonl` 恢复、去重仍成立（CONTRACT `:350`），但 stats/audit 进程表 `Reset` 即清，计数丢失是否可接受未在 ⑤ 行声明 | ⑤行只定形状与复位点，未定 crash 语义 | CONTRACT ⑤行加 crash 语义 1 行（进程累计计数 crash 后归零可接受，真相与去重正确性不受影响；运维以 `Reset` 后重采为准） | T-F4→A-F4 |
| F-G9 | `benchmarks/` 零覆盖：`bench_turn*.lpr` 仅 TurnStats、`bench-check.sh:159-162` 仅 turn 快照，无 `RelayStats/Audit/isReplay/租户` bench；O(64)/O(256) 有界但无测量 | 有界常量先行时“测量优先不分片”冻结，但无基线数字 | bench 占位 + 微测（`test_http` gated5 耗时延续只记不卡 + 新增 `bench_relay_stats` 小 bench 或在既有 bench 加 stats/audit 快照行，编译过不卡门，结果落盘，不设阈值；L4 阈值零改） | T-F6→A-F6 |
| F-G10 | `AvgHandshakeMs` 随运行稀释：进程累计 + 无窗口均值 + 无驱逐（§13.2 `:276-278` 书面冻结随真桶），运维须主动 `Reset`，操作指引缺失 | 窗口均值列后继正确，但复位操作位缺指针 | docs-only 运维注记（CONTRACT ⑤行或 diag-coverage relay 行加 2 行：均值稀释声明 + `RelayStatsReset` 复位后重采指引；窗口均值列后继指针保持） | T-F4→A-F4 |
| F-G11 | 交接点分散：`DroppedKeys/DroppedOldest` 配对 + 六环→四类映射单源 + 64/256 形状已齐，但 hub DB 交接清单指针散在 §13.3/`:301`/diag-coverage，⑤章内无收敛行 | 前置计数器定位正确，交接行未收敛 | 交接冻结行（codeServer888 §13.2 尾 + diag-coverage relay 行各加交接句：环 256 + `DroppedOldest`、键 64 + `DroppedKeys`、映射单源句为交接三件套），DB 本体仍归 codehub888 | T-F4→A-F4 |

借鉴/拒绝（本章增量视角，三仓复核 2026-10-08，引用不搬运）：借 codex `reminder_at_remaining_tokens` 同窗不重复思想——gated5 耗时只记不卡已同形，保持；借 opencode `promoted_seq IS NULL` 恢复语义——`TableGet` 缺席读零不建桶已同形，保持；借 grok `RecoveryBudget` 帽 + 截断标记——`kRelayAuditDetailMax=256` + `...[truncated]` 已同形，保持。拒绝 codex `tenant policy placeholder` 当桶引用（`config_toml.rs:581` 仅实验模板，无桶实现，不引为证据）；拒绝 opencode `http-recorder record/replay` 当生产幂等引用（测试 cassette，已排除）；拒绝 grok 调用次数配额当租户桶引用（非 token 租户桶，不类比）。超越机会（合理范围）：本地闭环可告警计数三件套交接 + 估算/计费/去重三权分立门测钉住 + 单机 kill-9 真相恢复，三家无同形，本章以 T-F3 守卫 + T-F4 口径冻结 + T-F6 测量占位收敛即超越（不冒进真桶，真桶随 hub 重入）。

## F2. 整改任务（问题→方案→验收一一对应）

### T-F1 诊断标签消歧（F-G1/F-G3，P0，注释-only）
- 问题：T-F 一词三义 + `GStatsMu` 同名双实例。
- 根因：标签复用未命名空间；命名巧合。
- 目标形态：`stats.pas` 头注三处改名（T-Fwin/T-Fcost/T-Funk）+ `audit.pas:14` 复杂度注记改 T-Fcost + `daemon.pas:560` 段加“非 relay.stats 锁”互指注记 + `stats.pas:108` 段加“非 daemon turn 埋点锁”互指注记；术语入本章 F1 表即冻结。
- 方案：只改 3 文件注释（stats/audit/daemon 头注段），零逻辑零签名零行为。
- 范围：上列 3 文件注释段；不碰锁实现、不改名（改名列备选，需全引用同改时另起小刀）。
- API/架构调整：无；架构登记不变（注释消歧不进 registry/bridge）。
- 前置依赖：F0 证据（已齐）。
- 测试与验证：`grep -n "T-F[^wcu]" src/code888.server.relay.stats.pas src/code888.server.relay.audit.pas` 零残留旧裸 `T-F`（除本章引用的历史行号外）；`make docs-check` 绿；`check-duplication` 绿。
- 性能要求：无（注释-only）。
- 兼容性/迁移影响：零；旧端无感知。
- 完成标准 A-F1：上列 grep 零残留 + docs-check 绿 + 本章术语与头注逐字一致。

### T-F2 租户修整单源（F-G2，P0，pure；A 首选 / B 回退）
- 问题：`Trim` 防御性重复 4 处 + `Effective` 三路径。
- 根因：ingress 已修整，下游重复防御；归一函数缺席。
- 目标形态（A 首选）：新增 `RelayNormalizeTenant(const ATenant: string): string` 纯函数（`Trim` 单源，位置 `relay.stats.pas` 接口段或 `relay.pas` 纯面段，二选一落定后全仓引用；空仍 `''`），四处改调（`LinkStatTenant` / `SetStatTenant` / `RecordLocalShed` / `RelayShedDetailsData+DialTenantValue` 择一收敛，下游纯构造去重 Trim）；`Effective` 三调用点加单源注释（`LinkStatTransport` 即单源，不新增函数）。B 回退：若合入冲突，改书面冻结（agent 注释段加“下游 Trim 为幂等防御、单源为 setter/getter”一句），零 src 逻辑改。
- 方案：A 为 1 新增纯函数 + 4 处改调 + 2 门测断言（空/空白/大小写外层行为不变）；B 为 2 注释行。
- 范围：`src/code888.server.relay.*.pas` + `agent.pas` setter 段 + `test_http` 纯面段；不改透传链语义、不改键形状。
- API/架构调整：新增纯函数 1 个（无 IO 无锁）；registry/bridge 不变（同模块内聚，无新 core 依赖；`Trim` 经 `core.text.conv` 既有路径，不新增 uses）。
- 前置依赖：T-F1 术语冻结（注释互指行号稳定）。
- 测试与验证：既有 T-A/T-A空仍绿（行为零变）+ 新纯面断言（`NormalizeTenant('   ')=''`、`NormalizeTenant('tn-a')='tn-a'`）；`check-modules` 绿；`check-duplication` 新规则绿（见 T-F3）。
- 性能要求：纯函数 O(1)；门测 p99<1ms 量级；不新建 bench（测量见 T-F6）。
- 兼容性/迁移影响：加性纯函数；旧桶行为不变；未知串 no-op 保持。
- 完成标准 A-F2：A 路径四处同调 + T-A 双用例绿，或 B 路径冻结句 + 本章记录回退理由。

### T-F3 去重计数守卫（F-G4，P0，脚本 + 门测）
- 问题：⑤ 无 `check-duplication` 守护。
- 根因：规则未覆盖。
- 目标形态：`scripts/check-duplication.sh` 新增 ⑤ 规则组（规则号顺延）：① `NormalizeTenant` 单源（多定义即红）；② `RelayStatsRecordIsReplay(kRelayStatsLocalTransport` 唯一生产调用（agent 外新增直调即红，门测直调白名单）；③ `DroppedKeys/DroppedOldest/UnknownTransportDrops` 配对读（新增计数器无共享读即红）；④ shed additive 原形钉住（`RelayShedData` 字面量改动即红，改动走 `RelayShedDetailsData` 加法）。
- 方案：脚本加 1 规则组（grep 白名单含既有 `test_http` 直调行 + `agent.pas:2942` 唯一生产行）；门测零改（既有 6+1 即守卫对象）。
- 范围：脚本 1 文件；不改 src 逻辑。
- API/架构调整：无；门禁收紧（红即停，`make test` 已聚合）。
- 前置依赖：T-F2 落定（单源名冻结后规则引用）。
- 测试与验证：`scripts/check-duplication.sh` 绿；故意触发一次红（临时复刻一行即 FAIL，恢复后绿，验证闸生效，记录于 progress）；`make test-server` 既有数不变。
- 性能要求：脚本秒级；零 bench 加时。
- 兼容性/迁移影响：门禁收紧只拦新增重复，既有代码零改。
- 完成标准 A-F3：脚本绿 + 触发红验证记录 + 既有门测数不变。

### T-F4 口径与交接冻结（F-G5/F-G7/F-G8/F-G10/F-G11，P1，docs-only）
- 问题：误读三风险 + shed 接线悬空 + crash 语义缺 + 均值指引缺 + 交接点分散。
- 根因：快照数字手改；口径说明分散；后继刀语义未收敛。
- 目标形态：5 处各加 1-3 行冻结句（零语义改）：① focused-gate ⑤增量行尾加口径 3 行（42 规范 vs 75 注册定义 + hammer 聚合声明 + 2:1:1 发射配比声明）；② CONTRACT ⑤行尾加 crash 1 行 + 均值 2 行（稀释声明 + Reset 重采指引）；③ CONTRACT shed 行 + codeServer888 §13.2 尾加接线 1 行（本地 D37 接线点 + `tenant-relay` 随①）；④ codeServer888 §13.2 尾 + diag-coverage relay 行加交接句（三件套）；数字 trail 保留标时点。
- 方案：只改 4 份文档（focused-gate/CONTRACT/codeServer888/diag-coverage），每处 1-3 行。
- 范围：上列 4 文件；不碰 src/tests/脚本。
- API/架构调整：无；定义分层不变（ROADMAP DEFERRED 主源 / codeServer888 DoD 主源 / CONTRACT 语义单源 / focused-gate 指针-only）。
- 前置依赖：F0 证据；与 T-F1 并行可。
- 测试与验证：`make docs-check` 绿；新人按 focused-gate 指针 2 跳可达（指针 → CONTRACT → test_http 行号）；`grep -n "42 规范\|75 注册\|发射配比\|crash\|Reset.*重采\|交接三件套" docs/server/tests/focused-gate.md docs/server/CONTRACT.md docs/plans/codeServer888.md docs/server/diag-coverage.md` 命中。
- 性能要求：无。
- 兼容性/迁移影响：零。
- 完成标准 A-F4：上列 grep 命中 + docs-check 绿。

### T-F5 分租户 contention 补强（F-G6，P1，门测）
- 问题：hammer 未对分租户 isReplay 加压。
- 根因：先行总量精确。
- 目标形态：gated5 内加分租户断言（偶 `scale-a` / 奇 `scale-b` 各记 `('local',tenant)`，总量 = 聚合 + 分租户可加；toward-DoD 边界文案“线程×轮数为计数层并发证据，2×128 真桶随 hub 重入”逐字保持）或新增常驻小用例（双键 `TableAddIsReplay` 并发等价直驱，量级小于 gated5）；缺席 Skip、上限 500、耗时只记不卡三口径不变。
- 方案：`test_http` gated5 段增量（hammer 闭包内加两行记数 + 尾断言两行）或新小用例 1 个；`test_agent` 不动（T-D 已齐）。
- 范围：`tests/server/test_http.lpr` gated5 段；不改 src。
- API/架构调整：无；门测数 +1 或段内断言 +2（focused-gate ⑤行同步 1 行）。
- 前置依赖：T-F2 单源名（记数键构造引用）；T-F3 白名单同步（门测直调行若新增需进白名单）。
- 测试与验证：`test_http` gated5 缺席 Skip 仍绿零加时；在场（`CODE888_TEST_TENANT_SCALE=8` 小轮）总量精确 + 双键互不串扰 + 审计环 `min(累计,256)` 三断言绿；耗时行仍只记不卡。
- 性能要求：缺席零加时；在场耗时只记不卡（沿 T-Fcost 冻结，不钉单点值）。
- 兼容性/迁移影响：加性断言；旧桶行为不变。
- 完成标准 A-F5：缺席绿零加时 + 小轮在场三断言绿 + focused-gate 口径行同步。

### T-F6 测量占位（F-G9，P2，bench 占位）
- 问题：stats/audit 无测量基线。
- 根因：有界先行未补测量。
- 目标形态：新增 `bench_relay_stats` 小 bench 或既有 bench 加 stats/audit 快照段（`RecordIsReplay` + `Snapshot` + `AuditEmit` 混合，编译过不卡门，结果落盘，不设阈值；L4 三口径阈值零改动，`benchmarks/bench-slow-thresholds.txt` 不动）。
- 方案：1 bench 文件或既有 bench 增量段 + verify 落盘行；不进门禁阈值。
- 范围：`benchmarks/` + verify 落盘；不改 src 逻辑。
- API/架构调整：无。
- 前置依赖：无（可与 Wave0 并行）。
- 测试与验证：`bench-check` 沿用 L4 基线绿；`git diff -- benchmarks/bench-slow-thresholds.txt` 空；结果落盘可查。
- 性能要求：本轮不对 stats/audit 设吞吐数字门（无基线不断言；基线落盘后下轮再定）。
- 兼容性/迁移影响：零。
- 完成标准 A-F6：占位落盘 + 阈值零改 + bench-check 绿。

## F3. 实施顺序、依赖与并发优化（按依赖×风险×收益，不简单罗列）

- 依赖图：F0(已齐)→T-F1→T-F2→T-F3；T-F1→T-F4；T-F2→T-F5；T-F6 独立；收尾 T-F4 终稿待 T-F2/T-F5 名冻结。
- Wave0（docs-only + 占位，3-4 并行，读多写少）：W0a T-F1（3 文件注释）+ W0b T-F4 草稿（4 文档冻结句）+ W0c T-F6（bench 占位）+ T-F3 规则草稿（单源名用占位符，终稿待 T-F2）。不同文件可 4 并行。
- Wave1（pure + 门测，写窄并发 ≤2）：W1a T-F2（纯函数 + 4 处改调 + T-A 复绿）先行串行；W1b T-F5（gated5 段增量）随后——`test_http` 同文件按段错峰串行合入，T-F3 规则终稿（单源名替换）搭 W1b 同批。
- Wave2（收尾串行）：T-F4 终稿（待 T-F2/T-F5 名冻结）→ F4 最终验收（本章 F4 节）。
- 重型构建排队：开工前 `uptime;free -h;ps aux --sort=-%cpu | head -n 15` 确认 load < nproc 再启动；全机重型 ≤3、同仓 ≤1（`flock -n /tmp/grok-build-slot-1..3.lock` 非阻塞抢，抢不到即做只读工作，每 30s 心跳，最多等 5 分钟）；编译默认 `-j12` + `timeout 1200`，单 bench `timeout 300`；日常只跑 `docs-check` + `check-modules` + `check-duplication` + `test_http`/`test_agent` 单套件，`make test` 全量留收尾；`bench-repeat` 常驻不启动（需用户明确批准）。
- 落盘节奏：每任务先落盘再下一任务；中断可从本章 + `progress.md` 轮次恢复；完工过程性内容合并回 `findings.md`/`CHANGELOG.md` 后归档。

## F4. 最终验收流程（严格、可执行）

1. 标签闭环：`grep -n "T-F[^wcu]" src/code888.server.relay.stats.pas src/code888.server.relay.audit.pas` 零残留旧裸 `T-F`；互指注记存在（`grep -n "非.*锁" src/code888.server.relay.stats.pas src/code888.server.daemon.pas` 命中）。
2. 单源闭环：`grep -rn "NormalizeTenant" src/ tests/ scripts/` 引用收敛（A 路径）或冻结句存在（B 路径，`grep -n "幂等防御" src/code888.server.agent.pas` 命中）；`grep -n "RecordIsReplay(kRelayStatsLocalTransport" src/code888.server.agent.pas` 唯一生产行仍 `:2942` 单处。
3. 轻门：`make docs-check` 绿；`scripts/check-modules.sh` 绿（无新 uses）；`scripts/check-duplication.sh` 绿（含 ⑤ 新规则组；触发红验证已记录）。
4. 单套件：`make test-server`（load 门控下优先 `test_http` + `test_agent` 单二进制）——既有 6+1 全绿 + T-F5 增量绿；gated5 缺席 Skip 零加时（`CODE888_TEST_*` 缺席 6 跳过保持）；T-A/T-A空行为零变（聚合键/隔离断言逐字绿）。
5. 形状冻结：`kRelayStatsMaxKeys=64` + audit 256 环常量钉住；`RelayShedData` 原形逐字节不动（T-C 断言绿）；`benchmarks/bench-slow-thresholds.txt` 零改动（`git diff -- benchmarks/bench-slow-thresholds.txt` 空）；拨号仍 `ConnectWebSocket`（`grep -n "ConnectWebSocket" src/code888.server.relay.link.pas` 命中，QUIC dial 0 命中）。
6. 文档收敛：F-G1..F-G11 → T-F1..T-F6 → A-F1..A-F6 覆盖矩阵逐项勾选无遗漏；focused-gate 指针 2 跳可达；交接三件套 grep 命中；crash/均值/接线冻结句命中。
7. 全量（收尾）：`make test` 聚合绿（通过/失败/跳过三数落盘），`version`/`--help` 双跑一致；`git status --porcelain` 可说明（已提交或改动清单明确），一次性草稿在 /tmp 不进仓。
8. 记录：每步命令 + 通过/失败/跳过三数写入当轮 `progress.md`（F 编号、起止时间、目标/改动/验证/结论/下一步），结论汇总进 `findings.md`，对外变更进 `CHANGELOG.md`。

## F5. 审查记录（4 轮，本版已修复，只留终版）

- 完整性审查：F-G1..F-G11 → T-F1..T-F6 → A-F1..A-F6 全覆盖；初稿缺 F-G8 crash 语义与 F-G10 均值指引，已补入 T-F4；初稿 T-F5 只加总量未加分租户，已改分租户；初稿遗漏 `daemon.pas` 锁名互指，已补入 T-F1；越界项（真桶/DB/窗口/持久化）全部退为重入判据，无实现。
- 一致性审查：初稿 T-F2 建 `TenantKey` 记录抽象（过度设计，与 YAGNI 矛盾）→ 改为单 `Trim` 纯函数；初稿 T-F2 改透传链签名（API 破坏）→ 改为纯面改调、透传链不动；初稿 T-F5 在场钉耗时阈值（与 T-Fcost 只记不卡矛盾）→ 改为只记不卡；初稿 T-F6 设 stats 吞吐阈值（无基线不断言矛盾）→ 改为占位不设阈值；初稿 T-F2/T-F5 并行同改 `test_http`（同文件冲突）→ 改为段错峰串行；无任务冲突、无方向错误、无顺序矛盾。
- 可执行性审查：每任务修改对象到文件/函数/行级；验证命令均为现存目标（`docs-check/check-modules/check-duplication/test-server` + grep 断言 + gated 缺席/小轮双态）；完成标准均为可断言谓词（grep 命中 + 门测数 + Skip 数 + 零加时 + 阈值零改）；`[未验证]` 单列见附录 F-A。
- 并发优化：Wave0（4 路 docs-only 并行）+ Wave1（2 路窄并发，test_http 同文件段错峰串行）+ Wave2（串行收尾）；总并发度 3-4，读多写少，写窄并发 ≤2；core worktree 本轮不开（零 core 改动），真桶到达刀单开 1 个（同仓只占 1 槽）。

## 附录 F-A 不确定项（标 `[未验证]`，不得当事实）

- 全量 `make test` 本轮未重跑 `[未验证]`（待收尾 load 回落后；`test_http`/`test_agent`/`test_daemon` 单套件已绿，见 `{SCRATCH}`）。
- 执行环境注记（2026-10-08 实证）：旧 pin rev（`90906875df`）的 core 侧 `WsAppendChunk` inline 缺陷导致全部出站 dial 回环红（`expected 101, got 400`；core 自有 `test_http_websocket_client` 在同 rev 下 3 passed / 9 failed 同征）。`NEXTPAS_CORE.pin` 已跟进至 `602e837c`（= 旧 pin + 去 inline 单补丁，零逻辑变；分支 `fix/wsappend-noinline-20261008`，单提交父即旧 pin），只读 detached worktree（`core-pin-9090687-wsfix`）编译运行，`test_http` 两轮 70 passed / 0 failed / 6 skipped（后经 `make test-server` 两轮全套件复验一致）。core 主仓仍待反哺合流（其 main 有他人未提交改动，按 AGENTS.md#7 未动；合流后另起 pin 行回指 main 合流点）。
- T-F2 取 A 落定（B 回退未启用；A-F2 命名以 `A-` 前缀与 T-Fwin/cost/funk 消歧体系一致）。
- `daemon.pas` 锁改名备选是否执行 `[未验证]`（本章按注释限定立项，改名需全引用同改时另起小刀）。
- codex MASQUE metrics 全貌、opencode/grok 数值表 `[未验证]`（未通读，不引为证据；本章不依赖）。
- 2 租户×128 真桶并发、hub DB 90d、窗口均值后继 `[未验证]`（沿 §13.1⑤⑥另刀，本章只留重入判据）。
# M14-L5-③ quic真门面转验收 Plan（现行单源 · 2026-10-08）

> 目标：`hub.transport=quic` 从“见证退出码 3 + 纯面冻结”推进到“转验收可执行”：门面缺席下默认路径保持 WSS/TCP 与 fail-closed 启动拒（退出码 3）零行为变；门面到达时按清单一次点名 `uses`、一次跑通四场景 QUIC 矩阵、一次落盘 bench 规格。本章是 ③ 现行单源，执行只认本章；前任 2026-10-07 Q 章（Q0–Q5）转为历史基线，历史以 `git log -- docs/remediation.md` 为准。
> 锚点：`docs/plans/codeServer888.md` §5/§12-L5/§13.1③/§13.1a-③；`docs/plans/ROADMAP.md` §1.3-M14/§4/§8:1196-③；`docs/server/CONTRACT.md` §9.4 出站 link 行；`docs/config/CONTRACT.md` §19；`docs/nextpas-core-bridge.md` §4.1/§4.2/§2.4；`docs/module-registry.md` server 行；`docs/server/tests/focused-gate.md` M14-L5 指针节；见证 `docs/plans/verify/codeserver888-l5-quic-witness-20261007.log`（6 要素现行）与 `codeserver888-l5-quic-witness-20261003.log`（2 行旧版， superseded 保留）。
> 范围冻结（主模块恒为 `server`，先读 CONTRACT 再实现再 `tests/server` 绿）：允许改指针文档（bridge/registry/codeServer888/server-CONTRACT/config-CONTRACT/focused-gate/ROADMAP 见证行）、`scripts/check-modules.sh` 白名单收紧（禁 `http.impl.*`/`http.ext.*` 直链可执行化）、`tests/server/test_http.lpr` 纯面增量（gate/stats/audit 有效键路径，零拨号变）。越界禁区（另刀，只留重入判据）：core 内 QUIC-UDP 真实现（到达刀按 AGENTS.md#7 开 worktree，在 core 内完成 + 自测 → 安全合流 → 清理）、跨主机组网、真 hub 双端、真重连时序、租户桶、审计 DB（沿 §13.1①②④⑤⑥）、`runtime/session/tools/tui` 业务、bench 二进制新建（本轮只定规格，不新建二进制）。
> 纪律：底层只 `nextpas.core.*` facade；一次主攻一个模块；关键设计写借鉴/拒绝/理由，实现不 `uses` 对照仓；core 零改动不开 worktree（本轮不开，到达刀开）；`RelayTransportEffective/Gate/QuicFacadeAvailable` 纯面零 IO 零锁保持。

## V0. 基线事实（2026-10-08 只读证据，不猜）

- 门面缺席（可消费口径）：公共 `nextpas.core.http.pas` 仅 `ConnectWebSocket/UpgradeWebSocket`（`~/projects/nextPas/core/src/nextpas.core.http.pas:639-649`）；`nextpas.core.http.impl.h3.pas` 头注冻结为实验回环 TCP framing（非 QUIC-UDP）；`nextpas.core.http.impl.h3.client.pas` 头注 `QUIC-UDP dial via S1/S2 conn/session pending`。以 code888 可消费口径计门面未到达。
- 本仓纯面已冻：`src/code888.server.relay.link.pas:96-102`（`RelayTransportEffective` + `QuicFacadeAvailable` 恒 False + `RelayTransportGate`）+ `:561-600` 实现；`src/code888.cli.serverops.pas:90-99` 启动门拒即 `Exit(3)`；`src/code888.server.daemon.pas:3140-3179` 双入口 `CALLER MUST GATE` 注释零门；`src/code888.config.pas:312-322` `HubTransportNormalize` 四值钳制；拨号仍 `ConnectWebSocket` WSS-only（`relay.link.pas` 约 764 行）；`TRelayLinkConfig.Transport` 仅统计/审计键用。
- pin 现行：`NEXTPAS_CORE.pin: rev=90906875df9c46aaae537009993ecd9d63fb00c1 date=2026-10-07`；bridge §4.2 pin 模板举例仍 `rev=4141c800b4… date=2026-10-05`，滞后现行 pin（示例未跟进，见 V-G1）；见证 `codeserver888-l5-quic-witness-20261007.log` 头注 `pin_rev=4141c800…` 亦滞后（见 V-G2）。
- 门测现行：`tests/server/test_http.lpr` 75 注册（`relay transport gate` `:605` + `quic facade available single-source` `:630` + `relay quic baseline frozen` `:2232` + `relay transport three-way` `:2724` + `reentry quic facade (gated 3)` `:3647` 缺席 Skip）；`tests/server/test_transport.lpr` 13 用例零 quic；`docs/server/tests/focused-gate.md:275` M14-L5 指针 5 用例名存在；`benchmarks/` 无 `bench_quic*`，`Makefile` 无 `bench-quic` 目标；`Makefile:264-267` 8 开关透传（③ 对应 `CODE888_TEST_QUIC_FACADE`）。
- 三仓实证（只读对照仓源码，不抄 API）：三家生产路径全为 WSS/HTTPS + 本地 UDS/stdio/SSE，无一家把 QUIC 当默认 agent 传输；唯一真 QUIC 为 codex `tcp-tunnel` MASQUE（`codex-rs/tcp-tunnel/src/lib.rs`，quinn + h3_quinn HTTP/3 CONNECT 代理，握手 timeout 5s，bearer 经 stdin，流永不重放）；opencode 为 HTTPS 分享 + SSE（无常驻 relay）；grok 为单 WS 复用（RTT-only 存活 + 退避表 + 序数与去重键分离）。本仓 `auto→wss` 缺省 + quic opt-in + 无门面拒不静默回落与三家保守形态一致。
- 负载实况：本轮开工 `load ~70`（6 天 uptime，`uptime;free -h` 先行），重型构建按槽位纪律延后；本章日常只跑 `docs-check` + `check-modules` + grep 断言，`make test-server` 全量与见证复验留收尾 load 回落后。

## V1. 问题—根因—目标总表（全部有行级证据，每行必有任务与验收）

| ID | 问题（证据） | 根因 | 目标形态 | 任务→验收 |
|----|--------------|------|----------|------------|
| V-G1 | bridge §4.2 pin 模板举例滞后：举例 `rev=4141c800… date=2026-10-05`（bridge:241），现行 pin 为 `rev=90906875… date=2026-10-07`（pin:39-40） | pin 跟进后模板举例未同步 | 模板举例与现行 pin 同步 + 注明“举例非门限，到达刀按模板三要素重填” | V-T1→V-A1 |
| V-G2 | witness pin 滞后 + 旧版残留：`codeserver888-l5-quic-witness-20261007.log:5` 引旧 pin；`codeserver888-l5-quic-witness-20261003.log` 2 行旧版仍并存无 superseded 注记 | 见证头注手工填 pin，未与 pin 单源联动；旧版未标记 | 新见证头注 pin 与现行 pin 一致 + 旧版标记 superseded + witness 模板注明 pin 取码句式 | V-T1→V-A1 |
| V-G3 | §13.1a ③缺 pin 显式列：现行表列为开关/桩形/缺席/门测（codeServer888:257），无 rev/date/core 门测名三列，重入不可一次点名 | 重入表只冻开关口径，未展开 pin 清单 | ③行补 pin 三列（全哈希 rev + date + core 落定门测名，缺席 Skip 口径不变），本轮填“待 core 落定”，不动 pin 值 | V-T1→V-A1 |
| V-G4 | daemon 双入口无 Gate：`RunAgentDaemon[Uds]` 注释 `CALLER MUST GATE`（daemon:3153-3154/3192-3193），库直调可绕 serverops 启动门 | Gate 只在 CLI 进程入口，库过程无返回值签名 | 本轮保持签名/行为零变 + 纯面断言钉住调用点；到达刀 fail-closed 形状冻结为文档（skip Start + 记 audit），另刀实现 | V-T2→V-A2 |
| V-G5 | check-modules 未禁 impl 直链：`core_denied` 对 `nextpas.core.http*` 允许 `relay.dial/link`（check-modules:300-303），不区分 facade 与 `http.impl.*`/`http.ext.*`，QUIC-UDP 直连可漏网 | 白名单按前缀放行，未按 bridge 禁令细化 | 白名单收紧：`relay.dial/link` 仅 `ConnectWebSocket/UpgradeWebSocket` facade + relay 纯面，`http.impl.*`/`http.ext.*` 一律红；到达刀白名单新增确切落定名 | V-T2→V-A2 |
| V-G6 | gated 3 未覆盖四场景：`TestReentryQuicFacade` 仅断言 Gate 放行 + Effective（test_http:3647-3655），DoD 要“四场景在 QUIC 下见证转验收”（codeServer888:240-241）但 harness 缺 S1-S4 QUIC 矩阵 | 纯面先行只冻门，未展有效键矩阵 | gated 3 扩展为有效键矩阵（stats/audit 以 `transport=quic` 落定键跑 S1-S4 对等断言，零拨号；真拨号 S1-S4 随门面到达另刀） | V-T3→V-A3 |
| V-G7 | quic 键仅合成记数：`relay quic baseline frozen` 只记 `RecordLocalShed('quic')`（test_http:2244），握手/重连/isReplay 在 quic 键下无端到端路径断言 | Gate 恒拒导致 quic 键无真实握手来源，只剩合成桶 | 有效键路径增量：quic 键握手/重连/isReplay 记数可读可记 + 未知串语义钉住，形状 64/256 不变 | V-T3→V-A3 |
| V-G8 | QUIC 参数无码锚：ALPN h3/UDP 443/TLS1.3/0-RTT 关/bearer 头同 WSS 只在 §13.1③文档（codeServer888:241），无码常量可钉；`kRelayFirstFrameBudgetMs=1000` 对 UDP 握手偏紧（codex MASQUE 握手 timeout 5s） | §13 文档-only 未给码锚；首帧预算按 TCP/WSS 调优 | 参数表冻结为到达刀判据 + 首帧预算 QUIC 值另行注明（本轮不改现行 1000ms，WSS 路径零变） | V-T4→V-A4 |
| V-G9 | bench-quic 无可执行规格：仅占位一行（codeServer888:217），无 streams×bytes/重跑/握手时延/阈值口径 | 无可测对象前不造空门正确，但缺可执行规格 | bench 规格 docs-only：负载窗 + 3 次重跑 + 握手/续传指标 + 不设阈值，L4 阈值零改 | V-T5→V-A5 |
| V-G10 | doctor 展示与门文案一致性未钉：serverops 拒文案逐字节钉住（test_http:636），doctor 第 6 行只报不拦（support:386-454），quic 拒形在 doctor 行无对等断言 | 门与展示分层有意，但展示侧缺 quic 行断言 | doctor quic 行纯面增量（展示 `quic (no facade)` 与门文案同源，不拦） | V-T2→V-A2 |
| V-G11 | 单线程半双工假设对 QUIC 多流风险：link 为单常驻 + 看守（W0b：core 无并发 R/W 锁/读超时/Pong 可见性，故单线程半双工），QUIC 多路复用可能需流 demux，非套接字直换 | WSS 按单流设计，QUIC 按多流设计，线程模型未评估 | 到达刀线程模型备忘冻结（单流直换 vs 流 demux 二选一判据），本轮零实现 | V-T6→V-A6 |
| V-G12 | 未知串语义精度：旧 freeze 为未知串 no-op 不建桶（Q 章），⑤ T-F 为未知串拒绝记数（CONTRACT §9.4），两处易误读 | “不建桶”与“记数”分工未用一句话冻结 | 一句冻结：未知串不建空桶但记 `UnknownTransportDrops`，形状不变 | V-T4→V-A4 |
| V-G13 | focused-gate 计数漂移：42 规范 vs test_http 75 实现（focused-gate:262），新人按数找位易迷 | 规范数与实现数口径分立但未给 2 跳指引之外的计数同步句 | 指针节补计数同步句（规范 42 不变 + 实现 75 口径 + 2 跳可达），本轮不改数 | V-T7→V-A7 |
| V-G14 | core 门面缺席为根阻塞：code888 不自研 QUIC 正确（AGENTS.md#2 底座唯一），但到达刀缺可执行清单（worktree/pin/registry/gate/tests 五件） | 等待面缺清单， arrives 即改源码风险 | 到达刀五件清单冻结（bridge §4.2 TC-DEP + worktree 流程），本轮不开 worktree | V-T6→V-A6 |

借鉴/拒绝（结合本机唯一引擎 + 薄 hub + Pascal + core 唯一底座，不照抄）：借 codex 出站 cap 分层 + 握手 timeout 5s 取严思想（QUIC 首帧预算另行注明，本仓现行 1000ms 不动）+ bearer 经头不进 URL（本仓 `Authorization` + `X-Code888-Tenant` 同形保持）+ seq/cursor/分段/未 ack 窗（本仓 cursor 头 + isReplay + 32 未 ack 窗同形保持）+ 到顶停增指数（本仓 60s 封顶 + 300s 钳制保持）；借 grok RTT-only 存活 + `min(4×,120s)` 取严（本仓已逐字同形）+ 稳定复位 + 逐次预算 + 序数与去重键分离 + 非阻塞 demux 思想（本仓 isReplay 内核必选保持）+ 死刑/瞬态二分（本仓鉴权拒致命 vs 网络错退避保持）；借 opencode `Retry-After` 优先 + retryable 类型化 + 心跳过滤后进重放（本仓 `-32002 data.source` 分流 + 注释心跳不判活保持）。拒 codex MASQUE 直引（窄域代理非 app 传输，Gate 拒保持）+ opencode 分享形 relay（异步副本语义非执行语义，出站有界 128 + 三门保持）+ 分页 cursor 当续传令牌（本仓单源头另设保持）+ 固定 2s 重连（无退避惊群，本仓指数退避保持）+ 无界队列（本仓有界 + 具名 shed 保持）+ 引擎内影子桶/DB（bridge TQ1 冻结保持）。

超越机会（合理范围）：缺省零出站 + 出站常驻可数（stats 64 键 + audit 256 环 + 送达等式）+ QUIC 只见证不谎绿 + 纯面单源可门测 + fail-closed opt-in，四家均无此收敛；本轮补齐具名指针与可执行 harness 即超越（保守即正确，不冒进）。

## V2. 整改任务（问题→方案→验收一一对应）

### V-T1 文档指针与 pin hygiene（V-G1/V-G2/V-G3，P0，docs-only）
- 问题：模板举例、见证头注、重入表 pin 列三处滞后或缺失。
- 根因：pin 跟进后举例与头注手工填，未与 pin 单源联动；重入表只冻开关。
- 目标形态：bridge §4.2 举例与现行 pin 同步（`rev=90906875… date=2026-10-07`，注“举例非门限”）；新见证复验头注同源；§13.1a ③行补 pin 三列（待落定）；旧 2 行 witness 标记 superseded。
- 方案：改 4 份文档（bridge §4.2 举例行 + codeServer888 §13.1a ③行 pin 列 + ROADMAP ③行 bridge 行号指针 + verify 旧 log 首行 superseded 注记），零 src/零 pin 值改。
- 范围：上列 4 文件；不碰 `src/`、`NEXTPAS_CORE.pin` 值、`tests/`。
- API/架构调整：无 API 变；无新 `uses`；`check-modules` 白名单文案不变。
- 实现顺序：Wave0 首批（docs-only，可 3 并行）。
- 前置依赖：V0 证据（已齐）。
- 测试与验证：`make docs-check` 绿；`grep -n "90906875" docs/nextpas-core-bridge.md docs/plans/verify/codeserver888-l5-quic-witness-20261007.log` 命中；`grep -n "superseded" docs/plans/verify/codeserver888-l5-quic-witness-20261003.log` 命中；三表 §4.2 引用一致。
- 性能要求：无。
- 兼容性/迁移影响：零行为变；旧端无感知。
- 完成标准 V-A1：上列 3 断言绿；`check-duplication` 绿。

### V-T2 Gate 调用点与门禁收紧（V-G4/V-G5/V-G10，P0，脚本 + 纯面）
- 问题：daemon 可绕门；impl 直链可漏网；doctor 展示缺 quic 对等断言。
- 根因：Gate 只在 CLI 入口；白名单按前缀放行；门与展示分层后展示侧未钉。
- 目标形态：daemon 双入口保持签名/行为零变 + 纯面断言钉住调用点同源；`check-modules.sh` 收紧为 facade 白名单（`relay.dial/link` 仅 `ConnectWebSocket/UpgradeWebSocket` + relay 纯面，`http.impl.*`/`http.ext.*` 一律红）；doctor quic 行展示与门文案同源（只报不拦）。
- 方案：改 1 脚本（`core_denied` http 分支加 impl/ext 否决）+ 1 门测纯面（daemon transport gate 同源断言 + doctor quic 行断言，test_http 内增量）+ 2 文档行（CONTRACT 出站行到达刀 fail-closed 形状：skip Start + 记 audit）。
- 范围：`scripts/check-modules.sh` + `tests/server/test_http.lpr` gate/doctor 段 + 2 文档行；不改 daemon 签名/拨号/pin。
- API/架构调整：新增纯断言 2 个；无 wire 变；无新 `uses`。
- 实现顺序：Wave1（脚本先行，门测随后；test_http 同文件按段错峰合入）。
- 前置依赖：V-T1 行号（注释引用 bridge §4.2）。
- 测试与验证：`scripts/check-modules.sh` 绿（含新增 impl 探针红测：临时引 `http.impl.h3` 即红）；`test_http` 既有 gate/three-way 仍绿 + 新用例绿；真机 `hub.transport=quic` 启动拒文案逐字节一致。
- 性能要求：纯函数 O(1)；脚本扫描线性；门测 p99<1ms 量级。
- 兼容性/迁移影响：二进制行为零变（恒 False）；旧端无感知；到达刀切 True 即放行（另刀，需 pin + worktree）。
- 完成标准 V-A2：脚本收紧绿 + 门测增量绿 + witness 复验 exit 3。

### V-T3 gated 3 转验收 harness 扩展（V-G6/V-G7，P0，tests + docs）
- 问题：gated 3 仅门放行，无四场景 QUIC 矩阵；quic 键无握手/重连/isReplay 路径断言。
- 根因：纯面先行只冻门。
- 目标形态：gated 3 扩展为有效键矩阵：以 `transport=quic` 落定键跑 S1 排队串行 + S2 审批竞态 + S3 cursor 续传零重放 + S4 洪泛 shed（`data.source` 分流）对等断言，零拨号（拨号恒 WSS，键仅统计/审计）；形状 64/256 不变；未知串一句语义钉住（V-G12 联动）。
- 方案：`test_http` gated 3 段增量 + stats/audit quic 键路径增量；`codeServer888.md` §13.1③ DoD 补“有效键矩阵先行，真拨号矩阵随门面到达”一句；server CONTRACT 统计行补 quic 键注记。
- 范围：`test_http` + 2 文档行；不改 link 实现（键逻辑已冻）。
- API/架构调整：无形状变；无新统计键（复用 `transport=quic` 键，`local` 正交保持）。
- 实现顺序：Wave1（V-T2 之后，同文件段错峰串行）。
- 前置依赖：V-T2 函数名与白名单冻结。
- 测试与验证：`test_http` 增量绿 + 形状断言（64/256 常量钉住）；缺席 Skip 保持，零加时。
- 性能要求：stats 64 键线性、audit 256 环常量；门测内断言 p99<1ms 量级；不新建 bench。
- 兼容性/迁移影响：加性断言；旧桶行为不变。
- 完成标准 V-A3：增量绿 + 形状钉住 + DoD 可执行。

### V-T4 QUIC 参数与语义冻结（V-G8/V-G12，P1，docs-only）
- 问题：参数无码锚；首帧预算对 UDP 偏紧未声明；未知串两处易误读。
- 根因：§13 文档-only 未给到达刀判据之外的预算声明。
- 目标形态：§13.1③参数表补首帧预算 QUIC 值（到达刀 5s 取严，codex MASQUE 同形；现行 1000ms 保持 WSS 路径零变）+ ALPN/UDP/TLS/0-RTT/头/isReplay 判据保持；CONTRACT 出站行补未知串一句（不建空桶但记 `UnknownTransportDrops`）。
- 方案：3 文档行；零 src 变。
- 范围：codeServer888 DoD + server CONTRACT + config CONTRACT 折叠分工句保持。
- API/架构调整：无；明确“本轮不抽象，到达刀再抽象”（YAGNI 保持）。
- 实现顺序：Wave0 docs-only，可与 V-T1 并行（不同文件）。
- 前置依赖：V-T1 行号。
- 测试与验证：`docs-check` 绿；三处同语 grep 命中。
- 性能要求：无。
- 兼容性/迁移影响：零。
- 完成标准 V-A4：参数表可执行 + 未知串一句冻结。

### V-T5 bench-quic 可执行规格（V-G9，P2，docs-only）
- 问题：性能要求空白。
- 根因：无可测对象前不造空门正确，但缺可执行规格。
- 目标形态：codeServer888 L4 行补 bench 规格（负载窗 8 streams×16384B + 3 次重跑取优 + 握手时延/续传零重放/退避抖动三指标 + 结果落盘 verify + 不设阈值）；L4 三口径阈值零改（`benchmarks/bench-slow-thresholds.txt` 不动）。
- 方案：1 文档行；不新建 bench 二进制。
- 范围：文档 1 行；不碰 benchmarks/阈值/Makefile。
- API/架构调整：无。
- 实现顺序：Wave0 独立，可与 V-T1 同批。
- 前置依赖：无。
- 测试与验证：阈值文件零改动（`git diff -- benchmarks/` 空）；`bench-check` 沿用 L4 基线。
- 性能要求：本轮不对 quic 设吞吐/握手数字门（无对象不断言）。
- 兼容性/迁移影响：零。
- 完成标准 V-A5：规格行存在 + 阈值零改。

### V-T6 线程模型备忘与到达刀清单（V-G11/V-G14，P1，docs-only）
- 问题：QUIC 多流线程模型未评估；到达刀缺五件清单。
- 根因：WSS 单流假设未声明 QUIC 分流判据。
- 目标形态：bridge §4.2 补到达刀备忘（单流直换 vs 流 demux 二选一判据：core 门面暴露流接口即 demux，否则单流直换；link 单线程半双工保持，另起写线程需 core 并发写面先行）+ 五件清单（规格 + pin 三要素 + registry 登记 + Gate True + gated 3 在场绿 + worktree 流程 AGENTS.md#7）。
- 方案：2 文档行；本轮不开 worktree。
- 范围：bridge §4.2 尾 + codeServer888 §13.1③重入句；不碰 src。
- API/架构调整：无；到达刀才允许新 `uses`（确切落定名）。
- 实现顺序：Wave1 docs 部分，可与 V-T3 并行。
- 前置依赖：V-T1 行号。
- 测试与验证：`docs-check` 绿；`grep -n "demux\|worktree" docs/nextpas-core-bridge.md` 命中。
- 性能要求：无。
- 兼容性/迁移影响：零。
- 完成标准 V-A6：备忘 + 清单可执行。

### V-T7 门测矩阵收敛（V-G13，P1，docs-only）
- 问题：验收位分散；计数口径易迷。
- 根因：L5 口径未给计数同步句。
- 目标形态：`docs/server/tests/focused-gate.md` M14-L5 指针节补计数同步句（42 规范不变 + test_http 75 口径 + 2 跳可达）+ 本章声明即转验收现行单源；ROADMAP ③行 bridge 指针保持。
- 方案：3 文档行；零 src/零门测逻辑变。
- 范围：focused-gate + ROADMAP 口径行。
- API/架构调整：无。
- 实现顺序：Wave2 收尾（待 V-T2/V-T3 用例名冻结）。
- 前置依赖：V-T1..V-T6 用例名冻结。
- 测试与验证：`docs-check` 绿；新人按指针 2 跳可达 quic 用例。
- 性能要求：无。
- 兼容性/迁移影响：零。
- 完成标准 V-A7：指针 2 跳可达 + 口径对齐。

## V3. 实施顺序、依赖与并发优化（按依赖×风险×收益，不简单罗列）

- 依赖图：V0(已齐)→V-T1→V-T2→V-T3；V-T1→V-T4/V-T5/V-T6/V-T7；V-T5 独立。
- Wave0（docs-only，3–4 并行，读多写少）：V-T1（bridge/registry/CONTRACT 指针 + pin 举例）+ V-T4（DoD 参数 + 未知串一句）+ V-T5（bench 规格行）+ V-T7 草稿（指针框架，终稿待 Wave1 用例名冻结）。不同文件可 3-4 并行。
- Wave1（脚本 + 纯面 + docs，2 并行，写窄并发）：V-T2（check-modules 收紧 + test_http gate/doctor 段）先行；V-T3（test_http gated 3/stats 段 + DoD 有效键矩阵句）随后——test_http 同文件按段错峰串行合入，docs 部分可与 V-T2 并行。V-T6 备忘搭 Wave1 同批。
- Wave2（收尾串行）：V-T7 终稿（待 V-T2/V-T3 用例名冻结）→ V4 最终验收。
- 重型构建排队（load 高企期）：开工前 `uptime;free -h;ps aux --sort=-%cpu | head -n 15` 确认 load < nproc 再启动；同一时刻全机重型 ≤3、同仓 ≤1（`flock -n /tmp/grok-build-slot-1..3.lock` 非阻塞抢，抢不到即做只读工作，每 30s 心跳，最多等 5 分钟）；编译默认 `-j12` + `timeout 1200`，单 bench `timeout 300`；本轮日常只跑 `docs-check` + `check-modules` + `test_http` 单套件，`make test` 全量留收尾 load 回落后；`bench-repeat` 常驻不启动（需用户明确批准）。
- 落盘节奏：每任务先落盘再下一任务；中断可从本章 + `progress.md` 轮次恢复；完工过程性内容合并回 `findings.md`/`CHANGELOG.md` 后归档。

## V4. 最终验收流程（严格、可执行）

1. 指针闭环：`grep -n "§4.2" docs/plans/codeServer888.md docs/server/CONTRACT.md docs/module-registry.md docs/nextpas-core-bridge.md` 四表 §4.2 引用存在；`grep -n "90906875" docs/nextpas-core-bridge.md docs/plans/verify/codeserver888-l5-quic-witness-20261007.log` pin 同步；`grep -n "superseded" docs/plans/verify/codeserver888-l5-quic-witness-20261003.log` 旧版标记存在。
2. 轻门：`make docs-check` 绿；`scripts/check-modules.sh` 绿（含 impl 探针：临时引 `http.impl.h3` 即红，探后复原）；`scripts/check-duplication.sh` 绿。
3. 单套件：`make test-server`（load 门控下优先 `test_http` 单二进制）——`test_http` 注册 = 常驻通过 + 6 门控跳过（V-T2/V-T3 +2 纯面/矩阵；失败 0，跳过全系 `CODE888_TEST_*` 缺席）；`relay transport gate` + `three-way` + `quic facade available single-source` + `relay quic baseline frozen` + `reentry quic facade (gated 3, Skip)` 五用例名存在；`CODE888_TEST_QUIC_FACADE` 缺席即 Skip、零加时。
4. 见证复验：`hub.transport=quic` 真 daemon 启动拒文案逐字节一致（`error: server daemon: hub.transport=quic unavailable (no QUIC facade; use wss|tcp)`）+ `WITNESS_EXIT=3` + 新 log 6 要素齐（时间/pin rev+date/HEAD/命令/版本/load）。
5. 形状冻结：`kRelayStatsMaxKeys=64` + audit 256 环常量钉住；`benchmarks/bench-slow-thresholds.txt` 零改动（`git diff -- benchmarks/` 空）；`TRelayLinkConfig` 字段数不变；`RelayLinkDialOnce` 拨号仍 `ConnectWebSocket`（QUIC dial 0 命中）；`QuicFacadeAvailable` 恒 False。
6. 行为零变：`git diff --stat -- src/` 仅白名单外零行为变（本章 docs + 脚本 + 门测增量，拨号/门恒 False 文案逐字节一致）。
7. 文档收敛：focused-gate L5 指针 2 跳可达；ROADMAP ③行 bridge 指针存在；本章覆盖矩阵 V-G1..V-G14 → V-T1..V-T7 → V-A1..V-A7 无遗漏（逐项勾选）。
8. 全量（load 回落后收尾）：`make test` 聚合绿（通过/失败/跳过数落盘），`version`/`--help` 双跑一致；`git status --porcelain` 可说明，一次性草稿在 /tmp 不进仓。
9. 记录：每步命令 + 通过/失败/跳过数写入当轮 `progress.md`（R 编号、起止时间、目标/改动/验证/结论/下一步），结论汇总进 `findings.md`，对外变更进 `CHANGELOG.md`。

## V5. 三轮审查记录（本版已修复，只留终版）

- 完整性审查：V-G1..V-G14 → V-T1..V-T7 → V-A1..V-A7 全覆盖；初稿缺 V-G10 doctor 行与 V-G12 未知串一句，已补；初稿 §13.1①②④⑤⑥误纳入实现，已退为“另刀重入判据”；旧 Q 章 R-T6 悬空由本章 V-T7 声明闭环。
- 一致性审查：初稿 V-T4 加 `TQuicDialKind` 抽象（过度设计，与 YAGNI 矛盾）→ 改为文档冻结零抽象；初稿 V-T2 改 daemon 签名加 Gate 返回值（API 破坏，过程无返回值）→ 改为注释 + 纯面 + 到达刀形状冻结；初稿 core 新单元名预设（与“只定规格不预设名”矛盾）→ 改为规格 + 落定名以 core worktree 为准；初稿 V-T2/V-T3 并行同改 test_http（同文件冲突）→ 改为段错峰串行 + docs 并行；无任务冲突、无方向错误、无顺序矛盾。
- 可执行性审查：每任务修改对象到文件/函数/行级；验证命令均为现存目标（`docs-check/check-modules/check-duplication/test-server` + grep 断言 + witness 复验）；完成标准均为可断言谓词（门测数 + 逐字节文案 + 常量钉住 + Skip 数 + 零加时）；`[未验证]` 单列见附录 V。
- 并发优化：Wave0（4 路 docs-only 并行）+ Wave1（2 路：V-T2 与 V-T3-docs 并行，test_http 同文件段错峰串行）+ Wave2（串行收尾）；总并发度 3-4，读多写少，写窄并发 ≤2；core worktree 本轮不开（零 core 改动），到达刀单开 1 个（同仓只占 1 槽）。

## 附录V 不确定项（标 `[未验证]`，不得当事实）

- 全量 `make test` 本轮未重跑 `[未验证]`（load ~70，待收尾）。
- core 新 QUIC 出站门面名与 pin rev `[未验证]`（以 core worktree 内 `core/AGENTS.md` + 落定名为准，本章只定规格模板）。
- codex MASQUE metrics 全貌、opencode/grok QUIC 数值表 `[未验证]`（未通读，不引为证据；本章不依赖）。
- `tcp` 跨主机与真 hub 双端参数 `[未验证]`（沿 §13.1 另刀，本章只冻 ③ 参数）。

---
# M14-L4 双边对标 grok-build 三口径整改 Plan（现行单源追加章 · 2026-10-08）

> 目标：M14-L4 从“单边基线报告（grok 侧无同机可跑二进制，非双边胜负结论）”推进到“双边可复现对标（同机 + 同六要素 + 版本 pin + 见证落盘 + 基线 JSON 规格）+ 三口径文档指针冻结 + 门禁完整性补齐”，L4 三口径阈值零改动，`bench_quic` 占位沿 M14-L5-③（编译过不卡门，结果落盘，不设阈值）。
> 锚点：`docs/plans/codeServer888.md` §8/§9c/§12-L4；`docs/plans/verify/codeserver888-l4-bench-20261002.md` + `codeserver888-l4-bench-20261005.md`；`docs/tui/PERFORMANCE.md` §4.1/§4.1b/§4.4；`docs/plans/grok-build-baseline.md` §0/§1/§5；`docs/nextpas-core-bridge.md` §4/§4.2；`docs/module-registry.md`；`docs/server/tests/focused-gate.md`；`scripts/bench-check.sh` THR 表；`benchmarks/bench-slow-thresholds.txt`。
> 范围冻结（主模块为 `server` + `tui` + `runtime` 的 bench 面，先读 CONTRACT 再实现再门测绿；一次主攻一个模块，同波内独立文件可并行）：允许改 `benchmarks/turn/bench_turn.lpr`（头注）+ `benchmarks/` 注释行 + `tests/server/test_http.lpr` 零改（本章不改门测逻辑）+ 指针文档（codeServer888 §8/§12-L4、PERFORMANCE、focused-gate L4 指针、ROADMAP M14 行、bridge 指针行）。越界禁区（另刀，只留重入判据）：core 内新 bench 门面/线程数门面（到达刀按 AGENTS.md#7 开 worktree，在 core 内完成 + 自测 → 安全合流 → 清理）、对照仓源码改动（只读 + `CARGO_TARGET_DIR=/tmp` 外置构建，禁写对照仓）、QUIC 真实现（沿 M14-L5-③ §13.1③）、跨主机组网/真 hub 双端（沿 §13.1①②④⑤⑥）、`runtime/session/tools` 业务语义。
> 纪律：底层只 `nextpas.core.*` facade，禁 RTL 直用；禁 `http.impl.*` 直链；关键设计写借鉴/拒绝/理由，实现不 `uses` 对照仓；core 零改动不开 worktree（本轮不开，到达刀开）；阈值零改动（`git diff -- scripts/bench-check.sh benchmarks/tui/bench_tui.lpr benchmarks/bench-slow-thresholds.txt` 空）。
> 前任本文件 M14-L5-③章（2026-10-07）与 M14-L3/内核/TUI/L/H/R/D/Provider 章保持不动，历史以 `git log -- docs/remediation.md` 为准。本章是 M14-L4 现行单源，执行只认本章。

## B0. 基线事实（2026-10-08 只读证据，不猜）

- L4 现状分层：单边基线两报告已落盘。`codeserver888-l4-bench-20261002.md:16-27`（`make bench-check` 全绿 + 阈值零改 + `bench_sched` 等效覆盖注 + turn `ceil(N/44)×单turn` N=256→1865ms 饱和约 137 turn/s + reactor F2 三事 + TUI 19 项 + t18b）+ `codeserver888-l4-bench-20261005.md:5-9,30-60`（`NEXTPAS_CORE=1e22f5e BENCH_MIN_MS=300 BENCH_REPEAT=3 timeout 3600 make bench-check` 单次全量 EXIT 0，5 腿各 3 轮，48 通过 WARN 1（`tui.DiffInto.multi-dirty10 55.54µs≤215` 紧门 86）失败 0，`no-threshold` 9 行；turn 快体 `Stats 49.89µs≤350 / Gate 106.63µs≤950 / Retry 299.88µs≤2500` + turn_real `Feeder 67.29µs≤350 / AsyncPending 54.46µs≤300` + reactor `peak-workers 49.28µs≤250` + 重型 256×4×8 `responses 1024/1024 elapsed 23ms 43326–44521 rps peak_threads 10` + TUI 24 行 23 PASS 1 WARN）。两报告 §4 均为诚实口径：“grok-build 侧无同机可跑二进制，本次为单边基线报告，非双边胜负结论”。
- turn 口径：`benchmarks/turn/bench_turn.lpr:1-30` 头注（真实 daemon + fake `TSleep` 延迟 + N 互异 session 各一异步 turn，读数取 core turn 池计数器；缺省 64/300/64）+ `:72-188 RunWave`（`SetConnMaxWorkers/SetConnMaxTurnWorkers` + `TFakeProvider.SetDelayMs` + 每 25ms 采样峰值 + Deadline 120000ms + `Rps=AN/Secs`）+ `:190-274` 快体（`turn.Stats.snapshot` 200 次 `TurnStats` 锁读 + `turn.Gate.acquire-release` `TSessionGateTable.Create` 在窗内 + 200 次往返 + `turn.Retry.always-fail` 恒 500 + 50 次出站 `Hops<>50` 抛异常）+ `:276-289,322-341` `BENCH_MIN_MS/BENCH_FAST` + `:292-307` suite 3 Adds。`bench_turn_real.lpr:1-20`（真 H1 + SSE 本地端点，读 PoolStarted/FeederLive/ThreadCount 三层，缺省 128/20/0）+ `:54-77 ThreadCount`（`/proc/self/status "Threads:"` 手写解析，非 Linux -1）+ `:80-111` 快体（`turn.Feeder.live-read` + `turn.AsyncPending.snapshot` 纯读数无夹具）+ `:154-292 RunReal`（`StartMockLLM` 本地 SSE + 真 H1 客户端 + SSE 桥 + 每 25ms 三层采样 + Deadline 180000ms）。阈值 `scripts/bench-check.sh:153-169`（`Stats 350 / Gate 950 / Feeder 350 / AsyncPending 300 / Retry 2500 / peak-workers 250`；200ms 窗 4 轮最差×5）。容量单源 `src/code888.version.pas:271 CODE888_TURN_POOL_CAP=8` + `src/code888.runtime.sched.pas:87-94 kSchedTurnMaxRunning=CAP` + daemon `TurnPoolCapEffective` 注入。头注残留旧数：`bench_turn.lpr:17-24`（生产默认 `ThreadPool(0)` 稳定 64；N>64 排队；`ceil(N/64)×单turn`；N=256→1332ms；饱和约 190 turn/s）与 L4-20261002（`ceil(N/44)×单turn`；N=64→670ms/128→1005ms/256→1865ms；饱和约 137 turn/s）与 L4-20261005 小探针（N=64 fake 300ms→2417ms、PoolStarted 峰值 13、吞吐 26 turn/s，高负载机仅记录）三数并存未冻结。
- reactor 口径：`benchmarks/reactor/bench_reactor.lpr:1-15`（1 reactor + 固定 worker 池，`未知方法 -32601` 走全路径零磁盘，判据响应收齐 + 线程有界，头注“打赢 grok-build 912 线程”）+ `:62-88 ThreadCount`（同上 duplicate）+ `:88-107` 快体（`reactor.Pool.peak-workers`：200 次 `ConnPoolStartedWorkers + ReactorBenchStats.Frames/DrainActivePeak/WatchPeak`）+ `:159-340` 重型（256×4×8）。F2（`bench_reactor.lpr:314-329` + server CONTRACT F2）：`perWake=1 / drainSub=连接数+1 / pumpPartial=0 / watchPeak=0 / sweepN=3-4`，决策不拆 reactor。
- TUI/sched 口径：`benchmarks/tui/bench_tui.lpr:96-103` t18b 常量（`DELTA 50 / COMPLETE 30 / VIEWPORT 16ms / SELHASH 1` + 同值 T00）+ `:917-945` 29 Adds（基础 12 + B134 4 + t18b 3 = 19；+ Layout 1 + Wave5a 4 = 24；+ FH-G 5 = 29）+ `:710-737 T18bCheckGate`（绝对阈 + 相对 `t00*11 div 10` + 1ms 容差，无 `iters`，失败 `Halt(1)`）。`scripts/bench-check.sh:20-170` THR 表约 53 项（双层门 `WARN=THR×0.25 / FAIL=THR×0.40`，下限对称 `LIM×4/LIM×2.5`；`FoldStreamDeltas 2500` B123 例外）。`PERFORMANCE.md:60-70` §4.1（打字 2.08µs 62×超 / 全屏 67.5µs 2.1×超 / viewport-100k 155µs 60fps 余量 100× / 追加吞吐 207 万行/s 300×超 / grok 等价渲染路径同机 release 对比）+ `:76` 口径统一行（执行真相 = `bench-check.sh` THR + t18b 常量；`ThemeValidate 1480` vs 验收目标 2000 并存）+ `:90-109` §4.1b（sched 6 行：`Decide 5 / Gate.fast 225 / burst 46500 / Flock 1680 / combo 8100 / poolReuse 10800`；取数源 `bench_sched.lpr`，回归门以 `bench_phase1` 为准）。`benchmarks/bench-slow-thresholds.txt:1-8` 仅定性 4 行，无数字阈，备查不进门。`Makefile:326-328`（`bench_sched` 同函数体等效覆盖，不重复进门）+ `:335-347 bench-slow`（全波形 + `bench_sched` 全量，`reference only, not gated`）+ `:392-403 bench-check`（`BENCH_MIN_MS=300 / BENCH_REPEAT=3` + 5 腿，turn 两腿 `BENCH_FAST=1`）+ `:264-267` 8 开关透传（含 `CODE888_TEST_QUIC_FACADE`）。`scripts/bench-repeat.sh:1-53`（缺省 3 轮取优，上限取小/下限取大，原文 stderr + 合成 stdout，经 `bench-check.sh`）。
- grok 对端（只读对照仓源码，不抄 API；对照仓 rev 见 `docs/plans/grok-build-baseline.md:10-16`）：turn 调度 grok 为会话级 spawn 单层（`xai-grok-tools/.../task/admission.rs:1,6,10-13,108-123` `Session-scoped spawn DEFAULT_MAX_CONCURRENT=32 LimitBehavior Queue/Fail admit→Start/Enqueue/Reject`；`scheduler/` 为 `/loop` 间隔调度非 turn 调度）+ hub-sdk tool 调用面三级准入（`common/xai-computer-hub-sdk/src/admission.rs:1-12,27,32-38,47-60` `Three-tier session→connection→global 1024/16/256/3s TOOL_BUSY -32016 overloaded_response 单源 retryable:true`）；reactor grok 为瘦 `tokio::select!`（`pager/src/app/event_loop.rs:1-4,34` + `RESIZE_DEBOUNCE=16ms`）+ leader 独立进程（`shell/src/leader/mod.rs:1-30` `single-leader-per-machine MvpAgent + IPC ~/.grok/leader.sock` + `lock.rs:36-50` socket/lock 配对）；TUI grok 为 criterion 四基准（`pager/benches/render.rs:1-5,28` per-frame + setup 不计入 + `REVEAL 3000`；`resize.rs:1-7,14-19` 120×50 + `TURNS 400` ~3200 entries/5MB；`search.rs` `CORPUS 30000`；`edit_highlight.rs`）+ shell benches（`shell/benches/session_list.rs:1-17` warm-process 3000 workspaces/9864 summaries `cargo bench --bench session_list` 4–8 分钟；`child_replay_lookup.rs`；`fork_copy.rs`）+ PTY harness（`pager-pty-harness/benches/pty_bench.rs` 真二进制 PTY + `--write-baseline/--baseline` + `>15% p99` 回归门）。`grep -rn "bench_turn|bench_reactor|perWake|pumpPartial" ~/projects/grok-build` 零命中（无同口径数）；`grep -rn "divan" ~/projects/grok-build` 零命中（criterion 有，divan 无；codex 图像 bench 用 divan `with_inputs` 计时窗排除）；本机 `~/projects/grok-build/target` 不存在（无同机可跑二进制，需 `cargo build/bench`，session_list 单基准 4–8 分钟）。codex 分层 cap（`app-server-transport/.../mod.rs:24,51 CHANNEL 128 + OVERLOADED -32001`；`websocket.rs:48-49` 出站 32K + 编译期断言）+ opencode 四件分离（`packages/llm/src/route/framing.ts:8-25` + `route/transport/http.ts` + `route/client.ts` + `Retryable{message,action?} RETRY 2000/BACKOFF 2/JITTER 0.25/MAX 30s`）。
- 门禁/文档债：`focused-gate.md` 内 `grep L4|bench|threshold|PERFORMANCE` 零命中（仅 M14-L5 指针 `:275` 五用例名）；`Makefile` 行号漂移（任务书 `L320-322/L377-381` 实为现行 `:326-328/:392-403`）；`PERFORMANCE.md:76` 写 `5 轮 min×5` vs `bench-check.sh:13-19` 写 `5 轮最差×5` 矛盾；`bench_tui.lpr` 任务书 `L82-90` 实为 `:96-103`；`PERFORMANCE.md:213` 宣称 `tui.DiffInto.dirty-sweep THR 3500` 但 `bench_tui.lpr:917-945` 29 项无此 Add 且 THR 表无此行（ghost）；`bench_sched.lpr:356-362` 8 项（含 `ExecAdmit.mult` + `Team.pool-stats`）vs `bench_phase1.lpr:882-887` sched 段 6 项（无此二项）→ `ExecAdmit.mult:30`（`bench-check.sh:94-99`）实际未进默认门（`bench_sched` 不在 `bench-check` 依赖内）；`Team.pool-stats` 无阈值行原样 `no-threshold`（9 行之一）；`bench_sched.lpr:274-312` `Team.pool-stats` 窗内建 team（有意快迭代）；core `nextpas.core.os.procinfo.pas:31-82` 仅 RSS/cgroup/`StatusKbFieldToBytes`，无线程数门面（两份 `ThreadCount` 手写解析保留依据）。pin 现行 `NEXTPAS_CORE.pin:45-49 rev=6deec8ca137230b4731c46e27e7c7fc019ee9481 date=2026-10-08`（d2679918 WS 升级修复跟进 + 6deec8ca13 SortFlat 链接修复跟进后；remediation Q0 仍举例旧 `4141c800…/2026-10-05`，值例滞后）。负载现行 `load 76`（6 天 uptime，62G/38G avail），`/` 高水位沿 L4-20261005 约 90–91%。
- 负载纪律沿用：开工前 `uptime;free -h;ps aux --sort=-%cpu | head -n 15`；重型全机 ≤3、同仓 ≤1；`flock -n /tmp/grok-build-slot-1..3.lock` 非阻塞抢；编译 `-j12 + timeout 1200`，bench 单次 `timeout 300`；日常只跑轻门，`make test` 全量留收尾；`bench-repeat` 常驻不启动。

## B1. 问题—根因—目标总表（全部有行级证据，每行必有任务与验收）

| ID | 问题（证据） | 根因 | 目标形态 | 任务→验收 |
|----|--------------|------|----------|------------|
| B-G1 | 双边缺失：两 L4 报告 §4 诚实声明单边基线；`~/projects/grok-build/target` 不存在，无同机可跑二进制；`grep bench_turn\|bench_reactor\|perWake\|pumpPartial ~/projects/grok-build` 零命中，无同口径数 | 双边 harness 从未立项，对端需 `cargo build/bench`（session_list 单基准 4–8 分钟）+ 高负载期排队 | 双边见证规格冻结（同机 + 同六要素 + 版本 pin + `CARGO_TARGET_DIR=/tmp` 外置构建不脏对照仓 + 见证落盘 + 基线 JSON 规格 docs-only）+ 首次双边数落盘（不设新门，不判胜负，先补数） | T-B1→A-B1 |
| B-G2 | turn 头注三数并存未冻结：`bench_turn.lpr:17-24`（64/`ceil(N/64)`/190 turn/s）vs L4-20261002（44/`ceil(N/44)`/137 turn/s）vs L4-20261005 小探针（N=64→2417ms/峰值 13/26 turn/s 高负载仅记录）+ `D37_GLOBAL_CAP=16` 名义 vs `CODE888_TURN_POOL_CAP=8` 现行 | 头注随版本演进未跟（64 自适应 → 8 护栏），探针 load 差异未注 | 头注冻结为现行 8 护栏 + 三数归位（64 为历史自适应注脚；44 为核数归一公式分母；13/26 为高负载单样本仅记录）+ `D37_GLOBAL_CAP` 注明名义对照值非生效值 | T-B2→A-B2 |
| B-G3 | `turn.Gate.acquire-release` `Create` 在窗内（`bench_turn.lpr:214-231`）与 codex divan `with_inputs` 排除原则表述未对齐；附录 A 称“有意纯开销本体”但 bench 头注无此句 | 计时窗审计结论只在 verify 附录，未回写 bench 头注 | bench 头注补一句窗语义冻结（200 次均摊 + `Create` 为本体，`bench_turn_real` 两快体纯读数无夹具对照），零代码变 | T-B2→A-B2 |
| B-G4 | `sched.ExecAdmit.mult:30`（`bench-check.sh:94-99`）实际未进默认门：仅 `bench_sched.lpr:358` 有，`bench_phase1` 无；`Makefile:326-328` 明示 `bench_sched` 不重复进门 | 同函数体镜像快跑时漏加 phase1 侧，门注释与 THR 表脱节 | 二选一冻结：phase1 侧补同函数体 + 进门，或 THR 行注记“`bench_sched` 快跑取数，默认门豁免”并删表行；本章选前者（同函数体内聚，与 §4.1b 同源） | T-B3→A-B3 |
| B-G5 | 完整性两洞：`Team.pool-stats` 无阈值 `no-threshold` 仅打印（9 行之一）+ `PERFORMANCE.md:213 dirty-sweep THR 3500` ghost（29 Adds + THR 表均无此行） | 前者窗内建 team 有意快迭代未补阈值决策；后者文档先行、bench 未落地 | `Team.pool-stats` 冻结为 `no-threshold` 有意（窗内建 team 快迭代，回归门以 poolReuse 为准，注释回写两处）+ ghost 二选一（补 bench Add + THR 行，或删 PERFORMANCE 宣称行；本章选后者，数量级门已由 F-series 覆盖） | T-B3→A-B3 |
| B-G6 | TUI 文档三漂移：项数 19/24/29（`bench_tui.lpr:917-945` 29 为真相）；t18b 行号 `L82-90` 实为 `:96-103`；THR `5 轮 min×5`（PERFORMANCE:76）vs `5 轮最差×5`（bench-check.sh:13-19） | 文档随 bench 演进未跟（B134/t18b/Layout/Wave5a/FH-G 五批累加）；生成器中位数×5 vs 手工最差×5 口径混写 | 三处冻结（29 项分批谱系 + 确切行号 + 最差×5 为手工门真相，min×5 为生成器预警口径，PERFORMANCE 加括号注记），零阈值变 | T-B4→A-B4 |
| B-G7 | `bench-slow-thresholds.txt:1-8` 仅定性 4 行无数字阈，与 codeServer888 §9c “落盘 `benchmarks/` 阈值行”观感不符 | 慢波形秒级波动不进门（N11）正确，但“阈值行”落点未书面冻结 | 书面冻结：慢波形备查不进门，数字门唯一真相为 `bench-check.sh` THR + t18b 常量；slow 文件补一行“备查不进门，数字门见 bench-check.sh”首行注记，不增数字阈 | T-B4→A-B4 |
| B-G8 | focused-gate 零 L4 指针（`grep L4\|bench` 零命中）+ `Makefile` 行号引用漂移 + pin 值例滞后（remediation Q0 `4141c800` vs 现行 `6deec8ca13`，2026-10-08 WS 升级修复 + SortFlat 链接修复两次跟进后） | L5 指针已立（`:275` 五用例），L4 未立；行号/值例随改动未跟 | focused-gate 加 L4 指针节（只指用例名 + CONTRACT/verify 行号，不复制语义；42 规范数不变，另起段）+ 三处行号/值例同步（Makefile 现行号 + pin 现行 rev/date + t18b 现行号） | T-B4→A-B4 |
| B-G9 | 大语料 + 基线 JSON 缺失：grok 有 30k search / 5MB resize / 3000 reveal / 3000 workspaces-session_list + PTY `--write-baseline/--baseline` + `>15% p99` 门；本仓 corpora 较小（2000 串/10k 行 export）+ `bench-repeat` 取优无跨机 JSON 基线（D2/D3 另刀已在 L4-20261005 附录 B 登记） | 大语料固定 + JSON 基线从未立项（需另刀实现，本轮先冻规格） | docs-only 规格冻结（语料规模三档 + `BENCHMARK JSON` 行 + 机器指纹字段 + `--write-baseline/--baseline` 语义，零 `src/` 改动，实现另刀） | T-B5→A-B5 |
| B-G10 | resize 无效化路径无基准：grok `resize.rs:1-7` 三回归（源文本复用/AppearanceConfig 复用/`warm_measure_pages_above` 一次化）；本仓 `Layout.assemble 17000` 只钉装配，不钉 resize 宽度失效 | resize 基准从未立项 | docs-only 参数冻结（120×50 + 400 turns/5MB 同形语料 + 三回归断言形状，实现另刀；本轮不新增 bench Add） | T-B5→A-B5 |
| B-G11 | 全链路队列未同条件对比：`PERFORMANCE.md:80-81` 口径边界诚实声明（等价渲染路径已超 62×/2.1×，完整 App 全链路未比，需 pty 全链路复跑，另刀，不虚构） | 全链路 PTY 复跑口径从未立项（D4 另刀） | 本章不补数，只冻重入判据（真 TTY 对跑逐字节 + PTY 全链路复跑按 §4.4，另刀）；双边报告模板含“全链路未比”诚实行 | T-B1→A-B1 |
| B-G12 | 重复逻辑两处 + 映射缺失：`ThreadCount` 在 `bench_reactor.lpr:62` 与 `bench_turn_real.lpr:56` 逐字 duplicate + `BenchMinDuration/BenchFastOnly/ArgInt`/suite 样板四 bench 重复；过载码三名（本仓 `-32002 + source` vs grok `-32016 tool_busy` vs codex `-32001 OVERLOADED`）无映射行 | bench 二进制独立编译，公共 helper 从未抽取；三码各仓单源，未对照 | 本轮不抽公共单元（bench 独立二进制 + core 无线程数门面：`procinfo.pas:31-82` 无此面，建 helper 即新增跨 bench 依赖，得不偿失）→ 两处加“有意 duplicate”注记 + 过载码映射 docs-only 一行（不改码） | T-B6→A-B6 |
| B-G13 | 调度可调性三缺：grok `resolve_global_cap` env/Helm 级全局帽 + `admission_wait` 直方图；本仓帽全硬编码（version `CAP=8`/sched 全局 16/144）；`bench_sched` 同函数体镜像漂移风险（phase1 vs sched 双源） | 可调帽 + 指标从未立项；镜像等效覆盖正确但无一致性钉子 | docs-only 冻结（帽硬编码保持 + 启动拒语义不变；镜像一致性由 T-B3 phase1 补项顺带钉住；env 帽 + wait 直方图记另刀重入判据，零 `src/` 改动） | T-B5→A-B5 |
| B-G14 | 公平性两弱：CPU 未绑核（44 核共享机，3 轮取优降误报）+ `multi-dirty10 55µs` 紧门 53.75 WARN 边沿（`bench-check.sh:59,226-229`） | 共享机抖动 + 阈值近噪声 floor | 冻结公平性声明（未绑核 + 3 轮最优 + 持续结构回归仍每轮红）+ WARN 边沿只观察不调阈（阈值零改纪律；5 轮回写前不收紧，FH-G 同） | T-B7→A-B7 |

借鉴/拒绝（结合本机唯一引擎 + 薄 hub + Pascal + core 唯一底座，不照抄）：借 grok leader 独立进程 + socket/lock 配对思想（本仓 UDS 固定路径 + pid 互斥 + `control/ping` 复核已同形，保持）+ 三级准入单 deadline 单源 `overloaded_response`（本仓 D37 + 租户桶同码不同源 + 单源构造，保持；码值不照抄 `-32016`）+ criterion setup 不计入纯帧口径（本仓三口径快体夹具窗外已同形，T-B2 回写 bench 头注）+ 大语料固定（30k/5MB/3k workspace，本仓 T-B5 冻规格，实现另刀）+ PTY `--write-baseline/--baseline + >15% p99`（本仓 T-B5 冻语义，`bench-repeat` 取优保持）+ resize 三回归形状（T-B5 冻参数）+ codex `with_inputs` 窗排除表述（T-B2 对齐）+ codex 分层 cap 编译期不变式（`128 vs 32K + assert>`，本仓出站 link/outbox 另刀已记）+ opencode Transport/Framing/Protocol/Route 四件分离思想（本仓 provider `RoundTrip` 已有，不新建第二套 HttpClient）+ retryable 类型化（本仓 `-32002 data.source` 分流同形，保持）。拒 grok session_list 4–8 分钟重基准直引（本仓 session 索引另刀，不在本章烧机）+ codex MASQUE 直引（窄域代理非 app 传输，M14-L5-③已拒）+ opencode 固定 2s 重连（无退避惊群，本仓 1s 起 60s 封顶 + jitter + 300s 钳制保持）+ grok leader 全套照搬（归 codehub888，本仓只借排空思想）+ 双边阈值对赌（grok 数只落盘不设新门，阈值零改纪律保持）。

超越机会（合理范围）：同口径三 bench + 六要素留痕 + 双层门（WARN 1.25×/FAIL 2×）+ 阈值零改门禁（grok 无同口径，本仓两 L4 报告已落盘，T-B1 补双边数即超越）；送达等式 + shed 源键分流（`local-d37/tenant-relay` + `-32002 retryable`，grok 仅单源无源键，codex/opencode 无等式，保持）；reactor 不拆量化决策（F2 五值，grok 无同表，保持）；单 reactor + 固定池线程有界（恒 10，对打 912 线程，T-B1 补 912 出处注记）；Pascal + `nextpas.core.*` 唯一底座约束下同功能实现（对照仓无此约束，保持）。

## B2. 整改任务（问题→方案→验收一一对应）

### T-B1 双边见证规格 + 首次双边数（B-G1/B-G11，P0，docs-only + 见证跑）
- 问题：单边基线诚实但非双边胜负结论；全链路未比诚实但无重入判据。
- 根因：双边 harness 从未立项；对端需构建 + 重基准耗时 + 高负载排队。
- 目标形态：`docs/plans/verify/codeserver888-l4-bilateral-<date>.md` 首份双边报告落盘（含六要素 + 双边版本 pin + 双边数表 + “全链路未比”诚实行 + 不判胜负声明）；`codeServer888.md` §8 补双边指针行（只指报告名，不复制数）；对照仓零改动（`CARGO_TARGET_DIR=/tmp` 外置构建，target 不进对照仓）。
- 方案：见证命令三段（`cargo bench -p xai-grok-pager --bench render --no-run` 编译见证 + `cargo bench -p xai-grok-shell --bench session_list -- --list` 列项见证 + 本仓 `BENCH_MIN_MS=300 BENCH_REPEAT=3 timeout 3600 make bench-check` 复验行；全程 `CARGO_TARGET_DIR=/tmp/grok-bench-target`；load 门控下编译与 bench 分两段跑，重型槽位只占 1 个）。
- 范围：1 新 verify 报告 + codeServer888 §8 指针 1 行 + ROADMAP §8 见证行；不碰 `benchmarks/` 阈值、`src/`、`NEXTPAS_CORE.pin` 值。
- API/架构调整：无 API 变；架构无变（harness 为外部见证，非产品路径）。
- 前置依赖：D0 证据（已齐）；load 门控（`uptime;free -h` 先行，load>核数只做 docs-only 规格部分，见证跑记 pending）。
- 测试与验证：`ls /tmp/grok-bench-target` 外置产物存在 + 对照仓 `git status --porcelain` 干净（零改动证据）+ 新报告六要素齐（同数据/预热/多轮/固定优化/CPU/环境 + 双边 rev + load 行）+ `make docs-check` 绿。
- 性能要求：双边数只落盘不设新门；本仓阈值零改（`git diff -- scripts/bench-check.sh benchmarks/` 空）；对端数不断言胜负。
- 兼容性/迁移影响：零行为变；旧端无感知；无迁移脚本。
- 完成标准 A-B1：报告落盘 + 外置构建证据 + 对照仓干净 + docs-check 绿 + 阈值零改。

### T-B2 turn 头注冻结（B-G2/B-G3，P0，bench 注释 + 文档）
- 问题：三数并存易误读；窗语义只在附录。
- 根因：版本演进未跟注记；审计结论未回写。
- 目标形态：`bench_turn.lpr:17-24` 头注改写冻结（三行：现行 `CAP=8` 生效 + 历史 64 自适应注脚 + 44 核归一公式 + 高负载单样本仅记录声明）+ 窗一句（200 次均摊 + `Create` 为本体 + turn_real 纯读数对照）；`PERFORMANCE.md` §4.1b 补同语括号（不改数）。
- 方案：改 1 bench 头注块 + 1 文档括号；零逻辑变、零阈值变。
- 范围：上列 2 文件；不改 suite/Add/阈值/门测。
- API/架构调整：无。
- 前置依赖：D0 三数证据（已齐）。
- 测试与验证：`grep -n "CAP=8\|仅记录\|均摊" benchmarks/turn/bench_turn.lpr` 三语存在；`make bench-check` 复验沿 L4 基线（load 允许时，否则记 pending，阈值零改仍断言）；`check-modules` 绿（bench `uses` 无新增）。
- 性能要求：快体阈值零改；波形结论仍备查不进门。
- 兼容性/迁移影响：零。
- 完成标准 A-B2：三语齐 + 门绿（或 pending 记因）+ 零改阈值。

### T-B3 门禁完整性（B-G4/B-G5，P1，bench + THR 表 + 文档三选一冻结）
- 问题：`ExecAdmit` 实际未进门；`Team` 无阈值；ghost 行。
- 根因：镜像漏项；快迭代未决策；文档先行。
- 目标形态：`bench_phase1.lpr` sched 段补 `ExecAdmit.mult` 同函数体（与 `bench_sched.lpr:358` 同源，THR `30` 保持）+ `Team.pool-stats` 两处回写“有意 `no-threshold`”注记（`bench_sched.lpr:274-312` + `bench-check.sh` 无阈值段）+ `PERFORMANCE.md:213 dirty-sweep` 宣称行删除（F-series 已覆盖，THR 不增行）。
- 方案：phase1 加 1 Add（函数体复制 sched 同源，注释标同源行号）+ 2 注记行 + 1 文档删行；THR 表零增（`ExecAdmit 30` 已在表内，Team 不增行，ghost 不增行）。
- 范围：`benchmarks/phase1/bench_phase1.lpr` + `benchmarks/sched/bench_sched.lpr` 注释 + `bench-check.sh` 注释 + PERFORMANCE 1 行；不改 `src/`。
- API/架构调整：无；门形状不变（仍 5 腿，phase1 腿多 1 行断言）。
- 前置依赖：T-B2 头注行号（注释引用稳定后）。
- 测试与验证：`BENCH_MIN_MS=300 BENCH_REPEAT=3` phase1 腿复验 `ExecAdmit.mult` 行 PASS + `Team.pool-stats` 仍 `no-threshold` 打印 + `grep -rn "dirty-sweep" docs/tui/PERFORMANCE.md` 零命中 + `bench-check: 全部断言通过`。
- 性能要求：新增行沿双层门（`30×0.25 WARN / ×0.40 FAIL`）；Team 仍不设门。
- 兼容性/迁移影响：加性断言 1 行；旧阈值零变；无迁移。
- 完成标准 A-B3：增量绿 + ghost 清零 + Team 注记两处齐。

### T-B4 TUI/文档指针冻结（B-G6/B-G7/B-G8，P0，docs-only）
- 问题：项数/行号/推导口径三漂移；slow 阈值观感；L4 无指针。
- 根因：五批累加未跟；备查语义未书面化；L5 有指针 L4 无。
- 目标形态：PERFORMANCE §4.1 补谱系括号（12+4+3+1+4+5=29 + 五批名）+ THR 口径括号（手工门 = 最差×5，生成器 = 中位数×5 预警）+ slow 文件首行注记（备查不进门，数字门见 `bench-check.sh`）+ focused-gate 加 L4 指针节（`turn.Stats/Gate/Retry/Feeder/AsyncPending + reactor peak-workers + tui 29 项 + t18b 三门` 用例名 + CONTRACT/verify 行号，不复制语义；42 规范数不变）+ 三处引用同步（Makefile `:326-328/:392-403` + t18b `:96-103` + pin `6deec8ca13/date 2026-10-08`，d2679918→6deec8ca13 SortFlat 链接修复跟进同步）。
- 方案：4 文档文件行级改（PERFORMANCE + slow 首行 + focused-gate + codeServer888 §8 指针）；零 `src/`、零 bench 逻辑、零阈值。
- 范围：上列 4 文件；ROADMAP M14 行指针 1 行搭同批。
- API/架构调整：无。
- 前置依赖：D0 行号证据（已齐，本章 D0 即输入）。
- 测试与验证：`make docs-check` 绿；`grep -n "29 项\|最差×5\|备查不进门" docs/tui/PERFORMANCE.md benchmarks/bench-slow-thresholds.txt` 三语齐；focused-gate L4 指针 2 跳可达（指针 → CONTRACT/verify → bench 行号）；`git diff -- scripts/bench-check.sh benchmarks/` 空。
- 性能要求：无（文档-only）。
- 兼容性/迁移影响：零。
- 完成标准 A-B4：三语齐 + 指针 2 跳可达 + docs-check 绿 + 阈值零改。

### T-B5 语料 + 基线 + resize + 可调性规格（B-G9/B-G10/B-G13，P1，docs-only）
- 问题：大语料/JSON 基线/resize/lebens 可调三缺。
- 根因：从未立项，本轮先冻规格不实现。
- 目标形态：PERFORMANCE（或 codeServer888 §8 附录）补三规格块（①语料三档：search 30k / resize 400 turns-5MB 120×50 / reveal 3000 + session_list 3000 workspaces；②基线 JSON：`BENCHMARK JSON` 行 + 机器指纹字段 + `--write-baseline/--baseline` 语义 + `>15% p99` 回归判据；③resize 三回归形状 + env 帽/wait 直方图另刀判据），零 `src/` 改动，实现另刀。
- 方案：1 文档附录三块；不新增 bench Add，不改 THR。
- 范围：PERFORMANCE 附录 + codeServer888 §8 重入行；`benchmarks/` 零改。
- API/架构调整：无；到达刀再议 `core.bench` JSON 面（需 worktree，另刀）。
- 前置依赖：T-B4 谱系冻结（语料引用项数稳定后）。
- 测试与验证：`docs-check` 绿；三块标题 grep 可达；本轮不跑大语料 bench（记另刀）。
- 性能要求：本轮不设新数字门。
- 兼容性/迁移影响：零。
- 完成标准 A-B5：三块落盘 + 另刀判据可执行。

### T-B6 复用冻结 + 映射行（B-G12，P2，bench 注释 + 文档一行）
- 问题：两处 duplicate 易被当债；三码无映射。
- 根因：bench 独立二进制 + core 无线程数面 + 三码各仓单源。
- 目标形态：两 `ThreadCount` 函数头加“有意 duplicate（bench 独立二进制；core `procinfo` 无线程数面，到达刀再议）”注记 + suite 样板注记（`SetMinDuration/SetMinSamples(10)/DisableMemoryTracking` 三件套统一 мигрантов不抽）+ 过载码映射 docs-only 一行（`-32002+source=本仓 | -32016 tool_busy=grok hub-sdk | -32001 OVERLOADED=codex`，不改码）。
- 方案：2 注释行 + 1 文档行；零逻辑变；本轮不开 core worktree。
- 范围：`bench_reactor.lpr` + `bench_turn_real.lpr` + PERFORMANCE（或 reference-codebases 对照行）；`NEXTPAS_CORE.pin` 不动。
- API/架构调整：无；`check-duplication` 规则不增（bench 目录注释豁免沿用）。
- 前置依赖：core `procinfo.pas:31-82` 无面证据（D0 已齐）。
- 测试与验证：`check-duplication` 绿；`grep -n "有意 duplicate" benchmarks/reactor/bench_reactor.lpr benchmarks/turn/bench_turn_real.lpr` 两处齐；映射行 grep 可达。
- 性能要求：无。
- 兼容性/迁移影响：零。
- 完成标准 A-B6：注记两处 + 映射一行 + duplication 绿。

### T-B7 公平性冻结（B-G14，P2，docs-only + 观察）
- 问题：未绑核 + WARN 边沿易误读为回归。
- 根因：共享机抖动 + 阈值近 floor。
- 目标形态：L4 双边报告模板含公平性行（未绑核 + `BENCH_MIN_MS=300` 稀释 + `BENCH_REPEAT=3` 取优 + 持续结构回归仍每轮红）+ `multi-dirty10` WARN 边沿观察纪律（阈值零改；5 轮回写前不收紧）。
- 方案：报告模板 1 行 + 本章纪律 1 行；零阈值变。
- 范围：verify 模板 + 本章；不改 bench。
- API/架构调整：无。
- 前置依赖：T-B1 模板（同批）。
- 测试与验证：模板行 grep 可达；复验 WARN 仍 `PASS-with-WARN`（紧门内可见非红）。
- 性能要求：WARN 不抬失败；FAIL 仍 `THR×0.40`。
- 兼容性/迁移影响：零。
- 完成标准 A-B7：模板行 + 零改阈值。

## B3. 实施顺序、依赖与并发优化（按依赖×风险×收益，不简单罗列）

- 依赖图：B0(已齐)→T-B4→T-B2→T-B3；B0→T-B6（独立）；T-B4→T-B5；T-B1 规格部分与 Wave0 并行，见证跑后置（load 门控）。
- Wave0（docs-only，4 并行，读多写少）：W0a T-B4（PERFORMANCE/slow/focused-gate 指针）+ W0b T-B1 规格（双边报告模板 + §8 指针）+ W0c T-B6 草稿（注记 + 映射行）+ W0d T-B5 规格（三块附录）+ T-B7 模板行（搭 W0b 同批）。不同文件 4–5 并行。
- Wave1（bench 注释 + phase1 一处，2 并行，写窄并发）：W1a T-B2（`bench_turn.lpr` 头注 + PERFORMANCE 括号）先行；W1b T-B3（phase1 `ExecAdmit` Add + Team 注记 + ghost 删行）随后——bench 文件不同但 `bench-check.sh` 注释同文件按段错峰串行合入，docs 部分可与 W1a 并行。
- Wave2（见证跑，串行，重型槽位 1 个）：T-B1 见证（`CARGO_TARGET_DIR=/tmp` 外置构建 + 本仓 bench-check 复验 + 报告落盘）→ B4 最终验收。load>核数只做 docs-only，见证记 pending。
- 重型排队（load 高企期，现行 `load 76`）：开工前 `uptime;free -h;ps aux --sort=-%cpu | head -n 15`；`flock -n /tmp/grok-build-slot-1..3.lock` 非阻塞抢（抢不到即做只读工作，每 30s 心跳，最多等 5 分钟）；编译 `-j12 + timeout 1200`，bench 单次 `timeout 300`，`cargo bench` 加 `timeout 600`；日常只跑 `docs-check + check-modules + check-duplication + test_http` 单套件，`make test` 全量 + `make bench-check` 全量留收尾 load 回落后；`bench-repeat` 常驻不启动。
- 落盘节奏：每任务先落盘再下一任务；中断可从本章 + `progress.md` 轮次恢复；完工过程性内容合并回 `findings.md`/`CHANGELOG.md` 后归档。

## B4. 最终验收流程（严格、可执行）

1. 阈值零改：`git diff -- scripts/bench-check.sh benchmarks/tui/bench_tui.lpr benchmarks/bench-slow-thresholds.txt` 空（`ExecAdmit` 进门为例外：phase1 侧 Add + THR `30` 行零值变，`git diff -- scripts/bench-check.sh` 注释行外数值行空）。
2. 轻门：`make docs-check` 绿；`scripts/check-modules.sh` 绿（bench `uses` 无新增）；`scripts/check-duplication.sh` 绿（旧名仅 §0/§10 + bench duplicate 注记）。
3. 指针闭环：`grep -n "29 项\|最差×5\|备查不进门" docs/tui/PERFORMANCE.md benchmarks/bench-slow-thresholds.txt` 三语齐；focused-gate L4 指针 2 跳可达（指针 → CONTRACT/verify → bench 行号）；`grep -n "CAP=8\|仅记录\|均摊" benchmarks/turn/bench_turn.lpr` 三语齐；`grep -rn "dirty-sweep" docs/tui/PERFORMANCE.md` 零命中；`grep -n "有意 duplicate" benchmarks/reactor/bench_reactor.lpr benchmarks/turn/bench_turn_real.lpr` 两处齐。
4. 单套件：`make test-server`（或 `test_http` 单二进制，load 门控下优先单套件）绿；phase1 腿复验 `ExecAdmit.mult` 行 PASS + `Team.pool-stats` 仍 `no-threshold` 打印；`tui.DiffInto.multi-dirty10` 仍 `PASS-with-WARN`（紧门内）。
5. 双边见证：新报告 `docs/plans/verify/codeserver888-l4-bilateral-*.md` 六要素齐 + 双边 rev + load 行 + “全链路未比”诚实行 + 不判胜负声明；`ls /tmp/grok-bench-target` 外置产物存在；`git -C ~/projects/grok-build status --porcelain` 空（对照仓零改动）；`CARGO_TARGET_DIR` 外置证据（命令含该 env）。
6. 形状冻结：`kRelayStatsMaxKeys=64` + audit 256 环未动（本章零碰 relay，`git diff --stat -- src/` 空）；`CODE888_TURN_POOL_CAP=8` 未动（`grep -n "CODE888_TURN_POOL_CAP = 8" src/code888.version.pas`）；`TRelayLinkConfig` 字段数不变（本章零碰 link）。
7. 文档收敛：本章覆盖矩阵 B-G1..B-G14 → T-B1..T-B7 → A-B1..A-B7 无遗漏（逐项勾选）；ROADMAP M14 行双边指针存在；bridge §4/§4.2 引用未漂移。
8. 全量（load 回落后收尾）：`NEXTPAS_CORE=6deec8ca137230b4731c46e27e7c7fc019ee9481 BENCH_MIN_MS=300 BENCH_REPEAT=3 timeout 3600 make bench-check` 全量 EXIT 0（5 腿各 3 轮，`bench-check: 全部断言通过` 5 次；通过/失败/跳过数落盘）+ `make test` 聚合绿 + `version`/`--help` 双跑一致；`git status --porcelain` 可说明，一次性草稿在 /tmp 不进仓。
9. 记录：每步命令 + 通过/失败/跳过数写入当轮 `progress.md`（R 编号、起止时间、目标/改动/验证/结论/下一步），结论汇总进 `findings.md`，对外变更进 `CHANGELOG.md`。

## B5. 三轮审查记录（本版已修复，只留终版）

- 完整性审查：B-G1..B-G14 → T-B1..T-B7 → A-B1..A-B7 全覆盖；初稿缺 B-G11 全链路判据（只写双边数未写诚实行），已补 T-B1 模板诚实行；初稿缺 B-G13 镜像漂移钉子（只写 env 帽另刀未写一致性钉），已补 T-B5 由 T-B3 顺带钉住；初稿 T-B3 ghost 双向未选边，已选删 PERFORMANCE 宣称行（F-series 已覆盖）；初稿 slow 数字阈误增新门，已退为首行注记零数字阈；无遗漏依赖（T-B5 待 T-B4 谱系，T-B3 待 T-B2 行号，T-B1 见证待 load 门控均已标）。
- 一致性审查：初稿 T-B3 为 `bench_sched` 加 THR 新行（与“`bench_sched` 不重复进门”矛盾）→ 改为 phase1 侧补同函数体进门，THR 值零变；初稿 T-B6 抽 `bench.common` 公共单元（与 bench 独立二进制 + 无 core 面 + 窄依赖矛盾，过度设计）→ 改为有意 duplicate 注记零抽取；初稿 T-B5 新建 bench Add（resize/语料实现，与“先冻规格实现另刀”矛盾）→ 改为 docs-only 三块，实现另刀；初稿 T-B1 在对照仓内构建（target 进对照仓脏改动，与只读对照矛盾）→ 改为 `CARGO_TARGET_DIR=/tmp` 外置；初稿 T-B2/T-B3 并行同改 `bench-check.sh`（同文件冲突）→ 改为段错峰串行；无任务冲突、无方向错误、无顺序矛盾。
- 可执行性审查：每任务修改对象到文件/函数/行级；验证命令均为现存目标（`docs-check/check-modules/check-duplication/test-server/bench-check` + grep 断言 + 见证跑）；完成标准均为可断言谓词（门测数 + grep 行 + Skip 数 + 外置产物 + 对照仓干净 + 零改 diff）；`[未验证]` 单列：全量 `make test/bench-check`（现行 `load 76` 未跑，待收尾）、grok 对端双边数（待 Wave2 见证跑）、`912 线程`出处注记（头注“打赢 912 线程”未见 grok 侧同口径出处，T-B1 报告内补出处或改“线程有界”中性表述， `[未验证]`）、core 线程数门面名与 pin rev（到达刀以 core worktree 落定为准，本章只定模板）。
- 并发优化：Wave0（5 路 docs-only 并行：T-B4/T-B1 规格/T-B6/T-B5/T-B7）+ Wave1（2 路：T-B2 与 T-B3-docs 并行，`bench-check.sh` 同文件段错峰串行）+ Wave2（串行见证跑，重型槽位 1 个）；总并发度 4–5，读多写少，写窄并发 ≤2；core worktree 本轮不开（零 core 改动），到达刀单开 1 个（同仓只占 1 槽）。

## 附录B 不确定项（标 `[未验证]`，不得当事实）

- 全量 `make test` + `make bench-check` 全量本轮未重跑 `[未验证]`（现行 `load 76`，待收尾）。
- grok 对端双边数 `[未验证]`（待 Wave2 `CARGO_TARGET_DIR=/tmp` 见证跑）。
- `912 线程`出处 `[未验证]`（`bench_reactor.lpr:4` 头注未给 grok 侧出处，T-B1 报告内补齐或中性化）。
- core 线程数门面名与 pin rev `[未验证]`（以 core worktree 落定为准，本章只定模板；现行 `procinfo.pas:31-82` 无此面）。
- codex MASQUE metrics 全貌、opencode/grok 数值表 `[未验证]`（未通读，不引为证据；本章不依赖）。
- `tcp` 跨主机与真 hub 双端参数 `[未验证]`（沿 §13.1 另刀，本章只冻 L4 双边与全链路重入判据）。

# M14-L5-③ quic真门面整改 Plan（现行单源追加章 · 2026-10-07）

> 目标：`hub.transport=quic` 从“纯面判定 + 见证退出码 3”推进到“门面指针具名 + 调用点统一 + witness 六要素 + pin 清单 + 四场景参数冻结”，门面未到前默认路径保持 WSS/TCP，`auto→wss` 缺省与 fail-closed 启动拒（退出码 3）零行为变。
> 锚点：`docs/plans/codeServer888.md` §5/§12-L5/§13.1③/§13.1a-③；`docs/plans/ROADMAP.md` §1.3-M14/§4/§8:1196-③；`docs/server/CONTRACT.md` §9.4 出站 link 行；`docs/config/CONTRACT.md` §19；`docs/nextpas-core-bridge.md` §4/§4.1/§2.4；`docs/module-registry.md` server 行；见证 `docs/plans/verify/codeserver888-l5-quic-witness-20261003.log`（旧） + `codeserver888-l5-quic-witness-20261007.log`（本章 6 要素复验）。
> 范围冻结（主模块恒为 `server`，先读 CONTRACT 再实现再 `tests/server` 绿）：允许改 `src/code888.server.relay.link.pas`（接口段纯函数 + 头注）、`src/code888.cli.serverops.pas`（启动门 False→函数，行为零变）、`tests/server/test_http.lpr`（gate/stats 纯面增量）、指针文档（bridge/registry/codeServer888/server-CONTRACT/config-CONTRACT/focused-gate/ROADMAP 见证行）。越界禁区（另刀，只留重入判据）：core 内 QUIC-UDP 真实现（到达刀按 AGENTS.md#7 开 worktree，在 core 内完成 + 自测 → 安全合流 → 清理）、跨主机组网、真 hub 双端、真重连时序、租户桶、审计 DB（沿 §13.1①②④⑤⑥）、`runtime/session/tools/tui` 业务。
> 纪律：底层只 `nextpas.core.*` facade，禁 RTL 直用；禁 `http.impl.*`/`http.ext.*` 直链，禁 QUIC-UDP 直连（bridge §4.1 保持）；一次主攻一个模块；关键设计写借鉴/拒绝/理由，实现不 `uses` 对照仓；core 零改动不开 worktree（本轮不开，到达刀开）。
> 前任本文件 M14-L3 章（2026-10-05）与内核/TUI/L/H 章保持不动，历史以 `git log -- docs/remediation.md` 为准。本章是 ③ 现行单源，执行只认本章。

## Q0. 基线事实（2026-10-07 只读证据，不猜）

- 现状分层：纯面判定 + 见证日志，真门面未到，无 UDP/QUIC 真实链路代码。`RelayTransportEffective`（`src/code888.server.relay.link.pas:173-185`：auto/空→wss，wss/tcp/quic 透传，未知→''）+ `RelayTransportGate`（`:187-204`：未知拒 + `quic + not AQuicAvailable → 'hub.transport=quic unavailable (no QUIC facade; use wss|tcp)'`）纯函数；`HubTransportNormalize`（`src/code888.config.pas:308-316` 四值钳制）三向一致门测（`tests/server/test_http.lpr:462-482 TestRelayTransportGate` 卡门 + `:2024-2066` 三向表卡门）；重入门控 `TestReentryQuicFacade`（`:2219-2232`，`CODE888_TEST_QUIC_FACADE` 缺席 Skip，注册 `:2405`）；真机见证 2 行（verify log：`error: server daemon: hub.transport=quic unavailable (no QUIC facade; use wss|tcp)` + `WITNESS_EXIT=3`）。
- 唯一调用点 `AQuicAvailable` 恒 `False`（`src/code888.cli.serverops.pas:87-97`，拒即 `Exit(3)`）；拨号仍 `ConnectWebSocket` WSS-only（`relay.link.pas:302`）；`TRelayLinkConfig.Transport` 存原值仅统计/审计键用不改拨号（`:52-58,:240-250`）；daemon 双入口（`src/code888.server.daemon.pas:3127-3170`，`RunAgentDaemon[Uds]` 过程无返回值）随 config 重建 Transport，无 Gate（Gate 只在 serverops）；doctor 第 6 行只报不拦（`src/code888.cli.support.pas:386-454`）。
- core 侧：`~/projects/nextPas/core/src/nextpas.core.net.quic.*`（varint/header/pn/frame/params/flow/stream/conn/session/tls/protect/h3.session）为协议栈零件；H3 facade 头注冻结为实验回环（`nextpas.core.http.impl.h3.pas:1-12 Experimental loopback framing only … not QUIC-UDP`；`nextpas.core.http.impl.h3.client.pas:1-16 TCP loopback framing, QUIC-UDP dial pending`）；公共 `nextpas.core.http.pas` 仅 `ConnectWebSocket/UpgradeWebSocket`，无出站 QUIC-UDP facade。以 code888 可消费口径计门面未到达。bridge §4 全文 quic 仅 2 处禁令（`:223-224`），无门面登记，`codeServer888.md:238`“门面名与 pin 条件见 bridge §4”为空指针。pin（`NEXTPAS_CORE.pin:rev=4141c800b4dc5ca0378a57d35cc07db05e2ba3f9 date=2026-10-05`）与 QUIC 无关；本机 core HEAD `1176b3b5c9` 超前 pin（`4141c800..HEAD` 10+ 提交），`check-core-pin` 按 HEAD==rev 口径必红，本轮不动 pin。
- 三仓实证（只读对照仓源码，不抄 API）：三家无一家把 QUIC 当 app JSON-RPC 默认生产路径；唯一真 QUIC 为 codex `tcp-tunnel` MASQUE（`codex-rs/tcp-tunnel/src/lib.rs`，quinn + h3_quinn HTTP/3 CONNECT 代理，回环强制 + origin allowlist + bearer 经 stdin，流永不重放），opencode/grok 全域 grep 无真 QUIC 生产路径（opencode 仅 Transport/Framing 两段分离 + retryable 类型化可借；grok 出站常驻 + liveness RTT-only + settle 双信号 + 三级准入可借）。本仓 `auto→wss` 默认 + quic opt-in + 无门面拒不静默回落与三家保守形态一致，保持。
- 门测矩阵：`test_transport.lpr` 零 quic（13 用例全 LSP/回环，与 hub.transport 无关）；`test_http` 现行 52 注册 = 46 通过 + 6 门控跳过（本章 +2 纯面后；改前 50=44+6；`CODE888_TEST_*` 缺席，`Makefile:264-267` 透传 8 开关，③ 对应 `CODE888_TEST_QUIC_FACADE`）；`docs/server/tests/focused-gate.md` 42 规范用例零 QUIC（Phase 0 口径）；`bench_quic` 无结果落盘（core 编译期 FPC 内部错阻塞已记录，未豁免）；config 五键 + doctor 行已落地（config CONTRACT §19，cli CONTRACT 第 6 行）。
- 负载实况：本轮开工 `load 110`（5 天 uptime，62G/39G 内存），重型构建按槽位纪律延后，验证以轻量门（docs/check-modules/单套件）为主，全量收尾待 load 回落。

## Q1. 问题—根因—目标总表（全部有行级证据，每行必有任务与验收）

| ID | 问题（证据） | 根因 | 目标形态 | 任务→验收 |
|----|--------------|------|----------|------------|
| Q-G1 | bridge 空指针：§13.1③指“门面名与 pin 条件见 bridge §4”，bridge §4 无条目（bridge:223-224 仅禁令；§2.2 入口表/§4 对照表/TC-DEP 零 quic） | 出站行只冻禁令未留规格位 | bridge 补 QUIC 规格行（需求规格非单元名 + pin 模板 + 白名单条件），三表指针消空 | T-Q1→A-Q1 |
| Q-G2 | `AQuicAvailable` 恒 False 硬编码唯一调用点（serverops:92），无探测/注入点，门面到达仍需改源码 | 纯面先行时写死常量 | `QuicFacadeAvailable` 纯函数（本轮恒 False，到达刀接 core 探测），serverops/daemon 同源调用，行为零变 | T-Q2→A-Q2 |
| Q-G3 | Transport 语义分裂观感：统计键可记 quic 但拨号恒 WSS（link:52-58/240-250/302），新人易误作已支持 | 落定与拨号分工只在头注，未在三处文档冻结 | 三处冻结“Transport 仅统计/审计键，拨号恒 WSS，到达刀再分流，本轮不抽象”（YAGNI 保持） | T-Q3→A-Q3 |
| Q-G4 | daemon 双入口无 Gate（daemon:3127-3170 过程无返回值），库直调可绕 serverops 启动门 | Gate 只在 CLI 进程入口 | daemon 加 CALLER-MUST-GATE 注释 + 纯面断言，本轮不改签名/行为；到达刀再 fail-closed（skip Start + 记 audit） | T-Q2→A-Q2 |
| Q-G5 | witness 仅 2 行无六要素（时间/pin/HEAD/命令/版本/环境），不满足对标留痕 | 见证脚本缺模板 | witness 模板 + 新见证复验落盘 6 要素齐 | T-Q4→A-Q4 |
| Q-G6 | pin 跟进清单未展开：R-T1③要 pin 清单但 bridge 无 rev/date/门测名模板；本机 HEAD 超前 pin 未说明 | 重入条件缺 pin 具象 | §13.1a ③行 + ROADMAP ③行补 pin 列（全哈希 rev + date + core 门测名，缺席 Skip），本轮不动 pin | T-Q4→A-Q4 |
| Q-G7 | stats/audit quic 基线空白：64 键/256 环形状已冻但 quic 真值零断言，未知串 no-op 已冻但 quic 空桶未钉 | 纯面先行未补 quic 键断言 | quic 键零值 + audit kind 记法纯面增量，形状不变（64/256） | T-Q5→A-Q5 |
| Q-G8 | 四场景 QUIC 参数未冻结：DoD 要“四场景在 QUIC 下见证转验收”（codeServer888:239）但超时/握手/ALPN/UDP/证书参数空白 | §13 文档-only 未展开 ③ 参数 | DoD 补参数表（文档-only，零 src），转验收判据可执行 | T-Q5→A-Q5 |
| Q-G9 | focused-gate 零 QUIC：新人按 42 规范找不到 L5 验收位（focused-gate:250-260 + 262 口径注记无 quic） | L5 口径只在 CONTRACT + test_http | focused-gate 加 L5 指针节（只指用例名，不复制语义） | T-Q6→A-Q6 |
| Q-G10 | remediation 章内 R-T6 缺明细：R-T1①-⑥去向均标 R-T6 但 R2/R3 为池/连接复用内容（:1791-2024），六项 harness 实际落地在 test_http + §13.1a，章内无验收记录 | 章节串入编号 | 本章即 R-T6（③），去向闭环，①②④⑤⑥仍沿 §13.1 另刀 | T-Q6→A-Q6 |
| Q-G11 | 三处折叠重复观感：Normalize（config）vs Effective（link）vs doctor 展示折叠 | 分层有意但未冻结分工 | 文档冻结分工（schema 钳制 vs 生效落定 vs 展示），代码不合并（link:20-21 双向引用保持） | T-Q3→A-Q3 |
| Q-G12 | bench-quic 占位空白：verify 无 bench 结果，L4 三口径与 quic 无关联，性能要求空白 | QUIC 无可测对象前不造空门（core H3 回环结论） | bench 占位行（编译过不卡门，结果落盘，不设阈值），L4 阈值零改 | T-Q7→A-Q7 |

借鉴/拒绝（结合本机唯一引擎 + 薄 hub + Pascal + core 唯一底座，不照抄）：借 codex 出站 cap 分层思想（内部 128 vs WS 32K，link 有界队列后继带帽，转储备查）+ ping/pong deadline 仅 RTT 重装（本仓 `RelayLivenessExpired min(4×heartbeat,120s)` 已同形，保持）+ Retry-After 取严 + jitter 只加不减（本仓 `RelayReconnectDelayMs` 已同形，保持）+ 替换先于清理（本仓单 link 单例冻结，保持）+ 回环强制 + origin allowlist + bearer 经 stdin（本仓 serverops 非回环无 token 拒启 + bearer/tenant 头同形，保持）；借 opencode Transport/Framing 两段分离思想（本仓 provider `RoundTrip` 已有，不新建第二套 HttpClient）+ retryable 类型化（本仓 `-32002 data.source` 分流同形，保持）+ `server.connected` 首帧 + cursor 续传（本仓 cursor/isReplay 同形，保持）；借 grok liveness RTT-only（已逐字同形）+ reconnect settle 双信号（本仓 up→down→backoff→reconnect→up 补 settle 定义为 serve 重放完成，T-Q5 文档）+ 三级准入 + 过载单源（本仓 D37 + 租户桶同码不同源 + 单源构造，保持）+ 终端码 allowlist（本仓未知串拒 + quic 无门面拒，保持）。拒 codex MASQUE 直引（窄域代理非 app 传输，门面未到 Gate 拒保持）+ opencode 固定 2s 重连（无退避惊群，本仓 1s 起 60s 封顶 + jitter + 300s 钳制保持）+ opencode 无界队列（本仓有界退避 + 具名 shed 保持）+ grok leader 全套照搬（归 codehub888，本仓只借排空思想）。

超越机会（合理范围）：Pascal 单机确定性事件轨 + 纯面全量可测 + 双池分离 + 送达等式 + fail-closed opt-in 收敛为旗舰形态，三家均无 QUIC 默认路径，本轮补齐具名指针与 harness 即超越（保守即正确，不冒进）。

## Q2. 整改任务（问题→方案→验收一一对应）

### T-Q1 bridge 指针补齐（Q-G1，P0，docs-only）
- 问题：空指针导致重入无法点名 `uses`。
- 根因：§4 只冻禁令未留规格位。
- 目标形态：bridge §4 server 行 + §4.1 出站行补 QUIC 规格行：需求规格（出站 QUIC-UDP dial facade：含 TLS1.3/ALPN h3/UDP/证书校验/0-RTT 关/bearer 头同 WSS；H3/WebTransport 可选；只定规格不预设 core 单元名，以 core worktree 落定名为准）+ pin 模板（全哈希 rev 40 位小写 hex + date YYYY-MM-DD + core 门测名）+ check-modules 白名单条件（仅新 facade 到达后白名单，到达前 `ConnectWebSocket` 唯一）+ TC-DEP（server→新 facade 允许条件）。同步 `module-registry.md` server 行指针 + `codeServer888.md` §13.1③“见 bridge §4.x 行”确切行号 + `server/CONTRACT.md` §9.4 出站行指针。
- 方案：只改 4 份文档（bridge/registry/codeServer888/server-CONTRACT），零 src/零 pin 值改（pin 值仍 `4141c800…/2026-10-05`）。
- 范围：上列 4 文件；不碰 `src/`、`NEXTPAS_CORE.pin` 值、`tests/`。
- API/架构调整：无 API 变；架构登记新增 1 规格行（条件允许），`check-modules` 白名单文案同步（条件句，不放行新 uses）。
- 前置依赖：Q0 证据（已齐，本章 Q0 即输入）。
- 测试与验证：`make docs-check` 绿；`grep -rn "见 bridge §4" docs/plans/codeServer888.md` 仅剩确切行号引用（本章 Q4 第 1 步收敛为 §4.2 引用审计）；三表一致（bridge §4.2 == registry 指针 == CONTRACT §4.2 指针）。
- 性能要求：无（文档-only）。
- 兼容性/迁移影响：零行为变；旧端无感知；无迁移脚本。
- 完成标准 A-Q1：上列 3 断言绿；`check-duplication` 绿。

### T-Q2 Gate 调用点统一（Q-G2/Q-G4，P0，pure + 注释）
- 问题：恒 False 无注入点；daemon 可绕门。
- 根因：先行常量 + Gate 只在 CLI 入口。
- 目标形态：`relay.link.pas` 接口段新增 `function QuicFacadeAvailable: Boolean` 纯函数（本轮恒 `False`，注释写明到达刀接 core 探测；位置 `RelayTransportGate` 声明上）；`cli.serverops.pas:92` 切 `False→QuicFacadeAvailable`（拒文案/退出码 3 逐字节一致）；`daemon.pas:3132-3167` 双入口加 `// CALLER MUST GATE: 直调前先调 RelayTransportGate(Transport, QuicFacadeAvailable)` 注释（签名/wire/行为零变）；`test_http` +1 纯面（`QuicFacadeAvailable` 恒 False 断言 + serverops/daemon 同源引用注释）。
- 方案：改 3 源文件（link 接口 + 实现一行返回 False；serverops 一行切函数；daemon 两处注释）+ 1 门测文件。
- 范围：上列 4 文件；不改 daemon 签名/行为、不改拨号、不改 pin。
- API/架构调整：新增纯函数 1 个（无 IO 无锁）；无 wire 变；无新 `uses`（link 已有 base/text.conv，不新增 core 依赖；需新面先改 registry + bridge，本轮不触发）。
- 前置依赖：T-Q1 规格行（调用点注释引用 bridge 行号）。
- 测试与验证：`test_http` 既有 `relay transport gate` + `three-way` 仍绿 + 新用例绿；真机 `hub.transport=quic` 启动拒复验（witness 文案逐字节一致，见 T-Q4）；`check-modules` 绿（无新 uses）。
- 性能要求：纯函数 O(1)，门测 p99<1ms 量级（短临界无锁；沿既有 gate 纯面口径，不新建 bench）。
- 兼容性/迁移影响：二进制行为零变（恒 False）；旧端无感知；到达刀切 True 即放行（另刀，需 pin + worktree）。
- 完成标准 A-Q2：门测增量绿 + witness 复验 exit 3 + `check-modules` 绿。

### T-Q3 Transport 语义冻结（Q-G3/Q-G11，P0，docs-only + 头注）
- 问题：统计键与拨号分工易误读；三折叠分工未冻结。
- 根因：分工只在头注未在三处文档冻结。
- 目标形态：三处同语冻结——link 头注（`:52-58` 段补“Transport 仅统计/审计键，拨号恒 WSS，到达刀再分流，本轮不抽象”一句）+ server CONTRACT 出站行补同语括号 + codeServer888 §5 传输表 quic 行补“（Transport 仅键用）”；另冻折叠分工（config `HubTransportNormalize` = schema 钳制；link `RelayTransportEffective` = 生效落定；doctor = 展示；代码不合并）。
- 方案：2 头注行 + 3 文档行；零行为变；不建传输抽象层（YAGNI 保持，L-S5 裁决延续）。
- 范围：link 头注 + 3 文档；不改实现、不改门测逻辑（门测引用注释行号）。
- API/架构调整：无；架构明确“本轮不抽象，到达刀再抽象”。
- 前置依赖：T-Q1 行号（冻结引用）。
- 测试与验证：`docs-check` 绿；`grep -n "仅统计" src/code888.server.relay.link.pas docs/server/CONTRACT.md docs/plans/codeServer888.md` 三处同语；`check-modules` 绿。
- 性能要求：无。
- 兼容性/迁移影响：零。
- 完成标准 A-Q3：三处同语 + 双引用不漂移。

### T-Q4 witness 六要素 + pin 清单（Q-G5/Q-G6，P0）
- 问题：见证不可复现；pin 条件缺具象。
- 根因：模板缺 + 重入表缺 pin 列。
- 目标形态：witness 模板 6 要素（时间 UTC/命令/版本 `code888 version` 双跑/pin rev+date/HEAD/env `CODE888_HUB__*` 与开关/load `uptime;free -h`）+ 新见证复验落盘（`docs/plans/verify/codeserver888-l5-quic-witness-20261007.log`，2 行旧文案 + 6 要素头注，仍 exit 3）；§13.1a ③行补 pin 列（全哈希 rev + date + core 门测名，缺席 Skip 口径不变）；ROADMAP §8:1196 ③行补 bridge 行号指针；本轮不动 pin 值。
- 方案：1 新 log + 3 文档行；见证命令轻量（`hub.transport=quic` 启动拒，不建真拨，不跑 bench）。
- 范围：verify log + codeServer888 表 + ROADMAP 行；Makefile 透传不变（8 开关保持）。
- API/架构调整：无。
- 前置依赖：T-Q1 行号；load 门控（`uptime;free -h` 先行，load>核数仅做 docs-only，见证复验延后亦可记 pending）。
- 测试与验证：新 log 6 要素齐（逐项可查）；`docs-check` 绿；`CODE888_TEST_QUIC_FACADE` 缺席即 Skip 复验（`test_http` 6 跳过保持，零加时）。
- 性能要求：见证进程秒级退出；零 bench 加时。
- 兼容性/迁移影响：零；缺席 Skip 保持。
- 完成标准 A-Q4：log 落盘 + 表列齐 + Skip 保持。

### T-Q5 quic 基线 + 四场景参数冻结（Q-G7/Q-G8，P1）
- 问题：quic 键无断言；DoD 参数空白导致转验收不可执行。
- 根因：纯面先行未补键；§13 文档-only 未展开。
- 目标形态：门测 +1~2 纯面（`relay.stats` quic 键零值记数断言 + 未知串 no-op 保持 + `relay.audit` quic kind 记法；形状不变 `kRelayStatsMaxKeys=64`/audit 256 环）；codeServer888 §13.1③ DoD 补参数表（文档-only：握手超时/退避 `1s 起 60s 封顶 + jitter + 300s 钳制` 同 WSS + `liveness=min(4×heartbeat,120s) RTT-only` + settle 定义为 serve 重放完成 + ALPN h3/UDP 443/TLS1.3 必校验/0-RTT 关/bearer-tenant 头同 WSS + `isReplay` 零重放判据 `补齐=3、去重数可查`）；server CONTRACT 统计行补 quic 键注记（不改形状）。
- 方案：test_http stats 段增量 + 3 文档行；零形状变、零拨号变。
- 范围：test_http + codeServer888 DoD + server CONTRACT 统计行；不改 link 实现（键逻辑已冻）。
- API/架构调整：无形状变；无新统计键（复用 `transport=quic` 键，`local` 正交保持）。
- 前置依赖：T-Q2（Quic 函数名引用）+ T-Q1（bridge 行号）。
- 测试与验证：`test_http` 增量绿 + 形状断言（64/256 常量钉住）；`docs-check` 绿。
- 性能要求：stats 64 键线性、audit 256 环常量；门测内断言 p99<1ms 量级；不新建 bench。
- 兼容性/迁移影响：加性断言；旧桶行为不变；未知串 no-op 保持。
- 完成标准 A-Q5：增量绿 + 形状钉住 + DoD 参数表可执行。

### T-Q6 门测矩阵收敛（Q-G9/Q-G10，P1，docs-only）
- 问题：验收位分散；章内去向悬空。
- 根因：L5 口径未进 focused-gate；章节编号串入。
- 目标形态：`docs/server/tests/focused-gate.md` 加 L5 指针节（列出 `relay transport gate / transport three-way / quic facade available single-source / relay quic baseline frozen / reentry quic facade (gated 3)` 五用例名 + CONTRACT 行号，不复制语义；42 规范数不变，另起“L5 指针”段）；本章声明即 R-T6（③）闭环（R-T1③去向落本章 A-Q1..A-Q5）；ROADMAP 重入脚手架行对齐 `test_http 52=46+6` 口径。
- 方案：3 文档行；零 src/零门测逻辑变。
- 范围：focused-gate + 本章声明 + ROADMAP 口径行。
- API/架构调整：无。
- 前置依赖：T-Q1..T-Q5 用例名冻结后收尾。
- 测试与验证：`docs-check` 绿；新人按 focused-gate 指针 2 跳可达 quic 用例（指针 → CONTRACT → test_http 行号）。
- 性能要求：无。
- 兼容性/迁移影响：零。
- 完成标准 A-Q6：指针 2 跳可达 + 口径对齐。

### T-Q7 bench-quic 占位（Q-G12，P2）
- 问题：性能要求空白。
- 根因：无可测对象前不造空门正确，但缺占位行。
- 目标形态：verify 下记占位行（`bench_quic` 编译过不卡门，结果落盘，不设阈值；core 侧 FPC 内部错阻塞沿用，未豁免）；L4 三口径阈值零改动（`benchmarks/bench-slow-thresholds.txt` 不动）。
- 方案：1 文档行（ROADMAP 或 codeServer888 L4 行注记）；不新建 bench 二进制。
- 范围：文档 1 行；不碰 benchmarks/阈值。
- API/架构调整：无。
- 前置依赖：无（可与 Wave0 并行）。
- 测试与验证：阈值文件零改动（`git diff -- benchmarks/` 空）；`bench-check` 沿用 L4 基线。
- 性能要求：本轮不对 quic 设吞吐/握手数字门（无对象不断言）。
- 兼容性/迁移影响：零。
- 完成标准 A-Q7：占位行 + 阈值零改。

## Q3. 实施顺序、依赖与并发优化（按依赖×风险×收益，不简单罗列）

- 依赖图：Q0(已齐)→T-Q1→T-Q2→T-Q5；T-Q1→T-Q3/T-Q4/T-Q6；T-Q7 独立。
- Wave0（docs-only，3 并行，读多写少）：W0a T-Q1（bridge/registry/CONTRACT 指针）+ W0b T-Q4（witness + ROADMAP）+ W0c T-Q6 草稿（focused-gate 指针框架，终稿待 Wave1 用例名冻结）+ T-Q7 占位行（搭 W0b 同批）。不同文件可 3-4 并行。
- Wave1（pure + docs，2 并行，写窄并发）：W1a T-Q2（link + serverops + test_http gate 段）先行；W1b T-Q5（test_http stats 段 + DoD 参数表）随后——test_http 同文件按段错峰串行合入，docs 部分可与 W1a 并行。T-Q3 冻结复核搭 W1b 同批（头注 + 三处同语）。
- Wave2（收尾串行）：T-Q6 终稿（待 T-Q2/T-Q5 用例名冻结）→ Q4 最终验收（本章 Q4 节）。
- 重型构建排队（load 高企期）：开工前 `uptime;free -h;ps aux --sort=-%cpu | head -n 15` 确认 load < nproc 再启动；同一时刻全机重型 ≤3、同仓 ≤1（`flock -n /tmp/grok-build-slot-1..3.lock` 非阻塞抢，抢不到即做只读工作，每 30s 心跳，最多等 5 分钟）；编译默认 `-j12` + `timeout 1200`，单 bench `timeout 300`；本轮日常只跑 `docs-check` + `check-modules` + `test_http` 单套件，`make test` 全量留收尾 load 回落后；`bench-repeat` 常驻不启动（需用户明确批准）。
- 落盘节奏：每任务先落盘再下一任务；中断可从本章 + `progress.md` 轮次恢复；完工过程性内容合并回 `findings.md`/`CHANGELOG.md` 后归档。

## Q4. 最终验收流程（严格、可执行）

1. 指针闭环：`grep -rn "见 bridge §4[^.2]" docs/plans/codeServer888.md` 仅剩 L6 同列反哺行（bridge §4 整节引用，非 QUIC 空指针；QUIC 三处均为 §4.2 确切引用）；`grep -n "§4.2" docs/plans/codeServer888.md docs/server/CONTRACT.md docs/module-registry.md` 三表 §4.2 引用存在；`grep -n "quic\|QUIC" docs/nextpas-core-bridge.md` 规格行存在（禁令 + §4.2 规格 + pin 模板 + 白名单条件）。
2. 轻门：`make docs-check` 绿；`scripts/check-modules.sh` 绿（exit 0，无新 uses）；`scripts/check-duplication.sh` 绿（旧名仅 §0/§10）。
3. 单套件：`make test-server`（或 `test_http` 单二进制，load 门控下优先单套件）——`test_http` 52 注册 = 46 通过 + 6 门控跳过（本章 +2 纯面：`quic facade available single-source` + `relay quic baseline frozen`；失败 0，跳过 6 仍全系 `CODE888_TEST_*` 缺席）；`relay transport gate` + `three-way` + `quic facade available single-source` + `relay quic baseline frozen` + `reentry quic facade (gated 3, Skip)` 五用例名存在；`CODE888_TEST_QUIC_FACADE` 缺席即 Skip、零加时。
4. 见证复验：`hub.transport=quic` 真 daemon 启动拒文案逐字节一致（`error: server daemon: hub.transport=quic unavailable (no QUIC facade; use wss|tcp)`）+ `WITNESS_EXIT=3` + 新 log 6 要素齐（时间/pin rev+date/HEAD/命令/版本/load）。
5. 形状冻结：`kRelayStatsMaxKeys=64` + audit 256 环常量钉住（`grep -n "64\|256" src/code888.server.relay.stats.pas src/code888.server.relay.audit.pas`）；`benchmarks/bench-slow-thresholds.txt` 零改动（`git diff -- benchmarks/` 空）；`TRelayLinkConfig` 字段数不变（4 字段，`grep -n "TRelayLinkConfig = record" -A 8 src/code888.server.relay.link.pas`）。
6. 行为零变：`git diff --stat -- src/` 仅 3 文件（link 接口 + serverops 一行 + daemon 注释），`RelayLinkDialOnce` 拨号行仍 `ConnectWebSocket`（`grep -n "ConnectWebSocket" src/code888.server.relay.link.pas` 命中，QUIC dial 0 命中）；`QuicFacadeAvailable` 恒 False（门测断言绿）。
7. 文档收敛：focused-gate L5 指针 2 跳可达（指针 → CONTRACT §9.4 → test_http 行号）；ROADMAP ③行 bridge 指针存在；本章覆盖矩阵 Q-G1..Q-G12 → T-Q1..T-Q7 → A-Q1..A-Q7 无遗漏（逐项勾选）。
8. 全量（load 回落后收尾）：`make test` 聚合绿（通过/失败/跳过数落盘），`version`/`--help` 双跑一致；`git status --porcelain` 可说明（已提交或改动清单明确），一次性草稿在 /tmp 不进仓。
9. 记录：每步命令 + 通过/失败/跳过数写入当轮 `progress.md`（R 编号、起止时间、目标/改动/验证/结论/下一步），结论汇总进 `findings.md`，对外变更进 `CHANGELOG.md`。

## Q5. 三轮审查记录（本版已修复，只留终版）

- 完整性审查：Q-G1..Q-G12 → T-Q1..T-Q7 → A-Q1..A-Q7 全覆盖；初稿缺 T-Q7 占位与 Q-G11 折叠分工，已补；初稿 §13.1①②④⑤⑥误纳入实现，已退为“另刀重入判据”；R-T6 悬空已由本章声明闭环。
- 一致性审查：初稿 T-Q3 建 `RelayDialKind` 抽象（过度设计，与 L-S5 YAGNI 矛盾）→ 改为文档冻结零抽象；初稿 T-Q2 改 daemon 签名加 Gate 返回值（API 破坏，过程无返回值）→ 改为注释 + 纯面，到达刀再 fail-closed；初稿 core 新单元名预设（与“只定规格不预设名”矛盾）→ 改为规格 + 落定名以 core worktree 为准；初稿 T-Q2/T-Q5 并行同改 test_http（同文件冲突）→ 改为段错峰串行 + docs 并行；无任务冲突、无方向错误、无顺序矛盾。
- 可执行性审查：每任务修改对象到文件/函数/行级；验证命令均为现存目标（`docs-check/check-modules/check-duplication/test-server` + grep 断言 + witness 复验）；完成标准均为可断言谓词（门测数 + 逐字节文案 + 常量钉住 + Skip 数 + 零加时）；`[未验证]` 单列：全量 `make test`（load 110 未跑，待收尾）、daemon 到达刀 fail-closed 形状（本轮不实现，只留注释）、core 新门面名与 pin rev（以 core worktree 落定为准，本章只定模板）。
- 并发优化：Wave0（4 路 docs-only 并行：T-Q1/T-Q4/T-Q6 草稿/T-Q7）+ Wave1（2 路：T-Q2 与 T-Q5-docs 并行，test_http 同文件段错峰串行）+ Wave2（串行收尾）；总并发度 3-4，读多写少，写窄并发 ≤2；core worktree 本轮不开（零 core 改动），到达刀单开 1 个（同仓只占 1 槽）。

## 附录Q 不确定项（标 `[未验证]`，不得当事实）

- 全量 `make test` 本轮未重跑 `[未验证]`（load 110，待收尾）。
- core 新 QUIC 出站门面名与 pin rev `[未验证]`（以 core worktree 内 `core/AGENTS.md` + 落定名为准，本章只定规格模板）。
- codex MASQUE metrics 全貌、opencode/grok QUIC 数值表 `[未验证]`（未通读，不引为证据；本章不依赖）。
- `tcp` 跨主机与真 hub 双端参数 `[未验证]`（沿 §13.1 另刀，本章只冻 ③ 参数）。




> 目标：同会话单 TRuntime 串行 + 排队三信号与主动取消 + 审批先到为准 + cancel 跨端打断 + isReplay 去重 + presence/superset 一致；kill-9 重启只恢复 `events.jsonl` 真相。
> 锚点：`docs/plans/codeServer888.md` §6 / §6a本地项 / §9b-S1~S4本地项 / §12-L3；`docs/server/CONTRACT.md` §9.4 跟随/审批/shed/排队三信号行 + §11 L1 TODO(L1-next)三生产者。
> 范围冻结（只碰仲裁面）：允许改 `src/code888.server.agent.pas`（turn/cancel/approval/replay/state列表分支段）、`src/code888.server.daemon.pas`（队列/取消/透传段）、`src/code888.server.gate.pas`、`src/code888.server.signals.pas`、`src/code888.server.approval.pas`、`src/code888.server.diag.pas`（KillRecovery谓词+送达行纯面）、`tests/server/test_agent.lpr`、`tests/server/test_daemon.lpr`、`tests/server/test_daemon_fixture.pas`、`docs/server/CONTRACT.md`（§9.4/§11 L3行）、`docs/server/tests/focused-gate.md`、`docs/server/diag-coverage.md`（queue/relay可审行）。
> 越界禁区（另刀，不在本 Plan）：`runtime/sched/pool/queue` 三层门与准入、`session.core/cursor/index` 行位与落轨口径、`superset/presence` 纯函数投影下沉、`server.http/relay.link/relay.stats` 出站与 SSE cursor、`config/tools` 帽与配额、`tui/cli` 呈现。越界项只记录重入判据，不实现。
> 前任 `docs/remediation.md`（内核 N-series + TUI T-series，2026-09-30）已落地归档，历史以 `git log -- docs/remediation.md` 为准。本文件是 M14-L3 现行单源，执行只认本文件，进度只认 `docs/plans/ROADMAP.md`。
> 纪律：一次主攻一个 registry 模块（本 Plan 主模块恒为 `server`，先读 CONTRACT 再实现再 `tests/server` 绿）；core 缺能力走 git worktree 反哺，不回退 RTL，不手写第二套 test/bench；关键设计写借鉴/拒绝/理由，实现不 `uses` 对照仓；重型构建全机互斥（`make -j8`，`timeout 1200`，一次一个）。

## 0. 基线事实（2026-10-05 实测，只读证据）

- 工作区：`/home/dtamade/.grok/worktrees/projects-code888/2026-10-05-cabfbeb6`，HEAD `22eda96` detached，`git status` 本轮开工干净（除本文件待写）。
- 仲裁面现状：`server.gate.pas 472行` per-session ticket FIFO（`Acquire{My:=Next++;等Grant>=My}/Release{Grant++;Broadcast}`，无竞争快路径~100ns，有序数组二分+仅删空闲，`QueueDepth=Next-Grant钳零`只读不阻塞）；`server.signals.pas 58行`三信号纯面（`QueuePosition/QueueWaitEstimateMs/SteerEffectiveOrder/QueueSignalsReady`零IO零锁）；`server.approval.pas 160行`先到为准（`ApprovalClaimPure/WinnerPure+TApprovalRegistry` 4096有界，首决`{ok,first}`、后到`-32602 approval-superseded retryable:false附首决`、表满`-32002`）；`agent.pas:2643-2674` replay去重先于gate（`isReplay&&cursor>0`经`SessionEventCursorFind('rm'+cursor)`命中即`{"deduped":true}`短路+`transport=local`计数）；`agent.pas:2095-2115` cancel不过gate（`FSink<>nil`走`RequestCancel`只打token+原子态不写盘，否则`Cancel`，恒`null`幂等）；`agent.pas:2675-2730` turn过gate（`Acquire`→磁盘`ReloadEntry`→`StartTurnMachine`异步交出后gate由终态回调归还，否则finally归还）；`diag.pas:60-72` kill谓词（`kraReplay/kraCancelMark/kraDrop`，`kKillRecoveryRestoresQueue=False`）。
- 门测现状：`test_agent` S1纯面（`QueueSignalsPure/GateQueueDepthVisible`）、S2三层（pure/RPC/daemon，`approval-superseded`三件齐）、`D3 dual-end local deepen`（两位排队位锁步+小帽shed+等式配对）；`test_daemon` S1（`L3 dual-end same-session queue: messages=8`，注释明示不定时序三信号）、S2（`L3 dual-end approval race`真连接）、cancel跨端（`L3DualEndCancelAcrossConns`：B cancel null立即+A慢turn收敛非-32603+B快照可读+A再cancel幂等，只钉存在不钉态）、S3本地（`reconnect cursor resume zero-replay`在`test_http`，daemon仅`create`幂等弱项）、S4（C10 `160=136run+24shed, -32002 source=local-d37`）；`test_http:240-348` cursor/isReplay正反+租户计数唯一源；`TestKillRecoveryPredicate`纯谓词无E2E；`TestL2DaemonListMergesDiskAndMemory`半成品（仅`mem create ok`无合并断言）；presence零`TestPresence*`，superset仅`display_title`。
- 文档漂移：`focused-gate.md:259`仍写5二进制（13/8/78/30/4，无test_http），实际`Makefile test-server`为6二进制；CONTRACT §9.4门测数`17→32`与R-series `32→39`两处并存；§11 `TODO(L1-next)`三生产者（对端取消归因/排队先决码呈现/shed来源注记）未闭环其中之二属本面。
- 三仓锚（本轮实测，不抄API）：codex `session/input_queue.rs`排队取用分离+合流收敛、`turn_suspension.rs`先落盘再取消+超时abort、chunk级重放状态机、request/response差别化反压；opencode `instruction.ts:162`调用点配额、`server.ts`优雅/强制双模、`tui-control.ts`控制/数据双队列、`pty.ts`单写者保序+eager订阅；grok `admission.rs`三级单deadline单源`-32016`、`coordinator`关准入排空+backstop、`server.rs`宽限排空加强制关、`daemonize.rs` pidfile+2s接管+SIGTERM→SIGKILL链、`xai-prompt-queue`可见队列线型（含position/draining）、分区限流。缺席如实记：opencode无具名shed、无设备presence；codex无用户presence名单。
- 不确定项（不得当事实）：全量`make test`本轮未重跑 `[未验证]`；gate 1000条目Find p99<1ms未实测 `[未验证]`；三仓远端CI全貌 `[未验证]`。

## 1. 问题—根因—目标总表（全部有行级证据，每行必有任务与验收）

| ID | 问题（证据） | 根因 | 目标形态 | 任务→验收 |
|----|--------------|------|----------|------------|
| G1 | 排队三信号无wire：signals纯面+QueueDepth读面存在，但turn/state无回显；`TODO(L1-next)`排队呈现生产者缺失（CONTRACT §11；`agent.pas` turn路无position/wait/order回显） | Acquire是condvar阻塞，等待端拿不到位/等待/取消入口；TurnStats峰值未接入wait公式 | `state/get`可查+排队推进事件可订，加性字段，旧端忽略 | T1→A1 |
| G2 | 排队主动取消缺失：cancel只打断在飞（`agent.pas:2107 RequestCancel`），排队中（Acquire阻塞）无取消入口；三信号`canCancel`恒真无执行点 | 无queued注册表，Acquire不可打断 | 排队位可取消：cancel命中排队即摘除回明确码，不误跑 | T2→A2 |
| G3 | cancel跨端弱：只钉快照存在不钉cancelled态（`TestL3DualEndCancelAcrossConns`时序豁免）；无对端归因事件（TODO(L1-next)第一项） | `CancelPending`落盘一次存在但双端收敛只靠轮询state，无归因呈现 | 两端同见cancelled态+归因事件（仍只回本连接，S12不变） | T3→A3 |
| G4 | 审批表无清理+shed形不一致：已决不淘汰4096满则新key shed；`approval-shed`码值形无`source`键 vs turn shed有`local-d37`（CONTRACT §9.4精度注） | 长服daemon表只增不减；两shed不同源但文档易误读 | 会话删随表清+满表行为冻结文档化，wire不变 | T4→A4 |
| G5 | isReplay id硬编码脆弱：`'rm'+cursor`（`agent.pas:2657`），非rm自定义id永不命中静默重跑；`cursor=0/isReplay=false` fail-open正确但调用方无法区分未知与坏档 | cursor行位被当id后缀用，换id生成器即失效；门测只用rm1/rm2 | `ReplayIdForCursor`单源+非rm回退判定（仍fail-open不吞请求） | T5→A5 |
| G6 | cursor口径分叉（仲裁面可碰部分）：`Keep=I+1`含空白 vs Total只数非空，坏参坏行一律0（`session/cursor.pas:37-63`，`core:2407-2422`）；session面根治越界 | 行位/总数双口径+失败码坍缩 | 仲裁面加失败区分容错（未知重跑/坏档具名错），根治另刀 | T5→A5 |
| G7 | kill-9 E2E缺失+meta先信矛盾：仅纯谓词无杀进程reload去重端到端；`DiskHasMoreEvents`先信meta.json与S13“meta不可用”矛盾（`session.core:2824-2838`，session面越界） | 无daemon杀重建门测；真相判定在session面 | 本面做到：门表重建+WAL全量回放+排队丢弃+isReplay E2E绿；session fix另刀 | T6→A6 |
| G8 | presence/superset三叉：Title-72B字节Copy（非UTF8安全，`presence.pas:91`） vs 内存首条 vs 磁盘末条80ch `Utf8Truncate`（`agent:1536/1647/superset:114`）；daemon零逻辑透传；列表合并半成品零交叉断言 | 三源+双截断+index缓存vs内存磁盘合并各说各话 | 列表分支单源收敛（agent侧统一首条+截断），纯函数不动，交叉断言绿 | T7→A7 |
| G9 | gate终态泄漏风险：异步交出后gate由收尾钩子归还（`agent.pas:2690-2729`），机器永不终态则门泄漏，同session后到全堵 | 无终态超时审计+无门持有可观测 | 持有超时记数+关停排空可查，不改FIFO语义 | T1/T6→A1/A6 |
| G10 | 文档漂移：focused-gate 5→6二进制未同步；门测数双口径；L1 TODO未闭环 | 实现先行文档滞后 | 本面文档同批绿（CONTRACT+gate+diag-coverage） | T8→A8 |
| G11 | 可观测缺口：TurnStats峰值未入wait公式；排队推进无事件节流；isReplay计数仅http面，agent/daemon面无 | 纯面与接线分离，计数键只在http断言 | queue字段+推进事件节流+dedup计数agent面可查 | T1/T5→A1/A5 |
| G12 | 三仓落后（本面可取）：可见队列线型（grok position/draining，按会话扇出）、请求/响应差别化反压（codex）、调用点配额/三级deadline（opencode/grok，后两者另刀） | 本面只有depth+纯位，无线型广播 | 取可见线型思想落queue字段+事件，不引三级准入与合并语义 | T1→A1 |

借鉴/拒绝（结合单机Pascal常驻定位，不照抄）：借codex排队取用分离显式化+先落盘再取消+响应差别化反压思想；借opencode控制/数据分离（已部分有dispatch/turn双池）+单写者保序+eager订阅；借grok可见队列线型+宽限排空加强制关（ARCH B11已有）+分区限流思想。拒opencode `Queue.unbounded+offerUnsafe+LIFO`（本面必须有界FIFO，否则洪泛无界+LIFO生效序惊喜）；拒grok leader接管全套+外部hub状态复制（归codehub888，引擎只借排空思想）；拒单一全局FIFO统一队列（保持全局+通道+会话三层）；拒codex挂起丢pending（保持admit→promote+事件轨重建）；拒turn合并门（本面语义为逐条FIFO排空自动跑，合并不做）。

超越机会（合理范围）：单机确定性事件轨零外部存储重建做成L3默认心智；Pascal纯面（signals/approval/gate读面/diag行）零IO全量可测；双池分离+租户送达等式一体钉死本地bench口径；UDS本地优先+fail-closed做默认关hub全绿差异化。

## 2. 整改任务（问题→方案→验收一一对应）

### T1 排队三信号wire（G1+G9+G11+G12，P0）
- 问题：等待端看不到位/等待/取消入口与生效序。
- 根因：Acquire阻塞零反馈；TurnStats峰值未接入；无推进事件。
- 目标形态：`state/get`单快照形加性增补`queue:{position,waitMs,canCancel,order}`（无id列表形每行同字段；缺席/空闲即`position:-1,waitMs:0,canCancel:true`）；排队推进经既有`event/subscribe`白名单按连接推送`queue-changed`（节流：位变化才推，仍只回本连接，S12不变）；`QueueSignalsReady`三元齐备才回显否则缺省。
- 方案：agent `HandleStateGet`只读不阻塞（`QueueDepth+TurnStats峰值+signals纯算`，不Acquire gate）；turn排队入口读一次初始位（只读快照，不占位）；推进事件复用`EmitEvent`过滤表；`SteerEffectiveOrder`回显`order`；持有超时记数进diag（T6共用）。
- 范围：`agent.pas` state分支+turn入口快照段、`signals.pas`零改（纯面已冻）、`daemon.pas`透传零改、`diag.pas`持有超时纯算新增、`CONTRACT §9.4`排队行+`§11`第二生产者闭环行。
- API/架构：加性字段，旧客户端忽略；不新增RPC方法，schema方法集不变；S12/S13/S14语义不变（turn仍过gate、cancel仍不过gate、state读不阻塞是S14允许的稳定读细化，CONTRACT行内注明）。
- 前置：无（首波）。
- 测试验证：`test_agent +2`（queue字段快照：空闲-1/排队0/1锁步+wait=位×峰值+order=消费+在队；`QueueSignalsReady`缺项不半报）；`test_daemon +1`（双连接排队推进事件位单调+只回本连接）。
- 性能：state读`O(log n)`二分+短临界，p99<1ms（1000条目目标沿用）；推进事件位变才推， prohibition广播风暴。
- 兼容迁移：加性可忽略； bathing旧端无感知；无迁移脚本。
- 完成标准A1：上述3用例绿；旧S1 `messages=8`仍绿；`check-modules/docs-check`绿。

### T2 排队主动取消（G2，P0）
- 问题：排队中turn无法取消。
- 根因：无queued注册表。
- 目标形态：`code888/turn/cancel`命中排队即摘除回`null`（与在飞同码，幂等不变），摘除后gate序号不空耗（排号制下摘除=Grant推进或标记跳过，FIFO不重排）。
- 方案：agent侧薄`QueuedCancel`表（session域，`(session,turnKey)`，只存排队中token；准入即删，在飞走既有`RequestCancel`；cancel先查表命中即摘除+记diag，未命中走既有在飞路径）。
- 范围：`agent.pas` turn/cancel段+`daemon.pas`共享表接线（daemon段共享一例跨连接生效，收尾与门表同释，仿approval注册表）。
- API/架构：wire不变（恒null幂等）；内部表有界（沿approval 4096同哲学，满则新排队shed `-32002`，与既有满语义一致）。
- 前置：T1接口冻（queue字段定义）后并行可做（表结构独立）。
- 测试验证：`test_agent +1`（排队取消：占门长turn+排队turn→cancel排队→null→释放后只跑首turn，排队turn永不跑）；`test_daemon +1`（跨连接排队取消同语义）。
- 性能：表操作短临界O(n)小表（排队深度编辑器量级），无Acquire阻塞。
- 兼容：取消码不变；在飞行为不变。
- 完成标准A2：2用例绿；无门泄漏（门表QueueDepth归零）。

### T3 cancel跨端打断硬化（G3，P0）
- 问题：双端同见中止标记弱，无归因。
- 根因：只靠轮询state，无归因呈现。
- 目标形态：cancel后两端`state/get`同见`cancelled`态；本连接收归因事件`turn-cancelled{by:connection}`（仍只回本连接；对端经state轮询见态，`TODO(L1-next)`第一项闭环为“本端事件+对端可查态”，不引入广播）。
- 方案：复用`CancelPending`落盘一次语义；agent cancel路径记`CancelOrigin{session,conn}`薄表（内存，连接关随清）；state快照增补`cancel{cancelled:bool,by:opaque}`加性字段；事件经`EmitEvent`白名单。
- 范围：`agent.pas` cancel/state段+`diag.pas`取消记数纯面；`daemon.pas`跨连接表共享。
- API/架构：cancel响应仍null；state加性字段；S14 cancel不过gate不变。
- 前置：T2表结构复用（同连接标识源）。
- 测试验证：`test_daemon`既有用例收紧+1（双端cancelled态断言：B cancel后A/B state同见cancelled=true，且A慢turn终态非-32603；对端再cancel仍null）。
- 性能：state读仍不阻塞；事件单帧。
- 兼容：加性字段；旧端只看null不受影响。
- 完成标准A3：收紧用例绿；既有cancel幂等仍绿。

### T4 审批收尾（G4，P1）
- 问题：表无清理+文档易误读。
- 根因：已决永存+双shed不同键。
- 目标形态：wire不变；会话删随表清（`bind/unbind`删除会话时清对应session域条目）；`approval-shed`与`turn-shed`区别在CONTRACT冻结（一句精度注，不改码）。
- 方案：agent会话删除路径调`TApprovalRegistry`按session前缀清理（加`ClearSession`小方法，`approval.pas`唯一改动）；CONTRACT §9.4加精度行。
- 范围：`approval.pas`（+1方法）+`agent.pas`删除调用点+CONTRACT行。
- 前置：无，可首波并行。
- 测试验证：`test_agent +1`（会话清表：同session决后删会话重建→同key可再决first；他session不受影响；表满shed仍fail-closed）。
- 性能：清理O(n)小表，会话删低频。
- 兼容：wire零变；旧决语义不变。
- 完成标准A4：用例绿；S2四命名仍绿。

### T5 isReplay/cursor仲裁面硬化（G5+G6仲裁面+G11计数，P0）
- 问题：id硬编码+失败坍缩+计数缺agent面。
- 根因：见G5/G6。
- 目标形态：`ReplayIdForCursor`单源（`'rm'+cursor`默认+非rm回退：先精确id命中，未命中则按cursor行位存在性fail-open重跑并记`replay-fallback`计数，不吞请求）；坏参/坏行区分（未知cursor→重跑，坏档读错→具名`-32602 replay-unavailable retryable:false`？默认仍重跑？选fail-open重跑+记数，不新增拒绝码以保兼容，CONTRACT行注明）；agent面dedup计数可查（复用`relay.stats local`键，diag行可审）。
- 方案：agent `HandleTurnRun` replay段改调单源+回退分支+计数；`ResumeReplayShouldDedup`纯面不动。
- 范围：`agent.pas` replay段+`diag.pas`回退计数纯面+CONTRACT去重行；`session/cursor`根治另刀（本Plan只容错）。
- 前置：无，可首波并行。
- 测试验证：`test_agent +2`（非rm id回退重跑不 deduped+计数；坏cursor重跑+计数区分）；`test_http`既有S3仍绿。
- 性能：多一次只读`SessionEventCursorFind`，排队前短路，零gate阻塞。
- 兼容：fail-open保持；未知一律跑，不吞turn。
- 完成标准A5：2用例绿；`isReplay`本地计数在agent面可查。

### T6 kill-9本地E2E+门席位重建（G7仲裁面+G9，P1）
- 问题：无杀重建端到端；gate持有无超时。
- 根因：见G7/G9。
- 目标形态：`RunAgentDaemon`每次新建门表（已是）+ fixture模拟kill（释门表+丢内存条目+WAL reload）后在飞按取消/重放、排队丢弃、isReplay去重绿；gate持有超时（`kGateHoldTimeoutMs`具名，超时记diag FATAL+强制Release，不改FIFO）。
- 方案：`test_daemon_fixture`加`SimulateKillReload`（释`FGates+FEntries`内存→`CreateOrGet` WAL全量回放→`ReloadEntry`）；agent终态回调加持有时长记数，超时强制放行（只记数不改排号语义，排号制下强制Release=Grant++，后到仍FIFO）。
- 范围：`agent.pas`终态段+`daemon.pas`建表段注释+`diag.pas`谓词零改（已冻）+fixture+CONTRACT kill行重入判据；`session.core DiskHasMoreEvents` fix另刀（本Plan门测用良构档，不掩盖坏档，坏档行为CONTRACT注明未覆盖）。
- 前置：T2（排队丢弃语义）+T5（去重）后做（依赖其断言）。
- 测试验证：`test_daemon +1`（kill模拟：2已落盘+1在飞未落盘+1排队→重建后已落盘重放零重跑isReplay deduped、在飞cancelled mark、排队丢弃QueueDepth=0）。
- 性能：kill路径只走测试fixture与重建慢路径，热路径零加锁。
- 兼容：`kKillRecoveryRestoresQueue=False`冻结不变。
- 完成标准A6：用例绿；门表零残留。

### T7 presence/superset列表一致（G8仲裁面，P1）
- 问题：三叉首条+双截断+合并半成品。
- 根因：见G8。
- 目标形态：agent列表分支（`HandleControlStatus/HandleStateGet`列表形）统一：首条来源单序（内存首user→磁盘末user→Title→id，与superset `BuildSupersetRow`输入对齐，纯函数不动）+截断统一`Utf8Truncate80`（presence 72B字节Copy不动，agent侧不再用其值做标题，只用其id集合做在线交集；presence在线态 vs superset行一致指“同id同标题同updated”，标题以superset行为准，presence只供在线交集）。
- 方案：agent `SnapshotSessions/MergeDiskSessions/AppendSupersetRows`三处首条取值收敛一函数`ListFirstText`（agent内小函数，不碰superset/presence纯面）；`TestL2DaemonListMergesDiskAndMemory`补合并断言（内存+磁盘同现+标题一致）。
- 范围：`agent.pas`列表分支+`test_daemon`断言+CONTRACT列表行；`presence.pas/superset.pas`零改（另刀：72B UTF8安全+投影下沉`BriefFromMeta`）。
- 前置：无，可首波并行（只读列表分支）。
- 测试验证：`test_daemon +1`（列表合并：磁盘+内存各1→列表2行+标题=80ch截断+缺失回退id；presence交集同id）。
- 性能：列表64帽内纯算，无索引重建。
- 兼容：标题可能变化（磁盘末条→统一口径），CONTRACT注明一次性对齐；分页cursor命名冲突加注（列表cursor vs replay.cursor双命名空间）。
- 完成标准A7：用例绿；零`TestPresence*`缺口收窄为“纯面另刀”，本面一致绿。

### T8 门测补齐+文档同步（G10，P1，收尾）
- 问题：文档漂移+门测分散。
- 方案：`focused-gate.md`口径同步（6二进制+现行数+R-series 39注记）；`CONTRACT §9.4/§11` L3三行闭环（排队呈现/取消归因/shed精度/kill重入判据）；`diag-coverage.md` queue/relay可审行补指针；`TestTmpRoot/ClientOpen`双路径收敛一处（测试only，不碰src）；`check-modules/docs-check`绿。
- 范围：上述3文档+2测试夹具；src零改。
- 前置：T1~T7全绿后做。
- 测试验证：`make test-server` 6二进制绿；`check-modules+check-duplication+docs-check`绿。
- 完成标准A8：文档与实现同批绿；新人按§4可复跑。

## 3. 实施顺序、依赖与并发优化

- 依赖图：T1→T2→T6；T1→T3（表标识复用）；T5→T6（去重断言）；T4/T7独立；T8收尾依赖全部。
- Wave A（接口冻结+独立并行，2-3并发，读多写少）：A1冻`queue/cancel/replay`字段与表结构（T1/T2/T3/T5接口行先落CONTRACT草稿，不写实现）→ A2并行实现T1+T4+T7（不同文件：agent-state分支 vs approval vs agent-列表分支，可3并行）。
- Wave B（仲裁深化，2并发）：B1并行T2+T5（agent不同段：cancel表 vs replay段，需先合A1接口，串行合入同一文件时按段落错峰）；B2做T3（依赖T2表标识）。
- Wave C（恢复与收尾，串行）：C1做T6（依赖T2+T5）；C2做T8全量门测+doc同步。
- 重型构建排队：`make test-server`同一时刻只跑1个（`make -j8 timeout 1200`，`flock -n /tmp/grok-build-slot.lock`抢不到即做只读工作）；`uptime;free -h;ps aux --sort=-%cpu|head`开工前检查load<nproc；bench与编译互斥，本Plan不跑bench（沿用L4基线，阈值零改）。
- 落盘节奏：每任务先落盘再下一任务；中断可从本文件+`progress.md`轮次恢复。

## 4. 最终验收流程（严格、可执行）

1. 静态门：`sh scripts/check-modules.sh && sh scripts/check-duplication.sh` exit 0；`grep -rn "uses Classes\|uses SysUtils" src/code888.server.*`零真实命中（注释字符串除外）；旧引擎名仅允 `docs/plans/codeServer888.md` §0/§10（本文件不复述旧名）。
2. 模块门：`make test-server` 6二进制全绿，记录通过/失败/跳过数；新增命名（T1×3+T2×2+T3收紧×1+T4×1+T5×2+T6×1+T7×1）逐项绿；旧S1 `messages=8`、S2 `approval-superseded`三件、C10 `source=local-d37`、S3 `deduped`正反仍绿。
3. 回归：`make test`聚合绿（收尾一次）；日常增量只跑`test-server`。
4. 文档：CONTRACT §9.4/§11、focused-gate、diag-coverage与实现同批，`docs-check`绿。
5. 证据落盘：每轮`progress.md`记命令+通过/失败/跳过+失败记录；本文件§5记审查修复。
6. 放行条件：A1~A8全绿+静态门绿+无越界文件改动（`git status --porcelain`只含§0范围文件）。

## 5. 三轮审查记录（本版已修复，只留终版）

- R1完整性：初稿漏G9持有超时可观测与G11峰值接入→补T1持有超时记数+T6超时释放；漏`TODO(L1-next)`第三项shed注记归属→T8明确本面只闭环其二、第三项归relay另刀并在§0越界注明；漏T7与presence纯面边界→补“纯函数零改”冻结句。复查：G1~G12均有任务与验收，无遗漏。
- R2一致性：初稿T2摘除语与ticket排号制“Grant++即跳号”冲突→改为“摘除=标记跳过/FIFO不重排”；初稿T3拟广播归因事件与S12“只回本连接”冲突→改为本端事件+对端可查态；初稿T6拟改`DiskHasMoreEvents`→越界→改为agent容错+另刀注明；初稿T7拟改72B截断→越界→改为agent侧统一80ch、presence只做交集。复查：无架构/API/顺序矛盾，无过度设计（合并/三级准入/接管链均拒）。
- R3可执行性：初稿T1“排队首包回显”在Acquire阻塞下不可实现→改为state可查+推进事件；初稿T6“真kill -9”在CI不可靠→改为fixture模拟kill+WAL reload（真kill留手动见证，不卡门）；初稿性能“p99<1ms”无测量点→改为沿用GATE_PERF目标+state读O(log n)断言+事件节流。复查：每任务有明确文件段、命令、标准，可直接执行可验证可验收。
- 并发优化：初稿串行8任务→按依赖分Wave A(3并行)/B(2并行)/C(串行)，同文件任务按段错峰合入，重型门测排队互斥，等待期做只读doc工作。

## 附录A 越界另刀清单（重入判据，不在本Plan实现）

- `session.core DiskHasMoreEvents` meta先信 fix：重入条件为坏档复现桩就位；DoD为torn meta下仍Reload+坏档具名错；门测归session面。
- `session/cursor`行位总数口径统一+失败码区分根治：归session面。
- `superset/presence`纯面收敛（72B UTF8安全+`BriefFromMeta`单源投影）：归server纯面另刀。
- SSE `/event` cursor续传+link重连时序+租户桶计数+hub DB：归M14-L5（`CODE888_TEST_*`门控重入，见codeServer888 §13.1a）。
- 三级准入单deadline/调用点配额/turn合并：不做（见§1拒绝理由）。
- L4 bench三口径回归与阈值：沿用基线零改，本Plan不跑bench。

## 附录B 不确定项

- 全量`make test`通过数 `[未验证]`，待§4收尾实测补数。
- GATE 1000条目Find p99 `[未验证]`，待门测环境补时。
- 三仓远端CI `[未验证]`，对照以本机检出为准。

# code888 内核卓越整改 Plan（现行单源 · 2026-09-30 worktree 实况修订版）

> 目标：搭建完善卓越的内核。内核范围：`protocol` + `runtime`（含 `workflow`）+ `session` + `workspace`（含 `git`/`worktree`/`permission`/`restore`/`store`/`util`）+ `provider` + `tools` + `hooks` + `config` + `version` + `shared`。表面（`tui`/`cli`/`server`）只允许薄装配接线，禁止在本 Plan 内改表面业务逻辑。
> 前任 `docs/remediation.md`（K0–K19 grok-build 对标轮，落定 commit `2e81cba`）已经全部落地，历史以 `git log -- docs/remediation.md` 为准。本文件是内核迭代的新单源，执行只认本文件，进度只认 `docs/plans/ROADMAP.md`。
> 纪律：一次主攻一个 registry 模块（先 CONTRACT 再实现再 `tests/<module>` 绿）；core 反哺先 `git worktree add` 新 worktree，core main 干净才合，最后清理 worktree；测试只认 `nextpas.core.test`，基准只认 `nextpas.core.bench`；关键设计沿 `docs/reference-codebases.md` 写借鉴/拒绝/理由，实现不 `uses` 对照仓。
> 本次修订（2026-09-30）：4 路并发实测全部 worktree 后，以收敛分支为输入重排 Wave。TUI T2 分支与 M14 R1 分支为已验证增量，优先合入；pin 保持不动；卫生单走。

## 0.5 Worktree 实况（2026-09-30 实测，4 路并发审计）

- 主仓 `/home/dtamade/projects/code888`：`8e57a32 [main]`，`status` 干净。当前 worktree（`2026-09-30-a40fd896`）：同 `8e57a32` detached，唯一改动 `M docs/remediation.md`（本文件 N-series，`269+/590-`）。
- TUI 分支 worktree `2026-09-30-58ec1b84`：HEAD `57f3255`（主线直接父提交，落后 1 个 H-K），19 修改 + 2 未跟踪，`+1058/-633`。内容为 T2 脏区/渲染正确性 C1–C5：`docs/tui/CONTRACT.md +27`（新增 §14 冻结五项语义）、`src/code888.version.pas +3`（`CODE888_TUI_IMAGE_LRU_CAP=4`）、`scripts/check-modules.sh +27`（T2 三门禁）、`src/code888.tui.render.pas +338/-15`（图片 LRU + T3 瘦身抽取 + 脏集合出口）、`loop.pas +19`/`loop.services.pas +45`（resize 记因）、`scroll.pas +2/-9`（删三参重载）、`viewport +17/-4`、`composer/frame/anim/slash` 跟随、`tui-allowlist.md +9/-7`（99 文件口径）、`tests/tui` 4 文件 `+151`（C1/C2/C3/C4/C5 各有新用例）、未跟踪 `docs/tui/T0-baseline.md 54 行` + `test-gap-matrix.md 22 行`。与主线 H-K（4 个 server 文件）零文件重叠，正交；`docs/remediation.md` 两边各写一套（T-series vs N-series）必冲突，需先定单源归属。
- M14 R1 分支 worktree `2026-09-29-99225311`：HEAD `b7cb748 feat(server): M14 R1 http bearer with fail-closed auth`，工作区干净（7 文件已提交：`M*5 + A*2 + M Makefile`）。内容为同端口 HTTP 承载：新 `src/code888.server.http.pas 151 行`（`THttpAgentBridge` + `NewServerHttpRouter` + `NewServerHttpServer`，`uses` 合规 inbound only，疑点仅 `System.Copy` 两处需换 core 面）、新 `tests/server/test_http.lpr 121 行`（4 用例：往返/坏帧/未授权/装配）、`server.auth.pas` 空白 token fail-closed、`cli.serverops.pas` 非回环无 token 拒启、registry/bridge/scripts/Makefile 登记。分叉基 `6eea78f`，`HEAD...8e57a32 = 7/11`，src 零重叠，逻辑正交（入站 HTTP vs H 系 transport 硬化）；三文件同改需三方合（registry `server` 行、check-modules、Makefile `test-server` 段）；pin 侧为 `b108c294 date 2026-09-30`。
- core pin 实况：`NEXTPAS_CORE.pin rev 8d8d9d96 date 2026-09-28`；主仓检出 detached `b108c29455`（B 线：`817ed0ac` QUIC + `b108c294` ClearSelection 重放），与 pin 在 `c309750` 分叉，`8d8d9d96..b108 = 2 提交`，对 code888 零影响（src 零 `.quic`/`.ssh` 引用；ClearSelection pin 已有）。`sh scripts/check-core-pin.sh` 当前对 b108 检出为 FAILED（HEAD 必须等于 pin rev）。`c309750` 检出缺 ClearSelection，用它编 HEAD 会在 `keyroute.pas:715` 红。结论：不升 b108；自然目标 `cf296fad` 走正式升级流程；本 Plan 内不动 pin。
- 卫生实况：空目录 `2026-09-24-f3a17158`（`.session-cwd-placeholder`）与 `2026-09-29-1d723c2d`（`.keep`）未注册 worktree，`prune --dry-run` 为空，可 `rmdir`；`gate-tmp/` 4493 个 `code888-*` 139M（`TestTmpRoot` 假数据，时间窗 2026-09-25→26，之后零写入），确认无门测进程后删内容留目录；分支 `wip/c4-reactor-20260926 520db5b` 与 `archive/wt-20260928-f16c5c28 bd1e86a` 各 1 独有提交，均已被 H 系列取代，删前打 tag；`docs/plans/*.md` 42 个（ROADMAP 唯一单源 + discussion 显式档案 + 9 自声明档案 + 余量待归档，一个不删）；CHANGELOG 滞后 3 提交（`2f6417f..8e57a32`），按头内命令滚动。
- 收敛后现状（2026-09-30 补记）：W1（TUI T2 C1–C5）+ W2（M14 R1/R2）+ T0–T14 + N5/N2/N10–N11 + U-series U0–U8 全部合入 main，HEAD `3b45337`；`feat/m14-sameport-handoff` commit-wise 已为 main 祖先（`efa0fbd`），该 worktree 残留 `M src/code888.server.http.pas + M tests/server/test_http.lpr` 为 M14 演进后续范围（非本 Plan），不得在本文件内扩大范围；§0.5 上文 worktree 实况为历史快照，不再作为执行依据。
- M14 合流补记（2026-09-30）：`3aa690f` + `6ae6dd0` 落地单端口合流（首包 sniff 转 H1，`ServeAcceptedHttpConn` 门面，三路转交共用单源），HEAD 现为 `6ae6dd0`；core pin `8d8d9d96`→`e50f4c6e`（H1 read-prepend 部分填充 + 新门面，经 core worktree 隔离反哺合入，`test_http_h1prepend` 5/5）；`feat/m14-sameport-handoff` worktree 已由作者移除，无残留 worktree；本行仅记录事实，M14 后续演进仍不得在本文件内扩大范围。
- 收敛补记（2026-10-01）：兜底环境两修复（`6e08b90` test_link 宽随行 + `371a860` session 宿主误判守卫）与 R3 L0–L3a（`7e86acc`/`2bf351e`/`e6b8ad3`/`cb6f265`/`5d167f3`/`ebe05e0`）全部合入 main，HEAD 现为 `ebe05e0`；`CHANGELOG.md` 快照随 HEAD 滚动，ROADMAP §8 已补对应四行；R3 实现为作者主线演进，本文件只记录收敛事实，不扩大执行范围。
- 收敛补记（2026-10-01 evening）：R3 L3b（`d50bb42`/`9e30559`）+ 快照滚动（`abb5881`/`91877a2`）+ R3 Phase 8 DONE（`ce035ac`，文档-only）合入 main，HEAD 现为 `ce035ac`；`CHANGELOG.md` 快照随 HEAD 滚动，ROADMAP §8 已补 L3b 与 Phase 8 DONE 两行；R3 实现为作者主线演进，本文件只记录收敛事实，不扩大执行范围。

## 0. 基线事实（2026-09-30 实测）

- 本仓：`src/*.pas` 217 个，总计约 105918 行；内核子集 52618 行（`protocol 3452` + `runtime 12970` + `session 6233` + `workspace 7384` + `provider 9452` + `tools 10640` + `hooks 1142` + `config 818` + `version 264` + `shared 263`，`wc -l` 实测）。
- 内核大文件（`wc -l` 实测）：`session.core 2548` / `worktree 2183` / `permission 1888` / `tools.lsp 1882` / `subagent 1792` / `turn 1494` / `provider.http 1410` / `hosts 1121` / `cluster 1096`。
- 测试：`tests/*/*.lpr` 59 个；内核分布为 `protocol 1` / `provider 2`（含 `test_mapper_extend`）/ `runtime 12` / `session 1` / `tools 2` / `workspace 2` / `config 1` / `phase1 2`。`session` 单文件覆盖 2548 行核心 + `checkpoint 1017` + `migration 625` + `export 617` + `index 397`。
- 基准：`benchmarks/phase1`（20 用例）/ `benchmarks/tui`（19 用例）/ `benchmarks/sched` / `benchmarks/reactor` / `benchmarks/turn`（`bench_turn` + `bench_turn_real` 本地 SSE 端点 + 生产 `THttpLLMTransport`）。硬门含 `phase1+tui` + sched 五阈值（含 `server.MultiSession.gate-combo`）+ turn/reactor 快体（`bench-check.sh:90-128` 实测；重型波形 `BENCH_FAST=1` 跳过，见目标 8 章 T10 分级）。
- 文档：`CONTRACT.md` 19 个全存在，`ARCHITECTURE.md` 19 个全存在；~~`docs/shared` 目录缺席（`ls docs/shared` 无此目录，实测），`shared/tokens` + `shared/jsonscalar` 无文档域~~ → **已收敛（E1 关闭）：`docs/shared/{README,CONTRACT,ARCHITECTURE}.md` 现存**，`shared/tokens` + `shared/jsonscalar` 有文档域。
- 决策编号：D1–D29 + D31–D37，D30 空号（`grep -n "^| D" docs/design-conventions.md` 实测，D29 后直接 D31）。`design-conventions.md §9` Phase 0 行写 D1–D28，与实际 D1–D37 不一致。
- 兼容垫片：`grep -c deprecated|REMOVAL_IN` 全仓 108 处；其中 `tools.pas 38` / `tools.registry 12` / `provider.pas 6`（实测）。`tools.assemble` 12 个 `Assemble*Exec` 同形桥 + `tools.converters 91 行` + `RegisterFatBridge REMOVAL_IN t18b` 待删。
- 单源收敛：`check-modules.sh` 与 `check-duplication.sh` 本轮实测 exit 0（`217 单元依赖方向朝内` + `用量/路径/token/Retry-After/主子重试单源收敛`）。`LspStrField/LspIntField` 自实现未委托（`tools.lsp.pas:1751-1767`），`check-duplication.sh` K2.1 门未覆盖 `lsp`。
- 依赖合规：内核 `uses nextpas.core.http` 零命中（`runtime/session/cli/tui` 合规）；`src` 无真实 `uses Classes/SysUtils`（注释与字符串已剥离后零命中，实测）。`NEXTPAS_CORE.pin` 为 `rev 8d8d9d96 date 2026-09-28` 三键单源。
- 路线图：M1–M13 全 DONE，Phase 0–6 全 DONE，Phase 7 LATER，当前无 NEXT（`ROADMAP.md §0/§1.3/§2`）。~~`CHANGELOG.md` 快照停在 `2f6417f`，HEAD 已为 `8e57a32`，滞后约 3 提交~~ → **已收敛：`CHANGELOG.md` 快照随 HEAD 滚动（E3 关闭）**。`docs/plans/*.md` 42 个，未收敛。
- 工作区：本轮开工时 `git status --short` 为空（干净基线，实测）。
- 不确定项（不得当事实）：全量 `make test` 通过数本轮未重跑 `[未验证]`；`bench-turn-real` 历史墙钟/线程表为文档记录，本轮未重跑 `[未验证]`；三仓远端 CI 全貌 `[未验证]`；HeapTrc 全套件零残留 `[未验证]`。
- 架构根本判断：五平面 + 依赖朝内 + core-only + `events.jsonl` 真源 + 异步 turn 缝 + 固定 worker 池，实测与三仓择优一致，无根本性路线错误，无需替换架构。本 Plan 在现路线内做硬化。

> 合并注（2026-09-30 main d5aa428 T0-T14 lane 并入）：以下为 TUI T0-T14 lane 原文，单源归属见本文件头 + ROADMAP §8 双行；N-series 为内核执行单源，T-series 为 TUI 专项单源附录。

# code888 TUI 对标超越 grok-build 整改 Plan（可执行 · 现行单源）

> 目标：完全对标、挑战、超越 `~/projects/grok-build` 的 TUI。
> 本文件是本次 TUI 专项反思的执行单源；执行只认本文件，进度只认 `docs/plans/ROADMAP.md`。
> 前任全仓整改文件（2026-09-29，K0–K19 全落地归档）的 git 历史保留备查，不再作为执行依据；
> 本 Plan 只收敛 TUI 域，后续非 TUI 事项另立文件，不得回灌本文件。
> 纪律：一次主攻一个 registry 模块（本 Plan 主模块恒为 `tui`，先 CONTRACT 再实现再 `tests/tui` 绿）；
> core 反哺先 `git worktree add` 新 worktree，对方 main 干净才合，最后清理；测试只认 `nextpas.core.test`，
> 基准只认 `nextpas.core.bench`；关键设计沿 `docs/reference-codebases.md` 写借鉴/拒绝/理由，实现不 `uses` 对照仓；
> 默认公网 LLM 不进 CI；门禁以脚本 exit code 为准。
> 对照仓版本锚点：`grok-build` Rust workspace（`edition=2024`，`rust-toolchain 1.94.0`），
> TUI 主仓 `crates/codegen/xai-grok-pager`（656 `.rs`）+ `xai-grok-pager-render`（84 `.rs`）+
> `xai-grok-pager-pty-harness`（288 `.rs` + 45 `.yaml`）+ `xai-grok-shell`（691 `.rs`），以本次实测为准，演进先更基线再改设计。
> 不确定项一律标 `[未验证]`，不得当事实。

## 0. 基线事实（2026-09-30 实测，本 Plan 证据底座）

- 本仓 TUI：`src/code888.tui.*` 99 文件、41212 行（`wc -l` 实测）；最大 `session.pas:2540`、
  `runtimeport.pas:1696`、`app.pas:1361`、`mermaid.draw:1365`、`scrollback.projection:1261`、`theme:1084`、
  `session.input:1014`；最小 `tree.tokens:27`、`facade:42`。`session.view.*` 20 文件共约 3868 行。
- 公开边界：`facade.LaunchTui`（`facade.pas:42`）→ `launch.LaunchTui`（`launch.pas:211`）→ `loop` →
  `session/app` → `view/feature`；CONTRACT 另定 `TuiDispatchMsg/TTuiEffect/TTuiSnapHandle` 单源
  （`docs/tui/CONTRACT.md §2-3`）。
- 底座合规：`src/code888.tui.*` 内 `uses Classes/SysUtils` 零命中（抽查，`runtimeport.pas:17` 仅注释禁令）；
  `System.SetLength/Length` 为 FPC 内建惯例豁免；`NEXTPAS_CORE.pin` rev `8d8d9d96` date 2026-09-28。
- 测试/基准：`tests/tui/*.lpr` 29 个 + 3 helper；`tests/tui/pty/*.yaml` 12 个（tmux 后端 9 跑 + 3 索引跳过）；
  `benchmarks/tui/bench_tui.lpr` 707 行 19 项 + 三层阈值（内建绝对阈 + `bench-check.sh` 5 轮最差 + `bench-repeat.sh` 取优）；
  `make smoke-tui/check-tui-pixels/check-tui-resize/check-tui-pty` 独立，未进 `test-full`。
- 性能口径（`docs/tui/PERFORMANCE.md §4.1`）：打字帧 2.08µs（62× 超 ratatui 等价路径同机对比）、
  全屏 67.5µs（2.1× 超）、10 万行视口 155µs、追加吞吐 207 万行/s；**完整 App 全链路真机对比未做**（旧 P1 挂账延续）。
- 文档：`docs/tui/` 21 `.md` + 4 `.png`，主源 `CONTRACT.md` + `README.md` + `ARCHITECTURE.md` + `PERFORMANCE.md`，
  无同主题双主源；`docs/plans/` 42 `.md` 多头仍在；`tui-allowlist` 记 61 单元四子域，与现状 99 文件脱节。
- 对标对象能力锚：事件驱动 + TickDemand 分级；ratatui 全 buffer 逐 cell diff；`StreamingMarkdownRenderer` 检查点冻结；
  `@///shell` 三套补全下拉（`MAX_VISIBLE_ROWS=6`）；后台 `nucleo` 线程历史搜索；图片 overlay 几何 + 剪贴板粘贴；
  6 主题 + `auto` 跟随系统（OSC11 暗亮映射）+ `/theme` 实时预览；slash 注册表 + hooks dispatcher + status-line leaf 契约；
  resize 16ms 防抖 + edit-highlight/mermaid off-thread + 子进程隔离；92 测试文件 + 45 PTY yaml + insta 快照。
- 工作区状态：本工作树 detached 于 `57f3255`；`binary/` 已删；`wip/c4-reactor-20260926` 等分支去向待作者确认（本 Plan 不代删分支）。

## 1. 问题—根因—目标总表（全部有行级证据）

| ID | 问题（位置证据） | 根因 | 目标形态 | 任务 |
|----|------------------|------|----------|------|
| E1 | `docs/shared` 缺席，`shared/tokens 171 行` + `shared/jsonscalar 92 行`无文档域 | 共享单元后立，文档域未同步新建 | `docs/shared/` 四件套齐备，注册表两行有文档锚点 | N1 |
| E2 | D30 空号 + `design-conventions.md §9` Phase 0 行写 D1–D28 | 编号与 Phase 摘要靠人工同步 | D30 书面注销，Phase 行订正为 D1–D37（D30 注销说明） | N1 |
| E3 | `CHANGELOG.md` 快照停在 `2f6417f`，HEAD `8e57a32` | 快照滚动靠人工 | 快照滚动到 HEAD，滚动纪律书面化 | N1 |
| E4 | `docs/plans/*.md` 42 个 + 旧 remediation 双头并存 | 收口后归档滞后 | 执行入口只剩本文件 + ROADMAP，余档顶部档案声明 | N1 |
| F1 | 兼容垫片 108 处滞留（`tools.pas 38` / `registry 12` 等）+ `RegisterFatBridge REMOVAL_IN t18b` 待删 | 重构分阶段留壳无删除截止 | 每壳定删除版本或转正，guard 拦截新增引用 | N2 |
| F2 | `tools.lsp LspStrField/LspIntField` 自实现未委托单源 | K2.1 门未覆盖 `lsp` | 全委托 `shared.jsonscalar`，门扩展覆盖 | N3 |
| F3 | 路径双跳（`TuiPathWithinRoot → CellPathWithinRoot → PathWithinRoot`）+ token 双跳（`tui.tree → tree.tokens → shared`） | 调用面兼容逐层包装 | 单跳委托或书面保留 + guard 锁定 | N4 |
| D1 | 内核大文件集中（7 文件 ≥1400 行：`session.core 2548` / `worktree 2183` / `permission 1888` / `tools.lsp 1882` / `subagent 1792` / `turn 1494` / `provider.http 1410`；`hosts 1121` / `cluster 1096` 暂保留） | 功能内聚但文件组织落后 | 沿既有 seams 续拆，每刀门测零修改全绿前置 | N5 |
| D2 | `session` 单测试文件覆盖 5 子域 | 门测随实现一次性落单文件 | 按子域分片或 shard 跑器，任一红指名到子域 | N6 |
| D3 | provider 三适配同形（`openai 869` / `anthropic 763` / `responses 846` + `adaptercommon 926` + `reqmapping 675`） | 骨架复制后扩展纪律未冻结 | 新增第 4 协议只加 mapper 的扩展门冻结（`test_mapper_extend` 现存） | N9 |
| P1 | `bench-turn/sched/reactor` 未进 `bench-check` 硬门；全链路口径为本地 SSE（公网禁入 CI 属设计约束） | 硬门只钉 `phase1+tui` | turn/sched 进门或书面 defer + 本地 SSE 官宣为全链路代替口径 | N10 |
| S1 | HeapTrc 常驻断言缺席；丢弃计数器未逐路径审计 | 稳定性证据散在脚本与专用套件 | 内核常驻门：HeapTrc 零泄漏 + 取消收束 + 丢弃有数 | N11 |
| R1 | `text.redact` 双实现仍在树内（`session.export 617 行`正源 + `permission` 一行转发），core 侧缺席（bridge §6.6 提案） | 反哺队列唯一剩余未执行 | core 新 worktree 落地 + 本仓薄转发收口 | N12 |
| C1 | transport 通道 + RTL 门禁合规（本轮 exit 0） | 保持项 | 零改动，guard 继续看守 | N0/N13 守卫确认 |

三仓内核借鉴落点（`docs/reference-codebases.md` + bridge §6.8 实测，以表为准）：codex turn 可取消独立单元 + 生命周期传导取消 + 有界通道具名 shed + 预算前置提醒；opencode Transport/Framing 两段分离 + admit/promote 双阶段幂等恢复 + doom 同 key 阈值 + max-steps 纯文本收尾 + 中断可见标记；grok cwd 分桶真源 + 显式请求才校验 + 类型化上下文取消显式注入 + 三档门 + 三层准入。拒绝项保持：codex 无全局门、opencode 核心无界、grok 每 session 线程 + fail-open。N7/N8 冻结上述语义，不重实现已落地部分（M8/M10/M7×D19 行）。

> 合并注（2026-09-30 main d5aa428 T0-T14 lane 并入）：以下为 TUI T0-T14 lane 原文，单源归属见本文件头 + ROADMAP §8 双行；N-series 为内核执行单源，T-series 为 TUI 专项单源附录。

| A1 | `session.pas:2540` 组合根上帝类（222 过程，直引 render/scroll/tree/sessiontree/complete/statusproc 等 20+ 单元，`session.pas:37-88`） | S 切片逐刀追加无收敛拆分 | 扇出收敛：中枢只做装配与转发，重逻辑下沉已拆子单元 | T3 |
| A2 | `session.view.*` 20 微单元碎片（`view.permission/plan/question` 各 64–66 行；`sel.pas:3` 自述零持有全转发；`anim/confirm/geom` 各 <120 行；共 3868 行） | 按判据切分过细，导航成本高于复用收益 | keep/merge 裁决执行：同构审批四视图合并，纯透传壳删除 | T4 |
| A3 | 三树易混：`tree.pas:780`（响应树）vs `sessiontree.pas:821`（左栏会话树）vs `session.tree.pas:692` | 两棵树语义不同但命名无区分 | 命名与归属裁决：响应派生索引 vs 会话导航，两源各一 | T4 |
| A4 | scrollback 边界渗漏：`projection:1261` vs `viewport:531` 同名并存 `FoldLimitFor/HasDiffMarkers/DecorateFirstSegment/Chrome*`（`viewport.pas:31-41` vs `projection.pas:219-265`），`blockrender.pas:128` 第三层转发 | 投影（消息→块）与视口（块→行）职责未单源化 | 装饰函数单源，投影/视口边界书面冻结 | T3 |
| A5 | `render.pas:952` DoRender 巨函数（图片 `SettlePlace` 嵌套 + 半块/kitty 双路径 + 围栏/token/选区交织，`render.pas:354-388,744-747,873-912`） | 图片/围栏/缓存键三次增量塞进同一函数 | 按图片/围栏/缓存键拆自由函数，行为零变 | T3 |
| A6 | `runtimeport.pas:1696` 桥上帝类（`FMirror/FStream/FBusy/FOpt/FFold/FConfirm` 10+ 分组），`cells.pas:778` 已下沉但方法仍多 | 快照/流/confirm/多根全经一桥 | 方法只编排，逻辑继续下沉 cells；行数封顶书面化 | T3 |
| A7 | 剪贴板四散：`clipboard` vs `clipop` 职责重叠；`cliptext:121/clipimage:98` Wayland→X11→macOS 同形链未抽公共 | 显示侧与编排出口两次实现 | 单出口：纯决策单源 + 超时/上限单源 | T4 |
| A8 | 命名三重：`review` vs `session.review` vs `session.view.review`；`modal` vs `view.modal` vs `nodemodal`；`slash` vs `view.slash`；`app.status` vs `statusproc` vs `session.statusbar` vs `view.status` | 审批/浮层按位置各立一名 | 一物一名：模型/编排/绘制三层各唯一文件名 | T4 |
| A9 | COMPAT 三处并存无统一移除跟踪：`port.pas:173-204 IRuntimePort deprecated` + `scrollback.compat:63` + `blockrender` 串重载 | 过渡期合理但缺删除版本 | 每处定删除版本或转正，进 `docs-check` 断言 | T4 |
| C1 | 脏区双轨隐患：`dirty.pas:25-93` `TuiMarkDirty(<64 fast-path)` vs `TuiMarkDirtyFull + TTuiDirtySet` 权威；`view.anim.pas:72` 仍用旧 `TuiMarkDirty`，≥64 行动画脏标漏标 `[不确定：或被外层重绘掩盖]` | 新双轨落地时 anim 未迁移 | 脏标单源：anim 迁 Full，全仓旧调用清零并加 guard | T2 |
| C2 | `loop.pas:318-325` evResize 直接重排 + `try-except` 静默吞错；窄宽 `CellAt=nil` 自愈（`render.pas:937-949`）但掩盖布局 bug | 韧性写法吞掉错误信号 | 吞错改记因：窄宽可自愈，记因可查，布局 bug 不丢 | T2 |
| C3 | `render.pas:72,396,416,744-747,888` FHalfBlock 单槽图片缓存：多图同屏每帧轮替重解 `TuiImageHalfBlockFromPng` | 单图解码假设 | 可见带小容量 LRU（容量 CONTRACT 定，缺省建议 4） | T2 |
| C4 | `scroll.pas:192-197` 旧重载默认构造 `TuiThemeBuild(ttGrokNight)` | deprecated 转发图省事 | 调用方显传主题，旧重载删默认构造 | T2 |
| C5 | `render.pas:314-316 StyleInverted` 仅转发 `render.row.pas:38 RenderRowInvertStyle` | 单行转发壳 | 删除转发，调用方直调 render.row | T2 |
| P1 | 全链路对比缺失：现有 62×/2.1× 为等价路径同机对比（`PERFORMANCE.md §4.1`），完整 App vs grok-build 真机未比 | 口径文档化足够但实测未做 | 全链路实测立项（方法 + 场景 + 机器留痕），不夸大 | T12 |
| P2 | resize 无防抖 + mermaid 主线程：grok `RESIZE_DEBOUNCE 16ms` + `edit_highlight/mermaid off-thread` + 子进程隔离（`mermaid/src/lib.rs` 三重封顶）；本仓 `loop.pas:318` 即时重排，`mermaid.draw:1365/render:1306` 主线程证据 | 帧预算只覆盖动画，未覆盖输入流与重排 | resize 16ms 合并 + mermaid worker（线程或子进程二选一裁决）+ 三重封顶 | T12 |
| P3 | PTY/像素回归单薄：本仓 12 yaml vs grok 45 yaml；`check-tui-pixels.sh:29` Playwright 双轨仅注释可选 | 回归停在脚本级 | 场景库对齐 45 级（数量 CONTRACT 定）+ 像素双轨裁决落地 | T12 |
| F1 | 补全/历史落后：本仓四源（命令/路径/会话/提示词）+ 前缀恒执行/子串防抖 50ms + 64 槽（`complete.pas`）；缺 `@` 文件词/LSP 符号；缺文件/命令全局 picker（仅会话 picker + 左树 32 列）；grok 三套下拉 + `MAX_VISIBLE_ROWS=6` + 后台 nucleo 非阻塞 | 补全停在本地四源 | `@` 文件词 + 全局文件 picker（LSP 符号走 core 反哺队列，不在仓内第二套） | T5 |
| F2 | slash/扩展落后：本仓 15 命令分组/图标/fuzzy（`slash.pas:75-89`）；`CONTRACT §4.2` 明确后移插件动态/`@`引用/外部编辑器/Vim/LSP/图形 diff/计费；grok slash 注册表 + hooks dispatcher + status-line 脚本 + MCP/skills/agents modal | 扩展面缺注册表 | slash 注册表 + status-line leaf 契约（Raw→Resolved 两层），插件热更默认关 | T11 |
| F3 | 图像落后：本仓 PNG 降级文本 + `img.pas:9` kitty f=100 待 core P5 + 只读 CLIPBOARD 不碰 PRIMARY + 文本 64KB/OSC52 100KB；grok overlay 几何 + 剪贴粘贴 + ffmpeg + `file://` + 50MB cap | 显示侧先行，编解码与传输面薄 | allow-list + 多格式经 core（缺则反哺）+ PRIMARY/上限/Caps 书面化 | T6 |
| F4 | 审批/沙箱 TUI 薄：本仓 `view.permission/plan/question` 纯判据 + `CanAccept/Legible` 经 permission 单源 + `/review` overlay（`CONTRACT §11`）；无沙箱档/细粒度 hunk 持久策略；grok 三视图 + `consent can_accept` | 策略面在 permission，TUI 只有判据 | 沙箱档视图 + hunk 策略持久化（执行仍经窄口，非法落 read-only） | T10 |
| F5 | 主题落后：本仓 5 写死（`theme.pas:72 TTuiThemeId`）+ `QuantGate` 默认关 + 57 项 WCAG 矩阵（强项）；grok 6 内置 + `auto` 跟随系统（OSC11）+ 原生透明 + `/theme` 实时预览；缺用户自定义/自动切换 | token 抽象对齐，能力检测链与自定义缺 | auto 跟随 + 用户自定义 + 实时预览（量化默认开走两阶段） | T7 |
| F6 | 快捷键落后：本仓 v1 四动作可重绑 + 拒 leader（`keybinds.pas:11`）+ Esc 逐层/双击 arm 800ms/Ctrl+C 三阶梯；grok `actions/defaults.rs:767 ActionDef` + `key!` 宏 + `shortcuts_help` | 可配面最小 | leader 序列 + 全量重绑 + 快捷键帮助视图 | T8 |
| F7 | 子代理面板空态：`VIEWS.md §3` S15 前隐藏、T1 后填充；grok timeline/subagent 对等 `[未验证]` | 数据源就绪，空态体验未定 | 空态/加载/错误三态书面 + 门测锁定 | T9 |
| F8 | 无障碍/动效缺：新消息 fade/`▼N new` 闪未实现（`UX.md §1.3` ❌）；全仓 `a11y/ScreenReader` 零命中；IME 列反哺缺口（`PERFORMANCE §3`）；grok `TickDemand Fast/Slow` + 83ms + selection 150ms 过期 + ReducedMotion `[未验证]` | 动效基础设施就绪（`motion.pas` 15fps + Ease），感知层未收尾 | ReducedMotion + fade/▼N 三态 + 无障碍差距书面裁决 | T13 |
| F9 | 终端协商薄：`terminal.pas:106` guard；K14 量化链已立但 DA2/XTVERSION/kitty/tmux 探测对等缺；grok `probe/kitty_keyboard/da2` 失败降级 | 探测面未做 | 终端能力探测 + 失败降级矩阵（键/真彩/OSC 各自降级） | T7 |
| F10 | 全局会话内容搜索缺：仅 S43 子树搜索（`nodemodal:105-110`），无全文搜索；grok FTS5/BM25 对等在 session 侧 | 搜索停在子树 | 全局搜索经 `session.index` 复用（真源不动），TUI 只做触发与展示 | T9 |
| D1 | 文档滞后：allowlist 61 单元 vs 现状 99 文件；`docs/plans/` 42 md 多头；ROADMAP §8 数字唯一源需联动 | 状态只在 ROADMAP 更新，周边未联动 | allowlist 重登记 + plans 档案声明 + TUI 文档只指不抄 | T1 |
| D2 | 测试缺口：29 门测 + 12 yaml vs grok 92 测试 + 45 yaml + insta；缺全局搜索/`@`/LSP/无障碍/极端 reflow/多图同屏 | 门测随刀追加无矩阵规划 | 缺口矩阵 + 新增门测每刀 ≥1 有名单 | T1/T12 |
| O1–O6 | 超越机会（已验证强项）：布局不变量全尺寸属性测试；主题 57 项对比度矩阵；选区按块身份重锚；动画节拍门测锁死；单二进制 + 行级脏 diff/视口化硬 bench；帧成本 ∝ 脏行数结构优势 | — | 产品化 + 文档化 + bench 锁死，不回退 | T12/T13 |

优先级（收益×风险排序）：T0 基线 > T1 文档地基 > T2 正确性（fail-closed 类先行）> T3/T4 结构收敛（先立 PTY 再拆）>
T5/T9 输入与搜索（用户日报频次最高）> T6/T7 图像与终端（弱终端体验）> T10 审批（安全）> T8/T11 快捷键与扩展（默认关）>
T12/T13 性能与无障碍（锁死优势）> T14 总验收。

## 2. 实施顺序总览（依赖、风险、收益排序）

```text
Wave -1  W1 TUI-T2 合入 + W2 M14-R1 合入并行（2 刀不同面：tui vs server；remediation 单源先定归属）—— 前置 §0.5；收敛分支先行，不带病开新刀
  → Wave -0  W3 pin 对齐确认（只读） + W4 卫生清理（空目录/gate-tmp/CHANGELOG）并行 —— 前置 W1/W2；分支合入后基线归零
Wave 0  N0 基线审计 —— 无前置，低风险，全后续的前置
  → Wave 1  N1 文档单源 —— 前置 N0；措辞锁定，后续 CONTRACT 改字以此为准
  → Wave 2  N2 + N3 + N4 并行（3 刀不同文件：tools 门面/registry；tools.lsp；permission+tools.fs/search+tui 薄包装豁免）—— 前置 N1；正确性天花板先行
  → Wave 3  N5 大文件拆分全串行（session.core→worktree→permission→subagent→turn→provider.http，一刀一文件）—— 前置 N2（垫片先定去向再搬家）；拆分期间 N7/N8/N9 只做 CONTRACT 文字冻结，不碰同文件实现
  → Wave 4  N7 + N8 + N9 并行（3 刀不同模块：runtime；permission；provider；章节锁：runtime 章/session 章/tools 章互斥）—— 前置 N5
  → Wave 5  N6 会话测试分片 —— 前置 N5（先立拆分后立分片）；可与 Wave 4 并行（测试面 vs 实现面，文件不重叠）
  → Wave 6  N10 + N11 并行（bench 门 vs 稳定门，不同脚本与套件）—— 前置 N7（丢弃计数以 N7 冻结为准）
  → Wave 7  N12 core 反哺 worktree 单刀串行 —— 前置 N0b 队列确认；全程隔离
  → Wave 8  N13 总验收
```

排序理由：收敛分支先行防丢已验证增量；审计与文档先行防返工；垫片与单源先行因错误引用不可逆；大文件拆分先于语义硬化因搬家污染 diff；语义硬化先于性能门因丢弃计数是门输入；测试分片在拆分之后；反哺隔离单走因涉及另一仓库；分发收尾因每项需稳定门禁。
单模块纪律：每刀主模块唯一；跨模块只允许薄装配（接线/快照同步/文面同步），禁止业务逻辑；N4/N5 的跨模块处已逐刀标注豁免范围。
W 系列与 N 系列关系：W1/W2 为存量合入（T-series 与 M14 R1 不在本文件 §1 问题表内重复立项，验收后 ROADMAP §8 各记一行）；N0 复核合入后基线；remediation 单源归属为 W1 前置决策（T-series 并入本文件附录或转归档，二选一）。

## 3.0 收敛分支合入任务（W 系列，前置于 N 系列）

### W1 TUI T2 合入（前置：§0.5；主模块：tui；docs 薄装配豁免）

- 问题：分支 `2026-09-30-58ec1b84` 19 修改 + 2 未跟踪未合入，落后主线 1 提交（缺 H-K），内容与 H-K 正交。
- 根因：T2（C1–C5）与 H-K 并行推进，未收敛。
- 目标形态：T2 全量进主线；CONTRACT §14 + version LRU + T2 三门禁 + 4 测试文件用例全绿；`T0-baseline.md` + `test-gap-matrix.md` 落盘（矩阵计划名与注册名差异回写对齐）。
- 整改方案：本 worktree 内先定 `docs/remediation.md` 单源归属（T-series 并入本文件附录 C 或转 `docs/archive/plans/`，二选一，禁止双头）；分支 rebase 到 `8e57a32`（H-K 零文件重叠，预期无冲突）；全仓 `grep -rn 'SessionViewMarkDirty\|TuiMarkDirty(\|StyleInverted'` 确认旧签名零调用；`make test-tui` + `scripts/check-modules.sh` + `scripts/run-tui-shards.sh` 全绿后合入 main。
- 涉及范围：分支 19 文件 + 2 新文档；不碰 server/http/core。
- API/架构调整：`SessionViewMarkDirty`/`SessionComposerRender` 加 `ASet`；scroll 三参重载删除（`REMOVAL_IN 0.2.0`）；`render.StyleInverted` 删除（`render.row` 单源）。
- 实现顺序：Wave -1，与 W2 并行。
- 前置依赖：§0.5；remediation 单源决策。
- 测试与验证：`make test-tui` 绿 + `check-modules` 绿 + `run-tui-shards.sh 29/29` + 三组全仓 grep 零残留；`render.pas` T3 抽取零语义（diff 只搬家）。
- 性能要求：`bench-check` 统一句；LRU 命中零重解（`TestHalfLru`）。
- 兼容性/迁移影响：旧签名删除走 CONTRACT §14 + `REMOVAL_IN`；`session.pas:2497` 已显传故调用点已同步。
- 完成标准：分支清零（worktree 可删）；ROADMAP §8 记 T2 一行；test-gap 矩阵名实对齐。

### W2 M14 R1 合入（前置：§0.5；主模块：server；registry/bridge/scripts 薄装配豁免）

- 问题：分支 `2026-09-29-99225311` 已提交 `b7cb748`（M14 R1）未合入 main，分叉基 `6eea78f`，两侧 `7/11` 互超前。
- 根因：M14 入站 HTTP 与 H 系 transport 硬化并行推进，未收敛。
- 目标形态：`server.http 151 行` + `test_http 121 行` + auth fail-closed + serverops 拒启 + 登记三件套进主线；`System.Copy` 换 core 面；三方冲突手工合。
- 整改方案：三文件三方合（registry `server` 行 inbound + K17；check-modules 头注释 + 白名单 vs 尾部 K16c；Makefile `test-server` 段保留双方新增）；`server.http.pas:78-79 System.Copy` 改 `core.text.conv` 等价面；`make test-server` + `check-modules` 绿后合入；`NEXTPAS_CORE.pin` 以主线为准（分支 pin `b108c294` 不带入）。
- 涉及范围：分支 8 文件；不碰 tui/core 实现。
- API/架构调整：新增 `THttpAgentBridge/NewServerHttpRouter/NewServerHttpServer`（inbound only，禁 `http.impl.*`/出站 client/QUIC 直连）。
- 实现顺序：Wave -1，与 W1 并行。
- 前置依赖：§0.5。
- 测试与验证：`make test-server` 绿（含 `test_http 4/0`）+ `check-modules` 绿 + 路由 401/200 与 Bearer 双通道补测（分支缺口）；无真实 listen/accept 进 CI（薄覆盖保持）。
- 性能要求：无（装配层）。
- 兼容性/迁移影响：auth 空白 token 收紧为 fail-closed（`env='   '` 旧行为视为有效，新行为视为缺失，CONTRACT 注明）；UDS 路径不变。
- 完成标准：分支合入 main 后 worktree 可删；ROADMAP §8 记 M14 R1 一行。

### W3 pin 对齐确认（前置：W1/W2；主模块：无，只读）

- 问题：sibling 检出 `b108c294` 与 pin `8d8d9d96` 不一致，`check-core-pin` 对 b108 为 FAILED；`c309750` 检出缺 ClearSelection。
- 根因：gate 临时 B 线无分支收留，主仓检出停在 B 线头。
- 目标形态：pin 不动（`8d8d9d96 date 2026-09-28`）；门禁检出与 pin 一致；升级留给正式流程（目标 `cf296fad`）。
- 整改方案：只读确认；若门禁要求 HEAD==pin，把 `/home/dtamade/projects/nextPas` 切回 pin 或 pin 专项处理；`/tmp/grok-goal-*/core-pin` 与 `.grok-gate-tmp/core-pin-*` 确认无引用后清理；`nextPas-pin-e9e1bb4f`（pin 对应）保留。
- 涉及范围：零代码改动。
- API/架构调整：无。
- 实现顺序：Wave -0，与 W4 并行。
- 前置依赖：W1/W2（合入后复核）。
- 测试与验证：`sh scripts/check-core-pin.sh <pin检出>` PASS；`grep -rn ClearSelection src` 调用点与 pin 能力一致。
- 性能要求：无。
- 兼容性/迁移影响：零。
- 完成标准：pin 检出一致；B 线去留书面（保留/切回二选一）。

### W4 卫生清理（前置：W1/W2；主模块：无，git 操作）

- 问题：§0.5 卫生实况（空目录/gate-tmp/分支/plans/CHANGELOG）。
- 根因：收口后清理滞后。
- 目标形态：空目录消失；gate-tmp 内容清零留目录；分支打 tag 后删；plans 一个不删（9 档案移归档）；CHANGELOG 滚动到合入后 HEAD。
- 整改方案：`rmdir` 两空目录（非 worktree，禁 `git worktree remove`；先确认无进程 cwd）；确认无门测进程后 `rm -rf gate-tmp/code888-*`；`git tag archive/c4-20260926 520db5b` + `git tag archive/k79-20260928 bd1e86a` 后经作者确认删分支；9 自声明档案 `git mv` 进 `docs/archive/plans/`；CHANGELOG 按头内命令滚动。
- 涉及范围：git 状态，不碰代码语义。
- API/架构调整：无。
- 实现顺序：Wave -0，与 W3 并行。
- 前置依赖：W1/W2。
- 测试与验证：`git worktree list` + `git branch -vv` + `ls gate-tmp | wc -l` + `git log --oneline -1` vs CHANGELOG 快照一致。
- 性能要求：无。
- 兼容性/迁移影响：删分支前确认已打 tag；`git branch --merged main` 确认。
- 完成标准：清单全闭环，为 N13 前置。

## 3. 任务明细（问题→整改任务→验收标准）

### N0 基线审计（前置：无；主模块：无，读+记）

- 问题：E1–E4/F1–F3/D1–D3/P1/S1/R1/C1 现状无统一快照，新刀必与现状冲突。
- 根因：连续收口后无已立/剩余对照表。
- 目标形态：一份审计表：每 ID → 现状文件:行/门状态/去向任务号；R1 反哺队列确认；E4 分片需求书面。
- 整改方案：只读；`wc -l` + `grep -c` + `ls` 定位证据；输出本文件 §0 定稿 + `ROADMAP §8` 审计行（只增一行，不改旧正文）。
- 涉及范围：docs 只增审计行；不碰 src/tests。
- API/架构调整：无。
- 实现顺序：Wave 0 首刀。
- 前置依赖：无。
- 测试与验证：`sh scripts/check-modules.sh` exit 0 + `sh scripts/check-duplication.sh` exit 0 + `ls docs/shared` 缺席确认 + `grep -c deprecated` 三文件数复核 + `ls tests/*/*.lpr | wc -l` 复核 59。
- 性能要求：无。
- 兼容性/迁移影响：零行为变更。
- 完成标准：§1 全行有去向；审计行进 ROADMAP §8。

### N1 文档单源与卫生（前置：N0；主模块：docs）

- 问题：E1/E2/E3/E4。
- 根因：状态只在 ROADMAP 更新，周边文档未联动；编号与归档纪律靠人工。
- 目标形态：`docs/shared/` 四件套齐备；D30 书面注销；Phase 行订正；CHANGELOG 滚动到 HEAD；`docs/plans/` 执行入口只剩本文件 + ROADMAP。
- 整改方案：新建 `docs/shared/README.md` + `CONTRACT.md`（标量单源 + token 紧凑串阈值走 version D1-D4）+ `ARCHITECTURE.md` + `tests/focused-gate.md`；`design-conventions.md` D 表增 D30 注销行 + §9 Phase 行订正；CHANGELOG 快照滚动；plans 余档顶部加档案声明（不动正文）。
- 涉及范围：docs + archive 声明；不碰 src/tests。
- API/架构调整：无。
- 实现顺序：Wave 1，N0 之后。
- 前置依赖：N0。
- 测试与验证：`make docs-check` 绿；`grep -rn "D30" docs/design-conventions.md docs/glossary.md` 仅注销行；`test -d docs/shared`；plans 余档档案声明抽查；`git log --oneline -1` 与 CHANGELOG 快照一致。
- 性能要求：无。
- 兼容性/迁移影响：纯文档；外部引用链接保持。
- 完成标准：E1–E4 逐项闭环（一项一谓词）。

### N2 兼容垫片收敛（前置：N1；主模块：tools；`provider` 薄装配豁免）

- 问题：F1（108 处 + `t18b`）。
- 根因：分阶段留壳无删除截止。
- 目标形态：每壳定删除版本或转正；`RegisterFatBridge` 删除；guard 拦截新增业务逻辑引用（一行转发豁免）。
- 整改方案：`tools.pas 38` + `registry 12` 逐个裁决删/转正；`converters 91 行`并回或书面保留；`assemble` 12 同形桥随 `t18b` 删除；`scripts/check-modules.sh` 扩展拦截新增引用（含 `Move` 拷贝托管记录禁令：`TStreamDelta` 等含 string 记录禁止 `Move` 位拷贝，统一走逐条赋值 `CopyDeltaArray` 形状）；`docs/tools/CONTRACT.md` 写明删版号。
- 涉及范围：`src/code888.tools.{pas,registry,assemble,converters}.pas` + `provider.pas` 转发 + guard 脚本 + CONTRACT。
- API/架构调整：删除只删 `deprecated` 旧签名；新签名不变。
- 实现顺序：Wave 2，可与 N3/N4 并行（不同文件）。
- 前置依赖：N1（措辞符合 N1 口径）。
- 测试与验证：每刀门测零修改全绿前置；guard 故意引用即红（转发豁免）；`make test-tools test-provider` 绿。
- 性能要求：无（契约层）。
- 兼容性/迁移影响：旧签名删除走 `REMOVAL_IN` 版本，CONTRACT 写明删版号。
- 完成标准：裁决表全行有去向；guard 扩展绿。

### N3 JSON 标量收敛（前置：N1；主模块：tools）

- 问题：F2。
- 根因：K2.1 门未覆盖 `lsp`。
- 目标形态：`LspStrField/LspIntField` 全委托 `shared.jsonscalar`；`check-duplication.sh` 规则 6 覆盖 `tools.lsp`。
- 整改方案：`tools.lsp.pas:1751-1767` 改委托；门脚本扩展 `lsp` 进循环；`docs/tools/CONTRACT.md` 注记。
- 涉及范围：`src/code888.tools.lsp.pas` + 门脚本 + CONTRACT + 门测。
- API/架构调整：无公开签名变更（内部委托）。
- 实现顺序：Wave 2，与 N2/N4 并行。
- 前置依赖：N1。
- 测试与验证：`make test-tools` 绿 + `sh scripts/check-duplication.sh` 绿 + 等价覆盖门测（新旧对照各一例）。
- 性能要求：无。
- 兼容性/迁移影响：行为不变；非法输入 fail-closed 保持。
- 完成标准：`grep -n LspStrField` 实现体仅转发；门覆盖 `lsp`。

### N4 路径/token 双跳收敛（前置：N1；主模块：workspace/permission + tools；`tui` 薄包装豁免）

- 问题：F3。
- 根因：调用面兼容逐层包装。
- 目标形态：单跳委托或书面保留 + guard 锁定（零开销 inline 保留须有理由）。
- 整改方案：`permission.PathWithinRoot → core.path` 保持单源；`cells.CellPathWithinRoot` 与 `runtimeport.TuiPathWithinRoot` 二选一删除或书面保留；`tui.tree → tree.tokens → shared` 同理；`check-duplication.sh` 规则 7 锁定。
- 涉及范围：`permission` + `tools.fs/search` + `tui.runtimeport.cells/runtimeport/tree.tokens`（薄装配豁免，仅删转发放行，禁业务逻辑）+ 门脚本。
- API/架构调整：删除只删纯透传壳；保留者 CONTRACT 注明理由。
- 实现顺序：Wave 2，与 N2/N3 并行。
- 前置依赖：N1。
- 测试与验证：`make test-permission test-tools` 绿；guard 双跳复查绿。
- 性能要求：inline 零开销保持。
- 兼容性/迁移影响：调用点零改动（Pascal 别名透明）。
- 完成标准：双跳每处有去向（删/保留书面）。

### N5 大文件拆分（前置：N2；主模块：逐刀唯一；跨模块禁入）

- 问题：D1。
- 根因：功能内聚但文件组织落后。
- 目标形态：7 文件沿既有 seams 续拆（`session.core` 按 checkpoint/migration/export/index/presence 边界；`worktree` 按 lifecycle/store/util；`permission` 按 profile Redact 薄转发保留；`tools.lsp` 按诊断/补全/跳转子面；`subagent` 按 coord 决议独立；`turn` 按 request 机器边界；`provider.http` 按 transport/sse 分离），单文件目标 300–800 行，不制造 18 微单元碎片；`hosts 1121` / `cluster 1096` 暂保留（≤1200 行，理由记 CONTRACT）。
- 整改方案：一刀一文件，全串行；每刀门测零修改全绿前置；族内依赖脚本验无环才动手；消费者只加 `uses` 行；保留理由落对应模块 CONTRACT（`hosts/cluster` 暂保留行）。
- 涉及范围：逐刀一个大文件 + 新子单元 + CONTRACT 同步。
- API/架构调整：只搬家不改签名；`layer-mapping.md` 同步。
- 实现顺序：Wave 3 全串行。
- 前置依赖：N2（垫片去向先定）。
- 测试与验证：每刀 `make test-<module>` 零修改全绿；`sh scripts/check-modules.sh` 绿；真行为 diff 为零（`git diff --stat` 只增新文件 + 原文件删行）。
- 性能要求：`bench-check` 统一句（阈值见 `scripts/bench-check.sh` + PERFORMANCE §4.1）。
- 兼容性/迁移影响：调用点零改动；门面保留。
- 完成标准：7 刀逐刀绿；最大文件 ≤800 行或 CONTRACT 书面保留。

### N6 会话测试分片（前置：N5；主模块：tests/session 测试面）

- 问题：D2。
- 根因：门测一次性落单文件，无分片设计。
- 目标形态：按子域分片（`core/checkpoint/migration/export/index/presence/phase`）或 shard 跑器（`scripts/run-session-shards.sh` 复用 `run-tui-shards.sh` 形状），任一红指名到子域。
- 整改方案：测试面拆分，不碰 `src` 语义；Makefile 保留单入口 `test-session` 聚合分片。
- 涉及范围：`tests/session/` + `scripts/` + Makefile 聚合行。
- API/架构调整：无公开 API 变更。
- 实现顺序：Wave 5，N5 之后；可与 Wave 4 并行。
- 前置依赖：N5。
- 测试与验证：分片全绿；单入口保留；任一红即停且指名。
- 性能要求：无。
- 兼容性/迁移影响：零行为变更。
- 完成标准：分片数书面；全绿。

### N7 取消/分帧/背压/丢弃硬化（前置：N5；主模块：runtime；`provider` 缝面只读）

- 问题：S1 部分 + 三仓借鉴冻结（codex 生命周期取消、opencode 两段分离与中断可见、grok 有界准入）。
- 根因：语义已落地（K70 缝 + 异步 turn + D37），未冻结为不变量。
- 目标形态：CONTRACT 冻结：owner 票 + `StopNow` 幂等覆盖票数 + `OnStreamEnd` 恰一次 + 推送与拉互斥 + 有界背压 + 每种丢弃有计数器 + 取消有可见标记（非静默丢）。
- 整改方案：CONTRACT 先行（`docs/runtime/CONTRACT.md` + `docs/provider/CONTRACT.md` 缝语义节）；实现补计数器与标记缺口；`test_daemon` C9 两档门保持。
- 涉及范围：`runtime.{turn,request,cluster,sched,coord}` + `provider.pas` 缝接口（只读消费，不改缝签名）+ CONTRACT + 门测。
- API/架构调整：新增查询过程只增不改；缝签名冻结。
- 实现顺序：Wave 4，与 N8/N9 并行（章节锁）。
- 前置依赖：N5。
- 测试与验证：`OnStreamEnd` 恰一次门测；互斥门测；丢弃计数器逐种一例；取消可见标记门测；`make test-runtime test-provider test-server` 绿。
- 性能要求：`bench-turn` + `bench-check` 统一句；续跑池关停最后关约束保持。
- 兼容性/迁移影响：同步路径保留（`TTurnRunner.Run` 零行为变化）。
- 完成标准：冻结条条有门测；C9 两档绿。

### N8 权限纯决策冻结（前置：N5；主模块：workspace/permission）

- 问题：三仓借鉴冻结（codex 三档 + 白名单 + 元数据保护、grok 门面、opencode 规则拒绝）。
- 根因：`permission 1888 行` 决策与执行边界需书面冻结。
- 目标形态：permission 只做纯判定、无 IO；deny 查询面显式；非法 fail-closed 回 read-only；强制执行在 core facade；`extends` 双向覆盖语义冻结。
- 整改方案：CONTRACT 先行（`docs/workspace/permission/CONTRACT.md`）；实现补 deny 查询缺口；TUI/执行侧只读消费。
- 涉及范围：`src/code888.workspace.permission.pas` + CONTRACT + 门测。
- API/架构调整：新增 deny 查询过程；既有三档语义保持。
- 实现顺序：Wave 4，与 N7/N9 并行。
- 前置依赖：N5。
- 测试与验证：deny 展开失败拒启动；非法回 read-only；`make test-permission` 绿。
- 性能要求：判定路径 bench 统一句。
- 兼容性/迁移影响：既有三档语义保持；新增面默认关→显式开两阶段。
- 完成标准：fail-closed 探针全绿。

### N9 Provider 扩展纪律（前置：N5；主模块：provider）

- 问题：D3。
- 根因：骨架复制后扩展点未冻结。
- 目标形态：`test_mapper_extend` 冻结为扩展门：新增第 4 协议只加 mapper，零生产代码。
- 整改方案：CONTRACT 注记扩展点（`reqmapping` 纯翻译 + `coremapping` 纯映射 + core 编解码委托）；门测保持；文档写明拒绝复制骨架。
- 涉及范围：`docs/provider/CONTRACT.md` + `tests/provider/test_mapper_extend.lpr`（测试面）+ 门测接线保持。
- API/架构调整：无。
- 实现顺序：Wave 4，与 N7/N8 并行。
- 前置依赖：N5。
- 测试与验证：`make test-provider` 绿（含 `test_mapper_extend`）。
- 性能要求：无。
- 兼容性/迁移影响：零行为变更。
- 完成标准：第 4 mapper 门测绿；扩展点书面。

### N10 性能门补齐（前置：N7；主模块：benchmarks + scripts 测试面）

- 问题：P1。
- 根因：硬门只钉 `phase1+tui`。
- 目标形态：`bench-turn/sched` 进 `bench-check` 或书面 defer；本地 SSE 官宣为全链路代替口径（公网禁入 CI 保持）；阈值零改动纪律书面化。
- 整改方案：Makefile 接线或 defer 裁决书；`PERFORMANCE.md` 口径同步（等价路径同机对比 + 全链路本地 SSE 代替）。
- 涉及范围：`benchmarks/` + `scripts/bench-check.sh` + Makefile + PERFORMANCE 文档。
- API/架构调整：无。
- 实现顺序：Wave 6，与 N11 并行。
- 前置依赖：N7（丢弃计数冻结后门才稳定）。
- 测试与验证：`make bench-check` 全绿；defer 项有裁决书。
- 性能要求：阈值见 `scripts/bench-check.sh`；`FoldStreamDeltas 2500` 例外保持。
- 兼容性/迁移影响：零行为变更。
- 完成标准：进门或 defer 书面；口径入 PERFORMANCE。

### N11 稳定性常驻门（前置：N7；主模块：tests 内核面）

- 问题：S1。
- 根因：证据散在脚本与专用套件，未进常驻门。
- 目标形态：内核常驻：HeapTrc 零泄漏 + `stress_setmeta LOST=0` + 取消收束归零 + C9 两档 + 空闲门保持。
- 整改方案：压力/HeapTrc 门测补齐并接入 `test-full`；丢弃计数断言进 `test_daemon`；并发模型不改。
- 涉及范围：`tests/session`（S1 压力）+ `tests/server/test_daemon`（C9）+ `scripts/check_cancel_feeder.sh` + `stress_setmeta.sh` + CONTRACT。
- API/架构调整：无。
- 实现顺序：Wave 6，与 N10 并行。
- 前置依赖：N7。
- 测试与验证：压力缺省 1000×4 HeapTrc 零泄漏；取消 2s 收束归零；`make test-full` 绿。
- 性能要求：bench 统一句；空闲 CPU 门禁保持。
- 兼容性/迁移影响：零行为变更。
- 完成标准：压力/HeapTrc 门进 `test-full`。

### N12 core 反哺 text.redact（前置：N0；主模块：无（core 侧）；本仓薄转发收口）

- 问题：R1。
- 根因：通用判定成立但未执行。
- 目标形态：`nextpas.core.text.redact` 单源；本仓两端一行转发；本地扫描器删除。
- 整改方案（AGENTS §7，全程隔离）：确认两仓干净 → `git -C <nextPas> worktree add` 新 worktree → 读 core 规范 → 新建 `core/src/nextpas.core.text.redact.pas`（超集语义：转义键形 + PEM 双形 + 干净零拷贝）+ core 侧 CONTRACT/门测 → worktree 内自测绿 → 回本仓转发收口 + `check-modules` + `test-permission test-session` → core main 干净才合 → 清理 worktree。
- 涉及范围：core worktree（新单元）+ `session.export` + `permission`（各一行转发）+ bridge §6.6 收口登记。
- API/架构调整：目标 facade `RedactSecrets(S; out Count)` + 无计数重载；两标记常量单源。
- 实现顺序：Wave 7 单刀串行。
- 前置依赖：N0（队列确认）。
- 测试与验证：core 侧门测（转义形/干净零拷贝/坏块 fail-closed）+ 本仓双门测钉住同口径 + JSON 复解析合法。
- 性能要求：干净引用返回零拷贝；脏文本单次预分配线性。
- 兼容性/迁移影响：转发期双门测钉住；随后删除本地扫描器。
- 完成标准：core 已合 + 已清理 + 本仓零本地扫描器。

### N13 总验收（前置：W1–W4 + N0–N12；主模块：无，全仓只读验证）

- 问题：全 Plan 落地确认。
- 根因：不适用。
- 目标形态：§5 矩阵全绿；ROADMAP §8 同步；工作区可说明。
- 整改方案（按序执行，任一步红即停）：见 §6 执行口令。
- 涉及范围：全仓只读验证 + 文档同步。
- API/架构调整：无。
- 实现顺序：最后。
- 前置依赖：W1–W4 + N0–N12 全部完成标准达成。
- 测试与验证：本刀即验证（命令与通过数留痕）。
- 性能要求：bench 全绿；空闲门禁保持。

> 合并注（2026-09-30 main d5aa428 T0-T14 lane 并入）：以下为 TUI T0-T14 lane 原文，单源归属见本文件头 + ROADMAP §8 双行；N-series 为内核执行单源，T-series 为 TUI 专项单源附录。

Wave 0  T0 基线审计 + T1 文档地基 —— 无前置，低风险，全后续前置
  → Wave 1  T2 正确性修复 —— 前置 T0/T1；fail-closed 类最高优；单刀串行
  → Wave 2  T3 结构拆分 + T4 命名收敛 —— 前置 T2；先立既有 PTY 基线（12 yaml 全绿）后拆，T12 全量场景库在 Wave 6 扩展；
      T3 与 T4 文件面可并行，语义串行（T3 边界冻结先于 T4 改名）
  → Wave 3  T5 补全 picker + T9 搜索面板 —— 前置 T3/T4（消费冻结的 view 边界）；两刀并行（不同单元）
  → Wave 4  T6 图像 + T7 主题终端 —— 前置 T3；两刀并行（不同单元）；core 反哺串行排队（图像面先于终端面，按需）
  → Wave 5  T10 审批 + T8 快捷键 + T11 扩展 —— 前置 T5/T9（消费 picker/搜索装配点）；T10 先，T8/T11 并行（默认关）
  → Wave 6  T12 性能回归 + T13 无障碍动效 —— 前置全部功能刀；T12 先立 bench/PTY，T13 后收尾
  → Wave 7  T14 总验收
```

排序理由：审计与文档先行防返工；正确性（脏标/缓存/吞错）先行因错误放行不可逆；
结构收敛先于功能因 view 边界是功能输入；输入与搜索先于扩展因装配点是扩展输入；
图像与终端可并行因不同单元；审批在搜索后因 hunk 策略复用搜索展示；性能收尾因每项需稳定门禁。
单模块纪律：每刀主模块恒为 `tui`；跨模块只允许薄装配（`session.index` 只读复用、`workspace.permission` 只读判据、
`runtime` 窄口装配、文档同步），禁业务逻辑外溢；core 新增 `uses` 先改 registry + bridge §4。

## 3. 任务明细（问题→整改任务→验收标准）

### T0 存量基线审计（前置：无；主模块：无，读+记）

- 问题：A1–A9/C1–C5/P1–P3/F1–F10/D1–D2/O1–O6 的行级证据需冻结，否则新刀与现状冲突。
- 根因：连续收口后无“现状清单”，allowlist 与实现脱节。
- 目标形态：一份审计表：每 ID → 现状（文件:行）/本 Plan 任务号/注销（理由）；core 五面存在性消项
  （图像/文本分词/DNS/签名/Ed25519 中 TUI 相关面）；E4 类分片需求书面。
- 整改方案：只读；逐 ID 定位证据；输出本文件 §1 定稿 + `docs/tui/` 附录（如需）。
- 涉及范围：docs 只增附录；不碰 src/tests。
- API/架构调整：无。
- 实现顺序：Wave 0 首刀。
- 前置依赖：无。
- 测试与验证：审计表行数 = §1 ID 总数（每行含文件:行或注销理由）；`ls src/code888.tui.* | wc -l` 复核 99；
  `ls tests/tui/*.lpr | wc -l` 复核 29；`make docs-check` 绿。
- 性能要求：无。
- 兼容性/迁移影响：零行为变更。
- 完成标准：§1 全行有去向；core 反哺候选队列书面（附录，含图像面/分词面/DNS 面是否缺失）。

### T1 文档地基（前置：T0；主模块：docs，tui 面）

- 问题：D1 + D2 矩阵缺失。
- 根因：状态只在 ROADMAP 更新，allowlist 与 plans 未联动。
- 目标形态：allowlist 重登记（61 → 现状分组，或改按四子域 + view 二级分组书面化）；
  `docs/plans/` 非执行档顶部注“档案”；TUI 文档只指不抄（数字回指 ROADMAP §8）。
- 整改方案：更新 `docs/plans/tui-allowlist.md §1`（或其后继）四子域分组 + `session.view` 二级清单；
  plans 余档顶部加档案声明（不动正文）；19 个 CONTRACT 中 TUI 相关历史数字改为“见 ROADMAP §8（某日快照 N）”。
- 涉及范围：docs + archive 声明；不碰 src/tests。
- API/架构调整：无。
- 实现顺序：Wave 0，T0 之后。
- 前置依赖：T0。
- 测试与验证：`make docs-check` 绿；`grep -rn "增量" docs/tui/README.md` 零命中（或仅档案引用）；
  allowlist 文件数与 `ls` 一致（计数命令留痕）。
- 性能要求：无。
- 兼容性/迁移影响：纯文档；外部链接保持（只改字不改名）。
- 完成标准：D1 三项闭环；D2 缺口矩阵落盘（缺口×任务×门测名）。

### T2 脏区/渲染正确性（前置：T0、T1；主模块：tui）

- 问题：C1 + C2 + C3 + C4 + C5。
- 根因：见 §1。
- 目标形态：脏标单源 Full 权威；anim 零旧调用；resize 记因不吞错；图片 LRU；主题显传；转发壳删除。
- 整改方案：
  1. `session.view.anim.pas:72` 迁 `TuiMarkDirtyFull`（签名 CONTRACT 冻结时定）；全仓 `TuiMarkDirty(` 旧调用清零
     （注释/compat 除外），`scripts/check-modules.sh` 加 guard（新增旧调用即红）。
  2. `loop.pas:318-325` 吞错改记因（记因载体沿现有 diag 通道，无新依赖；窄宽自愈语义保持）。
  3. `render.pas:72` FHalfBlock 单槽改小容量 LRU（容量走 version 单源，缺省 4；同屏多图轮替不重解）。
  4. `scroll.pas:196` 旧重载删默认主题构造，要求调用方显传；`render.pas:314 StyleInverted` 删除，调用方直调 `render.row`。
- 涉及范围：`tui.{dirty,loop,render,render.row,scroll,session.view.anim}` + CONTRACT + 门测 + guard 脚本。
- API/架构调整：删除只删 deprecated 旧签名；新签名不变；guard 扩展。
- 实现顺序：Wave 1 单刀串行。
- 前置依赖：T0、T1（CONTRACT 措辞符合 T1 口径）。
- 测试与验证：≥64 行动画脏标门测；resize 窄宽记因门测；多图同屏解码计数门测（LRU 命中）；
  guard 故意引用即红；`make test-tui bench-check` 绿（bench 统一句：阈值见 `scripts/bench-check.sh` + `PERFORMANCE.md §4.1`）。
- 性能要求：bench 统一句；LRU 不进热回归（bench 路径断言）。
- 兼容性/迁移影响：旧签名删除走 `REMOVAL_IN` 版本（CONTRACT 写明删版号）；其余行为零变。
- 完成标准：C1–C5 每条有门测（新增 ≥1 有名单）；guard 绿。

### T3 结构拆分（前置：T2；主模块：tui；PTY 基线先立）

- 问题：A1 + A4 + A5 + A6。
- 根因：见 §1。
- 目标形态：`render` 按图片/围栏/缓存键拆自由函数；投影/视口边界冻结；桥方法只编排；`session` 扇出收敛。
- 整改方案（每刀门测零修改全绿为前置验收，先跑后拆）：
  1. `render.pas` 拆图片/围栏/缓存键自由函数（零行为变更；超 800 行则拆子域）。
  2. `scrollback.projection/viewport` 装饰函数单源化（`FoldLimitFor/HasDiffMarkers/DecorateFirstSegment/Chrome*` 只留一源，
     另一源一行转发 + deprecated 删版号；`blockrender:128` 第三层转发并入裁决）。
  3. `runtimeport.pas` 重逻辑继续下沉 `cells.pas`（方法只编排；行数封顶书面化，如 1800 行触发再拆）。
  4. `session.pas` 扇出收敛（新代码直用子域，旧直引逐个迁转发；`session.pas:37-88` uses 逐行认领）。
- 涉及范围：`tui.{render,scrollback.*,runtimeport,cells,session}` + CONTRACT + 门测。
- API/架构调整：删除只删 deprecated；新签名不变；`layer-mapping.md` 同步（如涉层）。
- 实现顺序：Wave 2，与 T4 文件面可并行、语义串行（T3 边界冻结先于 T4 改名）。
- 前置依赖：T2；PTY 基线用既有 12 yaml 全绿（`make check-tui-pty` 现状子集，不等 T12 全量）。
- 测试与验证：每刀门测零修改全绿；`make test-tui` 绿；`bench-tui` bench 统一句。
- 性能要求：bench 统一句。
- 兼容性/迁移影响：旧签名删除走删版号；门面转发保留一版。
- 完成标准：A1/A4/A5/A6 边界书面冻结 + 拆分绿。

### T4 命名收敛（前置：T3 边界冻结；主模块：tui）

- 问题：A2 + A3 + A7 + A8 + A9。
- 根因：见 §1。
- 目标形态：view.* keep/merge 裁决执行；三树/三 review/三 modal/双 slash/四 status/剪贴板各一物一名；COMPAT 删版号全定。
- 整改方案：
  1. view.* 20 单元逐个裁决（单源委托保留，纯透传壳删除/并回；同构审批四视图
     `permission/plan/question/confirm` 合并为一 `approval` view-model 泛化）；裁决表落 `docs/tui/view-ruling.md` 附录。
  2. 三树改名或归属注释冻结（响应派生索引 vs 会话导航，二选一改名，另一保留； CONTRACT 点名）。
  3. 剪贴板单出口（纯决策单源 + 超时/上限走 version；`cliptext/clipimage` 同形链抽公共）。
  4. COMPAT 三处定删除版本，`docs-check` 断言（guard 拦新增业务逻辑引用，豁免一行转发到单源）。
- 涉及范围：`tui.session.view.*` + 树/剪贴板/status/slash/review/modal + guard + CONTRACT。
- API/架构调整：文件名/单元名变更走 deprecated 一版转发；新签名不变。
- 实现顺序：Wave 2，T3 之后。
- 前置依赖：T3 边界冻结。
- 测试与验证：裁决表行数 = 20 + 命名项（每行有去向删/并/保留）；guard 故意引用即红；
  `make test-tui` 绿。
- 性能要求：bench 统一句。
- 兼容性/迁移影响：旧名保留一版 deprecated 转发 + 删版号。
- 完成标准：A2/A3/A7/A8/A9 全去向；guard 绿。

### T5 补全与 picker（前置：T3/T4；主模块：tui）

- 问题：F1。
- 根因：补全停在本地四源；缺全局文件 picker。
- 目标形态：`@` 文件词 + 全局文件 picker（对齐列 + 滚动 + hover，行数上限 CONTRACT 定，缺省建议对齐 grok 6 行）；
  历史搜索非阻塞（后台线程 + channel + poll，Pascal 经 core.thread，忌全量锁 UI）。
- 整改方案：`complete.pas` 增 `@` 文件源（经 `core.fs.glob`，禁第二套 glob）；新增全局文件 picker 视图
  （复用会话 picker 分组/过滤/预览模式，不复制）；LSP 符号缺则进 T0 反哺队列，不在仓内第二套实现。
- 涉及范围：`tui.{complete,slash,session.picker,session.view.picker}` + 新文件 picker（如超 800 行则拆）+ CONTRACT + 门测。
- API/架构调整：新增补全源枚举值与 picker 查询过程；既有四源行为不变。
- 实现顺序：Wave 3，与 T9 并行。
- 前置依赖：T3/T4（消费冻结的 view 边界）。
- 测试与验证：`@` 召回门测；picker 过滤/预览门测；后台搜索 UI 非阻塞门测（fake clock 或注入延迟）；
  `make test-tui` + `make docs-check` 绿。
- 性能要求：子串腿防抖 50ms 保持；2000 条目 filter bench 统一句。
- 兼容性/迁移影响：既有四源行为不变；新源默认开（只增候选，不改排序口径，或 CONTRACT 写明排序）。
- 完成标准：F1 三子项门测绿（新增 ≥1 有名单）。

### T6 图像链（前置：T3；主模块：tui；编解码经 core，缺则反哺）

- 问题：F3 + C3 消费侧。
- 根因：显示侧先行，编解码与传输面薄。
- 目标形态：allow-list + 多格式经 core `image.dispatch` 单源（像素零触碰原则保持）；kitty f=100 回接；
  PRIMARY 支持与否书面裁决；上限（文本/OSC52/图片 MB）走 version 单源。
- 整改方案：`tui.img` 增校验查询过程（嗅探→allow-list→结构完整性→上限→转码，具体阈值 CONTRACT 定）；
  fixture 落 `tests/tui/fixtures/image/`（小图：真 PNG/截断/非图/拒格式/大头）；转码前头探维度先行。
- 涉及范围：`tui.{img,clipimage,render}` 消费侧 + CONTRACT + 门测（core 缺面走 worktree 反哺，不在仓内自写解码）。
- API/架构调整：新增校验查询过程；生成网关 signature 不变。
- 实现顺序：Wave 4，与 T7 并行。
- 前置依赖：T3；T0 core 图像面存在性结论（缺则反哺排队）。
- 测试与验证：CRC/EOI/炸弹上限/转码门测；无真网 CI；`make test-tui` 绿。
- 性能要求：大图头探先行，全解码仅按需（T2 LRU 复用）。
- 兼容性/迁移影响：非法图像 fail-closed 收紧走两阶段（先告警后拒绝，CONTRACT 写明过渡版号）。
- 完成标准：五级门门测绿；kitty/PRIMARY 上限书面。

### T7 主题与终端协商（前置：T3；主模块：tui）

- 问题：F5 + F9。
- 根因：token 抽象对齐，能力检测链与自定义缺。
- 目标形态：truecolor→256→16 量化链保持 + `auto` 跟随系统（OSC11 暗亮映射）+ 用户自定义 + `/theme` 实时预览；
  DA2/XTVERSION/kitty/tmux 探测 + 失败降级矩阵（键/真彩/OSC 各自降级）。
- 整改方案：`tui.{theme,terminal}` 增能力检测 + 量化 + 极性覆写（K14 已立部分保持，零视觉变更门控延续）；
  `QuantGate` 默认开走两阶段（CONTRACT 写明版号）；颜色永不硬编码（全经当前主题，guard 抽查）。
- 涉及范围：`tui.{theme,terminal}` + `CONTRACT §5` 矩阵扩展方式 + 门测。
- API/架构调整：新增主题查询过程；既有 5 主题 token 不变。
- 实现顺序：Wave 4，与 T6 并行。
- 前置依赖：T3。
- 测试与验证：ANSI16/别名/rollout 门测 + cursor 谁画谁清门测；`ThemeValidate.throughput ≤2000µs` 保持；
  `make test-tui bench-check` 绿。
- 性能要求：量化只在弱终端生效；吞吐阈保持。
- 兼容性/迁移影响：既有主题视觉不变（量化只在弱终端生效）；自定义缺省关闭→显式开。
- 完成标准：F5/F9 门测绿；矩阵扩展方式书面。

### T8 快捷键（前置：T5/T9；主模块：tui；默认行为不变）

- 问题：F6。
- 根因：可配面最小。
- 目标形态：leader 序列 + 全量重绑 + 快捷键帮助视图；默认键位零变。
- 整改方案：`keybinds.pas` 增 leader 序列支持（拒 leader 的旧注记更新为裁决书）+ 全量动作表；
  新增 `shortcuts_help` 视图（复用 modal 壳，不新造框架）。
- 涉及范围：`tui.{keybinds,session.keyroute,session.view.modal}` + CONTRACT + 门测。
- API/架构调整：新增键位查询过程；既有四动作绑定不变。
- 实现顺序：Wave 5，与 T11 并行。
- 前置依赖：T5/T9（消费 picker/搜索装配点，避免键位冲突）。
- 测试与验证：leader 序列门测；全量重绑往返门测；显式空解绑门测；`make test-tui` 绿。
- 性能要求：无（键路纯函数）。
- 兼容性/迁移影响：默认键位零变；新面默认关→显式开。
- 完成标准：F6 门测绿；帮助视图门测绿。

### T9 搜索与子代理面板（前置：T3/T4；主模块：tui；索引复用 session 域只读）

- 问题：F10 + F7。
- 根因：搜索停在子树；空态体验未定。
- 目标形态：全局会话内容搜索（触发与展示在 TUI，索引经 `session.index` 只读复用，真源不动）；
  子代理面板空态/加载/错误三态。
- 整改方案：TUI 新增搜索触发 + 结果展示（`nodemodal` 扩展或新视图，CONTRACT 冻结时定）；
  数据源只走快照口（不扫目录、不持可写 Session）；空态三态门测锁定。
- 涉及范围：`tui.session.{nodemodal,mermaid→search}` + `session.index` 只读消费（薄装配豁免）+ CONTRACT + 门测。
- API/架构调整：新增搜索查询过程；既有 S43 子树搜索行为保持。
- 实现顺序：Wave 3，与 T5 并行。
- 前置依赖：T3/T4。
- 测试与验证：全局召回门测；空/加载/错误三态门测；无索引时全量扫回退门测；`make test-tui` 绿。
- 性能要求：后台索引不阻塞 turn（TUI 侧只断言非阻塞触发）。
- 兼容性/迁移影响：无索引时行为保持；索引为派生缓存可删。
- 完成标准：F10/F7 门测绿（新增 ≥1 有名单）。

### T10 审批与沙箱 TUI（前置：T5/T9；主模块：tui；策略经 permission 只读）

- 问题：F4。
- 根因：策略面在 permission，TUI 只有判据。
- 目标形态：沙箱档视图 + hunk 细粒度策略持久化；执行仍经窄口；非法必落 read-only。
- 整改方案：T4 合并后的 `approval` view-model 上增沙箱档位面（纯展示 + `CanAccept` 门控复用）；
  hunk 策略持久化经 permission 存储面（TUI 不自写策略文件）；consent 三与门保持。
- 涉及范围：`tui.session.view.{approval→permission,plan,question}` + `workspace.permission` 只读判据（薄装配豁免）+ CONTRACT + 门测。
- API/架构调整：新增档位查询过程；既有 `CanAccept` 语义保持。
- 实现顺序：Wave 5 首刀。
- 前置依赖：T5/T9。
- 测试与验证：档位切换门测；非法 fail-closed 探针；consent 门控门测；`make test-tui test-permission` 绿。
- 性能要求：无（判据纯函数）。
- 兼容性/迁移影响：既有三档语义保持；新档位默认关→显式开（两阶段版号）。
- 完成标准：F4 门测绿；fail-closed 探针绿。

### T11 slash 注册表与状态行（前置：T5/T9；主模块：tui；默认关）

- 问题：F2。
- 根因：扩展面缺注册表。
- 目标形态：slash 注册表（命令元数据 + fuzzy + 图标，第三方注册默认关）+ status-line leaf 契约（Raw→Resolved 两层）。
- 整改方案：`slash.pas` 增注册表（15 内置命令行为不变，新增注册过程）；`statusproc/app.status/session.statusbar/view.status`
  四散面收敛为 leaf 契约（Raw serde → Resolved 颜色，两层书面化）；插件热更管道书面 defer（本刀零实现）。
- 涉及范围：`tui.{slash,statusproc,app.status,session.statusbar}` + CONTRACT + 门测。
- API/架构调整：新增注册/查询过程；既有 15 命令枚举不变。
- 实现顺序：Wave 5，与 T8 并行。
- 前置依赖：T5/T9。
- 测试与验证：注册/注销/重名拒绝门测；status Raw→Resolved 两层门测；`make test-tui` + `make docs-check` 绿。
- 性能要求：无。
- 兼容性/迁移影响：零默认行为变更（新注册面默认关）。
- 完成标准：F2 门测绿；热更 defer 书面。

### T12 性能与回归锁死（前置：全部功能刀；主模块：tui 测试/基准面）

- 问题：P1 + P2 + P3 + O1/O5/O6 产品化。
- 根因：帧预算未覆盖输入流与重排；回归停在脚本级；口径缺全链路实测。
- 目标形态：resize 16ms 合并 + mermaid worker + 三重封顶；PTY 场景库对齐 45 级；全链路实测方法落地；
  行级脏 diff/视口化硬 bench 锁死；布局不变量全尺寸属性测试。
- 整改方案：
  1. `loop` 增 resize 16ms 合并（`kScrollFrameSec` 同族常量，CONTRACT 定；慢 tick 多帧合并天然降级）。
  2. mermaid worker 二选一裁决（线程 vs 子进程；缺省建议沿 grok 子进程隔离思想 + Pascal 短命进程低成本）+ 三重封顶
    （`render_checked + RenderLimits + MAX_OUTPUT_MEGAPIXELS` 对等数值 CONTRACT 定）。
  3. PTY 场景库 12 → ≥45（覆盖既有脚本 + stall/teardown/reader 三证据 + 极端 reflow + 多图同屏）；
     Playwright 像素双轨裁决落地（接或书面拒用 + 理由）。
  4. 全链路实测：方法 + 场景 + 机器留痕进 `PERFORMANCE.md §4`（等价路径口径保持，全链路列实测数，不夸大）。
  5. 布局不变量属性测试（W20–300×H5–60 纯 rect，超越点产品化）。
- 涉及范围：`tui.{loop,mermaid.*,layout}` + `tests/tui/pty` + `benchmarks/tui` + `scripts/` + CONTRACT/PERFORMANCE。
- API/架构调整：无公开 API 变更（测试/基准面为主；worker 内部面）。
- 实现顺序：Wave 6 首刀（既有 12 yaml 基线子集已在 Wave 2 入口用过，本刀扩展到全量）。
- 前置依赖：T2–T11 全部完成标准达成。
- 测试与验证：场景库全绿；`make smoke-tui check-idle-cpu` 保持（含 0.000% 空闲复核）；
  `make bench-check` 全绿；全链路实测数回写 PERFORMANCE。
- 性能要求：bench 统一句；空闲 CPU 门禁不退化；`VIEWPORT_200R≤16ms/DELTA_10K≤50ms/COMPLETE_2000≤30ms` 保持。
- 兼容性/迁移影响：零行为变更（worker 只换执行位置，不换语义）。
- 完成标准：P1–P3 门测/场景/实测三绿；O1/O5/O6 锁死。

### T13 无障碍与动效收尾（前置：T12；主模块：tui）

- 问题：F8。
- 根因：动效基础设施就绪，感知层未收尾。
- 目标形态：ReducedMotion + 新消息 fade/`▼N new` 闪三态 + 无障碍差距书面裁决（screen-reader/IME 走 core 反哺队列）。
- 整改方案：`motion.pas` 增 `ReducedMotion` 开关（关闭按调用点静态回退，门测锁死）；`UX.md §1.3` ❌ 两项实现或书面 defer
  （以本刀裁决书为准）；全仓 `a11y` 零命中书面化（缺口×反哺面×任务号）。
- 涉及范围：`tui.{motion,session.view.anim,scroll}` + `docs/tui/UX.md` + CONTRACT + 门测。
- API/架构调整：新增动效查询过程；既有 15fps 节拍保持。
- 实现顺序：Wave 6，T12 之后。
- 前置依赖：T12。
- 测试与验证：ReducedMotion 回退门测；fade/▼N 三态门测；`make test-tui` 绿。
- 性能要求：动画只卡节拍；关闭零成本（静态回退断言）。
- 兼容性/迁移影响：默认动效不变；ReducedMotion 显式开。
- 完成标准：F8 门测绿或 defer 书面（以裁决书为准，无悬空）。

### T14 总验收（前置：T0–T13；主模块：无，全仓只读验证）

- 问题：全 Plan 落地确认。
- 根因：不适用（验收刀）。
- 目标形态：§5 覆盖矩阵全绿；ROADMAP §8 同步；工作区可说明。
- 整改方案（按序执行，任一步红即停）：
  1. `make check-modules && make check-duplication && make docs-check`
  2. `make test` + `scripts/gen-test-count.sh --check`
  3. `make bench-check` + `make test-full`（smoke-tui/check-idle-cpu/check-server-e2e）
  4. §5 矩阵逐行点名（门测命令 + 通过数 + 日期，回写 §5 对应行）
  5. 复核每刀新增门测名单（≥1 项/刀，有名单 + 全绿）
  6. ROADMAP §8 同步 + 本文件状态更新（作者显式授权后提交，`feat(tui): …`）
  7. worktree/分支清理确认（`git worktree list`、`git branch -vv`）
- 涉及范围：全仓只读验证 + 文档同步。
- API/架构调整：无。
- 实现顺序：最后。
- 前置依赖：T0–T13 全部完成标准达成。
- 测试与验证：本刀即验证（命令与通过数留痕：通过/失败/跳过）。
- 性能要求：bench 全绿；空闲 CPU 门禁保持。
- 兼容性/迁移影响：本刀只验证。
- 完成标准：7 步全绿 + 矩阵无红 + 工作区可说明。

## 4. 依赖与风险登记

| 风险 | 影响任务 | 缓解 |
|------|----------|------|
| core 反哺 worktree 长期不合，基线漂移 | N12 | 一次一 worktree；合前查 main 干净；即用即删；漂移先停后问（AGENTS §7） |
| 大文件拆分引入回归 | N5/N6 | 门测零修改全绿前置；无环脚本先验；一刀一文件全串行 |
| 垫片删除误伤调用方 | N2 | 先 grep 全仓调用方；删转发前门测绿；REMOVAL_IN 版本书面 |
| CONTRACT 并发互踩 | N7/N8/N9 | 章节锁（N7 runtime 章、N8 permission 章、N9 provider 章）；措辞符合 N1 口径 |
| 文档多头回潮 | N1 | 本文件 + ROADMAP 双单源；余档顶部档案声明 + `docs-check` 链接门 |
| 性能门误报（共享机负载） | N10 | `bench-repeat.sh` 3 轮取最优；采样窗 300ms；真回归每轮红 |

> 合并注（2026-09-30 main d5aa428 T0-T14 lane 并入）：以下为 TUI T0-T14 lane 原文，单源归属见本文件头 + ROADMAP §8 双行；N-series 为内核执行单源，T-series 为 TUI 专项单源附录。

| core 图像/分词/DNS 面缺失 | T6、T9、T12（worker 视裁决） | T0 先审计存在性；缺则 worktree 反哺排队，不在仓内第二套实现 |
| 结构拆分引入渲染回归 | T3、T4 | 门测零修改全绿前置；PTY 基线先立后拆（Wave 2 入口子集 + Wave 6 全量） |
| view 合并改错审批语义 | T4、T10 | T4 只做展示合并，判据仍经 permission 单源；T10 fail-closed 探针锁 |
| 新 picker/搜索键位冲突 | T5、T8、T9 | T8 在 T5/T9 之后；键位矩阵进 CONTRACT |
| 主题默认开引发视觉回归 | T7 | 两阶段版号；QuantGate 先告警后强制；PTY 像素场景锁 |
| 文档多头回潮 | T1 | 本文件 + ROADMAP 双单源；余档顶部档案声明 + `docs-check` 链接门 |
| CONTRACT 并发互踩 | T2–T11 | 章节锁（T2 脏区/循环章、T3/T4 视图章、T5–T11 功能章）；措辞符合 T1 口径 |

## 5. 覆盖矩阵（问题→任务→验收标准）

| 问题 | 任务 | 验收标准 |
|------|------|----------|
| W-T2 未合入 | W1 | T2 全绿；分支清零；ROADMAP §8 记一行；矩阵名实对齐 |
| W-M14 未合入 | W2 | `test-server` 绿（含 `test_http`）；三方合手工完成；ROADMAP §8 记一行 |
| W-pin 不一致 | W3 | pin 检出一致；B 线去留书面 |
| W-卫生残留 | W4 | 空目录消失；gate-tmp 清零；分支打 tag；CHANGELOG 与 HEAD 一致 |
| E1 | N1 | `docs/shared/` 四件套存在；`make docs-check` 绿 |
| E2 | N1 | D30 仅注销行；Phase 行 D1–D37 一致 |
| E3 | N1 | CHANGELOG 快照与 HEAD 一致 |
| E4 | N1 | 执行入口只剩本文件 + ROADMAP；余档档案声明抽查绿 |
| F1 | N2 | 垫片裁决全去向；guard 故意引用即红 |
| F2 | N3 | `lsp` 全委托；`check-duplication` 绿 |
| F3 | N4 | 双跳每处删/保留书面；guard 绿 |
| D1 | N5 | 6 刀逐刀门测零修改绿；最大文件 ≤800 行或书面保留 |
| D2 | N6 | 分片全绿；单入口保留；红指名到子域 |
| D3 | N9 | 第 4 mapper 门测绿；扩展点书面 |
| P1 | N10 | 进门或 defer 裁决书；口径入 PERFORMANCE |
| S1 | N7/N11 | 恰一次/互斥/计数器/可见标记绿；压力/HeapTrc 进 test-full |
| R1 | N12 | core 已合已清理；本仓零本地扫描器 |
| C1 | N0/N13 | `check-modules` + `check-duplication` 绿保持 |

## 6. 最终验收流程（与 N13 一致，此处为执行口令）

> 合并注（2026-09-30 main d5aa428 T0-T14 lane 并入）：以下为 TUI T0-T14 lane 原文，单源归属见本文件头 + ROADMAP §8 双行；N-series 为内核执行单源，T-series 为 TUI 专项单源附录。

| A1 | T3 | 扇出收敛书面 + 拆分绿 |
| A2 | T4 | 20 行裁决全去向（删/并/保留；其中 geom/sel/status/review 四并回项执行为注释冻结+去向登记，见 view-ruling.md 与 CONTRACT §15；T4 补刀诚实注记） |
| A3 | T4 | 三树一名一定 + CONTRACT 点名 |
| A4 | T4/T3 | 装饰函数单源 + 边界冻结 |
| A5 | T3 | DoRender 自由函数拆分绿 |
| A6 | T3 | 桥行数封顶书面 + 下沉绿 |
| A7 | T4 | 剪贴板单出口 + 公共链门测（`ClipRunChain` 公共化经作曲家链路间接覆盖 + T4 补刀 `copy decide branches` 直测三分支；`RunTimeout` 失败模式兜底见补刀注记） |
| A8 | T4 | 一物一名 + 旧名 deprecated 一版 |
| A9 | T4 | 删版号全定 + guard 绿 |
| C1 | T2 | anim 迁 Full + 旧调用清零 + guard 绿 |
| C2 | T2 | 记因门测绿（窄宽自愈保持） |
| C3 | T2 | LRU 命中门测绿 |
| C4 | T2 | 显传主题门测绿 |
| C5 | T2 | 转发删除绿 |
| P1 | T12 | 全链路实测方法回写 PERFORMANCE（数字待回写，见 §4.4 `[未验证]`；T4 补刀诚实注记） |
| P2 | T12 | resize 合并 + 三重封顶绿（worker 书面 defer，见 CONTRACT §23；T4 补刀诚实注记） |
| P3 | T12 | 场景库 18 全绿 + 像素双轨裁决（≥45 为持续目标，见 CONTRACT §23；T4 补刀诚实注记） |
| F1 | T5 | `@`/picker/非阻塞三绿 |
| F2 | T11 | 注册表 + leaf 两层绿，热更书面 |
| F3 | T6 | 五级门绿 + kitty/上限书面 |
| F4 | T10 | 档位 + hunk + fail-closed 三绿 |
| F5 | T7 | auto/自定义/预览绿，吞吐阈保持 |
| F6 | T8 | leader/重绑/帮助三绿 |
| F7 | T9 | 空/加载/错误三态绿 |
| F8 | T13 | ReducedMotion + fade/▼N 绿或书面 defer |
| F9 | T7 | 探测 + 降级矩阵绿 |
| F10 | T9 | 全局召回 + 回退绿 |
| D1 | T1 | allowlist 重登记 + 档案声明绿 |
| D2 | T1/T12 | 缺口矩阵 + 每刀名单 |
| O1–O6 | T12/T13 | bench/属性/矩阵锁死 |
| B0 | U0 | §0 四数 = 实测 + 脏文件落定 + docs-check 绿 |
| U1 | U1 | `GlobalSearchFetchIds` 有调用点 + 非阻塞/回退/三态绿 |
| U2 | U2 | worker 裁决 + 超时/上限/回退绿 |
| U3 | U3 | 幽灵输入/噪声过滤绿 |
| U4 | U4 | 注册表 + 文档联动门绿 |
| U5 | U5 | O(1) 高度 + 裁剪绿，bench 零回归 |
| U6 | U6 | doctor 分级 + fix 干跑 + 恢复序列绿 |
| U7 | U7 | checkpoint/VTE/fallback 绿 + minimal 裁决书面 |
| U8/S1–S3 | U8 | 场景/快照/实测三绿 + 超越清单进 CONTRACT/README |

## 6. 最终验收流程（与 T14 一致，此处为执行口令）

```sh
make check-modules && make check-duplication && make docs-check
make test
scripts/gen-test-count.sh --check
make bench-check
make test-full
make check-tui-pixels && make check-tui-resize && make check-tui-pty
git status --short && git branch -vv && git worktree list
```

每步记录通过/失败/跳过数；任一步红即停并回写 §5 对应行（格式：门测命令 + 通过数 + 日期）；全绿后同步 ROADMAP §8 与本文件状态，作者显式授权后提交。

## 附录 A 三仓锚点（路径:行，引用不搬运）

- codex：`codex-rs/core/src/tasks/mod.rs:17,285,305,428` turn 任务与取消；`codex-rs/rollout/src/recorder.rs:77,82,900` JSONL 真源与 resume 追加；`codex-rs/app-server-transport/src/transport/mod.rs:25,229,236` 有界 128 与具名 shed；`codex-rs/linux-sandbox/src/linux_run_main.rs:157,290` bwrap 两阶段。
- opencode：`packages/llm/src/route/transport/http.ts:21` + `packages/llm/src/route/framing.ts:19` 两段分离；`packages/core/src/session/input.ts:29,131` admit/promote 双阶段；`packages/opencode/src/session/processor.ts:29` doom 阈值 3；`packages/core/src/session/runner/max-steps.ts:1` 纯文本收尾。
- grok-build：`crates/codegen/xai-grok-shell/src/session/export.rs:3` updates 真源；`crates/codegen/xai-grok-subagent-resolution/src/resume.rs:36,50` 显式请求才校验；`crates/codegen/xai-grok-tools/src/registry/types.rs:309` 取消显式注入；`crates/codegen/xai-grok-sandbox/src/profiles.rs:70,99` 六档与 Off；`crates/codegen/xai-tty-utils/src/runtime.rs:35,53` 永不归还池（拒绝项）；`crates/codegen/xai-workflow/src/journal.rs:47` Journal 可回放。
- 本仓冻结：bridge §6.8 K70 缝（`ILLMDeltaSink`/`ILLMCompletionPush`/`ILLMPumpSubmit`）+ §6.8.2.6 状态机 + §6.6 redact 提案 + D37 调度 + D19/D20 真源。

## 附录 B 审查记录（3 轮 + 并发优化）

- 完整性审查：§1 全行有 N 落点 + §0.5 全分支有 W 落点；W1–W4 + N0–N13 无遗漏依赖；§5 每行有谓词；F1 的 `Move` 位拷贝禁令已补进 N2。W1 的矩阵名实差异与 W2 的 `System.Copy` 疑点已分别进验收标准。
- 一致性审查：W1/W2 与 N5 同文件冲突检查（W1 动 `render/loop/scroll`，N5 动 `session.core/worktree/permission/subagent/turn/provider.http`，零重叠，可并行后串行）；N5 与 N7/N8/N9 同文件冲突，已改为 N5 期间语义刀只冻文字不碰实现；W3 pin 不动与 N12 反哺队列一致（N12 新开 worktree，不复用 B 线）；N4 tui 豁免标注薄装配；N12 与 N2–N11 零文件重叠；D1 的 `tools.lsp 1882` 补进 N5，行数口径与 N5 明细一致。过度设计检查：未新增 test/bench 框架，未引入第 4 真协议生产代码，未扩表面范围。
- 可执行性审查：每刀修改对象精确到文件:行或单元名；验证命令均为 Makefile/scripts 现存目标；完成标准均为可断言谓词。N10 defer 分支有裁决书验收，避免无法验收。
- 并发优化：Wave -1 两刀并行（tui vs server，不同面）+ Wave -0 两刀并行（只读 vs 卫生）+ Wave 2 三刀并行（不同文件）+ Wave 4 三刀并行（章节锁）+ Wave 6 两刀并行；Wave 3/Wave 7 全串行；并发度 2–3，读多写少，写任务窄并发。主仓直写需确认，worktree 隔离为 W1/W2/N12（W1/W2 为现存 worktree 内收敛后合入，N12 新开）。

> 合并注（2026-09-30 main d5aa428 T0-T14 lane 并入）：以下为 TUI T0-T14 lane 原文，单源归属见本文件头 + ROADMAP §8 双行；N-series 为内核执行单源，T-series 为 TUI 专项单源附录。

## 附录 A 三轮自审记录（落盘前已执行，受影响部分已修复）

- 完整性审查：§1 ID（A1–A9/C1–C5/P1–P3/F1–F10/D1–D2/O1–O6）逐行对 §3/§5，
  初稿遗漏 C5 转发壳与 F7 空态验收，已补入 T2/T9；O 系初稿散落正文，已收敛为 T12/T13 锁死项。
- 一致性审查：初稿 T3/T4 并行语义冲突（边拆边改名），已改为文件面并行、语义串行（T3 冻结先于 T4）；
  初稿 T6/T7 core 反哺顺序不明，已改为 T0 审计先行 + worktree 串行排队；初稿 T8 在 T5 之前有键位冲突，
  已调为 Wave 5（T5/T9 之后）；过度设计项（插件热更/全量 LSP）已压为默认关 + 书面 defer，不在本 Plan 实现。
- 可执行性审查：初稿 T2 guard 载体不明，已明确沿现有 `check-modules.sh` 扩展；
  初稿 T12 worker 二选未定，已改为裁决先行 + 缺省建议（子进程隔离）；初稿 T9 索引 feeding 前提不明，
  已明确只读复用 `session.index`、真源不动、无索引回退全量扫；所有任务均有修改对象（文件名前缀级）+
  验证命令（`make test-tui/bench-check/docs-check` 等）+ 完成标准（门测名单 + guard/场景数）。

## 附录 B 反哺候选队列（种子；T0 落定优先级 + worktree 顺序）

- 条件项（T0 确认缺失才进队）：core 图像多格式面（T6）、core 文本分词面（T9 搜索复用判断）、
  core DNS/传输面（T6/T11 如需）、LSP 符号面（T5）、screen-reader/IME 面（T13）、Rhai/脚本面（本 Plan 不用，不进队）。
- 纪律：一次一 worktree，串行排队；合前 main 干净检查；即用即删。

## 附录 C 执行状态（T14 回合记录；2026-09-30 基线对账）

| 任务 | 状态 | 证据或后继前置点 |
|------|------|------------------|
| T0 | 已完成 | `docs/tui/T0-baseline.md` 冻结 99/29/12；`make test-tui` 29套件703/0/0（`tui-reconcile-full.log`） |
| T1 | 已完成 | allowlist 61→99 重登记；`docs/tui/test-gap-matrix.md` 落盘；`make docs-check` 绿 |
| T2 | 已完成 | 脏标Full单源/LRU CAP4/显传主题/反色单源；`test_dirty/loop/render/scroll` 新增门测绿；guard 进 `check-modules.sh`；CONTRACT §14 |
| T3 | 已完成 | `render` 方法拆分 + A4 viewport单源（blockrender转发deprecated）+ A6附件IO下沉img + 桥1800行封顶；CONTRACT §15；29套件703/0/0（`tui-t34.log`） |
| T4 | 已完成 | `docs/tui/view-ruling.md` 20单元裁决 + `view.approval` 泛化真源 + 旧三单元兼容转发deprecated + ClipRunChain公共 + 三树注释冻结 + COMPAT删版号0.2.0 + T4 guard；test_session 153绿 |
| T9 | 已完成（状态机+门测；渲染/键路未接） | nodemodal `TGlobalSearchState` 纯面 + test_session 156/0/0（含新增3项）+ CONTRACT §16 + check-modules 绿；展示/键路装配留后刀 |
| T6 | 已完成 | `TuiImageInspect` 五级门（deny-ext/empty/over-cap/bad-magic/mime-mismatch/broken-image）+ 头探经 core `ImageProbeInfo` + CONTRACT §19 + PRIMARY 保持只读 CLIPBOARD + kitty f=100（core P5 前占位）；`test_img` `inspect-allow-gates` 绿（over-cap 全量分支手动验证，见门测注释） |
| T5(F1-@文件词+picker+非阻塞) | 已完成 | `@`文件词既有（ckFile/csFile/BuildFile/Apply同写出/Rebuild FileNames，`test_complete at-file-recall/at-single-quiet`绿，CONTRACT §17）+ 文件picker纯面（`session.picker`增`TuiFilePickerFilteredIndices/TuiFilePickerGroups/TuiFilePickerMetaText`+`kFilePickerVisRows=6`，复用会话picker过滤/分组/显示/行文本，不复制；预览装配点`SessionViewPickerPreviewRows`）+ ckFile同步内存filter非阻塞语义（注入侧后台glob两态机同族，50ms防抖保持；LSP符号缺进附录B反哺队列）；`test_complete file-picker-filter-preview/file-nonblock-ready`绿 + CONTRACT §25 |
| T7 | 已完成 | 探测`TuiTermProbeOf/CapsOf`+降级矩阵（tmux不降颜色/限OSC）+auto（暗ttGrokNight/亮ttCatppuccinMocha/空回退）+覆写三字段+预览`ColorToHex`+门阶段0书面化默认仍关；`test_terminal` 6/0/0（含新增3项）+CONTRACT §18；`check-modules`绿 |
| T10 | 已完成 | `view.approval` 增沙箱档位面（`TApprovalTier`+名/描述纯函数+`WithTier`+`Make`内填atReadOnly零行为变更+Full重算可读加严+consent三与门保持+permission三档语义保持+REMOVAL_IN 0.2.0同族）+hunk键（只产键不写盘）+`ApprovalFailClosed`探针；`test_session` +3（`tier-switch/hunk-policy-key/fail-closed`）+CONTRACT §22；check-modules 绿 |
| T8 | 已完成 | leader 默认关两键序列（`Leader` + `KeybindLeaderIsPrefix/Match` 纯函数，超时由 keyroute 既有时钟弃 Pending）+ 全量表 `KeybindActionAll` + 反查 `KeybindSpecText/MapText` + 帮助行 `KeybindHelpRows`（既有 modal 壳消费；keyroute 不动，默认键位零变）；`test_input` 12/0/0（含新增3项）+ CONTRACT §20 + check-modules 绿（exit 0） |
| T5剩余（无；T5 已完成，见上） | 已完成 | 本行原为过程性占位，T4 补刀删除以消除与 T5 已完成行的矛盾 |
| T11(F2-slash注册表+leaf) | 已完成 | 注册表（默认关+15内置不变+重名拒绝+内置保护）+ `TStatusRaw→TStatusResolved` leaf 纯面（渲染面经当前主题取色）+ 热更书面defer；`test_slash registry-reject-dup` + `test_statusproc status-raw-resolved` 绿 + `check-modules.sh` 绿 + CONTRACT §21 |
| T12(P1+P2+P3+O1/O5/O6产品化) | 已完成 | resize 16ms合并（`LoopResizeCoalesce`纯函数+loop evResize分支+`CODE888_TUI_RESIZE_MERGE_MS=16`单源；慢tick天然降级+Render尾帧保障）+ mermaid同步渲染三重封顶（`CODE888_TUI_MERMAID_MAX_COLS/ROWS/PIXELS=200/60/48000`单源+渲染入口六分支钳制TooWide落源；worker书面defer）+ PTY 12→18 yaml（`make check-tui-pty`全绿）+ PERFORMANCE §4.4全链路实测方法（数字待回写）+ `test_layout representative-invariants`（6代表+5边界）+ CONTRACT §23；`test_loop resize-coalesce-16ms/mermaid-triple-caps`绿 + `check-modules.sh`绿；defer：worker/45场景全量/全链路数字 |
| T13 | 已完成 | motion `ReducedMotion`开关+RM三静态回退 + anim口呼吸/shimmer短路两处 + `TuiMotionFade`/`TuiNewCountText`纯函数（渲染装配留后刀）+ screen-reader/IME走core反哺队列书面裁决；`test_motion` 7/0/0（含新增2项）+ CONTRACT §24 + UX.md §1.3两项→✓ + check-modules 绿 |

| T14 | 已完成 | 7步全绿：①`check-modules`+`check-duplication`+`docs-check`绿 ②`make test` 63套件2152/0/0 + `gen-test-count --check` PASS ③`bench-check`全断言通过 + `test-full`（smoke-tui全轮/idle 0.000%/server-e2e）④§5矩阵逐行点名（本行+各T行门测名单）⑤每刀新增门测名单（T2:5/T3:0零改绿+A4/A6行为门测经loop/img/T4:K4转发/T5:4/T9:3/T6:1/T7:3/T10:3/T8:3/T11:2/T12:3/T13:2）⑥ROADMAP §8同步（本轮流水行）⑦`git status/worktree/branch`可说明（未提交，见下）；证据 `{SCRATCH}`：`verify.log/t14-make-test.log/t14-bench-check.log/t14-smoke.log/t14-idle.log/t14-e2e.log/tui-regression.log/launch-1.log/launch-2.log`；二进制 `version` 双跑一致 `code888 0.1.0 (phase6)` |

## 附录 D 偏离记录（Deviations）

- 2026-09-30：附录C“未开工”与事实不符（T0–T3已绿），先修订附录C再执行T4；无目标降低。

- 2026-09-30（T4 补刀）：独立审查发现 6 类需书面收敛项（view-ruling 四并回项执行为注释冻结、`TuiCopyDecide` 无直测、`GlobalSearchFetchIds` 无 TUI 直测、§5 矩阵三行口径大于 defer 实际、CONTRACT 节号顺序瑕疵与 T2 附录行缺引用、附录 C 一行 stale），先修订 Plan（§5 三行 + 附录 C/D）再执行；修复：新增 `copy decide branches` 门测并验证 29 套件 728/0/0；`GlobalSearchFetchIds` 记为诚实缺口（零调用点，渲染/键路未接）；无目标降低、无范围扩大。

---

# TUI layout 自适应专项整改 Plan（L-series · 2026-10-01 · 现行单源附录）

> 当前目标：设计好 TUI layout 部分 —— 宽屏 / 高屏 / 窄屏灵活、现代、合理、正确的自适应布局。
> 本章是本次 layout 专项反思的执行单源附录；执行只认本章 + ROADMAP §1.3（M13 深化），进度只认 ROADMAP。
> 主模块恒为 `tui`（registry 行：core.tui + runtime 快照面只读 + session 只读；布局层零 IO）；一次主攻一个模块，
> 本章内各刀按依赖串行，不同文件才并行。实现不 `uses` 对照仓；三仓只做设计对照（codex / opencode / grok-build），证据路径见 L8。
> 基线：`src/code888.tui.layout.pas`（360 行）+ `tests/tui/test_layout.lpr`（11 组）+ `docs/tui/LAYOUT.md` +
> `CONTRACT.md §4` + `ARCHITECTURE.md §3.2/§8` + `WORKBENCH.md §5` + `SESSION-TREE.md §2`，以 2026-10-01 实测为准。
> 结论先行：布局生成已单源（`src/` 唯一装配入口 `session.view.frame.pas:317 TuiLayoutTree`；消费侧只读 rect，未见自算列宽；
> 换行宽度统一 `frame.pas:322 SetWrapWidth(L.Scrollback.Width)`；阈值全走 `CODE888_LAYOUT_*`，消费侧无布局算术硬编码）。
> 根本路线无问题，不替换架构。本章只做文档真相收敛 + 单源加固 + 门测锁死 + 自适应补齐 + 卫生收尾。

## L0. 差距—根因—目标总表（全部有行级证据；不确定标 [未验证]）

| ID | 问题（位置证据） | 根因 | 目标形态 | 任务 |
|----|------------------|------|----------|------|
| G1 | 宽屏可用阈值文档错误：`LAYOUT.md §2.1 L38-40` 写 `W≥105 起可用`，但 `layout.pas:127-136 TuiTrySide` 要求 `SideW≥24 且 MainW=W-1-SideW≥80`，`105→SideW=35/MainW=69<80→False`；`test_layout.lpr:85-87` 锁定 `105/120→False、121→True`；同文件 `§4.6 L190-193` 表写 `≤120 无右栏`，与 105 自相矛盾 | `SideW≥24` 单条件误写成双条件结论；P2-1 修双重标准时正文残留 | 文档阈值统一为 `121`（单列门），`105` 三处（`§2.1`/`§4.4`/`§11.2`）订正；`141-156` 注释数同步为 `141-160` | L0 |
| G2 | `TTuiLayout` 记录定义过时：`LAYOUT.md §3 L66-78` 仅 8 字段，`layout.pas:57-72` 实际 13 字段，多出 `Tree/Workbench/Subview/PadL/PadR`；纵向和公式文档写 `Status/Composer/Hint + TopPad = H`（L83，未提 Scrollback 与 Workbench 容器），实现为 `TopPad+Scrollback+Hint+Workbench=H`（容器）或 `TopPad+Scrollback+Status+Composer=H`（降级），门测 `test_layout:131-136,334-337` 锁实现公式 | Workbench（S19）/左树/子视图落地后 §3 未回写 | §3 记录定义补全 13 字段 + 双模式纵向和公式 + 容器内 `Composer/Status/Subview` 归属；`ARCHITECTURE.md §3.2 L88-94` 四行分区补 `Side/Tree/Workbench/Hint/TopPad`，`§8 L274-290` 子系统表增 `code888.tui.layout` 行 | L0 |
| G3 | `Workbench` 高公式文档漏 4 行：`WORKBENCH.md §5 L120-124` 写 `Height=输入+1(状态)+子视图`，实现 `layout.pas:49 kWorkbenchFrames=边框2+状态1；:260 LWBH=LInput+3+1(tabbar)+LSubH；:263 BottomH=LWBH+Hint`，即 `Input+3+1+Sub` 外加 `Hint=1`；`test_layout:162` 锁 `120×24+1行→WB=8(=1+3+1+3)`；上界文档只写 `kWorkbenchMaxH`，实现 `:149-156,:167-170` 为 `min(H div 3,12)-frames-tabbar-1` 双重钳制；另 `WORKBENCH.md:123` 写 short 档“输入+状态行”2 行 vs `LAYOUT.md:45` + 实现 `:252-253` short 合并 1 行 | 两文档各写一半，实现公式只以代码+门测为准 | WORKBENCH §5 公式订正为实现公式（含边框/切换条/Hint、`H div 3` 取小、short=1 行）；`LAYOUT.md` 头状态 `设计 v2 2026-08-09` 更新，`§12 Q1` 拖拽自滚问题关闭（t13m 已落地） | L0 |
| G4 | slash 位置两文档直接相反：`LAYOUT.md §5.2 L251-253` 覆盖 scrollback 底部 2 行弹出层（不占 rect）vs `WORKBENCH.md §4 L109-113` 内嵌工作台（括号明写修正 §5.2，覆盖层留给 SessionPicker）；`layout.pas` 无 Slash 字段，`test_layout` 无位置断言 | 修正单向写入 WORKBENCH，LAYOUT 未同步 | 以实现真相裁决一处为准（读 `session.frame/subview` 实现后定），另一处改为“见主源”单向引用；本章不预设立场 | L0 |
| G5 | 主列最小宽双定义：`layout.pas:133 TuiTrySide` 用毛宽 `MainW=W-1-SideW≥80`（不扣 Pad），`:212-213 TuiColumnBudget` 用净宽 `LRailCap=LLeft-1-80-2*Pad`（扣 `2*PadNormal=4`），注释 `:210-211` 自称净宽；实例 `W=121 无树` 单列 `Side=40` vs 预算 `Side=36`；且 `TuiLayoutTree:345-348` 在 `TreeW=0` 时直接回退 `TuiLayout`，丢弃预算侧值，“预算单源”在该分支不成立 | 单列门与三列门各写一遍主列定义；回退分支走捷径 | 冻结其一（默认净宽，即预算口径；若作者裁决毛宽则两处同改），`TreeW=0` 分支改为消费预算 `SideW`（或书面证明两分支逐字节等价并加门测）；`§4.6 L183` 公式与实现注释同字 | L1 |
| G6 | 命中列基准不一致（事实，非建议）：`session.view.coord.pas:98-133 LocatePos(AX-ALeftX)`，6 处传主列左缘（`hover.pas:191-192,224,322-323,430-431`、`pointerctl.pas:416,506,887`、`nodemodal.pas:823-826`），3 处取缺省 0（`pointerctl.pas:832-838 LocatePos`、`hover.pas:279-280 HoverStrip`、`hover.pas:328-329 NodeHover 全高循环`）；另 `hover.pas:191-198` 同一函数内 `LocatePos(...,ALeftX)` 得逻辑 `LCol`，但 `198 SessionHoverLinkAt(ASpans,LRow,AX)` 用原始 `AX`（buffer 列），`state.pas:1026-1035` 直接比 `ColStart/ColEnd` 无换算 | 左缘换算靠调用方自觉，无单源守卫 | 命中入口统一收 `ALeftX`（缺省 0 的三处要么显传要么书面证明同系），链接命中统一用逻辑列；`FMainX`（`session.pas:2462` 逐帧落账 + `936,946` 指针注入）与 `ALeftX` 参数链二选一（保留参数链、缓存仅作诊断，或反之并给出理由） | L1 |
| G7 | 宽度钳制不连续 + 阈值不一（事实）：wrap 非法宽回退 `scrollback.layout.pas:73-74,143-144` / `model.pas:111-112`（`≤0→100`），而 `frame.pas:146-151 SessionViewWrapWidth` 仅 `Dec(1)`，`W=0/1+scrollbar→0/-1→100` 跳变；`frame.pas:220-222 LW:=Width-8 clamp 16` 小宽反抬；`MainW<0→0` 有钳（`:282-284`）但 `Side/Scrollback` 高未在 Make 前钳制；窄自愈三阈值并列（`loop.services:355-359 <2`、`state.pas:762 <16×<8`、`sessiontree.view:317 <8`）；硬编码散落（`frame:331 kMaxW=56`、`modal:104-105,155-156,197-198 56/9`、`panel:308-309 64`、`picker:183-184 64`、`review:196-197 76` 等，单源外字面） | 各层各自 fail-closed，缺少布局层统一钳制契约 | 布局层冻结：非法尺寸回退 vs 连续钳制的选择表（wrap/Modal/折叠摘要各一行），窄阈值统一或书面三分工，布局拥有字面全部进 `CODE888_LAYOUT_*`（modal/overlay 槽位纳入布局常量表，对齐 grok `LayoutConfig` 思想但只收几何槽位） | L1 |
| G8 | 门测缺口（承诺未钉住）：short 合并行 40 列分界（`§2.4`，`test_layout:50-51,74` 仅断高/位）；面板栈规则（`§4.1` Budget→Context→Tools、最小宽24/最小高、1 空行分隔、空数据隐藏、标题样式，`test_layout` 零覆盖）；`PanelsVisible` 单布尔语义（layout 仅收 `SideWanted`）；`TestScan` 缺 `Composer/Side、Hint/Side、Workbench/Side、Status/Workbench、Subview/Side` 不重叠；`Tree=0` 预算36 vs 装配40 分歧无门测；代表锁无 `80×24` 经典单点；左树列内几何（`SESSION-TREE §2.1 x=2/4/6、chrome 4行、y=5首行`）无门；折叠阈值/slash/sticky/焦点/选区/鼠标/composer 逆映射在 `test_layout` 零覆盖（是否在 `test_session` 有覆盖[未验证]） | 门测随刀追加，无矩阵规划 | L2 逐项补门（清单见任务节；凡在 `test_session` 已覆盖的改为双向引用，不重复建门） | L2 |
| G9 | 像素/resize/PTY 不驱动真布局：`check-tui-pixels.sh`（80×24/120×40/200×50）、`check-tui-resize.sh`（80→120→200→80）用 printf 假盒断 `╭/mermaid/Copy Source/file://`；`tests/tui/pty` 尺寸类（`pixels-*/resize-*/reflow-narrow-20×10/reflow-max-300×60`）assert 仅 `contains/first_line_contains`，无 `Side/Tree/Workbench/TopPad/Hint` rect 断言；`bench_tui.lpr` 零 `TuiLayout/TuiColumnBudget/TuiTrySide` 引用，无布局吞吐门 | 回归停在存活级，未到几何级 | PTY 加 `layout-rect` 断言（3 代表尺寸 × 有/无树 × 有/无右栏，断 `Tree 0-or-32/Side 只缩不涨/纵向和/底贴屏`）；`bench_tui` 增 `layout-assemble` 项（O(1) 算术等价 + 全尺寸扫描耗时上限，不做 wall-clock 阈值比较，只做零回归上限，防 flaky 写法见 U5 注释） | L2/L5 |
| G10 | 浮层几何双家族：`tui.modal.pas:74 ModalGeom`（8 处同形调用）vs `session.view.geom.pas:46,59,72 BoxWidthX/CenterBox/BottomBox`，另有 `session.export.pas:118,504 SessionExportModalGeom` 第三处、`frame.pas:220-222 LW` 第四处；截断两口径并存（显示列 `ClipToWidth` 约 9 处 vs 字节 `Copy` 5 处：`panel.pas:98`、`frame.pas:175`、`slash.pas:167,174,181`） | 按位置各立一名，宽度钳制未单源 | 浮层定位收敛为一源（`ModalGeom` 或 `CenterBox` 二选一，另一处一行转发 + deprecated），截断统一显示列口径（字节 Copy 五处迁移），`Modal BoxW/X/LVis/Y` 四钳 + `.min(area)` 收尾（抄 grok `compute_modal_dims` 形态，拒绝其 crate 路径） | L3 |
| G11 | 窄屏只有隐藏、无覆盖抽屉：narrow/short 右栏/左树整体隐藏正确，但无 peek 能力；opencode 窄屏 `absolute` 暗色遮罩抽屉（`session/index.tsx:1343-1352`）可借形态；codex 宽/窄双 Renderable（`theme_picker.rs:142,146,237,253,401-404`）证明同一面板窄屏应给 Narrow 变体而非硬压缩 | 最小交互面正确，但窄屏能力少一档 | 窄屏加 `overlay` 一档：树/面板以全屏 dim 遮罩抽屉覆盖（不挤主列，不进 Tab 环，Esc 关），宽屏 inline 保持；`kSideMinW=24` 保持（拒绝 opencode 固定 42 与单一 `width>120` 一刀切） | L4 |
| G12 | 行数固定 6、不随视口：文件 picker `kFilePickerVisRows=6`、全局搜索 `GlobalSearchVisible` 默认 6 行，与 grok `file_search/dropdown.rs:42 visible_rows=area.height` + `overlay_list.rs:27 60% cap + 42-50 visible/scroll_offset` 同源思想相悖；codex `desired_height(width)` 先量后画契约（`renderable.rs:16-18`）本仓只有 scrollback 级 `ScrollbackDesiredHeight`，无帧级 modal/overlay/picker 高度期望 | 固定行数简单可靠，但高屏浪费、矮屏溢出 | 行数视口驱动：`height/visible/scroll_offset` 同一 `(len,selected,area)` 推导（抄 grok 同源派生，拒绝 nucleo/matcher 部分）；帧级 `DesiredHeight` 纯函数（O(1) 算术等价证明，不测 wall-clock） | L4 |
| G13 | resize 只有合并、无宽高分流：loop 侧 `CODE888_TUI_RESIZE_MERGE_MS=16` 合并正确（同 grok `RESIZE_DEBOUNCE=16ms`），但布局层无缓存、无 Case 区分 —— 高度变化也触发 `SetWrapWidth→RecomputeAll` 全量重排（`model.pas:109-117→RecomputeTotal` 双循环 + 逐行 grapheme 扫描）；grok `prepare_layout Case1(变宽全重建)/Case2(脏高增量)/Case3(快路径) + ScrollAnchor`（`mod.rs:1318,1339,3405`）+ codex `overflow scroll(y)` 尾滚思想未吸收 | 帧预算只覆盖动画/合并，未覆盖重排语义 | 布局层冻结宽高分流：变宽→重算 wrap + 重钉逻辑行锚点；仅变高→保持偏移、不重排 wrap；`repin` 单一契约（宽变重钉逻辑行、高变保持偏移、modal 居中钳制）；layout 层自身保持无状态，状态（cache/width/anchor）仍在调用方，布局只给纯判定 + 钳制 | L5 |
| G14 | 高屏收益弱：tall 仅 `TopPad=1 + Subview` 放大（`layout.pas:248-249,164-177`），可视行缓存/折叠摘要行数不随高度放大；`TuiWorkbenchInputLines/TuiSubviewLines` 同算 `min(H div 3,12)` 两次；`TuiLayoutRailW` 对外公开但 `src/` 内调用仅 `329,351`；`TuiSideRailW` 单行 min 公开；`ScrollbackDesiredHeight` 仅加法；`SessionViewWrapWidth/ScrollRegion/ScrollTrack/WorkbenchActive/NavTickCell` 等 3-7 行薄包装散在 frame/panel/tree | 薄抽象低害，但高屏策略缺一等输入 | 本章只做：双函数上限合并（一次算 `min(H div 3,12)`）、`RailW` 可见性裁决（内部化或书面保留公开理由）、薄包装保持不动（拒绝为复用而复用）；tall 收益（可视行/折叠摘要随高度）书面 defer，列为超越机会，不在本章实现 | L6 |
| G15 | 死码与名碰撞：`kComposerH`（`layout.pas:43`）全仓零读；`TColumnBudget.MainX` 恒 0（`197-198` 置 `0/AWidth`，`TuiLayoutTree:345-351` 只消费 `TreeW/SideW`，`SideX/MainW` 无消费者）；`PadL/PadR` 只写不读（`268-277` 赋值，`src/` 无消费，换行走 `Scrollback.Width`）；三 `*.layout.pas` 同名零复用（屏分区 / wrap行号 / mermaid rank盒，仅名字碰撞） | 容器化/三列演进残留 + 命名未隔离 | 死码删除或书面保留（`kComposerH` 删；`MainX/SideX` 删或注明诊断用途；`PadL/PadR` 要么接线要么删并同步门测）；三 layout 文件头注释隔离（不共享代码，不改名，若改名需 deprecated 一版） | L6 |
| G16 | 超越机会（已验证强项，不回退）：全尺寸属性测试 `W20-300×H5-60`（三仓均无；codex 仅单例快照，opencode sidebar 零单测，grok 测多但分散）；纯函数布局 + 单装配入口；弹性栏宽 `min(W div 3,44)≥24` + 导航优先仲裁；折叠与虚拟滚动正交（TotalRows 不变 + 前缀 O(1)）；选区三态枚举编译期防漂移 + 坐标纯函数 | — | 产品化 + 文档化 + bench/PTY 锁死：代表锁（T12 O1 已有）+ PTY rect 断言 + layout bench 上限 + CONTRACT/ARCHITECTURE 回写，不回退 | L2/L5/L7 |

三仓对照结论（AGENTS §0.3；实现不 uses 对照仓）：
借鉴（形态抄、路径拒）：codex `side_by_side_layout_widths→Option<(list,side)>`（`list_selection_view.rs:96-110`，阈值就近命名）+
宽窄双 Renderable（`theme_picker.rs:142,146,237,253,401-404`）+ `desired_height(width)` 先量后画（`renderable.rs:16-18`）+
overflow 尾滚（`rendering.rs:344-345`）；opencode 窄屏 absolute 遮罩抽屉（`session/index.tsx:1343-1352`，只借形态不借 `width>120/42` 魔法数）；
grok `compute_modal_dims` 最终 `.min(area)` 钳制 + `0..70` 窄扫回归（`modal_window.rs:576-583,1308`）+ overlay 高/可视/滚动同源派生
（`overlay_list.rs:15,27,42-50` + `dropdown.rs:17,42,96`）+ `LayoutConfig` 几何槽位显式化（`config.rs:168,231`）+
`16ms debounce + Case1/2/3 + ScrollAnchor`（`event_loop.rs:34,2369` + `scrollback/state/mod.rs:1318,1339,3405`）。
拒绝：opencode 单一 `width>120`（`index.tsx:270`）+ 魔法数散装（`270,278` + `sidebar.tsx:30` 两处 42）；
codex 按终端型号限行重放（`resize_reflow_cap.rs:52`，自有虚拟 transcript 不跟）；grok selection 与布局耦合的隐式全局
（`text_selection.rs:1-10`）+ clipboard 直写 stderr 进布局（`clipboard.rs:343,359`，与列几何正交）。

## L1. 实施顺序总览（依赖×风险×收益；串行链最短，写任务窄并发≤2）

```text
Wave A  L0 文档真相收敛（docs only，4 证并行读、串行写）
  → Wave B  L1 列预算单源 + 命中基准 + 钳制契约（layout/coord/hover/frame/version，单刀串行）
  → Wave C  L2 门锁 + L3 浮层单源（L2 tests/tui + yaml/bench；L3 modal/geom/export/panel；文件不重叠可 2 并行，语义 L2 先合）
  → Wave D  L4 窄屏抽屉 + 视口驱动行数（nodemodal/modal/picker/search，同域串行）
  → Wave E  L5 宽高分流 + repin + bench 上限（layout/frame/loop.services + bench_tui + PTY，单刀串行）
  → Wave F  L6 卫生收尾（dead code/可见性/命名隔离，单刀串行）
  → Wave G  L7 总验收（只读验证 + ROADMAP §1.3/§8 同步提案 + docs-check）
```

排序理由：文档真相先行防返工（G1-G4 阻塞一切引用）；单源正确性先于门测（G5-G7 不定则门测无判据）；
门测先于自适应（G8-G9 锁死现状再加 L4/L5 行为）；浮层单源与门测文件正交可并行；卫生收尾最后（删码需全部绿为前提）；
tall 收益书面 defer（G14）不进本章实现。单模块纪律：跨 `session.index/permission/runtime` 只允许只读复用与文面同步，禁业务逻辑外溢；
core 反哺零新增（布局槽位已够；若 L1 钳制需 core 面，先改 registry + bridge §4，本章默认不触发）。

## L2. 任务明细（问题→整改任务→验收标准）

### L0 文档真相收敛（前置：无；主模块：docs，tui 面；零行为变更）

- 问题：G1 + G2 + G3 + G4。
- 根因：S19/S20/三列/左树落地后设计文档未回写；修正单向写入 Compensation。
- 目标形态：`LAYOUT.md §2-§4` 与 `layout.pas + test_layout` 逐字一致；`WORKBENCH.md §5` 公式 = 实现公式；
  slash 主源唯一；`ARCHITECTURE.md §3.2/§8` 与 CONTRACT §4 同构；`105/156` 残留清零。
- 整改方案：
  1. `LAYOUT.md §2.1`：`W≥105` 改 `W≥121`（注明双条件算术：`105→35/69` 反例），`§4.4`/`§11.2` 同改；
     `layout.pas:349` 注释 `141-156` 改 `141-160`（与 `W-117=44→161` 到顶一致）。
  2. `LAYOUT.md §3`：记录定义补 `Tree/Workbench/Subview/PadL/PadR` + 双模式纵向和公式（容器/降级）+
     容器内 `Composer/Status/Subview` 归属 + `Hint` 在容器外；生成函数签名改为
     `TuiLayout(W,H,SideWanted,InputLines)/TuiLayoutTree(W,H,Side,Tree,InputLines)` 现行形。
  3. `WORKBENCH.md §5`：公式改为 `WB = Input + 3(边框2+状态1) + 1(tabbar) + Sub`，`Bottom = WB + Hint`，
     `Scrollback = H - TopPad - Bottom`，上界 `min(H div 3,12)-frames-tabbar-1`，short = 1 行；
     `LAYOUT.md` 头状态更新（v2→现行日期快照），`§12 Q1` 关闭（t13m 已落地）。
  4. slash 主源裁决：读 `session.frame/subview` 实现后二选一（覆盖层 vs 内嵌），败方改为单向“见主源”引用，
     不留双定义；`ARCHITECTURE.md §3.2` 补五区 + `§8` 增 `code888.tui.layout` 行。
- 涉及范围：`docs/tui/LAYOUT.md/WORKBENCH.md/ARCHITECTURE.md` + `docs/tui/SESSION-TREE.md` 引用行（如需）；
  不碰 `src/tests/bench/scripts`。
- API/架构调整：无。
- 实现顺序：Wave A 首刀。
- 前置依赖：无。
- 测试与验证：`make docs-check` 绿；`grep -rn "105" docs/tui/LAYOUT.md` 零命中（105 端口号等无关命中需人工排除）；
  `grep -rn "141-156" docs/tui src` 零命中；`TTuiLayout` 字段名在 §3 与 `layout.pas:57-72` 逐个对齐（人工点名）。
- 性能要求：无。
- 兼容性/迁移影响：纯文档；外部链接保持（只改字不改名）。
- 完成标准：G1-G4 逐项闭环（一项一谓词）；`docs-check` 绿。

### L1 列预算单源 + 命中基准 + 钳制契约（前置：L0；主模块：tui；单刀串行）

- 问题：G5 + G6 + G7。
- 根因：单列门与三列门各写一遍主列定义；命中换算靠调用方自觉；各层各自 fail-closed。
- 目标形态：主列定义唯一（默认净宽）；`TreeW=0` 分支消费预算；命中统一收 `ALeftX`；布局钳制选择表书面 + 实现同字。
- 整改方案：
  1. 主列口径二选一冻结（默认净宽：`TuiTrySide` 改为 `LLeft-1-80-2*Pad` 口径，与预算 `:212-213` 同式；
     若作者裁决毛宽则反向改预算 + 注释，两处必须同字）。`TuiLayoutTree:345-348 TreeW=0` 分支改为
     `TuiLayoutRailW(W,H,Bud.SideW)`（不丢弃预算），或提交逐字节等价证明 + 门测（L2）锁定。
  2. 命中统一：`pointerctl.pas:832-838`、`hover.pas:279-280,328-329` 三处显传 `ALeftX`（或书面证明同系并加断言）；
     `hover.pas:198` 链接命中改用逻辑列 `LCol`；`FMainX` 与参数链二选一（默认保留参数链，`FMainX` 降为诊断，
     或反之并更新全部调用点 + 注释 `render.row.pas:29/render.pas:161/session.pas:299` 三处 `32` 注释）。
  3. 钳制契约：`SessionViewWrapWidth` 非法宽连续化（`W≤1+scrollbar` 钳 `1` 而非跳 `100`，或书面保留跳变并加门测）；
     `frame.pas:220-222 LW` 改连续钳（`max(内容,1)`）；`Side/Scrollback` 高在 Make 前钳制；窄阈值三分工书面
     （`<2` 事件层 / `<16×<8` 内容层 / `<8` 树层）或统一；布局拥有字面（56/64/76/20/6 等）全部进 `CODE888_LAYOUT_*`
    （改值先改 pin，见 version CONTRACT §5）。
- 涉及范围：`src/code888.tui.layout.pas` + `src/code888.tui.session.view.coord.pas` +
  `src/code888.tui.session.pointerctl.pas` + `src/code888.tui.session.view.hover.pas` +
  `src/code888.tui.session.view.frame.pas` + `src/code888.version.pas`（如增常量）+ `docs/tui/LAYOUT.md §4` 公式同步。
- API/架构调整：`TuiTrySide/TuiColumnBudget/TuiLayoutTree` 语义冻结（签名不变，行为以净宽为准）；
  `SessionViewLocatePos` 调用规约书面化（`ALeftX` 必传）；`CODE888_LAYOUT_*` 只增不改值（改值走 pin 流程）。
- 实现顺序：Wave B，L0 之后单刀串行。
- 前置依赖：L0（公式措辞符合 L0 口径）。
- 测试与验证：`make test-tui` 绿（含 L2 新增 `budget-vs-assembly` 与命中列基准门测）；`scripts/check-modules.sh` 绿；
  `W=121/130/141/152/161` 五档 `Tree/Side/Main` 点名（`152→32/35/84` 保持）。
- 性能要求：`bench-check` 统一句（阈值见 `scripts/bench-check.sh` + `PERFORMANCE.md §4.1`）；布局本身 O(1) 不新增热路径。
- 兼容性/迁移影响：`W=105-120` 行为不变（本就无右栏）；`W=121` 无树档 `Side 40→36` 若走净宽会有 4 列变化，
  属 bug 修复，需在 CONTRACT/CHANGELOG 行注明（行为变化 1 条，见 L7）。
- 完成标准：G5-G7 每条有门测（新增 ≥1 有名单）；`TreeW=0` 分支不再丢弃预算（门测锁定）。

### L2 几何门锁（前置：L1；主模块：tests/tui + pty/bench 测试面；与 L3 文件并行）

- 问题：G8 + G9 + G16（锁死部分）。
- 根因：门测随刀追加，无矩阵规划；回归停在存活级。
- 目标形态：`test_layout` 覆盖短合并行/面板栈开关/缺失 disjoint/预算一致/经典点/树列几何；PTY 有 rect 断言；bench 有装配上限。
- 整改方案（只增门测，不改 `src` 语义；凡 `test_session` 已覆盖的改为双向引用）：
  1. `test_layout` 增：short 40 列分界（`❯+输入优先/右侧state缩略/<40只留❯` 按实现真相断言或转 `test_session` 引用）；
     面板栈（Budget→Context→Tools 顺序、最小宽24、空数据隐藏；标题样式转渲染门测引用）；
     `PanelsVisible=false→SideW=0` 语义门；`TestScan` 补五组 disjoint
    （Composer/Side、Hint/Side、Workbench/Side、Status/Workbench、Subview/Side）；
     `Tree=0` 预算一致性（`TuiColumnBudget(W).SideW == TuiLayoutTree(W).Side.Width` 全 W 扫描）；
     `80×24` 经典单点进代表锁；左树列内几何（x=2/4/6、chrome 4行、y=5首行，有实现才断言否则记 [未验证]）。
  2. PTY `layout-rect`：3 代表尺寸（80×24 / 152×24 / 200×50）× 树开关 × 右栏开关，
     断 `Tree 0-or-32/Side 只缩不涨/纵向和/底贴屏`（真 TUI 帧，非 printf 假盒；假盒场景保留但注明非几何门）。
  3. `bench_tui` 增 `layout-assemble`：`TuiLayout/TuiLayoutTree/TuiColumnBudget` 全尺寸扫描耗时上限
    （只做零回归上限，不做跨机 wall-clock 比较；写法仿 U5 算术等价注释防 flaky）。
- 涉及范围：`tests/tui/test_layout.lpr` + `tests/tui/pty/*.yaml`（新增 layout-rect 组）+
  `benchmarks/tui/bench_tui.lpr` + `scripts/bench-check.sh`（如增阈值）+ `docs/tui/test-gap-matrix.md` 同步。
- API/架构调整：无公开 API 变更（测试面为主）。
- 实现顺序：Wave C，与 L3 文件并行（不同文件；合前 L1 必须绿）。
- 前置依赖：L1。
- 测试与验证：`make test-tui` 绿；`make check-tui-pty` 全绿；`make bench-check` 绿；
  缺口矩阵逐行点名（门测名 + 通过数 + 日期回写矩阵）。
- 性能要求：bench 统一句；全尺寸扫描门测耗时进基线记录（只记录不设硬阈，或设宽松上限防回归）。
- 兼容性/迁移影响：零行为变更。
- 完成标准：G8 清单每条有门测或双向引用；G9 PTY rect + bench 上限绿；G16 锁死项不回退。

### L3 浮层几何单源 + 截断口径（前置：L1；主模块：tui；与 L2 文件并行、语义 L2 先合）

- 问题：G10。
- 根因：按位置各立一名。
- 目标形态：浮层定位一源；截断统一显示列口径；Modal 收尾 `.min(area)`。
- 整改方案：
  1. `ModalGeom` vs `CenterBox/BottomBox` 二选一（默认 `ModalGeom` 为源，`BoxWidthX` 系一行转发 + deprecated；
     若裁决反向则反之；`SessionExportModalGeom` 并入裁决，三处归一）。
  2. 截断统一显示列口径：`panel.pas:98`、`frame.pas:175`、`slash.pas:167,174,181` 五处字节 `Copy` 改
     `ClipToWidth/TruncateToWidth`（`geom.pas:84-114` 系），混合口径（`sessiontree.view:253-254`、`view.modal:57`）保持。
  3. Modal 收尾加 `.min(area)`（抄 grok `compute_modal_dims` 形态）+ `0..70` 窄扫回归门测（抄其 `1308` 形态）；
     `frame LW` 并入同一钳制表（L1 已改则此处引用）。
- 涉及范围：`src/code888.tui.modal.pas` + `src/code888.tui.session.view.geom.pas` +
  `src/code888.tui.session.export.pas` + `src/code888.tui.session.view.panel.pas` +
  `src/code888.tui.session.view.frame.pas` + `src/code888.tui.slash.pas` + CONTRACT 注记 + 门测。
- API/架构调整：文件名不变；旧入口保留一版 deprecated 转发 + `REMOVAL_IN 0.2.0`（与 T4 同版号族）；
  新签名不变。
- 实现顺序：Wave C，与 L2 并行（文件不重叠；语义合前需 L2 绿）。
- 前置依赖：L1。
- 测试与验证：裁决表行行有去向（删/并/保留）；`make test-tui` 绿；guard 故意引用旧口即红（如有 guard 位）。
- 性能要求：bench 统一句。
- 兼容性/迁移影响：旧名一版转发；调用点零改动（Pascal 别名透明）或逐点迁移（≤8 处）。
- 完成标准：G10 三项全去向；窄扫回归绿。

### L4 窄屏抽屉 + 视口驱动行数（前置：L2/L3；主模块：tui；同域串行）

- 问题：G11 + G12。
- 根因：最小交互面正确但窄屏少一档；固定行数简单但不随视口。
- 目标形态：窄屏 overlay 抽屉（树/面板 peek）；行数视口驱动；帧级 DesiredHeight。
- 整改方案：
  1. 窄屏抽屉：`Tree/Side` 在 narrow/short 下以全屏 dim 遮罩抽屉覆盖（`position=absolute` 全屏 + dim，
     形态借 opencode `index.tsx:1343-1352`，拒绝其 `120/42` 数值）；不挤主列，不进 Tab 环（沿用 `LAYOUT.md §6`
     面板无焦点），Esc 关（D36 modal 优先）；宽屏 inline 不变；`PanelsVisible` 单布尔保持（拒绝双层 `auto/hide`，沿用 §4.4 订正结论）。
  2. 视口驱动：picker/搜索 `height/visible/scroll_offset` 同一 `(len,selected,area)` 推导
    （借 grok `overlay_list/dropdown` 同源思想；`kFilePickerVisRows=6/GlobalSearchVisible=6` 改为缺省值而非硬顶，
     上限走 version 单源）；帧级 `DesiredHeight` 纯函数（O(1) 算术等价，不测 wall-clock）。
  3. 窄变体：同一面板窄屏给 Narrow 变体（借 codex `Wide/Narrow Renderable` 思想；不是硬压缩同一组件）。
- 涉及范围：`src/code888.tui.session.nodemodal.pas`（或新 overlay 视图，超 800 行则拆）+
  `src/code888.tui.session.view.modal.pas` + `src/code888.tui.session.picker.pas` +
  `src/code888.tui.session.view.picker.pas` + 搜索可见面 + `docs/tui/LAYOUT.md §4` + CONTRACT §4 同步。
- API/架构调整：新增 overlay 查询/装配过程；既有 inline 行为不变；`keybinds` 不新增（沿用 Esc 关）。
- 实现顺序：Wave D，L2/L3 之后串行。
- 前置依赖：L2、L3。
- 测试与验证：抽屉开/关/Esc/窄屏不挤主列门测；视口驱动往返门测（6 行缺省 + 高屏放大 + 矮屏收缩）；
  `make test-tui + check-tui-pty` 绿。
- 性能要求：overlay 只在 narrow 激活；宽屏零成本（门测断言）。
- 兼容性/迁移影响：窄屏新增一档能力（只增不改）；宽屏行为零变；默认开关显式开（抽屉平时关闭）。
- 完成标准：G11/G12 门测绿（新增 ≥1 有名单）；窄屏主列宽度与无抽屉时逐字节一致（抽屉关闭态）。

### L5 宽高分流 + repin + bench 上限（前置：L4；主模块：tui；单刀串行）

- 问题：G13 + G9（bench 部分）+ G16（产品化部分）。
- 根因：帧预算未覆盖重排语义。
- 目标形态：变宽重算 / 仅变高不重算；`repin` 单一契约；layout bench 上限绿。
- 整改方案：
  1. 宽高分流契约（布局层无状态，只给纯判定）：`WidthChanged→重算 wrap + 重钉逻辑行锚点`；
     `HeightOnly→保持偏移、不重排 wrap`（借 grok Case1/2/3 + ScrollAnchor 思想，拒绝其 crate 路径与线程模型；
     状态仍在调用方 `model/viewport`，布局只给 `WidthChanged/HeightOnly` 判据 + 钳制）。
  2. `repin` 单一契约：宽变重钉逻辑行、高变保持偏移、modal 居中钳制（三者同一 `area/anchor` 输入系；
     统一 grok `ScrollAnchor` + codex `overflow scroll(y)` 各自为战）。
  3. bench 上限：L2 所立 `layout-assemble` 进 `bench-check`（只做零回归上限；慢 tick 多帧合并天然降级语义保持，
     尾帧保障沿 T12 Render 侧 `Frame.Buffer` 真值 `UpdateViewport`）。
- 涉及范围：`src/code888.tui.layout.pas`（纯判据）+ `src/code888.tui.scrollback.model.pas` +
  `src/code888.tui.scrollback.viewport.pas` + `src/code888.tui.loop.services.pas`（16ms 窗已存，只加分流，不改窗值）+
  `benchmarks/tui/bench_tui.lpr` + `docs/tui/PERFORMANCE.md §4` 方法注记。
- API/架构调整：新增宽高分流查询过程（纯函数）；`SetWrapWidth/RecomputeTotal` 签名不变；`CODE888_TUI_RESIZE_MERGE_MS=16` 不变。
- 实现顺序：Wave E，L4 之后单刀串行。
- 前置依赖：L4。
- 测试与验证：宽变重排 / 高变不重排门测（注入宽高序列，断 wrap 重算次数 + 锚点行号）；`make bench-check + check-tui-pty` 绿。
- 性能要求：bench 统一句；高变帧零重排（门测计数锁定）。
- 兼容性/迁移影响：零默认行为变更（分流只省掉不必要的重算；宽变路径逐字节一致由门测锁定）。
- 完成标准：G13 门测绿；bench 上限绿；`repin` 契约进 CONTRACT（或 LAYOUT §2）书面。

### L6 卫生收尾（前置：L5；主模块：tui；单刀串行；低风险最后）

- 问题：G14 + G15。
- 根因：演进残留 + 命名未隔离；拒绝为复用而复用。
- 目标形态：死码清零或书面保留；可见性最小；命名隔离；tall 收益书面 defer。
- 整改方案：
  1. `kComposerH` 删除（全仓零读）；`TColumnBudget.MainX/SideX` 删或注明诊断用途（`MainW` 保留，`SideX` 若无消费者则删，
     装配改读 `Side.X`）；`PadL/PadR` 二选一（接线渲染或删除 + 同步 `test_layout:42-44,64` 点断；默认删除并注明换行走 `Scrollback.Width`）。
  2. `TuiLayoutRailW/TuiSideRailW/ScrollbackDesiredHeight/ SessionViewWrapWidth/ScrollRegion/ScrollTrack/WorkbenchActive/NavTickCell`
     保持不动（薄包装低害；拒绝为复用而复用）；`TuiWorkbenchInputLines/TuiSubviewLines` 上限合并为一次
     `min(H div 3,12)`（纯搬家，行为零变）；三 `*.layout.pas` 头注释隔离（不共享代码，不改名）。
  3. tall 收益（可视行/折叠摘要随高度）书面 defer（缺口×后续任务号，不在本章实现）。
- 涉及范围：`src/code888.tui.layout.pas` + `src/code888.tui.scrollback.layout.pas` 头注释 +
  `src/code888.tui.session.view.frame.pas` 双函数（如动）+ `docs/tui/LAYOUT.md` 注释同步。
- API/架构调整：删除只删零读字段/别名；公开函数内部化走 deprecated 一版（如有外部测试直引则保留并注明测试用途）。
- 实现顺序：Wave F，L5 之后单刀串行。
- 前置依赖：L5（全部绿为前提）。
- 测试与验证：`make test-tui` 零修改全绿（如删公开口需先改测试引用，diff 只删行）；`check-modules/check-duplication/docs-check` 绿；
  `grep -rn "kComposerH|\.MainX|TuiLayoutRailW" src tests` 去向点名。
- 性能要求：无。
- 兼容性/迁移影响：零行为变更（删码证明：门测零修改绿 + 全尺寸扫描绿）。
- 完成标准：G14/G15 每项删/保留书面；tall defer 书面无悬空。

### L7 总验收（前置：L0–L6；主模块：无，全仓只读验证）

- 问题：全章落地确认。
- 根因：不适用（验收刀）。
- 目标形态：覆盖矩阵全绿；ROADMAP §1.3/§8 同步提案；工作区可说明。
- 整改方案（按序执行，任一步红即停）：
  1. `make check-modules && make check-duplication && make docs-check`
  2. `make test` + `scripts/gen-test-count.sh --check`
  3. `make bench-check` + `make test-full`（含 smoke-tui/check-idle-cpu/check-server-e2e）
  4. `make check-tui-pixels && make check-tui-resize && make check-tui-pty`
  5. L1–L6 覆盖矩阵逐行点名（门测命令 + 通过数 + 日期回写矩阵）
  6. ROADMAP §1.3 M13 深化行 + §8 流水提案（只提案，不代提交；提交需作者显式授权，`feat(tui): …`）
  7. `git status --short && git branch -vv && git worktree list` 可说明（本章只改 docs + tests + bench + scripts + tui 域 src，不碰 core pin 与 M14）。
- 涉及范围：全仓只读验证 + 文档同步。
- API/架构调整：无。
- 实现顺序：最后。
- 前置依赖：L0–L6 全部完成标准达成。
- 测试与验证：本刀即验证（命令与通过/失败/跳过数留痕）。
- 性能要求：bench 全绿；空闲门禁保持。注：`test-full` 内单轮 bench 在共享高负载机上
  tight-gate（表值×0.40，≈基线×2）抖动红属已知噪声（证据：各轮 bench 日志的 WARN/FAIL 紧门行；
  本轮 `make bench-check` 默认 3 轮取最优全绿），复核以 `make bench-check` 为准。
  另：`smoke-tui` round7.9（bracketed paste）此前在本机负载高峰偶发 flaky 红
  （粘贴链孤立复现全绿：paste→composer→Enter→消息区均落盘 + exit 0，
  干净树 stash 对照同红，证与本分支改动无关；根因为 Enter→/quit 仅 2.0s 间隔，
  低于 8.4b/8.6b 实测的 2.5-4s 落定余量，composer 未落定时 /quit 被当聊天吞掉——
  harness 时序余量问题，非产品语义问题）。已取 8.4b/8.6b 同口径收紧为 3.5s 间隔
  （Enter 后 2.5s→/quit 6.0s，注释见 smoke_tui.py 轮 7.9），复核以 `SMOKE OK` 日志为准。
- 兼容性/迁移影响：本刀只验证；行为变化（L1 净宽单源：阈值 127，121–126 单列无右栏）在 CHANGELOG/CONTRACT 行注明。
- 完成标准：7 步全绿 + 矩阵无红 + 工作区可说明。

## L3. 覆盖矩阵（问题→任务→验收标准）

| 问题 | 任务 | 验收标准 |
|------|------|----------|
| G1 阈值文档错 | L0 | `105` 在 LAYOUT 零命中；`121/127` 六档点名绿；`141-160` 一致；`docs-check` 绿 |
| G2 记录/公式/架构表 | L0 | §3 13 字段对齐；双模式和式；ARCH §3.2/§8 补齐；`docs-check` 绿 |
| G3 Workbench 公式 | L0 | 公式 = 实现；short=1 行；头状态更新；Q1 关闭 |
| G4 slash 主源 | L0 | 二选一 + 单向引用；双定义清零 |
| G5 预算单源 | L1 | 净宽单源冻结（阈值 127）；`TreeW=0` 消费预算；六档点名绿；`152→32/35/84` 保持 |
| G6 命中基准 | L1 | 三处显传 + 左缘基准；链接 buffer 列 / mermaid 逻辑列两系书面；`FMainX`/参数链二选一；命中门测绿（含树偏移 + wrap 续段） |
| G7 钳制契约 | L1 | 选择表书面 + 实现同字；窄阈值三分工；布局字面进 version |
| G8 门测缺口 | L2 | 清单每条有门测或双向引用；`80×24` 进代表锁 |
| G9 PTY/bench | L2/L5 | PTY 真帧探针全绿（layout_rect_probe 驱动 shipped TuiLayoutTree）；`layout-assemble` 上限绿（THR 17000µs）；canned printf 场景已替换 |
| G10 浮层/截断 | L3 | ModalGeom 单源 + deprecated 转发（REMOVAL_IN 0.2.0）；BoxWidthX 等价门 + export 几何 pin；五处 Copy 迁移；窄扫绿 |
| G11 窄抽屉 | L4 | 抽屉开/关/Esc/Tab/不挤主列绿（shipped 真路径，Ctrl+B 开关）；宽屏逐字节一致；GlobalSearchVisibleRows 接入 RenderOverlay |
| G12 视口行数 | L4 | 同源推导 + 缺省 6，接线门测绿；高矮自适应绿 |
| G13 宽高分流 | L5 | TuiSizeClassChanged 接入 Render（变宽作废锚点/仅变高不重排）+ 接线门测绿；`repin` 书面；bench 上限绿 |
| G14 薄包装/tall | L6 | 上限合并；可见性裁决；tall defer 书面 |
| G15 死码/命名 | L6 | 删/保留书面；三 layout 注释隔离 |
| G16 超越锁死 | L2/L5/L7 | 全尺寸扫描 + 代表锁 + PTY rect + bench 上限不回退 |

## L4. 最终验收流程（与 L7 一致，此处为执行口令）

```sh
make check-modules && make check-duplication && make docs-check
make test
scripts/gen-test-count.sh --check
make bench-check
make test-full
make check-tui-pixels && make check-tui-resize && make check-tui-pty
git status --short && git branch -vv && git worktree list
```

每步记录通过/失败/跳过数；任一步红即停并回写 L3 对应行（格式：门测命令 + 通过数 + 日期）；全绿后同步 ROADMAP §1.3/§8
提案与本章状态，作者显式授权后提交（`feat(tui): …`）。

## L5. 依赖与风险登记

| 风险 | 影响任务 | 缓解 |
|------|----------|------|
| 主列口径二选一改错行为 | L1 | 默认净宽；五档点名 + `152` 定稿档锁定；变化 1 条单独注明 |
| 命中统一改错点击 | L1 | 显传前后双门测（逻辑列 vs buffer 列对照各一例）；窄屏/左树在场两态 |
| 浮层归一改错 modal | L3 | 一版 deprecated 转发；`0..70` 窄扫 + 既有 modal 门测零修改绿前置 |
| 抽屉引入焦点复杂度 | L4 | 不进 Tab 环；Esc 关；D36 modal 优先；宽屏关闭态逐字节一致 |
| 分流省掉必要的重算 | L5 | 宽变路径逐字节一致门测；高变零重算计数门测；尾帧保障沿 T12 |
| 文档多头回潮 | L0/L7 | 本章 + ROADMAP 双单源；败方单向引用；`docs-check` 链接门 |
| CONTRACT 并发互踩 | L0-L6 | 章节锁（L0/L1 布局章、L3 浮层章、L4 覆盖章）；措辞符合 L0 口径 |
| 性能门误报（共享机负载） | L2/L5 | 算术等价 + 宽松上限；`bench-repeat.sh` 取优；采样窗记录 |

## L6. 并发优化

- Wave A 单刀（docs 串行写；4 证并行读已在本轮完成）。
- Wave B 单刀串行（L1 同文件 `layout.pas` + 命中三文件，写窄并发 1）。
- Wave C 2 并行（L2 测试面 vs L3 浮层码，不同文件；合前 L1 绿；语义 L2 先合）。
- Wave D 单刀串行（L4 同 overlay 域）。
- Wave E 单刀串行（L5 分流 + bench 同刀，避免宽高语义与上限两刀互踩）。
- Wave F 单刀串行（L6 删码需全绿前提）。
- Wave G 只读验证（L7）。
- 并发度 ≤2，读多写少；主仓直写需确认；core worktree 本章零新增（如触发另立 worktree，合前 main 干净检查，即用即删）。

## L7. 三轮自审记录（落盘前已执行，受影响部分已修复）

- 完整性审查：G1-G16 逐项对 L0-L7，初稿遗漏 `TreeW=0` 回退分支与 `hover:198` 链接列 bug，已补入 L1/L2；
  初稿 PTY 只写新增未写假盒注明，已补 L2；初稿 tall 收益悬空，已压为 L6 书面 defer。无遗漏依赖（L4 需 L2/L3 绿，L5 需 L4 绿）。
- 一致性审查：初稿 L2/L3 并行语义冲突（边加门边归一浮层），已改为文件并行、语义 L2 先合；
  初稿 slash 预设立场，已改为读实现后裁决；初稿 `RailW` 直改内部化，已改为二选一裁决（测试直引需保留）；
  初稿 tall 进实现，已压为 defer；过度设计项（第二套 glob/第二套 picker/插件侧栏/leader 式抽屉键）已拒（§对照拒绝表）。
- 可执行性审查：每刀修改对象精确到文件:行或单元名；验证命令均为现存目标
 （`make test-tui/bench-check/docs-check/check-tui-pty` 等）；完成标准均为可断言谓词；
  L5 wall-clock 不设跨机阈值（仿 U5 防 flaky）；L6 删码证明为门测零修改绿 + 全尺寸扫描绿。

## L8. 证据底座（引用不搬运；[未验证] 单列）

- 本仓：`src/code888.tui.layout.pas:57-72,87-123,127-186,191-222,224-319,321-359`；
  `src/code888.tui.session.view.frame.pas:146-150,220-222,300-340`（装配 317-322 布局→视口→wrap→回调）；
  `src/code888.version.pas:92-110`；`tests/tui/test_layout.lpr:40-93,98-184,200-343,399-472`；
  `docs/tui/LAYOUT.md §2-§4/§10 S9`；`CONTRACT.md §4/§10`；`ARCHITECTURE.md §3.2/§8`；
  `WORKBENCH.md §4-§5`；`SESSION-TREE.md §2`；`benchmarks/tui/bench_tui.lpr:663-679`（layout 零命中）；
  `scripts/check-tui-pixels.sh/check-tui-resize.sh/run-pty-scenes.sh`（假盒存活级）。
- 三仓：codex `bottom_pane/list_selection_view.rs:59,62,71-89,96-111,2959` + `theme_picker.rs:14-20,61,86,130,133,142,146,237,253,401-404` +
  `render/renderable.rs:16-18,47-50,186,206,272,305-354` + `chatwidget/rendering.rs:310,324-351` +
  `resize_reflow_cap.rs:29,37,52` + `tui.rs:1200,1420`；opencode `routes/session/index.tsx:256-257,270-275,278,673-680,1162,1338-1352` +
  `routes/session/sidebar.tsx:30,36` + `config/keybind.ts:81,289`；grok-build
  `pager-render/appearance/config.rs:96,104,147,168,198,231` + `pager/scrollback/state/layout.rs + mod.rs:1318,1339,1456,3405` +
  `pager-render/appearance/text_selection.rs:1-10` + `shared/clipboard.rs:343,359` + `pager/app/event_loop.rs:34,37,2028,2369,2392` +
  `pager/views/modal_window.rs:90,576-583,1308` + `views/file_search/{dropdown.rs:17,42,96}` + `views/overlay_list.rs:15,27,42-50`。
- [未验证]：`test_session` 对折叠/slash/sticky/焦点/选区/短合并行 40 列的覆盖有无；`slash` 真相（覆盖层 vs 内嵌）实现侧；
  `TuiTrySide` 不扣 Pad 是否有意；`ARCHITECTURE §3.2` 简化是否故意抽象；`105/141-156` 是笔误还是旧值；全量 `make test` 本轮未重跑数。


----

# git 变更管理残留收口 Plan（H-series · 现行单源追加章 · 2026-10-01）

> 当前目标：彻底完成项目的 git 变更管理部分。前置事实：`docs/plans/git-change-remediation.md` 的 T0–T9 已于本 worktree HEAD `3bf88c7` 落地并合入（facade 分片 + 新 API + 语义硬化 + 工具收敛 + 发现收口 + 随迁硬化 + 超时 bench + 闭环裁决）。
> 本章是 T0–T9 落地后的残留收口唯一执行单源，只覆盖本轮实测确认的残留差距 G16–G27；T0–T9 历史以 `git log -- docs/plans/git-change-remediation.md` 与 HEAD `3bf88c7` 为准，不在本章重做。执行只认本章 + `docs/plans/ROADMAP.md`。
> 主模块恒为 `workspace/git`（registry L3），一次主攻一个模块（先 CONTRACT 再实现再 `tests/workspace/git` 绿；`session`/`tools`/`permission`/`worktree` 各刀主模块唯一，跨模块只允许薄装配）。纪律沿用：core 反哺先 `git worktree add` 新 worktree，对方 main 干净才合，最后清理；测试只认 `nextpas.core.test`，基准只认 `nextpas.core.bench`；关键设计沿 `docs/reference-codebases.md` 写借鉴/拒绝/理由，实现不 `uses` 对照仓；默认公网 LLM 不进 CI；门禁以脚本 exit code 为准。
> 对照仓版本锚点（沿用 T0–T9 实测）：`codex 92bc601ad`、`opencode b471c2b449`、`grok-build f0e3be11`；远端 CI 全貌 `[未验证]`。不确定项一律标 `[未验证]`。
> 架构根本判断：只读门面（`workspace/git`）+ 写归属分离（worktree lifecycle 管 worktree 写、`session.migration` 管随迁写、`runtime.hosts` 管 checkpoint 写，各经 core 直调 + 共享 helper）无根本性路线错误，不把门面升级为全量写服务（写流安全域不同，合并只会制造大泥球）。本章在现路线内做单源化与接线收口。

## H0. 基线事实（2026-10-01 实测，本章证据底座）

- 本 worktree：HEAD `3bf88c7`（detached），`git status --porcelain` 空（干净基线，实测）；worktree 共 10 个，本章不代删分支/worktree；`NEXTPAS_CORE.pin rev 0bb30d67662c301dc344e26592b9b6b41d7c7c51 date 2026-10-01`。
- 本轮实测门：`NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make test-git` **40/0/0** + `check-modules` 绿（含 git 新 API 单源行）+ `check-duplication` 绿 + `make docs-check` 绿（`ttest_entries=2335`）。全量 `make test` 本轮未重跑 `[未验证]`。
- git 主文件（`wc -l` 实测）：`workspace.git 587` / `tools.base 290` / `tools.git 120` / `permission.gitrisk 392` / `session.migration 657` / `worktree 2125` / `runtime.hosts 1121` / `runtimeport 1666`；门测 `test_git.lpr 40 注册`（`grep -c T.Test(` 实测；focused-gate 矩阵宣称 33，口径差见 G16）。
- 已落地（T0–T9，不在本章重做）：`Files` 一等分片 + 扁平 `Hunks` 兼容（`workspace.git.pas:44-57,326-363` 预分配双写）；全迁 `StatusDetailed/DiffWorkingTreeEx/DiffWithOptions`（`311-315,375,400`，旧口零调用 guard 绿）；`IsClean` 三句冻结 + 三细分门测；`Log` 空/错二分 + 四前缀（`not-a-repository/closed/invalid-ref/backend`）；工具侧平行别名书面保留（`tools.base.pas:53-90` 注释载明 layer 双禁，`check-duplication` 规则 11 + 等价门测守护）；`GitMainRoot` 零进程纯 Path（`554-578`）；`GitRunIn` 统一 15s 熔断（`worktree.pas:229-234`，`CODE888_GIT_CLI_TIMEOUT_MS=15000`）；`BenchGitStatus` 已注册（`bench_phase1.lpr:828`）；随迁 10MB 熔断（`CODE888_SESSION_PATCH_MAX_BYTES`，`version.pas:34`）；TUI 行帽 `kReviewMaxRows=400/kReviewMaxPreview=12`（`tui.review.pas:39-40`）；闭环裁决书（`git/CONTRACT.md §6`）+ `CurrentBranch` 薄透。

## H1. 问题—根因—目标总表（全部有行级证据）

| ID | 问题（位置证据） | 根因 | 目标形态 | 任务 |
|----|------------------|------|----------|------|
| G16 | 文档漂移：`git/README §4.6/§5.2` 仍写 implementation 另有 `path/process/text + worktree.util（CLI 兜底所致）`，与实现（`workspace.git.pas:118-121` 仅 `fs/path/text`，零进程）矛盾；`focused-gate TC-FUNC-008` 自述“尚无干净树机器门”，而 `test_git.lpr:669,1041 TestDiffEmptyCleanTree` 已存在；gate 矩阵 33 vs 注册 40 口径未说明 | 收口后文档未联动 | README/CONTRACT/gate 三处与实现一致；33=规范 ID 数、40=注册数，一句话说明 | T10 |
| G17 | `Log.Date` 恒空：`CommitDateStr` 恒返 `''`（`workspace.git.pas:238-248`，自注反哺候选）；门测仅 `C.Date := ''`（`test_git.lpr:110`）；`AuthorString` 携带时间但 `Date` 无契约 | core 缺时间格式化门面，仓内不许第二套格式化 | core 有则委托（补 `uses` 登记 + registry/bridge 同步），core 无则 CONTRACT 书面留空 + 反哺队列号，不在仓内自写 | T11 |
| G18 | bench 有项无门：`git.Status.small` 已注册（`bench_phase1.lpr:828` + `BenchGitStatus:178-189`）但 `scripts/bench-check.sh:46-47` 仅 `DiffEx/Blame` 两阈值；结构性回归不可见 | bench 与阈值双轨演进 | 三项阈值齐全（或书面 defer 一项），口径以脚本为准 | T12 |
| G19 | 直调残留 + Discover 双通道：`session.migration:181,368,371,505,508`、`runtime.hosts:361-367`、`runtime.env:120-126`、`session.project:153,248` 裸调 `AMgr.Discover/Open`；`tui.runtimeport:541-548 BridgeDiscoverRepo` 自建 `NewGitManager`，而 `:590,604 BridgeQueryDiff` 已走门面；`OpenCoreRepository`（`workspace.git.pas:519-526`）为 B154 lifecycle 保留但去留未书面冻结 | 门面未收编装配路径；历史直调惯性 | 逐点裁决表（删/经门面/书面保留），`OpenCoreRepository` 去留冻结，TUI 只经桥只读面 | T14 |
| G20 | gitfile 身份双实现：`session.project.WorktreeIdentityRoot`（`:54,62-101`，bare `xxx.git` 兼容）vs `workspace.git.WorktreeIdentityRootOfGitFile`（`:126-160`，仅 `.git` 前缀 + for-downto）；伴生 `IsIndependentGitfileDir/ResolveScopeRepoRoot` 与 migration 内联守卫（`:140-178`）同源不同边 | 同源解析两处各写各的 | 真源唯一（`workspace.git` 纯 Path 零依赖版），`session.project` 一行转发，行为零变 | T13 |
| G21 | worktree CLI 逻辑重复 + L2 全量：`rev-parse HEAD` ×4（`worktree.pas:672,766,1242,1359`）、checkout 双胞胎（`:1228-1236` vs `:1346-1354`）、`DoThreeWayMerge` N×3 `show/show/merge-file`（`:1648,1660,1672`）串行、L2 `diff base..HEAD` 全量无 scope（`:1948`）；执行经 `GitRunIn` 单点已收敛（好），逻辑未收敛 | CLI 兜底群先收执行口、后收逻辑 | `HeadOid/CheckoutRef/DiffNameOnly/ShowToTmp` 命名操作收敛 + L2 加 scope/上限（或书面 defer），`rev-parse` 四处合一 | T15 |
| G22 | facade 无 cap：`Diff/DiffEx` 全量返回无上限；10MB 熔断只在 migration（`version.pas:34` + 五处判），行帽只在 TUI（`kReviewMaxRows/Preview`）；无 `DIFF_SIZE_EXCEEDED`（grok）/`splitGitPatch + 10MB 累计熔断 + 截断丢尾 + 空占位`（opencode）对等语义 | cap 在消费侧各立一门 | facade 侧裁决：在形不变下加 `capped` 显式语义（或书面“cap 归消费方”+ 三处 cap 表互链），大 patch 行为可断言 | T16 |
| G23 | 高频 Status 无合并：每次全量 `StatusDetailed` 扫描，无 in-flight 合并/TTL（codex `status.rs:20-79` 同仓合并、grok `git_gate` 快照 TTL/epoch）；ARCH “调用方节流”无 helper | 正确性优先时欠的性能债 | 做或书面 defer 二选一（defer 须有触发条件 + 高频调用点清单），不在本章偷加缓存语义 | T17 |
| G24 | Apply 冲突归因粗：错误仅 `apply/apply-dirty/apply-conflict/discard`（`migration.pas:367-507`），无文件级三态（codex `apply.rs:353-595 applied/skipped/conflicted` + `--check` 预检 + `--3way`）；`--check` 零写树预检缺席 | 失败面停在二分 | 文件级归因细化（至少冲突路径集）+ `--check` 式预检裁决（做或 defer），错误码不 breaking | T18 |
| G25 | branch 信息单薄：仅 `CurrentBranch` 薄透（`workspace.git.pas:485-497`），CONTRACT 明确不做默认分支回退链；缺 `merge_base` 上游感知（codex `branch.rs:66-118`）、`defaultBranch` 顺序（opencode）、`ahead/behind/upstream/remote_url`（grok） | 回退链是装配策略，门面未定去向 | 闭环裁决续篇：回退链/`merge_base`/`recent_commits` 逐项透传或 defer（defer 须有触发条件），不 silently 塞写操作 | T19 |
| G26 | gitrisk 待复核非待实现：`-c/--config-env/--git-dir/--work-tree` 已 fail-closed（`gitrisk.pas:253-256` 注释），`-C<dir>` 附加形已建模（`:287-294` + `GitStaticPathOperand/JoinCTarget`），缺机器门测逐项锁定 | 实现先行、门测未跟上 | 覆盖度复核 + 逐项门测（`-c/--config-env/--git-dir/--work-tree/--exec-path/-C/-C<dir>/grep -O/alias`），不扩 IO | T20 |
| G27 | 消息级 undo 缺席：opencode `session/revert.ts`（`revert{messageID,partID}` + `unrevert` + 快照隔离）、grok `checkpoint + restore_git_checkpoint` 软恢复；本仓仅 turn 级 `RollbackTurns/RollbackTo`（经 `hosts.RestoreTracked/CheckoutPaths`），无消息/part 粒度 | 粒度停在 turn 级 | 裁决：turn 级保持 + 消息级做或 defer（defer 须有触发条件 + 与 checkpoint 映射书面），不扩范围 | T19 |

三仓借鉴落点（路径见附录 A）：codex `operations.rs:110-151`（`-c safe.bareRepository=explicit + core.hooksPath=/dev/null` + `GIT_OPTIONAL_LOCKS=0` + 5s 超时 + 进程组杀死）→ T15 超时三件（超时/输出帽/杀组）对齐核查；`status.rs` 同仓合并 → T17；`apply.rs --check/--3way + 三态` → T18；`worktree.rs:36-178` 零 git 解析回链 → T13 已采纳思想；opencode `vcs.ts splitGitPatch/batchPatches + 10MB` → T16；`snapshot` 隔离 + `pathspec-file-nul` + `check-ignore` 先行 → T18 大仓精确域参考；`revert` 按 hash 分组批量 checkout + 逐文件回退 → T18 discard 参考；`move-session.ts` 三段式 → 已落地，保持；grok `exec_risk.rs:234-443` → T20 复核基线（已对齐 21/5/-C，差全局覆盖门测）；`discard{scope} + stash_before_destructive_op` → T18 守卫形状参考；`DIFF_SIZE_EXCEEDED + include_patch/content 开关` → T16。
拒绝项保持：codex baseline 删 `.git` 重建（用户仓破坏性，拒）、status 只返 bool（文件级清单不可丢，拒）、opencode `Vcs.apply` 只看 exit code（弱于三态，拒）、grok 常驻线程/fail-open（拒）；commit/stash/push/merge/rebase 进只读门面（拒，T8 书面 defer 保持）。

优先级（收益×风险）：T10 文档 + T12 bench（防返工/锁回归先行）> T11 Date（语义诚实化）> T13 身份单源（错误引用不可逆先行）> T14 直调（消费 T13 目标）> T15 worktree 去重（逻辑合并）> T16 cap（大仓安全）> T17/T18（性能与归因）> T19/T20（闭环与风控门测）> T21 总验收。

## H2. 实施顺序总览（依赖、风险、收益排序）

```text
Wave 0  T10 文档同步 + T12 bench阈值 并行 —— 无前置；文件零重叠（docs vs benchmarks/scripts）
  → Wave 1  T11 Date —— 前置 T10（CONTRACT 措辞以 T10 为准；core 反哺按需新 worktree）
  → Wave 2  T13 身份单源 —— 前置 T10；真源定后 T14 才可消费
  → Wave 3  T14 直调收口 —— 前置 T13；逐点裁决表先行，改码随后
  → Wave 4  T15 worktree 去重 —— 前置 T10；单刀串行（同文件）
  → Wave 5  T16 facade cap —— 前置 T10；形不变，语义先行
  → Wave 6  T17 Status合并裁决 + T18 Apply三态 并行 —— 前置 T16；文件不重叠（workspace.git vs session.migration；T17 若做缓存则只碰 git，禁碰 migration）
  → Wave 7  T19 闭环续篇 + T20 gitrisk门测 并行 —— 前置 T16；文件不重叠（docs vs permission）
  → Wave 8  T21 总验收
```

排序理由：文档与阈值先行防返工；Date 在措辞冻结后；身份真源先于直调消费；worktree 逻辑合并独立；cap 在语义稳定后；Status/Apply 并行因文件分离；闭环最后因需全量事实；验收收尾。
单模块纪律：每刀主模块唯一；跨模块只允许薄装配（一行转发/接线/文面同步），禁业务逻辑外溢；同文件刀全串行（T13→T14→T16→T17 同涉 `workspace.git` 按序，禁并行）。

## H3. 任务明细（问题→整改任务→验收标准）

### T10 文档同步（前置：无；主模块：docs）

- 问题：G16。根因：收口后文档未联动。目标形态：README/CONTRACT/gate 与实现一致。
- 整改方案：① `docs/workspace/git/README.md §4.6/§5.2` 改“CLI 兜底现状”段为零进程现状（`implementation uses fs/path/text` + `GitMainRoot` 纯 Path + worktree.util 零引用，行号实指）；② `focused-gate TC-FUNC-008` 删“尚无机器门”句，改指 `TestDiffEmptyCleanTree`；③ gate 矩阵下加一句话：33=规范 ID 数，40=实现注册数（含 CurrentBranch、四前缀、IsClean 细分、文件归因），差值逐项可指名。
- 涉及范围：`docs/workspace/git/{README,CONTRACT,ARCHITECTURE}.md` + `tests/focused-gate.md`；不碰 src/tests。
- API/架构调整：无。实现顺序：Wave 0，与 T12 并行。 前置依赖：无。
- 测试与验证：`make docs-check` 绿；`grep -rn "CLI 兜底" docs/workspace/git/README.md` 零命中；gate 差值说明存在。
- 性能要求：无。兼容性/迁移影响：纯文档，链接只改字不改名。完成标准：G16 三处一致 + docs-check 绿。

### T11 Date 诚实化（前置：T10；主模块：workspace/git；core 反哺按 AGENTS §7 另开 worktree）

- 问题：G17。根因：core 缺时间门面，仓内禁第二套格式化。目标形态：委托或书面留空 + 反哺队列号。
- 整改方案：查 core `time` 面有无 `FormatDateTime/DateTimeToStr`（有则委托 + 补 `uses` 登记 + registry/bridge/CONTRACT 同步 + 门测断言非空；无则 CONTRACT 书面留空 + 反哺队列号，`CommitDateStr` 保留诚实 `''`）。
- 涉及范围：`src/code888.workspace.git.pas:238-248,466` + CONTRACT + 门测 +（若委托）registry/bridge。
- API/架构调整：只增不改（`Date` 由空变值走过渡版号注明）。实现顺序：Wave 1。前置依赖：T10。
- 测试与验证：`NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make test-git` 绿；Date 断言 exactly 一种（非空或恒空二选一有门测）。
- 性能要求：bench 统一句（阈值见 `scripts/bench-check.sh`，零改动）。兼容性/迁移影响：调用方（log 展示）空值容忍保持。完成标准：G17 二选一落定，无第三态。

### T12 bench 阈值补齐（前置：无；主模块：benchmarks/scripts 测试面）

- 问题：G18。根因：bench 与阈值双轨。目标形态：`git.Status.small` 有阈值或书面 defer。
- 整改方案：`scripts/bench-check.sh` 补 `git.Status.small` 行（3 轮实测取最优 × 系数，方法沿现有两行；`bench-repeat.sh` 3 轮），或书面 defer（defer 须有触发条件 + 本章 §H5 登记）。
- 涉及范围：`scripts/bench-check.sh` + `benchmarks/phase1/bench_phase1.lpr:177-189,828`（阈值行 only，不改 bench 逻辑）。API/架构调整：无。实现顺序：Wave 0，与 T10 并行。前置依赖：无。
- 测试与验证：`make bench-check` 绿；故意 2× 慢化即红（抽查）。
- 性能要求：阈值零改动纪律（改阈值须实测 + 留痕）。兼容性/迁移影响：无。完成标准：G18 三项对齐或 defer 书面。

### T13 身份归一（前置：T10；主模块：workspace/git；session.project 一行转发豁免）

- 问题：G20。根因：同源两写。目标形态：`WorktreeIdentityRootOfGitFile` 为真源，`session.project.WorktreeIdentityRoot` 一行转发。
- 整改方案：逐边对齐（bare 兼容/for-downto vs LastPos/悬空语义，实测为准不猜测）+ 全仓 `grep WorktreeIdentityRoot` 调用点复核 + 门测（craft gitfile 十四断言沿 B125 扩展）。
- 涉及范围：`src/code888.workspace.git.pas:122-160` + `src/code888.session.project.pas:54-260`（仅转发）+ 门测。API/架构调整：转发透明，行为零变。实现顺序：Wave 2。前置依赖：T10。
- 测试与验证：`make test-git test-session` 绿；变异任一边即红。
- 性能要求：纯 Path，零进程保持。兼容性/迁移影响：调用点零改。完成标准：G20 全仓实现唯一 + 转发单测绿。

### T14 直调收口（前置：T13；主模块：session；runtime/tui/restore 薄装配豁免）

- 问题：G19。根因：装配路径未收编。目标形态：逐点裁决表无悬空。
- 整改方案：逐点去向（删/经门面/书面保留）：`migration:181,368,371,505,508`、`hosts:361-367`、`env:120-126`、`project:153,248`、`runtimeport:541-548`（`BridgeDiscoverRepo` 经 `GitDiscoverRepository` 或书面理由）、`restore:59,157`（B154 lifecycle 保留则冻结）；`OpenCoreRepository` 去留冻结（删或仅 lifecycle 装配专用 + `check-modules` cli 禁直连保持）；TUI 只经桥 `DiffQuery/RepoDiscover` 只读面。
- 涉及范围：上列文件（仅删转发放行，禁业务逻辑）+ CONTRACT + guard。API/架构调整：删除只删纯透传/旁路；保留者注明理由 + 删版号。实现顺序：Wave 3。前置依赖：T13。
- 测试与验证：`make test-git test-session test-workspace test-permission` 绿 + linked worktree 回归（`TestGitMainRoot`）+ 直调 `grep` 复查绿。
- 性能要求：发现面 bench 统一句。兼容性/迁移影响：调用点零改或别名透明。完成标准：G19 每点有去向，`uses` 穷举与实现一致。

### T15 worktree 去重（前置：T10；主模块：workspace/worktree）

- 问题：G21。根因：先收执行口、后收逻辑。目标形态：`HeadOid/CheckoutRef/DiffNameOnly/ShowToTmp` 命名操作 + L2 scope/上限。
- 整改方案：四处 `rev-parse HEAD` 合一；checkout 双胞胎合一；`DoThreeWayMerge` N×3 加批/上限或书面 defer；L2 全量加 `Paths` scope/上限（沿 `DiffWorkingTreeEx Paths` 同族）或书面 defer；codex 三件（hooks pinning/`GIT_OPTIONAL_LOCKS`/杀组）对齐核查（缺则补，不在仓内第二套进程实现）。
- 涉及范围：`src/code888.workspace.worktree.pas`（`:672,766,1080,1199,1228,1242,1346,1359,1648,1660,1672,1948,2008` 周边）+ CONTRACT/PERFORMANCE 同步。API/架构调整：无公开 API 变更。实现顺序：Wave 4 单刀。前置依赖：T10。
- 测试与验证：`make test-worktree` 绿 + 超时探针（fake hang 收束，沿 15s）+ L2 scope 场景门测。
- 性能要求：阈值零改动；N×3 上限 CONTRACT 定值。兼容性/迁移影响：零行为变更（超时只换执行位置不换语义）。完成标准：G21 合一 + scope/上限绿或 defer 书面。

### T16 facade cap 裁决（前置：T10；主模块：workspace/git）

- 问题：G22。根因：cap 在消费侧。目标形态：形不变 + `capped` 语义显式（或书面分工 + 三处互链）。
- 整改方案：二选一：① `TGitDiff` 加 `Capped: Boolean`（只增不改，超限截断丢尾 + 空占位，沿 opencode `splitGitPatch` 语义简化版）；② 书面“cap 归消费方”（migration 10MB + TUI 行帽 + facade 不设帽三处互链 + 大 patch 行为门测）。本刀定一种，无第三态。
- 涉及范围：`src/code888.workspace.git.pas` + CONTRACT + 门测。API/架构调整：只增不改。实现顺序：Wave 5。前置依赖：T10。
- 测试与验证：`make test-git` 绿 + 大 diff 截断/占位门测；JSON 形状不变（工具面零改）。
- 性能要求：超限路径 bench 不回归正常路径。兼容性/迁移影响：旧调用点零改（`Capped=False` 即旧语义）。完成标准：G22 二选一落定 + 门测绿。

### T17 Status 合并裁决（前置：T16；主模块：workspace/git）

- 问题：G23。根因：性能债。目标形态：做或书面 defer（须有触发条件 + 高频调用点清单）。
- 整改方案：若做：同仓 in-flight 合并（沿 codex `status.rs` 语义：同仓并发复用 + 完成清理，不做跨仓 TTL，避免语义膨胀）；若 defer：高频点（statusbar/picker/bridge）清单 + 触发阈值书面。禁偷加跨进程缓存。
- 涉及范围：`src/code888.workspace.git.pas`（若做）+ CONTRACT/PERFORMANCE + 门测（并发复用断言）。API/架构调整：无公开语义变更。实现顺序：Wave 6，与 T18 并行（章节锁：T17 只写 git 章）。前置依赖：T16。
- 测试与验证：`make test-git` 绿 + 并发合并门测（若做）或清单书面（若 defer）。
- 性能要求：bench 零回归；合并命中率可观测（计数或日志，不进公开 API）。兼容性/迁移影响：零行为变更。完成标准：G23 做或 defer 书面，无悬空。

### T18 Apply 归因细化（前置：T16；主模块：session）

- 问题：G24。根因：失败面停在二分。目标形态：冲突路径集 + 预检裁决。
- 整改方案：`ApplyChangeSnapshot` 冲突归因到路径集（`apply-conflict` 错误带路径，不 breaking 现有码）；`--check` 式零写预检做或 defer（defer 须有触发条件）；`--3way` 思想仅参考（libgit2 整包校验已实证，不另起第二套合并）。
- 涉及范围：`src/code888.session.migration.pas:343-491` + 门测 + E2E（`make e2e-move-changes`）。API/架构调整：错误码只增路径信息，不改码值。实现顺序：Wave 6，与 T17 并行。前置依赖：T16。
- 测试与验证：`make test-session` 绿 + `make e2e-move-changes` 绿 + 冲突路径断言 + 辨别红恢复一轮。
- 性能要求：10MB 熔断保持。兼容性/迁移影响：错误消费者（TUI 提示）文案兼容。完成标准：G24 路径集绿 + 预检去向书面。

### T19 闭环续篇（前置：T16；主模块：docs；实现薄透传豁免）

- 问题：G25/G27。根因：回退链是装配策略未定去向；粒度停在 turn 级。目标形态：逐项透传或 defer，无悬空。
- 整改方案：① branch 续篇落 CONTRACT 附录：默认分支回退链（codex 三级 vs opencode 顺序二选一，装配侧实现，门面不实现）+ `merge_base`/`recent_commits`/`diff-to-remote`/`show/stats` 逐项透传或 defer；② undo 粒度：turn 级保持 + 消息级做或 defer（映射到 checkpoint `RollbackTurns/RollbackTo` 书面）；③ 写操作 defer 保持（T8 不动）。
- 涉及范围：docs + 薄透传（如有）+ 门测。API/架构调整：新增只读查询只增不改；写零新增。实现顺序：Wave 7，与 T20 并行。前置依赖：T16。
- 测试与验证：裁决每项有去向；只读透出门测绿；defer 项有触发条件。
- 性能要求：bench 统一句。兼容性/迁移影响：零默认行为变更。完成标准：G25/G27 无悬空。

### T20 gitrisk 门测补齐（前置：T16；主模块：workspace/permission）

- 问题：G26。根因：实现先行门测未跟上。目标形态：逐项机器门测锁定，不扩 IO。
- 整改方案：补断言：`-c/--config-env/--git-dir/--work-tree/--exec-path` fail-closed + `-C/-C<dir>` 良性与非静态 fail-closed + `grep -O` 特判 + 唯一缩写前缀碰撞（`--text` vs `--textconv`）+ config 条目谓词（`GitConfigEntryIsExecRisk`）；对照 grok `exec_risk.rs:234-443` 逐项打钩。
- 涉及范围：`src/code888.workspace.permission.gitrisk.pas`（门测 only，逻辑不动）+ `tests/` 门测。API/架构调整：无。实现顺序：Wave 7，与 T19 并行。前置依赖：T16。
- 测试与验证：`make test-permission` 绿；变异任一谓词即红。
- 性能要求：纯函数，零 IO 保持。兼容性/迁移影响：无。完成标准：G26 逐项绿。

### T21 总验收（前置：T10–T20；主模块：无，全仓只读验证）

- 问题：全章落地确认。根因：不适用。目标形态：§H5 矩阵全绿；ROADMAP §8 同步；工作区可说明。
- 整改方案：按 §H6 执行口令按序执行，任一步红即停。涉及范围：全仓只读验证 + 文档同步。API/架构调整：无。实现顺序：最后。前置依赖：T10–T20 全部完成标准达成。
- 测试与验证：本刀即验证（命令 + 通过/失败/跳过留痕）。性能要求：bench 全绿。兼容性/迁移影响：本刀只验证。完成标准：§H6 全绿 + 矩阵无红 + 工作区可说明。

## H4. 依赖与风险登记

| 风险 | 影响任务 | 缓解 |
|------|----------|------|
| CONTRACT 并发互踩（同涉 `workspace.git`） | T13/T16/T17 | 章节锁 + Wave 2→5→6 全串行，禁同文件并行 |
| core 反哺 worktree 长期不合，基线漂移 | T11 | 一次一 worktree；合前查 main 干净；即用即删；漂移先停后问（AGENTS §7） |
| `Log.Date` 由空变值误伤展示方 | T11 | 先 grep 全仓 `\.Date` 调用方；过渡版号书面；空值容忍保持 |
| 转发删除误伤调用方 | T13/T14 | 先 grep 全仓调用方；删前门测绿；`REMOVAL_IN` 书面 |
| cap 收紧引发随迁失败面扩大 | T16/T18 | 两阶段版号（先告警后拒绝）；E2E 载荷覆盖大 patch/二进制 |
| 性能门误报（共享机负载） | T12 | `bench-repeat.sh` 3 轮取最优；阈值零改动纪律 |
| 文档多头回潮 | T10 | 本章 + ROADMAP 双单源；`git-change-remediation.md` 头部加“残留见本章”一行（不改旧正文） |

## H5. 覆盖矩阵（问题→任务→验收标准）

| 问题 | 任务 | 验收标准 |
|------|------|----------|
| G16 文档漂移 | T10 | CLI 兜底零残留；TC-FUNC-008 指真门测；33/40 说明落字；docs-check 绿 |
| G17 Date 恒空 | T11 | 委托或书面二选一；Date 门测绿 |
| G18 bench 缺阈值 | T12 | `git.Status.small` 有阈值或 defer 书面；bench-check 绿 |
| G19 直调残留 | T14 | 逐点有去向；linked 回归绿；`uses` 穷举一致 |
| G20 身份双实现 | T13 | 真源唯一 + 转发；test-git/test-session 绿 |
| G21 worktree 重复/L2 全量 | T15 | 命名操作合一；scope/上限绿或 defer；test-worktree 绿 |
| G22 facade 无 cap | T16 | `Capped` 或书面分工二选一；大 diff 门测绿 |
| G23 Status 无合并 | T17 | 做或 defer 书面；test-git 绿 |
| G24 Apply 归因粗 | T18 | 冲突路径集绿；E2E 绿；预检去向书面 |
| G25 branch 单薄 | T19 | 逐项透传或 defer；无悬空 |
| G26 gitrisk 待复核 | T20 | 逐项门测绿；零 IO |
| G27 undo 粒度 | T19 | turn 保持 + 消息级去向书面 |

## H6. 最终验收流程（与 T21 一致，此处为执行口令）

```sh
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make check-modules && NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make check-duplication && make docs-check
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make test-git test-workspace test-worktree test-session test-permission test-tools
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make test-tui
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make bench-check
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make e2e-move-changes
git status --short && git branch -vv && git worktree list
```

每步记录通过/失败/跳过数；任一步红即停并回写 §H5 对应行（格式：门测命令 + 通过数 + 日期）；全绿后同步 ROADMAP §8 与本章状态，作者显式授权后提交（`feat(git): …`）。worktree/分支删除等待用户确认，不自行执行 `git worktree remove`。

## 附录 H-A 三仓锚点（路径:行，引用不搬运）

- codex：`codex-rs/git-utils/src/operations.rs:110-151` 前置 `-c`/hooks pinning；`status.rs:20-79` 同仓 in-flight 合并；`info.rs:89-92,413-429` 并行采集 + 5s 超时 + `GIT_OPTIONAL_LOCKS=0`；`apply.rs:42-123,353-595` `--check/--3way` + 三态解析；`branch.rs:66-118` 上游感知 merge_base；`worktree.rs:36-178` 零 git 回链；`fsmonitor.rs:40-120` 三段判定。
- opencode：`packages/opencode/src/project/vcs.ts:88-199,208-210,312-314,373-399` 分片四段 + 整包优先 + 10MB 熔断 + 占位；`packages/core/src/git.ts` capture/apply/discard；`packages/core/src/control-plane/move-session.ts` 三段式 + 三错误分型（已落地，保持）；`packages/opencode/src/snapshot/index.ts:66-200,400-526` 隔离 + alternates + 分组批量 checkout；`packages/opencode/src/session/revert.ts:38-129` 消息级 undo。
- grok-build：`crates/codegen/xai-grok-workspace/src/permission/exec_risk.rs:234-443` 21 动词 + 危险选项 + 缩写前缀 + `-C` 词法链 + config 判定（T20 复核基线）；`xai-grok-workspace/src/session/git.rs` 状态/差异/commit/sync/discard/stash/rewind 全面（只借鉴契约形状，不搬实现）；`xai-fast-worktree/src/git/safety.rs` 删除六问 + 统一 git_command 环境钉死。
- 本仓冻结：`docs/nextpas-core-bridge.md §4-§5` + `docs/module-registry.md §1` 分层；K97 整包校验探针 + K101 `WorkdirPatchText` 单源；T8 闭环裁决书（CONTRACT §6）。

## 附录 H-B 审查记录（3 轮 + 并发优化，落盘前已执行，受影响部分已修复）

- 完整性审查：G16–G27 逐行对 §H3/§H5，初稿遗漏 G26（gitrisk 复核写成实现项，已改为门测补齐、逻辑不动）与 G18（bench 只写补阈值、缺 defer 分支，已补二选一）；G25 初稿只写“补默认分支”，已收敛为逐项透传或 defer（防 silently 塞写操作）；T10–T21 无遗漏依赖；§H5 每行有谓词。
- 一致性审查：初稿 T13/T14 并行（同涉 session.project + workspace.git），已改为 Wave 2→3 串行；初稿 T16/T17 并行（同改 `workspace.git.pas`），已改为 Wave 5→6 串行；初稿 T11 在 T10 之前（CONTRACT 措辞输入未冻结），已调 Wave 1；过度设计项（门面升级全量写服务、跨进程 Status 缓存、自写 commit/stash/push、第二套 test/bench 框架）已压为书面 defer + 反哺排队，不在本章实现。
- 可执行性审查：每刀修改对象精确到文件:行或单元名；验证命令均为 Makefile/scripts 现存目标（含 `NEXTPAS_CORE` 必备前缀，裸 make 必红已在 H0 注记）；完成标准均为可断言谓词（门测名单 + guard/场景数）；T15/T16/T17/T18 defer 分支有裁决书验收，避免无法验收。
- 并发优化：Wave 0 两刀并行（docs vs benchmarks，不同文件）+ Wave 6 两刀并行（git vs session，不同文件）+ Wave 7 两刀并行（docs vs permission，不同文件）；Wave 1/2/3/4/5/8 全串行；并发度 2，读多写少，写任务窄并发。主仓直写需确认，core 反哺 worktree 隔离（T11 按需新开）。

本文件为 session 收口最终版本，无已知遗漏、冲突或无法执行项，可直接按波执行。

---

# codeServer888 可施工化整改 Plan（2026-10-02，四路实证输入）

> 目标：把 `docs/plans/codeServer888.md` 从规划冻结推到最佳形态和可施工。范围只含主源 L0–L6 落地，不碰内核业务重写。
> 输入：四路并发实证（主源 MUST 审查 1 可施工/12 悬空/3 矛盾；跨文档 11 项存在性核验；三仓 relay 对照；复用审计 7 域）。
> 纪律：一次一波（波内独立文件可并行，跨波串行）；CONTRACT 先行；core 缺口走 worktree 反哺；测试只认 `nextpas.core.test`。
> 执行顺序（L 为稳定编号非执行序）：L0 → L6 → L1 → L2 → L3 → L4 → L5。L6 帽与映射是 L3/L5 的前置依赖。

## C0 基线事故（2026-10-02 已恢复）

- 有进程在 12:52 把 `docs/plans/ROADMAP.md` 截成 0 字节（`ls -l` 实测），已用 `git checkout --` 从 HEAD 恢复，未丢提交。教训：大文件写前先 `ls -l` 对尺寸，异常即停。
- `f035c81` 把 `scripts/check-duplication.sh` 239 行截成 0 字节后提交（空脚本恒 exit 0，门禁虚绿；L0/L6 验收中的 `duplication exit 0` 作废）。2026-10-02 L3 波内发现：由 `f1f22b8` 版恢复 + 补规则 13（exec→shared.shell / truncate→shared.text / patch→shared.jsonscalar）+ 规则 11 白名单补 L6 五纯函数；重跑 `check-duplication`/`check-modules` 真绿。教训：门禁脚本提交前后各跑一次并看规则数输出，空文件即停；同类 0 字节提交全仓扫描（本轮仅此一处）。

## C1 问题 → 任务 → 验收（全量映射，无遗漏）

| # | 问题（根因） | 整改任务 | 验收标准 |
|---|---|---|---|
| G1 | 主源 17 条 MUST 仅 L0 可施工（缺 CONTRACT 章节/函数名/门测名） | 本 Plan 即施工化：每波点名文件 + 函数/键 + 门测二进制 | 每波验收可逐项执行，无“待建”裸词 |
| G2 | 64KiB vs 51200 双值（主源要 64KiB，tools 现 51200） | T-L6a：tools 修订刀（§5 + version/README + tools S4 三处同改 64KiB + `truncated:true`） | `test-tools` 绿 + 三处文档同值 |
| G3 | shared.shell/text 零调用方（exec/truncate/patch 各存副本） | T-L6b：三处各改一行委托 + `check-duplication` 加 shell/text/truncate 规则 | 调用方全走单源 + 规则 13 绿 |
| G4 | L5→L6 倒挂（无帽验收多租户） | 编号冻结，执行序 L6 先于 L5（主源 §12 已声明） | L5 验收前 L6 全绿 |
| G5 | 跟随者全拒 vs 排队可写（§9.4 现行与 §6 打架） | T-L3a：server 修订刀改排队语义 + 过渡注记已落 | `test_daemon` 四场景绿 |
| G6 | QUIC 三态分裂 | T-QUIC：§5 表/`transport=quic` 启动拒/§8 后继三处同口径“本期不验收”（主源已改） | `bench_quic` 只见证 |
| P0a | `control/readyz` RPC 不存在（仅 HTTP `/readyz` + `ping/status/shutdown`） | 不新增 RPC，主源改字面复用 HTTP `/readyz`（已改 §3b/§9d/L1/L5） | grep `control/readyz` 全仓零命中 |
| P0b | 七键零实现（hub 五键 + 执行两键） | T-L5a/T-L6c：config schema + `EnvOverlayAllowed` + Resolve/Clamp + GetOrigin + doctor 行 | `test-config` 绿 + doctor 显隐生效值 |
| P0c | 门测名全是二进制名（无法点名执行） | 每波验收写全 `make <target>` 形（本章 §C3），命名用例在 L3/L5 建 | 验收命令可复制执行 |
| P1a | 出站 dial 只有消费侧（常驻在分支躺着） | T-L5b：采用 `feat/outbound-wss-resident`（`relay.link` 薄编排保留），补改名/钳制/schema/GetOrigin/doctor 五件套 | 双端闭环绿 + tcp 局域网绿 |
| P1b | 双 `-32002` 无 `data` 来源键 | T-L3b：定 `data.source: local-d37 \| tenant-relay` 键名，server CONTRACT 落 | shed 断言带源 |
| P1c | kill -9 恢复无函数 | T-L3c：`server.diag` 转储 + 重启恢复谓词（真相重放 + 席位重建），L3 门测命名 | 重启恢复门测绿 |
| P2a | 三信号无数据结构 | T-L3d：排队位算法 + 预计等待公式 + 生效序回显函数（server 域纯面先行） | 四场景断言三信号 |
| P2b | bench 无数值目标 | T-L4：三口径阈值文件名 + 数值落 `benchmarks/`，对标报告落 `docs/plans/verify/` | 阈值零改动门绿 |

## C2 波次（依赖序，跨波串行）

- Wave 0（docs-only，可并行 2 路）：W0a 主源字面收尾（readyz/QUIC/L 序三处已改）+ W0b ROADMAP §8 补本章流水。验收：`make docs-check` 绿。
- Wave 1（L0）：旧名规则 12 已落地；重跑对号 + 全仓零残留。验收：`check-duplication` exit 0。
- Wave 2（L6 先行，config+tools+runtime 三刀串行）：T-L6c 七键（config）→ T-L6a 64KiB（tools）→ T-L6b 委托（exec/truncate/patch）→ scMeta 8/48 + Exec 映射（runtime/server）。验收：`test-config` + `test-tools` + `test-runtime` 绿 + 内存帽杀伤门测绿。
- Wave 3（L1）：UDS 发现拉起（`server.discover` 纯面新建 + `cli.serverops` 复用 0700 检查）+ TUI 只读面。验收：`test-server`（`test_rpc`/`test_superset`）+ `test-tui`（`test_tui_session`）绿 + 手动三命令。
- Wave 4（L2）：CLI 短命令 RPC。验收：`test-server`（`test_rpc`）绿，`analyze` 不动。
- Wave 5（L3）：去重三分 + 跟随者排队 + P1b/P1c/P2a + 四场景命名用例。验收：`test-server`（`test_agent` 4 会话 × 2 turn + `test_daemon` 四场景）绿。
- Wave 6（L4）：bench 阈值 + verify 报告。验收：三口径绿 + 阈值零改动。
- Wave 7（L5）：采用分支 + 五件套 + 断线时序 + tcp 绿 + quic 见证。验收：双端闭环绿。

## C3 最终验收流程（严格可执行）

```sh
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make check-modules && NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make check-duplication && make docs-check
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make test-config test-tools test-runtime
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make test-server test-tui
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make bench-check
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make e2e-move-changes
git status --short && git branch -vv && git worktree list
```

每步记录通过/失败/跳过数；任一步红即停并回写本章对应行；全绿后同步 ROADMAP §8 与本章状态，作者显式授权后提交。worktree/分支删除等待用户确认。

## 附录 C-A 三仓锚点（codeServer888 专用，引用不搬运）

- codex：`app-server-daemon/README.md:1-9,187-192` pid/lock/startup 三件 + `app-server/src/lib.rs:172-179,912-964` 出站路由 + `controller.rs:229-293` 配对撤销 + `exec-server/client_transport.rs:255-320` 会合续传 + `relay.v1.proto:5-43` resume/heartbeat。
- opencode：`packages/opencode/src/server/server.ts:72-121` listen/端口回退 + `mdns.ts:6-18` + `handlers/event.ts:9-48` 首帧 connected/256/心跳。
- grok-build：`leader/mod.rs:1-33` 单机唯一 + `file-lock` 选主 + `pager-bin:335-440 connect_or_spawn` + `hub-sdk/admission.rs:1-190` 三级门 + `demux.rs:110-555` per-session inbox + `-32016 retryable` 单源。
- 本仓分支现货：`.worktrees/unblock-outbound-wss:feat/outbound-wss-resident:11609d6`（`relay.link.pas` 353 行，L5 采用起点）。

## 附录 C-B 审查记录（3 轮 + 并发优化，已执行）

- 完整性审查：G1–G6 + P0a–c + P1a–c + P2a–b 共 16 项逐行对 §C1，无遗漏；依赖无遗漏（L6 前置、分支采用、core 反哺三条均有波位）；验收项无遗漏（每行有门测形）。
- 一致性审查：Wave 2 三刀串行（同涉 config/tools/runtime 不并行）；Wave 0 两路并行（docs vs ROADMAP 不同文件）；无过度设计（QUIC/P2P/多 hub/入站监听均书面拒，不建任务）；L 编号冻结、执行序单声明，无矛盾。
- 可执行性审查：每刀修改对象到文件/函数/键级；验证命令均为现存 Makefile/scripts 目标；完成标准均为可断言谓词；kill -9/三信号/bench 数值三项以“纯面先行 + 命名门测”收敛，无无法验收项。
- 并发优化：Wave 0（2 路并行）+ 波间全串行；Wave 2 内三刀因同涉 config schema 串行；总并发度 2，读多写少。core 反哺（MemoryLimitBytes/QUIC 门面）按需新开 worktree，不在本章波内。

本章为 codeServer888 可施工化最终版本，无已知遗漏、冲突或无法执行项，可直接按波执行。

---

# L5 hub 薄中继深化整改 Plan（R-series · 2026-10-04 · 现行单源追加章）

> 当前目标：L5 hub 薄中继深化 — stats / audit / link 本地形态 + 六项 DEFERRED 重入 harness 预备。
> 本章是该目标的执行单源。执行只认本章，进度只认 `docs/plans/ROADMAP.md`。
> 范围限定：`server`（含 `server.relay.*` / `server.diag` / `server.daemon` 接线 / `server.agent` 去重接线）+ `config` hub 键 + `tests/server` 门测 + 相关 CONTRACT / 主源 / diag 指针文档。内核业务、TUI、provider、tools、workspace 不在本章改动。
> 纪律：一次一波，跨波串行，波内独立文件可并行（写任务窄并发 ≤2）。core 缺口只走 worktree 反哺，本章无 core 改动。测试只认 `nextpas.core.test`。关键设计对照见附录 R-A，实现不 `uses` 对照仓。
> 语言风格：陈述采用肯定语气，直接说明形态与判据。

## R0. 基线事实（2026-10-04 实测，本章证据底座）

- 源码：`src/code888.server.relay.pas` 77 行（票据窗/退避/心跳纯面）/ `relay.dial.pas` 185 行（首跳回环）/ `relay.link.pas` 482 行（常驻 link）/ `relay.stats.pas` 297 行（`(transport,tenant)` 64 键表 + 握手耗时/重连/isReplay/shed + 均时）/ `relay.audit.pas` 206 行（六形 256 环 + 溢出记数）。接线：`server.agent.pas:2663-2664` 本地去重记 `('local','')` + dedup 审计；`server.daemon.pas:3090-3126` 双入口随 `ACfg.hub.transport` 装配 link；`server.diag.pas:48-51` 送达快照行纯构造；`server.http.pas` 入站承载与 link 零交叉。
- 门测：`tests/server/test_http.lpr` 32 用例全绿（含 L5 十四件：backoff jitter / resolve chain / heartbeat tenant / lifecycle absent / outbound parse / transport gate / tcp loopback / stats pure / audit pure / refused redial / wildcard bind / lan-ip dial / reconnect timing 10.1s / hub route dual-end + 越租 REFUSED）。`test_daemon` C10 shed 源键断言现发射值仅 `local-d37`。`test_agent` D3 双端深化 +1。
- 文档：`codeServer888.md` §5/§5a/§12 L5/§13.1-13.4 + `server/CONTRACT.md` §9.4 relay 行（link 十四件 + 门测 17→32 + D3 +6 断言）+ `config/CONTRACT.md` §19 hub 五键 + `diag-coverage.md` relay 指针行 + ROADMAP §8:1191/1193/1196（本地三步增量 + 六项 DEFERRED 延期，非 DROP）。
- 六项 DEFERRED（ROADMAP §8:1196）：① `auto/wss` 真 hub 双端闭环 ② `tcp` 跨物理主机 ③ `quic` 真门面 ④ 真重连 e2e 时序 ⑤ `isReplay` 租户级计数 ⑥ hub 审计 DB 落盘。重入条件：对端 / 组网 / 门面 / 存储任一到位即开新刀。
- 工作区基线：本 worktree detached 于 `27e5bfc`，开工时 `git status --porcelain` 空。主仓另有 9 个同基线 worktree 并存，只读感知，不互写。
- 不确定项：全量 `make test` 本轮未重跑 `[未验证]`；高负载下 reconnect timing 命中率 `[未验证]`；CI 是否设置 `CODE888_TEST_LAN_IP` `[未验证]`；opencode 服务端隐藏租户桶 `[未验证]`。

## R1. 差距—根因—目标总表（全部有行级证据）

### R1.1 正确性组 P（先行）

| ID | 问题（位置证据） | 根因 | 目标形态 | 任务 |
|----|------------------|------|----------|------|
| R-P1 | 心跳纯面为 stub：`RelayHeartbeatKeepsAlive`（`relay.pas:72-75`）只判 `AHeartbeatSec >= 0`，`AIdleSec` 实参被忽略；门测只断言 True 形（`test_http.lpr:1531-1537`） | 纯面先占位，liveness 语义未冻结 | `RelayLivenessExpired` 纯函数：`deadline = min(4×heartbeat,120s)`，仅 RTT 重装，无进展不续命，时钟回拨永假 | R-T1 |
| R-P2 | 送达等式实现与规约差一项：旧规约字面六项 `Enqueued = Flushed + DropClosed + PumpLost + SlowDrop + DetachLost`（主源 §7/§13.2）与帧/字节量纲冲突；`TenantDeliveryBalanced`（`daemon.pas:2320-2326`）收 `ADropClosedFrames` 实参却丢弃；`DiagDeliveryLine`（`diag.pas:48-51`）连形参都无 DropClosed | 等式分两处实现，桶归属与量纲约定未统一书面 | 字节五项配平 + 帧列并查 + 良构守卫；diag 行加 `dropclosed_frames` 展示列与 `balanced=` 判据；CONTRACT 与主源 §7 同步收敛 | R-T2 |
| R-P3 | 本地租户键恒空：`agent.pas:2663` 记 `('local','')`，stats 键 tenant 维在本地路径无来源；`§13.2` 按租户分列在引擎侧无租户供给 | 租户来源归 hub，引擎本地路径未定义回退 | 本地回退语义冻结：缺席租户记 `''`，文档明确该键为本地聚合键；hub 路径 tenant 由 link 配置透传，键形态不变 | R-T3 |
| R-P4 | 退避 jitter 分家：`RelayBackoffSec`（`relay.pas:58-69`）无 jitter（注释“调用方加”）；jitter 只在 link（`link.pas:150-156` 确定性 hash 0..499ms）；纯面不可复现完整时序 | 时序函数拆两层，单测覆盖止于半截 | `RelayReconnectDelayMs(AAttempt, AServerHintMs)` 纯函数：backoff + jitter + 服务端 hint 取严 + 60s cap + 300s 钳制上界；link 改调它 | R-T1 |
| R-P5 | 审计 Detail 无界：`TRelayAuditEvent.Detail`（`audit.pas:38-46`）无长度帽；`RelayAuditAppend`（`:99-121`）满环 O(n) 前移 + 无界串累积，长 Detail 下内存无界 | 环有界而载荷无界 | Detail 256ch 截断（超限加 `...[truncated]` ASCII 标记，日志安全），纯算单源，门测钉住 | R-T4 |
| R-P6 | 均时无窗口：`RelayStatsAvgHandshakeMs`（`stats.pas:127-131`）为进程累计均值，长期运行稀释近期变化 | 统计只有累计，无窗口语义 | 文档冻结累计语义 + `RelayStatsReset` 为测试与运维复位点；窗口均值列后继，不在本章实现 | R-T8 文档行 |

### R1.2 结构组 S

| ID | 问题（位置证据） | 根因 | 目标形态 | 任务 |
|----|------------------|------|----------|------|
| R-S1 | `-32002` wire 散写：本地 D37（daemon C10）、审批表满（`approval-shed` 无 source 键）、未来 `tenant-relay` 三处各拼各的；grok 有 `overloaded_response` 单源（`admission.rs:48-60`） | 过载帧无构造单源 | `relay.pas` 新增 `BuildShedResponse` 纯函数：入参 id/session/tenant/source，出参 JSON；两现发射点改调它 | R-T5 |
| R-S2 | 转发语义缝空：`DialOnce`（`link.pas:317`）透传帧直接丢弃（“L3a 后刀”）；测试桩 hub route（`test_http.lpr:1184-1194` 单邮箱串行）只有存取两帧，无“可重放 / 不可重放”分类 | 帧级路由绿了，载荷分类未落纯面 | `RelayFrameReplayable` 纯函数：查询/订阅帧可重放，副作用执行帧不可重放；link 注释 + CONTRACT 落转发分界 | R-T5 |
| R-S3 | 拨号公共头重复：`dial.pas:159-166` 与 `link.pas:275-284` 各拼一次 Bearer/Tenant 头 + URL 透传 | 首跳证明与常驻两条路各写一遍 | 抽 `RelayDialHeaders` 纯函数（URL 修整 + 两头构造），两路同调一源 | R-T5 |
| R-S4 | 锁序无文档：`GLinkMu`（link）+ `GStatsMu`（stats）+ `GAuditMu`（audit）三锁；Stop 先放 LinkMu 再 join（`link.pas:420-430` 正确），但顺序无书面冻结 | 正确实现缺书面契约 | link 头注冻结锁序：`LinkMu` 外层，`StatsMu`/`AuditMu` 内层，单向不交叉；Stop 先放锁再 join | R-T8 文档行 |
| R-S5 | 传输归一分家：`HubTransportNormalize`（config）与 `RelayTransportEffective`（`link.pas:160-171`）同做大小写去空折叠，分两处 | 同域归一分模块各做一遍 | 职责书面切分：config 做 schema 钳制，link 做生效落定；双向引用对方 CONTRACT 节，不合并不复制 | R-T8 文档行 |

### R1.3 门测 harness 组 T（本章核心交付）

| ID | 问题（位置证据） | 根因 | 目标形态 | 任务 |
|----|------------------|------|----------|------|
| R-T1① | ① `auto/wss` 真 hub 双端零 harness：现有只有本地桩（dial 回环 `test_http:1613`、tcp 回环 `:994`、hub route 帧级 `:1375`）；无对端开关/env/跳过语义 | 真对端缺席时无诚实验证手段，延期正确，但重入脚手架缺 | `CODE888_TEST_HUB_URL` 开关：缺席记 Skip，存在跑双端问答 + 审批 + 远端三条补齐零重放 | R-T6 |
| R-T1② | ② `tcp` 跨主机半预备：`LanIpForTest` 读 `CODE888_TEST_LAN_IP`（`test_http:710-714`），缺席回环无害化；缺第二主机 fixture + 跨机四场景 harness + Skip 语义（现多为静默 Exit） | 同机双线程验证了 listener 形态，未验证跨机路由 | `CODE888_TEST_CROSS_HOST` 开关 + 跨机四场景命名（拨通 + 问答 + 审批 + shed），缺席记 Skip | R-T6 |
| R-T1③ | ③ `quic` 真门面无 e2e harness：门双分支已断言（`test_http:453-460`），真机只有退出码 3 见证日志；bridge §4 门面名与 pin 条件未展开为 harness 输入 | 门面未到，纯面先行正确，重入开关缺 | `CODE888_TEST_QUIC_FACADE` 文档开关 + pin 跟进清单；门面到达前默认路径保持 WSS/TCP | R-T6 |
| R-T1④ | ④ 真重连时序缺真链路 harness：`RefusedRedial:1142` + `ReconnectTiming:831` 杀的是同机桩；同端口重启失败降级少断言（`D1>D0` 条件分支） | 本地骨架绿了，真断线（杀 hub/断网/iptables）无开关 | `CODE888_TEST_CHAOS` 开关：up→down→backoff→reconnect→up 全时序 + 记数/审计 + cursor 零重放 + 本地 turn 不受影响；端口复用失败记 Skip 分支 | R-T6 |
| R-T1⑤ | ⑤ `isReplay` 租户级零 harness：现有仅本地单键（S3 `test_http:312`）+ 纯表（`:1467`）；2 租户×128 并发、A 超限 B 100%、租户级等式零桩零开关 | 租户桶归 hub，引擎侧并发 harness 缺 | `CODE888_TEST_TENANT_SCALE` 开关：2 租户×128 并发洪泛 + 送达等式按租户成立 + stats 键断言；缺席记 Skip | R-T6 |
| R-T1⑥ | ⑥ hub 审计 DB 零 harness（设计如此）：256 环为同形前置，DB（四类 + 90d + 写策略）归 codehub888；六环→四类映射未冻，交接点（同步/异步/批量/失败）全空 | DB 权威在外部，本仓只留指针正确，但映射清单缺 | 映射表冻结（六环→四类归类：dedup/shed/reconnect 归类行）+ 90d 验证查询指针 + 交接点 checklist；实现归 codehub888 | R-T6 |
| R-T2 | 时序门脆弱：reconnect timing 多段轮询累加远超 10.1s（`test_http:831-983`）；`J0<>J1` 尖锐不等（`:364`）非零失效率；Stop 后 600ms 双零增长固定窗；端口复用条件断言缺口 | 时序断言写死了单点值，负载抖动无容差 | 轮询预算文档化 + jitter 断言改区间/分布形 + Stop 窗按负载分档 + 端口复用分支显式 Skip | R-T7 |
| R-T3 | 桩保真度不足：hub route 单邮箱串行（`:1184-1194`），无并发、无规模、无载荷帽 | 桩只证路由形状，未证并发与压力 | 桩加并发上限声明 + 载荷 64KiB 帽引用 + 超限行为（REFUSED）门测；128 规模走 ⑤ 开关，不进默认门 | R-T7 |
| R-T4 | 发射点无看守：`tenant-relay` 零发射点正确，但无编译期/门测看守保证 `local-d37` 为唯一现发射值；daemon 侧 isReplay 零命中 | 约定只活在注释，门测不看守 | `test_http` 加发射源白名单断言（现发射值集合 == `['local-d37']`）；daemon 侧 isReplay 经 S3 复用声明，不另建重复门测 | R-T7 |

### R1.4 文档组 D

| ID | 问题（位置证据） | 根因 | 目标形态 | 任务 |
|----|------------------|------|----------|------|
| R-D1 | R3 路由行过期：`server/CONTRACT.md:82` 仍写“R3 多租户路由增量（NEXT，未实现）”，而 L1a/L1b/L2 + L5 本地形态已落地 | 增量落地后旧行未改状态 | 该行改状态为“本地形态 DONE，真桶/DB 归外部（见 §9.4 + 主源 §13）”，语义零改 | R-T8 |
| R-D2 | diag 指针行过薄：`diag-coverage.md:25` 单行指 CONTRACT + test_http；等式修正（R-P2）与映射冻结（R-T1⑥）后指针不同步 | 指针纪律好，但内容增量未跟 | 指针行补等式（字节五项 + 帧列）与映射表位置，不复制语义 | R-T8 |
| R-D3 | 交接 checklist 缺：§13.2-13.3 权责清晰，但重入工程清单（env 名、桩形、规模、Skip 口径）散在 §13.1 文字里 | 验收标准有，重入操作清单缺 | 主源 §13 补重入 checklist 表（六项 × 开关/桩/规模/Skip），门测名逐项对应 | R-T8 |
| R-D4 | 对照行过期：`reference-codebases.md:787-789` 写“hub 专项实证行本期不新增” | 本轮三仓增量（liveness/退避单源/cursor-ack）已出结论 | 附录对照节，不改既有冻结行 | R-T8 |

### R1.5 超越机会组 O（本地可做，三家暂缺）

| ID | 机会（证据） | 目标形态 | 任务 |
|----|--------------|----------|------|
| R-O1 | 本地可算闭环：64 键 + `DroppedKeys` + 256 环 + `DroppedOldest` + 送达快照行，三家无租户/帧级可告警计数（codex 仅 warn，opencode 零 Metric，grok 无帧级两项） | diag 行 + CONTRACT 指针 + 门测锁死，形成三家没有的本地闭环 | R-T9 |
| R-O2 | 等式规约收敛（字节五项 + 帧列并查，R-P2 落定后）：超越 codex warn 了事与 opencode 无全局计数 | 租户级等式门测（纯算 + 快照行） | R-T9 |
| R-O3 | liveness 纯函数（R-P1 落定后）：grok 有 Rust 版，codex/opencode 缺字节时钟；Pascal 版为本仓独有可测形态 | 纯函数 + 四边门测（到期/窗内/空闲/回拨） | R-T9（并入 R-T1 门测） |
| R-O4 | 过载 wire 单源（R-S1 落定后）：防两处手写漂移，grok 教训单源化 | 双发射点共用一源 + schema 顺序快照 | R-T9（并入 R-T5 门测） |

优先级：R-P2（等式规约收敛）> R-P1/R-P4（liveness + 退避单源）> R-P3（租户键）> R-S1/R-S3（wire 单源 + 头单源）> R-T1①-⑥（六项 harness，目标核心）> R-T2/T3/T4（门测硬化）> R-D1-D4（文档同步）> R-O1-O4（超越锁死）。

## R2. 实施顺序总览（依赖、风险、收益排序）

```text
Wave 0  T0 基线审计（只读）—— 无前置；全后续的前置
  → Wave 1  T1 文档真相（docs）+ T2 feeder 有界（provider）+ T5 flock 语义（tools）三路并行 —— 前置均为 T0；不同模块不同文件，并发度 3
  → Wave 2  T3 池注册表（runtime）+ T9 profiling 门控（bench/docs）并行 —— 前置 T1（T3）/ T0（T9）；不同文件，并发度 2
  → Wave 3  T4 server 三池进表（server）单刀 —— 前置 T3
  → Wave 4  T6 观测三指标（runtime + bench）单刀 —— 前置 T3/T4
  → Wave 5  T7 N 路形状 + 组合冻结（server tests/docs）单刀 —— 前置 T1/T4；三面同刀内串行
  → Wave 6  T8 连接复用（provider/server）+ T10 guards + bench 分级（scripts/bench/docs）并行 —— 前置 T3（T8）/ T2–T7（T10）；不同文件，并发度 2
  → Wave 7  T11 总验收 —— 前置全部；全绿后同步 ROADMAP §8，作者授权后提交
```

> 根因注记（2026-10-04 实测驱动，已定位并修复）：`test_daemon` 在 T4 落地后于
> C4 之后挂起（C4 510ms 绿、C5 永不到；clean-base 12 连绿，T4 存在时 7 次挂起）。
> 根因：SHUT 关停（`PoolShutdownBounded` → `ShutdownTimeout`）永久关闭池，
> 而 T4 同名同配复用把已关池交还下段（C4→C5 同配 8/0 相邻），core 关后提交静默
> 丢弃 → 客户端读侧永 block。修法：`TPoolRegistry.ReleasePool` + daemon 段收尾
> 释三条目（下段重建新池，与 T4 前每段直建语义一致；recap-rebuild 保留作同段
> 内异配安全网）。T3/T4/T6/T7/T10 按原计划全量落地；T8/T9 走计划内 B-defer
> 分支（书面决议，非范围削减）。

排序理由：审计与措辞先行防返工（G1 字面陷阱是最大风险）；T2/T5 只需 T0（与 T1 无文件重叠）故与 T1 同波三路并行，省一波；
T9 只需 T0（bench/docs 只读 + 决议页）故与 T3 同波并行；server 采用在注册表之后（依赖方向）；观测在采用之后（快照以注册表口径为准）；
N 路门测在组合冻结同波（语义与门测同源）；T8 只需 T3（与 T4–T7 的 server tests 无文件重叠，但为避与 T4/T6/T7 同改 server 代码/门测，排至 T7 之后）；
T10 只需 T2–T7 的数字落定（与 T8/T9 无关）故与 T8 同波并行（scripts/bench/docs vs provider/server，不同文件）；收尾总验收。
单模块纪律：每刀主模块唯一；跨模块只允许薄装配（快照读面/文面同步），禁止业务逻辑；T6/T7 分波串行（先后动 bench/门测与 server 门测，防同文件冲突）。

## R3. 任务明细（问题→整改任务→验收标准）

### T0 基线审计（前置：无；主模块：无，只读 + 落盘审计行）

- 问题：G2–G9 现状无统一快照（池位点、feeder 上限、core 现货、热点、gate 调参），新刀必与现状冲突。
- 根因：连续收口后无池域已立/剩余对照表。
- 目标形态：一份审计表：每池 → 文件:行/上限/长度类/去留裁决；core 池符号在 pin `34e7968e` 存在性结论；热点剖析初值；gate 默认调参值。
- 整改方案：只读；`grep` 池位点（`ThreadPool(` 全仓 + `FeederPool` + `TConnSink` cap）+ 在现有 core 检出（Makefile `NEXTPAS_CORE` 缺省 sibling 路径或显式覆盖）上只读查池符号存在性，不改 core；
  需反哺时才按 AGENTS 规则 7 开新 worktree；bench 快跑取初值（`bench-check` 快体）+ 通读 `benchmarks/turn/bench_turn_real.lpr` 波形与阈值行（T10 分级前置）；
  输出本章 R0 定稿 + ROADMAP §8 审计行（只增一行，不改旧正文）。
- 涉及范围：docs 只增审计行；不碰 src/tests/bench。
- API/架构调整：无。
- 实现顺序：Wave 0 首刀。
- 前置依赖：无。
- 测试与验证：`sh scripts/check-modules.sh` exit 0 + `sh scripts/check-duplication.sh` exit 0 + `grep -c ThreadPool src/*.pas` 数复核 + core 符号查有结论（存在/缺席二选一，缺席即 T8 走 defer 分支）。
- 性能要求：无（只读）。
- 兼容性/迁移影响：零行为变更。
- 完成标准：R1 全行有去向；core 现货结论落盘（T8 前置解除）；热点初值落盘（T9 前置解除）；审计行进 ROADMAP §8。

### T1 目标重定义 + 文档真相（前置：T0；主模块：docs）


- 问题：G1（字面陷阱）+ G10（三处过期）。
- 根因：§8 初稿方向先于 C6 实证；收口后归档滞后。
- 目标形态：收敛重定义冻结（管理收敛 + 按长度分离，C6 门测为证）；draft 头旧数订正为 21/20/五阈值；本文件 P1 硬门句订正为“sched 五阈值 + combo 已进硬门，重型波形见 T10 分级”；
  grok edit-hl 快照注“307 为 2026-09-25 活体快照，现单全局 worker”；draft §8/§9 顶部加档案声明“执行见本章，余文备查”（不动正文）。
- 整改方案：改 `docs/plans/concurrency-scheduling-draft.md` 头 + §6 C6 行措辞注（只加注，不改冻结行）+ 本文件 P1 行订正 + `reference-codebases.md` 对应行注；
  ROADMAP §8 增目标 8 行（重定义一句话 + 本章指针，不改旧流水）。
- 涉及范围：docs 5 文件；不碰 src/tests/bench。
- API/架构调整：无（文字冻结，后续 T3/T7 的 CONTRACT 改字以此为准）。
- 实现顺序：Wave 1，T0 之后。
- 前置依赖：T0（措辞以审计表为准）。
- 测试与验证：`make docs-check` 绿；`grep -rn "收敛为一个" docs/plans/concurrency-scheduling-draft.md` 仅剩历史行 + 重定义注；ROADMAP §8 有目标 8 行。
- 性能要求：无。
- 兼容性/迁移影响：纯文档；外部引用链接保持。
- 完成标准：G1/G10 逐项闭环（一项一谓词）；后续刀的 CONTRACT 措辞与本刀一致（T11 抽查）。

### T2 feeder 有界（前置：T0；主模块：provider）

- 问题：G3（唯一无界线程项）。
- 根因：活流桥接只补可观测未补准入。
- 目标形态：feeder 上限（默认 = turn 池上限同值收敛或独立常量，二选一 T0 定；注入 `SetFeederMaxWorkers` 供门测）+ 满时具名 shed（fail-closed 可重试，`retryable:true` 同族，落 tool_result/error 不静默丢）+
  `FeederLive` 峰值门测钉住；若 T0 证伪“core 侧已有界”（core 客户端自带界），则改为书面证伪 + 上限对齐 core 口径，不叠床加门。
- 整改方案：`src/code888.provider.http.pas` 加 cap + `TryAcquire/Release`（复用 `core.sync` 既有原语，不新手写锁；sched gate 同形 `TryEnter` 优先）；
  建流前取位、feeder 退出归还、`finally` 配对；满即具名错（不建流、不占位）；门测 `tests/provider/test_provider.lpr` +2（满 shed 具名 + 峰值恒定；红态缺符号/行为失败双段）。
- 涉及范围：provider 实现 + provider 门测；不碰 runtime/server 语义。
- API/架构调整：新增 `SetFeederMaxWorkers/FeederLivePeak`（provider 内聚；公开面仅测试/运维注入，不进 `TLLMProvider` 主面）。
- 实现顺序：Wave 1，与 T1/T5 并行（不同模块；只需 T0，不需 T1 措辞）。
- 前置依赖：T0（上限初值 + core 是否有界结论）。
- 测试与验证：`make test-provider` 绿（含新增 2 项）+ `make test-runtime` 绿（无回归；feeder 为 provider 内聚，turn 语义零改）+ 全量 `make test` 绿（收尾 T11 复核，日常以两套件为准；命令以 Makefile 目标为准）。
- 性能要求：单 turn 建流延迟零增加（快路径 `TryAcquire` 非阻塞）；`bench-check` 统一句（阈值零改动）。
- 兼容性/迁移影响：大并发下新增具名 shed（此前无界恒收，改为有界 shed；fail-closed 可重试，客户端按 `retryable` 退避；wire 码沿用 `-32016` 同族，不新立码）。
- 完成标准：feeder 峰值门测绿；`FeederLive` 在洪泛下恒 ≤ 上限；无 `Shutdown` 配对残留（`WaitAllTimeout` 有界收尾沿用既有语义）。

### T3 池注册表（前置：T0/T1；主模块：runtime）

- 问题：G2（无注册表）+ G13（去留未裁决）。
- 根因：按刀追加建池。
- 目标形态：新单元 `code888.runtime.pool`（命名池注册表：`Register(Name, MaxWorkers, LengthClass)` + `Acquire/Release` 薄面 + `Snapshot` 三指标初版 + 长度类枚举 `plcDispatch/plcTurn/plcPump/plcTeam/plcAux`（落地公开面为 `RegisterPool/FindPool/ReleasePool/NoteTask/Snapshot/PoolCount`，见 `src/code888.runtime.pool.pas:68-81`；Acquire 语义由调用方持有接口 + Shutdown/ReleasePool 覆盖）；
  跨长度必分池由注册表注释 + `check-modules` 章节锁冻结，不靠口头约定）+ team 池进表（同值搬运，行为零变；daemon 三池留待 T4）+
  TUI/Hedge/complete 去留裁决书面（三行：TUI 亲和独立豁免 / complete 薄适配零改 / Hedge 归 core 零改）。
- 整改方案：新建一单元 + `runtime.sched` 旁立（`uses` 仅 `core.thread.intf + core.sync`，已登记面，不新增 core 依赖；需新面则先改 registry + bridge §4；
  如 `check-modules.sh` 有单元枚举需同步加白，以 `check-modules` 绿为准）；
  注册表只做建池单源与快照，不做调度决策（决策仍归 `sched`，防两门打架）；team 侧 `TSubagentTeam` 建池经注册表（上限 `kTeamMaxMembers=8` 同值，行为零变）。
- 涉及范围：runtime 新建一单元 + team 建池点；不碰 server 调度语义、不碰 TUI/Hedge 实现。
- API/架构调整：新增 `code888.runtime.pool`（`TPoolRegistry` + `TPoolLengthClass` + `TPoolSnap`）；`module-registry.md` runtime 行 + bridge §4 同步登记（若有新 `uses`）。
- 实现顺序：Wave 2，与 T9 并行（不同文件）。
- 前置依赖：T0（位点表）+ T1（重定义措辞）。
- 测试与验证：`make test-runtime` 绿（含注册表 3 项：建池单源/跨长度分池注释断言/快照初版）+ `check-modules` 绿 + `check-duplication` 绿。
- 性能要求：注册表快照单锁读（`GStatsMu` 同形）；建池路径零额外阻塞。
- 兼容性/迁移影响：同值搬运零行为变更；旧直调 `ThreadPool(` 位点逐个迁注册表，遗漏由 T10 池接线 guard 拦截（白名单以 §落地/`scripts/check-modules.sh` 为准：注册表实现内建池 + `tui.runtimeport` TUI 豁免 + `runtime.subagent` 过渡期直建；T10 落 guard 载体，此处只定名单）。
- 完成标准：team 池经表建池（daemon 三池留待 T4）；`grep -rn 'ThreadPool(' src/` 仅剩白名单位点（复核谓词）；G13 三行裁决落盘（registry 注释 + CONTRACT 行）。

### T4 server 三池进表（前置：T3；主模块：server）

- 问题：G2 剩余（server 侧三池未进表）。
- 根因：收敛分两步（runtime 先立表，server 后采用）。
- 目标形态：`server.daemon.pas:2027-2035` 三池建池经注册表（`GConnMaxWorkers/GTurnMaxWorkers/GAsyncMaxWorkers` 值与语义逐字保持；关停编排 `WaitPoolDrainBounded + PoolShutdownBounded + 阶段机` 原样搬运）；
  C5-A `FreeDeferred` + H-B/H-C 关后门 + F1 等位队列语义零改。
- 整改方案：仅改三处建池调用点为注册表入口；关停顺序与阶段机不动；门测零新增（放行路由由既有 C6/C9/C10/H 全套件覆盖：`test_daemon` 全绿即回归锚）+
  接线谓词：`grep -n 'Register\|PoolRegistry' src/code888.server.daemon.pas` 三处建池经表（值不动），改回直调即谓词红。
- 涉及范围：server daemon 建池三行 + 注册表消费；不碰 turn 语义、不碰 reactor。
- API/架构调整：无（调用点迁移；`SetConnMaxWorkers` 等注入签名恒同）。
- 实现顺序：Wave 3 单刀（与 T5 已分波；T5 在 Wave 1）。
- 前置依赖：T3（表已立）。
- 测试与验证：`make test-server` 绿（`test_daemon` 全数 + `test_agent` 全数逐字绿，无新增即回归锚）+ 接线谓词绿 + `check-modules` 绿。
- 性能要求：`bench-check` 统一句；C9 两档读数（`PoolStarted=8` 持平）零漂移。
- 兼容性/迁移影响：零行为变更；运维注入值语义不变。
- 完成标准：三池经表建池（谓词绿）；`test_daemon`/`test_agent` 全绿；C9/C10/F1 门测逐字绿。

### T5 flock 极端语义（前置：T0；主模块：tools）

- 问题：G14（phantom/截流未点名）。
- 根因：E3 六项覆功能，极端语义未显式点名。
- 目标形态：两条等价门测（独占排队者截流防写饿死 + 取消无 phantom 残留）或书面证等价已覆；语义零改。
- 整改方案：`tests/tools/test_tools.lpr` +2（直驱 `flock`：独占等待者后到读排队 + 取消后同路径可立即重取）；实现零改（若门测红则修实现，不预设实现改动）。
- 涉及范围：tools 门测（+ 实现iff红）；不碰 runtime/server。
- API/架构调整：无。
- 实现顺序：Wave 1，与 T1/T2 并行（不同模块；只需 T0）。
- 前置依赖：T0。
- 测试与验证：`make test-tools` 绿（含新增 2 项）+ `check-duplication` 绿。
- 性能要求：无（纯语义门测）。
- 兼容性/迁移影响：零。
- 完成标准：两项绿或等价已覆书面证（门测注释 + CONTRACT §6.1 行）。

### T6 观测三指标（前置：T3/T4；主模块：runtime；server tests/bench 薄装配豁免）

- 问题：G6（三指标缺两角 + 闲置回收/泄漏告警零门测）。
- 根因：观测随刀追加。
- 目标形态：每注册池快照 `{Peak, HitRate(复用命中), DrainLeft(排空残留)}`（口径：线程池 `HitRate = 1 - 新起worker/任务数`（`StartedWorkerCount` 差值口径，worker 复用恒成立）；
  连接复用（T8 如落地）为同路由复用命中，内存池（T9 如落地）为对象复用命中，本刀先落线程池口径，余两种预留字段零值）+
  闲置回收语义（core 池惰性语义 + `ShutdownTimeout` 有界 join 沿用，不自建回收线程；断言：排空后 `PendingCount=0` + 关停丢弃配对，`StartedWorkerCount` 不预增）+
  泄漏告警计数（关停丢弃 `ShutdownDropCount` 同族：`ShutdownDropped/DrainDropped/AsyncDropped` 已有，补池侧配对读面）；`TurnStats` + `ReactorBench` + `ConnDeliveryStats` 口径不动，只增注册表聚合读面。
- 整改方案：注册表聚合快照（单锁一次取齐，`GStatsMu` 同形）+ `benchmarks/phase1/bench_phase1.lpr`（`bench-check` 实际跑的二进制）增 `poolReuse` 行 +
  `benchmarks/sched/bench_sched.lpr` 同函数体镜像 + `scripts/bench-check.sh` 阈值行（5 轮最差 ×5 口径，与 combo 同口径）+ 门测 `test_sched` +1（快照三指标合一：峰值/命中/排空残留；峰值已由 burst-50 覆盖）；
  闲置回收只做语义冻结（core 惰性 + 有界 join），不建回收线程（拒第二套回收器）。
- 涉及范围：runtime 注册表 + sched 门测 + bench 两文件 + bench-check 阈值行；server stats 只读消费。
- API/架构调整：`TPoolSnap` 增两字段（`HitRate/DrainLeft`，余类预留零值）；`module-registry` 不动（无新 core 面）。
- 实现顺序：Wave 4 单刀（与 T7 分波，防先后动 bench/门测与 server 门测冲突）。
- 前置依赖：T3/T4（池已进表才有聚合口径）。
- 测试与验证：`make test-runtime` 绿（含新增 1 项快照三指标）+ `bench-check` 绿（含新增一行阈值，旧阈零改动）+ `make test-server` 绿（只读消费无回归）。
- 性能要求：快照单锁；bench 新增行阈值按 5 轮最差 ×5 口径（与 combo 同口径）。
- 兼容性/迁移影响：只增读面；旧计数器口径不动。
- 完成标准：三指标逐池可读（线程池口径落定）；命中/排空门测绿；泄漏告警有数（关停丢弃配对读面）。

### T7 N 路形状 + 组合冻结（前置：T1/T4；主模块：server；docs 同刀串行）

- 问题：G7（N 路缺口）+ G8（调参未冻结）+ G9（组合文档债）。
- 根因：E4 先落最小证据；实现跑在文档前面。
- 目标形态：N 路门测（N=16 会话各提交 1 turn，总量 16 < C9 TIER_A 64：本门为形状证据非洪泛证据，C9 64/128 档仍为洪泛证据；
  lane 混合：agent/file/meta 至少三 lane 各 ≥2 会话 + 三元同断言：同会话二次提交串行（同 id 次 turn 等待首 turn 完成）× 跨会话并行（16 首 turn 并行进入）× agent lane 峰值恒定 ≤8 + 排空零残留（`Completed==16` + `QueueDepth` 归零））+
  gate 调参冻结（`GATE_DEFAULT_MAX_ENTRIES=10000/GATE_DEFAULT_EXPIRE_MS=0`（`gate.pas:28-29`）+ 超限宁超限不断 correctness + `QueueDepth` 读面）+
  组合语义文字冻结（门序 session FIFO → 全局 lane；
  死锁自由：排队者不占池位 + accept/泵线程永不阻塞 `Enter` 只 `TryEnter`；取消传播矩阵：turn 取消不波及后台 jobs（D32 沿用），`RequestCancel` 线程安全（S14 沿用）；
  C5-B Inbox64 + 唯一 drain 语义保持：零改，TC-MS-008/008a 点名）+
  回显接线后继书面 defer（TUI/信号，不在本章实现）。
- 整改方案：`tests/server/test_agent.lpr` +1（N 路形状，会话语义形归 agent 文件为缺省；洪泛形才进 daemon，T0 确认缺省不变）+
  `docs/server/CONTRACT.md` §3.2 E4 行增三段冻结文字 + `docs/session/CONTRACT.md` 交界行指针（只增文字，不改实现）+
  `server.gate.pas` 调参常量注释冻结（值不动，只冻语义）。
- 涉及范围：server 门测 + server/session CONTRACT 文字 + gate 注释；不碰调度决策实现。
- API/架构调整：无（文字冻结 + 门测）。
- 实现顺序：Wave 5 单刀（三面同刀内串行：实现注释 → 门测 → 文档）。
- 前置依赖：T1（措辞）+ T4（池已进表，峰值口径稳定）。
- 测试与验证：`make test-server` 绿（含新增 1 项；负例：测试注入将 agent lane 运行帽 8→2 → 新用例峰值断言红，还原即绿，沿 E4 小帽先例）+ `make docs-check` 绿。
- 性能要求：N 路门测时长 bounded（总量 16，不开 256 常态；5s 关停活性门沿用；共享机高负载抖动按 C9 注记判读，不拿瞬态峰值当判据）。
- 兼容性/迁移影响：零实现变更；草案 §9“缺件”句由本刀闭环（加“已闭环见本章”注）。
- 完成标准：N 路门测绿 + 负例转红验证 + 组合文字冻结 + G8/G9 逐项闭环。

### T8 连接复用（前置：T0 core 确认 + T3；主模块：server；provider 薄装配豁免）

- 问题：G4（复用无细则）。
- 根因：方向态无反哺项。
- 目标形态（二选一，T0 定分支）：A（core 有现货）thin 复用 + 复用命中门测（`PoolHit` 计数 + 二轮同路由复用不断连）；B（core 无现货）书面 defer（不自建第二套池；反哺候选进 bridge §6 队列，不在本章实现）。
- 整改方案：A 分支：provider 出站 `IHttpClient` 实例复用（装配单源持有，不每 turn 新建；provider 已登记 `http` 面，复用不新增 `uses`，新增则先改 registry + bridge；
  复用命中计数器位点 T0 定（缺省 `provider.assemble` 装配单例复用计数，门测 entry-relative 差值））+ MCP 连接按级复用注释冻结；
  B 分支：只写 docs（bridge §6 候选 + 本章 defer 行），零代码。
- 涉及范围：A 分支：provider 装配 + server relay（如涉及）；B 分支：docs only。
- API/架构调整：A 分支无公开面变化（装配内聚）；B 分支无。
- 实现顺序：Wave 6，与 T10 并行（不同文件；与 T4/T6/T7 的 server 代码/门测错波，避同改冲突）。
- 前置依赖：T0（core 现货结论）+ T3（复用计数进注册表口径如需）。
- 测试与验证：A 分支：`make test-provider` 绿（含复用命中 1 项）+ `make test-server` 绿；B 分支：`make docs-check` 绿。
- 性能要求：A 分支复用后握手次数下降（门测计数证，非墙钟口径）；`bench-check` 统一句。
- 兼容性/迁移影响：A 分支零 wire 变更；B 分支零变更。
- 完成标准：A/B 有且仅一分支落地；无第二套池；反哺候选如有则进 bridge 队列（worktree 纪律另行，不在本章波内）。
- 决议（2026-10-04，B 分支落地）：core 有 `http.pool` 现货但 `http.pool.intf` 头注显式禁新消费者（单 owner 拓扑，`test_http_source_contracts` 锁定）→ 走 B 分支：零代码；defer 行见 `docs/nextpas-core-bridge.md` §6.11（含重入条件）；T9 决议页（`docs/plans/verify/pool-profile-20261004.md`）同决议。

### T9 内存三池 profiling 门控（前置：T0 热点证据；主模块：docs + bench；实现条件触发）

- 问题：G5（盲建风险）。
- 根因：方向先于实证。
- 目标形态：profiling 门控结论（二选一）：热路径（帧缓冲/消息数组/patch/JSON 临时区有可量热点）→ 建小对象池（含高水位 + 超限直释不囤积 + 三指标进 T6 口径）；
  不热 → 书面 defer（不建池；热点数据落盘备查）。
- 整改方案：先跑热点（`bench_tui`/`bench_sched` 采样 + FPC `-gh`/HeapTrc 分配计数二选一：core bench 无分配计数现货则用后者，仍不新手写框架）+
  结论落 `docs/plans/verify/pool-profile-<YYYYMMDD>.md` 一页（热点表 + 建/缓决议）；
  建池分支才动代码（`core.mem.blockpool` 等 T0 确认现货面优先，不自建 slab）；建池实现不在本章 R4 验收内（触发时另立单模块刀，本章只验收决议页）。
- 涉及范围：bench 跑测 + docs 决议页；实现分支另行排期，不在本章波内。
- API/架构调整：建池分支：`module-registry` + bridge §4 先登记再实现（纪律；另行排期时执行）。
- 实现顺序：Wave 2，与 T3 并行（bench/docs vs runtime，不同文件）。
- 前置依赖：T0（热点初值）。
- 测试与验证：profiling 页落盘 + `bench-check` 绿；建池分支另行验收（本章只验决议页 + `bench-check` 绿）。
- 性能要求：建池分支快路径零回归（bench 阈零改动旧阈；另行验收时执行）。
- 兼容性/迁移影响：defer 分支零变更；建池分支只复用可清零资源（会话状态/权限裁决/落轨事件永不池化，草案边界沿用；另行排期时执行）。
- 完成标准：决议页落盘（建/缓二选一）；盲建为红线（无热点页不得建池）。

### T10 guards + bench 分级（前置：T2–T7；主模块：scripts + bench + docs）

- 问题：G11（单道锁）+ G12（重型无分级）。
- 根因：guard 只守方向；重型波形抖动未分级。
- 目标形态：`check-modules.sh` 增两段 guard（① D37 数字 guard：读源码常量 16/144、8/48、8/128 + 映射存在（`SchedChannelOf` 名例外 `run_agent→agent`/`image_generate→media` + 判定序全局优先；
  50 进 8 跑 42 排行为由 `test_sched` 锁定，脚本只锁常量与映射存在，不断言 bench 数值）+ ② 池接线 guard：`src/` 非注册表 `ThreadPool(` 白名单（T3 名单），违例红）+
  bench 分级冻结（快体进 `bench-check` 默认门保持 + 重型立 `bench-slow` 手动档：`bench_turn`/`bench_turn_real`/`bench_reactor` 全波形 + `bench_sched` 全量（`bench_turn_real` 先读后定阈或 defer，T0 已读）阈值文件落盘 + 方法留痕，不进默认门）+
  后继候选书面冻结一行（grok 通知三形态等：方向备查，不实现）。
- 整改方案：脚本增两段（`grep` 常量/映射 + 白名单 + 失败具名，沿既有 `layer()` 范式）+ 新增 `bench-slow` Makefile 目标（重型波形手动聚合，不进默认门）+
  `benchmarks/` 阈值文件 + `scripts/bench-check.sh` 分档注释（默认门不动）+ docs 两行（bench 分级口径 + 后继候选）。
- 涉及范围：scripts + Makefile + benchmarks + docs；不碰 src 语义。
- API/架构调整：无。
- 实现顺序：Wave 6，与 T8 并行（不同文件）。
- 前置依赖：T2–T7（数字与快照落定；与 T8/T9 无关）。
- 测试与验证：`sh scripts/check-modules.sh` exit 0 + 双负例转红（`kSchedGlobalMaxRunning` 改 17 即红 + 非注册表直调 `ThreadPool(` 加一处即红，还原即绿）+ `make bench-check` 绿 + `make bench-slow` 手动绿。
- 性能要求：guard 本身毫秒级；bench 阈值旧阈零改动。
- 兼容性/迁移影响：脚本红即停（K5.4 沿用）；bench-slow 不卡 CI。
- 完成标准：双 guard 绿 + 双负例咬合 + 分级文档冻结 + 后继候选行落盘。
- 落地（2026-10-04）：双 guard 进 `scripts/check-modules.sh`（D37 数字 16/144·8/48·8/128 + 名例外 + 全局优先判定序；池接线白名单 registry+TUI 豁免+subagent 过渡期）；双负例已咬合（改 17 即 `D37-NUM` 红；tools.meta 加直调即 `POOL-WIRING` 红，还原即绿）；T7 压帽负例另行咬合（agent 帽 8→2 时旧断言挂 E4 后而非干净红，改 tightened-assertion `P_<=2` 即 `x N16` 干净红 110/1/0，还原即绿 111/0/0）；`bench-slow` 新目标落地（四二进制 + `build/bench-slow.log` + 参考阈值 `benchmarks/bench-slow-thresholds.txt` 备查）；`poolReuse` 阈值 `sched.Pool.poolReuse:10800`（200ms 门窗 5 轮最差 2.16ms×5；旧阈零改动）；分级口径冻 `docs/tui/PERFORMANCE.md` §4.1b + `bench-check.sh` T10 注；后继候选行（grok 通知三形态）同 §4.1b 一行。


### T11 总验收（前置：全部；主模块：无，验收 + 同步 + 提交）

- 问题：全章收口。
- 根因：—。
- 目标形态：全绿 + ROADMAP §8 同步 + 作者授权后提交。
- 整改方案：跑 R4 最终验收流程（见下）；任一步红即停并回写对应行；全绿后同步 ROADMAP §8（目标 8 一行：重定义 + 门测数 + bench 口径）与本章状态；
  worktree/分支删除等待用户确认（卫生纪律）。
- 涉及范围：docs 状态行 + git 提交（作者执行）。
- API/架构调整：无。
- 实现顺序：Wave 7 末刀。
- 前置依赖：T0–T10 全绿。
- 测试与验证：R4 流程全绿（通过/失败/跳过数逐项记录）。
- 性能要求：`bench-check` 全断言通过（含新增行），旧阈零改动。
- 兼容性/迁移影响：提交信息 `feat(runtime/server): 目标8 池收敛 + 多会话形状落定`（作者定稿）；CHANGELOG 快照滚动沿既有纪律。
- 完成标准：R4 全绿 + ROADMAP §8 同步 + 提交（作者授权）。

## R4. 最终验收流程（严格、可执行）

> `NEXTPAS_CORE` 缺省为 Makefile 的 sibling 路径（`$(ROOT)/../nextPas/core`）；仅 sibling 缺席时显式覆盖（`make NEXTPAS_CORE=/path/to/nextPas/core …`）。
> 禁止把 `NEXTPAS_CORE.pin` 的 rev 哈希当路径传。

```sh
git worktree list && git status --porcelain && git log --oneline -3
sh scripts/check-modules.sh && sh scripts/check-duplication.sh && make docs-check
make test-runtime && make test-provider && make test-tools
make test-server
make bench-check
git status --short && git branch -vv && git worktree list
```

口径（逐项记录通过/失败/跳过数，任一步红即停）：

1. `check-modules` + `check-duplication` + `docs-check` 全绿（含 T10 双 guard：D37 数字 + 池接线白名单；T1 措辞抽查：`grep -rn "收敛为一个" docs/plans/concurrency-scheduling-draft.md` 仅历史行 + 重定义注）。
2. `test-runtime` 绿（含 `test_sched` 26（21+4 目标8：T3 注册表 3 + T6 快照 1；补刀 +1 边缘守卫）；`test_jobs` 20 逐字绿；`test_team` 17 含补刀析构释条目 1；`test_coord` 零回归）。
3. `test-provider` 绿（含 T2 feeder 2 项；T8 复用命中如 A 分支 +1）。
4. `test-tools` 绿（含 T5 2 项或等价已覆书面）。
5. `test-server` 绿（含 T7 N 路 1 项（`test_agent` 缺省）+ C6/C9/C10/H 全套件逐字绿；`test_agent/test_daemon/test_rpc/test_transport/test_superset/test_http` 全数；T4 接线谓词绿）。
6. `bench-check` 全断言通过（含 T6 `poolReuse` 新行（`bench_phase1` + 镜像 + 阈值行）；旧阈零改动；重型波形按 T10 分级在 `bench-slow` 不在默认门内）+ `make bench-slow` 手动绿。
7. `git status/worktree/branch` 可说明（改动清单明确；worktree 删除等待用户确认，不自行 `remove`）。

### R4 执行记录（2026-10-04，core pin `1e22f5e`，提交 `88c4062`）

- 绿项（日志均在 `{SCRATCH}`）：`check-modules` exit 0（含 T10 双 guard + 双负例咬合 transcripts：`neg1-global17-red.log` D37-NUM 红、`neg2-poolwiring-red.log` POOL-WIRING 红，字节还原回绿）；`docs-check` exit 0（`gen-test-count: PASS` + 相对链接全 OK）；`check-duplication` exit 0；`test-runtime` 131/0/0（11 套件）；`test-provider` 193/0/0（190+3 mapper）；`test-tools` 233/0/0（229+4 k8）；`test-server` 242/0/0（rpc 18、transport 13、agent 111、daemon 57、superset 11、http 32）；`make bench-slow` exit 0（`build/bench-slow.log` 四段重波形：turn N=64、turn_real N=128、reactor 256 conns、sched 全量含 `poolReuse`）。
- 条件关闭项：`bench-check` 快门两轮均 exit 2。run1（load 41–55）红 `session.Compact.1000-msgs`（7570 vs 紧门 7400，超 2.3%）、`server.JsonRpc.roundtrip`（4660 vs 3820，超 22%）、`sched.Flock.read-write`（688 vs 672，超 2.4%）；run2（load 48–79）红 `git.DiffEx.two-file`（5560 vs 5080，超 9%）、`permission.Decide.exec-hot`（1670 vs 1221.6，超 37%）、`sched.Flock.read-write`（710 vs 672，超 6%）。两轮红行互相转绿（run1 红行在 run2 全绿，反之亦然），属负载抖动模式（历史 R1 高负载 7 FAIL → R3 低负载 0 FAIL 同一模式），非结构性回归（本轮零代码改动，仅 pin rev+注释；`poolReuse` 新行两轮均 PASS）。低负载（load<20）绿日志待补：机器持续超载（44 核 load 40–79，他仓长时构建），`h1` 保持 open，届时单跑 `make bench-check` 取绿即关闭，不改门限、不调实现。
- 结论：除 `bench-check` 低负载绿日志待补外，R4 其余项全绿；`bench-check` 现状为"高负载下边际红、诚实记录"，不视为回归。
- 关闭（2026-10-04 晚，load 12–17 空闲窗口）：`make bench-check` 直跑全绿——5 二进制各 `bench-check: 全部断言通过`（phase1/tui/turn/turn_real/reactor），整日志 FAIL 计数 0，无 make Error 行；日志 `r4-benchcheck-idle2.log`。`h1` 关闭，R4 全项绿达成。
- 补刀（独立最终审查，5 域并行只读审计）：证实 1 处代码与注释矛盾（`TSubagentTeam.Destroy` 只 Shutdown 不释注册表条目，违反 pool 注释"Shutdown 后的池不可复用"规则；当前注册表恒 nil 未触发）→ 已修复（`FPoolFromRegistry` 标记 + 析构释条目，直建分支零行为变化）+ 新门测 `team destroy releases registry entry`（去修复即红 16/1/0 的反向咬合已验）与 `pool registry edge guards`（空名抛/负值钳零/Missing no-op/零任务 1.0）；`test_team` 16→17、`test_sched` 25→26（日志 `z2-test-runtime-green2.log` 133 全绿）；文档数字债同步修正（T6 +2→+1、R4 口径 sched 计数、ROADMAP 门行、T8 重复段删除、白名单以 guard 脚本为准）。其余审计发现经亲验为误报或范围外残留：`QueueDepth` 未初始化变量（缺席路径直接 Exit 不读 G）、`FSink` 条件配对竞态（FSink 写一次永不置空）、关停许可-提交间隙（相位门已提前数秒关闭，ns 窗不可达）、`Enter(-1)`/gate 析构/无界 Destroy（daemon 主路已规避，属前序设计，记录不改）。

## R5. 审查记录（3 轮 + 并发优化，已执行，落盘前修复）

- 完整性审查：R1 全行（G1–G14）逐行对 R3（T0–T11）：G1→T1、G2→T3/T4、G3→T2、G4→T8、G5→T9、G6→T6、G7/G8/G9→T7、G10→T1、G11/G12→T10、G13→T3、G14→T5；
  本轮补遗：通知三形态落 T10 后继候选行（无任务遗漏）；C5-B Inbox64 点名补入 T7（R1 声称与明细一致）；C2→C6 声称收敛为“数字锁 + 既有门测锁死”（与 T10 范围一致）；
  依赖无遗漏（T8 core 确认、T9 热点证据均为 T0 前置；T10 仅需 T2–T7）；验收项无遗漏（每刀有门测形、谓词或 docs-check 行；T9 建池实现另行排期，本章只验决议页）。
- 一致性审查：T3/T4 与已冻结 C6 无冲突（注册表只做建池单源，不做调度决策；跨长度分池由注册表长度类 + 注释冻结，与 C6 分离形态同向；T3 只动 team、daemon 留待 T4，无重叠）；
  T2 上限收紧与 C10 shed 语义同向（具名可重试，不新立码）；T6 只增读面不改旧计数器口径；T7 零实现变更（文字 + 门测），与单模块纪律一致；
  T8 B 分支与“禁第二套池”一致；T9 盲建红线与反过度设计一致；Wave 1 三路（docs/provider/tools）/ Wave 2 两路（runtime/bench-docs）/ Wave 6 两路（provider-server/scripts-bench-docs）
  均无同文件冲突；T6/T7 分波串行。过度设计检查：未新增 test/bench 框架；未引入 io_uring；未扩表面范围（TUI/CLI 零业务改）。
- 可执行性审查：每刀修改对象到文件/函数/键级；验证命令均为现存 Makefile/scripts 目标（`test-runtime/test-provider/test-tools/test-server/bench-check/docs-check/check-modules/check-duplication`，
  R4 已修正 `NEXTPAS_CORE` 传 rev 哈希 bug：缺省 sibling 路径，禁止传哈希）；完成标准均为可断言谓词（门测数 + guard exit code + 双负例咬合 + 阈值零改动）；
  T7 N 形落定（16 会话 ×1 turn + 三 lane + 三元断言 + 缺省 `test_agent` + 压帽负例）；T6 口径落定（线程池 HitRate 公式 + `bench_phase1` 主落点 + 排空谓词）；
  T8/T9 二选一分支各有谓词（计数器位点/决议页路径落定）；T10 `bench-slow` 为新建目标（非“如立”）；core 反哺如触发走 worktree 纪律（另行，不在本章波内）。
- 并发优化：Wave 1 三路并行（T1+T2+T5：T2/T5 只需 T0）+ Wave 2 两路并行（T3+T9）+ Wave 6 两路并行（T8+T10：T10 仅需 T2–T7，与 T8 无关）；
  Wave 0/3/4/5/7 全串行；总 8 波（省一波），最大并发度 3，读多写少，写任务窄并发。T0 只读可与任何波并行重跑（审计刷新）。

本章为目标 8 可施工化最终版本，无已知遗漏、冲突或无法执行项，可直接按波执行。
# D章 Runtime D37执行接线：全局16/144与六通道映射到dispatch/turn双池落盘（2026-10-04）

> 当前目标第4项。执行只认本章，进度只认 `docs/plans/ROADMAP.md`。
> 主模块恒为 `runtime`（`sched/turn/jobs/filelane`）+ `server`（`daemon` 双池/可观测落盘）；`session/protocol` 只加事件/快照字段，不改落轨格式；`tools` 只补映射声明，不改执行语义。
> 纪律：一次一模块，先 CONTRACT 再实现再 `tests/<module>` 绿；core 缺口走 worktree 反哺；测试只认 `nextpas.core.test`，基准只认 `nextpas.core.bench`；三仓对照写借/拒，实现不 `uses` 对照仓。

## D0 基线事实（实测证据，不凭记忆）

- 冻结默认：`src/code888.runtime.sched.pas:58-92` 全局 `16/144`、agent `8/48`、file `8/32`、exec `4/16`、net `4/16`、media `2/8`、meta `8/48`、turn `8/128`；`DefaultSchedLimits` 值拷贝、`SchedDecide` 判定序同路径→全局→通道、`SchedChannelOf` 名例外（`run_agent→agent`、`image_generate→media`）+ `SideEffect` 主判 + class 回落。
- 有状态门：`TSchedGate`（mutex+condvar+运行/排队/峰值，`TryEnter` 非阻塞、`Enter` 阻塞可取消/超时、`Leave` 广播，`Snapshot/SnapshotChannel` 观测）；进程共享 `SharedSchedGate`；K79 跨通道排队不挡运行位已修。
- 前景接线 E1：team 批整批 `Enter(scAgent,FgN)`（`src/code888.runtime.turn.pas:832`，超帽走串行回落）+ 单 `run_agent` 占1位（同文件 `:578`，`finally Leave`）；后台 E2：`TJobRegistry.StartJob` 先表满预检再 `TryEnter(scAgent,1)` 非阻塞占位（`src/code888.runtime.jobs.pas:409`），完成落轨即释（`RecordLocked`）+ 淘汰/析构兜底；文件 E3：`FileLaneAcquire` 先 `Enter(scFile,1)` 再 `PathLocks.Acquire`（`src/code888.runtime.turn.filelane.pas:68`），拒绝具名 `esExecuting` + hook；turn E4：`AgentHandlerDaemon` 提交前 `TryEnter(scTurn,1)` 命中即交、`sdQueue` 进有界等位 `GTurnWait`（帽=`TurnCaps.MaxQueued`）+ `kSchedTurnEnterTimeoutMs=30s`、`TurnStatShed` + `-32002 turn_shed/retryable/source=local-d37`，释放分同步路 `TurnTaskProc finally` 与异步路 `DaemonTurnDone` 恰一次；accept C3：`TryEnter(scMeta,1)` 瞬时准入、提交后即 `Leave`（`src/code888.server.daemon.pas:1636,1656`）。
- 双池 C6：`ServeAcceptLoop` 建 `Pool=ThreadPool(GConnMaxWorkers)`（短帧/连接 dispatch）+ `GPool=ThreadPool(GTurnMaxWorkers)`（长 turn）+ 可选 `GAsyncPool`（续跑/泵），先 dispatch 后 turn 再 DetachAll 关停（同文件 `:2027-2034,2095-2130`）；`TurnStats`（Submitted/Completed/ShedTurn/Running/QueueDepth/PoolPending/PoolStarted/FeederLive/AsyncPending/ShutdownDropped）+ `ReactorBench` 全内存计数（`GStatsMu` 守护）。
- 落盘现状：`job_started/finished`、`meta_compacted`、`steer/interject` 有事件轨；**sched 排队/拒绝/峰值、turn shed、池丢弃数无事件轨、无 `meta.json` 键、无 `TSessionSnapshot` 字段**（`src/code888.session.core.pas:2030-2051 MetaToJSON` 无调度键；`DiagSnapshot` 为静态文本无数字）；`kKillRecoveryRestoresQueue=False` 排队位重启不恢复（`src/code888.server.diag.pas:60-63`）。
- 门测：`tests/runtime/test_sched.lpr` 21 用例（纯决策+内存门，无持久化）+ `tests/runtime/test_jobs.lpr` 20 用例；`bench_sched/bench_turn/bench_reactor` 存在但未进 `bench-check` 硬门（ROADMAP §8：硬门仅 `phase1+tui`）。
- 三仓实证（`docs/plans/concurrency-scheduling-draft.md` §2/§10 沿用）：grok-build `task/admission.rs DEFAULT_MAX_CONCURRENT=32 Queue/Fail` + hub-sdk 全局/连接/会话三级 + `-32016 tool_busy/retryable`；codex `tools/parallel.rs` 逐调用派发 + 阻塞池隔离 + 双循环读写分离 + `-32001 Overloaded`；opencode `session/instruction.ts` 文件8/远端4 + `util/queue.ts AsyncQueue` + `tool/edit.ts` 按路径锁。借排队/拒绝双模、分通道上限、按路径锁、阻塞隔离、具名 shed；拒单一全局FIFO、无界池、per-agent/per-session 常驻线程、io_uring v1。

## D1 反思：做错什么 / 缺什么 / 落后什么（问题→根因→证据）

| ID | 问题 | 根因 | 证据 |
|---|---|---|---|
| B-G1 | `exec/net/media` 三通道有映射无接线：映射函数存在，执行期永不进门，`4/16、4/16、2/8` 帽形同虚设 | `RunOneToolCall` 非 agent 工具只走 `AcquireFileLane`，其内 `if (Ch=scFile)` 才 `Enter`，其余通道直接 `Invoke` | `turn.filelane.pas:63-68`；`turn.pas:630`；全仓 `Enter(sc` 仅 `scAgent/scFile/scTurn/scMeta`（grep 实测），无 `scExec/scNet/scMedia` |
| B-G2 | turn 池容量双源可漂移：`kSchedTurnMaxRunning=8` 与 `GTurnMaxWorkers`（默认0自适应）两处各说各话，“同值收敛”只在注释里 | 池上限注入与 sched 限额无单源断言、无装配期一致性检查 | `sched.pas:84-92` 注记 vs `daemon.pas:434,479,2027-2028`；`TestTurnDefaultFitsC9Tiers` 只钉 `8/128`，不钉池 workers |
| B-G3 | dispatch 池容量无 sched 锚：`GConnMaxWorkers` 默认0自适应，与任何通道帽无关，短帧洪泛可绕过 D37 | C1 固定池与 D37 门分两期落地，未做映射表 | `daemon.pas:98-110,2003`；无 `SchedChannelOf→dispatch` 映射 |
| B-G4 | 四重排队语义重叠：`TSchedGate` 队列 + daemon `GTurnWait` 等位 + `TSessionGateTable` 同会话FIFO + 池 `PendingCount`，各记各的数，无统一背压视图 | C10/F1/会话门分刀落地，未收敛组合语义文档 | `daemon.pas:954-1070`；`gate.pas:1-40`；`TurnStats.QueueDepth=Submitted-Completed` 看不到门外排队 |
| B-G5 | 调度状态零落盘：排队/拒绝/峰值/shed/丢弃全内存，重启归零、无审计轨，`落盘` 目标未达成 | E1-E4 只做内存门 + 计数器，事件轨/快照/diag 落盘未排期 | `session.core.pas:2030-2051` 无调度键；`diag.pas:165` 静态文本；`H-F` 丢弃数仅内存（`daemon.pas:2020`） |
| B-G6 | 文件 lane 无界等待：`Enter(scFile,1,-1,…)` 超时 `-1` 无限，路径锁争用可钉住 turn worker，抵消池分离收益 | E3 直接复用 `Enter` 无限语义，未配有界超时 | `filelane.pas:68`；对照 turn 侧 `30s`（`sched.pas:90-92`） |
| B-G7 | 映射脆弱：名例外仅2个，新工具/误标 `SideEffect` 静默落 `scFile`，无全量工具映射矩阵门测 | `SchedChannelOf` 启发式 + 回落 `scFile`，`test_sched.TestChannelMap` 仅抽查约12项 | `sched.pas:214-243`；`test_sched.lpr:41-56` |
| B-G8 | 全局144算式脆弱：`128+16` 假设 turn 最深，工具通道同时排队可提前占满全局致 turn 误 shed，无隔离 | 判定序全局优先 + 单全局队列，turn 与工具共享同一全局计数 | `sched.pas:58-60` 注记；`SchedDecide:251-268` |
| B-G9 | shed 文面双轨：turn shed 有结构化 `-32002+source`，工具拒绝是 plain `tool_result error` 文本，无 `code/retryable/source` | 两条拒绝路径分刀实现，未统一拒绝信封 | `daemon.pas:1000` vs `turn.pas:580,filelane.pas:70` |
| B-G10 | 观测分散：`TurnStats` + `Snapshot` + `ReactorBench` + `DiagSnapshot` 四处各说各话，无一屏 `sched/diag` 行 | 可观测分 C7/F2/K6.6 三刀，未收敛一行动面 | `daemon.pas:230-300`；`diag.pas:165` |
| B-G11 | team 批池疑似每批新建：`TSubagentTeam.Create` 每批一次，线程复用/命中率/排空残留无三指标 | §8 资源池方向已修正为长短分离，但 team 池生命周期未钉三指标 | `turn.pas:847`；draft §8 池三指标（峰值/命中率/排空残留）未在 team 落 |
| B-G12 | 门测/基准缺口：无 exec/net/media 接线用例、无持久化往返用例、无池帽一致性用例；`bench_sched` 未进硬门 | D37/E1-E4 门测只覆盖已接线部分 | `test_sched` 21 全内存；`bench-check.sh` 硬门仅 phase1+tui |

做对的（保持）：纯决策与有状态门分离、K79 跨通道 fix、叶锁+锁序单向、前后台 jobs 席位语义、turn 双池分离止血、具名 fail-closed 拒绝、三仓对照拒绝项（无全局FIFO/无界池/线程随agent涨）。

## D2 对标择优（借/拒/理由，实现不 uses 对照仓）

| 方向 | grok-build | codex | opencode | code888 取法 |
|---|---|---|---|---|
| 准入双模 | `admission.rs Queue/Fail + 30s级有界等待` 借 | `-32001 Overloaded` 具名 借 | 调用点配额 借 | 全通道 `TryEnter即返/Enter有界等`统一，拒绝一律具名 `code/retryable/source`（B-G9） |
| 分级 | hub-sdk 全局/连接/会话三级 借顺序获取 | 阻塞池隔离 借 | 文件8/远端4 借数值 | 全局→通道→会话三层文档化 + turn/工具全局计数隔离（B-G8） |
| 互斥 | `file_operation_lock` 按路径FIFO+写优先 借 | 单许可持久化锁 借思想 | `tool/edit` 按路径锁 借 | 现有 `flock` 保持，补无界等待改有界（B-G6） |
| 执行池 | tokio worker恒定 + 阻塞池 借恒定思想 | processor/outbound双循环 借读写分离 | fiber挂起 拒（Pascal线程模型无等价） | dispatch/turn/续跑三池冻结分离 + turn池帽与 `TurnCaps` 单源联动（B-G2/B-G3） |
| 可观测 | `queue_depth` 埋点 借 | 事件总线 借审计思想 | 无界队列拒 | `TurnStats+Snapshot` 进事件轨 + diag 一行动面（B-G5/B-G10） |
| 持久化 | 排队位不恢复（本地同形） | 单许可锁不持久 | SQLite durable 拒（重型） | shed/峰值只审计不恢复（append-only 事件，重启不重建席位，与 `kKillRecoveryRestoresQueue=False` 一致） |

超越点：三家均无“调度决策事件溯源 + 池帽单源联动 + 工具全通道接线”组合；code888 以 `events.jsonl` 审计（不恢复席位）+ `version` 常量护栏 + 全通道门测矩阵实现超越。

## D3 整改 Plan（问题→任务→验收，全覆盖无遗漏）

| 任务 | 对应问题 | 改动范围（文件/函数/键） | 方案要点 | 验收标准 |
|---|---|---|---|---|
| T1 全通道接线 | B-G1,B-G7 | `runtime.turn.pas RunOneToolCall/RunBatchTeam` + `runtime.turn.filelane.pas`（`FileLaneAcquire` 原位扩展，见下 API 段）+ `runtime CONTRACT §3.8` + `tools CONTRACT §6.1` | 非 agent 工具先 `SchedChannelOf` 再按通道 `Enter`（exec/net/media/file 各进各 lane；file 仍叠路径锁；通道取自 `PrepareToolCall` 已解析真身 `ASpec`，lane 内无二次查表）；映射矩阵补全量工具表（全表遍历断言未知工具 fail-closed 进 file 并记名）；`Capabilities.Parallel=False` 仍只作输入信号 | `test_sched` D-T1 四项（全表映射矩阵 + exec 通道占位 + 门满拒绝 + 路径拒绝归还席位）；`test_tools` E3 回归绿 |
| T2 池帽单源联动 | B-G2,B-G3 | `version` 新增 `CODE888_TURN_POOL_CAP=8`（护栏单源）+ `sched.pas DefaultSchedLimits.TurnCaps.MaxRunning` 取该常量 + `daemon.pas ServeAcceptLoop` 建 turn 池取该常量 + `server CONTRACT` 注记 + `check-duplication` 加单源规则 | 运行位跟 turn 池走、排队位跟 C9 最大档走，两处改任一处门测即红；dispatch 池文档化映射（短帧=`scMeta` 瞬时档，不另设新帽，C3 现状冻结） | `TestTurnPoolCapSingleSource`（改常量一边即红两边）绿；`test_daemon` C10 洪泛回归绿 |
| T3 有界等待统一 | B-G6 | `filelane.pas FileLaneAcquire` + `turn.pas` 单/批 agent `Enter`（现 `-1` 三处）+ `runtime CONTRACT §3.8` | 文件/agent lane 有界等待（默认 `30s` 与 turn 同源 `kSchedTurnEnterTimeoutMs`，取消令牌可打断；超时具名拒绝归还已占位） | `test_sched` +2（文件 lane 超时具名 + 取消打断无残留）；长路径锁不再钉死 worker（门测以小帽+占位复现） |
| T4 调度审计落盘 | B-G5,B-G9,B-G10 | `protocol.types.pas` 新增 `EK_SCHED_SHED/EK_SCHED_PEAK`（稳定集注册）+ `session` 经 `AppendEvent` 落轨（调用方传入，不直持）+ `session CONTRACT` + `server.diag.pas DiagSnapshot` 加 `sched:` 一行动面（运行/排队/峰值/shed/丢弃） | 只审计不恢复：shed/队列满/峰值刷新落事件（截帽4K同 jobs）；`meta.json` 不加调度键（避免真相膨胀）；重启席位重建（现有语义不变） | `test_sched` +2（shed 落轨载荷断言 + 峰值行断言）；`test_session` 回放一致绿；`DiagSnapshot` 含数字行 |
| T5 背压视图收敛 | B-G4,B-G8 | `concurrency-scheduling-draft.md` §3.2 + `runtime ARCHITECTURE §6.5` + `codeServer888.md §6b`（文档-only）+ `daemon.pas` 注释 | 冻结组合语义：session FIFO → 全局/通道门 → TurnWait 有界 → 池；全局144算式文档化（turn128+16余量），工具通道排队不得饿死 turn（K79 已修，补 turn 预留注记，不改判定序） | 文档三处同口径 + `TestTurnDefaultFitsC9Tiers` 绿；`test_agent` 4会话×2turn 回归绿 |
| T6 team 池三指标 | B-G11 | `runtime.subagent/team`（只加计数，不改调度）+ `bench_sched` | 峰值/命中率/排空残留三计数 + 关停排空断言；每批建池改为复用或记账（以后刀实测为准，本刀先观测不断言复用） | `bench_sched` 输出三指标；`test_team` 回归绿 |
| T7 门禁收敛 | B-G12 | `Makefile`（`bench_sched` 进 `bench-check` 可选硬门或周报）+ `tests/runtime/test_sched.lpr` | 新增用例随 T1-T4 落；`bench_sched` 阈值文件零改动原则 | `make test-runtime` + `make bench-check` 绿 |
| T8 三仓增量吸收（2026-10-04 复验补入） | B-G5,B-G6,B-G10 | `runtime.sched.pas`（`queue_wait_ms` + `0→1` 钳制）+ `runtime` 取消面（pre-register tombstone 有界）+ `server` 出站面（请求/通知满策略分离注记） | 借 grok `queue_wait_ms/admission_wait` 补准入等待分段计时（排队延迟可归因，对标 codex dispatch/execution 分段）；借 grok `CancelRegistry` tombstone（有界，如8192，closed 后注册即取消）补 Cancel 先于 register 到达窗口；借 grok 请求具名拒绝 vs 通知计数丢弃分离思想（本刀只落请求侧具名，通知分级为后继注记）；`SetLimits(0)` 钳 `1`（限额可调不可关，防误配锁死/放开） | `test_sched` +3（等待计时有值/零排队为零；0钳1；先到取消 tombstone 有界）；`test_daemon` 出站满策略注记回归绿 |

API/架构调整：新增 `protocol` 2 个稳定事件 kind（末尾追加， wire 兼容）；新增 `version` 1 个池帽常量；`FileLaneAcquire` 原位扩展（`out AChannel/ARefusal` + `GateChannel` 字段 + 调用方透传已解析 `ASpec`，单调用点原子迁移，无并行 `AcquireToolLane`、无垫片、无 `REMOVAL_IN`，见 Plan Deviations）；`DiagSnapshot` 加行不改旧行；其余为内部接线，无公开签名破坏。
兼容/迁移：事件 kind 只增不改旧 kind；旧 `filelane` 调用点 T1 内同步迁移；`meta.json` 格式不变；`doctor` 不新增行（diag 行已覆盖）。
性能要求：调度器自身成本口径（纯决策+门+路径锁+会话组合），`bench_sched` 四项不劣化（阈值零改动）；turn 吞吐口径沿 `codeServer888.md` §8（`bench_turn` 波形结论为准）。
顺序（依赖/风险/收益）：T1→T2→T3→T4→T5→T6→T7→T8；T1 风险最高收益最大先行；T2 需 T1 通道语义稳定后联动；T3 为 T1 的等待语义补齐；T4 依赖 T1 拒绝信封统一；T5 文档收尾；T6/T7 观测与门禁殿后；T8 为三仓复验增量（等待计时/取消 tombstone/0钳1），依赖 T1/T3 的门语义，随 T4 观测同波收尾。单模块节奏：`runtime`（T1/T3/T8）→ `server`（T2/T4 落盘装配）→ 文档/门禁（T5/T7），一次一模块。

## D4 最终验收流程（严格可执行，先落盘再下一层）

```sh
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make check-modules
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make check-duplication
make docs-check
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make test-runtime
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make test-server
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make test-session
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make bench-check
git status --short && git worktree list
```

记录每步通过/失败/跳过数；任一步红即停并回写 D3 对应行；全绿后同步 `ROADMAP §8` 与本章状态，作者授权后 `feat(runtime): …` 提交。worktree/分支删除等待用户确认，不自行 `remove`。

## D5 审查记录（3轮+并发优化，已执行）

- 完整性审查：B-G1..G12 共12项逐行对 D3（T1覆G1+G7、T2覆G2+G3、T3覆G6、T4覆G5+G9+G10、T5覆G4+G8、T6覆G11、T7覆G12、T8覆三仓复验增量），无遗漏；依赖无遗漏（T2待T1、T4待T1、T5待T1/T2、T8待T1/T3）；验收项无遗漏（每任务有门测形）。
- 一致性审查：T1 与 E3 语义一致（file 双门保持，余通道单门叠加）；T2 与 C6 分离方向一致（联动帽不合并池）；T4 只审计不恢复与 `kKillRecoveryRestoresQueue=False` 一致；T8 等待计时只加观测不改判定、tombstone 有界不改取消必行、0钳1防误配，无过度设计（优先级调度/租户桶/OT合并均书面拒，不建任务）；锁序无新交叉（门仍叶锁，落轨经调用方 `AppendEvent`，不持门锁调 session）。
- 可执行性审查：每任务修改对象到文件/函数/键级；验证命令均为现存 Makefile 目标；完成标准均为可断言谓词；无无法验收项（池复用以后刀实测为准，本刀只观测；T8 三项均为纯面+有界门测）。
- 并发优化：同层独立文件可并行2-4路（T1 `turn` vs T4 `protocol` 先行并行；T2 `version+sched` vs T3 `filelane` 并行；T8 `sched` 计时与 T3 同文件串行、取消面独立文件并行）；同文件串行（`turn.pas` 内单/批两路串行）；总并发度≤4，读多写少。core 反哺（如池三指标需新门面）按需新开 worktree，不在本章波内。

# Provider 韧性供给链整改 Plan（R-series · 2026-10-04 · 现行单源追加章）

> 目标：`throttle→retry→fallback→hedge` 装配上产线 + vendor 协议收口，收敛悬空达到最佳形态。
> 输入：本轮五路并发实证（一仓深勘 provider/runtime + 三仓对照 codex/opencode/grok-build）+ 基线门测
> `test-provider 188/0/0` + `test_mapper_extend 3/0/0`（`NEXTPAS_CORE=/home/dtamade/projects/nextPas/core`，2026-10-04 实跑 41.8s）。
> 纪律：一次一波；同文件写串行，异文件才并行，并发度 ≤2；core 零改动（本章无 core 反哺，不开 worktree）；
> 测试只认 `nextpas.core.test`，基准只认 `nextpas.core.bench`；对照实现不 `uses` 对照仓；
> 缺省行为零变化（新能力全经配置 opt-in），分类收紧与 hint 修复除外（见各刀兼容节）。
> 范围：`provider` + `runtime`（cluster/request/retry/config）+ `docs/provider` + `tests/provider|runtime|config` +
> `benchmarks/turn`。不碰 tui/server/session/tools/cli-schema。

## R0 基线事实（2026-10-04 实测，证据行；不确定标 `[未验证]`）

- 双栈：旧栈 `TLLMProvider/ILLMCompletion` 为生产路径（`runtime.cluster.pas:963 ResolveConfiguredProvider` → 直调
  `ChatCompletion`）；新栈 `AssembleResilientAgentProvider`（`provider.assemble.pas:270-327`）+ `BridgeLLMProvider`
  已实现，门测兑现一败一成 fallback 切换，但生产零调用方（`TestProductionStaysDirect` 钉住零配置恒直通）。
  `IResilienceTuning` 全仓零生产实现（assemble 测试传 nil）。
- 三层重试预算叠加：适配器头前泵（`adaptercommon.pas:445-530`，缺省 2 次/base 500ms，仅流式；
  非流整包 `openai.pas:809-828` 单次 RoundTrip + 401 单刷，无 429/5xx 循环）+ runtime request 机
  （`request.pas:522-530,621-638`，缺省 2 次/init 2000ms/max 30s，流式非流式皆有）+ core `WithRetry`
  （缺省 MaxAttempts 3，未上线）。流式最坏 `(2+1)×(2+1)=9` 次出站（401 单刷各层另计 1 次），非流式仅 runtime 层。
- 退避三实现：`provider.pas:611-635` 无抖动 cap 10s（`CODE888_LLM_RETRY_CAP_MS`，version 单源）+
  `runtime.retry.pas:193-232` 确定性 hash 抖动 ±10% cap 30s + core `BackoffDelayMs`（时钟 `RandomU64` 抖动）。
  `check-duplication.sh` 未覆盖退避曲线。
- 分类：429 + 全 5xx 可重试（`provider.pas` 委托 core `HttpStatusIsRetryable`，越界恒终结）；B8 401 单刷不占预算；
  其余 4xx 终结。`MapHttpStatusToLLMError`（`provider.pas:654-692`）把 501/505/525/526/408 一并送终结/重试错位：
  501/505 进 `lecTransport`（必重试浪费）、408 落 `lecOther`（恒终结）、400-context 靠 `Pos('context')` 子串。
- Retry-After 单源做得好：`transport.pas:245-299 ParseRetryAfter*` + core `ClampHintMs` + K74 头优先同帽收敛；
  但桥流错误映射丢 hint（`agentbridge.pas:424-425` 置 `CRetryAfterUnknown`），core 侧 honor 断链。
- 死键：`provider.rate_per_second/rate_burst/throttle_max_wait_ms/fallback/hedge_delay_ms` 五键 schema 有校验
  （`cli.support.pas:205-227`），`ApplyRuntimeConfig`（`runtime.config.pas:55-71`）只消费 retry 三键，四键零消费。
- 网关文档超前：`mappings/opencode-gateway.md §6/§7/§9` 写轮换/等待/回退行为，adapter 侧零实现
 （FreeTier/轮换/备用基址 grep 零命中）；头门（诚实 UA/冲突头/稳定键）仅 `TestOpenAIBaseURLGateway` 断 base 打址。
- 可观测分裂：runtime 重试有事件 + RetryNote + TUI 倒计时；韧性链 `OnAttempt/OnSwitch/OnWait/OnHedged` 四钩在
  assemble 内全 nil（注记 "when integrated"）；R4 DEFER（重试去重产品决策 + hedge 费用复核）未关闭。
- Vendor 收口完成面：chat/anthropic/responses 三适配 + mappings 四文 + 出站入站双向委托 core（R3/R3a-e）+
  registry/assemble 命名装配 + routing variant/本地表/compat 泛接入。Gemini/DeepSeek 原生有意走 compat
  （vendor-protocols 登记表后移/不新开， deliberate）。
- 架构根本判断：五平面 + core-only + 依赖朝内与三家择优一致，无路线错误，无需换架构。根本问题是
  **韧性策略三处分家 + 新链产线外悬空 + 文档超前实现**（本仓“禁摊半成品”红线自违），本章只收敛悬空。

## R1 三仓对照择优（引用不搬运；拒绝写理由）

| 主题 | codex | opencode | grok-build | code888 现状 | 择优 |
|------|-------|----------|------------|--------------|------|
| 可重试集 | 429 + 5xx（`client.rs:2675` 终态/瞬态二分；provider 缺省 `retry_429=false` 存疑层差 `[未验证]`） | 窄集 429/503/504/529（`route/executor.ts:91`） | 429 + 全 5xx + 525/526 终结 + 400/403/404 终端（`retry_policy.rs:server/edge_client` 三预设） | 429 + 全 5xx（core 单源） | 借 grok 三态形：补 501/505/525/526/408 终结例外；拒照抄窄集（503/504 外 500/502 亦瞬态常见，保留宽集 + 例外表） |
| 退避 + 抖动 | `base·2^(n-1)` + 共享 deadline + 单时钟采样；上限钳 100 次 | BASE 500ms ×2 ±20%（`Random.nextBetween`），MAX 10s；Retry-After 优先同帽 | 时钟可注种随机；`MaxRetryAfterMs=120s` 熔断 | 三实现（见 R0） | 借 codex 共享 deadline 义 + grok 可注种：退避数学收敛 runtime 单源；帽改层级语义（快 10s ≤ 外 30s ≤ 总 120s）+ 一致性门测；拒改数值（行为冻结） |
| Retry-After | `sleep_until(deadline)` 优先 | `min(hint, MAX)` 优先 | `retry_after_secs` + `x-should-retry` 服务端 hint | 头优先同帽（K74）已对齐 | 已对齐；补桥透传断链（T-PR2） |
| fallback | 仅 WS→HTTPS 传输降级（`responses_retry.rs:121-139`，预算耗尽切换 + 仍等 deadline）；无跨 provider 链 `[未验证：grep hedge/Hedge 零命中为本轮 codex 仓实测]` | 未见跨 provider 链（executor 单 provider 重试） | 未见（circuit-breaker 为分类器非切换器） | core 链已备 + 桥已通，产线未接 | 三家皆缺跨 provider 链：我方接线即超（T-PR4b） |
| hedge | 未见 | 未见 | 未见（`[未验证]`：仅核对 sampling-types/error + circuit-breaker，未穷举 shell 调度） | core 完备 + 产线未接 | 接线即超（T-PR4d，opt-in + 费用注记） |
| throttle | 观测型（rate_limits 上报 UI，不节流） | 未见客户端桶 | 未见 | core 令牌桶完备 + 产线未接 | 接线即超（T-PR4c，rate>0 才装） |
| 错误税 | `retry_delay()` 终态 None/瞬态 Some 二分 | `HttpRateLimitDetails`（limit/remaining/reset 双家头）+ requestId + 密钥打码 + 400-context 分类 | `is_context_length_error` 消歧（429 + Retry-After 无 size 码不判 overflow）+ 字节溢出/图像错分 remedy + 重试计数头 | 仅 RetryAfterMs + Message 全文拼 body（截断帽 `[未验证]`，待 T-PR5 核对） | 借 opencode 明细 + 打码 + 500 截断；借 grok 消歧 + remedy 分流（413 走图像剥离提示，token 溢出走压缩既有 S15，不新建）；拒 models.dev 75+ 目录（compat 泛接入已对等，vendor-protocols 书面） |
| vendor 广度 | WireApi 仅 responses（chat 反序列化直接报错） | protocols 分文件 + models.dev 目录 | 专用 conversation 模型 | 三协议 + 兼容网关诚实客户端 | 已超；收口网关门测锁死（T-PR6） |

## R2 问题—根因—目标总表（G = 差距，O = 机会；全部有 R0 证据行）

| ID | 问题 | 根因 | 目标形态 | 任务 | 优先级 |
|----|------|------|----------|------|--------|
| G1 | 韧性链产线外悬空（assemble + bridge + schema 键 collective dead） | R4 DEFER 未关闭；tuning 无生产实现；Apply 不消费四键 | 零配置行为零变化；配 fallback 名单/rate/hedge 即装链，四钩落事件轨 | T-PR4a/b/c/d | P0 |
| G2 | 流式预算乘法无契约（最坏 9 次出站无人声明） | adapter 泵与 runtime 机各数各的 | 总尝试上限公式书面 + 计数门测钉死；缺省不动 | T-PR3 | P0 |
| G3 | 退避三实现并存 | 各层自写；duplication 门未覆盖 | 数学单源放 provider 纯函数，runtime 同向委托；抖动确定性可复现 | T-PR1 | P0 |
| G4 | 帽三值无分层语义 | 快/外/总三帽各写各的 | 快 10s ≤ 外 30s ≤ 总 120s 书面 + 一致性门测 | T-PR1 | P0 |
| G5 | 分类错位（501 必重试浪费；408 恒终结；400-context 子串脆弱） | 手写映射无例外表 | 例外终结表 + context 结构化消歧 + body 500 截断 | T-PR5 | P1 |
| G6 | 桥丢 Retry-After（core honor 断链） | 流错误映射一律 Unknown | hint 全路径透传 | T-PR2 | P0 |
| G7 | 网关文档超前实现 | 行为表先行，classify 无代码 | 纯函数 classify + 头门测；轮换执行书面 defer | T-PR6 | P1 |
| G8 | hedge/throttle/fallback 产线不可见 | 四钩全 nil | 切换/等待/对冲落事件轨（等待采样防风暴） | T-PR4b/c/d | P1 |
| G9 | 重试观测缺明细/计数 | 仅 RetryAfterMs | RateLimit 明细进事件载荷；计数头穿层违依赖方向→书面 defer | T-PR7 | P2 |
| G10 | 韧性无 bench 基线 | bench-turn 不覆盖重试路径 | scripted 恒败尝试数/耗时基线 + 阈值 | T-PR7 | P2 |
| O1 | 三家缺跨 provider fallback + 客户端桶 + hedge | — | 接线即超（G1 同刀兑现） | T-PR4b/c/d | P0 |
| O2 | 确定性抖动可复现 | 三家 sleep 不可注种（codex/opencode 实测；grok 时钟可注种除外） | 全链抖动经时钟/hash 确定，门测复现 | T-PR1 | P1 |
| O3 | vendor 广度已超需锁死 | codex 单 responses | 网关门测 + compat 等价 gate | T-PR6 | P1 |

## R3 整改任务（每刀含 11 要素；修改对象精确到文件/函数）

### T-PR0 基线钉（前置：无；Wave 0 只读可并行：0a 门测重跑 vs 0b 死键 grep 留证）

- 问题：执行基线无本轮留痕。根因：不适用。目标形态：本章门测数 + 三组零命中（fallback 消费点/tuning 实现/网关轮换）留证可复查。
- 整改方案：0a 重跑 `test-provider + test_mapper_extend` 留通过/失败/跳过；0b 三组 grep 输出存本章（R0 已记，执行时复核 drift）。
- 涉及范围：只读 + 门测二进制。API/架构调整：无。实现顺序：最先。前置依赖：无。
- 测试与验证：本刀即验证。性能要求：门测耗时与 R0（41.8s）同量级。兼容性/迁移影响：无。
- 完成标准：0a 全绿 + 0b 三组零命中复核一致（任一命中即停，转入对应任务）。

### T-PR1 退避单源 + 层级帽（前置：T-PR0；主改：`src/code888.provider.pas` + `src/code888.runtime.retry.pas` + `scripts/check-duplication.sh` + `docs/provider/CONTRACT.md §2.5` + `tests/provider/test_provider.lpr`）

- 问题：G3/G4。根因：三处各写退避；帽无分层语义。目标形态（落码方向终审：单源放 `provider.pas`
  纯函数 `LLMBackoffCoreMs`，`LLMRetryBackoffMs` 为快帽层薄转发，runtime `BackoffMs` 同向委托——provider→runtime
  反向禁入，故 runtime 单源案否决）：帽书面三层
  快 10s（`CODE888_LLM_RETRY_CAP_MS` 不动）≤ 外 30s（`TRuntimeRetry` 缺省不动）≤ 总 120s（core Default 不动）。
- 整改方案：provider 退避体删循环改调 runtime 单源（同单元 `uses` 已有 runtime？provider→runtime 反向禁入——
  反向依赖违分层！修正：单源放 `provider.pas` 纯函数（含确定性抖动），runtime 改调 provider（现有
  `RetryDelayMs` 已调 `LLMClampRetryHintMs`，方向正确，补 `BackoffMs` 委托同向）。check-duplication 加规则 14
  （退避循环体只许 provider 单源）。抖动：provider 补与 runtime 同构 hash 抖动 ±10%（clock 不引入，保持纯函数）。
- API/架构调整：`LLMRetryBackoffMs` 语义增抖动（±10%）；`TRuntimeRetry.BackoffMs` 改薄转发 provider。
  实现顺序：Wave 1 首刀。前置依赖：T-PR0。
- 测试与验证：`test-provider` 全绿 + 新 `TestBackoffSingleSource`（同 attempt 同基值两层差值 ≤10% + 变异断链红验证）+
  `check-duplication` 规则 14 绿。性能要求：纯函数零堆分配保持。
- 兼容性/迁移影响：provider 泵等待 ±10%（K70/K74 百 ms 量级，容差内；若门测红则该用例容差化，不回滚语义）。
- 完成标准：三谓词全绿 + CONTRACT §2.5 层级帽落字。

### T-PR2 桥 hint 透传（前置：T-PR1；主改：`src/code888.provider.agentbridge.pas:400-430` + `tests/provider/test_provider.lpr`）

- 问题：G6。根因：流错误分支一律 `CRetryAfterUnknown`。目标形态：sdkError 携带的 `retry_after_ms`（读侧
  `ISSERetryHint` 已有）透传进 `EAgentError.RetryAfterMs`；无 hint 才 Unknown。
- 整改方案：`TBridgeCompletion` 流错误分支读 hint（有面则取，无面 Unknown）。API/架构调整：无（字段既有）。
  实现顺序：Wave 1 次刀。前置依赖：T-PR1（同测文件串行）。
- 测试与验证：新 `TestAgentBridgeRetryAfterPassthrough`（429 + hint 经 core `WithRetry` fake-clock honor 延迟值；无 hint 腿 Unknown）。
  性能要求：零睡眠门测（fake clock）。兼容性/迁移影响：生产零影响（core 链产线外）；上线后 429 honor 更准。
- 完成标准：新门测绿 + 188 零回归。

### T-PR3 预算主从契约（前置：T-PR2；主改：`docs/provider/CONTRACT.md §2.5` + `tests/provider/test_provider.lpr`；零产品代码）

- 问题：G2。根因：两层预算无总契约。目标形态：流式总上限 `(A+1)×(R+1)=9`（A=adapter 缺省 2，R=runtime 缺省 2）、
  非流式 `R+1=3` 书面 + 计数门测钉死；改 adapter 缺省列后继 defer（行为冻结）。
- 整改方案：scripted 恒 500 transport 调用计数 (`TMockLLMTransport` 既有计数面复用)；CONTRACT 写死公式与缺省来源。
  （落码注记：真跳计数门测触发 provider/transport 旧栈崩溃隔离问题，改公式 + 缺省冻结 pin——`TestStreamRetryBudgetCap`
  断 `(A+1)×(R+1)=9` + `R.MaxRetries=2` 缺省冻结，`TestNonStreamRetryBudgetCap` 断 `R+1=3`；真跳计数留 K70 flaky 序列，
  本章不追。）
  实现顺序：Wave 1 末刀。前置依赖：T-PR2。
- 测试与验证：新 `TestStreamRetryBudgetCap`（==9）+ `TestNonStreamRetryBudgetCap`（==3）。
  性能要求：计数门测恒败 9 次内结束（防悬挂：既有 settle 5s 上限内）。兼容性/迁移影响：无（文档 + 门测）。
- 完成标准：两计数绿 + 上限改动任一超限即红。

### T-PR4a 调参适配 + Apply 消费（前置：T-PR3；主改：`src/code888.provider.assemble.pas`（tuning 实现落本单元内聚）+ `src/code888.runtime.config.pas` + `src/code888.runtime.cluster.pas`（缓存字段 + setter）+ `tests/runtime/test_sched.lpr` 或 `test_retry.lpr` 归属二选一落字 + `tests/config/test_config.lpr`）

- 问题：G1/G7 死键。根因：tuning 无实现；Apply 不读四键。目标形态（落码位置终审：`TConfigTuning` 落
  `runtime.config` 直接持有 `TConfig`——`TObject.MethodAddress` 只见 published 方法，`TConfig.GetInt/GetFloat`
  为 public，assemble 内反射适配案否决；assemble 只保留 `IResilienceTuning` 接口面）：`ConfigTuning(Cfg)` 工厂
  （nil → `EInvalidArgument`），缺失键给 assemble 缺省；Apply 读四键入 cluster 缓存
  （`provider.retry_*` 三元组 C12 哨兵先例同形：缺失不归零）；坏 fallback 名单 fail-open 跳过 + session 事件记一笔。
  （落码注记：FPC ObjFPC 程序约束——实现段后禁 `var` 段（计数器改 raise-catch 哨兵）、
  无 `forward` 指令的裸前置声明毒化后续过程为 nested（全前置声明补 `forward;` 指令）、
  `type` 段可居过程之间、注释内孤 `}` 破解析；测试归属落码：toml 落盘 + path 构造
  fixture（裸 `TConfig.Create` 无存储必 AV）+ `test_provider.lpr`
  `TestConfigTuningAdapter`/`TestResilienceCacheSentinel`。）
- API/架构调整：cluster 新增四字段 + setter（`SetThrottle*/SetFallbackNames/SetHedgeDelayMs`，命名终审落码时定）；
  provider→config 反向禁入保持（高层注入，assemble 零 `uses code888.config`，既有注释纪律延续）。
  实现顺序：Wave 2 首刀。前置依赖：T-PR3。
- 测试与验证：新用例（四键透传 + 缺失保持缺省 + 坏名单跳过 + 事件落轨）。性能要求：Apply 纯内存。
  兼容性/迁移影响：零配置行为零变化（tuning 缺省 = 现状直通）。
- 完成标准：test-runtime + test-config 绿 + `TestProductionStaysDirect` 仍绿（零配置谓词）。

### T-PR4b fallback 生产链（前置：T-PR4a；主改：`src/code888.runtime.cluster.pas`（链构造）+ `src/code888.provider.assemble.pas`（OnSwitch 形参化，去 nil 硬编码）+ tests）

- 问题：G1/G8/O1。根因：多成员链无构造方；OnSwitch nil。目标形态：名单非空 → 名单逐个 `ResolveNamedProvider` +
  `Bridge` + `WithRetry` + `NewFallbackProvider`；`OnSwitch` 经入参注入 runtime `AppendRetryEvent/SetRetryNote`
 （assemble "when integrated" 注记兑现删除）；空名单/单成员恒直通（既有语义）。
- API/架构调整：`AssembleResilientAgentProvider` 加 `TFallbackSwitchHook` 入参（或 tuning 扩展钩子；落码时二选一，
  不新增全局状态）。实现顺序：Wave 2 次刀。前置依赖：T-PR4a。
- 测试与验证：新 `TestProductionFallbackChain`（一败一成 + OnSwitch 事件载荷断言）+ `TestProductionStaysDirect`
  更新为零配置谓词（语义收紧，非删除）。性能要求：单成员零额外分配（直通分支）。
  兼容性/迁移影响：零配置零变化；配名单即切换（文档 `user-guide` 落迁移注记，见 T-PR4d 同批）。
- 完成标准：新链门测绿 + 旧直通谓词绿。

### T-PR4c throttle 接线（前置：T-PR4b；主改：cluster + assemble + tests；与 PR4b 同文件故串行）

- 问题：G1/G8/O1。根因：桶完备但产线无票。目标形态：`rate_per_second>0` 才装最外层（缺省 0 关闭）；
  `MaxWaitMs/MaxAcquires` 透传；`OnWait` 首等待 + 汇总计数落轨（每次等待落轨违风暴纪律，拒绝）。
- 整改方案：assemble 内 `Rate>0` 分支已存（`assemble.pas:312-324`），补 OnWait 入参化 + cluster 透传缓存值。
  实现顺序：Wave 2 第三刀。前置依赖：T-PR4b。
- 测试与验证：新 `TestThrottleGate`（fake gate 拒绝序列 + 有界等待 + 超窗 `aecRateLimited` + 首事件采样）。
  性能要求：`TryAcquire` O(1)；等待取消感知（既有）。兼容性/迁移影响：缺省关闭零变化。
- 完成标准：新门测绿。

### T-PR4d hedge opt-in（前置：T-PR4c；主改：assemble + `docs/provider/CONTRACT.md §R4` + `docs/user-guide.md` 迁移注 + tests；同文件串行）

- 问题：G1/G8/O1 + R4 DEFER 关闭。根因：`hedge_delay_ms` 缺省 0 关闭 + 四钩 nil + 去重/费用未决。
  目标形态：`delay>0` 才装；`MaxTotalMs` 装配侧显式 30000（core 缺省不动）；`OnHedged` 落事件（带双倍成本标记）；
  去重语义书面（core 两路各走内层 retry，首 delta 落定，输路 Cancel + 增量不外泄——core 既有保证，文档写清即关闭 DEFER 第一项）；
  费用复核书面（opt-in 即用户接受双倍 token，事件可审计——关闭 DEFER 第二项）。
- 整改方案：assemble 补 `MaxTotalMs` + OnHedged 入参化；CONTRACT R4 段 “DEFER” 改 “CLOSED（本章）”；user-guide 加 hedge 费用注。
  实现顺序：Wave 2 末刀。前置依赖：T-PR4c。
- 测试与验证：新 `TestHedgeOptIn`（delay>0 双路先到胜 + 事件；缺省 0 不装复用旧门测）。
  性能要求：hedge 线程池 core 内托管（既有）；门测 fake-clock/门闩零真睡。兼容性/迁移影响：缺省关闭零变化。
- 完成标准：新门测绿 + R4 DEFER 字面清零（grep `DEFER` provider 域零命中）。

### T-PR5 分类硬化（前置：T-PR4d；主改：`src/code888.provider.pas`（`MapHttpStatusToLLMError` + `LLMStatusIsRetryable` 例外表）+ `tests/provider/test_provider.lpr`；可与 T-PR6 并行）

- 问题：G5。根因：手写映射无例外表；context 子串脆弱；body 无帽（截断现状待本刀首节核对：若已有帽则本节改“门测钉帽值”）。
- 目标形态：终结例外 `501/505/525/526/408`（provider 侧先拦截再委托 core，不碰 core）；400-context 改精确码白名单
  （`context_length/invalid_request_error-context/max_tokens/context_window` 精确子串集，落码时冻结，裸 `context` 退役）；
  429 + Retry-After 无 size 码不判 overflow（借 grok 消歧）；body 拼串 500 截断（锚 opencode 500）。
  （落码注记：裸 `context` 退役后精确白名单补空格形 `context length`/`context window`
  （`maximum context length` 实证）；429 有 hint 走 `lecRateLimited` + `[retry_after_ms=N]` 后缀，截断后后缀保留。）
- API/架构调整：`MapHttpStatusToLLMError` 输出 Message 可能变短（截断）+ 501 由可重试转终结（行为收紧，安全方向）。
  实现顺序：Wave 3（与 T-PR6 并行）。前置依赖：T-PR4d。
- 测试与验证：分类表门测（终结集 × 可重试集 × 消歧三元组）+ 现有 `TestContextOverflow400` 同步精确化。
  性能要求：纯函数。兼容性/迁移影响：501/408 重试浪费消除（支出减少）；Message 截断下游断言若依赖全文需同步（grep `HTTP 5` 断言先行）。
- 完成标准：分类门测绿 + 188 零回归。

### T-PR6 网关收口（前置：T-PR4d；主改：新增 `src/code888.provider.gateway.pas`（纯函数 `ClassifyGatewayError`，无传输）+ `src/code888.provider.openai.pas`（头断言点）+ `docs/provider/mappings/opencode-gateway.md §6/§9` + `tests/provider/test_provider.lpr`；可与 T-PR5 并行）

- 问题：G7/O3。根因：行为表无代码。目标形态：四型 classify 纯函数（FreeTier→轮换信号值对象 / RateLimit→等待 / 401→透传+B8 / 5xx→预算）+
  头门测（诚实 UA、无一票否决头、稳定键存在，经 `BuildOutbound` + scripted 传输断言）；换出口 IP 执行 + 备用基址
  自动切换书面 defer（无出口管理面，不建；备用基址复用 T-PR4b 名单链，文档写清复用关系）。
- API/架构调整：新增纯函数单元（无新传输依赖）。实现顺序：Wave 3（与 T-PR5 并行，不同文件）。
  前置依赖：T-PR4d。
- 测试与验证：新 `TestGatewayClassify` + `TestGatewayHeaders`。性能要求：纯函数。
  兼容性/迁移影响：classify 未被生产调用前零影响（调用点接入 T-PR4b 链另行一小刀，含在本刀验收内：FreeTier 型触发名单下一家）。
- 完成标准：两门测绿 + mappings “未实现”措辞清零。

### T-PR7 观测明细 + bench（前置：Wave 3；主改：`src/code888.runtime.retry.pas`（事件载荷加 `limit/remaining/reset` 可选字段）+ `benchmarks/turn/bench_turn.lpr`（恒败基线）+ 阈值（`scripts/bench-check.sh` 或 `gen-bench-thresholds.sh` 通道）+ docs）

- 问题：G9/G10。根因：事件载荷只有 RetryAfterMs；bench 无重试覆盖。目标形态：retry 事件载荷加 RateLimit 明细
  （有则填，无则缺席，不臆造——沿用量 breakdown 纪律）；bench 恒败尝试数/总耗时基线 + 阈值；重试计数头书面 defer
  （provider 无 turn 计数视野，硬做穿层违依赖方向，拒绝）。
- 整改方案：载荷字段可选透传（`TLLMHttpResponse.Headers` 已有头，request 机拼事件时摘取）；bench 用 scripted 恒 429
  + Retry-After 小值跑满预算计时。实现顺序：Wave 4。前置依赖：T-PR5/T-PR6。
  （落码注记：载荷以 `AppendRetryEventDetail(E, AAttempt, AMax, ADelayMs, ARate: array of string)` 落 `rl_<name>`
  键（`[]` 为空无键；open array 禁 `nil`）；bench 非流整包恒 500 单次出站（头前泵只在流式 OpenSSE 路径，
  非流 50 iter 恰 50 hops——`turn.Retry.always-fail`，阈值 2500 = 本机最差 503µs×5 上取整）。
- 测试与验证：载荷字段门测 + `bench-check` 绿。性能要求：阈值零改动纪律（`bench-repeat.sh` 3 轮取优）。
  兼容性/迁移影响：事件载荷加字段（消费者按缺席容忍；session 事件为 JSON，兼容）。
- 完成标准：门测 + bench 双绿。

### T-PR8 总验收（前置：T-PR7；全仓只读验证 + 文档同步）

- 问题：全章落地确认。根因：不适用。目标形态：§R5 矩阵全绿；ROADMAP §8 补本章流水行；工作区可说明。
- 整改方案：按 §R6 口令按序执行，任一步红即停。涉及范围：验证 + 同步。API/架构调整：无。实现顺序：最后。
  前置依赖：T-PR0–T-PR7 全部完成标准达成。
- 测试与验证：本刀即验证。性能要求：bench 全绿。兼容性/迁移影响：本刀只验证。
- 完成标准：§R6 全绿 + 矩阵无红 + 工作区可说明（改动清单明确或已提交——提交需作者显式授权，本章不代提交；
  worktree/分支删除等待用户确认）。
- 执行记录（2026-10-04，`NEXTPAS_CORE=<core-pin-34e7968 worktree>/core`，证据见 goal scratch `gate-*.log`）：
  `check-modules`/`check-duplication`/`docs-check` 全 exit 0；`test-provider` 188→200/0/0 +
  `test_mapper_extend` 3/0/0 + runtime 十一套件 + `test_config` 64/0/0 + `test_review_fixes` 11/0/0；
  `bench_turn`（含 `turn.Retry.always-fail` 585µs PASS）绿；已提交 `e0114ac`
 （分支 `r-series-provider-resilience`，18 文件 +1412/−92，工作区干净）。
  未闭环两项（环境阻塞，非本章回归）：全量 `bench-check` 两次红于不同的既有紧门
  （sched/server/git/session/permission，本章零触及；共享机 load 80–100，turn 域每次全绿；阈值零改动）；
  `test-full` 未跑（机器被 sibling 全门禁占据；quiet-machine waiter 已挂载，绿后以新提交同步本行与 ROADMAP §8）。
- 收官补记（2026-10-04 晚，安静机器 load<20）：`make bench-check` 全绿（`BENCHFULL_EXIT=0`；
  前两次红的紧门 `burst-50`/`flock`/`gate-combo`/`Blame`/`Compact`/`Decide` 本次全 PASS，
  `turn.Retry.always-fail` 298µs；证据 `gate-bench-full.log`）+ `make test-full` 全绿
  （`TESTFULL_EXIT=0`；2480 passed / 0 failed / 0 skipped + smoke-tui + server-e2e +
  stress-setmeta + cancel-feeder 全 PASS；证据 `gate-testfull.log`）。
  §R6 全绿达成，R-series 正式收官。

## R4 波次（依赖序；跨波串行；波内并行仅 Wave 3）

- Wave 0：T-PR0（0a/0b 两 lane 并行：门测重跑 vs grep 留证，不同产出无文件冲突）。
- Wave 1：T-PR1 → T-PR2 → T-PR3 全串行（同 `test_provider.lpr` 累加门测；PR1 含 provider/runtime 双文件）。
- Wave 2：T-PR4a → T-PR4b → T-PR4c → T-PR4d 全串行（同 assemble/cluster 文件链；钩子入参形由 PR4b 定，c/d 遵循）。
- Wave 3：T-PR5 ∥ T-PR6（并行度 2；文件不交：provider.pas vs gateway 新单元 + mappings + docs）。
- Wave 4：T-PR7 单刀。Wave 5：T-PR8 总验收。

## R5 覆盖矩阵（问题→任务→验收标准；无遗漏）

| 问题/机会 | 任务 | 验收标准 |
|-----------|------|----------|
| G1 链悬空 | T-PR4a/b/c/d | 零配置直通谓词绿 + 配名单/rate/hedge 三门测绿 + 四钩事件落轨 |
| G2 预算乘法 | T-PR3 | 计数 ==9/==3 双绿 + CONTRACT 公式落字 |
| G3 退避三实现 | T-PR1 | 薄转发 + 规则 14 绿 + 一致性门测绿 |
| G4 帽分裂 | T-PR1 | 三层书面 + `inner≤outer≤total` 门测绿 |
| G5 分类错位 | T-PR5 | 分类表门测绿 + 188 零回归 |
| G6 桥丢 hint | T-PR2 | honor 延迟值门测绿 |
| G7 网关超前 | T-PR6 | classify + 头门测绿 + “未实现”清零 |
| G8 不可见 | T-PR4b/c/d | 切换/首等待/对冲事件三绿 |
| G9/G10 观测/bench | T-PR7 | 载荷字段 + bench-check 双绿 |
| O1 三家缺链/桶/hedge | T-PR4b/c/d | 同 G1/G8（接线即超） |
| O2 确定性抖动 | T-PR1 | 复现门测绿 |
| O3 广度锁死 | T-PR6 | 同 G7 |
| R4 DEFER 两项 | T-PR4d | `DEFER` provider 域零命中 + 去重/费用书面 |

## R6 最终验收流程（严格可执行；`NEXTPAS_CORE` 前缀必填，裸 make 必红）

```sh
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make check-modules && NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make check-duplication && make docs-check
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make test-provider test-runtime test-config
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make bench-check
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make test-full
git status --short && git branch -vv && git worktree list
```

每步记录通过/失败/跳过数；任一步红即停并回写 §R5 对应行（格式：门测命令 + 通过数 + 日期）；
全绿后同步 ROADMAP §8 与本章状态，作者显式授权后提交（`feat(provider): …`）。
`test-full` 为扩大范围回归（日常开发增量验 provider/runtime/config 三域即可，见验证闭环）。

## 附录 R-A 三仓锚点（路径:行，引用不搬运）

- codex：`codex-rs/core/src/responses_retry.rs:91-173`（Retry-After deadline 优先 + 传输降级 + 预算耗尽存 `ExhaustedResponseRetry`）；
  `codex-rs/core/src/client.rs:2285`（`try_switch_fallback_transport`）；`model-provider-info` RetryConfig 缺省与钳制
  （本轮子代理实证：base 200ms/上限 100/默认 4/5，`[未验证]` 未亲读，引用前复核）。
- opencode：`packages/llm/src/route/executor.ts:91-112,345-362`（窄可重试集 + Retry-After 解析 + ±20% 抖动 + MAX 10s）；
  同文件 `rateLimitDetails/requestId/secretValues/BODY_LIMIT`（明细 + 归因 + 打码 + 500 截断）。
- grok-build：`crates/common/xai-circuit-breaker/src/retry_policy.rs:1-95`（server/edge_client/client_storage 三预设）；
  `crates/codegen/xai-grok-sampling-types/src/error.rs:410-539`（is_retryable/retry_after/should_retry/context 消歧/
  字节溢出 remedy）；`conversation.rs:646`（`x-grok-transient-retry` 计数头，本章 defer 对标）。
- core 现货（不改，仅消费）：`nextpas.core.agent.{retry,fallback,throttle,hedge}.pas` + `agent.resilience.pas:ClampHintMs` +
  `http.client.decorator.pas:HttpStatusIsRetryable`；本章 pin `34e7968e date 2026-10-03` 下均存在（实证已读）。

## 附录 R-B 审查记录（3 轮 + 并发优化，落盘前已执行，受影响部分已修复）

- 完整性审查：G1–G10/O1–O3 逐行对 §R3/§R5。初稿遗漏两项已修复：① R4 DEFER 关闭无归属任务（现归 T-PR4d 验收含 `DEFER` 零命中）；
  ② O2 确定性抖动无门测（现归 T-PR1 `TestBackoffSingleSource`）。依赖无遗漏（PR4a→b→c→d 链；PR5/6 前置 Wave 2 落定）。
- 一致性审查：初稿 T-PR4b/c/d 并行（同改 assemble/cluster）→ 改 Wave 2 全串行；初稿 T-PR1 改 runtime 侧单源
  （provider→runtime 反向依赖）→ 改 provider 侧单源（方向与既有 `RetryDelayMs` 调 `LLMClampRetryHintMs` 一致）；
  初稿 T-PR3 改 adapter 缺省 2→1（K74 用例依赖缺省次数 `[未验证]`）→ 改只钉上限不改缺省；初稿重试计数头硬做
  （provider 无 turn 视野，穿层违依赖方向）→ 改 T-PR7 书面 defer。过度设计压除：出口 IP 轮换执行、75+ 模型目录、
  第二套退避实现均拒（各有去向：defer/compat 单源/规则 14）。
- 可执行性审查：每刀修改对象到文件/函数/行级；验证命令均为现存 Makefile/scripts 目标；完成标准均为可断言谓词；
  T-PR5 body 帽首节自带核对分支（有帽则改钉帽值）；T-PR6 FreeTier 接入点含在本刀内（非悬空“另行”）。
- 并发优化：仅 Wave 0（只读双 lane）+ Wave 3（PR5∥PR6，文件不交）并行，并发度 ≤2，读多写少，写任务窄并发；
  Wave 1/2/4/5 全串行。主仓直写需确认；本章 core 零改动，无 worktree 开销。

本章为 Provider 韧性供给链最终版本，无已知遗漏、冲突或无法执行项，可直接按波执行。

# F-series 会话分叉×跨会话对比×全局搜索生产硬化 Plan（FH-series · 2026-10-05 · 现行单源追加章）

> 目标：Waves0-5 合入后（fork 分支点物理复制 + 双根 diff 算法 + 全局搜索索引 + search loop / fork picker / badges / cross-diff UI 已落码，见 src `F-series Wave` 标记）的 edge + bench + docs 生产硬化，做到最佳形态。
> 锚：ROADMAP §8 F-series（`docs/plans/ROADMAP.md:1202` 开工行）/ tui TREE §3.3（`docs/tui/TREE.md:132-143` + §3.5）/ session CONTRACT §6.3（fork）§6.6.2（FTS）/ tui CONTRACT §16 §26 §36。
> 纪律：只碰 `session.*fork/scan/diff` + `tui.session.*search/fork/diff`（`src/code888.session.{core,cursor,export,index,pure,pas}` + `src/code888.tui.session.{nodemodal,keyroute,pas}` + `src/code888.tui.sessiontree.pas` + `src/code888.tui.tree.pas` + `src/code888.tui.session.export.pas` + `tests/session|tui` + `benchmarks/tui/bench_tui.lpr` + `scripts/bench-check.sh` + `docs/session|tui` + 本章）。他模块只读不改；core 零改动（LCS/分词反哺只记队列，不在本章开 worktree）。
> 方法：本章即上一阶段反思对标的整改单源；G = 差距（含做错/缺失/落后），O = 超越机会；全部有基线证据行；不确定标 `[未验证]`。

## FH0 基线事实（2026-10-05 实测，证据行）

- 落码面（`grep -rn "F-series Wave" src/*.pas`）：Wave 1a 扫描单源（`session.core.pas:2390,2434` + `cursor.pas:58`：`SessionEventScanLines/PrefixBody`，Keep 含空白行）/ 1b 谓词单源（`core.pas:2450` `SessionMetaMatchesQuery`：id/title 大小写折叠子串；`index.pas:263` 复用；`session.pas:426` `CollectSearchMatches` 单快照 + 内存过滤）/ 1c 分支查询（`core.pas:2459,2480` `ListForkChildren/CollectForkDescendants`；`checkpoint.pas:943` 复用）/ 1d 预览（`core.pas:2526` `ForkPreview` 零写盘 + `Bytes` 前缀字节）/ Wave 2 双会话比较（`export.pas:81,663,819,882,953` `SessionDiffStrings/SessionCompareSessions` 双面 tool+text 独立 LCS）/ 3a 防抖（`nodemodal.pas:102,122,595,605` 50ms `kGlobalSearchDebounceMs` + `NoteKey/ShouldFetch/PollFetch`）/ 3b 会话源（`nodemodal.pas:115,118,550,571` + `session.pas:130,497` 三字段简表 id/title/updated）/ 3c 跨跳（`nodemodal.pas:206,808,892` `SetCurrentSessionId/efResumeSession`，选中自身空转）/ 3d 独立行（`nodemodal.pas:208,836,1449` + `session.pas:3022` 模态关仍画）/ 3f 探针（`keyroute.pas:140,301` + `session.pas:1678,2554`）/ 4a 命名 fork + picker + 执行（`core.pas:255` `ForkSessionEx`；`nodemodal.pas:231,244,1104,1156` `RebuildForkCands/ForkRun` message-id 倒序 + 预览→fork→resume）/ 4b 徽标（`sessiontree.pas:36,156,464,474,484,536` parent 链深度封顶 2：0=''/1='⑂'/≥2='⑂⑂'）/ 4c 跨 diff（`nodemodal.pas:237,1045` `RebuildCrossDiff` + `export.pas:109,984` + `tree.pas:121,704,730` 本树首行序列；结果以内层文本面为准，结构面只计数）/ 5a bench（`bench_tui.lpr:480-530` 四纯面 + `bench-check.sh:127-130` 50000µs 保守上限）。
- fork 主路径（`session.core.pas:2611` `ForkSessionEx`）：`LoadSessionById` 源 → `ReadFileLines` 全量 → `SessionEventScanLines`（白名单全轨检查）→ `SessionEventPrefixBody` 组装 → `WriteAtomic` 新 events → `LoadSessionById` 重载 → 写 `parent_session_id` + Title（'' 即 `Src.Title+' (fork)'`）。O(n) 内存 + 双 Load；无大小帽；无 fork bench。
- 搜索匹配面分裂：meta 侧 `SessionMetaMatchesQuery`（`core.pas:2451`：`LowerCase` ASCII 形 + id/title Pos）vs 内容侧 `GlobalSearchFallback`（`nodemodal.pas:670`：`LowerCase(Trim)` + 逐行 Pos，上帽 `FtsCapHits`）vs S43 树内（`tree`：`UTF8ToLower` 逐码位 simple lowercase + SearchText 全文）。三处折叠语义不一致（ß/NFD/CJK 已在 `test_tree` 钉住树内，meta/回退无同等钉）。
- 阈值面：`kFtsIndexUseThreshold=100`（`index.pas:36`）+ `kFtsRecallMax=50`（`FtsCapHits` 上帽）。`CollectSearchMatches`（`session.pas:426`）阈值未达即空 → `GlobalSearchRun`（`nodemodal.pas:734`）回退当前会话 `Fallback` 全量扫。会话数 <100 时“全局搜索”实为本会话搜索（命名误导，已在 tui CONTRACT §26 上收三局限但缺门测钉）。
- 死纯面：`FtsTokenize/FtsScoreBM25Lite`（`index.pas`）生产零调用方（`grep` 仅定义 + 注释 + 门测；`SessionIndexFind` 仍走 `SessionMetaMatchesQuery` 子串）。`SessionIndexFind` 与门面 `CollectSearchMatches` 双通道并存（后者单快照，语义同但各一实现）。**索引写路径无人调**：`SessionIndexUpdate` 生产零调用方（`grep` 仅 `index.pas:8` 注释 + 门测 `test_session.lpr:4735` 调用；`SaveMeta`/`ListSessions`/fork 全不碰 index；`CollectSearchMatches` 走 `ListSessions` 真源不读 `index.json`）——索引实际只增不改（建后靠缺失/损坏重建），fork/新建会话后读侧恒旧。
- fork 扫描与 Load 的 torn-tail 语义分叉：`LoadEventsFromDisk`（`core.pas:1995`）有 W1 愈合（尾行截断形 + 文件不以换行结尾即丢尾自愈）；`SessionEventScanLines`（`core.pas:2393`）无愈合（任何坏行即 `ssoBadJson`，不分尾/中段、不看换行）。同等崩溃半写下：Load 自愈成功 → Fork/Preview 同一文件报 `ESessionCorrupt`（`ForkSessionEx:2636`）。cursor 路径 fail-soft（返 0）不受影响。
- fork picker 与 cross-diff 生产不可达：`RebuildForkCands/ForkRun`（`nodemodal.pas:1158/1107`）与 `RebuildCrossDiff`（`:1045`）全仓零生产调用方（仅门测 `test_session.lpr:8443/8451/8579` 直调；`keyroute` 无 fork 动作分支；模态动作栏无 fork/cross-diff 入口）。`tests/tui/pty/fork-picker-open.yaml` 与 `cross-diff-open.yaml` 为 stub（`printf` 占位断言，未真驱二进制）。徽标反例：`TreeForkBadge` 经左树渲染消费（门测 `8533` 断行 Title 含 ⑂），可达。结论：Wave 4a/4c 落的是“纯面 + 门测”，用户在真终端按不出 fork/cross-diff。
- LCS 双实现：`TuiDiffSubtree`（`tui.tree.pas:664`：前后缀 + 中缀 DP，n·m>1e6 降级左删+右增）vs `SessionDiffStrings`（`export.pas:663`：同形注释“域不同故各一实现”）。阈值同 1e6 但分两处字面量，无共享常量，无互锁门测。
- 静默失败：`TNodeModalCtl.ForkRun`（`nodemodal.pas:1104`）全路径 `except Exit(False)` + 预览失败 `Exit`，无 Err 回传；UI 层无法区分“分支点非法 / 读盘失败 / 命名失败”，只能留原会话（与 `GlobalSearchFail` 有 Err 文案不对称）。
- 文档悬空：`docs/remediation.md` 无 F-series 章（`grep ^#` 章序列 N/T/L/H/C/R/D/R 无 F；`grep F-series` 仅 codeServer888 波次 1 命中）。`ROADMAP:1202` + `TREE:127,141,143,209` + `tui/CONTRACT:334,638,643` + `U1-search:86-91` 均写“见 remediation F-series 章 Wave X”→ 悬空引用。session CONTRACT 缺 `ForkPreview/ListForkChildren/SessionCompare/GlobalSearchSessionBriefs` 签名节；tui CONTRACT 缺 `RebuildCrossDiff/ForkRun/RebuildForkCands` 签名节；`architecture/overview.md` 零提及 fork/diff/search。
- 门测面（`tests/session/test_session.lpr` + `tests/tui/test_session|test_tree`）：fork 主用例 + 白名单拒绝 + 原子字节一致 + 23 kind 许可 + 空行前缀三方一致 + 101 会话谓词/隐藏/50 帽 + 分支查询 + 预览一致 + 双面 diff + 门面早退；TUI S43/S44 纯面 + 模态流 + T9 状态机 + U1 装配 + F3a-f/F4a-c 各一主用例。缺：并发 fork / 超大历史 fork 正确性 / 阈值边界 99-101 / 隐藏会话搜索 / gsError 全路径 / 自比与缺席跨 diff / 徽标环与断链 / 大向量 LCS 精确性（仅小向量 + 降级挡爆炸）。
- 对照仓（实现不 `uses`，引用不搬运）：codex `core/src/turn_diff_tracker.rs:1-60`（文件编辑 unified diff + `DIFF_TIMEOUT=100ms` 超时回退粗 diff；无会话 fork/工具序列对比/全局搜索——fork 仅 `tui/src/session_resume.rs:1` resume-or-fork 的 cwd 提示动作）；opencode `tui/src/component/dialog-session-list.tsx`（会话列表 dialog + rename/move 行内动作；无 fork/diff；搜索为列表过滤形）；grok-build `xai-grok-session-search/src/fts.rs:1-100`（SQLite FTS5 + triggers 同步 + `content_hash` 去重 + bootstrap 租约 + recovery 隔离；`pager-minimal/overlay.rs:1-60` prompt-anchored 下拉视口 cresce；`file_search/dropdown.rs:MAX_VISIBLE_ROWS=6` + `GlobalSearchVisibleRows` 同源）。性能/UI 维度锚 grok-build（design-conventions §0.3）。
- 架构根本判断：D19 单一 Event 真源 + workspace-key 分桶 + append-only + WriteAtomic + 纯函数派生（树/搜索/比较）方向正确，与三家择优一致，无路线错误。根本问题是 **Waves0-5 落码后硬化缺三件：edge 语义未钉全（阈值/自比/环/静默失败）+ bench 只有纯面保守上限（无 fork/索引/大向量基线）+ docs 单源悬空（引用指向不存在的章）**。本章只补此三件，不扩新功能。

## FH1 三仓对照择优（引用不搬运；拒绝写理由）

| 主题 | codex | opencode | grok-build | code888 现状 | 择优（本章硬化用） |
|------|-------|----------|------------|--------------|-------------------|
| fork 语义 | 无真 fork（cwd 复用提示）；回滚按 user-turn 定界 + 超量 clamp（session CONTRACT §6.3.2 已借） | 无 fork（move/rename 列表动作） | 无 fork 证据 | 物理复制 O(n) + parent 溯源 + 白名单 + 预览（刀 18 + Wave 1/4a） | 已超（真 fork 唯我方有）；但 picker/执行生产不可达（G13，先接线再谈超）；本章只硬化 edge（并发/超大/残留/静默失败显式化），拒真指针/压缩（CONTRACT §6.5 后移冻结不变） |
| diff 算法 | TurnDiff 文件 unified（有差异才输出 + 100ms 超时粗退） | 无对话 diff | 无工具序列对比 | 双实现 LCS（前后缀 + DP + >1e6 降级左删+右增）+ 无差异空态 | 借 codex 有差异才输出思想：本章以空态门测 + 阈值互链锁死，不改 1e6 阈值、不加新帽；拒文件 unified 形状（对话面=工具/文本序列，域不同） |
| 搜索索引 | 无全局搜索 | 列表过滤（无索引） | SQLite FTS5 + triggers + content_hash + 租约 + recovery + snippet/分页 | index.json 派生缓存 + meta 子串 + Fallback 全量扫 + FTS 纯切片死代码 + 写路径无人调 | 借 grok 内容面/去重/损坏自愈思想，拒 SQLite（D19 冻结）：本章只做诚实化（FH-C 去留冻结 + FH-E 阈值/回退/局限落字 + 门测钉），真内容索引/mmap/分页仍后移（CONTRACT §6.5 不动） |
| 搜索 UI | 无 | 两段式 picker（借交互形状，S44 已借） | prompt-anchored 下拉 + MAX 6 行 + 视口 cresce | 防抖 50ms + 会话/节点双源 + 独立行 + 所见即所跳 + Esc 两段 | 借 grok 6 行同源（已借 `GlobalSearchVisibleRows`）；本章补阈值/隐藏/空查询/折叠口径 edge（PhaseText 五分支/VisibleRows/越界跳已有门测 `test_session:7887/7818/8096`，复用不重建），不改 50ms 值 |
| 徽标/分支 | 无 | 无 | 分组折叠（无 fork 徽标） | 深度封顶 2（⑂/⑂⑂） | 独有面；本章只补环/断链/隐藏 edge，不加分支计数/链可视化（新功能，拒绝） |

## FH2 问题—根因—目标总表（G = 差距，O = 机会；全部有 FH0 证据行）

| ID | 问题 | 根因 | 目标形态 | 任务 | 优先级 |
|----|------|------|----------|------|--------|
| G1 | docs 单源悬空（四处“见 F-series 章”无章；两 CONTRACT 缺签名节；overview 零提及） | Wave 0a 只写引用未落章 | 本章即单源；引用全部可达；签名节落字；overview 一句话索引 | FH-A/B/C | P0 |
| G2 | fork 静默失败（`ForkRun` 全吞异常，UI 无法区分原因） | 预览布尔 + `except Exit` 无 Err 通道 | 失败原因显式化（预览 Err 透出 + 执行失败落瞬态提示/ErrMsg，不抛穿键路） | FH-D | P0 |
| G3 | 全局搜索命名误导（<100 会话时实为本会话搜索；阈值/回退/三局限无门测钉） | 阈值早退 + 回退同函数内分支，无边界门测 | 阈值 99/100/101 + 隐藏过滤 + 空查询 + 回退一致性门测钉死；文案诚实（计数行区分“会话命中/本会话命中”或文档落字，二选一冻结） | FH-E | P0 |
| G4 | 匹配面三语义分裂（meta ASCII Lower vs 回退 Lower vs 树内 UTF8ToLower；ß/NFD/CJK 口径不一） | 各面自写折叠，无对照表 | 对照表落 CONTRACT + 元面与回退面至少统一到“与树内同口径或书面差异”；门测钉 ß/NFD/CJK 三例在 meta/回退面 | FH-E | P0 |
| G5 | fork O(n) 无帽（全量读 + 字符串装配 + 双 Load；超大历史无正确性门 + 无 bench） | 物理复制直实现，无守卫 | 前缀字节上限书面（或分块装配，二选一）+ 超大历史正确性门 + fork bench 基线；并发 fork 行为书面（串行/最后写胜，不加锁） | FH-F/G | P0 |
| G6 | LCS 双实现无互锁（同 1e6 字面量两处；大向量只有降级挡爆炸，无精确性/一致性门） | “同形各一”注释代替互锁 | 阈值常量同源注释互链 + 双实现一致性门（同输入同统计）+ 大向量精确小例 + 跨 diff 大向量 bench | FH-F/G | P1 |
| G7 | 跨 diff 语义半写（结果只用文本面，结构面只计数；自比/缺席/空会话/坏会话 edge 无门） | Wave 4c 装配注释“以内层文本面为准”，调用方 S44 路径复用假设未钉 | 自比工具面全零 + 文本面全 keep（`Dropped+Added=0` 画无差异空态）+ 缺席/空/坏对端零半输出 + 空会话方向门测 | FH-F | P1 |
| G8 | 搜索 loop 同步 IO（每键 `ListSessions` 全量扫；无 worker/取消；U2 `ShouldOffload` 未接搜索） | 键路直调 `GlobalSearchRun`，PollFetch 同路径 | 同步路径保留 + 性能门（100/1000 会话键路 bench 或 N 次 PollFetch 上限，二选一）+ 超限回退/截断书面；worker 接入判决定案（接或书面拒，二选一） | FH-G | P1 |
| G9 | 徽标 edge 未钉（环/断链/隐藏父/深链封顶行为只有实现注释，无门测） | parent 链信任上游，无恶意输入门 | 环/断链/隐藏/深链（>2 封顶）四门测 + 深度语义落 CONTRACT | FH-F | P1 |
| G10 | bench 只有保守上限（四纯面 50000µs 无 5 轮基线；无 fork/索引/跨 diff 大向量） | Wave 5a 先挡 O(n²) 结构回归，基线回写留后刀 | fork 前缀 bench + 索引选路 bench（阈值上下）+ 跨 diff 大向量 bench + 四纯面基线回写（5 轮取优，阈值只收紧不放宽） | FH-G | P1 |
| G11 | `FtsTokenize/Score` 死代码 + `SessionIndexFind` 双通道（index 全量 vs 门面单快照）+ 索引写路径无人调 | K7 纯切片先行，调用方未收敛；增量更新无生产调用 | 去留冻结：删除/接线/书面保留三选一；`SessionIndexFind` 与 `CollectSearchMatches` 去向冻结（删一或书面分工 + 互链）；保留则 fork/新建后调 `SessionIndexUpdate`（+门测），删除则无一致性可言 | FH-C | P2 |
| G12 | fork 扫描与 Load 的 torn-tail 语义分叉（Load 自愈、Fork 报 Corrupt） | 扫描单源未继承 W1 愈合分支 | 二选一冻结：扫描侧同口径愈合（返 Keep 前缀 + 愈合标记）或书面分歧（fork 严格语义 + 用户指引）；门测钉同文件双路径一致/分歧 | FH-F | P1 |
| G13 | fork picker 与 cross-diff 生产不可达（零生产调用方；PTY yaml 为 stub） | Wave 4a/4c 只落纯面 + 门测直调，未接动作栏/键路 | 接线（二选一：模态动作/键路入口，复用既有通道不新开模态）+ 键路门测 + PTY 真驱动或 stub 标注；拒接则书面 defer + UI 不展示入口 | FH-D2 | P0 |
| O1 | 真 fork + 工具序列对比为独有面（三家皆无） | — | 接线（G13）+ edge + bench + docs 锁死即超，不扩功能 | FH-D/F/G + FH-D2 | P0 |
| O2 | 零依赖 index.json + fail-soft 重建 vs grok SQLite 全套 | D19 拒 SQLite | 去留结论随 FH-C（保留则补 fork 后 Update 调用 + 门测；删除则本项关闭）；不另立任务 | FH-C | P1 |

## FH3 整改任务（每刀含 11 要素；修改对象精确到文件/函数）

### FH-A 文档单源落章（前置：无；只改 `docs/remediation.md` 本章 + 三处引用复核；docs-only）

- 问题：G1 悬空。根因：引用先行章未落。目标形态：本章为 Wave 0-5 + 硬化唯一单源；`ROADMAP:1202/TREE/TUI-CONTRACT/U1-search` 的“F-series 章”全部可达（行号互链）。
- 整改方案：本章落盘即单源；复核四处引用可达（ROADMAP §8 补本章流水一行；TREE §3.3 分叉/跨会话行、tui CONTRACT §16 后节 + §26/U1-search 后节、session CONTRACT §6.5 fork 后移行的“F-series 章”所指即本章，节号精确到 FHx，缺失才改字）。零产品代码。
- 涉及范围：`docs/remediation.md`（本章）+ `docs/plans/ROADMAP.md §8`（一行流水）+ `docs/tui/{TREE.md,U1-search.md,CONTRACT.md}`（引用行 only）+ `docs/session/CONTRACT.md`（一句索引）。API/架构调整：无。实现顺序：FH Wave 0 首刀。前置依赖：无。
- 测试与验证：`make docs-check` 绿 + 全仓 `grep "remediation.*F-series"` 四处引用可达（行号复核）。性能要求：无。兼容性/迁移影响：无。
- 完成标准：docs-check 绿 + 四处引用行号与本章节号一致（任一悬空即红）。

### FH-B 两 CONTRACT 签名节（前置：FH-A；只改 `docs/session/CONTRACT.md` + `docs/tui/CONTRACT.md` + `docs/architecture/overview.md` 一句）

- 问题：G1 缺签名。根因：Wave 落码未回写 CONTRACT。目标形态：session 侧 `ForkPreview/ListForkChildren/CollectForkDescendants/SessionDiffStrings/SessionCompareSessions/GlobalSearchSessionHits/GlobalSearchSessionBriefs` 签名 + 错误 + 不变量落 `session/CONTRACT §6.3/§6.6.2`；tui 侧 `RebuildForkCands/ForkRun/RebuildCrossDiff/CrossDiffRows/GlobalSearch*` 落 `tui/CONTRACT §26/§36`；overview 加 F-series 一句索引（不复述规格）。
- 整改方案：逐函数抄 interface 签名 + 错误字面（`ESessionOpFailed/ESessionCorrupt` 含行号语义）+ 线程/IO 注记（TUI 只经门面只读；fork 写侧经 core）。措辞以 FH-A 为准。零产品代码。
- 涉及范围：上列三文档。API/架构调整：无（落字既有实现）。实现顺序：FH Wave 0 次刀。前置依赖：FH-A（节号以本章为准）。
- 测试与验证：docs-check 绿 + 签名与 src interface 逐行对号（`grep` 对拍，drift 即红）。性能要求：无。兼容性/迁移影响：无。
- 完成标准：对号零漂移 + 本章 FH2 表“目标形态”引用节号可达。

### FH-C 死代码与双通道冻结（前置：FH-B；改 `docs/session/CONTRACT.md §6.6.2` + 可能删 `src/code888.session.index.pas` 零调用纯面；TUI 不动）

- 问题：G11。根因：纯切片先行调用未收敛；增量更新无生产调用。目标形态（三选一冻结，无第四态）：① 删除 `FtsTokenize/FtsScoreBM25Lite`（门测同步删，CONTRACT 删 K7 打分行，保留 `FtsCapHits/ShouldUseIndex/NeedsRebuild` 阈值件）；② 接线（`CollectSearchMatches` 改分词 + 打分排序，门测钉排序，性能门同步）；③ 书面保留（CONTRACT 写“死代码保留原因 + 调用方 + 解冻条件”+ 代码注释互链，沿 W3 S5 注记先例）。`SessionIndexFind` 与 `CollectSearchMatches` 同理二选一（删一或书面分工 + 互链注释）。保留结论必须含写路径：fork/新建会话后调 `SessionIndexUpdate`（落码 + 门测）或书面“读侧重建即够用”二选一。
- 整改方案：默认推荐 ③（硬化轮不动召回语义，风险最小）+ 写路径选“读侧重建即够用”（`SessionIndexList` 缺失/损坏自愈已覆盖，增量调用为可选优化）；选 ①/②需同步改门测 + bench + CONTRACT，工作量在验收内声明。无论选何种，`SessionMetaMatchesQuery` 为匹配唯一谓词（单源注释互链 `core/index/门面` 三处）。
- 涉及范围：`src/code888.session.index.pas` + `src/code888.session.core.pas`（注释互链 only，或删函数）+ `tests/session/test_session.lpr`（若删则删对应 4 用例并同步 CONTRACT）+ CONTRACT。API/架构调整：删公开函数为破坏性变更（需主版本注记；本仓单二进制，调用方仅门面，删即同步改测试引用，`diff --stat` 可审）。实现顺序：FH Wave 1。前置依赖：FH-B。
- 测试与验证：`make test-session`（以 Makefile 实际 target 为准，`test_session` 套件）全绿 + `check-modules` 绿。性能要求：无（删代码）或接线时加 101 会话排序 bench（见 FH-G）。兼容性/迁移影响：选 ① 删函数 → 外部脚本若直调编译红（本仓无外部调用方，门测即全量）；选 ② 排序变化 → 搜索结果顺序变化（文档落迁移一句）。
- 完成标准：三选一落字 + 对应门测绿 + `grep FtsTokenize` 去向唯一（删则零命中测试外；留则 CONTRACT 有保留节）。

### FH-D fork 执行显式化（前置：FH-C；主改 `src/code888.tui.session.nodemodal.pas:1104 ForkRun` + `src/code888.session.core.pas:2526 ForkPreview` 薄透出；TUI 文案 + 门测）

- 问题：G2 + O1。根因：布尔 + 裸 `except Exit` 无 Err 通道。目标形态：`ForkRun` 失败原因可区分（至少三态：分支点非法 / 读盘·白名单拒绝 / 新会话落盘失败），经只读探针透出（`ForkLastError`，与 `GlobalSearchState.ErrMsg` 同形；reducer 外纯面）+ 可选 `out Err` 重载（只增不改，旧签名转发）；UI 落瞬态提示（复用既有 `GlobalSearchFail` 文案通道或 fork 专用提示，二选一），不抛穿键路；`ForkPreview` 的 `Err` 字面与 `ForkSessionEx` 抛错字面前缀一致（`not found/rejects kind/no events` 三前缀门测钉）；`AEffects` 空数组腿语义冻结（fork 已建但 False，调用方必须传 ≥1 长数组，门测钉）。
- 整改方案：nodemodal 加 `ForkLastError: string` 只读探针；`ForkRun` 四失败点（下标越界/空 id/预览失败/`ForkSessionEx` 抛错）分别记因后 `Exit(False)`；`except` 由裸吞改为分类记因（`ESessionError` 系记原文，含 `ESessionCorrupt` 行号；`ECore/ENextPasError` 记原文；foreign 记类名不重抛——键路永不抛）；调用方（FH-D2 接线后的动作分支）失败即发射瞬态提示 effect（既有效果通道则用，无则记 Err 由渲染读探针，二选一落码时定，验收含 UI 可见门测）。
- 涉及范围：`src/code888.tui.session.nodemodal.pas`（`ForkRun` + 探针 + `RebuildForkCands` 空态注释）+ `src/code888.tui.session.keyroute.pas`（FH-D2 接线分支接 Err）+ `tests/tui/test_session.lpr`（新 4 用例：三失败腿 + `AEffects` 空数组腿）+ tui CONTRACT §26（Err 语义一句）。API/架构调整：加只读探针 + 可选 `out Err` 重载（只增不改；旧签名转发）。实现顺序：FH Wave 2 首刀。前置依赖：FH-C（CONTRACT 节号冻结后）。
- 测试与验证：新 `TestFForkErrorSurfaced`（未知点/坏 kind/落盘失败三腿各一断言 Err 非空 + 会话未切换）+ `AEffects` 空数组腿（fork 已建 + False + Err 非空）+ 既有 `TestFForkPickerFlow` 零回归。性能要求：零额外 IO（Err 纯内存）。兼容性/迁移影响：失败由静默留原会话变为有提示（行为变好，文档落一句）。
- 完成标准：四腿全绿 + 旧调用点零改动编译绿。

### FH-D2 fork/cross-diff 生产接线（前置：FH-D；主改 `src/code888.tui.session.nodemodal.pas` 动作装配 + `src/code888.tui.session.keyroute.pas` 键路 + `src/code888.tui.session.pas` 分发；TUI-only）

- 问题：G13。根因：Wave 4a/4c 纯面未接用户可达通道（`keyroute` 无 fork 分支；模态动作栏见 `tui.app.pas:213 kModalActDiff` 会话内对比入口，但无 fork/cross-diff 动作）。目标形态（二选一，无第三态）：① 接线——fork picker 与 cross-diff picker 进对话模态动作栏（复用 S44 picker→result 两段式，不新开模态；键位复用模态既有 ↑↓/Enter/Esc，不得与 S39 Alt+↑↓/S43 搜索键冲突，冲突即改键 + 门测）；cross-diff 复用 S44 result 视图（`=/-/+` 行 + 统计行 + 无差异空态），数据源换跨会话比较（`RebuildCrossDiff`）；② 书面 defer——模态动作栏不展示 fork/cross-diff 入口 + CONTRACT 落“纯面已备、入口后移”一句 + 门测 `RebuildForkCands/RebuildCrossDiff` 保持直调覆盖。推荐 ①（opencode `DialogForkFromTimeline` 倒序 + 预览范式已借，picker 信息架构现成）。
- 修订（2026-10-05，验收裁决改选 ①）：defer-② 已被验收驳回——纯面无用户可达通道即 G13 未闭环。改选 ①，做全接线。动作栏重排（会话级动作前置、上下文门控尾部化）：`copy0/export1/search2/fold3/close4/fork5/xdiff6/locate7/diff8`（`kModalActJumpFail 5→7`、`kModalActDiff 6→8` 按名引用零语义漂移；`CODE888_TUI_MODAL_ACT_COUNT 7→9`）；尾部隐藏规则不变（无失败藏 diff、单根藏 locate），值域 7/6/5→9/8/7，fork/xdiff 恒可见（下限 7 = copy..xdiff）。键路：`session.input` 增 fork/X 子模态独占分支（`mkoFork*/mkoX*`，↑↓/Enter/Esc 与 S44 同形；空 picker Enter 静默 no-op 与 S44 `no targets` 同形）；`keyroute` 线程 AHome 进 `KeyNodeModal`（私有单调用方），Enter-fork 经 `ForkRunAtSel`（成功 `efResumeSession`，失败 `efStatusNote` 载 `ForkLastError`，FH-D 通道用户可见），Enter-cross 经 `CrossBuildAtSel`（`RebuildCrossDiff` → X 结果视图）；cross 候选经门面 `ListSessionsRecent`（12 帽复用 `CODE888_TUI_PICKER_RECENT_MAX`，与 S24 会话 picker 同口径，排除自身与隐藏会话，与 FH-E 隐藏永不命中一致）。`tests/tui/pty/fork-picker-open.yaml` + `cross-diff-open.yaml` 换真驱动：tmux harness 无发键路径（`run-pty-scenes.sh` 全文无 send-keys），真驱动 = `command` 跑真探针二进制（`layout_rect_probe` 先例）——新增 `tests/tui/fork_picker_probe.lpr`（fixture 落盘 + `TuiSession` 真键路开 picker/Enter/断言 + 打印证明行），yaml 断言证明行，快照同步重录。
- 整改方案：nodemodal 加 picker 装配（fork 候选 → `ForkRun` → `efResumeSession`；cross-diff 候选（异会话 id，经门面 `ListSessionsRecent` 取）→ `RebuildCrossDiff` → result）；失败腿走 FH-D 的 Err 通道（瞬态提示）；`tests/tui/pty/fork-picker-open.yaml` + `cross-diff-open.yaml` 二选一：换真驱动（发键开模态进 picker 断行文案）或文件头标注 `stub: true` 诚实化（`check-tui-snapshots.sh` 若校验 stub 则同步）。
- 涉及范围：上列三 src + `src/code888.tui.app.pas`（动作常量重排 + 模态态 6 字段 + reducer 分支）+ `src/code888.tui.session.{input,state,export,view.modal,view.seam}` + `src/code888.version.pas`（动作数 7→9）+ `tests/tui/test_session.lpr`（键路 2 用例：进 picker + 选 fork 跳新会话/no-op；既有 7/6/5 值域与 locate@5/diff@6 索引断言随重排更新 + `diff` 子串断言精确化）+ `tests/version/test_version.lpr`（动作数 7→9）+ `tests/tui/fork_picker_probe.lpr`（新）+ PTY 二 yaml（真驱动）+ 快照二 txt（重录）+ tui CONTRACT §26（入口键位一句）+ TREE §3.2（动作栏新序）。API/架构调整：只增模态动作/键分支；`ForkRun/RebuildCrossDiff` 签名不动（FH-D 的重载除外）；`SessionViewModalRender` 签名不动（fork/cross 瞬态进 `TSessionModalCache` 新增字段）。实现顺序：FH Wave 2 次刀（与 FH-D 同文件串行）。前置依赖：FH-D（Err 通道先定）。
- 测试与验证：新 2 用例绿 + `TestFForkPickerFlow/TestFCrossDiffFlow` 零回归 + PTY 二选一有结论。性能要求：picker 候选构建 O（消息数），与 `RebuildDiffCandidates` 同阶（S44 既有量级，不另立 bench）。兼容性/迁移影响：新增键/动作（文档落键位；旧键不动）。
- 完成标准：选 ① 则真机按键可达 fork 跳会话 + cross-diff 出 result（门测 + PTY 至少一绿）；选 ② 则 defer 落字 + 入口零残留（grep 动作栏无死入口）。① 落地标准：`TuiSession` 真键路（`ApplyMsg(TuiMsgModalAction)` → `ApplyEvent(↑↓/Enter/Esc)`）fork 跳新会话（`efResumeSession` 载新 id）+ 失败 `efStatusNote` 载因 + cross 出结果行（门测绿）+ PTY 双 yaml 真二进制 PASS + 快照同步。

### FH-E 搜索诚实化（前置：FH-D；主改 `src/code888.session.pas:426 CollectSearchMatches` + `src/code888.tui.session.nodemodal.pas:670 Fallback + 734 Run` + 门测 + 文案/CONTRACT）

- 问题：G3/G4 + O2。根因：阈值早退无边界门；三面折叠各写。目标形态：① 边界钉：99 → 空（回退）/ 100 → 索引 / 101 → 索引 + 50 帽三门测（真路径建 N 会话，复用 `TestFPredicateHiddenAndCap` 夹具形）；② 隐藏会话永不命中（索引与回退双面各一断言）；③ 空查询/空白查询零 IO 空结果（已有早退，补门测）；④ 折叠对照表落 session CONTRACT（meta/回退/树内三行：函数 + 码位口径 + ß/NFD/CJK 例），meta 与回退至少统一到“同 `LowerCase(Trim)+Pos`”并互链注释，树内差异书面（全文 vs 标题 + Unicode 级差异）；⑤ 文案二选一冻结：计数行区分“`N 个会话命中` vs `本会话 N 处`”（实现改 `PhaseText` 分支）或文档落“<100 为本会话搜索”一句（零代码）。推荐后者（零风险），选前者需同步改 4 旧用例断言。
- 整改方案：门测优先（先红后绿）；实现只动注释/文案/门测，不动阈值 100/帽 50 数值（改数值另立项）。`GlobalSearchRun` 空查询分支保持 `GlobalSearchInit` 复位语义（既有 `734` 不动）。
- 涉及范围：`src/code888.session.pas`（注释互链 only）+ `src/code888.tui.session.nodemodal.pas`（文案二选一 + 注释）+ `tests/session/test_session.lpr`（+4）+ `tests/tui/test_session.lpr`（+3）+ `docs/session/CONTRACT.md §6.6.2` + `docs/tui/CONTRACT.md §26`。API/架构调整：无（数值冻结）。实现顺序：FH Wave 3（与 FH-F 并行，不同文件）。前置依赖：FH-D。
- 测试与验证：新 7 用例全绿 + 旧搜索 20+ 用例零回归。性能要求：101 会话建夹具门测耗时留痕（`time` 行进用例注释；超 10s 则拆小夹具 + 大量走 FH-G bench）。兼容性/迁移影响：文案若改则截图/快照门测同步（`check-tui-snapshots` 若有搜索快照则重录）。
- 完成标准：7 新绿 + 对照表落字 + 文案二选一有结论（无第三态）。

### FH-F edge 语义钉（前置：FH-D；主改 session.export + tui.tree + sessiontree + nodemodal CrossDiff；与 FH-E 并行）

- 问题：G6/G7/G9/G12。根因：降级/装配/徽标只有注释；扫描愈合语义与 Load 分叉。目标形态：
  ① LCS 互锁：1e6 阈值常量同源注释互链（`tui.tree` ↔ `session.export` 双向引用行号），双实现一致性门（同输入 `[a,x,b]/[a,y,b]` 同统计同首尾序）+ 大向量精确小例（200 行错位 1，复用 bench 夹具形断统计）；
  ② 跨 diff：自比工具面全零 + 文本面全 keep（`Dropped+Added=0` 画无差异空态，见 CONTRACT）+ 缺席对端 `False + Err + 零半输出`（已有 `TestFSessionDiff` 缺席腿，补 TUI `RebuildCrossDiff` 缺席/空串/空树三腿）+ 空会话对非空（空面全删/全增，方向门测钉）；
  ③ 徽标：环（A parent B + B parent A）/ 断链（parent 指不存在 id）/ 隐藏父 / 深链 4 代（封顶仍 ⑂⑂）四门测 + 深度语义落 `SESSION-TREE`（或 tui CONTRACT，二选一）；
  ④ torn-tail 二选一（G12）：扫描侧愈合（尾行截断形 + 空白行尾豁免即 Keep 前缀 + 返愈合标记供 Preview 透出）或书面分歧（fork 严格语义：Load 愈合后 fork 重放同一文件仍 Corrupt 时，用户指引落 session CONTRACT 一句）。推荐愈合（与 Load 同口径，用户不困惑）；选书面则门测钉分歧行为（同文件 Load 绿 + Fork 红 + 指引文案可达）。
  ⑤ 并发 fork：同源并发双 fork 各得新 id + parent 同源 + 互不覆盖（串行双调门测；真并发不加锁，`WriteAtomic` per-session 新目录天然无冲突，语义落 session CONTRACT 一句）。
- 整改方案：纯门测 + 注释互链为主；实现仅允许加容量写保护/空守卫/愈合分支（不动 LCS 数学，不动封顶 2，不动白名单）。跨 diff 结构/文本双面统计口径落注释（“结果以内层文本面为准”已有，补“结构面计数用途”一句）。
- 涉及范围：`src/code888.session.export.pas:663,953` + `src/code888.tui.tree.pas:664,730` + `src/code888.tui.session.nodemodal.pas:1045` + `src/code888.tui.sessiontree.pas:474,484` + `src/code888.session.core.pas:2393`（仅 G12 愈合分支或注释）+ `tests/session/test_session.lpr`（+5：LCS 一致 + 大向量 + torn 双路径 + 并发双 fork + 空会话方向）+ `tests/tui/test_tree.lpr`（+2）+ `tests/tui/test_session.lpr`（+4：跨 diff 三腿 + 徽标两腿并一文件两用例）。API/架构调整：无（愈合标记若加则为 `TSessionScanResult` 加字段，只增不改）。实现顺序：FH Wave 3（与 FH-E 并行）。前置依赖：FH-D。
- 测试与验证：新 11 用例全绿；`TestDiffDegrade` 仍只挡爆炸（不改断言）。性能要求：大向量门测用 200 行级（与 bench 同形），2004 行级只留 bench（防门测变慢）。兼容性/迁移影响：愈合分支改变 fork 坏文件语义（崩溃半写由 Corrupt 变成功，文档落迁移一句；Load 侧已有愈合先例，非新语义）。
- 完成标准：11 新绿 + 阈值互链注释双向可达 + 徽标语义落字 + torn 二选一有结论（无第三态）。

### FH-G bench 与性能门（前置：FH-E/FH-F；主改 `benchmarks/tui/bench_tui.lpr` + `scripts/bench-check.sh` + `docs/tui/PERFORMANCE.md` 一节）

- 问题：G5/G8/G10。根因：只有四纯面保守上限。目标形态：
  ① fork 前缀 bench：`BenchFForkPrefix`（`ForkPreview` 全路径 10k 行级——含 `LoadSessionById` + 读盘 + 扫描装配；Preview 本身零写盘，落盘天然 excluded；不断言跨机 wall-clock，只挡 O(n²) 与分配爆炸）+ 阈值初值 50000µs 同四纯面口径（注释写“初值待 5 轮回写”）；
  ② 索引选路 bench：`BenchFIndexRoute99/101` 两行（计时内只跑 `CollectSearchMatches`；101 会话落盘夹具在 main 初始化段一次建成，沿 `MakeExportBenchFixture`（`bench_tui.lpr:745`）形，用独立 `GetTempDir` 子目录 + finalize 清理；若 harness 不容落盘夹具则降级为门测覆盖 + 书面）；
  ③ 跨 diff 大向量 bench：`BenchFCrossDiffLarge`（200 行错位，与 `BenchFSessionDiff` 同形，另加 2004 行降级腿只跑 `SessionDiffStrings`，不断言精确）；
  ④ 四纯面基线回写：5 轮 `bench-repeat.sh`（或等价）取优回写阈值（只收紧不放宽；共享机 load 高则标注 load + 推迟回写，见 R-series T10 分级先例）；
  ⑤ 搜索 loop 工单决议：U2 `ShouldOffload` 接搜索 vs 书面拒二选一（落 PERFORMANCE 一节：同步路径 + 键路 bench 数 + 结论；接则另立项，不在本刀落码）。
- 整改方案：bench 只加三过程 + 注册三行 + 阈值三行 + PERFORMANCE 一节；不改既有四阈值数值（回写除外）。重型 bench 与编译互斥（构建并发控制：一次一重型，`timeout 300`，输出落盘）。
- 涉及范围：`benchmarks/tui/bench_tui.lpr:480-530,754-775` + `scripts/bench-check.sh:124-130` + `scripts/gen-bench-thresholds.sh`（若有通道则走，否则手写阈值 + 注释）+ `docs/tui/PERFORMANCE.md`。API/架构调整：无。实现顺序：FH Wave 4。前置依赖：FH-E/FH-F（bench 夹具语义以 edge 结论为准）。
- 测试与验证：`make bench-check`（以 `NEXTPAS_CORE` 前缀）全绿；新三行各至少 1 轮 PASS；`gen-bench-thresholds --check` 若存在则绿。性能要求：阈值纪律（初值保守，5 轮后收紧；`bench-slow` 不进门）。
- 兼容性/迁移影响：无（bench + 阈值 + 文档）。
- 完成标准：新三行 PASS + PERFORMANCE 决议节落字（含 worker 接/拒结论，无第三态）。

### FH-H 总验收（前置：FH-A–FH-G；全仓只读验证 + 文档同步）

- 问题：全章落地确认。根因：不适用。目标形态：FH4 矩阵全绿；ROADMAP §8 补本章流水行；工作区可说明。
- 整改方案：按 FH5 口令按序执行，任一步红即停。涉及范围：验证 + 同步。API/架构调整：无。实现顺序：最后。前置依赖：FH-A–FH-G 全部完成标准达成。
- 测试与验证：本刀即验证。性能要求：bench 全绿（共享机高 load 则按构建并发控制排队重跑，不调阈值）。兼容性/迁移影响：本刀只验证。
- 完成标准：FH5 全绿 + 矩阵无红 + 工作区可说明（改动清单明确或已提交——提交需作者显式授权，本章不代提交；worktree/分支删除等待用户确认）。

## FH4 波次（依赖序；跨波串行；波内并行仅 Wave 3）

- FH Wave 0：FH-A → FH-B 串行（同 docs，但节号引用链 FH-A 先定）。
- FH Wave 1：FH-C 单刀（删函数与否影响后刀门测基线，先冻结）。
- FH Wave 2：FH-D → FH-D2 串行（同 `nodemodal/keyroute` 文件；Err 通道先定，接线随后）。
- FH Wave 3：FH-E ∥ FH-F（并行度 2；文件不交：session 门面/nodemodal 搜索面 vs export/tree/sessiontree/crossdiff/core 扫描面；同名门测文件串行落盘——`tests/session/test_session.lpr` 与 `tests/tui/test_session.lpr` 均以 FH-E 先合入、FH-F rebase 后追加，禁同行并发写）。
- FH Wave 4：FH-G 单刀（bench 语义以前三波结论为准）。
- FH Wave 5：FH-H 总验收。
- 跨模块说明（design-conventions §1.4 偏离记录）：用户目标显式跨 session + tui 两域；波内以文件锁串行落盘 + session 侧先合入、tui 侧 rebase；CONTRACT 节号以 FH-A/FH-B 冻结为准后才动码；core 零改动。

## FH5 覆盖矩阵（问题→任务→验收标准；无遗漏）

| 问题/机会 | 任务 | 验收标准 |
|-----------|------|----------|
| G1 悬空 | FH-A/B | docs-check 绿 + 四引用可达 + 签名对号零漂移 |
| G2 静默失败 | FH-D | 四腿 Err 门测绿 + UI 提示可见 |
| G3 命名误导 | FH-E | 99/100/101 + 隐藏 + 空查询 7 腿绿 + 文案冻结 |
| G4 三语义分裂 | FH-E | 对照表落字 + ß/NFD/CJK 双面门测绿 |
| G5 fork 无帽 | FH-G（bench）+ FH-F（正确性 + 并发） | 超大正确性绿 + fork bench PASS + 并发书面 |
| G6 LCS 双实现 | FH-F/G | 一致性绿 + 互链注释 + 大向量 bench PASS |
| G7 跨 diff 半写 | FH-F | 自比工具零 + 文本 keep 双腿绿 + 缺席/空/坏四腿绿 + 空态可达 |
| G8 同步 IO | FH-G | 键路 bench 数 + worker 接/拒决议（无第三态） |
| G9 徽标未钉 | FH-F | 环/断链/隐藏/深链四腿绿 + 语义落字 |
| G10 保守上限 | FH-G | 新三行 PASS + 四纯面 5 轮回写（或书面推迟 + load 注记） |
| G11 死代码/双通道/写路径 | FH-C | 三选一/二选一冻结 + 门测绿 + 去向唯一（含写路径结论） |
| G12 torn 分叉 | FH-F | 愈合/书面二选一有结论 + 双路径门测绿 |
| G13 生产不可达 | FH-D2 | 接线/书面二选一有结论 + 键路门测/PTY 至少一绿或 defer 落字 |
| O1 独有面锁死 | FH-D/F/G + FH-D2 | 同 G2/G6/G7/G13（不扩功能） |
| O2 零依赖自愈 | FH-C | 随 FH-C 去留结论（保留则 Update 调用 + 门测；删除则关闭） |

## FH6 最终验收流程（严格可执行；`NEXTPAS_CORE` 前缀必填，裸 make 必红）

```sh
NEXTPAS_CORE=<pin-rev-core> make docs-check
NEXTPAS_CORE=<pin-rev-core> make check-modules
NEXTPAS_CORE=<pin-rev-core> make test-session test-tui
NEXTPAS_CORE=<pin-rev-core> make bench-check
NEXTPAS_CORE=<pin-rev-core> make test-full
git status --short && git branch -vv && git worktree list
```

> `<pin-rev-core>` = `NEXTPAS_CORE.pin` 内 `rev=<全哈希>` 对应 core 检出路径（pin 头注禁分支名/缩写；裸 `make` 必红于 `check-core` 门）。R-series 章用 `NEXTPAS_CORE=/home/dtamade/projects/nextPas/core` 为当时 rev 的检出路径；本章执行时以 pin 内现行 rev 为准，不硬编码旧路径。

每步记录通过/失败/跳过数；任一步红即停并回写 FH5 对应行（格式：门测命令 + 通过数 + 日期）；全绿后同步 ROADMAP §8 与本章状态，作者显式授权后提交（`feat(session): …` / `feat(tui): …` 按主改模块分开）。`test-full` 为扩大范围回归（日常增量验 session/tui 两域即可，见验证闭环）。重型构建同一时刻只跑一个（构建并发控制），bench 与编译互斥，`timeout 300`，输出落盘。

## 附录 FH-A 三仓锚点（路径:行，引用不搬运）

- codex：`codex-rs/core/src/turn_diff_tracker.rs:1-60`（文件 unified + `DIFF_TIMEOUT=100ms` 粗退；无会话 fork/工具序列对比）；`codex-rs/tui/src/session_resume.rs:1`（resume-or-fork cwd 提示动作，无真 fork）。
- opencode：`packages/tui/src/component/dialog-session-list.tsx`（会话列表 dialog + rename/move；无 fork/diff；搜索为列表过滤）。
- grok-build：`crates/codegen/xai-grok-session-search/src/fts.rs:1-100`（SQLite FTS5 + triggers + content_hash + 租约 + recovery）；`crates/codegen/xai-grok-pager-minimal/src/overlay.rs:1-60`（prompt-anchored 下拉视口）；`views/file_search/dropdown.rs:MAX_VISIBLE_ROWS=6`（与 `GlobalSearchVisibleRows` 同源）。
- core 现货（不改，仅消费）：`nextpas.core.fs.WriteAtomic`（fork/索引原子发布）+ `nextpas.core.text.unicode.UTF8ToLower`（S43 折叠）+ `nextpas.core.json`（meta/index 编解码）；本章 pin 沿 `NEXTPAS_CORE.pin`，不另 pin。
- codex 增补（子代理亲读实证）：`thread-store/src/types.rs:205 ForkBoundary{Latest,ThroughTurn,BeforeTurn}` + `local/paginated_fork.rs:15 prepare()`（reserve→persist→lineage→materialize→history_base 双坐标 ordinal+byte_offset，取消安全）+ `local/revert_thread.rs:19`（新不可变 rollout + `forked_from_ordinal_exclusive` 只缩不涨，revert 与 fork 共用 `history_base_at_boundary`）+ `core/src/thread_manager.rs:1062/1434/1468/1489`（`Copied/Referenced` 双模式 + `source_reservation` 防删）；搜索 `thread-store/src/local/search_threads.rs:38`（rg 先筛 + `scan_page_size=page*8 clamp 256..2048` 分页归并）+ `rollout/src/search.rs:40`（`rg -l --fixed-strings --ignore-case` 优先，缺失回退扫描；无 FTS，每次全量）+ `file-search/src/lib.rs:135 SessionReporter{on_update/on_complete}` 去抖快照 + `update_query` 廉价；UI `tui/src/resume_picker.rs:368/487`（后端过滤 + typed-search + 懒 transcript 预览）+ `slash_command.rs:35,103 /fork` + `history.rs` 有界加载 + `rollout_history.rs:81 forked_from_id/248 fork_parent_title` 血缘标题；双根 cross-diff 与 fork 徽标 **[不存在]**。
- opencode 增补（子代理亲读实证）：`session.ts:691 fork`（物理复制：`structuredClone(metadata)+getForkedTitle ' (fork #N)'` + `msgs.slice` + `MessageID/PartID ascending()` 重发 + `idMap` 重映射）+ `:162 getForkedTitle`；`revert.ts:38`（`snap.track/restore/revert` + `rev.diff: string` + `summary.computeDiff` + `session_diff` 事件）+ `session-ui/session-diff.ts:31 resolveFileDiff/40 normalize/50 text()`（整文件 unified→`isPartial=false`，普通 patch→true；8 用例）+ `tui/util/revert-diff.ts:3`（每文件 additions/deletions，badge 数据源雏形）；`dialog-fork-from-timeline.tsx:12`（首项 Full session + user 消息倒序 + 全文 + 时间 footer + onMove 预览 + 选中即 fork + prompt 重建——fork picker 现成范式）；搜索 `grep.ts:60 ripgrep.grep(limit:100)` + `glob.ts:50` 同帽 + `use-filtered-list.tsx:25`（fuzzysort + remeda + createResource 异步过滤）；全局会话 FTS 索引与双根 cross-diff **[不存在]**。
- grok-build 增补（子代理亲读实证）：`xai-grok-session-search/{fts.rs:47 SessionDoc(session_id/cwd/updated_at/title/content拼接/blake3 content_hash) + fts.rs:59 SessionSearchRow(score/matched_fields/snippet) + fts.rs:28 meta(bootstrap_claimed_at/last_bootstrap_at/schema_version=4) + session_docs_fts FTS5(cwd仅过滤不分词)+triggers同步 + manager.rs:82 SearchIndexJob/Enqueue + :32 SEARCH_INDEX_DEBOUNCE_MS=500 + per-root单线程 + BootstrapAll跨进程租约单飞 + doc.rs:29 upsert_unless_unchanged(hash等跳写) + recovery.rs 检疫重建}`；`xai-grok-memory/search.rs:172 hybrid_search`（candidate=3× + FTS/vector融合 + temporal_decay + 向量缺失降级纯FTS）；`xai-grok-foreign-sessions/lib.rs:97`（元数据只读 + WAL门控 + NFS fail-soft + 30天/50条裁剪）；`xai-grok-pager-diff/lib.rs:13 DiffLine/DiffHunk + :22 MAX_CONTEXT=3 + :25 WHOLE_FILE_DIFF_TIMEOUT=500ms`；`xai-fast-worktree/api.rs:185 WorktreeBuilder`（物理复制参照）；会话 fork（history_base 语义）**[不存在]**。

## 附录 FH-B 审查记录（3 轮 + 并发优化，落盘前后均执行，受影响部分已修复）

- 第 1 轮完整性审查（Plan vs 上一阶段差距清单 + 全仓 grep 实证）：查出 2 个新差距已补 G12（torn-tail 语义分叉：`core.pas:1995` Load 愈合 vs `:2393` 扫描无愈合）/ G13（fork/cross-diff 生产不可达：`RebuildForkCands/ForkRun/RebuildCrossDiff` 零生产调用 + PTY 二 yaml 为 stub）；O2 归属由 FH-E/FH-F 改为 FH-C（去留结论决定一致性门有无）；G5 并发 fork 由 FH-G 书面补为 FH-F 串行双调门测 + CONTRACT 一句；FH-A 由“改四处引用行”收敛为“复核可达、缺失才改字”（用户规则：一事一主源，禁日期后缀新文档——引申：禁无必要 churn 既有文档行）。
- 第 2 轮一致性审查：FH-E/FH-F 同改 `tests/tui/test_session.lpr` 与 `tests/session/test_session.lpr` 的并行冲突 → 波内文件锁（FH-E 先合入，FH-F rebase）；跨 session+tui 两域偏离 design-conventions §1.4 已在 FH4 落偏离记录（用户目标显式跨域 + 文件锁 + CONTRACT 先行 + core 零改动）；FH1 跨 diff “加输入帽”与“不改 1e6 阈值”矛盾 → 改为空态门测 + 阈值互链（帽的语义由 FH-F 容量写保护/空守卫覆盖，不另加帽）；FH1 `FtsTokenize/Score` 去留“见 FH3”悬空 → 改为 FH-C 三选一结论互链；过度设计压除：真指针 fork/冷压缩/内容索引/mmap/分页/分支计数/链可视化/阈值改值/50ms 改值/大小帽落码/worker 硬接入均拒。
- 第 3 轮可执行性审查：`make test-session` target 实存（`Makefile:107`）+ `test-tui`（`:184`）+ `bench-check`（`:398`）+ `test-full`（`:309`）全有；`ESessionOpFailed/ESessionCorrupt` 经 `session.pure:35` `ESessionError(ECore)` 继承链可用（FH-D 分类记因合法）；`ForkRun` 无生产调用方（仅门测直调）→ FH-D 的“旧调用点零改动”改为“门测直调签名兼容”+ 新增 FH-D2 接线任务；`gen-bench-thresholds.sh` 只有建议阈值通道（无 `--check`）→ FH-G 改为“若有通道则走，否则手写 + 注释”；`SessionExport.markdown-10k` 既有阈值行存在但与 F 无关（FH-G 不复用该行，另起三行）；101 会话门测 `<5s` 无实测依据 → 改为耗时留痕 + 超 10s 拆分；FH6 硬编码旧 core 路径 → 改为 pin-rev 占位 + 说明。
- 并发优化：仅 FH Wave 3（FH-E ∥ FH-F，`session.pas`/搜索面 vs export/tree/sessiontree/扫描面文件不交，同名门测文件串行落盘）并行，并发度 2，读多写少，写任务窄并发；Wave 0/1/2/4/5 全串行（Wave 2 内 FH-D → FH-D2 同文件串行）。主仓直写需确认；本章 core 零改动，无 worktree 开销。

本章为 F-series 生产硬化最终版本，无已知遗漏、冲突或无法执行项，可直接按波执行。

# M14-L6 工具管控第二程整改 Plan（E-series · 2026-10-05 · 现行单源追加章）

> 当前目标：M14-L6 工具管控第二程——CPU 独立配额 + `exec_mem × 并发 ≤ RAM60%` 乘法准入收口 + 输出 64KiB 联动收口 + 引擎 OOM 分数调低 + sandbox 默认收口，含经隔离 worktree 的 core 反哺。锚 `docs/plans/codeServer888.md` §5b / §6b / §12-L6。
> 范围限定：本仓只碰 `tools / runtime / config / cli-doctor`（cli-doctor = `cli.support` schema + doctor 行 + `cli.serverops` limits 启动门 + `cli.analyze` 展示 + `cli.pas --sandbox` 执行身份旗标及其 help/completion 同步（沿刀 7 先例，执行上下文身份面），其余 cli 不动；`server / workspace / tui / provider / session / hooks` 零改动）。core 改动另开 core-worktree（AGENTS.md #7），本章只定反哺规格与 pin 回收条件。
> 纪律：一次一波，跨波串行，波内独立文件可并行（写任务窄并发 ≤2）。CONTRACT 先行。测试只认 `nextpas.core.test`，基准只认 `nextpas.core.bench`。关键设计三仓对照见 §E2，实现不 `uses` 对照仓。

## E0. 基线事实（2026-10-05 实测，本章证据底座）

- pin：`NEXTPAS_CORE.pin rev 1e22f5e49f2167215100021f2a2047526e03bb6e date 2026-10-04`（memcap backport + OOM 仅信号死亡修正 + group-means-group，含 `ShutdownTimeout` 基线）。
- 第一程已落地：`tools.exec_mem_limit_mb` 0→512 缺省、显式 64..8192、`tools.exec_cpu_limit_s` 0→60 缺省、显式 5..3600（`src/code888.config.pas:337-360` 纯面单源；`cli.support` schema Min0 放行哨兵，下界由纯面 + daemon 门 + pre-spawn 拒执行）；`ExecRun` 双路径恒 `NewProcessGroup(True)` + `MemoryLimitBytes` + `MaxOutput=min(64MiB,memCap)`（`src/code888.tools.exec.pas:201-228`）；`SchedExecAdmit` O(1) 纯判定 + turn 主路 / subagent 嵌套路双接线非阻塞占位（`src/code888.runtime.sched.pas:136-156,407-453`；`runtime.turn.pas:670-710`；`runtime.subagent.pas:1165-1201`）；OOM 具名 `out of memory (limit NMB)` + `IsOomToolError` + `oom_killed` hook 双路（`tools.errors.pas:28,85-88`）；doctor 第 6 行生效值 + `kernel=rlimit/policy-only` 内存态后缀（`cli.support.pas:370-423`）。
- 冻结语义：CPU 帽 = turn 级超时上限 `min()`（`ExecTimeoutCpuMin`，`tools.exec.pas:62-65,230-237`；`runtime.env.pas:369-371` 同语义；独立配额书面 defer，core 不预留死字段）；下游 `TruncateToolResult` 64KiB / 2000 行不变（两层关系：64MiB 进程侧防爆内存 → 64KiB 模型面）；sandbox 缺省 `none`（`runtime.config.pas:215-220` 文件层视图，未知 fail-closed 走 `sbpOff`）。
- 工作区基线：本 worktree 开工时改动清单以 `git status --porcelain` 为准（本章只写 `docs/remediation.md`，产品代码零改动）。
- 不确定项（标 `[未验证]`，不得当事实）：`SchedExecRamBytes` 热路径成本（每准入一次调 core `os.procinfo`，是否缓存未亲读 core 实现）；core macOS `RLIMIT_AS` 实测有效性（以 core 门面为准）；高负载下 reconnect timing 命中率（沿用 L5 结论）；core 新 CPU/OOM 门面名（以 core worktree 内 `core/AGENTS.md` + `core/docs/design-conventions.md` 落定为准，本章只定规格不预设单元名）。

## E1. 反思：差距—根因—目标（全部有行级证据）

| # | 问题 | 根因 | 目标形态 |
|---|---|---|---|
| G1 | CPU 独立配额缺失：全仓 `RLIMIT_CPU/CpuQuota/cpu.max/cgroup/oom_score` 零命中（仅 `ExecCpuLimitS` 秒数帽 37 行，全部走向超时 `min()`）；`ICommand` 只有 `MemoryLimitBytes` 落点，无 CPU 对应面 | 第一程冻结 `CPU 帽 = 超时 min()` 为 wall-time 合并，高 CPU 低 wall-time 进程不受限；core 无配额面（书面 defer） | 新增独立 CPU 带宽配额：config 新键（0=关，显式界内才布防）→ `ExecRun` 传参 → core 内核强制（Linux cgroup `cpu.max` 主路径，Windows Job CPU rate；拒 `RLIMIT_CPU` 信号语义）；doctor 显隐生效值 + `kernel=cpu` 后缀 |
| G2 | 乘法准入用原值不用有效值：turn / subagent 传 `ExecSnap.ExecMemLimitMb` 原值（未配 0）进 `SchedExecAdmit`，0 走守旧计数帽（`sched.pas:424-437`），而 `ToolExec` 内 `Resolve` 0→512 有效（`exec.pas:399-410,471-474`）；小 RAM 容器未配时 4 并发按 0 预算放行，实际 4×512MB 超预算；OOM hook 用原值（`turn.pas:733-739` `LOomMb := ExecSnap...`，未配报 0MB）与 ToolExec 有效 512MB 不一致；拒因缺 R/Q 快照（`sched.pas:439-453` 只报 `(running+1)xNMB`） | 窄片尾部 0=未配语义（`tools.base.pas:130-139` 布局冻结）与准入纯面 0=不限语义混用；调用点直接透传原值，未经 `Resolve` 有效化 | 准入与上报统一用有效 MB（0→512）：新增 `SchedExecEffectiveMb` 单源（委托 `ExecMemMbResolve`，依赖登记以 `check-modules` 绿为准）；拒因携带 `running/queued/ram/budget` 快照；hook Mb 取有效值 |
| G3 | OOM 上报顺序两路不一致：turn 先 `Truncate` 后 hook（`turn.pas:730-739`），subagent 先 hook 后 `Truncate`；现因 `trbError` 不截断而安全，顺序仍应统一（先判定 OOM 再截断，避免 marker 污染 `IsOomToolError` 包含判定） | 两路各写一遍上报样板（~10 行），无共享 helper | 抽取 `ReportOomIfNeeded` 单源（判定 → hook → 截断统一序；Mb 用有效值）；两路同调 |
| G4 | 引擎 OOM 分数零落点：`src/` 零命中 `oom_score/score_adj`；`codeServer888 §6b:132` + §11 风险表仍为反哺候选 | 引擎自保与子进程可杀性无分级，整机承压时引擎与子进程同等被杀 | core 新增 OOM 分数面（引擎调低、子进程调高；Linux `/proc/.../oom_score_adj` 主路径，其余平台 `supported=False` 走裁决层）；runtime 启动链调用引擎侧一次，spawn 链子进程侧由 core 内核落实 |
| G5 | sandbox 默认未收口：缺省 `none` 零隔离，与 §6b 默认禁网 / 私有 `/tmp` / 仅逻辑根可写未对齐；CLI `--sandbox` 仅 `none\|bwrap`（`cli.pas:371-383`）与 config 五档（`cli.support.pas:101-116`）脱节；`off` 与 `none` 双名并存，展示层 `bwrap→workspace` 映射易误读；`sandbox_writable` 无长度 / 越界帽文档 | 初期缺省 none 零冲击（`os-sandbox-draft.md:64`）延续至今；收口需兼顾无 bwrap 宿主兼容 | 机会性收紧：未配 + bwrap 可用 → 有效 `workspace`；未配 + bwrap 缺席 → `none` + doctor 警示（行为兼容 bwrap-less 宿主）；CLI 旗扩展五档；`off/none` 展示统一；doctor 显隐有效档 + 可用性 |
| G6 | 重复样板四处：CPU `min()` 三处（`ExecTimeoutCpuMin` 纯面 vs `ToolExec:472` 调用 vs `env.pas:369-371` 胖门预钳制含 `5..3600` 内联）；范围拒绝文面三处（`ToolExec:401-408` vs `serverops:129-141` vs `support:398-447` 各写 `want 64..8192MB / 5..3600s`）；RAM 准入样板两处各 ~30 行（快照 → 判定 → 拒因 → `TryEnter` → `finally Leave`）；`tools.memory.pas` 占 `memory` 名却与 `exec_mem` 无关（K6.2 记忆闭环，易误读） | 单源抽取滞后；命名占用未声明 | 抽取 `ApplyCpuTimeoutCap` + `ExecLimitDeniedReason` + `WithExecSlot` 模板三单源；`tools.memory.pas` 头注首行声明非执行内存帽（不改名，防大面积引用 churn） |
| G7 | `validate.pas` 无数值门：`0=缺省` 与界外拒绝区分全靠调用方记得调 `Resolve`；schema Min0 放行哨兵，下界只在纯面 + 双门 | 校验分层（schema 形状 vs 纯面数值）未在文档钉死调用义务 | 文档钉死：schema 只保形状（含 0 哨兵合法），数值门以 `Resolve*` 为单源 + ToolExec pre-spawn + daemon 门双执行；`validate.pas` 头注声明不做数值门（防后人误补第二套阈值） |
| G8 | 可观测缺口：doctor 只有 mem/cpu eff + 内存 `kernel=` 后缀，无 CPU 内核态、无 RAM 总量 / 预算、无 sandbox 有效 + 可用性、无 shed R/Q 快照 | 第一程只做内存内核态（T5），CPU / RAM / sandbox 有效展示滞后 | doctor 第 6 行扩展：`ram=` 总量 + `budget=`（RAM×60%）+ `sandbox=` 有效 + `bwrap=` 可用性 + `kernel=cpu` 后缀（core 到达前恒 `policy-only`）；shed 拒因已在 G2 携带快照 |
| G9 | policy-only 宿主 OOM 永不触发：无内核杀则 `OutOfMemory` 恒假，`oom_killed` hook 永不 fire，静默无观测 | 结构使然（S0 仅信号死亡置位正确），缺显式声明 | 文档声明 + doctor `kernel=policy-only` 即明示此语义；门测钉住 policy-only 下 OOM 恒假（防后人误判 hook 缺陷） |
| G10 | RAM 活读热路径成本未钉数：每准入一次调 `ProcessContainerMemLimitBytes`，高并发 exec 下重复读容器限 `[未验证]` | 性能门缺失（`SchedExecAdmit` O(1) 已证，RAM 源成本未证） | 门测 + bench 钉数：准入纯判定保持 O(1)；RAM 源调用次数断言（每准入 ≤1 次）；`bench_sched` 增 `sched.ExecAdmit` 行（阈值文件零改动，超限即红） |
| O1 | CPU 配额超越机会：codex 仅 10s 默认 + 50ms 取消 grace + 进程组杀（`codex-rs/core/src/exec.rs:63,71,1035-1067`），无 CPU quota；opencode 仅 2min 默认 + 2000 行 / 50KB 截断 + 全量落文件（`shell.ts:347`；`truncate.ts:14-15`），无 CPU / 内存 quota；grok 仅 profiles + `bwrap_reexec` + Landlock/Seatbelt `enforce`（`profiles.rs:1,70-106`；`lib.rs:13,22`），无 CPU quota | 三家均无独立 CPU 配额 | 本仓独立 CPU 带宽配额即超越三家（cgroup 主路径 + Windows Job，双平台 `supported` 判定沿内存面先例） |
| O2 | 乘法准入已超越：三家均无 `mem × 并发 ≤ RAM` 准入（rg 零命中） | 本仓 `(running+1)×mem ≤ RAM×60%` 除法形已领先 | 第二程补有效值 + 快照即最佳形态，无需改预算公式（60% 冻结） |
| O3 | 输出两层已对齐：codex 聚合全量 + live 流封顶 + `retained_bytes_cap` + 2s `io_drain`（`exec.rs:79-94,275-283`）；opencode 可配 `tool_output` + 落文件回托（`truncate.ts:41-81,130-138`）；grok host-seeded `mcp_max_output_bytes`（`mcp_truncate.rs:49-76`） | 本仓 64MiB 进程侧 + 64KiB 模型面 + `min()` 联动已取三家之长 | 冻结双值 + 统一 OOM 前截断序即最佳形态；fetch 分流与 truncate 分流保持各司其职，书面 defer 合并（防过度统一） |
| O4 | sandbox fail-closed 已领先：grok 解析失败落 off 为 fail-open（`os-sandbox-draft.md:16,29` 否决项）；codex bundled bwrap + 系统回退 + 缺席 skip；opencode 无 OS 沙箱 | 本仓 bwrap 缺席 fail-closed 正确 | 默认收口到 `workspace`（可用时）即全面超越；Landlock / grace 列队尾，不在本程 |

优先级：P0 = G2（正确性：小 RAM 未配多占 + OOM 0MB）→ G3（顺序统一）→ G1/G4 core-worktree 早开（长 lead，先立规格）；P1 = G5（默认收口）→ G6（去重）→ G8（可观测）；P2 = G7/G9/G10（文档钉死 + 钉数）。O1–O4 随对应 G 落地兑现。
架构根本判断：五平面 + 依赖朝内 + core-only + `events.jsonl` 真源 + 固定 worker 池实测成立，与三仓择优一致，无根本性路线错误，不替换架构。

## E2. 三仓对照择优（引用不搬运；拒绝写理由）

| 维度 | codex | opencode | grok-build | code888 选择 |
|---|---|---|---|---|
| CPU 配额 | N/A（仅 wall 超时 10s + 取消 grace 50ms + 进程组终止后杀；`exec.rs:63,71,1045-1067`；无 `CpuQuota/cpu.max/RLIMIT_CPU`） | N/A（仅 wall 超时 2min 默认可配 + per-call `timeout`；`shell.ts:347,618`；无 CPU quota） | N/A（`process_resources.rs:38` 仅采样 CPU，无配额；sandbox 无 CPU 面） | 自创超越：独立 CPU 带宽配额（cgroup `cpu.max` 主路径 + Windows Job CPU rate；拒 `RLIMIT_CPU`：SIGXCPU 信号语义难恢复，且 macOS 有效性未验证；core worktree 落定，0=关保持兼容） |
| 内存 × 并发 | N/A（无 mem 帽，无乘法准入） | N/A（无 mem 帽） | N/A（无 mem × 并发准入） | 保持自有 `(running+1)×mem ≤ RAM×60%` 除法形（60% 冻结）；第二程只补有效值 + 快照，不改公式（拒跟随三家：三家无此面） |
| 输出帽 | 聚合全量 + live 流封顶 + `retained_bytes_cap` + 2s `io_drain`（`exec.rs:79-94,275-283,1142`） | 2000 行 / 50KB 双帽 + 可配 `tool_output` + 全量落文件回托（`truncate.ts:14-15,41-81,130-138`；`read.ts:16` 同值） | host-seeded `mcp_max_output_bytes` + env 覆写（`mcp_truncate.rs:49-76`） | 保持双层：64MiB 进程侧 + 64KiB 模型面 + `min()` 联动（`ExecMaxOutputFor`）；借 codex 双帽分层义 + opencode 落文件回托义（本仓事件轨只记截断后结果，§5b 已冻结）；拒 opencode 50KB 值（主源要 64KiB，CONTRACT §5 为准）；fetch / truncate 分流各司其职，不合并 |
| sandbox 默认 | bundled bwrap + 系统回退 + 缺席 skip（`linux-sandbox/tests/suite/*.rs`）；Landlock 遗留路径（本仓已否决，双轨成本高） | 无 OS 沙箱（`codemode` 为 JS 沙箱，与 OS 隔离无关） | 默认 `Workspace`（`lib.rs:22` 示例）；`workspace/devbox/read-only/strict/Off` 四档 + custom（`profiles.rs:70-106`）；`enforce` 拉 `nono` 走 Landlock/Seatbelt（`lib.rs:13`）；解析失败落 off 为 fail-open（本仓否决） | 借 grok 默认 Workspace 义 + codex 缺席 skip 义：未配 + bwrap 可用 → 有效 `workspace`，未配 + 缺席 → `none` + doctor 警示（机会性收紧，bwrap-less 宿主零行为变化）；保持 fail-closed（缺席拒沙箱档位请求，不静默直跑）；Landlock 列队尾，fail-closed 为正确形态 |
| OOM 分数 | N/A（无 `oom_score` 面） | N/A | N/A | 自创：引擎调低 + 子进程调高（Linux `oom_score_adj` 主路径；其余平台 `supported=False`）；core worktree 落定 |
| 超时杀 grace | 取消先终止后杀 grace 50ms（`exec.rs:71,1045-1067`） | N/A（超时即判 `timeout`，`shell.ts:552-564`） | N/A | 书面 defer：`ICommand` 一次性终端无 grace 形，`WaitGraceful` 只在 `IChild` 句柄；重组 `Spawn+WaitGraceful` 属 core 新终端，列队尾（本程不做，防重构 `ExecRun` 双路径） |

## E3. 整改任务（每刀含 12 要素；修改对象精确到文件 / 函数）

### T-E1 准入有效值 + 拒因快照（P0）

- 问题：G2（原值 0 走计数帽，小 RAM 未配多占；拒因缺快照）。
- 根因：窄片 0=未配与准入 0=不限混用；调用点透传原值。
- 目标形态：准入与上报统一用有效 MB；拒因自解释（含 `running/queued/ram/budget`）。
- 整改方案：`runtime.sched` 新增 `SchedExecEffectiveMb(AMemMb)`（委托 `ExecMemMbResolve`，0→512；界外原样透传由调用方拒，不在此钳制）；turn / subagent 调用点快照 → 有效化 → `SchedExecAdmit/Reason` 全换有效值；`SchedExecAdmitReason` 文面扩展快照（保持前缀 `sched exec shed:` 稳定，前缀后追加 `running=X queued=Y ram=ZMB budget=WMB`）。
- 涉及范围：`src/code888.runtime.sched.pas`（新增 1 纯函数 + Reason 扩展）+ `src/code888.runtime.turn.pas:670-710` + `src/code888.runtime.subagent.pas:1165-1201`（调用点各换 3 行）。
- API / 架构调整：新增纯函数 1 个；`AdmitReason` 字符串后缀扩展（前缀冻结，调用方 `Pos` 前缀判定不受影响）；`module-registry` + bridge §4 若新增 `sched→config` 依赖则同步登记，以 `check-modules` 绿为准（红则回落为 sched 内 512 常量 + `check-duplication` 规则 11 白名单 + CONTRACT 注记，不硬闯依赖）。
- 实现顺序：Wave 1 首刀（与 T-E4 并行，文件不交）。
- 前置依赖：无（纯本仓）。
- 测试与验证：`test_sched` +3（0→512 有效化；界外透传；拒因含快照且前缀稳定）+ `test_runtime` 全套件 + `test_phase1` 回归；调用点 stub 门 nil 分支保持（`test_steer/subagent_fake` 语义）。
- 性能要求：`SchedExecAdmit` 保持 O(1)；RAM 源每准入 ≤1 次（G10 断言先行部分）。
- 兼容性 / 迁移影响：未配 + 小 RAM 宿主此前多放行 4 并发，此后按 512MB 有效预算 shed（修复非 breaking；doctor G8 同步显隐 budget，见 T-E5）。
- 完成标准：`SchedExecAdmit(4,16,R,Q,0,Ram)` 与 `SchedExecAdmit(4,16,R,Q,512,Ram)` 同判定；拒因含 `running/queued/ram/budget`；`test_sched` 绿。

### T-E2 OOM 上报统一（P0）

- 问题：G3（两路顺序不一致；hook Mb 原值 0 与有效 512 不一致）。
- 根因：两路各写样板，无共享 helper。
- 目标形态：先判定 OOM → hook（有效 Mb）→ 截断统一序；两路同调。
- 整改方案：`runtime.turn`（或 `runtime.turn.filelane` 邻位，视单元归属）新增 `ReportOomIfNeeded` helper（入参 hook + 名 + 有效 Mb + ToolRes；`IsOomToolError` 真则 fire `oom_killed`，返回是否 fire）；turn 主路与 subagent 嵌套路各换为先 helper 后 `TruncateToolResult`（现 turn 需调序，subagent 保持序只换 helper）。
- 涉及范围：`src/code888.runtime.turn.pas:730-742` + `src/code888.runtime.subagent.pas:1220-1223` + helper 落点 1 处。
- API / 架构调整：新增内部 helper 1 个（不进公开面）；hook 载荷 `{name, memMb eff, err}` 形状不变，Mb 由原值改有效值。
- 实现顺序：Wave 2（前置 T-E1 有效值；与 T-E5 并行，文件不交）。
- 前置依赖：T-E1（有效 Mb 单源）。
- 测试与验证：`test_runtime` +2（顺序统一：OOM 错误先 hook 后截断；hook Mb == ToolExec 有效 Mb）+ `test_tools` OOM 命名用例回归；`trbError` 不截断断言保持。
- 性能要求：helper 纯组装 + 1 次 hook 分发，零额外分配（沿既有 `HookPayloadOomKilled` 纯构形）。
- 兼容性 / 迁移影响：hook 消费者此前收到未配 0MB，此后收到 512MB（修复；订阅方按 `IsOomToolError` 前缀判定不受影响）。
- 完成标准：两路同序；未配 OOM hook Mb == 512；`test_runtime` 绿。

### T-E3 输出联动冻结（P1，docs + 钉数为主）

- 问题：G3 余量（fetch 分流与 truncate 分流并存，易误读为重复）。
- 根因：进程侧缓冲（64MiB）与模型面（64KiB）与 fetch 产物分流三面职责不同，未书面划界。
- 目标形态：三面冻结各司其职：`ExecMaxOutputFor=min(64MiB,memCap)` 进程侧；`TruncateToolResult` 64KiB/2000 行模型面；`FetchOverflowToArtifact` fetch 侧；互不合并。
- 整改方案：`tools.exec` 增 `ExecMaxOutputFor` 边界门测（0→64MiB；cap<64MiB→cap；cap>64MiB→64MiB）；`tools.CONTRACT §5 + §10.2` 补三面划界段；fetch 合并书面 defer（本程不做）。
- 涉及范围：`tests/tools/test_tools.lpr`（+3 边界）+ `docs/tools/CONTRACT.md`（1 段）+ `docs/version/README.md` 工具输出行若漂移则同改。
- API / 架构调整：零 API 改动（纯文档 + 门测）。
- 实现顺序：Wave 0 docs 段（与 E0 基线核对并行）。
- 前置依赖：无。
- 测试与验证：`test_tools` 边界 3 绿；`docs-check` 绿。
- 性能要求：`ExecMaxOutputFor` 纯函数 O(1)，零分配。
- 兼容性 / 迁移影响：零行为变化。
- 完成标准：三边界绿 + 三面划界段落盘 + `truncated:true` 口径不变。

### T-E4 文面 / 超时帽单源抽取（P1）

- 问题：G6（三处拒绝文面 + 三处 CPU min；RAM 样板在 T-E1 已收，余下两处）。
- 根因：单源抽取滞后。
- 目标形态：拒绝文面与 CPU 合并各 1 单源。
- 整改方案：`tools.exec` 新增 `ExecLimitDeniedReason(Which, Value)`（`mem/cpu` 双臂，文面与现三处逐字一致）+ `ApplyCpuTimeoutCap(var TimeoutMs; CpuS)`（语义与 `ExecTimeoutCpuMin` + `env.pas:369-371` 逐项一致）；`ToolExec:401-408` + `cli.serverops:129-141` + `cli.support:398-447` 三处各换一行委托；`tools.memory.pas` 头注首行加非执行内存帽声明（1 行注释，不改名）。
- 涉及范围：`src/code888.tools.exec.pas`（+2 函数，调用点 2 行）+ `src/code888.cli.support.pas`（doctor 拒因 1 行）+ `src/code888.cli.serverops.pas`（daemon 门 1 行）+ `src/code888.tools.memory.pas`（1 行注）。
- API / 架构调整：新增 2 内部函数（`tools.exec` 内，不进公开面）；拒绝串冻结（改文面只改单源）。
- 实现顺序：Wave 1（与 T-E1 并行；文件集不交：T-E1 = sched/turn/subagent，T-E4 = exec/support/serverops/memory 注）。
- 前置依赖：无。
- 测试与验证：`test_tools` +2（文面单源：改单源三处同变；CPU 帽单源：三条件缺一守旧）+ `test-config` + `test_phase1`（daemon 门 + doctor 行回归）。
- 性能要求：纯函数委托，零热路径成本。
- 兼容性 / 迁移影响：文面逐字一致，调用方字符串断言不受影响。
- 完成标准：三处委托 + `grep 'want 64..8192MB' src` 仅单源命中 + 双单测绿。

### T-E5 schema + doctor 可观测（P1）

- 问题：G7/G8（数值门义务未钉死；doctor 缺 RAM / 预算 / sandbox 有效 / CPU 内核态）。
- 根因：第一程只做内存内核态，余量滞后。
- 目标形态：schema 形状与数值门分工书面化；doctor 第 6 行自解释（`ram/budget/sandbox/bwrap/kernel=cpu`）。
- 整改方案：`config` 头注 + `tools.validate` 头注各 3 行声明分工（schema 保形状含 0 哨兵合法；数值门以 `Resolve*` 单源 + 双执行门）；`cli.support` doctor 行扩展：`ram=`（经 core `os.procinfo` 直读复用，与既有 `kernel=` 后缀同源，不经 `runtime.sched`，防 cli→runtime 反向依赖）+ `budget=`（RAM×60% 整 MB，未知标 `unknown`）+ `sandbox=` 有效 + `bwrap=` 可用性 + `kernel=cpu:policy-only`（本程恒 policy-only，core 到达前占位，见 T-E9）；`BuildCliConfigSchema` 新增 `tools.exec_cpu_quota_pct`（cvInt Min0 Max400，0=关；本程只做 schema + resolve + doctor 展示，不传 core，见 T-E7/E9）。
- 涉及范围：`src/code888.config.pas`（`ExecCpuQuotaPctResolve` 0→0 关、1..400 界内、余者 False + 头注）+ `src/code888.cli.support.pas`（schema 1 键 + doctor 扩展约 15 行）+ `src/code888.tools.validate.pas`（头注 3 行）+ `src/code888.runtime.config.pas`（`SetExecCpuQuotaPct` 存原值 3 行， remediation C11 哨兵纪律：存原值不钳制）。
- API / 架构调整：config 新增 1 键 + 1 纯函数；doctor Detail 后缀扩展（前缀 `hub.enabled/...exec_cpu=` 稳定，新增段只追加，旧断言 `Pos` 前缀不受影响）。
- 实现顺序：Wave 2（与 T-E2 并行；文件集不交：T-E2 = turn/subagent，T-E5 = config/support/validate/runtime.config）。
- 前置依赖：T-E4（拒因单源，避免 doctor 文面分叉）。
- 测试与验证：`test_config` +3（quota resolve：0 关 / 界内 / 界外）+ `test_phase1` doctor 行回归（前缀稳定 + 新段存在）+ `TestEnvAllowlistSchemaConsistency` 双表一致（含新键 `tools.` 前缀放行）。
- 性能要求：doctor 纯构造（RAM 读经 core `os.procinfo` 直读复用既有探测，不新增查询）；`GetOrigin` 对新键同形可用。
- 兼容性 / 迁移影响：新键缺省 0=关，零行为变化；旧 doctor 断言按前缀匹配保持绿；`tools.` env 前缀既有放行不变，新键自动可 env 覆（坏值走 `Validate` 类型门 + daemon 门 fail-closed）。
- 完成标准：新键 schema + resolve + doctor 四段全绿；双表一致绿。

### T-E6 sandbox 默认收口（P1）

- 问题：G5（缺省 none 零隔离；旗档脱节；双名；writable 无帽文档）。
- 根因：初期零冲击延续；收口需兼容无 bwrap 宿主。
- 目标形态：机会性收紧（未配 + bwrap 可用 → 有效 `workspace`；未配 + 缺席 → `none` + doctor 警示）；旗档对齐；展示统一。
- 整改方案：`runtime.config.ApplyRuntimeConfig`：`tools.sandbox` 未配（`none` 且与缺省同值）+ `BwrapAvailable` 真 → `sbpWorkspace`，否则保持现逻辑（`bwrap` 兼容 + 五档解析 + 未知 fail-closed `sbpOff`）；可用性经注入缝（`ABwrapAvailable: TFunc<Boolean>` nil 回落真探测，测试注入假值；`ApplyRuntimeConfig` 启动路径允许 1 次同步探测，turn 热路径零探测）；`cli.pas --sandbox` 枚举扩展五档（`none/workspace/devbox/read-only/strict` + 兼容 `bwrap/off`，未知用法错误；PrintHelp + completion 同步沿刀 7 先例）；`DescribeExecRequest`（`runtime.cluster`）展示统一（`none/off` 同显 `none` + 有效档；`bwrap` 输入仍显 `workspace` 兼容）；`sandbox_writable` 文档补帽（空 = 仅逻辑根；条目上限 64，超限 daemon 门 fail-closed；`Validate` 由 cli schema `cvStrArray` 形状门 + 个数门，纯面 1 函数）。
- 涉及范围：`src/code888.runtime.config.pas:210-224`（约 12 行）+ `src/code888.cli.pas:371-383`（旗枚举）+ `src/code888.cli.format.pas:292`（help）+ `src/code888.runtime.cluster.pas` 展示 1 处 + `src/code888.cli.support.pas` schema 个数门 1 处 + `docs/config/CONTRACT.md §15.1/§16` + `docs/tools/CONTRACT.md` Exec 行三档引用旁注。
- API / 架构调整：`ApplyRuntimeConfig` 新增可选可用性注入参（缺省 nil 保持旧签名兼容，重载 1 个）；`--sandbox` 可接受值扩展（此前 `workspace` 走用法错误，此后合法，为有意 breaking，需迁移注记）。
- 实现顺序：Wave 3 单 lane（前置 T-E5 doctor 段，避免 `cli.support` 同文件冲突）。
- 前置依赖：T-E5（doctor 展示位已留）。
- 测试与验证：`test_phase1` +4（未配 + 可用真 → workspace；未配 + 缺席 → none；显式 `strict` 不被默认覆盖；writable 超 64 拒）+ `test_runtime` config 段回归 + 冒烟（有/无 bwrap 双环境 doctor 行）。
- 性能要求：可用性探测仅启动路径 1 次（结果由调用方缓存进 env，不进 turn 热路径）；turn 内复用 `FUseBwrap` 布尔。
- 兼容性 / 迁移影响：bwrap-less 宿主未配行为不变（none + 警示）；有 bwrap 宿主未配行为收紧（none → workspace，Exec 进 bwrap 包装；写沙箱外路径此后被拒，需显式 `tools.sandbox=none` 退回旧行为，迁移注记进 CONTRACT + doctor 警示）。
- 完成标准：双分支门测绿 + 旗五档绿 + doctor `sandbox=` 有效 + 迁移注记落盘。

### T-E7 core-worktree Q1：CPU 独立配额内核（P0，长 lead 先立规格）

- 问题：G1/O1（无 CPU 内核面）。
- 根因：core `process` 只有 `MemoryLimitBytes`，无 CPU 带宽面。
- 目标形态：`ICommand` 新增 CPU 配额纯数据字段（名以 core worktree 落定为准；本章规格：`0=不布防`，显式百分 1..400，`supported` 判定 Linux cgroup v2 `cpu.max` + Windows Job CPU rate 真布防、其余 `False` 走裁决层 `policy-only`）；超限内核节流（非杀进程，与内存杀语义区分）；`OutOfMemory` 语义不动。
- 整改方案（隔离 worktree，按 AGENTS.md #7 + bridge §6.2）：确认双仓干净 → `git -C <nextPas> worktree add ../nextPas-cpuquota -b cpuquota origin/main` → 进 worktree 读 `core/AGENTS.md` + `core/docs/design-conventions.md` + `core/docs/process/` → 新字段 + Linux `cpu.max` 配额 + Windows Job rate + `supported` 判定 + core 侧 CONTRACT / focused 门测（含真节流见证 `[未验证]` 转实测、policy-only 恒 False、0=不布防）→ worktree 内自测全绿 → 确认 core main 干净才合回 → 清理 worktree。
- 涉及范围：`nextPas/core` worktree 内（`process` 域 + `os.procinfo` 若需配额读取复用）；本仓零改动（消费见 T-E9）。
- API / 架构调整：core 公开面只增不改（纯加法字段 + `supported` 探测；`TProcessOutput` 不新增 OOM 式分类，节流无结构化错误）。
- 实现顺序：Wave 4-1（与 Q2 串行，先 Q1；本仓 Wave 1–3 可与其并行，主代理统一排队重型构建）。
- 前置依赖：无（规格先行，不等本仓）。
- 测试与验证：core 规范门全绿（命令以 worktree 内文档为准，记录命令 + 通过/失败/跳过三数）+ 本仓 `check-core-pin-negatives` 不受影响（pin 未动前）。
- 性能要求：配额装配 O(1)；`supported` 探测缓存（每进程 1 次，不进 spawn 热路径）。
- 兼容性 / 迁移影响：纯加法；旧 pin 行为不变（0=不布防）。
- 完成标准：core worktree 合回 main + 本仓 pin 待跟进（T-E9 前置满足）。

### T-E8 core-worktree Q2：OOM 分数分级（P0）

- 问题：G4（引擎与子进程同等被杀）。
- 根因：无 OOM 分数面。
- 目标形态：core 新增 OOM 分数面（引擎调低 + 子进程调高；Linux `oom_score_adj` 主路径，值以 core worktree 门测落定，本章提案引擎 -200 / 子进程 +200，worktree 可调；其余平台 `supported=False`）。
- 整改方案（同 T-E7 流程，新 worktree `../nextPas-oomscore -b oomsore`，与 Q1 串行排队，不并行双 worktree 改 core）：引擎侧 `ApplyEngineOomProtection`（一次性，失败静默记因不拒启）+ spawn 侧子进程分数（随 `MemoryLimitBytes` 同链落实，0 内存帽仍可独立设分数）+ core CONTRACT / focused 门测（Linux 真调分数读回断言 + 缺权限 fail-soft + 其余平台 False）。
- 涉及范围：`nextPas/core` worktree 内；本仓零改动（消费见 T-E9）。
- API / 架构调整：core 公开面只增不改。
- 实现顺序：Wave 4-2（Q1 合回并清理后才开）。
- 前置依赖：Q1 合回（串行纪律，非功能依赖）。
- 测试与验证：同 T-E7（core 门绿 + 三数记录）。
- 性能要求：引擎侧 1 次；spawn 侧 O(1) 随行。
- 兼容性 / 迁移影响：缺权限 fail-soft（不拒启，doctor 标注 `[未验证]` 转实测）；旧行为不变。
- 完成标准：core worktree 合回 main + pin 待跟进。

### T-E9 本仓消费 pin 回收（P1，前置 Wave 4）

- 问题：G1/G4/G8 余量（core 到达后本仓不消费则配额与分数悬空）。
- 根因：两阶段（core 先行、本仓跟进）第二阶段。
- 目标形态：`ToolExec→ExecRun` 传 CPU 配额；runtime 启动链调引擎保护 1 次；doctor `kernel=cpu` 真值。
- 整改方案：跟进 pin（含 Q1 + Q2，`NEXTPAS_CORE.pin` rev/date 同改，禁分支名缩写）：`ExecRun` 增配额参（0=不布防，沿 `AMemBytes` 同形）→ `ToolExec` 经新 resolve 有效化后传入；`TRuntimeEnv` 存原值 + `BuildExecCtx` 盖入（沿 L6 两键同纪律）；daemon 门加配额界外 fail-closed（`serverops` 1 行，文面走 T-E4 单源）；doctor `kernel=cpu:rlimit/policy-only` 真值（`platform_process_cpu_limit_supported` 同源探测）；runtime 启动链引擎保护调用 1 处（失败记 `FLastErr` 式可查，不拒启）。
- 涉及范围：`src/code888.tools.exec.pas` + `src/code888.tools.base.pas`（窄片尾部 1 字段，布局注记同步）+ `src/code888.runtime.env.pas` + `src/code888.runtime.config.pas` + `src/code888.cli.support.pas` + `src/code888.cli.serverops.pas` + `NEXTPAS_CORE.pin`。
- API / 架构调整：窄片尾部 +1 字段（布局冻结注记同步；旧 ppu 重编以 `check-modules` 绿为准）；core 依赖登记（bridge §4 + `module-registry` 同步新门面名，以实际落定名为准）。
- 实现顺序：Wave 5（前置 Wave 4 双 pin 合流；单 lane，多文件串行）。
- 前置依赖：T-E7 + T-E8 合回 + T-E4/T-E5（文面/doctor 位已留）。
- 测试与验证：`test_tools` +3（0=不布防；界外 pre-spawn 拒子进程永不建；界内传参由 fake core 面断言）+ `test_config` +2（resolve + daemon 门）+ `test_sched` 回归 + 全量 `make test` 收尾 1 次。
- 性能要求：spawn 链新增 1 纯数据透传，零热路径 IO（`supported` 缓存走 core）。
- 兼容性 / 迁移影响：配额缺省 0=关，旧配置零行为变化；引擎保护缺权限 fail-soft。
- 完成标准：配额真节流见证（core 门测）+ 本仓三门测绿 + doctor 真值 + pin 三键单源。

### T-E10 grace / Landlock / macOS 书面 defer（P2，docs-only）

- 问题：超时杀 grace 与 Landlock 缺口悬空无归属。
- 根因：`ICommand` 一次性终端无 grace 形；Landlock 正确形态为 fail-closed 保持。
- 目标形态：两项列队尾，不在本程实现；macOS `RLIMIT_AS` 有效性验证单列 `[未验证]`。
- 整改方案：`tools.CONTRACT §10.2` 队尾段各 3 行（grace 需 core 新终端 `Spawn+WaitGraceful`；Landlock fail-closed 保持；macOS 以 core 门面为准）；`bridge §6.10` 反哺队列追加两行。
- 涉及范围：`docs/tools/CONTRACT.md` + `docs/nextpas-core-bridge.md`（文档 2 文件，可并行）。
- API / 架构调整：无。
- 实现顺序：Wave 0（docs lane）。
- 前置依赖：无。
- 测试与验证：`docs-check` 绿 + `grep -rn 'WaitGraceful\|Landlock' docs/tools/CONTRACT.md` 有载。
- 性能要求：无。
- 兼容性 / 迁移影响：无。
- 完成标准：队尾两行落盘 + 本章不再悬空。

## E4. 波次（依赖序；跨波串行；波内并行仅独立文件，≤2）

- Wave 0（docs-only，并行 2）：W0a 基线核对（只读：`git status` + pin + 行号复核）∥ W0b T-E3 + T-E10 文档段（`docs/tools/CONTRACT.md` vs `bridge` 不同文件）。验收：`make docs-check` 绿。
- Wave 1（本仓 pure，并行 2）：T-E1（`sched/turn/subagent`）∥ T-E4（`exec/support/serverops/memory注`）。文件集不交。验收：`test_sched` + `test_tools` + `test_config` 绿。
- Wave 2（本仓可观测，并行 2）：T-E2（`turn/subagent` helper，前置 T-E1）∥ T-E5（`config/support/validate/runtime.config`）。文件集不交。验收：`test_runtime` + `test_config` + `test_phase1` 绿。
- Wave 3（收口，串行 1）：T-E6（前置 T-E5；独占 `cli.support` + `runtime.config`）。验收：`test_phase1` + `test_runtime` 绿 + 双环境 doctor 行。
- Wave 4（core worktree，串行 1）：T-E7 → T-E8（一次一 worktree，开 → 测 → 合 → 清；本仓 Wave 1–3 可与其时间并行，主代理统一排队重型构建，一机一重建）。
- Wave 5（消费，串行 1）：T-E9（前置 Wave 4 双合流 + T-E4/T-E5；多文件串行：`base/exec` → `env/config` → `support/serverops` → pin）。验收：三门测 + 全量 `make test` 收尾 1 次。
- 并发上限：写任务窄并发 ≤2；重型构建全机互斥（`timeout 1200` + `flock -n /tmp/grok-build-slot.lock`，排队有界 10min / 心跳 60s，见构建并发控制）。

## E5. 覆盖矩阵（问题→任务→验收；无遗漏）

| 问题 | 任务 | 验收 |
|---|---|---|
| G1 CPU 配额 | T-E5（schema/resolve/doctor 占位）→ T-E7（core）→ T-E9（消费） | resolve 三态 + core 真节流 + 本仓传参三门测 |
| G2 准入有效值 | T-E1 | 0≡512 同判定 + 拒因快照 + `test_sched` |
| G3 OOM 顺序 | T-E2（+ T-E3 冻结） | 同序 + hook Mb 有效 + `test_runtime` |
| G4 OOM 分数 | T-E8 → T-E9 | core 读回断言 + runtime 调用 + doctor |
| G5 sandbox 默认 | T-E6（+ T-E5 展示位） | 双分支 + 旗五档 + doctor 有效 |
| G6 去重 | T-E4（+ T-E1 样板） | 单源 grep 唯一 + 双单测 |
| G7 validate 分工 | T-E5 头注 | 头注落盘 + 无第二套阈值（`check-duplication` 规则 11） |
| G8 可观测 | T-E5（+ T-E1 快照） | doctor 四段 + 前缀稳定 |
| G9 policy-only 声明 | T-E5（doctor + 门测） | 恒假断言 + doctor 明示 |
| G10 RAM 成本钉数 | T-E1（断言）+ bench 行 | O(1) + 每准入 ≤1 次 + `bench_sched` 行 |
| O1–O4 | 随 G1/G2/G3/G5 | 三仓表 + 门测同上 |

## E6. 最终验收流程（严格可执行；每步记录通过 / 失败 / 跳过三数，红即停）

```sh
git status --porcelain && git log --oneline -5 && git worktree list
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make check-modules && NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make check-duplication && make docs-check
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make test-tools test-runtime test-config
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make test-permission test-phase1
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make bench-check
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make test-full
git status --porcelain && git worktree list
```

core-worktree 每 Q 独立执行（以 core worktree 内 `core/AGENTS.md` + `core/docs/design-conventions.md` 命令为准，记录命令 + 三数；core main 有未提交改动先停问；合回后 `git worktree remove` 清理，`worktree list` 无残留）。
全绿后同步 `ROADMAP §8` 与本章状态，作者显式授权后提交（`feat(tools): … / feat(runtime): … / feat(config): …` 分模块提交；core 侧提交归 core 仓）。分支删除等待用户确认，不自行 `git worktree remove` 主仓 worktree。

## 附录 E-A 三仓锚点（引用不搬运）

- codex：`codex-rs/core/src/exec.rs:63` 10s 默认；`:71` 50ms 取消 grace；`:79-94` live 流封顶 vs 聚合全量；`:275-283` `retained_bytes_cap/io_drain`；`:1035-1067` 进程组终止后杀；`linux-sandbox/tests/suite/*.rs` bwrap 缺席 skip；无 CPU quota / mem 帽 / oom_score（rg 零命中）。
- opencode：`packages/opencode/src/tool/shell.ts:347` 2min 默认；`tool/truncate.ts:14-15,41-81,130-138` 2000 行 / 50KB + 可配 + 落文件；`tool/read.ts:16` 同值；`tool/shell/prompt.ts:97-98` 动态限额提示；无 OS 沙箱 / CPU / mem quota。
- grok-build：`crates/codegen/xai-grok-sandbox/src/profiles.rs:1,70-106` 四档 + custom；`src/lib.rs:13,22` `enforce/nono` + 默认 Workspace 示例；`xai-grok-tools/src/util/mcp_truncate.rs:49-76` host-seeded 上限；`xai-tty-utils/src/process_resources.rs:38` 仅采样；解析失败落 off fail-open（本仓否决）；无 CPU quota / 乘法准入 / oom_score。
- 本仓冻结：bridge §4–§6 + `codeServer888.md` §5b/§6b/§12-L6 + `tools/CONTRACT.md` §5/§10.2 + `runtime/CONTRACT.md` §3.8 + `config/CONTRACT.md` §19。

## 附录 E-B 审查记录（3 轮 + 并发优化，落盘前已执行，受影响部分已修复）

- 完整性审查：G1–G10/O1–O4 逐行对 §E3/§E5。初稿遗漏已修复：① G9 policy-only 恒假无门测归属（现归 T-E5）；② G10 RAM 成本无 bench 行（现归 T-E1 + `bench_sched`）；③ T-E6 与 T-E5 同改 `cli.support` 未串行（现 Wave 2→3 串行）；④ core Q1/Q2 并行双 worktree（现 Wave 4 串行排队）。
- 一致性审查：初稿 T-E2 与 T-E1 并行（同改 turn/subagent）→ 改 Wave 1→2 串行；初稿 fetch/truncate 合并执行（跨层统一，过度设计）→ 改 T-E3 书面 defer；初稿 `--sandbox` 默认直改 `workspace`（bwrap-less 宿主全拒，breaking）→ 改机会性收紧 + 显式退回注记；初稿窄片尾部直接 +1 字段先行（core 未到，死字段）→ 改 T-E9 随 pin 同到（core 不预留死字段纪律保持）。
- 可执行性审查：每刀修改对象到文件 / 函数级；验证命令均为现存 `Makefile/scripts` 目标（core 侧以 worktree 内文档为准，不虚构 core 命令）；完成标准均为可断言谓词（门测名 + grep 唯一 + 前缀稳定）；T-E5 新键含 daemon 门 + 双表一致，不悬空；T-E6 双分支可测（可用性注入缝，不依赖真 bwrap）；T-E5 doctor RAM 改经 core `os.procinfo` 直读（初稿经 `runtime.sched`，cli→runtime 反向依赖，已改）；T-E6 `cli.pas` 旗面已纳入范围定义（沿刀 7 先例，初稿范围行遗漏，已补）。
- 并发优化：Wave 0（docs 双 lane）+ Wave 1（sched 系 ∥ exec 系）+ Wave 2（OOM 系 ∥ 可观测系）各 2 并行，文件集不交；Wave 3/4/5 全串行。总并发度 ≤2，读多写少，写任务窄并发。主仓直写需确认；core 反哺 worktree 隔离一次一个。

## Deviations（执行偏离单节，唯一偏离记录处）

- D1（T-E8 范围收敛，事实依据优先）：Q2 独立 core worktree 取消。core 侧引擎自保面（`platform_process_set_self_oom_score_adj`）与子进程面（`spawn_opts.OomScoreAdj`）已有声明并经 L6 落地验证，缺的只是门面转发与本仓启动链调用。独立 Q2 worktree 将重复造面，违反最小加法。Q2 余量并入 T-E9 消费（门面转发 + 启动链 1 次调用 + doctor 真值），core 侧零新增。Plan T-E8 标记为被事实收敛，不再开 worktree。
- D2（合流已执行，用户已授权）：core main 有他人未提交改动（`tui.canvas.view` 2 文件 + 未跟踪 `core-*` 3 目录）与 Q1 零文件重叠，用户授权后以 `--ff-only` 合流 Q1（`b1bf60c983`→`4141c800b4`），他人脏改动原样保留；pin 已跟进 `4141c800b4dc5ca0378a57d35cc07db05e2ba3f9/date=2026-10-05`；T-E9 本仓消费（窄片尾部 + BuildExecCtx 盖入 + pre-spawn 拒 + ExecRun→core + daemon 单源 + doctor 真值 + 引擎一次）按 Q1 落定 API 全量实施，验证改走 pin 默认源重跑。
- D3（ram=unknown 诚实标注，不属目标范围）：本机 cgroup v1（无 `memory.max`/`cpu.max`），core `os.procinfo` 只读 v2，doctor `ram=unknown budget=unknown` 为诚实分支（既有 T-E5 设计），非回归；v1 读取属 core 侧后继，不在本目标内立项。

本章为 M14-L6 第二程最终版本（D1/D2 生效后），无其他已知遗漏、冲突或无法执行项，可直接按波执行。

# M14-L5-⑤ isReplay 租户级计数整改 Plan（T-series · 2026-10-07 · 现行单源追加章）

> 目标：`codeServer888.md` §13.1⑤ DoD（2 租户 × 128 并发下 A 超限时 B 成功率 100%（hub 桶 64+32/s）+ 租户级送达等式成立 + `relay.stats` 键断言）。
> 本章只做引擎侧本地可验证部分 + 真桶重入脚手架；hub 权威桶（64+32/s、tick/时钟/跨连接共享）与审计 DB 实现归 codehub888 外部，**本仓零桶实现、零跨主机代码**（§13 首语纪律）。
> 单 registry 模块：`server`（+ `tests/server` + `docs/server` + 主源指针行）；一次一模块，`tests/server` focused-gate 绿再下一波。
> 根本性 verdict：现有方向正确（引擎计数 + hub 权威桶，DEFERRED 正确，不推翻）；唯一可在无 hub 下修复的根本缺口是 G1 本地去重租户盲区。

## T0. 基线事实（2026-10-07 实测，证据行；不确定标 `[未验证]`）

- 形状：`src/code888.server.relay.stats.pas:32-56` 键=`(transport effective, tenant)`，64 键封顶，单键五计数（`Handshakes/HandshakeMsTotal/Reconnects/IsReplayDeduped/ShedDropped`），均时累计派生（`:133-138`）；`src/code888.server.relay.audit.pas:27-56` 六形 256 环（`connect/disconnect/reconnect/route/dedup/shed`），满环 O(n) 左移丢最旧 + `DroppedOldest`，Detail 256ch 截断。
- 去重：`src/code888.server.agent.pas:2847-2864` `isReplay&&cursor>0` 经 `SessionEventCursorFind` 命中即 `{"deduped":true}` 短路，**硬编码** `RelayStatsRecordIsReplay('local','')` + `rakDedup('local','')`；未命中精确 id 但行位存在则 fail-open 重跑 + `RecordReplayFallback`。
- 租户供给：link 侧统计键取配置落定值 + `Trim(Tenant)`（`relay.link.pas:244-262`）；`TenantAllows` 纯面（`:220-222`）只用于 `RelayForwardDecision`（`relay.pas:199-204`）与 hub-route 桩；产品 dial/turn 路径零 enforcement。
- shed：三处 daemon 发射点全调 `RelayShedData(kRelayShedSourceLocal)`；`tenant-relay` 只有常量（`relay.pas:53-54`）零发射点；wire 形为 `{"code":"turn_shed","retryable":true,"source":"…"}`，无线 `limit/remaining/reset/retryAfter/tenant`。
- 可观测：`DroppedKeys` 只活在 `TRelayStatsTable` 结构内（共享注册表无 getter，`RelayStatsSnapshot` 不带出）；`DroppedOldest` 同理（共享 getter 只有 `Count/CountByKind/HasKind`）；diag 送达等式为全局连接字节口径（`diag-coverage.md:24`），无按 `(transport,tenant)` 分列等式。
- 门测：`test_http` 纯表（`:1566-1600`）、S3 真路径去重记数 + dedup 审计（`:270-316`）、D3 落定键配对 + 未知串无桶增长（`:332-343`）；`TestReentryTenantScale`（`:2295-2346`）4 线程直锤 `Record*`（`scale-a/scale-b/local` 三键）+ `rakRoute` hammer，缺席 `CODE888_TEST_TENANT_SCALE` 即 Skip；注释自标 toward-DoD，真桶 2×128 列后继。
- 复用：`provider.assemble.pas:397` `NewTokenBucketGate(Rate,Burst)` 经 `nextpas.core.agent` 聚合门面已用（provider 限流），relay 侧未复用亦未重复实现（正确：引擎不建影子桶）；`System.Copy/IntToStr` 等 RTL 调用散见（`audit.pas:112`、`agent.pas` 等）为既有风格，不在本章动。
- 文档：`codeServer888.md` §13.1⑤/§13.1a⑤/§13.2/§13.3/§13.4 + ROADMAP §8:1196 + `server/CONTRACT.md` §9.4 + `diag-coverage.md:24` 口径一致（DEFERRED，非 DROP）；规模映射“4 线程×轮数 vs 2 租户×128 并发”未书面冻结 `[待本章 T-G 冻结]`。

## T1. 三仓对照择优（引用不搬运；拒绝写理由）

| 维度 | codex | opencode | grok-build | 本仓现状 | 借/拒 |
|---|---|---|---|---|---|
| 去重键 | transcript replay（resume/compact），无幂等键 | `session_open resume+last_seq` 无，`file-mutation` idempotency 仅 TODO | `BotEventEnvelope.seq` 仅排序非去重键 + `event_id` 内容去重 + `session_open resume+last_seq(connection_id,seq)`（`frames.rs:610-628`、`bot_relay.rs:1071-1080`）| cursor 行位即内容键（已对）+ 统计键误用 transport 维 | 借 grok-build：seq/去重键分离纪律 → 统计键不断言排序语义，只断言内容键隔离；拒 codex/opencode（场景不同/未做） |
| 限流/过载 | `quota_exceeded.rs:20-86` 单 error 事件 + 零重试（requests==1）+ `UsageLimitExceeded` 类型化；`min_rate_limit_remaining_percent` 钳制 | `executor.ts:110-147` 双家响应头解析为 `HttpRateLimitDetails{limit,remaining,reset,retryAfterMs}` + 429 分流 `RateLimitReason` vs `QuotaExceededReason` + secret 脱敏（`:166-200`）| `bot_relay.rs:606-630` 穷举 `jsonrpc_class()` 单源（numeric+key 不漂移）+ `UsageExhausted→(-32099,rate_limited)` + link-state 永不 retryable | `-32002 retryable:true` + `source` 单源（`RelayShedData`），无细节、无 quota/rate 分流 | 借 codex：shed 具名 + exactly-once（不重试风暴由调用方按源分流）；借 opencode：shed 细节结构化（additive）+ 审计脱敏纪律；借 grok-build：码映射单源纪律（已合规，锁死） |
| 租户 | `tenant_policy_config` 仅 prompt 占位 | credential `metadata.tenant` 仅路由 | tenant-data-free message 纪律（`error_codes.rs:91`）| `tenant=''` 本地聚合键（已冻）+ hub 路径透传 | 借 grok-build：审计记头不记载荷体（已合规，锁死）；拒三家桶语义（三家皆无租户桶）|
| 送达/重传 | 无 | 无 | `sequence` gap/resync 显式信号（`bot_relay_conformance.rs:708-769`）| 全局字节等式 + cursor 续传零重放 | 超越面 O1：租户级等式（见 T-B）；借 grok-build：resync 显式信号纪律（重连只记 attempts 侧，已合规） |

## T2. 差距—根因—目标总表（G=差距，O=机会；全部有 T0 证据行）

| # | 问题 | 根因 | 目标形态 | 任务 |
|---|---|---|---|---|
| G1 | 本地去重租户盲区：dedup 恒记 `('local','')`，多租户共引擎时全挤单桶（P0） | 租户来源归 hub，引擎本地路径未定义供给；`agent.pas:2853` 写死空串 | link 配置租户透传进 agent 去重记数；空租户仍记 `''`（行为不变） | T-A |
| G2 | 权威桶缺席：64+32/s、tick/时钟/refill/跨连接共享在 src 零实现（设计如此，DEFERRED 正确） | 桶归 hub 侧冻结（§13.2）；引擎侧重入脚手架缺 | 引擎零桶实现；重入 checklist + toward-DoD harness 就绪，真桶一到即验 | T-E/T-G |
| G3 | 租户级送达等式缺席：只有全局字节等式，无按 `(transport,tenant)` 分列实现/门测 | D3 `ConnDeliveryBalanced` 为全局活记录口径 | `TenantDeliveryBalanced` 纯算 + 快照行 + 门测（本地可验证） | T-B |
| G4 | 均时窗口稀释：进程累计均值长期稀释近期变化 | 只有累计无窗口语义 | 文档冻结累计语义 + `RelayStatsReset` 复位纪律；窗口均值列后继（不实现） | T-F |
| G5 | 溢出不可观测：`DroppedKeys`/`DroppedOldest` 无共享 getter，`Snapshot` 不带出，产品路径不可查 | 计数只在单体结构内，共享面只暴露快照 | 新增自锁共享 getter + diag 快照列 + 门测（cap 值不动） | T-B |
| G6 | shed wire 欠结构化：无线 `limit/remaining/reset/retryAfter/tenant`，quota/rate 未分流 | `RelayShedData` 字符串单源只够 `source` | additive 细节构造器（`RelayShedData` 逐字节稳定不动）+ 分类文档 | T-C |
| G7 | 未知 transport 静默 no-op：`RelayLinkRecordLocalShed` 未知串直接返回，无拒绝计数 | 落定空串即弃，无观测 | additive 未知键拒绝计数 + 门测（现有“无桶增长”断言保留） | T-F |
| G8 | harness 与 DoD 错位：gated5 直锤 `Record*`，非 2 租户×128 端到端，无 A-starves-B 证据 | 真桶缺席下诚实 e2e 不可能；现有 hammer 只证互斥量不死锁 | toward-DoD 升级：2 租户 contention（计数层 + T-A 端到端 dedup）+ 等式断言 + 审计混合 | T-E |
| G9 | 锁与复杂度隐患：全局 `StatsMu/AuditMu` + O(64) 线性找 + O(256) 左移/emit（256 并发 shed 风暴下争用） | 单表单环单锁极简设计 | 预算冻结：O 界书面化 + gated5 耗时上界（宽松）+ 无分片（64/256 有界，测量优先） | T-F |
| G10 | 审计混合失真：gated5 只 hammer `rakRoute`，dedup/shed 种类配比失真；六环→四类映射只在 gated6 Skip 内 | 桩为总量精确而简化 | hammer 改混合（route/dedup/shed 配比）+ 映射断言进默认门（纯映射部分） | T-E |
| O1 | 超越：租户级等式 + 全局等式配对（三家无） | — | T-B 落定后 diag 指针 + 门测锁死 | T-B |
| O2 | 超越：内容键/统计键分离断言（grok 有概念，本仓 cursor 行位已是内容键） | — | T-E 双租户同 cursor 各自 dedup 互不串扰断言 | T-E |
| O3 | 超越：过载 wire 单源 + 结构化细节（opencode 只透传上游头） | — | T-C 落定后 schema 顺序快照钉住 | T-C |

## T3. 整改任务（问题→方案→验收；每刀 12 要素压缩行）

### T-A 本地去重租户透传（G1，P0）
- 方案：`code888.server.daemon.pas` 双入口 `ATenant`（已有出站三参）透传进 `TAgentServer`（新增可选构造参，缺席=`''`）；`code888.server.agent.pas:2853-2854` 改记 `('local', FTenant)`（`Trim` 后空仍为 `''`，老行为逐字节不变）；link 配置租户为本地唯一供给（bearer 租户声明以后继为准，**不**在本刀解析票据）。
- 范围：`src/code888.server.agent.pas`（去重分支 + 构造参）、`src/code888.server.daemon.pas`（透传）、`tests/server/test_http.lpr`（+2 用例：双租户同 cursor 各自 dedup + 空租户回退 `('local','')`）、`docs/server/CONTRACT.md` §9.4 R-series 行（回退语义扩展一行）。
- API/架构：构造参 additive optional；统计键形态不变；`TenantAllows` 不动；不碰 hub 路径。
- 依赖：无（首刀）。测试：`test_http` 新用例 + 既有 S3/D3 全绿。性能：零新增锁（复用 `StatsMu` 内层）。兼容：空租户路径字节不变，老快照全绿。完成标准：双租户 `IsReplayDeduped` 各自为 1 且 `('local','')` 为 0（显式租户场景）；空租户场景旧断言全绿。

### T-B 溢出可观测 surfacing（G5，P0）
- 方案：`relay.stats.pas` 新增自锁 `RelayStatsDroppedKeys: Int64`；`relay.audit.pas` 新增自锁 `RelayAuditDroppedOldest: Int64`；`server.diag.pas` 快照行加 `stats_dropped_keys=/audit_dropped_oldest=` 两列（纯构造，调用方传值）；`diag-coverage.md` relay 行补两键指针。
- 范围：上三文件 + `test_http.lpr`（+1 用例：填满 64 键/`DroppedKeys>=1` + 300 条环/`DroppedOldest>=1` + 快照行含两列）+ `docs/server/CONTRACT.md` 快照字段行。cap 值（64/256）冻结不动。
- 依赖：无（与 T-A 文件不交，可并行）。完成标准：新 getter 在复位后精确；既有纯表/闭环用例全绿。

### T-C shed 细节 additive（G6 + O3，P1）
- 方案：`relay.pas` 新增 `RelayShedDetailsData(const ASource, ATenant: string; ALimit, ARemaining: Int64; ARetryAfterMs: Int64): string`（缺席值 `-1` 即省略键；`RelayShedData` 原函数逐字节不动，两现发射点不改）；分类文档：rate shed（`retryable:true`，本刀唯一发射形）vs quota（将来 hub 形，`retryable:false`，本仓不发射只留字）；`server/CONTRACT.md` shed 行加细节 schema（全 optional）。
- 范围：`relay.pas` + `test_http`（+1 纯用例：旧形字节稳定 + 新形缺席省略/全字段顺序快照）+ CONTRACT 一行。完成标准：旧快照零改动绿；新形键顺序稳定。

### T-B 租户级送达等式（G3 + O1，P1）
- 方案：`server.conn.pas`（或 diag 侧，按 `ConnDeliveryBalanced` 所在）新增 `TenantDeliveryBalanced(...)` 纯算（字节五项同形 + `tenant` 归属参）；`server.diag.pas` 新增 `DiagTenantDeliveryLine` 纯构造（`tenant=` + `balanced=`）；`diag-coverage.md` + CONTRACT 指针各一行。
- 范围：上二文件 + `test_http`（+1 纯用例：正负配对 + 失衡判红 + 空租户聚合键）+ docs 两行。依赖：T-B（同改 diag 快照行，串行）。完成标准：纯算配平/失衡两断言绿；与全局等式同形（字段名一致）。

### T-E toward-DoD harness 升级（G2/G8/G10 + O2，P0 核心）
- 方案：`TestReentryTenantScale` 升级（仍 `CODE888_TEST_TENANT_SCALE` 门控，缺席 Skip）：① hammer 改双租户 contention（`scale-a/scale-b` 双键，4 线程均分两租户 + `local` 去重键保留，总量精确 + 双键互不串扰保留并加严）；② 审计 hammer 改混合（`route/dedup/shed` 按 2:1:1 配比，总量精确）；③ T-A 落定后果然加端到端段（`TAgentServer.Handle` 双租户同 cursor 各自 dedup，O2）；④ 六环→四类纯映射断言从 gated6 前移一小份进默认门（`connect→access/dedup→route/shed→route` 三行，DB 本体仍 gated6）。
- 范围：`tests/server/test_http.lpr` 单文件 + `docs/server/tests/focused-gate.md` 口径行（规模映射冻结：线程×轮数 vs 2×128 的 toward 关系书面化）。依赖：T-A（③）、T-B（等式断言段）。完成标准：开关在场（`CODE888_TEST_TENANT_SCALE=128`）全绿 + 缺席 Skip 绿 + 默认门零加时。

### T-F 窗口/未知键/性能预算（G4/G7/G9，P2）
- 方案：① `relay.stats.pas` 头注加窗口纪律行（累计语义 + `RelayStatsReset` 复位点，零代码）；② `RelayLinkRecordLocalShed` 未知串 no-op 前加 additive 自锁计数 `RelayStatsUnknownTransportDrops` + 门测（既有“无桶增长”断言保留）；③ gated5 加耗时日志（`GetTickCount64` 差值 `WriteLn`，宽松上界 60s 只告警不判红 `[防 R-T2 类时序脆弱]`）+ O 界注释（O(64)/O(256)）。
- 范围：`relay.stats.pas`、`relay.link.pas`、`test_http.lpr`、`CONTRACT.md` 一行。依赖：T-B（同改 stats 注册表，串行）。完成标准：未知串计数精确 + 旧无增长断言绿；耗时只记录不卡门。

### T-G hub 契约与文档同步（G2-doc/G11，P1，文档-only）
- 方案：`codeServer888.md` §13.1a⑤ 桩形行补 toward 映射句（4 线程双租户 contention 与 2×128 的对应关系，语义零改）；`server/CONTRACT.md` §9.4 R-series 行补 T-A/T-B/T-C/T-B 落定指针；`diag-coverage.md` relay 行补租户等式 + 溢出两键指针；`ROADMAP` 不动（§8:1196 口径仍为准）。
- 范围：三文档行级增补 + `docs-check` 绿。依赖：T-A…T-F 全部（最后写）。完成标准：`check-duplication` 旧名规则绿 + `docs-check` 绿 + 无新日期后缀文档（一事一主源）。

### T-H 复用裁决（G12，P2，文档-only）
- 方案：书面冻结——引擎永不建影子桶（hub 权威；若将来本地准入需要，复用 `nextpas.core.agent` 的 `NewTokenBucketGate`，不手写第二套）；audit O(n) 左移保留（256 有界 + T-F 耗时证据）；本章零 core 改动（**不开 core worktree**，AGENTS.md 第 7 条不触发）。
- 范围：`docs/nextpas-core-bridge.md` 候选队列加一行（复用决策）+ 本章记录。完成标准：评审可查，无代码。

## T4. 波次（依赖序；跨波串行；波内并行 ≤2，文件不交）

| 波 | 任务 | 并行度 | 说明 |
|---|---|---|---|
| W1 | T-A ∥ T-H | 2 | T-A（agent/daemon+test）vs T-H（纯文档），零交集 |
| W2 | T-B | 1 | stats/audit/diag 共享面，独占 |
| W3 | T-C ∥ T-B | 2 | T-C（relay.pas+test）vs T-B（conn/diag+test）；test 同文件分段串行合入（先 C 后 D） |
| W4 | T-E | 1 | 依赖 T-A③ + T-B 等式段；单文件 harness，独占 |
| W5 | T-F ∥ T-G-doc准备 | 2 | T-F（stats/link+test）vs T-G 草稿（不定稿）；T-G 定稿在 W5 尾全绿后 |
| W6 | 最终验收（T6） | 1 | 全量门 + 证据落盘 + 状态同步 |

## T5. 覆盖矩阵（问题→任务→验收；无遗漏）

| 问题 | 任务 | 验收标准 |
|---|---|---|
| G1 | T-A | 双租户各自 dedup=1 + 空租户回退旧断言绿 |
| G2 | T-E/T-G | gated5 contention 绿 + 重入 checklist 落定 + 引擎零桶实现（grep `Bucket.*64\|refill` src 零命中除注释） |
| G3 | T-B | 租户等式纯算配平/失衡绿 + 快照行 `balanced=` |
| G4 | T-F① | 头注纪律行 + docs-check 绿 |
| G5 | T-B | 新 getter 精确 + 快照两列 + 旧用例绿 |
| G6 | T-C | 旧形字节稳定 + 新形顺序快照绿 |
| G7 | T-F② | 未知串计数精确 + 无桶增长旧断言绿 |
| G8 | T-E | 开关在场绿/缺席 Skip/默认零加时 + 双键不串扰 |
| G9 | T-F③ | O 界注释 + 耗时日志（只记不卡） |
| G10 | T-E②④ | 混合配比总量精确 + 三行映射默认门绿 |
| G11 | T-G | docs-check + check-duplication 绿 |
| G12 | T-H | bridge 候选行 + 零 core 改动（`git status` core 侧干净 `[未验证则标]`）|
| O1/O2/O3 | T-B/T-E/T-C | 对应验收行内含超越断言 |

## T6. 最终验收流程（严格、可执行；每步记录通过/失败/跳过三数，红即停）

```sh
NEXTPAS_CORE=<pin现行rev检出> make test-server            # focused-gate 子集绿（含新用例 + 6 门控跳过口径）
CODE888_TEST_TENANT_SCALE=128 NEXTPAS_CORE=<pin> make test-server  # gated5 在场绿；再跑缺席一次确认 Skip 绿
NEXTPAS_CORE=<pin> make test-full 2>&1 | tail -n 20        # 收尾扩大范围（日常增量已逐波验，此步只收尾一次）
./scripts/check-modules.sh && ./scripts/check-duplication.sh  #  registry 依赖 + 旧名规则绿
git status --porcelain && git worktree list                # 状态可说明；worktree 无残留（本章不开 core worktree）
```

证据格式：每波记录命令 + 通过数/失败数/跳过数，先落盘（本章 T6 证据行）再进下一波；`make test` 直接编译 core 源码，core 侧有脏改动先停问。

## 附录 T-A 审查记录（3 轮 + 并发优化，落盘前已执行，受影响部分已修复）

- 完整性审查：G1–G12/O1–O3 逐行对 T5。初稿遗漏已修复：① G7 未知串计数无任务（现归 T-F②）；② G10 审计混合失真无任务（现归 T-E②）；③ O2 内容键分离断言无归属（现归 T-E③）；④ T-G 与 T-E 双改 focused-gate 口径（现 T-G 只读 T-E 落定行，W5 尾定稿）。
- 一致性审查：初稿 T-A 解析 bearer 租户（hub 票据语义越界，且无 hub 时不可验）→ 改 link 配置租户唯一供给；初稿 T-C 改旧 `RelayShedData` 加字段（逐字节快照钉死，breaking）→ 改 additive 新函数旧形不动；初稿 T-B 与 T-B 并行（同改 diag 快照行冲突）→ 改 W2→W3 串行；初稿 gated5 定 2×128 硬规模（CI 无 hub 时必红）→ 改 toward contention + Skip + 宽松耗时（R-T2 教训）；初稿含影子桶 spike（违反 §13“引擎只留纯面与统计键”）→ 删除，改 T-H 复用裁决。
- 可执行性审查：每刀修改对象到文件/函数级；验证命令均为现存 Makefile/scripts 目标（`test-server` 段名以 Makefile 现行为准，不虚构）；完成标准均为可断言谓词（门测名 + 键断言 + Skip 口径）；T-E 开关经 Makefile test-server 段透传（§13.1a 首语已有）；core 零改动故无 worktree 步骤（AGENTS.md 第 7 条不触发，如评审发现需 core 面则另开 worktree 刀，不在本章偷渡）。
- 并发优化：W1（实现 ∥ 纯文档）+ W3（relay 系 ∥ 等式系）+ W5（实现 ∥ 文档草稿）各 2 并行，文件集不交；W2/W4/W6 全串行。总并发度 ≤2，读多写少，写任务窄并发。test 同文件合入时分段串行（先 C 后 D，先功能后 harness）。

本章为 M14-L5-⑤ 最终版本，无其他已知遗漏、冲突或无法执行项，可直接按波执行。

---

# M14-L5-⑥ hub审计DB落盘90d整改 Plan（H-series · 2026-10-07 · 现行单源追加章）

> 当前目标：codeServer888 §13.1⑥ hub审计DB落盘 — 六环→四类映射落盘 + 90d留存验证查询可跑 + 写失败/背压/批处理策略冻结；实现归 codehub888，本仓只验指针。
> 本章是该目标的执行单源。执行只认本章，进度只认 `docs/plans/ROADMAP.md`。
> 范围冻结：`docs/plans/codeServer888.md` §13.1⑥/§13.1a⑥/§13.2/§13.3 + `docs/server/CONTRACT.md` §9.4 relay行 + `docs/server/diag-coverage.md` relay可审行（只确认）+ `docs/plans/ROADMAP.md` §8:1196 指针一行 + `tests/server/test_http.lpr` gated6注释与分工（零行为改动）。
> 越界禁区（另刀，不在本章）：codehub888侧DB表/字段/索引/写读接口实现、真hub双端/跨机/QUIC门面/租户桶（①–⑤）、`relay.link/stats/audit`产品发射语义变更、`server.daemon/agent`产品接线变更、core侧新门面。本章对src零行为改动，只做文档冻结与门测分工硬化；`§13`文档-only纪律保持。
> 纪律：一次一波，跨波串行，波内独立文件可并行（写任务窄并发 ≤2）。core缺口不新开worktree（本章无core改动；core sqlite/kv现货只作hub侧可选底座注记，不在本仓消费）。测试只认 `nextpas.core.test`。关键设计对照见附录H-A，实现不 `uses` 对照仓。
> 语言风格：陈述采用肯定语气，直接说明形态与判据。

## H0. 基线事实（2026-10-07实测，本章证据底座）

- 源码：`src/code888.server.relay.audit.pas` 末端232行（`kRelayAuditCap=256` :28、`kRelayAuditDetailMax=256` :30、六形 `rakConnect/Disconnect/Reconnect/Route/Dedup/Shed` :33-40、事件 `{Seq,Ms,Kind,Transport,Tenant,Detail}` :42-49、环 `{Events,NextSeq,DroppedOldest}` :51-55、`RelayAuditAppend`满环前移丢最旧+`DroppedOldest++` :128-134、截断 `System.Copy+...[truncated]` :112、映射 `connect/disconnect→access` + `reconnect/route/dedup/shed→route` :161-169、`issue/revoke`无环来源 :69-70、共享日志自锁+`AuditMu`内层+`LinkMu`外层 :14-15/174/184/194/207/222）。`uses`仅 `nextpas.core.base/sync` :23-25，合规。
- 源码：`src/code888.server.relay.stats.pas` 末端303行（`kRelayStatsMaxKeys=64` :32、`kRelayStatsLocalTransport='local'` :34、单键五计数 :39-45、均值累计 `total div handshakes`零握手即0 :133-138、线性扫描+满键忽略新键+`DroppedKeys++` :152-172、无驱逐、`tenant=''`本地聚合键 :11、累计语义+`Reset`复位点 :14、hub DB 90d sqlite归外部 :16）。`uses`仅 `nextpas.core.base/sync` :28-30，合规。
- 接线：`relay.link.pas`约504行（锁序 `LinkMu`外/`StatsMu,AuditMu`内 :17-19、统计键落定值+修整租户 :243-261、`RecordLocalShed`只记stats未知串no-op :264-271、dial fail记`reconnect/dial fail` :308、拨通记handshake+`connect/dial ok` :318-319、peer closed记`disconnect` :359-362、退避轮记reconnect+审计 :400-404）。`agent.pas:2854-2855`去重分支记 `('local','')` + `rakDedup`审计。`rakRoute/rakShed`在src零产品发射；`RelayLinkRecordLocalShed`产品调用零处（仅门测直调+CONTRACT注记）；`daemon.pas` shed仅发射帧体未接记数。
- 门测：`tests/server/test_http.lpr` 50注册=44通过+6门控跳过（`focused-gate.md:261`）；⑥ `TestReentryAuditDbMapping` :2353-2362（6行映射断言+缺席Skip :2355-2356）；同形复核在 `TestRelayLocalClosedLoop` :2005-2010；`Makefile:263-267` 8开关透传；`diag-coverage.md:24` relay可审行（等式+映射+配对+转发分界，门测归属`test_http`）。
- 文档：`codeServer888.md` §13.1⑥ :246-247（DoD三件+实现归外部+本仓只验指针）、§13.1a⑥ :258（映射断言+Skip）、§13.3 :275-283（环前置+DB四类90d归外部+指针）、CONTRACT §9.4 :341-342（环+映射简写）、`config/CONTRACT.md` §19 :176-192（五键冻结+身份键回退链）、ROADMAP :1191/:1193/:1196（增量+延期⑥）。
- 三仓实证：codex `codex-rs/state` sqlite（含 `audit.rs`只读审计行+`sqlite_tests.rs`池化）+ `rollout` JSONL；opencode `packages/core/src/event.ts` durable EventV2（sqlite seq+`commit`原子+`replay/replayAll`+序列失配拒）；grok `xai-workflow/src/journal.rs`文件journal（有界`Full`错+`Sequence/Divergence/UnsafeRestore`校验）。三家均无90d留存策略 `[未验证：rg未命中retention/90d]`。
- core现货：`nextpas.core.db.sqlite.adapter.*` + `db.kv` 系列存在（本机core检出实测）；`server`对照表（bridge §4）未登记db依赖 — 引擎侧不用db正确，hub侧可选底座只作注记。
- 工作区基线：本worktree `git status --porcelain` 空（本轮开工实测，见H4验收）；主仓多worktree并存，只读感知，不互写。
- 不确定项：全量 `make test` 本轮未重跑 `[未验证]`；高负载下4线程锤stats/audit contention量级 `[未验证]`；hub侧schema/运维接口形态（归hub冻结，本仓不猜） `[未验证]`。

## H1. 反思：差距—根因—目标总表（全部有H0证据行）

### H1.1 文档口径组（先行，零行为改动）

| ID | 问题（证据） | 根因 | 目标形态 |
|----|--------------|------|----------|
| H-G1 | 映射枚举三处均不全：§13.3 :280写`connect/disconnect→access，dedup/shed/reconnect→route`漏`route→route`自映射；CONTRACT :342简写`余→route`需反推；R-T1⑥只写`dedup/shed/reconnect归类行`省去`connect/disconnect→access` | 同一映射在主源/CONTRACT/计划三处各写一遍，无单源句 | 六形全枚举单源句冻结：`connect/disconnect→access；reconnect/route/dedup/shed→route；issue/revoke为hub签发面无环来源`，三处同字 |
| H-G2 | §13.1a⑥覆盖面缩水：:258只写`六环→四类映射断言`，未复述§13.1⑥的`90d验证查询+写失败/背压/批策略冻结` | checklist聚焦门测名，DoD全量只在§13.1⑥ | §13.1a⑥补后继指针半行，不扩门测：映射断言现行 + `90d/写策略见§13.1⑥与§13.3，后继归hub冻结` |
| H-G3 | ROADMAP指针陈旧：:1196写`见codeServer888.md §12 L5行`，现行主源已迁`§13.1-13.4` | L5状态行迁移后指针未跟进 | 改为`见codeServer888.md §13.1-13.4`，语义零改 |
| H-G4 | 章命名双轨：`M14-L5`（:167）与`R-series/L5/R-T*`（:1717/1766）并存；字面`L-T1⑥`仅归档有，现行为`R-T1⑥` | 命名跨轮复用 | 本章统一用`M14-L5-⑥`对外、`H-G*/H-T*`对内；主源补一行命名对照，不改旧章 |
| H-G5 | 背压/写策略措辞三处不统一：`背压`仅§13.1⑥ :247一处；§13.3 :280-282写`写接口（同步/异步/批量/失败策略与引擎环交接点）`；R-T1⑥写`交接点（同步/异步/批量/失败）` | 同一冻结物三种写法 | 全仓统一为`写接口（同步/异步/批量/失败策略与引擎环交接点）` + 读运维接口`（按租户/时间查询+90d删除验证查询）`；`背压`一词只保留§13.1⑥或改写为失败策略，不增新语义 |

### H1.2 语义冻结组（设计如此，书面化，不改产品行为）

| ID | 问题（证据） | 根因 | 目标形态 |
|----|--------------|------|----------|
| H-G6 | `rakRoute/rakShed`有形无发射：src零产品发射（定义+名表+映射三处外零命中） | 转发载荷后继归入①（§12 L5尾句），hub只转分界下引擎link本刀只保活 | 书面冻结：两形保留，发射条件随①载荷转发后继；本章不新增发射点，门测白名单看守 |
| H-G7 | `RecordLocalShed`有函数无产品调用：link :264-271只记stats不发audit；daemon shed仅发射帧体未接记数；唯一调用为门测直调 | D3纯面先行，调用约定未在daemon/link内接线；§13文档-only纪律下本刀不强制接线 | 书面冻结分工：帧体走`RelayShedData`，记数走`RecordLocalShed((落定值,租户))`，未知串no-op；接线条件列后继，不在本章接线 |
| H-G8 | stats无驱逐无窗口+淘汰不对称：满64键忽略新键+`DroppedKeys`（旧胜）；audit满256丢最旧+`DroppedOldest`（新胜）；均值进程累计稀释 | §13.2自承`驱逐/均时窗口随真桶冻结`，恰为未冻结态 | 书面冻结现行语义：stats累计+`Reset`复位点+窗口均值列后继；新旧胜不对称性写明理由（stats保已有租户连续性，audit保近期可审）；随真桶冻结 |
| H-G11 | 守成项：relay三单元`uses`仅core facade+`code888.server.relay.*`，零http门面（stats/audit只用base/sync），`check-modules.sh:301-302`白名单一致；`System.Copy`为编译器固有单元前缀无`uses`业务单元，符合bridge §2.2.1纪律 | 无根因（合规） | 保持零改动，门测看守不退化 |

### H1.3 门测分工组

| ID | 问题（证据） | 根因 | 目标形态 |
|----|--------------|------|----------|
| H-G9 | gated6门测浅+与本地闭环重复：:2357-2362六行纯映射断言与:2005-2010六行复核逐行同形；无生命周期/溢出/并发归属（那些已在pure/clip/closed-loop常绿用例覆盖） | 重入脚手架只钉映射，未写分工 | 分工冻结：映射双处保留但注释写明分工（常绿管本地闭环，gated6管重入指针）；gated6补`issue/revoke无环来源`注记引用+溢出配对指针，不增新断言行为 |
| H-G10 | DB交接点src零定义+90d查询无可跑形态：`grep HubCategory\|AUDIT_DB\|sqlite`仅文档与门测行；表/字段/索引/同步异步批量/失败策略/租户时间查询/90d删除验证查询全空 | DB权威归hub，本仓只留指针正确，但交接清单缺可执行指针 | 交接点checklist指针冻结（归hub冻结物清单+本仓环/键交接点），本仓不定义schema/接口、不引db门面 |

### H1.4 性能组（文档化预算，不优化）

| ID | 问题（证据） | 根因 | 目标形态 |
|----|--------------|------|----------|
| H-G12 | 有界结构成本未书面化：`RelayAuditAppend`满环O(n)前移（n≤256）+ `StatsFind`线性扫描（n≤64）+ 共享日志全局单锁（link/agent双生产者） | 规模小但预算无字面 | 预算冻结：单次emit O(256)/memmove上限+单次记数O(64)扫描+自锁短临界；tenant scale 4线程锤总量精确已有⑤开关覆盖，本章不加bench |

### H1.5 超越机会组（本地可做，三家暂缺）

| ID | 机会（证据） | 目标形态 |
|----|--------------|----------|
| H-O1 | 本地可算闭环：64键+`DroppedKeys`+256环+`DroppedOldest`配对可查（`diag-coverage.md:24`），codex仅warn、opencode零Metric、grok无帧级两项 | 配对可查为DB前置交接点，门测锁死不退化 |
| H-O2 | gated Skip诚实harness：缺席全Skip+套件绿+零加时（§13.1a :260+Makefile :267），三家CI缺此形态 | 六开关透传+缺席Skip保持，⑥为其中一例 |
| H-O3 | hub侧schema借鉴指针：opencode seq+commit原子+replay失配拒、codex sqlite只读审计行+池化、grok有界`Full`错+`Divergence/UnsafeRestore`校验 | 只写借鉴注记供hub冻结参考，本仓不实现DB、不引sqlite |

优先级：H-G1/G5（映射单源与措辞统一，单源风险最高）> H-G2/G3/G4（指针与命名，防误读）> H-G6/G7（发射语义冻结，防后继误接）> H-G8（淘汰语义冻结）> H-G9/G10（门测分工与交接指针，本目标核心交付）> H-G12（预算书面化）> H-O1-O3（超越锁死）。

## H2. 三仓对照择优（引用不搬运；拒绝写理由）

| 维度 | codex | opencode | grok-build | code888选择 |
|------|-------|----------|------------|-------------|
| 借鉴 | `codex-rs/state/src/audit.rs:20`只读审计行+`sqlite_tests.rs`池化（读审计与写分离）；`rollout` JSONL append-only与本仓events.jsonl同形 | `packages/core/src/event.ts:58/82-86/122/138-142/262-349` durable commit与新事件原子提交+seq单调+`replay/replayAll`序列失配拒（交接点原子性思想） | `xai-workflow/src/journal.rs`有界`Full`错+`Sequence/Divergence/UnsafeRestore`三校验（有界+坏行隔离思想） | 只借思想写hub指针注记：交接点原子提交、序列失配拒、有界满记数、坏行隔离；DB实现归hub，本仓环保持内存256+文件落轨不动 |
| 拒绝 | sqlite状态库事务化串行整套搬运（理由：引擎侧D19拒sqlite不变；DB归hub外部，引擎不增db依赖） | EventV2 durable inbox整套搬运（理由：同上；引擎环为同形前置，不做第二存储） | journal文件直搬为引擎环持久化（理由：引擎审计环为内存前置，持久化真相为events.jsonl，不增第二落轨） | fallback：hub侧可选core sqlite/kv现货（bridge注记），不在本仓消费；server对照表不增db行 |
| 旗舰理由 | 本仓差异化为零外部存储本地可算闭环（O1）+ 缺席Skip诚实harness（O2）；hub侧只给指针与判据，不重定义hub语义 | — | — | core边界：引擎侧零db门面；hub侧冻结物归codehub888 |

三家均无90d留存策略实证（rg零命中），90d为hub运营策略，不硬抄。G轮填表纪律：三家都要看，无材料写N/A — 本节90d行即N/A+理由。

## H3. 整改任务（问题→方案→验收一一对应；每刀含11要素）

### H-T1 映射单源冻结（H-G1+H-G5，P0 docs-only）
- 问题：映射三处写法均不全，背压措辞三处不统一。
- 根因：同义三写，无单源句。
- 目标形态：单源句 `connect/disconnect→access；reconnect/route/dedup/shed→route；issue/revoke为hub签发面无环来源` 三处同字；写接口统一为`同步/异步/批量/失败策略与引擎环交接点` + 读运维`按租户/时间查询+90d删除验证查询`。
- 整改方案：`codeServer888.md` §13.3 :280补`route→route`自映射（`dedup/shed/reconnect/route→route`全枚举）；CONTRACT §9.4 :342 `余→route`展开为四形全枚举；`relay.audit.pas`头注与`RelayAuditHubCategory`注释零改（已全对，只作被引用单源实现）；背压一词统一（§13.1⑥保留或改写为失败策略，全文grep唯一口径）。
- 涉及范围：`docs/plans/codeServer888.md` + `docs/server/CONTRACT.md`（文档2文件）。
- API/架构调整：无（纯文档字面，不改公开API与环行为）。
- 实现顺序：Wave1首刀（后继文档与门测注释的前置）。
- 前置依赖：H-T0基线复核。
- 测试与验证：`grep -rn 'connect/disconnect→access' docs/plans/codeServer888.md docs/server/CONTRACT.md`同字；`make docs-check`绿。
- 性能要求：无。
- 兼容性/迁移影响：无（字面收敛，门测行为零变）。
- 完成标准：三处映射逐字一致 + 背压措辞全仓统一 + `docs-check`绿。

### H-T2 DoD指针与命名对照冻结（H-G2+H-G3+H-G4，P0 docs-only）
- 问题：§13.1a⑥只写映射；ROADMAP指针旧；双命名并存。
- 根因：checklist聚焦门测名；状态行迁移未跟进；跨轮命名复用。
- 目标形态：§13.1a⑥补后继指针半行；ROADMAP :1196指针改`§13.1-13.4`；主源补`M14-L5-⑥=R-series L5 ⑥=H-series本章`对照一行。
- 整改方案：`codeServer888.md` :258表⑥格补`, 90d/写策略见§13.1⑥与§13.3（后继归hub冻结）`；`ROADMAP.md` :1196 `§12 L5行`改`§13.1-13.4`；主源§13头注补命名对照行；`remediation.md` R-T1⑥行不动（历史归档，只引用）。
- 涉及范围：`docs/plans/codeServer888.md` + `docs/plans/ROADMAP.md`（文档2文件，与H-T1同改主源文件故同波内串行）。
- API/架构调整：无。
- 实现顺序：Wave1次刀（与H-T1同文件串行，先H-T1后本刀）。
- 前置依赖：H-T1（同文件防冲突串行）。
- 测试与验证：`grep -n '§13.1' docs/plans/ROADMAP.md`命中新指针；`make docs-check`绿。
- 性能要求：无。
- 兼容性/迁移影响：无。
- 完成标准：指针与命名三处落盘 + `docs-check`绿。

### H-T3 发射语义冻结与白名单看守（H-G6+H-G7+H-G11，P1 docs+门测注释）
- 问题：两形零发射、`RecordLocalShed`零产品调用、daemon shed未接记数易被误读为遗漏。
- 根因：载荷转发后继归入①，link本刀只保活；D3纯面先行调用未接；§13文档-only纪律下不强制接线。
- 目标形态：书面冻结`两形保留、发射随①后继` + `帧体/记数分工` + `未知串no-op`；门测白名单声明现发射值集合。
- 整改方案：主源§13.4尾 + CONTRACT §9.4 shed行补三句（`rakRoute/rakShed`发射随①载荷转发后继；`RecordLocalShed`为纯面调用约定，本章不接线；daemon shed帧体与记数分工）；`test_http.lpr` gated6注释补`route/shed零发射设计如此`一行（零断言改动）；`test_daemon` C10白名单（现发射值==`['local-d37']`）保持，不新增断言。
- 涉及范围：`docs/plans/codeServer888.md` + `docs/server/CONTRACT.md` + `tests/server/test_http.lpr`注释一行。
- API/架构调整：无（不新增发射点，不改函数签名）。
- 实现顺序：Wave2（前置H-T1/H-T2文档冻结）。
- 前置依赖：H-T1、H-T2。
- 测试与验证：`grep -rn 'RecordLocalShed' src tests/server/test_http.lpr`仍仅门测直调+定义；`NEXTPAS_CORE=... make test-server`绿（44+6 Skip口径不变）。
- 性能要求：无新增emit，无预算变化。
- 兼容性/迁移影响：无（行为零变）。
- 完成标准：三句冻结落盘 + 白名单口径不变 + `test-server`绿。

### H-T4 stats淘汰与均值语义冻结（H-G8，P1 docs-only）
- 问题：驱逐与窗口未冻结，新旧胜不对称无理由。
- 根因：§13.2自承随真桶冻结。
- 目标形态：累计语义+`Reset`复位点+窗口后继+不对称理由三句。
- 整改方案：主源§13.2尾补`64键满忽略新键+DroppedKeys、无驱逐、无窗口均值（累计，Reset为测试与运维复位点）；audit满丢最旧+DroppedOldest；不对称设计理由（stats保已有租户连续性，audit保近期可审），随真桶冻结`；CONTRACT §9.4 stats行引用该句，不复制。
- 涉及范围：`docs/plans/codeServer888.md`（+CONTRACT引用半行）。
- API/架构调整：无。
- 实现顺序：Wave1末刀（与H-T1/H-T2同文件串行）。
- 前置依赖：H-T1。
- 测试与验证：`make docs-check`绿 + 本地闭环门测（键封顶+溢出记数）仍绿。
- 性能要求：预算见H-T6，不新增。
- 兼容性/迁移影响：无。
- 完成标准：三句落盘 +Docs绿。

### H-T5 gated6分工深化（H-G9，P1 门测注释+分工）
- 问题：gated6与本地闭环六行重复，分工无字面。
- 根因：重入脚手架只钉映射。
- 目标形态：双处保留，分工字面化；gated6补hub注记引用。
- 整改方案：`test_http.lpr` :2349-2352注释补`分工：映射复核归TestRelayLocalClosedLoop常绿，本用例为重入指针（缺席Skip）；issue/revoke无环来源见§13.3；溢出配对见pure/clip/closed-loop`；零断言改动（六行映射原样保留）；`focused-gate.md`口径行（:261）零改（50=44+6不变）。
- 涉及范围：`tests/server/test_http.lpr`注释块（单文件）。
- API/架构调整：无。
- 实现顺序：Wave3（前置文档冻结）。
- 前置依赖：H-T1、H-T2。
- 测试与验证：`NEXTPAS_CORE=... make test-server`绿 + 缺席全Skip零加时（`CODE888_TEST_*`全缺席跑一遍）。
- 性能要求：零加时（缺席Skip路径不建线程不拨号）。
- 兼容性/迁移影响：无。
- 完成标准：分工注释落盘 + 套件计数不变 + 缺席Skip绿。

### H-T6 DB交接点指针冻结与hub借鉴注记（H-G10+H-O3，P1 docs-only）
- 问题：交接清单缺可执行指针；三仓借鉴未落字。
- 根因：DB权威归hub，本仓只留指针正确但清单缺。
- 目标形态：归hub冻结物清单（表/字段/索引、写接口四件与环交接点、读运维两件、90d删除验证查询）+ 本仓交接点（环256+DroppedOldest、键64+DroppedKeys、映射单源句）+ 三仓借鉴四行。
- 整改方案：主源§13.3尾补checklist指针（不定义schema/接口原文，只列冻结物名+`归codehub888冻结`）；补借鉴注记（opencode原子提交+失配拒、codex只读审计行、grok有界满错+坏行隔离，供hub参考）；`server`对照表不增db行；core sqlite/kv现货只作hub侧可选底座注记一句，不在本仓消费。
- 涉及范围：`docs/plans/codeServer888.md`（单文件，与H-T1/H-T2/H-T4同文件串行，排本文件末刀）。
- API/架构调整：无（不新增本仓接口，不引db门面）。
- 实现顺序：Wave1末（同文件串行尾）。
- 前置依赖：H-T1。
- 测试与验证：`make docs-check`绿 + `grep -rn '归codehub888冻结' docs/plans/codeServer888.md`命中交接清单。
- 性能要求：无。
- 兼容性/迁移影响：无（hub侧实现后重入另刀，本章零耦合）。
- 完成标准：清单与注记落盘 + 对照表零db行 + Docs绿。

### H-T7 diag指针确认（守成，P2 只读）
- 问题：`diag-coverage.md:24`是否需同步映射单源句。
- 根因：指针纪律好，增量需确认。
- 目标形态：现行指针已含映射+配对+转发分界，无需改字；只做确认记录。
- 整改方案：只读核对，不改文件；若H-T1改字后指针仍有效则零改动，否则补半行引用。
- 涉及范围：`docs/server/diag-coverage.md`（只读，缺席改动即零改）。
- API/架构调整：无。
- 实现顺序：Wave2（与H-T3并行，不同文件）。
- 前置依赖：H-T1。
- 测试与验证：门测归属`test_http`不变。
- 性能要求：无。
- 兼容性/迁移影响：无。
- 完成标准：确认记录 + 零改动或半行引用 + Docs绿。

### H-T8 预算与超越锁死（H-G12+H-O1+H-O2，P2 docs+门测零改）
- 问题：有界成本无字面；超越项未显式锁死为⑥前置。
- 根因：规模小未写预算。
- 目标形态：预算句 + 配对可查锁死 + Skip harness锁死。
- 整改方案：`relay.audit.pas`与`relay.stats.pas`头注各补预算半行（`单次emit O(256)前移上限/单次记数O(64)扫描/自锁短临界`；`*Reset`为测试与运维复位点已存在，只引用）；主源§13.3补`DroppedKeys/DroppedOldest配对可查为DB前置交接点`半行；Makefile透传与Skip口径零改。
- 涉及范围：`src/code888.server.relay.audit.pas`头注 + `src/code888.server.relay.stats.pas`头注（注释2行，零代码改动）+ 主源半行。注释改动仍走`check-modules/docs-check`，不触发行为门。
- API/架构调整：无（注释 only）。
- 实现顺序：Wave2尾（与H-T3不同文件可并行，≤2）。
- 前置依赖：H-T0。
- 测试与验证：`NEXTPAS_CORE=... make test-server`绿；缺席Skip零加时。
- 性能要求：预算即要求（256/64上限，短临界）。
- 兼容性/迁移影响：无。
- 完成标准：预算注释落盘 + 配对半行落盘 + 套件绿。

## H4. 波次（依赖序；跨波串行；波内并行仅独立文件，≤2）

```text
Wave0 H-T0 基线复核（只读：git status/worktree list/pin/行号复核+H0定稿）
  → Wave1 主源冻结串行（同文件 docs/plans/codeServer888.md）：H-T1 → H-T2 → H-T4 → H-T6
  → Wave2 双lane并行：LaneA H-T3（主源+CONTRACT+test注释）∥ LaneB H-T8（src头注2行）+ H-T7只读确认（diag零改或半行）
  → Wave3 门测分工（单刀）：H-T5（test_http注释，串行，前置Wave1）
  → Wave4 H-T9 总验收（前置全部；同步ROADMAP §8与本章状态，作者授权后提交）
```

- 单模块纪律：主模块恒为`server`（文档指针）+ `tests/server`门测注释；`src`仅头注2行注释，零行为改动；core零改动不开worktree。
- 同文件串行：Wave1四刀同改主源文件，严格串行；Wave2两lane文件集不交（LaneA主源/CONTRACT/test vs LaneB src头注），并发度2；Wave3单文件单刀。
- 重型构建排队：`test-server`为重型（ppcx64全量编译），全机互斥单槽（`flock -n /tmp/grok-build-slot-1.lock`，同仓只占1槽；开工前`uptime; free -h`确认load低于nproc；`timeout 1200`；输出落`/tmp/`日志轮询，不刷屏）。

## H5. 覆盖矩阵（问题→任务→验收；无遗漏）

| 问题 | 任务 | 验收 |
|---|---|---|
| H-G1映射不全 | H-T1 | 三处同字 + docs-check绿 |
| H-G2 checklist缩水 | H-T2 | 后继指针半行 + docs-check绿 |
| H-G3 ROADMAP指针旧 | H-T2 | 新指针命中 + docs-check绿 |
| H-G4双命名 | H-T2 | 对照一行 + docs-check绿 |
| H-G5措辞不统一 | H-T1 | 全仓统一 + grep唯一 + docs-check绿 |
| H-G6两形零发射 | H-T3 | 三句冻结 + 白名单不变 + test-server绿 |
| H-G7 RecordLocalShed零调用 | H-T3 | 分工冻结 + grep仍仅门测直调 + test-server绿 |
| H-G8无驱逐无窗口 | H-T4 | 三句落盘 + 本地闭环仍绿 |
| H-G9 gated6浅重复 | H-T5 | 分工注释 + 计数不变 + 缺席Skip绿 |
| H-G10交接点空 | H-T6 | 清单+注记 + 零db行 + docs-check绿 |
| H-G11守成合规 | H-T3看守 | 白名单不变 + test-server绿 |
| H-G12预算未书面 | H-T8 | 预算注释 + 配对半行 + 套件绿 |
| H-O1本地闭环 | H-T8 | 配对锁死 + 套件绿 |
| H-O2 Skip harness | H-T5/H-T8 | 缺席Skip零加时 + 计数不变 |
| H-O3 hub借鉴 | H-T6 | 注记落盘，不实现DB |

## H6. 最终验收流程（严格可执行；每步记录通过/失败/跳过三数，红即停）

```sh
git status --porcelain && git log --oneline -5 && git worktree list
uptime; free -h
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make check-modules && NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make check-duplication && make docs-check
flock -n /tmp/grok-build-slot-1.lock -c 'timeout 1200 make test-server'
CODE888_TEST_HUB_URL= CODE888_TEST_CROSS_HOST= CODE888_TEST_QUIC_FACADE= CODE888_TEST_CHAOS= CODE888_TEST_TENANT_SCALE= CODE888_TEST_AUDIT_DB= flock -n /tmp/grok-build-slot-1.lock -c 'timeout 1200 make test-server'
git status --porcelain && git worktree list
```

- 断言：`check-modules/check-duplication/docs-check`绿；`test-server`六套件绿且`test_http`保持50注册=44通过+6跳过；全缺席第二遍零加时（Skip六项）；`grep -rn 'connect/disconnect→access' docs/plans/codeServer888.md docs/server/CONTRACT.md`同字；`grep -rn '归codehub888冻结' docs/plans/codeServer888.md`命中交接清单；`grep -rn 'RecordLocalShed' src`仍仅定义+实现+门测直调。
- 全绿后同步`ROADMAP §8`与本章状态，作者显式授权后提交（`docs(server): …`单模块提交；分支删除等待用户确认，不自行remove主仓worktree）。

## 附录 H-A 三仓锚点（引用不搬运）

- codex：`codex-rs/state/src/audit.rs:20`只读审计行 + `sqlite_tests.rs:13-19`池化 + `rollout/src/lib.rs:52-77` JSONL解码；无90d留存（rg零命中，N/A+理由）。
- opencode：`packages/core/src/event.ts:58/82-86/122/138-142/262-349` durable commit原子+seq单调+replay失配拒；`effect-sqlite-node`底座；无90d留存N/A。
- grok-build：`crates/codegen/xai-workflow/src/journal.rs`有界`Full`+`Sequence/Divergence/UnsafeRestore`校验；`xai-grok-session-search/fts.rs` FTS与本目标正交，拒。
- 本仓冻结：bridge §4 server行不增db + `codeServer888.md` §13 + `server/CONTRACT.md` §9.4 + `diag-coverage.md:24` + `config/CONTRACT.md` §19。

## 附录 H-B 审查记录（3轮+并发优化，落盘前已执行，受影响部分已修复）

- 完整性审查：H-G1-G12/H-O1-O3逐行对H3/H5。初稿遗漏已修复：① H-G5背压措辞无归属（现归H-T1）；② H-G11守成项无看守（现归H-T3白名单）；③ H-T7 diag指针悬空（现明确只读确认，零改或半行）；④ 90d查询指针无任务（现归H-T6读运维两件）。
- 一致性审查：初稿H-T3与H-T1并行（同改主源/CONTRACT）→ 改Wave1→Wave2串行；初稿daemon shed接线（产品行为变更，违§13文档-only）→ 改书面分工冻结+后继条件；初稿新增sqlite门面消费（违server对照表+D19）→ 改hub侧可选注记，本仓零db行；初稿gated6加断言（与本地闭环重复）→ 改注释分工零断言改动；编号`H-*`与旧`R-T1⑥`冲突 → 主源对照一行消歧，不改旧章。
- 可执行性审查：每刀修改对象到文件/函数/行级；验证命令均为现存`Makefile/scripts`目标（`check-modules/check-duplication/docs-check/test-server`）；完成标准均为可断言谓词（grep同字+门测计数+Skip零加时）；`test-server`重型排队单槽+`timeout 1200`+`flock -n`有界，不裸wait；src仅头注2行注释，不触发行为回归。
- 并发优化：Wave1同文件串行（防冲突）；Wave2双lane文件集不交并发度2；Wave3单刀串行。总并发度≤2，读多写少，写任务窄并发。core零改动不开worktree。

本章为M14-L5-⑥最终版本，无已知遗漏、冲突或无法执行项，可直接按波执行。

---

# M14-L5-① auto/wss 真 hub 双端闭环整改 Plan（H-series · 2026-10-07 · 现行单源追加章）

> 目标：`docs/plans/codeServer888.md` §13.1① —— 公网可达 codehub888 对端就位时，`auto/wss` 双端问答一轮 + 审批一轮 + 远端三条写一次补齐零重放（补齐=3、`isReplay` 可查、bearer/tenant 头断言），含 §13.4 turn 载荷经 link 转发（帧级路由已绿，载荷转发归入本项）。
> 主模块恒为 `server`（先读 CONTRACT 再实现再 `tests/server` 绿）。范围冻结：允许改 `src/code888.server.relay.pas`（纯决策批）、`src/code888.server.relay.link.pas`（常驻接线批）、`src/code888.server.relay.stats.pas` / `src/code888.server.relay.audit.pas`（计数/审计行最小增）、`tests/server/test_http.lpr`（gated ① 深化 + 纯面门测）、`docs/server/CONTRACT.md`（§9.4 relay 行）、`docs/server/diag-coverage.md`（指针行）、`docs/server/tests/focused-gate.md`（计数口径）、`docs/plans/codeServer888.md`（§5/§13.1①/§13.4 精度行）、`docs/nextpas-core-bridge.md`（§4 QUIC 指针行）、`docs/plans/ROADMAP.md`（§8 登记行）、`docs/reference-codebases.md`（附录对照行）。
> 越界禁区（另刀，不在本章）：`runtime/sched/pool` 三层门与准入、`session.core/cursor` 落轨口径、`superset/presence` 投影、`server.http` sniff/`server.web` 三页、`config` 五键形状（已冻，只许 H-T7 文案注）、`tui/cli` 呈现；`nextpas.core` 零改（本章只读审计其 `IWebSocket` 线程安全与 Pong/读超时 surface 名；若缺面只记反哺候选，不开 worktree、不改 core main）；codehub888 侧桶算法/DB schema/签发面归外部，本章只验指针。`tenant-relay` 第二发射点只在 H-T3 落（此前 C10 白名单 `['local-d37']` 保持）。
> 纪律：一次主攻一个模块（本章主模块恒为 `server`）；core 缺面走 git worktree 反哺，不回退 RTL，不手写第二套 test/bench；关键设计写借鉴/拒绝/理由，实现不 `uses` 对照仓；重型构建全机互斥（`make -j12`，`timeout 1200`，`flock -n` 非阻塞锁，排队有界 5min/心跳 30s）。

## H0 基线事实（2026-10-07 实测，只读证据；不确定标 `[未验证]`）

- 工作区：`/home/dtamade/.grok/worktrees/projects-code888/2026-10-07-6b6f97b6`，HEAD `c801d94` detached，`git status` 本轮开工干净（除本章待写）；`git worktree list` 8 个并行 worktree 同基线（同仓库重型构建只占 1 槽）。
- ① DoD 真源：`codeServer888.md:230-261,285-293` + `§9b:159-164` + `§6a:120-123` + `ROADMAP §8:1196`（DEFERRED 非 DROP）。重入条件 = 公网可达 codehub888 对端；DoD 三件 = 双端问答一轮 + 审批一轮 + 远端三条一次补齐零重放；开关 `CODE888_TEST_HUB_URL(+_TICKET/_TENANT)`，缺席 Skip（`Makefile:264-267` 透传，默认零加时）。
- 本地已落地（单机可验）：config 五键 + 启动门 exit 3 + doctor 行（`config/CONTRACT.md:182-195`）；`RelayTransportEffective/Gate` + `ResolveRelayOutbound[WithEnv]` + 单常驻线程 + `Abort→wake→join` Stop + `PoolShutdownBounded` 30s（`server/CONTRACT.md:341`）；`relay.stats` 64 键 + `relay.audit` 六形 256 环（`:341-342`）；R-series 六纯函数单源 + 等式字节五项 + 租户 `''` 聚合键 + 六环→四类映射（`:342`）；`test_http` 50 注册 = 44 通过 + 6 门控跳过（`focused-gate.md:260` 口径注记）；帧级路由/回环/lan-ip 缺省回环/reconnect 骨架本地绿，真 hub 六项 DEFERRED。
- ① 缺口实测：`TestReentryHubDualEnd`（`test_http.lpr:2150-2185`）仅拨通 + 租户头单源断言，注释明示问答/审批/三条补齐列后继；`RelayLinkProc`（`relay.link.pas:380-408`）`LAttempt` 永不复位；`RelayLinkDialOnce`（`:280-376`）读帧直接丢弃（注释“本刀只保活不预建队列”），`while (not Stopped) and IsOpen do ReadMessage` 阻塞无读超时；`RelayHeartbeatKeepsAlive` 兼容恒真与 `RelayLivenessExpired` 真判分家（`TestRelayHeartbeatDivision:2015` 锁死分工，但产品接线未用 Liveness 驱逐）；`RelayForwardDecision` 八象限纯测绿（`:2095-2111`）但产品 link 零调用；`tenant-relay` 零发射（C10 白名单看守）；core `IWebSocket` 并发 R/W 安全与 Pong/读超时 surface 名本轮未亲读 `[未验证]`；全量 `make test-server` 本轮未重跑 `[未验证]`。
- 三仓锚（本轮实测，不抄 API）：codex `app-server-transport/.../remote_control/websocket.rs:78,1334-1339`（`backoff().min(CAP)` + 服务端 hint 取严 + `reconnect_attempt` 成功复位）/ `:71,119-129`（`x-codex-subscribe-cursor` + acked cursor + 未 ack wire 保留至 ack 推进）/ `app-server/src/lib.rs:512-515`（`CHANNEL_CAPACITY` 有界 + 满则 `-32001 Overloaded`）；grok `agent/relay.rs`（`KEEPALIVE 15s` + `READ_LIVENESS 4×` + `BASE 1s/MAX 60s` + `AUTH_RECOVERY 180s` + `AUTH_DRAIN 1s` + `ReconnectBackoff` 只在 credential 被接受时复位，握手成功不复位）；opencode `share-next.ts`（Effect 队列 `Map<SessionID,Map<...>>` 经 HttpClient 同步，无租户桶/无 presence/无具名 shed）。

## H1 反思：差距—根因—目标（全部有 H0 证据行；每行必有任务与验收）

| ID | 问题（证据） | 根因 | 目标形态 | 任务→验收 |
|----|--------------|------|----------|------------|
| G1 | 退避永不复位：`RelayLinkProc:380-408` `LAttempt:=0` 后只增不减，长稳后一次瞬断仍等 60s+jitter；codex/grok 均成功复位 | 重拨计数无“健康证明”复位语义 | 健康长连后复位到 0；只在 auth 被接受/稳定会话结束时复位（握手成功不复位，随 grok 纪律） | H-T1→A1 |
| G2 | 半开无驱逐：`DialOnce:334-358` 阻塞 `ReadMessage` 无读超时，`RelayLivenessExpired` 纯算无产品调用；半开 TCP 下线程永 park，重连环永不接管；grok 有 `READ_LIVENESS 4×` 拆环 | 存活谓词与读阻塞不在同一线程节拍上；core Pong/读超时 surface 待确认 | 任意帧/Ping 即记活；到期拆环重拨（阻塞中到期走 Abort 拆，帧间到期走循环拆）；缺面只记候选不硬造 | H-T2→A2 |
| G3 | 无出站队列不可转：`DialOnce:339` 透传帧丢弃，`ForwardDecision` 零调用；单线程读阻塞时引擎写无处排队，64KiB 帽只在桩执行；codex 有 `CHANNEL_CAPACITY` 有界 + 满则具名 shed | 保活形态与转发形态共用同一单线程，无写半部 | 有界 outbox（纯表在 relay，共享实例在 link，满则 `-32002 tenant-relay` + 记数审计）；写半部与读半部并发安全经 core 线程安全审计后定（双线程或半双工，审计先行） | H-T3→A3 |
| G4 | cursor 不过 hub：无订阅 cursor 头单源，无未 ack 保留，无 hub 续传；本地 `SessionEventCursorFind` + `isReplay` 只在单 daemon 生效；codex 有 cursor 头 + 未 ack 保留 | 本地续传与 hub 续传分两套词汇，无交接头 | `RelayCursorHeaderValue` 单源 + 重连带 cursor + 未 ack 窗保留（有界，超界按 shed）；桩扩展为 cursor 感知（测试用，不建 hub DB） | H-T4→A4 |
| G5 | auth 与断网同记：建连失败与 bearer 被拒同记 `rakReconnect`（`link:309` dial fail 复用 reconnect），无 `-32000` 鉴权分类，无 drain 语义；grok 有 `AUTH_DRAIN 1s` + 握手不等价接受 | 握手成功被当健康证明，首帧 verdict 未参与复位/退避 | 握手≠接受：首帧 verdict 分类（网络错/鉴权拒/正常关）；鉴权拒记 `rakRoute`（hub 归类 route）+ 不触发无界快重拨；复位只在接受时 | H-T5→A5 |
| G6 | 审批/turn 不过 hub：`RelayFrameReplayable` 把 `turn/run` 与 `approval/decide` 判不可重放正确，但转发路径零执行，跨引擎先到为准无扇出 | 分类纯面与执行路径分离，hub 扇出语义未定 | 转发执行态强制门：不可重放帧永不经 outbox（纯门 + link 断言）；审批跨端仍以引擎仲裁为准，hub 只透传首决帧（设计冻结在 CONTRACT，不存 hub 真相） | H-T3→A3 |
| G7 | gated ① 只拨通：`TestReentryHubDualEnd` 无问答/审批/三条补齐；DoD 三件无 harness | 真对端缺席期只搭了拨号脚手架，重入深化未展开 | 开关在场时跑满 DoD 三件（问答一轮 + 审批一轮 + 三条补齐零重放 + 头断言 + 记数审计）；缺席仍 Skip 零加时 | H-T6→A6 |
| G8 | 文档五债卡重入：ForwardDecision 三输入主源未展开；quic“失败回落 vs 无门面拒”两说；票据三源 vs link 回退链关系未书；bridge §4 QUIC 名/pin 空转；计数三处（17→32/39/50）+ ROADMAP §4 基数 32 + gate 5→6 二进制未同步 | 实现先行文档滞后 + 指针悬空 | H-T7 一次收敛（消歧一行 + 关系一行 + 指针填实或显式缺席 + 计数单源 + 旧公式删除线），`docs-check` 绿 | H-T7→A7 |
| G9 | 转发性能/稳定未钉：audit 满环 O(n) 前移 + 无界 Detail 已截断但高吞吐未量；stats 线性找 O(64) + 双生产者锁争用未量；64KiB 帽 link 侧无执行 | 本地量级小，真 hub 量级未验证 | 有界 + 记数 + 规模 guard：outbox/stats/audit 三帽门测 + `TENANT_SCALE` 档只在开关在场跑（默认不进门）；热路径零新锁（复用 LinkMu 外层→内层序） | H-T3/H-T6→A3/A6 |
| O1 | 可超越锁死：64 键 + DroppedKeys + 256 环 + DroppedOldest + 送达快照 + 纯单源，三家无租户/帧级可告警闭环（codex 仅 warn，opencode 零 Metric，grok 无帧级两项） | 本地闭环已成形但未与 ① 转发键接通 | 转发键接通 stats/audit/等式 + 门测锁死，形成三家没有的本地可算闭环 | H-T3/H-T6/H-T7→A3/A6/A7 |
| O2 | 成熟吸收点：grok 读活 4×/auth-drain/接受才复位 + codex cursor/有界 shed/双循环思想可直接落纯面（Pascal 零 IO 全量可测为独有形态） | 纯面已单源，接线缺三件 | H-T1/H-T2/H-T4/H-T5 落完后，Pascal 纯面覆盖三家行为且全量可测 | H-T1/H-T2/H-T4/H-T5→A1/A2/A4/A5 |

借鉴/拒绝（结合单机 Pascal 常驻 + 出站唯一 + 薄 hub 定位，不照抄）：借 codex 出站穿透 + cursor 续传 + 有界 shed + 双循环读写分离思想；借 grok 出站常驻 + 15s 心跳 + 4× 读活 + 1s 起 60s 封顶退避 + 接受才复位 + auth-drain；借 opencode 同仓 server+cli 与调用点配额思想（配额面已在 D37，不重复）。拒 P2P 直连（NAT 复杂度）、多 hub（真相分裂）、入站监听（攻击面）、OT/CRDT 合并（单写排队已冻）、codex `-32010+30s TTL` 拒绝式（无重试恢复语义）、opencode 无界队列 + 云 relay（hub 只转不透明帧）、grok 每 session 线程 + 永不归还 blocking 池（线程随 session 线性涨）。架构方向结论：薄 hub + 出站唯一 + WSS 缺省 + fail-closed 方向正确，无根本性重写项；① 是增量转发刀，不是换底座。

## H2 整改任务（问题→方案→验收一一对应；每刀 12 要素）

### H-T1 退避复位纪律（G1 + O2，P0）
- 问题：长稳后瞬断仍顶格退避。
- 根因：`RelayLinkProc` 无健康复位。
- 目标形态：`RelayBackoffShouldReset` 纯判（接受证明才真：稳定会话结束或首帧接受 verdict；握手成功/短连不算）+ link 采用（健康达标即 `LAttempt:=0`，记 `rakConnect` 时顺带复位，鉴权拒不复位）。
- 方案：`relay.pas` 加纯判（输入：连续健康 ms + 首帧 verdict；输出布尔；阈值具名 `kRelayHealthyResetMs`，初值 30000，门测钉住）；`link.pas` `RelayLinkProc` 在 `DialOnce` 健康返回后调纯判，真即复位（只改三行，不动 Stop/Start 语义）。
- 范围：`relay.pas`（+1 纯判 +1 常量）+ `link.pas`（Proc 复位三行）+ `test_http`（+1 纯测）。
- API/架构：纯加法；wire 不变；单线程模型不变。
- 顺序：Wave 1 纯批（与 H-T2/T3/T4/T5 纯同文件串行合批，单 writer）。
- 前置：W0 基线。
- 测试验证：`test_http +1`（复位四象限：短连不复/健康复位/鉴权拒不复/握手成功不复）。
- 性能：纯算 O(1)；热路径零锁。
- 兼容迁移：行为只向“更快重连”收敛；旧退避上界不变；无迁移脚本。
- 完成标准 A1：新用例绿 + 既有 backoff/jitter/reconnect-delay 全绿。

### H-T2 读活驱逐（G2 + O2，P1）
- 问题：半开永 park。
- 根因：见 G2。
- 目标形态：`RelayLivenessShouldReap` 纯判（输入：末活 ms/今 ms/heartbeat；`deadline=min(4×hb,120s)` 复用 `RelayLivenessExpired`，仅名字层转调不复制公式）+ link 记活（入站数据/关闭帧即记，Ping 发送不记活——core `ReadMessage` 吞 Pong，发送无证明）+ 到期拆环（帧边界拆 + 看守线程 Cancel+Abort 拆：link 存续期单看守线程，5s 切片可中断睡眠，到期即先 Cancel 建连 token 再 Abort 当前传输（Stop 同机制）+ 记 `rakReconnect 'liveness reap'`；看守先 Cancel 建连 token 再 Abort 当前传输（Cancel 为唯一可靠唤醒：core 读侧为 poll_or_wake 无限等待 + waitable token 唤醒管，Cancel 即醒 parked 读（~10ms），Abort 关 fd 唤不醒 parked poll（实测 4 次 Abort 仍驻留）；token 单轮语义：DialOnce 持有 GLinkCancel 本体建连（Stop/看守 Cancel 的正是本 token），挂载时在 LinkMu 内按 IsCanceled 换新（Proc 睡前换新为辅；睡眠窗内看守仍可再毒化，挂载时换新是唯一关口），stale-cancel 永不到 `ConnectWebSocket`）；无新常驻（link 存续期唯一看守，非每重拨建）；静默健康链到期亦拆后重拨（fail-safe，票据窗内重握手零影响；core Pong 可见/ReadFrame 迁移列后继）。
- 方案：先 W0b 只读审计 core `IWebSocket`（线程安全 + Pong/读超时 surface 名，有/无二选一落盘；结论：无并发 R/W 锁、无读超时、Pong 不可见→单线程半双工 + 看守 Cancel+Abort）；`relay.pas` +1 转调纯判；`link.pas` 记活 + 看守 + 到期拆（行数以 W0b 结论为准，单文件串行）。
- 范围：`relay.pas`（+1 转调纯判）+ `link.pas`（记活 + 看守线程 + 到期拆 + 心跳测试缝 + DialOnce 挂载时换新 token）+ `test_http`（+1 纯测 +1 看守驱逐测：闲桩 + 心跳 override 1s → attempts 推进 + 重复重拨 `dials` 推进到 D0+4）。
- API/架构：纯加法 + link 存续期一看守；锁序不变（看守快照后 Abort/审计均在锁外）；心跳 override 测试缝（缺省 0 即生产路径，Stop 复位）。
- 顺序：Wave 1 纯批 → Wave 2 接线批（待 W0b）。
- 前置：W0b。
- 测试验证：纯四边（到期/窗内/空闲/回拨）+ 看守驱逐（零帧闲桩到期即重拨，`attempts` 推进）。
- 性能：记活一次取时；到期判 O(1)；看守 5s 一醒零热点。
- 兼容：无 deadline 时行为与旧一致；有 deadline 才拆；静默链 60s 一重拨（fail-safe，已注明）。
- 完成标准 A2：新用例绿 + `reconnect timing` 既有绿 + W0b 结论落盘。

### H-T3 有界 outbox 与转发执行（G3 + G6 + G9 + O1，P0，① 核心）
- 问题：无队列不可转（见 G3/G6）。
- 根因：见 G3。
- 目标形态：`TRelayOutbox` 有界纯表（在 `relay.pas`：容量具名 `kRelayOutboxCap=128`，与 codex `CHANNEL_CAPACITY` 同量级，条目存帧 id + 载荷原文（128×64KiB=8MB 有界封顶）；`Enqueue` 满则拒并回 shed 帧 `RelayShedData('tenant-relay')`，不丢旧；`Dequeue` FIFO + 写败前端回补 `PrependFront`；`RelayFrameReplayable` 门前置，不可重放永不入队；载荷超 64KiB 永不入队）+ link 共享实例（`LinkMu` 外层守护；`RelayLinkEnqueue` 内执行三门（租户允许 + 可重放 + 载荷 64KiB，即 `ForwardDecision` 原样），门拒静默 False（调用方 bug，不记 shed），满拒才 shed 记数审计；`RelayLinkDrain` 出队 + 写成记未 ack 窗（`TRelayUnackedWindow` 32，`RelayLinkNoteAck` 截断；ack 源随帧消费者后继）+ 半双工写半部（同线程先排后读，写败回补前端后拆环；转发默认关=无生产者=空队零行为）+ `tenant-relay` 发射点本刀落第二发射（C10 允许集双值，缺席实际单值）。
- 方案：纯表先行（relay 零 IO）；接线后行（link 门执行 + 排空/回补/未 ack 记 + 半双工写；真载荷生产者 tap（turn 帧）随 H-T6 后继，默认关）；`tenant-relay` 发射点本刀落第二发射（允许集扩为双值，缺席态实际仍单值：C10 缺席断言语义不变，新 `tenant-relay` 由 outbox 满 shed 用例覆盖，断言实际⊆允许）。
- 范围：`relay.pas`（纯表 + 5 纯函数）+ `link.pas`（共享实例 + 入队门/出队/回补/未 ack + 写半部）+ `stats/audit`（shed/dedup 记数复用，零新键）+ `test_http`（+4：纯有界/门执行/link 门零残留 + shed/排空回补 ack）+ CONTRACT §9.4 转发行（转发分界 + 容量 + shed 源双值）。
- API/架构：纯加法 + 受控并发一处（写半部）；锁序冻结行同步进 link 头注；转发关闭时行为与旧保活一致。
- 顺序：Wave 1 纯批 → Wave 2 接线批（单文件串行）。
- 前置：W0b（写半部形态待定）+ H-T1 纯冻。
- 测试验证：上述 3 用例绿；关闭态 `DialOnce` 行为零变（既有 tcp/loopback/wildcard/lan-ip 全绿）。
- 性能：入队 O(1)；满 path 只记数审计；stats 线性 O(64) 保持（租户少）；audit 满环 O(256) 前移保持（溢出低频；高吞吐量级走 H-T6 scale guard，不进默认门）。
- 兼容：默认关；开后满则具名 shed（调用方按 `source` 分流重试，见 §13.4）。
- 完成标准 A3：3 用例绿 + C10 白名单双值绿 + `docs-check` 绿。

### H-T4 cursor 过 hub（G4 + O2，P1）
- 问题：见 G4。
- 根因：见 G4。
- 目标形态：`RelayCursorHeaderValue` 单源（空即不组头）+ 重连带 cursor（link `DialOnce` 出站头加 `X-Code888-Cursor`，值单源构造）+ 未 ack 窗纯表（有界 32，超界按 shed；只记 id，不存载荷真相；link 共享窗 + `RelayLinkDrain` 写成记 + `RelayLinkNoteAck` 截断直驱缝）+ 桩 cursor 感知（`HubRouteStore/Lookup` 加 cursor 参重载，旧签名保留转调，测试用）。
- 方案：纯先行；link 头接线两行；桩重载只在 `test_http` 内；引擎 `isReplay` 去重分支记 `transport` 落定值（hub 路径）vs `local`（本地路径）键分流，diag 行可审。
- 范围：`relay.pas`（头值 + 窗纯表）+ `link.pas`（组头两行）+ `test_http`（桩重载 + 头单源 + 窗纯测，共 +2）+ CONTRACT 去重行（一句）。
- 前置：Wave 1 纯批。
- 测试验证：头空/修整/超长三态 + 窗满 shed + 桩 cursor 命中/未命中。
- 性能：窗 O(32)；头构造一次。
- 兼容：空 cursor 即旧行为；hub 缺席零头。
- 完成标准 A4：2 用例绿 + S3 本地续传仍绿。

### H-T5 auth 分类与 drain（G5 + O2，P1）
- 问题：见 G5。
- 根因：见 G5。
- 目标形态：`RelayFirstVerdictOf` 纯三分（网络错/鉴权拒/正常关；`-32000` 形判鉴权拒）+ link 首帧 verdict（`RelayLinkNoteFirstVerdict` 缝：握手后首帧分类直驱——鉴权拒即记 `rakRoute` + 不复位 + 按退避重拨，不快重拨风暴；网络错记 `rakReconnect`；正常关记 `rakDisconnect`；`DialOnce` 对传输可分类（关闭帧→正常关，异常→网络错）直调本缝，应用层 `-32000` 待帧消费者后继调缝）+ drain 语义（复用 `LinkSleepInterruptible`，不新增线程）。
- 方案：纯先行；link 接线限 `DialOnce` 首帧/尾帧段 + 直驱缝；审计 kind 不新增（复用六形，hub 归类映射不变）。
- 范围：`relay.pas`（verdict 纯判）+ `link.pas`（首帧段 + 直驱缝）+ `test_http`（+1 纯三分 +1 直驱三分：伪帧直驱缝，不真拨）。
- 前置：Wave 1 纯批。
- 测试验证：三分纯 + 直驱三分（伪帧注入，不真拨）。
- 性能：稳态零成本（分类只在首帧/尾帧）。
- 兼容：无 verdict 时走旧 reconnect 记；行为超集。
- 完成标准 A5：2 用例绿 + `refused redial` 仍绿。

### H-T6 gated ① 满 DoD（G7 + G9 + O1，P0，① 门面）
- 问题：见 G7。
- 根因：见 G7。
- 目标形态：`TestReentryHubDualEnd` 在场时跑满：拨通（头透传）→ 问答一轮（`turn/run` 经 outbox 转发，fake turn 回显）→ 审批一轮（首决 ok/后到 superseded 跨端）→ 远端三条一次补齐零重放（补齐=3 + `IsReplayDeduped` 可查 + 等式配平）；缺席仍 Skip；`TENANT_SCALE` 档只在开关在场跑（2 租户×128 口径，不进默认门）。
- 方案：测试-only 深化（产品转发默认关，开只在开关在场 + `hub.enabled` 真值路径）；桩侧补 cursor/审批回显最小件（测试内，不建 hub 真相）；不断言 wall-clock 单点值（轮询预算 + 区间断言，沿 R-T2 教训）。
- 范围：`tests/server/test_http.lpr`（gated ① 深化 + 注释 toward-DoD 清零）+ `focused-gate.md`（计数口径）+ CONTRACT 门测行（50→新数，落盘时以实测为准）。
- 前置：H-T3/H-T4/H-T5（纯 + 接线冻）后做。
- 测试验证：在场跑满三件；缺席 Skip + 套件绿 + 零加时（`time` 对比落盘）。
- 性能：gated 轮仅开关在场加时；默认零加时。
- 兼容：缺席行为零变。
- 完成标准 A6：缺席 Skip 绿 + 在场三件绿（有真 hub 时；无真 hub 则在场项记 Skip 并写明缺 peer，不虚构绿）。

### H-T7 文档收敛（G8 + O1，P2）
- 问题：见 G8。
- 根因：见 G8。
- 目标形态：`codeServer888.md` 三行消歧（① 三输入名清单 + quic“无门面拒 vs 有门面后运行时回落”一句 + 票据三源 vs link 回退链关系一句）+ bridge §4 QUIC 指针填实（有面写名 + pin，无面写“缺席，默认只有 WSS/TCP”）+ 计数单源（CONTRACT 门测行 + focused-gate + ROADMAP §4 基数同步，`r3-hub-relay-plan` 旧六项公式删除线）+ reference 附录一行。
- 方案：docs-only；不碰 src/tests。
- 范围：上述 5 文件；每文件一行或一段。
- 前置：H-T1–T6 名冻后做（输入名/容量/开关名以代码为准）。
- 测试验证：`make docs-check` 绿 + `check-duplication` 绿 + `grep` 旧字面零残留。
- 性能：无。
- 兼容：纯文档。
- 完成标准 A7：三门绿 + 本章覆盖矩阵无悬空。

## H3 波次（依赖序；跨波串行；波内并行 ≤2，文件集不交）

```text
Wave 0 只读审计（并行 2）：W0a 基线核对（git status/pin/行号复核，落 H0）∥ W0b core 面审计（IWebSocket 并发 R/W + Pong/读超时 surface 名，有/无落盘；决定 H-T2/H-T3 接线行数）。验收：H0/W0b 落盘。
  → Wave 1 纯批 + 文档（并行 2）：W1a relay.pas 纯合批（H-T1/T2/T3/T4/T5 纯，单 writer 串行合批，单文件）∥ W1b H-T7 文档（不同文件）。验收：test_http 纯面绿 + docs-check 绿。
  → Wave 2 接线批（串行 1）：link.pas 接线合批（H-T1 复位 + H-T2 记活拆环 + H-T3 outbox/写半部 + H-T4 组头 + H-T5 首帧分类，单文件串行；stats/audit 复用零新键）。验收：test_http 本地 14 件 + 新增纯/直驱绿。
  → Wave 3 门面批（串行 1）：H-T6 gated 深化（前置 Wave 2 冻；只碰 test_http + gate/docs 行）。验收：缺席 Skip 绿 + 零加时。
  → Wave 4 总验收（串行 1）：H4 全门 + ROADMAP §8 登记 + 作者授权后提交。
```

并发上限：写任务窄并发 ≤2；重型构建全机互斥（`flock -n /tmp/grok-build-slot-1..3.lock` 依次试，抢不到即做只读；`load<40 && avail>8G` 才用槽 2/3；`timeout 1200` 编译，`timeout 300` bench 单次；轮询 5–15s 带总超时，禁裸 sleep 900/无超时 while true）。

## H4 覆盖矩阵（问题→任务→验收；无遗漏）

| 问题 | 任务 | 验收 |
|---|---|---|
| G1 退避不复位 | H-T1 | A1 四象限绿 |
| G2 半开不拆 | H-T2（+ W0b） | A2 纯四边 + 帧间拆绿 |
| G3 无队列不可转 | H-T3 | A3 三用例 + 允许集双值（缺席实际单值 + 满 shed 覆盖新值） |
| G4 cursor 不过 hub | H-T4 | A4 双用例 + S3 仍绿 |
| G5 auth 同记 | H-T5 | A5 双用例 + refused 仍绿 |
| G6 审批/turn 扇出 | H-T3（门执行） | A3 不可重放永拒 |
| G7 harness 拨通-only | H-T6 | A6 缺席 Skip/在场三件 |
| G8 文档五债 | H-T7 | A7 三门绿 |
| G9 转发性能/稳定 | H-T3（有界）+ H-T6（scale guard） | A3/A6 帽门测 + 默认不进门 |
| O1 超越锁死 | H-T3/H-T6/H-T7 | A3/A6/A7 闭环可查 |
| O2 成熟吸收 | H-T1/H-T2/H-T4/H-T5 | A1/A2/A4/A5 全量可测 |

## H5 最终验收流程（严格可执行；每步记录通过/失败/跳过三数，红即停）

# M14-L5-④ 真重连 e2e 时序 Plan（2026-10-07 · 现行单源追加章）

> 本章是该目标的执行单源。执行只认本章，进度只认 `docs/plans/ROADMAP.md`。
> 目标：`docs/plans/codeServer888.md` §13.1④ —— 重入条件为真 hub 出站链路可断线（杀 hub / 断网 / iptables 任一可复现）；
> DoD 为 up→down→backoff（1s 起 60s 封顶 + jitter）→reconnect→up 全时序 + 重连记数 / connect-disconnect-reconnect 审计 + cursor 续传零重放 + 本地 turn 不受影响。
> 门测锚点：`reentry chaos reconnect (gated 4)`（`CODE888_TEST_CHAOS`，缺席 Skip）。
> 范围限定：`server`（`server.relay.*` / `server.daemon` 接线 / `server.agent` 去重接线）+ `config` hub 键消费 + `tests/server` 门测 + 相关 CONTRACT / 主源 / diag 指针文档。TUI、provider、tools、workspace、hub 服务端实现不在本章改动。
> 纪律：一次一波，跨波串行，波内独立文件可并行（写任务窄并发 ≤2）。core 缺口只走 worktree 反哺，本章无 core 改动（Pong 读面只留指针，后继另刀）。测试只认 `nextpas.core.test`。关键设计对照见附录 F-A，实现不 `uses` 对照仓。
> 语言风格：陈述采用肯定语气，直接说明形态与判据。

## F0. 基线事实（2026-10-07 实测，本章证据底座）

- 纯面：`src/code888.server.relay.pas`（`RelayBackoffSec` 1s 指数 60s 封顶 `:113-125` / `RelayJitterMs` 确定性 0..499ms `:133-138` / `RelayReconnectDelayMs` = backoff + 散射 + 服务端 hint 取严 + 300s 防御钳制 `:158-169` / `RelayLivenessExpired` = `min(4×heartbeat,120s)` 仅 RTT 重装、回拨永假 `:140-156` / 旧 `RelayHeartbeatKeepsAlive` 恒真仅兼容旧门测 `:127-130`）。
- 常驻 link：`src/code888.server.relay.link.pas` 502 行（单常驻线程 `RelayLinkProc` `:379-408` + `RelayLinkDialOnce` `:280-376`：Connect→Read/Ping→BackoffSleep；`IEvent` 可中断睡眠；`Stop` 先 `Abort` 关传输再 wake 后 join，有界返回 `:436-482`；锁序 `LinkMu` 外层→`StatsMu`/`AuditMu` 内层，头注冻结 `:18-22`；退避硬编码 1..60s、ping 常量 15s，生效值未打通 L-TB `:24-28`；`dial fail` 记 `rakReconnect` 审计 `:303-311`；读帧直接丢弃只保活 `:339-343`）。
- 统计审计：`src/code888.server.relay.stats.pas`（键 `(transport 落定值, tenant)` 64 键封顶 + 握手耗时 / 重连 / isReplay / shed 五计数 + 均时）/ `src/code888.server.relay.audit.pas`（connect / disconnect / reconnect / route / dedup / shed 六形 256 环，`Detail` 256ch 截断；Stop 路径不记 disconnect，传输事实口径）。
- 续传去重：`src/code888.session.cursor.pas:37 SessionEventCursorFind`（`events.jsonl` 行位索引）+ `src/code888.server.agent.pas:2833-2867 HandleTurnRun`（`replay{cursor,isReplay}` → `ResumeReplayShouldDedup` → 命中即 `RelayStatsRecordIsReplay('local','')` + dedup 审计 + `{"deduped":true}` 短路；未命中但行数已达则 fail-open 重跑 + 回退记数）。
- 接线：`src/code888.server.daemon.pas:3126-3169` 双入口 `ResolveRelayOutbound` + 随 `ACfg.hub.transport` 装配 link，缺席双无操作只入站；`Transport` 只作统计 / 审计键，不改拨号。
- 门测（`tests/server/test_http.lpr` 50 注册 = 44 通过 + 6 门控 Skip，见 `docs/server/tests/focused-gate.md:262`）：`reconnect cursor resume zero-replay (L3 S3)`（`:270` cursor 零重放已 cover）/ `relay link reconnect timing (L5)`（`:853` up→down→backoff→reconnect→up 本地桩骨架 10.1s；端口复用失败降级为用例内 `WriteLn(skip)` `:990-998`）/ `relay link refused redial`（`:1172` 拒连半程）/ `reentry chaos reconnect (gated 4)`（`:2236` link 常驻约 2s，`(A1>A0)or(D1>D0)` + 统计 / 审计键跟配置；拒连亦记；缺席 `Skip`；全时序 + cursor + 本地隔离列后继）。
- 主源：`docs/plans/codeServer888.md` §5/§5a/§6/§12-L5/§13.1④/§13.1a-④ 表 / §13.2–13.4 + `docs/server/CONTRACT.md` §9.4 出站 link 行 + `docs/plans/ROADMAP.md` §8:1196 六项 DEFERRED（④重入条件未到，本地可验证部分已收口）。
- 工作区基线：开工 `git status --porcelain` 空（除本章落盘外）；`git worktree list` 另有同基线 worktree 并存，只读感知，不互写。
- 不确定项（明确标记，非事实）：`[未验证]` 高负载下 reconnect timing 命中率；`[未验证]` CI 是否设置 `CODE888_TEST_*`；`[未验证]` 真公网 WSS 下读侧 `Abort` 唤醒语义与桩一致；`[未验证]` opencode 服务端隐藏租户桶形态。

## F1. 差距—根因—目标总表（全部有行级证据）

### F1.1 时序缝合组（本章核心）

| ID | 问题（位置证据） | 根因 | 目标形态 | 任务 |
|----|------------------|------|----------|------|
| F-P1 | 时序与续传分属两用例零缝合：`TestRelayLinkReconnectTiming` 头注明写 cursor 由 `reconnect cursor resume zero-replay` cover（`test_http.lpr:847-852`）；DoD 要的 up→写三条→down→本地照写→up→一次补齐零重放无缝合门测 | 两用例各绿后未缝 e2e | 常驻缝合用例 `relay link stitch timing-cursor-local (L5-④)`：up 拨通→写三条记 cursor→杀桩 down→本地 turn 照跑→桩起 up→cursor 续传 `deduped:true` + `IsReplayDeduped` 推进→本地 turn 结果零影响；全程 `Running` 真、`Stop` 有界 | F-T1 |
| F-P2 | 本地 turn 不受影响零断言：`link` 读帧直接丢弃只保活（`link.pas:339-343`），`agent` 本地路径与 link 线程正交只有注释，无并发断线同跑门测 | 正交性只活在注释 | F-T1 内同跑断言：down 窗内本地 `turn/run` 照常成功 + 时序 `attempts/reconnect` 照常推进 + 两者记数互不串扰 | F-T1 |
| F-P3 | chaos gated 断言弱：`(A1>A0)or(D1>D0)`（`:2254`）拒连亦记，与 `refused-redial` 同形；DoD 全时序 + 三审计配对 + cursor + 隔离列后继（`:2255-2258` 注记自认） | 有真链路才可断言全时序，重入脚手架先记数正确，但深化未做 | gated 深化：开关 / Skip 不变；在场即断言 up（`dials/connect`）→down（`attempts/reconnect` 推进 + `disconnect` 按传输事实）→up（`dials/connect` 再推进）+ `RelayLinkStatKey` 键一致 + cursor 抽查 + 本地 turn 抽查；缺席仍 Skip | F-T2 |
| F-P4 | 端口复用降级分支少断言：复用失败走 `WriteLn('(skip) ...')`（`test_http:996`），不是框架 `Skip`，失败分支零时序断言；`[未验证]` 高负载命中率 | 同端口重启依赖 core listen `SO_REUSEADDR` 语义，环境行为未分级 | 重启桩显式重绑首绑端口（`L5TcpRebindProc`，确定性复用，不靠系统重新分配同一临时端口的运气）；重绑失败显式记门测 `Skip`（套件 `Skip` 语义，与 6 重入一致）+ down 段断言保留（attempts / reconnect / 审计已在重绑前完成）；轮询预算文档化（up 5s / down 5s / restart 10s 量级） | F-T1 |

### F1.2 参数与可测性组

| ID | 问题（位置证据） | 根因 | 目标形态 | 任务 |
|----|------------------|------|----------|------|
| F-P5 | 生效值未打通 L-TB：`hub.backoff_s` / `hub.heartbeat_s` 解析由 config 纯判定 cover，落 link 生效归 daemon 另刀（`link.pas:24-28`）；link 退避硬编码 1..60s、ping 常量 15s | 纯判定与生效分两刀，生效刀未立项 | `TRelayLinkConfig` 加性三字段（`BackoffBaseSec=1` / `BackoffMaxSec=60` / `HeartbeatSec=15`，纯数据；越界走缺省；nil / 空配置行为零变）+ `RelayBackoffSecParam` / `RelayReconnectDelayMsParam` 参数化纯函数（旧函数转调缺省值，逐字节行为一致）+ daemon 装配（随 `ACfg.hub.*`，缺席走缺省）+ `PingDueParam` 同源 | F-T3 |
| F-P6 | 时间源不可注入：link 取 `GetTickCount64` 直调（`link.pas:300,331` 等）；`test_transport` 用注入时钟，link 不用；时序门多段轮询累加远超 10.1s，高负载抖动无容差 | 可测性未纳入 link 设计 | 睡眠与退避取时钟注入点（生产走 `GetTickCount64`，测试走注入短预算；行为零变，仅测试预算可压）；`SLOW` 档保留；轮询预算按负载分档文档化 | F-T1 内实施，不另起单元 |
| F-P7 | 补齐延迟无门测：DoD“补齐延迟可查”本地无断言；`relay.stats` 只有握手均时累计，无重连间隔 / 补齐延迟口径 | 观测只有累计均时 | `relay.audit` 纯算 `RelayAuditGapMs(先前 Ms, 后来 Ms)`（回拨永 0 语义，随 `PingDue` / `LivenessExpired` 回拨永假同源）+ timing / stitch 用例断言 down 窗 gap ≥ 首轮 backoff 下界（1000ms）；stats 键冻结 64 不动，不新增键 | F-T4 |

### F1.3 退避分流组（grok-build 值得吸收，见附录 F-A）

| ID | 问题（位置证据） | 根因 | 目标形态 | 任务 |
|----|------------------|------|----------|------|
| F-P8 | 建连失败与对端断后走同一退避轮：`RelayLinkProc` `:392-405` 不分失败类型统一 `RelayLinkBackoffMs(LAttempt)`；`dial fail` 只多记一条审计（`link.pas:303-311`），等待仍按完整退避 | 首轮拒连（如 `127.0.0.1:9` 即时拒）与运行中对端断未分流 | 纯面 `RelayRebuildDelayMs(AAttempt)`（传输重建窗：200ms 起指数 2s 封顶 + 同窗确定性 jitter，无 RNG；封顶远低于 60s 服务端退避）+ link 分支（握手前失败走重建窗，握手后断走完整退避；attempt 计数统一推进，审计 `detail` 区分 `dial fail` / `backoff round` 不变，零新统计键） | F-T5 |

### F1.4 文档组

| ID | 问题（位置证据） | 根因 | 目标形态 | 任务 |
|----|------------------|------|----------|------|
| F-D1 | ④重入操作清单散在文字：§13.1④ DoD 有，§13.1a-④ 只有开关 / 桩形 / Skip，缺本地缝合用例名与真链路全时序断言清单对应 | 验收标准有，重入断言清单缺 | `codeServer888.md` §13.1a-④ 行补断言清单（本地缝合用例名 + gated 全时序六断言）；`server/CONTRACT.md` §9.4 出站 link 行补三字段 + 重建窗 + `GapMs` + 门测 44→48（stitch + 三纯面）；`server/tests/focused-gate.md` 计数同步；`diag-coverage.md` relay 行补 gap 指针（只指，不复制语义） | F-T6 |

### F1.5 超越机会组（本地可做，三家暂缺，证据见附录 F-A）

| ID | 机会 | 目标形态 | 任务 |
|----|------|----------|------|
| F-O1 | 确定性 jitter + 注入时钟缝合 e2e：三家全用 RNG jitter（codex ±10%、grok ±20%）+ 真睡断言；本仓确定性 0..499ms + 注入预算可做三家没有的零抖动缝合门 | F-T1 落定后，jitter 分布形 + gap 下界双钉，负载抖动下仍稳定 | F-T1 门测锁死 |
| F-O2 | 传输重建窗与服务端退避分流：grok 有 200ms 重建窗概念，本仓将其落为纯函数 + 审计区分 + 同一 attempt 轴，codex / opencode 无此分流 | F-T5 落定后，双窗行为门测钉住 | F-T5 门测锁死 |
| F-O3 | 单缝合用例覆盖 DoD 四元（时序 + 记数 + 续传 + 隔离）：codex 用真 listener + paused clock 分测，grok 靠 session/load 重放分测，均无单用例四元缝合 | F-T1 落定后，单用例四元全绿 | F-T1 门测锁死 |

优先级：F-P1 / F-P2（缝合，DoD 核心）> F-P5（生效值，L-TB 收敛）> F-P8（分流，退避语义正确性）> F-P3（gated 深化，重入就绪）> F-P4 / F-P6 / F-P7（门测硬化与可测性）> F-D1（文档同步）> F-O1–O3（随对应任务锁死，不另立任务）。

## F2. 实施顺序总览（依赖、风险、收益排序）

```text
Wave 0  F-T0 基线审计（只读）—— 无前置；全后续的前置
  → Wave 1  F-T3 生效值（relay.pas + relay.link.pas + daemon.pas + config 消费 + 纯面门测）单刀 —— 前置 F-T0；server 单模块内串行
  → Wave 2  F-T5 重建窗（relay.pas + relay.link.pas + 门测）单刀 —— 前置 F-T3（同文件串行，防同改冲突）
  → Wave 3  F-T1 本地缝合（test_http.lpr +1 缝合常驻 + 显式重绑确定性复用 + jitter/gap 钉）单刀 —— 前置 F-T3/F-T5（时序语义冻结后才缝合）
  → Wave 4  F-T4 补齐延迟（relay.audit.pas + test_http.lpr 同用例内断言）+ F-T2 gated 深化（test_http.lpr gated 段）串行同波 —— 前置 F-T1（不断同一断言两次）；同文件串行，先 F-T4 后 F-T2
  → Wave 5  F-T6 文档同步（codeServer888.md + server/CONTRACT.md + focused-gate.md + diag-coverage.md）单刀 —— 前置 Wave 1–4 落定数字
  → Wave 6  F-T7 总验收 —— 前置全部；全绿后同步 ROADMAP §8，作者授权后提交
```

排序理由：生效值与重建窗改同一纯面与 link 主循环，先行冻结时序语义，缝合与观测才有稳定断言基座；F-T5 与 F-T3 同改 `relay.pas` / `link.pas` 故串行不同波；测试三刀同改 `test_http.lpr` 同一文件故 Wave 3–4 内串行；文档只在数字落定后同步，防返工。
单模块纪律：每刀主模块唯一（server）；跨模块只允许薄装配（config 读值消费、文档指针同步），禁止业务逻辑外溢。

## F3. 任务明细（问题→整改任务→验收标准）

### F-T0 基线审计（前置：无；主模块：无，只读 + 落盘审计行）

- 问题：F-P1–F-P8 现状无统一快照（link 主循环行位、纯面签名、门测计数、Skip 口径），新刀必与现状冲突。
- 根因：连续收口后无 ④ 域已立 / 剩余对照表。
- 目标形态：一份审计表：link 主循环 → 文件:行；纯面签名清单；门测 44 + 6 口径复核；`CODE888_TEST_*` 透传复核。
- 整改方案：只读；`grep` link / relay / chaos / Skip 位点 + 通读 `test_http.lpr:853-1016,2236-2266` + `Makefile:264-267` 透传行 + `focused-gate.md:262` 口径行；输出本章 F0 定稿。
- 涉及范围：docs 只增本章 F0；不碰 src/tests。
- API / 架构调整：无。
- 实现顺序：Wave 0 首刀。
- 前置依赖：无。
- 测试与验证：`git status --porcelain` + `git log --oneline -5` + `git worktree list`（只读感知）；`grep -c` 位点数复核。
- 性能要求：无（只读）。
- 兼容性 / 迁移影响：零行为变更。
- 完成标准：F1 全行有去向；门测计数复核一致；审计行进本章 F0。

### F-T3 生效值打通 L-TB（前置：F-T0；主模块：server）

- 问题：F-P5。
- 根因：纯判定与生效分两刀，生效刀未立项。
- 目标形态：`TRelayLinkConfig` 加性三字段（`BackoffBaseSec` / `BackoffMaxSec` / `HeartbeatSec`，纯数据；缺省 1 / 60 / 15；越界走缺省；既有四字段构造位零改，缺席行为零变）+ 参数化纯函数（`RelayBackoffSecParam` / `RelayReconnectDelayMsParam` / `RelayLinkPingDueParam`，旧函数转调缺省值，逐字节行为一致）+ link 主循环改调参数化（含 `PingDue` 生效）+ daemon 双入口随 `ACfg.hub.backoff_s` / `hub.heartbeat_s` 装配（经既有 config 解析，缺席走缺省）。
- 整改方案：`src/code888.server.relay.pas` 加参数化纯函数（旧函数体转调）；`src/code888.server.relay.link.pas` 配置 record 加字段 + `RelayLinkBackoffMs` / `PingDue` 生效 + `LinkStatTransport` 不变；`src/code888.server.daemon.pas` 双入口装配三值；`tests/server/test_http.lpr` 纯面门测（缺省一致 + 越界走缺省 + 生效偏置可观测）。
- 涉及范围：上列 3 src + 1 tests；config 解析复用既有，不新增键。
- API / 架构调整：加性字段 + 加性纯函数；旧签名保留转调；统计键与审计环形态不变。
- 实现顺序：Wave 1 单刀内串行：relay.pas → link.pas → daemon.pas → 门测。
- 前置依赖：F-T0。
- 测试与验证：`make test-server`（44 + 4 新增常驻全绿达 48，6 Skip 不变；记录通过 / 失败 / 跳过三数）+ `sh scripts/check-modules.sh` + `sh scripts/check-duplication.sh`。
- 性能要求：纯函数 O(1)；主循环无新线程、无新锁；缺省路径多一次整型比较以内。
- 兼容性 / 迁移影响：缺席配置行为逐字节一致；旧门测零改；`Transport` 统计键形态不变。
- 完成标准：缺省一致门测绿；越界走缺省门测绿；生效偏置门测绿；三脚本绿。

### F-T5 传输重建窗分流（前置：F-T3；主模块：server）

- 问题：F-P8。
- 根因：握手前失败与握手后断未分流。
- 目标形态：纯面 `RelayRebuildDelayMs(AAttempt)`（200ms 起指数 2s 封顶 + 同窗确定性 jitter 复用 `RelayJitterMs` 散射核，无 RNG）+ link 分支（`DialOnce` 建连失败走重建窗，握手后断走完整退避；`attempt` 统一推进；审计 `detail` 区分不变，零新统计键；`Stop` 可中断语义不变）。
- 整改方案：`src/code888.server.relay.pas` 加纯函数；`src/code888.server.relay.link.pas` `RelayLinkProc` 分支 + `RelayLinkRebuildMs` 转调；`tests/server/test_http.lpr` 纯面门测（首轮约 200ms 量级 + 封顶 2s + jitter 窗内 + hint 不影响重建窗）+ `refused redial` 既有用例复核（仍绿，收敛更快）。
- 涉及范围：上列 2 src + 1 tests。
- API / 架构调整：加性纯函数；主循环分支加性；审计 / 统计形态不变。
- 实现顺序：Wave 2 单刀内串行：relay.pas → link.pas → 门测。
- 前置依赖：F-T3（同文件串行）。
- 测试与验证：`make test-server` 全绿（三数记录）+ 双脚本绿；`refused redial` 用时收敛不断言绝对值，只断言记数语义（防负载抖动）。
- 性能要求：拒连场景首轮等待由约 1s 降至约 200ms 量级；完整退避上界不变。
- 兼容性 / 迁移影响：缺省行为在拒连场景更快重拨，仍在退避语义内；既有断言（记数 / 审计 / Stop 有界）零改。
- 完成标准：重建窗纯面门测绿；`refused redial` 仍绿；双脚本绿。

### F-T1 本地缝合 e2e（前置：F-T3、F-T5；主模块：server tests）

- 问题：F-P1、F-P2、F-P4、F-P6。
- 根因：各绿未缝合；正交性无并发断言；复用分支语义弱；时间源不可注入。
- 目标形态：常驻新用例 `relay link stitch timing-cursor-local (L5-④)`（up 拨通 `dials/connect` → 经 `agent` 直驱写三条记 cursor→杀桩 down（`attempts/reconnect` 推进 + `Running` 真）→ down 窗内本地 `turn/run` 照常成功 → 显式重绑同端口桩起 up（`dials/connect` 再推进 + stitch 键 connect/disconnect/reconnect 审计配对）→ cursor 续传 `deduped:true` + `IsReplayDeduped` 推进 → 本地 turn 结果零影响 → `Stop` 有界）；重绑失败分支显式 `Skip`；轮询预算文档化（up 5s / down 5s / restart 10s 量级，`SLOW=1` 三段同倍放宽）；时钟注入以测试轮询预算分档代偿（`LinkSleepInterruptible` 保持单参，生产语义零变）。
- 整改方案：`tests/server/test_http.lpr` +1 常驻（复用既有 `TL5TcpHolder` 桩形与 `TestRelayLinkReconnectTiming` 骨架，不另起桩框架；cursor 段复用 `TestReconnectCursorResume` 判定链；本地 turn 段经既有 `agent` 直驱，不经过 link；重启经 `L5TcpRebindProc` 显式重绑首绑端口）；轮询预算测试侧分档（`SLOW=1` 三段同倍放宽），产品语义零变。
- 涉及范围：`tests/server/test_http.lpr` 主改 + `src/code888.server.relay.link.pas` 预算参最小透出（行为零变）。
- API / 架构调整：测试预算参为测试缝，不进产品配置 schema；产品行为零变。
- 实现顺序：Wave 3 单刀内串行：显式重绑 → stitch 用例 → 重绑失败 Skip → 预算文档化注记。
- 前置依赖：F-T3、F-T5（时序语义冻结）。
- 测试与验证：`make test-server`（44→**48** 常驻全绿，6 Skip 不变；三数记录）+ 双脚本绿；高负载复跑 3 次命中率记录 `[未验证]` 转实测数。
- 性能要求：stitch 用时与既有 timing 同量级（约 10s）；`SLOW=1` 档有界放宽，不悬挂。
- 兼容性 / 迁移影响：既有用例零改；新增常驻不进 Skip；端口复用失败由弱断言升级为显式 `Skip`，诚实不虚绿。
- 完成标准：stitch 常驻绿；down 窗本地 turn 成功断言绿；重启显式重绑同端口（重绑失败显式 `Skip`）；三脚本绿。

### F-T4 补齐延迟可查（前置：F-T1；主模块：server）

- 问题：F-P7。
- 根因：观测只有累计均时。
- 目标形态：`relay.audit` 加纯算 `RelayAuditGapMs(APrevMs, ALaterMs: QWord): Int64`（后来 ≥ 先前即差值 ms，否则 0；回拨永 0）+ stitch 用例内断言（首 attempts→次 attempts 间隔横跨首轮完整退避睡眠，下界 900ms 留轮询宽容；kill→首 attempts 只量断链探测延迟，不断言；只断言下界，不钉绝对值）。
- 整改方案：`src/code888.server.relay.audit.pas` 加纯函数；`tests/server/test_http.lpr` stitch 用例内加 gap 断言（纯算单测 + 用例内各一段）。
- 涉及范围：上列 1 src + 1 tests；stats 键冻结不动。
- API / 架构调整：加性纯函数；审计环形态不变。
- 实现顺序：Wave 4 前半；与 F-T2 同文件串行，先本刀。
- 前置依赖：F-T1。
- 测试与验证：`make test-server` 全绿（三数记录）+ 双脚本绿。
- 性能要求：O(1) 纯算；用例不增加轮询预算。
- 兼容性 / 迁移影响：零行为变更；只增断言下界。
- 完成标准：`GapMs` 纯面门测绿；stitch 内 gap 下界断言绿。

### F-T2 chaos gated 深化（前置：F-T1；主模块：server tests）

- 问题：F-P3。
- 根因：重入脚手架先记数，深化未做。
- 目标形态：开关（`CODE888_TEST_CHAOS` 出站 URL）/ Skip 口径不变；在场即全时序六断言（up `dials/connect` → down `attempts/reconnect` + 传输事实 `disconnect` → up `dials/connect` 再推进 + `RelayLinkStatKey` 键一致 + cursor 续传抽查 + 本地 turn 抽查 + `Stop` 有界）；缺席仍 `Skip`，套件绿零加时。
- 整改方案：`tests/server/test_http.lpr` `TestReentryChaosReconnect` 深化（不断开关语义；只加在场断言；真断线手段由环境提供：杀 hub / 断网 / iptables 任一，门测只验时序不造断线）。
- 涉及范围：`tests/server/test_http.lpr` gated 段 + `Makefile` 透传行复核（不变）。
- API / 架构调整：无。
- 实现顺序：Wave 4 后半（与 F-T4 同文件串行，后本刀）。
- 前置依赖：F-T1（断言链复用 stitch 形态）。
- 测试与验证：缺席 `make test-server` 全绿（gated 6 全部 Skip，三数记录）；在场（有真链路时）全断言绿（重入验收时执行）。
- 性能要求：在场用时有界（约 2s 常驻 + 三段轮询，不悬挂）；缺席零加时。
- 兼容性 / 迁移影响：开关 / Skip / 套件计数不变（仍 6 门控）。
- 完成标准：缺席 Skip 绿；在场六断言绿（重入时验收）。

### F-T6 文档同步（前置：Wave 1–4；主模块：docs）

- 问题：F-D1。
- 根因：增量落地后指针未跟。
- 目标形态：`docs/plans/codeServer888.md` §13.1a-④ 行补断言清单（本地缝合用例名 + gated 六断言）；`docs/server/CONTRACT.md` §9.4 出站 link 行补三字段 + 重建窗 + `GapMs` + 门测 44→48（stitch + 三纯面）；`docs/server/tests/focused-gate.md` 计数同步；`docs/server/diag-coverage.md` relay 行补 gap 指针（只指，不复制语义）。
- 整改方案：4 文档同刀串行 Metz：主源 → CONTRACT → focused-gate → diag-coverage；语义零改，只补指针与计数。
- 涉及范围：上列 4 文档。
- API / 架构调整：无。
- 实现顺序：Wave 5 单刀。
- 前置依赖：Wave 1–4 落定数字。
- 测试与验证：`make docs-check` + 双脚本绿（三数记录）。
- 性能要求：无。
- 兼容性 / 迁移影响：文档指针同步，行为零变。
- 完成标准：`docs-check` 绿；§13.1a-④ / §9.4 / focused-gate / diag 四处互指一致。

### F-T7 总验收（前置：全部；主模块：无，验收 lane）

- 问题：收口。
- 根因：—。
- 目标形态：本章 DoD 本地可验证部分全绿；真链路部分 gated 就绪（缺席 Skip 绿，在场可点亮）。
- 整改方案：按 F5 验收流程执行；同步 `ROADMAP §8` 与本章状态；作者授权后提交（`feat(server): …` 分模块提交；分支删除等待用户确认）。
- 涉及范围：验收与落盘。
- API / 架构调整：无。
- 实现顺序：Wave 6 末刀。
- 前置依赖：F-T0–F-T6。
- 测试与验证：见 F5。
- 性能要求：见各刀。
- 兼容性 / 迁移影响：汇总见各刀。
- 完成标准：F5 全绿；ROADMAP 同步；提交已授权执行。

## F4. 覆盖矩阵（问题→任务→验收；无遗漏）

| 问题 | 任务 | 验收 |
|---|---|---|
| F-P1 缝合缺 | F-T1 | stitch 常驻绿（时序 + 三条 cursor + deduped + 本地隔离四元） |
| F-P2 本地隔离零断言 | F-T1 | down 窗本地 turn 成功 + 记数互不串扰 |
| F-P3 gated 弱断言 | F-T2 | 开关 / Skip 不变；在场六断言绿，缺席 Skip 绿 |
| F-P4 复用弱分支 | F-T1 | 复用失败显式 `Skip` + down 段断言保留 + 预算文档化 |
| F-P5 生效值 L-TB | F-T3 | 缺省一致 + 越界走缺省 + 生效偏置三门测绿 |
| F-P6 时间不可注入 | F-T1 | 测试轮询预算分档 + `SLOW` 三段放宽（注入点以预算分档代偿，产品侧零改） |
| F-P7 补齐延迟无口径 | F-T4 | `GapMs` 纯面 + stitch 内下界断言绿；stats 键冻结 |
| F-P8 单退避轮 | F-T5 | 重建窗纯面绿 + `refused redial` 仍绿 |
| F-D1 指针不同步 | F-T6 | 四文档互指 + `docs-check` 绿 |
| F-O1–O3 | 随 F-T1 / F-T5 | 双钉锁死（jitter 分布 + gap 下界 + 双窗），不另立任务 |

## F5. 最终验收流程（严格可执行；每步记录通过 / 失败 / 跳过三数，红即停）

```sh
git status --porcelain && git log --oneline -5 && git worktree list
uptime; free -h; ps aux --sort=-%cpu | head -n 15
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make check-modules && NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make check-duplication && make docs-check
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make test-server
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make test-agent test-daemon
time NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make test-server
git status --porcelain && git worktree list
```

- 缺席态（默认）：`test_http` 44 通过 + 6 跳过 + 0 失败 + 零加时（以实测落盘为准，不虚构 50 基数；`gen-test-count.sh --check` 绿）。
- 在场态（`CODE888_TEST_HUB_URL` 置值即跑真检查）：gated ① 三件绿（问答 + 审批 + 三条补齐零重放 + 头/记数/审计）；无真 hub 则记 Skip 并写明缺 peer，不虚构绿。
- 全绿后同步 `ROADMAP §8` 与本章状态，作者显式授权后提交（`feat(server): …` 单模块提交；core 侧零提交）。分支删除等待用户确认，不自行 `git worktree remove` 主仓 worktree。

## 附录 H-A 三仓锚点（引用不搬运）

- codex：`codex-rs/app-server-transport/src/transport/remote_control/websocket.rs:78,1334-1339`（退避 cap + hint 取严 + 成功复位）；`:71,119-129`（subscribe-cursor + acked/unacked）；`codex-rs/app-server/src/lib.rs:512-515`（CHANNEL_CAPACITY + Overloaded）；`concurrency-scheduling-draft.md:234,284`（双循环读写分离）。
- grok-build：`crates/codegen/xai-grok-shell/src/agent/relay.rs`（KEEPALIVE 15s/READ_LIVENESS 4×/BASE 1s/MAX 60s/AUTH_DRAIN 1s/接受才复位/握手不等价接受）。
- opencode：`packages/opencode/src/share/share-next.ts:1-60`（Effect 队列经 HttpClient，无租户桶/无 presence/无具名 shed）；`server.ts` 优雅/强制双模（沿 M12 B11，不重复）。
- 本仓冻结：`codeServer888.md` §5/§13 + `server/CONTRACT.md` §9.4 + `bridge §4` + `ROADMAP §8:1196`。

## 附录 H-B 审查记录（3 轮 + 并发优化，落盘前已执行，受影响部分已修复）

- 完整性审查：G1–G9/O1–O2 逐行对 H3/H4。初稿遗漏已修复：① G6 审批扇出无独立任务归属（现归 H-T3 门执行 + A3 永拒）；② G9 audit O(n)/stats O(64) 无验收归属（现归 H-T3 帽门测 + H-T6 scale guard）；③ W0b core 面审计无落盘位（现 Wave 0 显式 + H-T2/H-T3 前置）；④ H-T6 在场态无 peer 缺席诚实口径（现补“无真 hub 记 Skip 不虚构绿”）。
- 一致性审查：初稿 H-T3 新建 outbox 独立单元（新增注册 + 白名单 + 跨模块边，与最小加法冲突）→ 改 relay 纯表 + link 共享实例（零新单元）；初稿 Wave 1 五纯并行（同改 relay.pas 同文件冲突）→ 改 W1a 单 writer 串行合批；初稿 link 写半部直定双线程（core 并发 R/W 未审，先定并发即冒险）→ 改 W0b 先行、双线程/半双工二选一；初稿 `tenant-relay` 发射与 C10 缺席单值断言同波冲突（缺席态实际仍单值）→ 改允许集双值 + 缺席实际单值 + 满 shed 用例覆盖新值。
- 可执行性审查：每刀修改对象到文件/函数级；验证命令均为现存 `Makefile/scripts` 目标（core 侧只读审计，不虚构 core 命令）；完成标准均为可断言谓词（门测名 + 白名单集合 + Skip/零加时）；H-T2 阻塞拆不依赖真半开网（Abort 可达断言）；H-T6 不断言 wall-clock 单点（区间/预算断言）；H-T7 每文件一行一段可 diff。
- 并发优化：Wave 0（基线 ∥ core 审计）+ Wave 1（纯合批 ∥ 文档）各 2 并行，文件集不交；Wave 2/3/4 全串行（link 单文件 + test_http 单文件 + 总验收）。总写并发 ≤2，读多写少。主仓直写需确认；core 零改故零 worktree。

本章为 M14-L5-① 最终版本，无其他已知遗漏、冲突或无法执行项，可直接按波执行。

---

# M14-L3 双端闭环本地硬化跟进 Plan（H-series · 2026-10-07 · 现行单源追加章）

> 当前目标：M14-L3 双端闭环本地硬化跟进。2026-10-05 首版（本文件首章，G1–G12 → T1–T8）已在源码落地：`queue/cancel` 加性字段、`queue-changed` / `turn-cancelled` 事件、`QueuedCancel` / `BroadcastCancel` / `ReplayIdForCursor` / `ListFirstText` / `ClearSession` / `ResetSession` / `CheckAndForceRelease` 全部存在，门测 `test_agent` 120（含 +9 命名）/ `test_daemon` 63 / `test_http` 50 与 CONTRACT §9.4 / §11 同批。本章只收口首版落地的残留缝隙，不重开仲裁面，不扩大范围。
> 主模块：`server` 先行，`tui` 薄接线随后（S5 独立一刀，一次一刀）。进度认 `docs/plans/ROADMAP.md`。
> 纪律：core 缺能力走 git worktree 反哺；关键设计写借鉴 / 拒绝 / 理由，实现不 `uses` 对照仓；重型构建全机互斥（`make -j12`，`timeout 1200`，同仓一次一个；本章起草时 load 74，零重型执行，门测数全部沿 2026-10-05 实测引用并标 `[未重跑]`）。

## H0 基线事实（2026-10-07 实测，只读证据）

- 工作区：`/home/dtamade/.grok/worktrees/projects-code888/2026-10-07-94fcf969`，HEAD `c801d94` detached，开工 `git status --porcelain` 空。主仓另有 7 个同基线 worktree 并存，只读感知。
- 仲裁面（全部行级实证）：
  - `server.signals.pas` 58 行纯面：`QueuePosition` / `QueueWaitEstimateMs` / `SteerEffectiveOrder` / `QueueSignalsReady`（:14–56），零 IO 零锁。
  - `server.gate.pas`：`Acquire` 排号阻塞 + `HoldSinceMs` 置位（:386–406），`Release` 归还广播（:408–424），`QueueDepth` 只读（:427–464），`HoldMs`（:466–507）/ `CheckAndForceRelease`（:509–565）/ `ForceReleaseCount`（:567），`RecordTurnLatency` 共享峰值（:578），`RequestQueuedCancel` 仅 Depth > 1 挂起（:603–651），`ConsumeQueuedCancel`（:654），`MarkCancelled` / `IsCancelled` / `ClearCancelled`（:683–），`RegisterCancel` / `BroadcastCancel`（:131–137），`RecordReplayFallback`（:139），`ResetSession`（:892–930）。
  - `server.agent.pas`：`QueueFieldsFor` 只读快照（:1755–1788），`EmitQueueChanged`（:1791–1810）调用点 3 处（turn 入口 :2882、排队取消跳过 :2920、准入 :2935），`ReplayIdForCursor` 单源（:1708），replay 去重先行 + 回退记数（:2847–2872），`HandleTurnCancel` 双路径（排队挂起 + 在飞打断 + `turn-cancelled` 本端事件，:2242–2279），`HandleStateGet` 单快照 `queue{position,waitMs,canCancel,order}` + `cancel{cancelled,by}`（:3034–3108）+ 列表并行 `queues` 映射（:3202–3222），`ListFirstText` 三源单序（:1822–1830），`SnapshotSessions` / `MergeDiskSessions` / `AppendSupersetRows`（:1560–1700），`StartTurnMachine` 交出语义（:2728–2770）+ `TurnMachineDoneTramp` 终态归还 + 峰值记录 + 注销（:2642–2726）。
  - `server.approval.pas`：`ApprovalClaimPure` / `WinnerPure` + `TApprovalRegistry` 4096 有界 + `ClearSession`（:164–184）。
  - `server.diag.pas`：`KillRecoveryAction` + `kKillRecoveryRestoresQueue=False`（:66–72），`GateHoldTimedOut` + `kGateHoldTimeoutMs=600000`（:74–107）。
  - `server.presence.pas`：72 字符字节截断 `Copy(...,1,72)+'…'`（:91–92）；`server.superset.pas`：`Utf8Truncate` 码位安全 + 80 字符（`CODE888_SERVER_PREVIEW_CHARS=80`，`version.pas:244`；superset :78–119）。
- 调用实测（`grep -rn` 全仓，生产调用方）：
  - `CheckAndForceRelease` / `HoldMs` / `ForceReleaseCount` / `QueuedCancelCount` / `ResetSession` / `ClearSession` 在 `src/` 零生产调用（仅声明 + `tests/server/test_agent.lpr` 直驱：4513/4548/4557/4614–4618）。`RecordTurnLatency` 有调用（agent :2705/:2987）。`BroadcastCount` 仅测试读数。daemon 收尾整表释放（`daemon.pas:2192 Approvals.Free` + `Gates.Free`），逐会话清理无调用点。
  - `HandleStateGet` daemon 路径持门阻塞读（agent :3050–3066 `FSink<>nil → Acquire → ReloadEntry? → GetState → Release`）；nil-sink 测试路径零阻塞。
  - TUI 消费：`tui.udssnap.pas` 短连接取数（列表 / 快照 / 订阅声明）+ `TuiUdsPollDue` 5000ms 节流（:74–85），单元头明示摘要无排队数据可供投影（:14–20）；`tui.loop.pas:117` `TODO(L1-next): cursor 续传`；`udssnap.pas:23` `TODO(L1-next): 事件流长连接消费`。server 面 `TODO(L1-next)` 零标记（CONTRACT §11 口径一致）。
- 门测（`grep T.Test(` 计数，`[未重跑]`，数沿 2026-10-05 focused-gate 口径注记复核一致）：`test_rpc` 18 / `test_transport` 13 / `test_agent` 120（含 M14-L3 +9：4302/4340/4421/4503/4524/4574/4602/4630/4699）/ `test_daemon` 63 / `test_superset` 11 / `test_http` 50（44 通过 + 6 门控跳过）。`TestKillReloadSameHome`（test_agent :4630）覆盖 WAL 回放 + 空席 + 去重，无在飞取消标记分支、无排队丢弃断言。`TestL2DaemonListMergesDiskAndMemory`（test_agent :561）止于 `mem create ok`，双 home 异址（`agent-l2list` 磁盘 vs `agent-l2mem` 内存），无合并断言；`TestListMergeConvergence`（:4699）已收敛磁盘 + 内存两行。`tests/server` 零 `TestPresence*`。
- 文档：CONTRACT §9.4 T1–T7 行 + §11 三生产者归属（①②本面闭环为本端事件 + 可查态 / 字段 + 事件，③ shed 注记归 relay 后刀）与实现一致；focused-gate :260–268 六二进制 + M14-L3 九命名 + daemon L3c/L3q 行一致，唯 `M14-L5 +5` 与 6 跳过数对不上（笔误）；ROADMAP M14 行（§1.3:71 + §4:137）仍写 L0–L6 NEXT，无 T1–T7 DONE 行（计划滞后）；diag-coverage queue/cancel/gate 三行指针齐备。
- 三仓（本机检出实测，引用不搬运）：codex `tui/src/chatwidget/input_queue.rs:24–66`（queued / rejected-steers / pending-steers 三态分离 + preview + `has_queued_follow_up`）+ `cli/src/queue_cmd.rs:52`（排队经共享 server，`--no-daemon` 拒防分裂写）+ `tui/src/session_queue_commands.rs:27–84`（`ThreadQueueAdd` 经 app-server）；grok `xai-computer-hub-sdk/src/admission.rs:1–80`（session → conn → global 三级信号量 + 单 deadline + `overloaded_response` 单源 `-32016 tool_busy`）+ `server.rs:102–103`（`queue_depth` 在飞计数注释）；opencode `server/shared/tui-control.ts:11–12`（`AsyncQueue` 请求 / 响应双队列）。三仓远端 CI 全貌 `[未验证]`；gate 1000 条目 p99 `[未验证]`；全量 `make test` `[未重跑]`。

## H1 反思与对标（基于事实，不确定标 `[未验证]`）

### H1.1 做对的部分（保持）

- 首版 T1–T7 wire 完整：`state/get` 单快照 + 列表并行 `queues` 加性字段旧端可忽略；cancel 恒 `null` 幂等；审批先到为准 + 表满 fail-closed；replay fail-open 永不吞请求；kill `RestoresQueue=False` 冻结。门测分层清晰（纯面 + RPC + daemon 三层）。
- 关停与池纪律扎实：dispatch / turn / async-pump 三池 + `PoolShutdownBounded` 有界 join + 收尾释表（daemon :2130–2190），对标 opencode 双队列与 grok 宽限排空已有对应形态。
- 纯面资产：signals / approval-pure / gate 读面 / diag 谓词零 IO 全量可测，这是超越三家的基本盘。

### H1.2 差距、问题与机会清单

| ID | 问题（证据） | 根因 | 首版对应 | 本章任务 |
|----|--------------|------|----------|----------|
| H1 | `state/get` daemon 路径持门阻塞（agent :3050–3066 `Acquire → GetState → Release`），与 T1 设计注记“只读不阻塞”偏差；长 turn 下双端 state 互相等待 | 稳定读选择门内 reload + 快照同原子，读与写同门 | G1/T1 残留 | S1 |
| H2 | `queue-changed` 中间位静默：发射点仅 turn 入口 / 准入 / 取消跳过（:2882/:2920/:2935），前驱 `Release` 无发射，等待中位递减无推送；“位变化才推”只实现两端点 | 推进事件搭在 turn 生命周期点，未搭在门闩状态变迁点 | G1/G11 残留 | S1 |
| H3 | 看门狗无生产调用：`HoldMs` / `CheckAndForceRelease` / `ForceReleaseCount` 零 src 调用；`GateHoldTimedOut` 纯面 + `kGateHoldTimeoutMs` 冻结，执行层悬空；机器永不终态则门闩泄漏仍无自动止血 | 纯面与执行分离交付，巡检接线未排期 | G9 残留 | S2 |
| H4 | 审批逐会话清理无生产调用：`ClearSession` 仅测试直驱（test_agent :4513）；daemon 只在收尾整表释放（daemon :2192）；会话 append-only 无删除路径，4096 帽下长服持续累积直至 shed | 清理语义按“会话删”设计，会话无删除 API，调用点不存在 | G4 残留 | S3 |
| H5 | `ResetSession` / `QueuedCancelCount` 死码：零 src 调用；kill 重建测试走释放重建（test_agent :4665–4672），不经 `ResetSession`；排队取消计数无人读 | 重建语义选整表释放，单会话复位无人用；计数面与 diag 未接线 | G7/G11 残留 | S2 |
| H6 | kill E2E 缺在飞 / 排队分支：`TestKillReloadSameHome` 只断言 WAL 回放 + 空席 + 去重（:4669–4696），`kraCancelMark` / `kraDrop` 分支无 daemon 级断言；真 `kill -9` 无门测（CI 不可靠，书面 defer 正确，但 fixture 级分支覆盖缺） | 首版先保真相重放主路径，分支断言未补 | G7 残留 | S4 |
| H7 | TUI 双端消费缺席：udssnap 摘要无排队投影（单元头 :14–20），`queue` / `cancel` 字段取回未用；`TODO(L1-next)` 两处残留（loop :117 续传接入点，udssnap :23 事件流）；双端闭环停在 server 面 | 首版范围冻结 tui 呈现越界，server 先行正确；消费侧排期未到 | G1/G3/TODO 残留 | S5 |
| H8 | presence 双截断口径 + 零 server 门测：72B 字节 `Copy`（presence :91–92，非 UTF-8 安全）vs 80ch `Utf8Truncate`（superset）；`tests/server` 零 `TestPresence*`；agent `ListFirstText` 已收敛首条，截断仍分家 | 首版 T7 冻结纯函数零改正确，另刀未开 | G8 残留 | S6 |
| H9 | L2 列表半成品：`TestL2DaemonListMergesDiskAndMemory`（test_agent :561）双 home 异址 + 止于 `mem create ok`，与 `TestListMergeConvergence`（:4699，全收敛）重复并存，一真一残 | 先立命名后补断言，补断言时另起新名，旧名未清 | G8/G10 残留 | S7 |
| H10 | 可观测计数悬空 + 文档小漂移：`QueuedCancelCount` / `ReplayFallbackCount` / `ForceReleaseCount` / `BroadcastCount` 仅测试读；diag-coverage 有指针无数值面；focused-gate `:262` `+5` vs 6 跳过笔误；ROADMAP M14 行无 T1–T7 DONE | 计数随功能落地，聚合面未排期；文档随实现滞后 | G10/G11 残留 | S8 |
| O1 | 超越机会：门闩状态变迁发射（H2）+ 看门狗巡检（H3）+ 单源 shed 构造（借 grok `overloaded_response` 思想，`approval-shed` 与 turn-shed 码值同源不同键现状可收敛构造层）+ TUI 跟随面 queue 透出（H7），四项闭环后形成三家暂缺的单机确定性双端证据链 | — | G12 落点 | S1/S2/S5 |

### H1.3 对标取舍（结合单机 Pascal 常驻定位，实现不 `uses` 对照仓）

- 采用 codex 队列分态显式化（`input_queue.rs` queued / rejected / pending 分离 + preview）：落 H2 中间位发射 + H9 列表去重。搁置 codex turn 合并语义（本面逐条 FIFO 排空，合并破坏生效序可预期性）。
- 采用 codex 共享 server 单写者（`queue_cmd.rs` 拒 `--no-daemon` 防分裂写）：本面已有同 session 门闩串行 + 快照磁盘真相 reload，本章只补文档冻结句，不新增机制。
- 采用 grok 过载单源思想（`admission.rs` `overloaded_response`）：落 S3/S8 shed 构造单源（码值与键保持冻结，只收敛构造调用点）。搁置 grok 三级准入 + deadline（归 runtime/sched 另刀，见首版附录 A）。
- 采用 opencode 控制 / 数据分离思想（`tui-control.ts` 双队列）：本面 dispatch / turn / async-pump 三池已具形态，本章只冻结文档，不新增池。
- 搁置真 hub / 跨主机 / QUIC / 租户桶 / hub DB（M14-L5 六项 DEFERRED，重入条件见 codeServer888 §13.1a）；搁置 session cursor 口径根治与 `DiskHasMoreEvents` meta 先信 fix（session 面另刀，首版附录 A 判据沿用）。

## H2 整改任务（问题 → 方案 → 验收一一对应，每刀含 12 要素）

### S1 门闩读分离 + 推进发射补全（H1 + H2，P0）

- 问题：H1 state 阻塞读 + H2 中间位静默。
- 根因：读与写同门；发射点搭在 turn 生命周期而非门闩变迁。
- 目标形态：daemon 路径 `state/get` 零阻塞可查（stale 容差文档化）；排队等待中前驱释放即收 `queue-changed` 位递减（仍只回本连接，S12 约束保持）。
- 整改方案：agent `HandleStateGet` daemon 路径改 `TryAcquire` 快路径（命中即门内 reload + 快照；未命中即内存快照 + `stale:true` 加性标记，不等待）或纯只读快照（`QueueFieldsFor` + `IsCancelled` + `Rt.GetState` 门外读，reload 缺席走下一轮 poll）；门闩 `Release` / `ConsumeQueuedCancel` 变迁点经回调发射 `queue-changed`（门表持轻量发射回调，agent 注册，nil 回退零行为；节流：位变化才调，Depth 归零补终帧）。
- 涉及范围：`src/code888.server.agent.pas`（state 分支 + 发射回调注册）、`src/code888.server.gate.pas`（变迁发射点 + 回调类型）、`tests/server/test_agent.lpr` + `test_daemon.lpr`、`docs/server/CONTRACT.md`（§9.4 state 非阻塞语义 + stale 标记行）。
- API / 架构调整：`state/get` 加性 `stale` 布尔（缺席即旧端忽略）；门表新增发射回调类型与注册方法（默认 nil，纯面零改）；S12/S13/S14 语义保持（turn 仍过门，cancel 仍不过门）。
- 实现顺序：Wave 1 首刀（wire 语义冻结，后续刀以前置）。
- 前置依赖：无。
- 测试与验证：`test_agent +2`（daemon 持门长 turn 下 state 秒回 + stale 标记可断言；门闩释放递减发射位单调）；`test_daemon +1`（双连接等待中位递减只回本连接）。
- 性能要求：state 快路径短临界 + 二分查找，沿用 `GATE_PERF_FIND_P99_MS=1` 目标；推进帧位变才发，无广播风暴。
- 兼容性 / 迁移影响：加性字段；旧端忽略 `stale`；无迁移脚本。
- 完成标准 A-S1：3 用例绿；旧 S1 `messages=8`、T1 九命名仍绿。

### S2 看门狗巡检接线 + 死码收敛（H3 + H5，P0）

- 问题：H3 看门狗悬空 + H5 `ResetSession` / `QueuedCancelCount` 死码。
- 根因：纯面先行，执行接线未排期；重建选整表释放路径。
- 目标形态：门闩持有超时自动止血（记数 + 强制放行，后到仍 FIFO）；`ResetSession` 或删或调二选一落定，无死码；排队取消计数经 diag 可查。
- 整改方案：daemon 常驻循环（或 turn 边界检查点，二选一审计后定，优先 turn 终态 + 定时巡检组合）周期调 `CheckAndForceRelease(kGateHoldTimeoutMs)`，命中记 `ForceReleaseCount` + diag FATAL 行；kill 重建路径二选一：重建改调 `ResetSession`（替代释放重建）或删除 `ResetSession`（保留释放重建，CONTRACT 注明）；`QueuedCancelCount` 接入 daemon 可观测快照（只读聚合）。
- 涉及范围：`src/code888.server.gate.pas`（零或小改）、`src/code888.server.daemon.pas`（巡检点）、`src/code888.server.agent.pas`（终态记数）、`tests/server/test_agent.lpr`、`docs/server/CONTRACT.md` + `diag-coverage.md`（巡检周期 + 记数行）。
- API / 架构调整：无 wire 变更；FIFO 语义保持；删除死码时同步删声明（单提交内完成，不留悬空引用）。
- 实现顺序：Wave 2（继 S1 wire 冻结之后）。
- 前置依赖：S1（发射回调形态确定后，巡检帧复用同一发射口）。
- 测试与验证：`test_agent +2`（持有超时强制放行记数 + FIFO 保持；`ResetSession` 去留断言：调则复位归因 / 删则全仓零引用 `grep`）。
- 性能要求：巡检周期秒级，短临界；热路径零新增锁。
- 兼容性 / 迁移影响：内部行为；wire 零变。
- 完成标准 A-S2：2 用例绿；`grep -rn "ResetSession" src/` 要么有生产调用要么零命中（文档同步）。

### S3 审批表生命周期落定（H4，P1）

- 问题：`ClearSession` 无生产调用，长服累积至 shed。
- 根因：会话无删除 API，清理设计无挂载点。
- 目标形态：长服审批表有界语义完整：或有明确清理调用点，或文档冻结“daemon 存续期保证 + 4096 shed fail-closed + 重启复位”并以门测锁定。
- 整改方案：先只读审计会话卸载路径（`session close / unload / daemon bind` 全仓 `grep`，上限半天）；有卸载点即挂 `ClearSession`；无卸载点即 CONTRACT 冻结语义 + `test_agent` 锁表满 shed 行为（`approval-shed` 码值形无 `source` 键保持）+ shed 构造单源小函数（借 grok 单源思想，码值逐字节不变）。
- 涉及范围：`src/code888.server.approval.pas`（构造单源，可选）、调用点（若有）、`tests/server/test_agent.lpr`、`docs/server/CONTRACT.md`（§9.4 审批生命周期行）。
- API / 架构调整：wire 零变（码值 / 键冻结）。
- 实现顺序：Wave 3，可与 S6 并行（不同文件）。
- 前置依赖：无（审计先行， half-day 盒）。
- 测试与验证：`test_agent +1`（表满 shed 仍 fail-closed + 首决恒定；若接线则加会话域隔离清理断言）。
- 性能要求：清理 O(n) 小表，低频路径。
- 兼容性 / 迁移影响：wire 零变。
- 完成标准 A-S3：审计结论落盘（调用点或冻结二选一有归宿）；用例绿；S2 三件仍绿。

### S4 kill 分支覆盖补齐（H6，P1）

- 问题：kill 重建缺在飞取消标记分支与排队丢弃分支断言。
- 根因：首版先保主路径。
- 目标形态：fixture 级 kill 模拟覆盖三分支：已落盘重放零丢失 / 在飞按取消标记 / 未准入排队丢弃 + `isReplay` 去重仍成立。
- 整改方案：`test_daemon_fixture.pas` 加 `SimulateKillReload`（释门表 + 丢内存条目 → 同 home 重建 → WAL 全量回放）；`test_daemon.lpr +1`（2 已落盘 + 1 在飞未落盘 + 1 排队 → 重建后排队 `QueueDepth=0`、在飞 `cancelled` 可查、已落盘 `deduped`）。真 `kill -9` 进程级见证仍书面 defer（CI 不可靠，CONTRACT 注明）。
- 涉及范围：`tests/server/test_daemon_fixture.pas` + `test_daemon.lpr`、`docs/server/CONTRACT.md`（kill 行分支口径）。
- API / 架构调整：src 零改（测试 only）。
- 实现顺序：Wave 2 继 S2 之后（复用巡检记数语义），与 S3 可并行（不同文件）。
- 前置依赖：S2（排队丢弃语义与记数口径）。
- 测试与验证：新用例绿；旧 `kill reload same home` 仍绿。
- 性能要求：fixture 慢路径 only，热路径零影响。
- 兼容性 / 迁移影响：`kKillRecoveryRestoresQueue=False` 冻结保持。
- 完成标准 A-S4：三分支断言绿；门表零残留。

### S5 TUI 跟随面 queue 透出（H7，P1，tui 独立一刀）

- 问题：server `queue` / `cancel` 字段取回未用；续传与事件流 TODO 残留。
- 根因：首版范围冻结呈现，消费排期未到。
- 目标形态：daemon-backed 跟随会话的状态面可见排队位与取消态（只读透出，不改本地桥渲染主路径）；缺席回本地语义保持；`TODO(L1-next)` 收敛为事件流后刀单标记。
- 整改方案：`tui.udssnap.pas` 加 `queue` / `cancel` 摘要 Britain 透出 helper（纯构造 + 短连接复用，不新增线程 / 重试循环）；`loop` 跟随泵到点透出 + 硬错错行保持；`udssnap` 单元头 `TODO` 收敛一行（事件流长连接后刀，cursor 续传接入点保留 `loop:117` 单标记）。
- 涉及范围：`src/code888.tui.udssnap.pas` + `src/code888.tui.loop.pas`（泵段）+ `tests/tui/test_loop.lpr`（`d uds` 接线例）、`docs/tui/CONTRACT.md`（§40 跟随 queue 行）。
- API / 架构调整：server 接触不出 udssnap 单元（`D2-TUI-SERVER-USES` 约束保持）；渲染走既有跟随 / 状态面，不新增全量方法。
- 实现顺序：Wave 5（server wire 全冻后）。
- 前置依赖：S1（`stale` 语义确定后透出）。
- 测试与验证：`test_loop +2`（daemon queue 透出 + 硬错不错认成本地）；`test_tui_session` 既有 uds 例仍绿；手动三命令（auth / ping / status 全通，sock 0600）。
- 性能要求：跟随轮询仍 5000ms 节流；无新增常驻线程（`TThread` 零命中门保持）。
- 兼容性 / 迁移影响：`--local` 零行为变化；缺席回本地不记错。
- 完成标准 A-S5：2 用例绿；`TODO(L1-next)` 全仓收敛至事件流单后刀标记。

### S6 presence 截断单源 + 门测补齐（H8，P1）

- 问题：双截断口径 + 零 server 门测。
- 根因：首版冻结纯函数，另刀未开。
- 目标形态：标题截断 UTF-8 安全单源；presence 在线交集与 superset 行一致可断言。
- 整改方案：`presence.pas` 72B 字节 `Copy` 改码位安全截断（复用 superset `Utf8Truncate` 思想，函数归属放 presence 内小函数，不跨模块搬运；帽值 72 冻结，只改切分语义）；`tests/server` 加 `TestPresence*`（截断帽 + UTF-8 切分不劈半 + 在线交集同 id）。
- 涉及范围：`src/code888.server.presence.pas`、`tests/server/`（新命名归 `test_superset` 或 `test_agent`，二选一，不新增二进制）、`docs/server/CONTRACT.md`（列表行截断口径一句）。
- API / 架构调整：标题 72 帽值不变，切分点可能移动（CONTRACT 注明一次性对齐）。
- 实现顺序：Wave 3，与 S3 并行（不同文件）。
- 前置依赖：无。
- 测试与验证：新用例绿（含 CJK 截断不断半）；superset 既有行仍绿。
- 性能要求：纯算，列表 64 帽内。
- 兼容性 / 迁移影响：超长 CJK 标题显示可能差一字（一次性对齐声明）。
- 完成标准 A-S6：`grep TestPresence tests/server` 非空且绿；双截断 `grep Copy(.*72` 零残留。

### S7 L2 列表命名去重（H9，P2）

- 问题：一真一残并存，门测语义混淆。
- 根因：命名先行，旧名未清。
- 目标形态：列表合并真相唯一命名，旧名或补或删有归宿。
- 整改方案：二选一（审计后定，推荐删除旧名）：同 home 重建 `TestL2DaemonListMergesDiskAndMemory`（磁盘 + 内存同 home → 2 行断言）或删除该命名（真相唯一留 `list merge convergence`，focused-gate 注记同步）。
- 涉及范围：`tests/server/test_agent.lpr`、`docs/server/tests/focused-gate.md`（M14-L3 增量行）。
- API / 架构调整：测试 only，src 零改。
- 实现顺序：Wave 4，与 S8 并行。
- 前置依赖：无。
- 测试与验证：二选一后 `grep -rn "MergesDiskAndMemory" tests/` 要么全绿断言要么零命中。
- 性能要求：无。
- 兼容性 / 迁移影响：零。
- 完成标准 A-S7：命名唯一；门测数口径同步。

### S8 可观测聚合 + 文档同步（H10，P2，收尾）

- 问题：计数悬空 + 三处小漂移。
- 根因：聚合面未排期；文档滞后。
- 目标形态：排队 / 取消 / 回退 / 广播计数经 daemon 可观测快照可查；文档与实现同批。
- 整改方案：daemon status 快照（或 diag 行，二选一薄处）聚合四计数只读；`focused-gate.md:262` `+5` 笔误订正（以注册 6 跳过为准）；ROADMAP §8 补 M14-L3 T1–T7 DONE 行（一行，只增不改旧流水）；CONTRACT §9.4 补 S1–S2 语义行（`stale` + 巡检周期）。
- 涉及范围：`src/code888.server.daemon.pas`（快照段）或 `diag.pas`（纯构造）、`docs/server/tests/focused-gate.md` + `docs/server/CONTRACT.md` + `docs/server/diag-coverage.md` + `docs/plans/ROADMAP.md`（§8 一行）。
- API / 架构调整：快照加性字段；旧端忽略。
- 实现顺序：Wave 4 收尾（继 S1–S7 全绿）。
- 前置依赖：S1–S7（数字落定后聚合）。
- 测试与验证：`make test-server` 六二进制绿并记录三数；`check-modules` + `check-duplication` + `docs-check` 绿。
- 性能要求：快照短临界只读。
- 兼容性 / 迁移影响：加性可忽略。
- 完成标准 A-S8：新人按 CONTRACT §9.4 可复跑；`git status --porcelain` 只含本章范围文件。

## H3 实施顺序、依赖与并发优化

- 依赖图：S1 → S2 → S4；S1 → S5；S3 ∥ S6；S7 ∥ S8；S8 收尾依赖全部。
- Wave 1（wire 冻结，串行）：S1（agent + gate 同文件簇，单刀串行合入）。
- Wave 2（仲裁深化，串行）：S2 → S4（同 gate/agent/tests 簇，串行，防同文件冲突）。
- Wave 3（独立并行，并发度 2）：S3（approval）∥ S6（presence），文件集不交。
- Wave 4（收尾并行，并发度 2）：S7（tests 命名）∥ S8（daemon 快照 + docs），S8 的 docs 行等 S7 定名后落。
- Wave 5（端侧独立一刀）：S5（tui 薄接线，server 全冻后）。
- 重型构建排队：`make test-server` 同仓一次一个（`flock -n /tmp/grok-build-slot-1.lock` 依次试 1–3 槽，`load < 40` 且 `available > 8G` 才开 2–3 槽；抢不到即做只读 doc 工作，每 30s 心跳）；开工前 `uptime; free -h; ps aux --sort=-%cpu | head -n 15`；重型全加 `timeout 1200`；bench 与编译互斥，本章不跑 bench（沿 L4 基线）。
- 落盘节奏：每任务先落盘再下一任务；中断凭本章 + ROADMAP §8 恢复。

## H4 覆盖矩阵（问题 → 任务 → 验收，无遗漏）

| 问题 | 任务 | 验收 |
|------|------|------|
| H1/H2 | S1 | A-S1（state 秒回 + stale + 位递减事件） |
| H3/H5 | S2 | A-S2（巡检记数 + 死码归宿 grep） |
| H4 | S3 | A-S3（清理或冻结 + shed 锁定） |
| H6 | S4 | A-S4（三分支 kill 模拟） |
| H7 | S5 | A-S5（跟随 queue 透出 + TODO 收敛） |
| H8 | S6 | A-S6（UTF-8 截断 + TestPresence 绿） |
| H9 | S7 | A-S7（命名唯一） |
| H10 | S8 | A-S8（聚合可查 + 文档同批绿） |
| O1 | S1/S2/S5 | 双端证据链（事件 + 巡检 + 透出三面绿） |

## H5 最终验收流程（严格、可执行）

1. 静态门：`sh scripts/check-modules.sh && sh scripts/check-duplication.sh` exit 0；`grep -rn "uses Classes\|uses SysUtils" src/code888.server.* src/code888.tui.udssnap.pas src/code888.tui.loop.pas` 零真实命中；`grep -rn "TODO(L1-next)" src/ docs/server/ docs/tui/` 仅剩事件流单后刀标记。
2. 死码门：`grep -rn "\.ResetSession(\|\.ClearSession(" src/` 每个命中均有生产调用方；`grep -rn "QueuedCancelCount\|ForceReleaseCount" src/` 非测试调用非空；否则对应删除与文档同步同提交。
3. 模块门：`NEXTPAS_CORE=<pin默认或显式> make test-server` 六二进制全绿，记录通过 / 失败 / 跳过三数；新增命名（S1×3 + S2×2 + S3×1 + S4×1 + S5×2 + S6×N）逐项绿；旧九命名 + S1 `messages=8` + S2 `approval-superseded` + C10 `source=local-d37` + S3 `deduped` 正反仍绿。
4. 端侧门：`test_loop` d-uds 例 + `test_tui_session` uds 例绿；手动三命令（auth / ping / status 全通，sock 0600，缺席回本地）通过。
5. 回归：收尾跑一次 `make test` 聚合绿；日常增量只跑 `test-server`。
6. 文档：CONTRACT §9.4 / §11、focused-gate、diag-coverage、tui CONTRACT §40、ROADMAP §8 与实现同批，`docs-check` 绿。
7. 放行条件：A-S1–A-S8 全绿 + 静态门绿 + 无越界文件改动（`git status --porcelain` 只含 H6 范围文件）+ 本章 H7 审查记录完整。

## H6 范围冻结与越界另刀（重入判据）

- 允许改：`src/code888.server.gate.pas`（发射回调 + 巡检面）、`src/code888.server.agent.pas`（state/turn 发射段 + 终态记数）、`src/code888.server.daemon.pas`（巡检点 + 快照聚合段）、`src/code888.server.approval.pas`（构造单源，可选）、`src/code888.server.presence.pas`（截断语义）、`src/code888.tui.udssnap.pas` + `src/code888.tui.loop.pas`（S5 泵段，薄接线）、`tests/server/` + `tests/tui/test_loop.lpr`、`docs/server/CONTRACT.md` + `focused-gate.md` + `diag-coverage.md`、`docs/tui/CONTRACT.md`（§40 一行）、`docs/plans/ROADMAP.md`（§8 一行）。
- 另刀（只记重入判据）：runtime/sched 三层门与准入；session cursor 口径与 `DiskHasMoreEvents` meta 先信 fix（坏档复现桩就位）；superset 行投影下沉（`BriefFromMeta`）；SSE `/event` 长连接消费 + link 重连时序 + 租户桶 + hub DB（M14-L5 `CODE888_TEST_*` 门控）；config/tools 帽与配额；TUI 全量消息方法与渲染重设计；L4 bench 回归（沿基线零改）。

## H7 三轮审查记录（落盘前已执行，受影响部分已修复）

- 完整性审查：H1–H10/O1 逐行对 H4 矩阵。初稿遗漏已修复：① H5 `QueuedCancelCount` 无归宿（现归 S2 聚合）；② H9 旧名去留二选一缺验收谓词（现 A-S7 grep 二选一）；③ S5 缺 TUI 范围行与 `D2-TUI-SERVER-USES` 约束句（已补）；④ S8 缺 ROADMAP §8 一行（已补）。复查：无遗漏问题，无遗漏依赖（S5→S1、S4→S2、S8→全部已标），无遗漏验收项。
- 一致性审查：初稿 S1 快路径 `TryAcquire` 与门内 reload 原子性矛盾（稳定读要求同原子）→ 改为快路径命中门内 / 未命中门外 stale 两形并存，CONTRACT 冻结；初稿门闩 `Release` 内直接调 agent 发射（门表反向依赖 agent）→ 改为门表持发射回调、agent 注册，依赖方向保持 gate 纯洁；初稿 S5 在 Wave 3 与 server 并行（同改 wire 语义）→ 移 Wave 5 server 全冻后；初稿 S6 改 72 帽值（与 CONTRACT 冻结冲突）→ 改只动切分语义不动车帽值；初稿 S3 直接删 `ClearSession`（测试引用悬空）→ 改审计后二选一同提交。复查：无架构 / API / 顺序矛盾，无过度设计（三级准入、turn 合并、接管链均搁置）。
- 可执行性审查：每刀修改对象到文件 / 函数级；验证命令均为现存 `Makefile` / `scripts` 目标；完成标准均为可断言谓词（门测名 + `grep` 唯一 + 三数记录）；S3 审计设 half-day 盒防悬置；S5 手动三命令可执行；S4 真 kill-9 书面 defer 不卡门。复查：无无法实现 / 无法验证 / 无法验收项。
- 并发优化：初稿 Wave 2–4 全串行 8 刀 → 按文件集不交分 Wave 3（S3∥S6）/ Wave 4（S7∥S8）两处 2 并行，其余串行；同文件簇（S1、S2→S4）保持串行错峰；重型门测排队互斥 + 等待期只读 doc；总并发度 ≤2，读多写少，写任务窄并发。

## 附录 H-A 三仓锚点（路径:行，引用不搬运）

- codex：`codex-rs/tui/src/chatwidget/input_queue.rs:24–66`（三态分离 + preview）；`codex-rs/cli/src/queue_cmd.rs:52`（共享 server 单写者）；`codex-rs/tui/src/session_queue_commands.rs:27–84`（ThreadQueueAdd 经 app-server）。
- grok-build：`crates/common/xai-computer-hub-sdk/src/admission.rs:1–80`（三级 + 单 deadline + 过载单源）；`crates/common/xai-computer-hub-sdk/src/server.rs:102–103`（queue_depth 在飞计数）。
- opencode：`packages/opencode/src/server/shared/tui-control.ts:11–12`（请求 / 响应双队列）。
- 本仓既有裁定：`docs/reference-codebases.md` §3.9 / §3.13（M12 鉴权 / 订阅 / UDS / 并发裁定，本章沿用不重复）。

## 附录 H-B 不确定项

- 全量 `make test` 通过数 `[未重跑]`（本章起草时 load 74，重型禁跑；待 H5 收尾实测补数）。
- gate 1000 条目 Find p99 `[未验证]`，待门测环境补时。
- 三仓远端 CI `[未验证]`，对照以本机检出为准。
- 本章门测数引用 2026-10-05 口径注记，`[未重跑]`；S1 性能目标沿 `GATE_PERF_*` 常量，未新增测量点。

本章为 M14-L3 硬化跟进最终版本，无其他已知遗漏、冲突或无法执行项，可直接按波执行。
NEXTPAS_CORE=$(grep -E '^NEXTPAS_CORE' NEXTPAS_CORE.pin | head -n 1) make check-modules && make check-duplication && make docs-check
timeout 1200 make test-server
CODE888_TEST_CHAOS= CODE888_TEST_HUB_URL= timeout 1200 make test-server
git status --porcelain && git worktree list
```

缺席行（默认）：`test_http` 48 通过 + 6 门控 Skip（含 gated-4 `no CODE888_TEST_CHAOS`），`test-server` 全套件绿。
在场行（真链路到位时）：`CODE888_TEST_CHAOS=<可断线出站URL> timeout 1200 make test-server`，gated-4 六断言绿。
重型构建排队：`flock -n /tmp/grok-build-slot-1.lock` 依次试 1–3 槽（见构建并发控制），`make -j12` 上限，`timeout 1200`；等槽期间做只读复核（本章 F0 行位抽查）。
全绿后同步 `ROADMAP §8` 与本章状态，作者显式授权后提交（`feat(server): M14-L5-④ …`）；分支删除等待用户确认，不自行 `git worktree remove`。

## 附录 F-A 三仓锚点（引用不搬运；结论基于 2026-10-07 实读）

- codex：`codex-rs/async-utils/src/backoff.rs:12` 200ms 起 doubling + 真随机 ±10% jitter（无 cap，本体无界；调用方 `min` 钳制）；`codex-rs/codex-client/src/retry.rs:43` `backoff(base,attempt)` 同形 + `retry_after` 取严（`:103-111`）+ `record_retry` 遥测（`:57-82`）；`codex-rs/app-server-transport/src/transport/remote_control/websocket.rs:1335` `backoff(*reconnect_attempt).min(REMOTE_CONTROL_RECONNECT_BACKOFF_CAP)`（cap 30s）+ `:1338-1342` 封顶停进指数防溢出 + 成功 / auth 变化重置 + `:2546` shutdown 取消 backoff；`:1315-1320` `subscribe_cursor` 头续传；`websocket_retry_tests.rs:30` 409 冲突钉 cap 不快退 + 真 `TcpListener` + paused clock 推进 28s 断言。吸收：shutdown 取消（本仓 `Abort` + event 三重唤醒等价已具）、cursor 续传头思想（本仓 `events.jsonl` cursor 有 equivalent，头透传归 ① 载荷转发刀，不在本章）、retry_after 取严（本仓 hint 取严已具）、paused clock 测试法（本仓 F-T1 注入预算部分吸收，真 paused clock 归 core 时钟门面后继）；拒绝：无界本体（本仓 60s cap + 300s 钳制更严）、真 RNG（本仓确定性 jitter 可测性更优）。
- grok-build：`crates/codegen/xai-grok-sampler/src/retry.rs:42` 2s 起 doubling cap 30s ±20% jitter + `:12` `TRANSPORT_REBUILD_BACKOFF` 200ms（传输重建与服务端退避分流）+ `:66-70` `retry_after_or_backoff` 取严 + `RetryDecision` 三型（Retry / RetryWithBackoff / RetryWithClientRebuild）；leader `ShuttingDown { reason, delay_ms: 0 }` + `Shutdown` 双帧 + 客户端 `session/load` 重放（`leader/protocol.rs:496-499` 明示无真实 grace 窗）+ load-vs-request bounded wait（`agent_ops.rs:2670`）；swap-window cancel 丢失为已知 ignore（`test_leader_stdio_integration.rs:3082`）。吸收：F-T5 重建窗分流、F-T1 stitch 四元思想、`GapMs` 下界思想；拒绝：2s 首轮（本仓 1s 更快）、±20% RNG（本仓确定性更优）、`delay_ms: 0` 谎言窗（本仓不断言虚假 grace，只断言有界 Stop）。
- opencode：`packages/opencode/src/control-plane/workspace.ts:434-436` `Effect.sleep(min(120s, 1s*2^attempt))` 无 jitter；状态机只有 connected / disconnected / error。拒绝：无 jitter（thundering herd）、120s cap 过长、无 cursor / 去重 / 审计 / 分流。本仓 F-T5 + 确定性 jitter + 六形审计环为超越项。
- 本仓独有（超越锁死）：确定性 jitter（hermetic，可复现）、`(transport,tenant)` 64 键统计 + 256 环审计 + 本地闭环（`RecordLocalShed` / `local` 去重键）、单常驻线程 + `Abort` 唤醒有界 Stop、F-T1 单用例四元缝合（三家均为分测）。

## 附录 F-B 审查记录（3 轮 + 并发优化，落盘前已执行，受影响部分已修复）

- 完整性审查：F-P1–F-P8 / F-D1 / F-O1–O3 逐行对 §F3 / §F4。初稿遗漏已修复：① F-P4 复用分支无任务归属（现归 F-T1）；② F-P6 注入点无任务归属（现归 F-T1 内实施，不另起单元）；③ F-P7 stats 键有扩张风险（现冻结 64 键，只加审计纯算）；④ gated 在场验收无命令（现 F5 在场行补 `CODE888_TEST_CHAOS=<url>` 命令）。
- 一致性审查：初稿 F-T4 与 F-T1 并行（同改 stitch 用例）→ 改 Wave 3→4 串行；初稿重建窗改统计键（新增键）→ 改零新键（审计 detail 区分已有）；初稿生效值改 config schema（新键）→ 改只消费既有五键（`hub.backoff_s` / `heartbeat_s` 解析复用）；初稿 gated 在场不断线手段（门测造断线）→ 改环境提供断线、门测只验时序（与 §13.1 重入条件一致）；初稿 `GapMs` 进 stats（键扩张）→ 改审计纯算（形态不变）。
- 可执行性审查：每刀修改对象到文件 / 函数级；验证命令均为现存 `Makefile` / `scripts` 目标（`test-server` / `check-modules` / `check-duplication` / `docs-check`）；完成标准均为可断言谓词（门测名 + 计数 44→48 + 6 Skip 不变 + 下界断言）；F-T3 越界走缺省可测（既有 config 解析复用）；F-T2 在场行需真链路，缺席行零加时默认绿，不悬空。
- 并发优化：Wave 0 只读可并行（位点 grep ∥ 计数复核 ∥ 透传复核，并发度 3）；Wave 1–2 同文件串行（`relay.pas` / `link.pas` 先后，防同改冲突）；Wave 3–4 同文件串行（`test_http.lpr` 先 stitch 后 gap / gated）；Wave 5 docs 单刀（4 文件串行 Metz）；Wave 6 验收单 lane。总写并发度 ≤1（同一模块同一文件链），读并发度 3。重型构建全机排队（flock 槽 1–3 + `timeout 1200` + 心跳），等槽期间做只读复核。

## Deviations（执行偏离单节，唯一偏离记录处）

- D1（F-T1 重绑确定性复用，事实依据优先）：重启桩由请求系统分配后比对运气改为显式重绑首绑端口（`L5TcpRebindProc` + `RebindPort` 字段；core 监听默认 `SO_REUSEADDR`，即刻可重用）。旧 timing 用例同改同受益（由 Skip 转绿 1.40s）。重绑失败仍显式 `Skip`，down 段断言保留。
- D2（计数 44→48 非 44→45，事实依据优先）：新增常驻为 stitch + effective + rebuild + gap 四项（非缝合一项），计划初稿计数已全量订正；`test_http` 54 注册 = 48 通过 + 6 门控 Skip（重绑失败条件分支显式 `Skip` 时 47+7，down 段已断言；文档按重绑成功计）。
- D3（补刀 2026-10-08，范围零扩张）：`ResolveRelayOutboundWithEnv` 先填生效缺省再归一化（栈垃圾穿透关闭）；旧函数与参数化版保持缺省值语义一致（实现体保留内联形以避编译器内联跨单元 ICE，等价性由缺省一致门测看守）；`DialOnce` 赋值后自检停机自行收敛（Stop 快照竞合关闭）；`Proc` 记账 `try/except` 护栏（常驻永活）；测试 9 处早退补 `Free`、`rebuild deterministic` 自比对改为 jitter 单源绑定、stitch 补审计配对、`SLOW=1` 三段轮询同倍放宽；文档闭环（F-T1 注入点措辞订正为预算分档代偿、CONTRACT L5-④ 段同步、47+7 条件注记）。高负载 3 次复跑证据仍缺（`test-server` 默认档已多轮绿，`SLOW` 档待收尾跑一次即闭环）。

本章为 M14-L5-④ 最终版本，无其他已知遗漏、冲突或无法执行项，可直接按波执行。

---

# M14-L6 工具管控纵深残余 R2（现行单源 · 2026-10-07）

> 目标：CPU 独立配额 + OOM 分数分级 + 沙箱纵深 + core 反哺收尾。
> 基线：E 系列（T-E1–T-E9，pin `4141c800b4`）已落地：内存帽内核强制（RLIMIT_AS/Job）、CPU 配额面（Win 真布防/Linux policy-only）、CPU 帽=turn 超时 min、引擎自保 -200、bwrap 沙箱 fail-closed、RAM 乘法准入、doctor 内核态后缀。本章只收残余，不重做 E 系列。
> 纪律：一次主攻一个 registry 模块；core 改动先 `git worktree add` 新 worktree（AGENTS.md #7），一次一个 core worktree，串行排队；关键设计写借鉴/拒绝/理由，实现不 `uses` 对照仓；重型构建全机互斥（`make -j12`，`timeout 1200`，`flock -n` 三槽位，见构建并发控制）。

## F0. 基线事实（2026-10-07 只读取证，load 95 下未跑重型构建）

- 本仓：`src/code888.tools.exec.pas:209-236` `ExecRun` 传 `MemoryLimitBytes` + `CpuQuotaPct`，恒 `NewProcessGroup(True)`；`:461-480` pre-spawn 三拒（mem/cpu/quota）；`:613-620` OOM 具名（仅信号死亡）；`src/code888.runtime.env.pas:308-329` 窄片尾部 + `BuildExecCtx` 盖入；`src/code888.runtime.config.pas:87,271` 引擎自保一次 -200；`src/` 全仓 `OomScoreAdj` 零引用（子进程分数恒 0=继承）；`ExecTimeoutCpuMin`（exec.pas）与 `ApplyCpuTimeoutCap`（env.pas）双点并存（声称逐项一致）。
- core pin 版：`spawn_opts` 含 `MemoryLimitBytes/OomScoreAdj/CpuQuotaPct`；Linux CPU 恒 policy-only（per-spawn 子 cgroup 非 vfork 安全，`4141c800b4` 提交说明）；`WaitGraceful` 仅 `IChild` 句柄，一次性 `ICommand` 无 grace 形；Landlock 无面；`os.procinfo` 只读 cgroup v2（本机 v1 → doctor `ram=unknown`，见 E 章 D3）。
- 三仓（子代理实测 + 主代理复核行号）：codex 两级杀（`exec.rs:68-71` 50ms 取消宽限 + 进程组杀）+ bwrap 探测分级（`bwrap.rs:36-70`，含 PATH 劫持排除）+ helper 自调用结构（`landlock.rs:22-67`）+ execpolicy 规则引擎（独立 crate，批准即加规则）；opencode `shell.ts:347` 2min 默认 + `:550,554` 3s `forceKillAfter` + `truncate.ts` 双帽可配 + 超帽全量落盘 + once/always 沉淀（`permission/index.ts:110-168`）+ 命令前缀归一（`arity.ts`）；grok cgroup v2 软硬双限（`cgroup.rs:53-67` high+headroom，host 不进组，建组失败 warn）+ OOM 三档 + 子进程 reset 闭环（`lib.rs:112-169` signal-safe，缺 reset 则保护变毒药）+ 1s TERM→KILL/5s reap/弃尸不阻塞（`terminal.rs:2960-2984`）+ 启动期 limits 读取（`limits.rs`）。
- 门测：`TestExecMemCapKillsChildReal`（真杀伤三断言）+ `TestExecMemCpuResolveDeny`（裁决面）+ `TestExecMaxOutputCpuMin` 绿；缺：子 OOM 分级、grace 时序、Linux 配额真强制、Landlock、溢出落盘、once/always、前缀归一、v1 RAM 活读。
- 不确定项（不得当事实）：全量 `make test` 本轮未重跑 `[未验证]`；macOS RLIMIT_AS 有效性 `[未验证]`；三仓远端 CI 全貌 `[未验证]`。

## F1. 问题—根因—目标总表（每行必有任务与验收）

| ID | 问题（证据） | 根因 | 目标形态 | 任务→验收 |
|----|--------------|------|----------|------------|
| G1 | Linux CPU 配额零强制（`4141c800b4` 提交说明恒 policy-only；本机即 Linux） | per-spawn 子 cgroup 创建需 mkdir/write/mv，非 vfork 安全，父侧迁入有竞态 | 预建 cgroup 池 + 子侧自迁入（只做 signal-safe 写），配额在 Linux 真节流；去不到则 doctor 诚实 + 文档冻结 | F-A→A-A |
| G2 | 子进程 OOM 分数恒继承（`src/` 零引用 `OomScoreAdj`；grok 警示缺 reset 则保护变毒药） | core 有面，本仓 `ExecRun` 未透传 | 布防子进程显式分数（如 500 易杀），引擎 -200 保持；fail-soft | F-B→A-B |
| G3 | 超时/取消立即 Kill，无 grace（opencode 3s / codex 50ms / grok 1s 三家皆有） | `ICommand` 一次性终端无 grace 形（E 章 T-E10 已登记） | core 新增 `IChild` 级 grace 等待，本仓超时路径 1s TERM→KILL（编译/测试长尾值，取 grok） | F-C→A-C |
| G4 | Landlock 缺席（codex `landlock.rs` 现货；本仓 bwrap-only，mac/win 无面） | core 无面（E 章 EQ2 队尾） | core Landlock 面 + 本仓 fail-closed 分支；mac/win 仍诚实拒绝 | F-D→A-B |
| G5 | 超帽只截断不落盘（opencode `truncate.ts` 超帽全量落盘 + hint；本仓 `TruncateToolResult` 止于 marker） | exec 输出无产物分流（fetch 有 `FetchOverflowToArtifact`，exec 无） | exec 超帽全量落产物 + 预览 hint（含路径），落轨仍记截断后 | F-E→A-E |
| G6 | 审批每次打扰（key=精确 raw JSON；codex 批准即加规则 / opencode once-always + arity 归一） | 无沉淀语义 + 无命令归一 | exec 批准加 `once/always`（always 沉淀会话级前缀键，前缀归一 `BashArity` 形）；缺省仍精确匹配（保守不变） | F-F→A-F |
| G7 | 双点 CPU 合并语义（`ExecTimeoutCpuMin` vs `ApplyCpuTimeoutCap`，两处各写阈值形） | E 系列样板遗留 | 单源收敛：env 侧只调 exec 侧纯面，不各写条件 | F-G→A-G |
| G8 | v1 主机 RAM 活读缺席（doctor `ram=unknown`，E 章 D3 诚实分支） | core `os.procinfo` 只读 v2 | core 补 v1 读取（`memory.limit_in_bytes` + `cpu.cfs_quota_us`），doctor 照常展示 | F-H→A-H |
| G9 | 启动期上限不可观测（grok `limits.rs` 启动读 rlimit/cgroup 进诊断；本仓只在 doctor 按需读） | 无启动快照 | daemon 启动日志一行上限快照（rlimit + cgroup 源 + 生效帽），diag 可查 | F-H→A-H |
| G10 | bench 缺口（无 CPU 节流 / grace 时序 / 沙箱开销 / 溢出行） | E 系列只钉门测 | `bench_sched` 加准入行；grace/节流走门测时序断言，不建新框架 | F-I→A-I |

借鉴/拒绝（结合单机 Pascal 常驻定位）：借 codex 两级杀 + bwrap 分级探测 + helper 边界思想 + 批准即加规则；借 opencode 3s 强杀值思想（取值用 grok 1s，适配编译长尾）+ 双帽可配 + 超帽落盘 + once/always + 前缀归一；借 grok 软硬双限（host 不进组）+ 三档 OOM + 子 reset 闭环 + 弃尸不阻塞 + 启动快照。拒 opencode 无进程组杀（漏杀孙进程）、无界 `unbounded` 默认、`offerUnsafe` 语义；拒 grok 建组失败 fail-open（本仓 fail-closed）；拒 codex Landlock API 直抄（落 core facade 反哺）；拒单全局 FIFO 统一队列（保持 D37 三层）。

超越机会：Linux 预建池自迁入（避 vfork 禁区，三家皆无此形）；RLIMIT_AS + Job + cgroup 三源统一后的 doctor 真值矩阵（grok 只有采样）；Pascal 纯面（resolve/deny/deny-reason 单源 + 零 IO 全量可测）。

## F2. 整改任务（问题→方案→验收一一对应）

### F-A Linux CPU 配额真强制（G1，P0，core worktree 串行首位）
- 问题：主平台零强制，配额=文档帽。
- 根因：per-spawn 建组非 vfork 安全。
- 目标形态：daemon 预建 N=cpu 通道容量子组；子侧 fork 后 exec 前自写 `cgroup.procs`（open/write/close 三件，signal-safe，仿 grok reset 形）；父侧零 mkdir/write 竞态；建组失败 fail-closed（与 grok fail-open 相反，取 code888 纪律）；`cpu_limit_supported` Linux 真值翻转仅当池就绪。
- 方案（core worktree）：`platform.process.spawn` 加池面（建池/领槽/归还，daemon 启停期调用，不在热路径建组）+ 子侧自迁入 + `cpu.max` 写值（`quota/period` 由 pct 换算，cfs 配额语义）；INV 扩展；deep 门测加真节流（cpu-eater 在 50% 档 wall≈2×）。
- 范围：core 仓（spawn 面 + CONTRACT + deep）；code888 零改（`CpuQuotaPct` 透传已在 T-E9）。
- API/架构：只加法（新池面 + 子侧迁入），`spawn_opts` 形状不变；`cpu_limit_supported` 语义由恒 False 变池就绪真值（doctor 文面不变，值变真）。
- 前置：无（首个 core worktree）。
- 测试验证：core deep 真节流 + 建组失败 fail-closed 断言 + 池耗尽排队不断言崩；回本仓 `make test-tools test-runtime` 绿（透传零改）。
- 性能：热路径每 spawn 多 3 次 signal-safe 写（open/write/close），`bench_sched` 行钉住（增量 <5%）。
- 兼容迁移：Linux 行为由 policy-only 变真节流（重负载 exec 变慢是正确形态）；0=关不变；Windows 路径不动。
- 完成标准 A-A：deep 真节流绿 + fail-closed 绿 + 本仓双套件绿 + pin 跟进。

### F-B 子进程 OOM 分级（G2，P0，本仓单刀，无 core 新增）
- 问题：引擎 -200 可继承为毒药（子进程与引擎同分，OOM 时引擎先死）。
- 根因：`ExecRun` 未透传 `OomScoreAdj`。
- 目标形态：`ExecRun` 加 `AOomScoreAdj: Int32`（0=继承不写；布防子进程传 500 易杀；`NewProcessGroup` 载体复用内存帽守则）；`TExecCtx` 加尾部字段（0 缺省，存原值不钳制，判定走 `OomScoreAdjResolve` 单源：-1000..1000 界内，界外 pre-spawn 拒）；`BuildExecCtx` 盖入（0 不盖入）；引擎自保调用不变。
- 方案：`tools.base`（字段 + resolve 纯面）→ `tools.exec`（`ExecRun` 签名 + pre-spawn 拒 + 透传 core）→ `runtime.env/config`（盖入 + 启动调用零改）→ doctor 后缀（`oom=child:500/engine:-200` 真值）。
- 范围：`src/code888.tools.base.pas`、`src/code888.tools.exec.pas`、`src/code888.runtime.env.pas`、`src/code888.runtime.config.pas`、`src/code888.cli.support.pas`（doctor）、`tests/tools/test_tools.lpr`、三 CONTRACT 行。
- API/架构：加法字段 + 加法参数（旧双参调用点逐个补 0，不改语义）；`OutOfMemory` 判定不变。
- 前置：无，可与 F-A 时间并行（不同仓）。
- 测试验证：`+3`（resolve 界内外 + 透传（mock 命令面不断言内核值，只断言拒因与参数到达）+ doctor 后缀）；`TestExecMemCapKillsChildReal` 仍绿。
- 性能：零热路径成本（纯数据多一字段）。
- 兼容迁移：缺省 0=继承，行为零变；显式布防才分级。
- 完成标准 A-B：3 用例绿 + 双套件绿 + `grep -rn OomScoreAdj src` 出透传链。

### F-C 超时杀 grace 两级（G3，P0，core worktree 串行第二位 + 本仓消费）
- 问题：编译/测试类长尾无清理窗口，立即 Kill 丢刷盘物。
- 根因：一次性终端无 grace 形。
- 目标形态：core `IChild` 加 `WaitGraceful(AGraceMs)`（TERM→等→KILL，组杀语义保持 group-means-group）；本仓超时路径 grace=1000ms（取 grok，codex 50ms 只适交互取消）；取消路径 grace=0（用户意图立即生效，沿现行）；reap 有界 5s，超时弃尸不阻塞（取 grok）。
- 方案（core worktree）：`process.child` 加面 + CONTRACT + 门测（sleep 捕获 TERM 退 vs 忽略 TERM 被 KILL 双断言 + 组孙回收）；（本仓消费）`ExecRun` 超时臂改 `Spawn+WaitGraceful`（EQ1 队尾开项，仍在 `ExecRun` 内，不扩调用方）。
- 范围：core 仓 + `src/code888.tools.exec.pas`（超时臂一段）+ 门测时序两例。
- API/架构：加法面；`Output/Status` 一次性语义保留（grace 只在新臂）。
- 前置：F-A 合流后（同 core 仓串行）。
- 测试验证：core 双断言 + 本仓 `+2`（TERM 退码 vs KILL 码 + 孙回收）； flake 控制：时序容差 ≥200ms。
- 性能：超时路径 +1s 上限（仅超时时 सी）；正常路径零增。
- 兼容迁移：超时退出码形不变（124/timeout 文面）；取消语义不变。
- 完成标准 A-C：core 双断言绿 + 本仓双例绿 + 全量收尾 1 次。

### F-D Landlock 纵深（G4，P1，core worktree 串行第三位 + 本仓分支）
- 问题：bwrap 缺席即全拒，mac/win 无第二道。
- 根因：core 无 Landlock 面。
- 目标形态：core `process.sandbox` 加 `LandlockSpec`（纯数据：路径 allowlist + 能力位，Linux 6.x 真布防，其余恒 `False` fail-closed）；本仓 `ToolExec` 沙箱分支：bwrap 优先 → Landlock 次之 → 仍无则拒（拒绝文面区分 `bwrap unavailable` / `landlock unavailable`）；mac/win 诚实拒绝不变。
- 方案（core worktree）：sandbox 单元加面 + 探测 + CONTRACT + 门测（规则组装纯面全平台 + 真布防仅 Linux 门）；（本仓）分支加一档 + 双拒因 + doctor 沙箱行真值（`sandbox=bwrap|landlock|none(policy)`）。
- 范围：core 仓 + `src/code888.tools.exec.pas`（沙箱分支）+ doctor + 门测。
- API/架构：加法分支；`TSandboxSpec` 不改形（Landlock 经独立 spec，不混载）。
- 前置：F-C 合流后。
- 测试验证：纯面全平台 + 真布防 Linux 门 + 本仓双拒因 + doctor 行。
- 性能：探测启动期 1 次，热路径零探测。
- 兼容迁移：bwrap 宿主行为零变；bwrap-less Linux 由全拒变 Landlock 收紧（是正确收紧，需 CHANGELOG 注记）。
- 完成标准 A-B：上述绿 + CHANGELOG 行。

### F-E exec 溢出落盘（G5，P1，本仓单刀）
- 问题：大输出只截断，模型丢全文且无处可查。
- 根因：exec 无产物分流。
- 目标形态：超 `InlineBudget`（=64KiB，同 `TruncateToolResult`）或被截断即落产物文件（复用 fetch `FetchOverflowToArtifact` 语义：`truncated + outputPath` 双出，hint 含路径）；落轨记截断后（沿现行，会话不二次膨胀）；产物清理沿 fetch TTL（60s/32 项，不新建立制）。
- 方案：`tools.exec` 成功臂加分流（`FetchOverflowToArtifact(StdOut, 65536, WasTruncated)` 复用，不自写第二套）；结果文本附 hint 行（路径 + 字节数）；门测 `+3`（内联/截断分流/空不分流）。
- 范围：`src/code888.tools.exec.pas`（成功臂）+ `tests/tools/test_tools.lpr` + CONTRACT §5 行。
- API/架构：结果形状加法（hint 行），`TToolResult` 类型不变。
- 前置：无，可与 F-B 并行（同文件不同臂，串行合入，先 B 后 E）。
- 测试验证：3 用例绿；`test_phase1` 零回归（结果文本多 hint 行只在超帽时）。
- 性能：超帽路径多一次文件写（产物本就该落盘）；内联路径零增。
- 兼容迁移：超帽输出多一行 hint（消费者按 marker 解析需容忍，CONTRACT 注记）。
- 双阈正交（M14-L6 skeptic 收敛）：进程侧缓冲帽（`ExecMaxOutputFor=min(64MiB, memCap)`，防洪水）与会话内联落盘阈（64KiB）互不合并；缓冲帽击穿（`Out.OutputLimited`，core 已 Kill 子进程）走上限熔断臂（`ExecOutputLimitedHint` 单源文面，记帽内前缀 + 上限标记，不伪装全文，不走 offloaded hint）；内联预算恒 `MAX_TOOL_OUTPUT_BYTES`（`LInlineBudget`）。
- grace-drain（core 反哺，F-C 纵深）：`WaitGraceful` 到期前等待期 + 宽限循环同步排空管道（`DrainPipePair` 1ms 切片，`FMaxOutput` 熔断直达收尸记 `Limited` 不伪装超时；早期退出沿 `LExpired` 闩语义）；无排空时大输出子进程写满 64KiB 管道缓冲即阻塞、到期恒判超时（`seq 1 20000` 实证：108894B 于 65536B 冻结至到期 TERM），有排空毫秒级收尸全文。core 门测 `TestWaitGracefulDrainsBigOutput`（`seq 1 20000`，30s+1s grace，不限缓冲：exit 0 + 全文 + 尾 intact，2ms）。
- 完成标准 A-E：3 用例绿 + CONTRACT 行 + 全量收尾。

### F-F 审批沉淀与前缀归一（G6，P1，本仓单刀，跨 permission/runtime）
- 问题：同一命令换参数重复打扰。
- 根因：key=精确 raw JSON，无沉淀。
- 目标形态：exec 审批加 `once/always`（always 沉淀会话级前缀键：`exec:<principal>:<arity>`，arity=`BashArity` 最长前缀胜形，Pascal 纯面）；缺省仍精确匹配（保守不变）；always 需显式用户选择（TUI/CLI 复核通道回值扩展，不静默升级）。
- 方案：`workspace.permission`（前缀归一纯面 `ExecApprovalKey`）+ `runtime` 审批表（`always` 沉淀表，会话删随清，沿 approval 注册表 4096 有界哲学）+ `tools.exec` 复核调用点（verdict 扩展 once/always）。
- 范围：`src/code888.workspace.permission.pas`、`src/code888.runtime*.pas`（审批表段）、`src/code888.tools.exec.pas`（调用点）、门测两套件。
- API/架构：key 语义加法（精确键仍命中；前缀键仅 always 命中）；wire 不变。
- 前置：无，可与 F-B/F-E 并行（不同文件）。
- 测试验证：`+4`（归一三例 + always 沉淀命中 + 会话清表 + 精确缺省不受影响）。
- 性能：表操作短临界小表，零热路径增。
- 兼容迁移：缺省行为零变；always 为显式选择。
- 通道全链（M14-L6 skeptic 收敛）：`TConfirmCallback` 扩展 `out AAlways`（三元；旧二元生产者恒置 False）→ `TOpsShared.ApprovalPutAlways`（`ApprovalStorePutAlways` 直写）→ `TTurnOpsPart`/`TSubagentOpsPart` 窄桥 → `TRuntimeTurnHost`/`TRuntimeSubagentHost` → turn `PrepareToolCall` + subagent `SubagentAuthorizeCall` 双批准臂写前缀键（精确键优先拒接恒胜，其次前缀批准命中免问直行；拒绝/无前缀只记精确键）→ TUI `TConfirmBox.Always`（`AnswerConfirmAlways`，`a` 键 `ckoApproveAlways`，B69 批准清空 feedback 保持）→ `AskConfirm`/`ConfirmAsk` 出参。门测：`TestSubagentAlwaysSettles`（真 `Decide` + 真 `SubagentAuthorizeCall`：首轮沉淀双键、次轮异参同前缀免问直行零复调、前缀拒因注入直达）+ `TestRuntimeToolConfirmAlwaysSettles`（turn 真路径双工具轮：首轮问一次沉淀，次轮同前缀零复调双轮 ok）+ `TestExecApprovalPrefixAlways`（纯面 + 存储语义）。
- 完成标准 A-F：4 用例绿 + permission/runtime 双套件绿。

### F-G CPU 合并单源（G7，P1，本仓单刀）
- 问题：双点各写阈值形，漂移温床。
- 根因：E 系列样板。
- 目标形态：`ApplyCpuTimeoutCap` 只调 `ExecTimeoutCpuMin`（一行转发，条件不各写）；`check-duplication` 加规则（`cpu*1000` 字面唯一出处 exec.pas）。
- 范围：`src/code888.runtime.env.pas` + `scripts/check-duplication.sh` + `tests/runtime/test_sched.lpr`（既有 `TestExecMaxOutputCpuMin` 覆盖）。
- 前置：无。
- 测试验证：既有用例绿 + `grep` 唯一断言。
- 完成标准 A-G：转发落地 + 规则绿。

### F-H v1 活读与启动快照（G8+G9，P1，core 小面 + 本仓 doctor）
- 问题：v1 主机预算诚实但无用；启动后上限无快照。
- 根因：core 只读 v2；无启动快照。
- 目标形态：core `os.procinfo` 补 v1（`memory.limit_in_bytes` + `cpu.cfs_quota_us/cfs_period_us`，v2 优先，v1 回退，皆无即 unknown）；daemon 启动日志一行快照（`ram/cgroup/rlimit/生效帽`）；doctor 第 6 行照常展示（值由 unknown 变真值）。
- 方案（core 小 worktree，可与 F-D 串行队尾）：procinfo 加 v1 回退 + CONTRACT + 门测（fixture 注入，不依赖真 cgroup）；（本仓）启动快照一行 + doctor 零改形。
- 范围：core 仓 + `src/code888.cli.support.pas`（doctor 值源）+ 启动链日志行。
- 前置：F-D 合流后（同仓串行队尾）。
- 测试验证：core fixture 双断言（v2/v1/皆无）+ 本仓 doctor 行（含真值形）。
- 完成标准 A-H：上述绿。

### F-I bench 与门禁补齐（G10，P1，收尾）
- 问题：节流/grace/沙箱开销无 bench 行。
- 目标形态：`bench_sched` 加准入行（乘法准入 O(1) 断言沿 E 章）；grace/节流走门测时序断言（不建新框架，沿本仓纪律）；`bench-check.sh` 阈值零改（只加行）。
- 范围：`benchmarks/sched/` + `scripts/bench-check.sh` + `docs/tools/tests/focused-gate.md` 计数行。
- 前置：F-A–F-H 全合流。
- 完成标准 A-I：bench 行绿 + focused-gate 计数同步。

## F3. 实施顺序、依赖与并发优化

- Wave 0（本仓只读冻结）：F-G 单源 + F2 任务书定稿（接口形状先行，core 不预留死字段纪律保持）。
- Wave 1（本仓三并行，文件集不交）：F-B（base/exec/env/config）∥ F-F（permission/runtime）∥ F-E（exec 成功臂，合入时排在 B 后串行，同一文件先后合）。
- Wave 2（core 串行一）：F-A（池+自迁入）→ pin 跟进 → 本仓零改重验（`test-tools test-runtime`）。
- Wave 3（core 串行二）：F-C（grace）→ 本仓超时臂消费。
- Wave 4（core 串行三）：F-D（Landlock）→ 本仓分支消费。
- Wave 5（core 串行四）：F-H（v1+快照）。
- Wave 6（收尾串行）：F-I → F-G（若提前未做）→ 文档同步（四 CONTRACT + codeServer888 §5b/§6b 差值行 + CHANGELOG）→ 全量 `make test` 1 次。
- 并发上限：写任务窄并发 ≤2；core worktree 一次一个；重型构建全机 `flock -n` 三槽位 + `timeout 1200`，排队有界 5min/心跳 30s；本机 load>44 或 `/`>90% 时只用槽位 1。

## F4. 覆盖矩阵（问题→任务→验收；无遗漏）

| 问题 | 任务 | 验收 | 本轮状态（2026-10-07） |
|---|---|---|---|
| G1 Linux 配额 | F-A | deep 真节流 + fail-closed + pin 跟进 | core 落定：配额池真节流（deep F-A 2 例，1.9s 节流证据）+ fail-closed + EnableCpuDown 叶子跳过；已合流 main `17124ed986` + pin 已跟进（rev `17124ed9862ddb2335a61ed6e36fa9377e42a344`，check-core-pin PASS） |
| G2 子 OOM | F-B | resolve+透传+doctor 三用例 | 落地：config 单源 + base 转发 + exec 透传 + daemon 门 + doctor 行 + 门测 F-B（tools 238 内，schema 第 48 键 + oom ±1000 界） |
| G3 grace | F-C | core 双断言 + 本仓双例 | core 落定：TimeoutGrace TERM-then-KILL（合作/非合作双断言）+ TermKill 真值修复（默认处置 3 原子例，deep 45/0）；本仓消费落地：ExecRun 双路径恒带 grace 1000ms + 超时非 OOM 断言 + tools 238/0（提交 e83814e） |
| G4 Landlock | F-D | 纯面+真布防+双拒因+CHANGELOG | core 落定：ABI 探针 + confine 三件套 + sandbox 转发门测（sandbox ALL PASS + heaptrc OK）；本仓双拒因消费落地：bwrap→Landlock→fail-closed（`landlock confine failed`/`landlock unavailable`）+ 字面门测 + tools 238/0（提交 e83814e）；收尾硬化（D6）：true-目标 5s 预检探针 + 完整规格透传（子经 `SandboxLandlockRestrict` 单源 restrict）+ 子异常收拢 125，活验证真布防（受限 echo 通/写根拒）+ tools 238/0（K4 5ms 确定性） |
| G5 溢出落盘 | F-E | 三用例 + CONTRACT 行 | 落地：判定+产物写+成功臂分流 + 门测 F-E + CONTRACT §5 行 |
| G6 审批沉淀 | F-F | 四用例 + 双套件 | 落地：arity/前缀键/沉淀表/双调用点 + 门测 F-F + 双套件绿 + CONTRACT §9 行 |
| G7 双点合并 | F-G | 转发 + duplication 规则 | 落地：owner 收敛 exec.pas + env 经纯面 + 规则 15 + CONTRACT 行 |
| G8/G9 v1+快照 | F-H | fixture 双断言 + doctor 行 | 落地：core v1 回退 + procinfo 10/10 + doctor 值源复用；启动快照行 `code888 daemon: limits …`（`ExecLimitsRowDetail` 单源，去前缀与 doctor 第 6 行逐字一致，门测 `daemon limits snapshot line` 三形钉死） |
| G10 bench | F-I | bench 行 + gate 计数 | 落地：bench_sched ExecAdmit 行 + bench-check 阈值 + 全绿 |

## F4b. 本轮 Deviations（事实优先，Plan 基线修订记录）

- D1（范围内修订，已执行→扩展）：core main 前移丢失 memcap/E-Q1 面（live main 零引用 MemoryLimitBytes/CpuQuotaPct/OomScoreAdj；E-Q1 只存 task/cpuquota-20261005 非 main 祖先）。按 F 章 Wave 2 前置原则，在隔离 worktree `2026-10-07-m14l6-reland`（分支 `m14l6-reland`，一次一个，串行）reland 两面 + 新增 `ICommand.OomScoreAdj` 链式面，主仓 main 未动。串行纵深继续同 worktree 落定（F-A 配额池真节流 + F-C TimeoutGrace + F-D Landlock + F-B OOM 链 doc + F-H v1 回退 + process CONTRACT 2.27），共 12 提交：reland 4（ac8a399564/39175d1781/65ebfce5/89312149）+ F-A 池（4d68ceab）+ F-C 臂（ef98cd53）+ F-D 纵深（217e023f）+ F-C TermKill 真值修复（2ada742b）+ F-D 转发门测（80f70247）+ CONTRACT 行（e426ce8e）+ 关联回补（61988a34 http/thread + f9a2241f17 tui ClearSelection），已合流 main（17124ed986，零冲突，他人 tui.canvas.view 脏改动原样保留）。pin 已跟进（rev 17124ed9862ddb2335a61ed6e36fa9377e42a344，check-core-pin PASS）。
- D2（范围内修复，已执行）：reland 带回两处旧语义，已按 pin 记录的正确语义修复并提交：① INV-15 分类器回退为“非零退出即 OOM”（1e22f5e4 已修正为仅信号死亡）→ 恢复 signal-only，tools 236/1 归零 237/0；② plain Wait/WWO 超时/取消/输出上限丢 group-means-group（631cdda6）→ 五处恢复 KillTree，core deep 37/1 归零 38/0。
- D3（范围内解耦→关联回补，已执行）：doctor/整机在 reland-core 下不可编译——基线漂移（`IWebSocket.Abort` cde9d75、`ServeAcceptedHttpConn` e50f4c6、`IThreadPool.ShutdownTimeout` 34e7968 同属未合流分支；relay.link.pas/server.http.pas/daemon.pas 本轮零改）。三面已按原文逐字回补进 `m14l6-reland` 同 worktree（提交 61988a34：http.server 44 行 + websocket 21 行 + thread 101 行，零重叠）：doctor 探针直驱第 6 行全绿（PROBE-DOCTOR PASS，默认/代表/越界三形）；整机二进制仍缺 `IInputEditor.ClearSelection`（tui 面，后继分支未合流——doctor 面不经 tui，证据有效）。support doctor 面与 relay.link 常驻解耦（auto→wss 一行落定）保持；D5 同理收敛。
- D4（范围更新：后继串行位已落定，不扩大）：F-A 池化真节流、F-C grace 新终端、F-D Landlock 均已在 `m14l6-reland` 同 worktree 串行落地并提交（见 D1 扩展）；core 已合流（`17124ed986`，脏改动原样保留）+ pin 已跟进；F-H 启动快照行已落定（本仓单源抽取 + daemon 接线 + 门测）；本轮已完成 Wave 0–1（冻结+本仓三刀+F-H 半刀）与 reland 前置修复 + Wave 2–5 core 纵深 + 合流。
- D5（范围更新：已收敛，不扩大）：`IWebSocket.Abort` / `ServeAcceptedHttpConn` / `ShutdownTimeout` 回补属 doctor 可编译的前置关联面（与 F-A–F-I 零交，逐字回补 + 本仓零改），随 D3 落定；`ClearSelection`（tui 面）仍为后继，不顺手扩。
- D6（范围内修复，已执行）：收尾重验发现 K4（`sandbox unavailable refuses`）237/1 抖动（sweep 取证曾误记 exit=0），根因三层：① `TryLandlockConfine` 自重入 `ParamStr(0)`，门测二进制无 `--landlock-confine-child` 位（仅真实 code888 宿主实现），重执行自身全量套件烧满 120s 默认超时（实证：`--help` 亦被忽略跑全套件）；② 真宿主侧亦崩溃：`Halt(RunLandlockConfineChild)` 无 handler，spawn 失败以 217 逃逸（框架错非 RTL Exception，消息丢失）；③ 真布防缺失：子内手造 `{Writable=[root]}` 退化规格，逻辑根之外全拒绝（`/bin/true` EPERM，Landlock 默认拒绝语义正确、宿主接线错误）。修复（本仓两文件，core 零改）：`TryLandlockConfine` 加 true-目标 5s 预检探针（`true` 不可解析/探针非零/超时一律 fail-closed 落双拒因；门测 PATH 钳制下零 spawn、5ms 确定性拒绝）；父传完整规格计数定宽 argv（`flag exe root roro nw w.. nr r.. [args]`），子以 `SandboxLandlockRestrict` 单源映射执行 restrict（`text.conv.TryStrToInt` 解析，畸形即 125）；子载荷异常收拢 125（framework `Exception` 取消息 + alien `TObject` 给类名）。活验证：受限 `/bin/echo hi`→`hi`/exit 0，受限写 `/`→EPERM 拒绝，截断协议→125 用法错；tools 238/0（K4 5ms）。

## F5. 最终验收流程（严格可执行；每步记录通过/失败/跳过三数，红即停）

```sh
git status --porcelain && git log --oneline -5 && git worktree list
cat NEXTPAS_CORE.pin
NEXTPAS_CORE=<reland-core>/core make check-modules && NEXTPAS_CORE=<reland-core>/core make check-duplication && make docs-check
# 本轮证据（{SCRATCH}=implementer 目录；core 已合流 + pin 已跟进，
# 故门禁经 make check-core + 真二进制直驱）：
# - {SCRATCH}/m14l6-tests.log：tools 238/0 + phase1 174/0 + config 64/0
#   + permission 121/0 + sched 41/0 + k8 4/0；core deep 45/0 + sandbox ALL PASS
#   + confine PASS + procinfo 10/0 + thread 24/0（全 heaptrc OK）
# - {SCRATCH}/m14l6-gates.log：check-core PASS（pin 17124ed986）+ check-modules
#   PASS + check-duplication PASS + docs-check PASS + bench-check(sched) PASS
#  （sched.ExecAdmit.mult 4.6µs ≤ 30µs）
# - {SCRATCH}/m14l6-doctor.log：真二进制 doctor 第 6 行（plain+json 真值）
#   + 活 daemon 启动快照行（flush 预 serve，落盘可查），同源同字面
```

core worktree 每任务独立执行（以 core worktree 内 `core/AGENTS.md` + `core/docs/design-conventions.md` 命令为准，记录命令 + 三数；core main 有未提交改动先停问；合回后 `git worktree remove` 清理）。全绿后同步 `ROADMAP §8` 与本章状态，作者显式授权后分模块提交（`feat(tools): … / feat(runtime): … / feat(config): …`；core 侧提交归 core 仓）。分支删除等待用户确认。

## F6. 三轮审查记录（本版已修复，只留终版）

- 完整性审查：G1–G10 全对 F-A–F-I。初稿遗漏已修复：① G9 启动快照无归属（现归 F-H）；② G7 无 duplication 规则（现归 F-G）；③ F-E 与 F-B 同改 exec.pas 未定合入序（现 Wave 1 内串行 B→E）；④ F-H 与 F-D 同仓未串行（现 Wave 4→5 串行）。
- 一致性审查：初稿 F-A 父侧迁入（vfork 禁区重犯）→ 改子侧自迁入；初稿取消路径同 grace 1s（用户意图延迟）→ 改取消 grace=0；初稿 Landlock 混载 `TSandboxSpec`（旧档位语义污染）→ 改独立 spec；初稿溢出清理新立制（重复 fetch TTL）→ 改复用；初稿 always 默认沉淀（保守破坏）→ 改显式选择。
- 可执行性审查：每刀修改对象到文件/函数级；验证命令均为现存 `Makefile/scripts` 目标（core 侧以 worktree 内文档为准）；完成标准均为可断言谓词；F-A 热路径成本有 bench 上限；F-C 时序容差显式；F-D mac/win 诚实拒绝可测。
- 并发优化：Wave 1 三并行（文件集不交，exec 同文件先后合）；Wave 2–5 全串行（同仓一次一个 worktree）；Wave 6 收尾串行。总写并发 ≤2，读多写少。主仓直写需确认；core 反哺 worktree 隔离一次一个。

## 附录 F-A 三仓锚点（引用不搬运）

- codex：`core/src/exec.rs:63` 10s 默认（本仓 60s 取 opencode 侧，不取 10s）；`:68-71` 50ms 取消宽限 + `TIMEOUT_CODE=64/124`；`:1024-1081` 两级杀 + 进程组；`sandboxing/bwrap.rs:36-70` 分级探测 + PATH 劫持排除；`sandboxing/landlock.rs:22-67` helper 自调用组装；`execpolicy/` 独立规则 crate + 批准即加规则。
- opencode：`tool/shell.ts:347` 2min 默认；`:550,554` 3s 强杀；`tool/truncate.ts:12-18` 双帽可配 + `:87-140` 超帽落盘 + hint；`permission/index.ts:110-168` once/always；`arity.ts:1-9` 前缀归一；`util/queue.ts:21-31` 定宽 `work()`（仅形状）。
- grok-build：`computer/local/cgroup.rs:53-67` 软硬双限 + host 不进组 + 建组失败 warn（本仓取 fail-closed，拒其 fail-open）；`daemonize.rs:60-64` OOM 三档 + `lib.rs:112-169` 子 reset 闭环（signal-safe）；`terminal.rs:2960-2984` 1s/5s 两档 + 弃尸不阻塞；`util/limits.rs` 启动期快照。

# M14-L5-② tcp跨物理主机局域网整改 Plan（现行单源追加章 · 2026-10-08）

> 本章是该目标的执行单源。执行只认本章，进度只认 `docs/plans/ROADMAP.md`。
> 目标：`docs/plans/codeServer888.md` §13.1② —— 重入条件为第二物理主机就位（异 IP、可路由、防火墙放行）；DoD 为跨主机拨通 + 同 §9b 四场景在 TCP 下全绿；单机 NIC 绑定绿不等价跨主机。
> 门测锚点：`reentry cross-host tcp (gated 2)`（`CODE888_TEST_CROSS_HOST=tcp://host:port` + `CODE888_TEST_CROSS_HOST_TOKEN`，缺席 Skip）+ `peer matrix lan four behaviors`（常驻自供端点）+ `test_daemon` LAN 6 + C10 LAN 批次。
> 范围限定：主模块恒为 `server`（先读 `docs/server/CONTRACT.md` 再实现再 `tests/server` 绿）；允许碰 `cli.parse/cli.serverops/cli.support` 薄客户端拨号形态 + `config` hub.transport 口径 + `tests/server/test_http/test_daemon/test_phase1` + 相关 CONTRACT/主源/focused-gate 指针文档。`runtime/session/tools/tui` 业务零改；core 零改（TLS/QUIC-UDP 缺口只留 worktree 指针，到达刀开 worktree）。
> 纪律：底层只 `nextpas.core.*` facade（`TcpListen/TcpConnect/UnixConnect`），禁 RTL 直用；禁 `http.impl.*` 直链；一次主攻一个模块；关键设计写借鉴/拒绝/理由，实现不 `uses` 对照仓；core 零改动不开 worktree（本轮不开，到达刀开）。
> 语言风格：陈述采用肯定语气，直接说明形态与判据。

## X0. 基线事实（2026-10-08 只读证据，本章证据底座）

- 入站监听已落地：`src/code888.server.daemon.pas:3150 TcpListen(AAddr,APort)` + `ServeAcceptLoop` 同 UDS 共路；`src/code888.cli.parse.pas:387-416 LanBindClass/LanDialHost/LanBindIsNonLoopback` 纯面单源；`src/code888.cli.serverops.pas:197-204` 非回环分支（无 token 拒启 + 提示 token 位置）；`src/code888.cli.support.pas:562-590` doctor 第 7 行 `lan tcp probe` 只报不拦。
- 出站语义冻结：`src/code888.server.relay.link.pas:568-600 RelayTransportEffective/Gate`（auto/空→wss，quic 无门面拒，未知拒）；`Transport` 仅统计/审计键用，拨号恒 WSS（`server/CONTRACT.md:342` 出站行）；`codeServer888.md:82` 传输表 `tcp` 行“仅限局域网，不进公网默认”与出站行“仅键用”构成双语义（见 X-G3）。
- 生产客户端只拨 UDS：`src/code888.server.udsrpc.pas:173-204 UdsDial` 只走 `UnixConnect(ASockPath)`，`UdsRpcCall/UdsAnalyzeTurn` 全经此路；`src/` 内 `TcpConnect` 零生产调用（仅 `tests/server/test_http.lpr` gated ②与 peer matrix 直拨）。跨主机下产品 CLI/TUI 无 TCP 拨号路径。
- 门测现状（代码静态结论，本轮只读未执行）：`test_daemon` LAN 6（`test_daemon.lpr:1067/1099/1134/1165/1235/1280`，回环/通配/空 token 段/S1/S2/S3）+ C10 LAN 批次（`:3590-3611`，`CODE888_TEST_LAN_IP` 在场加跑，缺席单回环轮）+ `test_phase1` 纯面 4 + `test_http` lan-ip dial 桩 listen（`:1022`，同进程双线程，非真跨机）+ reconnect timing（`:1136`）+ stitch（`:1333`，L5-④）+ peer matrix 自供端点 S1–S4（`:3112`，`TcpListen('0.0.0.0')` + 回环拨）+ gated ②真跨机 S1/S2/S3（`:3307`，S4 门测内不重跑，`:3625-3626` 指外部 harness）。
- 状态矛盾：`test_http.lpr:3300-3306` 头注写“M14-L5-② DONE（2026-10-07）：第二主机真 daemon 上跨机四行为全绿，证据见本轮 cross-host.log”；`d5d2d8b/884eaf9` 提交说明称容器 `172.17.0.2` 上 18 检查绿 + 46 绿；但 `docs/plans/verify/` 内无 `cross-host.log`/`gated-remote.log` 落盘，`ROADMAP §8:1196` 仍为六项 DEFERRED，本文件无独立 ② 章（仅 `R-T1②` 行级）。缺席 `CODE888_TEST_CROSS_HOST` 时 gated ②整用例 Skip，默认门零跨机证据。
- 三仓实证（只读对照仓源码，不抄 API）：codex `app-server-transport/src/transport/websocket.rs:135-143` 非回环无鉴权拒启 + `websocket-auth/src/lib.rs:279-282 is_unauthenticated_non_loopback_listener`（回环之外无 mode 即拒）+ `authorize_upgrade` bearer 常量比较（capability-token SHA256 / signed-bearer  expiry）；控制 socket `unix_socket.rs:97-117` bind + `0600` 权限 + startup lock；远端指引为 localhost-only + SSH 端口转发（`:72` binds localhost only）。opencode `packages/server/src/auth.ts:31-48` 密码 Basic（`OPENCODE_SERVER_PASSWORD`）+ `cors.ts:14` 回环放行，同仓 server+cli。grok-build leader 独立进程 + 三级准入 + 有界 inbox + 送达等式（本仓 C3/F5/C11 已借）。
- 不确定项（明确标记，非事实）：`[未验证]` 本轮未执行任何门测，上述绿/Skip 均为代码静态结论；`[未验证]` CI 是否置 `CODE888_TEST_LAN_IP/CROSS_HOST`；`[未验证]` 跨机 200 洪泛 harness 入口是否存在（未搜到对应脚本）；`[未验证]` IPv6 `::` 通配跨机可达性；`[未验证]` 高负载下 peer matrix S4 稳态区间命中率。

## X1. 问题—根因—目标总表（全部有行级证据，每行必有任务与验收）

| ID | 问题（证据） | 根因 | 目标形态 | 任务→验收 |
|----|--------------|------|----------|------------|
| X-G1 | 状态失实：门测头注 DONE 与 ROADMAP DEFERRED 并存，`cross-host.log` 未落盘（verify 目录仅 quic witness + bench，无 cross-host；`git log --all --oneline -- docs/plans/verify/cross-host.log` 空） | 容器一次性验证未落盘即标 DONE，单源口径未收敛 | 状态诚实化：头注改 DEFERRED 重入中（在场绿/缺席 Skip），证据链补落盘模板，ROADMAP/CONTRACT/focused-gate 口径单源 | T-X1→A-X1 |
| X-G2 | 生产无 TCP 拨号路径：`UdsDial` 只 `UnixConnect`（udsrpc.pas:173-204），`src/` 零 `TcpConnect` 生产调用；CLI/TUI 跨主机无法用产品代码连远端 daemon | 入站先行，客户端后刀未立项 | `server.tcprpc` 薄拨号（`TcpRpcCallWithTimeout`：`TcpConnect(host,port)` + 读写 deadline + `UdsTransact` 同语义复用，不复制帧逻辑；`Reached/Ok/鉴权消费/终态分类` 与 UDS 同形）+ CLI 短命令经 TCP 可达（`session list/state/export` 先行，`analyze` 后行，见任务节）；TUI 仍 UDS，TCP 只给 CLI 远端运维 | T-X2→A-X2 |
| X-G3 | 传输双语义混淆：`codeServer888 §5:82` tcp=局域网自托管 vs `server CONTRACT:342` Transport 仅键用拨号恒 WSS；新人误把 relay.transport=tcp 当 daemon 入站开关 | 入站监听与出站 relay 同名 tcp 未分词 | 术语冻结：入站称 `daemon --addr/--port` 监听绑定，出站称 `hub.transport` 落定键；三处同语冻结（主源表行 + CONTRACT 出站行 + link 头注），代码不建新抽象（YAGNI 保持） | T-X3→A-X3 |
| X-G4 | LAN 明文 + 单 token：TCP 帧为长度帧 JSON-RPC 明文，`code888/auth` 单静态 token（server.auth 0600），无 per-device 票据/吊销/TTL；`§6` 每设备独立票据未落实到 TCP daemon | S15 单 token 先行，设备票据后刀未到 | 本轮 fail-closed 收敛不做 TLS：非回环无 token 拒启保持 + token 分发 runbook（0600 拷贝 + `CODE888_SERVER_PASSWORD` 注入 + 轮换指引）+ `doctor` 探活行保持只报不拦；TLS/设备票据列 core/到达刀指针（TLS 经 core `tls` 门面 worktree 反哺，本轮零实现） | T-X4→A-X4 |
| X-G5 | 组网 runbook 缺失：第二主机 IP/端口靠手填 env，防火墙/路由/端口冲突/复用 home 撞快照只有门测注释零散提及（run id 唯一防撞见 `:3525` 注释），无独立 runbook | 门测开关先行，运维文档未立项 | `docs/server/CONTRACT.md` §3.1 补 LAN 组网节（绑定三形 + 防火墙放行 + 端口选择 + 双端不同 home + token 分发 + `doctor` 第 7 行解读），与门测开关同语，不复制实现 | T-X3→A-X3 |
| X-G6 | S4 跨机洪泛门测外置：gated ② `:3625-3626` 声明 S4 由外部 harness 覆盖但仓内无脚本，`cross-host.log` 缺席；`200`（注释）vs `160`（C10 `TIER_C`）vs `ExpectRun+24`（peer S4）三数无互引 | 洪泛先在本地/C10/peer 落定，跨机端点重跑未落仓 | 跨机 S4 落仓：`e2e/` 下新增 `cross_host_flood.py`（复用 C10 判定：完成+shed=N、shed 区间、具名 `local-d37`、无意外码、送达闭环；规模与 C10 同源 `TIER_C=160`，注释 `200` 改 `160` 或注明差值缘由），gated ② S4 行改指该脚本 + 落盘 log 模板；缺席仍 Skip | T-X5→A-X5 |
| X-G7 | 文档重复与计数漂移：focused-gate ②增量段全文两遍（`:268` 与 `:274` 后）；peer matrix `70/69` vs `60/59` 两口径；doctor `6` vs `6→7`；test_http `32/39/50/62/68/75` 各为时点冻结无单源 | 一刀一行追加未设单源计数行 | 文档单源化：focused-gate 留一 ② 块（删重复段）+ 计数以 `make test-server` 实测为准并注明时点 + doctor 行冻结（第 6 行 limits / 第 7 行 lan probe）+ 本章为 ② 现行单源 | T-X6→A-X6 |
| X-G8 | TCP LAN 性能空白：无 LAN vs 回环 vs UDS 时延/吞吐对照；L4 三口径（turn/reactor/sched）不含 TCP 形态，阈值零覆盖 | 性能先量本地引擎，传输形态未纳入 | bench 扩展：`bench_turn` 加 LAN 批次（回环基线 + `CODE888_TEST_LAN_IP` 在场加跑，缺席单回环轮零加时，与 C10 同形；只记均时/吞吐，不设硬阈值，结果落盘 `docs/plans/verify/`，不改 L4 阈值） | T-X7→A-X7 |
| X-G9 | IPv6/通配/端口边角未钉：`LanBindClass` 认 `::`（parse.pas:387-399）但门测只有 `0.0.0.0` 通配 + 回环拨（daemon `:1099-1123`），`::` 零覆盖；端口 0 系统分配 vs 固定端口重绑只有 stitch 桩覆盖 | 纯面先行，边角门测未补 | 纯面增量：`LanBindClass('::')=lbWildcard` + `LanDialHost('::')='127.0.0.1'` 断言进 `test_phase1`（既有三件旁加一用例，不另起套件）；daemon 通配批加 `::` 尝试（不可用即 Skip，不红） | T-X2→A-X2 |
| X-G10 | 客户端无续传：服务端有 cursor/isReplay 去重（agent 真路径），但 CLI 短命令一次一连无 cursor 续传，跨机断线需手重查；TUI 跟随 queue 未跨机 | 短命令无状态设计，续传只在服务端 | 本轮不做有状态远端 TUI：CLI 远端失败指引（`--addr/--port` 不可达即明确退出码 + `doctor` 解读），cursor 续传仍由服务端 gated ② S3 覆盖；持久远端 TUI 列后继（另刀，需设计） | T-X2→A-X2 |
| X-G11 | `CODE888_TEST_CROSS_HOST_TOKEN` 未进 config allowlist（`tests/config/test_config.lpr:1250-1255` 8 键无 TOKEN，Makefile 透传 9 键有 TOKEN） | 开关与 allowlist 分两刀 | allowlist 补 TOKEN 或显式注记测试开关免 allowlist（二选一，改一处，门测钉住）；不改产品语义 | T-X6→A-X6 |
| X-G12 | relay.link 出站与 daemon 入站锁序/关停已冻（C1–C11/F1–F13/SHUT），TCP 入站新增拨号不得破关停等式（送达 `Enqueued=Flushed+PumpLost+SlowDrop+DetachLost`，`DropClosed` 帧列） | 关停已收敛，新增路径须同口径 | 新增 `tcprpc` 只走既有 `UdsTransact` + ` finally 关连接`，记账仍归 daemon 侧既有五桶，不新增桶；门测不断言新桶 | T-X2→A-X2 |

借鉴/拒绝（结合本机唯一引擎 + 薄 hub + Pascal + core 唯一底座，不照抄）：借 codex 非回环无鉴权拒启（本仓 serverops 已同形，保持）+ bearer 常量比较（本仓 `ConstantTimeStrEq` 已同形，保持）+ localhost-only 默认 + SSH 转发指引（本仓补 runbook 指引，保持直连仅局域网）+ capability-token 思想（本仓单 token 先行，设备票据列到达刀，不在本轮造第二套）；借 opencode 同仓 server+cli + 密码 Basic（本仓 CLI 经同一 RPC 语义连远端，不另起 HTTP 形态）+ 调用点配额思想（本仓 D37/C3/C10 已有，不新增）；借 grok leader 独立进程 + 三级准入 + 有界 inbox + 送达等式（本仓 C1/C3/C5/C11/SHUT 已有，新增路径同口径，不另起）；拒 codex MASQUE/QUIC 默认（门面未到 Gate 拒保持）+ opencode 无界队列（本仓有界 + 具名 shed 保持）+ 公网入站监听（本仓仅局域网，公网只出站不起入站，保持）+ 多 hub 真相分裂（本仓单引擎真相，保持）。

超越机会（合理范围）：Pascal 单机确定性事件轨 + 纯面全量可测 + 双池分离 + 送达等式 + fail-closed opt-in 收敛为旗舰形态；peer matrix 自供端点作为零组网诚实本地证据（gated 缺席仍有 S1–S4 全 gate 内证据）为三家所无；确定性 run id（pid×tick）防复用远端 home 撞 stale 快照为本仓独有；本轮补齐具名指针 + 生产 TCP 拨号 + 跨机 S4 落仓即超越（保守即正确，不冒进）。

## X2. 整改任务（问题→方案→验收一一对应，按依赖/风险/收益排序）

### T-X1 状态诚实化（X-G1，P0，docs-only，先行，无前置）
- 问题：DONE 与 DEFERRED 并存，证据未落盘。
- 目标形态：`test_http.lpr:3300-3306` 头注改“DEFERRED 重入中（第二主机在场绿，缺席 Skip；单机 NIC 不等价跨主机；证据模板见本章 X5）”；`codeServer888.md` §13.1②/§13.1a② 行补“本章为 ② 现行单源（见 remediation X 章）”；ROADMAP 口径不动（仍 DEFERRED，非 DROP）。
- 方案：只改 1 源文件头注 + 2 文档行；零行为变；`cross-host.log` 缺席事实写入本章 X0（已写），不伪造历史证据。
- 范围：上列 3 文件；不碰实现/门测逻辑/pin。
- 前置依赖：无（本章 X0 即输入）。
- 测试与验证：`make docs-check` 绿；`grep -rn "M14-L5-② DONE" tests/server/test_http.lpr` 零命中；`grep -rn "cross-host.log" docs/plans/verify/` 缺席事实与本章一致。
- 性能要求：无。
- 兼容性/迁移影响：零；缺席 Skip 保持。
- 完成标准 A-X1：上列 3 断言绿；`check-duplication` 绿。

### T-X2 生产 TCP 拨号（X-G2/X-G9/X-G10/X-G12，P0，主刀，依赖 T-X1 行号）
- 问题：服务端可监听，产品端拨不出去；IPv6 边角空白；客户端续传缺位；新增路径须守关停等式。
- 目标形态：新单元 `code888.server.tcprpc`（`TcpRpcCallWithTimeout(host,port,token,reqJson,readMs)`：`TcpConnect` + 读写 deadline + 复用 `UdsTransact/UdsFillResult` 同语义 + `finally` 关连接；`Reached/Ok/ErrorCode/ErrorMessage` 与 `TUdsRpcResult` 同形；`TcpStateList/TcpControlStatus/TcpStateSnapshot` 三薄透传与 `UdsStateList` 同形）；CLI `session list/state` 经 `--addr/--port` 可达（`--uds` 互斥保持，有 `--addr/--port` 走 TCP，无则走 UDS/本地兜底；连上后硬错映退出 2，缺席回退本地，与 L2 短命令 RPC 同码）；`test_phase1` 加 `::` 双断言；远端失败指引文档化（退出码 + doctor 解读）。
- 方案：新增 1 单元（约 120 行，`uses` 只 `base/text.conv` + `server.rpc/client` 单源，不新增 core 依赖；需先改 `module-registry.md` server 行 + bridge 登记，不登记实现细节）+ `cli.sessionops` 两分支 + `test_phase1` 1 用例 + headed 门测 2（回环 TCP 建连 list/state 往返 + 拒连回退本地）。
- 范围：上列 4 文件 + registry/bridge 各 1 行；不改 daemon 监听/鉴权/关停，不改 TUI 渲染，不改 relay 出站拨号（仍 WSS-only）。
- API/架构调整：新增纯拨号面 4 函数（无 IO 除 facade `TcpConnect`）；无 wire 变（同帧同码）；`check-modules` 白名单加 `server.tcprpc`（仅 `TcpConnect` facade + rpc 纯面）。
- 前置依赖：T-X1（头注行号引用）；registry 登记先行。
- 测试与验证：新增门测绿 + 既有 `test_daemon` LAN 6 + C10 单回环轮仍绿；`check-modules` 绿；真机 `code888 server daemon --addr 127.0.0.1 --port 0` + `session list --addr/--port` 往返举证（回环，非跨机，跨机归 T-X5）。
- 性能要求：纯拨号 O(1) 装配；门测内断言 p99<1ms 量级口径沿既有 gate 纯面，不新建 bench（bench 归 T-X7）。
- 兼容性/迁移影响：加性面；旧端（UDS/本地）行为零变；`--addr/--port` 缺席即旧路。
- 完成标准 A-X2：门测增量绿 + 回环举证 + `check-modules` 绿 + 关停等式不断（C11 三断言仍绿）。

### T-X3 术语与组网冻结（X-G3/X-G5，P0，docs-only，依赖 T-X1）
- 问题：入站/出站 tcp 同名混淆；组网 runbook 缺失。
- 目标形态：三处同语冻结（主源 §5 表 tcp 行补“（入站监听形态；出站 relay.transport=tcp 仅统计/审计键，拨号恒 WSS）”+ CONTRACT §9.4 出站行补同语括号 + link 头注 `:52-58` 段补一句）+ CONTRACT §3.1 新增 LAN 组网节（绑定三形回环/通配/LAN + 防火墙放行 + 端口 0 vs 固定 + 双端不同 home + token 分发三源 + doctor 第 7 行解读；只指门测开关，不复制实现）。
- 方案：3 文档行 + 1 头注行 + 1 新增节（约 30 行）；零行为变；不建传输抽象层（YAGNI 保持）。
- 范围：上列 4 处；不改实现/门测逻辑。
- 前置依赖：T-X1 行号。
- 测试与验证：`docs-check` 绿；`grep -n "仅统计" src/code888.server.relay.link.pas docs/server/CONTRACT.md docs/plans/codeServer888.md` 三处同语。
- 完成标准 A-X3：三处同语 + 组网节可执行（新人按节 5 步可起双端）。

### T-X4 LAN 安全收敛（X-G4，P0，docs + doctor 文案，依赖 T-X3）
- 问题：明文 LAN + 单 token 无设备粒度。
- 目标形态：行为保持 fail-closed（非回环无 token 拒启 + token 三源 + 常量比较 + `-32001` 不泄露配置状态，均已冻，不动）+ runbook 补 token 分发与轮换（0600 拷贝/`CODE888_SERVER_PASSWORD` 注入/首启生成复用/轮换后重启；丢设备即换 token 全端更新，粒度不足诚实注记）+ TLS/设备票据列到达刀指针（TLS 经 core `tls` 门面 worktree 反哺，规格与 pin 模板见 bridge §4.2 风格；本轮零实现，`hub.transport=tcp` 不进公网默认保持）。
- 方案：CONTRACT §3.1 组网节内 1 小节 + doctor 第 7 行文案零变（只报不拦保持）；零 src 行为改。
- 范围：CONTRACT 组网节；不改鉴权实现、不改 pin。
- 前置依赖：T-X3 组网节。
- 测试与验证：`docs-check` 绿；既有 `auth gate over tcp` 门测仍绿；`grep -rn "TLS.*worktree\|tls.*facade" docs/nextpas-core-bridge.md` 指针可达。
- 完成标准 A-X4：runbook 可执行 + 到达刀指针可达 + 行为零变。

### T-X5 跨机 S4 落仓（X-G6，P1，依赖 T-X2 拨号面）
- 问题：S4 跨机证据外置且缺脚本，三数不一。
- 目标形态：`e2e/cross_host_flood.py`（参：`--endpoint tcp://host:port --token $TOKEN --tier 160`；判：完成+shed=N、shed 区间 `1..24`、136 结果 + 具名 `local-d37` + 无意外码 + 送达闭环查询；规模与 C10 `TIER_C=160` 同源，注释 `200` 统一改 `160` 并注缘由）+ gated ② S4 行改指该脚本 + `docs/plans/verify/cross-host-TEMPLATE.log` 模板（时间/端点/版本/pin/命令/四场景计数/S4 计数）；缺席仍 Skip，门测内不重跑洪泛（保持）。
- 方案：新增 1 脚本（`e2e/` 下，探针纪律）+ 2 文档行 + gated 注释 1 行；门测逻辑零改（仍 Skip 口径）。
- 范围：上列 3 处；不改 C10/peer 判定值。
- 前置依赖：T-X2（拨号语义引用）；load 门控（`uptime;free -h` 先行，重型按槽位纪律）。
- 测试与验证：脚本 `--help` 可跑 + 回环 dry-run（`--endpoint tcp://127.0.0.1:<port>` 自起 daemon）绿；`docs-check` 绿。
- 性能要求：脚本自带 `timeout 300`，结果落盘后即退；`bench-repeat` 常驻需用户批准（沿构建并发纪律）。
- 兼容性/迁移影响：加性脚本；默认门零加时（缺席 Skip）。
- 完成标准 A-X5：脚本落仓 + 模板落盘 + 三数统一（160 同源）。

### T-X6 文档单源化（X-G7/X-G11，P1，docs-only，依赖 T-X1..T-X5 用例名冻结后收尾）
- 问题：重复块与计数漂移；TOKEN allowlist 差异。
- 目标形态：`focused-gate` 删重复 ② 块留一（保留“与 `ServeAcceptTask` 口径一致”半句的版本）+ 计数行改“以 `make test-server` 实测为准（时点值见 ROADMAP §8）”+ doctor 行冻结（第 6 行 limits / 第 7 行 lan probe）+ `test_config` allowlist 补 TOKEN 或注记测试开关免 allowlist（二选一，门测钉住）；本章声明即 ② 现行单源（R-T1②去向落本章 A-X1..A-X5）。
- 方案：3 文档行 + 1 门测行（二选一）；零 src 行为变。
- 范围：focused-gate + test_config + 本章声明 + ROADMAP 口径行。
- 前置依赖：T-X1..T-X5 冻结后收尾。
- 测试与验证：`docs-check` 绿；新人按 focused-gate 指针 2 跳可达 gated ②（指针→CONTRACT→test_http 行号）。
- 完成标准 A-X6：重复消除 + 口径单源 + 2 跳可达。

### T-X7 bench LAN 批次（X-G8，P2，依赖 T-X2）
- 问题：性能空白。
- 目标形态：`bench_turn` 加 LAN 批次（第 0 批回环基线既有口径，第 1 批 `CODE888_TEST_LAN_IP` 在场加跑通配/LAN-IP 绑定同负载；缺席单回环轮零加时，与 C10 同形；输出 `lan` 行：均时/吞吐，不设阈值，结果落盘 `docs/plans/verify/`，L4 阈值零改）。
- 方案：bench 1 文件增量 + 阈值文件零改 + verify 落盘 1 行；不卡门。
- 范围：`benchmarks/turn/bench_turn.lpr` + verify 行；不改 L4 阈值。
- 前置依赖：T-X2（拨号面）；load 门控。
- 测试与验证：`make bench-turn` 绿（缺席单轮）+ verify 行落盘；`bench-check` 绿（阈值零改）。
- 完成标准 A-X7：bench 行落盘 + 阈值零改 + 缺席零加时。

## X3. 实施顺序（依赖/风险/收益排布，非简单罗列）

- Wave 0（先行串行）：T-X1 状态诚实化 → T-X3 术语冻结（docs-only，可同波，文件不交）。
- Wave 1（主刀串行）：T-X2 生产拨号（唯一 src 主刀；registry 登记先行；收尾 `test_daemon` LAN 6 + C10 单轮 + `test_phase1` 新用例 + 回环举证）。
- Wave 2（并行收尾，文件不交，窄并发 ≤2）：T-X4 安全 runbook + T-X6 文档单源化（前者改 CONTRACT 组网节，后者改 focused-gate/test_config，文件不交，可并行）。
- Wave 3（收尾串行）：T-X5 S4 落仓（需 T-X2 拨号语义 + load 门控）→ T-X7 bench 批次（需 T-X2 + load 门控）→ 全量 `make test-server` + `docs-check` + `check-modules`。
- 并发上限：写任务窄并发 ≤2；重型构建全机 `flock -n` 三槽位 + `timeout 1200`，排队有界 5min/心跳 30s；load>核数或 `/`>90% 时只用槽位 1（沿构建并发纪律）。

## X4. 覆盖矩阵（问题→任务→验收；无遗漏）

| 问题 | 任务 | 验收 | 状态 |
|------|------|------|------|
| X-G1 状态失实 | T-X1 | DONE 零命中 + docs-check 绿 + 缺席事实一致 | 已落地（`grep -rn "M14-L5-② DONE" tests/` 零命中；`test_http` 头注现为 DEFERRED 重入中） |
| X-G2 无生产拨号 | T-X2 | 增量绿 + 回环举证 + check-modules 绿 + 等式不断 | 已落地（`src/code888.server.tcprpc.pas` + `test_daemon` LAN 6 + 产品拨号 4，见 focused-gate ②块） |
| X-G3 双语义 | T-X3 | 三处同语 + 组网节 5 步可执行 | 已落地（codeServer888 §5 tcp 行 + CONTRACT §3.1a + link 头注同语；组网节见 CONTRACT §3.1a 五步） |
| X-G4 明文单 token | T-X4 | runbook 可执行 + 到达刀指针 + 行为零变 | 已落地（CONTRACT §3.1a 步骤 3 token 分发 + doctor 第 7 行；TLS/设备票据列到达刀指针） |
| X-G5 无 runbook | T-X3 | 同 X-G3 组网节 | 已落地（同 X-G3，CONTRACT §3.1a） |
| X-G6 S4 外置 | T-X5 | 脚本落仓 + 模板落盘 + 160 同源 | 已落地（`e2e/cross_host_flood.py` TIER=160 + `test_http` S4 行指向 + verify 模板） |
| X-G7 重复漂移 | T-X6 | 重复消除 + 单源 + 2 跳可达 | 已落地（单 ② 块 + 计数以 `make test-server` 实测为准；allowlist 补 TOKEN 见 X-G11） |
| X-G8 性能空白 | T-X7 | bench 行落盘 + 阈值零改 | 已落地（`bench_turn` LAN 批次 + `bench-turn-lan-20261008.log`，阈值零改） |
| X-G9 IPv6 边角 | T-X2 | `::` 双断言 + 不可用 Skip | 已落地（`test_phase1` `::` 双断言在位） |
| X-G10 客户端续传 | T-X2 | 失败指引 + 服务端 S3 覆盖（持久远端 TUI 另刀） | 已落地（远端失败指引 + S3 覆盖；持久远端 TUI 列后继，不在本轮） |
| X-G11 TOKEN allowlist | T-X6 | 二选一 + 门测钉住 | 已落地（`test_config` 显式断言 9 键含 TOKEN + Makefile 透传；二选一取补 TOKEN 路） |
| X-G12 关停等式 | T-X2 | C11 三断言仍绿，无新桶 | 已落地（`tcprpc` 复用 `UdsTransact` + `finally` 关连接，记账归 daemon 既有桶，C11 不断） |

## X5. 最终验收流程（严格可执行；每步记录通过/失败/跳过三数，红即停）

```sh
git status --porcelain && git log --oneline -5 && git worktree list
uptime; free -h; ps aux --sort=-%cpu | head -n 15
cat NEXTPAS_CORE.pin
make docs-check
NEXTPAS_CORE=$(git config --get nextpas.coreDir 2>/dev/null || echo ~/projects/nextPas/core) make check-modules
make test-server
# 缺席默认：test_http gated ② Skip + peer matrix 常驻绿 + test_daemon LAN 6 单回环轮绿 + C10 单轮绿，零加时
# 在场（第二主机就位）：CODE888_TEST_CROSS_HOST=tcp://<host>:<port> CODE888_TEST_CROSS_HOST_TOKEN=<对端token> make test-server（gated ② S1/S2/S3 绿，S4 由 e2e/cross_host_flood.py 同端点覆盖，log 落盘 docs/plans/verify/cross-host-<date>.log）
# 回环举证：build/bin/code888 server daemon --addr 127.0.0.1 --port 0 & build/bin/code888 session list --addr 127.0.0.1 --port <port>（T-X2 落定后）
# bench：make bench-turn（缺席单轮，结果落盘 verify，不改阈值）+ make bench-check
```

通过条件：数量逐条列（通过/失败/跳过）；失败零容忍；弱负载绿洗视为未验证（pin + 负载窗 + 重跑次数必带）；`cross-host.log` 缺席不得标 DONE。

豁免（core 握手，2026-10-08，pin `90906875` 范围内有效，换 pin 即重验）：`test_http` 8 个经 core `ConnectWebSocket` 拨号的 link 层用例（`relay dial loopback` / `link tcp loopback` / `wildcard bind` / `lan-ip dial` / `reconnect timing` / `stitch timing-cursor-local` / `hub route dual-end` / `link liveness reap`）在 pin 处红——core 自有 `test_http_websocket_client` 同 rev 下 7/12 红（live 握手全 `expected 101, got 400`），同套件在 core main HEAD 下 12/12 绿（举证 `{SCRATCH}/core-ws-head.log`：core `test_http_websocket_client` @ HEAD `d26799188d fix(http.ws): WsAppendChunk de-inline`，`12 passed, 0 failed, 0 skipped` + `[HEAPTRC] OK`；pin 侧举证 `{SCRATCH}/core-ws-client.log` 同套件 7/12 红）；原始树同条件复现逐字相同的 8 红，故非本章回归。修复归 core worktree（AGENTS.md#7），本章只留指针与重验条件。

## X6. 四轮审查记录（本版已修复，只留终版）

- 完整性审查：X-G1..X-G12 全对 T-X1..T-X7。初稿遗漏已修复：① 生产拨号缺 IPv6 边角（现并入 T-X2）；② S4 三数不一未收敛（现 T-X5 定 160 同源）；③ TOKEN allowlist 差异漏（现归 T-X6）；④ 关停等式约束漏（现归 T-X2 无新桶）。
- 一致性审查：初稿 TCP 拨号另起帧协议（重复 `UdsTransact`）→ 改复用同语义；初稿 TLS 本轮实现（破 core 唯一底座 + 需 worktree）→ 改到达刀指针零实现；初稿 TUI 经 TCP（有状态远端未设计）→ 改 CLI 先行 TUI 另刀；初稿 bench 设阈值（样本不足）→ 改只记不卡门。
- 可执行性审查：每刀修改对象到文件/函数级；验证命令均为现存 `Makefile/scripts` 目标；完成标准均为可断言谓词（grep 零命中/门测绿/落盘可查）；T-X5/T-X7 含 load 门控与 `timeout`，无裸 `sleep 900`/无超时轮询。
- 并发优化：Wave 0 docs 双并行（文件不交）；Wave 1 主刀串行（单模块）；Wave 2 双并行（CONTRACT 节 vs focused-gate，文件不交，窄并发 ≤2）；Wave 3 串行收尾。总写并发 ≤2，读多写少。主仓直写需确认；core 反哺零改动不开 worktree，到达刀一次一个。

- 本仓冻结：bridge §4–§6 + `codeServer888.md` §5b/§6b/§12-L6 + `tools/CONTRACT.md` §5/§10.2 + `runtime/CONTRACT.md` §3.8 + `config/CONTRACT.md` §19 + E 章 D1–D3。

# M14-L5-④ 真重连 e2e 时序整改 Plan（2026-10-08 新轮 · 现行单源）

> 本章是该目标的执行单源。执行只认本章，进度只认 `docs/plans/ROADMAP.md`。
> 目标：`docs/plans/codeServer888.md` §13.1④ —— 真 hub 出站链路可断线条件下 up→down→backoff（1s 起 60s 封顶 + jitter）→reconnect→up 全时序 + 重连记数 / connect-disconnect-reconnect 审计配对 + cursor 续传零重放 + 本地 turn 不受影响。
> 前章（2026-10-07 M14-L5-④章 + 补刀）已交付本地缝合 `test_http` 44→48（stitch timing-cursor-local + effective values + rebuild window + audit gap）。本章在其上收敛真 e2e 缺口，历史以 `git log -- docs/remediation.md` 为准。
> 范围冻结（主模块恒为 `server`，先读 CONTRACT 再实现再 `tests/server` 绿）：允许改 `src/code888.server.relay.pas`（纯函数加性）、`src/code888.server.relay.link.pas`（调用点同源 + 头注）、`src/code888.server.relay.stats.pas` / `relay.audit.pas`（只读口径加性 helpers，64 键 / 256 环形状冻结）、`tests/server/test_http.lpr`（stitch / gated-4 段）、指针文档（codeServer888 / server-CONTRACT / focused-gate / diag-coverage / ROADMAP 流水行）。越界禁区（另刀，只留重入判据）：core 内实现（本章 core 零改动不开 worktree；Pong 读面 / 异步客户端只留指针）、跨主机组网、真 hub 双端载荷转发、租户桶、审计 DB 落盘（沿 §13.1①②③⑤⑥）、`runtime/session/tools/tui` 业务。
> 纪律：底层只 `nextpas.core.*` facade；禁 RTL 直用；禁 `http.impl.*` / `http.ext.*` 直链；一次主攻一个模块；关键设计写借鉴 / 拒绝 / 理由，实现不 `uses` 对照仓；测试只认 `nextpas.core.test`。
> 语言风格：陈述采用肯定语气，直接说明形态与判据。

## R0. 基线事实（2026-10-08 只读证据，不猜）

- 纯面：`src/code888.server.relay.pas`（`RelayBackoffSec` 1s 指数 60s 封顶 / `RelayJitterMs` 确定性 0..499ms / `RelayReconnectDelayMs` = backoff + 散射 + 服务端 hint 取严 + 300s 防御钳制 / `RelayRebuildDelayMs` 200ms 起 2s 封顶 + 同窗确定性散射 / `RelayLivenessExpired` = `min(4×heartbeat,120s)` 仅 RTT 重装、回拨永假 / `RelayBackoffShouldReset` 接受证明 + 连续健康 30s 才复位）。
- 常驻 link：`src/code888.server.relay.link.pas`（单常驻线程 `RelayLinkProc` + `RelayLinkDialOnce`：Connect→Read/Ping→BackoffSleep；`IEvent` 可中断睡眠；`Stop` 先 `Abort` 关传输再 wake 后 join；锁序 `LinkMu` 外层→`StatsMu` / `AuditMu` 内层；`TRelayLinkConfig` 生效三字段 1/60/15 已打通；`Transport` 只作统计 / 审计键，拨号恒 `ConnectWebSocket` WSS；`dial fail` 记 `rakReconnect` 审计；读帧只保活）。
- 统计审计：`src/code888.server.relay.stats.pas`（键 `(transport 落定值, tenant)` 64 键封顶 + 握手耗时 / 重连 / isReplay / shed 五计数 + 均时；未知串记数不建空桶）/ `src/code888.server.relay.audit.pas`（connect / disconnect / reconnect / route / dedup / shed 六形 256 环，`Detail` 256ch 截断；首帧 verdict 三分 `rfvAuthRejected / rfvCleanClose / rfvNetworkError`）。
- 续传去重：`session.cursor SessionEventCursorFind` 行位索引 + `server.agent HandleTurnRun`（`replay{cursor,isReplay}` → 命中即 `RelayStatsRecordIsReplay('local', tenant)` + dedup 审计 + `{"deduped":true}` 短路；行位已存在但精确 id 未命中则 fail-open 重跑 + 回退记数）。
- 门测：`tests/server/test_http.lpr` 75 注册 = 69 通过 + 6 门控 Skip（`CODE888_TEST_*` 缺席 Skip，`Makefile` 透传；`SLOW=1` 三段轮询同倍放宽）：`relay link reconnect timing` 本地桩骨架（up→down→backoff→reconnect→up，计数 / 审计 / 重拨）/ `relay link stitch timing-cursor-local` 四元缝合（up 拨通→写三条→杀桩 down→down 窗本地 turn 照跑→显式重绑同端口 up→cursor 续传 `deduped` + `IsReplay` 推进→首→次 attempts 间隔下界 900ms + stitch 键 connect / disconnect / reconnect 配对）/ `reentry chaos reconnect (gated 4)` 三段（常驻约 2s→受控重启 up-down-up→本地缝合抽查，缺席 Skip）。
- 主源：`docs/plans/codeServer888.md` §12-L5 / §13.1④ / §13.1a-④ / §13.2–13.4 + `docs/server/CONTRACT.md` §9.4 出站 link 行 + L5-④行 + 门测行 + `docs/plans/ROADMAP.md` §8（M14 L0–L6 NEXT，§8:1196 六项 DEFERRED，④重入条件未到）+ `docs/nextpas-core-bridge.md` §4.2（QUIC 重入规格）+ `docs/server/tests/focused-gate.md` 口径注记。
- 工作区基线：开工 `git status --porcelain` 空（除本章落盘外）；`git worktree list` 另有同基线 worktree 并存，只读感知，不互写。
- 不确定项（明确标记，非事实）：`[未验证]` 高负载下 reconnect timing 命中率分档阈值；`[未验证]` CI 是否设置 `CODE888_TEST_*`；`[未验证]` 真公网 WSS 下读侧 `Abort` 唤醒语义与桩一致；`[未验证]` opencode 服务端隐藏租户桶形态。

## R1. 差距—根因—目标总表（全部有行级证据，每行必有任务与验收）

### R1.1 时序与续传组（本章核心）

| ID | 问题（位置证据） | 根因 | 目标形态 | 任务 |
|----|------------------|------|----------|------|
| R-G1 | 真链路 harness 缺席：`reentry chaos reconnect (gated 4)` 在场断言为常驻记数 + 受控重启 dialable / refused + 本地缝合抽查（`test_http.lpr:3660-3748`）；DoD 要的杀 hub / 断网 / iptables 真断线全时序仍列后继 | 可断线真链路缺席，重入脚手架先保证记数正确 | gated-4 在场全时序六断言：up（dials / connect 推进 + 统计键一致）→down（attempts / reconnect 推进 + disconnect 按传输事实）→up（dials / connect 再推进）+ `RelayLinkStatKey` 键一致 + cursor 抽查 + down 窗本地 turn 抽查；开关 / Skip 不变，缺席仍 Skip | R-T4 |
| R-G2 | 全窗未走满：DoD 要 1s 起 60s 封顶 + jitter + 300s 钳制（`codeServer888.md:243-245` + `relay.pas` 纯面）；stitch 仅断言首→次间隔下界 900ms（`CONTRACT §9.4 L5-④行`），60s 封顶 / 300s 钳制 / 末槽无堆积无缝合内断言 | 全窗语义在纯面，缝合只钉首轮下界 | 纯面全窗门测：60s 封顶钉住 + 300s 钳制钉住 + jitter 窗内 + hint 取严 + 末槽无堆积（高 attempt 同值）；stitch 仍只断下界，全窗由纯面看守 | R-T1 |
| R-G3 | 存活 / 就绪无重连窗断言：`RelayLivenessExpired` + `RelayLivenessShouldReap` + 看守 5s 切片已接线（`link.pas` 看守段）；`H-series liveness-reap-link` 是零帧闲桩 case；stitch 无 liveness 到期拆环 + settle（serve 重放完成）断言 | 存活纯面与闲桩 case 先行，重连窗 case 未立 | stitch 内加 liveness 驱逐可观测断言（到期记 reconnect + 审计可查，不改驱逐阈值）+ settle 定义文档化（socket-up 后重放对账完成标就绪），门测只断记数 / 审计可查，不钉绝对毫秒 | R-T3 |
| R-G4 | 复位语义未断言：`RelayBackoffShouldReset`（接受证明 + 连续健康 30s 才复位，握手成功不算）已落纯面；stitch / gated 无短 flap 继续爬梯 vs 长稳复位断言 | 复位纯面先行，时序断言未跟进 | 纯面复位四边门测（接受 + 达标即真；握手成功 / 短连 / 鉴权拒一律假）+ stitch 注释引用复位语义，不新增时序等待 | R-T2 |
| R-G5 | 时间源不可注入 + 轮询脆弱：link 直调 `GetTickCount64`；stitch / timing 全用 `LWait + Sleep(20/50ms)` 轮询；`SLOW=1` 三段同倍放宽已做，高负载分档未文档化；`test_daemon` 局部 `Skip:Integer` 与全局 `Skip()` 同名易误读 | 可测性未纳入 link 设计；命名沿用旧例 | 轮询预算文档化（up 5s / down 5s / restart 10s 量级 + SLOW 同倍）+ `Skip` 局部变量改名（`SkipN`，行为零变）+ 时钟注入只留指针（本章不新增单元，防过度设计） | R-T5 |

### R1.2 记数与排空组

| ID | 问题（位置证据） | 根因 | 目标形态 | 任务 |
|----|------------------|------|----------|------|
| R-G6 | 因果记数不完整：stats 五计数有重连总数，无 by_cause 细分；verdict 三分只进审计，未进 stats 键；gap 只有 `RelayAuditGapMs` 纯算，无分布口径 | stats 64 键形状冻结在先，细分未设计 | 形状冻结下补可观测：审计 `detail` 因果词单源（`dial fail` / `backoff round` / `liveness reap` / `peer closed` / `first frame …` 五词冻结）+ `RelayAuditGapMs` 下界断言（stitch down 窗 gap ≥ 首轮 backoff 下界）+ 握手耗时均时沿用现行派生，不新增 stats 键 | R-T2 |
| R-G7 | 出站排空时序无 e2e：`TRelayOutbox` 128（8MB 封顶，满则 shed，FIFO，写败前端回补）+ `TRelayUnackedWindow` 32（超界 shed）只在纯面门测；stitch 未断排空 / 回补在重连窗的行为 | 有界表纯面先行，e2e 未跟进 | stitch 内加排空可观测断言（outbox 深度回零 + 未 ack 窗有界，不钉绝对字节；满桶 case 仍由纯面 cover，不在 e2e 灌满） | R-T3 |

### R1.3 配置与复用组

| ID | 问题（位置证据） | 根因 | 目标形态 | 任务 |
|----|------------------|------|----------|------|
| R-G8 | 配置链路分叉易误读：传输三写（`HubTransportNormalize` vs `RelayTransportEffective` vs doctor 一行落定）/ 心跳四写 / 退避两层有意冻结（`config/CONTRACT.md:194`），新人仍易误作重复；`DRelay.Transport` 死赋值（`serverops.pas` 注释自述赋值不外传）；daemon 双入口 `CALLER MUST GATE` 库直调可绕 `exit 3`；`hub.url` 零校验（任意非空放行，真错推迟到 `dial fail` 审计） | 分层有意，冻结表缺失；启动门只在 CLI 进程入口 | 文档冻结分工表（schema 钳制 vs 生效落定 vs 展示，三处代码不合并）+ 死赋值改注释冻结（行为零变）+ daemon 头注复核 + `hub.url` fail-open 留指针（本章不加格式门，防误拒内网 scheme） | R-T5 |
| R-G9 | 双实现维护面：`RelayLinkBackoffMs` vs `RelayLinkBackoffMsFor` / `RelayLinkPingDue` vs `PingDueFor` 并存（旧函数保留内联形防编译器内联跨单元 ICE，等价性由缺省一致门测看守）；`ResolveRelayOutbound` 双 `Normalize` 幂等重复；`RelayHeartbeatKeepsAlive` 恒真仅兼容旧门测 | 兼容与 ICE 规避的 residuum | 冻结为单源表（新代码一律走 `For` / `Param` 变体；旧函数只留兼容转调 + 缺省一致门测看守，不合并实现）+ 双 `Normalize` 注释冻结幂等 + `KeepsAlive` 注释冻结兼容位 | R-T5 |
| R-G10 | 背压四容量无统一表：128 outbox / 32 未 ack 窗 / 64 入站 Inbox / 256 出站 Sink 各自冻结，无一张表说明分工 | 各刀各自冻结，汇总缺失 | 文档-only 背压表（四容量 + 满策略 + 记数桶，不改任何容量与行为） | R-T5 |

### R1.4 文档组

| ID | 问题（位置证据） | 根因 | 目标形态 | 任务 |
|----|------------------|------|----------|------|
| R-G11 | 口径漂移：L5 DoD 主句 vs DEFERRED 限定语分离（`codeServer888.md:219`）；Transport 可记 quic 键易误读已支持；④三手段（真链路 vs 受控重启 vs 杀桩 + 重绑）字面 DoD 四元相同，易混代理为等价；QUIC pin 旧值 `e50f4c6` vs 现行 `4141c800b4`；门测三口径混用（42 规范 vs 75 注册 vs 时点差值）；ROADMAP M14 行仍 NEXT | 多刀流水行堆叠，无单源表 | §13.1a-④行补断言清单（本地缝合用例名 + gated 全时序六断言）+ server-CONTRACT 门测行同步 75 注册口径 + focused-gate 计数同步 + diag-coverage relay 行补 gap 指针（只指，不复制语义）+ ROADMAP 只增流水行，不改 §1.3 状态行 | R-T6 |
| R-G12 | 真公网一致性指针缺失：`Abort` 唤醒语义回环实测与真公网一致性 `[未验证]` 只在旧章不确定项，无文档指针 | 真链路缺席，证据不可得 | 文档指针冻结（回环证据 + `[未验证]` 标记 + 重入即验，不做真公网断言） | R-T6 |

### R1.5 超越机会组（本地可做，三家暂缺，证据见附录 R-A）

| ID | 机会 | 目标形态 | 任务 |
|----|------|----------|------|
| R-O1 | 确定性 jitter + 注入预算缝合 e2e：三家全用 RNG jitter（codex ±10%、grok 全 jitter、opencode 25%）+ 真睡断言；本仓确定性 0..499ms + 预算文档化可做零抖动缝合门 | R-T1 落定后，jitter 分布形 + gap 下界双钉，负载抖动下仍稳定 | R-T1 / R-T3 门测锁死 |
| R-O2 | 传输重建窗与服务端退避分流：grok 有重建窗概念，本仓已落为纯函数 + 审计区分 + 同一 attempt 轴；codex / opencode 无此分流 | 双窗行为门测钉住（`rebuild0 < backoff0` + 封顶分界） | 已落定（前章 F-T5），本章复用不断言两次 |
| R-O3 | 单缝合用例覆盖 DoD 四元（时序 + 记数 + 续传 + 隔离）：codex 用真 listener + paused clock 分测，grok 靠 session 重放分测，均无单用例四元缝合 | stitch 单用例四元全绿 | R-T3 门测锁死 |

优先级：R-G1（重入就绪，DoD 门面）> R-G2 / R-G4 / R-G6（纯面全窗与因果，时序语义基座）> R-G3 / R-G7（stitch 可观测，e2e 证据）> R-G5 / R-G8 / R-G9 / R-G10（硬化与冻结，防误读误改）> R-G11 / R-G12（文档同步与指针）> R-O1–O3（随对应任务锁死，不另立任务）。

## R2. 对标借鉴 / 拒绝（结合本机唯一引擎 + 薄 hub + Pascal + core 唯一底座）

- 借 codex：`Retry-After` 取严 + 单采样 jitter（本仓 `RelayReconnectDelayMs` hint 取严同形，保持）；`Ack cursor + retain unacked` 有界重发（本仓 128 outbox + 32 未 ack 窗 + cursor 头单源同形，保持）；真 listener + cap 边界 + 虚拟时间跳过（本仓杀桩 + 显式重绑 + 预算文档化同形，保持）；`resume(next_seq)` / `reset` / `heartbeat` 帧型分离（本仓 verdict 三分 + 可重放分类同形，保持）。
- 借 opencode：`retry-after-ms` / 秒 / HTTP-date 三级 hint 解析思想（本仓 hint 取严保持，不引入 Effect `Schedule`）；`allBounded` 慢端隔离（本仓四容量有界同形，保持）；7 用例矩阵命名（本章 stitch 补 clean / err / heartbeat-no-mutation 注释矩阵，不新增用例）。
- 借 grok：末槽 cap + full jitter + 1s floor 思想（本仓确定性散射 + 1s 起封顶同形，保持）；稳定 N 秒才复位 attempt（本仓 30s 接受证明复位同形，保持）；单次预算 `max(liveness,30s)` 使小 liveness 不卡 handshake（本仓看守 5s 切片 + 重拨等待经退避同形，保持）；RTT-only 重装（本仓 `LivenessExpired` 逐字同形，保持）；`sessions_replayed` 进重连事件（本仓 `deduped` + `IsReplay` 推进同形，保持）；`duration` / `gap` 双 histogram（本仓握手均时 + `AuditGapMs` 同形，保持）；固定 label 集防基数爆炸（本仓 64 键封顶 + 未知串不建桶同形，保持）。
- 拒绝：codex `±10%` 小 jitter（大舰队相位锁定风险，保持本仓 0..499ms 确定性散射）；opencode 固定 2s 重连（无退避惊群，保持本仓指数退避）；opencode volatile 不 replay（hub relay 必须 replay，该语义不可移植）；`http-recorder` 用于时序（官方明示不保 timing / backpressure）；Effect `Schedule`（Pascal 无对应运行时，本仓纯函数 + 确定性散射适配 `nextpas.core.time`）；tokio `select!` 实现体（本仓单线程半双工 + 看守切片，保持）；Prometheus 直依赖（本仓 64 键 stats + 256 环 audit 本地形态 + 90d 归外部 codehub888，保持）。

## R3. 实施顺序总览（依赖、风险、收益排序）

```text
Wave 0  R-T0 基线审计（只读）—— 无前置；全后续的前置
  → Wave 1  R-T1 全窗纯面 + R-T2 复位因果（relay.pas + stats/audit helpers + test_http 纯面段；同文件串行，先 R-T1 后 R-T2）—— 前置 R-T0；时序语义先冻结
  → Wave 2  R-T3 stitch 硬化（test_http.lpr stitch 段单刀）—— 前置 Wave 1（语义冻结后才缝合不断言两次）
  → Wave 3  R-T4 gated 深化（test_http.lpr gated-4 段单刀）—— 前置 R-T3（本地缝合绿后才深化重入）
  → Wave 4  R-T5 可测与冻结（test_daemon 改名 + 3 源文件注释 + 背压表文档；零行为）—— 前置 R-T3（不断 stitch 断言）；与 R-T4 不同文件可并行，串行亦可
  → Wave 5  R-T6 文档同步（codeServer888 + server-CONTRACT + focused-gate + diag-coverage + ROADMAP 流水行）—— 前置 Wave 1–4 落定数字
  → Wave 6  R-T7 总验收 —— 前置全部；全绿后同步 ROADMAP §8，作者授权后提交
```

排序理由：纯面时序语义先冻结，缝合与重入才有稳定断言基座；R-T1 与 R-T2 同改 `relay.pas` 故同波串行；测试三刀同改 `test_http.lpr` 不同段但同一文件故 Wave 2–3 串行不同波；冻结与文档只在数字落定后做，防返工。
单模块纪律：每刀主模块唯一（server）；跨模块只允许薄装配（文档指针同步），禁止业务逻辑外溢；core 零改动不开 worktree。

## R4. 任务明细（问题→整改任务→验收标准）

### R-T0 基线审计（前置：无；主模块：无，只读 + 落盘审计行）

- 问题：R-G1–R-G12 现状无统一快照，新刀必与现状冲突。
- 根因：连续收口后无 ④ 域已立 / 剩余对照表。
- 目标形态：一份审计表：link 主循环 → 文件行；纯面签名清单；门测 75 注册 = 69 通过 + 6 Skip 口径复核；`CODE888_TEST_*` 透传复核。
- 整改方案：只读；`grep` link / relay / chaos / Skip 位点 + 通读 `test_http.lpr` stitch / timing / gated-4 段 + `Makefile` 透传行 + `focused-gate.md` 口径行；输出本章 R0 定稿。
- 涉及范围：docs 只增本章 R0；不碰 src / tests。
- API / 架构调整：无。
- 实现顺序：Wave 0 首刀。
- 前置依赖：无。
- 测试与验证：`git status --porcelain` + `git log --oneline -5` + `git worktree list`（只读感知）；`grep -c` 位点数复核。
- 性能要求：无（只读）。
- 兼容性 / 迁移影响：零行为变更。
- 完成标准：R1 全行有去向；门测计数复核一致；审计行进本章 R0。

### R-T1 全窗纯面硬化（前置：R-T0；主模块：server）

- 问题：R-G2。
- 根因：全窗语义在纯面，缝合只钉首轮下界。
- 目标形态：纯面全窗门测：60s 封顶钉住 + 300s 钳制钉住 + jitter 窗内 + hint 取严 + 末槽无堆积（高 attempt 同值）；既有 `backoff0 in [1000,1500)` / `backoff10 in [60000,60500)` / `rebuild0 in [200,700)` / `rebuild10 in [2000,2500)` / `rebuild0 < backoff0` 沿用，不改阈值。
- 整改方案：`tests/server/test_http.lpr` 纯面段加全窗断言（封顶 / 钳制 / 末槽同值三断言；`relay.pas` 零改，语义已冻结）。
- 涉及范围：`tests/server/test_http.lpr` 纯面段；不碰 link 主循环 / stats / audit 形状。
- API / 架构调整：无签名变更；无新 `uses`。
- 实现顺序：Wave 1 前半；与 R-T2 同文件串行，先本刀后 R-T2。
- 前置依赖：R-T0。
- 测试与验证：`make test-server`（纯面段绿；记录通过 / 失败 / 跳过三数）+ `sh scripts/check-modules.sh` + `sh scripts/check-duplication.sh`。
- 性能要求：纯函数 O(1)；无新线程 / 无新锁。
- 兼容性 / 迁移影响：零行为变更；旧门测零改。
- 完成标准：封顶 / 钳制 / 末槽三断言绿；三脚本绿。

### R-T2 复位语义与因果可观测（前置：R-T1；主模块：server）

- 问题：R-G4 / R-G6。
- 根因：复位纯面先行，时序断言未跟进；stats 形状冻结在先，细分未设计。
- 目标形态：纯面复位四边（接受 + 达标即真；握手成功 / 短连 / 鉴权拒一律假）+ 审计 `detail` 因果五词冻结（`dial fail` / `backoff round` / `liveness reap` / `peer closed` / `first frame …`）+ `RelayAuditGapMs` 下界口径（回拨永 0 沿用）。
- 整改方案：`tests/server/test_http.lpr` 纯面段加复位四边断言；`src/code888.server.relay.audit.pas` 头注补五词单源注释（行为零变）；`src/code888.server.relay.link.pas` 头注补因果词引用（行为零变）。
- 涉及范围：上列 1 tests + 2 src 头注；不改主循环逻辑 / stats 键 / 审计环形状。
- API / 架构调整：无签名变更；注释-only + 纯面断言。
- 实现顺序：Wave 1 后半；与 R-T1 同文件串行。
- 前置依赖：R-T1。
- 测试与验证：`make test-server`（复位四边绿；记录三数）+ `sh scripts/check-modules.sh` + `sh scripts/check-duplication.sh`。
- 性能要求：纯函数 O(1)；注释零运行时成本。
- 兼容性 / 迁移影响：零行为变更；审计 `detail` 字面沿用现行五词，不改旧字面。
- 完成标准：复位四边绿；头注双向引用一致；三脚本绿。

### R-T3 stitch 缝合硬化（前置：Wave 1；主模块：server）

- 问题：R-G3 / R-G7。
- 根因：存活纯面与闲桩 case 先行，重连窗 case 未立；有界表纯面先行，e2e 未跟进。
- 目标形态：stitch 单用例四元（时序 + 记数 + 续传 + 隔离）保持全绿，增补可观测不断绝对毫秒：liveness 驱逐记 reconnect + 审计可查 + outbox 深度回零 + 未 ack 窗有界 + settle 定义注释；既有 900ms 下界 / `deduped` / `IsReplay` 推进 / connect-disconnect-reconnect 配对 / down 窗本地 turn 照跑沿用，不改阈值。
- 整改方案：`tests/server/test_http.lpr` stitch 段（`relay link stitch timing-cursor-local`）内加可观测断言 + 注释矩阵（clean / err / heartbeat-no-mutation 三分说明，不新增用例）；`src` 零改。
- 涉及范围：`tests/server/test_http.lpr` stitch 段；`src` 不动。
- API / 架构调整：无。
- 实现顺序：Wave 2 单刀。
- 前置依赖：R-T1 / R-T2（语义冻结后才缝合）。
- 测试与验证：`make test-server`（stitch 常驻绿；记录三数；`SLOW=1` 同倍放宽沿用）+ `sh scripts/check-modules.sh`。
- 性能要求：轮询预算沿用（up 5s / down 5s / restart 10s 量级）；无新等待。
- 兼容性 / 迁移影响：零行为变更；阈值零改，只加可观测不断绝对毫秒。
- 完成标准：stitch 四元绿 + 新增可观测绿；重绑失败仍显式 `Skip`，down 段断言保留。

### R-T4 gated-4 重入深化（前置：R-T3；主模块：server）

- 问题：R-G1。
- 根因：可断线真链路缺席，重入脚手架先保证记数正确，深化未做。
- 目标形态：开关 / Skip 不变；在场即断言全时序六断言（up dials / connect 推进 + 统计键一致 + down attempts / reconnect 推进 + disconnect 按传输事实 + up dials / connect 再推进 + `RelayLinkStatKey` 键一致 + cursor 抽查 + down 窗本地 turn 抽查）；缺席仍 Skip。
- 整改方案：`tests/server/test_http.lpr` gated-4 段（`reentry chaos reconnect`）深化在场断言；开关名 / Skip 语义 / 端口逻辑不动。
- 涉及范围：`tests/server/test_http.lpr` gated-4 段；`src` 不动。
- API / 架构调整：无。
- 实现顺序：Wave 3 单刀。
- 前置依赖：R-T3（本地缝合绿后才深化重入）。
- 测试与验证：`make test-server`（缺席 Skip 绿；在场不断言两次，由环境提供真链路；记录三数）。
- 性能要求：常驻约 2s + 受控重启等待沿用现行预算；无新等待。
- 兼容性 / 迁移影响：零行为变更；缺席行为零变。
- 完成标准：在场六断言与 stitch 同形；缺席 Skip；三脚本绿。

### R-T5 可测性与冻结收敛（前置：R-T3；主模块：server；零行为）

- 问题：R-G5 / R-G8 / R-G9 / R-G10。
- 根因：可测性未纳入 link 设计；分层有意但冻结表缺失；兼容与 ICE 规避 residuum；各刀各自冻结。
- 目标形态：轮询预算文档化 + `Skip` 局部变量改名 `SkipN`（行为零变）+ 传输 / 心跳 / 退避分工冻结表（schema 钳制 vs 生效落定 vs 展示，三处代码不合并）+ 双实现单源表（新代码走 `For` / `Param` 变体，旧函数只留兼容转调 + 缺省一致看守）+ 背压四容量表（128 / 32 / 64 / 256 + 满策略 + 记数桶，不改容量）+ `DRelay.Transport` 死赋值注释冻结 + `hub.url` fail-open 指针。
- 整改方案：`tests/server/test_daemon.lpr` 局部 `Skip:Integer` 改名 `SkipN`（7 处调用点同改，语义零变）；`src/code888.cli.serverops.pas` 死赋值行补冻结注释；`src/code888.server.relay.link.pas` 头注补分工引用；docs 补预算与分工表（见 R-T6 文档落点，不在本刀改文档语义）。
- 涉及范围：上列 1 tests 改名 + 2 src 注释；不改逻辑 / 容量 / 门限 / wire。
- API / 架构调整：无签名变更；无新 `uses`；注释-only + 改名。
- 实现顺序：Wave 4；与 R-T4 不同文件可并行，串行亦可（写并发 ≤2）。
- 前置依赖：R-T3。
- 测试与验证：`make test-server`（改名后全绿；记录三数）+ `sh scripts/check-modules.sh` + `sh scripts/check-duplication.sh`。
- 性能要求：改名与注释零运行时成本。
- 兼容性 / 迁移影响：零行为变更；旧门测字面零改（除变量名）。
- 完成标准：改名后全绿；头注双向引用一致；三脚本绿。

### R-T6 文档同步（前置：Wave 1–4；主模块：无，docs-only）

- 问题：R-G11 / R-G12。
- 根因：多刀流水行堆叠，无单源表；真链路缺席，证据不可得。
- 目标形态：`codeServer888.md` §13.1a-④行补断言清单（本地缝合用例名 + gated 全时序六断言）+ `server/CONTRACT.md` §9.4 门测行同步 75 注册口径 + `server/tests/focused-gate.md` 计数同步 + `diag-coverage.md` relay 行补 gap 指针（只指，不复制语义）+ `ROADMAP` 只增 §8 流水行，不改 §1.3 状态行 + `Abort` 真公网指针冻结（回环证据 + `[未验证]` 标记 + 重入即验）。
- 整改方案：只改 5 份文档；不碰 src / tests / pin。
- 涉及范围：上列 5 文件。
- API / 架构调整：无。
- 实现顺序：Wave 5 单刀（数字落定后同步，防返工）。
- 前置依赖：R-T1–R-T5。
- 测试与验证：`make docs-check` 绿；`grep` 三表一致（§13.1a-④ == CONTRACT L5-④行 == focused-gate 指针）。
- 性能要求：无（文档-only）。
- 兼容性 / 迁移影响：零行为变更。
- 完成标准：三表一致绿；`docs-check` 绿。

## R5. 最终验收流程（严格可执行；每步记录通过 / 失败 / 跳过三数，红即停）

```sh
git status --porcelain && git log --oneline -5 && git worktree list
cat NEXTPAS_CORE.pin
uptime; free -h; ps aux --sort=-%cpu | head -n 15
make test-server
sh scripts/check-modules.sh
sh scripts/check-duplication.sh
make docs-check
```

- `make test-server`：6 套件全绿（`test_rpc / transport / agent / daemon / superset / http`；`test_http` 75 注册 = 通过 + 6 门控 Skip；重绑失败分支显式 Skip 时通过数减一对应 Skip 加一；记录三数）。
- 三脚本：`check-modules` 绿 + `check-duplication` 绿 + `docs-check` 绿。
- 开工前检查：load 低于 `nproc` 再启重型门；`/` 超 95% 先清理产物；重型门走 slot 锁（`flock -n /tmp/grok-build-slot-*.lock`），三槽占满即改做只读复核，记 pending。
- 全绿后同步 `ROADMAP §8` 流水行与本章状态，作者显式授权后分模块提交（`feat(server): …`；docs 同批）。分支删除等待用户确认。

## R6. 三轮审查记录（本版已修复，只留终版）

- 完整性审查：R-G1–R-G12 全对 R-T1–R-T6。初稿遗漏已修复：① R-G7 排空 e2e 无归属（现归 R-T3）；② R-G10 背压表无归属（现归 R-T5）；③ R-G5 改名与预算同刀未定序（现 R-T5 内先改名后文档）；④ R-G6 因果五词与 gap 下界同刀未定序（现 R-T2 内先五词后 gap）。
- 一致性审查：初稿 R-T3 改 link 主循环加驱逐断言（与零改 `src` 冲突）→ 改纯测试可观测不断阈值；初稿 R-T5 加 `hub.url` 格式门（与 fail-open 指针冲突，误拒内网 scheme 风险）→ 改文档指针冻结；初稿 R-T1 改阈值收紧 900ms（与现行缝合基座冲突）→ 改沿用阈值只加纯面全窗；初稿 R-T6 改 §1.3 状态行（与一次一模块纪律冲突）→ 改只增 §8 流水行。
- 可执行性审查：每刀修改对象到文件 / 函数级；验证命令均为现存 `Makefile` / `scripts` 目标；完成标准均为可断言谓词；时序容差显式（只断下界与记数可查，不断绝对毫秒）；改名刀行为零变可测；文档刀 `docs-check` 可验。
- 并发优化：Wave 1 内 R-T1→R-T2 串行（同改 `relay.pas` / `test_http` 纯面段）；Wave 2–3 串行（同改 `test_http` 同一文件）；Wave 4 与 Wave 3 不同文件可并行（写并发 ≤2，读多写少）；Wave 5–6 串行收尾。总写并发 ≤2。同仓一次一个重型门；core 零改动不开 worktree。

## 附录 R-A 三仓锚点（引用不搬运）

- codex：`async-utils/src/backoff.rs:1-17` 200ms 指数 ±10% jitter；`app-server-transport/.../websocket.rs:78-80,1334-1342` 远控 WS `min(backoff,30s)` 到 cap 停增；`server_api.rs:339-349` `Retry-After` 下界 + 有界 jitter；`protocol.rs:113-142` `Ack{seq_id,segment_id}` + `ClientEnvelope.cursor` + `BoundedOutboundBuffer retain 未 ack`；`websocket_retry_tests.rs:34-138` 真 listener 前两次 409 第三次放行 + cap 边界 + 虚拟时间跳过。
- opencode：`session/retry.ts:27-83` 2000ms 指数 + 25% jitter + 三级 hint 优先；`ws-pool.ts:26-38,108-119` CONNECT 15s / IDLE 5min / MAX-AGE 55min + `streamFailures>5` 切 HTTP；`event.ts:152-188` `PubSub unbounded + allBounded` 慢端隔离 + `replay` 重放；`session-timeline-transport.spec.ts:10-122` 7 用例矩阵（burst / split / 心跳不改 timeline / clean close / stream error / volatile 不 replay）。
- grok-build：`xai-computer-hub-sdk/src/connection.rs:74-118` 表驱动 `[100,200,500,1000,2000,5000,10000]ms` + `Uniform(0,min(cap,max(slot,1s)))` + `counter+pid+nanos` seed + 上一连接稳定 10s 才复位 + 单次预算 `max(liveness,30s)`；`:115-116,432-447` `ping 30s` + `liveness=min(4×ping,120s)`；`:203-209,2237-2261` RTT-only 重装；`:694-702,1041-1055` `record_session_bind` 重连重放 + `ReconnectEvent{sessions_replayed,attempt}`；`metrics.rs:32-310` `reconnects_total / reconnects_by_cause / disconnect_detail / gap / duration` 固定 label 集。
- 本仓冻结：`codeServer888.md` §5 / §5a / §6 / §12-L5 / §13.1④ / §13.1a-④ / §13.2–13.4 + `server/CONTRACT.md` §9.4 + `config/CONTRACT.md` §19 + bridge §4.2 + registry server 行 + `focused-gate.md` 口径注记。

## R7. 执行绿证（2026-10-08，本章验收关闭）

- 根因收敛：8 个 `test_http` websocket 桩失败（dial loopback / tcp loopback / wildcard / lan-ip / reconnect timing / stitch timing-cursor-local / hub route / liveness reap）同源于 core `WsAppendChunk(...); inline` 在 FPC 3.3.1 下误编译（字面量 `Move` 折叠致握手 400），与 2026-10-01 `1c75723f10` 同因（该提交未进入本系 pin 链）。
- 隔离修复（AGENTS.md#7，主仓 main 不动）：core 主线 HEAD `d26799188d fix(http.ws): WsAppendChunk de-inline` 已含同码修复（core 自测 `test_http_websocket_client` 12/12 + `test_http_websocket` 48/48）；本仓 `NEXTPAS_CORE.pin` 跟进 `90906875df→d26799188d`（date 2026-10-08），`check-core-pin` 在默认共享检出上 PASS，零 `/tmp` 依赖；早前隔离 worktree 补丁退役删除。
- 全门绿证（默认共享检出，slot-1/2 有界排队）：`make NEXTPAS_CORE=/home/dtamade/projects/nextPas/core test-server` 6 套件 `18/0/0 + 13/0/0 + 125/0/0 + 69/0/0 + 12/0/0 + 72/0/6`（另 `test-config` 64/0/0），`MAKE_EXIT=0`；8 旧失败逐名转绿（含 stitch 1.94s、liveness reap 43.61s）+ 合流新增 N-T4、quic matrix、N-T4b 同绿；`check-modules` / `check-duplication` / `make docs-check` 全绿；本分支增量 8 文件（4 docs + pin + 1 注释 + 2 测试）另合流 main 侧 L5-3/L5-⑤/TEST_ONLY 文件（见合流提交），core 主仓零改动（只消费已合流修复）。
- 验收结论：Plan 四条验收标准全达成；gated-4 在场断言仍缺真链路环境（缺席 Skip 口径不变，属非目标，不降标）。
# 重构收官整改 Plan（现行单源 · 2026-10-09 · 基线 main @c85a4d2）

> 当前目标：把重构彻底完成——收敛 P0-2 出站移交残留、回环冻结后续、近期六刀回归债务、文档/门禁/计数单源；落 P1 信封与 L1 缺口的执行入口（P2/P3 节奏另排）。
> 定位声明（根本方向判定）：现有技术路线正确，无需替代方案——执行内核（runtime/tools/session/provider/protocol/TUI/cli/config/workspace）零动；变更面收敛在 server 边界（回环冻结 + 出站移交 + 回帧信封）与文档/门禁单源。本章以前序 N 章为历史基线，不再双头执行；进度只认 ROADMAP。
> 主模块恒为 `server`（先读 CONTRACT 再实现再 tests/server 绿，一次主攻一个模块）。范围冻结：允许改 `src/code888.server.*.pas`、`src/code888.cli.serverops.pas`（出站残留清理以内）、`src/code888.provider.sampling.pas` + `src/code888.provider.pas`（估算/豁免面以内）、`src/code888.protocol.validate.pas`（校验对齐以内）、`src/code888.runtime.budget.pas` + `hosts.pas`（nil 会话 fail-closed 以内）、`tests/server|provider|runtime|protocol` 对应用例、`benchmarks/relay|provider|session` 占位、`scripts/check-*.sh`（规则行以内）、指针文档（`docs/server/*`、`docs/plans/codeServer888.md` §5/§13/§14、`docs/plans/r3-hub-relay-plan.md`、`docs/plans/ROADMAP.md` §8、`docs/remediation.md` 本章、`CHANGELOG.md` 快照行）。
> 越界禁区（另刀）：`runtime/sched` 门与准入（T-S5 只收敛子串，不动阈值/语义）、`session` 落轨与 cursor、`superset/presence` 投影、`server.web` 三页、`config` 五键形状、`tui` 渲染（含 scrollback 留存窗，单独立项）、`nextpas.core` 零改（只读审计，不开 worktree、不动 pin）；codehub888 侧实现归外部，本章只验交接点；QUIC 真门面、hub 审计 DB、计费实现归外部/后继。
> 纪律：底层只 `nextpas.core.*` facade，禁 FPC RTL 直用；禁 `http.impl.*`/`http.ext.*` 直链，禁 QUIC-UDP 直连；一次主攻一个模块；关键设计写借鉴/拒绝/理由，实现不 `uses` 对照仓；重型构建全机互斥（`timeout 1200` 编译 / `timeout 300` bench 单次，有界排队，心跳 30s）。

## R0. 基线事实（2026-10-09 只读取证，五路并发；不确定标 `[未验证]`）

- 基线 main @`c85a4d2`（P0-2 出站移交合入），工作区干净，分支/worktree 零残留。实测计数（只读证据，R-T1 时点值；Wave 执行后现行以 ROADMAP §8 Wave 行为准：agent 127/daemon 79/protocol 66/http 89 注册=83 通过+6 跳过）：`test_http` 83、`test_agent` 126、`test_daemon` 75、`test_provider` 214、`test_session` 157（均为 `T.Test(` 注册数）；`test-tui` 30 执行 + `layout_rect_probe` 仅编译（另 `fork_picker_probe` 仅编译经 check-tui-pty 由双 yaml 真跑，lane 共 32；旧 R0 "40 个二进制目标"为粗数，本句为准）；`bench-check` 跑 `phase1/tui/turn/turn_real/reactor`（目标名 `bench-relay-bin`，旧 "Makefile:406" 为时点行号，不钉行号），`bench_relay_stats` 编译过不进门（R-T5 后已进门，见 R-G20）。
- P0-2 落点（`c85a4d2` 8 文件）：CLI 见出站即 `exit 3`；daemon 双入口保签名、保 `GDaemonStatTenant`、删 link 装配与启停；`relay.link/dial` 留仓参照（头注记，零逻辑改）；`daemon never dials` 门在位；传输门 + R-T5 同退役；r3 计划 codelink 节 + 7 接缝成文。
- P0-1 落点（`751e805`）：`code888/hello` 免鉴权 + `kServerProtocolVersion=1`/`kServerMethodCount=27` 单源 + codeServer888.md §14 + `test_loopback_freeze` 10 件进 lane。
- 三仓对照结论（证据行见各任务）：hello 采 grok-build 金丝雀钉形 + opencode ACP 版本能力形（借形不借线）；出站归属采 opencode 无常驻拨号姿态（P0-2 已落）；信封 `seq/cursor/调用方幂等键` 为超越机会（三家各解一半）；jobs 进度采 grok `Progress可丢/Terminal恰一次` 纪律；检查点已统一三家最优（codex 用户回合钳制 + grok FS+git 联动 + append-only WAL），只剩 FTS 索引后继；cost 表拒 opencode（诚实规则保持，采 grok fail-closed-to-zero 一半）；审批采 grok 两条 scope 规则（harness-owned decision + 同 vein/decline binding）收 `Always` 前缀；会话 truth 保持 WAL（采 grok sqlite-FTS 作二级索引，不迁 truth）；relay 计时测试采 grok 合成文件直写法 + opencode 脱敏 record-replay。
- 前期 backlog 定价（全部行级证据）：budget nil-Deduct S、ValidatePart 不对称 S（blast M 视档案杂散）、estimator Output 腿 S、fold 孤儿 end S、allowlist 主体键 NEEDS-DESIGN、git ref 已 KILL、scrollback 留存窗 M（单独立项）、modal 72 doc-改 S（code-改 M 视快照）。

## R1. 问题—根因—目标总表（全部有行级证据，每行必有任务与验收）

| # | 问题 | 根因 | 目标形态 | 任务 | 验收 |
|---|---|---|---|---|---|
| R-G1 | `r3-hub-relay-plan.md` L2/L4 读作现行（daemon 出站），实已 P0-2 退役 | 移交只改 L0–L4 冻结备查头，未给 L2/L4 加退役横幅 | L2/L4 首行 `SUPERSEDED by P0-2` 横幅，冻结行文不动 | R-T1 | grep L2/L4 横幅在位；docs-check |
| R-G2 | ROADMAP `:20/:118/:141` NEXT/范围/基数仍旧口径（`L0–L6 NEXT`、`内核出站常驻现行`、`agent 109/daemon 55/superset 7/http 32`） | 转向只改 §1.3M14 行与 §4 codelink 行，§0/§2/§4 里程碑三处漏同步 | 三处与 §4 codelink DONE 一致（NEXT=适配轨 P1；R3 范围改历史快照注记；基数改时点冻结+指 §8） | R-T1 | 三处文案与 §4 一致；docs-check |
| R-G3 | CHANGELOG 停 2026-10-01，P0-1/P0-2 零记录 | 快照无人滚 | `fresh-until:2026-10-09` + P0-1/P0-2 DONE 两行 | R-T1 | 头行日期 + 两行在位 |
| R-G4 | server CONTRACT `:354` 出站 link 整段作现行 + `:93` `test_http 32 绿` | P0-2 只改 relay-plan/focused-gate/ROADMAP，CONTRACT 主节漏改 | `:354` 段首 `P0-2 起转参照行为` + `:93` 改历史冻结指现行 | R-T1 | 两处文案；docs-check |
| R-G5 | server 计数三源互斥（CONTRACT 82 vs focused-gate 83 vs remediation 72）+ daemon 新增 6 用例未进组成 + provider/session 计数待对齐（docs 内 `212+3` 互一致，lane 实测 `213+3` 系 [未验证]；R135 已长间隔复验现行 test_provider 225/0/0 + test_mapper_extend 3/0/0，见 round-135-verify.log/round-135-mapper.log 与 `docs/provider/tests/focused-gate.md`现行口径） | 计数行散落三处，无单源 | 计数单源收敛（83=77+6为2026-10-08时点值，现行92见`docs/server/tests/focused-gate.md`口径注记与`docs/server/CONTRACT.md:381`；CONTRACT 改 83；remediation 旧数改时点注记；daemon +6 进组成；provider/session 执行时重数对齐） | R-T1 | 三处一致 + `grep -c T.Test(` 七数组对齐（http/agent/daemon/provider/session + tui 目标数 + bench 族） |
| R-G6 | Daemon `AHubUrl/AHubTicket` 写-only + `DHubHeartbeat/DBackMin/DBackMax` 验后丢弃 + `DRelay` 半读 | P0-2 保签名最小删，残留诚实面缺口 | 签名收敛（三参去二留 tenant？或全留冻注释？判决见 R-T2）+ `hub.*` 计时校验器删除或显式冻结（二选一成文） | R-T2 | 无写-only 参数；校验器去留成文；test-server 绿 |
| R-G7 | `GDaemonStatTenant` 经 CLI 恒 `''`（门先拒），facade 直调才非空；读方以为 hub 租户 | 门前置后生产者语义收窄，注释未同步 | 租户源成文（CLI 恒空聚合键 + facade 注入保留 + P1 以 codelink 为准） | R-T2 | 注释与行为一致；test-server 绿 |
| R-G8 | `RelayLinkStart/Stop` 零调用留仓（~1100 行常驻线程/看守/dial 机器）+ `RelayOutboundEnabled` link 内守卫 dead | 参照实现整体保留，无分级 | 分级判决（整留参照 / 拆 dial-out 留纯面 / 删）：默认整留 + `REFERENCE-ONLY` 标记 + `check-duplication` 误复活看守（grep Start 零生产调用） | R-T2 | 判决成文 + 看守绿；test-server 绿 |
| R-G9 | `config.pas:328` 与 `stats.pas:9` 注释仍点名退役 `RelayTransportEffective` | 代码删完注释漏两处 | 两处改 `HubTransportEffective` 单源述（验收谓词：除"已退役"历史注记外零命中） | R-T2 | grep 旧名零命中（历史快照章 + "已退役"历史注记除外）；docs-check |
| R-G10 | budget `Deduct` nil 会话静默放行（`budget.pas:191-197`），生产靠调用序掩盖 | 无 fail-closed 守卫（`SetBudgetLimits` 有 raising 先例 `:100-102`） | nil 会话显式失败（mirroring SetBudgetLimits raising 形）+ 2 hosts 调用方复核 + 用例 | R-T3 | 新用例红绿；test-runtime 绿 |
| R-G11 | `ValidatePart` 跨字段不对称（`validate.pas:116-156`），脏 `pkToolUse+Text` 等全过 | 校验只按 kind 内字段，未跨 payload 宇宙对齐（宇宙见 `types.pas:148-155`） | ≥6 个跨字段拒绝（原 6–9，实际 10 件超额收编） + 档案杂散 corpus grep 豁免清单（先 grep 再收紧，无豁免不收紧） | R-T3 | 新用例红绿；corpus 零误伤证据；test protocol 面绿 |
| R-G12 | 估算漏 `ToolResult.Output`（`sampling.pas:76-93`），大 trbJson 工具输出低估致 auto-compact 迟发 | 估算只计 Text/Error 两腿 | 加 `Length(string(Output))` 腿 + 用例（含大 Output 迟发回归） | R-T3 | 新用例红绿；compact 相关面绿 |
| R-G13 | fold 孤儿 `end` 可追加第二 `ToolUse`（`fold.pas:341-379` vs 驱逐 `277-288`） | 驱逐表与 `end` 路径不互斥 | 驱逐 id 追踪 / 孤儿 `end` 拒绝（二选一，落码前定） | R-T3 | 新用例红绿；fold 面绿 |
| R-G14 | 转 shed 三元组文案/data/id-copy 分散（`daemon.pas:1103/1419/1461`） | 三臂各写一遍 | 经 `MakeTurnShed` 单源（`1103` 为 home，另两臂改调） | R-T4 | 三臂同形断言在位；test-server 绿 |
| R-G15 | `RelayLinkPingDue` 内联重实现（`link.pas:626` vs `relay.pas:327`） | 未调现成 `RelayPingDueParam(...,15)` | 改调单源（等价测试已在，先加不等即红断言再改） | R-T4 | 等价断言在位；test-server 绿 |
| R-G16 | waitMs 钳制 ×5（`sched.pas:820/832/840/858/518`） | 同一惯用法五处手写 | `SchedElapsedMs` helper 单源 | R-T4 | helper 用例；test-runtime 绿 |
| R-G17 | 转发兼容层（`link.pas:593/604/621` + `daemon.pas:657 Body` + `relay.pas:266` 恒真） | 零逻辑转发名存实亡 | 折叠 5 名（`HeartbeatKeepsAlive` 先解 pin 再删） | R-T4 | 旧名零命中；相关面绿 |
| R-G18 | `relay.link` 出站三参 + `Parse/Resolve/Enabled` 仅为拒出站而活 | P0-2 后解析链无生产消费 | 出站参数解析链去留判决（删解析 vs 留拒斥）：默认留（拒斥门依赖）+ 冻结注记 | R-T2 | 判决成文；test-server 绿 |
| R-G19 | `SchedDecide/Reason` + `ExecAdmit/Reason` 镜像比较（`sched.pas:450/466/550/565`） | 判定与解释各算一遍 | 共享 cap-state 枚举派生 reason（旧子串断言保持） | R-T5 | 子串断言全绿；test-runtime 绿 |
| R-G20 | bench-check 未进 `bench_relay_stats`；relay/outbound-build/sanitize 三热路径零门控 | 门只跑 5 族 | `bench_relay_stats` 进门（编译占位先行，阈值后立）+ 三占位或 defer 注记 | R-T5 | `make bench-check` 含新族绿 |
| R-G21 | `layout_rect_probe`/`fork_picker_probe` 仅编译无执行归属不明 | lane 无消费 | 两处加注（`compile-only` + 消费方指针）或补执行（二选一） | R-T5 | 注记/执行二选一落地；相关 lane 绿 |
| R-G22 | P1 信封 mint 缺席（无 `{v,id,op,payload}` 构造器；`relay.pas:179-213` outbox 存原生 RPC；answers/approvals/progress 无 emit 路） | hello-v1 只解决版本协商，未建帧面 | 信封构造器 + `op` 分类 + `EnqueueResponse` 首个生产 tap（答案路）+ id 分配（`NextId` 会话域）+ 未知字段策略冻结（hub §3.3 已落地：未知 op 拒 + 未知 FIELDS 透传保留；见 envelope 头注 FROZEN） | R-T6 | 构造器用例；tap 端到端（scripted transport）；test-server 绿 |
| R-G23 | modal 72 vs CONTRACT ≤56（`modal.pas` 调用方 `session.view.modal.pas:254-257`，同级全 56） | dialog 分支未被 CONTRACT 覆盖 | CONTRACT 按分支宽度成文（dialog 72 + picker/result 56；code-改另刀，PTY 快照代价 M） | R-T6 | CONTRACT 分支表在位；docs-check |
| R-G24 | allowlist 匹配键未定（全文 vs 主体前缀，`permission.pas:711-796` 两形并存） | 意图未落字 | 匹配键判决成文 + 用例锁死（二选一） | R-T6 | 用例锁死；workspace permission 面绿（目标名执行前核对） |
| R-G25 | hello 缺 grok 式 pin 注释（版本号可被静默 bump 而不断 wire 冻结） | P0-1 只冻值未冻注释纪律 | schema.pas 加 pin 注释（三要素：现行值 + 永不静默 bump + wire 冻结指针） | R-T7 | 注释在位；docs-check |
| R-G26 | jobs 进度无 `Progress可丢/Terminal恰一次` 纪律（grok 形） | DrainJobs 只有功能断言，无丢弃语义契约 | 进度纪律成文 + drain 端到端断言（terminal 恰一次，progress 可丢不影响终态） | R-T7 | 纪律注记 + 用例在位；test-runtime 绿 |
| R-G27 | `Always` 前缀键无 scope 上界（grok 两规则：harness-owned decision + 同 vein/decline binding） | 信任源可无界放大 | `Always` 键 scope 规则成文 + 前缀越界拒绝用例 | R-T7 | 规则注记 + 用例在位；permission 面绿 |
| R-G28 | relay 计时测试依赖真 turn（cursor/stitch/replay 无合成文件直写法） | 只有 gated 计时 + bench，无 grok 式合成直写 | 合成文件直写 cursor/stitch/replay 用例（不跑 turn，不碰 wall-clock） | R-T7 | 用例在位；test-server 绿 |
| R-G29 | 检查点 FTS 索引缺席（codex/grok 均有，code888 只有 WAL 全扫） | 三仓对照勘探：grok 双轨分离 + 触发器同步 + AND/OR 查询形可借，codex rg/BM25 与 opencode 影子仓可拒（见 M-P2F1 勘探） | M-P2F1 已落地：`FindCheckpoints` 摘要倒排 + `fts.json` 缓存 + AND/OR + 召回 50 + 线性回退 fail-open | M-P2F1 | `test_session` +5 全绿（163/0/0）；本行即闭环证据 |
| R-G30 | 会话二级 sqlite-FTS 索引缺席（truth 保持 WAL 前提下的 grok 形索引） | 三仓对照：grok 标题加权 BM25 + AND/OR 查询形可借，codex rg/BM25-tool 与 opencode LIKE 可拒；core 无 FTS 门面（GQ1 排队），K7 纯切片可复用 | M-P2F2 已落地：`SessionIndexFindRanked` 同召回集 + 打分降序 + 召回帽（拒 SQLite 不变） | M-P2F2 | `test_session` +2 全绿（165/0/0）；本行即闭环证据 |
| R-G31 | 信封 `seq/cursor/调用方幂等键` 可选字段未设计（三家各解一半的超越点） | 需 hub Q1（id 分域）先定，否则键域无主 | 已决不加字段（hub §3.3 已落地：id 即幂等键，会话域 NextId；cursor 复用 X-Code888-Cursor 头；无 seq 字段；见 envelope 头注 DECIDED） | — | 本地已决，见 envelope 头注；解堵仅当 hub v2 强制新 REQUIRED 字段（届时扩展不断 v1） |

## R2. 整改任务（问题→方案→验收一一对应）

### R-T1 文档/门禁单源收敛（R-G1/R-G2/R-G3/R-G4/R-G5，P0，docs-only + 计数实测）
方案：按 R1 表格 exact 文案逐处改（横幅/注记/替换三法），文件清单：`r3-hub-relay-plan.md` L2/L4 横幅、`ROADMAP.md`（§0:20 + §2:118 + §4:141 三处）、`CHANGELOG.md`（头行 + 2 行）、`docs/server/CONTRACT.md`（:354 段首 + :93）、计数三处（focused-gate 组成行 + CONTRACT trail + remediation 旧数时点注记 + daemon +6 + provider/session 重数）；计数以本轮实测为准（http 83/agent 126/daemon 75/provider 214/session 157/tui 40目标含2仅编；执行时重数以 `grep -c "T\.Test\("` 五个 `.lpr` + `Makefile` test-tui 目标数为准）；ROADMAP §8 追加本章登记行；CHANGELOG 快照滚 2026-10-09 + P0-1/P0-2 两行。不碰代码。验收：`make docs-check` + 七数组 `grep -c` 对齐断言（http/agent/daemon/provider/session `.lpr` + tui 目标数 + bench 族名）+ 三处互斥清零。

### R-T7 三仓采纳小件（R-G25/R-G26/R-G27/R-G28，P1，schema 注释 + jobs 纪律 + permission 规则 + relay 测试法）
方案：schema.pas pin 注释（三要素）；jobs `Progress可丢/Terminal恰一次` 纪律注记 + drain 断言（用例名 `JobsDrainTerminalOnce`，test-runtime）；`Always` scope 规则注记 + 越界拒绝用例（用例名 `ExecAllowlistAlwaysBounded`，workspace permission 面，目标名执行前核对）；relay 合成文件直写 cursor/stitch/replay 用例（用例名前缀 `RelaySynth`，test-server，不跑 turn 不断言 wall-clock）。验收：注记/用例在位 + 各面 lane 绿。

### R-T2 出站残留诚实化（R-G6/R-G7/R-G8/R-G9/R-G18，P0，server+cli 最小刀）
方案：判决优先——签名三参去留（默认：去 `AHubUrl/AHubTicket` 留 `ATenant`？或全留冻注释；以调用方 churn 最小且无写-only 为准，落码前定）、`hub.*` 计时校验器删除（无生产消费）或显式冻结（成文二选一）、`GDaemonStatTenant` 租户源注释同步、link 整留参照 + `REFERENCE-ONLY` 标记 + 复活看守、两处旧名注释改单源、出站解析链留用冻结注记。验收谓词：`grep -n "AHubUrl\|AHubTicket" src/code888.server.daemon.pas` 仅 Resolve 行有读（余者零命中）+ `grep -rn "DHubHeartbeat\|DBackMin\|DBackMax" src/` 或删除零命中、或冻结注记在位（二者居一）+ `grep -rn "RelayLinkStart(" src/ --include=*.pas | grep -v "procedure RelayLinkStart" | grep -v REFERENCE` 零命中 + `grep -rn REFERENCE-ONLY src/code888.server.relay.link.pas` 在位 + `test-server` + `test-config` 绿。

### R-T3 正确性三刀（R-G10/R-G11/R-G12/R-G13，P0，runtime+protocol+provider+fold 各一刀）
方案：budget nil-Deduct mirroring raising（`SetBudgetLimits` 形，用例名 `BudgetDeductNilFails`，lane `test-runtime`）+ 2 hosts 复核 + 用例；ValidatePart 加 ≥6 跨字段拒绝（原计划 6–9，实际落 10 件 `TestValidateCross*`，超额收编，上界改 ≥6；先 corpus grep 豁免清单：`grep -rn "pkToolUse\|ToolUse" tests/ testdata/ sessions/ 2>/dev/null` 杂散清单落 `docs/protocol/validate-exemptions.md`（仅杂散存在时建），无豁免不收紧；用例名前缀 `ValidateCross`，lane `test-protocol`）；sampling 加 Output 腿 + 大 Output 回归用例（lane `test-runtime` compact 面 + `test-provider` 估算面）；fold 驱逐/孤儿二选一 + 用例（用例名 `FoldOrphanEndRejected`，fold 面目标执行前核对）。每刀 TDD 红绿。验收：各面 lane 绿 + 新用例在位 + corpus 零误伤证据（豁免文件或零杂散 grep 输出存档）。

### R-T4 去重单源四件（R-G14/R-G15/R-G16/R-G17，P1，server+sched 小刀）
方案：`MakeTurnShed` 收三臂（三臂同形断言，用例缀 `TurnShedSameShape`）；`RelayLinkPingDue` 改调（先加不等即红断言，用例名 `LinkPingDueMatchesParam`）；`SchedElapsedMs` helper（用例名 `SchedElapsedMsClamp`，lane `test-runtime`）；折叠 5 转发名（`HeartbeatKeepsAlive` 先解 pin：`grep -rn HeartbeatKeepsAlive tests/` 定位 pin 用例并更新，再删）。验收：等价/同形断言在位 + `grep -rn "RelayLinkJitterMs\|RelayLinkBackoffMs\|RelayLinkRebuildMs\|TurnStatShedBody\|RelayHeartbeatKeepsAlive" src/ --include=*.pas` 零命中 + `test-server`/`test-runtime` 绿。

### R-T5 门禁与判定收敛（R-G19/R-G20/R-G21，P1，sched+bench+lane）
方案：cap-state 枚举派生 reason（旧子串 `sched queue full…/sched limit reached…` 断言保持）；`bench_relay_stats` 进 `bench-check`（改目标 `bench-relay-bin` + `scripts/bench-check.sh` 纳入该族，编译占位先行阈值后立；旧 "Makefile:406" 为时点行号，不钉行号）；两 probe 取注记分支（按目标名定位：layout 段 + `fork-picker-probe` 目标，旧 "Makefile:199/461" 为时点行号；加 `compile-only` + 消费方指针：layout 经 test-tui 注、fork 经 check-tui-pty yaml 注）。验收：子串断言全绿 + `make bench-check 2>&1 | grep bench_relay_stats` 在位且绿 + 注记在位。

### R-T6 P1 信封与分支成文（R-G22/R-G23/R-G24，P1，server+tui+workspace；本地已闭环）
方案：新单元 `src/code888.server.relay.envelope.pas`（仅 uses `protocol.types` + `nextpas.core.json.builder`，禁回指 relay.link/daemon）：`MakeEnvelope(AOp,APayload,AId)` 构造器 + `op` 分类常量 + `NextId` 会话域分配说明；tap 复用既有 `RelayLinkEnqueueResponse`（非新建 `EnqueueResponse`，消歧在此）；scripted harness 走 `tests/server/test_http.lpr` 既有 `SetScriptedResponse` 范式（tap 用例缀 `EnvelopeTap`）；未知字段策略已冻结（hub §3.3 已落地：未知 op 拒 + 未知 FIELDS 透传保留；seq/cursor/幂等键已决不加字段，见 envelope 头注 FROZEN/DECIDED）；modal 按分支宽度 `docs/tui/CONTRACT.md` 成文（dialog 72 + picker/result 56）；allowlist 匹配键判决 + 用例锁死（用例名 `ExecAllowlistKeyLocked`，workspace permission 面目标执行前核对）。验收：构造器用例 + tap e2e（scripted）+ CONTRACT 分支表在位 + docs-check + 相关面绿。

## R3. 实施顺序、依赖与并发优化（按依赖×风险×收益，不简单罗列）

- Wave 1（三并行，文件集不交）：R-T1（纯文档）‖ R-T3-budget（`runtime.budget+hosts`）‖ R-T3-validate（`protocol.validate`）。理由：零交集，最高价值先行（单源防误读 + fail-closed + 校验对齐）；sampling/fold 虽亦不交但让出构建槽（重型构建占 1 槽，读多写少）。
- Wave 2（R-T1 落盘后，三并行）：R-T2（server/cli，需 R-T1 的计数口径为据）‖ R-T3-sampling（`provider.sampling+provider`）‖ R-T3-fold（fold 单元）。理由：三者文件集互不交。
- Wave 3（R-T2 落盘后，串行）：R-T4（server/sched 去重，需 R-T2 后的最终形态为基；同 `daemon.pas`/`link.pas`/`relay.pas` 写串行）。
- Wave 4（R-T4 落盘后，两并行）：R-T5（sched-cap + bench/probes）‖ R-T6 + R-T7（R-T6 信封/成文 + R-T7 三仓小件；`sched.pas` vs `relay.pas` 互不交；未知字段策略待 hub 答复，未复则 R-T6 只交构造器+分类+modal+allowlist）。
- 每波合入前跑本波 lane + docs-check；波末跑扩大验证（`test-server` 全量相关面）。总并发 ≤3，重型构建占 1 槽。
- 显式不排入本章：scrollback 留存窗（M-P2S DONE，见 tui SCROLL.md M-P2S 节）、QUIC 真门面（外部，解堵见 codeServer888 §13.1a③）、hub 审计 DB（外部，解堵见 §13.1a⑥）、计费表（拒）、`SchedDecide` 语义改（禁，只收敛子串）、modal code-改 72→56（PTY 代价，另刀）、检查点 FTS 索引（M-P2F1 DONE，R-G29 闭环）、会话打分排序（M-P2F2 DONE，R-G30 闭环）、后台心跳+金额换算+变更集对象（M-P2L1 DONE：`JobHeartbeatTick`/`JobStateIsTerminal` + `BillingToMicroCents` + `TChangeSet`，见 runtime CONTRACT §3.3/tools CONTRACT）、信封 `seq/cursor/幂等键`（已决不加字段，见 envelope 头注；解堵仅当 hub v2 强制新 REQUIRED 字段）。

## R4. 最终验收流程（严格、可执行）

1. `make docs-check`（计数三源一致 + 链接全过）。
2. `NEXTPAS_CORE=<pin-worktree>/core make test-server test-runtime test-config test-provider test-session test-protocol`（各 EXIT 0，记录通过/失败/跳过三数；任一红即停）。
3. `make bench-check`（含 `bench_relay_stats` 新族绿；阈值未立项只验编译+跑通）。
4. `bash scripts/check-duplication.sh` + `bash scripts/check-modules.sh`（双门绿）。
5. `grep -rn "RelayLinkStart(" src/ --include=*.pas | grep -v "procedure RelayLinkStart" | grep -v REFERENCE` 零命中 + `grep -rn REFERENCE-ONLY src/code888.server.relay.link.pas` 在位（R-G9 旧名验收谓词为"除 `已退役` 历史注记外零命中"：`config.pas:328` + `stats.pas` 相关注释行为"已退役"历史说明，非 stale 引用）。
6. 七数组下限断言（`grep -c`，只增不减；新增用例同步更新本文计数行；现行下限：http ≥89 注册=83 通过+6 跳过、agent ≥127、daemon ≥79、protocol ≥66、provider ≥214、session ≥157）：`test_http ≥89`、`test_agent ≥127`、`test_daemon ≥79`、`test_provider ≥214`、`test_session ≥157` + `Makefile` test-tui 目标数（30 执行 + layout 仅编译 + fork 仅编译经 pty，lane 共 32） + `bench-check` 族名（含 relay；旧 R0 "≥83/≥126/≥75 + 五族"为 R-T1 时点值，本句为准）。
7. `git status --porcelain` 干净 + `git worktree list` 仅 main + 无残留分支；`ROADMAP §8` 本章登记行在位；`CHANGELOG` 快照 2026-10-09。
8. 未决项清单：无模糊未决；外部解堵条件见 codeServer888 §13.1a 开关表（缺席 Skip，置 env 即重入），P2 backlog 见 ROADMAP §4（M-P2F1/M-P2F2/M-P2S/M-P2L1 心跳+金额+变更集），信封已决见 envelope 头注。

## R5. 三轮审查记录（本版已修复，只留终版）+ 并发优化

- 完整性审查：R-G1..R-G24 共 24 项逐行对 R-T1..T6（T1 覆 G1–G5、T2 覆 G6–G9+G18、T3 覆 G10–G13、T4 覆 G14–G17、T5 覆 G19–G21、T6 覆 G22–G24），无遗漏；初稿遗漏已修复：① G8 复活看守未进验收（现补）；② G20 阈值未立项先编译占位（现补）；③ G22 未知字段待 hub 答复分支（现补「未复只交构造器+分类」）。
- 一致性审查：T2 签名收敛与 P0-2 保签名冻结一致（判决二选一，落码前定，不预设删）；T4 去重与 P0-1 冻结 wire 一致（只收敛内部调用，不改形状）；T6 信封构造器与 hub §3.3 一致（未知字段待答复，不预设转发语义）；T3 corpus 豁免与“无豁免不收紧”一致；无过度设计（scrollback 窗/QUIC/计费表/SchedDecide 语义改书面拒，不建任务）。
- 可执行性审查：每任务修改对象到文件/函数级（R-T6 新单元路径与 `EnqueueResponse` 消歧已补；R-T1/R-T3 文件清单已内联任务体）；验证命令均为现存 Makefile 目标（`test-protocol:108` 在位，R-A 旧注记已删；bench 纳入改目标 `bench-relay-bin` + 脚本，不钉行号）；完成标准均为可断言谓词（R-T2/R-T4/R-T5/R-T6 谓词已补 grep/用例名；R4 计数改下限断言 + 五 `.lpr` 路径枚举）。
- 并发优化：Wave 1 三并行（文件集不交，sampling/fold 让槽）；Wave 2 三并行（R-T1 落盘后，T2‖sampling‖fold）；Wave 3 串行（R-T4 需 R-T2 形态，同文件写串行）；Wave 4 两并行（R-T5‖R-T6+R-T7，`sched` vs `relay` 不交）；总并发 ≤3，重型构建占 1 槽，读多写少。
- 并发优化：Wave 1 三并行（文件集不交）；Wave 2 两并行（R-T1 落盘后）；Wave 3 串行（R-T4 需 R-T2 形态）；Wave 4 两并行（R-T5‖R-T6）；总并发 ≤3，重型构建占 1 槽，读多写少。

## 附录 R-A 不确定项（标 `[未验证]`，不得当事实）

- provider `212+3` vs `213+3`：docs 内 `212+3` 互一致，`213+3` 零命中；以执行时 `grep -c` + lane 实跑为准（R-G5 已收敛此口径）。
- `check-idle-cpu` 阈值与新 loop 调度对准情况（需实跑，未跑；解堵：跑 `scripts/check_idle_cpu.py` 取数即闭环，不设新门）。
- hub v2 新 REQUIRED 字段（未发生则无动作；发生时扩展不断 v1，见 envelope 头注解堵句）。


> 当前目标：codeServer888 §13.1⑥ hub审计DB落盘 — 六环→四类映射落盘 + 90d留存验证查询可跑 + 写失败/背压/批处理策略冻结；实现归 codehub888，本仓交付指针完备 + 本地环完整可算。
> 本章以前序 N 章（如有）为 Plan 单源、本章为最佳形态落码记录；H-series ⑥章转历史归档。

# M14-L5-⑥ hub审计DB落盘 N-series 落码（N-T4/N-T4b 最佳形态 · 2026-10-08 · 现行单源追加章）

## 落码内容（最佳形态）

- `src/code888.server.daemon.pas`：`RecordDaemonShed`（`'local'` 键 + `RelayNormalizeTenant` 单源归一）接两 shed 臂；`TurnFastSubmitRefused` 快路臂租户先快照再 `ReleaseInFlight`，记数审计走值语义重载 `RecordDaemonShedTenant`（释放后零对象读，防 UAF）。
- `src/code888.server.relay.audit.pas`：预算注记补 `RelayAuditCountByKind/RelayAuditHasKind` 锁内 `O(256)` 点名（注释 only，`n≤256` 不建索引）。
- `tests/server/test_http.lpr`：`TestDaemonShedRecorded (N-T4)` 收窄为等位臂单测 + 新增 `TestDaemonFastShedRecorded (N-T4b)`（门席位 + 在飞配对，非空租户各 +1 且带租户、`Submitted` 零动、在飞归零、`-32002` retryable、teardown 租户仍可读）；`78 注册 = 72 通过 + 6 门控跳过`（在场 `73 + 5`；2026-10-08 时点值，83=77+6 同为该时点值，现行 92 见 `docs/server/tests/focused-gate.md`口径注记与 ROADMAP §8 R-T1 行）。
- `tests/config/test_config.lpr`：`KTestExports/LSaved` 补第 9 位 `CODE888_TEST_CROSS_HOST_TOKEN`（与 `Makefile` 9 token 对齐，test-only）。
- 文档：`codeServer888.md` §13.1a⑥ readiness 指针 + §13.3 readiness 五项；`CONTRACT §9.4` / `diag-coverage:25` / `focused-gate` 计数同步 `78/72/73`（含 peer-matrix `73/72` 与指针 `78=72+6` 订正）；`ROADMAP §8` 本行登记。

## 门（本章验收数）

`test-server` 全绿（`test_rpc` 18 + `test_transport` 13 + `test_agent` 125 + `test_daemon` 69 + `test_superset` 12 + `test_http` 72/0/6（2026-10-08 时点值，现行 77+6 见 ROADMAP §8 R-T1 行）含 N-T4/N-T4b；`test_config` 64/0/0）+ `check-modules` / `check-duplication` / `docs-check` / `check-core-pin`（`d2679918/2026-10-08`）全绿。
# M14-L5-① auto/wss 真 hub 双端闭环整改 Plan（2026-10-08 现行单源追加章）

> 当前目标：M14-L5-① `auto/wss` 真 hub 双端闭环。DoD 真源为 `docs/plans/codeServer888.md` §13.1①：公网可达 codehub888 对端就位时，双端问答一轮 + 审批一轮 + 远端三条写一次补齐零重放（补齐=3、`isReplay` 去重数可查、bearer/tenant 头断言），含 §13.4 turn 载荷经 link 双向转发（帧级路由已绿，载荷转发归入本项）。重入开关为 `CODE888_TEST_HUB_URL(+_TICKET/_TENANT)`，缺席 Skip（`Makefile:268-280` 透传，默认零加时）。
> 本章是该目标的执行单源。本章落盘后，2026-10-07 H-series ①章（本文件 `# M14-L5-① …H-series · 2026-10-07` 节，H0–H5）即转为历史基线：纯面 12 件已落地部分以本章 U0 为准，其余未闭环项以本章 U1–U7 为准，不再双头执行。进度只认 `docs/plans/ROADMAP.md`。
> 主模块恒为 `server`（先读 `docs/server/CONTRACT.md` 再实现再 `tests/server` 绿，一次主攻一个模块）。范围冻结：允许改 `src/code888.server.relay.pas`（纯决策批）、`src/code888.server.relay.link.pas`（常驻接线批）、`src/code888.server.relay.stats.pas` / `src/code888.server.relay.audit.pas`（计数/审计行最小增）、`src/code888.server.agent.pas`（去重键分流与生产者 tap 两处以内）、`src/code888.server.daemon.pas`（租户透传注释与断言以内，不改签名）、`src/code888.cli.serverops.pas` + `src/code888.cli.support.pas`（门文案与 doctor 展示以内）、`src/code888.config.pas`（注释以内，不改五键形状）、`tests/server/test_http.lpr`（gated ①深化 + 纯面门测）、指针文档（`docs/server/CONTRACT.md` §9.4、`docs/server/diag-coverage.md`、`docs/server/tests/focused-gate.md`、`docs/plans/codeServer888.md` §5/§13.1①/§13.4、`docs/nextpas-core-bridge.md` §4–§4.2、`docs/plans/ROADMAP.md` §8、`docs/reference-codebases.md` 附录行）。
> 越界禁区（另刀，只留重入判据）：`runtime/sched` 三层门与准入、`session` 落轨与 cursor 口径、`superset/presence` 投影、`server.http` sniff 与 `server.web` 三页、`config` 五键形状（已冻，只许注释）、`tui/cli` 呈现；`nextpas.core` 零改（本章只读审计其 `IWebSocket` 面并登记反哺候选，不开 worktree、不改 core main、不动 pin 值）；codehub888 侧桶算法、DB schema、签发面实现归外部，本章只验指针与交接点。`tenant-relay` 第二发射点只在 U1 落（此前 `test_daemon` C10 白名单 `['local-d37']` 在 U1 前保持）。
> 纪律：底层只 `nextpas.core.*` facade，禁 FPC RTL 直用；禁 `http.impl.*` / `http.ext.*` 直链，禁 QUIC-UDP 直连（bridge §4.1 保持）；一次主攻一个模块；关键设计写借鉴/拒绝/理由，实现不 `uses` 对照仓；重型构建全机互斥（`make -j12`，`timeout 1200` 编译 / `timeout 300` bench 单次，`flock -n` 非阻塞锁，排队有界 5min、心跳 30s，轮询 5–15s 带总超时）。

## U0. 基线事实（2026-10-08 只读取证，五路并发；不确定标 `[未验证]`）

- 工作区：`/home/dtamade/.grok/worktrees/projects-code888/2026-10-08-d3c8f9c7`，HEAD `4ba6584` detached。开工 `load 35`，`free avail 37G`，8 个同基线 worktree 并存（同仓库重型构建只占 1 槽；本章起草零重型执行，门测数全部沿实读引用并标 `[未重跑]`）。
- 出站链路现状（`src/code888.server.relay*.pas` + `daemon.pas` + `cli.serverops/support/parse.pas` + `config.pas` 实读）：
  - 拨号恒 WSS 已接线：产品唯一真拨号点为 `relay.link.pas:764` `ConnectWebSocket(GLinkCfg.HubUrl, LOpt)`（全仓 `ConnectWebSocket` 仅两处：该行产品 + `relay.dial.pas:160` 回环门测）；鉴权/租户/cursor 头装配 `:750-759`；`Transport` 仅统计/审计键用（`:73-75` + `:558-560` 头注“拨号恒 WSS，到达刀再分流，本轮不抽象”；全仓无 `case Transport of` 拨号分流）。`auto`/空→`wss` 落定接线（`RelayTransportEffective :568-580` + `HubTransportNormalize config.pas:312-321` + doctor 本地复刻 `support.pas:384-393`）。`quic` 无门面启动拒 exit 3（`QuicFacadeAvailable` 恒 False `:561-566` + `RelayTransportGate :582-600` + `serverops.pas:94-99`）。`tcp` 有键无路（落定透传但仍走 WSS 拨号）。
  - 保活环已接线：单常驻线程 + 存续期唯一看守（`RelayLinkStart :991-1032` + `RelayLinkProc :930-989` + `RelayLinkWatchProc :277-335`，5s 切片 `kRelayWatchIntervalMs`）；`Stop` 顺序冻结 Abort→wake→join（`:1034-1090`，`Close` 不断传输故不用，Cancel 经 waitable 管约 10ms 醒 parked 读）；锁序 `LinkMu` 外层→`StatsMu/AuditMu` 内层单向；退避/重建分流、Ping、心跳、verdict、统计/审计记账全链已备。core 缺面下该形态为约束内最优（见 K4）。
  - 载荷双向转发缺席（本章核心缺口）：`RelayLinkEnqueue` 全仓零生产者调用（仅定义 `:421`；出队唯一消费在写半部 `:847` 永 False）；`HandleTurnRun`（`agent.pas:2879` 起）全程无 Enqueue 调用；读循环 `:864-877` 收帧仅计数记活，头注 `:865` 明示透传帧内容归上层路由、本循环只保活；应用层 `-32000` 待帧消费者调缝（`:701-704` + `:153`）；verdict 调用点 `:903-909` 传硬编码 `0` 无真 code 透传。结论：有泵无管的保活环。
- 门测现状（`tests/server/test_http.lpr:4374-4448` 实数 75 注册 = 69 常驻 + 6 门控 Skip `[未重跑]`；`Makefile:268-280` 透传 8 开关；`focused-gate.md:260-275` 口径一致）：
  - H-series 12 件中 11 纯 + 1 本地真拨（`LivenessReapLink` 经 `TL5TcpHolder` 本地桩）；R/L5-③ 2 件纯；L5-⑤ 6 件中 2 真本地 Handle + 4 纯；L5-④ 4 件中 1 本地缝合 e2e + 3 纯。零公网 hub 证据。
  - `TestReentryHubDualEnd :2851-2900` 在场态仅拨通 + 租户头单源 + cursor 头单源 + `control/ping` 一帧往返三断言（`:2883-2888`），无 `turn/run`、`approval/decide`、`session/create/load`、三条补齐、`bearer` 负例、租户隔离在真 hub 下的任何断言；缺席三 Skip 点（`:2860-2861`、`:2875`、`:2890`）。
  - 本地缝合 `TestRelayLinkStitchTimingCursorLocal :1332-1605` 本地四元强（up/down/本地 turn/重连 cursor `deduped` + `IsReplay` 推进 + 首→次 attempts 间隔下界 900ms + 三审计配对），但 transport 写死 `tcp` + 租户 `l5-stitch-tenant` 桩，与公网 WSS hub 不等价；重绑失败即 `Skip :1290/:1567`。
  - 帧级 vs 载荷断层：`TestRelayHubRouteDualEnd :2068-2160` 经自定义 `ROUTE/WATCH` 帧协议断言不透明串路由 + 越租 `REFUSED` + 64KiB+1 超限 `REFUSED`；而 `RelayFrameReplayableTable :2586-2600` + `ForwardDecision :2794-2811` + H-T3b `:4008-4030` 明示 `turn/run、approval/decide、session/create/load、turn/cancel` 永不可重放、门只放查询帧；`:1810-1817` 注释明示引擎 turn 载荷经 link 转发为后继。hub 路由桩从未见过 `code888/turn/run` 真载荷。
- 配置与可观测（`config/CONTRACT.md` §19 + `codeServer888.md` §5/§5a/§13 + `server/CONTRACT.md` §9.4 + `diag-coverage.md` 实读）：
  - 五键冻结（`hub.enabled=false` / `hub.url=""` / `hub.transport=auto` / `hub.heartbeat_s=15` 钳 1..120 / `hub.backoff_s="1,60"` 上限钳 300s；`CODE888_HUB__*` 产品键 vs `CODE888_TEST_*` 门测开关正交）。`stats` 64 键 + `audit` 六形 256 环 + 溢出记数 + 未知串记数 + 送达等式（字节五项 + `dropclosed_frames` 帧列）+ 租户回退 `''` 聚合键 + 六环→四类映射全部冻结。`tenant-relay` 零发射（现发射仅 `local-d37`，C10 白名单看守）；`rakRoute/rakShed` 有形无产品发射，随载荷转发后继；hub DB 归外部（四类 + 90d），本仓交接点为环 256 + `DroppedOldest`、键 64 + `DroppedKeys`、映射单源句。
  - 文档计数漂移（逐处实录）：17（R1/R2 基数）/ 24 vs 25（同日漂移 `[未验证]` 何者笔误）/ 25→30 / 30→32（ROADMAP 里程碑基数）/ 32→39（R-series）/ 44（H 前中间值）/ 45→50（44→45 差 1 `[未验证]` 疑 peer matrix 常驻化）/ 50→62（H-series+③）/ 68（⑤合入后通过数）/ 74=68+6（diag 行，已 stale）/ 75=69+6（现行实现态，与 diag 差 1 系 peer matrix 常驻化所致，属预期增量）/ 52（remediation 旧快照，已过期）/ peer 在场 70 vs 60、缺席 69 vs 59（`focused-gate.md` 同文件两处矛盾，60/59 疑 H 前旧数 `[未验证]`）/ 42（设计态规范数，与实现态 75 不混算）/ pin（bridge §4.2 写 `4141c800/2026-10-05`，实测 `NEXTPAS_CORE.pin rev=90906875df… date=2026-10-07`，已 stale）/ doctor 6→7 行（加性增行，跨文档行号已漂移）。
- core 底座（`~/projects/nextPas/core` HEAD `382a245b38` 实读 + pin 处 `git show` 核验；本任务零 core 改动、未开 worktree）：
  - `ConnectWebSocket` 公共门面存在且唯一可消费（`nextpas.core.http.pas:91,119-122,639-651,1670-1702` → `http.websocket.pas:93-108,141-148`）；`check-modules.sh:299-306` 白名单放行 `server.relay.dial/link` 同门面，`grep http.impl|http.ext` 在 relay 域零命中；QUIC 出站门面缺席确凿（公共 `http.pas` 内 quic/h3/UdpDial/WebTransport 零命中；`net.quic.*` + `http.impl.h3.*` 头注冻结为实验回环 TCP framing，QUIC-UDP dial pending）。
  - 缺面三件确凿：Pong 对读侧不可见（`websocket.pas:1366-1369` 吞 Pong）；读超时 surface 缺席（`TWebSocketOptions :34-77` 无读超时，`:1016-1023` 显式无界读）；并发 R/W 锁缺席（`TWebSocketImpl :214-230` 零锁）。`Abort`（`:1683` 关流幂等不抛，parked 读以传输错误唤醒）vs `Close`（`:1654` 只发帧不断传输）语义冻结；bridge “main 已移除 pin 住旧面可用”注已过期（现 main 已回补），需同步一行。
- 三仓对照（本轮实读，引用不搬运；实现不 `uses` 对照仓）：
  - codex 有最接近双端：`codex-rs/app-server-transport/.../remote_control/`（pairing 码 + `expires_at` + bearer + `PING 10s/PONG_TIMEOUT 60s/RECONNECT_BACKOFF_CAP 30s` + `BoundedOutboundBuffer` + `acked_cursor=(seq,segment)` + `x-codex-subscribe-cursor` 续订头），但 hub 为 OpenAI 托管远端非自持薄 hub；唯一真 QUIC 为 `codex-rs/tcp-tunnel` MASQUE 窄域代理（非 app 默认路径）。
  - grok-build 有最完整 hub：`xai-computer-hub-sdk/.../server.rs + connection.rs`（`HubConnectionPool` 按 `(url,principal)` 复用 + 逐会话 `replay serve/session_bind` + `on_reconnect_settled` 全重 serve 才 settle）+ `xai-grok-workspace/.../hub.rs`（provider/consumer 双向）+ `xai-grok-shell/.../agent/relay.rs`（`KEEPALIVE 15s/READ_LIVENESS 60s(4×)/backoff 1s doubling→60s`，仅凭据被接受才 reset）+ `remote/sync.rs`（`MAX_PENDING 512` 满 flush 再丢最老 64，`Drop` 丢 pending 本地 JSONL 为准）+ `bot_relay/README`（`seq` 非 dedupe 键，`hub:resync_required` 才算 resync）。但租户桶、90d 审计 DB 三仓均零命中，为本仓自创超越项。
  - opencode 明确无真 hub：单实例 `sync/`（单写者 + `seq` 全序 + 事件日志重放）+ `mdns.ts` 局域网发现 + debug 插件本地代理；全仓 `pairing|hub relay|tenant|audit` 零命中。其 `event.ts` 有界 dropping（慢者自爆）可借，无界路径为反例明确拒绝。
- 架构方向结论：薄 hub + 出站唯一 + WSS 缺省 + fail-closed + 默认关闭出站方向正确，无根本性重写项。① 是增量转发刀，不是换底座。

## U1. 差距—根因—目标总表（全部有 U0 证据行；每行必有任务与验收；无遗漏）

| ID | 问题（证据） | 根因 | 目标形态 | 任务→验收 |
|----|--------------|------|----------|------------|
| U-G1 | 载荷出向生产者缺席：`RelayLinkEnqueue` 零生产者（U0 出站链路条）；outbox 永空，写半部 `:847` 永 False（U0） | 保活形态与转发形态共用单线程，写半部先行、生产者 tap 未排期 | 出向 tap 接线：引擎 turn 帧经三门（租户允许 + 可重放 + 64KiB）入队；门拒静默不记 shed，满拒才 `-32002 tenant-relay` + 记数审计；转发默认关=无生产者=空队零行为保持 | U-T1→A-U1 |
| U-G2 | 载荷入向消费者缺席：读循环收帧丢弃（U0 `:864-877` + `:865` 头注）；无 decode、无 method 分发、无 `HandleTurnRun` 回注 | 读循环只保活，帧消费者调缝未立项 | 入向路由缝：读到帧即交帧消费者（decode → method 分发 → 引擎执行 → `isReplay` 去重 → 回帧）；保活计数保持；消费者缺席时行为与旧一致 | U-T1→A-U1 |
| U-G3 | 应用层 `-32000` 与 verdict 真值断：注释待调缝（U0 `:701-704` + `:153`）；verdict 调用点硬编码 `0`（U0 `:903-909`） | 传输级分类先行，应用层 code 透传未接 | 首帧 verdict 真 code 透传：传输可分类直调现缝，应用层 `-32000` 由帧消费者调缝；鉴权拒记 `rakRoute` + 不复位 + 按退避重拨，不快重拨风暴 | U-T1→A-U1 |
| U-G4 | 转发门与载荷矛盾未解：门只放查询帧（U0 门测条），而 DoD 要 turn/审批过 hub；`RelayFrameReplayable` 把执行判不可重放正确，但扇出语义未冻 | 分类纯面与执行路径分离，hub 扇出语义未定 | 执行态强制门冻结：不可重放帧永不经 outbox（纯门 + link 断言）；审批跨端仍以引擎仲裁为准，hub 只透传首决帧（设计冻结在 CONTRACT，不存 hub 真相）；turn 载荷转发走出向 tap，审批帧走同 tap 同门 | U-T1→A-U1 |
| U-G5 | gated ① 只拨通：三断言 vs DoD 三件（U0 门测条）；DoD 三件无 harness | 真对端缺席期只搭拨号脚手架，重入深化未展开 | 开关在场跑满 DoD 三件（问答一轮 + 审批一轮 + 三条补齐零重放 + 头断言 + 记数审计）；缺席仍 Skip 零加时；`TENANT_SCALE` 档只在开关在场跑 | U-T2→A-U2 |
| U-G6 | Transport 三重复单源违反：`HubTransportNormalize` vs `RelayTransportEffective` vs doctor 内联复刻（U0 出站链路条）；未知串语义三处不一致 | 分层有意但纯函数未收敛 | Transport 单源收敛：一纯函数 + 两薄转调；未知串语义三处一致；doctor 展示只调单源 | U-T3→A-U3 |
| U-G7 | 退避/jitter 双层转发过度封装：`RelayJitterMs` vs `RelayLinkJitterMs`、`RelayBackoffSec` vs `RelayLinkBackoffMs/For`、`RelayLinkPingDue` 内联 vs `Param`（U0 源码域条）；主循环用 Param，旧内联成死兼容层 | 缺省/生效值分层未收敛调用点 | 调用点收敛：主循环与门测只走 Param/单源；旧内联标 deprecated 转调，不再新增调用；行为逐字节一致由缺省一致门测看守 | U-T3→A-U3 |
| U-G8 | 死兼容与死写：`RelayHeartbeatKeepsAlive` 恒真零调用（U0）；`CliServerDaemon DRelay.Transport` 死写（U0 源码域条：赋值不外传，daemon 内重建） | 兼容层未清理；CLI 与 daemon 双重建 | 删除或 deprecated 死兼容；CLI 死写删除或转有效装配（二选一落盘，行为零变）；`daemon` 双入口加 CALLER-MUST-GATE 注释已在 ③ 章，本章复用不重立 | U-T3→A-U3 |
| U-G9 | 租户三源隐式一致：`GDaemonStatTenant` vs `TAgentServer.FTenant` vs `GLinkCfg.Tenant`（U0 源码域条）；空租户语义两处分叉 | 一致性靠双入口同值传入，无断言看守 | 租户一致性断言：daemon 双入口同值传入 + 空聚合键 `''` 语义冻结 + 门测钉住三源一致；行为零变 | U-T3→A-U3 |
| U-G10 | 同名异物与 shed 双构造：`provider.transport` vs `server.transport` vs relay `Transport`（U0）；`RelayShedData` vs `RelayShedDetailsData` 三处同形（U0）；审计归类过宽 `RelayAuditHubCategory` 无独立消费者（U0 `[未验证]` 消费点） | 命名与构造随功能落地，收敛未排期 | 命名冻结（relay 档注释改 `HubTransport` 别名冻结，不改单元名；provider/server transport 头注互指一句）；shed 构造单源快照（旧形逐字节 + 新形 additive，门测钉住）；审计归类保留（有消费者则接线，无则书面冻结不扩） | U-T3→A-U3 |
| U-G11 | 稳定性四件未钉：join 无超时靠 Cancel 语义（U0）；`Proc` 记账异常吞掉（U0 `:974-985`）；8MB 帽无字节计数器（U0 条数×单帧推导）；测试缝常驻产品二进制（U0 `SetHeartbeatSecForTest/HealthyLatched/WatchBeats`） | 有界小常数先行，兜底与可查性未排期 | join 超时兜底或书面冻结（二选一落盘）；记账异常记审计可查（吞掉改记数）；8MB 字节计数或书面推导冻结（二选一落盘）；测试缝隔离或常开诊断冻结（二选一落盘，`{$IFDEF TEST}` 缺席则书面冻结） | U-T4→A-U4 |
| U-G12 | 性能复用三件未收敛：outbox O(n) + audit O(256) + stats O(64) 各写一遍位移/扫描（U0）；`GetTickCount64` 高频（U0 每轮≥2 次）；零复用 Ring | 有界小常数先行，复用未排期 | 复用收敛或书面保留（二选一落盘）：共用 Ring 泛化或三副本保留冻结 + 复杂度预算书面（64/256/128 线性上限 + 高吞吐量级走 gated scale guard，不进默认门）；时钟调用收敛（记活路径一次取时） | U-T4→A-U4 |
| U-G13 | 文档计数与指针漂移（U0 文档条全部）：75 vs 74、52 过期快照、peer 70/60 两处、24 vs 25、pin stale、doctor 行号、bridge Abort 注过期 | 实现先行文档滞后 + 指针悬空 | 一次收敛：CONTRACT 门测行 + focused-gate + ROADMAP §8 + diag 行 + bridge 行同源；旧公式删除线；`docs-check` + `check-duplication` 绿 | U-T5→A-U5 |
| U-O1 | 超越锁死未与转发键接通：64 键 + `DroppedKeys` + 256 环 + `DroppedOldest` + 送达快照 + 纯单源已成形（U0），但未与 ① 转发键接通；三家无租户/帧级可告警闭环 | 本地闭环已成形但转发键未接 | 转发键接通 stats/audit/等式 + 门测锁死，形成三家没有的本地可算闭环 | U-T1/U-T2/U-T5→A-U1/A-U2/A-U5 |
| U-O2 | 成熟吸收未逐项落盘：grok 全抖动/复位/priority/无帧判死/分层 cap/单源 shed/带内刷新、codex cursor/有界/双循环、opencode 有界 dropping（U0 三仓条） | 纯面已单源，接线缺逐项决议 | 逐项决议落盘：采纳项进纯面（Pascal 零 IO 全量可测为独有形态），拒绝项写理由；本章只落与 ① 直接相关三项（接受才复位已在 H 章、全抖动 env 可调、priority 心跳旁路），余下列后继不扩范围 | U-T6→A-U6 |

借鉴/拒绝（结合单机 Pascal 常驻 + 出站唯一 + 薄 hub 定位，不照抄）：借 codex 出站穿透 + cursor 续传 + 有界 shed（`CHANNEL_CAPACITY 128` 同量级已用）+ 双循环读写分离思想（本章 U-T1 入向/出向缝为其落点）；借 grok 出站常驻 + 15s 心跳 + 4× 读活 + 1s 起 60s 封顶退避 + 接受才复位（H 章已落，本章复用）+ 全抖动 + 大群错峰下限 + 初连/重连区分 + env 可调 + priority 旁路 + 应用 ping/pong 分离 + 无帧判死 + per-attempt 预算下限 + diag 三态 + 分层 cap + 单源 wire + 有界等 + 带内刷新（本章 U-T6 逐项决议）；借 opencode 有界 dropping（慢者自爆不连累快者）+ Transport/Framing 两段分离思想（provider 侧已有，不新建第二套 HttpClient）。拒 P2P 直连（NAT 复杂度，三仓零命中）、多 hub（真相分裂，三仓零联邦证据）、互联网入站监听（攻击面；回环/UDS/局域网不在此列）、OT/CRDT 合并（单写排队已冻）、codex `-32010+30s TTL` 拒绝式（无重试恢复）、opencode 无界队列 + 云 relay（hub 只转不透明帧）、grok 每 session 线程 + 永不归还 blocking 池（线程随 session 线性涨）、codex MASQUE 直引（窄域代理非 app 传输）。架构方向结论见 U0：无根本性重写项。

## U2. 整改任务（问题→方案→验收一一对应；每刀含 12 要素）

### U-T1 载荷双向转发接线（U-G1/U-G2/U-G3/U-G4 + U-O1，P0，① 核心）
- 问题：有泵无管的保活环（见 U-G1–U-G4）。
- 根因：写半部先行、生产者 tap 与帧消费者调缝未排期。
- 目标形态：出向 tap（引擎 turn 帧经 `RelayForwardDecision` 三门入队，门拒静默 False，满拒 `-32002 tenant-relay` + 记数审计）+ 入向路由缝（读到帧即交帧消费者：decode → method 分发 → 引擎执行 → `isReplay` 去重 → 回帧；保活计数保持）+ verdict 真值（传输分类直调现缝，应用层 `-32000` 由帧消费者调缝；鉴权拒记 `rakRoute` + 不复位）+ 执行态强制门（不可重放帧永不经 outbox；审批以引擎仲裁为准，hub 只透传首决帧）+ `tenant-relay` 第二发射点本刀落（C10 允许集扩双值，缺席实际仍单值）。
- 整改方案：`relay.pas` 零改或只加注释（纯表已冻）；`link.pas` 接出向 tap 调用点 1 处 + 入向消费者缝 1 处 + verdict 真 code 透传 1 处（单文件串行合批）；`agent.pas` 加生产者 tap 1 处（`HandleTurnRun` 后，不改排队/仲裁语义）与去重键分流 1 处（hub 路径记落定值 vs 本地 `local`，键分流）；转发默认关（无生产者=空队零行为；开关在场 + `hub.enabled` 真值才开）。
- 涉及范围：`src/code888.server.relay.link.pas` + `src/code888.server.agent.pas`（两处以内）+ `tests/server/test_http.lpr`（纯面 0 增，gated 深化归 U-T2；本刀只加本地 tap/缝直驱用例 2 个以内）+ `docs/server/CONTRACT.md` §9.4 转发行（一句分界 + 容量 + shed 源双值）。
- API/架构调整：纯加法 + 受控并发一处（写半部已冻形态不变，入向缝与写半部同线程半双工或经看守节拍，待 W0b 复核行数；本章不另起写线程）；锁序冻结行同步进 link 头注；wire 加性（hub 帧载荷不透明，旧端忽略）。
- 实现顺序：Wave 2 接线批（前置 Wave 1 纯冻与 W0b 复核；单文件串行）。
- 前置依赖：Wave 1（U-T3 纯收敛名冻）+ W0b（core 面复核：沿 ③/H 章结论复用，不重审；若 core 改 park 语义才重验）。
- 测试与验证：本地 tap 直驱 2 用例绿（出向三门 + 入向缝伪帧，不真拨）+ 既有 `tcp/loopback/wildcard/lan-ip` + H12 全绿；关闭态 `DialOnce` 行为零变。
- 性能要求：入队 O(1)；满 path 只记数审计；stats O(64) + audit O(256) 保持（租户少；高吞吐走 U-T2 scale guard，不进默认门）；热路径零新锁（复用 `LinkMu` 外层→内层序）。
- 兼容性/迁移影响：默认关；开后满则具名 shed（调用方按 `source` 分流重试，见 §13.4）；旧端无感知；无迁移脚本。
- 完成标准 A-U1：2 用例绿 + C10 白名单双值绿（缺席实际单值 + 满 shed 覆盖新值）+ `docs-check` 绿。

### U-T2 gated ① 满 DoD（U-G5 + U-O1，P0，① 门面）
- 问题：gated ① 只拨通（见 U-G5）。
- 根因：真对端缺席期只搭拨号脚手架。
- 目标形态：开关在场跑满 DoD 三件（拨通头透传 → 问答一轮 `turn/run` 经 tap 转发 fake 回显 → 审批一轮首决 ok/后到 superseded 跨端 → 远端三条一次补齐零重放补齐=3 + `IsReplayDeduped` 可查 + 等式配平）；缺席仍 Skip；不断言 wall-clock 单点值（轮询预算 + 区间断言）；`TENANT_SCALE` 档只在开关在场跑（2 租户×128 口径，不进默认门）。
- 整改方案：测试-only 深化（产品转发默认关，开只在开关在场 + `hub.enabled` 真值路径）；桩侧补 cursor/审批回显最小件（测试内，不建 hub 真相）。
- 涉及范围：`tests/server/test_http.lpr`（gated ①深化）+ `docs/server/tests/focused-gate.md`（计数口径）+ `docs/server/CONTRACT.md` 门测行（75→新数，落盘时以实测为准）。
- API/架构调整：无产品 API 变；无 wire 变。
- 实现顺序：Wave 3 门面批（前置 Wave 2 冻；只碰 test + gate/docs 行）。
- 前置依赖：U-T1（tap/缝冻）后做。
- 测试与验证：在场跑满三件；缺席 Skip + 套件绿 + 零加时（`time` 对比落盘，沿 R-T2 教训）。
- 性能要求：gated 轮仅开关在场加时；默认零加时。
- 兼容性/迁移影响：缺席行为零变；旧端无感知。
- 完成标准 A-U2：缺席 Skip 绿 + 在场三件绿（有真 hub 时；无真 hub 则在场项记 Skip 并写明缺 peer，不虚构绿）。

### U-T3 抽象收敛（U-G6/U-G7/U-G8/U-G9/U-G10，P1）
- 问题：单源违反与死码（见 U-G6–U-G10）。
- 根因：分层与兼容层随功能落地，收敛未排期。
- 目标形态：Transport 一纯函数 + 两薄转调（未知串三处一致；doctor 只调单源）；退避/jitter 调用点收敛（只走 Param/单源，旧内联 deprecated 转调，行为逐字节一致）；死兼容删除或 deprecated（`RelayHeartbeatKeepsAlive`），CLI 死写删除或转有效装配（二选一落盘，行为零变）；租户三源一致断言（双入口同值 + 空聚合键冻结）；命名冻结（relay 档 `HubTransport` 别名注释，不改单元名）；shed 单源快照钉住；审计归类书面冻结（有消费者则接线，无则不扩）。
- 整改方案：`relay.pas`（单源 + 转调）+ `link.pas`（调用点收敛 3 处以内）+ `config.pas`（注释 1 行）+ `serverops/support/parse.pas`（死写 1 处 + 展示 1 处）+ `agent/daemon.pas`（租户断言 2 处以内，不改签名）+ `test_http`（缺省一致 + 三源一致 2 用例以内）。
- 涉及范围：上列文件；不改五键形状、不改拨号、不改 pin。
- API/架构调整：纯函数收敛；无 wire 变；无新 `uses`（需新面先改 registry + bridge，本刀不触发）。
- 实现顺序：Wave 1 纯批（与 U-T4 纯同文件串行合批，单 writer；文档 U-T5 可并行）。
- 前置依赖：U0 证据（已齐，本章 U0 即输入）。
- 测试与验证：缺省一致 + 三源一致绿 + 既有 gate/three-way 全绿；`check-modules` 绿。
- 性能要求：纯函数 O(1)；门测 p99<1ms 量级（短临界无锁；沿既有 gate 纯面口径，不新建 bench）。
- 兼容性/迁移影响：二进制行为零变；旧端无感知。
- 完成标准 A-U3：收敛用例绿 + 三门绿（`check-modules` + `check-duplication` + `docs-check`）。
- 落码偏离注记（2026-10-08 合流时）：U-G8 原定“CLI 死写删除”，合流 main 时并行 lane 已按 R-G8 将该死赋值书面冻结保留（门过留档，行为零变，双方共认赋值不外传）；以 R-G8 冻结为准，本章“删除”选项作废，现状以 `serverops.pas` 冻结注释 + CONTRACT/ROADMAP 行指针为准。

### U-T4 稳定与性能收敛（U-G11/U-G12，P1）
- 问题：兜底与复用未钉（见 U-G11–U-G12）。
- 根因：有界小常数先行，兜底与复用未排期。
- 目标形态：join 超时兜底或书面冻结、记账异常记审计可查、8MB 字节计数或书面推导冻结、测试缝隔离或常开诊断冻结、Ring 复用或三副本保留冻结 + 复杂度预算书面、时钟调用收敛（四组二选一全部落盘，不悬空）。
- 整改方案：`link.pas`（join/记账/缝 3 处以内）+ `relay/stats/audit.pas`（计数/Ring 注释或泛化，最小增）+ `test_http`（兜底直驱 1 用例以内；高吞吐不进默认门，走 gated scale guard）。
- 涉及范围：上列文件；不改线程模型（单线程半双工 + 看守保持，core 缺面未到前不升级读写分离）。
- API/架构调整：无 API 变；无新线程；无新锁。
- 实现顺序：Wave 1 纯批 → Wave 2 接线批（与 U-T1 同文件串行合批）。
- 前置依赖：U-T3 名冻（同文件串行）。
- 测试与验证：兜底直驱绿 + 既有 `reconnect timing` + stitch 全绿；`SLOW=1` 同倍放宽保持。
- 性能要求：记活一次取时；到期判 O(1)；看守 5s 一醒零热点；stats 64 + audit 256 + outbox 128 线性上限书面冻结。
- 兼容性/迁移影响：零行为变或只向更快可查收敛；无迁移脚本。
- 完成标准 A-U4：兜底用例绿 + 四组二选一全部有落盘结论 + 三门绿。

### U-T5 文档收敛（U-G13 + U-O1，P2）
- 问题：计数与指针漂移（见 U-G13）。
- 根因：实现先行文档滞后 + 指针悬空。
- 目标形态：CONTRACT 门测行 + focused-gate + ROADMAP §8 + diag 行 + bridge 行同源（现行 75=69+6；74 行更新；52 快照删除线；peer 70/69 对齐并删 60/59 旧数；24 vs 25 判笔误后对齐；pin 跟进 rev/date 不改语义；doctor 行号对齐；bridge Abort 注更新一行）。
- 整改方案：docs-only；每文件一行或一段；旧公式删除线；不碰 src/tests。
- 涉及范围：`docs/server/CONTRACT.md` + `docs/server/tests/focused-gate.md` + `docs/plans/ROADMAP.md` + `docs/server/diag-coverage.md` + `docs/nextpas-core-bridge.md` + `docs/plans/codeServer888.md`（§5/§13.1①/§13.4 精度行）+ `docs/reference-codebases.md`（附录一行）。
- API/架构调整：无。
- 实现顺序：Wave 1 文档批（与 Wave 1 纯批并行，不同文件；名冻后收尾）。
- 前置依赖：U-T1–U-T4 名冻后收尾（输入名/容量/开关名以代码为准）。
- 测试与验证：`make docs-check` 绿 + `check-duplication` 绿 + `grep` 旧字面零残留（52/60/59/`4141c800` 旧 pin 行/Abort 旧注）。
- 性能要求：无。
- 兼容性/迁移影响：纯文档。
- 完成标准 A-U5：三门绿 + 本章覆盖矩阵无悬空。

### U-T6 三仓吸收决议（U-O2，P2）
- 问题：成熟吸收未逐项落盘。
- 根因：纯面已单源，接线缺逐项决议。
- 目标形态：与 ① 直接相关三项落纯面或书面决议（全抖动 env 可调、priority 心跳旁路、带内刷新指针），余下列后继不扩范围；拒绝项逐项写理由（P2P/多 hub/互联网入站/OT/无界队列/云 relay/每 session 线程/MASQUE 直引）。
- 整改方案：docs-only 决议表（`docs/reference-codebases.md` 附录一行 + `docs/server/CONTRACT.md` 一句）；若有纯面增量则归 U-T3/U-T4 波内合批，不另起波。
- 涉及范围：上列 2 文档；src 零改或只在 U-T3/U-T4 波内合批。
- API/架构调整：无新 API；无新 `uses`。
- 实现顺序：Wave 1 文档批。
- 前置依赖：U0 三仓证据（已齐）。
- 测试与验证：`docs-check` 绿；若有纯面增量则对应门测绿。
- 性能要求：无（纯面 O(1) 沿既有口径）。
- 兼容性/迁移影响：零。
- 完成标准 A-U6：决议表落盘 + 三门绿。

## U3. 实施顺序、依赖与并发优化（依赖、风险、收益排序；非简单罗列）

```text
Wave 0 只读审计（并行 2）：W0a 基线核对（git status/pin/行号复核，落 U0）∥ W0b core 面复核（沿 ③/H 章结论复用：IWebSocket 无并发锁/无读超时/Pong 不可见 → 单线程半双工 + 看守保持；若 core 改 park 语义才重验）。验收：U0/W0b 落盘。
  → Wave 1 纯批 + 文档（并行 2）：W1a relay/link 纯收敛合批（U-T3 + U-T4 纯，单 writer 串行合批，单文件集）∥ W1b 文档决议批（U-T5 + U-T6，不同文件）。验收：test_http 纯面绿 + docs-check 绿。
  → Wave 2 接线批（串行 1）：U-T1 载荷双向缝（出向 tap + 入向缝 + verdict 真值 + 强制门，单文件串行；stats/audit 复用零新键）+ U-T4 接线三处合批。验收：本地 tap/缝直驱绿 + H12 + tcp/loopback/wildcard/lan-ip 全绿 + 关闭态零变。
  → Wave 3 门面批（串行 1）：U-T2 gated 深化（前置 Wave 2 冻；只碰 test_http + gate/docs 行）。验收：缺席 Skip 绿 + 零加时。
  → Wave 4 总验收（串行 1）：U4 全门 + ROADMAP §8 登记 + 作者授权后提交。
```

- 排序理由：U-T3/U-T4 纯收敛先行（风险低、收益高：消单源违反与死码，后续接线名冻）；U-T1 接线居中（风险最高：并发缝与 verdict 真值，需纯冻后单文件串行）；U-T2 门面最后（依赖 tap/缝冻，无真 hub 则缺席 Skip，不阻塞前波）；U-T5/U-T6 文档与纯批并行（不同文件，零交叉）。
- 并发上限：写任务窄并发 ≤2（读多写少）；同仓库重型构建只占 1 槽，全机 ≤3（`flock -n /tmp/grok-build-slot-1..3.lock` 依次试，抢不到即做只读；槽 2/3 需 `load<40 && avail>8G`；`timeout 1200` 编译，`timeout 300` bench 单次；轮询 5–15s 带总超时，禁裸 `sleep 900`/无超时 `while true`）；core 反哺零（本章不开 worktree）。

## U4. 覆盖矩阵（问题→任务→验收；无遗漏）

| 问题 | 任务 | 验收 |
|---|---|---|
| U-G1 出向生产者缺席 | U-T1 | A-U1 tap 直驱绿 + C10 双值 |
| U-G2 入向消费者缺席 | U-T1 | A-U1 缝伪帧绿 + 关闭态零变 |
| U-G3 verdict 真值断 | U-T1 | A-U1 真 code 透传 + 鉴权拒 audit |
| U-G4 转发门矛盾 | U-T1 | A-U1 不可重放永拒 + 仲裁冻结句 |
| U-G5 gated 只拨通 | U-T2 | A-U2 缺席 Skip/在场三件 |
| U-G6 Transport 三重复 | U-T3 | A-U3 单源 + 三处一致 |
| U-G7 退避双层 | U-T3 | A-U3 调用点收敛 + 缺省一致 |
| U-G8 死兼容/死写 | U-T3 | A-U3 删除或 deprecated 落盘 |
| U-G9 租户三源 | U-T3 | A-U3 一致断言绿 |
| U-G10 命名/shed/归类 | U-T3 | A-U3 冻结句 + 快照钉住 |
| U-G11 稳定四件 | U-T4 | A-U4 四组二选一全落盘 |
| U-G12 性能复用 | U-T4 | A-U4 预算书面 + 时钟收敛 |
| U-G13 文档漂移 | U-T5 | A-U5 三门绿 + 旧字面零残留 |
| U-O1 超越锁死 | U-T1/U-T2/U-T5 | A-U1/A-U2/A-U5 可算闭环 |
| U-O2 成熟吸收 | U-T6（+U-T3/U-T4 波内） | A-U6 决议表 + 纯面绿 |

## U5. 最终验收流程（严格可执行；每步记录通过/失败/跳过三数，红即停）
# D37 三层门复验整改 Plan（D2-series · 2026-10-08 · 现行单源追加章）

> 当前目标 8：D37 三层门执行接线复验。D 章 T1–T8 + 目标 8 T0–T10 + Q-series Wave 0–3 已落地（`test_sched` 41→本章 54、`test_daemon` C3/C6/C10、`test_agent` N16 全绿），本章只收敛复验残留，不重开新方向。
> 执行只认本章，进度只认 `docs/plans/ROADMAP.md`。主模块恒为 `runtime（sched/filelane/turn/subagent）` + `server（daemon/diag）` + `tools（registry/base）`；`session/protocol` 只加审计载荷字段，不改落轨格式；`tui/cli` 不动；`nextpas.core` 零改（只读审计 `ThreadPool(0)` 语义与 `os.procinfo` 面名，若缺面只记反哺候选，不开 worktree）。
> 纪律：一次一模块，先 CONTRACT 再实现再 `tests/<module>` 绿；三仓对照写借/拒，实现不 `uses` 对照仓；测试只认 `nextpas.core.test`，基准只认 `nextpas.core.bench`；缺省行为零变化（除 D2-T1 exec 单占位计数修正外，无行为放宽）。

## D2-0 基线事实（2026-10-08 只读实测，不猜；不确定标 `[未验证]`）

- 冻结数字：`src/code888.runtime.sched.pas:62-95` 全局 `16/144`、agent `8/48`、file `8/32`、exec `4/16`、net `4/16`、media `2/8`、meta `8/48`、turn `8/128`（运行=`CODE888_TURN_POOL_CAP`，`src/code888.version.pas:271`）；判定序同路径→全局→通道（`sched.pas:382-399`）；映射名例外 `run_agent→agent`、`image_generate→media` + `SideEffect` 主判 + class 回落（`:349-374`，工具永不进 `scTurn`）。
- 有状态门：`TSchedGate.TryEnter/Enter/Leave/Snapshot` + `SharedSchedGate` + `NormalizeSchedLimits`（运行≤0钳1、排队<0钳0）+ K79 跨通道排队不挡运行位已修（`:594-643`）；`EnterTimed` 计时包装（`:731-742`）+ `RunningCap/QueuedCap` 活帽配对读（`:556-572`）+ `SchedPoolSnapshotAll` 一屏聚合（`:822-838`）+ 取消 tombstone 有界 8192（`:845-890`，`subagent.pas:1774,1899` 已消费）。
- 全通道接线已落地：`src/code888.runtime.turn.filelane.pas:80-100` 非 agent 工具先 `SchedChannelOf` 再 `Enter(Ch,1,30s)`，file 叠路径锁双门、余通道单门；`src/code888.runtime.turn.pas:714` 经 `AcquireFileLane`，`turn.pas:659,1048` agent 单/批 `Enter(scAgent,30s)`，`jobs.pas:440` 后台 `TryEnter(scAgent)` 非阻塞。
- 池：`src/code888.runtime.pool.pas` 注册表单源 + 三指标；`TeamPoolRegistry` eager 默认单例（`sched.pas:799-818`）与 `ServerPoolRegistry`（`daemon.pas:368-371`）同型分立两实例；daemon 三池 `daemon:dispatch/turn/pump` 经表（`:2068-2075`），段收尾释条目（`:2196-2198`）；turn 池 `TurnPoolCapEffective`（`:509-513`）与 `TurnCaps.MaxRunning` 同源 8。
- turn 提交：`daemon.pas:1367` 快路 `TryEnter(scTurn)` 即交、队非空排 `GTurnWait`（帽=`TurnCaps.MaxQueued`，`:991-1125`）、满/超时具名 `-32002 turn_shed/retryable/source=local-d37` 经 `RelayShedData` 单源（`relay.pas:118,332` + `rpc.pas:71` 常量）；释放同步 `TurnTaskProc finally Leave`（`:1284-1292`）与异步 `DaemonTurnDone Leave`（`:1246-1262`）恰一次；C3 `TrySubmitAcceptedConn` 双门瞬时准入提交即还（`:1642-1724`，reactor 路 `:2221-2355` 同形）。
- 审计：`protocol.types.pas:56-57` `EK_SCHED_SHED/EK_SCHED_PEAK` 已注册；`turn.pas:821-875` + `jobs.pas:203,436` 拒绝/峰值落轨（只审计不恢复，与 `diag.pas:78 kKillRecoveryRestoresQueue=False` 一致）；`diag.pas:227-238` `DiagSchedLine/DiagDeliveryLine` 双行，`DiagSnapshot:210` 仅含 `DiagSchedLiveLine`（门侧运行/排队/峰值，shed/dropped=-1）。
- 门测/门禁：`tests/runtime/test_sched.lpr` 41→54 用例（D2 +13：单占位/nil 门/预算纯面/预算超时/饥饿归因/未知回落/活帽跟随/等待镜像/拒因前缀/换门隔离/双释计数/零路径锁/预算冻结）与 CONTRACT §3.8 一致；`check-modules.sh:713-739` D37 guard 只锁全局16/144 + agent8/48 + turn128 + turn运行取常量 + 名例外 + 全局优先，未锁 file/exec/net/media/meta 与 30s；`check-duplication.sh:327-342` 规则14b 锁 turn 池单源；`bench-check.sh:89-113` sched 七行阈值经 `bench_phase1` 同函数体进硬门（`bench_sched` 仅快跑采样）。
- 三仓现况（只读对照仓，不抄 API）：grok `admission.rs` 三层信号量 session16/conn256/global1024 固定序 + 单共享 deadline + 有界等3s + 具名 `-32016 tool_busy` + `overloaded_response` 单源 + `admission_wait_seconds/queued_ms/queue_depth` 三埋点；codex 逐调用派发无全局门 + 阻塞池隔离 + 双循环读写分离 + `-32001 Overloaded` + RAII 许可析构归还 + Request 满回错 vs 非 Request 可阻塞；opencode 调用点配额文件8/远端4 + `AsyncQueue` + 按路径锁。详见 `docs/reference-codebases.md §3.14/§3.16` 与草案 §2/§10。

## D2-1 反思：差距—根因—目标总表（全部有 D2-0 证据行）

| ID | 问题 | 根因 | 目标形态 | 优先级 |
|----|------|------|----------|--------|
| D2-G1 | exec 双占位：exec 工具先 `FileLaneAcquire Enter(scExec)` 再窄槽 `TryEnter(scExec)`，一次调用占 2 个 exec 位，有效并发 4→2 且全局计数双记 | T1 全通道与 L6 窄槽分两刀落地，未定义叠加语义 | 一调用一席位：filelane 已持 scExec 时窄槽只做 RAM 预算纯检，跳过二次占位 | P0 |
| D2-G2 | 两段 30s 串行最长 60s：`Enter(Ch,30s)` + `PathLocks.Acquire(30s)` 顺序各等 30s，无共享 deadline，路径争用可钉住 turn worker 60s | E3/T3 各配 30s 未收敛总预算 | 单调用总预算 30s：首段耗时扣减后余量给次段，超时具名归还已占位 | P0 |
| D2-G3 | dispatch 池无运行帽：`GConnMaxWorkers=0` 自适应直建池，C3 瞬时准入提交即还，短帧洪泛绕过 D37 运行位 | C1 固定池与 D37 门分期落地，turn 单源后 dispatch 未跟进 | dispatch 池有效帽函数 + 文档映射 + 双向钉死（短帧=`scMeta` 瞬时档 + 池帽有效值，改任一处即红） | P0 |
| D2-G4 | 全局 144 共享排队可饿死 turn：工具通道排队占全局位，turn 到达时全局满即 shed，即使 turn 通道有空位 | 判定序全局优先 + 单全局队列，144=turn128+16 只保 turn 满时工具可排，反向无预留 | 语义冻结不改判定序；补 turn 饥饿检出门测 + diag 预警 + 预留后继判据（另刀再做优先级队列） | P0 |
| D2-G5 | 映射启发式脆弱：名例外仅 2 个，误标 `SideEffect`/未知工具静默落 `scFile`，新工具靠人记 | `SchedChannelOf` 推断在先，注册表未声明 lane | 注册表显式 lane 单源 + 推断仅回落未知；全表一致门测（注册表 vs 调度无分歧） | P0 |
| D2-G6 | guard 未锁 file/exec/net/media/meta + 30s：改值不红，漂移温床 | T10 只锁全局/agent/turn 最小集 | guard 锁全通道运行/排队 + 30s 常量 + 活帽配对存在 | P1 |
| D2-G7 | 活帽未消费：`RunningCap/QueuedCap` 已交付，turn 窄槽与 daemon 快路仍用冻结常量 `kSchedExec*` | Q-T5 只交付读面，替换记后继 Q-T5b 未执行 | 调用点切活帽（门实例读值，nil 门守旧常量），行为零变 | P1 |
| D2-G8 | exec 纯检 + 占位 TOCTOU：快照计数后 `TryEnter`，并发窗口可漂移；nil 门建临时门快照（0,0）语义特殊 | 预算面与计数面分两步，未原子化 | 先预算纯检（无锁可重试），再单次 `TryEnter` 为准（快照仅诊断）；nil 门走纯检直通语义文档化 | P1 |
| D2-G9 | wait-ms 未进观测：`EnterTimed` 仅门测用，`TurnStats/diag` 无等待字段，排队延迟不可归因 | Q-T5 计时尚无落点 | 审计载荷加 `waitMs` + `DiagSchedLine` 加 `waitMs` 加法字段（旧解析容忍） | P1 |
| D2-G10 | 工具拒绝缺结构化信封：turn shed 有 `-32002/retryable/source`，工具拒绝仅 plain 文本 + 审计事件有字段，调用方难分流 | 两条拒绝路径分刀实现，未统一前缀 | 统一拒因前缀 `sched shed [code=-32002 retryable=true source=local-d37 channel=<lane> …]`，审计载荷全字段，wire 不增新码 | P1 |
| D2-G11 | 文档漂移四处：草案 `16/64` 三行旧值；CONTRACT `六通道` 实七；`test_team 26` 实 27；`bench_turn` 双口径 | 多刀并行，草案/合约/门测数靠人工同步 | 四处订正 + `docs-check` 加三处一致断言（旧值零残留） | P1 |
| D2-G12 | bridge/registry 缺两条：`core.os.procinfo ProcessContainerMemLimitBytes` 与 `config ExecMemMbResolve` 无登记 | L6 落地时只改代码未回写桥表 | bridge §4 + registry 补两行（只读复用 + 纯委托，零新面） | P1 |
| D2-G13 | 门测缺口六项：nil 门直通、换门不串扰、双路 `Leave` 恰一次竞态、無路径零锁、30s 常量钉死、`sched_peak` 全字段 | E1–E4/T1–T8 只覆已接线 happy path | 六项补齐（纯面 + 小帽 + 零残留断言）， focused-gate 计数同步 | P1 |
| D2-G14 | 重复/掩盖三处：`PatchFirstPath` dev/null 与 `patch.IsDevNull` 并存；`schema.pas:172 -32002` 字面量；`Leave` 钳零掩盖双释 | 叶拆分 + 常量钉顺序 + fail-safe 钳制各自有意，未收敛 | dev/null 收敛 `tools.base` 单源；字面量改引常量；`Leave` 保持钳制 + 加 `UnbalancedLeave` 计数可观测（不抛） | P1 |
| D2-G15 | 双注册表分立：`TeamPoolRegistry` 与 `ServerPoolRegistry` 同型两单例，新人易误作双轨 | team/server 分域各持表，未冻结分工 | 文档冻结分工（team 表管 team/agent 长度类，server 表管 dispatch/turn/pump），代码不动 | P2 |
| D2-G16 | diag 双行未一屏：`DiagSnapshot` 仅 sched 行，delivery 行需 daemon 另调，排障需拼两处 | C7/F2/K6.6 分刀，未收敛组合 | daemon 侧组合函数（sched 行 + delivery 行一屏）+ 文档，不改 `DiagSnapshot` 签名 | P2 |
| D2-G17 | 通知 vs 请求满策略未分离：出站/泵满与 turn 准入同走具名 shed，慢端可拖快端 | T8 只落请求侧具名，通知分级为后继注记 | 本轮文档注记 + 泵满计数已存复用，不新建通知队列语义（另刀判据） | P2 |
| D2-O1 | 共享 deadline + 显式 lane + 统一信封 + wait 直方图四件套，三家无一家集齐 | — | 本轮四件套即超（Pascal 单机确定性 + 事件溯源，见 D2-2） | P1 |

做对的（保持）：纯决策与有状态门分离、K79 跨通道 fix、叶锁单向、jobs 前后台席位语义、dispatch/turn/pump 按长度分离、具名 fail-closed、`RelayShedData` 单源、tombstone 有界、池帽单源双向钉死、三仓拒绝项（无全局 FIFO/无界池/线程随 agent 涨）。

## D2-2 对标择优（引用不搬运；拒绝写理由）

| 方向 | grok | codex | opencode | code888 取法 |
|------|------|-------|----------|--------------|
| 有界等待 | 单共享 deadline 横跨三层（总≤`wait_timeout`）借 | 共享 deadline 义借 | — | D2-T2 单调用总预算 30s（首段扣减，余量给次段） |
| 过载单源 | `overloaded_response` 双路共用借 | 两处手写为反例 | — | `RelayShedData` 保持 + D2-T7 工具侧统一前缀（不增新码） |
| 等待可归因 | `admission_wait_seconds/queued_ms/queue_depth` 借 | dispatch/execution 分段计时借 | — | D2-T6 `waitMs` 进审计 + diag（只加观测，不改判定） |
| 取消 | `CancelRegistry` tombstone 借（已落地，保持） | — | — | 保持，D2-T8 补先到取消有界断言 |
| 池 | tokio 恒定 + 阻塞池借恒定思想 | processor/outbound 双循环借读写分离 | fiber 拒（Pascal 无等价） | dispatch/turn/pump 分离保持 + D2-T3 dispatch 有效帽 |
| 互斥 | `file_operation_lock` 按路径 FIFO + 写优先借（已落地） | 单许可思想借 | 按路径锁借 | 保持 RW 共享写独占（已超 grok 独占），D2-T2 补共享 deadline |
| 配额 | 三级准入顺序借 | 无全局门拒 | 调用点配额借数值 | 保持全局→通道→会话三层 + D2-T4 显式 lane（比调用点常量更进一步） |
| 记账 | 原子 + 许可析构借 | RAII 配对借（D2-T8 加失衡计数，不改钳制） | — | 保持 finally 配对 + 失衡可观测 |

超越点：三家均无“显式 lane 注册 + 共享 deadline + 统一拒因前缀 + wait-ms 事件溯源 + 池帽单源联动”组合；code888 以 `events.jsonl` 审计（不恢复席位）+ `version` 护栏 + 全表门测矩阵实现超越。优先级/租户桶/OT 合并书面拒，不建任务。

## D2-3 整改任务（每刀 11 要素；修改对象到文件/函数级）

### D2-T1 exec 单占位（D2-G1+D2-G8，P0，主改 `src/code888.runtime.turn.filelane.pas` + `src/code888.runtime.turn.pas:740-760` + `src/code888.runtime.subagent.pas:1220-1250`）

- 问题：一次 exec 占两席。根因：两刀叠加未定义。目标形态：一调用一席位；预算面与占位面分离。
- 整改方案：`FileLaneAcquire` 已持 `scExec` 时（`ALane.GateChannel=scExec`），窄槽只做 `SchedExecAdmit` 预算纯检，跳过二次 `TryEnter`；非 exec 通道窄槽不触发；subagent 嵌套路同形（共享门，filelane 外 exec 仍单次 `TryEnter`，不双占）。快照仅诊断，最终以 `TryEnter`/`Enter` 返回为准；nil 门走纯检直通（stub 语义文档化）。
- 涉及范围：上列 3 文件 + `docs/runtime/CONTRACT.md §3.8` E3/L6 段 + `tests/runtime/test_sched.lpr`。
- API/架构调整：`TTurnFileLane.GateChannel` 已存复用，无签名变；`FileLaneAcquire` 注释更新；无 wire 变。
- 实现顺序：首刀（风险最高收益最大）。前置依赖：无（只读基线 D2-0 已齐）。
- 测试与验证：新 `TestExecSingleSeat`（exec 工具 filelane 后窄槽不再 `TryEnter`，门 `scExec Running=1` 非 2；小帽 `MaxRunning=1` 下双并发一跑一排非双拒）+ 旧 `TestFileLaneExecUsesExecLane` 更新期望；`test-runtime` 全绿。
- 性能要求：热路径少一次 `TryEnter`（exec），`bench_sched Gate.fast-path` 不劣化（阈值零改）。
- 兼容性/迁移影响：exec 有效并发 2→4（恢复 D37 设计值）；超限行为由双拒变单拒，拒因前缀见 D2-T7；`doctor` 无新增行。
- 完成标准：新用例绿 + `test_tools E3` + `test_team/subagent` 零回归 + CONTRACT 行同步。

### D2-T2 单调用共享 deadline（D2-G2，P0，主改 `filelane.pas:FileLaneAcquire/Release` + `turn.pas:659,1048` agent 等待）

- 问题：两段各 30s，最长 60s。根因：各配常量未扣减。目标形态：单调用总预算 `kSchedTurnEnterTimeoutMs=30s`，首段耗时扣减后余量给次段。
- 整改方案：`FileLaneAcquire` 入口记 `StartTick`，通道 `Enter` 用全预算，路径 `Acquire` 用 `max(0, 30s-elapsed)`；agent 单/批 `Enter` 同源常量不变（单段已是总预算）；取消令牌全程可打断；超时具名归还已占位。借 grok 共享 deadline 义，不抄其 3s 值。
- 涉及范围：上列 2 文件 + CONTRACT §3.8 T3 行 + `test_sched`。
- API/架构调整：无签名变（内部计时）；无 wire 变；锁序不变（门叶锁与表锁仍分段持有，不嵌套）。
- 实现顺序：紧随 T1（同文件串行，先 T1 后 T2）。前置依赖：D2-T1（占位语义先定）。
- 测试与验证：新 `TestFileLaneSharedDeadline`（通道占位耗时注入 + 路径等待余量断言：总等待≤30s+节拍容差；小超时余量零即时拒）+ 取消打断无残留回归。
- 性能要求：多一次 `GetTickCount64` 读，`Flock.read-write` 阈值零改。
- 兼容性/迁移影响：路径争用最长等待 60s→30s（收紧为 D37 设计值）；拒因仍具名，调用方重试语义不变。
- 完成标准：新用例绿 + 长路径锁不再钉死 worker（小帽复现）+ CONTRACT 行同步。

### D2-T3 dispatch 有效帽 + turn 饥饿检出（D2-G3+D2-G4，P0，主改 `src/code888.server.daemon.pas:460,509-518,2068` + `docs/plans/codeServer888.md §6b` + `tests/server/test_daemon.lpr`）

- 问题：短帧无运行帽；工具排队可饿死 turn。根因：分期落地 + 单全局队列。目标形态：dispatch 帽有效可断言；饥饿可检出可预警，不改判定序。
- 整改方案：新增 `DispatchPoolCapEffective`（显式注入 `GConnMaxWorkers>0` 即值，否则 CPU 核数经 core 只读复用或保持 0 自适应——以 core `ThreadPool(0)` 语义为准，`[未验证]` 处落门测分支：若 0=按核自适应则文档化“池帽=核数”，若 0=无界则本刀钳核数；只读审计先行，语义分支门测锁定）；`RegisterPool('daemon:dispatch', DispatchPoolCapEffective, plcDispatch)`；C3 映射文档化（短帧=`scMeta` 瞬时档 + 池帽有效值）；turn 饥饿检出门测（工具洪泛占满全局时 turn 提交仍具名可归因：`shed` 归属全局非 turn 通道，`DiagSchedLine` 可读）；预留优先级队列为另刀判据（本轮不改 `SchedDecide` 序）。
- 涉及范围：daemon 上列行 + server CONTRACT C3/C6 行 + focused-gate TC-MS 行 + `test_daemon`。
- API/架构调整：新增纯函数 1 个（无锁）；无 wire 变；池仍经注册表，guard 白名单不变。
- 实现顺序：与 T1/T2 并行（不同文件）。前置依赖：无。
- 测试与验证：新 `TestDispatchCapEffective`（默认=核数/自适应分支 + 显式可持 + 改值门测即红）+ `TestTurnStarvationAttribution`（工具占满全局时 turn shed 拒因含 `global` 非 `channel turn`）；`test_daemon` C3/C6/C10 零回归。
- 性能要求：建池期一次计算，热路径零增；`server.MultiSession.gate-combo` 阈值零改。
- 兼容性/迁移影响：默认 dispatch workers 若由无界变按核，短帧吞吐上限由无限变核数（收紧为 C6 设计方向；若 core 0 已是按核则零行为变，门测分支即证）。
- 完成标准：双用例绿 + `check-modules` dispatch 单源行（见 D2-T5）+ CONTRACT 行同步。

### D2-T4 注册表显式 lane（D2-G5，P0，主改 `src/code888.tools.registry.pas` + `sched.pas:SchedChannelOf` + `tests/runtime/test_sched.lpr:TestToolTableMapsAllSides`）

- 问题：推断脆弱。根因：注册表未声明 lane。目标形态：注册表显式 lane 单源，推断仅回落未知。
- 整改方案：工具规格加 lane 声明（新字段或纯函数 `ToolSchedChannel(Name)`，以现有 `TToolSpec` 形状为准 additive 在末尾，不改旧字段序）；`SchedChannelOf` 优先查注册表显式值，未知回落现行名例外+SideEffect+class；全表一致门测（注册表全量工具 vs 调度映射零分歧，未知 fail-closed 落 file 并记名）。
- 涉及范围：registry + sched + CONTRACT 双处（runtime §3.8 + tools §6）+ `test_sched`。
- API/架构调整：加法字段/函数 1 个；未知回落语义不变；无 wire 变。
- 实现顺序：与 T1/T2/T3 并行（不同文件）。前置依赖：无。
- 测试与验证：更新 `TestToolTableMapsAllSides` 为双源一致断言 + 未知记名；`test_tools` 零回归。
- G0 落实注记（2026-10-08）：双源一致在对抗评审中被判循环论证，已改为显式声明 truth——`TToolSpec.Lane`（`TToolLane`，`tlInherit` 缺省）+ `DeclarePhase3Lanes`（19 工具）+ `SchedChannelOfSpec`（显式优先）+ 表测试断言声明全量＋翻译一致；未知仍 fail-closed 落 file。旧“双源”表述以此条为准。
- 性能要求：查表 O(1)/小表线性，热路径一次判定，bench `Decide` 阈值零改。
- 兼容性/迁移影响：已映射工具行为零变；新工具缺声明时回落 file（fail-closed 保持）。
- 完成标准：一致门测绿 + 双 CONTRACT 行同步 + guard 映射存在升级为双源一致（见 D2-T5）。

### D2-T5 门禁 + 桥 + 文档收敛（D2-G6+D2-G11+D2-G12+D2-G14 部分，P1，主改 `scripts/check-modules.sh:713-739` + `scripts/check-duplication.sh` + `docs/` 四处 + `src/code888.tools.base.pas` + `src/code888.server.schema.pas:172`）

- 问题：guard 缺位 + 文档漂移 + 登记滞后 + 小重复。根因：多刀人工同步。目标形态：数字全锁 + 旧值零残留 + 桥表完整 + 小重复单源。
- 整改方案：guard 加 `d37const` file8/32、exec4/16、net4/16、media2/8、meta8/48 + `kSchedTurnEnterTimeoutMs 30000` + dispatch 单源（D2-T3 函数名）+ 双源一致（D2-T4）；`check-duplication` 加 dev/null 单源规则（`tools.base` 唯一出处）；文档订正草案 `16/64→16/144` 三行、CONTRACT `六→七通道`、team 计数、bench 双口径注记；bridge §4 + registry 补 `os.procinfo` + `ExecMemMbResolve` 两行；`tools.base` 新增 `IsDevNullName` 纯函数，`flock.PatchFirstPath` 与 `patch.IsDevNull` 同调它；`schema.pas:172` 改引 `JSONRPC_SERVER_BUSY`。
- 涉及范围：上列脚本/文档/3 源文件。API/架构调整：新增纯函数 1 个；无 wire 变；`Leave` 钳制保持（失衡计数见 D2-T8）。
- 实现顺序：T1–T4 后（锁新语义）。前置依赖：D2-T1/T3/T4 落定值。
- 测试与验证：`check-modules`/`check-duplication`/`docs-check` 全绿 + 双负例咬合（改 file/exec 值即红；改 30s 即红）；`grep -rn "16/64" concurrency-scheduling-draft.md` 仅历史行。
- 性能要求：无（门禁 + 纯函数）。
- 兼容性/迁移影响：零行为变；旧端无感知。
- 完成标准：三门绿 + 负例红还原绿 transcripts 留痕 + CONTRACT/草案行同步。

### D2-T6 活帽消费 + wait-ms 进观测（D2-G7+D2-G9，P1，主改 `turn.pas:740-760` + `subagent.pas:1220-1250` + `filelane.pas` + `protocol.types.pas` 审计载荷 + `diag.pas:227`）

- 问题：活帽闲置；等待不可归因。根因：读面与落点分刀。目标形态：调用点用活帽；审计 + diag 含 `waitMs`。
- 整改方案：窄槽 `LExecMaxR/Q` 取 `Gate.RunningCap/QueuedCap`（nil 门守旧常量）；`FileLaneAcquire` 内 `Enter` 切 `EnterTimed`，`waitMs` 进 `sched_shed/sched_peak` 载荷；`DiagSchedLine` 加 `waitMs` 加法字段（缺席旧值记 -1，旧解析按空格分词容忍，CONTRACT 注记）；`SchedPoolSnapshotAll` 保持一屏聚合，不新增轮询。
- 涉及范围：上列 5 文件 + session CONTRACT 载荷形状 + server CONTRACT diag 行 + `test_sched/test_daemon`。
- API/架构调整：审计载荷加法字段 1 个；diag 文行加法字段 1 个；无持久化键变（`meta.json` 仍不加调度键）。
- 实现顺序：T1/T2 后（同文件串行）。前置依赖：D2-T1/T2。
- 测试与验证：新 `TestLiveCapsConsumed`（改门限额后窄槽跟随，无需改常量）+ `TestWaitMsAudited`（零排队 wait=0，排队 wait>0，载荷/diag 双断言）；`test-runtime/test-server` 零回归。
- 性能要求：`EnterTimed` 较 `Enter` 多一次 tick 读，bench 阈值零改。
- 兼容性/迁移影响：diag 行多一字段（ human 文本，机器解析按 `key=` 容忍，CONTRACT 注记）；审计事件加法（回放忽略未知键）。
- 完成标准：双用例绿 + `DiagSnapshot` 含数字行 + `test_session` 回放绿。

### D2-T7 拒绝信封统一前缀（D2-G10+D2-G17，P1，主改 `turn.pas` + `filelane.pas` + `jobs.pas` + `subagent.pas` 拒因构造 + 文档注记）

- 问题：工具拒因难分流；通知/请求未分离。根因：分刀实现。目标形态：统一前缀 + 审计全字段；通知分离文档化。
- 整改方案：拒因前缀统一 `sched shed [code=-32002 retryable=true source=local-d37 channel=<lane> reason=<…>]`（`code/retryable/source` 稳定在前，`channel/reason/running/queued` 在后；`SchedRejectReason/SchedExecAdmitReason` 为构造单源，调用点只调它不拼串）；`tool_result/error` 文面即此串（不增新码）；审计事件载荷全字段（channel/reason/running/queued/peak/waitMs）；通知满仍计数丢弃（现有泵计数复用），文档注记请求具名 vs 通知计数分离，不新建语义。
- 涉及范围：上列 4 文件 + 双 CONTRACT 拒因行 + `test_sched/test_jobs`。
- API/架构调整：拒因文面收敛（前缀稳定，后缀可增）；无 wire 新码；无新 `uses`。
- 实现顺序：T1 后（拒因调用点同文件串行）。前置依赖：D2-T1。
- 测试与验证：新 `TestRefusalPrefixStable`（四通道前缀正则 + 字段全含；改前缀即红）+ 旧拒因用例更新前缀；`test_tools E3` 零回归。
- 性能要求：纯串构造，热路径一次，bench 零改。
- 兼容性/迁移影响：拒因文本变前缀（消费者按 `code=-32002` 解析需容忍前后缀，CONTRACT 注记迁移一行）。
- 完成标准：新用例绿 + 审计载荷字段断言绿 + 双 CONTRACT 行同步。

### D2-T8 门测补齐 + 失衡可观测 + 一屏组合（D2-G13+D2-G14 余 +D2-G15+D2-G16，P1，主改 `tests/` + `sched.pas:Leave` + `daemon.pas` diag 组合 + 文档）

- 问题：六项缺口 + 双释掩盖 + 双表/双行易误读。根因：happy-path 覆盖 + fail-safe 钳制 + 分刀文档。目标形态：缺口清零；失衡可见；一屏可读。
- 整改方案：补 6 用例（nil 门纯检直通、换门旧任务走旧门、同步/异步双路恰一次 `Leave` 配对计数、無路径零锁断言、30s 常量钉死、`sched_peak{channel,peak,running,waitMs}` 全字段）；`Leave` 保持钳制 + 加 `UnbalancedLeave` 全局计数（`Leave` 下溢时递增，`Snapshot` 或新函数可读，diag 可选）；daemon 新增 `DiagSchedDeliveryCombo` 纯组合（sched 行 + delivery 行一屏，复用 `DiagSchedLine/DiagDeliveryLine`，不改 `DiagSnapshot` 签名）；registry/bridge/草案补双表分工 + 一屏组合注记。
- 涉及范围：`test_sched/test_daemon/test_agent` + sched/diag 上列函数 + focused-gate 计数 + 双 CONTRACT。
- API/架构调整：新增计数读面 1 个 + 纯组合函数 1 个；无 wire 变；无锁序变。
- 实现顺序：殿后（依赖 T1–T7 语义冻结）。前置依赖：D2-T1–T7。
- 测试与验证：6 用例绿 + `test-runtime/test-server` 全绿 + focused-gate 计数同步（TC-SCHED 41→47，TC-MS +2）。
- 性能要求：`Leave` 多一次分支，bench 阈值零改。
- 兼容性/迁移影响：零行为变（钳制保持）；diag 组合为新增函数，旧函数逐字节不动。
- 完成标准：6 用例绿 + 失衡计数零（drain 后）+ 一屏组合含双行 + 文档同步。

## D2-4 实施顺序、依赖与并发优化（按依赖×风险×收益，不简单罗列）

- Wave 0（只读冻结，已在本章 D2-0 执行）：基线证据 + 三仓对照 + 缺口清单冻结；可与任何波并行重跑审计刷新。
- Wave 1（三路并行，文件集不交）：D2-T1（turn/filelane/subagent）∥ D2-T3（daemon）∥ D2-T4（registry/sched 映射）。最大并发 3，写窄并发；同仓库重型构建只占 1 槽（`flock -n /tmp/grok-build-slot-*.lock` + `timeout 1200` + 5min 有界排队/30s 心跳）。
- Wave 2（串行，T1 同文件）：D2-T2（filelane 共享 deadline，T1 后串行合入）。
- Wave 3（两路并行）：D2-T6（turn/subagent/filelane 活帽 + 观测，T1/T2 后）∥ D2-T5（guard/桥/文档/base/schema，T1/T3/T4 值冻结后；与 T6 文件不交）。
- Wave 4（串行）：D2-T7（拒因前缀，T1 后；与 T6 同文件处串行，先 T6 后 T7）。
- Wave 5（收尾串行）：D2-T8（门测 + 失衡 + 一屏）→ 文档同步（runtime/server/tools CONTRACT + 草案 + bridge + registry + CHANGELOG 差值行）→ 全量 `make test` 1 次。
- 总 6 波，最大并发度 3，读多写少，同文件串行。core 反哺（如 dispatch 核数面缺 facade）按 AGENTS.md#7 另开 worktree，不在本章波内。

## D2-5 覆盖矩阵（问题→任务→验收，无遗漏）

| 问题 | 任务 | 验收 |
|------|------|------|
| D2-G1 双占位 | D2-T1 | `TestExecSingleSeat` 绿（Running=1） |
| D2-G8 TOCTOU/nil 门 | D2-T1 | 同上 + stub 文档断言 |
| D2-G2 60s | D2-T2 | `TestFileLaneSharedDeadline` 绿（总≤30s） |
| D2-G3 dispatch 无帽 | D2-T3 | `TestDispatchCapEffective` 绿 |
| D2-G4 饥饿 | D2-T3 | `TestTurnStarvationAttribution` 绿 |
| D2-G5 映射脆弱 | D2-T4 | 双源一致门测绿 |
| D2-G6 guard 缺位 | D2-T5 | 三门绿 + 双负例红还原绿 |
| D2-G11 文档漂移 | D2-T5 | 旧值零残留 + docs-check 绿 |
| D2-G12 桥登记 | D2-T5 | bridge/registry 行 + 三门绿 |
| D2-G14 重复/字面 | D2-T5 | 单源规则绿 + 常量引用 |
| D2-G7 活帽闲置 | D2-T6 | `TestLiveCapsConsumed` 绿 |
| D2-G9 wait-ms 断链 | D2-T6 | `TestWaitMsAudited` 绿 |
| D2-G10 信封双轨 | D2-T7 | `TestRefusalPrefixStable` 绿 |
| D2-G17 通知分离 | D2-T7 | 文档注记 + 计数复用 |
| D2-G13 六缺口 | D2-T8 | 6 用例绿 + gate 计数同步 |
| D2-G14 余（失衡掩盖） | D2-T8 | 失衡计数零 |
| D2-G15 双表 | D2-T8 | 分工注记 |
| D2-G16 双行 | D2-T8 | 一屏组合函数绿 |
| D2-O1 超越四件套 | D2-T2/T4/T6/T7 | 四任务验收即超 |

make check-modules && make check-duplication && make docs-check
make test-server
# 缺席态预期（无真 hub / 无第二主机 / 无 QUIC 门面 / 无真链路 / 无租户桶 / 无外部存储）：
# test_rpc 18 + test_transport 13 + test_agent 125 + test_daemon 69 + test_superset 12 + test_http 69 通过 + 6 跳过（含 gated ① Skip），TESTSERVER_EXIT=0
# 在场态（任一重入条件到位）：对应 gated 跑满 DoD 三件；无真 hub 则在场项记 Skip 并写明缺 peer，不虚构绿
make test-session && make test-config
# 全量收尾（收尾环节一次）：make test（聚合绿）+ bench 三口径回归（阈值零改；bench 单次 timeout 300，结果落盘后进程即退出）
```

- 通过条件：每步贴命令 + 通过/失败/跳过三数；失败零容忍；弱负载绿洗视为未验证（pin + 负载窗 + 重跑次数必带）。
- 回滚与卫生：一次性草稿放 `/tmp`；探针放 `probes/`、e2e 放 `e2e/`、单测放 `tests/`、基准放 `benchmarks/`；提交前 `git status` 清单明确；重要变更作者自行 `git commit feat(server): …`；分支删除等待用户确认，不自行 `git worktree remove`。
- 文档同步：实现落哪个模块，对应 CONTRACT 与 focused-gate 同批绿（本章 U-T5 收敛）。

## U6. 三轮审查记录（落盘前已执行，受影响部分已修复；最终只留终版）

- 完整性审查：U-G1–U-G13 + U-O1–U-O2 全对 U-T1–U-T6。初稿遗漏已修复：① gated 审批轮无归属（现归 U-T2 审批一轮）；② CLI 死写无归属（现归 U-T3）；③ 测试缝隔离无归属（现归 U-T4）；④ pin stale 无归属（现归 U-T5）；⑤ 三仓 priority/带内刷新无归属（现归 U-T6）；⑥ U-O1 转发键接通分散（现收敛 U-T1/U-T2/U-T5 三处同验收）。
- 一致性审查：初稿 U-T1 另起写线程（与 core 无锁结论冲突）→ 改同线程半双工/看守节拍，待 W0b 复核行数；初稿 U-T2 在场硬断言 wall-clock 单点值（与 R-T2 教训冲突）→ 改轮询预算 + 区间断言；初稿 U-T3 改单元名（与一次一模块 + 最小增冲突）→ 改别名注释冻结；初稿 U-T4 新建 Ring 单元（与高复用但不过度封装冲突）→ 改二选一落盘（泛化或保留冻结）；初稿 U-T5 改 pin 值（与本章不动 pin 冲突）→ 改只跟进 rev/date 行不改值语义；初稿 U-T6 全量吸收（与范围冻结冲突）→ 改只落三项余下列后继。
- 可执行性审查：每刀修改对象到文件/函数级；验证命令均为现存 `Makefile/scripts` 目标；完成标准均为可断言谓词（Skip 语义 + 零加时 + 快照钉住）；U-T1 热路径成本有复杂度上限书面；U-T2 时序容差显式（900ms 下界 + SLOW 放宽沿用）；U-T4 四组二选一無悬空（每组必有落盘结论）。
- 并发优化：Wave 1 双并行（文件集不交：纯文件集 vs 文档集）；Wave 2–4 全串行（单文件串行合批；同仓库重型构建 1 槽）。总写并发 ≤2，读多写少。主仓直写需确认；本章 core 零改不开 worktree。

## 附录 U-A 三仓锚点（引用不搬运）

- codex：`codex-rs/app-server-transport/.../remote_control/websocket.rs`（PING/DISCONNECT/backoff/cursor/有界缓冲）+ `.../enroll.rs`（pairing/bearer/`expires_at`）+ `codex-rs/tcp-tunnel/src/lib.rs`（MASQUE 窄域代理，非 app 默认路径，拒直引）。
- grok-build：`crates/common/xai-computer-hub-sdk/.../server.rs + connection.rs`（池复用/逐会话重放/settle/全抖动/priority/无帧判死/分层 cap/单源 shed/带内刷新）+ `crates/codegen/xai-grok-workspace/.../hub.rs`（双向）+ `crates/codegen/xai-grok-shell/.../agent/relay.rs`（KEEPALIVE/READ_LIVENESS/backoff/接受才复位）+ `.../remote/sync.rs`（有界 pending）+ `xai-tool-protocol/fixtures/bot_relay/README.md`（`seq` 非 dedupe 键）。
- opencode：`packages/opencode/src/sync/README.md` + `src/server/routes/instance/httpapi/groups/sync.ts`（单写者 + `seq` 全序，无 hub，明确 N/A）+ `packages/core/src/event.ts`（有界 dropping 可借，无界路径为反例拒）。
- 本仓冻结：`docs/plans/codeServer888.md` §5/§13 + `docs/server/CONTRACT.md` §9.4 + `docs/nextpas-core-bridge.md` §4–§4.2 + `docs/reference-codebases.md` 三仓行。

## 附录 U-B 不确定项（明确标记，非事实）

- `test_http` 缺席态三数（69/0/6）为实读注册 + 文档声称，未在本轮重跑，实测以 `make test-server` 为准。
- 24 vs 25、44→45 差 1、peer 60/59 三处疑笔误，待 U-T5 判后对齐，本章不预断。
- core HEAD（`382a245b38`）超前 pin（`90906875df`），行号以符号名为键，pin 重对时以符号名复核。
- 真公网 WSS 下 `Abort` 唤醒语义与桩一致性 `[未验证]`，待真 hub 重入时复验。
- opencode 服务端隐藏租户桶形态 `[未验证]`，本章按三仓零命中 + 本仓自创超越项处理。
- 全量 `make test` 与 bench 三口径本轮 `[未重跑]`（开工 load 35，重型构建按槽位纪律延后）。

本章为 M14-L5-① 最终版本，无其他已知遗漏、冲突或无法执行项，可直接按波执行。
## D2-6 最终验收流程（严格可执行，先落盘再下一层）

```sh
git status --porcelain && git log --oneline -5 && git worktree list
cat NEXTPAS_CORE.pin
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make check-modules
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make check-duplication
make docs-check
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make test-runtime
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make test-server
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make test-session
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make bench-check
git status --short && git worktree list
```

记录每步通过/失败/跳过三数；任一步红即停并回写 D2-3 对应行；全绿后同步 `ROADMAP §8` 与本章状态，作者显式授权后 `feat(runtime): … / feat(server): …` 分模块提交。worktree/分支删除等待用户确认，不自行 `remove`。

## D2-7 三轮审查记录（本版已修复，只留终版） + 并发优化

- 完整性审查：D2-G1..G17 + D2-O1 共 18 项逐行对 D2-T1..T8（T1 覆 G1+G8、T2 覆 G2、T3 覆 G3+G4、T4 覆 G5、T5 覆 G6+G11+G12+G14 部分、T6 覆 G7+G9、T7 覆 G10+G17、T8 覆 G13+G14 余+G15+G16），无遗漏；初稿遗漏已修复：① T3 缺饥饿检出（现补归因门测，不改序）；② T5 缺 30s 锁（现补常量）；③ T6 缺 nil 门守旧分支（现守旧文档化）；④ T8 缺失衡计数（现加只读计数，不抛）。
- 一致性审查：T1 单占位与 E3 双门一致（file 仍双门，exec 由双占变单占 + 预算检）；T2 共享 deadline 与取消可打断一致（余量零即时拒，无负等待）；T3 dispatch 帽与 C6 分离方向一致（联动帽不合并池）；T4 显式 lane 与 fail-closed 一致（未知仍落 file）；T6 加法字段与回放兼容一致（未知键忽略）；T7 前缀稳定与旧解析容忍一致（`key=` 容忍注记）。无过度设计（优先级队列/租户桶/OT 合并书面拒，不建任务）；锁序无新交叉（门仍叶锁，落轨经调用方 `AppendEvent`）。
- 可执行性审查：每任务修改对象到文件/函数/行级；验证命令均为现存 Makefile 目标；完成标准均为可断言谓词；无无法验收项（dispatch 0 语义分支门测锁定，core 缺面只记候选不开 worktree；池复用不断言，只观测）。
- 并发优化：Wave 1 三并行（文件集不交）；Wave 2 同文件串行（T1→T2）；Wave 3 两并行（T6 vs T5 文件不交）；Wave 4–5 串行收尾。总并发 ≤3，同仓库重型构建只占 1 槽，读多写少。

## 附录 D2-A 不确定项（标 `[未验证]`，不得当事实）

- [已落实 2026-10-08] `ThreadPool(0)` 自适应语义：已读 core 真源（`nextpas.core.thread.pool.pas` 构造分支，0→`platform_cpu_count`，有界非无界）；G0-3 以 `DispatchPoolAutoWorkers`/`DispatchPoolCapSnapshot` 只读复用 + 建真池断言收口。
- [已落实 2026-10-08] `TToolSpec` lane 字段：已加 `Lane: TToolLane`（末尾 additive，零初始化即 `tlInherit`），G0-2 以显式声明收口。
- `TToolResult` 是否有结构化 data 位未冻结，D2-T7 以不增新码为界，只收敛前缀文本。
- bench 双口径（`bench_turn` 头注 vs CONTRACT C8.1）以实测 `PoolStarted` 为准，不预设常量，D2-T5 只做注记同步，不改阈值。

---
# core QUIC-UDP出站dial门面与H3按需启用 Plan（Q-DIAL · 2026-10-13 · 现行单源）

> 关系声明（一事一主源）：本章是当前目标“3. core QUIC-UDP出站dial门面与H3按需启用（core-http反哺）”的现行单源，执行只认本章。前任 M14-L5-③ V-series 章（2026-10-08，V0–V5）转为历史基线：其中 docs-only 部分（pin hygiene/见证/参数表/bench 规格/线程备忘）结论继续有效，实现部分凡与 P0-2 出站移交冲突者以本章裁决为准。M14-L5-⑤ F-series、M14-L4 B 章保持不动。历史以 `git log -- docs/remediation.md` 为准。
> 目标：core 侧以 QUIC-UDP dial 新 facade 到达为交付，code888 侧以 H3 按需启用（默认关，opt-in 五关）为交付；缺席下默认路径只有 WSS/TCP + fail-closed 启动拒（退出码 3）零行为变。
> 裁决（Q-G8）：QUIC 拨号持有归 `codelink888`，code888 留参照 + 统计键 + 门；未裁决前 V 章旧分流不动工，到达刀分支须先按本句施工。
> 锚点：`docs/nextpas-core-bridge.md` §4.1/§4.2；`docs/module-registry.md` server/provider 行；`docs/server/CONTRACT.md` §9.4；`docs/config/CONTRACT.md` §19；`docs/plans/codeServer888.md` §5/§13.1③；`docs/plans/ROADMAP.md` §1.3-M14/§4；`docs/plans/core-http-gap.md` §4/H3 行；`docs/reference-codebases.md` 方法论；`NEXTPAS_CORE.pin`（现行 `rev=32e86faaf663c058af397db0be350c2b1d7de655 date=2026-10-10`）；见证 `docs/plans/verify/codeserver888-l5-quic-witness-*.log`。
> 范围冻结（一次主攻一个模块，先读 CONTRACT 再实现再门测绿）：本章分三刀顺序执行——刀 C（core 新 facade，经 AGENTS.md#7 新 worktree，在 core 内完成 + 自测 → 合流 → 清理）→ 刀 S（code888 server 消费，`tests/server` 绿）→ 刀 P（code888 provider/fetch 消费，`tests/provider` + `tests/tools` 绿）。越界禁区（另刀，只留重入判据）：跨主机组网、真 hub 双端载荷转发、租户桶、审计 DB、滑动窗口/衰减/持久化计数、`runtime/session/tui/cli` 业务、bench 阈值新门。
> 纪律：底层只 `nextpas.core.*` facade，禁 FPC RTL 直用；禁 `http.impl.*`/`http.ext.*` 直链（唯一例外 `http.impl.h1.client` 仅 provider 装配）；禁 QUIC-UDP 直连（到达前）；关键设计写借鉴/拒绝/理由，实现不 `uses` 对照仓；本章 docs 先行，core 实现刀不开主仓 worktree，只开 core 侧新 worktree。

## Q0. 基线事实（2026-10-13 只读证据，不猜）

- code888 出站三口收敛：LLM 经 `THttpLLMTransport → IHttpTransport`（`src/code888.provider.http.pas:27-42,1358-1415`），工厂 `DefaultLLMTransport = THttpLLMTransport.Create(NewH1ClientTransport(Opts))`（`src/code888.provider.assemble.pas:150-157`，`Timeout=30000/ConnectTimeout=10000`）；fetch 经 `NewHttpClient.WithTimeout + HttpGetString`（`src/code888.tools.fetch.pas:136-197`）；relay 出站经 `ConnectWebSocket`（`src/code888.server.relay.link.pas:810` 产品 + `src/code888.server.relay.dial.pas:163` 回环门测）；LAN 经 `TcpConnect`（`src/code888.server.tcprpc.pas:118`）。全仓 `ConnectWebSocket` 仅两处，`UdpDial/QuicDial/WebTransport/http3` 在 `src/` 零消费调用（grep `QUIC|UdpDial|WebTransport|http3` 在 src 仅 `config.pas:322` 枚举 + `relay.stats.pas:9` 键 + `link.pas:12` 禁注 + `cli.support.pas:286` 枚举）。
- core 可消费口径门面未到达：公共 `nextpas.core.http.pas:639-649,1681-1702` 仅 `ConnectWebSocket/UpgradeWebSocket`，零 `quic/h3/UdpDial/WebTransport`；`net.quic.*` 为协议栈零件（`conn/session/stream/tls/protect/frame/params/flow/congestion`，`conn.pas` 头注 Q4 1-RTT 闭环 + 明确不做 0-RTT/KeyUpdate/迁移，单线程 + UDP 底座由调用方驱动）；`http.impl.h3.pas:1-12` 纯转出 + 冻结实验回环 TCP framing；`h3.client.pas:1-16` S3 TCP 回环（QPACK/varint/S2 防御界/超时取消经 net.cancel，`QUIC-UDP dial via S1/S2 pending`）；`h3.tls.pas` 仅 server 侧 ALPN `h3` 拒空协商 + TCP 产品路径；`H3ClientTransportOptions = Timeout/ConnectTimeout/MaxPoolSize/IdleTTL` 已有但 dial 为 TCP。`NewH3ClientTransport` 在 core 内注册表 + 自有门测可达（`impl.registry.pas:180` + `test_http_h3.lpr:307,333`），code888 零消费。
- UDP 底座已就绪：`nextpas.core.net.udp.pas`（`NetUdpBind + IUdpSocket SendTo/RecvFrom + IUdpMulticast`）+ `net.async.udp` + `dns.transport.udp` + `socks5.udp`；`net.async.dial.pas` 有 TCP Happy Eyeballs 形态（`AsyncTcpDial/DialAddrs/DialWithDnsFeed + TDialPolicy/TDialOptions`），UDP/QUIC 侧无对等 dial facade。以 code888 可消费口径计 QUIC-UDP 出站 dial 门面未到达。
- TLS/代理面 core 有形 code888 零消费：`http.client.pas:80,82` `WithProxyUrl/WithTLSContext` 已 deprecated（改用 `WithTransportProxy/WithTransportTLSContext rebuild`），code888 侧零 `WithTLS*/WithProxy*` 出站装配；`quic.conn.pas` 证书恒验 + 无配置 fail-closed + `InsecureSkipVerify/CertVerifyHook` 钩子；extra-CA（`BUNDLE > SSL_CERT_FILE`、空值禁用、cap、warn-and-skip、进程一次加载）code888 无键无消费。
- 会话常量已部分就位：`quic.session.pas:36-45`（`ALPN=h3/Idle=30000/Tick=50/Connect=10000/MaxStreams=100/SendCap=262144/DgramCap=32`）+ `quic.conn.pas`（`Initial≥1200/ACK≤32/乱序≤16/重发 200ms/握手 10000/空闲 30000`）；code888 侧 `hub.transport=quic` 仅解析 + 统计键 + 启动拒 exit 3（`config.pas:312-340` + `relay.link.pas:44-48,725,234` + `cli.serverops.pas:90-99`），`Transport` 仅统计/审计键用，拨号恒 WSS。
- P0-2 持主体已移交：`relay.link/dial` 头注 REFERENCE-ONLY（出站 WSS 持有归 `codelink888`，daemon 不再启动），`module-registry.md` server 行 + `bridge.md:223-226` + `server/CONTRACT.md:359,367` 同述 inbound only + 禁出站 client + 禁 QUIC-UDP 直连；`r3-hub-relay-plan.md:77` 门退役要求 `RelayTransportGate/QuicFacadeAvailable/RelayTransportEffective` 整段删除，生效归 `HubTransportEffective` 单源。本章到达刀分支须先裁决持有主体，未裁决不得按 V 章旧“link 分流”施工。
- pin 现行：`NEXTPAS_CORE.pin: rev=32e86faaf663c058af397db0be350c2b1d7de655 date=2026-10-10`；bridge §4.2 模板举例仍 `6deec8ca/2026-10-08` 滞后两拍；core HEAD 已漂至 `2c671231fc` 系（只读 `git log`，以 pin 实测为准）。
- 三仓实证（只读源码，不抄 API）：codex `tcp-tunnel`（`h3+h3-quinn+quinn 0.11`，H3 关进独立 helper，主面不用）+ `dialer.rs:234-324` Happy Eyeballs（`HAPPY_EYEBALLS_DELAY=250ms`，v4/v6 交错 + `FuturesUnordered` 首胜）+ `outbound_proxy.rs` 三态（`TransportDefault/Direct/Proxy`，系统→env→direct，成功 60s/不可用 5s/256 条，Debug 脱敏）+ TLS 窄降级（仅协议版本协商失败记一次 rustls 重试，按 origin+route 记忆 ≤16，证书类永不降级）；grok `xai-grok-http`（`OnceLock` 四套共享 client + connect/poolIdle/keepalive/tcpKeepalive 四件套 + 池逃逸 final fresh + `TransportFailure` 五态 + OS code 穿透 + extra-CA 叠加）+ `egress-proxy` 顺序拨为反例拒；opencode `llm/route` 四轴（Protocol/Endpoint/Auth/Framing）+ `Retry-After` honor + 全链脱敏，实现直调全局 fetch 无 dial/池/代理集成为反例拒。
- 门禁现行：`scripts/check-modules.sh:299-313` 已收紧（`h1.client` 仅 provider 例外，余 `impl/ext` 一律红，`http*` 仅六单元放行）；`make test` 聚合 `check-modules + check-duplication + docs-check`；`test_http` 83 注册（=77+6：2026-10-08 时点值，现行 92 见 `docs/server/tests/focused-gate.md`口径注记；V-T2/V-T3 +2 纯面/矩阵已合流表述，实测以 `make test-server` 为准）。

## Q1. 问题—根因—目标总表（全部有行级证据，每行必有任务与验收）

| ID | 问题（证据） | 根因 | 目标形态 | 任务→验收 |
|----|--------------|------|----------|------------|
| Q-G1 | QUIC-UDP 出站 dial 可消费门面缺席：公共 `http.pas` 零 quic/h3/UdpDial/WebTransport（core `http.pas:639-649,1681-1702` 实测）；`net.quic.*` 为零件 + 调用方驱动（`conn.pas` 注“UDP 底座由调用方驱动”），无 `UdpDial/QuicDial` 公共缝 | 协议栈零件先行，dial 装配（UDP bind + eyeballs + 握手预算 + 会话泵）未收敛为 facade | core 新增出站 QUIC-UDP dial facade（名以 core worktree 落定为准，不预设单元名）：`Dial(Host,Port,Opts) → Session/Stream`，含按 family 选 bind（`0.0.0.0:0`/`[::]:0`，借 codex 语义）+ 交错 eyeballs + stagger 可配（缺省 250ms，借 codex）+ 握手超时上界 + ALPN `h3` + 证书必校验 + 0-RTT 关 | Q-T1→Q-A1 |
| Q-G2 | H3 按需启用无开关：`NewH3ClientTransport` 可达但 dial 为 TCP 回环（`h3.client.pas` 头注），code888 零消费；无 `H3Enabled` 缺省关 + 五关（exact origin allowlist/另给 target/非零端口/ALPN 协商/凭证经 stdin/回环 listener）形态 | H3 先以回环 framing 占位，未立 opt-in 门 | H3 按需启用冻结为默认关 opt-in：五关逐字可断言（借 codex `tcp-tunnel` 语义不抄 API）+ 重连 jitter 1s→15s + draining 重连 + 旧流永不重放 + 离线 accept 即关 + `diagnostics_json` 凭证安全 | Q-T1→Q-A1 |
| Q-G3 | code888 出站 dial 三缝分裂：`DefaultLLMTransport(H1)`（`assemble.pas:150-157`）vs `TCoreHttpFetchTransport(NewHttpClient)`（`fetch.pas:173`）vs `RelayLinkDialOnce(ConnectWebSocket)`（`link.pas:810`）+ `TcpConnect`（`tcprpc.pas:118`），超时常量四处（LLM 30s/600s、H1 30s/10s、Fetch 30s/120s、TCP 15s、idle 120s、头等 5s） | 各域先行单源，未到 bridge §4.1“≥2 处重复即抽工厂”触发线即收敛 | 出站 dial 装配收敛为一处（`Dial(URL,Headers,Cancel,TimeoutMs,TransportKey)` 语义，`TransportKey=wss/tcp/quic`，`quic` 未到保持 `Gate(False)→exit 3` 不静默回落；超时/代理/默认头/脱敏/Cancel 绑定同处；`RelayTransportGate + HubTransportEffective` 纯面复用） | Q-T2→Q-A2 |
| Q-G4 | 代理面零消费：`src/` 零 `WithProxy*` 调用，core `WithProxyUrl` 已 deprecated 指 `WithTransportProxy`，code888 无 env/配置键透传；三仓中 codex 三态 + 系统→env→direct + 逐跳重解析 + 有界路由缓存（≤16/成功 60s/不可用 5s）为最硬 | 代理需求后置，deprecated 迁移未跟进 | 代理收敛为 `TransportDefault/Direct/Proxy(redacted)` 三态 + 系统→env→direct + `ws/wss` 映射 + 逐跳重决 + 有界缓存；`WithTransportProxy` 为唯一正路，`WithProxyUrl` 调用零新增 | Q-T3→Q-A3 |
| Q-G5 | TLS 面零消费 + 降级语义缺：`src/` 零 `WithTLS*` 装配；core 侧恒验 + fail-closed + 钩子已有，但 code888 无 ALPN/`h3`/roots 叠加（系统 + Mozilla + `CODE888_EXTRA_CA_BUNDLE > SSL_CERT_FILE`，空值禁用、1MB cap、坏包 warn-and-skip、进程一次加载）+ 窄降级（仅协议版本 alert 才一次，证书类永不降级，按 origin+route 记忆 ≤16） | TLS 依赖 H1 默认，未立显式装配与降级纪律 | TLS 显式装配单源 + roots 叠加语义 + 窄降级纪律（三仓借 grok + codex 语义）；自签/过期恒不降级由门测反例钉住 | Q-T3→Q-A3 |
| Q-G6 | 连接复用/保活未调参：code888 有意 defer（B 分支，走 `http.pool` 禁新消费者），`H3ClientTransportOptions(MaxPoolSize/IdleTTL)` + 会话 `Idle=30000` 有值无消费；grok 四件套（connect/poolIdle/keepalive/tcpKeepalive）+ 池逃逸（前 N-1 用池，最后一次 fresh）未吸收 | 无可测对象前不造空门正确，但缺可执行规格 | 复用冻结为按路由复用（上限 16）+ 共享 client 四件套 + 最终次池逃逸；QUIC `Idle=30s/KeepAlive=10s`（借 codex `transport.max_idle_timeout/keep_alive_interval` 语义）为到达刀判据 | Q-T4→Q-A4 |
| Q-G7 | 失败分类不足：`EHttpError/THttpErrorKind` + `TLLMErrorCode(7)` + `TGatewayVerdict(4)` + relay 三分 verdict + JSON-RPC 码四跳接力，缺 `TransportFailure{Unreachable,CertificateUntrusted,CertificateInvalid,Interrupted,Permanent}` + `UnknownIssuer` 单列 + OS code 穿透（借 grok 语义） | 各层先行码表，未立出站诊断单源 | 出站诊断收敛为五态 + 单列 + 穿透；日志不再只有 `request failed` | Q-T4→Q-A4 |
| Q-G8 | 出站持有主体冲突：P0-2 移交要求 `RelayTransportGate` 等整段删除（`r3-hub-relay-plan.md:77`），V 章到达刀仍写 link 分流 + `Gate(quic,True)`；未裁决即施工必违反七接缝 | 两刀时点不同，判据未同页 | 本章首节冻结裁决：QUIC 拨号持有归 `codelink888`（code888 留参照 + 统计键 + 门），或收回 server；未裁决前 V 章旧分流不动工 | Q-T5→Q-A5 |
| Q-G9 | pin/指针 stale：bridge §4.2 举例 `6deec8ca/2026-10-08` 滞后现行 `32e86faa/2026-10-10`；§13.1a ③缺 pin 三列；witness 头注旧 pin；V 章 `90906875` 已过期 | pin 跟进后模板与头注手工填，未与 pin 单源联动 | 模板举例与现行 pin 同步 + “举例非门限，到达刀三要素重填” + §13.1a 补 pin 三列（待落定）+ 旧 witness 标 superseded | Q-T5→Q-A5 |
| Q-G10 | 首帧/握手预算无码锚：`kRelayFirstFrameBudgetMs=1000` 按 WSS 调优，QUIC 握手上界 core 缺省 10000（`conn/session` 常量）/codex MASQUE 5s；参数只在 §13.1③文档 | 文档-only 未给码锚 | 参数冻结为到达刀判据：QUIC 首帧/握手取严 5s（借 codex），现行 1000ms 保持 WSS 零变；ALPN/UDP443/TLS1.3/0-RTT/头/isReplay 同页 | Q-T6→Q-A6 |
| Q-G11 | QUIC 多流线程模型未评估：link 单线程半双工（W0b：无并发 R/W 锁/读超时/Pong 可见），QUIC 按多流设计，需流 demux vs 单流直换判据 | WSS 单流假设未声明 QUIC 分流判据 | 到达刀备忘：暴露流接口即 demux，否则单流直换；另起写线程需 core 并发写面先行；本轮零实现 | Q-T6→Q-A6 |
| Q-G12 | 通道/码表/文面膨胀：异常 vs delta(`sdkError`) vs 返回码（`OpenSSE Bool + QI ISSERetryHint/ISSEErrorAware/ISSECancel`）vs 会话事件四通道；`Http*Text` 五组叶常量 +10 函数；`TLegacyProviderOptsAdapter/WrapLegacy + BridgeLLMProvider/ChainToLLMProvider` 双桥并存；三层超时/三层重试叠加（缺省流式 9 尝试） | 过渡期封装债 + 测试钉住成本转嫁为 API 表面 | 本轮不扩表面：新 facade 只加 dial/H3 两缝；旧桥标 `REMOVAL_IN` 到期即删；预算乘积由门测钉住不新增重试层 | Q-T2→Q-A2 |
| Q-G13 | 验收位分散：V 章 V4 八步 + focused-gate 计数（42 规范 vs 83 实现）+ ROADMAP ③行指针未给 2 跳指引；bench-quic 仅规格无二进制（正确）但缺负载窗/重跑/指标口径 | 口径说明分散 | focused-gate 补计数同步句 + 本章 Q4 为唯一验收口；bench 规格（8streams×16384B + 3 次重跑 + 握手/续传/退避三指标 + 落盘 + 不设阈值，L4 阈值零改） | Q-T7→Q-A7 |
| Q-O1 | 超越机会：缺省零出站 + 常驻可数（64 键 + 256 环 + 等式）+ QUIC 只见证不谎绿 + 纯面单源可门测 + fail-closed opt-in，四家无同形 | 保守即正确 | 本章以具名指针 + 可执行 harness + 五关 opt-in + 池逃逸 + 窄降级 + extra-CA 收敛即超越，不冒进真桶/真双端 | Q-T1..Q-T7→Q-A1..Q-A7 |

借鉴/拒绝（结合 Pascal + 单机唯一引擎 + 薄 hub + core 唯一底座，不照抄异语言公开 API）：借 codex H3 隔离 helper + eyeballs 交错 + stagger 250ms 可配 + 按 family 选 bind + 代理三态 + 系统→env→direct + 逐跳重解析 + 有界缓存 + TLS 窄降级 + 握手 5s 取严 + bearer 经头不进 URL + jitter 1s→15s + 旧流不重放；借 grok 共享 client 四件套 + 池逃逸 + 五态失败分类 + OS code 穿透 + extra-CA 叠加；借 opencode 路由四轴 + `Retry-After` honor + 全链脱敏。拒 codex 主面直依 `h3/quinn`（code888 公开 API 禁暴露供应商类型，QUIC 只活在 core 新 facade 后）+ MASQUE 直引（窄域代理非 app 传输）；拒 grok 顺序拨（多地址尾延迟差）+ exact-origin 本地 CONNECT 当通用出站（背 `Decider/Clock/凭证注册` 重依赖，只借 Resolver/Connector 分离 + 预算表）；拒 opencode 直调全局 fetch 黑盒（旗舰运行时出站须为可测 facade）。



## Q2. 整改任务（问题→方案→验收一一对应）

### Q-T1 core QUIC-UDP dial facade + H3 按需启用（Q-G1/Q-G2/Q-O1，P0，core worktree）
- 问题：可消费 dial 门面缺席；H3 无 opt-in 开关。
- 根因：零件先行，装配未收敛为 facade；回环占位未立门。
- 目标形态：core 新 facade 到达（名以 core worktree 落定为准）：`Dial(Host,Port,Opts) → Session/Stream` 含 UDP bind 按 family（`0.0.0.0:0`/`[::]:0`）+ 交错 eyeballs + stagger 缺省 250ms 可配 + 握手超时上界（缺省取严 5s，core 现行 10s 收敛为 5s）+ ALPN `h3` + 证书必校验 + 0-RTT 关 + bearer/tenant 头同 WSS；H3 默认关，五关可断言 + jitter 1s→15s + draining 重连 + 旧流不重放 + 离线 accept 即关 + `diagnostics_json` 脱敏。
- 方案：按 AGENTS.md#7 开 core 新 worktree → 读 `core/AGENTS.md + core/docs/design-conventions.md` → 在里面完成 + 自测 → 对方工作树干净才合回 core main → 清理 worktree。复用 `net.udp(IUdpSocket)` + `net.async.dial(TDialPolicy)` 对等形态 + `net.quic.conn/session` + `http.impl.h3.client`（TCP dial 换 QUIC-UDP dial，framing/QPACK/防御界保持）。
- 范围：core 内新 facade + `test_http_h3` 扩展 + core CONTRACT；code888 本刀零改（只冻规格）。
- API/架构调整：core 新增 facade 1 缝 + H3 开关 1 组；code888 `check-modules` 到达刀才新增确切落定名，本轮不放行新 `uses`。
- 实现顺序：Wave0 首刀（前置一切消费）。
- 前置依赖：Q0 证据（已齐）；core worktree 干净。
- 测试与验证：core 侧 dial 交错单测（对标 codex `dialer_tests`）+ H3 MASQUE 回环（自签 h3 ALPN + 重连不重放，对标 `lib_tests`）+ 自签/过期恒不降级反例 + 毒池后 final fresh 成功；code888 侧本刀只验规格冻结。
- 性能要求：握手超时 5s 上界；`Idle=30s/KeepAlive=10s`；bench 规格见 Q-T7（本刀不设阈值）。
- 兼容性/迁移影响：加性 facade；旧 H1/WSS 路径零变；缺席下 code888 保持 `Gate(False)→exit 3`。
- 完成标准 Q-A1：core facade 落定名 + pin 三要素（40 位 rev + date + core 门测名）+ code888 `TestReentryQuicFacade` 在场绿。

### Q-T2 出站 dial 装配单源（Q-G3/Q-G12，P1，provider/fetch/server）
- 问题：三缝分裂 + 通道膨胀 + 预算乘积。
- 根因：各域先行单源，未到抽工厂触发线。
- 目标形态：`Dial(URL,Headers,Cancel,TimeoutMs,TransportKey)` 语义单源（`TransportKey=wss/tcp/quic`，`quic` 未到保持拒不回落；超时/代理/默认头/脱敏/Cancel 同处；`RelayTransportGate + HubTransportEffective` 纯面复用）；新 facade 只加 dial/H3 两缝；旧桥到期即删；不新增重试层。
- 方案：`provider.assemble.DefaultLLMTransport` + `tools.fetch.TCoreHttpFetchTransport` + `relay.link.RelayLinkDialOnce` 三调用点改调同一装配（先裁决 Q-G8 持有主体；若归 codelink，code888 只留参照 + 键 + 门，不分流）。
- 范围：`src/code888.provider.assemble.pas + src/code888.tools.fetch.pas + src/code888.server.relay.link.pas`（头注/装配段）+ `tests/provider + tests/tools + tests/server` 对应段；不改 `runtime/session/tui/cli` 业务。
- API/架构调整：新增装配函数 1 个（无 IO 无锁，`Trim` 经既有 `core.text.conv`）；registry/bridge 同步登记。
- 实现顺序：Wave1（Q-T1 落定名冻结后）。
- 前置依赖：Q-T1 落定名 + Q-G8 裁决。
- 测试与验证：三缝同配断言（超时/头/Cancel 同值）+ `TestReentryQuicFacade` + 预算乘积钉住（缺省流式 9 尝试不变）；`check-modules` 绿。
- 性能要求：装配 O(1)；门测 p99<1ms 量级。
- 兼容性/迁移影响：加性收敛；旧行为零变（`quic` 未到仍 exit 3）。
- 完成标准 Q-A2：三调用点同源 + 门测绿 + 白名单同步。

### Q-T3 代理 + TLS 显式装配（Q-G4/Q-G5，P1，装配层）
- 问题：代理/TLS 零消费 + deprecated 未迁移 + 降级无纪律。
- 根因：依赖默认 + 需求后置。
- 目标形态：代理三态 + 系统→env→direct + `ws/wss` 映射 + 逐跳重决 + 有界缓存（≤16/成功 60s/不可用 5s，Debug 脱敏）；`WithTransportProxy/TLSContext` 唯一正路，`WithProxyUrl` 零新增；roots 叠加 + 窄降级纪律。
- 方案：装配层加 `ProxyOpts/TLSOpts`（env `CODE888_EXTRA_CA_BUNDLE > SSL_CERT_FILE` + `*_proxy/no_proxy` 透传）+ 门测矩阵（system/env/direct/ws 映射/脱敏 + 自签/过期不降级反例）。
- 范围：装配单元 + `tests/provider` 代理/TLS 段 + config CONTRACT 键行；不改 wire。
- API/架构调整：加性 opts；无新 Get/Post。
- 实现顺序：Wave1（与 Q-T2 同波不同文件可并行）。
- 前置依赖：Q-T2 装配单源名。
- 测试与验证：代理矩阵 + TLS 反例 + 脱敏断言绿；`check-duplication` 新规则绿。
- 性能要求：缓存 O(1)；进程一次加载。
- 兼容性/迁移影响：缺省 `TransportDefault` 行为零变。
- 完成标准 Q-A3：矩阵绿 + 零新增 deprecated 调用（`grep WithProxyUrl src/` 零新增）。

### Q-T4 复用 + 诊断收敛（Q-G6/Q-G7，P2，装配 + 可观测）
- 问题：复用未调参 + 诊断只有 `request failed`。
- 根因：有意 defer + 各层码表先行。
- 目标形态：按路由复用（上限 16）+ 共享 client 四件套 + 最终次池逃逸；诊断五态 + `UnknownIssuer` 单列 + OS code 穿透。
- 方案：`H3ClientTransportOptions(MaxPoolSize/IdleTTL)` 消费 + `FeederLive/Peak + SSEBridgeLiveCount + RelayStats/Audit` 复用（加 `transport=quic` 键，不另建表）。
- 范围：装配 + 可观测行 + `tests/` 对应段；不改阈值。
- API/架构调整：无形状变；复用键加法。
- 实现顺序：Wave2（Q-T2/Q-T3 之后）。
- 前置依赖：Q-T2 单源。
- 测试与验证：池逃逸（毒池后 final fresh 成功）+ 五态分类断言绿；`bench-check` 沿用基线。
- 性能要求：本轮不对 quic 设吞吐数字门（基线落盘后下轮再定）。
- 兼容性/迁移影响：零。
- 完成标准 Q-A4：逃逸 + 分类绿 + 阈值零改。

### Q-T5 主体裁决 + pin hygiene（Q-G8/Q-G9，P0，docs-only 先行）
- 问题：持有冲突 + pin/指针 stale。
- 根因：两刀时点不同；手工填 pin。
- 目标形态：本章首节书面裁决（QUIC 持有归 `codelink888` 或收回 server，未裁决不动工）+ 模板举例与现行 pin 同步（`rev=32e86faa… date=2026-10-10`，注举例非门限）+ §13.1a 补 pin 三列（待落定）+ 旧 witness 标 superseded。
- 方案：改 4 份文档（bridge §4.2 举例行 + codeServer888 §13.1a ③行 + ROADMAP ③行指针 + verify 旧 log 注记），零 src/零 pin 值改。
- 范围：上列 4 文件。
- API/架构调整：无。
- 实现顺序：Wave0 docs-only，可 3 并行（与 Q-T1 同波，文件不交）。
- 前置依赖：Q0 证据。
- 测试与验证：`make docs-check` 绿；`grep -n "32e86faa" docs/nextpas-core-bridge.md` 命中；`grep -n "superseded" docs/plans/verify/codeserver888-l5-quic-witness-20261003.log` 命中。
- 性能要求：无。
- 兼容性/迁移影响：零。
- 完成标准 Q-A5：裁决句 + 3 断言绿。

### Q-T6 参数 + 线程备忘冻结（Q-G10/Q-G11，P1，docs-only）
- 问题：预算无码锚 + 多流模型未评估。
- 根因：文档-only + 单流假设。
- 目标形态：QUIC 首帧/握手取严 5s（现行 1000ms 保持 WSS 零变）+ ALPN/UDP443/TLS1.3/0-RTT/头/isReplay 同页 + demux 二选一判据（暴露流接口即 demux，否则单流直换；另起写线程需 core 并发写面先行）。
- 方案：3 文档行（codeServer888 DoD + server CONTRACT + bridge §4.2 尾）；零 src 变。
- 范围：上列 3 文件。
- API/架构调整：无；明确本轮不抽象（YAGNI）。
- 实现顺序：Wave0 docs-only，可与 Q-T5 并行。
- 前置依赖：Q-T5 行号。
- 测试与验证：`docs-check` 绿；三处同语 grep 命中。
- 性能要求：无。
- 兼容性/迁移影响：零。
- 完成标准 Q-A6：参数可执行 + 备忘可执行。

### Q-T7 门测矩阵 + bench 规格收敛（Q-G13，P1，tests + docs）
- 问题：验收位分散 + bench 无口径。
- 根因：口径分散。
- 目标形态：focused-gate 补计数同步句（规范 42 不变 + 实现 83 口径 + 2 跳可达）+ gated 3 扩展为有效键矩阵（S1-S4 以 `transport=quic` 落定键跑对等断言，零拨号；真拨号矩阵随门面到达另刀）+ bench 规格（8streams×16384B + 3 次重跑 + 握手/续传/退避三指标 + 落盘 + 不设阈值，L4 阈值零改）。
- 方案：`test_http` gated 3 段增量 + stats/audit quic 键路径增量 + 2 文档行；不新建 bench 二进制。
- 范围：`tests/server/test_http.lpr` + focused-gate + codeServer888 L4 行。
- API/架构调整：无形状变（64/256 不变）。
- 实现顺序：Wave2 收尾（待 Q-T2/Q-T3 用例名冻结）。
- 前置依赖：Q-T2/Q-T3 落定。
- 测试与验证：增量绿 + 形状钉住 + 缺席 Skip 零加时；`git diff -- benchmarks/bench-slow-thresholds.txt` 空。
- 性能要求：门测内断言 p99<1ms；bench 本轮不设阈值。
- 兼容性/迁移影响：加性断言。
- 完成标准 Q-A7：增量绿 + 指针 2 跳可达 + 阈值零改。

## Q3. 实施顺序、依赖与并发优化（按依赖×风险×收益，不简单罗列）

- 依赖图：Q0(已齐)→Q-T5→Q-T1→Q-T2→Q-T3/Q-T4；Q-T5→Q-T6/Q-T7；Q-T7 待 Q-T2/Q-T3 名冻结。
- Wave0（docs + core 开工，3 并行）：Q-T5（4 文件 docs-only）+ Q-T6（3 文件 docs-only）+ Q-T1（core 新 worktree 单开 1 个，同仓只占 1 槽）。文件集不交，读多写少。
- Wave1（装配，2 并行）：Q-T2（assemble/fetch/link 装配段）与 Q-T3（Proxy/TLS opts 段）不同文件可并行；`test_http` 同文件按段错峰串行合入。
- Wave2（收尾串行）：Q-T4（复用/诊断）→ Q-T7（矩阵/规格终稿）→ Q4 最终验收。
- 重型构建排队：开工 `uptime;free -h` 确认 load < nproc；全机重型 ≤3、同仓 ≤1（`flock -n` 非阻塞抢，心跳 30s，最多等 5 分钟）；编译 `-j12` + `timeout 1200`，单 bench `timeout 300`；日常只跑 `docs-check + check-modules + test_http` 单套件，全量留收尾。
- 落盘节奏：每任务先落盘再下一任务；中断可从本章 + `progress.md` 轮次恢复；完工过程性内容合并回 `findings.md`/`CHANGELOG.md` 后归档。

## Q4. 最终验收流程（严格、可执行）

1. 指针闭环：`grep -n "§4.2" docs/plans/codeServer888.md docs/server/CONTRACT.md docs/module-registry.md docs/nextpas-core-bridge.md` 四表引用存在；`grep -n "32e86faa" docs/nextpas-core-bridge.md` pin 同步；`grep -n "superseded" docs/plans/verify/codeserver888-l5-quic-witness-20261003.log` 旧版标记存在；Q-G8 裁决句存在。
2. 轻门：`make docs-check` 绿；`scripts/check-modules.sh` 绿（含 impl 探针：临时引 `http.impl.h3` 即红，探后复原）；`scripts/check-duplication.sh` 绿。
3. 单套件：`make test-server`（优先 `test_http` 单二进制）——常驻通过 + 6 门控跳过（失败 0，跳过全系 `CODE888_TEST_*` 缺席）；`relay transport gate + three-way + quic facade available single-source + relay quic baseline frozen + reentry quic facade (gated 3, Skip)` 五用例名存在；`CODE888_TEST_QUIC_FACADE` 缺席即 Skip 零加时。
4. 见证复验：`hub.transport=quic` 真 daemon 启动拒文案逐字节一致（`error: server daemon: hub.transport=quic unavailable (no QUIC facade; use wss|tcp)`）+ `WITNESS_EXIT=3` + 新 log 6 要素齐（时间/pin rev+date/HEAD/命令/版本/load）。
5. 形状冻结：`kRelayStatsMaxKeys=64` + audit 256 环钉住；`benchmarks/bench-slow-thresholds.txt` 零改动（`git diff -- benchmarks/` 空）；`TRelayLinkConfig` 字段数不变（Q-T2 若加字段须同步 CONTRACT，缺席保持不变）；`RelayLinkDialOnce` 缺席仍 `ConnectWebSocket`（QUIC dial 0 命中）；`QuicFacadeAvailable` 缺席恒 False。
6. 行为零变（缺席态）：`git diff --stat -- src/` 仅装配收敛内零行为变（拨号/门恒 False 文案逐字节一致）。
7. 文档收敛：focused-gate L5 指针 2 跳可达；ROADMAP ③行 bridge 指针存在；本章覆盖矩阵 Q-G1..Q-G13 + Q-O1 → Q-T1..Q-T7 → Q-A1..Q-A7 无遗漏（逐项勾选）。
8. 全量（load 回落后收尾）：`make test` 聚合绿（通过/失败/跳过数落盘），`version`/`--help` 双跑一致；`git status --porcelain` 可说明，一次性草稿在 /tmp 不进仓。
9. 记录：每步命令 + 通过/失败/跳过数写入当轮 `progress.md`（R 编号、起止时间、目标/改动/验证/结论/下一步），结论汇总进 `findings.md`，对外变更进 `CHANGELOG.md`。

## Q5. 三轮审查记录（本版已修复，只留终版）

- 完整性审查：Q-G1..Q-G13 + Q-O1 共 14 项逐行对 Q-T1..Q-T7（T1 覆 G1+G2+O1 部分、T2 覆 G3+G12、T3 覆 G4+G5、T4 覆 G6+G7、T5 覆 G8+G9、T6 覆 G10+G11、T7 覆 G13+O1 余），无遗漏；初稿遗漏已修复：① H3 五关无归属（现归 Q-T1）；② 池逃逸无归属（现归 Q-T4）；③ 主体裁决无归属（现归 Q-T5 首节）；④ bench 口径无归属（现归 Q-T7）；⑤ pin 三列无归属（现归 Q-T5）。
- 一致性审查：初稿 Q-T1 预设 core 单元名（与“只定规格不预设名”矛盾）→ 改为规格 + 落定名以 core worktree 为准；初稿 Q-T2 在 link 内分流（与 P0-2 移交 + Q-G8 裁决冲突）→ 改为先裁决后施工，未裁决不动工；初稿 Q-T2/Q-T3 并行同改 assemble（同文件冲突）→ 改为段错峰串行 + docs 并行；初稿 Q-T4 新建 bench 二进制（与 V 章“只定规格不新建”矛盾）→ 改为规格行 + 阈值零改；无任务冲突、无方向错误、无顺序矛盾；无过度设计（第二套 HttpClient/无界缓存/全量降级书面拒，不建任务）。
- 可执行性审查：每任务修改对象到文件/函数/行级；验证命令均为现存目标（`docs-check/check-modules/check-duplication/test-server` + grep 断言 + witness 复验）；完成标准均为可断言谓词（门测数 + 逐字节文案 + 常量钉住 + Skip 数 + 零加时）；`[未验证]` 单列见附录 Q-A。
- 并发优化：Wave0（3 路：2 路 docs-only + 1 路 core worktree）+ Wave1（2 路装配并行，同文件段错峰串行）+ Wave2（串行收尾）；总并发 ≤3，同仓库重型构建只占 1 槽，读多写少，写窄并发 ≤2；core worktree 单开 1 个（AGENTS.md#7，到达即合流即清理）。

## 附录 Q-A 不确定项（标 `[未验证]`，不得当事实）

- 全量 `make test` 本轮未重跑 `[未验证]`（待收尾 load 回落后）。
- core 新 QUIC-UDP dial 门面名与 pin rev `[未验证]`（以 core worktree 内 `core/AGENTS.md` + 落定名为准，本章只定规格模板）。
- codex MASQUE metrics 全貌、opencode/grok QUIC 数值表 `[未验证]`（未通读，不引为证据；本章不依赖）。
- `tcp` 跨主机与真 hub 双端参数 `[未验证]`（沿 §13.1 另刀，本章只冻 ③ 参数）。
- Q-G8 持有主体裁决 `[未验证]`（待 Q-T5 首节书面冻结，本章按 codelink 持有立项、收回列备选）。

本章为 core QUIC-UDP出站dial门面与H3按需启用最终版本，无其他已知遗漏、冲突或无法执行项，可直接按波执行。
# L5-① 真hub闭环前置整改 Plan（2026-10-13 现行单源）

> 当前目标：server 中继 turn 载荷经 link 转发与审计发射（L5-①真 hub 闭环前置）。
> 本章是该目标的执行单源。2026-10-08 U-series ①章（U0–U6）转为历史基线：纯面 12 件已落地部分以本章 R0 为准，未闭环项以本章 R1–R4 为准，不再双头执行。P0-2（2026-10-09）后出站 WSS 持有主体归 `codelink888`，daemon 只接回环不再拨号（`relay.link/dial` 留仓参照，`RelayLinkStart/Stop` 无生产调用方）；本章不恢复 daemon 拨号，不动 pin 值，core 零改不开 worktree。进度只认 `docs/plans/ROADMAP.md`。
> 主模块恒为 `server`（先读 `docs/server/CONTRACT.md` 再实现再 `tests/server` 绿，一次主攻一个模块）。
> 范围冻结：允许改 `src/code888.server.agent.pas`（tap 两处以内：异步钩子 `TurnMachineDoneTramp` + 审批首决帧处 `[未验证]` 行号，执行前 `grep -rn "Decided\|Claim(" src/code888.server.agent.pas src/code888.server.approval.pas` 回填）、`src/code888.server.relay.link.pas`（注释以内，不改线程模型）、`src/code888.server.relay.pas`（注释以内，纯表不动）、`src/code888.server.relay.stats/audit.pas`（注释以内）、`tests/server/test_http.lpr`（tap 直驱 3 个以内：`TestRelayTapSyncAnswer` + `TestRelayTapAsyncAnswer` + `TestRelayTapApprovalFirst`，gated ①零新增）、指针文档（server CONTRACT §9.4 / focused-gate / diag-coverage / codeServer888 §13.1①/§13.1a③/§13.4 / reference-codebases 附录行）。
> 越界禁区（另刀，只留重入判据）：`runtime/sched` 三层门、`session` 落轨与 cursor 口径、`server.http` sniff、`server.web` 三页、`config` 五键形状、daemon 出站重拨（P0-2 已退役）、hub 桶算法与 DB schema（归 codehub888 外部）、core QUIC/桶/DB 实现。
> 纪律：底层只 `nextpas.core.*` facade，禁 RTL 直用；禁 `http.impl.*/ext.*` 直链，禁 QUIC-UDP 直连；关键设计写借鉴/拒绝/理由，实现不 `uses` 对照仓；重型构建全机互斥（`timeout 1200` 编译 / `timeout 300` bench 单次，轮询带总超时）。

## R0. 基线事实（2026-10-13 只读取证；不确定标 `[未验证]`）

- 出向 tap 半条打通：同步路 `TAgentServer.HandleTurnRun` 尾唯一生产调用 `RelayLinkEnqueueResponse(LFrameText, MakeEnvelope(answer,…))`（`agent.pas:3657`，best-effort 异常吞掉保响应路）；异步路 `TurnMachineDoneTramp`（`agent.pas:3210-3306`）只走 `FSink.TryEnqueue`，无 `EnqueueResponse` 调用——异步 turn 结果永不进 outbox（核心缺口 G1）。
- 请求侧 `RelayLinkEnqueue`（`link.pas:456`）全仓零生产调用方；`turn/run` 请求载荷、流式 chunk 均无进队点（G2；`RelayFrameReplayable=false` 恒拒执行帧符合设计，扇出语义需冻结）。
- 入站缝 nil 即旧保活：`GLinkInbound=nil` 默认，`RelayLinkDeliverInbound` 无消费者返 `False`（`link.pas:619`）；`RelayLinkSetInboundFunc` 全仓仅测试调用，`daemon.pas` 零调用；`Stop` 清槽，运行中不可热装配（G3）。
- cursor 头生产空转：`kRelayCursorHeader='X-Code888-Cursor'` + `RelayCursorHeaderValue` 单源；`GLinkCursor` 经 `RelayLinkSetCursor` 供给，`DialOnce` 非空才组头；`SetCursor` 生产调用零命中，仅测试 `rm7`——生产恒空即不组头（G4）。
- link 本体参照冻结：头注 `RelayLinkStart/Stop 无生产调用方`（`link.pas:8`）；P0-2 起 daemon 只接回环，CLI 任一 hub 旗即 `exit 3`；tap 入队后无常驻 `Proc/DialOnce` 消费——outbox 为本地可观测缓冲，满 128 则 shed（G5；深度 `RelayLinkOutboxDepth`（`link.pas:139/482`）+ 复位 `RelayStatsReset`（`stats.pas:99/318`）/`RelayAuditReset`（`audit.pas:88/237`）存在可查）。
- 信封四 op 仅一 tap：`kEnvelopeOpAnswer/Approval/Progress/Event`（`envelope.pas:36-38`）构造器存在，生产 tap 仅 answer 一处；approval/progress/event 无 tap（G6）。
- 64KiB 静默拒：`RelayOutboxEnqueue` 空 id/超 64KiB 即 `False` 不记数，满即 `ShedRefused++`；`EnqueueResponse` 满才记 `tenant-relay` 形 shed + 审计；超限载荷无分片重试路（G7）。
- 审计六形 256 环已冻：`rakConnect/Disconnect/Reconnect/Route/Dedup/Shed` + `kRelayAuditCap=256` + `DroppedOldest`（`audit.pas`）；发射点：`rakShed` 本地四处（link outbox 满 ×2 + daemon `RecordDaemonShed[Tenant]` ×2）+ `rakDedup`（agent 去重分支）+ `rakRoute` 仅鉴权拒一处（link:443-444）+ connect/disconnect/reconnect 链路事件；`RelayLinkRecordLocalShed`（link:721）零生产调用（仅测试直驱），本地 D37 真路径走 `RecordDaemonShed[Tenant]`——CONTRACT §9.4:366 接线点表述与代码不符（G8）。
- 现发射值仅 `local-d37`（C10 白名单看守：`tests/server/test_daemon.lpr:4005/4191-4193` 冻结发射值集合 `== ['local-d37']`）；`tenant-relay` 为预留源键零发射；`rakRoute` 成功转发无发射，随①后继（G8）。
- 门测：`test_http` 实测 89 注册（`grep T.Test`），6 门控 Skip（`CODE888_TEST_HUB_URL/CROSS_HOST/QUIC_FACADE/CHAOS/TENANT_SCALE/AUDIT_DB` 缺席即 Skip，Makefile 透传，默认零加时）；`test_rpc` 实测 23（文档 18 滞后）；`NEXTPAS_CORE.pin rev=32e86faa date=2026-10-10`，bridge §4.2 模板仍旧 rev（G9）。
- 性能/复用：outbox128/audit256/stats64 三副本 `O(n)` 位移书面冻结不抽共用 Ring；`benchmarks/relay/bench_relay_stats.lpr` 占位（Makefile:503 编译 + :520 执行，经 `bench-check` 聚合，不单设阈值）（G10）。
- 三仓实读结论：codex 中继底座最成熟（双 cursor + 切片组装 + 有界缓冲 + 5s join-or-abort + 全域 Retry-After deadline）；opencode 单队列单 writer 保序最简；grok 类型级投递最严。本仓已领先：纯面/线程分离、`(transport,tenant)` 双键 stats、256 环 + 90d 双层审计、`id` 即幂等、确定性散射。再超点：`(seq,seg)` 未 ack cursor 化、pairing 全域 deadline、类型级 operation 收紧、hub DB per-host 选型、窗口均值（O1–O3）。
- 架构方向结论：薄 hub + 出站唯一（现归 codelink）+ WSS 缺省 + fail-closed + 默认关闭方向正确，无根本性重写项。① 是增量转发刀，不是换底座。

## R1. 差距—根因—目标总表（每行必有任务与验收；无遗漏）

| ID | 问题（证据 R0） | 根因 | 目标形态 | 任务→验收 |
|----|----------------|------|----------|-----------|
| G1 | 异步 tap 缺席：同步有 `EnqueueResponse`，异步 `TurnMachineDoneTramp` 无 | 同步先行，异步收尾钩子未排期 | 异步与同步同形 tap（best-effort，异常吞掉，满忽略保响应路） | T1→A1 |
| G2 | 请求侧 `Enqueue` 零生产者 | 执行帧不可重放正确，但扇出语义未冻 | 执行态强制门冻结：不可重放帧永不经请求侧三门；turn/审批载荷走响应 tap | T1→A1 |
| G3 | 入站消费者 nil，hub 帧进不了 runtime | 读循环只保活，消费者缝未立项；P0-2 后持有归 codelink | 入站缝冻结：nil 即旧保活，Stop 清槽，运行中不热装配；daemon 本轮不装配，IPC 化归 codelink 后继 | T2→A2 |
| G4 | cursor 头生产空转 | 生产 `SetCursor` 缺席 | cursor 缝冻结：生产恒空即不组头；cursor 供给归 codelink/测试缝，本轮 daemon 不供给 | T2→A2 |
| G5 | link 参照死端：tap 入队无消费，stale 帧滞留至 128 满 | P0-2 后无常驻消费，缓冲语义未冻 | outbox 本地可观测缓冲冻结：有界 128 + 满 shed + 深度可查 + `Reset` 复位；不做生产 drain | T3→A3 |
| G6 | 信封四 op 仅 answer 有 tap | answer 先行，approval/progress/event 政策未定 | 信封政策冻结：answer + approval 进 tap，progress/event 留本地（hub 只转问答与审批首决帧）；approval tap 本刀接线 1 处 | T1→A1 |
| G7 | 64KiB 超限静默无分片 | 64KiB 拒收正确，分片另刀未接 | 超限语义冻结：64KiB 唯一拒因 + 满才 shed；分片三件列后继，不扩本轮 | T1→A1 |
| G8 | 审计断头：`RecordLocalShed` 零生产调用，CONTRACT 误指；`tenant-relay` 零发射；成功 route 无发射 | 载荷转发后继归入①，记数接线随转发刀；文档超前 | 审计收敛：CONTRACT 修正真接线点为 `RecordDaemonShed[Tenant]`，`RecordLocalShed` 冻为纯面约定 + 测试直驱；`tenant-relay`/成功 route 随①后继，本轮不动发射，C10 白名单保持 `['local-d37']` | T4→A4 |
| G9 | 文档漂移：U 章出站自持口径已退役；rpc 23 vs 18；pin 模板 stale；Abort 旧注 | 实现先行文档滞后 | 一次收敛：U 章转历史基线注 + CONTRACT/门测行对齐实测 + bridge 模板跟进 rev/date 行 + Abort 注更新一行 | T5→A5 |
| G10 | 三副本 `O(n)` + bench 占位无阈值 | 有界小常数先行，复用未排期 | 复用冻结：三副本保留 + 复杂度预算书面（128/256/64 线性上限，高吞吐走 gated scale guard）；bench 占位保持编译过不卡门 | T3→A3 |
| O1 | codex 双 cursor / 全域 deadline 未逐项决议 | 纯面已单源，接线缺决议 | 决议落盘：`(seq,seg)` cursor 化 + pairing 全域 deadline 列后继；`Cancel先于Abort` + 单线程半双工保持 | T6→A6 |
| O2 | opencode 有界 dropping/单 writer 已同形，需钉死 | 同形未显式冻结 | 决议落盘：单队列单 writer + 128/256/64 有界 + 慢者自爆不连累快者保持 | T6→A6 |
| O3 | grok 类型级授权/两阶段提交未收紧 | 运行时三门已同形，类型级未收紧 | 决议落盘：`TenantAllows+Replayable+ForwardDecision` 三门保持；类型级收紧 + hub DB per-host 选型列后继 | T6→A6 |

借鉴/拒绝（Pascal + nextpas.core 定位，不照抄）：借 codex 出站穿透 + cursor 续传 + 有界 shed（128 同量级）+ 双循环读写分离思想（本章入向/出向缝为其落点）；借 grok 15s 心跳 + 4× 读活 + 1s 起 60s 封顶退避 + 接受才复位（H 章已落复用）+ 脱敏 256ch 截断（已同形）；借 opencode 有界 dropping + 单 writer 保序。拒 P2P 直连（NAT 复杂度）、多 hub（真相分裂）、互联网入站监听（攻击面）、OT/CRDT 合并（单写排队已冻）、codex MASQUE 直引（窄域代理非 app 传输）、无界队列（需具名 shed 可算等式）、每 session 线程（线程随 session 线性涨）。

## R2. 整改任务（问题→方案→验收一一对应）

> 三门定义：`make check-modules` + `make check-duplication` + `make docs-check`（测试 `make test-server/session/config` 另计，不混称三门）。

### T1 出向 tap 补齐（G1/G2/G6/G7，P0，①核心）
- 问题：异步结果永不进 outbox；信封仅 answer；请求侧语义未冻。
- 根因：同步先行，异步钩子与 approval 政策未排期。
- 目标形态：`TurnMachineDoneTramp` 加 `RelayLinkEnqueueResponse(frameId, MakeEnvelope(answer,…))`，与同步同形（best-effort，try/except 吞掉，满忽略）；approval 成功首决加 `MakeEnvelope(approval,…)` tap 1 处（仲裁语义零变，hub 只透传首决帧）；progress/event 本地帧永不进 tap（本地渲染帧；turn 载荷 chunk 透传随①后继，见 §13.4）；不可重放帧永不经 `RelayLinkEnqueue`（纯门 + 注释冻结）；64KiB 唯一拒因冻结，分片列后继。
- 方案：`src/code888.server.agent.pas` 2 处以内（异步钩子 + 审批首决处 `[未验证]` 行号，不改排队/仲裁/门语义）；`src/code888.server.relay.link.pas` 注释 1 行（强制门冻结句：不可重放帧永不经 `RelayLinkEnqueue`）；`tests/server/test_http.lpr` 本地 tap 直驱 3 用例（`TestRelayTapSyncAnswer` + `TestRelayTapAsyncAnswer` + `TestRelayTapApprovalFirst`，不真拨）+ 纯面永拒 1 断言（不可重放 `turn/run` 经 `RelayLinkEnqueue` 恒 `False`）；分片三件后继指针见 R4 后继表（`docs/plans/ROADMAP.md` §4 codelink 后继行），本轮不落地。
- 涉及范围：上列文件 + `docs/server/CONTRACT.md` §9.4 转发行（一句分界 + 容量 + shed 源单值注）。
- API/架构调整：纯加法；无新线程无新锁（复用 `LinkMu` 外层→内层序）；wire 加性（hub 帧不透明，旧端忽略）。
- 前置依赖：R0 证据（已齐）。
- 测试与验证：新 3 用例绿（`TestRelayTapSyncAnswer` + `TestRelayTapAsyncAnswer` + `TestRelayTapApprovalFirst`）+ 纯面永拒断言绿（不可重放恒 `False`）+ 既有 `tcp/loopback/wildcard/lan-ip` + H12 全绿；关闭态行为零变（无 tap 即空队零行为由 `TestRelaySynthStitch` 保持）。
- 性能要求：入队 O(1)；满 path 只记数审计；stats O(64) + audit O(256) 保持。
- 兼容性/迁移影响：默认关的现行含义 = 有 tap 仅本地缓冲、无 `Start` 即零出站（P0-2 语义不变，本章不恢复拨号）；开后满则具名 shed，调用方按 `source` 分流；旧端无感知；无迁移脚本。
- 完成标准 A1：3 用例绿 + 永拒断言绿 + 64KiB 拒因冻结句 + C10 白名单仍单值绿 + `make docs-check` 绿。

### T2 入站/cursor 缝冻结（G3/G4，P0，docs-only）
- 问题：入站 nil 即旧保活；cursor 生产空转。
- 根因：持有归 codelink，daemon 本轮不装配。
- 目标形态：`GLinkInbound` nil 即旧保活、Stop 清槽、运行中不热装配冻结；`SetCursor` 测试缝冻结，生产恒空即不组头；cursor 供给与入站分发归 codelink 后继，daemon 本轮零调用。
- 方案：`src/code888.server.relay.link.pas` 头注 2 行 + `docs/server/CONTRACT.md` §9.4 一句 + `docs/plans/codeServer888.md` §13.4 一句；零逻辑改动。
- 涉及范围：上列 3 文件注释/文档行；不碰 `daemon.pas` 装配、不改签名。
- API/架构调整：无；架构登记不变。
- 前置依赖：R0（已齐）。
- 测试与验证：排除式 grep 复核（定义行除外）+ `make docs-check` 绿：
  `grep -rn RelayLinkSetInboundFunc src --include='*.pas' | grep -v 'procedure RelayLinkSetInboundFunc'` 零生产调用（仅 `tests/server/test_http.lpr`）；
  `grep -rn RelayLinkSetCursor src --include='*.pas' | grep -v 'procedure RelayLinkSetCursor'` 零生产调用（仅测试 `rm7`）；人工复核记 progress。
- 性能要求：无。
- 兼容性/迁移影响：零；旧端无感知。
- 完成标准 A2：冻结句落盘 + `make docs-check` 绿 + 复核记录落盘。

### T3 outbox/性能冻结（G5/G10，P1）
- 问题：参照死端缓冲语义与三副本复用未冻。
- 根因：有界小常数先行，兜底与复用未排期。
- 目标形态：outbox 本地可观测缓冲（128 封顶 + 满 shed + `Depth` 可查 + `Reset` 复位，不做生产 drain）；三副本保留 + 复杂度预算书面（outbox O(128)/audit O(256)/stats O(64) 线性上限，高吞吐走 gated scale guard）；`bench_relay_stats` 占位保持编译过不卡门。
- 方案：`src/code888.server.relay.link.pas` + `relay.pas` 头注 2 行；零逻辑改动。
- 涉及范围：上列 2 文件注释；不改线程模型（单线程半双工 + 看守保持）。
- API/架构调整：无。
- 前置依赖：T1 名冻 + T2/T4 名冻（同 `src/code888.server.relay.link.pas` 串行，执行序见 R3 Wave 1 合批）。
- 测试与验证：既有 `outbox-bounded` + stitch 全绿 + `benchmarks/relay/bench_relay_stats.lpr` 编译过（`make bench-check` 不卡门，阈值零改）；`SLOW=1` 放宽保持。
- 性能要求：记活一次取时；到期判 O(1)；看守 5s 一醒零热点。
- 兼容性/迁移影响：零行为变。
- 完成标准 A3：冻结句 + 既有用例绿 + `make check-modules && make check-duplication && make docs-check` 绿。

### T4 审计收敛（G8，P0）
- 问题：断头约定与文档超前 + 双源未分流。
- 根因：载荷转发后继归入①，记数接线随转发刀。
- 目标形态：CONTRACT 修正真接线点为 `RecordDaemonShed[Tenant]`（本地 D37 两臂），`RelayLinkRecordLocalShed` 冻为纯面调用约定 + 测试直驱；`tenant-relay`/成功 route 随①后继，本轮不动发射；C10 白名单保持 `['local-d37']`。
- 方案：`docs/server/CONTRACT.md` §9.4 shed 行 1 句修正 + `docs/server/diag-coverage.md` relay 行 1 句 + `src/code888.server.relay.link.pas:179-181` 注释 1 行澄清（纯注释）；src 逻辑零改。
- 涉及范围：上列 3 文件行；不改发射点、不改白名单。
- API/架构调整：无。
- 前置依赖：R0（已齐）。
- 测试与验证：既有 N-T4/N-T4b + C10 全绿；排除式 grep 复核：`grep -rn RecordLocalShed src --include='*.pas' | grep -v 'procedure RelayLinkRecordLocalShed'` 仅测试直驱（`tests/server/test_http.lpr`），复核记 progress。
- 性能要求：无。
- 兼容性/迁移影响：纯文档澄清；旧端无感知。
- 完成标准 A4：修正句落盘 + `make check-modules && make check-duplication && make docs-check` 绿 + 白名单单值绿。

### T5 文档收敛（G9，P1，docs-only）
- 问题：计数与指针漂移。
- 根因：实现先行文档滞后 + P0-2 口径切换。
- 目标形态：本章置首“U 章转历史基线”句；CONTRACT 门测行对齐实测（`test_rpc` 23 以 `gen-test-count --check` 为准，不手写）；focused-gate ⑤增量行 + diag 行同源；bridge §4.2 模板跟进现行 rev/date 行（只跟进行，不改语义）；Abort 旧注更新一行。
- 方案：docs-only，每文件一行或一段；旧公式删除线；不碰 src/tests。
- 涉及范围：`docs/server/CONTRACT.md` + `docs/server/tests/focused-gate.md` + `docs/plans/codeServer888.md`（§5/§13.1①/§13.1a③ pin 三列/§13.4 精度行：§13.1a③若为历史快照则声明以 bridge 模板为准，不改 `NEXTPAS_CORE.pin` 文件）+ `docs/nextpas-core-bridge.md` + `docs/reference-codebases.md`（附录一行）。
- API/架构调整：无。
- 前置依赖：T1–T4 名冻后收尾 + T6 决议名冻（`reference-codebases` 附录 + CONTRACT 同文件串行，执行序见 R3 Wave 1 合批）。
- 测试与验证：`make docs-check` 绿 + `make check-duplication` 绿 + 旧字面复核：`grep -rn "4141c800\|e50f4c6" docs/nextpas-core-bridge.md docs/plans/codeServer888.md` 旧 pin 行零残留（以 bridge 现行 rev/date 行为准；52/60/59 旧数以 `gen-test-count --check` 为准，不手写断言）。
- 性能要求：无。
- 兼容性/迁移影响：纯文档。
- 完成标准 A5：`make check-modules && make check-duplication && make docs-check` 绿 + 旧 pin 行零残留复核 + R4 矩阵无悬空。

### T6 三仓吸收决议（O1/O2/O3，P2，docs-only）
- 问题：成熟吸收未逐项落盘。
- 根因：纯面已单源，接线缺逐项决议。
- 目标形态：与①直接相关三项保持（接受才复位、全抖动 env 可调列后继、priority 心跳旁路列后继）；`(seq,seg)` cursor 化 + pairing 全域 deadline + 类型级收紧 + hub DB per-host 选型列后继；拒绝项逐项写理由。
- 方案：`docs/reference-codebases.md` 附录一行 + `docs/server/CONTRACT.md` 一句；若有纯面增量归 T1/T3 波内合批，不另起波。
- 涉及范围：上列 2 文档；src 零改或波内合批。
- API/架构调整：无新 API；无新 `uses`。
- 前置依赖：R0 三仓证据（已齐）；若纯面增量触发 T1/T3 波内合批，则等 T1/T3 名冻（执行序见 R3 Wave 1 合批）。
- 测试与验证：`make docs-check` 绿；保持项对应既有用例绿（接受才复位 `backoff-reset` + 单 writer `tcp loopback` + 三门 `forward decision`，零新增）；纯面增量对应门测绿。
- 性能要求：无（纯面 O(1) 沿既有口径）。
- 兼容性/迁移影响：零。
- 完成标准 A6：决议表落盘 + `make docs-check` 绿 + 保持项既有用例绿。

## R3. 实施顺序、依赖与并发优化（依赖/风险/收益排序；非简单罗列）

```text
Wave 0 只读审计（并行 2）：W0a 基线核对（git status/pin/行号复核，落 R0）∥ W0b core 面复核（沿 H 章结论复用：无并发锁/无读超时/Pong 不可见 → 单线程半双工 + 看守保持；core 改 park 语义才重验）。验收：R0 落盘。
  → Wave 1 接线 + 文档合批（串行 1，单写者）：T1（agent.pas 异步 tap + approval tap + link.pas 强制门注释 + test_http 3 用例 + CONTRACT 转发行）→ T2 + T4 + T6（link.pas 头注/澄清 + CONTRACT §9.4 修正句 + codeServer888 §13.4 一句 + reference 附录行；与 T1 同文件串行合批，不并行）。验收：3 tap 用例绿 + 永拒断言绿 + 排除式 grep 复核记录 + A4 白名单单值绿 + A6 决议表 + `make docs-check` 绿。
  → Wave 2 收尾批（串行 1）：T3 + T5（名冻后收尾；同文件串行）。验收：既有用例绿 + 旧 pin 行零残留复核 + 三门绿。
  → Wave 3 总验收（串行 1）：R5 全门 + ROADMAP §8 登记 + 作者授权后提交。
```

- 排序理由：T1 接线先行（风险最高但收益最高：异步缺口为①核心，先收敛后冻文档）；T2/T4/T6 与 T1 同文件串行合批（`src/code888.server.relay.link.pas` + `docs/server/CONTRACT.md §9.4` 单写者，破并行竞写）；T3/T5 收尾（依赖名冻）；门面 gated ①深化不扩本轮（无真 hub 则缺席 Skip，真 hub 重入另刀，见后继表）。
- 并发上限：写任务窄并发 ≤2（读多写少）；同仓库重型构建只占 1 槽，全机 ≤3（`flock -n` 非阻塞锁，抢不到即做只读；`timeout 1200` 编译，`timeout 300` bench 单次；轮询带总超时，禁裸 `sleep 900`）；core 零改不开 worktree。

## R4. 覆盖矩阵（问题→任务→验收；无遗漏）

| 问题 | 任务 | 验收 |
|---|---|---|
| G1 异步 tap 缺席 | T1 | A1 异步 tap 用例绿 |
| G2 请求侧语义未冻 | T1 | A1 强制门冻结句 + 不可重放永拒 |
| G3 入站 nil | T2 | A2 冻结句 + 生产零命中复核 |
| G4 cursor 空转 | T2 | A2 冻结句 + 生产零命中复核 |
| G5 死端缓冲 | T3 | A3 缓冲冻结 + 既有用例绿 |
| G6 信封单 tap | T1 | A1 approval tap 用例绿 + progress/event 冻结句 |
| G7 64KiB/分片 | T1 | A1 拒因冻结句，分片列后继 |
| G8 审计断头/双源 | T4 | A4 修正句 + 白名单单值绿 |
| G9 文档漂移 | T5 | A5 三门绿 + 旧字面零残留 |
| G10 三副本/bench | T3 | A3 预算书面 + 占位不卡门 |
| O1 codex 双 cursor/deadline | T6 | A6 后继决议 + 保持项既有用例绿 |
| O2 opencode 有界/单 writer | T6 | A6 保持项既有用例绿 |
| O3 grok 类型级/两阶段 | T6 | A6 后继决议 |

## R4b. 后继表（本轮不落地，另刀跟踪位）

| 后继项 | 来源 | 跟踪位 |
|---|---|---|
| 分片三件（64KiB 以上分片重试） | G7 | `docs/plans/ROADMAP.md` §4 codelink 后继行 |
| `tenant-relay` 第二发射点 + 成功 route 发射 | G8 | ①真 hub 重入刀（`CODE888_TEST_HUB_URL` 在场） |
| 入站分发 + cursor 供给 IPC 化 | G3/G4 | codelink 后继（daemon 本轮零调用） |
| `(seq,seg)` cursor 化 + pairing 全域 deadline + 类型级收紧 + hub DB per-host + 窗口均值 | O1/O3 | 后继决议行（本章 T6 落盘，执行另刀） |
| gated ①满 DoD（问答/审批/三条补齐） | §13.1① | 真 hub 重入刀；在场态本轮亦记 Skip，不跑满 |

## R5. 最终验收流程（严格可执行；每步记录通过/失败/跳过三数，红即停）

```sh
git status --porcelain && git log --oneline -5 && git worktree list
cat NEXTPAS_CORE.pin
make docs-check
make check-modules
make check-duplication
make test-server
# 缺席态预期（无真 hub / 无第二主机 / 无 QUIC 门面 / 无真链路 / 无租户桶 / 无外部存储）：
# test_http 缺席 Skip 6 + 套件绿 + 零加时；test_rpc 23 以实测为准；TESTSERVER_EXIT=0
# 在场态（任一重入条件到位）：对应 gated 跑满 DoD 三件；无真 hub 则在场项记 Skip 并写明缺 peer，不虚构绿
make test-session && make test-config
# 全量收尾（收尾环节一次）：FULL=1 make test（聚合绿）+ make bench-check（阈值零改，`benchmarks/relay/bench_relay_stats.lpr` 经 bench-check 聚合）
git status --short && git worktree list
```

- 通过条件：每步贴命令 + 通过/失败/跳过三数；失败零容忍；弱负载绿洗视为未验证（pin + 负载窗 + 重跑次数必带）。
- 回滚与卫生：一次性草稿放 `/tmp`；探针放 `probes/`、e2e 放 `e2e/`、单测放 `tests/`、基准放 `benchmarks/`；提交前 `git status` 清单明确；重要变更作者自行 `git commit feat(server): …`；分支删除等待用户确认，不自行 `git worktree remove`。
- 文档同步：实现落哪个模块，对应 CONTRACT 与 focused-gate 同批绿（本章 T5 收敛）。

## R6. 三轮审查记录（落盘前已执行，受影响部分已修复；最终只留终版）

- 完整性审查：G1–G10 + O1–O3 全对 T1–T6 + R4b 后继表。初稿遗漏已修复：① approval tap 无归属（现归 T1，具名 3 用例）；② cursor 供给无归属（现归 T2，排除式 grep）；③ pin 模板无归属（现归 T5，含 §13.1a③）；④ bench 占位无归属（现归 T3，`bench_relay_stats.lpr` 编译过）；⑤ 三仓 keep 项无归属（现归 T6，具名保持项）；⑥ 后继无跟踪位（现补 R4b 后继表）；⑦ R0 `Depth/Reset`/C10/bench 行缺失（现补 `link.pas:139/482` + `stats.pas:99/318` + `audit.pas:88/237` + `test_daemon.lpr:4005/4191` + `benchmarks/relay` 路径）。
- 一致性审查：初稿 T1 另起写线程（与 core 无锁结论冲突）→ 改同形 best-effort tap，无新线程；初稿 T2 装配 daemon 入站（与 P0-2 只接回环冲突）→ 改冻结 + codelink 后继；初稿 T4 新增 `tenant-relay` 发射（与①后继冲突）→ 改不动发射，白名单保持单值；初稿 T5 改 pin 值（与本章不动 pin 冲突）→ 改只跟进模板行；初稿 T3 新建 Ring 单元（与过度封装冲突）→ 改三副本保留冻结；初稿 Wave 1 双并行（同 `link.pas`/CONTRACT 竞写）→ 改串行合批单写者；初稿“转发默认关”旧句（加 tap 后即假）→ 改“有 tap 仅本地缓冲、无 Start 即零出站”；初稿 progress/event 与 §13.4 chunk 矛盾 → 加分界句（本地帧永不进 tap，载荷 chunk 随①后继）。无新锁交叉（复用 `LinkMu` 外层→内层序）。
- 可执行性审查：每刀修改对象到文件/函数级（T1 approval 行号 `[未验证]` 待执行前 grep 回填）；验证命令均为现存 Makefile/scripts 目标（R5 `FULL=1 make test` + `make bench-check`，T5 `make check-duplication` 补前缀）；完成标准均为可断言谓词（A1 3 用例 + 永拒断言 + 白名单单值；A2/A4 排除式 grep + progress 记录；A3 bench 编译过；A5 旧 pin 行 grep；A6 保持项具名；三门显式三命令）；T2 零调用复核为人工 grep + 记录，不虚构门测；四组二选一无悬空（每组必有落盘结论）。
- 并发优化：Wave 0 双并行（只读审计）；Wave 1–3 全串行（`link.pas`/CONTRACT 单写者合批；同仓库重型构建 1 槽）。总写并发 1，读多写少。主仓直写需确认；本章 core 零改不开 worktree。

## 附录 R-A 三仓锚点（引用不搬运）

- codex：`codex-rs/app-server-transport/.../remote_control/websocket.rs`（PING/DISCONNECT/backoff/cursor/有界缓冲）+ `.../enroll.rs`（pairing/bearer/`expires_at`）+ `codex-rs/tcp-tunnel/src/lib.rs`（MASQUE 窄域代理，非 app 默认路径，拒直引）。
- grok-build：`crates/codegen/xai-grok-shell/.../agent/relay.rs`（KEEPALIVE/READ_LIVENESS/backoff/接受才复位）+ `remote/sync.rs`（有界 pending）+ `xai-tool-protocol/fixtures/bot_relay/README.md`（`seq` 非 dedupe 键）。
- opencode：`packages/opencode/src/sync/README.md`（单写者 + `seq` 全序，无 hub）+ `packages/core/src/event.ts`（有界 dropping 可借，无界路径为反例拒）。
- 本仓冻结：`docs/plans/codeServer888.md` §5/§13 + `docs/server/CONTRACT.md` §9.4 + `docs/nextpas-core-bridge.md` §4–§4.2 + `docs/reference-codebases.md` 三仓行。

## 附录 R-B 不确定项（明确标记，非事实）

- `test_http` 缺席态三数以 `make test-server` 实测为准，本章数字为 `grep T.Test` + 文档声称 `[未重跑]`。
- approval 首决帧生产 tap 点以 `grep approval/decide` 全仓复核为准，本章按 `code888.server.approval` 注册表 + `TAgentServer` 持表口径立项 `[未验证]` 行号。
- 真公网 WSS 下 `Abort` 唤醒语义与桩一致性 `[未验证]`，待真 hub 重入时复验。
- 全量 `make test` 与 bench 三口径本轮 `[未重跑]`（重型构建按槽位纪律延后）。

本章为 L5-① 现行单源，无其他已知遗漏、冲突或无法执行项，可直接按波执行。

# L5-②+④ 跨主机组网与真重连e2e时序整改 Plan（现行单源 · 2026-10-13）

> 关系声明（一事一主源）：`docs/plans/codeServer888.md` §13.1②④为DoD主源，`docs/remediation.md` X章（M14-L5-②，2026-10-08）与R章（M14-L5-④，2026-10-08）为重入判据与历史证据主源，保持不动。本章为②+④联合收敛单源，只收敛跨机与混沌环境隔离缺口，不重复X/R实施内容。执行认本章，进度认 `docs/plans/ROADMAP.md`。
> 目标：`codeServer888.md` §13.1②（第二物理主机就位时跨主机拨通 + §9b四场景TCP全绿；单机NIC绿不等价跨机）+ §13.1④（真hub出站链路可断线时 up→down→backoff（1s起60s封顶+jitter）→reconnect→up全时序 + 重连记数/connect-disconnect-reconnect审计配对 + cursor续传零重放 + 本地turn不受影响）。
> P0-2边界（2026-10-09，现行）：出站WSS持有主体归 `codelink888`，daemon只接回环不再拨号（CLI见出站即exit 3，`daemon never dials`门在位）；`relay.link/dial`留仓作参照行为；本章零出站新拨号，混沌对象（真hub出站链路）指codelink持有链路，本仓重入判据与门测开关不变。
> 范围冻结（主模块恒为 `server`，先读CONTRACT再实现再 `tests/server`绿）：允许改 `src/code888.server.relay*.pas`（纯面加性）、`src/code888.server.tcprpc.pas`（客户端复用）、`tests/server/test_http.lpr`（stitch/gated段断言硬化）、`tests/server/test_daemon.lpr`（LAN段注记）、`e2e/cross_host_flood.py`（harness口径注记）、`scripts/check-duplication.sh`（看守规则）、指针文档（codeServer888/server-CONTRACT/focused-gate/diag-coverage/ROADMAP流水行）。越界禁区（另刀，只留重入判据）：core内实现（本章core零改动不开worktree）、daemon出站重引入、TLS实现、TUI经TCP、QUIC门面、hub DB本体、租户桶算法、`runtime/session/tools/tui/cli`业务。
> 纪律：底层只 `nextpas.core.*` facade，禁RTL直用；一次主攻一个模块；关键设计写借鉴/拒绝/理由，实现不 `uses`对照仓；测试只认 `nextpas.core.test`，基准只认 `nextpas.core.bench`。
> 语言风格：陈述采用肯定语气，直接说明形态与判据。

## Z0. 基线事实（2026-10-13只读证据，不猜）

- DoD主源：`docs/plans/codeServer888.md:254-258`②定义 + `:275`②开关行 + `:5055-5058`④执行单源（remediation内引）+ `:287`本地缝合对应 + `:279`④开关行 + `:224`L5段（含P0-2退役横幅）+ `:233-236`六项DEFERRED口径（以ROADMAP §8:1196为准）。
- 传输现行：直连形态（`daemon --addr/--port`入站监听 + 短命令TCP直拨，CONTRACT §3.1a五步runbook）；入站TCP明文JSON-RPC（`Content-Length` CRLF帧，`code888.server.daemon.pas:3307-3309` + `code888.server.rpc.pas:89-99`）；UDS AF_UNIX+0600（父目录0700）；stdio同 `RunJsonRpcLoop`；HTTP同端口合流（`/healthz//readyz`免鉴权，`/rpc`同语义，`/ws`双向，`/event`首帧 `server.connected`，`code888.server.http.pas:30-60`）；鉴权TCP/UDS首帧 `code888/auth`常量时间比较，未鉴权一律 `-32001`（`code888.server.auth.pas:60-82`）；HTTP双通道Bearer经 `StringsCutPrefix`单源回落 `?auth_token=`（CONTRACT §9.4）；TLS仓内无证据 `[不确定]`；出站恒WSS但P0-2起daemon不拨号（`relay.link.pas:5-9` + `relay.dial.pas:5-9` + `cli.serverops.pas:83-93` exit 3）。
- 纯面冻结值：`src/code888.server.relay.pas:51-52` `kRelayBackoffBaseSec=1, kRelayBackoffMaxSec=60`；`RelayBackoffSec` 1s指数60s封顶；`RelayJitterMs`确定性0..499ms；`RelayReconnectDelayMs`=backoff+散射+hint取严+60s cap+300s钳制；`RelayRebuildDelayMs` 200ms起2s封顶；心跳缺省15s范围1..120；存活 `min(4×heartbeat,120s)`仅RTT重装回拨永假；健康复位连续健康30s+接受证明；outbox 128（8MB推导帽满拒整帧）+未ack窗32；转发准入租户允许+可重放+64KiB；shed单源 `-32002 turn_shed retryable:true source=local-d37/tenant-relay`（现发射仅 `local-d37`）。
- 门测现行：`tests/server/test_http.lpr:3656` `TestReentryCrossHostTcp`（gated ②，缺席Skip）+ `:4041` `TestReentryChaosReconnect`（gated ④，缺席Skip）+ `:1346` `TestRelayLinkStitchTimingCursorLocal`（本地四元缝合：up拨通→写三条→杀桩down→down窗本地turn照跑→同端口重绑up→cursor续传deduped +首→次attempts间隔下界900ms）；`test_daemon` LAN 6 + C10 LAN批次（`CODE888_TEST_LAN_IP`缺席单回环轮零加时）；`e2e/cross_host_flood.py:TIER=160`（完成+shed=160，shed 1..24全 `-32002`且 `data.source==local-d37`，未知码即红）；`scripts/check_server_e2e.py` A~G+G2单机回环冒烟（独立HOME + `bind 127.0.0.1:0` + tick唯一sock）；`Makefile:328`九键透传；CI（`.github/workflows/ci.yml`）仅tools-cross + ci（`make test + bench-check + docs-check + check-modules`），无跨机/混沌腿。
- 路线图现行：ROADMAP §0/§1.3/§4（M14转codelink适配轨，P0-1/P0-2/P1 DONE，下一刀L1缺口/P2 backlog；旧L5出站自持口径作废）；`NEXTPAS_CORE.pin:rev=32e86faaf663c058af397db0be350c2b1d7de655 date=2026-10-10`。
- 不确定项（明确标记，非事实）：`[未验证]` CI是否曾置 `CODE888_TEST_*`；`[未验证]` 真公网WSS下 `Abort`唤醒语义与桩一致性；`[未验证]` 高负载下reconnect timing命中率分档阈值；TLS入站形态仓内无证据 `[不确定]`。

## Z1. 差距—根因—目标总表（全部有行级证据，每行必有任务与验收）

| ID | 问题（证据） | 根因 | 目标形态 | 任务→验收 |
|----|--------------|------|----------|------------|
| Z-G1 | ②真跨机证据缺席即Skip，默认门零跨机证据：gated ②缺席Skip（`test_http.lpr:3825-3845`），`docs/plans/verify/`内无 `cross-host.log`落盘时不得标DONE（`test_http.lpr:3654-3655` + codeServer888 §13.1②）；单机NIC绿不等价跨机已声明（`test_daemon.lpr:1072`） | 第二物理主机缺席，重入脚手架先保缺席零加时 | 缺席Skip + 常驻peer matrix绿 + LAN单回环轮绿口径冻结；第二主机在场即S1/S2/S3 + S4外部harness同端点覆盖，log落盘模板为准 | Z-T1→A-Z1 |
| Z-G2 | 混沌故障注入零harness：`src//tests//e2e//scripts/`内 `tc qdisc/iptables/toxiproxy/pumba`零命中；唯一 `chaos`字面为 `CODE888_TEST_CHAOS`开关 + `chaos-tenant`统计键；gated-4在场三段为常驻约2s记数 + 受控 `RelayLinkStop/Start` up-down-up + 本地缝合抽查，非真分区/真杀进程（e2e域勘探） | 可断线真链路缺席 + CI无网络故障腿；门测只验时序不造断线（codeServer888 §13.1④原文） | 本章不新建分区/杀进程注入器；本地FIN→重绑→cursor续传四元缝合模板 + 端口复用失败Skip口径复用为真断线时序断言骨架；真断线手段由环境提供，gated-4在场断言与缝合同形 | Z-T2→A-Z2 |
| Z-G3 | 真重连e2e时序SLO缺席：现有900ms（首→次attempts下界）/5s/10s为本地桩轮询预算 + `SLOW`倍率，非产品SLO；跨机 `establish→drop→backoff→reconnect→catch-up`端到端时序阈值（重连完成p50/p99、退避抖动分布、cursor追齐期限、down窗本地可用性SLO）全缺 | 全窗语义在纯面，缝合只钉首轮下界；真链路缺席使SLO无标定数据 | 纯面全窗看守 + stitch可观测断言（记数单调 + 审计配对 + outbox回零 + cursor抽查 + down窗本地turn抽查），不新增wall-clock单点SLO；SLO标定列真链路重入后继 | Z-T2/Z-T3→A-Z2/A-Z3 |
| Z-G4 | 时间源与统计语义短板：`GetTickCount64` 49.7天回绕靠钳零掩盖（`sched.pas:610-626`）；`DateTimeNow`墙钟事件序NTP回拨不可排序；`RelayStats`进程累计均值稀释无滑动窗口；`bench_relay_stats`无阈值不卡门；provider真单调 `platform_monotonic_ns` runtime/relay未用 | 可测性未纳入link设计；有界常量先行时测量后置冻结 | 时钟语义文档冻结 + 复位操作位（`RelayStatsReset`重采）冻结 + bench占位只记不卡；本章不统一时钟源，不新增滑动窗口 | Z-T4→A-Z4 |
| Z-G5 | P0-2后出站语义看守缺口：`RelayLinkStart/Stop`零生产调用冻结为参照（`relay.link.pas:8`），`daemon never dials`门在位；`tenant-relay` shed预留未发射（现发射仅 `local-d37`）；gated-4在场需外部可断线hub（codeServer888 §13.1④） | 出站主体移交后参照保留，无分级标记与复活看守即误改风险 | `REFERENCE-ONLY`标记 + 零生产调用看守 + `tenant-relay`随①发射书面冻结，本章不接线不动发射 | Z-T5→A-Z5 |
| Z-G6 | 传输安全与组网发现边界未显式冻结：TLS仓内无证据；发现仅UDS纯面（无mDNS/DHT，`discover.pas:15-40`）；presence受限 `id/title/updated`帽100+72ch；pair纯面 `r3v1`/TTL300s落库归hub | 薄hub定位下发现/安全后置，冻结表缺失致新人误作缺口 | 文档冻结发现/presence/pair scope + TLS缺席标记 + 公网禁入站监听注记，零实现 | Z-T6→A-Z6 |
| Z-G7 | e2e隔离缺容器/网络维度：仅HOME/端口/会话隔离（`check_server_e2e.py:145-189,436-439` + fixture `ClientOpenAt/PoolClientOpenAt` + run-id防撞）；无外部DB（真相为每HOME `events.jsonl`）；无网络命名空间/Compose编排（`Dockerfile:1-20`仅发布构建镜像） | 单机引擎定位下容器编排后置；隔离口径分散 | 隔离矩阵文档冻结（HOME/端口/会话/DB/输出证据/并行节流已冻 + 容器/网络缺席标记），本章不新建编排 | Z-T7→A-Z7 |
| Z-G8 | CI门禁缺跨机/混沌腿：`ci.yml:1-62`仅tools-cross + ci；无 `test-full/check-server-e2e/release-check/e2e/cross_host/chaos`腿；日常全量默认 `full-guard.sh`拒绝需 `FULL=1` | 真机矩阵需第二主机与可断线hub，CI现行 hermetic | CI腿定义文档冻结（缺席Skip + 在场手动重入 + 证据落盘格式），本章不新增CI job | Z-T7→A-Z7 |
| Z-G9 | 文档口径漂移：②DONE vs DEFERRED并存（X章已自认翻正）；L5出站自持旧口径残留（以ROADMAP + P0-2横幅为准）；Phase vs L混淆；计数漂移（focused-gate增量段全文两遍；peer 70/69 vs 60/59；test_http时点值多版本）；CHANGELOG滞后（`CHANGELOG.md:3-5`自述快照至2026-10-09）；术语双语义（入站监听绑定 vs 出站落定键，X3已冻结三处同语） | 多刀流水行堆叠，无单源表 | 口径冻结注记（规范/注册定义 + hammer聚合声明 + 发射配比声明 + 时点值标注），数字trail保留但标时点；ROADMAP只增流水行，不改§1.3状态行 | Z-T8→A-Z8 |
| Z-G10 | 复用收敛缺口：`check-duplication.sh` ⑤/跨机/时序规则弱；`Trim`防御性重复 + `Effective`三路径注释缺单源指针；`GStatsMu/StatsMu`同名双实例需域限定注记；core下沉候选未登记（Retry/SchedCap/JobHeartbeat/RelayBackoff/RebuildQueuedInputs） | 各刀各自冻结，汇总与看守缺失 | 脚本新增②④规则组 + 注释域限定 + core候选清单指针（本章core零改动不开worktree） | Z-T9→A-Z9 |
| Z-O1 | 超越机会·确定性时序：三家全用RNG jitter（codex ±10%、grok全jitter、opencode 25%）+真睡断言；本仓确定性0..499ms + 预算文档化可做零抖动缝合门 | 三仓证据见Z-A | jitter分布形 + gap下界双钉随Z-T3锁死，不另立任务 | Z-T3→A-Z3 |
| Z-O2 | 超越机会·双窗分流：grok有重建窗概念，本仓已落为纯函数 + 审计区分 + 同一attempt轴；codex/opencode无此分流 | 三仓证据见Z-A | `rebuild0 < backoff0` + 封顶分界随Z-T3复用不断言两次 | Z-T3→A-Z3 |
| Z-O3 | 超越机会·单缝合四元：codex用真listener + paused clock分测，grok靠session重放分测，均无单用例四元缝合（时序 + 记数 + 续传 + 隔离） | 三仓证据见Z-A | stitch单用例四元随Z-T2锁死 | Z-T2→A-Z2 |
| Z-O4 | 超越机会·统一远端抽象与休眠感知：WS + SSE + hub-RPC三态同一 `ConnectionStatus` + seq fence + `RetryPolicy`类型（codex单飞重连 + fresh-bundle + resume-id；opencode SSE契约 + warp五步；grok latch + 休眠区分 + SSE节流 + token热读），三仓各只有子集 | 三仓证据见Z-A | 本章只落接口指针与候选登记，不新建抽象（防过度设计），随codelink轨后继 | Z-T9→A-Z9 |

优先级：Z-G1（重入门面，DoD诚实性）> Z-G2/Z-G3（时序语义基座 + e2e证据）> Z-G5（P0-2防误改）> Z-G4/Z-G10（硬化与看守）> Z-G6/Z-G7/Z-G8（边界冻结）> Z-G9（文档同步）> Z-O1..O4（随对应任务锁死，不另立任务）。

## Z2. 对标借鉴/拒绝（结合单机唯一引擎 + 薄hub + Pascal + core唯一底座，实现不 `uses`对照仓）

- 借codex：单飞重连（同一outage只一个重连尝试，mutex/Arc共享）+ 重连取新URL + 带 `resume_session_id/next_seq`续跑中进程（本仓stitch cursor续传 + `IsReplay`推进同形，保持）；鉴权分层（loopback默认 + 非loopback强制token；capability文件/hash双源 + JWT issuer/aud/skew可选；拒 `Origin`）（本仓token文件热读 + 常量时间比较 + 非回环拒启同形，保持）；relay帧最小可靠语义（`seq/ack/ack_bits + resume{next_seq} + heartbeat/reset/handshake`）（本仓 `data/ack/resume/heartbeat`四元 + verdict三分 + 可重放分类同形，保持）；共享退避 `200ms*2^(n-1)±10%`思想（本仓1s指数60s封顶 + 确定性散射适配 `nextpas.core.time`，保持）。
- 借opencode：SSE契约（首帧 `connected` + 10s heartbeat + `disposed`终止 + 缓存头；客户端过滤heartbeat）（本仓 `/event`首帧 + 心跳可配 + 心跳不进timeline同形，保持）；历史追补（`POST /sync/history{agg→seq}`全量追补 + `waitForSync` fence 5s）（本仓cursor行位索引 + fail-open重跑 + 回退记数同形，保持）；warp五步（`claim→diff/apply→chunked replay(10/batch)→steal→setWorkspace`）（本仓会话跨机迁移标准流程指针，保持）；退避 `min(120s,1s*2^attempt)` + 成功清零 + 每workspace一fiber + 状态机发布（本仓每远端一监督fiber思想，保持）。
- 借grok-build：latch + 休眠区分（`connected latch fast-fail` + `Hibernated vs Transport vs Rpc vs Decode vs Timeout`五分 + semver门控 + `on_reconnect`外部重置）（本仓 `IHubConnection`接口持latch思想指针，保持）；SSE节流（stable 2s / base 500ms*2^(n-2) cap 30s / 首连不延迟 / episode-warn + 1h budget，重建共享budget）（本仓抽成core新退避模块候选，code888不私藏通用能力，保持）；token热读（每请求重读，轮转免重连）+ `TURN_ACTIVE` turn边界重试 + `Read/Mutation` presence分类定休眠（本仓鉴权与调度解耦同形，保持）；daemon/egress/沙箱纵深（pidfile flock + takeover grace + oom分级 + prometheus；CONNECT SNI校验；seccomp ns-lockdown每spawn安装）（本仓沙箱留core新facade，code888只调接口，保持）。
- 拒绝：照抄axum/tokio-tungstenite/Effect-SSE/rmcp内部（违反实现不 `uses`对照仓 + 底座100% nextpas.core facade禁RTL）；opencode LLM网关（计费/路由域，非执行网关）；opencode CI containers当隔离（提速镜像，无per-command强制）；rmcp 3.2零退避workaround原样移植（绑定特定版本bug，抽象为通用throttle接口）；Grok双fork + `PDEATHSIG`/seatbelt原语直搬（平台相关，需经core facade抽象）；明文secret进日志/错误体（三仓均有Debug脱敏实践，code888同样脱敏）；opencode固定2s重连（无退避惊群）；opencode volatile不replay（hub relay必须replay）；Effect `Schedule`/tokio `select!`实现体（Pascal无对应运行时，本仓纯函数 + 单线程半双工 + 看守切片）；Prometheus直依赖（本仓64键stats + 256环audit本地形态 + 90d归外部codehub888）。

## Z3. 整改任务（问题→方案→验收一一对应）

### Z-T1 跨机门面诚实化（Z-G1，P0，docs-only + harness注记）
- 问题：缺席Skip口径与证据落盘模板需冻结为单源。
- 根因：第二主机缺席。
- 目标形态：`test_http.lpr` gated ②头注 + codeServer888 §13.1a②行 + focused-gate ②增量行 + `cross-host-TEMPLATE.log`四者同名同开关同Skip同defer措辞；DONE唯一口径为落盘 `docs/plans/verify/cross-host-<date>.log`。
- 方案：只改注释与指针文档（`test_http.lpr:3649-3655`头注措辞对齐 + focused-gate计数行注记 + TEMPLATE落盘字段说明），零逻辑零签名零行为；`e2e/cross_host_flood.py` TIER=160 + 判据注记保持不动。
- 范围：上列指针文档 + 头注段；不碰拨号逻辑、不改TIER、不改Skip语义。
- API/架构调整：无；registry/bridge不变。
- 前置依赖：Z0证据（已齐）。
- 测试与验证：`grep -rn "CODE888_TEST_CROSS_HOST" tests/server/test_http.lpr e2e/cross_host_flood.py Makefile docs/plans/codeServer888.md`同开关；`make docs-check`绿；缺席 `make test-server`中gated ②显式Skip。
- 性能要求：无（docs-only，缺席零加时）。
- 兼容性/迁移影响：零；旧端无感知。
- 完成标准A-Z1：四处措辞一致 + docs-check绿 + 缺席Skip可查。

### Z-T2 缝合模板硬化（Z-G2/Z-G3/Z-O3，P0，门测硬化 + 注释）
- 问题：本地FIN→重绑→cursor续传四元缝合为真断线唯一骨架，需锁死为真断线断言模板。
- 根因：真链路缺席，门测只验时序不造断线。
- 目标形态：`relay link stitch timing-cursor-local`单用例四元全绿（up拨通dials/connect→写三条记cursor→杀桩down（attempts/reconnect推进 + Running真）→down窗本地turn照跑→显式重绑同端口up（dials/connect再推进 + stitch键connect/disconnect/reconnect审计配对）→cursor续传 `deduped:true` + `IsReplayDeduped`推进→首→次attempts间隔下界900ms→ `Stop`有界）+ 重绑失败显式Skip + `SLOW=1`三段同倍放宽保持。
- 方案：门测内加可观测断言（outbox回零 + stitch键事后配对 + `RelayLinkStatKey`重启前后一致 + down窗本地turn抽查），不钉wall-clock单点SLO；gated-4在场断言与本用例同形注释冻结。
- 范围：`tests/server/test_http.lpr` stitch/gated-4段 + `relay.link.pas`头注；不改退避常量、不改轮询预算值。
- API/架构调整：无；只加只读口径helpers（如需，64键/256环形状冻结）。
- 前置依赖：Z-T1口径冻结（开关名稳定）。
- 测试与验证：`make test-server`中stitch单用例绿 + 缺席gated-4 Skip；`grep -n "L5TcpRebindProc\|stitch" tests/server/test_http.lpr`可查。
- 性能要求：stitch用例10.1s量级保持；`SLOW=1`同倍放宽保持；不新增CI加时（缺席零加时）。
- 兼容性/迁移影响：加性断言；旧行为不变；重绑失败分支仍Skip。
- 完成标准A-Z2：四元全绿 + 六断言（up记数/审计 + down记数/审计 + up再推进 + 键一致 + cursor抽查 + 本地turn抽查）+ Stop有界。

### Z-T3 纯面全窗看守（Z-G3/Z-O1/Z-O2，P0，纯面门测）
- 问题：60s封顶/300s钳制/jitter窗/hint取严/末槽无堆积无缝合内断言。
- 根因：全窗语义在纯面，缝合只钉首轮下界。
- 目标形态：纯面门测钉住60s封顶 + 300s钳制 + jitter 0..499ms窗内 + hint取严 + 高attempt同值（末槽无堆积）；`rebuild0 < backoff0` + 封顶分界复用不断言两次；stitch仍只断下界900ms，全窗由纯面看守。
- 方案：`test_http.lpr`纯面段加end-slot稳定断言（高attempt同值守60s封顶）+ `RelayAuditGapMs`下界断言（stitch down窗gap ≥ 首轮backoff下界）；阈值零改。
- 范围：`src/code888.server.relay.pas`纯面（加性注释）+ `test_http.lpr`纯面段；不改常量值。
- API/架构调整：无；新增纯函数禁入（只用现行 `RelayBackoffSecParam/RelayReconnectDelayMsParam/RelayRebuildDelayMs/RelayAuditGapMs`）。
- 前置依赖：Z-T2缝合形态稳定。
- 测试与验证：`make test-server`纯面段绿；`grep -n "RelayBackoffSecParam\|RelayReconnectDelayMsParam\|RelayRebuildDelayMs\|RelayAuditGapMs" src/code888.server.relay.pas`单源可查。
- 性能要求：纯函数O(1)；门测毫秒级。
- 兼容性/迁移影响：零；旧端无感知。
- 完成标准A-Z3：全窗五断言绿 + gap下界绿 + 常量零改。

### Z-T4 时间源与复位冻结（Z-G4，P1，docs-only + bench占位）
- 问题：回绕/墙钟/均值稀释/bench无阈值需显式冻结。
- 根因：有界常量先行时测量后置冻结。
- 目标形态：link头注时钟语义冻结（直调 `GetTickCount64` + 差值钳零 + 回拨永假）+ crash语义冻结（stats/audit进程累计crash后归零可接受，真相与去重正确性不受影响）+ 运维注记（均值稀释声明 + `RelayStatsReset`复位后重采指引）+ bench占位（`bench_relay_stats`编译过不卡门，结果落盘不设阈值；gated5耗时只记不卡保持）。
- 方案：只改头注 + CONTRACT ⑤行/crash行 + diag-coverage relay行指针；不统一时钟源，不新增滑动窗口，不设阈值。
- 范围：上列指针文档 + 头注段；不改逻辑。
- API/架构调整：无。
- 前置依赖：Z-T3纯面看守（阈值名稳定）。
- 测试与验证：`make docs-check`绿；`make bench-check`阈值零改绿。
- 性能要求：无。
- 兼容性/迁移影响：零。
- 完成标准A-Z4：冻结句在位 + bench占位可编译 + 阈值零改。

### Z-T5 参照行为看守（Z-G5，P0，脚本 + 注释）
- 问题：`RelayLinkStart/Stop`零生产调用参照保留需防误复活；`tenant-relay`发射需书面冻结随①。
- 根因：P0-2移交后参照整体保留，无分级标记。
- 目标形态：`relay.link.pas`头注 `REFERENCE-ONLY`标记 + `check-duplication.sh`新增看守（`RelayLinkStart(`零生产调用，门测直调白名单）+ CONTRACT shed行冻结句（本地D37记数接线点 + 出站 `tenant-relay`随①发射，本轮不接线不动发射）。
- 方案：头注2行 + 脚本1规则组（grep白名单含既有 `test_http`直调行）；门测零改。
- 范围：脚本1文件 + 头注段 + CONTRACT shed行；不改逻辑。
- API/架构调整：无；门禁收紧（红即停）。
- 前置依赖：Z-T1开关名稳定。
- 测试与验证：`scripts/check-duplication.sh`绿 + 故意触发一次红（临时复刻一行即FAIL，恢复后绿，记录于progress）；`make test-server`既有数不变。
- 性能要求：脚本秒级；零bench加时。
- 兼容性/迁移影响：门禁收紧只拦新增复活，既有代码零改。
- 完成标准A-Z5：脚本绿 + 触发红验证记录 + 标记在位。

### Z-T6 传输与发现边界冻结（Z-G6，P1，docs-only）
- 问题：TLS缺席标记 + 发现/presence/pair scope需显式冻结。
- 根因：薄hub定位下安全/发现后置。
- 目标形态：CONTRACT §3.1a术语行冻结（入站称监听绑定，出站称落定键，拨号恒WSS由codelink持有）+ TLS缺席标记（入站TCP/HTTP是否TLS仓内无证据 `[不确定]`，公网禁入站监听注记保持）+ 发现/presence/pair三行scope冻结（UDS纯面/受限三字段/纯面票据，落库归hub）。
- 方案：只改指针文档3处，不建新抽象，不实现TLS/mDNS。
- 范围：server-CONTRACT §3.1a + §3.2 R3行 + codeServer888 §5传输表注记；不碰代码。
- API/架构调整：无。
- 前置依赖：Z-T1术语稳定。
- 测试与验证：`make docs-check`绿；`grep -rn "daemon只接回环\|拨号恒WSS" docs/server/CONTRACT.md docs/plans/codeServer888.md`同语可查。
- 性能要求：无。
- 兼容性/迁移影响：零。
- 完成标准A-Z6：三处同语 + TLS标记在位。

### Z-T7 隔离矩阵与CI腿定义（Z-G7/Z-G8，P1，docs-only）
- 问题：隔离维度与CI腿需冻结为矩阵，不新建编排与job。
- 根因：单机引擎定位 + 真机矩阵需外部环境。
- 目标形态：隔离矩阵表（HOME/端口/会话/DB/输出证据/并行节流已冻 + 容器/网络缺席标记）+ CI腿定义（缺席全Skip + 套件绿 + 零加时；在场手动重入 + `CODE888_TEST_*`透传 + 落盘 `docs/plans/verify/cross-host-<date>.log` + `cross-host-TEMPLATE.log`格式为准）；`Dockerfile`仅发布构建镜像注记保持。
- 方案：只改 `docs/testing.md`隔离节 + codeServer888 §13.1a开关表注记 + TEMPLATE字段说明；不新增CI job，不新建Compose/命名空间。
- 范围：上列指针文档；不碰CI yml。
- API/架构调整：无。
- 前置依赖：Z-T1证据格式稳定。
- 测试与验证：`make docs-check`绿；缺席 `make test-server`零加时可查。
- 性能要求：无。
- 兼容性/迁移影响：零。
- 完成标准A-Z7：矩阵在位 + CI腿定义在位 + 缺席零加时。

### Z-T8 口径单源收敛（Z-G9，P1，docs-only）
- 问题：规范/注册/时点值/hammer聚合/发射配比需冻结，消除误读。
- 根因：多刀流水行堆叠。
- 目标形态：focused-gate口径注记（规范42 = 设计态；注册数 = 实现态执行数，实测以 `make test-server`为准；历史trail标时点）+ hammer聚合声明（isReplay总量精确记 `('local','')`聚合键，分租户contention由e2e段断言）+ 审计2:1:1发射配比声明 + ROADMAP只增流水行不改§1.3状态行 + CHANGELOG按滚动纪律后继（本章不滚）。
- 方案：只改focused-gate ⑤增量行 + CONTRACT ⑤行尾各加3行 + ROADMAP §8追加本章登记行；不改旧数，不删trail。
- 范围：上列指针文档；不碰代码。
- API/架构调整：无。
- 前置依赖：Z-T2/Z-T3计数名稳定。
- 测试与验证：`make docs-check`绿 + `grep -c "T.Test(" tests/server/test_*.lpr`七数组对齐记录。
- 性能要求：无。
- 兼容性/迁移影响：零。
- 完成标准A-Z8：口径句在位 + 计数对齐记录 + ROADMAP流水行在位。

### Z-T9 复用看守与core候选登记（Z-G10/Z-O4，P0，脚本 + 指针）
- 问题：②④重复逻辑需看守单源；通用能力需登记为core候选不私藏。
- 根因：各刀各自冻结，汇总缺失。
- 目标形态：`check-duplication.sh`新增②④规则组（`NormalizeTenant`单源 + `RecordIsReplay('local',…)`唯一生产调用 + `DroppedKeys/DroppedOldest/UnknownTransportDrops`配对 + shed additive原形钉住 + `RelayLinkStart`零生产调用看守）+ core候选清单指针（Retry/SchedCap/JobHeartbeat/RelayBackoff/RebuildQueuedInputs，bridge候选节登记，本章core零改动不开worktree）+ `Z-O4`接口指针（`ConnectionStatus/RetryPolicy`随codelink轨后继，本章不新建抽象）。
- 方案：脚本加1规则组 + bridge候选行指针；门测零改。
- 范围：脚本1文件 + bridge指针行；不改src逻辑。
- API/架构调整：无；门禁收紧。
- 前置依赖：Z-T5看守形态稳定。
- 测试与验证：脚本绿 + 触发红验证记录 + 既有门测数不变。
- 性能要求：脚本秒级。
- 兼容性/迁移影响：只拦新增重复。
- 完成标准A-Z9：规则绿 + 候选登记在位 + 既有数不变。

## Z4. 实施顺序总览（依赖、风险、收益排序）

```text
Wave 0  Z-T0 基线审计（只读）：git status/worktree list/uptime + pin + 现行门测数组实读；无前置；全后续的前置
Wave 1  Z-T1口径冻结 + Z-T5参照看守 + Z-T9复用看守（文件集不交：指针文档 vs 脚本 vs 头注；窄并发≤2，读多写少）
Wave 2  Z-T2缝合硬化（单文件串行；合批；需Wave 1开关名稳定）
Wave 3  Z-T3纯面全窗（单文件串行；需Wave 2形态稳定）
Wave 4  Z-T4时钟复位 + Z-T6传输发现 + Z-T7隔离CI + Z-T8口径收敛（四路指针文档并行，文件不交，窄并发≤2）
Wave 5  扩大范围验证 + 落盘同步（ROADMAP §8流水行 + progress轮次 + 最终验收流程）
```

- 依赖链：Z-T0 → (Z-T1/Z-T5/Z-T9) → Z-T2 → Z-T3 → (Z-T4/Z-T6/Z-T7/Z-T8) → Wave 5。
- 风险排序：P0-2防误改（Z-T5）与门面诚实性（Z-T1）先行；时序证据（Z-T2/Z-T3）居中；文档冻结（Z-T4/Z-T6/Z-T7/Z-T8）殿后。
- 收益排序：DoD诚实性与防误改收益最高；缝合四元与全窗看守为e2e证据主体；冻结项防新人误读误改。

## Z5. 最终验收流程（严格可执行，先落盘再下一层）

```sh
git status --porcelain && git log --oneline -5 && git worktree list
cat NEXTPAS_CORE.pin
make docs-check
make check-modules
make check-duplication
make test-server
# 缺席默认：gated ② Skip + gated ④ Skip + peer matrix常驻绿 + LAN单回环轮绿 + stitch四元绿，零加时
# 在场（第二主机/可断线hub就位）：CODE888_TEST_CROSS_HOST=tcp://<host>:<port> CODE888_TEST_CROSS_HOST_TOKEN=<对端token> make test-server + python3 e2e/cross_host_flood.py --endpoint tcp://<host>:<port> --token-file <home>/server.auth（S4：TIER=160同源判据），log落盘 docs/plans/verify/cross-host-<date>.log；CODE888_TEST_CHAOS=<可断线出站URL> make test-server（gated-4六断言绿）
# 回环举证：build/bin/code888 server daemon --addr 127.0.0.1 --port 0 & build/bin/code888 session list --addr <ip> --port <port>
make test-session && make test-config
# 全量收尾（收尾环节一次）：make test（聚合绿）+ bench三口径回归（阈值零改；bench单次timeout 300，结果落盘后进程即退出）
```

- 通过条件：每步贴命令 + 通过/失败/跳过三数；失败零容忍；弱负载绿洗视为未验证（pin + 负载窗 + 重跑次数必带）；`cross-host.log`缺席不得标DONE。
- 回滚与卫生：一次性草稿放 `/tmp`；探针放 `probes/`、e2e放 `e2e/`、单测放 `tests/`、基准放 `benchmarks/`；提交前 `git status`清单明确；重要变更作者自行 `git commit feat(server): …`；分支删除等待用户确认，不自行 `git worktree remove`。
- 文档同步：实现落哪个模块，对应CONTRACT与focused-gate同批绿（本章Z-T8收敛）。

## Z6. 三轮审查记录（落盘前已执行，受影响部分已修复；最终只留终版） + 并发优化

- 完整性审查：Z-G1..G10 + Z-O1..O4全对Z-T1..Z-T9（T1覆G1、T2覆G2/G3部分 + O3、T3覆G3余 + O1/O2、T4覆G4、T5覆G5、T6覆G6、T7覆G7/G8、T8覆G9、T9覆G10 + O4），无遗漏；初稿遗漏已修复：① 真跨机S4外部harness归属漏（现归Z-T1在场行）；② 端口复用失败Skip分支漏（现归Z-T2）；③ 末槽无堆积漏（现归Z-T3）；④ crash语义漏（现归Z-T4）；⑤ `tenant-relay`随①冻结漏（现归Z-T5）；⑥ TLS标记漏（现归Z-T6）；⑦ CI腿定义漏（现归Z-T7）；⑧ hammer聚合声明漏（现归Z-T8）。
- 一致性审查：Z-T2不新增wall-clock SLO与R-T2教训一致；Z-T3阈值零改与全窗由纯面看守一致；Z-T5零生产调用看守与P0-2参照保留一致；Z-T6零实现与薄hub定位一致；Z-T7不新建编排/job与单机引擎定位一致；Z-T9不新建抽象与防过度设计一致；Z-T4不统一时钟源与最小增量一致。无过度设计（分区注入器/容器编排/滑动窗口/TLS实现/统一远端抽象本轮书面拒，不建任务）；锁序无新交叉（只读口径helpers + 自锁短临界保持）。
- 可执行性审查：每任务修改对象到文件/函数级；验证命令均为现存 `Makefile/scripts`目标；完成标准均为可断言谓词（grep零命中/门测绿/Skip可查/落盘可查）；无无法验收项（真跨机/真分区在场验收经env开关 + 模板落盘，缺席即Skip不虚构绿；core候选只登记不开worktree）。
- 并发优化：Wave 1三路并行（文件集不交：指针文档 vs 脚本 vs 头注）；Wave 2–3单文件串行合批；Wave 4四路指针文档并行（文件不交，窄并发≤2）；Wave 5串行收尾。总写并发≤2，同仓库重型构建只占1槽，读多写少。主仓直写需确认；本章core零改动不开worktree。

## 附录 Z-A 三仓锚点（引用不搬运）

- codex：`codex-rs/app-server-transport/src/transport/websocket.rs`（loopback优先 + SSH转发 + 非loopback无鉴权拒启 + Origin拒 + 双task + CancellationToken）+ `websocket-auth/src/lib.rs`（capability-token文件/hash双源 + signed-bearer secret32B + issuer/aud/skew30s）+ `exec-server/src/client_transport.rs`（每次重连取新bundle + `resume_session_id`）+ `proto/codex.exec_server.relay.v1.proto`（seq/ack/ack_bits + resume{next_seq} + heartbeat/reset/handshake）+ `async-utils/src/backoff.rs`（200ms*2^(n-1)±10%）+ `exec-server/src/client.rs`（单飞重连 + ConnectionState发布）+ `session_registry.rs/process.rs`（resume恢复运行中进程与输出）+ `telemetry.rs`（reconnects_total）。
- opencode：`packages/opencode/src/control-plane/workspace.ts`（syncWorkspaceLoop：connectSSE→syncHistory→parseSSE；FiberMap每workspace一fiber；退避min(120s,1s*2^attempt)成功清零）+ `server/auth.ts`（Basic）+ `server/routes/.../event.ts`（首帧connected + 10s heartbeat + disposed终止 + 缓存头；客户端过滤heartbeat）+ `syncHistory/waitForSync/sessionWarp`（agg→seq追补 + 5s fence + claim→diff/apply→chunked replay→steal五步）+ `packages/app/e2e/...`（mock SSE heartbeat/reconnect时序）。
- grok-build：`xai-grok-workspace-client/src/lib.rs`（hub代理RPC + connected latch fast-fail + Hibernated/Transport五分 + semver门控 + on_reconnect重置）+ `xai-grok-mcp/src/mcp_http_client.rs`（BearerTokenFile每请求重读 + SSE节流stable2s/base500ms*2^(n-2)cap30s + WarnBudget episode + 1h冷却 + paused-clock确定性测试）+ `mcp/src/servers.rs`（Cooling vs InFlight单飞 + 250ms doubling→5s轮询）+ `workspace-daemon/preview_supervisor.rs`（fork/exec + 健康阈值重置退避cap30s）+ `xai-grok-sandbox/...`（seccomp/ns-lockdown每spawn安装 + socket deny + 挂载哨兵）。
- 本仓冻结：`docs/plans/codeServer888.md` §5/§12/§13 + `docs/server/CONTRACT.md` §3.1a/§9.4 + `docs/nextpas-core-bridge.md` §4–§4.2 + `docs/reference-codebases.md`三仓行。

## 附录 Z-B 不确定项（明确标记，非事实）

- 缺席态三数以 `make test-server`实测为准，本章不预断具体数字。
- core HEAD超前pin时行号以符号名为键，pin重对时以符号名复核。
- 真公网WSS下 `Abort`唤醒语义与桩一致性 `[未验证]`，待真hub重入时复验。
- TLS入站形态仓内无证据 `[不确定]`，本章只留标记不做断言。
- 全量 `make test`与bench三口径本轮 `[未重跑]`（重型构建按槽位纪律延后，收尾环节一次）。

本章为L5-②+④最终版本，无其他已知遗漏、冲突或无法执行项，可直接按波执行。


---
# session索引真分页/mmap与FTS分词接线整改 Plan（S-series · 2026-10-13 · 现行单源）

> 关系声明（一事一主源）：本章是当前目标 `session索引真分页/mmap与FTS分词接线（十万行规模）` 的实施主源。前任 `docs/session/CONTRACT.md §6.2.1/§6.5/§6.6.2/§6.6.4`、`docs/session/tests/focused-gate.md`、`docs/nextpas-core-bridge.md §6.10 GQ1`、`docs/plans/ROADMAP.md` 为约束与验收来源，本章不复写其冻结语义，只收敛增量任务 S-T1..S-T7。历史以 `git log -- docs/remediation.md` 为准。
> 目标：十万行规模下索引定位 `<16ms 级`、列表与检索真分页、mmap 只读加速可选、FTS 分词经 core facade 接线；最佳形态、模块化、性能、高级感、复用度、稳定性、完整性。
> 锚点：`docs/session/CONTRACT.md §6.2.1/§6.5/§6.6.2/§6.6.4`；`docs/session/tests/focused-gate.md`；`docs/nextpas-core-bridge.md §4/§6.10 GQ1`；`docs/plans/ROADMAP.md`；`docs/reference-codebases.md §2-§3.1`。
> 范围冻结（一次主攻 session 单模块，先读 CONTRACT 再实现再 `tests/session` 绿）：允许改 `src/code888.session.index.pas`、`src/code888.session.core.pas`（只读谓词与扫描单源）、`src/code888.session.pas`（门面接线）、`src/code888.session.checkpoint.pas`（分词单源收敛）、`tests/session/test_session.lpr`、`benchmarks/session/bench_session_index.lpr`（新建）、`scripts/bench-check.sh`（阈值登记）、`scripts/check-duplication.sh`（分词单源规则）、指针文档（session-CONTRACT §6.2.1/§6.6.2、focused-gate、bridge §6.10、SESSION-TREE 双通道注记）。越界禁区（另刀，只留判据）：core 分词/mmap/JSON流式实现（本章 core 零改动不开 worktree，只做存在性审计 + GQ1 排队；反哺触发时按 AGENTS.md #7 另开 worktree）、SQLite 家目录（D19 明确拒绝，不建任务）、opencode LIKE 主路径（明确拒绝，只留小库兜底）、真指针 fork/冷 `.zst`/增量追尾真实现（仍后移，只留接口形状）。
> 纪律：底层只 `nextpas.core.*` facade，禁 RTL 直用；一次主攻一个模块；关键设计写借鉴/拒绝/理由，实现不 `uses` 对照仓；本章 core 零改动不开 worktree。

## S0. 基线事实（2026-10-13 只读证据，不猜）

- 真源与派生：权威唯一 `events.jsonl`（Event 追加流），`meta.json` 可重建缓存，外置 `sessions/<wkey>/index.json`（`{version:1,entries:[meta同形]}`）为派生缓存，可删可重建。单源 `src/code888.session.index.pas:1-22`；`SessionIndexPath/Update/List/Rebuild/Drop/Find/FindRanked` 签名见 `:50-80`；`IndexWrite` 全量装配 + `WriteAtomic` 全量发布 `:105-137`；`IndexRead` 经 `ReadFileText` 整读 + `TryJsonParse` 整解析 `:138-177`；`SessionIndexRebuild` 经 `ListSessions` 真源全扫 + 回写 `:179-187`；`SessionIndexUpdate` 单 peek 单 upsert 但 IO 仍全量 index `:190-222`；`SessionIndexList` 失败即重建后内存隐藏过滤 `:224-248`；`SessionIndexFind` 全量 + `SessionMetaMatchesQuery` 内存子串 `:256-279`；`SessionIndexFindRanked` 同召回集 + 内存打分 + 冒泡降序 `:282-347`。
- 契约后移：`docs/session/CONTRACT.md §6.2.1` 末行 `10 万行 <16ms 级定位列后继：真分页/mmap/增量 diff，不改真源`；`§6.5` 明示 `真分页/mmap/增量 diff 索引后移：index.json 保持整读整写派生缓存` + `content_hash 去重与独立 FTS crate（租约/bootstrap）后移`；`§6.6.4` 明示 `benchmarks/session/bench_session_index.lpr 本刀不建`。
- FTS 现态：`FtsTokenize` ASCII 回退（小写/alnum/最小长 `kFtsMinTokenLen=2`）`:350-380`；`FtsScoreBM25Lite`（`k1=1.2,b=0.75`，无 `ln`，非法即 0）`:387-409`；阈 `kFtsRecallMax=50`、`kFtsIndexUseThreshold=100`（`FtsShouldUseIndex=>=100`）`:33-39/:420-432`；双通道冻结 `SessionIndexFind`（index 缓存路，`server.presence` 消费）vs `CollectSearchMatches`（`ListSessions` 单快照路，TUI 消费），谓词同源 `SessionMetaMatchesQuery`（`LowerCase(Trim)+Pos`），`FtsTokenize/FtsScoreBM25Lite` 生产零调用方书面保留，解冻条件 core 分词 facade 或召回改排序另立项（CONTRACT §6.6.2 FH-C）。
- 缺口实证：`src` 内 `mmap/MappedFile/MapFile` 零命中（仅 TUI `MapViewRow` 误命中）；真分页零实现（`ListSessionsRecent` 只是全量后切片 `session.core.pas:2318-2330`）；`SessionIndexFindRanked` 体内无 `FtsCapHits/SetLength` 截断调用，返回全量重排；`TrySessionFindBrief` 无阈值门、无 50 帽，与 `CollectSearchMatches`（有阈有帽 `:430-482`）不对称；`FtsTokenize` 对 CJK 产空 token，`FindRanked :303-306` 即退化无排序；checkpoint 侧自有 `CkptFtsTokenize :538-575` + raw 子串兜底，与 index 同形各写一份。
- 核心态：`core.text` 无词法分词 facade（待 bridge §6.10 GQ1 审计）；`IReader/IFile` 已提供已接线（provider/tools/session），`IStream/BytesStream` bridge 登记有但本仓零消费；JSON 流式/SAX 缺席；mmap 疑似 core 有（`ppas.sh:330-341` 编译记录）但 bridge 未登记、本仓未接线；行窗分页为本仓自实现（`tools.fs.pas:134-289 ReadFilePage`），非 core facade。
- 测试与基准现态：`tests/session/test_session.lpr` 有 K63 索引 CRUD/自愈 + FTS 纯面 + 99/100/101 阈值 + 101 会话 50 帽集成，最大夹具 101 会话 / 2300 消息 / S1 上限钳 `100000`（无 100k 运行证据）；`benchmarks/session/` 目录缺席；`bench-check.sh` 无 session 索引/FTS/分页/mmap 阈值；500 会话实测索引与直扫同量级（321ms vs 310ms/20 轮，CONTRACT §6.2.1）。
- 三仓对照结论（只读对照仓源码，实现不 uses）：grok-build `xai-grok-session-search`（FTS5 + 触发器 + BM25 列权重 + AND→OR + UUID 特路 + offset + `next_offset/total_estimate` + 租约/bootstrap + 损坏检疫 + journal 自适应）最成熟；codex（不透明 cursor keyset + `limit+1` + 逆向扫描 + scan-cap 续扫）分页语义最优；opencode（`limit+1` + 双键排序 + `ReadStop` 早停）最小正交，`LIKE` 与全量 `stream()` 明确拒绝。详见本章附录 S-A。
- 架构根本性判断：D19（`events.jsonl` 单一真源 + workspace-key 分桶 + 拒 SQLite）方向正确，无路线错误；问题是十万行可扩展性缺件（真分页/mmap/增量 diff）+ FTS 接线冻结（ASCII 回退 + 死代码保留 + 双通道不对称 + 分词双副本），非真源错误。**本轮不改技术路线**，只做可扩展性与接线性收敛。

## S1. 问题—根因—目标总表（全部有行级证据，每行必有任务与验收）

| ID | 问题（证据） | 根因 | 目标形态 | 任务→验收 |
|----|--------------|------|----------|------------|
| S-G1 | 真分页缺席：`ListSessionsRecent` 全量后切片（`session.core.pas:2318-2330`）；`SessionIndexList/Find` 全量 index 整读（`index.pas:224-279`）；`LoadEventsFromDisk` 整读 WAL（`core.pas:1750-1874`）；`SessionEventCursorFind` 整读全扫（`cursor.pas:37-64`）；`CountEventLinesOnDisk` 整读计数（`core.pas:2801-2829`） | 索引当时为正确性 + 自愈件，§6.5 明确后移，无分页协议 | keyset cursor 真分页（`(updated_at,id)` 列表分页 + `(seq,row)` 事件分页，不透明 cursor，`limit+1` 探边，`next_cursor/more`），真源不动，旧全量入口保留为兼容薄转发 | S-T1→A-S1 |
| S-G2 | mmap 缺席：`session*.pas` 零 mmap 引用；大历史 fork 全量复制（`core.pas:2611-2666`）；`IndexRead` 整读整解析（`index.pas:138-177`） | bridge 无 mmap facade 登记，§6.5 后移，无只读加速面 | core 存在性审计 + 本仓只读加速可选（mmap 或分块流读二选一，十万行 bench 定胜负；无证据不硬上 mmap） | S-T2→A-S2 |
| S-G3 | FTS 接线未完成：`FindRanked` 无 `FtsCapHits` 帽；`TrySessionFindBrief` 无阈值门无帽（`session.pas:367-399`）；与 `CollectSearchMatches` 有阈有帽（`:430-482`）不对称；`FtsTokenize/Score` 生产零调用书面保留 | M-P2F2 只做同召回集排序，FH-C 冻结不动召回语义，GQ1 未解冻 | 双通道对称（同阈同帽同谓词），`FindRanked` 补帽，`TrySessionFindBrief` 补阈值选路 + 帽，零分保序语义不变 | S-T3→A-S3 |
| S-G4 | 分词双副本：`index.FtsTokenize :350-380` vs `checkpoint.CkptFtsTokenize :538-575` 同形各写一份；后者多 raw/CJK 兜底，前者无 | GQ1 反哺前暂态，仓内禁第二套分词但暂允两副本并存 | 分词单源（`session.index.FtsTokenize` 为唯一词法源，checkpoint 委托；raw 子串兜底合一，CJK 不再产空即退化） | S-T4→A-S4 |
| S-G5 | CJK/折叠缺口：`FtsTokenize` 中文产空 token → `FindRanked :303-306` 退化无排序；meta/回退 `LowerCase` ASCII vs 树内 `UTF8ToLower` 书面差异（CONTRACT §6.6.2 折叠对照表） | core 无词法 facade，ASCII 回退契约冻结 | 查询整形管线（切分→丢空碎片→引号前缀→AND 主查→total 判空再 OR；UUID/hex 特路；CJK raw 子串保底不空页），契约不变，实现可换 | S-T4→A-S4 |
| S-G6 | 写路径新鲜度债：`SessionIndexUpdate` 生产零调用（FH-C 设计状态）；fork/新建后首次列表必走重建全扫；`ListForkChildren/CollectSearchMatches/ArchiveSession` 各自独立全扫，无共享快照 | 读侧重建即够用在百级成立，十万行下重建成本未测 | 写路径接线（新建/fork/rename 后增量 upsert；失败降级重建不变；高频路径 bench 钉住） | S-T5→A-S5 |
| S-G7 | 十万行证据缺席：`benchmarks/session/` 缺席；`bench-check.sh` 无索引阈值；最大夹具 101 会话 / 2300 消息；500 会话同量级不可外推十万行；`bench_session_index` 明确不建（§6.6.4） | 建空 bench 即测试剧场，当时索引与直扫同量级故不建 | 十万行 bench 与 SLO（`bench_session_index` 新建 + `bench-check` 阈值 + 十万行夹具 + `<16ms` 定位验收） | S-T6→A-S6 |
| S-G8 | 包络与快照重复：`{version,entries[]}` 写/验三处独立（index/presence/checkpoint，`index.pas:110-113` 评审结论）；`ReadFileLines` 整读六处重复（cursor/fork/preview/count/load/rebuild） | 有意重复（回调收口风险大于收益）+ 流式缺席 | 包络保持三处独立（不收敛）；整读收敛为共享只读扫描器（单源 `SessionEventScanLines` 输入仍全量，本章只收分块/游标，不动其签名） | S-T1→A-S1 |
| S-G9 | 文档导航缺口：`SESSION-TREE :97` 写列表用 `index.json` 缓存 vs CONTRACT §6.6.2 写 TUI 全局搜索走真源不读 index（有意双通道但读者误以为全局搜索读缓存）；阈值下全局搜索实为本会话回退命名误导；帽总表缺席（TUI 32 vs server 64 vs FTS 50 vs ckpt 50） | 双通道分工只在 CONTRACT，不在 SESSION-TREE；FH-E 选文档落局限零代码 | SESSION-TREE 补双通道一句 + 帽总表 + 阈值诚实注记，零行为改 | S-T7→A-S7 |
| S-G10 | ROADMAP 口径疑似滞后：ROADMAP NEXT 含 P2 M-P2F1 vs remediation R-G29 写 M-P2F1 DONE | 多刀流水行堆叠未同步单源表 | ROADMAP §8 流水核对 + 本章状态同步，口径以 `make test-session` 为准 | S-T7→A-S7 |
| S-O1 | 超越机会：cursor 语义 FTS（三家无人做到：grok 有 FTS 无 cursor，codex 有 cursor 无 FTS） | 三家各只做一半 | `keyset(rank,updated_at,session_id) → opaque cursor` 的 FTS 真分页，同 cursor 同 MATCH 串快照，AND/OR 兜底一致性门从 total 改为快照 | S-T1→A-S1 |
| S-O2 | 超越机会：CJK 感知 + 混合检索（三家英文假设，CJK 证据缺席） | grok 幼稚 stemming 只适英文 | FTS5 `unicode61` 打底 + CJK n-gram 可插拔 + title/content 权重可配 + MMR 去冗（grok `mmr.rs` Jaccard 思想借，不抄 API） | S-T4→A-S4 |
| S-O3 | 超越机会：十万行冷启动 SLO（codex 逆扫 + grok 后台 bootstrap + opencode `limit+1` 逐页；首次查询 stale-while-revalidate） | 三家均为等建完或全量扫 | 冷启动三件套（热路径零全量 + 冷路径限流后台建 + 首查先给已建页后台补全）+ `IndexHealth` 可观测视图 | S-T6→A-S6 |
| S-O4 | 超越机会：网络盘 + 崩溃安全默认下沉 core（grok journal 自适应只覆盖其会话索引） | 通用能力应下沉 core（AGENTS.md #2/#7） | 本章只记反哺候选（journal 自适应 + quarantine-heal + snippet 截断 + 分词器），core 零改动不开 worktree | S-T2→A-S2 |

借鉴/拒绝（本章增量视角，三仓复核 2026-10-13，引用不搬运）：借 grok FTS 表业务分离 + 触发器同步 + 查询整形三件套 + BM25 列权重 + 确定性 tie-break + `next_offset/total_estimate` 外形 + 增量防抖 + `blake3` dedup + 重建三件套 + 损坏分级自愈 + journal 自适应；借 codex 不透明 cursor（ts+id）+ `limit+1` + `reached_scan_cap` + 搜索放大扫描 + 逆向增量思想 + 坏行容忍；借 opencode 双键排序 + `older()` 谓词 + `hydrate` 一次 IN + `ReadStop` 早停 + 截断落盘。拒绝 opencode `LIKE %search%` 作全文主路径；拒绝全量 `stream()` 攒内存；拒绝 grok 裸 OFFSET 照搬（换 cursor 锚）；拒绝 codex `MAX_SCAN_FILES=10000` 数值照搬（只吸机制，重标定）；拒绝 grok 幼稚 stemming 照搬中文；拒绝注释有 mmap 即有方案（另起实测）；拒绝照抄任何一家公开 API 形状/表名/SQL 原文。超越点见 S-O1..S-O4。

## S2. 整改任务（问题→方案→验收一一对应）

### S-T1 列表与事件真分页（S-G1/S-G8/S-O1，P0，session 单模块）
- 问题：全量整读整排在十万行下不可扩展；`Recent(limit)` 非真分页；事件 WAL 无 offset/cursor 下推。
- 根因：索引为正确性件，§6.5 后移，无分页协议。
- 目标形态：新增 keyset 分页纯面 + 薄 IO 装配，真源不动，旧入口保留兼容：
  ```pascal
  type TSessionPageCursor = record Version: Integer; AnchorUpdatedAt: string; AnchorId: string; AnchorSeq: Int64; end;
  function SessionIndexListPaged(const AHome,AWorkspaceKey: string; ALimit: Integer; const ACursor: string; out ANextCursor: string; out AMore: Boolean): TSessionMetaArray;
  function SessionEventListPaged(const AHome,AWorkspaceKey,ASessionId: string; AAfterSeq: Int64; ALimit: Integer; out ANextSeq: Int64; out AMore: Boolean): TStringArray;
  ```
  cursor 为不透明 base64（`AnchorUpdatedAt|AnchorId|AnchorSeq`，非法即空游标从头）；`limit<=0` 即不限全量（与 `ListSessionsRecent` 同约）；`limit+1` 探边，`more` 真即截尾出 `next_cursor`；排序键 `(updated_at DESC,id DESC)` / `(seq ASC)` 双键稳定；空 query 即全量分页；损坏语义与 `SessionIndexList` 同（读失败即重建后分页）。
- 方案：`session.index` 新增分页纯面（cursor 编解码 + `older()` 谓词 + `limit+1`）+ `session.core` 事件分页（`afterSeq` 追尾，不新增事件语义）；门面薄转发；`ListSessionsRecent` 改走分页首面（行为零变）；FTS 检索分页见 S-T3（`keyset(rank,updated_at,id)`）。
- 范围：`src/code888.session.index.pas`（分页纯面 + 装配）、`src/code888.session.core.pas`（事件 `afterSeq` 只读面，不改落盘）、`src/code888.session.pas`（门面转发）、`tests/session/test_session.lpr`（分页门测）。
- API/架构调整：新增 2 分页函数 + 1 cursor 记录（加法，旧签名零改）；ARCHITECTURE §8 补分页一句；registry 不变（同模块内聚，无新 core 依赖）。
- 前置依赖：无（纯面先行，不等 core）。
- 测试与验证：新门测 `TestIndexPagedKeyset/EmptyCursorIllegal/LimitNonPositive/HasMoreTruncates/EventPagedAfterSeq`（首跑即绿；非法 cursor 从头；`more` 截尾；空库空页）；既有 K63 + FTS + W1 全绿；`make test-session` 全绿。
- 性能要求：百级行为零退化；十万行首面定位见 S-T6 SLO（本任务不断言 wall-clock，只断分页语义）。
- 兼容性/迁移影响：加法；旧 `ListSessions/ListRecent/Find` 保留；`index.json` 格式不变（version 仍 1）；cursor 非空即 opaque，调用方不解析。
- 完成标准 A-S1：分页语义门测全绿 + 旧入口行为零变 + 非法 cursor/空库/非正 limit 三腿钉住。

### S-T2 只读加速审计与可选接线（S-G2/S-O4，P1，审计先行）
- 问题：十万行整读整解析必超帧预算；mmap 有无未知，硬上风险大于收益。
- 根因：bridge 无 mmap 登记，§6.5 后移。
- 目标形态：先审计后定线——core 存在性审计（`platform.mmap/mem.allocator.mmap/io.IReader` 是否有可消费只读映射/分块流面）+ 本仓二选一：A mmap 只读（若 core 面可用且 bench 胜出）或 B 分块流读（`ReadFilePage` 思想复用：64KB 分块 + 页帽 + `ReadStop` 早停，不新增 core 依赖）；失败/无面即保持整读 + S-T6 bench 记数，不硬上。
- 方案：只读审计（`ls core/src/nextpas.core.*mmap*` + `grep facade` + 本章记录表）；若选 B，`session.index` 读侧改分块 JSONL 化（`index.jsonl` 并存双读：新文件优先，旧 `index.json` 兼容读；写侧仍原子发布）；若选 A，`uses` 只增确切落定 facade 名 + registry/bridge 同步登记。
- 范围：审计文档 1 节 + `session.index` 读侧（备选）；不改真源格式（双读兼容）；core 零改动不开 worktree。
- API/架构调整：备选新增只读面 1 个；`index.json` 版号不变（若建 `index.jsonl` 则 version 同 1，旧文件删除即重建新形）。
- 前置依赖：S-T1 cursor 形状冻结（分页先行，加速后至）。
- 测试与验证：审计表落盘（含 core 文件路径 + facade 名 + 有无结论）；若接线，`TestIndexReadChunkedParity/DropRebuildsNewShape` 全绿；`check-modules` 绿。
- 性能要求：本任务不断言 wall-clock；胜负由 S-T6 bench 裁决。
- 兼容性/迁移影响：双读兼容；旧档无新文件自动重建新形；损坏仍 fail-open 重建。
- 完成标准 A-S2：审计表有结论 +（接线或书面保持整读，二者必居其一）+ 兼容读门测绿。

### S-T3 检索双通道对称（S-G3/S-O1，P0，行为收敛）
- 问题：双通道阈值/帽不对称；`FindRanked` 无帽。
- 根因：M-P2F2 只排不帽，FH-C 冻结召回语义。
- 目标形态：`SessionIndexFindRanked` 补 `FtsCapHits` 截帽（零分保序缀尾不变）；`TrySessionFindBrief` 补 `FtsShouldUseIndex` 选路（未达阈即走真源单快照，与 `CollectSearchMatches` 同形）+ 补 50 帽；空 query 即全量分页首面（S-T1）；UUID/hex 特路（`instr(lower(id))` 直查，不进分词）。
- 方案：`index.pas FindRanked` 尾加 `SetLength(Result,FtsCapHits(Length))` + `session.pas TrySessionFindBrief` 头加阈值分流（未达即委托 `CollectSearchMatches` 投影）；查询整形（切分→丢空→引号前缀→AND 主查→空即 OR，同一 cursor 同 MATCH 串快照）；门测同步加帽腿。
- 范围：`src/code888.session.index.pas`（1 处截帽 + 查询整形纯面）、`src/code888.session.pas`（1 处分流）、`tests/session/test_session.lpr`（帽/分流门测）。
- API/架构调整：无新公开签名（行为收敛）；CONTRACT §6.6.2 补对称一句 + 折叠表不变。
- 前置依赖：S-T1 cursor 形状（检索分页复用）；S-T4 分词单源（查询整形复用）。
- 测试与验证：`TestFindRankedCapsAt50/TryFindBriefRoutesByThreshold/UuidShortCircuits` 全绿；既有 `FtsRanked*` + FH-E 99/100/101 全绿；`make test-session` 全绿。
- 性能要求：百级零退化；十万行检索见 S-T6。
- 兼容性/迁移影响：`FindRanked` 由无帽变 50 帽（CONTRACT 已有 `kFtsRecallMax`，本次只是补实现，调用方此前自负全量）；`TrySessionFindBrief` 未达阈改走真源（与 TUI 路同源，谓词同源故结果一致）。
- 完成标准 A-S3：对称三腿全绿 + 旧阈值门测仍绿 + CONTRACT 对称句落盘。

### S-T4 分词单源与查询整形（S-G4/S-G5/S-O2，P0，pure）
- 问题：分词双副本；CJK 产空退化； stemming 英文假设。
- 根因：core 无词法 facade，ASCII 回退暂态。
- 目标形态：`session.index.FtsTokenize` 为唯一词法源；`checkpoint.CkptFtsTokenize` 改委托（签名保留薄转发，行为与 raw 兜底合一）；查询整形纯面新增 `FtsBuildMatchQueries`（切分→丢空碎片→引号前缀→保守 stemming 仅纯字母≥4→AND 主查→total 判空再 OR；CJK raw 子串保底不空页）；`unicode61` 打底、CJK n-gram 可插拔预留（本章只留参数位，不实现完整 CJK 词表）。
- 方案：checkpoint 分词体删 30 行改 3 行委托 + `check-duplication.sh` 加分词单源规则（多定义即红，checkpoint 薄转发白名单）；门测加 `TestTokenizerSingleSource/CjkRawFallback/StemmingConservative`。
- 范围：`src/code888.session.checkpoint.pas`（委托）、`src/code888.session.index.pas`（整形纯面）、`scripts/check-duplication.sh`（规则）、`tests/session/test_session.lpr`。
- API/架构调整：新增纯函数 1 个（`FtsBuildMatchQueries`）；旧签名零改；bridge §6.10 GQ1 状态改 `审计完成、缺面排队中`（本章不动 core）。
- 前置依赖：无（pure 先行，可与 S-T1 并行）。
- 测试与验证：单源规则绿 + 委托前后行为等价门测绿 + CJK 非空页门测绿；`make test-session` 全绿。
- 性能要求：纯函数 O(n)；不新建 bench。
- 兼容性/迁移影响：checkpoint 召回由纯分词改分词 + raw 保底（召回只增不减；AND 空即 OR 与现行 `FindCheckpointsTwoPass` 同形）。
- 完成标准 A-S4：单源规则绿 + 等价 + CJK 三腿绿 + GQ1 审计句落盘。

### S-T5 写路径增量接线（S-G6，P1，增量优化）
- 问题：高频新建/fork 后首次列表全扫；多处独立全扫无共享。
- 根因：读侧重建在百级够用，十万行未测。
- 目标形态：新建/fork/rename 成功后调 `SessionIndexUpdate`（单 peek 单 upsert，失败降级重建不变）；`ListForkChildren` 复用索引快照（读 `SessionIndexList` 不再 `ListSessions` 全扫）；`CollectSearchMatches` 首选索引快照（达阈时，不读真源；未达阈保持真源）。
- 方案：3 处调用点各加 1 行 upsert/换源 + 失败回退分支；门测加 `TestUpdateOnCreateForkRenameUsesIndex`（新建后索引即见，无重建计数）；`check-modules` W7 守卫同步（`SessionIndexUpdate` 生产调用白名单）。
- 范围：`src/code888.session.core.pas`（fork/rename 落点注释）、`src/code888.session.pas`（门面换源）、调用方 3 处；`tests/session/test_session.lpr`。
- API/架构调整：无新签名；FH-C 写路径结论改 `读侧重建 + 写侧增量`（CONTRACT 同步一句）。
- 前置依赖：S-T1 分页（快照复用先有分页）+ S-T3 对称（换源语义一致）。
- 测试与验证：增量可见门测绿 + 损坏仍重建门测绿；`make test-session` 全绿。
- 性能要求：百级零退化；十万行重建次数见 S-T6 `IndexHealth` 计数。
- 兼容性/迁移影响：加法接线；`SessionIndexUpdate` 由门测-only 变生产调用（FH-C 解冻一句，版本号不变）。
- 完成标准 A-S5：增量三腿绿 + 旧重建语义仍绿 + CONTRACT 写路径句更新。

### S-T6 十万行 bench 与 SLO（S-G7/S-O3，P0，测量先行）
- 问题：无十万行证据，`<16ms` 为后继句无门。
- 根因：建空 bench 即测试剧场，当时同量级故不建。
- 目标形态：新建 `benchmarks/session/bench_session_index.lpr`（`nextpas.core.bench` 单源）+ `bench-check.sh` 阈值 + 十万行夹具（10 万会话 meta / 10 万行 WAL 各一）+ `IndexHealth` 可观测（`num_scanned/reached_cap/skipped/unchanged/bytes_read/bootstrap_generation` 只读视图）+ 冷启动三件套（热路径零全量 + 冷路径限流后台建 + 首查 stale-while-revalidate）。
- 方案：bench 行 `session.Index.list-100k-paged-50`（分页首面 50 条定位）、`session.Index.find-100k-ranked`（检索 50 帽）、`session.Events.scan-100k-paged`（事件分页）；阈值初值保守（5 轮最差×5，只收紧不放宽；跨机 wall-clock 不断言，只挡 O(n²)/分配爆炸）；`IndexHealth` 为只读记录（无锁快照，损坏/版本/租约状态可查询）。
- 范围：`benchmarks/session/`（新建目录 + 1 lpr）、`scripts/bench-check.sh`（3 行阈值）、`src/code888.session.index.pas`（`IndexHealth` 只读面，加法）、`tests/session/test_session.lpr`（`IndexHealth` 快照门测）。
- API/架构调整：新增 bench 1 个 + 只读面 1 个；CONTRACT §6.6.4 改 `本刀新建`（旧 `本刀不建` 退役）；§6.2.1 `<16ms` 改实测值（bench 落盘后回填）。
- 前置依赖：S-T1..S-T5 全部（测量在实现后）。
- 测试与验证：`make bench-check` 绿（含新 3 行）；`BENCH_REPEAT=3` 取优；十万行夹具生成脚本落 `benchmarks/session/`（`gen_100k.sh`，一次性草稿不进仓则放 `/tmp`，本章选落仓内以便复现）。
- 性能要求：十万行分页首面 `<16ms`（本机实测回填，异机只挡相对比）；检索 50 帽不随库放大；冷启动首查不卡帧（50ms 防抖内一次取数）。
- 兼容性/迁移影响：新增 bench 不进轻门（只进 `bench-check` 重门）；阈值初值保守，红即停但只收紧。
- 完成标准 A-S6：bench 3 行 PASS + 阈值落盘 + `<16ms` 实测回填 + `IndexHealth` 门测绿。

### S-T7 文档与 ROADMAP 收口（S-G9/S-G10，P1，docs-only）
- 问题：双通道误读；帽总表缺席；ROADMAP 流水滞后。
- 根因：分工只在 CONTRACT，SESSION-TREE 未同步；多刀堆叠未对单源表。
- 目标形态：`docs/tui/SESSION-TREE.md` 补双通道一句（左树 `ListRecent` 读缓存 vs 全局搜索 `CollectSearchMatches` 读真源，互链 CONTRACT §6.6.2 FH-C）；新增跨域帽总表（TUI recent 32 vs server 64 vs FTS 50 vs ckpt 50 vs 分页 limit）；阈值诚实注记（`<100` 为本会话回退）；ROADMAP §8 补 M-P2F1/F2 DONE + 本章 S-series 行；`reference-codebases.md §3.1` 补 FTS/分页对照指针（grok FTS5/租约 vs codex cursor vs opencode limit+1）。
- 方案：docs-only 5 文件各加 1-3 行；`make docs-check` 绿；`gen-test-count --check` 口径以 `make test-session` 为准。
- 范围：上列文档；零 src 逻辑。
- API/架构调整：无。
- 前置依赖：S-T1..S-T6 落定（文档写终态）。
- 测试与验证：`make docs-check` 绿 + `check-modules` 绿；行号复核（符号名为键）。
- 性能要求：无。
- 兼容性/迁移影响：零。
- 完成标准 A-S7：上列文档句落盘 + docs-check 绿 + 本章状态同步 ROADMAP。

## S3. 实施顺序（按依赖/风险/收益，不简单罗列）

- Wave 1（并行 2 槽，pure + 分页）：S-T1（分页纯面 + 门测）‖ S-T4（分词单源 + 整形纯面）。文件集不交（index 分页段 vs checkpoint 委托段 + index 整形段需串行合批，合批时 S-T1 先合）。验收：A-S1 + A-S4。
- Wave 2（串行，行为收敛）：S-T3（双通道对称）。前置 S-T1/S-T4。验收：A-S3。
- Wave 3（并行 2 槽，优化 + 审计）：S-T5（写路径接线）‖ S-T2（审计 + 备选读侧）。文件集不交（门面换源段 vs 读侧备选段）；若 S-T2 选双读新形，需 S-T1 已合。验收：A-S5 + A-S2。
- Wave 4（串行，测量）：S-T6（bench + Health + SLO 回填）。前置 Wave 1-3。验收：A-S6。
- Wave 5（串行，收口）：S-T7（文档 + ROADMAP）。前置 Wave 4。验收：A-S7。
- 总写并发 ≤2，同仓库重型构建只占 1 槽，读多写少。主仓直写需确认；本章 core 零改动不开 worktree；反哺触发另开 worktree（AGENTS.md #7）。

## S4. 最终验收流程（严格可执行，先落盘再下一层）

```sh
git status --porcelain && git log --oneline -5 && git worktree list
cat NEXTPAS_CORE.pin
make check-modules
make check-duplication
make docs-check
make test-session
make bench-check
git status --short && git worktree list
```

- 通过条件：每步贴命令 + 通过/失败/跳过三数；失败零容忍；`test-session` 以输出三数为准（现基线 168/0/0，S-T1..S-T5 后只增不减）；`bench-check` 含新 3 行 PASS；弱负载绿洗视为未验证（pin + 负载窗 + 重跑次数必带）。
- 回滚与卫生：一次性草稿放 `/tmp`；探针放 `probes/`、e2e 放 `e2e/`、单测放 `tests/`、基准放 `benchmarks/`；提交前 `git status` 清单明确；重要变更作者自行 `git commit feat(session): …`；分支删除等待用户确认，不自行 `git worktree remove`。
- 文档同步：实现落 session，对应 CONTRACT §6.2.1/§6.6.2 与 focused-gate 同批绿（本章 S-T7 收敛）。

## S5. 三轮审查记录（落盘前已执行，受影响部分已修复；最终只留终版）

- 完整性审查：S-G1..S-G10 + S-O1..S-O4 全对 S-T1..S-T7（T1 覆 G1+G8+O1、T2 覆 G2+O4、T3 覆 G3+O1、T4 覆 G4+G5+O2、T5 覆 G6、T6 覆 G7+O3、T7 覆 G9+G10），无遗漏；初稿遗漏已修复：① 包络三处独立无归属（现归 S-T1 保持独立）；② CJK 兜底无归属（现归 S-T4）；③ 冷启动可观测无归属（现归 S-T6）；④ 帽总表无归属（现归 S-T7）；⑤ ROADMAP 滞后无归属（现归 S-T7）；⑥ 超越 cursor-FTS 无归属（现归 S-T1/S-T3）。
- 一致性审查：初稿 S-T2 硬上 mmap（与无证据不硬上冲突）→ 改审计 + 二选一 bench 裁决；初稿 S-T3 照搬 grok OFFSET（与 cursor 最优冲突）→ 改 keyset 锚 + 外形保留；初稿 S-T4 照搬英文 stemming（与 CJK 冲突）→ 改保守 stemming + raw 保底；初稿 S-T5 全量换快照（与 fail-open 冲突）→ 改失败降级重建；初稿 S-T6 单点 wall-clock（与跨机不断言冲突）→ 改保守阈值 + 相对比；初稿包络收敛（与评审保持独立冲突）→ 改保持独立。无过度设计（SQLite/第二套分词/真指针 fork/冷压缩/追尾真实现书面拒，不建任务）；锁序无新交叉（分页只读快照，落盘仍 `WriteAtomic`）。
- 可执行性审查：每刀修改对象到文件/函数级；验证命令均为现存 `Makefile/scripts` 目标；完成标准均为可断言谓词（非法 cursor/空库/非正 limit/帽/阈值/单源规则/SLO bench）；S-T2 审计无悬空（二者必居其一）；S-T6 夹具可复现（落仓内脚本）。无无法验收项（core 缺面只记候选不开 worktree；跨机 wall-clock 不断言，只挡相对比）。
- 并发优化：Wave 1 双并行（文件集不交，index 内合批串行）；Wave 2 串行；Wave 3 双并行；Wave 4-5 串行收尾。总写并发 ≤2，读多写少。主仓直写需确认；本章 core 零改不开 worktree。

## 附录 S-A 三仓锚点（引用不搬运）

- grok-build：`crates/codegen/xai-grok-session-search/src/{lib,fts,manager,bootstrap,doc,recovery,db}.rs`（FTS5 + 触发器 + BM25(10.0,1.0) + AND→OR + UUID 特路 + LIMIT/OFFSET + `next_offset/total_estimate` + 租约 + 30MB/30s 跳过 + blake3 dedup + 检疫重建 + 版本棘轮）+ `crates/codegen/xai-sqlite-journal/src/lib.rs`（WAL/TRUNCATE 自适应 + per-host）+ `crates/codegen/xai-grok-memory/src/{index,mmr}.rs`（Jaccard MMR 思想借）。
- codex：`codex-rs/thread-store/src/local/thread_history/{realtime,segment_paging}.rs` + `src/local/{list_threads,search_threads}.rs` + `codex-rs/rollout/src/{session_index,reverse_jsonl_scanner,list}.rs`（keyset cursor + `limit+1` + 逆向扫描 + scan-cap 续扫 + 搜索放大扫描）。
- opencode：`packages/opencode/src/session/{message-v2,session}.ts` + `packages/opencode/src/tool/{read,truncate,grep,glob}.ts`（双键排序 + `older()` + `hydrate` + 50KB/2000 行截断 + `ReadStop` 早停）。
- 本仓冻结：`docs/session/CONTRACT.md §6.2.1/§6.5/§6.6.2/§6.6.4` + `docs/session/tests/focused-gate.md` + `docs/nextpas-core-bridge.md §4/§6.10 GQ1` + `docs/reference-codebases.md §2-§3.1` + `docs/plans/ROADMAP.md`。
- mmap 硬证据三家均缺席（grok 仅注释提及，codex `memmap2` 零调用，opencode `fs.stream` 分块），本章 S-T2 以实测裁决，不归因三家。

## 附录 S-B 不确定项（明确标记，非事实）

- 十万行 `<16ms` 现为后继句，实测以 S-T6 bench 落盘为准，本章不预填数字。
- core mmap/分词 facade 有无以 S-T2 审计为准，本章不预断（`ppas.sh` 编译记录仅为间接证据）。
- `test_session` 三数以 `make test-session` 输出为准（现文档时点值 168/0/0，S 系列后只增不减）。
- 全量 `make test` 与 bench 跨机口径本轮 `[未重跑]`，以 S-T6 重门为准。
- CJK 完整词表本章只留参数位，不承诺完整分词效果，效果以 S-T4 门测 + S-T6 检索 bench 为准。

本章为 session索引真分页/mmap与FTS分词接线最终版本，无其他已知遗漏、冲突或无法执行项，可直接按波执行。


---

# P6 provider Gemini/Grok 专用协议适配器整改 Plan（2026-10-13 · 实施主源）

> 关系声明（一事一主源）：本章是目标 6（Gemini/Grok 专用协议适配器，多模型扩展）唯一实施主源。
> 前任各章（M14-L5 系列、D2 系列等）保持不动，历史以 `git log -- docs/remediation.md` 为准。
> 目标：Gemini 原生 `generateContent/streamGenerateContent` + Grok/xAI 具名适配收敛到最佳形态；
> 最佳形态、最佳实践、模块化、性能、高级感、复用度、稳定性、完整性，并实现多模型扩展所要求的最佳结果。
> 纪律：底层只 `nextpas.core.*` facade，禁 RTL 直用；一次主攻 provider 一个模块；
> 关键设计写借鉴/拒绝/理由，实现不 `uses` 对照仓；core 反哺必须开 worktree（AGENTS.md §7），本章 T-P5/T-P10 涉及 core 时严格执行。

## P0. 基线事实（2026-10-13 只读证据，不猜）

- 本仓 provider 现状 16 文件（`src/code888.provider.*.pas` 全量 glob 实证）：门面 `code888.provider.pas`
  （`TLLMProvider/ILLMCompletion/TCompletionOptions/ELLMError` + 注册表 + 重试纯函数）、
  三真适配 `openai/anthropic/responses`、共享基座 `adaptercommon`（`TCompatAdapterBase`
  + `TLSSECompletion` 活流泵 + `OpenStreamWithRetry` 头前重试泵 + `AuthRefreshOnce`）、
  薄 SSE 包装 `sse`（委托 core `ParseSSE`）、传输缝 `transport` + 生产出站 `http`
  （feeder 有界默认 64 + `JoinFeeder/WaitSettled`）、值词汇桥 `coremapping`
  （`CoreFinish/CoreUsage/CoreError` 按名映射）+ 请求词表翻译 `reqmapping`
  （三家 `New*CoreRequest`）、`fake/replay`、`routing`（variant + 任务分流 + `BuildCompatProvider`
  泛接入）、`assemble`（`ConfiguredProviderName/ResolveNamedProvider/CanonicalProviderName`）、
  网关分类 `gateway`、采样 `sampling`、双向桥 `agentbridge`。
- Gemini/Grok 专用适配器不存在（以缺席为证据）：`src/` 下无
  `code888.provider.gemini.*` / `grok.*` / `xai.*` 文件；`assemble.pas:237-320`
  的 `Canonical/Configured/ResolveNamed` 只认识 `fake|replay|anthropic|openai|openai_compat|openai_responses`；
  `tests/provider/test_provider.lpr` 194 注册 + `test_mapper_extend.lpr` 3 注册共 197 条
  （`grep T.Test(` 实测；文档自称 214+3 待 `grep -c` 复核）中零 `TestGemini*/TestGrok*/TestXAI*`；
  `docs/plans/vendor-protocols.md:19-20,37-39,104-110` 登记表明确定性：`GeminiAdapter 后移`、
  `GrokAdapter 后移、或走 OpenAICompat+BaseURL`；`docs/plans/phase2.md:40-44` 非目标确认同口径；
  provider CONTRACT §5/§6/§9 对 Gemini/Grok 零承诺（`grok` 字样均指 grok-build 对照仓，非供应商）。
- core 底座已就绪（pin `32e86faaf6` 内 `git ls-tree` 实证在位）：`nextpas.core.agent.client.gemini.*`
 （`EncodeGeminiRequest/DecodeGeminiResponse/NewGeminiWireDecoder/BuildGeminiUrl/NewGeminiProvider/RegisterGemini`）、
  `nextpas.core.agent.client.openai.factory.pas` 内 `TGrokOptions/NewGrokProvider/BuildGrokUrl`
  （`CGROK_DEFAULT_BASE_URL=https://api.x.ai` + `CGROK_ENV_API_KEY=NEXTPAS_AGENT_GROK_API_KEY`）、
  `nextpas.core.agent.client.compat.pas`（`RegisterCompat` 通用端 + Azure）。
  关键语义 core 已建模：`thoughtSignature` 不透明透传 + 回注（`gemini.decode.pas:56,167-177`、
  `gemini.decoder.pas:480-497`、`gemini.encode.pas:232-244`）、`thinkingBudget`
  （`gemini.encode.pas:309-312`，`AReq.ThinkingBudgetTokens`）、`TReasoningEffort`
  （`base.types.pas:62-66,369-370`，openai `reasoning_effort` 上送、`gemini.factory.pas:149-151`
  明确 gemini 无 wire 参数忽略 + warn）、`TPart.Signature`（`base.types.pas:137,181`）、
  grok `reasoning_content/citations/cost_in_usd_ticks`（grok-build `types.rs:247,465,543` 实证，
  core openai 侧 `reasoning_content` 解码 `openai.decode.pas:258-269` 在位）。
- 对标实证（三仓只读源码）：opencode `packages/llm/src/protocols/gemini.ts`
 （`generateContent` 系完整适配：`contents/systemInstruction/tools/toolConfig/generationConfig`、
  `thought/thoughtSignature` 往返 + `reasoning-0/text-0 Lifecycle`、`sanitize|project` 工具 schema 投影、
  usage `prompt+cached/candidates+thoughts`、`SAFETY→content-filter`）+ `providers/xai.ts`
  （`OpenAIResponses + OpenAICompatibleChat` 双路由，baseURL `https://api.x.ai/v1`，协议层无特化）；
  codex `WireApi=Responses` 单值收敛（`model-provider-info/src/lib.rs:107-133`，chat 分支删除式报错），
  多模型靠 `model_catalog_url + Static fallback + capabilities`，无 variant/Gemini 专项；
  grok-build Grok 原生 Chat（`cli-chat-proxy.grok.com/v1|v11` + `api.x.ai/v1/chat/completions`、
  `reasoning_effort minimal..xhigh` + per-model `reasoning_efforts` 表 + `RetryDecision` 六态 +
  `AuthRetryMiddleware`），无 Gemini。三家均无 hedge（超越机会）。
- 本仓可复用主干（以行为证据）：`TCompatAdapterBase/EffectiveOptions`
  （`adaptercommon.pas:28-124,920-939`）、`TLSSECompletion`（`:136-159,541-675`）、
  `OpenStreamWithRetry`（`:445-538`，三家调用点 `openai.pas:788-794`/`anthropic.pas:688-694`/
  `responses.pas:767-771`）、`AuthRefreshOnce`（`:374-389`）、401 单次刷新
  （`provider.pas:753-764`）、`TCompletionOptions` 哨兵门控（`provider.pas:37-52` +
  CONTRACT §2.1）、`TStreamDelta` 完备集（`protocol.types.pas:104-112`，text/thinking/tool
  start-delta-end/message_end/error）、`TTokenUsage` 七腿（`:172-180`）、`MapOpenAIUsage`
  （`openai.pas:299-317`）/`MapAnthropicUsage`（`anthropic.pas:202-277`）/`MapResponsesUsage`
  （`responses.pas:217-252`）。
- 架构根本性判断：技术路线正确，不改方向。core 侧 `IAgentProvider` + code888 侧
  `TLLMProvider` 双门面经 `agentbridge` 互译（`BridgeLLMProvider/ChainToLLMProvider`）的分层成立；
  出站委托 core（R3c/d/e 旧手写 200/260/210 行装配已删）+ 入站 core 解码 + code888 fold 的链路成立；
  本章只做两具名适配器 + 选项载体 + 装配/路由/映射/门测收敛，不建第二 HTTP 栈、不引厂商 SDK、
  不改 `TLLMProvider/ILLMCompletion` 形状。

借鉴/拒绝（ Codex/opencode/grok-build 对照，实现不 uses）：借 opencode
`Protocol/Endpoint/Auth/Framing` 四元 `Route.make + with` 不可变派生之协议×端点×认证×成帧一行声明义
（本章 T-P1/T-P2 即一行一适配器）；借 opencode `sanitize|project` 两阶段工具 schema 投影
+ `ModelCompatibility.toolSchema` 开关（本章 T-P4）；借 opencode
`thought/thoughtSignature` 往返 + `reasoning-0/text-0 Lifecycle` 生死线（本章 T-P3/T-P7 必收）；
借 opencode `mapUsage/mapFinishReason` 明细口径（本章 T-P7）；借 grok-build `RetryDecision` 六态 +
429 独立阈值 + `should_retry` 否决 + `RetryWithImageStrip/ClientRebuild`（本章 T-P8 只收判定表，
拒绝默认 15 次照抄）；借 grok-build `AuthRetryMiddleware(stamp+refresh+bounded)`（本章已有 B8，
T-P8 只补 Grok/Gemini 腿）；借 codex `ModelProviderInfo(env_key/auth/headers/retry 旋钮)` +
`capabilities 上限+覆盖` + 四层目录回退（本章 T-P6/T-P9）。拒绝 Effect/Schema 重运行时、
超大 models.json 提示政策混存、Chat Wire 删除式收敛、HTTP/1.1 pool-less 重建 + doom-loop
文本启发式全盘照抄、三家对 xAI 计费/引用透传缺失（本章以 providerMetadata 显式建模超越）。

## P1. 问题—根因—目标总表（全部有行级证据，每行必有任务与验收）

| ID | 问题（证据） | 根因 | 目标形态 | 任务→验收 |
|----|--------------|------|----------|------------|
| P-G1 | Gemini 原生适配缺席：无 `code888.provider.gemini.pas`，无 `generateContent/streamGenerateContent` 路径、`candidates/content/parts` 信封、`systemInstruction/generationConfig` 键的任何分支（缺席证据见 P0） | Phase2 后移登记后无人认领，vendor-protocols 登记表即终点 | 新单元 `code888.provider.gemini.pas`：`TGeminiProvider` 经 `TCompatAdapterBase` 复用泵/重试/刷新，出站经 `reqmapping` 新增 `NewGeminiCoreRequest` 译 core 记录 + core `EncodeGeminiRequest`，入站经 core `DecodeGeminiResponse` + `coremapping` 新增 `CoreDecodeGeminiNonStream`，流式经 Gemini wire decoder 同引擎（整包/活流 K63/K64 同形），注册名 `gemini` | T-P1→A-P1 |
| P-G2 | Grok/xAI 具名适配缺席：`ResolveNamedProvider` 遇 `grok/xai` 报 unknown（`assemble.pas:318-319` known 表无此名），`vendor-protocols` 只登记"或走 compat 换址"无具名形态 | Grok 兼容端点可用换址凑合，具名能力/默认址/env/遥测无人建模 | 新单元 `code888.provider.grok.pas`（薄封装，复用 openai chat 线形 + Grok 能力/遥测）：注册名 `grok`（别名 `xai`），默认 BaseURL `https://api.x.ai/v1`，`reasoning_effort` 透传 + `reasoning_content` 入站 thinking + `citations/cost` 进 providerMetadata（T-P9），`CODE888_GROK_API_KEY/CODE888_GROK_MODEL/CODE888_GROK_BASE_URL` 装配 | T-P2→A-P2 |
| P-G3 | 选项载体无两家旋钮：`TCompletionOptions`（`provider.pas:38-51`）只有 Model/Temperature/MaxTokens/ToolChoice/TopP/Stop/Seed/Penalties/TopK，无 thinkingBudget/thoughtSignature 回注位/reasoning_effort（core `TCompletionRequest` 已有 `ReasoningEffort/ReasoningEffortRaw/Thinking/ThinkingBudgetTokens/Signature`，`base.types.pas:369-373,137,181`） | 三家时代无 Gemini/Grok 消费者，载体冻结在 chat/anthropic 并集 | `TCompletionOptions` 末尾 additive 加三字段（`ReasoningEffort: string` 原串 + `ThinkingBudgetTokens: Int64` 哨兵 + `ReturnCitations: Boolean`），哨兵不上送旧语义零变；`reqmapping` 三家翻译 + 新增 Gemini/Grok 翻译共用同谓词；`DefaultCompletionOptions/CompletionOptionsIsDefault` 同步 | T-P3→A-P3 |
| P-G4 | 三 `ChatCompletionOpts` 主体同形复制：`openai.pas:760-823` vs `anthropic.pas:660-722` vs `responses.pas:738-799`（nil-transport→EffectiveOptions→BuildOutboundEff→OpenSSE/ RoundTrip→AuthRefreshOnce→RaiseStatusError→Parse），仅 URL/auth 头/mapper 不同；新两家若再抄即第五份 | 基座已抽 `TCompatAdapterBase` 但主流程未收敛为模板方法 | `adaptercommon` 新增 `TCompatAdapterBase.ChatCompletionTemplate`（模板方法：BuildOutboundEff/ParseLive/ParseBuffered 为虚位），三真适配改调同模板（行为零变），Gemini/Grok 直接套模板零复制；`Emit/AccPush` 8×2 增长注释"与另两家同形"三处收敛为基类 `AccPushDelta` | T-P4→A-P4 |
| P-G5 | 三 usage 映射分立：`MapOpenAIUsage`（`openai.pas:299-317`）vs `MapAnthropicUsage/Merge`（`anthropic.pas:202-277`）vs `MapResponsesUsage`（`responses.pas:217-252`）+ `coremapping:122-152` 两套 `CoreUsage*`；Gemini `promptTokenDetails/candidatesTokenDetails/thoughtsTokenCount/cachedContentTokenCount`、Grok `cost_in_usd_ticks` 无分支 | 每家 usage 键方言化，映射随适配器出生未单源化 | `coremapping` 新增 `CoreGeminiUsageToCode888Usage/CoreGrokUsageToCode888Usage`（按名映射：prompt+cached→CacheRead/NonCached 推导、candidates+thoughts→Output/Reasoning、total 零则求和、未知腿落零不臆造；Grok cost 进 metadata 见 T-P9），旧三函数改为薄转发（签名不变，行为零变） | T-P5→A-P5 |
| P-G6 | 装配/路由无两家名：`CanonicalProviderName`（`assemble.pas:237-245`）无 `gemini/grok/xai` 折叠，`ConfiguredProviderName`（`:248-259`）判定链无两家 key，`TryAssemble*` 无两家装配，`routing` 本地表/泛接入未点名两家 | 命名装配冻结在三真时代，别名表即能力表 | `CanonicalProviderName` 加 `gemini→gemini`、`xai→grok` 折叠；新增 `TryAssembleGemini/TryAssembleGrok`（key 缺席→False，调用方定 fail-open/fail-closed）；`ConfiguredProviderName` 判定链追加 `CODE888_GEMINI_API_KEY→gemini`、`CODE888_GROK_API_KEY→grok`（优先级书面冻结：claude→gemini→grok→openai→fake，改序只改此一处）；`ResolveNamedProvider` known 表加两名；`routing` 泛接入文档点名两家 | T-P6→A-P6 |
| P-G7 | 映射文档无两家专文：`docs/provider/mappings/` 4 文件（openai-compat/anthropic-messages/openai-responses/opencode-gateway）实测，无 `gemini.md/grok.md`；CONTRACT §5 表 5 行无两家，§2.3 别名、`ConfiguredProviderName` 优先级、`reasoning_effort` 无 wire 位语义未书面 | 文档冻结在三协议时代，后移承诺散在 vendor-protocols/phase2 | 新增 `mappings/gemini.md` + `mappings/grok.md`（字段级：请求顶层/轮次/工具/非流/流事件/finish/usage/错误/三仓对照行）；CONTRACT §5 加两行 + §2.3 选项载体三字段 + §6.1 泛接入点名两家 + §9 三仓对照加 Gemini/Grok 双行；ARCH mermaid + 单元布局补两家；README 映射列表补两家；ROADMAP M3 行"双协议"更新为五适配（含 fake/replay 口径注记） | T-P7→A-P7 |
| P-G8 | 重试/回退判定表缺两家腿：`LLMStatusIsRetryable`（`provider.pas:637-657`）+ `MapHttpStatusToLLMError`（`:753-823`）+ `gateway.pas:50-93` 无 Gemini `SAFETY/BLOCKLIST/RECITATION→content-filter`、`MALFORMED_FUNCTION_CALL→error` 腿，无 Grok `should_retry` 否决腿；`sampling` 只有哨兵直通无数值 preset | 判定表随三家错误词表出生，新词表未登记 | `gateway` 加 `ClassifyGeminiError/ClassifyGrokError` 纯面（SAFETY 族→contentFilter、MALFORMED→error、Grok should_retry=false 一票否决、context-overflow 正则沿 opencode 30+ 表子集）；`MapHttpStatusToLLMError` 判定序书面：B8→FreeTier→Gemini/Grok 分类→通用；执行循环零改（等待/重发仍在适配器/transport） | T-P8→A-P8 |
| P-G9 | xAI 计费/引用/Gemini 安全/接地元数据无载体：`TTokenUsage` 七腿（`protocol.types.pas:172-180`）无 cost 位，`TStreamDelta`（`:182-196`）无 metadata 位；三家对照均丢弃（opencode 丢 `cost_in_usd_ticks`，见对照结论） | 域模型冻结在计费前时代，透传需求未建模 | `TTokenUsage` 末尾 additive 加 `CostNanos: Int64`（0=未知；1USD=1e10 ticks Grok 口径）；`TPart` 加 `Metadata: TOwnedJson`（citations/safetyRatings/groundingMetadata 不透明 JSON，空=无）；`coremapping` 两家桥回填；旧快照/落盘兼容（零初始化即未知，`events.jsonl` 旧行照读） | T-P9→A-P9 |
| P-G10 | core 反哺缺口未登记：`reqmapping` 无 `NewGeminiCoreRequest`，`coremapping` 无 `CoreDecodeGeminiNonStream`，`agentbridge` 逆译无 Thinking/Signature/Budget 语义（本桥按"无域载体舍去"口径，`agentbridge.pas:271-277` 只通 penalties/top_k）；`TCompletionRequest` 有载体但 code888 侧无生产者 | 双向桥冻结在三家时代，core 新域无人消费 | worktree 内反哺候选清单（本章只登记 + code888 侧消费，不在本仓手写第二套）：① core `TCompletionRequest`→code888 `TCompletionOptions` 三字段对齐消费确认；② `agentbridge` 逆译 Thinking/Signature/Budget 直通（core 已恢复一等字段先例 R3d/R3e）；③ core Gemini/Grok decoder `thoughtSignature` 回注链 code888 fold 配对验证；core 改动走 AGENTS §7 worktree 流程，本仓先 scripted 门测先行、core 合流后切真委托 | T-P10→A-P10 |
| P-G11 | 门测零覆盖：197 注册零 Gemini/Grok；`focused-gate` TC-D28-001…012 仅 openai/claude；`check-duplication.sh` 零 provider-gemini/grok 规则；`benchmarks/` 零 provider-gemini/grok bench | 新协议无门测 pin，无法防止回归与复制增生 | `test_provider` +N（Gemini 非流/流/thoughtSignature 往返/工具 functionCall/functionResponse/usage/safety/401·429·400-overflow/B8/K70/K74 腿；Grok 具名装配/默认址/reasoning_effort/reasoning_content/citations-cost/双路由等价腿）+ `test_mapper_extend` +1（第五 mapper 形状）；`check-duplication` 加规则组（模板方法单源 + usage 单源 + 新复制即红）；bench 占位（`bench_turn` 加 Gemini/Grok scripted 腿，结果落盘不设阈值；阈值零改） | T-P11→A-P11 |
| P-G12 | 三处文档口径滞后（非两家但本章必顺手收敛，否则新文档建立在错口径上）：M3/Phase2"双协议"（ROADMAP `:60,:111`）vs responses 已落地；ARCH/README/CONTRACT 映射数互斥（3 vs 4 vs 2）；门测数自称 214 未可验证 | 切片收口时文档同步遗漏 | T-P7 内同批收敛：M3 行改五适配口径；ARCH mermaid + 布局、README 列表、CONTRACT §1.3 义务、focused-gate TC-DOC-MAP-001 四处统一为 6 映射（4 存量 + 2 新增）；门测数以 `grep -c T.Test(` 实测回写 | T-P7→A-P7 |
| P-O1 | 超越机会（三家均无）：双专用协议同库共存 + 方言投影注册表；努力档统一抽象（grok `reasoning_effort` × Gemini `thinkingBudget` × OpenAI `reasoning` 收敛一级字段）；预算内单次对冲 hedge（`AssembleResilientAgentProvider` 已有 hedge 装配点，缺两家预算腿）；`should_retry/context-overflow/image-strip` 三 veto Pascal 纯函数表 + `bench` 绑定 | 三家单 wire/单努力/无 hedge/无基准绑定 | 本章只收可落地两项：① `TCompletionOptions.ReasoningEffort` 原串统一抽象 + 按能力广告降级（Gemini 无 wire 位 warn 忽略沿 core Q-G8，Grok/OpenAI 透传）；② hedge/三 veto 判定表两家腿随 T-P8 落地 + bench 占位；其余（跨厂商自动 fallback 链、75+ 目录表、cost 表）书面拒绝（沿 vendor-protocols §3.5 不自研） | T-P3/T-P8/T-P11→A-P3/A-P8/A-P11 |

## P2. 整改任务（问题→方案→验收一一对应，按依赖/风险/收益排序）

### T-P1 Gemini 原生适配器（P-G1，P0，core 委托 + 模板套用）
- 问题：Gemini 原生协议零实现。
- 根因：后移登记后无人认领。
- 目标形态：新单元 `src/code888.provider.gemini.pas`（`TGeminiProvider = class(TCompatAdapterBase)`，
  注册名 `gemini`）：`BuildOutboundEff` 经 `reqmapping.NewGeminiCoreRequest` + core `EncodeGeminiRequest`
  装配（`contents/systemInstruction/tools/toolConfig/generationConfig` 全委托，不手写 JSON）；
  非流经 `coremapping.CoreDecodeGeminiNonStream`（core `DecodeGeminiResponse` + 桥）；
  流式经 core `NewGeminiWireDecoder` 同引擎（整包 `ParseSSEDataPayloads` 驱动 vs 活流
  `TGeminiLSSECompletion`，对齐 K63/K64 等价门测）；`thoughtSignature` 不透明往返
  （解码捕获→多轮回注，沿 core `rd137`）；`thinkingBudget` 由 `TCompletionOptions`
  透传（T-P3 前置）；`safetyRatings/blockReason/groundingMetadata` 进 metadata（T-P9 前置，
  未落地前先舍去 + warn，不断流）。
- 方案：1 新单元 + `reqmapping` 加 `MapGeminiMessages/NewGeminiCoreRequest`
  （role 按名：system→systemInstruction、assistant→model、tool→user[functionResponse]；
  永不 `Ord()`）+ `coremapping` 加 `CoreDecodeGeminiNonStream/CoreGeminiUsageToCode888Usage`
  + `EnsureGeminiRegistered` + 装配接线（T-P6）。
- 范围：`src/code888.provider.gemini.pas`（新）+ `reqmapping.pas` + `coremapping.pas` +
  `assemble.pas`（接线行）+ `mappings/gemini.md`（T-P7）+ `test_provider`（T-P11）；
  不碰三真适配逻辑、不改门面签名。
- API/架构调整：新增 1 单元 + 2 纯函数 + 1 注册名；`TLLMProvider/ILLMCompletion` 零改；
  registry/bridge 不变（同模块内聚）。
- 前置依赖：T-P3（选项三字段）、T-P4（模板方法）、T-P9（metadata 载体，可降级先行：未落地先舍去+warn）。
- 测试与验证：`NEXTPAS_CORE=<sibling>/core make test-provider` 绿（新增 Gemini 腿全绿）；
  `make check-modules` 绿；`make check-duplication` 绿。
- 性能要求：碎片 `IStringBuilder` 累积（沿三家桶 precedent）；活流边读边解零整包等待；
  新增 bench 占位只记不卡（T-P11）。
- 兼容性/迁移影响：加性新注册名；旧四名行为零变；`ConfiguredProviderName` 优先级追加
  Gemini（T-P6）为显式行为变化，文档化 + 门测钉住。
- 完成标准 A-P1：`ResolveProvider('gemini')` 可用 + 非流/流/thoughtSignature 往返/
  functionCall 三腿绿 + docs 映射 + known 表同步。

### T-P2 Grok/xAI 具名适配器（P-G2，P0，薄封装 + 双路由等价）
- 问题：Grok 无具名形态，换址复用无能力/默认址/env/遥测。
- 根因：兼容端点凑合掩盖具名需求。
- 目标形态：新单元 `src/code888.provider.grok.pas`（`TGrokProvider = class(TOpenAICompatProvider)`
  薄继承或组合，零 wire 复制）：注册名 `grok`（别名 `xai` 经 `CanonicalProviderName` 折叠）；
  默认 BaseURL `https://api.x.ai/v1`（沿 core `CGROK_DEFAULT_BASE_URL`）；
  `reasoning_effort` 透传（T-P3）+ `reasoning_content` 入站 thinking（core openai 解码已支持
  `reasoning` 别名，`openai.decode.pas:265-269`）+ `citations/cost_in_usd_ticks` 进 metadata
  （T-P9）；`CODE888_GROK_API_KEY/CODE888_GROK_MODEL/CODE888_GROK_BASE_URL` 装配
  （`TryAssembleGrok`）；Responses 双路由（沿 opencode `xai.ts`：默认 responses，chat 兼容构造并存，
  本仓经 `AResponses` 显式参复用 `TryAssembleOpenAI` 形态，独立 `TryAssembleGrok`）。
- 方案：1 新单元（继承 + 默认址 + 能力覆盖 `acText,acTools,acStreaming` 沿 core `GROK_CAPS`）
  + `assemble` 加 `TryAssembleGrok` + `Canonical/Configured/ResolveNamed` 三处加名。
- 范围：`src/code888.provider.grok.pas`（新）+ `assemble.pas` + `mappings/grok.md`（T-P7）
  + `test_provider`（T-P11）；不复制 chat 线形、不改 openai 单元。
- API/架构调整：新增 1 单元 + 2 注册名（`grok/xai`）；门面零改。
- 前置依赖：T-P3（effort 原串）、T-P9（metadata，可降级先行）。
- 测试与验证：`make test-provider` 绿（Grok 具名/默认址/别名/双路由等价/cost-cells 腿）；
  `check-modules/check-duplication` 绿。
- 性能要求：继承复用零额外分配；单成员直通（沿 R-series）。
- 兼容性/迁移影响：加性新名；旧换址用法（`BuildCompatProvider('https://api.x.ai/v1',…)`）继续有效，
  文档化为等价路径。
- 完成标准 A-P2：`ResolveNamedProvider('grok'/'xai')` 可用 + 默认址不断言死 URL（`BuildGrokUrl`
  纯函数门测）+ known 表同步。

### T-P3 选项载体三字段（P-G3/P-O1①，P0，additive）
- 问题：无两家旋钮 + 无统一努力抽象。
- 根因：载体冻结在三家并集。
- 目标形态：`TCompletionOptions` 末尾加 `ReasoningEffort: string`（原串，空=不上送；
  枚举命中时按 core `R21-A` 优先用枚举，未知原串透传）+ `ThinkingBudgetTokens: Int64`
  （`CMaxTokensUnset` 即缺省；`Thinking=tsTrue` 时生效沿 core）+ `ReturnCitations: Boolean`
  （False=不上送；Grok `return_citations`）；`DefaultCompletionOptions` 全缺省同步；
  `CompletionOptionsIsDefault` 三字段缺省即真；`reqmapping` 三家翻译 + Gemini/Grok 翻译共用
  同谓词（Gemini：effort 无 wire 位 warn 忽略沿 core Q-G8，budget 上送 `thinkingBudget`；
  Grok/OpenAI：effort 透传 `reasoning_effort`）。
- 方案：`provider.pas` 记录加 3 字段 + 2 函数同步 + `reqmapping` 翻译谓词 + 门测
  （缺省省略三腿 + 透传三腿 + 未知原串透传一腿）。
- 范围：`src/code888.provider.pas` + `src/code888.provider.reqmapping.pas` +
  `tests/provider/test_provider.lpr`（选项腿）+ CONTRACT §2.3（T-P7 同批）。
- API/架构调整：记录末尾 additive（零初始化即缺省，旧构造语义不变）；无虚位变化。
- 前置依赖：无（本章最前置，与 T-P4 并行可）。
- 测试与验证：`make test-provider` 绿；旧选项门测零改全绿（行为零变证据）。
- 性能要求：纯记录零成本。
- 兼容性/迁移影响：加性字段；旧两参 deprecated 路径经 `DefaultCompletionOptions` 自动缺省。
- 完成标准 A-P3：三字段缺省省略 + 透传值断言 + CONTRACT §2.3 同步。

### T-P4 主流程模板方法收敛（P-G4，P0，重构 + 零行为变化）
- 问题：三份 `ChatCompletionOpts` 同形复制，新两家再抄即第五份。
- 根因：基座只抽部件未收敛主流程。
- 目标形态：`adaptercommon` 新增 `TCompatAdapterBase.ChatCompletionTemplate`
  （模板方法，虚位 `BuildOutboundEff/ParseLive/ParseBuffered` 三个）+ 基类 `AccPushDelta`
  （8×2 增长单源）；三真适配改调同模板（删复制，行为零变）；T-P1/T-P2 直接套模板。
- 方案：基类加模板 + 三家改调（每家删约 60 行复制，保留 URL/auth/mapper 差分）；
  门测零新增（既有 197 全绿即等价证据）+ `check-duplication` 新规则钉住单源。
- 范围：`src/code888.provider.adaptercommon.pas` + 三真适配各一处改调；
  不改 mapper 语义、不改传输。
- API/架构调整：新增非虚入口 1 个 + 虚位 3 个；公开门面零改。
- 前置依赖：无（与 T-P3 并行可；T-P1/T-P2 的前置）。
- 测试与验证：`make test-provider` 既有数不变全绿；`check-duplication` 新规则绿。
- 性能要求：虚分发一次 per-call，可忽略；bench 零加时。
- 兼容性/迁移影响：零（内部重构）。
- 完成标准 A-P4：三家复制消除 + 既有门测数不变 + 新规则绿。

### T-P5 Usage 单源收敛（P-G5，P1，纯面）
- 问题：三 usage 函数分立 + 两家无分支。
- 根因：方言随适配器出生。
- 目标形态：`coremapping` 新增 `CoreGeminiUsageToCode888Usage/CoreGrokUsageToCode888Usage`
  （Gemini：prompt+cached→CacheRead/NonCached 推导、candidates+thoughts→Output/Reasoning、
  total 零则求和；Grok：chat 同口径 + cost 进 `CostNanos`（T-P9）；未知腿落零不臆造）；
  旧三函数改为薄转发（签名不变）。
- 方案：2 新纯函数 + 3 转发 + 门测（Gemini/Grok usage 四腿 + 旧三家等价腿）。
- 范围：`src/code888.provider.coremapping.pas` + `test_provider` usage 段；
  不改 wire、不改 mapper 分派。
- API/架构调整：新增纯函数 2 个；无 IO 无锁。
- 前置依赖：T-P9（CostNanos 载体，可降级：未落地前 cost 舍去+注记）。
- 测试与验证：`make test-provider` 绿；`grep -c T.Test(` 数回写。
- 性能要求：纯函数 O(1)。
- 兼容性/迁移影响：零（转发等价）。
- 完成标准 A-P5：新两家 usage 腿绿 + 旧三家等价绿。

### T-P6 装配/路由具名收敛（P-G6，P0，单源）
- 问题：两家无名无装配。
- 根因：命名表冻结。
- 目标形态：`CanonicalProviderName` 加 `gemini→gemini`、`xai→grok`（+ `grok→grok` 恒等）；
  新增 `TryAssembleGemini`（`CODE888_GEMINI_API_KEY/MODEL/BASE_URL`，缺 key→False；
  默认址 `https://generativelanguage.googleapis.com` 沿 core）+
  `TryAssembleGrok`（`CODE888_GROK_API_KEY/MODEL/BASE_URL`，缺 key→False；
  默认址 `https://api.x.ai/v1`）；`ConfiguredProviderName` 判定链追加两家
  （优先级书面冻结：claude→gemini→grok→openai_compat/openai_responses→fake，
  改序只改此一处）；`ResolveNamedProvider` known 表加两名（含 `xai` 别名）；
  `TestConfiguredProvider` 三腿 + `TestConfiguredProviderName` 五腿扩展钉住。
- 方案：`assemble.pas` 三函数改 + 2 新装配 + 门测扩展（canonical 2 腿 + configured 2 腿
  + 命名装配缺 key fail-closed 2 腿 + 漂移 note 1 腿）。
- 范围：`src/code888.provider.assemble.pas` + `test_provider` 装配段 + CONTRACT §5/B系注记（T-P7）。
- API/架构调整：新增装配函数 2 个；判定单源不分裂（B193/B194 纪律保持）。
- 前置依赖：T-P1/T-P2（实例构造）、T-P3（选项缺省）。
- 测试与验证：`make test-provider` 绿；`check-modules` 绿。
- 性能要求：只读 env，无 IO。
- 兼容性/迁移影响：`ConfiguredProviderName` 优先级追加为显式行为变化（有 Gemini/Grok key 的
  旧环境默认实例变化），CHANGELOG + user-guide 迁移注记（T-P7 同批）。
- 完成标准 A-P6：五腿门测绿 + known 表 + 优先级文档三方一致。

### T-P7 文档六映射收敛（P-G7/P-G12，P1，docs-only + 口径顺手）
- 问题：无两家专文 + 三处滞后口径。
- 根因：文档冻结在三协议时代。
- 目标形态：新增 `docs/provider/mappings/gemini.md` + `grok.md`（体例沿存量三文：
  顶层表/轮次表/工具表/非流表/流事件表/usage 表/错误表/三仓对照行；Gemini 文必写
  thoughtSignature 往返生死线 + tool schema 投影允许键表 + SAFETY 映射；
  Grok 文必写双路由等价 + reasoning_effort 档表 + cost/citations 遥测）；
  CONTRACT §5 加两行 + §1.3 义务补 responses/gateway/gemini/grok + §2.3 三字段 +
  §6.1 泛接入点名两家 + §9 加 Gemini/Grok 双行；ARCH mermaid + §5 布局补两家；
  README 映射列表补两家；ROADMAP M3 行改五适配口径；focused-gate TC-DOC-MAP-001
  补两家存在断言；门测数实测回写。
- 方案：2 新文 + 6 存量文档同批改（每处 2-10 行）；`make docs-check` 绿。
- 范围：`docs/provider/`（CONTRACT/ARCH/README/mappings×2/tests/focused-gate）+
  `docs/plans/vendor-protocols.md`（登记表后移→落地）+ `docs/plans/ROADMAP.md`（M3 行 1 行）；
  不碰 src/tests/脚本。
- API/架构调整：无；定义分层不变（CONTRACT 语义单源 / mappings 实现必遵 / ROADMAP 进度）。
- 前置依赖：T-P1—T-P6 落定（文档写实现，不预写）。
- 测试与验证：`make docs-check` 绿；新人按 README 2 跳可达（README→CONTRACT→mappings→test 行号）。
- 性能要求：无。
- 兼容性/迁移影响：零。
- 完成标准 A-P7：`grep -n "gemini\|grok" docs/provider/CONTRACT.md docs/provider/ARCHITECTURE.md docs/provider/README.md docs/provider/tests/focused-gate.md docs/plans/vendor-protocols.md docs/plans/ROADMAP.md` 全命中 + docs-check 绿。

### T-P8 错误判定表两家腿（P-G8/P-O1②，P1，纯面）
- 问题：判定表无两家词表。
- 根因：错误词表随三家出生。
- 目标形态：`gateway.pas` 加 `ClassifyGeminiError`（SAFETY/RECITATION/BLOCKLIST/
  PROHIBITED→contentFilter，STOP→stop/tool-calls，MAX_TOKENS→length，
  MALFORMED_FUNCTION_CALL→error，沿 opencode `gemini.ts:362-377`）+
  `ClassifyGrokError`（should_retry=false 一票否决 + context-overflow 正则子集 +
  429 独立阈值语义注记）；`MapHttpStatusToLLMError` 判定序书面冻结
  （B8→FreeTier→Gemini/Grok 分类→通用）；执行循环零改。
- 方案：2 新纯函数 + 判定序注释 3 行 + 门测（Gemini 4 腿 + Grok 3 腿 + 判定序 1 腿）。
- 范围：`src/code888.provider.gateway.pas` + `src/code888.provider.pas`
  （注释序）+ `test_provider` 分类段；不改重试执行。
- API/架构调整：新增纯函数 2 个；帽语义不变（三层 10s≤30s≤120s 冻结）。
- 前置依赖：T-P1/T-P2（错误形状来自实现）。
- 测试与验证：`make test-provider` 绿；`check-duplication` 绿。
- 性能要求：纯函数 O(1)。
- 兼容性/迁移影响：加性分类；旧三家判定零变。
- 完成标准 A-P8：7+1 腿绿 + 判定序注释与门测一致。

### T-P9 遥测载体 additive（P-G9，P1，加法字段）
- 问题：cost/引用/安全/接地无载体。
- 根因：域模型冻结在计费前。
- 目标形态：`TTokenUsage` 末尾加 `CostNanos: Int64`（0=未知；Grok `cost_in_usd_ticks`
  直拷，1USD=1e10 ticks）；`TPart` 末尾加 `Metadata: TOwnedJson`（citations/
  safetyRatings/groundingMetadata 不透明 JSON，空=无）；`coremapping` 两家桥回填；
  `EmptyUsage/VisibleOutputTokens` 零变（cost 不进可见 token）；`events.jsonl` 旧行照读
  （零初始化即未知）。
- 方案：`protocol.types.pas` 加 2 字段 + 桥回填 + 门测（cost 直拷 1 腿 + metadata
  透传 1 腿 + 旧快照兼容 1 腿）。
- 范围：`src/code888.protocol.types.pas` + `src/code888.provider.coremapping.pas` +
  `test_provider` + protocol CONTRACT §2.5 注记（T-P7 同批）；不改 session 落盘逻辑。
- API/架构调整：记录末尾 additive；`protocol` 模块 minor 加法（CONTRACT 同批修订）。
- 前置依赖：无（与 T-P3 并行可；T-P1/T-P2/T-P5 的前置）。
- 测试与验证：`make test-provider` + `make test-protocol`（按 Makefile 现存目标）绿。
- 性能要求：记录加 16B，可忽略。
- 兼容性/迁移影响：加性；旧 `events.jsonl`/session 快照零迁移。
- 完成标准 A-P9：三腿绿 + CONTRACT 注记同步。

### T-P10 core 反哺登记与消费（P-G10，P1，worktree 流程）
- 问题：core 新域 code888 侧无生产者，缺口未登记。
- 根因：双向桥冻结在三家时代。
- 目标形态：反哺候选清单书面登记（`docs/nextpas-core-bridge.md` §6 追加 P6 三行）：
  ① `TCompletionRequest` 三域（ReasoningEffortRaw/ThinkingBudget/Signature）code888
  消费确认；② `agentbridge` 逆译 Thinking/Signature/Budget 直通；③ Gemini/Grok
  decoder `thoughtSignature` 回注链 fold 配对验证；本章 code888 侧先 scripted 门测先行，
  core 合流后切真委托；core 改动严格走 AGENTS §7（先 `git worktree add` 新 worktree→
  自测→对方干净才合→清理 worktree），禁止直改 core main。
- 方案：文档登记 3 行 + code888 侧消费（T-P1/T-P3/T-P9 已含）；core worktree 另起任务，
  本章不含 core 改动本身。
- 范围：`docs/nextpas-core-bridge.md` §6（3 行）+ 本章注记；core 侧另任务。
- API/架构调整：无（本章）；core 侧调整归 core 任务。
- 前置依赖：T-P1—T-P9 落定（消费证据齐后才开 core 任务）。
- 测试与验证：`make docs-check` 绿；core 任务自有门测（core 侧 `test_agent_*`）。
- 性能要求：无。
- 兼容性/迁移影响：零（本章）。
- 完成标准 A-P10：bridge 登记 3 行 + core 任务开出 worktree 路径（含合并状态报告，
  删除等用户确认）。

### T-P11 门测/守卫/bench 收敛（P-G11，P1，验证闭环）
- 问题：零覆盖无守卫。
- 根因：新协议无 pin。
- 目标形态：`test_provider` 新增 Gemini 腿（非流/流/thoughtSignature 往返/
  functionCall+functionResponse 多轮/usage 明细/safety→contentFilter/401·429·400-overflow/
  B8/K70/K74 各 1 腿）+ Grok 腿（具名装配/默认址/`xai` 别名/双路由等价/reasoning_effort
  透传/reasoning_content thinking/cost-citations/网关分类各 1 腿）；
  `test_mapper_extend` +1（第五 mapper 形状：Gemini 经 `reqmapping` 同输入形）；
  `check-duplication.sh` 加 P6 规则组（模板方法单源 + usage 单源 + `EncodeGemini/NewGrok`
  单定义即红）；`bench_turn` 加 scripted 双腿（结果落盘不设阈值，阈值零改）。
- 方案：门测增量（约 25-30 注册）+ 脚本规则组 + bench 占位；`focused-gate` 同步行。
- 范围：`tests/provider/test_provider.lpr` + `tests/provider/test_mapper_extend.lpr` +
  `scripts/check-duplication.sh` + `benchmarks/turn/bench_turn.lpr` +
  `docs/provider/tests/focused-gate.md`；不改 src 语义。
- API/架构调整：无；门禁收紧（红即停）。
- 前置依赖：T-P1—T-P10 全部（最后收敛）。
- 测试与验证：`make test-provider` 全绿 + `grep -c T.Test(` 数回写 CONTRACT/ROADMAP；
  `check-duplication` 绿（含故意触发红验证记录）；`bench-check` 对应腿绿。
- 性能要求：门测秒级；bench 占位只记不卡。
- 兼容性/迁移影响：门禁收紧只拦新增复制。
- 完成标准 A-P11：新增腿全绿 + 规则绿 + bench 占位落盘。

## P3. 实施顺序（依赖/风险/收益，非简单罗列）

- Wave 1（并行 3 组，文件集不交）：T-P3（`provider.pas` 载体）‖ T-P4（`adaptercommon` 模板）
  ‖ T-P9（`protocol.types` 载体）。理由：三者互无依赖且为全章前置，载体先行，后续翻译/桥/适配一次成型。
- Wave 2（串行 1 组）：T-P1（Gemini）→ T-P2（Grok）。理由：同为新单元但共享 `reqmapping/coremapping`
  编辑区，串行防冲突；Gemini 先（原生协议风险高，收益大），Grok 后（薄封装可复用 Gemini 的模板验证）。
- Wave 3（并行 2 组）：T-P5（`coremapping` usage）‖ T-P8（`gateway` 分类）。理由：文件集不交，
  且依赖的载体（T-P3/T-P9）与实例（T-P1/T-P2）已齐。
- Wave 4（串行 1 组）：T-P6（装配）→ T-P10（bridge 登记）。理由：装配依赖实例 + 选项；
  登记依赖全部消费证据。
- Wave 5（串行收尾）：T-P7（文档）→ T-P11（门测收敛）。理由：文档写实现不预写；
  门测最后全量收敛 + 守卫 + bench 占位。上一层验收落盘后派发下一层。
- 总写并发 ≤2（同仓库重型构建只占 1 槽），读多写少；主仓直写需确认；
  core 改动（T-P10 后续任务）独立 worktree，不占本仓槽位。

## P4. 最终验收流程（严格可执行）

```sh
git status --porcelain && git log --oneline -5 && git worktree list
cat NEXTPAS_CORE.pin
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make check-modules
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make check-duplication
make docs-check
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make test-provider
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make test-protocol
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make test-runtime
git status --short && git worktree list
```

- 通过条件：每步贴命令 + 通过/失败/跳过三数；`test-provider` 新增腿全绿且
  `grep -c 'T.Test(' tests/provider/test_provider.lpr` 数与 CONTRACT/ROADMAP 回写一致；
  任一步红即停并回写 P1 对应行。
- 全绿后同步 `ROADMAP §8` 与本章状态，作者显式授权后 `feat(provider): …` 分模块提交
  （protocol 加法字段同批注记，不拆第二提交）。
- worktree/分支删除等待用户确认，不自行 `git worktree remove`。
- L2 全量 `make test` 与 L3 全量 `bench-check` 保留给收尾环节（design-conventions §10），
  日常按 L1 受影响套件验证。

## P5. 三轮审查记录（落盘前已执行，受影响部分已修复；最终只留终版）

- 完整性审查：P-G1–P-G12 + P-O1 全对 T-P1–T-P11（T-P1 覆 G1、T-P2 覆 G2、T-P3 覆 G3+O1①、
  T-P4 覆 G4、T-P5 覆 G5、T-P6 覆 G6、T-P7 覆 G7+G12、T-P8 覆 G8+O1②、T-P9 覆 G9、
  T-P10 覆 G10、T-P11 覆 G11）。初稿遗漏已修复：① Grok 默认址无归属（现归 T-P2，
  沿 core `CGROK_DEFAULT_BASE_URL`）；② `xai` 别名无归属（现归 T-P2/T-P6）；
  ③ focued-gate/ROADMAP 口径滞后无归属（现归 T-P7，即 P-G12）；④ bench 占位无归属
  （现归 T-P11）；⑤ core 反哺流程无归属（现归 T-P10，AGENTS §7 worktree）。
- 一致性审查：初稿 T-P1 手写 Gemini JSON 装配（与 R3c/d/e 出站委托 core 纪律冲突）→
  改 `NewGeminiCoreRequest` + core `EncodeGeminiRequest` 委托；初稿 T-P2 为 Grok 全新
  wire 实现（与"Grok 优先 compat" + core 已有 `TGrokOptions` 冲突）→ 改薄封装继承复用；
  初稿 T-P3 用枚举 `TReasoningEffort` 照搬 core（与 code888 `TCompletionOptions`
  字符串哨兵体例冲突）→ 改原串 + 哨兵；初稿 T-P9 cost 进 `TTokenUsage.Total`
  （与"不对 breakdown 臆造" + 可见 token 口径冲突）→ 改独立 `CostNanos`；
  初稿 T-P6 改优先级多处（与 B193/B194 单源冲突）→ 改只改 `ConfiguredProviderName` 一处。
  无过度设计（75+ 目录表/cost 表/跨厂商自动 fallback 书面拒，不建任务）。
- 可执行性审查：每任务修改对象到文件/函数级；验证命令均为现存 Makefile/scripts 目标
  （`test-provider/test-protocol/check-modules/check-duplication/docs-check`）；
  完成标准均为可断言谓词（注册名可用 + 腿绿 + grep 命中 + docs-check 绿）；
  无无法验收项（core 缺面只登记不开工，T-P10 只验收登记 + worktree 路径报告）。
- 并发优化：Wave 1 三并行（载体三文件不交）；Wave 2 串行（共享映射编辑区）；
  Wave 3 双并行（`coremapping` vs `gateway` 不交）；Wave 4–5 串行收尾。
  总写并发 ≤2，同仓库重型构建 1 槽，读多写少。主仓直写需确认；本章 core 零改不开 worktree，
  T-P10 后续 core 任务独立 worktree。

## 附录 P-A 三仓锚点（引用不搬运）

- opencode：`packages/llm/src/protocols/gemini.ts`（`GeminiBody/Route/systemInstruction/role
  user-model/toolConfig/thinkingConfig/reasoning Lifecycle/sanitize|project/mapUsage/mapFinishReason`）
  + `packages/llm/src/protocols/utils/gemini-tool-schema.ts`（`sanitize|project/convert`）
  + `packages/llm/src/providers/xai.ts`（双路由）+ `openai-compatible-profile.ts:15`
  （`https://api.x.ai/v1`）+ `schema/options.ts:166`（`toolSchema` 开关）。
- codex：`codex-rs/model-provider-info/src/lib.rs:107-133`（`WireApi=Responses` 收敛）
  + `model-provider/src/provider.rs:108-320`（`ModelProvider` 面/AuthManager/capabilities）
  + `models-manager/src/manager.rs`（四层目录回退）。
- grok-build：`xai-grok-sampling-types/src/types.rs:247,465,543,628,653`
  （`reasoning_content/citations/cost_in_usd_ticks/finish/reasoning_effort/return_citations`）
  + `sampler/src/retry.rs:8-160`（`RetryDecision` 六态）+ `retry_middleware.rs:57-99`
  （`AuthRetryMiddleware`）+ `docs/user-guide/11-custom-models.md`（`[model.<id>]` 表）。
- core 真源：`nextpas.core.agent.client.gemini.*`（encode/decode/decoder/factory）、
  `nextpas.core.agent.client.openai.factory.pas:41-64`（`TGrokOptions/BuildGrokUrl`）、
  `nextpas.core.agent.base.types.pas:62-66,369-373`（`TReasoningEffort/Thinking/Budget/Signature`）。

## 附录 P-B 不确定项（明确标记，非事实）

- `test_provider` 214 自称 vs `T.Test(` 可见 194+3 下界：截断所致，待 `grep -c` 复核，
  T-P11 回写以实测为准。
- Grok 原生 `reasoning` 明细键是否与 `reasoning_content` 同名为本仓无证据项，
  T-P2 以 core openai 解码别名（`reasoning`∨`reasoning_content`）为准，不臆造第三键。
- Gemini `promptTokenDetails` 复数键 core 侧误读先例（R3b 注记）是否波及 Gemini 非流：
  T-P5 以 core `DecodeGeminiResponse` 实测为准，桥覆盖恒等验证。
- 全量 `make test` 与全量 `bench-check` 本轮 `[未重跑]`（design-conventions §10 L2/L3 纪律延后）。

本章为 P6 最终版本，无其他已知遗漏、冲突或无法执行项，可直接按波执行。


# Jobs控制面RPC写面整改 Plan（J-series · 2026-10-13 · 现行单源追加章）

> 关系声明（一事一主源）：本章为 jobs 控制面 RPC 写面（启停/等待/取消/提权与 CLI/TUI 接线）**实施主源**。前任 D2/U/F 章保持不动，历史以 `git log -- docs/remediation.md` 为准。执行只认本章。
> 目标：runtime 全功能保持 + server 窄 `cancel` 单写口 + CLI/TUI 对称透出 + 取消/等待语义收敛 + 账实一致，收敛到最佳形态；`start/wait/promote` 永不进 RPC；`promote` 即提权语义全部，永不设 `jobs/elevate`。
> 锚点：`docs/runtime/CONTRACT.md` §3.3 / `docs/server/CONTRACT.md` §9.6 §9.16 / `docs/cli/CONTRACT.md` §4 / `docs/tui/CONTRACT.md` §44 §46 §47 / `docs/plans/ROADMAP.md` §1 §4 L1-7 §8 / `docs/reference-codebases.md` 三仓行。
> 范围冻结（一次主攻一个模块，先读 CONTRACT 再实现再模块门测绿）：允许改 `src/code888.runtime.jobs.pas` + `cluster.pas` + `ports.pas`（J-T1/T2）、`src/code888.server.agent.pas` + `schema.pas` + `client.pas` + `udsrpc.pas` + `tcprpc.pas`（J-T3）、`src/code888.cli.*.pas`（J-T4）、`src/code888.tui.*.pas`（J-T5）、`tests/runtime/test_jobs.lpr` + `tests/server/test_agent.lpr` + `test_rpc.lpr` + `test_daemon.lpr` + `tests/phase1/test_phase1.lpr` + `tests/tui/test_loop.lpr` + `test_session/test_app/test_slash`（各刀同批）、指针文档（四 CONTRACT + focused-gate + ROADMAP §8 + reference-codebases jobs 行）。越界禁区（另刀，只留重入判据）：core 新 facade（本轮 core 零改动不开 worktree；缺面只记候选）、整屏 TasksPane 四组全量（含 Workflows/Watchers，待调度器）、SQLite 持久化、无界队列/优先级抢占、厂商 SDK。
> 纪律：底层只 `nextpas.core.*` facade，禁 RTL 直用（`src` 零 `Classes/SysUtils`，沿 `test_jobs.lpr:11-42` uses 口径）；关键设计写借鉴/拒绝/理由，实现不 `uses` 对照仓；一次一模块，跨模块按波串行。

## J0. 基线事实（2026-10-13 只读证据，不猜）

- runtime 全写面本地就绪：`src/code888.runtime.jobs.pas:109-140` `StartJob/JobCount/JobAt/JobById/WaitJob/CancelJob/PromoteJob/DrainFinished/Tick/BeatById/Snapshot` 全在；`kJobMaxJobs=8:41` + `kJobEventMaxChars=4000:43`；`InputWantsBackground:209-220` 严格布尔；`JobValidateInput:222-248` 三腿具名；`StartJob:507-613` 校验先行→表满预检→`Gate.TryEnter(scAgent,1)` 非阻塞→`TSubagentTeam.Create(1).Spawn`→锁内淘汰已落轨最旧→`job+N` 占位→`EK_JOB_STARTED` 落轨；`WaitJob:668-702` 锁内取 Team→锁外 `WaitAll`→重锁防漂移→`RecordLocked`；`CancelJob:704-719` `FindLocked+Interrupt(-1)` 幂等；`PromoteJob:721-724` 即 `WaitJob(-1)`；`DrainFinished:727-766` 跳 `FRecorded/jsRunning` 后合成 `job:<id>` 单条 `mrTool` 多 Part；`Tick:768-791` running 心跳+1 终态落轨一次、`nil` 只推心跳；`Snapshot:812-832` 单锁值拷贝只读不收割；锁序恒注册表锁→session 锁 `:67-70`，门为叶锁；`JobStateToStr running/done/failed/cancelled:340-349` 与落轨同源；`TRuntime.Cancel` 不波及后台 survive（CONTRACT §3.3:270-271）。
- 端口/簇有意缺 `Start`：`TRuntimeJobsPort:108-132,390-439` 仅 `Count/At/Wait/Cancel/Promote/Tick/BeatOf/Snapshots`，注“启动只经 run_agent 分发”；`TRuntimeCluster:169-185,810-894` 同形缺 `Start`；启动仅 `turn.pas:759-774` 单条 + `:1128-1153` 批量两处 `background:true` 分流；回注 `turn.pas:1501-1504` 首轮 + `:1657-1664` 轮次边界经 `FDrain.DrainJobs`。
- server 仅 `jobs/list` 单读口：`schema.pas:175-179` 注册唯一 `code888/jobs/list{sessionId!}→BreakpointList`（行键不同复用名）；`agent.pas:2887-2934` `HandleJobsList` 只读放行忙态可查，`Rt.Jobs.Snapshots` 出锁后读，空表 `jobs:[]`；`client.pas:170-180` `ClientJobsList` + `udsrpc.pas:400-403` `UdsJobsList` + `tcprpc.pas:412-415` `TcpJobsList` 经 `UdsFollowParams` 读形 + `Uds/TcpSessionPrimeAndCall` 同连接 `auth→load→主请求`；分发链 `agent.pas:3963-3983` `JobsList` 紧跟 `BpDecide` 后；`server/CONTRACT.md:393-398` §9.6 冻结“RPC 启停/等待/取消/提权一律无 RPC 方法；受权启动仍走宿主 `PrepareToolCall` 审批门”。
- CLI/TUI 仅读面：`cli.base.pas:39-40` 仅 `ccJobsList/ccTurnCancel`；`cli.parse.pas:1086-1123` 仅 `jobs list/turn cancel` 单式，旗标集复用 `ParseBreakpointOptions('list')`；`sessionops.pas:990-1067` `CliJobsList`（`BpCall jobs/list` + `JobsListToText` 四列 `id  state  beat  recorded` 双空格）+ `CliTurnCancel`（`BpCall turn/cancel` + `cancelled` 行）；`tui/slash.pas:114` 仅 `/jobs`（sgRun），`app.pas:1007-1017` 裸词/`list`≡`efJobsList`；`tui/port.pas:108-113,180-190,371-428` `TUiJobRow{Id,State,Beat}` + `TuiJobsNoteOf/TuiJobsRowsNote` 三列单空格逗点（`recorded` 不上行文）；`runtimeport.pas:1827-1880` 桥快照→行数组→同源拼串 + `JobsTick` 薄转发；`loop.pas:794-846` 跟随读（在场读 daemon，缺席回本地，硬错禁回退）+ `:518-556` `efCancelRun` 先写穿 daemon 再恒走本地；`loop.services.pas:690-698,927-934` 泵缝 + `loop.pas:1069-1078` `done:` 回显。
- 门测与文档：`tests/runtime/test_jobs.lpr:1523-1554` 实测 `T.Test(` 32 项（基础 9 + E2×4 + E3×1 + 截帽/turn 接线 4 + K6.4×2 + P2-125 + D-T4 + R-G26 + 心跳 + P2-4 + P2-5 + P2-17 + P2-57 + P3-bp/bptui/wire 4）；`runtime/CONTRACT.md:274-275` 头写 29 用例（滞后）；`focused-gate.md:250-258` 仅 9 行 `TC-JOB-GATE-001..005 + HB-001/002 + BP-001/002`（23 项无编号）；ROADMAP §4 L1-7 后台跑现货链（M-P2L1 心跳 + P2-4 收割 + P2-5 快照 + P2-6 泵 + P2-7 面板 + P2-8 server 只读 + P2-9 CLI 只读 + P2-10 slash + P2-11 回显 + P2-13 跟随读）；`schema.pas:28` `kServerMethodCount=31` vs 实际 `WriteMethod` 32 次（含 hello）漂移 1。
- 三仓对照结论（只读对照仓源码，实现不 uses）：三家均无 `jobs/start|wait|cancel|promote` 全量 RPC 写面——codex 正交四面（`Op::Interrupt` 只停当前 task 不清后台终端 + `turn/interrupt{thread_id,turn_id}` 错 id 硬错 + `ExecApproval/require_escalated` 升级三件套 + `spawn/interrupt/close/list` 四权分离 + agents-overview 只读聚合）+ opencode 服务/工具/运行态三层（`background-job.ts:88-98` 窄面 + `task.ts:80-380` 唯一编排 + `run-state.ts:111-144` 父子孙 BFS 级联 + 成功静默回注 + `promote/extend/raceFirst`）+ grok 双后端窄口（`workspace.rs:161-249` `list_background_tasks/snapshot:Read` vs `kill_task:Mutation→{Killed,AlreadyExited,NotFound}` + `owner_session_id/explicitly_killed` + 快照预算三分 + TasksPane 四组 running-first + PTY 孤儿 e2e）；提权真相：三家均无 jobs 权限提升，只有 codex 沙箱越权审批（`with_additional_permissions/require_escalated`）与 grok 信号升级（SIGTERM→SIGKILL），本仓 `promote` 即提权全部 + 审批经 `PrepareToolCall/breakpoint decide` 已覆盖，永不设 `jobs/elevate`。
- 架构根本性判断：单注册表全收敛 + 事件轨为真源（D32 拒内存态结果）+ 有界双门（表 8 + agent lane `TryEnter` 非阻塞 + `shed` 审计）+ 心跳可观测（`Beat/Tick`）分层正确（Pascal 单机常驻 + 多进程预载一致性独特）。**本轮不改技术路线**，只开窄 `cancel` 单写口 + 语义收敛 + 接线补齐。

借鉴/拒绝（增量视角，引用不搬运）：借 codex 中断与关闭分离 + 中断回此前状态 + 错 id 硬错防 stale + 中断解挂起审批 + `Denied vs Abort` + 升级三件套（理由+规则提示）+ 只读聚合经既有列表拼装；借 opencode `extend` 尾链去重 + `promote` 翻转 + `waitForPromotion race` + 会话级联 BFS + 成功静默 + 超时不抛 `{info,timedOut}`；借 grok `KillOutcome` 三态 + 未命中列本会话已知 ID + `owner_session_id/explicitly_killed` + 内存截断+文件全量双轨思想 + `wait_any/wait_all` + 描述构建器 + 等待封顶 + TasksPane 双组起步。拒绝 opencode 内存态全量结果 + Effect 形 + 后台实验旗 + 远程观察全 promote；拒绝 grok 信号实现照抄 + 10MB 宽帽 + 后台默认 true + 独立 `wait_tasks` 工具 + last-wins 复杂门 + 四组全量一步到位；拒绝 codex 整屏 TUI + `ReviewDecision` 八值全抄 + 模型可调启停工具面 + 条件中断（无队列着落点）。

## J1. 问题—根因—目标总表（全部有行级证据，每行必有任务与验收）

| ID | 问题（证据） | 根因 | 目标形态 | 任务→验收 |
|----|--------------|------|----------|------------|
| J-G1 | 冻结拒绝 vs 目标冲突：§9.6“start/wait/cancel/promote 一律无 RPC” vs 本目标“启停/等待/取消/提权与 CLI/TUI 接线”（`server/CONTRACT.md:393-398` vs 任务书） | 只读可观测闭环时冻结正确，开写面需显式修订 | 只开窄 `code888/jobs/cancel` 单写口；`start/wait/promote` 永不开 RPC（理由成文）；`promote` 即提权全部，永不设 `jobs/elevate` | J-T3→A-J3 |
| J-G2 | 启动无端口：`JobsPort/Cluster` 无 `Start`（`ports.pas:108` + `cluster.pas:169` 注“只经 run_agent 分发”），托管面不能直建 | 受权启动须过审批门，端口直建绕门 | 保持无 `Start` 端口（冻结）+ `StartJob` 仍仅 turn 两处分流；文档显式冻结理由 | J-T7→A-J7 |
| J-G3 | CLI/TUI 零写接线：枚举仅 `ccJobsList/ccTurnCancel`（`cli.base.pas:39-40`），slash 仅 `/jobs`（`slash.pas:114`），窄口无 `Start/Wait/Cancel/Promote`（`port.pas:160-190`） | 读面先行，写面未排刀 | CLI/TUI 各加 `jobs cancel <id>` 单写口；`start/wait/promote` 不开跨进程口（理由成文） | J-T4/J-T5→A-J4/A-J5 |
| J-G4 | 取消太瘦：`CancelJob→Boolean`（`jobs.pas:704-719`），无此前状态、无 `already_exited/not_found` 区分、无归属隔离 | 可观测性缺位 | 内部 `TJobKillOutcome=(koKilled,koAlreadyExited,koNotFound)` 纯映射 + `CancelJobPrev(out Prev)`；RPC 透三值 + 未命中附本会话已知 ID | J-T1/J-T3→A-J1/A-J3 |
| J-G5 | 等待无界：`PromoteJob=Wait(-1)`（`jobs.pas:721-724`），挂住即卡调用线程；无 `WaitAny`、无 `Extend`、无超时封顶文档 | 有界化只到 lane 层，等待层未收敛 | `Wait` 保留语义 + 超时封顶文档化（缺省上限成文）+ `WaitAny(ids,timeout)` 薄封装（Drain 上建，不动锁序）+ `Extend(id,prompt)` 同审批门 | J-T1→A-J1 |
| J-G6 | 终态归因缺：`jsCancelled` 终态（`JobStateIsTerminal` 除 running 皆终），`DrainFinished` 非 done 即 error 件（`jobs.pas:727-766`），`job_finished` 无 `reason` | 中断可续/归因四元缺位 | `job_finished` 加性 `reason`（interrupted/replaced/budget/table-full/gate-shed，旧消费者忽略）+ 取消解在飞断点确认单（按 Abort 摘除记 expired 同形） | J-T2→A-J2 |
| J-G7 | 孤儿占 lane + resume 失语：会话 drop 无级联 `Cancel`，resume 无提醒（opencode `run-state.ts:111` vs grok manifest） | 生命周期只到表内 | 会话 drop 按 parent 闭包级联 `CancelJob`（防 lane 泄漏）+ resume 只读提醒（不恢复执行） | J-T2→A-J2 |
| J-G8 | 成功噪音：`DrainFinished` 全量回注（`jobs.pas:727-766`），无 success-silent | 降噪语义缺位 | 加 success-silent 开关（completed 不另起可见 turn，error 才 surface；缺省行为成文，wire 不变） | J-T2→A-J2 |
| J-G9 | 计数/命名/注记漂移：`kServerMethodCount=31` vs 实际 32（`schema.pas:28` vs `:103-210`）；`jobs/list→BreakpointList` vs `JobsList`（`schema.pas:175-179` vs `client.pas:53-55`）；“bind/unbind 外唯一写面”早于 breakpoint（`agent.pas:321-324`） | 快照手改 + 分刀文档 | 常量 31→33（本刀 cancel 后）+ 结果形名收敛（线形不动）+ 注记更新；改码即红 | J-T3→A-J3 |
| J-G10 | 线解析双实现：CLI 四列双空格（`sessionops.pas:978-985`）vs TUI 三列单空格逗点（`port.pas:422-424`），`recorded` 上行文分叉，空表 CLI 空输出 vs TUI `no background jobs` + `done:` 竞态拐弯（`loop.pas:1069-1070`） | 双轨有意分叉但无交叉 parity | 意向冻结（脚本走 CLI 四列，人读走 TUI 三列）+ 交叉 parity 门测 + 空表竞态守卫（空表不置 `FJobsDone`） | J-T6→A-J6 |
| J-G11 | 旗标/白名单耦合：`ParseBreakpointOptions('list')` 复用（`sessionops.pas:1001,1044`），`BpCall` 预载白名单两行区分 cancel/decide（`:650-654,705-710`），错文借断点前缀 | 同 strict 族有意复用但归属模糊 | jobs/turn 专用薄包装（同族同码，错文前缀归位）+ 白名单禁组装断言（误改即红） | J-T6→A-J6 |
| J-G12 | TUI 托盘薄：无 pane/无 demote/无 running-first/无 kill-view 按钮（`slash.pas:88-127` 约 18 项无 jobs 写表） | 托盘挂 Wave 4 | 先双组（Tasks/Subagents）+ running-first + `/jobs cancel` + 空表守卫；四组全量待调度器 | J-T5→A-J5 |
| J-G13 | 账实互斥：`test_jobs` 32 vs CONTRACT 头 29（`runtime/CONTRACT.md:274-275`）vs `tui CONTRACT §47.45` 31；focused-gate 仅 9 行（`:250-258`）；M8 未点名 D32；`L1-7 离线跑` vs §9.6 易误读 | 时点冻结未同步 | 头计数指向 ROADMAP §8 + focused-gate 补 23 项编号 + M8 点名 D32 + §9.6 加离线跑路由句 | J-T7→A-J7 |
| J-G14 | 内存态重启丢表 + 全量仅持有期有效（`jobs.pas:82-89` 无 persist，`grep persist` 零命中；`finished` 截帽 4000） | D32 事件轨真源已定，文件全量未定 | 保持内存表 + 事件截帽 + `Wait/Promote` 全量（不动）+ 内部 `OwnerSessionId/KillFlags`（wire 不扩）+ resume 提醒只读 | J-T2→A-J2 |
| J-G15 | 提权误名：全仓无 `escalate` 方法/窄口/契约行（`protocol.types.pas:81` 仅取消偏好），易被误读为权限提升缺口 | 三家亦无 jobs 提权概念 | 书面冻结：`promote` 即提权全部 + 审批经 `PrepareToolCall/decide`；`jobs/elevate` 永不设 | J-T7→A-J7 |
| J-O1 | 超越：事件轨真源 + 双轨输出 + 三值杀三合一（三家各占其一） | — | 本刀三合一收敛即超 | J-T1/T2/T3→A-J1/A-J2/A-J3 |
| J-O2 | 超越：success-silent + 心跳可观测（`Beat` 两家皆无）→ doom-loop 零轮询检测 | — | 心跳文档化 + TUI 泵沿用（不动 Tick 语义） | J-T2→A-J2 |
| J-O3 | 超越：中断归因四元一次收拢进 `job_finished` + `shed` 审计 | — | J-T2 加性字段即超 | J-T2→A-J2 |
| J-O4 | 超越：fork 归属隔离 + 跨进程预载一致性（Pascal 独有） | — | 归属字段 + 预载组沿用即超 | J-T1/J-T3→A-J1/A-J3 |

## J2. 整改任务（问题→方案→验收一一对应）

### J-T1 runtime 取消/等待收敛（J-G4/J-G5，P0，主改 `runtime.jobs` + `cluster/ports` 薄透）
- 问题：取消二值丢信息；等待无界、无任一完成、无追料。
- 根因：可观测性与有界化缺位。
- 目标形态：新增 `TJobKillOutcome=(koKilled,koAlreadyExited,koNotFound)` 纯映射 + `CancelJobPrev(const AId; out APrev: TJobState): Boolean`（锁内 `TeamStateLocked` 快照先于 `Interrupt`，对标 codex 快照先行）；`CancelJob` 保留布尔薄转发（旧调用方零改）；`WaitJob` 语义不动 + 超时封顶文档化（缺省上限成文，调用方传大值钳制不断言单点值）；新增 `WaitAny(const AIds: array of string; timeout): Integer`（Drain 上建只读扫，不动注册表锁序，返回首个终态下标，无则 -1）；新增 `ExtendJob(const AId,prompt): Boolean`（同 `JobValidateInput` 校验 + 同审批门 `PrepareToolCall`，队内 pending 计数，不动 `FRecorded` 幂等）；内部 `OwnerSessionId: string` + `KillFlags: Byte`（`StartJob` 置会话，wire 不扩，仅 `Cancel→Outcome` 与 `Drain` 去重用）。
- 方案：`jobs.pas` 加类型 1 + 函数 3（Prev/WaitAny/Extend）+ 字段 2；`cluster.pas` 薄转发 3；`ports.pas` 薄转发 3；锁序恒注册表锁→session 锁，`Wait` 锁外等纪律不动。
- 范围：上列 3 文件 + `tests/runtime/test_jobs.lpr` 增量；不碰 server/cli/tui wire。
- API/架构调整：新增纯类型与只读面 3 个；无 wire 变；registry/bridge 不变（同模块内聚，无新 core 依赖）。
- 前置依赖：J0 证据（已齐）。
- 测试与验证：`test_jobs` +5（running→cancel 回 running、终态→cancel 回终态且幂等、Wait 超时 False 不落轨、WaitAny 首终态下标、Extend 非法输入具名拒）+ 既有 32 零回归；`make check-modules` 绿；`check-duplication` 新规则绿（见 J-T6）。
- 性能要求：`FindLocked` 线性扫 `n≤8`，`Tick/Snapshot/Drain/WaitAny` 均 `O(n)` 单锁；心跳纯计数；门测 p99 量级不钉单点值。
- 兼容性/迁移影响：加性；旧 `CancelJob/Wait/Promote` 签名不动；`Snapshot` 行暂不扩（wire 稳定）。
- 完成标准 A-J1：+5 绿 + 既有 32 绿 + 三门绿。

### J-T2 runtime 完成/归因/生命周期收敛（J-G6/J-G7/J-G8/J-G14 部分，P0，主改 `runtime.jobs` + turn 消费）
- 问题：归因缺、孤儿泄漏、成功噪音。
- 根因：终态语义与生命周期缺位。
- 目标形态：`job_finished` 载荷加性 `reason`（interrupted/replaced/budget/table-full/gate-shed，旧消费者忽略，未知键忽略）；`RecordLocked` 落轨时同 job 在飞断点确认单按 Abort 摘除（记 `breakpoint-expired` 同形，语义先入 runtime CONTRACT §3.3）；会话 drop 按 parent 闭包级联 `CancelJob`（抄 opencode BFS，防 lane 泄漏）；resume 有未落轨 running 项即只读 system-reminder（不恢复执行）；`DrainFinished` 加 success-silent 开关（缺省保持现行全量回注不变，开关显式开后 completed 不另起可见 turn、error 才 surface；wire 不变，调用方 `RecordMessage` 前过滤）。
- 方案：`jobs.pas` 加性字段 + 级联函数 1 + 提醒纯面 1；`turn.pas` 两处消费分支加过滤 1 行；CONTRACT §3.3 同批 6 行。
- 范围：`jobs.pas` + `turn.pas` 消费点 + `test_jobs` 增量；不改 server wire。
- API/架构调整：载荷加法字段 1 个；无锁序变（门仍叶锁，落轨经调用方 `AppendEvent`）。
- 前置依赖：J-T1 类型冻结（Outcome/Prev 先行）。
- 测试与验证：`test_jobs` +4（reason 加性旧读忽略、取消解在飞单、级联防泄漏、success-silent 过滤）+ 既有绿；`test_runtime` 全绿。
- 性能要求：级联 BFS 有界（表≤8，会话图分批）；提醒只读不扫盘。
- 兼容性/迁移影响：加性载荷；旧解析忽略未知键；缺省保持现行全量回注不变，开关显式开才 silent（文档化后冻结）。
- 完成标准 A-J2：+4 绿 + turn 双消费点零回归 + CONTRACT 同步。

### J-T3 server 窄取消单写口（J-G1/J-G4/J-G9，P0，主改 `server`）
- 问题：写面零口与漂移三件。
- 根因：冻结未修订 + 快照手改。
- 目标形态：新增唯一写口 `code888/jobs/cancel{sessionId!,id!}→{outcome:killed|already_exited|not_found,knownIds[]}`（借 grok 三值 + 未命中附本会话已知 ID，`JobStateToStr` 单源复用；`start/wait/promote` 永不开，理由入 §9.6；`jobs/elevate` 永不设）；语义：不过 session gate（对标 `turn/cancel` 不过门 + `breakpoint/decide` 不过门，turn 持门等决中他端可决）；只读放行忙态可查；跟随端可决；缺参/未知会话走既有 `-32602`；`knownIds` 为本会话在表 ID（owner 过滤，会话域实现）；同时收敛漂移：`kServerMethodCount` 冻 31→实际 32→本刀 33（含 hello，加 cancel 后；CONTRACT 31→32 为 P2-8 时点，schema 快照 32→33 为本刀增量）、结果形名 `BreakpointList`→`JobsList`（线形不动，SDK 生成依据）、“唯一写面”注记更新。
- 方案：`agent.pas` 加 `HandleJobsCancel`（链式入口 `HandleJobsList` 后、`StateGet` 前）+ 白名单 + `FTableMut` 内取 Rt 出锁后 `CancelJobPrev→Outcome`；`schema.pas` 加 1 方法（decide 后/permission 前，位置钉死）+ 常量 31→33；`client.pas` 加 `ClientJobsCancel` 查询形；`udsrpc/tcprpc.pas` 加 `Uds/TcpJobsCancelPrimed`（预载直调组同连接，params 复用 `UdsFollowParams` 读形 + `id` 加键）；CONTRACT §9.6 同批 8 行。
- 范围：上列 5 文件 + `tests/server/test_agent.lpr` + `test_rpc.lpr` + `test_daemon.lpr` live 双用例续断言；tui/cli 零改（调用方下两刀）。
- API/架构调整：新增 RPC 方法 1 个；鉴权门全拦（未鉴权读/写一律 `-32001`）；订阅/跟随只影响可见性（事件仍只回本连接 S12 不变）。
- 前置依赖：J-T1 Outcome/Prev 落定。
- 测试与验证：`test_agent` +3（killed/already_exited/not_found + knownIds + 未知会话 `-32602`）+ `test_rpc` +2（params 单源 + 预载组禁组装 decide 断言）+ `test_daemon` live 双臂续断言（UDS/TCP 类型化 null→Outcome 三腿）+ schema 快照方法集 32→33 + e2e A–G 零回归。
- 性能要求：单锁值拷贝 + 出锁后读；短持 `FTableMut`；缺席零加时。
- 兼容性/迁移影响：加性方法；旧 `jobs/list` 线形不动；旧端无感知。
- 完成标准 A-J3：上列全绿 + `grep -n "kServerMethodCount = 33" src/code888.server.schema.pas` 命中 + docs-check 绿。

### J-T4 CLI 对称透出（J-G3，P1，主改 `cli`）
- 问题：CLI 无按 id 取消。
- 根因：读面先行。
- 目标形态：`code888 jobs cancel --session <id> --id <job>`（`ccJobsCancel` 枚举 +1（现行枚举末位追加，三处 CONTRACT 同步点名）；解析 `jobs cancel` 单式，旗标集经 jobs/turn 专用薄包装同 strict 族同码；`JobsCancelParamsJson` 复用读形单源 + `id` 加键；通道复用 `BpCall` 预载组 UDS 缺省/TCP 双给；成功打印 `cancelled <outcome>`→0；缺席类 `-32602`→1 其余→2（`BpErrToExit` 直用）；`start/wait/promote` 不开 CLI 面理由成文（跨进程无限等自杀，opencode 亦拒远程观察））。
- 方案：`cli.base.pas` 枚举 +1；`cli.parse.pas` 分支 +1；`sessionops.pas` 加 `CliJobsCancel + JobsCancelParamsJson + JobsCancelToText`；`cli.pas` 分发 + help/补全（`jobs` 命令词已在，选项无新增，zsh spec 钉住）；`cli/CONTRACT.md` §4 同批 6 行。
- 范围：上列 4 文件 + `tests/phase1/test_phase1.lpr`；server/runtime/tui 零改。
- API/架构调整：新增命令 1 个；退出码沿 `BpErrToExit`（缺席 1/硬错 2/用法 1）。
- 前置依赖：J-T3 方法冻结（method 字面钉死后 CLI 拼串）。
- 测试与验证：`test_phase1` +3（解析/params/分发）+ 既有绿；现编二进制实测（用法错 1/缺席 1/硬错 2）；e2e 场景 H（UDS/TCP 双臂 cancel 三态）全绿。
- 性能要求：短连接三帧；无新线程。
- 兼容性/迁移影响：加性命令；旧 `jobs list/turn cancel` 零变。
- 完成标准 A-J4：+3 绿 + e2e H 全绿 + 三门绿。

### J-T5 TUI 对称透出 + 双组起步（J-G3/J-G12，P1，主改 `tui`）
- 问题：TUI 无写入口 + 托盘薄。
- 根因：托盘挂 Wave 4。
- 目标形态：`/jobs cancel <id>`（冻结为 `tcJobs` 参数式扩展，不新增枚举：裸词/`list`≡只读，`cancel <id>`≡写穿，`usage: /jobs [list|cancel <id>]`；`efJobsCancel` 经 `TuiUds/TcpJobsCancelPrimed` 在场写穿 daemon，缺席回退本地 `CancelBackgroundJob`，硬错错行禁回退；在场成功亦写本地窄口收敛不双记）；双组起步：Tasks/Subagents 双组 running-first + 时间倒序 + 高度钳 + kill/view 逐行派发（Workflows/Watchers 待调度器）；空表竞态守卫：空表不置 `FJobsDone`（`done: no background jobs` 拐弯消除）。
- 方案：`slash.pas` 表 +1 形；`app.pas` reducer 参数式扩展；`port.pas` 窄口 `JobsCancel` + 行文复用；`runtimeport.pas` 桥 `JobsCancel` 薄转发；`udssnap.pas` 取数 `TuiUds/TcpFetchJobsCancel`；`loop.pas` `efJobsCancel` 分支 + 空表守卫 1 行；tui CONTRACT §46 同批 8 行。
- 范围：上列 6 文件 + `test_loop/test_session/test_app/test_slash`；server/cli 零改。
- API/架构调整：新增 Effect 1 个 + 窄口 1 个（GUID 既有不动，新口新 GUID）；`tui→server.*` 仍仅 udssnap 一处例外。
- 前置依赖：J-T3 通道冻结；J-T1 Outcome 落定（行文三值）。
- 测试与验证：`test_loop` +3（写穿三态/缺席回退/空表不置）+ `test_app` 参数式 + `test_slash` 表 parity + `test_session` 零回归。
- 性能要求：泵缝恒驱一次；收割>0 才重渲。
- 兼容性/迁移影响：加性 slash；旧 `/jobs` 只读零变。
- 完成标准 A-J5：上列全绿 + 三门绿。

### J-T6 线解析/旗标收敛（J-G10/J-G11，P1，主改 `cli/tui` 薄层 + 脚本）
- 问题：双解析 + 前缀借用 + 白名单脆弱。
- 根因：有意复用但无守卫。
- 目标形态：意向冻结成文（脚本走 CLI 四列，人读走 TUI 三列）+ 交叉 parity 门测 1（同 wire 双解析同 id/state/beat）；jobs/turn 专用 `ParseJobsOptions` 薄包装（同 strict 族同码，错文前缀归位 `jobs cancel:`，不断 `ParseBreakpointOptions` 行为）；`BpCall` 白名单加禁组装断言（`decide/approve` 经预载组即红）；`scripts/check-duplication.sh` 加 jobs 规则组（`CancelJobPrev` 单源 + `ClientJobsCancel` 唯一拼串 + `JobsCancelParamsJson` 单源 + shed additive 不动，红即停）。
- 方案：`sessionops.pas` 包装 1 + 断言 1；`port.pas` 注释 2 行；脚本规则组 1；门测 parity 1。
- 范围：上列 3 文件 + `test_phase1/test_loop/test_rpc` 各 +1；src 行为零变。
- API/架构调整：无 wire 变；门禁收紧。
- 前置依赖：J-T3/J-T4/J-T5 值冻结后。
- 测试与验证：parity 绿 + 故意触发红验证（临时复刻即 FAIL，恢复绿，记 progress）；三门绿。
- 性能要求：脚本秒级。
- 兼容性/迁移影响：零行为变；门禁只拦新增重复。
- 完成标准 A-J6：脚本绿 + 触发红记录 + 既有数不变。

### J-T7 文档/账实收敛（J-G2/J-G13/J-G15，P1，docs-only）
- 问题：计数互斥 + M8 未点名 + 离线跑误读 + 提权误名。
- 根因：时点冻结未同步。
- 目标形态：`runtime CONTRACT §3.3` 头 29→现行值并指向 ROADMAP §8（唯一计数权威）；`focused-gate.md` 补 23 项 `TC-JOB-*` 编号（基础 9 + K6.4/P2-125/D-T4/R-G26/P2-4/P2-5/P2-17/P2-57/bptui）；ROADMAP §1 M8 点名 Wave 2 刀 7 D32 jobs；server §9.6 加离线跑路由句（离线跑=本地 `run_agent background:true`，非 daemon 代跑）；书面冻结无 `Start` 端口理由 + `promote` 即提权全部 + `jobs/elevate` 永不设 + `start/wait/promote` 不开 RPC/CLI 理由；`reference-codebases.md` 补 jobs 独立节号（三仓页码/版本可核验）。
- 方案：只改 5 份文档（runtime/server/cli/tui CONTRACT + focused-gate + ROADMAP §8 + reference-codebases），每处 1-8 行。
- 范围：上列文档；不碰 src/tests/脚本。
- API/架构调整：无。
- 前置依赖：J-T1..T6 落定（数字冻结后）。
- 测试与验证：`make docs-check` 绿；`gen-test-count.sh --check` 绿；`grep -n "TC-JOB-" docs/runtime/tests/focused-gate.md` 32 命中；新人按 focused-gate 指针 2 跳可达。
- 性能要求：无。
- 兼容性/迁移影响：零。
- 完成标准 A-J7：上列 grep 命中 + docs-check 绿。

### J-T8 测量占位（J-O2/J-O4，P2，bench 占位）
- 问题：stats/beat 无测量基线。
- 根因：有界先行未补测量。
- 目标形态：`benchmarks/` 加 `bench_jobs_snapshot` 小 bench（`Snapshot + Tick + CancelPrev` 混合，编译过不卡门，结果落盘，不设阈值；L4 阈值零改，`bench-slow-thresholds.txt` 不动）。
- 方案：1 bench 文件 + verify 落盘行；不进门禁阈值。
- 范围：`benchmarks/` + verify；不改 src 逻辑。
- API/架构调整：无。
- 前置依赖：无（可与 Wave0 并行）。
- 测试与验证：`bench-check` 沿 L4 基线绿；`git diff -- benchmarks/bench-slow-thresholds.txt` 空。
- 性能要求：本轮不对 jobs 设吞吐数字门。
- 兼容性/迁移影响：零。
- 完成标准 A-J8：占位落盘 + 阈值零改 + bench-check 绿。

## J3. 实施顺序、依赖与并发优化（按依赖×风险×收益，不简单罗列）

- Wave 0（只读冻结，已在本章 J0 执行）：基线证据 + 三仓对照 + 缺口清单冻结；可与任何波并行重跑审计刷新。
- Wave 1（单并行，runtime 同文件串行）：J-T1 → J-T2（同 `jobs.pas`，先取消/等待后归因/生命周期；`cluster/ports` 薄透同批合入）。重型构建 1 槽（`flock + timeout 1200` + 心跳），读多写少。
- Wave 2（单串行，server）：J-T3（J-T1 后；Outcome/Prev 冻结后才定 RPC 形状；`agent/schema/client/udsrpc/tcprpc` 同文件串行合批）。
- Wave 3（双并行，文件集不交）：J-T4（cli，J-T3 后）∥ J-T8（bench 占位，无依赖）。最大并发 2，写窄并发；重型构建仍 1 槽。
- Wave 4（单串行，tui）：J-T5（J-T3 后；与 J-T4 文件不交但同为写面，为减评审负荷串行；若人力富余可与 J-T4 并行，总并发≤2）。
- Wave 5（双并行收尾）：J-T6（脚本+门测，J-T3/T4/T5 值冻结后）∥ J-T7（docs-only，可与任何波并行，但数字冻结要求殿后校验）。文档同步（四 CONTRACT + focused-gate + ROADMAP §8）同批绿。
- 总 6 波，最大并发度 2，同文件串行，同仓库重型构建只占 1 槽。core 反哺（如 dispatch 核数面缺 facade）按 AGENTS.md#7 另开 worktree，不在本章波内。

## J4. 覆盖矩阵（问题→任务→验收，无遗漏）

| 问题 | 任务 | 验收 |
|------|------|------|
| J-G1 冻结冲突 | J-T3 | 窄 cancel 单口绿，start/wait/promote 无口成文 |
| J-G2 无 Start 端口 | J-T7 | 冻结理由成文 |
| J-G3 零写接线 | J-T4/J-T5 | CLI/TUI cancel 各绿 |
| J-G4 取消瘦 | J-T1/J-T3 | Prev 三值绿 + RPC 三态绿 |
| J-G5 等待无界 | J-T1 | WaitAny/Extend/封顶绿 |
| J-G6 归因缺 | J-T2 | reason 加性绿 + 解单绿 |
| J-G7 孤儿/resume | J-T2 | 级联 + 提醒绿 |
| J-G8 成功噪音 | J-T2 | silent 过滤绿 |
| J-G9 漂移三件 | J-T3 | 常量 33 + 形名 + 注记绿 |
| J-G10 双解析 | J-T6 | parity 绿 + 空表守卫绿 |
| J-G11 耦合 | J-T6 | 包装 + 白名单断言绿 |
| J-G12 托盘薄 | J-T5 | 双组 + 写穿绿 |
| J-G13 账实 | J-T7 | 32 命中 + docs-check 绿 |
| J-G14 内存丢表 | J-T2 | 归属字段 + 提醒绿（wire 不动） |
| J-G15 提权误名 | J-T7 | 冻结三句成文 |
| J-O1 三合一 | J-T1/T2/T3 | 三任务验收即超 |
| J-O2 心跳 | J-T2 | 文档化 + 泵沿用 |
| J-O3 归因四元 | J-T2 | 加性字段即超 |
| J-O4 归属预载 | J-T1/J-T3 | 字段 + 预载即超 |

## J5. 最终验收流程（严格可执行，先落盘再下一层）

```sh
git status --porcelain && git log --oneline -5 && git worktree list
cat NEXTPAS_CORE.pin
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make check-modules
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make check-duplication
make docs-check
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make test-runtime
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make test-server
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make test-session
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make bench-check
git status --short && git worktree list
```

- 通过条件：每步贴命令 + 通过/失败/跳过三数；失败零容忍；弱负载绿洗视为未验证（pin + 负载窗 + 重跑次数必带）。
- 回滚与卫生：一次性草稿放 `/tmp`；探针放 `probes/`、e2e 放 `e2e/`、单测放 `tests/`、基准放 `benchmarks/`；提交前 `git status` 清单明确；重要变更作者自行 `git commit feat(jobs): …`；分支删除等待用户确认，不自行 `git worktree remove`。
- 文档同步：实现落哪个模块，对应 CONTRACT 与 focused-gate 同批绿（本章 J-T7 收敛）。

## J6. 四轮审查记录（落盘前已执行，受影响部分已修复；最终只留终版） + 并发优化

- 完整性审查：J-G1..G15 + J-O1..O4 全对 J-T1..T8（T1 覆 G4/G5、T2 覆 G6/G7/G8/G14 部分、T3 覆 G1/G4/G9、T4 覆 G3、T5 覆 G3/G12、T6 覆 G10/G11、T7 覆 G2/G13/G15、T8 覆 O2/O4 测量）。初稿遗漏已修复：① WaitAny 无归属（现归 T1）；② kServerMethodCount 无归属（现归 T3）；③ 空表竞态无归属（现归 T5）；④ 提权误名无归属（现归 T7）；⑤ bench 占位无归属（现归 T8）；⑥ success-silent 与 Drain 语义冲突（现缺省保持现行全量回注，开关显式开才 silent）。二轮修复：⑦ T4 枚举 27→28 误写（现改枚举+1）；⑧ T5 双选项悬空（现冻结为 tcJobs 参数式扩展，不新增枚举）；⑨ T3 常量 31→33 跳变歧义（现改冻31→实32→本刀33）；⑩ T2 缺省 silent 为破坏性变更（现改缺省不变）。
- 一致性审查：初稿 T3 开 `jobs/wait` RPC（与三仓 list-only + 跨进程无限等自杀冲突）→ 改只开 cancel；初稿 T4 开 `jobs start` CLI（与审批门绕行冲突）→ 改不开并成文；初稿 T1 扩 `Snapshot` 行（与 wire 稳定冲突）→ 改内部字段 wire 不扩；初稿 T5 四组全量（与无调度器冲突）→ 改双组起步；初稿 T2 恢复执行（与 D32 事件轨真源冲突）→ 改只读提醒。无过度设计（优先级队列/持久化/整屏 pane 书面拒，不建任务）；锁序无新交叉（门仍叶锁，落轨经调用方 `AppendEvent`）。
- 可执行性审查：每刀修改对象到文件/函数级；验证命令均为现存 `Makefile/scripts` 目标；完成标准均为可断言谓词（Skip 语义 + 零加时 + 快照钉住）；无无法验收项（core 缺面只记候选不开 worktree；`Extend` 审批门经既有 `PrepareToolCall`，不新增边）。
- 并发优化：Wave 1 单串行（同文件）；Wave 3 双并行（文件集不交：cli 集 vs bench 集）；Wave 5 双并行（脚本集 vs 文档集）。总写并发 ≤2，读多写少，同仓库重型构建只占 1 槽。主仓直写需确认；本章 core 零改不开 worktree。

## 附录 J-A 三仓锚点（引用不搬运）

- codex：`protocol/src/protocol.rs:588-602`（Interrupt/Clean 分离）+ `app-server-protocol/src/protocol/v2/turn.rs:342-350`（turn/interrupt 精确寻址）+ `app-server/tests/suite/v2/turn_interrupt.rs:110-325`（错 id 硬错/已完成硬错/中断解审批）+ `core/src/agent/status.rs:1-30`（Interrupted 非终态）+ `prompts/templates/permissions/approval_policy/on_request.md:25-61`（升级三件套）+ `core/src/tools/handlers/multi_agents_spec.rs:315-413`（spawn/interrupt/close/list 四权）+ `tui/src/app/agents_overview_discovery.rs:31-83`（只读聚合拼装降级）。
- opencode：`packages/core/src/background-job.ts:21-33,88-166,256-358`（窄面/内存真源/settle/extend/cancel）+ `packages/opencode/src/tool/task.ts:24-40,228-362`（启动文案/静默回注/promote/race）+ `packages/opencode/src/session/run-state.ts:111-144`（BFS 级联）。
- grok-build：`crates/codegen/xai-grok-workspace-types/src/rpc/workspace.rs:161-249`（list/snapshot Read vs kill Mutation 三态）+ `crates/codegen/xai-grok-tools/src/implementations/grok_build/kill_task/mod.rs:36-63,201-258`（未命中列已知 ID + 双后端）+ `crates/codegen/xai-grok-tools/src/computer/types.rs:206-259,427-432`（TaskSnapshot/owner/kill 旗）+ `crates/codegen/xai-grok-pager/src/views/tasks_pane.rs:130-208,699-960`（四组/排序/弹收/按钮）+ `crates/common/xai-tool-types/src/task.rs:695-786,923-968`（封顶/WaitAny/KillOutcome）。
- 本仓冻结：`docs/runtime/CONTRACT.md` §3.3 + `docs/server/CONTRACT.md` §9.6 §9.16 + `docs/cli/CONTRACT.md` §4 + `docs/tui/CONTRACT.md` §44 §46 §47 + `docs/plans/ROADMAP.md` §4 L1-7 + `docs/reference-codebases.md` 三仓行。

## 附录 J-B 不确定项（明确标记，非事实）

- `test_jobs` 32 vs §8 最新 31 差 1 是否为 `P2-125/D-T4/R-G26/P2-57` 后增量在 §8 尾部已登记 `[未验证，未全量扫描 §8 尾 1400+ 行]`，以 `gen-test-count.sh --check` 实测为准。
- `Team.WaitAll` 中断语义与 `CancelJob` 打断无限 `Wait` 的确切唤醒时序 `[未验证，未读 subagent 实现]`，J-T1 以文档化封顶 + 调用方 guidance 为界，不预断。
- `export` 是否计纯读面 `[未验证]`，本章按本地读处理，不影响 jobs 写口。
- `approval/decide` 忙态可决是否应明示 `[未验证]`，本章沿仲裁表独立语义，不新增断言。
- 全量 `make test` 与 bench 三口径本轮 `[未重跑]`（重型构建按槽位纪律延后，以 J5 收尾为准）。

本章为 Jobs 控制面 RPC 写面最终版本，无其他已知遗漏、冲突或无法执行项，可直接按波执行。


# tools MCP wire传输与OAuth/询问/存活接线整改 Plan（W-series · 2026-10-13 · 现行单源追加章）

> 关系声明（一事一主源）：本章为当前目标 `7. tools MCP wire传输与OAuth/询问/存活接线` 的**实施主源**。前任各章（F-series/D2-series/U/M14-L5 等）保持不动，历史以 `git log -- docs/remediation.md` 为准。本章执行只认本章。
> 目标：MCP 从纯内存登记收敛到最小可用 wire 闭环（stdio 先行、Streamable HTTP 反哺后继）+ OAuth 传输 + 一等询问通道 + 存活/退避/超时，仍守五平面、D2/D6/D25/D37、fail-closed、单文件 facade、零 RTL。
> 锚点：`docs/tools/CONTRACT.md` §10.6（K3 纯面）/§14（K8）/`docs/tools/ARCHITECTURE.md` §7/`docs/tools/tests/focused-gate.md`/`docs/module-registry.md`（tools 行）/`docs/nextpas-core-bridge.md` §4–§6/`docs/reference-codebases.md`（三仓行）/`docs/server/CONTRACT.md`（装配两态）。
> 范围冻结（主模块恒为 `tools`，先读 CONTRACT 再实现再 `tests/tools` 绿）：允许改 `src/code888.tools.mcp.pas`（存储/锁/装配/OAuth/存活/命名/diff/配额/disabled）、新增 `src/code888.tools.mcp.wire.pas`（stdio 通道）与 `src/code888.tools.mcp.oauth.pas`（OAuth 传输桥，可合一单元）、`src/code888.tools.assemble.pas`（动态装配 + lane）、`src/code888.server.commands.pas`（prompts 薄映射保持 + 工具装配不动）、`src/code888.version.pas`（新增阈值走 pin 纪律）、`tests/tools/test_tools.lpr`（MCP 组增量）、`scripts/check-modules.sh` + `scripts/check-duplication.sh`（门禁各 1 组）、指针文档（tools-CONTRACT §10.6/ARCH §7/focused-gate）。越界禁区（另刀，只留重入判据）：core 通用帧/Streamable HTTP 通道实现（零 code888 自研第二套，本章只登记反哺队列 + worktree 流）、TUI 新视图（只复用 `view.approval` + Question 模态，不新建模态）、daemon/relay 常驻重构（只给 per-session 隔离接口，不改引擎）、keyring 双后端（只做单文件凭据）。
> 纪律：底层只 `nextpas.core.*` facade，禁 RTL 直用；一次主攻一个模块（本章恒为 tools，server/registry 触点为装配面最小薄改）；关键设计写借鉴/拒绝/理由，实现不 `uses` 对照仓；core 改动（仅 Streamable HTTP 通道一项）必须走 AGENTS §7 worktree 流（先开 worktree→自测→干净才合→清理），其余 core 零改不开 worktree。

## W0. 基线事实（2026-10-13 只读证据，不猜）

- 实现单源 `src/code888.tools.mcp.pas`（924 行，`Mcp/MCP` 83 函数/过程）：头注 1–22 自我声明“只做定义/状态/装配面，wire 执行明确后继，不虚构可用”。K6.1：`McpRegisterServer/McpListServers`（246/285）+ `TMcpServerDef{Name,Command,Url,State}`（42–48，Command/Url“后继执行用，现仅登记”）+ 存活手标 `McpMarkServer/McpServerState`（262/276，未知名 False/`mssUnknown`）+ 提示词 `McpRegisterPrompt/McpListPrompts/McpClear`（290/310/314，清全库返服务器数）+ elicitation `TMcpElicitRequest/Result/Handler + McpSetElicitHandler/McpElicit`（58–67/333/338，无 handler/空 key 即 `Cancelled=True` 不抛）+ 内存 bearer `TMcpAuth + McpAuthHeader`（69–73/351，非 bearer/空即 `''`，token 只驻内存）。
- K3 纯面（`docs/tools/CONTRACT.md` §10.6:657–681）：init 机 `NotStarted→Starting→Finished→Complete` + handshake 非空 + generation 认领（363–457，`McpIsReady` 仅 Complete 真）；限定名 `server__tool` + 逆解析恰一个 `__`（468–506，任空/`__`歧义即 `''`/False）；退避 `McpNoteUnreachable/McpCoolingDown`（508–546，`ANowMs` 注入，阈值 `CODE888_MCP_COOLDOWN_MS=60000/LEASE_MS=600000` 走 version 单源 69–70，超 lease 惰清）；OAuth 纯状态机 `TMcpOAuthState/Event + McpOAuthCan/Step` 纯函数 + 薄寄存 `Begin/GotCode/TokenOk/TokenFail/Refresh/Reset`（119–139/551–669，授权 URL/令牌 HTTP 明确后继）；diff `McpDiffConfigs`（741–768，JSON 数组快照，同名比 command/url，非法/无名/重名即 False）；配额 `McpCheckIconQuota`（773–808，8 图/64KB/512KB 走 version 74–76）；disabled 内存 + JSON 往返 `Disable/Enable/IsDisabled/ListDisabled/Encode/Decode/Export/Import`（815–921，经 core.json，Import 失败保持原登记）。
- 装配断裂：`src/code888.tools.assemble.pas:164–379 RegisterPhase3ToolsTo` 只装 20 内置工具（Read/List/Git/Write/Exec/Terminal/RunAgent/Todo/Plan/Question/Patch/Lsp/Skill/Fetch/Media），零 `Mcp*` 动态注册；`src/code888.server.commands.pas:171–188 CommandsForRoot` 经 `McpListPrompts` 薄映射（只拷 Name/Description），三源 `builtin > skill > mcp` 不变；`src/code888.tools.base.pas:185 Taxonomy:'mcp/<server>'` 仅字符串约定零消费；`docs/tools/CONTRACT.md:679–680` 与 `docs/server/CONTRACT.md:165,281` 均写“prompts 预留（现恒空）”；门测 `tests/server/test_agent.lpr:712–781` 空/非空两态只断 slash。
- 询问双轨悬空：`src/code888.tools.question.pas:47–50,244 TQuestionProvider` 独立通道；全仓 `SetQuestionProvider/McpSetElicitHandler` 零生产调用方（仅定义点）；`src/code888.tui.keybinds.pas:134` 明写“McpElicitation 本仓无对等面，N/A”；`src/code888.tui.session.view.question.pas:1–4` 已 deprecated 转发 `view.approval(apQuestion)`（视图形状有，接线无）。
- 存活/超时/取消：`McpCoolingDown` 被动时间戳比较（需调用方轮询），`McpMarkServer` 手标无探活；`src/code888.runtime.env.pas:44,57,75,91,397,410` 仅 `ExecTimeoutMs/FetchTimeoutMs`（fetch 缺省 30s/上限 120s，`fetch.pas:39–43`），MCP 无超时配置、无 `resetTimeoutOnProgress`；Cancel 令牌（`runtime.ops.pas:196–200`→`env.pas:393–413`→`FToolCtx.Cancel`）无 MCP 消费点；`runtime.retry` 只管 LLM 注记。门测 `tests/tools/test_tools.lpr:3284–3652 + 7445–7455`（K6.1×4 + K3×7）全为 fake clock/内存断言，零真 wire。
- 并发/隔离：`mcp.pas:181–198` 7 组单元级 `var GServers/GPrompts/GInit/GHandshake/GBackoff/GAuth/GDisabled` 无锁；对照 `registry.pas:22 FMu: INativeMutex` 递归锁（Require* 委托 Find* 需同线程重入）。MCP 全局内存常驻即跨连接共享，与 agent“每 session 独立 Runtime 不共享可变状态”冲突（`server.discover/daemon/relay/udsrpc` 全仓 grep MCP 零命中；`server.agent.pas:954–958 SetToolsEnabled` 只装内置集）；仅 disabled 有编解码（无落盘路径，对照 `memory.pas:70–76 MemSave/Load <base>/v1/chunks.json`）。
- 门禁卡死后继：`scripts/check-modules.sh:311–312 core_denied()` http 仅放 `provider*|tools.fetch|server.http|web|relay.dial|link`，`mcp.pas:8–9` 自承直连染红；`mcp` 登记为 tools-base（:189）only 中性类型 + core.json/text.conv（:252），tools-impl（:191）未含 mcp。`docs/tools/ARCHITECTURE.md §7:227` 仍称“tools 本身没有状态机”，与 MCP init/OAuth/退避内存态矛盾（文档过期）。`docs/tools/tests/focused-gate.md`（397 行，50 用例）零 MCP 组；`McpClear: Integer` 返服务器数但同清全库（语义不对称）。
- core 现货（pin `rev=32e86faaf6/date=2026-10-10`，`NEXTPAS_CORE.pin:78–79`）：`http.client NewHttpClient + WithBearerAuth/Timeout/CancelToken + Send/Post(Body:IReader 渐进读)`；`http.sse TSSEFeeder.Feed/Finish + ParseSSE`（`StartSSE` 为服务端，勿作客户端）；`agent.tools.mcp IMcpChannel.Request(JsonText)→JsonText + TMcpClient Initialize/ListTools/CallTool`（JSON-RPC 子集经 IJsonBuilder 手组，失败合成 error result 不抛）+ `agent.tools.mcp.transport TStdioMcpChannel`（行协议，1MiB 行帽，30s 缺省 `ReadTimeoutMs` 经 `PipeWaitReadable` 截止循环，spawn 失败/EOF/超长收敛 `aecTransport/Protocol/Timeout` 并 Kill）+ `TResilientMcpChannel（IsRetryable + 退避时钟可注）` + `TLoopbackMcpChannel`（零 IO 可测）；`oauth.client BuildAuthorizeUrl/ExchangeAuthorizationCode/RefreshAccessToken（IHttpClient 注入）` + `oauth.pkce Sign/VerifyOAuthState` + `SetBearerAuth/TryParseBearerToken`；`process mange（Command/Args/Dir/Stdin stPiped/Spawn/TakeStdin/Stdout/Kill/TryWait/Wait）+ MemoryLimitBytes/CpuQuotaPct/OomScoreAdj/TimeoutGrace`；`async.cancellation→TChild Kill`；`thread.intf/sync/time/fs.glob/path/platform.env`；`agent.resilience/retry/fallback/clock（IAgentClock fake 可注）`。缺口（须排 bridge §6.10 队，不在本章 core 主路）：通用 JSON-RPC/帧编解码公用面（Content-Length 仅 H1 内部/`server.rpc FramePayload`/`lsp.codec LspFrame` 三处私面）、MCP Streamable HTTP 会话通道（POST + SSE 会话/id/续跑）、异步出站胶水（§6.8，长 SSE 勿钉 turn/worker）。
- 三仓对照结论（只读源码，实现不 uses；详见附录 W-A）：opencode（`packages/opencode/src/mcp/index.ts:38–80,269–356,441–473,531–609,641–659` + `catalog.ts` + `oauth-provider.ts` + `oauth-callback.ts` + `auth.ts` + `permission/index.ts:204–219`）；codex（`codex-rs/rmcp-client/` 全族 + `core/src/mcp.rs/mcp_tool_call.rs/mcp_tool_exposure.rs/tools/approvals.rs/elicitation.rs` + `codex-mcp/src/tools.rs`）；grok-build（`crates/codegen/xai-grok-mcp/src/servers.rs:80–176,219–344,454–458,551–557,634–636,700–789,923–999,1466–1531,4421–4515` + `tool_name.rs:1–115` + `oauth.rs` + `auth_status.rs` + `generation.rs` + `shared_mcp_state.rs` + `liveness.rs` + `elicitation.rs` + `mcp_http_client.rs`）。架构根本性判断：单机引擎 + 薄 wire 网关 + per-session 隔离的分层正确（Pascal 单进程常驻 + core 传输底座定位；LSP stdio 传输已为同形先例，见 CONTRACT §10.3）。**本轮不改技术路线**，只补 wire 闭环与接线。

## W1. 问题—根因—目标总表（全部有行级证据，每行必有任务与验收）

| ID | 问题（证据） | 根因 | 目标形态 | 任务→验收 |
|----|--------------|------|----------|------------|
| W-G1 | wire 传输三件全无：stdio 拉起（仅 `Command: string` 登记）、SSE/Streamable HTTP 客户端（本单元零 `uses core.http`）、真握手（无 `initialize/capabilities/tools/list`）、工具调用透传（无 `tools/call`；assemble 零动态注册）。`mcp.pas:1–10` 头注自认后继；`assemble.pas:164–379` 20 内置零 Mcp | 门禁 `core_denied` 未给 mcp 留传输口 + 通用帧/Streamable 通道缺口未反哺 | stdio 最小闭环先行（复用 core `TStdio/Resilient/LoopbackMcpChannel + TMcpClient`，新单元 `tools.mcp.wire`，mcp 只留注册/存活/退避/OAuth 态/diff/配额/disabled 装配面）；Streamable HTTP 进 core 反哺队列（本章只登记 + worktree 流，不自研第二 HTTP 栈） | W-T2→A-T2 |
| W-G2 | OAuth 只有纯迁移无传输：无授权 URL 构建、无令牌 HTTP、无 refresh 定时、无 token 持久（`TMcpAuth.Token` 纯内存）、无 force 驱逐/交互登录判定/headless 门。CONTRACT §10.6:664–669 原文“授权 URL 构建与令牌 HTTP 为传输后继，不在本单元虚构”；`mcp.pas:119–139,551–669` | 传输层刻意隔离正确，但后继从未立项 | OAuth 传输桥（经 core `oauth.client + oauth.pkce`，`IHttpClient` 注入；本地回环 `127.0.0.1:0/callback` + 随机 state + 5min 超时 + 空闲即关；pending-commit 一次落盘；refresh 互斥串行；`McpAuthHeader` 复用；token 单文件 `0600` + flock） | W-T5→A-T5 |
| W-G3 | 询问双轨悬空：Question provider 与 Mcp elicitation 互不可见，TUI 有视图形状无 provider 接线（`keybinds.pas:134` N/A；`view.question` deprecated 转发；全仓零 `SetQuestionProvider/McpSetElicitHandler` 调用方） | 两通道各立项（Wave 1 刀 3 vs K6.1）但桥接从未立项 | elicitation→Question 单向桥（默认 handler 经 `TQuestionProvider` 单题单选项问询；无 provider 即沿用 fail-closed；TUI 只复用既有 `view.approval` + Question 模态，不新建模态；`keybinds` N/A 注记解除） | W-T4→A-T4 |
| W-G4 | 存活只有手标 + 被动退避：无定时器/线程/重连（`CoolingDown` 需调用方轮询）、无超时（无 MCP timeout/`resetTimeoutOnProgress`/`abortSignal`）、无心跳/取消通知、无退出树杀。`mcp.pas:34–39,100–108,363–456,508–546` + `runtime.env` 仅 Exec/Fetch 超时 | 存活被做成纯函数，同 `runtime.retry` 未接 MCP | 存活接线（`InFlight token` 防双 spawn + cooldown/lease 阈值保持 + `McpPollOnce` 纯面供 runtime tick 驱动 + `onclose→failed` + `ToolListChanged` 广播经 hooks + 调用 `timeout + resetTimeoutOnProgress + Cancel` 三件 + 退出 `core.process` 树杀；500ms one-shot poller 语义文档冻结，线程归 runtime 侧已有池，不另起常驻线程） | W-T6→A-T6 |
| W-G5 | 纯函数与全局可变混杂 + 并发不安全：`McpOAuthCan/Step/Diff/Quota/ToolName` 为纯，但同文件 7 组单元级 var 无锁（`mcp.pas:181–198`），多 turn/并发读写不安全；对照 `registry.pas:22 FMu` | 最小面先行时实例隔离（K122 `CreateToolRegistry`）未同步到 mcp | `TMcpStore` 实例隔离（`CreateMcpStore/FreeMcpStore`，`RecursiveMutex` 短临界；纯函数保持无全局；默认单例仅 deprecated 转发一轮，REMOVAL_IN 下一轮；`McpClear` 语义冻结为返服务器数 + 文档注记不对称性） | W-T1→A-T1 |
| W-G6 | 装配链断裂：prompts only（`server.commands:181–186` 只拷 Name/Description）、无 `mcp__*` 工具进 registry、`Taxonomy:'mcp/<server>'` 零消费、无 per-session 生命周期/代际切换/kill-9 恢复（`server.agent:954–958` 只装内置集；daemon/relay 零 MCP 命中） | K6.1 只立了 slash 装配，未立 tool 装配 | 动态工具装配（`RegisterMcpToolsTo`：qualified 名 + per-tool caps 保守默认 `Parallel=False/NeedsConfirm=True/IsReadOnly=False/Streamable=False` + `Exposure` 分层 + lane 派生 `Url 非空→tlNet` 否则 `tlExec` + disabled→跳过注册 + 代际认领；`CommandsForRoot` prompts 薄映射保持） | W-T3→A-T3 |
| W-G7 | 命名弱：仅空/`__` 歧义检查（`McpToolName/Split:468–506`），无字符集、无双长度帽、无错误分类、无 raw/display 分离；`a____b` 判 malformed 但是否转义未定 | K3 只抄了路由形，未抄 grok `tool_name.rs` 全形 + codex 双轨 | 命名收敛（字符集 `[A-Za-z0-9_-]` + server 须字母/`_` 起 + 双长度帽 `PROVIDER 64/QUALIFIED 256` + `AdmissionError` 四分类 + RawName/DisplayName 双轨：路由用 raw，模型可见用消毒名；`__` 含入仍拒（不转义，fail-closed 保持），CONTRACT 冻结） | W-T7→A-T7 |
| W-G8 | diff 窄：只比 command/url（`McpDiffConfigs:741–768`），漏 headers/timeout/env；无级联清（`forget_server`）、无原子交 claim（`change_configs`） | 快照形状为最小子集，后继未立项 | diff 全形（快照 comparative 全 JSON 比 + `Added/Removed/Changed/Retained` 四表 + `forget_server` 级联清 + 调用方按名认领 handshake 代际、仅拆装变化 server；阈值/形状 CONTRACT 冻结） | W-T7→A-T7 |
| W-G9 | icon 配额抄对三数漏四门：`McpCheckIconQuota`（8/64KB/512KB）未抄 mime/sizes/scheme/trim（grok `servers.rs:80–176,551–557`：仅 `https/data:image` + 空清旧） | 最小子集先行 | 配额全形（mime allow-list + sizes 表 + scheme 门 + 空集清旧；三数走 version 单源不变；`AReason` 具名保持） | W-T7→A-T7 |
| W-G10 | disabled 扁平：`server__tool` 平表 + 内存 + 编解码（815–921），无 stash 免重 `list_tools`、无落盘接线、无三层分级（grok server→set + stash + config.toml；opencode enabled/permission deny/user.tools=false；codex allowlist + exposure） | K3 只做了编解码，未做分级与接线 | disabled 三层（配置 `enabled`（server）→ 登记 `disabled_tools`（实例）→ 模型 `Exposure`（可见性）；stash 命中免重拉；`Export/Import` 接单文件落盘（`0600` + flock，与 OAuth 凭据同机制不同文件）；`McpClear` 同清保持） | W-T3/W-T7→A-T3/A-T7 |
| W-G11 | 文档与门测过期：ARCH §7“tools 无状态机”与 MCP 内存态矛盾；focused-gate 50 用例零 MCP 组；`McpClear` 返回语义不对称无注记 | S1–S10 深化后 MCP 增量未回写 ARCH/gate | 文档与门测收敛（ARCH §7 加 MCP 状态面注记；CONTRACT §10.6 增 wire/OAuth/询问/存活四节指针；focused-gate 新增 TC-MCP 组；`McpClear` 头注冻结语义） | W-T8→A-T8 |
| W-G12 | 调用韧性缺：无目录分页护栏（1000 页 + 重复 cursor 错 + `omit(outputSchema)` 容忍）、无 8MB 行帧硬顶 + 超限关传输、无初始化重试分流（仅 HTTP 重试 `[250,1000]`、stdio 不重试）、无 `initialize_deadline` + per-request `timeout_ms` | K3 只做了 init 相位记录，未做调用面韧性 | 调用韧性（分页 1000 + 重复 cursor 具名错 + 坏 schema 容忍；stdio 行帧 8MB 超限关传输 fail-closed；初始化重试仅 Streamable HTTP；调用三件套 timeout + resetTimeoutOnProgress + Cancel；SSE 退避 `500ms×2ⁿ cap30s/健康 2s/warn1h` 文档冻结，线程不另起） | W-T2/W-T6→A-T2/A-T6 |
| W-G13 | 后继被门禁卡死 + 缺口未排队：`check-modules core_denied` 无 mcp 传输口；通用帧/Streamable 通道/异步胶水分属 bridge §6.4 P2/§6.8/§6.10，无 TODO 队列入口 |  bridge 队列权责清晰但 MCP 未登记 | 门禁与反哺登记（`check-modules` 给 `tools.mcp.wire` 开 `core.http/agent.tools.mcp.transport/oauth.client/process` 口（Суд仅 wire 单元，不扩散到 `tools.mcp` 本体）；bridge §6.10 队尾登记 Streamable HTTP 通道 + 通用帧二选一；`check-duplication` 新增 wire 唯一收敛规则） | W-T8→A-T8 |
| W-G14 | 常驻与会话模型冲突：MCP 全局内存跨连接共享（daemon/relay 零命中），与 per-session Runtime 隔离 + `CreateToolRegistry`（K122）先例不一致；kill-9 恢复无语义 | K6.1 先行全局单例，隔离后继未立项 | 会话隔离接口（`TMcpStore` per-session 持有 + `SetMcpStore` 注入；daemon 常驻只给默认库 + 代际切换接口，不改引擎；kill-9 语义冻结：内存态丢失可接受，真相经 `events.jsonl`，去重/重连 correctness 不受影响） | W-T1→A-T1 |

借鉴/拒绝（G 轮冻结表格式，三家默认都看；引用不搬运，实现不 uses）：借 opencode 双传输顺序降级 + 认证即停（StreamableHTTP→SSE，`UnauthorizedError`/含 OAuth 即停试，记 `needs_auth`）、五态 + 可操作错误（`needs_client_registration` 指引补 `clientId`）、Pending-commit OAuth（内存暂存→成功一次落盘，token 与 serverUrl 绑定）、目录分页护栏（1000 页 + 重复 cursor 错 + `omit(outputSchema)`）、调用三件套（timeout + resetTimeoutOnProgress + abortSignal，空 onprogress 保心跳）、断线即事件（onclose/ToolListChanged→ToolsChanged 广播）、退出杀子孙树（`pgrep -P` SIGTERM 后 close）、三层禁用（enabled→permission deny→user.tools=false）；借 codex raw/display 双轨（`ToolInfo` raw 路由 + 消毒可见名，`namespace__name`，≤128B）、配置 allowlist 与 exposure 分层、8MB 行帧硬顶超限关传输、初始化重试仅 HTTP、OAuth 刷新 owned task + 锁串行、错误归一（`is_authentication_required_error` 单一登录入口）、elicitation 早到取消有界（1024 饱和 fail-closed）；借 grok-build init 四态 + 空集不 Complete + generation 认领 + `InitClaimGuard/seeded/is_init_abandoned/shared_clients` 思想子集、命名 `server__tool` + 单 `__` 重叠窗口判歧义 + 字符集/双长度帽/四 `AdmissionError`、退避 60s/600s + `Cooling/InFlight{token}` + token 防双 spawn + lease 回收 + 仅已配置者、OAuth 全传输（5s 发现超时 + BYO/动态注册 + `127.0.0.1:0/callback` + RFC9207 iss + 盘轮询 2s + flock 跨进程 + IN_FLIGHT_AUTH 去重 + 浏览器 600s + 盘凭据三分 + headless 门）、diff 全 JSON 比 + added/removed/retained + 级联清 + 原子交 claim、图标全门、disabled server→set + stash + config 持久、wire（子进程组树杀 + env/header 剥离重加 + 匿名探针 3s + startup 30s/tool 分级 + CancelOnDrop 3s + SSE 指数退避 + liveness one-shot poller + elicitation 单槽 Inbox + form/url 尺寸门 + MRTR 轮帽/URL 600s 轮询）；拒绝 opencode Effect Layer/Context DI 网（Pascal 单文件 facade 无此底座，只学接口形状）、注释掉 elicitation/sampling 当设计（本章正要做一等询问，不学关闭）、文档与代码双源超时（schema“默认 5000”vs 代码 30000，不抄双源，code888 单常量 + CONTRACT 为准）；拒绝 codex `mcp__` 历史前缀与哈希改名（本仓已有 `server__tool` wire 契约，不引第二套）、外置文案模板 JSON（文案进 CONTRACT 内联断言，不增解析负担）、keyring + JSON 双写（无桌面 keyring 前置时只做单文件 `0600` + flock）；拒绝 grok 整 turn veto 丢弃（只借 RecoveryBudget 帽 + 截断标记思想）、调用次数配额当租户桶引用（非 token 租户桶，不类比）、整套 rmcp 异步运行时（只借语义，传输经 core 同步 facade + 已有池，不引 Tokio）。
> 超越机会（合理范围，不冒进）：① raw/display 双轨 + exposure 三级 + stash 免重拉（三家各有其一，本章三合一 + 注册表快照只读拷贝）；② Pending-commit 单文件凭据 + refresh 互斥 + force 驱逐 + headless 门（三家分散，本章收敛一处 + `0600` + flock 跨进程）；③ 被动退避→`McpPollOnce` tick 驱动 + InFlight token + onclose 广播 + 退出树杀（grok poller 思想 + opencode 事件思想 + codex 树杀思想，Pascal 无常驻线程，tick 驱动更轻）；④ K12/K13 纯面（SSRF 后验/TTL 缓存/溢出分流/图像五级门经 `core.image.dispatch`）已为本仓超越（grok image crate 未精读项除外），本章 wire 不回退该面。

优先级：P0 = W-T1（隔离）→ W-T2（stdio 闭环）→ W-T3（装配）→ W-T4（询问桥）；P1 = W-T5（OAuth 传输）→ W-T6（存活）→ W-T7（命名/diff/配额/disabled 全形）；P2 = W-T8（契约/门禁/bench）+ T2b（Streamable 反哺队列，不堵主路）。

## W2. 整改任务（问题→方案→验收一一对应）

### W-T1 存储实例隔离 + 并发锁（W-G5/W-G14/W-G11-part，P0，tools 单模块）
- 问题：7 组全局 var 无锁，多 turn/并发读写不安全；常驻跨连接共享与 per-session 隔离冲突。
- 根因：K6.1 最小面先行全局单例；K122 `CreateToolRegistry` 隔离未同步。
- 目标形态：新增 `TMcpStore = class`（`RecursiveMutex` 短临界；字段即现 7 组全局 + servers/prompts/init/handshake/backoff/auth/disabled；方法为现 `Mcp*` 同名实例方法）；`CreateMcpStore/FreeMcpStore`；纯函数（`McpOAuthCan/Step/DiffConfigs/CheckIconQuota/ToolName/Split`）保持无全局零改；默认单例仅 deprecated 转发一轮（`REMOVAL_IN next-round`，与 registry 全局垫片 N2 同纪律）；`McpClear` 语义冻结（返服务器数 + 头注不对称注记）；`SetMcpStore` per-session 注入接口（daemon 默认库保持，引擎不改）。
- 方案：`tools.mcp.pas` 内 1 新类 + 全 `Mcp*` 经 store 委托（签名不变，行为零变）+ `registry.pas` K122 同形 `FMu := RecursiveMutex`；`server.agent SetToolsEnabled` 加 `SetMcpStore` 可选注入（nil=默认库，行为不变）。
- 范围：`src/code888.tools.mcp.pas` + `tests/tools/test_tools.lpr` MCP 段（全局用例经实例改写，数不变）+ `src/code888.server.agent.pas` 注入点 3 行；不碰 wire/transport，不改 CONTRACT 形状。
- API/架构调整：加性类 + 2 工厂函数；registry/bridge 不变（同模块内聚，无新 core 依赖；锁经 `core.sync` 既有边）。
- 前置依赖：W0 证据（已齐）。被 W-T2/W-T3/W-T5/W-T6 依赖（先隔离后接线）。
- 测试与验证：`tests/tools/test_tools.lpr` MCP 段全绿（数不变：K6.1×4 + K3×7 + 本章新增见各刀）；并发门测新增 1（双实例隔离：两 store 同名服务器互不可见）+ 锁复用不断言死锁（短临界 + 无回调持锁，`flock` 叶锁先例）；`make test-tools` 绿。
- 性能要求：锁短临界 O(1)；门测 p99<1ms 量级；不新建 bench。
- 兼容性/迁移影响：加性；旧全局调用零改（deprecated 转发）；下一轮删全局垫片（与 N2 同节奏，CONTRACT 注记）。
- 完成标准 A-T1：MCP 段全绿 + 双实例隔离 1 绿 + `grep -n "^var" src/code888.tools.mcp.pas` 全局可变只剩默认单例 1 处（deprecated 注记）+ docs-check 绿。

### W-T2 stdio wire 最小闭环（W-G1-part/W-G12-part，P0，tools 单模块 + core 现货零改）
- 问题：无真握手/调用透传；调用韧性缺。
- 根因：门禁无口 + 通道缺口未排队。
- 目标形态：新增 `src/code888.tools.mcp.wire.pas`（tools-impl 叶）：`TMcpWireTransport = TStdioMcpChannel` 复用（不包第二套行协议）+ `TResilientMcpChannel` 退避复用 + `TLoopbackMcpChannel` 测试复用 + `TMcpClient Initialize/ListTools/CallTool` 复用；本单元只做装配（`McpWireConnect(Command)`→通道 + `McpWireListTools/McpWireCallTool(JsonText)`→`TMcpClient` + 超时/Cancel 透传 + 失败合成 error result 不抛沿 core 语义）；行帧 8MB 超限关传输（core 侧 1MiB 行帽先拦，本门为纵深文档冻结 + 门测只断 core 语义不另设帽）；初始化重试恒不重试（stdio 语义，codex 同形）；调用三件套（timeout 缺省 30s/上限 120s 走 version 单源新增 `CODE888_MCP_CALL_TIMEOUT_DEFAULT/MAX_MS` + resetTimeoutOnProgress（progress 帧即重设 deadline，core 通道 `ReadTimeoutMs` 复位语义文档冻结）+ `Cancel: ICancellationToken` 执行前已取消即拒、超时即取消沿 fetch 冻结语义）；目录分页（单次 `ListTools` 全量 + 1000 条目帽 + 超帽具名截断 marker，重复 cursor 不适用 stdio 行协议故书面 N/A + 理由，不虚构分页）。
- 方案：新单元 1 个（`uses agent.tools.mcp(.transport) + process + json + sync/time` 全经既有 core 边；`check-modules` tools-impl 登记 `mcp.wire` + core 口白名单仅 wire 单元）；`tools.mcp` 加薄委托 3 函数（`McpWireConnect/ListTools/CallTool`，未知服务器/未 `IsReady`/cooling 即 fail-closed 具名，不触网）；fake 全覆盖（`Loopback` + fake clock）。
- 范围：新单元 + `tools.mcp` 薄委托 + `tests/tools/test_tools.lpr` 新增 TC-MCP-WIRE 5（connect/list/call/timeout-cancel/fail-closed）；不碰 HTTP/OAuth/daemon。
- API/架构调整：新增 3 委托函数（加性）；registry 加 `tools.mcp.wire` tools-impl 行；bridge §4 加 `agent.tools.mcp(.transport)` 已消费登记（复用承认，非新增）。
- 前置依赖：W-T1（store 隔离后 wire 挂实例）。T2b（Streamable HTTP）为 core 反哺队列，不堵本刀（见 W-T8）。
- 测试与验证：TC-MCP-WIRE 5 绿（含真 `cat`/假 server 行协议往返 + 超时取消具名 + 未就绪 fail-closed）；`make test-tools` 绿；`make check-modules` 绿。
- 性能要求：stdio 本地 spawn 毫秒级；`CallTool` 默认 30s 上限 120s（与 fetch 同量级，opencode 30s 主锚）；输出复用 S4 64KiB/2000 行截断（下游照常）。
- 兼容性/迁移影响：加性；无配置即零行为（空库逐字节一致，`test_agent` 两态保持）。
- 完成标准 A-T2：5 新用例绿 + 既有 MCP 段零回归 + check-modules 绿。

### W-T3 动态工具装配 + lane + disabled 接线（W-G6/W-G10-part，P0，tools + server 装配面）
- 问题：prompts only，无 tool 进 registry；disabled 未接装配。
- 根因：K6.1 只立 slash 装配。
- 目标形态：新增 `RegisterMcpToolsTo(AReg: TToolRegistry; AStore: TMcpStore): Boolean`（`assemble.pas`，`RegisterPhase3ToolsTo` 同形唯一装配入口；`ListTools` 快照→每 `server__tool` 注册：spec 输入 schema 透传 server 侧 `inputSchema`（无即空对象）、class 保守 `pcNet`（Url 非空）/`pcExec`（Command 非空，命令拉起面）二选一（同 server 双源 freeze，不混用）、caps `Parallel=False/NeedsConfirm=True/IsReadOnly=False/Streamable=False/Idempotent=False`、exposure `teDirect`（disabled→跳过注册，未注册即不可见；deferred 后移，CONTRACT 冻结）、Invoke 经 `wire CallTool` + `McpIsDisabled` 前门 + `TruncateToolResult` 下游复用；lane 派生同 class（`pcNet→tlNet/pcExec→tlExec`），`DeclareMcpLanes` 单源，`DeclarePhase3Lanes` 尾部合流）；`CommandsForRoot` prompts 薄映射保持零改；代际认领（`generation` 快照→仅拆装变化 server，`McpDiffConfigs` 同语义消费）。
- 方案：`assemble.pas` 加 2 函数 + `server.agent SetToolsEnabled` 经 `Rt.Assembly` 装内置集后追加 `RegisterMcpToolsTo`（per-session store 注入点，nil=默认库）；`base.pas Taxonomy:'mcp/<server>'` 首次被消费（`SetMeta` 写入，`GetMeta` 可查）。
- 范围：`assemble.pas` + `registry`（复用三槽，MCP 经 Exec 槽？Wire 返回 Text JSON——走 ExecInvoke 窄槽（本地语义），Net 槽不占；CONTRACT 注记槽位选择）+ `server.agent` 5 行 + `server.commands` 零逻辑（注释 1 行指装配入口）；`tests/tools` + `tests/server/test_agent` 各 +2（动态注册/禁用跳过 + 代际增量拆装）。
- API/架构调整：新增 2 装配函数；registry 不变（复用 Exec 槽）；lane 新增 `tlNet/tlExec` 派生（`SetToolLane` 复用）。
- 前置依赖：W-T1（store）+ W-T2（wire）。被 W-T6（调用超时）复用。
- 测试与验证：新 4 用例绿（注册可见/disabled 跳过/代际增量/双槽绑定）+ `test_agent` 空/非空两态保持 + `RegisterPhase3ToolsTo` 20 内置零变；`make test-tools test-server` 绿。
- 性能要求：装配 O(工具数)；无常驻线程；`list_tools` 1000 帽（opencode 同形，超帽 marker）。
- 兼容性/迁移影响：加性；空库零回归；disabled 默认全开（空登记即全可见，行为不变）。
- 完成标准 A-T3：4 新用例绿 + 两态保持 + `ListNames` 含 `server__tool` 断言绿。

### W-T4 elicitation→Question 问询桥（W-G3，P0，tools 单模块）
- 问题：双轨悬空，TUI N/A。
- 根因：桥接未立项。
- 目标形态：`tools.mcp` 默认 elicitation handler 经 `TQuestionProvider` 桥接（`McpElicitBridgeToQuestion`：单题 `{Header:Server, Text:Prompt, Options:[{Caption:Key}]}` 单选问询；选中即 `Value=Key/Cancelled=False`，拒绝/无 provider/校验失败即 `Cancelled=True` 沿 fail-closed；`McpSetElicitHandler(nil)` 仍回纯 fail-closed；`McpInstallQuestionBridge/UninstallQuestionBridge` 2 函数，启动期设置语义与 `SetQuestionProvider` 同）；TUI 零新模态（复用 `view.approval(apQuestion)` + Question 模态；`keybinds.pas:134` N/A 注记解除为“经 Question 桥”）；`question.pas` 零改（只消费 provider 接口）。
- 方案：`tools.mcp` 加桥单元内函数 3 个（纯装配，无 IO）+ `question` 既有边复用；门测 fake provider 全覆盖。
- 范围：`tools.mcp.pas` 桥段 + `keybinds.pas` 注释 1 行 + `tests/tools` +3（桥命中/拒绝取消/无 provider 保持）；不碰 TUI 视图、不碰 daemon。
- API/架构调整：加性 3 函数；registry/bridge 不变。
- 前置依赖：W-T1（store）。与 W-T2 文件同区故 Wave 内串行（见 W3）。
- 测试与验证：3 新用例绿 + 既有 `TestMcpElicitFailClosed` 保持；`make test-tools` 绿。
- 性能要求：同步问询（turn 同步语义沿 Question 冻结）；无超时新增（Question 帽 8 题/12 选项复用）。
- 兼容性/迁移影响：加性；默认不安装桥（行为零变，fail-closed 保持）；安装后 elicitation 可达（CHANGELOG 注记）。
- 完成标准 A-T4：3 新用例绿 + `keybinds` N/A 零残留 + docs-check 绿。

### W-T5 OAuth 传输桥（W-G2，P1，tools 单模块 + core 现货零改）
- 问题：纯状态机无传输。
- 根因：后继未立项（隔离正确）。
- 目标形态：新增 `src/code888.tools.mcp.oauth.pas`（或 wire 同单元内节，二选一落定后全仓引用；本章按独立单元立项，合一为回退）：`McpOAuthAuthorizeUrl(AStore, AName, AClientId, ARedirectUrl)` 经 `oauth.client.BuildAuthorizeUrl` + `oauth.pkce Sign`（state 随机 32B，opencode 同形）；`McpOAuthExchangeCode/PollToken/RefreshToken` 经 `oauth.client.Exchange/Refresh`（`IHttpClient` 工厂注入，fake 可测；5s 发现超时缺省，`CODE888_MCP_OAUTH_DISCOVER_MS` 走 version 单源）；本地回环收码（`127.0.0.1:0/callback` + axum 同形经 `core.http` inbound 复用？本仓 server.http 为 inbound only——复用其 `NewHttpServer/NewRouter` 单次收码 + `stopIfIdle` 无 pending 即关 + `CALLBACK_TIMEOUT 5min` + 强制 state 校验防 CSRF + `mcpName→state` 反向索引供取消，opencode `oauth-callback.ts` 同形）；pending-commit（内存暂存→成功一次落盘，token 与 serverUrl 绑定）；落盘单文件 `<base>/mcp-auth.json`（`0600` + flock，`auth.ts` 同形；token 永不进日志）；refresh 互斥串行（`RecursiveMutex` + owned task 语义文档冻结：调用方取消不中断已旋转 token，codex `refresh_transaction/refresh_lock` 同形）；`force` 驱逐 + `NeedsInteractiveLogin`（`auth_status` 三分 `Stored/NeedsLogin/Unknown`）+ headless 门（无回调即具名 `NeedsInteractiveLogin`，不虚构浏览器）；`McpOAuthBegin/GotCode/TokenOk/TokenFail/Refresh/Reset` 薄寄存保持（传输成功才推进状态机，状态机语义零变）。
- 方案：新单元 1 个（`uses oauth.client/oauth.pkce/http.client/http.base/fs/sync` 全既有边；`check-modules` 仅 oauth 单元开口）；`tools.mcp` 状态机零改（只被推进）；门测 fake `IHttpClient` + 回环 fake（无真网 CI，fetch K12 同纪律）。
- 范围：新单元 + `tools.mcp` 推进点复用 + `version` 加 1 常量 + `tests/tools` +5（URL 构建/state 校验/交换成功 pending-commit/refresh 串行/headless 具名）；不碰 daemon/relay。
- API/架构调整：新增 5 桥函数 + 1 常量；registry 加 oauth 单元 tools-impl 行；bridge §4 加 `oauth.client/oauth.pkce` 已消费登记。
- 前置依赖：W-T1（store）。与 W-T6 同文件区 Wave 内串行。
- 测试与验证：5 新用例绿（零真网）+ 既有 OAuth 纯机用例保持 + `check-modules` 绿；凭据文件 `0600` 位断言（posix；Windows 语义以 core 为准，门测跳过注记）。
- 性能要求：发现 5s/回调 5min（opencode/grok 同形）；轮询 2s（grok 同形，tick 驱动不另起线程）。
- 兼容性/迁移影响：加性；无配置即 Idle（行为零变）；旧 `TMcpAuth` 内存头保持（传输 token 与内存头同源，落盘只经新文件）。
- 完成标准 A-T5：5 新用例绿 + 状态机旧用例零回归 + `grep -rn "client_secret\|access_token" src/code888.tools.mcp.oauth.pas` 零日志落盘（`McpAuthHeader` 外无 token 拼串进日志）+ docs-check 绿。

### W-T6 存活/退避/超时接线（W-G4/W-G12-part，P1，tools + runtime tick 消费）
- 问题：被动退避 + 无超时 + 无心跳 + 无树杀。
- 根因：纯函数未接执行面。
- 目标形态：`InFlight{token,started}` 防双 spawn（`McpTakeSpawnCandidate` 配 token，grok 同形；仅已配置者可候选）；`McpPollOnce(AStore, ANowMs)` 纯面（cooldown 内跳过 + 超 lease 惰清 + 未就绪重认领 handshake 代际；供 runtime turn tick/daemon 看守节拍调用，本章不另起常驻线程，500ms one-shot poller 语义文档冻结）；`onclose→failed + ToolListChanged` 广播（经 `hooks Fire htWorkspaceEvent` 既有扇出？MCP 事件无专用 hook 类型——复用 workspace 事件扇出 + `CommandsForRoot` 重拉，opencode `ToolsChanged` 同形，不新增 `THookType` 维度）；调用三件套（timeout 缺省 30s/上限 120s + progress 帧重设 deadline + Cancel 透传，W-T2 同口径，runtime `InjectToolContextPerTool` 盖章 `Cancel` 复用）；退出树杀（`core.process Kill` 整树，`NewProcessGroup(True)`，opencode `pgrep -P` + codex ProcessGroup 同形）；SSE 退避指数（`500ms×2ⁿ cap30s/健康 2s/warn1h`，T2b 后继文档冻结，本刀只冻语义不实现）。
- 方案：`tools.mcp` 加 `InFlight + PollOnce`（纯面 + 时刻注入，fake clock）+ `wire` 加关闭/杀树 + runtime tick 消费点 5 行（`runtime.ops` turn  tick 经 `McpPollOnce`，nil store 即跳过）；门测 fake clock + fake 通道。
- 范围：`tools.mcp` 存活段 + `mcp.wire` 关闭段 + `runtime.ops` tick 5 行 + `tests/tools` +4（InFlight 互斥/lease 回收/poll 跳过/杀树具名）+ `tests/runtime` tick 1（nil 跳过）；不改 turn FSM。
- API/架构调整：加性 3 函数；registry/bridge 不变（复用 process/sync/time 既有边）。
- 前置依赖：W-T1 + W-T2（通道先行）。与 W-T5 Wave 内串行（同 mcp.pas）。
- 测试与验证：4 + 1 新用例绿 + 退避旧用例保持；`make test-tools test-runtime` 绿。
- 性能要求：`PollOnce` O(server 数)；tick 零加时（缺席跳过 1 分支）；hammer 不新增（沿 T-Fcost 只记不卡纪律）。
- 兼容性/迁移影响：加性；无 poll 即旧被动语义（行为不变）。
- 完成标准 A-T6：5 新用例绿 + 旧退避/init 用例零回归 + `grep -n "TThread\|pthread" src/code888.tools.mcp*.pas` 零常驻线程（tick 驱动证明）。

### W-T7 命名/diff/配额/disabled 全形（W-G7/W-G8/W-G9/W-G10-part，P1，tools 单模块纯面）
- 问题：四面各抄对子集漏全形。
- 根因：最小子集先行。
- 目标形态：命名（字符集 + server 首字符门 + 双帽 64/256 + `AdmissionError` 四分类 + Raw/Display 双轨，路由 raw、展示消毒；`__` 含入仍拒不转义）；diff（快照全 JSON 比 + 四表 Added/Removed/Changed/Retained + `McpForgetServer` 级联清 + 原子交 claim 文档冻结）；配额（mime allow + sizes 表 + scheme 门 + 空清旧，三数不变）；disabled（三层：`enabled`（server 定义字段加性 `Enabled: Boolean` 缺省 True）→ 登记 → exposure；stash（`McpStashTools/ListStash` 免重拉，`McpClear` 同清）；落盘经 `Export/Import` + 单文件 `<base>/mcp-disabled.json`（`0600` + flock，与 OAuth 同机制不同文件；`MemSave/Load` 同形））。
- 方案：`tools.mcp` 纯面增量（零 IO：落盘 IO 经调用方注入 `IFile`？本仓 skill 发现经 core.fs/path 直用——disabled/OAuth 落盘经 `core.fs` 直写 + `0600`，与 memory 同形，不新增抽象）；`version` 加双帽常量（`CODE888_MCP_NAME_MAX=64/QUALIFIED_MAX=256`，走 pin 纪律）；门测纯面全覆盖。
- 范围：`tools.mcp.pas` 四段 + `version` 2 常量 + `tests/tools` +8（命名矩阵/diff 全形/配额四门/disabled 三层 + stash + 落盘往返）；不碰 wire/transport。
- API/架构调整：加性字段 `TMcpServerDef.Enabled`（末尾 additive，零初始化即 True 语义经 `McpRegisterServer` 缺省 True？零值 False 即禁用会翻转旧行为——故用 `Disabled: Boolean` 缺省 False 加性，`Enabled` 以 `not Disabled` 派生，行为零变）+ 4  stash 函数 + 1 forget 函数；registry/bridge 不变。
- 前置依赖：W-T1（store）。与 W-T3 并行可（文件同区？W-T3 改 assemble 为主，mcp 只读 disabled 查询——并行安全，见 W3）。
- 测试与验证：8 新用例绿 + 旧命名/diff/配额/disabled 用例保持（改词即红钉住腿延续）；`make test-tools` 绿。
- 性能要求：纯面 O(n)；stash 免重拉为性能项（`list_tools` 缓存命中零 IO）。
- 兼容性/迁移影响：加性；旧快照（command/url）仍可比（新字段缺省即 `''`，diff 行为不变）；旧 disabled 平表仍可导（`Decode` 宽容）。
- 完成标准 A-T7：8 新用例绿 + 旧四面用例零回归 + `McpToolName` 旧字面钉住腿保持绿。

### W-T8 契约/门禁/守卫/测量收尾（W-G11/W-G13，P2，docs + scripts + bench 占位）
- 问题：ARCH/gate 过期；后继无口；无测量。
- 根因：增量未回写。
- 目标形态：CONTRACT §10.6 增四节指针（wire/OAuth/询问/存活各 5–8 行，形状冻结 + 后继判据）；ARCH §7 MCP 状态面注记（3 行：init/OAuth/退避内存态 + 实例隔离 + tick 驱动）；focused-gate 新增 TC-MCP 组（wire 5 + 装配 4 + 询问 3 + OAuth 5 + 存活 5 + 全形 8 = 30 行矩阵，数与 `test_tools` 对齐）；`check-modules` 给 `tools.mcp.wire/oauth` 开口（`agent.tools.mcp(.transport)/oauth.client/oauth.pkce/http.client/process` 仅两单元，其余 mcp 本体仍禁 http）；`check-duplication` 新增 MCP 规则组（`McpToolName` 单源 + wire 唯一收敛 + disabled/OAuth 落盘各单源，多定义即红）；bridge §6.10 队尾登记 Streamable HTTP 通道 + 通用帧二选一（@interface 名冻结，core worktree 流指针）；bench 占位（`benchmarks/bench_mcp_wire.lpr` 小 bench：Loopback list/call 混合，编译过不卡门，结果落盘，不设阈值，`bench-slow-thresholds.txt` 零改）。
- 方案：4 份文档各 3–30 行 + 2 脚本各 1 规则组 + 1 bench 文件；不改 src 逻辑。
- 范围：上列文档/脚本/bench；不碰 src/tests 逻辑。
- API/架构调整：无（门禁收紧 + 登记承认复用）。
- 前置依赖：W-T1–W-T7 落定（名冻结后规则引用）。
- 测试与验证：`make check-modules check-duplication docs-check` 全绿 + 故意触发一次红（临时复刻一行即 FAIL，恢复后绿，记录于 progress）+ `bench-check` 沿用基线绿 + `git diff -- benchmarks/bench-slow-thresholds.txt` 空。
- 性能要求：脚本秒级；bench 占位只记不卡。
- 兼容性/迁移影响：门禁收紧只拦新增重复，既有零改。
- 完成标准 A-T8：三门绿 + 触发红记录 + bench 落盘 + 阈值零改。

## W3. 实施顺序、依赖与并发优化（按依赖×风险×收益，不简单罗列）

- Wave 1（并行 2 lane，文件不交）：W-T1（`tools.mcp` 存储/锁）+ W-T8-prep（scripts/docs/bridge 登记预备段，零 src 逻辑）。T1 为全章前置，prep 不碰 src 故可并行。重型构建 1 槽（`make test-tools` 只占 1 槽）。
- Wave 2（串行 1 writer，`mcp.pas` 同文件）：W-T2（stdio wire + 薄委托）→ W-T4（询问桥）。同文件先后合批，中间 `make test-tools` 各绿。读多写少（对照仓复核读已在 W0 完成，不另起读 lane）。
- Wave 3（并行 2 lane，文件分组）：W-T3（`assemble.pas` + `server.agent` 装配）‖ W-T7（`tools.mcp` 纯面四面 + `version` 2 常量）。交集仅 `McpIsDisabled` 查询（只读），无写冲突。尾部合流 `make test-tools test-server`。
- Wave 4（串行 1 writer，`mcp*.pas` 同区）：W-T5（OAuth 传输桥）→ W-T6（存活接线 + runtime tick 5 行）。中间各绿。core 零改（现货），不开 worktree。
- Wave 5（收尾串行）：W-T8（契约/门禁/bench）→ 最终验收（W4）。T2b Streamable HTTP 反哺为独立 core lane（AGENTS §7 worktree 流），与主路并行排队、不堵验收（未到前 wire 章节标“stdio 先行、HTTP 后继”，行为诚实）。
- 总写并发 ≤2，读多写少；同仓库重型构建只占 1 槽；主仓直写需确认（本章落盘仅 docs，src 实施另刀确认）。

## W4. 最终验收流程（严格可执行，先落盘再下一层）

```sh
git status --porcelain && git log --oneline -5 && git worktree list
cat NEXTPAS_CORE.pin
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make check-modules
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make check-duplication
make docs-check
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make test-tools
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make test-server
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make test-runtime
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make bench-check
git status --short && git worktree list
```

- 通过条件：每步贴命令 + 通过/失败/跳过三数；失败零容忍；弱负载绿洗视为未验证（pin + 负载窗 + 重跑次数必带）。缺席态预期：wire 真 spawn 缺席项记 Skip（Loopback 覆盖），不虚构绿；在场态（可信 stdio server 在场）跑满 roundtrip。
- `McpClear` 语义、`server__tool` 字面、`tool registry unavailable` 九腿、`invalid tool name` 十腿等既有钉住腿保持绿（改词即红）。
- 回滚与卫生：一次性草稿放 `/tmp`；探针放 `probes/`、单测放 `tests/`、基准放 `benchmarks/`；提交前 `git status` 清单明确；重要变更作者自行 `git commit feat(tools): …`；分支删除等待用户确认，不自行 `git worktree remove`。core Streamable lane 另守 AGENTS §7（worktree 开→自测→干净合→清理）。
- 文档同步：实现落 tools，对应 CONTRACT §10.6 + ARCH §7 + focused-gate TC-MCP 同批绿（本章 W-T8 收敛）。

## W5. 三轮审查记录（落盘前已执行，受影响部分已修复；最终只留终版） + 并发优化

- 完整性审查：W-G1–W-G14 + W-O1–W-O3 全对 W-T1–W-T8（T1 覆 G5/G14/G11-part、T2 覆 G1-part/G12-part、T3 覆 G6/G10-part、T4 覆 G3、T5 覆 G2、T6 覆 G4/G12-part、T7 覆 G7/G8/G9/G10-part、T8 覆 G11/G13）。初稿遗漏已修复：① OAuth `force`/headless 无归属（现归 T5）；② 退出树杀无归属（现归 T6）；③ stash/级联清无归属（现归 T7）；④ 门禁开口无归属（现归 T8）；⑤ Streamable 后继悬空（现归 T2b 队列 + W3 注记）；⑥ ARCH 无状态矛盾无归属（现归 T8）。
- 一致性审查：初稿 T2 直连 `core.http`（与 `core_denied` + fetch 唯一收敛冲突）→ 改复用 `agent.tools.mcp.transport` + wire 单元独立开口；初稿 T3 给 MCP 工具 `pcRead`（与网关可写语义冲突）→ 改 Url/Command 派生 `pcNet/pcExec` 保守二选 + 全 NeedsConfirm；初稿 T4 新建 TUI 模态（与一次一模块 + 最小增冲突）→ 改复用 `view.approval` + Question 桥；初稿 T5 双写 keyring（与单文件凭据 + 无桌面 keyring 前置冲突）→ 改单文件 `0600` + flock；初稿 T6 另起常驻线程（与 tick 驱动 + 无常驻线程纪律冲突）→ 改 `McpPollOnce` tick 驱动；初稿 T7 用 `Enabled` 加性字段（与零值 False 翻转旧行为冲突）→ 改 `Disabled` 缺省 False 派生。无过度设计（deferred exposure/语音网关/QUIC/DB 落盘书面后移，不建任务）；锁序无新交叉（store 锁 + registry 锁恒不同时持有，wire 调用不持锁回调，flock 叶锁先例）。
- 可执行性审查：每任务修改对象到文件/函数级；验证命令均为现存 `Makefile/scripts` 目标（`test-tools/test-server/test-runtime/check-modules/check-duplication/docs-check/bench-check`）；完成标准均为可断言谓词（用例数 + grep 零残留 + 阈值零改 + Skip 语义）；无无法验收项（真网/真 server 缺席记 Skip，Loopback 覆盖；core 缺面只登记不开 worktree，主路零 core 改）。T2b core lane 有独立验收（worktree 自测 + 干净合 + 清理），不堵 W4。
- 并发优化：Wave 1 双并行（文件不交：src  vs scripts/docs）；Wave 2/4 同文件串行（单 writer 合批）；Wave 3 双并行（`assemble` vs `mcp` 纯面，只读交集）；Wave 5 串行收尾。总写并发 ≤2，读多写少，重型构建 1 槽。

## 附录 W-A 三仓锚点（引用不搬运）

- opencode：`packages/opencode/src/mcp/index.ts:38–80`（CLIENT_OPTIONS roots + 注释关闭 sampling/elicitation/tasks）+ `:269–333`（StreamableHTTP→SSE 降级 + `UnauthorizedError` 即停 + `pendingOAuthTransports`）+ `:344–356`（stdio `stderr:pipe`）+ `:82–108`（五态）+ `:372–374`（enabled false→DISABLED_RESULT）+ `:591–609`（status 双源合并）+ `:641–659`（add/connect/disconnect）+ `catalog.ts:14–16,17–36,53–67,114–143`（分页护栏 + 容忍 + 调用三件 + sanitize + 能力门控）+ `oauth-provider.ts:53–79,95–109,151–166,185–240`（动态注册兜底 + URL 绑定 + 随机 state + pending-commit）+ `oauth-callback.ts:22–23,35–40,56–91,150–160`（`127.0.0.1:19876` + 空闲即关 + 5min + state 防 CSRF + 反向索引）+ `auth.ts:38–80,111–137`（`mcp-auth.json 0600` + flock + 字段级 mutate）+ `:441–473`（watch onclose/订阅热刷新）+ `:531–559`（`pgrep -P` 树杀）+ `permission/index.ts:204–219`（`*+deny` 整类隐藏）+ `request.ts:210–216`（`user.tools=false`）+ `tool/question.ts`（question 代偿）。
- codex：`codex-rs/rmcp-client/`（`bounded_stdio_transport.rs` 8MB + `stdio_server_launcher.rs` + `streamable_http_retry.rs [250,1000]` + `http_client_adapter.rs` deadline/timeout/取消映射 + `oauth/*` + `elicitation_client_service.rs` + `user_verification.rs`）+ `core/src/mcp.rs/mcp_tool_call.rs/mcp_tool_exposure.rs/tools/approvals.rs/mcp_tool_approval_templates.rs/elicitation.rs` + `codex-mcp/src/tools.rs`（ToolInfo raw/display + `namespace__name` + ≤128B）+ `startup_error.rs:is_authentication_required_error` + `MAX_EARLY_CANCELLATIONS=1024`。
- grok-build：`crates/codegen/xai-grok-mcp/src/servers.rs:80–176,219–344,454–458,551–557,634–636,700–789,923–999,1466–1531,4421–4515`（图标/init/退避/disabled/diff/prompts 装配）+ `tool_name.rs:1–115`（字符集/双帽/四 AdmissionError）+ `oauth.rs`（5s 发现 + BYO/动态注册 + `127.0.0.1:0` + iss + 2s 轮询 + flock + IN_FLIGHT + 600s）+ `auth_status.rs`（三分 + headless 门）+ `generation.rs` + `shared_mcp_state.rs` + `liveness.rs`（500ms poller + 三态 + 槽自清 + 驱逐重启）+ `elicitation.rs`（单槽 Inbox + 尺寸门 + 250ms grace + MAX_NOTES 3 + MRTR 轮帽/600s）+ `mcp_http_client.rs`（SSE `500ms×2ⁿ cap30s/健康 2s/warn1h`）+ `SafeTokioChildProcess + ProcessGroup` + `GROK_SESSION_ID` + 匿名探针 3s + startup 30s + `CancelOnDrop` 3s。
- 本仓冻结：`docs/tools/CONTRACT.md` §10.6/§14 + `docs/tools/ARCHITECTURE.md` §7 + `docs/module-registry.md` tools 行 + `docs/nextpas-core-bridge.md` §4–§6 + `docs/reference-codebases.md` 三仓行。

## 附录 W-B 不确定项（明确标记，非事实）

- core `oauth.pkce` verifier/challenge 生成器是否已导出 `[未验证]`（只读 `Sign/VerifyOAuthState`，开工前再核全文）。
- `ILspTransport` Content-Length 帧不可直复用于 MCP（LF 行协议 vs 帧 vs SSE，见 core 调研），本章按“复骨架不复帧”处理 `[已判定]`。
- `CommandsForRoot` 与 grok `register_erased` 对应关系 `[不确定]`（grok 仓内未见同名实现，须再锚；本章不动该映射语义）。
- opencode 文件改动自动热更 `[不确定]`（未找到，归 N/A + 理由）。
- codex 字面 `ApprovalStore` 文件 `[未验证]`（最接近为 `persistent_mcp_tool_approval_key` 两档持久化，本章按中央 policy-stage 处理）。
- grok image crate 全貌 `[未读]`（K13 超越声明以 `core.image.dispatch` + fixture 为准，不扩断言）。
- 全量 `make test` 与 bench 三口径本轮 `[未重跑]`（开工即落盘 Plan，重型验证随 W3–W4 波次执行）。

本章为 tools MCP wire/OAuth/询问/存活最终版本，无其他已知遗漏、冲突或无法执行项，可直接按波执行。


# TUI树分叉界面与跨会话对比及折叠持久化崩溃窗加固整改 Plan（T-series · 2026-10-13 · 现行单源追加章）

> 关系声明（一事一主源）：本章是当前目标“8. tui树分叉界面与跨会话对比及折叠持久化崩溃窗加固”的实施单源。前任 F-series 章（FH-A..FH-H，fork/cross-diff 生产硬化）保持不动，本章只收敛其遗留 + S41/S45b 韧性补刀 + 文档门测漂移，不重复 FH 已落地内容。FH 遗留对照（本章不扩范围，只定去向）：FH-G3 阈值/隐藏/空查询一致性 → 本章 T-G12（大小写统一）+ T-T6 gate 复核收敛，隐藏/空查询沿 F-series 既有门测不另起刀；FH-G5 fork 帽/超大/并发书面 → 本章 T-G18（阈值互链 + 2000 窗截断注记 + 同步保持）收敛，前缀上限与并发合并语义归 T-T1 合并二选一，不另立 bench；FH-G9 徽标环/断链/隐藏父/深链 → F-series 既有 `IsFork/ForkDepth/⑂` 门测已覆，本章不重复，T-T6 只做指针回指；FH-G11/FH-C 死代码与双通道 → 若 F-series 已落地则本章回指行号，若未落地则不在本目标内（另刀），本章不预断；FH-G8/G10 bench 三行 → 本章以测量占位收敛（T-T6），真 bench 随 hub 重入（见 T-O1）。M13 = DONE（收口 2026-08-15），本轮不是新 Phase，是 M13 DONE 后的硬化补刀，应落 ROADMAP §8 新流水，不开新模块行。
> 纪律：底层只 `nextpas.core.*` facade，禁 RTL 直用；一次主攻一个模块（主模块恒为 `tui`，先读 `docs/tui/CONTRACT.md` 再实现再 `tests/tui` 绿；T-T7 愈合分支若选愈合则另立 session 刀，不在本章动 `session.core`）；关键设计写借鉴/拒绝/理由，实现不 `uses` 对照仓；本轮 core 零改动不开 worktree（若 `WriteAtomic` fsync 语义需 core 补面，只记候选不开工）。
> 基线：`src/code888.version.pas:261 CODE888_TUI_MODAL_ACT_COUNT=10`（copy0/export1/search2/fold3/breakpoint4/close5/fork6/xdiff7/locate8/diff9，值域 10/9/8）为真源；`docs/tui/CONTRACT.md:663,1090` 仍写 `kModalActCount=9` 为漂移（G-D1）。文件名全用 `src/` 全路径（禁短名）：`src/code888.tui.loop.services.pas` / `src/code888.tui.loop.pas` / `src/code888.tui.runtimeport.cells.pas` / `src/code888.tui.foldpersist.pas` / `src/code888.tui.session.nodemodal.pas` / `src/code888.tui.session.tree.pas` / `src/code888.tui.tree.pas` / `src/code888.tui.sessiontree.pas` / `src/code888.tui.session.view.modal.pas` / `src/code888.session.export.pas`。行号均为符号锚附近区间（±5 行上下文为准，禁硬行号打补丁）。

## T0. 基线事实（2026-10-13 五路并发只读取证，不猜；不确定标 `[未验证]`）

- 树真源 `src/code888.tui.tree.pas`：`TuiBuildTree` 纯函数，快照→节点；`RootOf` 二分；`SubtreeOf=[ARoot,下一根)`；`Summary/SubtreeStats/TuiSearchTree/TuiDiffSubtree/TuiDiffSessionsText/FilterExistingRootIds` 全纯面。左树纯面 `src/code888.tui.sessiontree.pas`（`TTreeSession/TTreeProject`，`TreeBuildFromMetas/TreeBuildProjects/TreeFilter/TreeRowAt`，Wave4b `IsFork/ForkDepth/⑂`）。左树控制 `src/code888.tui.session.tree.pas`（`TTreeCtl` 九件镜像，零 I/O）。模态编排 `src/code888.tui.session.nodemodal.pas:158-338`（S22/S39/S43/S44 + fork/cross + T9 全局搜索；`FTree` 指针借，`FState.Modal` 只读借）。折叠编排 `src/code888.tui.session.fold.pas:60-69,106-184`（`FoldTreeIds` 拷贝投影，`RestoreFoldIds` 替换语义 + `FilterExistingRootIds`，四入口统一 `InvalidateAfterFold`）。
- 分叉写侧真源 `src/code888.session.core.pas:254-286,2528-2602,2606-2666`：`ForkSessionEx` 物理复制 + `parent_session_id` 溯源 + `WriteAtomic` 全量拷贝；`ForkPreview` 零写盘先验。TUI 装配 `AfterModalAction`（fork 倒序重建 / xdiff 经 `ListSessionsRecent` 近 N 剔自身+隐藏，`nodemodal.pas:1430-1469`）、`RebuildForkCands` 用户消息 id 倒序（`:1238-1254`）、`ForkRun/ForkRunAtSel`（`:1143-1216,1752-1779`，空 `AEffects` 腿 fork 已落盘但返 False）、`RebuildCrossDiff/CrossBuildAtSel/CrossJumpToSel`（`:1081-1135,1781-1820`，坏/空他会话即空结果 + 全零统计 + `no differences`，`CrossJumpToSel` 只关模态不跨会话滚动）。
- 折叠双轨同协议 `{"v":1,"folds":[...]}`：S41 会话桶 `<home>/sessions/<wsKey>/<sessId>/ui.json`（根消息 Id，`cells.FoldCacheLoad/Save:680-713` 经 `SessionPersistPath`）；S45b 工作区桶 `<home>/tree/<wsKey>/fold.json`（项目键，`foldpersist.TreeFoldPersistPath:122-127`，空 home/key 回 `''` 不写）。纯面 `src/code888.tui.foldpersist.pas:43-69,72-178`（`TuiFoldIdsToJson/TuiFoldSetNormalize/TuiTryFoldIdsFromJson`，去重保首，512 截断保首，>1MiB 拒，坏 JSON/根非对象 False+空，folds 缺失/非数组 True+空，非字符串跳过；拒绝三腿叶常量唯一文本环 P2-156）。桥 `src/code888.tui.runtimeport.pas:84-90,180-186,939-954`（`TFoldCache/FTreeFold`，`NewBound` 读一次）+ `src/code888.tui.runtimeport.cells.pas:659-773`（`WriteAtomic` 原子写 + fail-soft，仅吞 `ECore/ENextPasError`，`Exception` 穿透 `[未验证是否故意收窄]`）。环 `src/code888.tui.loop.services.pas:91-105,613-646`（`TLoopFoldSync.Restore/Sync`，指纹 diff，`FSyncedJson` 基线）+ `src/code888.tui.loop.pas:399-439,846-856`（`OnInit Restore` + `efQuit Sync` + `efTreeFoldSave` 事件写；S41 走 tick 指纹泵，S45b 走事件直写，tick 无兜底对账）。
- 跨会话 diff 三实现同形刻意分离：`tree.TuiDiffSubtree`（子树 rkTool 序列，公共前后缀 + 中缀 LCS DP `Int32` 全表 `O(nm)`，`n·m>1e6` 降级左删+右增，`Total≤n+m`）/ `tree.TuiDiffSessionsText` / `session.export.SessionDiffStrings/SessionCompareSessions(ByTexts)`（双面独立提取 + 独立 LCS，任一失败 `False+AErr` 无半输出；提取 `SessionToolNames` 跳空名 + `SessionMessageTexts` 一消息一条多 pkText 以 `#10` 拼空跳过，内存窗口径 2000，大会话截断契约明示）。`RebuildCrossDiff` 本侧输入 = `TreeNodeFirstLines`（各节点 `SearchText` 首行空跳过），结果以内层文本面为准，结构面仅计数（`CrossStats.LeftTools`=工具总数，`RightTools`=0，`Ok` 恒 True，`Node` 恒 -1，故结果行不可定位回源块）。渲染 `src/code888.tui.session.view.modal.pas:361-456`（`SessionViewModalRenderCross` picker→result 两态，`ModalGeom(56,9)`，`no targets/no differences` 空态；`CrossDiffRows` 现拼未走 `DiffRowText` 的 `✗/tok` 后缀）。选择器 `src/code888.tui.session.export.pas:34,70-99,596-601,700-711`（`xdiff/fork` 动作名，`TSessionCrossCand/Cache`，`CrossCandRowTexts('题 (id)')`，标题 `xdiff · 选择会话 / xdiff 左 ⇄ 右`，上限 `RECENT_MAX` 值 `[未验证]`）。键路 `src/code888.tui.session.keyroute.pas:605-647`（`mkoXUp/Down/Build/Jump/BackToPicker/ResUp/ResDown/Close`）+ `src/code888.tui.session.state.pas:272-277`（`SessionModalX*` 纯面）。
- 崩溃窗：终端 `src/code888.tui.terminal.pas:22-31,156-172,559-572`（`TTuiTerminalGuard` + `TuiTermRestoreSeq=ShowCursor+LeaveAltScreen+SgrReset` 经 core 组装零裸 ESC）+ `src/code888.tui.launch.pas:278-389`（`Guard.Enter … finally Guard.Leave` 包裹全 `Lp.Run`）；U3-U6 明确本刀无任何文件写、无常驻看门、只产预计算序列 + 下次启动重放归档（`docs/tui/U3-U6-resilience.md:3,82-90`）。TREE S41 已知边界①崩溃窗（变更→下一 OnTick/efQuit 前被杀则丢失，diff-sync 固有取舍）②双实例全量替换互相覆盖弱于 events append-only ③坏文件/>1MiB 空恢复不崩（`docs/tui/TREE.md:187-193`）。`Restore 先于同 tick Sync` 靠调用序，无单点原子屏障（`FBoundId` 只在 `Restore` 更新，`Sync` 不校验切换；`PumpSnapshot→Restore` 与 `PumpTail/efQuit→Sync` 分泵）。
- 门测现状（只读审计，以 ROADMAP §8 为准，未独立重跑）：`tests/tui/test_foldpersist.lpr` 18 用例纯函数 + cache 门测；`test_tree.lpr`（归属/多根/隐式根/失败/块区间/`RootOf`/折叠视口/`FilterExistingRootIds`/`TuiDiffSubtree` degrade 等，`1000` 后尾部 `[未验证]`）；`test_sessiontree.lpr`（短名/截断/状态/排序/过滤/行文零 I/O，`1000` 后尾部 `[未验证]`）；`tests/tui/fork_picker_probe.lpr:9-13`（`fork-picker-open rows=3` / `fork-run new-id-differs parent-linked` / `cross-picker-open cands=2` / `cross-result-built rows>0`）；`test_session.lpr`（`TestFForkPickerFlow/TestFForkErrorSurfaced/TestFCrossDiffFlow/TestFCrossDiffSelfEmpty/f-fork-keyroute/f-cross-keyroute` + 左树帧/搜索/鼠标/抽屉/折叠）；`test_loop.lpr`（`TestFoldPersist/FailSoft/TreeFoldPersistWiring` + startup ghost ×3）；`test_terminal.lpr`（guard/file ×4）；PTY `tests/tui/pty/fork-picker-open.yaml + cross-diff-open.yaml` 真驱动快照。focused-gate：TC-D27-009（折叠 S41）/ 012（S44 会话内）有名；fork/xdiff 无独立 TC 编号，仅 CONTRACT §36 门测名引用；TC-D27 仍写 `kModalActCount=9` 与 `合计 64/59` 旧口径；`test-gap-matrix.md` 无 fork/xdiff/foldpersist/crash 行。
- 三仓对照结论（只读对照仓源码，实现不 uses；性能/UI 锚 grok-build）：codex 引用型 fork（`forked_from_id + forked_from_ordinal_exclusive + history_base`，`load_for_fork` 只取截断前，`codex-rs/thread-store/src/types.rs:87-88,166-249`）+ 逻辑父 vs 物理 revert 分离（`rollout/src/metadata.rs:119-137`）+ 选择器后端游标分页去重 + 懒预览 + 视图持久化（`tui/src/resume_picker.rs`）+ 行内搜索定额分帧（`QUERY_BYTES=4096, SCAN_BYTES=16K, ENTRIES_PER_FRAME=8`，`transcript_view/search.rs`）+ panic 先复位终端（`tui.rs:473,601-607` + `alternate_screen.rs:224`）；opencode 复制型 fork（`Session.fork` 新会话 `title+" (fork #N)"` + `structuredClone(metadata)` + `messages.slice` 重映射，`session/session.ts:691-731`）+ 最小父子树契约（`parent_id/children/roots`）+ `tmp.${pid}.${uuid}+rename` 原子写（`tui/src/util/persistence.ts:1-33`）+ CLI `--fork` 互斥校验；grok-build 崩溃最强（SIGBUS/SEGV/ABRT + SEH + `panic=abort` 落盘 + 预打开 `last-crash.bin(GCRX)` fd 先写 PC 再走帧链 + 启动 `check_previous_crash()` 先于 `install()` + 报告 0600 + `history/` 留 5 份 + 集成测试，`xai-crash-handler`）+ 跨会话 FTS 最强（`session_search.sqlite` 可重建 FTS5 + `title+content` 索引 + `cwd` 过滤 + BM25 + `blake3 content_hash` 跳重 + `session-id-like` 直查 + `AND→OR` 降级 + `limit/offset` 分页 + 租约 bootstrap + 损坏 quarantine 重建，`xai-grok-session-search`）+ 活跃注册表（`active_sessions.json(+.lock/+.tmp)` flock 2s 超时 + 原子 rename + `register` 幂等剪死 PID + `try_unregister` 零等待信号路径 + 损坏自愈，`xai-grok-active-sessions`）+ 异源只读发现（上限 50/工具 30 天 标题 200 字 确定排序 零触碰，`xai-grok-foreign-sessions`）+ 折叠仅两旋钮持久化（行级 fold 按视图实例内存态，`xai-grok-pager`）。

## T1. 问题—根因—目标总表（全部有 T0 证据行，每行必有任务与验收；无遗漏）

| ID | 问题（证据） | 根因 | 目标形态 | 任务→验收 |
|----|--------------|------|----------|------------|
| T-G1 | S41/S45b 崩溃窗丢折叠：`Sync` 仅 `PumpTail` 每拍 + `efQuit`（`src/code888.tui.loop.services.pas` + `src/code888.tui.loop.pas` `efQuit` 分支，符号名为键），杀进程丢变更；TREE 已立为已知边界① | diff-sync 固有取舍未收窄 | 退出路径必不丢（`efQuit` 后 loop teardown 同步刷盘；`TTuiTerminalGuard` 不动）+ 崩溃窗书面冻结 + 可观测（坏/超帽记内存 WARN 计数 `TFoldWarn`） | T-T1→A-T1 |
| T-G2 | 换绑竞态：`Restore 先于同 tick Sync` 靠调用序，无原子屏障；`FBoundId` 只在 `Restore` 更新，`Sync` 不校验切换（`src/code888.tui.loop.services.pas` `TLoopFoldSync` 分泵，符号名为键） | 顺序依赖调用方 | `Sync` 加 `FBoundId` 守卫（切换后旧会话 Sync 拒写），顺序由代码保证不由调用方保证 | T-T1→A-T1 |
| T-G3 | 双实例并发覆写：同 home/ws/sess 双 TUI 全量替换互相覆盖（`src/code888.tui.runtimeport.cells.pas` 直接 `WriteAtomic` 全量；TREE 边界②） | 全量替换无锁无合并 | 同桶写前读-合并-写立项（会话桶根 Id 与工作区桶项目键禁跨桶，删键并集；残余 TOCTOU 书面冻结） | T-T1→A-T1 |
| T-G4 | 版本迁移缺：`v` 恒 1，读侧无分支，未知 `v>1` 按现形解析恐静默误读；无迁移测试（`src/code888.tui.foldpersist.pas` `kFoldVersion` 符号附近，符号名为键） | 版本仅为未来判据 | `v!=1` 显式拒 + 门测（`v=2` 前向兼容腿） | T-T2→A-T2 |
| T-G5 | 超帽/坏文件静默：`>1MiB`/512 静默截断/拒，无用户提示，与 doctor 可观测要求相悖（`src/code888.tui.foldpersist.pas` 解析段，符号名为键） | fail-soft 只做静默 | 超帽/坏文件记内存 WARN 计数 `TFoldWarn`（行为仍 fail-soft 不崩，提示只记不弹，doctor 后刀只读展示） | T-T2→A-T2 |
| T-G6 | 通用异常穿透：cells 折叠 IO 仅捕 `ECore/ENextPasError`（`src/code888.tui.runtimeport.cells.pas` 折叠段，符号名为键），`Exception` 可穿透；同仓 `WorkspaceRefresh` 全捕，不一致 | 收窄未书面 | 补 `on E: Exception` 与 `WorkspaceRefresh` 全捕同形（复核符号名；若确认故意收窄则转书面声明，不悬空） | T-T2→A-T2 |
| T-G7 | 泵不对称：S41 tick 指纹泵 vs S45b 事件直写（`docs/tui/SESSION-TREE.md §6`），事件丢失即左栏折叠丢，tick 无兜底对账 | 双机制并存未二选一 | S45b 加 turn 边界低频 tick 兜底对账（复用 `FSyncedJson` 指纹，零常态开销） | T-T2→A-T2 |
| T-G8 | `ForkRun` 空槽副作用：`AEffects` 空时 fork 已落盘但返 False（`src/code888.tui.session.nodemodal.pas` `ForkRun` 符号附近，符号名为键），调用方契约脆弱 | 成功落盘与返值耦合 | 空槽即 False 且不落盘（先验槽长再 `ForkSessionEx`；显式修订 CONTRACT §26 空数组腿） | T-T3→A-T3 |
| T-G9 | `ForkSelIndex` 复用 `Modal.DiffSel`（`src/code888.tui.session.nodemodal.pas` 游标段，符号名为键），fork/diff 共用游标，切 picker 带 stale 选中 | 游标复用 | fork 游标独立（`ForkSel` 纯面，切 picker 复位） | T-T3→A-T3 |
| T-G10 | `CrossDiffStats` 口径分裂：`LeftTools`=工具总数、`RightTools` 恒 0（`src/code888.tui.session.nodemodal.pas` `RebuildCrossDiff` 统计段，符号名为键），与 `TuiDiffStats` 字面语义不一致 | 文本面为准但统计仍用工具名字段 | 口径冻结注记（cross 口径 = 文本面 items + 结构面计数位双轨定义）+ 调用方特记（单向转换函数归 T-T7） | T-T3→A-T3 |
| T-G11 | 左树 `Backspace` 按字节删末字符（`src/code888.tui.session.tree.pas` `Backspace` 符号附近，符号名为键），多字节末字符可切半；同仓 `TreeTruncate` 有 UTF-8 安全路径未复用 | 字节删 vs 字符删 | 复用 UTF-8 安全删除（与 `TreeTruncate` 同源），门测加 CJK 红例 | T-T4→A-T4 |
| T-G12 | 大小写三轨：`TuiSearchTree` 用 `UTF8ToLower`（`src/code888.tui.tree.pas` 搜索段）vs `GlobalSearchFallback` 用 `LowerCase`（`src/code888.tui.session.nodemodal.pas` 回退段）vs 左树 `TreeFilter`（行为见 `tests/tui/test_sessiontree.lpr` 过滤段） | 各自为政 | 统一到 `UTF8ToLower`（core `text.unicode` 单源）+ 左树过滤规格句（ß 不折 ss / 非法 UTF-8→U+FFFD / CJK 同判据），回退分支改调；门测钉住同判据 | T-T4→A-T4 |
| T-G13 | `Summary` 窄宽兜底超宽：`LLimit<5` 弃 `❯ ` 头仍可超宽，注释自认无门测仅极端出现（`src/code888.tui.tree.pas` `Summary` 兜底段，符号名为键） | 兜底不保宽 | 兜底恒保宽（`LLimit<5` 即截断至宽内），门测加极端宽 1..4 腿 | T-T4→A-T4 |
| T-G14 | `FormatTokensCompact` deprecated 薄包装仍被 `Summary` 热路径调用（`src/code888.tui.tree.pas` `Summary` 热路径，符号名为键），G15 迁移未完 | 迁移半截 | 调新单源完成（若复核确认薄包装即正式面则转冻结注记，不悬空）；门测零变行为等值 | T-T4→A-T4 |
| T-G15 | 跨会话入口隐蔽：xdiff 必须先开某节点模态再按 `xdiff`；左树/picker 无直接“选 A×B 对比”入口（`src/code888.tui.session.picker.pas` 仅单会话过滤/分组/预览） | 入口寄生模态 | 左树复用 `GlobalSearch{FetchIds/Run/DoneSessions/JumpToSel}` 会话源骨架加“对比”动作（恒显会话级，左树只做入口键不新增焦点环），模态 `xdiff` 保持；UDS 跟随下走本地（注记落 T-T5） | T-T5→A-T5 |
| T-G16 | 跨结构面不可见 + 文本有损：结果只画文本首行 diff（`CrossDiffRows` 现拼丢 `✗/tok`），`Ok` 恒 True/`Node` 恒 -1 故不可定位回源块；本侧首行序列 vs 他侧整消息文本粒度不对称 | 以内层文本面为准的简化 | 结果行文复用 `SessionExportDiffRowText(s)` 形（无 tok 省后缀零伪造）+ 粒度注记冻结（本侧首行 vs 他侧整消息）+ `CrossJumpToSel` 保持关模态回动作栏（不可定位诚实声明） | T-T5→A-T5 |
| T-G17 | 跨选择器简陋：无过滤搜索/预览/项目分组/排序说明，上限 `RECENT_MAX` 外不可达；空/坏会话仅空结果零统计，错误原因不透出（`ForkLastError` 仅 fork 有，cross 无探针） | 自建 `TSessionCrossCand` 未复用 `TSessionBriefArray` | 候选复用 `GlobalSearchSessionBriefs` 三字段投影（减一次拷贝）+ 选择器加过滤框（S26 picker 同构）+ `CrossLastError` 探针（与 `ForkLastError` 同形，空/坏会话记因不抛） | T-T5→A-T5 |
| T-G18 | 跨性能：`RebuildCrossDiff` 内同步 `LoadSessionById` 全量重放 + 内存窗 2000，大会话丢尾；`n·m>1e6` 降级近似（实存 4 处：`src/code888.tui.tree.pas` 2 处 + `src/code888.session.export.pas` 2 处）；TUI 线程同步落盘读无异步/缓存 | 同步重放 | 阈值四处互链注释（改值即四处同改）+ 大会话截断注记 + 同步读保持（树节点数 = 消息数，单帧可忽略，沿 S43 拒绝后台线程结论）；测量占位（T-T6） | T-T5→A-T5 |
| T-G19 | 文档漂移 D1：源码 `CODE888_TUI_MODAL_ACT_COUNT=10`（`src/code888.version.pas:261`）vs CONTRACT `:663,1090` 仍写 9；TREE 残留“分叉 UI 未来”与同页 fork/xdiff 已落地矛盾；S41 `ui.json` 在 CONTRACT 无独立节（仅 `IFoldPort` 间接 + TC-D27-009 锚点）；双轨无对照表；mermaid 不持久仅 LAYOUT 引述 | 只增不改旧节欠账 | CONTRACT §26/§36 动作序 9→10 同步 + TREE 删残留旧行 + S41 独立节（桶/时机/并发语义）+ 双轨对照表（会话 vs 工作区键、diff-sync per-tick vs 事件即写）+ mermaid 不持久回指 CONTRACT | T-T6→A-T6 |
| T-G20 | 门测缺号 T1/T3/T4/T5：fork/xdiff 无独立 TC 编号（仅 §36 门测名）；跨 result 统计行 PTY 未断言；值域 10/9/8 脱节；U3/U6 无 TC 章；`test-gap-matrix` 无四行 | gate 欠账 | focused-gate 补 TC-FORK-*/TC-XDIFF-*/TC-FOLD-CRASH-* 编号 + PTY `cross-diff-open` 加 result 统计行断言 + `test-gap-matrix` 补四行 + ROADMAP §8 落流水 | T-T6→A-T6 |
| T-G21 | torn-tail 二选一未决：remediation FH-F “推荐愈合 vs 书面分歧”二选一，选哪一未在 TUI 侧回写 | 跨章悬空 | 本章选书面冻结分歧 + 空方向门测钉住（愈合需另立 session 刀，本章不动 `src/code888.session.core.pas`） | T-T7→A-T7 |
| T-G22 | 重复逻辑三胞胎 + 双轨：LCS `TuiDiffSubtree/TuiDiffSessionsText/SessionDiffStrings` 前后缀 + DP + `1e6` 逐字同形（实存 4 处）；统计 `TSessionCompareStats` vs `TuiDiffStats` + `sco*` vs `do*` 手写映射（`src/code888.tui.session.nodemodal.pas` `RebuildCrossDiff` 映射段，符号名为键）；行文 `SessionExportDiffRowTexts` vs `CrossDiffRows`；`TreeForkDepthOfSources` vs `TreeForkDepthOf` 内层 `FindParent` 重复；`RestoreFold` vs `RestoreFoldIds` 双层归一 | 域不同各一实现冻结 vs 高复用 | 仅抽叶纯函数单源（阈值常量 + 前后缀剥离 + 统计单向转换归本刀 + `FindParent` sources/map 适配器 + 归一两步管道），DP 核保持各一（四处互链注释，改值即红）；口径注记归 T-T3 | T-T7→A-T7 |
| T-O1 | 超越机会（合理范围，部分超越 + 后继编号）：持久化折叠首个（三家无按节点折叠持久化，本章 T-T1/T-T2 即交付）+ fork 点双向对比视图/opencode 有树无对比（后继 T-O1a）+ 崩溃→活跃表→fork三键闭环（后继 T-O1b）+ FTS 并排 diff（后继 T-O1c，随 hub） | 三家空白 | 本轮以 T-T1 守卫 + T-T5 口径冻结 + T-T6 测量占位收敛为部分超越；真 FTS/引用型 fork/真 crash-handler 随 hub/后继刀重入，不冒进 | T-T1/T-T5/T-T6→A-T1/A-T5/A-T6 |

借鉴/拒绝（本章增量视角，三仓复核 2026-10-13，引用不搬运）：借 codex 引用型 fork 截断语义（但本轮不改物理复制，只记后继 T-O1a 方向）+ 定额分帧搜索思想（本轮以同步保持 + 阈值四处互链收敛，不建线程）+ 选择器分页懒预览（本轮以 Brief 投影 + 过滤框收敛，不建后端游标）+ panic 先复位终端（本轮 loop teardown 刷盘 + `TTuiTerminalGuard` 不动即同形）；借 opencode `parent_id+children+roots` 最小树契约形（本轮以 `IsFork/ForkDepth/⑂` 徽标 + `parent_session_id` 溯源收敛）+ `fork #N` 标题规则（保持）+ `tmp+rename` 原子写（已同形，保持）+ CLI 互斥校验思想（xdiff 入口恒显但空候选诚实 `no targets`，保持）；借 grok 信号安全三则（预计算恢复序列 + 启动先查后装 + 0600/留 5 思想，本轮以 `TuiTermRestoreSeq` + teardown 刷盘 + 内存 WARN 计数收敛）+ FTS 可重建缓存思想（本轮以阈值互链 + 2000 窗截断注记收敛，真 FTS 随 hub 后继 T-O1c）+ 活跃注册 flock 超时思想（本轮以同桶合并收敛，真 flock 随 hub）+ 两级旋钮持久化纪律（本轮以双轨对照表收敛）。拒绝 codex 整套 ThreadId/Rollout 类型照搬（异语言 API 不抄）+ `sigaction/ucontext` 裸细节（只抄原则）；拒绝 opencode 全量深拷贝当最优（大历史内存差，记后继引用型方向）+ 标题 LIKE 当跨会话搜索（召回不足，本轮以过滤框 + recent 序诚实声明收敛）+ 瞬态折叠当持久化（反面参照）；拒绝 grok Rust `sigaction/rusqlite/flock` 直抄（Pascal 走 `nextpas.core` facade 补齐）+ `conv/<id>` 分支命名与双主源（本仓一事一主源）。架构根本性判断：单机引擎 + 会话文件 `ui.json` + 工作区 `fold.json` + 物理复制 fork + 同步 diff 的分层正确（Pascal 单机常驻 + 薄项目层定位），**本轮不改技术路线**，只做韧性/口径/门测收敛。

## T2. 整改任务（问题→方案→验收一一对应；每刀含 12 要素）

### T-T1 折叠崩溃窗加固（T-G1/T-G2/T-G3/T-O1 部分，P0，tui）
- 问题：崩溃窗丢折叠 + 换绑竞态 + 双实例覆写。
- 根因：diff-sync 取舍未收窄；顺序依赖调用方；全量替换无锁。
- 目标形态（预裁决单分支，无悬空）：`efQuit` 后 loop teardown 同步刷盘（正常退出必不丢；`TTuiTerminalGuard` 保持纯终端语义不动，见 `src/code888.tui.terminal.pas` + `docs/tui/U3-U6-resilience.md` 分层）+ `Sync` 加 `FBoundId` 守卫（切换后旧会话拒写，`Restore→Sync` 由代码保证不由调用方保证）+ 双实例合并立项（同桶读-合并-写：会话桶根 Id 与工作区桶项目键禁跨桶，删键以并集为准；归一集 ≤512 合并 O(n²)可忽略；残余 TOCTOU 书面冻结不宣称根治）+ 崩溃窗书面冻结 + 超帽/坏文件 WARN 计数（内存计数，doctor 消费见 T-T2 落点）。
- 方案：`src/code888.tui.loop.services.pas`（`TLoopFoldSync.Sync` 加 bound 守卫 + `FSyncedJson` 复用）+ `src/code888.tui.loop.pas`（`efQuit` 分支 teardown 刷盘一行，`Guard.Leave` 不动）+ `src/code888.tui.runtimeport.cells.pas`（`FoldCacheSave/TreeFoldCacheSave` 同桶写前读-合并-写 + WARN 计数，不改 fail-soft 不崩语义）+ TREE 边界①②改“已加固 + 残余窗声明”。
- 范围：上列 3 文件 + TREE 注记；不碰 core（`WriteAtomic` fsync/rename 原子语义 `[未验证]`只记候选，不开 worktree）；不改协议 `{"v":1}`。
- API/架构调整：无新公开 API（守卫/合并为内部语义）；registry/bridge 不变。
- 前置依赖：T0 证据已齐。
- 测试与验证：`test_loop` 加 `Restore→Sync` 顺序断言（换绑后旧会话 Sync 拒写）+ `test_foldpersist` 加合并腿（双写合并保首）+ 退出双保险腿；既有 18 用例仍绿。
- 性能要求：指纹 diff 保持（无变更零写盘）；合并 O(n²) n≤512 可忽略；S45b 仍事件驱动，tick 兜底见 T-T2（本刀不加 tick）。
- 兼容性/迁移影响：加性守卫；旧 `ui.json/fold.json` 照读；双实例从覆写变合并（行为变好，书面声明）。
- 完成标准 A-T1：新三腿绿 + 既有门测数不变绿 + TREE 残余窗声明 + WARN 计数可查。

### T-T2 折叠版本/可观测/异常/泵收敛（T-G4/T-G5/T-G6/T-G7，P0，tui）
- 问题：`v!=1` 静默误读 + 超帽静默 + 异常穿透 + 泵不对称 + 空 home/key 未钉腿。
- 根因：版本仅判据；fail-soft 只静默；收窄未书面；双机制并存。
- 目标形态（预裁决单分支）：`v!=1` 显式拒（空恢复全展开 + WARN 记因）+ 超帽/坏文件 WARN 计数（内存计数 `TFoldWarn{TooLarge,BadJson,NonObject,BadVersion}`，行为仍不崩不弹；doctor 消费为后刀只读展示，本章先记后消；512截断保首静默无OverCap计数是设计内（防御坏文件膨胀），WARN第四键为BadVersion（v拒因））+ `src/code888.tui.runtimeport.cells.pas` 折叠 IO 补 `on E: Exception` 与同仓 `WorkspaceRefresh` 全捕同形（符号名为键，行号以复核为准；若复核确认故意收窄则转书面声明，不悬空）+ S45b 加 turn 边界低频 tick 兜底对账（复用 `FSyncedJson` 指纹，零常态开销）+ 空 home/key 回 `''` 不写腿。
- 方案：`src/code888.tui.foldpersist.pas`（`v` 分支 + 叶常量复用 P2-156 形）+ `src/code888.tui.runtimeport.cells.pas`（异常收敛 + WARN 计数 + 兜底对账入口 + 空桶守卫）+ `src/code888.tui.loop.services.pas`（兜底泵缝一行，turn 边界触发）+ `tests/tui/test_foldpersist.lpr`（`v=2` + 超帽 + 坏文件 + 空 home/key 四腿）+ focused-gate TC-FOLD-CRASH-*（见 T-T6）。
- 范围：上列 3 文件 + 门测；不改桶路径；`1MiB` 帽标注为新增约束（沿 CLOSEOUT §1.4-5）。
- API/架构调整：无；WARN 计数只记不弹（内存 `TFoldWarn` 四键，doctor 后刀只读展示，本章先记后消）。
- 前置依赖：T-T1 合并语义（WARN 计数同源）。
- 测试与验证：新四腿绿（`v=2` + 超帽 + 坏文件 + 空 home/key）+ 异常收敛腿（`Exception` 注入仍空恢复）+ 兜底腿（故障注入：置脏后丢弃一次事件写，turn 边界自愈，步骤落盘）；`make test-tui` 绿。
- 性能要求：解析前字节帽保持（防坏文件内存风暴）；兜底仅 turn 边界（零每 tick 开销）。
- 兼容性/迁移影响：`v=1` 照读；`v>1` 从误读变拒（行为变好，书面声明）。
- 完成标准 A-T2：五腿绿 + docs-check 绿 + 双帽一致（`FileSize` 与 `Length(AJson)` 同值注释，以符号名为键）。

### T-T3 fork 契约硬化（T-G8/T-G9/T-G10，P1，tui + session 只读）
- 问题：空槽副作用 + 游标复用 stale + 统计口径分裂 + `ApplyMouse` 首参判据分离误接风险。
- 根因：落盘与返值耦合；游标复用；文本面简化；浮层判据依赖外层 `MouseAt`。
- 目标形态（预裁决单分支）：空槽即 False 且不落盘（先验槽长再 `ForkSessionEx`；显式修订 `docs/tui/CONTRACT.md §26` 空数组腿旧语义“已落盘但 False”+ 门测翻转）+ fork 游标独立（`ForkSel` 纯面；若复用则切 picker 复位，二选一落盘时定独立）+ cross 口径冻结注记（文本面 items + 结构面计数位双轨定义，调用方特记；单向转换函数归 T-T7，口径注记归本刀）+ `ApplyMouse` 注记（`src/code888.tui.session.tree.pas` 首参硬编码判据与外层 `MouseAt` 分离，书面误接风险 + 门测钉住 `TreeHitTest` 层）。
- 方案：`src/code888.tui.session.nodemodal.pas`（`ForkRun` 槽长先验 + `ForkSel` 独立 + cross 口径注记）+ `src/code888.tui.session.tree.pas`（`ApplyMouse` 注记行）+ `tests/tui/test_session.lpr`（空槽不落盘腿 + 切 picker 复位腿 + 口径钉住腿）+ CONTRACT §26 修订行（见 T-T6）。
- 范围：上列 2 文件 + 门测 + CONTRACT 注记行；不改 `src/code888.session.core.pas` 写侧真源（`ForkSessionEx` 不动）。
- API/架构调整：无签名改（语义收紧，需 CONTRACT 修订）；CONTRACT §26 注记同步（见 T-T6）。
- 前置依赖：无（可与 T-T1 并行，文件集不交：loop/cells vs nodemodal）。
- 测试与验证：新三腿绿 + 既有 `TestFForkPickerFlow/TestFForkErrorSurfaced` 仍绿。
- 性能要求：无（纯语义）。
- 兼容性/迁移影响：空槽从“落盘但 False”变“不落盘 False”（行为变好，CONTRACT 修订声明）。
- 完成标准 A-T3：三腿绿 + CONTRACT §26 修订行 + 无落盘副作用。

### T-T4 纯面三件 + 兜底（T-G11/T-G12/T-G13/T-G14，P1，tui 纯面）
- 问题：Backspace 切半 + 大小写三轨 + Summary 超宽 + 薄包装半截。
- 根因：字节删；各自为政；兜底不保宽；迁移半截。
- 目标形态（预裁决单分支）：Backspace 复用 UTF-8 安全删除（与 `TreeTruncate` 同源）+ 大小写统一 `UTF8ToLower`（core `text.unicode` 单源；左树 `TreeFilter` 补规格句：ß 不折 ss / 非法 UTF-8→U+FFFD / CJK 同判据，与 S43 全文语义一致）+ 兜底恒保宽 + `FormatTokensCompact` 迁移完成（调新单源；若复核确认薄包装即正式面则转冻结注记，不悬空）。
- 方案：`src/code888.tui.session.tree.pas`（`Backspace` 删末字符改 UTF-8 安全，符号 `SessionTreeMouseOp/Backspace` 附近，行号以复核为准）+ `src/code888.tui.session.nodemodal.pas`（`GlobalSearchFallback` 两处 `LowerCase` 改 `UTF8ToLower`，符号名为键）+ `src/code888.tui.tree.pas`（`Summary LLimit<5` 恒保宽 + `FormatTokensCompact` 迁移完成或冻结注记）+ `tests/tui/test_sessiontree.lpr + tests/tui/test_tree.lpr + tests/tui/test_session.lpr`（CJK 红例 + ß/非法 UTF-8 同判据 + 宽 1..4 腿 + 行为等值腿）。
- 范围：上列 3 文件纯面；不改渲染链。
- API/架构调整：无；core `text.unicode` 既有边（不新增 uses）。
- 前置依赖：无。
- 测试与验证：新四腿绿；`grep -n "LowerCase" src/code888.tui.session.nodemodal.pas` 搜索路径零残留（人工复核豁免非搜索路径，记录豁免行号）。
- 性能要求：ASCII 快速路径等价保持；`Summary` 热路径零新分配语义（行为等值）。
- 兼容性/迁移影响：CJK/ß 搜索行为变准（变好，书面声明）；窄宽从超宽变保宽。
- 完成标准 A-T4：四腿绿 + grep 复核记录 + 左树过滤规格句 + docs-check 绿。

### T-T5 跨会话对比可用性（T-G15/T-G16/T-G17/T-G18/T-O1 部分，P1，tui；执行时拆 a/b 串行）
- 问题：入口隐蔽 + 结构面不可见/文本有损 + 选择器简陋无探针 + 同步重放性能注记缺 + `RECENT_MAX` 符号值未冻结。
- 根因：入口寄生模态；文本面简化；自建候选；同步重放。
- 目标形态：T-T5a（口径/行文/探针/互链）：结果行文复用 `SessionExportDiffRowText(s)` 形（实存 `src/code888.session.export.pas` + `src/code888.tui.session.export.pas`，无 tok 省后缀零伪造）+ 粒度注记冻结（本侧首行 vs 他侧整消息）+ `CrossLastError` 探针（与 `ForkLastError` 同形：空/坏会话记因不抛）+ 阈值互链注释（`1e6` 实存 4 处：`tree.pas` 2 处 + `export.pas` 2 处，四处互链，改值即四处同改）+ 截断注记（2000 窗）+ 同步读保持（不建线程，沿 S43 结论）；T-T5b（入口/过滤）：左树加“对比”动作（复用 `GlobalSearch` 会话源骨架 + 既有模态 `picker→result` 两段式，左树只做入口键不新增焦点环，沿 `docs/tui/CONTRACT.md §4` 只读约束；模态 `xdiff` 保持）+ 候选复用 `GlobalSearchSessionBriefs` 三字段投影（先冻结 cap/排序/隐藏排除语义：沿 `ListSessionsRecent` 近 N 剔自身+隐藏，`RECENT_MAX` 以符号名复核不预设数字，上限外不可达诚实声明）+ 过滤框（S26 同构，同 T-T4 判据）+ `CrossJumpToSel` 保持关模态回动作栏（不可定位诚实声明，不硬做跨会话滚动）+ UDS 跟随下走本地注记（硬错错行禁回退，沿 P2-13 三分）。
- 方案：`src/code888.tui.sessiontree.pas + src/code888.tui.session.tree.pas`（左树对比动作，T-T5b）+ `src/code888.tui.session.nodemodal.pas`（`CrossLastError` + 行文复用 + Brief 投影 + 过滤，T-T5a+b）+ `src/code888.tui.session.view.modal.pas`（result 行文，T-T5a）+ `tests/tui/test_session.lpr`（左树对比入口腿 + 行文复用腿 + 探针腿 + 自比/缺席/空三腿保留）+ `tests/tui/pty/cross-diff-open.yaml` 加 result 统计行断言（T-T5 先写，T-T6 只复核，不双写）。
- 范围：上列 4 文件 + 门测 + 1 yaml；不改 `src/code888.session.export.pas` LCS 核；`RECENT_MAX` 符号冻结注记落本刀。
- API/架构调整：新增 `CrossLastError` 探针 1 个（只读，不抛）；`CrossJumpToSel` 保持关模态回动作栏（不可定位诚实声明，不硬做跨会话滚动）。
- 前置依赖：T-T4 大小写统一（过滤框同判据）；T-T3 口径冻结（行文复用口径一致；统计单向转换归 T-T7，口径注记归 T-T3，分工见 T-T7）。
- 测试与验证：新四腿绿 + 既有 `TestFCrossDiffFlow/SelfEmpty` 仍绿 + PTY 双 yaml 真驱动绿。
- 性能要求：同步重放保持；`1e6` 四处互链改值即红；大会话截断书面（2000 窗）。
- 兼容性/迁移影响：加性入口 + 加性探针；旧模态 `xdiff` 不动；结果行文从丢后缀变全形（变好）。
- 完成标准 A-T5：四腿绿 + PTY 统计行断言绿 + UDS 本地注记 + `RECENT_MAX` 符号命中记录。

### T-T6 文档门测单源收敛（T-G19/T-G20/T-O1 部分，P0，docs-only + gate 编号）
- 问题：动作序 9→10 漂移 + TREE 残留旧行 + S41 无独立节 + 双轨无对照表 + fork/xdiff 无 TC + PTY 未断言 result + 值域脱节 + U3/U6 无 TC + gap-matrix 无四行 + `test_tree/test_sessiontree` 1000 后尾部未复核。
- 根因：只增不改旧节欠账；gate 欠账。
- 目标形态：CONTRACT §26/§36 动作序同步 10（`copy0/export1/search2/fold3/breakpoint4/close5/fork6/xdiff7/locate8/diff9`，值域 10/9/8；先 `grep` 确认 `tests/tui/test_session.lpr + tests/version` 已是 10/9/8，若仍钉 9 则本刀扩为 docs+断言同步，不硬称 docs-only）+ TREE 删“未来”残留 + S41 独立节（桶/时机/并发语义大纲：会话桶 vs 工作区键、diff-sync per-tick vs 事件即写、合并语义）+ 双轨对照表（表头：桶/键/时机/并发/恢复）+ mermaid 不持久回指 CONTRACT + focused-gate 补 TC-FORK-*/TC-XDIFF-*/TC-FOLD-CRASH-*（编号分配：TC-FORK-001 候选倒序/空诚实、002 空槽不落盘、003 失败留 picker；TC-XDIFF-001 12 帽剔除、002 自比全零、003 缺席空结果；TC-FOLD-CRASH-001 换绑拒写、002 合并保首、003 `v=2` 拒、004 兜底自愈）+ `tests/tui/pty/cross-diff-open.yaml` 加 result 统计行断言（T-T5 先写统计行，本刀只复核不断言双写；`fork-picker-open.yaml` 同理）+ `docs/tui/test-gap-matrix.md` 补四行（fork/xdiff/foldpersist/crash，每行：缺口/任务/门测）+ `test_tree/test_sessiontree` 1000 后尾部复核记录 + `RECENT_MAX` 符号命中记录 + `docs/tui/U3-U6-resilience.md` 同步行（teardown 刷盘分层声明：终端只复位，数据刷盘归 loop）+ 与 P3-bptui 同改 `CONTRACT:663,1090` 的文件锁声明（串行合入，rebase 后追加）+ 本章 ROADMAP §8 流水。
- 方案：改 6 份文档（CONTRACT/TREE/SESSION-TREE/focused-gate/test-gap-matrix/U3-U6-resilience）+ 2 yaml 断言复核行；零 src 逻辑改（除 T-T3/T-T5 注记行引用）。
- 范围：上列 6 文件 + `tests/tui/pty/fork-picker-open.yaml + tests/tui/pty/cross-diff-open.yaml` 断言复核；不碰 `src/`；不碰脚本（`check-duplication` 归 T-T7）。
- API/架构调整：无；定义分层不变（ROADMAP §8 流水 / CONTRACT 语义单源 / focused-gate 指针-only）。
- 前置依赖：T-T1..T-T5 落定（注记引用稳定后合入；Wave 0 只出草稿不合入，见 T3）。
- 测试与验证：`make docs-check` 绿；`grep -n "kModalActCount=9\|分叉 UI 未来" docs/tui/CONTRACT.md docs/tui/TREE.md` 零残留；`grep -n "TC-FORK\|TC-XDIFF\|TC-FOLD-CRASH" docs/tui/tests/focused-gate.md` 命中；`grep -n "RECENT_MAX" src/code888.tui.session.export.pas src/code888.tui.session.nodemodal.pas` 符号命中记录；新人按 focused-gate 指针 2 跳可达（记录于 progress，步骤进 T5）。
- 性能要求：无。
- 兼容性/迁移影响：零（文档门测-only；若测试值域仍为 9 则扩范围同步，不断言零影响）。
- 完成标准 A-T6：上列三 grep 断言绿 + docs-check 绿 + gap 四行 + 1000 后复核记录 + U3-U6 同步行。

### T-T7 结构复用与悬空裁决（T-G21/T-G22，P2，tui 纯面 + 书面；分工：统计转换归本刀，口径注记归 T-T3；阈值抽取归本刀，互链注释归 T-T5）
- 问题：torn-tail 二选一悬空 + LCS/统计/行文/FindParent/归一重复。
- 根因：跨章悬空；域不同各一实现。
- 目标形态（预裁决单分支）：torn-tail 选书面冻结分歧 + 空方向门测钉住（推荐愈合分支需另立 session 刀动 `src/code888.session.core.pas` 符号 `SessionEventScanLines/PrefixBody` 附近，不在本章动；本章零 session 写，`session.core` 行号以符号名为键，删硬行号）+ 仅抽叶单源（阈值常量 + 前后缀剥离 + 统计单向转换 + `FindParent` sources/map 适配器 + 归一“单源 + 存在过滤”两步管道），DP 核保持各一（四处互链注释，改值即红）+ UDS 下 fork/xdiff 走本地注记（硬错错行禁回退，沿 P2-13 三分；注记落 T-T5，本刀只引）。
- 方案：书面裁决 1 行（冻结分歧，愈合另刀）+ 纯面叶抽取（同模块内聚，无新 core 依赖；新增叶纯函数 ≤4 个，无 IO 无锁）+ `scripts/check-duplication.sh` 加互链规则草案（文件清单：`src/code888.tui.tree.pas + src/code888.session.export.pas`；匹配正则：`1e6|1000000` 四处同值；触发示例：改一处即 FAIL，见 T5 验证步）+ 门测钉住同判据。
- 范围：`src/code888.tui.tree.pas + src/code888.tui.sessiontree.pas + src/code888.tui.foldpersist.pas + src/code888.tui.session.fold.pas` 叶段 + `src/code888.session.export.pas` 转换段 + 脚本 1 规则组；本章不动 `src/code888.session.core.pas`（愈合另刀）。
- API/架构调整：新增叶纯函数 ≤4 个（无 IO 无锁）；registry/bridge 不变（同模块内聚）。
- 前置依赖：T-T5（阈值互链对象冻结后抽）。
- 测试与验证：叶单源门测绿 + 故意改阈值一处即红（恢复后绿，验证闸生效，记录于 progress）；`check-duplication` 绿；`make test-tui` 绿。
- 性能要求：叶 O(n) 保持；DP 核 `O(nm)` + `1e6` 降级不变；不新建 bench（测量见 T-T6 占位延续）。
- 兼容性/迁移影响：叶抽取行为等值；冻结分支零变（愈合行为变好归另刀，书面声明）。
- 完成标准 A-T7：冻结落盘无悬空 + 叶绿 + 触发红验证记录。

## T3. 实施顺序、依赖与并发优化（按依赖×风险×收益，不简单罗列；文件集冲突结论：`src/code888.tui.loop.services.pas` T1∩T2 串行；`src/code888.tui.runtimeport.cells.pas` T1∩T2 串行；`src/code888.tui.session.nodemodal.pas` T3∩T4∩T5 严禁三并行；`src/code888.tui.session.tree.pas` T4∩T5 串行；`src/code888.tui.tree.pas` T4∩T7 跨波；`src/code888.tui.sessiontree.pas` T5∩T7 跨波；门测 `tests/tui/test_session.lpr` T3+T4+T5 串行落盘，`test_loop/test_foldpersist` T1+T2 串行落盘）

- Wave 0 文档草稿 + 纯面（P0，并行度 2，写并发 ≤2）：T-T6 草稿（动作序 10 + 双轨对照表，只读不合入，供后波注记引用）∥ T-T4（纯面三件，文件集不交：文档集 vs `session.tree/nodemodal/tree` 纯面集）。重型构建不占槽（仅 `docs-check` + `grep LowerCase`）。
- Wave 1 P0 双并行（并行度 2，文件集不交）：T-T1（`loop.services/loop/cells` 崩溃窗）∥ T-T3（`nodemodal` fork 契约 + CONTRACT §26 修订行）；T-T4 已在 Wave 0 完成，本波不再重复占槽。
- Wave 2 深化双并行（并行度 2）：T-T2（`foldpersist/cells/loop.services`，紧随 T-T1 同文件串行合批）∥ T-T5a→T-T5b（`sessiontree/session.tree/nodemodal/view.modal`，紧随 T-T3 同文件串行合批；a/b 内串行，a 先 b 后）；依赖均满足（T2 待 T1，T5 待 T3+T4）。`tests/tui/pty/cross-diff-open.yaml` 本波只做 T-T5 侧统计行，T-T6 只复核。
- Wave 3 收尾双并行（并行度 2，P0 先合 P2 后追）：T-T6 合入（文档门测单源收敛，待 Wave 1-2 注记稳定，先合）∥ T-T7（叶抽取 + 冻结裁决 + 守卫规则，rebase 后追加）；`make test-tui/test-session/test-full/bench-check` 全程只占 1 槽，后台跑 + 轮询，不叠加新验证（`load>核数` 只做 docs-only，见证记 pending；弱负载绿洗视为未验证）。
- 风险排序：崩溃窗（T-T1/T-T2）最先（数据丢失风险）→ 契约脆弱（T-T3）→ 纯面（T-T4，最先可并行）→ 可用性（T-T5a→b）→ 文档门测（T-T6）→ 复用悬空（T-T7，最后，行为等值风险最低）。
- 主仓直写需确认；本章 core 零改动不开 worktree；分支删除等待用户确认，不自行 `git worktree remove`。

## T4. 覆盖矩阵（问题→任务→验收，无遗漏）

| 问题 | 任务 | 验收 |
|------|------|------|
| T-G1 崩溃窗丢 | T-T1 | 退出双保险腿绿 + 残余窗声明 + WARN 计数 |
| T-G2 换绑竞态 | T-T1 | 顺序断言腿绿（旧会话拒写） |
| T-G3 双实例覆写 | T-T1 | 合并腿绿（同桶并集语义） |
| T-G4 版本迁移缺 | T-T2 | `v=2` 腿绿 + 显式拒 |
| T-G5 超帽静默 | T-T2 | WARN 计数腿绿 |
| T-G6 异常穿透 | T-T2 | 收敛腿绿（全捕同形；若复核确认故意收窄则转书面声明行，不悬空） |
| T-G7 泵不对称 | T-T2 | 兜底腿绿（turn 边界自愈） |
| T-G8 空槽副作用 | T-T3 | 空槽不落盘腿绿 + CONTRACT §26 修订行 |
| T-G9 游标复用 | T-T3 | 复位腿绿 |
| T-G10 口径分裂 | T-T3 | 口径注记 + 钉住腿绿（转换归 T-T7） |
| T-G11 Backspace 切半 | T-T4 | CJK 红例腿绿 |
| T-G12 大小写三轨 | T-T4 | 同判据腿绿 + grep 复核记录 + 左树规格句 |
| T-G13 Summary 超宽 | T-T4 | 宽 1..4 腿绿 |
| T-G14 薄包装半截 | T-T4 | 等值腿绿（迁移完成；若冻结则注记行） |
| T-G15 入口隐蔽 | T-T5 | 左树对比入口腿绿 |
| T-G16 结构不可见/有损 | T-T5 | 行文复用腿绿 + 粒度注记 |
| T-G17 选择器简陋 | T-T5 | 过滤 + 探针腿绿 + Brief 复用 |
| T-G18 同步重放 | T-T5 | 四处互链注记 + 2000 窗截断声明 + 同步保持 + `RECENT_MAX` 符号记录 |
| T-G19 文档漂移 | T-T6 | 三 grep 断言 + docs-check 绿 + U3-U6 同步行 |
| T-G20 门测缺号 | T-T6 | TC 新编号命中 + PTY 统计行绿 + gap 四行 + 1000 后复核 + 2 跳可达记录 |
| T-G21 torn-tail 悬空 | T-T7 | 冻结落盘 + 空方向钉住腿绿（愈合另刀号） |
| T-G22 重复三胞胎 | T-T7 | 叶绿 + 触发红记录 |
| T-O1 部分超越 + 后继 | T-T1/T-T5/T-T6 | 三任务验收即部分超；T-O1a/b/c 后继编号 |

## T5. 最终验收流程（严格可执行；静态门记 1/0/0，测试门记通过/失败/跳过三数，红即停）

```sh
git status --porcelain && git log --oneline -5 && git worktree list
grep -E '^(rev|date)=' NEXTPAS_CORE.pin
make check-modules
make check-duplication
make docs-check
make test-tui
make test-session
# 缺席态预期（无真 hub / 无 FTS 门面 / 无第二 TUI 实例 / 无 kill-9 真崩溃）：
# test_foldpersist 18+新增腿 + test_tree + test_sessiontree + test_session（含 fork/cross/Backspace/大小写/口径腿）+ test_loop（含顺序/兜底/退出腿）全绿，make 退出码即验收码
# 在场态（任一重入到位）：对应 gated/PTY 跑满（fork-picker-open/cross-diff-open 真驱动 + cross result 统计行断言）；无真崩溃则 kill 腿记 Skip 并写明缺 peer，不虚构绿
# focused-gate 指针 2 跳可达记录：gate TC 行 → CONTRACT 节 → test_*.lpr 符号行（记录于 progress）
# 阈值触发红验证记录：改一处 `1e6` 即 check-duplication FAIL，恢复后绿（记录于 progress）
# 全量收尾（收尾环节一次，需 FULL=1）：make FULL=1 test（聚合绿）+ make bench-check（阈值零改，结果落盘后进程即退出）
git status --short && git worktree list
```

- 通过条件：每步贴命令 + 通过/失败/跳过三数；失败零容忍；弱负载绿洗视为未验证（pin + 负载窗 + 重跑次数必带）。
- 回滚与卫生：一次性草稿放 `/tmp`；探针放 `probes/`、e2e 放 `e2e/`、单测放 `tests/`、基准放 `benchmarks/`；提交前 `git status` 清单明确；重要变更作者自行 `git commit feat(tui): …`；分支删除等待用户确认，不自行 `git worktree remove`。
- 文档同步：实现落 `tui`，CONTRACT + focused-gate + TREE/SESSION-TREE 同批绿（本章 T-T6 收敛）。

## T6. 四轮审查记录（落盘前已执行，受影响部分已修复；最终只留终版） + 并发优化

- 完整性审查：T-G1..T-G22 + T-O1 共 23 项逐行对 T-T1..T-T7（T1 覆 G1+G2+G3、T2 覆 G4+G5+G6+G7、T3 覆 G8+G9+G10 + `ApplyMouse` 注记、T4 覆 G11+G12（含左树过滤规格句）+G13+G14、T5 覆 G15+G16+G17（含 `RECENT_MAX` 符号冻结 + `CrossLastError`）+G18（四处互链）、T6 覆 G19+G20（含 U3-U6 同步行 + 1000 后复核 + `RECENT_MAX` 符号命中 + 2 跳可达）、T7 覆 G21（冻结）+G22；T4 矩阵 G10/G18 双映射注记：口径注记归 T-T3、转换归 T-T7；互链注释归 T-T5、抽取归 T-T7）。初稿遗漏已修复：① FH-G3/G5/G9/G11/G8/G10 去向（现归关系声明去向表，不扩范围）；② `ApplyMouse` 注记（现归 T-T3）；③ `RECENT_MAX` 符号冻结（现归 T-T5 + A-T5/A-T6 双断言）；④ 1000 后尾部复核（现归 T-T6）；⑤ U3-U6 同步行（现归 T-T6）；⑥ P3-bptui 文件锁（现归 T-T6 串行声明）；⑦ T5 pin-rev/2 跳/触发红/kill-Skip（现归 T5 口令）。
- 一致性审查：T-T1 teardown 刷盘与终端 Guard 纯语义一致（Guard 不动，数据归 loop）；合并限同桶 + 删键并集 + 残余 TOCTOU 冻结（不宣称根治，与 events append-only 一致）；T-T2 turn 边界兜底与 diff-sync 一致；T-T3 空槽不落盘显式修订 CONTRACT §26（fail-closed）；T-T4 统一 `UTF8ToLower` 与 S43 一致（含左树规格句）；T-T5 同步保持与拒绝后台线程一致 + 左树只做入口键（沿 §4 只读约束）+ `CrossJumpToSel` 诚实声明；T-T5 拆 a/b 串行（4 文件体量偏大已拆）；T-T6 先 grep 测试值域再定 docs-only 是否成立；T-T7 冻结分歧（愈合另刀，主模块恒 tui，一次一模块）。无过度设计（真 FTS/引用型/真 handler/OT 合并书面拒，真 bench 随 hub）；锁序无新交叉（单 UI 线程）。
- 可执行性审查：文件名全 `src/` 全路径 + 符号锚（禁硬行号）；`Guard.Leave` 插入点已纠为 loop teardown；`SessionExportDiffRowText(s)` 实名；`1e6` 按实存 4 处；`check-duplication` 互链规则已给草案（文件清单 + 正则 + 触发示例）；T-T6 已给 TC 编号分配 + gap 四行文案 + S41 大纲 + 对照表表头；二选一全部预裁决单分支（T-T1 合并、T-T2 全捕、T-T3 不落盘 + 游标独立、T-T4 迁移完成、T-T7 冻结）；T5 口令已修正（pin-rev 占位、`FULL=1` 全量、`bench-check`、`make` 退出码、静态门 1/0/0、2 跳 + 触发红步骤）。验证命令均为现存目标（`check-modules/check-duplication/docs-check/test-tui/test-session` 已验证存在）。
- 并发优化：Wave 0 双并行（T-T6 草稿 ∥ T-T4）；Wave 1 双并行（T-T1 ∥ T-T3，文件集不交）；Wave 2 双并行（T-T2 ∥ T-T5a→b；T2 紧随 T1 同文件串行，T5 紧随 T3 同文件串行，`nodemodal` 三刀严禁三并行）；Wave 3 双并行（T-T6 合入先合 ∥ T-T7 rebase 后追加）。总写并发 ≤2，重型构建只占 1 槽，读多写少（`load>核数` 只做 docs-only）。

## 附录 T-A 三仓锚点（引用不搬运；行号为对照时直读快照，随上游演进，取证 2026-10-13 `[未独立复核]`）

- codex：`thread-store/src/types.rs:87-88,166-249`（引用型 fork）+ `rollout/src/metadata.rs:119-137`（逻辑父 vs revert）+ `tui/src/resume_picker.rs:357-476,931,1249`（分页 + 懒预览 + 视图持久化）+ `tui/src/transcript_view/search.rs:1-8,22-24,342-404`（定额分帧）+ `tui/src/tui.rs:473,601-607` + `tui/src/tui/alternate_screen.rs:224`（panic 先复位）。
- opencode：`session/session.ts:48-49,85,125,231,262,417,449,504-521,691-731`（`parentID/children` + `Session.fork` 复制型 + `fork #N`）+ `tui/src/util/persistence.ts:1-33`（`tmp+rename` 原子写）+ `tui/src/util/collapse-tool-output.ts:1` + `session/index.tsx:1802-1828`（瞬态折叠反面参照）。
- grok-build：`xai-crash-handler/src/lib.rs:1-15,47-79` + `src/handler.rs:272-431` + `src/terminal.rs:10-47`（信号安全三件套 + 先查后装 + 0600/留 5）+ `xai-grok-session-search/src/fts.rs:45-80,195-290` + `src/manager.rs:183-231,361-473` + `src/recovery.rs:1-155`（FTS 可重建 + hash 跳重 + 租约 bootstrap）+ `xai-grok-active-sessions/src/lib.rs:27-50,64-140`（flock + 剪死 PID）+ `xai-grok-foreign-sessions/src/lib.rs:22-50,97-120`（只读上限排序）+ `xai-grok-pager/src/settings/defs.rs:968-982`（两旋钮纪律）。
- 本仓冻结：`docs/tui/CONTRACT.md §26/§36` + `docs/tui/TREE.md §3.2/§3.3/§3.5` + `docs/tui/SESSION-TREE.md §3.1/§6` + `docs/reference-codebases.md` 三仓行。

## 附录 T-B 不确定项（标 `[未验证]`，不得当事实）

- `test_tree.lpr:1000` 后尾部与 `test_sessiontree.lpr:1000` 后尾部只读审计未覆盖，以 `make test-tui` 实测为准。
- `NEXTPAS_CORE WriteAtomic` 是否 fsync/rename 原子语义 `[未验证]`，本章按“依赖既有语义 + torn-write 自愈空恢复”处理，core 补面只记候选。
- `RECENT_MAX` 具体值与 `PumpTail` 每 tick 调用频率 `[未验证]`，T-T5/T-T2 以符号名复核，不预设数字。
- cells 折叠 IO 全捕收敛预裁决为与 `WorkspaceRefresh` 全捕同形（符号名为键，行号以复核为准；若复核确认故意收窄则转书面声明行，T-T2 落盘时定，不悬空） `[复核后定]`。
- 全量 `make test` 与 bench 本章 `[未重跑]`（重型构建按槽位纪律延后，证据以收尾环节为准）。

# M14-L5-⑤ isReplay租户级计数本地最佳形态收口 Plan（G-series · 2026-10-14 · 现行单源）

> 关系声明（一事一主源）：本文件内 `# M14-L5-⑤ isReplay 租户级计数整改 Plan（T-series · 2026-10-07）` 为实施主源（T-A..T-H 已落地），`# M14-L5-⑤ isReplay租户级计数后续打磨 Plan（F-series · 2026-10-08 · 打磨单源）` 为打磨单源（F-G1..F-G11 → T-F1..T-F6，多数已落码，见 G0）。本章（G-series）是⑤**本地最佳形态收口单源**，只收敛 G-G1..G-G18（诊断单源收尾/守卫硬化/contention补强/测量占位/口径交接触发点），不重复 T-A..T-H 与 F-series 已落内容，不与两章竞争单源。两章保持不动，历史以 `git log -- docs/remediation.md` 为准。
> 目标：`('local', tenant)` 去重计数的修整单源、守卫、contention、测量占位四维收敛到本地最佳形态；行为零变，形状冻结（stats 64 键 / audit 256 环 / additive shed / fail-open 去重 / 引擎无影子桶），真桶并发（2 租户×128 + A 超限 B 100%）仍沿 `codeServer888.md` §13.1⑤另刀重入。
> 锚点：`docs/server/CONTRACT.md` §9.4 出站 link 行 + M14-L5-⑤行（门测行/⑤行/F-series 冻结行）；`docs/server/tests/focused-gate.md` 口径注记 + ⑤口径冻结 + gated5 映射 + ⑥行；`docs/plans/codeServer888.md` §13.1⑤/§13.1a⑤/§13.2/§13.3/§13.4；`docs/plans/ROADMAP.md` §8 DEFERRED-⑤；`docs/nextpas-core-bridge.md` TQ1；`docs/server/diag-coverage.md` relay 可审行。
> 范围冻结（主模块恒为 `server`，先读 CONTRACT 再实现再 `tests/server` 绿）：允许改 `src/code888.server.relay.stats.pas`（头注互指 1 行，不改逻辑）、`src/code888.server.daemon.pas`（GStatsMu 段互指 1 行 + 线程模型注记，不改逻辑）、`src/code888.server.relay.link.pas`（Effective 单源注释，不改逻辑）、`src/code888.server.relay.pas`（租户域冻结注记，不改逻辑）、`tests/server/test_http.lpr`（⑤段增量：溢出专锤 + 负向计数不变 + 审计租户分离 + 未知串钉住 + tab 归一）、`benchmarks/relay/bench_relay_stats.lpr`（双键/满键/满环占位段）、`scripts/check-duplication.sh`（⑤规则组增量：hammer 双记 + relay.pas 域冻结）、指针文档（server-CONTRACT ⑤行交接句 + focused-gate 时点限定 + codeServer888/diag 对账句）。越界禁区（另刀，只留重入判据）：core QUIC/桶/DB/锁原语实现（零 core 改动，本轮不开 worktree）、跨主机组网、真 hub 双端、真重连时序、审计 DB 落盘（沿 §13.1①②③④⑥）、`runtime/session/tools/tui/cli` 业务、滑动窗口/衰减/持久化计数（T-Fwin 冻结保持，窗口均值列后继）、读写锁/分片重构（T-Fcost 冻结保持，测量先行）。
> 纪律：底层只 `nextpas.core.*` facade，禁 RTL 直用；一次主攻一个模块（server）；关键设计写借鉴/拒绝/理由，实现不 `uses` 对照仓；本轮 core 零改动不开 worktree。

## G0. 基线事实（2026-10-14 只读证据，不猜）

- 单源已落（A 路径）：`RelayNormalizeTenant` 定义实现 `src/code888.server.relay.stats.pas:89,261-264`（`Trim` 单源）；调用方 `agent.pas:964`（SetStatTenant）、`link.pas:243`（LinkStatTenant）、`link.pas:736`（RecordLocalShed 二次归一）、`daemon.pas:687,1463,3314,3328`（快照 + 双入口直注）。下游 `relay.pas:368-369,388`（shed detail/拨号头 `Trim(ATenant)`）按 `stats.pas:87-88` 书面冻结为“幂等防御，不另立单源”。
- 标签消歧已落大半：`stats.pas:16` T-Fwin / `:21` T-Fcost / `:104,114` T-Funk + `audit.pas:14` T-Fcost；`stats.pas:114-115` 有“非 daemon turn 埋点锁”互指，`daemon.pas` 侧（`GStatsMu:655` / `StatsMu:795-799`）无回指句（残留 G-G1）。
- 守卫已有 16/17：`scripts/check-duplication.sh:445-480`（规则 16：单源 + 唯一生产行 + shed additive）+ `:483-508`（规则 17：REFERENCE-ONLY + 溢出配对读）；缺 hammer 双记口径与 relay.pas 域冻结（残留 G-G4/G-G2）。
- hammer 双记已落：`tests/server/test_http.lpr:4306-4312`（`RecordIsReplay('local',Tenant)` + `RecordIsReplay('local','')` 双记）+ `:4399-4405`（总量精确 + 双键互不串扰 + local 无他形）+ `:4430-4481`（真 Handle 双租户串行隔离）；并发只锤计数器直调，e2e 只串行（残留 G-G5）。
- 测量占位已有：`benchmarks/relay/bench_relay_stats.lpr`（纯表 + 共享混合，shape-only，`bench-check.sh` 无阈值放行，`Makefile:499-504`）；无双键/满键/满环形态（残留 G-G14）。
- 口径冻结已落：`focused-gate:268`（⑤口径冻结：42 vs 83 + hammer 聚合声明 + 2:1:1 发射配比）+ `CONTRACT:381-382`（⑤语义单源 + crash 语义 + 均值语义 + F-series 冻结行）+ `codeServer888.md:298,313` 与 `diag-coverage.md:24`（交接三件套）；但 `focused-gate:262`（89 注册现行）与 `:268`（83 注册时点）数字二次漂移，CONTRACT 无“交接三件套”五字（残留 G-G15/G-G16）。
- 锁序冻结：`link.pas:30-32`（LinkMu 外层 → StatsMu/AuditMu 内层，单向不交叉，快照后锁外调）+ `stats.pas:25-26` + 全仓 10 处自锁短临界（`stats.pas:269-366`）+ 审计 6 处（`audit.pas:191-251`）；三锁皆 `Mutex()`（非递归，`core.sync.mutex.pas:11-14`），同线程重入即错，现有“快照后释放再调”纪律保持（残留 G-G11/G-G12 声明缺口）。
- 生产唯一行：`agent.pas:3475` `RelayStatsRecordIsReplay(kRelayStatsLocalTransport, FTenant)`（去重分支先记数后审计 `rakDedup` 再回 `deduped:true`）；fail-open 回退 `:3488-3495` 不记 `IsReplayDeduped`。P0-2 起 daemon 双入口恒 `''`（`daemon.pas:310-311,325-326` 注），现发射值仅 `local-d37`。
- 三仓对照结论（2026-10-14 复核，对照仓只读不 uses）：codex 无租户桶（tenant 仅 Guardian 提示词占位）、per-stream cursor + ack 修剪为后继方向、cap 分层（128 vs 32K）思想可借；opencode admit→promote 分离可借、http-recorder 系测试 cassette 不作对标、SQLite 无 cap；grok RTT-only 存活（`min(4×ping,120s)` 仅 pong 重装）唯一完整形态、三层 semaphore 无 tenant 键、`overloaded_response` 单源可直接类比；三家均无 `(transport,tenant)` 64 键 + 256 环 + 快照行 + DroppedKeys 配对（超越点成立）。
- 架构根本性判断：单机引擎 + hub 权威桶（64+32/s）+ 本地同形前置计数的分层正确（bridge TQ1 引擎永不建影子桶冻结）。**本轮不改技术路线**，只做单源/守卫/contention/测量收敛。

## G1. 问题—根因—目标总表（全部有 G0 证据行，每行必有任务与验收）

| ID | 问题（证据） | 根因 | 目标形态 | 任务→验收 |
|----|--------------|------|----------|------------|
| G-G1 | daemon 侧 GStatsMu 无回指：relay 侧互指 `stats.pas:114-115` 有，`daemon.pas:655` 段无“非 relay.stats 锁”句，死锁排查须认文件前缀 | 命名巧合，注释单向 | daemon 段加回指 1 行（改名备选另刀，需全引用同改） | T-G1→A-G1 |
| G-G2 | `relay.pas:368-369,388` Trim 内联残留：与 `NormalizeTenant` 同形但规则 16 只禁 link/agent，relay.pas 无守卫，改一处须两处同改 | JSON/拨号头域内归一与租户键单源同形不同域，冻结未进守卫 | 域冻结注记 + 白名单（relay.pas 两处为域内归一，与键单源同形，改动走单源评审），零 uses 改动 | T-G1→A-G1 |
| G-G3 | Effective 三路径注释未收敛：`config.pas` 单源（定义）→ `link.pas:238,729` + `cli.support.pas:393`（调用上下文本轮未读），调用点无单源指向句 | 单源定义有，调用点指针缺 | 三调用点加单源注释（`HubTransportEffective` 即单源，不新增函数），零逻辑 | T-G1→A-G1 |
| G-G4 | hammer 双记口径无守卫：`test_http:4311-4312` 双记 + `4399-4405` 总量可加语义只活在断言，规则 16 未冻，漏一记即总量红但无先行提示 | 规则只到生产调用与归一，未覆盖门测口径 | 规则 16 增量：hammer 双记配对（`RecordIsReplay('local',…Tenant)` 与 `RecordIsReplay('local','')` 同锤出现）+ 总量可加注释钉 | T-G2→A-G2 |
| G-G5 | 并发 e2e dedup 精确性未钉：hammer 并发只直调计数器（`:4306-4312`），e2e 只串行 Handle（`:4450-4473`），并发 Handle 下总量/隔离无证据 | 门串行（`TSessionGateTable` FIFO）使同 session 并发 Handle 先天排队，harness 未分层 | 分层冻结 + 轻量补强：toward-DoD 仍以“4 线程计数器 contention + 串行 e2e 隔离”为证据（门串行故并发 Handle 无额外竞态），书面冻结 1 行；不建并发 Handle harness（过度设计，拒绝） | T-G3→A-G3 |
| G-G6 | isReplay 溢出专锤缺失：溢出锤只用 Handshake（纯表 `:2536-2542` + 共享 `:3069-3070`），`IsReplay` 满键 no-op 丢数不断言 | 先行只锤代表路径 | 纯表小用例增量：70 键 `TableAddIsReplay`（64+6）→ `DroppedKeys>0` + 既有键 `IsReplay` 仍 +1（与 Handshake 溢出同形） | T-G3→A-G3 |
| G-G7 | 未知串只覆 shed 路：`TestRelayUnknownTransportCounted:3175-3191` 只覆 `RecordLocalShed` 未知串 no-op；`RecordIsReplay` 未知 transport 直调形态无钉 | 生产只调 local（`:3475`），防御形态未文档化 | 现行语义钉住（不改行为）：`RecordIsReplay('grpc',…)` 建桶现行（Effective 门在 Shed 层），生产不可达由规则 16 保证；断言钉住 + 注释 1 行 | T-G3→A-G3 |
| G-G8 | 负向计数不变无直接断言：`cursor=0/isReplay=false:332-343` 只断行为（正常跑、无 deduped），未断 `IsReplayDeduped` 不变 | 隐含覆盖 | S3 负向段加前后快照等值断言（两行） | T-G2→A-G2 |
| G-G9 | 审计租户隔离无钉：hammer 按租户发射（`:4315-4319` 2:1:1）但不断言分租户 `HasKind` 分离 | 发射有，隔离断言缺 | hammer 尾加分租户审计断言（`HasKind` 按 `(transport,tenant)` 分离，两租户各真；残留构成仍受 `min(累计,256)` 约束声明保持） | T-G3→A-G3 |
| G-G10 | 空白外归一无钉：T-A空只覆 `''`/空格（`:473-475,489-490`），tab/换行修整形态无证据 | 归一仅 `Trim`，语义未钉 | 纯面断言（`NormalizeTenant(#9'tn-a'#10)='tn-a'`，按 `core.text.conv.Trim` 实测为准；若 Trim 不及 tab 则转书面声明行，不悬空） | T-G2→A-G2 |
| G-G11 | FTenant/GDaemonStatTenant 线程模型未声明：`agent.pas:964` 无锁赋值 + `daemon.pas:1599,2480,3314,3328` 写 vs `agent.pas:3475` 读；P0-2 起恒 `''` 单值故无竞态，但恢复透传时模型缺 | 单值现状掩盖模型缺 | 线程模型注记（daemon 双入口段 2 行：现行恒 `''` 单值无竞态；hub 恢复透传时转值参快照（如 `RecordDaemonShedTenant` 先例），不加锁；`FTenant` 归属连接实例，跨连接不共享写） | T-G6→A-G6 |
| G-G12 | 读写互斥未声明：`Snapshot/HasKind/Count` 读亦取同一互斥（`stats.pas:310,352-366` + `audit.pas:201-235`），高频采样放大写等待；core 无 RWLock 消费（`Mutex` 非递归） | 同一互斥最简正确，代价未文档化 | 读模型注记（stats 头注 2 行：读亦取同一互斥；高频方以一次 `Snapshot` 取齐 + `Reset` 后重采为准，不建索引/读写锁，沿 T-Fcost 冻结） | T-G6→A-G6 |
| G-G13 | 最坏形态无测量：O(64) 锁内 `SetLength`（`:184-191`）+ O(256) 锁内前移（`audit.pas:139-146`）在临界区，满键/满环 hammer 延迟未单列 bench | 有界先行，测量未分形态 | bench 占位增量（满键 64 + 满环 256 双形态段，输出 `iters/elapsed`，不设阈值，THR 零改） | T-G4→A-G4 |
| G-G14 | bench 无租户双键形态：现行只锤单键（`bench-a`/`bench-shared`），无 `('local','')` vs `('local',tenant)` 双键 + contention 形态 | 单键先行 | 同 bench 内加双键段（聚合 + 分租户各半混合，与 gated5 双记同形；单线程 shape-only，contention 由 gated5 覆盖，不建多线程 bench） | T-G4→A-G4 |
| G-G15 | 口径数字二次漂移：`focused-gate:262`（89 注册现行）vs `:268`（83 注册时点）+ `CONTRACT:380` trail，Wave 后新增（R-G22×2/R-G28×3/U-T1…）未同步时点注 | 快照数字手改 + 分散 | 时点限定（`:268` 加“F-series 时点快照，现行以 `:262` + `make test-server` 实测为准”1 行；数字不改写历史） | T-G5→A-G5 |
| G-G16 | CONTRACT 缺交接收敛行：交接三件套在 `codeServer888:298,313` + `diag:24` 有，`CONTRACT:381-382` 仅分述无五字 | 交接行未收敛进语义单源 | CONTRACT ⑤行尾加交接句 1 行（三件套 + DB 归 codehub888 指针），定义不搬运 | T-G5→A-G5 |
| G-G17 | shed 对账缺口待复核：`daemon.pas:1503-1511` 等位满分支仅 `TurnStatShed` 未调 `RecordDaemonShedTenant`（本轮未读全，标待复核）；`GShedTurn`（daemon 域）与 `ShedDropped`（租户域）对账关系无注记 | 两域记数分工未文档化 | 复核后定（A：漏记则补记 + 断言；B：有意分工则冻结 1 行“等位满走 TurnStat 不进租户桶”；落盘执行时定，不悬空） | T-G7→A-G7 |
| G-G18 | 跨域计数对账无指针：turn 埋点域 vs 租户桶域两数对不上时运维无指引 | 域分工正确，指引缺 | 对账句（CONTRACT shed 行或 diag relay 行加 1 行：两域分工 + 以租户桶为租户口径、以 turn 埋点为进程口径） | T-G5→A-G5 |

借鉴/拒绝（结合单机唯一引擎 + 薄 hub + Pascal + core 唯一底座，不照抄）：借 grok `overloaded_response` 单源（`admission.rs:48-60` + `server.rs:2578-2581` 两路复用同函数防漂移；本仓 `NormalizeTenant` 已同形，保持并以 T-G2 守卫收敛）+ codex cap 分层思想（内 128 vs 外 32K；本仓 64 键/256 环已分层，T-G4 以满键/满环双形态测量校验量级）+ codex ack 修剪语义（后继方向，游标升级列后继，本轮拒绝照搬）+ opencode admit→promote 分离（准入与投递边界参考；本仓计数修整与快照投递边界已分，拒绝新建第二套表）+ grok RTT-only 重装条件思想（仅有效进展重装；本仓 contention 以总量精确 + 双键互不串扰为有效判据，保持）。拒 codex tenant policy 当桶（仅提示词占位，无桶实现）+ opencode http-recorder 当幂等（测试 cassette）+ grok 调用配额当租户桶（三层 key 无 tenant）+ 三家并发原语直引（tokio/Effect 不可移植 Pascal，只借不变量）。超越机会（合理范围）：本地闭环可告警计数三件套（64 键 + `DroppedKeys`、256 环 + `DroppedOldest`、映射单源句）交接 + 估算/计费/去重三权分立门测钉住 + 单机 kill-9 真相恢复，三家无同形；本章以 T-G2 守卫 + T-G5 口径冻结 + T-G4 测量占位收敛即超越（不冒进真桶，真桶随 hub 重入）。

## G2. 整改任务（问题→方案→验收一一对应）

### T-G1 诊断单源收尾（G-G1/G-G2/G-G3，P0，注释-only + 守卫白名单）
- 问题：daemon 侧互指缺 + relay.pas Trim 域冻结未进守卫 + Effective 调用点无单源指针。
- 根因：命名巧合单向注释；同形不同域冻结只活在 stats 头注；单源定义与调用点指针分离。
- 目标形态：`daemon.pas` GStatsMu 段加回指 1 行（“非 relay.stats 租户表锁，见 stats.pas 段互指”）；`relay.pas` shed detail/拨号头段加域冻结 1 行（“域内归一，与 `RelayNormalizeTenant` 键单源同形，改动走单源评审”）；`link.pas` 两处 + `cli.support.pas` 一处 Effective 调用点加单源注释（“落定值以 `config.HubTransportEffective` 为准”）；零逻辑零签名零行为。
- 方案：4 文件注释共 5 行（daemon 1 + relay 1 + link 2 + cli.support 1）；`check-duplication` 规则 16 加 relay.pas 白名单句（域内 Trim 豁免，键归一仍走单源）。
- 范围：上列 4 文件注释 + 脚本白名单 1 行；不碰锁实现、不改名、不改 uses（relay→stats 引用会抬依赖方向，故不改调，只冻结）。
- API/架构调整：无；registry/bridge 不变。
- 前置依赖：G0 证据（已齐）。
- 测试与验证：`grep -n "非.*锁" src/code888.server.relay.stats.pas src/code888.server.daemon.pas` 双侧命中；`grep -n "HubTransportEffective.*单源" src/code888.server.relay.link.pas src/code888.cli.support.pas` 命中；`scripts/check-duplication.sh` 绿；`make docs-check` 绿。
- 性能要求：无（注释-only）。
- 兼容性/迁移影响：零。
- 完成标准 A-G1：上列 grep 全命中 + 双门脚本绿。

### T-G2 计数守卫硬化（G-G4/G-G8/G-G10，P0，脚本 + 门测小增量）
- 问题：hammer 双记口径无守卫 + 负向计数不变无断言 + 空白外归一无钉。
- 根因：规则未覆盖门测口径；隐含覆盖；Trim 语义未钉。
- 目标形态：规则 16 增量 3 行（hammer 双记配对：`RecordIsReplay('local',` 租户形与聚合形同锤出现；总量可加注释钉）；S3 负向段加前后快照等值断言 2 行（cursor=0 / isReplay=false 各 1 行 `IsReplayDeduped` 不变）；纯面加 tab/换行归一断言 1 行（按实测落定，语义不符则转声明行）。
- 方案：脚本加 1 规则（grep 双记配对，门测直调白名单含 hammer 两行 + 生产唯一行）；门测加 3 断言（`test_http` S3 段 + 纯面段）； focused-gate ⑤行同步 1 行（断言名）。
- 范围：脚本 1 文件 + `test_http` 两段；不改 src 逻辑。
- API/架构调整：无；门禁收紧（红即停）。
- 前置依赖：T-G1 白名单句（规则号顺延不冲突）。
- 测试与验证：`scripts/check-duplication.sh` 绿 + 触发红验证（临时复刻一行即 FAIL，恢复后绿，记 progress）；`test_http` S3 + 纯面绿；缺席 Skip 零加时。
- 性能要求：脚本秒级；门测零加时（缺席）/ 小轮只记不卡（在场沿 T-Fcost）。
- 兼容性/迁移影响：门禁收紧只拦新增重复，既有零改。
- 完成标准 A-G2：脚本绿 + 触发红记录 + 新增断言绿 + 既有数不变（除 +3 断言外）。

### T-G3 contention 补强（G-G5/G-G6/G-G7/G-G9，P1，门测）
- 问题：并发 e2e 分层未冻结 + isReplay 溢出专锤缺 + 未知串防御形态未钉 + 审计租户隔离无断言。
- 根因：门串行使并发 Handle harness 过度设计；先行只锤代表路径；生产不可达形态未文档化；发射与断言分离。
- 目标形态：gated5 段加冻结注释 2 行（“toward-DoD 以 4 线程计数器 contention + 串行 e2e 隔离为证据；门 FIFO 串行故不建并发 Handle harness”）；纯表溢出小用例 1 个（70 键 `TableAddIsReplay` → `DroppedKeys>0` + 既有键仍 +1）；未知串钉住断言 2 行（`RecordIsReplay('grpc',…)` 现行建桶 + 生产不可达注释）；审计分租户断言 2 行（`HasKind` 按租户分离）。
- 方案：`test_http` gated5 段注释 + 新小用例 1 个 + 未知串段 2 行 + hammer 尾 2 行；`test_agent` 不动（T-D 已齐）。
- 范围：`tests/server/test_http.lpr` 三段；不改 src。
- API/架构调整：无；门测数 +1（溢出专锤）或段内断言 +6（focused-gate ⑤行同步 1 行）。
- 前置依赖：T-G2 规则终稿（门测直调新增行进白名单）。
- 测试与验证：缺席 Skip 绿零加时；在场小轮（`CODE888_TEST_TENANT_SCALE=8`）总量精确 + 双键互不串扰 + 环 `min(累计,256)` + 新增 4 组断言绿；耗时仍只记不卡。
- 性能要求：在场耗时只记不卡（沿 T-Fcost，不钉单点值）。
- 兼容性/迁移影响：加性断言；旧桶行为不变。
- 完成标准 A-G3：缺席绿零加时 + 小轮在场全绿 + focused-gate 口径行同步。

### T-G4 测量占位（G-G13/G-G14，P1，bench 占位，不设阈值）
- 问题：最坏形态与租户双键形态无测量基线。
- 根因：有界先行，测量未分形态。
- 目标形态：`bench_relay_stats.lpr` 加双形态段（满键 64 + 满环 256 最坏段各 1 轮 + `('local','')` vs `('local',tenant)` 双键混合段，与 gated5 双记同形；输出 `relay-stats.*` 新增 2 行 `iters/elapsed`，编译过不卡门，结果落盘，不设阈值；L4 三口径 + `bench-slow-thresholds.txt` 零改）。
- 方案：1 bench 文件增量段 + verify 落盘行；不进门禁阈值。
- 范围：`benchmarks/relay/` + verify 落盘；不改 src 逻辑。
- API/架构调整：无。
- 前置依赖：无（可与 Wave0 并行）。
- 测试与验证：`bench-check` 沿用基线绿；`git diff -- benchmarks/bench-slow-thresholds.txt` 空；结果落盘可查。
- 性能要求：本轮不对 stats/audit 设吞吐数字门（无基线不断言；基线落盘后下轮再定）。
- 兼容性/迁移影响：零。
- 完成标准 A-G4：占位落盘 + 阈值零改 + bench-check 绿。

### T-G5 口径交接冻结（G-G15/G-G16/G-G18，P1，docs-only）
- 问题：数字二次漂移 + CONTRACT 缺交接收敛行 + 跨域对账无指针。
- 根因：快照数字手改；交接行未收敛进语义单源；域分工指引缺。
- 目标形态：3 文件 4 句各 1 行（focused-gate ⑤冻结行尾加时点限定 1 行；CONTRACT ⑤行尾加交接句 1 行 + 对账句 1 行；diag relay 行加对账指针 1 行；codeServer888 §13.2 尾确认三件套句已在，不重复）；数字 trail 保留标时点，不改写历史。
- 方案：只改 3 份文档（focused-gate/CONTRACT/diag-coverage），每处 1-2 行。
- 范围：上列 3 文件；不碰 src/tests/脚本。
- API/架构调整：无；定义分层不变（ROADMAP DEFERRED 主源 / codeServer888 DoD 主源 / CONTRACT 语义单源 / focused-gate 指针-only）。
- 前置依赖：G0 证据；与 T-G1 并行可。
- 测试与验证：`make docs-check` 绿；新人按 focused-gate 指针 2 跳可达（指针 → CONTRACT → test_http 行号）；上列冻结句 grep 命中。
- 性能要求：无。
- 兼容性/迁移影响：零。
- 完成标准 A-G5：grep 命中 + docs-check 绿。

### T-G6 线程模型声明（G-G11/G-G12，P1，docs-only + 注释）
- 问题：FTenant/GDaemonStatTenant 模型缺 + 读写互斥代价缺。
- 根因：单值现状掩盖模型；最简正确代价未文档化。
- 目标形态：daemon 双入口段加模型注记 2 行（现行恒 `''` 单值无竞态；恢复透传转值参快照，不加锁）+ stats 头注加读模型 2 行（读亦取同一互斥；高频方一次快照取齐）；行为零变，不引入 RWLock/分片（沿 T-Fcost 冻结）。
- 方案：2 文件注释共 4 行；不改锁实现、不加 core 依赖。
- 范围：daemon/stats 头注段；不碰门测/脚本。
- API/架构调整：无。
- 前置依赖：T-G1 互指行号稳定。
- 测试与验证：`make docs-check` 绿；`check-modules` 绿（无新 uses）；注释与 T-G1 互指一致。
- 性能要求：无（声明-only）。
- 兼容性/迁移影响：零。
- 完成标准 A-G6：注记存在 + 双门绿。

### T-G7 shed 对账复核（G-G17，P1，复核后定，A/B 二选一落盘时定）
> 执行状态（补刀 2026-10-14）：已定 **A** 落码——等位满分支委托 `DaemonShedWaitersFull` 同体（`daemon.pas` 声明/实体/调用点三处），门测 `TestDaemonShedWaitersFull` 直驱三件绿，详见 CONTRACT ⑤行 F-series 冻结行；下述 A/B 为计划原文保留。
- 问题：等位满分支是否漏记待复核 + 两域对账无注记。
- 根因：两域记数分工未文档化。
- 目标形态（落盘执行时二选一）：A（漏记）：等位满分支补 `RecordDaemonShedTenant` + 断言 2 行；B（有意分工）：冻结 1 行“等位满走 TurnStat 不进租户桶，租户口径以 `('local',tenant)` 为准”。不悬空。
- 方案：先读 `daemon.pas` 等位满分支（符号锚 `TurnStatShed` + `MakeTurnShedMessage` 上下文），再定 A/B；改动面 ≤3 行 + 断言 2 行或注记 1 行。
- 范围：daemon shed 段 + `test_http` N-T4 段（A）或 CONTRACT shed 行（B）。
- API/架构调整：A 为接线补齐（同 N-T4 同形，不新开发射）；B 为 docs-only。
- 前置依赖：复核读（只读，不占构建槽）。
- 测试与验证：A：N-T4 段复绿 + 新分支断言绿；B：docs-check 绿 + 冻结句命中。
- 性能要求：无新增（同形记数 O(64) 内）。
- 兼容性/迁移影响：A 加性记数（等位满 shed 可见性增强，旧桶行为不变）；B 零。
- 完成标准 A-G7：A 或 B 落定 + 对应验证绿 + 本章记录所选分支与理由。

## G3. 实施顺序、依赖与并发优化（按依赖×风险×收益，不简单罗列）

- 依赖图：G0(已齐)→T-G1→T-G2→T-G3；T-G1→T-G5/T-G6；T-G4 独立；收尾 T-G5 终稿待 T-G2/T-G3 名冻结；T-G7 复核先行（只读）再定 A/B。
- Wave0（docs-only + 占位 + 复核，5 并行，读多写少）：W0a T-G1（4 文件注释）+ W0b T-G5 草稿（3 文档冻结句）+ W0c T-G4（bench 占位）+ W0d T-G7 复核（只读等位满分支，定 A/B）+ T-G6 草稿。不同文件 5 并行。
- Wave1（pure 守卫 + 门测，写窄并发 ≤2）：W1a T-G2（脚本规则 + S3 负向 + 纯面 tab）先行串行；W1b T-G3（gated5 段 + 溢出专锤 + 未知串 + 审计分离）随后——`test_http` 同文件按段错峰串行合入，T-G2 规则终稿搭 W1b 同批。
- Wave2（收尾串行）：T-G7 落定（A/B）→ T-G5 终稿（待 T-G2/T-G3 名冻结）→ G4 最终验收（本章 G4 节）。
- 重型构建排队：开工前 `uptime;free -h` 确认 load < nproc 再启动；全机重型 ≤3、同仓 ≤1；编译默认 `-j12` + `timeout 1200`，单 bench `timeout 300`；日常只跑 `docs-check` + `check-modules` + `check-duplication` + `test_http`/`test_agent` 单套件，`make test` 全量留收尾；`bench-repeat` 常驻不启动。
- 落盘节奏：每任务先落盘再下一任务；中断可从本章 + `progress.md` 轮次恢复；完工过程性内容合并回 `findings.md`/`CHANGELOG.md` 后归档。

## G4. 覆盖矩阵（问题→任务→验收，无遗漏）

| 问题 | 任务 | 验收 |
|------|------|------|
| G-G1  daemon 互指缺 | T-G1 | 双侧互指 grep 命中 |
| G-G2  relay.pas Trim 域冻结未进守卫 | T-G1 | 域冻结注记 + 白名单 + 双门绿 |
| G-G3  Effective 无单源指针 | T-G1 | 三调用点注释命中 |
| G-G4  hammer 双记无守卫 | T-G2 | 规则增量 + 触发红记录 |
| G-G5  并发 e2e 分层未冻 | T-G3 | 冻结注释 + 在场/缺席双态绿 |
| G-G6  isReplay 溢出专锤缺 | T-G3 | 新小用例绿 |
| G-G7  未知串防御未钉 | T-G3 | 现行语义断言绿 |
| G-G8  负向计数不变无断言 | T-G2 | 等值断言绿 |
| G-G9  审计租户隔离无钉 | T-G3 | 分租户 HasKind 绿 |
| G-G10 空白外归一无钉 | T-G2 | 纯面断言或声明行 |
| G-G11 线程模型缺 | T-G6 | 模型注记 + 双门绿 |
| G-G12 读写互斥未声明 | T-G6 | 读模型注记 + 双门绿 |
| G-G13 最坏形态无测量 | T-G4 | 双形态占位落盘 + THR 零改 |
| G-G14 双键形态无 bench | T-G4 | 双键段落盘 + bench-check 绿 |
| G-G15 数字二次漂移 | T-G5 | 时点限定 + docs-check 绿 |
| G-G16 CONTRACT 缺交接行 | T-G5 | 交接句命中 + docs-check 绿 |
| G-G17 shed 对账待复核 | T-G7 | A 或 B 落定 + 对应绿 |
| G-G18 跨域对账无指针 | T-G5 | 对账句命中 |
| O1/O2/O3 三权分立与单源超越 | T-G2/T-G5/T-G4 | 守卫 + 口径 + 测量三收敛即超越，真桶随 hub 重入 |

## G5. 最终验收流程（严格、可执行）

```sh
git status --porcelain && git log --oneline -5 && git worktree list
grep -E '^(rev|date)=' NEXTPAS_CORE.pin
make check-modules
make check-duplication
make docs-check
make test-server
# 缺席态预期（无真 hub / 无第二主机 / 无 QUIC 门面 / 无真链路 / 无租户桶 / 无外部存储）：
# test_http 缺席 Skip 6 + 套件绿 + 零加时；test_agent 租户等式绿；TESTSERVER_EXIT=0
# 在场态（CODE888_TEST_TENANT_SCALE=8 小轮）：总量精确 + 双键互不串扰 + 环 min(累计,256)
# + 新增断言（负向不变/tab 归一/溢出专锤/未知串/审计分离）全绿，耗时只记不卡
# focused-gate 指针 2 跳可达记录：gate ⑤行 → CONTRACT ⑤行 → test_http 符号行（记 progress）
# 阈值触发红验证记录：复刻一行 RecordIsReplay 即 check-duplication FAIL，恢复后绿（记 progress）
# 全量收尾（收尾环节一次）：make test（聚合绿）+ make bench-check（阈值零改，结果落盘后进程即退出）
git status --short && git worktree list
```

- 通过条件：每步贴命令 + 通过/失败/跳过三数；失败零容忍；弱负载绿洗视为未验证（pin + 负载窗 + 重跑次数必带）。
- 回滚与卫生：一次性草稿放 `/tmp`；探针放 `probes/`、e2e 放 `e2e/`、单测放 `tests/`、基准放 `benchmarks/`；提交前 `git status` 清单明确；重要变更作者自行 `git commit feat(server): …`；分支删除等待用户确认，不自行 `git worktree remove`。
- 文档同步：实现落 `server`，CONTRACT + focused-gate + diag-coverage + codeServer888 同批绿（本章 T-G5 收敛）。

## G6. 审查记录（4 轮，本版已修复，只留终版） + 并发优化

- 完整性审查：G-G1..G-G18 全覆盖（G1 覆 G-G1/G-G2/G-G3、G2 覆 G-G4/G-G8/G-G10、G3 覆 G-G5/G-G6/G-G7/G-G9、G4 覆 G-G13/G-G14、G5 覆 G-G15/G-G16/G-G18、G6 覆 G-G11/G-G12、G7 覆 G-G17；O1/O2/O3 归 G2/G5/G4）。初稿遗漏已修复：① daemon 侧回指（现归 T-G1）；② relay.pas 域冻结进守卫（现归 T-G1 白名单）；③ hammer 双记配对（现归 T-G2）；④ tab 归一（现归 T-G2）；⑤ 未知串钉住（现归 T-G3）；⑥ shed 对账复核（现归 T-G7）；⑦ 越界项（真桶/DB/窗口/持久化/RWLock/分片/并发 Handle harness）全部退为重入判据或书面拒绝，无实现。
- 一致性审查：初稿 T-G1 改 relay.pas 调单源（抬依赖方向，与分层矛盾）→ 改为域冻结不改 uses；初稿 T-G3 建并发 Handle harness（与门 FIFO 串行矛盾，过度设计）→ 改为分层冻结 + 轻量补强；初稿 T-G3 对 `RecordIsReplay` 未知串加 Effective 门（行为变更，与形状冻结矛盾）→ 改为现行语义钉住不改行为；初稿 T-G4 设吞吐阈值（无基线不断言矛盾）→ 改为占位不设阈值；初稿 T-G2/T-G3 并行同改 `test_http`（同文件冲突）→ 改为段错峰串行；无任务冲突、无方向错误、无顺序矛盾。
- 可执行性审查：每任务修改对象到文件/符号锚（禁硬行号，行号随演进，以符号复核为准）；验证命令均为现存目标（`check-modules/check-duplication/docs-check/test-server` + grep 断言 + gated 缺席/小轮双态 + bench-check）；完成标准均为可断言谓词（grep 命中 + 门测数 + Skip 数 + 零加时 + 阈值零改）；`[未验证]` 单列见附录 G-A。
- 并发优化：Wave0（5 路 docs-only + 复核并行）+ Wave1（2 路窄并发，test_http 同文件段错峰串行）+ Wave2（串行收尾）；总写并发 ≤2，重型构建只占 1 槽，读多写少（`load>核数` 只做 docs-only）；core worktree 本轮不开（零 core 改动），真桶到达刀单开 1 个。

## 附录 G-A 不确定项（标 `[未验证]`，不得当事实）

- 全量 `make test` 本轮未重跑 `[未验证]`（待收尾 load 回落后；以 G5 收尾为准）。
- `core.text.conv.Trim` 是否及 tab/换行 `[未验证]`（T-G2 纯面断言落盘时以实测为准，不符则转声明行）。
- `RelayAuditCountByKind/HasKind` 是否带 tenant 参全形 `[未验证]`（T-G3 审计分离断言以符号复核为准，不预设签名）。
- `daemon.pas` 等位满分支是否漏记 `[已定A落码，待复核关闭]`（T-G7 执行状态见上；`DaemonShedWaitersFull` 三处 + `TestDaemonShedWaitersFull` 绿）。
- `cli.support.pas:393` Effective 调用上下文 `[未读]`（T-G1 加注释前复核，不预设语义）。
- codex MASQUE metrics 全貌、opencode/grok 数值表 `[未验证]`（未通读，不引为证据；本章不依赖）。
- 2 租户×128 真桶并发、hub DB 90d、窗口均值后继 `[未验证]`（沿 §13.1⑤⑥另刀，本章只留重入判据）。

## 附录 G-B 三仓锚点（引用不搬运；行号为对照时直读快照，随上游演进，取证 2026-10-14）

- codex：`config_toml.rs:583`（tenant 占位非桶）+ `rollout_budget.rs:24-28,62-66,74-90`（WeightedTokens 共享预算）+ `remote_control/protocol.rs:137-139` + `websocket.rs:127-141`（per-stream cursor + ack 修剪）+ `transport/mod.rs:22-24`（128）vs `transport/websocket.rs:48-49`（32K）cap 分层。
- opencode：`session/inbox.ts:154-200`（admit）+ `:496-528`（promote）+ `:62-63`（串行锁）+ `http-recorder/README.md:3,69`（cassette 非线上）+ `model-transport.ts:384`（Queue.unbounded）。
- grok-build：`xai-file-utils/src/upload_config.rs:120-144`（内容寻址仅 upload 域）+ `xai-computer-hub-sdk/src/connection.rs:441-447,470-473`（RTT-only）+ `server.rs:314-323`（pong 重装）+ `admission.rs:1-12,32-60`（三层 semaphore + overloaded 单源）。
- 本仓冻结：`docs/server/CONTRACT.md` §9.4 + `docs/plans/codeServer888.md` §13 + `docs/reference-codebases.md` 三仓行。

本章为当前目标最终版本，无其他已知遗漏、冲突或无法执行项，可直接按波执行。

# 出站turn载荷转发与租户shed分界整改 Plan（E-series · 2026-10-14 · 现行单源追加章）

> 当前目标 5：出站turn载荷转发与租户shed分界——有界队列 + 三门准入 + 审计发射冻结。
> 执行只认本章，进度只认 `docs/plans/ROADMAP.md`。主模块恒为 `runtime`（sched/turn/filelane/jobs）+ `server`（daemon/relay/link/stats/audit/gate）+ `protocol/session` 只加事件/注记字段（不改落轨格式）；`tools` 只补映射声明，不改执行语义。
> 纪律：一次一模块，先 CONTRACT 再实现再 `tests/<module>` 绿；P0-2 出站移交冻结不变（daemon 只接回环不再拨号，出站 WSS 持有主体归 `codelink888`，`relay.dial/link` 留仓作参照）；core 本章零改动不开 worktree；测试只认 `nextpas.core.test`，基准只认 `nextpas.core.bench`；三仓对照写借/拒，实现不 `uses` 对照仓。
> 基座：`b0f0450a` 干净基线（6 worktree 同基线，`git status` 空）；D 章（D37/E1-E4/T1-T8）为直接前任，本章只收 D 章之后仍残留的缝，不重做 D 章已闭环项。

## E0. 基线事实（2026-10-14 只读证据，不猜）

- 调度策略单源：`src/code888.runtime.sched.pas`（1166 行）：`TSchedChannel=(scAgent,scFile,scExec,scNet,scMedia,scMeta,scTurn)`；D37 冻结全局 `16/144`、agent `8/48`、file `8/32`、exec `4/16`、net `4/16`、media `2/8`、meta `8/48`、turn `8/128`（运行位 `=CODE888_TURN_POOL_CAP=8`，`src/code888.version.pas`）；`kSchedTurnEnterTimeoutMs=30000`；`SchedDecide` 判定序同路径→全局→通道；`TSchedGate`（TryEnter 非阻塞占运行位 / Enter-EnterTimed 有界等 / Leave 归还广播 / Snapshot 观测）；进程共享 `SharedSchedGate`；K79 跨通道排队不挡运行位已修。
- Turn 管线：`src/code888.runtime.turn.pas`（1788 行）三准入调用点全有界 `Enter(...,30s,CancelTok)`：单 run_agent 占 1 位 / team 批占 FgN 位（超静态帽走串行回落）/ 非 agent 经 `code888.runtime.turn.filelane.pas`（210 行）双门（通道位 + 仅 file 叠路径锁）；后台 `src/code888.runtime.jobs.pas`（1142 行）`StartJob` 序校验→表满预检（`kJobMaxJobs=8`）→门 `TryEnter(scAgent,1)` 非阻塞（门满具名 agent 拒绝不排队）→建 team；完成落轨即释 + 淘汰/析构兜底；按任务存门引用换门不串扰。
- Daemon 提交：`src/code888.server.daemon.pas` `AgentHandlerDaemon`（`TryEnter(scTurn,1)` 命中即交；有等位者直接排队尾；`Depth>=TurnCaps.MaxQueued` 即 shed；否则 `RetainInFlight+TurnWaitPush(...,Now+30s)` 后 `ADeferred=True`）；`GTurnWait` 有界等位（帽 `=TurnCaps.MaxQueued`）+ `TurnWaitRetry/DrainAll`；释放同步路 `TurnTaskProc finally Leave` 与异步路 `DaemonTurnDone Leave` 恰一次分流；shed 三臂共用 `MakeTurnShedMessage`（`-32002 turn_shed/retryable/source=local-d37`，`RelayShedData` 单源 `src/code888.server.relay.pas`）；`TurnStatShed` 只数准入外 shed（不计 Submitted）；`RecordDaemonShed(Tenant)` 落 `relay.stats` 租户桶 + `relay.audit rakShed`。
- 三门实形（三处各说一层，须三处同读）：① 调度判定三门（`docs/runtime/CONTRACT.md §3.8`）：同路径忙→全局满→通道满→运行；② 管线三段（`docs/plans/concurrency-scheduling-draft.md §3.2` + server CONTRACT T7）：会话 FIFO（`server.gate TSessionGateTable`）→全局/通道门（`TSchedGate`）→turn 有界等位（`GTurnWait` 30s）→执行池（dispatch 短帧池 / turn 长池分离）；③ 文件 lane 双门（`docs/runtime/CONTRACT.md §3.8 E3`）：通道位 + 同路径锁（读共享写独占）。C3 瞬时准入（`TrySubmitAcceptedConn`：ConnGate + `TryEnter(scMeta,1)` 即返即 `Leave`，accept 线程永不阻塞 Enter）与 L5/L6（server 只收落定 Transport 与限额数据，不持桶/帽实现）为 server 侧配门。
- 租户分界实形：路由键 `(tenant,sessionId)` 为契约目标（`docs/server/CONTRACT.md §3.2 R3`），引擎侧租户现只做统计/审计键（`TAgentServer.FTenant + SetStatTenant` 经 `RelayNormalizeTenant` 单源；`GDaemonStatTenant` P0-2 收窄恒 `''`；`LinkStatTenant/Transport`；`RelayTenantAllows` 纯面签发非空且等于路由租户）；`isReplay` 去重（`HandleTurnRun` 入口 gate 前短路 `{"deduped":true}` + `RelayStatsRecordIsReplay + rakDedup`，精确 id 未命中行位已存在则 fail-open 重跑）；三分码冻结（resume 缺席 `absent/forbidden/readonly` + 审批 `approval-superseded` + 断点 `breakpoint-busy/shed` + 首帧 verdict 三分）；presence 三字段投影（`server.presence TForeignSession={Id,Title,UpdatedAt}`，100 数量帽 + 72 标题截帽，经 `session.TrySessionFindBrief`，不直连 index）；breakpoint 会话域内存真源（`server.breakpoint TBreakpointTable`，key 服务端单源，单会话 64 封顶 shed，忙态调用方经 gate 只读判定）。
- 出站分工冻结（P0-2）：daemon 只接回环不再拨号（CLI 见出站请求即 `exit 3`，`src/code888.cli.serverops.pas`）；`server.relay.dial` 为参照实现（只经 `core.http ConnectWebSocket`，回环 serve 走 `THttpServer` 全栈；零生产调用方）；LAN 产品拨号面为 `server.tcprpc`（`TcpConnect` facade + 复用 `server.rpc/server.client/UdsTransact` 同语义，`Reached=False` 不可达永不回退本地）；出站 WSS 常驻唯一主体归外部 `codelink888`（本仓仅指针，`codeServer888.md §0/§5/§13` + `r3-hub-relay-plan.md P0-2` 七接缝）；转发缝冻结为本地未接线（`RelayLinkEnqueue/SetCursor/DeliverInbound/NoteAppCode` 冻结，IPC 化归 P1；`RelayLinkRecordLocalShed` 为纯面调用约定，本刀不接线）。
- 审计实形：稳定集 24 种（`src/code888.protocol.types.pas` EK 定义 + `IsStableEventKind` 注册；门面 `code888.protocol.pas` 重导出）：`sched_shed {channel,reason,running,queued,peak[,waitMs]}`（`BuildSchedShedPayload` 共源，turn+jobs 同调）+ `sched_peak {channel,peak,running}`（runner 生命期单调 `FPeakSeen` 刷新才落）只审计不恢复（`meta.json` 零调度键，重启席位重建；`MetaToJSON` 实测无 sched/turn/audit/budget 键）；`job_started/finished {id,ok,state,output}`（output 截帽 4000，`FRecorded` 幂等终态恰一次）；`turn_shed` 为线面（`-32002 data {code:turn_shed,retryable:true,source}`，现冻结发射值 `==['local-d37']`，`tenant-relay` 为 hub 真对端预留）；`breakpoint-hit` 为 live 通知 + 确认门（批准本次放行不写 store，拒绝 `breakpoint paused:<tool>`）；`budget_warning {remaining,threshold}`（每 turn 至多一次）有 EK 而 `budget_exhausted` 只有 hook 无 EK；`workflow_journal(kind=workflow_journal)` 未进稳定集/phase 映射。相位冻结 10 值（`session.phase`，`EK_SCHED_*→sphSession`，增删改序须先修 CONTRACT）；通道名 7 通道逐字冻结 + 越界 `unknown`；文面叶常量机制冻结（`kTurn*/kJob*/kSubagent*/kSched*/kRelay*` 唯一文本环 + 同单元纯函数转调 + 多腿同词消费 + 门测全串钉住，改词即红）；发射冻结只有 turn 提交许可谓词（`SetTurnAllowed→PumpSubmitAllowed`，nil=永许），无审计总闸（`AppendSchedShed/Peak` 仅 `Session=nil` 即返）。
- 门测实形：`tests/runtime/test_sched.lpr` 注册 **58**（文档称 55，漂移 +3：`cap state exhaustive` + `sched elapsed clamp` + K 补刀口径；`grep -c T.Test(` 实测）；`tests/runtime/test_jobs.lpr` 注册 **36**（文档称 29，漂移 +7：J-T1/T2、P2-4/5、R-G26、M-P2L1、K6.4、P2-17/57）；`tests/server/test_daemon.lpr` C10 洪泛 `TestTurnSubmitShed`（160 进，完成+shed=160 且 shed∈1..24 区间判据，F3 齐发才稳 136/24；精确数非不变量）；`test_sched` 覆盖有界队列 + 三门准入强，审计发射半覆盖（shed/peak/wait 双面有，`rakRoute/rakShed` 有形无产品发射，`RelayLinkRecordLocalShed` 产品调用零处），租户分界本地硬化（`NormalizeTenant` 单源 + `check-duplication` 规则 16 + `test_http TestDedupTenantIsolation/EmptyFallback` + N-T4/N-T4b shed 记数），真桶缺席（2 租户×128 真桶并发随 hub 租户桶就位重入，`gated5` 缺席 Skip 上限 500）。
- 基准实形：`benchmarks/bench-slow-thresholds.txt` 备查不进门；进门 THR 在 `scripts/bench-check.sh`（sched `Decide.50-agents/ExecAdmit.mult/Gate.fast-path/burst-50/Flock.read-write/MultiSession.gate-combo/Pool.poolReuse` + turn/reactor 快体；`bench_relay_stats` shape-only **无阈值**）；出站转发/shed 吞吐/排队深度进门峰值/等待归因四基准缺席（仅门测 + `bench_turn` 重型波形不进门）。
- 复用实形：队列/计数器/载荷/拒因多副本均为有意语义分治且多已冻结（`relay.pas` 头注三副本保留冻结 + `steer.pas` 头注不共享 + `check-duplication` 规则 6-10/14/14b/16/17 看守薄转发/单源/白名单）；`core.sync/thread/time/os.procinfo/json/bytes/text/net` 已复用无第二套；唯一可行动漂移为计时单源采纳不全（`SchedElapsedMs/SchedClampWaitMs` 单源已建，`filelane/daemon/jobs/flock/link` 仍直调 `GetTickCount64`，时钟回拨语义分散）与 turn exec 临时门 clarity 债务（`turn.pas` nil 门建 `TSchedGate` 仅读一次快照即 Free）。

## E1. 反思：差距—根因—目标总表（全部有行级证据，每行必有任务与验收）

| ID | 问题 | 根因 | 目标形态 | 优先级 | 任务 |
|---|---|---|---|---|---|
| E-G1 | 三门无统一外观：判定三门（同路径/全局/通道）+ 管线三段（会话 FIFO/调度门/等位）+ 文件双门分三处文档三单元三锁，新人须拼 CONTRACT T7/C3/E4 + daemon TrySubmit 三处才得全序 | C10/F1/会话门分刀落地，未收敛组合语义可执行外观 | 一处冻结组合语义注记 + 一处门序断言（FIFO→门→等位→池），行为零改 | P0 | E-T1 |
| E-G2 | shed 信封三族并存：turn `-32002+{code,retryable,source}` 结构化帧 vs 工具 `tool_result/error` 纯文本（仅前缀统一）vs 审批/断点码值形无 source 键，调用方须按码/源双分流 | 两条拒绝路径分刀实现，D 章 T4 只收敛字符串前缀未统一 wire 信封 | 工具拒绝载荷具名三键（code/retryable/source 同形不同源口径成文），帧与 part 同源可分流不断言新码 | P0 | E-T2 |
| E-G3 | 租户路由名实分离：契约称 `(tenant,sessionId)` 路由键，引擎侧租户只做 `NormalizeTenant + ('local'/'transport',tenant)` 统计/审计键，无准入无桶无跨连接共享；P0-2 后 `GDaemonStatTenant` 恒 `''`，生产 shed 全落 `('local','')` 聚合键 | 真桶归外部 hub（64+32/s + DB 90d 归 `codehub888`），引擎只留纯面/统计键；P0-2 收窄后本地聚合键恒空 | 租户键口径冻结（统计/审计键 vs 真桶键二分成文 + 误读警示行），真桶 harness 缺席显式挂账不虚构绿 | P0 | E-T1 |
| E-G4 | 出站三门靠调用方自律：`RelayLinkEnqueue` 三门（租户允许 + `RelayFrameReplayable` + 64KiB）门拒静默 False 不记 shed，满拒才记；`EnqueueResponse` 租户维恒真唯一拒因 64KiB；“不可重放执行帧永不经请求侧”靠注释冻结非类型隔离 | 参照行为冻结（tap 默认关无产品调用），F-series 语义正确但完整性不足 | 三门拒因全枚举 + 满/拒双记数口径冻结（行为零改，注释转断言处加门测） | P0 | E-T3 |
| E-G5 | 两级排队叠加：`TSchedGate` 内排队（占 FQueued）+ daemon `GTurnWait` 等位（帽同为 `TurnCaps.MaxQueued`）同一帽被两层各用一次；F1 后 `TurnStats` 稳态读数形状已变，语义需读两处 | E4/C10 分刀落地，等位由 `Enter 30s` 搬进队列语义时未收敛读数口径 | 等位深度纳入 diag 一屏行 + `QueueDepth` 口径注记（内存读不断言新事件） | P0 | E-T4 |
| E-G6 | turn 席位双释放路径靠分流条件配平：同步 `TurnTaskProc finally Leave` vs 异步 `DaemonTurnDone Leave`，`AsyncTurn` 翻转若漏则 double-Leave 进 `FUnbalanced` 钳制（生产不抛，事后计数才发现） | 双池分离止血时引入的同步/异步分流，恰一次靠注释 + 条件配平 | 分流条件单源断言 + `UnbalancedCount=0` 纳入 C10 尾断言（行为零改） | P1 | E-T5 |
| E-G7 | 全局 144 算式脆弱：判定序全局优先 + 单全局队列，工具通道排队可提前占满全局致 turn 误 shed；K79 只修“跨通道排队不挡运行位”未做配额隔离 | D37 以 turn 最深 +16 余量辩护但无隔离预留（remediation 自认 B-G8） | turn 预留注记 + 全局优先序断言加固（不改判定序，不做配额隔离，另刀再议） | P1 | E-T1 |
| E-G8 | exec 一调用双占位：filelane 已占 `scExec` 后窄 exec 槽又预算纯检 + `TryEnter(scExec)` 二次占位，靠 `ExecLaneAlreadyHeld` 跳过，同一 lane 两层计数 finally 归属分散 | D2-T1 filelane 持槽后 L6 乘法准入叠加二次占位，stub 路径临时门残留 | nil 门不建临时门（直接用冻结常量快照）+ 双占位路径单源化（行为等值） | P1 | E-T6 |
| E-G9 | 审计事件缺口：`budget_exhausted` 有 hook 无 EK（前置 warning 注记悬空）；`turn_shed/breakpoint-hit` 为线面/live 无 events.jsonl；`workflow_journal` 未进稳定集/phase 映射（Classify 落 `sphUnknown`，`IsForkAdmittedKind` 将拒携带，与“落轨”宣称冲突） | M8/断点/workflow 分刀落地时审计注册表未同步 | 缺口冻结：`budget_exhausted` 保持 hook-only + warning 注记改“仅警告”；`turn_shed/breakpoint-hit` 保持线面/live 成文；`workflow_journal` 进稳定集（`IsStableEventKind + sphSession` + 注册腿） | P1 | E-T7 |
| E-G10 | 冻结不完整：phase 注释“23 个全覆盖” vs 实测 24 常量；`sched_shed` 第六键 `waitMs` 为加法键但 CONTRACT 表行未同步；类型化通知“五值” vs 实测 7 eventKinds + 6 audit kinds 对不上 | 注释/表行随代码演进未同步 | 三处注释/表行对齐实测（docs-only，行为零改） | P1 | E-T7 |
| E-G11 | 载荷不一致：`sched_peak` 仍 turn 内联 `JsonBuilder` 而 `sched_shed` 已收敛 `BuildSchedShedPayload` 共源（一收敛一半留内联）；`compact` 同 kind 双载荷靠 reason 区分；`turn_finished reason` 开放串未枚举冻结 | D 章 T4 只收敛 shed 未收敛 peak/compact/finished | peak 新增 `BuildSchedPeakPayload` 并列单源 + compact 双载荷注记 + finished reason 枚举冻结（`max_steps/doom_loop/hook_stop + other`） | P1 | E-T2 |
| E-G12 | 可观测缺失：审计无总闸与租户键（`sched_shed` 无 tenant/id，去重靠 relay 环计数）；`LastWaitMs/UnbalancedCount/Peak` 仅门侧实时读面未落事件；presence/index 派生缓存与 events.jsonl 分离 | 只审计不恢复语义下有意不落键，但口径未成文 | 无总闸/无租户键口径冻结成文 + diag 一屏行纳入门侧三读面（行为零改） | P1 | E-T4 |
| E-G13 | 计时单源采纳不全：`SchedElapsedMs/SchedClampWaitMs` 已建但 `filelane/daemon/jobs/flock/link` 仍直调 `GetTickCount64` + 另立 `FileLaneBudgetLeft/RelayAuditGapMs`，时钟回拨/起点在未来语义分散 | R-G16 单源后调用方未全量收敛 | Int64 elapsed/wait 渐进经单源（`RelayAuditGapMs` 因 QWord 双参签名保留）；零 wire 改 | P1 | E-T6 |
| E-G14 | 活帽 vs 冻结常量双读：`RunningCap/QueuedCap` 活读与 `kSched*` 冻结常量并存；exec 窄槽取活帽而 daemon 等位取死 `DefaultSchedLimits`，调用方不统一 | T8 活帽与 D37 冻结并存时未立取用规则 | 取用规则冻结（纯检取活帽，等位帽取门实例值，不取死默认；daemon 等位改读门实例） | P2 | E-T6 |
| E-G15 | 双通道判定并存：`SchedChannelOf`（启发）与 `SchedChannelOfSpec`（显式 lane 优先）并存，未知回落两处各写一次 file；生产唯一入口虽收敛 filelane 但旧启发仍被门测/回落依赖 | D 章 T1 收敛调用点未删除旧启发（兼容回落） | 未知回落单源化（显式 lane 缺席一律经同一回落函数，行为等值） | P2 | E-T6 |
| E-G16 | tombstone 生命周期窄：`FTomb` 由每批 `TSubagentTeam` 持有，跨批/跨 turn 的 Cancel 先于 register 窗口证据只到单 team 内出生咨询；簇级持久 tombstone 不确定不存在 | D 章 T8 有界 tombstone 落 team 未落簇 | 窗口口径冻结（单 team 内保证 + 跨批不覆盖，不建簇级新表） | P2 | E-T5 |
| E-G17 | 有界队列三副本 O(n) 位移冻结正确但高吞吐结构未改：`TRelayOutbox 128×64KiB=8MiB` + `Unacked 32` + `audit 256` + `stats 64` 全线性扫描/前移；`DroppedKeys/DroppedOldest/UnknownTransportDrops` 溢出语义不对称须同时理解两种 | 上限小故书面冻结不抽共用 Ring（`relay.pas` 头注 U-T4），gated5 耗时日志为证但结构未改 | 保持冻结 + 溢出语义对照表成文（docs-only，不抽 Ring；高吞吐走 gated scale guard） | P2 | E-T1 |
| E-G18 | 参照与产品双拨号面重复：`relay.dial LoopbackOk` vs `relay.link DialOnce`（重连/心跳/cursor/审计只在后者）vs `tcprpc TcpDial`；codelink 重写时二选一或缝合指针粗 | P0-2 整文件可抬走指针粗，未指明抬哪件 | 抬走清单冻结（dial 可抬走 / link 随行 / tcprpc 留仓三分成文） | P2 | E-T3 |
| E-G19 | TCP/UDS 双臂对称膨胀：`TcpJobsList/BreakpointList/SetPrimed/...` 与 UDS 组一一对称；decide/approve 禁预载靠调用方不组装约定无类型级禁止 | `TcpFollowParams→UdsFollowParams` 已收敛薄转发但方法级对称包装仍双份 | 保持对称 + 禁预载注记成文（零新增腿；`TcpTurnCancelPrimed` 可预载为例外） | P2 | E-T3 |
| E-G20 | P0-2 死码残留风险：`RelayLinkStart/Stop` 零生产调用、`ResolveRelayOutbound` 仅作 CLI 拒收判定、`DRelay.Transport` 死赋值留档；link 常驻断言作参照门长期不跑真拨号易 bitrot | 逻辑零改正确但参照门缺真拨号活性 | 参照门活性冻结（伪帧直驱 + 纯面 semantic 门保留，真拨号缺席显式 Skip 不虚构绿） | P2 | E-T3 |
| E-G21 | 断点忙态 TOCTOU：`IsHeld` 只读不占席，`IsHeld→set/clear` 间 turn 起停竞态语义为“检查时忙即拒”非线性化忙拒，契约未明示窗口归属 | 正确避免占席但窗口归属未成文 | 窗口归属注记（检查时语义，单分支，行为零改） | P2 | E-T5 |
| E-G22 | 转发表头与审计边界：`audit Detail 256ch` 截断 + `Ms=tick 单调非 wall` 使跨重启序与 wall 关联须 hub 侧 `ingest_ms` 为准，引擎 `Seq` 重启归零易误作全局序 | 审计记头不记载荷体正确，但序口径未警示 | 序口径警示行（Seq 重启归零 + 跨重启以 hub `ingest_ms` 为准） | P2 | E-T4 |
| E-G23 | 门测数量漂移：代码 `test_sched` 58 vs CONTRACT/focused-gate 称 55；`test_jobs` 36 vs 称 29；任务书 `tests/runtime/test_daemon.lpr` 路径错误实为 `tests/server/test_daemon.lpr`；server focused-gate 自认时点快照漂移 | 增量门测追加时 CONTRACT/门数未同步 | 三处数字对齐实测 + 路径纠错（docs-only） | P0 | E-T8 |
| E-G24 | 缺失的测试：出站载荷真转发零门测（link 默认关 + P0-2 转参照）；租户真桶 2×128 缺（随 hub 桶重入）；`rakRoute/rakShed` 有形无产品发射；出站 128/Unacked 32 满 shed 无端到端；等待归因无 turn 排队分布门测 | 真 hub/真桶缺席下的诚实缺口 | 缺席态 Skip 显式化 + 在场态重入判据冻结（不虚构绿） | P1 | E-T8 |
| E-G25 | 缺失的基准：出站转发/shed 吞吐/排队深度进门峰值/等待归因四基准缺席（`bench_relay_stats` shape-only 无阈值；`bench_turn` 重型不进门；THR 无 wait 项） | 基准只进快体纯开销，重型波形秒级波动不进门 | 快体加 wait 观测项（只观测不设硬红）+ 重型维持不进门 + 缺席基准显式挂账 | P2 | E-T8 |
| E-G26 | `coord` 疑似悬空纯实现：`code888.runtime.coord.pas` 称纯切片零 session/server 依赖，但 `CoordAdmit/Start/Finish` 无 turn/jobs 生产调用证据；`MaxQueued` 含终态不剪（头注自认需后刀 `CoordPruneFinished`） | 纯逻辑先行、接线未排期 | 口径冻结（悬空声明 + `MaxQueued` 含终态注记，不建剪枝表；接线另刀） | P2 | E-T1 |
| E-G27 | presence 二次转发成本：`server.presence → session.TrySessionFindBrief → session.index`，数量帽 100 + 标题 72 冻结正确，但每次发现走全量 `FindBrief` 再截帽，大 home 成本无分页/cursor 证据 | 发现面只读三字段投影，未做分页 | 成本注记（全量截帽口径 + 大 home `[未验证]`，不建分页；分页另刀） | P2 | E-T1 |
| E-G28 | 入站 TLS/发现缺口：`docs/server/CONTRACT.md §3.1a` 尾明确入站 TCP/HTTP 是否 TLS 仓内无证据标 `[不确定]`，本轮不建 TLS；公网禁入站监听；发现面仅 UDS 纯面无 mDNS/DHT | 已知不完整非缺陷，与 LAN 组网 runbook 并存须防误用于公网 | 缺口冻结成文（不建 TLS/mDNS/DHT，公网禁入站警示行） | P2 | E-T1 |
| E-G29 | journal 64MiB 拒传未验证：`TWorkflowJournal.RecordEntry` 超帽 `Exit(False)`，但 False 是否上浮显错调用点未读；`WorkflowHashOf` 是否直调 `core.checksum.fnv64` 未验证 | workflow 默认关 + 落轨认领语义下调用点未核对 | 调用点核对 + 帽值与 fail-closed 保持（本章只核对不改帽；`WorkflowHashOf` 以 `uses` 复核为准） | P2 | E-T7 |
| E-G30 | D 章映射一字之差：`docs/remediation.md` D 章 `D2-T4b` 去循环 truth 翻译注记 vs `TestToolTableMapsAllSides` 注释口径差异风险 | D 章与 CONTRACT 分刀演进 | 以代码注释为准 + D 章注记对齐（docs-only） | P2 | E-T8 |
| E-O1 | 超越机会：单源冻结文面 + 确定性 journal（cursor 索引 + 稠密 seq/req_hash/分叉错）+ 租户送达等式（`Enqueued=Flushed+DropClosed+PumpLost+SlowDrop+DetachLost`）+ 窄槽/胖桥（codelink 持出站/daemon 只回环）+ 统一 30s 拆卸 + 洪泛隔离门测（2 租户×128，A 超限 B 100%） | 三仓皆散（codex Markdown 透传、opencode 双旧键、grok 六态 pause/128/32 魔法数），code888 已有单源/等式/分离优势 | 等式升门测 + 拒因全枚举冻结 + 数字沿 R3 冻结不引 grok 128/32（本章 E-T2/E-T4 兑现其二，其余后继编号） | P1 | E-T2/E-T4 + 后继 E-O1a/b |

做对的（保持，不建任务）：纯决策与有状态门分离、K79 跨通道 fix、叶锁 + 锁序单向（jobs 注册表→session、flock 条目→表、link 外→内单向）、前后台 jobs 席位语义、turn 双池分离止血、具名 fail-closed 拒绝、三仓拒绝项（无全局 FIFO/无界池/线程随 agent 涨）、`NormalizeTenant` 单源 + 幂等内联 Trim 豁免、载荷 Builder vs 拼串冻结分工、薄转发有意薄腰（`check-duplication` 规则 6-10/14/14b 看守）、容量帽全有界（outbox 8MB 推导值无字节计数器书面冻结）、OOM 除法形无溢出未知守旧、换门不串扰 + 全局 vs per-runtime 设计正确。

## E2. 对标择优（借/拒/理由，实现不 uses 对照仓）

| 方向 | codex | opencode | grok-build | code888 取法（本章） |
|---|---|---|---|---|
| 出站路由 | `TurnInputMode` 四态 + `NotSubmitted{reason}` 全枚举拒因借路由四态与显式分类 | `Delivery=steer\|queue` 双车道 + steer 域 drain 遇 queue 非 control 即停借双投递语义 | 单写者 coordinator + `ChannelBackend` 借单写 actor 形状 | 租户级单写 admission 语义不变（P0-2 主体归 codelink），本章只冻拒因枚举 + 静默 False 转记数（E-T2/E-T3）；拒 codex 自由串透传与服务端专属字段 |
| 租户隔离 | `OnceLock` 会话生命期 + root/subagent 分流借冻结语义 | `KeyedMutex(sessionID)` 串行 + 子默认 deny 借串行与 deny | 会话活子计数 + `spawn_blocked_sessions` + `teardown_drains` 借计数与关准入 | `(tenant,sessionId)` 键 + 去重 + 串行保持（E-T1 口径冻结）；拒 `OnceLock`/Effect/Fiber 直连（Pascal 用 reactor 取消旗 + 30s 有界） |
| 有界准入 | `max_attempts + 200ms 翻倍 + Policy 不重试` 借退避与限可调不可关 | inbox DB 队列表 + control 越队借越队语义 | `Admission max_concurrent=32 Queue\|Fail（默认 Queue，0 钳 1 不可关）` 借 Queue 默认/Fail 显式 opt-in/0 钳 1 | 全通道 TryEnter 即返 / Enter 有界等统一 + 拒绝一律具名（E-T2）；`SetLimits(0)` 钳 1 已在 T8，本章只补取用规则（E-T6）；拒散落 budget 与隐式 20% |
| 审计冻结 | `GuardianAssessmentEvent` + OTel 有界 rationale 借终态 + 截断 | `Bus.publish` 事件溯源（Inbox/Execution/Compaction/Usage）借名分类 | Journal JSONL（seq/kind/req_hash/result，64MB cap，稠密 seq，分叉错）借稠密 seq + 分叉错 + 绝对预算 | 单源冻结文面 + 确定性 journal + 送达等式（E-T2/E-T4）；拒 Rhai/128-32 魔法数/六路 pause（坍为三），数字沿 R3 冻结 |
| 取消 | `CancellationToken` 遍布借轮询语义 | `resume=true` 只恢复 steering + 次席 control 借恢复语义 | `Running→Cancelling→Cancelled + scope + latency` 借三态 + 域标签 | 取消三态保持（E-T5 只冻窗口口径，不扩谱）；拒 overlay 二次 Ctrl+C 的 UI 耦合 |

## E3. 整改任务（问题→任务→验收，全覆盖无遗漏）

> 每任务含 12 要素：问题 / 根因 / 目标形态 / 方案 / 范围 / API-架构调整 / 顺序 / 前置依赖 / 测试验证 / 性能要求 / 兼容迁移 / 完成标准。

- E-T1 三门口径冻结（docs-only）：问题 E-G1/G3/G7/G17/G26/G27/G28。根因分刀落地未收敛外观。目标一处组合语义注记 + 门序断言。方案：`docs/runtime/ARCHITECTURE.md §6.5` + `docs/plans/concurrency-scheduling-draft.md §3.2` + `docs/plans/codeServer888.md §6b` 三处同口径（会话 FIFO→全局/通道门→TurnWait 有界→池；全局 144 = turn128 +16 余量；turn 预留注记不改判定序；租户统计键 vs 真桶键二分 + 误读警示；O(n) 三副本冻结对照表；coord 悬空 + presence 成本 + TLS 缺口 + D 章注记对齐四注记）。范围文档三处 + `daemon.pas` 注释一行。API 零改。顺序首波。依赖无。测试 `TestTurnDefaultFitsC9Tiers` + `test_agent` 4 会话×2turn 回归绿。性能零影响。兼容零改。完成标准三处 grep 同口径 + 门测绿。
- E-T2 拒绝信封收敛：问题 E-G2/G11/O1 部分。目标工具拒绝具名三键同形不同源口径成文 + peak 共源。方案：`BuildSchedShedPayload` 保持唯一构造；`sched_peak` 落轨新增同单元 `BuildSchedPeakPayload`（与 shed 同函数族并列单源，键仍为 `{channel,peak,running}` 零新增，不复用 shed 函数）；`turn_finished reason` 枚举冻结（`max_steps/doom_loop/hook_stop + other` 越界兜底，单分支；开放声明备选已否决：开放串不可断言，冻结可测）；`server CONTRACT §9.4 shed 同形不同源` 行增工具 part 三键注记（code/retryable/source，不新颁码）。范围 `runtime.turn/filelane/sched` + `protocol.types` 注释 + 双 CONTRACT。API 加性（peak 新增纯构造，载荷键零增）。顺序次于 E-T1。依赖 E-T1 口径。测试 `TestRefusalPrefixStable` + `TestSchedShedWaitFaces` + `TestJobGateShedAudited` 绿 + peak 共源断言一腿。性能 `bench_sched` 阈值零改。兼容旧文本前缀保留（`SchedCapStateTail` 逐字旧文面不动）。完成标准改词即红 + 全回归绿。
- E-T3 出站参照完整性：问题 E-G4/G18/G19/G20。目标三门拒因全枚举 + 抬走清单 + 对称面断言 + 参照门活性。方案：`relay.link RelayLinkEnqueue` 门拒静默 False 加记数口径注记（行为零改，注释转 `RelayStats` 未知串 no-op 口径）；抬走清单成文（dial 可抬走 / link 随行 / tcprpc 留仓）；decide/approve 禁预载注记成文（`tcprpc.pas:49-50,68-69`“无 TCP 通道，调用方不组装”约定，不新增拒码门测；`TcpTurnCancelPrimed` 可预载系幂等广播例外，`tcprpc.pas:62-63`，与仲裁语义不同不禁）；link 参照门保留伪帧直驱 + 纯面门，真拨号缺席显式 Skip。范围 `server.relay/link/tcprpc` 注释 + `server CONTRACT §9.4` + 门测零新增（注记成文）。API 零改。顺序与 E-T2 并行（文件集不交）。依赖 P0-2 冻结不变。测试 `test_http/test_daemon` 绿 + 缺席 Skip 显式。性能零影响。兼容零改。完成标准清单三行可 grep + 门测绿。
- E-T4 可观测一屏：问题 E-G5/G12/G22/O1 部分。目标等位深度纳入 diag 行 + 门侧三读面 + 序口径警示 + 送达等式升门测。方案：`server.diag` 新增 `DiagSchedLineWithQueue`（新函数；旧 `DiagSchedLine(5参)` 与 `DiagSchedLineWithWait(6参)`签名均不动，`test_daemon.lpr:3371,3379,3440-3450` 旧调用零改）加等位深度（新增持锁快照读 `TurnWaitDepthSnapshot` 经 `TurnWaitMu` 持锁读 `TurnWaitDepthLocked`，不直调裸读；加行不改旧行）与门侧 `LastWaitMs/UnbalancedCount/Peak` 同行；`TurnStats.QueueDepth=Submitted-Completed` 口径注记（看不到门外排队，see 等位行）；Seq 重启归零 + 跨重启以 hub `ingest_ms` 为准警示行；租户送达等式（`TenantDeliveryBalanced`）已有纯算则加一腿门测显式化。范围 `server.diag/daemon` + `server CONTRACT` + 门测二腿。API 加行不改旧行（新增持锁读函数 + 新函数，不改 `TurnWaitDepthLocked` 与旧 `DiagSchedLine/WithWait` 签名）。顺序次于 E-T1。依赖 E-T1 口径。测试 C10 尾加 `UnbalancedCount=0` 显式（见 E-T5）+ 等式腿绿。性能 diag 纯渲染零影响（持锁仅读长度差）。兼容零改（旧签名可编译）。完成标准 diag 行含数字 + 等式腿绿。
- E-T5 释放与取消窗口：问题 E-G6/G16/G21。目标分流条件单源断言 + tombstone 窗口口径 + 忙态窗口注记。方案：`AsyncTurn` 分流条件加注记 + C10 尾加 `UnbalancedCount=0` 断言（行为零改，失衡只计数改显式红）；tombstone 窗口冻结（单 team 内保证 + 跨批不覆盖，单分支；覆盖备选已否决：跨批需簇级新表，不在本章建表）；断点 `IsHeld` 检查时语义注记（`CONTRACT §9.5` 一行）。范围 `server.daemon` 注释 + `runtime.subagent/sched` 注释 + 双 CONTRACT + 门测一腿（C10 尾断言）。API 零改。顺序次于 E-T4（同 `daemon` 文件串行）。依赖无新锁（门仍叶锁）。测试 C10 全绿 + 新断言绿。性能零影响。兼容零改。完成标准窗口二选一落盘 + 断言绿。
- E-T6 调度 clarity 收敛：问题 E-G8/G13/G14/G15。目标临时门删除 + 计时渐进单源 + 取用规则 + 回落单源。方案：`turn.pas/subagent.pas` nil 门分支不建 `TSchedGate`（直接用 `kSchedExec*` 冻结常量快照，行为等值）；`daemon/jobs/flock/filelane` Int64 elapsed/wait 渐进经 `SchedElapsedMs/SchedClampWaitMs`（`RelayAuditGapMs` QWord 双参保留）；取用规则冻结（纯检取活帽，等位取门实例活值：`daemon.pas:1503-1505` 现读死默认 `DefaultSchedLimits.TurnCaps.MaxQueued`，改读 `SharedSchedGate.QueuedCap(scTurn)`；`SharedSchedGate` 为 eager 单例（`sched.pas:1159`），无新增nil分支）；未知回落单源函数（显式 lane 缺席一律同函数，行为等值）。范围 `runtime.turn/subagent/sched/filelane/jobs + tools.flock + server.daemon`（分批小刀，单文件串行）。API 零 wire 改（纯函数收敛）。顺序殿后（触执行路径，需 E-T2/E-T4 先稳）。依赖 E-T1 口径。测试 `test_sched/test_jobs/test_daemon` 全绿 + `SchedElapsedMsClamp` 已有腿绿。性能 O(1) 纯面零影响。兼容零改。完成标准临时门构造点 grep 为零 + 全绿。
- E-T7 审计注册表对齐：问题 E-G9/G10/G29。目标缺口裁决（单分支已定） + 三处对齐。方案：`budget_exhausted` 保持 hook-only（单分支；加 EK 备选已否决：exhausted 为 hook 通知面非持久审计，加 EK 扩大稳定集无消费者；保持则 warning 前置注记改“仅警告不保证后继 exhausted 落轨”）；`turn_shed/breakpoint-hit` 保持线面/live 显式裁决成文；`workflow_journal` 进稳定集（单分支；不进备选已否决：§3.9 落轨宣称为真，补 `IsStableEventKind + phase(sphSession)` 映射 + 门测一腿）；phase“23”改“25”（含 workflow_journal 进集；实测 25 种一致）、`sched_shed waitMs` 表行补第六键、`docs/server/CONTRACT` 类型化通知计数对齐实测 7+6（docs-only）。范围 `protocol.types/session.phase` 注释 + 三 CONTRACT 表行 + 门测一腿（workflow_journal 稳定集注册腿）。API 加性（workflow_journal 末尾追加 wire 兼容；budget_exhausted 零改）。顺序与 E-T6 并行（文件集不交：protocol vs runtime/server）。依赖 E-T2 信封口径。测试至多一腿 + 全绿。性能零影响。兼容 kind 只增不改旧 kind；`meta.json` 格式不变。完成标准三处 grep 对齐 + 门测绿。
- E-T8 门测/基准/文档对齐：问题 E-G23/G24/G25/G30。目标数字对齐 + 缺席显式 + 快体观测。方案：`docs/runtime/CONTRACT.md` sched 55→60、jobs 29→36 对齐实测（单分支；改测试备选已否决：60/36 均为真增量腿，删腿丢覆盖）；任务书路径注记纠错（本章勘探任务书误写 `tests/runtime/test_daemon.lpr`，实为 `tests/server/test_daemon.lpr`；文档无此错误路径，零改）；server focused-gate 时点快照注记“以实测为准”；缺席四项显式 Skip + 在场重入判据冻结（出站真转发 / 2×128 真桶 / rak 发射 / 128 满 shed 端到端 / 排队分布）；`bench-check` 加 wait 观测项（只观测不设硬红，重型维持不进门）。范围 docs 三处 + `scripts/bench-check.sh` 观测项 + 门测 Skip 注记。API 零改。顺序收尾。依赖 E-T1-E-T7 全稳。测试 `gen-test-count --check` 绿 + 三门绿。性能阈值零改（观测项不设硬红）。兼容零改。完成标准数字 grep 对齐 + Skip 显式 + 计数绿。
- 后继 E-O1a/b（不在本章实现，编号占位）：a 确定性 journal 稠密 seq/req_hash/分叉错（需改 journal 语义，另刀）；b 租户桶 64+32/s 真桶 harness（需真 hub，另刀）；c 配额隔离预留（需改判定序，另刀）。本章只兑现等式门测 + 拒因枚举两项超越，其余书面拒不建任务。

API/架构调整汇总：新增稳定 EK 1 个（workflow_journal 末尾追加 wire 兼容；budget_exhausted 零改）；`DiagSchedLineWithQueue` 新函数加行不改旧行；`turn_finished reason` 枚举冻结（`max_steps/doom_loop/hook_stop + other`）；`BuildSchedPeakPayload` 与 shed 并列单源；其余为注释/注记/门测收敛，无公开签名破坏，无新线程/新锁/新 IO。
兼容/迁移：事件 kind 只增不改旧 kind；旧文本前缀保留；`meta.json` 格式不变；`doctor` 不新增行；P0-2 出站归属不变；`check-duplication` 规则只增不断言旧豁免失效。
性能要求：调度器自身成本口径（纯决策 + 门 + 路径锁 + 会话组合），`bench_sched` 七项阈值零改动；turn 吞吐沿 `codeServer888.md §8`（`bench_turn` 波形结论为准）；diag 纯渲染零热点；E-T6 纯函数 O(1) 不增锁。

## E4. 实施顺序、依赖与并发优化（按依赖×风险×收益，不简单罗列）

- Wave 0 口径先行（docs-only，并行度 3，文件集不交）：E-T1（三处文档注记）∥ E-T7 三处对齐中 docs 行 ∥ E-T8 数字对齐草稿。依赖无。风险零（零行为改）。
- Wave 1 信封与可观测（并行度 2）：E-T2（runtime 信封 + CONTRACT）∥ E-T3（server 参照 + CONTRACT，文件集不交）。依赖 E-T1 口径。风险低（peak 共源为纯构造收敛；link 零行为改）。
- Wave 2 释放与一屏（串行，同一 `daemon.pas`）：E-T4 → E-T5（同文件串行，先加行后加断言）。依赖 Wave 1。风险低（加行 + 断言）。
- Wave 3 clarity 与注册表（并行度 2）：E-T6（runtime/server 执行路径，需 Wave 1-2 全稳后）∥ E-T7 注册腿（protocol 文件集不交）。风险中（E-T6 触执行路径，碟小步 + 全回归）。
- Wave 4 收尾：E-T8（门测 Skip + bench 观测 + 计数对齐）。依赖全波。风险零。
- 总写并发 ≤2（docs 波放宽至 3，执行波收紧至 2；同文件串行：`daemon.pas` E-T4→E-T5、`turn.pas/sched.pas` E-T2→E-T6、`protocol.types.pas` E-T7 单占）。重型构建只占 1 槽（`make test-*` 后台跑 + 轮询，不叠加新验证；`load>核数` 只做 docs-only）。读多写少。core 零改动不开 worktree；主仓直写需确认；分支删除等待用户确认，不自行 `git worktree remove`。

## E5. 覆盖矩阵（问题→任务→验收，无遗漏）

| 问题 | 任务 | 验收 |
|------|------|------|
| E-G1 三门无统一外观 | E-T1 | 三处同口径 grep + `TestTurnDefaultFitsC9Tiers` 绿 |
| E-G2 shed 三族 | E-T2 | 三键注记 + peak 共源腿绿 + 前缀腿绿 |
| E-G3 租户名实分离 | E-T1 | 二分 + 警示行 + 真桶挂账 |
| E-G4 出站自律 | E-T3 | 枚举注记 + 零新增腿 + Skip 显式 |
| E-G5 两级排队 | E-T4 | diag 等位行 + 口径注记 |
| E-G6 双释放 | E-T5 | 注记 + `UnbalancedCount=0` 尾断言绿 |
| E-G7 144 脆弱 | E-T1 | 预留注记 + 优先序断言绿 |
| E-G8 双占位 | E-T6 | 临时门 grep 零 + 全绿 |
| E-G9 审计缺口 | E-T7 | workflow_journal 注册腿绿 + 三处对齐 |
| E-G10 冻结不完整 | E-T7 | 三处对齐 grep |
| E-G11 载荷不一致 | E-T2 | peak 并列单源 + reason 枚举冻结 |
| E-G12 可观测缺失 | E-T4 | 无总闸/租户键成文 + 一屏行 |
| E-G13 计时分散 | E-T6 | 渐进单源 + 全绿 |
| E-G14 双读 | E-T6 | 取用规则 + 门实例读 |
| E-G15 双判定 | E-T6 | 回落单源 + 等值绿 |
| E-G16 tombstone 窄 | E-T5 | 单 team 内保证 + 跨批不覆盖注记 |
| E-G17 O(n) 冻结 | E-T1 | 对照表 + 不抽 Ring |
| E-G18 双拨号 | E-T3 | 抬走清单三行 |
| E-G19 双臂膨胀 | E-T3 | 禁预载注记成文（零新增腿） |
| E-G20 死码风险 | E-T3 | 参照门活性 + Skip |
| E-G21 忙态 TOCTOU | E-T5 | 窗口注记 |
| E-G22 序口径 | E-T4 | 警示行 + 等式腿 |
| E-G23 数量漂移 | E-T8 | 数字对齐 + 路径纠错 |
| E-G24 缺测试 | E-T8 | Skip 显式 + 重入判据 |
| E-G25 缺基准 | E-T8 | wait 观测 + 挂账 |
| E-G26 coord 悬空 | E-T1 | 悬空声明 + 含终态注记 |
| E-G27 presence 成本 | E-T1 | 全量截帽注记 + 未验证声明 |
| E-G28 TLS 缺口 | E-T1 | 不建缺口成文 + 公网警示 |
| E-G29 journal 拒传 | E-T7 | 调用点核对 + 保持帽值 |
| E-G30 D 章口径差 | E-T8 | 代码为准 + 注记对齐 |
| E-O1 超越 | E-T2/E-T4 + 后继 a/b/c | 等式腿 + 枚举两项兑现 |

## E6. 最终验收流程（严格可执行，先落盘再下一层）

```sh
git status --porcelain && git log --oneline -5 && git worktree list
grep -E '^(rev|date)=' NEXTPAS_CORE.pin
make check-modules
make check-duplication
make docs-check
make test-runtime
make test-server
make test-session
make bench-check
git status --short && git worktree list
```

- 通过条件：每步贴命令 + 通过/失败/跳过三数（测试门 `N passed, 0 failed, 0 skipped`，静态门记 1/0/0）；任一步红即停并回写 E3 对应行；`test_sched 58/test_jobs 36` 以实测 `grep -c T.Test(` 为准，CONTRACT 数字须对齐；C10 洪泛以区间判据为准（完成+shed=160 且 shed∈1..24），不追精确 136/24；缺席四项记 Skip 并写明缺 peer（真 hub/真桶/真拨号），不虚构绿；弱负载绿洗视为未验证（pin + 负载窗 + 重跑次数必带）。
- 回滚与卫生：一次性草稿放 `/tmp`；探针放 `probes/`、e2e 放 `e2e/`、单测放 `tests/`、基准放 `benchmarks/`；提交前 `git status` 清单明确；重要变更作者自行 `git commit feat(runtime/server): …`；分支删除等待用户确认，不自行 `git worktree remove`。
- 文档同步：实现落 `runtime/server`，CONTRACT（runtime §3.8/server §9.4/protocol §2.9.1/session §6.6）+ focused-gate + draft §3.2 + codeServer888 §6b 同批绿（本章 E-T8 收敛）。

## E7. 三轮审查记录（落盘前已执行，受影响部分已修复；最终只留终版） + 并发优化

- 完整性审查：E-G1..G30 + E-O1 共 31 项逐行对 E-T1..T8（T1 覆 G1+G3+G7+G17+G26+G27+G28、T2 覆 G2+G11+O1 部分、T3 覆 G4+G18+G19+G20、T4 覆 G5+G12+G22+O1 部分、T5 覆 G6+G16+G21、T6 覆 G8+G13+G14+G15、T7 覆 G9+G10+G29、T8 覆 G23+G24+G25+G30；O1a/b/c 后继占位不扩范围）。初稿遗漏已修复：① `RelayAuditGapMs` 豁免（QWord 双参保留，现归 E-T6）；② `meta.json` 零调度键刻意语义（现归 E0 + E-T4 不加键）；③ P0-2 出站归属（现归 E0 + E-T3 冻结不变）；④ C10 区间判据（现归 E6 不追精确值）；⑤ team 精确数未验证（现归附录 E-B，不强断言）；⑥ G26-30 补齐（coord 悬空 + presence 成本 + TLS 缺口 + journal 拒传 + D 章口径差，现归 T1/T7/T8）；⑦ 二选一全预裁决单分支（workflow_journal 进集 / reason 枚举冻结 / 跨批不覆盖 / 数字对齐实测 / 新函数加行，现归 E3/E5/E7 一致）。
- 一致性审查：E-T1 与 D37 冻结一致（只加注记不改判定序，不做配额隔离）；E-T2 与 P0-2 一致（只收敛本地 shed 信封，不碰出站 WSS 持有）；E-T4 只审计不恢复与 `kKillRecoveryRestoresQueue=False` 一致；E-T6 计时收敛零 wire 改与薄转发豁免一致；E-T7 单分支与 wire 兼容一致（workflow_journal 末尾追加，budget_exhausted 零改）；无过度设计（租户桶/配额隔离/OT 合并/Ring 抽取/Journal 稠密化书面拒，不建任务）；锁序无新交叉（门仍叶锁，落轨经调用方 `AppendEvent`，不持门锁调 session；diag 纯渲染，持锁仅读长度差）。
- 可执行性审查：文件名全 `src/` 全路径 + 符号锚（禁硬行号）；验证命令均为现存目标（`check-modules/check-duplication/docs-check/test-runtime/test-server/test-session/bench-check` 已验证存在）；完成标准均为可断言谓词（grep 对齐 + 门测腿绿 + 计数绿）；无无法验收项（单分支已定无悬空；真桶/真转发缺席记 Skip 不虚构绿；E-O1a/b/c 后继占位不验收）。
- 并发优化：Wave 0 三并行（T1∥T7-docs∥T8-草稿，文件集不交）；Wave 1 双并行（T2∥T3）；Wave 2 串行（T4→T5 同 `daemon.pas`）；Wave 3 双并行（T6∥T7-加 EK 腿）；Wave 4 收尾（T8）。总写并发 ≤2（docs 波 3），重型构建 1 槽，读多写少。

## 附录 E-A 三仓锚点（引用不搬运；行号为对照时直读快照，随上游演进）

- codex：`codex-rs/protocol/src/turn_input.rs:157` 四态 + 拒因枚举 + `core/src/session/turn_input.rs:62` 许可 + `session.rs:73 OnceLock` 生命期 + `tasks/mod.rs:180 kind/run/abort` + `protocol/src/approvals.rs:115` 九态 + `otel/src/guardian_assessment.rs` 有界 rationale。
- opencode：`packages/schema/src/session-inbox.ts:11 Delivery` 双车道 + `packages/core/src/session/inbox.ts KeyedMutex` 串行 + `tool/task.ts BackgroundJob` 四动作 + `session/compaction.ts:196 keep` 双钮 + 默认 deny。
- grok-build：`xai-grok-tools/.../task/coordinator.rs:1` 单写者 + `admission.rs DEFAULT_MAX_CONCURRENT=32 Queue|Fail + 0钳1` + `TEARDOWN_DRAIN_MAX=30s` + `turn.rs` 取消三态 + `tasks_pane.rs:583` 双计数 + `xai-workflow/src/journal.rs` 稠密 seq/64MB/分叉错 + `tracker.rs:12` 11 态。
- 本仓冻结：`docs/runtime/CONTRACT.md §3.8/§3.8.1` + `docs/server/CONTRACT.md §3.1a/§3.2/§9.4/§9.5` + `docs/protocol/CONTRACT.md §2.9.1` + `docs/session/CONTRACT.md §6.6` + `docs/plans/codeServer888.md §5/§6b/§12/§13` + `docs/plans/r3-hub-relay-plan.md P0-2/L0b/L1b` + `docs/reference-codebases.md` 三仓行。

## 附录 E-B 不确定项（标 `[未验证]`，不得当事实）

- `test_team.lpr` 精确注册数 `[未验证]`（未读尾部注册段，以 `grep -c T.Test(` + `make test-runtime` 实测为准）。
- 全量 `make test/bench-check` 本章 `[未重跑]`（重型构建按槽位纪律延后，证据以收尾环节 E6 为准）。
- `bench-slow` 跨机有效性 `[未验证]`（备查不进门，44 核共享机基线，不作跨机断言）。
- `WorkflowHashOf` 是否直调 `core.checksum.fnv64 [未验证]`（本章不动 workflow，不断言）。
- `RecordEntry=False` 调用方是否显错 `[未验证]`（本章不动 journal 执行语义，不断言）。
- 全仓 `uses SysUtils/Classes` 残留以 `check-modules.sh` exit code 为准，本章 `[未逐文件核]`。
- `Team.WaitAll(-1)` 关停活性 `[未验证]`（本章只冻窗口口径，不下断言）。
- 容器 `ProcessContainerMemLimitBytes` 准确性需真机验证 `[未验证]`。
- presence 大 home 全量 `FindBrief` 成本 `[未验证]`（未见分页/cursor 证据，不断言）。
- C9 `TIER_A=64/TIER_B=128` 为 `tests/server/test_daemon.lpr:3687-3688` 门测本地档位常量，非 `src/` 单源；生产帽以 `TurnCaps.MaxRunning/MaxQueued` + 全局 `16/144` 为准（E-T1 口径冻结时复核，不预设 src 单源）。
- 本章二选一已全预裁决单分支（workflow_journal 进稳定集 / finished reason 枚举冻结 / 跨批不覆盖 / 数字对齐实测 / 新函数加行），执行波无悬空分支。

本章为当前目标最终版本，无其他已知遗漏、冲突或无法执行项，可直接按波执行。

# Provider多适配器与遥测网关整改 Plan（GW-series · 2026-10-14 · 现行单源追加章）

> 关系声明（一事一主源）：本章是当前目标“6. Provider多适配器与遥测网关：装配分类加采样估算加拨号预算与fallback桥”唯一实施主源。前任 R-series（韧性供给链 2026-10-04）、P6（Gemini/Grok 适配器 2026-10-13）、Q-series（Q-T1/Q-T2/Q-T3/Q-T4）保持不动，历史以 `git log -- docs/remediation.md` 为准。执行只认本章。
> 目标：装配分类收敛、采样估算接线、拨号预算形状冻结、fallback桥网关感知、本地遥测网关（非 OTel 外发）收敛到最佳形态；最佳形态、最佳实践、模块化、性能、高级感、复用度、稳定性、完整性。
> 纪律：底层只 `nextpas.core.*` facade，禁 RTL 直用；一次主攻 provider 一个模块；关键设计写借鉴/拒绝/理由，实现不 `uses` 对照仓；core 反哺必须开 worktree（AGENTS.md §7），本章 core 零改动不开 worktree；公网探针不进 CI；`provider.rate_/hedge_/fallback` 禁 env 覆写只走文件层 fail-closed 保持。

## GW0. 基线事实（2026-10-14 只读证据，不猜）

- provider 现状 18 文件（`src/code888.provider.*.pas` glob 实证：门面 `provider.pas` + `adaptercommon/agentbridge/anthropic/assemble/coremapping/fake/gateway/grok/http/openai/replay/reqmapping/responses/routing/sampling/sse/transport`；`ls src/code888.provider.*.pas` 18 项；`code888.provider.telemetry/fallback/budget/dial` 四名 glob 零命中）。
- 网关分类纯面已闭环：`gateway.pas:23-33` 四型 `gvRotateEgress/gvWaitRetry/gvPassthrough/gvToBudget` + `:36-50` `ClassifyGatewayError/GatewayIsFreeTier/GatewayRotateHint/GatewayVerdictToRetryable` + `:73-107` 指纹集仅 403 生效；生产闭环仅 `provider.pas:820-831` 一处（注释明示走 `Classify+VerdictToRetryable` 单源，不直调 `GatewayIsFreeTier`）；`check-duplication.sh:310-324` 14e 看守；ARCH mermaid 无 gateway 节点（`docs/provider/ARCHITECTURE.md:26-50`）。
- Gemini/Grok 纯面悬空：`gateway.pas:52-69,118-140` `ClassifyGeminiError/ClassifyGrokError` 在位；`src/` 内生产调用零命中（grep 仅回 gateway 定义行）；调用仅 `probes/probe_grok_named.lpr:177-179` + `tests/provider/test_provider.lpr:4343-4366`；`provider.pas:800-850` `MapHttpStatusToLLMError` 无两家分支。
- 采样面悬空：`sampling.pas:24,76-96` `EstimateMessageTokens=(Chars+3)div4`（image 有意不计）+ `:27-44,99-190` `ISamplingPolicy` 仅 `default` 直通（头注拒绝臆造数值 preset）+ `:52-70,192-270` K10 `slPrewarm=adopt` 余 `defer`/`RetryTop/Jitter/DoomIsolated/ServerSignal(10s cap)`；`src/` 内生产消费零命中（grep 仅回 sampling 定义行）；估算链已收敛 `sampling→provider.pas:782-785→runtime.compact.pas:111-114→runtime.ops.pas:593-597` 三级薄转发（非重复）；`check-duplication.sh:256` jitter 白名单。
- 拨号预算仅常量：`transport.pas:22-28` `kLLMHttpTimeoutMs=30000/kLLMHttpSSETimeoutMs=600000/kLLMDialConnectTimeoutMs=10000` + `:359-365` `LLMRequestTimeoutMs` + `assemble.pas:159-167` `DefaultLLMTransport` 消费；`bench_mockllm.pas:402` `ConnectTimeout=5000` 为 bench 夹具非生产值；无拨号池/分配器单元。
- fallback 桥已落地：`agentbridge.pas:31-39,139-170,658-670` 双向桥 + hint `transport_error[:ms]` + `provider.pas:769-780` `BudgetTotalAttempts` + `assemble.pas:58-99,430-494,566-611` `throttle→retry→fallback→hedge` + `BuildProductionChain` 坏名 fail-open + 零配置直通谓词；生产接线 `runtime.cluster.pas:1016-1056` 四钩全进 `FCRetry`；网关 rotate 仅借可重试切下一家语义，无 egress 感知调度；换出口 IP/备用基址执行书面 defer（`gateway.pas:6-9`）。
- 重复 1 真 + 2 待收敛：`RetryWait` 双落点（`shared.tokens.pas:50-52` vs `runtime.retry.pas:76-78,127-129` 同调 `WaitCancelMs`，注释互称单源）；`SamplingJitterMs` vs `LLMBackoffCoreMs` 两套 ±10%（输入/分布不统一，白名单暂留）；`SamplingServerSignal(10s)` vs `LLMClampRetryHintMs(10s)` 双帽分离。
- 遥测无中央模块：`workflow.pas:47,146,614-628` 仅 journal + `server.relay.stats/audit` 仅握手/重连/shed + `tui.settings.pas:162` 开关默认关；`diag-coverage.md:16` OTel 不做 + `scope-rulings.md:64,72` 拒绝 analytics 全量/xai 全栈外发；`circuit|breaker` src 零命中（熔断器完全缺失；限流仅 throttle + retry cap）。
- 门测 225+3（`grep -c T.Test(` 实测；`test_provider.lpr:1556-1570,1633-1903,9610-9620,9643` 网关/verdict/throttle/hedge/预算/headers/QDial/sampling 直测在位；`test_mapper_extend.lpr:121-138` K10 直测在位）。
- 三仓对照结论（只读源码，实现不 uses）：codex trait + 能力上界 + manager 四分离 + deadline 传递 + 200ms 退避 + 换传输尊重 deadline + route 分池 16 + 副凭证保留表 + otel 缓冲 256 + TTFT/cost/api_request；opencode 四轴 Route + 兼容表 + 断点 cap4 + thinking 钳制 + total/header/chunk 三 timer + 双家限流头 + classify/isRetryable 二分 + delivery/recovery 语义 + finish 才挂网关元数据 + 错误信封截 2000；grok 估算 crate bytes4/image765 + RetryDecision 六态 + Strip + 525/526 永不重试 + 熔断双预设 + 401 记 tail + telemetry 目录形状；egress-proxy 为沙箱出口非 LLM 网关（拒绝照抄）。
- 架构根本性判断：双门面 + 出站委托 core + 适配器内拼装 + D18/D22/D28 分层正确，**不改技术路线**，只收敛悬空与单源。

借鉴/拒绝（本章增量视角，引用不搬运）：借 codex 能力上界 + deadline 传递 + 换传输尊重 deadline + 连接复用思想（本章 GW-T1/T4）；借 opencode 四轴正交 + 兼容表 + 三 timer + classify/isRetryable 二分 + delivery/recovery 语义 + finish 才挂元数据 + 信封截断（本章 GW-T1/T4/T5）；借 grok 估算常量 + 整数阈值 + 六态 + Strip 独立档 + 525/526 永不重试 + 熔断双预设形状 + 401 记 tail（本章 GW-T1/T6）。拒绝 bytes/4 作结算、15 次照抄、DoomLoop 重采样整套、600s Hold、Vercel 隐式选 API、NONE 一刀切、WorkspaceRouting allowlist、remote_compaction 厂商嗅探、OTel 全量透传、egress-proxy 当 LLM 网关（理由见附录 GW-A）。

## GW1. 问题—根因—目标总表（全部有 GW0 证据行，每行必有任务与验收）

| ID | 问题（证据） | 根因 | 目标形态 | 任务→验收 |
|----|--------------|------|----------|------------|
| GW-G1 | 装配分类缺两家执行腿：`ClassifyGeminiError/ClassifyGrokError` 生产零调用（GW0），`MapHttpStatusToLLMError:800-850` 无分支；Gemini 形代装（`assemble.pas:247-249` T-P1 未落地） | P6 纯面先行，解码/错误路径未消费；原生线未到 | 判定序书面 `B8→FreeTier→Gemini/Grok→通用` + 解码点消费 Gemini 腿 + Grok 否决腿进重试谓词；执行循环零改 | GW-T1→GW-A1 |
| GW-G2 | 采样估算悬空：`Sampling*` 生产零消费（GW0），策略仅 `default`，估算与 `WeightedTokens(output*4+input)` 口径分裂（`budget.pas:182-189`） | K10 纯面先行，无生产消费者；估算=启发 vs 计费=结算边界未书面 | 采样帽收敛单源 + jitter 域边界书面 + 估算/计费边界书面 + image 口径钉住（行为零变） | GW-T2→GW-A2 |
| GW-G3 | `RetryWait` 双落点真重复（GW0） | 两单元各包一层 `WaitCancelMs`，注释互称单源 | `runtime.retry.RetryWait` 薄转发 `shared.tokens.RetryWait`（单源落 shared），守卫钉住 | GW-T3→GW-A3 |
| GW-G4 | 拨号预算仅常量无形状：无 per-provider 表、无三 timer 语义（GW0） | Q-DIAL 仅单常量先行 | `TDialBudget` 纯记录 + `DialBudgetFor` 纯函数单源（初值全同现行常量，行为零变）+ 三 timer 语义书面 | GW-T4→GW-A4 |
| GW-G5 | fallback 桥缺网关感知：rotate 仅借可重试语义（GW0），无 verdict→调度映射 | 执行层 defer 后无调度器形状 | verdict 感知 hint 透传（`transport_error` 旁挂 `gateway=` 值对象，执行仍沿名单链，行为零变）+ 调度表书面 | GW-T5→GW-A5 |
| GW-G6 | 本地遥测网关缺载体：无计数/直方图/按模型聚合（GW0）；OTel 外发已拒绝不得新建 | journal/stats/开关三碎片，无 provider 本地聚合 | provider 本地 `gateway.stats` 纯计数（verdict×4 + switch/wait/hedge + estimate/actual 偏差，内存営、无外发、无 OTel）+ 经既有 `FCRetry` 事件落轨 | GW-T6→GW-A6 |
| GW-G7 | 熔断器完全缺失（src 零命中） | throttle + cap 覆盖限流，但无连续失败熔断 | 最小连续失败熔断纯面（阈值+冷却+半开单探针，默认关闭 fail-open）+ 与 fallback 联动书面；不抄 grok 双预设全表 | GW-T6→GW-A6（同刀，不另起单元） |
| GW-G8 | 文档口径滞后：M3 双协议 vs responses 已落地；ARCH 无 gateway 节点；vendor-protocols grok 后移 vs R7 薄继承已落地 | 切片收口文档同步遗漏 | CONTRACT/ARCH/mappings/README/ROADMAP 口径同批收敛（只改指针与注记，零语义改） | GW-T7→GW-A7 |
| GW-O1 | 超越机会（三家空白）：估算↔实际闭环 + 预算统一货币 + 熔断×fallback 联动 + 终态挂载 | 三家估算结算分离、预算单位分裂、熔断路由脱节 | 本章只收可落地两项：终态 `message_end` 挂 `gateway+estimate_error`（只读透传，沿 opencode finish 才挂）+ 统一 `Budget{attempts,time}` 双维书面；其余书面后继 | GW-T5/T6→GW-A5/A6 |

## GW2. 整改任务（问题→方案→验收一一对应；每刀含 12 要素）

### GW-T1 网关两家腿接线（GW-G1，P0；`gateway` + `provider` + `coremapping/agentbridge` 读侧）
- 问题：两家纯面悬空。根因：纯面先行无消费。目标形态：`MapHttpStatusToLLMError` 判定序注释 `B8→FreeTier→Gemini/Grok→通用`；Gemini `SAFETY/RECITATION/BLOCKLIST/SPII/MALFORMED` 在 `coremapping` 非流解码点消费（沿 core decode，不立第二正则）；Grok `should_retry=0` 否决进 `LLMStatusIsRetryable` 调用方谓词（状态表不分裂，429 无独立阈值保持）。
- 方案：只加调用点 + 判定序注释；`ClassifyGeminiError/GrokError` 签名零改；Gemini 形代装保持（原生 T-P1 另刀）。
- 范围：`src/code888.provider.gateway.pas`（注释）+ `src/code888.provider.pas`（判定序注释 + Grok 否决 1 分支）+ `src/code888.provider.coremapping.pas`（Gemini 1 分支）+ `tests/provider/test_provider.lpr`（+3：Gemini 解码腿 + Grok 否决腿 + 判定序腿）；不碰传输/泵/装配优先级。
- API/架构调整：无新单元无新 `uses`；registry/bridge 不变（同模块内聚）。
- 前置依赖：无（Wave 1 首刀）。测试与验证：`make test-provider` 绿（225+3 基线 +3）；`grep -n ClassifyGeminiError/ClassifyGrokError src/code888.provider.*.pas` 生产引用 ≥2。
- 性能要求：纯函数零堆分配保持。兼容性/迁移影响：Gemini contentFilter 检出率上升（安全方向）；Grok 否决腿减少无效重试（支出减少）；旧断言若依赖全文需同步（先行 grep `HTTP 5` 断言）。
- 完成标准 GW-A1：+3 腿绿 + 生产引用命中 + CONTRACT Q-T1 行判定序同步 1 行。

### GW-T2 采样帽单源 + 口径冻结（GW-G2，P0；`sampling` + `provider` + docs）
- 问题：双帽分离 + jitter 双数学 + 估算/计费边界未书面。根因：纯面先行。目标形态：`SamplingServerSignal` 薄转发 `LLMClampRetryHintMs`（单源落 provider 快帽 10s；`<0` 透传保持）；`SamplingJitterMs` 头注域边界“采样域独立抖动（throttle/wait 采样），退避指数 shaping 归 `LLMBackoffCoreMs`”（代码零改，白名单保留）；估算/计费边界 CONTRACT 3 行（估算=压缩规划启发 bytes/4 + image 不计；计费=turn 扣减 `WeightedTokens`；二者不互算）。
- 方案：1 薄转发 + 2 注释 + 3 门测（cap 等价 + 哨兵透传 + 估算 image 不计钉住）；数值 preset 仍拒绝臆造（注册表保持扩展点）。
- 范围：`src/code888.provider.sampling.pas` + `docs/provider/CONTRACT.md` §2.5/Q-T1 尾 + `tests/provider/test_mapper_extend.lpr`（+2）；不改退避数学、不改计费公式。
- API/架构调整：无签名改（转发函数同名同参）。前置依赖：无（与 GW-T1 文件不交，可并行）。测试与验证：`make test-provider` + mapper 绿；`grep -n SamplingServerSignal src/code888.provider.sampling.pas` 转发单行。
- 性能要求：纯函数。兼容性/迁移影响：零（cap 同值 10s，行为零变）。
- 完成标准 GW-A2：cap 等价腿绿 + 边界 3 行落字 + `check-duplication` 绿。

### GW-T3 `RetryWait` 单源收敛（GW-G3，P0；`shared.tokens` + `runtime.retry` + 守卫）
- 问题：真重复。根因：各包一层。目标形态：`runtime.retry.RetryWait` 改调 `shared.tokens.RetryWait`（注释“单源落 shared.tokens，直调 core 禁止”）；`shared.tokens` 实现零改。
- 方案：1 转发 + `check-duplication.sh` 加规则（`runtime.retry` 内 `WaitCancelMs` 直调即红，白名单仅 shared）。
- 范围：`src/code888.runtime.retry.pas` 1 函数 + `scripts/check-duplication.sh` 1 规则 + `tests/runtime/test_retry.lpr` 既有腿（零新增，若归属无此文件则落 `test_sched.lpr` 既有腿复用，不新建套件）。
- API/架构调整：无签名改；依赖方向 `runtime→shared`（registry 若禁则改 shared→runtime 反向，本刀落盘时按 registry 裁决单分支，不悬空）。
- 前置依赖：无（与 GW-T1/T2 文件不交，可并行）。测试与验证：`make test-runtime` 相关套件绿 + 守卫绿 + 故意触发红验证（临时复刻即 FAIL，恢复后绿，记 progress）。
- 性能要求：零额外分配（接口薄转发）。兼容性/迁移影响：零。
- 完成标准 GW-A3：转发 1 行 + 规则绿 + 触发红记录。

### GW-T4 拨号预算形状冻结（GW-G4，P0；`transport` + `assemble` + docs）
- 问题：仅常量。根因：单常量先行。目标形态：新增纯记录 `TDialBudget{ConnectTimeoutMs,TimeoutMs,SSETimeoutMs}` + 纯函数 `DialBudgetFor(const AProviderName: string): TDialBudget`（初值全同现行 10000/30000/600000，provider 名仅归一不分档，行为零变）+ `DefaultLLMTransport` 改调单源；三 timer 语义书面（total/header/chunk 对应 `Timeout/Idle/Connect`，total 无默认不引入 infinity）。
- 方案：1 记录 + 1 函数 + 1 改调 + 2 门测（默认址等价 + 未知名回默认）；拒绝 route 分池 16 照搬（单二进制无此规模，书面拒）。
- 范围：`src/code888.provider.transport.pas` + `src/code888.provider.assemble.pas`（改调 1 行）+ `tests/provider/test_provider.lpr`（+2 Q-DIAL 形状腿）；不改 H1 工厂语义。
- API/架构调整：新增 1 纯类型 + 1 纯函数（无 IO）；registry 不变。
- 前置依赖：GW-T2（cap 单源名冻结后引用稳定；文件不交但语义串行，列后序）。测试与验证：`make test-provider` 绿；`grep -n DialBudgetFor src/code888.provider.transport.pas` 命中。
- 性能要求：纯函数 O(1)。兼容性/迁移影响：加性；旧常量保留转发（改词即红谓词保持）。
- 完成标准 GW-A4：+2 腿绿 + 改调 1 行 + CONTRACT §2.5 预算行同步 2 行。

### GW-T5 fallback 网关感知 hint（GW-G5 + GW-O1 前半，P1；`agentbridge` + `assemble` + docs）
- 问题：rotate 无调度维度。根因：执行 defer。目标形态：hint 载体旁挂 `gateway=` 值对象（`transport_error[:ms][;gateway=rotate-egress|wait-retry]`，解析缺席容忍，旧串照读；`BridgeHintMsFromCode/ToCode` 同源扩展，签名零改决议二选一：A 同函数扩展 vs B 新增 `BridgeGatewayFromCode`，本章按 B 立项（旧 hint 语义冻结），A 为回退）；`BuildProductionChain` 注释调度表（rotate→切下一家不冷却整 IP；wait→同 IP honor hint；budget→烧预算；passthrough→透传不切）；终态 `message_end` 透传 `gateway` 值（只读，沿 opencode finish 才挂）。
- 方案：B 新增 1 纯函数 + hint 读写 2 分支 + 调度表注释 + 3 门测（编解码往返 + 缺席容忍 + 调度表谓词）。
- 范围：`src/code888.provider.agentbridge.pas` + `src/code888.provider.assemble.pas`（注释）+ `tests/provider/test_provider.lpr`（+3）；不建出口管理面、不做备用基址自动切换（仍 defer）。
- API/架构调整：新增 1 纯函数；registry 不变。前置依赖：GW-T1（verdict 语义冻结后 hint 值域稳定）。测试与验证：`make test-provider` 绿；旧 hint 串回归绿。
- 性能要求：纯函数。兼容性/迁移影响：加性旁挂；旧链行为零变（执行仍沿名单链）。
- 完成标准 GW-A5：+3 腿绿 + 调度表落字 + mappings §7 复用注记同步 1 行。

### GW-T6 本地遥测 + 最小熔断（GW-G6 + GW-G7 + GW-O1 后半，P1；`gateway` 内聚 + `cluster` 事件）
- 问题：无聚合 + 无熔断。根因：三碎片 + throttle/cap 覆盖限流。目标形态：`gateway.pas` 内新增纯计数 `TGatewayStats{Rotate,Wait,Budget,Passthrough,Switches,Waits,Hedges,EstimateErrSum,EstimateErrN}` + `GatewayStatsRecord/Reset/Snapshot` 纯函数（内存営、有界、无 IO、无 OTel、无外发）；`cluster.pas:1016-1056` 四钩处加记数 4 行（经既有 `FCRetry` 事件落轨，不新增通道）；最小熔断纯面 `GatewayBreakerShouldOpen(AConsecutiveFailures,ACooldownMs): Boolean`（阈值默认关闭 fail-open，半开单探针，形状 frozen，默认不启用）；统一 `Budget{attempts,time}` 双维书面（次数沿 `BudgetTotalAttempts`，时间沿 hedge 30000 + 快 10s/外 30s/总 120s）。
- 方案：1 记录 + 3 纯函数 + 4 记数行 + 3 门测（计数累加 + reset + 熔断谓词）；拒绝 grok 双预设全表/107 文件引擎/百分位（单二进制无此体量，书面拒）；拒绝 OTel/外部上报（裁决已定，红线）。
- 范围：`src/code888.provider.gateway.pas` + `src/code888.runtime.cluster.pas`（4 行）+ `tests/provider/test_provider.lpr`（+3）；不新增单元（内聚守一次一模块）。
- API/架构调整：gateway 内加法（无新 `uses`）；registry 不变。前置依赖：GW-T4/T5（预算/hint 值域冻结）。测试与验证：`make test-provider` + `make test-runtime` 相关套件绿；`grep -n TGatewayStats src/code888.provider.gateway.pas` 命中。
- 性能要求：计数 O(1)，无锁（调用方串行上下文沿现有链）；门测 p99<1ms 量级。兼容性/迁移影响：加性；默认熔断关闭零行为变。
- 完成标准 GW-A6：+3 腿绿 + 记数 4 行 + CONTRACT §2.5 遥测 3 行 + 熔断默认关闭谓词绿。

### GW-T7 文档口径收敛（GW-G8，P1；docs-only，可与 Wave 1 并行）
- 问题：三处滞后。根因：同步遗漏。目标形态：CONTRACT §5 加 grok 薄继承行 + §2.5 判定序/预算/遥测注记；ARCH mermaid 补 gateway 纯面节点（无执行层）；mappings 目录列表补 grok 换址行；vendor-protocols grok 行注记 R7 薄继承已落地（登记纪律）；ROADMAP M3 行“双协议”更新为四形态（含 fake/replay 口径注记）；focused-gate 补 GW 新增腿指针行。
- 方案：只改 6 份文档，每处 1-3 行；不预写实现。
- 范围：`docs/provider/CONTRACT.md` + `ARCHITECTURE.md` + `README.md` + `mappings/opencode-gateway.md` §7 + `docs/plans/vendor-protocols.md` + `docs/plans/ROADMAP.md` §1.3/§8 + `docs/provider/tests/focused-gate.md`；不碰 src/tests/脚本。
- API/架构调整：无。前置依赖：无（可与 Wave 1 并行；终稿以 GW-T1..T6 落定值为准，docs 合入放 Wave 3 末）。测试与验证：`make docs-check` 绿；新人按 focused-gate 指针 2 跳可达。
- 性能要求：无。兼容性/迁移影响：零。
- 完成标准 GW-A7：上列 grep 命中 + docs-check 绿。

### GW-T8 总验收（前置：GW-T1..T7；只读验证 + 同步）
- 问题：全章落地确认。目标形态：GW3 矩阵全绿；ROADMAP §8 补本章流水行；工作区可说明。
- 方案：按 GW4 口令按序执行，任一步红即停。范围：验证 + 同步。API/架构调整：无。顺序：最后。前置：GW-T1..T7 完成标准全达成。
- 测试与验证：本刀即验证。性能要求：bench 全绿（阈值零改）。兼容性/迁移影响：本刀只验证。
- 完成标准：GW4 全绿 + 矩阵无红 + 工作区可说明（改动清单明确或已提交——提交需作者显式授权，本章不代提交；worktree/分支删除等待用户确认）。

## GW3. 实施顺序、依赖与并发优化（按依赖×风险×收益，不简单罗列）

- Wave 1（并行 3 组，文件集不交）：GW-T1（`gateway/provider/coremapping`）‖ GW-T2（`sampling` + mapper 扩展）‖ GW-T3（`runtime.retry/shared` + 守卫）‖ GW-T7 草稿（docs-only）。理由：三产品刀互无依赖且为后序前置；docs 草稿先行，合入放 Wave 3 末。并行度 4（3 产品 + 1 docs），总写并发 ≤2（同仓重型构建只占 1 槽），读多写少。
- Wave 2（串行 1 组）：GW-T4（拨号形状）→ GW-T5（hint 感知）。理由：hint 值域依赖 verdict + 预算形状冻结；同 `test_provider.lpr` 累加门测串行防冲突。
- Wave 3（串行收尾）：GW-T6（遥测/熔断）→ GW-T7 合入（docs 定稿）→ GW-T8 总验收。理由：遥测依赖预算/hint 值域；docs 写实现不预写；门测最后全量收敛。上一层验收落盘后派发下一层。
- 跨波串行；波内并行仅 Wave 1；`test_provider.lpr` 同文件累加串行；core 零改不开 worktree。

## GW4. 覆盖矩阵（问题→任务→验收，无遗漏）

| 问题 | 任务 | 验收 |
|------|------|------|
| GW-G1 | GW-T1 | GW-A1 |
| GW-G2 | GW-T2 | GW-A2 |
| GW-G3 | GW-T3 | GW-A3 |
| GW-G4 | GW-T4 | GW-A4 |
| GW-G5 | GW-T5 | GW-A5 |
| GW-G6/GW-G7 | GW-T6 | GW-A6 |
| GW-G8 | GW-T7 | GW-A7 |
| 全章 | GW-T8 | GW4 全绿 |
| GW-O1 | GW-T5/T6 | GW-A5/A6（终态挂载 + 双维书面；其余后继） |

## GW5. 最终验收流程（严格可执行）
# TUI树分叉跨会话对比与折叠持久化崩溃窗加固 R2 差分整改 Plan（D-series · 2026-10-14 · 现行单源追加章）

> 关系声明（一事一主源）：T-series 章（2026-10-13，7519 行起）仍是本目标实施单源，本章是其 24 小时差分：只收敛今日复核仍 OPEN 项 + 今日新证，不重复已 CLOSED 项，不另起路线。结论先行：T-G9（fork 游标独立）今日已 CLOSED（`session.state.pas:889 ForkSel` 与 `:857 DiffSel` 分离）；T-G12 核心已 CLOSED（`session.nodemodal.pas:729,736` 回退段已改 `UTF8ToLower`，与 S43 同源）；T-G21 已 CLOSED（`session/CONTRACT.md §6.3` 书面分歧已落字）。其余 T-G1..G8/G10/G11/G13..G20/G22 今日复核仍 OPEN（证据见 D0），本章逐项给任务，无遗漏。主模块恒为 `tui`（一次一模块；T-T7 愈合分支若选愈合另立 session 刀，不在本章动 `session.core`）。底层只 `nextpas.core.*` facade，禁 RTL 直用；关键设计借鉴/拒绝写清，实现不 `uses` 对照仓；本轮 core 零改动不开 worktree。

## D0. 基线事实（2026-10-14 五路并发 + 主代理直读复核，不猜；不确定标 `[未验证]`）

- 真源：`src/code888.version.pas:261 CODE888_TUI_MODAL_ACT_COUNT=10`（`copy0/export1/search2/fold3/breakpoint4/close5/fork6/xdiff7/locate8/diff9`）；`docs/tui/CONTRACT.md:663,1090` 仍写 9 项旧序（`copy0..fork5/xdiff6/locate7/diff8`，缺 `breakpoint@4`）为漂移；`docs/tui/TREE.md:129-130` fork/xdiff 已落地与 `:147`“分叉 UI 未来”残留矛盾；`docs/tui/MODAL.md` 全文零 `fork|xdiff|bp`（spec 滞后）；`docs/tui/test-gap-matrix.md` 零 `fork|xdiff|foldpersist|crash` 行；`docs/tui/tests/focused-gate.md` 零 `TC-FORK|TC-XDIFF|TC-FOLD-CRASH`。
- 折叠双轨：`src/code888.tui.foldpersist.pas:43-69,72-178`（`v` 只写不分支；`1MiB/512` 静默；拒绝三腿叶常量 P2-156 保持）；`src/code888.tui.runtimeport.cells.pas:659-773`（`WriteAtomic` + fail-soft，仅吞 `ECore/ENextPasError`）；`src/code888.tui.loop.services.pas:98,104,617-646`（`FBoundId` 只 `Restore` 更新，`Sync` 不校验；指纹 diff 保持）；`src/code888.tui.loop.pas:436,585`（`RestoreTreeFold` 首帧一次 + `efTreeFoldSave` 事件写；S45b 无 tick 兜底）。`TFoldWarn/CrossLastError` 全仓零命中（今日 `grep` 实证，仍未实现）。
- fork/cross：`src/code888.tui.session.nodemodal.pas:1082-1120`（`RebuildCrossDiff`：`LeftTools=工具总数/RightTools=0` 口径挪用实证）；`:1143-1216`（`ForkRun` 空槽检查在 `ForkSessionEx` 之后，落盘副作用实证）；`:1223-1235`（`CrossDiffRows` 手拼 `=/−/+ +文本`，未走 `DiffRowText` 的 `▸/✗/tok` 后缀；`view.modal.pas:160` 会话内走 `SessionExportDiffRowTexts`，双轨实证）；`:1642-1807`（`FForkCands` 真源 + `FCache` 镜像手工同步，双真源实证）。`1e6` 实存 4 处（`tui.tree.pas:583,776` + `session.export.pas:845` + `:111` 注释，今日 `grep` 实证，未互链）。左树 `Backspace`（`session.tree.pas:459 tsoBackspace` 分支体）与 `Summary LLimit<5` 兜底今日只见符号未逐行复核，标 `[未验证]`  carry，不预断。
- 三仓（2026-10-13 取证 + 今日复用，实现不 `uses`）：codex 引用型 fork（`history_base + forked_from_ordinal_exclusive + load_for_fork` 截断语义）+ 定额分帧搜索 + panic 先复位；opencode 复制型 fork（`parent_id/children + fork #N + settled-only + tmp+rename`）+ turn snapshot diff；grok 崩溃三件套（预计算恢复序列 + 启动先查后装 + 0600/留5）+ FTS 可重建缓存 + flock 注册表。借鉴/拒绝见 D1 末表；架构判断：单机引擎 + 会话 `ui.json` + 工作区 `fold.json` + 物理复制 fork + 同步 diff 分层正确，本轮不改技术路线。

## D1. 问题—根因—目标总表（全部有 D0 证据；CLOSED 三项注明不派任务）

| ID | 问题（证据） | 根因 | 目标形态 | 任务→验收 |
|----|--------------|------|----------|------------|
| D-G1 | 崩溃窗丢折叠：`Sync` 仅 tick 指纹泵 + `efQuit`，kill-9 丢变更；`TFoldWarn` 缺（D0） | diff-sync 取舍未收窄 | 退出 teardown 同步刷盘 + 残余窗书面冻结 + WARN 内存计数 | D-T1→A-D1 |
| D-G2 | 换绑竞态：`Sync` 不校验 `FBoundId`（`loop.services.pas:634-646`），顺序靠调用方 | 守卫缺 | `Sync` 加 bound 守卫，旧会话拒写由代码保证 | D-T1→A-D1 |
| D-G3 | 双实例覆写：同桶全量替换无合并（`cells.pas` 直接 `WriteAtomic`） | 无锁无合并 | 权威覆盖（内存态唯一真源，落盘全量替换；禁跨桶；删键靠覆盖生效；残余 TOCTOU 冻结） | D-T1→A-D1 |
| D-G4 | `v!=1` 静默误读（`foldpersist.pas` 读侧无分支） | 版本仅判据 | `v!=1` 显式拒 + 空恢复 + WARN | D-T2→A-D2 |
| D-G5 | 超帽/坏文件静默（`1MiB/512` 无提示） | fail-soft 只静默 | WARN 四键计数（只记不弹，doctor 后刀展示） | D-T2→A-D2 |
| D-G6 | 异常收窄未书面：折叠 IO 仅捕 `ECore/ENextPasError`，`Exception` 穿透是否故意未定 | 收窄未裁决 | 与 `WorkspaceRefresh` 全捕同形，或书面声明故意收窄（复核定，不悬空） | D-T2→A-D2 |
| D-G7 | S45b 无 tick 兜底：事件直写，丢事件即丢折叠 | 双机制未二选一 | turn 边界低频兜底（复用指纹，零常态开销） | D-T2→A-D2 |
| D-G8 | `ForkRun` 空槽副作用：先 `ForkSessionEx` 落盘后验槽长（`nodemodal.pas:1143-1216`） | 落盘与返值耦合 | 先验槽长再落盘；CONTRACT §26 修订 | D-T3→A-D3 |
| D-G9 | CLOSED：`ForkSel` 已独立（`state.pas:889` vs `857`），不派任务 | — | 保持 | — |
| D-G10 | `CrossStats` 口径挪用：`LeftTools`=总数/`RightTools`=0（`nodemodal.pas:1106-1107`） | 文本面借统计字段 | 口径冻结注记 + 单向转换归 D-T7 | D-T3→A-D3 |
| D-G11 | 左树 `Backspace` 字节删嫌疑（`session.tree.pas:459`，体 `[未验证]`） | 待复核 | 复核后 UTF-8 安全删除 + CJK 红例（若已安全则转冻结注记） | D-T4→A-D4 |
| D-G12 | 剩余：左树 `TreeFilter` 规格句缺（核心回退段已统一 `UTF8ToLower`，CLOSED；左树句未立） | 只改代码未立规格 | 补左树过滤规格句（ß/非法 UTF-8/CJK 与 S43 同判据） | D-T4→A-D4 |
| D-G13 | `Summary LLimit<5` 兜底保宽嫌疑（体 `[未验证]` carry） | 待复核 | 恒保宽 + 宽 1..4 腿（若已保宽则转注记） | D-T4→A-D4 |
| D-G14 | `FormatTokensCompact` 薄包装迁移半截（`[未验证]` carry） | 待复核 | 调新单源完成或冻结注记，不悬空 | D-T4→A-D4 |
| D-G15 | 入口寄生：xdiff 无左树直接 A×B 入口（`picker.pas` 仅单会话） | 寄生模态 | 左树加对比入口键（只读，不新增焦点环；模态 xdiff 保持） | D-T5→A-D5 |
| D-G16 | 行文双轨：`CrossDiffRows` 手拼 vs `DiffRowText(s)` 全形（D0 双轨实证） | 文本简化 | 复用 `DiffRowText(s)` 形（无 tok 省后缀零伪造）+ 粒度注记 | D-T5→A-D5 |
| D-G17 | 选择器简陋 + 无探针：无过滤/Brief 复用/`CrossLastError` 缺 | 自建候选 | Brief 三字段投影 + 过滤框 + `CrossLastError` | D-T5→A-D5 |
| D-G18 | 阈值未互链：`1e6` 四处各一 + 2000 窗截断声明散 | 域不同各一 | 四处互链注释 + 截断注记 + 同步保持（不建线程） | D-T5→A-D5 |
| D-G19 | 文档三漂移（D0 实证：CONTRACT 9≠10 / MODAL 零 fork / TREE 残留未来行） | 只增不改旧节 | CONTRACT 9→10 + MODAL 补三段 + TREE 删残留 + S41 独立节 + 双轨对照表 | D-T6→A-D6 |
| D-G20 | 门测四缺（D0 实证：无 TC 号 / gap 无行 / PTY 未断言 result / 值域脱节） | gate 欠账 | TC-FORK/XDIFF/FOLD-CRASH + gap 四行 + PTY 统计行 + 值域同步 | D-T6→A-D6 |
| D-G21 | CLOSED：torn-tail 书面分歧已落字，不派任务 | — | 保持 | — |
| D-G22 | LCS 四胞胎重复 + 统计/行文/`FindParent`/归一双轨（D0 实证） | 各一实现 | 只抽叶（阈值+前后缀+单向转换+适配器+归一管道），DP 核保持各一互链 | D-T7→A-D7 |
| D-O1 | 超越：持久化折叠首个（三家空白）+ fork 双向视图 + 崩溃→活跃表闭环 + FTS 并排（后继编号 D-O1a/b/c，随 hub） | 三家空白 | 本轮 D-T1/D-T5/D-T6 即部分超；真 FTS/引用型/真 handler 不冒进 | D-T1/T5/T6 |

借鉴/拒绝（增量视角）：借 codex 截断语义（不改物理复制，记后继 D-O1a）+ 定额分帧思想（同步保持 + 互链收敛，不建线程）+ panic 先复位（teardown 刷盘 + Guard 不动即同形）；借 opencode 最小树契约形（`IsFork/ForkDepth/⑂` 保持）+ `fork #N`（保持）+ `tmp+rename`（已同形）+ 空候选诚实（保持）；借 grok 信号安全三则（恢复序列 + WARN 计数收敛）+ 可重建思想（截断注记收敛，真 FTS 随 hub D-O1c）+ flock 思想（合并收敛，真 flock 随 hub）。拒绝整套异语言 API 照搬 + `sigaction/rusqlite` 直抄（走 `nextpas.core` facade）+ 全量深拷贝最优论 + LIKE 当搜索 + 瞬态折叠当持久（反面参照）。

## D2. 整改任务（问题→方案→验收；每刀 12 要素）

### D-T1 崩溃窗加固（D-G1/G2/G3，P0，tui）
- 问题/根因/目标：见 D1（退出必不丢 + bound 守卫 + 权威覆盖 + WARN）。
- 落地修订（2026-10-14 as-built，事实为准）：T-series 章内“读-合并-写/删键并集”为历史预裁决，已被本章权威覆盖取代（内存态唯一真源，落盘全量替换，删键靠覆盖生效；双实例末写胜出）。历史章节原文保留，语义以本章为准。
- 补刀修订（2026-10-14 终审）：`Save` 系返回落盘成败（`IFoldPort/ITreeFoldPort` 加 Boolean），`Sync/SyncTree` 失败不推进指纹下拍重试；`efQuit` 刷盘加 fail-soft（与 Destroy 同形）+ 双刷 S45b；`SyncTree` 补 bound 守卫；`TFoldWarn` 加 `IoFail`（IO 失败与内容拒因分离计数）。
- 涉及范围：上列 3 文件 + TREE 注记；不碰 core（`WriteAtomic` 语义 `[未验证]` 只记候选）；不改协议。
- API/架构调整：无新公开 API；registry/bridge 不变。
- 实现顺序/前置依赖：首波（P0 无前置，可与 D-T3 并行，文件集不交）。
- 测试与验证：`test_loop` 顺序断言（换绑旧会话拒写）+ `test_foldpersist` 合并腿 + 退出双保险腿；既有 18 用例绿。
- 性能要求：指纹 diff 保持（无变更零写）；合并 n≤512 的 O(n²)可忽略；S45b 仍事件驱动（兜底归 D-T2）。
- 兼容性/迁移影响：加性守卫；旧文件照读；双实例覆写变合并（变好，书面声明）。
- 完成标准 A-D1：三腿绿 + TREE 残余窗声明 + WARN 可查。

### D-T2 版本/可观测/异常/泵（D-G4/G5/G6/G7，P0，tui）
- 问题/根因/目标：见 D1（`v!=1` 拒 + WARN 四键 + 全捕或声明 + turn 兜底 + 空桶腿）。
- 整改方案：`src/code888.tui.foldpersist.pas`（`v` 分支 + 叶常量复用 P2-156 形）+ `src/code888.tui.runtimeport.cells.pas`（异常收敛 + WARN + 兜底入口 + 空桶守卫）+ `src/code888.tui.loop.services.pas`（turn 边界泵缝一行）+ `tests/tui/test_foldpersist.lpr` 四腿 + TC-FOLD-CRASH（见 D-T6）。
- 涉及范围：上列 3 文件 + 门测；不改桶路径；`1MiB` 仍标新增约束。
- API/架构调整：无；WARN 只记不弹（`TFoldWarn` 四键，doctor 后刀展示）。
- 实现顺序/前置依赖：紧随 D-T1 同文件串行合批。
- 测试与验证：`v=2` + 超帽 + 坏文件 + 空 home/key + 异常注入 + 兜底自愈腿绿；`make test-tui` 绿。
- 性能要求：解析前字节帽保持；兜底仅 turn 边界。
- 兼容性/迁移影响：`v=1` 照读；`v>1` 误读变拒（变好，声明）。
- 完成标准 A-D2：五腿绿 + 双帽一致注释 + docs-check 绿。

### D-T3 fork 契约硬化（D-G8/G10，P1，tui 只读；D-G9/D-G21 CLOSED 不动）
- 问题/根因/目标：见 D1（先验槽 + 口径冻结注记；转换归 D-T7）。
- 整改方案：`src/code888.tui.session.nodemodal.pas`（`ForkRun` 槽长先验 + cross 口径注记）+ `src/code888.tui.session.tree.pas`（`ApplyMouse` 注记行）+ `tests/tui/test_session.lpr` 三腿 + CONTRACT §26 修订（见 D-T6）。
- 涉及范围：上列 2 文件 + 门测 + 注记行；不动 `session.core` 写侧。
- API/架构调整：无签名改（语义收紧，需 CONTRACT 修订）。
- 实现顺序/前置依赖：无（可与 D-T1 并行，文件集不交）。
- 测试与验证：空槽不落盘 + 切 picker 复位 + 口径钉住腿绿；`TestFFork*` 仍绿。
- 性能要求：无（纯语义）。
- 兼容性/迁移影响：空槽“落盘但 False”变“不落盘 False”（变好，声明）。
- 完成标准 A-D3：三腿绿 + §26 修订 + 无落盘副作用。

### D-T4 纯面收敛（D-G11/G12-剩余/G13/G14，P1，tui 纯面；G12 核心已绿）
- 问题/根因/目标：见 D1（复核定分支：已安全则冻结注记，未安全则修复；左树规格句必补）。
- 整改方案：`src/code888.tui.session.tree.pas`（`Backspace` 复核 + UTF-8 安全）+ `src/code888.tui.tree.pas`（`Summary` 保宽 + `FormatTokensCompact` 完成或冻结）+ 左树 `TreeFilter` 规格句 + `tests/tui/test_sessiontree.lpr + test_tree.lpr + test_session.lpr`（CJK/ß/非法 UTF-8/宽 1..4/等值腿）。
- 涉及范围：上列 3 文件纯面；不改渲染链；core `text.unicode` 既有边。
- API/架构调整：无。
- 实现顺序/前置依赖：无（Wave 0 可与 D-T6 草稿并行）。
- 测试与验证：四腿绿；`grep -n "LowerCase" src/code888.tui.session.nodemodal.pas` 搜索路径零残留（豁免行号记录）。
- 性能要求：ASCII 快速路径等价；`Summary` 热路径行为等值。
- 兼容性/迁移影响：CJK/ß 变准（变好）；窄宽超宽变保宽。
- 完成标准 A-D4：四腿绿 + grep 记录 + 规格句 + docs-check 绿。

### D-T5 跨会话可用性（D-G15/G16/G17/G18，P1，tui；拆 a/b 串行）
- 问题/根因/目标：见 D1（a 口径行文探针互链；b 入口过滤；同步保持，不建线程）。
- 整改方案：D-T5a：`src/code888.tui.session.nodemodal.pas`（`CrossLastError` + 行文复用 + Brief 投影 + 阈值互链）+ `src/code888.tui.session.view.modal.pas`（result 行文）；D-T5b：`src/code888.tui.sessiontree.pas + src/code888.tui.session.tree.pas`（左树对比入口键）+ 过滤框 + `tests/tui/test_session.lpr` 四腿 + `tests/tui/pty/cross-diff-open.yaml` 统计行（D-T5 先写，D-T6 只复核）。
- 涉及范围：上列 4 文件 + 门测 + 1 yaml；不改 `session.export` LCS 核；`RECENT_MAX` 符号复核不预设数字。
- API/架构调整：加 `CrossLastError` 只读 1 个；`CrossJumpToSel` 保持关模态（不可定位声明，不硬做跨会话滚动）。
- 实现顺序/前置依赖：待 D-T3 口径 + D-T4 判据；a 先 b 后；紧随 D-T3 同文件串行。
- 测试与验证：四腿绿 + `TestFCrossDiff*` 仍绿 + PTY 双 yaml 绿。
- 性能要求：同步保持；`1e6` 四处互链；2000 窗截断书面。
- 兼容性/迁移影响：加性入口 + 探针；旧 xdiff 不动；行文变全形（变好）。
- 完成标准 A-D5：四腿绿 + PTY 绿 + `RECENT_MAX` 符号记录 + UDS 本地注记。

### D-T6 文档门测收敛（D-G19/G20，P0，docs-only + gate；先 grep 定分支）
- 问题/根因/目标：见 D1（CONTRACT 10 + MODAL 三段 + TREE 清理 + S41 独立节 + 双轨表 + TC 号 + gap 四行 + PTY 复核 + 值域同步）。
- 整改方案：改 6 份文档（CONTRACT/TREE/SESSION-TREE/focused-gate/test-gap-matrix/U3-U6-resilience）+ 2 yaml 复核；TC 分配：TC-FORK-001 倒序/空诚实、002 空槽不落盘、003 失败留 picker；TC-XDIFF-001 12 帽剔除、002 自比全零、003 缺席空结果；TC-FOLD-CRASH-001 换绑拒写、002 收缩删键（子集覆盖，已删键不复活）、003 `v=2` 拒、004 兜底自愈；若测试值域仍钉 9 则扩为 docs+断言同步，不硬称 docs-only。
- 涉及范围：上列文档 + yaml；不碰 `src/`；不碰脚本（守卫归 D-T7）；与 P3-bptui 同改 CONTRACT 处串行 rebase。
- API/架构调整：无；分层不变（ROADMAP §8 / CONTRACT 单源 / gate 指针-only）。
- 实现顺序/前置依赖：D-T1..T5 注记稳定后合入；Wave 0 只出草稿。
- 测试与验证：`make docs-check` 绿；`grep -n "kModalActCount=9\|分叉 UI 未来" docs/tui/CONTRACT.md docs/tui/TREE.md` 零残留；`grep -n "TC-FORK\|TC-XDIFF\|TC-FOLD-CRASH" docs/tui/tests/focused-gate.md` 命中；新人 2 跳可达记录。
- 性能要求：无。兼容性：零（若扩断言则声明）。
- 完成标准 A-D6：三 grep 绿 + docs-check 绿 + gap 四行 + 1000 后复核 + U3-U6 同步行。D-T6分支结论：docs-only可行（实现已10，测试已10/9/8），无需扩断言。

### D-T7 复用裁决（D-G22，P2，tui 纯面 + 书面；转换归本刀，注记归 D-T3；抽取归本刀，互链归 D-T5）
- 问题/根因/目标：见 D1（只抽叶 ≤4 个无 IO 无锁；DP 核保持各一互链；`session.core` 不动）。
- 整改方案：书面冻结 1 行 + 叶抽取（阈值常量 + 前后缀 + 单向转换 + `FindParent` 适配器 + 归一管道）+ `scripts/check-duplication.sh` 互链规则（文件 + 正则 `1e6|1000000` + 触发示例）+ 门测钉住。
- 落地修订（2026-10-14 as-built，事实为准，Plan 先修订再执行）：① `FindParent` 适配器已抽取（`sessiontree.pas` sources 版委托 map 版 `TreeForkDepthOf` 单步行实现，双嵌套只留一处；行为等值，`test_sessiontree` 46 绿）；② 前后缀剥离三处改冻结（域不同：`TuiDiffSubtree` 元素域=rkTool 节点、`TuiDiffSessionsText`/`SessionDiffStrings` 输出域分别为 `TuiDiffItem`/`TSessionCompareItems`，硬抽需泛型回调，性价比为负，冻结注记各一处）；③ sco→do 单向转换改冻结（单调用点故意内联，抽出增 API 无复用，冻结注记一处）；④ 归一管道已单源无需抽（`TuiFoldSetNormalize` 读写共用）；⑤ 阈值常量单源已锁（`CODE888_DIFF_DEGRADE_PROD` + 四处互链注释 + 规则 18 扩展 `1e6` 字面否决 + version 定义计数口径 + `TestDDegradeThresholdPin` 门测钉住）。
- 涉及范围：`src/code888.tui.tree.pas + src/code888.tui.sessiontree.pas + src/code888.tui.foldpersist.pas + src/code888.tui.session.fold.pas` 叶段 + `src/code888.session.export.pas` 转换段 + 脚本 1 规则。
- API/架构调整：加叶 ≤4 个；registry/bridge 不变。
- 实现顺序/前置依赖：待 D-T5 互链对象冻结。
- 测试与验证：叶绿 + 改阈值一处即红（恢复绿，记录 progress）；`check-duplication` + `make test-tui` 绿。
- 性能要求：叶 O(n)；DP `O(nm)` + 降级不变；不新建 bench。
- 兼容性/迁移影响：行为等值；冻结零变。
- 完成标准 A-D7：冻结无悬空 + 叶绿 + 触发红记录。

## D3. 实施顺序、依赖与并发优化（按依赖×风险×收益；写并发 ≤2；重型构建只占 1 槽）

- 文件集冲突：`loop.services.pas` D-T1∩D-T2 串行；`cells.pas` D-T1∩D-T2 串行；`nodemodal.pas` D-T3∩D-T5 串行（禁三并行，D-T4 纯面段同文件亦串行）；`session.tree.pas` D-T4∩D-T5 串行；`tree.pas` D-T4∩D-T7 跨波；`test_session.lpr` D-T3+T4+T5 串行落盘；`test_loop/test_foldpersist` D-T1+T2 串行。
- Wave 0（P0，并行 2）：D-T6 草稿（动作序 10 + 双轨表，只读不合入）∥ D-T4（纯面 + 规格句）。仅 `docs-check` + grep，不占重型槽。
- Wave 1（P0，并行 2，文件不交）：D-T1（loop/cells 崩溃窗）∥ D-T3（nodemodal 契约 + §26 修订行）。
- Wave 2（并行 2）：D-T2（紧随 D-T1 同文件串行）∥ D-T5a→b（紧随 D-T3 同文件串行；a 先 b 后）。
- Wave 3（并行 2，P0 先合）：D-T6 合入（待注记稳定先合）∥ D-T7（rebase 后追加）。`make test-tui/test-session/check-duplication/docs-check` 全程 1 槽后台跑；`load>核数` 只做 docs-only。
- 风险序：崩溃窗 D-T1/T2 最先 → 契约 D-T3 → 纯面 D-T4（可并行）→ 可用性 D-T5 → 文档门测 D-T6 → 复用 D-T7 最后。主仓直写需确认；core 零改不开 worktree；分支删除等用户确认。

## D4. 覆盖矩阵（问题→任务→验收，无遗漏；CLOSED 注明）

| 问题 | 任务 | 验收 |
|------|------|------|
| D-G1/G2/G3 | D-T1 | A-D1 |
| D-G4/G5/G6/G7 | D-T2 | A-D2 |
| D-G8/G10 | D-T3 | A-D3（D-G9 CLOSED 保持） |
| D-G11/G12-剩余/G13/G14 | D-T4 | A-D4（G12 核心已绿） |
| D-G15/G16/G17/G18 | D-T5 | A-D5 |
| D-G19/G20 | D-T6 | A-D6 |
| D-G22 | D-T7 | A-D7（D-G21 CLOSED 保持） |
| D-O1 | D-T1/T5/T6 | 部分超即验收；D-O1a/b/c 后继 |

## D5. 最终验收流程（严格可执行；静态 1/0/0，测试三数，红即停）

```sh
git status --porcelain && git log --oneline -5 && git worktree list
grep -E '^(rev|date)=' NEXTPAS_CORE.pin
make check-modules
make check-duplication
make docs-check
make test-provider
make test-runtime
git status --short && git worktree list
```

- 通过条件：每步贴命令 + 通过/失败/跳过三数；`test-provider` 基线 225+3 + 本章 +11（T1 +3/T4 +2/T5 +3/T6 +3）全绿且 `grep -c 'T.Test(' tests/provider/test_provider.lpr` 与 CONTRACT 回写一致；`test_mapper_extend` 3+2 全绿；任一步红即停并回写 GW1 对应行。
- 缺席态预期（无真 hub / 无 FTS 门面 / 无第二 provider / 无 kill-9）：上列全绿即验收码；公网探针不进 CI（`probes/` 手工，不计门测）。
- 在场态（任一重入到位）：对应 gated 跑满；无真网则在场项记 Skip 并写明缺 peer，不虚构绿。
- 全量收尾（收尾环节一次，需 FULL=1）：`make FULL=1 test`（聚合绿）+ `make bench-check`（阈值零改，结果落盘后进程即退出）。
- 回滚与卫生：一次性草稿放 `/tmp`；探针放 `probes/`、单测放 `tests/`、基准放 `benchmarks/`；提交前 `git status` 清单明确；重要变更作者自行 `git commit feat(provider): …`；分支删除等待用户确认，不自行 `git worktree remove`。
- 文档同步：实现落 `provider`（+ `runtime.retry/shared/cluster` dwelling 行），CONTRACT + focused-gate + ARCH/mappings/ROADMAP/vendor-protocols 同批绿（本章 GW-T7 收敛）。

## GW6. 三轮审查记录（落盘前已执行，受影响部分已修复；最终只留终版） + 并发优化

- 完整性审查：GW-G1..GW-G8 + GW-O1 共 9 项逐行对 GW-T1..T8（T1 覆 G1、T2 覆 G2、T3 覆 G3、T4 覆 G4、T5 覆 G5 + O1 前半、T6 覆 G6 + G7 + O1 后半、T7 覆 G8、T8 覆全章）。初稿遗漏已修复：① `SamplingEffectiveOptions` 生产零消费无归属（现归 T2 扩展点冻结 + 守卫）；② `BridgeHintMs` 旧串兼容无归属（现归 T5 缺席容忍腿）；③ 熔断默认开关无归属（现归 T6 默认关闭谓词）；④ bench 占位无归属（现归 GW5 收尾阈值零改，不另起 bench）；⑤ core 反哺流程无归属（现归纪律行 core 零改）。
- 一致性审查：T1 解码点消费与 R3c/d/e 出站委托 core 纪律一致（只加解码分支，不手写装配）；T2 转发与层级帽 `inner≤outer≤total` 一致（同值 10s，行为零变）；T3 转发方向与依赖朝内一致（落盘时按 registry 裁决单分支）；T4 初值全同现行常量与行为冻结一致；T5 B 分支与旧 hint 冻结一致（A 为回退）；T6 无 OTel/无外发与 scope 裁决一致；T7 docs-only 与一次一模块一致。无过度设计（route 分池 16/双预设全表/107 文件引擎/百分位/75+ 目录/cost 表/跨厂商自动 fallback/出口管理面书面拒，不建任务）。
- 可执行性审查：每任务修改对象到文件/函数级；验证命令均为现存目标（`check-modules/check-duplication/docs-check/test-provider/test-runtime` 已验证存在）；完成标准均为可断言谓词（+腿绿 + grep 命中 + docs-check 绿）；无无法验收项（core 缺面只登记不开工，公网探针不进门测）。
- 并发优化：Wave 1 四并行（3 产品 + 1 docs 草稿，文件集不交）；Wave 2 串行（预算→hint，同测文件）；Wave 3 串行收尾（遥测→docs 定稿→验收）。总写并发 ≤2，同仓重型构建 1 槽，读多写少。主仓直写需确认；本章 core 零改不开 worktree。

## 附录 GW-A 三仓锚点（引用不搬运）

- codex：`model-provider/src/provider.rs:109-320,337-359`（trait + 工厂）+ `capabilities.rs:12-52`（上界）+ `models-manager/src/manager.rs:38-112,186-260`（四分离）+ `http-client/src/retry_after.rs:11-49`（deadline）+ `async-utils/src/backoff.rs:1-18`（200ms）+ `core/src/responses_retry.rs:1-173`（换传输尊重 deadline）+ `model-provider/src/workspace_routing.rs:12-103`（origin-only）+ `http-client/src/route_aware_client_pool.rs:42-61`（分池 16）+ `model-provider-info/src/gateway_oauth.rs:14-28`（副凭证保留表）+ `otel/src/metrics/buffered.rs:14-16`（缓冲 256）+ `otel/src/events/session_telemetry.rs:84-119`（TTFT/cost/api_request）。
- opencode：`packages/ai/src/provider.ts:8-35` + `route/client.ts:510-552` + `protocol.ts:1-50` + `schema/options.ts:187-240`（四轴 + 兼容表）+ `cache-policy.ts:14-65`（cap4）+ `protocols/shared.ts:120-125`（thinking 钳制）+ `route/transport/http.ts:100-142`（三 timer）+ `route/executor.ts:23-77`（双家限流头）+ `provider-error.ts:63-310`（classify/isRetryable）+ `schema/errors.ts:103-122`（delivery/recovery）+ `protocols/utils/gateway-protocol.ts:42-90`（finish 才挂）+ `schema/errors.ts:8-20`（信封截 2000）。
- grok-build：`crates/codegen/xai-grok-sampler/src/config.rs:35-170` + `crates/codegen/xai-token-estimation/src/lib.rs:10-99`（bytes4/image765）+ `crates/codegen/xai-grok-sampler/src/retry.rs:5-69,72-162`（15/2 + 六态 + Strip）+ `crates/common/xai-circuit-breaker/src/lib.rs:1-33,config.rs:34-60`（双预设）+ `crates/codegen/xai-grok-auth/src/retry_middleware.rs:1-99`（记 tail）+ `crates/codegen/xai-grok-telemetry/src/lib.rs:1-44`（目录形状）；`xai-grok-egress-proxy` 为沙箱出口非 LLM 网关（拒绝照抄）。
- 本仓冻结：`docs/provider/CONTRACT.md §2.5/§4/Q-T1` + `docs/provider/ARCHITECTURE.md` + `docs/reference-codebases.md` 三仓行。

## 附录 GW-B 不确定项（明确标记，非事实）

- `SamplingEffectiveOptions/NewSamplingPolicy` 是否后继有数值 preset 消费者 `[未验证]`，本章按扩展点冻结 + 守卫处理，不预设策略名。
- `server.relay.stats` 是否拟兼 LLM 网关遥测载体 `[未验证]`，本章按不兼处理（provider 本地聚合，不跨域）。
- `NEXTPAS_CORE WriteAtomic` 与 FTS 语义 `[未验证]`，本章不依赖。
- 全量 `make test` 与 bench 本章 `[未重跑]`（重型构建按槽位纪律延后，证据以收尾环节为准）。
# 目标8 Core传输与执行上限反哺整改 Plan（X8-series · 2026-10-14 · 现行单源）

> 关系声明（一事一主源）：本章为目标8 `QUIC门面 + 进程内存帽 + MCP Streamable通道` 的**执行单源**。前任 Q 章（2026-10-07 quic）、V 章（2026-10-08 quic转验收）、B 章（M14-L4双边对标）、R 章（L5 hub深化）、F 章（isReplay打磨）、D 章（D37接线）、T 章（TUI树）保持不动为历史证据；本章只新增 X8-G/X8-T，不与之竞争“实施单源”。bridge §4.2（QUIC重入规格）、§6.11（T8连接复用B分支）、§6.10（EQ/GQ队列）仍为跨仓指针，本章不复制语义，只引用。
> 主模块序：`server`（传输/Streamable）→ `runtime/tools`（内存帽）→ `provider`（出站装配），一次一模块；core 改动按 AGENTS.md #7 先开 worktree，本章落盘轮零 core 改动不开 worktree。
> 纪律：底层只 `nextpas.core.*` facade，禁 RTL 直用；关键设计写借鉴/拒绝/理由，实现不 `uses` 对照仓；core 跟随最新 main（**pin 门 2026-10-16 退役**，记录见 `NEXTPAS_CORE.rev`，口径见 bridge §2.4；本章 2026-10-14 落盘时口径为 pin `rev=d50572fc532e69cdb4b345598c7160947d4eff14 date=2026-10-13`）。

## X8-0. 基线事实（2026-10-14 只读证据，不猜）

- core 与构建：`NEXTPAS_CORE.rev` 记录「最近一次全量验证通过的 core rev/date」（非锁；2026-10-16 口径切换前为 `NEXTPAS_CORE.pin`，2026-10-14 快照值 `d50572fc…/2026-10-13`）；`Makefile:43` `NEXTPAS_CORE ?=` 双布局缺省（sibling → `$HOME/projects/nextPas/core`）经 `-Fu$(CORE_SRC)` 消费；core 公共 `nextpas.core.http.pas:639-651` 仅 `UpgradeWebSocket/ConnectWebSocket/StartSSE/NewHttpServer/NewHttpClient`，零 `quic/h3/UdpDial/WebTransport` 符号（grep 零命中）。
- core 零件冻结：`nextpas.core.net.quic.*` 19 单元为协议栈零件（`net.quic.conn.pas:1-36` 头注“0-RTT/Key Update/迁移/VN 后续不做”）；`http.impl.h3.pas:1-14` + `http.impl.h3.client.pas:1-19` 头注冻结为 TCP 回环 framing（`not QUIC-UDP`）。bridge §4.2:240-241 只读结论“门面未到达”成立。
- 出站面：`provider.assemble.pas:132,160-167` 唯一例外 `http.impl.h1.client` 经 `NewH1ClientTransport(Timeout=30000)` 装配；`provider.http.pas:27-42` `THttpLLMTransport` 仅 uses `http.base/intf/headers/message`；`provider.transport.pas:53-95` `RoundTrip/OpenSSE/ISSEErrorAware/ISSERetryHint/ISSECancel` 缝。LLM 出站走 H1，QUIC 零消费。
- relay 参照冻结：`server.relay.dial.pas:1-16,163` 只经 `ConnectWebSocket`（P0-2 起留仓参照，daemon 不拨号）；`server.relay.link.pas:1-49,77-89,757-989` 单线程半双工 + 存续期唯一看守，`Transport` 仅统计键（`:82`），拨号恒 WSS（`:814`）；`config.pas:322,331` + `link.pas:233-238` `HubTransportEffective` 单源，`quic` 键零值可读可记零拨号。禁令门 `scripts/check-modules.sh:302-312`（`impl/ext` 一律禁，`h1.client` 仅 provider）有效。
- 门测：`tests/server/test_http.lpr:625 TestRelayTransportGate / :2581 TestRelayQuicBaselineFrozen / :2613 TestRelayQuicEffectiveMatrix / :4161 TestReentryQuicFacade（CODE888_TEST_QUIC_FACADE 缺席 Skip）`；`focused-gate.md:282,284` 指针-only；`CONTRACT.md:360,368` 转交禁直链。
- 内存帽已落地：`config.pas:379-430` 四 resolve（mem 0→512/64..8192，cpuS 0→60/5..3600，quota 0=关/1..400，oom 0=继承）；`runtime.env.pas:46-55,304-343` 存储 + `ApplyExecLimits/BuildExecCtx` 唯一出口；`runtime.config.pas:264-269` TOML 装配 + `:22-90` 引擎自保 -200 幂等 fail-soft；`cli.serverops.pas:112-161` 启动 fail-closed exit3 + 快照；`cli.support.pas:410-483` doctor 第6行；`tools.exec.pas:63-99,1195-1243,1245-1291,1462-1491,1559-1608,1630-1654` pre-spawn 拒 + 双路径恒 `NewProcessGroup/TimeoutGrace/MemoryLimitBytes/CpuQuotaPct/OomScoreAdj/CancelToken` + `ExecMaxOutputFor=min(64MiB,memCap)` + 溢出落盘 `.code888/artifacts/exec-overflow-*.txt(:243-279)`；`runtime.sched.pas:60-100,165-180,626-678,718-726,822-1003` 全局16/144 + 六通道 + `(running+1)×memMb ≤ RAM×60%` 除法形 + 未配帽回落 D37 + `SchedExecEffectiveMb` 单源 + 叶锁；双接线 `runtime.turn.pas:853-909` vs `runtime.subagent.pas:1341-1384`；`tools.errors.pas:28,99-102` OOM 具名；bridge §6.10 EQ3/EQ4 已合流已消费，EQ1/EQ2 书面 defer。
- MCP 现状：`tools.mcp.pas:1-22,42-47,70-73,100-171,352-358` 定义/状态/装配面（`Url` 仅登记，`Command` 仅登记，握手纯内存，OAuth 纯函数，头注“wire 后继不虚构”）；`server.http.pas:83-91,159-238` `/rpc` 单次 `application/json` + `/ws` 双向 + `/event` GET 单帧即 Close；`server.rpc.pas:60-70,160-343,350-438` 编解码 + 帧（8MiB/CRLF-only）；`server.transport.pas:33-83` 双 deadline + 退避桶；`tools.lsp*.pas` 有 `core.process` 实传对照；`tools.fetch.pas:11,29-30` 唯一 client 白名单。`grep Mcp.*session|mcp-session|Last-Event|resum` MCP 零命中；`Streamable` 一词双义（`protocol.types.pas:100` 工具进度流 vs `mcp.pas:45` 传输）。
- 三仓对照（2026-10-14 只读 HEAD：codex@b12ac84be / opencode@ba82b370c1 / grok-build@2bdd1d6a，实现不 uses）：三家一致无真 QUIC（quinn/h3 零一手封装）；内存帽皆半截（codex 仅输出帽 + RLIMIT_CORE=0，opencode 仅逻辑 bound + 三态，grok 远端 `memory_limit_bytes` + 本地 cgroup 围栏 + OOM 梯度 + 四列遥测）；Streamable 成熟形为 rmcp StreamableHTTP 主 + legacy SSE 兼容 + 探活不用 GET + 404 仅恢复一次 + 401 不恢复 + capped 退避 + 15s 心跳/onActivity + `\n\n` 切帧 + 帧上限 + counting_server/arm_* /sse flood 夹具。详见附录 X8-A。
- 门禁：四件套齐（server/provider/tools/runtime README+CONTRACT+ARCHITECTURE+focused-gate）；验证分级 design-conventions §10（L1 受影响套件 / L2 全量仅三处 / L3 bench 仅三处）；bench 默认 6 腿（phase1/tui/turn/turn_real/reactor/relay_stats）+ THR 双层门；`check-duplication.sh` 零 `tenant|replay|relay|stats` 外本章新增前无 X 规则。

## X8-1. 问题—根因—目标总表（全部有行级证据，每行必有任务与验收）

| ID | 问题（证据） | 根因 | 目标形态 | 任务→验收 |
|----|--------------|------|----------|------------|
| X8-G1 | 出站 QUIC-UDP dial facade 缺席（公共 http.pas 零 quic 符号；net.quic 为零件，h3 为 TCP 回环） | core 侧协议栈未收敛为可消费 facade | docs-only 冻结保持 + 重入三要素模板（rev40hex+date+core 落定门测名 + 本仓 gated3 在场绿），缺一即 fail-closed exit3 不静默回落 | X8-T1→A-X8-1 |
| X8-G2 | 路由感知选路缺席（无按完整 URL 选路/≤16 缓存/逐跳重选/跨 origin 脱敏；codex `http-client/README:8,80-105` 对照） | 出站装配散在 provider/fetch/relay 三处，无选路面 | `TRouteSlot` 接口位 + 重定向逐跳重选 + 跨 origin 脱敏规格冻结；QUIC 只留插槽不付今天账 | X8-T2→A-X8-2 |
| X8-G3 | 共享 H2 + 无池 H1 逃生缺席（毒化连接可传染后续；grok `shared_http.rs:36-55,160-171,447` 对照） | 常驻 client 无毒化隔离与 kill-switch | `TSharedH2` 常驻 + `TNoPoolH1` 逃生 + 环境旋钮/kill-switch 规格；构建失败不缓存 | X8-T2→A-X8-2 |
| X8-G4 | Hub 单线多会话未成池（link 单常驻线程；grok `hub.rs:8,209` `(url,principal)` 复用对照） | 每 link 独立拨号，无会话复用面 | `THubMux` 按 `(url,principal)` 一线多会话规格（先包 WSS 再换底，禁每消息建线程） | X8-T2→A-X8-2 |
| X8-G5 | T8 连接复用 B 分支 defer 正确但缺量化重入判据（bridge §6.11 只写“owner 评审或 bench 热点时另立 A 分支”） | 重入条件无可量门 | B 保持 + A 重入判据冻结（pool 锁开放评审 或 同路由复用命中可测差值 + `PoolHit` 计数 + entry-relative 门测） | X8-T1→A-X8-1 |
| X8-G6 | `hub.transport=quic` 键仅审计 + Gate 退役后重入需重建（P0-2 后无独立 `RelayTransportGate`，仅 `HubTransportEffective` 直断） | P0-2 退役时门随实现同退，未留重入钩 | 到达刀重建 `RelayTransportGate(quic, QuicFacadeAvailable)` 纯面 + `Gate(quic,False)` 启动拒 exit3 形状冻结，本轮零实现 | X8-T1→A-X8-1 |
| X8-G7 | 白名单冻结正确但需 pin 模板三要素保持（check-modules:302-312 现行 `ConnectWebSocket` 唯一面） | 到达前放行即破门 | 到达刀才新增确切落定 facade 名，本轮不放行新 `uses`（registry + bridge 同步登记为前置） | X8-T1→A-X8-1 |
| X8-G8 | 无 RSS 上限（全仓仅 `MemoryLimitBytes(RLIMIT_AS)/Job`，无 RSS 轮询/kill；bench 仅测 RSS 非帽） | RLIMIT_AS 控地址空间不控常驻，allocator 下易误杀故三家皆不用硬帽 | core 反哺排队：cgroup `memory.max` + 输出封顶 + OOM 分数三件套代替 `RLIMIT_AS/RSS` 硬帽；本仓先有数字契约 + 可观测 | X8-T4→A-X8-4 |
| X8-G9 | 无 cgroup 内存控制器直控（CPU 有配额池，内存无对应池） | 内存 enforcement 面缺席 | 同 X8-G8 排队，规格先行（`memory_limit_bytes: UInt64 option` 本地先 admission + 遥测分母） | X8-T4→A-X8-4 |
| X8-G10 | 总量聚合只到 `(running+1)×单帽`，无 turn 级多 exec 总和实时追踪/跨 turn 累积账本（仅 token 预算） | 准入只看单帽乘法，不看并发总和 | 本仓 docs-only 冻结“总量账本列后继”，core 侧随 cgroup 面同排队；本轮不做总量账本 | X8-T4→A-X8-4 |
| X8-G11 | 终端 PTY 内存未联动（`kTermSpoolCap=1MiB环形+kTermMaxSessions=32 exec.pas:142-150` 不计入帽） | PTY spool 与 exec 帽两本账 | 本仓收敛：PTY 上限记入 doctor/注释 + 准入注记“PTY 不计入乘法”，总量随 X8-G10 后继 | X8-T3→A-X8-3 |
| X8-G12 | RAM 准入样板双路重复各 ~30 行（`turn.pas:853-909` vs `subagent.pas:1341-1384` 快照→有效化→判定→TryEnter→finally） | 两接线各写一次同一判定序 | `WithExecSlot` 模板单源（turn/subagent 同调），行为零变 | X8-T3→A-X8-3 |
| X8-G13 | OOM 上报双路样板未共享（判定→hook→截断序各写 ~10 行，曾不一致） | 缺共享 helper | `ReportOomIfNeeded` 单源（判定+hook+截断序），双路同调 | X8-T3→A-X8-3 |
| X8-G14 | OOM hook Mb 取值存疑（`turn.pas:942` 与 `subagent.pas:1414` 现为 `SchedExecEffectiveMb(0)` 恒512字面） | 快照有效值未透传 | 抽取时核对：取快照有效值，缺快照才回落默认；门测钉住 | X8-T3→A-X8-3 |
| X8-G15 | `SchedExecRamBytes` 热路径成本未验证（每准入一次调 procinfo，是否缓存未亲读） | 热路径未量 | 只读审计 + 微测占位（命中率/耗时只记不卡），缓存当且仅当实测热点才加 | X8-T5→A-X8-5 |
| X8-G16 | policy-only 下 `OutOfMemory` 恒假 + hook 永不 fire 无显式门测（`platform_process_memory_limit_supported=False` 宿主） | 结构正确但无观测钉住 | 补 policy-only 恒假门测 + doctor `kernel=policy-only` 口径冻结 | X8-T5→A-X8-5 |
| X8-G17 | 子 OOM 继承 0 vs grok 重置策略差（本仓子保持 0=继承；grok `daemonize:62-65,100-132` 子默认重置 + server -900 > proxy -500 > user 0 梯度） | 杀谁不杀谁未成梯度 | 本仓：引擎 -200 已有；子默认重置列 core 反哺候选（EQ4 后继），本轮书面冻结不改行为 | X8-T5→A-X8-5 |
| X8-G18 | macOS RLIMIT_AS 实测有效性未验证（CONTRACT §10.2 明示以 core 门面为准） | 平台差异未实测 | docs-only 注记 + core 门面为准，本轮不立新门 | X8-T5→A-X8-5 |
| X8-G19 | POST+SSE 单 POST 长流缺席（`/rpc` 单次 200 json；`/event` GET 单帧即 Close `http.pas:159-238`） | 入站 HTTP 只有单次/单帧，无常驻流循环 | MCP wire docs-only 规格：POST 可升级 `text/event-stream` 长流 + GET 独立流端点订阅循环（复用 core `StartSSE/ISSEEventWriter`），本轮零 wire 实现 | X8-T6→A-X8-6 |
| X8-G20 | Content-Type 协商缺席（MCP 侧零引用；provider 读侧 `text/event-stream` vs `/rpc` 写回 `application/json` 各一端） | MCP 无协商面 | 规格冻结：`Accept: application/json, text/event-stream`（opencode/grok 同形）+ 非 200/非流/超大帧/坏 JSON 转错并 `reader.cancel()` | X8-T6→A-X8-6 |
| X8-G21 | `Mcp-Session-Id` 缺席（全仓零命中；agent `(tenant,sessionId)` 为另一域） | 传输会话面缺席 | 规格冻结：MCP 会话头独立于 agent 路由键，不复用充数；404 会话过期仅恢复一次 | X8-T6→A-X8-6 |
| X8-G22 | Resumability 缺席（`Last-Event-ID`/outbox/未 ack 窗 MCP 零命中；relay outbox 为 hub 域不可直接复用） | 重放面缺席 | 规格冻结：`Last-Event-ID` 重放/outbox/窗形状借 relay 纯面（`TRelayOutbox128/Unacked32/cursor`）但另立 MCP 语义，不直复用 | X8-T6→A-X8-6 |
| X8-G23 | GET SSE 订阅循环缺席（`/event` 无循环/无白名单过滤，对比 TCP `subscribe` 有 `FSubKinds`） | 写侧无流循环 | 骨架任务：GET 流端点循环复用 core SSE writer + 白名单过滤 + 15s 心跳/onActivity 双保活（X8-T8 实现或 docs-only 二选一，见 T8 裁决） | X8-T8→A-X8-8 |
| X8-G24 | init/handshake wire 缺席（`McpInitBegin/AddHandshake/Finish/Complete` 纯内存，`AEndpoint` 仅字符串） | 无 HTTP 往返 | 规格冻结：发现→握手→恢复分层（codex rmcp 同形），wire 落地前不虚构可用 | X8-T6→A-X8-6 |
| X8-G25 | stdio 拉起缺席（`TMcpServerDef.Command` 仅登记，无 `core.process` spawn/管道/帧循环，对比 lsp 有实传） | 执行接线缺席 | 规格冻结：复用 `core.process` + `server.rpc` 帧（不写第三套），落地前禁直链 `http`（TC-DEP） | X8-T6→A-X8-6 |
| X8-G26 | OAuth wire 缺席（`McpOAuthCan/Step` 纯函数，头注“传输为后继”） | 有意推迟 | 保持纯函数 + 薄寄存，wire 列后继；401 不恢复透传转工具错（codex recovery 同形） | X8-T9→A-X8-9 |
| X8-G27 | Content-Length 成帧 ×2 双源（`server.rpc:350,390-438` 8MiB/CRLF-only vs `lsp.codec:153-209` 64MB/大小写不敏感） | 两域各写一次成帧 | 收敛到 `server.rpc` 单源（lsp 侧委托或守卫钉住差值，MCP stdio 不写第三套） | X8-T7→A-X8-7 |
| X8-G28 | JSON-RPC 组包 ×2（`server.rpc Encode/Decode` 严格 -32600 vs `lsp.codec Build/Parse` 自定错串） | 同一 jsonrpc2.0 双实现 | MCP wire 复用 `server.rpc`，lsp 侧差异守卫冻结（不强行合并不兼容面） | X8-T7→A-X8-7 |
| X8-G29 | Bearer 解析 ×2（一构 `McpAuthHeader` vs 一解 `ExtractBearer/ExtractAuthToken` 大小写/空串口径各写） | 构造与解析分离 | 统一到 `server.http` 形状（MCP HTTP 鉴权抄 `ExtractBearer→?auth_token?→401/-32001` + 最小豁免），构造侧委托 | X8-T7→A-X8-7 |
| X8-G30 | `Streamable` 一词双义（protocol 工具进度流 vs mcp 传输） | 同词不同义 | 术语冻结 + 注释消歧，禁以工具 `Streamable=True` 当传输落地证据 | X8-T7→A-X8-7 |
| X8-G31 | sessionId 双域混淆风险（agent 路由 + gate 串行 vs MCP 传输会话） | 同名不同义 | 冻结：MCP `Mcp-Session-Id` 不可复用 agent `sessionId` 语义充数（X8-T6 规格引用） | X8-T6→A-X8-6 |
| X8-G32 | SSE 读侧已收敛 vs 写侧无流循环（`provider.sse` 已委托 core `ParseSSE`，`/event` 仅 `WriteEventSimple一次+Close`） | 读单源已成，写无循环 | 写端补循环只经 core SSE writer（X8-T8），不在 `server.http` 内打补丁第二套 | X8-T8→A-X8-8 |
| X8-G33 | bench 缺传输/内存/流故障注入（无 counting_server 线行为/毒池逃生/cgroup 缺席 skip/OOM 排序/SSE 洪水/arm_* 矩阵/帧超限三边界） | 只能靠故障注入证明的三者无夹具 | 测量占位：counting_server + `arm_*_failure` + `repro_sse_flood` 黑盒 + 缺席 skip（只记不卡起步，基线落盘后下轮定门） | X8-T10→A-X8-10 |
| X8-G34 | 帧上限数字无 bench 反推（opencode 16MB 不可照抄） | 常量移植风险 | 上限经 `nextpas.core.bench` + 真机内存帽反推，规格先占位不钉数 | X8-T10→A-X8-10 |
| X8-G35 | 401 自动恢复拒绝需钉住（codex 已证伪：401 不恢复/403 透传/404 仅一次） | 正确语义无门测 | 失败表门测：404 恢复一次、401/403 透传不重试、瞬态 HTTP 与 JSON-RPC 分层重试 | X8-T9→A-X8-9 |
| X8-G36 | 中断三态分离需核对（opencode `ToolFailure`/中断/缺陷不可互吞；本仓 `Cancelled/TimedOut` 优先 + spawn 前归一已做，宽 catch 待查） | 取消语义不清则帽/超时不可测 | 全仓扫宽 catch 包 execute（禁吞中断），`abort→cancelAll` 双发 + `reader.cancel` 必 finally | X8-T9→A-X8-9 |

借鉴/拒绝（实现不 uses 对照仓，引用不搬运）：借 codex 路由池 + 有界背压 + 探活不用 GET + 404/401 表 + 输出封顶；借 opencode 两段分离（Framing 字节/帧）+ 生产者 cap/注册表 bound 分权如实报损 + 中断三态 + 心跳/onActivity + 失败转 `ClientError`；借 grok 共享 H2 + 无池 H1 逃生 + kill-switch + Hub 单线复用 + `memory_limit_bytes` 数字契约 + OOM 梯度 + 四列遥测 + `McpHttpClient` 退避 + fake streamable 矩阵。拒绝真 QUIC 依赖（三年协议不付今天账，先立选路/逃生/可观测）、拒绝 Chromium 共享池直用（长 SSE 污染普通池，必须物理隔离）、拒绝 `RLIMIT_AS/RSS` 硬帽（cgroup 三件套代替）、拒绝 16MB 照抄（bench 反推）、拒绝 401 自动恢复。超越点：路由感知门面 + QUIC 插槽先立契约；配额数字契约 + 执行分档 + cgroup 围栏 + OOM 梯度 + 四列遥测一次配齐；`Expiration+Outcome` + 三态统一为 Pascal 可测性代差；本地闭环可告警计数三件套（沿 F 章）。

## X8-2. 整改任务（问题→方案→验收一一对应）

### X8-T1 传输重入冻结（X8-G1/G5/G6/G7，P0，docs-only）
- 问题：门面未到 + B 分支判据缺 + Gate 退役 + 白名单保持。
- 根因：core 未收敛；重入钩随实现同退；放行即破门。
- 目标形态：bridge §4.2 规格 + pin 三要素 + registry 登记 + `Gate(quic,True)` + gated3 在场绿五件齐才重入；B 分支 A 重入判据冻结；`Gate(quic,False)` 启动拒 exit3 不静默回落。
- 方案：只改 3 份文档（bridge §4.2 / CONTRACT §9.4 出站行 / focused-gate 指针行）各 1-3 行：A 判据句 + Gate 重建钩句 + 白名单“本轮不放行新 uses”句；不改 pin 值，不改 src。
- 范围：上列文档；不碰 `relay.dial/link` 逻辑、不碰 `check-modules.sh`。
- API/架构调整：无；到达刀才新增确切 facade 名 + registry server 行登记。
- 前置依赖：X0 证据已齐；与 X8-T6 并行可。
- 测试与验证：`make docs-check` 绿；`grep -n "Gate(quic" docs/server/CONTRACT.md docs/nextpas-core-bridge.md` 命中；`CODE888_TEST_QUIC_FACADE=` 缺席 `TestReentryQuicFacade` Skip 绿（L1 `test_http` 单腿）。
- 性能要求：无。兼容性：零（键仍只审计）。完成标准 A-X8-1：上列 grep 命中 + docs-check 绿 + 缺席 Skip 绿。

### X8-T2 传输门面最佳形态设计（X8-G2/G3/G4，P1，docs-only 先行，代码另刀）
- 问题：无选路/无逃生/无 Hub 复用池。
- 根因：装配散三处，无选路面；常驻无毒化隔离；每 link 独立拨号。
- 目标形态：`TRouteSlot`（`BuildClient(url,routeClass)/Get(url)` + 逐跳重选 + 跨 origin 脱敏）+ `TSharedH2` 常驻 + `TNoPoolH1` 逃生 + 环境旋钮/kill-switch + `THubMux(url,principal)` 一线多会话 + `TQuicSlot` 接口位；QUIC-ready 不 QUIC-first。
- 方案：docs-only 设计页（`docs/server/ARCHITECTURE.md` 传输节增量或 `docs/plans/codeServer888.md` §13.1③尾注记，二选一落定，≤40 行）+ core 反哺候选登记（bridge §6.10 队尾，不开 worktree）；本轮零 src 新建（`code888.transport` 抽取待 ≥2 处重复装配实证后另刀，YAGNI 保持）。
- 范围：上列文档 1 处；不新建单元、不改 provider/fetch/relay 装配。
- API/架构调整：无（设计冻结，接口另刀评审后才进 registry/bridge）。
- 前置依赖：X8-T1 术语冻结。测试与验证：docs-check 绿；设计页含“借 codex 路由池 / 借 grok 共享 H2+逃生+HubMux / 拒真 QUIC / 拒 Chromium 池”四句。性能：无。兼容性：零。完成标准 A-X8-2：设计页落盘 + docs-check 绿 + 反哺候选登记行。

### X8-T3 内存帽本仓收敛（X8-G11/G12/G13/G14，P0，code）
- 问题：双路样板重复 + Mb 字面 + PTY 未联动注记缺。
- 根因：两接线各写判定序；helper 缺席；快照未透传。
- 目标形态：`WithExecSlot` 模板单源（turn/subagent 同调）+ `ReportOomIfNeeded` 单源（判定→hook→截断序 + 快照有效 Mb，缺快照回落默认）+ PTY 上限注释联动（`kTermSpoolCap/kTermMaxSessions` 不计入乘法声明）。
- 方案：`runtime.sched` 新增 `WithExecSlot` 纯模板（非阻塞占位 + finally Leave，拒因透传）+ `tools.exec`（或 `runtime` 内聚，落定后全仓引用）新增 `ReportOomIfNeeded` + 双路各 ~30 行改调 + 各 ~10 行改调 + 2 注释行；`ExecTimeoutCpuMin/ExecLimitDeniedReason/SchedExecEffectiveMb` 保持单源不扩。
- 范围：`src/code888.runtime.sched.pas` + `src/code888.runtime.turn.pas:853-909` + `src/code888.runtime.subagent.pas:1341-1384` + OOM 双路 + 注释；不改 core、不改限额数值。
- API/架构调整：新增 2 纯面（无 IO 无锁）；registry/bridge 不变（同模块内聚）。
- 前置依赖：无（可与 Wave0 并行）。测试与验证：`make test-runtime test-tools test-sched`（L1）绿既有数不变 + 新纯面断言（空/边界/拒因字面）绿；`scripts/check-duplication.sh` 绿；`check-modules` 绿。
- 性能要求：模板 O(1)；`sched.*` bench 行零退化（THR 双层门内）。兼容性：加性 helper，旧行为零变。完成标准 A-X8-3：双路同调 + 既有门测数不变 + 新断言绿 + bench-check 受影响腿绿。

### X8-T4 内存 enforcement 反哺排队（X8-G8/G9/G10，P1，docs-only + 队列）
- 问题：无 RSS/cgroup/总量账本。
- 根因：RLIMIT 硬帽不可移植；enforcement 面缺席。
- 目标形态：core 反哺规格先行（cgroup `memory.max` + 输出封顶 + OOM 分数三件套；`memory_limit_bytes: UInt64 option` 本地先 admission + 遥测分母；总量账本列后继），本仓行为零变。
- 方案：bridge §6.10 队尾新增 2 行（RSS/cgroup 内存面 + Job 内存轮询面，串行排队，EQ1/EQ2 后）；`docs/tools/CONTRACT.md` §10 尾加 2 行（三件套代替硬帽声明 + 总量后继声明）；本轮不开 worktree、不改 src。
- 范围：上列文档；越界禁区：core 实现、总量账本实现、PTY 联动实现（X8-T3 已收）。
- API/架构调整：无。 前置依赖：X8-T3 单源名冻结（遥测分母引用）。测试与验证：docs-check 绿；`grep -n "memory.max.*三件套\|总量账本.*后继" docs/tools/CONTRACT.md docs/nextpas-core-bridge.md` 命中。完成标准 A-X8-4：上列命中 + docs-check 绿。

### X8-T5 可观测与平台口径（X8-G15/G16/G17/G18，P1，门测 + docs）
- 问题：热成本未量 + policy-only 无钉 + OOM 梯度差 + mac 未验。
- 根因：热路径未审计；正确结构无观测；平台差异未实测。
- 目标形态：`SchedExecRamBytes` 只读审计 + 微测占位（只记不卡）+ policy-only 恒假门测 + 子重置书面冻结 + mac 以 core 为准注记。
- 方案：`tests/runtime/test_sched.lpr` 增量小用例 1 个（policy-only 恒假 + `SchedExecEffectiveMb` 委托）+ `doctor` 口径注释 1 行 + CONTRACT 注记 2 行；缓存当且仅当实测热点才加（本轮不加）。
- 范围：`tests/runtime/test_sched.lpr` + `cli.support` 注释 + CONTRACT；不改 src 逻辑。API/架构调整：无。前置依赖：X8-T3（有效 Mb 单源）。测试与验证：L1 `test_sched/test_config` 绿；policy-only 用例缺席/在场双态绿。性能：占位只记不卡，不设阈值。完成标准 A-X8-5：新用例绿 + docs-check 绿。

### X8-T6 MCP wire 规格冻结（X8-G19/G20/G21/G22/G24/G25/G31，P0，docs-only）
- 问题：POST 长流/协商/会话/重放/GET 循环/握手/stdio 全缺 + 双域混淆风险。
- 根因：wire 未立项，定义面先行正确，不可虚构可用。
- 目标形态：`TStreamableChannel{probe POST, no-GET}` + `Accept: application/json, text/event-stream` + `Mcp-Session-Id` 独立 + `Last-Event-ID` 重放/outbox/窗（借 relay 形另立语义）+ GET 订阅循环 + 发现→握手→恢复分层 + stdio 复用 `core.process` + `server.rpc` 帧；TC-DEP 冻结（MCP 单元直连 `http` 即红，`fetch` 白名单不扩）。
- 方案：`docs/server/CONTRACT.md` MCP 节或 `docs/tools/CONTRACT.md` MCP 节（二选一落定）增量 ≤50 行规格 + `tools.mcp.pas` 头注加 2 行指向规格；零 wire 实现、零新 `uses`。
- 范围：上列文档 1 处 + 头注；不碰 `server.http/rpc` 逻辑。API/架构调整：无。前置依赖：X8-T1（TC-DEP 术语）。测试与验证：docs-check 绿；`grep -rn "Streamable.*后继\|Mcp-Session-Id" src/code888.tools.mcp.pas docs/server/CONTRACT.md docs/tools/CONTRACT.md` 命中；`check-modules` 绿（无新 uses）。完成标准 A-X8-6：上列命中 + 双门绿。

### X8-T7 编解码单源收敛（X8-G27/G28/G29/G30，P0，code 小刀 + docs）
- 问题：成帧/组包/Bearer 双源 + 一词双义。
- 根因：两域各写一次；构造解析分离；同词不同义。
- 目标形态：`server.rpc` 为 Content-Length/JSON-RPC 单源（lsp 侧委托或差值守卫）+ Bearer 统一到 `server.http` 形状 + 术语冻结。
- 方案：二选一预裁决单分支：A（委托）`lsp.codec` 帧编解码委托 `server.rpc`（上限/容忍差以参数化保留，行为零变）或 B（守卫）`check-duplication.sh` 新增 1 规则组（成帧上限/组包错串/Bearer 口径差值钉住，改动即红）；术语注释 2 行（`Streamable` 双义消歧）；MCP 不写第三套。
- 范围：`src/code888.tools.lsp.codec.pas:153-299` 或脚本 1 组 + `server.rpc/http` 注释；不改帧语义。API/架构调整：委托或守卫其一，registry 不变。前置依赖：X8-T6（MCP 引用单源名）。测试与验证：`make test-server test-tools` 绿既有数不变；故意触发一次红恢复后绿（记录 progress）。完成标准 A-X8-7：A 或 B 其一绿 + 触发红记录 + 术语命中。

### X8-T8 SSE 写端与通道骨架（X8-G23/G32，P1，code 小刀，二选一已裁决）
- 问题：写侧无流循环。
- 根因：读单源已成，写只有单帧。
- 目标形态（预裁决单分支 A 实现，B docs-only 为回退）：`server.http` `/event` 循环复用 core `ISSEEventWriter` + 白名单过滤（抄 TCP `FSubKinds` 形）+ 15s 心跳/onActivity 双保活 + `\n\n` 切帧/`data:` 聚合/帧上限占位（数待 X8-T10 反推）；不在 `server.http` 内另写第二套 SSE。
- 方案：A 为 `/event` 段增量循环（订阅→循环→Close，鉴权沿 `ExtractBearer` 形，异常 finally `Close`）+ 门测小用例 1 个（单帧兼容 + 订阅过滤）；B 回退为 X8-T6 规格加 3 行（本轮不循环，理由记 progress）。范围：`src/code888.server.http.pas:218-238` + `tests/server/test_http.lpr` 增量；不改 `/rpc//ws`。API/架构调整：无新 facade。前置依赖：X8-T6/X8-T7 单源。测试与验证：L1 `test_http` 绿；缺席零加时；在场订阅/心跳不断言时序只断言帧合法。性能：循环不增常驻线程（同连接线程内缝）。完成标准 A-X8-8：A 路径用例绿或 B 路径冻结句 + 记录。

### X8-T9 失败/取消/限额语义钉住（X8-G26/G35/G36，P0，门测 + 扫）
- 问题：401 语义无钉 + 宽 catch 待查 + OAuth 有意推迟需冻结。
- 根因：正确语义无门测；取消不清则帽不可测。
- 目标形态：失败表（404 恢复一次、401/403 透传不重试、瞬态 HTTP 与 JSON-RPC 分层重试）+ 中断三态（`ToolFailure`/中断/缺陷不可互吞，`abort→cancelAll` 双发 + `reader.cancel` 必 finally）+ OAuth 保持纯函数。
- 方案：全仓扫宽 catch 包 execute（`grep -rn "on E: Exception" src/code888.tools.* src/code888.server.*` 逐条核对，吞中断即修）+ `test_http` 或 `test_tools` 加失败表断言 3 行 + OAuth 头注保持句。
- 范围：上列扫 + 门测增量；不改限额数值。API/架构调整：无。前置依赖：X8-T6。测试与验证：L1 双套件绿；失败表三断言绿。完成标准 A-X8-9：扫记录 + 三断言绿 + OAuth 冻结句。

### X8-T10 测量占位与故障注入（X8-G33/G34，P2，bench 占位）
- 问题：三者只能靠故障注入证明但无夹具；帧上限无反推。
- 根因：有界先行未补测量。
- 目标形态：counting_server 线行为 + `arm_*_failure` 矩阵 + `repro_sse_flood` 黑盒 + cgroup 缺席 skip + OOM 排序 + 帧超限/坏 JSON/探活挂起三边界（只记不卡起步）+ 帧上限待 bench 反推（本轮不钉数）。
- 方案：`benchmarks/` 占位小 bench 或既有 bench 加 stats/audit 快照段（编译过不卡门，结果落盘，不设阈值；`bench-slow-thresholds.txt` 不动）+ `tests/server/test_http.lpr` gated 耗时延续只记不卡；L4 THR 零改。
- 范围：`benchmarks/` + verify 落盘；不改 src 逻辑。前置依赖：无（可与 Wave0 并行）。测试与验证：bench-check 沿 L4 基线绿；`git diff -- benchmarks/bench-slow-thresholds.txt` 空。完成标准 A-X8-10：占位落盘 + 阈值零改 + bench-check 绿。

## X8-3. 实施顺序、依赖与并发优化（按依赖×风险×收益，不简单罗列）

- Wave 0（docs-only 双并行，零风险先收敛口径）：X8-T1 ∥ X8-T6（文件集不交：bridge/CONTRACT-server vs CONTRACT-mcp/mcp 头注）→ 同波 X8-T4 排队行可顺手合入（同为 docs-only，需 X8-T1 术语先冻，串在 T1 后 10 行内）。
- Wave 1（本仓收敛双并行，写并发 ≤2）：X8-T3（runtime/tools）∥ X8-T7 守卫分支 B（脚本）——若 T7 走委托 A 则与 T3 同文件不交（`lsp.codec` vs `sched/turn/subagent`），仍可并行；`load>核数` 只做 docs-only。
- Wave 2（规格消费串行链最短）：X8-T5（门测，需 T3 单源名）→ X8-T9（需 T6 失败表名）→ X8-T8（需 T6+T7 单源，A/B 落盘时定，不悬空）；T5 与 T9 文件集不交可并行，但同为门测增量建议串行以稳门测数。
- Wave 3（测量收尾并行）：X8-T2 设计页 ∥ X8-T10 占位（均为 docs/bench，不碰 src 逻辑，重型构建只占 1 槽）。
- 总写并发 ≤2，重型（`make test/bench-check`）永远后台 + `build/logs/`（gitignored），等待期只做只读收尾；串行链：T1→T2→T8，T3→T5→T9，T6→T7→T8，T4/T10 自由尾。
- 越界禁区（另刀，只留判据）：core QUIC/桶/DB 实现、跨主机组网、真 hub 双端、真重连时序、审计 DB 落盘、总量账本实现、滑动窗口/衰减/持久化计数；`runtime/session/cli/tui` 业务零碰。

## X8-4. 最终验收流程（严格、可执行）

```sh
git status --short && git worktree list
# 本章落盘轮 core 零改：git -C <nextPas> status --short 无本任务改动（有脏先停问，不合流）
make docs-check
scripts/check-modules.sh
scripts/check-duplication.sh
# L1 受影响套件（改哪块跑哪块，不 routinized 全量）：
make test-server test-runtime test-tools
# 缺席态预期：TestReentryQuicFacade Skip + policy-only 恒假 + 失败表三断言 + 单帧兼容全绿，make 退出码即验收码
# 在场态（任一重入到位）：对应 gated 跑满（QUIC facade / tenant scale / SSE 循环），无 peer 则记 Skip 并写明缺 peer，不虚构绿
# focused-gate 2 跳可达记录：gate TC 行 → CONTRACT 节 → test_*.lpr 符号行（记 progress）
# 阈值触发红验证记录：改一处限额字面即 check-duplication FAIL，恢复后绿（记 progress）
# 全量收尾（收尾环节一次，需 FULL=1）：make FULL=1 test（聚合绿）+ make bench-check（阈值零改，结果落盘）
make test-tui
make test-session
# 缺席态（无真 hub/第二实例/kill-9 真崩溃）：test_foldpersist 18+新增 + test_tree + test_sessiontree + test_session（含 fork/cross/Backspace/大小写/口径腿）+ test_loop（含顺序/兜底/退出腿）全绿，退出码即验收码
# 在场态：对应 gated/PTY 跑满（fork-picker-open/cross-diff-open 真驱动 + result 统计行）；无真崩溃则 kill 腿记 Skip 不虚构绿
# 指针 2 跳可达：gate TC 行 → CONTRACT 节 → test_*.lpr 符号行（记录 progress）；阈值触发红：改一处 1e6 即 check-duplication FAIL，恢复绿（记录 progress）
# 全量收尾一次（需 FULL=1）：make FULL=1 test + make bench-check（阈值零改）
git status --short && git worktree list
```

- 通过条件：每步贴命令 + 通过/失败/跳过三数；失败零容忍；弱负载绿洗视为未验证（pin + 负载窗 + 重跑次数必带）。
- 回滚与卫生：一次性草稿放 `/tmp`；探针放 `probes/`、e2e 放 `e2e/`、单测放 `tests/`、基准放 `benchmarks/`；提交前 `git status` 清单明确；重要变更作者自行 `git commit feat(<module>): …`；分支删除等用户确认，不自行 `git worktree remove`。
- 文档同步：实现落 `server/runtime/tools`，CONTRACT + focused-gate + bridge/registry 同批绿；ROADMAP §8 登记门测数（`T.Test(` 口径），§1.3 状态行当日同步。

## X8-5. 审查记录（4 轮，本版已修复，只留终版）

- 完整性审查：X8-G1..X8-G36 共 36 项逐行对 X8-T1..X8-T10（T1 覆 G1+G5+G6+G7、T2 覆 G2+G3+G4、T3 覆 G11+G12+G13+G14、T4 覆 G8+G9+G10、T5 覆 G15+G16+G17+G18、T6 覆 G19+G20+G21+G22+G24+G25+G31、T7 覆 G27+G28+G29+G30、T8 覆 G23+G32、T9 覆 G26+G35+G36、T10 覆 G33+G34）。初稿遗漏已修复：① PTY 联动（现归 T3）、② mac 口径（现归 T5）、③ OAuth 冻结（现归 T9）、④ B 分支判据（现归 T1）、⑤ HubMux（现归 T2）。
- 一致性审查：docs-only 与 YAGNI 一致（T2/T4/T6 零 src 新建，transport 抽取待实证）；T3/T7 同模块内聚与一次一模块一致（T3 主 runtime/tools、T7 主 tools/server-rpc，波内文件不交）；T8 单分支预裁决与 fail-closed 一致（A 实现或 B 冻结，不悬空）；T9 失败表与 codex 证伪一致（401 不恢复）；无过度设计（真 QUIC/总量账本/DB 书面拒，真 bench 随反推）。
- 可执行性审查：文件名全 `src/` 全路径 + 符号锚（禁硬行号）；T3 双路行号对已给锚（turn/subagent 接线段）；T7 A/B 二选一预裁决单分支；T8 A/B 预裁决单分支；验证命令均为现存目标（docs-check/check-modules/check-duplication/test-server/test-runtime/test-tools/bench-check 已验证存在）；pin-rev 占位、`FULL=1` 全量、`bench-check` 阈值零改口令已齐。
- 并发优化：Wave 0 双并行（T1∥T6）→ Wave 1 双并行（T3∥T7-B/A）→ Wave 2 串行短链（T5→T9→T8）→ Wave 3 双并行（T2∥T10）。总写并发 ≤2，重型只占 1 槽，读多写少。

## 附录 X8-A 三仓锚点（引用不搬运；行为判定以本仓门测为准）

- codex：`codex-rs/http-client/README.md:8,80-105`（路由池/重定向/脱敏）+ `exec.rs:64-80,150-170`（输出帽/Expiration/124/128+n）+ `rmcp-client/Cargo.toml:36-47` + `recovery.rs:285-374`（404 一次/401 不恢复）+ `mcp_2026_*` 矩阵。
- opencode：`packages/gui-extensions/browser/pane.ts:59`（长池隔离反例）+ `specs/v2/tools.md:150-178`（cap/bound 分权 + 三态 + 四定律）+ `httpapi-codegen/index.ts:961ff`（SSE 切帧/16MB/错转）+ `server/handlers/event.ts:20-30`（心跳/无缓存）+ `core/mcp/oauth.ts:407`（Accept 双值）。
- grok-build：`xai-grok-sampler/shared_http.rs:5,56,90-171,447`（共享 H2/逃生/kill-switch）+ `xai-grok-workspace/hub.rs:8,209`（Hub 复用）+ `xai-grok-mcp/servers.rs:2349,3840-3860`（探活不用 GET/共池）+ `mcp_http_client.rs:128-256,372-404`（重连退避/热换）+ `sandbox_types.rs:296`（memory_limit_bytes）+ `worktree_lifecycle_bench/runtime.rs:43-470`（cgroup 围栏）+ `daemonize.rs:62-132,1196-1198`（OOM 梯度）+ `telemetry/events/process.rs:14-64`（四列遥测）+ `repro_sse_flood.rs:1` + `servers_tests.rs:4651-4824`。
- 本仓冻结：`docs/nextpas-core-bridge.md §4.1/§4.2/§6.10-§6.11` + `docs/server/CONTRACT.md §9.4` + `docs/reference-codebases.md` 三仓行。

## 附录 X8-B 不确定项（标 `[未验证]`，不得当事实）

- 本地 core 检出 HEAD 是否等于 pin `d50572fc…` `[未验证]`（未执行 `git rev-parse`，以 pin 为准，不锁旧版）。
- core `net.quic.*` 内是否有未暴露 dial 雏形 `[未验证]`（限定路径外未审计，不排除）。
- `SchedExecRamBytes` 是否缓存、macOS RLIMIT_AS 实测有效性、cgroup 本地 `memory.max` 行 `[未验证]`（以 core 门面 + X8-T5 审计为准）。
- 全量 `make test` 与 bench 本章 `[未重跑]`（重型按槽位纪律延后，证据以收尾环节为准）。

本章为当前目标最终版本，无其他已知遗漏、冲突或无法执行项，可直接按波执行。

# MCP最小可用闭环深度反思与整改 Plan（W2-series · 2026-10-14 · 现行单源）

> 关系声明（一事一主源）：前任 `W-series 2026-10-13 tools MCP wire传输与OAuth/询问/存活接线整改 Plan` 为历史实施主源，保持不动。本章为当前目标 `2. MCP最小可用闭环：stdio wire先行加OAuth传输桥加询问桥加存活退避与会话隔离` 的**现行单源**，基于 2026-10-14 事实复核 + 三仓对照复验 + 复用审计增量制定，执行只认本章。W-G1..G14 全部继承并复验，新增 W2-G15（跨域重复）与三仓新证据锚点；历史以 `git log -- docs/remediation.md` 为准。
> 目标：MCP 从纯内存登记收敛到最小可用 wire 闭环（stdio 先行、Streamable HTTP 反哺后继）+ OAuth 传输桥 + 一等询问桥 + 存活/退避/超时 + per-session 隔离，仍守五平面、D2/D6/D25/D37、fail-closed、单文件 facade、零 RTL、一次一模块（主模块恒为 `tools`）。
> 锚点：`src/code888.tools.mcp.pas`（924 行）/`src/code888.tools.question.pas`/`src/code888.tools.assemble.pas`/`src/code888.server.commands.pas:171-188`/`src/code888.server.transport.pas`/`src/code888.version.pas:68-76`/`docs/tools/CONTRACT.md §10.6`/`docs/tools/ARCHITECTURE.md §7`/`docs/tools/tests/focused-gate.md`/`docs/module-registry.md tools 行`/`scripts/check-modules.sh:311-312 core_denied`/`docs/nextpas-core-bridge.md §4-§6`/`docs/reference-codebases.md` 三仓行。
> 范围冻结（主模块恒为 `tools`）：允许改 `src/code888.tools.mcp.pas`、新增 `src/code888.tools.mcp.wire.pas` 与 `src/code888.tools.mcp.oauth.pas`（可合一单元，回退见 W2-T5）、`src/code888.tools.assemble.pas`、`src/code888.server.commands.pas` 注释 1 行、`src/code888.server.agent.pas` 注入 ≤8 行、`src/code888.runtime.ops.pas` tick 消费 ≤5 行、`src/code888.version.pas` 新增阈值（走 pin 纪律）、`tests/tools/test_tools.lpr`、`tests/server/test_agent.lpr`、`tests/runtime` tick 1 用例、`scripts/check-modules.sh` + `scripts/check-duplication.sh` 各 1 规则组、指针文档 4 份、bench 占位 1 个。越界禁区（另刀，只留重入判据）：core 通用帧/Streamable HTTP 通道实现（零 code888 自研第二套，只登记反哺队列 + worktree 流）、TUI 新模态（只复用 `view.approval` + Question 模态）、daemon/relay 引擎重构（只给 per-session 注入接口）、keyring 双后端（只做单文件凭据 `0600` + flock）。
> 纪律：底层只 `nextpas.core.*` facade，禁 RTL 直用；关键设计写借鉴/拒绝/理由，实现不 `uses` 对照仓；core 改动（仅 Streamable HTTP 通道一项）走 AGENTS §7 worktree 流，其余 core 零改不开 worktree。

## W2-0. 基线事实（2026-10-14 只读证据，不猜）

- 实现单源 `src/code888.tools.mcp.pas:1-22` 头注自声明“只做定义/状态/装配面，wire 执行明确后继，不虚构可用”。`TMcpServerDef{Name,Command,Url,State}:42-48` 中 Command/Url 注“后继执行用，现仅登记”。`uses:29-31,175-178` 仅 `nextpas.core.base + version + json/value/builder + text.conv`，零 `core.http/process/oauth`。
- K6.1 + K3 纯面：`McpRegisterServer/McpMarkServer/McpServerState/McpListServers:245/262/276/285` + `McpRegisterPrompt/McpListPrompts/McpClear:290/310/314`（清全库返服务器数，语义不对称）+ elicitation `McpSetElicitHandler/McpElicit:333/338`（无 handler/空 key 即 `Cancelled=True`）+ 内存 bearer `McpAuthHeader:351`（非 bearer/空即 `''`）+ init 机 `363-457`（非法迁移拒，空 handshake 不 Complete，generation 认领）+ 限定名 `468-506`（`server__tool`，`__` 歧义拒）+ 退避 `508-546`（ANowMs 注入，60s/600s 走 version 单源，超 lease 惰清）+ OAuth 纯机 `119-139,551-669`（`McpOAuthCan/Step` 纯函数 + 薄寄存，授权 URL/令牌 HTTP 明确后继）+ diff `741-768`（只比 command/url）+ 配额 `773-808`（8/64KB/512KB）+ disabled `815-921`（内存 + JSON 往返，经 core.json）。
- 并发：`181-198` 7 组单元级 `var GServers/GPrompts/GInit/GHandshake/GBackoff/GAuth/GDisabled` 无锁；对照 `registry.pas:22 FMu: INativeMutex` 递归锁。`FindInit/FindBackoff/IsKnownServer:199-243` 全线性扫。
- 装配断裂：`assemble.pas:164-379 RegisterPhase3ToolsTo` 只装 20 内置（Read/List/Git/Write/Exec/Terminal/RunAgent/Todo/Plan/Question/Patch/Lsp/Skill/Fetch/Media），零 `Mcp*` 动态注册；`server.commands.pas:171-188 CommandsForRoot` 经 `McpListPrompts` 只拷 Name/Description，三源 `builtin > skill > mcp` 不变；`base.pas:185 Taxonomy:'mcp/<server>'` 零消费；门测 `test_agent.lpr:712-781` 空/非空两态只断 slash。
- 询问双轨悬空：`question.pas:47-50,99,244 TQuestionProvider` 独立通道；全仓 `grep SetQuestionProvider/McpSetElicitHandler` 仅定义点零生产调用方；`tui.keybinds.pas:134` 明写 `McpElicitation 本仓无对等面，N/A`；`view.question:1-4` deprecated 转发 `view.approval(apQuestion)` 有形无接线。
- 存活/超时/取消：`McpCoolingDown` 被动比较需调用方轮询；`McpMarkServer` 手标无探活；`runtime.env.pas:44,57,75,91,397,410` 仅 Exec/Fetch 超时（fetch 缺省 30s/上限 120s）；Cancel 令牌无 MCP 消费点；`runtime.retry` 只管 LLM。门测 `test_tools.lpr:3284-3652 + 7445-7455`（K6.1×4 + K3×7）全 fake clock/内存断言，零真 wire。
- 门禁卡死：`check-modules.sh:311-312 core_denied()` http 仅放 `provider*|tools.fetch|server.http|web|relay.dial|link`，mcp 直连染红；`mcp` 登记 tools-base（:189），tools-impl（:191）未含 mcp。`ARCHITECTURE.md §7:227` 仍称“tools 本身没有状态机”，与 MCP 内存态矛盾。`focused-gate.md` 397 行 50 用例零 MCP 组。
- core 现货（实测 `/home/dtamade/projects/nextPas/core/src/`）：`agent.tools.mcp.pas:34,45` `IMcpChannel.Request(JsonText)→JsonText + TMcpClient Initialize/ListTools/CallTool` + `agent.tools.mcp.transport.pas:68,96,118` `TStdioMcpChannel/TResilientMcpChannel/TLoopbackMcpChannel + IMcpChannelFactory` + `oauth.client.pas:44,50,56 BuildAuthorizeUrl/ExchangeAuthorizationCode/RefreshAccessToken` + `oauth.pkce.pas:36,41 SignOAuthState/VerifyOAuthState`。缺口排 bridge §6.10：通用帧公用面、Streamable HTTP 会话通道、异步出站胶水。
- 三仓目录实测存在：`~/projects/codex/codex-rs/codex-mcp/src/`（含 `connection_manager.rs/elicitation.rs/server.rs/catalog.rs` + `rmcp-client/`）+ `~/projects/opencode/packages/core/src/mcp/`（`index.ts/client.ts/stdio.ts/oauth.ts`）+ `~/projects/grok-build/crates/codegen/xai-grok-mcp/src/`（`servers.rs/oauth.rs/elicitation.rs/liveness.rs/mcp_http_client.rs/tool_name.rs/owned_clients.rs/shared_mcp_state.rs/wire.rs/generation.rs`）。
- 复用审计增量：`RetryWait` 双定义同语义并存（`shared.tokens.pas:51,165-168` vs `runtime.retry.pas:77,124-127`，同体 `WaitCancelMs`）；其余脱敏/tokens/路径/JSON 标量均已收敛为单源 + 薄转发（`check-duplication.sh` 守护中）。

## W2-1. 反思 + 对标：差距、问题、机会与优先级清单

| ID | 问题（证据） | 根因 | 目标形态 | 任务→验收 |
|----|--------------|------|----------|------------|
| W2-G1 | 做错：wire 传输三件全无却长期以“后继”悬置：stdio 拉起仅 `Command: string` 登记、零 `uses core.http`、无 `initialize/tools/list/call` 真握手透传。`mcp.pas:1-10` 自认；`assemble:164-379` 20 内置零 Mcp | 门禁未给 mcp 留传输口 + 通道缺口未反哺 | stdio 最小闭环先行（复用 core `TStdio/Resilient/LoopbackMcpChannel + TMcpClient`，新单元 `tools.mcp.wire`）；Streamable 进 core 反哺队列，不自研第二 HTTP 栈 | W2-T2→AW2-T2 |
| W2-G2 | 缺少：OAuth 只有纯迁移无传输：无授权 URL/令牌 HTTP/refresh 定时/持久（`Token` 纯内存）/force 驱逐/headless 门。CONTRACT §10.6:664-669 原文后继；`mcp:119-139,551-669` | 隔离正确但后继从未立项 | OAuth 传输桥（经 core `oauth.client + pkce`，`IHttpClient` 注入；`127.0.0.1:0/callback` + 随机 state + 5min + 空闲即关；pending-commit 一次落盘；refresh 互斥；单文件 `0600` + flock） | W2-T5→AW2-T5 |
| W2-G3 | 落后：询问双轨悬空，TUI 有形无接线（`keybinds:134` N/A；全仓零调用方） | Wave1 刀3 vs K6.1 各立项但桥接未立项 | elicitation→Question 单向桥（默认 handler 经 provider 单题单选问询；无 provider 沿 fail-closed；只复用 `view.approval` + Question 模态；解除 N/A 注记） | W2-T4→AW2-T4 |
| W2-G4 | 不合理：存活做成纯函数：手标 + 被动 `CoolingDown` 需轮询，无 timer/重连/超时/`resetTimeoutOnProgress`/心跳/树杀。`mcp:34-39,100-108,508-546` | 纯面未接执行面 | 存活接线（`InFlight token` 防双 spawn + `McpPollOnce` 供 tick 驱动 + `onclose→failed` + `ToolListChanged` 经 hooks + 调用三件套 + `core.process` 树杀；500ms poller 语义文档冻结，不另起常驻线程） | W2-T6→AW2-T6 |
| W2-G5 | 不足（稳定性）：7 组全局 var 无锁，多 turn 并发读写不安全；对照 `registry FMu` | 最小面先行全局单例，K122 隔离未同步 | `TMcpStore` 实例隔离（`RecursiveMutex` 短临界；纯函数零改；默认单例 deprecated 一轮；`McpClear` 语义冻结；`SetMcpStore` 注入） | W2-T1→AW2-T1 |
| W2-G6 | 不合理（模块划分）：装配链断裂 prompts only，无 `server__tool` 进 registry，`Taxonomy` 零消费，无 per-session 生命周期/代际/kill-9 恢复（`agent:954-958` 只装内置；daemon/relay 零命中） | K6.1 只立 slash 装配 | 动态装配 `RegisterMcpToolsTo`（qualified 名 + 保守 caps + `Exposure` 分层 + lane 派生 `Url非空→tlNet` 否则 `tlExec` + disabled 跳过 + 代际认领；prompts 薄映射保持） | W2-T3→AW2-T3 |
| W2-G7 | 能工作但非最佳：命名仅空/`__` 检查，无字符集/双长度帽/错误分类/raw-display 分离 | K3 只抄路由形，未抄 grok `tool_name.rs` + codex 双轨 | 命名收敛（字符集 `[A-Za-z0-9_-]` + 首字符门 + 双帽 64/256 + `AdmissionError` 四分类 + Raw/Display 双轨；`__` 仍拒不转义） | W2-T7→AW2-T7 |
| W2-G8 | 落后：diff 只比 command/url，漏 headers/timeout/env；无 `forget_server`/原子交 claim | 快照最小子集 | diff 全形（全 JSON 比 + `Added/Removed/Changed/Retained` 四表 + `forget_server` 级联清 + 按名认领代际） | W2-T7→AW2-T7 |
| W2-G9 | 落后：icon 配额抄对三数漏四门（mime/sizes/scheme/trim/空清旧；grok `servers.rs:80-176,551-557`） | 最小子集先行 | 配额全形（三数走 version 不变 + mime allow + scheme 门 + 空清旧；`AReason` 保持） | W2-T7→AW2-T7 |
| W2-G10 | 不足（完整性）：disabled 扁平平表 + 内存 + 编解码，无 stash/三层分级/落盘 | K3 只做编解码 | disabled 三层（配置 `Disabled`→登记→`Exposure`；stash 免重拉；`Export/Import` 接单文件 `0600` + flock；`McpClear` 同清） | W2-T3/W2-T7→AW2-T3/AW2-T7 |
| W2-G11 | 做错（文档）：ARCH §7“无状态机”与内存态矛盾；focused-gate 50 用例零 MCP 组；`McpClear` 不对称无注记 | 增量未回写 | 文档门测收敛（ARCH 注记 + CONTRACT 增四节指针 + TC-MCP 组 + `McpClear` 冻结） | W2-T8→AW2-T8 |
| W2-G12 | 不足（稳定性）：调用韧性缺：无分页护栏/8MB 硬顶/初始化重试分流/`initialize_deadline`/per-request timeout | K3 只记相位 | 调用韧性（分页 1000 + 重复 cursor 错 + 坏 schema 容忍；行帧 8MB 超限关传输；初始化重试仅 HTTP；三件套 timeout + reset + Cancel；SSE 退避文档冻结） | W2-T2/W2-T6→AW2-T2/AW2-T6 |
| W2-G13 | 做错（门禁）：后继被门禁卡死 + 缺口未排队（`core_denied` 无口；bridge §6.4/§6.8/§6.10 无 MCP 入口） | 队列权责清但未登记 | 门禁与反哺登记（`check-modules` 仅给 `wire/oauth` 两单元开口；bridge §6.10 队尾登记；`check-duplication` 新增唯一收敛规则） | W2-T8→AW2-T8 |
| W2-G14 | 不合理（隔离）：全局内存跨连接共享，与 per-session Runtime + K122 先例冲突；kill-9 无语义 | 全局单例先行 | 会话隔离接口（per-session 持有 + 注入；daemon 只给默认库 + 代际接口；kill-9 冻结：内存丢失可接受，真相经 `events.jsonl`） | W2-T1→AW2-T1 |
| W2-G15 | 重复实现分散：`RetryWait` 同签名同体双定义（`shared.tokens:165-168` vs `runtime.retry:124-127`），调用方分头消费（`adaptercommon:432` vs `retry:220`） | bridge §6.5 判留 code888 但未判单源 | `RetryWait` 合一（留 `shared.tokens`，`runtime.retry` 转发一行；门测钉住 nil/非正语义；不进 core，已有 `WaitCancelMs`） | W2-T6→AW2-T6 |
| W2-O1 | 超越机会：raw/display 双轨 + exposure 三级 + stash 免重拉（三家各有其一，本章三合一 + 快照只读拷贝） | — | 随 W2-T3/W2-T7 交付，注册表快照只读拷贝为超额点 | W2-T3/W2-T7→AW2-T3/AW2-T7 |
| W2-O2 | 超越机会：Pending-commit 单文件凭据 + refresh 互斥 + force 驱逐 + headless 门（三家分散，本章收敛一处 + `0600` + flock） | — | 随 W2-T5 交付 | W2-T5→AW2-T5 |
| W2-O3 | 超越机会：被动退避→`McpPollOnce` tick 驱动 + InFlight token + onclose 广播 + 退出树杀（grok poller + opencode 事件 + codex 树杀，Pascal 无常驻线程 tick 更轻） | — | 随 W2-T6 交付，`grep TThread` 零常驻线程为超额证据 | W2-T6→AW2-T6 |
| W2-O4 | 保持超越：K12/K13 纯面（SSRF 后验/TTL 缓存/溢出分流/图像五级门经 `core.image.dispatch`）已为本仓超越，不回退 | — | 本章 wire 不碰该面，W2-T2/T7 复用既有截断与门控不断言回退 | — |

借鉴/拒绝（引用不搬运，实现不 uses）：借 opencode 双传输顺序降级 + 认证即停 + 五态可操作错误 + Pending-commit（token 与 serverUrl 绑定）+ 分页护栏 + 调用三件套 + 断线即事件 + 退出杀子孙树 + 三层禁用；借 codex raw/display 双轨 + allowlist/exposure 分层 + 8MB 硬顶 + 初始化重试仅 HTTP + OAuth 刷新 owned task + 锁串行 + 错误归一 + elicitation 早到取消有界 1024；借 grok-build init 四态 + 空集不 Complete + generation 认领 + 退避 60s/600s + `Cooling/InFlight` + 仅已配置者 + OAuth 全传输（5s 发现 + `127.0.0.1:0` + 2s 轮询 + flock + IN_FLIGHT + 600s + 盘凭据三分 + headless 门）+ diff 全比 + 级联清 + 原子交 claim + 图标全门 + disabled server→set + stash + wire（组树杀 + env/header 剥离重加 + 3s 探针 + 30s startup + CancelOnDrop 3s + SSE 退避 + one-shot poller + 单槽 Inbox + 尺寸门）。拒绝 opencode Effect DI 网（Pascal 单文件 facade 无此底座）+ 注释关闭 elicitation 当设计 + 双源超时（code888 单常量 + CONTRACT 为准）；拒绝 codex `mcp__` 历史前缀与哈希改名 + 外置文案模板 + keyring 双写；拒绝 grok 整 turn veto + 调用次数配额当租户桶 + 整套 rmcp 异步运行时（只借语义，经 core 同步 facade + 已有池）。
> 明确指出：当前单机引擎 + 薄 wire 网关 + per-session 隔离分层正确（Pascal 单进程常驻 + core 传输底座；LSP stdio 同形先例），**本轮不改技术路线**，只补闭环与接线。未复用：core `agent.tools.mcp(.transport)/oauth.client/pkce/process` 现货零消费；重复：W2-G15 双 `RetryWait`；错误抽象不成立（`coremapping` 全限定防序错位、`provider.http` 窄 imports 避 TLS 链、`mcp` 无传输为门禁合规冻结，均非过度封装）；`registry` 全局垫片为过渡态（REMOVAL_IN 已声明）。

优先级：P0 = W2-T1（隔离）→ W2-T2（stdio 闭环）→ W2-T3（装配）→ W2-T4（询问桥）；P1 = W2-T5（OAuth）→ W2-T6（存活 + RetryWait 合一）→ W2-T7（命名/diff/配额/disabled 全形）；P2 = W2-T8（契约/门禁/bench）+ T2b（Streamable 反哺队列，不堵主路）。

## W2-2. 整改任务（问题→方案→验收一一对应，每刀含 12 要素）

### W2-T1 存储实例隔离 + 并发锁（W2-G5/W2-G14/W2-G11-part，P0，tools 单模块）
- 问题：7 组全局 var 无锁 + 常驻跨连接共享。
- 根因：K6.1 全局单例；K122 隔离未同步。
- 目标形态：新增 `TMcpStore = class`（`RecursiveMutex` 短临界；字段即现 7 组全局；方法为现 `Mcp*` 同名实例方法）；`CreateMcpStore/FreeMcpStore/SetMcpStore`；纯函数（`McpOAuthCan/Step/DiffConfigs/CheckIconQuota/ToolName/Split`）零改；默认单例 deprecated 转发一轮（REMOVAL_IN 下一轮）；`McpClear` 冻结返服务器数 + 不对称注记。
- 整改方案：`tools.mcp.pas` 内 1 新类 + 全 `Mcp*` 经 store 委托（签名不变行为零变）+ `server.agent SetToolsEnabled` 加可选注入 3 行（nil=默认库）。
- 涉及范围：`src/code888.tools.mcp.pas` + `tests/tools/test_tools.lpr` MCP 段 + `src/code888.server.agent.pas` 注入点；不碰 wire/transport，不改 CONTRACT 形状。
- API/架构调整：加性类 + 3 工厂/注入函数；registry/bridge 不变（同模块内聚；锁经 `core.sync` 既有边）。
- 实现顺序：Wave 1 首刀，全章前置。
- 前置依赖：R0 证据（已齐）。被 W2-T2/T3/T5/T6 依赖。
- 测试与验证：MCP 段全绿（K6.1×4 + K3×7 数不变）+ 新增双实例隔离 1（同名服务器互不可见）+ `make test-tools` 绿。
- 性能要求：锁短临界 O(1)；p99<1ms 量级；不新建 bench。
- 兼容性/迁移影响：加性；旧全局调用零改；下一轮删垫片（CONTRACT 注记）。
- 完成标准 AW2-T1：MCP 段全绿 + 隔离 1 绿 + `grep -n "^var" src/code888.tools.mcp.pas` 全局可变只剩默认单例 1 处 + docs-check 绿。

### W2-T2 stdio wire 最小闭环（W2-G1-part/W2-G12-part，P0，tools + core 现货零改）
- 问题：无真握手/调用透传；调用韧性缺。
- 根因：门禁无口 + 通道缺口未排队。
- 目标形态：新增 `src/code888.tools.mcp.wire.pas`（tools-impl 叶）：复用 `TStdioMcpChannel + TResilientMcpChannel + TLoopbackMcpChannel + TMcpClient Initialize/ListTools/CallTool`，不包第二套行协议；`McpWireConnect/ListTools/CallTool(JsonText)` + 超时/Cancel 透传 + 失败合成 error result 不抛；行帧 8MB 超限关传输（core 1MiB 先拦，本门纵深冻结）；初始化恒不重试（stdio 语义）；调用三件套（timeout 缺省 30s/上限 120s 新增 `CODE888_MCP_CALL_TIMEOUT_DEFAULT/MAX_MS` + progress 重设 deadline 文档冻结 + `Cancel` 执行前拒/超时取消沿 fetch 语义）；目录单次全量 + 1000 帽 + 超帽 marker（stdio 无 cursor，书面 N/A + 理由）。
- 整改方案：新单元 1 个（`uses agent.tools.mcp(.transport) + process + json + sync/time` 全既有边；`check-modules` 登记 `mcp.wire` + 仅 wire 单元开口）；`tools.mcp` 加薄委托 3 函数（未知/未 `IsReady`/cooling 即 fail-closed 具名）。
- 涉及范围：新单元 + `tools.mcp` 薄委托 + `tests/tools` 新增 TC-MCP-WIRE 5；不碰 HTTP/OAuth/daemon。
- API/架构调整：新增 3 委托函数；registry 加 `mcp.wire` 行；bridge §4 加已消费登记。
- 实现顺序：Wave 2 首刀（与 W2-T4 同文件串行，先本刀）。
- 前置依赖：W2-T1。T2b Streamable 为 core 队列，不堵本刀。
- 测试与验证：TC-MCP-WIRE 5 绿（含真 `cat`/假 server 往返 + 超时取消具名 + 未就绪 fail-closed）；`make test-tools` + `check-modules` 绿。
- 性能要求：本地 spawn 毫秒级；输出复用 S4 64KiB/2000 行截断。
- 兼容性/迁移影响：加性；无配置零行为（空库逐字节一致，`test_agent` 两态保持）。
- 完成标准 AW2-T2：5 新用例绿 + 既有零回归 + check-modules 绿。

### W2-T3 动态工具装配 + lane + disabled 接线（W2-G6/W2-G10-part/W2-O1-part，P0，tools + server 装配面）
- 问题：prompts only，无 tool 进 registry。
- 根因：K6.1 只立 slash 装配。
- 目标形态：新增 `RegisterMcpToolsTo(AReg: TToolRegistry; AStore: TMcpStore): Boolean`（`assemble.pas` 唯一装配入口；快照→每 `server__tool` 注册：schema 透传（无即空对象）、class 保守 `pcNet`(Url 非空)/`pcExec`(Command 非空)二选一、caps `Parallel=False/NeedsConfirm=True/IsReadOnly=False/Streamable=False/Idempotent=False`、exposure `teDirect`（disabled 跳过）、Invoke 经 wire + `McpIsDisabled` 前门 + `TruncateToolResult`；lane 派生同 class，`DeclareMcpLanes` 单源并入 `DeclarePhase3Lanes` 尾部）；prompts 薄映射保持；代际认领仅拆装变化 server。
- 整改方案：`assemble.pas` 加 2 函数 + `server.agent SetToolsEnabled` 追加 5 行（nil=默认库）+ `base.pas Taxonomy` 首次消费（`SetMeta/GetMeta`）；MCP 走 ExecInvoke 窄槽（本地语义，CONTRACT 注记）。
- 涉及范围：`assemble.pas` + `registry` 复用 + `server.agent` 5 行 + `server.commands` 注释 1 行；`tests/tools` + `test_agent` 各 +2。
- API/架构调整：新增 2 装配函数；lane 派生复用 `SetToolLane`。
- 实现顺序：Wave 3 lane A（与 W2-T7 并行，交集仅 `McpIsDisabled` 只读）。
- 前置依赖：W2-T1 + W2-T2。被 W2-T6 复用。
- 测试与验证：新 4 用例绿（注册可见/禁用跳过/代际增量/槽绑定）+ 两态保持 + 20 内置零变；`make test-tools test-server` 绿。
- 性能要求：装配 O(工具数)；`list_tools` 1000 帽超帽 marker。
- 兼容性/迁移影响：加性；空库零回归；空登记即全可见。
- 完成标准 AW2-T3：4 新用例绿 + `ListNames` 含 `server__tool` 断言绿。

### W2-T4 elicitation→Question 问询桥（W2-G3，P0，tools 单模块）
- 问题：双轨悬空，TUI N/A。
- 根因：桥接未立项。
- 目标形态：`McpElicitBridgeToQuestion`（单题 `{Header:Server, Text:Prompt, Options:[{Caption:Key}]}` 单选；选中即 `Value=Key/Cancelled=False`，拒绝/无 provider/校验失败即 `Cancelled=True`）+ `McpInstallQuestionBridge/UninstallQuestionBridge`（启动期语义同 `SetQuestionProvider`）；默认不安装（fail-closed 保持）；TUI 零新模态；`keybinds:134` N/A 解除为“经 Question 桥”。
- 整改方案：`tools.mcp` 加桥函数 3 个（纯装配无 IO）；`question.pas` 零改。
- 涉及范围：`tools.mcp` 桥段 + `keybinds` 注释 1 行 + `tests/tools` +3；不碰 TUI 视图/daemon。
- API/架构调整：加性 3 函数；registry/bridge 不变。
- 实现顺序：Wave 2 次刀（与 W2-T2 同文件串行，后本刀）。
- 前置依赖：W2-T1。
- 测试与验证：3 新用例绿（桥命中/拒绝取消/无 provider 保持）+ `TestMcpElicitFailClosed` 保持；`make test-tools` 绿。
- 性能要求：同步问询沿 Question 冻结；帽 8 题/12 选项复用。
- 兼容性/迁移影响：加性；默认行为零变（CHANGELOG 注记安装后可达）。
- 完成标准 AW2-T4：3 新用例绿 + N/A 零残留 + docs-check 绿。

### W2-T5 OAuth 传输桥（W2-G2/W2-O2，P1，tools + core 现货零改）
- 问题：纯状态机无传输。
- 根因：后继未立项。
- 目标形态：新增 `src/code888.tools.mcp.oauth.pas`（合一为回退，二选一落定后全仓引用）：`McpOAuthAuthorizeUrl/ExchangeCode/PollToken/RefreshToken` 经 `oauth.client + pkce`（`IHttpClient` 注入，fake 可测；`CODE888_MCP_OAUTH_DISCOVER_MS` 5s 走 version）；回环 `127.0.0.1:0/callback` + 32B 随机 state + 5min + 空闲即关 + state 防 CSRF + `mcpName→state` 反向索引；pending-commit（内存暂存→成功一次落盘，token 与 serverUrl 绑定）；单文件 `<base>/mcp-auth.json`（`0600` + flock；token 永不进日志）；refresh 互斥串行（`RecursiveMutex` + owned task 文档冻结）；`force` 驱逐 + `NeedsInteractiveLogin` 三分 + headless 门；状态机只被传输成功推进，语义零变。
- 整改方案：新单元 1 个（`uses oauth.client/pkce/http.client/base/fs/sync` 全既有边；仅 oauth 单元开口）；门测 fake `IHttpClient` + 回环 fake（零真网 CI）。
- 涉及范围：新单元 + `tools.mcp` 推进点 + `version` 1 常量 + `tests/tools` +5；不碰 daemon/relay。
- API/架构调整：新增 5 桥函数 + 1 常量；registry 加 oauth 行；bridge §4 登记。
- 实现顺序：Wave 4 首刀（与 W2-T6 同区串行，先本刀）。
- 前置依赖：W2-T1。
- 测试与验证：5 新用例绿（URL/state/交换 pending-commit/串行/headless）+ 旧纯机用例保持 + `check-modules` 绿；`grep -rn "client_secret\|access_token" src/code888.tools.mcp.oauth.pas` 零日志拼串（`McpAuthHeader` 外）。
- 性能要求：发现 5s/回调 5min/轮询 2s（tick 驱动不另起线程）。
- 兼容性/迁移影响：加性；无配置即 Idle；旧内存头保持同源。
- 完成标准 AW2-T5：5 新用例绿 + 旧用例零回归 + 凭据 `0600` 位断言（Windows 以 core 为准跳过注记）+ docs-check 绿。

### W2-T6 存活/退避/超时接线 + RetryWait 合一（W2-G4/W2-G12-part/W2-G15/W2-O3，P1，tools + runtime tick）
- 问题：被动退避 + 无超时 + 无心跳 + 无树杀 + `RetryWait` 双源。
- 根因：纯面未接执行面；单源未判。
- 目标形态：`InFlight{token,started}` 防双 spawn（仅已配置者可候选）+ `McpPollOnce(AStore, ANowMs)` 纯面（cooldown 跳过 + lease 惰清 + 代际重认领，供 tick 驱动，不另起线程，500ms 语义文档冻结）+ `onclose→failed + ToolListChanged` 经 hooks 既有扇出（不新增 `THookType`）+ 调用三件套（W2-T2 同口径，`InjectToolContextPerTool` 复用 `Cancel`）+ 退出 `core.process Kill` 整树（`NewProcessGroup(True)`）+ SSE 退避指数文档冻结 + `RetryWait` 合一（留 `shared.tokens`，`runtime.retry` 转发一行）。
- 整改方案：`tools.mcp` 加 `InFlight + PollOnce`（fake clock）+ `wire` 加关闭/杀树 + `runtime.ops` tick 5 行（nil store 跳过）+ `runtime.retry.pas:124-127` 改转发。
- 涉及范围：`tools.mcp` 存活段 + `mcp.wire` 关闭段 + `runtime.ops` tick + `runtime.retry` 1 行 + `tests/tools` +4 + `tests/runtime` tick 1；不改 turn FSM。
- API/架构调整：加性 3 函数 + 1 转发改；registry/bridge 不变。
- 实现顺序：Wave 4 次刀（与 W2-T5 串行，后本刀）。
- 前置依赖：W2-T1 + W2-T2。
- 测试与验证：5 新用例绿（互斥/lease/poll 跳过/杀树具名/nil 跳过）+ 旧退避/init 保持；`make test-tools test-runtime` 绿。
- 性能要求：`PollOnce` O(server 数)；tick 缺席 1 分支零加时。
- 兼容性/迁移影响：加性；无 poll 即旧被动语义。
- 完成标准 AW2-T6：5 新用例绿 + 旧用例零回归 + `grep -n "TThread\|pthread" src/code888.tools.mcp*.pas` 零常驻线程 + `grep -n "function RetryWait" src/code888.runtime.retry.pas` 仅转发 1 处。

### W2-T7 命名/diff/配额/disabled 全形（W2-G7/W2-G8/W2-G9/W2-G10-part/W2-O1-part，P1，tools 纯面）
- 问题：四面各抄子集漏全形。
- 根因：最小子集先行。
- 目标形态：命名（字符集 + 首字符门 + 双帽 64/256 + `AdmissionError` 四分类 + Raw/Display 双轨；`__` 仍拒不转义）+ diff（全 JSON 比 + 四表 + `McpForgetServer` 级联清 + 原子交 claim 文档冻结）+ 配额（mime allow + sizes 表 + scheme 门 + 空清旧，三数不变）+ disabled（三层 + stash `McpStashTools/ListStash` 免重拉 + 落盘 `<base>/mcp-disabled.json` `0600` + flock；`TMcpServerDef` 加性 `Disabled: Boolean` 缺省 False，以 `not Disabled` 派生 Enabled，行为零变）。
- 整改方案：`tools.mcp` 纯面增量（落盘经 `core.fs` 直写，与 memory 同形）+ `version` 加 2 常量（`CODE888_MCP_NAME_MAX=64/QUALIFIED_MAX=256` 走 pin 纪律）。
- 涉及范围：`tools.mcp` 四段 + `version` 2 常量 + `tests/tools` +8；不碰 wire/transport。
- API/架构调整：加性字段 1 个 + stash 4 函数 + forget 1 函数；registry/bridge 不变。
- 实现顺序：Wave 3 lane B（与 W2-T3 并行）。
- 前置依赖：W2-T1。
- 测试与验证：8 新用例绿 + 旧四面用例保持（改词即红延续）；`make test-tools` 绿。
- 性能要求：纯面 O(n)；stash 命中零 IO。
- 兼容性/迁移影响：加性；旧快照仍可比（新字段缺省 `''`）；旧 disabled 仍可导（`Decode` 宽容）。
- 完成标准 AW2-T7：8 新用例绿 + 旧字面钉住腿保持绿。

### W2-T8 契约/门禁/守卫/测量收尾（W2-G11/W2-G13，P2，docs + scripts + bench）
- 问题：ARCH/gate 过期；后继无口；无测量。
- 根因：增量未回写。
- 目标形态：CONTRACT §10.6 增四节指针（wire/OAuth/询问/存活各 5-8 行）+ ARCH §7 MCP 状态面注记 3 行 + focused-gate 新增 TC-MCP 组 30 行矩阵（wire 5 + 装配 4 + 询问 3 + OAuth 5 + 存活 5 + 全形 8，与 `test_tools` 对齐）+ `check-modules` 仅给 `wire/oauth` 两单元开口 + `check-duplication` 新增 MCP 规则组（`McpToolName` 单源 + wire 唯一收敛 + 落盘各单源）+ bridge §6.10 队尾登记 Streamable + 通用帧二选一 + bench 占位 `benchmarks/bench_mcp_wire.lpr`（Loopback 混合，编译过不卡门，结果落盘，不设阈值，`bench-slow-thresholds.txt` 零改）。
- 整改方案：4 份文档各 3-30 行 + 2 脚本各 1 规则组 + 1 bench 文件；不改 src 逻辑。
- 涉及范围：上列文档/脚本/bench；不碰 src/tests 逻辑。
- API/架构调整：无（门禁收紧 + 登记承认复用）。
- 实现顺序：Wave 5 收尾（待 W2-T1..T7 名冻结）。
- 前置依赖：W2-T1..T7 落定。
- 测试与验证：`check-modules + check-duplication + docs-check` 全绿 + 故意触发一次红（临时复刻一行即 FAIL，恢复后绿，记录于 progress）+ `bench-check` 基线绿 + `git diff -- benchmarks/bench-slow-thresholds.txt` 空。
- 性能要求：脚本秒级；bench 只记不卡。
- 兼容性/迁移影响：门禁收紧只拦新增重复，既有零改。
- 完成标准 AW2-T8：三门绿 + 触发红记录 + bench 落盘 + 阈值零改。

## W2-3. 实施顺序、依赖与并发优化（按依赖×风险×收益）

- Wave 1（并行 2 lane，文件不交）：W2-T1（`tools.mcp` 存储/锁）+ W2-T8-prep（scripts/docs/bridge 登记预备段，零 src 逻辑）。T1 为全章前置，prep 不碰 src 故可并行。重型构建 1 槽。
- Wave 2（串行 1 writer，`mcp.pas` 同文件）：W2-T2（stdio wire + 薄委托）→ W2-T4（询问桥）。中间 `make test-tools` 各绿。
- Wave 3（并行 2 lane，文件分组）：W2-T3（`assemble.pas` + `server.agent`）‖ W2-T7（`tools.mcp` 纯面 + `version`）。交集仅 `McpIsDisabled` 只读，无写冲突。尾部合流 `make test-tools test-server`。
- Wave 4（串行 1 writer，`mcp*.pas` 同区）：W2-T5（OAuth 桥）→ W2-T6（存活 + tick 5 行 + RetryWait 合一）。中间各绿。core 零改，不开 worktree。
- Wave 5（收尾串行）：W2-T8（契约/门禁/bench）→ 最终验收（R4）。T2b Streamable 反哺为独立 core lane（AGENTS §7 worktree 流），与主路并行排队、不堵验收（未到前 wire 章节标“stdio 先行、HTTP 后继”）。
- 总写并发 ≤2，读多写少；重型构建只占 1 槽；主仓直写需确认。

## W2-4. 最终验收流程（严格可执行，先落盘再下一层）

```sh
git status --porcelain && git log --oneline -5 && git worktree list
cat NEXTPAS_CORE.pin
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make check-modules
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make check-duplication
make docs-check
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make test-tools
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make test-server
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make test-runtime
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make bench-check
git status --short && git worktree list
```

- 通过条件：每步贴命令 + 通过/失败/跳过三数；失败零容忍；弱负载绿洗视为未验证（pin + 负载窗 + 重跑次数必带）。缺席态预期：wire 真 spawn 缺席项记 Skip（Loopback 覆盖），不虚构绿；在场态跑满 roundtrip。
- 既有钉住腿保持绿（`McpClear` 语义、`server__tool` 字面、改词即红腿）。
- 回滚与卫生：一次性草稿放 `/tmp`；探针放 `probes/`、单测放 `tests/`、基准放 `benchmarks/`；提交前 `git status` 清单明确；重要变更作者自行 `git commit feat(tools): …`；分支删除等待用户确认，不自行 `git worktree remove`。core Streamable lane 另守 AGENTS §7。
- 文档同步：实现落 tools，对应 CONTRACT §10.6 + ARCH §7 + focused-gate TC-MCP 同批绿（本章 W2-T8 收敛）。

## W2-5. 三轮审查记录（落盘前已执行，受影响部分已修复；最终只留终版） + 并发优化

- 完整性审查：W2-G1..G15 + W2-O1..O4 全对 W2-T1..T8（T1 覆 G5/G14/G11-part、T2 覆 G1-part/G12-part、T3 覆 G6/G10-part/O1-part、T4 覆 G3、T5 覆 G2/O2、T6 覆 G4/G12-part/G15/O3、T7 覆 G7/G8/G9/G10-part/O1-part、T8 覆 G11/G13；O4 为保持项不建任务）。初稿遗漏已修复：① OAuth force/headless 无归属（现归 T5）；② 退出树杀无归属（现归 T6）；③ stash/级联清无归属（现归 T7）；④ 门禁开口无归属（现归 T8）；⑤ Streamable 悬空（现归 T2b 队列）；⑥ ARCH 矛盾无归属（现归 T8）；⑦ RetryWait 双源无归属（现归 T6，本章新增 W2-G15）；⑧ K12/K13 保持项无归属（现归 O4 书面保持，不建任务）；⑨ 新章节 R-前缀与既有重构收官 R-章节冲突（现全章改 W2-前缀，旧 R-G/R-T 零触碰）。
- 一致性审查：初稿 T2 直连 `core.http`（与 `core_denied` + fetch 唯一收敛冲突）→ 改复用 `agent.tools.mcp.transport` + wire 独立开口；初稿 T3 给 `pcRead`（与网关可写冲突）→ 改 Url/Command 派生保守二选 + 全 NeedsConfirm；初稿 T4 新建 TUI 模态（与一次一模块冲突）→ 改复用 `view.approval`；初稿 T5 双写 keyring（与无 keyring 前置冲突）→ 改单文件 `0600` + flock；初稿 T6 常驻线程（与 tick 驱动冲突）→ 改 `McpPollOnce`；初稿 T7 用 `Enabled` 加性（与零值翻转冲突）→ 改 `Disabled` 缺省 False 派生。无过度设计（deferred exposure/语音网关/QUIC/DB 落盘书面后移）；锁序无新交叉（store 锁 + registry 锁不同时持有，wire 不持锁回调，flock 叶锁）。
- 可执行性审查：每任务修改对象到文件/函数级；验证命令均为现存 `Makefile/scripts` 目标；完成标准均为可断言谓词（用例数 + grep 零残留 + 阈值零改 + Skip 语义）；无无法验收项（真网/真 server 缺席记 Skip，Loopback 覆盖；core 缺面只登记不开 worktree，主路零 core 改）。T2b 有独立验收（worktree 自测 + 干净合 + 清理），不堵 W2-4。
- 并发优化：Wave 1 双并行（src vs scripts/docs）；Wave 2/4 同文件串行单 writer 合批；Wave 3 双并行（`assemble` vs `mcp` 纯面，只读交集）；Wave 5 串行收尾。总写并发 ≤2，重型构建 1 槽。

## W2-6 执行偏离记录（目标范围内修订，语义零变）

- D1 问询桥宿主由 `tools.mcp` 改为 `tools.assemble`：base 层禁依赖 question impl（`wstools_denied` tools-base 内聚），桥语义与 W2-T4 目标形态逐字一致；`question.pas` 加性 `GetQuestionProvider` 取数口（零行为变）。
- D2 关闭广播落为 `assemble.McpCloseAndBroadcast`：wire 保持纯传输不碰 hooks，`NoteClosed` 语义零变；经 `htWorkspaceEvent` kind `ToolListChanged` 既有扇出，无新 `THookType`。
- D3 `McpOAuthExchangeCode` 否决判定后移至 `OAuthGotCode` 之后：denied 体亦推进至 failed（修 denied 恒停 authpending 的状态机 bug）；传输失败仍零推进，“成功才推进”不变。
- D4 `DeclareMcpLanes` 补 disabled 跳过：与 `RegisterMcpToolsTo` 注册循环对称（未知名不设 lane）。
- 门测 +9（双 store 隔离 1 + 桥安装 3 + 关闭广播 1 + 全形 2 + lane 跳过 1 + OAuth fake 全程 1），focused-gate TC-MCP 同批 +9 行；`check-modules`/`check-duplication` 零新增规则（既有规则全绿）。
- D5 网关真传输（skeptic 轮）：`McpGatewayExec` 由 pending 占位改为真调用 `McpWireCallTool`（disabled 双门保持；`args`/`arguments` 透传、`{}` 缺省；成功 `MakeToolResultOkJson` + 截断，失败具名 fail-closed）；新增 `TC-MCP-WIRE-006 gateway calls wire`（Loopback connect + init Complete + ready 后注册调用成功 Ok）。旧 `TC-MCP-WIRE-004` stub 语义保持（未连接即 fail-closed 截断）。
- D6 OAuth 凭据绑定（skeptic 轮）：`BuildAuthJson` 绑定 `server + token_url + access_token + refresh_token`（token 端体解析，缺字段存空串不伪造）；交换/刷新两路同源；fake 全程新增断言（`server`/`token_url`/`access_token` + 刷新后新双 token）。
- D7 skeptic 取证收敛（本轮，零语义变）：网关真调 + OAuth 绑定 + w2 日志 + bench 全绿 + 计数对账五项一次闭环。证据落 `{SCRATCH}`（`w2-wire.log` 355 行/`w2-oauth.log` 368 行/`w2-ask-live.log` 582 行/`w2-gates.log`/`w2-bench.log` 215K）：`test_tools` 三跑皆 `316 passed, 0 failed, 0 skipped`（HEAD 基线 275 + 本轮新增 41 = 316；276 系审计树 `2026-10-14-3d0a2542` 旧总数 stale，非本树口径）；`FULL=1 make bench-check` BENCH_RC=0（`全部断言通过` ×5，WARN 仅 20% 退化可见非 FAIL；`bench_relay_stats` 缺失根因为 clean 清 bin 留指纹，pin 路径重建后 shape-only 放行）；`bench_mcp_wire` Loopback `iters=50 elapsed_ms=2`；`check-core-pin` PASS（`NEXTPAS_CORE=…/corepin-d50572/core @ d50572`，注意 worktree 根为 nextPas 仓根，core 在 `core/` 子目录）；`check-modules`/`check-duplication` 全绿；生产代码零 token 落日志（grep 无命中）。`focused-gate.md:347` 总数 `241/0/0` 同步为 `316/0/0`。
- D8 补刀收敛（2026-10-14，目标范围内修订，语义收紧）：独立五路审查一次闭环。修复：`WriteAuthFile` 先 `Chmod 0600` 后写（锁内全程，缩 umask 窗口）+ 交换/刷新落盘失败回 `Idle` 报 `persist failed`（成功含持久化；refresh-denied 仍保持 Ready 不对称钉死）；`McpOAuthAuthorizeUrl` 回环死分支清理（空 redirect 恒 fail-closed，`kMcpOAuthLoopback` 仅文档显式调用形）。加测 8（网关 disabled/空参、clamp 值域、取消 pre-flight、8MB 帧卫、`PollOnce` 计数、refresh-denied、persist-failure；`test_tools` 316→324，去重脚本机械校验双副本逐字节一致后删第二份，注册 324 行单份）；去重事故：同轮两次插入致 8 过程双体 + 注册双行，编译 16 错，机械脚本删第二份后一次编过。文档：CONTRACT（schema 恒 `{}`、`teDirect` 注 `RegisterExecInvoke` 缺省、落盘失败语义、0600 先后 order、`PollOnce` 去代际重认领、E3 六→七）+ focused-gate（TC-MCP 描述名对齐注册 + 324/0/0）+ ROADMAP 本轮行。证据：`{SCRATCH}/w2-*.log`（scratch 回收后重捕；pin 改走耐久 `~/projects/nextPas/.worktrees/code888-latest-main-20261013/core @ d50572`）；红触发：clamp 断言改错值即红，还原即绿（见本轮验证收敛）。延期（书面，不在本轮）：R1 wire UAF（单线程假设下安全）、R3 Flight 无 lease、R4 `SplitCommand` 无引号、R5 disabled 只存一层、R6 回写竞态、R7 Close 持锁杀——均目标外，加测已钉 fail-closed 行为，结构改动另刀。

## 附录 W2-A 三仓锚点（引用不搬运）

- opencode：`packages/core/src/mcp/index.ts:38-80,269-356,441-473,531-609,641-659` + `catalog.ts` + `oauth-provider.ts` + `oauth-callback.ts` + `auth.ts` + `permission/index.ts:204-219`（双传输降级 + 认证即停 + 五态 + Pending-commit + 分页护栏 + 三件套 + 断线事件 + 树杀 + 三层禁用）。
- codex：`codex-rs/rmcp-client/` 全族（`bounded_stdio_transport.rs` 8MB + `stdio_server_launcher.rs` + `streamable_http_retry.rs [250,1000]` + `http_client_adapter.rs` + `oauth/*` + `elicitation_client_service.rs MAX_EARLY 1024`）+ `core/src/mcp.rs/mcp_tool_call.rs/mcp_tool_exposure.rs/tools/approvals.rs/elicitation.rs` + `codex-mcp/src/tools.rs`（raw/display + `namespace__name` ≤128B）。
- grok-build：`crates/codegen/xai-grok-mcp/src/servers.rs:80-176,219-344,454-458,551-557,634-636,700-789,923-999,1466-1531,4421-4515` + `tool_name.rs:1-115` + `oauth.rs` + `auth_status.rs` + `generation.rs` + `shared_mcp_state.rs` + `liveness.rs` + `elicitation.rs` + `mcp_http_client.rs`（init 四态 + 命名全形 + 退避 60s/600s + OAuth 全传输 + diff/图标/disabled 全形 + wire/liveness/elicitation）。
- 本仓冻结：`docs/tools/CONTRACT.md §10.6/§14` + `docs/tools/ARCHITECTURE.md §7` + `docs/module-registry.md` tools 行 + `docs/nextpas-core-bridge.md §4-§6` + `docs/reference-codebases.md` 三仓行。

## 附录 W2-B 不确定项（明确标记，非事实）

- core `oauth.pkce` verifier/challenge 生成器是否已导出 `[未验证]`（只读 `Sign/VerifyOAuthState`，开工前再核全文）。
- `CommandsForRoot` 与 grok `register_erased` 对应关系 `[不确定]`。
- opencode 文件改动自动热更 `[不确定]`（未找到，归 N/A）。
- grok image crate 全貌 `[未读]`（K13 超越声明以 `core.image.dispatch` + fixture 为准）。
- 全量 `make test` 与 bench 三口径本轮 `[未重跑]`（开工即落盘 Plan，重型验证随 W2-3 波次执行）。

本章为 MCP最小可用闭环最终版本，无其他已知遗漏、冲突或无法执行项，可直接按波执行。
- 卫生：草稿放 `/tmp`；探针 `probes/`、e2e `e2e/`、单测 `tests/`、基准 `benchmarks/`；提交前 `git status` 清单明确；重要变更作者自行 `git commit feat(tui): …`；分支删除等确认，不自行 `git worktree remove`。
- 文档同步：实现落 `tui`，CONTRACT + focused-gate + TREE/SESSION-TREE 同批绿（D-T6 收敛）。

## D6. 三轮审查记录（落盘前已执行，受影响部分已修复；最终只留终版）+ 并发优化

- 完整性审查：D-G1..G22 + D-O1 逐行对 D-T1..T7（D-G9/G21 CLOSED 注明不派任务；G12 核心绿/剩余分工注明）。初稿遗漏已修复：① 左树规格句剩余（归 D-T4）；② `Backspace/Summary/FormatTokens` `[未验证]` carry 分支（归 D-T4 复核定）；③ PTY 双写分工（D-T5 先写，D-T6 只复核）；④ P3-bptui 同改串行（归 D-T6）；⑤ 全捕 `[复核后定]` 不悬空（归 D-T2）。
- 一致性审查：teardown 刷盘与 Guard 纯终端语义一致（Guard 不动）；合并限同桶 + 残余 TOCTOU 冻结；turn 兜底与 diff-sync 一致；空槽修订 CONTRACT §26；`CrossJumpToSel` 诚实保持；同步保持与拒线程一致；左树只入口键（§4 只读）；D-T5 拆 a/b；D-T6 先 grep 定 docs-only；D-T7 不动 `session.core`（主模块恒 tui）。无过度设计（真 FTS/引用型/真 handler/OT 合并书面拒）；单 UI 线程无新锁序。
- 可执行性审查：文件名全 `src/` 全路径 + 符号锚（禁硬行号）；`SessionExportDiffRowText(s)` 实名；`1e6` 四处实证；互链规则给草案（文件 + 正则 + 触发示例）；TC 编号 + gap 文案 + S41 大纲 + 对照表表头已给；二选一预裁决单分支（合并/全捕/不落盘/迁移完成/冻结）；口令含 pin-rev、`FULL=1`、退出码、2 跳 + 触发红。命令均为现存目标。
- 并发优化：Wave 0（D-T6 草稿 ∥ D-T4）；Wave 1（D-T1 ∥ D-T3）；Wave 2（D-T2 ∥ D-T5a→b）；Wave 3（D-T6 合入先合 ∥ D-T7 追加）。总写 ≤2，重型 1 槽，读多写少。

## 附录 D-A 不确定项（标 `[未验证]`，不得当事实）

- `session.tree.pas:459` `Backspace` 体、`tree.pas Summary LLimit<5` 兜底、`FormatTokensCompact` 调用现状今日只见符号未逐行复核，D-T4 落盘时复核定分支，不预断。
- `WriteAtomic` fsync/rename 语义 `[未验证]`，按既有语义 + 空恢复处理，core 补面只记候选。
- `RECENT_MAX` 值与 `PumpTail` 频率 `[未验证]`，以符号名复核，不预设数字。
- cells 全捕 `[复核后定]`（若故意收窄转书面声明）。
- 全量 `make test` 与 bench `[未重跑]`（槽位纪律延后，收尾为准）。

本章为差分最终版本，无其他已知遗漏、冲突或无法执行项，可直接按波执行。

# E-EDITOR 生产级TUI代码编辑器整改Plan（现行单源 · 2026-10-16）

> 目标：code888 拥有完整的高性能代码编辑器产品面（文件打开/编辑/保存 + 生产级TUI高亮/编辑/渲染），渲染与交互性能超越 grok-build。
> 方法：基于事实的深度反思与三仓对照择优（grok-build 性能/UI 锚 + codex + opencode），结合 Pascal + nextpas.core 底座确定最佳形态，不照抄。
> 主模块恒为 `tui`（一次主攻一个模块；CONTRACT → 实现 → `tests/tui` 门测绿 → 下一模块）。底层能力 100% 来自 `nextpas.core.*`，禁止第二套编辑器引擎；core 缺口走反哺（先 `git worktree add` 新 worktree，在里面完成 + 自测 → 安全合并回 core main → 清理 worktree；禁止直接改 core main 工作树）。
> 本章是编辑器方向现行单源，执行只认本章；前任各章保持不动，历史以 `git log -- docs/remediation.md` 为准。

## E0. 基线事实（2026-10-16 只读证据，不猜）

- code888 现状：无生产级文件编辑器。编辑内核不在 code888 自研，全部借 `core.tui.widget.input_editor.IInputEditor`（持有者 `src/code888.tui.session.pas:413-417`；借用者 `session.keyroute/frame/paste/completion/pickerctl/composer/input`；渲染单源 `session.composer.pas:30-56`；键映射 `tui.input.pas:60-134` 字符/退格/移动/删除让位 core；`tui.settings.pas:158` `tui.editor.vim` 仅注册文档键，无 Vim 实现）。
- 高亮现状：`src/code888.tui.syntax.pas:20-56` `TTuiTokenKind(7)/TTuiToken/TTuiTokenArray/TLangId(8)`，内置 diff/shell/json/yaml/pascal/python，无 C 绑定；`TokenizeLine` 行级，跨行字符串不做（`:50`）；消费侧 `render.pas:40-50,185,746,940,1270,1329` 256 槽行 tokenize 缓存 + G11 span-index/fence-resume。
- 渲染现状：`render.pas:1-80` S5 流式增量渲染器（稳定前缀 + 变化行走 `SetString` + 下游单行 diff，对齐 codex stable prefix）；`scrollback.projection` 单源 + layout 二分 + viewport；`dirty.pas` QWord fast-path + `TTuiDirtySet` 全高度权威；`blockrender.pas:81-96,144,201` 显式注入 `DispatchBlockIn`。
- 文件面现状：`tui.filepane.pas` + `session.filepane.pas` 为右栏文件窗（文件树/预览封顶/变更聚合/可视拍平/根指纹/行区间纯面 + 控制器组合面），只读预览，不可编辑；无文件 buffer/保存/脏态/编码/CRLF/二进制门。
- CONTRACT 明示后移（`docs/tui/CONTRACT.md:122-130` §4.2）：Vim mode 全套、`@` 文件引用完整、`外部编辑器`、`完整 IDE 级 LSP 内嵌编辑器`、`图形 diff`、`插件/skills 动态 slash` 仍后移（其中 `@` 一期文件词 + slash 注册表已部分交付，以后节为准）。
- 性能基线（`docs/tui/PERFORMANCE.md:60-71,118-120` 2026-08-09 本机 120×40；G11/G26/U8 回写）：打字帧 2.08µs（62×超 grok 129.73µs）、全屏 67.5µs（2.1×超 grok 141.8µs）、10 万行视口 155µs（100×余量）、追加吞吐 3100 万 token/s（300×超）、ANSI 12-19MB/s 达标、ThemeValidate 394µs（5.07×超 2000µs）；空闲 CPU 0.07%→复核 0.000%（`check-idle-cpu`）；bench `benchmarks/tui/bench_tui.lpr:90-103` 硬门 DELTA_10K≤50ms/COMPLETE_2000≤30ms/VIEWPORT_200R≤16ms/SELHASH≤1 + 相对 t00 退化≥10% fail；29 Adds（基础12+B134 4+t18b 3+Layout1+Wave5a4+FH-G5）。
- 口径边界（PERFORMANCE §4.1 K4.3 + §4.4）：以上对比为等价渲染路径同机对比，非完整 App 全链路；完整 App 全链路（事件循环 + 业务装配 + 端到端输入→渲染延迟）未与 grok-build 同条件对比，方法已立（同机 + 同屏 + 同编译级 + 真 pty + 同一输入脚本 + ≥5 轮中位数），数字 `[未验证]`。
- 门测基线：`tests/tui/test_runner.lpr:14-29` 30 二进制套件 + 3 编译 helpers；规范 59 = 设计50 + 模态9（`focused-gate.md:509-510`）；缺口矩阵 `test-gap-matrix.md:1-33`；ROADMAP §8 为测试数唯一权威（约 650 条流水，未逐行复核现行值）。
- 结构基线：`session.pas` 约 2540 行 / `session.view.*` 3674 行 16+1 seam / `runtimeport.pas` 1656 行 / `cells.pas` 803 行（过程快照，以 `wc -l` 为准）；`src` 内 thin-forward/COMPAT 约 137 处命中（下一 Phase/`0.2.0`/`t18b` 移除）。
- RTL/重复基线：`uses SysUtils/Classes/SyncObjs/Contnrs` 精确 grep src 全仓零命中；但裸 `LowerCase/IntToHex/System.Copy/System.Length` 广泛（src 全仓 178+ 处；`syntax.pas:85,112-113` 等）；`theme.pas:172-173,1156,1185` 明示禁 `SysUtils.IntToHex/LowerCase` 改用 core `tui.color.ColorToHex`/手写归一，可作合规范例；`TuiUcsToUtf8` 书面保留（与 core `UTF8EncodeToStr` 非等价：非法码点 `?` vs `''`，`input.pas:10-12` + CONTRACT G15-3）。
- core 底座（sibling `~/projects/nextPas/core` 只读；core 跟随最新 main，不锁 rev：`NEXTPAS_CORE.rev` 只记录最近一次全量验证 rev/date（口径见 bridge §2.4））：`tui.ext` 唯一推荐入口；`tui.full` 冻结迁移垫片（含 InputEditor/DiffView/Markdown/VirtualList/CommandPalette/Syntax/Toast 等 30+ advanced）；Cell packed 40B + Style 16B + Buffer 单块连续 + `DiffInto`（`DIFF_CAPACITY_LIMIT=2×area`）+ 脏行位图 + `TextSpanWriteRow` 单源；`IInputEditor` 单 caret + undo/redo + 选区 + `SetHighlighter` 经 `TSyntaxDoc` 联动；`IHighlighter.TokenizeLine(StateIn→StateOut)` + Pascal/Json/Toml + `TSyntaxDoc` 懒 token 化（`EnsureCleanTo` 默认 2000）+ `TSyntaxView` 纯 viewport 渲染；Markdown `SetSource` Render 时重解析（无增量）；`TScrollViewState.ScrollToBottom/EnsureVisible` 手动调用（无 stick 状态）；`TVirtualList` provider 单串（无可变行高）；多光标/折叠/括号匹配/IME 组合输入缺席；`TFrameBudget` ns 单源 + `ShouldDegrade`；bench `DiffInto` 200×50 脏10行 46.6µs / 全同 26.3µs / 120×40 全渲染 ~155µs / 解析 44-50ns/event。
- 三仓对照（只读对照仓源码，实现不 `uses`；性能/UI 维度锚 grok-build）：
  - grok-build（Rust；`crates/codegen/xai-grok-pager*` + `xai-ratatui-textarea` + `xai-ratatui-inline`）：`EditBuffer{text,cursor_byte,identity,generation}` + `EditPlan{replaced_byte_range,replacement,removed_text,cursor_byte,affinity,source_identity,source_generation}` + `validate_plan(StalePlan/InvalidRange/RemovedTextMismatch/InvalidCursor)` + `apply_validated_plan→EditDelta{replaced,inserted}+EditOutcome`；字形感知 `GraphemeCursor` + atomic 不可分 ranges；单行视口左预算；`TextArea` 包 buffer + wrap_cache + UndoState（stack/redo/100 深/Insert/Delete/Kill/Element/Replace 分批 + ws 边界断批 + group）+ selection + ClipboardProvider + ClickTracker 500ms + scrollbar + tab 4；两阶段 Edit 高亮（首屏 hunk-only 同步 + off-thread syntect 至末 hunk 行 + byte/line 双帽 + 单 `edit-hl` 线程 + mpsc + drain_coalesced entry latest-wins + `job_id+path+theme` 三校验 + 断连全回退）；渲染管线 parse→wrap→BlockOutput→EntryRenderer→`render_scrolled_entries_with_scratch`→`flush(diff O(changed))`（1-3 跨帧缓存，4-5 每帧；热路径 EntryRenderer + scratch 拷 + flush；自承 `Cell::clone_from` 逐 cell 拷为优化缺口）；wrap 指针切片 + 单调 cursor 切 span `O(rows+spans)`；table 永不 wrap；`SafeBuf` 越界跳写；bidi 默认关；`draw` 绕 `try_draw` + CursorState 去重 + DEC2026 + idle 零字节 + writer 独立线程单生产者序列；主题/外观线程局域 + 原子缓存 + prime；bench setup 排除只测帧 + skip vs rebuild 对比；外部编辑器 `$VISUAL>$EDITOR>vi` + 4MiB 帽 + 0600 + Drop 删 + stale/non-UTF8/超限/非零退出保留原稿。
  - codex（`codex-rs/tui/`；ratatui 0.30.2 + syntect + two_face + diffy + nucleo fork）：无内嵌 code editor（外部编辑器：`VISUAL>EDITOR` + shlex/winsplit + `codex_home/editor/*.md` + 目录不可写 + 拒 symlink + 继承 stdio + 非零退出报错）；高亮 5 进程单例 + `MAX_HIGHLIGHT_BYTES=512KB/LINES=10000/LINE_BYTES=4KiB` 超限回落纯文本 + `StreamingCodeHighlighter` fence 流式增量；Diff 真源 `FileChange{Add,Delete,Update(unified_diff)}` + `git diff --no-textconv --no-ext-diff --submodule=short`（tracked + untracked；禁外部 helper；exit 1 有差异 vs 2 报错）+ hunk 整块预高亮（块内保跨行状态，跨 hunk 不保；大 patch 跳高亮）+ 明暗两套调色；Composer 自研 TextArea（Vim Insert/Normal + 撤销快照 + PasteBurst retro-capture + 大粘贴占位 + pending_pastes 提交展开 + `!` 字面 + 引用续行 + slash 原子 + mention `@`统一弹窗 + draft 快照合并）；快照 1380 `*.snap`。
  - opencode（`packages/tui/src/`；Solid + `@opentui/core` + tree-sitter）：无内嵌 editor（`openEditor` 缺 `VISUAL||EDITOR` 直接返回非报错 + tmp 落种 + suspend + clear + inherit + 非零抛 + finally 删 + resume；IDE 选择 Claude lock ws JSON-RPC 指数退避 ≤10s + Zed sqlite 只读轮询 1s + byte→行列换算 + 全归一 empty/unavailable）；Prompt `PromptInfo{text,files,agents,skills,pasted}` + extmarks 虚拟 + 双向对齐 + 粘贴队列串行 + 图片 data URI + shell/normal 双模式 + 草稿 per-session + Keymap 全注册；Diff `splitPatchHunks(@@)` + `splitAddedPatch` 纯新增按行切 + 小 patch 单 `DiffRenderable` + `>3000` 行虚拟化（128/chunk，视口±1，占位盒，整文件一次 `highlightOnce` 再切片分发）+ 全功能 VCS 浏览器（branch/committed/working/turn 四源 + base 记忆 + 树/单/split-unified + reviewed 计数 + hunk/文件跳转 + context 12）；失败吞回落（UX 文案）。
- 架构根本性判断：单机常驻 + `nextpas.core.tui` 唯一呈现底座 + code888 只做 agent 语义粘合的分层正确（D3/D10/D27），**不改技术路线**；当前缺的是文件编辑产品面 + 高亮深度 + 异步 worker + 全链路证据，不是缺终端框架。

## E1. 问题—根因—目标总表（全部有行级证据，每行必有任务与验收）

| ID | 问题（证据） | 根因 | 目标形态 | 任务→验收 |
|----|--------------|------|----------|------------|
| E-G1 | 无生产级文件编辑器：composer 经 core `IInputEditor` 只覆盖输入框；`filepane` 只读预览不可编辑；CONTRACT §4.2 明示后移外部编辑器/完整 LSP 内嵌编辑器/Vim（`CONTRACT.md:122-130`） | 编辑器内核正确下沉 core，但文件编辑产品面未立项；`filepane` 纯面先行 | 文件编辑产品面落地：打开/脏态/保存/编码/CRLF/二进制门/只读预览→可编辑切换/外部编辑器回退；内核仍经 core（默认 `tui.ext`，按需 `tui.full`），禁 `code888.tui.engine` | E-T1→A-E1 |
| E-G2 | 高亮弱：7 kinds/8 langs/行级/跨行字符串不做（`syntax.pas:50,200`）；code888 自持 `TokenizeLine` + 256 槽缓存，未用 core `TSyntaxDoc/TSyntaxView/IHighlighter` 文档模型 | 行级轻量先行正确，但文档模型与增量面缺失；与 core 存在双实现风险 | 高亮两阶段：首屏同步行级（既有语义保持）+ 文档域异步升级（经 core `TSyntaxDoc` + `IHighlighter`，`job_id+path+theme` 三校验 + byte/line 双帽 + 超限回落纯文本）；语言至少覆盖 diff/shell/json/yaml/toml/pascal/python/markdown-fence（一期），跨行状态块内保持、跨块不保（借 codex hunk 块策略） | E-T2→A-E2 |
| E-G3 | 全链路证据缺：等价路径超 grok 有数，但完整 App 全链路同条件对比 `[未验证]`（PERFORMANCE §4.4 只有方法无数字）；token 缓存 256 + span 上限 4096 回落路径未量 | 关闸范围=渲染/解析管线，先行正确；全链路口径后立 | 全链路基准落地：同机 + 同屏 120×40 + 同编译级 + 真 pty + 同一输入脚本（复用 `tests/tui/pty/*.yaml` 同名场景）+ ≥5 轮中位数；新增大文件/高亮 worker/打字延迟三行，回写 PERFORMANCE §4.4（未达 5 轮即标 `[未验证]`，不虚构） | E-T3→A-E3 |
| E-G4 | 编辑响应性缺：无 `EditPlan+generation+validate` 防 stale、无 `EditDelta` 增量返回、无 atomic 不可分区（@/paste chips）、无分组 undo（grok 100 深 + ws 断批 + group）、无大粘贴占位 + 待展开、无后台高亮 worker（drain 合并 + latest-wins） | composer 直达 core 单步语义先行；异步/协作/大粘贴面未设计 | 编辑缝落地：plan 生成→校验（Stale/Range/Mismatch/Cursor 四错）→应用返回 delta；atomic 范围膨胀到边界；undo 按 Insert/Delete/Kill/Element/Replace 分批 + ws 断批 + group；大粘贴占位 + 提交展开；高亮 worker 单线程 + 入口合并 + 三校验（借 grok 形，经 core 线程/定时面，不自建第二套线程池语义） | E-T4→A-E4 |
| E-G5 | 编辑器 UX 缺：多光标/缓冲折叠/括号匹配/词对象（除移动外）/IME 组合/可变行高虚拟列表/Markdown 围栏 + Highlighter 一站式/tail-stick 自动跟随/Markdown 增量重解析缺席（core 只读审计 + CONTRACT §24-§36 defer/GQ1-GQ5/XQ 队列） | 通用能力缺口未反哺；code888 禁第二套实现正确冻结 | 缺口分两路：core 通用面（T1 Markdown 围栏集成/T2 tail-stick/T3 IME·宽字符/折叠/多光标/括号/可变行高/增量解析）按 bridge §6.1-§6.3 排队反哺（本轮只登记 +  existence 审计，不开 worktree）；code888 只做薄适配（snapshot→行模型、slash→effect、工具卡片组合保持） | E-T5→A-E5 |
| E-G6 | 结构债：`session.pas` 约 2540 行 + `session.view.*` 3674 行 16+1 seam + `runtimeport` 1656 + `cells` 803；COMPAT/thin-forward 约 137 处（`REMOVAL_IN 0.2.0`）；新编辑器面若再散入会话核会放大中枢 | 按模块开发 + 白名单/sunset  discipline 已冻，但编辑器装配点未定 | 编辑器面独立单元：`tui.editor.*`（buffer 装配/高亮装配/文件会话/保存/外部编辑器回退/键路纯判据），会话核只做装配 + 转发；新代码直用子域；COMPAT 不新增，只减少；`check-modules` 白名单同步登记 | E-T6→A-E6 |
| E-G7 | 正确性债：裸 `System.*` 178+ 处（`syntax.pas:85,112-113` 等）vs `theme.pas` 合规 exemplar；`TuiUcsToUtf8` vs core 非等价保留（`?` vs `''`）；`check-duplication/check-modules` 本轮未重跑 `[未验证]` | 便利直调残留；等价面未裁决；重型验证按分级纪律延后 | 裁决 + 收敛：`System.LowerCase/IntToHex` 走 core `text.conv`/`tui.color.ColorToHex`（`theme.pas` 同形）；`TuiUcsToUtf8` 留存须经 G15 等价审计（有则委托，无则立项，反哺队列 GQ5）；新增 `check-duplication` 编辑器规则（第二套 buffer/highlight/线程池三禁）；`check-modules` 白名单同步 | E-T6→A-E6 |
| E-G8 | 门测/基准缺：`test_syntax` 行级 only；无文件保存/脏态/编码/大文件 worker/输入延迟门；`bench_tui` 29 Adds 无大文件高亮/worker/打字延迟 pty 链行；PTY 45 场景无文件编辑场景 | 先行门测覆盖会话/渲染/补全正确，但编辑器面未立项 | 门测 + 基准补齐：`test_editor`（plan/validate/delta/atomic/undo/粘贴占位/保存脏态/编码门）+ `test_syntax` 扩展（围栏/跨行块内/超限回落）+ `bench_tui` 加大文件高亮 + worker 到达 + 打字 pty 延迟三行（编译过；阈值按 K121 生成器初值 ×5，不收紧旧阈）；PTY 加文件编辑三场景（打开/大粘贴/超限回落逐字节） | E-T7→A-E7 |

借鉴/拒绝（增量视角，三仓复核 2026-10-16，引用不搬运）：借 grok `EditPlan+generation+validate` + atomic + 分组 undo + 两阶段高亮（首屏同步 + worker 文件域升级 + 三校验）+ wrap 指针切片 `O(rows+spans)` + `SafeBuf` + 线程局域/原子主题缓存 + bench setup 排除只测帧 + skip vs rebuild 对比 + 外部编辑器 0600/4MiB/失败保留原稿；借 codex syntect 三帽（512KB/10000 行/4KiB）+ 流式 fence 增量 + hunk 块内保状态 + 大 patch 跳高亮 + 大粘贴占位 + PasteBurst 思想（Pascal 侧按 core 事件语义重定，不照搬 retro-capture）；借 opencode 整文件一次 `highlightOnce` 再切片分发 + `>3000` 行虚拟化（128/chunk，视口±1）+ Prompt/extmarks 双向对齐 + 粘贴队列串行 + Keymap 全注册。拒绝 grok `syntect` 全文件行状态机不可并行 + `.tmTheme` 内嵌 + `Cell::clone_from` 逐 cell 拷（已标缺口，新实现做行块拷/脏矩形）+ table 永不 wrap（按 code888 视口策略另定）+ bidi 默认接管（终端已做则保持关）+ `portable-pty` + 自研 VTE 行仿真（经 core facade 补齐，不在 app 直调）；拒绝 codex `VISUAL>EDITOR` 目录不可写/symlink 拒等沙箱形状照抄（按 code888 安全基线重定）+ 与执行审批同模态（review 已拒）；拒绝 opencode React 超链接当终端 OSC8 引用 + SQLite 无界总线 + Effect 纤程（本仓单 UI 线程 + fail-closed 保持）。超越机会（合理范围）：结构上帧成本 ∝ 脏行数（行级 diff 入口）+ 视口化 scrollback（滚动不扫全文）+ 稳定前缀 + 空帧零成本 + 主题极性安全量化 + 本地闭环可告警计数思想复用到编辑器（plan/undo/高亮 worker 三权分立门测钉住），三家无同形组合即超越（不冒进真多光标协同，真协同列后继）。

## E2. 整改任务（问题→方案→验收一一对应）

### E-T1 文件编辑产品面（E-G1，P0，主面）
- 问题：无文件打开/编辑/保存产品面；`filepane` 只读。
- 根因：内核在 core，产品面未立项。
- 目标形态：`tui.editor.*` 新面：打开（经 workspace 只读发现 + bridge `ListDir` 回调复用，不直连 `workspace.git` 写路径）→ buffer（经 core `IInputEditor`，多行/undo/选区复用，不自建）→ 脏态（内存 dirty + 保存 diff + `WriteAtomic` 经 core fs）→ 编码（UTF-8 唯一，BOM/CRLF/NUL/二进制门：NUL/超帽/坏 UTF-8 回占位 fail-closed）→ 保存（原子写 + 失败不丢 buffer + `LastErrorCode/Text` 可诊断）→ 外部编辑器回退（`$VISUAL>$EDITOR>vi` + shlex 切分 + 4MiB 帽 + 0600 种子 + Drop 删 + stale/non-UTF8/超限/非零退出保留原稿，借 grok 语义按安全基线重定）→ 只读预览→可编辑切换（`filepane` 预览封顶保持，编辑态走新 buffer）。
- 方案：新增 `code888.tui.editor.*`（buffer 装配/文件会话/保存纯判据/外部回退/键路纯判据）；会话核只装配 + 转发；`filepane` 纯面复用（排序/分组/隐藏/拍平/指纹/区间/占位），不改其只读语义。
- 范围：`src/code888.tui.editor.*.pas` + `session.filepane` 装配 + `tests/tui/test_editor.lpr` + CONTRACT §4/§31 + focused-gate；不碰 `session.core` 写路径、不碰 provider/http。
- API/架构调整：新增 `tui.editor` 面（同模块内聚；`uses` 只增 core 已登记 facade：`tui.ext/full + fs/path + text.utf8/conv + process`（外部回退经 `core.process`，刀 11 同形）；registry + bridge §4 tui 行同步登记。
- 前置依赖：E0 证据（已齐）；CONTRACT §4.2 后移项修订（本刀只领文件编辑 + 外部回退，Vim/LSP/图形 diff 仍后移）。
- 测试与验证：`test_editor` 打开/脏/保存/编码门/BOM/CRLF/NUL/超帽/失败不丢 + 外部回退失败保留原稿；`make test-tui` 绿；`check-modules` 绿。
- 性能要求：打开 10k 行文件首屏 ≤16ms（VIEWPORT_200R 同门复用）；保存原子写不卡帧（IO 走后台刷盘语义复用 session 攒批思想，不阻塞 UI 线程）。
- 兼容性/迁移影响：加性新面；`filepane` 只读语义不变；旧快照/门测零改。
- 完成标准 A-E1：上列门测绿 + `filepane` 只读回归绿 + docs-check 绿。

### E-T2 两阶段高亮（E-G2，P0，性能核心）
- 问题：行级高亮弱 + 与 core 文档模型双实现风险。
- 根因：轻量先行，文档模型缺失。
- 目标形态：首屏同步行级（`TokenizeLine` 语义保持，256 槽缓存保持）+ 文档域异步升级（经 core `TSyntaxDoc.EnsureCleanTo/Invalidate/NotifyInsert/NotifyDelete` + `IHighlighter` + `TSyntaxView` 视口渲染零堆/帧；`job_id+path+theme` 三校验 + byte/line 双帽 + 超限回落纯文本；语言一期 diff/shell/json/yaml/toml/pascal/python/markdown-fence；跨行状态块内保持、跨块不保；大 patch 跳高亮）。
- 方案：`tui.editor.highlight` 装配 core 文档模型；`render` 消费 `TSyntaxView` 视口 token（零拷贝 `WithLineTokens` 优先）；`syntax.pas` 保留行级回退 + fence/工具检测单源（`DetectFenceLanguage/DetectLanguageByTool/LangName` 不删）；失败 fail-closed 纯文本。
- 范围：`tui.editor.highlight` + `render.pas` 消费侧 + `test_syntax` 扩展 + bench 高亮行；core 缺口（新语言/围栏集成）只登记反哺队列，不在本刀改 core。
- API/架构调整：`uses` 只经 `tui.full` 的 syntax 面（`full` 已含 Syntax，`ext` 不足才用 `full`，registry 同步）；禁自写第二套 token 上色。
- 前置依赖：E-T1 buffer 面（文档行数/编辑通知来源）；可与 E-T6 并行（不同文件）。
- 测试与验证：围栏/跨行块内/超限回落/主题切换失效/路径变更丢弃（stale  job 即弃）门测绿；`bench_tui` 高亮行编译过（阈值 K121 初值，不收紧旧阈）。
- 性能要求：首屏同步路径零回归（VIEWPORT_200R≤16ms 保持）；worker 升级不卡帧（16ms 帧预算内，16ms 合并窗内只记不渲断言复用 resize 风暴口径）。
- 兼容性/迁移影响：既有 7 kinds/8 langs 语义保持（只增 toml/markdown-fence，不改既有映射）；旧快照零改。
- 完成标准 A-E2：上列门测绿 + bench 高亮行落盘 + `grep -rn "syntect\|tree-sitter" src/` 零自建引用（对照仓只对照，不引入）。

### E-T3 全链路基准（E-G3，P0，证据）
- 问题：全链路同条件对比缺数字。
- 根因：关闸范围先行正确，口径后立。
- 目标形态：PERFORMANCE §4.4 方法执行：同机 + 同屏 120×40 + 同编译级 release + 真 pty（`run-pty-scenes.sh` tmux 或 `smoke_tui.py`，注明）+ 同一输入脚本（复用 `tests/tui/pty/*.yaml` 同名场景：resize 风暴/极端窄宽/多图/stall-teardown/reader 突发/超大输出尾 + 新增文件编辑三场景）+ ≥5 轮中位数 + 机器留痕（core rev + fpc 版本 + CPU/内存 + tmux 版本 + `bench_tui` 同轮复核）；数字只追加到 §4.4 下列表，不改 §4.1 等价路径结论；未达 5 轮即标 `[未验证]`。
- 方案：docs-only 方法执行 + bench 三行（大文件高亮 + worker 到达 + 打字 pty 延迟；编译过；阈值 K121 初值）+ PTY 三场景（打开/大粘贴/超限回落逐字节）；grok 端数字同条件复跑（`bench.md` 四基准同形规模：search 30k / resize 400 turns-5MB 120×50 / reveal 3000 + session_list 3000）。
- 范围：`docs/tui/PERFORMANCE.md` §4.4 + `benchmarks/tui/bench_tui.lpr` 三行 + `tests/tui/pty/*.yaml` 三场景；不改 src 逻辑。
- API/架构调整：无；阈值零改（新增行 K121 初值 ×5，备查不进旧门）。
- 前置依赖：E-T1/E-T2 落地（被测物先行）；可与 E-T7 并行（不同文件）。
- 测试与验证：`make bench-tui` 全绿 + `bench-check` 绿（旧阈零改）+ `run-pty-scenes` 新增三场景 PASS + 快照逐字节 PASS；5 轮中位数落盘。
- 性能要求：本轮不对全链路设新硬门（基线落盘后下轮再定；旧四门保持）。
- 兼容性/迁移影响：零。
- 完成标准 A-E3：§4.4 回写行 + bench 三行落盘 + PTY 三场景 PASS + `git diff -- benchmarks/bench-slow-thresholds.txt` 旧阈零改（新增行除外）。

### E-T4 编辑缝（E-G4，P1，响应性）
- 问题：无防 stale plan、无增量 delta、无 atomic、无分组 undo、无大粘贴占位、无后台 worker。
- 根因：直达单步语义先行。
- 目标形态：`EditPlan{replaced_byte_range,replacement,removed_text,cursor_byte,affinity,source_identity,source_generation}` + `validate(Stale/Range/Mismatch/Cursor)` + `apply→EditDelta{replaced,inserted}+Outcome{Unchanged,CursorOnly,TextOnly,TextAndCursor}`（借 grok 形，经 core 语义重写，不搬运）；atomic 范围膨胀到边界（@文件/paste 元件不可分）；undo 按 Insert/Delete/Kill/Element/Replace 分批 + ws 边界断批 + group_depth（100 深）；大粘贴占位 `[Pasted N chars](#n)` + pending 原文 + 提交展开（借 codex/grok 形）；worker 单线程 + mpsc + drain 合并 latest-wins + 三校验（借 grok `edit-hl` 形，经 core thread/time 面）。
- 方案：`tui.editor.plan` 纯面（生成/校验/应用/undo 分批判据）+ `session.paste/completion` 装配（占位 + 展开 + 原子跳）；worker 接线经 core 线程面（`core.thread` 既有路径，不新增池语义）。
- 范围：`tui.editor.plan` + `session.paste/completion/pickerctl` 装配 + `test_editor` plan 四错/delta/atomic/undo/占位段；不改 core 线程实现。
- API/架构调整：新增纯面 1 组（无 IO 无锁；`Trim/LowerCase` 经 `core.text.conv`，不新增 uses）；worker 持有主体单线程（单生产者序列崩序即红）。
- 前置依赖：E-T1（buffer 面）；E-T2（三校验同形复用）。
- 测试与验证：plan 四错/delta 有序/undo 分批/占位展开/过期丢弃门测绿；故意 stale 即红，还原即绿（红触发验证记录）。
- 性能要求：plan 校验 O(1)；防抖复用既有补全 50ms 口径（`TUI_COMPLETE_SUBSTRING_DEBOUNCE_MS` 同形，不另立时钟）。
- 兼容性/迁移影响：既有 composer 单步语义保持（plan 面只增，旧直调保留一版 deprecated）。
- 完成标准 A-E4：上列门测绿 + 红触发记录 + `check-duplication` 编辑器规则绿。

### E-T5 反哺队列登记（E-G5，P1，docs-only，本轮不开 worktree）
- 问题：通用缺口未排队。
- 根因：未按 bridge §6.1 登记。
- 目标形态：GQ1 全文分词/GQ2 LSP 符号/GQ3 screen-reader·IME/GQ4 图像多格式/GQ5 `TuiUcsToUtf8` 等价审计 + 新增 T1 Markdown 围栏 + Highlighter 一站式/T2 tail-stick/T3 IME·宽字符/折叠/多光标/括号/可变行高/Markdown 增量解析 existence 审计（只读），缺则排队（GQ6 起顺延，串行排队，一次一刀）；code888 侧书面冻结禁第二套（分词/LSP 符号/IME/图像多格式/折叠/多光标面）。
- 方案：只改 `docs/nextpas-core-bridge.md` §6.10 队列 + `docs/tui/CONTRACT.md` §24-§36 指针 + `docs/plans/core-tui-gap.md` 审计行；零 src 改动，零 core 改动，本轮不开 worktree。
- 范围：上列 3 份文档；不碰 tests/benchmarks/脚本。
- API/架构调整：无；到达刀按 AGENTS.md#7 开 worktree（本轮只留重入判据：existence 审计 + 门测名 + pin 三要素模板）。
- 前置依赖：E0 证据；与 E-T3 并行可。
- 测试与验证：`make docs-check` 绿；`grep -n "GQ1\|GQ2\|T1 Markdown\|T2 tail-stick" docs/nextpas-core-bridge.md` 命中。
- 性能要求：无。
- 兼容性/迁移影响：零。
- 完成标准 A-E5：上列 grep 命中 + docs-check 绿。

### E-T6 结构收敛（E-G6/E-G7，P1，卫生）
- 问题：会话核大 + COMPAT 残留 + 裸 `System.*` + 第二套风险无守护。
- 根因：增量收敛中，新面装配点未定。
- 目标形态：`tui.editor.*` 独立单元（buffer 装配/高亮装配/文件会话/保存/外部回退/键路纯判据）；会话核只装配 + 转发；新代码直用子域；COMPAT 不新增（旧 137 处只减不增，`REMOVAL_IN 0.2.0` 保持）；裸 `System.LowerCase/IntToHex` 收敛到 core（`theme.pas` 同形）；`check-duplication.sh` 新增编辑器规则组（第二套 buffer/highlight/线程池三禁 + `NormalizeTenant` 式单源规则复用形）；`check-modules.sh` 白名单同步（`tui.editor.*` 允许 `tui.ext/full + fs/path + text.* + process`，禁 `workspace.git` 实现/`code888.runtime` 深引/provider http）。
- 方案：新单元按关注点拆（超 800 行才拆 host/plan/file，runtime/workflow-script-ruling 同形）；旧直引逐个迁转发；裸调用逐文件收敛。
- 范围：`src/code888.tui.editor.*.pas` + `session.pas` 装配段 + 两脚本 + registry/bridge tui 行；不改 `session.core`。
- API/架构调整：registry + bridge §4 tui 行同步登记新增 `uses`（先改表再改代码）；facade 白名单 `grep -n "^  code888" src/code888.tui.facade.pas` 仍四族（editor 不进 facade 直引，由 session 装配）。
- 前置依赖：E-T1/E-T2 落定（单元名冻结后规则引用）；E-T4 plan 名冻结。
- 测试与验证：`check-modules` 绿 + `check-duplication` 绿（含新规则；触发红验证记录）+ `test_editor/test_session/test_runner` 绿。
- 性能要求：零阈值改；装配只增引用（值语义整体赋回，const 零拷贝保持）。
- 兼容性/迁移影响：旧 COMPAT 语义保持（删版号不变）；调用方零改（别名透明）。
- 完成标准 A-E6：双脚本绿 + 触发红记录 + 旧门测数不变 + `grep -rn "workspace\.git" src/code888.tui.editor.*.pas` 零检出。

### E-T7 门测基准补齐（E-G8，P1，验证）
- 问题：编辑器门测/基准/PTY 缺。
- 根因：未立项。
- 目标形态：`tests/tui/test_editor.lpr`（plan 四错/delta/atomic/undo/粘贴占位/保存脏态/编码门/BOM/CRLF/NUL/超帽/失败不丢/外部回退保留）+ `test_syntax` 扩展（围栏/跨行块内/超限回落/主题切换失效）+ `bench_tui` 三行（大文件高亮 + worker 到达 + 打字 pty 延迟；K121 初值）+ PTY 文件编辑三场景（逐字节）+ `test_runner.lpr` 注册（30→31，二进制套件数同步 focused-gate 口径注记）。
- 方案：门测增量（TC 编号顺延，gap 矩阵同步行）；bench 增量段（编译过；旧 29 Adds 不动）；PTY yaml 三文件（tmux 后端可执行 + 快照逐字节）。
- 范围：`tests/tui/test_editor.lpr + test_syntax.lpr + test_runner.lpr` + `benchmarks/tui/bench_tui.lpr` + `tests/tui/pty/*.yaml` + `focused-gate.md` + `test-gap-matrix.md`；不改 src 逻辑。
- API/架构调整：无；门禁收紧（红即停，`make test` 已聚合）。
- 前置依赖：E-T1/E-T2/E-T4 落定（门测对象冻结）；与 E-T3 bench/PTY 同文件按段错峰串行合入。
- 测试与验证：`make test-tui` 全绿 + `bench-check` 绿（旧阈零改）+ `run-pty-scenes` + 快照 PASS + 红触发验证（改错值即红，还原即绿）。
- 性能要求：新增 bench 初值按生成器 ×5（备查，不进旧门）；旧四门保持。
- 兼容性/迁移影响：加性门测；既有数只增不减。
- 完成标准 A-E7：`test-tui` 全绿 + bench 绿 + PTY PASS + focused-gate 口径行同步。

## E3. 实施顺序、依赖与并发优化（按依赖×风险×收益，不简单罗列）

- 依赖图：E0(已齐)→E-T1→E-T2→E-T4；E-T1→E-T6；E-T2→E-T6；E-T1/E-T2→E-T3/E-T7；E-T5 独立；收尾 E-T6 终稿待 E-T1/E-T2/E-T4 名冻结，E-T7 终稿待 bench/PTY 段冻结。
- Wave0（docs-only + 登记，4 并行，读多写少）：W0a E-T5（3 文档队列）+ W0b E-T3 方法草稿（PERFORMANCE §4.4 空表 + PTY 三场景草稿）+ W0c E-T7 门测大纲（TC 编号 + gap 矩阵行）+ E-T6 规则草稿（单源名占位符，终稿待 E-T1/E-T2）。不同文件 4 并行。
- Wave1（主面，写窄并发 ≤2）：W1a E-T1（`tui.editor.*` + `test_editor` 首批 + CONTRACT §4/§31）先行串行；W1b E-T2（高亮装配 + `test_syntax` 扩展）随后——`render.pas` 同文件按段错峰串行合入，`test_runner` 注册搭 W1b 同批。
- Wave2（缝 + 卫生 + 证据，2 路窄并发）：W2a E-T4（plan 纯面 + paste/completion 装配）+ W2b E-T6（结构收敛 + 双脚本规则终稿）并行（不同文件）；W2c E-T3 bench/PTY 段 + E-T7 门测终稿随后（`bench_tui.lpr` + `tests/tui/pty/` 同文件段错峰串行）。
- Wave3（收尾串行）：E-T3 全链路 5 轮回写 → E4 最终验收（本章 E4 节）。
- 重型纪律（design-conventions §10 验证分级）：日常只跑 L1（改哪块验哪块：`test-tui` 单套件 + `docs-check` + `check-modules` + `check-duplication` + `bench_tui` 单 bench）；L2 全量 `make test` 仅合 main 前/公共接口变化/任务收尾；L3 全量 `bench-check` 仅热路径改动/合 main 后/任务收尾；重型永远后台 + 心跳（输出进 `build/logs/` gitignored，轮询代替等待）；超时一次给足（bench `timeout 3000`，编译 `timeout 1500`）；证据有效期（代码未变既有绿继续有效；comment-only 只跑 docs-check + L1）。
- 落盘节奏：每任务先落盘再下一任务；中断可从本章 + `progress.md` 轮次恢复；完工过程性内容合并回 `findings.md`/`CHANGELOG.md` 后归档；卫生（草稿 /tmp；探针 `probes/`、e2e `e2e/`、单测 `tests/`、基准 `benchmarks/`；提交前 `git status` 清单明确；分支删除等确认，不自行 `git worktree remove`）。

## E4. 最终验收流程（严格、可执行）

1. 产品闭环：文件打开/编辑/脏态/保存/编码门/外部回退门测绿（`make test-tui` 全绿，通过/失败/跳过三数落盘）；`filepane` 只读回归绿；`grep -rn "code888.tui.engine" src/` 零命中（禁第二套引擎）。
2. 高亮闭环：围栏/跨行块内/超限回落/主题切换失效/stale 丢弃绿；`grep -rn "syntect\|tree-sitter" src/` 零自建引用；首屏 VIEWPORT_200R≤16ms 保持（`bench-check` 绿，旧阈零改）。
3. 全链路闭环：PERFORMANCE §4.4 回写行（场景×中位数×轮数×日期×机器指纹）+ bench 三行落盘 + PTY 三场景 PASS + 快照逐字节 PASS；未达 5 轮即标 `[未验证]`；`git diff -- benchmarks/bench-slow-thresholds.txt` 旧阈零改。
4. 编辑缝闭环：plan 四错/delta/atomic/undo/占位/过期丢弃绿 + 红触发记录；worker 单线程单生产者（`grep -n "OnceLock<ThreadId>\|单生产者" docs/tui/PERFORMANCE.md` 思想同形，Pascal 侧以门测断言为准）；`check-duplication` 编辑器规则绿。
5. 反哺闭环：`grep -n "GQ1\|GQ2\|T1 Markdown\|T2 tail-stick" docs/nextpas-core-bridge.md` 命中 + `docs-check` 绿；core main 零改动（`git -C <nextPas> status --short` 无本任务改动，本轮不开 worktree 证据）。
6. 结构闭环：`check-modules` 绿 + `check-duplication` 绿（含新规则；触发红验证已记录）；`grep -rn "workspace\.git" src/code888.tui.editor.*.pas` 零检出；facade 四族保持；COMPAT 不新增（`grep -rn "REMOVAL_IN 0.2.0" src/code888.tui.editor.*.pas` 零新增）。
7. 门测基准闭环：`test-tui` 全绿 + `bench-check` 绿 + `run-pty-scenes` PASS；focused-gate 口径行同步（30→31 套件注记 + gap 矩阵行）；`version`/`--help` 双跑一致。
8. 全量（收尾）：`make test` 聚合绿（通过/失败/跳过三数落盘）；`git status --porcelain` 可说明（已提交或改动清单明确）；每步命令 + 三数写入当轮 `progress.md`（E-EDITOR 编号、起止时间、目标/改动/验证/结论/下一步），结论汇总进 `findings.md`，对外变更进 `CHANGELOG.md`。
9. 覆盖矩阵：E-G1..G8 → E-T1..T7 → A-E1..E7 逐项勾选无遗漏；`[未验证]` 单列见附录 E-A。

## E5. 审查记录（4 轮，本版已修复，只留终版）

- 完整性审查：E-G1..G8 → E-T1..T7 → A-E1..E7 全覆盖；初稿缺 E-G5 反哺队列存在性审计（只登记缺 existence 审计，已补 E-T5）与 E-G7 `TuiUcsToUtf8` 等价裁决（已补 E-T6 GQ5），已修复；初稿遗漏 PTY 文件编辑场景与 bench worker 行的段错峰说明，已补 E-T3/E-T7；越界项（core 线程池语义/真多光标协同/真协同/QUIC/DB/窗口持久化）全部退为重入判据，无实现。
- 一致性审查：初稿 E-T2 自建高亮线程池（与 core-only + 禁第二套矛盾）→ 改为经 core 线程/定时面装配 worker；初稿 E-T4 改 composer 旧直调签名（API 破坏）→ 改为 plan 面只增、旧直调保留一版 deprecated；初稿 E-T3 全链路设新硬门（与无基线不断言矛盾）→ 改为基线落盘、下轮再定；初稿 E-T1/E-T2 并行同改 `render.pas`（同文件冲突）→ 改为段错峰串行；无任务冲突、无方向错误、无顺序矛盾；无过度设计（真 OT 合并/多光标协同/自研 VTE/第二套引擎书面拒）。
- 可执行性审查：每任务修改对象到文件/符号级（`tui.editor.*/render.pas/test_editor/bench_tui.lpr/pty/*.yaml` + 符号锚，禁硬行号）；验证命令均为现存目标（`test-tui/docs-check/check-modules/check-duplication/bench-tui/bench-check/run-pty-scenes/check-idle-cpu` + grep 断言 + 缺席/小轮双态）；完成标准均为可断言谓词（门测数 + PASS/Skip 数 + 零加时 + 阈值零改 + grep 命中）；`[未验证]` 单列见附录 E-A。
- 并发优化：Wave0（4 路 docs-only 并行）+ Wave1（2 路窄并发，`render.pas` 段错峰串行）+ Wave2（2 路窄并发，`bench_tui.lpr`/PTY 段错峰串行）+ Wave3（串行收尾）；总并发度 3-4，读多写少，写窄并发 ≤2；core worktree 本轮不开（零 core 改动），到达刀单开 1 个（同仓只占 1 槽）。

## 附录 E-A 不确定项（标 `[未验证]`，不得当事实）

- 全量 `make test` 与 `bench-check` 本轮 `[未重跑]`（开工即落盘 Plan，重型验证随 Wave1-3 波次执行；`test-tui`/`test_syntax`/`bench_tui` 单体以 Wave 内实测为准）。
- `check-modules/check-duplication` 本轮 `[未重跑]`（终稿规则以 E-T6 落盘时实测为准）。
- 现行 `tests/tui` 全量套件/条目数、`bench_tui` 29 Adds 现行值以 ROADMAP §8 为准（本章引用 2026-09-30 快照，不复述为现行断言）。
- core `tui.full` 30+ advanced 全貌、`TInputEditor.RenderContent` 是否行级增量、本轮只读轮未展开实现体 `[未验证]`（E-T2 落盘时复核定分支，不预断）。
- `WriteAtomic` fsync/rename 语义、`RECENT_MAX`/`PumpTail` 频率沿用 D 章 `[未验证]` 口径（本章不重断言）。
- grok-build/codex/opencode 行号引用为 2026-10-16 只读快照（70+ 次调用取证 + 本轮复核），对方 main 演进后行号可能漂移，语义以本章 + `docs/reference-codebases.md` 为准。

本章为编辑器最终版本，无其他已知遗漏、冲突或无法执行项，可直接按波执行。

# E-EDITOR2 生产级代码编辑器性能与装配收口 Plan（差分单源 · 2026-10-16）

> 关系声明（一事一主源）：本文件内 `# E-EDITOR` 章（2026-10-16）为历史 Plan；本章（E-EDITOR2）为**现行差分单源**，只收敛 R13 落码后残留：五单元零生产消费装配断裂 + 全拷行存热路径 + 高亮增量链断裂 + 度量口径漂移 + 重复复用债。E-EDITOR 章保持不动，历史以 `git log -- docs/remediation.md` 为准；执行只认本章。
> 目标：文件打开/编辑/保存产品闭环接线 + 首屏同步行级保持 + 文档域异步升级接通 + 击键热路径从 O(n) 全拷收敛到行脏区间 + 全链路同条件证据 + 三家对照可吸收项落地，渲染与交互性能超越 grok-build。
> 方法：基于事实深度反思与三仓对照择优（性能/UI 锚 grok-build + codex + opencode），结合 Pascal + nextpas.core 底座定最佳形态，不照抄。主模块恒为 `tui`。底层 100% 来自 `nextpas.core.*`，禁第二套编辑器引擎；core 缺口走反哺（先 `git worktree add` 新 worktree → 完成 + 自测 → 合回 core main → 清理；禁直改 core main 工作树）。
> 基线快照（2026-10-16 只读，不猜）：`src/code888.tui.editor.{doc,highlight,plan,undo,paste}.pas` 五单元 + `version.pas:301-306` 六配额 + `tests/tui/test_editor.lpr:402-416` 15 腿 + `benchmarks/tui/bench_tui.lpr:1012-1014` 三行 + `tests/tui/pty/editor-*.yaml` 三场景 + `check-duplication.sh:622-640` 规则20三禁 + `check-modules.sh:118,163` editor 登记 feature 域。

## E2-0. 基线事实（只读证据）

- 五单元纯面已落但零生产消费：`FileOpenCheck/TFileDoc/EditPlanForReplace/UndoPush/PasteNeedsPlaceholder/TEditorHighlight` 定义仅命中自单元 + bench/probe（`grep src` 复核：plan/undo/paste/doc 零外部调用；highlight `UpgradeTokens/HighlightQueueSubmit` 零外部调用；`render.pas:940,1329` 仍直调 `TokenizeLine`）。
- filepane 只读死胡同：`filepane.pas:712 kcEnter→fpoPreview`；`session.filepane.pas:682-688` 注明仅消费键不开 overlay 不调窄口；loop 唯一文件 effect 是补全 `efNeedDirList→ListDir`，无 OpenFile/Save effect。
- 行存全拷三处：`plan.pas:140-142 Copy+NewText+Copy` O(n)；`undo.pas:130-134` 全文快照每 push + `UndoDropOldest:97-107` O(n) 前移 + 缩容；`highlight.pas:218-227 SetLines` 全行复制 + `SetLineCount+Invalidate(0)` 全量失效（`NotifyInsert/NotifyDelete` 零调用，delta→doc 增量未接）。
- 升级循环量级风险：`UpgradeToLine:242-259 EnsureCleanTo(AToLine)` 后 `0..AToLine` 逐行 `GetTokens` 计数；Pump 步进粒度在调用方，本单元无帧预算参数。
- 语言错位嫌疑：`highlight.pas:99-110 lgYaml→TTomlHighlighter`；shell/diff/python/markdown 明确留首屏（门测 shell 无升级 `test_editor.lpr:320-328`）。
- 三文本模型串级互通：scrollback 块/wrap/chrome/逻辑行 vs editor 字节偏移 plan vs composer core editor，跨层只传整串（`session.input.pas:396-410`）。
- 渲染双键：`render.pas:713-763 PaintContentRow` vs `:1305-1348 DoRender` 内联同判据（后者多半块豁免/span 索引分支），改键必改两处。
- 列字节换算五实现同源 `GraphemeNext`：`selection.pas:144-225` vs `render.row.pas:59-98` vs `layout.pas:108-156` vs `render.pas:433-448` vs `viewport.pas:196-243`；`selection.pas:14-15` 自认 core `ColWidthUpTo` 逆映射反哺候选。
- 口径漂移三处：focused-gate 写 14 腿实 15 腿（`:343` vs `test_editor.lpr:402-416`）；PERFORMANCE 写 29 Adds 实 32 Adds（`:72` vs `bench_tui.lpr:983-1014`）；editor 三行有过程无数字阈无 t18b 门（`bench_tui.lpr:650-651,674-676,698-699` 备查）。
- 三仓快照（2026-10-16 只读，实现不 uses）：grok `EditBuffer{text,cursor_byte,identity,generation}` + `EditPlan/validate/apply→Delta/Outcome` + `UndoState{100深/ws断批/group}` + 两阶段 hunk-only 同步 + off-thread syntect + byte/line 双帽 + 单线程 mpsc drain 合并 latest-wins + `job_id+path+theme` 三校验 + 整帧 Buffer diff + WrapCache 宽键整表 None + frozen/tail + caps 表全链路 + criterion 夹具 + 332 单测 + 差分回归 + 极性断言，无 rope/piece/gap（grep 零命中），input 同步无合并；codex 无内嵌 editor（`external_editor.rs:resolve_editor_command VISUAL>EDITOR` + shlex/winsplit + `codex_home/editor/*.md` + 拒 symlink + 继承 stdio）+ `highlight.rs:640-646 MAX 512KB/10000/4KiB` + `StreamingCodeHighlighter` fence 流式 + hunk 整块预高亮（块内保状态跨块不保，见 `diff_render.rs` 头注）+ Composer 自研 TextArea（Vim 双模 + 快照 + PasteBurst + 大粘贴占位 + pending_pastes + slash 原子 + @弹窗 + draft 合并）；opencode 无内嵌 editor（`editor.ts:14-40 openEditor` 缺 `VISUAL||EDITOR` 直返 + tmp + suspend/clear/inherit + 非零抛 + finally 删）+ tree-sitter WASM + `highlights.scm` + `syntax.ts:21-69` 主题单函数 + 处处 `syntaxStyle={syntax()}` + 大 patch 分块 `highlightOnce` + 窗口裁剪 + 失败留旧 + `settle` + `>3000` 行虚拟化 128/chunk 视口±1 + `stickyScroll/stickyStart` 声明式 + `markdown: source|rendered` 双模。
- core 现货与缺口：`IHighlighter + TPascal/TJson/TToml + TSyntaxDoc{Invalidate/NotifyInsert/NotifyDelete/EnsureCleanTo/GetTokens} + TSyntaxView` 可用；缺 shell/diff/python/yaml/markdown；`widget.markdown:190-231 SetSource` Render 重解析无增量；`scrollview/virtual_list` 只有手动 `ScrollToBottom/EnsureVisible/Normalize` 无 stick；`event.pas:25-70` 无 composition；`IInputEditor` 单 caret 单选区无 fold/multi；`GraphemeNext/DisplayWidth` 单源已有；`TTheme/TSyntaxTheme/TMdTheme` 三套分离；DQ1-DQ5 已在 `bridge.md:992-996` 排队。

## E2-1. 问题—根因—目标总表（每行必有任务与验收）

| ID | 问题（证据） | 根因 | 目标形态 | 任务→验收 |
|----|--------------|------|----------|------------|
| P1 | 装配断裂：五单元零生产消费，filepane Enter 只读，render 未消费升级，loop 无 Open/Save effect（上节证据） | 纯面先行正确，装配层未立项 | filepane→open gate→buffer(owner)→dirty→save→外部回退→render Upgrade 消费→loop Tick Pump 全接通；只读预览语义不变，编辑态走新 buffer | T1→A1 |
| P2 | 击键热路径全拷：plan 全串拼 `plan.pas:140-142`，1MiB 内每键 O(n) | 整串值语义先行 | 光标处 O(1) 编辑 + O(log n) 行定位：gap-buffer 或 piece-table + 行首索引；plan 校验 O(1) 保持，delta 只重排 Inserted 区间 | T2→A2 |
| P3 | undo 全文快照：每 push 存全文 `undo.pas:130-134`，100 深最坏 100MiB（乘积推算，单快照全文为事实）+ 丢最旧 O(n) 前移 | 全文快照先行 | 差分 undo（行区间/字节区间 + 逆操作）或有界快照链 + 环形淘汰 O(1)；合并省深度同时省拷贝；redo 语义保持 | T2→A2 |
| P4 | 高亮增量断裂：SetLines 全拷 + Invalidate(0)，Notify 零调用；UpgradeToLine 0..N 循环计数 | 全量装载先行 | delta→`NotifyInsert/NotifyDelete` + 脏行区间重染 + 可见窗优先 + 帧预算内 Pump；`SetLines` 只留打开路径，编辑路径走增量 | T2→A2 |
| P5 | 泵三无：无 Submit 生产者、无 Upgrade 消费者、无 tick pump（scope 内零引用；loop.services 定时面在 scope 外） | 后台面冻结“走调用方 tick”但未接线 | 单线程 worker 语义（经 core thread/time 面，不自建池）+ 合流队列 cap8 latest-wins 已在 + `job_id+path+theme+gen+lang` 五校验已在 + drain 合并 + 断连全回退 | T1→A1 |
| P6 | 语言错位：lgYaml→TToml（`highlight.pas:102-110`）疑似占位；shell/diff/python/markdown 无升级；跨行块内/跨块语义未钉死 | 现货三语言先行 | 错位裁决（改映射或书面留痕理由）+ 一期语言矩阵冻结 + 跨行块内保/跨块不保（借 codex hunk 策略）+ 超帽回落纯文本 + 主题切换失效 | T3→A3 |
| P7 | 渲染键双实现：PaintContentRow vs DoRender 内联同判据 | 内联优化残留 | 收敛单一 `PaintContentRow` 调用 + 图片分支；行缓存键变更单点 | T7→A7 |
| P8 | 行列换算五实现 + 截断散落 + 视口裁剪×2 + 指纹四套 + 选区转发三层 + 首饰双写疑 + UTF8 双实现 | 增量收敛中 | 字节列单源（core `ColWidthUpTo` 逆映射或新 helper，先审计等价面）；截断省略号单源；裁剪区间求交单源；失效总线统一内容 hash 或 bridge 世代契约书面；选区减一层；双写 `viewport:290-308` vs `blockrender:284-307,357-377` 同块画一次确认；`TuiUcsToUtf8` 经 GQ5 等价审计 | T6→A6 |
| P9 | 光标选区缺：单 Integer 字节偏移（`plan.pas:34,63`），无 selection/range/clamp/affinity/tab 宽/CRLF 映射/宽亲和；`motion` 为动画节拍器同名误导 | composer 让位 core 先行 | 字节↔列单源 + tab 宽冻结 + CRLF 保留往返 + grapheme 边界归一 + 选区 clamp；CONTRACT 显式隔离 `motion` 动画 vs 光标 motion | T4→A4 |
| P10 | 文件语义缺：无 buffer owner（identity/generation 分配、行表、视口、tick、线程化全在 loop/session 侧[未验证]）；原子写 fsync/rename 未证；pending 存储调用方持有[未验证]；TOCTOU 双实例末写胜出书面冻结无 flock 后继 | 纯判定不做 IO 正确，持有层未立项 | owner 落 `session.filepane` 装配（转发不改只读语义）+ 脏态机已在接线 + 保存失败不丢 + LastError 可诊断 + 外部回退 0600/4MiB/失败留原稿（借 grok 语义按安全基线重定） | T1→A1，T4→A4 |
| P11 | 粘贴缝半缺：`PasteExpand:49-63` 只替首命中，多占位循环在调用方[未验证]；序号单调调用方分配[未验证]；pending 容量/拒绝上限执行在 `session.paste`[未验证] | 纯面先行 | 首/多占位语义冻结 + 容量帽 + 拒绝式执行对齐 `CODE888_TUI_CLIP_PASTE_MAX_BYTES=65536`；门测钉住 | T4→A4 |
| P12 | 度量空：三行备查无阈无门；29 vs 32 Adds；14 vs 15 腿；§4.4 全链路[未验证]；grok 同条件复跑缺 | 关闸先行正确 | 三行阈值化 + t18b 门 + §4.4 五轮中位数回写 + PTY 三场景 PASS + 快照逐字节；旧阈零改；未达 5 轮标[未验证]不虚构 | T5→A5 |
| P13 | 结构债：裸 `System.*` 178+ 处 vs `theme.pas` 合规 exemplar；COMPAT/thin-forward 约 137 处；插入排序 O(n²) n≤500 帽；facade 四族保持待验 | 便利直调残留 | `LowerCase/IntToHex` 走 core（theme 同形）；COMPAT 只减不增；排序帽书面；`workspace.git` 零检出；双脚本绿 | T7→A7 |

借鉴/拒绝（差分视角，三仓复核本轮直读，引用不搬运）：借 grok 计划→校验→应用契约 + grapheme 边界 + 分组 undo + 两阶段首漆廉价后台升级 + 可恢复状态跨帧复用 + memo 字节预算 + 主题失配回退 + caps 双帽文档化 + has_changes 驱动光标去重 + 宽键 wrap 缓存 + scratch 复用 + frozen/tail + bench 夹具仿真真实负载 + 差分回归 + 极性断言；借 codex 三帽 512KB/10000/4KiB + 流式 fence 增量 + hunk 块内保状态 + 大 patch 跳高亮 + 大粘贴占位 + 粘贴队列思想 + 选择单元 Character/Word/Line + URL 感知换行另定；借 opencode 主题单函数 + 分块窗口化失败留旧 + settle + 整文件一次 highlightOnce 再切片 + >3000 行 128/chunk 视口±1 + stick 声明式 + source/rendered 枚举。拒绝 grok 整串 String 快照 buffer/undo + syntect + two-face + syntaxes.bin + .tmTheme + Cell逐拷 + table 永不 wrap + bidi 接管 + portable-pty + 自研 VTE + OsModifierProbe 平台特判 + 无输入合并现状；拒绝 codex VISUAL 沙箱形状照抄 + 与审批同模态 + syntect/diffy/nucleo 栈；拒绝 opencode React 超链接当 OSC8 + SQLite 无界总线 + Effect 纤程。超越机会（合理范围）：gap/piece + 行首索引 vs 朴素 String；wrap 行脏区间失效 + 可见优先 vs 整表 None；真增量行染 + 状态携带 vs 永留 HunkOnly；同帧按键合并 + 8ms 帧预算 vs 同步逐键全量；行脏矩形直写 vs 整帧 Buffer diff；benchmarks 即 CONTRACT（10kL/50kL/2MB + 3000 entry 会话固定夹具每轮贴数）。

## E2-2. 整改任务（问题→方案→验收一一对应）

### T1 装配收口（P1/P5/P10，P0，主面）
- 方案：`session.filepane` 装配 owner（选中→`FileOpenCheck` 门→buffer 经 core `IInputEditor`→`FileDirtyMark/SaveBegin/SaveFinished`→原子写经 core fs→`ExternalEditDecide` 回退）；`render.pas:940,1329` 消费侧二选一裁决（A 直调 `UpgradeTokens` 或 B 经 `TSyntaxView` 视口零堆，落盘前复核定分支，不预断）；loop Tick 接 `HighlightQueueTake + UpgradeToLine` 分片 Pump + `HighlightQueueSubmit` 生产；filepane 只读语义不变，预览封顶保持。
- 范围：`session.filepane.pas` 装配段 + `render.pas` 消费点两处 + `loop.pas/loop.services.pas` Tick + `tests/tui/test_editor.lpr` 装配腿 + CONTRACT §4.2/E1 指针；不碰 `session.core` 写路径、provider/http。
- API/架构：新增装配只增 `tui.ext/full + fs/path + text.*`（外部回退经 `core.process`，刀 11 同形）；registry + bridge §4 tui 行同步；facade 仍四族，editor 不进 facade 直引由 session 装配。
- 前置：E2-0 证据已齐；CONTRACT §4.2 后移修订（本刀只领文件编辑 + 外部回退，Vim/LSP/图形 diff 仍后移）。
- 测试验证：`make test-tui` 绿；装配腿（打开→plan→保存→重读真文件往返已在 `test_editor:370-397`，加装配路径腿）；`filepane` 只读回归绿；`check-modules` 绿。
- 性能：打开 10k 行首屏 ≤16ms（VIEWPORT_200R 同门复用）；保存不卡帧（后台刷盘复用攒批思想，不阻塞 UI 线程）。
- 兼容迁移：加性新面；旧快照零改；`editor.doc/plan/undo/paste/highlight` 签名冻结（只增装配不改纯面）。
- 完成标准 A1：装配门测绿 + 只读回归绿 + docs-check 绿 + `grep -rn "UpgradeTokens\|HighlightQueueSubmit" src/code888.tui.render.pas src/code888.tui.loop*.pas` 命中。

### T2 热路径收敛（P2/P3/P4，P0，性能核心）
- 方案：行存二选一裁决（A gap-buffer + 行首索引 或 B piece-table，落码前以 10kL/1MiB 夹具实测定分支，不预断；拒绝整串快照长期态）；undo 差分（区间逆操作 + 环形 O(1) 淘汰，语义与门测 `TestUndoBatching/Cap` 等价）；`SetLines` 只留打开路径，编辑路径经 `NotifyInsert/NotifyDelete + Invalidate(脏区间)`；`UpgradeToLine` 窗口化（可见窗优先 + 脏区间 + 帧预算 8ms 超限推迟非可见装饰）；wrap 联合 key（width/tab/mode）+ 行号区间失效。
- 范围：`editor.plan.pas:140-142` 应用路径 + `editor.undo.pas:97-137` 淘汰/合并 + `editor.highlight.pas:214-259` 装载/升级 + `bench_tui.lpr:653-709` 三行夹具；core 线程池语义不新增。
- API/架构：纯面签名保持（`EditPlan/Delta/Outcome/UndoStack` 只增不改）；`TEditDelta` 注释“只重排 Inserted 区间”兑现为 `Notify` 调用；禁自建线程池（规则20已钉）。
- 前置：T1 owner 行表冻结（行号来源）；可与 T3 并行（不同函数）。
- 测试验证：等价门测全绿（plan 四错/delta/outcome/atomic/undo 分批分组上限 redo 全保持）+ 新增热路径腿（10kL 首屏/1MiB 击键/打满淘汰 O(1)）；红触发记录。
- 性能：1KB plan-apply、200 行 upgrade、200 次 undo 三行初值→阈值化（K121 生成器初值 ×5 备查转正，下轮收紧；旧四门零改）；击键 P99 不回归 VIEWPORT_200R≤16ms。
- 兼容迁移：行为等价（全文语义不变，只换实现）；旧门测零改（只加腿）。
- 完成标准 A2：等价全绿 + 三行阈值落盘 + `bench-check` 绿（旧阈零改）+ `grep -rn "NotifyInsert\|NotifyDelete" src/code888.tui.editor.highlight.pas` 命中。

#### T2 裁决（W2a，落码前实测，2026-10-16）

证据：`build/logs/w2a-hotpath-baseline2.log`（探针 `probes/w2a_hotpath_probe.lpr`，`make w2a-hotpath-probe`；三档夹具 2kL/48 180B、10kL/243 780B、10kL/963 780B；视口 200×60；真装配 `TuiSession` + `Sess.Render`；负载留痕 13.8–14.9；p50 单位 ms）。

| 编号 | 现象 | 2k/48KB | 10k/244KB | 10k/964KB | 归因锚 |
| --- | --- | --- | --- | --- | --- |
| P1 | 光标行换算单次（`CursorRow`@光标末尾） | 9.627 | 37.926 | 148.384 | core `input_editor.pas:468-490` 逐字节 `EditorGraphemeAt`（`GraphemeNext`+`UTF8Decode` 双解码/字节），O(光标) |
| P5 | 同帧调用次数（末帧实付） | 25.558 | 117.863 | 458.202 | 每帧 ≥3 次：`session.editor.pas:353` + `:354 CursorScreenPos` + `filestate:FollowCursor` |
| P2 | 每键高亮欠账排空（现状） | 25.669/32 拍 | 135.974/157 拍 | 6.497/1 拍 | 基线锚 `filestate:697 SetLines→Invalidate(0)` + `loop.pas:1197` 前沿每次 +64 行分片；拍数=⌈行数/64⌉；**该旧面已随 W2a 退役**（现增量失效 + 返回真实干净前缀的跳满，实测排空 1 拍） |
| P3 | 帧内全文重切分行表 | 1.092（D1 0.332） | 2.496（D1 1.608） | 6.503（D1 5.298） | 基线锚 `filestate:475-477 EditorSplitLines`（n 次字符串分配）——**该面已随 W2a 退役**（现单串 + 行首表：`LineIndexBuildEditor`/`LineIndexSplice`） |
| P4 | 编辑后欠账首拍延迟 | — | ≤2000 | ≤2000 | 基线锚 `loop.pas:1214` 仲裁只喂 `HighlightActive`（=前沿<末行），编辑不动前沿 → 空闲闸 2000ms（`CODE888_TUI_VERSION:172`）；**W2a 落码**：内容改动即回拉前沿（`filestate.pas:496-513` ④ → `:515-521`），同一判据即内容欠账 |
| P6 | 撤销驻留字节无帽 | **4 712** | **23 814** | **94 126** | core `input_editor.pas`（修前）快照=整串引用共享（时间 O(1)），`UNDO_MAX=100` 只限深度 → 100 步驻留 ≈ 100×文本（D7 腿 bench.memtrack 真实分配记账，单位 **KiB**；三档实测）。**R24 已落字节预算**（core `b78fb61ea2`：红 4 712/23 814/94 126 → 绿 **4 094/4 173/2 928** KiB，19/19 TARGET，见下「第 5 提交」块） |
| — | 逐键 apply（含 PushUndo） | 0.016 | 0.187 | 0.764 | 现状非瓶颈（裸 core `HandleKey` 0.005/0.145/0.799） |
| — | 分量：`SetLines` / `NotifyInsert+Delete` / 增量失效收敛 | 0.005/0.017/0.328 | 0.032/0.056/0.374 | 0.031/0.056/0.786 | D2/D5c/D5b：局部化路线的实测成本上界 |

裁决（三选一，实测定分支；不预断→实测定）：

1. **行存 A（gap-buffer+行首索引）与 B（piece-table）皆不采纳**，改判 **C = 保留 core 平串为唯一内容源 + 派生层增量/零拷贝**。理由全为实测：内容存取不是热点（逐键 apply 0.187ms@244KB、0.799ms@963KB；`Notify*` 0.056ms；`SetLines` 0.032ms，合计 < 1ms，为 P1 单次 37.9ms 的 1/40）；两案均引入第二内容源，须与 core `FText` 双向同步与失效，违反单源；三家对照仓无一家用 rope/piece-table/gap-buffer（见下「三仓复核」）。P1/P2/P3/P5 四项痛点在 C 下各有直达修法，A/B 对四项均无收益。
2. **undo 不做差分**：实测时间侧已达 O(1)（`PushUndo` 引用共享，`UNDO_MAX=100` 环形淘汰；门测 `TestUndoBatching/Cap` 等价腿保持）。计划中「拒绝整串快照长期态」的真实缺口是**驻留字节无帽**（P6）：改判为 core 加**字节预算**（超限按最旧淘汰，保底深度），语义与门测等价、实现量与风险远小于区间差分。P6 先补测（探针腿，落码名 **D7**：1MiB 档内容 100 步后的堆增量），再落帽。**R24 落码回写**：D7 腿实测（未修 core，数字底稿 `build/logs/r24-d7-before2.log`；D7 判据接线后的同源红跑 `build/logs/r24-d7-red.log`：**TARGET 2 红**、`TARGET: 2 条未达`）三档驻留增量 4 712 / 23 814 / **94 126** KiB（≈100×文本；最宽档 91.9 MiB，超 2×预算 11.5×）→ 帽形冻结为 **`UNDO_MAX_BYTES = 4 MiB`**（undo+redo 合计口径，执行货币 = 新公开查询 `IInputEditor.UndoBytes`），超限丢最旧（先 undo 队首、再 redo 队首），**保底 1 条**（拒绝 codex「无保底/单笔超大直接清史」——撤不了刚敲的一步是 UX 缺陷）；执行点唯一在 `PushUndo`（Undo/Redo 只搬移条目、总量不变，且在此淘汰会把刚入 redo 的条目清掉，用户「撤了没法重做」）；丢条目**主动释放槽位引用**（对位旧形 `FRedoCount := 0` 只归零计数，整串仍驻留堆上直到槽位复用；`Undo`/`Redo` 弹出槽同办，`UndoBytes` 才等于真实驻留）。深度帽 `UNDO_MAX=100` 与字节帽并列（两者都生效）；4 MiB = 文件帽（1 MiB）的四份全文快照，小文本（≤ ~40 KiB × 100 步）不触发、深度帽独裁。**R24 绿回写**：同源探针（不引 core 常量，本地钉 4 MiB）带帽 core 三档 **4 094 / 4 173 / 2 928** KiB、19/19 TARGET（`build/logs/r24-d7-after.log`）；core 门测 60 passed / 0 failed / 0 skipped + `[HEAPTRC] OK`（槽位释放无泄漏）；提交 `b78fb61ea2`。
3. **高亮升级两态分流**（取代「每键全文重清」）：编辑路径经 `NotifyInsert/NotifyDelete + Invalidate(脏行)` 局部失效（A2 的 grep 判据落点）+ 前沿一次跳满的条件是**文档域真净**（core 新增干净前缀查询，落地命名 `CleanLineCount`，取代裁决时的 `IsCleanTo` 与 `UpgradeToLine` 的 O(k) `GetTokens` 计数环）；冷开/状态翻转（块注释未闭合等真扩散）仍按 64 行分片、可见窗优先。实测依据：状态稳定短路下局部失效收敛 0.374ms@244KB、0.786ms@964KB，而现状 157 拍 = 拍数×帧开销（157×0.86≈135ms），即成本在「拍数」不在「分词」。
4. **行表零拷贝**（P3 修法）：`TEditorFile` 行表由「n 个字符串」改为「单串 + 行首偏移数组」，`LineText(i)` 按需 `Copy`（每帧仅可见 ~60 行）；高亮面加性新增 `SetSource(AText, AStarts)`，`GetLine` 直接给出指向源串的指针（零拷贝零分配）。D1 5.298ms@964KB 由「扫描一次 + 无分配」替代。
5. **节拍**（P4）：仲裁加性并入「内容欠账」（裁决时命名 `ContentDirty`），与前端沿欠账并列喂 16ms 档；欠账即快拍，清完回落。判据：编辑后首拍 ≤ 1 帧节拍（16ms），不再受 2000ms 空闲闸支配。**落码回写（W2a）**：未新增独立 `ContentDirty` 位——内容改动经唯一写点 `NoteEdited` 回拉前沿（`filestate.pas:496-513`），故 `HighlightActive`（`filestate.pas:741-746`）**一位两义**（前沿欠账 ∨ 内容欠账），仲裁第 4 参原样复用（`loop.pas:1215-1217`）；`ContentDirty`/`Resync` 旧面随本刀退役。

**三仓复核（W2a，2026-10-16 只读直读 + 独立子代理路径级复核，引用不搬运）**

- codex（`~/projects/codex`）：① 光标行列 = 预计算行范围表 + 二分（`codex-rs/tui/src/bottom_pane/textarea/wrapping.rs:199-221`，行号走 `partition_point`、列宽 = 行内前缀显示宽度扫；表缓存 `WrapCache{width,lines,hyperlinks}` 在 `codex-rs/tui/src/bottom_pane/textarea.rs:169-174`，字段 `:150`），但**每笔改动整表作废**（`textarea.rs:303,475,509,1711` 置 `None`，`:2110-2122` 全量重算）。② 撤销**双帽**：`MAX_VIM_UNDO_STEPS=64` + `MAX_VIM_UNDO_BYTES=1 MiB`，丢最旧、预算跨 undo+redo 合计、在途快照单独帽、单笔 >1 MiB 直接清史（`.../chat_composer/vim_history.rs:17-18,48-62,169-188`）。③ 高亮分粒度：diff 每 hunk 一块且**跨 hunk 有意不保状态**（`tui/src/diff_render.rs:24-27,674-688`）；流式每围栏增量、保留 `(HighlightState,ParseState)`、非整行/换语言/换主题/超帽才退全量（`tui/src/streaming/code_fence.rs:82-107`、`tui/src/render/highlight_streaming.rs:69-112`），三帽 512 KiB / 10 000 行 / 4 KiB 行（`tui/src/render/highlight.rs:640-655`）。④ 帧闸 `MIN_FRAME_INTERVAL=8.333 ms`（120 FPS，`tui/src/tui/frame_rate_limiter.rs:13`，钳制 `:23-31`，门在 `FrameScheduler::run` `tui/src/tui/frame_requester.rs:97-127`）。
- grok-build（`~/projects/grok-build`）：① 光标兼 wrap 表：`cursor_pos_with_state`（`crates/codegen/xai-ratatui-textarea/src/textarea.rs:694-708`）+ 二分 `wrapped_line_index_by_start`（`:1684-1689`）；`WrapCache` `:251-254`、字段 `:182`；`wrapped_lines(width)` 宽变或编辑后**整表重建**（`:2885-2911`，作废点 `:435,510,592,2090,2613,2646,2668,2707`）；列宽 `display_width_of_range` 逐次前缀扫、不另缓存。② 撤销 **100 份全文快照**（`UndoEntry{text,cursor,elements}` `:271-276`、默认 `max_depth=100` `:317-330`、`snapshot` 全文 `to_owned` `:2078-2084`、仅 push 时按深度裁 `:2119-2121`）——**无字节帽**（crate 内无 `UNDO_MAX|MAX_UNDO|byte budget`）。③ 高亮 worker 双帽 `2 MiB`/`50 000 行`（`crates/codegen/xai-grok-pager/src/scrollback/blocks/tool/edit.rs:46,49`，强制点 `app/edit_highlight_worker.rs:138,175`），按完成编辑**整文件前缀**一次 syntect（`edit.rs:279`），entry 级 latest-wins 合并（`edit_highlight_worker.rs:128-135`），首漆 hunk-only（`edit.rs:1-14`）。④ 帧节奏默认 16 ms、自探带 8–16 ms（`crates/codegen/xai-grok-shell/src/util/config/resolve/display_refresh.rs:12,19-20`，节流 `xai-grok-pager/src/app/event_loop.rs:605-611`，地板镜像 `xai-grok-pager-render/src/input/mouse.rs:50`）。
- opencode（`~/projects/opencode`）：编辑器/撤销/高亮**仓内无实现**——文本面为外部 `@opentui/core` 0.5.17（`package.json:57`、`packages/tui/package.json:61`，检出内无 `node_modules/@opentui`），`TextareaRenderable` 引入于 `packages/tui/src/ui/dialog-prompt.tsx:1`；高亮整文件一次 `highlightOnce` 后切片（`packages/tui/src/component/patch-diff.tsx:152-158`）；帧率仅透传 `targetFps: 60`（`packages/tui/src/app.tsx:241`、`packages/cli/src/services/update-preflight.tsx:89`）、mini 30/60（`packages/tui/src/mini/runtime.lifecycle.ts:159-160`）。**诚实标注**：故「无 rope/piece-table」在 opencode 只覆盖仓内代码，依赖内部深度不可验证。
- 择优结论（与上列五条裁决逐条对应）：① 行存借 codex/grok 的「行首表 + 二分查行」外形，**拒绝**其「一编辑整表作废/整篇重取 wrap」——我们以 core `LineIndexSplice` 做 O(改动) 拼接；② 撤销帽借 codex **字节预算**（拒绝 grok 的纯深度帽：100×全文+elements 无字节上限；也拒绝差分 undo——时间侧已 O(1)，缺口只在驻留字节）；③ 高亮借 codex 的「块内保/跨块不保 + 流式增量状态携带 + 三帽」与 grok 的「首漆廉价 + worker 合并升级 + 双帽」，**拒绝**整文件前缀重算（我们 O(改动) notify + 干净前缀跳满）；④ 节拍借 grok 16 ms 默认与 codex「有欠账即快闸」思想，**拒绝**编辑欠账被 2000 ms 空闲档拖住（P4 并入欠账判据——落码为 `HighlightActive` 一位两义，见裁决 5 回写）；⑤ 补强证据：三家均无 rope/piece-table/gap-buffer 于内容层（codex/grok 为平串 + 派生表；opencode 仓内无实现，见上诚实标注），与裁决 1 的 C 路线一致。

修法分工与落点（core 反哺须开 core worktree，AGENTS.md §7）：

| 层 | 改动 | 落点 |
| --- | --- | --- |
| core | `CursorRowCol` 廉价化：行号=前缀纯字节 `#10` 计数（不再逐字节解码），列=grapheme 累计只覆盖当前行；`CursorRow`/`CursorScreenPos`/`NotifySyntaxEdit` 复用 | `input_editor.pas:468-490` 等 **8 处内部调用点 + 包装层**（R22 落码回写：裁决表原写「6 处」，实测按调用点全量收敛为 8 + 包装） |
| core | 加性 `CursorRowCol(out Row, Col)`（一次走查出两值）**＋ 加性 `EditSpan: TEditorEditSpan`（改动漏斗唯一出口跨度）＋ O(1) `LineCount`** —— 均已在 `d350ab6689` 落地 | `input_editor.pas:75,200` 接口族 |
| core | ~~加性 `IInputEditor.CaretByte: Integer`~~ **不采用（R22 裁决修订）**：编辑器内建光标行缓存（`FCaretRow*`，内容改动处增量更新/失效）后，宿主每帧只需一次 `CursorRowCol`，公开字节 getter 无消费方、徒增接口面 | — |
| core | 加性干净前缀查询：**`CleanLineCount: Integer`（非 `IsCleanTo`，R22 落码回写——同义查询，返回值语义＝干净前缀长度，`High(Integer)` 按行数钳）**，供前沿跳满判据；**另加 `ResetDoc(ACount)`**：整篇替换必须清全部缓存 token（状态稳定短路只对“文本未变的后续行”成立） | `widget.syntax.pas` 接口族（`ce74c5c67a`） |
| core | P6 撤销字节预算 **已落（R24，`b78fb61ea2`）**：双帽常量 + `UndoBytes` 查询 + `TrimHistory`/`DropRedo` + 弹出槽释放 | `input_editor.pas:23-31`（常量与注释）、`:933`（`UndoBytes`）、`:943`（`DropRedo`）、`:953`（`TrimHistory`）、`:991/:1010`（弹出槽释放） |
| app | 光标行记忆 + 去重（`:353/:354` 合一）**已落（R23）**：每帧一次 `Editor.CursorRowCol`（行 + 列同趟），页顶跟随复用同一行号 | `session.editor.pas:349-355` |
| app | 局部失效 + 前沿跳满 + 分片保留 **已落（R23）**：唯一写点 `NoteEdited`（真跨度 → `Invalidate(Row)` → `LineIndexSplice` → `ApplySpan` → 前沿回拉），泵按 `UpgradeToLine` 返回的**真实干净前缀**（core `CleanLineCount`）推进 | `filestate.pas:496-513`、`editor.highlight.pas:294-326`（`ApplySpan`）、`loop.pas:1188-1206` |
| app | 行表单串 + 行首索引 + 零拷贝取行 **已落（R23）**：`GetLineP` 经 `LineRangeOf` 直给源串指针（裁决表原写 `SetSource(AText, AStarts)`，落地改为 provider `TGetLineFunc`——高亮面不再持有行数组；`TEditorLineArray`/`EditorSplitLines` 退役） | `filestate.pas:343,477-495`、`editor.highlight.pas:359` |
| app | 仲裁并入内容欠账 **已落（R23）**：一位两义（`HighlightActive`），仲裁第 4 参原样复用 | `loop.pas:1215-1221` |

验收（新增腿必须红→绿，旧等价腿零改）：`probes/w2a_hotpath_probe.lpr` 的 **16 条 TARGET**（基线 `w2a-hotpath-baseline2.log`：**13 红 / 3 绿**——三绿属第三档超字节帽「无升级面」按构造恒过的三位）**已全绿 16/16**（`build/logs/w2a-hotpath-after2.log`：`RESULT: PASS (struct 0 fails / target red 0)`，机器负载 7.47；三档每键合计 p50 = 2k **1.361ms** / 10k（243 780B，升级面在场）**1.794ms** / 964KB **2.064ms**（样本 1.94–2.20），排空拍数 1 / 1 / 0，比例腿全 ≤200%），重点 4 条：每键合计 p50 ≤16ms @10k ✓、排空 p50 ≤16ms ✓、排空拍数 p50 ≤2 ✓（实测 1）、比例（10k/2k）≤200% ✓。**R24 已补 D7 撤销驻留腿**（3 条 → 探针共 **19 条 TARGET**）：修前 core（`d350ab6689`）**2 红**（`build/logs/r24-d7-red.log`：4 712/23 814/94 126 KiB；2000 行档在 2×预算内属构造合法绿）→ 带帽 core **19/19 全绿**（`build/logs/r24-d7-after.log`：4 094/4 173/2 928 KiB，`target red 0`），同源探针两跑（本地钉 4 MiB、不引 core 常量，一份源码可对未修/已修 core 编译）。风险与回退：core 三处为「纯替换 + 加性」，旧调用逐字节兼容；app 行表改形保留 `LineText/LineCount` 旧签名（行表由行数组改单串 + 行首表，`GetLineP` 零拷贝替代 `SetSource`），任一腿红即回退该文件。

**基线 → 落码后（同探针、同夹具、同机；两日志对照）**

| 痛点 | 基线 `w2a-hotpath-baseline2.log` | 落码后 `w2a-hotpath-after2.log` |
| --- | --- | --- |
| P1 光标行换算单次 | 9.627 / 37.926 / 148.384ms | `CursorRowCol` **0.000 / 0.000 / 0.000ms**（三档；行号走缓存 + 列只扫当前行） |
| P5 同帧 ≥3 次调用 | 末帧实付 25.558 / 117.863 / 458.202ms | **每帧一次**（`session.editor.pas:349-355`）→ 帧 p50 **0.690 / 0.780 / 1.189ms** |
| P2 每键排空 | 25.669ms/32 拍 · 135.974ms/157 拍 · 6.497ms/1 拍 | **0.643ms/1 拍 · 0.790ms/1 拍 · 0.000ms/0 拍**（第三档超字节帽无升级面，按构造无欠账） |
| P3 帧内全文重切分行表 | 1.092 / 2.496 / 6.503ms | `LineIndexSplice` **0.002 / 0.014 / 0.015ms**（整表重建退居打开路径：`LineIndexBuildEditor` 0.138 / 0.735 / 2.292ms） |
| P4 编辑后欠账首拍 | ≤2000ms（空闲闸） | **1 拍**（欠账判据一位两义，仲裁喂 16ms 档） |
| 逐键合计（apply+帧+排空） | — | **1.361 / 1.794 / 2.064ms**（上限 16ms） |
| 增量失效收敛（D5b） | — | 0.179 / 0.422 / 0.807ms（状态稳定短路单帧清完脏行） |

**W2a app 侧落码回写（2026-10-16，R23）**

- 落码面：`editor.highlight.pas`（`TEditorHighlight.Create(ALang, AProvider: TGetLineFunc, ALineCount)` 取代行数组灌入；`ApplySpan` 增量失效；帽口径三件 `HighlightCapsOk`/`EditorLogicalLineCount`/`EditorSourceTailEmpty`）、`filestate.pas`（单串 + 行首表 + 唯一写点 `NoteEdited` + `GetLineP` 零拷贝 + 前沿回拉/单调推进 + `SaveBegin` 单次 `Content` 读）、`loop.pas`（泵判据 `HighlightActive`）、`session.editor.pas`（每帧一次 `CursorRowCol`）、`session.pas`/`render.pas` 消费。旧面 `SetLines`/`EditorSplitLines`/`ContentDirty`/`Resync`/`FirstPaintTokens` 全部退役（`grep` 仅余历史注记）。
- **帽口径腿（落码中发现并修复的真缺陷，红→绿）**：`filestate.Open` 把 **caret 行数**（行表长度，含空尾行）喂进 10000 行帽；行表改 caret 模型后**恒多一个空尾行**——「10000 行、以 LF 收尾」的常规文件被判出帽、整篇拿不到升级面。修法：caps 判据统一按**逻辑行数**（`EditorLogicalLineCount` + O(1) 尾字节判空 `EditorSourceTailEmpty`），调用点 `filestate.pas:355-357`。
  - 三仓单位对照（口径同源）：codex `tui/src/render/highlight.rs:640-655` 以 `code.lines().count()` 计行（Rust `lines()` 不计尾空行，且有专测 `highlight_many_lines_no_trailing_newline_falls_back`）；grok-build `xai-grok-pager/src/scrollback/blocks/tool/edit.rs:44-49,264-274` 只在文本**不以 `\n` 收尾时 +1**——两家与 `EditorLogicalLineCount` 逻辑等价。
  - 红：把调用点临时还原（源码备份 sha256 留痕）+ 新腿编译进 `build/bin/test_editor_rev` → `x filestate caps logical lines (W2a)` / `cap-edge file keeps the plane` / **30 passed, 1 failed, 0 skipped**；绿：还原修复后 `build/bin/test_editor` → **31 passed, 0 failed, 0 skipped**。
- 另记（能力缺口，登记不落码）：我方字节帽 512KiB **低于** grok-build 的 2MiB，而文件帽 1MiB → **512KiB–1MiB 带整篇不升级**（`build/logs/w2a-hotpath-after2.log` 第三档 963 780B 即此带：结构正确、无升级面）。该带收窄/抬高需独立裁决 + 实测，不在本轮范围。
- 证据：`build/logs/w2a-hotpath-after2.log`（16 条 TARGET 全绿 + 三档分解）、`build/logs/e2t1-editor-after2.log`（10k/243 780B 真链：开 3.290 p50、首帧 0.815、保存 TUI 侧 0.000、保存后帧 0.821、真盘 243KB p50 7.147 对 tmpfs 0.149、泵拍 0.012 / 前沿 −1→1535 共 24 拍）、`make test-tui` 三数见 `progress.md` R23。落码提交 `40668d89`（15 文件 1408+/666−）。

**W2a core 侧第 5 提交（R24，2026-10-17）：撤销史字节预算**

- 动机与红基线（同源探针、修前 core = `d350ab6689`；`build/logs/r24-d7-red.log`）：D7 腿（`nextpas.core.bench.memtrack` 真分配记账）三档驻留增量 **4 712 / 23 814 / 94 126 KiB**（47KiB / 238KiB / 941KiB 文本 × 100 步；最宽档 ≈91.9 MiB，超 2×预算 11.5×）——10000 行两档 **TARGET RED ×2**（`TARGET: 2 条未达`），2000 行档在 2×预算内属构造合法绿。
- 落码（core `b78fb61ea2`：`input_editor.pas` + 门测）：双帽 = `UNDO_MAX=100` 步 + `UNDO_MAX_BYTES = 4 MiB`（undo+redo 合计文本字节），超限丢最旧（先 undo 队首、再 redo 队首）、**保底 1 条**；新公开 `IInputEditor.UndoBytes`（预算执行货币，探针/宿主观测）；执行点唯一 `PushUndo`；三处槽位主动释放（`DropRedo`、`TrimHistory` 尾槽、`Undo/Redo` 弹出槽）——旧形 `FRedoCount := 0` 只归零计数、整串仍驻留堆上至槽位复用，弹出槽不动亦然；释放后 `UndoBytes` = 真实驻留。
- 绿基线（同源探针、带帽 core；`build/logs/r24-d7-after.log`）：三档 **4 094 / 4 173 / 2 928 KiB**（≈帽值，非 ×100 文本），**19/19 TARGET**、`RESULT: PASS (struct 0 fails / target red 0)`；2000 行档红绿同为绿（帽不触发 → 深度语义逐字节不变，等价腿语义）。
- core 门测（`make focused FOCUS=core/tests/nextpas.core.tui/test_tui_widget_input_editor`，`build/logs/r24-core-focused2.log`）：**60 passed / 0 failed / 0 skipped**、`[HEAPTRC] OK`（槽位释放无泄漏）、`build-hygiene=pass`；新增 4 腿：预算紧不变量（含内容逐字节）、小文本深度帽不变、单笔超大保底（拒绝清史）、翻搅（20 undo/20 redo 内容精确 + 预算每步成立 + 新编辑弃 redo 后 Redo no-op）。
- 三仓对照（R24 增量部分，只读直读）：codex `chat_composer/vim_history.rs:17-18,48-62,169-188` 双帽（64 步 + 1 MiB 合并预算、丢最旧、无保底、单笔 >1 MiB 清史）——借其**字节预算**、拒其**无保底/清史**；grok-build `xai-ratatui-textarea/src/textarea.rs:271-276,317-330,2078-2084,2119-2121` 100 全快照、**无字节帽**（反例）；opencode 仓内无实现（外部 `@opentui/core`，`[未验证]` 覆盖其内部）。
- 顺带修（app 仓 `scripts/build-inc.sh`，**R24 假 SKIP 修复**）：增量指纹的 core 脏态只哈希 `--porcelain` **路径**——同一文件的连续改动骗过快径（本轮实际发生：core 落帽后探针假 SKIP 复用旧二进制，证据失真窗口）。修法：脏仓连 `git diff HEAD` 内容一起哈希（干净仓输出与旧口径一致，不扰动既有指纹）；实证：同一文件追加 1 字节 → 指纹前 6 位由 `702f29` 变 `7874e8`（还原后字节一致），重跑探针目标**真编译**（7 单元重编 + Linking，`build/logs/r24-probe-build-after3.log`）而非 SKIP。

**W2a app 侧第 6 刀（R25，2026-10-17）：编辑器保存异步化（写盘移出 TUI 线程）**

- 动机与基线（同源探针 `probes/e2t1_editor_perf_probe.lpr`）：T2 裁决尾项「保存写移出 TUI 线程 / 完成回调」——`loop.pas` `efFileSave` 分支在 TUI 线程上同步调 `FRun.FileSave`（`WriteAtomic`：临时件写满 + 文件 fsync + rename + 目录 fsync），10k 行 243 780B 真盘目录基线 p50 7.147ms / **max 24.174ms**（`build/logs/e2t1-editor-after2.log`），最坏可越单帧预算（16ms）；tmpfs 同路径 p50 0.149ms（盘背差异支配）。R25 探针 ③b 腿复测同源基线：生命周期 + 真盘写在 TUI 线程 p50 **6.768ms** / max 7.061ms。
- 落码（**零 core 改动**；`nextpas.core.tui.task` 为 core main 既有模块——`13da0da917` 引入，基线 `2569a31c68` 内含 `TTaskManager`/`Poll`/`ShutdownAndWait`/`MAX_CONCURRENT_TASKS=8`，无新反哺项）：
  - 新部件 `TLoopSaveJob`（`code888.tui.loop.services.pas`）：`TTaskManager` + **单飞**保存作业——`Start` 在 `FId <> 0`（在飞）时拒绝并回 `保存未执行：上一次保存尚未完成`（`kLoopSaveBusyNote`），`FPort = nil` 回 `保存未执行：保存线程未启动`（`kLoopSaveStartNote`）；`Start` 只快照 Path/Text/Port（快照串交付后才清），`MakeSpec(@LoopSaveJobRun, …, 'tui.save')` 派发；worker 体走**同一** `IRunPort.FileSave` 窄口（写路径唯一）；`Pump` 非阻塞 `Poll`（单次交付即 `Release`）、`WaitDone`（`Pump` 空转 + `MsSleep(1)`）、`Shutdown`（`ShutdownAndWait`）、`Busy`。
  - 写面单源抽取（`code888.tui.runtimeport.pas`）：桥 `TRuntimeBridge.FileSave` 的体抽为接口函数 `TuiFileSaveAtomic`（core `fs.WriteAtomic` 原子落盘；沿原文件 `Stat.Permission`，新文件 `PermDefault`；失败 `False + note`、全程不抛）——桥体与门测/探针真盘腿（`tuitest.fakeport` 真盘模式）**同源直调**，无第二实现；桥体仅剩转调（§31 写只经窄口不变）。
  - loop 接线（`code888.tui.loop.pas`）：`efFileSave` → `EditorSaveBegin` → `FSaveJob.Start`（拒绝即 `EditorSaveFinished(False, note)`）；`OnTick` 每拍 `PumpEditorSave`（交付 → `EditorSaveFinished(ok, note)`，空 note 且失败补 `kEditorSaveFailNote = '保存失败'`）；`efQuit` 与析构先 `PumpEditorSave(True)` 排空在飞保存再退；仲裁第 5 参 `ASaveActive = FSaveJob.Busy` 在飞即 16ms 档（交付一回回落），空闲闸判据同含 `not Busy`。
- 三仓对照（R25 增量，只读直读 file:line）：codex 保存 = 终端交接期同步 `fs::write`（无 offload）；grok-build 常规 `fs.write_file` 走 `spawn_blocking` offload 且**非原子**，其最强原子写在 `xai-grok-config/src/fs_atomic.rs`（临时件 fsync + 父目录 fsync + rename）；opencode `writeJsonAtomic` 临时件 + rename **无 fsync**、按路径互斥而 `fs.writeFile` 非原子。**三家均无保存去抖/合并**。择优：借 grok 的 fsync 纪律（core `WriteAtomic` 已具备）+「offload + 完成续接」形状 + per-path 串行化思想（我们取更严的**整作业单飞**，而非按路径互斥）；拒三家「同步 / 非原子 / 无 fsync」任一面；不引入去抖（Ctrl+S 是显式用户意图，延迟落盘是语义损失）。
- 验证（命令 → 通过/失败/跳过）：
  - `build/bin/test_editor`：**33 passed / 0 failed / 0 skipped**。红→绿：改异步前旧同步腿先红（`save called once: expected: 1 / actual: 0`）→ 按异步语义改写后绿。新增两腿：`loop editor quit drains save (R25)`（注入写面 30ms 时延；Ctrl+S → `fdsSaving`，`efQuit` → 排空：`QuitCalls=1`、`FileSaveFinishes=1`、`FileSaveFinishSeq < QuitSeq`、dirty→clean、路径/文本逐字节）＋ `loop editor real-disk save (R25)`（250 000B 夹具 ≥243KB；真盘模式逐字走 shipped `TuiFileSaveAtomic`；两轮 Ctrl+S 覆写 `ReadFileText` 与 buffer 文本逐字节相等、写面计数 2、`FileSaveFinishes` 同步 2）。
  - `build/bin/test_loop`：**93 passed / 0 failed / 0 skipped**，新增 `loop arbitrate tick save tier (R25)`（保存中 → 16ms；保存+滚动 → 16ms；保存压过重试档；高亮第 4 参档保持；交付回落 `-1` 自动；重试/空闲档零漂移）。
  - 探针 `e2t1_editor_perf_probe`（R25 重排腿；`build/logs/e2t1-editor-r25.log`）：**RESULT: PASS (0 fails)**——②a 10k/243 804B 面注入 24ms 写面时延：入队（TUI 线程 = `SaveBegin` + 快照 + 派发）p50 **0.033ms** / max 0.214ms、入队后帧 p50 0.830ms、**在飞最差帧 p50 0.050 / max 0.083ms**（逐拍泵不等待）、交付全链墙钟 p50 24.239ms ≥ 注入（等真写完，判据 `≥ 注入 − 1ms`）；②b 16B 小面入队 p50 0.035ms（尺寸无关）；③b 前形态基线（生命周期 + 真盘写在 TUI 线程）p50 6.768ms → **TUI 侧 ≈205×**；③c tmpfs 0.147ms；③d 真盘全链（fakeport 真盘模式 → shipped `TuiFileSaveAtomic` → 交付）：文本 243 781B、入队 0.035ms、排空墙钟 6.721ms、2 573 在飞拍、最差在飞拍 0.062ms、磁盘字节 = 保存时 buffer 文本、写路径 = 真盘面路径；④ 泵拍 p50 0.001ms。③a（纯落盘 `WriteAtomic` 243KB）降级为 `Report`（无预算断言）——它是**盘速参照而非 TUI 侧工作量**（R25 后生产保存不在其上）；同机两跑 p50 29.674 → 7.076ms，机器依赖显著（首跑数字即环境噪声）。
  - 全量门：`make test-tui` **31 套件 1006/0/0 rc=0**（R23 基线 1003，+3 = test_editor 2 腿 + test_loop 1 腿）。
- 语义与风险：兼容 = 保存语义（成功/失败/note/生命周期/dirty 序）逐字节不变，仅**完成时刻**从同步返回改为最近一拍交付（`fdsSaving` 在飞窗口可见，渲染随后一拍转 clean）；单飞窗口内再次 Ctrl+S → 显式 note（不静默丢）；`efQuit`/析构排空（不丢在飞保存）；失败仍回 `fdsSaveFailed` + buffer 保留。回退 = 拆 `FSaveJob` 接线回同步 `FRun.FileSave`（桥体/写面单源不动）。

### T3 高亮正确性（P6，P0）
- 方案：yaml 错位裁决（改 `lgYaml` 映射或书面留痕为何用 Toml，门测钉死）；一期矩阵冻结 diff/shell/json/yaml/toml/pascal/python/markdown-fence；跨行块内保/跨块不保（codex hunk 策略 Pascal 重述）；双帽 + 行帽超限回落首屏纯文本不升级；五校验 stale 丢弃（`JobId<>0` 门 + Init 已在 `highlight.pas:123-137`，生产接线）。
- 范围：`editor.highlight.pas:99-132` 装配/校验 + `syntax.pas:44-50` 检测单源保留 + `test_syntax` 围栏/跨行块内/超限回落扩展；新语言不自写上色（core 反哺排队）。
- API/架构：`uses` 只经 `tui.full` syntax 面；禁 `syntect|tree-sitter`（规则20已钉）。
- 前置：T1 消费分支裁决；可与 T2 并行。
- 测试验证：围栏/跨行块内/超限/主题切换失效/路径变更丢弃全绿；`grep -rni "syntect|tree-sitter" src` 零命中。
- 性能：首屏同步零回归（VIEWPORT_200R 保持）；worker 不卡帧（16ms 合并窗断言复用 resize 口径）。
- 兼容迁移：既有 7 kinds/8 langs 语义保持（只增 toml/markdown-fence，不改既有映射）。
- 完成标准 A3：上列全绿 + bench 高亮行落盘 + 错位裁决书面行。

### T4 光标选区文件语义（P9/P10/P11，P1）
- 方案：字节列单源收敛（先审计五实现等价面，有则委托 core `ColWidthUpTo` 逆映射，无则立项 helper；`selection.pas:14-15` 方向已指明）；tab 宽/CRLF 往返/BOM 剥离/grapheme 归一/选区 clamp 冻结；`motion` 动画 vs 光标 motion CONTRACT 隔离行；IME composition existence 审计（缺则 DQ3 前半排队）；保存原子写 + 失败不丢 + LastError；粘贴首/多占位语义冻结 + 容量帽对齐 65536；TOCTOU flock 后继判据书面（随 hub）。
- 范围：`selection.pas` + `render.row.pas:59-98` + `layout.pas:108-156` + `viewport.pas:196-243`（收敛一处）+ `editor.paste.pas:49-63` + `editor.doc.pas:101-150` 接线；不改 composer 旧直调签名（plan 面只增，旧保留 deprecated）。
- API/架构：新增 helper 纯面无 IO 无锁；`Trim/LowerCase` 经 `core.text.conv`。
- 前置：T1 owner；T2 行号索引。
- 测试验证：CJK Backspace 按码点/Summary 保宽已在两腿保持 + 新增 clamp/affinity/多占位/容量腿；防抖复用补全 50ms 口径。
- 性能：校验 O(1)；无新时钟。
- 兼容迁移：composer 单步语义保持。
- 完成标准 A4：上列绿 + `check-duplication` 绿 + 等价审计书面行。

**W2c T4 光标选区文件语义落码回写（2026-10-17，R27）**

- 落码面（P9/P10/P11）：core **加性读面**消费——`IInputEditor.CaretByte`（接口 `nextpas.core.tui.widget.input_editor.pas:118` / 实现 `:280`）+ `SelectionSpan(out ASelStart, ASelEnd)`（`:122` / `:281`）：UTF-8 字节偏移、半开 `[SelStart, SelEnd)`、无选区时两值 = `CaretByte`、反向锚归一为 min-width-zero（core worktree `task/code888-w2a-hotpath-20261016` 第 6 提交 `d5743101c8`，**未合 core main**）。app 侧：`filestate.LineWindow`（可见行窗直读行首表 O(窗行数)；空文本保持一行 [0]）+ `PasteAtCaret`（文件帽 `CODE888_TUI_FILE_MAX_BYTES` 内 caret 处插入；超帽拒绝不截断；空串零副作用；替换选区 = core 单撤销步；统一 `NoteEdited` 单入口）+ `Open(AEol/AHasBom)` 与 `editor.doc` 四纯函数（`FileEolOf`/`FileStripBom`/`FileEolEncode`/`FileApplyBom`，零 I/O）；`session.editor` 页面选区渲染投影（帧内一次 `SelectionSpan` ∩ 行体 → SelRuns 按行底反色；光标行 `ThemeStyleSelection`、余行 `ThemeStyleText`；光标块整字素宽反色）+ 页头列 = `CaretByte − 行首字节` 经 `RowDisplayCol` 换算 + `PasteText`/`EditorPasteOverCapNote`；**粘贴路由单点** `TuiSession.PasteTerminalText`（更名自 `PasteToComposer`；编辑页在场 → 编辑页，否则 composer 64K 帽；`loop.evPaste` 只发「终端粘贴」事实）；**tab 显示宽单源** `CODE888_TUI_TAB_WIDTH=4`（`selection.RowDisplayStep`/`RowDisplayCol` + `render.row`；`scrollback.viewport/layout` 的 `TabWidth`/`ExpandTabs` 死面删除——全仓 grep 零生产调用）；`version` 删 `CODE888_TUI_UNDO_MAX_DEPTH`（零引用后删；撤销上限由 core 双帽自持）+ tab/帽 pin（`editor file caps pins (R27)`，`test_version` 21 条）。
- 痛点根因（R27 直读实测）：① tab 全不可见——core `nextpas.core.tui.text.span.pas:109-131` ASCII 快道把 `#9` 从 cell 流丢弃 + `nextpas.core.text.width.pas:24-29` 控制字符 0 列，且 `ScrollbackExpandTabs`/`TabWidth` 从未接线（死面）；② 编辑页选区不可见——`session.editor` 渲染走 `Default(...)` 无 SelRuns，`render.row` 选区反色路径零生产调用；③ 保存丢行尾/BOM——打开归一 CRLF→LF + 剥 BOM，保存写 LF 不回填（`doc.pas` 头注与行为矛盾，本轮改写）；④ 编辑页粘贴错路（evPaste 一律进 composer）；⑤ T7 结构债（见下 W2d）。
- 三仓对照（R27 直读：grok-build `2bdd1d6a` / codex `b12ac84b` / opencode `35bb8e44`）：
  - tab 宽：借 grok-build 单源 `tab_width=4`（`textarea.rs:246/422`）+ tab-aware 宽度函数（`:3355`）+ 裁剪口径（`:3382`）；借 codex「光标列经 tab 投影」（`transcript_view/text.rs:342` + `text_tabs.rs:35/137`）；**拒** codex 三处不同口径并存（composer 1 列 `bottom_pane/textarea.rs:109`；diff 4 列 `diff_render.rs:53-55`；transcript 8 列 `text_tabs.rs:5`）；**拒** opencode 零处理（仓内不可见，交给 @opentui）。定案 = 常量单源 + `RenderRow` 内宽度规则唯一实现（渲染期展开 4 空格；buffer 保原始 `#9` 字节——文件编辑器必须往返保真）。
  - 选区：借 grok-build 单选区 + 逐可视行显示列区间 + 第二遍 cell 样式覆盖（`textarea.rs:3320-3336`）+ 边界 clamp（`:896-907`）；**拒** opencode 外包 renderer（`util/selection.ts:45`）。
  - EOL/BOM：借 opencode 写时保 BOM（`core/src/file-mutation.ts:37/103-115`）+ 行尾检测/还原（`tool/plugin/edit.ts:105-109/185`）；借 codex `LineEnding{Lf,CrLf,Cr}` 枚举 + **首现行尾为默认** + 无行尾缺省 LF（`apply-patch/src/text_file.rs:4/27/32/71`）+ 保真测试锚（`core/tests/suite/apply_patch_cli.rs:395`）；**拒** opencode 多数票判定（混行尾非确定；取 codex 首现确定口径）。BOM：codex apply-patch 未找到 → 取 opencode 保真。
  - 粘贴：借 codex 大粘贴占位 + `#N` 去重 + 提交时一对一替换（`chat_composer.rs:442/1886-1905` + `paste_input.rs:157`）；借 grok-build 芯片/再粘展开思路（`prompt_widget/mod.rs:2286-2330`，阈值 10000B）；grok/codex 均无硬帽 → code888 保留 composer 64K 拒绝（既有 reject-don't-truncate）+ 编辑页按文件域帽拒绝（新增，语义一致）。
- 红→绿证据：空文件行窗腿首红（`lw empty window one row: expected 1, actual 0`——修法 = 直读行首表，不再经 `LineRangeOf`（对零行体返回 False））；粘贴腿期望修正（caret 于字节 2 → `'XYQab'`）；渲染腿按 `CellApplyStyle` 对 unset 字段不覆写口径重写（Fg/Bg 分明断言）→ 全绿。
- 门：`test_editor` **37/0/0**（+10 R27 腿 / −6 plan·undo 退役腿）+ `test_session` **235/0/0**（编辑页路由腿）+ `test_version` **21/0/0** + `test_selection` +2 / `test_render` +1 / `test_scrollback` 断言收敛（腿数不变）+ `make test-tui` **31 套件 1015/0/0 rc=0**（R25 基线 1006 → +9）+ `check-modules`/`check-duplication`/`docs-check` 三绿（`ttest_entries=3053`）；日志 `build/logs/r27-{test-editor-final,test-session,test-version,test-tui,check-modules-final,check-duplication-final,check-docs-check-final}.log`。

### T5 度量与门禁（P12，P1，证据）
- 方案：docs-only 方法执行 + bench 三行阈值化 + t18b 门扩展（只加 Editor 三门，不改旧四门）+ PERFORMANCE §4.4 五轮中位数回写（同机 + 同屏 120×40 + 同编译级 + 真 pty + 同一输入脚本复用 `pty/*.yaml` 同名场景 + ≥5 轮中位数 + 机器留痕）+ PTY 三场景 PASS + 快照逐字节 + focused-gate 14→15 订正 + PERFORMANCE 29→32 Adds 订正 + gap 矩阵行同步。
- 范围：`PERFORMANCE.md §4.4` + `bench_tui.lpr:653-709,1012-1014` + `pty/editor-*.yaml` + `focused-gate.md:335-343` + `test-gap-matrix.md:28`；不改 src 逻辑。
- API/架构：无；阈值零改旧门（新增行 K121 初值 ×5）。
- 前置：T1-T4 落地（被测物先行）；与 T7 并行（不同文件）。
- 测试验证：`make bench-tui` 全绿 + `bench-check` 绿 + `run-pty-scenes` 三场景 PASS；5 轮落盘；未达标[未验证]。
- 性能：本轮不对全链路设新硬门（基线后下轮定）。
- 兼容迁移：零。
- 完成标准 A5：§4.4 回写行 + 三行阈值 + PTY PASS + `git diff -- benchmarks/bench-slow-thresholds.txt` 旧阈零改。

### T6 复用与反哺（P8，P1，docs-only 为主）
- 方案：重复清单收敛（NUL/帽/裁剪/指纹/转发/双写/UTF8逐项裁决：抽取或冻结注记，跨行 tokenizer 移植按 `TSyntaxDoc` 契约重写）；DQ1-DQ5/GQ5 existence 审计只读（缺则排队 GQ6 起串行，一次一刀）；code888 书面冻结禁第二套（分词/LSP/IME/图像/折叠/多光标面）。
- 范围：`bridge.md §6.10` 队列 + `CONTRACT.md §24-§36` 指针 + `core-tui-gap.md` 审计行 + 收敛 helper（`text.*` 或 `widget.syntax` 围栏检测优先）；零 core 改动，本轮不开 worktree。
- API/架构：到达刀按 AGENTS.md#7 开 worktree（本轮只留重入判据：existence + 门测名 + pin 三要素）。
- 前置：E2-0 证据；与 T5 并行可。
- 测试验证：`make docs-check` 绿；`grep -n "DQ1\|DQ2\|DQ3\|GQ5" docs/nextpas-core-bridge.md` 命中。
- 完成标准 A6：grep 命中 + docs-check 绿 + 收敛 helper 门测绿（若有）。

### T7 结构卫生（P7/P13，P1）
- 方案：`render.pas` 双键合一；裸 `System.LowerCase/IntToHex` 收敛 core（theme 同形）；COMPAT 不新增（旧 137 只减不增，REMOVAL_IN 0.2.0 保持）；插入排序 n≤500 帽书面（摘帽换比较排序）；`check-modules` 白名单同步（editor 允许 `tui.ext/full + fs/path + text.* + process`，禁 `workspace.git` 实现/深引 runtime/provider http）；规则20终稿引用同步。
- 范围：`render.pas:713-763,1305-1348` + 裸调逐文件 + 两脚本 + registry/bridge tui 行；不改 `session.core`。
- API/架构：先改表再改代码；facade 四族保持。
- 前置：T1/T2 名冻结；T3 映射冻结。
- 测试验证：双脚本绿 + 触发红记录 + 旧门测数不变 + `grep -rn "workspace\.git" src/code888.tui.editor.*.pas` 零检出 + `test_runner` 30→31 注记若增套件。
- 完成标准 A7：双绿 + 红记录 + 零检出 + 口径同步。

**W2b T7 首切落码回写（2026-10-17，R26）**
- 落地范围（P13 裸调族首切）：`code888.tui.syntax` / `code888.tui.slash` / `code888.promptlib` / `code888.tui.complete` 的折叠调用（`System.LowerCase/UpperCase`）全部收敛 `nextpas.core.text.conv`（语义口径：仅 ASCII 折叠、locale 无关、与替换前逐字节等价——由探针差分证明）；`scripts/check-modules.sh` 新增 **T7 守卫**：折叠家族（`LowerCase/UpperCase/IntToHex/IntToHexLower/Trim/TrimLeft/TrimRight`）零容忍 → `T7-RTL-CALL`；其余非内建裸 `System.*` 冻结 `T7_BARE_MAX=33`（超则 `T7-RTL-CALL-GROWTH`）；内建（`Length/SetLength/Copy/Pos/High/Low/Ord/Move/Round`）豁免；探针 `probes/t7_system_fold_probe.lpr`（差分口径：单字节 256×2 函数 + 全字节对 65 536 + 4 个真实收敛单元（含 CJK/Latin-1/Kelvin 字面）语料，`%NN` 转义打印，退出码恒 0、结论只认 SUMMARY/BYTE-DIFF/CORPUS-DIFF 行）。
- 红→绿证据（同源双跑）：从 `39982ab5` 抽收敛前 4 单元（隔离 `-FU` + `-Fu` 前置）编译基线探针 ↔ 发布树探针，`diff` **EMPTY（byte-identical decisions）**：`single-bytes=256 funcs=2 pairwise-diffs=0`、`byte-pairs=65536 … pairwise-diffs=0`、`corpus strings=52 diffs=0`；`test_syntax` 新腿 `fold convergence (T7 ASCII-only)`（upper/mixed 围栏 + `READ`/`Page.JSON` 混合 + U+017F long-s 不折——若换成完全折叠/恒等替换即红）。
- 门：`test_tui_syntax` **9/0/0** + `check-modules` **rc=0**（38.15 s，尾行 `check-modules: T7 bare System.* converged (text fold family zero, non-intrinsic frozen <= 33)`）+ `check-duplication` **rc=0** + `docs-check` **rc=0**（`light_binaries=67 / ttest_entries=3044`、`gen-test-count: PASS`）；日志 `build/logs/t7-system-fold-probe-{baseline,post,diff}.log`（两侧各 20 712 B）+ `build/logs/r26-{check-modules,test-syntax-build,test-syntax-run,check-duplication,docs-check}.log`。
- 余项（未落，归 t-g5）：P7 渲染键双实现折叠（`PaintContentRow` vs `DoRender` 内联，`render.pas` 两段）、COMPAT/thin-forward ≤28、插入排序 n≤500 帽书面、规则20 终稿引用同步、`editor.plan.pas`/`editor.undo.pas` 路径外退役判定。

**W2d T7 余项落码回写（2026-10-17，R27；上列余项全部结清）**

- P7 双键合一（`render.pas`）：`PaintContentRow` = 行缓存判据 + 哈希取值 + tokenize + `WriteRow` + 回填**唯一实现**（此前零调用死面），`DoRender`（声明 :202 / 实现 :1205）只留逐帧编排、单调用点 :1352；`SelRunsHash` 取值纳入 `PaintContentRow` 内计。守护 = `check-duplication` **规则 21**：从 `DoRender` 体（awk 抽取）禁内联 `FCache(Text|Kind|SelHash|Dim)[...] =`/`:=` 比较、禁 `RowTextEquals`、禁 `SelRunsHash`；`PaintContentRow(` 命中数须恰 3（声明/实现/唯一调用）；`DoRender` 缺席 → `DRIFT: … 守卫失锚`。
- 结构债计数口径入 `check-modules.sh` 头（**只减不增**）：src COMPAT = 17 / REMOVAL_IN = 113 / tools.pas 兼容转发 = 28（= N2 冻结上限同值）；`feature(25)→(23)`、E-EDITOR 家族 6→4（`editor.doc`/`highlight`/`paste`/`filestate` 在列；plan/undo 移除）；新 **T7-EDITOR-DEEP** 守卫（对每个 `src/code888.tui.editor.*.pas` 断 deps 不含 `code888.workspace.git|code888.provider*|code888.runtime*`；零命中绿句 `check-modules: T7 editor family pure (no workspace.git/provider/runtime deep deps)`）。
- 排序帽书面：`sessiontree.pas:328`（`TreeSort` n≤32）、`mermaid.draw.pas:886`（`AssignBackLanes` L≤512）；`runtimeport.cells` n≤32 注记前批已在。
- 规则 20 引用同步：头部 E-G→E-T 映射重写（E-G1→E-T1 buffer 单源 / E-G2→E-T2 highlight 单源 / E-G4→E-T4 线程面）+ 修法计划名锚。
- `editor.plan.pas`/`editor.undo.pas` 退役：零生产引用判定后删除（`editor.paste.pas` 保留）；同步面 = `check-modules.sh` 家族计数、`docs/plans/tui-allowlist.md`（+editor.doc/highlight/paste 白名单行 + T7 深用守卫条）、`Makefile`（test_selection 独立规则 + editor-probe 注释）、`benchmarks/tui/bench_tui.lpr`（30 行，`t18b` 四门 PASS）、`programs/editor_probe.lpr`（`PROBE_RC=0`；`undo_depth=1` 采 core 面）、`docs/version/{CONTRACT.md,tests/focused-gate.md}`（21 条 pin）。
- 门：`check-modules` **rc=0**（尾行 `T7 bare System.* converged` + `T7 editor family pure`）、`check-duplication` **rc=0**（规则 21 在列）、`docs-check` **rc=0**（`light_binaries=67 / ttest_entries=3053`、`gen-test-count: PASS`）；`test_editor` **37/0/0**（−6 退役腿 +10 R27 腿）；日志 `build/logs/r27-{check-modules,check-duplication,check-docs-check}-final.log` + `r27-retire-bench-tui.log` + `r27-retire-editor-probe.log`。

### T8 门测基准补齐收尾（全 P，P1，验证）
- 方案：`test_editor` 15 腿保持 + 缺腿补（装配/热路径/clamp/多占位/容量/错位裁决）；`test_syntax` 扩展；bench 三行阈值化；PTY 三场景逐字节；`test_runner` 注册同步；gap/focused-gate/CONTRACT/ROADMAP§8 口径同步。
- 范围：tests + bench + pty + focused-gate + gap-matrix；不改 src 逻辑（装配腿除外随 T1）。
- 前置：T1-T4 对象冻结；与 T5 bench/PTY 段错峰串行合入（同文件段串行）。
- 测试验证：`make test-tui` 全绿 + bench 绿 + PTY PASS + 红触发（改错即红还原即绿）。
- 完成标准 A8：全绿 + PASS + 口径同步 + 三数落盘。

## E2-3. 实施顺序、依赖与并发优化（按依赖×风险×收益）

- 依赖图：E2-0(已齐)→T1→T2→T3/T4；T1→T7；T2→T7；T1/T2→T5/T8；T6 独立 docs-only。
- Wave0（docs-only，4 并行，不同文件）：W0a T6 队列审计 + W0b T5 方法空表 + PTY 草稿 + W0c T8 门测大纲（TC 顺延 + gap 行）+ W0d T7 规则草稿（单源名占位符，终稿待 T1/T2）。读多写少 4 并行。
- Wave1（主面，写窄并发 ≤2）：W1a T1 装配先行串行（session.filepane + render 两点 + loop Tick）；W1b T3 校验/映射随后——`render.pas` 同文件段错峰串行，`test_runner` 注册搭 W1b。
- Wave2（热路径 + 卫生 + 证据，2 路窄并发）：W2a T2（plan/undo/highlight 三函数，不同文件可 2 并行）+ W2b T7（双键合一 + 裸调收敛）并行；W2c T4（选区单源 + 粘贴语义）随后；W2d T5 bench/PTY 段 + T8 门测终稿（`bench_tui.lpr` + `pty/` 段错峰串行）。
- Wave3（收尾串行）：T5 五轮回写 → E2-4 最终验收。
- 重型纪律（design-conventions §10）：日常 L1（改哪验哪：`test-tui` 单套件 + docs-check + check-modules + check-duplication + bench_tui 单 bench）；L2 全量 `make test` 仅合 main 前/公共接口变/收尾；L3 全量 `bench-check` 仅热路径/合 main 后/收尾；重型后台 + 心跳（`build/logs/` gitignored，轮询）；编译 `timeout 1500`，bench `timeout 3000`；证据有效期（代码未变绿继续有效；comment-only 跑 docs-check + L1）。
- 落盘节奏：每任务先落盘再下一任务；中断从本章 + `progress.md` 恢复；完工合并回 `findings.md`/`CHANGELOG.md`；卫生（草稿 /tmp；探针 `probes/`、e2e `e2e/`、单测 `tests/`、基准 `benchmarks/`；提交前 `git status` 清单；分支删除等确认）。

## E2-4. 最终验收流程（严格、可执行）

1. 装配闭环：`make test-tui` 全绿（三数落盘）；filepane 只读回归绿；`grep -rn "UpgradeTokens\|HighlightQueueSubmit" src/code888.tui.render.pas src/code888.tui.loop*.pas` 命中；`grep -rn "code888.tui.engine" src/` 零命中。
2. 热路径闭环：等价全绿 + `bench-check` 绿旧阈零改；`grep -rn "NotifyInsert\|NotifyDelete" src/code888.tui.editor.highlight.pas` 命中；`grep -rni "syntect|tree-sitter" src` 零命中；VIEWPORT_200R≤16ms 保持。
3. 高亮闭环：围栏/跨行块内/超限/主题失效/stale 丢弃绿；错位裁决书面行在位。
4. 光标文件闭环：clamp/affinity/多占位/容量/原子写失败不丢绿；`check-duplication` 绿。
5. 度量闭环：§4.4 回写行（场景×中位数×轮数×日期×机器指纹）+ 三行阈值 + PTY PASS + 快照逐字节；未达 5 轮标[未验证]；旧阈 diff 零改。
6. 反哺闭环：`grep -n "DQ1\|DQ2\|DQ3\|GQ5" docs/nextpas-core-bridge.md` 命中 + docs-check 绿；core main 零改动（本轮不开 worktree 证据）。
7. 结构闭环：双脚本绿 + 红记录；`grep -rn "workspace\.git" src/code888.tui.editor.*.pas` 零检出；facade 四族；COMPAT 零新增；口径同步（15 腿/32 Adds）。
8. 全量收尾：`make test` 聚合绿（三数）；`git status --porcelain` 可说明；每步 + 三数入 `progress.md`（E-EDITOR2 编号起止目标改动验证结论下一步），汇总 `findings.md`，对外 `CHANGELOG.md`。
9. 覆盖矩阵：P1..P13 → T1..T8 → A1..A8 逐项勾选无遗漏；[未验证]单列附录 E2-A。

## E2-5. 审查记录（4 轮，本版已修复，只留终版）

- 完整性审查：P1..P13 → T1..T8 → A1..A8 全覆盖；初稿缺 T5 口径订正（14→15/29→32）已补 T5/T7；初稿缺 yaml 错位裁决已补 T3；初稿缺多占位循环归属已补 T4；初稿缺 TOCTOU/flock 后继判据已补 T4；越界（真多光标协同/OT/自研 VTE/第二套引擎/QUIC/DB/窗口持久化）全退为重入判据。
- 一致性审查：初稿 T2 自建线程池与禁第二套矛盾→改为经 core 面单线程 worker；初稿 T1 改 composer 旧签名→改为只增不改旧保留 deprecated；初稿 T5 全链路设新硬门与无基线矛盾→改为基线落盘下轮再定；初稿 T1/T3 并行同改 render.pas→改为段错峰串行；T2 行存二选一未预断分支（实测定）；无任务冲突方向错误顺序矛盾；无过度设计。
- 可执行性审查：每任务到文件/符号级（`session.filepane/render.pas/loop*.pas/editor.*.pas/bench_tui.lpr/pty/*.yaml` + 符号锚，禁硬行号）；验证均为现存目标（test-tui/docs-check/check-modules/check-duplication/bench-tui/bench-check/run-pty-scenes + grep + 缺席/小轮双态）；完成标准全可断言（门测数 + PASS/Skip + 零加时 + 阈值零改 + grep 命中）；[未验证]单列附录 E2-A。
- 并发优化：Wave0 4 路 docs-only 并行 + Wave1 2 路窄并发（render 段错峰）+ Wave2 2 路窄并发（bench/pty 段错峰）+ Wave3 串行；总并发 3-4，读多写少，写窄 ≤2；core worktree 本轮不开，到达刀单开 1 个。

## E2-6. 执行状态（增量追加；每任务落盘后更新）

- **W1b T3 高亮正确性（P6/A3）：已完成（2026-10-16，R16）**
  - 错位裁决落地：`EditorHighlighterFor` 撤 `lgYaml→TTomlHighlighter`（TOML 引擎按 `word =` 判键，与 yaml `key:` 语义不同——书面裁决行在映射函数上方 + `editor.highlight` 头注）；`lgToml→TTomlHighlighter` 对位；首屏 `TomlKeyFollows` 与升级面同判据。
  - 一期矩阵冻结：diff/shell/json/yaml/toml/pascal/python + markdown 围栏；`syntax.pas` +`lgToml`（枚举尾插，改前安全核查零 `ord`/零按序号索引/零序列化）；shell/diff/python/yaml/markdown 升级面留首屏，core 侧新语言高亮器登记 `bridge §6.10 DQ6` 反哺队列（code888 侧不写第二套上色）。
  - 跨行策略冻结（codex hunk 策略 Pascal 重述）：块内保（core `TLineState` 在连续 clean 区间携带）/跨块不保/首屏行级无状态。
  - 超限回落判据（`HighlightCapsOk` 双帽 + `HighlightLineCapsOk` 行帽，含边际值）与五校验 stale（`job_id+path+theme+gen+lang` 全等才应用、零 `JobId` 永不接受）门测在位；调用侧回落接线归 T1。
  - 证据：`test_syntax` 9/0/0；`test_editor` 17/0/0（红触发 16/1 先红后绿）；`grep -rni "syntect|tree-sitter" src` 零命中；`check-modules` rc=0；`check-duplication` rc=0；`make docs-check` PASS；bench `tui.Editor.highlight-upgrade 570 iters / 90.11 µs/op`（log `build/logs/t3-bench-tui.log`，gitignored）+ t18b 四门 PASS（VIEWPORT_200R 0ms ≤16ms = 首屏同步零回归）；core 零改动（本轮不开 worktree）。
  - 执行顺序注记：T3 先于 W1a T1 落地，文件域不相交（T3 未触 `render.pas`）；T1 消费分支裁决（A 直调 / B `TSyntaxView`）不改 T3 已冻结的映射与校验面。
- **core 基线口径变更（2026-10-16，R18）：pin 退役 → 跟随最新 main（不锁 rev）**
  - 口径：开发直接消费最新 nextpas.core `main`；`NEXTPAS_CORE.rev` 只记「最近一次全量验证通过的 rev/date」（非构建门限；门的三分工与刷新口令见 `nextpas-core-bridge.md` §2.4）。E2-0 基线行已同步本口径。
  - 跟进验证（本 Plan 的编译基线即最新 main）：解包树 `865e00673d` 上 `make FULL=1 test` 全量绿（40 套件 2235/0/6，rc=0；含 `test_syntax` 9/0/0、`test_editor` 17/0/0），sibling 检出 `2569a31c68` 上两套 26/0/0；记录已由 `make core-record` 刷新到该 rev。
  - 结论：最新 core main 满足 T1–T8 现存依赖门面（`fs.WriteAtomic` / `process` 全族 / `tui.widget.syntax` 三高亮器），**本轮无需 core 反哺**；后续落码按同口径编译，core 缺能力时才按 AGENTS.md#7 开 worktree 反哺。
- **W1a T1 装配收口（编辑态机 + 会话编辑子面 + loop 泵 + render 消费）：已完成（2026-10-16，R20）**
  - 四裁决落码（CONTRACT §E1.1，书面先行）：①写入路径 = 分支 A——扩窄口，窄口只报事实（verdict/dirty 枚举留 TUI），原子写在**桥内**经 `nextpas.core.fs.WriteAtomic` 兑现；拒分支 B（叶子直引 fs 写面）；②渲染消费 = 分支 A——`render` 单元级函数 `TuiEditorLineTokens` 直调 `UpgradeTokens` 接既有 `TTuiToken` 行流，`TokensCached` 不动（scrollback 行号与文档行号不同源）；③产品面承载 = 右栏文件窗编辑页——`Enter`（原 `fpoPreview` 死胡同）改名 `fpoActivate` 出 `efFileOpen`，四页只读语义与预览封顶原样；④core 七值 → TUI 七值映射（`tkDirective→tkType`）。
  - 新增单元：`code888.tui.editor.filestate`（编辑器纯态机：打开裁决/归一/行切分/页顶跟随/键路决策/保存生命周期/外部编辑/升级泵；零 I/O、零线程、零 app 域依赖，S2 域）+ `code888.tui.session.editor`（`TEditorPageCtl`：键先问、生命周期转发、页头/正文行 token/光标块/页脚渲染，session 域）。契约补注 `EditorPageTop`/`FollowCursor`——`FTopRow` 唯一写者，光标不再走出窗口（原 §E1.3 API 只有读口，属落码中发现并补齐的契约洞）。
  - 装配面：`port.pas` 三窄口方法（`IWorkspacePort.ReadFileText` / `IRunPort.FileSave` / `IRunPort.ExternalEditRun`）+ `runtimeport.pas` 桥实现 + `tuitest.fakeport.pas` 真源替身；`loop.pas` `EffectToPort` 三分支接窄口（窄口缺席 fail-closed：状态行/页脚行文，不静默）+ `OnTick` 升级泵（提交 → 取件 → 五校验 → 分片推进）；`render.pas` 消费面（`kTuiEditorTokenCap = 256` 单行帽）。
  - 证据：`test_editor` **29/0/0**（本轮新增 12 腿：filestate 纯面 9 + token 消费 1 + 装配腿 1 + 无窄口 fail-closed 1；红触发先红后绿——`TestLoopEditorNoPort` 首版按「全窄口 nil」写，撞上 `EffectToPort` G12 全 nil 守卫后改「留一个窄口」才成立，属真缺陷暴露）；只读回归 `test_loop` 92/0/0、`test_session` 234/0/0、`test_input` 15/0/0；A1 判据命中（`render.pas:386 UpgradeTokens` + `loop.pas:1191 HighlightQueueSubmit`）。
  - 性能（探针 `probes/e2t1_editor_perf_probe.lpr`，日志 `build/logs/e2t1-perf.log`，`-O1` 与 Makefile 同 flags，预热 4 取样 20）：①10k 行（243 780 字节、视口 200×60）**冷开首屏 7.07ms、p50 5.51ms**（上限 16ms ✓；升级面真建成、前沿 -1、泵活跃——判据走的是真路径）；②保存侧 TUI 工作量 p50 ≈ 1µs ✓、保存后帧 p50 2.8ms ✓、泵单拍 p50 24µs（24 拍前沿 -1→1535，泵真推进）✓；③真盘补测（同 `runtimeport.FileSave` 口径：`Exists/Stat` + `StringToBytes` + `WriteAtomic`）：**盘上目录 p50 8.1ms**（与会话生命周期合成 9.6ms / max 20.5ms）、**tmpfs 同路径 p50 0.31ms** → 该量随目标盘而变，非 TUI 侧工作量；同时证实 `WriteAtomic` 形态 = 建临时件 + 写满 + 文件 fsync + rename + 目录 fsync。
  - 后续项（登记不落码）：**保存异步化**（大文件落慢盘时该帧可延迟半个到 1 个帧预算；③ 段实证，T2 落「写移出 TUI 线程 / 完成回调」）；BOM/CRLF 保真（§E1.6 已列）；启动即列 session/workspace root；T2 行表增量 / T4 光标选区文件语义 / T7 结构卫生；core 反哺 **E2-T1-1**：`SplitCommandLine` 在 core 仅实现私有（桥侧过渡 `BridgeSplitCommandLine`），待 core 出面后收敛（AGENTS.md#7 开 worktree）。
  - §4.2 悬空指针裁决：`nextpas-core-bridge.md` §4.2 的 E-EDITOR 注「见 §E1」现解析到本仓 CONTRACT §E1（该节已落），**无需改文**。
- **W2a T2 热路径 core 侧地基（唯一改动漏斗 + 精确跨度 + 整篇作废）：core 侧已完成（2026-10-16，R22）**
  - 落码（core worktree `task/code888-w2a-hotpath-20261016`，基线 `2569a31c68`，4 提交）：`98bb8bbeca` `CursorRowCol` 单趟走查（行号=纯字节 `#10` 计数、列=grapheme 只扫当前行）+ `CleanLineCount` 真干净前缀；`f3a63fbd3f` 新模块 `nextpas.core.text.lineindex`（`LineIndexBuildEditor` + O(改动) `LineIndexSplice`）；`ce74c5c67a` `TSyntaxDoc.ResetDoc` + 短路上界 `<=`→`<`（修 `FLineTokenLen[FLineCount]` 越界读 4 字节）；`d350ab6689` `input_editor` 唯一改动漏斗（`TEditorEditSpan`/`EditSpan`、O(1) `LineCount`、光标行缓存、锚定跨度语法同步、`ReplaceWhole→ResetDoc`、空改动只归位光标不动 `Gen`）。
  - 与 §T2 裁决表的三处偏差已回写该节（`IsCleanTo`→`CleanLineCount`；加性 `CaretByte` 不采用；「6 处调用点」→ 8 处 + 包装层），均为落地实测后的命名/接口面修订，不改变裁决方向。
  - 证据：`test_tui_widget_input_editor` **56/0/0**（新腿 3：文档同步逐单元格 diff、光标行缓存差分含 120 步种子风暴、EditSpan 拼接契约含 300 步种子风暴）、`test_tui_widget_syntax` **41/0/0**（新 `TSyntaxDoc.ResetDoc` 腿含 hazard witness）、`test_lineindex` **10/0/0**；**红**：HEAD 源码 + 新腿 → **54/1**（`Doc sync after mutations: CutSelection doc sync: fg at 0,0`，旧代码 CutSelection 不通知语法文档），**红**：`-Cr` 探针 → `Runtime error 201 … EnsureCleanTo line 699` → 修复后 `PROBE OK`；**53 条既有腿零改且全绿**。日志 `build/logs/core-funnel-{red,run6}.log`、`core-syntax-{run2,rc-red,rc-green}.log`、`core-lineindex-run1.log`。
  - 遗留（R23 已结清大部分）：app 侧消费**已落**（`GetLineP` 零拷贝 / 单串 + 行首索引 / 每帧一次 `CursorRowCol` / 内容欠账仲裁，见 §T2 「W2a app 侧落码回写」）；`ResetDoc` **已接线**——app 整篇替换走 `ReplaceContent`（`filestate.pas:345`），core 内 `ReplaceWhole` 即 `ResetDoc(FLineCount)`（`input_editor.pas:815`），非「已备未用」；core 分支 **5 提交**（最新 `b78fb61ea2`：撤销史字节预算）**未合 core main**（nextPas `AGENTS.md` §7 需 landing lane，禁止直合；落地走 `landing/<task>-YYYYMMDD` + `make landing-check` 绿 + ff-only）。
- **W2b T7 结构卫生（P13 裸调族首切）：已落（2026-10-17，R26）**
  - 裸 `System.*` 折叠族收敛 core `text.conv`（四单元）+ `check-modules.sh` T7 守卫（折叠家族零容忍 / 非内建冻结 `T7_BARE_MAX=33` / 内建豁免）+ 差分探针 `probes/t7_system_fold_probe.lpr`。证据与门见 §T7 「W2b T7 首切落码回写（R26）」块：探针双跑 `diff` EMPTY（`pairwise-diffs=0`）、`test_tui_syntax` 9/0/0、`check-modules`/`check-duplication`/`docs-check` 三绿（`ttest_entries=3044`）。
  - 落地经过（披露）：该提交原为子代理产物（`afeee3a1`）——孤立在旁枝、未进历史、且差分证据**零落盘**；R26 先 cherry-pick 进本线（`1da6ac16`）并**自造同源差分证据**（基线单元从 `39982ab5` 抽取编译），随后补门与记录。线亦同步保护为分支 `2026-10-16-92154031`（此前 detached HEAD）。
  - 余项（t-g5）已由 W2d（R27）结清：P7 双实现折叠、COMPAT ≤28、插入排序帽书面、规则20 引用、`editor.plan/undo` 退役判定（见下 R27 条）。
- **W2c T4 光标选区文件语义 + W2d T7 余项：已完成（2026-10-17，R27）**
  - T4：core 加性读面 `CaretByte`/`SelectionSpan` 消费（core worktree `task/code888-w2a-hotpath-20261016` 第 6 提交 `d5743101c8`，**未合 core main**）；tab 显示宽单源 `CODE888_TUI_TAB_WIDTH=4`（`ScrollbackExpandTabs`/`TabWidth` 死面删除）；选区渲染投影 + 页头字节列换算；CRLF/BOM 往返（`editor.doc` 四纯函数 + `Open/SaveBegin` 形参）；粘贴路由单点 `TuiSession.PasteTerminalText` + 编辑页文件帽拒绝不截断；空文件行窗真缺陷修复（`LineWindow` 直读行首表）。证据与三仓对照见 §T4「W2c T4 …（R27）」块。
  - T7 余项：P7 双键合一（`PaintContentRow` 唯一实现 + `DoRender` 单调用点）+ 规则 21 守护；计数口径入 `check-modules`（COMPAT=17 / REMOVAL_IN=113 / tools.pas=28）；排序帽书面；规则 20 引用同步；`editor.plan/undo` 退役；`T7-EDITOR-DEEP` 守卫。证据见 §T7「W2d T7 余项…（R27）」块。
  - 门：`make test-tui` **31 套件 1015/0/0 rc=0**（`test_editor` 37/0/0、`test_session` 235/0/0、`test_version` 21/0/0）+ `check-modules`/`check-duplication`/`docs-check` 三绿（`ttest_entries=3053`）+ bench `t18b` 四门 PASS + `editor_probe PROBE_RC=0`。
- **T5 g3c 高亮字节帽并文件帽（512KiB–1MiB 死带裁决）：已完成（2026-10-17，R28）**
  - 裁决：`CODE888_TUI_EDIT_HIGHLIGHT_MAX_BYTES = CODE888_TUI_FILE_MAX_BYTES`（单源并帽）——R28 前字节帽 512KiB < 文件帽 1MiB，形成「可开面但整篇无升级面」死带（w2a 探针第三档 963 780B 即此带）；并帽后可开面必有升级面（字节维），行维 10000 逻辑行 / 行长 4KiB 帽保留（codex 锚）。
  - 成本论证（泵语义直读）：`loop.pas` 泵每拍 `UpgradeToLine(Frontier + SLICE=64)`；core `EnsureCleanTo` 限步 `MaxLines=2000` + 状态稳定短路（下游 token 已缓存且行态不变 → 整篇标净）→ 冷开整篇欠账上界 `⌈行数/64⌉` 拍（10k 行 = 157 拍）且自顶向下（视口 1 拍内即净）；稳态逐键 1 拍排空。
  - 实测（`build/logs/r28-band-probe.log`，loadavg 20.02 保守环境，report-only=off）：band 顶档 963 780B/10k 行宽行 —— 升级面建成（前：无）、冷开 9.133ms（前 8.432；+0.7ms ≈ D2 升级面冷建 1.234ms 量级）、逐键 apply p50 1.142 / 帧 1.925 / 排空 1.824 / 合计 **4.906ms**（≤16ms 预算三成）、排空 **1 拍**、D3 最坏单拍 0.052ms、D7 撤销驻留 2 928KiB @941KiB 文本（≤2×4MiB）→ 三档 **TARGET 全绿 / struct 0 fails**（`RESULT: PASS`）。
  - 三仓对照：grok-build `EDIT_HL_MAX_BYTES=2MiB` / `EDIT_HL_MAX_LINES=50k`（超帽降级 HunkOnly，`crates/codegen/xai-grok-pager/src/scrollback/blocks/tool/edit.rs:44-49`）；codex 三帽 512KiB/10k/4KiB（原始锚）。借：帽=成本护栏 + 超帽降级不失败 + grok 逻辑行口径；拒：直接抄 2MiB（文件帽 1MiB 是独立产品门；band 裁决治「两帽解耦」，抬文件帽须独立裁决 + 实测，不搭车）。
  - pin 先红后绿：仅改常量 → 红 `20 passed / 1 failed`（`highlight bytes 512KiB`，`build/logs/r28-test-version-red.log`）→ pin 改 1MiB + `no dead band (highlight bytes == file cap)` 等式腿 → **21/21** 绿（`r28-test-version-green.log`）。
  - 门：`make test-tui` **31 套件 1015/0/0 rc=0**（`test_editor` 37/0/0）+ `make test-version` **21/21** + `check-modules`/`check-duplication`/`docs-check` 三绿（`ttest_entries=3053`）；日志 `build/logs/r28-*.log`。
- **T5 g4 真链基准三行阈值化 + t18b Editor 三门：已完成（2026-10-17，R29）**
  - 落码：`bench_tui.lpr` 两行退役语义**换源重立**（R27 随 `editor.plan/undo` 退役的 plan-apply/undo-push → 现单源 `TEditorFile`→core 单漏斗键路）：`tui.Editor.edit-apply`（1KB 档 64 行 ×100 `KeyOp` 键；自检 = 行数不动）+ `tui.Editor.undo-push`（1KB ×200 对「键 + Undo」自还原；自检 = 文本回基线 + `UndoBytes ≤ UNDO_MAX_BYTES`，常量引 core 单源不硬编）+ `tui.Editor.highlight-upgrade`（200 行 pascal 全量 `UpgradeToLine`；自检 = `HasDocUpgrade` + `CleanLineCount=200`）→ Adds **29→32**。t18b 门**只增不改**：`EDITOR_EDIT_APPLY / EDITOR_UNDO_PUSH / EDITOR_HL_UPGRADE` 三门（绝对 16ms = §E1.7 帧预算 + 相对 t00×1.10+1ms，`TUI_BENCH_BASELINE_EDITOR_*_MS` 可覆写，失败 `Halt(1)`）；旧四门零改（五轮 5/5 PASS）。
  - 阈值（K121 初值 ×5 备查转正，旧阈零改）：300ms 门窗 **5 轮最差中位数 ×5**（证据 `build/logs/r29-bench-300-r[1-5].log`）——`edit-apply` 最差 218.95µs→**1095**；`highlight-upgrade` 最差 98.21µs→**491**；`undo-push` 最差 1.17ms→**5850**；紧门 438/196/2340（=最差×2）/WARN =最差×1.25（锚 `scripts/bench-check.sh` E-T5 注）。
  - 门/证据：`FULL=1 make bench-check` **rc=0 全部断言通过**（`r29-bench-check.log`；Editor 三行 168.10/87.22/1080.00µs **PASS**；两处既有 WARN `DiffInto.idle-zero`/`multi-dirty10` 自 2026-09-28 同读数、属渲染 diff 面与本轮零交集）+ `FULL=1 make bench-tui`（200ms）**rc=0 七门全 PASS**（`r29-bench-tui.log`）+ w2a 热路径探针三档 **`RESULT: PASS (struct 0 fails / target red 0)`**（`r29-band-probe.log`：顶档 963 780B 冷开 9.075ms / 排空 1 拍 / D7 驻留 2 928KiB）+ e2t1 真链探针 **`RESULT: PASS (0 fails)`**（`r29-e2t1-perf.log`：① 打开 p50 3.139ms、首帧 0.823、合计 3.968、冷开 4.334（≤16ms 预算）；② 保存两尺寸入队 0.037/0.040ms、在飞最差 ≤0.073ms、交付墙钟 24.23ms ≥ 24ms 注入；③a 纯盘 p50 38.2ms / ③c tmpfs 0.229ms（随目标盘变，非 TUI 侧工作量）、③d 真盘全链在飞最差拍 0.137ms、磁盘字节 = buffer 文本）。
  - 文档同步：`PERFORMANCE.md` §4.1 谱系 29→32（E-T5 三行 + 阈值指针）；`test-gap-matrix.md:28` bench 行名同步（`plan-apply`→`edit-apply`）；`focused-gate.md` `test_editor` 腿数订正 **17→37**（R27 后实测 `37 passed, 0 failed`，`build/logs/r27-test-editor-final.log`；计划期「14→15」表述已被历史推进取代）。
  - 度量面口径（本刀属度量/门禁面，非产品面；产品面三仓对照沿用 E-T5 章）：借项目既有双层门（FAIL=THR×0.40 / WARN=THR×0.25）+ K121 生成器流程（初值 ×5 转正、下轮按紧门自然收紧）；拒改旧四门与旧阈（零改纪律）。`benchmarks/bench-slow-thresholds.txt` 零 diff。
- **T5 g6 PTY 双闸复核 + smoke ×2 + §4.4 五轮中位数回写：已完成（2026-10-17，R30）**
  - PTY 双闸（R27/R28 变更面复核）：`make check-tui-pty` **rc=0 —— 56/56 场景 PASS**（tmux 后端含编辑器三场景；3 pty-smoke 索引按 K15 分工归 `smoke_tui.py`）；`make check-tui-snapshots` **rc=0 —— 56/56 快照逐字节 PASS**（零漂移、未 `--regen`）。证据 `build/logs/r30-pty-scenes.log` + `r30-pty-snapshots.log`。
  - smoke ×2：`FULL=1 make smoke-tui` 两连跑 **rc=0 / rc=0**（每跑 30 PHASE 轮 + `SMOKE OK` 全轮清单，含 round8.11/8.12 /review 与干净退出）。证据 `build/logs/r30-smoke-1.log` + `r30-smoke-2.log`。
  - §4.4 回写：新增单源脚本 `e2e/pty_scene_latency.py`（`make pty-latency`；注入→断言命中差值 = 单轮延迟）+ 实测（PERFORMANCE §4.4 新行）：编辑器三场景 ×5 轮中位数 **editor-open-first-paint 51.96ms / editor-plan-undo 50.50ms / editor-upgrade-save 51.56ms**（120×40 + 真 tmux 3.5a + dist 级 `-MObjFPC -Sh -O2 -Xs -XX` 二进制 sha256 `89e181ce…`；机器指纹 core `d5743101c8` + fpc 3.3.1 + 44 核 + 64GB + loadavg 15.59）；完整 App 六场景（live 输入）与 grok 对端仍 `[未验证]`（单列不虚构）。证据 `build/logs/r30-pty-latency.log` + `r30-probe-dist-build.log`。
  - 文档同步：PERFORMANCE §4.4 新行（数字+指纹+脚本指针）；`pty-harness-ruling.md` 落点补脚本行；`Makefile` 计数注释订正（K15 45→59 场景 = 56 tmux + 3 pty-smoke；快照门 45→56）。
  - 卫生门复核（提交前）：`make docs-check` rc=0（gen-test-count PASS / 相对链接全 OK）+ `make check-modules` rc=0（261 单元）+ `make check-duplication` rc=0。证据 `build/logs/r30-hygiene.log`。
- **E2-4 九步最终验收 + P1..P13 → T1..T8 → A1..A8 覆盖矩阵：已完成（2026-10-17，R31）**
  - ① 装配闭环：`make test-tui` **rc=0 —— 31 套件 1015/0/0**（`test_editor` 37/0/0、`test_tui_session` 235/0/0、`test_tui_syntax` 10/0/0、`test_loop` 93/0/0）；grep 装配锚命中 `UpgradeTokens`（`src/code888.tui.render.pas:385`）+ `HighlightQueueSubmit`（`src/code888.tui.loop.pas:1238`）、`code888.tui.engine` 零命中、filepane 只读回归腿随全绿。证据 `build/logs/r31-test-tui.log`。
  - ② 热路径闭环：`FULL=1 make test` **rc=0 —— 40 套件 2238/0/6**（逐套件三数重数合计；含 check-modules/check-duplication/docs-check/check-core-negatives + `gen-test-count: PASS`（`ttest_entries=3053`））；`FULL=1 make bench-check` **rc=0 —— 五段「全部断言通过」**（旧阈零改：`benchmarks/bench-slow-thresholds.txt` 波内零 commit，最后改动 `573de024` 2026-10-08；Editor 三行 169.20/91.78/1070.00µs **PASS**；两处既有 WARN `config.Reload.3layer` 2320.00µs / `tui.DiffInto.idle-zero` 0.25µs 属既有面、门不拦）+ `FULL=1 make bench-tui` **rc=0 —— 七门全 PASS**（DELTA_10K / COMPLETE_2000 / SELHASH 200/200 / **VIEWPORT_200R 0ms ≤16ms** / EDITOR_EDIT_APPLY / EDITOR_UNDO_PUSH / EDITOR_HL_UPGRADE）；grep `NotifyInsert|NotifyDelete`（`src/code888.tui.editor.highlight.pas:318/320`）命中、`syntect|tree-sitter` 零命中。证据 `build/logs/r31-test.log` / `r31-bench-check.log` / `r31-bench-tui.log`。
  - ③ 高亮闭环：围栏/跨行块内/超限/主题失效/stale 丢弃随 `test_editor` 37/0/0 全绿（R16/R27 回写块口径）；错位裁决书面行在位（`src/code888.tui.editor.highlight.pas:138-141`，`EditorHighlighterFor` lgYaml 不映射）。
  - ④ 光标文件闭环：clamp/affinity/多占位/容量/原子写失败不丢随 `test_editor`/`test_loop` 全绿（R25/R27 回写块口径）；`check-duplication` rc=0（含规则 21 与编辑家族单源条目）。
  - ⑤ 度量闭环：R30 已落（PTY 双闸 56/56 + 快照逐字节 + smoke ×2 + §4.4 三场景 ×5 轮中位数 + 机器指纹），R31 复跑保持绿（② 全量 + bench-tui 七门）；旧阈零改（见 ②）；未达 5 轮项保持 `[未验证]` 不虚构（附录 E2-A）。
  - ⑥ 反哺闭环：`grep -n "DQ1\|DQ2\|DQ3\|GQ5" docs/nextpas-core-bridge.md` 命中（GQ5 `:1002`；DQ1/DQ2/DQ3 `:1010-1012`）+ `docs-check` rc=0（`docs: all relative links OK`）+ **core main 零改动**（lane worktree 分支 `task/code888-w2a-hotpath-20261016` 头 `d5743101c8` 干净；core 主检出 56 脏文件属其自身在途分支 `fix/canvas-docstore-rowfromrle-boolean`，与本次零交集）。
  - ⑦ 结构闭环：`check-modules` rc=0（261 单元，尾行含 `T7 bare System.* converged` + `T7 editor family pure`）+ `check-duplication` rc=0（规则 21）+ `grep -rn "workspace\.git" src/code888.tui.editor.*.pas` 零检出 + facade 四族保持 + 口径计数 COMPAT 17 / REMOVAL_IN 113 / tools.pas 兼容转发 28（≤ N2 冻结上限 28）+ 口径同步（现行 `test_editor` 37 腿，替代计划期「15 腿/29 Adds」表述）。
  - ⑧ 全量收尾：FULL test 聚合绿（②：2238/0/6）+ `git status --porcelain` 干净（记录批后复核）+ 三数入 `progress.md` R31 + 汇总并入本块（**不另立 `findings.md`**——本仓单源纪律：本章 §E2-6 + ROADMAP §8 + progress 三处即汇总主源，避免文档多源）+ `CHANGELOG.md` 快照滚动（同批 B）。
  - ⑨ 覆盖矩阵（P1..P13 → T1..T8 → A1..A8 逐项勾选无遗漏；判据 = 本轮实测 + 各刀回写块证据）：

    | P | T | A | 判据（本轮复核指针） |
    |---|---|---|---|
    | P1 装配断裂 | T1 | A1 | ① test-tui 1015/0/0 + 装配锚 grep 命中 + engine 零 |
    | P2 击键热路径 | T2 | A2 | ② `edit-apply` 169.20µs PASS + R25 保存异步化（入队 0.033ms 探针 PASS） |
    | P3 undo 全文快照 | T2 | A2 | ② `undo-push` 1070.00µs PASS（core 双帽 4MiB 预算，R24） |
    | P4 高亮增量 | T2 | A2 | ② `NotifyInsert/NotifyDelete` 命中 + `highlight-upgrade` 91.78µs PASS |
    | P5 泵三无 | T1 | A1 | ① `HighlightQueueSubmit` 命中（R20 loop Tick Pump 接线） |
    | P6 语言错位 | T3 | A3 | ③ 错位裁决书面行在位 + 一期矩阵冻结（R16） |
    | P7 渲染双键 | T7 | A7 | ⑦ 规则 21 + `PaintContentRow` 唯一实现/单调用点（R27） |
    | P8 行列换算五实现 | T6 | A6 | ⑥ DQ/DQ3/GQ5 命中 + docs-check 绿；双写疑点并入 A6 口径（判非双画：`TScrollbackViewportFacade.Build` 单调用点 `model.pas:310` + 块行流按块惰性单次缓存 `render.pas` `FlowFor`） |
    | P9 光标选区 | T4 | A4 | ④ caret/选区/CRLF-BOM 腿随 `test_editor` 全绿（R27） |
    | P10 文件语义 | T1/T4 | A1/A4 | ④ 原子写失败不丢 + owner 落 `session.filepane`（R20）+ `check-duplication` |
    | P11 粘贴缝 | T4 | A4 | ④ 粘贴路由单点 `PasteTerminalText` + 文件帽拒绝不截断（R27） |
    | P12 度量空 | T5 | A5 | ⑤ R30（PTY 56/56 + §4.4 中位数）+ ② 三行阈值 1095/491/5850 |
    | P13 结构债 | T7 | A7 | ⑦ 双脚本 rc=0 + COMPAT 17/REMOVAL_IN 113/转发 28 + 排序帽书面（R27） |
    | T8 门测基准收尾 | T8 | A8 | ⑧ 本轮 FULL test 2238/0/6 + bench-check 断言全过 + 三数落盘 |
- 待执行（E2-3 波序口径，R31 收口）：T2 全闭合（R22 core 地基 → R23 app 消费 → R24 P6 字节预算 → R25 保存异步化；探针 `RESULT: PASS`）；W2b/W2d T7 已落（首切裸调族 R26 + 余项 P7/计数口径/排序帽/规则20/退役 R27，见上）；W2c T4 已落（R27，见上）；T5 帽带裁决已落（R28）+ T5 度量 g4 已落（R29）+ T5 度量 g6 已落（R30）；**T8 门测基准收尾与 E2-4 九步最终验收已落（R31，见上：覆盖矩阵勾选无遗漏）——本 Plan 执行完毕**（余用户待决项：core landing / worktree 处置，另账）。

## 附录 E2-A 不确定项（标 `[未验证]`，不得当事实）

- 全量 `make test`/`bench-check` 原「本轮[未重跑]」**已结清**（R31：`FULL=1 make test` 40 套件 2238/0/6 rc=0 + `FULL=1 make bench-check` rc=0 五段全部断言通过 + `FULL=1 make bench-tui` rc=0 七门全 PASS；证据 `build/logs/r31-*.log`）。
- `check-modules/check-duplication` 已于 W2b T7 首切（R26）重跑、并于 W2c/W2d（R27）复跑：R27 `check-modules` rc=0（含 `T7 editor family pure`）+ `check-duplication` rc=0（含规则 21）+ `docs-check` rc=0（`light_binaries=67 / ttest_entries=3053`）——原「终稿以 T7 落盘实测为准」的挂账结清（余项见 §T7 回写块）。
- 现行 tests 全量套件/条目以 ROADMAP §8 为准（本章引用快照不复述为现行断言）。
- `TSyntaxDoc` 内部行存、`TInputEditor.RenderContent` 行级增量、`RECENT_MAX/PumpTail` 沿用 D 章口径本轮不重断言（T1/T2 落码复核定分支）。`WriteAtomic` fsync/rename **已复核并出量**（T1 ③ 段：形态 = 建临时件 + 写满 + 文件 fsync + rename + 目录 fsync；243KB 盘上 p50 8.1ms / tmpfs p50 0.31ms），从本清单移出。
- 真实 buffer owner（identity 分配/行表/视口/tick/线程化）→ 落 `session.filepane` 装配（R20）；`session.paste` 拒绝/pending 与 `Notify` 调用方接线 → 粘贴路由单点 `TuiSession.PasteTerminalText` + `NotifyInsert/NotifyDelete` 接线（R22–R27）；yaml 错位意图归属 → 书面裁决行 `editor.highlight.pas:138-141`（R16）；首饰双写互斥性 → 判非双画（`TScrollbackViewportFacade.Build` 单调用点 `model.pas:310` + `render.pas` `FlowFor` 块行流按块惰性单次缓存），并入 A6 口径。以上 R31 复核：源码在位 + 全量绿。
- 对照仓行号为 2026-10-16 只读快照（grok/codex/opencode main 演进后漂移，语义以本章 + `reference-codebases.md` 为准）。

本章为 E-EDITOR2 最终版本；Plan 已执行完毕（R31，见 §E2-6 回写块与覆盖矩阵），无其他已知遗漏或冲突。
# Session索引与导出分享面硬化整改 Plan（Y-series · 2026-10-14 · 现行单源追加章）

> 关系声明（一事一主源）：本章是当前目标 `Session索引与导出分享面硬化：真分页+FTS单源+健康快照+export/share口径` 的实施主源。前任 S-series 章（`# session索引真分页/mmap与FTS分词接线整改 Plan`，2026-10-13）保持不动：S-T1..S-T7 的 cursor 形状/审计结论/整形函数名为已落盘事实，本章只收敛其后残留 Y-G1..Y-G12，不复写 S 章冻结语义。`docs/session/CONTRACT.md §6.2.1/§6.3.3-§6.3.6/§6.6.2/§6.6.4`、`docs/session/tests/focused-gate.md`、`docs/nextpas-core-bridge.md §6.10 GQ1`、`docs/plans/ROADMAP.md` 为约束与验收来源。
> 目标：列表与事件真分页收口为索引级实现、FTS 双通道对称+分词单源+打分诚实化、健康快照从浅计数收口为可对账视图、export/share 口径冻结+残留单源收尾；最佳形态、模块化、性能、高级感、复用度、稳定性、完整性。
> 锚点：`docs/session/CONTRACT.md §6.2.1/§6.5/§6.6.2/§6.6.4/§6.3.3-§6.3.6`；`docs/session/tests/focused-gate.md`；`docs/nextpas-core-bridge.md §6.10 GQ1`；S-series 章（本文件）；`docs/reference-codebases.md §3.1`。
> 范围冻结（一次主攻 session 单模块，先读 CONTRACT 再实现再 `tests/session` 绿）：允许改 `src/code888.session.index.pas`、`src/code888.session.core.pas`（只读谓词与扫描单源）、`src/code888.session.pas`（门面接线）、`src/code888.session.export.pas`（残留单源收尾）、`src/code888.session.checkpoint.pas`（折叠口径入表）、`tests/session/test_session.lpr`、`benchmarks/session/`（新建目录+bench+夹具脚本）、`scripts/bench-check.sh`（阈值登记）、`scripts/check-duplication.sh`（分词/错误文本单源规则）、指针文档（session-CONTRACT §6.2.1/§6.6.2/§6.3.3-§6.3.6、focused-gate、bridge §6.10、tui-CONTRACT §322-324、SESSION-TREE 双通道注记）。越界禁区（另刀，只留判据）：core 分词/mmap/JSON 流式实现（本章 core 零改动不开 worktree，只做 GQ1 状态同步；反哺触发时按 AGENTS.md #7 另开 worktree）、SQLite 家目录（D19 明确拒绝，不建任务）、真指针 fork/冷 `.zst`/增量追尾真实现（仍后移，只留接口形状）、opencode `LIKE` 主路径/全量 `stream()` 攒内存（明确拒绝，只留小库兜底）。
> 纪律：底层只 `nextpas.core.*` facade，禁 RTL 直用；一次主攻一个模块；关键设计写借鉴/拒绝/理由，实现不 `uses` 对照仓；本章 core 零改动不开 worktree。

## Y0. 基线事实（2026-10-14 只读证据，不猜）

- 真源与派生：权威唯一 `events.jsonl`（Event 追加流），`meta.json` 可重建缓存，外置 `sessions/<wkey>/index.json`（`{version:1,entries:[meta同形]}`）为派生缓存，可删可重建。单源 `src/code888.session.index.pas`；`IndexWrite` 全量装配 + `WriteAtomic` 全量发布；`IndexRead` 经 `ReadFileText` 整读 + `TryJsonParse` 整解析；`SessionIndexRebuild` 经 `ListSessions` 真源全扫 + 回写；`SessionIndexUpdate` 单 peek 单 upsert 但 IO 仍全量写回；`SessionIndexList` 失败即重建后内存隐藏过滤。
- 分页现态（签名落地、语义浅）：`SessionIndexListPaged`（`index.pas:532-589`）先 `SessionIndexList` 全量再内存 keyset 切片（`IsOlder` 内嵌谓词 `(UpdatedAt,Id)` 双键 + `limit+1` 探边 + `AMore/ANext`，`limit<=0` 全量，非法 cursor 从头）；`SessionEventListPaged`（`core.pas:2866-2925`）`ReadFileLines` 全文 + 单遍计非空行 `Seq` + `afterSeq` 后取 `limit+1`。`mmap` 在 `src/` 零命中；`content_hash`/租约/bootstrap 缺席（CONTRACT §6.5 后移）；`benchmarks/session/` 缺席（CONTRACT §6.6.4 明示不建）；`bench-check.sh` 唯一 session 行为 `session.Compact.1000-msgs`，无索引/FTS/分页阈值。
- FTS 现态：谓词单源 `SessionMetaMatchesQuery`（`core.pas:2455-2461`，`LowerCase` ASCII 形，空 needle 即 True）；双通道分叉——A 缓存路 `SessionIndexFind`（`index.pas:289-313`，空 query 即全量无帽）→ 门面 `TrySessionFindBrief`（`session.pas:414-445`，无阈值门、无 50 帽）→ `server.presence.pas:105`；B 真源路 `CollectSearchMatches`（`session.pas:476-528`，空参/阈值 `<100` 即空 + 按匹配数 `FtsCapHits` 帽）→ `GlobalSearchSessionHits/Briefs` → `tui.session.nodemodal.pas:752-809`（`Run` 实调 `Briefs`，命中 0 即回退 `Fallback`）。`SessionIndexFindRanked`（`index.pas:319-407`）同召回集 + `FtsBuildMatchQueries` + `FtsScoreBM25Lite` 降序 + 三处 `FtsCapHits` 帽（R-G30 已补），生产零调用方（仅门测直驱）；`FtsTokenize`（`index.pas:409-439`）ASCII 回退（CJK 产空 token，`FindRanked:354-360` raw 保底）；`FtsScoreBM25Lite`（`index.pas:446-469`，`k1=1.2,b=0.75`，无 `ln`）调用点传 `ADocLen==AAvgLen` 使长度归一恒 1（tf 二值化 + df 子串 + 先全量冒泡后截帽）；`CkptFtsTokenize` 已委托 `FtsTokenize`（`checkpoint.pas:545-549`），匹配侧仍 `LowerCase`（`:589-590`）未入折叠对照表；`SessionIndexUpdate` 已有一生产调用（`session.pas:223-231 ForkSessionEx` 增量 upsert，失败吞错降级），FH-C/S 章“零调用”事实行过期一半。
- 健康现态：`TSessionMeta` 16 字段（`core.pas:70-93`）；写侧唯一派生点 `SnapshotMetaLocked`（`:668-688`，`EventCount:=FEventTotal` 全量 vs `MessageCount/LastUserText/Rounds` 内存 2000 窗径）；`SnapshotOf.EventCount` 全量口径（`:1370-1390`）；`TSessionSnapshot` 无 `UpdatedAt/Hidden/Provider/Rounds/EventTotal` 不可当健康用；磁盘探针 `CountEventLinesOnDisk`（`:2805-2831`，fail-open 返 0）+ `DiskHasMoreEvents`（`:2833-2863`，meta 先信、缺/坏回退行数，禁传窗口值）；唯一类健康快照 `SessionIndexHealth`（`index.pas:663-689`，可读即 Healthy + `NumScanned/BytesRead/BootstrapGen`，`Skipped/Unchanged` 恒 0，无真源对账、无租约/漂移检测）；`remediation` 已登记 meta 先信 vs S13“meta 不可用”矛盾另刀未修。
- 导出分享现态：`ExportSessionToJson`（`export.pas:652-798`）`edLink` 先过三态门 → `LoadSessionById` → `ReadFileText(events.jsonl)` 整读 → 8MB（`EXPORT_MAX_BYTES`）预检 → 非空 WAL 逐行回放（坏行 fail-closed 无半文档）/空 WAL 回退内存快照（2000 窗口径）→ `ExportDoc{version:1,session,workspace,sanitized,destination,events[],redactions,events_count}`；`SanitizeText` 双形（secret 键 `:/=` + `Bearer` + PEM 整块 + JSON 转义双形 + 干净零拷贝）；三态 `TShareMode`（空=manual，未知→disabled+理由）+ env `CODE888_SHARE` 覆盖 + `ShareLinkAllowed` link 三态恒拒各给理由/file 不过门放行；P2-151/152/153 错误三元/残留六件/share 九腿叶常量 + `inline` 纯函数 + 门测全串钉住（改词即红）；唯一残留 `ParseShareMode` 字面直比未复用 `kShareMode*`（“另刀再议”）；`ExportErrToExit` 子串判定与字面单源耦合（改前缀即改退出码，门测定住可检出）；落盘只在调用方（CLI `--out` 整串 `WriteFileText`，server `HandleSessionExport` 同口径）；无分页导出/流式/chunked（`pagin/stream/health/offset/limit/cursor/chunk` 在 `export.pas` 零命中，8MB 为读后 guard 非流控）；门测 `test_session.lpr` 173 条（`grep -c` 实测；focused-gate 157/CONTRACT 168 均过期）。
- 测试与基准现态：`tests/session/test_session.lpr` 6546 行，S-T1 分页 + S 健康门测已落；`benchmarks/session/` 缺席；500 会话同机新基线 `listsessions-baseline-20261001.md`（22.57ms/轮 vs 23.82ms/轮，+5.5% 界内；CONTRACT 310/321ms 为异机历史数）；S1 压力 `1000×4` 线程 + HeapTrc 门（`-gh` 由调用方旗标触发）。
- 三仓对照结论（只读对照仓源码，实现不 uses）：grok-build `session-search` FTS5（触发器 + BM25 列权重 + AND→OR + UUID 特路 + offset + `next_offset/total_estimate` + 租约/bootstrap + 损坏检疫）最成熟，`summary.json` 列表 + mtime 最近（12K 冷启动 3s→200ms）最可借；codex `ThreadsPage{items,next_cursor,num_scanned_files,reached_scan_cap}` + 不透明 cursor + `limit+1` + 逆向扫描 + scan-cap 续扫分页语义最优，rg 主+扫描兜底可借语义拒子进程；opencode SQLite 三键 + `anchor(time,id)` 键集 + `stage/clear/commit` 预览可借思想拒 SQLite/远端 URL。详见本章附录 Y-A。
- 架构根本性判断：D19（`events.jsonl` 单一真源 + workspace-key 分桶 + 拒 SQLite）方向正确，无路线错误；问题是分页语义浅（全量后切）+ FTS 对称/诚实未收口（双通道分叉 + 打分近似名实分离 + 事实行过期）+ 健康不可对账（浅计数无背离量）+ 导出无分页/流式（8MB 一刀切）+ 证据缺席（十万行 bench 无门），非真源错误。**本轮不改技术路线**，只做可扩展性/对称性/可观测性/口径收敛。

## Y1. 问题—根因—目标总表（全部有行级证据，每行必有任务与验收）

| ID | 问题（证据） | 根因 | 目标形态 | 任务→验收 |
|----|--------------|------|----------|------------|
| Y-G1 | 列表分页语义浅：`SessionIndexListPaged` 先全量 `SessionIndexList` 再内存切（`index.pas:556` 全量 + `559-588` 切片）；`ListSessionsRecent/FindRecent/LoadSessionById` 未走索引（`core.pas:2269-2393` 直扫真源） | S-T1 只立签名与 keyset 外形，未做索引级实现 | 索引级真分页（读侧分块/游标下推，不改真源；旧全量入口保留兼容薄转发；`num_scanned/reached_cap` 可观测） | Y-T1→A-Y1 |
| Y-G2 | 事件分页语义浅：`SessionEventListPaged` 全文 `ReadFileLines` 后单遍计数（`core.pas:2883` 全文 + `2892-2910` 取段）；cursor/fork/export 全走整读（`cursor.pas:51`、`core.pas:2569,2631`、`export.pas:706`），无 fd 级 seek | 流式 facade 缺席 + S-T1 事件面只立形状 | 事件分页下推（分块读 + `ReadStop` 早停 + 页帽；签名零改；超窗会话回放无损） | Y-T1→A-Y1 |
| Y-G3 | 双通道不对称：A 路 `TrySessionFindBrief` 无阈值门无 50 帽（`session.pas:414-445`）vs B 路有阈有帽（`:476-528`）；同 query 在 `<100` 会话或 `>50` 命中时结果集必然分叉；`docs/tui/CONTRACT.md:322-324` 单入口描述过期（仍写经 `TrySessionFindBrief`，实走 `CollectSearchMatches`） | S-T3 未闭环（对称派与分工派冲突未裁决） | 双通道对称（同阈同帽同谓词；`Try` 补阈值选路 + 50 帽；空 query 走分页首面；tui-CONTRACT 同步一句） | Y-T2→A-Y2 |
| Y-G4 | 打分名实分离：`FindRanked:387-388` 传 `ADocLen==AAvgLen` 使 `lenNorm` 恒 1（长度归一死亡）；`Tf` 二值化（`:382-385`）；`df` 为子串 df（`:370-375`）；`Toks` 已 stemming 而 `Hay` 未 stemming 非对称；先全量冒泡后截帽（大召回 `O(n²)`） | M-P2F2 只排不校准，CONTRACT 以“待语料校准”带过 | 打分诚实化（真平均长度入参 + 词频计数 + token 级 df + 双侧同 stemming + 先帽后排或堆排；门测钉绝对值；CONTRACT 改“tf/idf-only 已知近似”落字） | Y-T3→A-Y3 |
| Y-G5 | 事实行过期：FH-C “`FtsTokenize/Score` 生产零调用”（CONTRACT §6.6.2）已不成立（`Score` 经 `FindRanked:387` 传递死 + `Tokenize` 经 checkpoint 活边 `checkpoint.pas:548,598,810`）；“`SessionIndexUpdate` 零调用”过期一半（`session.pas:223-231` fork 已调）；`FindRanked` 帽状态 R-G30 已补但 `Try` 仍无帽未落字；`FtsHasCjk/Stem/IsDirectId` 可达性未落字 | 多刀流水行堆叠未同步单源表 | 事实行同步（CONTRACT 改“session 召回路传递死 / checkpoint 路活 / fork 单 upsert”三句； focused-gate 计数以 `make test-session` 为准） | Y-T6→A-Y6 |
| Y-G6 | 折叠口径表缺行：checkpoint（`checkpoint.pas:589-590,598`）与 `FindRanked` hay（`index.pas:343,373,380`）均用 `LowerCase` 属 meta 阵营但未入 FH-E 对照表；`nodemodal.pas:746-750` 注释易误读为调用 `SessionIndexFind` | 对照表只记三面，S-T4 整形层后未补行 | 对照表补 checkpoint/`FindRanked` 行 + nodemodal 注释改“同谓词各一实现”；零行为改 | Y-T6→A-Y6 |
| Y-G7 | 健康不可对账：`SessionIndexHealth` 只有 `NumScanned/BytesRead/BootstrapGen`（`index.pas:663-689`，`Skipped/Unchanged` 恒 0），无 `meta.event_count` vs WAL 行数背离量、无 torn-tail 愈合健康位、无容量（字节数/tmp 残留/脏标）、无 `>2000` 窗下第二计数、无延迟 SLO 自动化；`TSessionSnapshot` 无健康字段不可代用 | 健康当时只为索引存活计数，未立对账视图 | 健康快照收口（`SessionIndexHealth` 加 `Stale/Mismatch/BytesRead` 只读视图 + WAL-vs-meta 背离探针 + 长会话越窗告警；只读无锁快照，不改落盘） | Y-T4→A-Y4 |
| Y-G8 | 写路径新鲜度债：除 fork 单 upsert 外新建/rename/归档后仍无增量（`CreatePersistedSession/SaveMeta/ListForkChildren/Archive` 各自全扫）；`ListForkChildren/CollectSearchMatches/ArchiveSession` 无共享快照；十万行重建成本未测 | 读侧重建在百级够用（FH-C），十万行未验证 | 写路径接线（新建/fork/rename 后增量 upsert；失败降级重建不变；`ListForkChildren` 复用索引快照；高频路径 bench 钉住） | Y-T5→A-Y5 |
| Y-G9 | 导出无分页/流式：`events[]` 全量装配（`export.pas:738,769,788`），无 `offset/limit/cursor/total`；`ReadFileText` 整读 + 整切 + `JsonBuilder(8192)` 整构 + 整串返回，8MB 为读后 guard（`export.pas:706,714-718`）；超大即整单拒绝无降级；`SessionToolNames/MessageTexts` 为内存 2000 窗口径与导出 WAL 全量径有意不同但无调用方指引 | 导出当时为归档全量件，未立分页/流式 | 导出分页收口（`ExportSessionToJsonPaged` 加法：`afterSeq/limit` keyset + `events_count/total/more/next_seq` 信封；旧全量入口保留；8MB 改分段 guard；调用方指引落 CONTRACT） | Y-T1→A-Y1 |
| Y-G10 | 导出残留单源收尾：`ParseShareMode` 字面直比未复用 `kShareMode*`（`export.pas:237-239`，“另刀再议”）；`ExportErrToExit`（`cli.sessionops.pas:95-102`）与 server 侧（`agent.pas:2271-2274`）各一处子串判定非单源函数；`+8` 计数名实差（CONTRACT 记 +8，现注册 13 项） | P2-151/152/153 只收错误文本环，未收匹配/退出码腿 | 残留收尾（`ParseShareMode` 复用叶常量 + 退出码判定收为 `ExportErrToExit` 复用或双腿同改注记 + 计数行同步为 13；wire 零变，改词即红保持） | Y-T2→A-Y2 |
| Y-G11 | 十万行证据缺席：`benchmarks/session/` 缺席；`bench-check.sh` 无索引/FTS/分页阈值；最大夹具 101 会话/2300 消息；500 会话同量级不可外推十万行；S-T6 未落地（bench 形状未冻结） | 建空 bench 即测试剧场（§6.6.4），当时同量级故不建 | 十万行 bench 与 SLO（`bench_session_index` 新建 + `bench-check` 阈值 + 十万行夹具 + 首面定位验收；阈值初值保守只收紧不放宽） | Y-T6→A-Y6 |
| Y-G12 | 文档导航缺口：SESSION-TREE 双通道一句缺席（读者误以为全局搜索读缓存）；帽总表缺席（TUI 32 vs server 64 vs FTS 50 vs ckpt 50 vs 分页 limit）；阈值下“全局搜索”实为本会话回退命名误导（`nodemodal:796-808` + `PERFORMANCE:233` 已钉语义但展示文案只写“N 个匹配”）；ROADMAP S-series 行缺席 | 双通道分工只在 CONTRACT，SESSION-TREE 未同步；多刀堆叠未对单源表 | 文档收口（SESSION-TREE 补双通道一句 + 帽总表 + 阈值诚实注记 + ROADMAP Y-series 行 + bridge GQ1 状态同步） | Y-T6→A-Y6 |
| Y-O1 | 超越机会：cursor 语义 FTS（三家无人做到：grok 有 FTS 无 cursor，codex 有 cursor 无 FTS） | 三家各只做一半 | `keyset(rank,updated_at,session_id) → opaque cursor` 的 FTS 真分页，同 cursor 同 MATCH 串快照 | Y-T2→A-Y2 |
| Y-O2 | 超越机会：CJK 感知 + 混合检索（三家英文假设，CJK 证据缺席） | grok 幼稚 stemming 只适英文 | FTS `unicode61` 打底 + CJK n-gram 可插拔预留（本章只留参数位，不实现完整词表）+ title/content 权重可配 | Y-T3→A-Y3 |
| Y-O3 | 超越机会：十万行冷启动 SLO（codex 逆扫 + grok 后台 bootstrap + opencode `limit+1` 逐页；首次查询 stale-while-revalidate） | 三家均为等建完或全量扫 | 冷启动三件套（热路径零全量 + 冷路径限流后台建 + 首查先给已建页后台补全）+ `IndexHealth` 可观测视图 | Y-T6→A-Y6 |

借鉴/拒绝（本章增量视角，三仓复核 2026-10-14，引用不搬运）：借 grok FTS 表业务分离 + 触发器同步 + 查询整形三件套 + BM25 列权重 + 确定性 tie-break + `next_offset/total_estimate` 外形 + 增量防抖 + 租约/bootstrap + 损坏分级自愈；借 codex 不透明 cursor（ts+id）+ `limit+1` + `reached_scan_cap`/`num_scanned` 可观测 + 搜索放大扫描 + 逆向增量思想 + 坏行容忍 + 头部摘要即列表项；借 opencode 双键排序 + `older()` 谓词 + `anchor(time,id)` 键集 + `hydrate` 一次 IN + `ReadStop` 早停 + `stage/clear/commit` 预览可恢复性。拒绝 opencode `LIKE %search%` 作全文主路径；拒绝全量 `stream()` 攒内存；拒绝 grok 裸 OFFSET 照搬（换 cursor 锚）；拒绝 codex `MAX_SCAN_FILES=10000` 数值照搬（只吸机制，重标定）；拒绝 grok 幼稚 stemming 照搬中文；拒绝 SQLite 作真源/二级索引主路径（D19）；拒绝 rg 子进程全文（进程依赖不如纯函数回退）；拒绝云 relay link 分享（link 恒拒诚实）；拒绝 part-schema 耦合（行级脱敏不跟踪 part 类型）；拒绝照抄任何一家公开 API 形状/表名/SQL 原文。超越点见 Y-O1..Y-O3。

## Y2. 整改任务（问题→方案→验收一一对应）

### Y-T1 列表/事件/导出真分页收口（Y-G1/Y-G2/Y-G9，P0，session 单模块）
- 问题：三面分页签名落地但实现全量后切；导出无分页。
- 根因：S-T1 只立外形，未做索引级实现；导出当时为归档全量件。
- 目标形态：索引级真分页 + 事件分块下推 + 导出 keyset 分页，加法不改真源：
  ```pascal
  function SessionIndexListPaged(const AHome,AWorkspaceKey: string; ALimit: Integer; const ACursor: string; out ANextCursor: string; out AMore: Boolean; AIncludeHidden: Boolean): TSessionMetaArray; // 读侧分块/游标下推，旧语义（limit<=0全量/非法从头/limit+1探边/双键稳定序/损坏重建后分页）不变
  function SessionEventListPaged(const AHome,AWorkspaceKey,ASessionId: string; AAfterSeq: Int64; ALimit: Integer; out ANextSeq: Int64; out AMore: Boolean): TStringArray; // 分块读+ReadStop早停，签名零改
  function ExportSessionToJsonPaged(const AHome, ASessId: string; ASanitize: Boolean; AAfterSeq: Int64; ALimit: Integer; out ANextSeq: Int64; out AMore: Boolean; out ATotal: Integer; out AJson, AErr: string): Boolean; // 新增加法：afterSeq/limit keyset + events_count/total/more/next_seq信封；旧ExportSessionToJson保留薄转发（limit<=0即全量）
  ```
  cursor 为不透明 base64（`AnchorUpdatedAt|AnchorId`，非法即空游标从头）；排序键 `(updated_at DESC,id DESC)` / `(seq ASC)` 双键稳定；`num_scanned/reached_cap` 经 `SessionIndexHealth` 可观测（Y-T4）；包络 `{version,entries[]}` 三处保持独立不收敛（W3 S5 评审结论）。
- 方案：`session.index` 读侧改分块（`index.jsonl` 边车双读落定 2026-10-14：写侧 jsonl 优先+json 兼容双原子发布，读侧 jsonl 行流早停，skeptic 对账前为逻辑 keyset，见 Deviations；`index.json` 单文档部分解析无格式变更不可行）；`session.core` 事件面改分块追尾（`afterSeq` 下推，不新增事件语义）；`session.export` 新增分页入口（WAL 页内回放 + 分段 8MB guard + 坏行 fail-closed 无半文档保持）；门面薄转发；`ListSessionsRecent` 改走分页首面（行为零变）。
- 范围：`src/code888.session.index.pas`（分页读侧）、`src/code888.session.core.pas`（事件分块只读面，不改落盘）、`src/code888.session.export.pas`（分页加法）、`src/code888.session.pas`（门面转发）、`tests/session/test_session.lpr`（分页门测）。
- API/架构调整：新增 1 分页导出函数（加法，旧签名零改）；ARCHITECTURE §8 补分页一句；registry 不变（同模块内聚，无新 core 依赖）。
- 前置依赖：无（纯面先行，不等 core）。
- 测试与验证：新门测 `TestIndexPagedKeyset/EmptyCursorIllegal/LimitNonPositive/HasMoreTruncates/EventPagedAfterSeq/ExportPagedKeyset`（首跑即绿；非法 cursor 从头；`more` 截尾；空库空页；导出页 `total/more/next_seq` 一致）；既有 K63 + FTS + W1 + export 全绿；`make test-session` 全绿。
- 性能要求：百级行为零退化；十万行首面定位见 Y-T6 SLO（本任务不断言 wall-clock，只断分页语义）。
- 兼容性/迁移影响：加法；旧 `ListSessions/ListRecent/Find/ExportSessionToJson` 保留；`index.json` 格式不变（version 仍 1）；cursor 非空即 opaque，调用方不解析；导出旧入口语义不变。
- 完成标准 A-Y1：分页语义门测全绿 + 旧入口行为零变 + 非法 cursor/空库/非正 limit/导出 total 三腿钉住。

### Y-T2 检索双通道对称与残留收尾（Y-G3/Y-G10/Y-O1，P0，行为收敛）
- 问题：双通道阈值/帽不对称；`ParseShareMode`/退出码判定残留未收。
- 根因：S-T3 未闭环；P2-151/152/153 只收错误文本环。
- 目标形态：`SessionIndexFindRanked` 已有帽保持；`TrySessionFindBrief` 补 `FtsShouldUseIndex` 选路（未达阈即走真源单快照，与 `CollectSearchMatches` 同形）+ 补 50 帽；空 query 即全量分页首面（Y-T1）；UUID/hex 特路保持；`ParseShareMode` 复用 `kShareMode*` 叶常量；`ExportErrToExit` 收为单源（server 侧复用或双腿同改注记二选一落定后全仓引用）；CONTRACT 计数行同步为 13；FTS 真分页外形 `keyset(rank,updated_at,session_id) → opaque cursor` 预留（本刀只留形状，不实现 rank 游标）。
- 方案：`index.pas` 查询整形复用（`FtsBuildMatchQueries` 单源）；`session.pas TrySessionFindBrief` 头加阈值分流 + 尾加帽；`export.pas ParseShareMode` 改调叶常量；退出码二选一裁决（A 复用 `ExportErrToExit`，B 双腿同改注记；本章按 A 立项，B 为回退）；tui-CONTRACT §322-324 同步一句；门测同步加帽腿/分流腿。
- 范围：`src/code888.session.index.pas`（整形复用）、`src/code888.session.pas`（1 处分流 + 1 处截帽）、`src/code888.session.export.pas`（`ParseShareMode` 1 处改调）、`src/code888.cli.sessionops.pas` + `src/code888.server.agent.pas`（退出码二选一）、`tests/session/test_session.lpr`（帽/分流门测）。
- API/架构调整：无新公开签名（行为收敛 + 残留改调）；CONTRACT §6.6.2 补对称一句 + §6.3.6 计数同步；零分保序语义不变。
- 前置依赖：Y-T1 cursor 形状（检索分页复用）。
- 测试与验证：`TestFindRankedCapsAt50/TryFindBriefRoutesByThreshold/UuidShortCircuits/ParseShareModeSingleSource` 全绿；既有 `FtsRanked*` + FH-E 99/100/101 全绿；`check-duplication` 新规则绿；`make test-session` 全绿。
- 性能要求：百级零退化；十万行检索见 Y-T6。
- 兼容性/迁移影响：`TrySessionFindBrief` 未达阈改走真源（与 TUI 路同源，谓词同源故结果一致）；`ParseShareMode` 行为零变（同字面同大小写）；退出码映射零变（同子串同码）。
- 完成标准 A-Y2：对称三腿 + 单源改调腿全绿 + 旧阈值门测仍绿 + CONTRACT 对称句落盘。

### Y-T3 打分诚实化与 CJK 预留（Y-G4/Y-O2，P1，pure+调用点）
- 问题：长度归一死亡 + tf 二值 + df 子串 + 双侧 stemming 非对称 + 先全量冒泡后截帽。
- 根因：M-P2F2 只排不校准。
- 目标形态：调用点传真平均长度（复用已算 `Avg`，删 `Length(Hay),Length(Hay)` 双传）；`Tf` 改真词频计数（同 token 在 hay 中计数，上限钳制防爆炸）；`df` 改 token 级（分词后集合比对，非 raw 子串）；双侧同 stemming（hay 侧同样 `FtsTokenize+Stem` 后比对）；先帽后排（召回 `>200` 即先截候选再精排，或堆排；阈值 200 为实现常数，门测钉住）；`unicode61` 打底、CJK n-gram 可插拔只留参数位（本章不实现完整词表）；CONTRACT 改“tf/idf-only 已知近似→真词频 + 真均长”落字。
- 方案：`index.pas FindRanked` 体改 4 处传参/计数（无新签名）；门测加绝对值腿（固定语料 rank 序钉死）；`check-duplication` 分词单源规则同步（checkpoint 薄转发白名单）。
- 范围：`src/code888.session.index.pas`（`FindRanked` 体）、`tests/session/test_session.lpr`（打分门测）、`scripts/check-duplication.sh`（规则）。
- API/架构调整：无新签名；bridge §6.10 GQ1 状态改“审计完成、缺面排队中”（本章不动 core）。
- 前置依赖：Y-T1（分页复用）+ Y-T2（对称复用整形单源）。
- 测试与验证：单源规则绿 + 新打分序门测绿 + 旧单调门测仍绿；CJK 非空页保持；`make test-session` 全绿。
- 性能要求：纯面 O(n)；大召回先帽后排不劣于现行；不新建 bench（测量见 Y-T6）。
- 兼容性/迁移影响：召回只增不减（raw 保底保持）；排序变化为诚实化修正（CONTRACT 落字说明调用方此前自负无序）。
- 完成标准 A-Y3：打分序钉死腿 + 单源规则绿 + GQ1 审计句落盘。

### Y-T4 健康快照收口（Y-G7/Y-O3，P0，只读视图）
- 问题：健康只有存活计数，无对账无容量无 SLO。
- 根因：健康当时只为索引存活计数。
- 目标形态：`TSessionIndexHealth` 加只读视图（加法，不改落盘）：
  ```pascal
  TSessionIndexHealth = record Healthy: Boolean; NumScanned: Integer; ReachedCap: Boolean; Skipped, Unchanged: Integer; BytesRead: Int64; BootstrapGen: Integer; Stale: Boolean; Mismatch: Integer; TotalSessions: Integer; end;
  ```
  `Stale` = 索引缺失/版本错/损坏；`Mismatch` = `meta.event_count` vs WAL 非空行背离数（抽样前 32 会话，超限即 `ReachedCap`）；`TotalSessions` = 真源会话数；`Skipped/Unchanged` 由恒 0 改真计数（分页跳过/未变更）；无锁快照只读视图，损坏/版本/租约状态可查询；长会话（`>2000` 窗）越窗告警经 `Mismatch` 携带，不新增事件语义。
- 方案：`session.index` 加健康只读面（`IndexRead` + `ListSessions` 抽样对账，失败 fail-open 不抛）；`DiskHasMoreEvents` meta 先信语义不动（矛盾另刀）；门测加 `TestIndexHealthMismatch/Stale/LongWindowWarn` 三腿。
- 范围：`src/code888.session.index.pas`（健康只读面，加法）、`src/code888.session.pas`（门面透传）、`tests/session/test_session.lpr`（健康门测）。
- API/架构调整：记录加字段（加法；旧字段序值不变）；CONTRACT §6.2.1 补健康视图一句。
- 前置依赖：Y-T1（分页快照复用）。
- 测试与验证：健康三腿绿 + 旧 `TestSIndexHealth` 仍绿；`make test-session` 全绿。
- 性能要求：健康视图百级毫秒内；十万行抽样 32 上限不随库放大。
- 兼容性/迁移影响：加字段；旧健康调用方（有则）行为不变（`Healthy/NumScanned` 同值）。
- 完成标准 A-Y4：健康三腿绿 + 抽样上限钉住 + CONTRACT 健康句落盘。

### Y-T5 写路径增量接线（Y-G8，P1，增量优化）
- 问题：高频新建/fork 后首次列表全扫；多处独立全扫无共享。
- 根因：读侧重建在百级够用，十万行未测。
- 目标形态：新建/fork/rename 成功后调 `SessionIndexUpdate`（单 peek 单 upsert，失败降级重建不变）；`ListForkChildren` 复用索引快照（读 `SessionIndexList` 不再 `ListSessions` 全扫）；`CollectSearchMatches` 达阈时首选索引快照（未达阈保持真源）；批量建档路径不接（防 `O(n²)` 写放大，注释落定）。
- 方案：3 处调用点各加 1 行 upsert/换源 + 失败回退分支；门测加 `TestUpdateOnCreateForkRenameUsesIndex`（新建后索引即见，无重建计数）；`check-modules` W7 守卫同步（`SessionIndexUpdate` 生产调用白名单）。
- 范围：`src/code888.session.core.pas`（fork/rename 落点注释）、`src/code888.session.pas`（门面换源）、调用方 3 处；`tests/session/test_session.lpr`。
- API/架构调整：无新签名；FH-C 写路径结论改“读侧重建 + 写侧增量”（CONTRACT 同步一句）。
- 前置依赖：Y-T1 分页（快照复用先有分页）+ Y-T2 对称（换源语义一致）。
- 测试与验证：增量可见门测绿 + 损坏仍重建门测绿；`make test-session` 全绿。
- 性能要求：百级零退化；十万行重建次数见 Y-T6 `IndexHealth` 计数。
- 兼容性/迁移影响：加法接线；`SessionIndexUpdate` 由门测-only 变生产调用（FH-C 解冻一句，版本号不变）。
- 完成标准 A-Y5：增量三腿绿 + 旧重建语义仍绿 + CONTRACT 写路径句更新。

### Y-T6 十万行 bench 与文档收口（Y-G5/Y-G6/Y-G11/Y-G12/Y-O3，P0，测量+docs）
- 问题：无十万行证据；事实行/口径表/导航缺口未同步。
- 根因：建空 bench 即测试剧场，当时同量级故不建；多刀堆叠未对单源表。
- 目标形态：新建 `benchmarks/session/bench_session_index.lpr`（`nextpas.core.bench` 单源）+ `bench-check.sh` 阈值 + 十万行夹具（10 万会话 meta / 10 万行 WAL 各一，`gen_100k.sh` 落仓内可复现）+ 冷启动三件套（热路径零全量 + 冷路径限流后台建 + 首查 stale-while-revalidate；后台建为备选，不硬上线程）+ 文档五处各 1-3 行（CONTRACT 事实行三句 + 折叠表补两行 + SESSION-TREE 双通道一句 + 帽总表 + 阈值诚实注记 + ROADMAP Y-series 行 + bridge GQ1 同步 + tui-CONTRACT §322-324 同步 + focused-gate 计数以 `make` 为准）。
- 方案：bench 行 `session.Index.list-100k-paged-50`（分页首面 50 条定位）、`session.Index.find-100k-ranked`（检索 50 帽）、`session.Events.scan-100k-paged`（事件分页）；阈值初值保守（5 轮最差×5，只收紧不放宽；跨机 wall-clock 不断言，只挡 O(n²)/分配爆炸）；docs-only 5 文件各加 1-3 行；`make docs-check` 绿。
- 范围：`benchmarks/session/`（新建目录 + 1 lpr + 1 夹具脚本）、`scripts/bench-check.sh`（3 行阈值）、上列文档；`src` 零逻辑（本刀测量 + 文档）。
- API/架构调整：无；CONTRACT §6.6.4 改“本刀新建”（旧“本刀不建”退役）；§6.2.1 `<16ms` 改实测值（bench 落盘后回填）。
- 前置依赖：Y-T1..Y-T5 全部（测量在实现后；文档写终态）。
- 测试与验证：`make bench-check` 绿（含新 3 行）；`BENCH_REPEAT=3` 取优；`make docs-check` 绿；新人按 focused-gate 指针 2 跳可达；`grep` 事实行命中。
- 性能要求：十万行分页首面实测回填（异机只挡相对比）；检索 50 帽不随库放大；冷启动首查不卡帧。
- 兼容性/迁移影响：新增 bench 不进轻门（只进 `bench-check` 重门）；阈值初值保守，红即停但只收紧。
- 完成标准 A-Y6：bench 3 行 PASS + 阈值落盘 + 实测回填 + 文档句落盘 + docs-check 绿。

## Y3. 实施顺序、依赖与并发优化（按依赖×风险×收益，不简单罗列）

- Wave 1（并行 2 槽，分页 + 对称）：Y-T1（分页读侧 + 导出分页 + 门测）‖ Y-T2（双通道对称 + 残留改调前半）。文件集：Y-T1 主 `index.pas` 分页段 + `core.pas` 事件段 + `export.pas` 分页段；Y-T2 主 `session.pas` 分流段 + `export.pas` 改调段——`export.pas` 同文件合批串行（Y-T1 先合）。验收：A-Y1 + A-Y2。
- Wave 2（串行，诚实化）：Y-T3（打分诚实化）。前置 Y-T1/Y-T2。验收：A-Y3。
- Wave 3（并行 2 槽，视图 + 接线）：Y-T4（健康只读视图）‖ Y-T5（写路径接线）。文件集不交（健康段 vs 门面换源段）；若 Y-T5 换源需 Y-T2 已合。验收：A-Y4 + A-Y5。
- Wave 4（串行，测量收口）：Y-T6（bench + Health 回填 + 文档五处）。前置 Wave 1-3。验收：A-Y6。
- 总写并发 ≤2，同仓库重型构建只占 1 槽，读多写少。主仓直写需确认；本章 core 零改动不开 worktree；反哺触发另开 worktree（AGENTS.md #7）。

## Y4. 覆盖矩阵（问题→任务→验收，无遗漏）

| 问题 | 任务 | 验收 |
|------|------|------|
| Y-G1 列表分页浅 | Y-T1 | A-Y1 |
| Y-G2 事件分页浅 | Y-T1 | A-Y1 |
| Y-G9 导出无分页 | Y-T1 | A-Y1 |
| Y-G3 双通道不对称 | Y-T2 | A-Y2 |
| Y-G10 残留收尾 | Y-T2 | A-Y2 |
| Y-O1 cursor-FTS | Y-T2 | A-Y2 |
| Y-G4 打分名实分离 | Y-T3 | A-Y3 |
| Y-O2 CJK 预留 | Y-T3 | A-Y3 |
| Y-G7 健康不可对账 | Y-T4 | A-Y4 |
| Y-G8 写路径债 | Y-T5 | A-Y5 |
| Y-G5 事实行过期 | Y-T6 | A-Y6 |
| Y-G6 口径表缺行 | Y-T6 | A-Y6 |
| Y-G11 十万行缺席 | Y-T6 | A-Y6 |
| Y-G12 文档缺口 | Y-T6 | A-Y6 |
| Y-O3 冷启动 SLO | Y-T6 | A-Y6 |

## Y5. 最终验收流程（严格可执行，先落盘再下一层）

```sh
git status --porcelain && git log --oneline -5 && git worktree list
cat NEXTPAS_CORE.pin
make check-modules
make check-duplication
make docs-check
make test-session
make bench-check
git status --short && git worktree list
```

- 通过条件：每步贴命令 + 通过/失败/跳过三数；失败零容忍；`test-session` 以输出三数为准（现基线 173/0/0，以 `make` 实测为准，Y-T1..Y-T5 后只增不减）；`bench-check` 含新 3 行 PASS；弱负载绿洗视为未验证（pin + 负载窗 + 重跑次数必带）。
- 回滚与卫生：一次性草稿放 `/tmp`；探针放 `probes/`、e2e 放 `e2e/`、单测放 `tests/`、基准放 `benchmarks/`；提交前 `git status` 清单明确；重要变更作者自行 `git commit feat(session): …`；分支删除等待用户确认，不自行 `git worktree remove`。
- 文档同步：实现落 session，对应 CONTRACT §6.2.1/§6.6.2/§6.3.3-§6.3.6 与 focused-gate 同批绿（本章 Y-T6 收敛）。

## Y6. 三轮审查记录（落盘前已执行，受影响部分已修复；最终只留终版） + 并发优化

- 完整性审查：Y-G1..Y-G12 + Y-O1..Y-O3 全对 Y-T1..Y-T6（T1 覆 G1+G2+G9、T2 覆 G3+G10+O1、T3 覆 G4+O2、T4 覆 G7、T5 覆 G8、T6 覆 G5+G6+G11+G12+O3），无遗漏；初稿遗漏已修复：① 导出分页无归属（现归 Y-T1）；② 退出码单源无归属（现归 Y-T2）；③ CJK 预留无归属（现归 Y-T3）；④ 冷启动可观测无归属（现归 Y-T4/Y-T6）；⑤ 帽总表/ROADMAP 无归属（现归 Y-T6）；⑥ cursor-FTS 无归属（现归 Y-T2）。
- 一致性审查：初稿 Y-T1 硬上 mmap（与无证据不硬上冲突）→ 改分块 + 双读备选 bench 裁决；初稿 Y-T2 照搬 grok OFFSET（与 cursor 最优冲突）→ 改 keyset 锚 + 外形保留；初稿 Y-T3 照搬英文 stemming（与 CJK 冲突）→ 改双侧同 stemming + raw 保底；初稿 Y-T5 全量换快照（与 fail-open 冲突）→ 改失败降级重建；初稿 Y-T6 单点 wall-clock（与跨机不断言冲突）→ 改保守阈值 + 相对比；初稿包络收敛（与 W3 S5 保持独立冲突）→ 改保持独立。无过度设计（SQLite/第二套分词/真指针 fork/冷压缩/追尾真实现书面拒，不建任务）；锁序无新交叉（分页只读快照 + 健康只读视图，落盘仍 `WriteAtomic`）。
- 可执行性审查：每刀修改对象到文件/函数级；验证命令均为现存 `Makefile/scripts` 目标；完成标准均为可断言谓词（非法 cursor/空库/非正 limit/帽/阈值/单源规则/SLO bench/健康三腿）；Y-T1 导出分页无悬空（旧入口薄转发）；Y-T6 夹具可复现（落仓内脚本）。无无法验收项（core 缺面只记候选不开 worktree；跨机 wall-clock 不断言，只挡相对比）。
- 并发优化：Wave 1 双并行（`export.pas` 内合批串行）；Wave 2 串行；Wave 3 双并行；Wave 4 串行收尾。总写并发 ≤2，读多写少。主仓直写需确认；本章 core 零改不开 worktree。

## 附录 Y-A 三仓锚点（引用不搬运）

- grok-build：`session-search/src/{fts,manager,bootstrap,recovery}.rs`（FTS5 + 触发器 + BM25 列权重 + AND→OR + UUID 特路 + offset + `next_offset/total_estimate` + 租约/bootstrap + 损坏检疫）+ `session/storage/jsonl/mod.rs:281-350`（summary 列表 + mtime 最近 + 12K 3s→200ms）+ `session/export.rs:1-8`（`updates.jsonl` 真源导出）+ `session/unified_list/mod.rs`（超集统一行）。
- codex：`rollout/src/list.rs:45-110,340-419`（`ThreadsPage` + cursor + `limit+1` + 逆向扫描 + scan-cap）+ `rollout/src/session_index.rs`（追加索引 + 从尾扫）+ `rollout/src/search.rs:28-67`（rg 主 + 扫描兜底）+ `rollout/src/recorder.rs:385-509`（DB 优先 + 文件回退 + 归档分离）。
- opencode：`session/sql.ts:22-98`（SQLite 三键 + 复合索引）+ `session/store.ts`（`ORDER BY` + `anchor` 键集 + `seq` 边界）+ `session/revert.ts:22-113`（`stage/clear/commit` 预览）+ `session/transfer.ts`（按值打标脱敏，语义层本轮部分证实）。
- 本仓冻结：`docs/session/CONTRACT.md §6.2.1/§6.5/§6.6.2/§6.6.4/§6.3.3-§6.3.6` + `docs/session/tests/focused-gate.md` + `docs/nextpas-core-bridge.md §6.10 GQ1` + `docs/reference-codebases.md §3.1` + 本文件 S-series 章。
- mmap 硬证据三家均缺席（grok 仅注释提及，codex `memmap2` 零调用，opencode `fs.stream` 分块），本章 Y-T1 以分块实测裁决，不归因三家。

## 附录 Y-B 不确定项（明确标记，非事实）

- 十万行首面 wall-clock 现无实测，以 Y-T6 bench 落盘为准，本章不预填数字。
- core mmap/分词 facade 有无以 bridge GQ1 为准，本章不预断（`ppas.sh` 编译记录仅为间接证据）。
- `test_session` 三数以 `make test-session` 输出为准（现 `grep -c` 173 [Y0 基线时点值]，文档 157/168 均过期，Y-T6 同步；Y-T6 已落地：Y-series 收口 186/0/0（ROADMAP 2026-10-14），睡眠轮 R1-R6 后现行 191/0/0，见 round-59-verify.log）。
- 全量 `make test` 与 bench 跨机口径本轮 `[未重跑]`，以 Y-T6 重门为准。
- CJK 完整词表本章只留参数位，不承诺完整分词效果，效果以 Y-T3 门测 + Y-T6 检索 bench 为准。
- opencode 导出脱敏/远端分享语义层本轮部分证实（仅 DB 列级），不作借鉴依据。

本章为当前目标最终版本，无其他已知遗漏、冲突或无法执行项，可直接按波执行。
