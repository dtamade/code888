{ M12 S11: TCP daemon——Accept 循环 + 每连接独立 AgentServer
  MC1.2：daemon 段唯一 session registry，连接只持 owner lease 与授权。
  底座仅 nextpas.core.net / nextpas.core.io。
  M12 S14: 读写分离——处理器读 socket + 派发；响应/事件入连接出站队列，
  独立 writer 线程写 socket；turn/run 提交池任务异步执行（读循环不阻塞）。 }
unit code888.server.daemon;

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.base,
  nextpas.core.fs,
  nextpas.core.process,
  nextpas.core.text.conv,
  nextpas.core.net,
  nextpas.core.net.intf,
  nextpas.core.net.sync,
  nextpas.core.net.uds.peer,
  nextpas.core.exception,
  nextpas.core.thread,
  nextpas.core.time.cpu,
  nextpas.core.errors,
  nextpas.core.sync,
  code888.version,
  code888.runtime.sched,
  code888.runtime.pool,
  code888.config,
  code888.server.rpc,
  code888.server.agent,
  code888.server.gate,
  code888.server.sessions,
  code888.server.discover,
  code888.server.approval,
  code888.server.breakpoint,
  code888.server.notify,   { MC5 A 刀：daemon 域通知 hub }
  code888.server.conn,
  code888.server.eventhub, { P2-161 W4：进程级会话事件环（daemon 段共享） }
  code888.server.bg,       { R01：后台会话注册表（daemon 段共享） }
  code888.server.bg.intf,
  code888.server.transport,
  code888.server.diag,
  code888.server.http,
  code888.server.tls,
  nextpas.core.tls.base,
  code888.server.lifecycle,
  code888.server.relay,
  nextpas.core.thread.intf,
  nextpas.core.platform.thread,
  { H-E：NewPoolPump 缝要 ILLMPumpSubmit（provider 为低层单元，不反向
    uses daemon，无循环依赖；TPoolPump 类体仍留实现段）。 }
  code888.provider;

{ 服务单连接：独立 AgentServer（GAgentNotifier 不串扰）+ JSON-RPC 循环；
  连接 EOF/坏帧 → 返回（由调用方关闭连接、继续 Accept）。
  AGates = 跨连接 session 门闩（同 session 串行，M12 S13）。
  AAuthToken 非空 → 连接须先 code888/auth 放行（M12 后置刀）。
  ACfg = server 装配 config（nil=无；不 owns，cli 生命周期内有效）。
  AToolsEnabled = cli --tools（M12 S5 开工具面，刀 13）。
  ASessions = daemon 段共享 owner registry；nil 保留独立 server 装配。 }
var
  GDaemonLocalTransport: Boolean = False;
  { R01：daemon 段共享后台会话注册表（nil = 本段未装配 bg 面）。 }
  GDaemonBg: IServerBgRegistry = nil;

procedure ServeAgentConnection(const AConn: ITcpStream; const AHome: string;
  const AGates: TSessionGateTable; const AAuthToken: string = '';
  const ACfg: TConfig = nil; const AToolsEnabled: Boolean = False;
  const AApprovals: TApprovalRegistry = nil;
  const ABreakpoints: TBreakpointTable = nil;
  const AEventHub: TEventHub = nil;
  const ASessions: IServerSessionRegistry = nil);

{ writer 线程上下文（ServeAgentConnection 内装配；公开以便门测直驱 writer） }
type
  PWriterCtx = ^TWriterCtx;
  TWriterCtx = record
    Sink: IConnSink;
    Conn: ITcpStream;
    Done: IEvent;
  end;

{ B11：出站 writer 循环本体（WriterThread 入口；公开供门测直驱——
  DrainCompletionObserved 同例）。Write 失败 = socket 已死（半开对端/收尾
  中止）→ 停写退出（旧代码逃逸线程异常）；Done 照常置位。 }
procedure RunConnWriter(const ACtx: TWriterCtx);
{ Accounting probe for an already closed transport: drive the real reactor
  queue pump without registering a connection/poller.
  Test seam mirrors RunConnWriter; no alternate write/accounting implementation. }
procedure ReactorPumpQueueForTest(const AConn: ITcpStream; const ASink: IConnSink);

{ B11：连接 writer 收尾（有界排空 + 强制关闭；三仓同形：codex 断半 abort /
  opencode 关闭限时 / grok 宽限排空后强制关）。顺序 = 停新帧 → 有界等排空
  （健康连接毫秒级排空，响应帧完整送达；中止前置会丢弃排空中的帧，已实证）→
  超时才中止 socket（卡在 Write 的 writer 立即失败退出）→ 再等一轮。
  socket 已死的异常一律吞（收尾路无错可报；两轮皆超时则放弃等待）。 }
procedure CloseConnWriter(const ASink: IConnSink; const AConn: ITcpStream;
  const ADone: IEvent);

{ M12 S14 转发：JSON-RPC 分发入口（Server.Handle 分支 + turn 异步 +
  shutdown 关停语义；RunJsonRpcLoop 与 C4 reactor 帧任务共用）。
  公开以便 C4 帧任务复用同一分发语义。 }
procedure AgentHandlerDaemon(const AMsg: TJsonRpcMessage;
  var AResponse: TJsonRpcMessage; var AHasResponse: Boolean; var AStop: Boolean;
  var ADeferred: Boolean; const AUserData: Pointer);

{ 常驻循环：TcpListen → Accept → ServeAgentConnection → 关连接。
  AAddr 如 '127.0.0.1'；APort=0 由系统分配。阻塞直到监听失败或
  code888/control/shutdown（优雅关停：停止 Accept，存量连接自然结束）。
  P0-2 出站移交：daemon 只入站、不拨号（出站主体归 codelink）；
  ATenant 仅段统计租户注入（facade 注入；CLI 经 exit-3 门恒传 ''），
  不做准入，缺席即本地聚合键 ''。 }
procedure RunAgentDaemon(const AHome, AAddr: string; const APort: UInt16;
  const AAuthToken: string = ''; const ACfg: TConfig = nil;
  const AToolsEnabled: Boolean = False; const ATenant: string = '');

{ UDS 控制面入口（Unix：AF_UNIX + 0600 socket 文件；Windows 抛 unsupported）。
  复用同一 Accept 循环与鉴权语义；AUdsPath 所在目录权限由 cli 保证 0700
  （借鉴 codex/grok-build 文件权限即访问控制）。ATenant 与 TCP 同义
  （段统计租户注入，不做准入）。 }
procedure RunAgentDaemonUds(const AHome, AUdsPath: string;
  const AAuthToken: string = ''; const ACfg: TConfig = nil;
  const AToolsEnabled: Boolean = False; const ATenant: string = '');

{ **仅测试可见**的通知 hub 注入缝：把进程级 hub 换成调用方提供的实例
  （门测用它注入记录型渠道，端到端验证 daemon 域的装配与 tick）。
  生产路径从不调用 → 行为零变化；`nil` 即还原为「段入口自建 hub」。
  不 owns：生命周期归调用方（门测在 daemon 退出后自行释放）。 }
procedure SetDaemonNotifyHubForTest(AHub: TServerNotifyHub);

{ C1：连接层 Accept 主循环（TCP/UDS 共用；公开供门测直驱完整循环）。
  非阻塞 TryAccept + 50ms 事件节拍；每连接一个池任务（上限经
  GConnMaxWorkers 固定，默认 0 自适应）；优雅关停等存量结束。 }
procedure ServeAcceptLoop(const AListener: ITcpListener; const AHome: string;
  const AAuthToken: string; const ACfg: TConfig;
  const AToolsEnabled: Boolean);

{ C1：连接层 worker 上限注入（0=自适应 core 按需启动；测试/运维可配固定值；
  负值归零；调用期解引，运行中 daemon 下次建池生效） }
procedure SetConnMaxWorkers(AMax: Integer);
{ R-A5：daemon --provider <name> 名字注入（CLI 启动前调用一次）。
  空名 = 关闭注入，退回 fake 兜底（旧行为逐字不变）；名字经
  TAgentServer.EnsureProvider → ResolveNamedProvider 解析，坏名/缺密钥
  fail-closed 点名（与 analyze --provider 同语义）。 }
procedure SetDaemonProviderName(const AName: string);

{** @desc 启用/关闭 daemon 的 TLS 面。AHome 用于定位持久化自签证书
    （<home>/tls/）。启用后连接在协议分流前先完成 TLS 握手。
    ACommonName 为证书 CN；AError 非空表示启用失败（调用方应拒绝启动而不是
    静默回退明文）。 }
function EnableDaemonTls(const AHome, ACommonName: string;
  out AError: string): Boolean;
{ C6：turn 执行池上限注入（与连接/帧分发池分离；0=单源帽
  CODE888_TURN_POOL_CAP（D 章 T2，与 sched TurnCaps.MaxRunning 同源）；
  正值覆盖；负值归零；
  门测设小值复现「长 turn 堵死读帧」；调用期解引，下次建循环生效） }
procedure SetConnMaxTurnWorkers(AMax: Integer);
{ D 章 T2：turn 池有效帽（单源：显式注入 >0 即注入值，否则 version 护栏
  CODE888_TURN_POOL_CAP；ServeAcceptLoop 建 turn 池唯一入口，门测可断言） }
function TurnPoolCapEffective: Integer;
{ D2-T3：dispatch 池有效帽单源包装（显式注入值直通，否则 0 自适应；
  建池唯一入口经此函数，门测锁分支，行为零变）。 }
function DispatchPoolCapEffective: Integer;
function ServerPoolRegistry: TPoolRegistry;
{ D2-T3b：dispatch 建池上限快照（建池调用期解引；0 自适应时 core 按
  platform_cpu_count 起线程——建池即有界；显式值直通。诊断只读，
  建池仍以 DispatchPoolCapEffective 为准）。 }
function DispatchPoolAutoWorkers: Integer;
function DispatchPoolCapSnapshot(out AConfigured, AConcrete: Integer): Boolean;
{ K74：续跑/泵池上限注入（0=自适应；负值归零；门测可配固定值） }
procedure SetConnMaxAsyncWorkers(AMax: Integer);
{ F10：出站 Sink 帧上限注入（0=默认 256；门测设小值复现慢连接堆积） }
procedure SetConnMaxOutCap(AMax: Integer);
{ H2：默认出站容量具名常量 + 装配纯函数（两条装配路同源：注入>0 即注入
  值，否则默认；0/负值语义与 SetConnMaxOutCap 的归零一致）。 }
const
  kDefaultOutCap = 256;
  { H-K：reactor 首帧超时（建连后首字节未到、或首字节到后完整帧未到即摘除；
    frame/idle 同窗，单位 ms。sweep 复核点即 prune，无新 timer。纯算门测
    在此常量上钉边界值；真机注入另刀）。 }
  kReactorFirstFrameTimeoutMs = 30000;
function NewOutSinkCap: Integer;
{ P2-1 IDE 能力声明（L1 八件回执表的代码单源，见 ROADMAP §4 回执表；
  前端按 caps 灰显降级，opencode visibleTools 借；initialize 时已知，
  不做 live 探测，grok feature-flag 借；codex InitializeCapabilities
  借结构化对象 + 缺省 False，拒其 client 声明方向 + 认证域字段）。
  语义 = 回执列：True=后端现货可调；False=不支持（Cost 服务端计费永 False，
  hub 侧已定不做，信任面另见 tools `BillingToMicroCents`；
  ChangeSet 于 P2-2 翻 True，见 `ApplyApprovedChangeSet`）。 }
type
  TIdeCaps = record
    Run: Boolean;         { create/cancel/status }
    Plan: Boolean;        { 计划改批 }
    ToolStream: Boolean;  { tool 事件流 }
    Question: Boolean;    { 反问 }
    ChangeSet: Boolean;   { 变更集落盘批（P2-2 已接线） }
    Checkpoint: Boolean;  { 快照/回滚 }
    Background: Boolean;  { 后台跑 + 心跳 }
    Terminal: Boolean;    { 伪终端会话（P2-3b-tool 已接线） }
    Breakpoint: Boolean;  { 断点管理 RPC + 逐次命中人工确认（P3-bpui2 双闭环，
      见 server CONTRACT §9.5） }
    Cost: Boolean;        { 花费服务端口径（永 False） }
  end;
function IdeCapsSupported: TIdeCaps;
{ K74：异步 turn 放行开关（见实现处说明） }
procedure SetAsyncTurnEnabled(AValue: Boolean);
function AsyncTurnEnabled: Boolean;
{ SHUT：关停收尾阶段机（F6/F7/K74 的顺序回归收敛到一处）。
  阶段单调只进：Running→Draining→DispatchDone→TurnDone→Detached→
  AsyncDone→GatesFreed→Done；重复进入返回终态，不重跑任何一步。
  快照只读，供 diag/门测；推进只走 AdvanceShutdown（收尾单点）。 }
type
  TDaemonShutdownPhase = (psRunning, psDraining, psDispatchDone, psTurnDone,
    psDetached, psAsyncDone, psGatesFreed, psDone);
function DaemonShutdownPhase: TDaemonShutdownPhase;
{ H-B：提交许可门（池 Shutdown 之后 SubmitDirect 静默丢任务：core
  TThreadPool.SubmitDirect 关后直接 Exit，无抛错无回值。调用方堆 Args
  泄漏 + RetainInFlight/门席位/D^.Active 泄漏。许可 = 阶段未进
  psDispatchDone（dispatch 池与 turn 池在此步之后依次 Shutdown）。
  判定与提交间仍有 ns 级交错窗口（Shutdown 不走 StatsMu），本门关掉
  的是关停期的确定性丢弃，不是把 core 改成返回值——后者是 core 反哺事项）。
  测试钩子置阶段（B95/F12 例：行为零改，门测直驱拒收分支）。 }
function TurnSubmitAllowed: Boolean;
{ H-E：泵提交许可门（续跑池最后才关：DetachAll 之前在飞 turn 仍需泵续跑，
  故阈值取阶段未进 psAsyncDone，与 turn 门的 psDispatchDone 区分。
  不允许即调用方不提交，泵拒收记 PumpRefused——签名不动，调用方票据走
  自有 finally 归还。门测锚点。H-E2：agent 侧经 `TRuntime.SetTurnAllowed`
  装配本回调进 runtime（`BindLocal` 单点），`StartTurnMachine` 不再前置
  问门——拒收由 runner 入口判定；`PumpShutdownPhase` 只读回调已退役。 }
function PumpSubmitAllowed: Boolean;
procedure ReactorStatPumpRefused;
{ H-E：泵适配器门测缝（行为零改：直造 TPoolPump；放行路由由既有异步套件
  覆盖，本缝只直驱拒收分支）。 }
function NewPoolPump(const APool: IThreadPool): ILLMPumpSubmit;
procedure DaemonSetShutdownPhaseForTest(APhase: TDaemonShutdownPhase);
function ConnMaxWorkers: Integer;

{ C3：MaxConns 在途上限注入（0=不限；负值归零；调用期解引，下次建循环生效） }
procedure SetConnMaxConns(AMax: Integer);
function ConnMaxConns: Integer;
{ C3：accept 判决计数快照（Accepted=已提交；ShedSched=D37 shed；ShedConns=MaxConns shed） }
procedure AcceptStats(out AAccepted, AShedSched, AShedConns: Int64);
function AcceptShedSched: Int64;
function AcceptShedConns: Int64;
{ C4：reactor 成帧计数快照（连接可读→TryRead→整帧计数；门测 TC-MS-007 锚点） }
function ConnReactorFrames: Int64;
{ C5：入站 FIFO 满 shed 计数（门测锚点） }
function ConnShedInbox: Int64;
{ H-D：摘除孤儿余量上报纯算（Pending 长度 + Sink 余量；无在飞且双空时
  调用方不调——干净摘除不算孤儿，判定仍在调用方。门测锚点。实体在实现段
  ReactorDetachConn 之前（FPC 单遍先声明后使用），此处为公开声明。） }
function DetachOrphanLostBytes(const APending: string;
  const ASinkRemainder: Int64): Int64;
{ R3 L3b-server：租户级送达等式纯算（字节守恒；DropClosed 为帧数口径，
  以 0 字节参与等式，帧数面由 `ConnDeliveryStats.DropClosed` 可查——双面
  表达见 R3 spec §6。ADropClosedFrames 只做良构守卫（负值即 false），
  不进字节加法（帧与字节量纲不同，相加即错）。门测直驱，零 IO 零线程）。 }
function TenantDeliveryBalanced(AEnqueuedBytes, AFlushedBytes: Int64;
  ADropClosedFrames: Integer; APumpLostBytes, ASlowDropBytes,
  ADetachLostBytes: Int64): Boolean;
{ H-K：首帧超时判定纯算（首字节时刻 + 超时窗 + 当前时刻 → 是否到期；干净空闲
  （无残留）永不到期。调用方 sweep 复核用，门测直驱，零 IO 零线程）。 }
function FirstFrameTimedOut(const AFirstByteAtMs, ANowMs: QWord;
  const AHasResidue: Boolean): Boolean;
procedure TurnStatShed;
procedure TurnStatInternalError;
{ N-T4：daemon 本地 shed 落 relay 审计环/统计键（`'local'` 键 + 统计租户。
  帧体仍走 `RelayShedData`，本过程只加计数审计；nil Server 即本地聚合键 ''。
  调用方：`TurnWaitShedLocked` + `TurnFastSubmitRefused`（daemon 两 shed 臂）。
  N-T4b：快路臂另有值语义重载 `RecordDaemonShedTenant`（租户先快照再释放，
  释放后零对象读，防 UAF）。 }
{ H-F：关停丢弃数落盘（turn 池前后 Submitted/Completed 经 ShutdownDropCount
  纯算，收尾接线处一次记入；负值钳零。门测锚点）。 }
procedure TurnStatDroppedBy(const ACount: Int64);
{ F12：等位 shed 测试钩子（B95 例：接口前向 2 行，产品行为零改）。
  类型由实现段上移至此，过程体不动；门测直驱满 Sink 断言记账归桶。 }
type
  PTurnWaiter = ^TTurnWaiter;
  TTurnWaiter = record
    Server: TAgentServer;
    Msg: TJsonRpcMessage;
    Sink: IConnSink;
    DeadlineMs: Int64;
  end;
procedure TurnWaitShedLocked(var AWaiter: TTurnWaiter; const AReason: string);
{ H-B：等位准入的守卫提交——许可即旧 admit（占位移交任务），拒收即就地
  shed（waiter 完好，直接 TurnWaitShedLocked：ShedTurn + 错帧 + 在飞归还，
  不 New 不提交）。调用方持 TurnWaitMu（与 shed 同序，无新锁序）。 }
procedure TurnWaitAdmitOrShedLocked(var AWaiter: TTurnWaiter);
{ H-B：快路拒收的配对回滚——门席位归还 + 在飞归还 + 具名 -32002（与门直拒
  同形，Submitted 不计数）。调用方无锁（TurnWaitMu 已放）。门测直调断言
  配对（ShedTurn + Submitted 零动 + 在飞归零 + 响应 -32002）。 }
procedure TurnFastSubmitRefused(AServer: TAgentServer;
  const AMsg: TJsonRpcMessage; var AResponse: TJsonRpcMessage;
  const AReason: string);
{ M14-L5-⑤ G-G17 分支A：等位满直拒动作（TurnStatShed + 租户桶记数审计 +
  具名 shed 错帧；AgentHandlerDaemon 等位满分支与本过程同体，门测直驱
  断言统计/审计/错帧三件）。 }
procedure DaemonShedWaitersFull(AServer: TAgentServer; const AMsg: TJsonRpcMessage;
  const AReason: string; out AResponse: TJsonRpcMessage);
{ R-G14: turn shed 帧体单源（message 构造 + string 帧装配；三臂共用：
  waiter shed / fast refused / waiters-full 直拒；code/message/data/id
  逐字节同形，TurnShedSameShape 看守）。 }
function MakeTurnShedMessage(const AMsg: TJsonRpcMessage;
  const AReason: string): TJsonRpcMessage;
function MakeTurnShed(const AMsg: TJsonRpcMessage;
  const AReason: string): string;
{ H-B：drain 拒收计数（wedge 拒收时 +1；F8 例：计数器边缘门测锚点）。 }
procedure ReactorStatDrainRefused;
{ H-C：drain 完成计数（与 DrainSubmitted 配对：Submitted-Done = 关停丢弃；
  drain 正常跑完只走这里，wedge 拒收走 DrainRefused 不走这里）。 }
procedure ReactorStatDrainDone;
{ H-F：关停丢弃数落盘（dispatch 池前后 DrainSubmitted/DrainDone 纯算记
  DrainDropped；续跑池无提交/完成计数，记 Wait 返回余量为 AsyncDropped。
  负值钳零。门测锚点）。 }
procedure ReactorStatDrainDroppedBy(const ACount: Int64);
procedure ReactorStatAsyncDroppedBy(const ACount: Int64);
{ H-C：关停排队有界排空（Shutdown 前调用：WaitAllTimeout 有界等，返剩余
  PendingCount。nil 池返 0。预算耗尽仍未排空 → 调用方调 Shutdown 丢弃余量，
  丢弃数 = ShutdownDropCount(前后 Submitted/Completed 差值)。core WaitAllTimeout
  是单次等待语义，此处按总 deadline 循环递减。 }
function WaitPoolDrainBounded(const APool: IThreadPool;
  const ABudgetNs: Int64): Int64;
{ H-C：关停丢弃数纯算（关停后 Submitted-Completed 差值；关停前已完成的旧
  工作用 Pre 锚定钳零，不把历史完成算成丢弃）。 }
function ShutdownDropCount(const APreSubmitted, APreCompleted,
  APostSubmitted, APostCompleted: Int64): Int64;
{ C7：turn 执行可观测性快照（grok queue_depth 同义：QueueDepth=在飞未完成
  turn 数；Latency*=turn 执行延迟；照 grok 埋点，为 async 改造提供基线） }
