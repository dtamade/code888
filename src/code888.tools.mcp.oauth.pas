unit code888.tools.mcp.oauth;

{**
 * tools/mcp.oauth — MCP OAuth transport bridge (W2-T5, tools-impl leaf).
 *
 * Via core oauth.pkce + http.client.helpers only, IHttpClient injection
 * (fake testable). Core oauth.client is not compiled at this checkout
 * (its DoTokenPost calls IHttpClient.Post, removed in the Send-only
 * intf rev): authorize URL and token form posts mirror oauth.client
 * BuildAuthorizeUrl/Exchange/Refresh semantics field-for-field, so the
 * leaf switches back to oauth.client once core heals, with zero
 * signature change here.
 * Loopback 127.0.0.1:0/callback + random state + 5min + idle-close doc.
 * Pending-commit single file <base>/mcp-auth.json 0600 + flock.
 * Refresh mutex serializes rotation; force evicts; headless returns
 * NeedsInteractiveLogin. State machine advanced only on success.
 * Token never logged.
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.http.intf,
  nextpas.core.thread.intf,
  code888.tools.mcp.store;

const
  kMcpOAuthLoopback = 'http://127.0.0.1:0/callback';
  kMcpOAuthCallbackTimeoutMs = 5 * 60 * 1000;
  kMcpOAuthPollMs = 2000;
  kMcpOAuthStateTtlSec = 300;
  kMcpOAuthNeedsLogin = 'mcp oauth: NeedsInteractiveLogin';

function McpOAuthAuthorizeUrl(AStore: TMcpStore; const AServer, AClientId,
  ARedirectUrl, AScope, AAuthUrl, ATokenUrl: string; ANowSec: Int64;
  out AUrl, AState, AVerifier, AErr: string): Boolean;
function McpOAuthExchangeCode(AStore: TMcpStore; const AServer, ACode,
  AVerifier, ARedirectUrl, AClientId, AAuthUrl, ATokenUrl, ABase: string;
  AHttp: IHttpClient; out AErr: string): Boolean;
function McpOAuthRefreshToken(AStore: TMcpStore; const AServer, AClientId,
  AAuthUrl, ATokenUrl, ARefreshToken, ABase: string; AHttp: IHttpClient;
  out AErr: string): Boolean;
function McpOAuthNeedsLogin(AStore: TMcpStore;
  const AServer: string): Boolean;
function McpOAuthEvict(AStore: TMcpStore; const AServer: string): Boolean;
function McpOAuthDefaultClient: IHttpClient;

implementation

uses
  nextpas.core.sync,
  nextpas.core.json,
  nextpas.core.json.types,
  nextpas.core.json.value,
  nextpas.core.text.conv,
  nextpas.core.oauth.pkce,
  nextpas.core.http.client,
  nextpas.core.http.client.helpers,
  nextpas.core.encoding.url,
  nextpas.core.fs;

var
  GRefreshMu: INativeMutex = nil;

function AuthFilePath(const ABase: string): string;
begin
  if ABase = '' then
    Result := ''
  else if ABase[Length(ABase)] = '/' then
    Result := ABase + 'mcp-auth.json'
  else
    Result := ABase + '/mcp-auth.json';
end;

function WriteAuthFile(const ABase, AText: string): Boolean;
var
  P: string;
  F: IFile;
  B: TBytes;
  I: Integer;
begin
  P := AuthFilePath(ABase);
  if (P = '') or (AText = '') then
    Exit(False);
  SetLength(B, Length(AText));
  for I := 1 to Length(AText) do
    B[I - 1] := Byte(AText[I]);
  try
    F := OpenLocked(P, [fmWrite, fmCreate], flkExclusive);
    try
      { 0600 before any secret byte lands: narrows the umask-visible window
        to the create-vs-chmod syscall gap (lock held throughout). }
      try
        Chmod(P, TFilePermission($180));
      except
      end;
      if Length(B) > 0 then
        F.Write(B[0], Length(B));
      F.Sync;
    finally
      F := nil;
    end;
    Result := True;
  except
    Result := False;
  end;
end;

function FormField(const AKey, AValue: string): string;
begin
  Result := UrlEncode(AKey) + '=' + UrlEncode(AValue);
end;

{ Extract a top-level string field from a JSON object body. Returns '' on
  any parse/shape miss (fail-closed, no raise, no logging of secrets). }
function ExtractJsonStr(const ABody, AField: string): string;
var
  Doc: IJsonDocument;
  Root, V: TJsonValue;
begin
  Result := '';
  if (ABody = '') or (AField = '') then
    Exit;
  try
    if not TryJsonParse(ABody, Doc) then
      Exit;
    if (Doc = nil) or Doc.HasError then
      Exit;
    Root := Doc.Root;
    if not Root.IsObject then
      Exit;
    V := Root.ObjectGet(AField);
    if V.IsValid and (V.Kind = jnkString) then
      Result := V.AsStr.ToString;
  except
    Result := '';
  end;
end;

function JsonEscape(const S: string): string;
var
  I: Integer;
  C: Char;
begin
  Result := '';
  for I := 1 to Length(S) do
  begin
    C := S[I];
    case C of
      '"': Result := Result + '\"';
      '\': Result := Result + '\\';
      #8: Result := Result + '\b';
      #9: Result := Result + '\t';
      #10: Result := Result + '\n';
      #12: Result := Result + '\f';
      #13: Result := Result + '\r';
    else
      if Ord(C) < 32 then
        Result := Result + '\u' + IntToHex(Ord(C), 4)
      else
        Result := Result + C;
    end;
  end;
end;

{ Pending-commit payload binds server + token endpoint + granted tokens.
  Access/refresh come from the token endpoint body; absent fields persist
  as empty strings (binding preserved, no forgery of missing secrets). }
function BuildAuthJson(const AServer, ATokenUrl, ABody: string): string;
var
  Access, Refresh: string;
begin
  Access := ExtractJsonStr(ABody, 'access_token');
  Refresh := ExtractJsonStr(ABody, 'refresh_token');
  Result := '{"server":"' + JsonEscape(AServer) +
    '","token_url":"' + JsonEscape(ATokenUrl) +
    '","access_token":"' + JsonEscape(Access) +
    '","refresh_token":"' + JsonEscape(Refresh) + '"}';
end;

function BuildAuthorizeUrl(const AAuthUrl, AClientId, ARedirectUrl,
  AScope, AState, AChallenge: string): string;
begin
  Result := AAuthUrl +
    '?response_type=code' +
    '&client_id=' + UrlEncode(AClientId) +
    '&redirect_uri=' + UrlEncode(ARedirectUrl) +
    '&state=' + UrlEncode(AState) +
    '&code_challenge=' + UrlEncode(AChallenge) +
    '&code_challenge_method=S256';
  if AScope <> '' then
    Result := Result + '&scope=' + UrlEncode(AScope);
end;

function McpOAuthAuthorizeUrl(AStore: TMcpStore; const AServer, AClientId,
  ARedirectUrl, AScope, AAuthUrl, ATokenUrl: string; ANowSec: Int64;
  out AUrl, AState, AVerifier, AErr: string): Boolean;
var
  Challenge, Redirect: string;
begin
  AUrl := '';
  AState := '';
  AVerifier := '';
  AErr := '';
  if (AStore = nil) or (AServer = '') or (AClientId = '') or
    (AAuthUrl = '') or (ATokenUrl = '') then
  begin
    AErr := 'mcp oauth: authorize requires store/server/client/endpoints';
    Exit(False);
  end;
  if ARedirectUrl = '' then
  begin
    AErr := kMcpOAuthNeedsLogin;
    Exit(False);
  end;
  try
    AVerifier := GenerateCodeVerifier;
    Challenge := CodeChallengeS256(AVerifier);
    AState := SignOAuthState(AClientId + AServer, ANowSec,
      kMcpOAuthStateTtlSec);
  except
    AErr := 'mcp oauth: random source unavailable';
    Exit(False);
  end;
  { Empty redirect stays fail-closed (NeedsInteractiveLogin above); there is
    no silent loopback default. kMcpOAuthLoopback documents the loopback
    shape for explicit callers only. }
  Redirect := ARedirectUrl;
  try
    AUrl := BuildAuthorizeUrl(AAuthUrl, AClientId, Redirect, AScope,
      AState, Challenge);
  except
    AErr := 'mcp oauth: authorize build failed';
    Exit(False);
  end;
  Result := AStore.OAuthBegin(AServer);
  if not Result then
    AErr := 'mcp oauth: server not known or bad state';
end;

function PostTokenForm(AHttp: IHttpClient; const ATokenUrl, AForm: string;
  out ABody, AErr: string): Boolean;
begin
  ABody := '';
  AErr := '';
  if (AHttp = nil) or (ATokenUrl = '') or (AForm = '') then
  begin
    AErr := 'mcp oauth: post requires client/url/form';
    Exit(False);
  end;
  try
    ABody := HttpPostString(AHttp, ATokenUrl,
      'application/x-www-form-urlencoded', AForm);
  except
    AErr := 'mcp oauth: exchange transport failed';
    Exit(False);
  end;
  Result := True;
end;

function BodyDenied(const ABody: string): Boolean;
begin
  Result := Pos('"error"', ABody) > 0;
end;

function McpOAuthExchangeCode(AStore: TMcpStore; const AServer, ACode,
  AVerifier, ARedirectUrl, AClientId, AAuthUrl, ATokenUrl, ABase: string;
  AHttp: IHttpClient; out AErr: string): Boolean;
var
  LForm, LBody: string;
begin
  AErr := '';
  if (AStore = nil) or (AServer = '') or (ACode = '') or
    (AVerifier = '') or (AClientId = '') then
  begin
    AErr := 'mcp oauth: exchange requires store/server/code/verifier/client';
    Exit(False);
  end;
  if AHttp = nil then
  begin
    AErr := 'mcp oauth: nil http client';
    Exit(False);
  end;
  if (AAuthUrl = '') or (ATokenUrl = '') or (ARedirectUrl = '') then
  begin
    AErr := 'mcp oauth: exchange requires endpoints';
    Exit(False);
  end;
  LForm := FormField('grant_type', 'authorization_code') +
    '&' + FormField('code', ACode) +
    '&' + FormField('redirect_uri', ARedirectUrl) +
    '&' + FormField('client_id', AClientId) +
    '&' + FormField('code_verifier', AVerifier);
  if not PostTokenForm(AHttp, ATokenUrl, LForm, LBody, AErr) then
    Exit(False);
  if not AStore.OAuthGotCode(AServer) then
  begin
    AErr := 'mcp oauth: bad state for code';
    Exit(False);
  end;
  if BodyDenied(LBody) then
  begin
    AStore.OAuthTokenFail(AServer);
    AErr := 'mcp oauth: exchange denied';
    Exit(False);
  end;
  if not AStore.OAuthTokenOk(AServer) then
  begin
    AErr := 'mcp oauth: bad state for grant';
    Exit(False);
  end;
  { Persist is part of success: a grant that cannot be persisted must not
    report Ready (fail-closed back to Idle via Reset). }
  if (ABase <> '') and
    not WriteAuthFile(ABase, BuildAuthJson(AServer, ATokenUrl, LBody)) then
  begin
    AStore.OAuthReset(AServer);
    AErr := 'mcp oauth: auth persist failed';
    Exit(False);
  end;
  Result := True;
end;

function McpOAuthRefreshToken(AStore: TMcpStore; const AServer, AClientId,
  AAuthUrl, ATokenUrl, ARefreshToken, ABase: string; AHttp: IHttpClient;
  out AErr: string): Boolean;
var
  LForm, LBody: string;
begin
  AErr := '';
  if (AStore = nil) or (AServer = '') or (ARefreshToken = '') then
  begin
    AErr := 'mcp oauth: refresh requires store/server/refresh token';
    Exit(False);
  end;
  if AHttp = nil then
  begin
    AErr := 'mcp oauth: nil http client';
    Exit(False);
  end;
  if (AAuthUrl = '') or (ATokenUrl = '') or (AClientId = '') then
  begin
    AErr := 'mcp oauth: refresh requires endpoints';
    Exit(False);
  end;
  GRefreshMu.Acquire;
  try
    LForm := FormField('grant_type', 'refresh_token') +
      '&' + FormField('refresh_token', ARefreshToken) +
      '&' + FormField('client_id', AClientId);
    if not PostTokenForm(AHttp, ATokenUrl, LForm, LBody, AErr) then
      Exit(False);
    if BodyDenied(LBody) then
    begin
      AErr := 'mcp oauth: refresh denied';
      Exit(False);
    end;
    if not AStore.OAuthRefresh(AServer) then
    begin
      AErr := 'mcp oauth: bad state for refresh';
      Exit(False);
    end;
    if (ABase <> '') and
      not WriteAuthFile(ABase, BuildAuthJson(AServer, ATokenUrl, LBody)) then
    begin
      AStore.OAuthReset(AServer);
      AErr := 'mcp oauth: auth persist failed';
      Exit(False);
    end;
    Result := True;
  finally
    GRefreshMu.Release;
  end;
end;

function McpOAuthNeedsLogin(AStore: TMcpStore;
  const AServer: string): Boolean;
begin
  if (AStore = nil) or (AServer = '') then
    Exit(True);
  Result := AStore.OAuthState(AServer) in [mosIdle, mosFailed];
end;

function McpOAuthEvict(AStore: TMcpStore; const AServer: string): Boolean;
begin
  if (AStore = nil) or (AServer = '') then
    Exit(False);
  Result := AStore.OAuthReset(AServer);
end;

function McpOAuthDefaultClient: IHttpClient;
begin
  Result := NewHttpClient;
end;

initialization
  GRefreshMu := RecursiveMutex;

finalization
  GRefreshMu := nil;

end.
