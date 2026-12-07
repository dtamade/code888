program code888;
{**
 * code888 CLI 入口（Phase 1）。
 *}

{$mode objfpc}{$H+}

uses
  nextpas.core.thread.init,
  nextpas.core.base,
  nextpas.core.exception,
  nextpas.core.fs,
  nextpas.core.fs.base,
  nextpas.core.fs.intf,
  nextpas.core.platform.console,
  nextpas.core.process,
  nextpas.core.process.base,
  nextpas.core.process.command,
  nextpas.core.process.sandbox,
  nextpas.core.text.conv,
  nextpas.core.time,
  code888.cli,
  code888.tui.mermaid,
  code888.tui.mermaid.model,
  code888.tui.mermaid.render,
  code888.tui.mermaid.worker;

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

{ P2-162：mermaid worker 自重入子进程（与 --landlock-confine-child 同模式：
  不经 RunCli，避免 CLI 解析与终端初始化污染载荷）。
  协议见 code888.tui.mermaid.worker；stdin = 源码，stdout = 行协议。
  测试钩子（生产父进程不传）：--hang-ms N 超时门；--flood 输出帽门。 }
function ReadAllStdin(out ASrc: string): Boolean;
const
  kChunk = 4096;
  kCap = 64 * 1024;
var
  LBuf: array[0..kChunk - 1] of Byte;
  LN, LTotal: Integer;
  LChunk: string;
begin
  ASrc := '';
  LTotal := 0;
  repeat
    LN := platform_console_read(0, @LBuf[0], kChunk);
    if LN < 0 then
      Exit(False);
    if LN = 0 then
      Break;
    Inc(LTotal, LN);
    if LTotal > kCap + 1 then
      Exit(False);
    SetLength(LChunk, LN);
    Move(LBuf[0], LChunk[1], LN);
    ASrc := ASrc + LChunk;
  until False;
  Result := True;
end;

function WriteAllStdout(const S: string): Boolean;
var
  LOff, LN: Integer;
begin
  LOff := 1;
  while LOff <= Length(S) do
  begin
    LN := platform_console_write(1, @S[LOff], Length(S) - LOff + 1);
    if LN <= 0 then
      Exit(False);
    Inc(LOff, LN);
  end;
  Result := True;
end;

function WriteAllFile(const APath, S: string): Boolean;
var
  LFile: IFile;
  LOff, LN: Integer;
begin
  Result := False;
  LFile := nextpas.core.fs.Create(APath, 420);
  try
    LOff := 1;
    while LOff <= Length(S) do
    begin
      LN := Integer(LFile.Write(S[LOff], SizeUInt(Length(S) - LOff + 1)));
      if LN <= 0 then
        Exit(False);
      Inc(LOff, LN);
    end;
    LFile.Close;
    Result := True;
  except
    on E: Exception do
      Result := False;
  end;
end;

function RunMermaidRenderChild: Integer;
var
  I, LHangMs: Integer;
  LSrc, LWire, LInPath, LOutPath: string;
  LArt: TMermaidArt;
  LInfo: TFileInfo;
  LFlood: Boolean;
  LNum: Int64;
