program test_git;

{$I nextpas.core.settings.inc}

uses
  nextpas.core.base,
  nextpas.core.text.conv,
  nextpas.core.path,
  nextpas.core.fs,
  nextpas.core.test,
  nextpas.core.process,
  nextpas.core.git,
  code888.protocol,
  code888.workspace.git;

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

{ 夹具：创建临时空 git 仓库，返回仓库路径 }
function MakeFixtureRepo: string;
var
  Mgr: IGitManager;
begin
  Inc(GFixtureSeq);
  Result := FxPath('code888_git_' + IntToStr(GFixtureSeq));
  MkdirAll(Result, PermDirDefault);
  Mgr := NewGitManager;
  Mgr.Initialize;
  Mgr.InitRepository(Result, False);
end;

{ git CLI 助手（仅测试夹具用，模块正式路径仍只走 nextpas.core.git） }
procedure GitOk(const ADir: string; const AArgs: array of string);
var
  Out: TProcessOutput;
begin
  Out := nextpas.core.process.RunIn('/usr/bin/git', AArgs, ADir);
  CheckEqual(0, Out.ExitCode, 'git ' + AArgs[0] + ': ' + Out.StdErr);
end;

{ 夹具：init + 1 commit + 1 个未提交变更（Diff('HEAD') 有 hunks；Log 有 1 条） }
function MakeChangedRepo: string;
begin
  Inc(GFixtureSeq);
  Result := FxPath('code888_git_' + IntToStr(GFixtureSeq));
  MkdirAll(Result, PermDirDefault);
  GitOk(Result, ['init']);
  GitOk(Result, ['config', 'user.name', 'Code888 Tester']);
  GitOk(Result, ['config', 'user.email', 'code888@example.invalid']);
  WriteFileText(PathJoin([Result, 'seed.txt']),
    'line1' + LineEnding + 'line2' + LineEnding);
  GitOk(Result, ['add', 'seed.txt']);
  GitOk(Result, ['commit', '-m', 'seed commit']);
  { 留下未提交变更：改 1 行 + 增 1 行 }
  WriteFileText(PathJoin([Result, 'seed.txt']),
    'line1' + LineEnding + 'line2-changed' + LineEnding + 'line3' + LineEnding);
end;

{ 夹具：init + 2 commits（c1 建 seed.txt 3 行；c2 改 seed.txt 第 2 行 + 新增 extra.txt） }
function MakeTwoCommitRepo: string;
begin
  Inc(GFixtureSeq);
  Result := FxPath('code888_git_' + IntToStr(GFixtureSeq));
  MkdirAll(Result, PermDirDefault);
  GitOk(Result, ['init']);
  GitOk(Result, ['config', 'user.name', 'Code888 Tester']);
  GitOk(Result, ['config', 'user.email', 'code888@example.invalid']);
  WriteFileText(PathJoin([Result, 'seed.txt']),
    'line1' + LineEnding + 'line2' + LineEnding + 'line3' + LineEnding);
  GitOk(Result, ['add', 'seed.txt']);
  GitOk(Result, ['commit', '-m', 'seed commit']);
  WriteFileText(PathJoin([Result, 'seed.txt']),
    'line1' + LineEnding + 'line2-changed' + LineEnding + 'line3' + LineEnding);
  WriteFileText(PathJoin([Result, 'extra.txt']), 'extra content');
  GitOk(Result, ['add', '.']);
  GitOk(Result, ['commit', '-m', 'second commit']);
end;

procedure CleanupRepo(const APath: string);
begin
  if (APath <> '') and Exists(APath) then
    RemoveAll(APath);
end;

procedure TestCompileTypes;
var
  E: TGitStatusEntry;
  D: TGitDiff;
  C: TGitCommit;
begin
  E.Path := 'x'; E.Index := gskNone; E.Workdir := gskNew;
  SetLength(D.Hunks, 0);
  C.Id := '0123456789abcdef0123456789abcdef01234567';
  C.Message := 'msg'; C.Author := 'a'; C.Date := '';
  CheckTrue(E.Path = 'x', 'status path roundtrip');
  CheckTrue((E.Index = gskNone) and (E.Workdir = gskNew), 'status sides');
  CheckTrue(Length(D.Hunks) = 0, 'empty diff no hunks');
  CheckTrue(Length(C.Id) = 40, 'commit id 40 chars');
  CheckTrue(Ord(gskConflicted) > Ord(gskNone), 'enum range');
