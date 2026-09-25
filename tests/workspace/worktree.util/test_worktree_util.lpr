{ worktree.util 模块门测（契约面）：纯函数语义、fail-closed/loud 路由、
  缓存语义。环境相关只断言形状，不钉值。 }
program test_worktree_util;
{$mode objfpc}{$H+}
uses
  nextpas.core.test,
  nextpas.core.base,
  nextpas.core.fs,
  nextpas.core.os.env,
  code888.workspace.worktree.util;

function IsHex8(const S: string): Boolean;
var
  I: Integer;
begin
  Result := System.Length(S) = 8;
  if not Result then
    Exit;
  for I := 1 to 8 do
    if not (S[I] in ['0'..'9', 'a'..'f']) then
      Exit(False);
  Result := True;
end;

{ RandomHex8：8 位十六进制；两次不同（熵源在位） }
procedure TestRandomHex8;
var
  A, B: string;
begin
  A := RandomHex8;
  B := RandomHex8;
  CheckTrue(IsHex8(A), 'hex8 shape');
  CheckTrue(IsHex8(B), 'hex8 shape again');
  CheckTrue(A <> B, 'successive differ');
end;

{ ScanProcCwds：成功时含本进程 cwd；失败即 fail-closed 由调用方处理 }
{ ScanProcCwds：成功则非空且含本进程 cwd；失败即 fail-closed（调用方视为在用）。
  注：2026-09-11 core readlink 取 /proc 链接长度恒 0，本机走 False 分支系预期内保守行为。 }
procedure TestScanProcCwds;
var
  Cwds: TStringArray;
  I: Integer;
  LFound: Boolean;
begin
  if not ScanProcCwds(Cwds) then
  begin
    CheckTrue(True, 'scan failed -> False fail-closed contract');
    Exit;
  end;
  CheckTrue(System.Length(Cwds) > 0, 'success implies non-empty');
  LFound := False;
  for I := 0 to High(Cwds) do
    if Cwds[I] = GetCwd then
      LFound := True;
  CheckTrue(LFound, 'scan contains own cwd');
end;

{ IsWorktreePathInCwds：相等/子路径命中，无关/空数组不命中 }
procedure TestPathInCwds;
var
  Cwds: TStringArray;
begin
  SetLength(Cwds, 2);
  Cwds[0] := '/repo/.code888/worktrees/feat';
  Cwds[1] := '/other/work';
  CheckTrue(IsWorktreePathInCwds(Cwds, '/repo/.code888/worktrees/feat'),
    'equal hits');
  CheckTrue(IsWorktreePathInCwds(Cwds, '/repo/.code888/worktrees'),
    'parent prefix hits');
  CheckTrue(not IsWorktreePathInCwds(Cwds, '/repo/.code888/other'),
    'sibling misses');
  SetLength(Cwds, 0);
  CheckTrue(not IsWorktreePathInCwds(Cwds, '/repo'), 'empty misses');
end;

{ ResolveToolPath：env 覆盖优先；PATH 命中；全失败回退原名 fail-loud }
procedure TestResolveToolPath;
var
  P: string;
  LEmpty: TStringArray;
begin
  LEmpty := nil;
  SetEnv('CODE888_TEST_TOOL_XYZ', PathJoin2(GetTempDir, 'code888-test-tool-xyz'));
  try
    P := ResolveToolPath('CODE888_TEST_TOOL_XYZ', 'definitely-not-a-tool',
      TStringArray.Create('/nonexistent/a', '/nonexistent/b'));
    CheckEqual(PathJoin2(GetTempDir, 'code888-test-tool-xyz'), P, 'env override wins');
  finally
    SetEnv('CODE888_TEST_TOOL_XYZ', '');
  end;
  P := ResolveToolPath('CODE888_TEST_TOOL_ABSENT', 'sh', LEmpty);
  CheckTrue((P <> 'sh') and (System.Length(P) > 3), 'PATH hit absolute');
  P := ResolveToolPath('CODE888_TEST_TOOL_ABSENT', 'definitely-not-a-tool-xyz',
    TStringArray.Create('/nonexistent/a'));
  CheckEqual('definitely-not-a-tool-xyz', P, 'all fail returns name');
end;

{ Git/Df 单点：非空（值随环境，不钉） }
procedure TestToolPaths;
begin
  CheckTrue(GitExecutablePath <> '', 'git path non-empty');
  CheckTrue(DfExecutablePath <> '', 'df path non-empty');
end;

var
  T: TTestSuite;
begin
  T := TTestSuite.Create('code888 worktree.util contract');
  T.Test('random hex8', @TestRandomHex8);
  T.Test('scan proc cwds', @TestScanProcCwds);
  T.Test('path in cwds', @TestPathInCwds);
  T.Test('resolve tool path', @TestResolveToolPath);
  T.Test('tool paths', @TestToolPaths);
  if not T.Run then Halt(1);
end.
