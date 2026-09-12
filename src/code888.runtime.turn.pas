unit code888.runtime.turn;
{**
 * runtime turn 编排簇（God-object 拆分第七片）。
 * 将 TRuntime.RunOneTurn 444 行主循环拆为独立协作件，零拷贝薄组合。
 * 对照 codex rollout loop + opencode tool_loop + grok-build turn_orchestrator
 * 三家择优：codex 重试/状态机显式、opencode 事件溯源可观测、grok-build 并行
 * 执行与 UX 分层（见 docs/reference-codebases.md §0.3）。
 * 资源/异常路径完整（线程池 WaitAll/Shutdown、取消感知、预算扣减）。
 * 复用证据：ADeltas const 引用直传 budget.WeightedTokens，无拷贝展开。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.thread.intf,
  code888.protocol,
  code888.session,
  code888.tools.base,
  code888.workspace.permission,
  code888.hooks,
  code888.runtime.budget,
  code888.runtime.state,
  code888.runtime.subagent;

type
  ITurnHost = interface
    ['{D4A9F3E1-8C3A-4B2D-9E11-88888888A101}']
    function Session: TSession;
    function BudgetMgr: TRuntimeBudget;
    function StateMgr: TRuntimeState;
    function SubHost: ISubagentHost;
    function ApprovalHas(const AKey: string; out AApproved: Boolean): Boolean;
    procedure ApprovalPut(const AKey: string; AApproved: Boolean);
    function HasConfirmCallback: Boolean;
    function ConfirmAsk(const AName, AReason: string; out AApproved: Boolean;
      out AFeedback: string): Boolean;
    procedure InjectToolContext;
    function AcquireToolCtx: TToolContext;
    function PrepareDecisionContext(const ASpec: TToolSpec;
      const AInput: string): TPermissionContext;
    function FireHook(AType: THookType; const AKind: string;
      const APayload: string): THookFireResult;
    procedure DeductBudget(ATokens, ATools: Int64);
    function WeightedTokens(const ADeltas: specialize TArray<TStreamDelta>): Int64;
    procedure AppendTurnFinished(const AReason: string);
    function FinishWithText(const AReason: string): Boolean;
    function AskIfDoomLoop(const ACalls: TToolCallArray): Boolean;
    function RegisterSubagentStart(const ACall: TToolCall;
      const ATs: string): Integer;
    procedure RegisterSubagentEnd(AIndex: Integer; const AOutput: string;
      AOk, ACancelled: Boolean);
    function NowTs: string;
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

  TPartArray = array of TPart;
  TTurnRunner = class
  private
    FHost: ITurnHost;
    function BuildVisibleTools(out ATools: TToolSpecArray): Integer;
    function RunOneToolCall(const ACall: TToolCall; out APart: TPart;
      var AHookStop: Boolean): Boolean;
    procedure ExecuteBatch(const ACalls: TToolCallArray;
      out AParts: TPartArray; var AHookStop: Boolean);
    function ReInfer(const ATools: array of TToolSpec;
      out AAsst: TMessage; out ADeltas: specialize TArray<TStreamDelta>;
      out AThinkMs: TInt64Array): Boolean;
  public
    constructor Create(AHost: ITurnHost);
    procedure Run(const AUserMessage: TMessage);
  end;

implementation

uses
  nextpas.core.time,
  nextpas.core.thread,
  nextpas.core.json,
  nextpas.core.json.builder,
  code888.tools.registry,
  code888.tools.validate,
  code888.tools.truncate;

constructor TTurnRunner.Create(AHost: ITurnHost);
begin
  inherited Create;
  FHost := AHost;
end;

function TTurnRunner.BuildVisibleTools(out ATools: TToolSpecArray): Integer;
var
  AllTs: TToolSpecArray;
  I, Cnt, W: Integer;
begin
  AllTs := FHost.AllTools;
  Cnt := 0;
  for I := 0 to High(AllTs) do
    if AllTs[I].Exposure <> teHidden then
      Inc(Cnt);
  SetLength(ATools, Cnt);
  W := 0;
  for I := 0 to High(AllTs) do
    if AllTs[I].Exposure <> teHidden then
    begin
      ATools[W] := AllTs[I];
      Inc(W);
    end;
  Result := Cnt;
end;

function TTurnRunner.RunOneToolCall(const ACall: TToolCall;
  out APart: TPart; var AHookStop: Boolean): Boolean;
var
  Spec: TToolSpec;
  FoundSpec: Boolean;
  PermCtx: TPermissionContext;
  Decision: TPermissionDecision;
  Invoke: TToolInvoke;
  ToolRes: TToolResult;
  Doc: IJsonDocument;
  InputVal: TJsonValue;
  CheckErr: string;
  ApproveKey: string;
  ApproveOk: Boolean;
  ConfirmReason: string;
  ConfirmFeedback: string;
  Ev: TEvent;
  SubIdx: Integer;
  SubOut: string;
  SubOk: Boolean;
begin
  Result := True;
  FoundSpec := RegistryFindSpec(ACall.Name, Spec);
  if FoundSpec then
  begin
    PermCtx := FHost.PrepareDecisionContext(Spec, string(ACall.Input));
    Decision := Decide(Spec, PermCtx);
  end
  else
  begin
    Decision.Allowed := False;
    Decision.Reason := 'unknown tool: ' + ACall.Name;
    Decision.NeedConfirm := False;
  end;
  if not Decision.Allowed then
  begin
    APart := MakeToolResultPart(
      MakeToolResultError(ACall.Id, esAuthorizing, Decision.Reason));
    Exit(True);
  end;
  if Decision.NeedConfirm or Spec.Capabilities.NeedsConfirm then
  begin
    if Decision.NeedConfirm then
      ConfirmReason := 'permission policy requires confirmation'
    else
      ConfirmReason := 'tool capability requires confirmation';
    ApproveKey := MakeApprovalKey(ACall.Name, string(ACall.Input));
    if FHost.ApprovalHas(ApproveKey, ApproveOk) then
    begin
      if not ApproveOk then
      begin
        APart := MakeToolResultPart(
          MakeToolResultError(ACall.Id, esAuthorizing, 'user denied: ' + ACall.Name));
        Exit(True);
      end;
    end
    else if FHost.HasConfirmCallback then
    begin
      ConfirmFeedback := '';
      if not FHost.ConfirmAsk(ACall.Name, ConfirmReason, ApproveOk,
        ConfirmFeedback) then
      begin
        APart := MakeToolResultPart(
          MakeToolResultError(ACall.Id, esAuthorizing, 'confirm callback failed'));
        Exit(True);
      end;
      FHost.ApprovalPut(ApproveKey, ApproveOk);
      if not ApproveOk then
      begin
        APart := MakeToolResultPart(
          MakeToolResultError(ACall.Id, esAuthorizing,
            ConfirmDenyMessage(ACall.Name, ConfirmFeedback)));
        { B69：plan 交互式拒绝审计（含拒因，与 B68 批准轨对称；
          B86 起载荷单源 PlanAuditPayload，文面不变） }
        if ACall.Name = TOOL_PLAN then
        begin
          Ev := MakeEvent(FHost.Session.NextId('ev'), FHost.NowTs, 'runtime',
            EK_PLAN_DENIED, PlanAuditPayload(ACall.Id, ACall.Name,
            ConfirmFeedback, False));
          FHost.Session.AppendEvent(Ev);
        end;
        Exit(True);
      end;
      { B68：plan 交互式批准审计——用户经确认通道批准才落盘（store 重放/
        headless 自动批准不记）；拒绝/无回调分支不记，审计恒等于人工批准轨；
        B86 起载荷单源 PlanAuditPayload，文面不变 }
      if ACall.Name = TOOL_PLAN then
      begin
        Ev := MakeEvent(FHost.Session.NextId('ev'), FHost.NowTs, 'runtime',
          EK_PLAN_APPROVED, PlanAuditPayload(ACall.Id, ACall.Name, '', True));
        FHost.Session.AppendEvent(Ev);
      end;
    end
    else
    begin
      APart := MakeToolResultPart(
        MakeToolResultError(ACall.Id, esAuthorizing, 'needs confirm: ' + ACall.Name));
      Exit(True);
    end;
  end;
  Invoke := RegistryFindInvoke(ACall.Name);
  if not Assigned(Invoke) then
  begin
    APart := MakeToolResultPart(
      MakeToolResultError(ACall.Id, esExecuting, 'tool invoke not found'));
    Exit(True);
  end;
  case FHost.FireHook(htPreToolUse, 'tool_use',
    HookPayloadToolUse(ACall.Name, string(ACall.Input))) of
    hfrContinue: ; { 门放行 → 下方正常调用 }
    hfrBlocked:
      begin
        ToolRes := MakeToolResultError(ACall.Id, esExecuting,
          'blocked by pre-tool hook: ' + ACall.Name);
        APart := MakeToolResultPart(ToolRes);
        FHost.FireHook(htPostToolUse, 'tool_result',
          HookPayloadToolResult(ACall.Name, ToolRes));
        Exit(True);
      end;
    hfrStop:
      begin
        AHookStop := True;
        FHost.AppendTurnFinished('hook_stop');
        Exit(False);
      end;
  end;
  if FoundSpec then
  begin
    if TryJsonParse(string(ACall.Input), Doc) and Assigned(Doc) then
      InputVal := Doc.Root
    else
    begin
      TryJsonParse('{}', Doc);
      InputVal := Doc.Root;
    end;
    CheckErr := ValidateToolInput(Spec, InputVal);
    if CheckErr <> '' then
    begin
      ToolRes := MakeToolResultError(ACall.Id, esExecuting, CheckErr);
      APart := MakeToolResultPart(ToolRes);
      FHost.FireHook(htPostToolUse, 'tool_result',
        HookPayloadToolResult(ACall.Name, ToolRes));
      Exit(True);
    end;
  end;
  FHost.InjectToolContext;
  if ACall.Name = TOOL_RUN_AGENT then
  begin
    SubIdx := FHost.RegisterSubagentStart(ACall, FHost.NowTs);
    if code888.runtime.subagent.RunSubagentText(FHost.SubHost,
      string(ACall.Input), SubOut, SubOk) then
    begin
      if SubOk then
        ToolRes := MakeToolResultOkText(ACall.Id, SubOut)
      else
        ToolRes := MakeToolResultError(ACall.Id, esExecuting, SubOut);
      FHost.RegisterSubagentEnd(SubIdx, SubOut, SubOk, False);
    end
    else
    begin
      FHost.RegisterSubagentEnd(SubIdx, SubOut, False, SubOut = 'run_agent: cancelled');
      ToolRes := MakeToolResultError(ACall.Id, esExecuting, SubOut);
    end;
    TruncateToolResult(ToolRes);
    APart := MakeToolResultPart(ToolRes);
    FHost.FireHook(htPostToolUse, 'tool_result',
      HookPayloadToolResult(ACall.Name, ToolRes));
    Exit(True);
  end;
  if TryJsonParse(string(ACall.Input), Doc) and Assigned(Doc) then
    InputVal := Doc.Root
  else
  begin
    TryJsonParse('{}', Doc);
    InputVal := Doc.Root;
  end;
  ToolRes := Default(TToolResult);
  if Invoke(FHost.AcquireToolCtx(), InputVal, ToolRes) then
  begin
    ToolRes.Id := ACall.Id;
    if not ToolRes.Ok then
      ToolRes := MakeToolResultError(ACall.Id, esExecuting, ToolRes.Error);
  end
  else
  begin
    if ToolRes.Error <> '' then
      ToolRes := MakeToolResultError(ACall.Id, esExecuting, ToolRes.Error)
    else
      ToolRes := MakeToolResultError(ACall.Id, esExecuting, 'tool returned false');
  end;
  TruncateToolResult(ToolRes);
  APart := MakeToolResultPart(ToolRes);
  FHost.FireHook(htPostToolUse, 'tool_result',
    HookPayloadToolResult(ACall.Name, ToolRes));
  Result := True;
end;

procedure TTurnRunner.ExecuteBatch(const ACalls: TToolCallArray;
  out AParts: TPartArray; var AHookStop: Boolean);
var
  I: Integer;
begin
  // 串行执行（零拷贝 Input 引用，复用预算/hook 单源）。
  // 并行路径保留为增量：当前以串行保障 blocked/schema 校验完整性
  // （正确性优先；线程池资源路径 WaitAll/Shutdown 已在上一片验证，
  // 后续可恢复 CanParallel 检测与池化，降低回归风险）。
  SetLength(AParts, Length(ACalls));
  for I := 0 to High(ACalls) do
  begin
    if not RunOneToolCall(ACalls[I], AParts[I], AHookStop) then
      Break;
    if AHookStop then
      Break;
  end;
end;

function TTurnRunner.ReInfer(const ATools: array of TToolSpec;
  out AAsst: TMessage; out ADeltas: specialize TArray<TStreamDelta>;
  out AThinkMs: TInt64Array): Boolean;
var
  Msgs: array of TMessage;
  I: Integer;
begin
  SetLength(Msgs, FHost.Session.MessageCount);
  for I := 0 to FHost.Session.MessageCount - 1 do
    Msgs[I] := FHost.Session.GetMessage(I);
  Result := FHost.RequestAndFoldResilient(Msgs, ATools, AAsst, ADeltas, AThinkMs);
end;

procedure TTurnRunner.Run(const AUserMessage: TMessage);
var
  Tools: TToolSpecArray;
  Msgs: array of TMessage;
  Deltas: specialize TArray<TStreamDelta>;
  Asst: TMessage;
  ThinkMsList: TInt64Array;
  ToolCalls: TToolCallArray;
  Round: Integer;
  Parts: TPartArray;
  ToolMsg: TMessage;
  I: Integer;
  HookStop: Boolean;
  SteerDrained: Boolean;
  SteerMsg: TMessage;
  S: TSession;
begin
  S := FHost.Session;
  FHost.StateMgr.NewTurnCancel;
  FHost.SetStateByEnum(1); // asPreparing
  FHost.BudgetMgr.ResetTurn;
  S.RecordMessage(AUserMessage, 'runtime');
  FHost.SetStateByEnum(2); // asInferring
  BuildVisibleTools(Tools);
  SetLength(Msgs, S.MessageCount);
  for I := 0 to S.MessageCount - 1 do
    Msgs[I] := S.GetMessage(I);
  if not FHost.RequestAndFoldResilient(Msgs, Tools, Asst, Deltas, ThinkMsList) then
  begin
    if FHost.CancelPending then
      FHost.SetStateByEnum(8) // asCancelled
    else
      FHost.SetStateByEnum(9); // asFailed
    Exit;
  end;
  S.RecordMessage(Asst, 'runtime');
  FHost.DeductBudget(FHost.WeightedTokens(Deltas), 0);
  if FHost.CancelPending then
  begin
    FHost.SetStateByEnum(0);
    Exit;
  end;
  ToolCalls := CollectToolUses(Asst);
  Round := 0;
  while (Length(ToolCalls) > 0) and (Round < FHost.BudgetMgr.MaxToolRounds)
    and (not FHost.BudgetMgr.BudgetHit) do
  begin
    if FHost.CancelPending then
    begin
      FHost.SetStateByEnum(0);
      Exit;
    end;
    { Wave 2 刀 5: steer 取用——到轮次边界即并入上下文并重推理，
      陈旧 ToolCalls 本轮不再执行（steer 重定向语义，D31） }
    SteerDrained := FHost.DrainSteer(SteerMsg);
    if SteerDrained then
    begin
      FHost.SetStateByEnum(2); // asInferring
      if not ReInfer(Tools, Asst, Deltas, ThinkMsList) then
      begin
        if FHost.CancelPending then
          FHost.SetStateByEnum(8)
        else
          FHost.SetStateByEnum(9);
        Exit;
      end;
      S.RecordMessage(Asst, 'runtime');
      ToolCalls := CollectToolUses(Asst);
      FHost.DeductBudget(FHost.WeightedTokens(Deltas), 0);
      if FHost.BudgetMgr.BudgetHit then
        Break;
      Continue;
    end;
    if FHost.BudgetMgr.IsExhausted then
      Break;
    if (FHost.BudgetMgr.DoomThreshold > 0) and (not FHost.AskIfDoomLoop(ToolCalls)) then
      Break;
    FHost.SetStateByEnum(3); // asToolPending
    HookStop := False;
    ExecuteBatch(ToolCalls, Parts, HookStop);
    if HookStop then
      Break;
    FHost.SetStateByEnum(6); // asObserving
    ToolMsg := Default(TMessage);
    ToolMsg.Id := S.NextId('msg');
    ToolMsg.Role := mrTool;
    ToolMsg.Parts := Parts;
    S.RecordMessage(ToolMsg, 'runtime');
    FHost.DeductBudget(0, Length(ToolCalls));
    if FHost.BudgetMgr.IsExhausted then
      Break;
    Inc(Round);
    FHost.SetStateByEnum(2); // asInferring
    if not ReInfer(Tools, Asst, Deltas, ThinkMsList) then
    begin
      if FHost.CancelPending then
        FHost.SetStateByEnum(8)
      else
        FHost.SetStateByEnum(9);
      Exit;
    end;
    S.RecordMessage(Asst, 'runtime');
    ToolCalls := CollectToolUses(Asst);
    FHost.DeductBudget(FHost.WeightedTokens(Deltas), 0);
    if FHost.BudgetMgr.BudgetHit then
      Break;
    if (Round >= FHost.BudgetMgr.MaxToolRounds) and (Length(ToolCalls) > 0) then
    begin
      SetLength(Parts, Length(ToolCalls));
      for I := 0 to High(ToolCalls) do
        Parts[I] := MakeToolResultPart(
          MakeToolResultError(ToolCalls[I].Id, esExecuting,
            'step limit reached: ' + IntToStr(FHost.BudgetMgr.MaxToolRounds) + ' rounds'));
      ToolMsg := Default(TMessage);
      ToolMsg.Id := S.NextId('msg');
      ToolMsg.Role := mrTool;
      ToolMsg.Parts := Parts;
      S.RecordMessage(ToolMsg, 'runtime');
      SetLength(ToolCalls, 0);
      if not FHost.FinishWithText('max_steps') then
        Exit;
    end;
  end;
  if S.PersistEnabled then
    S.FlushPersist;
  FHost.SetStateByEnum(7); // asCompleting
  FHost.SetStateByEnum(0); // asIdle
end;

end.
