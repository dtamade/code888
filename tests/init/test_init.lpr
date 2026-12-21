program test_init;

{$I nextpas.core.settings.inc}

uses
  nextpas.core.base,
  nextpas.core.fs,
  nextpas.core.os.env,
  nextpas.core.path,
  nextpas.core.test,
  code888.cli.initops,
  code888.cli.opencode;

var
  T: TTestSuite;

procedure TestExistingGuard;
var
  P: TInitProbe;
begin
  P := Default(TInitProbe);
  P.HasConfig := True;
  P.IsTTY := True;
  CheckEqual(Ord(idExisting), Ord(DecideInit(P)), 'existing no force');
  P.Force := True;
  CheckEqual(Ord(idCreateFake), Ord(DecideInit(P)), 'existing force creates');
end;

procedure TestNoTTY;
var
  P: TInitProbe;
begin
  P := Default(TInitProbe);
  P.NonInteractive := False;
  P.IsTTY := False;
  CheckEqual(Ord(idNoTTY), Ord(DecideInit(P)), 'interactive needs tty');
  P.NonInteractive := True;
  CheckEqual(Ord(idCreateFake), Ord(DecideInit(P)), 'noninteractive no tty');
end;

procedure TestProviderMatrix;
var
  P: TInitProbe;
begin
  P := Default(TInitProbe);
  P.IsTTY := True;
  P.Provider := 'openai';
  P.Online := True;
  CheckEqual(Ord(idCreateReal), Ord(DecideInit(P)), 'real provider');
  P.Provider := 'bogus';
  CheckEqual(Ord(idBadProvider), Ord(DecideInit(P)), 'unknown provider');
  P.Provider := 'fake';
  P.Offline := True;
  CheckEqual(Ord(idCreateFake), Ord(DecideInit(P)), 'fake offline allowed');
end;

procedure TestOfflineReal;
var
  P: TInitProbe;
begin
  P := Default(TInitProbe);
  P.IsTTY := True;
  P.Provider := 'gemini';
  P.Offline := True;
  CheckEqual(Ord(idOffline), Ord(DecideInit(P)), 'offline real rejected');
  P.NonInteractive := True;
  CheckEqual(Ord(idCreateReal), Ord(DecideInit(P)), 'noninteractive real bypasses probe');
end;

procedure TestProfileMatrix;
var
  P: TInitProbe;
begin
  Check(InitProfileValid('workspace'), 'workspace valid');
  Check(InitProfileValid(' full-access '), 'trimmed full-access valid');
  Check(InitProfileValid('read-only'), 'read-only valid');
  Check(not InitProfileValid('bogus'), 'bogus invalid');
  P := Default(TInitProbe);
  P.IsTTY := True;
  P.Profile := 'bogus';
  CheckEqual(Ord(idBadProfile), Ord(DecideInit(P)), 'bad profile decision');
end;

procedure TestProviderAliases;
var
  P: TInitProbe;
begin
  P := Default(TInitProbe);
  P.IsTTY := True;
  P.Provider := 'claude';
  CheckEqual(Ord(idCreateReal), Ord(DecideInit(P)), 'claude alias real');
  P.Provider := 'replay';
  CheckEqual(Ord(idCreateFake), Ord(DecideInit(P)), 'replay builtin');
end;

{ R185：发现/导入共用解析单源 —— 形状、引用 key、缺 baseURL。 }
procedure TestR185OpencodeDiscovery;
var
  Root, CfgDir, P, OldXdg, OldKey, Err: string;
  Ep: TOpencodeEndpoint;
begin
  CheckEqual('literal-key', ResolveOpencodeKey('literal-key'), 'literal key');
  CheckEqual('', ResolveOpencodeKey('$SOME_VAR'), '$VAR not stored');
  CheckEqual('', ResolveOpencodeKey('{file:/tmp/x}'), 'file ref skipped');
  SetEnv('CODE888_R185_OC_KEY', 'from-env');
  CheckEqual('from-env', ResolveOpencodeKey('{env:CODE888_R185_OC_KEY}'),
    'env ref resolved');
  UnsetEnv('CODE888_R185_OC_KEY');

  Root := PathJoinN([GetTempDir, 'code888-r185-opencode-discovery']);
  RemoveAll(Root);
  CfgDir := PathJoinN([Root, 'cfg']);
  MkdirAll(PathJoinN([CfgDir, 'opencode']), PermDirDefault);
  P := PathJoinN([CfgDir, 'opencode', 'opencode.json']);
  OldXdg := GetEnv('XDG_CONFIG_HOME');
  OldKey := GetEnv('CODE888_R185_OC_KEY');
  SetEnv('XDG_CONFIG_HOME', CfgDir);
  try
    WriteFileText(P,
      '{"model":"magpie/raccoon/sn-deepseek-v4-1-flash-1017",' +
      '"provider":{"magpie":{"options":' +
      '{"baseURL":"http://127.0.0.1:3425/v1",' +
      '"apiKey":"{env:CODE888_R185_OC_KEY}"}}}}');
    SetEnv('CODE888_R185_OC_KEY', 'env-imported-key');
    CheckTrue(DiscoverOpencodeEndpoint(Ep, Err), 'discover ok: ' + Err);
    CheckEqual('magpie', Ep.Provider, 'provider');
    CheckEqual('raccoon/sn-deepseek-v4-1-flash-1017', Ep.ModelId, 'model id');
    CheckEqual('http://127.0.0.1:3425/v1', Ep.BaseURL, 'base url');
    CheckEqual('env-imported-key', Ep.ApiKey, 'env key resolved');

    WriteFileText(P, '{"model":"x/y","provider":{"x":{"options":{}}}}');
    CheckFalse(DiscoverOpencodeEndpoint(Ep, Err), 'no baseURL rejected');
    CheckTrue(Pos('baseURL', Err) > 0, 'named baseURL error: ' + Err);
  finally
    if OldXdg = '' then
      UnsetEnv('XDG_CONFIG_HOME')
    else
      SetEnv('XDG_CONFIG_HOME', OldXdg);
    if OldKey = '' then
      UnsetEnv('CODE888_R185_OC_KEY')
    else
      SetEnv('CODE888_R185_OC_KEY', OldKey);
    RemoveAll(Root);
  end;
