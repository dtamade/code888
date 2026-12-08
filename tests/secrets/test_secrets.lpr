program test_secrets;

{$I nextpas.core.settings.inc}

uses
  nextpas.core.base,
  nextpas.core.test,
  nextpas.core.fs,
  nextpas.core.path,
  nextpas.core.os.keyring,
  nextpas.core.os.keyring.base,
  nextpas.core.os.keyring.memory,
  nextpas.core.os.keyring.unavailable,
  code888.secrets;

var
  T: TTestSuite;
  GHome: string;

function SecretFile(const AAccount: string): string;
begin
  Result := PathJoin(PathJoin(PathJoin(GHome, '.code888'), 'secrets'),
    AAccount + '.secret');
end;

procedure TestMemoryKeyringRoundtrip;
var
  S: TSecrets;
  O: TSecretOutcome;
  Accounts: TStringArray;
  I, Found: Integer;
begin
  S := TSecrets.Create(GHome, NewMemorySecretStore);
  try
    O := S.Store('provider:openai', 'sk-test-key');
    CheckEqual('', O.Error, 'memory store no error');
    CheckEqual(Ord(soKeyring), Ord(O.Origin), 'memory store origin keyring');
    CheckEqual('', O.Warning, 'memory store no warning');

    O := S.Load('provider:openai');
    CheckEqual('', O.Error, 'memory load no error');
    Check(O.Found, 'memory load found');
    CheckEqual('sk-test-key', O.Secret, 'memory load value');
    CheckEqual(Ord(soKeyring), Ord(O.Origin), 'memory load origin');

    Accounts := S.List;
    Found := 0;
    for I := 0 to High(Accounts) do
      if Accounts[I] = 'provider:openai' then
        Inc(Found);
    CheckEqual(1, Found, 'memory list account');

    O := S.Delete('provider:openai');
    CheckEqual('', O.Error, 'memory delete no error');
    Check(O.Found, 'memory delete found');
    CheckEqual(Ord(soKeyring), Ord(O.Origin), 'memory delete origin');

    O := S.Load('provider:openai');
    Check(not O.Found, 'memory load after delete absent');
  finally
    S.Free;
  end;
end;

procedure TestFileFallback;
var
  S: TSecrets;
  O: TSecretOutcome;
  LFile: string;
  LInfo: TFileInfo;
  Accounts: TStringArray;
begin
  S := TSecrets.Create(GHome, NewUnavailableSecretStore('test'));
  try
    O := S.Store('provider:openai', 'sk-fallback-key');
    CheckEqual('', O.Error, 'fallback store no error');
    CheckEqual(Ord(soFile), Ord(O.Origin), 'fallback origin file');
    Check(Pos('keyring unavailable', O.Warning) = 1, 'fallback warning');
    LFile := SecretFile('provider:openai');
    Check(FileExists(LFile), 'fallback file exists');
    LInfo := Stat(LFile);
    CheckEqual(Integer(PermOwnerRead or PermOwnerWrite), Integer(LInfo.Permission),
      'fallback file is 0600');

    O := S.Load('provider:openai');
    CheckEqual('', O.Error, 'fallback load no error');
    Check(O.Found, 'fallback load found');
    CheckEqual('sk-fallback-key', O.Secret, 'fallback load value');
    CheckEqual(Ord(soFile), Ord(O.Origin), 'fallback load origin');

    Accounts := S.List;
    CheckEqual(1, Length(Accounts), 'fallback list count');
    CheckEqual('provider:openai', Accounts[0], 'fallback list account');

    O := S.Delete('provider:openai');
    Check(O.Found, 'fallback delete found');
    Check(not FileExists(LFile), 'fallback file removed');
  finally
    S.Free;
  end;
end;

procedure TestFilePermissionFailClosed;
var
  S: TSecrets;
  O: TSecretOutcome;
  LFile: string;
begin
  LFile := SecretFile('provider:openai');
  ForceDirectories(PathDir(LFile));
  WriteFileText(LFile, 'sk-exposed');
  Chmod(LFile, PermOwnerRead or PermOwnerWrite or PermGroupRead);
  S := TSecrets.Create(GHome, NewUnavailableSecretStore('test'));
  try
    O := S.Load('provider:openai');
    Check(not O.Found, '0644 fallback is not accepted');
    Check(Pos('0600', O.Error) > 0, '0644 failure names the permission rule');
  finally
    S.Free;
  end;
end;

procedure TestInvalidAccount;
var
  S: TSecrets;
  O: TSecretOutcome;
  Bad: array[0..4] of string = ('', '.', '..', '../x', 'a/b');
  I: Integer;
begin
  S := TSecrets.Create(GHome, NewMemorySecretStore);
  try
    for I := 0 to High(Bad) do
    begin
      O := S.Store(Bad[I], 'x');
      CheckEqual('', O.Secret, 'invalid account has no secret');
      Check(Pos('invalid account', O.Error) > 0, 'invalid account rejected: ' + Bad[I]);
      CheckEqual(Ord(soNone), Ord(O.Origin), 'invalid account origin none');
    end;
  finally
    S.Free;
  end;
end;

procedure TestSecretNeverInResultText;
var
  S: TSecrets;
  O: TSecretOutcome;
  Accounts: TStringArray;
  I: Integer;
  Secret: string;
begin
  Secret := 'UNIQUE-SECRET-VALUE-42';
  S := TSecrets.Create(GHome, NewUnavailableSecretStore('test'));
  try
    O := S.Store('provider:openai', Secret);
    CheckEqual('', O.Error, 'store ok');
    Check(Pos(Secret, O.Warning) = 0, 'warning carries no secret');
    O := S.Load('provider:openai');
    CheckEqual(Secret, O.Secret, 'load value');
    Check(Pos(Secret, O.Warning) = 0, 'load warning carries no secret');
    Accounts := S.List;
    for I := 0 to High(Accounts) do
      Check(Pos(Secret, Accounts[I]) = 0, 'list carries no secret');
  finally
    S.Free;
  end;
end;

procedure TestListDedup;
var
  S: TSecrets;
  Accounts: TStringArray;
  I, Count: Integer;
begin
  S := TSecrets.Create(GHome, NewMemorySecretStore);
  try
    S.Store('provider:openai', 'keyring-value');
    ForceDirectories(PathJoin(PathJoin(GHome, '.code888'), 'secrets'));
    WriteFileText(SecretFile('provider:openai'), 'file-value');
    Chmod(SecretFile('provider:openai'), PermOwnerRead or PermOwnerWrite);
    Accounts := S.List;
    Count := 0;
    for I := 0 to High(Accounts) do
      if Accounts[I] = 'provider:openai' then
        Inc(Count);
    CheckEqual(1, Count, 'list deduplicates account');
  finally
    S.Free;
  end;
end;

begin
  GHome := TempDir('', 'code888-secrets');
  try
    T := TTestSuite.Create('code888.secrets');
    T.Test('memory keyring roundtrip', @TestMemoryKeyringRoundtrip);
    T.Test('file fallback roundtrip', @TestFileFallback);
    T.Test('file fallback permission fail-closed', @TestFilePermissionFailClosed);
    T.Test('invalid account rejected', @TestInvalidAccount);
    T.Test('secret never in result text', @TestSecretNeverInResultText);
    T.Test('list deduplicates', @TestListDedup);
    if not T.Run then
      Halt(1);
  finally
    RemoveAll(GHome);
  end;
end.
