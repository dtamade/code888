unit code888.tools.mcp;

{**
 * tools/mcp — MCP minimal client facade (K6.1 + W2 minimal loop).
 *
 * Thin deprecated forwarding one round over TMcpStore default singleton
 * (REMOVAL_IN next-round, N2 discipline). Stateful Mcp* forward to
 * GetMcpStore; pure helpers forward to store single-source; no second
 * line protocol, no threads. McpClear frozen: returns server count.
 * Unconfigured behavior zero-change: empty lists nil, CoolingDown False,
 * OAuth Idle, disabled empty.
 * X8 指针（2026-10-14，docs-only）：Streamable 规格见 `docs/tools/CONTRACT.md`
 * §10.6 尾 X8-T6 节；`Mcp-Session-Id` 独立于 agent sessionId（X8-G31）。
 * TC-DEP：本单元直连 `core.http` 即红（`fetch` 白名单不扩）；成帧/组包复用
 * `server.rpc`，不写第三套。
 *
 * Full-shape additive: naming AdmissionError + Raw/Display, diff Retained
 * + forget_server, quota mime/scheme + empty-clear, disabled 3-layer
 * (server.Disabled + registry + stash) + single-file persist, liveness
 * InFlight token + PollOnce. Wire/OAuth via wire/oauth leaves only;
 * this unit never uses http/client/process/oauth directly (gate).
 *
 * Anchors: opencode three-source merge + registry taxonomy subset;
 * grok-build xai-grok-mcp init/handshake/generation/backoff/naming/
 * diff/quota/disabled/oauth/liveness; codex raw/display + 8MB cap.
 * Refusals: no second transport stack, no TUI modal, no daemon redesign,
 * no keyring dual-write. Implementation never uses对照仓.
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.thread.intf,
  code888.version,
  code888.tools.mcp.store;

type
  TMcpServerState = code888.tools.mcp.store.TMcpServerState;
  TMcpInitState = code888.tools.mcp.store.TMcpInitState;
  TMcpPromptEntry = code888.tools.mcp.store.TMcpPromptEntry;
  TMcpPromptEntryArray = code888.tools.mcp.store.TMcpPromptEntryArray;
  TMcpElicitRequest = code888.tools.mcp.store.TMcpElicitRequest;
  TMcpElicitResult = code888.tools.mcp.store.TMcpElicitResult;
  TMcpElicitHandler = code888.tools.mcp.store.TMcpElicitHandler;
  TMcpAuth = code888.tools.mcp.store.TMcpAuth;
  TMcpOAuthState = code888.tools.mcp.store.TMcpOAuthState;
  TMcpOAuthEvent = code888.tools.mcp.store.TMcpOAuthEvent;
  TMcpAdmissionError = code888.tools.mcp.store.TMcpAdmissionError;
  TMcpConfigDiff = code888.tools.mcp.store.TMcpConfigDiff;
  TMcpInFlight = code888.tools.mcp.store.TMcpInFlight;

  { Legacy server def shape (frozen 4-field for zero-change callers).
    Store carries additive Disabled flag; layer1 set via
    McpSetServerDisabled, read via McpIsServerDisabled. }
  TMcpServerDef = record
    Name: string;            { 服务器名（命令名前缀域） }
    Command: string;         { stdio 拉起命令（后继执行用，现仅登记） }
    Url: string;             { Streamable HTTP 端点（后继执行用，现仅登记；
      与 protocol TToolCapabilities.Streamable 工具进度流同词不同义，见 X8-G30） }
    State: TMcpServerState;
  end;
  TMcpServerDefArray = array of TMcpServerDef;

{ Enum value re-exports (type alias does not bring enumerants into scope;
  keep test call-sites zero-change). }
const
  mssUnknown = code888.tools.mcp.store.mssUnknown;
  mssAlive = code888.tools.mcp.store.mssAlive;
  mssDead = code888.tools.mcp.store.mssDead;
  misNotStarted = code888.tools.mcp.store.misNotStarted;
  misStarting = code888.tools.mcp.store.misStarting;
  misFinished = code888.tools.mcp.store.misFinished;
  misComplete = code888.tools.mcp.store.misComplete;
  mosIdle = code888.tools.mcp.store.mosIdle;
  mosAuthPending = code888.tools.mcp.store.mosAuthPending;
  mosTokenPending = code888.tools.mcp.store.mosTokenPending;
  mosReady = code888.tools.mcp.store.mosReady;
  mosFailed = code888.tools.mcp.store.mosFailed;
  moeBegin = code888.tools.mcp.store.moeBegin;
  moeAuthCodeReceived = code888.tools.mcp.store.moeAuthCodeReceived;
  moeTokenGranted = code888.tools.mcp.store.moeTokenGranted;
  moeTokenDenied = code888.tools.mcp.store.moeTokenDenied;
  moeRefresh = code888.tools.mcp.store.moeRefresh;
  moeReset = code888.tools.mcp.store.moeReset;
  maeOk = code888.tools.mcp.store.maeOk;
  maeEmpty = code888.tools.mcp.store.maeEmpty;
  maeBadCharset = code888.tools.mcp.store.maeBadCharset;
  maeTooLong = code888.tools.mcp.store.maeTooLong;
  maeHasDoubleUnderscore = code888.tools.mcp.store.maeHasDoubleUnderscore;

{ Deprecated forwarding one round over default store (REMOVAL_IN next-round).
  Behavior identical to store; unconfigured zero-change. }
function McpRegisterServer(const ADef: TMcpServerDef): Boolean;
function McpMarkServer(const AName: string; AState: TMcpServerState): Boolean;
function McpServerState(const AName: string): TMcpServerState;
function McpListServers: TMcpServerDefArray;
function McpRegisterPrompt(const AServer, AName, ADescription: string): Boolean;
function McpListPrompts: TMcpPromptEntryArray;
{ Frozen: returns server count before clear; clears servers/prompts/init/
  handshake/backoff/auth/disabled/stash/flight (asymmetric, documented). }
function McpClear: Integer;
procedure McpSetElicitHandler(AHandler: TMcpElicitHandler);
function McpElicit(const AServer, AKey, APrompt: string): TMcpElicitResult;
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

{ Init/handshake/generation/ready (forward to default store). }
function McpInitBegin(const AName: string): Boolean;
function McpInitAddHandshake(const AName, AEndpoint: string): Boolean;
function McpInitFinish(const AName: string): Boolean;
function McpInitComplete(const AName: string): Boolean;
function McpInitState(const AName: string): TMcpInitState;
function McpInitGeneration(const AName: string): Integer;
function McpHandshakeCount(const AName: string): Integer;
function McpIsReady(const AName: string): Boolean;
{ Qualified server__tool + split (pure single-source in store). }
function McpToolName(const AServer, ATool: string): string;
function McpSplitToolName(const AQualified: string; out AServer,
  ATool: string): Boolean;
{ Backoff with injected ANowMs (pure delegation). }
function McpNoteUnreachable(const AName: string; ANowMs: Int64): Boolean;
function McpCoolingDown(const AName: string; ANowMs: Int64): Boolean;
{ OAuth pure + registry (transport lives in oauth leaf). }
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
{ Diff/quota/disabled (full-shape: Retained/Full/stash/persist). }
function McpDiffConfigs(const AOldJson, ANewJson: string;
  out ADiff: TMcpConfigDiff): Boolean;
function McpCheckIconQuota(const ASizes: array of Int64;
  out AReason: string): Boolean;
function McpCheckIconQuotaFull(const ASizes: array of Int64;
  const AMimes: array of string; const ASchemes: array of string;
  out AReason: string): Boolean;
function McpCheckName(const AServer, ATool: string;
  out AErr: TMcpAdmissionError): Boolean;
function McpRawToolName(const AServer, ATool: string): string;
function McpDisplayToolName(const AServer, ATool: string): string;
function McpDisableTool(const AServer, ATool: string): Boolean;
function McpEnableTool(const AServer, ATool: string): Boolean;
function McpIsDisabled(const AServer, ATool: string): Boolean;
function McpListDisabled: TStringArray;
function McpEncodeDisabled(const ADisabled: array of string): string;
function McpDecodeDisabled(const AJson: string;
  out ADisabled: TStringArray): Boolean;
function McpExportDisabled: string;
function McpImportDisabled(const AJson: string): Boolean;
{ Full-shape bridges over default store. }
function McpForgetServer(const AName: string): Boolean;
function McpSetServerDisabled(const AName: string; ADisabled: Boolean): Boolean;
function McpIsServerDisabled(const AName: string): Boolean;
function McpStashTools(const ATools: array of string): Boolean;
function McpListStash: TStringArray;
procedure McpClearStash;
function McpSaveDisabled(const ABase: string): Boolean;
function McpLoadDisabled(const ABase: string): Boolean;
{ Liveness over default store (tick-driven, no threads). }
function McpTakeSpawnCandidate(const AName: string; ANowMs: Int64;
  out AToken: Int64): Boolean;
function McpReleaseSpawn(const AName: string; AToken: Int64): Boolean;
function McpPollOnce(ANowMs: Int64): Integer;
function McpNoteClosed(const AName: string): Boolean;
{ Thin wire delegates over default store (fail-closed named errors). }
function McpWireClampTimeout(ARequestedMs: Int64): Int64;
function McpWireConnect(const AServer, ACommand: string;
  ATimeoutMs: Int64; ACancel: ICancellationToken; out AErr: string): Boolean;
function McpWireListTools(const AServer: string;
  ATimeoutMs: Int64; ANowMs: Int64; ACancel: ICancellationToken;
  out ATools: TStringArray; out AErr: string): Boolean;
function McpWireCallTool(const AServer, ATool,
  AArgsJson: string; ATimeoutMs: Int64; ANowMs: Int64;
  ACancel: ICancellationToken; out AResultJson, AErr: string): Boolean;
procedure McpWireClose(const AServer: string);
function McpWireIsConnected(const AServer: string): Boolean;
{ OAuth bridges without HttpClient (mcp body stays http-free). }
function McpOAuthAuthorizeUrl(const AServer, AClientId,
  ARedirectUrl, AScope, AAuthUrl, ATokenUrl: string; ANowSec: Int64;
  out AUrl, AState, AVerifier, AErr: string): Boolean;
function McpOAuthNeedsLogin(const AServer: string): Boolean;
function McpOAuthEvict(const AServer: string): Boolean;

implementation

uses
  code888.tools.mcp.wire,
  code888.tools.mcp.oauth;

function ToStoreDef(const ADef: TMcpServerDef):
  code888.tools.mcp.store.TMcpServerDef;
begin
  Result.Name := ADef.Name;
  Result.Command := ADef.Command;
  Result.Url := ADef.Url;
  Result.State := code888.tools.mcp.store.TMcpServerState(Ord(ADef.State));
  Result.Disabled := False;
end;

function FromStoreDef(const ADef: code888.tools.mcp.store.TMcpServerDef):
  TMcpServerDef;
begin
  Result.Name := ADef.Name;
  Result.Command := ADef.Command;
  Result.Url := ADef.Url;
  Result.State := TMcpServerState(Ord(ADef.State));
end;

function McpRegisterServer(const ADef: TMcpServerDef): Boolean;
begin
  if ADef.Name = '' then
    Exit(False);
  Result := code888.tools.mcp.store.GetMcpStore.RegisterServer(ToStoreDef(ADef));
end;

function McpMarkServer(const AName: string; AState: TMcpServerState): Boolean;
begin
  Result := code888.tools.mcp.store.GetMcpStore.MarkServer(AName,
    code888.tools.mcp.store.TMcpServerState(Ord(AState)));
end;

function McpServerState(const AName: string): TMcpServerState;
begin
  Result := TMcpServerState(Ord(
    code888.tools.mcp.store.GetMcpStore.ServerState(AName)));
end;

function McpListServers: TMcpServerDefArray;
var
  S: code888.tools.mcp.store.TMcpServerDefArray;
  I: Integer;
begin
  S := code888.tools.mcp.store.GetMcpStore.ListServers;
  SetLength(Result, Length(S));
  for I := 0 to High(S) do
    Result[I] := FromStoreDef(S[I]);
end;

function McpRegisterPrompt(const AServer, AName, ADescription: string): Boolean;
begin
  Result := code888.tools.mcp.store.GetMcpStore.RegisterPrompt(AServer,
    AName, ADescription);
end;

function McpListPrompts: TMcpPromptEntryArray;
begin
  Result := code888.tools.mcp.store.GetMcpStore.ListPrompts;
end;

function McpClear: Integer;
begin
  Result := code888.tools.mcp.store.GetMcpStore.Clear;
end;

procedure McpSetElicitHandler(AHandler: TMcpElicitHandler);
begin
  code888.tools.mcp.store.GetMcpStore.SetElicitHandler(
    code888.tools.mcp.store.TMcpElicitHandler(AHandler));
end;

function McpElicit(const AServer, AKey, APrompt: string): TMcpElicitResult;
begin
  Result := code888.tools.mcp.store.GetMcpStore.Elicit(AServer, AKey, APrompt);
end;

function McpAuthHeader(const AAuth: TMcpAuth): string;
begin
  Result := code888.tools.mcp.store.McpAuthHeader(
    code888.tools.mcp.store.TMcpAuth(AAuth));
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
begin
  Result := code888.tools.mcp.store.GetMcpStore.InitBegin(AName);
end;

function McpInitAddHandshake(const AName, AEndpoint: string): Boolean;
begin
  Result := code888.tools.mcp.store.GetMcpStore.InitAddHandshake(AName, AEndpoint);
end;

function McpInitFinish(const AName: string): Boolean;
begin
  Result := code888.tools.mcp.store.GetMcpStore.InitFinish(AName);
end;

function McpInitComplete(const AName: string): Boolean;
begin
  Result := code888.tools.mcp.store.GetMcpStore.InitComplete(AName);
end;

function McpInitState(const AName: string): TMcpInitState;
begin
  Result := TMcpInitState(Ord(
    code888.tools.mcp.store.GetMcpStore.InitState(AName)));
end;

function McpInitGeneration(const AName: string): Integer;
begin
  Result := code888.tools.mcp.store.GetMcpStore.InitGeneration(AName);
end;

function McpHandshakeCount(const AName: string): Integer;
begin
  Result := code888.tools.mcp.store.GetMcpStore.HandshakeCount(AName);
end;

function McpIsReady(const AName: string): Boolean;
begin
  Result := code888.tools.mcp.store.GetMcpStore.IsReady(AName);
end;

function McpToolName(const AServer, ATool: string): string;
begin
  Result := code888.tools.mcp.store.McpToolName(AServer, ATool);
end;

function McpSplitToolName(const AQualified: string; out AServer,
  ATool: string): Boolean;
begin
  Result := code888.tools.mcp.store.McpSplitToolName(AQualified, AServer, ATool);
end;

function McpNoteUnreachable(const AName: string; ANowMs: Int64): Boolean;
begin
  Result := code888.tools.mcp.store.GetMcpStore.NoteUnreachable(AName, ANowMs);
end;

function McpCoolingDown(const AName: string; ANowMs: Int64): Boolean;
begin
  Result := code888.tools.mcp.store.GetMcpStore.CoolingDown(AName, ANowMs);
end;

function McpOAuthCan(AState: TMcpOAuthState; AEvent: TMcpOAuthEvent): Boolean;
begin
  Result := code888.tools.mcp.store.McpOAuthCan(
    code888.tools.mcp.store.TMcpOAuthState(Ord(AState)),
    code888.tools.mcp.store.TMcpOAuthEvent(Ord(AEvent)));
end;

function McpOAuthStep(AState: TMcpOAuthState;
  AEvent: TMcpOAuthEvent): TMcpOAuthState;
begin
  Result := TMcpOAuthState(Ord(
    code888.tools.mcp.store.McpOAuthStep(
      code888.tools.mcp.store.TMcpOAuthState(Ord(AState)),
      code888.tools.mcp.store.TMcpOAuthEvent(Ord(AEvent)))));
end;

function McpOAuthState(const AName: string): TMcpOAuthState;
begin
  Result := TMcpOAuthState(Ord(
    code888.tools.mcp.store.GetMcpStore.OAuthState(AName)));
end;

function McpOAuthBegin(const AName: string): Boolean;
begin
  Result := code888.tools.mcp.store.GetMcpStore.OAuthBegin(AName);
end;

function McpOAuthGotCode(const AName: string): Boolean;
begin
  Result := code888.tools.mcp.store.GetMcpStore.OAuthGotCode(AName);
end;

function McpOAuthTokenOk(const AName: string): Boolean;
begin
  Result := code888.tools.mcp.store.GetMcpStore.OAuthTokenOk(AName);
end;

function McpOAuthTokenFail(const AName: string): Boolean;
begin
  Result := code888.tools.mcp.store.GetMcpStore.OAuthTokenFail(AName);
end;

function McpOAuthRefresh(const AName: string): Boolean;
begin
  Result := code888.tools.mcp.store.GetMcpStore.OAuthRefresh(AName);
end;

function McpOAuthReset(const AName: string): Boolean;
begin
  Result := code888.tools.mcp.store.GetMcpStore.OAuthReset(AName);
end;

function McpDiffConfigs(const AOldJson, ANewJson: string;
  out ADiff: TMcpConfigDiff): Boolean;
begin
  Result := code888.tools.mcp.store.McpDiffConfigs(AOldJson, ANewJson, ADiff);
end;

function McpCheckIconQuota(const ASizes: array of Int64;
  out AReason: string): Boolean;
begin
  Result := code888.tools.mcp.store.McpCheckIconQuota(ASizes, AReason);
end;

function McpCheckIconQuotaFull(const ASizes: array of Int64;
  const AMimes: array of string; const ASchemes: array of string;
  out AReason: string): Boolean;
begin
  Result := code888.tools.mcp.store.McpCheckIconQuotaFull(ASizes, AMimes,
    ASchemes, AReason);
end;

function McpCheckName(const AServer, ATool: string;
  out AErr: TMcpAdmissionError): Boolean;
var
  LE: code888.tools.mcp.store.TMcpAdmissionError;
begin
  Result := code888.tools.mcp.store.McpCheckName(AServer, ATool, LE);
  AErr := TMcpAdmissionError(Ord(LE));
end;

function McpRawToolName(const AServer, ATool: string): string;
begin
  Result := code888.tools.mcp.store.McpRawToolName(AServer, ATool);
end;

function McpDisplayToolName(const AServer, ATool: string): string;
begin
  Result := code888.tools.mcp.store.McpDisplayToolName(AServer, ATool);
end;

function McpDisableTool(const AServer, ATool: string): Boolean;
begin
  Result := code888.tools.mcp.store.GetMcpStore.DisableTool(AServer, ATool);
end;

function McpEnableTool(const AServer, ATool: string): Boolean;
begin
  Result := code888.tools.mcp.store.GetMcpStore.EnableTool(AServer, ATool);
end;

function McpIsDisabled(const AServer, ATool: string): Boolean;
begin
  Result := code888.tools.mcp.store.GetMcpStore.IsDisabled(AServer, ATool);
end;

function McpListDisabled: TStringArray;
begin
  Result := code888.tools.mcp.store.GetMcpStore.ListDisabled;
end;

function McpEncodeDisabled(const ADisabled: array of string): string;
begin
  Result := code888.tools.mcp.store.McpEncodeDisabled(ADisabled);
end;

function McpDecodeDisabled(const AJson: string;
  out ADisabled: TStringArray): Boolean;
begin
  Result := code888.tools.mcp.store.McpDecodeDisabled(AJson, ADisabled);
end;

function McpExportDisabled: string;
begin
  Result := code888.tools.mcp.store.GetMcpStore.ExportDisabled;
end;

function McpImportDisabled(const AJson: string): Boolean;
begin
  Result := code888.tools.mcp.store.GetMcpStore.ImportDisabled(AJson);
end;

function McpForgetServer(const AName: string): Boolean;
begin
  Result := code888.tools.mcp.store.GetMcpStore.ForgetServer(AName);
end;

function McpSetServerDisabled(const AName: string; ADisabled: Boolean): Boolean;
var
  S: code888.tools.mcp.store.TMcpServerDefArray;
  I: Integer;
  D: code888.tools.mcp.store.TMcpServerDef;
begin
  S := code888.tools.mcp.store.GetMcpStore.ListServers;
  for I := 0 to High(S) do
    if S[I].Name = AName then
    begin
      D := S[I];
      D.Disabled := ADisabled;
      Result := code888.tools.mcp.store.GetMcpStore.RegisterServer(D);
      Exit;
    end;
  Result := False;
end;

function McpIsServerDisabled(const AName: string): Boolean;
var
  S: code888.tools.mcp.store.TMcpServerDefArray;
  I: Integer;
begin
  S := code888.tools.mcp.store.GetMcpStore.ListServers;
  for I := 0 to High(S) do
    if S[I].Name = AName then
      Exit(S[I].Disabled);
  Result := False;
end;

function McpStashTools(const ATools: array of string): Boolean;
begin
  Result := code888.tools.mcp.store.GetMcpStore.StashTools(ATools);
end;

function McpListStash: TStringArray;
begin
  Result := code888.tools.mcp.store.GetMcpStore.ListStash;
end;

procedure McpClearStash;
begin
  code888.tools.mcp.store.GetMcpStore.ClearStash;
end;

function McpSaveDisabled(const ABase: string): Boolean;
begin
  Result := code888.tools.mcp.store.GetMcpStore.SaveDisabled(ABase);
end;

function McpLoadDisabled(const ABase: string): Boolean;
begin
  Result := code888.tools.mcp.store.GetMcpStore.LoadDisabled(ABase);
end;

function McpTakeSpawnCandidate(const AName: string; ANowMs: Int64;
  out AToken: Int64): Boolean;
begin
  Result := code888.tools.mcp.store.GetMcpStore.TakeSpawnCandidate(AName,
    ANowMs, AToken);
end;

function McpReleaseSpawn(const AName: string; AToken: Int64): Boolean;
begin
  Result := code888.tools.mcp.store.GetMcpStore.ReleaseSpawn(AName, AToken);
end;

function McpPollOnce(ANowMs: Int64): Integer;
begin
  Result := code888.tools.mcp.store.GetMcpStore.PollOnce(ANowMs);
end;

function McpNoteClosed(const AName: string): Boolean;
begin
  Result := code888.tools.mcp.store.GetMcpStore.NoteClosed(AName);
end;

function McpWireClampTimeout(ARequestedMs: Int64): Int64;
begin
  Result := code888.tools.mcp.wire.McpWireClampTimeout(ARequestedMs);
end;

function McpWireConnect(const AServer, ACommand: string;
  ATimeoutMs: Int64; ACancel: ICancellationToken; out AErr: string): Boolean;
begin
  Result := code888.tools.mcp.wire.McpWireConnect(
    code888.tools.mcp.store.GetMcpStore, AServer, ACommand, ATimeoutMs,
    ACancel, AErr);
end;

function McpWireListTools(const AServer: string;
  ATimeoutMs: Int64; ANowMs: Int64; ACancel: ICancellationToken;
  out ATools: TStringArray; out AErr: string): Boolean;
begin
  Result := code888.tools.mcp.wire.McpWireListTools(
    code888.tools.mcp.store.GetMcpStore, AServer, ATimeoutMs, ANowMs,
    ACancel, ATools, AErr);
end;

function McpWireCallTool(const AServer, ATool,
  AArgsJson: string; ATimeoutMs: Int64; ANowMs: Int64;
  ACancel: ICancellationToken; out AResultJson, AErr: string): Boolean;
begin
  Result := code888.tools.mcp.wire.McpWireCallTool(
    code888.tools.mcp.store.GetMcpStore, AServer, ATool, AArgsJson,
    ATimeoutMs, ANowMs, ACancel, AResultJson, AErr);
end;

procedure McpWireClose(const AServer: string);
begin
  code888.tools.mcp.wire.McpWireClose(AServer);
end;

function McpWireIsConnected(const AServer: string): Boolean;
begin
  Result := code888.tools.mcp.wire.McpWireIsConnected(AServer);
end;

function McpOAuthAuthorizeUrl(const AServer, AClientId,
  ARedirectUrl, AScope, AAuthUrl, ATokenUrl: string; ANowSec: Int64;
  out AUrl, AState, AVerifier, AErr: string): Boolean;
begin
  Result := code888.tools.mcp.oauth.McpOAuthAuthorizeUrl(
    code888.tools.mcp.store.GetMcpStore, AServer, AClientId, ARedirectUrl,
    AScope, AAuthUrl, ATokenUrl, ANowSec, AUrl, AState, AVerifier, AErr);
end;

function McpOAuthNeedsLogin(const AServer: string): Boolean;
begin
  Result := code888.tools.mcp.oauth.McpOAuthNeedsLogin(
    code888.tools.mcp.store.GetMcpStore, AServer);
end;

function McpOAuthEvict(const AServer: string): Boolean;
begin
  Result := code888.tools.mcp.oauth.McpOAuthEvict(
    code888.tools.mcp.store.GetMcpStore, AServer);
end;

end.
