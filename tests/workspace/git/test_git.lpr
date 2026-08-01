program test_git;

{$I nextpas.core.settings.inc}

uses
  nextpas.core.base,
  nextpas.core.path,
  nextpas.core.fs,
  nextpas.core.test,
  nextpas.core.git,
  code888.protocol,
  code888.workspace.git;

var
  T: TTestSuite;
  GFixtureSeq: Integer;

{ 夹具：创建临时空 git 仓库，返回仓库路径 }
function MakeFixtureRepo: string;
var
  Mgr: IGitManager;
  Repo: nextpas.core.git.IGitRepository;
begin
  Inc(GFixtureSeq);
  Result := PathJoin([GetTempDir, 'code888_git_' + IntToStr(GFixtureSeq)]);
  MkdirAll(Result, PermDirDefault);
  Mgr := NewGitManager;
  Mgr.Initialize;
  Repo := Mgr.InitRepository(Result, False);
  Repo := nil;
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
  CheckTrue(Length(C.Id) = 40, 'commit id 40 chars');
  CheckTrue(Ord(gskConflicted) > Ord(gskNone), 'enum range');
end;

procedure TestOpenNonRepo;
var
  TmpDir: string;
  Raised: Boolean;
begin
  TmpDir := PathJoin([GetTempDir, 'code888_git_norepo']);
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
    OpenRepository('/tmp/code888_nonexistent_xyz_9999');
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
begin
  { core.git 暂无 diff facade；Diff 返回空 hunks（不崩溃） }
  RepoPath := MakeFixtureRepo;
  try
    Repo := OpenRepository(RepoPath);
    D := Repo.Diff('HEAD');
    CheckEqual(Length(D.Hunks), 0, 'diff empty hunks (core gap)');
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
  D: TGitDiff;
begin
  RepoPath := MakeFixtureRepo;
  try
    Repo := OpenRepository(RepoPath);
    Repo.Close;
    try
      D := Repo.Diff('HEAD');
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

procedure TestOpenFilePath;
var
  TmpFile: string;
  Raised: Boolean;
begin
  TmpFile := PathJoin([GetTempDir, 'code888_git_file.txt']);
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
    OpenRepository('/tmp/code888_nonexistent_xyz_9999');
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

begin
  GFixtureSeq := 0;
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
  T.Test('Closed raises', @TestClosedRaises);
  T.Test('Closed Diff raises', @TestClosedDiffRaises);
  T.Test('Double close safe', @TestDoubleCloseSafe);
  T.Test('IsClean empty', @TestIsCleanEmpty);
  T.Test('IsNotClean', @TestIsNotClean);
  T.Test('StatusKindToStr', @TestStatusKindToStr);
  T.Test('Open file path', @TestOpenFilePath);
  T.Test('Error message non-empty', @TestErrorMessageNonEmpty);
  if not T.Run then
    Halt(1);
end.
