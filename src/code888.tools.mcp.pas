unit code888.tools.mcp;

{**
 * tools/mcp — MCP 最小客户端（K6.1，tools 单模块；不做 marketplace）。
 *
 * 最小面：server 定义 + 存活态 + 提示词注册表 + elicitation（服务器向宿主
 * 索取输入）+ 内存 bearer 头。传输执行（Streamable HTTP / stdio 拉起）为后继：
 * `core.http` 门面 TC-DEP 仅 provider + `tools.fetch` 可用（见 check-modules.sh
 * core_denied），本单元直连即染红门禁；经 fetch 复用会混入工具裁决层。
 * 故本刀只做定义/状态/装配面，wire 执行明确后继，不虚构可用。
 *
 * 装配：server.commands 经 McpListPrompts 取默认库（空库输出逐字节一致，
 * 无配置零回归）；三源优先级 builtin > skill > mcp 不变。
 * 通用约束：默认 fail-closed（无 handler 的 elicitation 即取消）；
 * token 只驻内存，从不落盘/进日志（沿 env-secrets 草案）。
 *
 * 对照 opencode（借三源合并义 + registry taxonomy 思想最小子集）。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base;

type
  TMcpServerState = (mssUnknown, mssAlive, mssDead);

  { MCP 服务器定义（内存态；Name 唯一键） }
  TMcpServerDef = record
    Name: string;            { 服务器名（命令名前缀域） }
    Command: string;         { stdio 拉起命令（后继执行用，现仅登记） }
    Url: string;             { Streamable HTTP 端点（后继执行用，现仅登记） }
    State: TMcpServerState;
  end;
  TMcpServerDefArray = array of TMcpServerDef;

  { 提示词条目（单源形状；server.commands 薄映射为其 TMcpPrompt） }
  TMcpPromptEntry = record
    Name: string;
    Description: string;
  end;
  TMcpPromptEntryArray = array of TMcpPromptEntry;

  { 服务器侧 elicitation 请求（宿主答复 Value；无 handler 即取消） }
  TMcpElicitRequest = record
    Server: string;
    Key: string;
    Prompt: string;
  end;
  TMcpElicitResult = record
    Value: string;
    Cancelled: Boolean;
  end;
  TMcpElicitHandler = function(const AReq: TMcpElicitRequest): TMcpElicitResult;

  { 内存 bearer 头（oauth 最小：token 只驻内存；空 token 即空头，不伪造） }
  TMcpAuth = record
    Scheme: string;          { 'bearer'（空=无认证） }
    Token: string;
  end;

{ 定义注册（同名覆写；空名拒绝；返回是否接纳） }
function McpRegisterServer(const ADef: TMcpServerDef): Boolean;
{ 存活标记（未知名 False；其余 True） }
function McpMarkServer(const AName: string; AState: TMcpServerState): Boolean;
{ 存活查询（未知名 mssUnknown） }
function McpServerState(const AName: string): TMcpServerState;
{ 定义快照（注册序） }
function McpListServers: TMcpServerDefArray;
{ 提示词入库（归属服务器；空名拒绝） }
function McpRegisterPrompt(const AServer, AName, ADescription: string): Boolean;
{ 装配面：默认库全量提示词（server.commands 薄映射接线；空库=nil） }
function McpListPrompts: TMcpPromptEntryArray;
{ 库清空（测试隔离 + 关机；返回清掉的服务器数） }
function McpClear: Integer;

{ elicitation handler 安装（nil=卸载回 fail-closed） }
procedure McpSetElicitHandler(AHandler: TMcpElicitHandler);
{ 索取输入（无 handler/空 key 即取消，不抛） }
function McpElicit(const AServer, AKey, APrompt: string): TMcpElicitResult;

{ 内存 bearer 头构造（Scheme 非 bearer 或空 token 即 ''） }
function McpAuthHeader(const AAuth: TMcpAuth): string;

implementation

var
  GServers: TMcpServerDefArray = nil;
  GPrompts: TMcpPromptEntryArray = nil;
  GPromptOwners: TStringArray = nil;
  GElicit: TMcpElicitHandler = nil;

function McpRegisterServer(const ADef: TMcpServerDef): Boolean;
var
  I: Integer;
begin
  if ADef.Name = '' then
    Exit(False);
  for I := 0 to High(GServers) do
    if GServers[I].Name = ADef.Name then
    begin
      GServers[I] := ADef;
      Exit(True);
    end;
  SetLength(GServers, Length(GServers) + 1);
  GServers[High(GServers)] := ADef;
  Result := True;
end;

function McpMarkServer(const AName: string; AState: TMcpServerState): Boolean;
var
  I: Integer;
begin
  for I := 0 to High(GServers) do
    if GServers[I].Name = AName then
    begin
      GServers[I].State := AState;
      Exit(True);
    end;
  Result := False;
end;

function McpServerState(const AName: string): TMcpServerState;
var
  I: Integer;
begin
  for I := 0 to High(GServers) do
    if GServers[I].Name = AName then
      Exit(GServers[I].State);
  Result := mssUnknown;
end;

function McpListServers: TMcpServerDefArray;
begin
  Result := Copy(GServers, 0, Length(GServers));
end;

function McpRegisterPrompt(const AServer, AName, ADescription: string): Boolean;
var
  I: Integer;
begin
  if (AServer = '') or (AName = '') then
    Exit(False);
  for I := 0 to High(GPrompts) do
    if (GPromptOwners[I] = AServer) and (GPrompts[I].Name = AName) then
    begin
      GPrompts[I].Description := ADescription;
      Exit(True);
    end;
  SetLength(GPrompts, Length(GPrompts) + 1);
  SetLength(GPromptOwners, Length(GPromptOwners) + 1);
  GPrompts[High(GPrompts)].Name := AName;
  GPrompts[High(GPrompts)].Description := ADescription;
  GPromptOwners[High(GPromptOwners)] := AServer;
  Result := True;
end;

function McpListPrompts: TMcpPromptEntryArray;
begin
  Result := Copy(GPrompts, 0, Length(GPrompts));
end;

function McpClear: Integer;
begin
  Result := Length(GServers);
  SetLength(GServers, 0);
  SetLength(GPrompts, 0);
  SetLength(GPromptOwners, 0);
end;

procedure McpSetElicitHandler(AHandler: TMcpElicitHandler);
begin
  GElicit := AHandler;
end;

function McpElicit(const AServer, AKey, APrompt: string): TMcpElicitResult;
var
  LReq: TMcpElicitRequest;
begin
  Result.Value := '';
  Result.Cancelled := True;
  if (AKey = '') or not Assigned(GElicit) then
    Exit;
  LReq.Server := AServer;
  LReq.Key := AKey;
  LReq.Prompt := APrompt;
  Result := GElicit(LReq);
end;

function McpAuthHeader(const AAuth: TMcpAuth): string;
begin
  if (AAuth.Scheme = '') or (AAuth.Token = '') then
    Exit('');
  if LowerCase(AAuth.Scheme) <> 'bearer' then
    Exit('');
  Result := 'Bearer ' + AAuth.Token;
end;

end.
