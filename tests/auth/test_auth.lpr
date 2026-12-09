program test_auth;

{$I nextpas.core.settings.inc}

uses
  nextpas.core.base,
  nextpas.core.test,
  nextpas.core.fs,
  nextpas.core.path,
  nextpas.core.os.env,
  nextpas.core.os.keyring,
  nextpas.core.os.keyring.base,
  nextpas.core.os.keyring.memory,
  nextpas.core.os.keyring.unavailable,
  code888.auth,
  code888.secrets,
  code888.provider.assemble;

var
  T: TTestSuite;
  GHome: string;
  GTokenStep: Integer;

function FakePost(const AUrl, AContentType, ABody: string;
  out AResponse, AErr: string): Boolean;
begin
  AResponse := '';
  AErr := '';
  Result := True;
  if AUrl = 'https://fake/device' then
  begin
    AResponse := '{"device_code":"dev-1","user_code":"USER-1",' +
      '"verification_uri":"https://fake/verify","expires_in":600,"interval":5}';
    Exit;
  end;
  if AUrl = 'https://fake/token' then
  begin
    if Pos('grant_type=refresh_token', ABody) > 0 then
    begin
      AResponse := '{"access_token":"refresh-access","refresh_token":"r2",' +
        '"token_type":"Bearer","scope":"read write","expires_in":3600}';
      Exit;
    end;
    if Pos('grant_type=urn:ietf:params:oauth:grant-type:device_code',
      ABody) > 0 then
    begin
      case GTokenStep of
        0: AResponse := '{"error":"authorization_pending"}';
        1: AResponse := '{"error":"slow_down"}';
        2: AResponse := '{"access_token":"access-1","refresh_token":"r1",' +
             '"token_type":"Bearer","scope":"read write","expires_in":3600}';
        3: AResponse := '{"error":"access_denied"}';
      else
        AResponse := '{"error":"expired_token"}';
      end;
      Exit;
    end;
  end;
  if AUrl = 'https://fake/revoke' then
  begin
    AResponse := '{}';
    Exit;
  end;
  if AUrl = 'https://fake/error' then
  begin
    AErr := 'auth: simulated network failure';
    Result := False;
    Exit;
  end;
  AErr := 'auth: unexpected fake endpoint';
  Result := False;
end;

function SecretPath(const AAccount: string): string;
begin
  Result := PathJoin(PathJoin(PathJoin(GHome, '.code888'), 'secrets'),
    AAccount + '.secret');
end;

procedure SetDeviceEnv;
begin
  SetEnv('CODE888_AUTH_DEVICE_URL', 'https://fake/device');
  SetEnv('CODE888_AUTH_TOKEN_URL', 'https://fake/token');
  SetEnv('CODE888_AUTH_REVOKE_URL', 'https://fake/revoke');
  SetEnv('CODE888_AUTH_CLIENT_ID', 'client-1');
  SetEnv('CODE888_AUTH_SCOPES', 'read write');
end;

procedure ClearAuthEnv;
begin
  UnsetEnv('CODE888_AUTH_DEVICE_URL');
  UnsetEnv('CODE888_AUTH_TOKEN_URL');
  UnsetEnv('CODE888_AUTH_REVOKE_URL');
  UnsetEnv('CODE888_AUTH_CLIENT_ID');
  UnsetEnv('CODE888_AUTH_SCOPES');
  UnsetEnv('CODE888_OPENAI_API_KEY');
  UnsetEnv('CODE888_CLAUDE_API_KEY');
  UnsetEnv('CODE888_GEMINI_API_KEY');
  UnsetEnv('CODE888_GROK_API_KEY');
end;

procedure TestCapabilityMatrix;
var
  A, F, R: TAuthSpec;
  L: TStringArray;
