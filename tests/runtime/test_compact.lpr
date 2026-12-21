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
  code888.runtime.budget,
  code888.runtime.compact,
  code888.runtime.env,
  code888.runtime.request,
  code888.runtime.retry,
  code888.runtime.state,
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

procedure TestThresholdAndChecklist;
var
  Ms: array of TMessage;
  M: TMessage;
  Call: TToolCall;
  S: string;
begin
  CheckEqual(Int64(80000), CompactionThresholdTokens(100000, 80),
    'context x percent');
  CheckEqual(Int64(0), CompactionThresholdTokens(0, 80), 'zero context off');
  CheckEqual(Int64(0), CompactionThresholdTokens(1000, 0), 'zero percent off');
  CheckEqual(Int64(0), CompactionThresholdTokens(1000, 101), 'over 100 off');
  CheckEqual('pre_hook', CompactFailStageName(cfsPreHook), 'stage pre_hook');
  CheckEqual('summary', CompactFailStageName(cfsSummary), 'stage summary');
  CheckEqual('none', CompactFailStageName(cfsNone), 'stage none');

  SetLength(Ms, 2);
  Ms[0] := MakeTextMessage('u1', mrUser, 'please /plan then');
  Call := MakeToolCall('c1', 'Write', '{}', tsPending);
  M := MakeTextMessage('a1', mrAssistant, '');
  SetLength(M.Parts, 1);
  M.Parts[0] := MakeToolUsePart(Call);
  Ms[1] := M;
  S := CompactChecklistText(Ms, 'root rules');
  CheckTrue(Pos('root_instructions=retained', S) > 0, 'checklist root');
  CheckTrue(Pos('plan=present', S) > 0, 'checklist plan');
  CheckTrue(Pos('git_status=recheck', S) > 0, 'checklist git');
  CheckTrue(Pos('recent_files=re-read', S) > 0, 'checklist files');
  S := CompactChecklistText(Ms, '');
  CheckTrue(Pos('root_instructions=none', S) > 0, 'checklist root none');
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
    SummaryTruncated: Boolean;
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
    function IsSummaryInput(const Messages: array of TMessage): Boolean;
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

function TJCompactProvider.IsSummaryInput(const Messages: array of TMessage):
  Boolean;
var
  I, J: Integer;
  LText: string;
begin
  Result := False;
  if Length(Messages) = 0 then
    Exit;
  { T-21 后普通 infer 也带前置系统消息。R116 起**摘要指令在末尾**（头部版会让
    模型顺着末尾的用户消息作答，实测产出 "I'll keep X noted. What would you
    like to do with it?" 这种口语应答，压缩照常报成功但事实全丢）。

    所以这里不再看下标，而是在**任意一条 system 消息**里找压缩提示词的开头。
    这样测试对「指令放头/放尾」都成立，只校验「这次调用确实是摘要调用」。 }
  for I := 0 to High(Messages) do
  begin
    { R117：摘要指令现在是 **user 角色**（当 system 会被 core 编码器提到开头，
      模型于是续写对话而非产出摘要）。所以两种角色都要认。 }
    if (Messages[I].Role <> mrSystem) and (Messages[I].Role <> mrUser) then
      Continue;
    LText := '';
    for J := 0 to High(Messages[I].Parts) do
      if Messages[I].Parts[J].Kind = pkText then
        LText := LText + Messages[I].Parts[J].Text;
    { R117：提示词已改为以 "You are not continuing the conversation." 开头
      （原句会让模型把摘要当成普通对话续写）。两种开头都认，测试只关心
      「这次调用是不是摘要调用」。 }
    if (Pos('Summarize the conversation', LText) = 1) or
       (Pos('You are not continuing the conversation', LText) = 1) then
      Exit(True);
  end;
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
  if IsSummaryInput(Messages) then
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
    if SummaryTruncated and (Length(D) > 0) then
    begin
      D[High(D)].FinishReason := frLength;
      D[High(D)].Done := True;
    end;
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
  BudgetFired: Integer;
  BudgetPayload: string;

procedure PostCb(const ACtx: THookContext);
begin
  Inc(PostFired);
  PostPayload := string(ACtx.Event.Payload);
end;

procedure BudgetCb(const ACtx: THookContext);
begin
  Inc(BudgetFired);
  BudgetPayload := string(ACtx.Event.Payload);
end;

{ R832/R833：hook kind 捕获（pre/post compact 生产路径首覆盖）。
  按 hook 类型分列捕获：两处 wiring 常量同时互调换位时两列读到对方
  kind，等值断言即红（单一共享日志会漏检这种同时互换）。 }
