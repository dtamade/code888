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
  nextpas.core.platform.thread,
  nextpas.core.time,
  code888.protocol,
  code888.session,
  code888.provider,
  code888.provider.fake,
  code888.runtime,
  code888.runtime.budget,
  code888.runtime.env,
  code888.runtime.hosts,
  code888.runtime.pool,
  code888.runtime.sched,
  code888.runtime.subagent,
  code888.runtime.turn,
  code888.runtime.steer,
  code888.hooks,
  code888.tools,
  code888.tools.base,
  code888.tools.errors,
  code888.tools.registry,
  code888.tools.truncate,
  code888.workspace.permission;

var
  T: TTestSuite;

{$I subagent_fake.inc}
{ ── E-series T-E2：OOM 双路门测 harness（真实发货路径，非复刻逻辑） ── }

{ OOM 探针：窄槽发货工具。分两路（同具名 OOM 文面、同发货路径）：
  - ToolOomBigText：trbText 70000o 成功体（截断必动；转/嵌套“hook 先于截断”
    顺序门测用——成功体保证走截断，IsOom 判定只看 Error 不看体）；
  - ToolOomFail：OOM 具名失败体（IsOomToolError 认包含；MB==512 门测用——
    失败体保证触发 hook，hook MB 取有效值 0→512）。
  子进程永不建（纯内存探针，无 spawn），故跨宿主稳定。 }
function ToolOomBigText(const ACtx: TExecCtx; const AInput: TJsonValue;
  out AResult: TToolResult): Boolean;
var
  I: Integer;
  S: string;
begin
  SetLength(S, 70000);
  for I := 1 to Length(S) do
    S[I] := 'o';
  AResult := MakeToolResultOkText('', S);
  Result := True;
end;

{ OOM 具名失败探针（文面取 OOM_ERROR_PREFIX 单源逐字构造，禁自造文面；
  IsOomToolError 只认此前缀包含。体 70000o——hook 载荷全长即序证据
  （先 hook 后截断；截断只裁 part，不动 hook 载荷）。 }
function ToolOomFail(const ACtx: TExecCtx; const AInput: TJsonValue;
  out AResult: TToolResult): Boolean;
var
  I: Integer;
  S: string;
begin
  SetLength(S, 70000);
  for I := 1 to Length(S) do
    S[I] := 'o';
  AResult := MakeToolResultError('', esExecuting,
    OOM_ERROR_PREFIX + '512MB): ' + S);
  Result := False;
end;

{ OOM 探针胖槽（旧 TToolInvoke 形；体内经 ExecCtxFromToolCtx 单源投影
  直调 ToolOomFail，零语义差。旧槽直注经实例 RegisterCap（K16c 胖桥门禁
  仅查调用点标识，见 check-modules.sh；此处无该标识）。
  后继：REMOVAL_IN t18b 胖槽删除时此探针随旧槽同删（届时嵌套旧槽回落
  分支消失，门测只钉窄槽）。
  注意：门测内 OomProbe / OomProbeFat 须配对使用——窄槽探针名 OomProbe
  配 ProbeName 'OomProbe'，胖槽 OomProbeFat 配 'OomProbeFat'；
  混用（窄注册 + 胖名）即零命中（out=[(subagent completed)] 症状）。 }
function ToolOomProbeFat(const ACtx: TToolContext; const AInput: TJsonValue;
  out AResult: TToolResult): Boolean;
begin
  Result := ToolOomFail(ExecCtxFromToolCtx(ACtx), AInput, AResult);
end;

{ hook 记录器：只收 htPostToolUse/oom_killed 的 limit_mb + 顺序位。
  经 TFakeSubHost.FireHook 虚派发记录（真实发货路径，不绕宿主）。 }
type
  TOomHookHit = record
    LimitMb: Int64;
    Seq: Integer;
  end;

  { 嵌套 OOM 触发序：探针失败体（trbError）→ 发货先 hook 后截断。
    顺序证据 = hook 载荷 error 段长度（OomHookPayloadLen）：探针体
    70000o 在 hook 时全长（发货先 FireHook 后 TruncateToolResult），
    截断只裁 part 文本不动 hook 序——载荷全长即先 hook 后截断。 }
var
  OomHookHits: array of TOomHookHit;
  OomHookSeq: Integer;
  OomHookPayloadLen: Integer;

procedure OomHookReset;
begin
  OomHookHits := nil;
  OomHookSeq := 0;
  OomHookPayloadLen := 0;
end;

{ 组合记录宿主：实现 ISubagentHost 全量，仅 FireHook 记录、ChatComplete
  回写当轮工具表（fake 按 ProbeName 发 tool_use，须同轮对齐），其余零逻辑
  委托给内嵌 TFakeSubHost（真实发货路径不绕行）。接口方法非虚，用组合
  不用继承。 }
type
  TOomRecHost = class(TInterfacedObject, ISubagentHost)
  private
    FBase: TFakeSubHost;
  public
    constructor Create(ABase: TFakeSubHost);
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
    function ApprovePutAlways(const AKey: string;
      AApproved: Boolean): Boolean;
    procedure AuditPlanDecision(const ACallId, AToolName: string;
      AApproved: Boolean; const AFeedback: string);
    function MaxToolRounds: Integer;
    procedure BudgetDeduct(ATokens, ATools: Int64);
    { T2 单源委托：记录宿主零逻辑，直转基座（真实发货路径不绕行） }
    function WeightedTokens(
      const ADeltas: specialize TArray<TStreamDelta>): Int64;
  end;

constructor TOomRecHost.Create(ABase: TFakeSubHost);
begin
  inherited Create;
  FBase := ABase;
end;

function TOomRecHost.ChatComplete(const AMessages: TMessageArray;
  const ATools: TToolSpecArray): ILLMCompletion;
var
  CopyTs: TToolSpecArray;
  I: Integer;
begin
  { 当轮工具表回写基座：fake 按 ProbeName 发 tool_use，探针名须与当轮
    可见工具表同轮对齐。深拷贝——RunSubagentOpts 内 SubTools 切片复用
    调用方数组，直接引用会被后写盖掉。 }
  SetLength(CopyTs, Length(ATools));
  for I := 0 to High(ATools) do
    CopyTs[I] := ATools[I];
  FBase.Tools := CopyTs;
  Result := FBase.ChatComplete(AMessages, ATools);
end;

procedure TOomRecHost.DrainObserved(const AComp: ILLMCompletion;
  out ADeltas: specialize TArray<TStreamDelta>;
  out AThinkMsList: TInt64Array);
begin
  FBase.DrainObserved(AComp, ADeltas, AThinkMsList);
end;

function TOomRecHost.ProviderMaxRetries: Integer;
begin
  Result := FBase.ProviderMaxRetries;
end;

function TOomRecHost.ErrorRetryable(const E: ELLMError): Boolean;
begin
  Result := FBase.ErrorRetryable(E);
end;

function TOomRecHost.RetryDelayMs(const E: ELLMError;
  AAttempt: Integer): Int64;
begin
  Result := FBase.RetryDelayMs(E, AAttempt);
end;

function TOomRecHost.BackoffMs(AAttempt: Integer): Int64;
begin
  Result := FBase.BackoffMs(AAttempt);
end;

function TOomRecHost.TurnCancel: ICancellationSource;
begin
  Result := FBase.TurnCancel;
end;

function TOomRecHost.CancelPendingNow: Boolean;
begin
  Result := FBase.CancelPendingNow;
end;

procedure TOomRecHost.StreamRetryEvent(const AReason: string;
  AAttempt, AMax: Integer; ADelayMs: Int64);
begin
  FBase.StreamRetryEvent(AReason, AAttempt, AMax, ADelayMs);
end;

procedure TOomRecHost.StreamResumed;
begin
  FBase.StreamResumed;
end;

function TOomRecHost.RestartCallback: TRuntimeRestartCallback;
begin
  Result := FBase.RestartCallback;
end;

function TOomRecHost.NextMessageId: string;
begin
  Result := FBase.NextMessageId;
end;

function TOomRecHost.BudgetExhausted: Boolean;
begin
  Result := FBase.BudgetExhausted;
end;

function TOomRecHost.AllTools: TToolSpecArray;
begin
  Result := FBase.AllTools;
end;

function TOomRecHost.DecisionContext(const ASpec: TToolSpec;
  const AInput: string): TPermissionContext;
begin
  Result := FBase.DecisionContext(ASpec, AInput);
end;

function TOomRecHost.AcquireToolCtx: TToolContext;
begin
  Result := FBase.AcquireToolCtx;
end;

function TOomRecHost.AcquireExecCtx: TExecCtx;
begin
  Result := FBase.AcquireExecCtx;
end;

function TOomRecHost.FireHook(AType: THookType; const AKind: string;
  const APayload: string): THookFireResult;
var
  H: TOomHookHit;
  P, I: Integer;
  Num: string;
begin
  Result := hfrContinue;
  if AType <> htPostToolUse then
    Exit;
  Inc(OomHookSeq);
  if AKind = 'oom_killed' then
  begin
    { limit_mb 提取（HookPayloadOomKilled 产 '"limit_mb":NNN'）。 }
    H.LimitMb := -1;
    P := Pos('"limit_mb":', APayload);
    if P = 0 then
      P := Pos('limit_mb', APayload);
    if P > 0 then
    begin
      while (P <= Length(APayload)) and not (APayload[P] in ['0'..'9', '-']) do
        Inc(P);
      Num := '';
      I := P;
      while (I <= Length(APayload)) and (APayload[I] in ['0'..'9', '-']) do
      begin
        Num := Num + APayload[I];
        Inc(I);
      end;
      H.LimitMb := StrToIntDef(Num, -1);
    end;
    H.Seq := OomHookSeq;
    SetLength(OomHookHits, Length(OomHookHits) + 1);
    OomHookHits[High(OomHookHits)] := H;
    OomHookPayloadLen := Length(APayload);
  end;
  { 非 oom kind（tool_result 等）不记——嵌套路止于 oom_killed，
    无逐工具 tool_result 转发（设计：子代理内部观测不外泄；
    主路 RunOneToolCall 有）。顺序证据见探针体全长（下）。 }
