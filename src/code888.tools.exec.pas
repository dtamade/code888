unit code888.tools.exec;

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.json,
  nextpas.core.json.value,
  nextpas.core.json.types,
  code888.protocol,
  code888.tools.base;

function TokenizeCommandLine(const S: string): TStringArray;
function ToolExec(const ACtx: TToolContext; const AInput: TJsonValue; out AResult: TToolResult): Boolean;

{ B17：exec 超时归一（纯函数，可直测）：<=0 → 内建默认（CODE888_TOOL_EXEC_
  DEFAULT_TIMEOUT_MS；旧“0=core 默认”无实现——core RunIn 本无超时）；
  超帽（CODE888_TOOL_EXEC_MAX_TIMEOUT_MS）钳回帽内（直接 Invoke 绕过
  cli schema 的纵深）。 }
function ResolveExecTimeoutMs(AConfiguredMs: Int64): Int64;

implementation

uses
  nextpas.core.exception,
  nextpas.core.text.utils,
  nextpas.core.path,
  nextpas.core.process,
  nextpas.core.process.sandbox,
  nextpas.core.time.base,
  code888.workspace.permission,
  code888.tools.errors;

function TokenizeCommandLine(const S: string): TStringArray;
var
  I, N: Integer;
  C: Char;
  InS, InD: Boolean;
  Cur: string;
  HasToken: Boolean;
  procedure Push;
  begin
    if not HasToken then Exit;
    SetLength(Result, N + 1);
    Result[N] := Cur;
    Inc(N);
    Cur := '';
    HasToken := False;
  end;
begin
  Result := nil; N := 0; InS := False; InD := False; Cur := ''; HasToken := False;
  for I := 1 to Length(S) do
  begin
    C := S[I];
    if InS then
    begin
      if C = '''' then InS := False else begin Cur := Cur + C; HasToken := True; end;
      if not InS then HasToken := True; // 空单引号 '' 视为已启动 token
    end
    else if InD then
    begin
      if C = '"' then InD := False else begin Cur := Cur + C; HasToken := True; end;
      if not InD then HasToken := True; // 空双引号 "" 视为已启动 token
    end
    else
      case C of
        ' ', #9, #10, #13: Push;
        '''': begin InS := True; HasToken := True; end;
        '"': begin InD := True; HasToken := True; end;
      else begin Cur := Cur + C; HasToken := True; end;
      end;
  end;
  if InS or InD then begin Result := nil; Exit; end;
  Push;
end;

function ResolveExecTimeoutMs(AConfiguredMs: Int64): Int64;
begin
  if AConfiguredMs <= 0 then
    Result := CODE888_TOOL_EXEC_DEFAULT_TIMEOUT_MS
  else if AConfiguredMs > CODE888_TOOL_EXEC_MAX_TIMEOUT_MS then
    Result := CODE888_TOOL_EXEC_MAX_TIMEOUT_MS
  else
    Result := AConfiguredMs;
end;

function ToolExec(const ACtx: TToolContext; const AInput: TJsonValue; out AResult: TToolResult): Boolean;
var
  CmdVal: TJsonValue;
  Cmd, ExePath, ErrOut: string;
  Tokens, Args, WrappedArgs: TStringArray;
  BwrapPath: string;
  I: Integer;
  LTimeoutMs: Int64;
  Out: TProcessOutput;
  Item: TToolStreamItem;
