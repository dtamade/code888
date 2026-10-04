unit code888.session.project;
{**
 * session.project — L3 项目身份聚合（目录登记，构建后只读）。
 * 职责：ProjectKey/DirectoryKey 解析 + TProjectRegistry 聚合。
 * 依赖 core（EncodeWorkspaceKey 等纯函数），不触 TSession 状态。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.fs,
  nextpas.core.git.intf,
  code888.session.core;

type
  TProjectResolution = record
    ProjectKey: string;
    DirectoryKey: string;
    IdentityRoot: string;
  end;

  TProjectDirPair = record
    ProjectKey: string;
    DirectoryKey: string;
  end;
  TProjectDirPairArray = array of TProjectDirPair;

  TProjectRegistry = class
  private
    FPairs: TProjectDirPairArray;
    function IndexOfPair(const AProjectKey, ADirectoryKey: string): Integer;
  public
    constructor Create(const AMgr: IGitManager; const ARoots: TStringArray);
    function Contains(const AProjectKey, ADirectoryKey: string): Boolean;
    function ListDirectories(const AProjectKey: string): TStringArray;
    function ProjectKeys: TStringArray;
    function EntryCount: Integer;
  end;

function ResolveProjectKeys(const AMgr: IGitManager; const ARoot: string): TProjectResolution;
function ResolveScopeRepoRoot(const AMgr: IGitManager; const ADir: string;
  out ARepoRoot: string): Boolean;
{ W3 S9 单源：Cap×2 追加（0→8 起步；调用方维护 N/Cap 配对） }
procedure AppendPairGrow(var AArr: TProjectDirPairArray; var AN, ACap: Integer;
  const AProjectKey, ADirectoryKey: string);
procedure AppendStrGrow(var AArr: TStringArray; var AN, ACap: Integer; const AValue: string);
function IsIndependentGitfileDir(const ARoot: string): Boolean;
{ gitfile 目标存在性：悬空（目标不存在）vs 有效；K95 负例/独立项共用单源 }
function GitfileTargetExists(const AGitFile: string): Boolean;
{ D2 gitfile 单源：解析 `gitdir: <path>` 目标（相对按 gitfile 所在目录合成）；
  返回 False = 非 gitfile/前缀不对/目标空；ATarget 为合成后未归一路径，
  AExists 为目标存在性（目录或含 HEAD/config 任一）。 }
function ParseGitfileTarget(const AGitFile: string; out ATarget: string;
  out AExists: Boolean): Boolean;
{ worktree 主根归一（B125 门测直驱；实现零改动） }
function WorktreeIdentityRoot(const AGitFile: string): string;

implementation

uses
  nextpas.core.text.conv,
  nextpas.core.collections.hashmap.swiss.str;

function WorktreeIdentityRoot(const AGitFile: string): string;
var
  GD: string;
  P: Integer;
  TargetExists: Boolean;
  function LastPos(const ANeedle, AHaystack: string): Integer;
  var
    J: Integer;
  begin
    Result := 0;
    for J := System.Length(AHaystack) - System.Length(ANeedle) + 1 downto 1 do
      if Copy(AHaystack, J, System.Length(ANeedle)) = ANeedle then
        Exit(J);
  end;
begin
  Result := '';
  { D2 单源：gitdir 解析走 ParseGitfileTarget，本函数只做 /worktrees/ 归一；
    存在性不 Gate（悬空归一与否由调用方 GitfileTargetExists 分流，保持旧语义） }
  if not ParseGitfileTarget(AGitFile, GD, TargetExists) then
    Exit;
  GD := PathTrimSep(GD);
  { 锚定 worktree 容器：/worktrees/ 前须为 .git（标准）或 xxx.git（bare）——
   上层暂存前缀自带 /worktrees/（如 ~/.grok/worktrees 下）前为 .grok，
   不得误判；submodule 的 modules 路径无此标记。 }
  P := LastPos('/worktrees/', GD);
  if (P < 5) or (Copy(GD, P - 4, 4) <> '.git') then
    Exit;
  { worktree 名须为单个末级分量 }
  if LastPos('/', GD) >= P + Length('/worktrees/') then
    Exit;
  GD := Copy(GD, 1, P - 1);
  if PathBase(GD) = '.git' then
    Result := PathDir(GD)
  else
    Result := GD;
end;

{ D2 gitfile 单源：`gitdir: <path>` 解析唯一实现（相对按 gitfile 所在目录合成）。
  Result=False = 非文件/前缀不对/目标空；ATarget 为合成后路径（未归一），
  AExists 为目标存在性（目录或含 HEAD/config 任一，与旧 GitfileTargetExists 同义）。 }
function ParseGitfileTarget(const AGitFile: string; out ATarget: string;
  out AExists: Boolean): Boolean;
var
  S, GD: string;
begin
  Result := False;
  ATarget := '';
  AExists := False;
  if not IsFile(AGitFile) then
    Exit;
  S := Trim(ReadFileText(AGitFile));
  if Copy(S, 1, 7) <> 'gitdir:' then
    Exit;
  GD := Trim(Copy(S, 8));
  if GD = '' then
    Exit;
  if not PathIsAbs(GD) then
    GD := PathJoin2(PathDir(AGitFile), GD);
  ATarget := GD;
  AExists := DirectoryExists(GD) or IsFile(PathJoin2(GD, 'HEAD')) or
    IsFile(PathJoin2(GD, 'config'));
  Result := True;
end;

{ 非 worktree gitfile 目录（submodule 等）：自成项目身份，不并入目标仓。
  worktree 形态由 WorktreeIdentityRoot 归一，此处仅判"独立"。 }
function IsIndependentGitfileDir(const ARoot: string): Boolean;
var
  GitFile, S: string;
  ExistsOk: Boolean;
begin
  Result := False;
  GitFile := PathJoin2(ARoot, '.git');
  if not IsFile(GitFile) then
    Exit;
  if WorktreeIdentityRoot(GitFile) <> '' then
    Exit;
  { D2 单源：前缀/非空判定委托 ParseGitfileTarget（存在性此处不 Gate，保持旧语义） }
  if not ParseGitfileTarget(GitFile, S, ExistsOk) then
    Exit;
  Result := True;
end;

{ gitfile 目标存在性：gitdir 指向的目录存在即有效，否则悬空（D2 委托单源） }
function GitfileTargetExists(const AGitFile: string): Boolean;
var
  S: string;
  ExistsOk: Boolean;
begin
  Result := False;
  if not ParseGitfileTarget(AGitFile, S, ExistsOk) then
    Exit;
  Result := ExistsOk;
end;

function ResolveProjectKeys(const AMgr: IGitManager; const ARoot: string): TProjectResolution;
var
  RepoRoot, IdentRoot, TrimRoot, TrimRepo, ProbeDir: string;
begin
  Result.DirectoryKey := EncodeWorkspaceKey(ARoot);
  Result.ProjectKey := '';
  Result.IdentityRoot := '';
  if (AMgr = nil) or (ARoot = '') then
    Exit;
  RepoRoot := AMgr.DiscoverRepository(ARoot);
  if RepoRoot <> '' then
  begin
    { 发现面宿主误判守卫：测试暂存落在仓内（TMPDIR 指向仓下）时，
      libgit2 上浮命中宿主仓而非暂存自建仓；此时返回全局桶
      （K90/K91/K95/K98 在 TMPDIR 仓内时必现；across_fs=0 + 无 ceiling，
      仓外判定权下沉产品侧）。判据：ARoot 下逐级向上首个含 .git 的
      目录即自建仓边界——边界存在则以边界为准，不采纳更远的上浮根。 }
    TrimRoot := PathTrimSep(ARoot);
    TrimRepo := PathTrimSep(RepoRoot);
    if (TrimRepo <> TrimRoot) then
    begin
      { 自建仓边界扫描：ARoot 下逐级向上首个 .git（目录或 worktree gitfile）
        即归属边界；worktree gitfile 的归属以 WorktreeIdentityRoot 判定，
        宿主误判（边界落在上浮根之下）才落全局桶。 }
      ProbeDir := TrimRoot;
      while ProbeDir <> '' do
      begin
        if DirectoryExists(PathJoin2(ProbeDir, '.git')) or
          IsFile(PathJoin2(ProbeDir, '.git')) then
          Break;
        if PathDir(ProbeDir) = ProbeDir then
        begin
          ProbeDir := '';
          Break;
        end;
        ProbeDir := PathDir(ProbeDir);
      end;
      if ProbeDir <> '' then
      begin
        if IsFile(PathJoin2(ProbeDir, '.git')) then
          { gitfile 边界：先判目标存在性——悬空 gitfile（目标不存在）直接
            落全局桶（K95 负例；不采纳更远的上浮根）；有效目标才看身份：
            worktree 归其身份根，独立 gitfile（submodule 等）自成项目；
            宿主 worktree gitfile 自身（身份根与 ARoot 互不包含）是宿主
            误判，落全局桶。 }
          IdentRoot := WorktreeIdentityRoot(PathJoin2(ProbeDir, '.git'))
        else
          IdentRoot := '';
        if (ProbeDir = TrimRoot) and IsFile(PathJoin2(ProbeDir, '.git')) then
        begin
          if IdentRoot <> '' then
          begin
            Result.IdentityRoot := IdentRoot;
            Result.ProjectKey := EncodeWorkspaceKey(IdentRoot);
          end
          else if GitfileTargetExists(PathJoin2(ProbeDir, '.git')) and
            IsIndependentGitfileDir(TrimRoot) then
          begin
            Result.IdentityRoot := TrimRoot;
            Result.ProjectKey := EncodeWorkspaceKey(TrimRoot);
          end
          else
            Exit;
          Exit;
        end;
        if IdentRoot = '' then
          if IsIndependentGitfileDir(TrimRoot) then
            IdentRoot := TrimRoot
          else if DirectoryExists(PathJoin2(ProbeDir, '.git')) then
            IdentRoot := ProbeDir
          else
            Exit
        else if (Pos(TrimRoot, IdentRoot) <> 1) and (Pos(IdentRoot, TrimRoot) <> 1) then
          { 身份根与 ARoot 互不包含：宿主误判，落全局桶 }
          Exit;
        Result.IdentityRoot := IdentRoot;
        Result.ProjectKey := EncodeWorkspaceKey(IdentRoot);
        Exit;
      end
      else
        Exit;
    end;
    IdentRoot := WorktreeIdentityRoot(PathJoin2(RepoRoot, '.git'));
    if IdentRoot = '' then
      if IsIndependentGitfileDir(ARoot) then
        IdentRoot := ARoot
      else
        IdentRoot := RepoRoot;
    Result.IdentityRoot := IdentRoot;
    Result.ProjectKey := EncodeWorkspaceKey(IdentRoot);
  end;
end;

{ W3 S8 单源：capture 域的同源守卫收口为一函数——返回 RepoRoot 并执行
  gitfile 悬空/独立项判定；调用方只做分型 raise，不复刻分支骨架。 }
function ResolveScopeRepoRoot(const AMgr: IGitManager; const ADir: string;
  out ARepoRoot: string): Boolean;
var
  TrimDir: string;
begin
  Result := False;
  ARepoRoot := '';
  if (AMgr = nil) or (ADir = '') then
    Exit;
  ARepoRoot := AMgr.DiscoverRepository(ADir);
  if ARepoRoot = '' then
    Exit;
  TrimDir := PathTrimSep(ADir);
  if (PathTrimSep(ARepoRoot) <> TrimDir) and
    IsFile(PathJoin2(TrimDir, '.git')) and
    (WorktreeIdentityRoot(PathJoin2(TrimDir, '.git')) = '') then
  begin
    if GitfileTargetExists(PathJoin2(TrimDir, '.git')) then
      ARepoRoot := TrimDir
    else
      Exit(False);
  end;
  Result := True;
end;

procedure AppendPairGrow(var AArr: TProjectDirPairArray; var AN, ACap: Integer;
  const AProjectKey, ADirectoryKey: string);
begin
  if AN >= ACap then
  begin
    if ACap = 0 then
      ACap := 8
    else
      ACap := ACap * 2;
    SetLength(AArr, ACap);
  end;
  AArr[AN].ProjectKey := AProjectKey;
  AArr[AN].DirectoryKey := ADirectoryKey;
  Inc(AN);
end;

procedure AppendStrGrow(var AArr: TStringArray; var AN, ACap: Integer; const AValue: string);
begin
  if AN >= ACap then
  begin
    if ACap = 0 then
      ACap := 8
    else
      ACap := ACap * 2;
    SetLength(AArr, ACap);
  end;
  AArr[AN] := AValue;
  Inc(AN);
end;

function TProjectRegistry.IndexOfPair(const AProjectKey, ADirectoryKey: string): Integer;
var
  I: Integer;
begin
  for I := 0 to High(FPairs) do
    if (FPairs[I].ProjectKey = AProjectKey) and (FPairs[I].DirectoryKey = ADirectoryKey) then
      Exit(I);
  Result := -1;
end;

constructor TProjectRegistry.Create(const AMgr: IGitManager; const ARoots: TStringArray);
var
  I: Integer;
  R: TProjectResolution;
  LSet: specialize TSwissTableStr<Boolean>;
  LKey: string;
  N, Cap: Integer;
begin
  inherited Create;
  LSet := specialize TSwissTableStr<Boolean>.Create(System.Length(ARoots) + 8);
  try
    N := 0;
    Cap := 0;
    if System.Length(ARoots) > 0 then
    begin
      Cap := System.Length(ARoots);
      if Cap < 8 then
        Cap := 8;
      SetLength(FPairs, Cap);
    end;
    for I := 0 to High(ARoots) do
    begin
      R := ResolveProjectKeys(AMgr, ARoots[I]);
      LKey := R.ProjectKey + #31 + R.DirectoryKey;
      if LSet.ContainsKey(LKey) then
        Continue;
      LSet.Put(LKey, True);
      AppendPairGrow(FPairs, N, Cap, R.ProjectKey, R.DirectoryKey);
    end;
    if N <> Cap then
      SetLength(FPairs, N);
  finally
    LSet.Free;
  end;
end;

function TProjectRegistry.Contains(const AProjectKey, ADirectoryKey: string): Boolean;
begin
  Result := IndexOfPair(AProjectKey, ADirectoryKey) >= 0;
end;

function TProjectRegistry.ListDirectories(const AProjectKey: string): TStringArray;
var
  I, N, Cap: Integer;
begin
  Result := nil;
  N := 0;
  Cap := 0;
  for I := 0 to High(FPairs) do
    if FPairs[I].ProjectKey = AProjectKey then
      AppendStrGrow(Result, N, Cap, FPairs[I].DirectoryKey);
  if N <> Cap then
    SetLength(Result, N);
end;

function TProjectRegistry.ProjectKeys: TStringArray;
var
  I, N, Cap: Integer;
  Seen: specialize TSwissTableStr<Boolean>;
begin
  Result := nil;
  Seen := specialize TSwissTableStr<Boolean>.Create(System.Length(FPairs) + 8);
  try
    N := 0;
    Cap := 0;
    for I := 0 to High(FPairs) do
      if not Seen.ContainsKey(FPairs[I].ProjectKey) then
      begin
        Seen.Put(FPairs[I].ProjectKey, True);
        AppendStrGrow(Result, N, Cap, FPairs[I].ProjectKey);
      end;
    if N <> Cap then
      SetLength(Result, N);
  finally
    Seen.Free;
  end;
end;

function TProjectRegistry.EntryCount: Integer;
begin
  Result := System.Length(FPairs);
end;

end.
