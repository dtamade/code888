unit code888.cli.authops;

{**
 * CLI auth surface (A01): login/logout/auth status/auth migrate-keyring.
 *
 * API keys are read from stdin, never argv. On a TTY the CLI disables echo
 * through core platform.console; non-TTY input is explicitly warned as
 * visible. OAuth device code uses RFC 8628 polling and stores the token JSON
 * in code888.secrets. Status JSON never carries token/key material.
 *}

{$I nextpas.core.settings.inc}

interface

uses
  code888.cli.base,
  code888.config;

{ Shared hidden/visible secret reader for init and login (TTY raw mode). }
function ReadSecretLine(const APrompt: string; out ASecret, AErr: string): Boolean;
function CliLogin(const ARest: array of string; const AFmt: string;
  ACfg: TConfig): Integer;
function CliLogout(const ARest: array of string; const AFmt: string): Integer;
function CliAuth(const ARest: array of string; const AFmt: string;
  ACfg: TConfig): Integer;

implementation

uses
  nextpas.core.base,
  nextpas.core.platform.console,
  nextpas.core.text.conv,
  nextpas.core.time,
  code888.auth,
  code888.secrets,
  code888.provider.model,
  code888.provider.assemble;

const
  kLoginUsage = 'login [provider] [--api-key-stdin|--device]';
  kLogoutUsage = 'logout [provider|--all]';
  kAuthUsage = 'auth status [provider] | auth migrate-keyring';

type
  TAuthCliArgs = record
    Provider: string;
    ApiKeyStdin: Boolean;
    Device: Boolean;
    All: Boolean;
  end;

function BoolText(const AValue: Boolean): string;
begin
  if AValue then
    Result := 'true'
  else
    Result := 'false';
end;

{ 可登录 provider 的逗号拼接。**排除 builtin**（fake/replay）——它们不需要
  且不能登录，列进「choose one」会把用户引向同一个死胡同（实测修第一版时
  列表里就有 fake/replay）。 }
function JoinFamilies: string;
var
  L: TStringArray;
  I: Integer;
begin
  Result := '';
  L := AuthKnownFamilies;
  for I := 0 to High(L) do
  begin
    if (L[I] = 'fake') or (L[I] = 'replay') then
      Continue;
    if Result <> '' then
      Result := Result + ', ';
    Result := Result + L[I];
  end;
end;

function KnownProvider(const AName: string): Boolean;
var
  L: TStringArray;
  I: Integer;
  LFamily: string;
begin
  LFamily := AuthFamilyOf(AName);
  L := AuthKnownFamilies;
  Result := False;
  for I := 0 to High(L) do
    if L[I] = LFamily then
      Exit(True);
end;

function ParseAuthArgs(const ARest: array of string; out AArgs: TAuthCliArgs;
  out AErr: string): Boolean;
var
  I: Integer;
  A: string;
begin
  AArgs := Default(TAuthCliArgs);
  AErr := '';
  I := 0;
  while I <= High(ARest) do
  begin
    A := ARest[I];
    if A = '--api-key-stdin' then
      AArgs.ApiKeyStdin := True
    else if (A = '--device') or (A = '--oauth') then
      AArgs.Device := True
    else if A = '--all' then
      AArgs.All := True
    else if (A <> '') and (A[1] = '-') then
    begin
      AErr := 'unknown flag: ' + A;
      Exit(False);
    end
    else if AArgs.Provider = '' then
      AArgs.Provider := A
    else
    begin
      AErr := 'unexpected argument: ' + A;
      Exit(False);
    end;
    Inc(I);
  end;
  Result := True;
end;

function ReadVisibleLine(out AValue: string): Boolean;
begin
  AValue := '';
  try
    ReadLn(AValue);
    AValue := Trim(AValue);
    Result := AValue <> '';
  except
    Result := False;
  end;
end;

function ReadSecretLine(const APrompt: string; out ASecret, AErr: string): Boolean;
var
  Fd: Int32;
  Mode: TPlatformConsoleMode;
  Buf: array[0..0] of Byte;
  Ch: Byte;
  N: Int32;
  Wait: TPlatformConsoleWait;