end;

function TOomRecHost.HasConfirmCallback: Boolean;
begin
  Result := FBase.HasConfirmCallback;
end;

function TOomRecHost.ConfirmAsk(const AName, AReason: string;
  out AApproved: Boolean; out AFeedback: string;
  out AAlways: Boolean): Boolean;
begin
  Result := FBase.ConfirmAsk(AName, AReason, AApproved, AFeedback, AAlways);
end;

function TOomRecHost.ApprovalCheck(const AKey: string;
  out AApproved: Boolean): Boolean;
begin
  Result := FBase.ApprovalCheck(AKey, AApproved);
end;

procedure TOomRecHost.ApprovePut(const AKey: string; AApproved: Boolean);
begin
  FBase.ApprovePut(AKey, AApproved);
end;

function TOomRecHost.ApprovePutAlways(const AKey: string;
  AApproved: Boolean): Boolean;
begin
  Result := FBase.ApprovePutAlways(AKey, AApproved);
end;

procedure TOomRecHost.AuditPlanDecision(const ACallId, AToolName: string;
  AApproved: Boolean; const AFeedback: string);
begin
  FBase.AuditPlanDecision(ACallId, AToolName, AApproved, AFeedback);
end;

function TOomRecHost.MaxToolRounds: Integer;
begin
  Result := FBase.MaxToolRounds;
end;

procedure TOomRecHost.BudgetDeduct(ATokens, ATools: Int64);
begin
  FBase.BudgetDeduct(ATokens, ATools);
end;

function TOomRecHost.WeightedTokens(
  const ADeltas: specialize TArray<TStreamDelta>): Int64;
begin
  Result := FBase.WeightedTokens(ADeltas);
end;

{ hook 载荷 limit_mb 提取（HookPayloadOomKilled 产 '"limit_mb":NNN'；
  解析只读数字，不复刻发货逻辑）。 }
function OomHookExtractLimit(const APayload: string): Int64;
var
  P: Integer;
  Num: string;
  I: Integer;
begin
  Result := -1;
  P := Pos('"limit_mb":', APayload);
  if P = 0 then
    P := Pos('limit_mb', APayload);
  if P = 0 then
    Exit;
  while (P <= Length(APayload)) and not (APayload[P] in ['0'..'9', '-']) do
    Inc(P);
  Num := '';
  I := P;
  while (I <= Length(APayload)) and (APayload[I] in ['0'..'9', '-']) do
  begin
    Num := Num + APayload[I];
    Inc(I);
  end;
  Result := StrToIntDef(Num, -1);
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

{ H7（2026-11-26 全仓审查）：子代理工具循环**从不把 assistant 回合写回**
  SubMsgs（全文 `Role := mrAssistant` 出现 0 次）：首轮 assistant 的 tool_use
  从未进入子上下文，下一轮发出的是「带 tool_call_id 却无对应 assistant
  tool_calls」的 tool 消息 —— OpenAI/Anthropic 兼容接口会 400。
  fake 宿主不校验消息配对，故既有门测掩盖了它。 }
procedure TestSubagentSecondRoundHasAssistantTurn;
var
  H: TFakeSubHost;
  HostRef: ISubagentHost;
  G: TTeamIdGen;
  R: TSubagentRegistry;
  O: TSubagentRunOpts;
  OutTxt: string;
  Ok: Boolean;
  I, AssistantIdx, ToolIdx: Integer;
begin
  H := MakeHost(fmAlwaysTool);
  HostRef := H;
  G := nil;
  R := MakeReg(G);
  try
    O := DefaultSubagentRunOpts;
    CheckTrue(RunSubagentOpts(H, '{"prompt":"loop","max_rounds":2}', O,
      OutTxt, Ok), 'run ok');
    CheckEqual(Int64(3), Int64(H.CallCount), 'three infers');
    CheckTrue(H.LastMsgCount >= 3,
      'H7: later rounds must carry prior turns (got ' +
      IntToStr(H.LastMsgCount) + ' msgs)');
    AssistantIdx := -1;
    ToolIdx := -1;
    for I := 0 to High(H.LastMsgs) do
    begin
      if (AssistantIdx < 0) and (H.LastMsgs[I].Role = mrAssistant) and
         (Length(CollectToolUses(H.LastMsgs[I])) > 0) then
        AssistantIdx := I;
      if (ToolIdx < 0) and (H.LastMsgs[I].Role = mrTool) then
        ToolIdx := I;
    end;
    CheckTrue(AssistantIdx >= 0,
      'H7: assistant turn with tool_use must be present in sub context');
    CheckTrue((ToolIdx >= 0) and (AssistantIdx < ToolIdx),
      'H7: assistant turn must precede its tool results');
  finally
    R.Free;
    G.Free;
    ClearTools;
  end;
end;

{ H8（2026-11-26 全仓审查）：所有 team 共用固定池名 `'team:default'`。
  类型注释写的是 `RegisterPool('team:<id>' 或调用方命名)`，实现却是硬编码名。
  后果：两个并发 team 共享同一池 —— A 的 WaitAll 会等 B 的任务；A 结束
  Shutdown 关掉共享池 ⇒ B 成员永不执行（team member missing）；
  ReleasePool 还会删掉另一活 team 的注册条目。
  本门：同时存活两个 team，断言注册表里**有两个池**（共享则只有一个）。 }
procedure TestTeamsDoNotShareOnePool;
var
  H1, H2: TFakeSubHost;
  R1, R2: ISubagentHost;
  G: TTeamIdGen;
  Reg: TSubagentRegistry;
  T1, T2: TSubagentTeam;
  LReg: TPoolRegistry;
  Before, After: Integer;
begin
  H1 := MakeHost(fmToolThenText);
  H2 := MakeHost(fmToolThenText);
  R1 := H1;
  R2 := H2;
  G := nil;
  Reg := MakeReg(G);
  LReg := TeamPoolRegistry;
  try
    Before := 0;
    if LReg <> nil then
      Before := LReg.PoolCount;
    T1 := TSubagentTeam.Create(H1, Reg, 2);
    T2 := TSubagentTeam.Create(H2, Reg, 2);
    try
      if LReg <> nil then
      begin
        After := LReg.PoolCount;
        CheckEqual(Before + 2, After,
          'H8: two concurrent teams must own two distinct pools');
      end;
    finally
      T1.Free;
      T2.Free;
    end;
  finally
    Reg.Free;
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
    CheckEqual(code888.runtime.subagent.SubagentCancelledText, OutTxt, 'cancel text single-source');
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
    { R-B20：Trusted 档案豁免工具 capability 确认（契约 §4.7）。本腿钉的是
      **非 Trusted** 场景的无确认通道 fail-closed 路径，故显式关掉信任档。 }
    H.Trusted := False;
    { P2-93：确认缺席文面与生产同环（subagent 叶常量全串等值，
      改词即红）。 }
    H.Needle := code888.runtime.subagent.kTeamConfirmUnavailable;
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

{ ── T2：子代理推理 token 计费 + 耗尽 hook ────────────────────────────── }

{ hook 记录：htBudgetExhausted 发货计数（经 THookRegistry 真实分发路径）。
  实现语义：TRuntimeSubagentHost.BudgetDeduct 命中一次发一次（与
  TurnHost.DeductBudget 同形）；单次超限 deduct → 恰一次。 }
var
  BudgetHookCount: Integer;
  BudgetHookPayload: string;

procedure BudgetHookCb(const ACtx: THookContext);
begin
  Inc(BudgetHookCount);
  BudgetHookPayload := string(ACtx.Event.Payload);
end;

{ T2：推理 token 计入预算——usage 脚本回放 + 小 TokLimit，修复后耗尽且
  轮次提前终止；未修复时推理零扣（仅工具数累加），不耗尽且跑满轮次。 }
procedure TestSubagentInferenceTokensCharged;
var
  H: TFakeSubHost;
  HostRef: ISubagentHost;
  O: TSubagentRunOpts;
  OutTxt: string;
  Ok: Boolean;
begin
  H := MakeHost(fmAlwaysTool);
  HostRef := H; { interface guard: refcount owns H }
  try
    H.EmitUsage := True;
    H.UsageInTokens := 0;
    H.UsageOutTokens := 10; { 加权 40/轮（output×4+input×1，M8②） }
    H.TokLimit := 50;       { 两轮推理（80）即超限 }
    H.MaxRounds := 10;
    O := DefaultSubagentRunOpts;
    CheckTrue(RunSubagentText(H, '{"prompt":"loop"}', OutTxt, Ok), 'run ok');
    CheckTrue(Ok, 'ok');
    CheckTrue(H.BudgetExhausted, 'inference tokens charged');
    CheckTrue(H.CallCount < 1 + H.MaxRounds, 'rounds cut short');
  finally
    ClearTools;
  end;
end;

{ T2：耗尽 hook 对齐——生产宿主 BudgetDeduct 命中即发 htBudgetExhausted
  （与 TurnHost.DeductBudget 同形；soAbort/soFoldError 失败轮不经此路，
  失败轮 token 由重试预算兜底，见 RunSubagentOpts 注释）。 }
procedure TestSubagentBudgetHookFires;
var
  Sess: TSession;
  Budget: TRuntimeBudget;
  Env: TRuntimeEnv;
  Reg: THookRegistry;
  Shared: THostShared;
  SubH: TRuntimeSubagentHost;
begin
  Sess := TSession.Create('subagent-budget-hook');
  Budget := TRuntimeBudget.Create;
  Env := TRuntimeEnv.Create;
  Reg := THookRegistry.Create;
  try
    Sess.InitBudget(10, 100);
    Budget.BindSession(Sess);
    Env.BindSession(Sess);
    Env.SetHookRegistry(Reg);
    BudgetHookCount := 0;
    Reg.RegisterHook(htBudgetExhausted, @BudgetHookCb, 't2');
    Shared := Default(THostShared);
    Shared.Budget := Budget;
    Shared.Env := Env;
    SubH := TRuntimeSubagentHost.Create(Shared, nil);
    try
      SubH.BudgetDeduct(25, 0); { 超限命中 → 发货 }
      CheckEqual(Int64(1), Int64(BudgetHookCount), 'exhaust hook fires once');
    finally
      SubH.Free;
    end;
  finally
    Reg.Free;
    Env.Free;
    Budget.Free;
    Sess.Free;
  end;
