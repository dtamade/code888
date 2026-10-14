unit code888.tools.mcp;

{**
 * tools/mcp — MCP 最小客户端（K6.1，tools 单模块；不做 marketplace）。
 *
 * 最小面：server 定义 + 存活态 + 提示词注册表 + elicitation（服务器向宿主
 * 索取输入）+ 内存 bearer 头。传输执行（Streamable HTTP / stdio 拉起）为后继：
 * `core.http` 门面 TC-DEP 仅 provider + `tools.fetch` 可用（见 check-modules.sh
 * core_denied），本单元直连即染红门禁；经 fetch 复用会混入工具裁决层。
 * 故本刀只做定义/状态/装配面，wire 执行明确后继，不虚构可用。
 * X8 指针（2026-10-14，docs-only）：Streamable 规格见 `docs/tools/CONTRACT.md`
 * §10.6 尾 X8-T6 节；`Mcp-Session-Id` 独立于 agent sessionId（X8-G31）。
 * TC-DEP：本单元直连 `core.http` 即红（`fetch` 白名单不扩）；成帧/组包复用
 * `server.rpc`，不写第三套。
 *
 * 装配：server.commands 经 McpListPrompts 取默认库（空库输出逐字节一致，
 * 无配置零回归）；三源优先级 builtin > skill > mcp 不变。
 * 通用约束：默认 fail-closed（无 handler 的 elicitation 即取消）；
 * token 只驻内存，从不落盘/进日志（沿 env-secrets 草案）。
 *
 * 对照 opencode（借三源合并义 + registry taxonomy 思想最小子集）。
 * K3 生产级（对照 grok-build xai-grok-mcp：init 状态机 + handshake 集合 +
 * generation 认领 + 不可达退避 + server__tool 限定名 + OAuth 状态机 +
 * 配置 diff + icon 配额 + disabled 持久化）：全部纯函数/内存态，无传输、
 * 无时钟依赖（退避时刻由调用方经 ANowMs 注入，测试用 fake clock，生产传
 * UnixNowMs；OAuth 授权 URL/令牌 HTTP 为传输后继，不在本单元虚构）。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  code888.version;

type
  TMcpServerState = (mssUnknown, mssAlive, mssDead);

  { K3：init 状态机（NotStarted → Starting → Finished → Complete；非法迁移拒绝）。
    handshake 集合驱动就绪（空集不 Complete）；generation 每次 Begin 加一，
    认领代际，避免配置热更时的惊群重启误判。 }
  TMcpInitState = (misNotStarted, misStarting, misFinished, misComplete);

  { MCP 服务器定义（内存态；Name 唯一键） }
  TMcpServerDef = record
    Name: string;            { 服务器名（命令名前缀域） }
    Command: string;         { stdio 拉起命令（后继执行用，现仅登记） }
    Url: string;             { Streamable HTTP 端点（后继执行用，现仅登记；
      与 protocol TToolCapabilities.Streamable 工具进度流同词不同义，见 X8-G30） }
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
{ ── X8-T9 失败表（纯分类，无传输；codex recovery 同形） ────────────────
  404 会话过期仅恢复一次 / 401·403 透传不重试转工具错 /
  瞬态（408·429·5xx）HTTP 与 JSON-RPC 分层重试；OAuth 保持纯函数
  （授权 URL/令牌 HTTP 列后继，不在本单元虚构；X8-T9 冻结：401 不恢复透传
  转工具错，OAuth 状态机只做内存迁移，wire 落地前不虚构可用）。 }
type
  TMcpHttpFailure = (mhfOk, mhfSessionExpiredOnce, mhfAuthPassthrough,
    mhfTransientRetry, mhfFatal);
function McpClassifyHttpFailure(AStatus: Integer): TMcpHttpFailure;

{ ── K3 生产级 ─────────────────────────────────────────────────────── }
{ init 状态机（未知服务器一律 False；非法迁移 False，不抛） }
function McpInitBegin(const AName: string): Boolean;
function McpInitAddHandshake(const AName, AEndpoint: string): Boolean;
function McpInitFinish(const AName: string): Boolean;
function McpInitComplete(const AName: string): Boolean;
function McpInitState(const AName: string): TMcpInitState;
function McpInitGeneration(const AName: string): Integer;
function McpHandshakeCount(const AName: string): Integer;
function McpIsReady(const AName: string): Boolean;
{ 工具限定名 server__tool（任一空即 ''；服务器名含 '__' 即 ''，分隔符歧义
  不可编码；工具名含 '__' 即 ''）；逆解析要求恰一个 '__' 且两段非空，
  否则 False（malformed），不抛 }
function McpToolName(const AServer, ATool: string): string;
function McpSplitToolName(const AQualified: string; out AServer,
  ATool: string): Boolean;
{ 不可达退避（时刻 ANowMs 由调用方注入，毫秒；未知服务器记入照常返回 True，
  查询恒 False）：cooldown 内 CoolingDown=True；超 lease 视为过期（False +
  惰性清理）。阈值走 version CODE888_MCP_COOLDOWN_MS/LEASE_MS 单源。 }
function McpNoteUnreachable(const AName: string; ANowMs: Int64): Boolean;
function McpCoolingDown(const AName: string; ANowMs: Int64): Boolean;
{ ── K3 生产级：OAuth 状态机（纯迁移，无传输） ───────────────────────────
  完整流：Idle --Begin--> AuthPending --AuthCode--> TokenPending
  --Granted--> Ready；TokenDenied --> Failed；Ready/Failed --Refresh-->
  AuthPending；任何态 --Reset--> Idle。传输（授权 URL/令牌 HTTP）为后继，
  本单元只推进状态，不触网。McpOAuthCan/Step 为纯函数（无全局）；
  McpOAuth* 薄寄存（已知服务器才推进，未知一律 False，不抛）。 }
type
  TMcpOAuthState = (mosIdle, mosAuthPending, mosTokenPending, mosReady,
    mosFailed);
  TMcpOAuthEvent = (moeBegin, moeAuthCodeReceived, moeTokenGranted,
    moeTokenDenied, moeRefresh, moeReset);
function McpOAuthCan(AState: TMcpOAuthState; AEvent: TMcpOAuthEvent): Boolean;
function McpOAuthStep(AState: TMcpOAuthState;
  AEvent: TMcpOAuthEvent): TMcpOAuthState;
function McpOAuthState(const AName: string): TMcpOAuthState;
function McpOAuthBegin(const AName: string): Boolean;
function McpOAuthGotCode(const AName: string): Boolean;
function McpOAuthTokenOk(const AName: string): Boolean;
function McpOAuthTokenFail(const AName: string): Boolean;
function McpOAuthRefresh(const AName: string): Boolean;
function McpOAuthReset(const AName: string): Boolean;
{ ── K3 生产级：配置 diff（纯函数，无重启） ──────────────────────────────
  快照为 JSON 数组串，形如
  [{"name":"s","command":"cmd","url":"http://…"}]（command/url 缺省即 ''）。
  同名比较 command/url：新有旧无=Added；旧有新无=Removed；同名但
  command/url 任一不同=Changed。快照非法（非数组/条目无名/重名）即
  False，不抛；handshake 集合驱动的 is_initialized 保活由调用方按名认领。 }
type
  TMcpConfigDiff = record
    Added: TStringArray;
    Removed: TStringArray;
    Changed: TStringArray;
  end;
function McpDiffConfigs(const AOldJson, ANewJson: string;
  out ADiff: TMcpConfigDiff): Boolean;
{ ── K3 生产级：图标摄取配额（纯函数） ──────────────────────────────────
  8 图/每图 64KB/总量 512KB（阈值走 version 单源）。ASizes 为各图字节数；
  空集即 True。任一超限即 False + 具名 AReason，不抛。 }
function McpCheckIconQuota(const ASizes: array of Int64;
  out AReason: string): Boolean;
{ ── K3 生产级：disabled_tools 持久化 ───────────────────────────────────
  内存登记（qualified server__tool 名；McpClear 同清）+ JSON 编解码往返。
  Encode/Decode 为纯函数（JSON 数组串，经 core.json；非法即 Decode False，
  不抛）；Import 以 Decode 成功才整体替换（失败保持原登记）。 }
function McpDisableTool(const AServer, ATool: string): Boolean;
function McpEnableTool(const AServer, ATool: string): Boolean;
function McpIsDisabled(const AServer, ATool: string): Boolean;
function McpListDisabled: TStringArray;
function McpEncodeDisabled(const ADisabled: array of string): string;
function McpDecodeDisabled(const AJson: string;
  out ADisabled: TStringArray): Boolean;
function McpExportDisabled: string;
function McpImportDisabled(const AJson: string): Boolean;

implementation

uses
  nextpas.core.json,
  nextpas.core.json.value,
  nextpas.core.json.builder,
  nextpas.core.text.conv;

var
  GServers: TMcpServerDefArray = nil;
  GPrompts: TMcpPromptEntryArray = nil;
  GPromptOwners: TStringArray = nil;
  GElicit: TMcpElicitHandler = nil;
  { K3：init 代际 + handshake 集合 + 退避时刻 + OAuth 态 + disabled 登记
    （与 GServers 同名键域，McpClear 同清） }
  GInitStates: array of TMcpInitState = nil;
  GInitOwners: TStringArray = nil;
  GGenerations: array of Integer = nil;
  GHandshakeOwners: TStringArray = nil;
  GHandshakeEps: TStringArray = nil;
  GBackoffOwners: TStringArray = nil;
  GBackoffAt: array of Int64 = nil;
  GAuthOwners: TStringArray = nil;
  GAuthStates: array of TMcpOAuthState = nil;
  GDisabled: TStringArray = nil;

function FindInit(const AName: string): Integer;
var
  I: Integer;
begin
  for I := 0 to High(GInitOwners) do
    if GInitOwners[I] = AName then
      Exit(I);
  Result := -1;
end;

function EnsureInit(const AName: string): Integer;
begin
  Result := FindInit(AName);
  if Result >= 0 then
    Exit;
  SetLength(GInitOwners, Length(GInitOwners) + 1);
  SetLength(GInitStates, Length(GInitStates) + 1);
  SetLength(GGenerations, Length(GGenerations) + 1);
  Result := High(GInitOwners);
  GInitOwners[Result] := AName;
  GInitStates[Result] := misNotStarted;
  GGenerations[Result] := 0;
end;

function FindBackoff(const AName: string): Integer;
var
  I: Integer;
begin
  for I := 0 to High(GBackoffOwners) do
    if GBackoffOwners[I] = AName then
      Exit(I);
  Result := -1;
end;

{ 注册即已知（与存活态无关：init 握手正是把服务器变 alive 的过程，
  故状态机只认注册，不认 mssUnknown；McpServerState 仍照旧返回存活态） }
function IsKnownServer(const AName: string): Boolean;
var
  I: Integer;
begin
  for I := 0 to High(GServers) do
    if GServers[I].Name = AName then
      Exit(True);
  Result := False;
end;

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
  SetLength(GInitOwners, 0);
  SetLength(GInitStates, 0);
  SetLength(GGenerations, 0);
  SetLength(GHandshakeOwners, 0);
  SetLength(GHandshakeEps, 0);
  SetLength(GBackoffOwners, 0);
  SetLength(GBackoffAt, 0);
  SetLength(GAuthOwners, 0);
  SetLength(GAuthStates, 0);
  SetLength(GDisabled, 0);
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

function McpClassifyHttpFailure(AStatus: Integer): TMcpHttpFailure;
begin
  case AStatus of
    200..399:
      Result := mhfOk;
    404:
      Result := mhfSessionExpiredOnce;
    401, 403:
      Result := mhfAuthPassthrough;
    408, 425, 429, 500..599:
      Result := mhfTransientRetry;
  else
    Result := mhfFatal;
  end;
end;

{ ── K3 生产级实现 ─────────────────────────────────────────────────── }

function McpInitBegin(const AName: string): Boolean;
var
  Idx: Integer;
begin
  if not IsKnownServer(AName) then
    Exit(False);
  Idx := EnsureInit(AName);
  if not (GInitStates[Idx] in [misNotStarted, misFinished]) then
    Exit(False);
  GInitStates[Idx] := misStarting;
  Inc(GGenerations[Idx]);
  Result := True;
end;

function McpInitAddHandshake(const AName, AEndpoint: string): Boolean;
var
  Idx, I: Integer;
begin
  if (not IsKnownServer(AName)) or (AEndpoint = '') then
    Exit(False);
  Idx := EnsureInit(AName);
  if not (GInitStates[Idx] in [misStarting, misFinished]) then
    Exit(False);
  for I := 0 to High(GHandshakeOwners) do
    if (GHandshakeOwners[I] = AName) and (GHandshakeEps[I] = AEndpoint) then
      Exit(True);
  SetLength(GHandshakeOwners, Length(GHandshakeOwners) + 1);
  SetLength(GHandshakeEps, Length(GHandshakeEps) + 1);
  GHandshakeOwners[High(GHandshakeOwners)] := AName;
  GHandshakeEps[High(GHandshakeEps)] := AEndpoint;
  Result := True;
end;

function McpInitFinish(const AName: string): Boolean;
var
  Idx: Integer;
begin
  if not IsKnownServer(AName) then
    Exit(False);
  Idx := EnsureInit(AName);
  if GInitStates[Idx] <> misStarting then
    Exit(False);
  GInitStates[Idx] := misFinished;
  Result := True;
end;

function McpInitComplete(const AName: string): Boolean;
var
  Idx: Integer;
begin
  if not IsKnownServer(AName) then
    Exit(False);
  Idx := EnsureInit(AName);
  if GInitStates[Idx] <> misFinished then
    Exit(False);
  if McpHandshakeCount(AName) = 0 then
    Exit(False);
  GInitStates[Idx] := misComplete;
  Result := True;
end;

function McpInitState(const AName: string): TMcpInitState;
var
  Idx: Integer;
begin
  Idx := FindInit(AName);
  if Idx < 0 then
    Exit(misNotStarted);
  Result := GInitStates[Idx];
end;

function McpInitGeneration(const AName: string): Integer;
var
  Idx: Integer;
begin
  Idx := FindInit(AName);
  if Idx < 0 then
    Exit(0);
  Result := GGenerations[Idx];
end;

function McpHandshakeCount(const AName: string): Integer;
var
  I: Integer;
begin
  Result := 0;
  for I := 0 to High(GHandshakeOwners) do
    if GHandshakeOwners[I] = AName then
      Inc(Result);
end;

function McpIsReady(const AName: string): Boolean;
begin
  Result := McpInitState(AName) = misComplete;
end;

function HasDoubleUnderscore(const S: string): Boolean;
var
  I: Integer;
begin
  for I := 1 to Length(S) - 1 do
    if (S[I] = '_') and (S[I + 1] = '_') then
      Exit(True);
  Result := False;
end;

function McpToolName(const AServer, ATool: string): string;
begin
  if (AServer = '') or (ATool = '') then
    Exit('');
  if HasDoubleUnderscore(AServer) or HasDoubleUnderscore(ATool) then
    Exit('');
  Result := AServer + '__' + ATool;
end;

function McpSplitToolName(const AQualified: string; out AServer,
  ATool: string): Boolean;
var
  First, I: Integer;
begin
  AServer := '';
  ATool := '';
  First := 0;
  I := 1;
  while I < Length(AQualified) do
  begin
    if (AQualified[I] = '_') and (AQualified[I + 1] = '_') then
    begin
      if First = 0 then
        First := I
      else
        Exit(False);
      Inc(I, 2);
    end
    else
      Inc(I);
  end;
  if First = 0 then
    Exit(False);
  AServer := Copy(AQualified, 1, First - 1);
  ATool := Copy(AQualified, First + 2, MaxInt);
  Result := (AServer <> '') and (ATool <> '') and
    not HasDoubleUnderscore(ATool);
end;

function McpNoteUnreachable(const AName: string; ANowMs: Int64): Boolean;
var
  Idx: Integer;
begin
  if AName = '' then
    Exit(False);
  Idx := FindBackoff(AName);
  if Idx < 0 then
  begin
    SetLength(GBackoffOwners, Length(GBackoffOwners) + 1);
    SetLength(GBackoffAt, Length(GBackoffAt) + 1);
    Idx := High(GBackoffOwners);
    GBackoffOwners[Idx] := AName;
  end;
  GBackoffAt[Idx] := ANowMs;
  Result := True;
end;

function McpCoolingDown(const AName: string; ANowMs: Int64): Boolean;
var
  Idx: Integer;
  Age: Int64;
begin
  Idx := FindBackoff(AName);
  if Idx < 0 then
    Exit(False);
  Age := ANowMs - GBackoffAt[Idx];
  if Age < 0 then
    Exit(True);
  if Age >= CODE888_MCP_LEASE_MS then
  begin
    { lease expired: lazy cleanup, treated as reachable }
    GBackoffOwners[Idx] := GBackoffOwners[High(GBackoffOwners)];
    GBackoffAt[Idx] := GBackoffAt[High(GBackoffAt)];
    SetLength(GBackoffOwners, Length(GBackoffOwners) - 1);
    SetLength(GBackoffAt, Length(GBackoffAt) - 1);
    Exit(False);
  end;
  Result := Age < CODE888_MCP_COOLDOWN_MS;
end;

{ ── K3 生产级：OAuth 状态机 ──────────────────────────────────────────── }

function McpOAuthCan(AState: TMcpOAuthState; AEvent: TMcpOAuthEvent): Boolean;
begin
  case AEvent of
    moeBegin:
      Result := AState in [mosIdle, mosFailed];
    moeAuthCodeReceived:
      Result := AState = mosAuthPending;
    moeTokenGranted, moeTokenDenied:
      Result := AState = mosTokenPending;
    moeRefresh:
      Result := AState in [mosReady, mosFailed];
    moeReset:
      Result := True;
  else
    Result := False;
  end;
end;

function McpOAuthStep(AState: TMcpOAuthState;
  AEvent: TMcpOAuthEvent): TMcpOAuthState;
begin
  if not McpOAuthCan(AState, AEvent) then
    Exit(AState);
  case AEvent of
    moeBegin: Result := mosAuthPending;
    moeAuthCodeReceived: Result := mosTokenPending;
    moeTokenGranted: Result := mosReady;
    moeTokenDenied: Result := mosFailed;
    moeRefresh: Result := mosAuthPending;
    moeReset: Result := mosIdle;
  else
    Result := AState;
  end;
end;

function FindAuth(const AName: string): Integer;
var
  I: Integer;
begin
  for I := 0 to High(GAuthOwners) do
    if GAuthOwners[I] = AName then
      Exit(I);
  Result := -1;
end;

function EnsureAuth(const AName: string): Integer;
begin
  Result := FindAuth(AName);
  if Result >= 0 then
    Exit;
  SetLength(GAuthOwners, Length(GAuthOwners) + 1);
  SetLength(GAuthStates, Length(GAuthStates) + 1);
  Result := High(GAuthOwners);
  GAuthOwners[Result] := AName;
  GAuthStates[Result] := mosIdle;
end;

function McpOAuthAdvance(const AName: string; AEvent: TMcpOAuthEvent): Boolean;
var
  Idx: Integer;
  Next: TMcpOAuthState;
begin
  if not IsKnownServer(AName) then
    Exit(False);
  Idx := EnsureAuth(AName);
  if not McpOAuthCan(GAuthStates[Idx], AEvent) then
    Exit(False);
  Next := McpOAuthStep(GAuthStates[Idx], AEvent);
  if (Next = GAuthStates[Idx]) and (AEvent <> moeReset) then
    Exit(False);
  GAuthStates[Idx] := Next;
  Result := True;
end;

function McpOAuthState(const AName: string): TMcpOAuthState;
var
  Idx: Integer;
begin
  Idx := FindAuth(AName);
  if Idx < 0 then
    Exit(mosIdle);
  Result := GAuthStates[Idx];
end;

function McpOAuthBegin(const AName: string): Boolean;
begin
  Result := McpOAuthAdvance(AName, moeBegin);
end;

function McpOAuthGotCode(const AName: string): Boolean;
begin
  Result := McpOAuthAdvance(AName, moeAuthCodeReceived);
end;

function McpOAuthTokenOk(const AName: string): Boolean;
begin
  Result := McpOAuthAdvance(AName, moeTokenGranted);
end;

function McpOAuthTokenFail(const AName: string): Boolean;
begin
  Result := McpOAuthAdvance(AName, moeTokenDenied);
end;

function McpOAuthRefresh(const AName: string): Boolean;
begin
  Result := McpOAuthAdvance(AName, moeRefresh);
end;

function McpOAuthReset(const AName: string): Boolean;
var
  Idx: Integer;
begin
  { Reset 恒合法：未知服务器仍拒绝（只认注册，与 init 机同纪律） }
  if not IsKnownServer(AName) then
    Exit(False);
  Idx := EnsureAuth(AName);
  GAuthStates[Idx] := mosIdle;
  Result := True;
end;

{ ── K3 生产级：配置 diff ─────────────────────────────────────────────── }

type
  TSnapshotEntry = record
    Name: string;
    Command: string;
    Url: string;
  end;
  TSnapshotEntryArray = array of TSnapshotEntry;

function SnapshotScalar(const AItem: TJsonValue; const AKey: string): string;
var
  V: TJsonValue;
begin
  V := AItem.ObjectGet(AKey);
  if V.IsValid and V.IsStr then
    Result := string(V.AsStr.ToString)
  else
    Result := '';
end;

function ParseSnapshot(const AJson: string;
  out AEntries: TSnapshotEntryArray): Boolean;
var
  Doc: IJsonDocument;
  Root, Item: TJsonValue;
  I, J: Integer;
  LList: array of TSnapshotEntry;
begin
  Result := False;
  AEntries := nil;
  if not TryJsonParse(AJson, Doc) or (Doc = nil) or Doc.HasError then
    Exit;
  Root := Doc.Root;
  if not Root.IsArray then
    Exit;
  SetLength(LList, Root.ArrayLen);
  for I := 0 to Root.ArrayLen - 1 do
  begin
    Item := Root.ArrayGet(I);
    LList[I].Name := SnapshotScalar(Item, 'name');
    LList[I].Command := SnapshotScalar(Item, 'command');
    LList[I].Url := SnapshotScalar(Item, 'url');
    if LList[I].Name = '' then
      Exit;
    for J := 0 to I - 1 do
      if LList[J].Name = LList[I].Name then
        Exit;
  end;
  AEntries := Copy(LList, 0, Length(LList));
  Result := True;
end;

function SnapshotFind(const AEntries: array of TSnapshotEntry;
  const AName: string): Integer;
var
  I: Integer;
begin
  for I := 0 to High(AEntries) do
    if AEntries[I].Name = AName then
      Exit(I);
  Result := -1;
end;

procedure DiffPush(var AList: TStringArray; const AName: string);
begin
  SetLength(AList, Length(AList) + 1);
  AList[High(AList)] := AName;
end;

function McpDiffConfigs(const AOldJson, ANewJson: string;
  out ADiff: TMcpConfigDiff): Boolean;
var
  LOld, LNew: TSnapshotEntryArray;
  I, IOld: Integer;
begin
  Result := False;
  ADiff.Added := nil;
  ADiff.Removed := nil;
  ADiff.Changed := nil;
  if not ParseSnapshot(AOldJson, LOld) then
    Exit;
  if not ParseSnapshot(ANewJson, LNew) then
    Exit;
  for I := 0 to High(LNew) do
  begin
    IOld := SnapshotFind(LOld, LNew[I].Name);
    if IOld < 0 then
      DiffPush(ADiff.Added, LNew[I].Name)
    else if (LOld[IOld].Command <> LNew[I].Command) or
      (LOld[IOld].Url <> LNew[I].Url) then
      DiffPush(ADiff.Changed, LNew[I].Name);
  end;
  for I := 0 to High(LOld) do
    if SnapshotFind(LNew, LOld[I].Name) < 0 then
      DiffPush(ADiff.Removed, LOld[I].Name);
  Result := True;
end;

{ ── K3 生产级：图标配额 ──────────────────────────────────────────────── }

function McpCheckIconQuota(const ASizes: array of Int64;
  out AReason: string): Boolean;
var
  I: Integer;
  Total: Int64;
begin
  AReason := '';
  if Length(ASizes) > CODE888_MCP_ICON_MAX_COUNT then
  begin
    AReason := 'too many icons: ' + IntToStr(Int64(Length(ASizes))) +
      ' > ' + IntToStr(Int64(CODE888_MCP_ICON_MAX_COUNT));
    Exit(False);
  end;
  Total := 0;
  for I := 0 to High(ASizes) do
  begin
    if ASizes[I] < 0 then
    begin
      AReason := 'negative icon size';
      Exit(False);
    end;
    if ASizes[I] > CODE888_MCP_ICON_MAX_BYTES then
    begin
      AReason := 'icon too large: ' + IntToStr(ASizes[I]) +
        ' > ' + IntToStr(Int64(CODE888_MCP_ICON_MAX_BYTES));
      Exit(False);
    end;
    Total := Total + ASizes[I];
  end;
  if Total > CODE888_MCP_ICON_TOTAL_MAX_BYTES then
  begin
    AReason := 'icons total too large: ' + IntToStr(Total) +
      ' > ' + IntToStr(Int64(CODE888_MCP_ICON_TOTAL_MAX_BYTES));
    Exit(False);
  end;
  Result := True;
end;

{ ── K3 生产级：disabled_tools ────────────────────────────────────────── }

function McpDisableTool(const AServer, ATool: string): Boolean;
var
  Q: string;
  I: Integer;
begin
  Q := McpToolName(AServer, ATool);
  if Q = '' then
    Exit(False);
  for I := 0 to High(GDisabled) do
    if GDisabled[I] = Q then
      Exit(True);
  SetLength(GDisabled, Length(GDisabled) + 1);
  GDisabled[High(GDisabled)] := Q;
  Result := True;
end;

function McpEnableTool(const AServer, ATool: string): Boolean;
var
  Q: string;
  I, J: Integer;
begin
  Q := McpToolName(AServer, ATool);
  if Q = '' then
    Exit(False);
  for I := 0 to High(GDisabled) do
    if GDisabled[I] = Q then
    begin
      for J := I to High(GDisabled) - 1 do
        GDisabled[J] := GDisabled[J + 1];
      SetLength(GDisabled, Length(GDisabled) - 1);
      Exit(True);
    end;
  Result := True;
end;

function McpIsDisabled(const AServer, ATool: string): Boolean;
var
  Q: string;
  I: Integer;
begin
  Q := McpToolName(AServer, ATool);
  if Q = '' then
    Exit(False);
  for I := 0 to High(GDisabled) do
    if GDisabled[I] = Q then
      Exit(True);
  Result := False;
end;

function McpListDisabled: TStringArray;
begin
  Result := Copy(GDisabled, 0, Length(GDisabled));
end;

function McpEncodeDisabled(const ADisabled: array of string): string;
var
  B: IJsonBuilder;
  I: Integer;
begin
  B := JsonBuilder(256);
  B.BeginArray;
  for I := 0 to High(ADisabled) do
    B.Str(ADisabled[I]);
  B.EndArray;
  Result := B.ToString;
end;

function McpDecodeDisabled(const AJson: string;
  out ADisabled: TStringArray): Boolean;
var
  Doc: IJsonDocument;
  Root, V: TJsonValue;
  I: Integer;
  LList: TStringArray;
begin
  Result := False;
  ADisabled := nil;
  if not TryJsonParse(AJson, Doc) or (Doc = nil) or Doc.HasError then
    Exit;
  Root := Doc.Root;
  if not Root.IsArray then
    Exit;
  SetLength(LList, Root.ArrayLen);
  for I := 0 to Root.ArrayLen - 1 do
  begin
    V := Root.ArrayGet(I);
    if not (V.IsValid and V.IsStr) then
      Exit;
    LList[I] := string(V.AsStr.ToString);
    if LList[I] = '' then
      Exit;
  end;
  ADisabled := Copy(LList, 0, Length(LList));
  Result := True;
end;

function McpExportDisabled: string;
begin
  Result := McpEncodeDisabled(GDisabled);
end;

function McpImportDisabled(const AJson: string): Boolean;
var
  LList: TStringArray;
begin
  if not McpDecodeDisabled(AJson, LList) then
    Exit(False);
  GDisabled := Copy(LList, 0, Length(LList));
  Result := True;
end;

end.