end;

procedure TestOpenNonRepo;
var
  TmpDir: string;
  Raised: Boolean;
begin
  TmpDir := FxPath('code888_git_norepo');
  MkdirAll(TmpDir, PermDirDefault);
  try
    try
      OpenRepository(TmpDir);
      Raised := False;
    except
      on E: EGitError do
        Raised := True;
    end;
    CheckTrue(Raised, 'non-repo raises EGitError');
  finally
    RemoveAll(TmpDir);
  end;
end;

procedure TestOpenNotExist;
var
  Raised: Boolean;
begin
  try
    OpenRepository(PathJoin2(GetTempDir, 'code888_nonexistent_xyz_9999'));
    Raised := False;
  except
    on E: EGitError do
      Raised := True;
  end;
  CheckTrue(Raised, 'nonexistent path raises EGitError');
end;

procedure TestOpenValidRepo;
var
  RepoPath: string;
  Repo: IGitRepository;
begin
  RepoPath := MakeFixtureRepo;
  try
    Repo := OpenRepository(RepoPath);
    CheckTrue(Repo.IsOpen, 'repo open');
    CheckTrue(Repo.Path <> '', 'path non-empty');
    Repo.Close;
    CheckFalse(Repo.IsOpen, 'repo closed');
  finally
    CleanupRepo(RepoPath);
  end;
end;

procedure TestStatusEmptyRepo;
var
  RepoPath: string;
  Repo: IGitRepository;
  Entries: TGitStatusEntryArray;
begin
  RepoPath := MakeFixtureRepo;
  try
    Repo := OpenRepository(RepoPath);
    Entries := Repo.Status;
    CheckTrue(Length(Entries) >= 0, 'status returns array');
    Repo.Close;
  finally
    CleanupRepo(RepoPath);
  end;
end;

procedure TestStatusAfterWrite;
var
  RepoPath: string;
  Repo: IGitRepository;
  Entries: TGitStatusEntryArray;
  I, Found: Integer;
begin
  RepoPath := MakeFixtureRepo;
  try
    WriteFileText(PathJoin([RepoPath, 'newfile.txt']), 'data');
    Repo := OpenRepository(RepoPath);
    Entries := Repo.Status;
    Found := 0;
    for I := 0 to High(Entries) do
      if Entries[I].Path = 'newfile.txt' then
        Inc(Found);
    CheckTrue(Found >= 1, 'status sees new untracked file');
    if Found >= 1 then
    begin
      { untracked 文件 workdir 侧应为 New }
      for I := 0 to High(Entries) do
        if Entries[I].Path = 'newfile.txt' then
          CheckEqual(Ord(Entries[I].Workdir), Ord(gskNew), 'untracked workdir=New');
    end;
    Repo.Close;
  finally
    CleanupRepo(RepoPath);
  end;
end;

procedure TestStatusIndexWorkdirFields;
var
  RepoPath: string;
  Repo: IGitRepository;
  Entries: TGitStatusEntryArray;
begin
  RepoPath := MakeFixtureRepo;
  try
    Repo := OpenRepository(RepoPath);
    Entries := Repo.Status;
    { 空仓库 + 无文件 -> entries 可能空或全 None；不崩溃 }
    if Length(Entries) > 0 then
    begin
      CheckTrue(Entries[0].Path <> '', 'entry path readable');
      { index 和 workdir 字段均可读（枚举值合法） }
      CheckTrue(Ord(Entries[0].Index) >= Ord(gskNone), 'index field valid');
      CheckTrue(Ord(Entries[0].Workdir) >= Ord(gskNone), 'workdir field valid');
    end;
    Repo.Close;
  finally
    CleanupRepo(RepoPath);
  end;
end;

procedure TestLogZero;
var
  RepoPath: string;
  Repo: IGitRepository;
  Commits: TGitCommitArray;
begin
  RepoPath := MakeFixtureRepo;
  try
    Repo := OpenRepository(RepoPath);
    Commits := Repo.Log(0);
    CheckEqual(Length(Commits), 0, 'Log(0) empty');
    Repo.Close;
  finally
    CleanupRepo(RepoPath);
  end;
