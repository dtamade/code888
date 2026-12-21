unit code888.cli.initops;

{**
 * A04 `code888 init` — first-run onboarding state machine.
 *
 * Detect OS/TTY/network, choose provider/model/profile, store the key through
 * A01, write a minimal config atomically, run a fake smoke turn, and print the
 * next commands. `--non-interactive` writes a fake-provider config without
 * prompts; `--force` replaces an existing config after a 0600 backup; any
 * failure before the atomic rename leaves the existing config untouched.
 * No secret is written to config, argv, stdout or stderr.
 *}

{$I nextpas.core.settings.inc}

interface

uses
  code888.config;

type
  TInitDecision = (idExisting, idCreateFake, idCreateReal, idNoTTY,
    idOffline, idBadProvider, idBadProfile, idBadModel);

  TInitProbe = record
    HasConfig: Boolean;
    Force: Boolean;
    NonInteractive: Boolean;
    IsTTY: Boolean;
    Offline: Boolean;
    Online: Boolean;
    Provider: string;
    Profile: string;
  end;

  TInitOptions = record
    NonInteractive: Boolean;
    Force: Boolean;
    Offline: Boolean;
    SkipSmoke: Boolean;
    ApiKeyStdin: Boolean;
    Provider: string;
    Model: string;
    Profile: string;
    ImportFrom: string;
  end;

{ Pure decision layer (tested without IO). }
function DecideInit(const AProbe: TInitProbe): TInitDecision;
function InitProfileValid(const AProfile: string): Boolean;

{ A04 TUI hook: no user config + fake provider + TTY + not opt-out. }
function InitAutoNeeded(const AConfigPath: string): Boolean;

{ CLI entry. AProviderArg/AModelArg/AProfileArg are the globally extracted
  --provider/--model/--profile values; ARest carries init-only flags. }
function CliInit(const ARest: array of string; const AFmt: string;
  ACfg: TConfig; const AProviderArg, AModelArg, AProfileArg: string;
  AProviderSeen: Boolean): Integer;

implementation

uses
  nextpas.core.base,
  nextpas.core.exception,
  nextpas.core.fs,
  nextpas.core.fs.base,
  nextpas.core.bytes.ops,
  nextpas.core.json,
  nextpas.core.json.types,
  nextpas.core.json.value,
  nextpas.core.net,
  nextpas.core.os.env,
  nextpas.core.path,
  nextpas.core.platform,
  nextpas.core.platform.console,
  nextpas.core.text.conv,
  code888.auth,
  code888.secrets,
  code888.session,
  code888.provider.catalog,
  code888.provider.assemble,
  code888.workspace.permission,
  code888.cli.analyze,
  code888.cli.authops,
  code888.cli.base,
  code888.cli.opencode,
  code888.cli.support,
  code888.tools.mcp.config;

const
  kInitProviders: array[0..4] of string =
    ('fake', 'anthropic', 'openai', 'gemini', 'grok');
  kInitProfiles: array[0..2] of string =
    ('read-only', 'workspace', 'full-access');

function InitProfileValid(const AProfile: string): Boolean;
var
  I: Integer;
  L: string;
begin
  L := LowerCase(Trim(AProfile));
  Result := False;
  for I := 0 to High(kInitProfiles) do
    if L = kInitProfiles[I] then
      Exit(True);
end;

function DecideInit(const AProbe: TInitProbe): TInitDecision;
var
  LProvider, LFamily: string;
begin
  if AProbe.HasConfig and (not AProbe.Force) then
    Exit(idExisting);
  LProvider := Trim(AProbe.Provider);
  LFamily := AuthFamilyOf(LProvider);
  if (LProvider <> '') and (not (LFamily = 'fake')) and
    (not (LFamily = 'replay')) then
  begin
    if (LFamily <> 'anthropic') and (LFamily <> 'openai') and
      (LFamily <> 'gemini') and (LFamily <> 'grok') then
      Exit(idBadProvider);
  end;
  if (AProbe.Profile <> '') and (not InitProfileValid(AProbe.Profile)) then
    Exit(idBadProfile);
  if (not AProbe.NonInteractive) and (not AProbe.IsTTY) then
    Exit(idNoTTY);
  if (LFamily <> 'fake') and (LFamily <> 'replay') and
    (not AProbe.NonInteractive) and AProbe.Offline then
    Exit(idOffline);
  if (LFamily = 'fake') or (LFamily = 'replay') or (LProvider = '') then
    Exit(idCreateFake);
  Result := idCreateReal;
