program test_workflow;

{**
 * K11 workflow 编排域门测（Wave 4 单刀）。
 * 开关默认关 + 通道 CONTRACT 名 + validate 禁令 + journal
 * record/replay/covers/prune + parallel 预留 + pause/await_user +
 * 三护栏 + jobs journal 认领（D32 不退化）。
 * 对照 grok xai-workflow（借语义，拒 Rhai 引擎；见 ruling）。
 *}

{$I nextpas.core.settings.inc}

uses
  nextpas.core.base,
  nextpas.core.test,
  nextpas.core.fs,
  nextpas.core.path,
  nextpas.core.text.conv,
  nextpas.core.time,
  code888.protocol,
  code888.version,
  code888.session,
  code888.runtime.workflow,
  code888.runtime.workflow.spec,
  code888.runtime.workflow.run,
  code888.runtime.workflow.exec,
  code888.runtime.jobs;

type
  { T-31 假 turn：记录顺序与提示词；可注入失败/取消。 }
  TFakeTurn = class
  public
    Calls: Integer;
    Titles: TStringArray;
    Prompts: TStringArray;
    FailAt: Integer;
    FailErr: string;
    CancelAfter: Integer;
    constructor Create;
    function Turn(const APhaseTitle, APrompt: string; AIndex: Integer;
      out AErr: string): Boolean;
    function Cancelled: Boolean;
  end;

  TSinkLog = class
  public
    Items: TStringArray;
    procedure Add(const APayload: string);
  end;

  { 把 runner 的 journal 载荷落进真实 session 事件轨（与 exec 绑定同形）。 }
  TSessionSink = class
  public
    Sess: TSession;
    procedure Add(const APayload: string);
  end;

var
  T: TTestSuite;

constructor TFakeTurn.Create;
begin
  inherited Create;
  Calls := 0;
  FailAt := -1;
  CancelAfter := -1;
end;

function TFakeTurn.Turn(const APhaseTitle, APrompt: string; AIndex: Integer;
  out AErr: string): Boolean;
var
  N: Integer;
begin
  AErr := '';
  N := Length(Titles);
  SetLength(Titles, N + 1);
  SetLength(Prompts, N + 1);
  Titles[N] := APhaseTitle;
  Prompts[N] := APrompt;
  Inc(Calls);
  if AIndex = FailAt then
  begin
    AErr := FailErr;
    Exit(False);
  end;
  Result := True;
end;

function TFakeTurn.Cancelled: Boolean;
begin
  Result := (CancelAfter >= 0) and (Calls >= CancelAfter);
end;

procedure TSinkLog.Add(const APayload: string);
var
  N: Integer;
begin
  N := Length(Items);
  SetLength(Items, N + 1);
  Items[N] := APayload;
end;

procedure TSessionSink.Add(const APayload: string);
begin
  if Sess = nil then
    Exit;
  Sess.AppendEvent(MakeEvent(Sess.NextId('ev'), '2026-01-01T00:00:00',
    'runtime', EK_WORKFLOW_JOURNAL, TOwnedJson(APayload)));
end;

{ ── T-31 夹具 ── }

function NewWorkDir(const AName: string): string;
begin
  Result := PathJoin(GetTempDir, 'code888-t31-' + AName + '-' +
    IntToStr(GetTickCount64));
  RemoveAll(Result);
  ForceDirectories(Result);
end;

function SpecDirOf(const ARoot: string): string;
begin
  Result := PathJoin(ARoot, '.code888/workflows');
  ForceDirectories(Result);
end;

procedure TestSpecLoad;
var
  Root, P, E: string;
  M: TWorkflowMeta;
begin
  Root := NewWorkDir('load');
  ForceDirectories(SpecDirOf(Root));
  P := WorkflowSpecPath(Root, 'demo');
  WriteFileText(P, '{"name":"demo","description":"two steps","phases":[' +
    '{"title":"gather","detail":"read repo"},{"title":"report"}]}');
  CheckTrue(LoadWorkflowSpec(P, M, E), 'spec load ok');
  CheckEqual('demo', M.Name, 'spec name');
  CheckEqual(Int64(2), Int64(Length(M.Phases)), 'spec phases 2');
  CheckEqual('gather', M.Phases[0].Title, 'spec title 0');
  CheckEqual('read repo', M.Phases[0].Detail, 'spec detail 0');
  CheckEqual('', M.Phases[1].Detail, 'spec detail default empty');
  CheckTrue(LoadWorkflowSpecByName(Root, 'demo', M, P, E), 'by name ok');
  CheckTrue(Pos('.code888/workflows/demo.json', P) > 0, 'spec path joined');
  CheckFalse(LoadWorkflowSpecByName(Root, '../evil', M, P, E),
    'traversal rejected');
  CheckTrue(Pos('plain file stem', E) > 0, 'traversal msg');
  CheckFalse(LoadWorkflowSpecByName(Root, 'missing', M, P, E),
    'missing spec rejected');
  CheckTrue(Pos('not found', E) > 0, 'missing msg');
  RemoveAll(Root);
end;

procedure TestSpecRejects;
var
  Root, P, E, L: string;
  M: TWorkflowMeta;
  I: Integer;
