unit code888.server.facade;

{**
 * Server — 统一门面：cli 唯一 server 入口。
 * 收口前 cli 直引七子单元；收口后子单元互引仅门面内。
 * 薄转发：const 透传 + 结果搬移，无额外串拷贝。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  code888.config;

{ stdio 必达路径；AToolsEnabled = --tools 开工具面 }
function RunLspStdioServer(const ACfg: TConfig = nil;
  const AToolsEnabled: Boolean = False): Integer;
{ TCP daemon；APort=0 系统分配；daemon 只入站（R3 L2 relay link 出站归 codelink）；
  ATenant = 段统计租户注入（CLI 经 exit-3 门恒 ''），不做准入 }
procedure RunAgentDaemon(const AHome, AAddr: string; const APort: UInt16;
  const AAuthToken: string = ''; const ACfg: TConfig = nil;
  const AToolsEnabled: Boolean = False; const ATenant: string = '');
{ UDS 控制面（ATenant 与 TCP 同义） }
procedure RunAgentDaemonUds(const AHome, AUdsPath: string;
  const AAuthToken: string = ''; const ACfg: TConfig = nil;
  const AToolsEnabled: Boolean = False; const ATenant: string = '');
{ R-A5：daemon --provider <name> 名字注入（转发 server.daemon 单源）。 }
procedure SetServerProviderName(const AName: string);
{ env → server.auth 0600 → 首启生成 }
function ResolveServerToken(const AHome: string): string;
{ 静态 JSON-RPC 面 schema }
function BuildServerSchema: string;

implementation

uses
  nextpas.core.base,
  nextpas.core.platform.console,
  code888.session,
  code888.server.transport,
  code888.server.agent,
  code888.server.gate,
  code888.server.daemon,
  code888.server.auth,
  code888.server.schema;

{ 产品传输：fd 0 / fd 1 }
function FacadeStdinRead(var ABuf; const ACount: SizeUInt): SizeUInt;
begin
  Result := SizeUInt(platform_console_read(0, @ABuf, Integer(ACount)));
  if Result = SizeUInt(Int32(-1)) then
    Result := 0;
end;

function FacadeStdoutWrite(const ABuf; const ACount: SizeUInt): SizeUInt;
begin
  Result := SizeUInt(platform_console_write(1, @ABuf, Integer(ACount)));
  if Result = SizeUInt(Int32(-1)) then
    Result := 0;
end;

function RunLspStdioServer(const ACfg: TConfig;
  const AToolsEnabled: Boolean): Integer;
var
  Server: TAgentServer;
  Gates: TSessionGateTable;
begin
  { 单服务器进程级门闩表；建 Server 失败亦释放 Gates }
  Gates := TSessionGateTable.Create;
  try
    Server := TAgentServer.Create(Code888Home, @FacadeStdoutWrite,
      Gates, nil, '', ACfg);
    try
      if AToolsEnabled then
        Server.SetToolsEnabled(True);
      RunJsonRpcLoop(MakeJsonRpcIo(@FacadeStdinRead, @FacadeStdoutWrite),
        @AgentHandlerProc, Server);
    finally
      Server.Free;
    end;
  finally
    Gates.Free;
  end;
  Result := 0;
end;

procedure RunAgentDaemon(const AHome, AAddr: string; const APort: UInt16;
  const AAuthToken: string; const ACfg: TConfig;
  const AToolsEnabled: Boolean; const ATenant: string);
begin
  code888.server.daemon.RunAgentDaemon(AHome, AAddr, APort, AAuthToken,
    ACfg, AToolsEnabled, ATenant);
end;

procedure RunAgentDaemonUds(const AHome, AUdsPath: string;
  const AAuthToken: string; const ACfg: TConfig;
  const AToolsEnabled: Boolean; const ATenant: string);
begin
  code888.server.daemon.RunAgentDaemonUds(AHome, AUdsPath, AAuthToken,
    ACfg, AToolsEnabled, ATenant);
end;

procedure SetServerProviderName(const AName: string);
begin
  code888.server.daemon.SetDaemonProviderName(AName);
end;

function ResolveServerToken(const AHome: string): string;
begin
  Result := code888.server.auth.ResolveServerToken(AHome);
end;

function BuildServerSchema: string;
begin
  Result := code888.server.schema.BuildServerSchema;
end;

end.
