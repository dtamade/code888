unit code888.runtime;
{**
 * runtime 门面（8+5 收敛：本类仅 8 方法 + 五端口转发）。
 *
 * 8 方法（主面，长期稳定）：BindSession / SetProvider / SetTools /
 * RunTurnText / RunTurnMessage / GetState / Cancel / RequestCancel。
 * 五端口（code888.runtime.ports 借用视图，经 Queue/Steer/Jobs/
 * Subagents/Assembly 访问器取得，TRuntime 持有，调用方不得 Free）：
 * 其余 queue/steer/jobs/subagent/compact/assembly 面一律经端口窄转发
 * （含 Set*→Assembly、Run*→Queue、Cancel→Steer 三族收敛），
 * 实现仍在各 runtime.* 单元（queue/steer/jobs/subagent/compact/cluster）。
 * 兼容垫片已删除：8+5 之外的 deprecated 转发（含装配八面）与 Bridge*8
 * 全部移除；调用方一律走五端口（Assembly/Queue/Steer/Jobs/Subagents）。
 * 主路径：Provider → StreamDelta → protocol.FoldStreamDeltas → Session。
 * 禁止 uses FPC SysUtils。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.exception,
  nextpas.core.time,
  nextpas.core.thread,
  nextpas.core.thread.intf,
  nextpas.core.thread.cancel,
  nextpas.core.agent.base,
  nextpas.core.agent.resilience,
  nextpas.core.agent.retry,
  nextpas.core.process.sandbox,
  nextpas.core.fs,
  nextpas.core.git,
  nextpas.core.text.conv,
  code888.protocol,
  code888.session,
  code888.provider,
  code888.tools,
  code888.hooks,
  code888.config,
  code888.workspace.permission,
  code888.runtime.cluster,
  code888.runtime.compact,
  code888.runtime.sched,
  code888.tools.flock,
  code888.runtime.steer,
  code888.runtime.turn,       { K74：TTurnMachine（异步 turn 的机器） }
  code888.runtime.request,    { K74：TProcDone（机器收尾钩子签名） }
  code888.runtime.ports;

type
  TAgentState = (
    asIdle,
    asPreparing,
    asInferring,
    asToolPending,
    asAuthorizing,
    asExecuting,
    asObserving,
    asCompleting,
    asCancelled,
    asFailed,
    asPausedWorkspace
  );

  { D29: Exec OS 沙箱档位（config 键 tools.sandbox；缺省 none=不包装） }
  TSandboxMode = (
    sbmNone,
    sbmBwrap
  );

  { 门面自有异常（内部 request 失败经簇翻译至此，调用方仅捕本类型） }
  ERuntimeError = class(ECore);

  { 排空取消打断走 EAbort 门（沿途零误捕；内部排空同门） }
  ECancelAbort = class(EAbort);

  { M8 S16: assistant 流式观察者——每个 delta 按到达顺序回调 }
  TAssistantStreamCallback = procedure(const ADelta: TStreamDelta);
  { K83：重试瞬态提示推送（''=清除；与内部重试回调同签名，兼容赋值） }
  TRetryNoteCallback = procedure(const ANote: string);
  { 整轮重试前通知（与内部重启回调同签名，兼容赋值） }
  TRuntimeRestartCallback = procedure;
  { 子代理句柄公开视图（值拷贝；内部登记簿经簇字段映射，无直连） }
  TSubagentState = (ssRunning, ssDone, ssFailed, ssCancelled);
  TSubagentHandle = record
    Id: string;
    Prompt: string;
    State: TSubagentState;
    CreatedTs: string;
    DoneTs: string;
    Output: string;
    Ok: Boolean;
  end;

const
  { M8 S15: 压缩摘要指令（固定内联） }
  CCompactionPrompt =
    'Summarize the conversation so far. Keep the user goal, decisions, ' +
    'discovered facts, and pending work. Omit verbose tool output unless ' +
    'still needed for the current task.';

type

  TRuntime = class
  private
    FSession: TSession;
    FProvider: TLLMProvider;
    FOwnsSession: Boolean;
    { 簇持有人（类型化直持；引用零拷贝） }
    FCluster: TRuntimeCluster;
    { 五端口（TRuntime 持有；借用视图，调用方不得 Free；先于簇释放） }
    FQueue: TRuntimeQueuePort;
    FSteer: TRuntimeSteerPort;
    FJobs: TRuntimeJobsPort;
    FSubagents: TRuntimeSubagentPort;
    FAssembly: TRuntimeAssemblyPort;
    { 端口上下文供给（调用期解引，零快照） }
    function BoundSession: TSession;
    function BoundProvider: TLLMProvider;
    { 触发点统一入口；nil 注册表时 no-op }
    function FireHook(AType: THookType; const AKind, APayload: string): THookFireResult;
    procedure SetState(const NewState: TAgentState);
    procedure RequireBound;
    { 登记簿 Id 源 }
    function SubagentIdSource(const APrefix: string): string;
    procedure RunOneTurn(const UserMessage: TMessage);
    { K74 异步面：同一台机器的带泵面驱动（队列端口回调）。只回报「起没起
      成」——**不把机器指针回传**：机器可能在首段就跑完并自毁，回传它等于
      把悬垂指针交给调用方（调用方其实也不需要，owner 票由收尾钩子归还）。 }
    function DoRunTurnMachine(const UserMessage: TMessage;
      const APump: ILLMPumpSubmit; const APool: IThreadPool;
      AOnDone: TProcDone; AOnDoneCtx: Pointer): Boolean;
    function NowTs: string;
  public
    constructor Create;
    destructor Destroy; override;

    procedure BindSession(ASession: TSession; AOwnsSession: Boolean = False);
    { 五端口窄转发（借用视图；调用方不得 Free；新代码一律走端口） }
    function Queue: TRuntimeQueuePort;
    function Steer: TRuntimeSteerPort;
    function Jobs: TRuntimeJobsPort;
    function Subagents: TRuntimeSubagentPort;
    function Assembly: TRuntimeAssemblyPort;
    procedure SetProvider(const AProvider: TLLMProvider);
    procedure SetTools(const ATools: array of TToolSpec);
    { E1：agent lane 准入门注入（nil=进程共享默认门；测试隔离用） }
    procedure SetSchedGate(AGate: TSchedGate);
    { E3：文件 lane 路径锁表注入（nil=进程共享默认表；测试隔离用） }
    procedure SetPathLocks(ATbl: TPathLockTable);
    procedure SetPermissionContext(const ACtx: TPermissionContext); deprecated 'use Assembly.SetPermissionContext; REMOVAL_IN next-round';
    procedure SetToolContext(const ACtx: TToolContext); deprecated 'use Assembly.SetToolContext; REMOVAL_IN next-round';
    { 逐命令裁决上下文（env 基线，有 IO） }
    function PrepareDecisionContext(const ASpec: TToolSpec;
      const AInput: string): TPermissionContext; deprecated 'use Assembly.PrepareDecisionContext; REMOVAL_IN next-round';
    { 逻辑根装配 }
    procedure SetLogicalRoot(const ARoot: string); deprecated 'use Assembly.SetLogicalRoot; REMOVAL_IN next-round';
    { 显式沙箱档位注入 }
    procedure SetSandboxMode(const AMode: TSandboxMode); deprecated 'use Assembly.SetSandboxBwrap; REMOVAL_IN next-round';
    procedure SetMaxToolRounds(AMax: Integer); deprecated 'use Assembly.SetMaxToolRounds; REMOVAL_IN next-round';
    { Turn 预算限额（0=无限） }
    procedure SetBudgetLimits(ATokensLimit, AToolsLimit: Int64); deprecated 'use Assembly.SetBudgetLimits; REMOVAL_IN next-round';
    { 低余量警告阈值（0=关） }
    procedure SetBudgetWarnThreshold(AThreshold: Int64); deprecated 'use Assembly.SetBudgetWarnThreshold; REMOVAL_IN next-round';
    { doom-loop 阈值（0=关） }
    procedure SetDoomLoopThreshold(AThreshold: Integer); deprecated 'use Assembly.SetDoomLoopThreshold; REMOVAL_IN next-round';
    { Provider 重试策略（0=不重试） }
    procedure SetProviderRetryPolicy(AMaxRetries: Integer;
      AInitialDelayMs: Int64 = 2000; AMaxDelayMs: Int64 = 30000); deprecated 'use Assembly.SetProviderRetryPolicy; REMOVAL_IN next-round';
    function BuildRetryPolicy: TRetryPolicy; deprecated 'use Assembly.BuildRetryPolicy; REMOVAL_IN next-round';
    { 压缩预算（0=禁用） }
    procedure SetCompactionBudget(AMax: Integer); deprecated 'use Assembly.SetCompactionBudget; REMOVAL_IN next-round';
    { P1 合并记录：四散压缩 setter 的值语义单源（旧单项保留一轮，经本记录转发） }
    procedure SetCompactionOptions(const AOptions: TCompactionOptions); deprecated 'use Assembly.SetCompactionOptions; REMOVAL_IN next-round';
    function GetCompactionOptions: TCompactionOptions; deprecated 'use Assembly.GetCompactionOptions; REMOVAL_IN next-round';
    { Wave 3 刀 9：压缩旋钮/预算/总开关/摘要提供方（刀 12 路由填充后者） }
    procedure SetCompactionKnobs(ATailTurns, APreserveRecent: Integer;
      APrune: Boolean); deprecated 'use Assembly.SetCompactionKnobs; REMOVAL_IN next-round';
    procedure SetCompactionTokenBudget(ALimit: Int64); deprecated 'use Assembly.SetCompactionTokenBudget; REMOVAL_IN next-round';
    procedure SetCompactionAuto(AOn: Boolean); deprecated 'use Assembly.SetCompactionAuto; REMOVAL_IN next-round';
    procedure SetCompactionProvider(const AProvider: TLLMProvider); deprecated 'use Assembly.SetCompactionProvider; REMOVAL_IN next-round';
    { Wave 3 刀 10：每 prompt 检查点开关 + 宿主（默认关；nil=轨迹模式） }
    procedure SetCheckpointPerPrompt(AOn: Boolean); deprecated 'use Assembly.SetCheckpointPerPrompt; REMOVAL_IN next-round';
    procedure SetCheckpointHost(const AHost: ICheckpointHost); deprecated 'use Assembly.SetCheckpointHost; REMOVAL_IN next-round';
    procedure SetAssistantStreamCallback(ACallback: TAssistantStreamCallback); deprecated 'use Assembly.SetAssistantStreamCallback; REMOVAL_IN next-round';
    procedure SetTurnRestartCallback(ACallback: TRuntimeRestartCallback); deprecated 'use Assembly.SetTurnRestartCallback; REMOVAL_IN next-round';
    procedure SetRetryNoteCallback(ACallback: TRetryNoteCallback); deprecated 'use Assembly.SetRetryNoteCallback; REMOVAL_IN next-round';
    { 注入 hooks 注册表（nil=关闭） }
    procedure SetHookRegistry(AHooks: THookRegistry); deprecated 'use Assembly.SetHookRegistry; REMOVAL_IN next-round';
    { 从 TOML 应用编排 setter }
    procedure ApplyConfig(const ACfg: TConfig); deprecated 'use Assembly.ApplyConfig; REMOVAL_IN next-round';
    { 工具装配合成单点 }
    procedure EnablePhase3Tools(const ACtx: TPermissionContext); deprecated 'use Assembly.EnablePhase3Tools; REMOVAL_IN next-round';
    procedure SetApprovalStore(const AStore: TApprovalStore); deprecated 'use Assembly.SetApprovalStore; REMOVAL_IN next-round';
    procedure SetConfirmCallback(ACallback: TConfirmCallback); deprecated 'use Assembly.SetConfirmCallback; REMOVAL_IN next-round';
    function GetApprovalStore: TApprovalStore; deprecated 'use Assembly.GetApprovalStore; REMOVAL_IN next-round';
    procedure EnableSessionPersist(const AHome, AWorkspaceKey: string); deprecated 'use Assembly.EnableSessionPersist; REMOVAL_IN next-round';

    procedure RunTurnText(const UserText: string);
    { K74 异步：起机器跑首段即返回。False = 队列空 或 异步面未绑定
      （调用方退回 RunTurnText，语义不变）。}
    function RunTurnMachine(const UserText: string;
      const APump: ILLMPumpSubmit; const APool: IThreadPool;
      AOnDone: TProcDone; AOnDoneCtx: Pointer): Boolean;
    { K74：装续跑段包裹（hook 事件等线程侧路由在续跑段要被装回来） }
    procedure SetTurnSegment(AProc: TProcSegment; AOwner, AData: Pointer);
    { H-E 反哺候选落位：装关停期许可谓词（nil = 永许，默认；TTurnAllowedFn
      定义在 code888.runtime.turn，经簇直达 runner，阈值与 server 泵门
      同源）。server 由 agent 侧装回调，runtime 仍零 `uses server`。 }
    procedure SetTurnAllowed(AFn: TTurnAllowedFn);
    procedure RunTurnMessage(const UserMessage: TMessage);
    procedure Cancel;
    { M8 S14: 线程安全取消请求（server 异步 cancel 用）；见私有 RequestCancel }
    procedure RequestCancel;
    function GetState: TSessionSnapshot;
  end;

  { 门测友元钩子（薄转发零逻辑） }
  TRuntimeTestHook = class
  public
    class procedure Drain(ARt: TRuntime; const Comp: ILLMCompletion;
      out ADeltas: specialize TArray<TStreamDelta>;
      out AThinkMsList: TInt64Array; AAbortOnCancel: Boolean = False);
    class function RetryDelay(ARt: TRuntime; const E: ELLMError;
      AAttempt: Integer): Int64;
    class procedure SetNote(ARt: TRuntime; const ANote: string;
      ARemainMs: Int64);
  end;

function AgentStateToStr(const S: TAgentState): string;

{ 重试提示文案/倒计时单源：直用 code888.runtime.retry（K5.2 删除门面转发；
  本单元只留聚合声明，不再声明同名函数）。 }

{ config profile 键 → 档位 }
function PermissionProfileFromConfig(const ACfg: TConfig): TPermissionProfile;
{ headless plan 自动批准 }
function AutoApprovePlanCallback(const AToolName, AReason: string;
  out AApproved: Boolean; out AFeedback: string): Boolean;

{ config 值 → 档位 }
function ParseSandboxMode(const AValue: string): TSandboxMode;
{ 档位 → config 值 }
function SandboxModeToStr(const AMode: TSandboxMode): string;

implementation

uses
  nextpas.core.git.libgit2, { initialization 向 factory 注册 libgit2，否则 gbAuto 拒 }
  nextpas.core.json,
  nextpas.core.json.builder,
  nextpas.core.json.types,
  code888.runtime.retry;

{ 簇已迁至 code888.runtime.cluster；本单元仅经其薄门面委托，不直连子单元 }
function AgentStateToStr(const S: TAgentState): string;
begin
  case S of
    asIdle: Result := 'Idle';
    asPreparing: Result := 'Preparing';
    asInferring: Result := 'Inferring';
    asToolPending: Result := 'ToolPending';
    asAuthorizing: Result := 'Authorizing';
    asExecuting: Result := 'Executing';
    asObserving: Result := 'Observing';
    asCompleting: Result := 'Completing';
    asCancelled: Result := 'Cancelled';
    asFailed: Result := 'Failed';
    asPausedWorkspace: Result := 'PausedWorkspace';
  end;
end;

function PermissionProfileFromConfig(const ACfg: TConfig): TPermissionProfile;
begin
  if ACfg = nil then
    Result := ppUnspecified
  else
    Result := ParsePermissionProfile(ACfg.GetStr('permission.profile'));
end;

function ParseSandboxMode(const AValue: string): TSandboxMode;
begin
  if AValue = 'bwrap' then
    Result := sbmBwrap
  else
    Result := sbmNone;  { 空/未知/其它 → 最保守（不包装） }
end;

function SandboxModeToStr(const AMode: TSandboxMode): string;
begin
  case AMode of
    sbmBwrap: Result := 'bwrap';
  else
    Result := 'none';
  end;
end;

constructor TRuntime.Create;
var
  IdFn: TClusterIdFn;
  NowFn: TClusterNowFn;
begin
  inherited Create;
  FSession := nil;
  FProvider := nil;
  FOwnsSession := False;
  FCluster := nil;
  FQueue := nil;
  FSteer := nil;
  FJobs := nil;
  FSubagents := nil;
  FAssembly := nil;
  IdFn := @SubagentIdSource;
  NowFn := @NowTs;
  FCluster := TRuntimeCluster.Create(IdFn, NowFn);
  try
    { 五端口装配（借用簇 + 宿主上下文回调） }
    FQueue := TRuntimeQueuePort.Create(FCluster, @BoundSession, @NowTs,
      @RunOneTurn);
    { K74 异步面：同一台机器的带泵面驱动（缺席则 RunNextMachine 返 False，
      调用方退回同步路径，语义不变） }
    FQueue.BindTurnMachine(@DoRunTurnMachine);
    FSteer := TRuntimeSteerPort.Create(FCluster, @BoundSession, @NowTs);
    FJobs := TRuntimeJobsPort.Create(FCluster, @BoundSession, @NowTs);
    FSubagents := TRuntimeSubagentPort.Create(FCluster);
    FAssembly := TRuntimeAssemblyPort.Create(FCluster, @BoundSession,
      @BoundProvider, @SetProvider);
  except
    { 构造期抛 ECore 时析构不执行，此处收敛已建端口/簇（仿簇侧 Create） }
    FAssembly.Free;
    FAssembly := nil;
    FSubagents.Free;
    FSubagents := nil;
    FJobs.Free;
    FJobs := nil;
    FSteer.Free;
    FSteer := nil;
    FQueue.Free;
    FQueue := nil;
    FCluster.Free;
    FCluster := nil;
    raise;
  end;
end;

destructor TRuntime.Destroy;
begin
  if FCluster <> nil then
    FCluster.CancelTurnToken;
  if FSession <> nil then
    FireHook(htSessionEnd, 'session_end', HookPayloadSessionId(FSession.Id));
  if FOwnsSession and (FSession <> nil) then
    FSession.Free;
  FSession := nil;
  FProvider := nil;
  { 端口先于簇释放（借用视图零拥有；nil 安全） }
  FQueue.Free;
  FQueue := nil;
  FSteer.Free;
  FSteer := nil;
  FJobs.Free;
  FJobs := nil;
  FSubagents.Free;
  FSubagents := nil;
  FAssembly.Free;
  FAssembly := nil;
  FCluster.Free;
  FCluster := nil;
  inherited Destroy;
end;

function TRuntime.NowTs: string;
begin
  Result := FormatDateTime('%Y-%m-%dT%H:%M:%S', DateTimeNow);
end;

{ 端口上下文供给（调用期解引；端口零快照） }
function TRuntime.BoundSession: TSession;
begin
  Result := FSession;
end;

function TRuntime.BoundProvider: TLLMProvider;
begin
  Result := FProvider;
end;

function TRuntime.Queue: TRuntimeQueuePort;
begin
  Result := FQueue;
end;

function TRuntime.Steer: TRuntimeSteerPort;
begin
  Result := FSteer;
end;

function TRuntime.Jobs: TRuntimeJobsPort;
begin
  Result := FJobs;
end;

function TRuntime.Subagents: TRuntimeSubagentPort;
begin
  Result := FSubagents;
end;

function TRuntime.Assembly: TRuntimeAssemblyPort;
begin
  Result := FAssembly;
end;

procedure TRuntime.SetState(const NewState: TAgentState);
begin
  FCluster.SetStateOrd(Ord(NewState));
end;

procedure TRuntime.RequireBound;
begin
  if FSession = nil then
    raise ERuntimeError.Create('RunTurn*/GetState requires BindSession first');
end;

{ 预算/收尾/doom 已下沉 compact/ops }
function TRuntime.SubagentIdSource(const APrefix: string): string;
begin
  Result := FSession.NextId(APrefix);
end;

procedure TRuntime.BindSession(ASession: TSession; AOwnsSession: Boolean);
begin
  if FOwnsSession and (FSession <> nil) and (FSession <> ASession) then
    FSession.Free;
  FSession := ASession;
  FOwnsSession := AOwnsSession;
  if FCluster <> nil then
    FCluster.BindSession(ASession);
  if ASession <> nil then
    FireHook(htSessionStart, 'session_start',
      HookPayloadSessionId(ASession.Id));
end;

procedure TRuntime.SetProvider(const AProvider: TLLMProvider);
begin
  { DI 根（Assembly 端口依赖本绑定：Install/Optimize 经 FSetProviderFn 回调；
    故本方法直写簇，其余 Set* 装配一律经 Assembly 端口） }
  FProvider := AProvider;
  if FCluster <> nil then
    FCluster.SetProvider(AProvider);
end;

{ DI 根（工具表由调用方显式供给；装配合成经 Assembly.EnablePhase3Tools 端口） }
procedure TRuntime.SetTools(const ATools: array of TToolSpec);
begin
  if FCluster = nil then
    Exit;
  FCluster.SetTools(ATools);
end;

{ E1：准入门注入经簇直达 turn 宿主（调用期解引，零快照） }
procedure TRuntime.SetSchedGate(AGate: TSchedGate);
begin
  if FCluster = nil then
    Exit;
  FCluster.SetSchedGate(AGate);
end;

{ E3：路径锁表注入经簇直达 turn 宿主（调用期解引，零快照） }
procedure TRuntime.SetPathLocks(ATbl: TPathLockTable);
begin
  if FCluster = nil then
    Exit;
  FCluster.SetPathLocks(ATbl);
end;

procedure TRuntime.SetPermissionContext(const ACtx: TPermissionContext);
begin
  FAssembly.SetPermissionContext(ACtx);
end;

procedure TRuntime.SetToolContext(const ACtx: TToolContext);
begin
  FAssembly.SetToolContext(ACtx);
end;

function TRuntime.PrepareDecisionContext(const ASpec: TToolSpec;
  const AInput: string): TPermissionContext;
begin
  Result := FAssembly.PrepareDecisionContext(ASpec, AInput);
end;

procedure TRuntime.SetLogicalRoot(const ARoot: string);
begin
  FAssembly.SetLogicalRoot(ARoot);
end;

procedure TRuntime.SetMaxToolRounds(AMax: Integer);
begin
  FAssembly.SetMaxToolRounds(AMax);
end;

procedure TRuntime.SetSandboxMode(const AMode: TSandboxMode);
begin
  FAssembly.SetSandboxBwrap(AMode = sbmBwrap);
end;

procedure TRuntime.SetBudgetLimits(ATokensLimit, AToolsLimit: Int64);
begin
  RequireBound;
  FAssembly.SetBudgetLimits(ATokensLimit, AToolsLimit);
end;

procedure TRuntime.SetBudgetWarnThreshold(AThreshold: Int64);
begin
  FAssembly.SetBudgetWarnThreshold(AThreshold);
end;

procedure TRuntime.SetDoomLoopThreshold(AThreshold: Integer);
begin
  FAssembly.SetDoomLoopThreshold(AThreshold);
end;

procedure TRuntime.SetApprovalStore(const AStore: TApprovalStore);
begin
  FAssembly.SetApprovalStore(AStore);
end;

procedure TRuntime.SetConfirmCallback(ACallback: TConfirmCallback);
begin
  FAssembly.SetConfirmCallback(ACallback);
end;

procedure TRuntime.SetProviderRetryPolicy(AMaxRetries: Integer;
  AInitialDelayMs: Int64; AMaxDelayMs: Int64);
begin
  FAssembly.SetProviderRetryPolicy(AMaxRetries, AInitialDelayMs, AMaxDelayMs);
end;

function TRuntime.BuildRetryPolicy: TRetryPolicy;
begin
  Result := FAssembly.BuildRetryPolicy;
end;

procedure TRuntime.SetCompactionBudget(AMax: Integer);
begin
  FAssembly.SetCompactionBudget(AMax);
end;

procedure TRuntime.SetCompactionOptions(const AOptions: TCompactionOptions);
begin
  FAssembly.SetCompactionOptions(AOptions);
end;

function TRuntime.GetCompactionOptions: TCompactionOptions;
begin
  Result := FAssembly.GetCompactionOptions;
end;

procedure TRuntime.SetCompactionKnobs(ATailTurns, APreserveRecent: Integer;
  APrune: Boolean);
begin
  FAssembly.SetCompactionKnobs(ATailTurns, APreserveRecent, APrune);
end;

procedure TRuntime.SetCompactionTokenBudget(ALimit: Int64);
begin
  FAssembly.SetCompactionTokenBudget(ALimit);
end;

procedure TRuntime.SetCompactionAuto(AOn: Boolean);
begin
  FAssembly.SetCompactionAuto(AOn);
end;

procedure TRuntime.SetCompactionProvider(const AProvider: TLLMProvider);
begin
  FAssembly.SetCompactionProvider(AProvider);
end;

procedure TRuntime.SetCheckpointPerPrompt(AOn: Boolean);
begin
  FAssembly.SetCheckpointPerPrompt(AOn);
end;

procedure TRuntime.SetCheckpointHost(const AHost: ICheckpointHost);
begin
  FAssembly.SetCheckpointHost(AHost);
end;

procedure TRuntime.SetAssistantStreamCallback(ACallback: TAssistantStreamCallback);
begin
  FAssembly.SetAssistantStreamCallback(TClusterStreamCb(ACallback));
end;

procedure TRuntime.SetTurnRestartCallback(ACallback: TRuntimeRestartCallback);
begin
  FAssembly.SetTurnRestartCallback(TClusterRestartCb(ACallback));
end;

procedure TRuntime.SetRetryNoteCallback(ACallback: TRetryNoteCallback);
begin
  FAssembly.SetRetryNoteCallback(TClusterRetryNoteCb(ACallback));
end;

procedure TRuntime.SetHookRegistry(AHooks: THookRegistry);
begin
  FAssembly.SetHookRegistry(AHooks);
end;

procedure TRuntime.ApplyConfig(const ACfg: TConfig);
begin
  FAssembly.ApplyConfig(ACfg);
end;

procedure TRuntime.EnablePhase3Tools(const ACtx: TPermissionContext);
begin
  FAssembly.EnablePhase3Tools(ACtx);
end;

{ 窄装配：不透明 config 借用（零拷贝不 owns；nil 安全无堆分配；单源下沉簇；经 Assembly 端口） }

function TRuntime.GetApprovalStore: TApprovalStore;
begin
  Result := FAssembly.GetApprovalStore;
end;

procedure TRuntime.EnableSessionPersist(const AHome, AWorkspaceKey: string);
begin
  RequireBound;
  FAssembly.EnableSessionPersist(AHome, AWorkspaceKey);
end;

function AutoApprovePlanCallback(const AToolName, AReason: string;
  out AApproved: Boolean; out AFeedback: string): Boolean;
begin
  AApproved := AToolName = TOOL_PLAN;
  AFeedback := '';
  Result := True;
end;

procedure TRuntime.RunTurnText(const UserText: string);
begin
  RequireBound;
  { M8 ①: admit + promote 队首——队列为空时等价原「立即跑」语义（经端口） }
  FQueue.AdmitText(UserText);
  FQueue.RunNext;
end;

{ K74 异步：admit + 交给异步面跑首段。False = 队列空 或 异步面未绑定。 }
function TRuntime.RunTurnMachine(const UserText: string;
  const APump: ILLMPumpSubmit; const APool: IThreadPool;
  AOnDone: TProcDone; AOnDoneCtx: Pointer): Boolean;
begin
  Result := False;
  RequireBound;
  FQueue.AdmitText(UserText);
  Result := FQueue.RunNextMachine(APump, APool, AOnDone, AOnDoneCtx);
end;

function TRuntime.DoRunTurnMachine(const UserMessage: TMessage;
  const APump: ILLMPumpSubmit; const APool: IThreadPool;
  AOnDone: TProcDone; AOnDoneCtx: Pointer): Boolean;
var
  LOrd: Integer;
  LStr: string;
begin
  Result := False;
  { 同步面 RunOneTurn 的等价门校验（同一判据，不重写规则） }
  RequireBound;
  if FProvider = nil then
    raise ERuntimeError.Create('RunTurn requires SetProvider');
  LOrd := FCluster.GetStateOrd;
  LStr := FCluster.GetStateStr;
  if not (TAgentState(LOrd) in [asIdle, asCancelled, asFailed, asCompleting]) then
    raise ERuntimeError.Create('illegal turn from state ' + LStr);
  if TAgentState(LOrd) = asCompleting then
    SetState(asIdle);
  try
    { 机器可能在首段就跑完并自毁，故只回「起没起成」，不回机器指针 }
    Result := FCluster.RunTurnMachine(UserMessage, APump, APool,
      AOnDone, AOnDoneCtx) <> nil;
  except
    on E: EClusterRuntimeError do
      raise ERuntimeError.Create(E.Message);
  end;
end;

procedure TRuntime.SetTurnSegment(AProc: TProcSegment; AOwner, AData: Pointer);
begin
  if FCluster <> nil then
    FCluster.SetTurnSegment(AProc, AOwner, AData);
end;

procedure TRuntime.SetTurnAllowed(AFn: TTurnAllowedFn);
begin
  if FCluster <> nil then
    FCluster.SetTurnAllowed(AFn);
end;

class procedure TRuntimeTestHook.Drain(ARt: TRuntime;
  const Comp: ILLMCompletion;
  out ADeltas: specialize TArray<TStreamDelta>;
  out AThinkMsList: TInt64Array; AAbortOnCancel: Boolean = False);
begin
  ARt.FCluster.DrainObserved(Comp, ADeltas, AThinkMsList, AAbortOnCancel);
end;

class function TRuntimeTestHook.RetryDelay(ARt: TRuntime;
  const E: ELLMError; AAttempt: Integer): Int64;
begin
  Result := ARt.FCluster.RetryDelayMs(E, AAttempt);
end;

class procedure TRuntimeTestHook.SetNote(ARt: TRuntime;
  const ANote: string; ARemainMs: Int64);
begin
  ARt.FCluster.SetRetryNote(ANote, ARemainMs);
end;

function TRuntime.FireHook(AType: THookType; const AKind, APayload: string): THookFireResult;
begin
  Result := hfrContinue;
  if FCluster = nil then
    Exit;
  Result := FCluster.FireHook(AType, AKind, APayload);
end;

{ 压缩/消息组装已下沉 compact 簇；经 Assembly 端口收敛 }
procedure TRuntime.RunTurnMessage(const UserMessage: TMessage);
begin
  RequireBound;
  { M8 ①: admit + promote 队首——队列为空时等价原「立即跑」语义（经端口） }
  FQueue.AdmitMessage(UserMessage);
  FQueue.RunNext;
end;

procedure TRuntime.RunOneTurn(const UserMessage: TMessage);
{ 主循环在簇内 TurnRunner；此处只做绑定/ provider/状态门校验后委托 }
var
  LOrd: Integer;
  LStr: string;
begin
  RequireBound;
  if FProvider = nil then
    raise ERuntimeError.Create('RunTurn requires SetProvider');

  LOrd := FCluster.GetStateOrd;
  LStr := FCluster.GetStateStr;
  if not (TAgentState(LOrd) in [asIdle, asCancelled, asFailed, asCompleting]) then
    raise ERuntimeError.Create('illegal turn from state ' + LStr);

  if TAgentState(LOrd) = asCompleting then
    SetState(asIdle);

  try
    FCluster.RunTurn(UserMessage);
  except
    on E: EClusterRuntimeError do
      raise ERuntimeError.Create(E.Message);
  end;
end;

procedure TRuntime.Cancel;
begin
  if FSession = nil then
  begin
    if FCluster <> nil then
      FCluster.SetStateOrd(Ord(asCancelled));
    Exit;
  end;
  { 刀 8：取消三态门经 Steer 端口偏好收敛（continue=无操作；
    ask 确认通道由簇内单源裁决，默认停） }
  if (FSteer <> nil) and (FSteer.CancelPreference = cpAlwaysContinue) then
    Exit;
  if not FCluster.CancelAllowedByPreference then
    Exit;
  { M10 S6：中断事件——取消生效前先落盘再 Fire(htTurnInterrupt)；
    observe-only（裁决忽略，取消必行）；transcript 先行 Flush }
  if FSession.PersistEnabled then
    FSession.FlushPersist;
  FireHook(htTurnInterrupt, 'turn_interrupt',
    HookPayloadTurnInterrupt(FSession.Id, 'cancel'));
  FCluster.CancelSync;
  if FSession.PersistEnabled then
    FSession.FlushPersist;
end;

procedure TRuntime.RequestCancel;
begin
  { 线程安全取消经 Steer 端口偏好收敛（同 Cancel 门） }
  if (FSteer <> nil) and (FSteer.CancelPreference = cpAlwaysContinue) then
    Exit;
  if not FCluster.CancelAllowedByPreference then
    Exit;
  { M10 S6：同 Cancel，来源记 request_cancel；线程安全路径不 Flush
    （落盘由 turn 侧/后续 Cancel 承担），只读快照投递 }
  if FSession <> nil then
    FireHook(htTurnInterrupt, 'turn_interrupt',
      HookPayloadTurnInterrupt(FSession.Id, 'request_cancel'));
  FCluster.RequestCancel;
end;

{ CancelPending 已下沉 state/compact（副作用单源簇内 CancelPending） }
function TRuntime.GetState: TSessionSnapshot;
var
  LNote: string;
begin
  RequireBound;
  Result := FSession.SnapshotOf(FCluster.GetStateStr);
  LNote := FCluster.RetryNote;
  Result.RetryNote := LNote;
  if LNote <> '' then
    Result.RetryRemainMs := FCluster.RetryRemain0
  else
    Result.RetryRemainMs := 0;
end;

end.