end;

{ R187：opencode mcp 映射——local 导入，remote/disabled/invalid 计数跳过。 }
procedure TestR187OpencodeMcp;
var
  Root, CfgDir, P, OldXdg, Err, J: string;
  Servers: TOpencodeMcpArray;
  Stats: TOpencodeMcpStats;
begin
  Root := PathJoinN([GetTempDir, 'code888-r187-opencode-mcp']);
  RemoveAll(Root);
  CfgDir := PathJoinN([Root, 'cfg']);
  MkdirAll(PathJoinN([CfgDir, 'opencode']), PermDirDefault);
  P := PathJoinN([CfgDir, 'opencode', 'opencode.json']);
  OldXdg := GetEnv('XDG_CONFIG_HOME');
  SetEnv('XDG_CONFIG_HOME', CfgDir);
  try
    WriteFileText(P,
      '{"model":"magpie/raccoon/sn-deepseek-v4-1-flash-1017",' +
      '"provider":{"magpie":{"options":' +
      '{"baseURL":"http://127.0.0.1:3425/v1"}}},' +
      '"mcp":{' +
      '"local_ok":{"type":"local","command":["/bin/sh","-c","exit 0"],' +
      '"environment":{"FOO":"bar"},"enabled":true},' +
      '"remote_skip":{"type":"remote","url":"https://x.invalid/mcp"},' +
      '"disabled_skip":{"type":"local","command":["/bin/true"],' +
      '"enabled":false},' +
      '"bad__name":{"type":"local","command":["/bin/true"]}}}');
    CheckTrue(DiscoverOpencodeMcp(Servers, Stats, Err),
      'mcp discover ok: ' + Err);
    { 结构发现不校验 name；bad__name 在 init 导入时由 McpParseServers 拒。 }
    CheckEqual(Int64(2), Int64(Length(Servers)), 'two local candidates');
    CheckEqual(Int64(2), Int64(Stats.Local), 'local count');
    CheckEqual(Int64(1), Int64(Stats.Remote), 'remote count');
    CheckEqual(Int64(1), Int64(Stats.Disabled), 'disabled count');
    CheckEqual(Int64(0), Int64(Stats.Invalid), 'structure invalid count');
    CheckEqual('local_ok', Servers[0].Name, 'name');
    CheckEqual('/bin/sh', Servers[0].Command, 'command');
    CheckEqual(Int64(2), Int64(Length(Servers[0].Args)), 'args');
    CheckEqual('-c', Servers[0].Args[0], 'arg 0');
    CheckEqual('exit 0', Servers[0].Args[1], 'arg 1');
    CheckEqual(Int64(1), Int64(Length(Servers[0].Env)), 'env count');
    CheckEqual('FOO=bar', Servers[0].Env[0], 'env pair');
    J := OpencodeMcpServerJson(Servers[0]);
    CheckTrue(Pos('"transport":"stdio"', J) > 0, 'stdio transport');
    CheckTrue(Pos('"FOO":"bar"', J) > 0, 'env object');
  finally
    if OldXdg = '' then
      UnsetEnv('XDG_CONFIG_HOME')
    else
      SetEnv('XDG_CONFIG_HOME', OldXdg);
    RemoveAll(Root);
  end;
end;

begin
  T := TTestSuite.Create('code888.cli.init');
  T.Test('existing config guard', @TestExistingGuard);
  T.Test('TTY requirement', @TestNoTTY);
  T.Test('provider matrix', @TestProviderMatrix);
  T.Test('offline real provider', @TestOfflineReal);
  T.Test('profile matrix', @TestProfileMatrix);
  T.Test('provider aliases', @TestProviderAliases);
  T.Test('R185 opencode discovery single source', @TestR185OpencodeDiscovery);
  T.Test('R187 opencode mcp mapping', @TestR187OpencodeMcp);
  if not T.Run then
    Halt(1);
end.
