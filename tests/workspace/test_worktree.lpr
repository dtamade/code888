program test_worktree;

{$I nextpas.core.settings.inc}

uses
  nextpas.core.base,
  nextpas.core.fs,
  nextpas.core.git,
  nextpas.core.git.base,
  nextpas.core.git.intf,
  nextpas.core.process,
  nextpas.core.test,
  code888.workspace,
  code888.workspace.worktree;

var
  T: TTestSuite;
  GFixtureSeq: Integer;

{ RunGit helper: run system git in ADir for setup operations not covered by core }
procedure RunGit(const ADir: string; const AArgs: array of string);
var
  LOut: TProcessOutput;
begin
  LOut := RunIn('/usr/bin/git', AArgs, ADir);
  CheckEqual(0, LOut.ExitCode, 'git ' + AArgs[0] + ': ' + LOut.StdErr);
end;

{ MockAttach handler }
var
  GAttachCallCount: Integer;
  GAttachResult: Boolean;
  GAttachError: string;

function MockAttach(const APath: string; out ARoot: string;
  out AError: string): Boolean;
begin
  Inc(GAttachCallCount);
  ARoot := APath;
  AError := GAttachError;
  Result := GAttachResult;
end;

function MakeFixtureRepo: string;
var
  Mgr: IGitManager;
  Repo: IGitRepository;
  Ext: IGitWorktreeExt;
  B: TBytes;
  O: TProcessOutput;
begin
  Inc(GFixtureSeq);
  Result := PathJoin([GetTempDir, 'code888_wt_' + IntToStr(GFixtureSeq)]);
  if Exists(Result) then RemoveAll(Result);
  MkdirAll(Result, PermDirDefault);
  Mgr := NewGitManager;
  Mgr.Initialize;
  Repo := Mgr.InitRepository(Result, False);

  { seed commit: write file, stage via CLI, commit via core CommitOnHead }
  SetLength(B, 4);
  B[0] := Ord('s'); B[1] := Ord('e'); B[2] := Ord('d'); B[3] := Ord('!');
  WriteFile(PathJoin([Result, 'seed.txt']), B);

  { config + stage via CLI git (core index API not exposed) }
  O := RunIn('/usr/bin/git', ['config', 'user.name', 'code888 Tester'], Result);
  O := RunIn('/usr/bin/git', ['config', 'user.email', 'code888@example.invalid'], Result);
  O := RunIn('/usr/bin/git', ['add', 'seed.txt'], Result);

  { commit via core API (handles unborn HEAD, uses configured signature) }
  Ext := Repo as IGitWorktreeExt;
  Ext.CommitOnHead('seed', 'code888 Tester', 'code888@example.invalid');

  Repo := nil;
end;

procedure CleanupRepo(const APath: string);
begin
  if (APath <> '') and Exists(APath) then
    RemoveAll(APath);
end;

{ ── 类型编译 ────────────────────────────────────────────────────────────── }

procedure TestCompileTypes;
var
  LC: TWorktreeLifecycle;
begin
  { 只测类型可编译（传 nil repo，不调用任何方法） }
  LC := TWorktreeLifecycle.Create(nil, '/tmp');
  CheckTrue(LC <> nil, 'lifecycle created');
  LC := nil;
end;

{ ── Create + Remove ─────────────────────────────────────────────────────── }

procedure TestCreateWorktree;
var
  RepoDir: string;
  Mgr: IGitManager;
  Repo: IGitRepository;
  LC: TWorktreeLifecycle;
  Id, Path, BaseRef, Err: string;
begin
  RepoDir := MakeFixtureRepo;
  try
    Mgr := NewGitManager;
    Mgr.Initialize;
    Repo := Mgr.OpenRepository(RepoDir);
    LC := TWorktreeLifecycle.Create(Repo, RepoDir);

    CheckTrue(LC.CreateWorktree('feat', '', 'linked', Id, Path, BaseRef, Err),
      'CreateWorktree succeeds: ' + Err);
    CheckEqual('feat', Id, 'worktree id = name');
    CheckTrue(Length(Path) > 0, 'path non-empty');
    CheckTrue(DirectoryExists(Path), 'worktree dir exists');
    CheckTrue(Length(BaseRef) = 40, 'base ref is 40-char OID');

    { 托管目录约定 }
    CheckTrue(Pos('.code888/worktrees', Path) > 0, 'managed dir path');
  finally
    CleanupRepo(RepoDir);
  end;