begin
  ClearAuthEnv;
  A := AuthSpecFor('claude');
  CheckEqual('anthropic', A.Family, 'claude alias');
  Check(A.SupportsApiKey, 'anthropic API key');
  Check(not A.SupportsDeviceCode, 'anthropic no device code in 0.3');
  L := AuthKnownFamilies;
  CheckEqual(6, Length(L), 'six auth families');
  F := AuthSpecFor('fake');
  Check(not F.SupportsApiKey, 'fake has no login');
  R := AuthSpecFor('replay');
  CheckEqual('replay', R.Family, 'replay family');
  CheckEqual('openai', AuthFamilyOf('openai_responses'), 'openai responses family');
  SetDeviceEnv;
  A := AuthSpecFor('grok');
  Check(A.SupportsDeviceCode, 'device seam opt-in');
  CheckEqual('client-1', A.ClientId, 'device client id');
  ClearAuthEnv;
end;

procedure TestApiKeyStatusAndLogout;
var
  S: TSecrets;
  St: TAuthStatus;
  Err: string;
  Ok: Boolean;
begin
  ClearAuthEnv;
  S := TSecrets.Create(GHome, NewMemorySecretStore);
  try
    Ok := AuthStoreApiKey(S, 'openai', 'sk-SECRET-1', St, Err);
    Check(Ok, 'store api key: ' + Err);
    CheckEqual('', Err, 'store no error');
    CheckEqual('openai', St.Provider, 'store provider');
    CheckEqual(Ord(asKeyring), Ord(St.Source), 'store keyring source');
    Check(St.Healthy, 'store healthy');
    St := AuthStatusFor(S, 'openai', '');
    CheckEqual(Ord(asKeyring), Ord(St.Source), 'status keyring');
    Check(St.Healthy, 'status healthy');
    Check(Pos('sk-SECRET-1', AuthStatusText(St)) = 0, 'text no secret');
    if not AuthDeleteProvider(S, 'openai', Err) then
      Check(False, 'delete: ' + Err);
    St := AuthStatusFor(S, 'openai', '');
    CheckEqual(Ord(asNone), Ord(St.Source), 'logout clears source');
    Check(not St.Healthy, 'logout fail-closed');
  finally
    S.Free;
  end;
end;

procedure TestEnvAndKeyFileSources;
var
  S: TSecrets;
  St: TAuthStatus;
  LFile: string;
begin
  ClearAuthEnv;
  S := TSecrets.Create(GHome, NewMemorySecretStore);
  try
    SetEnv('CODE888_OPENAI_API_KEY', 'sk-env');
    St := AuthStatusFor(S, 'openai', '');
    CheckEqual(Ord(asEnv), Ord(St.Source), 'env source');
    Check(St.Healthy, 'env healthy');
    UnsetEnv('CODE888_OPENAI_API_KEY');
    LFile := PathJoin(GHome, 'provider.key');
    WriteFileText(LFile, 'sk-file');
    Chmod(LFile, PermOwnerRead or PermOwnerWrite);
    St := AuthStatusFor(S, 'openai', LFile);
    CheckEqual(Ord(asKeyFile), Ord(St.Source), 'key_file source');
    Check(St.Healthy, 'key_file healthy');
    Chmod(LFile, PermOwnerRead or PermOwnerWrite or PermGroupRead);
    St := AuthStatusFor(S, 'openai', LFile);
    CheckEqual(Ord(asKeyFile), Ord(St.Source), 'bad key_file source');
    Check(not St.Healthy, 'bad key_file unhealthy');
    Check(Pos('0600', St.Detail) > 0, 'bad key_file detail 0600');
  finally
    S.Free;
  end;
end;

procedure TestOAuthStatus;
var
  S: TSecrets;
  Tok, NewTok: TAuthToken;
  Flow: TAuthDeviceFlow;
  Code: TAuthDeviceCode;
  St: TAuthStatus;
  Sts: TAuthStatusArray;
  Src: TAuthSource;
  Status: TAuthPollStatus;
  Err: string;