begin
  AResult := Default(TToolResult);
  if not AInput.IsObject then
  begin
    AResult := MakeErrResultCtx(TOOL_EXEC, ACtx.LogicalRoot, AInput, 'input must be an object');
    Exit(False);
  end;
  Cmd := '';
  CmdVal := AInput.ObjectGet('command');
  if CmdVal.IsValid and (CmdVal.Kind = jnkString) then Cmd := CmdVal.AsStr.ToString;
  if Cmd = '' then
  begin
    CmdVal := AInput.ObjectGet('cmd');
    if CmdVal.IsValid and (CmdVal.Kind = jnkString) then Cmd := CmdVal.AsStr.ToString;
  end;
  if Cmd = '' then
  begin
    AResult := MakeErrResultCtx(TOOL_EXEC, ACtx.LogicalRoot, AInput, 'missing command');
    Exit(False);
  end;
  if HasCommandChain(Cmd) then
  begin
    AResult := MakeErrResultCtx(TOOL_EXEC, ACtx.LogicalRoot, AInput, 'denied: command chain not allowed: ' + Copy(Cmd,1,120));
    Exit(False);
  end;
  Tokens := TokenizeCommandLine(Cmd);
  if Length(Tokens) = 0 then
  begin
    AResult := MakeErrResultCtx(TOOL_EXEC, ACtx.LogicalRoot, AInput, 'invalid command line: ' + Copy(Cmd,1,120));
    Exit(False);
  end;
  if ExecCommandPrincipal(Cmd) = '' then
  begin
    AResult := MakeErrResultCtx(TOOL_EXEC, ACtx.LogicalRoot, AInput, 'empty command name');
    Exit(False);
  end;
  if not TryLookPath(Tokens[0], ExePath) then
  begin
    AResult := MakeErrResultCtx(TOOL_EXEC, ACtx.LogicalRoot, AInput, 'command not found: ' + Tokens[0]);
    Exit(False);
  end;
  SetLength(Args, Length(Tokens) - 1);
  for I := 1 to High(Tokens) do Args[I-1] := Tokens[I];
  { B17：超时恒有界（三仓一致：codex 10s 默认过期 / opencode 2min 默认；
    旧 0→无界 RunIn 与“0=core 默认”契约相悖，core RunIn 本无超时）。 }
  LTimeoutMs := ResolveExecTimeoutMs(ACtx.ExecTimeoutMs);
  try
    if not IsEmptySandboxSpec(ACtx.Sandbox) then
    begin
      if not TryLookPath('bwrap', BwrapPath) then
      begin
        AResult := MakeErrResultCtx(TOOL_EXEC, ACtx.LogicalRoot, AInput, 'sandboxed: bwrap unavailable');
        Exit(False);
      end;
      WrappedArgs := BuildBwrapCommand(ACtx.Sandbox, ExePath, Args);
      Out := RunInTimeout(BwrapPath, WrappedArgs, ACtx.LogicalRoot, TDuration.FromMilliseconds(LTimeoutMs));
    end
    else
      Out := RunInTimeout(ExePath, Args, ACtx.LogicalRoot, TDuration.FromMilliseconds(LTimeoutMs));
    if Assigned(ACtx.OnStream) and (Out.StdOut <> '') then
    begin
      Item.Kind := tskText; Item.Text := Out.StdOut;
      ACtx.OnStream(Item);
    end;
  except
    on E: EProcessError do
    begin
      AResult := MakeErrResultCtx(TOOL_EXEC, ACtx.LogicalRoot, AInput, 'exec failed: ' + E.Message);
      Exit(False);
    end;
    { B17：异类异常收拢（B10 先例）：core 系之外逃逸会杀 turn（daemon 池 worker
      无 except，TurnTaskProc 仅 finally；TUI/CLI 亦无兜底）→ 落 tool_result，
      turn 存活。on E: Exception 只认 core 系，故 TObject 全接。 }
    on E: Exception do
    begin
      AResult := MakeErrResultCtx(TOOL_EXEC, ACtx.LogicalRoot, AInput, 'exec failed: ' + E.Message);
      Exit(False);
    end;
    on E: TObject do
    begin
      AResult := MakeErrResultCtx(TOOL_EXEC, ACtx.LogicalRoot, AInput, 'exec failed: foreign: ' + CurrentExceptionMessage);
      Exit(False);
    end;
  end;
  if Out.TimedOut then
  begin
    AResult := MakeErrResultCtx(TOOL_EXEC, ACtx.LogicalRoot, AInput, 'timed out after ' + IntToStr(LTimeoutMs) + 'ms');
    Exit(False);
  end;
  if Out.ExitCode <> 0 then
  begin
    if Out.StdErr <> '' then ErrOut := Out.StdErr else ErrOut := Out.StdOut;
    AResult := MakeErrResultCtx(TOOL_EXEC, ACtx.LogicalRoot, AInput, 'failed (exit ' + IntToStr(Out.ExitCode) + '): ' + Trim(ErrOut));
    Exit(False);
  end;
  AResult := MakeToolResultOkText('', Out.StdOut);
  Result := True;
end;

end.
