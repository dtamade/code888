unit code888.runtime.ports;

{**
 * runtime 五端口窄转发（8+5 收敛：TRuntime 仅 8 方法 + 本单元五端口）。
 *
 * 8 方法（TRuntime 主面）：BindSession / SetProvider / SetTools /
 * RunTurnText / RunTurnMessage / GetState / Cancel / RequestCancel
 * （AgentState 为 GetState 别名，不计第 9 个）。
 * 五端口（本单元借用视图，TRuntime 持有，调用方不得 Free）：
 * Queue（queue 输入队列）/ Steer（steer 追问+插话+取消偏好）/
 * Jobs（jobs 后台任务）/ Subagents（subagent 登记簿）/
 * Assembly（compact 压缩+检查点+预算/重试+装配/环境/回调装配面；
 * cluster 归 assembly 实现）。
 * 实现仍在各 runtime.* 单元（queue/steer/jobs/subagent/compact/cluster）；
 * 本单元仅一行薄转发，无业务逻辑。
 * 零拷贝：协作件对象引用借用（不 owns）；open array/const/out 透传；
 * 字符串为引用计数共享，无逐元复制，无新增堆分配。
 * 异常路径：未绑定会话经 EClusterRuntimeError（簇错单族）；
 * 门面兼容垫片保留自身 RequireBound（ERuntimeError）后再委托，
 * 旧调用方行为逐行不变；blank steer/interject 由簇内原样拒绝。
 * 分层：L3 runtime 域内聚（queue/steer/jobs/subagent/compact/cluster 均为 L3，
 * protocol/session/provider/tools/hooks/config/permission 均为 L1/L2 朝内）；
 * 本单元不新增 core 依赖（仅 agent.retry 类型复用）。
 * 对照 grok-build ToolCallContext 调用期取值（借上下文回调供给，
 * 拒构造期快照）+ opencode BackgroundJob 窄面（借 started/running/done
 * 状态机）+ codex SessionTask 显式能力束（借端口分组显式化）。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,          { R-B52：TStringArray（待接受规则文本清单） }
  nextpas.core.agent.retry,
  nextpas.core.thread.intf,   { K74：IThreadPool（异步 turn 的续跑/turn 池） }
  code888.protocol,
  code888.session,
  code888.provider,
  code888.tools,
  code888.hooks,
  code888.config,
  code888.workspace.permission,
  code888.runtime.queue,
  code888.runtime.steer,
  code888.runtime.jobs,
  code888.runtime.subagent,
  code888.runtime.compact,
  code888.runtime.turn,       { K74：TTurnMachine（异步 turn 的机器） }
  code888.runtime.request,    { K74：TProcDone（机器收尾钩子签名） }
  code888.runtime.cluster,
  code888.tools.assemble,
  code888.tools.mcp.store;

type
  { 宿主上下文回调（TRuntime 绑定私有访问器；端口零拥有零快照，调用期解引） }
  TPortsSessionFn = function: TSession of object;
  TPortsNowFn = function: string of object;
  TPortsTurnFn = procedure(const AMsg: TMessage) of object;
  { K74 异步 turn 回调：起机器（带泵面）+ 挂收尾钩子 + 跑首段，返回机器
    （nil = 未提供泵面/异步面，调用方退回同步 TPortsTurnFn）。 }
  TPortsTurnMachineFn = function(const AMsg: TMessage;
    const APump: ILLMPumpSubmit; const APool: IThreadPool;
    AOnDone: TProcDone; AOnDoneCtx: Pointer): Boolean of object;
  TPortsProviderFn = function: TLLMProvider of object;
  TPortsSetProviderProc = procedure(const AProvider: TLLMProvider) of object;

  { 输入队列端口（admit→promote 双阶段；RunNext=取队首+门控单轮） }
  TRuntimeQueuePort = class
  private
    FCluster: TRuntimeCluster;
    FSessionFn: TPortsSessionFn;
    FNowFn: TPortsNowFn;
    FTurnFn: TPortsTurnFn;
    FTurnMachineFn: TPortsTurnMachineFn;   { K74 异步面；nil = 未绑定 }
    function RequireSession: TSession;
    function RequireNow: string;
  public
    constructor Create(ACluster: TRuntimeCluster;
      ASessionFn: TPortsSessionFn; ANowFn: TPortsNowFn;
      ATurnFn: TPortsTurnFn);
    function Count: Integer;
    function AdmitText(const AUserText: string): string;
    function AdmitMessage(const AUserMessage: TMessage): string;
    function RunNext: Boolean;
    { K74 异步：取队首交给异步面。False = 队列空 或 未绑定异步面。 }
    function RunNextMachine(const APump: ILLMPumpSubmit; const APool: IThreadPool;
      AOnDone: TProcDone; AOnDoneCtx: Pointer): Boolean;
    procedure BindTurnMachine(AProc: TPortsTurnMachineFn);
    procedure Restore;
  end;

  { 追问/插话/取消偏好端口（stCurrent 进盒，stNext 等价排队） }
  TRuntimeSteerPort = class
  private
    FCluster: TRuntimeCluster;
    FSessionFn: TPortsSessionFn;
    FNowFn: TPortsNowFn;
    function RequireSession: TSession;
  public
    constructor Create(ACluster: TRuntimeCluster;
      ASessionFn: TPortsSessionFn; ANowFn: TPortsNowFn);
    function SteerText(const AUserText: string;
      ATarget: TSteerTarget): string;
    function Box: TSteerBox;
    function Interject(const AUserText: string): string;
    procedure SetCancelPreference(APref: TTurnCancelPreference);
    function CancelPreference: TTurnCancelPreference;
  end;

  { 后台任务端口（启动只经 run_agent 分发；值拷贝查询） }
  TRuntimeJobsPort = class
  private
    FCluster: TRuntimeCluster;
    FSessionFn: TPortsSessionFn;
    FNowFn: TPortsNowFn;
    function RequireSession: TSession;
  public
    constructor Create(ACluster: TRuntimeCluster;
      ASessionFn: TPortsSessionFn; ANowFn: TPortsNowFn);
    function Count: Integer;
    function At(AIndex: Integer; out AId: string;
      out AStateOrd: Integer): Boolean;
    function Wait(const AId: string; ATimeoutMs: Int64;
      out AOut: string; out AOk: Boolean): Boolean;
    function Cancel(const AId: string): Boolean;
    function Promote(const AId: string; out AOut: string;
      out AOk: Boolean): Boolean;
    { P2-4 宿主节拍收割透出（无前台 turn 时推进心跳 + 终态落轨；
      ASession=nil 即只推心跳不落轨；返回收割到的终态数）。 }
    function Tick(ASession: TSession; const ANowTs: string): Integer;
    function BeatOf(const AId: string; out ABeat: Int64): Boolean;
    { P2-5 状态快照透出（单锁整表值拷贝，只读不收割；宿主节拍驱动与
      观测面板共用，收割语义恒归 Tick/Wait/Drain）。 }
    function Snapshots: TJobSnapshotArray;
  end;

  { 子代理端口（句柄值拷贝查询；登记簿弱引用语义保持） }
  TRuntimeSubagentPort = class
  private
    FCluster: TRuntimeCluster;
  public
    constructor Create(ACluster: TRuntimeCluster);
    function Count: Integer;
    function At(AIndex: Integer): TSubagentHandle;
    procedure Reset;
  end;

  { 装配端口（单源下沉簇；DI 引用零拷贝借用不 owns；nil 安全） }
  TRuntimeAssemblyPort = class
  private
    FCluster: TRuntimeCluster;
    FSessionFn: TPortsSessionFn;
    FProviderFn: TPortsProviderFn;
    FSetProviderFn: TPortsSetProviderProc;
    function RequireSession: TSession;
  public
    constructor Create(ACluster: TRuntimeCluster;
      ASessionFn: TPortsSessionFn; AProviderFn: TPortsProviderFn;
      ASetProviderFn: TPortsSetProviderProc);
    { ── 窄装配单源 ── }
    procedure ConfigureAssembly(const ACfgObj: TObject;
      const AProfileOverride: string; out AEffectiveProfile: string);
    function DescribeExecRequest(const ACfgObj: TObject;
      const AEffectiveProfile: string; out AReqProfile,
      AReqMode: string): Boolean;
    function CreateConfiguredProvider: TLLMProvider;
    function ConfiguredProviderName: string;
    function CompareConfiguredProvider(const ARec: string;
      out ANote: string): Boolean;
    function CompareExecContext(const ARecProfile, ARecMode, AReqProfile,
      AReqMode: string; out ARecText, AReqText, ANote: string): Boolean;
    procedure InstallConfiguredProvider;
    { T-23：模型/强度切换（校验归调用方；本端口只落值 + 下发 + 记 meta；
      AKeepModel/AKeepEffort=True = 该维保持现状） }
    procedure SelectModel(const AModel, AEffort: string;
      AKeepModel: Boolean = False; AKeepEffort: Boolean = False);
    function EffectiveModelName: string;
    function EffectiveEffort: string;
    function OptimizePromptOnce(const AText: string;
      out AOut: string): Boolean;
    { ── 压缩/检查点 ── }
    procedure SetCompactionBudget(AMax: Integer);
    procedure SetCompactionOptions(const AOptions: TCompactionOptions);
    function GetCompactionOptions: TCompactionOptions;
    procedure SetCompactionKnobs(ATailTurns, APreserveRecent: Integer;
      APrune: Boolean);
    procedure SetCompactionTokenBudget(ALimit: Int64);
    procedure SetCompactionAuto(AOn: Boolean);
    procedure SetCompactionProvider(const AProvider: TLLMProvider);
    procedure SetCheckpointPerPrompt(AOn: Boolean);
    procedure SetCheckpointHost(const AHost: ICheckpointHost);
    { ── 配置/预算/重试 ── }
    procedure ApplyConfig(const ACfg: TConfig);
    { T-31：workflow.max_steps 快照（0 = 不额外限步） }
    function WorkflowMaxSteps: Integer;
    procedure SetMaxToolRounds(AMax: Integer);
    procedure SetBudgetLimits(ATokensLimit, AToolsLimit: Int64);
    procedure SetBudgetWarnThreshold(AThreshold: Int64);
    procedure SetDoomLoopThreshold(AThreshold: Integer);
    procedure SetProviderRetryPolicy(AMaxRetries: Integer;
      AInitialDelayMs: Int64 = 2000; AMaxDelayMs: Int64 = 30000);
    function BuildRetryPolicy: TRetryPolicy;
    { ── 环境/权限上下文 ── }
    procedure SetPermissionContext(const ACtx: TPermissionContext);
    procedure SetToolContext(const ACtx: TToolContext);
    function PrepareDecisionContext(const ASpec: TToolSpec;
      const AInput: string): TPermissionContext;
    procedure SetLogicalRoot(const ARoot: string);
    function ToolLogicalRoot: string;
    function PermissionCanonicalRoot: string;
    function PermissionGitConfigStatus: TGitConfigStatus;
    procedure SetSandboxBwrap(AUseBwrap: Boolean);
    { ── 回调/hooks/审批 ── }
    procedure SetAssistantStreamCallback(ACallback: TClusterStreamCb);
    procedure SetTurnRestartCallback(ACallback: TClusterRestartCb);
    procedure SetRetryNoteCallback(ACallback: TClusterRetryNoteCb);
    procedure SetHookRegistry(AHooks: THookRegistry);
    procedure SetApprovalStore(const AStore: TApprovalStore);
    procedure SetConfirmCallback(ACallback: TConfirmCallback);
    function GetApprovalStore: TApprovalStore;
    { R-B43：原子镜像 always 键（读-改-写同锁；TUI 远端驾驶舱用）。 }
    function MirrorApprovalAlways(const AKeys: array of string): Boolean;
    { R-B44：原子按序号删（0=全清），返回删除条数。 }
    function ClearApprovalAlwaysAt(AIndex: Integer): Integer;
    function ClearApprovalAlwaysAtEx(AIndex: Integer;
      out AOk: Boolean): Integer;
    function ClearApprovalAlwaysAtNamed(AIndex: Integer; out AOk: Boolean;
      out AKey: string): Integer;
    { R-B44：原子只读 always 键集。 }
    function ApprovalAlwaysKeys: TApprovalKeyArray;
    { R-B51：待接受的项目层放宽规则快照（最近一次 EnableWithProfile）。 }
    function PendingProjectRules: TPermRuleArray;
    { R-B52：接受/撤销后重算待接受清单（ACfg 为装配 config；nil 即清空）。 }
    procedure RefreshPendingProjectRules(const ACfgObj: TObject);
    { R-B54：用**调用方从磁盘重读的**项目层规则原文重算待接受清单并重装
      权限上下文。返回 True = 待接受清单确实变了。读盘留在调用方（bridge
      有 fs/phot 面），端口只透传语义。ACfgObj 可 nil（仅其余层合并用）。 }
    function ApplyProjectRuleLines(const ARuleLines: TStringArray;
      const ACfgObj: TObject): Boolean;
    { R-B43：单键 always 沉淀（原子；与 turn 的 ApprovalPutAlways 同锁）。 }
    function PutApprovalAlways(const AKey: string;
      AApproved: Boolean): Boolean;
    { R-B43：单键查询（原子）。 }
    function HasApproval(const AKey: string; out AApproved: Boolean): Boolean;
    { ── 工具装配/会话持久/会话元 ── }
    procedure EnablePhase3Tools(const ACtx: TPermissionContext);
    procedure EnablePhase3ToolsWithProfile(const AProfileStr: string;
      const ACfg: TConfig);
    procedure EnableSessionPersist(const AHome, AWorkspaceKey: string);
    function SessionId: string;
    procedure SetSessionTitle(const ATitle: string);
  end;

implementation

{ ── TRuntimeQueuePort ─────────────────────────────────────────────────── }

constructor TRuntimeQueuePort.Create(ACluster: TRuntimeCluster;
  ASessionFn: TPortsSessionFn; ANowFn: TPortsNowFn;
  ATurnFn: TPortsTurnFn);
begin
  inherited Create;
  if ACluster = nil then
    raise EClusterRuntimeError.Create('QueuePort requires a cluster');
  FCluster := ACluster;
  FSessionFn := ASessionFn;
  FNowFn := ANowFn;
  FTurnFn := ATurnFn;
end;

function TRuntimeQueuePort.RequireSession: TSession;
begin
  Result := nil;
  if Assigned(FSessionFn) then
    Result := FSessionFn();
  if Result = nil then
    raise EClusterRuntimeError.Create('QueuePort requires BindSession first');
end;

function TRuntimeQueuePort.RequireNow: string;
begin
  if not Assigned(FNowFn) then
    raise EClusterRuntimeError.Create('QueuePort now source not bound');
  Result := FNowFn();
end;

function TRuntimeQueuePort.Count: Integer;
begin
  Result := FCluster.QueueCount;
end;

function TRuntimeQueuePort.AdmitText(const AUserText: string): string;
begin
  Result := FCluster.AdmitText(RequireSession, AUserText, RequireNow);
end;

function TRuntimeQueuePort.AdmitMessage(const AUserMessage: TMessage): string;
begin
  Result := FCluster.AdmitMessage(RequireSession, AUserMessage, RequireNow);
end;

function TRuntimeQueuePort.RunNext: Boolean;
var
  M: TMessage;
  QId: string;
  S: TSession;
begin
  Result := False;
  S := RequireSession;
  if not Assigned(FTurnFn) then
    raise EClusterRuntimeError.Create('QueuePort turn runner not bound');
  if not FCluster.TryTakeHead(S, RequireNow, M, QId) then
    Exit;
  FTurnFn(M);
  Result := True;
end;

procedure TRuntimeQueuePort.BindTurnMachine(AProc: TPortsTurnMachineFn);
begin
  FTurnMachineFn := AProc;
end;

{ K74 异步：取队首交给异步面。与 RunNext 同一条队列语义（同一份 TryTakeHead），
  只是**不**同步跑完 turn。返回 False = 队列空 或 异步面未绑定（调用方退回
  同步 RunNext，语义不变）。}
function TRuntimeQueuePort.RunNextMachine(const APump: ILLMPumpSubmit;
  const APool: IThreadPool; AOnDone: TProcDone;
  AOnDoneCtx: Pointer): Boolean;
var
  M: TMessage;
  QId: string;
  S: TSession;
begin
  Result := False;
  if not Assigned(FTurnMachineFn) then
    Exit;
  S := RequireSession;
  if not FCluster.TryTakeHead(S, RequireNow, M, QId) then
    Exit;
  { 只取「起没起成」：机器可能在首段就跑完并自毁，把它的指针带回调用方
    只会递一把悬垂指针，而调用方其实也不需要它（owner 票由收尾钩子归还）。}
  Result := FTurnMachineFn(M, APump, APool, AOnDone, AOnDoneCtx);
end;

procedure TRuntimeQueuePort.Restore;
begin
  FCluster.RestoreQueue(RequireSession);
end;

{ ── TRuntimeSteerPort ─────────────────────────────────────────────────── }

constructor TRuntimeSteerPort.Create(ACluster: TRuntimeCluster;
  ASessionFn: TPortsSessionFn; ANowFn: TPortsNowFn);
begin
  inherited Create;
  if ACluster = nil then
    raise EClusterRuntimeError.Create('SteerPort requires a cluster');
  FCluster := ACluster;
  FSessionFn := ASessionFn;
  FNowFn := ANowFn;
end;

function TRuntimeSteerPort.RequireSession: TSession;
begin
  Result := nil;
  if Assigned(FSessionFn) then
    Result := FSessionFn();
  if Result = nil then
    raise EClusterRuntimeError.Create('SteerPort requires BindSession first');
end;

function TRuntimeSteerPort.SteerText(const AUserText: string;
  ATarget: TSteerTarget): string;
begin
  if not Assigned(FNowFn) then
    raise EClusterRuntimeError.Create('SteerPort now source not bound');
  Result := FCluster.SteerText(RequireSession, AUserText, FNowFn(), ATarget);
end;

function TRuntimeSteerPort.Box: TSteerBox;
begin
  Result := FCluster.SteerBox;
end;

function TRuntimeSteerPort.Interject(const AUserText: string): string;
begin
  if not Assigned(FNowFn) then
    raise EClusterRuntimeError.Create('SteerPort now source not bound');
  Result := FCluster.InterjectText(RequireSession, AUserText, FNowFn());
end;

procedure TRuntimeSteerPort.SetCancelPreference(APref: TTurnCancelPreference);
begin
  FCluster.SetCancelPreference(APref);
end;

function TRuntimeSteerPort.CancelPreference: TTurnCancelPreference;
begin
  Result := FCluster.CancelPreference;
end;

{ ── TRuntimeJobsPort ──────────────────────────────────────────────────── }

constructor TRuntimeJobsPort.Create(ACluster: TRuntimeCluster;
  ASessionFn: TPortsSessionFn; ANowFn: TPortsNowFn);
begin
  inherited Create;
  if ACluster = nil then
    raise EClusterRuntimeError.Create('JobsPort requires a cluster');
  FCluster := ACluster;
  FSessionFn := ASessionFn;
  FNowFn := ANowFn;
end;

function TRuntimeJobsPort.RequireSession: TSession;
begin
  Result := nil;
  if Assigned(FSessionFn) then
    Result := FSessionFn();
  if Result = nil then
    raise EClusterRuntimeError.Create('JobsPort requires BindSession first');
end;

function TRuntimeJobsPort.Count: Integer;
begin
  Result := FCluster.BackgroundJobCount;
end;

function TRuntimeJobsPort.At(AIndex: Integer; out AId: string;
  out AStateOrd: Integer): Boolean;
begin
  Result := FCluster.BackgroundJobAt(AIndex, AId, AStateOrd);
end;

function TRuntimeJobsPort.Wait(const AId: string; ATimeoutMs: Int64;
  out AOut: string; out AOk: Boolean): Boolean;
begin
  if not Assigned(FNowFn) then
    raise EClusterRuntimeError.Create('JobsPort now source not bound');
  Result := FCluster.WaitBackgroundJob(AId, RequireSession, FNowFn(),
    ATimeoutMs, AOut, AOk);
end;

function TRuntimeJobsPort.Cancel(const AId: string): Boolean;
begin
  Result := FCluster.CancelBackgroundJob(AId);
end;

function TRuntimeJobsPort.Promote(const AId: string; out AOut: string;
  out AOk: Boolean): Boolean;
begin
  if not Assigned(FNowFn) then
    raise EClusterRuntimeError.Create('JobsPort now source not bound');
  Result := FCluster.PromoteBackgroundJob(AId, RequireSession, FNowFn(),
    AOut, AOk);
end;

function TRuntimeJobsPort.Tick(ASession: TSession;
  const ANowTs: string): Integer;
begin
  Result := FCluster.TickBackgroundJobs(ASession, ANowTs);
end;

function TRuntimeJobsPort.BeatOf(const AId: string;
  out ABeat: Int64): Boolean;
begin
  Result := FCluster.BackgroundJobBeat(AId, ABeat);
end;

function TRuntimeJobsPort.Snapshots: TJobSnapshotArray;
begin
  Result := FCluster.BackgroundJobSnapshots;
end;

{ ── TRuntimeSubagentPort ──────────────────────────────────────────────── }

constructor TRuntimeSubagentPort.Create(ACluster: TRuntimeCluster);
begin
  inherited Create;
  if ACluster = nil then
    raise EClusterRuntimeError.Create('SubagentPort requires a cluster');
  FCluster := ACluster;
end;

function TRuntimeSubagentPort.Count: Integer;
begin
  Result := FCluster.SubagentCount;
end;

function TRuntimeSubagentPort.At(AIndex: Integer): TSubagentHandle;
var
  LId, LPrompt, LCreated, LDone, LOut: string;
  LStateOrd: Integer;
  LOk: Boolean;
begin
  Result := Default(TSubagentHandle);
  FCluster.SubagentAt(AIndex, LId, LPrompt, LCreated, LDone,
    LOut, LStateOrd, LOk);
  Result.Id := LId;
  Result.Prompt := LPrompt;
  if (LStateOrd >= Ord(Low(TSubagentState))) and
     (LStateOrd <= Ord(High(TSubagentState))) then
    Result.State := TSubagentState(LStateOrd)
  else
    Result.State := ssRunning;
  Result.CreatedTs := LCreated;
  Result.DoneTs := LDone;
  Result.Output := LOut;
  Result.Ok := LOk;
end;

procedure TRuntimeSubagentPort.Reset;
begin
  FCluster.ResetSubagents;
end;

{ ── TRuntimeAssemblyPort ──────────────────────────────────────────────── }

constructor TRuntimeAssemblyPort.Create(ACluster: TRuntimeCluster;
  ASessionFn: TPortsSessionFn; AProviderFn: TPortsProviderFn;
  ASetProviderFn: TPortsSetProviderProc);
begin
  inherited Create;
  if ACluster = nil then
    raise EClusterRuntimeError.Create('AssemblyPort requires a cluster');
  FCluster := ACluster;
  FSessionFn := ASessionFn;
  FProviderFn := AProviderFn;
  FSetProviderFn := ASetProviderFn;
end;

function TRuntimeAssemblyPort.RequireSession: TSession;
begin
  Result := nil;
  if Assigned(FSessionFn) then
    Result := FSessionFn();
  if Result = nil then
    raise EClusterRuntimeError.Create('AssemblyPort requires BindSession first');
end;

procedure TRuntimeAssemblyPort.ConfigureAssembly(const ACfgObj: TObject;
  const AProfileOverride: string; out AEffectiveProfile: string);
begin
  FCluster.ConfigureAssembly(ACfgObj, AProfileOverride, AEffectiveProfile);
end;

function TRuntimeAssemblyPort.DescribeExecRequest(const ACfgObj: TObject;
  const AEffectiveProfile: string; out AReqProfile,
  AReqMode: string): Boolean;
begin
  Result := FCluster.DescribeExecRequest(ACfgObj, AEffectiveProfile,
    AReqProfile, AReqMode);
end;

function TRuntimeAssemblyPort.CreateConfiguredProvider: TLLMProvider;
begin
  Result := FCluster.CreateConfiguredProvider;
end;

function TRuntimeAssemblyPort.ConfiguredProviderName: string;
begin
  Result := FCluster.ConfiguredProviderName;
end;

function TRuntimeAssemblyPort.CompareConfiguredProvider(const ARec: string;
  out ANote: string): Boolean;
begin
  Result := FCluster.CompareConfiguredProvider(ARec, ANote);
end;

function TRuntimeAssemblyPort.CompareExecContext(const ARecProfile, ARecMode,
  AReqProfile, AReqMode: string; out ARecText, AReqText,
  ANote: string): Boolean;
begin
  Result := FCluster.CompareExecContext(ARecProfile, ARecMode, AReqProfile,
    AReqMode, ARecText, AReqText, ANote);
end;

procedure TRuntimeAssemblyPort.InstallConfiguredProvider;
begin
  if not Assigned(FSetProviderFn) then
    raise EClusterRuntimeError.Create(
      'AssemblyPort provider installer not bound');
  FSetProviderFn(FCluster.CreateConfiguredProvider);
end;

procedure TRuntimeAssemblyPort.SelectModel(const AModel, AEffort: string;
  AKeepModel, AKeepEffort: Boolean);
begin
  FCluster.SetModelSelection(AModel, AEffort, AKeepModel, AKeepEffort);
end;

function TRuntimeAssemblyPort.EffectiveModelName: string;
begin
  Result := FCluster.EffectiveModelName;
end;

function TRuntimeAssemblyPort.EffectiveEffort: string;
begin
  Result := FCluster.EffectiveEffort;
end;

function TRuntimeAssemblyPort.OptimizePromptOnce(const AText: string;
  out AOut: string): Boolean;
var
  P: TLLMProvider;
begin
  P := nil;
  if Assigned(FProviderFn) then
    P := FProviderFn();
  Result := FCluster.OptimizeWithProvider(P, AText, AOut);
end;

procedure TRuntimeAssemblyPort.SetCompactionBudget(AMax: Integer);
begin
  FCluster.SetCompactionBudget(AMax);
end;

procedure TRuntimeAssemblyPort.SetCompactionOptions(
  const AOptions: TCompactionOptions);
begin
  FCluster.SetCompactionOptions(AOptions);
end;

function TRuntimeAssemblyPort.GetCompactionOptions: TCompactionOptions;
begin
  Result := FCluster.GetCompactionOptions;
end;

procedure TRuntimeAssemblyPort.SetCompactionKnobs(ATailTurns,
  APreserveRecent: Integer; APrune: Boolean);
begin
  FCluster.SetCompactionKnobs(ATailTurns, APreserveRecent, APrune);
end;

procedure TRuntimeAssemblyPort.SetCompactionTokenBudget(ALimit: Int64);
begin
  FCluster.SetCompactionTokenBudget(ALimit);
end;

procedure TRuntimeAssemblyPort.SetCompactionAuto(AOn: Boolean);
begin
  FCluster.SetCompactionAuto(AOn);
end;

procedure TRuntimeAssemblyPort.SetCompactionProvider(
  const AProvider: TLLMProvider);
begin
  FCluster.SetCompactionProvider(AProvider);
end;

procedure TRuntimeAssemblyPort.SetCheckpointPerPrompt(AOn: Boolean);
begin
  FCluster.SetCheckpointPerPrompt(AOn);
end;

procedure TRuntimeAssemblyPort.SetCheckpointHost(const AHost: ICheckpointHost);
begin
  FCluster.SetCheckpointHost(AHost);
end;

procedure TRuntimeAssemblyPort.ApplyConfig(const ACfg: TConfig);
begin
  FCluster.ApplyConfig(ACfg);
end;

function TRuntimeAssemblyPort.WorkflowMaxSteps: Integer;
begin
  Result := FCluster.WorkflowMaxSteps;
end;

procedure TRuntimeAssemblyPort.SetMaxToolRounds(AMax: Integer);
begin
  FCluster.SetMaxToolRounds(AMax);
end;

procedure TRuntimeAssemblyPort.SetBudgetLimits(ATokensLimit,
  AToolsLimit: Int64);
begin
  RequireSession;
  FCluster.SetBudgetLimits(ATokensLimit, AToolsLimit);
end;

procedure TRuntimeAssemblyPort.SetBudgetWarnThreshold(AThreshold: Int64);
begin
  FCluster.SetBudgetWarnThreshold(AThreshold);
end;

procedure TRuntimeAssemblyPort.SetDoomLoopThreshold(AThreshold: Integer);
begin
  FCluster.SetDoomLoopThreshold(AThreshold);
end;

procedure TRuntimeAssemblyPort.SetProviderRetryPolicy(AMaxRetries: Integer;
  AInitialDelayMs: Int64; AMaxDelayMs: Int64);
begin
  FCluster.SetRetryPolicy(AMaxRetries, AInitialDelayMs, AMaxDelayMs);
end;

function TRuntimeAssemblyPort.BuildRetryPolicy: TRetryPolicy;
begin
  Result := FCluster.BuildRetryPolicy;
end;

procedure TRuntimeAssemblyPort.SetPermissionContext(
  const ACtx: TPermissionContext);
begin
  FCluster.SetPermissionContext(ACtx);
end;

procedure TRuntimeAssemblyPort.SetToolContext(const ACtx: TToolContext);
begin
  FCluster.SetToolContext(ACtx);
end;

function TRuntimeAssemblyPort.PrepareDecisionContext(const ASpec: TToolSpec;
  const AInput: string): TPermissionContext;
begin
  Result := FCluster.PrepareDecisionContext(ASpec, AInput);
end;

procedure TRuntimeAssemblyPort.SetLogicalRoot(const ARoot: string);
begin
  FCluster.SetLogicalRoot(ARoot);
end;

function TRuntimeAssemblyPort.ToolLogicalRoot: string;
begin
  Result := FCluster.GetToolLogicalRoot;
end;

function TRuntimeAssemblyPort.PermissionCanonicalRoot: string;
begin
  Result := FCluster.GetPermissionCanonicalRoot;
end;

function TRuntimeAssemblyPort.PermissionGitConfigStatus: TGitConfigStatus;
begin
  Result := FCluster.GetPermissionGitConfigStatus;
end;

procedure TRuntimeAssemblyPort.SetSandboxBwrap(AUseBwrap: Boolean);
begin
  FCluster.SetSandboxBwrap(AUseBwrap);
end;

procedure TRuntimeAssemblyPort.SetAssistantStreamCallback(
  ACallback: TClusterStreamCb);
begin
  FCluster.SetObserver(ACallback);
end;

procedure TRuntimeAssemblyPort.SetTurnRestartCallback(
  ACallback: TClusterRestartCb);
begin
  FCluster.SetRestart(ACallback);
end;

procedure TRuntimeAssemblyPort.SetRetryNoteCallback(
  ACallback: TClusterRetryNoteCb);
begin
  FCluster.SetRetryCallback(ACallback);
end;

procedure TRuntimeAssemblyPort.SetHookRegistry(AHooks: THookRegistry);
begin
  FCluster.SetHookRegistry(AHooks);
end;

procedure TRuntimeAssemblyPort.SetApprovalStore(const AStore: TApprovalStore);
begin
  FCluster.SetApproval(AStore);
end;

procedure TRuntimeAssemblyPort.SetConfirmCallback(
  ACallback: TConfirmCallback);
begin
  FCluster.SetConfirm(ACallback);
end;

function TRuntimeAssemblyPort.GetApprovalStore: TApprovalStore;
begin
  Result := FCluster.GetApproval;
end;

function TRuntimeAssemblyPort.MirrorApprovalAlways(
  const AKeys: array of string): Boolean;
begin
  Result := FCluster.MirrorApprovalAlways(AKeys);
end;

function TRuntimeAssemblyPort.PendingProjectRules: TPermRuleArray;
begin
  Result := FCluster.PendingProjectRules;
end;

procedure TRuntimeAssemblyPort.RefreshPendingProjectRules(
  const ACfgObj: TObject);
begin
  FCluster.RefreshPendingProjectRules(code888.config.TConfig(ACfgObj));
end;

function TRuntimeAssemblyPort.ApplyProjectRuleLines(
  const ARuleLines: TStringArray; const ACfgObj: TObject): Boolean;
begin
  Result := FCluster.ApplyProjectRuleLines(ARuleLines,
    code888.config.TConfig(ACfgObj));
end;

function TRuntimeAssemblyPort.ApprovalAlwaysKeys: TApprovalKeyArray;
begin
  Result := FCluster.ApprovalAlwaysKeys;
end;

function TRuntimeAssemblyPort.ClearApprovalAlwaysAt(AIndex: Integer): Integer;
begin
  Result := FCluster.ApprovalClearAlwaysAt(AIndex);
end;

function TRuntimeAssemblyPort.ClearApprovalAlwaysAtEx(AIndex: Integer;
  out AOk: Boolean): Integer;
begin
  Result := FCluster.ApprovalClearAlwaysAtEx(AIndex, AOk);
end;

function TRuntimeAssemblyPort.ClearApprovalAlwaysAtNamed(AIndex: Integer;
  out AOk: Boolean; out AKey: string): Integer;
begin
  Result := FCluster.ApprovalClearAlwaysAtNamed(AIndex, AOk, AKey);
end;

function TRuntimeAssemblyPort.PutApprovalAlways(const AKey: string;
  AApproved: Boolean): Boolean;
begin
  Result := FCluster.ApprovalPutAlways(AKey, AApproved);
end;

function TRuntimeAssemblyPort.HasApproval(const AKey: string;
  out AApproved: Boolean): Boolean;
begin
  Result := FCluster.ApprovalHas(AKey, AApproved);
end;

procedure TRuntimeAssemblyPort.EnablePhase3Tools(
  const ACtx: TPermissionContext);
var
  LReg: TToolRegistry;
  LErr: string;
begin
  RegisterPhase3Tools;
  { T-24：MCP gateway + 逐工具（store 已由 ApplyConfig 启动装配）。 }
  LReg := RequireDefaultRegistry(LErr);
  if LReg <> nil then
    RegisterMcpToolsTo(LReg, GetMcpStore);
  FCluster.SetTools(ListToolSpecs);
  FCluster.SetPermissionContext(ACtx);
end;

procedure TRuntimeAssemblyPort.EnablePhase3ToolsWithProfile(
  const AProfileStr: string; const ACfg: TConfig);
begin
  FCluster.EnableWithProfile(AProfileStr, ACfg);
end;

procedure TRuntimeAssemblyPort.EnableSessionPersist(const AHome,
  AWorkspaceKey: string);
var
  S: TSession;
begin
  S := RequireSession;
  S.EnablePersist(AHome, AWorkspaceKey);
  S.FlushPersist;
end;

function TRuntimeAssemblyPort.SessionId: string;
var
  S: TSession;
begin
  S := nil;
  if Assigned(FSessionFn) then
    S := FSessionFn();
  if S = nil then
    Exit('');
  Result := S.Id;
end;

procedure TRuntimeAssemblyPort.SetSessionTitle(const ATitle: string);
var
  S: TSession;
begin
  S := RequireSession;
  S.Title := ATitle;
end;

end.
