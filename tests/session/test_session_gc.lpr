program test_session_gc;

{$I nextpas.core.settings.inc}

uses
  nextpas.core.base,
  nextpas.core.test,
  nextpas.core.fs,
  nextpas.core.os.env,
  nextpas.core.time,
  code888.protocol.types,
  code888.session,
  code888.session.index,
  code888.session.gc,
  code888.cli.sessionops;

const
  kDayMs = Int64(86400000);

var
  T: TTestSuite;
  GHome: string;
  GOldHome: string;

function C(const AWKey, AId: string; AUpdatedMs, ABytes: Int64;
  AActive: Boolean): TGcCandidate;
begin
  Result.WorkspaceKey := AWKey;
  Result.Id := AId;
  Result.UpdatedMs := AUpdatedMs;
  Result.Bytes := ABytes;
  Result.Active := AActive;
end;

function Policy(AOlderSec, AMaxBytes: Int64): TGcPolicy;
begin
  Result.OlderThanSec := AOlderSec;
  Result.MaxBytes := AMaxBytes;
end;

function PlanHas(const P: TGcPlan; const AId: string): Boolean;
var
  I: Integer;
begin
  Result := False;
  for I := 0 to High(P.Items) do
    if P.Items[I].Id = AId then
      Exit(True);
end;

procedure SetMetaUpdated(const AHome, AWKey, AId, AValue: string);
var
  M: TSessionMeta;
  P, Err: string;
begin
  if not TryPeekSessionMeta(AHome, AWKey, AId, M, Err) then
    raise Exception.Create('peek failed: ' + Err);
  M.UpdatedAt := AValue;
  P := PathJoin2(SessionPersistPath(AHome, AWKey, AId), 'meta.json');
  WriteFileText(P, MetaToJSON(M));
end;

procedure TestPlanAgeBoundary;
var
  Cands: TGcCandidateArray;
  P: TGcPlan;
  Now: Int64;
begin
  Now := Int64(1000000000000);
  SetLength(Cands, 4);
  Cands[0] := C('w', 'age-exact', Now - 7 * kDayMs, 100, False);
  Cands[1] := C('w', 'age-young', Now - 7 * kDayMs + 1000, 100, False);
  Cands[2] := C('w', 'active-old', Now - 8 * kDayMs, 100, True);
  Cands[3] := C('w', 'unknown-old', 0, 100, False);
  P := PlanSessionGc(Cands, Default(TGcPolicy), Now);
  CheckEqual(0, Length(P.Items), 'zero policy deletes nothing');
  P := PlanSessionGc(Cands, Policy(7 * 86400, 0), Now);
  CheckEqual(1, Length(P.Items), 'exact age boundary deletes exactly one');
  Check(PlanHas(P, 'age-exact'), 'exact boundary selected');
  Check(not PlanHas(P, 'age-young'), 'younger kept');
  Check(not PlanHas(P, 'active-old'), 'active never selected');
  Check(not PlanHas(P, 'unknown-old'), 'unknown age never selected');
  CheckEqual(3, P.Kept, 'kept count');
  CheckEqual(Int64(300), P.RemainingBytes, 'remaining excludes selected');
  CheckEqual('older-than', P.Items[0].Reason, 'age reason');
end;

procedure TestPlanMaxSize;
var
  Cands: TGcCandidateArray;
  P: TGcPlan;
  Now: Int64;
begin
  Now := Int64(2000000000000);
  SetLength(Cands, 4);
  Cands[0] := C('w', 'b', Now - 4 * kDayMs, 100, False);
  Cands[1] := C('w', 'a', Now - 3 * kDayMs, 100, False);
  Cands[2] := C('w', 'd', Now - 2 * kDayMs, 100, False);
  Cands[3] := C('w', 'c', Now - 1 * kDayMs, 100, False);
  P := PlanSessionGc(Cands, Policy(0, 250), Now);
  CheckEqual(2, Length(P.Items), 'cap 250 deletes two');
  Check(PlanHas(P, 'b') and PlanHas(P, 'a'), 'oldest first');
  CheckEqual(Int64(200), P.RemainingBytes, 'remaining <= cap');
  Check(not P.OverCap, 'reachable cap');
  P := PlanSessionGc(Cands, Policy(0, 200), Now);
  CheckEqual(2, Length(P.Items), 'exact cap boundary deletes two');
  P := PlanSessionGc(Cands, Policy(0, 400), Now);
  CheckEqual(0, Length(P.Items), 'no delete when already under cap');

  SetLength(Cands, 2);
  Cands[0] := C('w', 'act', Now - 9 * kDayMs, 100, True);
  Cands[1] := C('w', 'unk', 0, 100, False);
  P := PlanSessionGc(Cands, Policy(0, 50), Now);
  CheckEqual(0, Length(P.Items), 'active+unknown cannot satisfy cap');
  Check(P.OverCap, 'over-cap reported honestly');
  CheckEqual(Int64(200), P.RemainingBytes, 'remaining unchanged');