begin
  ClearAuthEnv;
  SetDeviceEnv;
  S := TSecrets.Create(GHome, NewMemorySecretStore);
  Flow := AuthDeviceFlowFor('openai', @FakePost);
  try
    if not Flow.BeginDeviceCode(Code, Err) then
      Check(False, 'begin: ' + Err);
    CheckEqual('dev-1', Code.DeviceCode, 'device code');
    CheckEqual('USER-1', Code.UserCode, 'user code');
    CheckEqual('https://fake/verify', Code.VerificationUri, 'verification uri');
    Check(Code.ExpiresAt > 0, 'device expiry set');
    GTokenStep := 0;
    if not Flow.PollToken(Code, Tok, Status, Err) then
      Check(False, 'poll pending: ' + Err);
    CheckEqual(Ord(apsPending), Ord(Status), 'pending status');
    GTokenStep := 1;
    if not Flow.PollToken(Code, Tok, Status, Err) then
      Check(False, 'poll slow: ' + Err);
    CheckEqual(Ord(apsSlowDown), Ord(Status), 'slow_down status');
    GTokenStep := 2;
    if not Flow.PollToken(Code, Tok, Status, Err) then
      Check(False, 'poll success: ' + Err);
    CheckEqual(Ord(apsSuccess), Ord(Status), 'success status');
    CheckEqual('access-1', Tok.AccessToken, 'access token');
    CheckEqual('read write', Tok.Scope, 'scope');
    Check(Flow.Validate(Tok), 'validate healthy token');
    Tok.ExpiresAt := AuthNowEpoch - 120;
    Check(not Flow.Validate(Tok), 'validate expired token');
    Tok.ExpiresAt := AuthNowEpoch + 3600;
    Tok.AccessToken := 'access-1';
    if not AuthStoreToken(S, 'openai', Tok, Err) then
      Check(False, 'store token: ' + Err);
    Check(S.Load('oauth:openai').Found, 'oauth secret stored');
    if not AuthLoadToken(S, 'openai', NewTok, Src, Err) then
      Check(False, 'load token: ' + Err);
    St := AuthStatusFor(S, 'openai', '');
    CheckEqual(Ord(asOAuth), Ord(St.Source), 'oauth status source');
    Check(St.Healthy, 'oauth healthy');
    CheckEqual('read write', St.Scopes, 'oauth scopes');
    Check(St.ExpiresAt > 0, 'oauth expiry');
    SetLength(Sts, 1);
    Sts[0] := St;
    Check(Pos('access-1', AuthStatusJson(Sts)) = 0, 'json no token');
    Check(Pos('access-1', AuthStatusText(St)) = 0, 'text no token');
    Tok.ExpiresAt := AuthNowEpoch - 120;
    if not AuthStoreToken(S, 'openai', Tok, Err) then
      Check(False, 'store expired: ' + Err);
    St := AuthStatusFor(S, 'openai', '');
    Check(not St.Healthy, 'expired unhealthy');
    Check(Pos('expired', St.Detail) > 0, 'expired detail');
    Tok.AccessToken := 'access-1';
    Tok.RefreshToken := 'r1';
    if not Flow.Refresh(Tok, NewTok, Err) then
      Check(False, 'refresh: ' + Err);
    CheckEqual('refresh-access', NewTok.AccessToken, 'refresh access');
    CheckEqual('r2', NewTok.RefreshToken, 'refresh token rotated');
    GTokenStep := 3;
    if not Flow.PollToken(Code, Tok, Status, Err) then
      Check(False, 'denied poll: ' + Err);
    CheckEqual(Ord(apsDenied), Ord(Status), 'denied status');
    GTokenStep := 4;
    if not Flow.PollToken(Code, Tok, Status, Err) then
      Check(False, 'expired poll: ' + Err);
    CheckEqual(Ord(apsExpired), Ord(Status), 'expired poll status');
    Tok := NewTok;
    if not Flow.Revoke(Tok, Err) then
      Check(False, 'revoke: ' + Err);
    Check(AuthStoreToken(S, 'openai', Tok, Err), 'store after revoke: ' + Err);
  finally
    Flow.Free;
    S.Free;
    ClearAuthEnv;
  end;
end;

