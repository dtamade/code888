{ Shared subagent test doubles (team + jobs binaries).
  Included in program scope; requires uses: core base/exception/json/
  json.builder/json.value/json.types/sync/test/text.conv/thread/
  thread.intf/time + protocol/session/provider/runtime.subagent/
  runtime.steer/tools/workspace.permission. }
{ ── 探针工具 ────────────────────────────────────────────────────────────── }

var
  ProbeExecCount: Integer;
  ProbeMu: INativeMutex;

function ToolTeamProbe(const ACtx: TToolContext; const AInput: TJsonValue;
  out AResult: TToolResult): Boolean;
begin
  ProbeMu.Acquire;
  try
    Inc(ProbeExecCount);
  finally
    ProbeMu.Release;
  end;
  AResult := MakeToolResultOkText('', 'probe-hit');
  Result := True;
end;

procedure RegisterProbes(AClear: Boolean = True);
var
  B: IJsonBuilder;
  Cap: TToolCapabilities;
begin
  if AClear then
    ClearTools;
  ProbeMu.Acquire;
  try
    ProbeExecCount := 0;
  finally
    ProbeMu.Release;
  end;
  B := JsonBuilder(32);
  B.BeginObject;
  B.EndObject;
  CheckTrue(RegisterTool('TeamProbe', 'team probe', TOwnedJson(B.ToString),
    pcRead, seNone, @ToolTeamProbe), 'register probe');
  B := JsonBuilder(32);
  B.BeginObject;
  B.EndObject;
  Cap := DefaultToolCapabilities;
  Cap.NeedsConfirm := True;
  CheckTrue(RegisterToolCap('TeamConfirmProbe', 'confirm probe',
    TOwnedJson(B.ToString), pcRead, seNone, @ToolTeamProbe, Cap),
    'register confirm probe');
end;

function ProbeExec: Integer;
begin
  ProbeMu.Acquire;
  try
    Result := ProbeExecCount;
  finally
    ProbeMu.Release;
  end;
end;

{ ── delta 脚本 ──────────────────────────────────────────────────────────── }

function ToolUseDeltas(const AToolId, AToolName, AInputJson: string
  ): TStreamDeltaArray;
begin
  Result := nil;
  SetLength(Result, 3);
  Result[0] := EmptyStreamDelta;
  Result[0].Kind := sdkToolUseStart;
  Result[0].ToolId := AToolId;
  Result[0].ToolName := AToolName;
  Result[0].ToolIndex := 0;
  Result[1] := EmptyStreamDelta;
  Result[1].Kind := sdkToolUseEnd;
  Result[1].ToolId := AToolId;
  Result[1].ToolInput := TOwnedJson(AInputJson);
  Result[2] := EmptyStreamDelta;
  Result[2].Kind := sdkMessageEnd;
  Result[2].FinishReason := frToolCalls;
  Result[2].Done := True;
end;

function TextDeltas(const AText: string): TStreamDeltaArray;
begin
  Result := nil;
  SetLength(Result, 2);
  Result[0] := EmptyStreamDelta;
  Result[0].Kind := sdkTextDelta;
  Result[0].Text := AText;
  Result[1] := EmptyStreamDelta;
  Result[1].Kind := sdkMessageEnd;
  Result[1].FinishReason := frStop;
  Result[1].Done := True;
end;

function MsgsContain(const AMsgs: array of TMessage;
  const ANeedle: string): Boolean;
var
  I, J: Integer;
begin
  Result := False;
  for I := 0 to High(AMsgs) do
    for J := 0 to High(AMsgs[I].Parts) do
    begin
      if (AMsgs[I].Parts[J].Kind = pkText) and
        (Pos(ANeedle, AMsgs[I].Parts[J].Text) > 0) then
        Exit(True);
      { 工具结果为 pkToolResult：文本/Error 分置两处 }
      if AMsgs[I].Parts[J].Kind = pkToolResult then
      begin
        if Pos(ANeedle, AMsgs[I].Parts[J].ToolResult.Text) > 0 then
          Exit(True);
        if Pos(ANeedle, AMsgs[I].Parts[J].ToolResult.Error) > 0 then
          Exit(True);
      end;
    end;
end;

{ ── 假宿主（23 方法；provider 内建脚本，锁守卫） ─────────────────────────── }

