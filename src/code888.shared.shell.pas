unit code888.shared.shell;

{**
 * shared/shell — shell 跨平台纯单源（X1；类比 shared/jsonscalar 纯函数底座）。
 * posix/powershell/cmd 启动表 + 级联选用 + 链分隔符 + PATH 切分 +
 * 模型指引文案，全部纯函数，无 IO、无线程、无 code888 依赖。
 * 环境读取（CODE888_SHELL/HOME/PATH）由调用方经 core facade 完成，
 * 本单元只做给定输入的纯判定（级联输入显式串，不读 env）。
 * 对照 codex shell_detect（发现+重发现思想）/ opencode shell.ts
 * （选择层+提示层两层）/ grok-build shell.rs（级联+invocation 纯构造）；
 * 拒绝照搬平台 argv 文本与 WASM 解析（理由见 tools CONTRACT §10.7）。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.text.conv;

const
  { POSIX 回退绝对路径（无配置无检测时的终极 fallback；Unix 保守值；
    Windows 下调用方应先走级联选 pwsh/powershell/cmd，见 SelectShellCascade） }
  kSharedPosixShPath = '/bin/sh';

{ 规范化（去空白转小写；调用方传什么壳名都先过此） }
function ShellKindNormalize(const S: string): string;
{ 已知壳（zsh/bash/sh/powershell/pwsh/cmd；未知 fail-closed） }
function IsKnownShell(const S: string): Boolean;
{ 启动表（posix→-c；powershell/pwsh→-NoProfile -Command；cmd→/c；
  未知 nil fail-closed；绝不经 sh 隐式执行） }
function ShellStartArgs(const AShell, ACmd: string): TStringArray;
{ 壳可执行名（bash→bash … cmd→cmd；未知 ''） }
function ShellExeFor(const AShell: string): string;
{ 完整 argv（[exe]+启动表；未知 nil） }
function BuildShellArgv(const AShell, ACmd: string): TStringArray;
{ POSIX 快捷 argv（[kSharedPosixShPath,'-c',cmd]；statusproc/hooks 单源） }
function PosixShArgv(const ACmd: string): TStringArray;
{ 命令链分隔符（posix/pwsh/powershell→';'；cmd→'&'；未知 ';'） }
function ShellChainSeparator(const AShell: string): string;
{ 是否具备 Unix 工具（posix 壳在 linux/darwin 真；win32 仅 git-bash 真；
  pwsh/cmd 恒假；未知恒假） }
function ShellHasUnixUtils(const AShell, APlatform: string): Boolean;
{ 平台默认壳（win32→'powershell'；darwin→'zsh'；余下→'sh'；
  空平台按 linux 语义回 'sh'） }
function DefaultShellForPlatform(const APlatform: string): string;
{ 级联选用（显式已知即显式；否则检测已知即检测；否则平台默认；
  模型传名只做类型选择，路径信任由调用方重发现，不在本函数） }
function SelectShellCascade(const AExplicit, ADetected, APlatform: string): string;
{ PATH 切分（':' 与 ';' 双分隔；空段跳过；顺序保持；
  Windows 盘符 `C:\…` 含 ':'，故 ':' 后跟 '\' 或 '/' 时视为盘符不切分，
  与 lsp:1057 盘符注释同源；其余 ':'/'；' 均切分） }
function SplitPathEnv(const APathEnv: string): TStringArray;
{ 模型指引文案（按 壳×平台 三套：posix/cmd/ps；id 稳定，文案分支） }
function ShellGuidanceFor(const AShell, APlatform: string): string;

implementation

function ShellKindNormalize(const S: string): string;
begin
  Result := LowerCase(Trim(S));
end;

function IsKnownShell(const S: string): Boolean;
var
  L: string;
begin
  L := ShellKindNormalize(S);
  Result := (L = 'zsh') or (L = 'bash') or (L = 'sh') or
    (L = 'powershell') or (L = 'pwsh') or (L = 'cmd');
end;

function ShellStartArgs(const AShell, ACmd: string): TStringArray;
var
  L: string;
begin
  L := ShellKindNormalize(AShell);
  if (L = 'zsh') or (L = 'bash') or (L = 'sh') then
  begin
    SetLength(Result, 2);
    Result[0] := '-c';
    Result[1] := ACmd;
    Exit;
  end;
  if (L = 'powershell') or (L = 'pwsh') then
  begin
    SetLength(Result, 3);
    Result[0] := '-NoProfile';
    Result[1] := '-Command';
    Result[2] := ACmd;
    Exit;
  end;
  if L = 'cmd' then
  begin
    SetLength(Result, 2);
    Result[0] := '/c';
    Result[1] := ACmd;
    Exit;
  end;
  Result := nil;
end;

function ShellExeFor(const AShell: string): string;
var
  L: string;
begin
  L := ShellKindNormalize(AShell);
  if (L = 'zsh') or (L = 'bash') or (L = 'sh') or
    (L = 'powershell') or (L = 'pwsh') or (L = 'cmd') then
    Exit(L);
  Result := '';
end;

function BuildShellArgv(const AShell, ACmd: string): TStringArray;
var
  Exe: string;
  Args: TStringArray;
  I: Integer;
begin
  Exe := ShellExeFor(AShell);
  Args := ShellStartArgs(AShell, ACmd);
  if (Exe = '') or (Length(Args) = 0) then
    Exit(nil);
  SetLength(Result, Length(Args) + 1);
  Result[0] := Exe;
  for I := 0 to High(Args) do
    Result[I + 1] := Args[I];
end;

function PosixShArgv(const ACmd: string): TStringArray;
begin
  SetLength(Result, 3);
  Result[0] := kSharedPosixShPath;
  Result[1] := '-c';
  Result[2] := ACmd;
end;

function ShellChainSeparator(const AShell: string): string;
var
  L: string;
begin
  L := ShellKindNormalize(AShell);
  if L = 'cmd' then
    Exit('&');
  Result := ';';
end;

function ShellHasUnixUtils(const AShell, APlatform: string): Boolean;
var
  L, P: string;
begin
  L := ShellKindNormalize(AShell);
  P := ShellKindNormalize(APlatform);
  if (L = 'powershell') or (L = 'pwsh') or (L = 'cmd') then
    Exit(False);
  if (L <> 'zsh') and (L <> 'bash') and (L <> 'sh') and (L <> 'git-bash') then
    Exit(False);
  if (P = 'win32') or (P = 'windows') then
    Exit(L = 'git-bash');
  Result := True;
end;

function DefaultShellForPlatform(const APlatform: string): string;
var
  P: string;
begin
  P := ShellKindNormalize(APlatform);
  if (P = 'win32') or (P = 'windows') then
    Exit('powershell');
  if P = 'darwin' then
    Exit('zsh');
  Result := 'sh';
end;

function SelectShellCascade(const AExplicit, ADetected, APlatform: string): string;
begin
  if IsKnownShell(AExplicit) then
    Exit(ShellKindNormalize(AExplicit));
  if IsKnownShell(ADetected) then
    Exit(ShellKindNormalize(ADetected));
  Result := DefaultShellForPlatform(APlatform);
end;

function SplitPathEnv(const APathEnv: string): TStringArray;
var
  I, J, N: Integer;
  Seg: string;
  function IsDriveColon(APos: Integer): Boolean;
  var
    PrevIsSep: Boolean;
  begin
    { 盘符不切分：':' 处为 X:\ 或 X:/ 形（X 为单字母）时保留。
      起始盘符：APos=2 且前一字符为单字母（'C:\…' 开头）；
      段内盘符：前一字符为分隔符（';C:\…' / ':C:/…' 起始）。 }
    Result := False;
    if (APos < 1) or (APos > Length(APathEnv)) or (APathEnv[APos] <> ':') then
      Exit;
    if (APos + 1 > Length(APathEnv)) or
      not (APathEnv[APos + 1] in ['\', '/']) then
      Exit;
    if APos = 2 then
      Result := APathEnv[1] in ['A'..'Z', 'a'..'z']
    else
    begin
      PrevIsSep := (APathEnv[APos - 2] = ':') or (APathEnv[APos - 2] = ';');
      Result := PrevIsSep and (APathEnv[APos - 1] in ['A'..'Z', 'a'..'z']);
    end;
  end;
begin
  Result := nil;
  N := 0;
  I := 1;
  while I <= Length(APathEnv) + 1 do
  begin
    J := I;
    while (J <= Length(APathEnv)) and
      (((APathEnv[J] <> ':') and (APathEnv[J] <> ';')) or IsDriveColon(J)) do
      Inc(J);
    Seg := Copy(APathEnv, I, J - I);
    I := J + 1;
    if Seg = '' then
      Continue;
    SetLength(Result, N + 1);
    Result[N] := Seg;
    Inc(N);
  end;
end;

function ShellGuidanceFor(const AShell, APlatform: string): string;
var
  L, P: string;
begin
  L := ShellKindNormalize(AShell);
  P := ShellKindNormalize(APlatform);
  if (L = 'cmd') then
    Exit('Use cmd /c with & chaining; no grep/head/sed; use dir/findstr; quote with ".');
  if (L = 'powershell') or (L = 'pwsh') then
  begin
    if (P = 'win32') or (P = 'windows') then
      Exit('Use pwsh -NoProfile -Command with ; chaining; no grep/head/sed; use Get-ChildItem/Select-String; quote with ''.');
    Exit('Use pwsh -NoProfile -Command with ; chaining; quote with ''.');
  end;
  if (P = 'win32') or (P = 'windows') then
    Exit('Use sh -c with ; chaining via Git Bash; Windows paths need /c/ or C:/ form; no drive-relative paths.');
  Result := 'Use sh -c with ; chaining; quote with ''' + '.';
end;

end.