type
  TTurnStats = record
    Submitted: Int64;    { turn 提交数（准入后） }
    Completed: Int64;    { turn 完成数 }
    { C10：turn 提交 shed 数（D37 scTurn 运行+排队全满或有界等待超时；
      具名 -32002，可重试）。Submitted 只数准入的，shed 走这一项——
      QueueDepth 不受影响（shed 从未入队）。 }
    ShedTurn: Int64;
    { F8：-32603 数（执行期异常兜底帧；F7 根除后应恒 0。与 ShedTurn 分家：
      shed 是准入拒绝（预期内，daemon 记），本项是执行期异常（非预期，
      agent 兜底记，daemon 快照读）。 }
    InternalErrorTurn: Int64;
    Running: Int64;      { 正在执行数 }
    QueueDepth: Int64;   { 在飞未完成 = Submitted - Completed }
    { H-F：关停丢弃数（turn 池 Shutdown 丢弃的排队任务；前后 Submitted/
      Completed 经 ShutdownDropCount 纯算，收尾接线一次记入）。 }
    ShutdownDropped: Int64;
    LatencySumMs: Int64;
    LatencyMaxMs: Int64;
    { C8：turn 池已启动 worker 数（容量上界与在用数之差 = 惰性扩容省量）。
      取自 core IThreadPool.StartedWorkerCount。 }
    PoolStarted: Int64;
    { C8：turn 池瞬时积压（core IThreadPool.PendingCount = 排队 + 执行中，精确值）。
      与 QueueDepth 互补：QueueDepth 只数「已准入未完成」，看不到 D37
      kSchedGlobalMaxRunning=16 挡在外面的部分。本值长期贴近 16 即为「并发上限
      成了瓶颈」的直接证据，触发异步 turn 解锁的产品决策。 }
    PoolPending: Int64;
    { C8.1：出站 HTTP 的 feeder 线程在飞数（core 侧 RoundTrip 阻塞，provider 用
      一个 feeder 线程把「推」适配成「拉」供读侧 IReader 拉，见
      code888.provider.http 的 K65 活流出站 v2）。**每个在飞 LLM 请求占一个**，
      且句柄池无容量上限（桥持单槽 + 全局计数）。

      这一项与 PoolPending 相乘才是真实线程成本：turn 池 worker 线程本身几乎
      全在等 feeder。44 核 × 256 并发实测约为 44 + 44 = 88 线程，而非 44。
      turn 异步化后 PoolPending 归零，FeederLive 就是唯一的线程成本项。 }
    FeederLive: Int64;
    { K74：续跑/泵池的瞬时积压与已启动 worker 数。turn 侧 PoolPending 归零后，
      「等模型输出」这段搬到了这里（推送面任务 + 折叠交接）。它与 FeederLive
      一起构成**真实线程成本**，两个数一起看才不会被「turn 池变好」误导——
      只盯 turn 池等于拿指标当政绩。 }
    AsyncPending: Int64;
    AsyncStarted: Int64;
  end;
function TurnStats: TTurnStats;
{ C4：连接池已启动 worker 数快照（门测 TC-MS-007 上界锚点；GPool=nil 即 0） }
function ConnPoolStartedWorkers: Integer;
{ F2：单 reactor 三事上限快照（一次取齐；bench-reactor 门测与 5 轮采样读数
  口径。不含端到端延迟——dispatch_to_first_flush 由 bench 侧墙钟量）。 }
type
  TReactorBench = record
    Frames: Int64;        { 整帧数（读侧总量） }
    ReadBytes: Int64;     { TryRead 实读字节和 }
    Wakeups: Int64;       { 可读事件进入数（每唤醒摊帧数 = Frames/Wakeups） }
    DrainSubmitted: Int64;{ drain 任务提交数 }
    DrainActivePeak: Int64; { 提交跃迁时在飞 drain 峰值 }
    PumpCalls: Int64;     { 泵进入数 }
    PumpPartial: Int64;   { 余量进 Pending 数（泵反复 WouldBlock 的证据） }
    WatchPeak: Int64;     { 挂可写连接数峰值 }
    SweepCount: Int64;    { sweep 进入数 }
    SweepConns: Int64;    { sweep 累计刷连接数（均摊 = Conns/Count） }
    BufCompacted: Int64;  { 读前缀压实次数（BUF 门测锚点） }
    WatchDisarmed: Int64; { 可写兴趣摘除次数（BUF 门测锚点） }
    DecodeFail: Int64;    { 解码失败帧数（F11 门测锚点） }
    DrainRefused: Int64;  { 关后 wedge 拒收数（H-B 门测锚点；回滚配对见守卫注释） }
    DrainDone: Int64;     { drain 跑完数（H-C 门测锚点；与 DrainSubmitted 配对） }
    PumpRefused: Int64;   { 关后泵面拒收数（H-E 门测锚点；成功提交不记） }
    { H-F：关停丢弃数（dispatch 池 DrainSubmitted-DrainDone 差值；
      续跑池 Wait 返回余量；门测锚点）。 }
    DrainDropped: Int64;
    AsyncDropped: Int64;
  end;
function ReactorBenchStats: TReactorBench;

implementation

uses
  nextpas.core.sync.intf,
  nextpas.core.platform.io,
  nextpas.core.platform.io.base,
  nextpas.core.net.server.base,
  nextpas.core.net.server.ws.session,
  nextpas.core.system.sysutils,
  { C8.1：SSEFeederLiveCount —— 出站 HTTP feeder 线程在飞数。provider.http 的
    interface 不引用任何 code888.server 单元，故此处引用无循环依赖。 }
  code888.provider.http,
  { N-T4：daemon shed 落 relay 环/键（同模块内聚；stats/audit 只用
    base/sync，零 http 门面；daemon→stats/audit 单向，无反引）。 }
  code888.server.relay.stats,
  code888.server.relay.audit
  { K74：ILLMPumpSubmit/TPumpProc 缝的单元由接口段引入（H-E 加 NewPoolPump
    缝需接口可见；实现段不再重复引，FPC 禁两段同单元）。 };

{ MC1.3：WS sink 的 daemon 侧写回——裸 JSON 经帧会话 worker-push 出站。
  AUserData = TAgentServer 实例；从 server.RpcSinkCtx 取连接的 WS 帧会话
  （http 的 TWsAgentSink 装配时注入）。连接关闭时 ctx 由 sink 清 nil，
  迟到终态在此静默丢弃（与 daemon DropClosed 语义一致）。 }
procedure WsDaemonSinkFn(const APayload: string; AReply: Boolean;
  const AUserData: Pointer); forward;

{ MC1.3：WS 请求分派（http 的 TWsAgentSink 在 reactor 上下文调用）。
  AgentHandlerDaemon 语义原样复用：控制请求同步回复（经 server 的
  EmitRpcText → FJsonRpcSinkFn → WsDaemonSinkFn → SendTextFromWorker
  即时回投），turn/run 交 daemon 池异步执行、终态按原请求 ID 同路回投。 }
function WsRpcDaemonDispatch(const AMsg: TJsonRpcMessage;
  const AServer: TAgentServer;
  const ASession: IWebSocketFrameSession): Boolean; forward;
procedure WsDaemonSinkFn(const APayload: string; AReply: Boolean;
  const AUserData: Pointer);
var
  Srv: TAgentServer;
  Sess: IWebSocketFrameSession;
begin
  if (AUserData = nil) or (APayload = '') then
    Exit;
  Srv := TAgentServer(AUserData);
  if not Supports(Srv.RpcSinkCtx, IWebSocketFrameSession, Sess) or (Sess = nil) then
    Exit;
  { MC1.3 第二次反哺：reply 走帧会话保留槽（通知洪泛不得挤掉终态回包）；
    普通通知按可弃语义（帧会话 ReplyReserveBytes>0 时越界丢弃不杀连接）。 }
  if AReply then
    Sess.SendTextReplyFromWorker(APayload)
  else
    Sess.SendTextFromWorker(APayload);
end;

function WsRpcDaemonDispatch(const AMsg: TJsonRpcMessage;
  const AServer: TAgentServer;
  const ASession: IWebSocketFrameSession): Boolean;
var
  Resp: TJsonRpcMessage;
  Has, Stop, Deferred: Boolean;
begin
  Result := True;
  { 每连接会话与写回上下文装配（原子赋值；连接关闭时由 http sink 清）。 }
  AServer.SetRpcSinkCtx(ASession);
  AServer.SetJsonRpcSinkFn(@WsDaemonSinkFn);
  Has := False;
  Stop := False;
  Deferred := False;
  try
    AgentHandlerDaemon(AMsg, Resp, Has, Stop, Deferred, Pointer(AServer));
  except
    on E: TObject do
    begin
      { 与 ReactorRunFrame 的兜底同形：分发异常回 -32603，连接不断。 }
      if AMsg.Kind = rkRequest then
      begin
        Resp := MakeJsonRpcError(AMsg.IdStr, JSONRPC_INTERNAL_ERROR,
          'internal error: ' + CurrentExceptionMessage, '');
        CopyJsonRpcId(AMsg, Resp);
        ASession.SendTextReply(EncodeJsonRpcMessage(Resp));
      end;
      Exit;
    end;
  end;
  { 同步响应：reactor owner 上下文直接 SendText（deferred 由 agent 终态
    回调走 EmitRpcText → FJsonRpcSinkFn → WsDaemonSinkFn 的
    SendTextFromWorker 回投，两档各归其线程上下文）。 }
  if Has then
    ASession.SendTextReply(EncodeJsonRpcMessage(Resp));
end;

{ C2：accept 就绪态（poller 全局句柄；shutdown 路径 best-effort 唤醒）。
  poller 由 Accept 循环线程创建/关闭；GAcceptPollerValid 为 false 时
  唤醒为无操作（循环未建或已拆，StopEv 照常收敛关停）。 }
var
  GAcceptPoller: TPlatformPoller;
  GAcceptPollerValid: Boolean = False;
  { C5 缺陷 D：poller 是否仍开着（RunAcceptPollerLoop 建 poller 后置 True、
    close 前置 False）。关停时 DetachAll 在 poller 已 close 之后才跑，若仍
    调 platform_poller_remove 会在已释放 poller 上崩（LinuxFindPollEntry
    访问违规）——摘除据此跳过 remove（fd 随 poller 关闭一并消失）。 }
  GReactorPollerOpen: Boolean = False;
  { MC5 A 刀：daemon 域通知 hub（台账/重试队列跨连接存活；每段入口建、
    段收尾置 nil 并释放）。nil 时各连接 server 自建私有 hub（旧语义）。 }
  GDaemonNotifyHub: TServerNotifyHub = nil;
  { 门测注入缝：非 nil 时段入口**复用**该 hub 而非自建（不 owns）。
    借用标记必须独立于 override 本身：调用方可能在段收尾前就把 override
    置回 nil（门测正是如此），若靠比较指针判断就会误 free 调用方实例
    ——曾因此 double free 崩在门里。 }
  GTestNotifyHubOverride: TServerNotifyHub = nil;
  GDaemonNotifyHubBorrowed: Boolean = False;

{ MC5 B 刀：到期重试泵的 tick（由 accept 循环空闲切片驱动）。
  为什么必须在 daemon 侧驱动：用户离场后不再有新 turn，若泵只挂在派发点，
  「有界重试」永不执行。无 hub/无待重试时**零开销**（PumpDue 内部先判）。 }
procedure SetDaemonNotifyHubForTest(AHub: TServerNotifyHub);
begin
  GTestNotifyHubOverride := AHub;
end;

procedure NotifyTickFromReactor;
begin
  if GDaemonNotifyHub = nil then
    Exit;
  try
    GDaemonNotifyHub.PumpDue(Int64(GetTickCount64), 0);
  except
    { 泵异常绝不能打断 accept 循环。 }
  end;
end;

{ C2：唤醒阻塞于 poller_wait 的 Accept 循环（shutdown 即时性；eventfd
  水平语义——wake 早于 wait 不丢失，wait 立即返回；返回值忽略）。 }
procedure WakeAcceptPoller;
begin
  if GAcceptPollerValid then
    platform_poller_wake(GAcceptPoller);
end;

{ 处理器线程专属（M12 S14）：读 socket 直连；写经 GCurSink 入队。
  异步 turn / writer 线程用 TAgentServer.FSink / 显式 sink 引用，不依赖本 threadvar。 }
threadvar
  GConn: ITcpStream;
  GCurSink: IConnSink;

{ 单进程单池（RunAgentDaemon 建一次）；供处理器提交异步 turn 任务 }
var
  GPool: IThreadPool;
  GServerPoolReg: TPoolRegistry = nil;

{ M14-L5-⑤：本 daemon 段统计租户（RunAgentDaemon 双入口 ATenant 直注写入；
  P0-2 收窄：CLI 经 exit-3 门恒传 ''，来源仅 facade 注入；调用期解引，
  连接装配时读；空即本地聚合键 ''，与 relay.stats 回退语义同源；
  只影响统计/审计键，不做准入）。 }
var
  GDaemonStatTenant: string = '';
  { R-A5：daemon --provider <name> 名字注入（空 = 旧 fake 兜底，行为零变）。
    进程级单值、启动期一次写入、连接装配期只读；与 GDaemonStatTenant
    同形同生命周期，无运行期写竞争。坏名由 EnsureProvider→
    ResolveNamedProvider fail-closed，不在此判。 }
  GDaemonProviderName: string = '';

{ 远程面 R03：daemon TLS 面。启用后每个连接在 sniff/分流前先握手；上下文
  进程级单值，启动期一次写入、连接期只读（与 GDaemonProviderName 同形）。
  nil = 未启用（旧行为逐字节不变）。 }
  GDaemonTlsContext: ISSLContext = nil;

{ T4 进程池注册表（daemon 三池建池单源；与 runtime TeamPoolRegistry 同形，
  server 侧独立实例：daemon 生命周期与 runtime 团队不同，不共表。
  注册表对象生命周期 = 进程（GServerPoolReg 单例）；条目生命周期 = 段
  （段收尾 SHUT 关池后释条目，下段重建——Shutdown 后的池不可复用）。
  测试直连（GPool=nil 旧语义）不受影响。 }
function ServerPoolRegistry: TPoolRegistry;
begin
  if GServerPoolReg = nil then
    GServerPoolReg := TPoolRegistry.Create;
  Result := GServerPoolReg;
end;

{ K74 异步 turn：把「IThreadPool」适配成 K70 缝要的「泵面」。
  刻意做在 server 层而不是 provider 层——provider 是低层单元，给它加
  core.thread 依赖会把线程拉进单元图太早，破坏 cthreads 初始化顺序
  （实测 test_provider 181/0 → EAccessViolation@platform_thread_create）。
  缝只需要知道「往哪投」，不需要知道是哪个池。 }
type
  TPoolPump = class(TInterfacedObject, ILLMPumpSubmit)
  private
    FPool: IThreadPool;
  public
    constructor Create(APool: IThreadPool);
    procedure Submit(AProc: TPumpProc; AData: Pointer);
  end;

constructor TPoolPump.Create(APool: IThreadPool);
begin
  inherited Create;
  FPool := APool;
end;

procedure TPoolPump.Submit(AProc: TPumpProc; AData: Pointer);
begin
  { TPumpProc 与 core 的 TThreadProc 同签名，直接转交（无包装、无捕获）。
    H-E：先问泵许可——续跑池已 Shutdown 时提交必丢，此前丢后调用方票据
    永不归还（续跑/owner/门席位/在飞/堆 Ctx 全悬空）。拒收即记数返，
    不提交；调用方票据走自有 finally 归还（签名不动）。 }
  if not PumpSubmitAllowed then
  begin
    ReactorStatPumpRefused;
    Exit;
  end;
  if FPool <> nil then
    FPool.SubmitDirect(AData, AProc);
end;

{ H-E：泵适配器门测缝实体（直造，不问门；门在 Submit 内）。 }
function NewPoolPump(const APool: IThreadPool): ILLMPumpSubmit;
begin
  Result := TPoolPump.Create(APool);
end;

{ K74 续跑/泵池：跑「折叠已就绪」那一小段交接 + completion 的推送面任务。
  与 turn 池**分开**是刻意的：turn 池承载真实并发上限（工具执行也在那里），
  若把折叠后的记账/工具挪到这里，C9 门量的 turn 池读数会变好而真实上限没变。
  尺寸小即可——它不跑工具，只跑交接与推送。 }
var
  GAsyncPool: IThreadPool;
  GAsyncPump: ILLMPumpSubmit;
  { K74 放行开关。装配链（turn 机器挂起/回投/续跑/收尾）已落地。
    先前判定的「异步路把关停卡死」已查清：**不是关停路径的 bug**——是 C6 自己
    的 `PoolPending >= 1` 断言（锁的是同步路「turn 堵满池」的行为）在异步路下
    必然转红，再被该用例的失败清理缺陷（断言转红 → 跳过 `control/shutdown` →
    帧退出时池的无超时 join）放大成挂死。两处都修好后放行，故**默认开**。
    置 false 即退回全同步路径（turn 行为与 C9 读数都回到同步路的样）。}
  GAsyncTurnEnabled: Boolean = True;

{ K74 放行开关注入（门测/排障用） }
procedure SetAsyncTurnEnabled(AValue: Boolean);
begin
  GAsyncTurnEnabled := AValue;
end;

function AsyncTurnEnabled: Boolean;
begin
  Result := GAsyncTurnEnabled;
end;

{ SHUT：关停阶段（StatsMu 守卫；推进单调，读快照无锁外读全局）。
  多段 daemon 在同一进程先后起停时，每段入口复位 Running（见 ServeAcceptLoop），
  避免上一段的 Done 污染下一段门测。实现体在 StatsMu 定义之后（前向声明在此）。 }
var
  GShutdownPhase: TDaemonShutdownPhase = psRunning;

procedure ShutdownAdvanceTo(const APhase: TDaemonShutdownPhase); forward;

{ C1 连接层固定 worker 池：上限恒定，不随连接数涨。
  默认 0 = 自适应（core platform_cpu_count，按需启动）；显式值覆盖。
  调用期解引（ServeAcceptLoop 建池时读），运行中 daemon 下次建池生效。
  C6：拆成两个池——GConnMaxWorkers 管**短帧/连接任务**（读帧→成帧→分发，
  必须低延迟），GTurnMaxWorkers 管**长 turn 任务**（同步跑完整 LLM+工具，
  IO-bound 但占一个 worker 干等）。三仓（grok/codex tokio async、opencode 单
  线程事件循环）都是「turn 等 IO 让出线程，dispatch 永不饿死」；code888 线程
  模型下等效止血 = 池分离：长 turn 只占 turn 池，dispatch 池始终空载，
  读帧/cancel 永不被长 turn 堵住（小核机尤其：单池会被 8 个长 turn 占满）。 }
var
  GConnMaxWorkers: Integer = 0;
  GTurnMaxWorkers: Integer = 0;
  { F10：出站 Sink 帧上限（0=默认 256；门测设小值复现慢连接堆积） }
  GConnMaxOutCap: Integer = 0;
  { K74：续跑/泵池上限（0=自适应）。刻意**独立**于 turn 池：它只跑「折叠
    已就绪」那一小段交接与推送面任务，不跑工具、不承载并发上限，故按需起。}
  GAsyncMaxWorkers: Integer = 0;

{ K74 续跑池上限注入（0=自适应；门测可配固定值） }
procedure SetConnMaxAsyncWorkers(AMax: Integer);
begin
  if AMax < 0 then
    AMax := 0;
  GAsyncMaxWorkers := AMax;
end;

{ F10：出站 Sink 帧上限注入（0=默认 256；门测设小值复现慢连接堆积） }
procedure SetConnMaxOutCap(AMax: Integer);
begin
  if AMax < 0 then
    AMax := 0;
  GConnMaxOutCap := AMax;
end;

{ H2：装配纯函数实体（GConnMaxOutCap>0 即注入值，否则默认常量）。 }
function NewOutSinkCap: Integer;
begin
  if GConnMaxOutCap > 0 then
    Result := GConnMaxOutCap
  else
    Result := kDefaultOutCap;
end;

{ P2-1：IDE 能力声明实体（回执表单源；False 两项见接口头注升级路径）。 }
function IdeCapsSupported: TIdeCaps;
begin
  Result.Run := True;
  Result.Plan := True;
  Result.ToolStream := True;
  Result.Question := True;
  { P2-2：变更集落盘执行已接线（ApplyApprovedChangeSet 门控重入），翻 True。 }
  Result.ChangeSet := True;
  Result.Checkpoint := True;
  Result.Background := True;
  { P2-3b-tool：终端工具面已接线（Terminal 六 op），翻 True。 }
  Result.Terminal := True;
  { P3-bpui2：逐次命中确认闭环（pending + decide + ConfirmAsk 等决 +
    breakpoint-hit 事件），翻 True。 }
  Result.Breakpoint := True;
  Result.Cost := False;
end;

{ C1：连接层 worker 上限注入（0=自适应；测试/运维可配固定值；负值归零） }
procedure SetConnMaxWorkers(AMax: Integer);
begin
  if AMax < 0 then
    AMax := 0;
  GConnMaxWorkers := AMax;
end;

{ R-A5：启动期一次写入；Trim 归 TAgentServer.SetProviderName 单源，
  本 setter 只存原值不改语义。 }
procedure SetDaemonProviderName(const AName: string);
begin
  GDaemonProviderName := AName;
end;

function EnableDaemonTls(const AHome, ACommonName: string;
  out AError: string): Boolean;
var
  LMat: TServerTlsMaterial;
begin
  Result := False;
  AError := '';
  GDaemonTlsContext := nil;
  if not EnsureServerTlsMaterial(AHome, ACommonName, LMat, AError) then
    Exit;
  GDaemonTlsContext := ServerTlsContext(LMat);
  if GDaemonTlsContext = nil then
  begin
    AError := 'server tls: cannot build server context from ' + ServerTlsDir(AHome);
    Exit;
  end;
  Result := True;
end;

{ C6：turn 执行池上限注入（0=单源帽；门测设小值复现「长 turn 堵死读帧」） }
procedure SetConnMaxTurnWorkers(AMax: Integer);
begin
  if AMax < 0 then
    AMax := 0;
  GTurnMaxWorkers := AMax;
end;

function TurnPoolCapEffective: Integer;
begin
  if GTurnMaxWorkers > 0 then
    Exit(GTurnMaxWorkers);
  Result := CODE888_TURN_POOL_CAP;
end;

function DispatchPoolCapEffective: Integer;
begin
  { D2-T3：单源包装显式注入值；0=自适应直通 core，不在本轮钳核数。 }
  Result := GConnMaxWorkers;
end;

{ D2-T3b（2026-10-08）：dispatch 建池上限快照（建池调用期解引，
  0 自适应时 core 按 platform_cpu_count 起线程——建池即有界，零无界
  池；显式值直通。诊断只读，建池仍以 DispatchPoolCapEffective 为准）。 }
function DispatchPoolAutoWorkers: Integer;
begin
  { core TThreadPool.Create(0) 上界 = platform_cpu_count（源码实证，
    nextpas.core.thread.pool.pas 构造分支），本函数只读复用同一源，
    不重实现、不猜缺省。 }
  Result := platform_cpu_count;
  if Result <= 0 then
    Result := 1;
end;

function DispatchPoolCapSnapshot(out AConfigured, AConcrete: Integer): Boolean;
begin
  AConfigured := GConnMaxWorkers;
  AConcrete := AConfigured;
  if AConcrete <= 0 then
    AConcrete := DispatchPoolAutoWorkers;
  Result := AConcrete > 0;
end;

function ConnMaxWorkers: Integer;
begin
  Result := GConnMaxWorkers;
end;

{ C2：accept 就绪态（poller 全局句柄；shutdown 路径 best-effort 唤醒）。
  poller 由 Accept 循环线程创建/关闭；GAcceptPollerValid 为 false 时
  唤醒为无操作（循环未建或已拆，StopEv 照常收敛关停）。 }
{ C3：在途上限与判决计数（GConnMaxConns=0 不限；计数本地，observer 后继；
  accept 单线程写 + 门测读，GStatsMu 守护）。
  C4：GReactorFrames=reactor 整帧计数（reactor 单线程写 + 门测读，同锁守护）。
  C5：GShedInbox=入站 FIFO 满 shed 计数（reactor 单线程写 + 门测读）。
  F2：读/分发/泵三事上限口径（同锁守护，采样走 ReactorBenchStats 一次取）：
  GF2ReadBytes=TryRead 实读字节和；GF2Wakeups=可读事件进入数；
  GF2DrainSubmitted=drain 任务提交数；GF2DrainActive/GF2DrainActivePeak=
  提交跃迁时在飞 drain 数/峰值；GF2PumpCalls=泵进入数；GF2PumpPartial=
  余量进 Pending 数；GF2WatchPeak=挂可写连接数峰值；
  GF2SweepCount/GF2SweepConns=sweep 进入数/累计刷连接数。 }