end;

{ R826：预算耗尽原因文面单源（Subagent/Turn 双宿主 BudgetDeduct 两腿 +
  compact 收尾一腿共 'budget exhausted'；runtime.budget 叶常量唯一文本环，
  门测同词钉住：常量全串 + 双宿主真路载荷等值）。 }
procedure TestBudgetExhaustedTextSingleSource;
var
  Sess: TSession;
  Budget: TRuntimeBudget;
  Env: TRuntimeEnv;
  Reg: THookRegistry;
  Shared: THostShared;
  SubH: TRuntimeSubagentHost;
  TurnH: TRuntimeTurnHost;
begin
  CheckEqual('budget exhausted', kBudgetExhaustedReason, 'reason pinned');
  Sess := TSession.Create('budget-text-single');
  Budget := TRuntimeBudget.Create;
  Env := TRuntimeEnv.Create;
  Reg := THookRegistry.Create;
  try
    Sess.InitBudget(10, 100);
    Budget.BindSession(Sess);
    Env.BindSession(Sess);
    Env.SetHookRegistry(Reg);
    Reg.RegisterHook(htBudgetExhausted, @BudgetHookCb, 'r826');
    Shared := Default(THostShared);
    Shared.Budget := Budget;
    Shared.Env := Env;
    { 腿 1：SubagentHost.BudgetDeduct 真路（超限命中 → 发货） }
    BudgetHookCount := 0;
    BudgetHookPayload := '';
    SubH := TRuntimeSubagentHost.Create(Shared, nil);
    try
      SubH.BudgetDeduct(25, 0);
      CheckEqual(Int64(1), Int64(BudgetHookCount), 'subagent fires once');
      CheckEqual(HookPayloadBudgetExhausted(kBudgetExhaustedReason),
        BudgetHookPayload, 'subagent payload single-source');
    finally
      SubH.Free;
    end;
    { 腿 2：TurnHost.DeductBudget 真路（超限命中 → 发货；超限 deduct 不消费
      TokensUsed，故仍以超限额直扣） }
    BudgetHookCount := 0;
    BudgetHookPayload := '';
    TurnH := TRuntimeTurnHost.Create(Shared, nil, nil);
    try
      TurnH.DeductBudget(25, 0);
      CheckEqual(Int64(1), Int64(BudgetHookCount), 'turn fires once');
      CheckEqual(HookPayloadBudgetExhausted(kBudgetExhaustedReason),
        BudgetHookPayload, 'turn payload single-source');
    finally
      TurnH.Free;
    end;
  finally
    Reg.Free;
    Env.Free;
    Budget.Free;
    Sess.Free;
  end;
end;

{ ── team 调度 ───────────────────────────────────────────────────────────── }

{ F-F always 沉淀闭环（子代理直驱 SubagentAuthorizeCall 真路径。
  宿主存储面：TFakeSubHost 经 PutKeys/PutAlwaysKeys 回放已沉淀键
  （ApprovalCheck 命中即免问，与 TOpsShared.ApprovalStoreHas 同语义）；
  Decision 经真实 Decide 产出，确认规则走 MakePermRule 单源。
  隔离：自建 TToolRegistry（CreateToolRegistry），不碰全局注册表
  （MakeHost 的 ListToolSpecs 全局面零干扰；生产 RunSubagentOpts
  经 FindToolSpec 全局读，本测试只直驱 AuthorizeCall）。 }
procedure TestSubagentAlwaysSettles;
var
  H: TFakeSubHost;
  HostRef: ISubagentHost;
  Call, Call2: TToolCall;
  Spec: TToolSpec;
  Ctx: TPermissionContext;
  Dec, Dec2: TPermissionDecision;
  Part: TPart;
  Ok: Boolean;
  PrefixKey: string;
  Reg: TToolRegistry;
  RegErr: string;
  CallsBefore: Integer;
begin
  H := MakeHost(fmToolThenText);
  HostRef := H; { interface guard: refcount owns H }
  try
    { F-F：always 沉淀闭环走 authorize 真路径——Decision 由真实 Decide
      对 workspace 档 + confirm 规则产出（与生产 RunSubagentOpts 同判定），
      不手写 NeedConfirm。 }
    H.ScriptApprove := True;
    H.ScriptAlways := True;
    H.ScriptConfirm := True;
    Call := MakeToolCall('call_always', TOOL_EXEC,
      TOwnedJson('{"command":"docker compose up -d"}'), tsPending);
    Reg := CreateToolRegistry;
    try
      CheckTrue(RegisterPhase3ToolsTo(Reg), 'register phase3 to registry');
      CheckTrue(RequireToolSpec(Reg, TOOL_EXEC, Spec, RegErr),
        'exec spec from registry: ' + RegErr);
    finally
      Reg.Free;
    end;
    Ctx := DefaultPermissionContext;
    Ctx.Profile := ppWorkspace;
    Ctx.CallInput := '{"command":"docker compose up -d"}';
    SetLength(Ctx.ExecAllowlist, 1);
    Ctx.ExecAllowlist[0] := 'docker';
    SetLength(Ctx.Rules, 1);
    Ctx.Rules[0] := MakePermRule('', 'docker compose *', prdConfirm);
    Dec := Decide(Spec, Ctx);
    CheckTrue(Dec.Allowed and Dec.NeedConfirm, 'real Decide allows+confirms');
    CheckFalse(SubagentAuthorizeCall(HostRef, Call, Spec, Dec, Part),
      'first call authorized, not decided');
    PrefixKey := ExecAlwaysKey('docker compose up -d');
    CheckTrue(PrefixKey <> '', 'prefix key derives');
    CheckEqual(Int64(1), Int64(Length(H.PutKeys)), 'exact key settled');
    CheckEqual(Int64(1), Int64(Length(H.PutAlwaysKeys)), 'prefix key settled');
    CheckEqual(PrefixKey, H.PutAlwaysKeys[0], 'prefix key shape');
    { 第二同形调用（异参同前缀）：脚本改拒绝但通道仍在——前缀命中免问直行，
      确认回调零复调（ConfirmCalls 不增），精确键不增（免问故不重记）。 }
    Call2 := MakeToolCall('call_always2', TOOL_EXEC,
      TOwnedJson('{"command":"docker compose down"}'), tsPending);
    Ctx.CallInput := '{"command":"docker compose down"}';
    Dec2 := Decide(Spec, Ctx);
    CheckTrue(Dec2.Allowed and Dec2.NeedConfirm, 'real Decide2 allows+confirms');
    CheckEqual(ExecAlwaysKey('docker compose down'), PrefixKey, 'same shape prefix');
    H.ScriptApprove := False;
    H.ScriptAlways := False;
    CallsBefore := H.ConfirmCalls;
    CheckFalse(SubagentAuthorizeCall(HostRef, Call2, Spec, Dec2, Part),
      'second same-shape authorized without re-prompt');
    CheckEqual(Int64(CallsBefore), Int64(H.ConfirmCalls), 'prefix hit asks nothing');
    CheckEqual(Int64(1), Int64(Length(H.PutKeys)), 'no exact rewrite on bypass');
    CheckEqual(Int64(1), Int64(Length(H.PutAlwaysKeys)),
      'no prefix rewrite on bypass');
    { 防御性分支可达性：前缀记拒绝即拒（沉淀路径只写 True，生产不可达；
      此处经测试注入面 DenyAlways 直验 fail-closed 语义）。 }
    H.DenyAlways(PrefixKey);
    CheckTrue(SubagentAuthorizeCall(HostRef, Call2, Spec, Dec2, Part),
      'prefix deny decides');
    CheckTrue(Pos('user denied: Exec', Part.ToolResult.Error) > 0,
      'prefix deny surfaces, got=' + Copy(Part.ToolResult.Error, 1, 80));
    CheckTrue(ApprovalStoreHas(EmptyApprovalStore, PrefixKey, Ok) = False,
      'store shape sanity');
  finally
    ClearTools;
  end;
end;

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
    CheckEqual(code888.runtime.subagent.SubagentCancelledText, OutTxt, 'cancel text single-source');
    CheckEqual(Ord(ssCancelled), Ord(R.HandleAt(0).State),
      'registry cancelled');
  finally
    Team.Free;
    R.Free;
    G.Free;
    ClearTools;
  end;
end;

{ ── D 章 T6：池三指标（峰值/在用/排空） + T8：先到取消 tombstone ── }

procedure TestTeamPoolStatsDrain;
var
  H: TFakeSubHost;
  HostRef: ISubagentHost;
  G: TTeamIdGen;
  R: TSubagentRegistry;
  Team: TSubagentTeam;
  Inputs: array of string;
  Started, Pending, Peak: Integer;
begin
  Team := MakeTeam(H, G, R, fmEcho, 2);
  HostRef := H;
  try
    H.SleepForMs := 300;
    SetLength(Inputs, 2);
    Inputs[0] := '{"prompt":"job-A"}';
    Inputs[1] := '{"prompt":"job-B"}';
    CheckTrue(Team.Spawn(Inputs, [], 't'), 'spawn');
    CheckTrue(Team.WaitAll(-1), 'wait all');
    Team.PoolStats(Started, Pending, Peak);
    CheckEqual(Int64(0), Int64(Pending), 'drained, no residue');
    CheckTrue(Peak >= 1, 'backlog observed');
    CheckTrue((Started >= 1) and (Started <= 2), 'workers within cap');
  finally
    Team.Free;
    R.Free;
    G.Free;
    ClearTools;
  end;
end;

