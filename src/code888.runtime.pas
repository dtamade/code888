unit code888.runtime;
{**
 * runtime FSM + BindSession + RunTurn（D21）。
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
  code888.runtime.steer;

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
    { 簇持有人（实现部 TRuntimeCluster；引用零拷贝） }
    FCluster: TObject;
    function GetToolLogicalRoot: string;
    function GetPermissionCanonicalRoot: string;
    function GetPermissionGitConfigStatus: TGitConfigStatus;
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
    function CurrentSessionId: string;
    { K85：绑定会话标题出口（picker rename 当前会话；RequireBound） }
    procedure SetSessionTitle(const ATitle: string);
    procedure SetProvider(const AProvider: TLLMProvider);
    procedure SetTools(const ATools: array of TToolSpec);
    procedure SetPermissionContext(const ACtx: TPermissionContext);
    procedure SetToolContext(const ACtx: TToolContext);
    { 逐命令裁决上下文（env 基线，有 IO） }
    function PrepareDecisionContext(const ASpec: TToolSpec;
      const AInput: string): TPermissionContext;
    { 逻辑根装配 }
    procedure SetLogicalRoot(const ARoot: string);
    property ToolLogicalRoot: string read GetToolLogicalRoot;
    property PermissionCanonicalRoot: string read GetPermissionCanonicalRoot;
    property PermissionGitConfigStatus: TGitConfigStatus read GetPermissionGitConfigStatus;
    { 显式沙箱档位注入 }
    procedure SetSandboxMode(const AMode: TSandboxMode);
    procedure SetMaxToolRounds(AMax: Integer);
    { Turn 预算限额（0=无限） }
    procedure SetBudgetLimits(ATokensLimit, AToolsLimit: Int64);
    { 低余量警告阈值（0=关） }
    procedure SetBudgetWarnThreshold(AThreshold: Int64);
    { doom-loop 阈值（0=关） }
    procedure SetDoomLoopThreshold(AThreshold: Integer);
    { Provider 重试策略（0=不重试） }
    procedure SetProviderRetryPolicy(AMaxRetries: Integer;
      AInitialDelayMs: Int64 = 2000; AMaxDelayMs: Int64 = 30000);
    function BuildRetryPolicy: TRetryPolicy;
    { 压缩预算（0=禁用） }
    procedure SetCompactionBudget(AMax: Integer);
    { Wave 3 刀 9：压缩旋钮/预算/总开关/摘要提供方（刀 12 路由填充后者） }
    procedure SetCompactionKnobs(ATailTurns, APreserveRecent: Integer;
      APrune: Boolean);
    procedure SetCompactionTokenBudget(ALimit: Int64);
    procedure SetCompactionAuto(AOn: Boolean);
    procedure SetCompactionProvider(const AProvider: TLLMProvider);
    { Wave 3 刀 10：每 prompt 检查点开关 + 宿主（默认关；nil=轨迹模式） }
    procedure SetCheckpointPerPrompt(AOn: Boolean);
    procedure SetCheckpointHost(const AHost: ICheckpointHost);
    procedure SetAssistantStreamCallback(ACallback: TAssistantStreamCallback);
    procedure SetTurnRestartCallback(ACallback: TRuntimeRestartCallback);
    procedure SetRetryNoteCallback(ACallback: TRetryNoteCallback);
    { 注入 hooks 注册表（nil=关闭） }
    procedure SetHookRegistry(AHooks: THookRegistry);
    { 从 TOML 应用编排 setter }
    procedure ApplyConfig(const ACfg: TConfig);
    { 工具装配合成单点 }
    procedure EnablePhase3Tools(const ACtx: TPermissionContext);
    procedure SetApprovalStore(const AStore: TApprovalStore);
    procedure SetConfirmCallback(ACallback: TConfirmCallback);    function GetApprovalStore: TApprovalStore;
    procedure EnableSessionPersist(const AHome, AWorkspaceKey: string);

    procedure RunTurnText(const UserText: string);
    procedure RunTurnMessage(const UserMessage: TMessage);
    { M8 ①: 输入队列（admit→promote 双阶段） }
    function PendingQueueCount: Integer;
    function AdmitTurnText(const UserText: string): string;
    function AdmitTurnMessage(const UserMessage: TMessage): string;
    function RunNextQueued: Boolean;
    { Wave 2 刀 5: steer（D31）——stCurrent 并入当前 turn（下一轮次边界可见），
      stNext 等价 admit 排队；返回 steer/queue id }
    function SteerTurnText(const UserText: string;
      ATarget: TSteerTarget): string;
    { steer 盒只读把手（测试/高级缝；归属仍为簇） }
    function SteerBox: TSteerBox;
    { Wave 2 刀 7：后台任务面（TUI 托盘/观测 + 测试；值拷贝查询；
      启动只经 run_agent `background:true` 分发；Cancel 不波及后台） }
    function BackgroundJobCount: Integer;
    function BackgroundJobAt(AIndex: Integer; out AId: string;
      out AStateOrd: Integer): Boolean;
    function WaitBackgroundJob(const AId: string; ATimeoutMs: Int64;
      out AOut: string; out AOk: Boolean): Boolean;
    function CancelBackgroundJob(const AId: string): Boolean;
    function PromoteBackgroundJob(const AId: string; out AOut: string;
      out AOk: Boolean): Boolean;
    { Wave 2 刀 8：插话（抢占意图；轮次边界重定向 + 批内中断剩余调用） }
    function Interject(const UserText: string): string;
    { Wave 2 刀 8：取消三态（默认 cpAlwaysStop；ask 经确认通道） }
    procedure SetCancelPreference(APref: TTurnCancelPreference);
    function CancelPreference: TTurnCancelPreference;
    procedure RestoreQueuedInputs;
    { M8 ④: 子代理控制面——句柄查询（TUI 面板/观测用；值拷贝） }
    function SubagentCount: Integer;
    function GetSubagent(AIndex: Integer): TSubagentHandle;
    procedure ResetSubagents;
    procedure Cancel;
    { M8 S14: 线程安全取消请求（server 异步 cancel 用）；见私有 RequestCancel }
    procedure RequestCancel;
    function GetState: TSessionSnapshot;
    function AgentState: TAgentState;
    { M13 TUI 分层收敛：profile 字符串 + config 经 runtime 构建权限上下文（TUI 不直连 workspace.permission） }
    procedure EnablePhase3ToolsWithProfile(const AProfileStr: string; const ACfg: TConfig);
    { Stage1 窄装配面（单源下沉簇；不透明借用零拷贝不 owns；nil 安全） }
    procedure ConfigureAssembly(const ACfgObj: TObject; const AProfileOverride: string; out AEffectiveProfile: string);
    function DescribeExecRequest(const ACfgObj: TObject; const AEffectiveProfile: string; out AReqProfile, AReqMode: string): Boolean;
    function CreateConfiguredProvider: TLLMProvider;
    { M13 TUI 分层收敛：provider/执行上下文对比经 runtime 门面（TUI 不直连 provider.assemble/runtime.env；零拷贝） }
    function ConfiguredProviderName: string;
    function CompareConfiguredProvider(const ARec: string; out ANote: string): Boolean;
    function CompareExecContext(const ARecProfile, ARecMode, AReqProfile, AReqMode: string; out ARecText, AReqText, ANote: string): Boolean;
    procedure InstallConfiguredProvider;
    function OptimizePromptOnce(const AText: string; out AOut: string): Boolean;
    { Stage2 兼容垫片（下版删除，仅转发新窄面） }
    procedure ConfigureBridge(const ACfgObj: TObject; const AProfileOverride: string; out AEffectiveProfile: string); deprecated 'use ConfigureAssembly';
    function BridgeExecRequest(const ACfgObj: TObject; const AEffectiveProfile: string; out AReqProfile, AReqMode: string): Boolean; deprecated 'use DescribeExecRequest';
    function CreateBridgeProvider: TLLMProvider; deprecated 'use CreateConfiguredProvider';
    function BridgeProviderName: string; deprecated 'use ConfiguredProviderName';
    function BridgeCompareProvider(const ARec: string; out ANote: string): Boolean; deprecated 'use CompareConfiguredProvider';
    function BridgeCompareExec(const ARecProfile, ARecMode, AReqProfile, AReqMode: string; out ARecText, AReqText, ANote: string): Boolean; deprecated 'use CompareExecContext';
    procedure BridgeInstallProvider; deprecated 'use InstallConfiguredProvider';
    function BridgeOptimizeOnce(const AText: string; out AOut: string): Boolean; deprecated 'use OptimizePromptOnce';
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

{ 重试提示文案单源 }
function RetryNoteText(AAttempt, AMax: Integer;
  const AErrorCode: string): string;

{ 倒计时衰减纯函数 }
function RetryRemainNow(ARemainMs0: Int64; ASetTick, ANowTick: UInt64): Int64;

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
  code888.runtime.cluster;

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

function RetryNoteText(AAttempt, AMax: Integer;
  const AErrorCode: string): string;
begin
  Result := '重试 ' + IntToStr(AAttempt) + '/' + IntToStr(AMax) + ' · ' + AErrorCode;
end;

function RetryRemainNow(ARemainMs0: Int64; ASetTick, ANowTick: UInt64): Int64;
var
  Elapsed: UInt64;
begin
  if (ARemainMs0 <= 0) or (ANowTick <= ASetTick) then
    Exit(ARemainMs0);
  Elapsed := ANowTick - ASetTick;
  if Int64(Elapsed) >= ARemainMs0 then
    Exit(0);
  Result := ARemainMs0 - Int64(Elapsed);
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
  IdFn := @SubagentIdSource;
  NowFn := @NowTs;
  FCluster := TRuntimeCluster.Create(IdFn, NowFn);
end;

destructor TRuntime.Destroy;
var
  C: TRuntimeCluster;
begin
  C := TRuntimeCluster(FCluster);
  if C <> nil then
    C.CancelTurnToken;
  if FSession <> nil then
    FireHook(htSessionEnd, 'session_end', HookPayloadSessionId(FSession.Id));
  if FOwnsSession and (FSession <> nil) then
    FSession.Free;
  FSession := nil;
  FProvider := nil;
  C.Free;
  FCluster := nil;
  inherited Destroy;
end;

function TRuntime.NowTs: string;
begin
  Result := FormatDateTime('%Y-%m-%dT%H:%M:%S', DateTimeNow);
end;

procedure TRuntime.SetState(const NewState: TAgentState);
begin
  TRuntimeCluster(FCluster).SetStateOrd(Ord(NewState));
end;

procedure TRuntime.SetRetryNoteCallback(ACallback: TRetryNoteCallback);
begin
  TRuntimeCluster(FCluster).SetRetryCallback(TClusterRetryNoteCb(ACallback));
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

function TRuntime.SubagentCount: Integer;
begin
  Result := TRuntimeCluster(FCluster).SubagentCount;
end;

function TRuntime.GetSubagent(AIndex: Integer): TSubagentHandle;
var
  LId, LPrompt, LCreated, LDone, LOut: string;
  LStateOrd: Integer;
  LOk: Boolean;
begin
  Result := Default(TSubagentHandle);
  TRuntimeCluster(FCluster).SubagentAt(AIndex, LId, LPrompt, LCreated, LDone,
    LOut, LStateOrd, LOk);
  Result.Id := LId;
  Result.Prompt := LPrompt;
  if (LStateOrd >= Ord(Low(TSubagentState))) and (LStateOrd <= Ord(High(TSubagentState))) then
    Result.State := TSubagentState(LStateOrd)
  else
    Result.State := ssRunning;
  Result.CreatedTs := LCreated;
  Result.DoneTs := LDone;
  Result.Output := LOut;
  Result.Ok := LOk;
end;

procedure TRuntime.ResetSubagents;
begin
  TRuntimeCluster(FCluster).ResetSubagents;
end;

procedure TRuntime.BindSession(ASession: TSession; AOwnsSession: Boolean);
begin
  if FOwnsSession and (FSession <> nil) and (FSession <> ASession) then
    FSession.Free;
  FSession := ASession;
  FOwnsSession := AOwnsSession;
  if FCluster <> nil then
    TRuntimeCluster(FCluster).BindSession(ASession);
  if ASession <> nil then
    FireHook(htSessionStart, 'session_start',
      HookPayloadSessionId(ASession.Id));
end;

function TRuntime.CurrentSessionId: string;
begin
  if FSession = nil then
    Result := ''
  else
    Result := FSession.Id;
end;

{ K85：绑定会话标题出口（RequireBound；TSession 内锁串行化） }
procedure TRuntime.SetSessionTitle(const ATitle: string);
begin
  RequireBound;
  FSession.Title := ATitle;
end;

procedure TRuntime.SetProvider(const AProvider: TLLMProvider);
begin
  FProvider := AProvider;
  if FCluster <> nil then
    TRuntimeCluster(FCluster).SetProvider(AProvider);
end;

procedure TRuntime.SetTools(const ATools: array of TToolSpec);
begin
  TRuntimeCluster(FCluster).SetTools(ATools);
end;

procedure TRuntime.SetPermissionContext(const ACtx: TPermissionContext);
begin
  TRuntimeCluster(FCluster).SetPermissionContext(ACtx);
end;

procedure TRuntime.SetToolContext(const ACtx: TToolContext);
begin
  TRuntimeCluster(FCluster).SetToolContext(ACtx);
end;

function TRuntime.PrepareDecisionContext(const ASpec: TToolSpec;
  const AInput: string): TPermissionContext;
begin
  Result := TRuntimeCluster(FCluster).PrepareDecisionContext(ASpec, AInput);
end;

procedure TRuntime.SetLogicalRoot(const ARoot: string);
begin
  TRuntimeCluster(FCluster).SetLogicalRoot(ARoot);
end;

procedure TRuntime.SetMaxToolRounds(AMax: Integer);
begin
  TRuntimeCluster(FCluster).SetMaxToolRounds(AMax);
end;

procedure TRuntime.SetSandboxMode(const AMode: TSandboxMode);
begin
  TRuntimeCluster(FCluster).SetSandboxBwrap(AMode = sbmBwrap);
end;

procedure TRuntime.SetBudgetLimits(ATokensLimit, AToolsLimit: Int64);
begin
  RequireBound;
  TRuntimeCluster(FCluster).SetBudgetLimits(ATokensLimit, AToolsLimit);
end;

procedure TRuntime.SetBudgetWarnThreshold(AThreshold: Int64);
begin
  TRuntimeCluster(FCluster).SetBudgetWarnThreshold(AThreshold);
end;

procedure TRuntime.SetDoomLoopThreshold(AThreshold: Integer);
begin
  TRuntimeCluster(FCluster).SetDoomLoopThreshold(AThreshold);
end;

procedure TRuntime.SetApprovalStore(const AStore: TApprovalStore);
begin
  TRuntimeCluster(FCluster).SetApproval(AStore);
end;

procedure TRuntime.SetConfirmCallback(ACallback: TConfirmCallback);
begin
  TRuntimeCluster(FCluster).SetConfirm(ACallback);
end;

function AutoApprovePlanCallback(const AToolName, AReason: string;
  out AApproved: Boolean; out AFeedback: string): Boolean;
begin
  AApproved := AToolName = TOOL_PLAN;
  AFeedback := '';
  Result := True;
end;

function TRuntime.GetApprovalStore: TApprovalStore;
begin
  Result := TRuntimeCluster(FCluster).GetApproval;
end;

procedure TRuntime.EnableSessionPersist(const AHome, AWorkspaceKey: string);
begin
  RequireBound;
  FSession.EnablePersist(AHome, AWorkspaceKey);
  FSession.FlushPersist;
end;

procedure TRuntime.RunTurnText(const UserText: string);
begin
  RequireBound;
  { M8 ①: admit + promote 队首——队列为空时等价原「立即跑」语义 }
  AdmitTurnText(UserText);
  RunNextQueued;
end;

function TRuntime.PendingQueueCount: Integer;
begin
  Result := TRuntimeCluster(FCluster).QueueCount;
end;

function TRuntime.AdmitTurnText(const UserText: string): string;
begin
  RequireBound;
  Result := TRuntimeCluster(FCluster).AdmitText(FSession, UserText, NowTs);
end;

function TRuntime.AdmitTurnMessage(const UserMessage: TMessage): string;
begin
  RequireBound;
  Result := TRuntimeCluster(FCluster).AdmitMessage(FSession, UserMessage, NowTs);
end;

function TRuntime.SteerTurnText(const UserText: string;
  ATarget: TSteerTarget): string;
begin
  RequireBound;
  Result := TRuntimeCluster(FCluster).SteerText(FSession, UserText, NowTs,
    ATarget);
end;

function TRuntime.SteerBox: TSteerBox;
begin
  if FCluster = nil then
    Exit(nil);
  Result := TRuntimeCluster(FCluster).SteerBox;
end;

function TRuntime.BackgroundJobCount: Integer;
begin
  if FCluster = nil then
    Exit(0);
  Result := TRuntimeCluster(FCluster).BackgroundJobCount;
end;

function TRuntime.BackgroundJobAt(AIndex: Integer; out AId: string;
  out AStateOrd: Integer): Boolean;
begin
  if FCluster = nil then
  begin
    AId := '';
    AStateOrd := 0;
    Exit(False);
  end;
  Result := TRuntimeCluster(FCluster).BackgroundJobAt(AIndex, AId,
    AStateOrd);
end;

function TRuntime.WaitBackgroundJob(const AId: string; ATimeoutMs: Int64;
  out AOut: string; out AOk: Boolean): Boolean;
begin
  RequireBound;
  Result := TRuntimeCluster(FCluster).WaitBackgroundJob(AId, FSession,
    NowTs, ATimeoutMs, AOut, AOk);
end;

function TRuntime.CancelBackgroundJob(const AId: string): Boolean;
begin
  if FCluster = nil then
    Exit(False);
  Result := TRuntimeCluster(FCluster).CancelBackgroundJob(AId);
end;

function TRuntime.PromoteBackgroundJob(const AId: string; out AOut: string;
  out AOk: Boolean): Boolean;
begin
  RequireBound;
  Result := TRuntimeCluster(FCluster).PromoteBackgroundJob(AId, FSession,
    NowTs, AOut, AOk);
end;

function TRuntime.Interject(const UserText: string): string;
begin
  RequireBound;
  Result := TRuntimeCluster(FCluster).InterjectText(FSession, UserText,
    NowTs);
end;

procedure TRuntime.SetCancelPreference(APref: TTurnCancelPreference);
begin
  if FCluster = nil then
    Exit;
  TRuntimeCluster(FCluster).SetCancelPreference(APref);
end;

function TRuntime.CancelPreference: TTurnCancelPreference;
begin
  if FCluster = nil then
    Exit(cpAlwaysStop);
  Result := TRuntimeCluster(FCluster).CancelPreference;
end;

function TRuntime.RunNextQueued: Boolean;
var
  M: TMessage;
  QId: string;
begin
  Result := False;
  RequireBound;
  if not TRuntimeCluster(FCluster).TryTakeHead(FSession, NowTs, M, QId) then
    Exit;
  RunOneTurn(M);
  Result := True;
end;

procedure TRuntime.RestoreQueuedInputs;
begin
  RequireBound;
  TRuntimeCluster(FCluster).RestoreQueue(FSession);
end;

procedure TRuntime.SetAssistantStreamCallback(ACallback: TAssistantStreamCallback);
begin
  TRuntimeCluster(FCluster).SetObserver(TClusterStreamCb(ACallback));
end;

procedure TRuntime.SetTurnRestartCallback(ACallback: TRuntimeRestartCallback);
begin
  TRuntimeCluster(FCluster).SetRestart(TClusterRestartCb(ACallback));
end;

class procedure TRuntimeTestHook.Drain(ARt: TRuntime;
  const Comp: ILLMCompletion;
  out ADeltas: specialize TArray<TStreamDelta>;
  out AThinkMsList: TInt64Array; AAbortOnCancel: Boolean = False);
begin
  TRuntimeCluster(ARt.FCluster).DrainObserved(Comp, ADeltas, AThinkMsList, AAbortOnCancel);
end;

class function TRuntimeTestHook.RetryDelay(ARt: TRuntime;
  const E: ELLMError; AAttempt: Integer): Int64;
begin
  Result := TRuntimeCluster(ARt.FCluster).RetryDelayMs(E, AAttempt);
end;

class procedure TRuntimeTestHook.SetNote(ARt: TRuntime;
  const ANote: string; ARemainMs: Int64);
begin
  TRuntimeCluster(ARt.FCluster).SetRetryNote(ANote, ARemainMs);
end;

procedure TRuntime.ApplyConfig(const ACfg: TConfig);
begin
  TRuntimeCluster(FCluster).ApplyConfig(ACfg);
end;

procedure TRuntime.EnablePhase3Tools(const ACtx: TPermissionContext);
begin
  RegisterPhase3Tools;
  SetTools(ListToolSpecs);
  SetPermissionContext(ACtx);
end;

procedure TRuntime.EnablePhase3ToolsWithProfile(const AProfileStr: string; const ACfg: TConfig);
begin
  TRuntimeCluster(FCluster).EnableWithProfile(AProfileStr, ACfg);
end;

{ 窄装配：不透明 config 借用（零拷贝不 owns；nil 安全无堆分配；单源下沉簇） }
procedure TRuntime.ConfigureAssembly(const ACfgObj: TObject;
  const AProfileOverride: string; out AEffectiveProfile: string);
begin
  TRuntimeCluster(FCluster).ConfigureAssembly(ACfgObj, AProfileOverride, AEffectiveProfile);
end;

function TRuntime.DescribeExecRequest(const ACfgObj: TObject;
  const AEffectiveProfile: string; out AReqProfile, AReqMode: string): Boolean;
begin
  Result := TRuntimeCluster(FCluster).DescribeExecRequest(ACfgObj,
    AEffectiveProfile, AReqProfile, AReqMode);
end;

function TRuntime.CreateConfiguredProvider: TLLMProvider;
begin
  Result := TRuntimeCluster(FCluster).CreateConfiguredProvider;
end;

{ TUI 装配对比经门面（簇内 assemble/env 单源；TUI 不直连） }
function TRuntime.ConfiguredProviderName: string;
begin
  Result := TRuntimeCluster(FCluster).ConfiguredProviderName;
end;

function TRuntime.CompareConfiguredProvider(const ARec: string; out ANote: string): Boolean;
begin
  Result := TRuntimeCluster(FCluster).CompareConfiguredProvider(ARec, ANote);
end;

function TRuntime.CompareExecContext(const ARecProfile, ARecMode, AReqProfile,
  AReqMode: string; out ARecText, AReqText, ANote: string): Boolean;
begin
  Result := TRuntimeCluster(FCluster).CompareExecContext(ARecProfile, ARecMode,
    AReqProfile, AReqMode, ARecText, AReqText, ANote);
end;

procedure TRuntime.InstallConfiguredProvider;
begin
  SetProvider(CreateConfiguredProvider);
end;

{ 优化单回合经门面（FProvider 引用零拷贝绑定；失败 fail-soft False，无抛穿透；单源下沉簇） }
function TRuntime.OptimizePromptOnce(const AText: string; out AOut: string): Boolean;
begin
  Result := TRuntimeCluster(FCluster).OptimizeWithProvider(FProvider, AText, AOut);
end;

procedure TRuntime.ConfigureBridge(const ACfgObj: TObject;
  const AProfileOverride: string; out AEffectiveProfile: string);
begin
  ConfigureAssembly(ACfgObj, AProfileOverride, AEffectiveProfile);
end;

function TRuntime.BridgeExecRequest(const ACfgObj: TObject;
  const AEffectiveProfile: string; out AReqProfile, AReqMode: string): Boolean;
begin
  Result := DescribeExecRequest(ACfgObj, AEffectiveProfile, AReqProfile, AReqMode);
end;

function TRuntime.CreateBridgeProvider: TLLMProvider;
begin
  Result := CreateConfiguredProvider;
end;

function TRuntime.BridgeProviderName: string;
begin
  Result := ConfiguredProviderName;
end;

function TRuntime.BridgeCompareProvider(const ARec: string; out ANote: string): Boolean;
begin
  Result := CompareConfiguredProvider(ARec, ANote);
end;

function TRuntime.BridgeCompareExec(const ARecProfile, ARecMode, AReqProfile,
  AReqMode: string; out ARecText, AReqText, ANote: string): Boolean;
begin
  Result := CompareExecContext(ARecProfile, ARecMode,
    AReqProfile, AReqMode, ARecText, AReqText, ANote);
end;

procedure TRuntime.BridgeInstallProvider;
begin
  InstallConfiguredProvider;
end;

function TRuntime.BridgeOptimizeOnce(const AText: string; out AOut: string): Boolean;
begin
  Result := OptimizePromptOnce(AText, AOut);
end;

{ per-tool 上下文注入已下沉 ops 桥；取值经簇委托不直达 Env }
function TRuntime.GetToolLogicalRoot: string;
begin
  Result := TRuntimeCluster(FCluster).GetToolLogicalRoot;
end;

function TRuntime.GetPermissionCanonicalRoot: string;
begin
  Result := TRuntimeCluster(FCluster).GetPermissionCanonicalRoot;
end;

function TRuntime.GetPermissionGitConfigStatus: TGitConfigStatus;
begin
  Result := TRuntimeCluster(FCluster).GetPermissionGitConfigStatus;
end;

procedure TRuntime.SetHookRegistry(AHooks: THookRegistry);
begin
  TRuntimeCluster(FCluster).SetHookRegistry(AHooks);
end;

function TRuntime.FireHook(AType: THookType; const AKind, APayload: string): THookFireResult;
begin
  Result := hfrContinue;
  if FCluster = nil then
    Exit;
  Result := TRuntimeCluster(FCluster).FireHook(AType, AKind, APayload);
end;

{ 压缩/消息组装已下沉 compact 簇 }
procedure TRuntime.SetCompactionBudget(AMax: Integer);
begin
  TRuntimeCluster(FCluster).SetCompactionBudget(AMax);
end;

procedure TRuntime.SetCompactionKnobs(ATailTurns, APreserveRecent: Integer;
  APrune: Boolean);
begin
  TRuntimeCluster(FCluster).SetCompactionKnobs(ATailTurns, APreserveRecent,
    APrune);
end;

procedure TRuntime.SetCompactionTokenBudget(ALimit: Int64);
begin
  TRuntimeCluster(FCluster).SetCompactionTokenBudget(ALimit);
end;

procedure TRuntime.SetCompactionAuto(AOn: Boolean);
begin
  TRuntimeCluster(FCluster).SetCompactionAuto(AOn);
end;

procedure TRuntime.SetCompactionProvider(const AProvider: TLLMProvider);
begin
  TRuntimeCluster(FCluster).SetCompactionProvider(AProvider);
end;

procedure TRuntime.SetCheckpointPerPrompt(AOn: Boolean);
begin
  TRuntimeCluster(FCluster).SetCheckpointPerPrompt(AOn);
end;

procedure TRuntime.SetCheckpointHost(const AHost: ICheckpointHost);
begin
  TRuntimeCluster(FCluster).SetCheckpointHost(AHost);
end;

procedure TRuntime.SetProviderRetryPolicy(AMaxRetries: Integer;
  AInitialDelayMs: Int64; AMaxDelayMs: Int64);
begin
  TRuntimeCluster(FCluster).SetRetryPolicy(AMaxRetries, AInitialDelayMs, AMaxDelayMs);
end;

function TRuntime.BuildRetryPolicy: TRetryPolicy;
begin
  Result := TRuntimeCluster(FCluster).BuildRetryPolicy;
end;

procedure TRuntime.RunTurnMessage(const UserMessage: TMessage);
begin
  RequireBound;
  { M8 ①: admit + promote 队首——队列为空时等价原「立即跑」语义 }
  AdmitTurnMessage(UserMessage);
  RunNextQueued;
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

  LOrd := TRuntimeCluster(FCluster).GetStateOrd;
  LStr := TRuntimeCluster(FCluster).GetStateStr;
  if not (TAgentState(LOrd) in [asIdle, asCancelled, asFailed, asCompleting]) then
    raise ERuntimeError.Create('illegal turn from state ' + LStr);

  if TAgentState(LOrd) = asCompleting then
    SetState(asIdle);

  try
    TRuntimeCluster(FCluster).RunTurn(UserMessage);
  except
    on E: EClusterRuntimeError do
      raise ERuntimeError.Create(E.Message);
  end;
end;

procedure TRuntime.Cancel;
begin
  if FSession = nil then
  begin
    TRuntimeCluster(FCluster).SetStateOrd(Ord(asCancelled));
    Exit;
  end;
  { 刀 8：取消三态门（continue=无操作；ask=确认通道，默认停） }
  if not TRuntimeCluster(FCluster).CancelAllowedByPreference then
    Exit;
  TRuntimeCluster(FCluster).CancelSync;
  if FSession.PersistEnabled then
    FSession.FlushPersist;
end;

procedure TRuntime.RequestCancel;
begin
  if not TRuntimeCluster(FCluster).CancelAllowedByPreference then
    Exit;
  TRuntimeCluster(FCluster).RequestCancel;
end;

{ CancelPending 已下沉 state/compact（副作用单源簇内 CancelPending） }
function TRuntime.GetState: TSessionSnapshot;
var
  LNote: string;
begin
  RequireBound;
  Result := FSession.SnapshotOf(TRuntimeCluster(FCluster).GetStateStr);
  LNote := TRuntimeCluster(FCluster).RetryNote;
  Result.RetryNote := LNote;
  if LNote <> '' then
    Result.RetryRemainMs := TRuntimeCluster(FCluster).RetryRemain0
  else
    Result.RetryRemainMs := 0;
end;

function TRuntime.AgentState: TAgentState;
begin
  Result := TAgentState(TRuntimeCluster(FCluster).GetStateOrd);
end;

end.
