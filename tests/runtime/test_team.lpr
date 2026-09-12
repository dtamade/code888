program test_team;

{**
 * Wave 2 刀 6 子代理团队门测（runtime 模块）。
 * fork_turns 上下文继承 + max_rounds 轮次帽 + mailbox 成员消息 +
 * 成员级 interrupt + team 并行扇出（结果按装配序回填）+ turn 纯
 * run_agent 批自动扇出 + 混合批保持串行。
 * 对照 codex multi_agents（借生存期语义）+ grok coordinator（借记账）；
 * 拒跨会话 mailbox（成员只归属本 team）。
 *}

{$I nextpas.core.settings.inc}

uses
  nextpas.core.thread.init,
  nextpas.core.base,
  nextpas.core.exception,
  nextpas.core.json,
  nextpas.core.json.builder,
  nextpas.core.json.value,
  nextpas.core.json.types,
  nextpas.core.sync,
  nextpas.core.test,
  nextpas.core.text.conv,
  nextpas.core.thread,
  nextpas.core.thread.intf,
  nextpas.core.time,
  code888.protocol,
  code888.session,
  code888.provider,
  code888.provider.fake,
  code888.runtime,
  code888.runtime.subagent,
  code888.runtime.steer,
  code888.tools,
  code888.workspace.permission;

var
  T: TTestSuite;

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
        if MsgsContain(AMessages, 'job-B') then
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

{ ── 纯函数 ──────────────────────────────────────────────────────────────── }

procedure TestForkParse;
var
  M: TSubagentFork;
  N: Integer;
begin
  ParseForkTurns('none', M, N);
  CheckEqual(Ord(sfNone), Ord(M), 'none');
  ParseForkTurns('', M, N);
  CheckEqual(Ord(sfNone), Ord(M), 'empty none');
  ParseForkTurns('garbage', M, N);
  CheckEqual(Ord(sfNone), Ord(M), 'garbage none');
  ParseForkTurns('all', M, N);
  CheckEqual(Ord(sfAll), Ord(M), 'all');
  ParseForkTurns(' ALL ', M, N);
  CheckEqual(Ord(sfAll), Ord(M), 'all case trim');
  ParseForkTurns('recent:3', M, N);
  CheckEqual(Ord(sfRecent), Ord(M), 'recent mode');
  CheckEqual(Int64(3), Int64(N), 'recent n');
  ParseForkTurns('recent', M, N);
  CheckEqual(Ord(sfRecent), Ord(M), 'bare recent');
  CheckEqual(Int64(kForkDefaultRecent), Int64(N), 'bare recent default');
  ParseForkTurns('recent:0', M, N);
  CheckEqual(Ord(sfNone), Ord(M), 'recent zero none');
  ParseForkTurns('recent:-2', M, N);
  CheckEqual(Ord(sfNone), Ord(M), 'recent neg none');
  ParseForkTurns('recent:9999', M, N);
  CheckEqual(Ord(sfRecent), Ord(M), 'recent huge mode');
  CheckEqual(Int64(kForkMaxMsgs), Int64(N), 'recent huge capped');
end;

procedure TestForkSeed;
var
  Parent, Seed: TMessageArray;
  I: Integer;
begin
  SetLength(Parent, 3);
  Parent[0] := MakeTextMessage('p0', mrUser, 'goal');
  Parent[1] := MakeTextMessage('p1', mrAssistant, 'draft');
  Parent[2] := MakeTextMessage('p2', mrUser, 'fix it');
  Seed := BuildSubagentSeedMessages('do it', Parent, sfNone, 0);
  CheckEqual(Int64(1), Int64(Length(Seed)), 'none single');
  CheckEqual('sa0', Seed[0].Id, 'prompt id');
  Seed := BuildSubagentSeedMessages('do it', Parent, sfRecent, 2);
  CheckEqual(Int64(3), Int64(Length(Seed)), 'recent 2+prompt');
  CheckEqual('sactx0', Seed[0].Id, 'ctx re-id');
  CheckTrue(Pos('draft', Seed[0].Parts[0].Text) > 0, 'recent tail order');
  CheckTrue(Pos('fix it', Seed[1].Parts[0].Text) > 0, 'recent tail 2');
  CheckTrue(Pos('do it', Seed[2].Parts[0].Text) > 0, 'prompt last');
  Seed := BuildSubagentSeedMessages('do it', Parent, sfAll, 0);
  CheckEqual(Int64(4), Int64(Length(Seed)), 'all 3+prompt');
  SetLength(Parent, kForkMaxMsgs + 10);
  for I := 0 to High(Parent) do
    Parent[I] := MakeTextMessage('px', mrUser, 'm' + IntToStr(I));
  Seed := BuildSubagentSeedMessages('do it', Parent, sfAll, 0);
  CheckEqual(Int64(kForkMaxMsgs + 1), Int64(Length(Seed)), 'all capped');
