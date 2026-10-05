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
  code888.runtime.pool,
  code888.runtime.sched,
  code888.runtime.subagent,
  code888.runtime.steer,
  code888.hooks,
  code888.tools,
  code888.tools.base,
  code888.workspace.permission;

var
  T: TTestSuite;

{$I subagent_fake.inc}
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
    CheckEqual('run_agent: cancelled', OutTxt, 'cancel text 0');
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
begin
  PReg := TPoolRegistry.Create;
  try
    SetTeamPoolRegistry(PReg);
    try
      Team := MakeTeam(H, G, R, fmToolThenText, 2);
      HostRef := H; { interface guard: refcount owns H }
      try
        CheckTrue(PReg.FindPool('team:default') <> nil, 'team pool registered');
        Team.Free;
        Team := nil;
        CheckTrue(PReg.FindPool('team:default') = nil, 'destroy releases entry');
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
    CheckTrue(TeamPoolRegistry.FindPool('team:default') <> nil, 'default team via registry');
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
        CheckTrue(PReg.FindPool('team:default') <> nil, 'override team via override');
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
  Rt.Assembly.SetConfirmCallback(@TeamConfirmHandler);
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
  T.Test('run mailbox redirect', @TestRunMailbox);
  T.Test('run member cancel', @TestRunMemberCancel);
  T.Test('run confirm fail-closed', @TestRunConfirmFailClosed);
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
  T.Test('turn fan-out two agents', @TestTurnFanout);
  T.Test('turn mixed batch serial', @TestTurnMixedSerial);
  T.Test('K5.3 registry hammer', @TestK53RegistryHammer);
  if not T.Run then
    Halt(1);
end.
