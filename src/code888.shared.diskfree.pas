unit code888.shared.diskfree;
{**
 * S20 磁盘可用字节查询（`df -B1` 第四列；失败 -1 = 未知）。
 *
 * 原先只有 workspace.worktree.guard 内部有实现；tools.fs 的写前空间门也要用，
 * 直接 uses workspace.worktree.guard 会破坏 ws/tools 分层（tools→ws 只许
 * workspace.permission）。这里下沉到 shared（两侧都可依赖的底座），guard 与
 * tools.fs 共用同一实现，避免第二套 df 解析。
 *}

{$I nextpas.core.settings.inc}

interface

{ ARepoRoot 仅作 df 的 cwd；APath 必须存在（文件或目录）。
  任何失败（df 缺席/非零/输出不完整）返回 -1，调用方按“空间未知”放行。 }
function DiskFreeBytes(const ARepoRoot, APath: string): Int64;

implementation

uses
  nextpas.core.base,
  nextpas.core.fs,
  nextpas.core.process,
  nextpas.core.process.base,
  nextpas.core.text.conv;

function DfExecutablePath: string;
begin
  if FileExists('/bin/df') then
    Exit('/bin/df');
  if FileExists('/usr/bin/df') then
    Exit('/usr/bin/df');
  Result := 'df';
end;

function DiskFreeBytes(const ARepoRoot, APath: string): Int64;
var
  Out: TProcessOutput;
  Lines: string;
  P, Col, FieldStart: Integer;
  NumStr: string;
begin
  Result := -1;
  try
    Out := RunIn(DfExecutablePath, ['-B1', APath], ARepoRoot);
    if Out.ExitCode <> 0 then
      Exit;
    Lines := Out.Stdout;
    P := Pos(#10, Lines);
    if P = 0 then
      Exit;
    P := P + 1;
    while (P <= Length(Lines)) and (Lines[P] = ' ') do
      Inc(P);
    Col := 0;
    while P <= Length(Lines) do
    begin
      Inc(Col);
      FieldStart := P;
      while (P <= Length(Lines)) and (Lines[P] <> ' ') and (Lines[P] <> #10) do
        Inc(P);
      if Col = 4 then
      begin
        NumStr := Copy(Lines, FieldStart, P - FieldStart);
        Result := StrToInt64Def(NumStr, -1);
        Exit;
      end;
      while (P <= Length(Lines)) and (Lines[P] = ' ') do
        Inc(P);
      if (P > Length(Lines)) or (Lines[P] = #10) then
        Exit;
    end;
  except
  end;
end;

end.
