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

begin
  T := TTestSuite.Create('code888.config');
  T.Test('config load + getters (M9 S1)', @TestLoadAndGetters);
  T.Test('config load errors (M9 S1)', @TestLoadErrors);
  T.Test('config watch hot reload (M9 S1)', @TestWatchHotReload);
  T.Test('config watch bad reload keeps old (M9 S1)', @TestWatchBadReloadKeepsOld);

  if not T.Run then
    Halt(1);
end.
