program test_compact;

{**
 * Wave 3 刀 9 预算化压缩门测（runtime 模块）。
 * 三旋钮规划（纯函数）+ token 预算自动触发 + 剪枝 + 摘要提供方分流 +
 * Pre/PostCompact hooks + D34 决策事件 + 溢出路径保持。
 * 对照 opencode compaction（借旋钮）+ codex 预算。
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
  code888.provider.sampling,
  code888.runtime,
  code888.runtime.compact,
  code888.runtime.subagent,
  code888.hooks,
  code888.tools,
  code888.workspace.permission;

var
  T: TTestSuite;

{ ── 纯函数 ──────────────────────────────────────────────────────────────── }

function MkUser(const AId, AText: string): TMessage;
begin
  Result := MakeTextMessage(AId, mrUser, AText);
end;

function MkAsst(const AId, AText: string): TMessage;
begin
  Result := MakeTextMessage(AId, mrAssistant, AText);
end;

function MkSys(const AId, AText: string): TMessage;
begin
  Result := MakeTextMessage(AId, mrSystem, AText);
end;

procedure TestPlanTail;
var
  Ms: array of TMessage;
  K: TCompactKnobs;
  P: TCompactPlan;
begin
  SetLength(Ms, 6);
  Ms[0] := MkUser('u1', 'a');
  Ms[1] := MkAsst('a1', 'b');
  Ms[2] := MkUser('u2', 'c');
  Ms[3] := MkAsst('a2', 'd');
  Ms[4] := MkUser('u3', 'e');
  Ms[5] := MkAsst('a3', 'f');
  K := DefaultCompactKnobs;
  K.TailTurns := 2;
  K.PreserveRecent := 0;
  P := PlanCompaction(Ms, K);
  CheckEqual(Int64(2), Int64(P.KeepFrom), 'keep from u2');
  CheckEqual(Int64(2), Int64(P.HeadMsgs), 'head 2');
  CheckEqual(Int64(4), Int64(P.TailMsgs), 'tail 4');
end;

procedure TestPlanPreserve;
var
  Ms: array of TMessage;
  K: TCompactKnobs;
  P: TCompactPlan;
begin
  SetLength(Ms, 6);
  Ms[0] := MkUser('u1', 'a');
  Ms[1] := MkAsst('a1', 'b');
  Ms[2] := MkUser('u2', 'c');
  Ms[3] := MkAsst('a2', 'd');
  Ms[4] := MkUser('u3', 'e');
  Ms[5] := MkAsst('a3', 'f');
  K := DefaultCompactKnobs;
  K.TailTurns := 1;
  K.PreserveRecent := 5;
  P := PlanCompaction(Ms, K);
  CheckEqual(Int64(1), Int64(P.KeepFrom), 'preserve wins');
end;

procedure TestPlanSparse;
var
  Ms: array of TMessage;
  K: TCompactKnobs;
  P: TCompactPlan;
begin
  SetLength(Ms, 2);
  Ms[0] := MkUser('u1', 'a');
  Ms[1] := MkAsst('a1', 'b');
  K := DefaultCompactKnobs;
  K.TailTurns := 5;
  K.PreserveRecent := 0;
  P := PlanCompaction(Ms, K);
  CheckEqual(Int64(0), Int64(P.KeepFrom), 'few turns keep all');
end;

procedure TestPlanNoUser;
var
  Ms: array of TMessage;
  K: TCompactKnobs;
  P: TCompactPlan;
begin
  SetLength(Ms, 2);
  Ms[0] := MkSys('s1', 'a');
  Ms[1] := MkSys('s2', 'b');
  K := DefaultCompactKnobs;
  K.TailTurns := 5;
  K.PreserveRecent := 0;
  P := PlanCompaction(Ms, K);
  CheckEqual(Int64(2), Int64(P.KeepFrom), 'no turns all compressible');
end;

procedure TestPlanTailZero;
var
  Ms: array of TMessage;
  K: TCompactKnobs;
  P: TCompactPlan;
begin
  SetLength(Ms, 3);
  Ms[0] := MkUser('u1', 'a');
  Ms[1] := MkAsst('a1', 'b');
  Ms[2] := MkUser('u2', 'c');
  K := DefaultCompactKnobs;
  K.TailTurns := 0;
  K.PreserveRecent := 0;
  P := PlanCompaction(Ms, K);
  CheckEqual(Int64(3), Int64(P.KeepFrom), 'tail zero compresses all');
end;

procedure TestEstimate;
var
  Ms: array of TMessage;
  M: TMessage;
begin
  SetLength(Ms, 2);
  Ms[0] := MkUser('u1', 'abcd');
  M := MakeTextMessage('t1', mrTool, '');
  M.Parts[0] := MakeToolResultPart(MakeToolResultOkText('c1', '12345678'));
  Ms[1] := M;
  { 4 + 8 = 12 字符 → (12+3) div 4 = 3 }
  CheckEqual(Int64(3), Int64(EstimateMessageTokens(Ms)), 'chars div 4');
  CheckEqual(Int64(0), Int64(EstimateMessageTokens([])), 'empty zero');
  { K3.3 单源等价：compact 转发与 provider.sampling 实现一致 }
  CheckEqual(Int64(code888.provider.sampling.EstimateMessageTokens(Ms)),
    Int64(EstimateMessageTokens(Ms)), 'forward equals single source');
end;

procedure TestDefaultKnobs;
var
  K: TCompactKnobs;
begin
  K := DefaultCompactKnobs;
  CheckEqual(Int64(5), Int64(K.TailTurns), 'tail 5');
  CheckEqual(Int64(10), Int64(K.PreserveRecent), 'preserve 10');
  CheckTrue(K.PruneToolResults, 'prune on');
  CheckEqual(Int64(0), Int64(K.TokenBudget), 'budget off');
  CheckTrue(K.AutoCompact, 'auto on');
end;

{ ── 脚本 provider ───────────────────────────────────────────────────────── }

type
  TJCompactProvider = class(TInterfacedObject, TLLMProvider)
  private
    FMu: INativeMutex;
  public
    CallCount: Integer;
    SummaryText: string;
    MainText: string;
    FailFirstOverflow: Boolean;
    FailedOnce: Boolean;
    GateSummary: Boolean;
    Entered: IEvent;
    ReleaseEv: IEvent;
    SummaryInput: TMessageArray;
    SawReplay: Boolean;
    ReplayNeedle: string;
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

function JText(const AText: string): TStreamDeltaArray;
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

constructor TJCompactProvider.Create;
begin
  inherited Create;
  FMu := Mutex;
  SummaryText := 'the-summary';
  MainText := 'main-final';
  Entered := Event(True);
  ReleaseEv := Event(True);
end;

procedure TJCompactProvider.SetAPIKey(const Key: string);
begin
end;

function TJCompactProvider.APIKey: string;
begin
  Result := '';
end;

procedure TJCompactProvider.SetKeyEnvName(const AName: string);
begin
end;

function TJCompactProvider.RefreshAPIKey: Boolean;
begin
  Result := False;
end;

procedure TJCompactProvider.SetBaseURL(const URL: string);
begin
end;

function TJCompactProvider.ChatCompletion(const Messages: array of TMessage;
  const Tools: array of TToolSpec): ILLMCompletion;
var
  D: TStreamDeltaArray;
  I: Integer;
begin
  FMu.Acquire;
  try
    Inc(CallCount);
  finally
    FMu.Release;
  end;
  if FailFirstOverflow and (not FailedOnce) then
  begin
    FailedOnce := True;
    raise ELLMError.CreateExRetry(lecContextOverflow, 'context overflow', -1);
  end;
  if (Length(Messages) > 0) and (Messages[0].Role = mrSystem) then
  begin
    { 摘要调用：记录输入供剪枝断言 }
    SetLength(SummaryInput, Length(Messages));
    for I := 0 to High(Messages) do
      SummaryInput[I] := Messages[I];
    if GateSummary then
    begin
      Entered.SetEvent;
      ReleaseEv.Wait;
    end;
    D := JText(SummaryText);
  end
  else
  begin
    if (ReplayNeedle <> '') and (Length(Messages) > 0) then
    begin
      for I := 0 to High(Messages) do
        if (Length(Messages[I].Parts) > 0) and
          (Messages[I].Parts[0].Kind = pkText) and
          (Pos(ReplayNeedle, Messages[I].Parts[0].Text) > 0) then
          SawReplay := True;
    end;
    D := JText(MainText);
  end;
  Result := TBufferedCompletion.Create(D);
end;

function TJCompactProvider.GetModels: specialize TArray<TLLMModel>;
begin
  Result := nil;
end;

function SummaryInputHas(const Prov: TJCompactProvider;
  const ANeedle: string): Boolean;
var
  I, J: Integer;
begin
  Result := False;
  for I := 0 to High(Prov.SummaryInput) do
    for J := 0 to High(Prov.SummaryInput[I].Parts) do
    begin
      if (Prov.SummaryInput[I].Parts[J].Kind = pkText) and
        (Pos(ANeedle, Prov.SummaryInput[I].Parts[J].Text) > 0) then
        Exit(True);
      if (Prov.SummaryInput[I].Parts[J].Kind = pkToolResult) and
        ((Pos(ANeedle, Prov.SummaryInput[I].Parts[J].ToolResult.Text) > 0) or
        (Pos(ANeedle, Prov.SummaryInput[I].Parts[J].ToolResult.Error) > 0)) then
        Exit(True);
    end;
end;

{ ── hook 探针 ───────────────────────────────────────────────────────────── }

var
  PostFired: Integer;
  PostPayload: string;

procedure PostCb(const ACtx: THookContext);
begin
  Inc(PostFired);
  PostPayload := string(ACtx.Event.Payload);
end;

function GateBlk(const ACtx: THookContext): THookDecision;
begin
  Result := hdBlock;
end;

{ ── 装配 ────────────────────────────────────────────────────────────────── }

procedure SetupCompactTurn(Rt: TRuntime; Prov: TJCompactProvider);
var
  PermCtx: TPermissionContext;
  ToolCtx: TToolContext;
begin
  ClearTools;
  CheckTrue(RegisterPhase3Tools, 'register phase3');
  Rt.SetTools(ListToolSpecs);
  PermCtx := DefaultPermissionContext;
  PermCtx.LogicalRoot := '/tmp';
  PermCtx.Trusted := True;
  Rt.Assembly.SetPermissionContext(PermCtx);
  ToolCtx := Default(TToolContext);
  ToolCtx.LogicalRoot := '/tmp';
  Rt.Assembly.SetToolContext(ToolCtx);
  Rt.SetProvider(Prov);
  Rt.Assembly.SetProviderRetryPolicy(0, 0, 0);
end;

function FatText(const ACh: Char; ACount: Integer): string;
var
  I: Integer;
begin
  SetLength(Result, ACount);
  for I := 1 to ACount do
    Result[I] := ACh;
end;

procedure FattenSession(ASess: TSession; APairs: Integer);
var
  I: Integer;
begin
  for I := 1 to APairs do
  begin
    ASess.RecordMessage(MakeTextMessage(ASess.NextId('msg'), mrUser,
      'fat-u' + IntToStr(I) + FatText('x', 400)), 'test');
    ASess.RecordMessage(MakeTextMessage(ASess.NextId('msg'), mrAssistant,
      'fat-a' + IntToStr(I) + FatText('y', 400)), 'test');
  end;
end;

function HasDecisionPayload(ASess: TSession; const AReason: string): Boolean;
var
  I: Integer;
  P: string;
begin
  Result := False;
  for I := 0 to ASess.EventCount - 1 do
    if ASess.GetEvent(I).Kind = EK_META_COMPACTED then
    begin
      P := string(ASess.GetEvent(I).Payload);
      if (Pos('"reason":"' + AReason + '"', P) > 0) and
        (Pos('"tail_turns":', P) > 0) and
        (Pos('"est_tokens":', P) > 0) and
        (Pos('"kept":', P) > 0) then
        Exit(True);
    end;
end;

function CountMetaCompacted(ASess: TSession): Integer;
var
  I: Integer;
begin
  Result := 0;
  for I := 0 to ASess.EventCount - 1 do
    if ASess.GetEvent(I).Kind = EK_META_COMPACTED then
      Inc(Result);
end;

{ veto 落 fail 决策（fail-closed 可观测；ok=false 且无摘要落盘） }
function HasVetoDecision(ASess: TSession): Boolean;
var
  I: Integer;
  P: string;
begin
  Result := False;
  for I := 0 to ASess.EventCount - 1 do
    if ASess.GetEvent(I).Kind = EK_META_COMPACTED then
    begin
      P := string(ASess.GetEvent(I).Payload);
      if (Pos('"reason":"auto"', P) > 0) and
        (Pos('"ok":false', P) > 0) then
        Exit(True);
    end;
end;

{ ── 自动触发 ────────────────────────────────────────────────────────────── }

procedure TestAutoFires;
var
  Sess: TSession;
  Rt: TRuntime;
  Prov: TJCompactProvider;
begin
  Sess := TSession.Create('compact-auto');
  Rt := TRuntime.Create;
  try
    Prov := TJCompactProvider.Create;
    Prov.ReplayNeedle := 'the-summary';
    SetupCompactTurn(Rt, Prov);
    Rt.BindSession(Sess, False);
    FattenSession(Sess, 3);
    Rt.Assembly.SetCompactionKnobs(1, 0, True);
    Rt.Assembly.SetCompactionTokenBudget(100);
    Rt.RunTurnText('go');
    CheckEqual(Int64(2), Int64(Prov.CallCount), 'summary + infer');
    CheckTrue(HasDecisionPayload(Sess, 'auto'), 'D34 auto decision');
    CheckTrue(Prov.SawReplay, 'summary replayed to infer');
    CheckTrue(Pos('main-final', Sess.GetMessage(
      Sess.MessageCount - 1).Parts[0].Text) > 0, 'final');
  finally
    Rt.Free;
    Sess.Free;
    ClearTools;
  end;
end;

procedure TestAutoOff;
var
  Sess: TSession;
  Rt: TRuntime;
  Prov: TJCompactProvider;
begin
  Sess := TSession.Create('compact-off');
  Rt := TRuntime.Create;
  try
    Prov := TJCompactProvider.Create;
    SetupCompactTurn(Rt, Prov);
    Rt.BindSession(Sess, False);
    FattenSession(Sess, 3);
    { 默认预算 0=关：零行为变化 }
    Rt.RunTurnText('go');
    CheckEqual(Int64(1), Int64(Prov.CallCount), 'single infer');
    CheckEqual(Int64(0), Int64(CountMetaCompacted(Sess)), 'no compaction');
  finally
    Rt.Free;
    Sess.Free;
    ClearTools;
  end;
end;

procedure TestAutoVeto;
var
  Sess: TSession;
  Rt: TRuntime;
  Prov: TJCompactProvider;
  H: THookRegistry;
begin
  Sess := TSession.Create('compact-veto');
  Rt := TRuntime.Create;
  H := THookRegistry.Create;
  try
    Prov := TJCompactProvider.Create;
    SetupCompactTurn(Rt, Prov);
    Rt.Assembly.SetHookRegistry(H);
    H.RegisterGateHook(htPreCompact, @GateBlk, gkObserve, '', '');
    Rt.BindSession(Sess, False);
    FattenSession(Sess, 3);
    Rt.Assembly.SetCompactionKnobs(1, 0, True);
    Rt.Assembly.SetCompactionTokenBudget(100);
    Rt.RunTurnText('go');
    CheckEqual(Int64(1), Int64(Prov.CallCount), 'skipped summary');
    CheckEqual(Int64(1), Int64(CountMetaCompacted(Sess)), 'veto: fail decision');
    CheckTrue(HasVetoDecision(Sess), 'veto decision ok=false');
    CheckFalse(Length(Prov.SummaryInput) > 0, 'no summary input');
    CheckTrue(Pos('main-final', Sess.GetMessage(
      Sess.MessageCount - 1).Parts[0].Text) > 0, 'turn continues');
  finally
    Rt.Free;
    H.Free;
    Sess.Free;
    ClearTools;
  end;
end;

procedure TestPostHook;
var
  Sess: TSession;
  Rt: TRuntime;
  Prov: TJCompactProvider;
  H: THookRegistry;
begin
  Sess := TSession.Create('compact-post');
  Rt := TRuntime.Create;
  H := THookRegistry.Create;
  try
    PostFired := 0;
    PostPayload := '';
    Prov := TJCompactProvider.Create;
    SetupCompactTurn(Rt, Prov);
    Rt.Assembly.SetHookRegistry(H);
    H.RegisterHook(htPostCompact, @PostCb, 'test');
    Rt.BindSession(Sess, False);
    FattenSession(Sess, 3);
    Rt.Assembly.SetCompactionKnobs(1, 0, True);
    Rt.Assembly.SetCompactionTokenBudget(100);
    Rt.RunTurnText('go');
    CheckEqual(Int64(1), Int64(PostFired), 'post fired');
    CheckTrue(Pos('"reason":"auto"', PostPayload) > 0, 'post payload');
  finally
    Rt.Free;
    H.Free;
    Sess.Free;
    ClearTools;
  end;
end;

{ ── 溢出路径 ────────────────────────────────────────────────────────────── }

procedure TestOverflowKnobs;
var
  Sess: TSession;
  Rt: TRuntime;
  Prov: TJCompactProvider;
begin
  Sess := TSession.Create('compact-overflow');
  Rt := TRuntime.Create;
  try
    Prov := TJCompactProvider.Create;
    Prov.FailFirstOverflow := True;
    SetupCompactTurn(Rt, Prov);
    Rt.BindSession(Sess, False);
    Rt.RunTurnText('ping');
    CheckEqual(Int64(3), Int64(Prov.CallCount), 'overflow+summary+retry');
    CheckTrue(HasDecisionPayload(Sess, 'overflow'), 'D34 overflow decision');
  finally
    Rt.Free;
    Sess.Free;
    ClearTools;
  end;
end;

procedure TestCompactionProviderSplit;
var
  Sess: TSession;
  Rt: TRuntime;
  Main, Cheap: TJCompactProvider;
begin
  Sess := TSession.Create('compact-split');
  Rt := TRuntime.Create;
  try
    Main := TJCompactProvider.Create;
    Cheap := TJCompactProvider.Create;
    Cheap.SummaryText := 'cheap-summary';
    Main.FailFirstOverflow := True;
    SetupCompactTurn(Rt, Main);
    Rt.Assembly.SetCompactionProvider(Cheap);
    Rt.BindSession(Sess, False);
    Rt.RunTurnText('ping');
    CheckEqual(Int64(1), Int64(Cheap.CallCount), 'cheap summarized');
    CheckEqual(Int64(2), Int64(Main.CallCount), 'main overflow+retry');
    CheckTrue(Pos('cheap-summary', Sess.GetMessage(1).Parts[0].Text) > 0,
      'cheap summary recorded');
  finally
    Rt.Free;
    Sess.Free;
    ClearTools;
  end;
end;

{ ── 剪枝 ────────────────────────────────────────────────────────────────── }

procedure BuildPruneSession(ASess: TSession);
var
  M: TMessage;
begin
  ASess.RecordMessage(MakeTextMessage(ASess.NextId('msg'), mrUser,
    'work-head' + FatText('x', 400)), 'test');
  ASess.RecordMessage(MakeTextMessage(ASess.NextId('msg'), mrAssistant,
    'ack' + FatText('y', 400)), 'test');
  M := MakeTextMessage(ASess.NextId('msg'), mrTool, '');
  M.Parts[0] := MakeToolResultPart(
    MakeToolResultOkText('cx', 'TOOLBODY-SECRET-' + FatText('z', 400)));
  ASess.RecordMessage(M, 'test');
  ASess.RecordMessage(MakeTextMessage(ASess.NextId('msg'), mrUser,
    'more'), 'test');
  ASess.RecordMessage(MakeTextMessage(ASess.NextId('msg'), mrAssistant,
    'ok'), 'test');
end;

procedure TestPrune;
var
  Sess: TSession;
  Rt: TRuntime;
  Prov: TJCompactProvider;
begin
  Sess := TSession.Create('compact-prune');
  Rt := TRuntime.Create;
  try
    Prov := TJCompactProvider.Create;
    SetupCompactTurn(Rt, Prov);
    Rt.BindSession(Sess, False);
    BuildPruneSession(Sess);
    Rt.Assembly.SetCompactionKnobs(1, 0, True);
    Rt.Assembly.SetCompactionTokenBudget(100);
    Rt.RunTurnText('go');
    CheckTrue(HasDecisionPayload(Sess, 'auto'), 'compacted');
    CheckFalse(SummaryInputHas(Prov, 'TOOLBODY-SECRET'), 'pruned');
    CheckTrue(SummaryInputHas(Prov, 'work-head'), 'head kept');
  finally
    Rt.Free;
    Sess.Free;
    ClearTools;
  end;
end;

procedure TestNoPrune;
var
  Sess: TSession;
  Rt: TRuntime;
  Prov: TJCompactProvider;
begin
  Sess := TSession.Create('compact-noprune');
  Rt := TRuntime.Create;
  try
    Prov := TJCompactProvider.Create;
    SetupCompactTurn(Rt, Prov);
    Rt.BindSession(Sess, False);
    BuildPruneSession(Sess);
    Rt.Assembly.SetCompactionKnobs(1, 0, False);
    Rt.Assembly.SetCompactionTokenBudget(100);
    Rt.RunTurnText('go');
    CheckTrue(HasDecisionPayload(Sess, 'auto'), 'compacted');
    CheckTrue(SummaryInputHas(Prov, 'TOOLBODY-SECRET'), 'kept');
  finally
    Rt.Free;
    Sess.Free;
    ClearTools;
  end;
end;

{ ── 取消 ────────────────────────────────────────────────────────────────── }

type
  PCompactCancelTask = ^TCompactCancelTask;
  TCompactCancelTask = record
    Rt: TRuntime;
    Done: IEvent;
  end;

procedure CompactCancelTurnProc(AData: Pointer);
begin
  try
    PCompactCancelTask(AData)^.Rt.RunTurnText('ping');
  finally
    PCompactCancelTask(AData)^.Done.SetEvent;
  end;
end;

procedure TestCancelMidSummary;
var
  Sess: TSession;
  Rt: TRuntime;
  Prov: TJCompactProvider;
  Task: TCompactCancelTask;
  Pool: IThreadPool;
  I: Integer;
  FoundSummary: Boolean;
begin
  Sess := TSession.Create('compact-cancel');
  Rt := TRuntime.Create;
  try
    Prov := TJCompactProvider.Create;
    Prov.FailFirstOverflow := True;
    Prov.GateSummary := True;
    SetupCompactTurn(Rt, Prov);
    Rt.BindSession(Sess, False);
    Task.Rt := Rt;
    Task.Done := Event(True);
    Pool := ThreadPool(1);
    Pool.SubmitDirect(@Task, @CompactCancelTurnProc);
    CheckTrue(Prov.Entered.WaitTimeout(5000000000), 'summary entered');
    Rt.RequestCancel;
    Prov.ReleaseEv.SetEvent;
    CheckTrue(Task.Done.WaitTimeout(10000000000), 'turn ended');
    Pool.Shutdown;
    FoundSummary := False;
    for I := 0 to Sess.MessageCount - 1 do
      if (Sess.GetMessage(I).Role = mrSystem) and
        (Length(Sess.GetMessage(I).Parts) > 0) and
        (Pos('the-summary', Sess.GetMessage(I).Parts[0].Text) > 0) then
        FoundSummary := True;
    CheckFalse(FoundSummary, 'no summary recorded');
  finally
    Rt.Free;
    Sess.Free;
    ClearTools;
  end;
end;

begin
  T := TTestSuite.Create('compact');
  T.Test('plan tail turns', @TestPlanTail);
  T.Test('plan preserve recent', @TestPlanPreserve);
  T.Test('plan sparse turns', @TestPlanSparse);
  T.Test('plan no user', @TestPlanNoUser);
  T.Test('plan tail zero', @TestPlanTailZero);
  T.Test('estimate tokens', @TestEstimate);
  T.Test('default knobs', @TestDefaultKnobs);
  T.Test('auto fires', @TestAutoFires);
  T.Test('auto off default', @TestAutoOff);
  T.Test('auto veto', @TestAutoVeto);
  T.Test('post hook', @TestPostHook);
  T.Test('overflow knobs', @TestOverflowKnobs);
  T.Test('provider split', @TestCompactionProviderSplit);
  T.Test('prune', @TestPrune);
  T.Test('no prune', @TestNoPrune);
  T.Test('cancel mid summary', @TestCancelMidSummary);
  if not T.Run then
    Halt(1);
end.