var
  GPreKind: string;
  GPostKind: string;

procedure ClearKindLog;
begin
  GPreKind := '';
  GPostKind := '';
end;

procedure PreKindCb(const ACtx: THookContext);
begin
  GPreKind := ACtx.Event.Kind;
end;

procedure PostKindCb(const ACtx: THookContext);
begin
  GPostKind := ACtx.Event.Kind;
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

function CountKind(ASess: TSession; const AKind: string): Integer;
var
  I: Integer;
begin
  Result := 0;
  for I := 0 to ASess.EventCount - 1 do
    if ASess.GetEvent(I).Kind = AKind then
      Inc(Result);
end;

function PayloadOfKind(ASess: TSession; const AKind: string): string;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to ASess.EventCount - 1 do
    if ASess.GetEvent(I).Kind = AKind then
      Result := string(ASess.GetEvent(I).Payload);
end;

function EventIndex(ASess: TSession; const AKind: string): Integer;
var
  I: Integer;
begin
  Result := -1;
  for I := 0 to ASess.EventCount - 1 do
    if ASess.GetEvent(I).Kind = AKind then
      Exit(I);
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
    CheckEqual(1, CountKind(Sess, EK_COMPACTION_START), 'transaction start');
    CheckEqual(1, CountKind(Sess, EK_COMPACTION_SUMMARY), 'transaction summary');
    CheckEqual(1, CountKind(Sess, EK_COMPACTION_END), 'transaction end');
    CheckTrue(EventIndex(Sess, EK_COMPACTION_START) <
      EventIndex(Sess, EK_COMPACTION_SUMMARY), 'start before summary');
    CheckTrue(EventIndex(Sess, EK_COMPACTION_SUMMARY) <
      EventIndex(Sess, EK_META_COMPACTED), 'summary before decision');
    CheckTrue(EventIndex(Sess, EK_META_COMPACTED) <
      EventIndex(Sess, EK_COMPACTION_END), 'decision before end');
    CheckTrue(Pos('"ok":true', PayloadOfKind(Sess, EK_COMPACTION_END)) > 0,
      'end ok=true');
    CheckTrue(Pos('compaction checklist:', PayloadOfKind(Sess,
      EK_COMPACTION_END)) > 0, 'end checklist');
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
    CheckEqual(1, CountKind(Sess, EK_COMPACTION_START), 'veto start');
    CheckEqual(0, CountKind(Sess, EK_COMPACTION_SUMMARY), 'veto no summary event');
    CheckEqual(1, CountKind(Sess, EK_COMPACTION_END), 'veto end');
    CheckTrue(Pos('"stage":"pre_hook"', PayloadOfKind(Sess,
      EK_COMPACTION_END)) > 0, 'veto end stage');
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

{ R826：CompactFinishWithText 直驱桩（唯一 provider 回话：摘要带 usage，
  供预算命中腿发货）。 }
type
  TStubFinishRequestHost = class(TInterfacedObject, IRequestHost)
  private
    FSess: TSession;
    FRetry: TRuntimeRetry;
    FState: TRuntimeState;
  public
    ContentFilter: Boolean;
    Truncated: Boolean;
    constructor Create(ASess: TSession; ARetry: TRuntimeRetry;
      AState: TRuntimeState);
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

constructor TStubFinishRequestHost.Create(ASess: TSession;
  ARetry: TRuntimeRetry; AState: TRuntimeState);
begin
  inherited Create;
  FSess := ASess;
  FRetry := ARetry;
  FState := AState;
end;

function TStubFinishRequestHost.Session: TSession;
begin
  Result := FSess;
end;

function TStubFinishRequestHost.RetryMgr: TRuntimeRetry;
begin
  Result := FRetry;
end;

function TStubFinishRequestHost.StateMgr: TRuntimeState;
begin
  Result := FState;
end;

function TStubFinishRequestHost.ChatComplete(const AMessages: array of TMessage;
  const ATools: array of TToolSpec): ILLMCompletion;
var
  D: TStreamDeltaArray;
begin
  D := JText('the-summary');
  if Length(D) > 0 then
  begin
    if ContentFilter then
    begin
      D[High(D)].FinishReason := frContentFilter;
      D[High(D)].Done := True;
    end
    else if Truncated then
    begin
      D[High(D)].FinishReason := frLength;
      D[High(D)].Done := True;
    end
    else
    begin
      { 摘要带 usage：加权 10*4+1=41 > 限 10 → 收尾 Deduct 命中发货 }
      D[High(D)].HasUsage := True;
      D[High(D)].Usage.InputTokens := 1;
      D[High(D)].Usage.OutputTokens := 10;
    end;
  end;
  Result := TBufferedCompletion.Create(D);