type
  TFakeMode = (fmToolThenText, fmAlwaysTool, fmGated, fmEcho);

  TFakeSubHost = class(TInterfacedObject, ISubagentHost)
  private
    FMu: INativeMutex;
  public
    Mode: TFakeMode;
    SleepForMs: Integer;
    LongEcho: string;
    ProbeName: string;
    Needle: string;
    SawNeedle: Boolean;
    CallCount: Integer;
    Entered: IEvent;
    ReleaseEv: IEvent;
    Tools: TToolSpecArray;
    ToolCtx: TToolContext;
    CancelSrc: ICancellationSource;
    MaxRounds: Integer;
    MsgSeq: Integer;
    TokUsed: Int64;
    TokLimit: Int64;
    { H7：捕获最近一次 ChatComplete 收到的完整消息序列（门测断言用）。 }
    LastMsgs: TMessageArray;
    LastMsgCount: Integer;
    SawAssistantWithToolUse: Boolean;
    { T2 usage 注入：EmitUsage 开时 ChatComplete 给尾段 message_end 盖用量
      （与 provider 真实 usage 口径同形），供子代理推理计费门测；
      缺省关闭，旧脚本零行为差。 }
    EmitUsage: Boolean;
    UsageInTokens: Int64;
    UsageOutTokens: Int64;
    ConfirmCalls: Integer;
    { R-B20：Trusted 档案豁免工具 capability 确认。默认 True 保持既有
      腿语义；需要钉「无确认通道 → fail-closed」的腿把它置 False。 }
    Trusted: Boolean;
    { F-F always 测试面：脚本化批准 + always 标志 + 沉淀键记录 +
      可读存储回放（ApprovalCheck 命中 PutKeys/PutAlwaysKeys 即免问，
      与 TOpsShared.ApprovalStoreHas 同语义，缺省 False 拒绝）；
      确认通道开关 ScriptConfirm 与批准值正交（生产 HasConfirm 以
      Assigned(FConfirm) 判在位，批准值由回调返回；旧假面缺省关闭）。 }
    ScriptApprove: Boolean;
    ScriptAlways: Boolean;
    ScriptConfirm: Boolean;
    PutKeys: TStringArray;
    PutAlwaysKeys: TStringArray;
    { F-F 前缀拒因注入（防御性分支可达面：生产沉淀路径只写 True；
      此处经测试面直写拒绝态，ApprovalCheck 回放 False 命中，
      与 ApprovalStoreHas 有值+False 同语义）。 }
    DenyAlwaysKeys: TStringArray;
    RetryNotes: Integer;
    constructor Create(AMode: TFakeMode);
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
    function AcquireExecCtx: TExecCtx;
    function FireHook(AType: THookType; const AKind: string;
      const APayload: string): THookFireResult;
    function HasConfirmCallback: Boolean;
    function ConfirmAsk(const AName, AReason: string;
      out AApproved: Boolean; out AFeedback: string;
      out AAlways: Boolean): Boolean;
    function ApprovalCheck(const AKey: string;
      out AApproved: Boolean): Boolean;
    procedure ApprovePut(const AKey: string; AApproved: Boolean);
    { F-F 前缀拒因注入（防御性分支测试面，见字段注记）。 }
    procedure DenyAlways(const AKey: string);
    function ApprovePutAlways(const AKey: string;
      AApproved: Boolean): Boolean;
    procedure AuditPlanDecision(const ACallId, AToolName: string;
      AApproved: Boolean; const AFeedback: string);
    function MaxToolRounds: Integer;
    procedure BudgetDeduct(ATokens, ATools: Int64);
    { T2 单源委托：fake 无 budget，经同公式直算（output×4+input×1，
      与 TRuntimeBudget.WeightedTokens 同口径；累加语义见 BudgetDeduct） }
    function WeightedTokens(
      const ADeltas: specialize TArray<TStreamDelta>): Int64;
  end;

constructor TFakeSubHost.Create(AMode: TFakeMode);
begin
  inherited Create;
  FMu := Mutex;
  Mode := AMode;
  ProbeName := 'TeamProbe';
  MaxRounds := 10;
  CancelSrc := CancellationSource();
  Entered := Event(True);
  ReleaseEv := Event(True);
  ToolCtx := Default(TToolContext);
  ToolCtx.LogicalRoot := '/tmp';
  Trusted := True;
end;

function TFakeSubHost.ChatComplete(const AMessages: TMessageArray;
  const ATools: TToolSpecArray): ILLMCompletion;
var
  D: TStreamDeltaArray;
  N: Integer;
  M: TFakeMode;
  EU: Boolean;
  EI, EO: Int64;
  K: Integer;