begin
  LHangMs := 0;
  LFlood := False;
  LInPath := '';
  LOutPath := '';
  I := 2;
  while I <= ParamCount do
  begin
    if ParamStr(I) = '--hang-ms' then
    begin
      if I = ParamCount then
      begin
        WriteLn(StdErr, 'error: --hang-ms needs a value');
        Exit(3);
      end;
      if not TryStrToInt(ParamStr(I + 1), LNum) or (LNum < 0) then
      begin
        WriteLn(StdErr, 'error: --hang-ms bad value');
        Exit(3);
      end;
      LHangMs := Integer(LNum);
      Inc(I);
    end
    else if ParamStr(I) = '--flood' then
      LFlood := True
    else if ParamStr(I) = '--in' then
    begin
      if I = ParamCount then
      begin
        WriteLn(StdErr, 'error: --in needs a path');
        Exit(3);
      end;
      LInPath := ParamStr(I + 1);
      Inc(I);
    end
    else if ParamStr(I) = '--out' then
    begin
      if I = ParamCount then
      begin
        WriteLn(StdErr, 'error: --out needs a path');
        Exit(3);
      end;
      LOutPath := ParamStr(I + 1);
      Inc(I);
    end
    else
    begin
      WriteLn(StdErr, 'error: unknown mermaid child flag: ', ParamStr(I));
      Exit(3);
    end;
    Inc(I);
  end;
  if LInPath = '' then
  begin
    if not ReadAllStdin(LSrc) then
    begin
      WriteLn(StdErr, 'error: mermaid child stdin read failed');
      Exit(3);
    end;
  end
  else
  begin
    LInfo := nextpas.core.fs.Stat(LInPath);
    if (LInfo.Size < 0) or (LInfo.Size > Int64(64 * 1024)) then
    begin
      WriteLn(StdErr, 'error: mermaid child source over cap');
      Exit(3);
    end;
    LSrc := nextpas.core.fs.ReadFileText(LInPath);
  end;
  if Int64(Length(LSrc)) > Int64(64 * 1024) then
  begin
    WriteLn(StdErr, 'error: mermaid child source over cap');
    Exit(3);
  end;
  if LHangMs > 0 then
    TSleep.ForDuration(TDuration.FromMilliseconds(LHangMs));
  if LFlood then
  begin
    SetLength(LWire, 70 * 1024);
    FillChar(LWire[1], Length(LWire), Ord('x'));
    if LOutPath <> '' then
    begin
      if not WriteAllFile(LOutPath, LWire) then
        Exit(3);
    end
    else if not WriteAllStdout(LWire) then
      Exit(3);
    Exit(0);
  end;
  { 走无界渲染体（render 单元），不经过门面 TuiMermaidRender 的同步 offload
    判定——子进程本身就是隔离执行体。产物仍须过三重封顶的**实际尺寸**判据：
    这正是 worker 的价值（同步路径只能按源码预估计拒绝，可能误伤）。 }
  LArt := code888.tui.mermaid.render.TuiMermaidRender(LSrc);
  if LArt.OK and (not TuiMermaidRowsLimitsOk(LArt.Rows)) then
    LArt := code888.tui.mermaid.model.FallbackArt(LSrc, True);
  LWire := MermaidWorkerEncode(LArt, MermaidWorkerExecMaxOutputBytes);
  if LWire = '' then
  begin
    WriteLn(StdErr, 'error: mermaid child output over cap');
    Exit(4);
  end;
  if LOutPath <> '' then
  begin
    if not WriteAllFile(LOutPath, LWire) then
      Exit(3);
  end
  else if not WriteAllStdout(LWire) then
    Exit(3);
  Exit(0);
end;

begin
  SetLength(Args, ParamCount);
  for I := 1 to ParamCount do
    Args[I - 1] := ParamStr(I);

  { P2-162：mermaid worker 自重入位（优先于 RunCli；异常收拢为 3，fail-closed
    回退源由父侧裁决）。 }
  if (ParamCount >= 1) and (ParamStr(1) = '--mermaid-render-child') then
  begin
    try
      Code := RunMermaidRenderChild;
    except
      on E: Exception do
      begin
        WriteLn(StdErr, 'error: mermaid render child failed: ', E.Message);
        Code := 3;
      end;
      on E: TObject do
      begin
        WriteLn(StdErr, 'error: mermaid render child failed (alien): ',
          E.ClassName);
        Code := 3;
      end;
    end;
    Halt(Code);
  end;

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
    on E: TObject do
    begin
      { LR-31: broken pipe / closed stdout is a normal pager termination; do
        not print a stack or a misleading error. Catch TObject because FPC's
        EInOutError is not a nextpas.core Exception descendant. }
      if Pos('EInOutError', E.ClassName) > 0 then
        Code := 0
      else if E is Exception then
      begin
        WriteLn(StdErr, 'error: ', Exception(E).Message);
        Code := 2;
      end
      else
        Code := 2;
    end;
  end;
  Halt(Code);
end.