var
  GConnMaxConns: Integer = 256;
  GAccepted, GShedSched, GShedConns, GReactorFrames, GShedInbox: Int64;
  GF2ReadBytes, GF2Wakeups, GF2DrainSubmitted, GF2DrainActive: Int64;
  GF2DrainActivePeak, GF2PumpCalls, GF2PumpPartial, GF2WatchPeak: Int64;
  GF2SweepCount, GF2SweepConns: Int64;
  { BUF：读前缀压实次数 + 可写兴趣摘除次数（门测锚点；成功才记）。 }
  GF2BufCompacted, GF2WatchDisarmed: Int64;
  { F11：解码失败帧数（门测锚点；成帧正确但 JSON-RPC 非法）。 }
  GF2DecodeFail: Int64;
  { H-B：关后 wedge 拒收数（门测锚点；成功提交不记，只记拒收回滚）。 }
  GF2DrainRefused: Int64;
  { H-E：关后泵面拒收数（门测锚点；成功提交不记，只记拒收）。 }
  GF2PumpRefused: Int64;
  { H-C：drain 跑完数（门测锚点；与 DrainSubmitted 配对，差值即关停丢弃）。 }
  GF2DrainDone: Int64;
  { H-F：dispatch/续跑池关停丢弃数（门测锚点；收尾接线一次记入，只加不减）。 }
  GF2DrainDropped, GF2AsyncDropped: Int64;
  { C7：turn 执行埋点（grok queue_depth 同义）。reactor(提交) + turn 池(起止)
    多线程写，GStatsMu 守护，读走 TurnStats 快照（同锁一次取）。 }
  GTurnsSubmitted, GTurnsCompleted, GTurnsRunning: Int64;
  { C10：shed 计数（与上面同一把 GStatsMu 守护） }
  GShedTurn: Int64;
  { H-F：turn 池关停丢弃数（门测锚点；收尾接线一次记入，只加不减）。 }
  GTurnDropped: Int64;
  GTurnLatencySumMs, GTurnLatencyMaxMs: Int64;
  { M14-L5-⑤ G-G1：非 relay.stats 租户表锁（同名不同实例，
    见 relay.stats.pas GStatsMu 段互指注记）。 }
  GStatsMu: INativeMutex;

function StatsMu: INativeMutex; forward;

{ C7：turn 埋点自增（提交/起止/延迟），GStatsMu 守护 }
procedure TurnStatSubmit;
begin
  StatsMu.Acquire;
  try
    Inc(GTurnsSubmitted);
  finally
    StatsMu.Release;
  end;
end;


procedure TurnStatInternalError;
begin
  AgentStatInternalError;
end;

{ N-T4 实体：见接口段注记。`Server.StatTenant` 取 daemon 双入口透传租户；
  经 `RelayNormalizeTenant` 单源修整（与 `TAgentServer.SetStatTenant` 同源），
  空即本地聚合键 ''。
  N-T4b：值语义租户重载——快路拒收臂必须先快照租户再 ReleaseInFlight
  （释放后对象读为 UAF），故该臂只调本重载，不碰 AServer。 }
procedure RecordDaemonShed(AServer: TAgentServer; const AReason: string);
var
  LTenant: string;
begin
  LTenant := '';
  if AServer <> nil then
    LTenant := RelayNormalizeTenant(AServer.StatTenant);
  RelayStatsRecordShed(kRelayStatsLocalTransport, LTenant);
  RelayAuditEmit(rakShed, kRelayStatsLocalTransport, LTenant,
    RelayAuditClipDetail(AReason), QWord(GetTickCount64));
end;

{ N-T4b 值语义重载：transport/tenant 皆为值参（调用方传入已归一租户），
  零对象读，释放后调用安全。记数审计对与 RecordDaemonShed 同形。 }
procedure RecordDaemonShedTenant(const ATransport, ATenant, AReason: string);
begin
  RelayStatsRecordShed(ATransport, ATenant);
  RelayAuditEmit(rakShed, ATransport, ATenant,
    RelayAuditClipDetail(AReason), QWord(GetTickCount64));
end;

{ M14-L5-⑤ G-G17 分支A实体：等位满直拒与等位者 shed 同形（见上接口注记）。 }
procedure DaemonShedWaitersFull(AServer: TAgentServer; const AMsg: TJsonRpcMessage;
  const AReason: string; out AResponse: TJsonRpcMessage);
begin
  TurnStatShed;
  RecordDaemonShed(AServer, AReason);
  AResponse := MakeTurnShedMessage(AMsg, AReason);
end;

{ C10：turn shed 埋点（准入失败同步记数，不经提交/起止对；R-G17 单体，
  旧 TurnStatShedBody 已折叠，无转发残留）。 }
procedure TurnStatShed;
begin
  StatsMu.Acquire;
  try
    Inc(GShedTurn);
  finally
    StatsMu.Release;
  end;
end;

{ H-F：turn 关停丢弃计数实体（GStatsMu 守护；负值钳零，只加不减）。 }
procedure TurnStatDroppedBy(const ACount: Int64);
begin
  if ACount <= 0 then
    Exit;
  StatsMu.Acquire;
  try
    Inc(GTurnDropped, ACount);
  finally
    StatsMu.Release;
  end;
end;

procedure TurnStatStart;
begin
  StatsMu.Acquire;
  try
    Inc(GTurnsRunning);
  finally
    StatsMu.Release;
  end;
end;

procedure TurnStatDone(const ALatencyMs: Int64);
begin
  StatsMu.Acquire;
  try
    Dec(GTurnsRunning);
    Inc(GTurnsCompleted);
    Inc(GTurnLatencySumMs, ALatencyMs);
    if ALatencyMs > GTurnLatencyMaxMs then
      GTurnLatencyMaxMs := ALatencyMs;
  finally
    StatsMu.Release;
  end;
end;

function TurnStats: TTurnStats;
var
  LPool, LAsync: IThreadPool;
begin
  { 锁序单向：先在 StatsMu 外取 core 池读数（池有自己的锁），再取 StatsMu。
    两把锁不得交叉持有，否则与 turn 任务侧「先 StatsMu 后池」的路径互锁。 }
  LPool := GPool;
  LAsync := GAsyncPool;
  StatsMu.Acquire;
  try
    Result.Submitted := GTurnsSubmitted;
    Result.Completed := GTurnsCompleted;
    Result.ShedTurn := GShedTurn;
    Result.Running := GTurnsRunning;
    Result.QueueDepth := GTurnsSubmitted - GTurnsCompleted;
    Result.ShutdownDropped := GTurnDropped;
    Result.LatencySumMs := GTurnLatencySumMs;
    Result.LatencyMaxMs := GTurnLatencyMaxMs;
  finally
    StatsMu.Release;
  end;
  { 池读数在 StatsMu 之外取：PendingCount / StartedWorkerCount 自带池锁，
    两把锁保持单向不交叉，避免与 turn 任务侧互锁。 }
  Result.PoolPending := 0;
  Result.PoolStarted := 0;
  if LPool <> nil then
  begin
    Result.PoolPending := LPool.PendingCount;
    Result.PoolStarted := LPool.StartedWorkerCount;
  end;
  { feeder 计数在 StatsMu 之外取：它是 provider 的全局计数，自带同步。 }
  Result.FeederLive := SSEFeederLiveCount;
  { F8：-32603 计数在 StatsMu 之外取：它是 agent 的全局计数，自带同步。 }
  Result.InternalErrorTurn := AgentInternalErrorCount;
  { K74 续跑/泵池读数：与上面同一把「先池后 StatsMu」的锁序，自带池锁。 }
  Result.AsyncPending := 0;
  Result.AsyncStarted := 0;
  if LAsync <> nil then
  begin
    Result.AsyncPending := LAsync.PendingCount;
    Result.AsyncStarted := LAsync.StartedWorkerCount;
  end;
end;

function StatsMu: INativeMutex;
begin
  if GStatsMu = nil then
    GStatsMu := Mutex;
  Result := GStatsMu;
end;

{ SHUT：阶段推进实体（单调只进；重复进入返回终态，不重跑任何一步）。 }
procedure ShutdownAdvanceTo(const APhase: TDaemonShutdownPhase);
begin
  StatsMu.Acquire;
  try
    if Ord(APhase) > Ord(GShutdownPhase) then
      GShutdownPhase := APhase;
  finally
    StatsMu.Release;
  end;
end;

function DaemonShutdownPhase: TDaemonShutdownPhase;
begin
  StatsMu.Acquire;
  try
    Result := GShutdownPhase;
  finally
    StatsMu.Release;
  end;
end;

{ H-B：提交许可实体（阶段未进 psDispatchDone；dispatch 池与 turn 池在此步
  之后依次 Shutdown，此前的提交必达，此后的提交必丢）。 }
function TurnSubmitAllowed: Boolean;
begin
  Result := DaemonShutdownPhase < psDispatchDone;
end;

{ H-E：泵提交许可实体（阶段未进 psAsyncDone；续跑池最后才关，DetachAll
  之前在飞 turn 仍需泵续跑——阈值晚于 turn 门，与之区分）。 }
function PumpSubmitAllowed: Boolean;
begin
  Result := DaemonShutdownPhase < psAsyncDone;
end;

{ H-B：测试钩子置阶段实体（直赋，绕过单调推进；门测专用，产品路只调
  ShutdownAdvanceTo）。 }
procedure DaemonSetShutdownPhaseForTest(APhase: TDaemonShutdownPhase);
begin
  StatsMu.Acquire;
  try
    GShutdownPhase := APhase;
  finally
    StatsMu.Release;
  end;
end;

{ H-B：drain 拒收计数实体（GStatsMu 守护；F8 例）。 }
procedure ReactorStatDrainRefused;
begin
  StatsMu.Acquire;
  try
    Inc(GF2DrainRefused);
  finally
    StatsMu.Release;
  end;
end;

{ H-E：泵拒收计数实体（GStatsMu 守护；成功提交不记，只记拒收回滚）。 }
procedure ReactorStatPumpRefused;
begin
  StatsMu.Acquire;
  try
    Inc(GF2PumpRefused);
  finally
    StatsMu.Release;
  end;
end;

{ H-C：drain 完成计数实体（GStatsMu 守护；与提交配对，差值即关停丢弃）。 }
procedure ReactorStatDrainDone;
begin
  StatsMu.Acquire;
  try
    Inc(GF2DrainDone);
  finally
    StatsMu.Release;
  end;
end;

{ H-F：关停丢弃计数实体（GStatsMu 守护；负值钳零，只加不减）。 }
procedure ReactorStatDrainDroppedBy(const ACount: Int64);
begin
  if ACount <= 0 then
    Exit;
  StatsMu.Acquire;
  try
    Inc(GF2DrainDropped, ACount);
  finally
    StatsMu.Release;
  end;
end;

procedure ReactorStatAsyncDroppedBy(const ACount: Int64);
begin
  if ACount <= 0 then
    Exit;
  StatsMu.Acquire;
  try
    Inc(GF2AsyncDropped, ACount);
  finally
    StatsMu.Release;
  end;
end;

{ H-C：关停排队有界排空实体（总 deadline 循环：PendingCount 零即止，
  否则 WaitAllTimeout(剩余)；core 单次等待语义下虚假唤醒/超时只耗一轮，
  deadline 递减保证总有界。nil 池返 0；负预算按 0 轮直接读剩余）。 }
function WaitPoolDrainBounded(const APool: IThreadPool;
  const ABudgetNs: Int64): Int64;
var
  Deadline, Remain: Int64;
begin
  Result := 0;
  if APool = nil then
    Exit;
  if ABudgetNs <= 0 then
  begin
    Result := APool.PendingCount;
    Exit;
  end;
  Deadline := GetTickCount64 + (ABudgetNs div 1000000);
  repeat
    Result := APool.PendingCount;
    if Result <= 0 then
    begin
      Result := 0;
      Exit;
    end;
    Remain := (Deadline - GetTickCount64) * 1000000;
    if Remain <= 0 then
      Exit;
    if Remain > 50000000 then
      Remain := 50000000;
    APool.WaitAllTimeout(Remain);
  until False;
end;

{ H-C：关停丢弃数纯算实体（Post 差值钳零：关停前已完成的旧工作不算丢弃）。 }
function ShutdownDropCount(const APreSubmitted, APreCompleted,
  APostSubmitted, APostCompleted: Int64): Int64;
var
  Pre, Post: Int64;
begin
  Pre := APreSubmitted - APreCompleted;
  Post := APostSubmitted - APostCompleted;
  Result := Post - Pre;
  if Result < 0 then
    Result := 0;
end;

{ C3：MaxConns 注入（0=不限；负值归零；调用期解引，下次建循环生效） }
procedure SetConnMaxConns(AMax: Integer);
begin
  if AMax < 0 then
    AMax := 0;
  GConnMaxConns := AMax;
end;

function ConnMaxConns: Integer;
begin
  Result := GConnMaxConns;
end;

procedure AcceptStats(out AAccepted, AShedSched, AShedConns: Int64);
begin
  StatsMu.Acquire;
  try
    AAccepted := GAccepted;
    AShedSched := GShedSched;
    AShedConns := GShedConns;
  finally
    StatsMu.Release;
  end;
end;

function AcceptShedSched: Int64;
var
  A, S, C: Int64;
begin
  AcceptStats(A, S, C);
  Result := S;
end;

function AcceptShedConns: Int64;
var
  A, S, C: Int64;
begin
  AcceptStats(A, S, C);
  Result := C;
end;

{ C4：reactor 整帧计数快照（GReactorFrames；reactor 单线程递增，门测读） }
function ConnReactorFrames: Int64;
begin
  StatsMu.Acquire;
  try
    Result := GReactorFrames;
  finally
    StatsMu.Release;
  end;
end;

{ C5：入站 FIFO 满 shed 计数（门测锚点） }
function ConnShedInbox: Int64;
begin
  StatsMu.Acquire;
  try
    Result := GShedInbox;
  finally
    StatsMu.Release;
  end;
end;

{ F2：单 reactor 三事上限快照实体（类型见 interface；GStatsMu 守护）。 }
function ReactorBenchStats: TReactorBench;
begin
  StatsMu.Acquire;
  try
    Result.Frames := GReactorFrames;
    Result.ReadBytes := GF2ReadBytes;
    Result.Wakeups := GF2Wakeups;
    Result.DrainSubmitted := GF2DrainSubmitted;
    Result.DrainActivePeak := GF2DrainActivePeak;
    Result.PumpCalls := GF2PumpCalls;
    Result.PumpPartial := GF2PumpPartial;
    Result.WatchPeak := GF2WatchPeak;
    Result.SweepCount := GF2SweepCount;
    Result.SweepConns := GF2SweepConns;
    Result.BufCompacted := GF2BufCompacted;
    Result.WatchDisarmed := GF2WatchDisarmed;
    Result.DecodeFail := GF2DecodeFail;
    Result.DrainRefused := GF2DrainRefused;
    Result.PumpRefused := GF2PumpRefused;
    Result.DrainDone := GF2DrainDone;
    Result.DrainDropped := GF2DrainDropped;
    Result.AsyncDropped := GF2AsyncDropped;
  finally
    StatsMu.Release;
  end;
end;

{ C4：连接池已启动 worker 数快照（GPool=nil 即 0；门测上界锚点） }
function ConnPoolStartedWorkers: Integer;
begin
  if GPool <> nil then
    Result := GPool.StartedWorkerCount
  else
    Result := 0;
end;

{ M12 后置刀: 全局关停事件（control/shutdown 置位；Accept 轮询线程据此
  退出——阻塞 accept 无法被 close 唤醒，用非阻塞 TryAccept + 50ms 事件
  等待节拍，shutdown 立即唤醒）。单 daemon 进程内单实例。 }
var
  GStopEvent: IEvent;
  { 非阻塞 accept 轮询间隔（ns）}
const
  POLL_INTERVAL_NS = 50 * 1000000;

function ConnRead(var ABuf; const ACount: SizeUInt): SizeUInt;
begin
  Result := GConn.Read(ABuf, ACount);
end;

function ConnWrite(const ABuf; const ACount: SizeUInt): SizeUInt;
var
  S: string;
begin
  if GCurSink <> nil then
  begin
    SetString(S, PAnsiChar(@ABuf), ACount);
    { F10：出站满不断生产者——TryEnqueue 即返，满而丢记 SlowDrop（泵零进展
      且满时断开慢端，见 ReactorPumpConn）。旧阻塞语义下 8 个慢连接占满
      turn 池致吞吐归零。 }
    if GCurSink.TryEnqueueReply(S) then
      Result := ACount
    else
    begin
      { H-H：关后迟到分桶——已关跳过（DropClosed 已记），未关才记 SlowDrop。 }
      OutStatSlowDropUnlessClosed(GCurSink, Int64(Length(S)));
      Result := 0;
    end;
  end
  else
    { M12 S14: 无出站队列（GPool 未建 / 测试直连）→ 同步直写 socket }
    Result := GConn.Write(ABuf, ACount);
end;

{ C4：reactor 连接写端（TAgentServer.FWriteFn；reactor 路 FSink 永非 nil，
  Handle 同步响应走 FSink.TryEnqueue；本函数仅兜底永不可达分支）。 }
function ReactorConnWrite(const ABuf; const ACount: SizeUInt): SizeUInt;
begin
  Result := ACount;
end;

{ F1：daemon 侧 turn 准入等位队列（grok-build 式事件唤醒，见
  reference-codebases §3.18）。drain 只 TryEnter，命中即交；排队则把
  (Server/Msg/Sink/Deadline) 交进本队列即返，不占任何 worker。
  DaemonTurnDone 的 Leave 后顺手重试（完成事件驱动，无轮询线程）；
  超限/超时具名 -32002 shed。队列本身有界（= 门 TurnCaps.MaxQueued，
  与 C10 同帽），超限即 shed——shed 语义只看门总额，不看上游宽度。 }
var
  GTurnWaitMu: INativeMutex;
  GTurnWait: array of TTurnWaiter;
  GTurnWaitHead: Integer;

function TurnWaitMu: INativeMutex;
begin
  { eager 初始化（见本单元 initialization 段，沿 sched.pas/flock.pas 模式）：
    mutex 进程生命期，此处无懒分支，零竞态。 }
  Result := GTurnWaitMu;
end;

{ 队列长度（快照读；调用方持锁或只作门测采样） }
function TurnWaitDepthLocked: Integer;
begin
  Result := Length(GTurnWait) - GTurnWaitHead;
end;

{ E-T4：等位深度持锁快照（单锁只读长度差，不嵌其他锁；diag 一屏行取数用）。 }
function TurnWaitDepthSnapshot: Integer;
begin
  TurnWaitMu.Acquire;
  try
    Result := TurnWaitDepthLocked;
  finally
    TurnWaitMu.Release;
  end;
end;

procedure TurnWaitPush(const AServer: TAgentServer; const AMsg: TJsonRpcMessage;
  const ASink: IConnSink; const ADeadlineMs: Int64);
var
  W: PTurnWaiter;
begin
  SetLength(GTurnWait, Length(GTurnWait) + 1);
  W := @GTurnWait[High(GTurnWait)];
  W^.Server := AServer;
  W^.Msg := AMsg;
  W^.Sink := ASink;
  W^.DeadlineMs := ADeadlineMs;
  { 偶尔压实，避免 Head 单调右移（洪泛 160 条下最多一次压实，无害）。 }
  if (GTurnWaitHead > 1024) and (GTurnWaitHead > Length(GTurnWait) div 2) then
  begin
    Delete(GTurnWait, 0, GTurnWaitHead);
    GTurnWaitHead := 0;
  end;
end;

{ 构造具名 shed 错帧（-32002 turn_shed，可重试；与 C10 同形）。
  L3 codeServer888 §6：data 带 source 键（local-d37 本地门 / tenant-relay
  出站租户桶，同形不同源，调用方按 source 分流）。
  R-G14 单源：message 构造归 MakeTurnShedMessage（三臂共用），本函数只加帧装配。 }
function MakeTurnShedMessage(const AMsg: TJsonRpcMessage;
  const AReason: string): TJsonRpcMessage;
begin
  Result := MakeJsonRpcError(AMsg.IdStr, JSONRPC_SERVER_BUSY,
    'server busy; turn shed (retryable): ' + AReason,
    RelayShedData(kRelayShedSourceLocal));
  CopyJsonRpcId(AMsg, Result);
end;

function MakeTurnShed(const AMsg: TJsonRpcMessage; const AReason: string): string;
var
  R: TJsonRpcMessage;
begin
  R := MakeTurnShedMessage(AMsg, AReason);
  Result := FramePayload(EncodeJsonRpcMessage(R));
end;

{ 等位者 shed 一条：记数 + 错帧入其连接 Sink + 唤醒刷出 + 归还在飞。
  F9：TryEnqueue 非阻塞——旧 Enqueue 在出站 Sink 满时阻塞调用方，而调用方
  正持 TurnWaitMu 全局锁：一个慢连接即可拖住全部 turn 准入/重试/排空。
  F12：满而丢的 shed 帧按字节记 SlowDrop（生产者侧满丢；泵本轮没碰这帧，
  记 PumpLost 等于把背压伪装成泵故障）。 }
procedure TurnWaitShedLocked(var AWaiter: TTurnWaiter; const AReason: string);
var
  F: string;
  LServer: TAgentServer;
begin
  TurnStatShed;
  { N-T4：先取 Server 再记数（末尾清 nil 前快照；ReleaseInFlight 后对象仍有效）。 }
  LServer := AWaiter.Server;
  RecordDaemonShed(LServer, AReason);
  { shed 错帧回**入队时捕获的**连接 Sink（S1 槽位切换后 server.FSink 可能
    已换——shed 仍归原连接，旧语义逐字不变：满丢 SlowDrop、关后 DropClosed）。
    MC1.3：WS 等位者无 LSP Sink（OutSink=nil），经 server 出站第三档
    （FJsonRpcSinkFn）回投；EmitRpcText 非阻塞，持 TurnWaitMu 安全。 }
  if AWaiter.Sink <> nil then
  begin
    F := MakeTurnShed(AWaiter.Msg, AReason);
    if Length(F) > 0 then
      if not AWaiter.Sink.TryEnqueueReply(F) then
        { H-H：关后迟到分桶（同上）。 }
        OutStatSlowDropUnlessClosed(AWaiter.Sink, Int64(Length(F)));
  end
  else if LServer <> nil then
    LServer.EmitRpcText(EncodeJsonRpcMessage(
      MakeTurnShedMessage(AWaiter.Msg, AReason)), True);
  WakeAcceptPoller;
  if AWaiter.Server <> nil then
    AWaiter.Server.ReleaseInFlight;
  AWaiter.Server := nil;
  AWaiter.Sink := nil;
end;