begin
  Root := NewWorkDir('reject');
  ForceDirectories(SpecDirOf(Root));
  P := PathJoin(SpecDirOf(Root), 'x.json');
  WriteFileText(P, '{not json');
  CheckFalse(LoadWorkflowSpec(P, M, E), 'bad json rejected');
  CheckTrue(Pos('invalid JSON', E) > 0, 'bad json msg');
  WriteFileText(P, '[]');
  CheckFalse(LoadWorkflowSpec(P, M, E), 'non-object rejected');
  CheckTrue(Pos('JSON object', E) > 0, 'non-object msg');
  WriteFileText(P, '{"name":"","phases":[{"title":"a"}]}');
  CheckFalse(LoadWorkflowSpec(P, M, E), 'empty name rejected');
  CheckTrue(Pos('non-empty string', E) > 0, 'empty name msg');
  WriteFileText(P, '{"name":"x","bogus":1,"phases":[{"title":"a"}]}');
  CheckFalse(LoadWorkflowSpec(P, M, E), 'unknown top field rejected');
  CheckTrue(Pos('unknown field "bogus"', E) > 0, 'unknown top field msg');
  WriteFileText(P, '{"name":"x","phases":[]}');
  CheckFalse(LoadWorkflowSpec(P, M, E), 'empty phases rejected');
  CheckTrue(Pos('non-empty array', E) > 0, 'empty phases msg');
  WriteFileText(P, '{"name":"x","phases":[{"title":""}]}');
  CheckFalse(LoadWorkflowSpec(P, M, E), 'empty title rejected');
  CheckTrue(Pos('title must be', E) > 0, 'empty title msg');
  WriteFileText(P, '{"name":"x","phases":[{"title":"a","bogus":1}]}');
  CheckFalse(LoadWorkflowSpec(P, M, E), 'unknown phase field rejected');
  CheckTrue(Pos('phase 0 unknown field "bogus"', E) > 0,
    'unknown phase field msg');
  WriteFileText(P, '{"name":"x","phases":[{"title":"run sleep(1)"}]}');
  CheckFalse(LoadWorkflowSpec(P, M, E), 'banned content rejected');
  CheckTrue(Pos('workflow banned', E) > 0, 'banned content msg');
  L := '{"name":"big","phases":[';
  for I := 0 to CODE888_WORKFLOW_MAX_PHASES do
  begin
    if I > 0 then
      L := L + ',';
    L := L + '{"title":"p' + IntToStr(I) + '"}';
  end;
  L := L + ']}';
  WriteFileText(P, L);
  CheckFalse(LoadWorkflowSpec(P, M, E), 'over phase cap rejected');
  CheckTrue(Pos('too many phases', E) > 0, 'over phase cap msg');
  RemoveAll(Root);
end;

procedure TestSpecDiscover;
var
  Root, Dir: string;
  Infos: TWorkflowSpecInfoArray;
begin
  Root := NewWorkDir('discover');
  Dir := SpecDirOf(Root);
  WriteFileText(PathJoin(Dir, 'b.json'),
    '{"name":"b","phases":[{"title":"one"}]}');
  WriteFileText(PathJoin(Dir, 'a.json'),
    '{"name":"a","phases":[{"title":"one"},{"title":"two"}]}');
  WriteFileText(PathJoin(Dir, 'z.json'), '{bad');
  Infos := DiscoverWorkflowSpecs(Root);
  CheckEqual(Int64(3), Int64(Length(Infos)), 'discover 3 specs');
  CheckEqual('a', Infos[0].Name, 'sorted a');
  CheckEqual('b', Infos[1].Name, 'sorted b');
  CheckEqual('z', Infos[2].Name, 'sorted z');
  CheckTrue(Infos[0].Valid, 'a valid');
  CheckEqual(Int64(2), Int64(Infos[0].PhaseCount), 'a phases');
  CheckFalse(Infos[2].Valid, 'z invalid');
  CheckTrue(Pos('a phases=2', WorkflowSpecListLine(Infos[0])) = 1,
    'valid list line');
  CheckTrue(Pos('! z.json invalid:', WorkflowSpecListLine(Infos[2])) = 1,
    'invalid list line');
  CheckEqual(Int64(0), Int64(Length(DiscoverWorkflowSpecs(
    PathJoin(Root, 'none')))), 'missing dir empty');
  RemoveAll(Root);
end;

procedure FillDemoMeta(out M: TWorkflowMeta);
begin
  M := Default(TWorkflowMeta);
  M.Name := 'demo';
  SetLength(M.Phases, 2);
  M.Phases[0].Title := 'gather';
  M.Phases[0].Detail := 'read repo';
  M.Phases[1].Title := 'report';
end;

procedure TestRunnerTwoSteps;
var
  M: TWorkflowMeta;
  Fake: TFakeTurn;
  Sink: TSinkLog;
  Runner: TWorkflowRunner;
  R: TWorkflowRunResult;