end;

function InitAutoNeeded(const AConfigPath: string): Boolean;
begin
  Result := (GetEnv('CODE888_NO_ONBOARD') <> '1') and
    (not FileExists(AConfigPath)) and platform_console_is_terminal(0) and
    (AuthFamilyOf(ConfiguredProviderName) = 'fake');
end;

function TomlQuote(const AText: string): string;
var
  I: Integer;
  L: string;
begin
  L := AText;
  Result := '';
  for I := 1 to Length(L) do
  begin
    if (L[I] = '"') or (L[I] = '\') then
      Result := Result + '\';
    Result := Result + L[I];
  end;
end;

function ConfigText(const AProvider, AModel, AProfile: string): string;
begin
  Result := 'schema_version = 1' + #10 +
    { provider.name 是「我选了哪家」的唯一持久化位置：没有它，后续运行只能
      从 --provider/环境变量猜，用户 init 配好的 anthropic 会被静默丢弃。 }
    'provider.name = "' + TomlQuote(AProvider) + '"' + #10 +
    'provider.model = "' + TomlQuote(AModel) + '"' + #10 +
    'permission.profile = "' + TomlQuote(AProfile) + '"' + #10;
end;

function BoolText(const AValue: Boolean): string; forward;
function BackupConfig(const APath: string; out AErr: string): Boolean; forward;

{ R185：从 opencode 配置导入 provider/model/baseURL/key。
  只读发现；key 仅进 0600 secrets，不打印、不写 config。 }
function CliImportOpenCode(const AOpts: TInitOptions; const AFmt: string): Integer;
var
  PathCfg, TmpCfg, Text, Profile, Err, StatusDetail: string;
  Ep: TOpencodeEndpoint;
  McpServers: TOpencodeMcpArray;
  McpStats: TOpencodeMcpStats;
  McpJson, OneJson, McpErr, McpText: string;
  Defs: TMcpConfigDefArray;
  I, McpImported: Integer;
  Sec: TSecrets;
  Status: TAuthStatus;
begin
  if AOpts.ImportFrom <> 'opencode' then
  begin
    WriteLn(StdErr, 'error: init: unsupported --import "', AOpts.ImportFrom,
      '" (only opencode)');
    Exit(1);
  end;
  Profile := AOpts.Profile;
  if Profile = '' then
    Profile := 'workspace';
  if not InitProfileValid(Profile) then
  begin
    WriteLn(StdErr, 'error: init: profile must be read-only|workspace|full-access');
    Exit(1);
  end;
  if not DiscoverOpencodeEndpoint(Ep, Err) then
  begin
    WriteLn(StdErr, 'error: init: ', Err);
    Exit(1);
  end;
  PathCfg := PathJoinN([Code888Home, 'config.toml']);
  if FileExists(PathCfg) and (not AOpts.Force) then
  begin
    WriteLn(StdErr, 'error: init: existing config: ', PathCfg);
    WriteLn(StdErr, 'hint: code888 init --import opencode --force');
    Exit(1);
  end;
  StatusDetail := '';
  if Ep.ApiKey <> '' then
  begin
    Sec := TSecrets.Create('');
    try
      if not AuthStoreApiKey(Sec, 'openai_compat', Ep.ApiKey, Status, Err) then
      begin
        WriteLn(StdErr, 'error: init: import key: ', Err);
        Exit(1);
      end;
      StatusDetail := Status.Detail;
    finally
      Sec.Free;
    end;
  end;
  { R187：同一份 opencode 配置里的 local MCP server 一并导入；remote 需要
    code888 尚未实现的 HTTP transport，跳过并计数，不静默丢。 }
  McpJson := '';
  McpImported := 0;
  if DiscoverOpencodeMcp(McpServers, McpStats, McpErr) then
    for I := 0 to High(McpServers) do
    begin
      OneJson := OpencodeMcpServerJson(McpServers[I]);
      Defs := nil;
      if McpParseServers('[' + OneJson + ']', Defs, McpErr) then
      begin
        McpText := '[' + OneJson + ']';
        if McpJson = '' then
          McpJson := McpText
        else
          McpJson := Copy(McpJson, 1, Length(McpJson) - 1) + ',' +
            Copy(McpText, 2, High(Integer));
        Inc(McpImported);
      end
      else
        Inc(McpStats.Invalid);
    end;
  MkdirAll(Code888Home, TFilePermission($1C0));
  Text := 'schema_version = 1' + #10 +
    'provider.name = "openai_compat"' + #10 +
    'provider.base_url = "' + TomlQuote(Ep.BaseURL) + '"' + #10 +
    'provider.model = "' + TomlQuote(Ep.ModelId) + '"' + #10 +
    'permission.profile = "' + TomlQuote(Profile) + '"' + #10;
  if McpJson <> '' then
    Text := Text + 'mcp.servers = "' + TomlQuote(McpJson) + '"' + #10;
  TmpCfg := PathCfg + '.import.tmp';
  try
    WriteAtomic(TmpCfg, StringToBytes(Text), TFilePermission($180));
  except
    WriteLn(StdErr, 'error: init: cannot write config');
    Exit(1);
  end;
  if FileExists(PathCfg) and AOpts.Force then
  begin
    if not BackupConfig(PathCfg, Err) then
    begin
      Remove(TmpCfg);
      WriteLn(StdErr, 'error: init: ', Err);
      Exit(1);
    end;
  end;
  try
    Rename(TmpCfg, PathCfg);
  except
    Remove(TmpCfg);
    WriteLn(StdErr, 'error: init: cannot install config');
    Exit(1);
  end;
  if AFmt = 'json' then
    WriteLn('{"schema_version":1,"status":"imported","config":"', PathCfg,
      '","provider":"openai_compat","model":"', Ep.ModelId,
      '","base_url":"', CliSafeEndpoint(Ep.BaseURL), '","key_imported":',
      BoolText(Ep.ApiKey <> ''), ',"mcp_imported":', IntToStr(McpImported), '}')
  else
  begin
    WriteLn('imported opencode: ', Ep.Provider, '/', Ep.ModelId);
    WriteLn('  base_url: ', CliSafeEndpoint(Ep.BaseURL));
    if Ep.ApiKey <> '' then
      WriteLn('  key: imported to 0600 store (not printed)')
    else
      WriteLn('  key: none found; set CODE888_OPENAI_API_KEY or run login');
    if StatusDetail <> '' then
      WriteLn(StdErr, 'warning: ', StatusDetail);
    if McpStats.Total > 0 then
      WriteLn('  mcp: ', McpImported, ' imported; ', McpStats.Remote,
        ' remote skipped; ', McpStats.Disabled, ' disabled; ',
        McpStats.Invalid, ' invalid');
    WriteLn('next: code888 analyze "hello"');
  end;
  Result := 0;
end;

function ParseInitArgs(const ARest: array of string; out AOpts: TInitOptions;
  out AErr: string): Boolean;
var
  I: Integer;
  A: string;
begin
  AOpts := Default(TInitOptions);
  AErr := '';
  I := 0;
  while I <= High(ARest) do
  begin
    A := ARest[I];
    if A = '--non-interactive' then
      AOpts.NonInteractive := True
    else if A = '--force' then
      AOpts.Force := True
    else if A = '--offline' then
      AOpts.Offline := True
    else if A = '--skip-smoke' then
      AOpts.SkipSmoke := True
    else if A = '--api-key-stdin' then
      AOpts.ApiKeyStdin := True
    else if A = '--import' then
    begin
      if I >= High(ARest) then
      begin
        AErr := '--import requires a value (opencode)';
        Exit(False);
      end;
      Inc(I);
      AOpts.ImportFrom := ARest[I];
    end
    else if A = '--provider' then
    begin
      if I >= High(ARest) then
      begin
        AErr := '--provider requires a value';
        Exit(False);
      end;
      Inc(I);
      AOpts.Provider := ARest[I];
    end
    else if A = '--model' then
    begin
      if I >= High(ARest) then
      begin
        AErr := '--model requires a value';
        Exit(False);
      end;
      Inc(I);
      AOpts.Model := ARest[I];
    end
    else if A = '--profile' then
    begin
      if I >= High(ARest) then
      begin
        AErr := '--profile requires a value';
        Exit(False);
      end;
      Inc(I);
      AOpts.Profile := ARest[I];
    end
    else if (A <> '') and (A[1] = '-') then
    begin
      AErr := 'unknown flag: ' + A;
      Exit(False);
    end
    else
    begin
      AErr := 'unexpected argument: ' + A;
      Exit(False);
    end;
    Inc(I);
  end;
  Result := True;
end;

function ReadOneLine(out AValue, AErr: string): Boolean;
begin
  AValue := '';
  AErr := '';
  try
    ReadLn(AValue);
    AValue := Trim(AValue);
    Result := True;
  except
    AErr := 'stdin read failed';
    Result := False;
  end;
end;

function ParseChoiceNumber(const AText: string; out ANumber: Integer): Boolean;
var
  LCode: Integer;
begin
  ANumber := 0;
  Val(AText, ANumber, LCode);
  Result := LCode = 0;
end;

function BoolText(const AValue: Boolean): string;
begin
  if AValue then
    Result := 'true'
  else
    Result := 'false';
end;

function PromptChoice(const APrompt: string; const AChoices: array of string;
  const ADefault: string; out AValue, AErr: string): Boolean;
var
  I, LNum: Integer;
  LInput: string;
  LDefault: string;
begin
  AValue := '';
  AErr := '';
  WriteLn(APrompt);
  for I := 0 to High(AChoices) do
    WriteLn('  ', I + 1, ') ', AChoices[I]);
  LDefault := ADefault;
  if LDefault = '' then
    LDefault := AChoices[0];
  Write('choice [', LDefault, ']: ');
  Flush(Output);
  if not ReadOneLine(LInput, AErr) then
    Exit(False);
  if LInput = '' then
  begin
    AValue := LDefault;
    Exit(True);
  end;
  if ParseChoiceNumber(LInput, LNum) and (LNum >= 1) and
    (LNum <= Length(AChoices)) then
  begin
    AValue := AChoices[LNum - 1];
    Exit(True);
  end;
  for I := 0 to High(AChoices) do
    if LowerCase(LInput) = LowerCase(AChoices[I]) then
    begin
      AValue := AChoices[I];
      Exit(True);
    end;
  AErr := 'invalid choice: ' + LInput;
  Result := False;
end;

function ProbeNetwork(const AHost: string): Boolean;
var
  LConn: ITcpStream;
  LHost: string;
begin
  LHost := Trim(AHost);
  { AHost = '' 表示内置 provider（fake/replay），不需要网络——按可达处理，
    不要因为「不知道探哪里」就判死（旧实现硬编码 1.1.1.1:443，在 Cloudflare
    DNS 被挡但 API 可达的网络下会把真 provider 误判成离线）。 }
  if LHost = '' then
    Exit(True);
  try
    LConn := TcpConnect(LHost, 443, 2000);
    Result := LConn <> nil;
  except
    Result := False;
  end;
end;

function BackupConfig(const APath: string; out AErr: string): Boolean;
var
  LBytes: TBytes;
begin
  AErr := '';
  try
    LBytes := ReadFile(APath);
    WriteAtomic(APath + '.bak', LBytes, TFilePermission($180));
    Result := True;
  except
    AErr := 'config backup failed';
    Result := False;
  end;
end;

function CliInit(const ARest: array of string; const AFmt: string;
  ACfg: TConfig; const AProviderArg, AModelArg, AProfileArg: string;
  AProviderSeen: Boolean): Integer;
var
  Opts: TInitOptions;
  Err, Provider, Model, Profile, Family, PathCfg, TmpCfg: string;
  Probe: TInitProbe;
  Decision: TInitDecision;
  Sec: TSecrets;
  Key: string;
  Models: TStringArray;
  Status: TAuthStatus;
  Text: string;
  CfgTmp: TConfig;
  SmokeRc: Integer;
  I: Integer;
begin
  if not ParseInitArgs(ARest, Opts, Err) then
  begin
    WriteLn(StdErr, 'error: init: ', Err);
    Exit(1);
  end;
  if Opts.ImportFrom <> '' then
    Exit(CliImportOpenCode(Opts, AFmt));
  if AProviderSeen and (Opts.Provider = '') then
    Opts.Provider := AProviderArg;
  if Opts.Model = '' then
    Opts.Model := AModelArg;
  if Opts.Profile = '' then
    Opts.Profile := AProfileArg;
  PathCfg := PathJoinN([Code888Home, 'config.toml']);
  Probe.HasConfig := FileExists(PathCfg);
  Probe.Force := Opts.Force;
  Probe.NonInteractive := Opts.NonInteractive;
  Probe.IsTTY := platform_console_is_terminal(0);
  Probe.Offline := Opts.Offline;
  Probe.Online := not Opts.Offline;
  Probe.Provider := Trim(Opts.Provider);
  Probe.Profile := Trim(Opts.Profile);
  { Existing config is the first decision: never prompt before the no-overwrite
    guard (A04 reentrant by design). }
  Decision := DecideInit(Probe);
  if Decision = idExisting then
  begin
    if AFmt = 'json' then
      WriteLn('{"schema_version":1,"status":"existing","config":"',
        PathCfg, '"}')
    else
    begin
      WriteLn('existing config: ', PathCfg);
      WriteLn('next: code888 doctor');
      WriteLn('to replace: code888 init --force');
    end;
    Exit(0);
  end;
  if (Probe.Provider = '') and (not Probe.NonInteractive) and Probe.IsTTY then
  begin
    if not PromptChoice('Select provider:', kInitProviders, 'fake', Provider, Err) then
    begin
      WriteLn(StdErr, 'error: init: ', Err);
      Exit(2);
    end;
    Probe.Provider := Provider;
  end;
  Decision := DecideInit(Probe);
  case Decision of
    idExisting:
      begin
        WriteLn(StdErr, 'error: init: config appeared during init; rerun');
        Exit(2);
      end;
    idNoTTY:
      begin
        WriteLn(StdErr, 'error: init requires a TTY; use --non-interactive for CI');
        Exit(2);
      end;
    idOffline:
      begin
        WriteLn(StdErr, 'error: init: real provider login needs network; rerun when online or use --provider fake');
        Exit(2);
      end;
    idBadProvider:
      begin
        WriteLn(StdErr, 'error: init: unknown provider: ', Probe.Provider);
        Exit(1);
      end;
    idBadProfile:
      begin
        WriteLn(StdErr, 'error: init: profile must be read-only|workspace|full-access');
        Exit(1);
      end;
  else
    ;
  end;
  Provider := Trim(Probe.Provider);
  if Provider = '' then
  begin
    Provider := 'fake';
    if not Probe.NonInteractive then
    begin
      if not PromptChoice('Select provider:', kInitProviders, 'fake', Provider, Err) then
      begin
        WriteLn(StdErr, 'error: init: ', Err);
        Exit(2);
      end;
    end;
  end;
  Family := AuthFamilyOf(Provider);
  { 网络检查放在**选完 provider 之后、后续交互之前**：旧实现等用户选完
    provider + 权限档 + 模型（三次交互）才拒绝，且什么都不落盘，白走一遍。
    这里先判可达性，不可达就立刻给出替代路径并退出。 }
  if (Family <> 'fake') and (Family <> 'replay') and
    (not Probe.NonInteractive) and (not Opts.Offline) and
    (not ProbeNetwork(AuthApiHost(Family))) then
  begin
    WriteLn(StdErr, 'error: init: cannot reach ', AuthApiHost(Family),
      ':443 (provider ', Family, ')');
    WriteLn(StdErr, '  alternatives: --provider fake (smoke only), ',
      '--offline, or set the key and run `code888 login ', Family, '`');
    Exit(2);
  end;
  Profile := Trim(Probe.Profile);
  if Profile = '' then
  begin
    if (not Probe.NonInteractive) and Probe.IsTTY then
    begin
      if not PromptChoice('Select permission profile:', kInitProfiles,
        'workspace', Profile, Err) then
      begin
        WriteLn(StdErr, 'error: init: ', Err);
        Exit(2);
      end;
    end
    else
      Profile := 'workspace';
  end;
  if not InitProfileValid(Profile) then
  begin
    WriteLn(StdErr, 'error: init: profile must be read-only|workspace|full-access');
    Exit(1);
  end;
  Model := Trim(Opts.Model);
  if Model = '' then
    Model := CatalogDefaultForProvider(Family).Model;
  if (Model <> '') and (not Probe.NonInteractive) and Probe.IsTTY and
    (Opts.Model = '') then
  begin
    Models := CatalogModelsForProvider(Family);
    if Length(Models) > 1 then
    begin
      if not PromptChoice('Select model:', Models, Model, Model, Err) then
      begin
        WriteLn(StdErr, 'error: init: ', Err);
        Exit(2);
      end;
    end;
  end;
  if Model = '' then
  begin
    WriteLn(StdErr, 'error: init: no model for provider ', Family);
    Exit(1);
  end;
  if Decision = idCreateReal then
  begin
    if Probe.NonInteractive and (not Opts.ApiKeyStdin) then
    begin
      WriteLn(StdErr, 'error: init: non-interactive real provider requires --api-key-stdin');
      Exit(1);
    end;
    Sec := TSecrets.Create('');
    try
      if Opts.ApiKeyStdin then
      begin
        if (not ReadOneLine(Key, Err)) or (Key = '') then
        begin
          WriteLn(StdErr, 'error: init: --api-key-stdin requires a non-empty line');
          Exit(1);
        end;
      end
      else if not ReadSecretLine('API key (input hidden): ', Key, Err) then
      begin
        WriteLn(StdErr, 'error: init: ', Err);
        Exit(2);
      end;
      if not AuthStoreApiKey(Sec, Family, Key, Status, Err) then
      begin
        WriteLn(StdErr, 'error: init: ', Err);
        Exit(2);
      end;
      if Status.Detail <> '' then
        WriteLn(StdErr, 'warning: ', Status.Detail);
    finally
      Sec.Free;
    end;
  end;
  MkdirAll(Code888Home, TFilePermission($1C0));
  Text := ConfigText(Family, Model, Profile);
  TmpCfg := PathCfg + '.init.tmp';
  try
    WriteAtomic(TmpCfg, StringToBytes(Text), TFilePermission($180));
  except
    WriteLn(StdErr, 'error: init: cannot write config');
    Exit(2);
  end;
  CfgTmp := nil;
  try
    CfgTmp := TConfig.Create(TmpCfg);
  except
    Remove(TmpCfg);
    WriteLn(StdErr, 'error: init: generated config invalid');
    Exit(2);
  end;
  try
    if (not Opts.SkipSmoke) and (AFmt <> 'json') then
    begin
      SmokeRc := CliAnalyze(['hello'], csmNone, '', CfgTmp, 'plain', False,
        [], [], '', '', 'fake', True, ppWorkspace, True, True, '', '');
      CfgTmp := nil; { CliAnalyze owns/frees ACfg on the local path. }
      if SmokeRc <> 0 then
      begin
        Remove(TmpCfg);
        WriteLn(StdErr, 'error: init: fake smoke failed');
        Exit(2);
      end;
      WriteLn('smoke: fake ok');
    end;
  finally
    CfgTmp.Free;
  end;
  if FileExists(PathCfg) and Opts.Force then
  begin
    if not BackupConfig(PathCfg, Err) then
    begin
      Remove(TmpCfg);
      WriteLn(StdErr, 'error: init: ', Err);
      Exit(2);
    end;
  end;
  try
    Rename(TmpCfg, PathCfg);
  except
    Remove(TmpCfg);
    WriteLn(StdErr, 'error: init: cannot install config');
    Exit(2);
  end;
  if AFmt = 'json' then
    WriteLn('{"schema_version":1,"status":"ok","config":"', PathCfg,
      '","provider":"', Family, '","model":"', Model, '","profile":"',
      Profile, '","smoke":"', BoolText(not Opts.SkipSmoke and (AFmt <> 'json')),
      '"}')
  else
  begin
    WriteLn('config: ', PathCfg);
    WriteLn('provider: ', Family, ' model: ', Model, ' profile: ', Profile);
    { fake 档是**冒烟档**，不是可用配置：它对本机返回固定 fake-reply，不连任何
      模型。此前收尾只写「provider: fake」就转入 next，用户跑 analyze 拿到
      fake-reply 会以为功能正常（R61 的 doctor 误报是同一个根因的另一种表现）。
      这里必须自曝，并给出配置真实 provider 的可执行指引。 }
    if Family = 'fake' then
    begin
      WriteLn;
      WriteLn('note: the fake provider is a smoke-only default — it never calls a');
      WriteLn('      model and always replies "fake-reply". Configure a real one:');
      WriteLn('        code888 login                       (interactive)');
      WriteLn('        or export CODE888_CLAUDE_API_KEY / CODE888_OPENAI_API_KEY /');
      WriteLn('                  CODE888_GEMINI_API_KEY / CODE888_GROK_API_KEY');
      WriteLn('        then set provider.model in ', PathCfg);
      WriteLn('        code888 models                      (list known models)');
    end;
    WriteLn('next:');
    WriteLn('  code888 auth status');
    WriteLn('  code888 analyze --provider ', Family, ' "hello"');
    WriteLn('  code888 tui');
  end;
  Result := 0;
end;

end.
