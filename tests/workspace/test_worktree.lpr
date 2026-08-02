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

  O := RunIn('/usr/bin/git', ['config', 'user.name', 'code888 Tester'], Result);
  O := RunIn('/usr/bin/git', ['config', 'user.email', 'code888@example.invalid'], Result);
  O := RunIn('/usr/bin/git', ['add', 'seed.txt'], Result);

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
  F: TWorktreeOpFailed;
  C: TFileConflict;
  R: TWorktreeRecovery;
begin
  LC := TWorktreeLifecycle.Create(nil, '/tmp');
  CheckTrue(LC <> nil, 'lifecycle created');
  LC := nil;

  { S3 结构化错误类型可编译 }
  F.Op := 'test'; F.Error := 'err'; F.Recovery := recRetryWithForce;
  SetLength(F.Conflicts, 1);
  C.Path := 'a.txt'; C.ConflictType := 'modify/modify';
  F.Conflicts[0] := C;
  CheckTrue(Length(F.Format) > 0, 'failed format non-empty');

  { recovery 枚举编解码 }
  CheckEqual('retry_with_force', WorktreeRecoveryToStr(recRetryWithForce), 'recovery str');
  CheckTrue(TryStrToWorktreeRecovery('resolve_conflicts', R), 'recovery parse');
  CheckTrue(R = recResolveConflicts, 'recovery value');
end;

{ ── Create + Remove ─────────────────────────────────────────────────────── }

procedure TestCreateWorktree;
var
  RepoDir: string;
  Mgr: IGitManager;
  Repo: IGitRepository;
  LC: TWorktreeLifecycle;
  Id, Path, BaseRef: string;
  Failed: TWorktreeOpFailed;
begin
  RepoDir := MakeFixtureRepo;
  try
    Mgr := NewGitManager;
    Mgr.Initialize;
    Repo := Mgr.OpenRepository(RepoDir);
    LC := TWorktreeLifecycle.Create(Repo, RepoDir);

    CheckTrue(LC.CreateWorktree('feat', '', 'linked', Id, Path, BaseRef, Failed),
      'CreateWorktree succeeds: ' + Failed.Error);
    CheckEqual('feat', Id, 'worktree id = name');
    CheckTrue(Length(Path) > 0, 'path non-empty');
    CheckTrue(DirectoryExists(Path), 'worktree dir exists');
    CheckTrue(Length(BaseRef) = 40, 'base ref is 40-char OID');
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
  Id, Path, BaseRef: string;
  Failed: TWorktreeOpFailed;
begin
  RepoDir := MakeFixtureRepo;
  try
    Mgr := NewGitManager; Mgr.Initialize;
    Repo := Mgr.OpenRepository(RepoDir);
    LC := TWorktreeLifecycle.Create(Repo, RepoDir);
    CheckTrue(LC.CreateWorktree('feat', '', 'auto', Id, Path, BaseRef, Failed),
      'auto materializer works: ' + Failed.Error);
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
  Id, Path, BaseRef: string;
  Failed: TWorktreeOpFailed;
begin
  RepoDir := MakeFixtureRepo;
  try
    Mgr := NewGitManager; Mgr.Initialize;
    Repo := Mgr.OpenRepository(RepoDir);
    LC := TWorktreeLifecycle.Create(Repo, RepoDir);
    CheckTrue(LC.CreateWorktree('feat', '', '', Id, Path, BaseRef, Failed),
      'empty materializer defaults to linked: ' + Failed.Error);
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
  Id, Path, BaseRef: string;
  Failed: TWorktreeOpFailed;
begin
  RepoDir := MakeFixtureRepo;
  try
    Mgr := NewGitManager; Mgr.Initialize;
    Repo := Mgr.OpenRepository(RepoDir);
    LC := TWorktreeLifecycle.Create(Repo, RepoDir);
    CheckTrue(LC.CreateWorktree('feat', '', 'copy', Id, Path, BaseRef, Failed),
      'copy materializer falls back to linked: ' + Failed.Error);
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
  Id, Path, BaseRef: string;
  Failed: TWorktreeOpFailed;
begin
  RepoDir := MakeFixtureRepo;
  try
    Mgr := NewGitManager; Mgr.Initialize;
    Repo := Mgr.OpenRepository(RepoDir);
    LC := TWorktreeLifecycle.Create(Repo, RepoDir);
    CheckFalse(LC.CreateWorktree('feat', '', 'bogus', Id, Path, BaseRef, Failed),
      'unknown materializer fails');
    CheckTrue(Pos('unknown materializer', Failed.Error) > 0, 'error mentions unknown');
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
  Id, Path, BaseRef: string;
  Failed: TWorktreeOpFailed;
