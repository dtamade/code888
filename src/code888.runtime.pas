unit code888.runtime;
{**
 * runtime 门面（8+5 收敛：本类仅 8 方法 + 五端口转发）。
 *
 * 8 方法（主面，长期稳定）：BindSession / SetProvider / SetTools /
 * RunTurnText / RunTurnMessage / GetState / Cancel / RequestCancel
 * （AgentState 为 GetState 别名，已 deprecated，不计第 9 个）。
 * 五端口（code888.runtime.ports 借用视图，经 Queue/Steer/Jobs/
 * Subagents/Assembly 访问器取得，TRuntime 持有，调用方不得 Free）：
 * 其余 queue/steer/jobs/subagent/compact/assembly 面一律经端口窄转发
 * （含 Set*→Assembly、Run*→Queue、Cancel→Steer 三族收敛），
 * 实现仍在各 runtime.* 单元（queue/steer/jobs/subagent/compact/cluster）。
 * 兼容垫片：8+5 之外的方法保留一轮 deprecated（REMOVAL_IN next-round，
 * 下一轮删除，调用方迁往端口）；Bridge*8 同轮下线。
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
    { 五端口窄转发（借用视图；调用方不得 Free；新代码一律走端口） }
    function Queue: TRuntimeQueuePort;
    function Steer: TRuntimeSteerPort;
    function Jobs: TRuntimeJobsPort;
    function Subagents: TRuntimeSubagentPort;
    function Assembly: TRuntimeAssemblyPort;
    function CurrentSessionId: string; deprecated 'use Assembly.SessionId; REMOVAL_IN next-round';
    { K85：绑定会话标题出口（picker rename 当前会话；RequireBound） }
    procedure SetSessionTitle(const ATitle: string); deprecated 'use Assembly.SetSessionTitle; REMOVAL_IN next-round';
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
    { 兼容读取垫（保留一轮，经 Assembly 端口转发；REMOVAL_IN next-round） }
    property ToolLogicalRoot: string read GetToolLogicalRoot;
    property PermissionCanonicalRoot: string read GetPermissionCanonicalRoot;
    property PermissionGitConfigStatus: TGitConfigStatus read GetPermissionGitConfigStatus;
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
    procedure RunTurnMessage(const UserMessage: TMessage);
    { M8 ①: 输入队列（admit→promote 双阶段；经 Queue 端口） }
    function PendingQueueCount: Integer; deprecated 'use Queue.Count; REMOVAL_IN next-round';
    function AdmitTurnText(const UserText: string): string; deprecated 'use Queue.AdmitText; REMOVAL_IN next-round';
    function AdmitTurnMessage(const UserMessage: TMessage): string; deprecated 'use Queue.AdmitMessage; REMOVAL_IN next-round';
    function RunNextQueued: Boolean; deprecated 'use Queue.RunNext; REMOVAL_IN next-round';
    { Wave 2 刀 5: steer（D31）——stCurrent 并入当前 turn（下一轮次边界可见），
      stNext 等价 admit 排队；返回 steer/queue id }
    function SteerTurnText(const UserText: string;
      ATarget: TSteerTarget): string; deprecated 'use Steer.SteerText; REMOVAL_IN next-round';
    { steer 盒只读把手（测试/高级缝；归属仍为簇） }
    function SteerBox: TSteerBox; deprecated 'use Steer.Box; REMOVAL_IN next-round';
    { Wave 2 刀 7：后台任务面（TUI 托盘/观测 + 测试；值拷贝查询；
      启动只经 run_agent `background:true` 分发；Cancel 不波及后台） }
    function BackgroundJobCount: Integer; deprecated 'use Jobs.Count; REMOVAL_IN next-round';
    function BackgroundJobAt(AIndex: Integer; out AId: string;
      out AStateOrd: Integer): Boolean; deprecated 'use Jobs.At; REMOVAL_IN next-round';
    function WaitBackgroundJob(const AId: string; ATimeoutMs: Int64;
      out AOut: string; out AOk: Boolean): Boolean; deprecated 'use Jobs.Wait; REMOVAL_IN next-round';
    function CancelBackgroundJob(const AId: string): Boolean; deprecated 'use Jobs.Cancel; REMOVAL_IN next-round';
    function PromoteBackgroundJob(const AId: string; out AOut: string;
      out AOk: Boolean): Boolean; deprecated 'use Jobs.Promote; REMOVAL_IN next-round';
    { Wave 2 刀 8：插话（抢占意图；轮次边界重定向 + 批内中断剩余调用） }
    function Interject(const UserText: string): string; deprecated 'use Steer.Interject; REMOVAL_IN next-round';
    { Wave 2 刀 8：取消三态（默认 cpAlwaysStop；ask 经确认通道） }
    procedure SetCancelPreference(APref: TTurnCancelPreference); deprecated 'use Steer.SetCancelPreference; REMOVAL_IN next-round';
    function CancelPreference: TTurnCancelPreference; deprecated 'use Steer.CancelPreference; REMOVAL_IN next-round';
    procedure RestoreQueuedInputs; deprecated 'use Queue.Restore; REMOVAL_IN next-round';
    { M8 ④: 子代理控制面——句柄查询（TUI 面板/观测用；值拷贝） }
    function SubagentCount: Integer; deprecated 'use Subagents.Count; REMOVAL_IN next-round';
    function GetSubagent(AIndex: Integer): TSubagentHandle; deprecated 'use Subagents.At; REMOVAL_IN next-round';
    procedure ResetSubagents; deprecated 'use Subagents.Reset; REMOVAL_IN next-round';
    procedure Cancel;
    { M8 S14: 线程安全取消请求（server 异步 cancel 用）；见私有 RequestCancel }
    procedure RequestCancel;
    function GetState: TSessionSnapshot;
    function AgentState: TAgentState; deprecated 'use GetState; REMOVAL_IN next-round';
    { M13 TUI 分层收敛：profile 字符串 + config 经 runtime 构建权限上下文（TUI 不直连 workspace.permission） }
    procedure EnablePhase3ToolsWithProfile(const AProfileStr: string; const ACfg: TConfig); deprecated 'use Assembly.EnablePhase3ToolsWithProfile; REMOVAL_IN next-round';
    { Stage1 窄装配面（单源下沉簇；不透明借用零拷贝不 owns；nil 安全） }
    procedure ConfigureAssembly(const ACfgObj: TObject; const AProfileOverride: string; out AEffectiveProfile: string); deprecated 'use Assembly.ConfigureAssembly; REMOVAL_IN next-round';
    function DescribeExecRequest(const ACfgObj: TObject; const AEffectiveProfile: string; out AReqProfile, AReqMode: string): Boolean; deprecated 'use Assembly.DescribeExecRequest; REMOVAL_IN next-round';
    function CreateConfiguredProvider: TLLMProvider; deprecated 'use Assembly.CreateConfiguredProvider; REMOVAL_IN next-round';
    { M13 TUI 分层收敛：provider/执行上下文对比经 runtime 门面（TUI 不直连 provider.assemble/runtime.env；零拷贝） }
    function ConfiguredProviderName: string; deprecated 'use Assembly.ConfiguredProviderName; REMOVAL_IN next-round';
    function CompareConfiguredProvider(const ARec: string; out ANote: string): Boolean; deprecated 'use Assembly.CompareConfiguredProvider; REMOVAL_IN next-round';
    function CompareExecContext(const ARecProfile, ARecMode, AReqProfile, AReqMode: string; out ARecText, AReqText, ANote: string): Boolean; deprecated 'use Assembly.CompareExecContext; REMOVAL_IN next-round';
    procedure InstallConfiguredProvider; deprecated 'use Assembly.InstallConfiguredProvider; REMOVAL_IN next-round';
    function OptimizePromptOnce(const AText: string; out AOut: string): Boolean; deprecated 'use Assembly.OptimizePromptOnce; REMOVAL_IN next-round';
    { Stage2 兼容垫片（下一轮删除，仅转发端口装配面；REMOVAL_IN next-round） }
    procedure ConfigureBridge(const ACfgObj: TObject; const AProfileOverride: string; out AEffectiveProfile: string); deprecated 'use ConfigureAssembly; REMOVAL_IN next-round';
    function BridgeExecRequest(const ACfgObj: TObject; const AEffectiveProfile: string; out AReqProfile, AReqMode: string): Boolean; deprecated 'use DescribeExecRequest; REMOVAL_IN next-round';
    function CreateBridgeProvider: TLLMProvider; deprecated 'use CreateConfiguredProvider; REMOVAL_IN next-round';
    function BridgeProviderName: string; deprecated 'use ConfiguredProviderName; REMOVAL_IN next-round';
    function BridgeCompareProvider(const ARec: string; out ANote: string): Boolean; deprecated 'use CompareConfiguredProvider; REMOVAL_IN next-round';
    function BridgeCompareExec(const ARecProfile, ARecMode, AReqProfile, AReqMode: string; out ARecText, AReqText, ANote: string): Boolean; deprecated 'use CompareExecContext; REMOVAL_IN next-round';
    procedure BridgeInstallProvider; deprecated 'use InstallConfiguredProvider; REMOVAL_IN next-round';
    function BridgeOptimizeOnce(const AText: string; out AOut: string): Boolean; deprecated 'use OptimizePromptOnce; REMOVAL_IN next-round';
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
  IdFn := @SubagentIdSource;
  NowFn := @NowTs;
  FCluster := TRuntimeCluster.Create(IdFn, NowFn);
  { 五端口装配（借用簇 + 宿主上下文回调；任一构造失败由调用方释放本实例） }
  FQueue := TRuntimeQueuePort.Create(FCluster, @BoundSession, @NowTs,
    @RunOneTurn);
  FSteer := TRuntimeSteerPort.Create(FCluster, @BoundSession, @NowTs);
  FJobs := TRuntimeJobsPort.Create(FCluster, @BoundSession, @NowTs);
  FSubagents := TRuntimeSubagentPort.Create(FCluster);
  FAssembly := TRuntimeAssemblyPort.Create(FCluster, @BoundSession,
    @BoundProvider, @SetProvider);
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

procedure TRuntime.SetRetryNoteCallback(ACallback: TRetryNoteCallback);
begin
  FAssembly.SetRetryNoteCallback(TClusterRetryNoteCb(ACallback));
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
  Result := FSubagents.Count;
end;

function TRuntime.GetSubagent(AIndex: Integer): TSubagentHandle;
var
  LStateOrd: Integer;
  LOk: Boolean;
begin
  { 经 Subagents 端口收敛：Count/Reset 已一行转发；取值经簇直取保持
    门面句柄类型（端口域句柄分属不同单元类型，下一轮归一后改一行转发） }
  Result := Default(TSubagentHandle);
  if FSubagents = nil then
    Exit;
  LStateOrd := 0;
  LOk := False;
  FCluster.SubagentAt(AIndex, Result.Id, Result.Prompt, Result.CreatedTs,
    Result.DoneTs, Result.Output, LStateOrd, LOk);
  if (LStateOrd >= Ord(Low(TSubagentState))) and
     (LStateOrd <= Ord(High(TSubagentState))) then
    Result.State := TSubagentState(LStateOrd)
  else
    Result.State := ssRunning;
  Result.Ok := LOk;
end;

procedure TRuntime.ResetSubagents;
begin
  FSubagents.Reset;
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

function TRuntime.CurrentSessionId: string;
begin
  Result := FAssembly.SessionId;
end;

{ K85：绑定会话标题出口（RequireBound；TSession 内锁串行化；经 Assembly 端口） }
procedure TRuntime.SetSessionTitle(const ATitle: string);
begin
  RequireBound;
  FAssembly.SetSessionTitle(ATitle);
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

function AutoApprovePlanCallback(const AToolName, AReason: string;
  out AApproved: Boolean; out AFeedback: string): Boolean;
begin
  AApproved := AToolName = TOOL_PLAN;
  AFeedback := '';
  Result := True;
end;

function TRuntime.GetApprovalStore: TApprovalStore;
begin
  Result := FAssembly.GetApprovalStore;
end;

procedure TRuntime.EnableSessionPersist(const AHome, AWorkspaceKey: string);
begin
  RequireBound;
  FAssembly.EnableSessionPersist(AHome, AWorkspaceKey);
end;

procedure TRuntime.RunTurnText(const UserText: string);
begin
  RequireBound;
  { M8 ①: admit + promote 队首——队列为空时等价原「立即跑」语义（经端口） }
  FQueue.AdmitText(UserText);
  FQueue.RunNext;
end;

function TRuntime.PendingQueueCount: Integer;
begin
  { 经 Queue 端口收敛（与 FCluster.QueueCount 同源） }
  Result := FQueue.Count;
end;

function TRuntime.AdmitTurnText(const UserText: string): string;
begin
  RequireBound;
  Result := FQueue.AdmitText(UserText);
end;

function TRuntime.AdmitTurnMessage(const UserMessage: TMessage): string;
begin
  RequireBound;
  Result := FQueue.AdmitMessage(UserMessage);
end;

function TRuntime.SteerTurnText(const UserText: string;
  ATarget: TSteerTarget): string;
begin
  RequireBound;
  Result := FSteer.SteerText(UserText, ATarget);
end;

function TRuntime.SteerBox: TSteerBox;
begin
  if (FCluster = nil) or (FSteer = nil) then
    Exit(nil);
  Result := FSteer.Box;
end;

function TRuntime.BackgroundJobCount: Integer;
begin
  if (FCluster = nil) or (FJobs = nil) then
    Exit(0);
  Result := FJobs.Count;
end;

function TRuntime.BackgroundJobAt(AIndex: Integer; out AId: string;
  out AStateOrd: Integer): Boolean;
begin
  if (FCluster = nil) or (FJobs = nil) then
  begin
    AId := '';
    AStateOrd := 0;
    Exit(False);
  end;
  Result := FJobs.At(AIndex, AId, AStateOrd);
end;

function TRuntime.WaitBackgroundJob(const AId: string; ATimeoutMs: Int64;
  out AOut: string; out AOk: Boolean): Boolean;
begin
  RequireBound;
  Result := FJobs.Wait(AId, ATimeoutMs, AOut, AOk);
end;

function TRuntime.CancelBackgroundJob(const AId: string): Boolean;
begin
  if (FCluster = nil) or (FJobs = nil) then
    Exit(False);
  Result := FJobs.Cancel(AId);
end;

function TRuntime.PromoteBackgroundJob(const AId: string; out AOut: string;
  out AOk: Boolean): Boolean;
begin
  RequireBound;
  Result := FJobs.Promote(AId, AOut, AOk);
end;

function TRuntime.Interject(const UserText: string): string;
begin
  RequireBound;
  Result := FSteer.Interject(UserText);
end;

procedure TRuntime.SetCancelPreference(APref: TTurnCancelPreference);
begin
  if (FCluster = nil) or (FSteer = nil) then
    Exit;
  FSteer.SetCancelPreference(APref);
end;

function TRuntime.CancelPreference: TTurnCancelPreference;
begin
  if (FCluster = nil) or (FSteer = nil) then
    Exit(cpAlwaysStop);
  Result := FSteer.CancelPreference;
end;

function TRuntime.RunNextQueued: Boolean;
begin
  RequireBound;
  Result := FQueue.RunNext;
end;

procedure TRuntime.RestoreQueuedInputs;
begin
  RequireBound;
  FQueue.Restore;
end;

procedure TRuntime.SetAssistantStreamCallback(ACallback: TAssistantStreamCallback);
begin
  FAssembly.SetAssistantStreamCallback(TClusterStreamCb(ACallback));
end;

procedure TRuntime.SetTurnRestartCallback(ACallback: TRuntimeRestartCallback);
begin
  FAssembly.SetTurnRestartCallback(TClusterRestartCb(ACallback));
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

procedure TRuntime.ApplyConfig(const ACfg: TConfig);
begin
  FAssembly.ApplyConfig(ACfg);
end;

procedure TRuntime.EnablePhase3Tools(const ACtx: TPermissionContext);
begin
  FAssembly.EnablePhase3Tools(ACtx);
end;

procedure TRuntime.EnablePhase3ToolsWithProfile(const AProfileStr: string; const ACfg: TConfig);
begin
  FAssembly.EnablePhase3ToolsWithProfile(AProfileStr, ACfg);
end;

{ 窄装配：不透明 config 借用（零拷贝不 owns；nil 安全无堆分配；单源下沉簇；经 Assembly 端口） }
procedure TRuntime.ConfigureAssembly(const ACfgObj: TObject;
  const AProfileOverride: string; out AEffectiveProfile: string);
begin
  FAssembly.ConfigureAssembly(ACfgObj, AProfileOverride, AEffectiveProfile);
end;

function TRuntime.DescribeExecRequest(const ACfgObj: TObject;
  const AEffectiveProfile: string; out AReqProfile, AReqMode: string): Boolean;
begin
  Result := FAssembly.DescribeExecRequest(ACfgObj,
    AEffectiveProfile, AReqProfile, AReqMode);
end;

function TRuntime.CreateConfiguredProvider: TLLMProvider;
begin
  Result := FAssembly.CreateConfiguredProvider;
end;

{ TUI 装配对比经门面（簇内 assemble/env 单源；TUI 不直连；经 Assembly 端口） }
function TRuntime.ConfiguredProviderName: string;
begin
  Result := FAssembly.ConfiguredProviderName;
end;

function TRuntime.CompareConfiguredProvider(const ARec: string; out ANote: string): Boolean;
begin
  Result := FAssembly.CompareConfiguredProvider(ARec, ANote);
end;

function TRuntime.CompareExecContext(const ARecProfile, ARecMode, AReqProfile,
  AReqMode: string; out ARecText, AReqText, ANote: string): Boolean;
begin
  Result := FAssembly.CompareExecContext(ARecProfile, ARecMode,
    AReqProfile, AReqMode, ARecText, AReqText, ANote);
end;

procedure TRuntime.InstallConfiguredProvider;
begin
  FAssembly.InstallConfiguredProvider;
end;

{ 优化单回合经门面（FProvider 引用零拷贝绑定；失败 fail-soft False，无抛穿透；单源下沉簇） }
function TRuntime.OptimizePromptOnce(const AText: string; out AOut: string): Boolean;
begin
  Result := FAssembly.OptimizePromptOnce(AText, AOut);
end;

procedure TRuntime.ConfigureBridge(const ACfgObj: TObject;
  const AProfileOverride: string; out AEffectiveProfile: string);
begin
  FAssembly.ConfigureAssembly(ACfgObj, AProfileOverride, AEffectiveProfile);
end;

function TRuntime.BridgeExecRequest(const ACfgObj: TObject;
  const AEffectiveProfile: string; out AReqProfile, AReqMode: string): Boolean;
begin
  Result := FAssembly.DescribeExecRequest(ACfgObj, AEffectiveProfile,
    AReqProfile, AReqMode);
end;

function TRuntime.CreateBridgeProvider: TLLMProvider;
begin
  Result := FAssembly.CreateConfiguredProvider;
end;

function TRuntime.BridgeProviderName: string;
begin
  Result := FAssembly.ConfiguredProviderName;
end;

function TRuntime.BridgeCompareProvider(const ARec: string; out ANote: string): Boolean;
begin
  Result := FAssembly.CompareConfiguredProvider(ARec, ANote);
end;

function TRuntime.BridgeCompareExec(const ARecProfile, ARecMode, AReqProfile,
  AReqMode: string; out ARecText, AReqText, ANote: string): Boolean;
begin
  Result := FAssembly.CompareExecContext(ARecProfile, ARecMode,
    AReqProfile, AReqMode, ARecText, AReqText, ANote);
end;

procedure TRuntime.BridgeInstallProvider;
begin
  FAssembly.InstallConfiguredProvider;
end;

function TRuntime.BridgeOptimizeOnce(const AText: string; out AOut: string): Boolean;
begin
  Result := FAssembly.OptimizePromptOnce(AText, AOut);
end;

{ per-tool 上下文注入已下沉 ops 桥；取值经 Assembly 端口不直达 Env }
function TRuntime.GetToolLogicalRoot: string;
begin
  Result := FAssembly.ToolLogicalRoot;
end;

function TRuntime.GetPermissionCanonicalRoot: string;
begin
  Result := FAssembly.PermissionCanonicalRoot;
end;

function TRuntime.GetPermissionGitConfigStatus: TGitConfigStatus;
begin
  Result := FAssembly.PermissionGitConfigStatus;
end;

procedure TRuntime.SetHookRegistry(AHooks: THookRegistry);
begin
  FAssembly.SetHookRegistry(AHooks);
end;

function TRuntime.FireHook(AType: THookType; const AKind, APayload: string): THookFireResult;
begin
  Result := hfrContinue;
  if FCluster = nil then
    Exit;
  Result := FCluster.FireHook(AType, AKind, APayload);
end;

{ 压缩/消息组装已下沉 compact 簇；经 Assembly 端口收敛 }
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

procedure TRuntime.SetProviderRetryPolicy(AMaxRetries: Integer;
  AInitialDelayMs: Int64; AMaxDelayMs: Int64);
begin
  FAssembly.SetProviderRetryPolicy(AMaxRetries, AInitialDelayMs, AMaxDelayMs);
end;

function TRuntime.BuildRetryPolicy: TRetryPolicy;
begin
  Result := FAssembly.BuildRetryPolicy;
end;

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

function TRuntime.AgentState: TAgentState;
begin
  Result := TAgentState(FCluster.GetStateOrd);
end;

end.