end;

procedure TestLogNegative;
var
  RepoPath: string;
  Repo: IGitRepository;
  Commits: TGitCommitArray;
begin
  RepoPath := MakeFixtureRepo;
  try
    Repo := OpenRepository(RepoPath);
    Commits := Repo.Log(-5);
    CheckEqual(Length(Commits), 0, 'Log(negative) empty');
    Repo.Close;
  finally
    CleanupRepo(RepoPath);
  end;
end;

procedure TestLogLargeCount;
var
  RepoPath: string;
  Repo: IGitRepository;
  Commits: TGitCommitArray;
begin
  RepoPath := MakeFixtureRepo;
  try
    Repo := OpenRepository(RepoPath);
    Commits := Repo.Log(10000);
    CheckTrue(Length(Commits) <= 10000, 'Log large bounded');
    Repo.Close;
  finally
    CleanupRepo(RepoPath);
  end;
end;

procedure TestDiffReturnsStruct;
var
  RepoPath: string;
  Repo: IGitRepository;
  D: TGitDiff;
  HasAdd, HasDel: Boolean;
  H, L: Integer;
begin
  { 有变更仓库：Diff('HEAD') 应返回可遍历 hunks（TC-FUNC-003） }
  RepoPath := MakeChangedRepo;
  try
    Repo := OpenRepository(RepoPath);
    D := Repo.Diff('HEAD');
    CheckTrue(Length(D.Hunks) >= 1, 'diff reports at least one hunk for changed repo');
    HasAdd := False;
    HasDel := False;
    for H := 0 to High(D.Hunks) do
      for L := 0 to High(D.Hunks[H].Lines) do
        if Length(D.Hunks[H].Lines[L]) > 0 then
        begin
          if D.Hunks[H].Lines[L][1] = '+' then
            HasAdd := True;
          if D.Hunks[H].Lines[L][1] = '-' then
            HasDel := True;
        end;
    CheckTrue(HasAdd and HasDel, 'hunk lines carry + and - prefixes');
    Repo.Close;
  finally
    CleanupRepo(RepoPath);
  end;
end;

procedure TestLogCommitIdHex;
var
  RepoPath: string;
  Repo: IGitRepository;
  Commits: TGitCommitArray;
  I: Integer;
  Id: string;
  AllHex: Boolean;
begin
  { TC-FUNC-005：Log 首条 id 40 hex [0-9a-f] }
  RepoPath := MakeChangedRepo;
  try
    Repo := OpenRepository(RepoPath);
    Commits := Repo.Log(1);
    CheckEqual(1, Length(Commits), 'Log(1) returns one commit');
    if Length(Commits) = 0 then
    begin
      Repo.Close;
      Exit;
    end;
    Id := Commits[0].Id;
    CheckEqual(40, Length(Id), 'commit id length 40');
    AllHex := True;
    for I := 1 to Length(Id) do
      if not (Id[I] in ['0'..'9', 'a'..'f']) then
        AllHex := False;
    CheckTrue(AllHex, 'commit id chars in [0-9a-f]');
    CheckTrue(Commits[0].Message <> '', 'commit message readable');
    Repo.Close;
  finally
    CleanupRepo(RepoPath);
  end;
end;

procedure TestDiffInvalidRefRaises;
var
  RepoPath: string;
  Repo: IGitRepository;
  Raised: Boolean;
begin
  { TC-EDGE-003：Diff 非法 ref -> EGitError（core 透传） }
  RepoPath := MakeChangedRepo;
  try
    Repo := OpenRepository(RepoPath);
    try
      Repo.Diff('not-a-ref-xyz');
      Raised := False;
    except
      on E: EGitError do
        Raised := True;
    end;
    CheckTrue(Raised, 'Diff with invalid ref raises EGitError');
    Repo.Close;
  finally
    CleanupRepo(RepoPath);
  end;
end;

procedure TestClosedRaises;
var
  RepoPath: string;
  Repo: IGitRepository;
  Raised: Boolean;
