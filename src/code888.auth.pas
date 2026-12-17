unit code888.auth;

{**
 * code888.auth — provider credential/login surface (A01).
 *
 * Sources, in explicit-to-implicit order: env key > config key_file > stored
 * API key > stored OAuth access token > builtin (fake/replay). Secrets go
 * through code888.secrets (keyring first, 0600 fallback); token values never
 * enter argv, logs, status text or JSON.
 *
 * The 0.3.0 capability matrix is API-key for anthropic/openai/gemini/grok.
 * Device-code endpoints are exposed as an env seam
 * (CODE888_AUTH_DEVICE_URL/TOKEN_URL/REVOKE_URL/CLIENT_ID/SCOPES) for private
 * gateways and deterministic tests; official device-code providers can flip
 * the matrix without changing the flow.
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  code888.secrets;

type
  TAuthSource = (asNone, asEnv, asKeyFile, asKeyring, asFile, asOAuth, asBuiltin);

  TAuthStatus = record
    Provider: string;      { auth family: anthropic/openai/gemini/grok/fake/replay }
    Source: TAuthSource;
    Scopes: string;        { space/comma-separated, '' when unknown }
    ExpiresAt: Int64;      { Unix seconds; 0 = unknown/no expiry }
    Healthy: Boolean;
    Detail: string;        { safe text; never contains the secret }
  end;
  TAuthStatusArray = array of TAuthStatus;

  TAuthSpec = record
    Family: string;
    DisplayName: string;
    EnvKey: string;        { provider API-key env name }
    Account: string;       { secrets service account, without provider: prefix }
    SupportsApiKey: Boolean;
    SupportsDeviceCode: Boolean;
    DeviceCodeUrl: string;
    TokenUrl: string;
    RevokeUrl: string;
    ClientId: string;
    Scopes: TStringArray;
  end;

  TAuthToken = record
    AccessToken: string;
    RefreshToken: string;
    TokenType: string;
    Scope: string;
    ExpiresAt: Int64;
  end;

  TAuthDeviceCode = record
    DeviceCode: string;
    UserCode: string;
    VerificationUri: string;
    VerificationUriComplete: string;
    ExpiresAt: Int64;
    IntervalSec: Int64;
  end;

  TAuthPollStatus = (apsPending, apsSlowDown, apsSuccess, apsDenied,
    apsExpired, apsError);

  { Injectable POST seam: tests use a canned OAuth server; CLI uses
    AuthDefaultPost (core IHttpClient). AResponse is returned for non-2xx too
    so RFC 8628 authorization_pending/slow_down bodies are visible. }
  TAuthPost = reference to function(const AUrl, AContentType, ABody: string;
    out AResponse, AErr: string): Boolean;

const
  kAuthSchemaVersion = 1;
  kAuthApiPrefix = 'provider:';
  kAuthOAuthPrefix = 'oauth:';
  kAuthPollDefaultSec = 5;
  kAuthExpirySkewSec = 30;

{ Canonical auth family; unknown names return lower-case/trimmed input. }
function AuthFamilyOf(const AName: string): string;
function AuthSpecFor(const AName: string): TAuthSpec;
{ 该 provider 的 API 主机（无 scheme，用于连通性探测）。
  与各 provider 模块的默认 BaseURL 一致，是「用户真正要连的那个主机」的单源：
  探测 1.1.1.1 之类的第三方地址会把「API 可达但 CF DNS 被挡」的网络误判成离线。
  '' = 未知/内置 provider（无需网络）。 }
function AuthApiHost(const AName: string): string;
function AuthKnownFamilies: TStringArray;
function AuthKnownProviders: TStringArray;
function AuthSourceName(ASource: TAuthSource): string;
function AuthPollStatusName(AStatus: TAuthPollStatus): string;

function AuthNowEpoch: Int64;
function AuthTokenHealthy(const AToken: TAuthToken): Boolean;

{ Storage/status. ASecrets is caller-owned and injectable (tests use the
  memory keyring backend). AKeyFile is the config provider.key_file path
  (openai family only); '' = not configured. }
function AuthStoreApiKey(const ASecrets: TSecrets; const AProvider,
  AKey: string; out AStatus: TAuthStatus; out AErr: string): Boolean;
function AuthDeleteProvider(const ASecrets: TSecrets; const AProvider: string;
  out AErr: string): Boolean;
function AuthLoadToken(const ASecrets: TSecrets; const AProvider: string;
  out AToken: TAuthToken; out ASource: TAuthSource; out AErr: string): Boolean;
function AuthStoreToken(const ASecrets: TSecrets; const AProvider: string;
  const AToken: TAuthToken; out AErr: string): Boolean;
function AuthStatusFor(const ASecrets: TSecrets; const AProvider,
  AKeyFile: string): TAuthStatus;
function AuthStatusAll(const ASecrets: TSecrets;
  const AKeyFile: string): TAuthStatusArray;
function AuthStatusJson(const AStatuses: TAuthStatusArray): string;
function AuthStatusText(const AStatus: TAuthStatus): string;

{ Provider assembly fallback: env-name → stored API key, then healthy OAuth
  access token. Cached until AuthInvalidateStoredCache (login/logout calls it). }
function StoredProviderKey(const AEnvName: string): string;
procedure AuthInvalidateStoredCache;

{ Token/device-code JSON codecs (public for tests and CLI diagnostics). }
function AuthTokenToJson(const AToken: TAuthToken): string;
function AuthTokenFromJson(const AJson: string; out AToken: TAuthToken;
  out AErr: string): Boolean;
function AuthDeviceCodeFromJson(const AJson: string;
  out ACode: TAuthDeviceCode; out AErr: string): Boolean;

{ RFC 8628 device flow (POST-only, no browser dependency). }
type
  TAuthDeviceFlow = class
  private
    FSpec: TAuthSpec;
    FPost: TAuthPost;
    function PostForm(const AUrl, ABody: string; out AResponse,
      AErr: string): Boolean;
    function ParseTokenResponse(const AResponse: string; out AToken: TAuthToken;
      out AStatus: TAuthPollStatus; out AErr: string): Boolean;
  public
    constructor Create(const ASpec: TAuthSpec; const APost: TAuthPost);
    function BeginDeviceCode(out ACode: TAuthDeviceCode;
      out AErr: string): Boolean;
    function PollToken(const ACode: TAuthDeviceCode; out AToken: TAuthToken;
      out AStatus: TAuthPollStatus; out AErr: string): Boolean;
    function Refresh(const AToken: TAuthToken; out ANew: TAuthToken;
      out AErr: string): Boolean;
    function Validate(const AToken: TAuthToken): Boolean;
    function Revoke(const AToken: TAuthToken; out AErr: string): Boolean;
  end;
  TAuthProvider = TAuthDeviceFlow;

function AuthDefaultPost(const AUrl, AContentType, ABody: string;
  out AResponse, AErr: string): Boolean;
function AuthDeviceFlowFor(const AProvider: string;
  const APost: TAuthPost = nil): TAuthDeviceFlow;

implementation

uses
  nextpas.core.exception,
  nextpas.core.http.base,
  nextpas.core.http.headers,
  nextpas.core.http.intf,
  nextpas.core.http.client,
  nextpas.core.http.client.helpers,
  nextpas.core.http.message,
  nextpas.core.json,
  nextpas.core.json.types,
  nextpas.core.json.value,
  nextpas.core.json.builder,
  nextpas.core.os.env,
  nextpas.core.text.conv,
  nextpas.core.time.offsetdatetime,
  code888.provider.model;

const
  kAuthFamilies: array[0..5] of string =
    ('anthropic', 'openai', 'gemini', 'grok', 'fake', 'replay');
  kStoredCacheN = 4;
  kStoredEnvNames: array[0..3] of string = (
    'CODE888_CLAUDE_API_KEY', 'CODE888_OPENAI_API_KEY',
    'CODE888_GEMINI_API_KEY', 'CODE888_GROK_API_KEY');
  kStoredFamilies: array[0..3] of string =
    ('anthropic', 'openai', 'gemini', 'grok');

var
  GStoredCacheValid: array[0..kStoredCacheN - 1] of Boolean;
  GStoredCacheValue: array[0..kStoredCacheN - 1] of string;

function AuthFamilyOf(const AName: string): string;
var
  L: string;
begin
  L := CanonicalProviderFamily(AName);
  if (L = 'openai_compat') or (L = 'openai_responses') then
    Exit('openai');
  Result := L;
end;

function AuthApiHost(const AName: string): string;
var
  LFamily: string;
begin
  LFamily := AuthFamilyOf(AName);
  if LFamily = 'anthropic' then
    Exit('api.anthropic.com');
  if LFamily = 'openai' then
    Exit('api.openai.com');
  if LFamily = 'gemini' then
    Exit('generativelanguage.googleapis.com');
  if LFamily = 'grok' then
    Exit('api.x.ai');
  Result := '';
end;

function StrArrayOf(const AValues: array of string): TStringArray;
var
  I: Integer;
begin
  Result := nil;
  SetLength(Result, Length(AValues));
  for I := 0 to High(AValues) do
    Result[I] := AValues[I];
end;

function BaseSpec(const AFamily, ADisplay, AEnvKey: string;
  ASupportsApiKey, ASupportsDeviceCode: Boolean): TAuthSpec;
begin
  Result := Default(TAuthSpec);
  Result.Family := AFamily;
  Result.DisplayName := ADisplay;
  Result.EnvKey := AEnvKey;
  Result.Account := AFamily;
  Result.SupportsApiKey := ASupportsApiKey;
  Result.SupportsDeviceCode := ASupportsDeviceCode;
  Result.Scopes := nil;
end;

function SplitScopes(const AText: string): TStringArray;
var
  I, N: Integer;
  C: Char;
  Cur: string;
begin
  Result := nil;
  Cur := '';
  N := 0;
  for I := 1 to Length(AText) + 1 do
  begin
    if I <= Length(AText) then
      C := AText[I]
    else
      C := ' ';
    if (C = ' ') or (C = ',') or (C = #9) then
    begin
      if Cur <> '' then
      begin
        SetLength(Result, N + 1);
        Result[N] := Cur;
        Inc(N);
        Cur := '';
      end;
    end
    else
      Cur := Cur + C;
  end;
end;

function AuthSpecFor(const AName: string): TAuthSpec;
var
  LFamily, LDevice, LToken, LRevoke, LClient, LScopes: string;
begin
  LFamily := AuthFamilyOf(AName);
  if LFamily = 'anthropic' then
    Result := BaseSpec('anthropic', 'Anthropic', 'CODE888_CLAUDE_API_KEY',
      True, False)
  else if LFamily = 'openai' then
    Result := BaseSpec('openai', 'OpenAI', 'CODE888_OPENAI_API_KEY',
      True, False)
  else if LFamily = 'gemini' then
    Result := BaseSpec('gemini', 'Gemini', 'CODE888_GEMINI_API_KEY',
      True, False)
  else if LFamily = 'grok' then
    Result := BaseSpec('grok', 'Grok', 'CODE888_GROK_API_KEY',
      True, False)
  else if LFamily = 'fake' then
    Result := BaseSpec('fake', 'Fake (builtin)', '', False, False)
  else if LFamily = 'replay' then
    Result := BaseSpec('replay', 'Replay (builtin)', '', False, False)
  else
  begin
    Result := Default(TAuthSpec);
    Result.Family := LFamily;
    Result.DisplayName := AName;
    Exit;
  end;
  { Private-gateway/test seam: endpoints opt-in only. }
  LDevice := Trim(GetEnv('CODE888_AUTH_DEVICE_URL'));
  if LDevice <> '' then
  begin
    LToken := Trim(GetEnv('CODE888_AUTH_TOKEN_URL'));
    LRevoke := Trim(GetEnv('CODE888_AUTH_REVOKE_URL'));
    LClient := Trim(GetEnv('CODE888_AUTH_CLIENT_ID'));
    LScopes := Trim(GetEnv('CODE888_AUTH_SCOPES'));
    Result.SupportsDeviceCode := (LToken <> '') and (LClient <> '');
    Result.DeviceCodeUrl := LDevice;
    Result.TokenUrl := LToken;
    Result.RevokeUrl := LRevoke;
    Result.ClientId := LClient;
    Result.Scopes := SplitScopes(LScopes);
  end;
end;

function AuthKnownFamilies: TStringArray;
begin
  Result := StrArrayOf(['anthropic', 'openai', 'gemini', 'grok', 'fake', 'replay']);
end;

function AuthKnownProviders: TStringArray;
begin
  Result := StrArrayOf(['anthropic', 'openai_compat', 'openai_responses',
    'gemini', 'grok', 'fake', 'replay']);
end;

function AuthSourceName(ASource: TAuthSource): string;
begin
  case ASource of
    asNone: Result := 'none';
    asEnv: Result := 'env';
    asKeyFile: Result := 'key_file';
    asKeyring: Result := 'keyring';
    asFile: Result := 'file';
    asOAuth: Result := 'oauth';
    asBuiltin: Result := 'builtin';
  end;
end;

function AuthPollStatusName(AStatus: TAuthPollStatus): string;
begin
  case AStatus of
    apsPending: Result := 'authorization_pending';
    apsSlowDown: Result := 'slow_down';
    apsSuccess: Result := 'success';
    apsDenied: Result := 'access_denied';
    apsExpired: Result := 'expired_token';
    apsError: Result := 'error';
  end;
end;

function AuthNowEpoch: Int64;
begin
  Result := TOffsetDateTime.NowUtc.ToUnixSeconds;
end;

function AuthTokenHealthy(const AToken: TAuthToken): Boolean;
begin
  Result := (AToken.AccessToken <> '') and
    ((AToken.ExpiresAt = 0) or
     (AToken.ExpiresAt > AuthNowEpoch + kAuthExpirySkewSec));
end;

function JsonStr(const ARoot: TJsonValue; const AKey: string): string;
begin
  Result := ARoot.Get(AKey).AsStr.ToString;
end;

function JsonInt(const ARoot: TJsonValue; const AKey: string): Int64;
begin
  if not ARoot.Get(AKey).TryAsInt(Result) then
    Result := 0;
end;

function AuthTokenToJson(const AToken: TAuthToken): string;
var
  B: IJsonBuilder;
begin
  B := JsonBuilder;
  B.BeginObject;
  B.StrField('access_token', AToken.AccessToken);
  B.StrField('refresh_token', AToken.RefreshToken);
  B.StrField('token_type', AToken.TokenType);
  B.StrField('scope', AToken.Scope);
  B.Key('expires_at');
  B.Int(AToken.ExpiresAt);
  B.EndObject;
  Result := B.ToString;
end;

function AuthTokenFromJson(const AJson: string; out AToken: TAuthToken;
  out AErr: string): Boolean;
var
  Doc: IJsonDocument;
  Root: TJsonValue;
  LExpires: Int64;
begin
  AToken := Default(TAuthToken);
  AErr := '';
  try
    Doc := JsonParse(AJson);
  except
    AErr := 'auth: token JSON parse failed';
    Exit(False);
  end;
  if Doc.HasError then
  begin
    AErr := 'auth: token JSON parse failed';
    Exit(False);
  end;
  Root := Doc.Root;
  if not Root.IsObject then
  begin
    AErr := 'auth: token JSON root is not an object';
    Exit(False);
  end;
  AToken.AccessToken := JsonStr(Root, 'access_token');
  AToken.RefreshToken := JsonStr(Root, 'refresh_token');
  AToken.TokenType := JsonStr(Root, 'token_type');
  AToken.Scope := JsonStr(Root, 'scope');
  LExpires := JsonInt(Root, 'expires_at');
  AToken.ExpiresAt := LExpires;
  if AToken.AccessToken = '' then
  begin
    AErr := 'auth: token JSON has no access_token';
    Exit(False);
  end;
  Result := True;
end;

function AuthDeviceCodeFromJson(const AJson: string;
  out ACode: TAuthDeviceCode; out AErr: string): Boolean;
var
  Doc: IJsonDocument;
  Root: TJsonValue;
  LInterval, LExpires: Int64;
begin
  ACode := Default(TAuthDeviceCode);
  AErr := '';
  try
    Doc := JsonParse(AJson);
  except
    AErr := 'auth: device JSON parse failed';
    Exit(False);
  end;
  if Doc.HasError then
  begin
    AErr := 'auth: device JSON parse failed';
    Exit(False);
  end;
  Root := Doc.Root;
  if not Root.IsObject then
  begin
    AErr := 'auth: device JSON root is not an object';
    Exit(False);
  end;
  ACode.DeviceCode := JsonStr(Root, 'device_code');
  ACode.UserCode := JsonStr(Root, 'user_code');
  ACode.VerificationUri := JsonStr(Root, 'verification_uri');
  ACode.VerificationUriComplete := JsonStr(Root, 'verification_uri_complete');
  LInterval := JsonInt(Root, 'interval');
  LExpires := JsonInt(Root, 'expires_in');
  if LInterval <= 0 then
    LInterval := kAuthPollDefaultSec;
  ACode.IntervalSec := LInterval;
  if LExpires > 0 then
    ACode.ExpiresAt := AuthNowEpoch + LExpires;
  if (ACode.DeviceCode = '') or (ACode.UserCode = '') then
  begin
    AErr := 'auth: device JSON missing device_code/user_code';
    Exit(False);
  end;
  Result := True;
end;

function FormField(const AName, AValue: string): string;
begin
  Result := AName + '=' + AValue;
end;

function JoinScopes(const AScopes: TStringArray): string;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to High(AScopes) do
  begin
    if I > 0 then
      Result := Result + ' ';
    Result := Result + AScopes[I];
  end;
end;

function BoolText(const AValue: Boolean): string;
begin
  if AValue then
    Result := 'true'
  else
    Result := 'false';
end;

function AuthLoadToken(const ASecrets: TSecrets; const AProvider: string;
  out AToken: TAuthToken; out ASource: TAuthSource; out AErr: string): Boolean;
var
  LFamily: string;
  LOut: TSecretOutcome;
begin
  AToken := Default(TAuthToken);
  ASource := asNone;
  AErr := '';
  LFamily := AuthFamilyOf(AProvider);
  if (LFamily = '') or (ASecrets = nil) then
  begin
    AErr := 'auth: unknown provider or nil secrets';
    Exit(False);
  end;
  LOut := ASecrets.Load(kAuthOAuthPrefix + LFamily);
  if LOut.Error <> '' then
  begin
    AErr := LOut.Error;
    Exit(False);
  end;
  if not LOut.Found then
    Exit(False);
  if LOut.Origin = soKeyring then
    ASource := asKeyring
  else if LOut.Origin = soFile then
    ASource := asFile
  else
    ASource := asOAuth;
  if not AuthTokenFromJson(LOut.Secret, AToken, AErr) then
    Exit(False);
  Result := True;
end;

function AuthStoreToken(const ASecrets: TSecrets; const AProvider: string;
  const AToken: TAuthToken; out AErr: string): Boolean;
var
  LOut: TSecretOutcome;
  LFamily: string;
begin
  AErr := '';
  LFamily := AuthFamilyOf(AProvider);
  if (LFamily = '') or (ASecrets = nil) then
  begin
    AErr := 'auth: unknown provider or nil secrets';
    Exit(False);
  end;
  if (AToken.AccessToken = '') then
  begin
    AErr := 'auth: token has no access_token';
    Exit(False);
  end;
  LOut := ASecrets.Store(kAuthOAuthPrefix + LFamily,
    AuthTokenToJson(AToken));
  if LOut.Error <> '' then
  begin
    AErr := LOut.Error;
    Exit(False);
  end;
  AuthInvalidateStoredCache;
  Result := True;
end;

function AuthStoreApiKey(const ASecrets: TSecrets; const AProvider,
  AKey: string; out AStatus: TAuthStatus; out AErr: string): Boolean;
var
  LSpec: TAuthSpec;
  LOut: TSecretOutcome;
begin
  AStatus := Default(TAuthStatus);
  AErr := '';
  LSpec := AuthSpecFor(AProvider);
  if not LSpec.SupportsApiKey then
  begin
    AErr := 'auth: provider does not support API key login: ' + AProvider;
    Exit(False);
  end;
  if AKey = '' then
  begin
    AErr := 'auth: API key is empty';
    Exit(False);
  end;
  LOut := ASecrets.Store(kAuthApiPrefix + LSpec.Family, AKey);
  if LOut.Error <> '' then
  begin
    AErr := LOut.Error;
    Exit(False);
  end;
  AuthInvalidateStoredCache;
  AStatus.Provider := LSpec.Family;
  AStatus.Source := asKeyring;
  if LOut.Origin = soFile then
    AStatus.Source := asFile;
  AStatus.Healthy := True;
  AStatus.Detail := LOut.Warning;
  Result := True;
end;

function AuthDeleteProvider(const ASecrets: TSecrets; const AProvider: string;
  out AErr: string): Boolean;
var
  LFamily: string;
  LOut: TSecretOutcome;
begin
  AErr := '';
  LFamily := AuthFamilyOf(AProvider);
  if LFamily = '' then
  begin
    AErr := 'auth: unknown provider: ' + AProvider;
    Exit(False);
  end;
  LOut := ASecrets.Delete(kAuthApiPrefix + LFamily);
  if LOut.Error <> '' then
  begin
    AErr := LOut.Error;
    Exit(False);
  end;
  LOut := ASecrets.Delete(kAuthOAuthPrefix + LFamily);
  if LOut.Error <> '' then
  begin
    AErr := LOut.Error;
    Exit(False);
  end;
  AuthInvalidateStoredCache;
  Result := True;
end;

function AuthStatusFor(const ASecrets: TSecrets; const AProvider,
  AKeyFile: string): TAuthStatus;
var
  LSpec: TAuthSpec;
  LOut: TSecretOutcome;
  LToken: TAuthToken;
  LTokenSource: TAuthSource;
  LKey, LErr: string;
  LFileOK: Boolean;
begin
  Result := Default(TAuthStatus);
  LSpec := AuthSpecFor(AProvider);
  Result.Provider := LSpec.Family;
  Result.Source := asNone;
  Result.Healthy := False;
  if LSpec.Family = 'fake' then
  begin
    Result.Source := asBuiltin;
    Result.Healthy := True;
    Result.Detail := 'builtin fake provider';
    Exit;
  end;
  if LSpec.Family = 'replay' then
  begin
    Result.Source := asBuiltin;
    Result.Healthy := True;
    Result.Detail := 'builtin replay provider';
    Exit;
  end;
  if (LSpec.Family = '') or (not LSpec.SupportsApiKey) then
  begin
    Result.Detail := 'unknown provider';
    Exit;
  end;
  if (AKeyFile <> '') and (LSpec.Family = 'openai') then
  begin
    LFileOK := SecretFileReadChecked(AKeyFile, 'auth: key_file', LKey, LErr);
    if LFileOK then
    begin
      Result.Source := asKeyFile;
      Result.Healthy := True;
      Result.Detail := 'config provider.key_file';
      Exit;
    end;
    if LErr <> '' then
    begin
      Result.Source := asKeyFile;
      Result.Healthy := False;
      Result.Detail := LErr;
      Exit;
    end;
  end;
  if GetEnv(LSpec.EnvKey) <> '' then
  begin
    Result.Source := asEnv;
    Result.Healthy := True;
    Result.Detail := LSpec.EnvKey;
    Exit;
  end;
  if ASecrets = nil then
  begin
    Result.Detail := 'secrets store unavailable';
    Exit;
  end;
  LOut := ASecrets.Load(kAuthApiPrefix + LSpec.Family);
  if LOut.Error <> '' then
  begin
    Result.Healthy := False;
    Result.Detail := LOut.Error;
    Exit;
  end;
  if LOut.Found then
  begin
    Result.Source := asFile;
    if LOut.Origin = soKeyring then
      Result.Source := asKeyring;
    Result.Healthy := True;
    Result.Detail := '';
    if LOut.Warning <> '' then
      Result.Detail := LOut.Warning;
    Exit;
  end;
  if AuthLoadToken(ASecrets, LSpec.Family, LToken, LTokenSource, LErr) then
  begin
    Result.Source := asOAuth;
    Result.Scopes := LToken.Scope;
    Result.ExpiresAt := LToken.ExpiresAt;
    Result.Healthy := AuthTokenHealthy(LToken);
    Result.Detail := 'oauth token via ' + AuthSourceName(LTokenSource);
    if not Result.Healthy then
      Result.Detail := 'oauth token expired; run login again';
    Exit;
  end;
  Result.Source := asNone;
  Result.Detail := 'not logged in; set ' + LSpec.EnvKey + ' or run login';
end;

function AuthStatusAll(const ASecrets: TSecrets;
  const AKeyFile: string): TAuthStatusArray;
var
  I: Integer;
begin
  Result := nil;
  SetLength(Result, Length(kAuthFamilies));
  for I := 0 to High(kAuthFamilies) do
    Result[I] := AuthStatusFor(ASecrets, kAuthFamilies[I], AKeyFile);
end;

function AuthStatusJson(const AStatuses: TAuthStatusArray): string;
var
  B: IJsonBuilder;
  I: Integer;
  LScopes: TStringArray;
  J: Integer;
begin
  B := JsonBuilder;
  B.BeginObject;
  B.Key('schema_version');
  B.Int(kAuthSchemaVersion);
  B.Key('providers');
  B.BeginArray;
  for I := 0 to High(AStatuses) do
  begin
    B.BeginObject;
    B.StrField('provider', AStatuses[I].Provider);
    B.StrField('source', AuthSourceName(AStatuses[I].Source));
    B.Key('scopes');
    B.BeginArray;
    LScopes := SplitScopes(AStatuses[I].Scopes);
    for J := 0 to High(LScopes) do
      B.Str(LScopes[J]);
    B.EndArray;
    B.Key('expires_at');
    B.Int(AStatuses[I].ExpiresAt);
    B.Key('healthy');
    B.Bool(AStatuses[I].Healthy);
    B.StrField('detail', AStatuses[I].Detail);
    B.EndObject;
  end;
  B.EndArray;
  B.EndObject;
  Result := B.ToString;
end;

function AuthStatusText(const AStatus: TAuthStatus): string;
begin
  Result := 'provider=' + AStatus.Provider +
    ' source=' + AuthSourceName(AStatus.Source) +
    ' healthy=' + BoolText(AStatus.Healthy);
  if AStatus.Scopes <> '' then
    Result := Result + ' scopes=' + AStatus.Scopes;
  if AStatus.ExpiresAt > 0 then
    Result := Result + ' expires_at=' + IntToStr(AStatus.ExpiresAt);
  if AStatus.Detail <> '' then
    Result := Result + ' detail=' + AStatus.Detail;
end;

function StoredProviderKey(const AEnvName: string): string;
var
  I, J: Integer;
  LOut: TSecretOutcome;
  LToken: TAuthToken;
  LSource: TAuthSource;
  LErr: string;
  LSec: TSecrets;
begin
  Result := '';
  J := -1;
  for I := 0 to kStoredCacheN - 1 do
    if kStoredEnvNames[I] = AEnvName then
      J := I;
  if J < 0 then
    Exit;
  if GStoredCacheValid[J] then
    Exit(GStoredCacheValue[J]);
  LSec := TSecrets.Create('');
  try
    LOut := LSec.Load(kAuthApiPrefix + kStoredFamilies[J]);
    if LOut.Found and (LOut.Secret <> '') then
      Result := LOut.Secret
    else if AuthLoadToken(LSec, kStoredFamilies[J], LToken, LSource, LErr) and
      AuthTokenHealthy(LToken) then
      Result := LToken.AccessToken;
  finally
    LSec.Free;
  end;
  GStoredCacheValue[J] := Result;
  GStoredCacheValid[J] := True;
end;

procedure AuthInvalidateStoredCache;
var
  I: Integer;
begin
  for I := 0 to kStoredCacheN - 1 do
  begin
    GStoredCacheValid[I] := False;
    GStoredCacheValue[I] := '';
  end;
end;

constructor TAuthDeviceFlow.Create(const ASpec: TAuthSpec; const APost: TAuthPost);
begin
  inherited Create;
  FSpec := ASpec;
  if Assigned(APost) then
    FPost := APost
  else
    FPost := @AuthDefaultPost;
end;

function TAuthDeviceFlow.PostForm(const AUrl, ABody: string;
  out AResponse, AErr: string): Boolean;
begin
  Result := FPost(AUrl, 'application/x-www-form-urlencoded', ABody,
    AResponse, AErr);
end;

function TAuthDeviceFlow.BeginDeviceCode(out ACode: TAuthDeviceCode;
  out AErr: string): Boolean;
var
  LBody, LResp: string;
begin
  ACode := Default(TAuthDeviceCode);
  AErr := '';
  if (not FSpec.SupportsDeviceCode) or (FSpec.DeviceCodeUrl = '') or
    (FSpec.ClientId = '') then
  begin
    AErr := 'auth: provider does not support device code';
    Exit(False);
  end;
  LBody := FormField('client_id', FSpec.ClientId);
  if Length(FSpec.Scopes) > 0 then
    LBody := LBody + '&' + FormField('scope', JoinScopes(FSpec.Scopes));
  if not PostForm(FSpec.DeviceCodeUrl, LBody, LResp, AErr) then
    Exit(False);
  if not AuthDeviceCodeFromJson(LResp, ACode, AErr) then
    Exit(False);
  Result := True;
end;

function TAuthDeviceFlow.ParseTokenResponse(const AResponse: string;
  out AToken: TAuthToken; out AStatus: TAuthPollStatus;
  out AErr: string): Boolean;
var
  Doc: IJsonDocument;
  Root: TJsonValue;
  LErrCode, LAccess, LRefresh, LScope, LTokenType: string;
  LExpires: Int64;
begin
  AToken := Default(TAuthToken);
  AStatus := apsError;
  AErr := '';
  try
    Doc := JsonParse(AResponse);
  except
    AErr := 'auth: token response parse failed';
    Exit(False);
  end;
  if Doc.HasError then
  begin
    AErr := 'auth: token response parse failed';
    Exit(False);
  end;
  Root := Doc.Root;
  if not Root.IsObject then
  begin
    AErr := 'auth: token response root is not an object';
    Exit(False);
  end;
  LAccess := JsonStr(Root, 'access_token');
  if LAccess <> '' then
  begin
    AToken.AccessToken := LAccess;
    AToken.RefreshToken := JsonStr(Root, 'refresh_token');
    AToken.TokenType := JsonStr(Root, 'token_type');
    AToken.Scope := JsonStr(Root, 'scope');
    LExpires := JsonInt(Root, 'expires_in');
    if LExpires > 0 then
      AToken.ExpiresAt := AuthNowEpoch + LExpires;
    AStatus := apsSuccess;
    Exit(True);
  end;
  LErrCode := JsonStr(Root, 'error');
  if LErrCode = 'authorization_pending' then
    AStatus := apsPending
  else if LErrCode = 'slow_down' then
    AStatus := apsSlowDown
  else if LErrCode = 'access_denied' then
    AStatus := apsDenied
  else if LErrCode = 'expired_token' then
    AStatus := apsExpired
  else
  begin
    AStatus := apsError;
    AErr := 'auth: token endpoint error';
    if LErrCode <> '' then
      AErr := AErr + ': ' + LErrCode;
    Exit(False);
  end;
  Result := True;
end;

function TAuthDeviceFlow.PollToken(const ACode: TAuthDeviceCode;
  out AToken: TAuthToken; out AStatus: TAuthPollStatus;
  out AErr: string): Boolean;
var
  LBody, LResp: string;
begin
  AToken := Default(TAuthToken);
  AStatus := apsError;
  AErr := '';
  if (ACode.DeviceCode = '') or (FSpec.TokenUrl = '') then
  begin
    AErr := 'auth: poll requires device_code and token_url';
    Exit(False);
  end;
  LBody := FormField('grant_type',
    'urn:ietf:params:oauth:grant-type:device_code') +
    '&' + FormField('device_code', ACode.DeviceCode) +
    '&' + FormField('client_id', FSpec.ClientId);
  if not PostForm(FSpec.TokenUrl, LBody, LResp, AErr) then
    Exit(False);
  Result := ParseTokenResponse(LResp, AToken, AStatus, AErr);
end;

function TAuthDeviceFlow.Refresh(const AToken: TAuthToken;
  out ANew: TAuthToken; out AErr: string): Boolean;
var
  LBody, LResp: string;
  LStatus: TAuthPollStatus;
begin
  ANew := Default(TAuthToken);
  AErr := '';
  if (AToken.RefreshToken = '') or (FSpec.TokenUrl = '') then
  begin
    AErr := 'auth: refresh requires refresh_token and token_url';
    Exit(False);
  end;
  LBody := FormField('grant_type', 'refresh_token') +
    '&' + FormField('refresh_token', AToken.RefreshToken) +
    '&' + FormField('client_id', FSpec.ClientId);
  if not PostForm(FSpec.TokenUrl, LBody, LResp, AErr) then
    Exit(False);
  Result := ParseTokenResponse(LResp, ANew, LStatus, AErr);
  if Result and (LStatus <> apsSuccess) then
  begin
    AErr := 'auth: refresh rejected (' + AuthPollStatusName(LStatus) + ')';
    Result := False;
  end;
end;

function TAuthDeviceFlow.Validate(const AToken: TAuthToken): Boolean;
begin
  Result := AuthTokenHealthy(AToken);
end;

function TAuthDeviceFlow.Revoke(const AToken: TAuthToken;
  out AErr: string): Boolean;
var
  LUrl, LBody, LResp: string;
begin
  AErr := '';
  LUrl := FSpec.RevokeUrl;
  if LUrl = '' then
  begin
    AErr := 'auth: provider has no revoke endpoint';
    Exit(False);
  end;
  if AToken.AccessToken = '' then
  begin
    AErr := 'auth: revoke requires access_token';
    Exit(False);
  end;
  LBody := FormField('token', AToken.AccessToken) + '&' +
    FormField('token_type_hint', 'access_token');
  Result := PostForm(LUrl, LBody, LResp, AErr);
end;

function AuthDefaultPost(const AUrl, AContentType, ABody: string;
  out AResponse, AErr: string): Boolean;
var
  LClient: IHttpClient;
  LReq: IHttpRequest;
  LResp: IHttpResponse;
begin
  AResponse := '';
  AErr := '';
  try
    LClient := NewHttpClient.WithTimeout(15000);
    LReq := THttpRequestBuilder.Create(hmPost, AUrl)
      .ContentType(AContentType).Body(ABody).Build;
    LResp := LClient.Send(LReq);
    try
      AResponse := HttpReadResponseBodyString(LResp);
    finally
      HttpReleaseResponseBody(LResp);
    end;
    Result := True;
  except
    on E: Exception do
    begin
      AErr := 'auth: HTTP POST failed';
      Exit(False);
    end;
  end;
end;

function AuthDeviceFlowFor(const AProvider: string;
  const APost: TAuthPost): TAuthDeviceFlow;
begin
  Result := TAuthDeviceFlow.Create(AuthSpecFor(AProvider), APost);
end;

end.
