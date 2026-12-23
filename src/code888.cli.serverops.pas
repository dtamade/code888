unit code888.cli.serverops;
{**
 * CLI server 命令单源：lsp/daemon/schema 执行。
 * 阻塞服务经 server.facade 门面；鉴权/UDS 权限 fail-closed；config 生命周期与原分支一致。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  code888.config;

const
  { R827：daemon 错误行前缀（唯一文本环：本单元 9 腿 WriteLn(StdErr,...)
    同词消费 + 门测同词钉住，改词即红）。 }
  kServerDaemonErrPrefix = 'error: server daemon ';

{ 单源错误行文面：kServerDaemonErrPrefix + AMsg（daemon 9 腿生产同调）。 }
function ServerDaemonErrText(const AMsg: string): string;

function CliServerLsp(const ARest: array of string; ACfg: TConfig;
  LspStdio, ToolsWanted: Boolean): Integer;
function CliServerDaemon(const ARest: array of string; ACfg: TConfig;
  ToolsWanted: Boolean; const AProviderName: string = ''): Integer;
function CliServerSchema(const ARest: array of string): Integer;

implementation

uses
  nextpas.core.base,
  nextpas.core.exception,
  nextpas.core.fs,
  nextpas.core.path,
  nextpas.core.process,
  nextpas.core.text.conv,
  code888.session,
  code888.server.discover,
  code888.server.facade,
  code888.provider.assemble,
  code888.server.agent,
  code888.server.lifecycle,
  code888.server.relay.link,
  code888.cli.parse,
  code888.cli.support,
  code888.tools.exec;

function ServerDaemonErrText(const AMsg: string): string;
begin
  Result := kServerDaemonErrPrefix + AMsg;
end;

{ LR-28：同路径重启安全——socket 残留且无活 PID = 上次崩溃/被 kill -9，
  清掉后重建；PID 仍活则明确拒绝，绝不抢别人的监听。 }
function ClearStaleUdsSocket(const APath, AHome: string;
  out AErr: string): Boolean;
var
  PidPath, Raw: string;
  Pid: Int64;
begin
  AErr := '';
  Result := True;
  if (APath = '') or (not Exists(APath)) then
    Exit;
  PidPath := DiscoverDefaultPidPath(AHome);
  if Exists(PidPath) then
  begin
    Raw := Trim(ReadFileText(PidPath));
    if TryStrToInt64(Raw, Pid) and (Pid > 0) and IsProcessAlive(Int32(Pid)) then
    begin
      AErr := 'daemon already running (pid ' + IntToStr(Pid) + '): ' + APath;
      Exit(False);
    end;
    DeleteFile(PidPath);
  end;
  if not DeleteFile(APath) then
  begin
    AErr := 'stale socket cannot be removed: ' + APath;
    Exit(False);
  end;
end;

function CliServerLsp(const ARest: array of string; ACfg: TConfig;
  LspStdio, ToolsWanted: Boolean): Integer;
begin
  if not LspStdio then
  begin
    WriteLn(StdErr, 'error: server lsp requires --stdio (use `server daemon` for TCP)');
    Exit(1);
  end;
  if ToolsWanted then
    WarnTrustedServerProfile(ACfg);
  Result := RunLspStdioServer(ACfg, ToolsWanted);
  ACfg.Free;
  Exit(Result);
end;

function CliServerDaemon(const ARest: array of string; ACfg: TConfig;
  ToolsWanted: Boolean; const AProviderName: string): Integer;
var
  DAddr, DUds, DToken, DErr, DDir: string;
  DPort: UInt16;
  DHasTcp: Boolean;
  DInfo: TFileInfo;
  DHubUrl, DHubTicket, DTenant: string;
  DRelay: TRelayLinkConfig;
  { P0-2 出站移交：传输门随出站同退役（daemon 不再拨号；CLI 拒出站后
    门不可达；R-T5 死赋值注记随门同删，见 plan-p02）。 }
  { L6 §5/§5b：hub.enabled/执行上限启动门暂存（fail-closed 退出码 3，不静默回落）。 }
  DExecMem, DExecCpu: Int64;
  DExecOk: Boolean;
  DQuota: Int64;
  DQuotaOk: Boolean;
  DOom: Int64;
  DOomOk: Boolean;
  DWritable: TStringArray;
  DSignals: Boolean;
begin
  DAddr := '127.0.0.1';
  DPort := 0;
  DUds := '';
  DToken := '';
  if not ParseServerDaemonOptions(ARest, DAddr, DPort, DUds, DHasTcp, DErr) then
  begin
    WriteLn(StdErr, ServerDaemonErrText(DErr));
    Exit(1);
  end;
  { R130：**不带任何参数时，必须落到缺省 UDS 上。**

    实测缺陷：`code888 server daemon`（正是 `daemon status` 提示用户敲的那句话）
    启动后**既不监听 UDS、也不监听 TCP**——因为 DUds 为空走 else 分支，
    而 DPort 缺省 0（系统随机分配，且日志不报端口，客户端无从连接）。
    用户照着提示做，进程挂在那里什么也做不了，再查 status 仍是 unreachable，
    **形成一个照做也没用的循环**。

    修法：两种传输都没显式指定时，缺省走 `<Code888Home>/codeServer888.sock`
    ——与 `daemon status` / TUI 跟随用的**同一个** DiscoverDefaultSockPath 单源。
    显式给了 --addr/--port（含 --port 0）或 --uds 的行为不变。 }
  if (not DHasTcp) and (DUds = '') then
    DUds := DiscoverDefaultSockPath(Code888Home);
  { R3 L2 出站 link：flag > env > 缺席（缺席即只入站，行为与旧版一致）。 }
  if not ParseRelayOutboundOptions(ARest, DHubUrl, DHubTicket, DTenant, DErr) then
  begin
    WriteLn(StdErr, ServerDaemonErrText(DErr));
    Exit(1);
  end;
  DRelay := ResolveRelayOutbound(DHubUrl, DHubTicket, DTenant);
  { P0-2 出站移交：CLI 见 hub 出站请求即 fail-closed exit 3（出站主体归
    codelink；静默忽略是 dishonest，不取；--hub-url/--hub-ticket/--tenant
    任一非空，或 config hub.enabled=true，均拒）。 }
  if RelayOutboundEnabled(DRelay.HubUrl) or (Trim(DHubTicket) <> '') or
    (Trim(DTenant) <> '') then
  begin
    WriteLn(StdErr, 'error: server daemon: outbound relay moved to codelink ' +
      '(daemon is loopback-only; hub dial lives in codelink888)');
    Exit(3);
  end;
  { L6 codeServer888 §5/§5b：hub.enabled/执行上限启动门（config 纯面单源判定；
    越界一律启动拒退出码 3，不静默钳制吞错；缺省：enabled=false、
    exec 0=未配走 Resolve 缺省。
    P0-2 收窄（b)：hub.heartbeat_s/hub.backoff_s 时序校验门随出站同删
    （拨号器已归 codelink，daemon 侧无消费者；键仍归 schema，doctor 展示
    面经 support 单源读值，不受影响）。 }
  if ACfg <> nil then
  begin
    { P0-2 出站移交：config 出站请求即 fail-closed exit 3（`hub.enabled=true`
      即出站请求，不问 hub.url 是否配齐——缺 url 时旧文案与新文案同为
      exit 3，仅文案归一到 codelink；出站主体归 codelink）。 }
    if ACfg.GetBool('hub.enabled', False) then
    begin
      WriteLn(StdErr, 'error: server daemon: outbound relay moved to codelink ' +
        '(daemon is loopback-only; hub dial lives in codelink888)');
      Exit(3);
    end;
    DExecMem := ACfg.GetInt('tools.exec_mem_limit_mb', 0);
    ExecMemMbResolve(DExecMem, DExecOk);
    if not DExecOk then
    begin
      { E-series T-E4：拒因走 tools.exec 单源（含缺省注）。 }
      WriteLn(StdErr, ServerDaemonErrText(
        ExecLimitDeniedReason('mem', DExecMem, True)));
      Exit(3);
    end;
    DExecCpu := ACfg.GetInt('tools.exec_cpu_limit_s', 0);
    ExecCpuSResolve(DExecCpu, DExecOk);
    if not DExecOk then
    begin
      WriteLn(StdErr, ServerDaemonErrText(
        ExecLimitDeniedReason('cpu', DExecCpu, True)));
      Exit(3);
    end;
    { E-series T-E9：CPU 配额启动门（0=关；界外 fail-closed；
      文面走 tools.exec 单源，与 ToolExec 同字面）。 }
    DQuota := ACfg.GetInt('tools.exec_cpu_quota_pct', 0);
    ExecCpuQuotaPctResolve(DQuota, DQuotaOk);
    if not DQuotaOk then
    begin
      WriteLn(StdErr, ServerDaemonErrText(
        ExecLimitDeniedReason('quota', DQuota, True)));
      Exit(3);
    end;
    { F-B：子进程 OOM 分数启动门（0=继承；界外 fail-closed；
      文面走 tools.exec 单源，与 ToolExec 同字面）。 }
    DOom := ACfg.GetInt('tools.exec_oom_score_adj', 0);
    ExecOomScoreAdjResolve(DOom, DOomOk);
    if not DOomOk then
    begin
      WriteLn(StdErr, ServerDaemonErrText(
        ExecLimitDeniedReason('oom', DOom, True)));
      Exit(3);
    end;
    { E-series T-E6：writable 条目上限 64（空=仅逻辑根；超限 fail-closed）。 }
    DWritable := ACfg.GetStrArray('tools.sandbox_writable');
    if not SandboxWritableCountOk(Length(DWritable)) then
    begin
      WriteLn(StdErr, ServerDaemonErrText('tools.sandbox_writable too many ' +
        '(want <=64 entries): ' + IntToStr(Length(DWritable))));
      Exit(3);
    end;
  end;
  { F-H（G9）：启动快照行（上限生效值 + ram/cgroup/rlimit 真值；与 doctor
    第 6 行同源同字面，diag 可查；ACfg=nil 走缺省，门已过故恒 Ok；
    立即 Flush——daemon 常驻不再退出，缓冲输出无此即不可见）。 }
  WriteLn(BuildDaemonLimitsSnapshotLine(ACfg));
  Flush(Output);
  { P0-2 出站移交：出站通告行随出站同退役（daemon 只接回环，不再拨号）。 }
  try
    DToken := ResolveServerToken(Code888Home);
  except
    on E: Exception do
    begin
      WriteLn(StdErr, 'error: server auth: ' + E.Message);
      Exit(1);
    end;
  end;
  if (DUds = '') and LanBindIsNonLoopback(DAddr) then
  begin
    WriteLn(StdErr, ServerDaemonErrText('refusing non-loopback bind ' + DAddr +
      ' (0.2.0 is loopback/UDS only; TLS and remote are 0.3)'));
    Exit(1);
  end;
  { R-A5：--provider <name> 启动期一次注入（空 = 旧 fake 兜底，零行为变化）。
    坏名/缺密钥不在启动期判，由首轮 turn 的 EnsureProvider→
    ResolveNamedProvider fail-closed 点名（与 analyze --provider 同语义）。 }
  { R223：daemon 未显式 --provider 时按 config/env 自动解析（与 analyze
    同一单源）；无凭据仍 fake。解析放在 CLI 入口，不改变嵌入式 server 的
    EnsureProvider 默认（测试/嵌入方零行为变化）。 }
  if AProviderName <> '' then
    SetServerProviderName(AProviderName)
  else
    SetServerProviderName(ConfiguredProviderName);
  if DUds <> '' then
  begin
    DDir := PathDir(DUds);
    if (DDir <> '') and Exists(DDir) and IsDir(DDir) then
    begin
      DInfo := Stat(DDir);
      if (DInfo.Permission and (PermGroupRead or PermGroupWrite or
        PermGroupExec or PermOtherRead or PermOtherWrite or
        PermOtherExec)) <> 0 then
      begin
        WriteLn(StdErr, ServerDaemonErrText('--uds directory must be ' +
          '0700 (chmod 0700 ' + DDir + ')'));
        Exit(1);
      end;
    end;
    if ToolsWanted then
      WarnTrustedServerProfile(ACfg);
    if GetCurrentDir = '/' then
    begin
      WriteLn(StdErr, ServerDaemonErrText('refusing to serve from /; run from a workspace'));
      Exit(1);
    end;
    SetServerIdentityPolicy([GetCurrentDir, PathDir(Code888Home)], 'workspace', False, False);
    if not ClearStaleUdsSocket(DUds, Code888Home, DErr) then
    begin
      WriteLn(StdErr, ServerDaemonErrText(DErr));
      Exit(1);
    end;
    DSignals := DaemonSignalsInstall;
    if not DSignals then
      WriteLn(StdErr, 'warning: daemon signal handlers unavailable; ' +
        'SIGTERM uses the platform default disposition');
    try
      RunAgentDaemonUds(Code888Home, DUds, DToken, ACfg, ToolsWanted,
        DTenant);
    finally
      DaemonSignalsRestore;
    end;
  end
  else
  begin
    if ToolsWanted then
      WarnTrustedServerProfile(ACfg);
    if GetCurrentDir = '/' then
    begin
      WriteLn(StdErr, ServerDaemonErrText('refusing to serve from /; run from a workspace'));
      Exit(1);
    end;
    SetServerIdentityPolicy([GetCurrentDir, PathDir(Code888Home)], 'workspace', False, False);
    DSignals := DaemonSignalsInstall;
    if not DSignals then
      WriteLn(StdErr, 'warning: daemon signal handlers unavailable; ' +
        'SIGTERM uses the platform default disposition');
    try
      RunAgentDaemon(Code888Home, DAddr, DPort, DToken, ACfg, ToolsWanted,
        DTenant);
    finally
      DaemonSignalsRestore;
    end;
  end;
  ACfg.Free;
  Exit(0);