begin
  RepoDir := MakeFixtureRepo;
  try
    Mgr := NewGitManager; Mgr.Initialize;
    Repo := Mgr.OpenRepository(RepoDir);
    LC := TWorktreeLifecycle.Create(Repo, RepoDir);
    CheckFalse(LC.CreateWorktree('', '', 'linked', Id, Path, BaseRef, Failed),
      'empty name fails');
    CheckTrue(Pos('name required', Failed.Error) > 0, 'error mentions name');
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
  Id1, Id2, Path1, Path2, BaseRef: string;
  Failed: TWorktreeOpFailed;
begin
  RepoDir := MakeFixtureRepo;
  try
    Mgr := NewGitManager; Mgr.Initialize;
    Repo := Mgr.OpenRepository(RepoDir);
    LC := TWorktreeLifecycle.Create(Repo, RepoDir);

    CheckTrue(LC.CreateWorktree('feat', '', 'linked', Id1, Path1, BaseRef, Failed),
      'first create: ' + Failed.Error);
    CheckEqual('feat', Id1, 'first id');

    { S6 碰撞解析 -> feat-2 }
    CheckTrue(LC.CreateWorktree('feat', '', 'linked', Id2, Path2, BaseRef, Failed),
      'second create with collision: ' + Failed.Error);
    CheckTrue(Pos('feat-2', Id2) > 0, 'collision resolved to feat-2');
    CheckTrue(Path1 <> Path2, 'paths differ');
  finally
    CleanupRepo(RepoDir);
  end;
end;

{ S6 碰撞解析超阈值 -> name-<uuid8> }
procedure TestCreateCollisionOverflow;
var
  RepoDir: string;
  Mgr: IGitManager;
  Repo: IGitRepository;
  LC: TWorktreeLifecycle;
  Id, Path, BaseRef: string;
  Failed: TWorktreeOpFailed;
  I: Integer;
  HasDash: Boolean;
begin
  RepoDir := MakeFixtureRepo;
  try
    Mgr := NewGitManager; Mgr.Initialize;
    Repo := Mgr.OpenRepository(RepoDir);
    LC := TWorktreeLifecycle.Create(Repo, RepoDir);

    { 创建 21 个同名 worktree，第 22 个应走 uuid fallback }
    for I := 1 to 21 do
    begin
      if not LC.CreateWorktree('over', '', 'linked', Id, Path, BaseRef, Failed) then
      begin
        CheckTrue(False, 'create #' + IntToStr(I) + ' failed: ' + Failed.Error);
        Exit;
      end;
    end;
    { 第 22 个 -> over-<uuid8> }
    CheckTrue(LC.CreateWorktree('over', '', 'linked', Id, Path, BaseRef, Failed),
      'overflow create: ' + Failed.Error);
    { Id 应为 over-XXXXXXXX 格式（8 hex chars） }
    HasDash := Pos('over-', Id) > 0;
    CheckTrue(HasDash, 'overflow id has dash');
    CheckTrue(Length(Id) >= 13, 'overflow id has uuid suffix (over-XXXXXXXX)');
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
  Id, Path, BaseRef: string;
  Failed: TWorktreeOpFailed;
begin
  RepoDir := MakeFixtureRepo;
  try
    Mgr := NewGitManager; Mgr.Initialize;
    Repo := Mgr.OpenRepository(RepoDir);
    LC := TWorktreeLifecycle.Create(Repo, RepoDir);

    LC.CreateWorktree('feat', '', 'linked', Id, Path, BaseRef, Failed);
    CheckTrue(DirectoryExists(Path), 'worktree exists before remove');

    CheckTrue(LC.RemoveWorktree(Id, Failed), 'remove succeeds: ' + Failed.Error);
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
  Failed: TWorktreeOpFailed;
begin
  RepoDir := MakeFixtureRepo;
  try
    Mgr := NewGitManager; Mgr.Initialize;
    Repo := Mgr.OpenRepository(RepoDir);
    LC := TWorktreeLifecycle.Create(Repo, RepoDir);

    CheckFalse(LC.RemoveWorktree('', Failed), 'empty id fails');
    CheckTrue(Pos('id required', Failed.Error) > 0, 'error mentions id');
  finally
    CleanupRepo(RepoDir);
  end;
end;

{ S1 安全防护：路径遍历拒绝 }
procedure TestCreatePathTraversalRejected;
var
  RepoDir: string;
  Mgr: IGitManager;
  Repo: IGitRepository;
  LC: TWorktreeLifecycle;
  Id, Path, BaseRef: string;
  Failed: TWorktreeOpFailed;