end;

procedure TestParseUnits;
var
  V: Int64;
begin
  Check(ParseGcDurationSec('7d', V) and (V = 604800), '7d');
  Check(ParseGcDurationSec('24h', V) and (V = 86400), '24h');
  Check(ParseGcDurationSec('30m', V) and (V = 1800), '30m');
  Check(ParseGcDurationSec('90', V) and (V = 90), 'bare seconds');
  Check(not ParseGcDurationSec('0d', V), 'zero rejected');
  Check(not ParseGcDurationSec('10x', V), 'unknown unit rejected');
  Check(not ParseGcDurationSec('', V), 'empty rejected');
  Check(ParseGcSizeBytes('1k', V) and (V = 1024), '1k');
  Check(ParseGcSizeBytes('512m', V) and (V = 512 * 1024 * 1024), '512m');
  Check(ParseGcSizeBytes('1g', V) and (V = Int64(1024) * 1024 * 1024), '1g');
  Check(ParseGcSizeBytes('10kb', V) and (V = 10240), '10kb');
  Check(not ParseGcSizeBytes('0g', V), 'zero size rejected');
  Check(not ParseGcSizeBytes('10q', V), 'unknown size unit rejected');
end;

procedure TestActiveLeaseAndDelete;
var
  Home, WKey, Dir: string;
  S: TSession;
  Cands: TGcCandidateArray;
  P: TGcPlan;
  I: Integer;
  Found: Boolean;
begin
  Home := TempDir('', 'code888-gc-active');
  try
    WKey := EncodeWorkspaceKey('/ws/active');
    S := CreatePersistedSession(Home, '/ws/active', 'act1');
    try
      S.RecordMessage(MakeTextMessage('m', mrUser, 'x'), 'test');
      Dir := SessionPersistPath(Home, WKey, 'act1');
      Check(SessionIsActive(Home, WKey, 'act1'), 'live session is active');
      Check(not DeleteSession(Home, WKey, 'act1'), 'active delete refused');
      Check(IsDir(Dir), 'active dir intact');
      Check(CollectGcCandidates(Home, Cands), 'collect ok');
      CheckEqual(1, Length(Cands), 'one candidate');
      Check(Cands[0].Active, 'candidate marked active');
      Check(Cands[0].Bytes > 0, 'bytes measured');
      P := PlanSessionGc(Cands, Policy(1, 1), UnixNowMs);
      CheckEqual(0, Length(P.Items), 'active never planned');
      for I := 0 to High(P.Items) do
        if P.Items[I].Id = 'act1' then
          Check(False, 'active id in plan');
      Found := Length(FindSessionWorkspaces(Home, 'act1')) > 0;
      Check(Found, 'workspace lookup finds active session');
    finally
      S.Free;
    end;
    Check(not SessionIsActive(Home, WKey, 'act1'), 'lease released on free');
    Check(DeleteSession(Home, WKey, 'act1'), 'delete after release');
    Check(not IsDir(Dir), 'dir gone after delete');
    Check(not DeleteSession(Home, WKey, 'act1'), 'second delete false');
  finally
    RemoveAll(Home);
  end;
end;

procedure TestGcDryRunExecuteAndIndex;
var
  Home, WKey, OldDir, FreshDir, Audit: string;
  S: TSession;
  Cands: TGcCandidateArray;
  P: TGcPlan;
  Deleted, WouldDelete, I: Integer;
  Bytes: Int64;
  Errors: TStringArray;
  Ok: Boolean;
  L: TSessionMetaArray;
  M: TFileInfo;