end;

procedure TestDefaultOpts;
var
  O: TSubagentRunOpts;
begin
  O := DefaultSubagentRunOpts;
  CheckTrue(O.AllowConfirm, 'confirm on by default');
  CheckEqual(Int64(0), Int64(O.MaxRounds), 'rounds default');
  CheckTrue(O.Mailbox = nil, 'no mailbox');
  CheckTrue(O.Cancel = nil, 'no cancel');
end;

{ ── RunSubagentOpts ─────────────────────────────────────────────────────── }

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

procedure TestRunForkRecent;
var
  H: TFakeSubHost;
  HostRef: ISubagentHost;
  G: TTeamIdGen;
  R: TSubagentRegistry;
  O: TSubagentRunOpts;
  Parent: TMessageArray;
  OutTxt: string;
  Ok: Boolean;
begin
  H := MakeHost(fmToolThenText);
  HostRef := H; { interface guard: refcount owns H }
  G := nil;
  R := MakeReg(G);
  try
    H.Needle := 'parent-goal-xyz';
    SetLength(Parent, 2);
    Parent[0] := MakeTextMessage('p0', mrUser, 'parent-goal-xyz');
    Parent[1] := MakeTextMessage('p1', mrAssistant, 'note');
    O := DefaultSubagentRunOpts;
    O.Parent := Parent;
    CheckTrue(RunSubagentOpts(H,
      '{"prompt":"sub job","fork_turns":"recent:5"}', O, OutTxt, Ok),
      'run ok');
    CheckTrue(Ok, 'ok');
    CheckTrue(H.SawNeedle, 'parent visible to member');
    CheckTrue(Pos('member-final', OutTxt) > 0, 'final text');
  finally
    R.Free;
    G.Free;
    ClearTools;
  end;
end;

procedure TestRunMaxRounds;
var
  H: TFakeSubHost;
  HostRef: ISubagentHost;
  G: TTeamIdGen;
  R: TSubagentRegistry;
  O: TSubagentRunOpts;
  OutTxt: string;
  Ok: Boolean;
begin
  H := MakeHost(fmAlwaysTool);
  HostRef := H; { interface guard: refcount owns H }
  G := nil;
  R := MakeReg(G);
  try
    O := DefaultSubagentRunOpts;
    CheckTrue(RunSubagentOpts(H, '{"prompt":"loop","max_rounds":2}', O,
      OutTxt, Ok), 'run ok');
    CheckTrue(Ok, 'ok');
    { 初轮 + 2 工具轮 = 3 次推理；探针执行 2 次 }
    CheckEqual(Int64(3), Int64(H.CallCount), '3 infers');
    CheckEqual(Int64(2), Int64(ProbeExec), '2 tool execs');
  finally
    R.Free;
    G.Free;
    ClearTools;
  end;
end;

procedure TestRunMailbox;
var
  H: TFakeSubHost;
  HostRef: ISubagentHost;
  G: TTeamIdGen;
  R: TSubagentRegistry;
  O: TSubagentRunOpts;
  Box: TSteerBox;
  OutTxt: string;
  Ok: Boolean;