{ 等位者准入一条：占提交时在飞（调用方已持有 waiter 那一份，直接移交
  给任务，TurnTaskProc 结束时归还——与 C10 同形状）。
  接口已声明（H-B 守卫版）；实体落在 TurnTaskProc 之后（FPC 要求被引用
  的 PTurnArgs/TurnTaskProc 先声明），此处不再 forward。 }

{ Leave 后的完成事件：重试等位队列。过期先 shed（不占运行位），
  有运行位即交，门仍满则停（等下一次 Leave）。单调推进，无轮询。 }
procedure TurnWaitRetry;
var
  W: TTurnWaiter;
  Reason: string;
  NowMs: Int64;
begin
  if GPool = nil then
    Exit;
  TurnWaitMu.Acquire;
  try
    while TurnWaitDepthLocked > 0 do
    begin
      W := GTurnWait[GTurnWaitHead];
      Inc(GTurnWaitHead);
      NowMs := GetTickCount64;
      if NowMs >= W.DeadlineMs then
      begin
        TurnWaitShedLocked(W, 'wait timeout');
        Continue;
      end;
      if SharedSchedGate.TryEnter(scTurn, 1, Reason) = sdRun then
      begin
        TurnWaitAdmitOrShedLocked(W);
        Continue;
      end;
      { 门仍满：把本条放回队首，停等下一次 Leave（避免空转抢位）。 }
      Dec(GTurnWaitHead);
      GTurnWait[GTurnWaitHead] := W;
      Break;
    end;
    if GTurnWaitHead >= Length(GTurnWait) then
    begin
      SetLength(GTurnWait, 0);
      GTurnWaitHead := 0;
    end;
  finally
    TurnWaitMu.Release;
  end;
end;

{ 关停排空：等位者全 shed（迟到帧进各自 Sink + 计数，连接已摘则进
  DropClosed——有去处、有计数，不静默）。 }
procedure TurnWaitDrainAll(const AReason: string);
var
  W: TTurnWaiter;
begin
  TurnWaitMu.Acquire;
  try
    while TurnWaitDepthLocked > 0 do
    begin
      W := GTurnWait[GTurnWaitHead];
      Inc(GTurnWaitHead);
      TurnWaitShedLocked(W, AReason);
    end;
    SetLength(GTurnWait, 0);
    GTurnWaitHead := 0;
  finally
    TurnWaitMu.Release;
  end;
end;

{ writer 线程上下文已上收接口（门测直驱）；此处仅剩异步 turn 任务参数 }
type
  PTurnArgs = ^TTurnArgs;
  TTurnArgs = record
    Server: TAgentServer;
    Msg: TJsonRpcMessage;
    { K74：turn 已被交给**可挂起**的机器（异步路）。为真时本任务只跑完首段就
      返回，C7 延迟埋点不能在这里收尾——端到端延迟改由机器终态回调按**整段**
      时长记账，否则量到的只是首段（实测 max=1ms 而非真实的 400ms）。}
    AsyncTurn: Boolean;
  end;

{ B11：writer 排空宽限（ms；单源 CODE888_SERVER_WRITER_DRAIN_MS） }
const
  kWriterDrainMs = CODE888_SERVER_WRITER_DRAIN_MS;

{ H-C：关停排空预算（ns；每池 Shutdown 前 WaitPoolDrainBounded 的总时限。
  正常关停队列秒空（drain/turn/续跑任务都是 ms 级），2s 是数量级余量；
  超时则 Shutdown 丢弃余量并计数——关停必须有界，不等无限排空）。 }
const
  kShutdownDrainBudgetNs = 2000000000;

{ 关停挂死修复：池 join 预算（ns；core ShutdownTimeout 用）。正常关停链
  秒级收束（实测最慢约 11s 系高负载排空预算逐个到期），30s 只可能是 worker
  卡死（任务永不返回）。到期不无超时 join——挂死比脏退更坏：无超时 join
  把关停链永久钉死（门测套件挂死与生产退出挂死同源，gdb 取证）。到期走
  fail-fast（Halt(1)，结构化 FATAL 先行）：引擎已楔死， supervised 重启
  优于永久挂起。core 尚无 halt 门面，待有后替换（此处 Halt 无需 uses 子句，
  不触发 RTL-LEAK 门）。 }
const
  kShutdownJoinBudgetNs = 30000000000;

procedure PoolShutdownBounded(const APool: IThreadPool; const AName: string);
begin
  if APool = nil then
    Exit;
  if not APool.ShutdownTimeout(kShutdownJoinBudgetNs) then
  begin
    WriteLn(ErrOutput, 'FATAL: server shutdown: ' + AName +
      ' pool join timed out after 30s (stuck worker); failing fast instead of hanging');
    Halt(1);
  end;
end;

{ F1 等位准入的真正提交点——实体必须落在 TurnTaskProc **之后**
  （FPC preceding forward 解析要求被引用的例程先声明；此处若放实体，
  PTurnArgs/TurnTaskProc 尚未声明即编不过）。调用方持 TurnWaitMu，
  SubmitDirect 非阻塞，无锁序问题。见 TurnTaskProc 之后实体段。 }


{ 每连接 writer 线程：队列关闭并排空 → 退出。AData 堆分配，退出时释放；
  Done 置位在 RunConnWriter 内（直驱门测同语义）。 }
procedure WriterThread(AData: Pointer);
var
  C: PWriterCtx;
begin
  C := PWriterCtx(AData);
  try
    RunConnWriter(C^);
  finally
    Dispose(C);
  end;
end;

procedure RunConnWriter(const ACtx: TWriterCtx);
var
  F: string;
begin
  try
    while ACtx.Sink.RecvFrame(F) do
      if Length(F) > 0 then
        try
          ACtx.Conn.Write(F[1], SizeUInt(Length(F)));
          { C11：旧直写路的送达也记 Flushed（与 reactor 泵同口径）。 }
          OutStatFlushed(Int64(Length(F)));
        except
          on E: TObject do
          begin
            { B11：socket 已死即停写（收尾中止/半开对端常见；旧代码逃逸异常）。
              写线程无错可报上游——一律 Break，Done 照常置位。
              H-G：已出队但写不出去的帧按整帧记 PumpLost（与 reactor 泵
              W 未定口径同形，异常 path 无部分送达可言）。 }
            OutStatPumpLost(Int64(Length(F)));
            Break;
          end;
        end;
  finally
    ACtx.Done.SetEvent;
  end;
end;

procedure CloseConnWriter(const ASink: IConnSink; const AConn: ITcpStream;
  const ADone: IEvent);
var
  LBoundNs: Int64;
begin
  LBoundNs := Int64(kWriterDrainMs) * 1000000;
  ASink.Close;   { 停新帧；writer 排空剩余后退出 }
  if ADone.WaitTimeout(LBoundNs) then
    Exit;   { 优雅排空完成：健康路径与旧语义一致，不碰 socket }
  try
    AConn.Shutdown;   { 宽限内未排空（writer 卡死）：强制中止 }
  except
    on E: TObject do
      ;   { 已死 socket 的中止失败非错（第二轮兜底在后） }
  end;
  try
    AConn.Close;   { 释放句柄（与任务结束时 refcount 释放幂等） }
  except
    on E: TObject do
      ;
  end;
  ADone.WaitTimeout(LBoundNs);   { 二轮：socket 已中止，writer 必退；超时则放弃 }
end;

procedure DaemonTurnDone(ALatencyMs: Int64);
begin
  TurnStatDone(ALatencyMs);
  { C10：异步路的门席位在这里归还（与 TurnStatDone 同点：整段结束）。
    同步路在 TurnTaskProc finally 归还。两条路恰一次——finally 按
    AsyncTurn 分流，钩子只走异步路（FTurnDone 只在机器终态回调里触发）。
    E-T5：恰一次靠分流条件配平，失衡进 FUnbalanced 计数，C10 尾显式断言。 }
  SharedSchedGate.Leave(scTurn, 1);
  { K79：异步终态响应已在 TurnMachineDoneTramp 里入 OutSink——此处唤醒
    reactor 刷出。TurnTaskProc 帧里的 Wake 只覆盖首段（响应尚未产生），
    终态帧的 wake 只能落在这里；缺失则帧滞留 OutSink、计数终态但客户端
    永收不到（C10 洪泛实测挂死）。旧轮询路 GAcceptPollerValid=False 即
    no-op。 }
  WakeAcceptPoller;
  { F1：完成事件驱动重试等位队列（grok-build 式事件唤醒，无轮询线程）。
    Leave 刚还了一个运行位，重试只占这个位；门仍满（被别线程抢走）即停。 }
  TurnWaitRetry;
end;

procedure TurnTaskProc(AData: Pointer);
var
  Args: PTurnArgs;
  T0: Int64;
begin
  Args := PTurnArgs(AData);
  { E-T5：AsyncTurn 翻转点——RunTurnAsync 内按异步成段翻转，finally 按此
    分流恰一次归还门席位，失衡进 FUnbalanced 计数，C10 尾显式断言。 }
  Args^.AsyncTurn := False;
  T0 := GetTickCount64;   { C7：turn 延迟起点 }
  TurnStatStart;          { C7：running++ }
  try
    Args^.Server.RunTurnAsync(Args^.Msg, Args^.AsyncTurn);
    { C4：异步 turn 出站已入 Sink → 唤醒 reactor 刷出（旧轮询路
      GAcceptPollerValid=False 即 no-op）。 }
    WakeAcceptPoller;
  finally
    { K74：异步路的延迟由机器终态回调记（整段时长），此处**不重复**记——
      否则一轮 turn 被数两次 completed，且延迟只剩首段。}
    if not Args^.AsyncTurn then
    begin
      TurnStatDone(SchedElapsedMs(QWord(T0)));   { C7：running--/completed++/延迟 }
      { C10：同步路的门席位在这里归还。异步路跳过（由 DaemonTurnDone 归还，
        与 TurnStatDone 的分流同条件，恰一次）。
        E-T5：恰一次靠分流条件配平，失衡进 FUnbalanced 计数，C10 尾显式断言。 }
      SharedSchedGate.Leave(scTurn, 1);
      { F10：同步完成唤醒泵刷出站（与 DaemonTurnDone 的 Leave→Wake→Retry
        同序；此前同步响应躺在 Sink 里等下一次无关唤醒，及时读的客户端
        反而超时）。 }
      WakeAcceptPoller;
      { F10：同步完成同样驱动等位重试（此前只接了异步钩子，等位者在同步路
        下等到 30 秒超时才 shed——门有空位却无人认领）。 }
      TurnWaitRetry;
    end;
    { C5 缺陷 A：归还提交时的在飞占位（覆盖排队窗口的那一份） }
    Args^.Server.ReleaseInFlight;
    Dispose(Args);
  end;
end;

{ F1 等位准入实体（落在 TurnTaskProc 之后：PTurnArgs 与任务例程至此已
  声明，forward 在 600 行处。调用方持 TurnWaitMu，SubmitDirect 非阻塞）。
  H-B：先问许可——拒收时 waiter 完好，就地 shed（ShedTurn + 错帧 + 在飞
  归还全在 TurnWaitShedLocked 内配对），不 New 不提交；此前关后提交静默
  丢弃，意图无声消失（无 shed 无计数无帧）。 }
procedure TurnWaitAdmitOrShedLocked(var AWaiter: TTurnWaiter);
var
  AdmitArgs: PTurnArgs;
begin
  if not TurnSubmitAllowed then
  begin
    TurnWaitShedLocked(AWaiter, 'shutdown');
    Exit;
  end;
  New(AdmitArgs);
  AdmitArgs^.Server := AWaiter.Server;
  AdmitArgs^.Msg := AWaiter.Msg;
  AWaiter.Server := nil;
  AWaiter.Sink := nil;
  TurnStatSubmit;
  GPool.SubmitDirect(AdmitArgs, @TurnTaskProc);
end;

{ H-B：快路拒收配对回滚实体（门席位 + 在飞双归还，具名 -32002 与门直拒
  同形，Submitted 不计数；此前关后提交静默丢弃，Args 泄漏 + 在飞/席位
  泄漏。N-T4b：租户先快照再释放——ReleaseInFlight 可能当场 Free 对象
  （在飞归零 + 释放待决），其后一切 AServer 成员读皆为 UAF；故只传值语义
  租户串给 RecordDaemonShedTenant，与 TurnWaitShedLocked 先取 Server 同形）。 }
procedure TurnFastSubmitRefused(AServer: TAgentServer;
  const AMsg: TJsonRpcMessage; var AResponse: TJsonRpcMessage;
  const AReason: string);
var
  LTenant: string;
begin
  LTenant := '';
  if AServer <> nil then
    LTenant := RelayNormalizeTenant(AServer.StatTenant);
  SharedSchedGate.Leave(scTurn, 1);
  AServer.ReleaseInFlight;
  TurnStatShed;
  RecordDaemonShedTenant(kRelayStatsLocalTransport, LTenant, AReason);
  AResponse := MakeTurnShedMessage(AMsg, AReason);
end;

procedure AgentHandlerDaemon(const AMsg: TJsonRpcMessage;
  var AResponse: TJsonRpcMessage; var AHasResponse: Boolean; var AStop: Boolean;
  var ADeferred: Boolean; const AUserData: Pointer);
var
  Server: TAgentServer;
  Args: PTurnArgs;
  GateDec: TSchedDecision;
  GateReason: string;
begin
  ADeferred := False;
  Server := TAgentServer(AUserData);
  { M12 S14: turn/run 异步——提交池任务执行（读循环不阻塞，可收 cancel/state）。
    响应由 RunTurnAsync 入连接出站队列；事件经 FSink 入队。
    ADeferred=True：loop 不兜底 -32601（响应稍后异步回）。
    无池（测试直连）→ 回退同步 Handle（旧语义）。 }
  if (AMsg.Method = 'code888/turn/run') and (GPool <> nil) then
  begin
    { F1：drain 永不阻塞。TryEnter 命中运行位即交；排队则进 daemon 侧
      有界等位队列（交出 worker，Leave 时完成事件驱动重试，无轮询线程）；
      等位队列满 / 门直拒则具名 shed（-32002，data 带 retryable）。
      队非空时新到者直接排队尾（粗 FIFO，不抢等位者前面的运行位）。
      三仓对照见 reference-codebases §3.18（取 grok-build 事件唤醒形）。
      E-T1 门序冻结：会话 FIFO→全局/通道门→TurnWait 有界→池（行为零改）。 }
    GateDec := sdQueue;
    TurnWaitMu.Acquire;
    try
      if TurnWaitDepthLocked > 0 then
        GateReason := 'turn waiters ahead'
      else if SharedSchedGate.TryEnter(scTurn, 1, GateReason) = sdRun then
        GateDec := sdRun;
      if GateDec = sdRun then
      begin
        { 即交：占位已在 TryEnter 内完成 }
      end
      else if TurnWaitDepthLocked >=
        SharedSchedGate.QueuedCap(scTurn) then
      begin
        { M14-L5-⑤ G-G17 分支A：等位满与等位者 shed 同形记租户桶
          （动作体见 DaemonShedWaitersFull，本分支只调同体；
          租户口径以 ('local',tenant) 为准）。 }
        DaemonShedWaitersFull(Server, AMsg, GateReason, AResponse);
        AHasResponse := True;
        Exit;
      end
      else
      begin
        { 等位：在飞 +1 覆盖「已排队未开始」窗口（与 C10 提交窗口同理；
          连接若此刻被摘除，FreeDeferred 因本 +1 不释放，迟到帧进
          DropClosed——有去处、有计数）。drain 在此即返，不占 worker。 }
        Server.RetainInFlight;
        TurnWaitPush(Server, AMsg, Server.OutSink,
          GetTickCount64 + kSchedTurnEnterTimeoutMs);
        AHasResponse := False;
        ADeferred := True;
        Exit;
      end;
    finally
      TurnWaitMu.Release;
    end;
    New(Args);
    Args^.Server := Server;
    Args^.Msg := AMsg;
    { C5 缺陷 A：在飞 +1 覆盖「已提交未开始」窗口（连接若此刻被摘除，
      FreeDeferred 因本 +1 不释放，turn 任务安全起跑；任务结束 -1）。
      RunTurnAsync 内部另有一次 retain/release 覆盖执行窗口，双计数安全。 }
    Server.RetainInFlight;
    { H-B：先问许可再数 Submitted——拒收即配对回滚（席位 + 在飞双归还，
      堆 Args 释放，具名 -32002；Submitted 只数真提交的，此前关后提交
      静默丢弃，Args 泄漏 + 在飞/席位泄漏）。调用方无锁，许可读走
      StatsMu（与快照同序，无新锁序）。 }
    if not TurnSubmitAllowed then
    begin
      TurnFastSubmitRefused(Server, AMsg, AResponse, 'server shutting down');
      Dispose(Args);
      AHasResponse := True;
      Exit;
    end;
    TurnStatSubmit;   { C7：turn 提交埋点（queue_depth 起点） }
    GPool.SubmitDirect(Args, @TurnTaskProc);
    AHasResponse := False;
    ADeferred := True;
    Exit;
  end;
  Server.Handle(AMsg, AResponse, AHasResponse, AStop);
  { M12 后置刀: control/shutdown → 置关停事件（Accept 轮询退出；响应帧已由
    Handle 生成，AStop 让本连接读循环退出）。
    C2：同步唤醒 poller（Accept 循环阻塞于 poller_wait 即时返回；
    GStopEvent 为 nil（无 daemon 直调）时只唤醒 poller，不崩）。 }
  if (AMsg.Method = 'code888/control/shutdown') and (not ADeferred) then
  begin
    { C9 修复：投递给**本连接所属 daemon** 的停机事件（装配时写入），
      进程级 GStopEvent 只作回退。原先只认全局时，多段 daemon 生命周期
      下全局会被后启动者覆盖 / 被前一段收尾清空 → shutdown 回了响应却
      停不下 accept 循环（实测 64 并发连接下 accept 循环永不自收）。 }
    if (Server <> nil) and (Server.StopEvent <> nil) then
      Server.StopEvent.SetEvent
    else if GStopEvent <> nil then
      GStopEvent.SetEvent;
    WakeAcceptPoller;
  end;
end;

procedure ServeAgentConnection(const AConn: ITcpStream; const AHome: string;
  const AGates: TSessionGateTable; const AAuthToken: string; const ACfg: TConfig;
  const AToolsEnabled: Boolean; const AApprovals: TApprovalRegistry;
  const ABreakpoints: TBreakpointTable;
  const AEventHub: TEventHub;
  const ASessions: IServerSessionRegistry);
var
  Server: TAgentServer;
  Sink: IConnSink;
  W: PWriterCtx;
  Done: IEvent;
begin
  GConn := AConn;
  GCurSink := nil;
  { M12 S14: daemon（GPool 已建）→ 读写分离（出站队列 + writer 线程 + 异步 turn）；
    否则（测试直连 / 无池）→ 同步直写（旧语义）。 }
  if GPool <> nil then
  begin
    { H2：默认容量走单源（与 reactor 装配路同值）。 }
    Sink := TConnSink.Create(NewOutSinkCap, True, True);
    GCurSink := Sink;
    Done := Event;
    New(W);
    W^.Sink := Sink;
    W^.Conn := AConn;
    W^.Done := Done;
    GPool.SubmitDirect(W, @WriterThread);
  end;
  Server := TAgentServer.Create(AHome, @ConnWrite, AGates, Sink, AAuthToken, ACfg,
    AApprovals, ABreakpoints, ASessions);
  if GDaemonBg <> nil then
    Server.SetBgRegistry(GDaemonBg);
  if GDaemonLocalTransport then
    Server.MarkLocalTransport;
  { P2-161 W4：进程级事件环（本 daemon 段共享；nil = 事件流仅快照）。 }
  Server.SetEventHub(AEventHub);
  { MC5 A 刀：writer 路连接 server 共享 daemon 域 hub。 }
  Server.SetNotifyHub(GDaemonNotifyHub);
  { M14-L5-⑤：连接统计租户随 daemon 段（空即本地聚合键，行为不变）。 }
  Server.SetStatTenant(GDaemonStatTenant);
  { R-A5：--provider <name> 名字注入（空 = 退回 fake，旧行为零变）。 }
  Server.SetProviderName(GDaemonProviderName);
  if AToolsEnabled then
    Server.SetToolsEnabled(True);   { M12 S5: cli --tools 开工具面（刀 13） }
  try
    try
      RunJsonRpcLoop(MakeJsonRpcIo(@ConnRead, @ConnWrite), @AgentHandlerDaemon, Server);
    except
      on E: ENetworkError do
        { 对端断开（FIN/RST）= 连接正常结束，非协议错误 }
        ;
      on E: Exception do
      begin
        { K6.6 崩溃转储（版本化落盘 <home>/crashes，不进会话目录；
          落盘失败静默——stderr 行保留，行为不变） }
        CrashDumpWrite(AHome, 'serve-' + IntToStr(GetTickCount64),
          CrashDumpText(E.ClassName, E.Message,
            IntToStr(GetTickCount64)));
        WriteLn(StdErr, 'serve crashed: ' + E.ClassName + ': ' + E.Message);
      end;
    end;
  finally
    try
      Server.Free;
    except
      on E: ENetworkError do
        { 对端已断：session_end 写不出去，忽略 }
        ;
    end;
    if Sink <> nil then
      CloseConnWriter(Sink, AConn, Done);   { B11：有界排空 + 强制关闭 }
    GConn := nil;
    GCurSink := nil;
  end;
end;

type
  TConnArgs = record
    Conn: ITcpStream;
    Home: string;
    Gates: TSessionGateTable;
    { S2：跨连接审批仲裁表（与 Gates 同生命周期，daemon 段共享；nil=各 server 自持）。 }
    Approvals: TApprovalRegistry;
    { P3-bpui2：跨连接断点表（含在飞命中 pending；与 Gates 同生命周期，
      daemon 段共享；nil=各 server 自持）。 }
    Breakpoints: TBreakpointTable;
    Token: string;
    Cfg: TConfig;
    ToolsEnabled: Boolean;
    HttpRouter: ICode888HttpHandler;
    { P2-161 W4：本 daemon 段共享事件环（可选；nil = 事件流仅快照）。 }
    EventHub: TEventHub;
    Sessions: IServerSessionRegistry;
  end;
  PTConnArgs = ^TConnArgs;

{ M14: H1 会话是阻塞驱动，转交前把连接切回阻塞（best-effort；失败即走 LSP 原路，不抛错）。 }
procedure ConnSetBlocking(const AConn: ITcpStream; const ABlocking: Boolean);
var
  LRt: ITcpStreamRuntime;
begin
  LRt := nil;
  try
    AConn.QueryInterface(ITcpStreamRuntime, LRt);
  except
    Exit;
  end;
  if LRt = nil then
    Exit;
  try
    LRt.SetBlocking(ABlocking);
  except
    on E: TObject do
      ;
  end;
end;

procedure ServeConnDirect(AData: Pointer);
var
  LArgs: PTConnArgs;
  LRouter: ICode888HttpHandler;
  LTls: ITcpStream;
  LSniff: string;