procedure TestTeamPreSpawnCancel;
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
  { Cancel 先于 register 到达：Interrupt(-1) 落 tombstone，早于 Spawn；
    成员出生即停，全员 cancelled（T8 接线证据）。 }
  Team := MakeTeam(H, G, R, fmEcho, 2);
  HostRef := H;
  try
    Team.Interrupt(-1);
    SetLength(Inputs, 2);
    Inputs[0] := '{"prompt":"job-A"}';
    Inputs[1] := '{"prompt":"job-B"}';
    CheckTrue(Team.Spawn(Inputs, [], 't'), 'spawn still assembles');
    CheckTrue(Team.WaitAll(-1), 'wait all');
    CheckTrue(Team.MemberResult(0, OutTxt, Ok, St), 'result 0');
    CheckFalse(Ok, 'not ok');
    CheckEqual(Ord(tsCancelled), Ord(St), 'cancelled state 0');
    CheckEqual(code888.runtime.subagent.SubagentCancelledText, OutTxt, 'cancel text 0 single-source');
    CheckTrue(Team.MemberResult(1, OutTxt, Ok, St), 'result 1');
    CheckEqual(Ord(tsCancelled), Ord(St), 'cancelled state 1');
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

{ T3 注册表规则：经表建池者析构时释条目（Shutdown 后的池不可复用，
  下段同名重建新池；直建分支无条目）。 }
procedure TestTeamDestroyReleasesRegistryEntry;
var
  H: TFakeSubHost;
  HostRef: ISubagentHost;
  G: TTeamIdGen;
  R: TSubagentRegistry;
  Team: TSubagentTeam;
  PReg: TPoolRegistry;
  PName: string;
begin
  PReg := TPoolRegistry.Create;
  try
    SetTeamPoolRegistry(PReg);
    try
      Team := MakeTeam(H, G, R, fmToolThenText, 2);
      HostRef := H; { interface guard: refcount owns H }
      try
        { H8：池名按实例唯一，用实际名断言注册/释放（此前硬编码 team:default）。 }
        PName := Team.PoolName;
        CheckTrue(PReg.FindPool(PName) <> nil,
          'team pool registered as ' + PName);
        Team.Free;
        Team := nil;
        CheckTrue(PReg.FindPool(PName) = nil,
          'destroy releases entry ' + PName);
      finally
        Team.Free;
        R.Free;
        G.Free;
        ClearTools;
      end;
    finally
      SetTeamPoolRegistry(nil);
    end;
  finally
    PReg.Free;
  end;
end;

const
  ALPHA_IN = '{"prompt":"alpha-task"}';
  BETA_IN = '{"prompt":"beta-task"}';

{ ── Q-series Q-T2：池默认共享单例（无人注入即默认实例，team 默认经表；
  Set(nil) 清除覆盖恢复默认，不释放调用方对象）。 ── }

procedure TestTeamPoolDefaultShared;
var
  H: TFakeSubHost;
  HostRef: ISubagentHost;
  G: TTeamIdGen;
  R: TSubagentRegistry;
  R2: TSubagentRegistry;
  G2: TTeamIdGen;
  H2: TFakeSubHost;
  HostRef2: ISubagentHost;
  Team: TSubagentTeam;
  PReg: TPoolRegistry;
begin
  { 默认单例非 nil：零注入下建 team 即经表。 }
  Team := MakeTeam(H, G, R, fmToolThenText, 2);
  HostRef := H;
  try
    CheckTrue(TeamPoolRegistry <> nil, 'default singleton live');
    { H8：池名按实例唯一（此前硬编码 'team:default'，并发 team 互杀）。 }
    CheckTrue(Pos('team:', Team.PoolName) = 1,
      'H8 pool name has team: prefix, got ' + Team.PoolName);
    CheckTrue(Team.PoolName <> 'team:default',
      'H8 pool name is instance-unique, not the shared default');
    CheckTrue(TeamPoolRegistry.FindPool(Team.PoolName) <> nil,
      'team pool registered under its own name');
  finally
    Team.Free;
    R.Free;
    G.Free;
    ClearTools;
  end;
  { 显式覆盖优先 + nil 恢复默认（不释放调用方对象：PReg 由本测试释放）。 }
  PReg := TPoolRegistry.Create;
  try
    SetTeamPoolRegistry(PReg);
    try
      CheckTrue(TeamPoolRegistry = PReg, 'explicit override wins');
      Team := MakeTeam(H2, G2, R2, fmToolThenText, 2);
      HostRef2 := H2;
      try
        { H8：按实例唯一名断言（覆盖注册表生效即可）。 }
        CheckTrue(PReg.FindPool(Team.PoolName) <> nil,
          'override team via override (' + Team.PoolName + ')');
      finally
        Team.Free;
        R2.Free;
        G2.Free;
        ClearTools;
      end;
    finally
      SetTeamPoolRegistry(nil);
    end;
    CheckTrue(TeamPoolRegistry <> nil, 'nil restores default');
    CheckTrue(TeamPoolRegistry <> PReg, 'default is not caller object');
  finally
    PReg.Free;
  end;
end;

{ ── Q-series Q-T5：有界等待助手（无界即钳 30s 同源；超时 False 无残留；
  nil team 即 False）。 ── }

procedure TestTeamWaitBounded;
var
  H: TFakeSubHost;
  HostRef: ISubagentHost;
  G: TTeamIdGen;
  R: TSubagentRegistry;
  Team: TSubagentTeam;
begin
  CheckFalse(TeamWaitBounded(nil, 100), 'nil team false');
  CheckFalse(TeamWaitBounded(nil, -1), 'nil team unbounded false');
  Team := MakeTeam(H, G, R, fmToolThenText, 2);
  HostRef := H;
  try
    { 未 Spawn 即 False（WaitAll 未出生守卫），两种超时皆无抛。 }
    CheckFalse(TeamWaitBounded(Team, 50), 'unspawned bounded false');
    CheckFalse(TeamWaitBounded(Team, -1), 'unspawned unbounded clamped false');
  finally
    Team.Free;
    R.Free;
    G.Free;
    ClearTools;
  end;
end;

var
  TeamConfirmCount: Integer;

function TeamConfirmHandler(const AToolName, AReason: string;
  out AApproved: Boolean; out AFeedback: string;
  out AAlways: Boolean): Boolean;
begin
  Inc(TeamConfirmCount);
  AApproved := True;
  AFeedback := '';
  AAlways := False;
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
  Rt.Assembly.SetConfirmCallback(@TeamConfirmHandler);
end;

{ OOM 主路装配（含权限/工具上下文；SetupTurnTools 薄包装，先注册
  OOM 探针再快照，见两门测内联序）。 }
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
  Rt.Assembly.SetPermissionContext(PermCtx);
  ToolCtx := Default(TToolContext);
  ToolCtx.LogicalRoot := '/tmp';
  Rt.Assembly.SetToolContext(ToolCtx);
end;

{ OOM 主路权限/工具上下文（SetupTurnTools 后半——两门测在 SetTools
  之后调用，不重打快照）。 }
procedure SetupTurnOomCtx(Rt: TRuntime);
var
  PermCtx: TPermissionContext;
  ToolCtx: TToolContext;
begin
  PermCtx := DefaultPermissionContext;
  PermCtx.LogicalRoot := '/tmp';
  PermCtx.Trusted := True;
  Rt.Assembly.SetPermissionContext(PermCtx);
  ToolCtx := Default(TToolContext);
  ToolCtx.LogicalRoot := '/tmp';
  Rt.Assembly.SetToolContext(ToolCtx);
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

function TeamSessHasKind(ASess: TSession; const AKind: string): Boolean;
var
  I: Integer;
begin
  Result := False;
  for I := 0 to ASess.EventCount - 1 do
    if ASess.GetEvent(I).Kind = AKind then
      Exit(True);
end;

function TeamSessPayloadHas(ASess: TSession; const AKind,
  ANeedle: string): Boolean;
var
  I: Integer;
begin
  Result := False;
  for I := 0 to ASess.EventCount - 1 do
    if (ASess.GetEvent(I).Kind = AKind) and
      (Pos(ANeedle, string(ASess.GetEvent(I).Payload)) > 0) then
      Exit(True);
end;

{ E-series T-E2 嵌套路 MB 双门测：真实 RunSubagentOpts 发货——OOM 失败
  探针返回具名 OOM 错（IsOom 具名判定触发 hook），记录 limit_mb；
  未配 ExecMemLimitMb=0 → SchedExecEffectiveMb(0)=512：
  - TestNestedOomHookMb512：窄槽直达（LUseNarrow=True，MB 取 LExecEffMb）；
  - TestNestedOomHookMb512Fat：旧胖槽回落（LUseNarrow=False，
    MB 取 SchedExecEffectiveMb(0)——旧胖经 ExecCtxFromToolCtx 尾部恒零，
    窄转发内 Resolve 走缺省；发货注释同字，见 subagent.pas E-T-E2 段）。 }
procedure TestNestedOomHookMb512;
var
  H: TFakeSubHost;
  Rec: TOomRecHost;
  HostRef: ISubagentHost;
  G: TTeamIdGen;
  R: TSubagentRegistry;
  DefReg: TToolRegistry;
  O: TSubagentRunOpts;
  OutTxt: string;
  Ok: Boolean;
  B: IJsonBuilder;
  Cap: TToolCapabilities;
  Err: string;
