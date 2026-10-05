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
  code888.shared.shell,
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

{ L6 codeServer888 §5b：执行上限裁决纯面（可直测；无 IO；判定委托 config
  纯面单源 ExecMemMbResolve/ExecCpuSResolve，不在两处各写阈值）。
  内存：ACtx.ExecMemLimitMb 经兆字节字节面 ExecMemLimitBytes 落 64..8192MB
  判定——0→512M 缺省；界外 AOk=False 由调用方启动拒（pre-spawn，子进程
  永不建）；界内 AMemMb。CPU：ACtx.ExecCpuLimitS 经 ExecCpuSResolve——
  0→60s 缺省；界外 AOk=False 由调用方与超时门合并为进程组杀；界内 ACpuS。
  内核 RLIMIT_AS/JobObjects 经 core 门面强制（`ICommand.MemoryLimitBytes`，
  pin ≥ L6 反哺版；超限内核杀子进程，引擎收 `OutOfMemory` 具名失败继续服务）。阈值与 config §5b 两键同值（整数兆 1024*1024，见 §5b 两键，
  不在两处各写一遍）。 }
function ResolveExecMemCpuLimits(const ACtx: TExecCtx; out AMemMb, ACpuS: Int64;
  out AMemOk, ACpuOk: Boolean): Boolean;
{ §5b 内存帽字节面（可直测；0→512M 缺省字节；界外返 0 由调用方拒）。 }
function ExecMemLimitBytes(AMemMb: Int64): Int64;
{ L6 T4（M5）：输出缓冲联动纯面（可直测；ExecRun 调用）——
  min(64MiB core 默认, memCap)；AMemBytes ≤ 0（不限）守 64MiB 默认。 }
function ExecMaxOutputFor(AMemBytes: Int64): Int64;
{ L6 T4（M3 CPU 冻结）：CPU 帽 = turn 级超时上限 min() 纯面（可直测；
  ToolExec 调用）——配置超时>0 且 CPU 界内且 cpu*1000 更严才收紧，
  其余守归一超时；与旧内联语义逐项一致。独立 CPU 配额书面 defer。 }
function ExecTimeoutCpuMin(AResolvedTimeoutMs, AConfiguredTimeoutMs,
  ACpuS: Int64): Int64;
{ E-series T-E4：CPU 超时合并单源（与 ExecTimeoutCpuMin 逐项一致；
  env.pas 胖门预钳制同语义收敛于此，调用方传原值即可，范围判定内聚）。
  条件：配置超时>0 且 5≤CpuS≤3600 且 cpu*1000 更严才收紧。 }
procedure ApplyCpuTimeoutCap(var ATimeoutMs: Int64;
  AConfiguredTimeoutMs, ACpuS: Int64);
{ E-series T-E4：执行上限拒绝文面单源（`want 64..8192MB / want 5..3600s
  / want 1..400pct` 字面全仓唯一出处；调用方只传 Which+Value+WithDefault，
  不自写字面）。
  Which='mem'/'cpu'/'quota'；WithDefault=True 追加 `, 0=default 512MB/60s/off`
  （daemon 门用），False 为 ToolExec 形（无缺省注）。 }
function ExecLimitDeniedReason(const AWhich: string; AValue: Int64;
  AWithDefault: Boolean = False): string;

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
  code888.config,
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

{ Exec 执行单点（超时 + 可选取消 + 内存帽 + CPU 配额 + 进程组）：
  Cancel=nil 与非 nil 走同一 Command 链（与旧 RunInTimeout 逐项一致：
  Dir + Timeout + Output；RunInTimeout 本就是该链的薄包装）。
  L6：AMemBytes 经 MemoryLimitBytes 传 core（0=不布防）；双路径恒
  NewProcessGroup(True)——超时/取消击杀含孙进程（core group-means-group；
  未建组旧语义已无调用方）。M5：输出缓冲 min(64MiB, memCap)，0=不限守默认。
  E-series T-E9：ACpuQuotaPct 经 CpuQuotaPct 传 core（0=不布防继承；
  1..400 界内节流非杀；界外由调用方 pre-spawn 拒，永不到此）。
  沙箱分支同链（bwrap 子进程同样被帽；RLIMIT_AS 经 exec 继承进真子进程）。 }
function ExecRun(const AExePath: string; const AArgs: TStringArray;
  const ACtx: TExecCtx; ATimeoutMs: Int64; AMemBytes: Int64;
  ACpuQuotaPct: Int32): TProcessOutput;
var
  LAdapter: IAsyncCancellationToken;
  LMaxOut: Int64;
