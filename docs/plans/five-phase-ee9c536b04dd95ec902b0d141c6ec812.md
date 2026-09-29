> 对标对象：用户指定对标对象为 grok-build，本轮以它为准（指定，不另选）。
> 档案声明：本文件为历史计划档案（只读备查，不是指执行依据）。现行执行单源为 `docs/remediation.md`，进度权威为 `docs/plans/ROADMAP.md`。
>

## 1. 问题（已核验源码，grok-build对照标[不确定]）
- P0-G1 session.core AppendEvent临界区内持锁做同步IO加无界增长，每事件阻塞turn及UI。
- P0-G5 worktree.store LogEvent加锁而SetMeta仅读写原子文件无跨进程锁，并发丢更新。
- P0-G3 adaptercommon重试退避硬睡不可取消。P0-G4 provider.http每流detach无join，失败弃读不可观测。
- P1-G2 runtimeport热路径锁内全量快照，Destroy超时释构有弃turn风险。
- P1-G6 tools.search加1增长加反复拼接O(n2)。P1-G7 tui.session.export及session.export及tools.patch全量拼串O(n2)。
- P1-G8 runtime.subagent双层while True内重复拷贝。P1-B2 tools.base胖context值语义。
- P1-B1/B3/B6/B8 四重注册加薄转发加TObject强转加Bridge垫片加双轨签名加Boolean弱错误。
- P2-A4 compact直连sampling，A5 presence直连session.index，A6/B4/B5双层薄转发加手工别名，B7 protocol上帝单元，A2守护同层合法但双向拦截缺失。
- A1 src全平铺约180单元物理搬迁不在本轮。
- grok-build对照：本轮无官方可查证据且禁引仓外路径，所有超越grok-build断言标[不确定]，以上均为本仓实测确定问题。

## 2. 根因
- 锁粒度错误：IO及快照及全量拷贝放入临界区，跨进程一致性双轨。
- 取消与生命周期缺失：硬睡而非令牌等待，feeder detach无人join。
- 热路径算法债：加1增长加拼串加循环内拷贝。
- 边界债：薄转发复刻加类型擦除加双轨签名加全局单例加上帝单元加守护过粗。

## 3. 目标形态
- 锁内仅内存状态机加序号加WAL行装配，落盘快照导出走锁外批量后台加有界裁剪加WAL回放。
- 全链路单取消源，一个切片内返回。线程管道显式句柄加join加超时加计数。
- builder加指数增长加预分配，重试零拷贝。单注册加类型化加单签名加守卫加窄切片加protocol四单元加细化守护。

## 4. 整改方案（分五阶段控blast radius，不扩范围）
- Phase0契约先行：protocol拆四兼容重导出，cancel契约落shared.tokens，perf钉子阈值先落bench，toolcontext窄化及provider单签名先定再优化。
- PhaseA止血：session锁外落盘加WAL，worktree加锁加CAS，退避改RetryWait，feeder改join池，每项配即时harness。
- PhaseB热点：search及export及subagent及runtimeport增量优化，复用Phase0契约。
- PhaseC收敛：tools及runtime及sampling及session-workspace及presence只加deprecated转发，本轮不删除，调用方迁移归属明确。
- PhaseD收口：layer-guard在同层边清零后才收紧，gate直连全部叶任务。

## 5. 涉及范围
- 直接写入见tasks files共23任务。只读核验design-conventions及module-registry及overview及Makefile及tests各门测。不碰src物理搬迁及公网LLM CI及第二套框架及core main直接改动。

## 6. API架构与新接口落点
- 本轮只deprecated不删除：Bridge垫片及薄转发及透传别名及两参旧调用及全局Registry及旧TToolContext及Supports探测分支均保留一轮转发，删除移下一轮。
- 新增落点：RetryWait及kSSEWaitGranMs及kSSEErrSettleMs在shared.tokens，RequireRegistry在tools.registry，ExecCtx及NetCtx在tools.base，MetaVersion及CAS在worktree.store，背压settled及pending在provider.http，DefaultCompletionOptions在provider.pas。
- 收敛：单RegisterCap实例方法，FCluster为TRuntimeCluster，单ChatCompletion加Default，protocol.types validate fold codec四单元。

## 7. 实现顺序（内层先行，风险收益序）
- protocol及cancel及perf-harness并行先行。base窄化先于search及registry及provider，provider先于subagent，session及worktree先于session-workspace门面，门面先于runtime类型化，runtime先于runtimeport，门面全齐后guard，最后gate。P0止血与P2重构分阶段设门，不混批放行。

## 8. 前置依赖（无环，同文件串行，异文件并行）
- 伪依赖已删：search不再依赖worktree，registry与search为兄弟并行，runtime不再依赖runtimeport，facade依赖三前置防漂移。gate直连全部叶任务，不靠传递闭包。

## 9. 测试与验证（逐任务即时门）
- 每任务后跑对应tests门测加check-modules增量。钉子harness：scripts/stress_setmeta.sh多进程零丢更新，scripts/check_cancel_feeder.sh取消秒返加线程归零，bench子集Glob及JoinLines及导出10k行线性。只用nextpas.core.test，不引公网LLM。

## 10. 性能要求
- 锁内零IO，内存上限2000事件。取消一个切片内返回。feeder限时kSSEErrSettleMs收束加错误体封顶。builder预分配8192因子2线性。bench-phase1及bench-tui子集BENCH_MIN_MS=300不退化。

## 11. 兼容迁移
- WAL：内存截断不丢导出，导出经快照加WAL回放全历史，崩溃重放验证。SetMeta加版本字段旧读缺省0。旧入口一轮deprecated转发加迁移说明，仓内调用方在本任务内改完。

## 12. 完成标准
- 23任务合入，门测及三守护全绿，钉子专项全绿，线性验证通过，无RTL泄漏，无core main改动，无搬迁残留。

## 13. 验收流程
- 起点干净加fpc版本确认，check-core通过，逐任务门测加check-modules增量，P0后即跑并发取消悬挂钉子，大负载线性对比分任务子集跑，全量make test及bench-check及冒烟收口，任一红停留本任务。

## 14. 三审21条回应
- 1裁剪冲突：内存2000加WAL加回放，导出无损，已入session任务。2删除冲突：本轮全改deprecated保留一轮，已改各facade done_when。3单源plumbing：新增cancel契约任务统一类型及传递链。4 feeder跨文件：feeder任务含http加adaptercommon并依赖backoff串行。5 CAS压测归属：CAS语义入store任务，harness入独立脚本任务，gate有文件。6 guard方向：guard依赖全部facade，同层边清零后收紧加负例。7欠配文件：四任务已扩 caller 文件。8或二选一：全部done_when及验收改确定性表述。9伪串行：已删无耦合依赖。10无落点：落点表入 section6及任务files。11性能不可验：新增perf-harness任务定义用例阈值。12混批膨胀：分五阶段设门，删除推后。13 gate空文件：gate具Makefile三脚本文件加专项证据。14 search伪依赖：已删worktree边。15 tools倒置：base前置，registry与search兄弟，facade依赖三者。16分层倒置：内层先行链已重排。17契约后置：窄契约及单签名提前。18 provider倒置：subagent依赖provider。19 gate脆弱：gate直连全部叶任务。20后置发现：逐任务钉子门加增量check-modules。21验收漏项：拆分合并项，补负例及旧读及WAL及deprecated及三处热点及子集门。
