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
  nextpas.core.test,
  nextpas.core.text.conv,
  code888.protocol,
  code888.version,
  code888.runtime.workflow,
  code888.runtime.jobs;

var
  T: TTestSuite;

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
  if not T.Run then
    Halt(1);
end.
