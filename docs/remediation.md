# M14-L3 双端闭环本地硬化 Plan（现行单源 · 2026-10-05）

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
