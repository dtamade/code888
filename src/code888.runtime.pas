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
  code888.runtime.steer,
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
    procedure RunTurnText(const UserText: string);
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