begin
  RepoPath := MakeFixtureRepo;
  try
    Repo := OpenRepository(RepoPath);
    Repo.Close;
    try
      Repo.Status;
      Raised := False;
    except
      on E: EGitError do
        Raised := True;
    end;
    CheckTrue(Raised, 'Status after Close raises EGitError');
  finally
    CleanupRepo(RepoPath);
  end;
end;

procedure TestClosedDiffRaises;
var
  RepoPath: string;
  Repo: IGitRepository;
  Raised: Boolean;
begin
  RepoPath := MakeFixtureRepo;
  try
    Repo := OpenRepository(RepoPath);
    Repo.Close;
    try
      Repo.Diff('HEAD');
      Raised := False;
    except
      on E: EGitError do
        Raised := True;
    end;
    CheckTrue(Raised, 'Diff after Close raises EGitError');
  finally
    CleanupRepo(RepoPath);
  end;
end;

procedure TestDoubleCloseSafe;
var
  RepoPath: string;
  Repo: IGitRepository;
begin
  RepoPath := MakeFixtureRepo;
  try
    Repo := OpenRepository(RepoPath);
    Repo.Close;
    Repo.Close;
    CheckFalse(Repo.IsOpen, 'double close safe');
  finally
    CleanupRepo(RepoPath);
  end;
end;

procedure TestIsCleanEmpty;
var
  RepoPath: string;
  Repo: IGitRepository;
begin
  RepoPath := MakeFixtureRepo;
  try
    Repo := OpenRepository(RepoPath);
    { 空仓库无工作树变更 -> clean }
    CheckTrue(Repo.IsClean, 'empty repo clean');
    Repo.Close;
  finally
    CleanupRepo(RepoPath);
  end;
end;

procedure TestIsNotClean;
var
  RepoPath: string;
  Repo: IGitRepository;
begin
  RepoPath := MakeFixtureRepo;
  try
    WriteFileText(PathJoin([RepoPath, 'dirty.txt']), 'x');
    Repo := OpenRepository(RepoPath);
    CheckFalse(Repo.IsClean, 'repo with untracked not clean');
    Repo.Close;
  finally
    CleanupRepo(RepoPath);
  end;
end;

procedure TestStatusKindToStr;
begin
  CheckEqual(GitStatusKindToStr(gskNone), 'none', 'none str');
  CheckEqual(GitStatusKindToStr(gskNew), 'new', 'new str');
  CheckEqual(GitStatusKindToStr(gskModified), 'modified', 'modified str');
  CheckEqual(GitStatusKindToStr(gskConflicted), 'conflicted', 'conflicted str');
  CheckEqual(GitStatusKindToStr(gskDeleted), 'deleted', 'deleted str');
end;

procedure TestFlagToKindMatrix;
begin
  CheckTrue(FlagToIndexKind([gsIndexNew]) = gskNew, 'index new');
  CheckTrue(FlagToIndexKind([gsIndexModified]) = gskModified, 'index modified');
  CheckTrue(FlagToIndexKind([gsIndexDeleted]) = gskDeleted, 'index deleted');
  CheckTrue(FlagToIndexKind([gsIndexRenamed]) = gskRenamed, 'index renamed');
  CheckTrue(FlagToIndexKind([gsIndexTypeChange]) = gskTypeChange, 'index typechange');
  CheckTrue(FlagToWorkdirKind([gsWtNew]) = gskNew, 'wt new');
  CheckTrue(FlagToWorkdirKind([gsWtModified]) = gskModified, 'wt modified');
  CheckTrue(FlagToWorkdirKind([gsWtDeleted]) = gskDeleted, 'wt deleted');
  CheckTrue(FlagToWorkdirKind([gsWtRenamed]) = gskRenamed, 'wt renamed');
  CheckTrue(FlagToWorkdirKind([gsWtTypeChange]) = gskTypeChange, 'wt typechange');
  CheckTrue(FlagToWorkdirKind([gsIgnored]) = gskIgnored, 'wt ignored');
  CheckTrue(FlagToIndexKind([gsConflicted, gsIndexModified]) = gskConflicted,
    'index conflict first');
  CheckTrue(FlagToWorkdirKind([gsConflicted, gsWtModified]) = gskConflicted,
    'wt conflict first');
  CheckTrue(FlagToIndexKind([gsWtModified]) = gskNone, 'index hides wt flag');
  CheckTrue(FlagToIndexKind([gsIgnored]) = gskNone, 'index hides ignored');
  CheckTrue(FlagToWorkdirKind([gsIndexModified]) = gskNone, 'wt hides index flag');
  CheckTrue(FlagToIndexKind([]) = gskNone, 'index empty none');
  CheckTrue(FlagToWorkdirKind([]) = gskNone, 'wt empty none');
