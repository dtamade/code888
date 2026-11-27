unit code888.runtime.subagent;
{**
 * M8 ④ 子代理控制面与编排簇（刀 77 第一片登记簿 + 刀 78 第二片编排迁出）。
 *
 * 刀 78 自 code888.runtime 抽出子代理编排三方法（SubagentResilient /
 * SubagentCompletion / RunSubagentText）。宿主能力经 ISubagentHost 端口
 * 注入——端口由本单元（消费方）定义，宿主（runtime）实现，零反向依赖
 * （对照：opencode TaskPromptOps 窄端口 / codex SessionTask 显式能力束 /
 * grok-build ToolCallContext 调用期取值，见 docs/reference-codebases.md）。
 *
 * per-turn / per-config 可变成员（取消源、确认回调、session 绑定、重试上限）
 * 一律经端口方法调用期解引，不构造期快照。纯簿记部分（登记簿）无 IO、
 * 无线程、不持 session/provider 引用。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.async.cancellation,
  nextpas.core.base,
  nextpas.core.exception,
  nextpas.core.json,
  nextpas.core.json.value,
  nextpas.core.json.types,
  nextpas.core.sync,
  nextpas.core.thread.intf,
  nextpas.core.agent.resilience,
  code888.protocol,
  code888.provider,
  code888.runtime.pool,
  code888.runtime.sched,
  code888.runtime.steer,
  code888.runtime.subagent.seeds,
  code888.tools.base,
  code888.tools.exec,
  code888.workspace.permission,
  code888.hooks;

type
  { turn 旧取消源 → 异步令牌视图（K2.4a：薄包装转发，单源为
    tools.exec.TTurnCancelAdapter；本类仅保构造签名兼容，零自有逻辑。
    语义相对旧实现只增不减：WaitForCancel(0) 由轮询升级为源事件等待）。 }
  TTurnCancelAsyncView = class(TInterfacedObject, IAsyncCancellationToken)
  private
    FInner: IAsyncCancellationToken;
  public
    constructor Create(const ASrc: ICancellationToken);
    procedure Cancel;
    function IsCancelled: Boolean;
    procedure OnCancel(ACallback: TCancelCallback; AContext: Pointer = nil);
    procedure RemoveOnCancel(ACallback: TCancelCallback; AContext: Pointer = nil);
    function TryRemoveOnCancel(ACallback: TCancelCallback;
      AContext: Pointer = nil): Boolean;
    function CreateChildToken: IAsyncCancellationToken;
    procedure DetachFromParent;
    function WaitForCancel(ATimeoutMs: UInt32 = 0): Boolean;
  end;

{ 旧源转异步视图（nil 源/token → nil 令牌；WaitCancelMs 空等价 False 不变） }
function AsyncTurnCancel(const ASource: ICancellationSource): IAsyncCancellationToken;

type
  TSubagentState = (ssRunning, ssDone, ssFailed, ssCancelled);

  { 子代理句柄——值语义（不持 session/provider 引用 = 弱注册表） }
  TSubagentHandle = record
    Id: string;
    Prompt: string;
    State: TSubagentState;
    CreatedTs: string;
    DoneTs: string;
    Output: string;
    Ok: Boolean;
  end;

  { Id 源：宿主对象绑定（运行期经绑定实例解引用） }
  TSubagentIdFn = function(const APrefix: string): string of object;
  { 时钟源：宿主对象绑定 }
  TSubagentNowFn = function: string of object;

  { K71：整轮重试前通知呈现层清直播尾（刀 78 自 runtime 迁入；
    runtime 以同名别名保持公开名不变） }
  TRuntimeRestartCallback = procedure;
  { K72：子代理弹性封装三态——soOk=AAsst 有效；soAbort=取消或瞬态
    （transport 异常/流中断）预算尽（AErr 带因，工具失败出口）；
    soFoldError=确定性 Fold 失败不重试（AErr 带因，tool_result 错误出口，
    主 turn 继续——S32 既有语义保持） }
  TSubagentOutcome = (soOk, soAbort, soFoldError);

  { 纯种子下沉 seeds 叶（本单元仅别名 + inline 转发；实现单源 seeds） }
  TMessageArray = code888.runtime.subagent.seeds.TMessageArray;

  { 子代理编排宿主端口（刀 78）——消费方定义，runtime 实现适配。
    分组：推理 / 重试策略 / 取消 / 事件通知 / 会话资源 / 工具裁决审批 / 预算。
    标注「调用期解引」的方法对应 runtime 内每 turn / 每次配置可变的成员，
    实现侧必须实时读取字段而非缓存 }
  ISubagentHost = interface
    ['{B8C88801-0D22-4F18-9B01-C0DE888F0078}']
    { ── 推理 ── }
    { provider 推理入口（FProvider.ChatCompletion 包装）；调用期解引 provider 绑定.
      两参旧调用保留一轮：经 DefaultCompletionOptions 转发单入口
      SubagentHostChatComplete 三参（支持 ISubagentHostOpts 走 Opts，
      缺席回落本两参形，旧宿主零改动） }
    function ChatComplete(const AMessages: TMessageArray;
      const ATools: TToolSpecArray): ILLMCompletion; deprecated
      'two-param retained one round; forwards via DefaultCompletionOptions to SubagentHostChatComplete';
    { 流排空：deltas 收集 + 观察者回调 + 逐思考窗口计时 }
    procedure DrainObserved(const AComp: ILLMCompletion;
      out ADeltas: specialize TArray<TStreamDelta>;
      out AThinkMsList: TInt64Array);
    { ── 重试策略 ── }
    function ProviderMaxRetries: Integer;
    function ErrorRetryable(const E: ELLMError): Boolean;
    function RetryDelayMs(const E: ELLMError; AAttempt: Integer): Int64;
    function BackoffMs(AAttempt: Integer): Int64;
    { ── 取消 ── }
    { 本 turn 取消源——每 turn 换装，调用期解引 (C1: ICancellationSource 归一，锚 core WaitCancelMs) }
    function TurnCancel: ICancellationSource;
    { cancelled 态判定（状态机已落 cancelled 则 True） }
    function CancelPendingNow: Boolean;
    { ── 事件通知 ── }
    { 流中断整轮重试事件（session_state Inferring，与 AppendRetryEvent 同格式） }
    procedure StreamRetryEvent(const AReason: string; AAttempt, AMax: Integer;
      ADelayMs: Int64);
    { 整轮重启前通知呈现层（nil=不通知）；调用期解引回调槽位 }
    function RestartCallback: TRuntimeRestartCallback;
    { K83：流恢复信号——重试瞬态提示清除（deltas 交付即流已活动；
      子代理路径主 turn 状态不迁移，须显式清防残留） }
    procedure StreamResumed;
    { ── 会话资源 ── }
    { 下一条 assistant 消息 Id（FSession.NextId('msg') 包装）；BindSession
      可重绑，调用期解引 }
    function NextMessageId: string;
    { 会话预算耗尽 or 本 turn 预算命中 }
    function BudgetExhausted: Boolean;
    { ── 工具裁决审批 ── }
    { 全量可见工具（子代理过滤剔 run_agent 在编排侧做） }
    function AllTools: TToolSpecArray;
    { 逐命令权限裁决上下文（git -C 目标 memo 缓存，有 IO） }
    function DecisionContext(const ASpec: TToolSpec;
      const AInput: string): TPermissionContext;
    { per-tool 上下文注入（Exec 超时+沙箱）并返回当前工具上下文快照.
      P1-B2：旧全量签名保留一轮（deprecated 转发语义恒等）；窄切片经下组
      SubagentExecSlice*/SubagentNetSlice* 零拷贝投影（归属：Exec/文件侧→
      TExecCtx，Net 侧→TNetCtx），调用方按工具域取窄片。 }
    function AcquireToolCtx: TToolContext;
    { L6 T2：嵌套窄片快照（env 覆盖经 TRuntimeSubagentHost；fake 宿主无 env，
      投影走 Resolve 缺省并在实现处注释） }
    function AcquireExecCtx: TExecCtx;
    { L6：嵌套窄路 OOM 具名失败观测出口（与 turn 同形 htPostToolUse/kind 'oom_killed'；仅通知不裁决） }
    function FireHook(AType: THookType; const AKind: string;
      const APayload: string): THookFireResult;
    function HasConfirmCallback: Boolean;
    { 确认回调询问；False=回调本身失败。
      F-F always 通道：AAlways=True = 用户显式 always（仅批准有效）。 }
    function ConfirmAsk(const AName, AReason: string;
      out AApproved: Boolean; out AFeedback: string;
      out AAlways: Boolean): Boolean;
    { 审批存储查/写（runtime 持有存储，var 变异经端口包装） }
    function ApprovalCheck(const AKey: string;
      out AApproved: Boolean): Boolean;
    procedure ApprovePut(const AKey: string; AApproved: Boolean);
    { F-F：always 前缀键沉淀（批准 + 回调 AAlways 时由确认路径调用）。 }
    function ApprovePutAlways(const AKey: string;
      AApproved: Boolean): Boolean;
    { B86：计划审批审计直通（载荷与主 turn B68/B69 同形，见 PlanAuditPayload；
      仅交互式 plan 批准/拒绝调用，存储重放不记——规则同 B68） }
    procedure AuditPlanDecision(const ACallId, AToolName: string;
      AApproved: Boolean; const AFeedback: string);
    { ── 预算 ── }
    function MaxToolRounds: Integer;
    { 与主 turn 一致的预算扣减（子代理消耗计入全局） }
    procedure BudgetDeduct(ATokens, ATools: Int64);
    { 加权 token 折算（单源 TRuntimeBudget.WeightedTokens：
      output×4+input×1，M8②——message_end 用量段累加；供 RunSubagentOpts
      每轮推理扣减，与主 turn 同口径） }
    function WeightedTokens(const ADeltas: specialize TArray<TStreamDelta>): Int64;
  end;

  { 会话生命周期累计的子代理句柄登记簿（值拷贝进出） }
  TSubagentRegistry = class
  private
    FIdFn: TSubagentIdFn;
    FNowFn: TSubagentNowFn;
    FItems: array of TSubagentHandle;
    { Wave 2 刀 6：team worker 并发 RegisterStart/End，加锁 }
    FMu: INativeMutex;
  public
    constructor Create(AIdFn: TSubagentIdFn; ANowFn: TSubagentNowFn);
    destructor Destroy; override;
    { 追加 ssRunning 条目并返回索引；prompt 从 input-json 宽松提取
      （坏 JSON/缺键/非对象根=空串） }
    function RegisterStart(const AInputJson, ATs: string): Integer;
    { 终态收敛：cancelled > done > failed；越界索引静默忽略 }
    procedure RegisterEnd(AIndex: Integer; const AOutput: string;
      AOk, ACancelled: Boolean);
    function Count: Integer;
    { 值拷贝；越界返回空句柄（Default） }
    function HandleAt(AIndex: Integer): TSubagentHandle;
    procedure Reset;
  end;

  { K72：子代理版弹性封装（SubagentCompletion → Fold）——流中断预算内
    整轮重发，事件/退避/重启回调经端口与主路径同源；出口三态见
    TSubagentOutcome（刀 78 自 TRuntime.SubagentResilient 迁入，逻辑逐行保持） }
function SubagentResilient(const AH: ISubagentHost;
  const AMessages: array of TMessage;
  const ATools: array of TToolSpec;
  out AAsst: TMessage;
  out ADeltas: specialize TArray<TStreamDelta>;
  out AThinkMsList: TInt64Array; out AErr: string): TSubagentOutcome;

{ S32: subagent 专用 completion——无压缩、失败不落 session 状态；
  错误转字符串由 run_agent tool_result 承载；False=取消
  （刀 78 自 TRuntime.SubagentCompletion 迁入，逻辑逐行保持） }
function SubagentCompletion(const AH: ISubagentHost;
  const AMessages: array of TMessage;
  const ATools: array of TToolSpec;
  out ADeltas: specialize TArray<TStreamDelta>;
  out AErr: string; out AThinkMsList: TInt64Array): Boolean;

{ S32: 执行子代理（独立消息上下文 + 工具循环）；
  AOut=结果文本/错误信息；AOk=任务结果；函数值 False=取消
  （刀 78 自 TRuntime.RunSubagentText 迁入，逻辑逐行保持） }
function RunSubagentText(const AH: ISubagentHost; const AInput: string;
  out AOut: string; out AOk: Boolean): Boolean;

{ Wave 2 刀 6：子代理团队（对照 codex multi_agents 生存期 + grok coordinator
  记账；借并行扇出/wait 中断语义，拒跨会话 mailbox——成员只归属本 team）。
  fork_turns 上下文继承（none/all/recent:N）+ max_rounds 轮次帽均走
  run_agent 输入 JSON（validator 只校验已知键，附加键直通）；Parent 为
  fork 源快照（调用期引用，运行内只读，sfNone 时忽略）。
  Mailbox 在成员轮次边界取用并重推理（与刀 5 steer 同语义：陈旧调用跳过）；
  Cancel 为成员级 interrupt 通道（与宿主取消或关系，任一触发即停）；
  AllowConfirm=False 时 NeedConfirm 直接决断拒绝（team 并行 fail-closed，
  worker 线程永不弹 TUI 确认）。
  预算继承 = 共享账户实扣（经宿主 BudgetDeduct）+ max_rounds 单成员轮次帽。 }
const
  { fork 上下文继承上限（单源 seeds；防 all 爆窗） }
  kForkMaxMsgs = code888.runtime.subagent.seeds.kForkMaxMsgs;
  { 单 team 成员上限（与 steer 盒 cap 同量级；team 装配自用，seeds 未用） }
  kTeamMaxMembers = 8;
  { P2-93：team 并行确认缺席文面（worker 线程永不弹确认 fail-closed；
    唯一文本环：直接决断腿 error + 成员宿主 ConfirmAsk 反馈腿同词消费，
    门测同词钉住，改词即红）。 }
  kTeamConfirmUnavailable = 'team: confirm unavailable in parallel run';
  { P2-94：预算耗尽文面（唯一文本环：预算门裸文 + 推理异常后缀腿同词消费，
    门测同词钉住，改词即红）。 }
  kSubagentBudgetExhausted = 'run_agent: budget exhausted';
  { P2-95：内部异常文面（唯一文本环：ECore 非预算腿 + ENextPasError 腿同词
    消费，门测同词钉住，改词即红）。 }
  kSubagentInternal = 'run_agent: internal: ';
  { P2-96：工具假返文面（唯一文本环：turn 主路腿 + subagent 嵌套腿同词
    消费，门测同词钉住，改词即红）。 }
  kSubagentToolReturnedFalse = 'tool returned false';
  { P2-97：输入校验双腿文面（唯一文本环：RunSubagentOpts 解析段双腿同词
    消费，门测同词钉住，改词即红）。 }
  kSubagentInvalidInputJson = 'run_agent: invalid input json';
  kSubagentMissingPrompt = 'run_agent: missing prompt';
  { P2-98：韧性异常双腿文面（唯一文本环：SubagentResilient except 块
    EAbort 非取消腿 + ELLMError 溢出腿同词消费，门测同词钉住，改词即红）。 }
  kSubagentAborted = 'run_agent: aborted: ';
  kSubagentContextOverflow = 'run_agent: context overflow: ';
  { P2-99：裸前缀拼串家族（唯一文本环：韧性 except 块 ELLMError 非重试腿 +
    流中断重试耗尽腿 + 三处 soFoldError 腿同词消费，门测同词钉住，改词即红）。 }
  kSubagentPrefix = 'run_agent: ';
  { P2-101：未知工具前缀（唯一文本环：turn 缺席腿 + subagent 缺席腿同词
    消费，门测同词钉住，改词即红）。 }
  kSubagentUnknownToolPrefix = 'unknown tool: ';
  { P2-105：成员失败前缀（唯一文本环：team worker except 块 Exception 腿
    同词消费，门测同词钉住，改词即红）。 }
  kSubagentMemberFailedPrefix = 'team member failed: ';
  { bare 'recent' 缺 N 时的默认条数（单源 seeds） }
  kForkDefaultRecent = code888.runtime.subagent.seeds.kForkDefaultRecent;

type
  { 纯种子类型下沉 seeds 叶（本单元仅别名；枚举值透传见下 const 节） }
  TSubagentFork = code888.runtime.subagent.seeds.TSubagentFork;

{ 枚举值透传（seeds 单源；Pascal 枚举标识符不随类型别名透传） }
const
  sfNone: TSubagentFork = code888.runtime.subagent.seeds.sfNone;
  sfRecent: TSubagentFork = code888.runtime.subagent.seeds.sfRecent;
  sfAll: TSubagentFork = code888.runtime.subagent.seeds.sfAll;

{ 解析 fork_turns：'none'（默认；非法回落）| 'all' | 'recent:N'（N>0，
  上限 kForkMaxMsgs；bare 'recent' 取默认条数） }
procedure ParseForkTurns(const S: string; out AMode: TSubagentFork;
  out AN: Integer); inline;
{ 种子消息装配（纯函数）：继承上下文只读前缀（重编 sactx 序号 id 防碰撞）
  + 末尾 user prompt（id 'sa0'） }
function BuildSubagentSeedMessages(const APrompt: string;
  const AParent: array of TMessage; AMode: TSubagentFork;
  AN: Integer): TMessageArray; inline;

type
  TSubagentRunOpts = code888.runtime.subagent.seeds.TSubagentRunOpts;

function DefaultSubagentRunOpts: TSubagentRunOpts; inline;
{ 完整入口（RunSubagentText = 默认 opts 薄包装，行为逐行一致） }
function RunSubagentOpts(const AH: ISubagentHost; const AInput: string;
  const AOpts: TSubagentRunOpts; out AOut: string; out AOk: Boolean): Boolean;

type
  TSubagentTeamState = (tsRunning, tsDone, tsFailed, tsCancelled);

  { 前向：成员上下文持有 team 反向引用（team 析构先 Shutdown，无悬垂） }
  TSubagentTeam = class;

  PTeamMemberCtx = ^TTeamMemberCtx;
  { 成员上下文（team 拥有；worker 只读引用 + 结果回填经 team 锁） }
  TTeamMemberCtx = record
    Team: TSubagentTeam;
    Index: Integer;
    InputJson: string;
    Parent: TMessageArray;
    Mailbox: TSteerBox;
    CancelTok: ICancellationToken;
    Host: ISubagentHost;
    RegIdx: Integer;
  end;

  { team 一次性装配（Spawn 单次；成员结果按装配序确定性回填，与完成序无关）。
    T3 池注册表：建池经 RegisterPool('team:<id>' 或调用方命名，plcTeam)，
    同值搬运行为零变；关停语义（Shutdown 兜底）不变。 }
  TSubagentTeam = class
  private
    FHost: ISubagentHost;
    FReg: TSubagentRegistry;
    FMu: INativeMutex;
    FPool: IThreadPool;
    FPoolName: string;
    FPoolFromRegistry: Boolean;
    FCount: Integer;
    FSpawned: Boolean;
    { T8：取消 tombstone（Cancel 先于 register 到达窗口：Spawn 循环内逐槽
      咨询，已取消即出生即停；Interrupt(-1) 直接 Close。FMu 守卫，单源
      runtime.sched，借 grok CancelRegistry 有界语义；E-T5 窗口口径：单 team
      内保证 + 跨批不覆盖，不建簇级新表）。 }
    FTomb: TCancelTombstones;
    { T6：池三指标（峰值/在用/排空残留；只观测不改调度，FMu 守卫）。 }
    FPeakPending: Integer;
    FInputs: array of string;
    FParents: array of TMessageArray;
    FRegIdx: array of Integer;
    FBoxes: array of TSteerBox;
    FSrcs: array of ICancellationSource;
    FCtxs: array of PTeamMemberCtx;
    FDone: array of Boolean;
    FOuts: array of string;
    Foks: array of Boolean;
    FStates: array of TSubagentTeamState;
    FMsgSeq: array of Integer;
    function LockedAllDone: Boolean;
  public
    constructor Create(AHost: ISubagentHost; AReg: TSubagentRegistry;
      AWorkerCount: Integer = 0);
    destructor Destroy; override;
    { 装配并起跑；False=空表/超帽/重复 Spawn（无副作用） }
    function Spawn(const AInputs: array of string;
      const AParent: array of TMessage; const ANowTs: string): Boolean;
    function MemberCount: Integer;
    { H8：本 team 的池名（按实例唯一；门测断言「不共享」用）。 }
    function PoolName: string;
    { 等待全部结束；ATimeoutMs<0=无限（与串行语义一致；新代码一律用
      TeamWaitBounded 有界等待，无限分支保留仅为后向兼容）；True=全部结束 }
    function WaitAll(ATimeoutMs: Int64): Boolean;
    { 中断成员（-1=全部；越界忽略）；wake 成员等待 }
    procedure Interrupt(AIndex: Integer = -1);
    { 向运行中成员发消息（轮次边界消费；在途晚到则留盒）；
      False=越界/空文本/成员已结束 }
    function SendMessage(AIndex: Integer; const AText: string): Boolean;
    { 成员盒内未消费消息数（-1=越界） }
    function PendingMessages(AIndex: Integer): Integer;
    { 成员结果（False=越界/未结束；值拷贝） }
    function MemberResult(AIndex: Integer; out AOut: string; out AOk: Boolean;
      out AState: TSubagentTeamState): Boolean;
    { worker 回填（仅 worker 调用） }
    procedure FinishMember(AIndex: Integer; const AOut: string; AOk: Boolean;
      AState: TSubagentTeamState);
    { T6：池三指标快照（Started=已起 worker 上界证据；Pending=在途；
      PeakPending=观测到的最大在途；排空即 Pending=0）。 }
    procedure PoolStats(out AStarted, APending, APeakPending: Integer);
    { worker 入口采样（仅 worker 调用；FMu 内刷新峰值） }
    procedure NoteWorkerStart;
  end;

{ Q-series Q-T5 有界等待助手（WaitAll 薄包装：ATimeoutMs<0 即钳为
  kSchedTurnEnterTimeoutMs=30s 有界，与 lane 准入同源；超时 False 无残留。
  生产批路替换记后继 Q-T5b，本轮只交付助手 + 门测）。 }
function TeamWaitBounded(ATeam: TSubagentTeam; ATimeoutMs: Int64): Boolean;

{ B86：计划审批审计载荷单源（主 turn B68/B69 与子代理编排三消费：
  批准 → (call_id, tool)；拒绝 → (call_id, tool, feedback)。
  字段序与既有落盘形状逐字节一致，转调方只换构造不换文面） }
function PlanAuditPayload(const ACallId, AToolName, AFeedback: string;
  AApproved: Boolean): string; inline;

{ 审批+执行前置单源（与 turn.pas RunOneToolCall 同语义；turn 待迁入防双轨漂移） }
function SubagentConfirmReason(ANeedPolicy: Boolean): string; inline;
function SubagentInvokeNotFoundPart(const ACall: TToolCall): TPart; inline;
{ B69/B81 文面镜像：与 hooks.ConfirmDenyMessage 逐字一致，本层不 trim }
function SubagentDenyText(const AToolName, AFeedback: string): string; inline;
{ P2-91 取消文面转调（seeds 叶常量唯一文本环；本层 inline 薄转调，
  既有 subagent 消费方零新增边）。 }
function SubagentCancelledText: string; inline;
{ P2-95 内部异常文面纯函数（叶常量唯一文本环；ECore 非预算腿 +
  ENextPasError 腿同词消费，门测同词钉住，改词即红）。 }
function SubagentInternalText(const AMsg: string): string; inline;
{ P2-96 工具假返文面纯函数（叶常量唯一文本环；turn 主路腿 + subagent
  嵌套腿同词消费，门测同词钉住，改词即红）。 }
function SubagentToolReturnedFalseText: string; inline;
{ P2-97 输入校验双腿文面纯函数（叶常量唯一文本环；RunSubagentOpts 解析段
  双腿同词消费，门测同词钉住，改词即红）。 }
function SubagentInvalidInputJsonText: string; inline;
function SubagentMissingPromptText: string; inline;
{ P2-98 韧性异常双腿文面纯函数（叶常量唯一文本环；SubagentResilient
  except 块双腿同词消费，门测同词钉住，改词即红）。 }
function SubagentAbortedText(const AMsg: string): string; inline;
function SubagentContextOverflowText(const AMsg: string): string; inline;
{ P2-99 裸前缀拼串纯函数（叶常量唯一文本环；韧性 except 块双腿 +
  三处 soFoldError 腿同词消费，门测同词钉住，改词即红）。 }
function SubagentPrefixText(const AMsg: string): string; inline;
{ P2-101 未知工具前缀纯函数（叶常量唯一文本环；turn 缺席腿 + subagent
  缺席腿同词消费，门测同词钉住，改词即红）。 }
function SubagentUnknownToolText(const AToolName: string): string; inline;
{ P2-105 成员失败前缀纯函数（叶常量唯一文本环；team worker except 块
  Exception 腿同词消费，门测同词钉住，改词即红）。 }
function SubagentMemberFailedText(const AMsg: string): string; inline;
{ R-B20：确认门语义单源——permission 裁决自身 NeedConfirm（规则/ git 风险）
  独立生效；工具 spec 的 capability NeedsConfirm 仅在**非 Trusted** 时要求
  确认（契约 §4.7：workspace/full-access → Trusted=true 信任免除确认）。
  真 LLM 实测：full-access + exec_allowlist 命中仍弹「tool capability
  requires confirmation」= 与契约冲突。纯函数、门测直驱。 }
function SubagentNeedsConfirm(ADecisionNeedConfirm, ASpecNeedsConfirm,
  ATrusted: Boolean): Boolean; inline;
{ True=已决断（APart 已填，调用方 Continue），False=放行执行 }
function SubagentAuthorizeCall(const AH: ISubagentHost; const ACall: TToolCall;
  const ASpec: TToolSpec; const ADecision: TPermissionDecision;
  out APart: TPart): Boolean;

{ P1 单签名：宿主具选项推理能力面（新宿主实现本面；旧宿主缺席时
  单入口 SubagentHostChatComplete 回落两参形，保留一轮） }
type
  ISubagentHostOpts = interface
    ['{C8D88801-0D22-4F18-9B02-C0DE888F0078}']
    function ChatCompleteOpts(const AMessages: TMessageArray;
      const ATools: TToolSpecArray;
      const AOptions: TCompletionOptions): ILLMCompletion;
  end;

{ 单签名收敛入口：Messages/Tools/Options 三参唯一主路；Options=Default
  与两参等效（哨兵不上送由 provider 编码器保证）。探测分支保留一轮：
  支持 ISubagentHostOpts 走 Opts，否则回落两参形（旧宿主零改动）。
  零拷贝：const 入参 + 接口引用；无堆分配。nil 宿主抛 EInvalidArgument。 }
function SubagentHostChatComplete(const AH: ISubagentHost;
  const AMessages: TMessageArray; const ATools: TToolSpecArray;
  const AOptions: TCompletionOptions): ILLMCompletion; overload;
{ 两参旧调用保留一轮：经 DefaultCompletionOptions 转发三参主路 }
function SubagentHostChatComplete(const AH: ISubagentHost;
  const AMessages: TMessageArray;
  const ATools: TToolSpecArray): ILLMCompletion; overload; deprecated
  'two-param retained one round; forwards via DefaultCompletionOptions';

{ P1-B2 窄切片接入（subagent 侧单源投影；零拷贝 const 引用 + 引用计数赋值）。
  快照仍经 AcquireToolCtx（旧签名一轮保留），本组投影为窄片供工具调用：
  Exec/文件侧（exec/search/patch/git）→ SubagentExecSlice(Of)；Net 侧
  （fetch/media）→ SubagentNetSlice(Of)。空表 deny 与 nil 缺省见
  tools.base TNetCtx/TExecCtx 文档（本层不重算语义）。 }
function SubagentExecSlice(const ACtx: TToolContext): TExecCtx;
function SubagentNetSlice(const ACtx: TToolContext): TNetCtx;
function SubagentExecSliceOf(const AH: ISubagentHost): TExecCtx;
function SubagentNetSliceOf(const AH: ISubagentHost): TNetCtx;

implementation

uses
  nextpas.core.text.conv,
  nextpas.core.thread,
  code888.runtime.retry,
  code888.tools,
  code888.tools.errors,
  code888.tools.planmode,
  code888.tools.registry;

{ H7：assistant 回合回填（实现见文件末尾）。 }
procedure AppendAssistantTurn(var AMsgs: TMessageArray; const AAsst: TMessage); forward;

function SubagentExecSlice(const ACtx: TToolContext): TExecCtx;
begin
  Result := ExecCtxFromToolCtx(ACtx);
end;

function SubagentHostChatComplete(const AH: ISubagentHost;
  const AMessages: TMessageArray; const ATools: TToolSpecArray;
  const AOptions: TCompletionOptions): ILLMCompletion;
var
  LOpts: ISubagentHostOpts;
begin
  if AH = nil then
    raise EInvalidArgument.Create(
      'SubagentHostChatComplete: nil host rejected');
  if AH.QueryInterface(ISubagentHostOpts, LOpts) = 0 then
    Exit(LOpts.ChatCompleteOpts(AMessages, ATools, AOptions));
  Result := AH.ChatComplete(AMessages, ATools);
end;

function SubagentHostChatComplete(const AH: ISubagentHost;
  const AMessages: TMessageArray;
  const ATools: TToolSpecArray): ILLMCompletion;
begin
  Result := SubagentHostChatComplete(AH, AMessages, ATools,
    DefaultCompletionOptions);
end;

function SubagentNetSlice(const ACtx: TToolContext): TNetCtx;
begin
  Result := NetCtxFromToolCtx(ACtx);
end;

function SubagentExecSliceOf(const AH: ISubagentHost): TExecCtx;
var
  L: TToolContext;
begin
  L := AH.AcquireToolCtx;
  Result := ExecCtxFromToolCtx(L);
end;

function SubagentNetSliceOf(const AH: ISubagentHost): TNetCtx;
var
  L: TToolContext;
begin
  L := AH.AcquireToolCtx;
  Result := NetCtxFromToolCtx(L);
end;

constructor TTurnCancelAsyncView.Create(const ASrc: ICancellationToken);
begin
  inherited Create;
  { K2.4a：单源委托 tools.exec（事件等待超集语义）；本类零自有状态 }
  FInner := CreateTurnCancelAdapter(ASrc);
end;

procedure TTurnCancelAsyncView.Cancel;
begin
  FInner.Cancel;
end;

function TTurnCancelAsyncView.IsCancelled: Boolean;
begin
  Result := FInner.IsCancelled;
end;

procedure TTurnCancelAsyncView.OnCancel(ACallback: TCancelCallback; AContext: Pointer);
begin
  FInner.OnCancel(ACallback, AContext);
end;

procedure TTurnCancelAsyncView.RemoveOnCancel(ACallback: TCancelCallback; AContext: Pointer);
begin
  FInner.RemoveOnCancel(ACallback, AContext);
end;

function TTurnCancelAsyncView.TryRemoveOnCancel(ACallback: TCancelCallback;
  AContext: Pointer): Boolean;
begin
  Result := FInner.TryRemoveOnCancel(ACallback, AContext);
end;

function TTurnCancelAsyncView.CreateChildToken: IAsyncCancellationToken;
begin
  Result := FInner.CreateChildToken;
end;

procedure TTurnCancelAsyncView.DetachFromParent;
begin
  FInner.DetachFromParent;
end;

function TTurnCancelAsyncView.WaitForCancel(ATimeoutMs: UInt32): Boolean;
begin
  Result := FInner.WaitForCancel(ATimeoutMs);
end;

function AsyncTurnCancel(const ASource: ICancellationSource): IAsyncCancellationToken;
begin
  Result := nil;
  if (ASource = nil) or (ASource.Token = nil) then
    Exit;
  Result := TTurnCancelAsyncView.Create(ASource.Token);
end;

function PlanAuditPayload(const ACallId, AToolName, AFeedback: string;
  AApproved: Boolean): string; inline;
begin
  Result := code888.runtime.subagent.seeds.PlanAuditPayload(ACallId, AToolName,
    AFeedback, AApproved);
end;

constructor TSubagentRegistry.Create(AIdFn: TSubagentIdFn; ANowFn: TSubagentNowFn);
begin
  inherited Create;
  FMu := Mutex;
  FIdFn := AIdFn;
  FNowFn := ANowFn;
end;

destructor TSubagentRegistry.Destroy;
begin
  FMu := nil;
  inherited Destroy;
end;

function TSubagentRegistry.RegisterStart(const AInputJson, ATs: string): Integer;
var
  Doc: IJsonDocument;
  N: Integer;
begin
  FMu.Acquire;
  try
    N := Length(FItems);
    SetLength(FItems, N + 1);
    FItems[N].Id := FIdFn('sa');
    FItems[N].State := ssRunning;
    FItems[N].CreatedTs := ATs;
    FItems[N].Prompt := '';
    if TryJsonParse(AInputJson, Doc) and Assigned(Doc) then
    begin
      if Doc.Root.IsObject and Doc.Root.ObjectGet('prompt').IsValid then
        FItems[N].Prompt := Doc.Root.ObjectGet('prompt').AsStr.ToString;
    end;
    Result := N;
  finally
    FMu.Release;
  end;
end;

procedure TSubagentRegistry.RegisterEnd(AIndex: Integer; const AOutput: string;
  AOk, ACancelled: Boolean);
begin
  FMu.Acquire;
  try
    if (AIndex < 0) or (AIndex > High(FItems)) then
      Exit;
    FItems[AIndex].Output := AOutput;
    FItems[AIndex].Ok := AOk;
    FItems[AIndex].DoneTs := FNowFn();
    if ACancelled then
      FItems[AIndex].State := ssCancelled
    else if AOk then
      FItems[AIndex].State := ssDone
    else
      FItems[AIndex].State := ssFailed;
  finally
    FMu.Release;
  end;
end;

function TSubagentRegistry.Count: Integer;
begin
  FMu.Acquire;
  try
    Result := Length(FItems);
  finally
    FMu.Release;
  end;
end;

function TSubagentRegistry.HandleAt(AIndex: Integer): TSubagentHandle;
begin
  Result := Default(TSubagentHandle);
  FMu.Acquire;
  try
    if (AIndex >= 0) and (AIndex < Length(FItems)) then
      Result := FItems[AIndex];
  finally
    FMu.Release;
  end;
end;

procedure TSubagentRegistry.Reset;
begin
  FMu.Acquire;
  try
    SetLength(FItems, 0);
  finally
    FMu.Release;
  end;
end;

{ P1 零拷贝内核：AMsgs/AToolsSlice 为调用方一次拷贝的只读快照；
  本循环内零拷贝透传（const 动态数组引用），不做 SetLength 元素拷贝。
  延迟在 except 块内经 RetryDelayMs 单源求值，异常对象不出块。 }
function SubagentCompletionSliced(const AH: ISubagentHost;
  const AMsgs: TMessageArray; const AToolsSlice: TToolSpecArray;
  out ADeltas: specialize TArray<TStreamDelta>;
  out AErr: string; out AThinkMsList: TInt64Array): Boolean;
var
  Comp: ILLMCompletion;
  Attempt: Integer;
  DelayMs: Int64;
begin
  AErr := '';
  AThinkMsList := nil;
  Attempt := 0;
  DelayMs := 0;
  while True do
  begin
    try
      { 只读切片直传三参主路（Default 等效两参；旧宿主回落两参形） }
      Comp := SubagentHostChatComplete(AH, AMsgs, AToolsSlice,
        DefaultCompletionOptions);
      AH.DrainObserved(Comp, ADeltas, AThinkMsList);
      Exit(True);
    except
      { B62：排空打断（主 turn 取消在子流内）→ soAbort（S32 取消出口；
        EAbort 门与 ECore/ENextPasError 无交集，首捕获优先级显式） }
      on E: EAbort do
      begin
        if AH.CancelPendingNow then
          AErr := SubagentCancelledText
        else
          AErr := SubagentAbortedText(E.Message);
        Exit(False);
      end;
      on E: ELLMError do
      begin
        { S32: 子代理不做上下文压缩（嵌套上下文由调用方控制）；
          错误转字符串返回，不落 session 失败状态（主 turn 继续） }
        if E.Code = lecContextOverflow then
        begin
          AErr := SubagentContextOverflowText(E.Message);
          Exit(False);
        end;
        if not RetryShouldRetry(AH.ErrorRetryable(E), Attempt,
          AH.ProviderMaxRetries) then
        begin
          AErr := SubagentPrefixText(E.Message);
          Exit(False);
        end;
        DelayMs := AH.RetryDelayMs(E, Attempt + 1);
      end;
      { 预算耗尽经宿主端口判定，不直连 session 域 }
      on E: ECore do
      begin
        if AH.BudgetExhausted then
          AErr := kSubagentBudgetExhausted + ': ' + E.Message
        else
          AErr := SubagentInternalText(E.Message);
        Exit(False);
      end;
      on E: ENextPasError do
      begin
        AErr := SubagentInternalText(E.Message);
        Exit(False);
      end;
    end;
    Inc(Attempt);
    { 退避后补轮询：成员 interrupt 不进等待源，此处截停不再补一次调用.
      等待经执行器 RetryWait 单源（C10 异步重载） }
    if RetryWait(AsyncTurnCancel(AH.TurnCancel), DelayMs) then
      Exit(False);
    if AH.CancelPendingNow then
      Exit(False);
  end;
end;

{ K72：子代理版弹性封装。与 RequestAndFoldResilient 同构——流中断重试
  共用事件/退避/重启回调；差异仅在出口语义（S32：错误转字符串由
  run_agent tool_result 承载，不落主 session 失败状态） }
function SubagentResilient(const AH: ISubagentHost;
  const AMessages: array of TMessage;
  const ATools: array of TToolSpec;
  out AAsst: TMessage;
  out ADeltas: specialize TArray<TStreamDelta>;
  out AThinkMsList: TInt64Array; out AErr: string): TSubagentOutcome;
var
  Attempt: Integer;
  DelayMs: Int64;
  RCb: TRuntimeRestartCallback;
  MsgSnap: TMessageArray;
  ToolSnap: TToolSpecArray;
  I: Integer;
begin
  AErr := '';
  Result := soAbort;
  Attempt := 0;
  { 双层循环外一次拷贝；内外循环内仅只读切片引用 }
  SetLength(MsgSnap, Length(AMessages));
  for I := 0 to High(AMessages) do
    MsgSnap[I] := AMessages[I];
  SetLength(ToolSnap, Length(ATools));
  for I := 0 to High(ATools) do
    ToolSnap[I] := ATools[I];
  while True do
  begin
    if not SubagentCompletionSliced(AH, MsgSnap, ToolSnap, ADeltas, AErr, AThinkMsList) then
      Exit(soAbort);   { 取消 / 瞬态异常预算尽（AErr 已带因） }
    { K83：流恢复——清重试瞬态提示（幂等；首试即成时 note 本空） }
    AH.StreamResumed;
    if AH.CancelPendingNow then
      Exit(soAbort);
    if FoldStreamDeltas(ADeltas, AH.NextMessageId, AAsst, AErr, AThinkMsList) then
    begin
      { R927：内容过滤不得当正常完成（否则父级会继续执行被过滤响应里的
        工具调用）；soFoldError 出口 = 父级拿工具错误、不执行。 }
      if StreamDeltasContentFiltered(ADeltas) and
        (not AH.CancelPendingNow) then
      begin
        AErr := TURN_CONTENT_FILTER_TEXT;
        Exit(soFoldError);
      end;
      { R929：文本-only 长度截断不得当完成（父级会把半截答案当结果）；
        带工具调用的 Length 仍走工具循环（grok CompleteToolCalls 语义，
        不完整参数由 R925 合成为可重试工具错误）。 }
      if StreamDeltasTruncated(ADeltas) and
        (Length(CollectToolUses(AAsst)) = 0) and
        (not AH.CancelPendingNow) then
      begin
        AErr := TURN_TRUNCATED_TEXT;
        Exit(soFoldError);
      end;
      Exit(soOk);
    end;
    { 主子共用执行器门控（与 RequestAndFoldResilient 同函数 RetryShouldRetryFold；
      确定性 Fold 失败与预算尽出口语义保持：S32 tool_result 错误串） }
    if not RetryShouldRetryFold(StreamDeltasTransportBroken(ADeltas),
      Attempt, AH.ProviderMaxRetries) then
    begin
      { 确定性 Fold 失败（malformed 等）不重试 }
      if not StreamDeltasTransportBroken(ADeltas) then
        Exit(soFoldError);
      { 流中断重试耗尽 = 瞬态传输失败 → 工具失败出口（与 M8 transport
        异常耗尽同族；AErr 补前缀对齐 SubagentCompletion 格式） }
      AErr := SubagentPrefixText(AErr);
      Exit(soAbort);
    end;
    Inc(Attempt);
    DelayMs := AH.BackoffMs(Attempt);
    AH.StreamRetryEvent(AErr, Attempt, AH.ProviderMaxRetries, DelayMs);
    RCb := AH.RestartCallback;
    if Assigned(RCb) then
      RCb();
    { 与主循环一致的退避等待可被成员 interrupt 即时打断（宿主取消
      经等待源；成员级 interrupt 经下行轮询——退避后不再补一次推理；
      等待经执行器 RetryWait 单源，C10 异步重载） }
    if RetryWait(AsyncTurnCancel(AH.TurnCancel), DelayMs) then
      Exit(soAbort);
    if AH.CancelPendingNow then
      Exit(soAbort);
  end;
end;

function SubagentCompletion(const AH: ISubagentHost;
  const AMessages: array of TMessage;
  const ATools: array of TToolSpec;
  out ADeltas: specialize TArray<TStreamDelta>;
  out AErr: string; out AThinkMsList: TInt64Array): Boolean;
var
  Cur: TMessageArray;
  ToolsArr: TToolSpecArray;
  I: Integer;
begin
  { 单层入口一次拷贝；循环内零拷贝（切片内核只读透传） }
  SetLength(Cur, Length(AMessages));
  for I := 0 to High(AMessages) do
    Cur[I] := AMessages[I];
  SetLength(ToolsArr, Length(ATools));
  for I := 0 to High(ATools) do
    ToolsArr[I] := ATools[I];
  Result := SubagentCompletionSliced(AH, Cur, ToolsArr, ADeltas, AErr,
    AThinkMsList);
end;

{ ── Wave 2 刀 6: fork 解析 + 种子装配 ──────────────────────────────────── }

procedure ParseForkTurns(const S: string; out AMode: TSubagentFork;
  out AN: Integer); inline;
begin
  code888.runtime.subagent.seeds.ParseForkTurns(S, AMode, AN);
end;

function BuildSubagentSeedMessages(const APrompt: string;
  const AParent: array of TMessage; AMode: TSubagentFork;
  AN: Integer): TMessageArray; inline;
begin
  Result := code888.runtime.subagent.seeds.BuildSubagentSeedMessages(APrompt,
    AParent, AMode, AN);
end;

function DefaultSubagentRunOpts: TSubagentRunOpts; inline;
begin
  Result := code888.runtime.subagent.seeds.DefaultSubagentRunOpts;
end;

function SubagentCancelFired(const AH: ISubagentHost;
  const AOpts: TSubagentRunOpts): Boolean;
begin
  Result := AH.CancelPendingNow or
    ((AOpts.Cancel <> nil) and AOpts.Cancel.IsCancelled);
end;

function RunSubagentText(const AH: ISubagentHost; const AInput: string;
  out AOut: string; out AOk: Boolean): Boolean;
begin
  Result := RunSubagentOpts(AH, AInput, DefaultSubagentRunOpts, AOut, AOk);
end;

function SubagentConfirmReason(ANeedPolicy: Boolean): string; inline;
begin
  Result := code888.runtime.subagent.seeds.SubagentConfirmReason(ANeedPolicy);
end;

function SubagentInvokeNotFoundPart(const ACall: TToolCall): TPart; inline;
begin
  Result := code888.runtime.subagent.seeds.SubagentInvokeNotFoundPart(ACall);
end;

{ B69/B81 文面镜像：与 hooks.ConfirmDenyMessage 逐字一致，本层不 trim }
function SubagentDenyText(const AToolName, AFeedback: string): string; inline;
begin
  Result := code888.runtime.subagent.seeds.SubagentDenyText(AToolName, AFeedback);
end;

{ P2-91 取消文面转调（seeds 叶常量唯一文本环） }
function SubagentCancelledText: string; inline;
begin
  Result := code888.runtime.subagent.seeds.kSubagentCancelledText;
end;

{ P2-95 内部异常文面纯函数（叶常量唯一文本环） }
function SubagentInternalText(const AMsg: string): string; inline;
begin
  Result := kSubagentInternal + AMsg;
end;

{ P2-96 工具假返文面纯函数（叶常量唯一文本环） }
function SubagentToolReturnedFalseText: string; inline;
begin
  Result := kSubagentToolReturnedFalse;
end;

{ P2-97 输入校验双腿文面纯函数（叶常量唯一文本环） }
function SubagentInvalidInputJsonText: string; inline;
begin
  Result := kSubagentInvalidInputJson;
end;

function SubagentMissingPromptText: string; inline;
begin
  Result := kSubagentMissingPrompt;
end;

{ P2-98 韧性异常双腿文面纯函数（叶常量唯一文本环） }
function SubagentAbortedText(const AMsg: string): string; inline;
begin
  Result := kSubagentAborted + AMsg;
end;

function SubagentContextOverflowText(const AMsg: string): string; inline;
begin
  Result := kSubagentContextOverflow + AMsg;
end;

{ P2-99 裸前缀拼串纯函数（叶常量唯一文本环） }
function SubagentPrefixText(const AMsg: string): string; inline;
begin
  Result := kSubagentPrefix + AMsg;
end;

{ P2-101 未知工具前缀纯函数（叶常量唯一文本环） }
function SubagentUnknownToolText(const AToolName: string): string; inline;
begin
  Result := kSubagentUnknownToolPrefix + AToolName;
end;

{ P2-105 成员失败前缀纯函数（叶常量唯一文本环） }
function SubagentMemberFailedText(const AMsg: string): string; inline;
begin
  Result := kSubagentMemberFailedPrefix + AMsg;
end;

function SubagentNeedsConfirm(ADecisionNeedConfirm, ASpecNeedsConfirm,
  ATrusted: Boolean): Boolean;
begin
  { R-B20：语义单源在 workspace.permission.PermissionNeedsConfirm。 }
  Result := code888.workspace.permission.PermissionNeedsConfirm(
    ADecisionNeedConfirm, ASpecNeedsConfirm, ATrusted);
end;

function SubagentAuthorizeCall(const AH: ISubagentHost; const ACall: TToolCall;
  const ASpec: TToolSpec; const ADecision: TPermissionDecision;
  out APart: TPart): Boolean;
var
  ConfirmReason, ApproveKey, ConfirmFeedback: string;
  ApproveOk, AlwaysHit: Boolean;
  ConfirmAlways: Boolean;
  AlwaysKey: string;
begin
  Result := False;
  { R-B20：Trusted（workspace/full-access）下豁免 spec capability NeedsConfirm；
    permission 裁决自身 NeedConfirm（规则/git 风险）仍独立生效。 }
  if not SubagentNeedsConfirm(ADecision.NeedConfirm,
    ASpec.Capabilities.NeedsConfirm, ADecision.Trusted) then
    Exit(False);
  ConfirmReason := SubagentConfirmReason(ADecision.NeedConfirm);
  ApproveKey := MakeApprovalKey(ACall.Name, string(ACall.Input));
  { F-F：精确键优先（拒接恒胜，fail-closed），其次 always 前缀
    （仅 Exec；前缀批准命中即免问直行；前缀记拒绝即拒（防御性分支，
    沉淀路径只写 True）；缺省行为不变）。 }
  if AH.ApprovalCheck(ApproveKey, ApproveOk) then
  begin
    if not ApproveOk then
    begin
      APart := MakeToolResultPart(
        MakeToolResultError(ACall.Id, esAuthorizing, SubagentDenyText(ACall.Name, '')));
      Exit(True);
    end;
    Exit(False);
  end;
  AlwaysHit := False;
  if ACall.Name = TOOL_EXEC then
  begin
    AlwaysKey := ExecAlwaysKey(ExtractExecCommandLine(string(ACall.Input)));
    if (AlwaysKey <> '') and AH.ApprovalCheck(AlwaysKey, ApproveOk) then
      AlwaysHit := True;
  end;
  if AlwaysHit then
  begin
    if not ApproveOk then
    begin
      APart := MakeToolResultPart(
        MakeToolResultError(ACall.Id, esAuthorizing, SubagentDenyText(ACall.Name, '')));
      Exit(True);
    end;
    Exit(False); { 前缀批准 → 免问直行，不经确认回调。 }
  end;
  if not AH.HasConfirmCallback then
  begin
    APart := MakeToolResultPart(
      MakeToolResultError(ACall.Id, esAuthorizing, NeedsConfirmText(ACall.Name)));
    Exit(True);
  end;
  ConfirmFeedback := '';
  ConfirmAlways := False;
  if not AH.ConfirmAsk(ACall.Name, ConfirmReason, ApproveOk, ConfirmFeedback,
    ConfirmAlways) then
  begin
    APart := MakeToolResultPart(
      MakeToolResultError(ACall.Id, esAuthorizing, ConfirmCallbackFailedText));
    Exit(True);
  end;
  AH.ApprovePut(ApproveKey, ApproveOk);
  { F-F：always 沉淀（与 turn 路同语义；拒绝/无前缀只记精确键）。 }
  if ApproveOk and ConfirmAlways and (ACall.Name = TOOL_EXEC) then
  begin
    AlwaysKey := ExecAlwaysKey(ExtractExecCommandLine(string(ACall.Input)));
    if AlwaysKey <> '' then
      AH.ApprovePutAlways(AlwaysKey, True);
  end;
  if not ApproveOk then
  begin
    APart := MakeToolResultPart(
      MakeToolResultError(ACall.Id, esAuthorizing,
        SubagentDenyText(ACall.Name, ConfirmFeedback)));
    if ((ACall.Name = TOOL_PLAN) or (ACall.Name = TOOL_PLAN_EXIT)) then
      AH.AuditPlanDecision(ACall.Id, ACall.Name, False, ConfirmFeedback);
    Exit(True);
  end;
  if ((ACall.Name = TOOL_PLAN) or (ACall.Name = TOOL_PLAN_EXIT)) then
    AH.AuditPlanDecision(ACall.Id, ACall.Name, True, '');
  Result := False;
end;

function RunSubagentOpts(const AH: ISubagentHost; const AInput: string;
  const AOpts: TSubagentRunOpts; out AOut: string; out AOk: Boolean): Boolean;
var
  Doc, Doc2: IJsonDocument;
  Prompt: string;
  SubMsgs: TMessageArray;
  SubTools: TToolSpecArray;
  AllTs: TToolSpecArray;
  SubDeltas: specialize TArray<TStreamDelta>;
  SubAsst: TMessage;
  SubErr: string;
  SubThinkMsList: TInt64Array;
  SubCalls: TToolCallArray;
  SubParts: array of TPart;
  SubRound: Integer;
  I, Cnt: Integer;
  Spec: TToolSpec;
  FoundSpec: Boolean;
  PermCtx: TPermissionContext;
  Decision: TPermissionDecision;
  Invoke: TToolInvoke;
  ExecInv: TExecToolInvoke;
  ExecErr, RegErr: string;
  LReg: TToolRegistry;
  InvokeOk: Boolean;
  { L6 T4：嵌套窄路准入快照/门/拒因（与 turn 窄路同形；纯判定守旧+跳过占位）。 }
  LExecSnap: TExecCtx;
  LExecGate: TSchedGate;
  LExecAdmit: TSchedDecision;
  LExecMaxR, LExecMaxQ, LExecR, LExecQ: Integer;
  LExecSlotHeld: Boolean;
  LExecAdmitReason: string;
  LExecEffMb: Int64;
  LUseNarrow: Boolean;
  LOomMb: Int64;
  ToolCtxSnap: TToolContext;
  InputVal: TJsonValue;
  { S11: 调用侧 schema 校验错误描述 }
  CheckErr: string;
  ToolRes: TToolResult;
  PromptVal: TJsonValue;
  ForkVal: TJsonValue;
  MaxRoundsVal: TJsonValue;
  ModeVal: TJsonValue;
  TierVal: TJsonValue;
  MsgIdx: Integer;
  Idx: Integer;
  ForkMode: TSubagentFork;
  ForkN: Integer;
  EffMaxRounds: Integer;
  EffPlanMode: Boolean;
  EffExplore: Boolean;
  PlanDeny: string;
  MailItem: TSteerItem;
  MailMsg: TMessage;
  MailDrained: Boolean;
begin
  Result := True;
  AOk := False;
  AOut := '';

  { 解析 prompt；语义错误 → ok:false（函数值 True=完成但失败） }
  if not (TryJsonParse(AInput, Doc) and Assigned(Doc)) then
  begin
    AOut := SubagentInvalidInputJsonText;
    Exit(True);
  end;
  Prompt := '';
  if Doc.Root.IsObject then
  begin
    PromptVal := Doc.Root.ObjectGet('prompt');
    if PromptVal.IsValid and (PromptVal.Kind = jnkString) then
      Prompt := PromptVal.AsStr.ToString;
  end;
  if Prompt = '' then
  begin
    AOut := SubagentMissingPromptText;
    Exit(True);
  end;

  if AH.BudgetExhausted then
  begin
    AOut := kSubagentBudgetExhausted;
    Exit(True);
  end;

  { 刀 6：fork_turns / max_rounds 输入键（缺省=独立上下文/宿主默认轮次） }
  ForkMode := sfNone;
  ForkN := 0;
  EffMaxRounds := AOpts.MaxRounds;
  { Wave 4 刀 14：mode 输入键（'plan'=只读 plan 代理；缺省/非法=False） }
  EffPlanMode := AOpts.PlanMode;
  { Wave 4 刀 15：tier 输入键（'explore'=纯侦察分级；mode:"explore" 同效） }
  EffExplore := AOpts.ExploreTier;
  if Doc.Root.IsObject then
  begin
    ModeVal := Doc.Root.ObjectGet('mode');
    if ModeVal.IsValid and (ModeVal.Kind = jnkString) then
    begin
      EffPlanMode := LowerCase(ModeVal.AsStr.ToString) = 'plan';
      if LowerCase(ModeVal.AsStr.ToString) = 'explore' then
        EffExplore := True;
    end;
    TierVal := Doc.Root.ObjectGet('tier');
    if TierVal.IsValid and (TierVal.Kind = jnkString) then
      if LowerCase(TierVal.AsStr.ToString) = 'explore' then
        EffExplore := True;
    ForkVal := Doc.Root.ObjectGet('fork_turns');
    if ForkVal.IsValid and (ForkVal.Kind = jnkString) then
      ParseForkTurns(ForkVal.AsStr.ToString, ForkMode, ForkN);
    MaxRoundsVal := Doc.Root.ObjectGet('max_rounds');
    if MaxRoundsVal.IsValid and
      ((MaxRoundsVal.Kind = jnkInt) or (MaxRoundsVal.Kind = jnkReal)) then
      if MaxRoundsVal.AsInt > 0 then
        EffMaxRounds := Integer(MaxRoundsVal.AsInt);
  end;
  if EffMaxRounds <= 0 then
    EffMaxRounds := AH.MaxToolRounds;

  { 子代理上下文：fork 继承前缀（只读）+ prompt；sfNone=单条 user }
  SubMsgs := BuildSubagentSeedMessages(Prompt, AOpts.Parent, ForkMode, ForkN);

  { 子代理可见工具 = 主可见工具剔除 run_agent（深度 1，禁止孙代嵌套） }
  AllTs := AH.AllTools;
  SetLength(SubTools, 0);
  Cnt := 0;
  for I := 0 to High(AllTs) do
    if (AllTs[I].Exposure <> teHidden) and (AllTs[I].Name <> TOOL_RUN_AGENT) then
      Inc(Cnt);
  SetLength(SubTools, Cnt);
  Cnt := 0;
  for I := 0 to High(AllTs) do
    if (AllTs[I].Exposure <> teHidden) and (AllTs[I].Name <> TOOL_RUN_AGENT) then
    begin
      SubTools[Cnt] := AllTs[I];
      Inc(Cnt);
    end;

  { 子代理首轮推理（流经共享观察者 → 主会话可见）。K72：流中断预算内重启 }
  case SubagentResilient(AH, SubMsgs, SubTools, SubAsst, SubDeltas,
    SubThinkMsList, SubErr) of
    soOk:
      { T2 推理计费：首轮推理 token 计入全局（工具数 0；失败轮不扣，
        失败轮 token 由重试预算兜底，本轮不扩大） }
      AH.BudgetDeduct(AH.WeightedTokens(SubDeltas), 0);
    soAbort:
      begin
        AOut := SubErr;
        if (AOut = '') or SubagentCancelFired(AH, AOpts) then
          AOut := SubagentCancelledText;
        Exit(False);
      end;
    soFoldError:
      begin
        AOut := SubagentPrefixText(SubErr);
        Exit(True);
      end;
  end;

  { 子代理工具循环（串行；预算/轮次上限与主 turn 一致防失控） }
  { H7：assistant 回合先入子上下文（否则 tool 消息无配对）。 }
  AppendAssistantTurn(SubMsgs, SubAsst);
  SubCalls := CollectToolUses(SubAsst);
  SubRound := 0;
  while (Length(SubCalls) > 0) and (SubRound < EffMaxRounds) do
  begin
    if SubagentCancelFired(AH, AOpts) then
    begin
      AOut := SubagentCancelledText;
      Exit(False);
    end;
    if AH.BudgetExhausted then
      Break;

    { 刀 6：mailbox 轮次边界取用——有消息即并入上下文并重推理，
      陈旧 SubCalls 本轮不再执行（与刀 5 steer 同重定向语义） }
    MailDrained := False;
    if AOpts.Mailbox <> nil then
    begin
      while AOpts.Mailbox.TakePending(MailItem) do
      begin
        MailMsg := MakeTextMessage('sam' + IntToStr(Length(SubMsgs)), mrUser,
          MailItem.Text);
        MsgIdx := Length(SubMsgs);
        SetLength(SubMsgs, MsgIdx + 1);
        SubMsgs[MsgIdx] := MailMsg;
        MailDrained := True;
      end;
    end;
    if MailDrained then
    begin
      case SubagentResilient(AH, SubMsgs, SubTools, SubAsst, SubDeltas,
        SubThinkMsList, SubErr) of
        soOk:
          { T2 推理计费：mailbox 重推理轮（工具数 0；失败轮不扣同上） }
          AH.BudgetDeduct(AH.WeightedTokens(SubDeltas), 0);
        soAbort:
          begin
            AOut := SubErr;
            if (AOut = '') or SubagentCancelFired(AH, AOpts) then
              AOut := SubagentCancelledText;
            Exit(False);
          end;
        soFoldError:
          begin
            AOut := SubagentPrefixText(SubErr);
            Exit(True);
          end;
      end;
      { H7：assistant 回合先入子上下文（否则 tool 消息无配对）。 }
      AppendAssistantTurn(SubMsgs, SubAsst);
      SubCalls := CollectToolUses(SubAsst);
      Continue;
    end;

    SetLength(SubParts, Length(SubCalls));
    for I := 0 to High(SubCalls) do
    begin
      { R924：坏参数直接回工具错误（不进权限/审批；与主 turn 同文面）。 }
      if SubCalls[I].InputError <> '' then
      begin
        SubParts[I] := MakeToolResultPart(MakeToolResultError(SubCalls[I].Id,
          esExecuting, code888.tools.ToolInputErrorText(SubCalls[I].Name,
          SubCalls[I].InputError)));
        Continue;
      end;
      { 裁决（与主循环同语义；CallInput=子代理工具输入） }
      FoundSpec := FindToolSpec(SubCalls[I].Name, Spec);
      if FoundSpec then
      begin
        PermCtx := AH.DecisionContext(Spec, string(SubCalls[I].Input));
        Decision := Decide(Spec, PermCtx);
      end
      else
      begin
        Decision.Allowed := False;
        Decision.Reason := SubagentUnknownToolText(SubCalls[I].Name);
        Decision.NeedConfirm := False;
      end;
      if not Decision.Allowed then
      begin
        SubParts[I] := MakeToolResultPart(
          MakeToolResultError(SubCalls[I].Id, esAuthorizing, Decision.Reason));
        Continue;
      end;

      { Wave 4 刀 14：plan 只读门（裁决之后、确认之前——plan 内写即拒，
        纵使用户预批准也不放行；team 成员同门，输入 mode 自带） }
      if EffPlanMode and FoundSpec and
        not PlanModeAllowsTool(SubCalls[I].Name, Spec,
          string(SubCalls[I].Input), PlanDeny) then
      begin
        SubParts[I] := MakeToolResultPart(
          MakeToolResultError(SubCalls[I].Id, esAuthorizing, PlanDeny));
        Continue;
      end;
      { Wave 4 刀 15：explore 分级门（同位置；比 plan 更严，纯侦察） }
      if EffExplore and FoundSpec and
        not ExploreAllowsTool(SubCalls[I].Name, Spec, PlanDeny) then
      begin
        SubParts[I] := MakeToolResultPart(
          MakeToolResultError(SubCalls[I].Id, esAuthorizing, PlanDeny));
        Continue;
      end;

      { 刀 6：team 并行 fail-closed——worker 线程永不弹确认（R-B20：
        Trusted 下 capability 门同源豁免，避免与单代理语义分叉） }
      if (not AOpts.AllowConfirm) and
        SubagentNeedsConfirm(Decision.NeedConfirm,
          Spec.Capabilities.NeedsConfirm, Decision.Trusted) then
      begin
        SubParts[I] := MakeToolResultPart(MakeToolResultError(SubCalls[I].Id,
          esAuthorizing, kTeamConfirmUnavailable));
        Continue;
      end;

      { 审批：共享单源 SubagentAuthorizeCall（与主 turn 同语义，含 plan 审计） }
      if SubagentAuthorizeCall(AH, SubCalls[I], Spec, Decision,
        SubParts[I]) then
        Continue;

      { 执行（串行；run_agent 已剔除，无嵌套） }
      Invoke := FindTool(SubCalls[I].Name);
      if not Assigned(Invoke) then
      begin
        { L6 窄槽为主路：胖桥缺席但窄槽在位时放行（窄路不消费 Invoke；
          胖桥 REMOVAL_IN t18b 删除后窄槽独立发货，E-series 窄槽门测钉住）。 }
        LReg := RequireRegistry(RegErr);
        if (LReg = nil) or
          not RequireToolExecInvoke(LReg, SubCalls[I].Name, ExecInv, ExecErr) then
        begin
          SubParts[I] := SubagentInvokeNotFoundPart(SubCalls[I]);
          Continue;
        end;
      end;
      { R924：解析+校验单源；空=无参数，坏 JSON/坏 schema 均 fail-closed。 }
      if FoundSpec then
      begin
        CheckErr := code888.tools.PrepareToolInput(Spec,
          string(SubCalls[I].Input), SubCalls[I].InputError, Doc2, InputVal);
        if CheckErr <> '' then
        begin
          SubParts[I] := MakeToolResultPart(
            MakeToolResultError(SubCalls[I].Id, esExecuting, CheckErr));
          Continue;
        end;
      end;
      { per-tool 上下文注入（超时 + 沙箱）后取当前快照执行.
        P1-B2：快照仍走旧全量签名一轮（registry TToolInvoke 未迁）；exec/
        search/patch 旧 Invoke 内部已转发窄主路（ExecCtxFromToolCtx 投影，
        与 SubagentExecSlice 同源），Net 侧同理经 NetCtx 投影。
        L6 T2：窄槽优先经 AH.AcquireExecCtx（真宿主 env 覆盖；fake 缺省）。 }
      ToolCtxSnap := AH.AcquireToolCtx;

      ToolRes := Default(TToolResult);
      LReg := RequireRegistry(RegErr);
      LUseNarrow := (LReg <> nil) and
        RequireToolExecInvoke(LReg, SubCalls[I].Name, ExecInv, ExecErr);
      { X8 补刀：非窄路时 LExecEffMb 保持确定初值（False分支不读该值，传值仍确定）。 }
      LExecEffMb := 0;
      LOomMb := 0;
      if LUseNarrow then
      begin
        { L6 T4：嵌套窄路同 turn 准入（进程共享门；机器资源保护须全局，
          per-runtime 门拦不住跨会话并发，见 sched 共享门注记）。
          E-T6 nil 门冻结常量纯检直通：无注入真门时预算纯检用 kSchedExec*
          冻结常量 + 零快照（不建临时门），通过直调无占位，拒绝即具名错误；
          与旧临时门快照 (0,0) 行为等值。 }
        LExecSnap := AH.AcquireExecCtx();
        { T-24：子代理逐工具分发同主 turn 语义。 }
        LExecSnap.ToolName := SubCalls[I].Name;
        LExecGate := SharedSchedGate;
        { X8-T3：活帽/计数走 sched 单源模板（与 turn 主路同调，行为零变；
          nil 门守旧常量 + 零计数，等价旧临时门新建即释读零，不留实例）。 }
        SchedExecSlotCaps(LExecGate, LExecMaxR, LExecMaxQ);
        SchedExecSlotCounts(LExecGate, LExecR, LExecQ);
        { E-series T-E1：准入统一用有效 MB（0 未配→512），与 turn 主路同值。 }
        LExecEffMb := SchedExecEffectiveMb(LExecSnap.ExecMemLimitMb);
        LExecAdmit := SchedExecAdmit(LExecMaxR, LExecMaxQ, LExecR, LExecQ,
          LExecEffMb, SchedExecRamBytes);
        if LExecAdmit <> sdRun then
        begin
          LExecAdmitReason := SchedExecAdmitReason(LExecMaxR, LExecMaxQ,
            LExecR, LExecQ, LExecEffMb, SchedExecRamBytes);
          ToolRes.Error := LExecAdmitReason;
          InvokeOk := False;
        end
        else if (SharedSchedGate <> nil) and
          (SharedSchedGate.TryEnter(scExec, 1, LExecAdmitReason) <> sdRun) then
        begin
          ToolRes.Error := LExecAdmitReason;
          InvokeOk := False;
        end
        else
        begin
          LExecSlotHeld := SharedSchedGate <> nil;
          try
            InvokeOk := ExecInv(LExecSnap, InputVal, ToolRes)
          finally
            if LExecSlotHeld then
              SharedSchedGate.Leave(scExec, 1);
          end;
        end;
      end
      else
        InvokeOk := Invoke(ToolCtxSnap, InputVal, ToolRes);
      if InvokeOk then
      begin
        ToolRes.Id := SubCalls[I].Id;
        if not ToolRes.Ok then
          ToolRes := MakeToolResultError(SubCalls[I].Id, esExecuting, ToolRes.Error);
      end
      else
      begin
        if ToolRes.Error <> '' then
          ToolRes := MakeToolResultError(SubCalls[I].Id, esExecuting, ToolRes.Error)
        else
          ToolRes := MakeToolResultError(SubCalls[I].Id, esExecuting, SubagentToolReturnedFalseText);
      end;
      { E-series T-E2 + X8-T3：与 turn 主路同序（先 hook 后截断），走 sched
        单源 SchedOomShouldFire；Mb 取快照有效值，未配 0→512 与 ToolExec
        具名前缀一致；旧槽无快照时同样走缺省有效值
        （旧胖经 ExecCtxFromToolCtx 尾部恒零，窄转发内 Resolve 走缺省）。 }
      if SchedOomShouldFire(ToolRes.Ok, ToolRes.Error, LUseNarrow, LExecEffMb, LOomMb) then
        AH.FireHook(htPostToolUse, kHookKindOomKilled,
          HookPayloadOomKilled(SubCalls[I].Name, LOomMb, ToolRes.Error));
      TruncateToolResult(ToolRes);
      SubParts[I] := MakeToolResultPart(ToolRes);
    end;

    { 子代理 tool 消息回填到子上下文 }
    MsgIdx := Length(SubMsgs);
    SetLength(SubMsgs, MsgIdx + 1);
    SubMsgs[MsgIdx].Id := 'sa' + IntToStr(SubRound + 2);
    SubMsgs[MsgIdx].Role := mrTool;
    SubMsgs[MsgIdx].Parts := SubParts;

    { 与主 turn 一致的预算扣减（子代理消耗计入全局） }
    AH.BudgetDeduct(0, Length(SubCalls));
    if AH.BudgetExhausted then
      Break;

    Inc(SubRound);
    { K72：流中断预算内重启 }
    case SubagentResilient(AH, SubMsgs, SubTools, SubAsst, SubDeltas,
      SubThinkMsList, SubErr) of
      soOk:
        { T2 推理计费：循环底每轮推理（工具数扣保持下方不动；失败轮不扣同上） }
        AH.BudgetDeduct(AH.WeightedTokens(SubDeltas), 0);
      soAbort:
        begin
          AOut := SubErr;
          if AOut = '' then
            AOut := SubagentCancelledText;
          Exit(False);
        end;
      soFoldError:
        begin
          AOut := SubagentPrefixText(SubErr);
          Exit(True);
        end;
    end;
    { H7：assistant 回合先入子上下文（否则 tool 消息无配对）。 }
    AppendAssistantTurn(SubMsgs, SubAsst);
    SubCalls := CollectToolUses(SubAsst);
  end;

  { 结果 = 子代理最终 assistant 文本（无文本则给占位） }
  AOut := '';
  for Idx := 0 to High(SubAsst.Parts) do
    if SubAsst.Parts[Idx].Kind = pkText then
      AOut := AOut + SubAsst.Parts[Idx].Text;
  if AOut = '' then
    AOut := '(subagent completed)';
  AOk := True;
  Result := True;
end;

{ ── Wave 2 刀 6: team 成员宿主 + 并行调度 ──────────────────────────────── }

type
  { 成员窄宿主：共享态加锁委托；取消=宿主或成员源；确认恒 fail-closed.
    P1 单签名：实现 ISubagentHostOpts（FBase 经单入口转发，旧基座回落两参） }
  TTeamMemberHost = class(TInterfacedObject, ISubagentHost, ISubagentHostOpts)
  private
    FBase: ISubagentHost;
    FLock: INativeMutex;
    FOwnSrc: ICancellationSource;
    FAllowConfirm: Boolean;
  public
    constructor Create(ABase: ISubagentHost; ALock: INativeMutex;
      AOwnSrc: ICancellationSource; AAllowConfirm: Boolean);
    function ChatComplete(const AMessages: TMessageArray;
      const ATools: TToolSpecArray): ILLMCompletion;
    function ChatCompleteOpts(const AMessages: TMessageArray;
      const ATools: TToolSpecArray;
      const AOptions: TCompletionOptions): ILLMCompletion;
    procedure DrainObserved(const AComp: ILLMCompletion;
      out ADeltas: specialize TArray<TStreamDelta>;
      out AThinkMsList: TInt64Array);
    function ProviderMaxRetries: Integer;
    function ErrorRetryable(const E: ELLMError): Boolean;
    function RetryDelayMs(const E: ELLMError; AAttempt: Integer): Int64;
    function BackoffMs(AAttempt: Integer): Int64;
    function TurnCancel: ICancellationSource;
    function CancelPendingNow: Boolean;
    procedure StreamRetryEvent(const AReason: string;
      AAttempt, AMax: Integer; ADelayMs: Int64);
    procedure StreamResumed;
    function RestartCallback: TRuntimeRestartCallback;
    function NextMessageId: string;
    function BudgetExhausted: Boolean;
    function AllTools: TToolSpecArray;
    function DecisionContext(const ASpec: TToolSpec;
      const AInput: string): TPermissionContext;
    function AcquireToolCtx: TToolContext;
    { P1-B2 窄投影（本类新增，非接口：FBase 快照零拷贝投影；worker 按域取片） }
    function AcquireExecCtx: TExecCtx;
    function FireHook(AType: THookType; const AKind: string;
      const APayload: string): THookFireResult;
    function AcquireNetCtx: TNetCtx;
    function HasConfirmCallback: Boolean;
    function ConfirmAsk(const AName, AReason: string;
      out AApproved: Boolean; out AFeedback: string;
      out AAlways: Boolean): Boolean;
    function ApprovalCheck(const AKey: string;
      out AApproved: Boolean): Boolean;
    procedure ApprovePut(const AKey: string; AApproved: Boolean);
    { F-F：always 前缀键沉淀（TTeamMemberHost 薄转发 FBase）。 }
    function ApprovePutAlways(const AKey: string;
      AApproved: Boolean): Boolean;
    procedure AuditPlanDecision(const ACallId, AToolName: string;
      AApproved: Boolean; const AFeedback: string);
    function MaxToolRounds: Integer;
    procedure BudgetDeduct(ATokens, ATools: Int64);
    { T2 单源委托：成员推理折算走基座（grok coordinator 记账对照） }
    function WeightedTokens(
      const ADeltas: specialize TArray<TStreamDelta>): Int64;
  end;

constructor TTeamMemberHost.Create(ABase: ISubagentHost; ALock: INativeMutex;
  AOwnSrc: ICancellationSource; AAllowConfirm: Boolean);
begin
  inherited Create;
  FBase := ABase;
  FLock := ALock;
  FOwnSrc := AOwnSrc;
  FAllowConfirm := AAllowConfirm;
end;

function TTeamMemberHost.ChatComplete(const AMessages: TMessageArray;
  const ATools: TToolSpecArray): ILLMCompletion;
begin
  { 推理并发：provider 须线程安全（内置 HTTP 系按调用隔离；测试替身自加锁）.
    两参保留一轮：经单入口 Default 转发（与 SubagentHostChatComplete 同源） }
  Result := SubagentHostChatComplete(FBase, AMessages, ATools,
    DefaultCompletionOptions);
end;

function TTeamMemberHost.ChatCompleteOpts(const AMessages: TMessageArray;
  const ATools: TToolSpecArray;
  const AOptions: TCompletionOptions): ILLMCompletion;
begin
  { 成员级 Opts：FBase 经单入口转发（旧基座回落两参，新基座走 Opts；零拷贝） }
  Result := SubagentHostChatComplete(FBase, AMessages, ATools, AOptions);
end;

procedure TTeamMemberHost.DrainObserved(const AComp: ILLMCompletion;
  out ADeltas: specialize TArray<TStreamDelta>;
  out AThinkMsList: TInt64Array);
begin
  FBase.DrainObserved(AComp, ADeltas, AThinkMsList);
end;

function TTeamMemberHost.ProviderMaxRetries: Integer;
begin
  Result := FBase.ProviderMaxRetries;
end;

function TTeamMemberHost.ErrorRetryable(const E: ELLMError): Boolean;
begin
  Result := FBase.ErrorRetryable(E);
end;

function TTeamMemberHost.RetryDelayMs(const E: ELLMError;
  AAttempt: Integer): Int64;
begin
  Result := FBase.RetryDelayMs(E, AAttempt);
end;

function TTeamMemberHost.BackoffMs(AAttempt: Integer): Int64;
begin
  Result := FBase.BackoffMs(AAttempt);
end;

function TTeamMemberHost.TurnCancel: ICancellationSource;
begin
  { 成员等待只听成员源（Interrupt 即时唤醒）；宿主取消经 CancelPendingNow
    轮询（迭代边界 + 退避后截停，有界延迟，见 RunSubagentOpts） }
  Result := FOwnSrc;
end;

function TTeamMemberHost.CancelPendingNow: Boolean;
begin
  Result := FBase.CancelPendingNow or
    ((FOwnSrc <> nil) and (FOwnSrc.Token <> nil) and
    FOwnSrc.Token.IsCancelled);
end;

procedure TTeamMemberHost.StreamRetryEvent(const AReason: string;
  AAttempt, AMax: Integer; ADelayMs: Int64);
begin
  FLock.Acquire;
  try
    FBase.StreamRetryEvent(AReason, AAttempt, AMax, ADelayMs);
  finally
    FLock.Release;
  end;
end;

procedure TTeamMemberHost.StreamResumed;
begin
  FLock.Acquire;
  try
    FBase.StreamResumed;
  finally
    FLock.Release;
  end;
end;

function TTeamMemberHost.RestartCallback: TRuntimeRestartCallback;
begin
  Result := FBase.RestartCallback;
end;

function TTeamMemberHost.NextMessageId: string;
begin
  Result := FBase.NextMessageId;
end;

function TTeamMemberHost.BudgetExhausted: Boolean;
begin
  FLock.Acquire;
  try
    Result := FBase.BudgetExhausted;
  finally
    FLock.Release;
  end;
end;

function TTeamMemberHost.AllTools: TToolSpecArray;
begin
  Result := FBase.AllTools;
end;

function TTeamMemberHost.DecisionContext(const ASpec: TToolSpec;
  const AInput: string): TPermissionContext;
begin
  Result := FBase.DecisionContext(ASpec, AInput);
end;

function TTeamMemberHost.AcquireToolCtx: TToolContext;
begin
  Result := FBase.AcquireToolCtx;
end;

function TTeamMemberHost.AcquireExecCtx: TExecCtx;
begin
  { L6 T2：经基座窄片直达（真宿主 env 覆盖已在内；fake 基座投影走缺省）。 }
  Result := FBase.AcquireExecCtx;
end;

function TTeamMemberHost.FireHook(AType: THookType; const AKind: string;
  const APayload: string): THookFireResult;
begin
  Result := FBase.FireHook(AType, AKind, APayload);
end;

function TTeamMemberHost.AcquireNetCtx: TNetCtx;
var
  L: TToolContext;
begin
  L := FBase.AcquireToolCtx;
  Result := NetCtxFromToolCtx(L);
end;

function TTeamMemberHost.HasConfirmCallback: Boolean;
begin
  Result := FAllowConfirm and FBase.HasConfirmCallback;
end;

function TTeamMemberHost.ConfirmAsk(const AName, AReason: string;
  out AApproved: Boolean; out AFeedback: string;
  out AAlways: Boolean): Boolean;
begin
  AAlways := False;
  if not FAllowConfirm then
  begin
    { worker 线程永不弹 TUI 确认：已决断拒绝（fail-closed；
      反馈文面与直接决断腿同环，见 kTeamConfirmUnavailable） }
    AApproved := False;
    AFeedback := kTeamConfirmUnavailable;
    Exit(True);
  end;
  Result := FBase.ConfirmAsk(AName, AReason, AApproved, AFeedback, AAlways);
end;

function TTeamMemberHost.ApprovalCheck(const AKey: string;
  out AApproved: Boolean): Boolean;
begin
  FLock.Acquire;
  try
    Result := FBase.ApprovalCheck(AKey, AApproved);
  finally
    FLock.Release;
  end;
end;

procedure TTeamMemberHost.ApprovePut(const AKey: string; AApproved: Boolean);
begin
  FLock.Acquire;
  try
    FBase.ApprovePut(AKey, AApproved);
  finally
    FLock.Release;
  end;
end;

function TTeamMemberHost.ApprovePutAlways(const AKey: string;
  AApproved: Boolean): Boolean;
begin
  FLock.Acquire;
  try
    Result := FBase.ApprovePutAlways(AKey, AApproved);
  finally
    FLock.Release;
  end;
end;

procedure TTeamMemberHost.AuditPlanDecision(const ACallId, AToolName: string;
  AApproved: Boolean; const AFeedback: string);
begin
  FLock.Acquire;
  try
    FBase.AuditPlanDecision(ACallId, AToolName, AApproved, AFeedback);
  finally
    FLock.Release;
  end;
end;

function TTeamMemberHost.MaxToolRounds: Integer;
begin
  Result := FBase.MaxToolRounds;
end;

procedure TTeamMemberHost.BudgetDeduct(ATokens, ATools: Int64);
begin
  { 记账单源：成员消耗计入共享账户（grok coordinator 记账对照） }
  FLock.Acquire;
  try
    FBase.BudgetDeduct(ATokens, ATools);
  finally
    FLock.Release;
  end;
end;

function TTeamMemberHost.WeightedTokens(
  const ADeltas: specialize TArray<TStreamDelta>): Int64;
begin
  { T2 单源委托：成员推理折算走基座（调用期解引用 FBase） }
  Result := FBase.WeightedTokens(ADeltas);
end;

procedure TeamWorkerProc(AData: Pointer);
var
  C: PTeamMemberCtx;
  Opts: TSubagentRunOpts;
  OutTxt: string;
  Ok, Completed: Boolean;
  St: TSubagentTeamState;
begin
  C := PTeamMemberCtx(AData);
  try
    { T6：入口采样在途峰值（含自身执行中；任一成员起跑即峰值 ≥1，确定性） }
    C^.Team.NoteWorkerStart;
    Opts := DefaultSubagentRunOpts;
    Opts.Parent := C^.Parent;
    Opts.Mailbox := C^.Mailbox;
    Opts.Cancel := C^.CancelTok;
    Opts.AllowConfirm := False;
    try
      Completed := RunSubagentOpts(C^.Host, C^.InputJson, Opts, OutTxt, Ok);
      if Completed then
      begin
        if Ok then
          St := tsDone
        else
          St := tsFailed;
      end
      else
      begin
        if OutTxt = '' then
          OutTxt := SubagentCancelledText;
        if SubagentCancelFired(C^.Host, Opts) then
          St := tsCancelled
        else
          St := tsFailed;
      end;
    except
      on E: EAbort do
      begin
        OutTxt := SubagentCancelledText;
        Ok := False;
        St := tsCancelled;
      end;
      on E: Exception do
      begin
        OutTxt := SubagentMemberFailedText(E.Message);
        Ok := False;
        St := tsFailed;
      end;
    end;
    C^.Team.FinishMember(C^.Index, OutTxt, Ok, St);
  except
    { 池 worker 禁抛：FinishMember 不抛；最后防线静默 }
  end;
end;

constructor TSubagentTeam.Create(AHost: ISubagentHost;
  AReg: TSubagentRegistry; AWorkerCount: Integer);
var
  LReg: TPoolRegistry;
begin
  inherited Create;
  FHost := AHost;
  FReg := AReg;
  FMu := Mutex;
  if AWorkerCount <= 0 then
    AWorkerCount := 4;
  { T3 建池单源：具名注册表（plcTeam；同值搬运，行为零变）。
    Q-series Q-T2：注册表默认共享单例（TeamPoolRegistry 永不返 nil），
    默认经表建池；直建仅建表失败兜底（fail-closed 注记：RegisterPool 抛错
    即直建，保证 team 可用性不因注册表失败而崩）。 }
  LReg := TeamPoolRegistry;
  { H8（2026-11-26 全仓审查）：池名必须**按实例唯一**。
    类型注释（T3）写的是 `RegisterPool('team:<id>' 或调用方命名)`，实现却
    硬编码 'team:default' ⇒ 所有并发 team 共享一个池：
      - A 的 WaitAll 会等 B 的任务（池级语义）；
      - A 结束 Shutdown 关掉共享池 ⇒ B 成员永不执行（team member missing）；
      - ReleasePool 会删掉另一活 team 的注册条目。
    用实例地址派生唯一名（与 turn 的 `turn:wave:` 同形，零全局状态）。 }
  FPoolName := 'team:' + IntToStr(Int64(PtrUInt(Self)));
  FPoolFromRegistry := LReg <> nil;
  if FPoolFromRegistry then
  begin
    try
      FPool := LReg.RegisterPool(FPoolName, AWorkerCount, plcTeam);
    except
      FPoolFromRegistry := False;
      FPool := ThreadPool(AWorkerCount);
    end;
  end
  else
    FPool := ThreadPool(AWorkerCount);
  TombstoneInit(FTomb);
  FPeakPending := 0;
end;

destructor TSubagentTeam.Destroy;
var
  I: Integer;
  LReg: TPoolRegistry;
begin
  { 调用方应先 WaitAll；此处 Shutdown 兜底阻塞至成员退出 }
  if FPool <> nil then
    FPool.Shutdown;
  FPool := nil;
  { 注册表规则：Shutdown 后的池不可复用；经表建池者析构时释条目，
    下段同名重建新池（直建分支无条目，Missing 即 no-op）。 }
  if FPoolFromRegistry then
  begin
    LReg := TeamPoolRegistry;
    if LReg <> nil then
      LReg.ReleasePool(FPoolName);
  end;
  for I := 0 to High(FBoxes) do
    FBoxes[I].Free;
  for I := 0 to High(FCtxs) do
    Dispose(FCtxs[I]);
  FHost := nil;
  FMu := nil;
  inherited Destroy;
end;

function TSubagentTeam.Spawn(const AInputs: array of string;
  const AParent: array of TMessage; const ANowTs: string): Boolean;
var
  I, J: Integer;
  Box: TSteerBox;
  Src: ICancellationSource;
  MH: TTeamMemberHost;
  Ctx: PTeamMemberCtx;
  PreCancelled: Boolean;
begin
  Result := False;
  if FSpawned then
    Exit;
  if (Length(AInputs) = 0) or (Length(AInputs) > kTeamMaxMembers) then
    Exit;
  FCount := Length(AInputs);
  SetLength(FInputs, FCount);
  SetLength(FParents, FCount);
  SetLength(FRegIdx, FCount);
  SetLength(FBoxes, FCount);
  SetLength(FSrcs, FCount);
  SetLength(FCtxs, FCount);
  SetLength(FDone, FCount);
  SetLength(FOuts, FCount);
  SetLength(FOks, FCount);
  SetLength(FStates, FCount);
  SetLength(FMsgSeq, FCount);
  for I := 0 to FCount - 1 do
  begin
    FInputs[I] := AInputs[I];
    SetLength(FParents[I], Length(AParent));
    for J := 0 to High(AParent) do
      FParents[I][J] := AParent[J];
    FRegIdx[I] := FReg.RegisterStart(AInputs[I], ANowTs);
    Box := TSteerBox.Create;
    FBoxes[I] := Box;
    Src := CancellationSource();
    FSrcs[I] := Src;
    { T8：出生即咨询 tombstone（Interrupt 先于本槽到达即出生即停；
      FMu 下咨询，与 Interrupt 的记录同锁，无竞态窗口）。 }
    FMu.Acquire;
    try
      PreCancelled := TombstoneIsCancelled(FTomb, IntToStr(I));
    finally
      FMu.Release;
    end;
    if PreCancelled then
      Src.Cancel;
    MH := TTeamMemberHost.Create(FHost, FMu, Src, False);
    New(Ctx);
    Ctx^.Team := Self;
    Ctx^.Index := I;
    Ctx^.InputJson := AInputs[I];
    Ctx^.Parent := FParents[I];
    Ctx^.Mailbox := Box;
    Ctx^.CancelTok := Src.Token;
    Ctx^.Host := MH;
    Ctx^.RegIdx := FRegIdx[I];
    FCtxs[I] := Ctx;
    FStates[I] := tsRunning;
  end;
  for I := 0 to FCount - 1 do
    FPool.SubmitDirect(FCtxs[I], @TeamWorkerProc);
  { T6：提交峰采样（全量已交、worker 待起——在途 backlog 的真实上沿；
    worker 入口另有 NoteWorkerStart 采样，两处取 max）。 }
  FMu.Acquire;
  try
    if (FPool <> nil) and (FPool.PendingCount > FPeakPending) then
      FPeakPending := FPool.PendingCount;
  finally
    FMu.Release;
  end;
  FSpawned := True;
  Result := True;
end;

function TSubagentTeam.PoolName: string;
begin
  Result := FPoolName;
end;

function TSubagentTeam.MemberCount: Integer;
begin
  Result := FCount;
end;

function TSubagentTeam.LockedAllDone: Boolean;
var
  I: Integer;
begin
  Result := True;
  for I := 0 to FCount - 1 do
    if not FDone[I] then
      Exit(False);
end;

function TSubagentTeam.WaitAll(ATimeoutMs: Int64): Boolean;
begin
  Result := False;
  if not FSpawned then
    Exit;
  if ATimeoutMs < 0 then
  begin
    FPool.WaitAll;
    Result := True;
    Exit;
  end;
  Result := FPool.WaitAllTimeout(ATimeoutMs * 1000000);
end;

{ Q-series Q-T5 有界等待助手：无界即钳有界（与 lane 准入同源 30s）；
  nil team 即 False；超时 False 无残留。 }
function TeamWaitBounded(ATeam: TSubagentTeam; ATimeoutMs: Int64): Boolean;
begin
  if ATeam = nil then
    Exit(False);
  if ATimeoutMs < 0 then
    ATimeoutMs := kSchedTurnEnterTimeoutMs;
  Result := ATeam.WaitAll(ATimeoutMs);
end;

procedure TSubagentTeam.NoteWorkerStart;
var
  N: Integer;
begin
  if FPool = nil then
    Exit;
  N := FPool.PendingCount;
  FMu.Acquire;
  try
    if N > FPeakPending then
      FPeakPending := N;
  finally
    FMu.Release;
  end;
end;

procedure TSubagentTeam.PoolStats(out AStarted, APending,
  APeakPending: Integer);
begin
  AStarted := 0;
  APending := 0;
  if FPool <> nil then
  begin
    AStarted := FPool.StartedWorkerCount;
    APending := FPool.PendingCount;
  end;
  FMu.Acquire;
  try
    APeakPending := FPeakPending;
  finally
    FMu.Release;
  end;
end;

procedure TSubagentTeam.Interrupt(AIndex: Integer);
var
  I: Integer;
begin
  FMu.Acquire;
  try
    if AIndex < 0 then
    begin
      { T8：先到取消落 tombstone（未出生槽出生即停；team 一次性 Spawn，
        Close 安全；已出生槽照常走源取消）。 }
      TombstoneClose(FTomb);
      for I := 0 to High(FSrcs) do
        if FSrcs[I] <> nil then
          FSrcs[I].Cancel;
    end
    else
    begin
      TombstoneNoteCancel(FTomb, IntToStr(AIndex));
      if (AIndex <= High(FSrcs)) and (FSrcs[AIndex] <> nil) then
        FSrcs[AIndex].Cancel;
    end;
  finally
    FMu.Release;
  end;
end;

function TSubagentTeam.SendMessage(AIndex: Integer;
  const AText: string): Boolean;
var
  Item: TSteerItem;
begin
  Result := False;
  if Trim(AText) = '' then
    Exit;
  FMu.Acquire;
  try
    if (AIndex < 0) or (AIndex > High(FBoxes)) then
      Exit;
    if FDone[AIndex] then
      Exit;
    Inc(FMsgSeq[AIndex]);
    Item := MakeSteerItem('tm' + IntToStr(AIndex) + '-' +
      IntToStr(FMsgSeq[AIndex]), AText, stCurrent);
    FBoxes[AIndex].Submit(Item);
    Result := True;
  finally
    FMu.Release;
  end;
end;

function TSubagentTeam.PendingMessages(AIndex: Integer): Integer;
begin
  Result := -1;
  FMu.Acquire;
  try
    if (AIndex < 0) or (AIndex > High(FBoxes)) then
      Exit;
    Result := FBoxes[AIndex].PendingCount;
  finally
    FMu.Release;
  end;
end;

function TSubagentTeam.MemberResult(AIndex: Integer; out AOut: string;
  out AOk: Boolean; out AState: TSubagentTeamState): Boolean;
begin
  Result := False;
  AOut := '';
  AOk := False;
  AState := tsRunning;
  FMu.Acquire;
  try
    if (AIndex < 0) or (AIndex > High(FDone)) then
      Exit;
    if not FDone[AIndex] then
      Exit;
    AOut := FOuts[AIndex];
    AOk := FOks[AIndex];
    AState := FStates[AIndex];
    Result := True;
  finally
    FMu.Release;
  end;
end;

procedure TSubagentTeam.FinishMember(AIndex: Integer; const AOut: string;
  AOk: Boolean; AState: TSubagentTeamState);
var
  Cancelled: Boolean;
begin
  FMu.Acquire;
  try
    if (AIndex < 0) or (AIndex > High(FDone)) then
      Exit;
    if FDone[AIndex] then
      Exit;
    FOuts[AIndex] := AOut;
    FOks[AIndex] := AOk;
    FStates[AIndex] := AState;
    FDone[AIndex] := True;
    Cancelled := AState = tsCancelled;
  finally
    FMu.Release;
  end;
  { 登记簿自加锁；锁外调用防交叉持有 }
  if (AIndex >= 0) and (AIndex <= High(FCtxs)) then
    FReg.RegisterEnd(FCtxs[AIndex]^.RegIdx, AOut, AOk, Cancelled);
end;


{ H7（2026-11-26 全仓审查）：**把 assistant 回合写回子上下文**。
  根因：工具循环只把 mrTool 消息追加进 SubMsgs，**从不追加产生 tool_use 的
  assistant 回合**（全文 `Role := mrAssistant` 出现 0 次）。于是第二轮请求里
  只有「带 tool_call_id 的 tool 消息」而没有与之配对的 assistant tool_calls
  —— [OI]/Anthropic 兼容接口会直接 400（tool id 无前置 tool_use）。fake 宿主
  不校验配对，故既有门测掩盖了它。
  幂等：同一消息 Id 已在 SubMsgs 末尾时不重复追加（mailbox 重推理轮会复用
  同一个 SubAsst）。 }
procedure AppendAssistantTurn(var AMsgs: TMessageArray; const AAsst: TMessage);
var
  N: Integer;
begin
  if (Length(AAsst.Parts) = 0) or (AAsst.Role <> mrAssistant) then
    Exit;
  N := Length(AMsgs);
  if (N > 0) and (AMsgs[N - 1].Id = AAsst.Id) then
    Exit;
  SetLength(AMsgs, N + 1);
  AMsgs[N] := AAsst;
end;

end.
