unit code888.runtime.coord;

{**
 * runtime.coord — K9 subagent coordinator pure slice.
 *
 * Single-writer coordinator: admission queue + state machine + foreground
 * deadline + quota are pure record ops in this unit; threading/session stay
 * with runtime.subagent/jobs/sched (consumed read-only). run_agent semantics
 * (D32: results back into event track) are unchanged.
 * Pure resolution func precedence: override > role > persona > parent.
 * Zero session/server deps (assert via check-modules: only core.base/protocol).
 * Reference ruling: single-writer admission is adopted from grok coordinator
 * bookkeeping; cross-session mailbox is rejected (members belong to one team).
 * Bound semantics: Entries 含终态（done/failed）常驻为有界记账，MaxQueued
 * 实为总量帽（含历史，不自动剪终态；需排队帽语义时调用方先剪终态，后刀补
 * CoordPruneFinished——本轮只钉死语义，零行为改动）。
 */}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  code888.protocol;

type
  TCoordState = (csIdle, csAdmitting, csRunning, csDone, csFailed);

  { Admission entry: queued work item with foreground deadline and quota slot. }
  TCoordEntry = record
    Id: string;
    State: TCoordState;
    DeadlineMs: Int64;
    Quota: Integer;
  end;

  TSingleWriterCoord = record
    Entries: array of TCoordEntry;
    MaxRunning: Integer;
    MaxQueued: Integer;
    Seq: Integer;
  end;

function CoordInit(AMaxRunning, AMaxQueued: Integer): TSingleWriterCoord;
{ Admit: False when id empty, duplicate, or queue cap reached. }
function CoordAdmit(var ACoord: TSingleWriterCoord; const AId: string;
  ADeadlineMs: Int64; AQuota: Integer; out AReason: string): Boolean;
function CoordStart(var ACoord: TSingleWriterCoord; const AId: string;
  out AReason: string): Boolean;
function CoordFinish(var ACoord: TSingleWriterCoord; const AId: string;
  AOk: Boolean; out AReason: string): Boolean;
function CoordRunningCount(const ACoord: TSingleWriterCoord): Integer;
function CoordQueuedCount(const ACoord: TSingleWriterCoord): Integer;
{ Foreground deadline: True when ANowMs is past deadline (expired). }
function CoordDeadlineExpired(const AEntry: TCoordEntry;
  ANowMs: Int64): Boolean;
{ Quota: True when running count is below MaxRunning. }
function CoordQuotaAvailable(const ACoord: TSingleWriterCoord): Boolean;
function CoordStateToStr(AState: TCoordState): string;

{ Pure resolution: first non-empty wins (override > role > persona > parent). }
function ResolveSubagentPersona(const AOverride, ARole, APersona,
  AParent: string): string;

{ Cancel target matrix. }
type
  TCancelTarget = (ctSubagentId, ctParentPromptId, ctParentSession,
    ctWorkflowRunId);
  TCancelTargets = set of TCancelTarget;

function CancelTargetToStr(ATarget: TCancelTarget): string;
function CancelMatrixFor(ATarget: TCancelTarget): TCancelTargets;

{ Background protocol text (single source with jobs.JobStartedText shape;
  coordinator emits the same wire text, no second wording). }
function CoordBackgroundStartedText(const AId: string): string;
function CoordBackgroundFinishedText(const AId: string; AOk: Boolean): string;

implementation

function CoordInit(AMaxRunning, AMaxQueued: Integer): TSingleWriterCoord;
begin
  Result := Default(TSingleWriterCoord);
  if AMaxRunning < 0 then
    AMaxRunning := 0;
  if AMaxQueued < 0 then
    AMaxQueued := 0;
  Result.MaxRunning := AMaxRunning;
  Result.MaxQueued := AMaxQueued;
  Result.Seq := 0;
end;

function FindCoord(var ACoord: TSingleWriterCoord;
  const AId: string): Integer;
var
  I: Integer;
begin
  for I := 0 to High(ACoord.Entries) do
    if ACoord.Entries[I].Id = AId then
      Exit(I);
  Result := -1;
end;

function CoordAdmit(var ACoord: TSingleWriterCoord; const AId: string;
  ADeadlineMs: Int64; AQuota: Integer; out AReason: string): Boolean;
var
  N: Integer;