end;

procedure TestOpenFilePath;
var
  TmpFile: string;
  Raised: Boolean;
begin
  TmpFile := FxPath('code888_git_file.txt');
  WriteFileText(TmpFile, 'not a dir');
  try
    try
      OpenRepository(TmpFile);
      Raised := False;
    except
      on E: EGitError do
        Raised := True;
    end;
    CheckTrue(Raised, 'file path raises EGitError');
  finally
    RemoveAll(TmpFile);
  end;
end;

procedure TestErrorMessageNonEmpty;
var
  Raised: Boolean;
  Msg: string;
begin
  try
    OpenRepository(PathJoin2(GetTempDir, 'code888_nonexistent_xyz_9999'));
    Raised := False;
  except
    on E: EGitError do
    begin
      Raised := True;
      Msg := E.Message;
    end;
  end;
  CheckTrue(Raised, 'raised');
  CheckTrue(Msg <> '', 'error message non-empty');
end;

function HunkHasContextLine(const D: TGitDiff): Boolean;
var
  H, L: Integer;
begin
  Result := False;
  for H := 0 to High(D.Hunks) do
    for L := 0 to High(D.Hunks[H].Lines) do
      if (Length(D.Hunks[H].Lines[L]) > 0) and (D.Hunks[H].Lines[L][1] = ' ') then
        Exit(True);
end;

procedure TestDiffExOptions;
var
  RepoPath: string;
  Repo: code888.workspace.git.IGitRepository;
  D: TGitDiff;
  LPaths: TStringArray;
begin
  { M5+：树间参数化 diff — 路径过滤 + unified 行数（TC-FUNC-009） }
  RepoPath := MakeTwoCommitRepo;
  try
    Repo := OpenRepository(RepoPath);
    SetLength(LPaths, 1);
    LPaths[0] := 'seed.txt';
    D := Repo.DiffEx('HEAD~1', 'HEAD', -1, LPaths);
    CheckEqual(1, Length(D.Hunks), 'path filter keeps only seed.txt hunks');
    D := Repo.DiffEx('HEAD~1', 'HEAD', -1, []);
    CheckEqual(2, Length(D.Hunks), 'no filter reports seed + extra hunks');
    D := Repo.DiffEx('HEAD~1', 'HEAD', 0, LPaths);
    CheckTrue(not HunkHasContextLine(D), 'unified=0 drops context lines');
    D := Repo.DiffEx('HEAD~1', 'HEAD', -1, LPaths);
    CheckTrue(HunkHasContextLine(D), 'default unified keeps context lines');
    Repo.Close;
  finally
    CleanupRepo(RepoPath);
  end;
end;

procedure TestBlameFile;
var
  RepoPath: string;
  Repo: code888.workspace.git.IGitRepository;
  B: TGitBlame;
  I: Integer;
begin
  { M5+：逐行归属 — hunk 结构 + 40-hex id + orig path（TC-FUNC-010） }
  RepoPath := MakeTwoCommitRepo;
  try
    Repo := OpenRepository(RepoPath);
    B := Repo.Blame('seed.txt');
    CheckEqual('seed.txt', B.Path, 'blame path');
    CheckTrue(Length(B.Hunks) >= 1, 'blame exposes hunks');
    for I := 0 to High(B.Hunks) do
    begin
      CheckEqual(40, Length(B.Hunks[I].FinalCommitId), 'blame final commit id 40 hex');
      CheckEqual('seed.txt', B.Hunks[I].OrigPath, 'blame orig path');
      CheckTrue(B.Hunks[I].LinesInHunk >= 1, 'blame hunk lines >= 1');
    end;
    B := Repo.Blame('nope.txt');
    CheckEqual(0, Length(B.Hunks), 'blame missing path returns empty hunks');
    Repo.Close;
  finally
    CleanupRepo(RepoPath);
  end;