begin
  FillDemoMeta(M);
  Fake := TFakeTurn.Create;
  Sink := TSinkLog.Create;
  Runner := TWorkflowRunner.Create(M, 0);
  try
    R := Runner.Execute(@Fake.Turn, @Sink.Add, nil);
    CheckTrue(R.Ok, 'run ok');
    CheckEqual(Int64(2), Int64(R.Steps), 'run steps 2');
    CheckEqual(Int64(2), Int64(Fake.Calls), 'turn calls 2');
    CheckEqual(WorkflowPhasePrompt(M, 0), Fake.Prompts[0], 'prompt 0');
    CheckEqual(WorkflowPhasePrompt(M, 1), Fake.Prompts[1], 'prompt 1');
    CheckEqual(Int64(6), Int64(Length(Sink.Items)), 'events 6');
    CheckTrue(Pos('"kind":"run_started"', Sink.Items[0]) > 0, 'ev0 started');
    CheckTrue(Pos('"kind":"Phase"', Sink.Items[1]) > 0, 'ev1 phase');
    CheckTrue(Pos('"kind":"step_finished"', Sink.Items[2]) > 0, 'ev2 step');
    CheckTrue(Pos('"kind":"Phase"', Sink.Items[3]) > 0, 'ev3 phase');
    CheckTrue(Pos('"kind":"step_finished"', Sink.Items[4]) > 0, 'ev4 step');
    CheckTrue(Pos('"kind":"run_finished"', Sink.Items[5]) > 0,
      'ev5 finished');
    CheckEqual(Int64(6), Int64(Runner.Journal.Count), 'journal 6');
  finally
    Runner.Free;
    Sink.Free;
    Fake.Free;
  end;
end;

procedure TestRunnerMaxSteps;
var
  M: TWorkflowMeta;
  Fake: TFakeTurn;
  Sink: TSinkLog;
  Runner: TWorkflowRunner;
  R: TWorkflowRunResult;
  E: string;
begin
  FillDemoMeta(M);
  SetLength(M.Phases, 3);
  M.Phases[2].Title := 'third';
  Fake := TFakeTurn.Create;
  Sink := TSinkLog.Create;
  Runner := TWorkflowRunner.Create(M, 2);
  try
    CheckFalse(Runner.Validate(E), 'over cap invalid');
    CheckTrue(Pos('max_steps', E) > 0, 'over cap msg');
    R := Runner.Execute(@Fake.Turn, @Sink.Add, nil);
    CheckFalse(R.Ok, 'over cap not ok');
    CheckEqual(Int64(0), Int64(Length(Sink.Items)), 'over cap zero events');
    CheckEqual(Int64(0), Int64(Fake.Calls), 'over cap zero calls');
  finally
    Runner.Free;
    Sink.Free;
    Fake.Free;
  end;
end;

procedure TestRunnerPhaseFailure;
var
  M: TWorkflowMeta;
  Fake: TFakeTurn;
  Sink: TSinkLog;
  Runner: TWorkflowRunner;
  R: TWorkflowRunResult;
begin
  FillDemoMeta(M);
  Fake := TFakeTurn.Create;
  Fake.FailAt := 1;
  Fake.FailErr := 'provider exploded';
  Sink := TSinkLog.Create;
  Runner := TWorkflowRunner.Create(M, 0);
  try
    R := Runner.Execute(@Fake.Turn, @Sink.Add, nil);
    CheckFalse(R.Ok, 'failure not ok');
    CheckEqual(Int64(1), Int64(R.FailedIndex), 'failed index 1');
    CheckEqual(Int64(1), Int64(R.Steps), 'steps 1');
    CheckTrue(Pos('provider exploded', R.Error) > 0, 'error text');
    CheckEqual(Int64(6), Int64(Length(Sink.Items)), 'failure events 6');
    CheckTrue(Pos('"kind":"step_finished"', Sink.Items[4]) > 0, 'ev4 step');
    CheckTrue(Pos('ok\":false', Sink.Items[4]) > 0, 'ev4 ok=false');
    CheckTrue(Pos('"kind":"run_failed"', Sink.Items[5]) > 0, 'ev5 failed');
  finally
    Runner.Free;
    Sink.Free;
    Fake.Free;
  end;
end;

procedure TestRunnerCancelled;
var
  M: TWorkflowMeta;
  Fake: TFakeTurn;
  Sink: TSinkLog;
  Runner: TWorkflowRunner;
  R: TWorkflowRunResult;
begin
  FillDemoMeta(M);
  Fake := TFakeTurn.Create;
  Fake.CancelAfter := 1;
  Sink := TSinkLog.Create;
  Runner := TWorkflowRunner.Create(M, 0);
  try
    R := Runner.Execute(@Fake.Turn, @Sink.Add, @Fake.Cancelled);
    CheckFalse(R.Ok, 'cancel not ok');
    CheckTrue(R.Cancelled, 'cancelled flag');
    CheckEqual(Int64(1), Int64(R.Steps), 'cancel steps 1');
    CheckEqual(Int64(1), Int64(Fake.Calls), 'cancel one turn');
    CheckEqual(Int64(4), Int64(Length(Sink.Items)), 'cancel events 4');
    CheckTrue(Pos('"kind":"run_cancelled"', Sink.Items[3]) > 0,
      'ev3 cancelled');
  finally
    Runner.Free;
    Sink.Free;
    Fake.Free;
  end;
end;