begin
  LArgs := PTConnArgs(AData);
  try
    { 远程面 R03：启用 TLS 时先握手，之后的分流与帧处理全部在明文视图上进行，
      与未启用时逐字节同路径。握手失败即关闭连接——不回退明文（否则远程面
      会静默降级）。 }
    if GDaemonTlsContext <> nil then
    begin
      LTls := WrapTlsServer(LArgs^.Conn, GDaemonTlsContext);
      if LTls = nil then
        Exit;
      LArgs^.Conn := LTls;
    end;
    { M14: 同端口 sniff——HTTP 走 server.http 桥接同连接服务（复用连接线程，
      无新线程）；余下走 LSP 帧。 }
    if (LArgs^.HttpRouter <> nil) and ConnSniffHttp(LArgs^.Conn, LSniff) then
    begin
      LRouter := LArgs^.HttpRouter;
      LArgs^.HttpRouter := nil;
      ConnSetBlocking(LArgs^.Conn, True);
      try
        ServeHttpConn(LArgs^.Conn, LRouter, ServerHttpOptions, LSniff);
      finally
        LRouter := nil;
      end;
      Exit;
    end;
    ServeAgentConnection(LArgs^.Conn, LArgs^.Home,
      LArgs^.Gates, LArgs^.Token, LArgs^.Cfg,
      LArgs^.ToolsEnabled, LArgs^.Approvals, LArgs^.Breakpoints,
      LArgs^.EventHub, LArgs^.Sessions);
  finally
    Dispose(LArgs);
  end;
end;

{ 每连接任务提交（M12 S12/C1：Accept 循环与 poller 回调共用单源）。
  Args 堆分配（SubmitDirect 要求 AData 存活到任务完成，栈地址会被循环覆盖）。
  所有连接共享同一 Gates（M12 S13 同 session 串行）。 }
procedure SubmitAcceptedConn(const Pool: IThreadPool;
  const Gates: TSessionGateTable; const AConn: ITcpStream; const AHome: string;
  const AAuthToken: string; const ACfg: TConfig; const AToolsEnabled: Boolean;
  const AHttpRouter: ICode888HttpHandler = nil;
  const AApprovals: TApprovalRegistry = nil;
  const ABreakpoints: TBreakpointTable = nil;
  const AEventHub: TEventHub = nil;
  const ASessions: IServerSessionRegistry = nil);
var
  Args: PTConnArgs;
begin
  New(Args);
  Args^.Conn := AConn;
  Args^.Home := AHome;
  Args^.Gates := Gates;
  Args^.Token := AAuthToken;
  Args^.Cfg := ACfg;
  Args^.ToolsEnabled := AToolsEnabled;
  Args^.HttpRouter := AHttpRouter;
  Args^.Approvals := AApprovals;
  Args^.Breakpoints := ABreakpoints;
  Args^.EventHub := AEventHub;
  Args^.Sessions := ASessions;
  Pool.SubmitDirect(Args, @ServeConnDirect);
end;

{ C3：在途 slot（MaxConns 生命周期持有；接口持有防悬垂；server 释放后
  在飞连接仍可安全 Leave）。Slot 与 Args 同进同出（ServeConnSlotDirect
  收尾先服务后归还再释放）。 }
type
  PConnSlotArgs = ^TConnSlotArgs;
  TConnSlotArgs = record
    Args: PTConnArgs;
    Gate: ITcpServerConnGate;
  end;

procedure ServeConnSlotDirect(AData: Pointer);
var
  Slot: PConnSlotArgs;
  LRouter: ICode888HttpHandler;
  LSniff: string;
begin
  Slot := PConnSlotArgs(AData);
  try
    if (Slot^.Args^.HttpRouter <> nil) and ConnSniffHttp(Slot^.Args^.Conn, LSniff) then
    begin
      LRouter := Slot^.Args^.HttpRouter;
      Slot^.Args^.HttpRouter := nil;
      ConnSetBlocking(Slot^.Args^.Conn, True);
      try
        ServeHttpConn(Slot^.Args^.Conn, LRouter, ServerHttpOptions, LSniff);
      finally
        LRouter := nil;
      end;
    end
    else
      ServeAgentConnection(Slot^.Args^.Conn, Slot^.Args^.Home,
        Slot^.Args^.Gates, Slot^.Args^.Token, Slot^.Args^.Cfg,
        Slot^.Args^.ToolsEnabled, Slot^.Args^.Approvals,
        Slot^.Args^.Breakpoints, Slot^.Args^.EventHub, Slot^.Args^.Sessions);
  finally
    Dispose(Slot^.Args);
    try
      Slot^.Gate.Leave;
    finally
      Dispose(Slot);
    end;
  end;
end;

{ C3：accept 判决提交单源（poller 批量循环与旧轮询单路共用）。
  顺序（单 accept 线程串行）：ConnGate.TryEnter（MaxConns>0 才建 gate 进；
  0=不限直通）→ SchedGate.TryEnter(scMeta, 1)（瞬时准入；提交后即 Leave，
  只占提交瞬间；queue/reject 统一按 shed 处理）→ 提交。
  任一步失败 → 关闭连接 + 归还已占位 + 计数；accept 线程永不阻塞
  （只用 TryEnter，不用 Enter）。Result=True=已提交；False=已 shed 关闭。 }
{ R225: UDS peer UID must equal this process euid (SO_PEERCRED). The default
  0700/0600 already blocks a foreign UID; this guards the case where the socket
  permissions were loosened (or a proxy forwards) and the token alone would be
  enough. On TCP getsockopt returns no ucred, so TryUdsPeerCred=False passes.
  Single rejection point shared by the pool and reactor accept paths. }
function RejectForeignPeer(const AConn: ITcpStream;
  const ARt: ITcpStreamRuntime): Boolean;
var
  Cred: TUdsPeerCred;
begin
  Result := False;
  if (ARt = nil) or (not TryUdsPeerCred(ARt.NativeSocketHandle, Cred)) then
    Exit;
  if UdsPeerIsSelf(Cred) then
    Exit;
  WriteLn(StdErr, 'code888 daemon: peer rejected: uid=', IntToStr(Cred.Uid),
    ' expected=', IntToStr(UdsCurrentUid), ' pid=', IntToStr(Cred.Pid),
    ' (SO_PEERCRED)');
  try
    AConn.Close;
  except
    on E: TObject do
      ;
  end;
  Result := True;
end;

function TrySubmitAcceptedConn(const Pool: IThreadPool;
  const Gates: TSessionGateTable; const AConn: ITcpStream; const AHome: string;
  const AAuthToken: string; const ACfg: TConfig; const AToolsEnabled: Boolean;
  const ConnGate: ITcpServerConnGate; const SchedGate: TSchedGate;
  const AHttpRouter: ICode888HttpHandler = nil;
  const AApprovals: TApprovalRegistry = nil;
  const ABreakpoints: TBreakpointTable = nil;
  const AEventHub: TEventHub = nil;
  const ASessions: IServerSessionRegistry = nil): Boolean;
var
  Args: PTConnArgs;
  Slot: PConnSlotArgs;
  Reason: string;
  D: TSchedDecision;
  Rt: ITcpStreamRuntime;
begin
  Result := False;
  if AConn.QueryInterface(ITcpStreamRuntime, Rt) = 0 then
    if RejectForeignPeer(AConn, Rt) then
      Exit(False);
  if (ConnGate <> nil) and (not ConnGate.TryEnter) then
  begin
    StatsMu.Acquire;
    try
      Inc(GShedConns);
    finally
      StatsMu.Release;
    end;
    try
      AConn.Close;
    except
      on E: TObject do
        ;
    end;
    Exit(False);
  end;
  Reason := '';
  D := SchedGate.TryEnter(scMeta, 1, Reason);
  if D <> sdRun then
  begin
    if ConnGate <> nil then
      ConnGate.Leave;
    StatsMu.Acquire;
    try
      Inc(GShedSched);
    finally
      StatsMu.Release;
    end;
    try
      AConn.Close;
    except
      on E: TObject do
        ;
    end;
    Exit(False);
  end;
  try
    SchedGate.Leave(scMeta, 1);
  except
    on E: TObject do
      ;
  end;
  StatsMu.Acquire;
  try
    Inc(GAccepted);
  finally
    StatsMu.Release;
  end;
  if ConnGate <> nil then
  begin
    { 在途持有：slot 与 args 同生命周期，经 ServeConnSlotDirect 收尾归还 }
    New(Args);
    Args^.Conn := AConn;
    Args^.Home := AHome;
    Args^.Gates := Gates;
    Args^.Token := AAuthToken;
    Args^.Cfg := ACfg;
    Args^.ToolsEnabled := AToolsEnabled;
    Args^.HttpRouter := AHttpRouter;
    Args^.Approvals := AApprovals;
    Args^.Breakpoints := ABreakpoints;
    Args^.EventHub := AEventHub;
    Args^.Sessions := ASessions;
    New(Slot);
    Slot^.Args := Args;
    Slot^.Gate := ConnGate;
    Pool.SubmitDirect(Slot, @ServeConnSlotDirect);
  end
  else
    SubmitAcceptedConn(Pool, Gates, AConn, AHome, AAuthToken, ACfg,
      AToolsEnabled, AHttpRouter, AApprovals, ABreakpoints, AEventHub, ASessions);
  Result := True;
end;

{ C4：reactor 每连接上下文（poller UserData；单 reactor 线程独占，无锁）。
  Buf/Pos=帧缓冲（TryReadFrame 增量成帧）；Stream=连接引用（摘除时关闭）；
  Rt=非阻塞读写接口；Fd=native 句柄（摘除用）；Server/Sink=协议分发上下文
  （Sink=帧/turn 任务线程→reactor 的出站 handoff，由 reactor 泵刷出，
  连接零常驻线程）；Pending=写余量（写不下暂存）；WatchWritable=已挂可写
  兴趣（刷空即撤）；SlotGate=在途门（收尾 Leave；nil=不限）；
  Drain=每连接帧分发出站对象（reactor 与 drain 任务共享，引用计数）。 }
type
  PReactorDrain = ^TReactorDrain;

{ C5 缺陷 B：每连接帧分发出站对象（引用计数）。reactor 成帧入 Inbox 并在
  空闲→活动跃迁时提交唯一 drain 任务；drain 任务 FIFO 出队逐帧协议分发
  （出队顺序=到达顺序 → turn/cancel 语义有序），跨连接并发。
  Server 生命周期与本对象解耦：drain 任务整段 RetainInFlight，reactor 摘除
  只 FreeDeferred（绝不阻塞 reactor）。
  Refs=reactor(1) + 每个在飞 drain 任务(1)；归零时释放接口引用。
  Active=已有 drain 任务在跑（跃迁判据）；Detached=reactor 已摘除
  （drain 见到即停并退出）。Mu 守护 Refs/Active/Detached。 }
  TReactorDrain = record
    Refs: Integer;
    Inbox: IConnSink;      { 有界入站 FIFO（有界=背压；满→shed，grok inbox 64 同值） }
    OutSink: IConnSink;    { 出站 handoff（reactor 泵刷） }
    Conn: ITcpStream;      { 直写连接引用（drain 任务持有，reactor 摘除时已关） }
    Server: TAgentServer;  { 协议分发实例（生命周期经 Retain/FreeDeferred） }
    Mu: INativeMutex;
    Active: Boolean;
    Detached: Boolean;
  end;

type
  PReactorConn = ^TReactorConn;
  TReactorConn = record
    Fd: PtrUInt;
    Stream: ITcpStream;
    Rt: ITcpStreamRuntime;
    Buf: string;
    Pos: Integer;
    Home: string;
    Gates: TSessionGateTable;
    { S2：跨连接审批仲裁表（与 Gates 同生命周期；nil=各 server 自持）。 }
    Approvals: TApprovalRegistry;
    { P3-bpui2：跨连接断点表（含在飞命中；与 Gates 同生命周期；
      nil=各 server 自持）。 }
    Breakpoints: TBreakpointTable;
    Token: string;
    Cfg: TConfig;
    ToolsEnabled: Boolean;
    HttpRouter: ICode888HttpHandler;
    Server: TAgentServer;
    Sink: IConnSink;
    Pending: string;
    WatchWritable: Boolean;
    { F10：上轮泵零送达标记（慢端判定：本轮同样零送达且出站仍满即断开。
      单调布尔，reactor 单线程独占，无锁）。 }
    PumpIdle: Boolean;
    { LR-23：最后活动毫秒（读/写任一真实字节推进）；reactor sweep 据此
      回收长期无活动的连接。reactor 单线程独占，无锁。 }
    LastSeenMs: QWord;
    SlotGate: ITcpServerConnGate;
    Drain: PReactorDrain;
  end;

const
  { C5：每连接入站 FIFO 深度（锚 grok SESSION_INBOX_BUFFER=64）。满→shed
    该连接（关连接+计数），防单连接慢消费无限堆积帧。 }
  REACTOR_INBOX_CAP = 64;
  { BUF：读前缀压实阈值（已消费字节超此数即把余量前移；浪费有界 4KB，
    拷贝均摊 O(1)/消费字节——余量恒为未成帧残片，典型 < 8KB）。 }
  REACTOR_BUF_COMPACT_AT = 4096;

{ C4：在挂表（reactor 单线程独占；关停时摘除全部在挂 ctx）。
  在飞帧任务持有 Server 引用（TAgentServer.Destroy 等 FInFlight 归零），
  故关停摘除只管连接面（刷出站 + poller_remove + Server.Free +
  Leave + 关连接），帧任务由 GPool 有界 join（ShutdownTimeout，见 PoolShutdownBounded）等结束。 }
var
  GReactorConns: array of PReactorConn;

{ C4 前向声明（Attach/OnReadable 在 RunAcceptPollerLoop 之后定义，
  循环体内调用；Track/Untrack 为在挂表，关停摘除用）。 }
function ReactorAttachConn(var APoller: TPlatformPoller;
  const Pool: IThreadPool; const Gates: TSessionGateTable;
  const AApprovals: TApprovalRegistry;
  const AConn: ITcpStream; const ARt: ITcpStreamRuntime; const AFd: PtrUInt;
  const AHome: string; const AAuthToken: string; const ACfg: TConfig;
  const AToolsEnabled: Boolean; const ConnGate: ITcpServerConnGate;
  const SchedGate: TSchedGate; const AStopEv: IEvent = nil;
  const AHttpRouter: ICode888HttpHandler = nil;
  const ABreakpoints: TBreakpointTable = nil;
  const AEventHub: TEventHub = nil;
  const ASessions: IServerSessionRegistry = nil): Boolean; forward;
procedure ReactorOnReadable(var APoller: TPlatformPoller;
  const Ctx: PReactorConn; const Pool: IThreadPool;
  const StopEv: IEvent); forward;
procedure ReactorTrackConn(const Ctx: PReactorConn); forward;
procedure ReactorUntrackConn(const Ctx: PReactorConn); forward;
procedure ReactorDetachAll(var APoller: TPlatformPoller); forward;
procedure ReactorDetachConn(var APoller: TPlatformPoller;
  const Ctx: PReactorConn); forward;
procedure ReactorDetachToHttp(var APoller: TPlatformPoller;
  const Ctx: PReactorConn; const Pool: IThreadPool); forward;
procedure ReactorPumpConn(var APoller: TPlatformPoller;
  const Ctx: PReactorConn; const ATouchPoller: Boolean); forward;
procedure ReactorSweepAll(var APoller: TPlatformPoller); forward;
{ MC3 合批兜底：poller 200ms 有界等待切片超时（无事件）时，逐个在挂连接
  刷攒下的活动推送。只在「出站已空 或 超窗」时真刷（见
  TAgentServer.FlushActivityPushes）；快路不攒批，故常态是 O(连接数) 空转读。 }
procedure ReactorFlushActivityPending; forward;
{ C5：B 帧保序 + C 泄漏。drain 任务（FIFO 出队逐帧分发）与引用计数。
  仅 DrainNew/DrainRefAdd/DrainRefRelease 需前向（Attach/Detach 先用）；
  ReactorDrainProc/ReactorRunFrame 定义在 OnReadable 之前，不前向（避免
  FPC 对 forward 过程取地址的 nested 限制）。 }
function DrainNew(const AOutSink: IConnSink; const AConn: ITcpStream;
  const AServer: TAgentServer): PReactorDrain; forward;
procedure DrainRefRelease(const D: PReactorDrain); forward;

{ C2：poller 唤醒标记（listener 条目 UserData=nil；wake 条目=本标记，
  与 core readiness WAKE_USERDATA 同形）。 }
const
  ACCEPT_WAKE_MARKER = Pointer(PtrUInt(1));
  { C2：单轮 accept 上限（连接风暴保护；core readiness 取 512，
    本机每连接成本高——任务 + writer + server，取 64；
    level-triggered 未清空 backlog 立即再触发，吞吐不减）。 }
  ACCEPT_BATCH_MAX = 64;
  { C9 修复：accept 循环单次等待切片（ms）。有界等待保证关停活性不依赖跨
    线程唤醒送达——见 RunAcceptPollerLoop 内注释。 }
  ACCEPT_WAIT_SLICE_MS = 200;

{ LR-28：把进程信号（SIGTERM/SIGINT/SIGHUP）消费为现有 StopEv 阶段机。
  handler 只写一个 Int32（异步信号安全）；本过程在 Accept 循环节拍内运行，
  可安全调 Event/WriteLn。SIGHUP 在 0.2.0 明确需重启（LR-44 允许形态）。 }
procedure PumpLifecycleSignals(const AStopEv: IEvent);
begin
  if AStopEv = nil then
    Exit;
  if DaemonStopRequested then
    AStopEv.SetEvent;
  if DaemonReloadRequested then
  begin
    DaemonReloadClear;
    WriteLn(StdErr, 'code888 daemon: SIGHUP received; configuration reload ' +
      'requires a restart (0.2.0)');
  end;
end;

{ LR-23：reactor 空闲连接回收窗（0=关；默认 1800s）。env 坏值/负值回落
  缺省，不静默关闭。 }
const
  kReactorIdleTimeoutDefaultS = 1800;

function ReactorIdleTimeoutMs: QWord;
var
  S: string;
  V: Int64;
begin
  S := GetEnv('CODE888_SERVER_IDLE_TIMEOUT_S');
  if (S = '') or (not TryStrToInt64(S, V)) or (V < 0) then
    V := kReactorIdleTimeoutDefaultS;
  Result := QWord(V) * 1000;
end;

{ C2：poller 就绪 Accept 循环本体。True=已跑完整循环；
  False=poller 不可用（无原生句柄/建 poller 失败）→ 调用方回退旧轮询。
  无连接时阻塞于 poller_wait（零空转）；shutdown 经 WakeAcceptPoller
  即时唤醒（eventfd 水平语义不丢唤醒）；就绪后批量 TryAccept。
  C4：useReactor=单 poller 多 fd（listener nil + 每连接 ctx；连接可读
  TryRead→成帧→交池，reactor 永不跑 turn；写侧归 reactor 出站泵，
  帧/turn 任务只 Enqueue，连接零常驻线程）。 }
function RunAcceptPollerLoop(const Lr: ITcpListenerRuntime;
  const ASockRt: ITcpSocketRuntime; const AHome: string;
  const AAuthToken: string; const ACfg: TConfig; const AToolsEnabled: Boolean;
  const Pool: IThreadPool; const Gates: TSessionGateTable;
  const AApprovals: TApprovalRegistry;
  const StopEv: IEvent; const ConnGate: ITcpServerConnGate;
  const SchedGate: TSchedGate;
  const AHttpRouter: ICode888HttpHandler = nil;
  const ABreakpoints: TBreakpointTable = nil;
  const AEventHub: TEventHub = nil;
  const ASessions: IServerSessionRegistry = nil): Boolean;
var
  Poller: TPlatformPoller;
  Entries: array[0..63] of TPlatformPollEntry;
  Count, LErr, I, Batch: Int32;
  LNeedSweep: Boolean;
  LIdleTick: Integer;
  Conn: ITcpStream;
  Rt: ITcpStreamRuntime;
  Fd: PtrUInt;