end;

procedure TestCreateAutoMaterializer;
var
  RepoDir: string;
  Mgr: IGitManager;
  Repo: IGitRepository;
  LC: TWorktreeLifecycle;
  Id, Path, BaseRef, Err: string;
begin
  RepoDir := MakeFixtureRepo;
  try
    Mgr := NewGitManager;
    Mgr.Initialize;
    Repo := Mgr.OpenRepository(RepoDir);
    LC := TWorktreeLifecycle.Create(Repo, RepoDir);

    { auto materializer -> linked }
    CheckTrue(LC.CreateWorktree('feat', '', 'auto', Id, Path, BaseRef, Err),
      'auto materializer works: ' + Err);
    CheckEqual('feat', Id, 'id');
  finally
    CleanupRepo(RepoDir);
  end;
end;

procedure TestCreateEmptyMaterializer;
var
  RepoDir: string;
  Mgr: IGitManager;
  Repo: IGitRepository;
  LC: TWorktreeLifecycle;
  Id, Path, BaseRef, Err: string;
begin
  RepoDir := MakeFixtureRepo;
  try
    Mgr := NewGitManager;
    Mgr.Initialize;
    Repo := Mgr.OpenRepository(RepoDir);
    LC := TWorktreeLifecycle.Create(Repo, RepoDir);

    { empty materializer -> auto -> linked }
    CheckTrue(LC.CreateWorktree('feat', '', '', Id, Path, BaseRef, Err),
      'empty materializer defaults to linked: ' + Err);
  finally
    CleanupRepo(RepoDir);
  end;
end;

procedure TestCreateCopyMaterializer;
var
  RepoDir: string;
  Mgr: IGitManager;
  Repo: IGitRepository;
  LC: TWorktreeLifecycle;
  Id, Path, BaseRef, Err: string;
begin
  RepoDir := MakeFixtureRepo;
  try
    Mgr := NewGitManager;
    Mgr.Initialize;
    Repo := Mgr.OpenRepository(RepoDir);
    LC := TWorktreeLifecycle.Create(Repo, RepoDir);

    { copy -> fallback to linked }
    CheckTrue(LC.CreateWorktree('feat', '', 'copy', Id, Path, BaseRef, Err),
      'copy materializer falls back to linked: ' + Err);
  finally
    CleanupRepo(RepoDir);
  end;
end;

procedure TestCreateUnknownMaterializer;
var
  RepoDir: string;
  Mgr: IGitManager;
  Repo: IGitRepository;
  LC: TWorktreeLifecycle;
  Id, Path, BaseRef, Err: string;
begin
  RepoDir := MakeFixtureRepo;
  try
    Mgr := NewGitManager;
    Mgr.Initialize;
    Repo := Mgr.OpenRepository(RepoDir);
    LC := TWorktreeLifecycle.Create(Repo, RepoDir);

    CheckFalse(LC.CreateWorktree('feat', '', 'bogus', Id, Path, BaseRef, Err),
      'unknown materializer fails');
    CheckTrue(Pos('unknown materializer', Err) > 0, 'error mentions unknown');
  finally
    CleanupRepo(RepoDir);
  end;
end;

procedure TestCreateEmptyName;
var
  RepoDir: string;
  Mgr: IGitManager;
  Repo: IGitRepository;
  LC: TWorktreeLifecycle;
  Id, Path, BaseRef, Err: string;
begin
  RepoDir := MakeFixtureRepo;
  try
    Mgr := NewGitManager;
    Mgr.Initialize;
    Repo := Mgr.OpenRepository(RepoDir);
    LC := TWorktreeLifecycle.Create(Repo, RepoDir);

    CheckFalse(LC.CreateWorktree('', '', 'linked', Id, Path, BaseRef, Err),
      'empty name fails');
    CheckTrue(Pos('name required', Err) > 0, 'error mentions name');
  finally
    CleanupRepo(RepoDir);
  end;
end;

procedure TestCreateCollisionResolve;
var
  RepoDir: string;
  Mgr: IGitManager;
  Repo: IGitRepository;
  LC: TWorktreeLifecycle;
  Id1, Id2, Path1, Path2, BaseRef, Err: string;
