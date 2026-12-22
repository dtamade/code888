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
  nextpas.core.text.utils,
  nextpas.core.time,
  code888.config,
  code888.protocol.types,
  code888.provider.catalog,
  code888.runtime.budget,
  code888.runtime.config,
  code888.runtime.env,
  code888.runtime.retry,
  code888.cli.support;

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

{ 文件缺失 / 坏 TOML / 目录路径 → EConfigError }
procedure TestLoadErrors;
var
  Raised: Boolean;
  C: TConfig;
  P: string;
  D: string;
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

  { D2/C3：目录路径作明确错误（不做目录合并） }
  D := PathJoinN([CfgBase(), 'adir']);
  MkdirAll(D, PermDirDefault);
  Raised := False;
  try
    C := TConfig.Create(D);
    C.Free;
  except
    on E: EConfigError do
      Raised := True;
  end;
  CheckTrue(Raised, 'directory path raises EConfigError');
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

  { H15（2026-11-26 全仓审查）：**同路径候选必须去重**。
    根因：cwd=$HOME 时 UserCfg 与 ProjCfg 是同一路径
    （`$HOME/config.toml` vs `$HOME/.code888/config.toml` 不同，但当
    Code888Home=$HOME 时二者可重合），发现层只按 Exists 追加、不去重 ⇒
    同一份用户配置被登记两次，`LayerIndexOf` 返回首个（用户层）索引，cli 据此
    把它当**项目层**校验：含 permission.profile 等禁键即 exit 3；
    不含禁键时用户 permission.rules 的 allow 也被当「未接受的项目放宽」剔除。 }
  Found := DiscoverConfigLayers([A, A, B]);
  CheckEqual(2, Length(Found), 'H15 duplicate candidate deduped');
  CheckEqual(A, Found[0], 'H15 first kept');
  CheckEqual(B, Found[1], 'H15 second kept');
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

{ C18：原子写谓词已删——执行经 core.fs.WriteAtomic；此处沿用 warn-skip 行为不断言删除面。 }
procedure TestK5AtomicRemoved;
var
  P: string;
  C: TConfig;