begin
  ASecret := '';
  AErr := '';
  Fd := 0;
  if not platform_console_is_terminal(Fd) then
  begin
    WriteLn(StdErr, 'warning: stdin is not a TTY; API key input is visible');
    { 这条路径此前只返回 False 而不设 AErr，上层于是打印 `error: `（实测新用户
      旅程到这里看到一行空错误）。EOF/空行必须给可执行的替代路径。 }
    if not ReadVisibleLine(ASecret) then
    begin
      AErr := 'auth: no API key on stdin';
      AErr := AErr + #10 + '  pipe one:  echo $KEY | code888 login <provider> --api-key-stdin';
      AErr := AErr + #10 + '  or export: CODE888_CLAUDE_API_KEY / CODE888_OPENAI_API_KEY / ' +
        'CODE888_GEMINI_API_KEY / CODE888_GROK_API_KEY';
      Exit(False);
    end;
    Exit(True);
  end;
  Write(APrompt);
  Flush(Output);
  if platform_console_set_raw(Fd, Mode) <> 0 then
  begin
    WriteLn(StdErr, 'warning: cannot disable terminal echo; input is visible');
    Exit(ReadVisibleLine(ASecret));
  end;
  try
    while True do
    begin
      Wait := platform_console_wait_readable(Fd, 1000);
      if Wait = cwError then
      begin
        AErr := 'auth: terminal read failed';
        Exit(False);
      end;
      if Wait = cwTimeout then
        Continue;
      N := platform_console_read(Fd, @Buf[0], 1);
      if N <= 0 then
        Continue;
      Ch := Buf[0];
      if Ch = 3 then
      begin
        AErr := 'auth: cancelled';
        Exit(False);
      end;
      if (Ch = 10) or (Ch = 13) then
        Break;
      if (Ch = 8) or (Ch = 127) then
      begin
        if ASecret <> '' then
          SetLength(ASecret, Length(ASecret) - 1);
      end
      else if (Ch >= 32) or (Ch = 9) then
        ASecret := ASecret + Char(Ch);
    end;
  finally
    platform_console_restore_raw(Fd, Mode);
    WriteLn;
  end;
  if ASecret = '' then
  begin
    AErr := 'auth: API key is empty';
    Exit(False);
  end;
  Result := True;
end;

function ProviderOrConfigured(const AArg: string; out AProvider,
  AErr: string): Boolean;
begin
  AProvider := Trim(AArg);
  AErr := '';
  if AProvider = '' then
  begin
    AProvider := AuthFamilyOf(ConfiguredProviderName);
    if (AProvider = 'fake') or (AProvider = 'replay') then
    begin
      { 说清「要指定哪个」而不只是「要指定」：用户此时刚跑完 init，配置里是
        fake，`login` 直接报 provider required 会把人卡死（实测新用户旅程走到
        这里无路可走）。列出可选 provider 与用法，让这一步可自救。 }
      AErr := 'provider required (current provider is builtin: ' + AProvider + ')';
      AErr := AErr + #10 + '  choose one: ' + JoinFamilies;
      AErr := AErr + #10 + '  usage: code888 login <provider>';
      AErr := AErr + #10 + '  or set CODE888_CLAUDE_API_KEY / CODE888_OPENAI_API_KEY / ' +
        'CODE888_GEMINI_API_KEY / CODE888_GROK_API_KEY';
      AErr := AErr + #10 + '  see: code888 auth status';
      Exit(False);
    end;
  end;
  if not KnownProvider(AProvider) then
  begin
    AErr := 'unknown provider: ' + AProvider;
    Exit(False);
  end;
  Result := True;
end;