end;

procedure TStubFinishRequestHost.ObserveDelta(const ADelta: TStreamDelta);
begin
end;

procedure TStubFinishRequestHost.NotifyRestart;
begin
end;

function TStubFinishRequestHost.CompactionBudget: Integer;
begin
  Result := 0;
end;

procedure TStubFinishRequestHost.DecCompactionBudget;
begin
end;

function TStubFinishRequestHost.CompactionSucceed: Boolean;
begin
  Result := True;
end;

function TStubFinishRequestHost.CompactionAutoDue(
  const AMsgs: array of TMessage): Boolean;
begin
  Result := False;
end;

function TStubFinishRequestHost.CompactionSucceedAuto: Boolean;
begin
  Result := True;
end;

procedure TStubFinishRequestHost.SetFailed;
begin
end;

{ R826：收尾（FinishWithText → CompactFinishWithText）预算耗尽腿单源真路：
  摘要 usage 命中预算 → htBudgetExhausted 载荷等值叶常量。 }
procedure TestFinishTextBudgetHookSingleSource;
var
  Sess: TSession;
  Budget: TRuntimeBudget;
  Env: TRuntimeEnv;
  State: TRuntimeState;
  Retry: TRuntimeRetry;
  Reg: THookRegistry;
  Host: IRequestHost;
  D: TCompactDeps;
begin
  Sess := TSession.Create('compact-finish-budget');
  Budget := TRuntimeBudget.Create;
  Env := TRuntimeEnv.Create;
  State := TRuntimeState.Create;
  Retry := TRuntimeRetry.Create;
  Reg := THookRegistry.Create;
  try
    Sess.InitBudget(10, 100);
    Budget.BindSession(Sess);
    Env.BindSession(Sess);
    State.BindSession(Sess);
    Env.SetHookRegistry(Reg);
    BudgetFired := 0;
    BudgetPayload := '';
    Reg.RegisterHook(htBudgetExhausted, @BudgetCb, 'r826');
    Host := TStubFinishRequestHost.Create(Sess, Retry, State);
    D := Default(TCompactDeps);
    D.Session := Sess;
    D.Budget := Budget;
    D.State := State;
    D.Retry := Retry;
    D.Env := Env;
    D.Request := TRequestRunner.Create(Host);
    try
      CheckTrue(CompactFinishWithText(D, 'max_steps'), 'finish ok');
    finally
      D.Request.Free;
    end;
    CheckEqual(Int64(1), Int64(BudgetFired), 'finish fires once');
    CheckEqual(HookPayloadBudgetExhausted(kBudgetExhaustedReason),
      BudgetPayload, 'finish payload single-source');
  finally
    Reg.Free;
    Retry.Free;
    State.Free;
    Env.Free;
    Budget.Free;
    Sess.Free;
  end;
end;

{ R832/R833：pre/post_compact 两 kind 的生产真路（此前全仓零覆盖）——
  真实自动压缩路径按 hook 类型分列捕获，各自断言 kind 等值叶常量
  （常量全文钉在 test_phase1；分型捕获拦两常量同时互调换位）。 }
{ R927：收尾摘要被内容过滤 → 失败终态，不记录被过滤残文。 }
procedure TestR927FinishTextContentFilter;
var
  Sess: TSession;
  Budget: TRuntimeBudget;
  Env: TRuntimeEnv;
  State: TRuntimeState;
  Retry: TRuntimeRetry;
  Host: TStubFinishRequestHost;
  D: TCompactDeps;
  I, AssistantMsgs: Integer;
begin
  Sess := TSession.Create('r927-compact-filter');
  Budget := TRuntimeBudget.Create;
  Env := TRuntimeEnv.Create;
  State := TRuntimeState.Create;
  Retry := TRuntimeRetry.Create;
  try
    Sess.InitBudget(10, 100);
    Budget.BindSession(Sess);
    Env.BindSession(Sess);
    State.BindSession(Sess);
    Host := TStubFinishRequestHost.Create(Sess, Retry, State);
    try
      Host.ContentFilter := True;
      D := Default(TCompactDeps);
      D.Session := Sess;
      D.Budget := Budget;
      D.State := State;
      D.Retry := Retry;
      D.Env := Env;
      D.Request := TRequestRunner.Create(Host);
      try
        CheckFalse(CompactFinishWithText(D, 'max_steps'),
          'filtered summary fails');
      finally
        D.Request.Free;
      end;
      CheckEqual('Failed', State.StateStr, 'state Failed');
      AssistantMsgs := 0;
      for I := 0 to Sess.MessageCount - 1 do
        if Sess.GetMessage(I).Role = mrAssistant then
          Inc(AssistantMsgs);
      CheckEqual(0, AssistantMsgs, 'filtered assistant not recorded');
    finally
      Host := nil;
    end;
  finally
    Retry.Free;
    State.Free;
    Env.Free;
    Budget.Free;
    Sess.Free;
  end;