procedure TestRunnerCancelMidPhase;
var
  M: TWorkflowMeta;
  Fake: TFakeTurn;
  Sink: TSinkLog;
  Runner: TWorkflowRunner;
  R: TWorkflowRunResult;
begin
  { TUI Esc 在 phase turn 内打断：turn 回报失败 + 取消位已置 → 必须落
    run_cancelled（用户取消不得伪装成 run_failed）。 }
  FillDemoMeta(M);
  Fake := TFakeTurn.Create;
  Fake.FailAt := 0;
  Fake.FailErr := 'turn cancelled';
  Fake.CancelAfter := 1;
  Sink := TSinkLog.Create;
  Runner := TWorkflowRunner.Create(M, 0);
  try
    R := Runner.Execute(@Fake.Turn, @Sink.Add, @Fake.Cancelled);
    CheckFalse(R.Ok, 'mid-phase cancel not ok');
    CheckTrue(R.Cancelled, 'mid-phase cancelled flag');
    CheckEqual(Int64(0), Int64(R.Steps), 'mid-phase cancelled steps');
    CheckEqual(Int64(3), Int64(Length(Sink.Items)),
      'mid-phase cancel events 3');
    CheckTrue(Pos('"kind":"run_cancelled"', Sink.Items[2]) > 0,
      'mid-phase last event cancelled');
    CheckTrue(Pos('run_failed', Sink.Items[2]) = 0,
      'mid-phase no run_failed');
  finally
    Runner.Free;
    Sink.Free;
    Fake.Free;
  end;
end;

procedure TestRunnerNoPhases;
var
  M: TWorkflowMeta;
  Fake: TFakeTurn;
  Sink: TSinkLog;
  Runner: TWorkflowRunner;
  R: TWorkflowRunResult;
  E: string;
begin
  M := Default(TWorkflowMeta);
  M.Name := 'empty';
  Fake := TFakeTurn.Create;
  Sink := TSinkLog.Create;
  Runner := TWorkflowRunner.Create(M, 0);
  try
    CheckFalse(Runner.Validate(E), 'no phases invalid');
    CheckEqual(kWorkflowRunNoPhasesText, E, 'no phases msg');
    R := Runner.Execute(@Fake.Turn, @Sink.Add, nil);
    CheckFalse(R.Ok, 'no phases not ok');
    CheckEqual(Int64(0), Int64(Length(Sink.Items)), 'no phases zero events');
  finally
    Runner.Free;
    Sink.Free;
    Fake.Free;
  end;
end;

procedure TestPhasePrompt;
var
  M: TWorkflowMeta;
begin
  FillDemoMeta(M);
  CheckEqual('Workflow: demo'#10'Phase 1/2: gather'#10#10'read repo',
    WorkflowPhasePrompt(M, 0), 'prompt with detail');
  CheckEqual('Workflow: demo'#10'Phase 2/2: report',
    WorkflowPhasePrompt(M, 1), 'prompt without detail');
  CheckEqual('', WorkflowPhasePrompt(M, 9), 'prompt oob empty');
end;

procedure AppendJournalPayload(ASess: TSession; const AKind, AValue: string);
var
  E: TWorkflowJournalEntry;
begin
  E.Seq := 1;
  E.Kind := AKind;
  E.Value := AValue;
  E.Hash := '';
  ASess.AppendEvent(MakeEvent(ASess.NextId('ev'), '2026-01-01T00:00:00',
    'runtime', EK_WORKFLOW_JOURNAL,
    TOwnedJson(WorkflowJournalToEventPayload(E))));
end;

procedure TestStatusForSession;
var
  Home, Root: string;
  S: TSession;
  M: TWorkflowMeta;
  Fake: TFakeTurn;
  Sink: TSessionSink;
  Runner: TWorkflowRunner;
  R: TWorkflowRunResult;
  St: TWorkflowStatus;
