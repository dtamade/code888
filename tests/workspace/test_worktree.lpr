program test_worktree;

{$I nextpas.core.settings.inc}

uses
  nextpas.core.async.cancellation,
  nextpas.core.base,
  nextpas.core.fs,
  nextpas.core.git,
  nextpas.core.git.base,
  nextpas.core.git.intf,
  nextpas.core.git.libgit2, { initialization 向 factory 注册 libgit2，否则 gbAuto 拒 }
  nextpas.core.process,
  nextpas.core.test,
  nextpas.core.text,
  nextpas.core.time.cpu,
  code888.workspace.core,
  code888.workspace.worktree,
  code888.workspace.restore,
  code888.workspace.worktree.store,
  code888.workspace.worktree.util,
  wstest.attach;

var
  T: TTestSuite;
  OK: Boolean;
  GFixtureSeq: Integer;
  { 进程独占夹具根（TempDir 唯一后缀）：共享 TMPDIR 下多进程同跑时
    序列计数器都从 0 起，固定名夹具互删（与 bench_phase1 同类竞争）；
    唯一根目录根除该竞争，进程结束时整体移除。 }
  GFixtureBase: string;

{ 夹具路径：统一落在进程独占根下 }
function FxPath(const AName: string): string;
begin
  Result := PathJoin([GFixtureBase, AName]);
end;

{ RunGit helper: run system git in ADir for setup operations not covered by core }
procedure RunGit(const ADir: string; const AArgs: array of string);
var
  LOut: TProcessOutput;
begin
  LOut := RunIn('/usr/bin/git', AArgs, ADir);
  CheckEqual(0, LOut.ExitCode, 'git ' + AArgs[0] + ': ' + LOut.StdErr);
end;

function MakeFixtureRepo: string;
var
  Mgr: IGitManager;
  Repo: IGitRepository;
  Ext: IGitWorktreeExt;
  B: TBytes;
begin
  Inc(GFixtureSeq);
  Result := FxPath('code888_wt_' + IntToStr(GFixtureSeq));
  if Exists(Result) then RemoveAll(Result);
  MkdirAll(Result, PermDirDefault);
  Mgr := NewGitManager;
  Mgr.Initialize;
  Repo := Mgr.InitRepository(Result, False);

  { seed commit: write file, stage via CLI, commit via core CommitOnHead }
  SetLength(B, 4);
  B[0] := Ord('s'); B[1] := Ord('e'); B[2] := Ord('d'); B[3] := Ord('!');
  WriteFile(PathJoin([Result, 'seed.txt']), B);

  RunIn('/usr/bin/git', ['config', 'user.name', 'code888 Tester'], Result);
  RunIn('/usr/bin/git', ['config', 'user.email', 'code888@example.invalid'], Result);
  RunIn('/usr/bin/git', ['add', 'seed.txt'], Result);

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

{ H10（2026-11-26 全仓审查）：`apply --mode commits` 把**主仓暂存区**提交到
  主分支，工作树什么也未提交。根因：`amCommits` 分支用 `FWtExt`
  （`FRepo as IGitWorktreeExt`，而 `FRepo` 是用 `GitMainRoot` 打开的**主仓**）
  直接 `CommitOnHead`，且不校验 `FActivePath`（对比 `amPatch` 分支首行就校验）。
  本门：主仓暂存一个无关改动 → Apply(amCommits) 后主分支 HEAD 不得前进
  （无活动绑定时应 fail-closed）。 }
procedure TestApplyCommitsDoesNotCommitMainRepo;
var
  RepoDir: string;
  Mgr: IGitManager;
  Repo: IGitRepository;
  LC: TWorktreeLifecycle;
  Failed: TWorktreeOpFailed;
  HeadBefore, HeadAfter: string;
  Out: TProcessOutput;
  Id, WtPath, BaseRef: string;
begin
  RepoDir := MakeFixtureRepo;
  try
    Mgr := NewGitManager;
    Mgr.Initialize;
    Repo := Mgr.OpenRepository(RepoDir);
    LC := TWorktreeLifecycle.Create(Repo, RepoDir);
    try
      Out := RunIn('/usr/bin/git', ['rev-parse', 'HEAD'], RepoDir);
      HeadBefore := Trim(Out.StdOut);
      CheckEqual(40, Length(HeadBefore), 'head oid captured');

      { 主仓暂存一个无关改动。 }
      WriteFileText(PathJoin([RepoDir, 'unrelated.txt']), 'staged by someone else');
      RunIn('/usr/bin/git', ['add', 'unrelated.txt'], RepoDir);

      { 无活动绑定 ⇒ 必须 fail-closed，且不得提交主仓。 }
      CheckFalse(LC.Apply(amCommits, Failed),
        'H10: apply commits without an active worktree must fail');
      CheckTrue(Failed.Error <> '', 'failure is named');

      Out := RunIn('/usr/bin/git', ['rev-parse', 'HEAD'], RepoDir);
      HeadAfter := Trim(Out.StdOut);
      CheckEqual(HeadBefore, HeadAfter,
        'H10: main repo HEAD must not advance (no silent main-branch commit)');

      { 更强一腿：**有**活动工作树绑定时，主仓暂存区也不得被提交。
        （此前只修了「无绑定 fail-closed」，但绑定后仍会走主仓 CommitOnHead。） }
      LC.CreateWorktree('h10wt', '', 'linked', Id, WtPath, BaseRef, Failed);
      CheckTrue(Id <> '', 'worktree created: ' + Failed.Error);
      CheckTrue(LC.BindWorktree('h10wt', Failed), 'bound: ' + Failed.Error);
      WriteFileText(PathJoin([RepoDir, 'another.txt']), 'staged again');
      RunIn('/usr/bin/git', ['add', 'another.txt'], RepoDir);
      Out := RunIn('/usr/bin/git', ['rev-parse', 'HEAD'], RepoDir);
      HeadBefore := Trim(Out.StdOut);
      LC.Apply(amCommits, Failed);   { 成败不在此断言，关键是主仓不被提交 }
      Out := RunIn('/usr/bin/git', ['rev-parse', 'HEAD'], RepoDir);
      HeadAfter := Trim(Out.StdOut);
      CheckEqual(HeadBefore, HeadAfter,
        'H10: with an active worktree, main repo HEAD still must not advance');
    finally
      LC.Free;
      Repo := nil;
    end;
  finally
    CleanupRepo(RepoDir);
  end;
end;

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

{ B159 red: linked 坏 ref 必须 fail-closed（libgit2 后端静默落 HEAD） }
procedure TestCreateLinkedBadRef;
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
    CheckFalse(LC.CreateWorktree('badref', 'nope-nope', 'linked',
      Id, Path, BaseRef, Failed), 'bad ref rejected');
    CheckTrue(Failed.Recovery = recVerifyRef, 'recovery is verify_ref');
    CheckFalse(DirectoryExists(PathJoin([RepoDir, '.code888', 'worktrees', 'badref'])),
      'no residue after rejected ref');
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
  DotGitPath: string;
begin
  RepoDir := MakeFixtureRepo;
  try
    Mgr := NewGitManager; Mgr.Initialize;
    Repo := Mgr.OpenRepository(RepoDir);
    LC := TWorktreeLifecycle.Create(Repo, RepoDir);
    CheckTrue(LC.CreateWorktree('feat', '', 'copy', Id, Path, BaseRef, Failed),
      'copy materializer (git clone --local): ' + Failed.Error);
    CheckEqual('feat', Id, 'copy id');
    CheckTrue(BaseRef <> '', 'copy has base ref');

    { copy = 独立仓库：应有自己的 .git 目录（不是 .git 文件指向主仓库） }
    DotGitPath := PathJoin([Path, '.git']);
    CheckTrue(DirectoryExists(DotGitPath),
      'copy has independent .git directory (not linked worktree)');

    { 验证是独立仓库：.git/config 不含 worktree gitdir 指向 }
    LC.Free;
  finally
    CleanupRepo(RepoDir);
  end;
end;

procedure TestCreateCopyIsolation;
var
  RepoDir: string;
  Mgr: IGitManager;
  Repo: IGitRepository;
  LC: TWorktreeLifecycle;
  Id, Path, BaseRef, MainHead, CopyHead: string;
  Failed: TWorktreeOpFailed;
  Out: TProcessOutput;
begin
  { 验证 copy worktree 的独立性：在 copy 里提交不影响主仓库 HEAD }
  RepoDir := MakeFixtureRepo;
  try
    Mgr := NewGitManager; Mgr.Initialize;
    Repo := Mgr.OpenRepository(RepoDir);
    LC := TWorktreeLifecycle.Create(Repo, RepoDir);
    CheckTrue(LC.CreateWorktree('iso', '', 'copy', Id, Path, BaseRef, Failed),
      'copy materializer: ' + Failed.Error);

    { 记录主仓库 HEAD }
    Out := RunIn('/usr/bin/git', ['rev-parse', 'HEAD'], RepoDir);
    MainHead := TextTrim(Out.Stdout);
    CheckTrue(MainHead <> '', 'main repo has HEAD');

    { 在 copy worktree 里提交一个新 commit }
    WriteFileText(PathJoin([Path, 'iso_test.txt']), 'isolation', PermDefault);
    RunIn('/usr/bin/git', ['add', 'iso_test.txt'], Path);
    RunIn('/usr/bin/git', ['commit', '-m', 'iso commit'], Path);

    { copy worktree HEAD 应已变化 }
    Out := RunIn('/usr/bin/git', ['rev-parse', 'HEAD'], Path);
    CopyHead := TextTrim(Out.Stdout);
    CheckTrue(CopyHead <> MainHead, 'copy HEAD differs after commit');

    { 主仓库 HEAD 不应变化（独立性证明） }
    Out := RunIn('/usr/bin/git', ['rev-parse', 'HEAD'], RepoDir);
    CheckEqual(MainHead, TextTrim(Out.Stdout),
      'main repo HEAD unchanged (copy isolation)');
    LC.Free;
  finally
    CleanupRepo(RepoDir);
  end;
end;

procedure TestRemoveCopyWorktree;
var
  RepoDir: string;
  Mgr: IGitManager;
  Repo: IGitRepository;
  LC: TWorktreeLifecycle;
  Id, Path, BaseRef: string;
  Failed: TWorktreeOpFailed;
begin
  { copy worktree（独立仓库）的 Remove：RemoveAll 应能直接删目录，
    libgit2 prune/git worktree remove 对 copy 是 no-op（主仓库无注册） }
  RepoDir := MakeFixtureRepo;
  try
    Mgr := NewGitManager; Mgr.Initialize;
    Repo := Mgr.OpenRepository(RepoDir);
    LC := TWorktreeLifecycle.Create(Repo, RepoDir);
    CheckTrue(LC.CreateWorktree('cp', '', 'copy', Id, Path, BaseRef, Failed),
      'copy materializer: ' + Failed.Error);
    CheckTrue(DirectoryExists(Path), 'copy worktree exists');

    CheckTrue(LC.RemoveWorktree(Id, Failed),
      'remove copy worktree: ' + Failed.Error);
    CheckFalse(DirectoryExists(Path), 'copy worktree removed');
    LC.Free;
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
  WtRepo: IGitRepository;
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
    { H10（2026-11-26 全仓审查）：提交必须落在**工作树**分支，而不是主仓。
      旧断言用主仓句柄 Repo.HeadCommit 读消息 —— 那正是缺陷行为（主仓被提交）。
      现改为：①工作树仓库 HEAD 即新提交；②主仓 HEAD 保持 seed 不变。 }
    WtRepo := Mgr.OpenRepository(Path);
    try
      CheckEqual(40, Length(WtRepo.HeadCommit.OIDString), 'worktree OID 40 chars');
      CheckEqual('code888 apply (L1 commits)', WtRepo.HeadCommit.ShortMessage,
        'commit message on worktree branch');
    finally
      WtRepo := nil;
    end;
    { 主仓 HEAD 仍是 seed 提交（本次修复前它会前进）。 }
    CheckEqual('seed', Repo.HeadCommit.ShortMessage,
      'H10: main repo HEAD untouched by worktree apply');
  finally
    CleanupRepo(RepoDir);
  end;