end;

{ R929：长度截断的收尾摘要不可用——不记录半截 assistant。 }
procedure TestR929FinishTextTruncated;
var
  Sess: TSession;
  Budget: TRuntimeBudget;
  Env: TRuntimeEnv;
  State: TRuntimeState;
  Retry: TRuntimeRetry;
  Host: TStubFinishRequestHost;
  D: TCompactDeps;
  I, AssistantMsgs: Integer;
begin
  Sess := TSession.Create('r929-compact-length');
  Budget := TRuntimeBudget.Create;
  Env := TRuntimeEnv.Create;
  State := TRuntimeState.Create;
  Retry := TRuntimeRetry.Create;
  try
    Sess.InitBudget(10, 100);
    Budget.BindSession(Sess);
    Env.BindSession(Sess);
    State.BindSession(Sess);
    Host := TStubFinishRequestHost.Create(Sess, Retry, State);
    try
      Host.Truncated := True;
      D := Default(TCompactDeps);
      D.Session := Sess;
      D.Budget := Budget;
      D.State := State;
      D.Retry := Retry;
      D.Env := Env;
      D.Request := TRequestRunner.Create(Host);
      try
        CheckFalse(CompactFinishWithText(D, 'max_steps'),
          'truncated summary fails');
      finally
        D.Request.Free;
      end;
      CheckEqual('Failed', State.StateStr, 'state Failed');
      AssistantMsgs := 0;
      for I := 0 to Sess.MessageCount - 1 do
        if Sess.GetMessage(I).Role = mrAssistant then
          Inc(AssistantMsgs);
      CheckEqual(0, AssistantMsgs, 'truncated assistant not recorded');
    finally
      Host := nil;
    end;
  finally
    Retry.Free;
    State.Free;
    Env.Free;
    Budget.Free;
    Sess.Free;
  end;
end;

{ R929：长度截断的摘要调用不可用——Summary 必须为空，不把半截摘要交回
  压缩路径写回上下文。 }
procedure TestR929TruncatedSummaryUnusable;
var
  Sess: TSession;
  Prov: TJCompactProvider;
  Host: TStubFinishRequestHost;
  State: TRuntimeState;
  Retry: TRuntimeRetry;
  Request: TRequestRunner;
  Summary: string;
  Msgs: array[0..1] of TMessage;
begin
  Sess := TSession.Create('r929-summary-length');
  Prov := TJCompactProvider.Create;
  State := TRuntimeState.Create;
  Retry := TRuntimeRetry.Create;
  try
    Prov.SummaryTruncated := True;
    Host := TStubFinishRequestHost.Create(Sess, Retry, State);
    try
      Request := TRequestRunner.Create(Host);
      try
        Msgs[0] := MakeTextMessage('sys', mrSystem,
          'Summarize the conversation so far');
        Msgs[1] := MkUser('u1', 'hello');
        Summary := 'sentinel';
        CheckFalse(CompactSummarizeOpts(Prov, Request, Sess, Msgs,
          DefaultCompletionOptions, Summary), 'truncated summary unusable');
        CheckEqual('', Summary, 'no partial summary text');
      finally
        Request.Free;
      end;
    finally
      Host := nil;
    end;
  finally
    Retry.Free;
    State.Free;
    Prov := nil;
    Sess.Free;
  end;
end;

procedure TestCompactHookKindTextSingleSource;
var
  Sess: TSession;
  Rt: TRuntime;
  Prov: TJCompactProvider;
  H: THookRegistry;
begin
  Sess := TSession.Create('compact-kinds');
  Rt := TRuntime.Create;
  H := THookRegistry.Create;
  try
    Prov := TJCompactProvider.Create;
    SetupCompactTurn(Rt, Prov);
    Rt.Assembly.SetHookRegistry(H);
    H.RegisterHook(htPreCompact, @PreKindCb, 'r832-pre');
    H.RegisterHook(htPostCompact, @PostKindCb, 'r832-post');
    Rt.BindSession(Sess, False);
    FattenSession(Sess, 3);
    Rt.Assembly.SetCompactionKnobs(1, 0, True);
    Rt.Assembly.SetCompactionTokenBudget(100);
    ClearKindLog;
    Rt.RunTurnText('go');
    CheckEqual(kHookKindPreCompact, GPreKind, 'pre_compact leg kind');
    CheckEqual(kHookKindPostCompact, GPostKind, 'post_compact leg kind');
  finally
    Rt.Free;
    H.Free;
    Sess.Free;
    ClearTools;
  end;