function ReadLoginKey(const AArgs: TAuthCliArgs; out AKey, AErr: string): Boolean;
begin
  if AArgs.ApiKeyStdin then
  begin
    if not ReadVisibleLine(AKey) then
    begin
      AErr := 'auth: --api-key-stdin requires a non-empty line on stdin';
      Exit(False);
    end;
    Exit(True);
  end;
  Result := ReadSecretLine('API key (input hidden): ', AKey, AErr);
  { 读到 EOF（非交互 shell、管道里没有内容）时上层只看到空 key 并打印
    `error: `（实测），用户完全不知道发生了什么。这里给出可执行的替代路径。 }
  if Result and (AKey = '') then
  begin
    AErr := 'auth: no API key on stdin';
    AErr := AErr + #10 + '  pipe one:  echo $KEY | code888 login <provider> --api-key-stdin';
    AErr := AErr + #10 + '  or export: CODE888_CLAUDE_API_KEY / CODE888_OPENAI_API_KEY / ' +
      'CODE888_GEMINI_API_KEY / CODE888_GROK_API_KEY';
    Result := False;
  end;
end;

function LoginWithDevice(const AProvider: string; const ASpec: TAuthSpec;
  const ASec: TSecrets): Integer;
var
  Flow: TAuthDeviceFlow;
  Code: TAuthDeviceCode;
  Token: TAuthToken;
  Status: TAuthPollStatus;
  Err, LastErr: string;
  Deadline, IntervalSec: Int64;
begin
  Flow := AuthDeviceFlowFor(AProvider, nil);
  try
    if not Flow.BeginDeviceCode(Code, Err) then
    begin
      WriteLn(StdErr, 'error: auth: ', Err);
      Exit(2);
    end;
    WriteLn('device login: ', ASpec.DisplayName);
    WriteLn('verification_uri: ', Code.VerificationUri);
    if Code.VerificationUriComplete <> '' then
      WriteLn('verification_uri_complete: ', Code.VerificationUriComplete);
    WriteLn('user_code: ', Code.UserCode);
    Deadline := AuthNowEpoch + 900;
    if Code.ExpiresAt > 0 then
      Deadline := Code.ExpiresAt;
    IntervalSec := Code.IntervalSec;
    if IntervalSec <= 0 then
      IntervalSec := kAuthPollDefaultSec;
    while AuthNowEpoch < Deadline do
    begin
      MsSleep(UInt64(IntervalSec) * 1000);
      if not Flow.PollToken(Code, Token, Status, Err) then
      begin
        LastErr := Err;
        WriteLn(StdErr, 'error: auth: ', Err);
        Exit(2);
      end;
      case Status of
        apsSuccess: Break;
        apsPending: Continue;
        apsSlowDown:
          begin
            Inc(IntervalSec, 5);
            Continue;
          end;
        apsDenied:
          begin
            WriteLn(StdErr, 'error: auth: access denied');
            Exit(2);
          end;
        apsExpired:
          begin
            WriteLn(StdErr, 'error: auth: device code expired');
            Exit(2);
          end;
        apsError:
          begin
            if LastErr <> '' then
              WriteLn(StdErr, 'error: auth: ', LastErr)
            else
              WriteLn(StdErr, 'error: auth: token endpoint error');
            Exit(2);
          end;
      end;
    end;
    if Token.AccessToken = '' then
    begin
      WriteLn(StdErr, 'error: auth: device login timed out');
      Exit(2);
    end;
    if not AuthStoreToken(ASec, AProvider, Token, Err) then
    begin
      WriteLn(StdErr, 'error: ', Err);
      Exit(2);
    end;
    WriteLn('logged in: ', AuthFamilyOf(AProvider), ' (oauth)');
    Result := 0;
  finally
    Flow.Free;
  end;
end;

function CliLogin(const ARest: array of string; const AFmt: string;
  ACfg: TConfig): Integer;
var
  Args: TAuthCliArgs;
  Err, Provider, Key: string;
  Spec: TAuthSpec;
  Sec: TSecrets;
  Status: TAuthStatus;
  Statuses: TAuthStatusArray;
  OK: Boolean;