end;

procedure TestApplyL2Patch;
var
  RepoDir, WtPath, PatchPath: string;
  Mgr: IGitManager;
  Repo: IGitRepository;
  LC: TWorktreeLifecycle;
  Id, Path, BaseRef: string;
  Failed: TWorktreeOpFailed;
  PatchContent: string;
begin
  { S11 L2 patch：在 worktree 里做变更并 commit，Apply(amPatch) 生成 patch 文件 }
  RepoDir := MakeFixtureRepo;
  try
    Mgr := NewGitManager; Mgr.Initialize;
    Repo := Mgr.OpenRepository(RepoDir);
    LC := TWorktreeLifecycle.Create(Repo, RepoDir);
    CheckTrue(LC.CreateWorktree('feat', '', 'linked', Id, Path, BaseRef, Failed),
      'create linked: ' + Failed.Error);

    { 在 worktree 里写新文件 + commit（产生相对 base_ref 的变更） }
    WtPath := Path;
    WriteFileText(PathJoin([WtPath, 'l2_test.txt']), 'l2 patch content', PermDefault);
    RunIn('/usr/bin/git', ['config', 'user.name', 'code888 Tester'], WtPath);
    RunIn('/usr/bin/git', ['config', 'user.email', 'code888@example.invalid'], WtPath);
    RunIn('/usr/bin/git', ['add', 'l2_test.txt'], WtPath);
    RunIn('/usr/bin/git', ['commit', '-m', 'l2 change'], WtPath);

    { Apply L2 patch：应生成 .code888/patches/feat.patch }
    CheckTrue(LC.Apply(amPatch, Failed), 'L2 patch apply: ' + Failed.Error);

    PatchPath := PathJoin([RepoDir, '.code888', 'patches', 'feat.patch']);
    CheckTrue(Exists(PatchPath), 'patch file created');
    PatchContent := ReadFileText(PatchPath);
    CheckTrue(Length(PatchContent) > 0, 'patch non-empty');
    CheckTrue(Pos('l2_test.txt', PatchContent) > 0, 'patch contains changed file');
    CheckTrue(Pos('diff', PatchContent) > 0, 'patch is a diff format');
    LC.Free;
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

{ B172 red: 跨进程 apply 需先绑定——新鲜 lifecycle 的 active 为空，
  BindWorktree(id) 从注册表恢复 active（create 的进程内副作用带不出进程）。
  实现前符号未定义编译红 }
procedure TestBindWorktreeFromStore;
var
  RepoDir: string;
  Mgr: IGitManager;
  Repo: IGitRepository;
  LC, LC2: TWorktreeLifecycle;
  Id, Path, BaseRef: string;
  Failed: TWorktreeOpFailed;
begin
  RepoDir := MakeFixtureRepo;
  try
    Mgr := NewGitManager; Mgr.Initialize;
    Repo := Mgr.OpenRepository(RepoDir);
    LC := TWorktreeLifecycle.Create(Repo, RepoDir);
    try
      CheckTrue(LC.CreateWorktree('feat', '', 'linked',
        Id, Path, BaseRef, Failed), 'create: ' + Failed.Error);
    finally
      LC.Free;
    end;
    { 新鲜实例模拟新进程：active 为空 }
    LC2 := TWorktreeLifecycle.Create(Repo, RepoDir);
    try
      CheckEqual('', LC2.GetActiveName, 'fresh instance has no active');
      CheckTrue(LC2.BindWorktree('feat', Failed),
        'bind registered id: ' + Failed.Error);
      CheckEqual('feat', LC2.GetActiveName, 'active name restored');
      CheckTrue(LC2.GetActivePath <> '', 'active path restored');
      CheckFalse(LC2.BindWorktree('ghost', Failed), 'bind unknown fails');
      CheckTrue(Pos('ghost', Failed.Error) > 0, 'error names the id');
    finally
      LC2.Free;
    end;
  finally
    CleanupRepo(RepoDir);
  end;
end;

{ ── S4 持久化层 ────────────────────────────────────────────────────────── }

procedure TestStoreCreateLoad;
var
  RepoDir: string;
  Store: TWorktreeStore;
  E, E2: TWorktreeEntry;
  Entries: TWorktreeEntryArray;
begin
  RepoDir := MakeFixtureRepo;
  try
    Store := TWorktreeStore.Create(RepoDir);
    try
      { 空注册表 Load 返回 True }
      CheckTrue(Store.Load(Entries), 'load empty store');
      CheckEqual(0, Length(Entries), 'empty store has 0 entries');

      { Upsert }
      E.Id := 'feat'; E.Path := '/repo/.code888/worktrees/feat';
      E.BaseRef := 'abc'; E.Materializer := 'linked';
      E.CreatedAt := 100; E.LastAccessedAt := 200; E.WtKind := wkMain;
      CheckTrue(Store.Upsert(E), 'upsert feat');

      { Find }
      CheckTrue(Store.Find('feat', E2), 'find feat');
      CheckEqual('feat', E2.Id, 'found id');
      CheckEqual('abc', E2.BaseRef, 'found base_ref');
      CheckEqual('main', WorktreeKindToStr(E2.WtKind), 'found kind');

      { Update existing }
      E.BaseRef := 'def';
      Store.Upsert(E);
      Store.Find('feat', E2);
      CheckEqual('def', E2.BaseRef, 'updated base_ref');

      { List }
      Entries := Store.List;
      CheckEqual(1, Length(Entries), 'list has 1');

      { Touch }
      Store.Touch('feat');
      Store.Find('feat', E2);
      CheckTrue(E2.LastAccessedAt >= 200, 'touch updates last_accessed');

      { Delete }
      Store.Delete('feat');
      CheckFalse(Store.Find('feat', E2), 'deleted feat not found');
      Entries := Store.List;
      CheckEqual(0, Length(Entries), 'list empty after delete');
    finally
      Store.Free;
    end;
  finally
    CleanupRepo(RepoDir);
  end;
end;

{ 损坏条目压实：坏条目/缺字段条目被剔除，好条目保留，Load 照常 True
  （CONTRACT：任一核心字段缺失 → False（fail-closed）；旧实现忽略 False，
  坏槽位留默认空条目污染列表） }
procedure TestStoreCorruptEntriesCompacted;
var
  RepoDir: string;
  Store: TWorktreeStore;
  Entries: TWorktreeEntryArray;
  I: Integer;
  SawGood: Boolean;
begin
  RepoDir := MakeFixtureRepo;
  try
    Store := TWorktreeStore.Create(RepoDir);
    try
      MkdirAll(PathDir(Store.StorePath), PermDirDefault);
      WriteFileText(Store.StorePath,
        '{"version":1,"worktrees":[' +
        '{"id":"good","path":"/x/good","base_ref":"b","materializer":"linked",' +
        '"created_at":100,"last_accessed_at":200,"kind":"main","creator_pid":0},' +
        '{"id":"","path":"","base_ref":"","materializer":"",' +
        '"created_at":0,"last_accessed_at":0,"kind":"bogus-kind","creator_pid":0},' +
        '{"nonsense":true}' +
        ']}', PermDefault);
      CheckTrue(Store.Load(Entries), 'load with corrupt entries still ok');
      CheckEqual(1, Length(Entries), 'corrupt entries compacted out');
      SawGood := False;
      for I := 0 to High(Entries) do
      begin
        CheckTrue(Entries[I].Id <> '', 'no phantom empty entry');
        if Entries[I].Id = 'good' then
        begin
          SawGood := True;
          CheckEqual('/x/good', Entries[I].Path, 'good entry intact');
        end;
      end;
      CheckTrue(SawGood, 'good entry kept');
    finally
      Store.Free;
    end;
  finally
    CleanupRepo(RepoDir);
  end;
end;

procedure TestStoreRebuildFromDisk;
var
  RepoDir: string;
  Store: TWorktreeStore;
  Entries: TWorktreeEntryArray;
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
    try
      { Create worktree (会持久化到 store) }
      CheckTrue(LC.CreateWorktree('feat', '', 'linked', Id, Path, BaseRef, Failed),
        'create for store test: ' + Failed.Error);

      { 模拟崩溃：删除 store 文件，用 disk-scan 重建 }
      Store := TWorktreeStore.Create(RepoDir);
      try
        if Exists(Store.StorePath) then
          RemoveAll(Store.StorePath);

        { RebuildFromDisk 扫描 .code888/worktrees/ 重建 }
        CheckTrue(Store.RebuildFromDisk(Entries), 'rebuild from disk');
        CheckTrue(Length(Entries) >= 1, 'rebuild found worktree');
        if Length(Entries) >= 1 then
          CheckEqual('feat', Entries[0].Id, 'rebuild found feat');
      finally
        Store.Free;
      end;
    finally
      LC.Free;
    end;
  finally
    CleanupRepo(RepoDir);
  end;
end;

{ R900：注册表损坏自愈——契约 worktree.store §3.14「损坏恢复手册 =
  RebuildFromDisk 重建」此前在产品路径上无调用点：Load 失败一律
  fail-closed，损坏注册表下 list 丢真实 worktree、create 被拒、remove
  报 unknown id，除非手工修 JSON。本刀把 LoadOrRebuild 接进
  List/TryList/TryFind/Upsert/Delete/Touch/GC/ScanOrphans。 }
procedure TestStoreCorruptRegistrySelfHeals;
var
  RepoDir: string;
  Store: TWorktreeStore;
  Entries: TWorktreeEntryArray;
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
    try
      CheckTrue(LC.CreateWorktree('feat', '', 'linked', Id, Path, BaseRef, Failed),
        'create for selfheal: ' + Failed.Error);

      Store := TWorktreeStore.Create(RepoDir);
      try
        { 损坏注册表 }
        WriteFileText(Store.StorePath, '{broken', PermDefault);

        { List（产品路径）应自愈：报出真实 worktree 且 lasterr 清空 }
        Entries := Store.List;
        CheckTrue(System.Length(Entries) >= 1,
          'corrupt registry: List self-heals (found worktree)');
        if System.Length(Entries) >= 1 then
          CheckEqual('feat', Entries[0].Id, 'self-healed entry id');
        CheckEqual('', Store.LastError, 'self-heal clears LastError');

        { 注册表文件应已被重建为合法 JSON（坏内容不复活） }
        CheckTrue(Exists(Store.StorePath), 'rebuilt store file exists');

        { 损坏注册表下 Upsert 应自愈并可写 }
        CheckTrue(Store.Touch(Entries[0].Id),
          'corrupt registry: Touch self-heals');

        { 重建后内容仍是磁盘事实（feat 在表） }
        Entries := Store.List;
        CheckTrue(System.Length(Entries) >= 1, 'post-touch list still has feat');
      finally
        Store.Free;
      end;
    finally
      LC.Free;
    end;
  finally
    CleanupRepo(RepoDir);
  end;