end;

{ R188：压缩摘要必须逐字保留 KEY=VALUE 事实（含工具输出），跳过密钥样式。 }
procedure TestAugmentCompactionSummary;
var
  Msgs: array of TMessage;
  M: TMessage;
  S: string;
  I: Integer;
begin
  SetLength(Msgs, 3);
  M := Default(TMessage);
  M.Role := mrUser;
  SetLength(M.Parts, 1);
  M.Parts[0].Kind := pkText;
  M.Parts[0].Text := 'FACT_01=VALUE01 FACT_02=VALUE02';
  Msgs[0] := M;
  M := Default(TMessage);
  M.Role := mrAssistant;
  SetLength(M.Parts, 1);
  M.Parts[0].Kind := pkToolUse;
  Msgs[1] := M;
  M := Default(TMessage);
  M.Role := mrTool;
  SetLength(M.Parts, 1);
  M.Parts[0].Kind := pkToolResult;
  M.Parts[0].ToolResult.Text :=
    'FACT_03=VALUE03 API_TOKEN=sk-secret PRIVATE_KEY=hidden';
  Msgs[2] := M;

  S := AugmentCompactionSummary(Msgs, 'MODEL SUMMARY');
  CheckTrue(Pos('MODEL SUMMARY', S) > 0, 'keeps model summary');
  CheckTrue(Pos('FACT_01=VALUE01', S) > 0, 'user fact kept');
  CheckTrue(Pos('FACT_02=VALUE02', S) > 0, 'second user fact kept');
  CheckTrue(Pos('FACT_03=VALUE03', S) > 0, 'tool-output fact kept');
  CheckTrue(Pos('API_TOKEN', S) = 0, 'token key skipped');
  CheckTrue(Pos('PRIVATE_KEY', S) = 0, 'private key skipped');
  CheckTrue(Pos('sk-secret', S) = 0, 'secret value skipped');

  { 同 key 后值覆盖前值 }
  Msgs[0].Parts[0].Text := 'DUP=old';
  Msgs[2].Parts[0].ToolResult.Text := 'DUP=new';
  S := AugmentCompactionSummary(Msgs, 'S');
  CheckTrue(Pos('DUP=new', S) > 0, 'last value wins');
  CheckTrue(Pos('DUP=old', S) = 0, 'old value not appended');

  { 重复 key 不重复占额度：200 次 PATH 后仍能收新事实 }
  Msgs[0].Parts[0].Text := '';
  for I := 1 to 200 do
    Msgs[0].Parts[0].Text := Msgs[0].Parts[0].Text +
      'PATH=' + StringOfChar('x', 70) + ' ';
  Msgs[0].Parts[0].Text := Msgs[0].Parts[0].Text + 'NEW_FACT=value';
  Msgs[2].Parts[0].ToolResult.Text := '';
  S := AugmentCompactionSummary(Msgs, 'S');
  CheckTrue(Pos('NEW_FACT=value', S) > 0,
    'repeated key does not exhaust fact budget');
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
  T.Test('F05 threshold and checklist', @TestThresholdAndChecklist);
  T.Test('auto fires', @TestAutoFires);
  T.Test('auto off default', @TestAutoOff);
  T.Test('auto veto', @TestAutoVeto);
  T.Test('post hook', @TestPostHook);
  T.Test('overflow knobs', @TestOverflowKnobs);
  T.Test('provider split', @TestCompactionProviderSplit);
  T.Test('prune', @TestPrune);
  T.Test('no prune', @TestNoPrune);
  T.Test('cancel mid summary', @TestCancelMidSummary);
  T.Test('R826 finish-text budget-hook single-source',
    @TestFinishTextBudgetHookSingleSource);
  T.Test('R927 compact summary content filter', @TestR927FinishTextContentFilter);
  T.Test('R929 compact summary length truncation', @TestR929FinishTextTruncated);
  T.Test('R929 summarize length truncation', @TestR929TruncatedSummaryUnusable);
  T.Test('R188 verbatim facts in summary', @TestAugmentCompactionSummary);
  T.Test('R832 compact hook kinds single-source',
    @TestCompactHookKindTextSingleSource);
  if not T.Run then
    Halt(1);
end.