begin
  if not ParseAuthArgs(ARest, Args, Err) then
  begin
    WriteLn(StdErr, 'error: login: ', Err);
    WriteLn(StdErr, 'usage: ', kLoginUsage);
    Exit(1);
  end;
  if Args.All then
  begin
    WriteLn(StdErr, 'error: login does not take --all');
    Exit(1);
  end;
  if not ProviderOrConfigured(Args.Provider, Provider, Err) then
  begin
    WriteLn(StdErr, 'error: login: ', Err);
    Exit(1);
  end;
  Spec := AuthSpecFor(Provider);
  if not Spec.SupportsApiKey then
  begin
    WriteLn(StdErr, 'error: provider has no login: ', Provider);
    Exit(1);
  end;
  Sec := TSecrets.Create('');
  try
    if Args.Device then
    begin
      if not Spec.SupportsDeviceCode then
      begin
        WriteLn(StdErr, 'error: provider does not support device code; use API key: ',
          Spec.DisplayName);
        Exit(1);
      end;
      Exit(LoginWithDevice(Provider, Spec, Sec));
    end;
    if not ReadLoginKey(Args, Key, Err) then
    begin
      WriteLn(StdErr, 'error: ', Err);
      Exit(1);
    end;
    OK := AuthStoreApiKey(Sec, Provider, Key, Status, Err);
    if not OK then
    begin
      WriteLn(StdErr, 'error: ', Err);
      Exit(2);
    end;
    if Status.Detail <> '' then
      WriteLn(StdErr, 'warning: ', Status.Detail);
    if AFmt = 'json' then
    begin
      SetLength(Statuses, 1);
      Statuses[0] := Status;
      WriteLn(AuthStatusJson(Statuses));
    end
    else
      WriteLn('logged in: ', Status.Provider, ' (', AuthSourceName(Status.Source), ')');
    Result := 0;
  finally
    Sec.Free;
  end;
end;

function CliLogout(const ARest: array of string; const AFmt: string): Integer;
var
  Args: TAuthCliArgs;
  Err, Provider: string;
  Sec: TSecrets;
  Families: TStringArray;
  I: Integer;
  Count, FailCount: Integer;
begin
  if not ParseAuthArgs(ARest, Args, Err) then
  begin
    WriteLn(StdErr, 'error: logout: ', Err);
    WriteLn(StdErr, 'usage: ', kLogoutUsage);
    Exit(1);
  end;
  if Args.ApiKeyStdin or Args.Device then
  begin
    WriteLn(StdErr, 'error: logout takes no login flags');
    Exit(1);
  end;
  if (not Args.All) and (Args.Provider = '') then
  begin
    WriteLn(StdErr, 'error: logout requires a provider or --all');
    WriteLn(StdErr, 'usage: ', kLogoutUsage);
    Exit(1);
  end;
  Sec := TSecrets.Create('');
  try
    Count := 0;
    FailCount := 0;
    Families := nil;
    if Args.All then
      Families := AuthKnownFamilies
    else
    begin
      Families := nil;
      SetLength(Families, 1);
      Families[0] := AuthFamilyOf(Args.Provider);
      if not KnownProvider(Args.Provider) then
      begin
        WriteLn(StdErr, 'error: unknown provider: ', Args.Provider);
        Exit(1);
      end;
    end;
    for I := 0 to High(Families) do
    begin
      if (Families[I] = 'fake') or (Families[I] = 'replay') then
        Continue;
      if AuthDeleteProvider(Sec, Families[I], Err) then
        Inc(Count)
      else
      begin
        Inc(FailCount);
        WriteLn(StdErr, 'error: logout ', Families[I], ': ', Err);
      end;
    end;
    if AFmt = 'json' then
      WriteLn('{"schema_version":1,"logged_out":', Count,
        ',"failed":', FailCount, '}')
    else
      WriteLn('logged out: ', Count, ' provider(s)');
    if FailCount > 0 then
      Exit(2);
    Result := 0;
  finally
    Sec.Free;
  end;
end;

function AuthStatusForCli(const ASec: TSecrets; const AProvider,
  AKeyFile: string): TAuthStatusArray;
var
  L: TAuthStatus;