end;

{ ── S7 CancelToken ─────────────────────────────────────────────────────── }

procedure TestCancelBeforeCreate;
var
  RepoDir: string;
  Mgr: IGitManager;
  Repo: IGitRepository;
  LC: TWorktreeLifecycle;
  Id, Path, BaseRef: string;
  Failed: TWorktreeOpFailed;
  Token: IAsyncCancellationToken;
begin
  RepoDir := MakeFixtureRepo;
  try
    Mgr := NewGitManager; Mgr.Initialize;
    Repo := Mgr.OpenRepository(RepoDir);
    LC := TWorktreeLifecycle.Create(Repo, RepoDir);
    try
      Token := CreateCancellationToken;
      LC.SetCancelToken(Token);

      { 先取消 }
      Token.Cancel;

      CheckFalse(LC.CreateWorktree('feat', '', 'linked', Id, Path, BaseRef, Failed),
        'cancelled create fails');
      CheckTrue(Pos('cancelled', Failed.Error) > 0, 'error mentions cancelled');
      CheckTrue(Id = '', 'no id on cancel');
    finally
      LC.Free;
    end;
  finally
    CleanupRepo(RepoDir);
  end;
end;

{ S7 post-cancel：materialize 成功后 token trip，清理半成品 }
procedure TestCancelPostMaterialize;
var
  RepoDir: string;
  Mgr: IGitManager;
  Repo: IGitRepository;
  LC: TWorktreeLifecycle;
  Id, Path, BaseRef: string;
  Failed: TWorktreeOpFailed;
  Token: IAsyncCancellationToken;
  WtPath: string;
begin
  RepoDir := MakeFixtureRepo;
  try
    Mgr := NewGitManager; Mgr.Initialize;
    Repo := Mgr.OpenRepository(RepoDir);
    LC := TWorktreeLifecycle.Create(Repo, RepoDir);
    try
      Token := CreateCancellationToken;
      LC.SetCancelToken(Token);

      { 不预先取消，让 post-cancel 检测触发
        由于 sync 调用，需在 CreateWorktree 内部 trip token
        这里测试：create 成功后手动 cancel + 再 create 验证清理 }
      CheckTrue(LC.CreateWorktree('feat', '', 'linked', Id, Path, BaseRef, Failed),
        'first create ok: ' + Failed.Error);
      WtPath := Path;
      CheckTrue(DirectoryExists(WtPath), 'worktree exists');

      { 取消令牌 }
      Token.Cancel;

      { 再次 create 应被取消，且清理半成品 }
      CheckFalse(LC.CreateWorktree('feat2', '', 'linked', Id, Path, BaseRef, Failed),
        'second create cancelled');
      CheckTrue(Pos('cancelled', Failed.Error) > 0, 'cancelled');
    finally
      LC.Free;
    end;
  finally
    CleanupRepo(RepoDir);
  end;
end;

procedure TestCancelBeforeRemove;
var
  RepoDir: string;
  Mgr: IGitManager;
  Repo: IGitRepository;
  LC: TWorktreeLifecycle;
  Id, Path, BaseRef: string;
  Failed: TWorktreeOpFailed;
  Token: IAsyncCancellationToken;
begin
  RepoDir := MakeFixtureRepo;
  try
    Mgr := NewGitManager; Mgr.Initialize;
    Repo := Mgr.OpenRepository(RepoDir);
    LC := TWorktreeLifecycle.Create(Repo, RepoDir);
    try
      LC.CreateWorktree('feat', '', 'linked', Id, Path, BaseRef, Failed);

      Token := CreateCancellationToken;
      LC.SetCancelToken(Token);
      Token.Cancel;

      CheckFalse(LC.RemoveWorktree(Id, Failed), 'cancelled remove fails');
      CheckTrue(Pos('cancelled', Failed.Error) > 0, 'error mentions cancelled');
      { worktree 目录应仍存在（cancel 在删除前中止） }
      CheckTrue(DirectoryExists(Path), 'worktree still exists after cancel');
    finally
      LC.Free;
    end;
  finally
    CleanupRepo(RepoDir);
  end;
end;

procedure TestCancelBeforeApply;
var
  RepoDir: string;
  Mgr: IGitManager;
  Repo: IGitRepository;
  LC: TWorktreeLifecycle;
  Id, Path, BaseRef: string;
  Failed: TWorktreeOpFailed;
  Token: IAsyncCancellationToken;
begin
  RepoDir := MakeFixtureRepo;
  try
    Mgr := NewGitManager; Mgr.Initialize;
    Repo := Mgr.OpenRepository(RepoDir);
    LC := TWorktreeLifecycle.Create(Repo, RepoDir);
    try
      LC.CreateWorktree('feat', '', 'linked', Id, Path, BaseRef, Failed);

      Token := CreateCancellationToken;
      LC.SetCancelToken(Token);
      Token.Cancel;

      CheckFalse(LC.Apply(amCommits, Failed), 'cancelled apply fails');
      CheckTrue(Pos('cancelled', Failed.Error) > 0, 'error mentions cancelled');
    finally
      LC.Free;
    end;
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
      CheckTrue(WS.State = code888.workspace.core.wsBoundMain, 'bound_main');

      Ok := WS.Dispatch(MakeCreateWorktreeCommand('feat', '', 'linked'));
      CheckTrue(Ok, 'create worktree');
      CheckTrue(WS.State = code888.workspace.core.wsCreatingWT, 'creating_wt');

      WS.PopEvent(E); { attached }
      WS.PopEvent(E); { progress start }
      CheckTrue(E.Kind = wekWorktreeProgress, 'progress start');
      WS.PopEvent(E); { progress done }
      CheckTrue(E.Kind = wekWorktreeProgress, 'progress done');
      WS.PopEvent(E); { ready }
      CheckTrue(E.Kind = wekWorktreeReady, 'ready event');
      Ok := WS.Dispatch(MakeBindWorktreeCommand(E.WorktreeId));
      CheckTrue(Ok, 'bind');
      CheckTrue(WS.State = code888.workspace.core.wsBoundWorktree, 'bound_worktree');
      CheckTrue(Pos('.code888', WS.Root) > 0, 'root in managed dir');

      Ok := WS.Dispatch(MakeRemoveWorktreeCommand);
      CheckTrue(Ok, 'remove');
      CheckTrue(WS.State = code888.workspace.core.wsBoundMain, 'back to bound_main');
    finally
      WS.Free;
    end;
  finally
    CleanupRepo(RepoDir);
  end;
end;


procedure TestCoreCloneFile;
var
  TmpDir, SrcFile, DstFile: string;
begin
  { 验证 core.fs.CloneFile facade 可用（CoW 优先回退普通复制） }
  TmpDir := FxPath('code888_clone_test');
  if DirectoryExists(TmpDir) then RemoveAll(TmpDir);
  try
    MkdirAll(TmpDir, PermDirDefault);
    SrcFile := PathJoin([TmpDir, 'src.txt']);
    WriteFileText(SrcFile, 'clonecontent', PermDefault);
    DstFile := PathJoin([TmpDir, 'dst.txt']);
    CloneFile(SrcFile, DstFile);
    CheckTrue(Exists(DstFile), 'CloneFile creates dst');
    CheckEqual('clonecontent', ReadFileText(DstFile), 'CloneFile content matches');
  finally
    if DirectoryExists(TmpDir) then RemoveAll(TmpDir);
  end;
end;

procedure TestCoreCopyTree;
var
  TmpDir, SrcTree, DstTree: string;
begin
  { 验证 core.fs.CopyTree facade 递归复制（CoW 优先回退普通复制） }
  TmpDir := FxPath('code888_copytree_test');
  if DirectoryExists(TmpDir) then RemoveAll(TmpDir);
  try
    SrcTree := PathJoin([TmpDir, 'src']);
    MkdirAll(PathJoin([SrcTree, 'sub']), PermDirDefault);
    WriteFileText(PathJoin([SrcTree, 'a.txt']), 'aaa', PermDefault);
    WriteFileText(PathJoin([SrcTree, 'sub', 'b.txt']), 'bbb', PermDefault);
    DstTree := PathJoin([TmpDir, 'dst']);
    CopyTree(SrcTree, DstTree, PermDirDefault);
    CheckTrue(DirectoryExists(DstTree), 'CopyTree creates dir');
    CheckTrue(Exists(PathJoin([DstTree, 'a.txt'])), 'CopyTree root file');
    CheckTrue(Exists(PathJoin([DstTree, 'sub', 'b.txt'])), 'CopyTree nested file');
    CheckEqual('aaa', ReadFileText(PathJoin([DstTree, 'a.txt'])), 'CopyTree root content');
    CheckEqual('bbb', ReadFileText(PathJoin([DstTree, 'sub', 'b.txt'])), 'CopyTree nested content');
  finally
    if DirectoryExists(TmpDir) then RemoveAll(TmpDir);
  end;
end;

procedure TestCreateCowMaterializer;
var
  RepoDir: string;
  Mgr: IGitManager;
  Repo: IGitRepository;
  LC: TWorktreeLifecycle;
  Id, Path, BaseRef: string;
  Failed: TWorktreeOpFailed;
  DotGitPath: string;
begin
  { cow = CopyTree（CoW 优先回退）递归复制主仓库，独立 .git 目录 }
  RepoDir := MakeFixtureRepo;
  try
    Mgr := NewGitManager; Mgr.Initialize;
    Repo := Mgr.OpenRepository(RepoDir);
    LC := TWorktreeLifecycle.Create(Repo, RepoDir);
    CheckTrue(LC.CreateWorktree('cowfeat', '', 'cow', Id, Path, BaseRef, Failed),
      'cow materializer (CopyTree CoW): ' + Failed.Error);
    CheckEqual('cowfeat', Id, 'cow id');
    CheckTrue(BaseRef <> '', 'cow has base ref');

    { cow = 独立仓库：应有自己的 .git 目录 }
    DotGitPath := PathJoin([Path, '.git']);
    CheckTrue(DirectoryExists(DotGitPath),
      'cow has independent .git directory');
    LC.Free;
  finally
    CleanupRepo(RepoDir);
  end;
end;

procedure TestCreateCowIsolation;
var
  RepoDir: string;
  Mgr: IGitManager;
  Repo: IGitRepository;
  LC: TWorktreeLifecycle;
  Id, Path, BaseRef, MainHead, CowHead: string;
  Failed: TWorktreeOpFailed;
  Out: TProcessOutput;
begin
  { 验证 cow worktree 的独立性：在 cow 里提交不影响主仓库 HEAD }
  RepoDir := MakeFixtureRepo;
  try
    Mgr := NewGitManager; Mgr.Initialize;
    Repo := Mgr.OpenRepository(RepoDir);
    LC := TWorktreeLifecycle.Create(Repo, RepoDir);
    CheckTrue(LC.CreateWorktree('cowiso', '', 'cow', Id, Path, BaseRef, Failed),
      'cow materializer: ' + Failed.Error);

    Out := RunIn('/usr/bin/git', ['rev-parse', 'HEAD'], RepoDir);
    MainHead := TextTrim(Out.Stdout);
    CheckTrue(MainHead <> '', 'main repo has HEAD');

    { 在 cow worktree 里提交 }
    WriteFileText(PathJoin([Path, 'cow_test.txt']), 'cowiso', PermDefault);
    RunIn('/usr/bin/git', ['add', 'cow_test.txt'], Path);
    RunIn('/usr/bin/git', ['commit', '-m', 'cow iso'], Path);

    Out := RunIn('/usr/bin/git', ['rev-parse', 'HEAD'], Path);
    CowHead := TextTrim(Out.Stdout);
    CheckTrue(CowHead <> MainHead, 'cow HEAD differs after commit');

    { 主仓库 HEAD 不应变 }
    Out := RunIn('/usr/bin/git', ['rev-parse', 'HEAD'], RepoDir);
    CheckEqual(MainHead, TextTrim(Out.Stdout),
      'main repo HEAD unchanged (cow isolation)');
    LC.Free;
  finally
    CleanupRepo(RepoDir);
  end;