begin
  Result := False;
  if platform_poller_create(Poller) <> 0 then
    Exit(False);
  try
    if platform_poller_enable_wake(Poller, ACCEPT_WAKE_MARKER) <> 0 then
      Exit(False);
    if platform_poller_add(Poller, ASockRt.NativeSocketHandle,
      [peReadable], nil) <> 0 then
      Exit(False);
    GAcceptPoller := Poller;
    GAcceptPollerValid := True;
    GReactorPollerOpen := True;
    { C11：LNeedSweep 显式初值。FPC 局部 Boolean 不清零，首轮 Count=0 即读
      栈垃圾——误 True 则空扫一次（无害但噪音），误 False 则漏扫（出站滞留
      到下一次 wake）。循环顶置 False，语义与清零点一致。 }
    LNeedSweep := False;
    LIdleTick := 0;
    try
      while not StopEv.IsSet do
      begin
        { LR-28：信号 → StopEv；置位后立即退出，不再等满一个切片。 }
        PumpLifecycleSignals(StopEv);
        if StopEv.IsSet then
          Break;
        { C9 修复：等待**有界**（ACCEPT_WAIT_SLICE_MS），循环顶每轮重判
          StopEv。关停活性因此不再依赖跨线程唤醒一定送达：实测在 64 并发
          连接下，shutdown 已 SetEvent、eventfd 也确实在 epoll 兴趣表里，
          `epoll_wait(-1)` 仍不返回（gdb 直接对该 poller 补一次 wake 即刻
          恢复），导致 accept 循环永不收束、局部 `IThreadPool` 的无超时
          join 把整个门测套件挂死。有界等待把「活性」从「唤醒送达」上
          解耦：最多一个切片即可自行观察到停机标志。
          代价：空闲时每 ACCEPT_WAIT_SLICE_MS 醒一次做一次标志读（零系统
          调用成本、不空转、不占 CPU），200ms 切片对关停延迟不可感知。 }
        LErr := platform_poller_wait(Poller, @Entries[0],
          Length(Entries), ACCEPT_WAIT_SLICE_MS, Count);
        if LErr = 4 then
          Continue;   { ESysEINTR：信号中断常态，重试本轮（与 core 同款） }
        if LErr <> 0 then
        begin
          if StopEv.IsSet then
            Break;
          raise ENetworkError.Create('accept poller wait failed (' +
            IntToStr(LErr) + ')');
        end;
        for I := 0 to Count - 1 do
        begin
          if Entries[I].UserData = ACCEPT_WAKE_MARKER then
          begin
            platform_poller_drain_wake(Poller);
            { C4：帧/turn 完成唤醒 → 扫全部在挂出站（关停中也先刷，
              shutdown 响应不丢；扫完回循环顶重判 StopEv）。

              **C9 修复**：扫出站**不得**在本轮 Entries 扫描中途做。扫出会
              摘除对端已断的连接（ReactorPumpConn 硬错/对端关闭 → 
              ReactorDetachConn → Dispose(ctx)），而同一批 Entries 里排在
              后面的条目仍持有那个 ctx 指针 → 后续按悬垂指针读/摘 =
              use-after-free。实测在 64 并发连接下崩在
              `platform_poller_wake`（EAccessViolation），循环最终以
              异常路径退出且 `StopEv.IsSet=False`、64 条连接全部未摘除，
              关停响应也发不出去。改为：扫描中只置标记，扫完整批再统一
              sweep——此时本批已无未处理的 ctx 引用。 }
            LNeedSweep := True;
            Continue;
          end;
          if Entries[I].UserData = nil then
          begin
            { listener 就绪：批量取连接（单轮有界，防风暴独占；C3 双门判决）。
              C4：useReactor 时已接连接进 reactor（Attach 内双门 + 挂接），
              失败回退每连接任务；回退路（无 poller）保持旧语义。 }
            Batch := 0;
            while Batch < ACCEPT_BATCH_MAX do
            begin
              Conn := nil;
              if Lr.TryAccept(Conn) <> tarAccepted then
                Break;
              { C4：已接连接切非阻塞 + 取 runtime（失败即回退每连接任务路，
                不挡 accept）；挂接 poller 失败同理回退。 }
              Rt := nil;
              Fd := 0;
              Conn.QueryInterface(ITcpStreamRuntime, Rt);
              if Rt <> nil then
              begin
                try
                  Rt.SetBlocking(False);
                  Fd := Rt.NativeSocketHandle;
                except
                  on E: TObject do
                  begin
                    Rt := nil;
                    Fd := 0;
                  end;
                end;
              end;
              if (Rt = nil) or (Fd = 0) then
                TrySubmitAcceptedConn(Pool, Gates, Conn, AHome, AAuthToken,
                  ACfg, AToolsEnabled, ConnGate, SchedGate, AHttpRouter,
                  AApprovals, ABreakpoints, AEventHub, ASessions)
              else if not ReactorAttachConn(Poller, Pool, Gates, AApprovals,
                Conn, Rt, Fd,
                AHome, AAuthToken, ACfg, AToolsEnabled, ConnGate,
                SchedGate, StopEv, AHttpRouter, ABreakpoints, AEventHub,
                ASessions) then
                TrySubmitAcceptedConn(Pool, Gates, Conn, AHome, AAuthToken,
                  ACfg, AToolsEnabled, ConnGate, SchedGate, AHttpRouter,
                  AApprovals, ABreakpoints, AEventHub, ASessions);
              Inc(Batch);
            end;
          end
          else if Entries[I].IsReadable then
            { C4：连接可读 → TryRead→成帧→交池（reactor 永不跑 turn）。
              F4：读侧 hunger 修正——对端 FIN 与未读数据同批到达时 epoll
              同时置 EPOLLIN+HUP/RDHUP；只看 IsReadable 会把“有数据 + 对端
              已关”误判进 err/hup 摘除分支，未读帧直接丢（fire-and-close 的
              关停帧实测丢失，关停 join 永久挂起）。HUP 只说明“不会再有新
              数据”，不说明“已无数据可读”：可读优先，读空/EOF 再由读路内
              的 tsiorClosed 摘除（同路同语义）。 }
            ReactorOnReadable(Poller, PReactorConn(Entries[I].UserData),
              Pool, StopEv)
          else if Entries[I].IsWritable then
            { C4：写就绪 → 刷该连接出站（余量/队列；刷空撤可写兴趣） }
            ReactorPumpConn(Poller, PReactorConn(Entries[I].UserData), True)
          else
            { C4：非可读事件（err/hup）→ 摘除（level-triggered 下 erro 跟随，
              不摘除即空转；摘除语义与 EOF/错同路）。 }
            ReactorDetachConn(Poller, PReactorConn(Entries[I].UserData));
        end;
        { C9 修复：本批 Entries 已全部处理完（每连接的 ctx 要么已被自己
          的分支摘除，要么仍存活且已在挂表中），此时再统一扫出站是安全的
          ——不会与本批残留的 ctx 引用交叉。 }
        if Count = 0 then
        begin
          { MC3：本切片无事件（200ms 有界等待超时）→ 刷攒批兜底。 }
          ReactorFlushActivityPending;
          { MC5 B 刀：同一空闲切片驱一次通知重试泵（无待重试即零开销）。 }
          NotifyTickFromReactor;
          { LR-23：空闲切片每 ~1s 扫一次，保证 idle 回收不依赖新流量事件。 }
          Inc(LIdleTick);
          if LIdleTick >= 5 then
          begin
            LIdleTick := 0;
            LNeedSweep := True;
          end;
        end;
        if LNeedSweep then
        begin
          LNeedSweep := False;
          ReactorSweepAll(Poller);
        end;
      end;
    finally
      GAcceptPollerValid := False;
    end;
    Result := True;
  finally
    GReactorPollerOpen := False;
    platform_poller_close(Poller);
  end;
end;

{ 旧轮询 Accept 循环（回退路径：无原生句柄/poller 不可用时原语义）。
  非阻塞 TryAccept + 50ms 事件节拍；shutdown 置位经 StopEv 即时唤醒。
  C3 双门判决与 poller 路同单源。
  C4：回退路径保持每连接任务（阻塞 ConnRead 旧语义），不进 reactor。 }
procedure RunAcceptPollLoop(const Lr: ITcpListenerRuntime; const AHome: string;
  const AAuthToken: string; const ACfg: TConfig; const AToolsEnabled: Boolean;
  const Pool: IThreadPool; const Gates: TSessionGateTable;
  const AApprovals: TApprovalRegistry;
  const StopEv: IEvent; const ConnGate: ITcpServerConnGate;
  const SchedGate: TSchedGate; const AHttpRouter: ICode888HttpHandler = nil;
  const ABreakpoints: TBreakpointTable = nil;
  const AEventHub: TEventHub = nil;
  const ASessions: IServerSessionRegistry = nil);
var
  Conn: ITcpStream;
begin
  while not StopEv.IsSet do
  begin
    PumpLifecycleSignals(StopEv);
    if StopEv.IsSet then
      Break;
    Conn := nil;
    if (Lr <> nil) and (Lr.TryAccept(Conn) = tarAccepted) then
      TrySubmitAcceptedConn(Pool, Gates, Conn, AHome, AAuthToken, ACfg,
        AToolsEnabled, ConnGate, SchedGate, AHttpRouter, AApprovals,
        ABreakpoints, AEventHub, ASessions)
    else
    begin
      { 无连接：等到 50ms 节拍或 shutdown 置位（立即返回）}
      if StopEv.WaitTimeout(POLL_INTERVAL_NS) then
        Break;
      { MC5 B 刀：回退路同点驱通知重试泵（与 poller 路零漂移）。 }
      NotifyTickFromReactor;
    end;
  end;
end;

{ Accept 主循环（TCP/UDS 共用）。
  C2：poller 就绪驱动（无连接时阻塞零空转；shutdown 即时唤醒；
  就绪后批量取连接，上限 64/轮；poller 不可用时回退旧 50ms 轮询）。
  C3：accept 双门（ConnGate 在途 + SchedGate scMeta 瞬时，TrySubmit 单源；
  默认全直通，行为不变）。
  C4：poller 路下每连接进 reactor（单 poller 多 fd；连接可读成帧交池，
  空闲连接零 worker 占用）；回退路保持每连接任务旧语义。
  停止时 GPool 有界 join（ShutdownTimeout）等存量连接（含 writer）结束，进程可干净退出。
  C1：池上限经 GConnMaxWorkers 固定（默认 0 自适应）；线程按需启动，
  空闲容量不预创建 futex 睡眠线程（core 池语义）。 }
procedure ServeAcceptLoop(const AListener: ITcpListener; const AHome: string;
  const AAuthToken: string; const ACfg: TConfig;
  const AToolsEnabled: Boolean);
var
  Pool: IThreadPool;
  Gates: TSessionGateTable;
  { S2：跨连接审批仲裁表（与 Gates 同生命周期：段入口建，收尾与门表同释；
    本段全部连接共用，先到为准跨连接生效）。 }
  Approvals: TApprovalRegistry;
  { P3-bpui2：跨连接断点表（含在飞命中 pending；与 Gates 同生命周期，
    本段全部连接共用；收尾与门表同释）。 }
  Breakpoints: TBreakpointTable;
  { P2-161 W4：进程级会话事件环（与 Gates 同生命周期：段入口建，全部池
    关停后收尾释放——迟到 pump/turn 任务仍可能 EmitEvent，不能提前释放）。 }
  EventHub: TEventHub;
  Sessions: IServerSessionRegistry;
  SessionOptions: TServerSessionOptions;
  BgDeps: TServerBgDeps;
  StopEv: IEvent;
  Lr: ITcpListenerRuntime;
  SockRt: ITcpSocketRuntime;
  ConnGate: ITcpServerConnGate;
  HttpRouter: ICode888HttpHandler;
  { H-F：关停丢弃配对快照（收尾三处前后快照，ShutdownDropCount 纯算记入；
    只在 finally 收尾段用，热路零影响）。 }
  HFPreBench, HFPostBench: TReactorBench;
  HFPreTurn, HFPostTurn: TTurnStats;
  HFRemain: Int64;
begin
  { C6：双池——Pool=短帧/连接任务（低延迟），GPool=长 turn 任务（独立，
    长 turn 不再占用读帧 worker；dispatch 池始终空载）。
    T4 建池单源：经进程池注册表（plcDispatch/plcTurn/plcPump；同值搬运，
    关停编排原样；注册表只管建池与快照，不管调度）。
    T2 容量单源：turn 池 workers 取 TurnPoolCapEffective
    （显式注入否则 CODE888_TURN_POOL_CAP = sched TurnCaps.MaxRunning；
    dispatch 短帧走 C3 scMeta 瞬时准入，提交后即 Leave；
    D2-T3 dispatch 建池经 DispatchPoolCapEffective 单源包装，值直通
    GConnMaxWorkers，行为零变，门测锁分支）。
    段入口先释后建（T4 续）：同名同配复用会跨段拿到旧 SHUT 池/旧上限
    （异上限已在表内重建；同配旧池 worker 可能仍在旧段关停链上 park，
    新段任务进旧池即进已关/半关池——读侧永 block，C4→C5/L2 相邻段
    挂死实证）。先释（旧条目引用清零，在飞任务由旧段 SHUT 编排已收）
    再建：本段恒建新池，上限注入逐段生效，复用语义仅留给同段内
    重复进入。 }
  ServerPoolRegistry.ReleasePool('daemon:dispatch');
  Pool := ServerPoolRegistry.RegisterPool('daemon:dispatch', DispatchPoolCapEffective, plcDispatch);
  ServerPoolRegistry.ReleasePool('daemon:turn');
  GPool := ServerPoolRegistry.RegisterPool('daemon:turn', TurnPoolCapEffective, plcTurn);
  { K74：续跑/泵池（跑「折叠已就绪」交接 + 推送面任务；不跑工具）。
    只在**已放行**时建：开关关着就不占着这批 worker 空转。关停时**最后**
    关——见 finally 段的次序注释。 }
  if GAsyncTurnEnabled then
  begin
    ServerPoolRegistry.ReleasePool('daemon:pump');
    GAsyncPool := ServerPoolRegistry.RegisterPool('daemon:pump', GAsyncMaxWorkers, plcPump);
    GAsyncPump := TPoolPump.Create(GAsyncPool);
  end;
  Gates := TSessionGateTable.Create;
  Approvals := TApprovalRegistry.Create;
  Breakpoints := TBreakpointTable.Create;
  { MC5 A 刀：通知 hub 建一次（跨连接共享），关停时随本段释放。
    门测注入缝：有 override 时复用调用方实例（不释放）。 }
  if GDaemonNotifyHub <> nil then
    GDaemonNotifyHub.Free;
  GDaemonNotifyHubBorrowed := GTestNotifyHubOverride <> nil;
  if GDaemonNotifyHubBorrowed then
    GDaemonNotifyHub := GTestNotifyHubOverride
  else
    GDaemonNotifyHub := TServerNotifyHub.Create;
  EventHub := TEventHub.Create;
  StopEv := Event;
  { MC1.2：在任何传输创建 owner 之前冻结 daemon canonical 上下文。
    HTTP/WS 先请求也必须消费同一 provider/config/工具/审批/断点。 }
  SessionOptions := Default(TServerSessionOptions);
  SessionOptions.Gates := Gates;
  SessionOptions.Config := ACfg;
  SessionOptions.Approvals := Approvals;
  SessionOptions.Breakpoints := Breakpoints;
  SessionOptions.ProviderName := GDaemonProviderName;
  SessionOptions.ToolsEnabled := AToolsEnabled;
  SessionOptions.EventHub := EventHub;
  SessionOptions.StopEvent := StopEv;
  Sessions := NewServerSessionRegistry(AHome, SessionOptions,
    @AgentSessionEventRoute);
  { R01：后台会话注册表面（与 sessions 同段；factory 用同一 gates/config/
    approvals/breakpoints/eventhub，job 的 TAgentServer 继承同一执行策略）。
    上一段残留先收口，避免同进程多段先后起停时旧 worker 仍碰旧 gate。 }
  if GDaemonBg <> nil then
  begin
    GDaemonBg.Shutdown;
    GDaemonBg := nil;
  end;
  BgDeps := Default(TServerBgDeps);
  BgDeps.Home := AHome;
  BgDeps.Gates := Gates;
  BgDeps.Config := ACfg;
  BgDeps.Approvals := Approvals;
  BgDeps.Breakpoints := Breakpoints;
  BgDeps.Sessions := Sessions;
  BgDeps.EventHub := EventHub;
  BgDeps.StopEvent := StopEv;
  GDaemonBg := TServerBgRegistry.Create(BgDeps);
  { M14: 同端口 router 与 TCP 门闩同生命周期（Gates.Free 之前有效）。 }
  { R-B84：HTTP 面与 TCP 面共用**同一个** hub——网页/手机经 /rpc 轮询
    `event/stream` 才能看到与本地一致的真相。 }
  HttpRouter := NewServerHttpRouter(AHome, Gates, AAuthToken, EventHub, Sessions);
  { MC1.3：/ws 事件驱动分派注入——reactor 上下文同步控制 + turn 异步。
    未建池（测试直连）不注入：/ws 走旧同步回环，行为不变。 }
  if (Pool <> nil) then
    SetWsRpcDispatch(@WsRpcDaemonDispatch);
  GStopEvent := StopEv;
  { LR-50：把泵提交许可谓词装进 gate 叶子注册表，agent 装配 runtime 时读取；
    段收尾（全部池 join 后）清除。 }
  SetTurnAllowedProc(@PumpSubmitAllowed);
  { SHUT：每段入口复位 Running（同进程多段先后起停时，上一段的 Done 不污染
    下一段门测；推进单调，复位只走直接赋值——复位点唯一，在此一处）。 }
  StatsMu.Acquire;
  try
    GShutdownPhase := psRunning;
  finally
    StatsMu.Release;
  end;
  { C3：在途门（MaxConns>0 才建；调用期解引，下次建循环生效；
    接口持有，循环结束释放，在飞连接照常 Leave） }
  ConnGate := nil;
  if GConnMaxConns > 0 then
    ConnGate := TTcpServerConnGate.Create(UInt32(GConnMaxConns));
  { 切换非阻塞 accept（轮询/就绪两路皆需；退出无需唤醒阻塞调用）}
  Lr := nil;
  AListener.QueryInterface(ITcpListenerRuntime, Lr);
  if Lr <> nil then
    Lr.SetBlocking(False);
  SockRt := nil;
  AListener.QueryInterface(ITcpSocketRuntime, SockRt);
  try
    try
      if (Lr <> nil) and (SockRt <> nil) and
        (SockRt.NativeSocketHandle <> 0) and
        RunAcceptPollerLoop(Lr, SockRt, AHome, AAuthToken, ACfg,
          AToolsEnabled, Pool, Gates, Approvals, StopEv, ConnGate,
          SharedSchedGate, HttpRouter, Breakpoints, EventHub, Sessions) then
        { poller 路径已跑完整循环 }
      else
        RunAcceptPollLoop(Lr, AHome, AAuthToken, ACfg, AToolsEnabled,
          Pool, Gates, Approvals, StopEv, ConnGate, SharedSchedGate,
          HttpRouter, Breakpoints, EventHub, Sessions);
    except
      on E: ENetworkError do
        { fallback 阻塞 Accept 路径（Lr=nil 理论不可达）中的 listener 错误
          原样上抛（cli 报错退出）}
        raise;
    end;
  finally
    { R01：先收后台会话 worker（其 TAgentServer 仍碰 gates/sessions），
      再让 session registry 进入关停；连接层随后照旧 drain。 }
    if GDaemonBg <> nil then
    begin
      GDaemonBg.Shutdown;
      GDaemonBg := nil;
    end;
    { owner 不再接新建/新 operation；现存 turn 在原执行池上完成。 }
    Sessions.BeginShutdown;
    GStopEvent := nil;
    { MC1.3：先撤 WS 分派注入——后续 /ws（含收尾期迟到升级）回旧同步回环，
      不再引用即将关停的 GPool/等位队列。 }
    SetWsRpcDispatch(nil);
    { F7：门表最后释放——运行中 turn 收尾仍碰 FGates（Acquire/Release），先释
      后等池即 use-after-free（三仓一致：共享状态活到在飞归零之后）。 }
    ConnGate := nil;
    AListener.Close;
    { SHUT：收尾阶段机——语义与等待与旧序列完全一致，只把顺序从注释搬进
      枚举 + 单一推进点（F6/F7/K74 的既有次序逐字保留）。重复进入直接返回
      终态，不重跑任何一步。 }
    { 优雅关停：先 Shutdown（等帧/writer/turn 任务结束，Server 仍有效），
      再摘除在挂 reactor ctx（Server.Free + Leave + 关连接）——顺序反转
      会释放帧任务仍在用的 Server（DetachAll 在循环内即错）。
      C4：poller 已 close，DetachAll 用空 poller（只做 remove 无操作 +
      连接面收尾）。 }
    { C6：先关 dispatch 池（短帧任务收尾，快），再关 turn 池（等长 turn），
      两者都先于 DetachAll——turn 任务持有 Server 引用与出站队列，Server 在
      DetachAll 里经 FreeDeferred 释放。 }
    { F6：关停先排空等位队列——每条等位 turn 意图占一份在飞、连着一条
      连接，等 Shutdown 自然收尾只会把它整体遗弃（不 shed、不计数、不回
      帧，客户端只看到 EOF）。排空在池 Shutdown 之前：shed 错帧要进各连接
      出站 Sink，此刻泵还在、连接还在，先排空再关池再摘除。 }
    ShutdownAdvanceTo(psDraining);
    TurnWaitDrainAll('shutdown');
    { H-C：dispatch 池关停前有界排空（已提交的 drain 跑完则零丢弃；预算内
      未排空则 Shutdown 丢弃余量）。H-F：丢弃数 = 前后 DrainSubmitted-
      DrainDone 经 ShutdownDropCount 纯算记入（快照与记数皆 GStatsMu 内，
      此处无锁持有，无新锁序）。 }
    HFPreBench := ReactorBenchStats;
    WaitPoolDrainBounded(Pool, kShutdownDrainBudgetNs);
    ShutdownAdvanceTo(psDispatchDone);
    { 挂死修复：有界 join（旧 Pool.Shutdown 无超时，worker 卡死即永久钉死
      关停链；见 kShutdownJoinBudgetNs）。 }
    PoolShutdownBounded(Pool, 'dispatch');
    HFPostBench := ReactorBenchStats;
    ReactorStatDrainDroppedBy(ShutdownDropCount(HFPreBench.DrainSubmitted,
      HFPreBench.DrainDone, HFPostBench.DrainSubmitted, HFPostBench.DrainDone));
    { H-C：turn 池关停前有界排空（同上）。H-F：丢弃数 = 前后 Submitted-
      Completed 纯算记入（同上无锁序）。 }
    HFPreTurn := TurnStats;
    if GPool <> nil then
      WaitPoolDrainBounded(GPool, kShutdownDrainBudgetNs);
    { MC1.2：挂起的 operation 仍可能经 pump 提交 turn 续跑，故必须在
      turn/pump 任一池关闭前等 owner 排空。用既有 30s join 预算阻塞等事件；
      超时沿 stuck-worker 的 fail-fast 政策，绝不带活 lease 释放借用资源。 }
    if not Sessions.WaitQuiescent(kShutdownJoinBudgetNs) then
    begin
      WriteLn(ErrOutput, 'FATAL: server shutdown: session registry did not ' +
        'quiesce after 30s; failing fast instead of freeing live owners');
      Halt(1);
    end;
    { 挂死修复：turn 池有界 join（同上；GPool 卡死即本行 fail-fast）。 }
    if GPool <> nil then
      PoolShutdownBounded(GPool, 'turn');
    HFPostTurn := TurnStats;
    TurnStatDroppedBy(ShutdownDropCount(HFPreTurn.Submitted, HFPreTurn.Completed,
      HFPostTurn.Submitted, HFPostTurn.Completed));
    ShutdownAdvanceTo(psTurnDone);
    ReactorDetachAll(GAcceptPoller);
    GPool := nil;
    ShutdownAdvanceTo(psDetached);
    { K74：续跑/泵池**最后**关。core 池关停会静默丢弃尚未派发的任务，
      挂在流上的 turn 若仍等续跑就不能先关池。MC1.2 在 turn 池关闭前已等
      registry Quiescent，再 DetachAll 撤连接，最后关闭 pump；连接自身仍走
      FreeDeferred，不用连接释放充当 owner 排空屏障。
      三池 join 皆有界（PoolShutdownBounded），卡死即 fail-fast 而非钉死。 }
    GAsyncPump := nil;
    { H-C：续跑池关停前有界排空（DetachAll 之后队列应空）。H-F：丢弃数 =
      Wait 返回余量（无提交/完成计数；预算内排空即 0；Wait 与 Shutdown 间
      完成的竞态只使实丢更小，余量是诚实上界）。 }
    HFRemain := 0;
    if GAsyncPool <> nil then
      HFRemain := WaitPoolDrainBounded(GAsyncPool, kShutdownDrainBudgetNs);
    { 挂死修复：续跑池有界 join（同上；最后关的次序不变，见 K74 注释）。 }
    if GAsyncPool <> nil then
      PoolShutdownBounded(GAsyncPool, 'async-pump');
    ReactorStatAsyncDroppedBy(HFRemain);
    GAsyncPool := nil;
    ShutdownAdvanceTo(psAsyncDone);
    { T4：段收尾释注册表条目（三池 SHUT 已 Shutdown，上同）。
      Shutdown 后的池不可复用（core 关后提交静默丢弃），不释即下段
      同名同配复用拿到已关池、C4→C5 相邻段挂死实证；释后下段重建新池，
      与 T4 前每段直建新池语义一致。 }
    ServerPoolRegistry.ReleasePool('daemon:dispatch');
    ServerPoolRegistry.ReleasePool('daemon:turn');
    ServerPoolRegistry.ReleasePool('daemon:pump');
    { router 闭包也强持 registry：先释放路由，再释放段 owner，析构期间
      session_end 仍可访问借用的 hub/gates/审批/断点与调用方 config。 }
    HttpRouter := nil;
    Sessions := nil;
    { P2-161 W4：全部池已 join、连接已摘除，事件环最后释放。 }
    EventHub.Free;
    EventHub := nil;
    { MC5 A 刀：hub 与 Gates 同段释放（连接 server 先于此处拆除）。
      门测注入的实例不在此释放（归调用方）。 }
    if (GDaemonNotifyHub <> nil) and (not GDaemonNotifyHubBorrowed) then
      GDaemonNotifyHub.Free;
    GDaemonNotifyHub := nil;
    GDaemonNotifyHubBorrowed := False;
    Gates.Free;
    Approvals.Free;
    Breakpoints.Free;
    ShutdownAdvanceTo(psGatesFreed);
    ShutdownAdvanceTo(psDone);
    SetTurnAllowedProc(nil);
  end;