begin
  Home := NewWorkDir('status');
  Root := PathJoin(Home, 'ws');
  ForceDirectories(Root);
  S := OpenOrCreateSession(Home, Root, 'wf-status');
  try
    St := WorkflowStatusForSession(S);
    CheckEqual(kWorkflowStateNone, St.State, 'status none');
    CheckEqual(kWorkflowNoRunsText, WorkflowStatusLine(St), 'status none line');

    FillDemoMeta(M);
    Fake := TFakeTurn.Create;
    Sink := TSessionSink.Create;
    Sink.Sess := S;
    Runner := TWorkflowRunner.Create(M, 0);
    try
      R := Runner.Execute(@Fake.Turn, @Sink.Add, nil);
      CheckTrue(R.Ok, 'status run ok');
    finally
      Runner.Free;
      Sink.Free;
      Fake.Free;
    end;
    St := WorkflowStatusForSession(S);
    CheckEqual(kWorkflowStateFinished, St.State, 'status finished');
    CheckEqual('demo', St.Name, 'status name');
    CheckEqual(Int64(2), Int64(St.Steps), 'status steps');
    CheckEqual(Int64(2), Int64(St.Phases), 'status phases');
    CheckEqual('', St.Error, 'status no error');
    CheckEqual('workflow demo finished steps=2', WorkflowStatusLine(St),
      'status line');

    { 最近一次运行覆盖上一次：失败 run 的终态事件是事实来源。 }
    Fake := TFakeTurn.Create;
    Fake.FailAt := 1;
    Fake.FailErr := 'provider exploded';
    Sink := TSessionSink.Create;
    Sink.Sess := S;
    Runner := TWorkflowRunner.Create(M, 0);
    try
      R := Runner.Execute(@Fake.Turn, @Sink.Add, nil);
      CheckFalse(R.Ok, 'status fail run');
    finally
      Runner.Free;
      Sink.Free;
      Fake.Free;
    end;
    St := WorkflowStatusForSession(S);
    CheckEqual(kWorkflowStateFailed, St.State, 'status failed');
    CheckEqual(Int64(1), Int64(St.Steps), 'status failed steps');
    CheckTrue(Pos('provider exploded', St.Error) > 0, 'status failed error');
    CheckTrue(Pos('workflow demo failed steps=1 error=',
      WorkflowStatusLine(St)) = 1, 'status failed line');

    Fake := TFakeTurn.Create;
    Fake.CancelAfter := 1;
    Sink := TSessionSink.Create;
    Sink.Sess := S;
    Runner := TWorkflowRunner.Create(M, 0);
    try
      R := Runner.Execute(@Fake.Turn, @Sink.Add, @Fake.Cancelled);
      CheckTrue(R.Cancelled, 'status cancel run');
    finally
      Runner.Free;
      Sink.Free;
      Fake.Free;
    end;
    St := WorkflowStatusForSession(S);
    CheckEqual(kWorkflowStateCancelled, St.State, 'status cancelled');
    CheckEqual(Int64(1), Int64(St.Steps), 'status cancelled steps');
  finally
    S.Free;
    RemoveAll(Home);
  end;

  { 终态事件自带 name/steps：run_started 落在事件窗口外也可自证。 }
  Home := NewWorkDir('status-solo');
  Root := PathJoin(Home, 'ws');
  ForceDirectories(Root);
  S := OpenOrCreateSession(Home, Root, 'wf-solo');
  try
    AppendJournalPayload(S, kWorkflowRunFinished,
      '{"name":"solo","steps":3}');
    St := WorkflowStatusForSession(S);
    CheckEqual(kWorkflowStateFinished, St.State, 'solo finished');
    CheckEqual('solo', St.Name, 'solo name');
    CheckEqual(Int64(3), Int64(St.Steps), 'solo steps');
    CheckEqual(Int64(0), Int64(St.Phases), 'solo phases unknown');

    { 命名过滤：后续别的 run 不覆盖指定 name 的历史终态。 }
    AppendJournalPayload(S, kWorkflowRunFailed,
      '{"name":"other","steps":0,"error":"boom"}');
    St := WorkflowStatusForSessionNamed(S, 'solo');
    CheckEqual(kWorkflowStateFinished, St.State, 'named solo still finished');
    CheckEqual('solo', St.Name, 'named solo name');
    St := WorkflowStatusForSession(S);
    CheckEqual(kWorkflowStateFailed, St.State, 'latest overall is other');
    CheckEqual('other', St.Name, 'latest overall name');
  finally
    S.Free;
    RemoveAll(Home);
  end;

  { 只有 run_started + step_finished = 进行中（incomplete）。 }
  Home := NewWorkDir('status-inc');
  Root := PathJoin(Home, 'ws');
  ForceDirectories(Root);
  S := OpenOrCreateSession(Home, Root, 'wf-inc');
  try
    AppendJournalPayload(S, kWorkflowRunStarted,
      '{"name":"demo","phases":2,"max_steps":0}');
    AppendJournalPayload(S, kWorkflowRunStepFinished,
      '{"name":"demo","index":0,"title":"gather","ok":true}');
    St := WorkflowStatusForSession(S);
    CheckEqual(kWorkflowStateIncomplete, St.State, 'incomplete state');
    CheckEqual(Int64(1), Int64(St.Steps), 'incomplete steps');
    CheckEqual(Int64(2), Int64(St.Phases), 'incomplete phases');
  finally
    S.Free;
    RemoveAll(Home);
  end;
end;


procedure TestDefaultOff;
begin
  SetWorkflowEnabled(False);
  CheckFalse(WorkflowEnabled, 'workflow default off');
  SetWorkflowEnabled(True);
  CheckTrue(WorkflowEnabled, 'enable flips on');
  SetWorkflowEnabled(False);
  CheckFalse(WorkflowEnabled, 'back to off');
end;

procedure TestHostKindNames;
var
  K: TWorkflowHostKind;
begin
  CheckEqual('SpawnAgent', WorkflowHostKindToStr(whSpawnAgent), 'spawn name');
  CheckEqual('ReserveAgentCalls', WorkflowHostKindToStr(whReserveAgentCalls), 'reserve name');
  CheckEqual('Phase', WorkflowHostKindToStr(whPhase), 'phase name');
  CheckEqual('Log', WorkflowHostKindToStr(whLog), 'log name');
  CheckEqual('Telemetry', WorkflowHostKindToStr(whTelemetry), 'telemetry name');
  CheckEqual('BudgetQuery', WorkflowHostKindToStr(whBudgetQuery), 'budget name');
  CheckEqual('RenderTemplate', WorkflowHostKindToStr(whRenderTemplate), 'template name');
  CheckEqual('ScratchFile', WorkflowHostKindToStr(whScratchFile), 'scratch name');
  CheckEqual('GitDiffSince', WorkflowHostKindToStr(whGitDiffSince), 'diff name');
  CheckTrue(TryStrToWorkflowHostKind('SpawnAgent', K) and (K = whSpawnAgent), 'roundtrip spawn');
  CheckFalse(TryStrToWorkflowHostKind('Nope', K), 'unknown rejected');