end;

function CliServerSchema(const ARest: array of string): Integer;
var
  SchemaOut, SchemaText: string;
  I: Integer;
begin
  SchemaOut := '';
  I := 0;
  while I < Length(ARest) do
  begin
    if ARest[I] = '--out' then
    begin
      if RejectIfDuplicate(SchemaOut <> '', 'server schema duplicate --out') then
        Exit(1);
      if I + 1 >= Length(ARest) then
      begin
        WriteLn(StdErr, 'error: server schema --out requires a path');
        Exit(1);
      end;
      Inc(I);
      if ARest[I] = '' then
      begin
        WriteLn(StdErr, 'error: server schema --out requires a non-empty path');
        Exit(1);
      end;
      SchemaOut := ARest[I];
    end
    else
    begin
      WriteLn(StdErr, 'error: server schema unknown option: ' + ARest[I]);
      Exit(1);
    end;
    Inc(I);
  end;
  SchemaText := BuildServerSchema;
  if SchemaOut <> '' then
  begin
    try
      WriteFileText(SchemaOut, SchemaText);
    except
      on E: Exception do
      begin
        WriteLn(StdErr, 'error: server schema: ', E.Message);
        Exit(2);
      end;
    end;
    WriteLn('wrote ' + SchemaOut);
  end
  else
    WriteLn(SchemaText);
  Exit(0);
end;

end.