begin
  H := MakeHost(fmToolThenText);
  HostRef := H; { interface guard: refcount owns H }
  G := nil;
  R := MakeReg(G);
  Box := TSteerBox.Create;
  try
    H.Needle := 'mailed-note-abc';
    H.ProbeName := 'TeamProbe';
    Box.Submit(MakeSteerItem('m1', 'mailed-note-abc', stCurrent));
    O := DefaultSubagentRunOpts;
    O.Mailbox := Box;
    CheckTrue(RunSubagentOpts(H, '{"prompt":"job"}', O, OutTxt, Ok),
      'run ok');
    CheckTrue(Ok, 'ok');
    CheckTrue(H.SawNeedle, 'mail visible after drain');
    CheckEqual(Int64(0), Int64(ProbeExec), 'stale calls skipped');
  finally
    Box.Free;
    R.Free;
    G.Free;
    ClearTools;
  end;
end;

procedure TestRunMemberCancel;
var
  H: TFakeSubHost;
  HostRef: ISubagentHost;
  G: TTeamIdGen;
  R: TSubagentRegistry;
  O: TSubagentRunOpts;
  Src: ICancellationSource;
  OutTxt: string;
  Ok: Boolean;
begin
  H := MakeHost(fmToolThenText);
  HostRef := H; { interface guard: refcount owns H }
  G := nil;
  R := MakeReg(G);
  try
    Src := CancellationSource();
    Src.Cancel;
    O := DefaultSubagentRunOpts;
    O.Cancel := Src.Token;
    CheckFalse(RunSubagentOpts(H, '{"prompt":"job"}', O, OutTxt, Ok),
      'cancelled false');
    CheckEqual('run_agent: cancelled', OutTxt, 'cancel text');
  finally
    R.Free;
    G.Free;
    ClearTools;
  end;
end;

procedure TestRunConfirmFailClosed;
var
  H: TFakeSubHost;
  HostRef: ISubagentHost;
  G: TTeamIdGen;
  R: TSubagentRegistry;
  O: TSubagentRunOpts;
  OutTxt: string;
  Ok: Boolean;
begin
  H := MakeHost(fmToolThenText);
  HostRef := H; { interface guard: refcount owns H }
  G := nil;
  R := MakeReg(G);
  try
    H.ProbeName := 'TeamConfirmProbe';
    H.Needle := 'team: confirm unavailable';
    O := DefaultSubagentRunOpts;
    O.AllowConfirm := False;
    CheckTrue(RunSubagentOpts(H, '{"prompt":"job"}', O, OutTxt, Ok),
      'run completes');
    CheckTrue(H.SawNeedle, 'denial recorded in context');
    CheckEqual(Int64(0), Int64(ProbeExec), 'probe never ran');
    CheckEqual(Int64(0), Int64(H.ConfirmCalls), 'no confirm asked');
  finally
    R.Free;
    G.Free;
    ClearTools;
  end;
end;

{ ── team 调度 ───────────────────────────────────────────────────────────── }

function MakeTeam(out H: TFakeSubHost; out G: TTeamIdGen;
  out R: TSubagentRegistry; AMode: TFakeMode; AWorkers: Integer
  ): TSubagentTeam;
begin
  H := MakeHost(AMode);
  G := nil;
  R := MakeReg(G);
  Result := TSubagentTeam.Create(H, R, AWorkers);
end;

procedure TestSpawnValidation;
var
  H: TFakeSubHost;
  HostRef: ISubagentHost;
  G: TTeamIdGen;
  R: TSubagentRegistry;
  Team: TSubagentTeam;
  Inputs: array of string;
  I: Integer;
begin
  Team := MakeTeam(H, G, R, fmToolThenText, 2);
  HostRef := H; { interface guard: refcount owns H }
  try
    CheckFalse(Team.Spawn([], [], 't'), 'empty rejected');
    SetLength(Inputs, kTeamMaxMembers + 1);
    for I := 0 to High(Inputs) do
      Inputs[I] := '{"prompt":"x"}';
    CheckFalse(Team.Spawn(Inputs, [], 't'), 'overcap rejected');
    CheckEqual(Int64(0), Int64(Team.MemberCount), 'no members');
    SetLength(Inputs, 1);
    Inputs[0] := '{"prompt":"x"}';
    H.ReleaseEv.SetEvent;
    CheckTrue(Team.Spawn(Inputs, [], 't'), 'spawn ok');
    CheckFalse(Team.Spawn(Inputs, [], 't'), 're-spawn rejected');
    CheckTrue(Team.WaitAll(-1), 'wait all');
  finally
    Team.Free;
    R.Free;
    G.Free;
    ClearTools;
  end;