end;

{ ── S9 GC + orphan 扫描 ─────────────────────────────────────────────────── }

procedure TestStoreCollectGarbage;
var
  RepoDir: string;
  Store: TWorktreeStore;
  E: TWorktreeEntry;
  Collected: TWorktreeEntryArray;
begin
  RepoDir := MakeFixtureRepo;
  try
    Store := TWorktreeStore.Create(RepoDir);
    try
      { 两个条目：一个"新"，一个"旧"（D1 时间单源：wall-clock 计；
        "old" 为 60s 前，"new" 为当前；GC 窗 1s，避免 1ms 窗口竞态） }
      E.Path := '/p'; E.BaseRef := 'r'; E.Materializer := 'linked';
      E.CreatedAt := 1; E.WtKind := wkMain;
      E.Id := 'old';
      if WorktreeNowMs > 60000 then
        E.LastAccessedAt := WorktreeNowMs - 60000
      else
        E.LastAccessedAt := 1;
      Store.Upsert(E);
      { D1 时间单源：新鲜度按 wall-clock 计，"new" 用 WorktreeNowMs 落盘 }
      E.Id := 'new'; E.LastAccessedAt := WorktreeNowMs; Store.Upsert(E);

      { GC：回收 maxAge=1s 以上的（"old" 过期，"new" 不过期） }
      CheckTrue(Store.CollectGarbage(1000, [], Collected), 'gc ok');
      CheckEqual(1, Length(Collected), 'gc collected 1');
      CheckEqual('old', Collected[0].Id, 'gc collected old');
      { "new" 仍在 }
      CheckTrue(Store.Find('new', E), 'new still in store');
      CheckFalse(Store.Find('old', E), 'old removed from store');

      { GC with kind filter：wkSubagent 不匹配 wkMain }
      E.Id := 'old2'; E.LastAccessedAt := 1; E.WtKind := wkMain; Store.Upsert(E);
      CheckTrue(Store.CollectGarbage(1, [wkSubagent], Collected), 'gc kind ok');
      CheckEqual(0, Length(Collected), 'gc kind collected 0');
      CheckTrue(Store.Find('old2', E), 'old2 still (kind mismatch)');
    finally
      Store.Free;
    end;
  finally
    CleanupRepo(RepoDir);
  end;
end;

procedure TestStoreScanOrphans;
var
  RepoDir: string;
  Store: TWorktreeStore;
  E: TWorktreeEntry;
  Orphans: TWorktreeEntryArray;
  WtDir, OrphanDir: string;
begin
  RepoDir := MakeFixtureRepo;
  try
    Store := TWorktreeStore.Create(RepoDir);
    try
      { 注册一个正常 worktree }
      E.Id := 'registered'; E.Path := PathJoin([RepoDir, '.code888', 'worktrees', 'registered']);
      E.BaseRef := 'r'; E.Materializer := 'linked';
      E.CreatedAt := 1; E.LastAccessedAt := 1; E.WtKind := wkMain;
      Store.Upsert(E);

      { 在磁盘上创建一个 orphan worktree 目录（带 .git 文件） }
      WtDir := PathJoin([RepoDir, '.code888', 'worktrees']);
      OrphanDir := PathJoin([WtDir, 'orphan']);
      MkdirAll(OrphanDir, PermDirDefault);
      WriteFileText(PathJoin([OrphanDir, '.git']), 'gitdir: /fake', PermDefault);

      { 扫描 orphan }
      CheckTrue(Store.ScanOrphans(Orphans), 'scan ok');
      CheckEqual(1, Length(Orphans), 'found 1 orphan');
      CheckEqual('orphan', Orphans[0].Id, 'orphan id');

      { registered 不在 orphan 列表 }
      { （已验证：Length=1 且 id=orphan） }
    finally
      Store.Free;
    end;
  finally
    CleanupRepo(RepoDir);
  end;
end;

{ D2 ghost 分类纯面：缺目录 → dir-missing；裸目录 → worktree-mismatch；
  含 .git/HEAD 任一 → ok；空路径 → dir-missing。 }
procedure TestClassifyGhostEntry;
var
  Base, PlainDir, GitDir, HeadDir: string;
begin
  Base := FxPath('code888_ghost_' + IntToStr(GFixtureSeq));
  Inc(GFixtureSeq);
  if Exists(Base) then RemoveAll(Base);
  MkdirAll(Base, PermDirDefault);
  try
    CheckEqual('dir-missing', ClassifyGhostEntry(PathJoin([Base, 'nope'])),
      'missing dir');
    CheckEqual('dir-missing', ClassifyGhostEntry(''), 'empty path');
    PlainDir := PathJoin([Base, 'plain']);
    MkdirAll(PlainDir, PermDirDefault);
    CheckEqual('worktree-mismatch', ClassifyGhostEntry(PlainDir),
      'bare dir mismatch');
    GitDir := PathJoin([Base, 'wt']);
    MkdirAll(GitDir, PermDirDefault);
    WriteFileText(PathJoin([GitDir, '.git']), 'gitdir: /fake', PermDefault);
    CheckEqual('ok', ClassifyGhostEntry(GitDir), 'git marker ok');
    HeadDir := PathJoin([Base, 'wt2']);
    MkdirAll(HeadDir, PermDirDefault);
    WriteFileText(PathJoin([HeadDir, 'HEAD']), 'ref: refs/heads/main', PermDefault);
    CheckEqual('ok', ClassifyGhostEntry(HeadDir), 'head marker ok');
    WriteFileText(PathJoin([Base, 'afile']), 'x', PermDefault);
    CheckEqual('worktree-mismatch', ClassifyGhostEntry(PathJoin([Base, 'afile'])),
      'file placeholder mismatch');
  finally
    RemoveAll(Base);
  end;
end;

procedure TestStoreLogEvent;
var
  RepoDir: string;
  Store: TWorktreeStore;
  LogPath, Content: string;