begin
  FMu.Acquire;
  try
    Inc(CallCount);
    N := CallCount;
    M := Mode;
    { H7：记录本轮消息序列 + 是否含「带 tool_use 的 assistant 回合」。 }
    LastMsgs := Copy(AMessages, 0, Length(AMessages));
    LastMsgCount := Length(AMessages);
    SawAssistantWithToolUse := False;
    for K := 0 to High(AMessages) do
      if (AMessages[K].Role = mrAssistant) and
         (Length(CollectToolUses(AMessages[K])) > 0) then
        SawAssistantWithToolUse := True;
    EU := EmitUsage;
    EI := UsageInTokens;
    EO := UsageOutTokens;
    if (Needle <> '') and MsgsContain(AMessages, Needle) then
      SawNeedle := True;
  finally
    FMu.Release;
  end;
  case M of
    fmAlwaysTool:
      D := ToolUseDeltas('c' + IntToStr(N), ProbeName, '{"path":"/tmp/probe.txt"}');
    fmGated:
      begin
        if N = 1 then
        begin
          Entered.SetEvent;
          ReleaseEv.Wait;
          D := ToolUseDeltas('cg', ProbeName, '{"path":"/tmp/probe.txt"}');
        end
        else
          D := TextDeltas('gated-final');
      end;
    fmEcho:
      begin
        SleepMs(SleepForMs);
        if LongEcho <> '' then
          D := TextDeltas(LongEcho)
        else if MsgsContain(AMessages, 'job-B') then
          D := TextDeltas('out-B')
        else
          D := TextDeltas('out-A');
      end;
  else
    if N = 1 then
      D := ToolUseDeltas('c1', ProbeName, '{"path":"/tmp/probe.txt"}')
    else
      D := TextDeltas('member-final');
  end;
  if EU and (Length(D) > 0) and (D[High(D)].Kind = sdkMessageEnd) then
  begin
    D[High(D)].HasUsage := True;
    D[High(D)].Usage.InputTokens := EI;
    D[High(D)].Usage.OutputTokens := EO;
  end;
  Result := TBufferedCompletion.Create(D);
end;

procedure TFakeSubHost.DrainObserved(const AComp: ILLMCompletion;
  out ADeltas: specialize TArray<TStreamDelta>;
  out AThinkMsList: TInt64Array);
var
  D: TStreamDelta;
  N: Integer;
begin
  ADeltas := nil;
  AThinkMsList := nil;
  N := 0;
  while AComp.NextDelta(D) do
  begin
    SetLength(ADeltas, N + 1);
    ADeltas[N] := D;
    Inc(N);
  end;
end;

function TFakeSubHost.ProviderMaxRetries: Integer;
begin
  Result := 0;
end;

function TFakeSubHost.ErrorRetryable(const E: ELLMError): Boolean;
begin
  Result := False;
end;

function TFakeSubHost.RetryDelayMs(const E: ELLMError;
  AAttempt: Integer): Int64;
begin
  Result := 0;
end;

function TFakeSubHost.BackoffMs(AAttempt: Integer): Int64;
begin
  Result := 0;
end;

function TFakeSubHost.TurnCancel: ICancellationSource;
begin
  Result := CancelSrc;
end;

function TFakeSubHost.CancelPendingNow: Boolean;
begin
  Result := (CancelSrc <> nil) and (CancelSrc.Token <> nil) and
    CancelSrc.Token.IsCancelled;
end;

procedure TFakeSubHost.StreamRetryEvent(const AReason: string;
  AAttempt, AMax: Integer; ADelayMs: Int64);
begin
  FMu.Acquire;
  try
    Inc(RetryNotes);
  finally
    FMu.Release;
  end;
end;

procedure TFakeSubHost.StreamResumed;
begin
end;

function TFakeSubHost.RestartCallback: TRuntimeRestartCallback;
begin
  Result := nil;
end;

function TFakeSubHost.NextMessageId: string;
begin
  FMu.Acquire;
  try
    Inc(MsgSeq);
    Result := 'tx' + IntToStr(MsgSeq);
  finally
    FMu.Release;
  end;
end;

function TFakeSubHost.BudgetExhausted: Boolean;
begin
  FMu.Acquire;
  try
    Result := (TokLimit > 0) and (TokUsed >= TokLimit);
  finally
    FMu.Release;
  end;
end;

function TFakeSubHost.AllTools: TToolSpecArray;
begin
  Result := Tools;
end;

function TFakeSubHost.DecisionContext(const ASpec: TToolSpec;
  const AInput: string): TPermissionContext;
begin
  Result := DefaultPermissionContext;
  Result.Trusted := Trusted;
  Result.LogicalRoot := '/tmp';
  { 调用输入是裁决主体（Read=路径等）；缺省即 fail-closed，全员拒绝 }
  Result.CallInput := AInput;
end;

function TFakeSubHost.AcquireToolCtx: TToolContext;
begin
  Result := ToolCtx;
end;

function TFakeSubHost.AcquireExecCtx: TExecCtx;
begin
  { L6 T2：fake 无 env，投影走 Resolve 缺省（生产经 TRuntimeSubagentHost 覆盖）。 }
  Result := ExecCtxFromToolCtx(ToolCtx);
end;

