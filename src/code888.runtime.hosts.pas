unit code888.runtime.hosts;
{**
 * runtime host 适配器簇（God-object 拆分：TRuntime 瘦身）。
 * 原 code888.runtime 内三适配器（Subagent/Turn/Request）迁此单源；
 * 薄转发零业务逻辑，复用证据见各方法注释。
 * 宿主可变/组合能力经 Ops 端口调用期解引（live，不快照）；
 * 稳定协作件经 Shared 记录零拷贝共享（对象引用，无逐元复制）。
 * 对照 codex/opencode/grok-build 三家择优见 runtime 文档。
 * 资源/异常路径：不持会话/provider 拥有权；构造期不分配堆；
 * 异常沿用各单源语义（预算/取消/传输），本单元不吞错。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.thread.intf,
  code888.protocol,
  code888.session,
  code888.provider,
  code888.tools,
  code888.workspace.permission,
  code888.hooks,
  code888.runtime.env,
  code888.runtime.subagent,
  code888.runtime.budget,
  code888.runtime.retry,
  code888.runtime.state,
  code888.runtime.turn,
  code888.runtime.request,
  code888.runtime.steer,
  code888.runtime.jobs;

type
  { 稳定协作件共享（Create 期一次装配；对象身份稳定，引用零拷贝） }
  THostShared = record
    Retry: TRuntimeRetry;
    State: TRuntimeState;
    Budget: TRuntimeBudget;
    Env: TRuntimeEnv;
    SubReg: TSubagentRegistry;
    Steer: TSteerBox;
    JobReg: TJobRegistry;
    Interject: TSteerBox;
  end;

  { 子代理宿主组合口（TRuntime 私有实现，调用期解引） }
  ISubagentOps = interface
    ['{A1B2C3D4-E5F6-47A8-B9C0-D1E2F3888001}']
    function GetSession: TSession;
    function GetProvider: TLLMProvider;
    procedure Drain(const AComp: ILLMCompletion;
      out ADeltas: specialize TArray<TStreamDelta>;
      out AThinkMs: TInt64Array);
    function GetTools: TToolSpecArray;
    procedure InjectCtx;
    function AcquireCtx: TToolContext;
    function HasConfirm: Boolean;
    function AskConfirm(const AName, AReason: string;
      out AApproved: Boolean; out AFeedback: string): Boolean;
    function ApprovalHas(const AKey: string;
      out AApproved: Boolean): Boolean;
    procedure ApprovalPut(const AKey: string; AApproved: Boolean);
    function GetRestart: TRuntimeRestartCallback;
    function NowStr: string;
  end;

  { Turn 宿主组合口（同上） }
  ITurnOps = interface
    ['{A1B2C3D4-E5F6-47A8-B9C0-D1E2F3888002}']
    function GetSession: TSession;
    function GetTools: TToolSpecArray;
    function ApprovalHas(const AKey: string;
      out AApproved: Boolean): Boolean;
    procedure ApprovalPut(const AKey: string; AApproved: Boolean);
    function HasConfirm: Boolean;
    function AskConfirm(const AName, AReason: string;
      out AApproved: Boolean; out AFeedback: string): Boolean;
    procedure InjectCtx;
    function AcquireCtx: TToolContext;
    function FinishText(const AReason: string): Boolean;
    function DoomAsk(const ACalls: TToolCallArray): Boolean;
    function RequestFold(const AMsgs: array of TMessage;
      const ATools: array of TToolSpec;
      out AAsst: TMessage; out ADeltas: specialize TArray<TStreamDelta>;
      out AThinkMs: TInt64Array): Boolean;
    function NowStr: string;
    procedure SetStateByOrd(AState: Integer);
  end;

  { 请求宿主组合口（同上） }
  IRequestOps = interface
    ['{A1B2C3D4-E5F6-47A8-B9C0-D1E2F3888003}']
    function GetSession: TSession;
    function GetProvider: TLLMProvider;
    procedure Observe(const ADelta: TStreamDelta);
    procedure Notify;
    function GetCompBudget: Integer;
    procedure DecCompBudget;
    function DoCompaction: Boolean;
    { Wave 3 刀 9：预算化自动压缩面 }
    function CompactionAutoDue(const AMsgs: array of TMessage): Boolean;
    function CompactionSucceedAuto: Boolean;
    procedure DoFail;
  end;

  { ISubagentHost 宿主端适配器（纯转发零逻辑；可变经 Ops 实时读） }
  TRuntimeSubagentHost = class(TInterfacedObject, ISubagentHost)
  private
    FShared: THostShared;
    FOps: ISubagentOps;
  public
    constructor Create(const AShared: THostShared; AOops: ISubagentOps);
    function ChatComplete(const AMessages: TMessageArray;
      const ATools: TToolSpecArray): ILLMCompletion;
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
    function HasConfirmCallback: Boolean;
    function ConfirmAsk(const AName, AReason: string;
      out AApproved: Boolean; out AFeedback: string): Boolean;
    function ApprovalCheck(const AKey: string;
      out AApproved: Boolean): Boolean;
    procedure ApprovePut(const AKey: string; AApproved: Boolean);
    procedure AuditPlanDecision(const ACallId, AToolName: string;
      AApproved: Boolean; const AFeedback: string);
    function MaxToolRounds: Integer;
    procedure BudgetDeduct(ATokens, ATools: Int64);
  end;

  { ITurnHost 宿主端适配器（同上） }
  TRuntimeTurnHost = class(TInterfacedObject, code888.runtime.turn.ITurnHost)
  private
    FShared: THostShared;
    FSubHost: ISubagentHost;
    FOps: ITurnOps;
  public
    constructor Create(const AShared: THostShared;
      ASubHost: ISubagentHost; AOops: ITurnOps);
    function Session: TSession;
    function BudgetMgr: TRuntimeBudget;
    function StateMgr: TRuntimeState;
    function SubHost: ISubagentHost;
    function ApprovalHas(const AKey: string;
      out AApproved: Boolean): Boolean;
    procedure ApprovalPut(const AKey: string; AApproved: Boolean);
    function HasConfirmCallback: Boolean;
    function ConfirmAsk(const AName, AReason: string;
      out AApproved: Boolean; out AFeedback: string): Boolean;
    procedure InjectToolContext;
    function AcquireToolCtx: TToolContext;
    function PrepareDecisionContext(const ASpec: TToolSpec;
      const AInput: string): TPermissionContext;
    function FireHook(AType: THookType; const AKind: string;
      const APayload: string): THookFireResult;
    procedure DeductBudget(ATokens, ATools: Int64);
    function WeightedTokens(
      const ADeltas: specialize TArray<TStreamDelta>): Int64;
    procedure AppendTurnFinished(const AReason: string);
    function FinishWithText(const AReason: string): Boolean;
    function AskIfDoomLoop(const ACalls: TToolCallArray): Boolean;
    function RegisterSubagentStart(const ACall: TToolCall;
      const ATs: string): Integer;
    procedure RegisterSubagentEnd(AIndex: Integer; const AOutput: string;
      AOk, ACancelled: Boolean);
    { Wave 2 刀 6：team 并行扇出读登记簿 }
    function SubagentRegistry: TSubagentRegistry;
    { Wave 2 刀 7：后台任务注册表 }
    function JobRegistry: TJobRegistry;
    { Wave 2 刀 7：后台完成项取用并落会话消息；无新完成=False }
    function DrainJobs(out AMsg: TMessage): Boolean;
    { Wave 2 刀 8：插话取用并落会话消息；空=False }
    function DrainInterject(out AMsg: TMessage): Boolean;    function NowTs: string;
    function RequestAndFoldResilient(const AMsgs: array of TMessage;
      const ATools: array of TToolSpec;
      out AAsst: TMessage; out ADeltas: specialize TArray<TStreamDelta>;
      out AThinkMs: TInt64Array): Boolean;
    function AllTools: TToolSpecArray;
    procedure SetStateByEnum(AState: Integer);
    function CancelPending: Boolean;
    { Wave 2 刀 5: 取用 steer 盒队首并落会话消息；空=False }
    function DrainSteer(out AMsg: TMessage): Boolean;
  end;

  { IRequestHost 宿主端适配器（同上） }
  TRuntimeRequestHost = class(TInterfacedObject, code888.runtime.request.IRequestHost)
  private
    FShared: THostShared;
    FOps: IRequestOps;
  public
    constructor Create(const AShared: THostShared; AOops: IRequestOps);
    function Session: TSession;
    function RetryMgr: TRuntimeRetry;
    function StateMgr: TRuntimeState;
    function ChatComplete(const AMessages: array of TMessage;
      const ATools: array of TToolSpec): ILLMCompletion;
    procedure ObserveDelta(const ADelta: TStreamDelta);
    procedure NotifyRestart;
    function CompactionBudget: Integer;
    procedure DecCompactionBudget;
    function CompactionSucceed: Boolean;
    function CompactionAutoDue(const AMsgs: array of TMessage): Boolean;
    function CompactionSucceedAuto: Boolean;
    procedure SetFailed;
  end;

implementation

constructor TRuntimeSubagentHost.Create(const AShared: THostShared;
  AOops: ISubagentOps);
begin
  inherited Create;
  FShared := AShared;
  FOps := AOops;
end;

function TRuntimeSubagentHost.ChatComplete(const AMessages: TMessageArray;
  const ATools: TToolSpecArray): ILLMCompletion;
begin
  Result := FOps.GetProvider.ChatCompletion(AMessages, ATools);
end;

procedure TRuntimeSubagentHost.DrainObserved(const AComp: ILLMCompletion;
  out ADeltas: specialize TArray<TStreamDelta>;
  out AThinkMsList: TInt64Array);
begin
  FOps.Drain(AComp, ADeltas, AThinkMsList);
end;

function TRuntimeSubagentHost.ProviderMaxRetries: Integer;
begin
  Result := FShared.Retry.MaxRetries;
end;

function TRuntimeSubagentHost.ErrorRetryable(const E: ELLMError): Boolean;
begin
  Result := FShared.Retry.ErrorRetryable(E);
end;

function TRuntimeSubagentHost.RetryDelayMs(const E: ELLMError;
  AAttempt: Integer): Int64;
begin
  Result := FShared.Retry.RetryDelayMs(E, AAttempt);
end;

function TRuntimeSubagentHost.BackoffMs(AAttempt: Integer): Int64;
begin
  Result := FShared.Retry.BackoffMs(AAttempt);
end;

function TRuntimeSubagentHost.TurnCancel: ICancellationSource;
begin
  Result := FShared.State.TurnCancel;
end;

function TRuntimeSubagentHost.CancelPendingNow: Boolean;
begin
  Result := FShared.State.CancelPending;
end;

procedure TRuntimeSubagentHost.StreamRetryEvent(const AReason: string;
  AAttempt, AMax: Integer; ADelayMs: Int64);
begin
  FShared.Retry.AppendStreamRetryEvent(AReason, AAttempt, AMax, ADelayMs);
end;

procedure TRuntimeSubagentHost.StreamResumed;
begin
  FShared.Retry.ClearNote;
end;

function TRuntimeSubagentHost.RestartCallback: TRuntimeRestartCallback;
begin
  Result := FOps.GetRestart;
end;

function TRuntimeSubagentHost.NextMessageId: string;
begin
  Result := FOps.GetSession.NextId('msg');
end;

function TRuntimeSubagentHost.BudgetExhausted: Boolean;
begin
  Result := FShared.Budget.IsExhausted;
end;

function TRuntimeSubagentHost.AllTools: TToolSpecArray;
begin
  Result := FOps.GetTools;
end;

function TRuntimeSubagentHost.DecisionContext(const ASpec: TToolSpec;
  const AInput: string): TPermissionContext;
begin
  Result := FShared.Env.PrepareDecisionContext(ASpec, AInput);
end;

function TRuntimeSubagentHost.AcquireToolCtx: TToolContext;
begin
  FOps.InjectCtx;
  Result := FOps.AcquireCtx;
end;

function TRuntimeSubagentHost.HasConfirmCallback: Boolean;
begin
  Result := FOps.HasConfirm;
end;

function TRuntimeSubagentHost.ConfirmAsk(const AName, AReason: string;
  out AApproved: Boolean; out AFeedback: string): Boolean;
begin
  Result := FOps.AskConfirm(AName, AReason, AApproved, AFeedback);
end;

function TRuntimeSubagentHost.ApprovalCheck(const AKey: string;
  out AApproved: Boolean): Boolean;
begin
  Result := FOps.ApprovalHas(AKey, AApproved);
end;

procedure TRuntimeSubagentHost.ApprovePut(const AKey: string;
  AApproved: Boolean);
begin
  FOps.ApprovalPut(AKey, AApproved);
end;

procedure TRuntimeSubagentHost.AuditPlanDecision(const ACallId, AToolName: string;
  AApproved: Boolean; const AFeedback: string);
var
  LKind: string;
  LSess: TSession;
begin
  if AApproved then
    LKind := EK_PLAN_APPROVED
  else
    LKind := EK_PLAN_DENIED;
  LSess := FOps.GetSession;
  LSess.AppendEvent(MakeEvent(LSess.NextId('ev'), FOps.NowStr,
    'runtime', LKind, PlanAuditPayload(ACallId, AToolName, AFeedback,
    AApproved)));
end;

function TRuntimeSubagentHost.MaxToolRounds: Integer;
begin
  Result := FShared.Budget.MaxToolRounds;
end;

procedure TRuntimeSubagentHost.BudgetDeduct(ATokens, ATools: Int64);
begin
  FShared.Budget.Deduct(ATokens, ATools);
end;

constructor TRuntimeTurnHost.Create(const AShared: THostShared;
  ASubHost: ISubagentHost; AOops: ITurnOps);
begin
  inherited Create;
  FShared := AShared;
  FSubHost := ASubHost;
  FOps := AOops;
end;

function TRuntimeTurnHost.Session: TSession;
begin
  Result := FOps.GetSession;
end;

function TRuntimeTurnHost.BudgetMgr: TRuntimeBudget;
begin
  Result := FShared.Budget;
end;

function TRuntimeTurnHost.StateMgr: TRuntimeState;
begin
  Result := FShared.State;
end;

function TRuntimeTurnHost.SubHost: ISubagentHost;
begin
  Result := FSubHost;
end;

function TRuntimeTurnHost.ApprovalHas(const AKey: string;
  out AApproved: Boolean): Boolean;
begin
  Result := FOps.ApprovalHas(AKey, AApproved);
end;

procedure TRuntimeTurnHost.ApprovalPut(const AKey: string; AApproved: Boolean);
begin
  FOps.ApprovalPut(AKey, AApproved);
end;

function TRuntimeTurnHost.HasConfirmCallback: Boolean;
begin
  Result := FOps.HasConfirm;
end;

function TRuntimeTurnHost.ConfirmAsk(const AName, AReason: string;
  out AApproved: Boolean; out AFeedback: string): Boolean;
begin
  Result := FOps.AskConfirm(AName, AReason, AApproved, AFeedback);
end;

procedure TRuntimeTurnHost.InjectToolContext;
begin
  FOps.InjectCtx;
end;

function TRuntimeTurnHost.AcquireToolCtx: TToolContext;
begin
  Result := FOps.AcquireCtx;
end;

function TRuntimeTurnHost.PrepareDecisionContext(const ASpec: TToolSpec;
  const AInput: string): TPermissionContext;
begin
  Result := FShared.Env.PrepareDecisionContext(ASpec, AInput);
end;

function TRuntimeTurnHost.FireHook(AType: THookType; const AKind: string;
  const APayload: string): THookFireResult;
begin
  Result := FShared.Env.FireHook(AType, AKind, APayload);
end;

procedure TRuntimeTurnHost.DeductBudget(ATokens, ATools: Int64);
begin
  if FShared.Budget.Deduct(ATokens, ATools) then
    FShared.Env.FireHook(htBudgetExhausted, 'budget_exhausted',
      HookPayloadBudgetExhausted('budget exhausted'));
end;

function TRuntimeTurnHost.WeightedTokens(
  const ADeltas: specialize TArray<TStreamDelta>): Int64;
begin
  Result := FShared.Budget.WeightedTokens(ADeltas);
end;

procedure TRuntimeTurnHost.AppendTurnFinished(const AReason: string);
begin
  FShared.State.AppendTurnFinished(AReason);
end;

function TRuntimeTurnHost.FinishWithText(const AReason: string): Boolean;
begin
  Result := FOps.FinishText(AReason);
end;

function TRuntimeTurnHost.AskIfDoomLoop(const ACalls: TToolCallArray): Boolean;
begin
  Result := FOps.DoomAsk(ACalls);
end;

function TRuntimeTurnHost.RegisterSubagentStart(const ACall: TToolCall;
  const ATs: string): Integer;
begin
  Result := FShared.SubReg.RegisterStart(string(ACall.Input), ATs);
end;

procedure TRuntimeTurnHost.RegisterSubagentEnd(AIndex: Integer;
  const AOutput: string; AOk, ACancelled: Boolean);
begin
  FShared.SubReg.RegisterEnd(AIndex, AOutput, AOk, ACancelled);
end;

{ Wave 2 刀 6：team 并行扇出读登记簿 }
function TRuntimeTurnHost.SubagentRegistry: TSubagentRegistry;
begin
  Result := FShared.SubReg;
end;

{ Wave 2 刀 7：后台任务注册表 + 完成项取用 }
function TRuntimeTurnHost.JobRegistry: TJobRegistry;
begin
  Result := FShared.JobReg;
end;

function TRuntimeTurnHost.DrainJobs(out AMsg: TMessage): Boolean;
begin
  AMsg := Default(TMessage);
  Result := (FShared.JobReg <> nil) and
    FShared.JobReg.DrainFinished(FOps.GetSession, NowTs, AMsg);
end;

function TRuntimeTurnHost.DrainInterject(out AMsg: TMessage): Boolean;
begin
  AMsg := Default(TMessage);
  Result := (FShared.Interject <> nil) and
    DrainSteerToSession(FShared.Interject, FOps.GetSession, NowTs, AMsg);
end;

function TRuntimeTurnHost.NowTs: string;
begin
  Result := FOps.NowStr;
end;

function TRuntimeTurnHost.RequestAndFoldResilient(const AMsgs: array of TMessage;
  const ATools: array of TToolSpec;
  out AAsst: TMessage; out ADeltas: specialize TArray<TStreamDelta>;
  out AThinkMs: TInt64Array): Boolean;
begin
  Result := FOps.RequestFold(AMsgs, ATools, AAsst, ADeltas, AThinkMs);
end;

function TRuntimeTurnHost.AllTools: TToolSpecArray;
begin
  Result := FOps.GetTools;
end;

procedure TRuntimeTurnHost.SetStateByEnum(AState: Integer);
begin
  FOps.SetStateByOrd(AState);
end;

function TRuntimeTurnHost.CancelPending: Boolean;
begin
  Result := FShared.State.CancelPending;
end;

function TRuntimeTurnHost.DrainSteer(out AMsg: TMessage): Boolean;
begin
  Result := DrainSteerToSession(FShared.Steer, FOps.GetSession, NowTs, AMsg);
end;

constructor TRuntimeRequestHost.Create(const AShared: THostShared;
  AOops: IRequestOps);
begin
  inherited Create;
  FShared := AShared;
  FOps := AOops;
end;

function TRuntimeRequestHost.Session: TSession;
begin
  Result := FOps.GetSession;
end;

function TRuntimeRequestHost.RetryMgr: TRuntimeRetry;
begin
  Result := FShared.Retry;
end;

function TRuntimeRequestHost.StateMgr: TRuntimeState;
begin
  Result := FShared.State;
end;

function TRuntimeRequestHost.ChatComplete(const AMessages: array of TMessage;
  const ATools: array of TToolSpec): ILLMCompletion;
begin
  Result := FOps.GetProvider.ChatCompletion(AMessages, ATools);
end;

procedure TRuntimeRequestHost.ObserveDelta(const ADelta: TStreamDelta);
begin
  FOps.Observe(ADelta);
end;

procedure TRuntimeRequestHost.NotifyRestart;
begin
  FOps.Notify;
end;

function TRuntimeRequestHost.CompactionBudget: Integer;
begin
  Result := FOps.GetCompBudget;
end;

procedure TRuntimeRequestHost.DecCompactionBudget;
begin
  FOps.DecCompBudget;
end;

function TRuntimeRequestHost.CompactionSucceed: Boolean;
begin
  Result := FOps.DoCompaction;
end;

function TRuntimeRequestHost.CompactionAutoDue(
  const AMsgs: array of TMessage): Boolean;
begin
  Result := FOps.CompactionAutoDue(AMsgs);
end;

function TRuntimeRequestHost.CompactionSucceedAuto: Boolean;
begin
  Result := FOps.CompactionSucceedAuto;
end;

procedure TRuntimeRequestHost.SetFailed;
begin
  FOps.DoFail;
end;

end.