end;

procedure TestValidateBans;
var
  E: string;
  M: TWorkflowMeta;
begin
  CheckFalse(WorkflowValidateScriptText('run eval(x)', E), 'eval banned');
  CheckTrue(Pos('eval', LowerCase(E)) > 0, 'eval msg');
  CheckFalse(WorkflowValidateScriptText('sleep(1)', E), 'sleep banned');
  CheckFalse(WorkflowValidateScriptText('exit()', E), 'exit banned');
  CheckFalse(WorkflowValidateScriptText('t = timestamp()', E), 'timestamp banned');
  CheckFalse(WorkflowValidateScriptText('t = now()', E), 'wall-clock now banned');
  CheckFalse(WorkflowValidateScriptText('t = gettick()', E), 'gettick banned');
  CheckTrue(WorkflowValidateScriptText('phase one: gather facts', E), 'clean passes');
  M := Default(TWorkflowMeta);
  M.Name := 'demo-flow';
  SetLength(M.Phases, 1);
  M.Phases[0].Title := 'gather';
  M.Phases[0].Detail := 'read repo';
  CheckTrue(WorkflowValidateMeta(M, E), 'meta clean');
  M.Phases[0].Detail := 'please sleep(5)';
  CheckFalse(WorkflowValidateMeta(M, E), 'meta detail banned');
  M.Phases[0].Detail := 'read repo';
  M.Name := '';
  CheckFalse(WorkflowValidateMeta(M, E), 'missing name rejected');
end;

procedure TestConstantGuards;
var
  E: string;
  M: TWorkflowMeta;
  I: Integer;
begin
  CheckTrue(CODE888_WORKFLOW_MAX_PHASES = 64, 'phases 64');
  CheckTrue(CODE888_WORKFLOW_MAX_PARALLEL = 8, 'parallel 8');
  CheckTrue(CODE888_WORKFLOW_MAX_HOST_CALLS = 10000, 'host calls 10000');
  M := Default(TWorkflowMeta);
  M.Name := 'big-flow';
  SetLength(M.Phases, CODE888_WORKFLOW_MAX_PHASES + 1);
  for I := 0 to High(M.Phases) do
    M.Phases[I].Title := 'p' + IntToStr(Int64(I));
  CheckFalse(WorkflowValidateMeta(M, E), 'too many phases rejected');
  CheckTrue(Pos('phases', LowerCase(E)) > 0, 'phases msg');
end;

procedure TestJournal;
var
  J: TWorkflowJournal;
  V: string;
  E: TWorkflowJournalEntry;
begin
  J := TWorkflowJournal.Create;
  try
    CheckTrue(J.RecordEntry('Phase', 'gather'), 'record phase');
    CheckTrue(J.RecordEntry('Log', 'note'), 'record log');
    CheckEqual(Int64(2), Int64(J.Count), 'count 2');
    E := J.EntryAt(0);
    CheckEqual(Int64(0), Int64(E.Seq), 'seq 0');
    CheckEqual('Phase', E.Kind, 'kind phase');
    CheckTrue(E.Hash <> '', 'hash set');
    CheckTrue(J.Replay(0, 'Phase', E.Hash, V) and (V = 'gather'), 'replay hit');
    CheckFalse(J.Replay(0, 'Phase', 'deadbeef', V), 'hash mismatch diverges');
    CheckFalse(J.Replay(0, 'Log', E.Hash, V), 'kind mismatch diverges');
    CheckFalse(J.Replay(9, 'Phase', E.Hash, V), 'oob rejected');
    CheckTrue(J.Covers('Phase'), 'covers phase');
    CheckTrue(J.Covers('SpawnAgent'), 'covers spawn');
    CheckTrue(J.Covers('await_user'), 'covers await_user');
    CheckTrue(J.Covers(EK_JOB_STARTED), 'covers job_started');
    CheckTrue(J.Covers(EK_JOB_FINISHED), 'covers job_finished');
    CheckEqual(Int64(1), Int64(J.Prune(1)), 'prune drops 1');
    CheckEqual(Int64(1), Int64(J.Count), 'count 1 after prune');
    E := J.EntryAt(0);
    CheckEqual(Int64(0), Int64(E.Seq), 'seq renumbered');
  finally
    J.Free;
  end;
end;

procedure TestParallelReserve;
var
  M: TWorkflowMeta;
  R: TWorkflowRun;
  Prompts: array of string;
  I: Integer;