end;

procedure TestTeamParallel;
var
  H: TFakeSubHost;
  HostRef: ISubagentHost;
  G: TTeamIdGen;
  R: TSubagentRegistry;
  Team: TSubagentTeam;
  Inputs: array of string;
  T0, T1: UInt64;
  OutTxt: string;
  Ok: Boolean;
  St: TSubagentTeamState;
begin
  Team := MakeTeam(H, G, R, fmEcho, 2);
  HostRef := H; { interface guard: refcount owns H }
  try
    H.SleepForMs := 300;
    SetLength(Inputs, 2);
    Inputs[0] := '{"prompt":"job-A"}';
    Inputs[1] := '{"prompt":"job-B"}';
    T0 := GetTickCount64;
    CheckTrue(Team.Spawn(Inputs, [], 't'), 'spawn');
    CheckEqual(Int64(2), Int64(Team.MemberCount), '2 members');
    CheckTrue(Team.WaitAll(-1), 'wait all');
    T1 := GetTickCount64;
    { 并行 ≈300ms；串行 ≥600ms；550ms 线证明重叠 }
    CheckTrue(T1 - T0 < 550, 'overlapped');
    CheckTrue(Team.MemberResult(0, OutTxt, Ok, St), 'result 0');
    CheckTrue(Ok and (St = tsDone), 'member 0 done');
    CheckTrue(Pos('out-A', OutTxt) > 0, 'order-stable 0');
    CheckTrue(Team.MemberResult(1, OutTxt, Ok, St), 'result 1');
    CheckTrue(Pos('out-B', OutTxt) > 0, 'order-stable 1');
    CheckFalse(Team.MemberResult(2, OutTxt, Ok, St), 'oob false');
    CheckEqual(Int64(2), Int64(R.Count), 'registry 2');
    CheckEqual(Ord(ssDone), Ord(R.HandleAt(0).State), 'handle done');
  finally
    Team.Free;
    R.Free;
    G.Free;
    ClearTools;
  end;
end;

procedure TestTeamWaitTimeout;
var
  H: TFakeSubHost;
  HostRef: ISubagentHost;
  G: TTeamIdGen;
  R: TSubagentRegistry;
  Team: TSubagentTeam;
  Inputs: array of string;
begin
  Team := MakeTeam(H, G, R, fmGated, 1);
  HostRef := H; { interface guard: refcount owns H }
  try
    SetLength(Inputs, 1);
    Inputs[0] := '{"prompt":"gated"}';
    CheckTrue(Team.Spawn(Inputs, [], 't'), 'spawn');
    CheckTrue(H.Entered.WaitTimeout(5000000000), 'member entered');
    CheckFalse(Team.WaitAll(80), 'timeout false');
    H.ReleaseEv.SetEvent;
    CheckTrue(Team.WaitAll(10000), 'completes after release');
  finally
    Team.Free;
    R.Free;
    G.Free;
    ClearTools;
  end;
end;

procedure TestTeamInterrupt;
var
  H: TFakeSubHost;
  HostRef: ISubagentHost;
  G: TTeamIdGen;
  R: TSubagentRegistry;
  Team: TSubagentTeam;
  Inputs: array of string;
  OutTxt: string;
  Ok: Boolean;
  St: TSubagentTeamState;
begin
  Team := MakeTeam(H, G, R, fmGated, 1);
  HostRef := H; { interface guard: refcount owns H }
  try
    SetLength(Inputs, 1);
    Inputs[0] := '{"prompt":"gated"}';
    CheckTrue(Team.Spawn(Inputs, [], 't'), 'spawn');
    CheckTrue(H.Entered.WaitTimeout(5000000000), 'member entered');
    Team.Interrupt(0);
    H.ReleaseEv.SetEvent;
    CheckTrue(Team.WaitAll(-1), 'wait all');
    CheckTrue(Team.MemberResult(0, OutTxt, Ok, St), 'result');
    CheckFalse(Ok, 'not ok');
    CheckEqual(Ord(tsCancelled), Ord(St), 'cancelled state');
    CheckEqual('run_agent: cancelled', OutTxt, 'cancel text');
    CheckEqual(Ord(ssCancelled), Ord(R.HandleAt(0).State),
      'registry cancelled');
  finally
    Team.Free;
    R.Free;
    G.Free;
    ClearTools;
  end;