begin
  P := PathJoinN([CfgBase(), 'atomic_gone.toml']);
  WriteFileText(P, 'a = 1' + #10, PermDefault);
  C := TConfig.Create(P);
  try
    CheckEqual(Int64(1), C.GetInt('a'), 'config loads without atomic predicate');
  finally
    C.Free;
  end;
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

{ === C2 补齐：空 TOML（零键，Getter 缺省 + strict 零错） === }
procedure TestEmptyToml;
var
  P: string;
  C: TConfig;
  Err: TStringArray;
begin
  P := PathJoinN([CfgBase(), 'empty.toml']);
  WriteFileText(P, '', PermDefault);
  C := TConfig.Create(P);
  try
    CheckEqual('fb', C.GetStr('nope', 'fb'), 'empty returns default');
    Err := C.Validate(BuildSampleSchema);
    CheckEqual(1, Length(Err), 'empty reports required missing');
    CheckTrue(Pos('missing required', Err[0]) > 0, 'required reason in error');
    Err := C.Validate(nil, True);
    CheckEqual(0, Length(Err), 'empty strict zero keys zero errors');
  finally
    C.Free;
  end;
end;

{ === C2 补齐：仅表头（[agent] 空表，子键缺省） === }
procedure TestHeaderOnlyToml;
var
  P: string;
  C: TConfig;
begin
  P := PathJoinN([CfgBase(), 'header_only.toml']);
  WriteFileText(P, '[agent]' + #10, PermDefault);
  C := TConfig.Create(P);
  try
    CheckEqual(Int64(7), C.GetInt('agent.max_rounds', 7), 'header-only returns default');
    CheckEqual('default', C.GetOrigin('agent.max_rounds'), 'header-only origin default');
  finally
    C.Free;
  end;
end;

{ === C2 补齐：超长 key（512 字符点路径，读写一致） === }
procedure TestLongKey;
var
  P: string;
  C: TConfig;
  K: string;
  I: Integer;
begin
  K := 'k';
  for I := 1 to 511 do
    K := K + 'x';
  P := PathJoinN([CfgBase(), 'longkey.toml']);
  WriteFileText(P, '"' + K + '" = "v"' + #10, PermDefault);
  C := TConfig.Create(P);
  try
    CheckEqual('v', C.GetStr(K, 'fb'), 'long key roundtrip');
  finally
    C.Free;
  end;
end;

{ === C2 补齐：unicode 值（中文/emoji 读写一致） === }
procedure TestUnicodeValue;
var
  P: string;
  C: TConfig;
begin
  P := PathJoinN([CfgBase(), 'unicode.toml']);
  WriteFileText(P, 'greet = "你好🌉"' + #10, PermDefault);
  C := TConfig.Create(P);
  try
    CheckEqual('你好🌉', C.GetStr('greet', 'fb'), 'unicode roundtrip');
  finally
    C.Free;
  end;
end;

{ === C2 补齐：Get 双读一致（同 key 两次读同值） === }
procedure TestGetDoubleRead;
var
  P: string;
  C: TConfig;
begin
  P := PathJoinN([CfgBase(), 'double_read.toml']);
  WriteFileText(P, '[agent]' + #10 + 'max_rounds = 5' + #10, PermDefault);
  C := TConfig.Create(P);
  try
    CheckEqual(C.GetInt('agent.max_rounds'), C.GetInt('agent.max_rounds'), 'double read consistent');
    CheckEqual(C.GetStr('agent.missing', 'd'), C.GetStr('agent.missing', 'd'), 'double default consistent');
  finally
    C.Free;
  end;
end;

{ === C2/C10 补齐：重复 Watch 幂等（换回调不断链，重载仍单次发射） === }
procedure TestRepeatWatch;
var
  P: string;
  C: TConfig;
  I: Integer;
  Reloaded: Boolean;
begin
  P := PathJoinN([CfgBase(), 'repeat_watch.toml']);
  WriteFileText(P, '[agent]' + #10 + 'max_rounds = 5' + #10, PermDefault);
  C := TConfig.Create(P);
  GReloadCount := 0;
  try
    C.Watch(@OnChangeCb);
    C.Watch(@OnChangeCb);
    Reloaded := False;
    for I := 0 to 20 do
    begin
      TSleep.ForDuration(TDuration.FromMilliseconds(20));
      WriteFileText(P,
        '[agent]' + #10 +
        'max_rounds = 6' + #10 +
        'extra = "repeat-watch-' + IntToStr(I) + '"' + #10, PermDefault);
      if C.CheckReload then
      begin
        Reloaded := True;
        Break;
      end;
    end;
    CheckTrue(Reloaded, 'reload after repeat watch');
    CheckEqual(1, GReloadCount, 'single callback after repeat watch');
    CheckEqual(Int64(6), C.GetInt('agent.max_rounds'), 'new value after repeat watch');
  finally
    C.Free;
  end;
end;

procedure OnThrowCb(ASender: TObject);
begin
  Inc(GReloadCount);
  raise EConfigError.Create('callback boom');
end;

{ === C2/C9 补齐：回调抛错保新值（Result True + 配置已新 + FLastErr 记因） === }
procedure TestCallbackThrowsKeepsNew;
var
  P: string;
  C: TConfig;
  I: Integer;
  Reloaded: Boolean;
begin
  P := PathJoinN([CfgBase(), 'throw_cb.toml']);
  WriteFileText(P, '[agent]' + #10 + 'max_rounds = 5' + #10, PermDefault);
  C := TConfig.Create(P);
  GReloadCount := 0;
  try
    C.Watch(@OnThrowCb);
    Reloaded := False;
    for I := 0 to 20 do
    begin
      TSleep.ForDuration(TDuration.FromMilliseconds(20));
      WriteFileText(P,
        '[agent]' + #10 +
        'max_rounds = 8' + #10 +
        'extra = "throw-cb-' + IntToStr(I) + '"' + #10, PermDefault);
      if C.CheckReload then
      begin
        Reloaded := True;
        Break;
      end;
    end;
    CheckTrue(Reloaded, 'reload reported true despite callback throw');
    CheckEqual(Int64(8), C.GetInt('agent.max_rounds'), 'new value kept after callback throw');
    CheckEqual(1, GReloadCount, 'throwing callback ran once');
    CheckTrue(Pos('boom', C.GetLastErr) > 0, 'callback error recorded');
  finally
    C.Free;
  end;
end;

{ === C2 补齐：GetFloat 正值 + 坏型缺省 === }
procedure TestGetFloatOkAndBad;
var
  P: string;
  C: TConfig;
begin
  P := PathJoinN([CfgBase(), 'float.toml']);
  WriteFileText(P, 'r = 1.5' + #10 + 's = "abc"' + #10, PermDefault);
  C := TConfig.Create(P);
  try
    CheckEqual(1.5, C.GetFloat('r', 0.0), 1e-9);
    CheckEqual(9.5, C.GetFloat('s', 9.5), 1e-9);
    CheckEqual(9.5, C.GetFloat('missing', 9.5), 1e-9);
  finally
    C.Free;
  end;
end;

{ === C2 补齐：cvStrArray 空数组 vs 缺失（空返零长，缺失返零长） === }
procedure TestStrArrayEmptyVsMissing;
var
  P: string;
  C: TConfig;
begin
  P := PathJoinN([CfgBase(), 'strarr.toml']);
  WriteFileText(P, 'empty = []' + #10, PermDefault);
  C := TConfig.Create(P);
  try
    CheckEqual(0, Length(C.GetStrArray('empty')), 'empty array zero len');
    CheckEqual(0, Length(C.GetStrArray('missing')), 'missing array zero len');
  finally
    C.Free;
  end;
end;

{ R923：cvStrArray 必须做类型校验。旧 Validate 的 cvStrArray 是空分支，
  7 个安全键（exec_allowlist / net_allowed_domains / trusted_sources /
  sandbox_writable / project_roots / provider.fallback / status_line_items）
  配成标量/数字也零错误放行（fail-open）。合法数组（含空数组）与缺席
  必须继续放过（C19：空数组无下标键、读作缺席）。 }
procedure TestStrArrayTypeMismatch;
var
  P: string;
  C: TConfig;
  S: TConfigSchema;
  R: TConfigRule;
  Err: TStringArray;
begin
  R := SchemaRule('tools.exec_allowlist', cvStrArray);
  SetLength(S, 1);
  S[0] := R;

  { 标量字符串：必须报 expected array（旧行为 0 错误） }
  P := PathJoinN([CfgBase(), 'strarr_scalar.toml']);
  WriteFileText(P, 'tools.exec_allowlist = "not-an-array"' + #10, PermDefault);
  C := TConfig.Create(P);
  try
    Err := C.Validate(S);
    CheckEqual(1, Length(Err), 'scalar string rejected for str array');
    if Length(Err) > 0 then
    begin
      CheckTrue(Pos('tools.exec_allowlist', Err[0]) > 0, 'key in error');
      CheckTrue(Pos('expected array', Err[0]) > 0,
        'expected array in error: ' + Err[0]);
    end;
  finally
    C.Free;
  end;

  { 数字：同样必须报 expected array }
  P := PathJoinN([CfgBase(), 'strarr_int.toml']);
  WriteFileText(P, 'tools.exec_allowlist = 42' + #10, PermDefault);
  C := TConfig.Create(P);
  try
    Err := C.Validate(S);
    CheckEqual(1, Length(Err), 'int rejected for str array');
    if Length(Err) > 0 then
      CheckTrue(Pos('expected array', Err[0]) > 0, 'expected array (int)');
  finally
    C.Free;
  end;

  { 合法非空数组：放过 }
  P := PathJoinN([CfgBase(), 'strarr_ok.toml']);
  WriteFileText(P, 'tools.exec_allowlist = ["ls", "cat"]' + #10, PermDefault);
  C := TConfig.Create(P);
  try
    Err := C.Validate(S);
    CheckEqual(0, Length(Err), 'valid array passes');
  finally
    C.Free;
  end;

  { 显式空数组 + 缺席：C19 语义，都放过 }
  P := PathJoinN([CfgBase(), 'strarr_empty.toml']);
  WriteFileText(P, 'tools.exec_allowlist = []' + #10, PermDefault);
  C := TConfig.Create(P);
  try
    Err := C.Validate(S);
    CheckEqual(0, Length(Err), 'empty array passes (C19)');
  finally
    C.Free;
  end;
  P := PathJoinN([CfgBase(), 'strarr_absent.toml']);
  WriteFileText(P, 'other.key = "x"' + #10, PermDefault);
  C := TConfig.Create(P);
  try
    Err := C.Validate(S);
    CheckEqual(0, Length(Err), 'absent optional array passes');
  finally
    C.Free;
  end;
end;

{ === C2 补齐：Pattern 正则命中 + 失配两例 === }
procedure TestPatternOkAndBad;
var
  P: string;
  C: TConfig;
  S: TConfigSchema;
  R: TConfigRule;
  Err: TStringArray;
begin
  R := SchemaRule('code', cvStr);
  R.Pattern := '^[a-z]+-[0-9]+$';
  SetLength(S, 1);
  S[0] := R;
  P := PathJoinN([CfgBase(), 'pattern_ok.toml']);
  WriteFileText(P, 'code = "ab-12"' + #10, PermDefault);
  C := TConfig.Create(P);
  try
    Err := C.Validate(S);
    CheckEqual(0, Length(Err), 'pattern match passes');
  finally
    C.Free;
  end;
  P := PathJoinN([CfgBase(), 'pattern_bad.toml']);
  WriteFileText(P, 'code = "AB!!"' + #10, PermDefault);
  C := TConfig.Create(P);
  try
    Err := C.Validate(S);
    CheckEqual(1, Length(Err), 'pattern mismatch reported');
    CheckTrue(Pos('pattern', Err[0]) > 0, 'pattern reason in error');
  finally
    C.Free;
  end;
end;

{ === C2/C12 补齐：浮点 bounds（HasFloatBounds 走 MinF/MaxF；未配沿用整型复用） === }
procedure TestFloatBounds;
var
  P: string;
  C: TConfig;
  S: TConfigSchema;
  R: TConfigRule;
  Err: TStringArray;
begin
  R := SchemaRule('ratio', cvFloat);
  R.HasFloatBounds := True;
  R.MinF := 0.0;
  R.MaxF := 1.0;
  SetLength(S, 1);
  S[0] := R;
  P := PathJoinN([CfgBase(), 'floatb_ok.toml']);
  WriteFileText(P, 'ratio = 0.5' + #10, PermDefault);
  C := TConfig.Create(P);
  try
    Err := C.Validate(S);
    CheckEqual(0, Length(Err), 'float in bounds passes');
  finally
    C.Free;
  end;
  P := PathJoinN([CfgBase(), 'floatb_bad.toml']);
  WriteFileText(P, 'ratio = 1.5' + #10, PermDefault);
  C := TConfig.Create(P);
  try
    Err := C.Validate(S);
    CheckEqual(1, Length(Err), 'float out of bounds reported');
    CheckTrue(Pos('out of range', Err[0]) > 0, 'float range reason in error');
  finally
    C.Free;
  end;
end;

{ === C2/C7 补齐：strict 大小写归一（AGENT.MAX_ROUNDS 不报 unknown） === }
procedure TestStrictCaseInsensitive;
var
  P: string;
  C: TConfig;
  S: TConfigSchema;
  Err: TStringArray;
begin
  P := PathJoinN([CfgBase(), 'strict_case.toml']);
  WriteFileText(P, 'AGENT.MAX_ROUNDS = 5' + #10 +
    'compaction.max_tokens = 10' + #10, PermDefault);
  C := TConfig.Create(P);
  try
    Err := C.Validate(BuildSampleSchema, True);
    CheckEqual(0, Length(Err), 'uppercase schema key not unknown');
  finally
    C.Free;
  end;
end;

{ === C2/C8 补齐：错误文案带实际值（; got "..." 后缀） === }
procedure TestErrorCarriesActual;
var
  P: string;
  C: TConfig;
  Err: TStringArray;
begin
  P := PathJoinN([CfgBase(), 'err_actual.toml']);
  WriteFileText(P, 'agent.max_rounds = "abc"' + #10 +
    'compaction.max_tokens = 100' + #10, PermDefault);
  C := TConfig.Create(P);
  try
    Err := C.Validate(BuildSampleSchema);
    CheckEqual(1, Length(Err), 'one error');
    CheckTrue(Pos('; got "abc"', Err[0]) > 0, 'actual value in error');
  finally
    C.Free;
  end;
end;

{ === C2/C8 补齐：密钥键掩码（后四位以外用 *，明文不出 Err） === }
procedure TestErrorRedactsSecret;
var
  P: string;
  C: TConfig;
  S: TConfigSchema;
  R: TConfigRule;
  Err: TStringArray;
begin
  R := SchemaRule('provider.api_key', cvInt);
  SetLength(S, 1);
  S[0] := R;
  P := PathJoinN([CfgBase(), 'redact.toml']);
  WriteFileText(P, 'provider.api_key = "abcdef123456"' + #10, PermDefault);
  C := TConfig.Create(P);
  try
    Err := C.Validate(S);
    CheckEqual(1, Length(Err), 'one error');
    CheckTrue(Pos('abcdef123456', Err[0]) = 0, 'secret not in plain');
    CheckTrue(Pos('********3456', Err[0]) > 0, 'masked value in error');
    CheckEqual('********3456', ConfigRedactValue('provider.api_key', 'abcdef123456'), 'redact pure fn');
    CheckEqual('plain', ConfigRedactValue('agent.name', 'plain'), 'non-secret passthrough');
  finally
    C.Free;
  end;
end;

{ === C2/C11 补齐：Origins 空 env 只返文件层 === }
procedure TestOriginsEmptyEnv;
var
  P: string;
  C: TConfig;
  O: TStringArray;
begin
  UnsetEnv(KEnvRound);
  P := PathJoinN([CfgBase(), 'orig_empty_env.toml']);
  WriteFileText(P, 'a = 1' + #10, PermDefault);
  C := TConfig.Create(P);
  try
    O := C.Origins;
    CheckEqual(1, Length(O), 'no env layer when unset');
    CheckEqual(P, O[0], 'only file layer');
    CheckTrue(Pos('#', C.LayerVersion(0)) > 0, 'layer version has fingerprint');
    CheckEqual('', C.LayerVersion(9), 'layer version oob empty');
  finally
    C.Free;
  end;
end;

{ === C2/C16 补齐：allowlist 三例（谓词 + 丢弃计数 + 非 allow 不生效） ===
  门测 hermetic（双方有效代码保留：清场 9 个 CODE888_TEST_* 透传开关 +
  增量断言 Base+1，make/binary 双环境皆稳定；
  M14-L5-② T-X6：Makefile:267 export 9 键全列（含 CODE888_TEST_CROSS_HOST_TOKEN），
  blanket CODE888_ 快照环已中和全前缀，KTestExports 显式列与 Makefile 同源）。 }
procedure TestEnvAllowlist;
const
  KTestExports: array[0..8] of string = ('CODE888_TEST_HUB_URL',
    'CODE888_TEST_CROSS_HOST', 'CODE888_TEST_QUIC_FACADE',
    'CODE888_TEST_CHAOS', 'CODE888_TEST_TENANT_SCALE',
    'CODE888_TEST_AUDIT_DB', 'CODE888_TEST_SLOW', 'CODE888_TEST_LAN_IP',
    'CODE888_TEST_CROSS_HOST_TOKEN');
var
  P: string;
  C, C0: TConfig;
  Saved: TStringArray;
  CurKeys: TStringArray;
  I: Integer;
  N: string;
  V: string;
  D0: Integer;
  LSaved: array[0..8] of string;
begin
  for I := Low(KTestExports) to High(KTestExports) do
  begin
    V := GetEnv(KTestExports[I]);
    UnsetEnv(KTestExports[I]);
  end;
  try
  CheckTrue(EnvOverlayAllowed('agent.max_rounds'), 'agent prefix allowed');
  CheckTrue(EnvOverlayAllowed('PERMISSION.PROFILE'), 'case-insensitive allowed');
  CheckTrue(EnvOverlayAllowed('session.project_roots'), 'project roots allowed');
  CheckTrue(EnvOverlayAllowed('session.max_budget'), 'session prefix kept per env contract');
  CheckFalse(EnvOverlayAllowed('workspace.apply_mode'), 'unconsumed key dropped');
  CheckFalse(EnvOverlayAllowed('evil.key'), 'unknown dropped');
  CheckFalse(EnvOverlayAllowed(''), 'empty dropped');
  { C2/C16 排序 hermetic（FH，Q-T6 基线在其内层保留）：LoadFromEnv 读全进程
    CODE888_*（`Makefile:267` export 九变量在 make recipe 环境恒在，值空仍
    映射为 dropped 键）；快照并清空全部 CODE888_ 前缀变量再注本例两键，
    finally 逐个恢复。 }
  Saved := nil;
  CurKeys := EnvKeys;
  for I := 0 to High(CurKeys) do
  begin
    N := CurKeys[I];
    if Copy(N, 1, 8) = 'CODE888_' then
    begin
      if TryGetEnv(N, V) then
      begin
        SetLength(Saved, Length(Saved) + 2);
        Saved[High(Saved) - 1] := N;
        Saved[High(Saved)] := V;
      end
      else
      begin
        SetLength(Saved, Length(Saved) + 2);
        Saved[High(Saved) - 1] := N;
        Saved[High(Saved)] := #0'unset-marker';
      end;
      UnsetEnv(N);
    end;
  end;
  SetEnv('CODE888_AGENT__VERBOSE', 'true');
  P := PathJoinN([CfgBase(), 'allow_drop.toml']);
  WriteFileText(P, 'x = 1' + #10, PermDefault);
  { Q-series Q-T6 hermetic baseline + R6 gate hardening（双方有效代码保留，
    FH 全快照外层之内；清场 9 个 CODE888_TEST_* 透传开关（目标 9 合入，
    make 会 export 空值），make/binary 双环境皆稳定）：
    基线只注 VERBOSE（allow，不断言丢弃），再注 EVIL，
    增量恒 +1（evil 必丢且仅此一丢）。基线若含 EVIL 则 +1 恒败，
    故注键顺序即断言语义，不可调换。 }
  C0 := TConfig.Create(P);
  try
    D0 := C0.GetEnvDropped;
  finally
    C0.Free;
  end;
  SetEnv('CODE888_EVIL__KEY', '1');
  SetEnv('CODE888_AGENT__VERBOSE', 'true');
  try
    C := TConfig.Create(P);
    try
      { Makefile 显式 export 的空值 CODE888_TEST_*（R-series 重入开关，
        缺席即 Skip）在 make 下同样进 env 层并被丢弃——但本例基线前已
        全快照清场，故基线 D0 与增量断言在 make/binary 双环境同值；
        若未来 make 注入新的 CODE888_ 键致增量漂移，先查 Makefile
        export（`Makefile:267`），而非放宽为下界。 }
      CheckEqual(D0 + 1, C.GetEnvDropped, 'evil key adds exactly one dropped (hermetic Base+1)');
      CheckTrue(C.GetBool('agent.verbose'), 'allowed env still applies');
      CheckEqual('default', C.GetOrigin('evil.key'), 'dropped key origin default');
    finally
      C.Free;
    end;
  finally
    UnsetEnv('CODE888_EVIL__KEY');
    UnsetEnv('CODE888_AGENT__VERBOSE');
    I := 0;
    while I <= High(Saved) - 1 do
    begin
      if Saved[I + 1] = #0'unset-marker' then
        UnsetEnv(Saved[I])
      else
        SetEnv(Saved[I], Saved[I + 1]);
      Inc(I, 2);
    end;
  end;
  finally
    for I := Low(KTestExports) to High(KTestExports) do
      if LSaved[I] <> '' then
        SetEnv(KTestExports[I], LSaved[I]);
  end;
end;

{ === D3：allowlist 策略双表一致（CONTRACT §12 取舍书面钉住） ===
  精确键 + 前缀 allow；限流/熔断/ fallback 关闭；session 全前缀保留。 }
procedure TestEnvAllowlistPolicy;
begin
  { 精确键 }
  CheckTrue(EnvOverlayAllowed('permission.profile'), 'exact permission.profile');
  CheckTrue(EnvOverlayAllowed('model.small_provider'), 'exact small provider');
  CheckTrue(EnvOverlayAllowed('clipboard'), 'exact clipboard');
  CheckTrue(EnvOverlayAllowed('render_mermaid'), 'exact render mermaid');
  { 前缀 }
  CheckTrue(EnvOverlayAllowed('provider.retry_max'), 'retry prefix');
  CheckTrue(EnvOverlayAllowed('tools.exec_timeout_ms'), 'tools prefix');
  CheckTrue(EnvOverlayAllowed('hooks.tool_gate'), 'hooks prefix');
  CheckTrue(EnvOverlayAllowed('keybinds.cancel'), 'keybinds prefix');
  CheckTrue(EnvOverlayAllowed('status_line'), 'status_line bare');
  CheckTrue(EnvOverlayAllowed('status_line_command'), 'status_line prefix');
  { 关闭：限流/熔断/ fallback 只走文件层 }
  CheckFalse(EnvOverlayAllowed('provider.rate_per_second'), 'rate closed');
  CheckFalse(EnvOverlayAllowed('provider.rate_burst'), 'burst closed');
  CheckFalse(EnvOverlayAllowed('provider.throttle_max_wait_ms'), 'throttle closed');
  CheckFalse(EnvOverlayAllowed('provider.hedge_delay_ms'), 'hedge closed');
  CheckFalse(EnvOverlayAllowed('provider.fallback'), 'fallback closed');
  { session 全前缀保留（契约例） }
  CheckTrue(EnvOverlayAllowed('session.project_roots'), 'session roots');
  CheckTrue(EnvOverlayAllowed('session.max_budget'), 'session contract example');
end;

{ === L6 codeServer888：hub 前缀放行 + 七键纯判定 === }
procedure TestHubPrefixAllowed;
begin
  CheckTrue(EnvOverlayAllowed('hub.enabled'), 'hub prefix allowed');
  CheckTrue(EnvOverlayAllowed('HUB.TRANSPORT'), 'hub case-insensitive');
end;

{ === L6 codeServer888 §19：transport 归一 + 心跳钳制 + 退避解析 + 执行上限 === }
procedure TestHubExecResolve;
var
  Ok: Boolean;
  AMinS, AMaxS: Int64;
begin
  CheckEqual('auto', HubTransportNormalize(''), 'empty to auto');
  CheckEqual('wss', HubTransportNormalize('WSS'), 'case-insensitive');
  CheckEqual('', HubTransportNormalize('grpc'), 'unknown to empty');
  { U-T3 单源：生效值 = Normalize 钳制 + auto→wss 落定（与 link/doctor 同源）。 }
  CheckEqual('wss', HubTransportEffective('auto'), 'effective auto to wss');
  CheckEqual('wss', HubTransportEffective(''), 'effective empty to wss');
  CheckEqual('tcp', HubTransportEffective('tcp'), 'effective tcp passes');
  CheckEqual('', HubTransportEffective('grpc'), 'effective unknown to empty');
  CheckEqual(Int64(15), ClampHubHeartbeatS(0), 'zero to default');
  CheckEqual(Int64(120), ClampHubHeartbeatS(999), 'over to max');
  CheckTrue(HubBackoffParse('1,60', AMinS, AMaxS), 'good shape');
  CheckEqual(Int64(1), AMinS, 'min kept');
  CheckEqual(Int64(60), AMaxS, 'max kept');
  CheckTrue(HubBackoffParse('1,9999', AMinS, AMaxS), 'over clamped');
  CheckEqual(Int64(300), AMaxS, 'max clamped 300');
  CheckFalse(HubBackoffParse('no-comma', AMinS, AMaxS), 'bad shape false');
  CheckFalse(HubBackoffParse('9,3', AMinS, AMaxS), 'inverted false');
  CheckEqual(Int64(512), ExecMemMbResolve(0, Ok), 'mem zero default');
  CheckTrue(Ok, 'mem zero ok');
  CheckEqual(Int64(1024), ExecMemMbResolve(1024, Ok), 'mem in range');
  CheckTrue(Ok, 'mem in range ok');
  CheckFalse(ExecMemMbResolve(16, Ok) = 16, 'mem under rejected');
  CheckFalse(Ok, 'mem under not ok');
  CheckEqual(Int64(60), ExecCpuSResolve(0, Ok), 'cpu zero default');
  CheckTrue(Ok, 'cpu zero ok');
  CheckFalse(ExecCpuSResolve(99999, Ok) = 99999, 'cpu over rejected');
  CheckFalse(Ok, 'cpu over not ok');
  { E-series T-E5：CPU 配额三态（0=关 / 界内百分 / 界外拒）。 }
  CheckEqual(Int64(0), ExecCpuQuotaPctResolve(0, Ok), 'quota zero off');
  CheckTrue(Ok, 'quota zero ok');
  CheckEqual(Int64(100), ExecCpuQuotaPctResolve(100, Ok), 'quota in range');
  CheckTrue(Ok, 'quota in range ok');
  CheckFalse(ExecCpuQuotaPctResolve(401, Ok) = 401, 'quota over rejected');
  CheckFalse(Ok, 'quota over not ok');
  { F-B：子进程 OOM 分数三态（0=继承 / 界内分数 / 界外拒）。 }
  CheckEqual(Int64(0), ExecOomScoreAdjResolve(0, Ok), 'oom zero inherit');
  CheckTrue(Ok, 'oom zero ok');
  CheckEqual(Int64(500), ExecOomScoreAdjResolve(500, Ok), 'oom in range');
  CheckTrue(Ok, 'oom in range ok');
  CheckEqual(Int64(-200), ExecOomScoreAdjResolve(-200, Ok), 'oom negative in range');
  CheckTrue(Ok, 'oom negative ok');
  CheckFalse(ExecOomScoreAdjResolve(1001, Ok) = 1001, 'oom over rejected');
  CheckFalse(Ok, 'oom over not ok');
  CheckFalse(ExecOomScoreAdjResolve(-1001, Ok) = -1001, 'oom under rejected');
  CheckFalse(Ok, 'oom under not ok');
  { E-series T-E6：有效沙箱名纯映射（未配 + 可用→workspace；未配 + 缺席→none）。 }
  CheckEqual('workspace', EffectiveSandboxName('', True), 'empty plus bwrap');
  CheckEqual('workspace', EffectiveSandboxName('none', True), 'none plus bwrap');
  CheckEqual('none', EffectiveSandboxName('none', False), 'none without bwrap');
  CheckEqual('workspace', EffectiveSandboxName('bwrap', False), 'bwrap compat');
  CheckEqual('strict', EffectiveSandboxName('strict', False), 'explicit kept');
  CheckTrue(SandboxWritableCountOk(0), 'writable empty ok');
  CheckTrue(SandboxWritableCountOk(64), 'writable cap ok');
  CheckFalse(SandboxWritableCountOk(65), 'writable over refused');
  CheckFalse(SandboxWritableCountOk(-1), 'writable negative refused');
end;

{ U-T3/R-G7 单源冻结：HubTransportEffective 为传输生效值唯一源
  （link 侧旧 RelayTransportEffective 已退役、无在树定义；等价 shape 由本测锁定；
  TestHubExecResolve 锁归一/钳制/解析，本测锁生效落定全表）。 }
procedure TestHubTransportEffectiveSingleSource;
begin
  CheckEqual('wss', HubTransportEffective('auto'), 'auto lands wss');
  CheckEqual('wss', HubTransportEffective(''), 'empty lands wss');
  CheckEqual('wss', HubTransportEffective(' WSS '), 'trim+case lands wss');
  CheckEqual('tcp', HubTransportEffective('tcp'), 'tcp passes');
  CheckEqual('quic', HubTransportEffective('quic'), 'quic passes');
  CheckEqual('', HubTransportEffective('grpc'), 'unknown refused');
  CheckEqual('', HubTransportEffective('ws'), 'near-miss refused');
end;

{ === D4：项目层 denylist（谓词 + 键表校验） === }
procedure TestProjectLayerDenied;
var
  Err: TStringArray;
begin
  CheckTrue(ProjectLayerDeniedKey('permission.profile'), 'deny profile');
  CheckTrue(ProjectLayerDeniedKey('TOOLS.SANDBOX'), 'deny sandbox case-insensitive');
  CheckTrue(ProjectLayerDeniedKey('tools.sandbox_writable'), 'deny writable');
  CheckTrue(ProjectLayerDeniedKey('model.small_provider'), 'deny routing');
  CheckTrue(ProjectLayerDeniedKey('hooks.tool_gate'), 'deny gate');
  CheckTrue(ProjectLayerDeniedKey('hooks.trusted_sources'), 'deny trust roots');
  CheckTrue(ProjectLayerDeniedKey('provider.key_file'), 'RB3 deny key_file path');
  { R-B50：permission.rules **不再**整键禁入项目层——一刀切 exit 3 会让
    带团队约定的仓库直接不可用，而 deny/confirm 是安全的收紧。放宽语义
    改由裁决层分级把关（workspace.permission.ClassifyProjectRules），
    不在配置层拦。 }
  CheckFalse(ProjectLayerDeniedKey('permission.rules'),
    'R-B50 rules allowed in project layer');
  CheckFalse(ProjectLayerDeniedKey('PERMISSION.RULES'),
    'R-B50 rules allowed in project layer (case-insensitive)');
  { env 仍关闭：env 注入会绕过「用户显式接受」这一步，语义上等同静默放宽。 }
  CheckFalse(EnvOverlayAllowed('permission.rules'), 'R-B50 env closed');
  CheckTrue(ProjectLayerDeniedKey('PROVIDER.KEY_FILE'), 'RB3 deny case-insensitive');
  { H14（2026-11-26 审查）：项目层 base_url 必须禁止——否则恶意仓库可把
    「用户层 0600 key_file 里的 API key」发往自己的端点（实测 POST 带 Bearer）。
    key_file 已被禁，端点同样必须禁，否则防 key_file 被指走的设计被绕过。 }
  CheckTrue(ProjectLayerDeniedKey('provider.base_url'), 'H14 deny base_url in project');
  CheckTrue(ProjectLayerDeniedKey('PROVIDER.BASE_URL'), 'H14 deny case-insensitive');
  CheckFalse(ProjectLayerDeniedKey('agent.max_rounds'), 'allow budgets');
  CheckFalse(ProjectLayerDeniedKey('tools.exec_timeout_ms'), 'allow timeouts');
  CheckFalse(ProjectLayerDeniedKey('session.project_roots'), 'allow roots');
  CheckFalse(ProjectLayerDeniedKey(''), 'empty not denied');
  Err := ValidateProjectLayerKeys(TStringArray.Create('a', 'permission.profile', 'tools.sandbox'));
  CheckEqual(2, Length(Err), 'two denied reported');
  CheckTrue(Pos('denied in project layer', Err[0]) > 0, 'deny reason in error');
  Err := ValidateProjectLayerKeys(TStringArray.Create('agent.max_rounds'));
  CheckEqual(0, Length(Err), 'operational keys pass');
end;

{ R-B3 刀 2：三个 provider 配置键 schema + GetStr + key_file 项目层禁入 }
procedure TestProviderConfigKeys;
var
  P: string;
  C: TConfig;
  Errs: TStringArray;
begin
  P := PathJoinN([CfgBase(), 'rb3_provider.toml']);
  WriteFileText(P,
    'provider.base_url = "https://api.example/v1"' + #10 +
    'provider.key_file = "/home/u/.code888/provider.key"' + #10 +
    'provider.model = "hy4free"' + #10 +
    'provider.stream = "1"' + #10, PermDefault);
  C := TConfig.Create(P);
  try
    CheckEqual('https://api.example/v1',
      C.GetStr(kConfigKeyProviderBaseURL, ''), 'base_url round-trip');
    CheckEqual('/home/u/.code888/provider.key',
      C.GetStr(kConfigKeyProviderKeyFile, ''), 'key_file round-trip');
    CheckEqual('hy4free', C.GetStr(kConfigKeyProviderModel, ''),
      'model round-trip');
    CheckEqual('1', C.GetStr(kConfigKeyProviderStream, ''),
      'stream round-trip');
  finally
    C.Free;
  end;
  { R128：`{env:VAR}` 形式必须**原样读入**（解析发生在 ApplyProviderConfig，
    不在这里）。若这里就把它当路径处理，后面的 env 分支永远走不到。 }
  WriteFileText(P,
    'provider.key_file = "{env:MY_TEST_KEY}"' + #10, PermDefault);
  C := TConfig.Create(P);
  try
    CheckEqual('{env:MY_TEST_KEY}',
      C.GetStr(kConfigKeyProviderKeyFile, ''), 'env form round-trip');
  finally
    C.Free;
  end;
  { 枚举：stream 只收 ''/0/1，非法值必须被 schema 拒（用含新键的
    ExtendedConfigSchema，不用测试的精简 schema） }
  WriteFileText(P, 'provider.stream = "yes"' + #10, PermDefault);
  C := TConfig.Create(P);
  try
    Errs := C.Validate(ExtendedConfigSchema);
    CheckTrue(Length(Errs) > 0, 'bad stream enum rejected');
  finally
    C.Free;
  end;
end;

{ === D4：安全门双视图（env 置顶展示 vs 文件层安全判定） === }
procedure TestWithoutEnvView;
var
  P: string;
  C: TConfig;
begin
  UnsetEnv('CODE888_AGENT__NAME');
  SetEnv('CODE888_AGENT__NAME', 'env-name');
  P := PathJoinN([CfgBase(), 'noenv.toml']);
  WriteFileText(P, '[agent]' + #10 + 'name = "file-name"' + #10, PermDefault);
  try
    C := TConfig.Create(P);
    try
      CheckEqual('env-name', C.GetStr('agent.name'), 'merged view sees env');
      CheckEqual('file-name', C.GetStrWithoutEnv('agent.name', 'fb'), 'file view ignores env');
      CheckEqual('env', C.GetOrigin('agent.name'), 'origin still env');
      CheckEqual('fb', C.GetStrWithoutEnv('missing.key', 'fb'), 'missing returns default');
    finally
      C.Free;
    end;
  finally
    UnsetEnv('CODE888_AGENT__NAME');
  end;
end;

{ === D4：层角色定位（下标 + 键清单 + 越界） === }
procedure TestLayerKeysIndex;
var
  L1, L2: string;
  C: TConfig;
begin
  L1 := PathJoinN([CfgBase(), 'idx1.toml']);
  L2 := PathJoinN([CfgBase(), 'idx2.toml']);
  WriteFileText(L1, 'a = 1' + #10 + 'b = 2' + #10, PermDefault);
  WriteFileText(L2, 'a = 9' + #10, PermDefault);
  C := TConfig.Create([L1, L2]);
  try
    CheckEqual(0, C.LayerIndexOf(L1), 'base index');
    CheckEqual(1, C.LayerIndexOf(L2), 'top index');
    CheckEqual(-1, C.LayerIndexOf('no-such-layer'), 'unknown index');
    CheckEqual(2, Length(C.LayerKeys(0)), 'base two keys');
    CheckEqual(1, Length(C.LayerKeys(1)), 'top one key');
    CheckEqual(0, Length(C.LayerKeys(99)), 'oob empty');
  finally
    C.Free;
  end;
end;

{ === C2/C17 补齐：version 装配两例（命中覆盖 + 坏条剥离保可用） === }
procedure TestApplyVersionHit;
var
  P: string;
  C: TConfig;
begin
  P := PathJoinN([CfgBase(), 'apply_ver.toml']);
  WriteFileText(P,
    'agent.max_rounds = 5' + #10 +
    '[version_overrides.patch1]' + #10 +
    'min_version = "1.7.0"' + #10 +
    'key = "agent.max_rounds"' + #10 +
    'value = "7"' + #10, PermDefault);
  C := TConfig.Create(P);
  try
    CheckTrue(C.ApplyVersion('1.8.0'), 'apply ok');
    CheckEqual('7', C.GetStr('agent.max_rounds'), 'patched value');
    CheckEqual('default', C.GetOrigin('version_overrides.patch1.key'), 'strip key peeled');
  finally
    C.Free;
  end;
end;

procedure TestApplyVersionBadStripped;
var
  P: string;
  C: TConfig;
begin
  P := PathJoinN([CfgBase(), 'apply_ver_bad.toml']);
  WriteFileText(P,
    'agent.max_rounds = 5' + #10 +
    '[version_overrides.bad]' + #10 +
    'min_version = "oops"' + #10 +
    'key = "agent.max_rounds"' + #10 +
    'value = "7"' + #10, PermDefault);
  C := TConfig.Create(P);
  try
    CheckTrue(C.ApplyVersion('1.8.0'), 'bad entry stripped keeps usable');
    CheckEqual('5', C.GetStr('agent.max_rounds'), 'base value kept');
    CheckTrue(C.GetLastErr <> '', 'strip reason recorded');
  finally
    C.Free;
  end;
end;

{ === C2/C18 补齐：warn-skip 沿用（发现层坏可跳过语义保持） === }
procedure TestWarnSkipKept;
begin
  CheckFalse(ConfigLayerWarnSkip('', False), 'no error no skip kept');
  CheckFalse(ConfigLayerWarnSkip('x', True), 'explicit fails kept');
  CheckTrue(ConfigLayerWarnSkip('x', False), 'discovered skips kept');
end;

{ === C2/C10 补齐：Unwatch 两例（停监听后无回调 + Watch(nil) 即 Unwatch） === }
procedure TestUnwatchStopsCallback;
var
  P: string;
  C: TConfig;
  I: Integer;
begin
  P := PathJoinN([CfgBase(), 'unwatch.toml']);
  WriteFileText(P, '[agent]' + #10 + 'max_rounds = 5' + #10, PermDefault);
  C := TConfig.Create(P);
  GReloadCount := 0;
  try
    C.Watch(@OnChangeCb);
    C.Unwatch;
    for I := 0 to 3 do
    begin
      TSleep.ForDuration(TDuration.FromMilliseconds(20));
      WriteFileText(P,
        '[agent]' + #10 +
        'max_rounds = 9' + #10 +
        'extra = "unwatch-' + IntToStr(I) + '"' + #10, PermDefault);
      C.CheckReload;
    end;
    CheckEqual(0, GReloadCount, 'no callback after unwatch');
    CheckEqual(False, C.CheckReload, 'check without watcher false');
  finally
    C.Free;
  end;
end;

procedure TestWatchNilIsUnwatch;
var
  P: string;
  C: TConfig;
begin
  P := PathJoinN([CfgBase(), 'watch_nil.toml']);
  WriteFileText(P, 'a = 1' + #10, PermDefault);
  C := TConfig.Create(P);
  GReloadCount := 0;
  try
    C.Watch(@OnChangeCb);
    C.Watch(nil);
    CheckEqual(False, C.CheckReload, 'nil watch stops watcher');
    CheckEqual(0, GReloadCount, 'no callback after nil watch');
  finally
    C.Free;
  end;
end;

{ === C2/C5 补齐：时限断言（CheckReload 无变化 <500ms 小文件） === }
procedure TestCheckReloadFastWhenStable;
var
  P: string;
  C: TConfig;
  T0, T1: Int64;
begin
  P := PathJoinN([CfgBase(), 'fast.toml']);
  WriteFileText(P, 'a = 1' + #10, PermDefault);
  C := TConfig.Create(P);
  try
    C.Watch(@OnChangeCb);
    T0 := UnixNowMs;
    CheckEqual(False, C.CheckReload, 'stable no reload');
    T1 := UnixNowMs;
    CheckTrue((T1 - T0) < 500, 'stable check under 500ms');
  finally
    C.Free;
  end;
end;

{ === C2/C19 补齐：互斥组（同组两键并存即错；单键通过） === }
procedure TestMutualEx;
var
  P: string;
  C: TConfig;
  S: TConfigSchema;
  R: TConfigRule;
  Err: TStringArray;
begin
  R := SchemaRule('tools.sandbox', cvStr);
  R.MutualEx := 'sandbox-mode';
  SetLength(S, 1);
  S[0] := R;
  R := SchemaRule('tools.exec_allowlist', cvStrArray);
  R.MutualEx := 'sandbox-mode';
  SetLength(S, 2);
  S[1] := R;
  P := PathJoinN([CfgBase(), 'mutex_both.toml']);
  WriteFileText(P, 'tools.sandbox = "none"' + #10 +
    'tools.exec_allowlist = ["ls"]' + #10, PermDefault);
  C := TConfig.Create(P);
  try
    Err := C.Validate(S);
    CheckEqual(1, Length(Err), 'mutex pair reported');
    CheckTrue(Pos('mutually exclusive', Err[0]) > 0, 'mutex reason in error');
  finally
    C.Free;
  end;
  P := PathJoinN([CfgBase(), 'mutex_single.toml']);
  WriteFileText(P, 'tools.sandbox = "none"' + #10, PermDefault);
  C := TConfig.Create(P);
  try
    Err := C.Validate(S);
    CheckEqual(0, Length(Err), 'single mutex key passes');
  finally
    C.Free;
  end;
end;

{ === D5：扁平诚实名同义（alias 等价） + /version 剥离 === }
procedure TestFlatMergeAliasVerStrip;
var
  BK, BV, TK, TV, OK1, OV1, OK2, OV2: TStringArray;
  P: string;
  C: TConfig;
  I: Integer;
  Same: Boolean;
begin
  BK := TStringArray.Create('a', 'arr');
  BV := TStringArray.Create('1', '[1]');
  TK := TStringArray.Create('arr');
  TV := TStringArray.Create('[2]');
  CheckTrue(ConfigFlatMergeKeys(BK, BV, TK, TV, OK1, OV1), 'flat merge ok');
  CheckTrue(ConfigDeepMergeKeys(BK, BV, TK, TV, OK2, OV2), 'deep merge ok');
  Same := (Length(OK1) = Length(OK2)) and (Length(OV1) = Length(OV2));
  for I := 0 to High(OK1) do
    Same := Same and (OK1[I] = OK2[I]) and (OV1[I] = OV2[I]);
  CheckTrue(Same, 'alias equivalent');
  P := PathJoinN([CfgBase(), 'verstrip.toml']);
  WriteFileText(P,
    'agent.max_rounds = 5' + #10 +
    '[version]' + #10 +
    'tag = "1.8.0"' + #10 +
    '[version_overrides.patch1]' + #10 +
    'min_version = "1.7.0"' + #10 +
    'key = "agent.max_rounds"' + #10 +
    'value = "7"' + #10, PermDefault);
  C := TConfig.Create(P);
  try
    CheckTrue(C.ApplyVersion('1.8.0'), 'apply ok');
    CheckEqual('7', C.GetStr('agent.max_rounds'), 'patched value');
    CheckEqual('default', C.GetOrigin('version.tag'), 'version section stripped');
  finally
    C.Free;
  end;
end;

{ === D8：首坏文案脱敏（坏 TOML 含疑似密钥行：带路径行列，无明文回显） === }
{ R196：坏配置必须留一份 0600 原样副本；已有副本不覆盖。 }
{ R197：成功校验后保存 last-good；内容相同不重写；变化则更新。 }
procedure TestR197KeepLastGoodConfig;
var
  P, Lg: string;
  Mode: Integer;
begin
  P := PathJoinN([CfgBase(), 'r197-last-good.toml']);
  Lg := P + '.last-good.bak';
  if FileExists(Lg) then
    Remove(Lg);
  if FileExists(P) then
    Remove(P);
  WriteFileText(P, 'a=1' + #10, PermDefault);
  KeepLastGoodConfig(P);
  CheckTrue(FileExists(Lg), 'last-good created');
  CheckEqual('a=1' + #10, ReadFileText(Lg), 'bytes equal');
  Mode := Int64(Stat(Lg).Permission and $1FF);
  CheckEqual(Int64($180), Int64(Mode), 'last-good 0600');
  WriteFileText(P, 'a=2' + #10, PermDefault);
  KeepLastGoodConfig(P);
  CheckEqual('a=2' + #10, ReadFileText(Lg), 'last-good updated');
  Remove(Lg);
  Remove(P);
end;

procedure TestR196CorruptConfigBackup;
var
  P, Bak, Bad: string;
  C: TConfig;
  Raised: Boolean;
begin
  P := PathJoinN([CfgBase(), 'r196-bad.toml']);
  Bak := P + '.corrupt.bak';
  if FileExists(Bak) then
    Remove(Bak);
  Bad := 'key = [unclosed' + #10;
  WriteFileText(P, Bad, PermDefault);
  Raised := False;
  try
    C := TConfig.Create(P);
    C.Free;
  except
    on E: EConfigError do
      Raised := True;
  end;
  CheckTrue(Raised, 'bad toml raises');
  CheckTrue(FileExists(Bak), 'corrupt copy kept');
  CheckEqual(Bad, ReadFileText(Bak), 'copy is byte-identical');
  CheckEqual(Int64($180), Int64(Stat(Bak).Permission and $1FF),
    'copy is 0600');
  WriteFileText(P, 'key = [another' + #10, PermDefault);
  try
    C := TConfig.Create(P);
    C.Free;
  except
    on E: EConfigError do ;
  end;
  CheckEqual(Bad, ReadFileText(Bak), 'first copy not overwritten');
  Remove(Bak);
end;

procedure TestBadTomlErrorRedacted;
var
  P, Msg: string;
  C: TConfig;
begin
  P := PathJoinN([CfgBase(), 'bad_secret.toml']);
  WriteFileText(P, 'provider.api_key = "sk-secret-abcdef123456' + #10, PermDefault);
  Msg := '';
  try
    C := TConfig.Create(P);
    C.Free;
  except
    on E: EConfigError do
      Msg := E.Message;
  end;
  CheckTrue(Msg <> '', 'bad toml raises');
  CheckTrue(Pos(P, Msg) > 0, 'error carries layer path');
  CheckTrue(Pos('sk-secret-abcdef123456', Msg) = 0, 'secret not echoed in error');
end;

{ === D2 补齐：快速连续保存抖动收敛（EDGE-005） ===
  连续 12 次写合法文件（值各异），每次轮询；最终排空后值收敛到最后一次内容，
  回调 ≥1，不崩溃。wall-clock 预算 <5s（含 TSleep 轮询）。 }
procedure TestWatchJitterConverges;
var
  P: string;
  C: TConfig;
  I: Integer;
begin
  P := PathJoinN([CfgBase(), 'jitter.toml']);
  MkdirAll(PathDir(P), PermDirDefault);
  WriteFileText(P,
    '[agent]' + #10 +
    'max_rounds = 100' + #10, PermDefault);
  C := TConfig.Create(P);
  GReloadCount := 0;
  try
    C.Watch(@OnChangeCb);
    for I := 1 to 12 do
    begin
      TSleep.ForDuration(TDuration.FromMilliseconds(20));
      WriteFileText(P,
        '[agent]' + #10 +
        'max_rounds = ' + IntToStr(100 + I) + #10 +
        'extra = "jitter-' + IntToStr(I) + '"' + #10, PermDefault);
      C.CheckReload;
    end;
    { 排空：确保最后一次写入被 watcher 命中 }
    for I := 0 to 20 do
    begin
      if C.GetInt('agent.max_rounds', -1) = 112 then
        Break;
      TSleep.ForDuration(TDuration.FromMilliseconds(20));
      WriteFileText(P,
        '[agent]' + #10 +
        'max_rounds = 112' + #10 +
        'extra = "jitter-12"' + #10, PermDefault);
      C.CheckReload;
    end;
    CheckEqual(Int64(112), C.GetInt('agent.max_rounds'), 'jitter converges to last write');
    CheckTrue(GReloadCount > 0, 'jitter fired callback at least once');
  finally
    C.Free;
  end;
end;

{ === T-25：新键单源（14 键；config 表 / cli schema / env / 文档四处一致） === }

function T25SpecIndex(const AKey: string): Integer;
var
  Specs: TConfigKeySpecArray;
  I: Integer;
begin
  Specs := ExtendedConfigKeySpecs;
  for I := 0 to High(Specs) do
    if Specs[I].Key = AKey then
      Exit(I);
  Result := -1;
end;

function T25SchemaHits(const ASchema: TConfigSchema; const AKey: string): Integer;
var
  I: Integer;
begin
  Result := 0;
  for I := 0 to High(ASchema) do
    if LowerCase(ASchema[I].Key) = LowerCase(AKey) then
      Inc(Result);
end;

{ 从 markdown 行内取第 AIndex 个反引号代码段（0 基）。空即无。 }
function T25CodeSpan(const ALine: string; AIndex: Integer): string;
var
  I, N, P, Q: Integer;
begin
  Result := '';
  N := -1;
  P := 0;
  I := 1;
  while I <= Length(ALine) do
  begin
    if ALine[I] = '`' then
    begin
      Q := I + 1;
      while (Q <= Length(ALine)) and (ALine[Q] <> '`') do
        Inc(Q);
      if Q > Length(ALine) then
        Exit;
      Inc(N);
      if N = AIndex then
      begin
        Result := Copy(ALine, I + 1, Q - I - 1);
        Exit;
      end;
      I := Q + 1;
    end
    else
      Inc(I);
  end;
end;

{ 文档键表块：标记行之间的表格首列键集合（保序去重）。 }
function T25DocKeys(const APath, ABeginMark, AEndMark: string): TStringArray;
var
  Text, Line, Key: string;
  Lines: TStringArray;
  I, J, N: Integer;
  InBlock: Boolean;
begin
  Result := nil;
  if not FileExists(APath) then
    Exit;
  Text := ReadFileText(APath);
  Lines := SplitString(Text, #10);
  InBlock := False;
  N := 0;
  for I := 0 to High(Lines) do
  begin
    Line := Trim(Lines[I]);
    if Line = ABeginMark then
    begin
      InBlock := True;
      Continue;
    end;
    if Line = AEndMark then
      Break;
    if not InBlock then
      Continue;
    if (Line = '') or (Line[1] <> '|') then
      Continue;
    Key := T25CodeSpan(Line, 0);
    if Key = '' then
      Continue;
    J := 0;
    while (J < N) and (Result[J] <> Key) do
      Inc(J);
    if J < N then
      Continue;
    SetLength(Result, N + 1);
    Result[N] := Key;
    Inc(N);
  end;
end;

{ 表格行第 AIndex 个单元格（0 基；不含首尾竖线）；越界回空串。 }
function T25CellAt(const ALine: string; AIndex: Integer): string;
var
  I, N, StartPos: Integer;
begin
  Result := '';
  N := 0;
  StartPos := 0;
  for I := 1 to Length(ALine) do
    if ALine[I] = '|' then
    begin
      if (N = AIndex) and (StartPos > 0) then
      begin
        Result := Trim(Copy(ALine, StartPos, I - StartPos));
        Exit;
      end;
      Inc(N);
      StartPos := I + 1;
    end;
end;

{ 文档中首个「首列＝`AKey`」的表格行（避免正文/命令行行先提到键造成误取）。 }
function T25DocRow(const APath, AKey: string): string;
var
  Text: string;
  Lines: TStringArray;
  I: Integer;
begin
  Result := '';
  if not FileExists(APath) then
    Exit;
  Text := ReadFileText(APath);
  Lines := SplitString(Text, #10);
  for I := 0 to High(Lines) do
    if (Trim(Lines[I]) <> '') and (Trim(Lines[I])[1] = '|') and
       (T25CellAt(Lines[I], 1) = '`' + AKey + '`') then
      Exit(Lines[I]);
end;

procedure TestF05CompactionConfig;
var
  P: string;
  C: TConfig;
  B: TRuntimeBudget;
  R: TRuntimeRetry;
  E: TRuntimeEnv;
  K: TCompactKnobs;
  Entry: TCatalogEntry;
  Expected: Int64;
begin
  MkdirAll(CfgBase);
  P := PathJoinN([CfgBase, 'f05-compaction.toml']);
  WriteFileText(P,
    '[agent]' + #10 +
    'compaction_tail_turns = 2' + #10 +
    'compaction_preserve_recent = 4' + #10 +
    'compaction_prune_tool_results = false' + #10 +
    'compaction_token_budget = 12345' + #10 +
    'compaction_auto = false' + #10 +
    'compaction_threshold_percent = 50' + #10);
  C := TConfig.Create(P);
  B := TRuntimeBudget.Create;
  R := TRuntimeRetry.Create;
  E := TRuntimeEnv.Create;
  try
    ApplyRuntimeConfig(B, R, E, C);
    K := B.CompactionKnobs;
    CheckEqual(2, K.TailTurns, 'tail turns from config');
    CheckEqual(4, K.PreserveRecent, 'preserve from config');
    CheckFalse(K.PruneToolResults, 'prune false from config');
    CheckEqual(Int64(12345), K.TokenBudget, 'token budget from config');
    CheckFalse(K.AutoCompact, 'auto false from config');
    { threshold 与显式 token_budget 互斥：显式 budget 优先，不再覆盖。 }
    ApplyCompactionModelThreshold(B, C, 'anthropic', 'claude-sonnet-4-20250514');
    K := B.CompactionKnobs;
    CheckEqual(Int64(12345), K.TokenBudget, 'explicit budget wins threshold');

    { 只给 percentage：按 catalog 上下文 × 50% 设预算。 }
    WriteFileText(P,
      '[agent]' + #10 + 'compaction_threshold_percent = 50' + #10);
    C.Free;
    C := TConfig.Create(P);
    B.SetCompactionTokenBudget(0);
    if CatalogResolve('anthropic', 'claude-sonnet-4-20250514', Entry) and
      (Entry.ContextTokens > 0) then
    begin
      Expected := (Entry.ContextTokens * 50) div 100;
      ApplyCompactionModelThreshold(B, C, 'anthropic', 'claude-sonnet-4-20250514');
      CheckEqual(Expected, B.CompactionKnobs.TokenBudget,
        'catalog threshold budget');
    end
    else
      Check(False, 'catalog fixture model missing');
  finally
    E.Free;
    R.Free;
    B.Free;
    C.Free;
    RemoveAll(P);
  end;
end;

{ R185：端点展示不得带 userinfo/query/fragment（可能含 key）。 }
procedure TestR185CliSafeEndpoint;
begin
  CheckEqual('http://127.0.0.1:3425/v1',
    CliSafeEndpoint('http://user:sk-secret@127.0.0.1:3425/v1?key=sk-leak#f'),
    'userinfo and query stripped');
  CheckEqual('https://api.example.com/v1',
    CliSafeEndpoint('https://api.example.com/v1'), 'plain endpoint intact');
  CheckEqual('http://h/path@x',
    CliSafeEndpoint('http://h/path@x'), '@ in path is not userinfo');
  CheckEqual('http://h',
    CliSafeEndpoint('http://h?k=1'), 'query stripped');
end;

procedure TestT25KeyTable;
const
  { R72：+provider.name（34 → 35）。所选 provider 名必须持久化，否则 init
    配好的真 provider 在下次运行会被静默丢弃。 }
  kExpected = 35;
var
  Specs: TConfigKeySpecArray;
  Schema: TConfigSchema;
  I,J, Hits: Integer;
  Spec: TConfigKeySpec;
  Rule: TConfigRule;
begin
  Specs := ExtendedConfigKeySpecs;
  Schema := BuildCliConfigSchema;
  CheckEqual(kExpected, Length(Specs), 'T-25 spec count');
  { T4.5：legacy 面 48 + keybinds 两动作 2 = 50。 }
  { R-B38：+1 = permission.rules（schema 85 → 86 键）；LR-44：+1 =
    schema_version（86 → 87 键）。 }
  { F01：+permission.mode（1）；F05a：+agent.compaction_*（6）。 }
  CheckEqual(kExpected + 60, Length(Schema), 'full schema = 53 legacy (incl. schema_version) + T4.5 2 + T-25 + R-B38 + F01 mode + F05a compaction 6');
  for I := 0 to High(Specs) do
  begin
    CheckTrue(Specs[I].Key <> '', 'spec key non-empty');
    CheckTrue(Specs[I].Doc <> '', 'spec doc non-empty: ' + Specs[I].Key);
    CheckTrue(IsExtendedConfigKey(Specs[I].Key), 'extended key: ' + Specs[I].Key);
    CheckTrue(EnvOverlayAllowed(Specs[I].Key), 'env allowed: ' + Specs[I].Key);
    CheckTrue(TryExtendedConfigKeySpec(Specs[I].Key, Spec), 'spec lookup: ' + Specs[I].Key);
    CheckEqual(Ord(Specs[I].Kind), Ord(Spec.Kind), 'spec kind: ' + Specs[I].Key);
    CheckTrue(TryExtendedConfigRule(Specs[I].Key, Rule), 'rule lookup: ' + Specs[I].Key);
    CheckEqual(Ord(Specs[I].Kind), Ord(Rule.Kind), 'rule kind: ' + Specs[I].Key);
    CheckEqual(Specs[I].Min, Rule.Min, 'rule min: ' + Specs[I].Key);
    CheckEqual(Specs[I].Max, Rule.Max, 'rule max: ' + Specs[I].Key);
    CheckEqual(Length(Specs[I].Enum), Length(Rule.Enum), 'rule enum len: ' + Specs[I].Key);
    Hits := 0;
    for J := 0 to High(Specs) do
      if Specs[J].Key = Specs[I].Key then
        Inc(Hits);
    CheckEqual(1, Hits, 'spec unique: ' + Specs[I].Key);
    CheckEqual(1, T25SchemaHits(Schema, Specs[I].Key), 'schema unique: ' + Specs[I].Key);
  end;
  CheckTrue(EnvOverlayAllowed('PROVIDER.MODEL'), 'env case-insensitive: provider.model');
  CheckTrue(EnvOverlayAllowed('TUI.FRAME_MAX_UNITS'), 'env case-insensitive: tui.frame_max_units');
  CheckTrue(EnvOverlayAllowed('provider.retry_max'), 'legacy retry prefix kept');
  CheckTrue(EnvOverlayAllowed('session.max_budget'), 'legacy session prefix kept');
  CheckTrue(not EnvOverlayAllowed('provider.unknown'), 'provider namespace not blanket-allowed');
  CheckTrue(not EnvOverlayAllowed('tui.unknown'), 'tui namespace not blanket-allowed');
  CheckTrue(not EnvOverlayAllowed('context.unknown'), 'context namespace not blanket-allowed');
end;

procedure TestT25Defaults;
var
  P: string;
  C: TConfig;
begin
  CheckEqual('', ExtendedConfigKeyDefaultStr(kConfigKeyProviderModel), 'default provider.model');
  CheckEqual('', ExtendedConfigKeyDefaultStr(kConfigKeyProviderEffort), 'default provider.effort');
  CheckTrue(ExtendedConfigKeyDefaultBool(kConfigKeyContextProjectInstructions), 'default context.project_instructions');
  CheckEqual(Int64(65536), ExtendedConfigKeyDefaultInt(kConfigKeyContextMaxBytes), 'default context.max_bytes');
  CheckEqual('', ExtendedConfigKeyDefaultStr(kConfigKeyMcpServers), 'default mcp.servers');
  CheckTrue(not ExtendedConfigKeyDefaultBool(kConfigKeyWorkflowEnabled), 'default workflow.enabled');
  CheckEqual(Int64(0), ExtendedConfigKeyDefaultInt(kConfigKeyWorkflowMaxSteps), 'default workflow.max_steps');
  CheckTrue(not ExtendedConfigKeyDefaultBool(kConfigKeySessionCheckpointPerPrompt), 'default session.checkpoint_per_prompt');
  CheckEqual('grok-night', ExtendedConfigKeyDefaultStr(kConfigKeyTuiTheme), 'default tui.theme');
  CheckTrue(ExtendedConfigKeyDefaultBool(kConfigKeyTuiAnimations), 'default tui.animations');
  CheckFalse(ExtendedConfigKeyDefaultBool(kConfigKeyTuiReducedMotion), 'default tui.reduced_motion');
  CheckTrue(ExtendedConfigKeyDefaultBool(kConfigKeyTuiMouse), 'default tui.mouse');
  CheckEqual(Int64(3), ExtendedConfigKeyDefaultInt(kConfigKeyTuiScrollStep), 'default tui.scroll.step');
  CheckEqual(Int64(16), ExtendedConfigKeyDefaultInt(kConfigKeyTuiFrameMinIntervalMs), 'default tui.frame_min_interval_ms');
  CheckEqual(Int64(0), ExtendedConfigKeyDefaultInt(kConfigKeyTuiFrameMaxUnits), 'default tui.frame_max_units');
  { E4：编辑器可定制层十六键缺省 = E3 现状 }
  CheckTrue(ExtendedConfigKeyDefaultBool(kConfigKeyTuiEditorLineNumbers), 'default tui.editor.line_numbers');
  CheckTrue(ExtendedConfigKeyDefaultBool(kConfigKeyTuiEditorSignColumn), 'default tui.editor.sign_column');
  CheckEqual(Int64(1), ExtendedConfigKeyDefaultInt(kConfigKeyTuiEditorGutterPad), 'default tui.editor.gutter_pad');
  CheckEqual(Int64(4), ExtendedConfigKeyDefaultInt(kConfigKeyTuiEditorTabWidth), 'default tui.editor.tab_width');
  CheckTrue(ExtendedConfigKeyDefaultBool(kConfigKeyTuiEditorCursorLine), 'default tui.editor.cursorline');
  CheckEqual(Int64(0), ExtendedConfigKeyDefaultInt(kConfigKeyTuiEditorColorColumn), 'default tui.editor.colorcolumn');
  CheckFalse(ExtendedConfigKeyDefaultBool(kConfigKeyTuiEditorEolMarks), 'default tui.editor.eol_marks');
  CheckTrue(ExtendedConfigKeyDefaultBool(kConfigKeyTuiEditorWrap), 'default tui.editor.wrap');
  CheckEqual(Int64(0), ExtendedConfigKeyDefaultInt(kConfigKeyTuiEditorScrollOff), 'default tui.editor.scrolloff');
  CheckEqual(Int64(0), ExtendedConfigKeyDefaultInt(kConfigKeyTuiEditorHighlightMaxLines), 'default tui.editor.highlight_max_lines');
  CheckEqual('', ExtendedConfigKeyDefaultStr(kConfigKeyTuiEditorColorGutter), 'default tui.editor.color.gutter');
  CheckEqual('', ExtendedConfigKeyDefaultStr(kConfigKeyTuiEditorColorSign), 'default tui.editor.color.sign');
  { 空配置：缺省由消费点按规范表取（本测只证明空档不报错且读取路径通） }
  P := PathJoinN([CfgBase(), 't25_defaults.toml']);
  WriteFileText(P, '', PermDefault);
  C := TConfig.Create(P);
  try
    CheckEqual(0, Length(C.Validate(BuildCliConfigSchema)), 'empty config validates');
    CheckEqual(ExtendedConfigKeyDefaultStr(kConfigKeyTuiTheme),
      C.GetStr(kConfigKeyTuiTheme, ExtendedConfigKeyDefaultStr(kConfigKeyTuiTheme)),
      'empty config reads canonical TUI default');
  finally
    C.Free;
  end;
end;

procedure TestT25Validate;
var
  P: string;
  C: TConfig;
  Err: TStringArray;
  I: Integer;
  Seen: Integer;
begin
  P := PathJoinN([CfgBase(), 't25_valid.toml']);
  WriteFileText(P,
    '[provider]' + #10 +
    'model = "gpt-5"' + #10 +
    'effort = "high"' + #10 +
    '[context]' + #10 +
    'project_instructions = true' + #10 +
    'max_bytes = 131072' + #10 +
    '[mcp]' + #10 +
    'servers = ''[{"name":"fs","transport":"stdio","command":"fsrv"}]''' + #10 +
    '[workflow]' + #10 +
    'enabled = true' + #10 +
    'max_steps = 8' + #10 +
    '[session]' + #10 +
    'checkpoint_per_prompt = true' + #10 +
    '[tui]' + #10 +
    'theme = "tokyo-night"' + #10 +
    'animations = false' + #10 +
    'mouse = false' + #10 +
    'frame_min_interval_ms = 8' + #10 +
    'frame_max_units = 4096' + #10 +
    '[tui.scroll]' + #10 +
    'step = 5' + #10,
    PermDefault);
  C := TConfig.Create(P);
  try
    Err := C.Validate(BuildCliConfigSchema);
    CheckEqual(0, Length(Err), 'all T-25 keys valid');
    CheckEqual('gpt-5', C.GetStr(kConfigKeyProviderModel), 'read provider.model');
    CheckEqual('high', C.GetStr(kConfigKeyProviderEffort), 'read provider.effort');
    CheckTrue(C.GetBool(kConfigKeyWorkflowEnabled), 'read workflow.enabled');
    CheckEqual(Int64(8), C.GetInt(kConfigKeyWorkflowMaxSteps), 'read workflow.max_steps');
    CheckEqual(Int64(5), C.GetInt(kConfigKeyTuiScrollStep), 'read tui.scroll.step');
    CheckEqual('tokyo-night', C.GetStr(kConfigKeyTuiTheme), 'read tui.theme');
    CheckEqual(Pos('"fs"', C.GetStr(kConfigKeyMcpServers)) > 0, True, 'read mcp.servers raw JSON');
  finally
    C.Free;
  end;

  P := PathJoinN([CfgBase(), 't25_bad.toml']);
  WriteFileText(P,
    '[provider]' + #10 +
    'effort = "ultra"' + #10 +
    '[context]' + #10 +
    'max_bytes = -1' + #10 +
    '[workflow]' + #10 +
    'enabled = "sometimes"' + #10 +
    '[tui]' + #10 +
    'theme = "neon"' + #10 +
    'frame_max_units = 1000001' + #10 +
    '[tui.scroll]' + #10 +
    'step = 0' + #10,
    PermDefault);
  C := TConfig.Create(P);
  try
    Err := C.Validate(BuildCliConfigSchema);
    CheckEqual(6, Length(Err), 'six invalid T-25 values reported');
    Seen := 0;
    for I := 0 to High(Err) do
    begin
      if Pos(kConfigKeyProviderEffort, Err[I]) > 0 then Inc(Seen);
      if Pos(kConfigKeyContextMaxBytes, Err[I]) > 0 then Inc(Seen);
      if Pos(kConfigKeyWorkflowEnabled, Err[I]) > 0 then Inc(Seen);
      if Pos(kConfigKeyTuiTheme, Err[I]) > 0 then Inc(Seen);
      if Pos(kConfigKeyTuiFrameMaxUnits, Err[I]) > 0 then Inc(Seen);
      if Pos(kConfigKeyTuiScrollStep, Err[I]) > 0 then Inc(Seen);
    end;
    CheckEqual(6, Seen, 'each invalid key named exactly once');
  finally
    C.Free;
  end;

  P := PathJoinN([CfgBase(), 't25_unknown.toml']);
  WriteFileText(P,
    '[provider]' + #10 +
    'model = "x"' + #10 +
    'mystery = 1' + #10,
    PermDefault);
  C := TConfig.Create(P);
  try
    CheckEqual(0, Length(C.Validate(BuildCliConfigSchema)), 'unknown tolerated by default');
    Err := C.Validate(BuildCliConfigSchema, True);
    CheckEqual(1, Length(Err), 'strict mode reports unknown key');
    CheckTrue(Pos('provider.mystery', Err[0]) > 0, 'strict error names unknown key');
  finally
    C.Free;
  end;
end;

procedure TestT25DocsTable;
const
  kDoc = 'docs/user-guide.md';
  kContract = 'docs/config/CONTRACT.md';
var
  Specs: TConfigKeySpecArray;
  Keys: TStringArray;
  I, J: Integer;
  Row, Token: string;
  Found: Boolean;
begin
  CheckTrue(FileExists(kDoc), 'user-guide exists');
  CheckTrue(FileExists(kContract), 'config CONTRACT exists');
  Keys := T25DocKeys(kDoc,
    '<!-- code888:config-keys:begin -->', '<!-- code888:config-keys:end -->');
  CheckEqual(35, Length(Keys), 'user-guide key table has 35 T-25 keys');
  Specs := ExtendedConfigKeySpecs;
  for I := 0 to High(Specs) do
  begin
    Found := False;
    for J := 0 to High(Keys) do
      if Keys[J] = Specs[I].Key then
        Found := True;
    CheckTrue(Found, 'user-guide documents ' + Specs[I].Key);
    Row := T25DocRow(kDoc, Specs[I].Key);
    CheckTrue(Row <> '', 'user-guide row: ' + Specs[I].Key);
    Token := Specs[I].DefaultText;
    if Token = '' then
      Token := '""';
    CheckTrue(Pos(Token, Row) > 0, 'user-guide default matches spec: ' + Specs[I].Key);
    Row := T25DocRow(kContract, Specs[I].Key);
    CheckTrue(Row <> '', 'config CONTRACT row: ' + Specs[I].Key);
  end;
end;

{ E4：编辑器十六键 schema 校验（范围 + 颜色 pattern；空串合法 = 沿主题）。 }
procedure TestT25EditorKeysValidate;
var
  P: string;
  C: TConfig;
  Err: TStringArray;
  I, Seen: Integer;
begin
  P := PathJoinN([CfgBase(), 't25_editor.toml']);
  WriteFileText(P,
    '[tui.editor]' + #10 +
    'line_numbers = false' + #10 +
    'sign_column = true' + #10 +
    'gutter_pad = 0' + #10 +
    'tab_width = 8' + #10 +
    'cursorline = false' + #10 +
    'colorcolumn = 80' + #10 +
    'eol_marks = true' + #10 +
    'wrap = false' + #10 +
    'scrolloff = 3' + #10 +
    'highlight_max_lines = 500' + #10 +
    '[tui.editor.color]' + #10 +
    'gutter = "#A1B2C3"' + #10 +
    'gutter_current = "abcdef"' + #10 +
    'cursorline = "112233"' + #10 +
    'colorcolumn = ""' + #10 +
    'eol = "#fff"' + #10 +
    'sign = "#000000"' + #10,
    PermDefault);
  C := TConfig.Create(P);
  try
    Err := C.Validate(BuildCliConfigSchema);
    CheckEqual(0, Length(Err), 'editor keys all valid');
    CheckFalse(C.GetBool(kConfigKeyTuiEditorLineNumbers, True),
      'read tui.editor.line_numbers');
    CheckEqual(Int64(8), C.GetInt(kConfigKeyTuiEditorTabWidth),
      'read tui.editor.tab_width');
    CheckEqual(Int64(80), C.GetInt(kConfigKeyTuiEditorColorColumn),
      'read tui.editor.colorcolumn');
    CheckEqual('#A1B2C3', C.GetStr(kConfigKeyTuiEditorColorGutter),
      'read tui.editor.color.gutter');
  finally
    C.Free;
  end;

  P := PathJoinN([CfgBase(), 't25_editor_bad.toml']);
  WriteFileText(P,
    '[tui.editor]' + #10 +
    'gutter_pad = 99' + #10 +
    'tab_width = 0' + #10 +
    'scrolloff = -1' + #10 +
    'highlight_max_lines = 10001' + #10 +
    '[tui.editor.color]' + #10 +
    'gutter = "not-a-color"' + #10 +
    'sign = "#12"' + #10,
    PermDefault);
  C := TConfig.Create(P);
  try
    Err := C.Validate(BuildCliConfigSchema);
    CheckEqual(6, Length(Err), 'six invalid editor values reported');
    Seen := 0;
    for I := 0 to High(Err) do
    begin
      if Pos(kConfigKeyTuiEditorGutterPad, Err[I]) > 0 then Inc(Seen);
      if Pos(kConfigKeyTuiEditorTabWidth, Err[I]) > 0 then Inc(Seen);
      if Pos(kConfigKeyTuiEditorScrollOff, Err[I]) > 0 then Inc(Seen);
      if Pos(kConfigKeyTuiEditorHighlightMaxLines, Err[I]) > 0 then Inc(Seen);
      if Pos(kConfigKeyTuiEditorColorGutter, Err[I]) > 0 then Inc(Seen);
      if Pos(kConfigKeyTuiEditorColorSign, Err[I]) > 0 then Inc(Seen);
    end;
    CheckEqual(6, Seen, 'each invalid editor key named once');
  finally
    C.Free;
  end;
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
  T.Test('K5 atomic removed (C18)', @TestK5AtomicRemoved);
  T.Test('K5 rollback', @TestK5Rollback);
  T.Test('K5 deep merge', @TestK5DeepMerge);
  T.Test('empty toml (C2)', @TestEmptyToml);
  T.Test('header only toml (C2)', @TestHeaderOnlyToml);
  T.Test('long key (C2)', @TestLongKey);
  T.Test('unicode value (C2)', @TestUnicodeValue);
  T.Test('get double read (C2)', @TestGetDoubleRead);
  T.Test('repeat watch idempotent (C2/C10)', @TestRepeatWatch);
  T.Test('callback throw keeps new (C2/C9)', @TestCallbackThrowsKeepsNew);
  T.Test('get float ok+bad (C2)', @TestGetFloatOkAndBad);
  T.Test('float bounds (C2/C12)', @TestFloatBounds);
  T.Test('strarray empty vs missing (C2)', @TestStrArrayEmptyVsMissing);
  T.Test('R923 strarray type mismatch', @TestStrArrayTypeMismatch);
  T.Test('pattern ok+bad (C2)', @TestPatternOkAndBad);
  T.Test('strict case-insensitive (C2/C7)', @TestStrictCaseInsensitive);
  T.Test('error carries actual (C2/C8)', @TestErrorCarriesActual);
  T.Test('error redacts secret (C2/C8)', @TestErrorRedactsSecret);
  T.Test('origins empty env (C2/C11)', @TestOriginsEmptyEnv);
  T.Test('env allowlist (C2/C16)', @TestEnvAllowlist);
  T.Test('apply version hit (C2/C17)', @TestApplyVersionHit);
  T.Test('apply version bad stripped (C2/C17)', @TestApplyVersionBadStripped);
  T.Test('warn skip kept (C2/C18)', @TestWarnSkipKept);
  T.Test('unwatch stops callback (C2/C10)', @TestUnwatchStopsCallback);
  T.Test('watch nil is unwatch (C2/C10)', @TestWatchNilIsUnwatch);
  T.Test('check reload fast stable (C2/C5)', @TestCheckReloadFastWhenStable);
  T.Test('mutual exclusion (C2/C19)', @TestMutualEx);
  T.Test('watch jitter converges (D2)', @TestWatchJitterConverges);
  T.Test('env allowlist policy (D3)', @TestEnvAllowlistPolicy);
  T.Test('project layer denied (D4)', @TestProjectLayerDenied);
  T.Test('RB3 provider config keys', @TestProviderConfigKeys);
  T.Test('hub prefix allowed (L6)', @TestHubPrefixAllowed);
  T.Test('hub exec resolve (L6)', @TestHubExecResolve);
  T.Test('hub transport effective single source (U-T3)', @TestHubTransportEffectiveSingleSource);
  T.Test('without env view (D4)', @TestWithoutEnvView);
  T.Test('layer keys index (D4)', @TestLayerKeysIndex);
  T.Test('flat merge alias + version strip (D5)', @TestFlatMergeAliasVerStrip);
  T.Test('bad toml error redacted (D8)', @TestBadTomlErrorRedacted);
  T.Test('R196 corrupt config backup', @TestR196CorruptConfigBackup);
  T.Test('R197 last-good config copy', @TestR197KeepLastGoodConfig);
  T.Test('F05 compaction config/threshold', @TestF05CompactionConfig);
  T.Test('R185 safe endpoint redaction', @TestR185CliSafeEndpoint);
  T.Test('T-25 key table single source', @TestT25KeyTable);
  T.Test('T-25 key defaults', @TestT25Defaults);
  T.Test('T-25 key validation', @TestT25Validate);
  T.Test('T-25 editor keys validation (E4)', @TestT25EditorKeysValidate);
  T.Test('T-25 docs key table', @TestT25DocsTable);

  if not T.Run then
    Halt(1);
end.