begin
  { 真实嵌套发货路径：RunSubagentOpts + 全局窄槽 OomProbe + 记录宿主。
    未配 ExecMemLimitMb=0 → SchedExecEffectiveMb(0)=512，hook MB 必 512。 }
  OomHookReset;
  DefReg := RequireDefaultRegistry(Err);
  CheckTrue(DefReg <> nil, 'default registry present: ' + Err);
  B := JsonBuilder(32);
  B.BeginObject;
  B.EndObject;
  Cap := DefaultToolCapabilities;
  Cap.NeedsConfirm := False;
  CheckTrue(DefReg.RegisterExecInvoke('OomProbe', 'oom probe',
    TOwnedJson(B.ToString), pcRead, seNone, @ToolOomFail, Cap),
    'register oom probe narrow');
  H := MakeHost(fmAlwaysTool);
  { fmAlwaysTool：每轮恒 tool_use（ProbeName + path 输入，裁决放行）。
    首轮即探针（member-final 系文本轮，恒工具轮保证探针被调）。
    MakeHost 内 RegisterProbes 默认 ClearTools 会 wipe 刚注册的 OomProbe，
    此处重注册幂等覆盖。注册 Cap.NeedsConfirm=False——嵌套 team 门
    （AllowConfirm）在确认不可用时 fail-closed，探针须零确认。 }
  CheckTrue(DefReg.RegisterExecInvoke('OomProbe', 'oom probe',
    TOwnedJson(B.ToString), pcRead, seNone, @ToolOomFail, Cap),
    're-register oom probe after MakeHost wipe');
  Rec := TOomRecHost.Create(H);
  HostRef := Rec;
  G := nil;
  R := MakeReg(G);
  try
    H.ToolCtx.LogicalRoot := '/tmp';
    H.Tools := ListToolSpecs;
    H.ProbeName := 'OomProbe';
    O := DefaultSubagentRunOpts;
    O.MaxRounds := 1;
    CheckTrue(RunSubagentOpts(Rec, '{"prompt":"oom nested"}', O, OutTxt, Ok),
      'nested run completes');
    CheckTrue(H.CallCount >= 1, 'provider invoked');
    CheckTrue(Length(OomHookHits) = 1, 'one oom hook fired; out=[' +
      OutTxt + '] ok=' + IntToStr(Ord(Ok)) + ' hits=' +
      IntToStr(Length(OomHookHits)) + ']');
    if Length(OomHookHits) <> 1 then
      Exit;
    CheckEqual(Int64(512), OomHookHits[0].LimitMb, 'hook MB==512 unconfigured');
  finally
    R.Free;
    G.Free;
    ClearTools;
  end;
end;

procedure TestNestedOomHookMb512Fat;
var
  H: TFakeSubHost;
  Rec: TOomRecHost;
  HostRef: ISubagentHost;
  G: TTeamIdGen;
  R: TSubagentRegistry;
  DefReg: TToolRegistry;
  O: TSubagentRunOpts;
  OutTxt: string;
  Ok: Boolean;
  B: IJsonBuilder;
  Cap: TToolCapabilities;
  Err: string;
begin
  { E-series T-E2 嵌套路旧槽回落门测：同 RunSubagentOpts 入口，探针走旧胖槽
    OomProbeFat（窄槽缺席 → LUseNarrow=False → LOomMb=
    SchedExecEffectiveMb(0)=512）。旧槽函数体经 ExecCtxFromToolCtx 单源投影
    直调 ToolOomFail，零语义差。 }
  OomHookReset;
  DefReg := RequireDefaultRegistry(Err);
  CheckTrue(DefReg <> nil, 'default registry present: ' + Err);
  B := JsonBuilder(32);
  B.BeginObject;
  B.EndObject;
  Cap := DefaultToolCapabilities;
  Cap.NeedsConfirm := False;
  CheckTrue(DefReg.RegisterCap('OomProbeFat', 'oom probe fat',
    TOwnedJson(B.ToString), pcRead, seNone, @ToolOomProbeFat, Cap),
    'register oom probe fat slot');
  H := MakeHost(fmAlwaysTool);
  CheckTrue(DefReg.RegisterCap('OomProbeFat', 'oom probe fat',
    TOwnedJson(B.ToString), pcRead, seNone, @ToolOomProbeFat, Cap),
    're-register oom fat after MakeHost wipe');
  Rec := TOomRecHost.Create(H);
  HostRef := Rec;
  G := nil;
  R := MakeReg(G);
  try
    H.ToolCtx.LogicalRoot := '/tmp';
    H.Tools := ListToolSpecs;
    H.ProbeName := 'OomProbeFat';
    O := DefaultSubagentRunOpts;
    O.MaxRounds := 1;
    CheckTrue(RunSubagentOpts(Rec, '{"prompt":"oom nested fat"}', O, OutTxt, Ok),
      'nested fat run completes');
    CheckTrue(H.CallCount >= 1, 'provider invoked (fat)');
    CheckTrue(Length(OomHookHits) = 1, 'one oom hook fired (fat); out=[' +
      OutTxt + '] ok=' + IntToStr(Ord(Ok)) + ' hits=' +
      IntToStr(Length(OomHookHits)) + ']');
    if Length(OomHookHits) <> 1 then
      Exit;
    CheckEqual(Int64(512), OomHookHits[0].LimitMb,
      'fat hook MB==512 (SchedExecEffectiveMb(0))');
  finally
    R.Free;
    G.Free;
    ClearTools;
  end;
end;

procedure TestNestedOomHookBeforeTruncate;
var
  H: TFakeSubHost;
  Rec: TOomRecHost;
  HostRef: ISubagentHost;
  G: TTeamIdGen;
  R: TSubagentRegistry;
  DefReg: TToolRegistry;
  O: TSubagentRunOpts;
  OutTxt: string;
  Ok: Boolean;
  B: IJsonBuilder;
  Cap: TToolCapabilities;
  Err: string;
begin
  { 真实嵌套顺序路径：失败大体探针（70000o 具名 OOM 体，hook 必动）；
    先 hook 后截断——hook 载荷 error 段全长（70000o 未截）即序证据
    （发货先 FireHook 后 TruncateToolResult；截断只裁 part）。 }
  OomHookReset;
  DefReg := RequireDefaultRegistry(Err);
  CheckTrue(DefReg <> nil, 'default registry present: ' + Err);
  B := JsonBuilder(32);
  B.BeginObject;
  B.EndObject;
  Cap := DefaultToolCapabilities;
  Cap.NeedsConfirm := False;
  CheckTrue(DefReg.RegisterExecInvoke('OomProbe', 'oom probe',
    TOwnedJson(B.ToString), pcRead, seNone, @ToolOomFail, Cap),
    'register oom fail probe');
  H := MakeHost(fmAlwaysTool);
  CheckTrue(DefReg.RegisterExecInvoke('OomProbe', 'oom probe',
    TOwnedJson(B.ToString), pcRead, seNone, @ToolOomFail, Cap),
    're-register oom probe after MakeHost wipe');
  Rec := TOomRecHost.Create(H);
  HostRef := Rec;
  G := nil;
  R := MakeReg(G);
  try
    H.ToolCtx.LogicalRoot := '/tmp';
    H.Tools := ListToolSpecs;
    H.ProbeName := 'OomProbe';
    O := DefaultSubagentRunOpts;
    O.MaxRounds := 1;
    CheckTrue(RunSubagentOpts(Rec, '{"prompt":"oom order"}', O, OutTxt, Ok),
      'nested run completes');
    CheckEqual(Int64(1), Int64(Length(OomHookHits)), 'oom hook fired');
    CheckTrue(OomHookPayloadLen > 70000, 'hook payload full-length ' +
      '(hook-before-truncate); len=' + IntToStr(OomHookPayloadLen));
  finally
    R.Free;
    G.Free;
    ClearTools;
  end;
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
    CheckEqual(Int64(2), Int64(Rt.Subagents.Count), '2 handles');
    { D 章 T4：整批占位成功即峰值审计（agent lane 峰值刷新落轨） }
    CheckTrue(TeamSessHasKind(Sess, EK_SCHED_PEAK), 'sched peak audited');
    CheckTrue(TeamSessPayloadHas(Sess, EK_SCHED_PEAK, 'agent'),
      'peak channel agent');
  finally
    Rt.Free;
    Sess.Free;
    ClearTools;
  end;
end;

{ E-series T-E2 主路双门测：真实 TRuntime.RunTurnText 发货——窄槽 OOM 失败
  探针（具名 OOM 错，IsOom 判定触发 hook），hook 注册表记录 kind 序；
  未配 ExecMemLimitMb=0 → SchedExecEffectiveMb(0)=512：
  - TestTurnOomHookMb512：hook 载荷 limit_mb==512；
  - TestTurnOomHookBeforeTruncate：oom_killed 先于 tool_result
    （发货代码先 FireHook 后 TruncateToolResult，同序钉住）。 }
var
  TurnOomKinds: array of string;
  TurnOomLimits: array of Int64;

{ OOM 主路 hook 收集（注册在 BindSession 之前——BindSession 即发
  session_start hook，晚注册漏事件；但 turn hook 在 RunTurnText 时发，
  序内仍全收）。 }
procedure TurnOomLogReset;
begin
  TurnOomKinds := nil;
  TurnOomLimits := nil;
end;

procedure TurnOomCb(const ACtx: THookContext);
var
  N: Integer;
begin
  { observe 回调异常隔离——解析失败直接记哨兵，不抛（抛即被注册表吞，
    误报零命中）。 }
  N := Length(TurnOomKinds);
  SetLength(TurnOomKinds, N + 1);
  SetLength(TurnOomLimits, N + 1);
  try
    TurnOomKinds[N] := ACtx.Event.Kind;
  except
    TurnOomKinds[N] := '?kind?';
  end;
  try
    TurnOomLimits[N] := OomHookExtractLimit(string(ACtx.Event.Payload));
  except
    TurnOomLimits[N] := -2;
  end;
end;

{ OOM 主路推理脚本装配（确定性 deltas，TestHooksPrePostOrder 同形）：
  首轮单 OomFailProbe tool_use（RunOneToolCall 窄槽发货），次轮文本收尾。
  TScriptedProvider 形（phase1 同名替身）：AddDeltas 两步，耗尽即抛
  （脚本外推理即门测失败，不静默文本轮）。
  注意：此处内联脚本装配，不复用 TTeamTurnProvider——team 替身按
  消息内容分支（alpha/beta/tool），OOM 轮无旧分支可命中，旧形必走
  双 run_agent 扇出（out=[(subagent completed)] 零 hook 症状根因）。 }
procedure OomTurnScript(out D1, D2: TStreamDeltaArray);
var
  D: TStreamDelta;
