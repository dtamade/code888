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
  F: TGitDiffFile;
  C: TGitCommit;
begin
  E.Path := 'x'; E.Index := gskNone; E.Workdir := gskNew;
  SetLength(D.Hunks, 0);
  SetLength(D.Files, 0);
  F.OldPath := 'a'; F.NewPath := 'b'; F.Additions := 1; F.Deletions := 0;
  SetLength(F.Hunks, 0);
  C.Id := '0123456789abcdef0123456789abcdef01234567';
  C.Message := 'msg'; C.Author := 'a'; C.Date := '';
  CheckTrue(E.Path = 'x', 'status path roundtrip');
  CheckTrue((E.Index = gskNone) and (E.Workdir = gskNew), 'status sides');
  CheckTrue(Length(D.Hunks) = 0, 'empty diff no hunks');
  CheckTrue(Length(D.Files) = 0, 'empty diff no files');
  CheckTrue((F.OldPath = 'a') and (F.NewPath = 'b'), 'diff file paths');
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
    OpenRepository(FxPath('code888_nonexistent_xyz_9999'));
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

{ T7.4 L1：工作区 diff（unified=0 + 路径过滤）——git gutter 的数据面。
  断言：只回传过滤后的文件、hunk 新侧行号可直接当 gutter 行索引、
  增删行前缀齐全。 }
procedure TestDiffWorkingTreeUnifiedZero;
var
  RepoPath: string;
  Repo: IGitRepository;
  D: TGitDiff;
  H, L, FileIdx: Integer;
  HasDel, HasAdd: Boolean;
  NewStart, NewCount: Integer;
begin
  RepoPath := MakeChangedRepo;
  WriteFileText(PathJoin([RepoPath, 'extra.txt']),
    'extra changed' + LineEnding);
  try
    Repo := OpenRepository(RepoPath);
    D := Repo.DiffWorkdir('HEAD', 0, ['seed.txt']);
    CheckEqual(1, Length(D.Files), 'path filter keeps only seed.txt');
    CheckTrue(Length(D.Hunks) >= 1, 'flat compat view also filled');
    FileIdx := 0;
    CheckTrue(D.Files[FileIdx].NewPath = 'seed.txt',
      'new path is repo-relative');
    CheckTrue(Length(D.Files[FileIdx].Hunks) >= 1, 'at least one hunk');
    CheckTrue(D.Files[FileIdx].Additions >= 2, 'two added lines');
    CheckTrue(D.Files[FileIdx].Deletions >= 1, 'one deleted line');
    HasAdd := False;
    HasDel := False;
    NewStart := D.Files[FileIdx].Hunks[0].NewStart;
    NewCount := D.Files[FileIdx].Hunks[0].NewCount;
    for H := 0 to High(D.Files[FileIdx].Hunks) do
      for L := 0 to High(D.Files[FileIdx].Hunks[H].Lines) do
        if D.Files[FileIdx].Hunks[H].Lines[L] <> '' then
        begin
          if D.Files[FileIdx].Hunks[H].Lines[L][1] = '+' then
            HasAdd := True;
          if D.Files[FileIdx].Hunks[H].Lines[L][1] = '-' then
            HasDel := True;
        end;
    CheckTrue(HasAdd and HasDel, 'hunk carries both prefixes');
    CheckEqual(2, NewStart, 'new-side start is 1-based line 2');
    CheckEqual(2, NewCount, 'changed + added line count');
    Repo.Close;
  finally
    CleanupRepo(RepoPath);
  end;
end;

{ T7.4 L2：单行 blame 归属（真仓库）：行号 1-based、作者/摘要来自提交。 }
procedure TestBlameLineAttribution;
var
  RepoPath: string;
  Repo: IGitRepository;
  Info: TGitBlameLineInfo;
