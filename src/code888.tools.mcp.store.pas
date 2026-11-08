unit code888.tools.mcp.store;

{**
 * tools/mcp.store — MCP per-session isolated state (W2-T1, tools-base leaf).
 *
 * Single source for TMcpStore state + stateful methods; pure helpers stay
 * behavior-compatible with tools.mcp (thin forwarding, no second source).
 * Locking via nextpas.core.sync RecursiveMutex, short critical sections,
 * no callbacks while holding the lock, no threads.
 *
 * 7 groups carried from tools.mcp globals:
 * servers / prompts / init+handshake / backoff / auth / disabled / elicitation.
 * Extensions (full-shape, additive only):
 * naming AdmissionError + Raw/Display, diff Retained + forget, quota
 * mime/scheme, disabled stash + file persist, InFlight token + PollOnce.
 *
 * Unconfigured behavior is zero-change: empty store lists nil, CoolingDown
 * False, OAuth Idle, disabled empty.
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.sync,
  code888.version;

type
  TMcpServerState = (mssUnknown, mssAlive, mssDead);
  TMcpInitState = (misNotStarted, misStarting, misFinished, misComplete);

const
  { T-24: tools/list 目录上限（与 wire 1000 条截断同源）。 }
  kMcpStoreMaxTools = 1000;

type
  TMcpServerDef = record
    Name: string;
    Command: string;
    Url: string;
    State: TMcpServerState;
    Disabled: Boolean; { additive, default False; Enabled = not Disabled }
    { T-24 additive: mcp.servers 配置面（空 = 旧调用方/未配置）。
      Transport 目前只接受 '' / 'stdio'；Args 追加在 Command 自带参数之后；
      Env 为 POSIX `K=V` 列表；Allowlist 空 = 全放行，非空 = 精确白名单。 }
    Transport: string;
    Args: TStringArray;
    Env: TStringArray;
    Allowlist: TStringArray;
  end;
  TMcpServerDefArray = array of TMcpServerDef;

  { T-24: 已发现工具目录（tools/list 结果；展示与逐工具注册共用单源）。
    InputSchemaJson 空 = 无 schema 约束。 }
  TMcpToolInfo = record
    Name: string;
    Description: string;
    InputSchemaJson: string;
  end;
  TMcpToolInfoArray = array of TMcpToolInfo;

  TMcpPromptEntry = record
    Name: string;
    Description: string;
  end;
  TMcpPromptEntryArray = array of TMcpPromptEntry;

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

  TMcpAuth = record
    Scheme: string;
    Token: string;
  end;

  TMcpOAuthState = (mosIdle, mosAuthPending, mosTokenPending, mosReady,
    mosFailed);
  TMcpOAuthEvent = (moeBegin, moeAuthCodeReceived, moeTokenGranted,
    moeTokenDenied, moeRefresh, moeReset);

  { Naming admission: 4 error kinds + Ok (grok tool_name.rs subset). }
  TMcpAdmissionError = (maeOk, maeEmpty, maeBadCharset, maeTooLong,
    maeHasDoubleUnderscore);

  TMcpConfigDiff = record
    Added: TStringArray;
    Removed: TStringArray;
    Changed: TStringArray;
    Retained: TStringArray;
  end;

  { InFlight anti-double-spawn token (grok Cooling/InFlight subset). }
  TMcpInFlight = record
    Token: Int64;
    Owner: string;
    StartedMs: Int64;
  end;

  TMcpStore = class
  strict private
    FMu: INativeMutex;
    FServers: TMcpServerDefArray;
    FPrompts: TMcpPromptEntryArray;
    FPromptOwners: TStringArray;
    FElicit: TMcpElicitHandler;
    FInitStates: array of TMcpInitState;
    FInitOwners: TStringArray;
    FGenerations: array of Integer;
    FHandshakeOwners: TStringArray;
    FHandshakeEps: TStringArray;
    FBackoffOwners: TStringArray;
    FBackoffAt: array of Int64;
    FAuthOwners: TStringArray;
    FAuthStates: array of TMcpOAuthState;
    FDisabled: TStringArray;
    FStash: TStringArray;
    FFlight: array of TMcpInFlight;
    FNextToken: Int64;
    { T-24: 工具目录（owner 平行数组；RegisterServer 覆盖/Forget/Clear 清理） }
    FToolOwners: TStringArray;
    FServerTools: array of TMcpToolInfoArray;
    function FindInitLocked(const AName: string): Integer;
    function EnsureInitLocked(const AName: string): Integer;
    function FindBackoffLocked(const AName: string): Integer;
    function FindAuthLocked(const AName: string): Integer;
    function EnsureAuthLocked(const AName: string): Integer;
    function IsKnownLocked(const AName: string): Boolean;
    function FindToolOwnerLocked(const AName: string): Integer;
    procedure ClearToolDirLocked(const AName: string);
  public
    constructor Create;
    destructor Destroy; override;
    function RegisterServer(const ADef: TMcpServerDef): Boolean;
    function MarkServer(const AName: string;
      AState: TMcpServerState): Boolean;
    function ServerState(const AName: string): TMcpServerState;
    function ListServers: TMcpServerDefArray;
    { T-24: 配置消费面（server 存在即 True；副本返回） }
    function GetServer(const AName: string; out ADef: TMcpServerDef): Boolean;
    { T-24: 工具目录（tools/list 结果单源）。空数组 = 清空；未知 server /
      非法工具名 / 超 1000 条即 False。重复名后者覆盖前者。 }
    function SetToolDir(const AServer: string;
      const ATools: TMcpToolInfoArray): Boolean;
    function GetToolDir(const AServer: string): TMcpToolInfoArray;
    function FindTool(const AServer, ATool: string;
      out AInfo: TMcpToolInfo): Boolean;
    function ToolCount(const AServer: string): Integer;
    { T-24: allowlist 裁决（空表 = 全放行；未知 server = False）。 }
    function ToolAllowed(const AServer, ATool: string): Boolean;
    function RegisterPrompt(const AServer, AName,
      ADescription: string): Boolean;
    function ListPrompts: TMcpPromptEntryArray;
    function Clear: Integer; { frozen: returns server count }
    procedure SetElicitHandler(AHandler: TMcpElicitHandler);
    function Elicit(const AServer, AKey, APrompt: string): TMcpElicitResult;
    function InitBegin(const AName: string): Boolean;
    { T-24：重连/重启前重置握手清单（保留 generation 计数，InitBegin 递增）；
      同时清除旧 backoff（reachability 结论作废；失败路径会重新登记）。 }
    function InitReset(const AName: string): Boolean;
    function InitAddHandshake(const AName, AEndpoint: string): Boolean;
    function InitFinish(const AName: string): Boolean;
    function InitComplete(const AName: string): Boolean;
    function InitState(const AName: string): TMcpInitState;
    function InitGeneration(const AName: string): Integer;
    function HandshakeCount(const AName: string): Integer;
    function IsReady(const AName: string): Boolean;
    function NoteUnreachable(const AName: string; ANowMs: Int64): Boolean;
    function CoolingDown(const AName: string; ANowMs: Int64): Boolean;
    function OAuthState(const AName: string): TMcpOAuthState;
    function OAuthAdvance(const AName: string;
      AEvent: TMcpOAuthEvent): Boolean;
    function OAuthBegin(const AName: string): Boolean;
    function OAuthGotCode(const AName: string): Boolean;
    function OAuthTokenOk(const AName: string): Boolean;
    function OAuthTokenFail(const AName: string): Boolean;
    function OAuthRefresh(const AName: string): Boolean;
    function OAuthReset(const AName: string): Boolean;
    function DisableTool(const AServer, ATool: string): Boolean;
    function EnableTool(const AServer, ATool: string): Boolean;
    function IsDisabled(const AServer, ATool: string): Boolean;
    function ListDisabled: TStringArray;
    function ExportDisabled: string;
    function ImportDisabled(const AJson: string): Boolean;
    function ForgetServer(const AName: string): Boolean;
    function StashTools(const ATools: array of string): Boolean;
    function ListStash: TStringArray;
    procedure ClearStash;
    function SaveDisabled(const ABase: string): Boolean;
    function LoadDisabled(const ABase: string): Boolean;
    function TakeSpawnCandidate(const AName: string; ANowMs: Int64;
      out AToken: Int64): Boolean;
    function ReleaseSpawn(const AName: string; AToken: Int64): Boolean;
    function PollOnce(ANowMs: Int64): Integer;
    function NoteClosed(const AName: string): Boolean;
  end;

function CreateMcpStore: TMcpStore;
function FreeMcpStore(var AStore: TMcpStore): Boolean;
procedure SetMcpStore(AStore: TMcpStore);
function GetMcpStore: TMcpStore;

{ Pure helpers (no store, no lock; behavior identical to tools.mcp). }
function McpOAuthCan(AState: TMcpOAuthState;
  AEvent: TMcpOAuthEvent): Boolean;
function McpOAuthStep(AState: TMcpOAuthState;
  AEvent: TMcpOAuthEvent): TMcpOAuthState;
function McpToolName(const AServer, ATool: string): string;
function McpSplitToolName(const AQualified: string; out AServer,
  ATool: string): Boolean;
function McpCheckName(const AServer, ATool: string;
  out AErr: TMcpAdmissionError): Boolean;
function McpRawToolName(const AServer, ATool: string): string;
function McpDisplayToolName(const AServer, ATool: string): string;
function McpAuthHeader(const AAuth: TMcpAuth): string;
function McpDiffConfigs(const AOldJson, ANewJson: string;
  out ADiff: TMcpConfigDiff): Boolean;
function McpCheckIconQuota(const ASizes: array of Int64;
  out AReason: string): Boolean;
function McpCheckIconQuotaFull(const ASizes: array of Int64;
  const AMimes: array of string; const ASchemes: array of string;
  out AReason: string): Boolean;
function McpEncodeDisabled(const ADisabled: array of string): string;
function McpDecodeDisabled(const AJson: string;
  out ADisabled: TStringArray): Boolean;

implementation

uses
  nextpas.core.json,
  nextpas.core.json.value,
  nextpas.core.json.builder,
  nextpas.core.text.conv,
  nextpas.core.fs;

function HasDoubleUnderscore(const S: string): Boolean;
var
  I: Integer;
begin
  for I := 1 to Length(S) - 1 do
    if (S[I] = '_') and (S[I + 1] = '_') then
      Exit(True);
  Result := False;
end;

function IsNameChar(const C: Char): Boolean;
begin
  case C of
    'A'..'Z', 'a'..'z', '0'..'9', '_', '-', '.':
      Result := True;
  else
    Result := False;
  end;
end;

function IsServerStartChar(const C: Char): Boolean;
begin
  case C of
    'A'..'Z', 'a'..'z', '_':
      Result := True;
  else
    Result := False;
  end;
end;

function McpOAuthCan(AState: TMcpOAuthState;
  AEvent: TMcpOAuthEvent): Boolean;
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

function McpCheckName(const AServer, ATool: string;
  out AErr: TMcpAdmissionError): Boolean;
var
  I: Integer;
  Q: string;
begin
  AErr := maeOk;
  if (AServer = '') or (ATool = '') then
  begin
    AErr := maeEmpty;
    Exit(False);
  end;
  if HasDoubleUnderscore(AServer) or HasDoubleUnderscore(ATool) then
  begin
    AErr := maeHasDoubleUnderscore;
    Exit(False);
  end;
  if not IsServerStartChar(AServer[1]) then
  begin
    AErr := maeBadCharset;
    Exit(False);
  end;
  for I := 1 to Length(AServer) do
    if not IsNameChar(AServer[I]) then
    begin
      AErr := maeBadCharset;
      Exit(False);
    end;
  for I := 1 to Length(ATool) do
    if not IsNameChar(ATool[I]) then
    begin
      AErr := maeBadCharset;
      Exit(False);
    end;
  if (Length(AServer) > CODE888_MCP_NAME_MAX) or
    (Length(ATool) > CODE888_MCP_NAME_MAX) then
  begin
    AErr := maeTooLong;
    Exit(False);
  end;
  Q := AServer + '__' + ATool;
  if Length(Q) > CODE888_MCP_QUALIFIED_MAX then
  begin
    AErr := maeTooLong;
    Exit(False);
  end;
  Result := True;
end;

function McpRawToolName(const AServer, ATool: string): string;
begin
  Result := McpToolName(AServer, ATool);
end;

function SanitizeDisplay(const S: string): string;
var
  I: Integer;
begin
  Result := S;
  for I := 1 to Length(Result) do
    if not IsNameChar(Result[I]) then
      Result[I] := '_';
end;

function McpDisplayToolName(const AServer, ATool: string): string;
begin
  if (AServer = '') or (ATool = '') then
    Exit('');
  Result := SanitizeDisplay(AServer) + '__' + SanitizeDisplay(ATool);
end;

function McpAuthHeader(const AAuth: TMcpAuth): string;
begin
  if (AAuth.Scheme = '') or (AAuth.Token = '') then
    Exit('');
  if LowerCase(AAuth.Scheme) <> 'bearer' then
    Exit('');
  Result := 'Bearer ' + AAuth.Token;
end;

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
  ADiff.Retained := nil;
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
      DiffPush(ADiff.Changed, LNew[I].Name)
    else
      DiffPush(ADiff.Retained, LNew[I].Name);
  end;
  for I := 0 to High(LOld) do
    if SnapshotFind(LNew, LOld[I].Name) < 0 then
      DiffPush(ADiff.Removed, LOld[I].Name);
  Result := True;
end;

function McpCheckIconQuota(const ASizes: array of Int64;
  out AReason: string): Boolean;
var
  I: Integer;
  Total: Int64;
begin
  AReason := '';
  if Length(ASizes) = 0 then
    Exit(True);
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

function McpCheckIconQuotaFull(const ASizes: array of Int64;
  const AMimes: array of string; const ASchemes: array of string;
  out AReason: string): Boolean;
var
  I: Integer;
  M, S: string;
begin
  if not McpCheckIconQuota(ASizes, AReason) then
    Exit(False);
  for I := 0 to High(AMimes) do
  begin
    M := Trim(LowerCase(AMimes[I]));
    if (M <> '') and (M <> 'image/png') and (M <> 'image/jpeg') and
      (M <> 'image/svg+xml') and (M <> 'image/webp') then
    begin
      AReason := 'icon mime not allowed: ' + AMimes[I];
      Exit(False);
    end;
  end;
  for I := 0 to High(ASchemes) do
  begin
    S := Trim(LowerCase(ASchemes[I]));
    if (S <> '') and (S <> 'https') and (S <> 'data') then
    begin
      AReason := 'icon scheme not allowed: ' + ASchemes[I];
      Exit(False);
    end;
  end;
  Result := True;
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

constructor TMcpStore.Create;
begin
  inherited Create;
  FMu := RecursiveMutex;
  FNextToken := 1;
end;

destructor TMcpStore.Destroy;
begin
  FMu := nil;
  inherited Destroy;
end;

function TMcpStore.FindInitLocked(const AName: string): Integer;
var
  I: Integer;
begin
  for I := 0 to High(FInitOwners) do
    if FInitOwners[I] = AName then
      Exit(I);
  Result := -1;
end;

function TMcpStore.EnsureInitLocked(const AName: string): Integer;
begin
  Result := FindInitLocked(AName);
  if Result >= 0 then
    Exit;
  SetLength(FInitOwners, Length(FInitOwners) + 1);
  SetLength(FInitStates, Length(FInitStates) + 1);
  SetLength(FGenerations, Length(FGenerations) + 1);
  Result := High(FInitOwners);
  FInitOwners[Result] := AName;
  FInitStates[Result] := misNotStarted;
  FGenerations[Result] := 0;
end;

function TMcpStore.FindBackoffLocked(const AName: string): Integer;
var
  I: Integer;
begin
  for I := 0 to High(FBackoffOwners) do
    if FBackoffOwners[I] = AName then
      Exit(I);
  Result := -1;
end;

function TMcpStore.FindAuthLocked(const AName: string): Integer;
var
  I: Integer;
begin
  for I := 0 to High(FAuthOwners) do
    if FAuthOwners[I] = AName then
      Exit(I);
  Result := -1;
end;

function TMcpStore.EnsureAuthLocked(const AName: string): Integer;
begin
  Result := FindAuthLocked(AName);
  if Result >= 0 then
    Exit;
  SetLength(FAuthOwners, Length(FAuthOwners) + 1);
  SetLength(FAuthStates, Length(FAuthStates) + 1);
  Result := High(FAuthOwners);
  FAuthOwners[Result] := AName;
  FAuthStates[Result] := mosIdle;
end;

function TMcpStore.IsKnownLocked(const AName: string): Boolean;
var
  I: Integer;
begin
  for I := 0 to High(FServers) do
    if FServers[I].Name = AName then
      Exit(True);
  Result := False;
end;

function TMcpStore.FindToolOwnerLocked(const AName: string): Integer;
var
  I: Integer;
begin
  for I := 0 to High(FToolOwners) do
    if FToolOwners[I] = AName then
      Exit(I);
  Result := -1;
end;

procedure TMcpStore.ClearToolDirLocked(const AName: string);
var
  I, J: Integer;
begin
  J := 0;
  for I := 0 to High(FToolOwners) do
    if FToolOwners[I] <> AName then
    begin
      FToolOwners[J] := FToolOwners[I];
      FServerTools[J] := FServerTools[I];
      Inc(J);
    end;
  SetLength(FToolOwners, J);
  SetLength(FServerTools, J);
end;

function TMcpStore.GetServer(const AName: string;
  out ADef: TMcpServerDef): Boolean;
var
  I: Integer;
begin
  ADef := Default(TMcpServerDef);
  FMu.Acquire;
  try
    for I := 0 to High(FServers) do
      if FServers[I].Name = AName then
      begin
        ADef := FServers[I];
        Exit(True);
      end;
    Result := False;
  finally
    FMu.Release;
  end;
end;

{ R943：工具目录 schema 类型门。TMcpToolInfo.InputSchemaJson 的语义只有
  两种合法值：空串 = 远端未给 inputSchema（无约束，由 assemble 侧
  McpSchemaOrEmpty 兜成 '{}'）；非空 = 必须是合法 JSON 对象（MCP
  tools/list 规定 inputSchema 为 object）。非空但非对象 / 坏 JSON 一律
  拒绝整批，避免坏值落库后被 McpSchemaOrEmpty 静默退化成无约束对象、
  把远端协议违约伪装成「工具本来就没有参数约束」。
  与 SetToolDir 的 McpCheckName 失败同形：False = 整批不落库。 }
function McpToolSchemaValid(const AJson: string): Boolean;
var
  D: IJsonDocument;
begin
  if Trim(AJson) = '' then
    Exit(True);
  D := JsonParse(AJson);
  Result := (not D.HasError) and D.Root.IsObject;
end;

function TMcpStore.SetToolDir(const AServer: string;
  const ATools: TMcpToolInfoArray): Boolean;
var
  I, J, Idx: Integer;
  LClean: TMcpToolInfoArray;
  LInfo: TMcpToolInfo;
  LAdm: TMcpAdmissionError;
  LDup: Boolean;
begin
  if AServer = '' then
    Exit(False);
  SetLength(LClean, 0);
  for I := 0 to High(ATools) do
  begin
    if not McpCheckName(AServer, ATools[I].Name, LAdm) then
      Exit(False);
    { R943：schema 类型门与名称门同形——坏值拒整批，绝不部分落库。 }
    if not McpToolSchemaValid(ATools[I].InputSchemaJson) then
      Exit(False);
    LDup := False;
    for J := 0 to High(LClean) do
      if LClean[J].Name = ATools[I].Name then
      begin
        LClean[J] := ATools[I];
        LDup := True;
        Break;
      end;
    if LDup then
      Continue;
    if Length(LClean) >= kMcpStoreMaxTools then
      Exit(False);
    LInfo := ATools[I];
    SetLength(LClean, Length(LClean) + 1);
    LClean[High(LClean)] := LInfo;
  end;
  FMu.Acquire;
  try
    if not IsKnownLocked(AServer) then
      Exit(False);
    Idx := FindToolOwnerLocked(AServer);
    if Idx < 0 then
    begin
      SetLength(FToolOwners, Length(FToolOwners) + 1);
      SetLength(FServerTools, Length(FServerTools) + 1);
      Idx := High(FToolOwners);
      FToolOwners[Idx] := AServer;
    end;
    FServerTools[Idx] := Copy(LClean, 0, Length(LClean));
    Result := True;
  finally
    FMu.Release;
  end;
end;

function TMcpStore.GetToolDir(const AServer: string): TMcpToolInfoArray;
var
  I: Integer;
begin
  Result := nil;
  if AServer = '' then
    Exit;
  FMu.Acquire;
  try
    for I := 0 to High(FToolOwners) do
      if FToolOwners[I] = AServer then
        Exit(Copy(FServerTools[I], 0, Length(FServerTools[I])));
  finally
    FMu.Release;
  end;
end;

function TMcpStore.FindTool(const AServer, ATool: string;
  out AInfo: TMcpToolInfo): Boolean;
var
  I, J: Integer;
begin
  AInfo := Default(TMcpToolInfo);
  if (AServer = '') or (ATool = '') then
    Exit(False);
  FMu.Acquire;
  try
    for I := 0 to High(FToolOwners) do
      if FToolOwners[I] = AServer then
      begin
        for J := 0 to High(FServerTools[I]) do
          if FServerTools[I][J].Name = ATool then
          begin
            AInfo := FServerTools[I][J];
            Exit(True);
          end;
        Exit(False);
      end;
    Result := False;
  finally
    FMu.Release;
  end;
end;

function TMcpStore.ToolCount(const AServer: string): Integer;
var
  I: Integer;
begin
  Result := 0;
  if AServer = '' then
    Exit;
  FMu.Acquire;
  try
    for I := 0 to High(FToolOwners) do
      if FToolOwners[I] = AServer then
        Exit(Length(FServerTools[I]));
  finally
    FMu.Release;
  end;
end;

function TMcpStore.ToolAllowed(const AServer, ATool: string): Boolean;
var
  I, J: Integer;
begin
  Result := False;
  if (AServer = '') or (ATool = '') then
    Exit;
  FMu.Acquire;
  try
    for I := 0 to High(FServers) do
      if FServers[I].Name = AServer then
      begin
        if Length(FServers[I].Allowlist) = 0 then
          Exit(True);
        for J := 0 to High(FServers[I].Allowlist) do
          if FServers[I].Allowlist[J] = ATool then
            Exit(True);
        Exit(False);
      end;
  finally
    FMu.Release;
  end;
end;

function TMcpStore.RegisterServer(const ADef: TMcpServerDef): Boolean;
var
  I: Integer;
begin
  if ADef.Name = '' then
    Exit(False);
  FMu.Acquire;
  try
    for I := 0 to High(FServers) do
      if FServers[I].Name = ADef.Name then
      begin
        FServers[I] := ADef;
        { T-24: 配置覆盖即旧工具目录失效（重连后由 SetToolDir 重建）。 }
        ClearToolDirLocked(ADef.Name);
        Exit(True);
      end;
    SetLength(FServers, Length(FServers) + 1);
    FServers[High(FServers)] := ADef;
    Result := True;
  finally
    FMu.Release;
  end;
end;

function TMcpStore.MarkServer(const AName: string;
  AState: TMcpServerState): Boolean;
var
  I: Integer;
begin
  FMu.Acquire;
  try
    for I := 0 to High(FServers) do
      if FServers[I].Name = AName then
      begin
        FServers[I].State := AState;
        Exit(True);
      end;
    Result := False;
  finally
    FMu.Release;
  end;
end;

function TMcpStore.ServerState(const AName: string): TMcpServerState;
var
  I: Integer;
begin
  FMu.Acquire;
  try
    for I := 0 to High(FServers) do
      if FServers[I].Name = AName then
        Exit(FServers[I].State);
    Result := mssUnknown;
  finally
    FMu.Release;
  end;
end;

function TMcpStore.ListServers: TMcpServerDefArray;
begin
  FMu.Acquire;
  try
    Result := Copy(FServers, 0, Length(FServers));
  finally
    FMu.Release;
  end;
end;

function TMcpStore.RegisterPrompt(const AServer, AName,
  ADescription: string): Boolean;
var
  I: Integer;
begin
  if (AServer = '') or (AName = '') then
    Exit(False);
  FMu.Acquire;
  try
    for I := 0 to High(FPrompts) do
      if (FPromptOwners[I] = AServer) and (FPrompts[I].Name = AName) then
      begin
        FPrompts[I].Description := ADescription;
        Exit(True);
      end;
    SetLength(FPrompts, Length(FPrompts) + 1);
    SetLength(FPromptOwners, Length(FPromptOwners) + 1);
    FPrompts[High(FPrompts)].Name := AName;
    FPrompts[High(FPrompts)].Description := ADescription;
    FPromptOwners[High(FPromptOwners)] := AServer;
    Result := True;
  finally
    FMu.Release;
  end;
end;

function TMcpStore.ListPrompts: TMcpPromptEntryArray;
begin
  FMu.Acquire;
  try
    Result := Copy(FPrompts, 0, Length(FPrompts));
  finally
    FMu.Release;
  end;
end;

function TMcpStore.Clear: Integer;
begin
  FMu.Acquire;
  try
    Result := Length(FServers);
    SetLength(FServers, 0);
    SetLength(FPrompts, 0);
    SetLength(FPromptOwners, 0);
    SetLength(FInitOwners, 0);
    SetLength(FInitStates, 0);
    SetLength(FGenerations, 0);
    SetLength(FHandshakeOwners, 0);
    SetLength(FHandshakeEps, 0);
    SetLength(FBackoffOwners, 0);
    SetLength(FBackoffAt, 0);
    SetLength(FAuthOwners, 0);
    SetLength(FAuthStates, 0);
    SetLength(FDisabled, 0);
    SetLength(FStash, 0);
    SetLength(FFlight, 0);
    SetLength(FToolOwners, 0);
    SetLength(FServerTools, 0);
  finally
    FMu.Release;
  end;
end;

procedure TMcpStore.SetElicitHandler(AHandler: TMcpElicitHandler);
begin
  FMu.Acquire;
  try
    FElicit := AHandler;
  finally
    FMu.Release;
  end;
end;

function TMcpStore.Elicit(const AServer, AKey,
  APrompt: string): TMcpElicitResult;
var
  LReq: TMcpElicitRequest;
  H: TMcpElicitHandler;
begin
  Result.Value := '';
  Result.Cancelled := True;
  if AKey = '' then
    Exit;
  FMu.Acquire;
  try
    H := FElicit;
  finally
    FMu.Release;
  end;
  if not Assigned(H) then
    Exit;
  LReq.Server := AServer;
  LReq.Key := AKey;
  LReq.Prompt := APrompt;
  Result := H(LReq);
end;

function TMcpStore.InitReset(const AName: string): Boolean;
var
  Idx, I, J: Integer;
begin
  if AName = '' then
    Exit(False);
  FMu.Acquire;
  try
    if not IsKnownLocked(AName) then
      Exit(False);
    Idx := EnsureInitLocked(AName);
    FInitStates[Idx] := misNotStarted;
    J := 0;
    for I := 0 to High(FHandshakeOwners) do
      if FHandshakeOwners[I] <> AName then
      begin
        FHandshakeOwners[J] := FHandshakeOwners[I];
        FHandshakeEps[J] := FHandshakeEps[I];
        Inc(J);
      end;
    SetLength(FHandshakeOwners, J);
    SetLength(FHandshakeEps, J);
    Idx := FindBackoffLocked(AName);
    if Idx >= 0 then
    begin
      FBackoffOwners[Idx] := FBackoffOwners[High(FBackoffOwners)];
      FBackoffAt[Idx] := FBackoffAt[High(FBackoffAt)];
      SetLength(FBackoffOwners, Length(FBackoffOwners) - 1);
      SetLength(FBackoffAt, Length(FBackoffAt) - 1);
    end;
    Result := True;
  finally
    FMu.Release;
  end;
end;

function TMcpStore.InitBegin(const AName: string): Boolean;
var
  Idx: Integer;
begin
  FMu.Acquire;
  try
    if not IsKnownLocked(AName) then
      Exit(False);
    Idx := EnsureInitLocked(AName);
    if not (FInitStates[Idx] in [misNotStarted, misFinished]) then
      Exit(False);
    FInitStates[Idx] := misStarting;
    Inc(FGenerations[Idx]);
    Result := True;
  finally
    FMu.Release;
  end;
end;

function TMcpStore.InitAddHandshake(const AName, AEndpoint: string): Boolean;
var
  Idx, I: Integer;
begin
  if AEndpoint = '' then
    Exit(False);
  FMu.Acquire;
  try
    if not IsKnownLocked(AName) then
      Exit(False);
    Idx := EnsureInitLocked(AName);
    if not (FInitStates[Idx] in [misStarting, misFinished]) then
      Exit(False);
    for I := 0 to High(FHandshakeOwners) do
      if (FHandshakeOwners[I] = AName) and (FHandshakeEps[I] = AEndpoint) then
        Exit(True);
    SetLength(FHandshakeOwners, Length(FHandshakeOwners) + 1);
    SetLength(FHandshakeEps, Length(FHandshakeEps) + 1);
    FHandshakeOwners[High(FHandshakeOwners)] := AName;
    FHandshakeEps[High(FHandshakeEps)] := AEndpoint;
    Result := True;
  finally
    FMu.Release;
  end;
end;

function TMcpStore.InitFinish(const AName: string): Boolean;
var
  Idx: Integer;
begin
  FMu.Acquire;
  try
    if not IsKnownLocked(AName) then
      Exit(False);
    Idx := EnsureInitLocked(AName);
    if FInitStates[Idx] <> misStarting then
      Exit(False);
    FInitStates[Idx] := misFinished;
    Result := True;
  finally
    FMu.Release;
  end;
end;

function TMcpStore.HandshakeCount(const AName: string): Integer;
var
  I: Integer;
begin
  FMu.Acquire;
  try
    Result := 0;
    for I := 0 to High(FHandshakeOwners) do
      if FHandshakeOwners[I] = AName then
        Inc(Result);
  finally
    FMu.Release;
  end;
end;

function TMcpStore.InitComplete(const AName: string): Boolean;
var
  Idx, I, C: Integer;
begin
  FMu.Acquire;
  try
    if not IsKnownLocked(AName) then
      Exit(False);
    Idx := EnsureInitLocked(AName);
    if FInitStates[Idx] <> misFinished then
      Exit(False);
    C := 0;
    for I := 0 to High(FHandshakeOwners) do
      if FHandshakeOwners[I] = AName then
        Inc(C);
    if C = 0 then
      Exit(False);
    FInitStates[Idx] := misComplete;
    Result := True;
  finally
    FMu.Release;
  end;
end;

function TMcpStore.InitState(const AName: string): TMcpInitState;
var
  Idx: Integer;
begin
  FMu.Acquire;
  try
    Idx := FindInitLocked(AName);
    if Idx < 0 then
      Exit(misNotStarted);
    Result := FInitStates[Idx];
  finally
    FMu.Release;
  end;
end;

function TMcpStore.InitGeneration(const AName: string): Integer;
var
  Idx: Integer;
begin
  FMu.Acquire;
  try
    Idx := FindInitLocked(AName);
    if Idx < 0 then
      Exit(0);
    Result := FGenerations[Idx];
  finally
    FMu.Release;
  end;
end;

function TMcpStore.IsReady(const AName: string): Boolean;
begin
  Result := InitState(AName) = misComplete;
end;

function TMcpStore.NoteUnreachable(const AName: string;
  ANowMs: Int64): Boolean;
var
  Idx: Integer;
begin
  if AName = '' then
    Exit(False);
  FMu.Acquire;
  try
    Idx := FindBackoffLocked(AName);
    if Idx < 0 then
    begin
      SetLength(FBackoffOwners, Length(FBackoffOwners) + 1);
      SetLength(FBackoffAt, Length(FBackoffAt) + 1);
      Idx := High(FBackoffOwners);
      FBackoffOwners[Idx] := AName;
    end;
    FBackoffAt[Idx] := ANowMs;
    Result := True;
  finally
    FMu.Release;
  end;
end;

function TMcpStore.CoolingDown(const AName: string; ANowMs: Int64): Boolean;
var
  Idx: Integer;
  Age: Int64;
begin
  FMu.Acquire;
  try
    Idx := FindBackoffLocked(AName);
    if Idx < 0 then
      Exit(False);
    Age := ANowMs - FBackoffAt[Idx];
    if Age < 0 then
      Exit(True);
    if Age >= CODE888_MCP_LEASE_MS then
    begin
      FBackoffOwners[Idx] := FBackoffOwners[High(FBackoffOwners)];
      FBackoffAt[Idx] := FBackoffAt[High(FBackoffAt)];
      SetLength(FBackoffOwners, Length(FBackoffOwners) - 1);
      SetLength(FBackoffAt, Length(FBackoffAt) - 1);
      Exit(False);
    end;
    Result := Age < CODE888_MCP_COOLDOWN_MS;
  finally
    FMu.Release;
  end;
end;

function TMcpStore.OAuthState(const AName: string): TMcpOAuthState;
var
  Idx: Integer;
begin
  FMu.Acquire;
  try
    Idx := FindAuthLocked(AName);
    if Idx < 0 then
      Exit(mosIdle);
    Result := FAuthStates[Idx];
  finally
    FMu.Release;
  end;
end;

function TMcpStore.OAuthAdvance(const AName: string;
  AEvent: TMcpOAuthEvent): Boolean;
var
  Idx: Integer;
  Next: TMcpOAuthState;
begin
  FMu.Acquire;
  try
    if not IsKnownLocked(AName) then
      Exit(False);
    Idx := EnsureAuthLocked(AName);
    if not McpOAuthCan(FAuthStates[Idx], AEvent) then
      Exit(False);
    Next := McpOAuthStep(FAuthStates[Idx], AEvent);
    if (Next = FAuthStates[Idx]) and (AEvent <> moeReset) then
      Exit(False);
    FAuthStates[Idx] := Next;
    Result := True;
  finally
    FMu.Release;
  end;
end;

function TMcpStore.OAuthBegin(const AName: string): Boolean;
begin
  Result := OAuthAdvance(AName, moeBegin);
end;

function TMcpStore.OAuthGotCode(const AName: string): Boolean;
begin
  Result := OAuthAdvance(AName, moeAuthCodeReceived);
end;

function TMcpStore.OAuthTokenOk(const AName: string): Boolean;
begin
  Result := OAuthAdvance(AName, moeTokenGranted);
end;

function TMcpStore.OAuthTokenFail(const AName: string): Boolean;
begin
  Result := OAuthAdvance(AName, moeTokenDenied);
end;

function TMcpStore.OAuthRefresh(const AName: string): Boolean;
begin
  Result := OAuthAdvance(AName, moeRefresh);
end;

function TMcpStore.OAuthReset(const AName: string): Boolean;
var
  Idx: Integer;
begin
  FMu.Acquire;
  try
    if not IsKnownLocked(AName) then
      Exit(False);
    Idx := EnsureAuthLocked(AName);
    FAuthStates[Idx] := mosIdle;
    Result := True;
  finally
    FMu.Release;
  end;
end;

function TMcpStore.DisableTool(const AServer, ATool: string): Boolean;
var
  Q: string;
  I: Integer;
begin
  Q := McpToolName(AServer, ATool);
  if Q = '' then
    Exit(False);
  FMu.Acquire;
  try
    for I := 0 to High(FDisabled) do
      if FDisabled[I] = Q then
        Exit(True);
    SetLength(FDisabled, Length(FDisabled) + 1);
    FDisabled[High(FDisabled)] := Q;
    Result := True;
  finally
    FMu.Release;
  end;
end;

function TMcpStore.EnableTool(const AServer, ATool: string): Boolean;
var
  Q: string;
  I, J: Integer;
begin
  Q := McpToolName(AServer, ATool);
  if Q = '' then
    Exit(False);
  FMu.Acquire;
  try
    for I := 0 to High(FDisabled) do
      if FDisabled[I] = Q then
      begin
        for J := I to High(FDisabled) - 1 do
          FDisabled[J] := FDisabled[J + 1];
        SetLength(FDisabled, Length(FDisabled) - 1);
        Exit(True);
      end;
    Result := True;
  finally
    FMu.Release;
  end;
end;

function TMcpStore.IsDisabled(const AServer, ATool: string): Boolean;
var
  Q: string;
  I, S: Integer;
begin
  Q := McpToolName(AServer, ATool);
  if Q = '' then
    Exit(False);
  FMu.Acquire;
  try
    for S := 0 to High(FServers) do
      if (FServers[S].Name = AServer) and FServers[S].Disabled then
        Exit(True);
    for I := 0 to High(FDisabled) do
      if FDisabled[I] = Q then
        Exit(True);
    Result := False;
  finally
    FMu.Release;
  end;
end;

function TMcpStore.ListDisabled: TStringArray;
begin
  FMu.Acquire;
  try
    Result := Copy(FDisabled, 0, Length(FDisabled));
  finally
    FMu.Release;
  end;
end;

function TMcpStore.ExportDisabled: string;
var
  Snap: TStringArray;
begin
  FMu.Acquire;
  try
    Snap := Copy(FDisabled, 0, Length(FDisabled));
  finally
    FMu.Release;
  end;
  Result := McpEncodeDisabled(Snap);
end;

function TMcpStore.ImportDisabled(const AJson: string): Boolean;
var
  LList: TStringArray;
begin
  if not McpDecodeDisabled(AJson, LList) then
    Exit(False);
  FMu.Acquire;
  try
    FDisabled := Copy(LList, 0, Length(LList));
    Result := True;
  finally
    FMu.Release;
  end;
end;

function TMcpStore.ForgetServer(const AName: string): Boolean;
var
  I, J: Integer;
begin
  if AName = '' then
    Exit(False);
  FMu.Acquire;
  try
    J := 0;
    for I := 0 to High(FServers) do
      if FServers[I].Name <> AName then
      begin
        FServers[J] := FServers[I];
        Inc(J);
      end;
    if J = Length(FServers) then
      Exit(False);
    SetLength(FServers, J);
    ClearToolDirLocked(AName);
    J := 0;
    for I := 0 to High(FInitOwners) do
      if FInitOwners[I] <> AName then
      begin
        FInitOwners[J] := FInitOwners[I];
        FInitStates[J] := FInitStates[I];
        FGenerations[J] := FGenerations[I];
        Inc(J);
      end;
    SetLength(FInitOwners, J);
    SetLength(FInitStates, J);
    SetLength(FGenerations, J);
    J := 0;
    for I := 0 to High(FHandshakeOwners) do
      if FHandshakeOwners[I] <> AName then
      begin
        FHandshakeOwners[J] := FHandshakeOwners[I];
        FHandshakeEps[J] := FHandshakeEps[I];
        Inc(J);
      end;
    SetLength(FHandshakeOwners, J);
    SetLength(FHandshakeEps, J);
    J := 0;
    for I := 0 to High(FBackoffOwners) do
      if FBackoffOwners[I] <> AName then
      begin
        FBackoffOwners[J] := FBackoffOwners[I];
        FBackoffAt[J] := FBackoffAt[I];
        Inc(J);
      end;
    SetLength(FBackoffOwners, J);
    SetLength(FBackoffAt, J);
    J := 0;
    for I := 0 to High(FAuthOwners) do
      if FAuthOwners[I] <> AName then
      begin
        FAuthOwners[J] := FAuthOwners[I];
        FAuthStates[J] := FAuthStates[I];
        Inc(J);
      end;
    SetLength(FAuthOwners, J);
    SetLength(FAuthStates, J);
    J := 0;
    for I := 0 to High(FFlight) do
      if FFlight[I].Owner <> AName then
      begin
        FFlight[J] := FFlight[I];
        Inc(J);
      end;
    SetLength(FFlight, J);
    Result := True;
  finally
    FMu.Release;
  end;
end;

function TMcpStore.StashTools(const ATools: array of string): Boolean;
var
  I: Integer;
begin
  FMu.Acquire;
  try
    SetLength(FStash, Length(ATools));
    for I := 0 to High(ATools) do
      FStash[I] := ATools[I];
    Result := True;
  finally
    FMu.Release;
  end;
end;

function TMcpStore.ListStash: TStringArray;
begin
  FMu.Acquire;
  try
    Result := Copy(FStash, 0, Length(FStash));
  finally
    FMu.Release;
  end;
end;

procedure TMcpStore.ClearStash;
begin
  FMu.Acquire;
  try
    SetLength(FStash, 0);
  finally
    FMu.Release;
  end;
end;

function DisabledFilePath(const ABase: string): string;
begin
  if (ABase = '') then
    Result := ''
  else if ABase[Length(ABase)] = '/' then
    Result := ABase + 'mcp-disabled.json'
  else
    Result := ABase + '/mcp-disabled.json';
end;

function TMcpStore.SaveDisabled(const ABase: string): Boolean;
var
  P, J: string;
  F: IFile;
  B: TBytes;
  I: Integer;
  S: string;
begin
  P := DisabledFilePath(ABase);
  if P = '' then
    Exit(False);
  J := ExportDisabled;
  S := J;
  SetLength(B, Length(S));
  for I := 1 to Length(S) do
    B[I - 1] := Byte(S[I]);
  try
    F := OpenLocked(P, [fmWrite, fmCreate], flkExclusive);
    try
      if Length(B) > 0 then
        F.Write(B[0], Length(B));
      F.Sync;
    finally
      F := nil;
    end;
    try
      Chmod(P, TFilePermission($180));
    except
    end;
    Result := True;
  except
    Result := False;
  end;
end;

function TMcpStore.LoadDisabled(const ABase: string): Boolean;
var
  P, S: string;
begin
  P := DisabledFilePath(ABase);
  if P = '' then
    Exit(False);
  try
    if not TryReadFileText(P, S) then
      Exit(False);
  except
    Exit(False);
  end;
  Result := ImportDisabled(S);
end;

function TMcpStore.TakeSpawnCandidate(const AName: string; ANowMs: Int64;
  out AToken: Int64): Boolean;
var
  I: Integer;
begin
  AToken := 0;
  FMu.Acquire;
  try
    if not IsKnownLocked(AName) then
      Exit(False);
    for I := 0 to High(FFlight) do
      if FFlight[I].Owner = AName then
        Exit(False);
    for I := 0 to High(FBackoffOwners) do
      if FBackoffOwners[I] = AName then
      begin
        if (ANowMs - FBackoffAt[I] < CODE888_MCP_COOLDOWN_MS) and
          (ANowMs >= FBackoffAt[I]) then
          Exit(False);
        Break;
      end;
    AToken := FNextToken;
    Inc(FNextToken);
    SetLength(FFlight, Length(FFlight) + 1);
    FFlight[High(FFlight)].Token := AToken;
    FFlight[High(FFlight)].Owner := AName;
    FFlight[High(FFlight)].StartedMs := ANowMs;
    Result := True;
  finally
    FMu.Release;
  end;
end;

function TMcpStore.ReleaseSpawn(const AName: string; AToken: Int64): Boolean;
var
  I, J: Integer;
begin
  FMu.Acquire;
  try
    for I := 0 to High(FFlight) do
      if (FFlight[I].Owner = AName) and (FFlight[I].Token = AToken) then
      begin
        for J := I to High(FFlight) - 1 do
          FFlight[J] := FFlight[J + 1];
        SetLength(FFlight, Length(FFlight) - 1);
        Exit(True);
      end;
    Result := False;
  finally
    FMu.Release;
  end;
end;

function TMcpStore.PollOnce(ANowMs: Int64): Integer;
var
  I: Integer;
  LName: string;
  Age: Int64;
begin
  Result := 0;
  FMu.Acquire;
  try
    I := 0;
    while I < Length(FBackoffOwners) do
    begin
      Age := ANowMs - FBackoffAt[I];
      if Age >= CODE888_MCP_LEASE_MS then
      begin
        FBackoffOwners[I] := FBackoffOwners[High(FBackoffOwners)];
        FBackoffAt[I] := FBackoffAt[High(FBackoffAt)];
        SetLength(FBackoffOwners, Length(FBackoffOwners) - 1);
        SetLength(FBackoffAt, Length(FBackoffAt) - 1);
        Continue;
      end;
      Inc(I);
    end;
    for I := 0 to High(FServers) do
    begin
      LName := FServers[I].Name;
      if FindBackoffLocked(LName) >= 0 then
        Continue;
      Inc(Result);
    end;
  finally
    FMu.Release;
  end;
end;

function TMcpStore.NoteClosed(const AName: string): Boolean;
var
  Idx, I, J: Integer;
begin
  FMu.Acquire;
  try
    if not IsKnownLocked(AName) then
      Exit(False);
    for I := 0 to High(FServers) do
      if FServers[I].Name = AName then
        FServers[I].State := mssDead;
    Idx := EnsureAuthLocked(AName);
    if FAuthStates[Idx] <> mosIdle then
      FAuthStates[Idx] := mosFailed;
    J := 0;
    for I := 0 to High(FFlight) do
      if FFlight[I].Owner <> AName then
      begin
        FFlight[J] := FFlight[I];
        Inc(J);
      end;
    SetLength(FFlight, J);
    Result := True;
  finally
    FMu.Release;
  end;
end;

var
  GMcpStoreDefault: TMcpStore = nil;

function CreateMcpStore: TMcpStore;
begin
  Result := TMcpStore.Create;
end;

function FreeMcpStore(var AStore: TMcpStore): Boolean;
begin
  if AStore = nil then
    Exit(False);
  if AStore = GMcpStoreDefault then
    GMcpStoreDefault := nil;
  AStore.Free;
  AStore := nil;
  Result := True;
end;

procedure SetMcpStore(AStore: TMcpStore);
begin
  GMcpStoreDefault := AStore;
end;

function GetMcpStore: TMcpStore;
begin
  Result := GMcpStoreDefault;
end;

initialization
  GMcpStoreDefault := TMcpStore.Create;

finalization
  GMcpStoreDefault.Free;
  GMcpStoreDefault := nil;

end.