begin
  M := Default(TWorkflowMeta);
  M.Name := 'par-flow';
  R := TWorkflowRun.Create(M);
  try
    CheckFalse(R.SpawnAgent('lone prompt'), 'spawn without reserve rejected');
    CheckTrue(R.ReserveAgentCalls(2), 'reserve 2');
    CheckTrue(R.SpawnAgent('first prompt'), 'spawn 1');
    CheckTrue(R.SpawnAgent('second prompt'), 'spawn 2');
    CheckFalse(R.SpawnAgent('third prompt'), 'over reserved rejected');
    CheckEqual(Int64(3), Int64(R.HostCalls), 'reserve+2 spawns = 3 calls');
  finally
    R.Free;
  end;
  R := TWorkflowRun.Create(M);
  try
    SetLength(Prompts, 3);
    Prompts[0] := 'p1 ok';
    Prompts[1] := 'p2 ok';
    Prompts[2] := 'p3 ok';
    CheckTrue(R.ParallelSpawn(Prompts), 'parallel 3 ok');
    CheckEqual(Int64(3), Int64(R.ReservedCalls), 'reserved 3');
    SetLength(Prompts, CODE888_WORKFLOW_MAX_PARALLEL + 1);
    for I := 0 to High(Prompts) do
      Prompts[I] := 'q ok';
    CheckFalse(R.ParallelSpawn(Prompts), 'over parallel cap rejected');
  finally
    R.Free;
  end;
end;

procedure TestPauseAwaitUser;
var
  M: TWorkflowMeta;
  R: TWorkflowRun;
begin
  M := Default(TWorkflowMeta);
  M.Name := 'pause-flow';
  R := TWorkflowRun.Create(M);
  try
    CheckTrue(R.AwaitUser('needs a human'), 'await_user pauses');
    CheckTrue(R.IsPaused, 'paused set');
    CheckEqual('await_user', R.PauseKind, 'pause kind token');
    CheckFalse(R.Log('blocked while paused'), 'host blocked while paused');
    R.Resume;
    CheckFalse(R.IsPaused, 'resumed');
    CheckTrue(R.Log('after resume'), 'host works after resume');
    CheckTrue(R.Journal.Covers('pause'), 'journal covers pause');
  finally
    R.Free;
  end;
end;

{ R706: pause 期间 ReleaseAgentCalls 亦拒（与 Reserve/Log 同 freeze 语义；纯内存零 IO） }
procedure TestPauseBlocksRelease;
var
  M: TWorkflowMeta;
  R: TWorkflowRun;
begin
  M := Default(TWorkflowMeta);
  M.Name := 'pause-rel';
  R := TWorkflowRun.Create(M);
  try
    CheckTrue(R.ReserveAgentCalls(2), 'reserve 2');
    CheckTrue(R.AwaitUser('needs human'), 'paused');
    CheckFalse(R.ReleaseAgentCalls(1), 'release blocked while paused');
    CheckEqual(Int64(2), Int64(R.ReservedCalls), 'reserved unchanged while paused');
    R.Resume;
    CheckTrue(R.ReleaseAgentCalls(1), 'release works after resume');
    CheckEqual(Int64(1), Int64(R.ReservedCalls), 'reserved drops after resume release');
  finally
    R.Free;
  end;
end;

procedure TestHostChannels;
var
  M: TWorkflowMeta;
  R: TWorkflowRun;
  S: string;
begin
  M := Default(TWorkflowMeta);
  M.Name := 'host-flow';
  R := TWorkflowRun.Create(M);
  try
    CheckTrue(R.Phase('gather facts'), 'phase ok');
    CheckTrue(R.Log('note one'), 'log ok');
    CheckTrue(R.Telemetry('t1', '{"k":"v"}'), 'telemetry ok');
    CheckTrue(R.BudgetQuery(S) and (Pos('host_calls', S) > 0), 'budget ok');
    CheckTrue(R.RenderTemplate('tpl', '{"a":"b"}', S) and (S <> ''), 'template ok');
    CheckTrue(R.ScratchFile('n.txt', 'body', S) and (Pos('scratch/', S) = 1), 'scratch ok');
    CheckTrue(R.GitDiffSince('abc123', S) and (Pos('abc123', S) > 0), 'diff ok');
    CheckEqual(Int64(7), Int64(R.HostCalls), 'seven host calls');
  finally
    R.Free;
  end;
end;

procedure TestJobsJournalCompatible;
var
  E: TWorkflowJournalEntry;
begin
  CheckTrue(JobJournalCovers(EK_JOB_STARTED), 'jobs covers started');
  CheckTrue(JobJournalCovers(EK_JOB_FINISHED), 'jobs covers finished');
  CheckFalse(JobJournalCovers('message_appended'), 'jobs ignores chat');
  CheckTrue(WorkflowJournalCoversJobKind(EK_JOB_STARTED), 'workflow认领 started');
  CheckTrue(WorkflowJournalCoversJobKind(EK_JOB_FINISHED), 'workflow认领 finished');
  E := WorkflowJournalEntryFromJob(7, EK_JOB_FINISHED, 'job1', 'done', 'out text');
  CheckEqual(Int64(7), Int64(E.Seq), 'job entry seq');
  CheckEqual(EK_JOB_FINISHED, E.Kind, 'job entry kind');
  CheckTrue(E.Hash = WorkflowHashOf(E.Kind, E.Value), 'job entry hash');
  CheckTrue(WorkflowJournalToEventPayload(E) <> '', 'event payload non-empty');
