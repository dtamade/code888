unit code888.runtime.sched;

{**
 * runtime 调度策略簇（D37 冻结 + E1/E4 执行接线）。
 * 全局准入 + 分资源通道：agent 数量只决定队列深度，不决定线程数。
 * 拒绝模型是每个 agent 配一个 OS 线程（50 agent 即 50 线程起步，
 * 栈内存/上下文切换/调度竞争随并发线性增长）。
 * 纯决策（run/queue/reject）见 SchedDecide；有状态准入见 TSchedGate
 * （E1：mutex + condvar + 排队/拒绝/取消/峰值；调用方建池前准入，
 * 排队者不占执行线程）。成员线程永不重入本门（深度 1 禁孙代嵌套），
 * 门互斥为叶锁（等待时不持其他锁），无死锁环。
 * 对照 grok-build admission（借排队/拒绝双模，拒无界队列）
 * + opencode 调用点配额（借分通道上限）+ codex 阻塞池隔离思想。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.sync,
  nextpas.core.thread.intf,
  code888.protocol.types,
  code888.protocol,
  code888.runtime.pool,
  code888.version;

type
  { 资源通道：agent 旗舰 lane 在首位；文件读/写互斥面、进程执行、
    网络、媒体生成、会话元操作随后 }
  { E4 turn 提交通道（C10）：daemon turn 提交准入专用。枚举追加在末尾，
    既有六通道序数不动（无持久化序数，但 TTest 钉住 ToStr/默认，改序即红）。 }
  TSchedChannel = (scAgent, scFile, scExec, scNet, scMedia, scMeta, scTurn);

  { 准入裁决：运行 / 排队 / 拒绝（fail-closed 具名错误，无静默丢弃） }
  TSchedDecision = (sdRun, sdQueue, sdReject);

  { 单通道上限：运行中帽 + 排队帽 }
  TSchedChannelCaps = record
    MaxRunning: Integer;
    MaxQueued: Integer;
  end;

  { 全局 + 七通道上限（值语义；DefaultSchedLimits 为冻结默认） }
  TSchedLimits = record
    GlobalMaxRunning: Integer;
    GlobalMaxQueued: Integer;
    AgentCaps: TSchedChannelCaps;
    FileCaps: TSchedChannelCaps;
    ExecCaps: TSchedChannelCaps;
    NetCaps: TSchedChannelCaps;
    MediaCaps: TSchedChannelCaps;
    MetaCaps: TSchedChannelCaps;
    TurnCaps: TSchedChannelCaps;
  end;

const
  { D37 冻结默认：全局 16 运行 / 144 排队（2x 典型 8 核，IO 密集超配；
    前景 team 批 8 成员 + 后台 jobs 8 最坏和收敛；队列有界，拒无界队列）。
    排队 144（C10 由 64 上调）：判定序全局优先，任一通道的排队都同时占全局
    排队位，故全局排队必须装下最深的单通道排队（turn 128）+ 16 个余量
    （一个全局运行值得头，其他通道在 turn lane 占满时仍可排队）。
    上调不影响既有通道：agent 42 排等所有既有行为远小于新帽（门测照旧）。 }
  kSchedGlobalMaxRunning = 16;
  kSchedGlobalMaxQueued = 144;
  { agent 通道 8/48（旗舰 lane：单批 8 全跑，与 kTeamMaxMembers 同值；
    50 agents 进 8 跑 + 42 排；后台 jobs 同 lane，前景饱和时排队） }
  kSchedAgentMaxRunning = 8;
  kSchedAgentMaxQueued = 48;
  { 文件通道 8/32（opencode 文件指令 8 前例；既有只读并行延续） }
  kSchedFileMaxRunning = 8;
  kSchedFileMaxQueued = 32;
  { 执行通道 4/16（重进程从严；直接 Exec 本就 turn 内串行，cap 为跨会话背stop） }
  kSchedExecMaxRunning = 4;
  kSchedExecMaxQueued = 16;
  { 网络通道 4/16（opencode 远端拉取 4 前例） }
  kSchedNetMaxRunning = 4;
  kSchedNetMaxQueued = 16;
  { 媒体通道 2/8（生成网关稀缺，单提供方） }
  kSchedMediaMaxRunning = 2;
  kSchedMediaMaxQueued = 8;
  { 元操作通道 8/48（L6 codeServer888 §6b 修订刀：与 agent lane 对齐；
    C3 瞬时准入在 turn 洪泛下被排队误伤成 shed 风暴，见 TestTurnSubmitShed） }
  kSchedMetaMaxRunning = 8;
  kSchedMetaMaxQueued = 48;
  { turn 提交通道（E4/C10：运行位 = 门侧准入上限 = version 护栏
    CODE888_TURN_POOL_CAP（池侧 worker 按需启动，0=自适应；
    门限流在先，池扩容在后；T2 单源：改任一处门测即红）；
    排队 128 = C9 最大档 TIER_B 整档可候：8+128=136 ≥ 128，C9 两档零拒绝；
    超出（洪泛）具名 shed，可重试。排队是深度不是线程——线程恒 8。）
    单源口径（D 章 T2）：运行位恒等于 version 护栏 CODE888_TURN_POOL_CAP，
    daemon 建 turn 池取同一常量（TurnPoolCapEffective），改任一处门测即红
    （TestTurnPoolCapSingleSource + daemon C10 洪泛）。 }
  kSchedTurnMaxRunning = CODE888_TURN_POOL_CAP;
  kSchedTurnMaxQueued = 128;
  { turn 准入有界等待（E4：sdQueue 后 Enter 的超时。grok admission 同形
    3s 有界等待 + 具名拒绝；本值取 30s：C9 TIER_B 档排空约 136/8×0.2≈3.4s，
    30s 是 8 倍余量，远小于档 deadline 60s。超时具名 shed，无队列残留。） }
  kSchedTurnEnterTimeoutMs = 30000;
  { R825 尾文面单源（SchedCapStateTail 裸二腿 + SchedExecAdmitReason 前缀形
    二腿共 'sched limit reached'；SchedCapStateTail 三处 + SchedExecAdmitReason
    一处共 'sched queue full: ' 前缀四腿；改词须多改；两叶常量唯一文本环，
    门测同词钉住）。 }
  kSchedLimitReachedText = 'sched limit reached';
  kSchedQueueFullPrefix = 'sched queue full: ';

{ 冻结默认（值拷贝返回，调用方按需覆盖单字段调优） }
function DefaultSchedLimits: TSchedLimits;

{ 限额归一（T8：运行帽 <=0 即钳 1——限额可调不可关，防误配锁死/放开；
  排队帽 <0 即钳 0（0=不等位直拒，为合法严格档）。Create/SetLimits 唯一入口。 }
function NormalizeSchedLimits(const ALimits: TSchedLimits): TSchedLimits;

{ 通道上限取用（纯函数，无分支遗漏） }
function SchedChannelCapsOf(const ALimits: TSchedLimits;
  AChannel: TSchedChannel): TSchedChannelCaps;

{ 工具归通道：名例外优先（run_agent 进 agent 旗舰 lane，
  image_generate 进媒体）+ SideEffect 主判 + class 回落
 （seFilesystem=文件，seProcess=执行，seNetwork=网络，
  seSessionMeta/seNone=元操作），永不抛 }
{ E-T6：未知回落单源（未知工具/未知 lane 一律 fail-closed 落 file；
  SchedChannelOf 默认分支与 ToolLaneToChannel else 分支同调本函数，行为等值）。 }
function SchedUnknownChannelFallback: TSchedChannel; inline;
function SchedChannelOf(const AToolName: string; AClass: TPermissionClass;
  ASide: TSideEffect): TSchedChannel;

{ D2-T4b：protocol 显式 lane → 调度通道 1:1 翻译（哑映射，非启发；
  tlInherit 无通道含义，调用方须先分支，误传即 scFile fail-closed）。 }
function ToolLaneToChannel(ALane: TToolLane): TSchedChannel;

{ D2-T4b：真身优先解析（注册表显式 lane 为首选，tlInherit 回落启发；
  未知工具 fail-closed 落 file 语义不变）。生产唯一通道入口为
  filelane Acquire；启发函数保留供回落与旧断言。 }
function SchedChannelOfSpec(const ASpec: TToolSpec): TSchedChannel;

{ 准入决策（纯函数）：
  running/queued 为调用方传入的实时计数；ASamePathBusy=True 时同路径
  串行（写互斥面，排队不等运行槽）。
  判定序：同路径忙 → 排队/拒绝；全局满 → 排队/拒绝；
  通道满 → 排队/拒绝；否则运行。队列满即拒绝（fail-closed）。 }
function SchedDecide(const ALimits: TSchedLimits; AChannel: TSchedChannel;
  ARunningGlobal, AQueuedGlobal, ARunningChannel, AQueuedChannel: Integer;
  ASamePathBusy: Boolean): TSchedDecision;

{ 拒绝原因具名（调用方落 tool_result/error，不静默丢；
  R-G19：纯派生自 SchedCapState，本函数无阈值比较） }
function SchedRejectReason(const ALimits: TSchedLimits;
  AChannel: TSchedChannel; ARunningGlobal, AQueuedGlobal,
  ARunningChannel, AQueuedChannel: Integer;
  ASamePathBusy: Boolean): string;

{ R-G19 帽状态单源枚举（SchedDecide 与 SchedRejectReason 共用）：
  阈值比较只在 SchedCapState 做一次，两调用方只 switch 本枚举，不再重比；
  判定序沿旧 SchedDecide（同路径 > 全局 > 通道），拒因尾逐字沿旧文面
  （`sched queue full…/sched limit reached…`，旧 substring 断言保持绿）。
  scsGlobalQueueChannelFull 为旧 else 回落角：全局运行到帽但队列有位时
  旧 Reason 落到通道检查、通道双满即通道尾——该角由独立态保留，零语义差。 }
type
  TSchedCapState = (scsRun, scsSamePathQueue, scsSamePathFull, scsGlobalQueue,
    scsGlobalFull, scsGlobalQueueChannelFull, scsChannelQueue, scsChannelFull);

{ R-G19：帽状态单源判定（本单元阈值比较唯一位；纯函数）。 }
function SchedCapState(const ALimits: TSchedLimits; AChannel: TSchedChannel;
  ARunningGlobal, AQueuedGlobal, ARunningChannel, AQueuedChannel: Integer;
  ASamePathBusy: Boolean): TSchedCapState;

{ R-G19：帽状态拒因尾（逐字旧文面；调用方只拼前缀 + 本尾）。 }
function SchedCapStateTail(AState: TSchedCapState;
  AChannel: TSchedChannel): string;

const
  { L6 T4（M4）：exec 内存乘法预算占比——并发 exec 配置内存之和
    ≤ RAM×60%，余 40% 给引擎/turn/后台。 }
  kSchedExecRamBudgetPct = 60;

{ L6 T4（M4/R1）：宿主 RAM 字节数（core `os.procinfo.
  ProcessContainerMemLimitBytes` 只读复用；容器未设限/未知时 ≤0，
  调用方守旧走计数帽，不新造查询）。 }
function SchedExecRamBytes: Int64;

{ L6 T4（M4）：exec 内存乘法准入纯函数（O(1)，可直测）。
  预算：(ARunningExec+1)×AMemMb ≤ ARamBytes×60%（除法形，无溢出）。
  AMemMb ≤ 0（未配帽）或 ARamBytes ≤ 0（未知/不限）→ 守旧计数帽
  （running < max → run，否则排队/拒绝；D37 4/16 冻结延续）。
  超预算 → 排队位有余则 sdQueue，否则 sdReject（超限排队再 shed，
  沿 D37 具名 shed）。显帽签名（非 limits 记录形）：门只暴露活帽数值，
  调用方传 D37 冻结常量或注入门活读，不传死默认整份 limits。 }
function SchedExecAdmit(AMaxRunning, AMaxQueued, ARunningExec,
  AQueuedExec: Integer; AMemMb, ARamBytes: Int64): TSchedDecision;

{ L6 T4：准入拒绝具名（调用方落 tool_result/error；放行为空串）。
  E-series T-E1：拒因携带快照（前缀 `sched exec shed:` 稳定，
  后追加 `running=X queued=Y ram=ZMB budget=WMB`）。
  R-G20：纯派生自 SchedExecCapState，本函数无阈值比较。 }
function SchedExecAdmitReason(AMaxRunning, AMaxQueued, ARunningExec,
  AQueuedExec: Integer; AMemMb, ARamBytes: Int64): string;

{ R-G20 exec 帽状态单源枚举（SchedExecAdmit 与 SchedExecAdmitReason 共用）：
  超预算/计数帽比较只在 SchedExecCapState 做一次，两调用方只 switch 本枚举；
  拒因面逐字沿旧文面（`sched exec shed:` 快照 / queue full / limit reached）。 }
type
  TSchedExecCapState = (secsRun, secsOverBudgetQueue, secsOverBudgetReject,
    secsCountQueue, secsCountReject);

{ R-G20：exec 帽状态单源判定（纯函数；除法形无溢出经 SchedExecOverBudget 叶）。 }
function SchedExecCapState(AMaxRunning, AMaxQueued, ARunningExec,
  AQueuedExec: Integer; AMemMb, ARamBytes: Int64): TSchedExecCapState;

{ E-series T-E1：有效内存 MB 单源（0=未配→512 缺省；界内原样；
  界外原样透传由 ToolExec pre-spawn 拒，不在此钳制）。
  委托 config `ExecMemMbResolve` 单源判定（0→512），OOR 透传原值。 }
function SchedExecEffectiveMb(AMemMb: Int64): Int64;

function SchedChannelToStr(AChannel: TSchedChannel): string;
function SchedDecisionToStr(ADecision: TSchedDecision): string;

{ D2-T7：统一拒因前缀单源（调用点只调 Reason 函数不拼串）。
  前缀稳定在前 `sched shed [code=-32002 retryable=true source=local-d37 channel=<lane>]`，
  后缀沿旧文面（`sched queue full…/sched limit reached…`），旧 substring 断言保持绿。 }
function SchedShedPrefix(AChannel: TSchedChannel): string;

{ G0-4b：shed 载荷共源构造（生产 turn AppendSchedShed 与 jobs
  AppendSchedShedEvent 同调本函数，门测同源；
  纯 JSON 拼装，无门无会话无副作用；waitMs 由调用方传入实测值，
  负值钳零（后台 shed 无门等待实测，传 0 即未等待）。
  键集合冻结：channel/reason/running/queued/peak/waitMs，
  增键另行评审（回放兼容见 D2-T6 注记）。 }
function BuildSchedShedPayload(AChannel: TSchedChannel; const AReason: string;
  ARunning, AQueued, APeak: Integer; AWaitMs: Int64): string;

{ E-T2：peak 载荷并列单源（与 shed 同函数族并列，不复用 shed 函数；
  生产 turn AppendSchedPeakIfAdvanced 唯一调用方，门测同源；
  纯 JSON 拼装，无门无会话无副作用；JsonBuilder 构造，不拼串。
  键集合冻结：channel/peak/running 零新增，不复用 shed 的
  reason/queued/waitMs 键，增键另行评审）。 }
function BuildSchedPeakPayload(AChannel: TSchedChannel;
  APeak, ARunning: Integer): string;

{ R-G16: waitMs 钳零单源（GetTickCount64 差值负值钳零：时钟回拨/起点在未来
  永不为负；门等待三处 + EnterTimed 一处 + payload 一处共用；无 RTL）。 }
function SchedElapsedMs(const AStartTick: QWord): Int64;
function SchedClampWaitMs(AWaitMs: Int64): Int64;

const
  { 门等待节拍 20ms（Leave 广播即时唤醒；取消/超时按节拍收敛） }
  kSchedGateSliceNs = 20000000;

type
  { 有状态准入门（E1）：全局 + 分通道运行/排队计数，mutex 守卫，
    condvar 等待。调用方建池前 Enter，排队者只占队列位不占执行线程；
    Leave 归还运行位并广播。排队粗 FIFO（K79 条件式：仅当运行位已满，
    有等待者时新到者才排队；运行位空闲时新到者仍可直接占运行位——
    排队深度≠运行占用，无 permit 可继承，排队者占的只是「等位」而非
    「运行位」。跨通道排队者不挡本通道运行位（C9 实测：旧条件把跨通道
    排队也计入，致 turn 等待时 meta/其他通道新到者被迫排队，accept shed
    风暴）。TryEnter 只做运行位预占（run 才改计数）。
    路径互斥由上层路径锁负责，本门只管槽位（ASamePathBusy 不进门，
    留纯 SchedDecide 给未来文件 lane）。 }
  TSchedGate = class
  private
    FLimits: TSchedLimits;
    FMu: INativeMutex;
    FCond: ICondVar;
    FRunningGlobal, FQueuedGlobal, FPeakGlobal: Integer;
    FRunning, FQueued, FPeak: array[TSchedChannel] of Integer;
    { D2-T8：失衡归还计数（Leave 下溢钳制时递增，只加不减；生产保持钳制不抛，
      失衡经此计数可观测，drain 后应为 0）。 }
    FUnbalanced: Integer;
    { D2-T6：末次准入等待毫秒（TryEnter 快径即 0；Enter/EnterTimed 实测；
      DiagSchedLiveLine 经此读数进 diag，只加观测不改判定）。 }
    FLastWaitMs: Int64;
    function LockedAdmittable(AChannel: TSchedChannel;
      ACount: Integer): Boolean;
    function LockedQueueFull(AChannel: TSchedChannel;
      ACount: Integer): Boolean;
  public
    constructor Create(const ALimits: TSchedLimits);
    destructor Destroy; override;
    { 限额运行期覆盖（测试/运维；共享默认保持 D37） }
    procedure SetLimits(const ALimits: TSchedLimits);
    function RunningCap(AChannel: TSchedChannel): Integer;
    { Q-series Q-T5 活帽配对读面（与 RunningCap 同锁同源，供调用方取代
      冻结常量——turn/daemon 调用点替换记后继 Q-T5b，本轮只交付读面 + 门测）。
      Enter(<0>) 无限语义保留（deprecate 注记：新代码一律传有界超时，
      无限分支保留仅为后向兼容，后继目标收紧）。 }
    function QueuedCap(AChannel: TSchedChannel): Integer;
    { 非阻塞：可运行即占运行位返回 run；否则 queue/reject，不改计数 }
    function TryEnter(AChannel: TSchedChannel; ACount: Integer;
      out AReason: string): TSchedDecision;
    { 阻塞准入：ATimeoutMs<0=无限；ACancel=nil=不可取消。
      返回 run=已占运行位（调用方须 Leave）；reject=具名原因
      （队列满/超时/取消），无队列残留。 }
    function Enter(AChannel: TSchedChannel; ACount: Integer;
      ATimeoutMs: Int64; ACancel: ICancellationToken;
      out AReason: string): TSchedDecision;
    { 计时准入（T8：与 Enter 同语义，AWaitMs 返回排队等待毫秒数；
      免排队快径即 0。借 grok queue_wait_ms/admission_wait——排队延迟可归因，
      对标 codex dispatch/execution 分段计时；只加观测，不改判定）。 }
    function EnterTimed(AChannel: TSchedChannel; ACount: Integer;
      ATimeoutMs: Int64; ACancel: ICancellationToken;
      out AReason: string; out AWaitMs: Int64): TSchedDecision;
    procedure Leave(AChannel: TSchedChannel; ACount: Integer);
    procedure Snapshot(out ARunningGlobal, AQueuedGlobal,
      APeakGlobal: Integer);
    procedure SnapshotChannel(AChannel: TSchedChannel; out ARunning,
      AQueued, APeak: Integer);
    { D2-T8：失衡归还只读（drain 后应为 0；双释测试断言递增，生产不抛）。 }
    function UnbalancedCount: Integer;
    { D2-T6：末次等待只读（0=快径无排队；>0=排队实测；-1=从未准入？本实现初值 0）。 }
    function LastWaitMs: Int64;
  end;

{ 进程共享默认门（D37 限额；机器资源保护须全局，per-runtime 门拦不住
  跨会话并发；宿主默认返回此实例，测试用自建实例隔离） }
function SharedSchedGate: TSchedGate;

{ X8-T3 exec 槽模板单源（turn 主路 + subagent 嵌套路同调，行为零变）。
  活帽：门存在取 live RunningCap/QueuedCap，nil 守旧冻结常量。
  计数：门存在取 SnapshotChannel 运行/排队快照，nil 即 0/0（等价旧临时门
  新建即释读零——旧两路 nil 门建 D37 默认门只做读槽纯判定并即释，不留实例）。
  PTY 注记：终端 spool（kTermSpoolCap/kTermMaxSessions）不计入本乘法，
  总量账本列后继（X8-G10/G11）。 }
procedure SchedExecSlotCaps(AGate: TSchedGate; out AMaxRunning,
  AMaxQueued: Integer);
procedure SchedExecSlotCounts(AGate: TSchedGate; out ARunning,
  AQueued: Integer);
{ X8-T3 OOM 上报 Mb 单源（判定 IsOomToolError 仍归 tools.errors，hook 触发
  仍归调用方 FireHook，截断序 hook 先于 TruncateToolResult 不变；本函数只定
  Mb：窄路取快照有效值，旧槽无快照走缺省有效值 SchedExecEffectiveMb(0)。 }
function SchedOomHookMb(AUseNarrow: Boolean; ANarrowEffMb: Int64): Int64;
{ X8-T3 OOM 上报单源（turn 主路 + subagent 嵌套路同调，行为零变）：
  判定→hook→截断同一序（判定 IsOomToolError 归 tools.errors，hook 载荷经
  HookPayloadOomKilled 由调用方 FireHook，截断 hook 先于 TruncateToolResult；
  AFire 传接口方法指针在 FPC 下不可作 of-object，故本 helper 只做判定 + Mb，
  调用方按 True 分支 Fire 后 Truncate，顺序由本注记冻结）。
  返回 True = 调用方必须先 Fire oom_killed hook 再 Truncate；AMb 为 hook 载荷 Mb。 }
function SchedOomShouldFire(AOk: Boolean; const AErr: string;
  AUseNarrow: Boolean; ANarrowEffMb: Int64; out AMb: Int64): Boolean;

{ T3 池注册表注入面（team/server 建池单源；默认经表，直建仅建表失败兜底。
  server 三池已进表；team 默认经表）。
  进程共享单例（`initialization` 即建，与 SharedSchedGate 同生命周期语义；
  nil 参数=恢复默认单例；测试自建实例隔离）。 }
function TeamPoolRegistry: TPoolRegistry;
procedure SetTeamPoolRegistry(AReg: TPoolRegistry);

{ Q-series Q-T5 一屏聚合读面（Gate.Snapshot + 指定通道 SnapshotChannel +
  注册表 TPoolSnap 打包一记录，调用方一屏可读；只读传入实例，不建不持有；
  AGate/AReg 任一 nil 即对应段零值 + PoolValid=False，无抛）。 }
type
  TSchedPoolView = record
    RunningGlobal, QueuedGlobal, PeakGlobal: Integer;
    RunningChannel, QueuedChannel, PeakChannel: Integer;
    Pool: TPoolSnap;
    PoolValid: Boolean;
  end;
function SchedPoolSnapshotAll(AGate: TSchedGate; AChannel: TSchedChannel;
  AReg: TPoolRegistry; const APoolName: string): TSchedPoolView;

const
  { 取消 tombstone 有界帽（T8：借 grok CancelRegistry MAX_PENDING_TOMBSTONES；
    单成员/单 team 量级下永不触顶，防单会话无限增长）。 }
  kSchedCancelTombstoneMax = 8192;

type
  { 取消 tombstone（T8：补 Cancel 先于 register 到达窗口。
    借 grok CancelRegistry：per-team 成员下标 → 已取消 + closed 后注册即取消；
    有界 FIFO 逐出最旧，永不无界增长；纯记录，调用方thread-safe由持有方锁守卫）。 }
  TCancelTombstones = record
    Ids: array of string;
    Closed: Boolean;
  end;

procedure TombstoneInit(out ATomb: TCancelTombstones);
{ 记录取消（空 id 即 False；满则逐出最旧后记入，恒有界） }
function TombstoneNoteCancel(var ATomb: TCancelTombstones;
  const AId: string): Boolean;
{ 查询取消（命中或已 Closed 即 True；空 id 恒 False） }
function TombstoneIsCancelled(const ATomb: TCancelTombstones;
  const AId: string): Boolean;
function TombstoneCount(const ATomb: TCancelTombstones): Integer;
{ 关闭注册（此后一切注册即取消；team 一次性 Spawn 语义下安全） }
procedure TombstoneClose(var ATomb: TCancelTombstones);

implementation

uses
  nextpas.core.text.conv,
  nextpas.core.os.procinfo,
  nextpas.core.time,
  nextpas.core.json.builder,
  code888.config,
  code888.tools.errors;

function DefaultSchedLimits: TSchedLimits;
begin
  Result.GlobalMaxRunning := kSchedGlobalMaxRunning;
  Result.GlobalMaxQueued := kSchedGlobalMaxQueued;
  Result.AgentCaps.MaxRunning := kSchedAgentMaxRunning;
  Result.AgentCaps.MaxQueued := kSchedAgentMaxQueued;
  Result.FileCaps.MaxRunning := kSchedFileMaxRunning;
  Result.FileCaps.MaxQueued := kSchedFileMaxQueued;
  Result.ExecCaps.MaxRunning := kSchedExecMaxRunning;
  Result.ExecCaps.MaxQueued := kSchedExecMaxQueued;
  Result.NetCaps.MaxRunning := kSchedNetMaxRunning;
  Result.NetCaps.MaxQueued := kSchedNetMaxQueued;
  Result.MediaCaps.MaxRunning := kSchedMediaMaxRunning;
  Result.MediaCaps.MaxQueued := kSchedMediaMaxQueued;
  Result.MetaCaps.MaxRunning := kSchedMetaMaxRunning;
  Result.MetaCaps.MaxQueued := kSchedMetaMaxQueued;
  Result.TurnCaps.MaxRunning := kSchedTurnMaxRunning;
  Result.TurnCaps.MaxQueued := kSchedTurnMaxQueued;
end;

function ClampRunning(ACap: Integer): Integer;
begin
  if ACap <= 0 then
    Exit(1);
  Result := ACap;
end;

function ClampQueued(ACap: Integer): Integer;
begin
  if ACap < 0 then
    Exit(0);
  Result := ACap;
end;

function NormalizeSchedLimits(const ALimits: TSchedLimits): TSchedLimits;
begin
  Result := ALimits;
  Result.GlobalMaxRunning := ClampRunning(Result.GlobalMaxRunning);
  Result.GlobalMaxQueued := ClampQueued(Result.GlobalMaxQueued);
  Result.AgentCaps.MaxRunning := ClampRunning(Result.AgentCaps.MaxRunning);
  Result.AgentCaps.MaxQueued := ClampQueued(Result.AgentCaps.MaxQueued);
  Result.FileCaps.MaxRunning := ClampRunning(Result.FileCaps.MaxRunning);
  Result.FileCaps.MaxQueued := ClampQueued(Result.FileCaps.MaxQueued);
  Result.ExecCaps.MaxRunning := ClampRunning(Result.ExecCaps.MaxRunning);
  Result.ExecCaps.MaxQueued := ClampQueued(Result.ExecCaps.MaxQueued);
  Result.NetCaps.MaxRunning := ClampRunning(Result.NetCaps.MaxRunning);
  Result.NetCaps.MaxQueued := ClampQueued(Result.NetCaps.MaxQueued);
  Result.MediaCaps.MaxRunning := ClampRunning(Result.MediaCaps.MaxRunning);
  Result.MediaCaps.MaxQueued := ClampQueued(Result.MediaCaps.MaxQueued);
  Result.MetaCaps.MaxRunning := ClampRunning(Result.MetaCaps.MaxRunning);
  Result.MetaCaps.MaxQueued := ClampQueued(Result.MetaCaps.MaxQueued);
  Result.TurnCaps.MaxRunning := ClampRunning(Result.TurnCaps.MaxRunning);
  Result.TurnCaps.MaxQueued := ClampQueued(Result.TurnCaps.MaxQueued);
end;

function SchedChannelCapsOf(const ALimits: TSchedLimits;
  AChannel: TSchedChannel): TSchedChannelCaps;
begin
  { K补刀：同 SchedChannelToStr，else fail-closed 落 file 帽（与
    ToolLaneToChannel 未知 lane 落 scFile 同形，未知通道不放飞）。 }
  case AChannel of
    scAgent: Result := ALimits.AgentCaps;
    scFile: Result := ALimits.FileCaps;
    scExec: Result := ALimits.ExecCaps;
    scNet: Result := ALimits.NetCaps;
    scMedia: Result := ALimits.MediaCaps;
    scMeta: Result := ALimits.MetaCaps;
    scTurn: Result := ALimits.TurnCaps;
  else
    Result := ALimits.FileCaps;
  end;
end;

{ E-T6：未知回落单源实体（哑值 scFile；两处终端默认分支同调此处）。 }
function SchedUnknownChannelFallback: TSchedChannel; inline;
begin
  Result := scFile;
end;

function SchedChannelOf(const AToolName: string; AClass: TPermissionClass;
  ASide: TSideEffect): TSchedChannel;
var
  LName: string;
begin
  { D2-T4：注册表显式 lane 为首选时由调用方经 SchedChannelOfSpec 传入已解析
    真身？本函数保持纯推断回落（名例外 + SideEffect 主判 + class 回落），
    显式一致由门测双源断言（注册表全量 vs 本函数零分歧），未知 fail-closed
    落 file。显式字段以后继 TToolSpec 扩展为准，本轮不增 wire。 }
  LName := LowerCase(Trim(AToolName));
  { 名例外：agent 旗舰 lane 与媒体网关（名稳于 schema，见 tools.media） }
  if LName = 'run_agent' then
    Exit(scAgent);
  if LName = 'image_generate' then
    Exit(scMedia);
  case ASide of
    seFilesystem: ; { 文件通道：落到底部 class 回落，走 scFile }
    seProcess: Exit(scExec);
    seNetwork: Exit(scNet);
    seSessionMeta, seNone: Exit(scMeta);
  end;
  { seFilesystem：读写同文件通道互斥面（同路径串行由 SchedDecide 门控），
    class 只做回落，裁决仍只认 permission（D6） }
  if AClass = pcExec then
    Exit(scExec);
  if AClass = pcNet then
    Exit(scNet);
  if (AClass = pcPure) or (AClass = pcMeta) then
    Exit(scMeta);
  Result := SchedUnknownChannelFallback;
end;

function ToolLaneToChannel(ALane: TToolLane): TSchedChannel;
begin
  case ALane of
    tlAgent: Exit(scAgent);
    tlFile: Exit(scFile);
    tlExec: Exit(scExec);
    tlNet: Exit(scNet);
    tlMedia: Exit(scMedia);
    tlMeta: Exit(scMeta);
  else
    Result := SchedUnknownChannelFallback;
  end;
end;

function SchedChannelOfSpec(const ASpec: TToolSpec): TSchedChannel;
begin
  { D2-T4b：显式 lane 为人工 truth 直接翻译；tlInherit 回落启发
    （与旧 SchedChannelOf 同式），未知 fail-closed 落 file 不变。 }
  if ASpec.Lane <> tlInherit then
    Exit(ToolLaneToChannel(ASpec.Lane));
  Result := SchedChannelOf(ASpec.Name, ASpec.Class_, ASpec.SideEffect);
end;

{ R-G19：帽状态单源判定（阈值比较唯一位；判定序沿旧 SchedDecide：
  同路径忙 → 全局运行到帽 → 通道运行到帽 → 放行；队列满即满态）。 }
function SchedCapState(const ALimits: TSchedLimits; AChannel: TSchedChannel;
  ARunningGlobal, AQueuedGlobal, ARunningChannel, AQueuedChannel: Integer;
  ASamePathBusy: Boolean): TSchedCapState;
var
  Caps: TSchedChannelCaps;
begin
  { 同路径忙：不等运行槽，只争排队位（全局队列位，防单路径饿死全局） }
  if ASamePathBusy then
  begin
    if AQueuedGlobal >= ALimits.GlobalMaxQueued then
      Exit(scsSamePathFull);
    Exit(scsSamePathQueue);
  end;
  if ARunningGlobal >= ALimits.GlobalMaxRunning then
  begin
    if AQueuedGlobal >= ALimits.GlobalMaxQueued then
      Exit(scsGlobalFull);
    Caps := SchedChannelCapsOf(ALimits, AChannel);
    if (ARunningChannel >= Caps.MaxRunning) and
      (AQueuedChannel >= Caps.MaxQueued) then
      Exit(scsGlobalQueueChannelFull);
    Exit(scsGlobalQueue);
  end;
  Caps := SchedChannelCapsOf(ALimits, AChannel);
  if ARunningChannel >= Caps.MaxRunning then
  begin
    if AQueuedChannel >= Caps.MaxQueued then
      Exit(scsChannelFull);
    Exit(scsChannelQueue);
  end;
  Result := scsRun;
end;

{ R-G19：帽状态拒因尾（逐字旧文面；旧 substring 断言保持绿）。 }
function SchedCapStateTail(AState: TSchedCapState;
  AChannel: TSchedChannel): string;
begin
  case AState of
    scsSamePathQueue, scsSamePathFull:
      Result := kSchedQueueFullPrefix + 'same-path busy and global queue full';
    scsGlobalFull:
      Result := kSchedQueueFullPrefix + 'global running and queued at cap';
    scsGlobalQueueChannelFull, scsChannelFull:
      Result := kSchedQueueFullPrefix + 'channel ' + SchedChannelToStr(AChannel) +
        ' running and queued at cap';
    scsRun, scsGlobalQueue, scsChannelQueue:
      Result := kSchedLimitReachedText;
  else
    Result := kSchedLimitReachedText;
  end;
end;

function SchedDecide(const ALimits: TSchedLimits; AChannel: TSchedChannel;
  ARunningGlobal, AQueuedGlobal, ARunningChannel, AQueuedChannel: Integer;
  ASamePathBusy: Boolean): TSchedDecision;
begin
  { R-G19：纯派生，不再重比阈值（排队/拒绝由帽态直定）。 }
  case SchedCapState(ALimits, AChannel, ARunningGlobal, AQueuedGlobal,
    ARunningChannel, AQueuedChannel, ASamePathBusy) of
    scsRun:
      Result := sdRun;
    scsSamePathQueue, scsGlobalQueue, scsGlobalQueueChannelFull,
    scsChannelQueue:
      Result := sdQueue;
    scsSamePathFull, scsGlobalFull, scsChannelFull:
      Result := sdReject;
  else
    Result := sdReject;
  end;
end;

function SchedRejectReason(const ALimits: TSchedLimits;
  AChannel: TSchedChannel; ARunningGlobal, AQueuedGlobal,
  ARunningChannel, AQueuedChannel: Integer;
  ASamePathBusy: Boolean): string;
begin
  { R-G19：纯派生（前缀单源 + 帽态尾，无阈值重比）。 }
  Result := SchedShedPrefix(AChannel) + ' ' + SchedCapStateTail(
    SchedCapState(ALimits, AChannel, ARunningGlobal, AQueuedGlobal,
      ARunningChannel, AQueuedChannel, ASamePathBusy), AChannel);
end;

function SchedChannelToStr(AChannel: TSchedChannel): string;
begin
  { K补刀：穷举 7 通道 + else fail-closed。FPC 对无 else 的 case 不告警，
    未来加通道时落空分支返回未定义串并上传染 shed 前缀与载荷，
    故 else 显式回 'unknown' 而非空串（下游子串断言可定位）。 }
  case AChannel of
    scAgent: Result := 'agent';
    scFile: Result := 'file';
    scExec: Result := 'exec';
    scNet: Result := 'net';
    scMedia: Result := 'media';
    scMeta: Result := 'meta';
    scTurn: Result := 'turn';
  else
    Result := 'unknown';
  end;
end;

function SchedShedPrefix(AChannel: TSchedChannel): string;
begin
  Result := 'sched shed [code=-32002 retryable=true source=local-d37 channel=' +
    SchedChannelToStr(AChannel) + ']';
end;

function BuildSchedShedPayload(AChannel: TSchedChannel; const AReason: string;
  ARunning, AQueued, APeak: Integer; AWaitMs: Int64): string;
var
  B: IJsonBuilder;
begin
  B := JsonBuilder(256);
  B.BeginObject;
  B.Key('channel'); B.Str(SchedChannelToStr(AChannel));
  B.Key('reason'); B.Str(AReason);
  B.Key('running'); B.Int(ARunning);
  B.Key('queued'); B.Int(AQueued);
  B.Key('peak'); B.Int(APeak);
  B.Key('waitMs'); B.Int(SchedClampWaitMs(AWaitMs));
  B.EndObject;
  Result := B.ToString;
end;

{ E-T2：peak 并列单源实体（与 shed 同单元并列，不复用 shed 函数；
  键序沿 turn 旧内联 channel/peak/running，载荷逐字节一致）。 }
function BuildSchedPeakPayload(AChannel: TSchedChannel;
  APeak, ARunning: Integer): string;
var
  B: IJsonBuilder;
begin
  B := JsonBuilder(128);
  B.BeginObject;
  B.Key('channel'); B.Str(SchedChannelToStr(AChannel));
  B.Key('peak'); B.Int(APeak);
  B.Key('running'); B.Int(ARunning);
  B.EndObject;
  Result := B.ToString;
end;

{ R-G16: waitMs 钳零单源实体（无符号差转有符号后负值钳零，与旧五处内联同语义）。 }
function SchedElapsedMs(const AStartTick: QWord): Int64;
begin
  Result := Int64(GetTickCount64 - AStartTick);
  if Result < 0 then
    Result := 0;
end;

function SchedClampWaitMs(AWaitMs: Int64): Int64;
begin
  if AWaitMs < 0 then
    Result := 0
  else
    Result := AWaitMs;
end;

{ L6 T4：超预算纯判定（R-G20 叶：只被 SchedExecCapState 调，
  SchedExecAdmit/Reason 经帽态派生，不直调；除法形无溢出；
  独立自由函数，不经过门实例）。 }
function SchedExecOverBudget(ARunningExec: Integer; AMemMb,
  ARamBytes: Int64): Boolean;
var
  BudgetMb: Int64;
begin
  { AMemMb/ARamBytes 任一 ≤0 由调用方守旧分支处理，此处恒为正。 }
  BudgetMb := (ARamBytes div 1048576) * kSchedExecRamBudgetPct div 100;
  Result := (Int64(ARunningExec) + 1) > (BudgetMb div AMemMb);
end;

function SchedExecRamBytes: Int64;
begin
  Result := ProcessContainerMemLimitBytes;
end;

{ R-G20：exec 帽状态单源判定（阈值比较唯一位；超预算优先，
  预算内/未配帽/未知 RAM 守旧计数帽；队列满即满态）。 }
function SchedExecCapState(AMaxRunning, AMaxQueued, ARunningExec,
  AQueuedExec: Integer; AMemMb, ARamBytes: Int64): TSchedExecCapState;
begin
  if (AMemMb > 0) and (ARamBytes > 0) and
    SchedExecOverBudget(ARunningExec, AMemMb, ARamBytes) then
  begin
    if AQueuedExec >= AMaxQueued then
      Exit(secsOverBudgetReject);
    Exit(secsOverBudgetQueue);
  end;
  { 预算内仍守计数帽（D37 4/16 为硬顶，预算宽松时不放飞）；
    未配帽/未知 RAM 守旧计数帽（D37 冻结延续）。 }
  if ARunningExec < AMaxRunning then
    Exit(secsRun);
  if AQueuedExec >= AMaxQueued then
    Exit(secsCountReject);
  Result := secsCountQueue;
end;

function SchedExecAdmit(AMaxRunning, AMaxQueued, ARunningExec,
  AQueuedExec: Integer; AMemMb, ARamBytes: Int64): TSchedDecision;
begin
  { R-G20：纯派生，不再重比阈值（排队/拒绝由帽态直定）。 }
  case SchedExecCapState(AMaxRunning, AMaxQueued, ARunningExec,
    AQueuedExec, AMemMb, ARamBytes) of
    secsRun:
      Result := sdRun;
    secsOverBudgetQueue, secsCountQueue:
      Result := sdQueue;
    secsOverBudgetReject, secsCountReject:
      Result := sdReject;
  else
    Result := sdReject;
  end;
end;

function SchedExecAdmitReason(AMaxRunning, AMaxQueued, ARunningExec,
  AQueuedExec: Integer; AMemMb, ARamBytes: Int64): string;
var
  BudgetMb: Int64;
begin
  { R-G20：纯派生（放行空串；超预算快照面 / 队列满尾 / 到帽尾逐字旧文面）。 }
  case SchedExecCapState(AMaxRunning, AMaxQueued, ARunningExec,
    AQueuedExec, AMemMb, ARamBytes) of
    secsRun:
      Result := '';
    secsOverBudgetQueue, secsOverBudgetReject:
    begin
      { E-series T-E1：快照自解释（前缀稳定，前缀后追加 running/queued/ram/budget）。
        D2-T7：统一前缀在前，旧 `sched exec shed:` 文面保留在后。 }
      BudgetMb := (ARamBytes div 1048576) * kSchedExecRamBudgetPct div 100;
      Result := SchedShedPrefix(scExec) +
        ' sched exec shed: (running+1)x' + IntToStr(AMemMb) +
        'MB exceeds RAMx60% (ram=' +
        IntToStr(ARamBytes div 1048576) + 'MB)' +
        ' running=' + IntToStr(ARunningExec) +
        ' queued=' + IntToStr(AQueuedExec) +
        ' ram=' + IntToStr(ARamBytes div 1048576) + 'MB' +
        ' budget=' + IntToStr(BudgetMb) + 'MB';
    end;
    secsCountReject:
      Result := SchedShedPrefix(scExec) + ' ' + kSchedQueueFullPrefix +
        'channel exec running and queued at cap';
    secsCountQueue:
      Result := SchedShedPrefix(scExec) + ' ' + kSchedLimitReachedText +
        ': channel exec at cap';
  else
    Result := SchedShedPrefix(scExec) + ' ' + kSchedLimitReachedText +
      ': channel exec at cap';
  end;
end;

{ E-series T-E1：有效内存 MB 单源（委托 config 纯面；OOR 透传原值）。 }
function SchedExecEffectiveMb(AMemMb: Int64): Int64;
var
  Eff: Int64;
  Ok: Boolean;
begin
  Eff := ExecMemMbResolve(AMemMb, Ok);
  if Ok then
    Exit(Eff);
  Result := AMemMb;
end;

{ ── ToStr ──────────────────────────────────────────────────────────────── }

function SchedDecisionToStr(ADecision: TSchedDecision): string;
begin
  case ADecision of
    sdRun: Result := 'run';
    sdQueue: Result := 'queue';
  else
    Result := 'reject';
  end;
end;

{ ── TSchedGate ──────────────────────────────────────────────────────────── }

constructor TSchedGate.Create(const ALimits: TSchedLimits);
var
  Ch: TSchedChannel;
begin
  inherited Create;
  FLimits := NormalizeSchedLimits(ALimits);
  FMu := Mutex;
  FCond := CondVar;
  FRunningGlobal := 0;
  FQueuedGlobal := 0;
  FPeakGlobal := 0;
  FUnbalanced := 0;
  FLastWaitMs := 0;
  for Ch := Low(TSchedChannel) to High(TSchedChannel) do
  begin
    FRunning[Ch] := 0;
    FQueued[Ch] := 0;
    FPeak[Ch] := 0;
  end;
end;

destructor TSchedGate.Destroy;
begin
  FCond := nil;
  FMu := nil;
  inherited Destroy;
end;

procedure TSchedGate.SetLimits(const ALimits: TSchedLimits);
begin
  FMu.Acquire;
  try
    FLimits := NormalizeSchedLimits(ALimits);
    FCond.Broadcast;
  finally
    FMu.Release;
  end;
end;

function TSchedGate.RunningCap(AChannel: TSchedChannel): Integer;
begin
  FMu.Acquire;
  try
    Result := SchedChannelCapsOf(FLimits, AChannel).MaxRunning;
  finally
    FMu.Release;
  end;
end;

function TSchedGate.QueuedCap(AChannel: TSchedChannel): Integer;
begin
  FMu.Acquire;
  try
    Result := SchedChannelCapsOf(FLimits, AChannel).MaxQueued;
  finally
    FMu.Release;
  end;
end;

{ ── TSchedGate 内部判定（Locked*） ──────────────────────────────────────── }

function TSchedGate.LockedAdmittable(AChannel: TSchedChannel;
  ACount: Integer): Boolean;
var
  Caps: TSchedChannelCaps;
begin
  Caps := SchedChannelCapsOf(FLimits, AChannel);
  Result := (FRunningGlobal + ACount <= FLimits.GlobalMaxRunning) and
    (FRunning[AChannel] + ACount <= Caps.MaxRunning);
end;

function TSchedGate.LockedQueueFull(AChannel: TSchedChannel;
  ACount: Integer): Boolean;
var
  Caps: TSchedChannelCaps;
begin
  Caps := SchedChannelCapsOf(FLimits, AChannel);
  Result := (FQueuedGlobal + ACount > FLimits.GlobalMaxQueued) or
    (FQueued[AChannel] + ACount > Caps.MaxQueued);
end;

function TSchedGate.TryEnter(AChannel: TSchedChannel; ACount: Integer;
  out AReason: string): TSchedDecision;
var
  D: TSchedDecision;
begin
  AReason := '';
  if ACount <= 0 then
    ACount := 1;
  FMu.Acquire;
  try
    { D2-T6：非阻塞快径等待恒 0（只加观测，不改判定）。 }
    FLastWaitMs := 0;
    { 粗 FIFO：有等待者时新到者排队，不抢运行位。
      K79：排队者只挡同通道与全局排队位已满的方向——运行位空闲时新到者
      仍可直接占运行位（排队深度≠运行占用，无 permit 可继承，排队者占的
      只是「等位」而非「运行位」）。旧条件把跨通道的排队也计入，导致 turn
      等待时 meta/其他通道的新到者被迫排队（C9 实测 accept shed 风暴）。 }
    if ((FQueuedGlobal > 0) and (FRunningGlobal >= FLimits.GlobalMaxRunning)) or
       ((FQueued[AChannel] > 0) and
        (FRunning[AChannel] >= SchedChannelCapsOf(FLimits, AChannel).MaxRunning)) then
    begin
      if LockedQueueFull(AChannel, ACount) then
      begin
        AReason := SchedRejectReason(FLimits, AChannel, FRunningGlobal,
          FQueuedGlobal, FRunning[AChannel], FQueued[AChannel], False);
        Exit(sdReject);
      end;
      Exit(sdQueue);
    end;
    D := SchedDecide(FLimits, AChannel, FRunningGlobal, FQueuedGlobal,
      FRunning[AChannel], FQueued[AChannel], False);
    if D <> sdRun then
    begin
      if D = sdReject then
        AReason := SchedRejectReason(FLimits, AChannel, FRunningGlobal,
          FQueuedGlobal, FRunning[AChannel], FQueued[AChannel], False);
      Exit(D);
    end;
    Inc(FRunningGlobal, ACount);
    Inc(FRunning[AChannel], ACount);
    if FRunningGlobal > FPeakGlobal then
      FPeakGlobal := FRunningGlobal;
    if FRunning[AChannel] > FPeak[AChannel] then
      FPeak[AChannel] := FRunning[AChannel];
    Result := sdRun;
  finally
    FMu.Release;
  end;
end;

function TSchedGate.Enter(AChannel: TSchedChannel; ACount: Integer;
  ATimeoutMs: Int64; ACancel: ICancellationToken;
  out AReason: string): TSchedDecision;
var
  D: TSchedDecision;
  StartTick: UInt64;
begin
  AReason := '';
  if ACount <= 0 then
    ACount := 1;
  FMu.Acquire;
  try
    { 免排队快径：运行槽位够，直接占位返回（K79：排队深度≠运行占用，
      跨通道排队者不挡本通道运行位，见 TryEnter 同注记）。 }
    D := SchedDecide(FLimits, AChannel, FRunningGlobal, FQueuedGlobal,
      FRunning[AChannel], FQueued[AChannel], False);
    if D = sdRun then
    begin
      Inc(FRunningGlobal, ACount);
      Inc(FRunning[AChannel], ACount);
      if FRunningGlobal > FPeakGlobal then
        FPeakGlobal := FRunningGlobal;
      if FRunning[AChannel] > FPeak[AChannel] then
        FPeak[AChannel] := FRunning[AChannel];
      FLastWaitMs := 0;
      Exit(sdRun);
    end;
    if D = sdReject then
    begin
      AReason := SchedRejectReason(FLimits, AChannel, FRunningGlobal,
        FQueuedGlobal, FRunning[AChannel], FQueued[AChannel], False);
      FLastWaitMs := 0;
      Exit(sdReject);
    end;
    if LockedQueueFull(AChannel, ACount) then
    begin
      AReason := SchedRejectReason(FLimits, AChannel, FRunningGlobal,
        FQueuedGlobal, FRunning[AChannel], FQueued[AChannel], False);
      FLastWaitMs := 0;
      Exit(sdReject);
    end;
    { 入队等待（只占队列位，不占执行线程） }
    Inc(FQueuedGlobal, ACount);
    Inc(FQueued[AChannel], ACount);
    try
      StartTick := GetTickCount64;
      while True do
      begin
        if (ACancel <> nil) and ACancel.IsCancelled then
        begin
          AReason := 'sched cancelled while queued';
          Break;
        end;
        if (ATimeoutMs >= 0) and
          (GetTickCount64 - StartTick >= UInt64(ATimeoutMs)) then
        begin
          AReason := 'sched queue timeout';
          Break;
        end;
        if LockedAdmittable(AChannel, ACount) then
        begin
          Dec(FQueuedGlobal, ACount);
          Dec(FQueued[AChannel], ACount);
          Inc(FRunningGlobal, ACount);
          Inc(FRunning[AChannel], ACount);
          if FRunningGlobal > FPeakGlobal then
            FPeakGlobal := FRunningGlobal;
          if FRunning[AChannel] > FPeak[AChannel] then
            FPeak[AChannel] := FRunning[AChannel];
          FLastWaitMs := SchedElapsedMs(StartTick);
          Exit(sdRun);
        end;
        { 原子释锁睡眠：Leave 广播即时唤醒，超时节拍兜底轮询取消/超时 }
        FCond.WaitTimeout(FMu, kSchedGateSliceNs);
      end;
      Dec(FQueuedGlobal, ACount);
      Dec(FQueued[AChannel], ACount);
      { 队列位释放顺带唤醒他人（接入者退出也可能让出排队空间） }
      FCond.Broadcast;
      FLastWaitMs := SchedElapsedMs(StartTick);
      Result := sdReject;
    except
      Dec(FQueuedGlobal, ACount);
      Dec(FQueued[AChannel], ACount);
      FCond.Broadcast;
      FLastWaitMs := SchedElapsedMs(StartTick);
      raise;
    end;
  finally
    FMu.Release;
  end;
end;

function TSchedGate.EnterTimed(AChannel: TSchedChannel; ACount: Integer;
  ATimeoutMs: Int64; ACancel: ICancellationToken;
  out AReason: string; out AWaitMs: Int64): TSchedDecision;
var
  StartTick: UInt64;
begin
  StartTick := GetTickCount64;
  Result := Enter(AChannel, ACount, ATimeoutMs, ACancel, AReason);
  AWaitMs := SchedElapsedMs(StartTick);
end;

procedure TSchedGate.Leave(AChannel: TSchedChannel; ACount: Integer);
var
  Under: Boolean;
begin
  if ACount <= 0 then
    ACount := 1;
  FMu.Acquire;
  try
    Under := False;
    Dec(FRunningGlobal, ACount);
    if FRunningGlobal < 0 then
    begin
      FRunningGlobal := 0;
      Under := True;
    end;
    Dec(FRunning[AChannel], ACount);
    if FRunning[AChannel] < 0 then
    begin
      FRunning[AChannel] := 0;
      Under := True;
    end;
    { D2-T8：生产保持钳制不抛，失衡一次记一（drain 后应为 0）。 }
    if Under then
      Inc(FUnbalanced);
    FCond.Broadcast;
  finally
    FMu.Release;
  end;
end;

procedure TSchedGate.Snapshot(out ARunningGlobal, AQueuedGlobal,
  APeakGlobal: Integer);
begin
  FMu.Acquire;
  try
    ARunningGlobal := FRunningGlobal;
    AQueuedGlobal := FQueuedGlobal;
    APeakGlobal := FPeakGlobal;
  finally
    FMu.Release;
  end;
end;

procedure TSchedGate.SnapshotChannel(AChannel: TSchedChannel; out ARunning,
  AQueued, APeak: Integer);
begin
  FMu.Acquire;
  try
    ARunning := FRunning[AChannel];
    AQueued := FQueued[AChannel];
    APeak := FPeak[AChannel];
  finally
    FMu.Release;
  end;
end;

function TSchedGate.UnbalancedCount: Integer;
begin
  FMu.Acquire;
  try
    Result := FUnbalanced;
  finally
    FMu.Release;
  end;
end;

function TSchedGate.LastWaitMs: Int64;
begin
  FMu.Acquire;
  try
    Result := FLastWaitMs;
  finally
    FMu.Release;
  end;
end;

var
  GSharedGate: TSchedGate = nil;
  GTeamPoolReg: TPoolRegistry = nil;
  GTeamPoolDefault: TPoolRegistry = nil;

function SharedSchedGate: TSchedGate;
begin
  Result := GSharedGate;
end;

{ X8-T3：exec 槽活帽/计数/OOM-Mb 单源实现（纯函数，无 IO 无锁；门方法自锁）。 }
procedure SchedExecSlotCaps(AGate: TSchedGate; out AMaxRunning,
  AMaxQueued: Integer);
begin
  if AGate <> nil then
  begin
    AMaxRunning := AGate.RunningCap(scExec);
    AMaxQueued := AGate.QueuedCap(scExec);
  end
  else
  begin
    AMaxRunning := kSchedExecMaxRunning;
    AMaxQueued := kSchedExecMaxQueued;
  end;
end;

procedure SchedExecSlotCounts(AGate: TSchedGate; out ARunning,
  AQueued: Integer);
var
  LPeak: Integer;
begin
  if AGate <> nil then
    AGate.SnapshotChannel(scExec, ARunning, AQueued, LPeak)
  else
  begin
    { 等价旧临时门新建即释读零（旧两路 nil 门建 D37 默认门只做读槽纯判定
      并即释，不留实例）；PTY spool 不计入本乘法（X8-G11）。 }
    ARunning := 0;
    AQueued := 0;
  end;
end;

function SchedOomHookMb(AUseNarrow: Boolean; ANarrowEffMb: Int64): Int64;
begin
  if AUseNarrow then
    Result := ANarrowEffMb
  else
    Result := SchedExecEffectiveMb(0);
end;

function SchedOomShouldFire(AOk: Boolean; const AErr: string;
  AUseNarrow: Boolean; ANarrowEffMb: Int64; out AMb: Int64): Boolean;
begin
  AMb := SchedOomHookMb(AUseNarrow, ANarrowEffMb);
  Result := (not AOk) and IsOomToolError(AErr);
end;

function TeamPoolRegistry: TPoolRegistry;
begin
  { Q-series Q-T2 默认共享单例（补刀 B2 后为 initialization 即建，此处无懒分支）：
    无显式覆盖即默认实例，team 默认经表；显式覆盖（SetTeamPoolRegistry 非 nil）优先。
    setter 永不释放调用方对象（调用方持有注入实例所有权，见 test_team 用法）；
    默认单例由本单元持有，finalization 释放。 }
  if GTeamPoolReg <> nil then
    Exit(GTeamPoolReg);
  { 补刀：默认单例 initialization 即建（构造仅 mutex + 空数组），此处无懒分支，
    故并发建 team 永不见 nil、无双建竞态（此前懒分支两线程可各建一表，
    一表泄漏且 team 分裂两表，池共享名存实亡）。 }
  Result := GTeamPoolDefault;
end;

procedure SetTeamPoolRegistry(AReg: TPoolRegistry);
begin
  { nil = 清除覆盖恢复默认（不释放任何实例：注入实例归调用方释放，
    默认单例归本单元持有；旧“nil 即直建”语义退役，test_team.lpr:570 同步）。 }
  GTeamPoolReg := AReg;
end;

{ ── 取消 tombstone ─────────────────────────────────────────────────────── }

function SchedPoolSnapshotAll(AGate: TSchedGate; AChannel: TSchedChannel;
  AReg: TPoolRegistry; const APoolName: string): TSchedPoolView;
begin
  Result := Default(TSchedPoolView);
  Result.PoolValid := False;
  if AGate <> nil then
  begin
    AGate.Snapshot(Result.RunningGlobal, Result.QueuedGlobal, Result.PeakGlobal);
    AGate.SnapshotChannel(AChannel, Result.RunningChannel, Result.QueuedChannel,
      Result.PeakChannel);
  end;
  if (AReg <> nil) and (APoolName <> '') then
  begin
    AReg.Snapshot(APoolName, Result.Pool);
    Result.PoolValid := Result.Pool.MaxWorkers > 0;
  end;
end;

procedure TombstoneInit(out ATomb: TCancelTombstones);
begin
  ATomb := Default(TCancelTombstones);
end;

function TombstoneNoteCancel(var ATomb: TCancelTombstones;
  const AId: string): Boolean;
var
  I: Integer;
begin
  if AId = '' then
    Exit(False);
  for I := 0 to High(ATomb.Ids) do
    if ATomb.Ids[I] = AId then
      Exit(True);
  if Length(ATomb.Ids) >= kSchedCancelTombstoneMax then
  begin
    { 有界 FIFO：逐出最旧，恒不超帽 }
    for I := 1 to High(ATomb.Ids) do
      ATomb.Ids[I - 1] := ATomb.Ids[I];
    ATomb.Ids[High(ATomb.Ids)] := AId;
    Exit(True);
  end;
  SetLength(ATomb.Ids, Length(ATomb.Ids) + 1);
  ATomb.Ids[High(ATomb.Ids)] := AId;
  Result := True;
end;

function TombstoneIsCancelled(const ATomb: TCancelTombstones;
  const AId: string): Boolean;
var
  I: Integer;
begin
  if AId = '' then
    Exit(False);
  if ATomb.Closed then
    Exit(True);
  for I := 0 to High(ATomb.Ids) do
    if ATomb.Ids[I] = AId then
      Exit(True);
  Result := False;
end;

function TombstoneCount(const ATomb: TCancelTombstones): Integer;
begin
  Result := Length(ATomb.Ids);
end;

procedure TombstoneClose(var ATomb: TCancelTombstones);
begin
  ATomb.Closed := True;
end;

initialization
  GSharedGate := TSchedGate.Create(DefaultSchedLimits);
  GTeamPoolDefault := TPoolRegistry.Create;

finalization
  GTeamPoolDefault.Free;
  GSharedGate.Free;

end.