end;

procedure TestTeamSendMessage;
var
  H: TFakeSubHost;
  HostRef: ISubagentHost;
  G: TTeamIdGen;
  R: TSubagentRegistry;
  Team: TSubagentTeam;
  Inputs: array of string;
  OutTxt: string;
  Ok: Boolean;
  St: TSubagentTeamState;
begin
  Team := MakeTeam(H, G, R, fmGated, 1);
  HostRef := H; { interface guard: refcount owns H }
  try
    H.Needle := 'hello-member-zz';
    SetLength(Inputs, 1);
    Inputs[0] := '{"prompt":"gated"}';
    CheckTrue(Team.Spawn(Inputs, [], 't'), 'spawn');
    CheckTrue(H.Entered.WaitTimeout(5000000000), 'member entered');
    CheckTrue(Team.SendMessage(0, 'hello-member-zz'), 'send ok');
    CheckEqual(Int64(1), Int64(Team.PendingMessages(0)), 'boxed');
    CheckFalse(Team.SendMessage(0, '   '), 'blank refused');
    H.ReleaseEv.SetEvent;
    CheckTrue(Team.WaitAll(-1), 'wait all');
    CheckTrue(H.SawNeedle, 'message consumed at boundary');
    CheckEqual(Int64(0), Int64(ProbeExec), 'stale calls skipped');
    CheckEqual(Int64(0), Int64(Team.PendingMessages(0)), 'box empty');
    CheckTrue(Team.MemberResult(0, OutTxt, Ok, St), 'result');
    CheckTrue(Ok and (St = tsDone), 'done');
    CheckFalse(Team.SendMessage(0, 'late'), 'late refused');
  finally
    Team.Free;
    R.Free;
    G.Free;
    ClearTools;
  end;
end;

{ ── turn 接线 ───────────────────────────────────────────────────────────── }

const
  ALPHA_IN = '{"prompt":"alpha-task"}';
  BETA_IN = '{"prompt":"beta-task"}';

var
  TeamConfirmCount: Integer;

function TeamConfirmHandler(const AToolName, AReason: string;
  out AApproved: Boolean; out AFeedback: string): Boolean;
begin
  Inc(TeamConfirmCount);
  AApproved := True;
  AFeedback := '';
  Result := True;
end;

type
  TTeamTurnProvider = class(TInterfacedObject, TLLMProvider)
  private
    FMu: INativeMutex;
  public
    CallCount: Integer;
    MixedFirst: Boolean;
    constructor Create;
    procedure SetAPIKey(const Key: string);
    function APIKey: string;
    procedure SetKeyEnvName(const AName: string);
    function RefreshAPIKey: Boolean;
    procedure SetBaseURL(const URL: string);
    function ChatCompletion(const Messages: array of TMessage;
      const Tools: array of TToolSpec): ILLMCompletion;
    function GetModels: specialize TArray<TLLMModel>;
  end;

constructor TTeamTurnProvider.Create;
begin
  inherited Create;
  FMu := Mutex;
end;

procedure TTeamTurnProvider.SetAPIKey(const Key: string);
begin
end;

function TTeamTurnProvider.APIKey: string;
begin
  Result := '';
end;

procedure TTeamTurnProvider.SetKeyEnvName(const AName: string);
begin
end;

function TTeamTurnProvider.RefreshAPIKey: Boolean;
begin
  Result := False;
end;

procedure TTeamTurnProvider.SetBaseURL(const URL: string);
begin
end;

function TTeamTurnProvider.ChatCompletion(const Messages: array of TMessage;
  const Tools: array of TToolSpec): ILLMCompletion;
var
  D: TStreamDeltaArray;
  HasA, HasB, HasTool: Boolean;
  I: Integer;