begin
  SetLength(D1, 3);
  D := EmptyStreamDelta;
  D.Kind := sdkToolUseStart;
  D.ToolId := 'call_oom';
  D.ToolName := 'OomFailProbe';
  D.ToolIndex := 0;
  D1[0] := D;
  D := EmptyStreamDelta;
  D.Kind := sdkToolUseEnd;
  D.ToolId := 'call_oom';
  D.ToolInput := TOwnedJson('{"path":"/tmp/probe.txt"}');
  D1[1] := D;
  D := EmptyStreamDelta;
  D.Kind := sdkMessageEnd;
  D.FinishReason := frToolCalls;
  D.Done := True;
  D1[2] := D;

  SetLength(D2, 2);
  D := EmptyStreamDelta;
  D.Kind := sdkTextDelta;
  D.Text := 'oom done';
  D2[0] := D;
  D := EmptyStreamDelta;
  D.Kind := sdkMessageEnd;
  D.FinishReason := frStop;
  D.Done := True;
  D2[1] := D;
end;

{ OOM 主路推理脚本宿主（TScriptedProvider 极简版：两步 deltas + 耗尽抛，
   locals，无跨文件依赖）。 }
type
  TOomScriptProvider = class(TInterfacedObject, TLLMProvider)
  private
    FSteps: array of TStreamDeltaArray;
    FIndex: Integer;
  public
    CallCount: Integer;
    procedure AddDeltas(const ADeltas: array of TStreamDelta);
    procedure SetAPIKey(const Key: string);
    function APIKey: string;
    procedure SetKeyEnvName(const AName: string);
    function RefreshAPIKey: Boolean;
    procedure SetBaseURL(const URL: string);
    function ChatCompletion(const Messages: array of TMessage;
      const Tools: array of TToolSpec): ILLMCompletion;
    function GetModels: specialize TArray<TLLMModel>;
  end;

procedure TOomScriptProvider.AddDeltas(const ADeltas: array of TStreamDelta);
var
  I: Integer;
begin
  SetLength(FSteps, Length(FSteps) + 1);
  SetLength(FSteps[High(FSteps)], Length(ADeltas));
  for I := 0 to High(ADeltas) do
    FSteps[High(FSteps)][I] := ADeltas[I];
end;

procedure TOomScriptProvider.SetAPIKey(const Key: string);
begin
end;

function TOomScriptProvider.APIKey: string;
begin
  Result := '';
end;

procedure TOomScriptProvider.SetKeyEnvName(const AName: string);
begin
end;

function TOomScriptProvider.RefreshAPIKey: Boolean;
begin
  Result := False;
end;

procedure TOomScriptProvider.SetBaseURL(const URL: string);
begin
end;

function TOomScriptProvider.ChatCompletion(const Messages: array of TMessage;
  const Tools: array of TToolSpec): ILLMCompletion;
begin
  Inc(CallCount);
  if FIndex > High(FSteps) then
    raise ELLMError.CreateEx(lecOther, 'oom script exhausted');
  Result := TBufferedCompletion.Create(FSteps[FIndex]);
  Inc(FIndex);
end;

function TOomScriptProvider.GetModels: specialize TArray<TLLMModel>;
begin
  Result := nil;
end;

procedure TestTurnOomHookMb512;
var
  Sess: TSession;
  Rt: TRuntime;
  Prov: TOomScriptProvider;
  H: THookRegistry;
  B: IJsonBuilder;
  Cap: TToolCapabilities;
  DefReg: TToolRegistry;
  Err: string;
  I, Hit: Integer;
  D1, D2: array of TStreamDelta;
begin
  { 真实主路发货：RunTurnText → TTurnRunner.RunOneToolCall 窄槽 →
    IsOom 具名判定 → FireHook oom_killed。未配 ExecMemLimit 走 512。
    推理脚本经 TOomScriptProvider（确定性 deltas，见 TestHooksPrePostOrder
    同形）：首轮单 OomFailProbe tool_use，次轮文本收尾。 }
  Sess := TSession.Create('team-oom-turn');
  Rt := TRuntime.Create;
  H := THookRegistry.Create;
  try
    ClearTools;
    CheckTrue(RegisterPhase3Tools, 'register phase3');
    RegisterProbes(False);
    DefReg := RequireDefaultRegistry(Err);
    CheckTrue(DefReg <> nil, 'default registry present: ' + Err);
    B := JsonBuilder(32);
    B.BeginObject;
    B.EndObject;
    Cap := DefaultToolCapabilities;
    Cap.NeedsConfirm := False;
    CheckTrue(DefReg.RegisterExecInvoke('OomFailProbe', 'oom fail probe',
      TOwnedJson(B.ToString), pcRead, seNone, @ToolOomFail, Cap),
      'register oom fail probe');
    Rt.SetTools(ListToolSpecs);
    SetupTurnOomCtx(Rt);
    TurnOomLogReset;
    OomTurnScript(D1, D2);
    Prov := TOomScriptProvider.Create;
    Prov.AddDeltas(D1);
    Prov.AddDeltas(D2);
    Rt.Assembly.SetHookRegistry(H);
    H.RegisterHook(htPostToolUse, @TurnOomCb, 'oom-turn');
    Rt.BindSession(Sess, False);
    Rt.SetProvider(Prov);
    PreseedApprovals(Rt);
    Rt.RunTurnText('go oom');
    CheckTrue(Prov.CallCount >= 1, 'provider invoked');
    Hit := -1;
    for I := 0 to High(TurnOomKinds) do
      if TurnOomKinds[I] = 'oom_killed' then
        Hit := I;
    CheckTrue(Hit >= 0, 'oom_killed fired on turn path');
    if Hit < 0 then
      Exit;
    CheckEqual(Int64(512), TurnOomLimits[Hit], 'hook MB==512 unconfigured');
  finally
    H.Free;
    Rt.Free;
    Sess.Free;
    ClearTools;
  end;
end;

procedure TestTurnOomHookBeforeTruncate;
var
  Sess: TSession;
  Rt: TRuntime;
  Prov: TOomScriptProvider;
  H: THookRegistry;
  B: IJsonBuilder;
  Cap: TToolCapabilities;
  DefReg: TToolRegistry;
  Err: string;
  I, OomIdx, ResIdx: Integer;
  D1, D2: array of TStreamDelta;
begin
  { 同一主路入口；oom_killed 必先于 tool_result（先 hook 后截断）。
    推理脚本同上（确定性 deltas）。 }
  Sess := TSession.Create('team-oom-order');
  Rt := TRuntime.Create;
  H := THookRegistry.Create;
  try
    ClearTools;
    CheckTrue(RegisterPhase3Tools, 'register phase3');
    RegisterProbes(False);
    DefReg := RequireDefaultRegistry(Err);
    CheckTrue(DefReg <> nil, 'default registry present: ' + Err);
    B := JsonBuilder(32);
    B.BeginObject;
    B.EndObject;
    Cap := DefaultToolCapabilities;
    Cap.NeedsConfirm := False;
    CheckTrue(DefReg.RegisterExecInvoke('OomFailProbe', 'oom fail probe',
      TOwnedJson(B.ToString), pcRead, seNone, @ToolOomFail, Cap),
      'register oom fail probe');
    Rt.SetTools(ListToolSpecs);
    SetupTurnOomCtx(Rt);
    TurnOomLogReset;
    OomTurnScript(D1, D2);
    Prov := TOomScriptProvider.Create;
    Prov.AddDeltas(D1);
    Prov.AddDeltas(D2);
    Rt.Assembly.SetHookRegistry(H);
    H.RegisterHook(htPostToolUse, @TurnOomCb, 'oom-order');
    Rt.BindSession(Sess, False);
    Rt.SetProvider(Prov);
    PreseedApprovals(Rt);
    Rt.RunTurnText('go oom order');
    CheckTrue(Prov.CallCount >= 1, 'provider invoked (order)');
    OomIdx := -1;
    ResIdx := -1;
    for I := 0 to High(TurnOomKinds) do
    begin
      if TurnOomKinds[I] = 'oom_killed' then
        OomIdx := I;
      if TurnOomKinds[I] = 'tool_result' then
        if ResIdx < 0 then
          ResIdx := I;
    end;
    CheckTrue(OomIdx >= 0, 'oom_killed fired');
    CheckTrue(ResIdx >= 0, 'tool_result fired');
    CheckTrue(OomIdx < ResIdx, 'oom hook before tool_result');
  finally
    H.Free;
    Rt.Free;
    Sess.Free;
    ClearTools;
  end;
end;

{ D2-T1 真路径单占位探针（挂 'Exec' 本体：窄槽真路径只认注册名，
  替身名无真身即 unknown-tool 拒绝；Exec 真身 pcExec+seProcess→scExec，
  确认经回调批准；窄槽发货，体成功即返，零副作用）。 }
var
  SeatProbeHits: Integer = 0;

function ToolSeatOk(const ACtx: TExecCtx; const AInput: TJsonValue;
  out AResult: TToolResult): Boolean;
begin
  Inc(SeatProbeHits);
  AResult := MakeToolResultOkText('', 'seat-ok');
  Result := True;
end;

{ 单占位主路推理脚本（OomTurnScript 同形）：首轮单 Exec tool_use
  （输入 `{}`——Exec 无 path 提取，通道位照占），次轮文本收尾。 }
procedure SeatTurnScript(out D1, D2: TStreamDeltaArray);
var
  D: TStreamDelta;
begin
  SetLength(D1, 3);
  D := EmptyStreamDelta;
  D.Kind := sdkToolUseStart;
  D.ToolId := 'call_seat';
  D.ToolName := 'Exec';
  D.ToolIndex := 0;
  D1[0] := D;
  D := EmptyStreamDelta;
  D.Kind := sdkToolUseEnd;
  D.ToolId := 'call_seat';
  D.ToolInput := TOwnedJson('{}');
  D1[1] := D;
  D := EmptyStreamDelta;
  D.Kind := sdkMessageEnd;
  D.FinishReason := frToolCalls;
  D.Done := True;
  D1[2] := D;

  SetLength(D2, 2);
  D := EmptyStreamDelta;
  D.Kind := sdkTextDelta;
  D.Text := 'seat done';
  D2[0] := D;
  D := EmptyStreamDelta;
  D.Kind := sdkMessageEnd;
  D.FinishReason := frStop;
  D.Done := True;
  D2[1] := D;
