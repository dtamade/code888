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
  nextpas.core.process.sandbox,
  nextpas.core.text.conv,
  code888.cli;

var
  Args: array of string;
  I: Integer;
  Code: Integer;

{ M14-L6 F-D：Landlock 自重入载荷位（TryLandlockConfine 子进程入口）。
  内协议（父子同提交，见 code888.tools.exec.pas 规格透传注记）：
    --landlock-confine-child <exe> <root> <roro> <nw> <w..> <nr> <r..> [args...]
  子以完整规格经 SandboxLandlockRestrict 单源映射执行 restrict（与 bwrap 臂
  同策略；旧形只传逻辑根会退化为逻辑根之外全拒绝），再 exec 真目标
  继承全部帽（超时/内存/配额/OOM/进程组经 Command 链）。
  restrict/解析/.spawn 任一失败即 exit 125（confine-failed，由父落双拒因，
  不抛异常语义，见下方 125 收拢）。 }
function RunLandlockConfineChild: Integer;
var
  LSandbox: TSandboxSpec;
  LExe: string;
  LRoot: string;
  LArgs: TStringArray;
  LNw, LNr, LBase, J: Integer;
  LNum: Int64;
  LOut: TProcessOutput;
begin
  if ParamCount < 6 then
  begin
    WriteLn(StdErr, 'error: --landlock-confine-child needs <exe> <root> <roro> <nw> <w..> <nr> <r..> [args...]');
    Exit(125);
  end;
  LExe := ParamStr(2);
  LRoot := ParamStr(3);
  LSandbox := Default(TSandboxSpec);
  LSandbox.ReadOnlyRoot := ParamStr(4) = '1';
  if not TryStrToInt(ParamStr(5), LNum) or (LNum < 0) then
  begin
    WriteLn(StdErr, 'error: --landlock-confine-child bad writable count');
    Exit(125);
  end;
  LNw := Integer(LNum);
  if ParamCount < 6 + LNw then
  begin
    WriteLn(StdErr, 'error: --landlock-confine-child truncated writable list');
    Exit(125);
  end;
  SetLength(LSandbox.Writable, LNw);
  for J := 0 to LNw - 1 do
    LSandbox.Writable[J] := ParamStr(6 + J);
  if not TryStrToInt(ParamStr(6 + LNw), LNum) or (LNum < 0) then
  begin
    WriteLn(StdErr, 'error: --landlock-confine-child bad readonly count');
    Exit(125);
  end;
  LNr := Integer(LNum);
  if ParamCount < 6 + LNw + LNr then
  begin
    WriteLn(StdErr, 'error: --landlock-confine-child truncated readonly list');
    Exit(125);
  end;
  SetLength(LSandbox.RoBinds, LNr);
  for J := 0 to LNr - 1 do
    LSandbox.RoBinds[J] := ParamStr(7 + LNw + J);
  { 目标参数起点 = 7+nw+nr（nr 位于 6+nw，只读表占 7+nw..6+nw+nr）。 }
  LBase := 6 + LNw + LNr;
  SetLength(LArgs, ParamCount - LBase);
  for J := LBase + 1 to ParamCount do
    LArgs[J - LBase - 1] := ParamStr(J);
  { 单源映射：与 core 沙箱测试同 LandlockSpecFromSandbox，不手造规则。 }
  if not SandboxLandlockRestrict(LSandbox, LRoot) then
  begin
    WriteLn(StdErr, 'error: landlock confine failed');
    Exit(125);
  end;
  LOut := Command(LExe).Args(LArgs).Dir(LRoot)
    .Stdout(stInherit).Stderr(stInherit).Status;
  if LOut.TimedOut or LOut.Cancelled or LOut.OutputLimited then
    Exit(124);
  Exit(LOut.ExitCode);
end;

begin
  SetLength(Args, ParamCount);
  for I := 1 to ParamCount do
    Args[I - 1] := ParamStr(I);

  { 自重入位优先（不经 RunCli，避免 CLI 解析污染沙箱载荷）。
    异常一律收拢为 125（confine-failed，fail-closed）：子内 spawn/等待抛
    框架错时不得以 217 崩溃（无 handler 的 Halt 路径会走 RTL 未处理打印
    并丢失消息）；借 framework Exception 取消息，alien 对象只给类名。 }
  if (ParamCount >= 1) and (ParamStr(1) = '--landlock-confine-child') then
  begin
    try
      Code := RunLandlockConfineChild;
    except
      on E: Exception do
      begin
        WriteLn(StdErr, 'error: landlock confine child failed: ', E.Message);
        Code := 125;
      end;
      on E: TObject do
      begin
        WriteLn(StdErr, 'error: landlock confine child failed (alien): ',
          E.ClassName);
        Code := 125;
      end;
    end;
    Halt(Code);
  end;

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
