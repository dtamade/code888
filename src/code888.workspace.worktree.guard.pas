unit code888.workspace.worktree.guard;

{**
 * workspace/worktree.guard — worktree 托管守卫纯面（S1/S20）。
 * 单职责：托管目录前缀守卫 + ENOSPC 文本判定 + 磁盘可用字节查询；
 * 无 lifecycle 状态、无注册表、无 git 后端（ws-base 叶）。
 * 目标拆分：原 workspace.worktree 内 ResolveGuardPath/IsPathInManagedBase
 * 双参形 + IsEnospcError + DiskFreeBytes 下沉至此；lifecycle 仅 thin 方法
 * 转发（实例守卫仍经 EnsureManagedBase 组装基址）。
 * 依赖：nextpas.core.* + worktree.util（工具路径单源）；永不 uses worktree。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.fs,
  nextpas.core.process,
  nextpas.core.text,
  nextpas.core.text.conv,
  code888.workspace.permission,
  code888.workspace.worktree.util;

{ 存在性稳定规范化：存在段走 PathAbs（解析 symlink），不存在尾段原样拼接。
  新 core PathAbs 基于 realpath，存在与否结果基不同，双边直调会误判。 }
function ResolveGuardPath(const APath: string): string;
{ S1 托管前缀判定（纯双参形；实例方法经 EnsureManagedBase 组装基址后委托） }
function IsPathInManagedBase(const AManagedBase, APath: string): Boolean;
{ S20 ENOSPC 文本判定（纯函数；大小写不敏感子串） }
function IsEnospcError(const AMsg: string): Boolean;
{ S20 磁盘可用字节（df -B1 第四列；失败 -1；RepoRoot 仅作 RunIn cwd） }
function DiskFreeBytes(const ARepoRoot, APath: string): Int64;

implementation

function ResolveGuardPath(const APath: string): string;
var
  P, Suffix, Base: string;
begin
  P := PathNormalize(APath);
  if not PathIsAbs(P) then
    P := PathNormalize(PathJoin([GetCwd, P]));
  Suffix := '';
  while (P <> '') and not Exists(P) do
  begin
    Base := PathBase(P);
    if Suffix = '' then
      Suffix := Base
    else
      Suffix := PathJoin([Base, Suffix]);
    P := PathDir(P);
    if P = '' then
      Exit(PathNormalize(APath));
  end;
  if P = '' then
    Exit(PathNormalize(APath));
  Result := PathAbs(P);
  if Suffix <> '' then
    Result := PathJoin([Result, Suffix]);
end;

{ S1 安全：检查路径解析后仍在托管目录内
  防护路径遍历（../../etc/passwd）和 symlink 逃逸 }
function IsPathInManagedBase(const AManagedBase, APath: string): Boolean;
var
  Managed, Resolved: string;
begin
  Result := False;
  Managed := ResolveGuardPath(AManagedBase);
  Resolved := ResolveGuardPath(APath);
  { 前缀检查（复用 permission.PathStartsWithRoot：精确或带分隔符前缀） }
  if not PathStartsWithRoot(Managed, Resolved) then
  begin
    { S1 symlink 防护：若路径是 symlink，检查目标不逃逸 }
    if IsSymlink(APath) then
    begin
      { symlink 在托管目录内创建指向外部 = 逃逸，拒绝 }
      Exit(False);
    end;
    Exit(False);
  end;
  Result := True;
end;

function IsEnospcError(const AMsg: string): Boolean;
var
  Lower: string;
begin
  Lower := LowerCase(AMsg);
  Result := (Pos('no space left on device', Lower) > 0) or
            (Pos('enospc', Lower) > 0) or
            (Pos('disk full', Lower) > 0);
end;

function DiskFreeBytes(const ARepoRoot, APath: string): Int64;
var
  Out: TProcessOutput;
  Lines: string;
  P, StartP, Col, FieldStart: Integer;
  NumStr: string;
begin
  Result := -1;
  try
    Out := RunIn(DfExecutablePath, ['-B1', APath], ARepoRoot);
    if Out.ExitCode <> 0 then Exit;
    Lines := Out.Stdout;
    P := Pos(#10, Lines);
    if P = 0 then Exit;
    StartP := P + 1;
    P := StartP;
    while (P <= Length(Lines)) and (Lines[P] = ' ') do Inc(P);
    Col := 0;
    while P <= Length(Lines) do
    begin
      Inc(Col);
      FieldStart := P;
      while (P <= Length(Lines)) and (Lines[P] <> ' ') and (Lines[P] <> #10) do Inc(P);
      if Col = 4 then
      begin
        NumStr := Copy(Lines, FieldStart, P - FieldStart);
        Result := StrToInt64Def(NumStr, -1);
        Exit;
      end;
      while (P <= Length(Lines)) and (Lines[P] = ' ') do Inc(P);
      if (P > Length(Lines)) or (Lines[P] = #10) then Exit;
    end;
  except
  end;
end;

end.