begin
  LMaxOut := ExecMaxOutputFor(AMemBytes);
  if ACtx.Cancel = nil then
    Result := Command(AExePath).Args(AArgs).Dir(ACtx.LogicalRoot)
      .Timeout(TDuration.FromMilliseconds(ATimeoutMs))
      .MaxOutput(LMaxOut).MemoryLimitBytes(AMemBytes)
      .CpuQuotaPct(ACpuQuotaPct)
      .NewProcessGroup(True).Output
  else
  begin
    LAdapter := TTurnCancelAdapter.Create(ACtx.Cancel);
    Result := Command(AExePath).Args(AArgs).Dir(ACtx.LogicalRoot)
      .Timeout(TDuration.FromMilliseconds(ATimeoutMs))
      .MaxOutput(LMaxOut).MemoryLimitBytes(AMemBytes)
      .CpuQuotaPct(ACpuQuotaPct)
      .NewProcessGroup(True).CancelToken(LAdapter).Output;
  end;
end;

function ExecMaxOutputFor(AMemBytes: Int64): Int64;
begin
  Result := cProcessDefaultMaxOutput;
  if (AMemBytes > 0) and (AMemBytes < Result) then
    Result := AMemBytes;
end;

function ExecTimeoutCpuMin(AResolvedTimeoutMs, AConfiguredTimeoutMs,
  ACpuS: Int64): Int64;
begin
  Result := AResolvedTimeoutMs;
  ApplyCpuTimeoutCap(Result, AConfiguredTimeoutMs, ACpuS);
end;

{ E-series T-E4：CPU 合并单源实现（ExecTimeoutCpuMin 与 env 胖门同语义）。 }
procedure ApplyCpuTimeoutCap(var ATimeoutMs: Int64;
  AConfiguredTimeoutMs, ACpuS: Int64);
begin
  if (AConfiguredTimeoutMs > 0) and (ACpuS >= 5) and (ACpuS <= 3600) and
    (Int64(ACpuS) * 1000 < ATimeoutMs) then
    ATimeoutMs := Int64(ACpuS) * 1000;
end;

{ E-series T-E4：拒绝文面单源实现（字面唯一出处，调用方禁自写）。 }
function ExecLimitDeniedReason(const AWhich: string; AValue: Int64;
  AWithDefault: Boolean): string;
begin
  if AWhich = 'mem' then
  begin
    Result := 'tools.exec_mem_limit_mb out of range (want 64..8192MB';
    if AWithDefault then
      Result := Result + ', 0=default 512MB';
    Result := Result + '): ' + IntToStr(AValue);
    Exit;
  end;
  if AWhich = 'cpu' then
  begin
    Result := 'tools.exec_cpu_limit_s out of range (want 5..3600s';
    if AWithDefault then
      Result := Result + ', 0=default 60s';
    Result := Result + '): ' + IntToStr(AValue);
    Exit;
  end;
  { E-series T-E9：配额拒因入单源（daemon 门与 ToolExec 同字面；0=关合法只走
    界外分支，调用方先判定 Ok 再取文面）。 }
  if AWhich = 'quota' then
  begin
    Result := 'tools.exec_cpu_quota_pct out of range (want 1..400pct';
    if AWithDefault then
      Result := Result + ', 0=off';
    Result := Result + '): ' + IntToStr(AValue);
    Exit;
  end;
  Result := 'tools.exec limit out of range: ' + IntToStr(AValue);
end;

function ResolveExecMemCpuLimits(const ACtx: TExecCtx; out AMemMb, ACpuS: Int64;
  out AMemOk, ACpuOk: Boolean): Boolean;
begin
  { code888 侧只传数据（§12 L6：平台调用归 core）；判定走 config 纯面单源。 }
  AMemMb := ExecMemMbResolve(ACtx.ExecMemLimitMb, AMemOk);
  ACpuS := ExecCpuSResolve(ACtx.ExecCpuLimitS, ACpuOk);
  Result := AMemOk and ACpuOk;
end;

function ExecMemLimitBytes(AMemMb: Int64): Int64;
var
  Ok: Boolean;
  Eff: Int64;
begin
  { §5b 字节面：经 config 单源判定；界外返 0 由调用方 pre-spawn 拒。 }
  Eff := ExecMemMbResolve(AMemMb, Ok);
  if not Ok then
    Exit(0);
  Result := Eff * 1024 * 1024;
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
begin
  { T5 shell 启动表委托 `shared.shell.ShellStartArgs` 单源（X1）：
    posix 系经 -c；powershell 经 -NoProfile -Command；cmd 经 /c；
    未知 shell 返回空数组（调用方 fail-closed）。绝不经 sh 隐式执行。 }
  Result := ShellStartArgs(AShell, ACmd);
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
  LMemMb, LCpuS: Int64;
  LMemOk, LCpuOk: Boolean;
  LMemBytes: Int64;
  { E-series T-E9：CPU 配额有效值（0=关不布防；界外 pre-spawn 拒，子进程永不建）。 }
  LQuotaPct: Int32;
  LQuotaRaw: Int64;
  LQuotaOk: Boolean;
  LReviewOk: Boolean;
  Out: TProcessOutput;
  Item: TToolStreamItem;
  InputIsObj: Boolean;