procedure TestDeviceNetworkFailure;
var
  Spec: TAuthSpec;
  Flow: TAuthDeviceFlow;
  Code: TAuthDeviceCode;
  Err: string;
begin
  ClearAuthEnv;
  SetDeviceEnv;
  SetEnv('CODE888_AUTH_DEVICE_URL', 'https://fake/error');
  Spec := AuthSpecFor('openai');
  Flow := TAuthDeviceFlow.Create(Spec, @FakePost);
  try
    if Flow.BeginDeviceCode(Code, Err) then
      Check(False, 'network failure should fail');
    Check(Pos('simulated network failure', Err) > 0, 'network error text');
  finally
    Flow.Free;
    ClearAuthEnv;
  end;
end;

procedure TestStoredProviderKeyFeedsAssembly;
var
  SU: TSecrets;
  OldHome, OldBackend: string;
  Key: string;
begin
  ClearAuthEnv;
  SU := TSecrets.Create(GHome, NewUnavailableSecretStore('test'));
  try
    if SU.Store('provider:openai', 'sk-stored-assembly').Error <> '' then
      Check(False, 'store stored assembly key');
  finally
    SU.Free;
  end;
  OldHome := GetEnv('HOME');
  OldBackend := GetEnv('CODE888_SECRETS_BACKEND');
  try
    SetEnv('HOME', GHome);
    SetEnv('CODE888_SECRETS_BACKEND', 'file');
    AuthInvalidateStoredCache;
    Key := StoredProviderKey('CODE888_OPENAI_API_KEY');
    CheckEqual('sk-stored-assembly', Key, 'stored key feeds assembly');
    CheckEqual('openai_compat', ConfiguredProviderName,
      'stored login selects provider');
  finally
    SetEnv('HOME', OldHome);
    if OldBackend = '' then
      UnsetEnv('CODE888_SECRETS_BACKEND')
    else
      SetEnv('CODE888_SECRETS_BACKEND', OldBackend);
    AuthInvalidateStoredCache;
  end;
end;

procedure TestMigrateFileToKeyring;
var
  SU, SM: TSecrets;
  O: TSecretOutcome;
  Ok, Did: Boolean;
  Err: string;
  LFile: string;
begin
  ClearAuthEnv;
  SU := TSecrets.Create(GHome, NewUnavailableSecretStore('test'));
  try
    O := SU.Store('provider:anthropic', 'sk-file-fallback');
    CheckEqual(Ord(soFile), Ord(O.Origin), 'fallback file origin');
  finally
    SU.Free;
  end;
  LFile := SecretPath('provider:anthropic');
  Check(FileExists(LFile), 'fallback file exists');
  SM := TSecrets.Create(GHome, NewMemorySecretStore);
  try
    Ok := SM.MigrateAccountToKeyring('provider:anthropic', Did, Err);
    Check(Ok, 'migrate ok: ' + Err);
    Check(Did, 'migrate moved');
    Check(not FileExists(LFile), 'migrate removed file');
    O := SM.Load('provider:anthropic');
    Check(O.Found, 'migrated load found');
    CheckEqual(Ord(soKeyring), Ord(O.Origin), 'migrated keyring origin');
    CheckEqual('sk-file-fallback', O.Secret, 'migrated value');
  finally
    SM.Free;
  end;
end;

begin
  GHome := TempDir('', 'code888-auth');
  try
    T := TTestSuite.Create('code888.auth');
    T.Test('capability matrix', @TestCapabilityMatrix);
    T.Test('api key status/logout', @TestApiKeyStatusAndLogout);
    T.Test('env and key_file sources', @TestEnvAndKeyFileSources);
    T.Test('oauth device/status/refresh', @TestOAuthStatus);
    T.Test('device network failure', @TestDeviceNetworkFailure);
    T.Test('stored key feeds assembly', @TestStoredProviderKeyFeedsAssembly);
    T.Test('migrate file to keyring', @TestMigrateFileToKeyring);
    if not T.Run then
      Halt(1);
  finally
    ClearAuthEnv;
    RemoveAll(GHome);
  end;
end.
