program code888;
{**
 * code888 CLI 入口（Phase 1）。
 *}

{$mode objfpc}{$H+}

uses
  nextpas.core.thread.init,
  nextpas.core.base,
  nextpas.core.exception,
  nextpas.core.process,
  nextpas.core.process.base,
  nextpas.core.process.command,
  nextpas.core.process.landlock,
  code888.cli;

var
  Args: array of string;
  I: Integer;
  Code: Integer;

{ M14-L6 F-D：Landlock 自重入载荷位（TryLandlockConfine 子进程入口）。
  argv: --landlock-confine-child <exe> <logical-root> [args...]。
  子内先 LandlockRestrictSelf（根只读 + 逻辑根可写），再 exec 真目标
  继承全部帽（超时/内存/配额/OOM/进程组经 Command 链）。
  restrict 失败即 exit 125（confine-failed，由父落双拒因，不抛异常语义）。 }
function RunLandlockConfineChild: Integer;
var
  LSpec: TLandlockSpec;
  LExe: string;
  LArgs: TStringArray;
  J: Integer;
  LOut: TProcessOutput;
begin
  if ParamCount < 3 then
  begin
    WriteLn(StdErr, 'error: --landlock-confine-child needs <exe> <root> [args...]');
    Exit(125);
  end;
  LExe := ParamStr(2);
  LSpec.LogicalRoot := ParamStr(3);
  SetLength(LSpec.Writable, 1);
  LSpec.Writable[0] := LSpec.LogicalRoot;
  LSpec.ExtraReadOnly := nil;
  if not LandlockRestrictSelf(LSpec) then
  begin
    WriteLn(StdErr, 'error: landlock confine failed');
    Exit(125);
  end;
  SetLength(LArgs, ParamCount - 3);
  for J := 4 to ParamCount do
    LArgs[J - 4] := ParamStr(J);
  LOut := Command(LExe).Args(LArgs).Dir(LSpec.LogicalRoot)
    .Stdout(stInherit).Stderr(stInherit).Status;
  if LOut.TimedOut or LOut.Cancelled or LOut.OutputLimited then
    Exit(124);
  Exit(LOut.ExitCode);
end;

begin
  SetLength(Args, ParamCount);
  for I := 1 to ParamCount do
    Args[I - 1] := ParamStr(I);

  { 自重入位优先（不经 RunCli，避免 CLI 解析污染沙箱载荷）。 }
  if (ParamCount >= 1) and (ParamStr(1) = '--landlock-confine-child') then
    Halt(RunLandlockConfineChild);

  try
    Code := RunCli(Args);
  except
    on E: Exception do
    begin
      WriteLn(StdErr, 'error: ', E.Message);
      Code := 2;
    end;
  end;
  Halt(Code);
end.