begin
  RepoPath := MakeChangedRepo;
  try
    Repo := OpenRepository(RepoPath);
    CheckTrue(Repo.BlameLine('seed.txt', 1, Info), 'line 1 attributed');
    CheckTrue(Info.Found, 'found flag');
    CheckEqual(40, Length(Info.CommitId), 'commit id 40 hex');
    CheckTrue(Pos('Code888 Tester', Info.Author) > 0, 'author name present');
    CheckEqual('seed commit', Info.Summary, 'short message');
    CheckFalse(Repo.BlameLine('seed.txt', 0, Info), 'line 0 rejected');
    CheckFalse(Repo.BlameLine('seed.txt', 999, Info), 'beyond EOF rejected');
    CheckFalse(Repo.BlameLine('nope.txt', 1, Info), 'missing path rejected');
    CheckFalse(Info.Found, 'failed call clears info');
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
  Msg: string;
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
      begin
        Raised := True;
        Msg := E.Message;
      end;
    end;
    CheckTrue(Raised, 'Status after Close raises EGitError');
    CheckTrue(Pos('closed:', Msg) = 1, 'Status closed prefix');
    try
      Repo.IsClean;
      Raised := False;
    except
      on E: EGitError do
      begin
        Raised := True;
        Msg := E.Message;
      end;
    end;
    CheckTrue(Raised, 'IsClean after Close raises EGitError');
    CheckTrue(Pos('closed:', Msg) = 1, 'IsClean closed prefix');
    try
      Repo.Path;
      Raised := False;
    except
      on E: EGitError do
      begin
        Raised := True;
        Msg := E.Message;
      end;
    end;
    CheckTrue(Raised, 'Path after Close raises EGitError');
    CheckTrue(Pos('closed:', Msg) = 1, 'Path closed prefix');
    try
      Repo.Blame('seed.txt');
      Raised := False;
    except
      on E: EGitError do
      begin
        Raised := True;
        Msg := E.Message;
      end;
    end;
    CheckTrue(Raised, 'Blame after Close raises EGitError');
    CheckTrue(Pos('closed:', Msg) = 1, 'Blame closed prefix');
    try
      Repo.Log(1);
      Raised := False;
    except
      on E: EGitError do
      begin
        Raised := True;
        Msg := E.Message;
      end;
    end;
    CheckTrue(Raised, 'Log after Close raises EGitError');
    CheckTrue(Pos('closed:', Msg) = 1, 'Log closed prefix');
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
    OpenRepository(FxPath('code888_nonexistent_xyz_9999'));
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
    CheckFalse(GitIsRepository(FxPath('code888_nonexistent_xyz_9999')),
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
    CheckEqual('', GitMainRoot(FxPath('code888_nonexistent_xyz_9999')), 'non-repo empty');
  finally
    CleanupRepo(RepoPath);
  end;
end;

{ TC-FUNC-008：干净树空 diff — hunks 与 Files 双空不崩 }
procedure TestDiffEmptyCleanTree;
var
  RepoPath: string;
  Repo: code888.workspace.git.IGitRepository;
  D: TGitDiff;
begin
  RepoPath := MakeTwoCommitRepo;
  try
    Repo := OpenRepository(RepoPath);
    D := Repo.Diff('HEAD');
    CheckEqual(0, Length(D.Hunks), 'clean tree flat hunks empty');
    CheckEqual(0, Length(D.Files), 'clean tree files empty');
    Repo.Close;
  finally
    CleanupRepo(RepoPath);
  end;
end;

{ T3 IsClean 三细分：staged-only 计入 / workdir-only 计入 / ignored-only 不计入 }
procedure TestIsCleanStagedOnly;
var
  RepoPath: string;
  Repo: code888.workspace.git.IGitRepository;
begin
  RepoPath := MakeFixtureRepo;
  try
    GitOk(RepoPath, ['config', 'user.name', 'Code888 Tester']);
    GitOk(RepoPath, ['config', 'user.email', 'code888@example.invalid']);
    WriteFileText(PathJoin([RepoPath, 'staged.txt']), 'staged data');
    GitOk(RepoPath, ['add', 'staged.txt']);
    Repo := OpenRepository(RepoPath);
    CheckFalse(Repo.IsClean, 'staged-only not clean');
    Repo.Close;
  finally
    CleanupRepo(RepoPath);
  end;
end;

procedure TestIsCleanWorkdirOnly;
var
  RepoPath: string;
  Repo: code888.workspace.git.IGitRepository;
begin
  RepoPath := MakeTwoCommitRepo;
  try
    WriteFileText(PathJoin([RepoPath, 'seed.txt']),
      'line1' + LineEnding + 'line2-WT' + LineEnding + 'line3' + LineEnding);
    Repo := OpenRepository(RepoPath);
    CheckFalse(Repo.IsClean, 'workdir-only not clean');
    Repo.Close;
  finally
    CleanupRepo(RepoPath);
  end;
end;

procedure TestIsCleanIgnoredOnly;
var
  RepoPath: string;
  Repo: code888.workspace.git.IGitRepository;
begin
  { .gitignore 已提交后，仅 ignored.txt（被忽略）不计入 dirty }
  RepoPath := MakeFixtureRepo;
  try
    GitOk(RepoPath, ['config', 'user.name', 'Code888 Tester']);
    GitOk(RepoPath, ['config', 'user.email', 'code888@example.invalid']);
    WriteFileText(PathJoin([RepoPath, '.gitignore']), 'ignored.txt' + LineEnding);
    GitOk(RepoPath, ['add', '.gitignore']);
    GitOk(RepoPath, ['commit', '-m', 'ignore rule']);
    WriteFileText(PathJoin([RepoPath, 'ignored.txt']), 'ignored data');
    Repo := OpenRepository(RepoPath);
    CheckTrue(Repo.IsClean, 'ignored-only still clean');
    Repo.Close;
  finally
    CleanupRepo(RepoPath);
  end;
end;

{ T3 Log：空仓返空；多提交新→旧顺序；截断 ACount 生效 }
procedure TestLogEmptyRepo;
var
  RepoPath: string;
  Repo: code888.workspace.git.IGitRepository;
  Commits: TGitCommitArray;
begin
  RepoPath := MakeFixtureRepo;
  try
    Repo := OpenRepository(RepoPath);
    Commits := Repo.Log(10);
    CheckEqual(0, Length(Commits), 'empty repo log empty, not error');
    Repo.Close;
  finally
    CleanupRepo(RepoPath);
  end;
end;

procedure TestLogMultiOrderTruncate;
var
  RepoPath: string;
  Repo: code888.workspace.git.IGitRepository;
  All, One: TGitCommitArray;
begin
  RepoPath := MakeTwoCommitRepo;
  try
    Repo := OpenRepository(RepoPath);
    All := Repo.Log(10);
    CheckEqual(2, Length(All), 'two commits returned');
    CheckTrue(All[0].Message <> '', 'newest message readable');
    CheckTrue(All[1].Message <> '', 'older message readable');
    CheckTrue(All[0].Id <> All[1].Id, 'commit ids distinct');
    One := Repo.Log(1);
    CheckEqual(1, Length(One), 'Log(1) truncates');
    CheckEqual(All[0].Id, One[0].Id, 'truncate keeps newest-first head');
    Repo.Close;
  finally
    CleanupRepo(RepoPath);
  end;
end;

{ T3 DiffEx 非法 ref 对 → EGitError 前缀 invalid-ref }
procedure TestDiffExInvalidRefs;
var
  RepoPath: string;
  Repo: code888.workspace.git.IGitRepository;
  Raised: Boolean;
  Msg: string;
begin
  RepoPath := MakeTwoCommitRepo;
  try
    Repo := OpenRepository(RepoPath);
    try
      Repo.DiffEx('not-a-ref-xyz', 'also-bad-ref', -1, []);
      Raised := False;
    except
      on E: EGitError do
      begin
        Raised := True;
        Msg := E.Message;
      end;
    end;
    CheckTrue(Raised, 'DiffEx invalid ref pair raises EGitError');
    CheckTrue(Pos('invalid-ref:', Msg) = 1, 'DiffEx error prefix invalid-ref');
    Repo.Close;
  finally
    CleanupRepo(RepoPath);
  end;
end;

{ G1 文件分片归因：两文件 diff 归因到文件（Files=2，路径/计数可分） }
procedure TestDiffFileAttribution;
var
  RepoPath: string;
  Repo: code888.workspace.git.IGitRepository;
  D: TGitDiff;
  I, SeedIdx, ExtraIdx: Integer;
begin
  RepoPath := MakeTwoCommitRepo;
  try
    Repo := OpenRepository(RepoPath);
    D := Repo.DiffEx('HEAD~1', 'HEAD', -1, []);
    CheckEqual(2, Length(D.Files), 'two files attributed');
    SeedIdx := -1;
    ExtraIdx := -1;
    for I := 0 to High(D.Files) do
    begin
      if D.Files[I].NewPath = 'seed.txt' then
        SeedIdx := I;
      if D.Files[I].NewPath = 'extra.txt' then
        ExtraIdx := I;
    end;
    CheckTrue((SeedIdx >= 0) and (ExtraIdx >= 0), 'both files attributed by path');
    CheckTrue(Length(D.Files[SeedIdx].Hunks) >= 1, 'seed.txt carries hunks');
    CheckTrue(Length(D.Files[ExtraIdx].Hunks) >= 1, 'extra.txt carries hunks');
    CheckTrue((D.Files[SeedIdx].Additions + D.Files[SeedIdx].Deletions) > 0,
      'seed counts nonzero');
    CheckTrue(Length(D.Hunks) >= 2, 'flat view keeps both hunks');
    Repo.Close;
  finally
    CleanupRepo(RepoPath);
  end;
end;

{ T3 错误前缀冻结：not-a-repository / closed / invalid-ref / backend 逐种一例 }
procedure TestErrPrefixNotARepository;
var
  TmpDir: string;
  Raised: Boolean;
  Msg: string;
begin
  TmpDir := FxPath('code888_git_prefix_norepo');
  MkdirAll(TmpDir, PermDirDefault);
  try
    try
      OpenRepository(TmpDir);
      Raised := False;
    except
      on E: EGitError do
      begin
        Raised := True;
        Msg := E.Message;
      end;
    end;
    CheckTrue(Raised, 'non-repo raises');
    CheckTrue(Pos('not-a-repository:', Msg) = 1, 'prefix not-a-repository');
  finally
    RemoveAll(TmpDir);
  end;
end;

procedure TestErrPrefixClosed;
var
  RepoPath: string;
  Repo: code888.workspace.git.IGitRepository;
  Raised: Boolean;
  Msg: string;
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
      begin
        Raised := True;
        Msg := E.Message;
      end;
    end;
    CheckTrue(Raised, 'closed raises');
    CheckTrue(Pos('closed:', Msg) = 1, 'prefix closed');
  finally
    CleanupRepo(RepoPath);
  end;
end;

procedure TestErrPrefixInvalidRef;
var
  RepoPath: string;
  Repo: code888.workspace.git.IGitRepository;
  Raised: Boolean;
  Msg: string;
begin
  RepoPath := MakeChangedRepo;
  try
    Repo := OpenRepository(RepoPath);
    try
      Repo.Diff('not-a-ref-xyz');
      Raised := False;
    except
      on E: EGitError do
      begin
        Raised := True;
        Msg := E.Message;
      end;
    end;
    CheckTrue(Raised, 'invalid ref raises');
    CheckTrue(Pos('invalid-ref:', Msg) = 1, 'prefix invalid-ref');
    Repo.Close;
  finally
    CleanupRepo(RepoPath);
  end;
end;

procedure TestErrPrefixBackend;
var
  RepoPath: string;
  Repo: code888.workspace.git.IGitRepository;
  Raised: Boolean;
  Msg: string;
begin
  { backend 前缀：HEAD 指向不存在分支（transplant）仓库 Log 走 backend 分支。
    空仓返空已由 TestLogEmptyRepo 覆盖；此处非空仓（有提交对象）+ HEAD 解不出
    → 必抛 backend，与空可分。
    注：坏 HEAD 文件体（非法 oid）下 libgit2 IsEmpty 误报 True，不用此形。 }
  RepoPath := MakeTwoCommitRepo;
  try
    WriteFileText(PathJoin([RepoPath, '.git', 'HEAD']),
      'ref: refs/heads/ghost-branch-xyz' + LineEnding);
    Repo := OpenRepository(RepoPath);
    try
      Repo.Log(10);
      Raised := False;
    except
      on E: EGitError do
      begin
        Raised := True;
        Msg := E.Message;
      end;
    end;
    CheckTrue(Raised, 'corrupt HEAD log raises EGitError');
    CheckTrue(Pos('backend:', Msg) = 1, 'prefix backend');
    Repo.Close;
  finally
    CleanupRepo(RepoPath);
  end;
end;

{ T8 只读透出：CurrentBranch 主仓名可读；detached 透传 core 短名不抛；
  Closed 句柄再调 → EGitError 前缀 closed }
procedure TestCurrentBranch;
var
  RepoPath, WtPath, Br: string;
  Repo: code888.workspace.git.IGitRepository;
  Raised: Boolean;
  Msg: string;
begin
  RepoPath := MakeTwoCommitRepo;
  try
    Repo := OpenRepository(RepoPath);
    Br := Repo.CurrentBranch;
    CheckTrue(Br <> '', 'main repo branch readable');
    WtPath := FxPath('code888_gitbr_' + IntToStr(GFixtureSeq));
    GitOk(RepoPath, ['worktree', 'add', '--detach', WtPath, 'HEAD']);
    try
      Repo.Close;
      Repo := OpenRepository(WtPath);
      CheckEqual('HEAD', Repo.CurrentBranch, 'detached returns core short name');
      Repo.Close;
    finally
      GitOk(RepoPath, ['worktree', 'remove', '--force', WtPath]);
    end;
    Repo := OpenRepository(RepoPath);
    Repo.Close;
    try
      Br := Repo.CurrentBranch;
      Raised := False;
    except
      on E: EGitError do
      begin
        Raised := True;
        Msg := E.Message;
      end;
    end;
    CheckTrue(Raised, 'closed CurrentBranch raises');
    CheckTrue(Pos('closed:', Msg) = 1, 'closed prefix');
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
  T.Test('Diff working tree unified 0', @TestDiffWorkingTreeUnifiedZero);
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
  T.Test('Blame line attribution', @TestBlameLineAttribution);
  T.Test('Discover finds repo', @TestGitDiscoverFindsRepo);
  T.Test('Discover non-repo fail-closed', @TestGitDiscoverNonRepo);
  T.Test('Main root normalization (B158)', @TestGitMainRoot);
  T.Test('Diff empty clean tree (TC-FUNC-008)', @TestDiffEmptyCleanTree);
  T.Test('IsClean staged-only dirty', @TestIsCleanStagedOnly);
  T.Test('IsClean workdir-only dirty', @TestIsCleanWorkdirOnly);
  T.Test('IsClean ignored-only clean', @TestIsCleanIgnoredOnly);
  T.Test('Log empty repo returns empty', @TestLogEmptyRepo);
  T.Test('Log multi order and truncate', @TestLogMultiOrderTruncate);
  T.Test('DiffEx invalid ref pair', @TestDiffExInvalidRefs);
  T.Test('Diff file attribution', @TestDiffFileAttribution);
  T.Test('Err prefix not-a-repository', @TestErrPrefixNotARepository);
  T.Test('Err prefix closed', @TestErrPrefixClosed);
  T.Test('Err prefix invalid-ref', @TestErrPrefixInvalidRef);
  T.Test('Err prefix backend path', @TestErrPrefixBackend);
  T.Test('CurrentBranch read-only (T8)', @TestCurrentBranch);
  OK := T.Run;
  RemoveAll(GFixtureBase);
  if not OK then
    Halt(1);
end.
