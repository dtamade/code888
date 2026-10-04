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
    ConfirmCalls: Integer;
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
      out AApproved: Boolean; out AFeedback: string): Boolean;
    function ApprovalCheck(const AKey: string;
      out AApproved: Boolean): Boolean;
    procedure ApprovePut(const AKey: string; AApproved: Boolean);
    procedure AuditPlanDecision(const ACallId, AToolName: string;
      AApproved: Boolean; const AFeedback: string);
    function MaxToolRounds: Integer;
    procedure BudgetDeduct(ATokens, ATools: Int64);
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
end;

function TFakeSubHost.ChatComplete(const AMessages: TMessageArray;
  const ATools: TToolSpecArray): ILLMCompletion;
var
  D: TStreamDeltaArray;
  N: Integer;
  M: TFakeMode;
begin
  FMu.Acquire;
  try
    Inc(CallCount);
    N := CallCount;
    M := Mode;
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
  Result.Trusted := True;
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
  Result := False;
end;

function TFakeSubHost.ConfirmAsk(const AName, AReason: string;
  out AApproved: Boolean; out AFeedback: string): Boolean;
begin
  FMu.Acquire;
  try
    Inc(ConfirmCalls);
  finally
    FMu.Release;
  end;
  AApproved := False;
  AFeedback := 'fake: no confirm';
  Result := True;
end;

function TFakeSubHost.ApprovalCheck(const AKey: string;
  out AApproved: Boolean): Boolean;
begin
  AApproved := False;
  Result := False;
end;

procedure TFakeSubHost.ApprovePut(const AKey: string; AApproved: Boolean);
begin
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