begin
  Home := TempDir('', 'code888-gc-exec');
  try
    WKey := EncodeWorkspaceKey('/ws/gc');
    S := CreatePersistedSession(Home, '/ws/gc', 'old-a');
    S.RecordMessage(MakeTextMessage('m', mrUser, 'a'), 'test');
    S.Free;
    S := CreatePersistedSession(Home, '/ws/gc', 'old-b');
    S.RecordMessage(MakeTextMessage('m', mrUser, 'b'), 'test');
    S.Free;
    S := CreatePersistedSession(Home, '/ws/gc', 'fresh-c');
    S.RecordMessage(MakeTextMessage('m', mrUser, 'c'), 'test');
    S.Free;
    SetMetaUpdated(Home, WKey, 'old-a', '2020-01-01T00:00:00Z');
    SetMetaUpdated(Home, WKey, 'old-b', '2020-01-02T00:00:00Z');
    OldDir := SessionPersistPath(Home, WKey, 'old-a');
    FreshDir := SessionPersistPath(Home, WKey, 'fresh-c');
    MkdirAll(PathJoin2(OldDir, 'checkpoints'));
    WriteFileText(PathJoin2(PathJoin2(OldDir, 'checkpoints'), 'cp.json'), '{}');
    Check(SessionIndexRebuild(Home, WKey), 'index rebuild');
    CheckEqual(3, Length(SessionIndexList(Home, WKey, True)), 'index has three');

    Check(CollectGcCandidates(Home, Cands), 'collect');
    P := PlanSessionGc(Cands, Policy(7 * 86400, 0), UnixNowMs);
    CheckEqual(2, Length(P.Items), 'two old sessions planned');
    Audit := PathJoin2(PathJoin2(Home, 'sessions'), 'gc-audit.jsonl');
    Check(not FileExists(Audit), 'no audit before execute');
    Ok := ExecuteSessionGc(Home, P, True, Deleted, WouldDelete, Bytes, Errors);
    Check(Ok, 'dry-run ok');
    CheckEqual(0, Deleted, 'dry-run deleted none');
    CheckEqual(2, WouldDelete, 'dry-run would delete two');
    CheckEqual(0, Length(Errors), 'dry-run no errors');
    Check(IsDir(OldDir), 'dry-run old dir intact');
    Check(IsDir(FreshDir), 'dry-run fresh dir intact');
    Check(not FileExists(Audit), 'dry-run no audit');

    Ok := ExecuteSessionGc(Home, P, False, Deleted, WouldDelete, Bytes, Errors);
    Check(Ok, 'execute ok');
    CheckEqual(2, Deleted, 'execute deleted two');
    CheckEqual(0, Length(Errors), 'execute no errors');
    Check(not IsDir(OldDir), 'checkpoints removed with dir');
    Check(IsDir(FreshDir), 'fresh kept');
    Check(FileExists(Audit), 'audit written');
    M := Stat(Audit);
    CheckEqual(Int64($180), Int64(M.Permission and $1FF), 'audit mode 0600');
    L := SessionIndexList(Home, WKey, True);
    CheckEqual(1, Length(L), 'index rebuilt to one after gc');
    CheckEqual('fresh-c', L[0].Id, 'fresh id remains');
    for I := 0 to High(L) do
      if L[I].Id <> 'fresh-c' then
        Check(False, 'deleted id still in index');

    { SessionIndexRemove 单源：删一条、幂等、缺失即 True }
    Check(SessionIndexRemove(Home, WKey, 'ghost'), 'remove missing id true');
  finally
    RemoveAll(Home);
  end;
end;

procedure TestMultiWorkspaceDelete;
var
  Home, A, B, W1, W2: string;
  S: TSession;
  WKeys: TStringArray;
