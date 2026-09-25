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

  TProjectRegistry = class
  private
    FPairs: array of TProjectDirPair;
    function IndexOfPair(const AProjectKey, ADirectoryKey: string): Integer;
  public
    constructor Create(const AMgr: IGitManager; const ARoots: TStringArray);
    function Contains(const AProjectKey, ADirectoryKey: string): Boolean;
    function ListDirectories(const AProjectKey: string): TStringArray;
    function ProjectKeys: TStringArray;
    function EntryCount: Integer;
  end;

function ResolveProjectKeys(const AMgr: IGitManager; const ARoot: string): TProjectResolution;
function IsIndependentGitfileDir(const ARoot: string): Boolean;
{ worktree 主根归一（B125 门测直驱；实现零改动） }
function WorktreeIdentityRoot(const AGitFile: string): string;

implementation

uses
  nextpas.core.text.conv,
  nextpas.core.collections.hashmap.swiss.str;

function WorktreeIdentityRoot(const AGitFile: string): string;
var
  S, GD: string;
  P: Integer;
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

{ 非 worktree gitfile 目录（submodule 等）：自成项目身份，不并入目标仓。
  worktree 形态由 WorktreeIdentityRoot 归一，此处仅判"独立"。 }
function IsIndependentGitfileDir(const ARoot: string): Boolean;
var
  GitFile, S: string;
begin
  Result := False;
  GitFile := PathJoin2(ARoot, '.git');
  if not IsFile(GitFile) then
    Exit;
  if WorktreeIdentityRoot(GitFile) <> '' then
    Exit;
  S := Trim(ReadFileText(GitFile));
  if Copy(S, 1, 7) <> 'gitdir:' then
    Exit;
  if Trim(Copy(S, 8)) = '' then
    Exit;
  Result := True;
end;

function ResolveProjectKeys(const AMgr: IGitManager; const ARoot: string): TProjectResolution;
var
  RepoRoot, IdentRoot: string;
begin
  Result.DirectoryKey := EncodeWorkspaceKey(ARoot);
  Result.ProjectKey := '';
  Result.IdentityRoot := '';
  if (AMgr = nil) or (ARoot = '') then
    Exit;
  RepoRoot := AMgr.DiscoverRepository(ARoot);
  if RepoRoot <> '' then
  begin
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
      if N >= Cap then
      begin
        if Cap = 0 then
          Cap := 8
        else
          Cap := Cap * 2;
        SetLength(FPairs, Cap);
      end;
      FPairs[N].ProjectKey := R.ProjectKey;
      FPairs[N].DirectoryKey := R.DirectoryKey;
      Inc(N);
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
    begin
      if N >= Cap then
      begin
        if Cap = 0 then
          Cap := 8
        else
          Cap := Cap * 2;
        SetLength(Result, Cap);
      end;
      Result[N] := FPairs[I].DirectoryKey;
      Inc(N);
    end;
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
        if N >= Cap then
        begin
          if Cap = 0 then
            Cap := 8
          else
            Cap := Cap * 2;
          SetLength(Result, Cap);
        end;
        Result[N] := FPairs[I].ProjectKey;
        Inc(N);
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
