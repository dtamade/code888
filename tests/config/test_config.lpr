program test_config;

{$I nextpas.core.settings.inc}

uses
  nextpas.core.base,
  nextpas.core.fs,
  nextpas.core.path,
  nextpas.core.test,
  nextpas.core.time,
  code888.config;

var
  T: TTestSuite;
  GReloadCount: Integer;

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
  P := PathJoinN(['/tmp/code888-cfg', 'cfg1.toml']);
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
  P := '/tmp/code888-cfg-no-such-dir/does-not-exist.toml';
  Raised := False;
  try
    C := TConfig.Create(P);
    C.Free;
  except
    on E: EConfigError do
      Raised := True;
  end;
  CheckTrue(Raised, 'missing file raises EConfigError');

  P := PathJoinN(['/tmp/code888-cfg', 'bad.toml']);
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
  P := PathJoinN(['/tmp/code888-cfg', 'watch.toml']);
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
  P := PathJoinN(['/tmp/code888-cfg', 'watch2.toml']);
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
  Base := PathJoinN(['/tmp/code888-cfg', 'lay_base.toml']);
  Over := PathJoinN(['/tmp/code888-cfg', 'lay_over.toml']);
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
  L1 := PathJoinN(['/tmp/code888-cfg', 'lay1.toml']);
  L2 := PathJoinN(['/tmp/code888-cfg', 'lay2.toml']);
  L3 := PathJoinN(['/tmp/code888-cfg', 'lay3.toml']);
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
  P := PathJoinN(['/tmp/code888-cfg', 'lay_ok.toml']);
  WriteFileText(P, 'a = 1' + #10, PermDefault);
  Raised := False;
  try
    C := TConfig.Create([P, '/tmp/code888-cfg/no-such-layer.toml']);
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
  Base := PathJoinN(['/tmp/code888-cfg', 'layw_base.toml']);
  Over := PathJoinN(['/tmp/code888-cfg', 'layw_over.toml']);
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


{ M9 S3: 自动发现——存在/缺失/顺序/坏文件仍列出 }
procedure TestDiscoverLayers;
var
  A, B: string;
  Found: TStringArray;
begin
  A := PathJoinN(['/tmp/code888-cfg', 'disc_a.toml']);
  B := PathJoinN(['/tmp/code888-cfg', 'disc_b.toml']);
  MkdirAll(PathDir(A), PermDirDefault);
  WriteFileText(A, 'a = 1' + #10, PermDefault);
  WriteFileText(B, 'b = 2' + #10, PermDefault);

  Found := DiscoverConfigLayers([A, '/tmp/code888-cfg/no-such.toml', B]);
  CheckEqual(2, Length(Found), 'missing skipped');
  CheckEqual(A, Found[0], 'order preserved');
  CheckEqual(B, Found[1], 'later candidate kept');

  Found := DiscoverConfigLayers(['/tmp/code888-cfg/none-1.toml', '/tmp/code888-cfg/none-2.toml']);
  CheckEqual(0, Length(Found), 'none found');

  { 坏文件仍列出（加载时失败，不在发现层拒绝） }
  WriteFileText(PathJoinN(['/tmp/code888-cfg', 'disc_bad.toml']), 'k = [unclosed' + #10, PermDefault);
  Found := DiscoverConfigLayers([PathJoinN(['/tmp/code888-cfg', 'disc_bad.toml'])]);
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
  P := PathJoinN(['/tmp/code888-cfg', 'schema_ok.toml']);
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
  P := PathJoinN(['/tmp/code888-cfg', 'schema_type.toml']);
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
  P := PathJoinN(['/tmp/code888-cfg', 'schema_range.toml']);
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
  P := PathJoinN(['/tmp/code888-cfg', 'schema_enum.toml']);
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
  P := PathJoinN(['/tmp/code888-cfg', 'schema_req.toml']);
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
  P := PathJoinN(['/tmp/code888-cfg', 'schema_missing.toml']);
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
  P := PathJoinN(['/tmp/code888-cfg', 'schema_strict.toml']);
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
  P := PathJoinN(['/tmp/code888-cfg', 'schema_default.toml']);
  WriteFileText(P, 'compaction.max_tokens = 10' + #10, PermDefault);
  C := TConfig.Create(P);
  try
    { §4 不变量 3：缺失 key Getter 仍返缺省，校验不改变 Getter 行为 }
    CheckEqual(Int64(7), C.GetInt('agent.max_rounds', 7), 'missing key returns default');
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
  T.Test('config discover layers (M9 S3)', @TestDiscoverLayers);
  T.Test('schema validate ok (M9 S4)', @TestSchemaOk);
  T.Test('schema type mismatch (M9 S4)', @TestSchemaTypeMismatch);
  T.Test('schema out of range (M9 S4)', @TestSchemaOutOfRange);
  T.Test('schema enum (M9 S4)', @TestSchemaEnum);
  T.Test('schema required missing (M9 S4)', @TestSchemaRequiredMissing);
  T.Test('schema missing optional ok (M9 S4)', @TestSchemaMissingOptionalOk);
  T.Test('schema strict unknown (M9 S4)', @TestSchemaStrictUnknown);
  T.Test('schema missing default preserved (M9 S4)', @TestSchemaMissingDefaultPreserved);

  if not T.Run then
    Halt(1);
end.