begin
  AResult := Default(TToolResult);
  Out := Default(TProcessOutput);
  Item := Default(TToolStreamItem);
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
  { L6 codeServer888 §5b：上限裁决走窄片 §5b 两键（pre-spawn 启动拒；
    内存界外子进程永不建；CPU 界外与超时门合并为进程组杀）。
    E-series T-E9：配额经 config 纯面有效化（0=关；界外 pre-spawn 拒，
    子进程永不建；界内透传 ExecRun → core CpuQuotaPct）。 }
  if not ResolveExecMemCpuLimits(ACtx, LMemMb, LCpuS, LMemOk, LCpuOk) then
  begin
    { E-series T-E4：拒因走单源（字面唯一出处，禁自写）。 }
    if not LMemOk then
      AResult := MakeErrResultCtx(TOOL_EXEC, ACtx.LogicalRoot, AInput,
        'denied: ' + ExecLimitDeniedReason('mem', ACtx.ExecMemLimitMb))
    else
      AResult := MakeErrResultCtx(TOOL_EXEC, ACtx.LogicalRoot, AInput,
        'denied: ' + ExecLimitDeniedReason('cpu', ACtx.ExecCpuLimitS));
    Exit(False);
  end;
  LQuotaRaw := ACtx.ExecCpuQuotaPct;
  LQuotaPct := Int32(ExecCpuQuotaPctResolve(LQuotaRaw, LQuotaOk));
  if not LQuotaOk then
  begin
    AResult := MakeErrResultCtx(TOOL_EXEC, ACtx.LogicalRoot, AInput,
      'denied: ' + ExecLimitDeniedReason('quota', LQuotaRaw));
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
    旧 0→无界 RunIn 与“0=core 默认”契约相悖，core RunIn 本无超时）。
    §5b CPU 帽并入超时门：ACtx.ExecCpuLimitS 界内 cap 与配置超时取严
    （进程组杀含孙进程，见 ExecRun 超时通道），超时错文面不变。 }
  LTimeoutMs := ResolveExecTimeoutMs(ACtx.ExecTimeoutMs);
  LTimeoutMs := ExecTimeoutCpuMin(LTimeoutMs, ACtx.ExecTimeoutMs, LCpuS);
  { L6：界内内存帽落字节面传 ExecRun（界外上游已拒，此处恒 >0）。 }
  LMemBytes := ExecMemLimitBytes(LMemMb);
  try
    if not IsEmptySandboxSpec(ACtx.Sandbox) then
    begin
      if not TryLookPath('bwrap', BwrapPath) then
      begin
        AResult := MakeErrResultCtx(TOOL_EXEC, ACtx.LogicalRoot, AInput, 'sandboxed: bwrap unavailable');
        Exit(False);
      end;
      WrappedArgs := BuildBwrapCommand(ACtx.Sandbox, ExePath, Args);
      Out := ExecRun(BwrapPath, WrappedArgs, ACtx, LTimeoutMs, LMemBytes,
        LQuotaPct);
    end
    else
      Out := ExecRun(ExePath, Args, ACtx, LTimeoutMs, LMemBytes, LQuotaPct);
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
      turn 存活。AV/外部错（EAccessViolation 等）经类名收拢为具名 external 面，
      不与 foreign（非 Exception 异类）混淆。on E: Exception 只认 core 系，
      故 TObject 全接。 }
    on E: Exception do
    begin
      if (E.ClassName = 'EAccessViolation') or (E.ClassName = 'EExternal') or
        (E.ClassName = 'EExternalException') or (Pos('EExternal', E.ClassName) = 1) then
        AResult := MakeErrResultCtx(TOOL_EXEC, ACtx.LogicalRoot, AInput, 'exec failed: external: ' + E.ClassName + ': ' + E.Message)
      else
        AResult := MakeErrResultCtx(TOOL_EXEC, ACtx.LogicalRoot, AInput, 'exec failed: ' + E.Message);
      Exit(False);
    end;
    { 非 Exception 异类（罕见；RTL 外部错亦可能走此臂）：类名具名前缀，
      AV 家系同样收拢为 external 面，不吞错文。 }
    on E: TObject do
    begin
      if (E.ClassName = 'EAccessViolation') or (Pos('EExternal', E.ClassName) = 1) then
        AResult := MakeErrResultCtx(TOOL_EXEC, ACtx.LogicalRoot, AInput, 'exec failed: external: ' + E.ClassName + ': ' + CurrentExceptionMessage)
      else
        AResult := MakeErrResultCtx(TOOL_EXEC, ACtx.LogicalRoot, AInput, 'exec failed: foreign: ' + E.ClassName + ': ' + CurrentExceptionMessage);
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
  { L6 OOM 具名（T3；S0 修正：OutOfMemory 仅信号死亡置位，退出码路径
    无证据恒 False 走下部分支）——超时/取消已在上游判定；永不伪装
    超时/退出码。hook part 见 hooks 触发面。 }
  if Out.OutOfMemory then
  begin
    if Out.StdErr <> '' then ErrOut := Out.StdErr else ErrOut := Out.StdOut;
    AResult := MakeErrResultCtx(TOOL_EXEC, ACtx.LogicalRoot, AInput,
      OOM_ERROR_PREFIX + IntToStr(LMemMb) + 'MB): ' + Trim(ErrOut));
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