begin
  if AId = '' then
  begin
    AReason := 'coord admit: empty id rejected';
    Exit(False);
  end;
  if FindCoord(ACoord, AId) >= 0 then
  begin
    AReason := 'coord admit: duplicate id rejected';
    Exit(False);
  end;
  N := Length(ACoord.Entries);
  if N >= ACoord.MaxQueued then
  begin
    AReason := 'coord admit: queue full';
    Exit(False);
  end;
  if AQuota < 0 then
    AQuota := 0;
  SetLength(ACoord.Entries, N + 1);
  ACoord.Entries[N].Id := AId;
  ACoord.Entries[N].State := csAdmitting;
  ACoord.Entries[N].DeadlineMs := ADeadlineMs;
  ACoord.Entries[N].Quota := AQuota;
  Inc(ACoord.Seq);
  AReason := '';
  Result := True;
end;

function CoordStart(var ACoord: TSingleWriterCoord; const AId: string;
  out AReason: string): Boolean;
var
  Idx: Integer;
begin
  Idx := FindCoord(ACoord, AId);
  if Idx < 0 then
  begin
    AReason := 'coord start: unknown id';
    Exit(False);
  end;
  if ACoord.Entries[Idx].State <> csAdmitting then
  begin
    AReason := 'coord start: not admitting';
    Exit(False);
  end;
  if not CoordQuotaAvailable(ACoord) then
  begin
    AReason := 'coord start: quota exhausted';
    Exit(False);
  end;
  ACoord.Entries[Idx].State := csRunning;
  AReason := '';
  Result := True;
end;

function CoordFinish(var ACoord: TSingleWriterCoord; const AId: string;
  AOk: Boolean; out AReason: string): Boolean;
var
  Idx: Integer;
begin
  Idx := FindCoord(ACoord, AId);
  if Idx < 0 then
  begin
    AReason := 'coord finish: unknown id';
    Exit(False);
  end;
  if ACoord.Entries[Idx].State <> csRunning then
  begin
    AReason := 'coord finish: not running';
    Exit(False);
  end;
  if AOk then
    ACoord.Entries[Idx].State := csDone
  else
    ACoord.Entries[Idx].State := csFailed;
  AReason := '';
  Result := True;
end;

function CoordRunningCount(const ACoord: TSingleWriterCoord): Integer;
var
  I: Integer;
begin
  Result := 0;
  for I := 0 to High(ACoord.Entries) do
    if ACoord.Entries[I].State = csRunning then
      Inc(Result);
end;

function CoordQueuedCount(const ACoord: TSingleWriterCoord): Integer;
var
  I: Integer;
begin
  Result := 0;
  for I := 0 to High(ACoord.Entries) do
    if ACoord.Entries[I].State = csAdmitting then
      Inc(Result);
end;

function CoordDeadlineExpired(const AEntry: TCoordEntry;
  ANowMs: Int64): Boolean;
begin
  Result := ANowMs > AEntry.DeadlineMs;
end;

function CoordQuotaAvailable(const ACoord: TSingleWriterCoord): Boolean;
begin
  Result := CoordRunningCount(ACoord) < ACoord.MaxRunning;
end;

function CoordStateToStr(AState: TCoordState): string;
begin
  case AState of
    csIdle: Result := 'idle';
    csAdmitting: Result := 'admitting';
    csRunning: Result := 'running';
    csDone: Result := 'done';
  else
    Result := 'failed';
  end;
end;

function ResolveSubagentPersona(const AOverride, ARole, APersona,
  AParent: string): string;
begin
  if AOverride <> '' then
    Exit(AOverride);
  if ARole <> '' then
    Exit(ARole);
  if APersona <> '' then
    Exit(APersona);
  Result := AParent;
end;

function CancelTargetToStr(ATarget: TCancelTarget): string;
begin
  case ATarget of
    ctSubagentId: Result := 'SubagentId';
    ctParentPromptId: Result := 'ParentPromptId';
    ctParentSession: Result := 'ParentSession';
  else
    Result := 'WorkflowRunId';
  end;
end;

function CancelMatrixFor(ATarget: TCancelTarget): TCancelTargets;
begin
  case ATarget of
    ctSubagentId:
      Result := [ctSubagentId];
    ctParentPromptId:
      Result := [ctSubagentId, ctParentPromptId];
    ctParentSession:
      Result := [ctSubagentId, ctParentPromptId, ctParentSession];
  else
    Result := [ctSubagentId, ctParentPromptId, ctParentSession,
      ctWorkflowRunId];
  end;
end;

function CoordBackgroundStartedText(const AId: string): string;
begin
  Result := 'job ' + AId +
    ' started in background; its result will be delivered automatically';
end;

function CoordBackgroundFinishedText(const AId: string; AOk: Boolean): string;
begin
  if AOk then
    Result := 'job ' + AId + ' finished: done'
  else
    Result := 'job ' + AId + ' finished: failed';
end;

end.