begin
  Home := TempDir('', 'code888-gc-multi');
  try
    W1 := EncodeWorkspaceKey('/ws/one');
    W2 := EncodeWorkspaceKey('/ws/two');
    S := CreatePersistedSession(Home, '/ws/one', 'dup1');
    S.Free;
    S := CreatePersistedSession(Home, '/ws/two', 'dup1');
    S.Free;
    A := SessionPersistPath(Home, W1, 'dup1');
    B := SessionPersistPath(Home, W2, 'dup1');
    WKeys := FindSessionWorkspaces(Home, 'dup1');
    CheckEqual(2, Length(WKeys), 'same id in two workspaces');
    Check(DeleteSession(Home, W1, 'dup1'), 'delete first');
    Check(not IsDir(A), 'first dir gone');
    Check(IsDir(B), 'second dir remains');
    Check(DeleteSession(Home, W2, 'dup1'), 'delete second');
    Check(not IsDir(B), 'second dir gone');
  finally
    RemoveAll(Home);
  end;
end;

procedure TestCliCommands;
var
  Home, WKey: string;
  S: TSession;
  Rc: Integer;
  Dir: string;
begin
  Home := TempDir('', 'code888-gc-cli');
  GOldHome := GetEnv('CODE888_HOME');
  try
    SetEnv('CODE888_HOME', Home);
    WKey := EncodeWorkspaceKey('/ws/cli');
    S := CreatePersistedSession(Home, '/ws/cli', 'cli-old');
    S.Free;
    S := CreatePersistedSession(Home, '/ws/cli', 'cli-fresh');
    S.Free;
    SetMetaUpdated(Home, WKey, 'cli-old', '2020-01-01T00:00:00Z');

    Rc := CliSessionDelete(['cli-old']);
    CheckEqual(1, Rc, 'delete without --yes rc1');
    Check(IsDir(SessionPersistPath(Home, WKey, 'cli-old')), 'delete refusal no mutation');

    Rc := CliSessionGc([]);
    CheckEqual(1, Rc, 'gc without policy rc1');
    Rc := CliSessionGc(['--older-than', '7d']);
    CheckEqual(1, Rc, 'gc without --yes rc1');
    Rc := CliSessionGc(['--dry-run', '--older-than', '7d']);
    CheckEqual(0, Rc, 'gc dry-run rc0');
    Check(IsDir(SessionPersistPath(Home, WKey, 'cli-old')), 'gc dry-run no mutation');
    Rc := CliSessionGc(['--older-than', '7d', '--yes']);
    CheckEqual(0, Rc, 'gc execute rc0');
    Check(not IsDir(SessionPersistPath(Home, WKey, 'cli-old')), 'gc old deleted');
    Check(IsDir(SessionPersistPath(Home, WKey, 'cli-fresh')), 'gc fresh kept');

    Rc := CliSessionDelete(['cli-fresh', '--yes']);
    CheckEqual(0, Rc, 'delete with --yes rc0');
    Check(not IsDir(SessionPersistPath(Home, WKey, 'cli-fresh')), 'delete removed dir');

    Rc := CliSessionDelete(['no-such-session-x', '--yes']);
    CheckEqual(1, Rc, 'delete missing rc1');

    S := CreatePersistedSession(Home, '/ws/cli', 'cli-active');
    try
      Dir := SessionPersistPath(Home, WKey, 'cli-active');
      Rc := CliSessionDelete(['cli-active', '--yes']);
      CheckEqual(2, Rc, 'delete active rc2');
      Check(IsDir(Dir), 'active delete no mutation');
    finally
      S.Free;
    end;

    Rc := CliSessionGc(['--dry-run', '--older-than', '7d', '--bogus']);
    CheckEqual(1, Rc, 'gc unknown option rc1');
  finally
    if GOldHome <> '' then
      SetEnv('CODE888_HOME', GOldHome)
    else
      UnsetEnv('CODE888_HOME');
    RemoveAll(Home);
  end;
end;

begin
  GHome := '';
  GOldHome := '';
  T := TTestSuite.Create('code888.session.gc');
  T.Test('plan age boundary', @TestPlanAgeBoundary);
  T.Test('plan max-size', @TestPlanMaxSize);
  T.Test('parse units', @TestParseUnits);
  T.Test('active lease blocks delete', @TestActiveLeaseAndDelete);
  T.Test('gc dry-run/execute/index', @TestGcDryRunExecuteAndIndex);
  T.Test('multi-workspace delete', @TestMultiWorkspaceDelete);
  T.Test('cli delete/gc', @TestCliCommands);
  if not T.Run then
    Halt(1);
end.
