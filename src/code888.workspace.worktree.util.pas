unit code888.workspace.worktree.util;

{**
 * workspace/worktree/util — 无状态工具函数（P7 从 worktree.pas god-unit 拆出）
 *
 * 契约见 docs/workspace/worktree.util 下 README/CONTRACT/ARCHITECTURE/tests 四件套，
 * 门测 tests/workspace/worktree.util（make test-worktree-util）。
 *
 * 仅存放与 lifecycle/store 状态无关的纯函数：
 *   - RandomHex8        碰撞后缀（grok auto_label 思路）
 *   - ScanProcCwds      一次性扫描 /proc 收集全部进程 cwd（GC 每批扫一次）
 *   - IsWorktreePathInCwds  批量前缀检查（语义与旧 IsWorktreeInUse 一致）
 *
 * 三仓对照：opencode live_process_cwds / grok is_guarded。
 * 禁止 uses FPC SysUtils。
 *}
{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.fs,
  nextpas.core.math.random,
  nextpas.core.os.env,
  nextpas.core.platform.random,
  nextpas.core.process;

{ 生成 8 位随机十六进制后缀（grok auto_label 思路）
  熵源：core platform.random（OS 熵）播种 + math.random TRandomGen 拉伸；
  不依赖 crypto；旧 tick 混合在同 tick 下可碰撞（worktree 后缀要求唯一），已删 }
function RandomHex8: string;

{ S14 liveness：扫描一次 /proc，收集所有进程 cwd 绝对路径。
  @return True = 扫描成功（ACwds 为全部 cwd；可能为空数组）；
          False = 平台不支持或扫描失败 → 调用方应 fail-closed（视为在用）。 }
function ScanProcCwds(out ACwds: TStringArray): Boolean;

{ 批量前缀检查：AWtPath 等于或位于任一进程 cwd 下（Pos(AWtPath, Cwd)=1）。
  与旧单路径 IsWorktreeInUse 的匹配语义一致；供 GC 在批内复用一次扫描结果。 }
function IsWorktreePathInCwds(const ACwds: TStringArray;
  const AWtPath: string): Boolean;

{ 工具可执行路径单点解析（P9）：环境变量覆盖 → PATH 搜索 → 常见路径兜底。
  首次解析后缓存（进程生命周期内工具位置不变）。
  @param AEnvVar 环境变量名（如 'GIT_EXECUTABLE'）；空 = 不做覆盖
  @param AName   工具名（如 'git'）
  @param AFallbacks 兜底绝对路径（常见安装位置，按序检查）
  @return 绝对路径；全部失败返回 AName（exec 报错信息清晰，fail-loud） }
function ResolveToolPath(const AEnvVar, AName: string;
  const AFallbacks: TStringArray): string;

{ git 可执行路径（单点；替代散落的 '/usr/bin/git' 硬编码——macOS/NixOS
  等 git 不在 /usr/bin 的发行版可直接用） }
function GitExecutablePath: string;

{ df 可执行路径（单点；/bin/df 兜底） }
function DfExecutablePath: string;

implementation

function RandomHex8: string;
const
  HexChars: array[0..15] of Char = '0123456789abcdef';
var
  G: TRandomGen;
  I: Integer;
begin
  G := TRandomGen.Init(platform_random_u64);
  SetLength(Result, 8);
  for I := 1 to 8 do
    Result[I] := HexChars[G.NextIntRange(0, 15)];
end;

function ScanProcCwds(out ACwds: TStringArray): Boolean;
var
  Procs: TDirEntryArray;
  I, N: Integer;
  CwdLink, PidStr: string;
begin
  SetLength(ACwds, 0);
  {$IFDEF LINUX}
  try
    { 扫描 /proc/<pid>/cwd 符号链接 }
    Procs := ReadDir('/proc');
    N := 0;
    for I := 0 to High(Procs) do
    begin
      if not Procs[I].IsDir then
        Continue;
      PidStr := Procs[I].Name;
      { PID 目录名全数字 }
      if Length(PidStr) = 0 then
        Continue;
      if not (PidStr[1] in ['0'..'9']) then
        Continue;
      try
        CwdLink := Readlink('/proc/' + PidStr + '/cwd');
      except
        { 权限不足或进程已退出 → 跳过 }
        Continue;
      end;
      if Length(CwdLink) > 0 then
      begin
        SetLength(ACwds, N + 1);
        ACwds[N] := CwdLink;
        Inc(N);
      end;
    end;
    Result := True;
  except
    { 扫描失败 → fail-closed（调用方视为全部在用，不误删） }
    Result := False;
  end;
  { 空扫描不可能（至少 self/init 存在）：core readlink 在 /proc 符号链接上
    取 lstat size 作长度恒得 0（2026-09-11 探针实证：N=0），视同扫描失败，
    fail-closed，防 GC 误删在用 worktree；core 修好后此分支自然不再触发 }
  if Result and (Length(ACwds) = 0) then
  begin
    Result := False;
  end;
  {$ELSE}
  { S33 非 Linux 平台：无 /proc。返回 False → 调用方 fail-closed 保守视为在用
    （macOS 可扩展 libproc proc_listallpids + proc_pidpath；其他 Unix 走
     sysctl KERN_PROC_PID_PATH——未来实现占位） }
  Result := False;
  {$ENDIF}
end;

function IsWorktreePathInCwds(const ACwds: TStringArray;
  const AWtPath: string): Boolean;
var
  I: Integer;
begin
  for I := 0 to High(ACwds) do
    if (Length(ACwds[I]) > 0) and (Pos(AWtPath, ACwds[I]) = 1) then
      Exit(True);
  Result := False;
end;

var
  GGitPathCache: string = '';
  GDfPathCache: string = '';

function ResolveToolPath(const AEnvVar, AName: string;
  const AFallbacks: TStringArray): string;
var
  V, P: string;
  I: Integer;
begin
  if AEnvVar <> '' then
  begin
    V := GetEnv(AEnvVar);
    if V <> '' then
      Exit(V);
  end;
  if TryLookPath(AName, P) then
    Exit(P);
  for I := 0 to High(AFallbacks) do
    if Exists(AFallbacks[I]) then
      Exit(AFallbacks[I]);
  { 全失败：原样返回 AName，让 exec 层报错（fail-loud，错误信息含工具名） }
  Result := AName;
end;

function GitExecutablePath: string;
begin
  if GGitPathCache = '' then
    GGitPathCache := ResolveToolPath('GIT_EXECUTABLE', 'git',
      TStringArray.Create('/usr/bin/git', '/usr/local/bin/git',
        '/opt/homebrew/bin/git'));
  Result := GGitPathCache;
end;

function DfExecutablePath: string;
begin
  if GDfPathCache = '' then
    GDfPathCache := ResolveToolPath('', 'df', TStringArray.Create('/bin/df'));
  Result := GDfPathCache;
end;

end.