begin
  RepoDir := MakeFixtureRepo;
  try
    Mgr := NewGitManager;
    Mgr.Initialize;
    Repo := Mgr.OpenRepository(RepoDir);
    LC := TWorktreeLifecycle.Create(Repo, RepoDir);

    CheckTrue(LC.CreateWorktree('feat', '', 'linked', Id1, Path1, BaseRef, Err),
      'first create: ' + Err);
    CheckEqual('feat', Id1, 'first id');

    { 第二次同名 -> 碰撞解析 -> feat-2 }
    CheckTrue(LC.CreateWorktree('feat', '', 'linked', Id2, Path2, BaseRef, Err),
      'second create with collision: ' + Err);
    CheckTrue(Pos('feat-2', Id2) > 0, 'collision resolved to feat-2');
    CheckTrue(Path1 <> Path2, 'paths differ');
  finally
    CleanupRepo(RepoDir);
  end;
end;

procedure TestRemoveWorktree;
var
  RepoDir: string;
  Mgr: IGitManager;
  Repo: IGitRepository;
  LC: TWorktreeLifecycle;
  Id, Path, BaseRef, Err: string;
begin
  RepoDir := MakeFixtureRepo;
  try
    Mgr := NewGitManager;
    Mgr.Initialize;
    Repo := Mgr.OpenRepository(RepoDir);
    LC := TWorktreeLifecycle.Create(Repo, RepoDir);

    LC.CreateWorktree('feat', '', 'linked', Id, Path, BaseRef, Err);
    CheckTrue(DirectoryExists(Path), 'worktree exists before remove');

    CheckTrue(LC.RemoveWorktree(Id, Err), 'remove succeeds: ' + Err);
    CheckFalse(DirectoryExists(Path), 'worktree dir gone after remove');
    CheckEqual('', LC.ActiveName, 'active cleared');
  finally
    CleanupRepo(RepoDir);
  end;
end;

procedure TestRemoveEmptyId;
var
  RepoDir: string;
  Mgr: IGitManager;
  Repo: IGitRepository;
  LC: TWorktreeLifecycle;
  Err: string;
begin
  RepoDir := MakeFixtureRepo;
  try
    Mgr := NewGitManager;
    Mgr.Initialize;
    Repo := Mgr.OpenRepository(RepoDir);
    LC := TWorktreeLifecycle.Create(Repo, RepoDir);

    CheckFalse(LC.RemoveWorktree('', Err), 'empty id fails');
    CheckTrue(Pos('id required', Err) > 0, 'error mentions id');
  finally
    CleanupRepo(RepoDir);
  end;
end;

{ ── Apply ──────────────────────────────────────────────────────────────── }

procedure TestApplyL1Commits;
var
  RepoDir: string;
  Mgr: IGitManager;
  Repo: IGitRepository;
  LC: TWorktreeLifecycle;
  Id, Path, BaseRef, Err: string;
  B: TBytes;
begin
  RepoDir := MakeFixtureRepo;
  try
    Mgr := NewGitManager;
    Mgr.Initialize;
    Repo := Mgr.OpenRepository(RepoDir);
    LC := TWorktreeLifecycle.Create(Repo, RepoDir);

    LC.CreateWorktree('feat', '', 'linked', Id, Path, BaseRef, Err);

    { Write a file in worktree + stage it }
    SetLength(B, 5);
    B[0] := Ord('h'); B[1] := Ord('e'); B[2] := Ord('l'); B[3] := Ord('l'); B[4] := Ord('o');
    WriteFile(PathJoin([Path, 'new.txt']), B);
    RunGit(Path, ['add', 'new.txt']);

    CheckTrue(LC.Apply(amCommits, Err), 'L1 apply succeeds: ' + Err);

    { Verify HEAD has a new commit }
    CheckEqual(2, Length(Repo.HeadCommit.OIDString) div 20, 'OID 40 chars');
    CheckEqual('code888 apply (L1 commits)', Repo.HeadCommit.ShortMessage,
      'commit message');
  finally
    CleanupRepo(RepoDir);
  end;
end;

procedure TestApplyL2PatchNotImpl;
var
  RepoDir: string;
  Mgr: IGitManager;
  Repo: IGitRepository;
  LC: TWorktreeLifecycle;
  Id, Path, BaseRef, Err: string;
begin
  RepoDir := MakeFixtureRepo;
  try
    Mgr := NewGitManager;
    Mgr.Initialize;
    Repo := Mgr.OpenRepository(RepoDir);
    LC := TWorktreeLifecycle.Create(Repo, RepoDir);
    LC.CreateWorktree('feat', '', 'linked', Id, Path, BaseRef, Err);

    CheckFalse(LC.Apply(amPatch, Err), 'L2 patch not implemented');
    CheckTrue(Pos('not yet implemented', Err) > 0, 'error mentions not implemented');
  finally
    CleanupRepo(RepoDir);
  end;