begin
  RepoDir := MakeFixtureRepo;
  try
    Mgr := NewGitManager; Mgr.Initialize;
    Repo := Mgr.OpenRepository(RepoDir);
    LC := TWorktreeLifecycle.Create(Repo, RepoDir);

    { 名称含路径遍历组件 }
    CheckFalse(LC.CreateWorktree('../../etc', '', 'linked', Id, Path, BaseRef, Failed),
      'path traversal rejected');
    CheckTrue(Pos('escapes', Failed.Error) > 0, 'error mentions escapes');
    CheckTrue(Failed.Recovery = recCheckPermissions, 'recovery = check_permissions');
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
  Id, Path, BaseRef: string;
  Failed: TWorktreeOpFailed;
  B: TBytes;
begin
  RepoDir := MakeFixtureRepo;
  try
    Mgr := NewGitManager; Mgr.Initialize;
    Repo := Mgr.OpenRepository(RepoDir);
    LC := TWorktreeLifecycle.Create(Repo, RepoDir);

    LC.CreateWorktree('feat', '', 'linked', Id, Path, BaseRef, Failed);

    SetLength(B, 5);
    B[0] := Ord('h'); B[1] := Ord('e'); B[2] := Ord('l'); B[3] := Ord('l'); B[4] := Ord('o');
    WriteFile(PathJoin([Path, 'new.txt']), B);
    RunGit(Path, ['add', 'new.txt']);

    CheckTrue(LC.Apply(amCommits, Failed), 'L1 apply succeeds: ' + Failed.Error);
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
  Id, Path, BaseRef: string;
  Failed: TWorktreeOpFailed;
begin
  RepoDir := MakeFixtureRepo;
  try
    Mgr := NewGitManager; Mgr.Initialize;
    Repo := Mgr.OpenRepository(RepoDir);
    LC := TWorktreeLifecycle.Create(Repo, RepoDir);
    LC.CreateWorktree('feat', '', 'linked', Id, Path, BaseRef, Failed);

    CheckFalse(LC.Apply(amPatch, Failed), 'L2 patch not implemented');
    CheckTrue(Pos('not yet implemented', Failed.Error) > 0, 'error mentions not implemented');
  finally
    CleanupRepo(RepoDir);
  end;
end;

{ S3 L3 dirty recovery = recEnableDirty }
procedure TestApplyL3DirtyDisabled;
var
  RepoDir: string;
  Mgr: IGitManager;
  Repo: IGitRepository;
  LC: TWorktreeLifecycle;
  Id, Path, BaseRef: string;
  Failed: TWorktreeOpFailed;
begin
  RepoDir := MakeFixtureRepo;
  try
    Mgr := NewGitManager; Mgr.Initialize;
    Repo := Mgr.OpenRepository(RepoDir);
    LC := TWorktreeLifecycle.Create(Repo, RepoDir);
    LC.CreateWorktree('feat', '', 'linked', Id, Path, BaseRef, Failed);

    CheckFalse(LC.Apply(amDirty, Failed), 'L3 dirty disabled');
    CheckTrue(Pos('disabled', Failed.Error) > 0, 'error mentions disabled');
    CheckTrue(Failed.Recovery = recEnableDirty, 'S3 recovery = enable_dirty');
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
    Mgr := NewGitManager; Mgr.Initialize;
    Repo := Mgr.OpenRepository(RepoDir);
    LC := TWorktreeLifecycle.Create(Repo, RepoDir);

    WS := TWorkspace.Create(LC, @MockAttach);
    try
      GAttachResult := True;
      Ok := WS.Dispatch(MakeAttachCommand(RepoDir));
      CheckTrue(Ok, 'attach');
      CheckTrue(WS.State = wsBoundMain, 'bound_main');

      Ok := WS.Dispatch(MakeCreateWorktreeCommand('feat', '', 'linked'));
      CheckTrue(Ok, 'create worktree');
      CheckTrue(WS.State = wsCreatingWT, 'creating_wt');

      WS.PopEvent(E);
      WS.PopEvent(E);
      Ok := WS.Dispatch(MakeBindWorktreeCommand(E.WorktreeId));
      CheckTrue(Ok, 'bind');
      CheckTrue(WS.State = wsBoundWorktree, 'bound_worktree');
      CheckTrue(Pos('.code888', WS.Root) > 0, 'root in managed dir');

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
  T.Test('create collision overflow (S6 uuid)', @TestCreateCollisionOverflow);
  T.Test('remove worktree', @TestRemoveWorktree);
  T.Test('remove empty id', @TestRemoveEmptyId);
  T.Test('create path traversal rejected (S1)', @TestCreatePathTraversalRejected);
  T.Test('apply L1 commits', @TestApplyL1Commits);
  T.Test('apply L2 patch not impl', @TestApplyL2PatchNotImpl);
  T.Test('apply L3 dirty disabled (S3 recovery)', @TestApplyL3DirtyDisabled);
  T.Test('workspace integration', @TestWorkspaceIntegration);
  if not T.Run then
    Halt(1);
end.
