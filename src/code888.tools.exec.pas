unit code888.tools.exec;

{**
 * tools.exec — Exec/取消令牌单源（取消令牌桥直达 TChild Kill + core.thread.intf TToolContext.Cancel；命令风险门见 permission）。
 */}


{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.async.cancellation,
  nextpas.core.base,
  nextpas.core.json,
  nextpas.core.json.value,
  nextpas.core.json.types,
  nextpas.core.thread.intf,
  code888.protocol,
  code888.tools.base;

function TokenizeCommandLine(const S: string): TStringArray;
{ 窄主路（P1-B2：Exec/文件域切片；const 引用零拷贝）。旧 TToolContext 重载仅
  deprecated 转发一轮（经 ExecCtxFromToolCtx），下一轮删除。 }
function ToolExec(const ACtx: TExecCtx; const AInput: TJsonValue; out AResult: TToolResult): Boolean; overload;
function ToolExec(const ACtx: TToolContext; const AInput: TJsonValue; out AResult: TToolResult): Boolean; overload;
  deprecated 'use ToolExec(TExecCtx) narrow slice (via ExecCtxFromToolCtx)';

{ Wave 4 刀 14 (D35)：高风险命令判定（纯函数；小写子串匹配，v1 模式集：
  rm -rf 系 / mkfs / dd 落盘 / fork 炸弹 / 关机重启 / drop database）。
  命中即须第二模型复核，不过审不执行。 }
function ExecShellStartArgs(const AShell: string; const ACmd: string): TStringArray;
function IsHighRiskCommand(const ACmd: string): Boolean;

{ D35 复核 verdict 解析（纯函数；保守：去空白转大写后以 APPROVE 开头
  才算通过，其余一律拒绝，空串拒绝）。 }
function ParseReviewVerdict(const AText: string): Boolean;

{ B17：exec 超时归一（纯函数，可直测）：<=0 → 内建默认（CODE888_TOOL_EXEC_
  DEFAULT_TIMEOUT_MS；旧“0=core 默认”无实现——core RunIn 本无超时）；
  超帽（CODE888_TOOL_EXEC_MAX_TIMEOUT_MS）钳回帽内（直接 Invoke 绕过
  cli schema 的纵深）。 }
function ResolveExecTimeoutMs(AConfiguredMs: Int64): Int64;

{ turn 同步令牌→异步桥测试缝：供语义门测直构造待测桥；
  生产仍经 ExecRun 内部构造，行为一致。 }
function CreateTurnCancelAdapter(const ASrc: ICancellationToken): IAsyncCancellationToken;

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

type
  { turn 同步取消令牌 → TChild 异步令牌桥（tools 私有；唯一消费者 TChild
    仅轮询 IsCancelled）。Cancel 置本地位（源令牌不可反向取消）；
    OnCancel 在已取消时即调，否则登记（源侧切换只经轮询可见，不另起
    观察线程）；子令牌共享源、本地位独立；Detach 无父链可摘（no-op）。 }
  TTurnCancelAdapter = class(TInterfacedObject, IAsyncCancellationToken)
  private
    FSrc: ICancellationToken;
    FLocal: Boolean;
    FCbs: array of TCancelCallback;
    FCtxs: array of Pointer;
  public
    constructor Create(const ASrc: ICancellationToken);
    procedure Cancel;
    function IsCancelled: Boolean;
    procedure OnCancel(ACallback: TCancelCallback; AContext: Pointer = nil);
    procedure RemoveOnCancel(ACallback: TCancelCallback; AContext: Pointer = nil);
    function CreateChildToken: IAsyncCancellationToken;
    procedure DetachFromParent;
    function WaitForCancel(ATimeoutMs: UInt32 = 0): Boolean;
  end;

constructor TTurnCancelAdapter.Create(const ASrc: ICancellationToken);
begin
  inherited Create;
  FSrc := ASrc;
end;

procedure TTurnCancelAdapter.Cancel;
var
  I: Integer;
begin
  FLocal := True;
  for I := 0 to High(FCbs) do
    FCbs[I](FCtxs[I]);
  SetLength(FCbs, 0);
  SetLength(FCtxs, 0);
end;

function TTurnCancelAdapter.IsCancelled: Boolean;
begin
  Result := FLocal or ((FSrc <> nil) and FSrc.IsCancelled);
end;

procedure TTurnCancelAdapter.OnCancel(ACallback: TCancelCallback; AContext: Pointer);
begin
  if IsCancelled then
  begin
    ACallback(AContext);
    Exit;
  end;
  SetLength(FCbs, Length(FCbs) + 1);
  SetLength(FCtxs, Length(FCtxs) + 1);
  FCbs[High(FCbs)] := ACallback;
  FCtxs[High(FCtxs)] := AContext;
end;

procedure TTurnCancelAdapter.RemoveOnCancel(ACallback: TCancelCallback; AContext: Pointer);
var
  I, J: Integer;
begin
  for I := High(FCbs) downto 0 do
    if (FCbs[I] = ACallback) and (FCtxs[I] = AContext) then
    begin
      for J := I to High(FCbs) - 1 do
      begin
        FCbs[J] := FCbs[J + 1];
        FCtxs[J] := FCtxs[J + 1];
      end;
      SetLength(FCbs, Length(FCbs) - 1);
      SetLength(FCtxs, Length(FCtxs) - 1);
    end;
end;

function TTurnCancelAdapter.CreateChildToken: IAsyncCancellationToken;
begin
  Result := TTurnCancelAdapter.Create(FSrc);
end;

procedure TTurnCancelAdapter.DetachFromParent;
begin
  { 无父侧注册表（子只共享源引用），摘链 no-op（幂等安全） }
end;

function TTurnCancelAdapter.WaitForCancel(ATimeoutMs: UInt32): Boolean;
begin
  if FLocal then
    Exit(True);
  if FSrc = nil then
    Exit(False);
  if IsCancelled then
    Exit(True);
  if ATimeoutMs = 0 then
  begin
    { 无限等待：单次源事件阻塞（取消即醒，ms 级；零轮询零新线程，
      复用源令牌内部事件；本地快路径已前查，返回后复查兜底） }
    if FSrc.WaitCancellation(High(Int64)) then
      Exit(True);
    Result := IsCancelled;
  end
  else
    Result := IsCancelled or FSrc.WaitCancellation(Int64(ATimeoutMs) * 1000000);
end;

function CreateTurnCancelAdapter(const ASrc: ICancellationToken): IAsyncCancellationToken;
begin
  Result := TTurnCancelAdapter.Create(ASrc);
end;

{ Exec 执行单点（超时 + 可选取消）：Cancel=nil 走旧 RunInTimeout；
  非 nil 经 TCommand 取消通道（取消即 Kill，对照 opencode shell abort）。
  超时/输出帽与旧路径逐项一致（Timeout + 64MiB MaxOutput）。 }
function ExecRun(const AExePath: string; const AArgs: TStringArray;
  const ACtx: TExecCtx; ATimeoutMs: Int64): TProcessOutput;
var
  LAdapter: IAsyncCancellationToken;
begin
  if ACtx.Cancel = nil then
    Result := RunInTimeout(AExePath, AArgs, ACtx.LogicalRoot,
      TDuration.FromMilliseconds(ATimeoutMs))
  else
  begin
    LAdapter := TTurnCancelAdapter.Create(ACtx.Cancel);
    Result := Command(AExePath).Args(AArgs).Dir(ACtx.LogicalRoot)
      .Timeout(TDuration.FromMilliseconds(ATimeoutMs))
      .MaxOutput(cProcessDefaultMaxOutput).CancelToken(LAdapter).Output;
  end;
end;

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

function ExecShellStartArgs(const AShell: string; const ACmd: string): TStringArray;
var
  L: string;
begin
  { T5 shell 启动表（纯函数；借 codex shell 分叉形，拒绝 zsh-fork 后端）：
    posix 系经 -c；powershell 经 -NoProfile -Command；cmd 经 /c；
    未知 shell 返回空数组（调用方 fail-closed）。绝不经 sh 隐式执行。 }
  L := LowerCase(Trim(AShell));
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

function IsHighRiskCommand(const ACmd: string): Boolean;
var
  L: string;
begin
  L := LowerCase(Trim(ACmd));
  Result :=
    (Pos('rm -rf', L) > 0) or (Pos('rm -fr', L) > 0) or
    (Pos('rm -r /', L) > 0) or (Pos('rm --recursive', L) > 0) or
    (Pos('mkfs', L) > 0) or
    ((Pos('dd ', L) > 0) and (Pos('of=', L) > 0)) or
    (Pos(':(){:|:&};:', L) > 0) or
    (Pos('shutdown', L) > 0) or (Pos('poweroff', L) > 0) or
    (Pos('reboot', L) > 0) or
    (Pos('drop database', L) > 0) or
    { T5 Windows 高危集（fail-closed 方向：命中即复核；旧直通视为漏洞修复） }
    (Pos('del /s', L) > 0) or (Pos('del /f', L) > 0) or
    (Pos('format ', L) > 0) or
    (Pos('remove-item', L) > 0) or
    (Pos('invoke-expression', L) > 0) or (Pos('iex ', L) > 0) or
    (Pos('rd /s', L) > 0);
end;

function ParseReviewVerdict(const AText: string): Boolean;
var
  L: string;
begin
  L := UpperCase(Trim(AText));
  Result := Copy(L, 1, Length('APPROVE')) = 'APPROVE';
end;

function ToolExec(const ACtx: TExecCtx; const AInput: TJsonValue; out AResult: TToolResult): Boolean; overload;
var
  CmdVal: TJsonValue;
  Cmd, ExePath, ErrOut: string;
  Tokens, Args, WrappedArgs: TStringArray;
  BwrapPath: string;
  I: Integer;
  LTimeoutMs: Int64;
  LReviewOk: Boolean;
  Out: TProcessOutput;
  Item: TToolStreamItem;
  InputIsObj: Boolean;
begin
  AResult := Default(TToolResult);
  { B104：守卫自身 fail-closed——空 doc 上 IsObject 即 AV（Kind 直解引用），
    此处收拢为 False，走干净 'must be an object' 错误（snippet 通道已同期
    fail-closed），不杀 turn。 }
  try
    InputIsObj := AInput.IsObject;
  except
    on E: TObject do
      InputIsObj := False;
  end;
  if not InputIsObj then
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
  { Wave 4 刀 14 (D35)：高风险命令第二模型复核（默认开，TOML 可配关；
    无通道/通道故障/ verdict 不过一律 fail-closed 拒绝，不执行）。 }
  if ACtx.ReviewHighRisk and IsHighRiskCommand(Cmd) then
  begin
    if not Assigned(ACtx.OnReviewCommand) then
    begin
      AResult := MakeErrResultCtx(TOOL_EXEC, ACtx.LogicalRoot, AInput,
        'denied: high-risk command needs reviewer, none bound (D35): ' + Copy(Cmd, 1, 120));
      Exit(False);
    end;
    LReviewOk := False;
    try
      if not ACtx.OnReviewCommand(Cmd, LReviewOk) then
      begin
        AResult := MakeErrResultCtx(TOOL_EXEC, ACtx.LogicalRoot, AInput,
          'denied: command reviewer unavailable (D35): ' + Copy(Cmd, 1, 120));
        Exit(False);
      end;
    except
      on E: Exception do
      begin
        AResult := MakeErrResultCtx(TOOL_EXEC, ACtx.LogicalRoot, AInput,
          'denied: command reviewer failed (D35): ' + E.Message);
        Exit(False);
      end;
    end;
    if not LReviewOk then
    begin
      AResult := MakeErrResultCtx(TOOL_EXEC, ACtx.LogicalRoot, AInput,
        'denied: command rejected by reviewer (D35): ' + Copy(Cmd, 1, 120));
      Exit(False);
    end;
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
      Out := ExecRun(BwrapPath, WrappedArgs, ACtx, LTimeoutMs);
    end
    else
      Out := ExecRun(ExePath, Args, ACtx, LTimeoutMs);
    if Assigned(ACtx.OnStream) and (Out.StdOut <> '') then
    begin
      Item.Kind := tskText; Item.Text := Out.StdOut;
      ACtx.OnStream(Item);
    end;
  except
    on E: EProcessError do
    begin
      { spawn 前拒收抛 EProcessError（core 原文带 cancelled）：令牌已取消即
        归一为取消错，与中途 Kill 的 Cancelled 映射一致 }
      if (ACtx.Cancel <> nil) and ACtx.Cancel.IsCancelled then
      begin
        AResult := MakeErrResultCtx(TOOL_EXEC, ACtx.LogicalRoot, AInput, 'cancelled');
        Exit(False);
      end;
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
  if Out.Cancelled then
  begin
    { 取消优先于超时（同 ms 竞争时用户意图为准；对照 opencode abort 盖超时） }
    AResult := MakeErrResultCtx(TOOL_EXEC, ACtx.LogicalRoot, AInput, 'cancelled');
    Exit(False);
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

function ToolExec(const ACtx: TToolContext; const AInput: TJsonValue; out AResult: TToolResult): Boolean; overload;
var
  LExec: TExecCtx;
begin
  { 旧入口一轮 deprecated 转发（零拷贝投影后走窄主路；语义恒等） }
  LExec := ExecCtxFromToolCtx(ACtx);
  Result := ToolExec(LExec, AInput, AResult);
end;

end.