end;

procedure TestApplyL3DirtyDisabled;
var
  RepoDir: string;
  Mgr: IGitManager;
  Repo: IGitRepository;
  LC: TWorktreeLifecycle;
  Id, Path, BaseRef, Err: string;
begin
  RepoDir := MakeFixtureRepo;
  try
    Mgr := NewGitManager;
    Mgr.Initialize;
    Repo := Mgr.OpenRepository(RepoDir);
    LC := TWorktreeLifecycle.Create(Repo, RepoDir);
    LC.CreateWorktree('feat', '', 'linked', Id, Path, BaseRef, Err);

    CheckFalse(LC.Apply(amDirty, Err), 'L3 dirty disabled');
    CheckTrue(Pos('disabled', Err) > 0, 'error mentions disabled');
  finally
    CleanupRepo(RepoDir);
  end;
end;

{ ── 与父编排层对接 ──────────────────────────────────────────────────────── }

procedure TestWorkspaceIntegration;
var
  RepoDir: string;
  Mgr: IGitManager;
  Repo: IGitRepository;
  LC: TWorktreeLifecycle;
  WS: TWorkspace;
  Ok: Boolean;
  E: TWorkspaceEvent;
begin
  RepoDir := MakeFixtureRepo;
  try
    Mgr := NewGitManager;
    Mgr.Initialize;
    Repo := Mgr.OpenRepository(RepoDir);
    LC := TWorktreeLifecycle.Create(Repo, RepoDir);

    { Attach: 用 attach handler 打开仓库 }
    WS := TWorkspace.Create(LC, @MockAttach);
    try
      GAttachResult := True;
      Ok := WS.Dispatch(MakeAttachCommand(RepoDir));
      CheckTrue(Ok, 'attach');
      CheckTrue(WS.State = wsBoundMain, 'bound_main');

      { CreateWorktree }
      Ok := WS.Dispatch(MakeCreateWorktreeCommand('feat', '', 'linked'));
      CheckTrue(Ok, 'create worktree');
      CheckTrue(WS.State = wsCreatingWT, 'creating_wt');

      { pop Attached event first, then WorktreeReady }
      WS.PopEvent(E); { attached }
      WS.PopEvent(E); { worktree ready }
      Ok := WS.Dispatch(MakeBindWorktreeCommand(E.WorktreeId));
      CheckTrue(Ok, 'bind');
      CheckTrue(WS.State = wsBoundWorktree, 'bound_worktree');
      CheckTrue(Pos('.code888', WS.Root) > 0, 'root in managed dir');

      { Remove }
      Ok := WS.Dispatch(MakeRemoveWorktreeCommand);
      CheckTrue(Ok, 'remove');
      CheckTrue(WS.State = wsBoundMain, 'back to bound_main');
    finally
      WS.Free;
    end;
  finally
    CleanupRepo(RepoDir);
  end;
end;

{ ── 主程序 ─────────────────────────────────────────────────────────────── }

begin
  GFixtureSeq := 0;
  GAttachCallCount := 0;
  GAttachResult := True;
  GAttachError := '';
  T := TTestSuite.Create('code888.workspace.worktree');
  T.Test('compile types', @TestCompileTypes);
  T.Test('create worktree', @TestCreateWorktree);
  T.Test('create auto materializer', @TestCreateAutoMaterializer);
  T.Test('create empty materializer', @TestCreateEmptyMaterializer);
  T.Test('create copy materializer', @TestCreateCopyMaterializer);
  T.Test('create unknown materializer', @TestCreateUnknownMaterializer);
  T.Test('create empty name', @TestCreateEmptyName);
  T.Test('create collision resolve', @TestCreateCollisionResolve);
  T.Test('remove worktree', @TestRemoveWorktree);
  T.Test('remove empty id', @TestRemoveEmptyId);
  T.Test('apply L1 commits', @TestApplyL1Commits);
  T.Test('apply L2 patch not impl', @TestApplyL2PatchNotImpl);
  T.Test('apply L3 dirty disabled', @TestApplyL3DirtyDisabled);
  T.Test('workspace integration', @TestWorkspaceIntegration);
  if not T.Run then
    Halt(1);
end.