begin
  FMu.Acquire;
  try
    Inc(CallCount);
  finally
    FMu.Release;
  end;
  HasA := MsgsContain(Messages, 'alpha-task');
  HasB := MsgsContain(Messages, 'beta-task');
  HasTool := False;
  for I := 0 to High(Messages) do
    if Messages[I].Role = mrTool then
      HasTool := True;
  if HasTool then
    D := TextDeltas('fanout done')
  else if HasA and not HasB then
    D := TextDeltas('out-alpha')
  else if HasB and not HasA then
    D := TextDeltas('out-beta')
  else if HasA and HasB then
    D := TextDeltas('out-both')
  else if MixedFirst then
  begin
    { 混合批首轮：run_agent + 普通工具 → 串行路径 }
    MixedFirst := False;
    SetLength(D, 5);
    D[0] := EmptyStreamDelta;
    D[0].Kind := sdkToolUseStart;
    D[0].ToolId := 'call_a';
    D[0].ToolName := TOOL_RUN_AGENT;
    D[0].ToolIndex := 0;
    D[1] := EmptyStreamDelta;
    D[1].Kind := sdkToolUseEnd;
    D[1].ToolId := 'call_a';
    D[1].ToolInput := TOwnedJson(ALPHA_IN);
    D[2] := EmptyStreamDelta;
    D[2].Kind := sdkToolUseStart;
    D[2].ToolId := 'call_p';
    D[2].ToolName := 'TeamProbe';
    D[2].ToolIndex := 1;
    D[3] := EmptyStreamDelta;
    D[3].Kind := sdkToolUseEnd;
    D[3].ToolId := 'call_p';
    D[3].ToolInput := TOwnedJson('{"path":"/tmp/probe.txt"}');
    D[4] := EmptyStreamDelta;
    D[4].Kind := sdkMessageEnd;
    D[4].FinishReason := frToolCalls;
    D[4].Done := True;
  end
  else
  begin
    { 首轮：双 run_agent tool_use（纯批 → team 扇出） }
    SetLength(D, 5);
    D[0] := EmptyStreamDelta;
    D[0].Kind := sdkToolUseStart;
    D[0].ToolId := 'call_a';
    D[0].ToolName := TOOL_RUN_AGENT;
    D[0].ToolIndex := 0;
    D[1] := EmptyStreamDelta;
    D[1].Kind := sdkToolUseEnd;
    D[1].ToolId := 'call_a';
    D[1].ToolInput := TOwnedJson('{"prompt":"alpha-task"}');
    D[2] := EmptyStreamDelta;
    D[2].Kind := sdkToolUseStart;
    D[2].ToolId := 'call_b';
    D[2].ToolName := TOOL_RUN_AGENT;
    D[2].ToolIndex := 1;
    D[3] := EmptyStreamDelta;
    D[3].Kind := sdkToolUseEnd;
    D[3].ToolId := 'call_b';
    D[3].ToolInput := TOwnedJson('{"prompt":"beta-task"}');
    D[4] := EmptyStreamDelta;
    D[4].Kind := sdkMessageEnd;
    D[4].FinishReason := frToolCalls;
    D[4].Done := True;
  end;
  Result := TBufferedCompletion.Create(D);
end;

function TTeamTurnProvider.GetModels: specialize TArray<TLLMModel>;
begin
  Result := nil;
end;

procedure PreseedApprovals(Rt: TRuntime);
begin
  { run_agent 确认经回调批准（S32 同例；approval store 预填要求输入
    JSON 逐字节一致，fold 归一化后易失配，回调更稳） }
  TeamConfirmCount := 0;
  Rt.SetConfirmCallback(@TeamConfirmHandler);
end;

procedure SetupTurnTools(Rt: TRuntime);
var
  PermCtx: TPermissionContext;
  ToolCtx: TToolContext;
begin
  { Phase3 全集（含 run_agent 规格）+ 本文件探针 }
  ClearTools;
  CheckTrue(RegisterPhase3Tools, 'register phase3');
  RegisterProbes(False);
  Rt.SetTools(ListToolSpecs);
  PermCtx := DefaultPermissionContext;
  PermCtx.LogicalRoot := '/tmp';
  PermCtx.Trusted := True;
  Rt.SetPermissionContext(PermCtx);
  ToolCtx := Default(TToolContext);
  ToolCtx.LogicalRoot := '/tmp';
  Rt.SetToolContext(ToolCtx);