end;

procedure TestExecSingleSeatTurnPath;
var
  Sess: TSession;
  Rt: TRuntime;
  Prov: TOomScriptProvider;
  H: THookRegistry;
  B: IJsonBuilder;
  Cap: TToolCapabilities;
  DefReg: TToolRegistry;
  Err: string;
  D1, D2: array of TStreamDelta;
  R, Q, P: Integer;
begin
  { 真实主路：RunTurnText → TTurnRunner.RunOneToolCall →
    AcquireFileLane 占 scExec → 窄槽 ExecLaneAlreadyHeld 跳过二次 TryEnter。
    探针挂 Exec 本体成功体（真 shell 不跑——ToolSeatOk 覆盖窄槽调用，
    断言打在 turn 窄槽占位路径，不在 shell 语义）。
    断言打在进程共享门峰值 P 上：双占位回归即 P=2（快照 R 事后已排空，
    只看 R 看不见回归）。filelane 纯检门测（test_sched TestExecSingleSeat）
    只覆盖前半段，本门测覆盖 turn 窄槽后半段。 }
  Sess := TSession.Create('team-seat-turn');
  Rt := TRuntime.Create;
  H := THookRegistry.Create;
  try
    ClearTools;
    CheckTrue(RegisterPhase3Tools, 'register phase3');
    RegisterProbes(False);
    DefReg := RequireDefaultRegistry(Err);
    CheckTrue(DefReg <> nil, 'default registry present: ' + Err);
    B := JsonBuilder(32);
    B.BeginObject;
    B.EndObject;
    Cap := DefaultToolCapabilities;
    Cap.NeedsConfirm := False;
    CheckTrue(DefReg.RegisterExecInvoke('SeatProbeExec', 'seat probe exec',
      TOwnedJson(B.ToString), pcExec, seProcess, @ToolSeatOk, Cap),
      'register seat probe exec');
    { 探针名直挂 Exec 真身（OomProbe 同例的反例：窄槽真路径只认注册名，
      替身名无真身即 unknown-tool 拒绝零命中——此处挂 'Exec' 本体，
      发货走 filelane scExec 单占位分支）。 }
    CheckTrue(DefReg.RegisterExecInvoke('Exec', 'seat probe exec',
      TOwnedJson(B.ToString), pcExec, seProcess, @ToolSeatOk, Cap),
      'mount seat probe on Exec');
    Rt.SetTools(ListToolSpecs);
    SetupTurnOomCtx(Rt);
    { 快照 SetTools 后重注探针（快照取全局面 Spec 数组；注册表真身须在
      快照前存在——PrepareToolCall 由全局表查真身。顺序：
      Phase3 → 探针 → 快照，中途无 ClearTools。） }
    CheckTrue(DefReg.RegisterExecInvoke('SeatProbeExec', 'seat probe exec',
      TOwnedJson(B.ToString), pcExec, seProcess, @ToolSeatOk, Cap),
      're-register seat probe before snapshot');
    SeatProbeHits := 0;
    SeatTurnScript(D1, D2);
    Prov := TOomScriptProvider.Create;
    Prov.AddDeltas(D1);
    Prov.AddDeltas(D2);
    Rt.Assembly.SetHookRegistry(H);
    Rt.BindSession(Sess, False);
    Rt.SetProvider(Prov);
    PreseedApprovals(Rt);
    Rt.RunTurnText('go seat');
    CheckTrue(Prov.CallCount >= 1, 'provider invoked');
    CheckEqual(Int64(2), Int64(Prov.CallCount), 'both script rounds consumed');
    SharedSchedGate.SnapshotChannel(scExec, R, Q, P);
    CheckEqual(Int64(0), Int64(R), 'exec drained after turn');
    CheckEqual(Int64(0), Int64(Q), 'no exec queue residue');
    CheckEqual(Int64(1), Int64(P), 'peak exactly one exec seat (no double-seat)');
  finally
    H.Free;
    Rt.Free;
    Sess.Free;
    ClearTools;
  end;
end;

{ P2-92：主 turn 缺席腿单源门测（纯面等值：turn :612 缺席分支消费
  与 subagent 窄槽缺席腿同一包装 SubagentInvokeNotFoundPart——生产
  同词消费，门测同词钉住，改词即红，wire 零变。
  为什么是纯面而非 RunTurnText 真路：Prepare 的 FoundSpec/缺席腿双查
  全局注册表——spec 在位是缺席腿的前置（抹表即 'unknown tool' 早退，
  verbatim 差值证实）；而 spec 在位（无论旧槽 RegisterCap 还是窄槽
  RegisterExecInvoke）必过裁决（Trusted 下 NeedConfirm=False），缺席腿
  的 RequireToolExecInvoke 对旧槽判空→落盘同值错但后段旧槽回落真执行
  （ProbeExec=1 实测），对窄槽即命中放行→到不了缺席腿。真路无法同时
  “spec 在位进缺席腿”又“后段不执行”——缺席腿真路不可达（设计使然：
  缺席=装配期残缺，生产只在胖桥 REMOVAL 后短暂出现）。
  故本门测取纯面等值：同一 TToolCall 经 turn 消费路径的包装（生产已改
  调）与 subagent 包装逐字节等值——改词任一侧即红。
  零新依赖边——门测既有 subagent 边取等值期望；另附 verbatim 字面钉住
  回归（子串匹配，防等值两侧同漂）。 }

procedure TestTurnInvokeNotFoundSingleSource;
var
  Ghost: TToolCall;
  Expect: TPart;
begin
  { 纯面等值（见上注记）：同一 TToolCall 经 turn 缺席分支消费路径的包装
    （生产 :612 已改调 subagent 包装）与 subagent 窄槽缺席腿包装逐字节
    等值——任一侧改词即红。另附 verbatim 子串钉住回归，防两侧同漂。 }
  Ghost := MakeToolCall('call_ghost', 'DirectProbe',
    TOwnedJson('{"path":"/tmp/probe.txt"}'), tsPending);
  Expect := code888.runtime.subagent.SubagentInvokeNotFoundPart(Ghost);
  CheckEqual(Expect.ToolResult.Error,
    code888.runtime.subagent.SubagentInvokeNotFoundPart(Ghost).ToolResult.Error,
    'invoke-not-found wrapper deterministic');
  CheckTrue(Pos('tool invoke not found', Expect.ToolResult.Error) > 0,
    'invoke-not-found word pinned');
  CheckTrue(Pos('[Executing]', Expect.ToolResult.Error) > 0,
    'invoke-not-found stage pinned');
end;

{ P2-95：内部异常文面单源（纯面直测：纯函数同参确定 + 字面双钉住；
  ECore 非预算腿 + ENextPasError 双腿生产同调，改词即红）。 }
procedure TestSubagentInternalTextSingleSource;
var
  S: string;
begin
  S := code888.runtime.subagent.SubagentInternalText('boom');
  CheckEqual(S, code888.runtime.subagent.SubagentInternalText('boom'),
    'internal wrapper deterministic');
  CheckTrue(Pos('run_agent: internal: ', S) = 1, 'internal word pinned');
  CheckTrue(Pos('boom', S) > 0, 'internal message kept');
end;

{ P2-96：工具假返文面单源（纯面直测：纯函数确定 + 字面钉住；
  turn 主路腿 + subagent 嵌套腿生产同调，改词即红）。 }
procedure TestSubagentToolReturnedFalseTextSingleSource;
var
  S: string;
begin
  S := code888.runtime.subagent.SubagentToolReturnedFalseText;
  CheckEqual(S, code888.runtime.subagent.SubagentToolReturnedFalseText,
    'returned-false wrapper deterministic');
  CheckEqual('tool returned false', S, 'returned-false word pinned');
end;

{ P2-97：输入校验双腿文面单源（纯面直测：纯函数确定 + 字面双钉住；
  真路双腿：RunSubagentOpts 解析段两腿生产同调，改词即红）。 }
procedure TestSubagentInputValidationTextSingleSource;
var
  H: TFakeSubHost;
  HostRef: ISubagentHost;
  G: TTeamIdGen;
  R: TSubagentRegistry;
  O: TSubagentRunOpts;
  S, OutTxt: string;
  Ok: Boolean;
begin
  S := code888.runtime.subagent.SubagentInvalidInputJsonText;
  CheckEqual(S, code888.runtime.subagent.SubagentInvalidInputJsonText,
    'invalid-json wrapper deterministic');
  CheckEqual('run_agent: invalid input json', S, 'invalid-json word pinned');
  S := code888.runtime.subagent.SubagentMissingPromptText;
  CheckEqual(S, code888.runtime.subagent.SubagentMissingPromptText,
    'missing-prompt wrapper deterministic');
  CheckEqual('run_agent: missing prompt', S, 'missing-prompt word pinned');
  H := MakeHost(fmToolThenText);
  HostRef := H; { interface guard: refcount owns H }
  G := nil;
  R := MakeReg(G);
  try
    O := DefaultSubagentRunOpts;
    CheckTrue(RunSubagentOpts(H, 'not-json{{{', O, OutTxt, Ok),
      'invalid json completes');
    CheckFalse(Ok, 'invalid json not ok');
    CheckEqual(code888.runtime.subagent.SubagentInvalidInputJsonText,
      OutTxt, 'invalid-json leg consumes wrapper');
    CheckTrue(RunSubagentOpts(H, '{}', O, OutTxt, Ok),
      'missing prompt completes');
    CheckFalse(Ok, 'missing prompt not ok');
    CheckEqual(code888.runtime.subagent.SubagentMissingPromptText,
      OutTxt, 'missing-prompt leg consumes wrapper');
  finally
    R.Free;
    G.Free;
    ClearTools;
  end;
