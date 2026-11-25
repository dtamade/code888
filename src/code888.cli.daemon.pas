unit code888.cli.daemon;

{**
 * cli.daemon — `code888 daemon status` 的**接线层**（IO 只在本单元）。
 *
 * 分工（模块化）：纯渲染在 `code888.daemon.status`（零 IO、可单测），本单元
 * 只做「发现目标 → 拨号 → 填 probe → 渲染 → 退出码」。
 *
 * 两式同语义（沿用 session list/state 既有范式）：
 *  - 默认：`DiscoverDefaultSockPath(home)` + `UdsControlStatus`（UDS 本机）；
 *  - `--addr/--port`：`TcpControlStatus`（LAN 远端；两旗须成对，同
 *    ParseTcpEndpointOptions strict 族）。
 * 退出码：0 可达且拿到 status；2 不可达/远端错误；1 用法错误。
 *
 * 诚实边界：这是**引擎侧可观测面**，不证明真机推送送达；MC5 的 APNs/FCM
 * 送达仍须设备证据。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  code888.cli.base;

{ `daemon status`（ARest 只收 --addr/--port；无位置参数）。 }
function CliDaemonStatus(const ARest: array of string;
  const Fmt: string): Integer;

implementation

uses
  nextpas.core.base,
  nextpas.core.text.conv,
  nextpas.core.time,
  code888.session,
  code888.cli.parse,
  code888.cli.support,
  code888.cli.daemonstatus,
  code888.server.discover,
  code888.server.udsrpc,
  code888.server.tcprpc,
  code888.version;

function RenderProbe(const AProbe: TDaemonStatusProbe; const AFmt: string): Integer;
var
  LLines: TStringArray;
  I: Integer;
begin
  if AFmt = 'json' then
    WriteLn(DaemonStatusJson(AProbe))
  else
  begin
    WriteLn(DaemonStatusLine(AProbe));
    LLines := DaemonStatusDetailLines(AProbe);
    for I := 0 to High(LLines) do
      WriteLn(LLines[I]);
  end;
  if AProbe.State = kDaemonStatusReachable then
    Result := 0
  else
    Result := 2;
end;

function CliDaemonStatus(const ARest: array of string;
  const Fmt: string): Integer;
var
  Home, Sock, Tok, Err, Addr, Uds: string;
  Port: UInt16;
  HasTcp: Boolean;
  Res: TUdsRpcResult;
  Probe: TDaemonStatusProbe;
  T0: QWord;
begin
  if (Fmt <> 'plain') and (Fmt <> 'json') then
  begin
    WriteLn(StdErr, 'error: daemon status only supports --format plain|json');
    Exit(1);
  end;
  { 复用 tui 同族的端点解析（`--uds` 与 `--addr/--port` 互斥 fail-closed），
    不造第二套旗标语义。 }
  if not ParseTuiOptions(ARest, Uds, Addr, Port, HasTcp, Err) then
  begin
    WriteLn(StdErr, 'error: daemon status: ', Err);
    Exit(1);
  end;
  Home := Code888Home;
  Tok := UdsLocalToken(Home);
  Probe := Default(TDaemonStatusProbe);
  Probe.ElapsedMs := -1;
  T0 := GetTickCount64;
  if HasTcp then
  begin
    Probe.Target := Addr + ':' + IntToStr(Port);
    Res := TcpControlStatus(Addr, Port, Tok);
  end
  else
  begin
    if Uds <> '' then
      Sock := Uds
    else
      Sock := DiscoverDefaultSockPath(Home);
    if Sock = '' then
    begin
      Probe.Target := '(no socket)';
      Probe.State := kDaemonStatusUnreachable;
      Probe.Failure := 'no daemon socket (is the daemon running?)';
      Probe.ElapsedMs := Int64(GetTickCount64 - T0);
      Exit(RenderProbe(Probe, Fmt));
    end;
    Probe.Target := Sock;
    Res := UdsControlStatus(Sock, Tok);
  end;
  Probe.ElapsedMs := Int64(GetTickCount64 - T0);
  if not Res.Reached then
  begin
    Probe.State := kDaemonStatusUnreachable;
    Probe.Failure := 'daemon not reachable at ' + Probe.Target;
    Exit(RenderProbe(Probe, Fmt));
  end;
  if not Res.Ok then
  begin
    Probe.State := kDaemonStatusError;
    Probe.Failure := Res.ErrorMessage;
    Probe.ErrorCode := Res.ErrorCode;
    Exit(RenderProbe(Probe, Fmt));
  end;
  Probe.State := kDaemonStatusReachable;
  Probe.ResultJson := Res.ResultJson;
  Result := RenderProbe(Probe, Fmt);
end;

end.