end;

{ C4：reactor 挂接已接连接。C3 双门先行（ConnGate.TryEnter 在途占位 +
  SchedGate scMeta 瞬时准入；失败关闭 + 归还 + 计数，不挂接）；通过后
  先 poller_add[peReadable]（失败 → 归还在途位 + 关连接，不建装配），
  再建 Sink（帧/turn→reactor 出站 handoff）+ Server。
  写侧归 reactor 出站泵——本函数不建 writer 线程（writer 常驻池 worker
  会饿死帧任务，见 C4 根因；连接零常驻线程）。
  Pool 仅占位（装配期不用；帧任务由 OnReadable 经调用方 Pool 提交）。
  AStopEv = 本 daemon accept 循环的停机事件，装配时写进本连接的 Server，
    使 code888/control/shutdown 停的是**本** daemon（见 C9 修复）。
  True=已挂接（在途位由 ctx 持有，收尾 Leave）；False=未挂接（调用方回退）。
  MC1.2：legacy 回退路也从共享 registry 取得本段 StopEvent，不再只靠
  进程级 GStopEvent；未传 registry 的独立直驱仍保留原回退语义。 }
function ReactorAttachConn(var APoller: TPlatformPoller;
  const Pool: IThreadPool; const Gates: TSessionGateTable;
  const AApprovals: TApprovalRegistry;
  const AConn: ITcpStream; const ARt: ITcpStreamRuntime; const AFd: PtrUInt;
  const AHome: string; const AAuthToken: string; const ACfg: TConfig;
  const AToolsEnabled: Boolean; const ConnGate: ITcpServerConnGate;
  const SchedGate: TSchedGate; const AStopEv: IEvent = nil;
  const AHttpRouter: ICode888HttpHandler = nil;
  const ABreakpoints: TBreakpointTable = nil;
  const AEventHub: TEventHub = nil;
  const ASessions: IServerSessionRegistry = nil): Boolean;
var
  Ctx: PReactorConn;
  Reason: string;
  D: TSchedDecision;
begin
  Result := False;
  if RejectForeignPeer(AConn, ARt) then
    Exit(False);
  if (ConnGate <> nil) and (not ConnGate.TryEnter) then
  begin
    StatsMu.Acquire;
    try
      Inc(GShedConns);
    finally
      StatsMu.Release;
    end;
    try
      AConn.Close;
    except
      on E: TObject do
        ;
    end;
    Exit(False);
  end;
  Reason := '';
  D := SchedGate.TryEnter(scMeta, 1, Reason);
  if D <> sdRun then
  begin
    if ConnGate <> nil then
      ConnGate.Leave;
    StatsMu.Acquire;
    try
      Inc(GShedSched);
    finally
      StatsMu.Release;
    end;
    try
      AConn.Close;
    except
      on E: TObject do
        ;
    end;
    Exit(False);
  end;
  try
    SchedGate.Leave(scMeta, 1);
  except
    on E: TObject do
      ;
  end;
  New(Ctx);
  Ctx^.Fd := AFd;
  Ctx^.Stream := AConn;
  Ctx^.Rt := ARt;
  Ctx^.Buf := '';
  Ctx^.Pos := 1;
  Ctx^.Home := AHome;
  Ctx^.Gates := Gates;
  Ctx^.Approvals := AApprovals;
  Ctx^.Breakpoints := ABreakpoints;
  Ctx^.Token := AAuthToken;
  Ctx^.Cfg := ACfg;
  Ctx^.ToolsEnabled := AToolsEnabled;
  Ctx^.HttpRouter := AHttpRouter;
  Ctx^.SlotGate := ConnGate;
  Ctx^.Sink := nil;
  Ctx^.Server := nil;
  Ctx^.Drain := nil;
  Ctx^.PumpIdle := False;
  Ctx^.LastSeenMs := GetTickCount64;
  { 先挂接 poller（失败 → 归还在途位 + 关连接，不建装配） }
  if platform_poller_add(APoller, AFd, [peReadable], Ctx) <> 0 then
  begin
    if ConnGate <> nil then
      ConnGate.Leave;
    Dispose(Ctx);
    try
      AConn.Close;
    except
      on E: TObject do
        ;
    end;
    Exit(False);
  end;
  { 出站 handoff + server（写侧归 reactor 泵；GPool 置位下
    AgentHandlerDaemon 的 turn 异步分支提交 TurnTaskProc，完成后唤醒刷出）。
    F10：上限注入未设时默认 256（与旧字面量同值；单源 NewOutSinkCap）。 }
  Ctx^.Sink := TConnSink.Create(NewOutSinkCap, True, True);
  Ctx^.Pending := '';
  Ctx^.WatchWritable := False;
  Ctx^.PumpIdle := False;
  Ctx^.Server := TAgentServer.Create(AHome, @ReactorConnWrite, Gates, Ctx^.Sink,
    AAuthToken, ACfg, AApprovals, Ctx^.Breakpoints, ASessions);
  if GDaemonBg <> nil then
    Ctx^.Server.SetBgRegistry(GDaemonBg);
  if GDaemonLocalTransport then
    Ctx^.Server.MarkLocalTransport;
  { P2-161 W4：进程级事件环（本 daemon 段共享；nil = 事件流仅快照）。 }
  Ctx^.Server.SetEventHub(AEventHub);
  { MC5 A 刀：reactor 路连接 server 共享同一 daemon 域 hub（两处 Create 点
    零漂移；台账因此跨连接存活）。 }
  Ctx^.Server.SetNotifyHub(GDaemonNotifyHub);
  { M14-L5-⑤：连接统计租户随 daemon 段（空即本地聚合键，行为不变）。 }
  Ctx^.Server.SetStatTenant(GDaemonStatTenant);
  { R-A5：reactor 路径同形注入（两处 Create 点零漂移）。 }
  Ctx^.Server.SetProviderName(GDaemonProviderName);
  { C9 修复：本连接记下所属 daemon 的停机事件 → control/shutdown 停的是
    本 daemon 的 accept 循环，不依赖进程级全局。 }
  if AStopEv <> nil then
    Ctx^.Server.StopEvent := AStopEv;
  { C5 缺陷 B：每连接帧分发出站对象（Inbox 有界 + 唯一 drain 任务保序） }
  Ctx^.Drain := DrainNew(Ctx^.Sink, AConn, Ctx^.Server);
  { MC3 增量可见：本连接出站帧入队成功即唤醒 reactor 泵刷出。缺此钩时
    流式活动推送帧要等 turn 结束（DaemonTurnDone 的 wake）才成批到达，
    §6e.6「增量可见延迟」实测退化为回合末一次性（基准 conn P3 全 miss
    实证）。线程 writer 路不受影响（自有通道唤醒），故仅 reactor 路注入。 }
  Ctx^.Server.SetOutboundHook(@WakeAcceptPoller);
  if AToolsEnabled then
    Ctx^.Server.SetToolsEnabled(True);
  { K74 异步 turn：泵面 + turn 池的装配点（**已放行**，由
    `GAsyncTurnEnabled` 控制，默认开；置 false 即退回全同步路径）。

    先前记的「放行会把 accept 循环卡在关停外」是**误判**，已查清：那个挂起
    现象由两件事叠加而成——(1) C6 自己的 `PoolPending >= 1` 断言锁的是同步路
    「turn 堵满池」的行为，异步路下它**必然**转红（等待已离开 turn 池，积压
    搬到续跑/泵层，pending=0）；(2) 该断言转红后跳过用例主体里的
    `control/shutdown`，而 accept 循环只认那条 RPC —— 帧退出时池的**无超时**
    join 于是永远不返回，红被放大成挂死。两处都修好（断言按
    `AsyncTurnEnabled` 分流；关停移进 `finally`）之后放行。

    排查入口（都已就位，可直接打）：
      · `TAgentServer.StartTurnMachine`（三态：已交出/起机器抛错/未起成）
      · `TurnMachineDoneTramp`（gate + 响应 + 在飞 的归还顺序）
      · `TRequestMachine` 的引用计数与 `FDriveMut`（DoStream 释放后访问已修） }
  if GAsyncTurnEnabled and (GAsyncPump <> nil) and (GPool <> nil) then
  begin
    Ctx^.Server.SetAsyncPump(GAsyncPump, GPool);
    { 异步路的 C7 延迟收尾：turn 真正跑完（机器终态回调）时按整段时长记账。}
    Ctx^.Server.SetTurnDoneHook(@DaemonTurnDone);
  end;
  { 关停收尾：循环退出时摘除全部在挂 ctx（EOF/错/关停同路）。存量 drain
    任务由 GPool 有界 join（ShutdownTimeout）等结束；Server 释放走 FreeDeferred（reactor 不
    等在飞，由最后退出的 drain/turn 任务释放——绝不阻塞 reactor）。 }
  ReactorTrackConn(Ctx);
  StatsMu.Acquire;
  try
    Inc(GAccepted);
  finally
    StatsMu.Release;
  end;
  Result := True;
end;

{ C5 缺陷 A：reactor 摘除连接（EOF/错/关停）。先尽力刷出站（非阻塞有界；
  对端已走即丢，不阻塞 reactor）+ poller_remove + Server 非阻塞延迟释放
  （FreeDeferred——绝不等待在飞 turn，避免冻结 reactor）+ 归还在途位 +
  关连接 + 标记 drain Detached 并放掉 reactor 的 drain 引用 + 释放 ctx。
  在飞 drain 任务各自持 drain 引用，其退出时才真正释放 drain 对象。
  单 reactor 线程调用。
  H-D：孤儿余量纯算前置于此（FPC 单遍先声明后使用；调用方在下）。 }
function DetachOrphanLostBytes(const APending: string;
  const ASinkRemainder: Int64): Int64;
begin
  Result := Int64(Length(APending)) + ASinkRemainder;
end;

{ R3 L3b-server 实体（同上注释；FPC 单遍，实体置同位置）。 }
function TenantDeliveryBalanced(AEnqueuedBytes, AFlushedBytes: Int64;
  ADropClosedFrames: Integer; APumpLostBytes, ASlowDropBytes,
  ADetachLostBytes: Int64): Boolean;
begin
  if ADropClosedFrames < 0 then
    Exit(False);
  Result := AEnqueuedBytes = AFlushedBytes + APumpLostBytes +
    ASlowDropBytes + ADetachLostBytes;
end;

{ H-K：首帧超时判定纯算实体（H-D 同形：无 IO 无锁；`NowMs < FirstByte` 视为
  时钟回拨即未到期——回绕/回拨不误杀。门测直驱）。 }
function FirstFrameTimedOut(const AFirstByteAtMs, ANowMs: QWord;
  const AHasResidue: Boolean): Boolean;
begin
  Result := AHasResidue and (ANowMs >= AFirstByteAtMs) and
    (ANowMs - AFirstByteAtMs >= QWord(kReactorFirstFrameTimeoutMs));
end;

procedure ReactorDetachConn(var APoller: TPlatformPoller;
  const Ctx: PReactorConn);
begin
  ReactorUntrackConn(Ctx);  { C5 缺陷 D：仅在 poller 仍开着时 remove（关停 DetachAll 时 poller 已
    close，跳过——fd 随 poller 关闭一并消失，无需再摘） }
  if GReactorPollerOpen then
    platform_poller_remove(APoller, Ctx^.Fd);
  try
    ReactorPumpConn(APoller, Ctx, False);
  except
    on E: TObject do
      ;
  end;
  { C11：摘除时关出站 Sink + 孤儿记账。迟到帧（在飞 turn 收尾仍向原 Sink
    入队）此前进永无泵刷的孤儿队列、账照记帧永不到；关后 Enqueue 回 False
    且 +DropClosed，迟到有去处、有计数。余量 Pending 随 ctx 丢弃，按字节
    上报 DetachLostBytes；在飞>0 或有余量/队列余帧才算孤儿（干净摘除不算）。
    H-D：两分支同一上报表达式——有在飞分支同样加 Sink 余量（此前只报
    Pending 长度，turn 中掉线漏记出站余量，Enqueued 等式对不上）。 }
  if (Ctx^.Sink <> nil) then
  begin
    if (Ctx^.Server <> nil) and (Ctx^.Server.InFlightCount > 0) then
      OutStatDetachOrphan(DetachOrphanLostBytes(Ctx^.Pending, Ctx^.Sink.PendingBytes))
    else if (Ctx^.Pending <> '') or (Ctx^.Sink.PendingBytes > 0) then
      OutStatDetachOrphan(DetachOrphanLostBytes(Ctx^.Pending, Ctx^.Sink.PendingBytes));
    try
      Ctx^.Sink.Close;
    except
      on E: TObject do
        ;
    end;
  end;
  { 标记 drain 已摘除（在飞 drain 任务见到即停）+ 放掉 reactor 的 drain 引用 }
  if Ctx^.Drain <> nil then
  begin
    Ctx^.Drain^.Mu.Acquire;
    try
      Ctx^.Drain^.Detached := True;
    finally
      Ctx^.Drain^.Mu.Release;
    end;
  end;
  { C5 缺陷 A：非阻塞释放（无在飞→当场释放；有在飞→最后退出者释放） }
  if Ctx^.Server <> nil then
    try
      Ctx^.Server.FreeDeferred;
    except
      on E: TObject do
        ;
    end;
  if Ctx^.SlotGate <> nil then
    try
      Ctx^.SlotGate.Leave;
    except
      on E: TObject do
        ;
    end;
  try
    Ctx^.Stream.Close;
  except
    on E: TObject do
      ;
  end;
  if Ctx^.Drain <> nil then
    DrainRefRelease(Ctx^.Drain);
  Dispose(Ctx);
end;

{ M14: HTTP 会话任务（执行池跑完 H1；reactor 只摘除，见 DetachToHttp）。 }
type
  PHttpSessArgs = ^THttpSessArgs;
  THttpSessArgs = record
    Stream: ITcpStream;
    Router: ICode888HttpHandler;
    Prefix: string;
  end;

procedure RunHttpSessDirect(AData: Pointer);
var
  LArgs: PHttpSessArgs;
begin
  LArgs := PHttpSessArgs(AData);
  try
    try
      ServeHttpConn(LArgs^.Stream, LArgs^.Router, ServerHttpOptions, LArgs^.Prefix);
    finally
      try
        LArgs^.Stream.Close;
      except
        on E: TObject do
          ;
      end;
    end;
  finally
    Dispose(LArgs);
  end;
end;

{ M14: reactor 连接转 HTTP——poller 摘除 + LSP 上下文收尾（FreeDeferred、
  归还在途位、drain 引用释放与 DetachConn 同序），随后把 H1 会话交执行池
  跑完（prefix 重放首包）。reactor 只做摘除不跑会话；转交后连接归 H1
  所有，不再回挂。 }
procedure ReactorDetachToHttp(var APoller: TPlatformPoller;
  const Ctx: PReactorConn; const Pool: IThreadPool);
var
  LRouter: ICode888HttpHandler;
  LBuf: string;
  LArgs: PHttpSessArgs;
begin
  LRouter := Ctx^.HttpRouter;
  Ctx^.HttpRouter := nil;
  LBuf := Ctx^.Buf;
  ReactorUntrackConn(Ctx);
  if GReactorPollerOpen then
    platform_poller_remove(APoller, Ctx^.Fd);
  { M14: H1 会话是阻塞驱动，转交前把连接切回阻塞（reactor 挂接时置
    非阻塞；阻塞只影响本连接的执行池 worker，reactor 不受影响）。 }
  ConnSetBlocking(Ctx^.Stream, True);
  if Ctx^.Server <> nil then
    try
      Ctx^.Server.FreeDeferred;
    except
      on E: TObject do
        ;
    end;
  if Ctx^.SlotGate <> nil then
    try
      Ctx^.SlotGate.Leave;
    except
      on E: TObject do
        ;
    end;
  if Ctx^.Drain <> nil then
    DrainRefRelease(Ctx^.Drain);
  Ctx^.Drain := nil;
  Ctx^.Server := nil;
  New(LArgs);
  LArgs^.Stream := Ctx^.Stream;
  LArgs^.Router := LRouter;
  LArgs^.Prefix := LBuf;
  Dispose(Ctx);
  Pool.SubmitDirect(LArgs, @RunHttpSessDirect);
end;

{ C4：reactor 出站泵（写侧归 reactor：帧/turn 任务只 Enqueue 出站 Sink，
  本泵非阻塞 TryWrite 刷出；写不下 → 余量进 Pending + 挂可写兴趣，
  写就绪/唤醒时续刷；刷空即撤兴趣。连接零常驻线程，空闲零 worker 占用。
  ATouchPoller=False=摘除路（只刷不改兴趣，不摘除——调用方已在摘除）。
  live 路硬错/对端关闭 → 直接摘除（与 EOF/错同路）。单 reactor 线程调用。 }
procedure ReactorPumpConn(var APoller: TPlatformPoller;
  const Ctx: PReactorConn; const ATouchPoller: Boolean);
var
  F: string;
  W, WWrote: SizeUInt;
  R: TTcpStreamIOResult;

  procedure ArmWritable(const AOn: Boolean);
  begin
    if not ATouchPoller then
      Exit;
    if AOn = Ctx^.WatchWritable then
      Exit;
    if AOn then
    begin
      if platform_poller_modify(APoller, Ctx^.Fd, [peReadable, peWritable],
        Ctx) <> 0 then
        Exit;
    end
    else if platform_poller_modify(APoller, Ctx^.Fd, [peReadable],
      Ctx) <> 0 then
      Exit;
    Ctx^.WatchWritable := AOn;
    { BUF：摘除跃迁计数（刷空证据，门测锚点；挂上不记，只记摘下）。 }
    if not AOn then
    begin
      StatsMu.Acquire;
      try
        Inc(GF2WatchDisarmed);
      finally
        StatsMu.Release;
      end;
    end;
  end;

begin
  WWrote := 0;
  Ctx^.PumpIdle := True;
  { F2：泵进入数（调用量口径；sweep 与可写就绪都经这里，均摊在 SweepConns）。 }
  StatsMu.Acquire;
  try
    Inc(GF2PumpCalls);
  finally
    StatsMu.Release;
  end;
  { 1. 写余量优先 }
  while Ctx^.Pending <> '' do
  begin
    try
      R := Ctx^.Rt.TryWrite(Ctx^.Pending[1], SizeUInt(Length(Ctx^.Pending)), W);
    except
      on E: TObject do
      begin
        if ATouchPoller then
          ReactorDetachConn(APoller, Ctx);
        Exit;
      end;
    end;
    if R = tsiorClosed then
    begin
      if ATouchPoller then
        ReactorDetachConn(APoller, Ctx);
      Exit;
    end;
    { C11：TryWrite 成功字节即送达（唯一真实送达点；partial 也按实写记，
      帧边界在 partial 下不准，字节恒准——与 Enqueue 侧同口径）。 }
    if W > 0 then
      OutStatFlushed(Int64(W));
    if W > 0 then
    begin
      Inc(WWrote, W);
      Ctx^.PumpIdle := False;
      Ctx^.LastSeenMs := GetTickCount64;
      Delete(Ctx^.Pending, 1, Integer(W));
    end;
    if (R = tsiorWouldBlock) or (Ctx^.Pending <> '') then
    begin
      { F2：余量进 Pending 数（泵反复 WouldBlock 的证据）。 }
      StatsMu.Acquire;
      try
        Inc(GF2PumpPartial);
      finally
        StatsMu.Release;
      end;
      { F10：零进展且出站仍满即返（断开由 sweep 复核执行；单轮泵内不断，
        避免泵中途摘除破坏本轮状态机。余量字节走正常摘除进 DetachLost）。 }
      if (WWrote = 0) and Ctx^.Sink.IsFull then
      begin
        if ATouchPoller then
          ReactorDetachConn(APoller, Ctx);
        Exit;
      end;
      ArmWritable(True);
      Exit;
    end;
  end;
  { 2. 队列帧逐帧刷（partial 即停，余量进 Pending） }
  while Ctx^.Sink.RecvFrameTimeout(F, 0) do
  begin
    if F = '' then
      Continue;
    try
      R := Ctx^.Rt.TryWrite(F[1], SizeUInt(Length(F)), W);
    except
      on E: TObject do
      begin
        { F9：已出队但写不出去的帧按未写字节记 PumpLost（此前无计数；
          W 未定，按整帧记——异常 path 无部分送达可言）。 }
        OutStatPumpLost(Int64(Length(F)));
        if ATouchPoller then
          ReactorDetachConn(APoller, Ctx);
        Exit;
      end;
    end;
    if R = tsiorClosed then
    begin
      { F9：同上（对端已走；W 未定，按整帧记）。 }
      OutStatPumpLost(Int64(Length(F)));
      if ATouchPoller then
        ReactorDetachConn(APoller, Ctx);
      Exit;
    end;
    { C11：同上，队列帧的实写字节也记 Flushed。 }
    if W > 0 then
    begin
      OutStatFlushed(Int64(W));
      Inc(WWrote, W);
      Ctx^.PumpIdle := False;
      Ctx^.LastSeenMs := GetTickCount64;
    end;
    if W < SizeUInt(Length(F)) then
    begin
      Ctx^.Pending := Copy(F, Integer(W) + 1, Length(F) - Integer(W));
      { F2：同余量分支，partial 也计数。 }
      StatsMu.Acquire;
      try
        Inc(GF2PumpPartial);
      finally
        StatsMu.Release;
      end;
      { F10：同上（部分写仍算进展；零进展满队列由 sweep 复核断开）。 }
      if (WWrote = 0) and Ctx^.Sink.IsFull then
      begin
        if ATouchPoller then
          ReactorDetachConn(APoller, Ctx);
        Exit;
      end;
      ArmWritable(True);
      Exit;
    end;
  end;
  { F2：挂可写峰值采样——修正：峰值应为“同时挂可写连接数”的高水位，
    不是累计。本连接退出时已撤兴趣无法回减（泵出口语义），故改在
    ReactorSweepAll 统一遍历计数（见该函数），此处不采。
    BUF：落空即刷空（余量空 + 出站空）→ 摘可写兴趣。水平触发下无兴趣
    即忙醒：曾经 partial 过的长连接会让 poller_wait 永不阻塞。 }
  ArmWritable(False);
end;

procedure ReactorPumpQueueForTest(const AConn: ITcpStream; const ASink: IConnSink);
var
  Ctx: TReactorConn;
  Poller: TPlatformPoller;
begin
  Ctx := Default(TReactorConn);
  Poller := Default(TPlatformPoller);
  Ctx.Sink := ASink;
  if (AConn = nil) or (ASink = nil) or
    (AConn.QueryInterface(ITcpStreamRuntime, Ctx.Rt) <> 0) then
    raise ENetworkError.Create('reactor pump requires a TCP runtime and sink');
  ReactorPumpConn(Poller, @Ctx, False);
end;

