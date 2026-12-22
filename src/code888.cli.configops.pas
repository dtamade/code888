{ code888.cli.configops — `config schema` / `config migrate`（LR-41/LR-44）

  schema 是 BuildCliConfigSchema 的机器可读出口（键/类型/边界/枚举/互斥），
  文档生成与门禁从这里取真值；migrate 只做 0.2.0 的格式版本收敛：
  缺 `schema_version` 时补 1，未来版本拒绝，未知键列出但不擅自删除。

  本单元零 RTL；文件读写经 nextpas.core.fs，退出码沿 CLI 约定
  （0 ok / 1 usage / 2 IO / 3 config）。
}
unit code888.cli.configops;

{$I nextpas.core.settings.inc}

interface

uses
  code888.config;

function CliConfig(const ARest: array of string; const AFmt: string): Integer;

implementation

uses
  nextpas.core.base,
  nextpas.core.exception,
  nextpas.core.fs,
  nextpas.core.path,
  nextpas.core.text.conv,
  nextpas.core.json.builder,
  code888.session,
  code888.cli.support;

function KindText(AKind: TConfigValueKind): string;
begin
  case AKind of
    cvInt: Result := 'int';
    cvBool: Result := 'bool';
    cvFloat: Result := 'float';
    cvStrArray: Result := 'array';
  else
    Result := 'str';
  end;
end;

function ConstraintText(const R: TConfigRule): string;
var
  I: Integer;
begin
  Result := '';
  if Length(R.Enum) > 0 then
  begin
    Result := 'enum:';
    for I := 0 to High(R.Enum) do
    begin
      if I > 0 then
        Result := Result + '|';
      Result := Result + R.Enum[I];
    end;
  end
  else if R.Kind = cvInt then
  begin
    if (R.Min = 0) and (R.Max = 0) then
      Result := ''
    else if R.Max = 0 then
      Result := '>=' + IntToStr(R.Min)
    else
      Result := IntToStr(R.Min) + '..' + IntToStr(R.Max);
  end
  else if R.Pattern <> '' then
    Result := 'pattern:' + R.Pattern;
  if R.MutualEx <> '' then
  begin
    if Result <> '' then
      Result := Result + '; ';
    Result := Result + 'mutex:' + R.MutualEx;
  end;
end;

function DefaultTextOf(const AKey: string): string;
var
  Spec: TConfigKeySpec;
begin
  if TryExtendedConfigKeySpec(AKey, Spec) then
    Result := Spec.DefaultText
  else if AKey = 'schema_version' then
    Result := '1'
  else
    Result := '';
end;

procedure EmitSchemaJson(const ASchema: TConfigSchema);
var
  B: IJsonBuilder;
  I, J: Integer;
begin
  B := JsonBuilder(1024);
  B.BeginObject;
  B.Key('formatVersion');
  B.Int(1);
  B.Key('keyCount');
  B.Int(Length(ASchema));
  B.Key('keys');
  B.BeginArray;
  for I := 0 to High(ASchema) do
  begin
    B.BeginObject;
    B.Key('key');
    B.Str(ASchema[I].Key);
    B.Key('type');
    B.Str(KindText(ASchema[I].Kind));
    B.Key('required');
    B.Bool(ASchema[I].Required);
    B.Key('min');
    B.Int(ASchema[I].Min);
    B.Key('max');
    B.Int(ASchema[I].Max);
    B.Key('constraint');
    B.Str(ConstraintText(ASchema[I]));
    B.Key('default');
    B.Str(DefaultTextOf(ASchema[I].Key));
    B.Key('mutex');
    B.Str(ASchema[I].MutualEx);
    B.Key('enum');
    B.BeginArray;
    for J := 0 to High(ASchema[I].Enum) do
      B.Str(ASchema[I].Enum[J]);
    B.EndArray;
    B.EndObject;
  end;
  B.EndArray;
  B.EndObject;
  WriteLn(B.ToString);
end;

procedure EmitSchemaPlain(const ASchema: TConfigSchema);
var
  I: Integer;
