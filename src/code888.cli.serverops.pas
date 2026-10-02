unit code888.cli.serverops;
{**
 * CLI server 命令单源：lsp/daemon/schema 执行。
 * 阻塞服务经 server.facade 门面；鉴权/UDS 权限 fail-closed；config 生命周期与原分支一致。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  code888.config;

function CliServerLsp(const ARest: array of string; ACfg: TConfig;
  LspStdio, ToolsWanted: Boolean): Integer;
function CliServerDaemon(const ARest: array of string; ACfg: TConfig;
  ToolsWanted: Boolean): Integer;
function CliServerSchema(const ARest: array of string): Integer;

implementation

uses
  nextpas.core.base,
  nextpas.core.exception,
  nextpas.core.fs,
  nextpas.core.path,
  nextpas.core.text.conv,
  code888.session,
  code888.server.facade,
  code888.server.relay.link,
  code888.cli.parse,
  code888.cli.support;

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
  ToolsWanted: Boolean): Integer;
var
  DAddr, DUds, DToken, DErr, DDir: string;
  DPort: UInt16;
  DInfo: TFileInfo;
  DHubUrl, DHubTicket, DTenant: string;
  DRelay: TRelayLinkConfig;
  DTransport, DTransportErr: string;
begin
  DAddr := '127.0.0.1';
  DPort := 0;
  DUds := '';
  DToken := '';
  if not ParseServerDaemonOptions(ARest, DAddr, DPort, DUds, DErr) then
  begin
    WriteLn(StdErr, 'error: server daemon ', DErr);
    Exit(1);
  end;
  { R3 L2 出站 link：flag > env > 缺席（缺席即只入站，行为与旧版一致）。 }
  if not ParseRelayOutboundOptions(ARest, DHubUrl, DHubTicket, DTenant, DErr) then
  begin
    WriteLn(StdErr, 'error: server daemon ', DErr);
    Exit(1);
  end;
  DRelay := ResolveRelayOutbound(DHubUrl, DHubTicket, DTenant);
  { L5 传输档启动门（config hub.transport 口径；quic 无门面即启动拒
    退出码 3，不静默回落；core QUIC 门面未到前 AQuicAvailable 恒 False）。 }
  DTransport := 'auto';
  if ACfg <> nil then
    DTransport := ACfg.GetStr('hub.transport', 'auto');
  if not RelayTransportGate(DTransport, False, DTransportErr) then
  begin
    WriteLn(StdErr, 'error: server daemon ', DTransportErr);
    Exit(3);
  end;
  if RelayOutboundEnabled(DRelay.HubUrl) then
    WriteLn(StdErr, 'code888 daemon: relay outbound link ' + DRelay.HubUrl +
      ' tenant=' + DRelay.Tenant);
  try
    DToken := ResolveServerToken(Code888Home);
  except
    on E: Exception do
    begin
      WriteLn(StdErr, 'error: server auth: ' + E.Message);
      Exit(1);
    end;
  end;
  if (DUds = '') and (not IsLoopbackAddress(DAddr)) then
  begin
    if Trim(DToken) = '' then
    begin
      WriteLn(StdErr, 'error: server daemon refusing non-loopback without token');
      Exit(1);
    end;
    WriteLn(StdErr, 'code888 daemon: listening non-loopback ' + DAddr +
      ': auth token in ' + PathJoinN([Code888Home, 'server.auth']));
  end;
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
        WriteLn(StdErr, 'error: server daemon --uds directory must be ' +
          '0700 (chmod 0700 ' + DDir + ')');
        Exit(1);
      end;
    end;
    if ToolsWanted then
      WarnTrustedServerProfile(ACfg);
    RunAgentDaemonUds(Code888Home, DUds, DToken, ACfg, ToolsWanted,
      DHubUrl, DHubTicket, DTenant);
  end
  else
  begin
    if ToolsWanted then
      WarnTrustedServerProfile(ACfg);
    RunAgentDaemon(Code888Home, DAddr, DPort, DToken, ACfg, ToolsWanted,
      DHubUrl, DHubTicket, DTenant);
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