end;

procedure TestGitDiscoverFindsRepo;
var
  RepoPath: string;
begin
  RepoPath := MakeFixtureRepo;
  try
    CheckTrue(GitDiscoverRepository(RepoPath) <> '', 'discover hits inside repo');
    CheckTrue(GitIsRepository(RepoPath), 'is-repository true inside repo');
  finally
    CleanupRepo(RepoPath);
  end;
end;

procedure TestGitDiscoverNonRepo;
var
  TmpDir: string;
begin
  TmpDir := FxPath('code888_git_plainsub');
  MkdirAll(TmpDir, PermDirDefault);
  try
    CheckEqual('', GitDiscoverRepository(TmpDir), 'discover misses outside repo');
    CheckFalse(GitIsRepository(TmpDir), 'is-repository false outside repo');
    CheckFalse(GitIsRepository(''), 'is-repository false on empty');
    CheckFalse(GitIsRepository(PathJoin2(GetTempDir, 'code888_nonexistent_xyz_9999')),
      'is-repository false on missing path');
  finally
    RemoveAll(TmpDir);
  end;
end;

{ B158: 主仓根归一——主仓自返、linked 树回主仓、非仓回空 }
procedure TestGitMainRoot;
var
  RepoPath, WtPath: string;
begin
  RepoPath := MakeChangedRepo;
  try
    CheckEqual(RepoPath, GitMainRoot(RepoPath), 'main root returns itself');
    WtPath := FxPath('code888_gitwt_' + IntToStr(GFixtureSeq));
    GitOk(RepoPath, ['worktree', 'add', '--detach', WtPath, 'HEAD']);
    try
      CheckEqual(RepoPath, GitMainRoot(WtPath), 'linked worktree resolves to main root');
    finally
      GitOk(RepoPath, ['worktree', 'remove', '--force', WtPath]);
    end;
    CheckEqual('', GitMainRoot(PathJoin2(GetTempDir, 'code888_nonexistent_xyz_9999')), 'non-repo empty');
  finally
    CleanupRepo(RepoPath);
  end;
end;

begin
  GFixtureSeq := 0;
  GFixtureBase := TempDir('', 'code888_gitbase');
  T := TTestSuite.Create('code888.workspace.git');
  T.Test('Compile types', @TestCompileTypes);
  T.Test('Open non-repo', @TestOpenNonRepo);
  T.Test('Open nonexistent', @TestOpenNotExist);
  T.Test('Open valid repo', @TestOpenValidRepo);
  T.Test('Status empty repo', @TestStatusEmptyRepo);
  T.Test('Status after write', @TestStatusAfterWrite);
  T.Test('Status index/workdir fields', @TestStatusIndexWorkdirFields);
  T.Test('Log(0)', @TestLogZero);
  T.Test('Log(negative)', @TestLogNegative);
  T.Test('Log large count', @TestLogLargeCount);
  T.Test('Diff returns struct', @TestDiffReturnsStruct);
  T.Test('Log commit id 40 hex', @TestLogCommitIdHex);
  T.Test('Diff invalid ref raises', @TestDiffInvalidRefRaises);
  T.Test('Closed raises', @TestClosedRaises);
  T.Test('Closed Diff raises', @TestClosedDiffRaises);
  T.Test('Double close safe', @TestDoubleCloseSafe);
  T.Test('IsClean empty', @TestIsCleanEmpty);
  T.Test('IsNotClean', @TestIsNotClean);
  T.Test('StatusKindToStr', @TestStatusKindToStr);
  T.Test('FlagToKind matrix', @TestFlagToKindMatrix);
  T.Test('Open file path', @TestOpenFilePath);
  T.Test('Error message non-empty', @TestErrorMessageNonEmpty);
  T.Test('DiffEx pathspec and unified', @TestDiffExOptions);
  T.Test('Blame file', @TestBlameFile);
  T.Test('Discover finds repo', @TestGitDiscoverFindsRepo);
  T.Test('Discover non-repo fail-closed', @TestGitDiscoverNonRepo);
  T.Test('Main root normalization (B158)', @TestGitMainRoot);
  OK := T.Run;
  RemoveAll(GFixtureBase);
  if not OK then
    Halt(1);
end.
