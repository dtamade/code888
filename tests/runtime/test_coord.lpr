program test_coord;

{**
 * K9 pure slice gate: single-writer coordinator (admission queue + state
 * machine + foreground deadline + quota) + pure resolution
 * (override>role>persona>parent) + cancel target matrix + background protocol.
 * Zero session/server deps; pure record ops, no IO.
 */}

{$I nextpas.core.settings.inc}

uses
  nextpas.core.thread.init,
  nextpas.core.base,
  nextpas.core.test,
  code888.protocol,
  code888.runtime.coord,
  code888.runtime.jobs;

var
  T: TTestSuite;

procedure TestAdmitQueueState;
var
  C: TSingleWriterCoord;
  R: string;
begin
  C := CoordInit(1, 2);
  CheckTrue(CoordAdmit(C, 'a', 100, 1, R), 'admit a');
  CheckFalse(CoordAdmit(C, 'a', 100, 1, R), 'duplicate rejected');
  CheckFalse(CoordAdmit(C, '', 100, 1, R), 'empty rejected');
  CheckTrue(CoordAdmit(C, 'b', 200, 1, R), 'admit b');
  CheckFalse(CoordAdmit(C, 'c', 300, 1, R), 'queue full rejected');
  CheckEqual(Int64(2), Int64(CoordQueuedCount(C)), 'two queued');
  CheckTrue(CoordStart(C, 'a', R), 'start a');
  CheckFalse(CoordStart(C, 'b', R), 'quota exhausted for b');
  CheckTrue(CoordFinish(C, 'a', True, R), 'finish a ok');
  CheckTrue(CoordStart(C, 'b', R), 'start b after release');
  CheckTrue(CoordFinish(C, 'b', False, R), 'finish b failed');
  CheckEqual('done', CoordStateToStr(csDone), 'done str');
  CheckEqual('failed', CoordStateToStr(csFailed), 'failed str');
end;

procedure TestDeadlineQuota;
var
  C: TSingleWriterCoord;
  E: TCoordEntry;
  R: string;
begin
  C := CoordInit(1, 4);
  CheckTrue(CoordQuotaAvailable(C), 'quota free initially');
  CheckTrue(CoordAdmit(C, 'x', 1000, 1, R), 'admit x');
  CheckTrue(CoordStart(C, 'x', R), 'start x');
  CheckFalse(CoordQuotaAvailable(C), 'quota used');
  E := C.Entries[0];
  CheckFalse(CoordDeadlineExpired(E, 1000), 'at deadline not expired');
  CheckTrue(CoordDeadlineExpired(E, 1001), 'past deadline expired');
end;

procedure TestResolution;
begin
  CheckEqual('o', ResolveSubagentPersona('o', 'r', 'p', 'q'), 'override wins');
  CheckEqual('r', ResolveSubagentPersona('', 'r', 'p', 'q'), 'role second');
  CheckEqual('p', ResolveSubagentPersona('', '', 'p', 'q'), 'persona third');
  CheckEqual('q', ResolveSubagentPersona('', '', '', 'q'), 'parent last');
  CheckEqual('', ResolveSubagentPersona('', '', '', ''), 'all empty empty');
end;

procedure TestCancelMatrixBackground;
var
  M: TCancelTargets;
begin
  M := CancelMatrixFor(ctSubagentId);
  CheckTrue(ctSubagentId in M, 'self only has self');
  CheckFalse(ctParentSession in M, 'self lacks parent');
  M := CancelMatrixFor(ctParentPromptId);
  CheckTrue((ctSubagentId in M) and (ctParentPromptId in M), 'prompt fans out');
  M := CancelMatrixFor(ctWorkflowRunId);
  CheckTrue((ctSubagentId in M) and (ctParentPromptId in M) and
    (ctParentSession in M) and (ctWorkflowRunId in M), 'workflow widest');
  CheckEqual('SubagentId', CancelTargetToStr(ctSubagentId), 'str subagent');
  CheckEqual('WorkflowRunId', CancelTargetToStr(ctWorkflowRunId), 'str workflow');
  CheckTrue(Pos('started in background',
    CoordBackgroundStartedText('job1')) > 0, 'started text');
  CheckTrue(Pos('job1', CoordBackgroundFinishedText('job1', True)) > 0,
    'finished text names id');
  CheckTrue(Pos('failed',
    CoordBackgroundFinishedText('job1', False)) > 0, 'failed text');
end;

procedure TestCoordStartedDelegates;
begin
  { Audit fix: coord started text delegates to jobs.JobStartedText. }
  CheckEqual(JobStartedText('job1'), CoordBackgroundStartedText('job1'),
    'started delegates single source');
  CheckEqual(JobStartedText('x-9'), CoordBackgroundStartedText('x-9'),
    'started delegates id');
end;

begin
  T := TTestSuite.Create('coord');
  T.Test('admit queue state', @TestAdmitQueueState);
  T.Test('deadline quota', @TestDeadlineQuota);
  T.Test('resolution precedence', @TestResolution);
  T.Test('cancel matrix background', @TestCancelMatrixBackground);
  T.Test('started delegates jobs', @TestCoordStartedDelegates);
  if not T.Run then
    Halt(1);
end.
