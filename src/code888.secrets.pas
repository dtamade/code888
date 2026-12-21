unit code888.secrets;

{**
 * code888.secrets — unified credential store (A02a).
 *
 * Keyring first (nextpas.core.os.keyring: Linux Secret Service / macOS
 * Keychain), then a per-account 0600 file fallback under
 * ~/.code888/secrets/. A missing backend is a warning, not a failure; a
 * denied/locked keyring is a hard error so we never silently downgrade a
 * credential the user expected to be protected.
 *
 * No secret is ever placed in argv, logs, or warning/error text.
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.os.keyring.base,
  nextpas.core.os.keyring.intf,
  nextpas.core.sync;

type
  TSecretOrigin = (soNone, soKeyring, soFile);

  { Result of one secrets operation. Error non-empty means failure; Warning
    carries the non-fatal fallback note (e.g. keyring unavailable). }
  TSecretOutcome = record
    Found: Boolean;
    Secret: string;
    Origin: TSecretOrigin;
    Warning: string;
    Error: string;
  end;

  TSecrets = class
  private
    FHome: string;
    FStore: ISecretStore;
    FStoreProbed: Boolean;
    { R94：keyring 可用性探测会**起子进程**（Linux 是 secret-tool），一次
      `auth status` 实测会起 6 次、doctor 8 次，每次约 21ms —— 合计 126/168ms，
      正是 `--local-sources` 与 `--same-input` 里 to-request 段的主要成本。
      可用性在本进程内不会变，缓存一次即可。 }
    FAvailableProbed: Boolean;
    FAvailable: Boolean;
    FMutex: nextpas.core.sync.IMutex;
    function StoreOrFallback: ISecretStore;
    function Dir: string;
    function FilePath(const AAccount: string): string;
    function FileLoad(const AAccount: string; out ASecret, AError: string): Boolean;
    function FileStore(const AAccount, ASecret: string; out AError: string): Boolean;
    function FileDelete(const AAccount: string; out AError: string): Boolean;
    function FileList: TStringArray;
  public
    constructor Create(const AHome: string; const AStore: ISecretStore = nil);
    destructor Destroy; override;
    function KeyringAvailable: Boolean;
    function Store(const AAccount, ASecret: string): TSecretOutcome;
    function Load(const AAccount: string): TSecretOutcome;
    function Delete(const AAccount: string): TSecretOutcome;
    function List: TStringArray;
    { A02b/A01: move one 0600 fallback secret into the keyring, then remove
      the file. Store-first: failure leaves the file untouched. }
    function MigrateAccountToKeyring(const AAccount: string;
      out AMigrated: Boolean; out AError: string): Boolean;
  end;

const
  kSecretsService = 'code888';
  kSecretAccountMaxLen = 128;
  kSecretValueMaxLen = 64 * 1024;

{ Account names are used as file names, so only a conservative alphabet is
  accepted: letters/digits/dot/underscore/colon/hyphen; empty, over-long,
  dot-only, traversal, separators and NUL are rejected. }
function SecretAccountValid(const AAccount: string): Boolean;
function SecretOriginName(AOrigin: TSecretOrigin): string;

{ Read a 0600 secret file (provider.key_file or the file fallback). Shared by
  the CLI config path and TSecrets so the permission/empty checks have one
  implementation. ALabel prefixes the error text. }
function SecretFileReadChecked(const APath, ALabel: string;
  out ASecret, AError: string): Boolean;
{ R174: display form for a secret-bearing path. Ordinary paths stay readable;
  values carrying sk-/sk_/ghp_/xoxb-/Bearer/token= are masked to the last 4. }
function SecretDisplayPath(const APath: string): string;

implementation

uses
  nextpas.core.bytes.ops,
  nextpas.core.fs,
  nextpas.core.fs.base,
  nextpas.core.os.env,
  nextpas.core.path,
  nextpas.core.text.conv,
  nextpas.core.os.keyring;

const
  kSecretsDirName = 'secrets';
  kSecretsBackendEnv = 'CODE888_SECRETS_BACKEND';

function ForceFileBackend: Boolean;
var
  L: string;
begin
  L := LowerCase(Trim(GetEnv(kSecretsBackendEnv)));
  Result := L = 'file';
end;

function SecretOriginName(AOrigin: TSecretOrigin): string;
begin
  case AOrigin of
    soNone: Result := 'none';
    soKeyring: Result := 'keyring';
    soFile: Result := 'file';
  end;
end;

function SecretAccountValid(const AAccount: string): Boolean;
var
  I: Integer;
  C: Char;
begin
  Result := False;
  if (AAccount = '') or (Length(AAccount) > kSecretAccountMaxLen) then
    Exit;
  if (AAccount = '.') or (AAccount = '..') then
    Exit;
  for I := 1 to Length(AAccount) do
  begin
    C := AAccount[I];
    if not (((C >= 'A') and (C <= 'Z')) or ((C >= 'a') and (C <= 'z')) or
            ((C >= '0') and (C <= '9')) or (C = '.') or (C = '_') or
            (C = ':') or (C = '-')) then
      Exit;
  end;
  Result := (Pos('..', AAccount) = 0);
end;

constructor TSecrets.Create(const AHome: string; const AStore: ISecretStore);
begin
  inherited Create;
  if AHome <> '' then
    FHome := AHome
  else
    FHome := GetEnv('HOME');
  FStore := AStore;
  FStoreProbed := AStore <> nil;
  FMutex := FutexMutex;
end;

destructor TSecrets.Destroy;
begin
  FStore := nil;
  FMutex := nil;
  inherited Destroy;
end;

function TSecrets.StoreOrFallback: ISecretStore;
begin
  FMutex.Acquire;
  try
    if not FStoreProbed then
    begin
      if ForceFileBackend then
        FStore := nil
      else
        FStore := NewSecretStore;
      FStoreProbed := True;
    end;
    Result := FStore;
  finally
    FMutex.Release;
  end;
end;

function TSecrets.KeyringAvailable: Boolean;
var
  LStore: ISecretStore;
begin
  LStore := StoreOrFallback;
  Result := (LStore <> nil) and LStore.Available;
end;

function TSecrets.Dir: string;
begin
  Result := PathJoin(PathJoin(FHome, '.code888'), kSecretsDirName);
end;

function TSecrets.FilePath(const AAccount: string): string;
begin
  Result := PathJoin(Dir, AAccount + '.secret');
end;

function SecretDisplayPath(const APath: string): string;
var
  L: string;
  I: Integer;
begin
  Result := APath;
  if APath = '' then
    Exit;
  L := LowerCase(APath);
  if (Pos('sk-', L) = 0) and (Pos('sk_', L) = 0) and
     (Pos('ghp_', L) = 0) and (Pos('xoxb-', L) = 0) and
     (Pos('bearer ', L) = 0) and (Pos('token=', L) = 0) then
    Exit;
  if System.Length(APath) <= 4 then
    Exit('****');
  Result := '';
  for I := 1 to System.Length(APath) - 4 do
    Result := Result + '*';
  Result := Result + System.Copy(APath, System.Length(APath) - 3, 4);
end;

function SecretFileReadChecked(const APath, ALabel: string;
  out ASecret, AError: string): Boolean;
var
  LInfo: TFileInfo;
  LDisplay: string;
begin
  Result := False;
  ASecret := '';
  AError := '';
  LDisplay := SecretDisplayPath(APath);
  if not FileExists(APath) then
  begin
    AError := ALabel + ' not found: ' + LDisplay;
    Exit;
  end;
  LInfo := Stat(APath);
  if Integer(LInfo.Permission) <> Integer(PermOwnerRead or PermOwnerWrite) then
  begin
    AError := ALabel + ' must be 0600: ' + LDisplay;
    Exit;
  end;
  try
    ASecret := Trim(ReadFileText(APath));
  except
    AError := ALabel + ' cannot be read: ' + LDisplay;
    Exit;
  end;
  if ASecret = '' then
  begin
    AError := ALabel + ' is empty: ' + LDisplay;
    Exit;
  end;
  Result := True;
end;

function TSecrets.FileLoad(const AAccount: string;
  out ASecret, AError: string): Boolean;
begin
  ASecret := '';
  AError := '';
  Result := SecretFileReadChecked(FilePath(AAccount),
    'secrets: file fallback', ASecret, AError);
end;

function TSecrets.FileStore(const AAccount, ASecret: string;
  out AError: string): Boolean;
var
  LDir, LPath: string;
begin
  Result := False;
  AError := '';
  LDir := Dir;
  try
    if not Exists(LDir) then
      MkdirAll(LDir, PermOwnerRead or PermOwnerWrite or PermOwnerExec);
    Chmod(LDir, PermOwnerRead or PermOwnerWrite or PermOwnerExec);
    LPath := FilePath(AAccount);
    WriteAtomic(LPath, StringToBytes(ASecret),
      PermOwnerRead or PermOwnerWrite);
  except
    AError := 'secrets: cannot write file fallback: ' + LPath;
    Exit;
  end;
  Result := True;
end;

function TSecrets.FileDelete(const AAccount: string;
  out AError: string): Boolean;
var
  LPath: string;
begin
  Result := False;
  AError := '';
  LPath := FilePath(AAccount);
  if not FileExists(LPath) then
    Exit;
  try
    Remove(LPath);
  except
    AError := 'secrets: cannot delete file fallback: ' + LPath;
    Exit;
  end;
  Result := True;
end;

function TSecrets.FileList: TStringArray;
var
  LDir: string;
  LEntries: TDirEntryArray;
  I, N: Integer;
  LName: string;
begin
  Result := nil;
  LDir := Dir;
  if not Exists(LDir) then
    Exit;
  LEntries := ReadDir(LDir);
  N := 0;
  SetLength(Result, Length(LEntries));
  for I := 0 to High(LEntries) do
  begin
    if LEntries[I].IsDir then
      Continue;
    LName := LEntries[I].Name;
    if (Length(LName) > 7) and (Copy(LName, Length(LName) - 6, 7) = '.secret') then
    begin
      LName := Copy(LName, 1, Length(LName) - 7);
      if SecretAccountValid(LName) then
      begin
        Result[N] := LName;
        Inc(N);
      end;
    end;
  end;
  SetLength(Result, N);
end;

function TSecrets.Store(const AAccount, ASecret: string): TSecretOutcome;
var
  LStore: ISecretStore;
  LFallback: Boolean;
begin
  Result := Default(TSecretOutcome);
  Result.Origin := soNone;
  if not SecretAccountValid(AAccount) then
  begin
    Result.Error := 'secrets: invalid account name';
    Exit;
  end;
  if (ASecret = '') or (Length(ASecret) > kSecretValueMaxLen) or
     (Pos(#0, ASecret) > 0) then
  begin
    Result.Error := 'secrets: secret is empty, too long, or contains NUL';
    Exit;
  end;
  LStore := StoreOrFallback;
  LFallback := (LStore = nil) or (not LStore.Available);
  if LFallback then
    Result.Warning := 'keyring unavailable; using 0600 file fallback'
  else
  begin
    try
      LStore.Store(kSecretsService, AAccount, ASecret);
      Result.Found := True;
      Result.Origin := soKeyring;
      Exit;
    except
      on E: ESecretStoreError do
      begin
        if E.Kind <> ssekUnavailable then
        begin
          Result.Error := 'secrets: keyring store failed (' +
            SecretStoreErrorKindName(E.Kind) + ')';
          Exit;
        end;
        Result.Warning := 'keyring unavailable; using 0600 file fallback';
      end;
    end;
  end;
  if FileStore(AAccount, ASecret, Result.Error) then
  begin
    Result.Found := True;
    Result.Origin := soFile;
  end;
end;

function TSecrets.Load(const AAccount: string): TSecretOutcome;
var
  LStore: ISecretStore;
  LFound: Boolean;
begin
  Result := Default(TSecretOutcome);
  Result.Origin := soNone;
  if not SecretAccountValid(AAccount) then
  begin
    Result.Error := 'secrets: invalid account name';
    Exit;
  end;
  LStore := StoreOrFallback;
  if (LStore <> nil) and LStore.Available then
  begin
    try
      LFound := LStore.Load(kSecretsService, AAccount, Result.Secret);
      if LFound then
      begin
        Result.Found := True;
        Result.Origin := soKeyring;
        Exit;
      end;
      Result.Secret := '';
    except
      on E: ESecretStoreError do
      begin
        if E.Kind <> ssekUnavailable then
        begin
          Result.Error := 'secrets: keyring load failed (' +
            SecretStoreErrorKindName(E.Kind) + ')';
          Exit;
        end;
        Result.Warning := 'keyring unavailable; using 0600 file fallback';
      end;
    end;
  end
  else
    Result.Warning := 'keyring unavailable; using 0600 file fallback';
  Result.Found := FileLoad(AAccount, Result.Secret, Result.Error);
  if Result.Found then
    Result.Origin := soFile
  else if Pos('not found', Result.Error) > 0 then
  begin
    { Missing fallback = absent, not a storage failure. Permission/read/empty
      errors remain visible so status can report a real fault. }
    Result.Error := '';
    Result.Secret := '';
  end;
end;

function TSecrets.Delete(const AAccount: string): TSecretOutcome;
var
  LStore: ISecretStore;
  LKeyringDeleted, LFileDeleted: Boolean;
  LError: string;
begin
  Result := Default(TSecretOutcome);
  Result.Origin := soNone;
  if not SecretAccountValid(AAccount) then
  begin
    Result.Error := 'secrets: invalid account name';
    Exit;
  end;
  LKeyringDeleted := False;
  LStore := StoreOrFallback;
  if (LStore <> nil) and LStore.Available then
  begin
    try
      LKeyringDeleted := LStore.Delete(kSecretsService, AAccount);
    except
      on E: ESecretStoreError do
      begin
        if E.Kind <> ssekUnavailable then
        begin
          Result.Error := 'secrets: keyring delete failed (' +
            SecretStoreErrorKindName(E.Kind) + ')';
          Exit;
        end;
        Result.Warning := 'keyring unavailable; using 0600 file fallback';
      end;
    end;
  end
  else
    Result.Warning := 'keyring unavailable; using 0600 file fallback';
  LFileDeleted := FileDelete(AAccount, LError);
  if LError <> '' then
  begin
    Result.Error := LError;
    Exit;
  end;
  Result.Found := LKeyringDeleted or LFileDeleted;
  if LKeyringDeleted then
    Result.Origin := soKeyring
  else if LFileDeleted then
    Result.Origin := soFile;
end;

function TSecrets.MigrateAccountToKeyring(const AAccount: string;
  out AMigrated: Boolean; out AError: string): Boolean;
var
  LStore: ISecretStore;
  LSecret, LErr: string;
begin
  AMigrated := False;
  AError := '';
  if not SecretAccountValid(AAccount) then
  begin
    AError := 'secrets: invalid account name';
    Exit(False);
  end;
  if not FileExists(FilePath(AAccount)) then
    Exit(True);
  if not KeyringAvailable then
  begin
    AError := 'secrets: keyring unavailable';
    Exit(False);
  end;
  if not FileLoad(AAccount, LSecret, LErr) then
  begin
    AError := LErr;
    Exit(False);
  end;
  LStore := StoreOrFallback;
  if (LStore = nil) or (not LStore.Available) then
  begin
    AError := 'secrets: keyring unavailable';
    Exit(False);
  end;
  try
    LStore.Store(kSecretsService, AAccount, LSecret);
  except
    on E: ESecretStoreError do
    begin
      AError := 'secrets: keyring store failed (' +
        SecretStoreErrorKindName(E.Kind) + ')';
      Exit(False);
    end;
  end;
  if not FileDelete(AAccount, LErr) then
  begin
    AError := LErr;
    Exit(False);
  end;
  AMigrated := True;
  Result := True;
end;

function TSecrets.List: TStringArray;
var
  LStore: ISecretStore;
  LEntries: TSecretEntryArray;
  I, J, N: Integer;
  LFiles: TStringArray;
  LDuplicate: Boolean;
begin
  Result := nil;
  LStore := StoreOrFallback;
  if (LStore <> nil) and LStore.Available then
  begin
    try
      LEntries := LStore.List(kSecretsService);
      SetLength(Result, Length(LEntries));
      for I := 0 to High(LEntries) do
        Result[I] := LEntries[I].User;
      N := Length(Result);
    except
      on E: ESecretStoreError do
      begin
        if E.Kind <> ssekUnavailable then
          Exit; { List has no warning channel; caller sees keyring-only view. }
        N := 0;
      end;
    end;
  end
  else
    N := 0;
  LFiles := FileList;
  for I := 0 to High(LFiles) do
  begin
    LDuplicate := False;
    for J := 0 to N - 1 do
      if Result[J] = LFiles[I] then
        LDuplicate := True;
    if LDuplicate then
      Continue;
    if N >= Length(Result) then
      SetLength(Result, N + Length(LFiles));
    Result[N] := LFiles[I];
    Inc(N);
  end;
  SetLength(Result, N);
end;
end.