end;

{ P2-154：workflow 校验文本单源直测（ValidateScript 五腿 + ValidateMeta 三腿生产同调：
  拦截句纯函数确定 + 前缀/整句全串钉住 + 真路八腿等值；改词即八处生产 + 本腿同红） }
procedure TestValidateTextsSingleSource;
var
  E: string;
  M: TWorkflowMeta;
  I: Integer;
begin
  CheckEqual(WorkflowBannedText('eval'), WorkflowBannedText('eval'),
    'banned wrapper deterministic');
  CheckEqual('workflow banned: eval', WorkflowBannedText('eval'), 'ban eval pinned');
  CheckEqual('workflow banned: sleep', WorkflowBannedText('sleep'), 'ban sleep pinned');
  CheckEqual('workflow banned: exit', WorkflowBannedText('exit'), 'ban exit pinned');
  CheckEqual('workflow banned: timestamp', WorkflowBannedText('timestamp'), 'ban timestamp pinned');
  CheckEqual('workflow banned: wall-clock', WorkflowBannedText('wall-clock'), 'ban wallclock pinned');
  CheckEqual('workflow missing name', kWorkflowMissingNameText, 'missing name pinned');
  CheckEqual('workflow too many phases', kWorkflowTooManyPhasesText, 'too many pinned');
  CheckEqual('workflow phase missing title', kWorkflowPhaseMissingTitleText, 'missing title pinned');
  CheckFalse(WorkflowValidateScriptText('run eval(x)', E), 'eval banned');
  CheckEqual(WorkflowBannedText('eval'), E, 'true-path eval equal');
  CheckFalse(WorkflowValidateScriptText('sleep(1)', E), 'sleep banned');
  CheckEqual(WorkflowBannedText('sleep'), E, 'true-path sleep equal');
  CheckFalse(WorkflowValidateScriptText('exit()', E), 'exit banned');
  CheckEqual(WorkflowBannedText('exit'), E, 'true-path exit equal');
  CheckFalse(WorkflowValidateScriptText('t = timestamp()', E), 'timestamp banned');
  CheckEqual(WorkflowBannedText('timestamp'), E, 'true-path timestamp equal');
  CheckFalse(WorkflowValidateScriptText('t = now()', E), 'wallclock banned');
  CheckEqual(WorkflowBannedText('wall-clock'), E, 'true-path wallclock equal');
  M := Default(TWorkflowMeta);
  M.Name := '';
  CheckFalse(WorkflowValidateMeta(M, E), 'missing name rejected');
  CheckEqual(kWorkflowMissingNameText, E, 'true-path missing name equal');
  M.Name := 'big-flow';
  SetLength(M.Phases, CODE888_WORKFLOW_MAX_PHASES + 1);
  for I := 0 to High(M.Phases) do
    M.Phases[I].Title := 'p' + IntToStr(Int64(I));
  CheckFalse(WorkflowValidateMeta(M, E), 'too many rejected');
  CheckEqual(kWorkflowTooManyPhasesText, E, 'true-path too many equal');
  M := Default(TWorkflowMeta);
  M.Name := 't-flow';
  SetLength(M.Phases, 1);
  M.Phases[0].Title := '';
  CheckFalse(WorkflowValidateMeta(M, E), 'missing title rejected');
  CheckEqual(kWorkflowPhaseMissingTitleText, E, 'true-path missing title equal');
end;

begin
  T := TTestSuite.Create('runtime workflow K11');
  T.Test('default off', @TestDefaultOff);
  T.Test('host kind CONTRACT names', @TestHostKindNames);
  T.Test('validate bans eval/sleep/exit/timestamp', @TestValidateBans);
  T.Test('constant guards phase/parallel/host', @TestConstantGuards);
  T.Test('journal record/replay/covers/prune', @TestJournal);
  T.Test('parallel budget reserve', @TestParallelReserve);
  T.Test('pause await_user token', @TestPauseAwaitUser);
  T.Test('R706 pause blocks release', @TestPauseBlocksRelease);
  T.Test('host channels seven', @TestHostChannels);
  T.Test('jobs journal compatible D32', @TestJobsJournalCompatible);
  T.Test('P2-154 validate texts single-source', @TestValidateTextsSingleSource);
  T.Test('T-31 spec load', @TestSpecLoad);
  T.Test('T-31 spec rejects', @TestSpecRejects);
  T.Test('T-31 spec discover sorted', @TestSpecDiscover);
  T.Test('T-31 runner two steps order', @TestRunnerTwoSteps);
  T.Test('T-31 runner max_steps fail-fast', @TestRunnerMaxSteps);
  T.Test('T-31 runner phase failure', @TestRunnerPhaseFailure);
  T.Test('T-31 runner cancelled at boundary', @TestRunnerCancelled);
  T.Test('T-31 runner cancelled mid-phase', @TestRunnerCancelMidPhase);
  T.Test('T-31 runner no phases', @TestRunnerNoPhases);
  T.Test('T-31 phase prompt', @TestPhasePrompt);
  T.Test('T-31 status for session', @TestStatusForSession);
  if not T.Run then
    Halt(1);
end.
