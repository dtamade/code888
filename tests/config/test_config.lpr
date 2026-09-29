program test_config;

{$I nextpas.core.settings.inc}

uses
  nextpas.core.base,
  nextpas.core.bytes.ops,
  nextpas.core.crypto.ed25519,
  nextpas.core.fs,
  nextpas.core.os.env,
  nextpas.core.path,
  nextpas.core.test,
  nextpas.core.time,
  code888.config;

var
  T: TTestSuite;
  GReloadCount: Integer;


{ 配置夹具根：TMPDIR 优先（共享 /tmp 满时门测仍可跑；缺省回 GetTempDir）。 }
function CfgBase: string;
begin
  Result := PathJoinN([GetTempDir, 'code888-cfg']);
end;

procedure OnChangeCb(ASender: TObject);
begin
  Inc(GReloadCount);
end;

{ 有效 TOML 加载 + Getter }
procedure TestLoadAndGetters;
var
  P: string;
  C: TConfig;
begin
  P := PathJoinN([CfgBase(), 'cfg1.toml']);
  MkdirAll(PathDir(P), PermDirDefault);
  WriteFileText(P,
    'title = "code888"' + #10 +
    '[agent]' + #10 +
    'max_rounds = 5' + #10 +
    'verbose = true' + #10 +
    'name = "chief"' + #10 +
    '[server]' + #10 +
    'hosts = ["localhost", "127.0.0.1"]' + #10, PermDefault);
  C := TConfig.Create(P);
  try
    CheckEqual('code888', C.GetStr('title'), 'title');
    CheckEqual('chief', C.GetStr('agent.name'), 'nested string');
    CheckEqual(Int64(5), C.GetInt('agent.max_rounds'), 'nested int');
    CheckEqual(Int64(9), C.GetInt('agent.missing', 9), 'int default');
    CheckTrue(C.GetBool('agent.verbose'), 'nested bool');
    CheckEqual('fb', C.GetStr('nope.nope', 'fb'), 'str default');
    CheckEqual(2, Length(C.GetStrArray('server.hosts')), 'array len');
    CheckEqual('localhost', C.GetStrArray('server.hosts')[0], 'array first');
    CheckTrue(Pos('code888', C.ToJson) > 0, 'tojson contains title');
  finally
    C.Free;
  end;
end;

{ 文件缺失 / 坏 TOML → EConfigError }
procedure TestLoadErrors;
var
  Raised: Boolean;
  C: TConfig;
  P: string;
begin
  P := PathJoinN([GetTempDir, 'code888-cfg-no-such-dir', 'does-not-exist.toml']);
  Raised := False;
  try
    C := TConfig.Create(P);
    C.Free;
  except
    on E: EConfigError do
      Raised := True;
  end;
  CheckTrue(Raised, 'missing file raises EConfigError');

  P := PathJoinN([CfgBase(), 'bad.toml']);
  WriteFileText(P, 'key = [unclosed' + #10, PermDefault);
  Raised := False;
  try
    C := TConfig.Create(P);
    C.Free;
  except
    on E: EConfigError do
      Raised := True;
  end;
  CheckTrue(Raised, 'bad toml raises EConfigError');
end;

{ Watch 热重载：变化触发回调 + 新值生效；无变化不触发 }
procedure TestWatchHotReload;
var
  P: string;
  C: TConfig;
  I: Integer;
  Reloaded: Boolean;
begin
  P := PathJoinN([CfgBase(), 'watch.toml']);
  MkdirAll(PathDir(P), PermDirDefault);
  WriteFileText(P,
    '[agent]' + #10 +
    'max_rounds = 5' + #10, PermDefault);
  C := TConfig.Create(P);
  GReloadCount := 0;
  try
    C.Watch(@OnChangeCb);
    CheckEqual(False, C.CheckReload, 'unchanged no reload');
    CheckEqual(0, GReloadCount, 'no callback unchanged');

    Reloaded := False;
    for I := 0 to 20 do
    begin
      TSleep.ForDuration(TDuration.FromMilliseconds(20));
      WriteFileText(P,
        '[agent]' + #10 +
        'max_rounds = 9' + #10 +
        'extra = "changed-size-marker"' + #10, PermDefault);
      if C.CheckReload then
      begin
        Reloaded := True;
        Break;
      end;
    end;
    CheckTrue(Reloaded, 'reload detected');
    CheckTrue(GReloadCount > 0, 'callback fired');
    CheckEqual(Int64(9), C.GetInt('agent.max_rounds'), 'new value active');

    CheckEqual(False, C.CheckReload, 'stable no double reload');
  finally
    C.Free;
  end;
end;

{ 坏 TOML 重载：保持旧配置 + 不回调 }
procedure TestWatchBadReloadKeepsOld;
var
  P: string;
  C: TConfig;
  I: Integer;
  Reloaded: Boolean;
begin
  P := PathJoinN([CfgBase(), 'watch2.toml']);
  MkdirAll(PathDir(P), PermDirDefault);
  WriteFileText(P,
    '[agent]' + #10 +
    'max_rounds = 5' + #10, PermDefault);
  C := TConfig.Create(P);
  GReloadCount := 0;
  try
    C.Watch(@OnChangeCb);
    Reloaded := False;
    for I := 0 to 20 do
    begin
      TSleep.ForDuration(TDuration.FromMilliseconds(20));
      WriteFileText(P, 'key = [unclosed' + #10, PermDefault);
      if C.CheckReload then
      begin
        Reloaded := True;
        Break;
      end;
    end;
    CheckFalse(Reloaded, 'bad toml not reported as reload');
    CheckEqual(Int64(5), C.GetInt('agent.max_rounds'), 'old config kept');
    CheckEqual(0, GReloadCount, 'no callback on bad reload');
  finally
    C.Free;
  end;
end;


{ 两层 merge：后层覆盖前层 }
procedure TestLayersMerge;
var
  Base, Over: string;
  C: TConfig;
begin
  Base := PathJoinN([CfgBase(), 'lay_base.toml']);
  Over := PathJoinN([CfgBase(), 'lay_over.toml']);
  MkdirAll(PathDir(Base), PermDirDefault);
  WriteFileText(Base,
    'a = 1' + #10 +
    'b = 2' + #10, PermDefault);
  WriteFileText(Over,
    'a = 9' + #10, PermDefault);
  C := TConfig.Create([Base, Over]);
  try
    CheckEqual(Int64(9), C.GetInt('a'), 'top overrides base');
    CheckEqual(Int64(2), C.GetInt('b'), 'base kept');
  finally
    C.Free;
  end;
end;

{ 三层覆盖链 }
procedure TestLayersThree;
var
  L1, L2, L3: string;
  C: TConfig;
begin
  L1 := PathJoinN([CfgBase(), 'lay1.toml']);
  L2 := PathJoinN([CfgBase(), 'lay2.toml']);
  L3 := PathJoinN([CfgBase(), 'lay3.toml']);
  WriteFileText(L1, 'x = 1' + #10 + 'y = 1' + #10 + 'z = 1' + #10, PermDefault);
  WriteFileText(L2, 'y = 2' + #10, PermDefault);
  WriteFileText(L3, 'z = 3' + #10, PermDefault);
  C := TConfig.Create([L1, L2, L3]);
  try
    CheckEqual(Int64(1), C.GetInt('x'), 'x from layer1');
    CheckEqual(Int64(2), C.GetInt('y'), 'y from layer2');
    CheckEqual(Int64(3), C.GetInt('z'), 'z from layer3');
  finally
    C.Free;
  end;
end;

{ 任一层缺失 → EConfigError }
procedure TestLayersMissing;
var
  P: string;
  Raised: Boolean;
  C: TConfig;
begin
  P := PathJoinN([CfgBase(), 'lay_ok.toml']);
  WriteFileText(P, 'a = 1' + #10, PermDefault);
  Raised := False;
  try
    C := TConfig.Create([P, PathJoinN([CfgBase(), 'no-such-layer.toml'])]);
    C.Free;
  except
    on E: EConfigError do
      Raised := True;
  end;
  CheckTrue(Raised, 'missing layer raises EConfigError');
end;

{ Watch 顶层变化：重载后底层值保留 }
procedure TestLayersWatchKeepsBase;
var
  Base, Over: string;
  C: TConfig;
  I: Integer;
  Reloaded: Boolean;
begin
  Base := PathJoinN([CfgBase(), 'layw_base.toml']);
  Over := PathJoinN([CfgBase(), 'layw_over.toml']);
  MkdirAll(PathDir(Base), PermDirDefault);
  WriteFileText(Base, 'b = 2' + #10, PermDefault);
  WriteFileText(Over, 'a = 1' + #10, PermDefault);
  C := TConfig.Create([Base, Over]);
  GReloadCount := 0;
  try
    C.Watch(@OnChangeCb);
    Reloaded := False;
    for I := 0 to 20 do
    begin
      TSleep.ForDuration(TDuration.FromMilliseconds(20));
      WriteFileText(Over,
        'a = 7' + #10 +
        'extra = "changed-marker"' + #10, PermDefault);
      if C.CheckReload then
      begin
        Reloaded := True;
        Break;
      end;
    end;
    CheckTrue(Reloaded, 'top layer reload');
    CheckTrue(GReloadCount > 0, 'callback fired');
    CheckEqual(Int64(7), C.GetInt('a'), 'new top value');
    CheckEqual(Int64(2), C.GetInt('b'), 'base value kept after reload');
  finally
    C.Free;
  end;
end;


{ 重载时坏下层：watcher 顶层已变但合并失败 → False + 旧全量合并保持 + 无回调
  （CONTRACT 不变量 #2；Telephone pole：旧 Rebuild 先释后建，失败即 FCfg=nil
  后续读取 AV，此用例循环内断言旧值使旧实现必红） }
procedure TestReloadBadBaseKeepsOld;
var
  Base, Over: string;
  C: TConfig;
  I: Integer;
  Reloaded: Boolean;
begin
  Base := PathJoinN([CfgBase(), 'layb_base.toml']);
  Over := PathJoinN([CfgBase(), 'layb_over.toml']);
  MkdirAll(PathDir(Base), PermDirDefault);
  WriteFileText(Base, 'a = 1' + #10 + 'b = 2' + #10, PermDefault);
  WriteFileText(Over, 'a = 9' + #10, PermDefault);
  C := TConfig.Create([Base, Over]);
  GReloadCount := 0;
  try
    C.Watch(@OnChangeCb);
    { 先坏下层，再逐轮合法改顶层：任一轮 watcher 命中即走合并失败路径 }
    WriteFileText(Base, 'k = [unclosed' + #10, PermDefault);
    Reloaded := False;
    for I := 0 to 20 do
    begin
      TSleep.ForDuration(TDuration.FromMilliseconds(20));
      WriteFileText(Over,
        'a = 7' + #10 +
        'extra = "changed-marker-' + IntToStr(I) + '"' + #10, PermDefault);
      if C.CheckReload then
      begin
        Reloaded := True;
        Break;
      end;
      { 合并失败也必须保持旧全量（旧实现此处 FCfg=nil 直接 AV） }
      CheckEqual(Int64(9), C.GetInt('a'), 'old top kept during bad-base reload');
      CheckEqual(Int64(2), C.GetInt('b'), 'old base kept during bad-base reload');
    end;
    CheckFalse(Reloaded, 'bad base never reported as reload');
    CheckEqual(Int64(9), C.GetInt('a'), 'old top kept after bad-base reload');
    CheckEqual(Int64(2), C.GetInt('b'), 'old base kept after bad-base reload');
    CheckEqual(Base, C.GetOrigin('b'), 'base origin intact after bad-base reload');
    CheckEqual(0, GReloadCount, 'no callback on bad-base reload');
    { 阳性对照：修好下层 + 新顶层 → 重载恢复正常（证明本环境 watcher 机械有效，
      前段非因「一次未命中」假绿） }
    WriteFileText(Base, 'a = 1' + #10 + 'b = 2' + #10, PermDefault);
    Reloaded := False;
    for I := 0 to 20 do
    begin
      TSleep.ForDuration(TDuration.FromMilliseconds(20));
      WriteFileText(Over,
        'a = 3' + #10 +
        'extra = "recovered-marker-' + IntToStr(I) + '"' + #10, PermDefault);
      if C.CheckReload then
      begin
        Reloaded := True;
        Break;
      end;
    end;
    CheckTrue(Reloaded, 'reload recovers after base fixed');
    CheckEqual(Int64(3), C.GetInt('a'), 'new top value after recovery');
    CheckEqual(Int64(2), C.GetInt('b'), 'base value after recovery');
  finally
    C.Free;
  end;
end;


{ M9 S3: 自动发现——存在/缺失/顺序/坏文件仍列出 }
procedure TestDiscoverLayers;
var
  A, B: string;
  Found: TStringArray;
begin
  A := PathJoinN([CfgBase(), 'disc_a.toml']);
  B := PathJoinN([CfgBase(), 'disc_b.toml']);
  MkdirAll(PathDir(A), PermDirDefault);
  WriteFileText(A, 'a = 1' + #10, PermDefault);
  WriteFileText(B, 'b = 2' + #10, PermDefault);

  Found := DiscoverConfigLayers([A, PathJoinN([CfgBase(), 'no-such.toml']), B]);
  CheckEqual(2, Length(Found), 'missing skipped');
  CheckEqual(A, Found[0], 'order preserved');
  CheckEqual(B, Found[1], 'later candidate kept');

  Found := DiscoverConfigLayers([PathJoinN([CfgBase(), 'none-1.toml']), PathJoinN([CfgBase(), 'none-2.toml'])]);
  CheckEqual(0, Length(Found), 'none found');

  { 坏文件仍列出（加载时失败，不在发现层拒绝） }
  WriteFileText(PathJoinN([CfgBase(), 'disc_bad.toml']), 'k = [unclosed' + #10, PermDefault);
  Found := DiscoverConfigLayers([PathJoinN([CfgBase(), 'disc_bad.toml'])]);
  CheckEqual(1, Length(Found), 'bad file still listed');
end;

{ M9 S4: 构建一个典型 schema（agent/compaction/retry/log 键） }
function BuildSampleSchema: TConfigSchema;
var
  R: TConfigRule;
begin
  Result := nil;
  R := SchemaRule('agent.max_rounds', cvInt);
  R.Min := 1;
  R.Max := 100;
  SetLength(Result, Length(Result) + 1);
  Result[High(Result)] := R;
  R := SchemaRule('agent.verbose', cvBool);
  SetLength(Result, Length(Result) + 1);
  Result[High(Result)] := R;
  R := SchemaRule('log.level', cvStr);
  SetLength(R.Enum, 3);
  R.Enum[0] := 'DEBUG';
  R.Enum[1] := 'INFO';
  R.Enum[2] := 'WARN';
  SetLength(Result, Length(Result) + 1);
  Result[High(Result)] := R;
  R := SchemaRule('compaction.max_tokens', cvInt);
  R.Min := 0;
  R.Max := 1000000;
  R.Required := True;
  SetLength(Result, Length(Result) + 1);
  Result[High(Result)] := R;
end;

procedure TestSchemaOk;
var
  P: string;
  C: TConfig;
  Err: TStringArray;
begin
  P := PathJoinN([CfgBase(), 'schema_ok.toml']);
  WriteFileText(P,
    'agent.max_rounds = 5' + #10 +
    'agent.verbose = true' + #10 +
    'log.level = "INFO"' + #10 +
    'compaction.max_tokens = 100' + #10, PermDefault);
  C := TConfig.Create(P);
  try
    Err := C.Validate(BuildSampleSchema);
    CheckEqual(0, Length(Err), 'valid config no errors');
  finally
    C.Free;
  end;
end;

procedure TestSchemaTypeMismatch;
var
  P: string;
  C: TConfig;
  Err: TStringArray;
begin
  P := PathJoinN([CfgBase(), 'schema_type.toml']);
  WriteFileText(P, 'agent.max_rounds = "abc"' + #10 +
    'compaction.max_tokens = 100' + #10, PermDefault);
  C := TConfig.Create(P);
  try
    Err := C.Validate(BuildSampleSchema);
    CheckEqual(1, Length(Err), 'type mismatch reported');
    CheckTrue(Pos('agent.max_rounds', Err[0]) > 0, 'key in error');
    CheckTrue(Pos('int', Err[0]) > 0, 'expected int in error');
  finally
    C.Free;
  end;
end;

procedure TestSchemaOutOfRange;
var
  P: string;
  C: TConfig;
  Err: TStringArray;
begin
  P := PathJoinN([CfgBase(), 'schema_range.toml']);
  WriteFileText(P, 'agent.max_rounds = -5' + #10 +
    'compaction.max_tokens = 100' + #10, PermDefault);
  C := TConfig.Create(P);
  try
    Err := C.Validate(BuildSampleSchema);
    CheckEqual(1, Length(Err), 'out of range reported');
    CheckTrue(Pos('out of range', Err[0]) > 0, 'range reason in error');
  finally
    C.Free;
  end;
end;

procedure TestSchemaEnum;
var
  P: string;
  C: TConfig;
  Err: TStringArray;
begin
  P := PathJoinN([CfgBase(), 'schema_enum.toml']);
  WriteFileText(P, 'log.level = "TALKATIVE"' + #10 +
    'compaction.max_tokens = 100' + #10, PermDefault);
  C := TConfig.Create(P);
  try
    Err := C.Validate(BuildSampleSchema);
    CheckEqual(1, Length(Err), 'bad enum reported');
    CheckTrue(Pos('invalid value', Err[0]) > 0, 'enum reason in error');
  finally
    C.Free;
  end;
end;

procedure TestSchemaRequiredMissing;
var
  P: string;
  C: TConfig;
  Err: TStringArray;
begin
  P := PathJoinN([CfgBase(), 'schema_req.toml']);
  WriteFileText(P, 'agent.max_rounds = 5' + #10, PermDefault);
  C := TConfig.Create(P);
  try
    Err := C.Validate(BuildSampleSchema);
    CheckEqual(1, Length(Err), 'required missing reported');
    CheckTrue(Pos('compaction.max_tokens', Err[0]) > 0, 'required key in error');
  finally
    C.Free;
  end;
end;

procedure TestSchemaMissingOptionalOk;
var
  P: string;
  C: TConfig;
  Err: TStringArray;
begin
  P := PathJoinN([CfgBase(), 'schema_missing.toml']);
  WriteFileText(P, 'compaction.max_tokens = 10' + #10, PermDefault);
  C := TConfig.Create(P);
  try
    Err := C.Validate(BuildSampleSchema);
    CheckEqual(0, Length(Err), 'missing optional not reported');
  finally
    C.Free;
  end;
end;

procedure TestSchemaStrictUnknown;
var
  P: string;
  C: TConfig;
  Err: TStringArray;
begin
  P := PathJoinN([CfgBase(), 'schema_strict.toml']);
  WriteFileText(P,
    'compaction.max_tokens = 10' + #10 +
    'typo_key = "oops"' + #10, PermDefault);
  C := TConfig.Create(P);
  try
    Err := C.Validate(BuildSampleSchema, True);
    CheckEqual(1, Length(Err), 'strict unknown reported');
    CheckTrue(Pos('typo_key', Err[0]) > 0, 'unknown key in error');
  finally
    C.Free;
  end;
end;

procedure TestSchemaMissingDefaultPreserved;
var
  P: string;
  C: TConfig;
begin
  P := PathJoinN([CfgBase(), 'schema_default.toml']);
  WriteFileText(P, 'compaction.max_tokens = 10' + #10, PermDefault);
  C := TConfig.Create(P);
  try
    { §4 不变量 3：缺失 key Getter 仍返缺省，校验不改变 Getter 行为 }
    CheckEqual(Int64(7), C.GetInt('agent.max_rounds', 7), 'missing key returns default');
  finally
    C.Free;
  end;
end;

{ === M9 S5: env overlay（CODE888_ + `__` 映射，层链最顶层） === }

const
  KEnvRound = 'CODE888_AGENT__MAX_ROUNDS';
  KEnvBudget = 'CODE888_SESSION__MAX_BUDGET';
  KEnvVerbose = 'CODE888_AGENT__VERBOSE';
  KEnvAlone = 'CODE888_';

{ env 覆盖文件值；GetOrigin 报 'env' }
procedure TestEnvOverlayOverridesFile;
var
  P: string;
  C: TConfig;
begin
  UnsetEnv(KEnvRound);
  SetEnv(KEnvRound, '10');
  P := PathJoinN([CfgBase(), 'env_over.toml']);
  WriteFileText(P,
    '[agent]' + #10 +
    'max_rounds = 3' + #10, PermDefault);
  try
    C := TConfig.Create(P);
    try
      CheckEqual(Int64(10), C.GetInt('agent.max_rounds'),
        'env overlay overrides file');
      CheckEqual('env', C.GetOrigin('agent.max_rounds'),
        'origin reports env');
    finally
      C.Free;
    end;
  finally
    UnsetEnv(KEnvRound);
  end;
end;

{ env 未设 → 文件值生效（回落），GetOrigin 报层路径 }
procedure TestEnvOverlayFallback;
var
  P: string;
  C: TConfig;
begin
  UnsetEnv(KEnvRound);
  P := PathJoinN([CfgBase(), 'env_fb.toml']);
  WriteFileText(P,
    '[agent]' + #10 +
    'max_rounds = 3' + #10, PermDefault);
  try
    C := TConfig.Create(P);
    try
      CheckEqual(Int64(3), C.GetInt('agent.max_rounds'),
        'file value when env unset');
      CheckEqual(P, C.GetOrigin('agent.max_rounds'),
        'origin reports layer path');
    finally
      C.Free;
    end;
  finally
    UnsetEnv(KEnvRound);
  end;
end;

{ `__` → 嵌套点路径 + env 字符串解析为 int/bool }
procedure TestEnvNestedAndType;
var
  P: string;
  C: TConfig;
begin
  UnsetEnv(KEnvBudget);
  UnsetEnv(KEnvVerbose);
  SetEnv(KEnvBudget, '5000');
  SetEnv(KEnvVerbose, 'true');
  P := PathJoinN([CfgBase(), 'env_type.toml']);
  WriteFileText(P, 'x = 1' + #10, PermDefault);
  try
    C := TConfig.Create(P);
    try
      CheckEqual(Int64(5000), C.GetInt('session.max_budget'),
        'nested key via __ keeps type');
      CheckTrue(C.GetBool('agent.verbose'),
        'env string parses to bool');
      CheckEqual('env', C.GetOrigin('session.max_budget'),
        'nested origin env');
    finally
      C.Free;
    end;
  finally
    UnsetEnv(KEnvBudget);
    UnsetEnv(KEnvVerbose);
  end;
end;

{ 前缀外变量与纯前缀不崩溃、不注入 }
procedure TestEnvPrefixExternalIgnored;
var
  P: string;
  C: TConfig;
begin
  UnsetEnv(KEnvAlone);
  SetEnv(KEnvAlone, 'x');
  SetEnv('OTHER_CONFIG_Y', '1');
  SetEnv('COD888_MISSPELLED', '1');
  P := PathJoinN([CfgBase(), 'env_ign.toml']);
  WriteFileText(P, 'y = 2' + #10, PermDefault);
  try
    C := TConfig.Create(P);
    try
      CheckEqual(Int64(2), C.GetInt('y'), 'file value intact');
      CheckEqual('default', C.GetOrigin('other.config.y'),
        'prefix-external env ignored');
      CheckEqual('default', C.GetOrigin('cod888.misspelled'),
        'misspelled prefix ignored');
    finally
      C.Free;
    end;
  finally
    UnsetEnv(KEnvAlone);
    UnsetEnv('OTHER_CONFIG_Y');
    UnsetEnv('COD888_MISSPELLED');
  end;
end;

{ === M9 S6: GetOrigin 来源层查询 === }

{ 多层同名 key → 返回最高层；仅底层 → 底层；缺失 → default }
procedure TestGetOriginLayers;
var
  L1, L2: string;
  C: TConfig;
begin
  UnsetEnv(KEnvRound);
  L1 := PathJoinN([CfgBase(), 'orig1.toml']);
  L2 := PathJoinN([CfgBase(), 'orig2.toml']);
  WriteFileText(L1,
    'a = 1' + #10 +
    'b = 2' + #10, PermDefault);
  WriteFileText(L2,
    'a = 9' + #10, PermDefault);
  C := TConfig.Create([L1, L2]);
  try
    CheckEqual(L2, C.GetOrigin('a'), 'top layer wins');
    CheckEqual(L1, C.GetOrigin('b'), 'base layer reported');
    CheckEqual('default', C.GetOrigin('nope.nope'), 'missing -> default');
  finally
    C.Free;
  end;
end;

{ 热重载后来源表刷新：env 仍最顶层 }
procedure TestGetOriginAfterReload;
var
  P: string;
  C: TConfig;
  I: Integer;
  Reloaded: Boolean;
begin
  UnsetEnv(KEnvRound);
  SetEnv(KEnvRound, '10');
  P := PathJoinN([CfgBase(), 'origin_reload.toml']);
  WriteFileText(P,
    '[agent]' + #10 +
    'max_rounds = 3' + #10 +
    'name = "a"' + #10, PermDefault);
  C := TConfig.Create(P);
  try
    C.Watch(@OnChangeCb);
    Reloaded := False;
    for I := 0 to 20 do
    begin
      TSleep.ForDuration(TDuration.FromMilliseconds(20));
      WriteFileText(P,
        '[agent]' + #10 +
        'max_rounds = 3' + #10 +
        'name = "b"' + #10, PermDefault);
      if C.CheckReload then
      begin
        Reloaded := True;
        Break;
      end;
    end;
    CheckTrue(Reloaded, 'reload happened');
    CheckEqual('env', C.GetOrigin('agent.max_rounds'),
      'env origin survives reload');
    CheckEqual(P, C.GetOrigin('agent.name'),
      'layer origin after reload');
    CheckEqual(Int64(10), C.GetInt('agent.max_rounds'),
      'env still overrides after reload');
  finally
    C.Free;
    UnsetEnv(KEnvRound);
  end;
end;

{ K5 close: 签名门（坏签恒拒；无签按 Require/Allow 两阶段）。 }
procedure TestK5SigGate;
var
  R: TConfigSigRequirements;
begin
  R := DefaultConfigSigRequirements;
  CheckTrue(ConfigSigGate(R, False, False), 'migration unsigned passes');
  CheckTrue(ConfigSigGate(R, True, True), 'valid sig passes');
  CheckFalse(ConfigSigGate(R, True, False), 'bad sig never passes');
  R.RequireSigned := True;
  R.AllowUnsigned := False;
  CheckFalse(ConfigSigGate(R, False, False), 'required unsigned fails closed');
  CheckTrue(ConfigSigGate(R, True, True), 'required valid passes');
  CheckFalse(ConfigSigGate(R, True, False), 'required bad fails');
end;

{ K5 close: Ed25519 验签（core 单源；长度错即 False；往返真/篡改假）。 }
procedure TestK5SigVerify;
var
  Priv, Pub, Msg, Sig, Bad: TBytes;
begin
  CheckFalse(ConfigSigVerify(nil, StringToBytes('m'), StringToBytes('s')), 'empty key fails');
  SetLength(Priv, 32);
  FillChar(Priv[0], 32, 1);
  Pub := Ed25519PublicKeyFromPrivate(Priv);
  Msg := StringToBytes('code888-config');
  CheckTrue(Ed25519Sign(Priv, Msg, Sig), 'core sign ok');
  CheckTrue(ConfigSigVerify(Pub, Msg, Sig), 'roundtrip verifies');
  Bad := Copy(Sig, 0, System.Length(Sig));
  Bad[0] := Byte(Bad[0] xor $FF);
  CheckFalse(ConfigSigVerify(Pub, Msg, Bad), 'tampered fails closed');
end;

{ K5 close: semver 比较（坏版本 False fail-closed）。 }
procedure TestK5SemVer;
var
  C: Integer;
begin
  CheckTrue(ConfigSemVerCompare('1.8.0', '1.7.0', C) and (C > 0), 'newer greater');
  CheckTrue(ConfigSemVerCompare('1.7.0', '1.7.0', C) and (C = 0), 'equal zero');
  CheckTrue(ConfigSemVerCompare('1.7.0', '1.8.0', C) and (C < 0), 'older less');
  CheckFalse(ConfigSemVerCompare('oops', '1.0.0', C), 'bad left fails');
  CheckFalse(ConfigSemVerCompare('1.0.0', '', C), 'empty right fails');
end;

{ K5 close: version_overrides（版本门 + 升序覆盖 + 剥离键 + 坏条整批失败）。 }
procedure TestK5VersionOverrides;
var
  BaseK, BaseV, OutK, OutV: TStringArray;
  O: array of TVersionOverride;
begin
  BaseK := TStringArray.Create('agent.max_rounds');
  BaseV := TStringArray.Create('5');
  SetLength(O, 2);
  O[0].MinVersion := '1.7.0';
  O[0].MaxVersion := '';
  O[0].Key := 'agent.max_rounds';
  O[0].Value := '7';
  O[1].MinVersion := '1.8.0';
  O[1].MaxVersion := '';
  O[1].Key := 'agent.max_rounds';
  O[1].Value := '9';
  CheckTrue(ApplyVersionOverrides('1.8.0', BaseK, BaseV, O, OutK, OutV), 'apply ok');
  CheckEqual('9', OutV[0], 'ascending min wins');
  CheckTrue(ApplyVersionOverrides('1.7.0', BaseK, BaseV, O, OutK, OutV), 'old applies first only');
  CheckEqual('7', OutV[0], 'old value');
  O[1].Key := 'version_overrides';
  CheckTrue(ApplyVersionOverrides('1.8.0', BaseK, BaseV, O, OutK, OutV), 'strip key skipped');
  CheckEqual('7', OutV[0], 'strip keeps base patch');
  O[0].MinVersion := 'oops';
  CheckFalse(ApplyVersionOverrides('1.8.0', BaseK, BaseV, O, OutK, OutV), 'bad semver fails batch');
end;

{ K5 close: 坏层 warn 跳过（显式失败， idéia 发现跳过）。 }
procedure TestK5WarnSkip;
begin
  CheckFalse(ConfigLayerWarnSkip('', False), 'no error no skip');
  CheckFalse(ConfigLayerWarnSkip('toml parse fail', True), 'explicit fails closed');
  CheckTrue(ConfigLayerWarnSkip('toml parse fail', False), 'discovered warn-skips');
end;

{ K5 close: 原子写谓词（空路径/负长/目录拒）。 }
procedure TestK5Atomic;
begin
  CheckTrue(ConfigAtomicWriteAllowed('/tmp/a.toml', 10), 'file passes');
  CheckFalse(ConfigAtomicWriteAllowed('', 10), 'empty path fails');
  CheckFalse(ConfigAtomicWriteAllowed('/tmp/a.toml', -1), 'negative fails');
  CheckFalse(ConfigAtomicWriteAllowed('/tmp/dir/', 10), 'dir fails');
end;

{ K5 close: 回滚下限（floor ≤ target ≤ current；坏版本拒）。 }
procedure TestK5Rollback;
begin
  CheckTrue(ConfigRollbackAllowed('1.9.0', '1.8.0', '1.7.0'), 'in range passes');
  CheckFalse(ConfigRollbackAllowed('1.9.0', '1.6.0', '1.7.0'), 'below floor fails');
  CheckFalse(ConfigRollbackAllowed('1.8.0', '1.9.0', '1.7.0'), 'above current fails');
  CheckFalse(ConfigRollbackAllowed('oops', '1.8.0', '1.7.0'), 'bad current fails');
end;

{ K5 close: deep_merge（表按 key 合并，数组整值替换因单值；长度错整批失败）。 }
procedure TestK5DeepMerge;
var
  BK, BV, TK, TV, OK, OV: TStringArray;
begin
  BK := TStringArray.Create('a', 'arr');
  BV := TStringArray.Create('1', '[1]');
  TK := TStringArray.Create('arr');
  TV := TStringArray.Create('[2]');
  CheckTrue(ConfigDeepMergeKeys(BK, BV, TK, TV, OK, OV), 'merge ok');
  CheckEqual('[2]', OV[1], 'array replaced whole');
  CheckEqual('1', OV[0], 'base table key kept');
  CheckFalse(ConfigDeepMergeKeys(BK, TStringArray.Create('1'), TK, TV, OK, OV), 'length mismatch fails');
end;

begin
  T := TTestSuite.Create('code888.config');
  T.Test('config load + getters (M9 S1)', @TestLoadAndGetters);
  T.Test('config load errors (M9 S1)', @TestLoadErrors);
  T.Test('config watch hot reload (M9 S1)', @TestWatchHotReload);
  T.Test('config watch bad reload keeps old (M9 S1)', @TestWatchBadReloadKeepsOld);
  T.Test('config layers merge (M9 S2)', @TestLayersMerge);
  T.Test('config layers three (M9 S2)', @TestLayersThree);
  T.Test('config layers missing (M9 S2)', @TestLayersMissing);
  T.Test('config layers watch keeps base (M9 S2)', @TestLayersWatchKeepsBase);
  T.Test('config reload bad base keeps old (M9 S2)', @TestReloadBadBaseKeepsOld);
  T.Test('config discover layers (M9 S3)', @TestDiscoverLayers);
  T.Test('schema validate ok (M9 S4)', @TestSchemaOk);
  T.Test('schema type mismatch (M9 S4)', @TestSchemaTypeMismatch);
  T.Test('schema out of range (M9 S4)', @TestSchemaOutOfRange);
  T.Test('schema enum (M9 S4)', @TestSchemaEnum);
  T.Test('schema required missing (M9 S4)', @TestSchemaRequiredMissing);
  T.Test('schema missing optional ok (M9 S4)', @TestSchemaMissingOptionalOk);
  T.Test('schema strict unknown (M9 S4)', @TestSchemaStrictUnknown);
  T.Test('schema missing default preserved (M9 S4)', @TestSchemaMissingDefaultPreserved);
  T.Test('env overlay overrides file (M9 S5)', @TestEnvOverlayOverridesFile);
  T.Test('env overlay fallback (M9 S5)', @TestEnvOverlayFallback);
  T.Test('env nested + type parse (M9 S5)', @TestEnvNestedAndType);
  T.Test('env prefix external ignored (M9 S5)', @TestEnvPrefixExternalIgnored);
  T.Test('get origin layers (M9 S6)', @TestGetOriginLayers);
  T.Test('get origin after reload (M9 S6)', @TestGetOriginAfterReload);
  T.Test('K5 sig gate', @TestK5SigGate);
  T.Test('K5 sig verify', @TestK5SigVerify);
  T.Test('K5 semver', @TestK5SemVer);
  T.Test('K5 version overrides', @TestK5VersionOverrides);
  T.Test('K5 warn skip', @TestK5WarnSkip);
  T.Test('K5 atomic', @TestK5Atomic);
  T.Test('K5 rollback', @TestK5Rollback);
  T.Test('K5 deep merge', @TestK5DeepMerge);

  if not T.Run then
    Halt(1);
end.