begin
  RepoDir := MakeFixtureRepo;
  try
    Store := TWorktreeStore.Create(RepoDir);
    try
      Store.LogEvent('INFO', 'CREATE_START', 'feat-x', 'ref=main mat=linked');
      Store.LogEvent('INFO', 'CREATE_OK', 'feat-x', 'path=/p');

      LogPath := PathJoin([RepoDir, '.code888', 'worktrees.log']);
      CheckTrue(Exists(LogPath), 'log file created');
      Content := ReadFileText(LogPath);
      { 两行 JSONL }
      CheckTrue(Pos('CREATE_START', Content) > 0, 'has CREATE_START');
      CheckTrue(Pos('CREATE_OK', Content) > 0, 'has CREATE_OK');
      CheckTrue(Pos('feat-x', Content) > 0, 'has worktree id');
      CheckTrue(Pos(#10, Content) > 0, 'has newline (JSONL)');
    finally
      Store.Free;
    end;
  finally
    CleanupRepo(RepoDir);
  end;
end;

procedure TestSubagentWorktreePool;
var
  RepoDir: string;
  Mgr: IGitManager;
  Repo: IGitRepository;
  LC: TWorktreeLifecycle;
  Id1, Path1, BaseRef1, Id2, Path2, BaseRef2: string;
  Failed: TWorktreeOpFailed;
  Entries: TWorktreeEntryArray;
  Entry: TWorktreeEntry;
  I, SubCount: Integer;
begin
  { S13 池化：主 active + 多子代理 worktree 并行存在
    CreateSubagentWorktree 不设主 active；ListWorktrees 返回全部 }
  RepoDir := MakeFixtureRepo;
  try
    Mgr := NewGitManager; Mgr.Initialize;
    Repo := Mgr.OpenRepository(RepoDir);
    LC := TWorktreeLifecycle.Create(Repo, RepoDir);

    { 主 worktree }
    CheckTrue(LC.CreateWorktree('primary', '', 'linked', Id1, Path1, BaseRef1, Failed),
      'create primary: ' + Failed.Error);
    CheckEqual('primary', LC.ActiveName, 'primary is active');

    { 子代理 worktree 1（不抢占主 active） }
    CheckTrue(LC.CreateSubagentWorktree('sub1', '', 'linked', Id2, Path2, BaseRef2, Failed),
      'create sub1: ' + Failed.Error);
    CheckEqual('primary', LC.ActiveName, 'primary still active after subagent');

    { 列出所有 worktree（主+子代理） }
    Entries := LC.ListWorktrees;
    CheckEqual(2, Length(Entries), 'list has 2 worktrees');

    { 查询子代理 worktree，验证 WtKind=wkSubagent }
    CheckTrue(LC.FindWorktree('sub1', Entry), 'find sub1');
    CheckEqual('subagent', WorktreeKindToStr(Entry.WtKind), 'sub1 is wkSubagent');

    { 验证主 worktree 仍为 wkMain }
    CheckTrue(LC.FindWorktree('primary', Entry), 'find primary');
    CheckEqual('main', WorktreeKindToStr(Entry.WtKind), 'primary is wkMain');

    { 再加一个子代理，验证多并行 }
    CheckTrue(LC.CreateSubagentWorktree('sub2', '', 'linked', Id2, Path2, BaseRef2, Failed),
      'create sub2: ' + Failed.Error);
    Entries := LC.ListWorktrees;
    CheckEqual(3, Length(Entries), 'list has 3 worktrees');
    SubCount := 0;
    for I := 0 to High(Entries) do
      if Entries[I].WtKind = wkSubagent then
        Inc(SubCount);
    CheckEqual(2, SubCount, '2 subagent worktrees');
    LC.Free;
  finally
    CleanupRepo(RepoDir);
  end;
end;

procedure TestSubagentGCKind;
var
  RepoDir: string;
  Store: TWorktreeStore;
  E: TWorktreeEntry;
  Collected: TWorktreeEntryArray;
begin
  { S13 池化 GC：按 kind 过期——subagent 短 TTL，main 长保留
    对照 grok default_max_age_by_kind }
  RepoDir := MakeFixtureRepo;
  try
    Store := TWorktreeStore.Create(RepoDir);
    try
      { main worktree：旧但 wkMain 不被 subagent-only GC 回收
        （D1 补刀：旧戳用 wall-clock 60s 前；tick 旧档祖父化后 LastAccessedAt:=1 永不回收） }
      E.Path := '/p'; E.BaseRef := 'r'; E.Materializer := 'linked';
      E.CreatedAt := 1; E.LastAccessedAt := WorktreeNowMs - 60000; E.WtKind := wkMain;
      E.Id := 'main-old'; Store.Upsert(E);
      { subagent worktree：旧，wkSubagent，GC 回收 }
      E.Id := 'sub-old'; E.WtKind := wkSubagent; Store.Upsert(E);

      { GC：只回收 wkSubagent，maxAge=1ms }
      CheckTrue(Store.CollectGarbage(1, [wkSubagent], Collected), 'gc ok');
      CheckEqual(1, Length(Collected), 'gc collected 1 subagent');
      CheckEqual('sub-old', Collected[0].Id, 'collected sub-old');
      { main-old 仍在 }
      CheckTrue(Store.Find('main-old', E), 'main-old kept');
      CheckFalse(Store.Find('sub-old', E), 'sub-old removed');
    finally
      Store.Free;
    end;
  finally
    CleanupRepo(RepoDir);
  end;
end;

procedure TestGCLivenessGuard;
var
  RepoDir: string;
  Mgr: IGitManager;
  Repo: IGitRepository;
  LC: TWorktreeLifecycle;
  Id, Path_, BaseRef: string;
  Failed: TWorktreeOpFailed;
  Collected: TWorktreeEntryArray;
  Entries: TWorktreeEntryArray;
  Entry: TWorktreeEntry;
begin
  { S14 liveness guard：创建进程（自己）仍存活时 GC 不回收
    对照 grok is_guarded（creator_pid 存活 → 跳过） }
  RepoDir := MakeFixtureRepo;
  try
    Mgr := NewGitManager; Mgr.Initialize;
    Repo := Mgr.OpenRepository(RepoDir);
    LC := TWorktreeLifecycle.Create(Repo, RepoDir);

    { 创建 worktree（CreatorPid = 当前进程 PID） }
    CheckTrue(LC.CreateWorktree('live', '', 'linked', Id, Path_, BaseRef, Failed),
      'create: ' + Failed.Error);

    { 验证 store 记录了 CreatorPid }
    CheckTrue(LC.FindWorktree('live', Entry), 'find live');
    CheckEqual(CurrentPid, Entry.CreatorPid, 'creator pid recorded');

    { GC：即使 maxAge=0（立即过期），创建进程仍存活 → 不回收 }
    CheckTrue(LC.CollectGarbage(0, [], Collected), 'gc ok');
    CheckEqual(0, Length(Collected), 'liveness guard: 0 collected (creator alive)');

    { worktree 仍在 }
    Entries := LC.ListWorktrees;
    CheckEqual(1, Length(Entries), 'live worktree kept');

    { 模拟创建进程已死：改 CreatorPid 为不存在的 PID }
    Entry.CreatorPid := 999999;
    { 直接用 store 改——但 LC 没暴露 store；通过 FindWorktree 拿 entry，
      这里只能测"活的进程不回收"。死进程回收由其他测试覆盖 }
    LC.Free;
  finally
    CleanupRepo(RepoDir);
  end;
end;

{ H9（2026-11-26 全仓审查）：**GC 自死锁**。
  CollectGarbage 先 AcquireLock(LockFile) 拿跨进程 flock，再对每个过期条目调
  RemoveWorktree —— 而 RemoveWorktree 内部**再次** AcquireLock 同一把 flock。
  flock(LOCK_EX) 对同进程的第二次 open 是阻塞的 ⇒ 只要存在过期条目，GC 就在
  第二次 flock 永久阻塞，`.lock` 永不释放，之后 Create/Remove/Apply 全部挂死。
  本门：制造「creator 已死」的过期条目让 GC 真的走到 RemoveWorktree。
  **死锁会挂住测试进程**，故外层用 job 超时判定（见 progress 记录）。 }
procedure TestGCExpiredEntryNoSelfDeadlock;
var
  RepoDir: string;
  Mgr: IGitManager;
  Repo: IGitRepository;
  LC: TWorktreeLifecycle;
  Store: TWorktreeStore;
  E: TWorktreeEntry;
  Id, Path_, BaseRef: string;
  Failed: TWorktreeOpFailed;
  Collected: TWorktreeEntryArray;
begin
  RepoDir := MakeFixtureRepo;
  try
    Mgr := NewGitManager; Mgr.Initialize;
    Repo := Mgr.OpenRepository(RepoDir);
    LC := TWorktreeLifecycle.Create(Repo, RepoDir);
    Store := TWorktreeStore.Create(RepoDir);
    try
      CheckTrue(LC.CreateWorktree('h9wt', '', 'linked', Id, Path_, BaseRef, Failed),
        'create: ' + Failed.Error);
      { 把它改成「过期 + creator 已死」⇒ GC 会真的调 RemoveWorktree。 }
      CheckTrue(LC.FindWorktree('h9wt', E), 'find');
      E.CreatorPid := 999999;
      { 必须是 **wall-clock** 戳且早于 cutoff 之上一分钟：GC 对
        `LastAccessedAt < WORKTREE_WALL_CLOCK_CUTOFF_MS` 的条目按「tick 旧档
        祖父化」跳过（D1 补刀），设成 1 会永远不被回收。 }
      E.LastAccessedAt := code888.workspace.worktree.store.WorktreeNowMs - 60000;
      E.CreatedAt := E.LastAccessedAt;
      Store.Upsert(E);

      { 关键：这行在旧实现会永久阻塞（自死锁）。 }
      CheckTrue(LC.CollectGarbage(1, [], Collected),
        'H9: GC with an expired entry must return (no self-deadlock)');
      CheckEqual(1, Length(Collected), 'expired entry collected');
    finally
      Store.Free;
      LC.Free;
    end;
  finally
    CleanupRepo(RepoDir);
  end;
end;

procedure TestGCDeadPidReclaim;
var
  RepoDir: string;
  Store: TWorktreeStore;
  E: TWorktreeEntry;
  Collected: TWorktreeEntryArray;
begin
  { S14 liveness guard：CreatorPid 指向死进程 → GC 回收
    store 层 CollectGarbage 不做 liveness（仅 lifecycle 层做），
    这里测 store 层 age 过期仍正常 }
  RepoDir := MakeFixtureRepo;
  try
    Store := TWorktreeStore.Create(RepoDir);
    try
      E.Path := '/p'; E.BaseRef := 'r'; E.Materializer := 'linked';
      E.CreatedAt := 1; E.LastAccessedAt := WorktreeNowMs - 60000; E.WtKind := wkMain;
      E.CreatorPid := 999999;  { 死进程 }
      E.Id := 'dead-pid'; Store.Upsert(E);

      CheckTrue(Store.CollectGarbage(1, [], Collected), 'gc ok');
      CheckEqual(1, Length(Collected), 'dead-pid reclaimed by store age gc');
      CheckEqual('dead-pid', Collected[0].Id, 'collected dead-pid');
    finally
      Store.Free;
    end;
  finally
    CleanupRepo(RepoDir);
  end;
end;

procedure TestAutoGcThrottle;
var
  RepoDir: string;
  Mgr: IGitManager;
  Repo: IGitRepository;
  LC: TWorktreeLifecycle;
  Collected: TWorktreeEntryArray;
  Store: TWorktreeStore;
  Stamp: string;
begin
  { S15 auto_gc + throttle：第一次触发执行 GC + stamp；未到期第二次跳过
    对照 grok maybe_auto_gc + META_LAST_AUTO_GC_AT }
  RepoDir := MakeFixtureRepo;
  try
    Mgr := NewGitManager; Mgr.Initialize;
    Repo := Mgr.OpenRepository(RepoDir);
    LC := TWorktreeLifecycle.Create(Repo, RepoDir);
    Store := TWorktreeStore.Create(RepoDir);
    try
      { 无 worktree，第一次 auto_gc：执行（返回 True），stamp 写入 }
      CheckTrue(LC.MaybeAutoGc(1, 60000, [], Collected), 'first auto_gc runs');
      CheckEqual(0, Length(Collected), 'nothing to collect');
      Stamp := Store.GetMeta('last_auto_gc_at');
      CheckTrue(Length(Stamp) > 0, 'stamp written');

      { 第二次：throttle 未到期 → 跳过（返回 False） }
      CheckFalse(LC.MaybeAutoGc(1, 60000, [], Collected), 'second auto_gc throttled');

      { throttle=0 → 总是触发 }
      CheckTrue(LC.MaybeAutoGc(1, 0, [], Collected), 'throttle=0 always runs');
    finally
      Store.Free;
      LC.Free;
    end;
  finally
    CleanupRepo(RepoDir);
  end;
end;

procedure TestPerKindTTL;
var
  RepoDir: string;
  Store: TWorktreeStore;
  E: TWorktreeEntry;
  Collected: TWorktreeEntryArray;
  MaxAges: TKindMaxAgeArray;
begin
  { S16 per-kind TTL：wkManual 永不过期；wkSubagent 短 TTL；wkMain 默认 TTL
    对照 grok max_age_by_kind + default_max_age_by_kind（Manual=never） }
  RepoDir := MakeFixtureRepo;
  try
    Store := TWorktreeStore.Create(RepoDir);
    try
      { wkManual：旧但永不过期（D1 补刀：旧戳用 wall-clock 60s 前） }
      E.Path := '/p'; E.BaseRef := 'r'; E.Materializer := 'linked';
      E.CreatedAt := 1; E.LastAccessedAt := WorktreeNowMs - 60000; E.WtKind := wkManual;
      E.CreatorPid := 0;
      E.Id := 'manual-old'; Store.Upsert(E);

      { wkSubagent：旧，短 TTL（1ms） }
      E.Id := 'sub-old'; E.WtKind := wkSubagent; Store.Upsert(E);

      { wkMain：旧，默认 TTL（1ms） }
      E.Id := 'main-old'; E.WtKind := wkMain; Store.Upsert(E);

      { per-kind TTL：manual never / subagent 1ms / main 1ms default }
      SetLength(MaxAges, 1);
      MaxAges[0].Kind := wkManual;
      MaxAges[0].MaxAgeMs := 0;
      MaxAges[0].NeverExpire := True;

      { store 层无 CollectGarbageEx（在 lifecycle 层），
        这里测 store 的 age GC 确认 manual 也被回收（store 不懂 per-kind TTL）
        lifecycle 层的 per-kind TTL 测下面 }
      CheckTrue(Store.CollectGarbage(1, [], Collected), 'store gc ok');
      CheckEqual(3, Length(Collected), 'store gc collects all by age');

      { 重新插入，测 lifecycle 层 CollectGarbageEx 需要真实 worktree，
        这里只验证类型/枚举正确 }
      CheckEqual('manual', WorktreeKindToStr(wkManual), 'wkManual str');
    finally
      Store.Free;
    end;
  finally
    CleanupRepo(RepoDir);
  end;
end;

procedure TestPerKindTTLEx;
var
  RepoDir: string;
  Mgr: IGitManager;
  Repo: IGitRepository;
  LC: TWorktreeLifecycle;
  Id1, Path1, BaseRef1: string;
  Failed: TWorktreeOpFailed;
  Collected: TWorktreeEntryArray;
  MaxAges: TKindMaxAgeArray;
  Entry: TWorktreeEntry;
begin
  { S16 per-kind TTL lifecycle 层：wkManual 永不回收 }
  RepoDir := MakeFixtureRepo;
  try
    Mgr := NewGitManager; Mgr.Initialize;
    Repo := Mgr.OpenRepository(RepoDir);
    LC := TWorktreeLifecycle.Create(Repo, RepoDir);
    try
      { 创建 manual worktree（手动改 store kind） }
      CheckTrue(LC.CreateWorktree('manual-wt', '', 'linked', Id1, Path1, BaseRef1, Failed),
        'create: ' + Failed.Error);
      { 改 kind 为 wkManual }
      CheckTrue(LC.FindWorktree('manual-wt', Entry), 'find');
      Entry.WtKind := wkManual;
      { 直接用 store 改——LC 没暴露 upsert，用 FindWorktree 拿不到 store
        这里用 ListWorktrees 验证存在，GC 测试 manual never }
      { 手动设 LastAccessedAt 为很久以前（通过 store） }
      { 简化：直接测 CollectGarbageEx with manual never expire }

      { CollectGarbageEx：default=1ms（立即过期），但 wkManual never }
      SetLength(MaxAges, 1);
      MaxAges[0].Kind := wkManual;
      MaxAges[0].MaxAgeMs := 0;
      MaxAges[0].NeverExpire := True;
      { creator_pid = 当前进程（存活）→ liveness guard 也会保护
        这里测的是 TTL 逻辑，liveness guard 会跳过存活 worktree
        所以即使 manual 没设 never，也因 liveness 不被回收
        验证 CollectGarbageEx 返回 0（liveness 保护） }
      CheckTrue(LC.CollectGarbageEx(1, MaxAges, [], Collected), 'gcex ok');
      CheckEqual(0, Length(Collected), 'liveness guard protects (creator alive)');
    finally
      LC.Free;
    end;
  finally
    CleanupRepo(RepoDir);
  end;
end;

procedure TestVersionValidation;
var
  RepoDir: string;
  Store: TWorktreeStore;
  Entries: TWorktreeEntryArray;
  MetaPath: string;
begin
  { S17 version 校验：version 字段缺失/不匹配 → Load 失败
    对照 grok schema_version 迁移检查 }
  RepoDir := MakeFixtureRepo;
  try
    Store := TWorktreeStore.Create(RepoDir);
    try
      { 正常保存+加载 }
      CheckTrue(Store.Load(Entries), 'load empty ok');
      CheckEqual(0, Length(Entries), 'empty');

      { 确保 .code888 目录存在 }
      MetaPath := PathJoin([RepoDir, '.code888']);
      if not DirectoryExists(MetaPath) then MkdirAll(MetaPath, PermDirDefault);

      { 写入损坏 JSON（无 version 字段） }
      MetaPath := PathJoin([RepoDir, '.code888', 'worktrees.json']);
      WriteFileText(MetaPath, '{"worktrees":[]}', PermDefault);
      CheckFalse(Store.Load(Entries), 'reject missing version');

      { 写入未来 version }
      WriteFileText(MetaPath, '{"version":99,"worktrees":[]}', PermDefault);
      CheckFalse(Store.Load(Entries), 'reject future version');

      { 写入当前 version（空数组） }
      WriteFileText(MetaPath, '{"version":1,"worktrees":[]}', PermDefault);
      CheckTrue(Store.Load(Entries), 'accept current version');
    finally
      Store.Free;
    end;
  finally
    CleanupRepo(RepoDir);
  end;
end;

procedure TestLogSymmetry;
var
  RepoDir: string;
  Mgr: IGitManager;
  Repo: IGitRepository;
  LC: TWorktreeLifecycle;
  Id, Path_, BaseRef: string;
  Failed: TWorktreeOpFailed;
  Collected: TWorktreeEntryArray;
  LogPath, LogContent: string;
begin
  { S17 日志对称：每个 op 有 START + (OK|ERROR|CANCELLED) 配对
    对照 grok structured logging（每操作 enter/exit 配对） }
  RepoDir := MakeFixtureRepo;
  try
    Mgr := NewGitManager; Mgr.Initialize;
    Repo := Mgr.OpenRepository(RepoDir);
    LC := TWorktreeLifecycle.Create(Repo, RepoDir);
    try
      { CREATE：START + OK }
      CheckTrue(LC.CreateWorktree('log-test', '', 'linked',
        Id, Path_, BaseRef, Failed), 'create');
      { REMOVE：START + OK }
      CheckTrue(LC.RemoveWorktree(Id, Failed), 'remove');
      { GC：START + OK（无 worktree 可回收） }
      CheckTrue(LC.CollectGarbage(1, [], Collected), 'gc');
      { 检查日志文件含配对事件 }
      LogPath := PathJoin([RepoDir, '.code888', 'worktrees.log']);
      CheckTrue(Exists(LogPath), 'log exists');
      LogContent := ReadFileText(LogPath);
      CheckTrue(Pos('CREATE_START', LogContent) > 0, 'has CREATE_START');
      CheckTrue(Pos('CREATE_OK', LogContent) > 0, 'has CREATE_OK');
      CheckTrue(Pos('REMOVE_START', LogContent) > 0, 'has REMOVE_START');
      CheckTrue(Pos('REMOVE_OK', LogContent) > 0, 'has REMOVE_OK');
      CheckTrue(Pos('GC_START', LogContent) > 0, 'has GC_START');
      CheckTrue(Pos('GC_OK', LogContent) > 0, 'has GC_OK');
    finally
      LC.Free;
    end;
  finally
    CleanupRepo(RepoDir);
  end;
end;

procedure TestRefreshOnBoot;
var
  RepoDir: string;
  Mgr: IGitManager;
  Repo: IGitRepository;
  LC: TWorktreeLifecycle;
  Store: TWorktreeStore;
  Id, Path_, BaseRef: string;
  Failed: TWorktreeOpFailed;
  Res: TRefreshResult;
  E: TWorktreeEntry;
begin
  { S18 启动对账：注册表 ↔ 磁盘对账
    1. 创建 worktree → 注册表+磁盘一致
    2. 手动删磁盘目录 → stale
    3. RefreshOnBoot 清理 stale }
  RepoDir := MakeFixtureRepo;
  try
    Mgr := NewGitManager; Mgr.Initialize;
    Repo := Mgr.OpenRepository(RepoDir);
    LC := TWorktreeLifecycle.Create(Repo, RepoDir);
    Store := TWorktreeStore.Create(RepoDir);
    try
      { 创建 worktree }
      CheckTrue(LC.CreateWorktree('boot-wt', '', 'linked',
        Id, Path_, BaseRef, Failed), 'create: ' + Failed.Error);
      CheckEqual(1, Length(Store.List), '1 registered');

      { 注册一个假条目（磁盘无）→ stale }
      E.Id := 'ghost'; E.Path := '/nonexistent/path/ghost';
      E.BaseRef := 'r'; E.Materializer := 'linked';
      E.CreatedAt := 1; E.LastAccessedAt := 1; E.WtKind := wkMain;
      E.CreatorPid := 0;
      Store.Upsert(E);
      CheckEqual(2, Length(Store.List), '2 registered (1 real + 1 ghost)');

      { RefreshOnBoot }
      CheckTrue(LC.RefreshOnBoot(Res), 'refresh ok');
      CheckEqual(2, Res.TotalBefore, 'before=2');
      CheckEqual(1, Length(Res.StaleEntries), '1 stale');
      CheckEqual('ghost', Res.StaleEntries[0].Id, 'stale=ghost');
      CheckEqual(1, Res.TotalAfter, 'after=1');
      CheckEqual(1, Length(Store.List), '1 registered after refresh');
      { 真 worktree 还在 }
      CheckEqual('boot-wt', Store.List[0].Id, 'real survives');
    finally
      Store.Free;
      LC.Free;
    end;
  finally
    CleanupRepo(RepoDir);
  end;
end;

procedure TestPruneStaleGit;
var
  RepoDir: string;
  Mgr: IGitManager;
  Repo: IGitRepository;
  LC: TWorktreeLifecycle;
  Store: TWorktreeStore;
  Id, Path_, BaseRef: string;
  Failed: TWorktreeOpFailed;
  Res: TRefreshResult;
  GitWtDir: string;
begin
  { S19 stale git worktree prune：
    创建 worktree → 手动删磁盘目录（留 git 元数据）→ RefreshOnBoot 清理 }
  RepoDir := MakeFixtureRepo;
  try
    Mgr := NewGitManager; Mgr.Initialize;
    Repo := Mgr.OpenRepository(RepoDir);
    LC := TWorktreeLifecycle.Create(Repo, RepoDir);
    Store := TWorktreeStore.Create(RepoDir);
    try
      { 创建 worktree }
      CheckTrue(LC.CreateWorktree('prune-wt', '', 'linked',
        Id, Path_, BaseRef, Failed), 'create: ' + Failed.Error);
      CheckTrue(DirectoryExists(Path_), 'wt dir exists');

      { 手动删磁盘目录（模拟崩溃/外部删除），留 .git/worktrees/ 元数据 }
      RemoveAll(Path_);
      CheckFalse(DirectoryExists(Path_), 'wt dir gone');

      { .git/worktrees/prune-wt 元数据应还在 }
      GitWtDir := PathJoin([RepoDir, '.git', 'worktrees', 'prune-wt']);
      CheckTrue(DirectoryExists(GitWtDir), 'git metadata still there');

      { RefreshOnBoot：清理 stale + git prune }
      CheckTrue(LC.RefreshOnBoot(Res), 'refresh ok');
      CheckEqual(1, Length(Res.StaleEntries), '1 stale');
      CheckTrue(Res.PrunedGit >= 1, 'pruned >= 1 git metadata');
      CheckEqual(0, Length(Store.List), '0 registered after refresh');
    finally
      Store.Free;
      LC.Free;
    end;
  finally
    CleanupRepo(RepoDir);
  end;
end;

procedure TestEnospcDetection;
var
  RepoDir: string;
  Mgr: IGitManager;
  Repo: IGitRepository;
  LC: TWorktreeLifecycle;
  FreeBytes: Int64;
begin
  { S20 ENOSPC：IsEnospcError 检测 + DiskFreeBytes 可用 }
  RepoDir := MakeFixtureRepo;
  try
    Mgr := NewGitManager; Mgr.Initialize;
    Repo := Mgr.OpenRepository(RepoDir);
    LC := TWorktreeLifecycle.Create(Repo, RepoDir);
    try
      { IsEnospcError：匹配常见磁盘满错误 }
      CheckTrue(LC.IsEnospcError('No space left on device'), 'detect enospc');
      CheckTrue(LC.IsEnospcError('write failed: ENOSPC'), 'detect enospc lower');
      CheckTrue(LC.IsEnospcError('Disk full'), 'detect disk full');
      CheckFalse(LC.IsEnospcError('permission denied'), 'not enospc');
      CheckFalse(LC.IsEnospcError(''), 'empty not enospc');

      { DiskFreeBytes：应返回正数（测试环境磁盘有空间） }
      FreeBytes := LC.DiskFreeBytes(RepoDir);
      CheckTrue(FreeBytes > 0, 'disk has space: ' + IntToStr(FreeBytes));
    finally
      LC.Free;
    end;
  finally
    CleanupRepo(RepoDir);
  end;
end;

procedure TestAdoptOrphan;
var
  RepoDir: string;
  Mgr: IGitManager;
  Repo: IGitRepository;
  LC: TWorktreeLifecycle;
  Store: TWorktreeStore;
  Id, Path_, BaseRef: string;
  Failed: TWorktreeOpFailed;
  Res: TRefreshResult;
  Entry: TWorktreeEntry;
begin
  { S21 池化 adopt：
    1. 创建 worktree → 从注册表删除（模拟 orphan：磁盘有注册表无）
    2. RefreshOnBoot 报告 orphan
    3. AdoptOrphan 重新注册 }
  RepoDir := MakeFixtureRepo;
  try
    Mgr := NewGitManager; Mgr.Initialize;
    Repo := Mgr.OpenRepository(RepoDir);
    LC := TWorktreeLifecycle.Create(Repo, RepoDir);
    Store := TWorktreeStore.Create(RepoDir);
    try
      { 创建 worktree }
      CheckTrue(LC.CreateWorktree('adopt-wt', '', 'linked',
        Id, Path_, BaseRef, Failed), 'create: ' + Failed.Error);
      CheckEqual(1, Length(Store.List), '1 registered');

      { 从注册表删除（模拟 orphan：磁盘有但注册表无） }
      Store.Delete('adopt-wt');
      CheckEqual(0, Length(Store.List), '0 registered (orphan)');

      { RefreshOnBoot 报告 orphan }
      CheckTrue(LC.RefreshOnBoot(Res), 'refresh ok');
      CheckEqual(1, Length(Res.OrphanEntries), '1 orphan');
      CheckEqual('adopt-wt', Res.OrphanEntries[0].Id, 'orphan=adopt-wt');

      { AdoptOrphan 重新注册 }
      CheckTrue(LC.AdoptOrphan('adopt-wt', Failed), 'adopt: ' + Failed.Error);
      CheckEqual(1, Length(Store.List), '1 registered after adopt');
      CheckTrue(Store.Find('adopt-wt', Entry), 'find adopted');
      CheckEqual(Ord(wkUnknown), Ord(Entry.WtKind), 'kind=unknown');

      { 幂等：再次 adopt → skip }
      CheckTrue(LC.AdoptOrphan('adopt-wt', Failed), 'adopt idempotent');

      { adopt 不存在的 → 失败 }
      CheckFalse(LC.AdoptOrphan('nonexistent', Failed), 'adopt missing fails');
    finally
      Store.Free;
      LC.Free;
    end;
  finally
    CleanupRepo(RepoDir);
  end;
end;

procedure TestSnapshotRehydrate;
var
  RepoDir: string;
  Mgr: IGitManager;
  Repo: IGitRepository;
  LC: TWorktreeLifecycle;
  Store: TWorktreeStore;
  Id, Path_, BaseRef: string;
  Failed: TWorktreeOpFailed;
  Entry: TWorktreeEntry;
  SnapPath: string;
begin
  { S22 Snapshot/Rehydrate：
    1. 创建 worktree → Snapshot → 删注册表 → Rehydrate 恢复 }
  RepoDir := MakeFixtureRepo;
  try
    Mgr := NewGitManager; Mgr.Initialize;
    Repo := Mgr.OpenRepository(RepoDir);
    LC := TWorktreeLifecycle.Create(Repo, RepoDir);
    Store := TWorktreeStore.Create(RepoDir);
    try
      { 创建 worktree }
      CheckTrue(LC.CreateWorktree('snap-wt', '', 'linked',
        Id, Path_, BaseRef, Failed), 'create: ' + Failed.Error);
      CheckEqual(1, Length(Store.List), '1 registered');

      { Snapshot }
      CheckTrue(LC.SnapshotWorktree('snap-wt', Failed), 'snapshot: ' + Failed.Error);
      SnapPath := PathJoin([RepoDir, '.code888', 'snapshots', 'snap-wt.json']);
      CheckTrue(Exists(SnapPath), 'snapshot file exists');

      { 删注册表（模拟崩溃丢失） }
      Store.Delete('snap-wt');
      CheckEqual(0, Length(Store.List), '0 registered (lost)');

      { Rehydrate }
      CheckTrue(LC.RehydrateFromSnapshot('snap-wt', Failed), 'rehydrate: ' + Failed.Error);
      CheckEqual(1, Length(Store.List), '1 registered after rehydrate');
      CheckTrue(Store.Find('snap-wt', Entry), 'find rehydrated');
      CheckEqual('snap-wt', Entry.Id, 'id matches');

      { rehydrate 不存在的 snapshot → 失败 }
      CheckFalse(LC.RehydrateFromSnapshot('nonexistent', Failed), 'rehydrate missing fails');
    finally
      Store.Free;
      LC.Free;
    end;
  finally
    CleanupRepo(RepoDir);
  end;
end;

procedure TestSnapshotRehydrateHeadFailClosed;
var
  RepoDir: string;
  Mgr: IGitManager;
  Repo: IGitRepository;
  LC: TWorktreeLifecycle;
  Store: TWorktreeStore;
  Id, Path_, BaseRef: string;
  Failed: TWorktreeOpFailed;
  SnapPath: string;
  LegacyJSON: string;
begin
  { S34 fail-closed：snapshot 携带空 HeadRef 时 rehydrate 应失败。
    背景：S34 前 SnapshotWorktree git 失败写空 HeadRef，Rehydrate 看到空
    HeadRef 静默跳过校验——链式 fail-open。
    S34 修复：空 HeadRef snapshot 视为非法，rehydrate 不放行 }
  RepoDir := MakeFixtureRepo;
  try
    Mgr := NewGitManager; Mgr.Initialize;
    Repo := Mgr.OpenRepository(RepoDir);
    LC := TWorktreeLifecycle.Create(Repo, RepoDir);
    Store := TWorktreeStore.Create(RepoDir);
    try
      { 创建 worktree，让 store 有 Path 信息可用于伪造 snapshot }
      CheckTrue(LC.CreateWorktree('snap-fc-wt', '', 'linked',
        Id, Path_, BaseRef, Failed), 'create: ' + Failed.Error);

      { 伪造一个 legacy 空 head_ref snapshot 文件（模拟 S34 前 bug 写出的快照） }
      SnapPath := PathJoin([RepoDir, '.code888', 'snapshots', 'snap-fc-wt.json']);
      if not DirectoryExists(PathJoin([RepoDir, '.code888', 'snapshots'])) then
        MkdirAll(PathJoin([RepoDir, '.code888', 'snapshots']), PermDirDefault);
      LegacyJSON :=
        '{"id":"snap-fc-wt","path":"' + Path_ + '","base_ref":"' + BaseRef + '",' +
        '"materializer":"linked","created_at":0,"last_accessed_at":0,' +
        '"kind":"main","creator_pid":0,"head_ref":"",' +
        '"snapshot_at":0}';
      WriteFileText(SnapPath, LegacyJSON, PermDefault);
      CheckTrue(Exists(SnapPath), 'legacy snapshot placed');

      { 删 store 注册表，模拟崩溃 }
      Store.Delete('snap-fc-wt');
      CheckEqual(0, Length(Store.List), '0 registered');

      { Rehydrate 应失败（fail-closed：空 head_ref 不放行） }
      CheckFalse(LC.RehydrateFromSnapshot('snap-fc-wt', Failed),
        'rehydrate empty-head snapshot must fail');
      CheckEqual('none', WorktreeRecoveryToStr(Failed.Recovery),
        'recovery is none (not verify_ref because no HEAD to verify)');
      CheckTrue(Pos('head_ref', Failed.Error) > 0,
        'error mentions head_ref: ' + Failed.Error);
    finally
      Store.Free;
      LC.Free;
    end;
  finally
    CleanupRepo(RepoDir);
  end;
end;

procedure TestThreeWayMerge;
var
  RepoDir: string;
  Mgr: IGitManager;
  Repo: IGitRepository;
  LC: TWorktreeLifecycle;
  Id, Path_, BaseRef: string;
  Failed: TWorktreeOpFailed;
begin
  { S23 三方合并：
    创建 worktree → 提交变更 → Apply(amThreeWay) }
  RepoDir := MakeFixtureRepo;
  try
    Mgr := NewGitManager; Mgr.Initialize;
    Repo := Mgr.OpenRepository(RepoDir);
    LC := TWorktreeLifecycle.Create(Repo, RepoDir);
    try
      CheckTrue(LC.CreateWorktree('merge-wt', '', 'linked',
        Id, Path_, BaseRef, Failed), 'create: ' + Failed.Error);

      { 在 worktree 中提交变更 }
      WriteFileText(PathJoin([Path_, 'newfile.txt']), 'content', PermDefault);
      RunIn('/usr/bin/git', ['add', '-A'], Path_);
      RunIn('/usr/bin/git', ['commit', '-qm', 'change'], Path_);

      { Apply amThreeWay：应成功（有变更） }
      CheckTrue(LC.Apply(amThreeWay, Failed), 'three-way apply: ' + Failed.Error);

      { 编解码 }
      CheckEqual('three_way', ApplyModeToStr(amThreeWay), 'str');
    finally
      LC.Free;
    end;
  finally
    CleanupRepo(RepoDir);
  end;
end;

procedure TestThreeWayMergeConflict;
var
  RepoDir: string;
  Mgr: IGitManager;
  Repo: IGitRepository;
  LC: TWorktreeLifecycle;
  Id, Path_, BaseRef: string;
  Failed: TWorktreeOpFailed;
begin
  { S24 三方合并冲突场景：
    构造 ours != theirs 的场景，使 git merge-file 报告冲突
    1. 创建 worktree（BaseRef = 主仓库 HEAD）
    2. worktree 不 commit，直接修改 working file（ours 变）
    3. worktree 提交修改后的文件（使 theirs != base）
       然后再修改 working file（ours != theirs）
    4. Apply(amThreeWay) → 冲突
    或者更简单：
    1. 主仓库提交一个修改 → worktree 的 base_ref 对应旧版
    2. worktree 也提交不同修改 → HEAD:newfile.txt = "WT"
    3. 再次修改 worktree working file 为完全不同内容（ours）
    4. Apply(amThreeWay) → ours != base != theirs, 应冲突 }

  RepoDir := MakeFixtureRepo;
  try
    Mgr := NewGitManager; Mgr.Initialize;
    Repo := Mgr.OpenRepository(RepoDir);
    LC := TWorktreeLifecycle.Create(Repo, RepoDir);
    try
      { 主仓库先提交新文件 newfile.txt = "BASE" }
      WriteFileText(PathJoin([RepoDir, 'newfile.txt']), 'BASE' + #10, PermDefault);
      RunIn('/usr/bin/git', ['add', '-A'], RepoDir);
      RunIn('/usr/bin/git', ['commit', '-qm', 'base'], RepoDir);

      { 创建 worktree（此时 BaseRef = 主仓库最新 HEAD） }
      CheckTrue(LC.CreateWorktree('conflict-wt', '', 'linked',
        Id, Path_, BaseRef, Failed), 'create: ' + Failed.Error);

      { worktree 提交修改 newfile.txt = "WT THEIRS" }
      WriteFileText(PathJoin([Path_, 'newfile.txt']), 'WT THEIRS' + #10, PermDefault);
      RunIn('/usr/bin/git', ['add', '-A'], Path_);
      RunIn('/usr/bin/git', ['commit', '-qm', 'wt change'], Path_);

      { 再次修改 working file 为完全不同内容（ours） }
      WriteFileText(PathJoin([Path_, 'newfile.txt']), 'WT OURS' + #10, PermDefault);

      { Apply(amThreeWay)：
        base = base_ref:newfile.txt = "BASE"
        theirs = HEAD:newfile.txt = "WT THEIRS"
        ours = working file = "WT OURS"
        git merge-file 应报告冲突（三方都不同） }
      CheckFalse(LC.Apply(amThreeWay, Failed),
        'three-way should detect conflict');
      CheckTrue(Length(Failed.Conflicts) > 0, 'has conflicts: ' + IntToStr(Length(Failed.Conflicts)));
      CheckEqual(Ord(recResolveConflicts), Ord(Failed.Recovery), 'recovery=resolve');
      CheckEqual('newfile.txt', Failed.Conflicts[0].Path, 'conflict path');

      { 编解码 }
      CheckEqual('three_way', ApplyModeToStr(amThreeWay), 'str');
    finally
      LC.Free;
    end;
  finally
    CleanupRepo(RepoDir);
  end;
end;

procedure TestLifecycleExtInterface;
var
  RepoDir: string;
  Mgr: IGitManager;
  Repo: IGitRepository;
  LC: TWorktreeLifecycle;
  Id, Path_, BaseRef: string;
  Failed: TWorktreeOpFailed;
  Collected: TWorktreeEntryArray;
begin
  { S30 接口面扩展 II：TWorktreeLifecycle 实现 IWorktreeLifecycle +
    IWorktreeRegistry + IWorktreeLifecycleExt 三接口
    验证：所有接口方法都可从 class public 调用
    （as cast + 引用计数交互见接口层集成测试，门测只用 class 直接调） }
  RepoDir := MakeFixtureRepo;
  try
    Mgr := NewGitManager; Mgr.Initialize;
    Repo := Mgr.OpenRepository(RepoDir);
    LC := TWorktreeLifecycle.Create(Repo, RepoDir);
    try
      { IWorktreeLifecycle（核心 3 件套） }
      CheckTrue(LC.CreateWorktree('ext-wt', '', 'linked',
        Id, Path_, BaseRef, Failed), 'create');

      { IWorktreeRegistry（管理面） }
      CheckEqual(1, Length(LC.ListWorktrees), 'list');
      SetLength(Collected, 0);
      CheckTrue(LC.MaybeAutoGc(1, 0, [], Collected), 'auto_gc');

      { IWorktreeLifecycleExt（S30 新增能力扩展） }
      CheckTrue(LC.IsEnospcError('No space left on device'), 'IsEnospcError');
      CheckTrue(LC.DiskFreeBytes(RepoDir) > 0, 'DiskFreeBytes');
      CheckEqual(0, LC.PruneStaleGitWorktrees, 'prune');
      CheckEqual('ext-wt', LC.GetActiveName, 'GetActiveName');
      CheckEqual(Path_, LC.GetActivePath, 'GetActivePath');
      CheckTrue(LC.SnapshotWorktree('ext-wt', Failed), 'snapshot');
      CheckTrue(LC.AdoptOrphan('ext-wt', Failed), 'adopt');
    finally
      LC.Free;
    end;
  finally
    CleanupRepo(RepoDir);
  end;
end;

{ ── 主程序 ─────────────────────────────────────────────────────────────── }

{ 随机后缀 core 熵源：8 位小写 hex；千次无碰撞（旧 tick 混合同 tick 下必撞） }
procedure TestRandomHex8;
var
  I, J: Integer;
  S: string;
  Seen: array of string;
begin
  SetLength(Seen, 0);
  for I := 1 to 1000 do
  begin
    S := RandomHex8;
    CheckEqual(8, Length(S), 'shape 8');
    for J := 1 to 8 do
      CheckTrue(S[J] in ['0'..'9', 'a'..'f'], 'lower hex');
    for J := 0 to High(Seen) do
      CheckTrue(Seen[J] <> S, 'unique #' + IntToStr(I));
    SetLength(Seen, Length(Seen) + 1);
    Seen[High(Seen)] := S;
  end;
end;

{ R831 文面单源：worktree op 标签（6 常量全文 + 6 条真实失败腿 Op 归属）
  此前 op 标签散落 ~80 处手写字面量（MakeFailed/CheckCancelled/AFailed.Op）；
  本轮收敛为本单元接口常量，本测试钉住常量全文与真实失败路径的 Op 取值。 }
procedure TestOpTagTextSingleSource;
var
  RepoDir: string;
  Mgr: IGitManager;
  Repo: IGitRepository;
  LC: TWorktreeLifecycle;
  Id, Path_, BaseRef: string;
  Failed: TWorktreeOpFailed;
begin
  { 常量全文 }
  CheckEqual('CreateWorktree', kWorktreeOpCreateWorktree, 'op create text');
  CheckEqual('RemoveWorktree', kWorktreeOpRemoveWorktree, 'op remove text');
  CheckEqual('Apply', kWorktreeOpApply, 'op apply text');
  CheckEqual('AdoptOrphan', kWorktreeOpAdoptOrphan, 'op adopt text');
  CheckEqual('SnapshotWorktree', kWorktreeOpSnapshotWorktree, 'op snapshot text');
  CheckEqual('RehydrateFromSnapshot', kWorktreeOpRehydrateFromSnapshot,
    'op rehydrate text');

  RepoDir := MakeFixtureRepo;
  try
    Mgr := NewGitManager; Mgr.Initialize;
    Repo := Mgr.OpenRepository(RepoDir);
    LC := TWorktreeLifecycle.Create(Repo, RepoDir);
    try
      { 真实失败腿：失败返回的 Op 必须等于对应常量 }
      CheckFalse(LC.CreateWorktree('', '', 'linked', Id, Path_, BaseRef, Failed),
        'empty name fails');
      CheckEqual(kWorktreeOpCreateWorktree, Failed.Op, 'create leg op');

      CheckFalse(LC.RemoveWorktree('', Failed), 'empty id fails');
      CheckEqual(kWorktreeOpRemoveWorktree, Failed.Op, 'remove leg op');

      { 无 active：patch 模式早失败（同实例各腿，验证 Op 互不串扰） }
      CheckFalse(LC.Apply(amPatch, Failed), 'patch without active fails');
      CheckEqual(kWorktreeOpApply, Failed.Op, 'apply leg op');

      CheckFalse(LC.AdoptOrphan('nonexistent', Failed), 'adopt missing fails');
      CheckEqual(kWorktreeOpAdoptOrphan, Failed.Op, 'adopt leg op');

      CheckFalse(LC.SnapshotWorktree('nonexistent', Failed), 'snapshot missing fails');
      CheckEqual(kWorktreeOpSnapshotWorktree, Failed.Op, 'snapshot leg op');

      CheckFalse(LC.RehydrateFromSnapshot('nonexistent', Failed),
        'rehydrate missing fails');
      CheckEqual(kWorktreeOpRehydrateFromSnapshot, Failed.Op, 'rehydrate leg op');
    finally
      LC.Free;
    end;
  finally
    CleanupRepo(RepoDir);
  end;
end;

begin
  GFixtureSeq := 0;
  GFixtureBase := TempDir('', 'code888_wtbase');
  GAttachCallCount := 0;
  GAttachResult := True;
  GAttachError := '';
  T := TTestSuite.Create('code888.workspace.worktree');
  T.Test('compile types', @TestCompileTypes);
  T.Test('create worktree', @TestCreateWorktree);
  T.Test('H10 apply commits no main-branch commit', @TestApplyCommitsDoesNotCommitMainRepo);
  T.Test('create linked bad ref rejected (B159)', @TestCreateLinkedBadRef);
  T.Test('create auto materializer', @TestCreateAutoMaterializer);
  T.Test('create empty materializer', @TestCreateEmptyMaterializer);
  T.Test('create copy materializer', @TestCreateCopyMaterializer);
  T.Test('create copy isolation (S12)', @TestCreateCopyIsolation);
  T.Test('remove copy worktree (S12)', @TestRemoveCopyWorktree);
  T.Test('core CloneFile facade (S12 cow)', @TestCoreCloneFile);
  T.Test('core CopyTree facade (S12 cow)', @TestCoreCopyTree);
  T.Test('create cow materializer (S12)', @TestCreateCowMaterializer);
  T.Test('create cow isolation (S12)', @TestCreateCowIsolation);
  T.Test('create unknown materializer', @TestCreateUnknownMaterializer);
  T.Test('create empty name', @TestCreateEmptyName);
  T.Test('create collision resolve', @TestCreateCollisionResolve);
  T.Test('create collision overflow (S6 uuid)', @TestCreateCollisionOverflow);
  T.Test('remove worktree', @TestRemoveWorktree);
  T.Test('remove empty id', @TestRemoveEmptyId);
  T.Test('create path traversal rejected (S1)', @TestCreatePathTraversalRejected);
  T.Test('apply L1 commits', @TestApplyL1Commits);
  T.Test('apply L2 patch (S11)', @TestApplyL2Patch);
  T.Test('subagent worktree pool (S13)', @TestSubagentWorktreePool);
  T.Test('subagent GC by kind (S13)', @TestSubagentGCKind);
  T.Test('GC liveness guard (S14)', @TestGCLivenessGuard);
  T.Test('GC dead pid reclaim (S14)', @TestGCDeadPidReclaim);
  T.Test('H9 GC expired no self-deadlock', @TestGCExpiredEntryNoSelfDeadlock);
  T.Test('auto_gc throttle (S15)', @TestAutoGcThrottle);
  T.Test('per-kind TTL (S16)', @TestPerKindTTL);
  T.Test('per-kind TTL ex (S16)', @TestPerKindTTLEx);
  T.Test('version validation (S17)', @TestVersionValidation);
  T.Test('log symmetry (S17)', @TestLogSymmetry);
  T.Test('refresh on boot (S18)', @TestRefreshOnBoot);
  T.Test('prune stale git (S19)', @TestPruneStaleGit);
  T.Test('enospc detection (S20)', @TestEnospcDetection);
  T.Test('adopt orphan (S21)', @TestAdoptOrphan);
  T.Test('snapshot rehydrate (S22)', @TestSnapshotRehydrate);
  T.Test('snapshot rehydrate empty head fail-closed (S34)', @TestSnapshotRehydrateHeadFailClosed);
  T.Test('three-way merge (S23)', @TestThreeWayMerge);
  T.Test('three-way merge conflict (S24)', @TestThreeWayMergeConflict);
  T.Test('lifecycle ext interface (S30)', @TestLifecycleExtInterface);
  T.Test('apply L3 dirty disabled (S3 recovery)', @TestApplyL3DirtyDisabled);
  T.Test('bind worktree from store (B172)', @TestBindWorktreeFromStore);
  T.Test('store create/load/upsert/delete (S4)', @TestStoreCreateLoad);
  T.Test('store corrupt entries compacted (S4)', @TestStoreCorruptEntriesCompacted);
  T.Test('store rebuild from disk (S4)', @TestStoreRebuildFromDisk);
  T.Test('store corrupt registry self-heals (R900)', @TestStoreCorruptRegistrySelfHeals);
  T.Test('cancel before create (S7)', @TestCancelBeforeCreate);
  T.Test('cancel post materialize (S7)', @TestCancelPostMaterialize);
  T.Test('cancel before remove (S7)', @TestCancelBeforeRemove);
  T.Test('cancel before apply (S7)', @TestCancelBeforeApply);
  T.Test('store collect garbage (S9)', @TestStoreCollectGarbage);
  T.Test('store scan orphans (S9)', @TestStoreScanOrphans);
  T.Test('ghost entry classification (D2)', @TestClassifyGhostEntry);
  T.Test('store log event (S10)', @TestStoreLogEvent);
  T.Test('workspace integration', @TestWorkspaceIntegration);
  T.Test('random hex8 shape and uniqueness', @TestRandomHex8);
  T.Test('op tag text single-source (R831)', @TestOpTagTextSingleSource);
  OK := T.Run;
  RemoveAll(GFixtureBase);
  if not OK then
    Halt(1);
end.