function TFakeSubHost.FireHook(AType: THookType; const AKind: string;
  const APayload: string): THookFireResult;
begin
  Result := hfrContinue;
end;

function TFakeSubHost.HasConfirmCallback: Boolean;
begin
  Result := ScriptConfirm;
end;

function TFakeSubHost.ConfirmAsk(const AName, AReason: string;
  out AApproved: Boolean; out AFeedback: string;
  out AAlways: Boolean): Boolean;
begin
  FMu.Acquire;
  try
    Inc(ConfirmCalls);
  finally
    FMu.Release;
  end;
  { F-F：脚本化批准（缺省沿旧假失败语义；脚本开时按脚本批准 + always）。 }
  AApproved := ScriptApprove;
  if ScriptApprove then
    AFeedback := ''
  else
    AFeedback := 'fake: no confirm';
  AAlways := ScriptApprove and ScriptAlways;
  Result := True;
end;

function TFakeSubHost.ApprovalCheck(const AKey: string;
  out AApproved: Boolean): Boolean;
var
  I: Integer;
begin
  { F-F：存储回放——精确键与前缀键任一命中即免问（批准态回放；
    拒绝态条目不存在：拒绝不沉淀，见 AuthorizeCall 调用点；
    DenyAlwaysKeys 为防御性分支测试面（前缀记拒绝即拒），
    命中回放 False（与 ApprovalStoreHas 有值+False 同语义）。 }
  for I := 0 to High(DenyAlwaysKeys) do
    if DenyAlwaysKeys[I] = AKey then
    begin
      AApproved := False;
      Exit(True);
    end;
  for I := 0 to High(PutKeys) do
    if PutKeys[I] = AKey then
    begin
      AApproved := True;
      Exit(True);
    end;
  for I := 0 to High(PutAlwaysKeys) do
    if PutAlwaysKeys[I] = AKey then
    begin
      AApproved := True;
      Exit(True);
    end;
  AApproved := False;
  Result := False;
end;

procedure TFakeSubHost.DenyAlways(const AKey: string);
begin
  SetLength(DenyAlwaysKeys, Length(DenyAlwaysKeys) + 1);
  DenyAlwaysKeys[High(DenyAlwaysKeys)] := AKey;
end;

procedure TFakeSubHost.ApprovePut(const AKey: string; AApproved: Boolean);
begin
  SetLength(PutKeys, Length(PutKeys) + 1);
  PutKeys[High(PutKeys)] := AKey;
end;

function TFakeSubHost.ApprovePutAlways(const AKey: string;
  AApproved: Boolean): Boolean;
begin
  SetLength(PutAlwaysKeys, Length(PutAlwaysKeys) + 1);
  PutAlwaysKeys[High(PutAlwaysKeys)] := AKey;
  Result := True;
end;

procedure TFakeSubHost.AuditPlanDecision(const ACallId, AToolName: string;
  AApproved: Boolean; const AFeedback: string);
begin
end;

function TFakeSubHost.MaxToolRounds: Integer;
begin
  Result := MaxRounds;
end;

procedure TFakeSubHost.BudgetDeduct(ATokens, ATools: Int64);
begin
  FMu.Acquire;
  try
    Inc(TokUsed, ATokens + ATools);
  finally
    FMu.Release;
  end;
end;

function TFakeSubHost.WeightedTokens(
  const ADeltas: specialize TArray<TStreamDelta>): Int64;
var
  I: Integer;
begin
  { T2 单源同公式：fake 无 budget，经 message_end 用量直算
    （output×4+input×1，M8②——与 TRuntimeBudget.WeightedTokens 同口径） }
  Result := 0;
  for I := 0 to High(ADeltas) do
    if (ADeltas[I].Kind = sdkMessageEnd) and ADeltas[I].HasUsage then
      Inc(Result, ADeltas[I].Usage.OutputTokens * 4 +
        ADeltas[I].Usage.InputTokens);
end;

{ ── 登记簿 id 源 ────────────────────────────────────────────────────────── }

type
  TTeamIdGen = class
    Seq: Integer;
    function NextId(const APrefix: string): string;
    function NowStr: string;
  end;

function TTeamIdGen.NextId(const APrefix: string): string;
begin
  Inc(Seq);
  Result := APrefix + IntToStr(Seq);
end;

function TTeamIdGen.NowStr: string;
begin
  Result := 't';
end;

function MakeHost(AMode: TFakeMode): TFakeSubHost;
begin
  RegisterProbes;
  Result := TFakeSubHost.Create(AMode);
  Result.Tools := ListToolSpecs;
end;

function MakeReg(out G: TTeamIdGen): TSubagentRegistry;
begin
  G := TTeamIdGen.Create;
  Result := TSubagentRegistry.Create(@G.NextId, @G.NowStr);
end;