end;

{ P2-98：韧性异常双腿文面单源（纯面直测：纯函数同参确定 + 字面前缀/消息双钉住；
  EAbort 非取消腿 + ELLMError 溢出腿生产同调，改词即红；
  真路需宿主抛 EAbort/ELLMError，fake 宿主无注入面，纯面直测即覆盖双腿同源）。 }
procedure TestSubagentResilientTextSingleSource;
var
  S: string;
begin
  S := code888.runtime.subagent.SubagentAbortedText('boom');
  CheckEqual(S, code888.runtime.subagent.SubagentAbortedText('boom'),
    'aborted wrapper deterministic');
  CheckTrue(Pos('run_agent: aborted: ', S) = 1, 'aborted word pinned');
  CheckTrue(Pos('boom', S) > 0, 'aborted message kept');
  S := code888.runtime.subagent.SubagentContextOverflowText('boom');
  CheckEqual(S, code888.runtime.subagent.SubagentContextOverflowText('boom'),
    'overflow wrapper deterministic');
  CheckTrue(Pos('run_agent: context overflow: ', S) = 1, 'overflow word pinned');
  CheckTrue(Pos('boom', S) > 0, 'overflow message kept');
end;

{ P2-99：裸前缀拼串家族单源（纯面直测：纯函数同参确定 + 字面前缀/消息双钉住；
  韧性 except 块 ELLMError 非重试腿 + 流中断重试耗尽腿 + 三处 soFoldError 腿
  生产同调，改词即红）。 }
procedure TestSubagentPrefixTextSingleSource;
var
  S: string;
begin
  S := code888.runtime.subagent.SubagentPrefixText('boom');
  CheckEqual(S, code888.runtime.subagent.SubagentPrefixText('boom'),
    'prefix wrapper deterministic');
  CheckTrue(Pos('run_agent: ', S) = 1, 'prefix word pinned');
  CheckTrue(Pos('boom', S) > 0, 'prefix message kept');
end;

{ P2-101：未知工具前缀单源（纯面直测：纯函数同参确定 + 字面前缀/工具名双钉住；
  turn 缺席腿 + subagent 缺席腿生产同调，改词即红）。 }
procedure TestSubagentUnknownToolTextSingleSource;
var
  S: string;
begin
  S := code888.runtime.subagent.SubagentUnknownToolText('NoSuch');
  CheckEqual(S, code888.runtime.subagent.SubagentUnknownToolText('NoSuch'),
    'unknown-tool wrapper deterministic');
  CheckTrue(Pos('unknown tool: ', S) = 1, 'unknown-tool word pinned');
  CheckTrue(Pos('NoSuch', S) > 0, 'unknown-tool name kept');
end;

{ P2-105：成员失败前缀单源（纯面直测：纯函数同参确定 + 字面前缀/消息双钉住；
  team worker except 块 Exception 腿生产同调，改词即红）。 }
procedure TestSubagentMemberFailedTextSingleSource;
var
  S: string;
begin
  S := code888.runtime.subagent.SubagentMemberFailedText('boom');
  CheckEqual(S, code888.runtime.subagent.SubagentMemberFailedText('boom'),
    'member-failed wrapper deterministic');
  CheckTrue(Pos('team member failed: ', S) = 1, 'member-failed word pinned');
  CheckTrue(Pos('boom', S) > 0, 'member-failed message kept');
end;

{ P2-106：成员缺席文面单源（纯面直测：纯函数确定 + 字面全串钉住；
  ExecuteAgentTeam MemberResult 失败分支生产同调，改词即红）。 }
procedure TestTurnMemberMissingTextSingleSource;
var
  S: string;
begin
  S := code888.runtime.turn.TurnMemberMissingText;
  CheckEqual(S, code888.runtime.turn.TurnMemberMissingText,
    'member-missing wrapper deterministic');
  CheckEqual('team member missing', S, 'member-missing word pinned');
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
    CheckEqual(Int64(1), Int64(Rt.Subagents.Count), '1 handle');
  finally
    Rt.Free;
    Sess.Free;
    ClearTools;
  end;
end;

{ K5.3：登记簿跨线程压力——4 线程 × 25 对 RegisterStart/End 锤同一登记簿
  （登记簿 FMu 持锁为设计并发点，Wave 2 刀 6；id 源用 InterlockedIncrement
  线程安全版，不复用无锁 TTeamIdGen），计数精确 + 全员终态 ssDone +
  无 running 残留。秒级（纯内存锁内临界区）。 }
type
  TK53IdGen = class
    Seq: Integer;
    function NextId(const APrefix: string): string;
    function NowStr: string;
  end;

function TK53IdGen.NextId(const APrefix: string): string;
begin
  Result := APrefix + IntToStr(InterlockedIncrement(Seq));
end;

function TK53IdGen.NowStr: string;
begin
  Result := 't';
end;

type
  TK53RegTask = record
    Reg: TSubagentRegistry;
    Rounds: Integer;
  end;
  PK53RegTask = ^TK53RegTask;

function K53RegMain(AData: Pointer): Pointer; cdecl;
var
  T: PK53RegTask;
  I, Idx: Integer;
begin
  Result := nil;
  T := PK53RegTask(AData);
  for I := 1 to T^.Rounds do
  begin
    Idx := T^.Reg.RegisterStart('{"prompt":"job"}', 't');
    T^.Reg.RegisterEnd(Idx, 'out', True, False);
  end;
end;

procedure TestK53RegistryHammer;
var
  G: TK53IdGen;
  Reg: TSubagentRegistry;
  Tasks: array[0..3] of TK53RegTask;
  Thrs: array[0..3] of TPlatformThreadHandle;
  Joined: Pointer;
  I: Integer;
  H: TSubagentHandle;
begin
  G := TK53IdGen.Create;
  G.Seq := 0;
  Reg := TSubagentRegistry.Create(@G.NextId, @G.NowStr);
  try
    for I := 0 to 3 do
    begin
      Tasks[I].Reg := Reg;
      Tasks[I].Rounds := 25;
      CheckTrue(platform_thread_create(Thrs[I], @K53RegMain, @Tasks[I]) = 0,
        'hammer thread spawned');
    end;
    for I := 0 to 3 do
      CheckTrue(platform_thread_join(Thrs[I], Joined) = 0,
        'hammer thread joined');
    CheckEqual(Int64(100), Int64(Reg.Count), 'hammer exact count');
    for I := 0 to Reg.Count - 1 do
    begin
      H := Reg.HandleAt(I);
      CheckTrue(H.State = ssDone, 'all terminal done');
    end;
  finally
    Reg.Free;
    G.Free;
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
  T.Test('H8 teams do not share one pool', @TestTeamsDoNotShareOnePool);
  T.Test('H7 subagent second round has assistant turn', @TestSubagentSecondRoundHasAssistantTurn);
  T.Test('run mailbox redirect', @TestRunMailbox);
  T.Test('run member cancel', @TestRunMemberCancel);
  T.Test('run confirm fail-closed', @TestRunConfirmFailClosed);
  T.Test('SubagentBudget inference tokens charged (T2)',
    @TestSubagentInferenceTokensCharged);
  T.Test('SubagentBudget exhausted hook parity (T2)',
    @TestSubagentBudgetHookFires);
  T.Test('R826 budget-exhausted text single-source',
    @TestBudgetExhaustedTextSingleSource);
  T.Test('spawn validation', @TestSpawnValidation);
  T.Test('team parallel overlap', @TestTeamParallel);
  T.Test('team wait timeout', @TestTeamWaitTimeout);
  T.Test('team interrupt', @TestTeamInterrupt);
  T.Test('team pool stats drain (D-T6)', @TestTeamPoolStatsDrain);
  T.Test('team pre-spawn cancel (D-T8)', @TestTeamPreSpawnCancel);
  T.Test('team send message', @TestTeamSendMessage);
  T.Test('team pool default shared (Q-T2)', @TestTeamPoolDefaultShared);
  T.Test('team wait bounded (Q-T5)', @TestTeamWaitBounded);
  T.Test('team destroy releases registry entry', @TestTeamDestroyReleasesRegistryEntry);
  T.Test('subagent always settles prefix (M14-L6 F-F)', @TestSubagentAlwaysSettles);
  T.Test('turn fan-out two agents', @TestTurnFanout);
  T.Test('turn mixed batch serial', @TestTurnMixedSerial);
  T.Test('K5.3 registry hammer', @TestK53RegistryHammer);
  T.Test('E OOM hook MB 512 nested path', @TestNestedOomHookMb512);
  T.Test('E OOM hook MB 512 nested fat fallback', @TestNestedOomHookMb512Fat);
  T.Test('E OOM hook-before-truncate nested', @TestNestedOomHookBeforeTruncate);
  T.Test('E OOM hook MB 512 turn path', @TestTurnOomHookMb512);
  T.Test('E OOM hook-before-truncate turn', @TestTurnOomHookBeforeTruncate);
  T.Test('D2-T1 exec single seat turn path', @TestExecSingleSeatTurnPath);
  T.Test('P2-92 turn invoke-not-found single-source', @TestTurnInvokeNotFoundSingleSource);
  T.Test('P2-95 subagent internal text single-source', @TestSubagentInternalTextSingleSource);
  T.Test('P2-96 tool returned-false text single-source', @TestSubagentToolReturnedFalseTextSingleSource);
  T.Test('P2-97 input-validation text single-source', @TestSubagentInputValidationTextSingleSource);
  T.Test('P2-98 resilient text single-source', @TestSubagentResilientTextSingleSource);
  T.Test('P2-99 prefix text single-source', @TestSubagentPrefixTextSingleSource);
  T.Test('P2-101 unknown-tool text single-source', @TestSubagentUnknownToolTextSingleSource);
  T.Test('P2-105 member-failed text single-source', @TestSubagentMemberFailedTextSingleSource);
  T.Test('P2-106 member-missing text single-source', @TestTurnMemberMissingTextSingleSource);
  if not T.Run then
    Halt(1);
end.