begin
  if AProvider = '' then
    Exit(AuthStatusAll(ASec, AKeyFile));
  L := AuthStatusFor(ASec, AProvider, AKeyFile);
  SetLength(Result, 1);
  Result[0] := L;
end;

function CliAuthStatus(const ARest: array of string; const AFmt: string;
  ACfg: TConfig): Integer;
var
  Provider, KeyFile: string;
  I: Integer;
  Sec: TSecrets;
  Statuses: TAuthStatusArray;
  A: string;
begin
  Provider := '';
  for I := 0 to High(ARest) do
  begin
    A := ARest[I];
    if (A <> '') and (A[1] = '-') then
    begin
      WriteLn(StdErr, 'error: auth status: unknown flag: ', A);
      Exit(1);
    end;
    if Provider <> '' then
    begin
      WriteLn(StdErr, 'error: auth status takes at most one provider');
      Exit(1);
    end;
    Provider := A;
  end;
  if (Provider <> '') and (not KnownProvider(Provider)) then
  begin
    WriteLn(StdErr, 'error: unknown provider: ', Provider);
    Exit(1);
  end;
  KeyFile := '';
  if ACfg <> nil then
    KeyFile := Trim(ACfg.GetStr('provider.key_file', ''));
  Sec := TSecrets.Create('');
  try
    Statuses := AuthStatusForCli(Sec, Provider, KeyFile);
    if AFmt = 'json' then
      WriteLn(AuthStatusJson(Statuses))
    else
      for I := 0 to High(Statuses) do
        WriteLn(AuthStatusText(Statuses[I]));
    Result := 0;
  finally
    Sec.Free;
  end;
end;

function CliAuthMigrate(const AFmt: string): Integer;
var
  Sec: TSecrets;
  Accounts: TStringArray;
  I, Migrated, Failed, Skipped: Integer;
  Err: string;
  Did: Boolean;
begin
  Sec := TSecrets.Create('');
  try
    if not Sec.KeyringAvailable then
    begin
      WriteLn(StdErr, 'error: auth: keyring unavailable; nothing migrated');
      Exit(2);
    end;
    Accounts := Sec.List;
    Migrated := 0;
    Failed := 0;
    Skipped := 0;
    for I := 0 to High(Accounts) do
    begin
      Did := False;
      if not Sec.MigrateAccountToKeyring(Accounts[I], Did, Err) then
      begin
        Inc(Failed);
        WriteLn(StdErr, 'error: migrate ', Accounts[I], ': ', Err);
      end
      else if Did then
        Inc(Migrated)
      else
        Inc(Skipped);
    end;
    if AFmt = 'json' then
      WriteLn('{"schema_version":1,"migrated":', Migrated,
        ',"failed":', Failed, ',"already_keyring":', Skipped, '}')
    else
      WriteLn('migrated: ', Migrated, ' failed: ', Failed,
        ' already_keyring: ', Skipped);
    if Failed > 0 then
      Exit(2);
    Result := 0;
  finally
    Sec.Free;
  end;
end;

function CliAuth(const ARest: array of string; const AFmt: string;
  ACfg: TConfig): Integer;
var
  Sub: string;
  Rest: TCliStringArray;
  I: Integer;
begin
  Sub := '';
  Rest := nil;
  if Length(ARest) > 0 then
  begin
    Sub := ARest[0];
    SetLength(Rest, Length(ARest) - 1);
    for I := 1 to High(ARest) do
      Rest[I - 1] := ARest[I];
  end;
  if Sub = 'status' then
    Exit(CliAuthStatus(Rest, AFmt, ACfg));
  if Sub = 'migrate-keyring' then
  begin
    if Length(Rest) > 0 then
    begin
      WriteLn(StdErr, 'error: auth migrate-keyring takes no arguments');
      Exit(1);
    end;
    Exit(CliAuthMigrate(AFmt));
  end;
  WriteLn(StdErr, 'error: auth: unknown subcommand');
  WriteLn(StdErr, 'usage: ', kAuthUsage);
  Result := 1;
end;

end.