end;

function ToolResultTexts(const AMsg: TMessage): string;
var
  I: Integer;
  TRs: TToolResultArray;
begin
  Result := '';
  TRs := CollectToolResults(AMsg);
  for I := 0 to High(TRs) do
    Result := Result + '|' + TRs[I].Text;
end;

procedure TestTurnFanout;
var
  Sess: TSession;
  Rt: TRuntime;
  Prov: TTeamTurnProvider;
  Msg: TMessage;
  S: string;
begin
  Sess := TSession.Create('team-turn');
  Rt := TRuntime.Create;
  try
    Prov := TTeamTurnProvider.Create;
    SetupTurnTools(Rt);
    Rt.BindSession(Sess, False);
    Rt.SetProvider(Prov);
    PreseedApprovals(Rt);
    Rt.RunTurnText('go');
    { user / asst(2 calls) / tool(2 results) / asst(text) }
    CheckEqual(Int64(4), Int64(Sess.MessageCount), '4 messages');
    Msg := Sess.GetMessage(2);
    CheckEqual(Ord(mrTool), Ord(Msg.Role), 'tool msg');
    S := ToolResultTexts(Msg);
    CheckTrue(Pos('out-alpha', S) > 0, 'alpha result');
    CheckTrue(Pos('out-beta', S) > 0, 'beta result');
    { 首轮 + 2 成员推理 + 工具后收尾 = 4 次调用 }
    CheckEqual(Int64(4), Int64(Prov.CallCount), '4 infers');
    CheckEqual(Int64(2), Int64(Rt.SubagentCount), '2 handles');
  finally
    Rt.Free;
    Sess.Free;
    ClearTools;
  end;
end;

procedure TestTurnMixedSerial;
var
  Sess: TSession;
  Rt: TRuntime;
  Prov: TTeamTurnProvider;
  Msg: TMessage;
  S: string;
begin
  Sess := TSession.Create('team-mixed');
  Rt := TRuntime.Create;
  try
    Prov := TTeamTurnProvider.Create;
    Prov.MixedFirst := True;
    SetupTurnTools(Rt);
    Rt.BindSession(Sess, False);
    Rt.SetProvider(Prov);
    PreseedApprovals(Rt);
    Rt.RunTurnText('go mixed');
    { 混合批走串行：探针被执行 + 成员结果同在 }
    CheckEqual(Int64(1), Int64(ProbeExec), 'probe ran serially');
    Msg := Sess.GetMessage(2);
    CheckEqual(Ord(mrTool), Ord(Msg.Role), 'tool msg');
    S := ToolResultTexts(Msg);
    CheckTrue(Pos('out-alpha', S) > 0, 'member result');
    CheckTrue(Pos('probe-hit', S) > 0, 'probe result');
    CheckEqual(Int64(1), Int64(Rt.SubagentCount), '1 handle');
  finally
    Rt.Free;
    Sess.Free;
    ClearTools;
  end;
end;

begin
  ProbeMu := Mutex;
  T := TTestSuite.Create('team');
  T.Test('fork parse variants', @TestForkParse);
  T.Test('fork seed assembly', @TestForkSeed);
  T.Test('default opts', @TestDefaultOpts);
  T.Test('run fork recent honored', @TestRunForkRecent);
  T.Test('run max_rounds caps', @TestRunMaxRounds);
  T.Test('run mailbox redirect', @TestRunMailbox);
  T.Test('run member cancel', @TestRunMemberCancel);
  T.Test('run confirm fail-closed', @TestRunConfirmFailClosed);
  T.Test('spawn validation', @TestSpawnValidation);
  T.Test('team parallel overlap', @TestTeamParallel);
  T.Test('team wait timeout', @TestTeamWaitTimeout);
  T.Test('team interrupt', @TestTeamInterrupt);
  T.Test('team send message', @TestTeamSendMessage);
  T.Test('turn fan-out two agents', @TestTurnFanout);
  T.Test('turn mixed batch serial', @TestTurnMixedSerial);
  if not T.Run then
    Halt(1);
end.