begin
  for I := 0 to High(ASchema) do
    WriteLn(ASchema[I].Key + #9 + KindText(ASchema[I].Kind) + #9 +
      ConstraintText(ASchema[I]) + #9 + DefaultTextOf(ASchema[I].Key));
end;

function HasSchemaVersionLine(const AText: string): Boolean;
begin
  { 行首判定（TOML 注释以 # 开头，故不会把注释误判为键）；避免为一行
    扫描引入额外容器。 }
  Result := (Pos('schema_version', AText) = 1) or
    (Pos(#10 + 'schema_version', AText) > 0) or
    (Pos(#13#10 + 'schema_version', AText) > 0);
end;

function MigrateConfig(const APath, AFmt: string; AWrite: Boolean): Integer;
var
  Text, Ei: string;
  Cfg: TConfig;
  Err: TStringArray;
  Schema: TConfigSchema;
  I, Unknown: Integer;
  Why: string;
begin
  if not Exists(APath) then
  begin
    WriteLn(StdErr, 'error: config migrate: no such file: ' + APath);
    Exit(2);
  end;
  try
    Text := ReadFileText(APath);
  except
    on E: Exception do
    begin
      WriteLn(StdErr, 'error: config migrate: read: ' + E.Message);
      Exit(2);
    end;
  end;
  Schema := BuildCliConfigSchema;
  Unknown := 0;
  try
    Cfg := TConfig.Create(APath);
    try
      Err := Cfg.Validate(Schema, True);
    finally
      Cfg.Free;
    end;
  except
    on E: Exception do
    begin
      WriteLn(StdErr, 'error: config migrate: ', E.Message);
      Exit(3);
    end;
  end;
  for I := 0 to High(Err) do
    if Pos('unknown key', Err[I]) > 0 then
      Inc(Unknown);
  if HasSchemaVersionLine(Text) then
  begin
    if AFmt = 'json' then
      WriteLn('{"status":"current","path":"' + APath + '","changes":[],"unknown":' +
        IntToStr(Unknown) + '}')
    else
      WriteLn('config: up to date (schema_version present): ' + APath);
    Exit(0);
  end;
  if AWrite then
  begin
    try
      WriteFileText(APath + '.bak', Text, PermOwnerRead or PermOwnerWrite);
      WriteFileText(APath, 'schema_version = 1' + LineEnding + Text,
        PermOwnerRead or PermOwnerWrite);
    except
      on E: Exception do
      begin
        WriteLn(StdErr, 'error: config migrate: write: ' + E.Message);
        Exit(2);
      end;
    end;
  end;
  if AFmt = 'json' then
  begin
    if AWrite then
      Ei := 'migrated'
    else
      Ei := 'would-migrate';
    WriteLn('{"status":"' + Ei + '","path":"' + APath +
      '","changes":["add schema_version = 1"],"unknown":' + IntToStr(Unknown) + '}')
  end
  else if AWrite then
    WriteLn('config: migrated -> schema_version = 1: ' + APath)
  else
    WriteLn('config: would add schema_version = 1: ' + APath +
      ' (backup: ' + APath + '.bak; run with --write)');
  Result := 0;
end;

function CliConfigMigrate(const ARest: array of string; const AFmt: string): Integer;
var
  Path, OptPath, UserCfg, ProjCfg: string;
  Write, DrySeen: Boolean;
  I: Integer;
begin
  Write := False;
  DrySeen := False;
  OptPath := '';
  I := 1;
  while I <= High(ARest) do
  begin
    if ARest[I] = '--write' then
    begin
      if Write then
      begin
        WriteLn(StdErr, 'error: config migrate duplicate --write');
        Exit(1);
      end;
      Write := True;
    end
    else if ARest[I] = '--dry-run' then
      DrySeen := True
    else if ARest[I] = '--path' then
    begin
      if I >= High(ARest) then
      begin
        WriteLn(StdErr, 'error: config migrate --path requires a value');
        Exit(1);
      end;
      Inc(I);
      OptPath := ARest[I];
      if OptPath = '' then
      begin
        WriteLn(StdErr, 'error: config migrate --path requires a non-empty value');
        Exit(1);
      end;
    end
    else
    begin
      WriteLn(StdErr, 'error: config migrate unknown option: ' + ARest[I]);
      Exit(1);
    end;
    Inc(I);
  end;
  if Write and DrySeen then
  begin
    WriteLn(StdErr, 'error: config migrate --write and --dry-run are mutually exclusive');
    Exit(1);
  end;
  Path := OptPath;
  if Path = '' then
  begin
    UserCfg := PathJoinN([Code888Home, 'config.toml']);
    ProjCfg := PathJoinN([GetCwd, '.code888', 'config.toml']);
    if (UserCfg <> '') and Exists(UserCfg) then
      Path := UserCfg
    else if (ProjCfg <> '') and Exists(ProjCfg) then
      Path := ProjCfg
    else
    begin
      if AFmt = 'json' then
        WriteLn('{"status":"no-config","path":"","changes":[],"unknown":0}')
      else
        WriteLn('config: no config file found (nothing to migrate)');
      Exit(0);
    end;
  end;
  Result := MigrateConfig(Path, AFmt, Write);
end;

{ R197：坏配置 fail-closed 后从 `.last-good.bak` 回滚；--yes 才写。 }
function CliConfigRecover(const ARest: array of string;
  const AFmt: string): Integer;
var
  Path, OptPath: string;
  Yes, Raised: Boolean;
  Errs: TStringArray;
  I: Integer;
  Cfg: TConfig;
  Data, Bad: TBytes;
  Tmp: string;
begin
  OptPath := '';
  Yes := False;
  I := 1;
  while I <= High(ARest) do
  begin
    if ARest[I] = '--yes' then
      Yes := True
    else if ARest[I] = '--path' then
    begin
      if I >= High(ARest) then
      begin
        WriteLn(StdErr, 'error: config recover --path requires a value');
        Exit(1);
      end;
      Inc(I);
      OptPath := ARest[I];
    end
    else
    begin
      WriteLn(StdErr, 'error: config recover unknown option: ', ARest[I]);
      Exit(1);
    end;
    Inc(I);
  end;
  if OptPath = '' then
    Path := PathJoinN([Code888Home, 'config.toml'])
  else
    Path := OptPath;
  if not FileExists(Path) then
  begin
    WriteLn(StdErr, 'error: config recover: no such file: ', Path);
    Exit(2);
  end;
  if not FileExists(Path + '.last-good.bak') then
  begin
    WriteLn(StdErr, 'error: config recover: no last-good copy at ',
      Path + '.last-good.bak');
    Exit(2);
  end;
  Raised := False;
  try
    Cfg := TConfig.Create(Path);
    try
      Errs := Cfg.Validate(BuildCliConfigSchema, True);
    finally
      Cfg.Free;
    end;
  except
    on E: Exception do
    begin
      Raised := True;
      Errs := nil;
    end;
  end;
  if (not Raised) and (Length(Errs) = 0) then
  begin
    WriteLn(StdErr, 'error: config recover: config is valid; refusing');
    Exit(1);
  end;
  if not Yes then
  begin
    WriteLn('would restore ', Path, ' from ', Path + '.last-good.bak');
    WriteLn(StdErr, 'refusing to write without --yes');
    Exit(1);
  end;
  try
    Bad := ReadFile(Path);
    if not FileExists(Path + '.corrupt.bak') then
    begin
      Tmp := Path + '.corrupt.bak.tmp';
      WriteFile(Tmp, Bad, TFilePermission($180));
      Rename(Tmp, Path + '.corrupt.bak');
    end;
    Data := ReadFile(Path + '.last-good.bak');
    Tmp := Path + '.recover.tmp';
    WriteFile(Tmp, Data, TFilePermission($180));
    Rename(Tmp, Path);
  except
    on E: Exception do
    begin
      WriteLn(StdErr, 'error: config recover: ', E.Message);
      Exit(2);
    end;
  end;
  WriteLn('recovered ', Path, ' from ', Path + '.last-good.bak');
  Result := 0;
end;

function CliConfig(const ARest: array of string; const AFmt: string): Integer;
var
  Schema: TConfigSchema;
begin
  if Length(ARest) = 0 then
  begin
    WriteLn(StdErr, 'error: config requires schema|migrate');
    Exit(1);
  end;
  if ARest[0] = 'schema' then
  begin
    if Length(ARest) > 1 then
    begin
      WriteLn(StdErr, 'error: config schema takes no options');
      Exit(1);
    end;
    if (AFmt <> 'plain') and (AFmt <> 'json') then
    begin
      WriteLn(StdErr, 'error: config schema only supports --format plain|json');
      Exit(1);
    end;
    Schema := BuildCliConfigSchema;
    if AFmt = 'json' then
      EmitSchemaJson(Schema)
    else
      EmitSchemaPlain(Schema);
    Exit(0);
  end;
  if ARest[0] = 'migrate' then
    Exit(CliConfigMigrate(ARest, AFmt));
  if ARest[0] = 'recover' then
    Exit(CliConfigRecover(ARest, AFmt));
  WriteLn(StdErr, 'error: config unknown subcommand: ' + ARest[0]);
  Result := 1;
end;

end.