{ C4：唤醒扫出站（帧/turn 完成唤醒后刷全部在挂；倒序遍历——泵内摘除
  swap-remove 只会引起已访连接复刷（幂等），不漏未访）。
  F2：sweep 进入数 + 累计刷连接数（均摊 = Conns/Count，随连接数线性放大
  即是拆 reactor 的直接证据）+ 挂可写高水位（遍历时顺手数
  WatchWritable=True，全局高水位，单调）。 }
{ MC3 合批兜底（见前向注记）。倒序遍历与 sweep 同款：只读在挂表，
  刷出不会摘除连接（TryEnqueue 满即丢并记账），故无 use-after-free 风险。 }
procedure ReactorFlushActivityPending;
var
  I: Integer;
begin
  I := High(GReactorConns);
  while I >= 0 do
  begin
    if I > High(GReactorConns) then
      I := High(GReactorConns);
    if GReactorConns[I]^.Server <> nil then
      GReactorConns[I]^.Server.FlushActivityPushes;
    Dec(I);
  end;
end;

procedure ReactorSweepAll(var APoller: TPlatformPoller);
var
  I, NWatch: Integer;
  LIdleMs, LNow: QWord;
begin
  LIdleMs := ReactorIdleTimeoutMs;
  LNow := GetTickCount64;
  StatsMu.Acquire;
  try
    Inc(GF2SweepCount);
  finally
    StatsMu.Release;
  end;
  NWatch := 0;
  I := High(GReactorConns);
  while I >= 0 do
  begin
    if I > High(GReactorConns) then
      I := High(GReactorConns);
    if GReactorConns[I]^.WatchWritable then
      Inc(NWatch);
    { MC3 合批：先刷攒批（此时 ctx 必然有效；泵可能内部摘除并释放 ctx，
      泵后再解引用即 UAF——本处曾 AV 实证），再泵出同一轮的帧。 }
    if GReactorConns[I]^.Server <> nil then
      GReactorConns[I]^.Server.FlushActivityPushes;
    ReactorPumpConn(APoller, GReactorConns[I], True);
    { F10：泵后复核慢端——本轮零送达且出站仍满即断开（先泵后判；瞬时堆积
      泵已推进即放行。倒序遍历下摘除只影响已访下标，不漏未访）。 }
    if (I <= High(GReactorConns)) and (GReactorConns[I]^.Sink <> nil) and
      (GReactorConns[I]^.Sink.IsFull) and (GReactorConns[I]^.PumpIdle) then
    begin
      ReactorDetachConn(APoller, GReactorConns[I]);
      if I > High(GReactorConns) then
        I := High(GReactorConns);
    end;
    { LR-23：空闲回收——读写任一真实字节都推进 LastSeen；超窗且仍有条目
      即摘除（0=关闭）。reactor 单线程独占该字段，无锁。 }
    if (I <= High(GReactorConns)) and (LIdleMs > 0) and
      (LNow >= GReactorConns[I]^.LastSeenMs) and
      (LNow - GReactorConns[I]^.LastSeenMs >= LIdleMs) then
    begin
      ReactorDetachConn(APoller, GReactorConns[I]);
      if I > High(GReactorConns) then
        I := High(GReactorConns);
    end;
    Dec(I);
  end;
  StatsMu.Acquire;
  try
    Inc(GF2SweepConns, Int64(Length(GReactorConns)));
    if Int64(NWatch) > GF2WatchPeak then
      GF2WatchPeak := Int64(NWatch);
  finally
    StatsMu.Release;
  end;
end;

{ C5 缺陷 C：帧分发不再每帧堆分配 Args 记录（含 payload 字符串）——帧以
  字符串直接入每连接有界 Inbox，由 drain 任务出队分发。旧路径在关停竞态下
  SubmitDirect 静默丢弃会泄漏该记录，现已消除。 }
function DrainNew(const AOutSink: IConnSink; const AConn: ITcpStream;
  const AServer: TAgentServer): PReactorDrain;
begin
  New(Result);
  Result^.Refs := 1;               { reactor 持一份 }
  { C11：入站 Inbox 不计送达账（ACountDelivery=False）——它是读侧 FIFO，
    不是出站 Sink；计入会把 320 个入站帧的字节算进 Enqueued，Flushed 永对不上。 }
  Result^.Inbox := TConnSink.Create(REACTOR_INBOX_CAP, False);
  Result^.OutSink := AOutSink;
  Result^.Conn := AConn;
  Result^.Server := AServer;
  Result^.Mu := Mutex;
  Result^.Active := False;
  Result^.Detached := False;
end;

procedure DrainRefRelease(const D: PReactorDrain);
var
  Last: Boolean;
begin
  Last := False;
  D^.Mu.Acquire;
  try
    Dec(D^.Refs);
    Last := (D^.Refs = 0);
  finally
    D^.Mu.Release;
  end;
  if Last then
  begin
    { 归零 → 无 drain 任务再触碰，释放接口引用（Server 生命周期独立，
      经 RetainInFlight/FreeDeferred，不在此 Free） }
    D^.Inbox := nil;
    D^.OutSink := nil;
    D^.Conn := nil;
    Dispose(D);
  end;
end;

{ C5 缺陷 B：单帧协议分发（RunJsonRpcLoop 单帧语义：decode→Handler→响应帧
  经 ConnWrite 入 GCurSink 出站队列，由 reactor 出站泵刷出；reactor/drain
  任务永不直写 socket）。GConn/GCurSink 由 drain 任务进入前装配、退出后清
  nil（防跨任务串扰）。分发结束唤醒 poller 刷出站。 }
procedure ReactorRunFrame(const AServer: TAgentServer;
  const AOutSink: IConnSink; const AConn: ITcpStream;
  const APayload: string);
var
  D: TJsonRpcDecodeResult;
  Resp: TJsonRpcMessage;
  HasResp, Stop, Deferred: Boolean;
  F: string;
begin
  D := DecodeJsonRpcMessage(APayload);
  if not D.Ok then
  begin
    { F11：解码失败计数（成帧正确但 JSON-RPC 非法）。R904 补齐：坏帧
      **必须回 -32700**（JSON-RPC 2.0 §5；此前静默丢弃，客户端只能等超时，
      且与 stdio/HTTP 两路语义分叉）。回包构造单源
      `MakeDecodeErrorResponse`（id 尽力回传，取不到即 null）。
      连接仍**不断**：F11 原裁决保留——垃圾断连接等于给任何客户端一把
      杀会话的刀；回包不含该风险，且单帧成本有界。 }
    StatsMu.Acquire;
    try
      Inc(GF2DecodeFail);
    finally
      StatsMu.Release;
    end;
    F := FramePayload(EncodeJsonRpcMessage(
      MakeDecodeErrorResponse(APayload, D)));
    if Length(F) > 0 then
      try
        ConnWrite(F[1], SizeUInt(Length(F)));
      except
        on E: TObject do
          ;
      end;
    WakeAcceptPoller;
    Exit;
  end;
  if (D.Msg.Kind = rkRequest) or (D.Msg.Kind = rkNotification) then
  begin
    HasResp := False;
    Stop := False;
    Deferred := False;
    try
      AgentHandlerDaemon(D.Msg, Resp, HasResp, Stop, Deferred, AServer);
    except
      on E: TObject do
      begin
        Stop := False;
        Deferred := False;
        if D.Msg.Kind = rkRequest then
        begin
          Resp := MakeJsonRpcError(D.Msg.IdStr, JSONRPC_INTERNAL_ERROR,
            'internal error: ' + CurrentExceptionMessage, '');
          CopyJsonRpcId(D.Msg, Resp);
          HasResp := True;
        end;
      end;
    end;
    if D.Msg.Kind = rkRequest then
    begin
      { 无响应且非 deferred → -32601（与 RunJsonRpcLoop 同语义） }
      if (not HasResp) and (not Deferred) then
      begin
        Resp := MakeJsonRpcError(D.Msg.IdStr, JSONRPC_METHOD_NOT_FOUND,
          'method not found: ' + D.Msg.Method, '');
        CopyJsonRpcId(D.Msg, Resp);
        HasResp := True;
      end;
      if HasResp then
      begin
        F := FramePayload(EncodeJsonRpcMessage(Resp));
        if Length(F) > 0 then
          try
            ConnWrite(F[1], SizeUInt(Length(F)));
          except
            on E: TObject do
              ;
          end;
      end;
    end;
  end;
  { C4：出站已入 Sink（同步响应/事件）→ 唤醒 reactor 刷出 }
  WakeAcceptPoller;
end;

{ C5 缺陷 B：每连接唯一 drain 任务。FIFO 出队逐帧分发（出队顺序=到达
  顺序 → 同连接请求/通知按到达序处理，turn+cancel 语义有序）；跨连接并发
  （各自 drain 任务进共享池）。整段 RetainInFlight（Server 生命周期），
  reactor 摘除只 FreeDeferred 不阻塞。Detached（reactor 已摘除）→ 停。
  GConn/GCurSink 进入前装配、退出清 nil。 }
procedure ReactorDrainProc(AData: Pointer);
var
  D: PReactorDrain;
  Payload: string;
  More: Boolean;
begin
  D := PReactorDrain(AData);
  { C5-A：Server 在飞保留已在「提交 drain」时刻做（OnReadable 跃迁处，与 drain
    引用同一次临界区），覆盖「已提交未起跑」窗口；本任务不再重复保留，只在
    退出时归还（与提交时的 +1 配对）。 }
  GConn := D^.Conn;
  GCurSink := D^.OutSink;
  try
    repeat
      More := False;
      D^.Mu.Acquire;
      try
        { Inbox 空 → 收工（跃迁判据置 Active=False 供下次入帧重新提交
          drain）。RecvFrameTimeout(_,0)=非阻塞轮询。取到帧 → More=True，
          本任务继续下一轮（保持唯一 drain）。
          F4：摘除后仍把已入队帧跑完——发完即关时读侧先入队、HUP 随后摘除，
          若见 Detached 即停，关停帧永不到 handler（StopEv 永不置位）。
          Server 由提交时 RetainInFlight 保活，出站已关时响应记 DropClosed，
          停机副作用照常生效。 }
        if (not D^.Inbox.RecvFrameTimeout(Payload, 0)) then
        begin
          D^.Active := False;
          { F2：在飞 drain 数归还（与提交跃迁处的 +1 配对；收工只走这里，
            Detached 退出也走这里——finally 外不再碰）。 }
          StatsMu.Acquire;
          try
            Dec(GF2DrainActive);
          finally
            StatsMu.Release;
          end;
          { H-C：drain 跑完计数（与 DrainSubmitted 配对；正常收工只走这里，
            wedge 拒收不经此——拒收的任务从未提交）。 }
          ReactorStatDrainDone;
        end
        else
          More := True;
      finally
        D^.Mu.Release;
      end;
      if More then
        ReactorRunFrame(D^.Server, D^.OutSink, D^.Conn, Payload);
    until not More;
  finally
    GConn := nil;
    GCurSink := nil;
    D^.Server.ReleaseInFlight;
    DrainRefRelease(D);
  end;
end;

{ C4：在挂表（reactor 单线程独占；关停时摘除全部在挂 ctx）。
  在飞帧任务持有 Server 引用（TAgentServer.Destroy 等 FInFlight 归零），
  故关停摘除只管连接面（刷出站 + poller_remove + Server.Free +
  Leave + 关连接），帧任务由 GPool 有界 join（ShutdownTimeout，见 PoolShutdownBounded）等结束。 }

procedure ReactorTrackConn(const Ctx: PReactorConn);
var
  N: Integer;
begin
  N := Length(GReactorConns);
  SetLength(GReactorConns, N + 1);
  GReactorConns[N] := Ctx;
end;

procedure ReactorUntrackConn(const Ctx: PReactorConn);
var
  I, N: Integer;
begin
  N := Length(GReactorConns);
  for I := 0 to N - 1 do
    if GReactorConns[I] = Ctx then
    begin
      GReactorConns[I] := GReactorConns[N - 1];
      SetLength(GReactorConns, N - 1);
      Exit;
    end;
end;

{ C4：关停摘除全部在挂 ctx（循环退出前；StopEv 已置位，OnReadable 同路）。 }
procedure ReactorDetachAll(var APoller: TPlatformPoller);
var
  Ctx: PReactorConn;
begin
  while Length(GReactorConns) > 0 do
  begin
    Ctx := GReactorConns[High(GReactorConns)];
    ReactorDetachConn(APoller, Ctx);
  end;
end;

{ C4：连接可读分发。TryRead 抽空（wouldBlock 即停）→ TryReadFrame 循环成帧 →
  整帧计数 + 交池帧任务；EOF/错 → 摘除。reactor 永不 inline 跑 turn。
  池队列满的读背压：本刀暂不 deregister（SegQueue 无界，提交不丢）；C4 后续
  可观测到 StartedWorker 逼近上限时停读（预留点，见草案 §10.4）。 }
procedure ReactorOnReadable(var APoller: TPlatformPoller;
  const Ctx: PReactorConn; const Pool: IThreadPool;
  const StopEv: IEvent);
var
  Chunk: array[0..4095] of Byte;
  N: SizeUInt;
  R: TTcpStreamIOResult;
  Payload: string;
  Fatal: Boolean;
  Submit: Boolean;
  Shed: Boolean;
  Refused: Boolean;
  D: PReactorDrain;
begin
  if StopEv.IsSet then
  begin
    ReactorDetachConn(APoller, Ctx);
    Exit;
  end;
  { F2：可读事件进入数（每唤醒摊帧数 = Frames/Wakeups 分母）。 }
  StatsMu.Acquire;
  try
    Inc(GF2Wakeups);
  finally
    StatsMu.Release;
  end;
  repeat
    try
      R := Ctx^.Rt.TryRead(Chunk, SizeOf(Chunk), N);
    except
      on E: TObject do
      begin
        ReactorDetachConn(APoller, Ctx);
        Exit;
      end;
    end;
    if R = tsiorClosed then
    begin
      ReactorDetachConn(APoller, Ctx);
      Exit;
    end;
    if (R = tsiorWouldBlock) or (N = 0) then
      Break;
    { F2：实读字节和（读吞吐 B/s 分子）。 }
    StatsMu.Acquire;
    try
      Inc(GF2ReadBytes, Int64(N));
    finally
      StatsMu.Release;
    end;
    Ctx^.LastSeenMs := GetTickCount64;
    Ctx^.Buf := Ctx^.Buf + Copy(PAnsiChar(@Chunk[0]), 1, N);
    { M14: 同端口 HTTP 首包直判——首读即含完整请求行且为 HTTP 动词时，
      本连接转 HTTP（prefix 重放进 H1 transport），不再走 LSP 成帧。
      判据只看首包（Ctx^.Pos=1 且 Buf 为空时的一次），后续包不重判；
      非 HTTP 首包才进 LSP 帧。reactor 单线程内判定，无锁。 }
    if (Ctx^.Pos = 1) and (Length(Ctx^.Buf) >= 4) and (Ctx^.HttpRouter <> nil) then
    begin
      if HttpPrefixIsMethod(Ctx^.Buf) then
      begin
        ReactorDetachToHttp(APoller, Ctx, Pool);
        Exit;
      end;
      Ctx^.HttpRouter := nil;
    end;
    repeat
      Fatal := False;
      if not TryReadFrame(Ctx^.Buf, Ctx^.Pos, Payload, Fatal) then
      begin
        if Fatal then
        begin
          ReactorDetachConn(APoller, Ctx);
          Exit;
        end;
        Break;
      end;
      StatsMu.Acquire;
      try
        Inc(GReactorFrames);
      finally
        StatsMu.Release;
      end;
      { C5 缺陷 B：帧入每连接有界 Inbox；空闲→活动跃迁时提交唯一 drain
        任务（有 drain 在跑则只入队，由该任务继续取，保证同连接 FIFO）。
        Inbox 满（慢消费）→ shed 该连接（关连接 + 计数），防无限堆积。
        shed 的摘除在锁外做（DetachConn 会再取同一把 Mu）。
        F5：非阻塞 TryEnqueue——旧 Enqueue 在满时阻塞调用方，reactor 持
        Mu 调它即与 drain 取帧互锁、单线程全局停顿；满则 shed 分支此前
        不可达。 }
      D := Ctx^.Drain;
      Submit := False;
      Shed := False;
      Refused := False;
      D^.Mu.Acquire;
      try
        if not D^.Inbox.TryEnqueue(Payload) then
        begin
          StatsMu.Acquire;
          try
            Inc(GShedInbox);
          finally
            StatsMu.Release;
          end;
          Shed := True;
        end
        else if not D^.Active then
        begin
          D^.Active := True;
          Inc(D^.Refs);         { 已持 D^.Mu：直接 +1（与 Active 跃迁同一临界区） }
          { C5-A 竞态修复：Server 在飞 +1 必须在「提交 drain」时刻做（与 drain
            引用同一次跃迁），不能等 drain 任务起跑再 Retain——否则连接若在
            「已提交未起跑」窗口被摘除，FreeDeferred 见无在飞会当场释放 Server，
            drain 任务随后对已释放实例调 Retain → 访问违规（bench 256 并发
            实测暴露）。 }
          D^.Server.RetainInFlight;
          Submit := True;
          { F2：drain 提交数 + 在飞峰值（分发上限口径）。D^.Refs 在 Mu 内，
            此处读峰值需同锁——Refs 含 reactor 持有 1 份，故在飞 = Refs-1。 }
          StatsMu.Acquire;
          try
            { H-B：先问许可——dispatch 池已 Shutdown 时提交必丢，此前丢后
              Active 卡 True + Refs/在飞泄漏（摘除等在飞归零即挂死）。
              拒收即就地回滚（同临界区：Active 复位 + 引用归还 + 在飞归还，
              DrainRefused 计数；不碰 Submitted/Active 口径）。
              帧留 Inbox，随后的 DetachAll/DetachConn 收尾（连接本就去摘）。
              持 D^.Mu 进 StatsMu（与 F2 块同序，无新锁序）；Dec 不调
              DrainRefRelease（它再取 D^.Mu，持锁重入即死锁）。 }
            if GShutdownPhase < psDispatchDone then
            begin
              Inc(GF2DrainSubmitted);
              Inc(GF2DrainActive);
              if GF2DrainActive > GF2DrainActivePeak then
                GF2DrainActivePeak := GF2DrainActive;
            end
            else
            begin
              D^.Active := False;
              Dec(D^.Refs);
              D^.Server.ReleaseInFlight;
              { 同锁内直记（调 ReactorStatDrainRefused 会重入 StatsMu 即死锁；
                计数语义与该过程一致，门测走过程断言）。 }
              Inc(GF2DrainRefused);
              Submit := False;
              Refused := True;
            end;
          finally
            StatsMu.Release;
          end;
        end;
      finally
        D^.Mu.Release;
      end;
      if Shed then
      begin
        ReactorDetachConn(APoller, Ctx);
        Exit;
      end;
      if (not Refused) and Submit then
        Pool.SubmitDirect(D, @ReactorDrainProc);
    until False;
    { BUF：消费即压实读前缀（长连接已消费字节无界涨内存；阈值外只追加，
      阈值内一次前移，余量恒为未成帧残片）。 }
    if (Ctx^.Pos > 1) and (Ctx^.Pos > REACTOR_BUF_COMPACT_AT) then
    begin
      Ctx^.Buf := Copy(Ctx^.Buf, Ctx^.Pos, Length(Ctx^.Buf) - Ctx^.Pos + 1);
      Ctx^.Pos := 1;
      StatsMu.Acquire;
      try
        Inc(GF2BufCompacted);
      finally
        StatsMu.Release;
      end;
    end;
  until False;
end;

procedure DaemonPidWrite(const APath: string);
begin
  if APath = '' then
    Exit;
  try
    WriteFileText(APath, IntToStr(CurrentPid) + #10,
      PermOwnerRead or PermOwnerWrite);
  except
    { PID 文件是运维提示，不挡 daemon 启动（LR-28 best-effort）。 }
  end;
end;

procedure DaemonPidRemove(const APath: string);
begin
  if APath = '' then
    Exit;
  try
    DeleteFile(APath);
  except
  end;
end;

procedure RunAgentDaemon(const AHome, AAddr: string; const APort: UInt16;
  const AAuthToken: string; const ACfg: TConfig;
  const AToolsEnabled: Boolean; const ATenant: string);
var
  L: ITcpListener;
  PidPath: string;
begin
  L := TcpListen(AAddr, APort);
  { LR-28：打印实际监听地址。APort=0 时由内核分配，daemon 运维需要可复制的
    真值（F-26）；stdout 留给协议/命令输出，启动日志走 stderr。 }
  WriteLn(StdErr, 'code888 daemon listening on ' + L.LocalAddr.ToString);
  PidPath := DiscoverDefaultPidPath(AHome);
  DaemonPidWrite(PidPath);
  { P0-2 出站移交收窄：AHubUrl/AHubTicket 死参删除（daemon 不拨号，无消费者）；
    段统计租户由 ATenant 直注（CLI 经 exit-3 门恒 ''；facade 注入仅此一路，
    不再读 flag/env 回退链）。 }
  { M14-L5-⑤ G-G11 线程模型：现行恒 '' 单值无竞态；hub 恢复透传时转值参
    快照（如 RecordDaemonShedTenant 先例），不加锁；FTenant 归属连接实例，
    跨连接不共享写。 }
  { M14-L5-⑤：段统计租户随 ATenant 落定（恒记，供本地去重统计）。 }
  GDaemonStatTenant := RelayNormalizeTenant(ATenant);
  GDaemonLocalTransport := False;
  try
    ServeAcceptLoop(L, AHome, AAuthToken, ACfg, AToolsEnabled);
  finally
    DaemonPidRemove(PidPath);
  end;
end;

procedure RunAgentDaemonUds(const AHome, AUdsPath: string;
  const AAuthToken: string; const ACfg: TConfig;
  const AToolsEnabled: Boolean; const ATenant: string);
var
  L: ITcpListener;
  PidPath: string;
begin
  L := UnixListen(AUdsPath);
  WriteLn(StdErr, 'code888 daemon listening on uds ' + AUdsPath);
  PidPath := DiscoverDefaultPidPath(AHome);
  DaemonPidWrite(PidPath);
  { P0-2 出站移交收窄（同 TCP 入口）：死参删除，`ATenant→GDaemonStatTenant`
    直注保留；link 专属装配与 `RelayLinkStart/Stop` 退役。 }
  { M14-L5-⑤：段统计租户随 ATenant 落定（恒记，供本地去重统计）。 }
  GDaemonStatTenant := RelayNormalizeTenant(ATenant);
  GDaemonLocalTransport := True;
  try
    ServeAcceptLoop(L, AHome, AAuthToken, ACfg, AToolsEnabled);
  finally
    DaemonPidRemove(PidPath);
    { LR-28：UDS 文件归 daemon 生命周期——Close 不保证 unlink（core 语义），
      残留会让下一次同路径启动/客户端探活误判。只删自己刚监听的路径。 }
    try
      if Exists(AUdsPath) then
        DeleteFile(AUdsPath);
    except
    end;
  end;
end;

initialization
  { TurnWaitMu eager 初始化（沿 sched.pas/flock.pas 模式）：mutex 进程生命期；
    原锁外 nil 检查懒分支在并发首触下可双建而泄漏其一，此处无懒分支故零竞态；
    锁序/调用点不动。 }
  GTurnWaitMu := Mutex;

finalization
  GTurnWaitMu := nil;

end.
