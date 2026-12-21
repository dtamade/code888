program test_phase1;
{**
 * Phase 1 必绿子集 + protocol 主路径 + session 落盘烟测。
 *}

{$I nextpas.core.settings.inc}

uses
  nextpas.core.thread.init,
  nextpas.core.thread,
  nextpas.core.sync,
  nextpas.core.base,
  nextpas.core.fs,
  nextpas.core.path,
  nextpas.core.platform.env,
  nextpas.core.test,
  nextpas.core.text.conv,
  nextpas.core.time,
  nextpas.core.time.cpu,
  nextpas.core.async.cancellation,
  nextpas.core.json,
  nextpas.core.json.builder,
  nextpas.core.json.value,
  nextpas.core.git,
  nextpas.core.git.intf,
  nextpas.core.tui.event,
  nextpas.core.process,
  nextpas.core.process.base,
  nextpas.core.system.sysutils,
  code888.server.rpc,
  code888.server.agent,
  code888.server.relay,
  code888.protocol,
  code888.protocol.filechanges,
  code888.session,
  code888.secrets,
  code888.provider,
  code888.provider.fake,
  code888.runtime,
  code888.runtime.cluster,
  code888.runtime.env,
  code888.runtime.retry,
  code888.runtime.subagent,
  code888.runtime.queue,
  code888.hooks,
  code888.tools,
  code888.tools.base,
  code888.tools.exec,
  code888.tools.patch,
  code888.tools.fs,
  code888.config,
  code888.provider.assemble,
  code888.workspace.permission,
  code888.workspace.core,
  code888.workspace.git,
  code888.workspace.worktree,
  code888.workspace.worktree.store,
  code888.workspace.restore,
  code888.cli,
  code888.cli.parse,
  code888.cli.sessionops,
  code888.cli.serverops,
  code888.cli.analyze,
  code888.cli.support,
  code888.tui.launch,
  code888.tui.launch.policy,
  code888.tui.motion,
  code888.tui.session.view.anim,
  nextpas.core.tui.color,
  code888.tui.theme,
  code888.tui.keybinds,
  code888.tui.port,
  code888.tui.app.status,
  code888.version,
  code888.hooks.executor,
  code888.runtime.turn,
  code888.runtime.ops;

var
  T: TTestSuite;

procedure TestProtocolTypes;
var
  P: TPart;
  M: TMessage;
  E: TEvent;
begin
  P := MakeTextPart('hi');
  CheckEqual(Ord(pkText), Ord(P.Kind), 'Part kind text');
  CheckEqual('text', PartKindName(pkText), 'PartKindName text');
  M := MakeTextMessage('m1', mrUser, 'hello');
  CheckEqual(Ord(mrUser), Ord(M.Role), 'Message role');
  CheckEqual(Int64(1), Int64(Length(M.Parts)), 'Message parts len');
  CheckEqual('hello', M.Parts[0].Text, 'Message text');
  E := MakeEvent('e1', 't', 'runtime', 'message_appended', '{}');
  CheckEqual('e1', E.Id, 'Event id');
  CheckEqual('runtime', E.Source, 'Event source');
  CheckEqual('message_appended', E.Kind, 'Event kind');
  CheckEqual('{}', string(E.Payload), 'Event payload');
end;

procedure TestCoreFacadeLinked;
begin
  Check(NEXTPAS_CORE_VERSION <> '', 'nextpas.core.base linked');
  CheckEqual('0.3.0', CODE888_VERSION, 'code888 version const');
end;

procedure TestFakeProviderDeltas;
var
  Fake: TFakeProvider;
  Prov: TLLMProvider;
  Comp: ILLMCompletion;
  Models: specialize TArray<TLLMModel>;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Deltas: specialize TArray<TStreamDelta>;
  Asst: TMessage;
  Err: string;
begin
  ClearProviderRegistry;
  Fake := TFakeProvider.Create('fake-reply');
  Prov := Fake;
  Prov.SetAPIKey('mem-only');
  Prov.SetBaseURL('http://example.invalid');
  CheckEqual('mem-only', Fake.APIKey, 'SetAPIKey memory only');
  Models := Prov.GetModels;
  CheckEqual(Int64(1), Int64(Length(Models)), 'GetModels fixed list');
  CheckEqual('fake-model', Models[0].Id, 'model id');
  SetLength(Msgs, 1);
  Msgs[0] := MakeTextMessage('u', mrUser, 'ping');
  SetLength(Tools, 0);
  Comp := Prov.ChatCompletion(Msgs, Tools);
  Deltas := DrainCompletion(Comp);
  CheckTrue(Length(Deltas) >= 2, 'at least text + message_end');
  CheckEqual(Ord(sdkTextDelta), Ord(Deltas[0].Kind), 'first text_delta');
  CheckEqual('fake-reply', Deltas[0].Text, 'reply text in delta');
  CheckEqual(Ord(sdkMessageEnd), Ord(Deltas[High(Deltas)].Kind), 'ends message_end');
  CheckTrue(FoldStreamDeltas(Deltas, 'a1', Asst, Err), 'fold fake deltas: ' + Err);
  CheckEqual('fake-reply', Asst.Parts[0].Text, 'folded text');
  RegisterProvider('fake', Prov);
  CheckTrue(ProviderRegistered('fake'), 'Register fake');
  Check(ResolveProvider('fake') <> nil, 'Resolve fake');
end;

procedure TestRuntimeEmptyTurn;
var
  Sess: TSession;
  Rt: TRuntime;
  Snap: TSessionSnapshot;
  Last: TMessage;
  FoundAsst: Boolean;
  Ei: Integer;
begin
  ClearProviderRegistry;
  EnsureFakeRegistered('hello-from-fake');
  Sess := TSession.Create('sess-p1');
  Rt := TRuntime.Create;
  try
    Rt.BindSession(Sess, False);
    Rt.SetProvider(ResolveProvider('fake'));
    CheckEqual('Idle', Rt.GetState.State, 'start Idle');
    Rt.RunTurnText('user says hi');
    CheckEqual('Idle', Rt.GetState.State, 'end Idle after turn');
    Snap := Rt.GetState;
    CheckEqual(Int64(2), Int64(Snap.MessageCount), 'user+assistant messages');
    Last := Sess.GetMessage(1);
    CheckEqual(Ord(mrAssistant), Ord(Last.Role), 'assistant role');
    CheckEqual(Ord(pkText), Ord(Last.Parts[0].Kind), 'assistant text part');
    CheckEqual('hello-from-fake', Last.Parts[0].Text, 'assistant text from fold');
    Check(Sess.EventCount >= 2, 'events appended');
    { scan events for assistant message_appended carrying folded text }
    begin
      FoundAsst := False;
      for Ei := 0 to Sess.EventCount - 1 do
        if (Sess.GetEvent(Ei).Kind = EK_MESSAGE_APPENDED) and
           (Pos('hello-from-fake', string(Sess.GetEvent(Ei).Payload)) > 0) then
          FoundAsst := True;
      CheckTrue(FoundAsst, 'assistant message_appended payload via Fold');
    end;
    Rt.Cancel;
    CheckEqual('Cancelled', Rt.GetState.State, 'Cancel -> Cancelled');
    CheckEqual('sess-p1', Sess.Id, 'Cancel does not drop session id');
  finally
    Rt.Free;
    Sess.Free;
  end;
end;

procedure TestRuntimeRequiresBind;
var
  Rt: TRuntime;
  Raised: Boolean;
begin
  Rt := TRuntime.Create;
  Raised := False;
  try
    try
      Rt.RunTurnText('no bind');
    except
      on E: ERuntimeError do
        Raised := True;
    end;
    CheckTrue(Raised, 'RunTurn without Bind raises ERuntimeError');
  finally
    Rt.Free;
  end;
end;

{ R830: turn 门禁文面单源——桩 provider（门禁腿恒在调用前抛出，桩体不被触达） }
type
  TR830StubProvider = class(TInterfacedObject, TLLMProvider)
  public
    procedure SetAPIKey(const Key: string);
    function APIKey: string;
    procedure SetKeyEnvName(const AName: string);
    function RefreshAPIKey: Boolean;
    procedure SetBaseURL(const URL: string);
    function ChatCompletion(const Messages: array of TMessage;
      const Tools: array of TToolSpec): ILLMCompletion;
    function GetModels: specialize TArray<TLLMModel>;
  end;

procedure TR830StubProvider.SetAPIKey(const Key: string);
begin
end;

function TR830StubProvider.APIKey: string;
begin
  Result := '';
end;

procedure TR830StubProvider.SetKeyEnvName(const AName: string);
begin
end;

function TR830StubProvider.RefreshAPIKey: Boolean;
begin
  Result := False;
end;

procedure TR830StubProvider.SetBaseURL(const URL: string);
begin
end;

function TR830StubProvider.ChatCompletion(const Messages: array of TMessage;
  const Tools: array of TToolSpec): ILLMCompletion;
begin
  Result := nil;
  raise ELLMError.CreateEx(lecOther, 'r830 stub provider must not be called');
end;

function TR830StubProvider.GetModels: specialize TArray<TLLMModel>;
begin
  Result := nil;
end;

{ R830 门禁文面单源：两常量全串钉住 + 同步面/机器面各跑
  provider 缺省与非法态两腿（四腿逐腿真路同词）。 }
procedure TestTurnGuardTextSingleSource;
var
  Sess: TSession;
  Rt: TRuntime;
  Raised: Boolean;
  LMsg: string;
  Prov: TR830StubProvider;

  procedure RunLegSync(const ATag, AExpect: string);
  begin
    Raised := False;
    LMsg := '';
    try
      Rt.RunTurnText('r830 ' + ATag);
    except
      on E: ERuntimeError do
      begin
        Raised := True;
        LMsg := E.Message;
      end;
    end;
    CheckTrue(Raised, 'sync leg raised: ' + ATag);
    CheckEqual(AExpect, LMsg, 'sync leg text: ' + ATag);
  end;

  procedure RunLegMachine(const ATag, AExpect: string);
  begin
    Raised := False;
    LMsg := '';
    try
      Rt.RunTurnMachine('r830 ' + ATag, nil, nil, nil, nil);
    except
      on E: ERuntimeError do
      begin
        Raised := True;
        LMsg := E.Message;
      end;
    end;
    CheckTrue(Raised, 'machine leg raised: ' + ATag);
    CheckEqual(AExpect, LMsg, 'machine leg text: ' + ATag);
  end;

begin
  CheckEqual('RunTurn requires SetProvider', RT_REQUIRES_PROVIDER_TEXT,
    'provider guard const full-string');
  CheckEqual('illegal turn from state ', RT_ILLEGAL_TURN_PREFIX,
    'illegal turn prefix const full-string');

  Sess := TSession.Create('r830-guard', '/ws/r830');
  Rt := TRuntime.Create;
  try
    Rt.BindSession(Sess, False);
    { 腿 1/2：provider 缺省——同步面与机器面同词 }
    RunLegSync('no-provider', RT_REQUIRES_PROVIDER_TEXT);
    RunLegMachine('no-provider', RT_REQUIRES_PROVIDER_TEXT);

    { 腿 3/4：provider 在位、状态 Inferring（非法态）——两面同词且带状态字 }
    Prov := TR830StubProvider.Create;
    Rt.SetProvider(Prov);
    TRuntimeTestHook.SetStateOrd(Rt, Ord(asInferring));
    CheckEqual('Inferring', Rt.GetState.State, 'injected state');
    RunLegSync('illegal-state', RT_ILLEGAL_TURN_PREFIX + 'Inferring');
    RunLegMachine('illegal-state', RT_ILLEGAL_TURN_PREFIX + Rt.GetState.State);
  finally
    Rt.Free;
    Sess.Free;
  end;
end;

procedure TestSessionPersistEvents;
var
  Home, WKey: string;
  Sess, Sess2: TSession;
  Ev: TEvent;
  N: Integer;
  Path: string;
begin
  Home := TempDir('', 'code888-test-home-');
  WKey := EncodeWorkspaceKey(PathJoin2(GetTempDir, 'code888-ws-demo'));
  Sess := TSession.Create('s-persist', PathJoin2(GetTempDir, 'code888-ws-demo'));
  try
    Sess.EnablePersist(Home, WKey);
    Path := Sess.PersistDir;
    CheckTrue(Pos('sessions', Path) > 0, 'persist under sessions');
    Ev := MakeEvent('e1', '2026-07-31T01:00:00Z', 'test', EK_SESSION_STATE, '{"state":"Idle"}');
    Sess.AppendEvent(Ev);
    Ev := MakeMessageAppendedEvent('e2', '2026-07-31T01:00:01Z', 'test',
      MakeTextMessage('m1', mrUser, 'persist-me'));
    Sess.AppendEvent(Ev);
    Sess.SaveMeta;
    CheckTrue(Exists(PathJoin2(Path, 'events.jsonl')), 'events.jsonl exists');
    CheckTrue(Exists(PathJoin2(Path, 'meta.json')), 'meta.json exists');
  finally
    Sess.Free;
  end;

  { 新 session 同目录 Load }
  Sess2 := TSession.Create('s-persist', PathJoin2(GetTempDir, 'code888-ws-demo'));
  try
    Sess2.EnablePersist(Home, WKey);
    { 清空内存轨后从盘加载 }
    N := Sess2.LoadEventsFromDisk;
    { EnablePersist 后 Append 会再写；Load 在空 FEvents 上应读到 2 行
      但 Enable 不清空。新建对象 EventCount=0 再 Load。 }
    CheckTrue(N >= 2, 'loaded events count');
    CheckTrue(Sess2.EventCount >= 2, 'memory events');
    CheckEqual(EK_SESSION_STATE, Sess2.GetEvent(0).Kind, 'first kind');
  finally
    Sess2.Free;
    try
      RemoveAll(Home);
    except
    end;
  end;
end;


{ 测试暂存根：TMPDIR 优先（共享 /tmp 满时门测仍可跑；缺省回 GetTempDir）。
  CfgBase 锚定配置夹具目录；TmpRoot 锚定各用例隔离目录。 }
{ T-5：临时路径登记（同 T-1..T-4 单源纪律）。本套件此前每次都新建
  /tmp/code888-<tag>-<tick> 却从不删除——实测单跑残留 6 条。只清本进程
  登记过的路径，绝不按通配删 /tmp/code888-*；CfgBase 是共享夹具目录
  （配置样本），单独登记一次、整目录回收。 }
var
  GTestTempPaths: array of string;
  GTestTempSeq: Integer;

function TrackTempPath(const APath: string): string;
begin
  SetLength(GTestTempPaths, Length(GTestTempPaths) + 1);
  GTestTempPaths[High(GTestTempPaths)] := APath;
  Result := APath;
end;

procedure CleanupTempPaths;
var
  I: Integer;
begin
  for I := 0 to High(GTestTempPaths) do
  begin
    try
      RemoveAll(GTestTempPaths[I]);
    except
    end;
  end;
  SetLength(GTestTempPaths, 0);
end;

{ 配置夹具目录：固定名（47 处引用同一目录），登记一次即可整目录回收。
  注意登记本身是幂等的：同一路径被登记多次也只会多删几次（无害）。 }
function CfgBase: string;
begin
  Result := TrackTempPath(PathJoinN([GetTempDir, 'code888-cfg']));
end;

{ tick 只有毫秒精度：同毫秒两次调用会撞名（连续用例的既有多处「再拼 tick」
  写法尤其容易），补进程内序号保证唯一。 }
function TmpRoot(const AName: string): string;
begin
  Inc(GTestTempSeq);
  Result := TrackTempPath(PathJoin2(GetTempDir,
    'code888-' + AName + '-' + IntToStr(GetTickCount64) + '-' +
    IntToStr(GTestTempSeq)));
end;

procedure TestCliExits;
begin
  CheckEqual(Int64(0), Int64(RunCli(['version'])), 'version -> 0');
  CheckEqual(Int64(0), Int64(RunCli(['--help'])), 'help -> 0');
  CheckEqual(Int64(0), Int64(RunCli([])), 'no args help -> 0');
  CheckEqual(Int64(1), Int64(RunCli(['no-such-cmd'])), 'unknown -> 1');
  { B169 red: fixed-arity version takes no positionals; trailing junk
    silently ignored is the bug }
  CheckEqual(Int64(1), Int64(RunCli(['version', 'junk'])), 'version junk -> 1');
  CheckEqual(Int64(0), Int64(RunCli(['analyze', 'foo'])), 'analyze -> 0');
  CheckEqual(Int64(1), Int64(RunCli(['server', 'lsp'])), 'server lsp requires a transport flag -> 1');
  { M12 后置刀: schema 静态生成不读 stdin——退出码必须 0（刀 14 修复：
    case 尾部 Result := 1 兜底曾覆盖 schema/daemon 的 Result := 0） }
  CheckEqual(Int64(0), Int64(RunCli(['server', 'schema'])), 'server schema -> 0');
  CheckEqual(Int64(0), Int64(RunCli(['server', 'schema', '--out',
    TrackTempPath(PathJoin2(GetTempDir,
      'code888-schema-test.json'))])), 'server schema --out -> 0');
  CheckEqual(Int64(1), Int64(RunCli(['server', 'schema', '--bad'])), 'server schema unknown option -> 1');
  { B163 red: duplicate / explicit-empty --out must be strict usage errors
    (B161/B162 precedent); last-wins / empty-as-stdout silently is the bug }
  CheckEqual(Int64(1), Int64(RunCli(['server', 'schema', '--out',
    PathJoin2(GetTempDir, 'code888-schema-dup1.json'), '--out',
    PathJoin2(GetTempDir, 'code888-schema-dup2.json')])), 'server schema dup --out -> 1');
  CheckEqual(Int64(1), Int64(RunCli(['server', 'schema', '--out', ''])),
    'server schema empty --out -> 1');
  { B165 red: unwritable --out must fail closed with a clean error exit,
    not an unhandled core exception + backtrace (rc=217) }
  CheckEqual(Int64(2), Int64(RunCli(['server', 'schema', '--out',
    '/nonexistent-dir-xyz/b165-schema.json'])), 'server schema bad --out -> 2');
end;

{ M11: --config 旗标：加载校验 + 退出码 3 }
procedure TestCliConfigFlag;var
  Good, Bad: string;
begin
  Good := PathJoinN([CfgBase(), 'cli_good.toml']);
  Bad := PathJoinN([CfgBase(), 'cli_bad.toml']);
  MkdirAll(PathDir(Good), PermDirDefault);
  WriteFileText(Good,
    '[agent]' + #10 +
    'max_rounds = 5' + #10, PermDefault);
  WriteFileText(Bad, 'key = [unclosed' + #10, PermDefault);

  CheckEqual(Int64(0), Int64(RunCli(['--config', Good, 'version'])), 'good config version -> 0');
  CheckEqual(Int64(0), Int64(RunCli(['--config', Bad, 'version'])),
    'bad config version self-rescues -> 0 (LR-31)');
  CheckEqual(Int64(0), Int64(RunCli(['version', '--config', Good])), 'flag after positional -> 0');
  CheckEqual(Int64(1), Int64(RunCli(['--config'])), 'missing value -> 1');
  CheckEqual(Int64(1), Int64(RunCli(['--config', Good, '--config', Good, 'version'])), 'duplicate -> 1');
  CheckEqual(Int64(1), Int64(RunCli(['--config', Good, '-r', 'no-such-sess'])), 'coexist resume -> 1');
end;

{ K3-3：fetch 配置键 schema——合法值 0，好值越界/负值 3 }
procedure TestCliFetchConfigKeys;
var
  Good, BadRange, BadNeg: string;
begin
  Good := PathJoinN([CfgBase(), 'cli_fetch_good.toml']);
  BadRange := PathJoinN([CfgBase(), 'cli_fetch_range.toml']);
  BadNeg := PathJoinN([CfgBase(), 'cli_fetch_neg.toml']);
  MkdirAll(PathDir(Good), PermDirDefault);
  WriteFileText(Good,
    '[tools]' + #10 +
    'fetch_timeout_ms = 5000' + #10 +
    'fetch_max_bytes = 1024' + #10, PermDefault);
  WriteFileText(BadRange,
    '[tools]' + #10 +
    'fetch_timeout_ms = 999999' + #10, PermDefault);
  WriteFileText(BadNeg,
    '[tools]' + #10 +
    'fetch_max_bytes = -5' + #10, PermDefault);
  CheckEqual(Int64(0), Int64(RunCli(['--config', Good, 'session', 'list'])), 'fetch good -> 0');
  CheckEqual(Int64(3), Int64(RunCli(['--config', BadRange, 'session', 'list'])), 'fetch range -> 3');
  CheckEqual(Int64(3), Int64(RunCli(['--config', BadNeg, 'session', 'list'])), 'fetch negative -> 3');
end;

{ M11: --format / --allow / --deny / doctor / completion（三仓对照修订后契约） }
procedure TestCliM11Format;
var
  FmtHome: string;
  FmtNameAnsi, FmtHomeAnsi: AnsiString;
begin
  { --format json / jsonl：退出 0；非法值 → 1 }
  CheckEqual(Int64(0), Int64(RunCli(['analyze', 'foo', '--format', 'json'])), 'analyze --format json -> 0');
  CheckEqual(Int64(0), Int64(RunCli(['analyze', 'foo', '--format', 'jsonl'])), 'analyze --format jsonl -> 0');
  CheckEqual(Int64(0), Int64(RunCli(['--format', 'plain', 'analyze', 'foo'])), 'analyze --format plain -> 0');
  CheckEqual(Int64(1), Int64(RunCli(['analyze', 'foo', '--format', 'yaml'])), 'bad format -> 1');
  CheckEqual(Int64(1), Int64(RunCli(['analyze', 'foo', '--format'])), 'missing format value -> 1');
  { B177 pin: 提取后 version 仍 → 1（实现前 B169 位置参数门 → 1；
    提取不得意外放行） }
  CheckEqual(Int64(1), Int64(RunCli(['version', '--output-last-message'])), 'version output-last-message -> 1');
  { B175 red: duplicate --format must be a strict usage error (last-wins
    silently drops the first; --profile/--config/--ref/--mode strict-dup
    family precedent, global --format is the last holdout) }
  CheckEqual(Int64(1), Int64(RunCli(['analyze', 'foo', '--format', 'json', '--format', 'jsonl'])), 'dup format -> 1');
  { B174 red: --format 在承诺域（analyze 全档/doctor·session-list plain|json/
    worktree 仅 plain，见 help --format 行）之外静默忽略（B154/B166 同族）。
    实现前以下全 0 红；阻塞命令（tui/lsp/daemon）门测内不可跑，以二进制
    复探覆盖（daemon 带被忽略旗标照常起服务是最锋利一腿） }
  CheckEqual(Int64(0), Int64(RunCli(['version', '--format', 'json'])), 'version format -> 0 (LR-01 json)');
  CheckEqual(Int64(1), Int64(RunCli(['version', '--format', 'jsonl'])), 'version jsonl -> 1');
  CheckEqual(Int64(1), Int64(RunCli(['completion', 'bash', '--format', 'json'])), 'completion format -> 1');
  CheckEqual(Int64(1), Int64(RunCli(['server', 'schema', '--format', 'json'])), 'schema format -> 1');
  { 会话旗标族同门（隔离 HOME 零残留；-s 新建会话路径） }
  FmtHome := PathJoinN([CfgBase(), 'fmt-' + IntToStr(GetTickCount64 mod 1000000)]);
  MkdirAll(FmtHome, PermDirDefault);
  FmtNameAnsi := 'CODE888_HOME';
  FmtHomeAnsi := AnsiString(FmtHome);
  platform_env_set(PAnsiChar(FmtNameAnsi), PAnsiChar(FmtHomeAnsi));
  try
    CheckEqual(Int64(1), Int64(RunCli(['-s', 'b174fmt', '--format', 'json'])), 'session-id format -> 1');
  finally
    platform_env_unset(PAnsiChar(FmtNameAnsi));
    try
      RemoveAll(FmtHome);
    except
    end;
  end;
end;

{ T-23 CLI 面：--model/--effort 解析、analyze JSON 回显、无效模型
  fail-fast（含可用清单）、会话 meta 继承、三级来源优先级（配置不粘滞）。
  走真实构建的 code888 二进制（test-phase1 目标保证已构建），捕获 stdout/
  stderr；与 in-process RunCli 腿互补（解析器 + 输出面）。 }
function T23CliBinary: string;
begin
  { Subprocess legs change the child cwd to a temp workspace, so the binary
    path must be absolute even when the test itself was invoked relatively. }
  Result := ExpandFileName(PathJoinN([PathDir(ParamStr(0)), 'code888']));
end;

function T23MetaById(const AList: TSessionMetaArray; const AId: string;
  out AMeta: TSessionMeta): Boolean;
var
  I: Integer;
begin
  for I := 0 to High(AList) do
    if AList[I].Id = AId then
    begin
      AMeta := AList[I];
      Exit(True);
    end;
  Result := False;
end;

procedure TestT23CliModelSelection;
var
  Home, Work, Bin, CfgPath: string;
  Outp: TProcessOutput;
  List: TSessionMetaArray;
  Meta: TSessionMeta;
  Sess: TSession;
  EnvName: AnsiString;
  OldHome: AnsiString;
begin
  Home := TmpRoot('t23-home');
  Work := TmpRoot('t23-work');
  MkdirAll(Home, PermDirDefault);
  MkdirAll(Work, PermDirDefault);
  Bin := T23CliBinary;
  CheckTrue(Exists(Bin), 'T23 code888 binary present: ' + Bin);
  EnvName := 'CODE888_HOME';
  OldHome := platform_env_get_str('CODE888_HOME');
  platform_env_set(PAnsiChar(EnvName), PAnsiChar(AnsiString(Home)));
  try
    { 1) CLI 显式 model/effort → analyze JSON 回显。 }
    Outp := RunIn(Bin, ['--provider', 'fake', '--model', 'fake-model',
      '--effort', 'high', 'analyze', 'hi', '--format', 'json'], Work);
    CheckEqual(Int64(0), Int64(Outp.ExitCode),
      'T23 model analyze exit: ' + Outp.StdErr);
    CheckTrue(Pos('"model":"fake-model"', Outp.StdOut) > 0,
      'T23 analyze echoes model: ' + Outp.StdOut);
    { 2) 族限定式：前缀消去后回显线上模型名。 }
    Outp := RunIn(Bin, ['--provider', 'fake', '--model', 'fake/fake-model',
      'analyze', 'hi', '--format', 'json'], Work);
    CheckEqual(Int64(0), Int64(Outp.ExitCode),
      'T23 qualified model exit: ' + Outp.StdErr);
    CheckTrue(Pos('"model":"fake-model"', Outp.StdOut) > 0,
      'T23 qualified echo strips family: ' + Outp.StdOut);
    { 3) 跨族裸名 fail-fast，错误文本带可用清单。 }
    Outp := RunIn(Bin, ['--provider', 'fake', '--model', 'gpt-4o',
      'analyze', 'hi'], Work);
    CheckEqual(Int64(1), Int64(Outp.ExitCode), 'T23 cross-family model -> 1');
    CheckTrue(Pos('choices:', Outp.StdErr) > 0,
      'T23 fail-fast lists choices: ' + Outp.StdErr);
    CheckTrue(Pos('fake-model', Outp.StdErr) > 0,
      'T23 choices names family default: ' + Outp.StdErr);
    { 4) 非法 effort / 重复 --model / 域外命令均 usage 错。 }
    Outp := RunIn(Bin, ['--effort', 'turbo', 'analyze', 'hi'], Work);
    CheckEqual(Int64(1), Int64(Outp.ExitCode), 'T23 invalid effort -> 1');
    CheckTrue(Pos('invalid effort', Outp.StdErr) > 0,
      'T23 invalid effort text: ' + Outp.StdErr);
    Outp := RunIn(Bin, ['--model', 'a', '--model', 'b', 'analyze', 'hi'], Work);
    CheckEqual(Int64(1), Int64(Outp.ExitCode), 'T23 duplicate model -> 1');
    Outp := RunIn(Bin, ['version', '--model', 'fake-model'], Work);
    CheckEqual(Int64(1), Int64(Outp.ExitCode), 'T23 model outside analyze/tui -> 1');
    { 5) -s 显式选择落 meta；-r 无旗标继承 model/effort。 }
    Outp := RunIn(Bin, ['--provider', 'fake', '-s', 't23sess',
      '--model', 'fake-model', '--effort', 'high', 'analyze', 'hi'], Work);
    CheckEqual(Int64(0), Int64(Outp.ExitCode),
      'T23 -s with model exit: ' + Outp.StdErr);
    List := ListSessions(Home, EncodeWorkspaceKey(Work));
    CheckTrue(T23MetaById(List, 't23sess', Meta), 'T23 session listed');
    CheckEqual('fake-model', Meta.ModelName, 'T23 meta model recorded');
    CheckEqual('high', Meta.Effort, 'T23 meta effort recorded');
    Outp := RunIn(Bin, ['--provider', 'fake', '-r', 't23sess',
      'analyze', 'hi', '--format', 'json'], Work);
    CheckEqual(Int64(0), Int64(Outp.ExitCode),
      'T23 -r inherit exit: ' + Outp.StdErr);
    CheckTrue(Pos('"model":"fake-model"', Outp.StdOut) > 0,
      'T23 -r inherits meta model: ' + Outp.StdOut);
    { 会话记录高于配置：配置改成另一模型，-r 仍回显 meta 值。 }
    CfgPath := PathJoinN([Home, 'config.toml']);
    WriteFileText(CfgPath, '[provider]' + #10 +
      'model = "config-model"' + #10 +
      'effort = "low"' + #10, PermDefault);
    Outp := RunIn(Bin, ['--provider', 'fake', '-r', 't23sess',
      'analyze', 'hi', '--format', 'json'], Work);
    CheckEqual(Int64(0), Int64(Outp.ExitCode),
      'T23 session-over-config exit: ' + Outp.StdErr);
    CheckTrue(Pos('"model":"fake-model"', Outp.StdOut) > 0,
      'T23 session beats config: ' + Outp.StdOut);
    { 6) 配置层不粘滞：无 CLI 选择时不回写 meta，改配置后续跑即生效。 }
    Outp := RunIn(Bin, ['--provider', 'fake', '-s', 't23cfg',
      'analyze', 'hi', '--format', 'json'], Work);
    CheckEqual(Int64(0), Int64(Outp.ExitCode),
      'T23 config-default run exit: ' + Outp.StdErr);
    CheckTrue(Pos('"model":"config-model"', Outp.StdOut) > 0,
      'T23 config model applies: ' + Outp.StdOut);
    List := ListSessions(Home, EncodeWorkspaceKey(Work));
    CheckTrue(T23MetaById(List, 't23cfg', Meta), 'T23 config session listed');
    CheckEqual('', Meta.ModelName, 'T23 config model not persisted');
    CheckEqual('', Meta.Effort, 'T23 config effort not persisted');
    WriteFileText(CfgPath, '[provider]' + #10 +
      'model = "config-model2"' + #10 +
      'effort = "high"' + #10, PermDefault);
    Outp := RunIn(Bin, ['--provider', 'fake', '-r', 't23cfg',
      'analyze', 'hi', '--format', 'json'], Work);
    CheckEqual(Int64(0), Int64(Outp.ExitCode),
      'T23 config change exit: ' + Outp.StdErr);
    CheckTrue(Pos('"model":"config-model2"', Outp.StdOut) > 0,
      'T23 config change takes effect on resume: ' + Outp.StdOut);
    Sess := LoadSession(Home, EncodeWorkspaceKey(Work), 't23cfg');
    try
      CheckEqual('', Sess.ModelName, 'T23 config change still no meta model');
      CheckEqual('', Sess.Effort, 'T23 config change still no meta effort');
    finally
      Sess.Free;
    end;
  finally
    if OldHome <> '' then
      platform_env_set(PAnsiChar(EnvName), PAnsiChar(OldHome))
    else
      platform_env_unset(PAnsiChar(EnvName));
    try
      RemoveAll(Home);
    except
    end;
    try
      RemoveAll(Work);
    except
    end;
  end;
end;

function T31JournalKinds(ASess: TSession): TStringArray;
var
  I, N: Integer;
  Ev: TEvent;
  Doc: IJsonDocument;
  V: TJsonValue;
begin
  Result := nil;
  for I := 0 to ASess.EventCount - 1 do
  begin
    Ev := ASess.GetEvent(I);
    if Ev.Kind <> EK_WORKFLOW_JOURNAL then
      Continue;
    Doc := JsonParse(string(Ev.Payload));
    if Doc.HasError then
      Continue;
    V := Doc.Root.Get('kind');
    if not (V.IsValid and V.IsStr) then
      Continue;
    N := Length(Result);
    SetLength(Result, N + 1);
    Result[N] := V.AsStr.ToString;
  end;
end;

procedure TestT31WorkflowParse;
var
  Cmd: TCliCommand;
  Rest: TCliStringArray;
  Mode: TCliSessionMode;
  Id: string;
begin
  CheckEqual(Int64(0), Int64(ParseCliCommand(['workflow', 'list'], Cmd, Rest,
    Mode, Id)), 'T31 parse list');
  CheckTrue(Cmd = ccWorkflowList, 'T31 parse list cmd');
  CheckEqual(Int64(0), Int64(ParseCliCommand(['workflow', 'run', 'demo'], Cmd,
    Rest, Mode, Id)), 'T31 parse run');
  CheckTrue(Cmd = ccWorkflowRun, 'T31 parse run cmd');
  CheckEqual(Int64(1), Int64(Length(Rest)), 'T31 parse run rest');
  CheckEqual('demo', Rest[0], 'T31 parse run name');
  CheckEqual(Int64(0), Int64(ParseCliCommand(['workflow', 'status',
    '--session', 's'], Cmd, Rest, Mode, Id)), 'T31 parse status');
  CheckTrue(Cmd = ccWorkflowStatus, 'T31 parse status cmd');
  CheckEqual(Int64(1), Int64(ParseCliCommand(['workflow', 'bogus'], Cmd, Rest,
    Mode, Id)), 'T31 parse bogus -> 1');
  CheckEqual(Int64(1), Int64(ParseCliCommand(['workflow'], Cmd, Rest, Mode,
    Id)), 'T31 parse bare -> 1');
  CheckEqual(Int64(1), Int64(RunCli(['-s', 'x', 'workflow', 'list'])),
    'T31 session flag outside workflow -> 1');
end;

{ T-31 CLI 面（真实二进制）：list/status/run、两步 fake 事件序与消息数、
  max_steps fail-fast、坏规格、--file 逃生口、关闸零副作用。 }
procedure TestT31WorkflowCli;
var
  Home, Work, Bin, CfgPath, SpecDir, DemoPath, BadPath: string;
  Outp: TProcessOutput;
  EnvName, OldHome: AnsiString;
  Sess: TSession;
  Kinds: TStringArray;
  Msgs, Users, Assistants, Before, BeforeEvents, I: Integer;
begin
  Home := TmpRoot('t31-home');
  Work := TmpRoot('t31-work');
  MkdirAll(Home, PermDirDefault);
  MkdirAll(Work, PermDirDefault);
  SpecDir := PathJoinN([Work, '.code888', 'workflows']);
  MkdirAll(SpecDir, PermDirDefault);
  DemoPath := PathJoinN([SpecDir, 'demo.json']);
  WriteFileText(DemoPath, '{"name":"demo","description":"two step",' +
    '"phases":[{"title":"gather","detail":"say hi"},{"title":"report"}]}',
    PermDefault);
  WriteFileText(PathJoinN([SpecDir, 'big.json']), '{"name":"big","phases":[' +
    '{"title":"one"},{"title":"two"},{"title":"three"}]}', PermDefault);
  WriteFileText(PathJoinN([SpecDir, 'fresh.json']),
    '{"name":"fresh","phases":[{"title":"only"}]}', PermDefault);
  BadPath := PathJoinN([SpecDir, 'bad.json']);
  WriteFileText(BadPath, '{bad', PermDefault);
  CfgPath := PathJoinN([Home, 'config.toml']);
  WriteFileText(CfgPath, '[workflow]'#10'enabled = true'#10, PermDefault);
  Bin := T23CliBinary;
  CheckTrue(Exists(Bin), 'T31 code888 binary present: ' + Bin);
  EnvName := 'CODE888_HOME';
  OldHome := platform_env_get_str('CODE888_HOME');
  platform_env_set(PAnsiChar(EnvName), PAnsiChar(AnsiString(Home)));
  try
    { 1) list plain：按 name 升序 + 坏文件 `!` 行；rc 0。 }
    Outp := RunIn(Bin, ['workflow', 'list'], Work);
    CheckEqual(Int64(0), Int64(Outp.ExitCode), 'T31 list exit: ' + Outp.StdErr);
    CheckTrue(Pos('demo phases=2', Outp.StdOut) > 0,
      'T31 list demo: ' + Outp.StdOut);
    CheckTrue(Pos('big phases=3', Outp.StdOut) > 0,
      'T31 list big: ' + Outp.StdOut);
    CheckTrue(Pos('! bad.json invalid:', Outp.StdOut) > 0,
      'T31 list bad: ' + Outp.StdOut);
    CheckTrue(Pos('big phases=3', Outp.StdOut) < Pos('demo phases=2',
      Outp.StdOut), 'T31 list sorted: ' + Outp.StdOut);
    Outp := RunIn(Bin, ['workflow', 'list', '--format', 'json'], Work);
    CheckEqual(Int64(0), Int64(Outp.ExitCode), 'T31 list json exit');
    CheckTrue(Pos('"name":"demo"', Outp.StdOut) > 0, 'T31 list json demo');
    CheckTrue(Pos('"valid":false', Outp.StdOut) > 0, 'T31 list json invalid');
    Outp := RunIn(Bin, ['workflow', 'list', 'junk'], Work);
    CheckEqual(Int64(1), Int64(Outp.ExitCode), 'T31 list junk -> 1');
    Outp := RunIn(Bin, ['workflow', 'list', '--format', 'jsonl'], Work);
    CheckEqual(Int64(1), Int64(Outp.ExitCode), 'T31 list jsonl -> 1');
    { 2) status 只读：无 run 不建会话。 }
    Outp := RunIn(Bin, ['workflow', 'status', 'demo'], Work);
    CheckEqual(Int64(0), Int64(Outp.ExitCode),
      'T31 status none exit: ' + Outp.StdErr);
    CheckTrue(Pos('no workflow runs', Outp.StdOut) > 0,
      'T31 status none: ' + Outp.StdOut);
    CheckFalse(SessionExists(Home, EncodeWorkspaceKey(Work),
      'workflow-demo'), 'T31 status created no session');
    { 3) run 两步：事件序 + 2 user + 2 assistant。 }
    Outp := RunIn(Bin, ['workflow', 'run', 'demo', '--provider', 'fake'],
      Work);
    CheckEqual(Int64(0), Int64(Outp.ExitCode), 'T31 run exit: ' + Outp.StdErr);
    CheckTrue(Pos('workflow demo finished steps=2', Outp.StdOut) > 0,
      'T31 run out: ' + Outp.StdOut);
    Sess := LoadSession(Home, EncodeWorkspaceKey(Work), 'workflow-demo');
    try
      Kinds := T31JournalKinds(Sess);
      CheckEqual(Int64(6), Int64(Length(Kinds)), 'T31 journal events 6');
      CheckEqual('run_started', Kinds[0], 'T31 ev0 run_started');
      CheckEqual('Phase', Kinds[1], 'T31 ev1 phase');
      CheckEqual('step_finished', Kinds[2], 'T31 ev2 step');
      CheckEqual('Phase', Kinds[3], 'T31 ev3 phase');
      CheckEqual('step_finished', Kinds[4], 'T31 ev4 step');
      CheckEqual('run_finished', Kinds[5], 'T31 ev5 run_finished');
      Msgs := Sess.MessageCount;
      Users := 0;
      Assistants := 0;
      for I := 0 to Msgs - 1 do
        if Sess.GetMessage(I).Role = mrUser then
          Inc(Users)
        else if Sess.GetMessage(I).Role = mrAssistant then
          Inc(Assistants);
      CheckEqual(Int64(4), Int64(Msgs), 'T31 messages 4');
      CheckEqual(Int64(2), Int64(Users), 'T31 user messages 2');
      CheckEqual(Int64(2), Int64(Assistants), 'T31 assistant messages 2');
      Before := Msgs;
      BeforeEvents := Sess.EventCount;
    finally
      Sess.Free;
    end;
    Outp := RunIn(Bin, ['workflow', 'status', 'demo', '--format', 'json'],
      Work);
    CheckEqual(Int64(0), Int64(Outp.ExitCode), 'T31 status json exit');
    CheckTrue(Pos('"state":"finished"', Outp.StdOut) > 0,
      'T31 status finished: ' + Outp.StdOut);
    CheckTrue(Pos('"steps":2', Outp.StdOut) > 0,
      'T31 status steps 2: ' + Outp.StdOut);
    { 4) --file 逃生口 + 显式会话（max_steps 仍为 0）。 }
    Outp := RunIn(Bin, ['workflow', 'run', '--file', DemoPath,
      '--session', 'wf-file', '--provider', 'fake'], Work);
    CheckEqual(Int64(0), Int64(Outp.ExitCode),
      'T31 file run exit: ' + Outp.StdErr);
    CheckTrue(Pos('workflow demo finished steps=2', Outp.StdOut) > 0,
      'T31 file run out: ' + Outp.StdOut);
    Outp := RunIn(Bin, ['workflow', 'status', '--session', 'wf-file'], Work);
    CheckEqual(Int64(0), Int64(Outp.ExitCode), 'T31 status session exit');
    CheckTrue(Pos('finished steps=2', Outp.StdOut) > 0,
      'T31 status session out: ' + Outp.StdOut);
    { 5) max_steps 超限：fail-fast rc 1，零消息/零新事件。 }
    WriteFileText(CfgPath, '[workflow]'#10'enabled = true'#10 +
      'max_steps = 1'#10, PermDefault);
    Outp := RunIn(Bin, ['workflow', 'run', 'demo', '--provider', 'fake'],
      Work);
    CheckEqual(Int64(1), Int64(Outp.ExitCode), 'T31 over cap -> 1');
    CheckTrue(Pos('max_steps', Outp.StdErr) > 0,
      'T31 over cap text: ' + Outp.StdErr);
    Sess := LoadSession(Home, EncodeWorkspaceKey(Work), 'workflow-demo');
    try
      CheckEqual(Int64(Before), Int64(Sess.MessageCount),
        'T31 over cap zero messages');
      CheckEqual(Int64(BeforeEvents), Int64(Sess.EventCount),
        'T31 over cap zero events');
    finally
      Sess.Free;
    end;
    { 6) 坏规格/穿越名：rc 1 具名。 }
    Outp := RunIn(Bin, ['workflow', 'run', 'bad', '--provider', 'fake'], Work);
    CheckEqual(Int64(1), Int64(Outp.ExitCode), 'T31 bad spec -> 1');
    CheckTrue(Pos('invalid JSON', Outp.StdErr) > 0,
      'T31 bad spec text: ' + Outp.StdErr);
    Outp := RunIn(Bin, ['workflow', 'run', '../evil', '--provider', 'fake'],
      Work);
    CheckEqual(Int64(1), Int64(Outp.ExitCode), 'T31 traversal -> 1');
    CheckTrue(Pos('plain file stem', Outp.StdErr) > 0,
      'T31 traversal text: ' + Outp.StdErr);
    { 7) 关闸：rc 1 具名，零会话副作用。 }
    WriteFileText(CfgPath, '[workflow]'#10'enabled = false'#10, PermDefault);
    Outp := RunIn(Bin, ['workflow', 'run', 'fresh', '--provider', 'fake'],
      Work);
    CheckEqual(Int64(1), Int64(Outp.ExitCode), 'T31 disabled -> 1');
    CheckTrue(Pos('workflow disabled', Outp.StdErr) > 0,
      'T31 disabled text: ' + Outp.StdErr);
    CheckFalse(SessionExists(Home, EncodeWorkspaceKey(Work),
      'workflow-fresh'), 'T31 disabled created no session');
  finally
    if OldHome <> '' then
      platform_env_set(PAnsiChar(EnvName), PAnsiChar(OldHome))
    else
      platform_env_unset(PAnsiChar(EnvName));
    try
      RemoveAll(Home);
    except
    end;
    try
      RemoveAll(Work);
    except
    end;
  end;
end;

{ T-32：session rewind CLI e2e（--to <n> = 保留前 n 个 user turn；
  回滚只追加 EK_CHECKPOINT_ROLLED_BACK，消息轨按 drop_messages 折叠）。 }
procedure TestT32RewindCli;
var
  Home, Work, Bin: string;
  Outp: TProcessOutput;
  EnvName, OldHome: AnsiString;
begin
  Home := TmpRoot('t32-home');
  Work := TmpRoot('t32-work');
  MkdirAll(Home, PermDirDefault);
  MkdirAll(Work, PermDirDefault);
  Bin := T23CliBinary;
  CheckTrue(Exists(Bin), 'T32 code888 binary present: ' + Bin);
  EnvName := 'CODE888_HOME';
  OldHome := platform_env_get_str('CODE888_HOME');
  platform_env_set(PAnsiChar(EnvName), PAnsiChar(AnsiString(Home)));
  try
    Outp := RunIn(Bin, ['analyze', '--local', '--provider', 'replay',
      '-s', 't32rw', 'one'], Work);
    CheckEqual(Int64(0), Int64(Outp.ExitCode), 'T32 turn1: ' + Outp.StdErr);
    Outp := RunIn(Bin, ['analyze', '--local', '--provider', 'replay',
      '-s', 't32rw', 'two'], Work);
    CheckEqual(Int64(0), Int64(Outp.ExitCode), 'T32 turn2: ' + Outp.StdErr);
    Outp := RunIn(Bin, ['session', 'state', '--session', 't32rw'], Work);
    CheckEqual(Int64(0), Int64(Outp.ExitCode), 'T32 state1: ' + Outp.StdErr);
    CheckTrue(Pos('msgs=4', Outp.StdOut) > 0,
      'T32 state1 msgs: ' + Outp.StdOut);
    Outp := RunIn(Bin, ['session', 'rewind', '--session', 't32rw',
      '--to', '1'], Work);
    CheckEqual(Int64(0), Int64(Outp.ExitCode), 'T32 rewind: ' + Outp.StdErr);
    CheckTrue(Pos('rewound t32rw to turn 1', Outp.StdOut) > 0,
      'T32 rewind out: ' + Outp.StdOut);
    CheckTrue(Pos('dropped=1', Outp.StdOut) > 0,
      'T32 rewind dropped: ' + Outp.StdOut);
    Outp := RunIn(Bin, ['session', 'state', '--session', 't32rw'], Work);
    CheckEqual(Int64(0), Int64(Outp.ExitCode), 'T32 state2: ' + Outp.StdErr);
    CheckTrue(Pos('msgs=2', Outp.StdOut) > 0,
      'T32 state2 msgs: ' + Outp.StdOut);
    Outp := RunIn(Bin, ['session', 'rewind', '--session', 't32rw',
      '--to', '1'], Work);
    CheckEqual(Int64(1), Int64(Outp.ExitCode), 'T32 rewind equal -> 1');
    Outp := RunIn(Bin, ['session', 'rewind', '--session', 't32rw',
      '--to', '0', '--format', 'json'], Work);
    CheckEqual(Int64(0), Int64(Outp.ExitCode),
      'T32 rewind json: ' + Outp.StdErr);
    CheckTrue(Pos('"to_turn":0', Outp.StdOut) > 0, 'T32 json to_turn');
    CheckTrue(Pos('"dropped":1', Outp.StdOut) > 0, 'T32 json dropped');
    CheckTrue(Pos('"kept":0', Outp.StdOut) > 0, 'T32 json kept');
    Outp := RunIn(Bin, ['session', 'rewind', '--session', 't32rw',
      '--to', '1'], Work);
    CheckEqual(Int64(1), Int64(Outp.ExitCode), 'T32 beyond zero -> 1');
    Outp := RunIn(Bin, ['session', 'rewind', '--session', 't32rw'], Work);
    CheckEqual(Int64(1), Int64(Outp.ExitCode), 'T32 missing to -> 1');
    Outp := RunIn(Bin, ['session', 'rewind', '--session', 't32rw',
      '--to', '0', '--format', 'jsonl'], Work);
    CheckEqual(Int64(1), Int64(Outp.ExitCode), 'T32 jsonl -> 1');
    Outp := RunIn(Bin, ['session', 'rewind', '--session', 'nope',
      '--to', '0'], Work);
    CheckEqual(Int64(1), Int64(Outp.ExitCode), 'T32 unknown session -> 1');
  finally
    if OldHome <> '' then
      platform_env_set(PAnsiChar(EnvName), PAnsiChar(OldHome))
    else
      platform_env_unset(PAnsiChar(EnvName));
    try
      RemoveAll(Home);
    except
    end;
    try
      RemoveAll(Work);
    except
    end;
  end;
end;

{ T-32：运行层 journal CLI e2e（kill -9 恢复演练）——崩溃残留 intent 可列出，
  `-c` 本地续跑前提示，`--retry` 认领并重跑原始 prompt，`--abandon` 幂等退役。 }
procedure TestT32JournalCli;
var
  Home, Work, Bin, SessId, Turn, FirstLine: string;
  Outp: TProcessOutput;
  Child: IChild;
  EnvName, OldHome: AnsiString;

  function FirstToken(const S: string): string;
  var
    I: Integer;
  begin
    Result := '';
    for I := 1 to Length(S) do
    begin
      if (S[I] = ' ') or (S[I] = #9) or (S[I] = #10) or (S[I] = #13) then
        Break;
      Result := Result + S[I];
    end;
  end;

  { 起一个带 journal hold 的 analyze 子进程，等 intent 落盘后 SIGKILL。 }
  procedure CrashTurn(const APrompt: string);
  begin
    Child := Command(Bin).Args(['analyze', '--local', '--provider', 'replay',
      '-s', SessId, APrompt]).Dir(Work)
      .EnvAdd('CODE888_RUN_JOURNAL_HOLD_MS', '8000')
      .Stdout(stNull).Stderr(stNull).Spawn;
    MsSleep(1500);
    Child.Kill;
    Outp := Child.Wait;
    Child := nil;
  end;

begin
  Home := TmpRoot('t32j-home');
  Work := TmpRoot('t32j-work');
  MkdirAll(Home, PermDirDefault);
  MkdirAll(Work, PermDirDefault);
  Bin := T23CliBinary;
  SessId := 't32j';
  CheckTrue(Exists(Bin), 'T32J code888 binary present: ' + Bin);
  EnvName := 'CODE888_HOME';
  OldHome := platform_env_get_str('CODE888_HOME');
  platform_env_set(PAnsiChar(EnvName), PAnsiChar(AnsiString(Home)));
  try
    Outp := RunIn(Bin, ['analyze', '--local', '--provider', 'replay',
      '-s', SessId, 'seed'], Work);
    CheckEqual(Int64(0), Int64(Outp.ExitCode), 'T32J seed turn: ' + Outp.StdErr);

    { 第一次崩溃：列出未收尾 turn，随后直接续跑。 }
    CrashTurn('resume me');
    Outp := RunIn(Bin, ['session', 'recover', '--session', SessId], Work);
    CheckEqual(Int64(0), Int64(Outp.ExitCode), 'T32J list rc: ' + Outp.StdErr);
    CheckTrue(Pos('prompt=resume me', Outp.StdOut) > 0,
      'T32J list shows prompt: ' + Outp.StdOut);
    CheckTrue(Pos('latest=1', Outp.StdOut) > 0, 'T32J list latest');
    FirstLine := Outp.StdOut;
    Turn := FirstToken(FirstLine);
    CheckTrue((Turn <> '') and (Turn[1] = 't'), 'T32J turn id: ' + Turn);
    Outp := RunIn(Bin, ['session', 'recover', '--session', SessId,
      '--format', 'json'], Work);
    CheckTrue(Pos('"unfinished":[{"turn":"' + Turn + '"', Outp.StdOut) > 0,
      'T32J list json: ' + Outp.StdOut);
    Outp := RunIn(Bin, ['session', 'recover', '--session', SessId,
      '--retry', Turn], Work);
    CheckEqual(Int64(0), Int64(Outp.ExitCode), 'T32J retry rc: ' + Outp.StdErr);
    CheckTrue(Pos('replay-reply', Outp.StdOut) > 0,
      'T32J retry output: ' + Outp.StdOut);
    Outp := RunIn(Bin, ['session', 'recover', '--session', SessId], Work);
    CheckTrue(Pos('no unfinished turns', Outp.StdOut) > 0,
      'T32J list empty after retry: ' + Outp.StdOut);

    { 第二次崩溃：-c 续跑前提示；放弃幂等（回滚动作幂等，不重复落事件）。 }
    CrashTurn('notice me');
    Outp := RunIn(Bin, ['-c', 'analyze', '--local', '--provider', 'replay',
      'after notice'], Work);
    CheckEqual(Int64(0), Int64(Outp.ExitCode), 'T32J notice run rc');
    CheckTrue(Pos('unfinished turn(s)', Outp.StdErr) > 0,
      'T32J -c notice: ' + Outp.StdErr);
    Outp := RunIn(Bin, ['session', 'recover', '--session', SessId], Work);
    Turn := FirstToken(Outp.StdOut);
    CheckTrue(Turn <> '', 'T32J stale turn listed');
    Outp := RunIn(Bin, ['session', 'recover', '--session', SessId,
      '--abandon', Turn], Work);
    CheckEqual(Int64(0), Int64(Outp.ExitCode), 'T32J abandon rc: ' + Outp.StdErr);
    Outp := RunIn(Bin, ['session', 'recover', '--session', SessId,
      '--abandon', Turn], Work);
    CheckEqual(Int64(1), Int64(Outp.ExitCode), 'T32J abandon twice -> 1');
    Outp := RunIn(Bin, ['session', 'recover', '--session', SessId,
      '--retry', 't999'], Work);
    CheckEqual(Int64(1), Int64(Outp.ExitCode), 'T32J retry unknown -> 1');
    Outp := RunIn(Bin, ['session', 'recover', '--session', SessId,
      '--retry', 't1', '--abandon', 't1'], Work);
    CheckEqual(Int64(1), Int64(Outp.ExitCode), 'T32J retry+abandon -> 1');
    Outp := RunIn(Bin, ['session', 'recover', '--session', SessId,
      '--format', 'jsonl'], Work);
    CheckEqual(Int64(1), Int64(Outp.ExitCode), 'T32J jsonl -> 1');
    Outp := RunIn(Bin, ['session', 'recover', '--session', 'nope'], Work);
    CheckEqual(Int64(1), Int64(Outp.ExitCode), 'T32J unknown session -> 1');
  finally
    if OldHome <> '' then
      platform_env_set(PAnsiChar(EnvName), PAnsiChar(OldHome))
    else
      platform_env_unset(PAnsiChar(EnvName));
    try
      RemoveAll(Home);
    except
    end;
    try
      RemoveAll(Work);
    except
    end;
  end;
end;

procedure TestCliM11AllowDeny;
begin
  { --allow/--deny 解析与冲突 }
  CheckEqual(Int64(1), Int64(RunCli(['--allow', 'exec', '--deny', 'exec', 'analyze', 'x'])), 'allow+deny same class -> 1');
  CheckEqual(Int64(1), Int64(RunCli(['analyze', 'x', '--allow', 'bogus'])), 'allow unknown class -> 1');
  CheckEqual(Int64(1), Int64(RunCli(['analyze', 'x', '--deny', 'nope'])), 'deny unknown class -> 1');
  CheckEqual(Int64(0), Int64(RunCli(['--allow', 'exec', 'analyze', 'x'])), 'allow exec -> 0');
  CheckEqual(Int64(0), Int64(RunCli(['analyze', 'x', '--deny', 'net'])), 'deny net -> 0');
  CheckEqual(Int64(1), Int64(RunCli(['analyze', 'x', '--allow'])), 'missing allow class -> 1');
  { B176 red: --allow/--deny 只被 analyze 消费（BuildAnalyzePermissionContext
    唯一调用点），--tools 只被 analyze + server lsp/daemon 消费；域外静默忽略
    是 knife-7（--profile/--sandbox）/B174（--format）同类 bug。
    实现前以下全 0 红；阻塞命令（tui/lsp/daemon）门测内不可跑，
    以二进制复探覆盖（daemon 带被忽略权限旗标照常起服务是最锋利一腿） }
  CheckEqual(Int64(1), Int64(RunCli(['version', '--allow', 'exec'])), 'allow outside analyze -> 1');
  CheckEqual(Int64(1), Int64(RunCli(['version', '--tools'])), 'tools outside scope -> 1');
  CheckEqual(Int64(1), Int64(RunCli(['doctor', '--tools'])), 'doctor tools -> 1');
  CheckEqual(Int64(1), Int64(RunCli(['session', 'list', '--tools'])), 'session list tools -> 1');
  CheckEqual(Int64(1), Int64(RunCli(['completion', 'bash', '--tools'])), 'completion tools -> 1');
  CheckEqual(Int64(1), Int64(RunCli(['server', 'schema', '--tools'])), 'schema tools -> 1');
end;

{ B176: 会话旗标族同门（隔离 HOME 零残留；-s 新建会话路径） }
procedure TestCliToolsScopeSession;
var
  ToolHome: string;
  ToolNameAnsi, ToolHomeAnsi: AnsiString;
begin
  ToolHome := PathJoinN([CfgBase(), 'tool-' + IntToStr(GetTickCount64 mod 1000000)]);
  MkdirAll(ToolHome, PermDirDefault);
  ToolNameAnsi := 'CODE888_HOME';
  ToolHomeAnsi := AnsiString(ToolHome);
  platform_env_set(PAnsiChar(ToolNameAnsi), PAnsiChar(ToolHomeAnsi));
  try
    CheckEqual(Int64(1), Int64(RunCli(['-s', 'b176tools', '--tools'])), 'session-id tools -> 1');
    CheckEqual(Int64(1), Int64(RunCli(['-s', 'b176tools', '--deny', 'net'])), 'session-id deny -> 1');
    { B177 red: -s 族无视 Rest（实现前带旗新建成功 → 0 红） }
    CheckEqual(Int64(1), Int64(RunCli(['-s', 'b176tools', '--output-last-message'])), 'session-id output-last-message -> 1');
  finally
    platform_env_unset(PAnsiChar(ToolNameAnsi));
    try
      RemoveAll(ToolHome);
    except
    end;
  end;
end;

{ M11 S2/D-Deep7: BuildAnalyzePermissionContext 纯函数——默认基线 + allow/deny +
  profile + config 白名单键单点组装（cli 分支内联块抽出，无 IO 可单测） }
procedure TestBuildAnalyzePermissionContext;
var
  C: TPermissionContext;
  Cfg: TConfig;
  CfgPath: string;
begin
  { 纯默认：空 allow/deny + unspecified + nil config }
  C := BuildAnalyzePermissionContext([], [], ppUnspecified, nil);
  CheckTrue(C.AllowClasses = [], 'default allow empty');
  CheckTrue(C.DenyClasses = [], 'default deny empty');
  CheckTrue(C.Profile = ppUnspecified, 'default profile unspecified');
  CheckEqual(Int64(0), Int64(Length(C.ExecAllowlist)), 'default allowlist empty');
  CheckEqual(Int64(0), Int64(Length(C.NetAllowlist)), 'default net empty');

  { allow/deny/profile 透传 }
  C := BuildAnalyzePermissionContext([pcRead, pcExec], [pcNet], ppReadOnly, nil);
  CheckTrue(pcRead in C.AllowClasses, 'allow read');
  CheckTrue(pcExec in C.AllowClasses, 'allow exec');
  CheckTrue(pcNet in C.DenyClasses, 'deny net');
  CheckTrue(C.Profile = ppReadOnly, 'profile read-only');

  { config 白名单键带出 }
  CfgPath := PathJoinN([CfgBase(), 'perm-ctx.toml']);
  MkdirAll(PathDir(CfgPath), PermDirDefault);
  WriteFileText(CfgPath,
    '[tools]' + #10 +
    'exec_allowlist = ["git"]' + #10 +
    'net_allowed_domains = ["api.example.com"]' + #10, PermDefault);
  Cfg := TConfig.Create(CfgPath);
  try
    C := BuildAnalyzePermissionContext([], [], ppUnspecified, Cfg);
    CheckEqual(Int64(1), Int64(Length(C.ExecAllowlist)), 'allowlist from config');
    CheckEqual('git', C.ExecAllowlist[0], 'allowlist value');
    CheckEqual(Int64(1), Int64(Length(C.NetAllowlist)), 'net from config');
    CheckEqual('api.example.com', C.NetAllowlist[0], 'net value');
  finally
    Cfg.Free;
  end;
end;

{ M13 装配一致性:runtime 默认权限上下文工厂——基线 + profile + config 白名单键
  （cli BuildAnalyzePermissionContext 与 TUI 装配共用的基座） }
procedure TestBuildDefaultPermissionContext;
var
  C: TPermissionContext;
  Cfg: TConfig;
  CfgPath: string;
begin
  { 无 config：默认基线 + profile 透传 }
  C := code888.runtime.env.BuildDefaultPermissionContext(ppReadOnly, nil);
  CheckTrue(C.Profile = ppReadOnly, 'profile read-only');
  CheckTrue(C.AllowClasses = [], 'allow empty');
  CheckEqual(Int64(0), Int64(Length(C.ExecAllowlist)), 'allowlist empty (nil config)');
  CheckEqual(Int64(0), Int64(Length(C.NetAllowlist)), 'net empty (nil config)');

  { config 白名单键带出（与 BuildAnalyzePermissionContext 同一来源） }
  CfgPath := PathJoinN([CfgBase(), 'default-ctx.toml']);
  MkdirAll(PathDir(CfgPath), PermDirDefault);
  WriteFileText(CfgPath,
    '[tools]' + #10 +
    'exec_allowlist = ["git"]' + #10 +
    'write_allowlist = ["allowed"]' + #10, PermDefault);
  Cfg := TConfig.Create(CfgPath);
  try
    C := code888.runtime.env.BuildDefaultPermissionContext(ppUnspecified, Cfg);
    CheckEqual(Int64(1), Int64(Length(C.ExecAllowlist)), 'allowlist from config');
    CheckEqual('git', C.ExecAllowlist[0], 'allowlist value');
    { R-B32：workspace 写白名单必须从 config 注入（此前字段从未接线，
      用户配 tools.write_allowlist 被静默忽略）。 }
    CheckEqual(Int64(1), Int64(Length(C.WriteAllowlist)),
      'write allowlist from config');
    CheckEqual('allowed', C.WriteAllowlist[0], 'write allowlist value');
  finally
    Cfg.Free;
  end;
end;

{ M13/D-Deep7: config `permission.profile` 提取单点——nil → 未启用；
  键值 → 档位（坏值 fail-closed 到 read-only，permission 层兜底） }
procedure TestPermissionProfileFromConfig;
var
  Cfg: TConfig;
  CfgPath: string;
begin
  { nil config → ppUnspecified }
  CheckTrue(PermissionProfileFromConfig(nil) = ppUnspecified,
    'nil config unspecified');

  CfgPath := PathJoinN([CfgBase(), 'profile-from-config.toml']);
  MkdirAll(PathDir(CfgPath), PermDirDefault);
  WriteFileText(CfgPath,
    '[permission]' + #10 +
    'profile = "read-only"' + #10, PermDefault);
  Cfg := TConfig.Create(CfgPath);
  try
    CheckTrue(PermissionProfileFromConfig(Cfg) = ppReadOnly,
      'profile key read-only');
  finally
    Cfg.Free;
  end;
end;

{ D4 安全门双视图：env 置顶展示，但信任档位判定走文件层（env 覆盖不提权）。 }
procedure TestPermissionProfileWithoutEnv;
var
  Cfg: TConfig;
  CfgPath: string;
  NameAnsi, ValAnsi: AnsiString;
begin
  CfgPath := PathJoinN([CfgBase(), 'profile-noenv.toml']);
  MkdirAll(PathDir(CfgPath), PermDirDefault);
  WriteFileText(CfgPath,
    '[permission]' + #10 +
    'profile = "read-only"' + #10, PermDefault);
  NameAnsi := 'CODE888_PERMISSION__PROFILE';
  ValAnsi := 'full-access';
  platform_env_set(PAnsiChar(NameAnsi), PAnsiChar(ValAnsi));
  try
    Cfg := TConfig.Create(CfgPath);
    try
      CheckEqual('full-access', Cfg.GetStr('permission.profile'),
        'merged view sees env');
      CheckTrue(PermissionProfileFromConfig(Cfg) = ppReadOnly,
        'safety view keeps file layer (no env escalation)');
    finally
      Cfg.Free;
    end;
  finally
    platform_env_unset(PAnsiChar(NameAnsi));
  end;
end;

{ B79: server 信任档位提示文案契约——nil/read-only/非法值静默，
  workspace/full-access 出警告原文（与 analyze 文案同源；新信任档位漏进
  集合即红，防静默放行） }
procedure TestTrustedServerProfileWarning;
var
  Cfg: TConfig;
  CfgPath: string;
  procedure LoadProfile(const AValue: string);
  begin
    CfgPath := PathJoinN([CfgBase(), 'trusted-warn.toml']);
    WriteFileText(CfgPath,
      '[permission]' + #10 +
      'profile = "' + AValue + '"' + #10, PermDefault);
    Cfg := TConfig.Create(CfgPath);
  end;
begin
  CheckEqual('', TrustedServerProfileWarning(nil), 'nil silent');
  LoadProfile('read-only');
  try
    CheckEqual('', TrustedServerProfileWarning(Cfg), 'read-only silent');
  finally
    Cfg.Free;
  end;
  LoadProfile('workspace');
  try
    CheckEqual('warning: permission.profile=workspace（信任档位已启用：write/meta 免确认）',
      TrustedServerProfileWarning(Cfg), 'workspace warns verbatim');
  finally
    Cfg.Free;
  end;
  LoadProfile('full-access');
  try
    CheckEqual('warning: permission.profile=full-access（信任档位已启用：write/meta 免确认）',
      TrustedServerProfileWarning(Cfg), 'full-access warns verbatim');
  finally
    Cfg.Free;
  end;
  LoadProfile('bogus');
  try
    CheckEqual('', TrustedServerProfileWarning(Cfg), 'illegal fail-closed silent');
  finally
    Cfg.Free;
  end;
end;

{ M7×D19 恢复语义闭环(刀 1+2):会话 → 工作树恢复装配。
  ① 真实 git 仓库 attach 成功 → code888.workspace.core.wsBoundMain + 逻辑根；② root 空 → 明确报错；
  ③ 非 git 目录 → attach failed（EGitError 通道）；
  ④ 绑定恢复：主仓 + 真实托管树 + 会话 bind 事件 → code888.workspace.core.wsBoundWorktree + 逻辑根=托管树；
  ⑤ 绑定失效（store 无此 id）→ 主仓降级 + note 显式告知 }
procedure TestRestoreSessionWorkspace;
var
  Seq: Integer;
  RepoPath, NonGitPath: string;
  Mgr: IGitManager;
  Repo: nextpas.core.git.intf.IGitRepository;
  WtExt: IGitWorktreeExt;
  LC: TWorktreeLifecycle;
  WtId, WtPath, WtBase: string;
  WtFailed: TWorktreeOpFailed;
  Home, WKey, Ts: string;
  B: TBytes;
  Sess: TSession;
  Ws: TWorkspace;
  Err, Note: string;
begin
  Seq := Integer(GetTickCount64 mod 1000000);
  { ① 真实 git 仓库（空仓库即可：OpenRepository 只要求 IsRepository） }
  Inc(Seq);
  RepoPath := PathJoinN([GetTempDir, 'code888_restore_' + IntToStr(Seq)]);
  if Exists(RepoPath) then RemoveAll(RepoPath);
  MkdirAll(RepoPath, PermDirDefault);
  Mgr := NewGitManager;
  Mgr.Initialize;
  Mgr.InitRepository(RepoPath, False);
  Sess := TSession.Create('s-restore-ok', RepoPath);
  try
    CheckTrue(RestoreSessionWorkspace(Sess, Ws, Err, Note), 'attach ok: ' + Err);
    CheckTrue(Ws.State = code888.workspace.core.wsBoundMain, 'state wsBoundMain');
    CheckEqual(RepoPath, Ws.Root, 'logical root = repo path');
    Ws.Free;
  finally
    Sess.Free;
  end;

  { ② root 空：不猜 cwd，明确报错 }
  Sess := TSession.Create('s-restore-noroot', '');
  try
    CheckFalse(RestoreSessionWorkspace(Sess, Ws, Err, Note), 'no root fails');
    CheckTrue(Err <> '', 'error message present');
  finally
    Sess.Free;
  end;

  { ③ 非 git 目录：EGitError → attach failed }
  Dec(Seq);
  NonGitPath := PathJoinN([GetTempDir, 'code888_restore_plain_' + IntToStr(Seq)]);
  if Exists(NonGitPath) then RemoveAll(NonGitPath);
  MkdirAll(NonGitPath, PermDirDefault);
  Sess := TSession.Create('s-restore-nongit', NonGitPath);
  try
    CheckFalse(RestoreSessionWorkspace(Sess, Ws, Err, Note), 'non-git fails');
    CheckTrue(Err <> '', 'error message present');
  finally
    Sess.Free;
  end;

  { ④ 绑定恢复：主仓 + 真实托管树 + 会话 bind 事件 →
    code888.workspace.core.wsBoundWorktree + 逻辑根=托管树 + active 绑定 id }
  Inc(Seq);
  RepoPath := PathJoinN([GetTempDir, 'code888_restore_main_' + IntToStr(Seq)]);
  if Exists(RepoPath) then RemoveAll(RepoPath);
  MkdirAll(RepoPath, PermDirDefault);
  Mgr := NewGitManager;
  Mgr.Initialize;
  Repo := Mgr.InitRepository(RepoPath, False);
  { seed commit：写文件 + git CLI stage + core CommitOnHead（同 worktree 门测模式） }
  SetLength(B, 4);
  B[0] := Ord('s'); B[1] := Ord('e'); B[2] := Ord('e'); B[3] := Ord('d');
  WriteFile(PathJoin2(RepoPath, 'seed.txt'), B);
  RunIn('/usr/bin/git', ['config', 'user.name', 'code888 Tester'], RepoPath);
  RunIn('/usr/bin/git', ['config', 'user.email', 'code888@example.invalid'], RepoPath);
  RunIn('/usr/bin/git', ['add', 'seed.txt'], RepoPath);
  WtExt := Repo as IGitWorktreeExt;
  WtExt.CommitOnHead('seed', 'code888 Tester', 'code888@example.invalid');
  LC := TWorktreeLifecycle.Create(Repo, RepoPath);
  CheckTrue(LC.CreateWorktree('restore-wt', 'HEAD', 'linked',
    WtId, WtPath, WtBase, WtFailed), 'create worktree: ' + WtFailed.Format);
  { 持久化会话，写 bind 事件（D19 真路径：LoadSession → ApplyBindFromEvents） }
  Home := TrackTempPath(PathJoinN([GetTempDir, 'code888-restore-home-' + IntToStr(Seq)]));
  WKey := EncodeWorkspaceKey(RepoPath);
  Ts := '2026-08-16T00:00:00Z';
  Sess := TSession.Create('s-bound', RepoPath);
  try
    Sess.EnablePersist(Home, WKey);
    Sess.AppendEvent(MakeEvent('b1', Ts, 'test', EK_WORKSPACE_CHANGED,
      '{"op":"bind","worktree_id":"' + WtId + '"}'));
    Sess.SaveMeta;
  finally
    Sess.Free;
  end;
  Sess := LoadSession(Home, WKey, 's-bound');
  try
    CheckEqual(WtId, Sess.BoundWorktreeId, 'bound id loaded from events');
    CheckTrue(RestoreSessionWorkspace(Sess, Ws, Err, Note), 'restore ok: ' + Err);
    CheckTrue(Ws.State = code888.workspace.core.wsBoundWorktree, 'state wsBoundWorktree');
    CheckEqual(WtPath, Ws.Root, 'logical root = worktree path');
    CheckEqual(WtId, Ws.ActiveWorktree, 'active worktree id');
    Ws.Free;
  finally
    Sess.Free;
  end;

  { ⑤ 绑定失效：store 无此托管树 → 主仓降级 + note 显式告知（不静默） }
  Sess := TSession.Create('s-ghost', RepoPath);
  try
    Sess.EnablePersist(Home, WKey);
    Sess.AppendEvent(MakeEvent('b2', Ts, 'test', EK_WORKSPACE_CHANGED,
      '{"op":"bind","worktree_id":"ghost-wt"}'));
    Sess.SaveMeta;
  finally
    Sess.Free;
  end;
  Sess := LoadSession(Home, WKey, 's-ghost');
  try
    CheckEqual('ghost-wt', Sess.BoundWorktreeId, 'ghost bound id loaded');
    CheckTrue(RestoreSessionWorkspace(Sess, Ws, Err, Note), 'restore ok: ' + Err);
    CheckTrue(Ws.State = code888.workspace.core.wsBoundMain, 'degraded to wsBoundMain');
    CheckTrue(Note <> '', 'note present: ' + Note);
    Ws.Free;
  finally
    Sess.Free;
  end;

  { ⑥ 注册表命中但托管树目录失踪 → 同 ghost 口径降级主仓根 + ANote（不悬空逻辑根） }
  RemoveAll(WtPath);
  Sess := LoadSession(Home, WKey, 's-bound');
  try
    CheckEqual(WtId, Sess.BoundWorktreeId, 'bound id still loaded after dir removed');
    CheckTrue(RestoreSessionWorkspace(Sess, Ws, Err, Note), 'restore ok: ' + Err);
    CheckTrue(Ws.State = code888.workspace.core.wsBoundMain, 'missing dir degraded to wsBoundMain');
    CheckTrue(Note <> '', 'missing dir note present: ' + Note);
    CheckEqual(RepoPath, Ws.Root, 'missing dir root = main root (not dangling)');
    Ws.Free;
  finally
    Sess.Free;
  end;
end;

{ D19: session list 纯格式化（plain/JSON 含 bound_worktree_id）+ 命令解析 }
procedure TestSessionListFormat;
var
  Arr: TSessionMetaArray;
  M: TSessionMeta;
  Plain, Json: string;
  Cmd: TCliCommand;
  Rest: TCliStringArray;
  Mode: TCliSessionMode;
  Id: string;
begin
  { 构造两条 meta：有绑定 + 无绑定 }
  SetLength(Arr, 2);
  M := Default(TSessionMeta);
  M.Id := 's1';
  M.WorkspaceKey := 'wk';
  M.Root := '/r';
  M.Title := 't1';
  M.EventCount := 3;
  M.MessageCount := 2;
  M.UpdatedAt := '2026-08-16T00:00:00Z';
  M.BoundWorktreeId := 'wt-a';
  M.ProviderName := 'replay';
  Arr[0] := M;
  M := Default(TSessionMeta);
  M.Id := 's2';
  M.WorkspaceKey := 'wk';
  M.Root := '/r';
  M.Title := '';
  M.EventCount := 1;
  M.MessageCount := 0;
  M.UpdatedAt := '2026-08-15T00:00:00Z';
  M.BoundWorktreeId := '';
  M.ProviderName := '';
  Arr[1] := M;

  Plain := SessionMetaToPlain(Arr);
  CheckTrue(Pos('s1', Plain) > 0, 'plain has id');
  CheckTrue(Pos('bound=wt-a', Plain) > 0, 'plain has bound');
  CheckTrue(Pos('bound=-', Plain) > 0, 'plain empty bound dash');
  CheckTrue(Pos('t1', Plain) > 0, 'plain has title');
  { B190: 明文行带 provider 列（B188 记录的人眼可见化收官：JSON/报告已有，
    缺省明文面此前无列；空记录落 '-'，bound 空值同口径） }
  CheckTrue(Pos('provider=replay', Plain) > 0, 'plain has provider');
  CheckTrue(Pos('provider=-', Plain) > 0, 'plain empty provider dash');

  Json := SessionMetaToJSON(Arr);
  CheckTrue(Pos('"bound_worktree_id":"wt-a"', Json) > 0, 'json bound');
  CheckTrue(Pos('"bound_worktree_id":""', Json) > 0, 'json empty bound');
  CheckTrue(Pos('"message_count":2', Json) > 0, 'json msg count');

  { 空列表：plain 空串 / json [] }
  SetLength(Arr, 0);
  CheckEqual('', SessionMetaToPlain(Arr), 'plain empty list');
  CheckEqual('[]', SessionMetaToJSON(Arr), 'json empty list');

  { 命令解析：session list → ccSessionList；session foo → 未知（1） }
  Cmd := ccHelp;
  CheckEqual(Int64(0), Int64(
    ParseCliCommand(['session', 'list'], Cmd, Rest, Mode, Id)), 'parse ok');
  CheckTrue(Cmd = ccSessionList, 'session list parsed');
  CheckEqual(Int64(1), Int64(
    ParseCliCommand(['session', 'foo'], Cmd, Rest, Mode, Id)), 'unknown subcommand');
  { B166 red: --format jsonl has no session-list semantics (pure formatters
    cover only plain/JSON); silently rendering plain is the bug }
  CheckEqual(Int64(1), Int64(RunCli(['session', 'list', '--format', 'jsonl'])),
    'session list jsonl -> 1');
  { B169 red: session list takes no positionals; trailing junk silently ignored }
  CheckEqual(Int64(1), Int64(RunCli(['session', 'list', 'junk'])),
    'session list junk -> 1');
end;

{ Wave 4 刀 18：export 命令解析（顶层命令 + 旗标透传 Rest） }
procedure TestExportCliParse;
var
  Cmd: TCliCommand;
  Rest: TCliStringArray;
  Mode: TCliSessionMode;
  Id: string;
begin
  Cmd := ccHelp;
  CheckEqual(Int64(0), Int64(
    ParseCliCommand(['export', '--session', 's1'], Cmd, Rest, Mode, Id)),
    'export parses');
  CheckTrue(Cmd = ccExport, 'export cmd enum');
  CheckEqual(Int64(2), Int64(Length(Rest)), 'export rest len');
  CheckEqual('--session', Rest[0], 'export rest flag');
  CheckEqual('s1', Rest[1], 'export rest id');
end;

{ Wave 4 刀 18：export 守卫（缺旗标/缺席/互斥 → 1，不碰磁盘猜） }
procedure TestExportCliGuards;
begin
  CheckEqual(Int64(1), Int64(RunCli(['export'])), 'export needs --session');
  CheckEqual(Int64(1), Int64(RunCli(['export', '--session',
    'k18-nope-xyz'])), 'export missing -> 1');
  CheckEqual(Int64(1), Int64(RunCli(['export', '--session', 's',
    '--raw', '--sanitize'])), 'export mutex flags -> 1');
  CheckEqual(Int64(1), Int64(RunCli(['export', '--session', 's',
    '--bogus'])), 'export unknown flag -> 1');
end;

{ P2（surpass-final §5 刀 1）：permission rules 命令解析（permission+rules 双词；
  裸 permission/坏子命令 → 1） }
procedure TestPermissionRulesCliParse;
var
  Cmd: TCliCommand;
  Rest: TCliStringArray;
  Mode: TCliSessionMode;
  Id: string;
begin
  Cmd := ccHelp;
  CheckEqual(Int64(0), Int64(
    ParseCliCommand(['permission', 'rules'], Cmd, Rest, Mode, Id)),
    'permission rules parses');
  CheckTrue(Cmd = ccPermissionRules, 'permission rules cmd enum');
  CheckEqual(Int64(0), Int64(Length(Rest)), 'permission rules rest empty');
  CheckEqual(Int64(1), Int64(
    ParseCliCommand(['permission'], Cmd, Rest, Mode, Id)),
    'bare permission -> 1');
  CheckEqual(Int64(1), Int64(
    ParseCliCommand(['permission', 'bogus'], Cmd, Rest, Mode, Id)),
    'permission bogus -> 1');
end;

{ P2（surpass-final §5 刀 1）：permission rules 分发（恒 0；多余参数 → 1；
  M11 --allow/--deny 透传；--allow 仍拒非 analyze/rules） }
procedure TestPermissionRulesCliDispatch;
begin
  CheckEqual(Int64(0), Int64(RunCli(['permission', 'rules'])),
    'permission rules -> 0');
  CheckEqual(Int64(1), Int64(RunCli(['permission', 'rules', 'junk'])),
    'permission rules junk -> 1');
  CheckEqual(Int64(0), Int64(RunCli(['--allow', 'exec', 'permission', 'rules'])),
    'permission rules with M11 allow -> 0');
  CheckEqual(Int64(0), Int64(RunCli(['--deny', 'net', 'permission', 'rules'])),
    'permission rules with M11 deny -> 0');
  CheckEqual(Int64(1), Int64(RunCli(['version', '--allow', 'exec'])),
    'allow still refused outside analyze/rules');
  CheckEqual(Int64(1), Int64(RunCli(['--format', 'json', 'permission', 'rules'])),
    'permission rules rejects --format (B174)');
end;

{ P2-9：jobs 只读面命令解析（list 单式进 ccJobsList，Rest 原样透传；
  裸词/坏子式 → 1，不进 RPC；与 breakpoint list 同 strict 族） }
procedure TestJobsCliParse;
var
  Cmd: TCliCommand;
  Rest: TCliStringArray;
  Mode: TCliSessionMode;
  Id: string;
begin
  Cmd := ccHelp;
  CheckEqual(Int64(0), Int64(
    ParseCliCommand(['jobs', 'list', '--session', 's'],
      Cmd, Rest, Mode, Id)), 'jobs list parses');
  CheckTrue(Cmd = ccJobsList, 'list cmd enum');
  CheckEqual(Int64(2), Int64(Length(Rest)), 'list rest passthrough');
  Cmd := ccHelp;
  CheckEqual(Int64(1), Int64(
    ParseCliCommand(['jobs'], Cmd, Rest, Mode, Id)),
    'bare jobs -> 1');
  CheckEqual(Int64(1), Int64(
    ParseCliCommand(['jobs', 'bogus'], Cmd, Rest, Mode, Id)),
    'jobs bogus -> 1');
end;

{ P2-9：jobs 只读面纯面（params 只送 sessionId，转义漂移客户端杜绝；
  渲染四列行 id/state/beat/recorded；坏形即 False 不编造行） }
procedure TestJobsListText;
var
  Doc: IJsonDocument;
  Txt: string;
begin
  Doc := JsonParse(JobsParamsJson('s"x'));
  CheckFalse(Doc.HasError, 'params json parses');
  CheckTrue(Doc.Root.ObjectGet('sessionId').AsStr.ToString = 's"x',
    'params session escaped');
  CheckTrue(JobsListToText(
    '{"jobs":[{"id":"job:1","state":"running","beat":3,"recorded":false},' +
    '{"id":"job:2","state":"done","beat":7,"recorded":true}]}', Txt),
    'good shape renders');
  CheckEqual('job:1  running  3  false' + #10 +
    'job:2  done  7  true' + #10, Txt, 'list rows');
  CheckTrue(JobsListToText('{"jobs":[]}', Txt) and (Txt = ''),
    'empty list renders empty');
  CheckFalse(JobsListToText('not json', Txt), 'bad json rejected');
  CheckFalse(JobsListToText('{}', Txt), 'missing array rejected');
  CheckFalse(JobsListToText('{"jobs":{}}', Txt), 'object rejected');
  CheckFalse(JobsListToText('{"jobs":[{"id":"job:1"}]}', Txt),
    'row missing fields rejected');
  CheckFalse(JobsListToText(
    '{"jobs":[{"id":"job:1","state":"running","beat":"3","recorded":false}]}',
    Txt), 'beat string rejected');
  CheckFalse(JobsListToText(
    '{"jobs":[{"id":"job:1","state":"running","beat":3,"recorded":"no"}]}',
    Txt), 'recorded string rejected');
end;

{ P2-9：jobs 只读面分发（用法错 → 1，不进 RPC；关口 TCP（127.0.0.1:1 恒拒）
  → 2；--format/--tools/--local/--provider/--output-last-message/-r 一律 → 1；
  域外旗 --id/--tool/--input/--disabled/--approve → 1） }
procedure TestJobsCliDispatch;
begin
  CheckEqual(Int64(1), Int64(RunCli(['jobs'])), 'bare -> 1');
  CheckEqual(Int64(1), Int64(RunCli(['jobs', 'bogus'])), 'bogus -> 1');
  CheckEqual(Int64(1), Int64(RunCli(['jobs', 'list'])), 'list empty -> 1');
  CheckEqual(Int64(1), Int64(RunCli(['jobs', 'list', '--session', 's',
    '--id', 'b'])), 'list rejects id -> 1');
  CheckEqual(Int64(1), Int64(RunCli(['jobs', 'list', '--session', 's',
    '--tool', 'R'])), 'list rejects tool -> 1');
  CheckEqual(Int64(1), Int64(RunCli(['jobs', 'list', '--session', 's',
    '--input', '{}'])), 'list rejects input -> 1');
  CheckEqual(Int64(1), Int64(RunCli(['jobs', 'list', '--session', 's',
    '--disabled'])), 'list rejects disabled -> 1');
  CheckEqual(Int64(1), Int64(RunCli(['jobs', 'list', '--session', 's',
    '--approve'])), 'list rejects approve -> 1');
  CheckEqual(Int64(1), Int64(RunCli(['jobs', 'list', '--session', 's',
    '--addr', '127.0.0.1'])), 'lone addr -> 1');
  CheckEqual(Int64(2), Int64(RunCli(['jobs', 'list', '--session', 's',
    '--addr', '127.0.0.1', '--port', '1'])), 'list closed tcp -> 2');
  CheckEqual(Int64(1), Int64(RunCli(['--format', 'json', 'jobs', 'list',
    '--session', 's', '--addr', '127.0.0.1', '--port', '1'])),
    'jobs rejects --format');
  CheckEqual(Int64(1), Int64(RunCli(['jobs', 'list', '--session', 's',
    '--tools'])), 'jobs rejects --tools');
  CheckEqual(Int64(1), Int64(RunCli(['jobs', 'list', '--session', 's',
    '--local'])), 'jobs rejects --local');
  CheckEqual(Int64(1), Int64(RunCli(['jobs', 'list', '--session', 's',
    '--provider', 'x'])), 'jobs rejects --provider');
  CheckEqual(Int64(1), Int64(RunCli(['jobs', 'list', '--session', 's',
    '--output-last-message'])), 'jobs rejects --output-last-message');
  CheckEqual(Int64(1), Int64(RunCli(['-r', 'x', 'jobs', 'list',
    '--session', 's'])), 'jobs rejects -r');
end;

{ P2-40：turn 取消面命令解析（cancel 单式进 ccTurnCancel，Rest 原样透传；
  裸词/坏子式 → 1，不进 RPC；与 jobs list 同 strict 族）。 }
procedure TestTurnCancelCliParse;
var
  Cmd: TCliCommand;
  Rest: TCliStringArray;
  Mode: TCliSessionMode;
  Id: string;
begin
  Cmd := ccHelp;
  CheckEqual(Int64(0), Int64(
    ParseCliCommand(['turn', 'cancel', '--session', 's'],
      Cmd, Rest, Mode, Id)), 'turn cancel parses');
  CheckTrue(Cmd = ccTurnCancel, 'cancel cmd enum');
  CheckEqual(Int64(2), Int64(Length(Rest)), 'cancel rest passthrough');
  Cmd := ccHelp;
  CheckEqual(Int64(1), Int64(
    ParseCliCommand(['turn'], Cmd, Rest, Mode, Id)),
    'bare turn -> 1');
  CheckEqual(Int64(1), Int64(
    ParseCliCommand(['turn', 'bogus'], Cmd, Rest, Mode, Id)),
    'turn bogus -> 1');
end;

{ P2-40：turn 取消 params 文单源（与 JobsParamsJson 逐字等值：只送
  sessionId；分叉即红——cancel 与 jobs 读形同键，见 P2-34 单源注）。 }
procedure TestTurnCancelParamsJson;
var
  Doc: IJsonDocument;
begin
  CheckEqual(TurnCancelParamsJson('s1'), JobsParamsJson('s1'),
    'cancel params equal jobs params');
  Doc := JsonParse(TurnCancelParamsJson('s"x'));
  CheckFalse(Doc.HasError, 'cancel params json parses');
  CheckTrue(Doc.Root.ObjectGet('sessionId').AsStr.ToString = 's"x',
    'cancel params session escaped');
end;

{ P2-40：turn 取消面分发（用法错 → 1，不进 RPC；关口 TCP（127.0.0.1:1 恒拒）
  → 2；--format/--tools/--local/--provider/--output-last-message/-r 一律 → 1；
  域外旗 --id/--tool/--input/--disabled/--approve → 1；与 jobs 同 strict 族）。 }
procedure TestTurnCancelCliDispatch;
begin
  CheckEqual(Int64(1), Int64(RunCli(['turn'])), 'bare -> 1');
  CheckEqual(Int64(1), Int64(RunCli(['turn', 'bogus'])), 'bogus -> 1');
  CheckEqual(Int64(1), Int64(RunCli(['turn', 'cancel'])), 'cancel empty -> 1');
  CheckEqual(Int64(1), Int64(RunCli(['turn', 'cancel', '--session', 's',
    '--id', 'b'])), 'cancel rejects id -> 1');
  CheckEqual(Int64(1), Int64(RunCli(['turn', 'cancel', '--session', 's',
    '--tool', 'R'])), 'cancel rejects tool -> 1');
  CheckEqual(Int64(1), Int64(RunCli(['turn', 'cancel', '--session', 's',
    '--input', '{}'])), 'cancel rejects input -> 1');
  CheckEqual(Int64(1), Int64(RunCli(['turn', 'cancel', '--session', 's',
    '--disabled'])), 'cancel rejects disabled -> 1');
  CheckEqual(Int64(1), Int64(RunCli(['turn', 'cancel', '--session', 's',
    '--approve'])), 'cancel rejects approve -> 1');
  CheckEqual(Int64(1), Int64(RunCli(['turn', 'cancel', '--session', 's',
    '--addr', '127.0.0.1'])), 'lone addr -> 1');
  CheckEqual(Int64(2), Int64(RunCli(['turn', 'cancel', '--session', 's',
    '--addr', '127.0.0.1', '--port', '1'])), 'cancel closed tcp -> 2');
  CheckEqual(Int64(1), Int64(RunCli(['--format', 'json', 'turn', 'cancel',
    '--session', 's', '--addr', '127.0.0.1', '--port', '1'])),
    'cancel rejects --format');
  CheckEqual(Int64(1), Int64(RunCli(['turn', 'cancel', '--session', 's',
    '--tools'])), 'cancel rejects --tools');
  CheckEqual(Int64(1), Int64(RunCli(['turn', 'cancel', '--session', 's',
    '--local'])), 'cancel rejects --local');
  CheckEqual(Int64(1), Int64(RunCli(['turn', 'cancel', '--session', 's',
    '--provider', 'x'])), 'cancel rejects --provider');
  CheckEqual(Int64(1), Int64(RunCli(['turn', 'cancel', '--session', 's',
    '--output-last-message'])), 'cancel rejects --output-last-message');
  CheckEqual(Int64(1), Int64(RunCli(['-r', 'x', 'turn', 'cancel',
    '--session', 's'])), 'cancel rejects -r');
end;

{ P3-bpcli：断点命令解析（set/clear/list/decide 四式进对应枚举，
  Rest 原样透传；裸词/坏子式 → 1，不进 RPC） }
procedure TestBreakpointCliParse;
var
  Cmd: TCliCommand;
  Rest: TCliStringArray;
  Mode: TCliSessionMode;
  Id: string;
begin
  Cmd := ccHelp;
  CheckEqual(Int64(0), Int64(
    ParseCliCommand(['breakpoint', 'set', '--session', 's', '--id', 'b',
      '--tool', 'Read', '--input', '{}'], Cmd, Rest, Mode, Id)),
    'breakpoint set parses');
  CheckTrue(Cmd = ccBreakpointSet, 'set cmd enum');
  CheckEqual(Int64(8), Int64(Length(Rest)), 'set rest passthrough');
  Cmd := ccHelp;
  CheckEqual(Int64(0), Int64(
    ParseCliCommand(['breakpoint', 'clear', '--session', 's', '--id', 'b'],
      Cmd, Rest, Mode, Id)), 'breakpoint clear parses');
  CheckTrue(Cmd = ccBreakpointClear, 'clear cmd enum');
  Cmd := ccHelp;
  CheckEqual(Int64(0), Int64(
    ParseCliCommand(['breakpoint', 'list', '--session', 's'],
      Cmd, Rest, Mode, Id)), 'breakpoint list parses');
  CheckTrue(Cmd = ccBreakpointList, 'list cmd enum');
  Cmd := ccHelp;
  CheckEqual(Int64(0), Int64(
    ParseCliCommand(['breakpoint', 'decide', '--session', 's', '--id', 'b',
      '--approve'], Cmd, Rest, Mode, Id)), 'breakpoint decide parses');
  CheckTrue(Cmd = ccBreakpointDecide, 'decide cmd enum');
  Cmd := ccHelp;
  CheckEqual(Int64(1), Int64(
    ParseCliCommand(['breakpoint'], Cmd, Rest, Mode, Id)),
    'bare breakpoint -> 1');
  CheckEqual(Int64(1), Int64(
    ParseCliCommand(['breakpoint', 'bogus'], Cmd, Rest, Mode, Id)),
    'breakpoint bogus -> 1');
end;

{ P3-bpcli：断点旗标纯解析（子命令定必需集；互斥/域外/重复/空值/未知/
  落单 addr-port 一律 False；decide 恰需 approve^deny 其一） }
procedure TestBreakpointOptionsParse;
var
  Sess, Bid, Tool, Input, Addr, Err: string;
  Dis: Boolean;
  Appr: Integer;
  Port: UInt16;
  HasTcp: Boolean;
begin
  CheckTrue(ParseBreakpointOptions('set',
    ['--session', 's', '--id', 'b', '--tool', 'Read', '--input', '{}'],
    Sess, Bid, Tool, Input, Dis, Appr, Addr, Port, HasTcp, Err),
    'set full ok: ' + Err);
  CheckTrue((Sess = 's') and (Bid = 'b') and (Tool = 'Read') and
    (Input = '{}') and (not Dis) and (Appr = -1) and (not HasTcp),
    'set fields');
  CheckTrue(ParseBreakpointOptions('set',
    ['--session', 's', '--id', 'b', '--tool', 'Read', '--input', '{}',
     '--disabled'],
    Sess, Bid, Tool, Input, Dis, Appr, Addr, Port, HasTcp, Err),
    'set disabled ok: ' + Err);
  CheckTrue(Dis, 'set disabled flag');
  { P2-19：set 缺 --input 即名键（server P2-18 同形；params 文缺 input 键）。 }
  CheckTrue(ParseBreakpointOptions('set',
    ['--session', 's', '--id', 'b', '--tool', 'Read'],
    Sess, Bid, Tool, Input, Dis, Appr, Addr, Port, HasTcp, Err),
    'set name-key ok: ' + Err);
  CheckTrue((Input = '') and (Tool = 'Read'), 'set name-key fields');
  CheckTrue(ParseBreakpointOptions('clear', ['--session', 's', '--id', 'b'],
    Sess, Bid, Tool, Input, Dis, Appr, Addr, Port, HasTcp, Err),
    'clear ok: ' + Err);
  CheckTrue(ParseBreakpointOptions('list', ['--session', 's'],
    Sess, Bid, Tool, Input, Dis, Appr, Addr, Port, HasTcp, Err),
    'list ok: ' + Err);
  CheckTrue(ParseBreakpointOptions('decide',
    ['--session', 's', '--id', 'b', '--approve'],
    Sess, Bid, Tool, Input, Dis, Appr, Addr, Port, HasTcp, Err),
    'decide approve ok: ' + Err);
  CheckTrue(Appr = 1, 'decide approve value');
  CheckTrue(ParseBreakpointOptions('decide',
    ['--session', 's', '--id', 'b', '--deny'],
    Sess, Bid, Tool, Input, Dis, Appr, Addr, Port, HasTcp, Err),
    'decide deny ok: ' + Err);
  CheckTrue(Appr = 0, 'decide deny value');
  CheckTrue(ParseBreakpointOptions('list',
    ['--session', 's', '--addr', '10.0.0.2', '--port', '99'],
    Sess, Bid, Tool, Input, Dis, Appr, Addr, Port, HasTcp, Err),
    'tcp pair ok: ' + Err);
  CheckTrue(HasTcp and (Addr = '10.0.0.2') and (Port = 99), 'tcp fields');
  CheckFalse(ParseBreakpointOptions('set', ['--session', 's'],
    Sess, Bid, Tool, Input, Dis, Appr, Addr, Port, HasTcp, Err),
    'set missing id/tool rejected');
  CheckFalse(ParseBreakpointOptions('set', ['--session', 's', '--id', 'b'],
    Sess, Bid, Tool, Input, Dis, Appr, Addr, Port, HasTcp, Err),
    'set missing tool rejected');
  CheckFalse(ParseBreakpointOptions('set',
    ['--session', 's', '--id', 'b', '--tool', 'R', '--input', '{}',
     '--approve'],
    Sess, Bid, Tool, Input, Dis, Appr, Addr, Port, HasTcp, Err),
    'set rejects approve');
  CheckFalse(ParseBreakpointOptions('clear', ['--session', 's', '--id', 'b',
      '--tool', 'R'],
    Sess, Bid, Tool, Input, Dis, Appr, Addr, Port, HasTcp, Err),
    'clear rejects tool');
  CheckFalse(ParseBreakpointOptions('list', ['--session', 's', '--id', 'b'],
    Sess, Bid, Tool, Input, Dis, Appr, Addr, Port, HasTcp, Err),
    'list rejects id');
  CheckFalse(ParseBreakpointOptions('decide', ['--session', 's', '--id', 'b'],
    Sess, Bid, Tool, Input, Dis, Appr, Addr, Port, HasTcp, Err),
    'decide needs approve/deny');
  CheckFalse(ParseBreakpointOptions('decide',
    ['--session', 's', '--id', 'b', '--approve', '--deny'],
    Sess, Bid, Tool, Input, Dis, Appr, Addr, Port, HasTcp, Err),
    'decide mutex approve/deny');
  CheckFalse(ParseBreakpointOptions('decide',
    ['--session', 's', '--id', 'b', '--approve', '--disabled'],
    Sess, Bid, Tool, Input, Dis, Appr, Addr, Port, HasTcp, Err),
    'decide rejects disabled');
  CheckFalse(ParseBreakpointOptions('list', ['--session', 's', '--session', 't'],
    Sess, Bid, Tool, Input, Dis, Appr, Addr, Port, HasTcp, Err),
    'duplicate session rejected');
  CheckFalse(ParseBreakpointOptions('list', ['--session', ''],
    Sess, Bid, Tool, Input, Dis, Appr, Addr, Port, HasTcp, Err),
    'empty session rejected');
  CheckFalse(ParseBreakpointOptions('list', ['--session', 's', '--bogus'],
    Sess, Bid, Tool, Input, Dis, Appr, Addr, Port, HasTcp, Err),
    'unknown flag rejected');
  CheckFalse(ParseBreakpointOptions('list', ['--session', 's', '--addr', 'h'],
    Sess, Bid, Tool, Input, Dis, Appr, Addr, Port, HasTcp, Err),
    'lone addr rejected');
  CheckFalse(ParseBreakpointOptions('list', ['--session', 's', '--port', '1'],
    Sess, Bid, Tool, Input, Dis, Appr, Addr, Port, HasTcp, Err),
    'lone port rejected');
  CheckFalse(ParseBreakpointOptions('list', ['--session', 's', '--addr', 'h',
      '--port', '0'],
    Sess, Bid, Tool, Input, Dis, Appr, Addr, Port, HasTcp, Err),
    'port 0 rejected');
  CheckFalse(ParseBreakpointOptions('list', [],
    Sess, Bid, Tool, Input, Dis, Appr, Addr, Port, HasTcp, Err),
    'missing session rejected');
end;

{ P2-134：重复旗标前缀单源直测（纯函数，SkipRelayFlag + TakeRelayValue +
  breakpoint TakeValue/TakeSwitch 四腿生产同调：纯函数同参确定 +
  字面全串钉住 + 真路重复腿等值；改词即四处生产 + 本腿同红） }
procedure TestCliDuplicateTextSingleSource;
var
  Sess, Bid, Tool, Input, Addr, Err: string;
  Dis: Boolean;
  Appr: Integer;
  Port: UInt16;
  HasTcp: Boolean;
  HUrl, HTicket, HTenant, RErr: string;
  DAddr: string;
  DPort: UInt16;
  DHasTcp: Boolean;
  DUds, DErr: string;
begin
  CheckEqual(CliDuplicateText('--session'), CliDuplicateText('--session'),
    'duplicate wrapper deterministic');
  CheckEqual('duplicate --session', CliDuplicateText('--session'),
    'duplicate session leg pinned');
  CheckEqual('duplicate --hub-url', CliDuplicateText('--hub-url'),
    'duplicate hub-url leg pinned');
  CheckFalse(ParseBreakpointOptions('list', ['--session', 's', '--session', 't'],
    Sess, Bid, Tool, Input, Dis, Appr, Addr, Port, HasTcp, Err),
    'duplicate session rejected');
  CheckEqual(CliDuplicateText('--session'), Err,
    'true-path breakpoint TakeValue leg equal');
  CheckFalse(ParseRelayOutboundOptions(['--hub-url', 'a', '--hub-url', 'b'],
    HUrl, HTicket, HTenant, RErr), 'duplicate hub-url rejected');
  CheckEqual(CliDuplicateText('--hub-url'), RErr,
    'true-path TakeRelayValue leg equal');
  CheckFalse(ParseServerDaemonOptions(['--hub-url', 'a', '--hub-url', 'b'],
    DAddr, DPort, DUds, DHasTcp, DErr), 'duplicate hub-url rejected');
  CheckEqual(CliDuplicateText('--hub-url'), DErr,
    'true-path SkipRelayFlag leg equal');
end;

{ R711：全局旗标六腿收敛 CliDuplicateText（RunCli 全局循环 --local/--format/
  --profile/--sandbox/--provider/--config 六处手写，改词须六改；
  纯面全串钉住；RunCli 写 StdErr 故真路只钉退出码 1（既有 TestCliLocalFlag 腿），
  本腿钉纯面；改前缀即六腿同红）。 }
procedure TestCliDuplicateGlobalsSingleSource;
begin
  CheckEqual('duplicate --local', CliDuplicateText('--local'), 'global --local leg pinned');
  CheckEqual('duplicate --format', CliDuplicateText('--format'), 'global --format leg pinned');
  CheckEqual('duplicate --profile', CliDuplicateText('--profile'), 'global --profile leg pinned');
  CheckEqual('duplicate --sandbox', CliDuplicateText('--sandbox'), 'global --sandbox leg pinned');
  CheckEqual('duplicate --provider', CliDuplicateText('--provider'), 'global --provider leg pinned');
  CheckEqual('duplicate --config', CliDuplicateText('--config'), 'global --config leg pinned');
end;

{ P2-143：重复直写单源直测（十四直写腿收敛 CliDuplicateText：
  Daemon addr/port/uds 三腿 + Export session/out 双腿 +
  Endpoint addr/port 双腿 + Tui uds/addr/port 三腿 +
  StateTcp session/addr/port 三腿 + Breakpoint port 一腿；
  纯函数确定 + 字面全串钉住 + 真路十四腿等值；改词即十四处生产 + 本腿同红） }
procedure TestCliDuplicateDirectSingleSource;
var
  DAddr, DUds, DErr: string;
  DPort: UInt16;
  DHasTcp: Boolean;
  XSession, XOut, XErr: string;
  XSan, XLink: Boolean;
  EAddr, EErr: string;
  EPort: UInt16;
  EHasTcp: Boolean;
  TUds, TAddr, TErr: string;
  TPort: UInt16;
  THasTcp: Boolean;
  SSession, SAddr, SErr: string;
  SPort: UInt16;
  SHasTcp: Boolean;
  BSess, BId, BTool, BInput, BAddr, BErr: string;
  BDis: Boolean;
  BAppr: Integer;
  BPort: UInt16;
  BHasTcp: Boolean;
begin
  CheckEqual(CliDuplicateText('--addr'), CliDuplicateText('--addr'),
    'duplicate-direct wrapper deterministic');
  CheckEqual('duplicate --addr', CliDuplicateText('--addr'),
    'duplicate-direct addr pinned');
  CheckEqual('duplicate --port', CliDuplicateText('--port'),
    'duplicate-direct port pinned');
  CheckEqual('duplicate --uds', CliDuplicateText('--uds'),
    'duplicate-direct uds pinned');
  CheckEqual('duplicate --session', CliDuplicateText('--session'),
    'duplicate-direct session pinned');
  CheckEqual('duplicate --out', CliDuplicateText('--out'),
    'duplicate-direct out pinned');
  CheckFalse(ParseServerDaemonOptions(['--addr', 'a', '--addr', 'b'],
    DAddr, DPort, DUds, DHasTcp, DErr), 'daemon dup addr rejected');
  CheckEqual(CliDuplicateText('--addr'), DErr,
    'true-path daemon dup addr equal');
  CheckFalse(ParseServerDaemonOptions(['--port', '1', '--port', '2'],
    DAddr, DPort, DUds, DHasTcp, DErr), 'daemon dup port rejected');
  CheckEqual(CliDuplicateText('--port'), DErr,
    'true-path daemon dup port equal');
  CheckFalse(ParseServerDaemonOptions(['--uds', 'a', '--uds', 'b'],
    DAddr, DPort, DUds, DHasTcp, DErr), 'daemon dup uds rejected');
  CheckEqual(CliDuplicateText('--uds'), DErr,
    'true-path daemon dup uds equal');
  CheckFalse(ParseExportOptions(['--session', 'a', '--session', 'b'],
    XSession, XOut, XSan, XLink, XErr), 'export dup session rejected');
  CheckEqual(CliDuplicateText('--session'), XErr,
    'true-path export dup session equal');
  CheckFalse(ParseExportOptions(['--session', 's', '--out', 'a', '--out', 'b'],
    XSession, XOut, XSan, XLink, XErr), 'export dup out rejected');
  CheckEqual(CliDuplicateText('--out'), XErr,
    'true-path export dup out equal');
  CheckFalse(ParseTcpEndpointOptions(['--addr', 'a', '--addr', 'b', '--port', '1'],
    EAddr, EPort, EHasTcp, EErr), 'endpoint dup addr rejected');
  CheckEqual(CliDuplicateText('--addr'), EErr,
    'true-path endpoint dup addr equal');
  CheckFalse(ParseTcpEndpointOptions(['--addr', 'a', '--port', '1', '--port', '2'],
    EAddr, EPort, EHasTcp, EErr), 'endpoint dup port rejected');
  CheckEqual(CliDuplicateText('--port'), EErr,
    'true-path endpoint dup port equal');
  CheckFalse(ParseTuiOptions(['--uds', 'a', '--uds', 'b'],
    TUds, TAddr, TPort, THasTcp, TErr), 'tui dup uds rejected');
  CheckEqual(CliDuplicateText('--uds'), TErr,
    'true-path tui dup uds equal');
  CheckFalse(ParseTuiOptions(['--addr', 'a', '--addr', 'b', '--port', '1'],
    TUds, TAddr, TPort, THasTcp, TErr), 'tui dup addr rejected');
  CheckEqual(CliDuplicateText('--addr'), TErr,
    'true-path tui dup addr equal');
  CheckFalse(ParseTuiOptions(['--addr', 'a', '--port', '1', '--port', '2'],
    TUds, TAddr, TPort, THasTcp, TErr), 'tui dup port rejected');
  CheckEqual(CliDuplicateText('--port'), TErr,
    'true-path tui dup port equal');
  CheckFalse(ParseStateOptionsTcp(['--session', 'a', '--session', 'b'],
    SSession, SAddr, SPort, SHasTcp, SErr), 'statetcp dup session rejected');
  CheckEqual(CliDuplicateText('--session'), SErr,
    'true-path statetcp dup session equal');
  CheckFalse(ParseStateOptionsTcp(['--session', 's', '--addr', 'a', '--addr', 'b'],
    SSession, SAddr, SPort, SHasTcp, SErr), 'statetcp dup addr rejected');
  CheckEqual(CliDuplicateText('--addr'), SErr,
    'true-path statetcp dup addr equal');
  CheckFalse(ParseStateOptionsTcp(['--session', 's', '--addr', 'a', '--port', '1', '--port', '2'],
    SSession, SAddr, SPort, SHasTcp, SErr), 'statetcp dup port rejected');
  CheckEqual(CliDuplicateText('--port'), SErr,
    'true-path statetcp dup port equal');
  CheckFalse(ParseBreakpointOptions('list', ['--port', '1', '--port', '2'],
    BSess, BId, BTool, BInput, BDis, BAppr, BAddr, BPort, BHasTcp, BErr),
    'breakpoint dup port rejected');
  CheckEqual(CliDuplicateText('--port'), BErr,
    'true-path breakpoint dup port equal');
end;

{ P2-135：取值后缀单源直测（双纯函数，SkipRelayFlag + TakeRelayValue +
  breakpoint TakeValue 六腿生产同调：纯函数同参确定 + 字面全串双钉住 +
  真路缺值/空值双腿等值；改词即六处生产 + 本腿同红） }
procedure TestCliRequiresTextSingleSource;
var
  Sess, Bid, Tool, Input, Addr, Err: string;
  Dis: Boolean;
  Appr: Integer;
  Port: UInt16;
  HasTcp: Boolean;
  HUrl, HTicket, HTenant, RErr: string;
begin
  CheckEqual(CliRequiresValueText('--hub-url'), CliRequiresValueText('--hub-url'),
    'requires-value wrapper deterministic');
  CheckEqual('--hub-url requires a value', CliRequiresValueText('--hub-url'),
    'requires-value leg pinned');
  CheckEqual('--session requires a non-empty value',
    CliRequiresNonEmptyText('--session'), 'requires-nonempty leg pinned');
  CheckFalse(ParseRelayOutboundOptions(['--hub-url'],
    HUrl, HTicket, HTenant, RErr), 'missing hub-url value rejected');
  CheckEqual(CliRequiresValueText('--hub-url'), RErr,
    'true-path TakeRelayValue missing leg equal');
  CheckFalse(ParseRelayOutboundOptions(['--hub-url', ''],
    HUrl, HTicket, HTenant, RErr), 'empty hub-url value rejected');
  CheckEqual(CliRequiresNonEmptyText('--hub-url'), RErr,
    'true-path TakeRelayValue empty leg equal');
  CheckFalse(ParseBreakpointOptions('list', ['--session'],
    Sess, Bid, Tool, Input, Dis, Appr, Addr, Port, HasTcp, Err),
    'missing session value rejected');
  CheckEqual(CliRequiresValueText('--session'), Err,
    'true-path TakeValue missing leg equal');
  CheckFalse(ParseBreakpointOptions('list', ['--session', ''],
    Sess, Bid, Tool, Input, Dis, Appr, Addr, Port, HasTcp, Err),
    'empty session value rejected');
  CheckEqual(CliRequiresNonEmptyText('--session'), Err,
    'true-path TakeValue empty leg equal');
end;

{ P2-144：取值直写单源直测（十九直写腿收敛双纯函数：
  Daemon addr/port 缺值 + addr 空值三腿 + Export session/out 缺值/空值四腿 +
  Endpoint addr/port 缺值 + addr 空值三腿 + Tui addr/port 缺值 + addr 空值三腿 +
  StateTcp session/addr/port 缺值 + session/addr 空值五腿 + Breakpoint port 缺值一腿；
  纯函数确定 + 字面全串钉住 + 真路十九腿等值；改词即十九处生产 + 本腿同红） }
procedure TestCliRequiresDirectSingleSource;
var
  DAddr, DUds, DErr: string;
  DPort: UInt16;
  DHasTcp: Boolean;
  XSession, XOut, XErr: string;
  XSan, XLink: Boolean;
  EAddr, EErr: string;
  EPort: UInt16;
  EHasTcp: Boolean;
  TUds, TAddr, TErr: string;
  TPort: UInt16;
  THasTcp: Boolean;
  SSession, SAddr, SErr: string;
  SPort: UInt16;
  SHasTcp: Boolean;
  BSess, BId, BTool, BInput, BAddr, BErr: string;
  BDis: Boolean;
  BAppr: Integer;
  BPort: UInt16;
  BHasTcp: Boolean;
begin
  CheckEqual(CliRequiresValueText('--addr'), CliRequiresValueText('--addr'),
    'requires-direct wrapper deterministic');
  CheckEqual('--addr requires a value', CliRequiresValueText('--addr'),
    'requires-direct value pinned');
  CheckEqual('--addr requires a non-empty value', CliRequiresNonEmptyText('--addr'),
    'requires-direct nonempty pinned');
  CheckEqual('--port requires a value', CliRequiresValueText('--port'),
    'requires-direct port pinned');
  CheckEqual('--session requires a value', CliRequiresValueText('--session'),
    'requires-direct session pinned');
  CheckEqual('--out requires a value', CliRequiresValueText('--out'),
    'requires-direct out pinned');
  CheckFalse(ParseServerDaemonOptions(['--addr'],
    DAddr, DPort, DUds, DHasTcp, DErr), 'daemon missing addr rejected');
  CheckEqual(CliRequiresValueText('--addr'), DErr,
    'true-path daemon missing addr equal');
  CheckFalse(ParseServerDaemonOptions(['--addr', ''],
    DAddr, DPort, DUds, DHasTcp, DErr), 'daemon empty addr rejected');
  CheckEqual(CliRequiresNonEmptyText('--addr'), DErr,
    'true-path daemon empty addr equal');
  CheckFalse(ParseServerDaemonOptions(['--port'],
    DAddr, DPort, DUds, DHasTcp, DErr), 'daemon missing port rejected');
  CheckEqual(CliRequiresValueText('--port'), DErr,
    'true-path daemon missing port equal');
  CheckFalse(ParseExportOptions(['--session'],
    XSession, XOut, XSan, XLink, XErr), 'export missing session rejected');
  CheckEqual(CliRequiresValueText('--session'), XErr,
    'true-path export missing session equal');
  CheckFalse(ParseExportOptions(['--session', ''],
    XSession, XOut, XSan, XLink, XErr), 'export empty session rejected');
  CheckEqual(CliRequiresNonEmptyText('--session'), XErr,
    'true-path export empty session equal');
  CheckFalse(ParseExportOptions(['--session', 's', '--out'],
    XSession, XOut, XSan, XLink, XErr), 'export missing out rejected');
  CheckEqual(CliRequiresValueText('--out'), XErr,
    'true-path export missing out equal');
  CheckFalse(ParseExportOptions(['--session', 's', '--out', ''],
    XSession, XOut, XSan, XLink, XErr), 'export empty out rejected');
  CheckEqual(CliRequiresNonEmptyText('--out'), XErr,
    'true-path export empty out equal');
  CheckFalse(ParseTcpEndpointOptions(['--addr'],
    EAddr, EPort, EHasTcp, EErr), 'endpoint missing addr rejected');
  CheckEqual(CliRequiresValueText('--addr'), EErr,
    'true-path endpoint missing addr equal');
  CheckFalse(ParseTcpEndpointOptions(['--addr', '', '--port', '1'],
    EAddr, EPort, EHasTcp, EErr), 'endpoint empty addr rejected');
  CheckEqual(CliRequiresNonEmptyText('--addr'), EErr,
    'true-path endpoint empty addr equal');
  CheckFalse(ParseTcpEndpointOptions(['--addr', 'a', '--port'],
    EAddr, EPort, EHasTcp, EErr), 'endpoint missing port rejected');
  CheckEqual(CliRequiresValueText('--port'), EErr,
    'true-path endpoint missing port equal');
  CheckFalse(ParseTuiOptions(['--addr'],
    TUds, TAddr, TPort, THasTcp, TErr), 'tui missing addr rejected');
  CheckEqual(CliRequiresValueText('--addr'), TErr,
    'true-path tui missing addr equal');
  CheckFalse(ParseTuiOptions(['--addr', '', '--port', '1'],
    TUds, TAddr, TPort, THasTcp, TErr), 'tui empty addr rejected');
  CheckEqual(CliRequiresNonEmptyText('--addr'), TErr,
    'true-path tui empty addr equal');
  CheckFalse(ParseTuiOptions(['--addr', 'a', '--port'],
    TUds, TAddr, TPort, THasTcp, TErr), 'tui missing port rejected');
  CheckEqual(CliRequiresValueText('--port'), TErr,
    'true-path tui missing port equal');
  CheckFalse(ParseStateOptionsTcp(['--session'],
    SSession, SAddr, SPort, SHasTcp, SErr), 'statetcp missing session rejected');
  CheckEqual(CliRequiresValueText('--session'), SErr,
    'true-path statetcp missing session equal');
  CheckFalse(ParseStateOptionsTcp(['--session', ''],
    SSession, SAddr, SPort, SHasTcp, SErr), 'statetcp empty session rejected');
  CheckEqual(CliRequiresNonEmptyText('--session'), SErr,
    'true-path statetcp empty session equal');
  CheckFalse(ParseStateOptionsTcp(['--session', 's', '--addr'],
    SSession, SAddr, SPort, SHasTcp, SErr), 'statetcp missing addr rejected');
  CheckEqual(CliRequiresValueText('--addr'), SErr,
    'true-path statetcp missing addr equal');
  CheckFalse(ParseStateOptionsTcp(['--session', 's', '--addr', ''],
    SSession, SAddr, SPort, SHasTcp, SErr), 'statetcp empty addr rejected');
  CheckEqual(CliRequiresNonEmptyText('--addr'), SErr,
    'true-path statetcp empty addr equal');
  CheckFalse(ParseStateOptionsTcp(['--session', 's', '--addr', 'a', '--port'],
    SSession, SAddr, SPort, SHasTcp, SErr), 'statetcp missing port rejected');
  CheckEqual(CliRequiresValueText('--port'), SErr,
    'true-path statetcp missing port equal');
  CheckFalse(ParseBreakpointOptions('list', ['--port'],
    BSess, BId, BTool, BInput, BDis, BAppr, BAddr, BPort, BHasTcp, BErr),
    'breakpoint missing port rejected');
  CheckEqual(CliRequiresValueText('--port'), BErr,
    'true-path breakpoint missing port equal');
end;

{ P2-145：会话必需单源直测（纯函数，Export + StateTcp + Breakpoint 三腿
  生产同调：纯函数确定 + 字面全串钉住 + 真路三腿等值；
  改词即三处生产 + 本腿同红） }
procedure TestCliSessionRequiredSingleSource;
var
  XSession, XOut, XErr: string;
  XSan, XLink: Boolean;
  SSession, SAddr, SErr: string;
  SPort: UInt16;
  SHasTcp: Boolean;
  BSess, BId, BTool, BInput, BAddr, BErr: string;
  BDis: Boolean;
  BAppr: Integer;
  BPort: UInt16;
  BHasTcp: Boolean;
begin
  CheckEqual(CliSessionRequiredText, CliSessionRequiredText,
    'session-required wrapper deterministic');
  CheckEqual('--session is required', CliSessionRequiredText,
    'session-required leg pinned');
  CheckFalse(ParseExportOptions([],
    XSession, XOut, XSan, XLink, XErr), 'export missing session rejected');
  CheckEqual(CliSessionRequiredText, XErr,
    'true-path export session-required equal');
  CheckFalse(ParseStateOptionsTcp([],
    SSession, SAddr, SPort, SHasTcp, SErr), 'statetcp missing session rejected');
  CheckEqual(CliSessionRequiredText, SErr,
    'true-path statetcp session-required equal');
  CheckFalse(ParseBreakpointOptions('list', [],
    BSess, BId, BTool, BInput, BDis, BAppr, BAddr, BPort, BHasTcp, BErr),
    'breakpoint missing session rejected');
  CheckEqual(CliSessionRequiredText, BErr,
    'true-path breakpoint session-required equal');
end;

{ P2-146：断点必需双腿单源直测（双纯函数，ParseBreakpointOptions
  `--id is required` 一腿 + `--tool is required` 一腿生产同调：
  纯函数确定 + 字面全串双钉住 + 真路双腿等值；
  改词即双处生产 + 本腿同红） }
procedure TestCliBreakpointRequiredSingleSource;
var
  BSess, BId, BTool, BInput, BAddr, BErr: string;
  BDis: Boolean;
  BAppr: Integer;
  BPort: UInt16;
  BHasTcp: Boolean;
begin
  CheckEqual(CliIdRequiredText, CliIdRequiredText,
    'bp-required wrapper deterministic');
  CheckEqual('--id is required', CliIdRequiredText,
    'bp-id leg pinned');
  CheckEqual('--tool is required', CliToolRequiredText,
    'bp-tool leg pinned');
  CheckFalse(ParseBreakpointOptions('set', [],
    BSess, BId, BTool, BInput, BDis, BAppr, BAddr, BPort, BHasTcp, BErr),
    'breakpoint set missing session rejected');
  CheckEqual(CliSessionRequiredText, BErr,
    'set missing session stays session-required');
  CheckFalse(ParseBreakpointOptions('clear', ['--session', 's'],
    BSess, BId, BTool, BInput, BDis, BAppr, BAddr, BPort, BHasTcp, BErr),
    'breakpoint clear missing id rejected');
  CheckEqual(CliIdRequiredText, BErr,
    'true-path breakpoint id-required equal');
  CheckFalse(ParseBreakpointOptions('set', ['--session', 's', '--id', 'b'],
    BSess, BId, BTool, BInput, BDis, BAppr, BAddr, BPort, BHasTcp, BErr),
    'breakpoint set missing tool rejected');
  CheckEqual(CliToolRequiredText, BErr,
    'true-path breakpoint tool-required equal');
end;

{ P2-147：互斥对双腿单源直测（双纯函数，ParseExportOptions sanitize/raw 一腿 +
  ParseBreakpointOptions approve/deny 一腿生产同调：纯函数确定 +
  字面全串双钉住 + 真路双腿等值；改词即双处生产 + 本腿同红） }
procedure TestCliMutexPairSingleSource;
var
  XSession, XOut, XErr: string;
  XSan, XLink: Boolean;
  BSess, BId, BTool, BInput, BAddr, BErr: string;
  BDis: Boolean;
  BAppr: Integer;
  BPort: UInt16;
  BHasTcp: Boolean;
begin
  CheckEqual(CliSanitizeRawMutexText, CliSanitizeRawMutexText,
    'mutex-pair wrapper deterministic');
  CheckEqual('--sanitize and --raw are mutually exclusive', CliSanitizeRawMutexText,
    'sanitize-raw leg pinned');
  CheckEqual('--approve and --deny are mutually exclusive', CliApproveDenyMutexText,
    'approve-deny leg pinned');
  CheckFalse(ParseExportOptions(['--session', 's', '--sanitize', '--raw'],
    XSession, XOut, XSan, XLink, XErr), 'export mutex rejected');
  CheckEqual(CliSanitizeRawMutexText, XErr,
    'true-path export mutex equal');
  CheckFalse(ParseBreakpointOptions('decide', ['--session', 's', '--id', 'b', '--approve', '--deny'],
    BSess, BId, BTool, BInput, BDis, BAppr, BAddr, BPort, BHasTcp, BErr),
    'breakpoint mutex rejected');
  CheckEqual(CliApproveDenyMutexText, BErr,
    'true-path breakpoint mutex equal');
end;

{ R703：export 开关重复三腿单源直测（ParseExportOptions --sanitize/--raw/--share-link
  重复即 False + CliDuplicateText 同词；纯面直测零 IO；改词即三处生产 + 本腿同红） }
procedure TestCliExportSwitchDuplicateSingleSource;
var
  XSession, XOut, XErr: string;
  XSan, XLink: Boolean;
begin
  CheckFalse(ParseExportOptions(['--session', 's', '--sanitize', '--sanitize'],
    XSession, XOut, XSan, XLink, XErr), 'export dup sanitize rejected');
  CheckEqual(CliDuplicateText('--sanitize'), XErr,
    'true-path export dup sanitize equal');
  CheckFalse(ParseExportOptions(['--session', 's', '--raw', '--raw'],
    XSession, XOut, XSan, XLink, XErr), 'export dup raw rejected');
  CheckEqual(CliDuplicateText('--raw'), XErr,
    'true-path export dup raw equal');
  CheckFalse(ParseExportOptions(['--session', 's', '--share-link', '--share-link'],
    XSession, XOut, XSan, XLink, XErr), 'export dup share-link rejected');
  CheckEqual(CliDuplicateText('--share-link'), XErr,
    'true-path export dup share-link equal');
end;

{ P2-148：域内有效性五腿单源直测（五纯函数，ParseBreakpointOptions
  decide/set 域内五腿生产同调：纯函数确定 + 字面全串五钉住 +
  真路五腿等值；改词即五处生产 + 本腿同红） }
procedure TestCliDomainValiditySingleSource;
var
  BSess, BId, BTool, BInput, BAddr, BErr: string;
  BDis: Boolean;
  BAppr: Integer;
  BPort: UInt16;
  BHasTcp: Boolean;
begin
  CheckEqual(CliApproveDenyOnlyDecideText, CliApproveDenyOnlyDecideText,
    'domain-validity wrapper deterministic');
  CheckEqual('--approve/--deny is only valid with decide', CliApproveDenyOnlyDecideText,
    'approve-decide-only pinned');
  CheckEqual('--tool/--input/--disabled/--approve/--deny is only valid with set/decide', CliToolSetDecideOnlyText,
    'tool-set-decide-only pinned');
  CheckEqual('--id is only valid with set/clear/decide', CliIdSetClearDecideOnlyText,
    'id-set-clear-decide pinned');
  CheckEqual('--tool/--input/--disabled is only valid with set', CliToolSetOnlyText,
    'tool-set-only pinned');
  CheckEqual('--approve or --deny is required', CliApproveOrDenyRequiredText,
    'approve-or-deny pinned');
  CheckFalse(ParseBreakpointOptions('set', ['--session', 's', '--id', 'b', '--tool', 't', '--approve'],
    BSess, BId, BTool, BInput, BDis, BAppr, BAddr, BPort, BHasTcp, BErr),
    'set approve rejected');
  CheckEqual(CliApproveDenyOnlyDecideText, BErr,
    'true-path approve-decide-only equal');
  CheckFalse(ParseBreakpointOptions('clear', ['--session', 's', '--id', 'b', '--tool', 't'],
    BSess, BId, BTool, BInput, BDis, BAppr, BAddr, BPort, BHasTcp, BErr),
    'clear tool rejected');
  CheckEqual(CliToolSetDecideOnlyText, BErr,
    'true-path tool-set-decide-only equal');
  CheckFalse(ParseBreakpointOptions('list', ['--session', 's', '--id', 'b'],
    BSess, BId, BTool, BInput, BDis, BAppr, BAddr, BPort, BHasTcp, BErr),
    'list id rejected');
  CheckEqual(CliIdSetClearDecideOnlyText, BErr,
    'true-path id-set-clear-decide equal');
  CheckFalse(ParseBreakpointOptions('decide', ['--session', 's', '--id', 'b', '--tool', 't', '--approve'],
    BSess, BId, BTool, BInput, BDis, BAppr, BAddr, BPort, BHasTcp, BErr),
    'decide tool rejected');
  CheckEqual(CliToolSetOnlyText, BErr,
    'true-path tool-set-only equal');
  CheckFalse(ParseBreakpointOptions('decide', ['--session', 's', '--id', 'b'],
    BSess, BId, BTool, BInput, BDis, BAppr, BAddr, BPort, BHasTcp, BErr),
    'decide missing approve rejected');
  CheckEqual(CliApproveOrDenyRequiredText, BErr,
    'true-path approve-or-deny equal');
end;

{ P2-149：daemon 裸端口非法单件单源直测（纯函数，ParseServerDaemonOptions
  daemon 裸形一腿生产同调：纯函数确定 + 字面全串钉住 +
  真路一腿等值；改词即一处生产 + 本腿同红；P2-139 带后缀形分属它文不动） }
procedure TestCliDaemonPortInvalidSingleSource;
var
  DAddr, DUds, DErr: string;
  DPort: UInt16;
  DHasTcp: Boolean;
begin
  CheckEqual(CliDaemonPortInvalidText, CliDaemonPortInvalidText,
    'daemon-port-invalid wrapper deterministic');
  CheckEqual('--port invalid', CliDaemonPortInvalidText,
    'daemon-port-invalid leg pinned');
  CheckFalse(ParseServerDaemonOptions(['--port', 'abc'],
    DAddr, DPort, DUds, DHasTcp, DErr), 'daemon bad port rejected');
  CheckEqual(CliDaemonPortInvalidText, DErr,
    'true-path daemon port leg equal');
end;

{ P2-136：未知项前缀单源直测（三纯函数，daemon unknown option 一腿 +
  breakpoint subcommand/flag 双腿生产同调：纯函数同参确定 +
  字面全串三钉住 + 真路三腿等值；改词即三处生产 + 本腿同红） }
procedure TestCliUnknownTextSingleSource;
var
  Sess, Bid, Tool, Input, Addr, Err: string;
  Dis: Boolean;
  Appr: Integer;
  Port: UInt16;
  HasTcp: Boolean;
  DAddr: string;
  DPort: UInt16;
  DHasTcp: Boolean;
  DUds, DErr: string;
begin
  CheckEqual(CliUnknownOptionText('--bogus'), CliUnknownOptionText('--bogus'),
    'unknown-option wrapper deterministic');
  CheckEqual('unknown option: --bogus', CliUnknownOptionText('--bogus'),
    'unknown-option leg pinned');
  CheckEqual('unknown breakpoint subcommand: frobnicate',
    CliUnknownBpSubcommandText('frobnicate'), 'unknown-subcommand leg pinned');
  CheckEqual('unknown breakpoint flag: --bogus',
    CliUnknownBpFlagText('--bogus'), 'unknown-flag leg pinned');
  CheckFalse(ParseServerDaemonOptions(['--bogus'],
    DAddr, DPort, DUds, DHasTcp, DErr), 'unknown option rejected');
  CheckEqual(CliUnknownOptionText('--bogus'), DErr,
    'true-path daemon unknown leg equal');
  CheckFalse(ParseBreakpointOptions('frobnicate', ['--session', 's'],
    Sess, Bid, Tool, Input, Dis, Appr, Addr, Port, HasTcp, Err),
    'unknown subcommand rejected');
  CheckEqual(CliUnknownBpSubcommandText('frobnicate'), Err,
    'true-path unknown subcommand leg equal');
  CheckFalse(ParseBreakpointOptions('list', ['--session', 's', '--bogus'],
    Sess, Bid, Tool, Input, Dis, Appr, Addr, Port, HasTcp, Err),
    'unknown flag rejected');
  CheckEqual(CliUnknownBpFlagText('--bogus'), Err,
    'true-path unknown flag leg equal');
end;

{ R827：daemon 错误行前缀单源（cli.serverops 9 腿 WriteLn(StdErr,...) 同词
  'error: server daemon '；本单元叶常量唯一文本环 + 助手函数生产同调，
  门测同词钉住：常量全串 + 助手空/非空腿 + 两真路（daemon 解析错 +
  exec 上限拒因）等值；改词即红）。 }
procedure TestServerDaemonErrTextSingleSource;
var
  DAddr, DUds, DErr: string;
  DPort: UInt16;
  DHasTcp: Boolean;
begin
  CheckEqual('error: server daemon ', kServerDaemonErrPrefix, 'prefix pinned');
  CheckEqual('error: server daemon ', ServerDaemonErrText(''), 'empty msg leg');
  CheckEqual('error: server daemon bad port', ServerDaemonErrText('bad port'),
    'helper consumes prefix');
  CheckFalse(ParseServerDaemonOptions(['--bogus'], DAddr, DPort, DUds, DHasTcp, DErr),
    'unknown option rejected');
  CheckEqual('error: server daemon ' + DErr, ServerDaemonErrText(DErr),
    'true-path daemon parse err line');
  CheckEqual('error: server daemon ' + ExecLimitDeniedReason('mem', 1, True),
    ServerDaemonErrText(ExecLimitDeniedReason('mem', 1, True)),
    'true-path exec-limit err line');
end;

{ R828：cli 会话错误行前缀单源（analyze/sessionops 两单元 20 腿同词：
  not found ×4 + corrupt ×8 + session ×8；cli.support 三叶常量唯一文本环，
  门测同词钉住：三常量全串 + 三助手空/样腿 + 真路（真实损坏会话加载抛
  ESessionCorrupt，其 Message 行文等值）；改词即红）。 }
procedure TestCliSessionErrLineSingleSource;
var
  Home, Dir: string;
  S: TSession;
begin
  CheckEqual('error: session not found: ', kCliSessionNotFoundPrefix,
    'not-found prefix pinned');
  CheckEqual('error: session corrupt: ', kCliSessionCorruptPrefix,
    'corrupt prefix pinned');
  CheckEqual('error: session: ', kCliSessionErrPrefix, 'session prefix pinned');
  CheckEqual('error: session not found: s1', CliSessionNotFoundText('s1'),
    'not-found leg');
  CheckEqual('error: session corrupt: ', CliSessionCorruptText(''),
    'corrupt empty leg');
  CheckEqual('error: session: boom', CliSessionErrText('boom'), 'session leg');
  Home := TempDir('', 'code888-cli-r828-');
  S := CreatePersistedSession(Home, '/ws/cli', 'r828-corr');
  Dir := S.PersistDir;
  S.Free;
  WriteFileText(PathJoin2(Dir, 'events.jsonl'), '{bad-json-line' + #10);
  try
    try
      S := LoadSessionById(Home, 'r828-corr');
      S.Free;
      CheckTrue(False, 'corrupt load must raise');
    except
      on E: ESessionCorrupt do
        CheckEqual('error: session corrupt: ' + E.Message,
          CliSessionCorruptText(E.Message), 'true-path corrupt load err line');
    end;
  finally
    try
      RemoveAll(Home);
    except
    end;
  end;
end;

{ P2-137：互斥文面单源直测（纯函数，ParseServerDaemonOptions +
  ParseTuiOptions 双腿生产同调：纯函数同参确定 + 字面全串钉住 +
  真路双腿等值；改词即双处生产 + 本腿同红） }
procedure TestCliUdsTcpMutexSingleSource;
var
  DAddr: string;
  DPort: UInt16;
  DHasTcp: Boolean;
  DUds, DErr: string;
  TUds, TAddr, TErr: string;
  TPort: UInt16;
  THasTcp: Boolean;
begin
  CheckEqual(CliUdsTcpMutexText, CliUdsTcpMutexText,
    'mutex wrapper deterministic');
  CheckEqual('--uds cannot be combined with --addr/--port', CliUdsTcpMutexText,
    'mutex leg pinned');
  CheckFalse(ParseServerDaemonOptions(['--uds', '/tmp/a.sock', '--addr', '0.0.0.0'],
    DAddr, DPort, DUds, DHasTcp, DErr), 'daemon uds+addr rejected');
  CheckEqual(CliUdsTcpMutexText, DErr,
    'true-path daemon mutex leg equal');
  CheckFalse(ParseTuiOptions(['--uds', '/tmp/a.sock', '--addr', 'h', '--port', '1'],
    TUds, TAddr, TPort, THasTcp, TErr), 'tui uds+tcp rejected');
  CheckEqual(CliUdsTcpMutexText, TErr,
    'true-path tui mutex leg equal');
end;

{ P2-138：成对文面单源直测（纯函数，TcpEndpoint + Tui + StateTcp +
  Breakpoint 四腿生产同调：纯函数同参确定 + 字面全串钉住 +
  真路双腿等值；改词即四处生产 + 本腿同红） }
procedure TestCliTcpPairSingleSource;
var
  EAddr: string;
  EPort: UInt16;
  EHasTcp: Boolean;
  EErr: string;
  TUds, TAddr, TErr: string;
  TPort: UInt16;
  THasTcp: Boolean;
begin
  CheckEqual(CliTcpPairText, CliTcpPairText,
    'pair wrapper deterministic');
  CheckEqual('--addr and --port must be given together', CliTcpPairText,
    'pair leg pinned');
  CheckFalse(ParseTcpEndpointOptions(['--addr', 'h'],
    EAddr, EPort, EHasTcp, EErr), 'endpoint lone addr rejected');
  CheckEqual(CliTcpPairText, EErr,
    'true-path endpoint pair leg equal');
  CheckFalse(ParseTuiOptions(['--addr', 'h'],
    TUds, TAddr, TPort, THasTcp, TErr), 'tui lone addr rejected');
  CheckEqual(CliTcpPairText, TErr,
    'true-path tui pair leg equal');
end;

{ P2-139：端口非法单源直测（纯函数，TcpEndpoint + Tui + StateTcp +
  Breakpoint 四腿生产同调：纯函数同参确定 + 字面全串钉住 +
  真路双腿等值；改词即四处生产 + 本腿同红） }
procedure TestCliPortInvalidSingleSource;
var
  EAddr: string;
  EPort: UInt16;
  EHasTcp: Boolean;
  EErr: string;
  Sess: string;
  SAddr: string;
  SPort: UInt16;
  SHasTcp: Boolean;
  SErr: string;
begin
  CheckEqual(CliPortInvalidText, CliPortInvalidText,
    'port-invalid wrapper deterministic');
  CheckEqual('--port invalid (want 1..65535)', CliPortInvalidText,
    'port-invalid leg pinned');
  CheckFalse(ParseTcpEndpointOptions(['--addr', 'h', '--port', '0'],
    EAddr, EPort, EHasTcp, EErr), 'endpoint port 0 rejected');
  CheckEqual(CliPortInvalidText, EErr,
    'true-path endpoint port leg equal');
  CheckFalse(ParseStateOptionsTcp(['--session', 's', '--addr', 'h', '--port', '0'],
    Sess, SAddr, SPort, SHasTcp, SErr), 'state port 0 rejected');
  CheckEqual(CliPortInvalidText, SErr,
    'true-path state port leg equal');
end;

{ P2-140：未知端点前缀单源直测（双纯函数，TcpEndpoint unknown tcp 一腿 +
  Tui unknown tui 一腿生产同调：纯函数同参确定 + 字面全串双钉住 +
  真路双腿等值；改词即双处生产 + 本腿同红） }
procedure TestCliUnknownEndpointSingleSource;
var
  EAddr: string;
  EPort: UInt16;
  EHasTcp: Boolean;
  EErr: string;
  TUds, TAddr, TErr: string;
  TPort: UInt16;
  THasTcp: Boolean;
begin
  CheckEqual(CliUnknownTcpFlagText('--bogus'), CliUnknownTcpFlagText('--bogus'),
    'unknown-tcp wrapper deterministic');
  CheckEqual('unknown tcp flag: --bogus', CliUnknownTcpFlagText('--bogus'),
    'unknown-tcp leg pinned');
  CheckEqual('unknown tui flag: --bogus', CliUnknownTuiFlagText('--bogus'),
    'unknown-tui leg pinned');
  CheckFalse(ParseTcpEndpointOptions(['--bogus'],
    EAddr, EPort, EHasTcp, EErr), 'endpoint unknown rejected');
  CheckEqual(CliUnknownTcpFlagText('--bogus'), EErr,
    'true-path endpoint unknown leg equal');
  CheckFalse(ParseTuiOptions(['--bogus'],
    TUds, TAddr, TPort, THasTcp, TErr), 'tui unknown rejected');
  CheckEqual(CliUnknownTuiFlagText('--bogus'), TErr,
    'true-path tui unknown leg equal');
end;

{ P2-141：未知导出/状态前缀单源直测（双纯函数，Export unknown export 一腿 +
  StateTcp unknown state 一腿生产同调：纯函数同参确定 + 字面全串双钉住 +
  真路双腿等值；改词即双处生产 + 本腿同红） }
procedure TestCliUnknownExportStateSingleSource;
var
  XSession, XOut, XErr: string;
  XSanitize, XShareLink: Boolean;
  SSession, SAddr, SErr: string;
  SPort: UInt16;
  SHasTcp: Boolean;
begin
  CheckEqual(CliUnknownExportFlagText('--bogus'), CliUnknownExportFlagText('--bogus'),
    'unknown-export wrapper deterministic');
  CheckEqual('unknown export flag: --bogus', CliUnknownExportFlagText('--bogus'),
    'unknown-export leg pinned');
  CheckEqual('unknown state flag: --bogus', CliUnknownStateFlagText('--bogus'),
    'unknown-state leg pinned');
  CheckFalse(ParseExportOptions(['--bogus'],
    XSession, XOut, XSanitize, XShareLink, XErr), 'export unknown rejected');
  CheckEqual(CliUnknownExportFlagText('--bogus'), XErr,
    'true-path export unknown leg equal');
  CheckFalse(ParseStateOptionsTcp(['--bogus'],
    SSession, SAddr, SPort, SHasTcp, SErr), 'state unknown rejected');
  CheckEqual(CliUnknownStateFlagText('--bogus'), SErr,
    'true-path state unknown leg equal');
end;

{ P2-142：uds 路径后缀单源直测（双纯函数，Daemon 缺值/空值双腿 +
  Tui 缺值/空值双腿生产同调：纯函数确定 + 字面全串双钉住 +
  真路四腿等值；改词即四处生产 + 本腿同红） }
procedure TestCliUdsPathSingleSource;
var
  DAddr, DUds, DErr: string;
  DPort: UInt16;
  DHasTcp: Boolean;
  TUds, TAddr, TErr: string;
  TPort: UInt16;
  THasTcp: Boolean;
begin
  CheckEqual(CliUdsRequiresPathText, CliUdsRequiresPathText,
    'uds-path wrapper deterministic');
  CheckEqual('--uds requires a path', CliUdsRequiresPathText,
    'uds-path leg pinned');
  CheckEqual('--uds requires a non-empty path', CliUdsRequiresNonEmptyPathText,
    'uds-nonempty leg pinned');
  CheckFalse(ParseServerDaemonOptions(['--uds'],
    DAddr, DPort, DUds, DHasTcp, DErr), 'daemon uds missing rejected');
  CheckEqual(CliUdsRequiresPathText, DErr,
    'true-path daemon missing leg equal');
  CheckFalse(ParseServerDaemonOptions(['--uds', ''],
    DAddr, DPort, DUds, DHasTcp, DErr), 'daemon uds empty rejected');
  CheckEqual(CliUdsRequiresNonEmptyPathText, DErr,
    'true-path daemon empty leg equal');
  CheckFalse(ParseTuiOptions(['--uds'],
    TUds, TAddr, TPort, THasTcp, TErr), 'tui uds missing rejected');
  CheckEqual(CliUdsRequiresPathText, TErr,
    'true-path tui missing leg equal');
  CheckFalse(ParseTuiOptions(['--uds', ''],
    TUds, TAddr, TPort, THasTcp, TErr), 'tui uds empty rejected');
  CheckEqual(CliUdsRequiresNonEmptyPathText, TErr,
    'true-path tui empty leg equal');
end;

{ P3-bpcli：argv 断点预判（全局 --deny<cls> 与 decide --deny 消解单源；
  analyze prompt 含断点词不误判；未知横杠词即 False） }
procedure TestBreakpointPreScan;
begin
  CheckTrue(ArgsHaveBreakpointCommand(['breakpoint', 'list', '--session', 's']),
    'plain breakpoint');
  CheckTrue(ArgsHaveBreakpointCommand(['breakpoint', 'decide', '--session', 's',
    '--id', 'b', '--deny']), 'decide deny switch');
  CheckTrue(ArgsHaveBreakpointCommand(['--format', 'json', 'breakpoint', 'list',
    '--session', 's']), 'globals before command');
  CheckFalse(ArgsHaveBreakpointCommand(['analyze', 'breakpoint', 'decide']),
    'analyze prompt not breakpoint');
  CheckFalse(ArgsHaveBreakpointCommand(['analyze', '--deny', 'bogus']),
    'analyze deny stays strict');
  CheckFalse(ArgsHaveBreakpointCommand(['--allow', 'exec', 'permission', 'rules']),
    'M11 permission rules not breakpoint');
  CheckFalse(ArgsHaveBreakpointCommand(['version']), 'version not breakpoint');
  CheckFalse(ArgsHaveBreakpointCommand([]), 'empty not breakpoint');
end;

{ P3-bpcli：params 文单源（JsonBuilder 逐项编码；引号/反斜杠经真 JSON
  解析回读，不钉字面串）；daemon 硬错映射（-32602→1，其余→2） }
procedure TestBreakpointParamsJson;
var
  Doc: IJsonDocument;
  Root, V: TJsonValue;
  Txt: string;
begin
  Doc := JsonParse(BpParamsJson('s', 'b', 'Read', '{"a":1}', True, False,
    False, False));
  CheckFalse(Doc.HasError, 'params json parses');
  Root := Doc.Root;
  CheckTrue(Root.ObjectGet('sessionId').AsStr.ToString = 's', 'params session');
  CheckTrue(Root.ObjectGet('id').AsStr.ToString = 'b', 'params id');
  CheckTrue(Root.ObjectGet('tool').AsStr.ToString = 'Read', 'params tool');
  CheckTrue(Root.ObjectGet('input').AsStr.ToString = '{"a":1}', 'params input');
  V := Root.ObjectGet('enabled');
  CheckTrue(V.IsValid and V.IsBool and (not V.AsBool), 'params disabled');
  CheckFalse(Root.ObjectGet('approved').IsValid, 'params no approved');
  { P2-19：名键 params 缺 input 键（server 缺席即名键同形）。 }
  Doc := JsonParse(BpParamsJson('s', 'b', 'Read', '', True, True, False, False));
  CheckFalse(Doc.HasError, 'name-key params parse');
  CheckFalse(Doc.Root.ObjectGet('input').IsValid, 'name-key no input key');
  Doc := JsonParse(BpParamsJson('s', 'b', '', '', False, False, True, True));
  CheckFalse(Doc.HasError, 'decide params parse');
  CheckTrue(Doc.Root.ObjectGet('approved').AsBool, 'params approved true');
  Doc := JsonParse(BpParamsJson('s"x', 'b\y', 'T"z', 'i\\n', False, False,
    False, False));
  CheckFalse(Doc.HasError, 'escaped params parse');
  Root := Doc.Root;
  CheckTrue(Root.ObjectGet('sessionId').AsStr.ToString = 's"x', 'escape session');
  CheckTrue(Root.ObjectGet('id').AsStr.ToString = 'b\y', 'escape id');
  CheckTrue(Root.ObjectGet('input').AsStr.ToString = 'i\\n', 'escape input');
  CheckEqual(Int64(1), Int64(BpErrToExit(JSONRPC_INVALID_PARAMS)), 'absent class -> 1');
  CheckEqual(Int64(2), Int64(BpErrToExit(JSONRPC_INTERNAL_ERROR)), 'parse error -> 2');
  CheckEqual(Int64(2), Int64(BpErrToExit(0)), 'channel fail -> 2');
  CheckEqual(Int64(2), Int64(BpErrToExit(code888.server.relay.kRelayAppAuthRejectedCode)), 'busy -> 2');
  { P2-23：名键行文（裸 tool 名 key 即名键行；exact 行同形不断言语义，只钉渲染）。 }
  CheckTrue(BpListToText('{"breakpoints":[{"id":"n1","enabled":true,' +
    '"key":"Read"}]}', Txt), 'name-key shape renders');
  CheckEqual('n1  enabled  Read' + #10, Txt, 'name-key row is bare tool name');
end;

{ P3-bpcli：list 渲染纯面（好形出三列行；坏 JSON/坏形即 False，
  调用方按 2 处理，不编造行） }
procedure TestBreakpointListText;
var
  Txt: string;
begin
  CheckTrue(BpListToText('{"breakpoints":[{"id":"b1","enabled":true,' +
    '"key":"Read|{}"},{"id":"b2","enabled":false,"key":"Exec|x"}]}', Txt),
    'good shape renders');
  CheckEqual('b1  enabled  Read|{}' + #10 + 'b2  disabled  Exec|x' + #10,
    Txt, 'list rows');
  CheckTrue(BpListToText('{"breakpoints":[]}', Txt) and (Txt = ''),
    'empty list renders empty');
  CheckFalse(BpListToText('not json', Txt), 'bad json rejected');
  CheckFalse(BpListToText('{}', Txt), 'missing array rejected');
  CheckFalse(BpListToText('{"breakpoints":{}}', Txt), 'object rejected');
  CheckFalse(BpListToText('{"breakpoints":[{"id":"b1"}]}', Txt),
    'row missing fields rejected');
end;

{ P3-bpcli：断点分发（用法错 → 1，不进 RPC；关口 TCP（127.0.0.1:1 恒拒）
  → 2，四式与 decide 双开关全覆；--format/M11/会话旗 --tools/--local/
  --provider/--output-last-message 一律 → 1） }
procedure TestBreakpointCliDispatch;
begin
  CheckEqual(Int64(1), Int64(RunCli(['breakpoint'])), 'bare -> 1');
  CheckEqual(Int64(1), Int64(RunCli(['breakpoint', 'bogus'])), 'bogus -> 1');
  CheckEqual(Int64(1), Int64(RunCli(['breakpoint', 'set'])), 'set empty -> 1');
  CheckEqual(Int64(1), Int64(RunCli(['breakpoint', 'set', '--session', 's'])),
    'set missing flags -> 1');
  CheckEqual(Int64(1), Int64(RunCli(['breakpoint', 'set', '--session', 's',
    '--id', 'b', '--tool', 'Read', '--input', '{}', '--approve'])),
    'set approve -> 1');
  CheckEqual(Int64(1), Int64(RunCli(['breakpoint', 'clear', '--session', 's'])),
    'clear missing id -> 1');
  CheckEqual(Int64(1), Int64(RunCli(['breakpoint', 'list'])), 'list empty -> 1');
  CheckEqual(Int64(1), Int64(RunCli(['breakpoint', 'decide', '--session', 's',
    '--id', 'b'])), 'decide missing verdict -> 1');
  CheckEqual(Int64(1), Int64(RunCli(['breakpoint', 'decide', '--session', 's',
    '--id', 'b', '--approve', '--deny'])), 'decide mutex -> 1');
  CheckEqual(Int64(1), Int64(RunCli(['breakpoint', 'list', '--session', 's',
    '--addr', '127.0.0.1'])), 'lone addr -> 1');
  CheckEqual(Int64(2), Int64(RunCli(['breakpoint', 'set', '--session', 's',
    '--id', 'b', '--tool', 'Read', '--input', '{}', '--addr', '127.0.0.1',
    '--port', '1'])), 'set closed tcp -> 2');
  CheckEqual(Int64(2), Int64(RunCli(['breakpoint', 'clear', '--session', 's',
    '--id', 'b', '--addr', '127.0.0.1', '--port', '1'])),
    'clear closed tcp -> 2');
  CheckEqual(Int64(2), Int64(RunCli(['breakpoint', 'list', '--session', 's',
    '--addr', '127.0.0.1', '--port', '1'])), 'list closed tcp -> 2');
  CheckEqual(Int64(2), Int64(RunCli(['breakpoint', 'decide', '--session', 's',
    '--id', 'b', '--approve', '--addr', '127.0.0.1', '--port', '1'])),
    'decide approve closed tcp -> 2');
  CheckEqual(Int64(2), Int64(RunCli(['breakpoint', 'decide', '--session', 's',
    '--id', 'b', '--deny', '--addr', '127.0.0.1', '--port', '1'])),
    'decide deny closed tcp -> 2');
  CheckEqual(Int64(1), Int64(RunCli(['--format', 'json', 'breakpoint', 'list',
    '--session', 's', '--addr', '127.0.0.1', '--port', '1'])),
    'breakpoint rejects --format');
  CheckEqual(Int64(1), Int64(RunCli(['--allow', 'exec', 'breakpoint', 'list',
    '--session', 's'])), 'breakpoint rejects M11 allow');
  CheckEqual(Int64(1), Int64(RunCli(['breakpoint', 'list', '--session', 's',
    '--tools'])), 'breakpoint rejects --tools');
  CheckEqual(Int64(1), Int64(RunCli(['breakpoint', 'list', '--session', 's',
    '--local'])), 'breakpoint rejects --local');
  CheckEqual(Int64(1), Int64(RunCli(['breakpoint', 'list', '--session', 's',
    '--provider', 'x'])), 'breakpoint rejects --provider');
  CheckEqual(Int64(1), Int64(RunCli(['breakpoint', 'list', '--session', 's',
    '--output-last-message'])), 'breakpoint rejects --output-last-message');
  CheckEqual(Int64(1), Int64(RunCli(['-r', 'x', 'breakpoint', 'list',
    '--session', 's'])), 'breakpoint rejects -r');
end;

{ P2（surpass-final §5 刀 12）：small 路装配（model.small_provider 具名；
  坏名 fail-closed 1；fake small 正常 0 走装配线） }
procedure TestSmallProviderAssembly;
var
  GoodSmall, BadSmall: string;
begin
  GoodSmall := PathJoinN([CfgBase(), 'cli_small_good.toml']);
  BadSmall := PathJoinN([CfgBase(), 'cli_small_bad.toml']);
  MkdirAll(PathDir(GoodSmall), PermDirDefault);
  WriteFileText(GoodSmall,
    '[model]' + #10 +
    'small_provider = "fake"' + #10, PermDefault);
  WriteFileText(BadSmall,
    '[model]' + #10 +
    'small_provider = "no-such-xyz"' + #10, PermDefault);
  EnsureFakeRegistered('hello-from-fake');
  CheckEqual(Int64(0), Int64(RunCli(['--config', GoodSmall, 'analyze', 'foo'])),
    'small=fake analyze -> 0');
  CheckEqual(Int64(1), Int64(RunCli(['--config', BadSmall, 'analyze', 'foo'])),
    'small unknown -> 1');
end;

{ B154: worktree 命令解析——list/create/remove 应解析成功（实现前 rc=1 红） }
procedure TestWorktreeCliParse;
var
  Cmd: TCliCommand;
  Rest: TCliStringArray;
  Mode: TCliSessionMode;
  Id: string;
begin
  Cmd := ccHelp;
  CheckEqual(Int64(0), Int64(
    ParseCliCommand(['worktree', 'list'], Cmd, Rest, Mode, Id)), 'worktree list parses');
  CheckTrue(Cmd = ccWorktreeList, 'list cmd enum');
  Cmd := ccHelp;
  CheckEqual(Int64(0), Int64(
    ParseCliCommand(['worktree', 'create', 'feat'], Cmd, Rest, Mode, Id)), 'worktree create parses');
  CheckTrue(Cmd = ccWorktreeCreate, 'create cmd enum');
  CheckEqual(Int64(1), Int64(Length(Rest)), 'create rest len');
  CheckEqual('feat', Rest[0], 'create rest name');
  Cmd := ccHelp;
  CheckEqual(Int64(0), Int64(
    ParseCliCommand(['worktree', 'remove', 'feat'], Cmd, Rest, Mode, Id)), 'worktree remove parses');
  CheckTrue(Cmd = ccWorktreeRemove, 'remove cmd enum');
  CheckEqual(Int64(1), Int64(Length(Rest)), 'remove rest len');
  CheckEqual('feat', Rest[0], 'remove rest id');
  Cmd := ccHelp;
  CheckEqual(Int64(0), Int64(
    ParseCliCommand(['worktree', 'apply', 'feat'], Cmd, Rest, Mode, Id)), 'worktree apply parses');
  CheckTrue(Cmd = ccWorktreeApply, 'apply cmd enum');
  CheckEqual(Int64(1), Int64(Length(Rest)), 'apply rest len');
  CheckEqual('feat', Rest[0], 'apply rest id');
  Cmd := ccHelp;
  CheckEqual(Int64(1), Int64(
    ParseCliCommand(['worktree', 'frobnicate'], Cmd, Rest, Mode, Id)), 'worktree unknown subcommand');
  Cmd := ccHelp;
  CheckEqual(Int64(1), Int64(
    ParseCliCommand(['worktree'], Cmd, Rest, Mode, Id)), 'bare worktree rejected');
end;

{ B154: worktree 纯函数——plain 格式化 + materializer 词面校验 }
procedure TestWorktreeCliPure;
var
  Arr: TWorktreeEntryArray;
  E: TWorktreeEntry;
  M: string;
begin
  SetLength(Arr, 0);
  CheckEqual('', WorktreeEntriesToPlain(Arr), 'plain empty list');
  SetLength(Arr, 2);
  E := Default(TWorktreeEntry);
  E.Id := 'feat';
  E.Path := '/repo/.code888/worktrees/feat';
  Arr[0] := E;
  E := Default(TWorktreeEntry);
  E.Id := 'fix';
  E.Path := '/repo/.code888/worktrees/fix';
  Arr[1] := E;
  CheckEqual('feat  /repo/.code888/worktrees/feat' + #10 +
    'fix  /repo/.code888/worktrees/fix',
    WorktreeEntriesToPlain(Arr), 'plain two rows');
  CheckTrue(ParseWorktreeMaterializer('', M) and (M = 'auto'), 'empty defaults auto');
  CheckTrue(ParseWorktreeMaterializer('linked', M) and (M = 'linked'), 'linked ok');
  CheckTrue(ParseWorktreeMaterializer('copy', M) and (M = 'copy'), 'copy ok');
  CheckTrue(ParseWorktreeMaterializer('cow', M) and (M = 'cow'), 'cow ok');
  CheckTrue(ParseWorktreeMaterializer('auto', M) and (M = 'auto'), 'auto ok');
  CheckFalse(ParseWorktreeMaterializer('bogus', M), 'bogus rejected');
end;

{ B172: apply mode 纯函数——'' 归一 commits（CONTRACT L1 为主）；
  四词面直通 codec 单源；坏词面拒绝 }
procedure TestWorktreeApplyModePure;
var
  AM: TApplyMode;
begin
  CheckTrue(ParseWorktreeApplyMode('', AM) and (AM = amCommits), 'empty defaults commits');
  CheckTrue(ParseWorktreeApplyMode('commits', AM) and (AM = amCommits), 'commits ok');
  CheckTrue(ParseWorktreeApplyMode('patch', AM) and (AM = amPatch), 'patch ok');
  CheckTrue(ParseWorktreeApplyMode('dirty', AM) and (AM = amDirty), 'dirty ok');
  CheckTrue(ParseWorktreeApplyMode('three_way', AM) and (AM = amThreeWay), 'three_way ok');
  CheckFalse(ParseWorktreeApplyMode('bogus', AM), 'bogus rejected');
end;

{ B155: 非仓库 cwd 下 worktree 命令 fail-closed → 1（装配收敛的行为钉；
  收敛前后行为一致，防重构丢失败面） }
procedure TestWorktreeCliNonRepo;
var
  Dir, OldCwd: string;
begin
  Dir := TempDir('', 'code888_wtnonrepo_');
  if Exists(Dir) then RemoveAll(Dir);
  MkdirAll(Dir, PermDirDefault);
  OldCwd := GetCwd;
  CheckTrue(SetCurrentDir(Dir), 'chdir non-repo dir');
  try
    CheckEqual(Int64(1), Int64(RunCli(['worktree', 'list'])), 'non-repo list -> 1');
    CheckEqual(Int64(1), Int64(RunCli(['worktree', 'create', 'x'])), 'non-repo create -> 1');
    CheckEqual(Int64(1), Int64(RunCli(['worktree', 'remove', 'x'])), 'non-repo remove -> 1');
    CheckEqual(Int64(1), Int64(RunCli(['worktree', 'apply', 'x'])), 'non-repo apply -> 1');
  finally
    SetCurrentDir(OldCwd);
  end;
  RemoveAll(Dir);
end;

{ B158 red: 树内启动归一主仓——工厂根应为首次发现的主仓根，而非托管树自身
  （实现前 Root=托管树路径，断言红） }
procedure TestWorktreeCliInsideWorktree;
var
  RepoPath, WtPath, OldCwd, Root, Err: string;
  Mgr: IGitManager;
  Repo: nextpas.core.git.intf.IGitRepository;
  WtExt: IGitWorktreeExt;
  B: TBytes;
  LC: TWorktreeLifecycle;
begin
  RepoPath := TempDir('', 'code888_wtin_');
  if Exists(RepoPath) then RemoveAll(RepoPath);
  MkdirAll(RepoPath, PermDirDefault);
  Mgr := NewGitManager;
  Mgr.Initialize;
  Repo := Mgr.InitRepository(RepoPath, False);
  SetLength(B, 4);
  B[0] := Ord('s'); B[1] := Ord('e'); B[2] := Ord('e'); B[3] := Ord('d');
  WriteFile(PathJoin2(RepoPath, 'seed.txt'), B);
  RunIn('/usr/bin/git', ['config', 'user.name', 'code888 Tester'], RepoPath);
  RunIn('/usr/bin/git', ['config', 'user.email', 'code888@example.invalid'], RepoPath);
  RunIn('/usr/bin/git', ['add', 'seed.txt'], RepoPath);
  WtExt := Repo as IGitWorktreeExt;
  WtExt.CommitOnHead('seed', 'code888 Tester', 'code888@example.invalid');
  Repo := nil;
  OldCwd := GetCwd;
  CheckTrue(SetCurrentDir(RepoPath), 'chdir fixture repo');
  try
    CheckEqual(Int64(0), Int64(RunCli(['worktree', 'create', 'inner'])), 'create -> 0');
    WtPath := PathJoinN([RepoPath, '.code888', 'worktrees', 'inner']);
    CheckTrue(SetCurrentDir(WtPath), 'chdir into worktree');
    CheckTrue(OpenWorktreeLifecycle(GetCwd, LC, Root, Err), 'factory ok: ' + Err);
    try
      CheckEqual(RepoPath, Root, 'root normalized to main repo');
    finally
      LC.Free;
    end;
  finally
    SetCurrentDir(OldCwd);
  end;
  RemoveAll(RepoPath);
end;

{ B154: worktree 端到端——真仓内 list/create/remove 全 0，
  未知 id 删除 fail-closed → 1（实现前未知命令红） }
procedure TestWorktreeCliE2E;
var
  RepoPath, OldCwd, WtApplyPath, WtPatchPath: string;
  Mgr: IGitManager;
  Repo: nextpas.core.git.intf.IGitRepository;
  WtExt: IGitWorktreeExt;
  B: TBytes;
begin
  RepoPath := TempDir('', 'code888_wtcli_');
  if Exists(RepoPath) then RemoveAll(RepoPath);
  MkdirAll(RepoPath, PermDirDefault);
  Mgr := NewGitManager;
  Mgr.Initialize;
  Repo := Mgr.InitRepository(RepoPath, False);
  SetLength(B, 4);
  B[0] := Ord('s'); B[1] := Ord('e'); B[2] := Ord('e'); B[3] := Ord('d');
  WriteFile(PathJoin2(RepoPath, 'seed.txt'), B);
  RunIn('/usr/bin/git', ['config', 'user.name', 'code888 Tester'], RepoPath);
  RunIn('/usr/bin/git', ['config', 'user.email', 'code888@example.invalid'], RepoPath);
  RunIn('/usr/bin/git', ['add', 'seed.txt'], RepoPath);
  WtExt := Repo as IGitWorktreeExt;
  WtExt.CommitOnHead('seed', 'code888 Tester', 'code888@example.invalid');
  Repo := nil;
  OldCwd := GetCwd;
  CheckTrue(SetCurrentDir(RepoPath), 'chdir fixture repo');
  try
    CheckEqual(Int64(0), Int64(RunCli(['worktree', 'list'])), 'list -> 0');
    { B173 red: worktree list takes no positionals; trailing junk silently
      ignored (B169 fixed-arity family; session list junk -> 1 precedent) }
    CheckEqual(Int64(1), Int64(RunCli(['worktree', 'list', 'junk'])), 'list junk -> 1');
    { B176 red: worktree 不消费 --tools（静默忽略同族） }
    CheckEqual(Int64(1), Int64(RunCli(['worktree', 'list', '--tools'])), 'list tools -> 1');
    CheckEqual(Int64(0), Int64(RunCli(['worktree', 'create', 'feat'])), 'create -> 0');
    CheckEqual(Int64(0), Int64(RunCli(['worktree', 'list'])), 'list after create -> 0');
    CheckEqual(Int64(0), Int64(RunCli(['worktree', 'remove', 'feat'])), 'remove -> 0');
    CheckEqual(Int64(1), Int64(RunCli(['worktree', 'remove', 'ghost'])), 'remove unknown id -> 1');
    { B161 red: duplicate --ref/--materializer must be strict usage errors
      (knife-7 --profile precedent); last-wins silently is the bug }
    CheckEqual(Int64(1), Int64(RunCli(['worktree', 'create', 'dupref',
      '--ref', 'HEAD', '--ref', 'HEAD'])), 'dup --ref -> 1');
    CheckEqual(Int64(1), Int64(RunCli(['worktree', 'create', 'dupmat',
      '--materializer', 'copy', '--materializer', 'copy'])), 'dup --materializer -> 1');
    { B162 red: explicit empty --ref/--materializer must be strict usage errors
      (indistinguishable from omitted = silent default is the bug) }
    CheckEqual(Int64(1), Int64(RunCli(['worktree', 'create', 'emptyref',
      '--ref', ''])), 'empty --ref -> 1');
    CheckEqual(Int64(1), Int64(RunCli(['worktree', 'create', 'emptymat',
      '--materializer', ''])), 'empty --materializer -> 1');
    { B172 red: lifecycle 三件套之 apply 无 CLI 面（未知子命令红）——create 后
      新进程 active 为空，apply <id> 经 Find + Bind 寻回注册项再 Apply }
    CheckEqual(Int64(0), Int64(RunCli(['worktree', 'create', 'appfeat'])), 'apply-e2e create -> 0');
    WtApplyPath := PathJoinN([RepoPath, '.code888', 'worktrees', 'appfeat']);
    WriteFileText(PathJoinN([WtApplyPath, 'applied.txt']), 'v1' + #10, PermDefault);
    RunIn('/usr/bin/git', ['add', 'applied.txt'], WtApplyPath);
    CheckEqual(Int64(0), Int64(RunCli(['worktree', 'apply', 'appfeat'])), 'apply commits -> 0');
    CheckEqual(Int64(1), Int64(RunCli(['worktree', 'apply', 'ghost'])), 'apply unknown id -> 1');
    CheckEqual(Int64(1), Int64(RunCli(['worktree', 'apply'])), 'apply missing id -> 1');
    CheckEqual(Int64(1), Int64(RunCli(['worktree', 'apply', 'appfeat', 'extra'])), 'apply extra id -> 1');
    CheckEqual(Int64(1), Int64(RunCli(['worktree', 'apply', 'appfeat', '--mode', 'bogus'])), 'apply bad mode -> 1');
    CheckEqual(Int64(1), Int64(RunCli(['worktree', 'apply', 'appfeat', '--mode'])), 'apply mode missing value -> 1');
    CheckEqual(Int64(1), Int64(RunCli(['worktree', 'apply', 'appfeat', '--mode', ''])), 'apply empty mode -> 1');
    CheckEqual(Int64(1), Int64(RunCli(['worktree', 'apply', 'appfeat', '--mode', 'patch', '--mode', 'patch'])), 'apply dup mode -> 1');
    CheckEqual(Int64(1), Int64(RunCli(['worktree', 'apply', 'appfeat', '--bogus'])), 'apply unknown option -> 1');
    { dirty 透传 lifecycle 诚实禁用失败（CLI 不复制策略）→ 2 }
    CheckEqual(Int64(2), Int64(RunCli(['worktree', 'apply', 'appfeat', '--mode', 'dirty'])), 'apply dirty disabled -> 2');
    { patch 模式：相对 base_ref 的已提交变更落盘 .code888/patches/<id>.patch }
    RunIn('/usr/bin/git', ['config', 'user.name', 'code888 Tester'], WtApplyPath);
    RunIn('/usr/bin/git', ['config', 'user.email', 'code888@example.invalid'], WtApplyPath);
    WriteFileText(PathJoinN([WtApplyPath, 'patched.txt']), 'v2' + #10, PermDefault);
    RunIn('/usr/bin/git', ['add', 'patched.txt'], WtApplyPath);
    RunIn('/usr/bin/git', ['commit', '-m', 'p change'], WtApplyPath);
    CheckEqual(Int64(0), Int64(RunCli(['worktree', 'apply', 'appfeat', '--mode', 'patch'])), 'apply patch -> 0');
    WtPatchPath := PathJoinN([RepoPath, '.code888', 'patches', 'appfeat.patch']);
    CheckTrue(Exists(WtPatchPath), 'patch file created');
    CheckTrue(Pos('patched.txt', ReadFileText(WtPatchPath)) > 0, 'patch contains changed file');
  finally
    SetCurrentDir(OldCwd);
  end;
  RemoveAll(RepoPath);
end;

procedure TestCliM11Doctor;
begin
  { doctor：干净环境（build 存在）→ 0；--format json 一致 }
  CheckEqual(Int64(0), Int64(RunCli(['doctor'])), 'doctor -> 0');
  { C 刀：doctor 必须有 daemon 行，且**无 daemon 时不抬退出码**（只 warn）——
    上一条 doctor -> 0 已顺带覆盖退出码；此处钉住行存在与名字。 }
  CheckEqual(Int64(0), Int64(RunCli(['doctor', '--format', 'json'])), 'doctor json -> 0');
  CheckEqual(Int64(0), Int64(RunCli(['--format', 'json', 'doctor'])), 'doctor json flag any position -> 0');
  { B166 red: --format jsonl has no doctor semantics (CONTRACT promises only
    plain|json); silently rendering plain is the bug (B154 worktree precedent) }
  CheckEqual(Int64(1), Int64(RunCli(['doctor', '--format', 'jsonl'])), 'doctor jsonl -> 1');
  { B169 red: doctor takes no positionals; trailing junk silently ignored }
  CheckEqual(Int64(1), Int64(RunCli(['doctor', 'junk'])), 'doctor junk -> 1');
end;

{ B25: doctor 二进制检查 CWD 无关——运行中路径恒存在，缺失路径恒不在 }
procedure TestCliDoctorBinaryPresent;
begin
  CheckTrue(DoctorBinaryPresent(ParamStr(0)), 'running binary present');
  CheckTrue(not DoctorBinaryPresent('/definitely/missing/code888-no-such-binary'),
    'missing path absent');
end;

{ B64: doctor 行装配——无 core path 噪音行（静态链接下运行时恒 fail），
  6 行固定顺序，二进制行严重性保持；L6 §5/§5b 生效值行（nil 走缺省、
  TOML 走配置、越界 Ok=False）。 }
procedure TestCliDoctorDiag;
var
  Diag: TDiagItemArray;
  I: Integer;
  CfgPath: string;
  Cfg: TConfig;
begin
  { nil 缺省：defaults 生效值 }
  Diag := BuildDoctorDiag(ParamStr(0), '/nonexistent-home-64', '/nonexistent-cwd-64');
  { 0.3.0：新增 provider model 行（配置里的模型名此前无人校验）。 }
  CheckEqual(11, Length(Diag), 'eleven rows, no core path row');
  CheckEqual('openai key', Diag[1].Name, 'row 2 openai');
  CheckEqual('claude key', Diag[2].Name, 'row 3 claude');
  CheckEqual('user config', Diag[3].Name, 'row 4 user config');
  CheckEqual('project config', Diag[4].Name, 'row 5 project config');
  CheckEqual('hub/exec limits', Diag[5].Name, 'row 6 hub exec limits (L6)');
  CheckTrue(Diag[5].Ok, 'limits row reports defaults pre-land');
  CheckTrue(Pos('hub.enabled=false', Diag[5].Detail) > 0, 'defaults disabled');
  CheckTrue(Pos('hub.transport=wss', Diag[5].Detail) > 0, 'auto resolves wss');
  CheckTrue(Pos('heartbeat=15s', Diag[5].Detail) > 0, 'heartbeat default');
  CheckTrue(Pos('exec_mem=512MB', Diag[5].Detail) > 0, 'mem default');
  CheckTrue(Pos('exec_cpu=60s', Diag[5].Detail) > 0, 'cpu default');
  CheckTrue(Pos('kernel=', Diag[5].Detail) > 0, 'kernel state surfaces (L6 T5)');
  CheckTrue(Pos('(defaults)', Diag[5].Detail) > 0, 'nil marks defaults');
  for I := 0 to High(Diag) do
    CheckTrue(Diag[I].Name <> 'core path', 'no core path noise');
  CheckTrue(Diag[0].Ok, 'running binary ok');
  CheckTrue(Diag[0].Severe, 'binary stays severe');
  CheckFalse(Diag[1].Severe or Diag[2].Severe or Diag[3].Severe or
    Diag[4].Severe, 'rest non-severe');
  { M14-L5-② lan tcp probe 行（第 7 行，只报不拦；缺省无端点即 Ok 真 +
    缺席提示，不建连）。 }
  CheckEqual('lan tcp probe', Diag[6].Name, 'row 7 lan tcp probe');
  CheckFalse(Diag[6].Severe, 'probe never severe');
  CheckTrue(Diag[6].Ok, 'absent endpoints probe ok');
  CheckTrue(Pos('CODE888_TEST_CROSS_HOST', Diag[6].Detail) > 0, 'probe names cross-host switch');
  CheckTrue(Pos('CODE888_TEST_LAN_IP', Diag[6].Detail) > 0, 'probe names lan switch');
  { L1-8 cost 灰显行（第 8 行，只报不拦；caps.Cost 永 False=服务端计费不
    支持；本地换算指 tools；行文= version 单源前缀 + 本地示例锚点后缀；
    P2-12：DoctorCostDetail 确定性值钉住）。 }
  CheckEqual('cost caps', Diag[7].Name, 'row 8 cost caps');
  CheckTrue(Diag[7].Ok, 'cost row reports unsupported');
  CheckFalse(Diag[7].Severe, 'cost never severe');
  CheckTrue(Pos(CODE888_COST_CAPS_NOTE, Diag[7].Detail) = 1,
    'cost note single-source prefix');
  CheckEqual('local 1k/1k/0 = 2000mc', DoctorCostDetail,
    'cost anchor deterministic');
  CheckTrue(Pos(DoctorCostDetail, Diag[7].Detail) > 0,
    'cost anchor surfaces in row');
  { C 刀：daemon 可达性行（第 9 行，**只报不拦**——daemon 可选，不可达不抬
    退出码；探测与 `daemon status` 同一路径）。 }
  CheckEqual('daemon status', Diag[8].Name, 'row 9 daemon status');
  CheckFalse(Diag[8].Severe, 'daemon row never severe');
  CheckTrue(Diag[8].Detail <> '', 'daemon row has detail');
  { A01：provider auth 行（第 10 行，只报不拦；provider/source/healthy）。 }
  CheckEqual('provider auth', Diag[9].Name, 'row 10 provider auth');
  CheckFalse(Diag[9].Severe, 'provider auth never severe');
  CheckTrue(Pos('provider=', Diag[9].Detail) = 1, 'auth detail names provider');
  CheckTrue(Pos('source=', Diag[9].Detail) > 0, 'auth detail names source');
  { TOML 生效值：hub.enabled + transport + heartbeat + backoff + exec 两键 }
  CfgPath := PathJoinN([CfgBase(), 'doctor-limits.toml']);
  MkdirAll(PathDir(CfgPath), PermDirDefault);
  WriteFileText(CfgPath,
    '[hub]' + #10 +
    'enabled = false' + #10 +
    'transport = "tcp"' + #10 +
    'heartbeat_s = 30' + #10 +
    'backoff_s = "2,20"' + #10 +
    '[tools]' + #10 +
    'exec_mem_limit_mb = 1024' + #10 +
    'exec_cpu_limit_s = 120' + #10, PermDefault);
  Cfg := TConfig.Create(CfgPath);
  try
    Diag := BuildDoctorDiag(ParamStr(0), '/nonexistent-home-64',
      '/nonexistent-cwd-64', Cfg);
    CheckTrue(Diag[5].Ok, 'configured limits ok');
    CheckTrue(Pos('hub.transport=tcp', Diag[5].Detail) > 0, 'tcp surfaces');
    CheckTrue(Pos('heartbeat=30s', Diag[5].Detail) > 0, 'heartbeat surfaces');
    CheckTrue(Pos('backoff=2,20s', Diag[5].Detail) > 0, 'backoff surfaces');
    CheckTrue(Pos('exec_mem=1024MB', Diag[5].Detail) > 0, 'mem surfaces');
    CheckTrue(Pos('exec_cpu=120s', Diag[5].Detail) > 0, 'cpu surfaces');
    { E-series T-E5：doctor 第 6 行扩展段（前缀稳定，只追加）——quota 缺省
      0pct、ram/budget 活读、sandbox 有效、bwrap 可用性、cpu 内核态占位。 }
    CheckTrue(Pos('exec_cpu_quota=0pct', Diag[5].Detail) > 0, 'quota default surfaces');
    CheckTrue((Pos('ram=', Diag[5].Detail) > 0), 'ram surfaces');
    CheckTrue((Pos('budget=', Diag[5].Detail) > 0), 'budget surfaces');
    CheckTrue(Pos('sandbox=', Diag[5].Detail) > 0, 'sandbox effective surfaces');
    CheckTrue(Pos('bwrap=', Diag[5].Detail) > 0, 'bwrap availability surfaces');
    { E-series T-E9：cpu 内核态真值（本机 Linux policy-only；Win 下 rlimit）。
      形 `kernel=cpu:<rlimit|policy-only>`，与内存后缀互不覆盖。 }
    CheckTrue((Pos('kernel=cpu:policy-only', Diag[5].Detail) > 0) or
      (Pos('kernel=cpu:rlimit', Diag[5].Detail) > 0), 'cpu kernel true value');
  finally
    Cfg.Free;
  end;
  { 越界：transport 未知 + mem 地板下 + cpu 天花板上 → Ok=False 带 invalid }
  CfgPath := PathJoinN([CfgBase(), 'doctor-limits-bad.toml']);
  WriteFileText(CfgPath,
    '[hub]' + #10 +
    'transport = "grpc"' + #10 +
    '[tools]' + #10 +
    'exec_mem_limit_mb = 1' + #10 +
    'exec_cpu_limit_s = 99999' + #10, PermDefault);
  Cfg := TConfig.Create(CfgPath);
  try
    Diag := BuildDoctorDiag(ParamStr(0), '/nonexistent-home-64',
      '/nonexistent-cwd-64', Cfg);
    CheckFalse(Diag[5].Ok, 'out-of-range limits not ok');
    CheckTrue(Pos('(invalid:', Diag[5].Detail) > 0, 'invalid names listed');
    CheckTrue(Pos('transport', Diag[5].Detail) > 0, 'transport flagged');
    CheckTrue(Pos('exec_mem', Diag[5].Detail) > 0, 'mem flagged');
    CheckTrue(Pos('exec_cpu', Diag[5].Detail) > 0, 'cpu flagged');
    { E-series T-E5：quota 越界同标 invalid（新键 999 界外）。 }
  finally
    Cfg.Free;
  end;
  CfgPath := PathJoinN([CfgBase(), 'doctor-limits-quota-bad.toml']);
  WriteFileText(CfgPath,
    '[tools]' + #10 +
    'exec_cpu_quota_pct = 999' + #10, PermDefault);
  Cfg := TConfig.Create(CfgPath);
  try
    Diag := BuildDoctorDiag(ParamStr(0), '/nonexistent-home-64',
      '/nonexistent-cwd-64', Cfg);
    CheckFalse(Diag[5].Ok, 'quota out-of-range not ok');
    CheckTrue(Pos('exec_cpu_quota', Diag[5].Detail) > 0, 'quota flagged');
  finally
    Cfg.Free;
  end;
end;

{ F-H（G9）：daemon 启动快照行与 doctor 第 6 行同源同字面（单源钉死） }
procedure TestDaemonLimitsSnapshotLine;
const
  SNAP_PREFIX = 'code888 daemon: limits ';
var
  Line: string;
  CfgPath: string;
  Cfg: TConfig;
  Diag: TDiagItemArray;
begin
  Line := BuildDaemonLimitsSnapshotLine(nil);
  CheckTrue(Pos(SNAP_PREFIX, Line) = 1, 'snapshot prefix');
  CheckTrue(Pos('exec_mem=512MB', Line) > 0, 'snapshot mem default');
  CheckTrue(Pos('exec_cpu=60s', Line) > 0, 'snapshot cpu default');
  CheckTrue(Pos('exec_cpu_quota=0pct', Line) > 0, 'snapshot quota default');
  CheckTrue(Pos('exec_oom=0', Line) > 0, 'snapshot oom default');
  CheckTrue(Pos('kernel=', Line) > 0, 'snapshot kernel state');
  CheckTrue(Pos('sandbox=', Line) > 0, 'snapshot sandbox');
  CheckTrue(Pos('ram=', Line) > 0, 'snapshot ram');
  CheckTrue(Pos('(defaults)', Line) > 0, 'snapshot nil marks defaults');
  { 同源同字面：去前缀即 doctor 第 6 行 Detail }
  Diag := BuildDoctorDiag(ParamStr(0), '/nonexistent-home-64', '/nonexistent-cwd-64');
  CheckEqual(Diag[5].Detail, Copy(Line, Length(SNAP_PREFIX) + 1, Length(Line)),
    'snapshot matches doctor row 6');
  { 代表性配置同值透出 }
  CfgPath := PathJoinN([CfgBase(), 'daemon-snapshot.toml']);
  MkdirAll(PathDir(CfgPath), PermDirDefault);
  WriteFileText(CfgPath,
    '[tools]' + #10 +
    'exec_mem_limit_mb = 1024' + #10 +
    'exec_cpu_limit_s = 120' + #10 +
    'exec_cpu_quota_pct = 200' + #10 +
    'exec_oom_score_adj = 500' + #10, PermDefault);
  Cfg := TConfig.Create(CfgPath);
  try
    Line := BuildDaemonLimitsSnapshotLine(Cfg);
    CheckTrue(Pos('exec_mem=1024MB', Line) > 0, 'snapshot mem surfaces');
    CheckTrue(Pos('exec_cpu=120s', Line) > 0, 'snapshot cpu surfaces');
    CheckTrue(Pos('exec_cpu_quota=200pct', Line) > 0, 'snapshot quota surfaces');
    CheckTrue(Pos('exec_oom=500', Line) > 0, 'snapshot oom surfaces');
    Diag := BuildDoctorDiag(ParamStr(0), '/nonexistent-home-64',
      '/nonexistent-cwd-64', Cfg);
    CheckEqual(Diag[5].Detail, Copy(Line, Length(SNAP_PREFIX) + 1, Length(Line)),
      'snapshot matches doctor row 6 configured');
  finally
    Cfg.Free;
  end;
  { 越界同标 invalid }
  CfgPath := PathJoinN([CfgBase(), 'daemon-snapshot-bad.toml']);
  WriteFileText(CfgPath,
    '[tools]' + #10 +
    'exec_oom_score_adj = 1001' + #10, PermDefault);
  Cfg := TConfig.Create(CfgPath);
  try
    Line := BuildDaemonLimitsSnapshotLine(Cfg);
    CheckTrue(Pos('(invalid:', Line) > 0, 'snapshot invalid marked');
    CheckTrue(Pos('exec_oom', Line) > 0, 'snapshot oom flagged');
  finally
    Cfg.Free;
  end;
end;

{ B77: doctor 行文案——fail 只给严重项，非严重缺失走 warn（B64 狼来了延续） }
procedure TestCliDoctorRowText;
var
  Item: TDiagItem;
begin
  Item.Name := 'build binary';
  Item.Detail := '';
  Item.Ok := True;
  Item.Severe := True;
  CheckEqual('ok:   build binary', DoctorRowText(Item), 'ok row');
  Item.Ok := False;
  Item.Detail := 'running binary not found: /x';
  CheckEqual('fail: build binary — running binary not found: /x',
    DoctorRowText(Item), 'severe missing is fail');
  Item.Name := 'openai key';
  Item.Detail := 'CODE888_OPENAI_API_KEY not set (fake provider ok)';
  Item.Severe := False;
  CheckTrue(Pos('warn: openai key', DoctorRowText(Item)) = 1,
    'non-severe missing is warn');
  CheckTrue(Pos('fake provider ok', DoctorRowText(Item)) > 0,
    'warn keeps detail');
  Item.Name := 'user config';
  Item.Detail := '/h/config.toml not found (optional)';
  CheckTrue(Pos('warn: user config', DoctorRowText(Item)) = 1,
    'optional missing is warn');
end;

procedure TestStrToUInt16Safe;
begin
  { B94：daemon 端口安全解析——合法直通 + 非法归零（永不抛异常） }
  CheckEqual(0, StrToUInt16Safe(''), 'empty is 0');
  CheckEqual(0, StrToUInt16Safe('abc'), 'nondigit is 0');
  CheckEqual(0, StrToUInt16Safe('12a4'), 'mixed is 0');
  CheckEqual(0, StrToUInt16Safe('-1'), 'sign is 0');
  CheckEqual(0, StrToUInt16Safe(' 80'), 'blank is 0');
  CheckEqual(80, StrToUInt16Safe('80'), 'plain port');
  CheckEqual(8080, StrToUInt16Safe('8080'), 'four digits');
  CheckEqual(65535, StrToUInt16Safe('65535'), 'max port');
  CheckEqual(0, StrToUInt16Safe('65536'), 'over max is 0');
  CheckEqual(0, StrToUInt16Safe('9999999999'), 'long overflow is 0');
  CheckEqual(7, StrToUInt16Safe('007'), 'leading zeros value');
  CheckEqual(7, StrToUInt16Safe('7'), 'single digit');
end;

procedure TestIsLoopbackAddress;
begin
  { B100：回环判定——127/8 + localhost + ::1 为回环；其余 False。
    旧实现仅认 127.0.0.1 字面量，127.0.0.2 等回环段地址被误判（daemon
    启动提示行误报；S15 鉴权无 loopback 豁免，故仅提示影响）。 }
  CheckTrue(IsLoopbackAddress('127.0.0.1'), 'ipv4 loopback');
  CheckTrue(IsLoopbackAddress('127.0.0.2'), 'loopback range');
  CheckTrue(IsLoopbackAddress('127.1'), 'short loopback');
  CheckTrue(IsLoopbackAddress('localhost'), 'localhost');
  CheckTrue(IsLoopbackAddress('::1'), 'ipv6 loopback');
  CheckTrue(not IsLoopbackAddress('0.0.0.0'), 'all-interfaces');
  CheckTrue(not IsLoopbackAddress('192.168.1.1'), 'lan');
  CheckTrue(not IsLoopbackAddress('example.com'), 'public host');
  CheckTrue(not IsLoopbackAddress('127.example.com'), '127 prefix hostname');
  CheckTrue(not IsLoopbackAddress('127.'), 'degenerate prefix');
  CheckTrue(not IsLoopbackAddress('127.999.999.999'), 'octet overflow (review)');
  CheckTrue(not IsLoopbackAddress(''), 'empty');
  { B110：IPv4 映射回环 + 大小写 localhost（提示行口径；S15 仍无豁免）。 }
  CheckTrue(IsLoopbackAddress('::ffff:127.0.0.1'), 'mapped loopback');
  CheckTrue(IsLoopbackAddress('::FFFF:127.0.0.2'), 'mapped upper hex');
  CheckTrue(IsLoopbackAddress('LOCALHOST'), 'localhost upper');
  CheckTrue(IsLoopbackAddress('LocalHost'), 'localhost mixed');
  CheckTrue(not IsLoopbackAddress('::ffff:192.168.1.1'), 'mapped non-loopback');
  CheckTrue(not IsLoopbackAddress('::ffff:'), 'mapped empty tail');
  CheckTrue(not IsLoopbackAddress('::ffff:127.example.com'), 'mapped hostname');
end;

{ M14-L5-②: LAN 绑定分类纯面——回环/通配/LAN/空四类互斥且穷尽 }
procedure TestLanBindClass;
begin
  CheckTrue(LanBindClass('127.0.0.1') = lbLoopback, 'loopback class');
  CheckTrue(LanBindClass('127.0.0.2') = lbLoopback, 'loopback range class');
  CheckTrue(LanBindClass('localhost') = lbLoopback, 'localhost class');
  CheckTrue(LanBindClass('::1') = lbLoopback, 'ipv6 loopback class');
  CheckTrue(LanBindClass('0.0.0.0') = lbWildcard, 'ipv4 wildcard class');
  CheckTrue(LanBindClass('::') = lbWildcard, 'ipv6 wildcard class');
  CheckTrue(LanBindClass('192.168.1.10') = lbLan, 'lan class');
  CheckTrue(LanBindClass('10.0.0.5') = lbLan, 'cgn class is lan');
  CheckTrue(LanBindClass('example.com') = lbLan, 'hostname class is lan');
  CheckTrue(LanBindClass('') = lbEmpty, 'empty class');
  CheckTrue(LanBindClass('  0.0.0.0  ') = lbWildcard, 'wildcard trims');
  CheckTrue(LanBindClass('127.example.com') = lbLan, '127 prefix hostname is lan');
end;

{ M14-L5-②: 同机可拨 host——通配/空回环回，其余原值 }
procedure TestLanDialHost;
begin
  CheckEqual('127.0.0.1', LanDialHost('0.0.0.0'), 'wildcard dials loopback');
  CheckEqual('127.0.0.1', LanDialHost('::'), 'ipv6 wildcard dials loopback');
  CheckEqual('127.0.0.1', LanDialHost(''), 'empty dials loopback');
  CheckEqual('192.168.1.10', LanDialHost('192.168.1.10'), 'lan dials itself');
  CheckEqual('127.0.0.2', LanDialHost('127.0.0.2'), 'loopback dials itself');
  CheckEqual('example.com', LanDialHost('  example.com '), 'hostname trims');
end;

{ M14-L5-②: 非回环分支与 not IsLoopbackAddress 逐字同义（含空串） }
procedure TestLanBindIsNonLoopback;
const
  Addrs: array[0..9] of string = ('', '127.0.0.1', '127.0.0.2', 'localhost',
    '::1', '0.0.0.0', '::', '192.168.1.10', '10.0.0.5', 'example.com');
var
  I: Integer;
begin
  for I := 0 to High(Addrs) do
    CheckTrue(LanBindIsNonLoopback(Addrs[I]) = (not IsLoopbackAddress(Addrs[I])),
      'non-loopback agrees: [' + Addrs[I] + ']');
  CheckTrue(LanBindIsNonLoopback('0.0.0.0'), 'wildcard is non-loopback');
  CheckFalse(LanBindIsNonLoopback('127.0.0.1'), 'loopback is not non-loopback');
end;

{ M14-L5-② T-X2：远端端点纯解析（只认 --addr/--port；缺席即本地态，
  显式远端须双给；未知/重复/空值/非法端口一律 False）。 }
procedure TestParseTcpEndpointOptions;
var
  AAddr, AErr: string;
  APort: UInt16;
  HasTcp: Boolean;
begin
  CheckTrue(ParseTcpEndpointOptions([], AAddr, APort, HasTcp, AErr)
    and (not HasTcp), 'absent is local');
  CheckTrue(ParseTcpEndpointOptions(['--addr', '192.168.1.2', '--port', '18923'],
    AAddr, APort, HasTcp, AErr) and HasTcp
    and (AAddr = '192.168.1.2') and (APort = 18923), 'explicit pair passes');
  CheckFalse(ParseTcpEndpointOptions(['--addr', '192.168.1.2'],
    AAddr, APort, HasTcp, AErr), 'single addr rejected');
  CheckFalse(ParseTcpEndpointOptions(['--port', '18923'],
    AAddr, APort, HasTcp, AErr), 'single port rejected');
  CheckFalse(ParseTcpEndpointOptions(['--addr', 'a', '--addr', 'b', '--port', '1'],
    AAddr, APort, HasTcp, AErr), 'dup addr rejected');
  CheckFalse(ParseTcpEndpointOptions(['--addr', '', '--port', '1'],
    AAddr, APort, HasTcp, AErr), 'empty addr rejected');
  CheckFalse(ParseTcpEndpointOptions(['--addr', 'a', '--port', '0'],
    AAddr, APort, HasTcp, AErr), 'zero port rejected');
  CheckFalse(ParseTcpEndpointOptions(['--bogus'],
    AAddr, APort, HasTcp, AErr), 'unknown flag rejected');
end;

{ P2-15 tui 跟随链路覆盖纯解析（空即缺省；重复/空值/未知一律 False，
  与 TcpEndpoint 同 strict 族）+ P2-30 TCP 臂（`--addr/--port` 须双给，
  复用远端端点同语义同文案；`--uds` 与 TCP 臂互斥）。 }
procedure TestParseTuiOptions;
var
  AUds, AAddr, AErr: string;
  APort: UInt16;
  AHasTcp: Boolean;
begin
  CheckTrue(ParseTuiOptions([], AUds, AAddr, APort, AHasTcp, AErr) and
    (AUds = '') and (not AHasTcp),
    'absent is default');
  CheckTrue(ParseTuiOptions(['--uds', '/tmp/x.sock'], AUds, AAddr, APort,
    AHasTcp, AErr) and (AUds = '/tmp/x.sock') and (not AHasTcp),
    'explicit path passes');
  CheckFalse(ParseTuiOptions(['--uds', '--uds', 'a'], AUds, AAddr, APort,
    AHasTcp, AErr),
    'dup uds rejected');
  CheckFalse(ParseTuiOptions(['--uds'], AUds, AAddr, APort, AHasTcp, AErr),
    'missing value rejected');
  CheckFalse(ParseTuiOptions(['--uds', '  '], AUds, AAddr, APort, AHasTcp,
    AErr),
    'blank path rejected');
  CheckFalse(ParseTuiOptions(['--bogus'], AUds, AAddr, APort, AHasTcp, AErr),
    'unknown flag rejected');
  CheckTrue(ParseTuiOptions(['--addr', '127.0.0.1', '--port', '18923'], AUds,
    AAddr, APort, AHasTcp, AErr) and AHasTcp and (AAddr = '127.0.0.1') and
    (APort = 18923),
    'tcp pair passes');
  CheckFalse(ParseTuiOptions(['--addr', 'a'], AUds, AAddr, APort, AHasTcp,
    AErr),
    'tcp addr alone rejected');
  CheckFalse(ParseTuiOptions(['--port', '18923'], AUds, AAddr, APort, AHasTcp,
    AErr),
    'tcp port alone rejected');
  CheckFalse(ParseTuiOptions(['--uds', 'a', '--addr', 'h', '--port', '1'],
    AUds, AAddr, APort, AHasTcp, AErr),
    'uds tcp exclusive');
  CheckFalse(ParseTuiOptions(['--addr', 'a', '--addr', 'b', '--port', '1'],
    AUds, AAddr, APort, AHasTcp, AErr),
    'dup addr rejected');
  CheckFalse(ParseTuiOptions(['--addr', 'h', '--port', '0'],
    AUds, AAddr, APort, AHasTcp, AErr),
    'zero port rejected');
  CheckFalse(ParseTuiOptions(['x.sock'], AUds, AAddr, APort, AHasTcp, AErr),
    'positional refused');
end;

{ P2-15 tui 跟随链路覆盖分发（`tui --uds` 进新解析；未知/重复/空值
  一律用法错 1，不进 TUI；旧裸 `tui` 零 Rest 路径不动——非 TTY 下
  仍走 launch B170 退出 2，不断言其值，只断言非常驻 1/0 误判；
  `--local` 在 tui 面无装配意图，按未知项拒）+ P2-30 TCP 臂
  （单给/互斥/非法端口一律 1；双给进 TCP 装配（非 TTY 下 B170 退出 2，
  与裸 tui 同形——不断言装配内，只断言分发出臂）。 }
procedure TestTuiUdsDispatch;
begin
  CheckEqual(Int64(1), Int64(RunCli(['tui', '--bogus'])),
    'tui unknown flag -> 1');
  CheckEqual(Int64(1), Int64(RunCli(['tui', '--uds'])),
    'tui missing value -> 1');
  CheckEqual(Int64(1), Int64(RunCli(['tui', '--uds', '  '])),
    'tui blank path -> 1');
  CheckEqual(Int64(1), Int64(RunCli(['tui', '--uds', 'a', '--uds', 'b'])),
    'tui dup uds -> 1');
  CheckEqual(Int64(1), Int64(RunCli(['tui', '--addr', '127.0.0.1'])),
    'tui tcp addr alone -> 1');
  CheckEqual(Int64(1), Int64(RunCli(['tui', '--port', '18923'])),
    'tui tcp port alone -> 1');
  CheckEqual(Int64(1), Int64(RunCli(['tui', '--uds', 'a', '--addr', 'h',
    '--port', '1'])),
    'tui uds tcp exclusive -> 1');
  CheckEqual(Int64(1), Int64(RunCli(['tui', '--addr', 'h', '--port', '0'])),
    'tui tcp zero port -> 1');
  CheckEqual(Int64(1), Int64(RunCli(['tui', 'junk'])),
    'tui positional -> 1');
  CheckEqual(Int64(1), Int64(RunCli(['tui', '--local'])),
    'tui local flag refused -> 1');
end;

{ M14-L5-② T-X2：state 兼容体远端加性（--session 必需保持；--addr/--port
  须双给；旧三件行为零变）。 }
procedure TestParseStateOptionsTcp;
var
  ASess, AAddr, AErr: string;
  APort: UInt16;
  HasTcp: Boolean;
begin
  CheckTrue(ParseStateOptionsTcp(['--session', 's1'],
    ASess, AAddr, APort, HasTcp, AErr) and (ASess = 's1')
    and (not HasTcp), 'session only stays local');
  CheckTrue(ParseStateOptionsTcp(['--session', 's1', '--addr', '10.0.0.2', '--port', '99'],
    ASess, AAddr, APort, HasTcp, AErr) and HasTcp
    and (ASess = 's1') and (AAddr = '10.0.0.2') and (APort = 99),
    'session plus pair reaches tcp');
  CheckFalse(ParseStateOptionsTcp(['--session', 's1', '--addr', '10.0.0.2'],
    ASess, AAddr, APort, HasTcp, AErr), 'session plus single addr rejected');
  CheckFalse(ParseStateOptionsTcp([],
    ASess, AAddr, APort, HasTcp, AErr), 'missing session rejected');
end;

{ T-32：rewind 旗标纯解析（--session + --to 必需；n≥0；strict 同族）。 }
procedure TestParseRewindOptions;
var
  ASess, AErr: string;
  ATo: Integer;
begin
  CheckTrue(ParseRewindOptions(['--session', 's1', '--to', '2'],
    ASess, ATo, AErr) and (ASess = 's1') and (ATo = 2),
    'session plus to passes');
  CheckTrue(ParseRewindOptions(['--to', '0', '--session', 's1'],
    ASess, ATo, AErr) and (ATo = 0), 'to zero passes');
  CheckFalse(ParseRewindOptions([],
    ASess, ATo, AErr), 'missing both rejected');
  CheckEqual(CliSessionRequiredText, AErr, 'missing session text');
  CheckFalse(ParseRewindOptions(['--session', 's1'],
    ASess, ATo, AErr), 'missing to rejected');
  CheckEqual(CliRewindToRequiredText, AErr, 'missing to text');
  CheckFalse(ParseRewindOptions(['--session', 's1', '--session', 's2', '--to', '1'],
    ASess, ATo, AErr), 'dup session rejected');
  CheckEqual(CliDuplicateText('--session'), AErr, 'dup session text');
  CheckFalse(ParseRewindOptions(['--session', 's1', '--to', '1', '--to', '2'],
    ASess, ATo, AErr), 'dup to rejected');
  CheckEqual(CliDuplicateText('--to'), AErr, 'dup to text');
  CheckFalse(ParseRewindOptions(['--session', 's1', '--to', 'x'],
    ASess, ATo, AErr), 'non-integer to rejected');
  CheckEqual(CliRewindToInvalidText('x'), AErr, 'non-integer to text');
  CheckFalse(ParseRewindOptions(['--session', 's1', '--to', '-1'],
    ASess, ATo, AErr), 'negative to rejected');
  CheckFalse(ParseRewindOptions(['--session', 's1', '--to', ''],
    ASess, ATo, AErr), 'empty to rejected');
  CheckEqual(CliRequiresNonEmptyText('--to'), AErr, 'empty to text');
  CheckFalse(ParseRewindOptions(['--session', 's1', '--to'],
    ASess, ATo, AErr), 'missing to value rejected');
  CheckEqual(CliRequiresValueText('--to'), AErr, 'missing to value text');
  CheckFalse(ParseRewindOptions(['--session', 's1', '--to', '1', '--bogus'],
    ASess, ATo, AErr), 'unknown flag rejected');
  CheckEqual(CliUnknownRewindFlagText('--bogus'), AErr,
    'unknown flag text');
end;

{ R906/R907：replay 旗标纯解析——位置 id / --session 二选一，--list 与
  --verify 互斥，缺省 = verify 最新一条；--all 全量校验，--against-session
  追加会话真源对账。 }
procedure TestParseReplayOptions;
var
  Sess, Turn, Err: string;
  List, Verify, All, Against: Boolean;
begin
  CheckTrue(ParseReplayOptions(['idea'], Sess, Turn, List, Verify, All,
    Against, Err), 'positional session passes');
  CheckEqual('idea', Sess, 'positional session value');
  CheckFalse(List, 'positional default not list');
  CheckTrue(Verify, 'positional default verify');
  CheckFalse(All, 'positional default not all');
  CheckFalse(Against, 'positional default not against');

  CheckTrue(ParseReplayOptions(['--session', 's1', '--list'],
    Sess, Turn, List, Verify, All, Against, Err) and (Sess = 's1') and List and
    (not Verify) and (Turn = ''), 'list mode passes');

  CheckTrue(ParseReplayOptions(['s1', '--turn', 'm1'],
    Sess, Turn, List, Verify, All, Against, Err) and (Sess = 's1') and
    (Turn = 'm1') and Verify, 'turn selection passes');

  CheckTrue(ParseReplayOptions(['--session', 's1', '--verify'],
    Sess, Turn, List, Verify, All, Against, Err) and Verify,
    'explicit verify passes');

  CheckTrue(ParseReplayOptions(['s1', '--all'],
    Sess, Turn, List, Verify, All, Against, Err) and All and Verify and
    (not List), 'all mode passes');

  CheckTrue(ParseReplayOptions(['s1', '--all', '--against-session'],
    Sess, Turn, List, Verify, All, Against, Err) and All and Against and
    Verify, 'all + against passes');

  CheckTrue(ParseReplayOptions(['s1', '--against-session'],
    Sess, Turn, List, Verify, All, Against, Err) and Against and Verify,
    'single against passes');

  CheckFalse(ParseReplayOptions([], Sess, Turn, List, Verify, All,
    Against, Err), 'missing session rejected');
  CheckEqual(CliSessionRequiredText, Err, 'missing session text');

  CheckFalse(ParseReplayOptions(['--session', 's1', 's2'],
    Sess, Turn, List, Verify, All, Against, Err), 'two sessions rejected');
  CheckFalse(ParseReplayOptions(['--session', 's1', '--session', 's2'],
    Sess, Turn, List, Verify, All, Against, Err), 'dup session rejected');
  CheckEqual(CliDuplicateText('--session'), Err, 'dup session text');
  CheckFalse(ParseReplayOptions(['s1', '--turn', 'm1', '--turn', 'm2'],
    Sess, Turn, List, Verify, All, Against, Err), 'dup turn rejected');
  CheckEqual(CliDuplicateText('--turn'), Err, 'dup turn text');
  CheckFalse(ParseReplayOptions(['s1', '--list', '--list'],
    Sess, Turn, List, Verify, All, Against, Err), 'dup list rejected');
  CheckFalse(ParseReplayOptions(['s1', '--verify', '--verify'],
    Sess, Turn, List, Verify, All, Against, Err), 'dup verify rejected');
  CheckFalse(ParseReplayOptions(['s1', '--all', '--all'],
    Sess, Turn, List, Verify, All, Against, Err), 'dup all rejected');
  CheckEqual(CliDuplicateText('--all'), Err, 'dup all text');
  CheckFalse(ParseReplayOptions(['s1', '--against-session',
    '--against-session'], Sess, Turn, List, Verify, All, Against, Err),
    'dup against rejected');
  CheckFalse(ParseReplayOptions(['s1', '--list', '--verify'],
    Sess, Turn, List, Verify, All, Against, Err), 'list+verify rejected');
  CheckFalse(ParseReplayOptions(['s1', '--all', '--list'],
    Sess, Turn, List, Verify, All, Against, Err), 'all+list rejected');
  CheckFalse(ParseReplayOptions(['s1', '--all', '--turn', 'm1'],
    Sess, Turn, List, Verify, All, Against, Err), 'all+turn rejected');
  CheckFalse(ParseReplayOptions(['s1', '--list', '--against-session'],
    Sess, Turn, List, Verify, All, Against, Err), 'list+against rejected');
  CheckFalse(ParseReplayOptions(['s1', '--turn'],
    Sess, Turn, List, Verify, All, Against, Err), 'missing turn value rejected');
  CheckEqual(CliRequiresValueText('--turn'), Err, 'missing turn value text');
  CheckFalse(ParseReplayOptions(['s1', '--turn', ''],
    Sess, Turn, List, Verify, All, Against, Err), 'empty turn rejected');
  CheckEqual(CliRequiresNonEmptyText('--turn'), Err, 'empty turn text');
  CheckFalse(ParseReplayOptions(['s1', '--bogus'],
    Sess, Turn, List, Verify, All, Against, Err), 'unknown flag rejected');
  CheckEqual('unknown replay flag: --bogus', Err, 'unknown flag text');
end;

{ R913：verify 修复旗标纯解析——dry-run 与 --apply 互斥；重复即拒；
  两者皆缺 = 普通只读体检。 }
procedure TestParseVerifyOptions;
var
  Sess, Err: string;
  Plan, Apply: Boolean;
begin
  CheckTrue(ParseVerifyOptions(['--session', 's1'], Sess, Plan, Apply, Err)
    and (Sess = 's1') and (not Plan) and (not Apply), 'plain verify');
  CheckTrue(ParseVerifyOptions(['--session', 's1', '--repair-plan'],
    Sess, Plan, Apply, Err) and Plan and (not Apply), 'repair-plan');
  CheckTrue(ParseVerifyOptions(['--session', 's1', '--apply'],
    Sess, Plan, Apply, Err) and Plan and Apply, 'apply');
  CheckFalse(ParseVerifyOptions(['--session', 's1', '--repair-plan', '--apply'],
    Sess, Plan, Apply, Err), 'plan+apply rejected');
  CheckFalse(ParseVerifyOptions(['--session', 's1', '--repair-plan',
    '--repair-plan'], Sess, Plan, Apply, Err), 'dup plan rejected');
  CheckEqual(CliDuplicateText('--repair-plan'), Err, 'dup plan text');
  CheckFalse(ParseVerifyOptions(['--session', 's1', '--apply', '--apply'],
    Sess, Plan, Apply, Err), 'dup apply rejected');
  CheckFalse(ParseVerifyOptions([], Sess, Plan, Apply, Err),
    'missing session rejected');
  CheckEqual(CliSessionRequiredText, Err, 'missing session text');
  CheckFalse(ParseVerifyOptions(['--session', 's1', '--bogus'],
    Sess, Plan, Apply, Err), 'unknown flag rejected');
end;

{ B164 red: daemon 选项纯解析必须 strict——重复 last-wins 静默绑错端口/
  地址是真 bug（daemon 本体阻塞不可 e2e，纯函数直测；B161/B162 先例） }
procedure TestParseServerDaemonOptions;
var
  AAddr, AUds, AErr: string;
  APort: UInt16;
  HasTcp: Boolean;
begin
  CheckTrue(ParseServerDaemonOptions([], AAddr, APort, AUds, HasTcp, AErr)
    and (AAddr = '127.0.0.1') and (APort = 0) and (AUds = '') and (not HasTcp),
    'defaults: loopback + ephemeral port, no uds');
  CheckTrue(ParseServerDaemonOptions(['--addr', '0.0.0.0', '--port', '8080'],
    AAddr, APort, AUds, HasTcp, AErr) and (AAddr = '0.0.0.0') and (APort = 8080) and HasTcp,
    'explicit addr+port pass through');
  CheckTrue(ParseServerDaemonOptions(['--uds', PathJoin2(GetTempDir, 'x.sock')],
    AAddr, APort, AUds, HasTcp, AErr) and (AUds = PathJoin2(GetTempDir, 'x.sock')) and (not HasTcp), 'uds passes through');
  CheckFalse(ParseServerDaemonOptions(['--port', '8080', '--port', '9090'],
    AAddr, APort, AUds, HasTcp, AErr), 'dup --port rejected');
  CheckFalse(ParseServerDaemonOptions(['--addr', 'a', '--addr', 'b'],
    AAddr, APort, AUds, HasTcp, AErr), 'dup --addr rejected');
  CheckFalse(ParseServerDaemonOptions(['--uds', 'a', '--uds', 'b'],
    AAddr, APort, AUds, HasTcp, AErr), 'dup --uds rejected');
  CheckFalse(ParseServerDaemonOptions(['--addr', ''],
    AAddr, APort, AUds, HasTcp, AErr), 'empty --addr rejected');
  CheckFalse(ParseServerDaemonOptions(['--uds', ''],
    AAddr, APort, AUds, HasTcp, AErr), 'empty --uds rejected');
  CheckFalse(ParseServerDaemonOptions(['--port', 'nope'],
    AAddr, APort, AUds, HasTcp, AErr), 'bad --port rejected');
  { B183 red: 显式 --port 0 ≡ 缺省 0（B174 explicit==default 放行先例；
    同 parser 显式缺省 --addr 照放）。实现前 StrToUInt16Safe 把 '0'
    与垃圾同归 0，一律 invalid 红。daemon 本体阻塞不可 e2e，
    纯函数直测（B164 先例）；真二进制复探覆盖起服务。 }
  CheckTrue(ParseServerDaemonOptions(['--port', '0'],
    AAddr, APort, AUds, HasTcp, AErr) and (APort = 0) and HasTcp, 'explicit --port 0 allowed');
  CheckTrue(ParseServerDaemonOptions(['--port', '00'],
    AAddr, APort, AUds, HasTcp, AErr) and (APort = 0) and HasTcp, 'all-zero --port allowed');
  { pin：垃圾仍拒（空/字母/越界/负号/空格；'nope' 腿已在上） }
  CheckFalse(ParseServerDaemonOptions(['--port', ''],
    AAddr, APort, AUds, HasTcp, AErr), 'empty --port rejected');
  CheckFalse(ParseServerDaemonOptions(['--port', 'abc'],
    AAddr, APort, AUds, HasTcp, AErr), 'alpha --port rejected');
  CheckFalse(ParseServerDaemonOptions(['--port', '65536'],
    AAddr, APort, AUds, HasTcp, AErr), 'overflow --port rejected');
  CheckFalse(ParseServerDaemonOptions(['--port', '-1'],
    AAddr, APort, AUds, HasTcp, AErr), 'negative --port rejected');
  CheckFalse(ParseServerDaemonOptions(['--bogus'],
    AAddr, APort, AUds, HasTcp, AErr), 'unknown option rejected');
  { B167 red: --uds with --addr/--port leaves addr/port silently dead
    (UDS branch wins); contradictory combo must be a usage error }
  CheckFalse(ParseServerDaemonOptions(['--uds', PathJoin2(GetTempDir, 'a.sock'), '--addr', '0.0.0.0'],
    AAddr, APort, AUds, HasTcp, AErr), 'uds+addr rejected');
  CheckFalse(ParseServerDaemonOptions(['--port', '8080', '--uds', PathJoin2(GetTempDir, 'a.sock')],
    AAddr, APort, AUds, HasTcp, AErr), 'uds+port rejected');
end;

{ R174：密钥文件路径的诊断脱敏。普通路径保持可读；secret-like 值只留末 4。 }
procedure TestSecretDisplayPath;
begin
  CheckEqual('/home/u/.keys/openai', SecretDisplayPath('/home/u/.keys/openai'),
    'ordinary absolute path unchanged');
  CheckEqual('keys/openai', SecretDisplayPath('keys/openai'),
    'ordinary relative path unchanged');
  CheckEqual('****', SecretDisplayPath('sk-1'), 'short sk value fully masked');
  CheckEqual('****************1b4d', SecretDisplayPath('sk-LIVE-9f3a7c2e1b4d'),
    'sk value keeps last 4');
  CheckEqual('***_abc', SecretDisplayPath('ghp_abc'), 'short ghp value keeps last 4');
  CheckTrue(Pos('Bearer', SecretDisplayPath('Bearer abcdefgh')) = 0,
    'bearer prefix hidden');
  CheckTrue(Pos('token=', SecretDisplayPath('token=abcdefgh')) = 0,
    'token= prefix hidden');
  CheckEqual('mykey', SecretDisplayPath('mykey'), 'bare filename unchanged');
end;

procedure TestCliM11Completion;
begin
  CheckEqual(Int64(0), Int64(RunCli(['completion', 'bash'])), 'completion bash -> 0');
  CheckEqual(Int64(0), Int64(RunCli(['completion', 'zsh'])), 'completion zsh -> 0');
  CheckEqual(Int64(5), Int64(RunCli(['completion', 'fish'])), 'completion unsupported -> 5');
  CheckEqual(Int64(1), Int64(RunCli(['completion'])), 'completion missing shell -> 1');
  { B169 red: completion takes exactly one shell; extras silently ignored }
  CheckEqual(Int64(1), Int64(RunCli(['completion', 'bash', 'extra'])),
    'completion extra -> 1');
end;

{ M9 S3: 无 --config 旗标时自动发现用户级配置 }
{ D3：schema↔allowlist 双表一致（CONTRACT §12 取舍书面钉住）——遍历 live schema，
  闭集 7 键 env 关闭，其余 39 键 env 放行（含 L6 hub5/exec2）；任一漂移即红。 }
procedure TestEnvAllowlistSchemaConsistency;
var
  S: TConfigSchema;
  I: Integer;
  ClosedCount, AllowedCount: Integer;
  function IsClosedKey(const K: string): Boolean;
  begin
    Result := (K = 'schema_version') or
      (K = 'provider.rate_per_second') or (K = 'provider.rate_burst') or
      (K = 'provider.throttle_max_wait_ms') or (K = 'provider.hedge_delay_ms') or
      (K = 'provider.fallback') or (K = 'runtime.doom_loop_threshold') or
      (K = 'share') or
      { R-B39：规则可放宽裁决 → env 关闭（与项目层禁入同族）。 }
      (K = 'permission.rules') or
      { F01：模式可放宽裁决（bypass）→ env 关闭。 }
      (K = 'permission.mode');
  end;
begin
  S := BuildCliConfigSchema;
  CheckEqual(95, Length(S), 'schema 95 keys (schema_version1 + 39 + write_allowlist1 + permission.profile1 + permission.mode1 + permission.rules1 + L6 hub5/exec2 + E quota1 + F-B oom1 + T-25 34 + T4.5 keybinds2 + F05a compaction6)');
  ClosedCount := 0;
  AllowedCount := 0;
  for I := 0 to High(S) do
    if IsClosedKey(LowerCase(S[I].Key)) then
    begin
      CheckFalse(EnvOverlayAllowed(S[I].Key), 'closed: ' + S[I].Key);
      Inc(ClosedCount);
    end
    else
    begin
      CheckTrue(EnvOverlayAllowed(S[I].Key), 'allowed: ' + S[I].Key);
      Inc(AllowedCount);
    end;
  CheckEqual(10, ClosedCount, 'ten closed keys (+ schema_version + permission.rules/mode)');
  CheckEqual(85, AllowedCount, 'eighty-five allowed keys (42 + permission.profile 1 + T-25 34 + T4.5 2 + F05a 6)');
end;

{ === L6 codeServer888：七键 schema 面（存在性 + 钳制 + 枚举 + 计数 46） ===
  E-series T-E5：八键（+ CPU 配额 tools.exec_cpu_quota_pct，计数 47）。
  M14-L6 F-B：九键（+ 子进程 OOM 分数 tools.exec_oom_score_adj，计数 48）。
  T-25：扩展键 34 个由 ExtendedConfigSchema 追加（计数 82）。
  T4.5：keybinds.command_palette / keybinds.help 两键（计数 84）。
  LR-44：schema_version 一键（计数 94，F01 +permission.mode、F05a +6 compaction）。 }
procedure TestHubExecSchemaKeys;
var
  S: TConfigSchema;
  I, Found: Integer;
  function FindRule(const K: string): TConfigRule;
  var
    J: Integer;
  begin
    for J := 0 to High(S) do
      if LowerCase(S[J].Key) = K then
        Exit(S[J]);
    Result.Key := '';
  end;
begin
  S := BuildCliConfigSchema;
  CheckEqual(95, Length(S), 'schema 95 keys (schema_version1 + write_allowlist1 + permission.profile1 + permission.mode1 + permission.rules1 + F-B oom1 + T-25 34 + T4.5 2 + F05a 6)');
  CheckTrue(FindRule('tools.write_allowlist').Kind = cvStrArray,
    'write_allowlist str array');
  CheckTrue(FindRule('hub.transport').Kind = cvStr, 'transport str');
  CheckEqual(4, Length(FindRule('hub.transport').Enum), 'transport enum four');
  CheckEqual('auto', FindRule('hub.transport').Enum[0], 'transport default first');
  CheckEqual(Int64(1), FindRule('hub.heartbeat_s').Min, 'heartbeat min');
  CheckEqual(Int64(120), FindRule('hub.heartbeat_s').Max, 'heartbeat max');
  CheckEqual(Int64(0), FindRule('tools.exec_mem_limit_mb').Min, 'mem min unset');
  CheckEqual(Int64(8192), FindRule('tools.exec_mem_limit_mb').Max, 'mem max');
  CheckEqual(Int64(3600), FindRule('tools.exec_cpu_limit_s').Max, 'cpu max');
  CheckEqual(Int64(0), FindRule('tools.exec_cpu_quota_pct').Min, 'quota min off');
  CheckEqual(Int64(400), FindRule('tools.exec_cpu_quota_pct').Max, 'quota max');
  CheckEqual(Int64(-1000), FindRule('tools.exec_oom_score_adj').Min, 'oom min (F-B)');
  CheckEqual(Int64(1000), FindRule('tools.exec_oom_score_adj').Max, 'oom max (F-B)');
  Found := 0;
  for I := 0 to High(S) do
    if (LowerCase(S[I].Key) = 'hub.enabled') or
       (LowerCase(S[I].Key) = 'hub.url') or
       (LowerCase(S[I].Key) = 'hub.backoff_s') then
      Inc(Found);
  CheckEqual(3, Found, 'bool/url/backoff present');
end;

procedure TestCliAutoDiscoverConfig;
var
  Home: string;
  NameAnsi, HomeAnsi: AnsiString;
begin
  Home := PathJoinN([CfgBase(), 'home-' + IntToStr(GetTickCount64 mod 1000000)]);
  MkdirAll(Home, PermDirDefault);
  WriteFileText(PathJoinN([Home, 'config.toml']),
    '[agent]' + #10 +
    'max_rounds = 1' + #10, PermDefault);
  HomeAnsi := AnsiString(Home);
  NameAnsi := 'CODE888_HOME';
  platform_env_set(PAnsiChar(NameAnsi), PAnsiChar(HomeAnsi));
  try
    CheckEqual(Int64(0), Int64(RunCli(['version'])), 'auto-discovered good config -> 0');

    { 用户级坏配置：version 自救（LR-31），其余命令仍 exit 3 }
    WriteFileText(PathJoinN([Home, 'config.toml']),
      'key = [unclosed' + #10, PermDefault);
    CheckEqual(Int64(0), Int64(RunCli(['version'])),
      'auto-discovered bad config version self-rescues -> 0 (LR-31)');
    CheckEqual(Int64(3), Int64(RunCli(['session', 'list'])),
      'auto-discovered bad config blocks data commands -> 3');
  finally
    platform_env_unset(PAnsiChar(NameAnsi));
    try
      RemoveAll(Home);
    except
    end;
  end;
end;

{ B168 red: session-open IO 失败必须 fail-closed 干净退出 2，而不是未处理
  异常 backtrace（B165 同类；崩溃面仅 OpenOrCreate 写路径 analyze/-s，
  读路径 -r/-c 早已 fail-closed 不动） }
{ H15（2026-11-26 全仓审查）：**用户层与项目层候选重合时不得按项目层拒绝**。
  场景：cwd 就在用户配置目录内（`cd ~/.code888` 之类），此时
  `$CODE888_HOME/config.toml` 与 `$CWD/.code888/config.toml` 是同一文件。
  旧行为：该文件被登记两次，`LayerIndexOf` 返回首个（用户层）索引，cli 据此
  把它当项目层校验 ⇒ 用户配置含 permission.profile 等禁键时所有命令 exit 3。
  本门：cwd = 用户配置目录的父目录，让两个候选重合，断言 exit 0。 }
procedure TestCliUserConfigNotTreatedAsProject;
var
  Home, PrevCwd, CfgDir: string;
  NameAnsi, HomeAnsi: AnsiString;
begin
  Home := PathJoinN([CfgBase(), 'h15-' + IntToStr(GetTickCount64 mod 1000000)]);
  CfgDir := PathJoinN([Home, '.code888']);
  MkdirAll(CfgDir, PermDirDefault);
  WriteFileText(PathJoinN([CfgDir, 'config.toml']),
    'permission.profile = "workspace"' + #10, PermDefault);
  HomeAnsi := AnsiString(CfgDir);
  NameAnsi := 'CODE888_HOME';
  platform_env_set(PAnsiChar(NameAnsi), PAnsiChar(HomeAnsi));
  PrevCwd := GetCurrentDir;
  try
    SetCurrentDir(Home);
    CheckEqual(Int64(0), Int64(RunCli(['version'])),
      'H15: user config at cwd must not be judged as project layer');
  finally
    SetCurrentDir(PrevCwd);
    platform_env_unset(PAnsiChar(NameAnsi));
    try
      RemoveAll(Home);
    except
    end;
  end;
end;

procedure TestCliSessionBadHome;
var
  Dir: string;
  NameAnsi, BlockerAnsi: AnsiString;
begin
  Dir := PathJoinN([CfgBase(), 'blkd-' + IntToStr(GetTickCount64 mod 1000000)]);
  MkdirAll(Dir, PermDirDefault);
  WriteFileText(PathJoinN([Dir, 'blocker']), 'not a dir' + #10, PermDefault);
  NameAnsi := 'CODE888_HOME';
  BlockerAnsi := AnsiString(PathJoinN([Dir, 'blocker']));
  platform_env_set(PAnsiChar(NameAnsi), PAnsiChar(BlockerAnsi));
  try
    CheckEqual(Int64(2), Int64(RunCli(['analyze', 'hi'])), 'analyze bad home -> 2');
    CheckEqual(Int64(2), Int64(RunCli(['-s', 'x'])), 'session-id bad home -> 2');
  finally
    platform_env_unset(PAnsiChar(NameAnsi));
    try
      RemoveAll(Dir);
    except
    end;
  end;
end;

{ B171 red: turn 内会话持久 IO 失败必须 fail-closed 干净退出 2，而不是未处理
  异常 backtrace（B168 只守住 open 点；RecordExecContext/SaveMeta 与
  RunTurnText/AppendEvent 的盘写在 open 之后，inner except 仅接 ERuntimeError）。
  手法：先真跑一轮建会话，再将会话目录 chmod 只读 → 第二轮 open 成功、
  turn 内盘写必败（对照 session 门测 TestAppendReadonlyFails 同手法） }
procedure TestCliAnalyzeMidTurnPersistFailClosed;
var
  Home, WKey, PDir: string;
  NameAnsi, HomeAnsi: AnsiString;
  procedure MakeReadOnly;
  begin
    { 目录去写（禁新建）+ 存量文件去写（禁追写/截断）：open 成功、
      turn 内盘写必败。目录留 x 以保证遍历/IsDir 正常 }
    try
      Chmod(PDir, TFilePermission(PermOwnerRead or PermOwnerExec));
    except
    end;
    try
      Chmod(PathJoin2(PDir, 'events.jsonl'), TFilePermission(PermOwnerRead));
    except
    end;
    try
      Chmod(PathJoin2(PDir, 'meta.json'), TFilePermission(PermOwnerRead));
    except
    end;
  end;
  procedure MakeWritable;
  begin
    try
      Chmod(PDir, PermDirDefault);
    except
    end;
    try
      Chmod(PathJoin2(PDir, 'events.jsonl'), PermDefault);
    except
    end;
    try
      Chmod(PathJoin2(PDir, 'meta.json'), PermDefault);
    except
    end;
  end;
begin
  Home := PathJoinN([CfgBase(), 'anlmid-' + IntToStr(GetTickCount64 mod 1000000)]);
  MkdirAll(Home, PermDirDefault);
  NameAnsi := 'CODE888_HOME';
  HomeAnsi := AnsiString(Home);
  platform_env_set(PAnsiChar(NameAnsi), PAnsiChar(HomeAnsi));
  try
    CheckEqual(Int64(0), Int64(RunCli(['analyze', 'hello'])), 'first turn -> 0');
    WKey := EncodeWorkspaceKey(GetCwd);
    PDir := SessionPersistPath(Home, WKey, 'cli-analyze');
    MakeReadOnly;
    try
      CheckEqual(Int64(2), Int64(RunCli(['analyze', 'hi'])), 'mid-turn persist -> 2');
    finally
      MakeWritable;
    end;
  finally
    platform_env_unset(PAnsiChar(NameAnsi));
    try
      RemoveAll(Home);
    except
    end;
  end;
end;

{ 刀 38：render_mermaid 键 schema——三值合法（auto/on/off）通过；非法枚举 /
  类型不符 → 退出码 3（CLI 层提前拦截） }
procedure TestCliRenderMermaidSchema;
var
  Home: string;
  NameAnsi, HomeAnsi: AnsiString;
begin
  Home := PathJoinN([CfgBase(), 'mrd-' + IntToStr(GetTickCount64 mod 1000000)]);
  MkdirAll(Home, PermDirDefault);
  HomeAnsi := AnsiString(Home);
  NameAnsi := 'CODE888_HOME';
  platform_env_set(PAnsiChar(NameAnsi), PAnsiChar(HomeAnsi));
  try
    WriteFileText(PathJoinN([Home, 'config.toml']),
      'render_mermaid = "off"' + #10, PermDefault);
    CheckEqual(Int64(0), Int64(RunCli(['session', 'list'])), 'off -> 0');
    WriteFileText(PathJoinN([Home, 'config.toml']),
      'render_mermaid = "on"' + #10, PermDefault);
    CheckEqual(Int64(0), Int64(RunCli(['session', 'list'])), 'on -> 0');
    WriteFileText(PathJoinN([Home, 'config.toml']),
      'render_mermaid = "auto"' + #10, PermDefault);
    CheckEqual(Int64(0), Int64(RunCli(['session', 'list'])), 'auto -> 0');
    { 非法枚举 → 3 }
    WriteFileText(PathJoinN([Home, 'config.toml']),
      'render_mermaid = "yes"' + #10, PermDefault);
    CheckEqual(Int64(3), Int64(RunCli(['session', 'list'])), 'bad enum -> 3');
    { 类型不符 → 3 }
    WriteFileText(PathJoinN([Home, 'config.toml']),
      'render_mermaid = 123' + #10, PermDefault);
    CheckEqual(Int64(3), Int64(RunCli(['session', 'list'])), 'wrong type -> 3');
  finally
    platform_env_unset(PAnsiChar(NameAnsi));
    try
      RemoveAll(Home);
    except
    end;
  end;
end;

{ 刀 40：status_line 键 schema——模式枚举两值（builtin/off）通过 + 非法枚举/
  类型 → 退出码 3；status_line_items 数组通过（元素宽容——未知段名 TUI 层
  跳过，不 CLI 拦截）。R923：数组键的类型门与 cvInt/cvBool 同口径（D3
  契约「坏值退出码 3」）——标量/数字配到数组键不再静默回落到默认段集，
  而是 fail-closed 报 expected array。 }
procedure TestCliStatusLineSchema;
var
  Home: string;
  NameAnsi, HomeAnsi: AnsiString;
begin
  Home := PathJoinN([CfgBase(), 'sl-' + IntToStr(GetTickCount64 mod 1000000)]);
  MkdirAll(Home, PermDirDefault);
  HomeAnsi := AnsiString(Home);
  NameAnsi := 'CODE888_HOME';
  platform_env_set(PAnsiChar(NameAnsi), PAnsiChar(HomeAnsi));
  try
    WriteFileText(PathJoinN([Home, 'config.toml']),
      'status_line = "off"' + #10, PermDefault);
    CheckEqual(Int64(0), Int64(RunCli(['session', 'list'])), 'off -> 0');
    WriteFileText(PathJoinN([Home, 'config.toml']),
      'status_line = "builtin"' + #10, PermDefault);
    CheckEqual(Int64(0), Int64(RunCli(['session', 'list'])), 'builtin -> 0');
    { 非法枚举 → 3 }
    WriteFileText(PathJoinN([Home, 'config.toml']),
      'status_line = "auto"' + #10, PermDefault);
    CheckEqual(Int64(3), Int64(RunCli(['session', 'list'])), 'bad enum -> 3');
    { 类型不符 → 3 }
    WriteFileText(PathJoinN([Home, 'config.toml']),
      'status_line = 12' + #10, PermDefault);
    CheckEqual(Int64(3), Int64(RunCli(['session', 'list'])), 'wrong type -> 3');
    { status_line_items：数组（含未知元素）通过——元素宽容，TUI 层跳过 }
    WriteFileText(PathJoinN([Home, 'config.toml']),
      'status_line_items = ["state", "timer", "bogus"]' + #10, PermDefault);
    CheckEqual(Int64(0), Int64(RunCli(['session', 'list'])), 'items array -> 0');
    { R923：数组键类型不符 → 3（与 cvInt/cvBool 同口径，D3 契约兑现） }
    WriteFileText(PathJoinN([Home, 'config.toml']),
      'status_line_items = 12' + #10, PermDefault);
    CheckEqual(Int64(3), Int64(RunCli(['session', 'list'])),
      'items wrong type rejected with exit 3 (R923)');
  finally
    platform_env_unset(PAnsiChar(NameAnsi));
    try
      RemoveAll(Home);
    except
    end;
  end;
end;

{ 刀 48：clipboard 键 schema——四枚举合法、坏值退出 3、坏类型退出 3 }
procedure TestCliClipboardSchema;
var
  Home: string;
  NameAnsi, HomeAnsi: AnsiString;
begin
  Home := PathJoinN([CfgBase(), 'cb-' + IntToStr(GetTickCount64 mod 1000000)]);
  MkdirAll(Home, PermDirDefault);
  HomeAnsi := AnsiString(Home);
  NameAnsi := 'CODE888_HOME';
  platform_env_set(PAnsiChar(NameAnsi), PAnsiChar(HomeAnsi));
  try
    WriteFileText(PathJoinN([Home, 'config.toml']),
      'clipboard = "auto"' + #10, PermDefault);
    CheckEqual(Int64(0), Int64(RunCli(['session', 'list'])), 'auto -> 0');
    WriteFileText(PathJoinN([Home, 'config.toml']),
      'clipboard = "osc52"' + #10, PermDefault);
    CheckEqual(Int64(0), Int64(RunCli(['session', 'list'])), 'osc52 -> 0');
    WriteFileText(PathJoinN([Home, 'config.toml']),
      'clipboard = "external"' + #10, PermDefault);
    CheckEqual(Int64(0), Int64(RunCli(['session', 'list'])), 'external -> 0');
    WriteFileText(PathJoinN([Home, 'config.toml']),
      'clipboard = "off"' + #10, PermDefault);
    CheckEqual(Int64(0), Int64(RunCli(['session', 'list'])), 'off -> 0');
    { 非法枚举 → 3 }
    WriteFileText(PathJoinN([Home, 'config.toml']),
      'clipboard = "bogus"' + #10, PermDefault);
    CheckEqual(Int64(3), Int64(RunCli(['session', 'list'])), 'bad enum -> 3');
    { 类型不符 → 3 }
    WriteFileText(PathJoinN([Home, 'config.toml']),
      'clipboard = 12' + #10, PermDefault);
    CheckEqual(Int64(3), Int64(RunCli(['session', 'list'])), 'wrong type -> 3');
  finally
    platform_env_unset(PAnsiChar(NameAnsi));
    try
      RemoveAll(Home);
    except
    end;
  end;
end;

{ B177 red: 文档化但零实现——--output-last-message 被拼进 prompt 喂给模型
  （实现前首条用户消息为 'hi --output-last-message' 红）。修后剥离；
  承诺语义恰为 plain 缺省（纯剥离零行为差，K82 不发明语义） }
procedure TestCliOutputLastMessageStripped;
var
  Home: string;
  NameAnsi, HomeAnsi: AnsiString;
  Sess: TSession;
  Msg: TMessage;
begin
  Home := PathJoinN([CfgBase(), 'olm-' + IntToStr(GetTickCount64 mod 1000000)]);
  MkdirAll(Home, PermDirDefault);
  NameAnsi := 'CODE888_HOME';
  HomeAnsi := AnsiString(Home);
  platform_env_set(PAnsiChar(NameAnsi), PAnsiChar(HomeAnsi));
  try
    CheckEqual(Int64(0), Int64(RunCli(['analyze', 'hi', '--output-last-message'])), 'analyze runs -> 0');
    Sess := LoadSessionById(Home, 'cli-analyze');
    try
      CheckTrue(Sess.MessageCount >= 1, 'has messages');
      Msg := Sess.GetMessage(0);
      CheckEqual(Ord(mrUser), Ord(Msg.Role), 'first is user');
      CheckTrue(Length(Msg.Parts) >= 1, 'user has parts');
      CheckEqual('hi', Msg.Parts[0].Text, 'prompt not polluted');
    finally
      Sess.Free;
    end;
  finally
    platform_env_unset(PAnsiChar(NameAnsi));
    try
      RemoveAll(Home);
    except
    end;
  end;
end;

{ B178 red: 会话旗标与 analyze 组合被静默吞掉——CONTRACT §6 +
  user-guide 承诺 `-s demo analyze …` 落命名会话，实则 turn 进
  cli-analyze、demo 从未建盘（pain-red.log 真二进制取证）。
  修后 analyze 按 SessMode 消解会话（-s 有则载无则建；-r 仅载；
  -c 续最近），缺省照旧 cli-analyze。 }
procedure TestCliAnalyzeHonorsSessionFlags;
var
  Home: string;
  NameAnsi, HomeAnsi: AnsiString;
  Sess: TSession;
  Msg: TMessage;
  N1: Integer;
  MissingCliAnalyze: Boolean;
begin
  Home := PathJoinN([CfgBase(), 'sfa-' + IntToStr(GetTickCount64 mod 1000000)]);
  MkdirAll(Home, PermDirDefault);
  NameAnsi := 'CODE888_HOME';
  HomeAnsi := AnsiString(Home);
  platform_env_set(PAnsiChar(NameAnsi), PAnsiChar(HomeAnsi));
  try
    { -s 命名会话：turn 落 demo，不碰 cli-analyze }
    CheckEqual(Int64(0), Int64(RunCli(['-s', 'demo', 'analyze', 'hi'])), '-s analyze -> 0');
    Sess := LoadSessionById(Home, 'demo');
    try
      CheckTrue(Sess.MessageCount >= 2, 'demo has turn');
      Msg := Sess.GetMessage(0);
      CheckEqual(Ord(mrUser), Ord(Msg.Role), 'demo first is user');
      CheckTrue(Length(Msg.Parts) >= 1, 'demo user has parts');
      CheckEqual('hi', Msg.Parts[0].Text, 'demo first prompt');
      N1 := Sess.MessageCount;
    finally
      Sess.Free;
    end;
    MissingCliAnalyze := False;
    try
      Sess := LoadSessionById(Home, 'cli-analyze');
      Sess.Free;
    except
      on E: ESessionNotFound do
        MissingCliAnalyze := True;
    end;
    CheckTrue(MissingCliAnalyze, 'cli-analyze untouched');
    { -r 已存在会话：续跑累积（单 turn = user + assistant 两条） }
    CheckEqual(Int64(0), Int64(RunCli(['-r', 'demo', 'analyze', 'again'])), '-r analyze -> 0');
    Sess := LoadSessionById(Home, 'demo');
    try
      CheckEqual(Int64(N1 + 2), Int64(Sess.MessageCount), 'demo accumulates');
    finally
      Sess.Free;
    end;
    { -r 不存在 → 1（对齐 ccResume 口径） }
    CheckEqual(Int64(1), Int64(RunCli(['-r', 'ghost', 'analyze', 'hi'])), '-r missing -> 1');
    { -c 续最近：落 demo }
    CheckEqual(Int64(0), Int64(RunCli(['-c', 'analyze', 'yo'])), '-c analyze -> 0');
    Sess := LoadSessionById(Home, 'demo');
    try
      CheckEqual(Int64(N1 + 4), Int64(Sess.MessageCount), '-c lands in recent');
    finally
      Sess.Free;
    end;
  finally
    platform_env_unset(PAnsiChar(NameAnsi));
    try
      RemoveAll(Home);
    except
    end;
  end;
  { 空仓 -c → 1（FindRecent 无命中，对齐 ccContinue 口径） }
  Home := PathJoinN([CfgBase(), 'sfae-' + IntToStr(GetTickCount64 mod 1000000)]);
  MkdirAll(Home, PermDirDefault);
  HomeAnsi := AnsiString(Home);
  platform_env_set(PAnsiChar(NameAnsi), PAnsiChar(HomeAnsi));
  try
    CheckEqual(Int64(1), Int64(RunCli(['-c', 'analyze', 'hi'])), '-c empty -> 1');
  finally
    platform_env_unset(PAnsiChar(NameAnsi));
    try
      RemoveAll(Home);
    except
    end;
  end;
end;

{ R168：跨工作区 resume 守卫。A 建会话，B 里 `-r` 必须 fail-closed（1），
  不得把 B 的 turn 追加进 A；显式 env 覆盖才放行；同工作区/子目录放行。 }
procedure TestCliAnalyzeWorkspaceGuard;
var
  Home, OldCwd, DirA, DirB: string;
  NameAnsi, HomeAnsi, OvAnsi: AnsiString;
  Sess: TSession;
  Root: string;
  N: Integer;
begin
  CheckFalse(SessionWorkspaceMismatch('', '/b'), 'empty root allowed');
  CheckFalse(SessionWorkspaceMismatch('/a', '/a/b'), 'subdir allowed');
  CheckFalse(SessionWorkspaceMismatch('/a', '/a'), 'same root allowed');
  CheckTrue(SessionWorkspaceMismatch('/a', '/b'), 'sibling rejected');
  CheckTrue(SessionWorkspaceMismatch('/a', '/ab'), 'prefix sibling rejected');

  Home := PathJoinN([CfgBase(), 'wsg-' + IntToStr(GetTickCount64 mod 1000000)]);
  MkdirAll(Home, PermDirDefault);
  DirA := PathJoinN([Home, 'a']);
  DirB := PathJoinN([Home, 'b']);
  MkdirAll(DirA, PermDirDefault);
  MkdirAll(DirB, PermDirDefault);
  OldCwd := GetCwd;
  NameAnsi := 'CODE888_HOME';
  HomeAnsi := AnsiString(Home);
  OvAnsi := 'CODE888_ALLOW_WORKSPACE_MISMATCH';
  platform_env_set(PAnsiChar(NameAnsi), PAnsiChar(HomeAnsi));
  platform_env_unset(PAnsiChar(OvAnsi));
  try
    CheckTrue(SetCurrentDir(DirA), 'guard chdir A');
    CheckEqual(Int64(0), Int64(RunCli(['-s', 'guard', 'analyze', 'first',
      '--provider', 'replay'])), 'guard create in A -> 0');
    Sess := LoadSessionById(Home, 'guard');
    try
      N := Sess.MessageCount;
    finally
      Sess.Free;
    end;
    CheckTrue(TrySessionRootById(Home, 'guard', Root), 'root by id found');
    CheckEqual(PathNormalize(DirA), PathNormalize(Root), 'root by id matches A');
    CheckFalse(TrySessionRootById(Home, 'ghost', Root), 'root by id missing');
    CheckTrue(SetCurrentDir(DirB), 'guard chdir B');
    CheckEqual(Int64(1), Int64(RunCli(['-r', 'guard', 'analyze', 'second',
      '--provider', 'replay'])), 'cross-workspace resume -> 1');
    Sess := LoadSessionById(Home, 'guard');
    try
      CheckEqual(Int64(N), Int64(Sess.MessageCount),
        'cross-workspace resume does not append');
    finally
      Sess.Free;
    end;
    platform_env_set(PAnsiChar(OvAnsi), PAnsiChar(AnsiString('1')));
    try
      CheckEqual(Int64(0), Int64(RunCli(['-r', 'guard', 'analyze', 'third',
        '--provider', 'replay'])), 'explicit override -> 0');
    finally
      platform_env_unset(PAnsiChar(OvAnsi));
    end;
    Sess := LoadSessionById(Home, 'guard');
    try
      CheckTrue(Sess.MessageCount > N, 'override appends');
    finally
      Sess.Free;
    end;
    CheckTrue(SetCurrentDir(DirA), 'guard back to A');
    CheckEqual(Int64(0), Int64(RunCli(['-r', 'guard', 'analyze', 'fourth',
      '--provider', 'replay'])), 'same workspace resume -> 0');
  finally
    SetCurrentDir(OldCwd);
    platform_env_unset(PAnsiChar(OvAnsi));
    platform_env_unset(PAnsiChar(NameAnsi));
    try
      RemoveAll(Home);
    except
    end;
  end;
end;

{ B179 red: 会话旗标与非 analyze 命令组合被静默吞掉（B174/B176/B178
  同族）。`-s foo doctor` 等照跑、旗标零效果；最锋利一腿：
  `-s foo server daemon` 直接起服务（pain-red.log 真二进制取证 rc=124）。
  修后除 analyze（B178 消费）/裸旗标（自消费）/version·help·tui
  （契约明示忽略）外，带 SessMode 进其他命令 → 1 fail-closed。 }
procedure TestCliSessionFlagScope;
begin
  { 域外组合 → 1（实现前 doctor/session-list/completion/worktree/
    schema 全 0 照跑，daemon 起服务） }
  CheckEqual(Int64(1), Int64(RunCli(['-s', 'foo', 'doctor'])), '-s doctor -> 1');
  CheckEqual(Int64(1), Int64(RunCli(['-s', 'foo', 'session', 'list'])), '-s session list -> 1');
  CheckEqual(Int64(1), Int64(RunCli(['-s', 'foo', 'completion', 'bash'])), '-s completion -> 1');
  CheckEqual(Int64(1), Int64(RunCli(['-s', 'foo', 'worktree', 'list'])), '-s worktree list -> 1');
  CheckEqual(Int64(1), Int64(RunCli(['-r', 'foo', 'server', 'schema'])), '-r schema -> 1');
  CheckEqual(Int64(1), Int64(RunCli(['-c', 'server', 'schema'])), '-c schema -> 1');
  { daemon 腿：门未立时该调用起服务阻塞门测，故只断言即时拒绝；
    起服务与否由真二进制复探覆盖（124 → 1） }
  CheckEqual(Int64(1), Int64(RunCli(['-s', 'foo', 'server', 'daemon', '--port', '18799'])), '-s daemon -> 1');
  CheckEqual(Int64(1), Int64(RunCli(['-s', 'foo', 'server', 'lsp', '--stdio'])), '-s lsp -> 1');
end;

{ B180 red: 其他命令的旗标进 analyze——未被全局提取循环剥离的
  （--out/--addr/--port/--uds/--ref/--materializer/--mode）原样拼进
  prompt 喂模型；被提取的 --stdio 则静默丢弃零效果（pain-red.log
  真二进制取证，全 rc=0）。修后 analyze 遇外域旗标精确词面 → 1
  fail-closed；合法含 `--` 的自然语言 prompt 不受影响。 }
procedure TestCliAnalyzeRejectsForeignFlags;
var
  Home: string;
  NameAnsi, HomeAnsi: AnsiString;
  Sess: TSession;
  Msg: TMessage;
  MissingCliAnalyze: Boolean;
begin
  Home := PathJoinN([CfgBase(), 'aff-' + IntToStr(GetTickCount64 mod 1000000)]);
  MkdirAll(Home, PermDirDefault);
  NameAnsi := 'CODE888_HOME';
  HomeAnsi := AnsiString(Home);
  platform_env_set(PAnsiChar(NameAnsi), PAnsiChar(HomeAnsi));
  try
    { 外域旗标 → 1（实现前全 0：前七个污染 prompt，--stdio 静默丢） }
    CheckEqual(Int64(1), Int64(RunCli(['analyze', 'hi', '--out', 'f'])), '--out -> 1');
    CheckEqual(Int64(1), Int64(RunCli(['analyze', 'hi', '--addr', '127.0.0.1'])), '--addr -> 1');
    CheckEqual(Int64(1), Int64(RunCli(['analyze', 'hi', '--port', '1234'])), '--port -> 1');
    CheckEqual(Int64(1), Int64(RunCli(['analyze', 'hi', '--uds', PathJoin2(GetTempDir, 'x.sock')])), '--uds -> 1');
    CheckEqual(Int64(1), Int64(RunCli(['analyze', 'hi', '--ref', 'main'])), '--ref -> 1');
    CheckEqual(Int64(1), Int64(RunCli(['analyze', 'hi', '--materializer', 'copy'])), '--materializer -> 1');
    CheckEqual(Int64(1), Int64(RunCli(['analyze', 'hi', '--mode', 'patch'])), '--mode -> 1');
    CheckEqual(Int64(1), Int64(RunCli(['analyze', 'hi', '--stdio'])), '--stdio -> 1');
    { 用法错误先于副作用：拒绝未建任何会话 }
    MissingCliAnalyze := False;
    try
      Sess := LoadSessionById(Home, 'cli-analyze');
      Sess.Free;
    except
      on E: ESessionNotFound do
        MissingCliAnalyze := True;
    end;
    CheckTrue(MissingCliAnalyze, 'no session on rejection');
    { pin：合法含 `--` 的自然语言 prompt 照跑且原样入盘 }
    CheckEqual(Int64(0), Int64(RunCli(['analyze', 'use --verbose please'])), 'dashes prompt -> 0');
    Sess := LoadSessionById(Home, 'cli-analyze');
    try
      Msg := Sess.GetMessage(0);
      CheckEqual('use --verbose please', Msg.Parts[0].Text, 'prompt intact');
    finally
      Sess.Free;
    end;
  finally
    platform_env_unset(PAnsiChar(NameAnsi));
    try
      RemoveAll(Home);
    except
    end;
  end;
end;

{ B186 red: `--provider` 无消费者——未知名/缺值/重复/域外全 rc=0 喂模型，
  显式 fake 与缺省不可区分（pain-red.log 真二进制取证）。
  修后 analyze 唯一消费：未知名/缺 key → 1；显式 fake ≡ 缺省（B183 先例）。 }
procedure TestCliAnalyzeProvider;
var
  Home: string;
  NameAnsi, HomeAnsi: AnsiString;
  KeyAnsi, KeyVal: AnsiString;
  Sess: TSession;
  Msg: TMessage;
begin
  { 纯门腿：用法错误先于副作用，无需隔离 HOME }
  CheckEqual(Int64(1), Int64(RunCli(['analyze', 'hi', '--provider', 'bogus'])), 'unknown -> 1');
  CheckEqual(Int64(1), Int64(RunCli(['analyze', 'hi', '--provider'])), 'missing value -> 1');
  CheckEqual(Int64(1), Int64(RunCli(['analyze', 'hi', '--provider', 'fake', '--provider', 'fake'])), 'dup -> 1');
  { B187 red: 显式空与缺省不可区分（B162 同族）——当前静默按缺省跑 turn rc=0，
    修后 `error: --provider requires a non-empty value` → 1 }
  CheckEqual(Int64(1), Int64(RunCli(['analyze', 'hi', '--provider', ''])), 'explicit empty -> 1');
  CheckEqual(Int64(1), Int64(RunCli(['doctor', '--provider', 'fake'])), 'scope -> 1');
  { 会话腿：隔离 HOME；显式 fake ≡ 缺省跑 turn 且 prompt 干净 }
  Home := PathJoinN([CfgBase(), 'prov-' + IntToStr(GetTickCount64 mod 1000000)]);
  MkdirAll(Home, PermDirDefault);
  NameAnsi := 'CODE888_HOME';
  HomeAnsi := AnsiString(Home);
  platform_env_set(PAnsiChar(NameAnsi), PAnsiChar(HomeAnsi));
  { 缺 key 腿：保存并清空，保证断言与环境无关 }
  KeyAnsi := 'CODE888_CLAUDE_API_KEY';
  KeyVal := platform_env_get_str(KeyAnsi);
  platform_env_set(PAnsiChar(KeyAnsi), PAnsiChar(AnsiString('')));
  try
    CheckEqual(Int64(1), Int64(RunCli(['analyze', 'hi', '--provider', 'anthropic'])), 'no key -> 1');
    CheckEqual(Int64(0), Int64(RunCli(['analyze', 'hi', '--provider', 'fake'])), 'explicit fake -> 0');
    Sess := LoadSessionById(Home, 'cli-analyze');
    try
      Msg := Sess.GetMessage(0);
      CheckEqual('hi', Msg.Parts[0].Text, 'prompt intact');
    finally
      Sess.Free;
    end;
  finally
    platform_env_set(PAnsiChar(KeyAnsi), PAnsiChar(KeyVal));
    platform_env_unset(PAnsiChar(NameAnsi));
    try
      RemoveAll(Home);
    except
    end;
  end;
end;

{ B188 red: 会话 provider 漂移——`--provider replay` 开局后 `-c` 续跑静默切 fake
 （同会话两条 assistant 回复分属两家；真供应商下烧钱/降质零提示）。
  修后：记录 + omit 继承 + 显式漂移拒绝（knife-7 执行上下文同族）。 }
procedure TestCliAnalyzeProviderDrift;
var
  Home: string;
  NameAnsi, HomeAnsi: AnsiString;
  Sess: TSession;
  Msg: TMessage;
begin
  Home := PathJoinN([CfgBase(), 'provd-' + IntToStr(GetTickCount64 mod 1000000)]);
  MkdirAll(Home, PermDirDefault);
  NameAnsi := 'CODE888_HOME';
  HomeAnsi := AnsiString(Home);
  platform_env_set(PAnsiChar(NameAnsi), PAnsiChar(HomeAnsi));
  try
    { replay 开局 → 0，记录 replay }
    CheckEqual(Int64(0), Int64(RunCli(['analyze', 'first', '--provider', 'replay'])), 'replay turn -> 0');
    Sess := LoadSessionById(Home, 'cli-analyze');
    try
      CheckEqual('replay', Sess.ProviderName, 'provider recorded');
      Msg := Sess.GetMessage(Sess.MessageCount - 1);
      CheckEqual('replay-reply', Msg.Parts[0].Text, 'first turn on replay');
    finally
      Sess.Free;
    end;
    { omit 续跑 → 继承 replay（此前静默切 fake 给 fake-reply） }
    CheckEqual(Int64(0), Int64(RunCli(['-c', 'analyze', 'second'])), 'resume inherits -> 0');
    Sess := LoadSessionById(Home, 'cli-analyze');
    try
      Msg := Sess.GetMessage(Sess.MessageCount - 1);
      CheckEqual('replay-reply', Msg.Parts[0].Text, 'resumed turn still on replay');
    finally
      Sess.Free;
    end;
    { 显式漂移 → 1（用法错误先于副作用：turn 未起） }
    CheckEqual(Int64(1), Int64(RunCli(['analyze', 'third', '--provider', 'fake'])), 'drift -> 1');
    { 同值显式 → 0（记录一致放行） }
    CheckEqual(Int64(0), Int64(RunCli(['analyze', 'fourth', '--provider', 'replay'])), 'same -> 0');
  finally
    platform_env_unset(PAnsiChar(NameAnsi));
    try
      RemoveAll(Home);
    except
    end;
  end;
end;

{ B189 red: 恢复报告看不见已记录 provider——ReportExecContext 只打 profile/mode
  （pain-red.log 真二进制取证；3 调用点 0 测试）。
  修后抽纯函数 ExecContextReportText（三者全空静默，否则单行三字段）+ 直测。 }
procedure TestCliExecContextReportText;
begin
  CheckEqual('', ExecContextReportText('', '', ''), 'all empty silent');
  CheckEqual('exec_context sandbox_profile=read-only sandbox_mode= provider=replay',
    ExecContextReportText('read-only', '', 'replay'), 'profile+provider');
  CheckEqual('exec_context sandbox_profile= sandbox_mode= provider=fake',
    ExecContextReportText('', '', 'fake'), 'provider only');
  CheckEqual('exec_context sandbox_profile=workspace sandbox_mode=bwrap provider=openai_compat',
    ExecContextReportText('workspace', 'bwrap', 'openai_compat'), 'all three');
end;

{ B191 red: bash 补全词表过期——`completion bash` 的 compgen 词表缺 13 个已接受
  旗标（pain-red.log 取证；本轮新 `--provider` 亦不可补全）。
  修后抽纯函数 `CompletionBashWords` 单源 + 逐词钉住。 }
procedure TestCliCompletionWords;
var
  W: string;
begin
  W := ' ' + CompletionBashWords + ' ';
  CheckTrue(Pos(' --provider ', W) > 0, 'completes --provider');
  CheckTrue(Pos(' --output-last-message ', W) > 0, 'completes --output-last-message');
  CheckTrue(Pos(' --stdio ', W) > 0, 'completes --stdio');
  CheckTrue(Pos(' --out ', W) > 0, 'completes --out');
  CheckTrue(Pos(' --addr ', W) > 0, 'completes --addr');
  CheckTrue(Pos(' --port ', W) > 0, 'completes --port');
  CheckTrue(Pos(' --uds ', W) > 0, 'completes --uds');
  CheckTrue(Pos(' --ref ', W) > 0, 'completes --ref');
  CheckTrue(Pos(' --materializer ', W) > 0, 'completes --materializer');
  CheckTrue(Pos(' --mode ', W) > 0, 'completes --mode');
  CheckTrue(Pos(' --resume ', W) > 0, 'completes --resume');
  CheckTrue(Pos(' --continue ', W) > 0, 'completes --continue');
  CheckTrue(Pos(' --session-id ', W) > 0, 'completes --session-id');
  CheckTrue(Pos(' --profile ', W) > 0, 'keeps --profile');
  CheckTrue(Pos(' analyze ', W) > 0, 'keeps commands');
  CheckTrue(Pos(' breakpoint ', W) > 0, 'completes breakpoint (P3-bpcli)');
  CheckTrue(Pos(' jobs ', W) > 0, 'completes jobs (P2-9)');
  CheckTrue(Pos(' turn ', W) > 0, 'completes turn (P2-40)');
  CheckTrue(Pos(' --id ', W) > 0, 'completes --id (P3-bpcli)');
  CheckTrue(Pos(' --tool ', W) > 0, 'completes --tool (P3-bpcli)');
  CheckTrue(Pos(' --input ', W) > 0, 'completes --input (P3-bpcli)');
  CheckTrue(Pos(' --disabled ', W) > 0, 'completes --disabled (P3-bpcli)');
  CheckTrue(Pos(' --approve ', W) > 0, 'completes --approve (P3-bpcli)');
end;

{ B192 red: zsh 补全零旗标——`completion zsh` 只有首位置命令 spec，
  22 个选项词不可补全（pain-red.log 取证；bash B191 已闭环）。
  修后命令/选项双单源 + zsh 全文纯函数，直测钉住。 }
procedure TestCliCompletionZsh;
var
  Z: string;
begin
  CheckTrue(Pos('version', CompletionCommandWords) > 0, 'commands have version');
  CheckTrue(Pos('completion', CompletionCommandWords) > 0, 'commands have completion');
  CheckTrue(Pos('--provider', CompletionOptionWords) > 0, 'options have provider');
  CheckTrue(Pos('--mode', CompletionOptionWords) > 0, 'options have mode');
  CheckEqual(CompletionCommandWords + ' ' + CompletionOptionWords,
    CompletionBashWords, 'bash is join of sources');
  Z := CompletionZshText;
  CheckTrue(Pos('#compdef code888', Z) = 1, 'zsh compdef header');
  CheckTrue(Pos('_arguments', Z) > 0, 'zsh uses _arguments');
  CheckTrue(Pos('''1:command:(version help analyze session worktree tui server doctor usage bg acp daemon config errors models init login logout auth completion export permission breakpoint jobs turn mcp workflow)''', Z) > 0, 'zsh command spec');
  CheckTrue(Pos('''--provider''', Z) > 0, 'zsh completes --provider');
  CheckTrue(Pos('''--api-key-stdin''', Z) > 0, 'zsh completes --api-key-stdin (A01)');
  CheckTrue(Pos('''--device''', Z) > 0, 'zsh completes --device (A01)');
  CheckTrue(Pos('''--all''', Z) > 0, 'zsh completes --all (A01)');
  CheckTrue(Pos('''--non-interactive''', Z) > 0, 'zsh completes --non-interactive (A04)');
  CheckTrue(Pos('''--skip-smoke''', Z) > 0, 'zsh completes --skip-smoke (A04)');
  CheckTrue(Pos('''--output-last-message''', Z) > 0, 'zsh completes --output-last-message');
  CheckTrue(Pos('''--stdio''', Z) > 0, 'zsh completes --stdio');
  CheckTrue(Pos('''--out''', Z) > 0, 'zsh completes --out');
  CheckTrue(Pos('''--addr''', Z) > 0, 'zsh completes --addr');
  CheckTrue(Pos('''--port''', Z) > 0, 'zsh completes --port');
  CheckTrue(Pos('''--uds''', Z) > 0, 'zsh completes --uds');
  CheckTrue(Pos('''--ref''', Z) > 0, 'zsh completes --ref');
  CheckTrue(Pos('''--materializer''', Z) > 0, 'zsh completes --materializer');
  CheckTrue(Pos('''--mode''', Z) > 0, 'zsh completes --mode');
  CheckTrue(Pos('''--resume''', Z) > 0, 'zsh completes --resume');
  CheckTrue(Pos('''--continue''', Z) > 0, 'zsh completes --continue');
  CheckTrue(Pos('''--session-id''', Z) > 0, 'zsh completes --session-id');
  CheckTrue(Pos('''--session''', Z) > 0, 'zsh completes --session (k18)');
  CheckTrue(Pos('''--share-link''', Z) > 0, 'zsh completes --share-link (k18)');
  CheckTrue(Pos('''-r''', Z) > 0, 'zsh completes -r');
  CheckTrue(Pos('''--profile''', Z) > 0, 'zsh keeps --profile');
  CheckTrue(Pos('''--id''', Z) > 0, 'zsh completes --id (P3-bpcli)');
  CheckTrue(Pos('''--tool''', Z) > 0, 'zsh completes --tool (P3-bpcli)');
  CheckTrue(Pos('''--input''', Z) > 0, 'zsh completes --input (P3-bpcli)');
  CheckTrue(Pos('''--disabled''', Z) > 0, 'zsh completes --disabled (P3-bpcli)');
  CheckTrue(Pos('''--approve''', Z) > 0, 'zsh completes --approve (P3-bpcli)');
end;

{ B181 red: `analyze --help` 跑 turn 不烧帮助——各命令 `--help` 要么拒绝
  （doctor/server/worktree → 1，completion → 5）要么直达 help，唯
  analyze 把 `"--help"` 当 prompt 跑 turn 烧一次模型调用（生产即真实
  LLM 花费；pain-red.log 真二进制取证 rc=0 且会话落盘）。修后精确单例
  `--help`/`-h` → 打印帮助 → 0 且无会话副作用；多词照旧跑 turn。 }
procedure TestCliAnalyzeHelpSingleton;
var
  Home: string;
  NameAnsi, HomeAnsi: AnsiString;
  Sess: TSession;
  MissingCliAnalyze: Boolean;
begin
  Home := PathJoinN([CfgBase(), 'ahlp-' + IntToStr(GetTickCount64 mod 1000000)]);
  MkdirAll(Home, PermDirDefault);
  NameAnsi := 'CODE888_HOME';
  HomeAnsi := AnsiString(Home);
  platform_env_set(PAnsiChar(NameAnsi), PAnsiChar(HomeAnsi));
  try
    { 单例 --help/-h → 0 且不建会话（实现前跑 turn 落盘 prompt "--help"） }
    CheckEqual(Int64(0), Int64(RunCli(['analyze', '--help'])), '--help -> 0');
    CheckEqual(Int64(0), Int64(RunCli(['analyze', '-h'])), '-h -> 0');
    MissingCliAnalyze := False;
    try
      Sess := LoadSessionById(Home, 'cli-analyze');
      Sess.Free;
    except
      on E: ESessionNotFound do
        MissingCliAnalyze := True;
    end;
    CheckTrue(MissingCliAnalyze, 'no session on help');
    { pin：多词含 help 照旧跑 turn（不误伤合法 prompt） }
    CheckEqual(Int64(0), Int64(RunCli(['analyze', 'help', 'me'])), 'help me -> 0');
    Sess := LoadSessionById(Home, 'cli-analyze');
    try
      CheckTrue(Sess.MessageCount >= 2, 'help me ran a turn');
    finally
      Sess.Free;
    end;
  finally
    platform_env_unset(PAnsiChar(NameAnsi));
    try
      RemoveAll(Home);
    except
    end;
  end;
end;

{ B182 red: `analyze --version`/`-V` 跑 turn 不打版本——B181 同卵双生：
  别处 `--version` 要么拒绝（version/doctor/server → 1）要么本就是
  version，唯 analyze 把 `"--version"` 当 prompt 烧模型调用
  （pain-red.log 真二进制取证）。修后精确单例 → 打版本 → 0 且无
  会话副作用；多词照旧跑 turn。 }
procedure TestCliAnalyzeVersionSingleton;
var
  Home: string;
  NameAnsi, HomeAnsi: AnsiString;
  Sess: TSession;
  MissingCliAnalyze: Boolean;
begin
  Home := PathJoinN([CfgBase(), 'aver-' + IntToStr(GetTickCount64 mod 1000000)]);
  MkdirAll(Home, PermDirDefault);
  NameAnsi := 'CODE888_HOME';
  HomeAnsi := AnsiString(Home);
  platform_env_set(PAnsiChar(NameAnsi), PAnsiChar(HomeAnsi));
  try
    { 单例 --version/-V → 0 且不建会话（实现前跑 turn 落盘） }
    CheckEqual(Int64(0), Int64(RunCli(['analyze', '--version'])), '--version -> 0');
    CheckEqual(Int64(0), Int64(RunCli(['analyze', '-V'])), '-V -> 0');
    MissingCliAnalyze := False;
    try
      Sess := LoadSessionById(Home, 'cli-analyze');
      Sess.Free;
    except
      on E: ESessionNotFound do
        MissingCliAnalyze := True;
    end;
    CheckTrue(MissingCliAnalyze, 'no session on version');
    { pin：多词含 version 照旧跑 turn }
    CheckEqual(Int64(0), Int64(RunCli(['analyze', 'what', 'version'])), 'what version -> 0');
    Sess := LoadSessionById(Home, 'cli-analyze');
    try
      CheckTrue(Sess.MessageCount >= 2, 'what version ran a turn');
    finally
      Sess.Free;
    end;
  finally
    platform_env_unset(PAnsiChar(NameAnsi));
    try
      RemoveAll(Home);
    except
    end;
  end;
end;

{ B184 red: `analyze ''` 空 prompt 跑完整 turn——`analyze` 缺参数 → 1，
  但显式空串/全空白照跑 turn 烧模型调用（生产即真实 LLM 花费；
  pain-red.log 真二进制取证，会话用户文本为 `""`/`"   "`）。
  B162 显式空同族：缺失拒绝处，显式空亦须拒绝。修后拼装 prompt
  为空或全空白 → 1 且无会话副作用。 }
procedure TestCliAnalyzeEmptyPrompt;
var
  Home: string;
  NameAnsi, HomeAnsi: AnsiString;
  Sess: TSession;
  Msg: TMessage;
  MissingCliAnalyze: Boolean;
begin
  Home := PathJoinN([CfgBase(), 'aep-' + IntToStr(GetTickCount64 mod 1000000)]);
  MkdirAll(Home, PermDirDefault);
  NameAnsi := 'CODE888_HOME';
  HomeAnsi := AnsiString(Home);
  platform_env_set(PAnsiChar(NameAnsi), PAnsiChar(HomeAnsi));
  try
    { 空/空白 prompt → 1（实现前跑 turn → 0） }
    CheckEqual(Int64(1), Int64(RunCli(['analyze', ''])), 'empty prompt -> 1');
    CheckEqual(Int64(1), Int64(RunCli(['analyze', '   '])), 'blank prompt -> 1');
    CheckEqual(Int64(1), Int64(RunCli(['analyze', '', ''])), 'double empty -> 1');
    MissingCliAnalyze := False;
    try
      Sess := LoadSessionById(Home, 'cli-analyze');
      Sess.Free;
    except
      on E: ESessionNotFound do
        MissingCliAnalyze := True;
    end;
    CheckTrue(MissingCliAnalyze, 'no session on empty prompt');
    { pin：正常 prompt 照跑且原样入盘 }
    CheckEqual(Int64(0), Int64(RunCli(['analyze', 'hi'])), 'normal prompt -> 0');
    Sess := LoadSessionById(Home, 'cli-analyze');
    try
      Msg := Sess.GetMessage(0);
      CheckEqual('hi', Msg.Parts[0].Text, 'prompt intact');
    finally
      Sess.Free;
    end;
  finally
    platform_env_unset(PAnsiChar(NameAnsi));
    try
      RemoveAll(Home);
    except
    end;
  end;
end;

{ L2-A 纯决策真值表（D5 旗域）：bare + plain 才 RPC；`--local`/json 系/
  tools/override/provider/显式 config 任一命中即本地。直测真实函数，
  无 IO。 }
procedure TestCliAnalyzeRoutingPure;
begin
  CheckTrue(ShouldAnalyzeUseRpc(False, 'plain', False, [], [], '', '', False, False),
    'bare plain -> rpc');
  CheckFalse(ShouldAnalyzeUseRpc(True, 'plain', False, [], [], '', '', False, False),
    '--local -> local');
  CheckFalse(ShouldAnalyzeUseRpc(False, 'json', False, [], [], '', '', False, False),
    'json -> local');
  CheckFalse(ShouldAnalyzeUseRpc(False, 'jsonl', False, [], [], '', '', False, False),
    'jsonl -> local');
  CheckFalse(ShouldAnalyzeUseRpc(False, 'plain', True, [], [], '', '', False, False),
    '--tools -> local');
  CheckFalse(ShouldAnalyzeUseRpc(False, 'plain', False, [pcRead], [], '', '', False, False),
    '--allow -> local');
  CheckFalse(ShouldAnalyzeUseRpc(False, 'plain', False, [], [pcExec], '', '', False, False),
    '--deny -> local');
  CheckFalse(ShouldAnalyzeUseRpc(False, 'plain', False, [], [], 'workspace', '', False, False),
    '--profile -> local');
  CheckFalse(ShouldAnalyzeUseRpc(False, 'plain', False, [], [], '', 'bwrap', False, False),
    '--sandbox -> local');
  CheckFalse(ShouldAnalyzeUseRpc(False, 'plain', False, [], [], '', '', True, False),
    '--provider -> local');
  CheckFalse(ShouldAnalyzeUseRpc(False, 'plain', False, [], [], '', '', False, True),
    'explicit --config -> local');
end;

{ L2-A 退出码单源（D7）：缺席（码值或文案）→ 1，其余硬错 → 2。 }
procedure TestCliAnalyzeTurnErrToExit;
begin
  CheckEqual(Int64(1), Int64(AnalyzeTurnErrToExit(JSONRPC_INVALID_PARAMS, 'unknown session: x')), '-32602 -> 1');
  CheckEqual(Int64(1), Int64(AnalyzeTurnErrToExit(JSONRPC_INTERNAL_ERROR, 'sessionId is required')), 'missing id -> 1');
  CheckEqual(Int64(2), Int64(AnalyzeTurnErrToExit(JSONRPC_INTERNAL_ERROR, 'session not found')), 'not found text w/o -32602 -> 2');
  CheckEqual(Int64(2), Int64(AnalyzeTurnErrToExit(JSONRPC_INTERNAL_ERROR, 'model not found: foo')), 'model not found -> 2');
  CheckEqual(Int64(2), Int64(AnalyzeTurnErrToExit(JSONRPC_SERVER_BUSY, 'turn shed')), 'shed -> 2');
  CheckEqual(Int64(2), Int64(AnalyzeTurnErrToExit(code888.server.agent.JSONRPC_UNAUTHORIZED, 'unauthorized')), 'auth -> 2');
  CheckEqual(Int64(2), Int64(AnalyzeTurnErrToExit(JSONRPC_INTERNAL_ERROR, 'turn failed: boom')), 'internal -> 2');
  CheckEqual(Int64(2), Int64(AnalyzeTurnErrToExit(JSONRPC_INTERNAL_ERROR, 'uds: no response (peer closed or timeout)')), 'timeout -> 2');
  CheckEqual(Int64(2), Int64(AnalyzeTurnErrToExit(JSONRPC_INTERNAL_ERROR, 'uds: bad frame')), 'bad frame -> 2');
end;

{ P2-159：daemon turn提文本单源直测（叶常量三件唯一文本环；
  DaemonTurnAssistant 三腿生产同词消费：纯函数同参确定 +
  字面全串三钉住 + 真路三腿等值；改词即三处生产 + 本腿同红） }
procedure TestCliAnalyzeDaemonTurnTextsSingleSource;
var
  Txt, Err: string;
begin
  CheckEqual(DaemonTurnNotJsonText,
    DaemonTurnNotJsonText,
    'daemon not-json wrapper deterministic');
  CheckEqual('daemon turn: result is not JSON',
    DaemonTurnNotJsonText, 'not-json leg pinned');
  CheckEqual('daemon turn: result is not an object',
    DaemonTurnNotObjectText, 'not-object leg pinned');
  CheckEqual('daemon turn: missing assistant',
    DaemonTurnMissingAssistantText, 'missing-assistant leg pinned');
  CheckFalse(DaemonTurnAssistant('not json{{{', Txt, Err), 'bad json false');
  CheckEqual(DaemonTurnNotJsonText, Err, 'true-path not-json leg equal');
  CheckFalse(DaemonTurnAssistant('[1,2]', Txt, Err), 'non-object false');
  CheckEqual(DaemonTurnNotObjectText, Err, 'true-path not-object leg equal');
  CheckFalse(DaemonTurnAssistant('{"assistant":42}', Txt, Err), 'missing assistant false');
  CheckEqual(DaemonTurnMissingAssistantText, Err, 'true-path missing leg equal');
end;

{ L2-A `--local` 承诺域（D1）：仅 analyze 可带；重复 → 1；analyze + `--local`
  恒本地（隔离 HOME 无 sock，退出 0 且会话落盘 = 本地 turn 实跑）；
  补全双词表含新旗。 }
procedure TestCliLocalFlag;
var
  Home: string;
  NameAnsi, HomeAnsi: AnsiString;
  Sess: TSession;
  W: string;
begin
  CheckEqual(Int64(1), Int64(RunCli(['version', '--local'])), 'version --local -> 1');
  CheckEqual(Int64(1), Int64(RunCli(['doctor', '--local'])), 'doctor --local -> 1');
  CheckEqual(Int64(1), Int64(RunCli(['session', 'list', '--local'])), 'session list --local -> 1');
  CheckEqual(Int64(1), Int64(RunCli(['analyze', '--local', '--local', 'hi'])), 'duplicate --local -> 1');
  Home := PathJoinN([CfgBase(), 'aloc-' + IntToStr(GetTickCount64 mod 1000000)]);
  MkdirAll(Home, PermDirDefault);
  NameAnsi := 'CODE888_HOME';
  HomeAnsi := AnsiString(Home);
  platform_env_set(PAnsiChar(NameAnsi), PAnsiChar(HomeAnsi));
  try
    CheckEqual(Int64(0), Int64(RunCli(['analyze', '--local', 'hello local'])), 'analyze --local -> 0');
    Sess := LoadSessionById(Home, 'cli-analyze');
    try
      CheckTrue(Sess.MessageCount >= 2, 'local turn persisted');
    finally
      Sess.Free;
    end;
  finally
    platform_env_unset(PAnsiChar(NameAnsi));
    try
      RemoveAll(Home);
    except
    end;
  end;
  W := ' ' + CompletionBashWords + ' ';
  CheckTrue(Pos(' --local ', W) > 0, 'completes --local');
  CheckTrue(Pos('''--local''', CompletionZshText) > 0, 'zsh completes --local');
end;

{ M11: analyze 真跑——消息落盘 + 退出码 }
procedure TestCliAnalyzeRuns;
var
  Home: string;
  NameAnsi, HomeAnsi: AnsiString;
  Sess: TSession;
begin
  Home := PathJoinN([CfgBase(), 'anl-' + IntToStr(GetTickCount64 mod 1000000)]);
  MkdirAll(Home, PermDirDefault);
  HomeAnsi := AnsiString(Home);
  NameAnsi := 'CODE888_HOME';
  platform_env_set(PAnsiChar(NameAnsi), PAnsiChar(HomeAnsi));
  try
    CheckEqual(Int64(0), Int64(RunCli(['analyze', 'hello'])), 'analyze runs -> 0');
    { M11 S2: --tools 装配不炸（fake 不发 tool_use，工具不执行） }
    CheckEqual(Int64(0), Int64(RunCli(['analyze', '--tools', 'hi'])), 'analyze --tools -> 0');
    { 会话落盘：用户 + assistant 至少 2 条消息 }
    Sess := LoadSessionById(Home, 'cli-analyze');
    try
      CheckTrue(Sess.MessageCount >= 2, 'messages persisted');
    finally
      Sess.Free;
    end;
  finally
    platform_env_unset(PAnsiChar(NameAnsi));
    try
      RemoveAll(Home);
    except
    end;
  end;
end;

{ M7×D19 刀 7: 显式身份旗标——严格枚举校验 + 仅 analyze 可用 + 拒绝面
  （记录 drift → 退出 1 双值错误且不改写记录；match/无记录 → 正常；
  部分显式声明：omit 维度跟随会话；'' 与 'none' 语义等价不误拒） }
procedure TestCliExecIdentityFlags;
var
  Home, Home2: string;
  NameAnsi, HomeAnsi: AnsiString;
  Sess: TSession;
begin
  Home := PathJoinN([CfgBase(), 'k7-' + IntToStr(GetTickCount64 mod 1000000)]);
  MkdirAll(Home, PermDirDefault);
  NameAnsi := 'CODE888_HOME';
  HomeAnsi := AnsiString(Home);
  platform_env_set(PAnsiChar(NameAnsi), PAnsiChar(HomeAnsi));
  try
    { 旗标值严格校验：非法枚举/重复/缺值 → 1 }
    CheckEqual(Int64(1), Int64(RunCli(['analyze', '--profile', 'bogus', 'x'])),
      'bad profile value -> 1');
    CheckEqual(Int64(1), Int64(RunCli(['analyze', '--sandbox', 'sudo', 'x'])),
      'bad sandbox value -> 1');
    CheckEqual(Int64(1),
      Int64(RunCli(['analyze', '--profile', 'read-only', '--profile', 'workspace', 'x'])),
      'duplicate profile -> 1');
    CheckEqual(Int64(1), Int64(RunCli(['analyze', '--sandbox'])),
      'sandbox missing value -> 1');
    { 旗标仅 analyze 可用：其他命令携带 → 1（fail-closed 不静默忽略） }
    CheckEqual(Int64(1), Int64(RunCli(['version', '--profile', 'read-only'])),
      'profile outside analyze -> 1');
    CheckEqual(Int64(1), Int64(RunCli(['-r', 'x', '--sandbox', 'none'])),
      'sandbox outside analyze -> 1');
    { 无记录首跑 + 显式身份 → 0，记录=首创身份 }
    CheckEqual(Int64(0), Int64(RunCli(['analyze', '--profile', 'read-only', 'x'])),
      'first explicit profile -> 0');
    Sess := LoadSessionById(Home, 'cli-analyze');
    try
      CheckEqual('read-only', Sess.SandboxProfile, 'first-run recorded profile');
      CheckEqual('', Sess.SandboxMode, 'first-run recorded mode empty');
    finally
      Sess.Free;
    end;
    { match → 0 }
    CheckEqual(Int64(0), Int64(RunCli(['analyze', '--profile', 'read-only', 'x'])),
      'matching profile -> 0');
    { 部分声明：--sandbox none（omit profile 跟随记录；'' ≡ none 语义等价）→ 0 }
    CheckEqual(Int64(0), Int64(RunCli(['analyze', '--sandbox', 'none', 'x'])),
      'partial sandbox none semantically equal -> 0');
    Sess := LoadSessionById(Home, 'cli-analyze');
    try
      CheckEqual('read-only', Sess.SandboxProfile, 'partial update keeps profile');
      CheckEqual('none', Sess.SandboxMode, 'partial update writes sandbox');
    finally
      Sess.Free;
    end;
    { drift：--profile full-access vs 记录 read-only → 1（双值错误） }
    CheckEqual(Int64(1), Int64(RunCli(['analyze', '--profile', 'full-access', 'x'])),
      'profile drift -> 1');
    { 拒绝不改写记录 }
    Sess := LoadSessionById(Home, 'cli-analyze');
    try
      CheckEqual('read-only', Sess.SandboxProfile, 'rejected run keeps profile');
      CheckEqual('none', Sess.SandboxMode, 'rejected run keeps sandbox');
    finally
      Sess.Free;
    end;
    { 无记录会话 + 显式身份 → 0（独立 home 建首个显式身份） }
    Home2 := PathJoinN([CfgBase(), 'k7b-' + IntToStr(GetTickCount64 mod 1000000)]);
    MkdirAll(Home2, PermDirDefault);
    HomeAnsi := AnsiString(Home2);
    platform_env_set(PAnsiChar(NameAnsi), PAnsiChar(HomeAnsi));
    CheckEqual(Int64(0), Int64(RunCli(['analyze', '--profile', 'workspace', 'x'])),
      'fresh home explicit workspace -> 0');
    Sess := LoadSessionById(Home2, 'cli-analyze');
    try
      CheckEqual('workspace', Sess.SandboxProfile, 'fresh home recorded workspace');
    finally
      Sess.Free;
      try
        RemoveAll(Home2);
      except
      end;
    end;
  finally
    platform_env_unset(PAnsiChar(NameAnsi));
    try
      RemoveAll(Home);
    except
    end;
  end;
end;

{ M7×D19 刀 8: TUI 信任档位启动确认——y/Y/yes → 原档位；
  拒绝/EOF/空/未知 → ppReadOnly（fail-closed）；非信任档位原样且不读行 }
var
  Feed: string;
  ReadCalls: Integer;
  ReadMax: SizeUInt;

function ConfirmReadStub(const AMaxLen: SizeUInt): string;
begin
  Inc(ReadCalls);
  ReadMax := AMaxLen;
  Result := Feed;
end;

procedure TestConfirmTrustedProfile;
begin
  { 确认接受：原档位保留 }
  Feed := 'y';
  CheckEqual(Ord(ppWorkspace),
    Ord(ConfirmTrustedProfile(ppWorkspace, @ConfirmReadStub)), 'y keeps workspace');
  Feed := 'Y';
  CheckEqual(Ord(ppWorkspace),
    Ord(ConfirmTrustedProfile(ppWorkspace, @ConfirmReadStub)), 'Y keeps workspace');
  Feed := 'yes';
  CheckEqual(Ord(ppFullAccess),
    Ord(ConfirmTrustedProfile(ppFullAccess, @ConfirmReadStub)), 'yes keeps full-access');
  Feed := 'YES';
  CheckEqual(Ord(ppFullAccess),
    Ord(ConfirmTrustedProfile(ppFullAccess, @ConfirmReadStub)), 'YES keeps full-access');
  { Trim: 带空白确认也接受 }
  Feed := '  y  ';
  CheckEqual(Ord(ppWorkspace),
    Ord(ConfirmTrustedProfile(ppWorkspace, @ConfirmReadStub)), 'trimmed y keeps workspace');
  { 拒绝/EOF/空/未知 → fail-closed 降级 read-only }
  Feed := 'n';
  CheckEqual(Ord(ppReadOnly),
    Ord(ConfirmTrustedProfile(ppWorkspace, @ConfirmReadStub)), 'n downgrades');
  Feed := 'N';
  CheckEqual(Ord(ppReadOnly),
    Ord(ConfirmTrustedProfile(ppFullAccess, @ConfirmReadStub)), 'N downgrades');
  Feed := '';
  CheckEqual(Ord(ppReadOnly),
    Ord(ConfirmTrustedProfile(ppWorkspace, @ConfirmReadStub)), 'EOF downgrades');
  Feed := 'maybe';
  CheckEqual(Ord(ppReadOnly),
    Ord(ConfirmTrustedProfile(ppWorkspace, @ConfirmReadStub)), 'unknown downgrades');
  { 非信任档位：原样返回且不触发读行 }
  ReadCalls := 0;
  CheckEqual(Ord(ppReadOnly),
    Ord(ConfirmTrustedProfile(ppReadOnly, @ConfirmReadStub)), 'read-only passthrough');
  CheckEqual(Ord(ppUnspecified),
    Ord(ConfirmTrustedProfile(ppUnspecified, @ConfirmReadStub)), 'unspecified passthrough');
  CheckEqual(Int64(0), Int64(ReadCalls), 'no read for non-trusted');
  { 回调收到行长度上限 }
  ReadCalls := 0;
  Feed := 'y';
  ConfirmTrustedProfile(ppWorkspace, @ConfirmReadStub);
  CheckTrue(ReadCalls = 1, 'read called once');
  CheckEqual(Int64(64), Int64(ReadMax), 'read max len 64');
end;

{ R7：K93 config 显式登记根——真实 TOML 经 TConfig 直驱本函数（launch 装配同路） }
procedure TestResolveProjectRoots;
var
  P: string;
  C: TConfig;
  R: TStringArray;
begin
  P := PathJoinN([CfgBase(), 'roots.toml']);
  MkdirAll(PathDir(P), PermDirDefault);
  WriteFileText(P,
    '[session]' + #10 +
    'project_roots = ["' + PathJoin2(GetTempDir, 'code888-k99-lab/main') +
    '", "' + PathJoin2(GetTempDir, 'code888-k99-lab/wt') + '"]' + #10,
    PermDefault);
  C := TConfig.Create(P);
  try
    R := ResolveProjectRoots(C);
    CheckEqual(2, Length(R), 'two roots');
    CheckEqual(PathJoin2(GetTempDir, 'code888-k99-lab/main'), R[0], 'root0');
    CheckEqual(PathJoin2(GetTempDir, 'code888-k99-lab/wt'), R[1], 'root1');
  finally
    C.Free;
  end;
  { 缺键 → 空；nil → 空（launch 未传配置零回归） }
  WriteFileText(P, '[session]' + #10 + 'foo = 1' + #10, PermDefault);
  C := TConfig.Create(P);
  try
    R := ResolveProjectRoots(C);
    CheckEqual(0, Length(R), 'missing key -> empty');
  finally
    C.Free;
  end;
  R := ResolveProjectRoots(nil);
  CheckEqual(0, Length(R), 'nil -> empty');
end;

{ t13r：发布层呈现配置六键（clipboard + status_line*）——真实 TOML 经 TConfig
  直驱 ResolvePresentation（与 launch 装配同路）。这六键此前在 cli schema 里
  合法、在会话侧有缝且已门测，却全仓零生产读取点：写进 config.toml 不产生
  任何反应。本组钉两半——读到键，以及缺键/坏值落缺省。 }
procedure TestLaunchPresentation;
var
  P: string;
  C: TConfig;
  L: TTuiPresentationCfg;
  Act13t: TTuiAction;

  function LoadOf(const ABody: string): TTuiPresentationCfg;
  begin
    WriteFileText(P, ABody, PermDefault);
    C := TConfig.Create(P);
    try
      Result := ResolvePresentation(C);
    finally
      C.Free;
    end;
  end;

  procedure CheckDefaults(const AWhat: string; const AL: TTuiPresentationCfg);
  begin
    CheckTrue(AL.Clipboard = csAuto, AWhat + ' clipboard auto');
    CheckTrue(AL.LineMode = slmBuiltin, AWhat + ' line builtin');
    CheckEqual(6, Length(AL.LineItems), AWhat + ' items default 6');
    CheckTrue(AL.LineItems[0] = slState, AWhat + ' items[0] state');
    CheckTrue(AL.LineItems[4] = slBudget, AWhat + ' items[4] budget');
    CheckTrue(AL.LineItems[5] = slModel, AWhat + ' items[5] model');
    CheckEqual(CODE888_STATUS_PADDING_DEFAULT, AL.LinePadding, AWhat + ' padding default');
    CheckEqual('', AL.LineCommand, AWhat + ' command empty');
    CheckEqual(CODE888_INTERVAL_DEFAULT_SEC, AL.LineRefreshSec, AWhat + ' refresh default');
    { T-34：四个既有 schema/env 键此前零消费点，现在解析终值进呈现配置。 }
    CheckTrue(AL.ThemeId = ttGrokNight, AWhat + ' theme id default');
    CheckEqual('grok-night', AL.ThemeName, AWhat + ' theme name default');
    CheckTrue(AL.Animations, AWhat + ' animations default');
    CheckFalse(AL.ReducedMotion, AWhat + ' reduced motion default');
    CheckTrue(AL.Mouse, AWhat + ' mouse default');
    CheckEqual(CODE888_TUI_SCROLL_WHEEL_LINES, AL.ScrollWheelLines,
      AWhat + ' wheel lines default');
    { E4：编辑器可定制层缺省逐字段 = E3 现状 }
    CheckTrue(AL.Editor.LineNumbers, AWhat + ' editor line numbers default');
    CheckTrue(AL.Editor.SignColumn, AWhat + ' editor sign column default');
    CheckEqual(1, AL.Editor.GutterPad, AWhat + ' editor gutter pad default');
    CheckEqual(4, AL.Editor.TabWidth, AWhat + ' editor tab width default');
    CheckTrue(AL.Editor.CursorLine, AWhat + ' editor cursorline default');
    CheckEqual(0, AL.Editor.ColorColumn, AWhat + ' editor colorcolumn default');
    CheckFalse(AL.Editor.EolMarks, AWhat + ' editor eol marks default');
    CheckTrue(AL.Editor.Wrap, AWhat + ' editor wrap default');
    CheckEqual(0, AL.Editor.ScrollOff, AWhat + ' editor scrolloff default');
    CheckEqual(0, AL.Editor.HighlightMaxLines,
      AWhat + ' editor highlight cap default');
    CheckFalse(AL.Editor.HasGutterFg or AL.Editor.HasCursorLineBg or
      AL.Editor.HasColorColumnBg or AL.Editor.HasEolFg or AL.Editor.HasSignFg,
      AWhat + ' editor colors along theme default');
    CheckEqual('', AL.Problem, AWhat + ' no problem note');
  end;

begin
  P := PathJoinN([CfgBase(), 'presentation.toml']);
  MkdirAll(PathDir(P), PermDirDefault);

  { 六键齐配：逐字段对上真实配置 }
  L := LoadOf('clipboard = "off"' + #10 +
    'status_line = "off"' + #10 +
    'status_line_items = ["state", "timer"]' + #10 +
    'status_line_padding = 4' + #10 +
    'status_line_command = "echo hi"' + #10 +
    'status_line_refresh = 3' + #10);
  CheckTrue(L.Clipboard = csOff, 'clipboard off');
  CheckTrue(L.LineMode = slmOff, 'status_line off');
  CheckEqual(2, Length(L.LineItems), 'items count');
  CheckTrue(L.LineItems[0] = slState, 'items[0] state');
  CheckTrue(L.LineItems[1] = slTimer, 'items[1] timer');
  CheckEqual(4, L.LinePadding, 'padding 4');
  CheckEqual('echo hi', L.LineCommand, 'command echo hi');
  CheckEqual(3, L.LineRefreshSec, 'refresh 3');

  { 只写别的键 → 与无配置逐字段等价（本刀零回归的底线） }
  CheckDefaults('other-keys-only', LoadOf('[agent]' + #10 + 'max_rounds = 3' + #10));
  { 缺键 → 缺省。段集落的是**显式缺省五段**而非 nil：record 是解析终值、
    字段恒非空，ApplyStatusLine 因此拿到全函数，不必依赖渲染侧那条
    「空 = 全套兜底」分支——而两者渲染逐字节相同、slCommand 活性门同样
    为假，所以铺显式缺省不改变任何现状行为。 }
  CheckDefaults('missing-keys', LoadOf('[agent]' + #10 + 'foo = 1' + #10));

  { 坏值 → fail-safe 缺省；越界整数 → 钳制（不是静默窄转） }
  L := LoadOf('clipboard = "native"' + #10 +
    'status_line = "OFF"' + #10 +
    'status_line_items = ["bogus", "state"]' + #10 +
    'status_line_padding = 99' + #10 +
    'status_line_refresh = 0' + #10);
  CheckTrue(L.Clipboard = csAuto, 'garbage clipboard -> auto');
  CheckTrue(L.LineMode = slmBuiltin, 'uppercase OFF -> builtin (case-sensitive)');
  CheckEqual(1, Length(L.LineItems), 'bogus item dropped, state kept');
  CheckTrue(L.LineItems[0] = slState, 'kept item is state');
  CheckEqual(CODE888_STATUS_PADDING_MAX, L.LinePadding, 'padding clamped to max');
  CheckEqual(CODE888_INTERVAL_MIN_SEC, L.LineRefreshSec, 'refresh clamped to min');
  { 丢弃元素必须留痕（三仓零容忍静默降级；本键 schema 不校验元素，cli
    那道闸在这里是空的，解析侧是唯一能说清的地方） }
  CheckTrue(Pos('1 个段名', L.Problem) > 0, 'dropped item counted in problem note');
  CheckTrue(Pos('state/session/cwd/ws/budget/timer/command/model',
    L.Problem) > 0,
    'problem note lists legal names');

  { items 全坏 → 落缺省全套（不落空数组，否则状态行会整条空掉） }
  L := LoadOf('status_line_items = ["nope"]' + #10);
  CheckEqual(6, Length(L.LineItems), 'all-bogus items -> default 6');
  CheckTrue(Pos('1 个段名', L.Problem) > 0, 'all-bogus still noted');

  { T-34：`tui.theme` / `tui.animations` / `tui.mouse` / `tui.scroll.step`
    四键从真实 TOML 读到解析终值。此前 schema/env 齐全但全仓零消费者，
    写进 config.toml 无任何反应；面板也拿不到生效值。 }
  L := LoadOf('[tui]' + #10 +
    'theme = "tokyo-night"' + #10 +
    'animations = false' + #10 +
    'reduced_motion = true' + #10 +
    'mouse = false' + #10 +
    '[tui.scroll]' + #10 +
    'step = 7' + #10);
  CheckTrue(L.ThemeId = ttTokyoNight, 'theme tokyo-night resolved');
  CheckEqual('tokyo-night', L.ThemeName, 'theme name for panel');
  CheckFalse(L.Animations, 'animations off from toml');
  CheckTrue(L.ReducedMotion, 'reduced motion on from toml');
  CheckFalse(L.Mouse, 'mouse off from toml');
  CheckEqual(7, L.ScrollWheelLines, 'wheel lines 7 from toml');
  CheckEqual('', L.Problem, 'valid tui keys leave no problem note');
  { P2-170：键值生效——解析终值就是 launch 注入的实参；写全局开关后渲染口
    （spinner 静态 / 动画门拒）立即按 Reduced 形态工作，关回零差异。 }
  SetReducedMotion(L.ReducedMotion);
  CheckTrue(ReducedMotionEnabled, 'config reduced_motion drives motion switch');
  CheckTrue(SessionViewSpinnerChar(7) = SessionViewSpinnerChar(0),
    'reduced motion statics spinner via resolved key');
  CheckTrue(not SessionViewAnimGate(True, False, True),
    'reduced motion closes anim gate via resolved key');
  SetReducedMotion(False);
  CheckTrue(SessionViewSpinnerChar(7) <> SessionViewSpinnerChar(0),
    'motion restored after reduced_motion off');
  CheckTrue(SessionViewAnimGate(True, False, True), 'anim gate restored');
  L := LoadOf('[tui]' + #10 + 'theme = "atelier"' + #10);
  CheckTrue(L.ThemeId = ttAtelier, 'theme atelier resolved');
  CheckTrue(L.Animations, 'animations default kept beside theme');

  { t13t：`keybinds.<动作>` 四键——真实 TOML 经 TConfig 直驱 ResolvePresentation。
    缺键 = 沿默认（TrySet 根本不调）；显式空 = 解绑（Unbound，不是拒绝）；
    坏值 = 拒收沿默认 + Problem 逐条记。 }
  L := LoadOf('[keybinds]' + #10 +
    'cancel = "ctrl+x"' + #10 +
    'subview_next = ""' + #10 +
    'scroll_top = "bogus!!"' + #10);
  CheckTrue(MatchKeybind(L.Keybinds, KeyCharEvent(Ord('x'), [kmCtrl]).Key, Act13t),
    'cancel rebound to ctrl+x');
  CheckFalse(MatchKeybind(L.Keybinds, KeyCharEvent(Ord('c'), [kmCtrl]).Key, Act13t),
    'old ctrl+c gone');
  CheckFalse(MatchKeybind(L.Keybinds, KeyCodeEvent(kcTab, []).Key, Act13t),
    'subview_next unbound by empty string');
  CheckTrue(MatchKeybind(L.Keybinds, KeyCodeEvent(kcHome, [kmCtrl]).Key, Act13t),
    'bad scroll_top value falls back to default');
  CheckTrue(Pos('keybinds.scroll_top', L.Problem) > 0, 'bad value noted in problem');
  CheckTrue(Pos('keybinds.cancel', L.Problem) = 0, 'good value not noted');
  { T4.5：新增两动作同样走真实 TOML——command_palette 覆盖生效、help 显式空
    解绑；键位配置文件覆盖面与纯层 6 动作表一致（schema 两键已登记）。 }
  L := LoadOf('[keybinds]' + #10 +
    'command_palette = "alt+p"' + #10 +
    'help = ""' + #10);
  CheckTrue(MatchKeybind(L.Keybinds, KeyCharEvent(Ord('p'), [kmAlt]).Key, Act13t)
    and (Act13t = taCommandPalette),
    'command_palette rebound from toml');
  CheckFalse(MatchKeybind(L.Keybinds,
    KeyCharEvent(Ord('p'), [kmCtrl, kmShift]).Key, Act13t),
    'old ctrl+shift+p released after toml override');
  CheckFalse(MatchKeybind(L.Keybinds, KeyCharEvent(Ord('k'), [kmCtrl]).Key, Act13t),
    'help unbound by empty string in toml');
  CheckTrue(L.Keybinds.Help.Unbound, 'help unbound flag from toml');
  CheckEqual('', L.Problem, 'new keybind keys parse clean');
  { T4.5：冲突只报不拒——配置原值保留，Problem 载可操作行文（启动写 stderr）。 }
  L := LoadOf('[keybinds]' + #10 + 'help = "ctrl+c"' + #10);
  CheckTrue(Pos('键位冲突', L.Problem) > 0, 'conflict reported in problem');
  CheckTrue(Pos('cancel', L.Problem) > 0, 'conflict names cancel');
  CheckTrue(Pos('help', L.Problem) > 0, 'conflict names help');
  CheckEqual('ctrl+c', KeybindSpecText(L.Keybinds.Help),
    'conflicting config kept (advise, do not reject)');
  { E4：`tui.editor.*` 十六键经真实 TOML 直驱解析终值（行为键 + 颜色覆写）。 }
  L := LoadOf('[tui.editor]' + #10 +
    'line_numbers = false' + #10 +
    'sign_column = false' + #10 +
    'gutter_pad = 0' + #10 +
    'tab_width = 8' + #10 +
    'cursorline = false' + #10 +
    'colorcolumn = 80' + #10 +
    'eol_marks = true' + #10 +
    'wrap = false' + #10 +
    'scrolloff = 3' + #10 +
    'highlight_max_lines = 500' + #10 +
    '[tui.editor.color]' + #10 +
    'gutter = "#112233"' + #10 +
    'cursorline = "445566"' + #10 +
    'sign = ""' + #10);
  CheckFalse(L.Editor.LineNumbers, 'editor line numbers off from toml');
  CheckFalse(L.Editor.SignColumn, 'editor sign column off from toml');
  CheckEqual(0, L.Editor.GutterPad, 'editor gutter pad 0 from toml');
  CheckEqual(8, L.Editor.TabWidth, 'editor tab width 8 from toml');
  CheckFalse(L.Editor.CursorLine, 'editor cursorline off from toml');
  CheckEqual(80, L.Editor.ColorColumn, 'editor colorcolumn 80 from toml');
  CheckTrue(L.Editor.EolMarks, 'editor eol marks on from toml');
  CheckFalse(L.Editor.Wrap, 'editor wrap off from toml');
  CheckEqual(3, L.Editor.ScrollOff, 'editor scrolloff 3 from toml');
  CheckEqual(500, L.Editor.HighlightMaxLines, 'editor cap 500 from toml');
  CheckTrue(L.Editor.HasGutterFg, 'editor gutter color override');
  CheckTrue(ColorEquals(L.Editor.GutterFg, RgbColor($11, $22, $33)),
    'editor gutter color value');
  CheckTrue(L.Editor.HasCursorLineBg, 'editor cursorline color override');
  CheckTrue(ColorEquals(L.Editor.CursorLineBg, RgbColor($44, $55, $66)),
    'editor cursorline color value');
  CheckFalse(L.Editor.HasSignFg, 'empty editor color = along theme');
  CheckEqual('', L.Problem, 'valid editor keys leave no problem note');

  { 越界 → 解析期钳制（唯一钳制实现 = EditorOptionsNormalize） }
  L := LoadOf('[tui.editor]' + #10 +
    'gutter_pad = 99' + #10 +
    'tab_width = 0' + #10 +
    'scrolloff = 999' + #10 +
    'highlight_max_lines = 99999' + #10);
  CheckEqual(8, L.Editor.GutterPad, 'editor pad clamped high');
  CheckEqual(1, L.Editor.TabWidth, 'editor tab clamped low');
  CheckEqual(100, L.Editor.ScrollOff, 'editor scrolloff clamped high');
  CheckEqual(10000, L.Editor.HighlightMaxLines, 'editor cap clamped high');

  { 坏颜色 → 沿主题 + Problem（不阻断启动，与 keybinds 同策） }
  L := LoadOf('[tui.editor.color]' + #10 + 'gutter = "bogus"' + #10);
  CheckFalse(L.Editor.HasGutterFg, 'bad editor color falls back to theme');
  CheckTrue(Pos('tui.editor.color.gutter', L.Problem) > 0,
    'bad editor color noted in problem');

  { 只写别的键 → 键位表与默认表逐项等价（本刀零回归的底线） }
  L := LoadOf('[agent]' + #10 + 'max_rounds = 3' + #10);
  CheckTrue(MatchKeybind(L.Keybinds, KeyCharEvent(Ord('c'), [kmCtrl]).Key, Act13t),
    'other-keys-only keeps ctrl+c');
  CheckTrue(Act13t = taCancel, 'still cancel');

  { nil 配置（无配置启动）→ 全缺省 }
  CheckDefaults('nil-cfg', ResolvePresentation(nil));
end;

procedure TestCliParse;
var
  Cmd: TCliCommand;
  Rest: TCliStringArray;
  Rc: Integer;
  Mode: TCliSessionMode;
  Sid: string;
begin
  Rc := ParseCliCommand(['version'], Cmd, Rest, Mode, Sid);
  CheckEqual(Int64(0), Int64(Rc), 'parse version rc');
  CheckEqual(Ord(ccVersion), Ord(Cmd), 'parse version cmd');
  Rc := ParseCliCommand(['analyze', 'x'], Cmd, Rest, Mode, Sid);
  CheckEqual(Int64(0), Int64(Rc), 'parse analyze rc');
  CheckEqual(Ord(ccAnalyze), Ord(Cmd), 'parse analyze cmd');
  CheckEqual(Int64(1), Int64(Length(Rest)), 'analyze rest len');
  Rc := ParseCliCommand(['bogus'], Cmd, Rest, Mode, Sid);
  CheckEqual(Int64(1), Int64(Rc), 'parse unknown rc');
  CheckEqual(Ord(ccUnknown), Ord(Cmd), 'parse unknown cmd');
  Rc := ParseCliCommand(['-r', 'abc'], Cmd, Rest, Mode, Sid);
  CheckEqual(Int64(0), Int64(Rc), 'parse resume rc');
  CheckEqual(Ord(ccResume), Ord(Cmd), 'parse resume cmd');
  CheckEqual('abc', Sid, 'resume id');
  Rc := ParseCliCommand(['-c', '-r', 'x'], Cmd, Rest, Mode, Sid);
  CheckEqual(Int64(1), Int64(Rc), 'mutex flags fail');

  { MC5 可观测面入口：`daemon status` 命令面（与 mcp/workflow 同族解析）。 }
  Rc := ParseCliCommand(['daemon', 'status'], Cmd, Rest, Mode, Sid);
  CheckEqual(Int64(0), Int64(Rc), 'parse daemon status rc');
  CheckEqual(Ord(ccDaemonStatus), Ord(Cmd), 'parse daemon status cmd');
  CheckEqual(Int64(0), Int64(Length(Rest)), 'daemon status no rest');
  Rc := ParseCliCommand(['daemon', 'status', '--uds', '/tmp/x'], Cmd, Rest, Mode, Sid);
  CheckEqual(Int64(0), Int64(Rc), 'parse daemon status with uds rc');
  CheckEqual(Int64(2), Int64(Length(Rest)), 'flags passed through to Rest');
  { 缺子式 / 未知子式：用法错（1），不得静默当成别的命令。 }
  Rc := ParseCliCommand(['daemon'], Cmd, Rest, Mode, Sid);
  CheckEqual(Int64(1), Int64(Rc), 'daemon without sub → usage error');
  Rc := ParseCliCommand(['daemon', 'bogus'], Cmd, Rest, Mode, Sid);
  CheckEqual(Int64(1), Int64(Rc), 'daemon unknown sub → usage error');

  { A01：login/logout/auth 命令面。 }
  Rc := ParseCliCommand(['login', 'openai', '--api-key-stdin'], Cmd, Rest,
    Mode, Sid);
  CheckEqual(Int64(0), Int64(Rc), 'parse login rc');
  CheckEqual(Ord(ccLogin), Ord(Cmd), 'parse login cmd');
  CheckEqual(Int64(2), Int64(Length(Rest)), 'login rest len');
  Rc := ParseCliCommand(['logout', '--all'], Cmd, Rest, Mode, Sid);
  CheckEqual(Ord(ccLogout), Ord(Cmd), 'parse logout cmd');
  CheckEqual(Int64(1), Int64(Length(Rest)), 'logout rest len');
  Rc := ParseCliCommand(['auth', 'status', 'openai'], Cmd, Rest, Mode, Sid);
  CheckEqual(Ord(ccAuth), Ord(Cmd), 'parse auth status cmd');
  CheckEqual(Int64(2), Int64(Length(Rest)), 'auth status rest len');
  Rc := ParseCliCommand(['auth', 'migrate-keyring'], Cmd, Rest, Mode, Sid);
  CheckEqual(Ord(ccAuth), Ord(Cmd), 'parse auth migrate cmd');
  Rc := ParseCliCommand(['auth', 'bogus'], Cmd, Rest, Mode, Sid);
  CheckEqual(Int64(1), Int64(Rc), 'auth unknown sub usage error');
end;

procedure TestCliResumeMissing;
begin
  CheckEqual(Int64(1), Int64(RunCli(['-r', 'definitely-missing-id-xyz'])),
    'resume missing → 1');
end;

procedure TestRuntimePersistTurn;
var
  Home, WKey, EvPath: string;
  Sess: TSession;
  Rt: TRuntime;
  Lines: TStringArray;
begin
  Home := TempDir('', 'code888-rt-persist-');
  WKey := EncodeWorkspaceKey('/ws/rt');
  ClearProviderRegistry;
  EnsureFakeRegistered('persist-fold-reply');
  Sess := TSession.Create('rt-sess', '/ws/rt');
  Rt := TRuntime.Create;
  try
    Rt.BindSession(Sess, False);
    Rt.SetProvider(ResolveProvider('fake'));
    Rt.Assembly.EnableSessionPersist(Home, WKey);
    Rt.RunTurnText('hello persist');
    EvPath := PathJoin2(Sess.PersistDir, 'events.jsonl');
    CheckTrue(Exists(EvPath), 'events on disk after turn');
    Lines := ReadFileLines(EvPath);
    CheckTrue(Length(Lines) >= 2, 'multiple event lines');
    CheckTrue(Exists(PathJoin2(Sess.PersistDir, 'meta.json')), 'meta exists');
    Rt.Cancel;
    CheckTrue(Exists(Sess.PersistDir), 'cancel keeps dir');
    CheckTrue(Pos('persist-fold-reply', ReadFileText(EvPath)) > 0,
      'folded reply in jsonl');
  finally
    Rt.Free;
    Sess.Free;
    ClearProviderRegistry;
    try
      RemoveAll(Home);
    except
    end;
  end;
end;

procedure TestCliResumeCorruptExit2;
var
  Home, Dir, EvPath: string;
  S: TSession;
  Rc: Integer;
  HomeAnsi, NameAnsi: AnsiString;
begin
  Home := TempDir('', 'code888-cli-corr-');
  S := CreatePersistedSession(Home, '/ws/cli', 'corr-cli');
  Dir := S.PersistDir;
  S.Free;
  EvPath := PathJoin2(Dir, 'events.jsonl');
  WriteFileText(EvPath, '{bad-json-line' + #10);
  HomeAnsi := AnsiString(Home);
  NameAnsi := 'CODE888_HOME';
  platform_env_set(PAnsiChar(NameAnsi), PAnsiChar(HomeAnsi));
  try
    Rc := RunCli(['-r', 'corr-cli']);
    CheckEqual(Int64(2), Int64(Rc), 'corrupt → exit 2');
  finally
    platform_env_unset(PAnsiChar(NameAnsi));
    try
      RemoveAll(Home);
    except
    end;
  end;
end;

procedure TestLoadSessionByIdScan;
var
  Home: string;
  S, L: TSession;
begin
  Home := TempDir('', 'code888-byid-');
  S := CreatePersistedSession(Home, '/other/root', 'scan-me');
  S.AppendEvent(MakeMessageAppendedEvent('e1', 't', 'test',
    MakeTextMessage('m', mrUser, 'by-id')));
  S.SaveMeta;
  S.Free;
  L := LoadSessionById(Home, 'scan-me');
  try
    CheckEqual('scan-me', L.Id, 'id');
    CheckEqual(Int64(1), Int64(L.MessageCount), 'msg rebuilt');
  finally
    L.Free;
    try
      RemoveAll(Home);
    except
    end;
  end;
end;

procedure TestCliContinueEmptyExit1;
var
  Home: string;
  HomeAnsi, NameAnsi: AnsiString;
begin
  { 空 home：-c 在当前 workspace 下无会话 → exit 1 }
  Home := TempDir('', 'code888-cli-c-empty-');
  MkdirAll(Home);
  HomeAnsi := AnsiString(Home);
  NameAnsi := 'CODE888_HOME';
  platform_env_set(PAnsiChar(NameAnsi), PAnsiChar(HomeAnsi));
  try
    CheckEqual(Int64(1), Int64(RunCli(['-c'])), 'continue empty → 1');
  finally
    platform_env_unset(PAnsiChar(NameAnsi));
    try
      RemoveAll(Home);
    except
    end;
  end;
end;

procedure TestCliContinueOk;
var
  Home, Root: string;
  S: TSession;
  HomeAnsi, NameAnsi: AnsiString;
  Rc: Integer;
  Cmd: TCliCommand;
  Rest: TCliStringArray;
  Mode: TCliSessionMode;
  Sid: string;
begin
  Rc := ParseCliCommand(['-c'], Cmd, Rest, Mode, Sid);
  CheckEqual(Int64(0), Int64(Rc), 'parse -c rc');
  CheckEqual(Ord(ccContinue), Ord(Cmd), 'parse -c → ccContinue');

  Home := TempDir('', 'code888-cli-c-ok-');
  Root := GetCwd; { -c 用 GetCwd 作逻辑根 }
  S := CreatePersistedSession(Home, Root, 'cont-ok');
  S.AppendMessage(MakeTextMessage('m1', mrUser, 'hello-c'));
  S.AppendEvent(MakeMessageAppendedEvent(S.NextId('ev'), '2026-07-31T14:00:00Z',
    'test', S.GetMessage(0)));
  S.Free;
  HomeAnsi := AnsiString(Home);
  NameAnsi := 'CODE888_HOME';
  platform_env_set(PAnsiChar(NameAnsi), PAnsiChar(HomeAnsi));
  try
    Rc := RunCli(['-c']);
    CheckEqual(Int64(0), Int64(Rc), 'continue ok → 0');
  finally
    platform_env_unset(PAnsiChar(NameAnsi));
    try
      RemoveAll(Home);
    except
    end;
  end;
end;

procedure TestCliContinueCorruptExit2;
var
  Home, Root, Dir, EvPath: string;
  S: TSession;
  HomeAnsi, NameAnsi: AnsiString;
  Rc: Integer;
begin
  Home := TempDir('', 'code888-cli-c-corr-');
  Root := GetCwd;
  S := CreatePersistedSession(Home, Root, 'cont-bad');
  Dir := S.PersistDir;
  S.Free;
  EvPath := PathJoin2(Dir, 'events.jsonl');
  WriteFileText(EvPath, '{not-valid-json' + #10);
  HomeAnsi := AnsiString(Home);
  NameAnsi := 'CODE888_HOME';
  platform_env_set(PAnsiChar(NameAnsi), PAnsiChar(HomeAnsi));
  try
    Rc := RunCli(['-c']);
    CheckEqual(Int64(2), Int64(Rc), 'continue corrupt → 2');
  finally
    platform_env_unset(PAnsiChar(NameAnsi));
    try
      RemoveAll(Home);
    except
    end;
  end;
end;

procedure TestCliSessionIdCreateAndLoad;
var
  Home, Root, Dir: string;
  HomeAnsi, NameAnsi: AnsiString;
  Rc: Integer;
  Cmd: TCliCommand;
  Rest: TCliStringArray;
  Mode: TCliSessionMode;
  Sid: string;
  S: TSession;
begin
  Rc := ParseCliCommand(['-s', 'sid-new'], Cmd, Rest, Mode, Sid);
  CheckEqual(Int64(0), Int64(Rc), 'parse -s');
  CheckEqual(Ord(ccSessionId), Ord(Cmd), 'ccSessionId');
  CheckEqual('sid-new', Sid, 'sid');

  Home := TempDir('', 'code888-cli-s-');
  Root := GetCwd;
  HomeAnsi := AnsiString(Home);
  NameAnsi := 'CODE888_HOME';
  platform_env_set(PAnsiChar(NameAnsi), PAnsiChar(HomeAnsi));
  try
    Rc := RunCli(['-s', 'sid-new']);
    CheckEqual(Int64(0), Int64(Rc), 'create via -s → 0');
    CheckTrue(SessionExists(Home, EncodeWorkspaceKey(Root), 'sid-new'), 'dir exists');
    { second -s loads same id }
    Rc := RunCli(['-s', 'sid-new']);
    CheckEqual(Int64(0), Int64(Rc), 'load via -s → 0');
    S := LoadSession(Home, EncodeWorkspaceKey(Root), 'sid-new');
    try
      CheckEqual('sid-new', S.Id, 'loaded id');
      Dir := S.PersistDir;
      CheckTrue(Exists(PathJoin2(Dir, 'meta.json')), 'meta after -s');
    finally
      S.Free;
    end;
  finally
    platform_env_unset(PAnsiChar(NameAnsi));
    try
      RemoveAll(Home);
    except
    end;
  end;
end;

procedure TestCliSessionIdCorruptExit2;
var
  Home, Root, Dir, EvPath: string;
  S: TSession;
  HomeAnsi, NameAnsi: AnsiString;
  Rc: Integer;
begin
  Home := TempDir('', 'code888-cli-s-corr-');
  Root := GetCwd;
  S := CreatePersistedSession(Home, Root, 'sid-bad');
  Dir := S.PersistDir;
  S.Free;
  EvPath := PathJoin2(Dir, 'events.jsonl');
  WriteFileText(EvPath, '{bad' + #10);
  HomeAnsi := AnsiString(Home);
  NameAnsi := 'CODE888_HOME';
  platform_env_set(PAnsiChar(NameAnsi), PAnsiChar(HomeAnsi));
  try
    Rc := RunCli(['-s', 'sid-bad']);
    CheckEqual(Int64(2), Int64(Rc), '-s corrupt → 2');
  finally
    platform_env_unset(PAnsiChar(NameAnsi));
    try
      RemoveAll(Home);
    except
    end;
  end;
end;

procedure TestRuntimeCancelWritesEvent;
var
  Home, WKey: string;
  Sess: TSession;
  Rt: TRuntime;
  EvCnt: Integer;
begin
  Home := TempDir('', 'code888-rt-cancel-');
  WKey := EncodeWorkspaceKey('/ws/rt');
  ClearProviderRegistry;
  EnsureFakeRegistered('cancel-test');
  Sess := TSession.Create('cancel-sess', '/ws/rt');
  Rt := TRuntime.Create;
  try
    Rt.BindSession(Sess, False);
    Rt.SetProvider(ResolveProvider('fake'));
    Rt.Assembly.EnableSessionPersist(Home, WKey);
    Rt.Cancel;
    EvCnt := Sess.EventCount;
    CheckTrue(EvCnt > 0, 'cancel writes event');
    Sess.SaveMeta;
  finally
    Rt.Free;
    Sess.Free;
    ClearProviderRegistry;
    try RemoveAll(Home); except end;
  end;
end;

{ 集成：Phase 3 tools 注册 → SetTools → RunTurn 传递 specs }
procedure TestRuntimeToolsInject;
var
  Home, WKey: string;
  Sess: TSession;
  Rt: TRuntime;
  Specs: array of TToolSpec;
  Names: TStringArray;
  I: Integer;
begin
  ClearTools;
  CheckTrue(RegisterPhase3Tools, 'register phase 3');
  Names := ListTools;
  CheckEqual(20, Length(Names), '20 tools (K6.9 image_generate + Terminal)');

  Home := TempDir('', 'code888-rt-tools-');
  WKey := EncodeWorkspaceKey('/ws/rt');
  ClearProviderRegistry;
  EnsureFakeRegistered('tools-inject-reply');
  Sess := TSession.Create('tools-sess', '/ws/rt');
  Rt := TRuntime.Create;
  try
    { 注入工具 specs }
    SetLength(Specs, Length(Names));
    for I := 0 to High(Names) do
      Specs[I] := MakeToolSpec(Names[I], '', TOwnedJson('{}'), pcRead, seNone);
    Rt.SetTools(Specs);

    Rt.BindSession(Sess, False);
    Rt.SetProvider(ResolveProvider('fake'));
    Rt.Assembly.EnableSessionPersist(Home, WKey);

    { RunTurn 不应因 tools 注入而失败 }
    Rt.RunTurnText('list tools');
    CheckTrue(Sess.MessageCount >= 2, 'messages after turn');
  finally
    Rt.Free;
    Sess.Free;
    ClearProviderRegistry;
    ClearTools;
    try RemoveAll(Home); except end;
  end;
end;

{ ── S3: tool 执行闭环 ────────────────────────────────────────────────────── }

type
  { 多轮 provider：第一次返 tool_use delta，第二次返 text }
  TMultiTurnProvider = class(TInterfacedObject, TLLMProvider)
  private
    FCallCount: Integer;
    FDeltas1: TStreamDeltaArray;
    FDeltas2: TStreamDeltaArray;
  public
    constructor Create(AD1, AD2: array of TStreamDelta);
    procedure SetAPIKey(const Key: string);
    function APIKey: string;
    procedure SetKeyEnvName(const AName: string);
    function RefreshAPIKey: Boolean;
    procedure SetBaseURL(const URL: string);
    function ChatCompletion(const Messages: array of TMessage;
      const Tools: array of TToolSpec): ILLMCompletion;
    function GetModels: specialize TArray<TLLMModel>;
    property CallCount: Integer read FCallCount;
  end;

  { M8 ③: 三段 provider——D1/D2 工具轮、D3 纯文本收尾 }
  TMultiTurn3Provider = class(TInterfacedObject, TLLMProvider)
  private
    FCallCount: Integer;
    FDeltas1: TStreamDeltaArray;
    FDeltas2: TStreamDeltaArray;
    FDeltas3: TStreamDeltaArray;
  public
    constructor Create(AD1, AD2, AD3: array of TStreamDelta);
    procedure SetAPIKey(const Key: string);
    function APIKey: string;
    procedure SetKeyEnvName(const AName: string);
    function RefreshAPIKey: Boolean;
    procedure SetBaseURL(const URL: string);
    function ChatCompletion(const Messages: array of TMessage;
      const Tools: array of TToolSpec): ILLMCompletion;
    function GetModels: specialize TArray<TLLMModel>;
    property CallCount: Integer read FCallCount;
  end;

  { M8 ④: 第一段 run_agent tool_use；第二段子代理推理抛错；其后纯文本 }
  TSubFailProvider = class(TInterfacedObject, TLLMProvider)
  private
    FCallCount: Integer;
    FDeltas1: TStreamDeltaArray;
    FDeltas3: TStreamDeltaArray;
  public
    constructor Create(AD1, AD3: array of TStreamDelta);
    procedure SetAPIKey(const Key: string);
    function APIKey: string;
    procedure SetKeyEnvName(const AName: string);
    function RefreshAPIKey: Boolean;
    procedure SetBaseURL(const URL: string);
    function ChatCompletion(const Messages: array of TMessage;
      const Tools: array of TToolSpec): ILLMCompletion;
    function GetModels: specialize TArray<TLLMModel>;
    property CallCount: Integer read FCallCount;
  end;

constructor TMultiTurnProvider.Create(AD1, AD2: array of TStreamDelta);
var
  I: Integer;
begin
  inherited Create;
  SetLength(FDeltas1, Length(AD1));
  for I := 0 to High(AD1) do
    FDeltas1[I] := AD1[I];
  SetLength(FDeltas2, Length(AD2));
  for I := 0 to High(AD2) do
    FDeltas2[I] := AD2[I];
  FCallCount := 0;
end;

procedure TMultiTurnProvider.SetAPIKey(const Key: string);
begin
end;

{ B8：测试替身无 key 来源 }
procedure TMultiTurnProvider.SetKeyEnvName(const AName: string);
begin
end;

function TMultiTurnProvider.RefreshAPIKey: Boolean;
begin
  Result := False;
end;

function TMultiTurnProvider.APIKey: string;
begin
  Result := '';
end;

procedure TMultiTurnProvider.SetBaseURL(const URL: string);
begin
end;

function TMultiTurnProvider.ChatCompletion(const Messages: array of TMessage;
  const Tools: array of TToolSpec): ILLMCompletion;
begin
  Inc(FCallCount);
  if FCallCount = 1 then
    Result := TBufferedCompletion.Create(FDeltas1)
  else
    Result := TBufferedCompletion.Create(FDeltas2);
end;

constructor TMultiTurn3Provider.Create(AD1, AD2, AD3: array of TStreamDelta);
var
  I: Integer;
begin
  inherited Create;
  SetLength(FDeltas1, Length(AD1));
  for I := 0 to High(AD1) do
    FDeltas1[I] := AD1[I];
  SetLength(FDeltas2, Length(AD2));
  for I := 0 to High(AD2) do
    FDeltas2[I] := AD2[I];
  SetLength(FDeltas3, Length(AD3));
  for I := 0 to High(AD3) do
    FDeltas3[I] := AD3[I];
  FCallCount := 0;
end;

procedure TMultiTurn3Provider.SetAPIKey(const Key: string);
begin
end;

{ B8：测试替身无 key 来源 }
procedure TMultiTurn3Provider.SetKeyEnvName(const AName: string);
begin
end;

function TMultiTurn3Provider.RefreshAPIKey: Boolean;
begin
  Result := False;
end;

function TMultiTurn3Provider.APIKey: string;
begin
  Result := '';
end;

procedure TMultiTurn3Provider.SetBaseURL(const URL: string);
begin
end;

function TMultiTurn3Provider.ChatCompletion(const Messages: array of TMessage;
  const Tools: array of TToolSpec): ILLMCompletion;
begin
  Inc(FCallCount);
  case FCallCount of
    1: Result := TBufferedCompletion.Create(FDeltas1);
    2: Result := TBufferedCompletion.Create(FDeltas2);
  else
    Result := TBufferedCompletion.Create(FDeltas3);
  end;
end;

function TMultiTurn3Provider.GetModels: specialize TArray<TLLMModel>;
begin
  Result := nil;
end;

constructor TSubFailProvider.Create(AD1, AD3: array of TStreamDelta);
var
  I: Integer;
begin
  inherited Create;
  SetLength(FDeltas1, Length(AD1));
  for I := 0 to High(AD1) do
    FDeltas1[I] := AD1[I];
  SetLength(FDeltas3, Length(AD3));
  for I := 0 to High(AD3) do
    FDeltas3[I] := AD3[I];
  FCallCount := 0;
end;

procedure TSubFailProvider.SetAPIKey(const Key: string);
begin
end;

{ B8：测试替身无 key 来源 }
procedure TSubFailProvider.SetKeyEnvName(const AName: string);
begin
end;

function TSubFailProvider.RefreshAPIKey: Boolean;
begin
  Result := False;
end;

function TSubFailProvider.APIKey: string;
begin
  Result := '';
end;

procedure TSubFailProvider.SetBaseURL(const URL: string);
begin
end;

function TSubFailProvider.ChatCompletion(const Messages: array of TMessage;
  const Tools: array of TToolSpec): ILLMCompletion;
begin
  Inc(FCallCount);
  case FCallCount of
    1: Result := TBufferedCompletion.Create(FDeltas1);
    2: raise ELLMError.CreateEx(lecOther, 'sub boom');
  else
    Result := TBufferedCompletion.Create(FDeltas3);
  end;
end;

function TSubFailProvider.GetModels: specialize TArray<TLLMModel>;
begin
  Result := nil;
end;

function TMultiTurnProvider.GetModels: specialize TArray<TLLMModel>;
begin
  Result := nil;
end;

{ ── S32: subagent 嵌套 turn ──────────────────────────────────────────────── }

type
  { 子代理探测 provider：按调用序 1=主(run_agent tool_use) 2=子(text)
    3=主(text)；录制每次的 Tools 名与消息首文本 }
  TSubagentProbeProvider = class(TInterfacedObject, TLLMProvider)
  private
    FCallCount: Integer;
    FSubFirstText: string;
    FSubToolNames: string;
    FMainHasRunAgent: Boolean;
  public
    procedure SetAPIKey(const Key: string);
    function APIKey: string;
    procedure SetKeyEnvName(const AName: string);
    function RefreshAPIKey: Boolean;
    procedure SetBaseURL(const URL: string);
    function ChatCompletion(const Messages: array of TMessage;
      const Tools: array of TToolSpec): ILLMCompletion;
    function GetModels: specialize TArray<TLLMModel>;
    property CallCount: Integer read FCallCount;
    property SubFirstText: string read FSubFirstText;
    property SubToolNames: string read FSubToolNames;
    property MainHasRunAgent: Boolean read FMainHasRunAgent;
  end;

procedure TSubagentProbeProvider.SetAPIKey(const Key: string);
begin
end;

{ B8：测试替身无 key 来源 }
procedure TSubagentProbeProvider.SetKeyEnvName(const AName: string);
begin
end;

function TSubagentProbeProvider.RefreshAPIKey: Boolean;
begin
  Result := False;
end;

function TSubagentProbeProvider.APIKey: string;
begin
  Result := '';
end;

procedure TSubagentProbeProvider.SetBaseURL(const URL: string);
begin
end;

function ToolNamesJoined(const Tools: array of TToolSpec): string;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to High(Tools) do
  begin
    if Result <> '' then
      Result := Result + ',';
    Result := Result + Tools[I].Name;
  end;
end;

function FirstTextOf(const Messages: array of TMessage): string;
var
  I, J: Integer;
begin
  Result := '';
  for I := 0 to High(Messages) do
  begin
    { T-21：系统文本由 runtime 前置，测试替身按首条非系统消息判定请求语义 }
    if Messages[I].Role = mrSystem then
      Continue;
    for J := 0 to High(Messages[I].Parts) do
      if Messages[I].Parts[J].Kind = pkText then
      begin
        Result := Result + Messages[I].Parts[J].Text;
        if Result <> '' then
          Exit;
      end;
  end;
end;

function TSubagentProbeProvider.ChatCompletion(
  const Messages: array of TMessage;
  const Tools: array of TToolSpec): ILLMCompletion;
var
  D: TStreamDeltaArray;
begin
  Inc(FCallCount);
  if FCallCount = 1 then
  begin
    { 主 turn：run_agent tool_use }
    FMainHasRunAgent := Pos(TOOL_RUN_AGENT, ToolNamesJoined(Tools)) > 0;
    SetLength(D, 3);
    D[0] := EmptyStreamDelta;
    D[0].Kind := sdkToolUseStart;
    D[0].ToolId := 'call_sub';
    D[0].ToolName := TOOL_RUN_AGENT;
    D[0].ToolIndex := 0;
    D[1] := EmptyStreamDelta;
    D[1].Kind := sdkToolUseEnd;
    D[1].ToolId := 'call_sub';
    D[1].ToolInput := TOwnedJson('{"prompt":"sub task"}');
    D[2] := EmptyStreamDelta;
    D[2].Kind := sdkMessageEnd;
    D[2].FinishReason := frToolCalls;
    D[2].Done := True;
  end
  else if FCallCount = 2 then
  begin
    { 子代理上下文：录制；返子代理最终文本 }
    FSubFirstText := FirstTextOf(Messages);
    FSubToolNames := ToolNamesJoined(Tools);
    SetLength(D, 2);
    D[0] := EmptyStreamDelta;
    D[0].Kind := sdkTextDelta;
    D[0].Text := 'subagent report: done';
    D[1] := EmptyStreamDelta;
    D[1].Kind := sdkMessageEnd;
    D[1].FinishReason := frStop;
    D[1].Done := True;
  end
  else
  begin
    { 主 turn 收尾 }
    SetLength(D, 2);
    D[0] := EmptyStreamDelta;
    D[0].Kind := sdkTextDelta;
    D[0].Text := 'main final';
    D[1] := EmptyStreamDelta;
    D[1].Kind := sdkMessageEnd;
    D[1].FinishReason := frStop;
    D[1].Done := True;
  end;
  Result := TBufferedCompletion.Create(D);
end;

function TSubagentProbeProvider.GetModels: specialize TArray<TLLMModel>;
begin
  Result := nil;
end;


procedure TestRuntimeToolExecLoop;
var
  Home, WKey, TmpDir, FilePath: string;
  Sess: TSession;
  Rt: TRuntime;
  Specs: TToolSpecArray;
  PermCtx: TPermissionContext;
  ToolCtx: TToolContext;
  Prov: TMultiTurnProvider;
  D1, D2: array of TStreamDelta;
  D: TStreamDelta;
  Msg: TMessage;
  ToolResults: TToolResultArray;
  RI: Integer;
  RP: string;
  RFound: Boolean;
begin
  ClearTools;
  CheckTrue(RegisterPhase3Tools, 'register phase 3');
  Specs := ListToolSpecs;

  TmpDir := TmpRoot('s3') + IntToStr(GetTickCount64);
  MkdirAll(TmpDir, PermDirDefault);
  FilePath := PathJoinN([TmpDir, 'hello.txt']);
  WriteFileText(FilePath, 'hello from tool', PermDefault);

  Home := PathJoinN([GetTempDir, 'code888-s3-home-' + IntToStr(GetTickCount64 mod 1000000)]);
  WKey := EncodeWorkspaceKey('/ws/s3');
  Sess := TSession.Create('s3-sess', '/ws/s3');
  Rt := TRuntime.Create;
  try
    { 构建多轮 delta：第一次返 ReadFile tool_use，第二次返 text }
    SetLength(D1, 3);
    D := EmptyStreamDelta;
    D.Kind := sdkToolUseStart;
    D.ToolId := 'call_1';
    D.ToolName := TOOL_READFILE;
    D.ToolIndex := 0;
    D1[0] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkToolUseEnd;
    D.ToolId := 'call_1';
    D.ToolInput := TOwnedJson('{"path":"hello.txt"}');
    D1[1] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkMessageEnd;
    D.FinishReason := frToolCalls;
    D.Done := True;
    D1[2] := D;

    SetLength(D2, 2);
    D := EmptyStreamDelta;
    D.Kind := sdkTextDelta;
    D.Text := 'file read ok';
    D2[0] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkMessageEnd;
    D.FinishReason := frStop;
    D.Done := True;
    D2[1] := D;

    Prov := TMultiTurnProvider.Create(D1, D2);

    Rt.SetTools(Specs);
    Rt.BindSession(Sess, False);
    Rt.SetProvider(Prov);

    { 权限上下文：允许读 }
    PermCtx := DefaultPermissionContext;
    PermCtx.LogicalRoot := TmpDir;
    PermCtx.Trusted := True;
    Rt.Assembly.SetPermissionContext(PermCtx);

    { 工具上下文 }
    ToolCtx.LogicalRoot := TmpDir;
    ToolCtx.GitRepo := nil;
    Rt.Assembly.SetToolContext(ToolCtx);

    Rt.Assembly.EnableSessionPersist(Home, WKey);

    Rt.RunTurnText('read hello.txt');

    { 验证：provider 被调用 2 次 }
    CheckEqual(2, Prov.CallCount, 'provider called twice');

    { 验证：session 有 4 条消息
      1=用户, 2=assistant(tool_use), 3=tool_result, 4=assistant(text) }
    CheckEqual(4, Sess.MessageCount, '4 messages');

    { 第 3 条是 tool_result }
    Msg := Sess.GetMessage(2);
    CheckEqual(Ord(mrTool), Ord(Msg.Role), 'msg 3 is tool role');
    ToolResults := CollectToolResults(Msg);
    CheckEqual(1, Length(ToolResults), '1 tool result');
    CheckTrue(ToolResults[0].Ok, 'tool result ok');
    CheckTrue(Pos('hello from tool', ToolResults[0].Text) > 0, 'tool result content');

    { 第 4 条是最终 assistant text }
    Msg := Sess.GetMessage(3);
    CheckEqual(Ord(mrAssistant), Ord(Msg.Role), 'msg 4 is assistant');
    CheckTrue(Length(Msg.Parts) > 0, 'msg 4 has parts');
    CheckTrue(Pos('file read ok', Msg.Parts[0].Text) > 0, 'final text');

    { F02：工具授权收据落 session（所有已知工具同入口）。 }
    RFound := False;
    for RI := 0 to Sess.EventCount - 1 do
      if Sess.GetEvent(RI).Kind = EK_TOOL_RECEIPT then
      begin
        RP := string(Sess.GetEvent(RI).Payload);
        CheckTrue(Pos('"tool":"' + TOOL_READFILE + '"', RP) > 0,
          'receipt tool');
        CheckTrue(Pos('"allow":true', RP) > 0, 'receipt allow');
        CheckTrue(Pos('"denial":"none"', RP) > 0, 'receipt no denial');
        RFound := True;
      end;
    CheckTrue(RFound, 'tool receipt emitted');
  finally
    Rt.Free;
    Sess.Free;
    ClearTools;
    try RemoveAll(Home); except end;
    try RemoveAll(TmpDir); except end;
  end;
end;


{ S32: 本地确认回调（run_agent 需确认；隔离于 S10 全局） }
var
  S32ConfirmCount: Integer;
  S32ConfirmResult: Boolean;
  S32LastToolName: string;
  S32Feedback: string;

function S32ConfirmHandler(const AToolName, AReason: string;
  out AApproved: Boolean; out AFeedback: string;
  out AAlways: Boolean): Boolean;
begin
  Inc(S32ConfirmCount);
  S32LastToolName := AToolName;
  AApproved := S32ConfirmResult;
  AFeedback := S32Feedback;
  AAlways := False;
  Result := True;
end;

{ B62 痛点探针共享状态（子流排空开始事件 + 已排空计数；排空在 turn 线程，
  主线程在 Done join 后读） }
var
  GSubDrainStarted: IEvent;
  GSubDrained: Integer;

type
  TSubDrainCompletion = class(TInterfacedObject, ILLMCompletion)
  private
    FLeft: Integer;
    FEndSent: Boolean;
  public
    constructor Create(ADeltas: Integer);
    function NextDelta(out Delta: TStreamDelta): Boolean;
    procedure Cancel;
  end;

  { 主调返 run_agent tool_use，子调慢排空（400×5ms），收尾返终文本 }
  TSubDrainCancelProvider = class(TInterfacedObject, TLLMProvider)
  private
    FCallCount: Integer;
  public
    procedure SetAPIKey(const Key: string);
    function APIKey: string;
    procedure SetKeyEnvName(const AName: string);
    function RefreshAPIKey: Boolean;
    procedure SetBaseURL(const URL: string);
    function ChatCompletion(const Messages: array of TMessage;
      const Tools: array of TToolSpec): ILLMCompletion;
    function GetModels: specialize TArray<TLLMModel>;
    property CallCount: Integer read FCallCount;
  end;

  PSubDrainCancelTask = ^TSubDrainCancelTask;
  TSubDrainCancelTask = record
    Rt: TRuntime;
    Done: IEvent;
  end;

constructor TSubDrainCompletion.Create(ADeltas: Integer);
begin
  inherited Create;
  FLeft := ADeltas;
  FEndSent := False;
end;

function TSubDrainCompletion.NextDelta(out Delta: TStreamDelta): Boolean;
begin
  if Assigned(GSubDrainStarted) then
    GSubDrainStarted.SetEvent;
  if FLeft > 0 then
  begin
    Dec(FLeft);
    Inc(GSubDrained);
    MsSleep(5);
    Delta := EmptyStreamDelta;
    Delta.Kind := sdkTextDelta;
    Delta.Text := 'x';
    Exit(True);
  end;
  if not FEndSent then
  begin
    FEndSent := True;
    Delta := EmptyStreamDelta;
    Delta.Kind := sdkMessageEnd;
    Delta.FinishReason := frStop;
    Delta.Done := True;
    Exit(True);
  end;
  Delta := EmptyStreamDelta;
  Result := False;
end;

procedure TSubDrainCompletion.Cancel;
begin
end;

procedure TSubDrainCancelProvider.SetAPIKey(const Key: string);
begin
end;

function TSubDrainCancelProvider.APIKey: string;
begin
  Result := '';
end;

procedure TSubDrainCancelProvider.SetKeyEnvName(const AName: string);
begin
end;

function TSubDrainCancelProvider.RefreshAPIKey: Boolean;
begin
  Result := False;
end;

procedure TSubDrainCancelProvider.SetBaseURL(const URL: string);
begin
end;

function TSubDrainCancelProvider.ChatCompletion(const Messages: array of TMessage;
  const Tools: array of TToolSpec): ILLMCompletion;
var
  D: TStreamDeltaArray;
begin
  Inc(FCallCount);
  if FCallCount = 1 then
  begin
    { 主 turn：run_agent tool_use }
    SetLength(D, 3);
    D[0] := EmptyStreamDelta;
    D[0].Kind := sdkToolUseStart;
    D[0].ToolId := 'call_sub';
    D[0].ToolName := TOOL_RUN_AGENT;
    D[0].ToolIndex := 0;
    D[1] := EmptyStreamDelta;
    D[1].Kind := sdkToolUseEnd;
    D[1].ToolId := 'call_sub';
    D[1].ToolInput := TOwnedJson('{"prompt":"sub task"}');
    D[2] := EmptyStreamDelta;
    D[2].Kind := sdkMessageEnd;
    D[2].FinishReason := frToolCalls;
    D[2].Done := True;
    Result := TBufferedCompletion.Create(D);
  end
  else if FCallCount = 2 then
    { 子代理：慢排空 }
    Result := TSubDrainCompletion.Create(400)
  else
  begin
    { 主 turn 收尾 }
    SetLength(D, 2);
    D[0] := EmptyStreamDelta;
    D[0].Kind := sdkTextDelta;
    D[0].Text := 'main final';
    D[1] := EmptyStreamDelta;
    D[1].Kind := sdkMessageEnd;
    D[1].FinishReason := frStop;
    D[1].Done := True;
    Result := TBufferedCompletion.Create(D);
  end;
end;

function TSubDrainCancelProvider.GetModels: specialize TArray<TLLMModel>;
begin
  Result := nil;
end;

procedure SubDrainCancelTurnProc(AData: Pointer);
var
  Task: PSubDrainCancelTask;
begin
  Task := PSubDrainCancelTask(AData);
  try
    Task^.Rt.RunTurnText('slow sub please');
  except
    on E: ECore do
      { 取消路径不抛；若抛则 Done 仍置位避免测试挂死（M8 S14 同例） }
      ;
  end;
  Task^.Done.SetEvent;
end;

{ B62 痛点回归：主 turn 取消必须打断子代理排空（与 B61 主排空同构；
  锚 codex ShutdownFirst / grok Effect::Quit / opencode SSE abort）。
  修前子排空吃满自然时长且以 soOk 收尾，修后 ECancelAbort 收敛 soAbort，
  tool_result 带 cancelled，主 turn 继续收尾。 }
procedure TestRuntimeSubagentCancelMidDrain;
var
  Home, WKey, TmpDir: string;
  Sess: TSession;
  Rt: TRuntime;
  Specs: TToolSpecArray;
  PermCtx: TPermissionContext;
  ToolCtx: TToolContext;
  Prov: TSubDrainCancelProvider;
  Store: TApprovalStore;
  Task: TSubDrainCancelTask;
  Pool: IThreadPool;
  Msg: TMessage;
  ToolResults: TToolResultArray;
  T0, T1: UInt64;
begin
  ClearTools;
  CheckTrue(RegisterPhase3Tools, 'register phase 3');
  Specs := ListToolSpecs;

  TmpDir := TmpRoot('subcancel') + IntToStr(GetTickCount64);
  MkdirAll(TmpDir, PermDirDefault);
  Home := PathJoinN([GetTempDir, 'code888-subcancel-home-' + IntToStr(GetTickCount64 mod 1000000)]);
  WKey := EncodeWorkspaceKey('/ws/subcancel');
  Sess := TSession.Create('subcancel-sess', '/ws/subcancel');
  Rt := TRuntime.Create;
  try
    Prov := TSubDrainCancelProvider.Create;
    Rt.SetTools(Specs);
    Rt.BindSession(Sess, False);
    Rt.SetProvider(Prov);

    PermCtx := DefaultPermissionContext;
    PermCtx.LogicalRoot := TmpDir;
    PermCtx.Trusted := False;
    Rt.Assembly.SetPermissionContext(PermCtx);

    ToolCtx.LogicalRoot := TmpDir;
    ToolCtx.GitRepo := nil;
    Rt.Assembly.SetToolContext(ToolCtx);

    { run_agent 需确认 → 批准（S32 同例） }
    Store := EmptyApprovalStore;
    Rt.Assembly.SetApprovalStore(Store);
    S32ConfirmCount := 0;
    S32ConfirmResult := True;
    Rt.Assembly.SetConfirmCallback(@S32ConfirmHandler);

    Rt.Assembly.EnableSessionPersist(Home, WKey);

    GSubDrained := 0;
    GSubDrainStarted := Event(False);
    Pool := ThreadPool(1);
    Task.Rt := Rt;
    Task.Done := Event(True);
    Pool.SubmitDirect(@Task, @SubDrainCancelTurnProc);

    { 等子流排空开始，再取消。等待上限只防 teardown 与 worker 竞态
      （高负载下 5s 等不到就 Rt.Free 会 AV）；“取消后 <1000ms 收敛”的
      功能断言不变。 }
    CheckTrue(GSubDrainStarted.WaitTimeout(60 * Int64(1000000000)),
      'sub drain started');
    T0 := GetTickCount64;
    Rt.RequestCancel;
    CheckTrue(Task.Done.WaitTimeout(120 * Int64(1000000000)),
      'turn ended after cancel');
    T1 := GetTickCount64;
    CheckTrue(T1 - T0 < 1000, 'sub drain aborted fast, ms=' +
      IntToStr(T1 - T0));
    CheckTrue(GSubDrained < 100, 'sub drain cut short, n=' +
      IntToStr(GSubDrained));
    CheckEqual(3, Prov.CallCount, 'main tool + sub + main final');
    Msg := Sess.GetMessage(2);
    CheckEqual(Ord(mrTool), Ord(Msg.Role), 'msg 3 is tool role');
    ToolResults := CollectToolResults(Msg);
    CheckEqual(1, Length(ToolResults), '1 tool result');
    { soAbort → AOk=False：取消文本在 Error 面（协议：Ok=false 用 Error） }
    CheckFalse(ToolResults[0].Ok, 'aborted result not ok');
    CheckTrue(Pos('cancelled', ToolResults[0].Error) > 0,
      'tool error reports cancel, got=' +
      Copy(ToolResults[0].Error, 1, 120));
  finally
    Rt.Free;
    Sess.Free;
    ClearTools;
    try RemoveAll(Home); except end;
    try RemoveAll(TmpDir); except end;
  end;
end;

procedure TestRuntimeSubagentFlow;
var
  Home, WKey, TmpDir: string;
  Sess: TSession;
  Rt: TRuntime;
  Specs: TToolSpecArray;
  PermCtx: TPermissionContext;
  ToolCtx: TToolContext;
  Prov: TSubagentProbeProvider;
  Msg: TMessage;
  ToolResults: TToolResultArray;
  Store: TApprovalStore;
begin
  ClearTools;
  CheckTrue(RegisterPhase3Tools, 'register phase 3');
  Specs := ListToolSpecs;

  TmpDir := TmpRoot('s32') + IntToStr(GetTickCount64);
  MkdirAll(TmpDir, PermDirDefault);
  Home := PathJoinN([GetTempDir, 'code888-s32-home-' + IntToStr(GetTickCount64 mod 1000000)]);
  WKey := EncodeWorkspaceKey('/ws/s32');
  Sess := TSession.Create('s32-sess', '/ws/s32');
  Rt := TRuntime.Create;
  try
    Prov := TSubagentProbeProvider.Create;

    Rt.SetTools(Specs);
    Rt.BindSession(Sess, False);
    Rt.SetProvider(Prov);

    PermCtx := DefaultPermissionContext;
    PermCtx.LogicalRoot := TmpDir;
    PermCtx.Trusted := False;
    Rt.Assembly.SetPermissionContext(PermCtx);

    ToolCtx.LogicalRoot := TmpDir;
    ToolCtx.GitRepo := nil;
    Rt.Assembly.SetToolContext(ToolCtx);

    { run_agent 需确认 → 批准 }
    Store := EmptyApprovalStore;
    Rt.Assembly.SetApprovalStore(Store);
    S32ConfirmCount := 0;
    S32ConfirmResult := True;
    Rt.Assembly.SetConfirmCallback(@S32ConfirmHandler);

    Rt.Assembly.EnableSessionPersist(Home, WKey);
    Rt.RunTurnText('analyze repo');

    { provider 调用 3 次：主 tool + 子代理 + 主收尾 }
    CheckEqual(3, Prov.CallCount, 'provider called 3 times');
    { 主 turn 视野包含 run_agent，子代理视野剔除 }
    CheckTrue(Prov.MainHasRunAgent, 'main sees run_agent');
    CheckTrue(Prov.SubToolNames <> '', 'subagent saw tools');
    CheckTrue(Pos(TOOL_RUN_AGENT, Prov.SubToolNames) = 0,
      'subagent tools exclude run_agent');
    { 子代理上下文首文本 = prompt }
    CheckEqual('sub task', Prov.SubFirstText, 'subagent prompt context');

    { session 4 条消息：user / assistant(tool_use) / tool_result / assistant }
    CheckEqual(4, Sess.MessageCount, '4 messages');

    Msg := Sess.GetMessage(2);
    CheckEqual(Ord(mrTool), Ord(Msg.Role), 'msg 3 is tool role');
    ToolResults := CollectToolResults(Msg);
    CheckEqual(1, Length(ToolResults), '1 tool result');
    CheckTrue(ToolResults[0].Ok, 'subagent result ok');
    CheckTrue(Pos('subagent report: done', ToolResults[0].Text) > 0,
      'subagent text returned as tool result');

    Msg := Sess.GetMessage(3);
    CheckEqual(Ord(mrAssistant), Ord(Msg.Role), 'msg 4 is assistant');
    CheckTrue(Length(Msg.Parts) > 0, 'msg 4 has parts');
    CheckTrue(Pos('main final', Msg.Parts[0].Text) > 0, 'final text');

    { 确认回调恰好 1 次（run_agent 审批） }
    CheckEqual(1, S32ConfirmCount, 'run_agent confirmed once');
    CheckEqual(TOOL_RUN_AGENT, S32LastToolName, 'confirmed run_agent');
  finally
    Rt.Free;
    Sess.Free;
    ClearTools;
    try RemoveAll(Home); except end;
    try RemoveAll(TmpDir); except end;
  end;
end;

{ B85: 子代理拒因探针（主 run_agent 批准、子内 plan 附理由拒绝；
  子重问时录下 tool_result 错误文面） }
type
  TB85SubDenyProvider = class(TInterfacedObject, TLLMProvider)
  private
    FCallCount: Integer;
    FRanAgent: Boolean;
  public
    procedure SetAPIKey(const Key: string);
    function APIKey: string;
    procedure SetKeyEnvName(const AName: string);
    function RefreshAPIKey: Boolean;
    procedure SetBaseURL(const URL: string);
    function ChatCompletion(const Messages: array of TMessage;
      const Tools: array of TToolSpec): ILLMCompletion;
    function GetModels: specialize TArray<TLLMModel>;
  end;

var
  B85ConfirmN: Integer;
  B85DeniedErr: string;
  B85PlanApproved: Boolean;
  B87FailCallback: Boolean;

procedure TB85SubDenyProvider.SetAPIKey(const Key: string);
begin
end;

function TB85SubDenyProvider.APIKey: string;
begin
  Result := '';
end;

procedure TB85SubDenyProvider.SetKeyEnvName(const AName: string);
begin
end;

function TB85SubDenyProvider.RefreshAPIKey: Boolean;
begin
  Result := False;
end;

procedure TB85SubDenyProvider.SetBaseURL(const URL: string);
begin
end;

function TB85SubDenyProvider.GetModels: specialize TArray<TLLMModel>;
begin
  Result := nil;
end;

function TB85SubDenyProvider.ChatCompletion(const Messages: array of TMessage;
  const Tools: array of TToolSpec): ILLMCompletion;
var
  D: TStreamDeltaArray;
  MI, PI: Integer;
  LHasResult: Boolean;
begin
  Inc(FCallCount);
  if Pos(TOOL_RUN_AGENT, ToolNamesJoined(Tools)) > 0 then
  begin
    { 主 turn：首轮 run_agent tool_use，其后收尾文本 }
    if not FRanAgent then
    begin
      FRanAgent := True;
      SetLength(D, 3);
      D[0] := EmptyStreamDelta;
      D[0].Kind := sdkToolUseStart;
      D[0].ToolId := 'call_b85sub';
      D[0].ToolName := TOOL_RUN_AGENT;
      D[0].ToolIndex := 0;
      D[1] := EmptyStreamDelta;
      D[1].Kind := sdkToolUseEnd;
      D[1].ToolId := 'call_b85sub';
      D[1].ToolInput := TOwnedJson('{"prompt":"sub task"}');
      D[2] := EmptyStreamDelta;
      D[2].Kind := sdkMessageEnd;
      D[2].FinishReason := frToolCalls;
      D[2].Done := True;
    end
    else
    begin
      SetLength(D, 2);
      D[0] := EmptyStreamDelta;
      D[0].Kind := sdkTextDelta;
      D[0].Text := 'main final';
      D[1] := EmptyStreamDelta;
      D[1].Kind := sdkMessageEnd;
      D[1].FinishReason := frStop;
      D[1].Done := True;
    end;
  end
  else
  begin
    { 子代理：已有 tool_result → 录错收尾；否则 plan tool_use 待拒 }
    LHasResult := False;
    for MI := 0 to High(Messages) do
      for PI := 0 to High(Messages[MI].Parts) do
        if Messages[MI].Parts[PI].Kind = pkToolResult then
        begin
          LHasResult := True;
          if B85DeniedErr = '' then
            B85DeniedErr := Messages[MI].Parts[PI].ToolResult.Error;
        end;
    if LHasResult then
    begin
      SetLength(D, 2);
      D[0] := EmptyStreamDelta;
      D[0].Kind := sdkTextDelta;
      D[0].Text := 'sub done';
      D[1] := EmptyStreamDelta;
      D[1].Kind := sdkMessageEnd;
      D[1].FinishReason := frStop;
      D[1].Done := True;
    end
    else
    begin
      SetLength(D, 3);
      D[0] := EmptyStreamDelta;
      D[0].Kind := sdkToolUseStart;
      D[0].ToolId := 'call_b85plan';
      D[0].ToolName := TOOL_PLAN;
      D[0].ToolIndex := 0;
      D[1] := EmptyStreamDelta;
      D[1].Kind := sdkToolUseEnd;
      D[1].ToolId := 'call_b85plan';
      D[1].ToolInput := TOwnedJson('{"content":"step one"}');
      D[2] := EmptyStreamDelta;
      D[2].Kind := sdkMessageEnd;
      D[2].FinishReason := frToolCalls;
      D[2].Done := True;
    end;
  end;
  Result := TBufferedCompletion.Create(D);
end;

function B85ConfirmHandler(const AToolName, AReason: string;
  out AApproved: Boolean; out AFeedback: string;
  out AAlways: Boolean): Boolean;
begin
  Inc(B85ConfirmN);
  { B87: 仅 plan 可配回调失败（run_agent 恒放行，否则主路先塌） }
  if B87FailCallback and (AToolName <> TOOL_RUN_AGENT) then
    Exit(False);
  if AToolName = TOOL_RUN_AGENT then
  begin
    AApproved := True;
    AFeedback := '';
    AAlways := False;
  end
  else
  begin
    AApproved := B85PlanApproved;
    AAlways := False;
    if B85PlanApproved then
      AFeedback := ''
    else
      AFeedback := 'too vague';
  end;
  Result := True;
end;

{ B85: 子代理内工具拒绝附理由直达子模型（runtime.subagent 第二消费点，
  此前零集成覆盖：主 turn 拒因由 B69 钉，子路径无人走） }
procedure TestRuntimeSubagentDenyFeedback;
var
  Home, WKey, TmpDir: string;
  Sess: TSession;
  Rt: TRuntime;
  Specs: TToolSpecArray;
  PermCtx: TPermissionContext;
  ToolCtx: TToolContext;
  Prov: TB85SubDenyProvider;
  MI, PI: Integer;
  LFinal: string;
  EI, LApprovedN, LDeniedN: Integer;
begin
  ClearTools;
  CheckTrue(RegisterPhase3Tools, 'register phase 3');
  Specs := ListToolSpecs;

  TmpDir := TmpRoot('b85') + IntToStr(GetTickCount64);
  MkdirAll(TmpDir, PermDirDefault);
  Home := PathJoinN([GetTempDir, 'code888-b85-home-' + IntToStr(GetTickCount64 mod 1000000)]);
  WKey := EncodeWorkspaceKey('/ws/b85');
  Sess := TSession.Create('b85-sess', '/ws/b85');
  Rt := TRuntime.Create;
  try
    Prov := TB85SubDenyProvider.Create;

    Rt.SetTools(Specs);
    Rt.BindSession(Sess, False);
    Rt.SetProvider(Prov);

    PermCtx := DefaultPermissionContext;
    PermCtx.LogicalRoot := TmpDir;
    PermCtx.Trusted := False;
    Rt.Assembly.SetPermissionContext(PermCtx);

    ToolCtx.LogicalRoot := TmpDir;
    ToolCtx.GitRepo := nil;
    Rt.Assembly.SetToolContext(ToolCtx);

    B85ConfirmN := 0;
    B85DeniedErr := '';
    B85PlanApproved := False;
    Rt.Assembly.SetApprovalStore(EmptyApprovalStore);
    Rt.Assembly.SetConfirmCallback(@B85ConfirmHandler);

    Rt.Assembly.EnableSessionPersist(Home, WKey);
    Rt.RunTurnText('analyze repo');

    { 子内 plan 被拒，拒因原文进子模型视野（阶段前缀见 MakeToolResultError） }
    CheckEqual('[Authorizing] user denied: plan (feedback: too vague)',
      B85DeniedErr, 'sub deny carries feedback');
    { run_agent 批准 + plan 拒绝各问一次 }
    CheckEqual(2, B85ConfirmN, 'run_agent approved, plan denied');
    { B86: 子内 plan 拒绝落 plan_denied 审计（与主 turn B69 同形） }
    LApprovedN := 0;
    LDeniedN := 0;
    for EI := 0 to Sess.EventCount - 1 do
    begin
      if (Sess.GetEvent(EI).Kind = EK_PLAN_APPROVED) and
         (Pos('call_b85plan', string(Sess.GetEvent(EI).Payload)) > 0) then
        Inc(LApprovedN);
      if (Sess.GetEvent(EI).Kind = EK_PLAN_DENIED) and
         (Pos('call_b85plan', string(Sess.GetEvent(EI).Payload)) > 0) then
        Inc(LDeniedN);
    end;
    CheckEqual(1, LDeniedN, 'sub plan deny audited once');
    CheckEqual(0, LApprovedN, 'deny leaves no approval audit');
    { 子拒绝未卡死主流程：收尾文本落盘 }
    LFinal := '';
    for MI := 0 to Sess.MessageCount - 1 do
      for PI := 0 to High(Sess.GetMessage(MI).Parts) do
        if Sess.GetMessage(MI).Parts[PI].Kind = pkText then
          LFinal := LFinal + Sess.GetMessage(MI).Parts[PI].Text;
    CheckTrue(Pos('main final', LFinal) > 0, 'main turn completes');
  finally
    Rt.Free;
    Sess.Free;
    ClearTools;
    try RemoveAll(Home); except end;
    try RemoveAll(TmpDir); except end;
  end;
end;

{ B86: 子内 plan 批准落 plan_approved 审计（与主 turn B68 同形；
  存储重放不记的规则同 B68，此处只走交互式回调） }
procedure TestRuntimeSubagentPlanAudit;
var
  Home, WKey, TmpDir: string;
  Sess: TSession;
  Rt: TRuntime;
  Specs: TToolSpecArray;
  PermCtx: TPermissionContext;
  ToolCtx: TToolContext;
  Prov: TB85SubDenyProvider;
  MI, PI, EI, LApprovedN, LDeniedN: Integer;
  LFinal: string;
begin
  ClearTools;
  CheckTrue(RegisterPhase3Tools, 'register phase 3');
  Specs := ListToolSpecs;

  TmpDir := TmpRoot('b86') + IntToStr(GetTickCount64);
  MkdirAll(TmpDir, PermDirDefault);
  Home := PathJoinN([GetTempDir, 'code888-b86-home-' + IntToStr(GetTickCount64 mod 1000000)]);
  WKey := EncodeWorkspaceKey('/ws/b86');
  Sess := TSession.Create('b86-sess', '/ws/b86');
  Rt := TRuntime.Create;
  try
    Prov := TB85SubDenyProvider.Create;

    Rt.SetTools(Specs);
    Rt.BindSession(Sess, False);
    Rt.SetProvider(Prov);

    PermCtx := DefaultPermissionContext;
    PermCtx.LogicalRoot := TmpDir;
    PermCtx.Trusted := False;
    Rt.Assembly.SetPermissionContext(PermCtx);

    ToolCtx.LogicalRoot := TmpDir;
    ToolCtx.GitRepo := nil;
    Rt.Assembly.SetToolContext(ToolCtx);

    B85ConfirmN := 0;
    B85DeniedErr := '';
    B85PlanApproved := True;
    Rt.Assembly.SetApprovalStore(EmptyApprovalStore);
    Rt.Assembly.SetConfirmCallback(@B85ConfirmHandler);

    Rt.Assembly.EnableSessionPersist(Home, WKey);
    Rt.RunTurnText('analyze repo');

    { run_agent 批准 + plan 批准各问一次 }
    CheckEqual(2, B85ConfirmN, 'run_agent and plan asked');
    LApprovedN := 0;
    LDeniedN := 0;
    for EI := 0 to Sess.EventCount - 1 do
    begin
      if (Sess.GetEvent(EI).Kind = EK_PLAN_APPROVED) and
         (Pos('call_b85plan', string(Sess.GetEvent(EI).Payload)) > 0) then
        Inc(LApprovedN);
      if (Sess.GetEvent(EI).Kind = EK_PLAN_DENIED) and
         (Pos('call_b85plan', string(Sess.GetEvent(EI).Payload)) > 0) then
        Inc(LDeniedN);
    end;
    CheckEqual(1, LApprovedN, 'sub plan approval audited once');
    CheckEqual(0, LDeniedN, 'approve leaves no deny audit');
    { 子批准执行未卡死主流程：收尾文本落盘 }
    LFinal := '';
    for MI := 0 to Sess.MessageCount - 1 do
      for PI := 0 to High(Sess.GetMessage(MI).Parts) do
        if Sess.GetMessage(MI).Parts[PI].Kind = pkText then
          LFinal := LFinal + Sess.GetMessage(MI).Parts[PI].Text;
    CheckTrue(Pos('main final', LFinal) > 0, 'main turn completes');
  finally
    Rt.Free;
    Sess.Free;
    ClearTools;
    try RemoveAll(Home); except end;
    try RemoveAll(TmpDir); except end;
  end;
end;

{ B87: 子代理确认梯子三终端分支（与主 turn 同形，主路径由 B69/S10 钉，
  子路径此前零覆盖：存储重放拒绝保持裸文不再问／回调失败独立错误面／
  无回调 needs-confirm。B85 探针复用：子 plan 调用 + 首错录制） }
procedure TestRuntimeSubagentConfirmLadder;

  procedure RunCase(const ATag: string; ASeedPlanDeny, AFailCallback,
    ANoCallback, ASeedAgentApprove: Boolean; const AWantErr: string;
    AWantAsks: Integer);
  var
    Home, WKey, TmpDir: string;
    Sess: TSession;
    Rt: TRuntime;
    Specs: TToolSpecArray;
    PermCtx: TPermissionContext;
    ToolCtx: TToolContext;
    Prov: TB85SubDenyProvider;
    Store: TApprovalStore;
    MI, PI: Integer;
    LFinal: string;
  begin
    ClearTools;
    CheckTrue(RegisterPhase3Tools, 'register phase 3: ' + ATag);
    Specs := ListToolSpecs;

    TmpDir := TmpRoot('b87') + ATag + '-' + IntToStr(GetTickCount64);
    MkdirAll(TmpDir, PermDirDefault);
    Home := PathJoinN([GetTempDir, 'code888-b87-home-' + ATag + '-' +
      IntToStr(GetTickCount64 mod 1000000)]);
    WKey := EncodeWorkspaceKey('/ws/b87');
    Sess := TSession.Create('b87-sess', '/ws/b87');
    Rt := TRuntime.Create;
    try
      Prov := TB85SubDenyProvider.Create;

      Rt.SetTools(Specs);
      Rt.BindSession(Sess, False);
      Rt.SetProvider(Prov);

      PermCtx := DefaultPermissionContext;
      PermCtx.LogicalRoot := TmpDir;
      PermCtx.Trusted := False;
      Rt.Assembly.SetPermissionContext(PermCtx);

      ToolCtx.LogicalRoot := TmpDir;
      ToolCtx.GitRepo := nil;
      Rt.Assembly.SetToolContext(ToolCtx);

      Store := EmptyApprovalStore;
      if ASeedPlanDeny then
        ApprovalStorePut(Store,
          MakeApprovalKey(TOOL_PLAN, '{"content":"step one"}'), False);
      if ASeedAgentApprove then
        ApprovalStorePut(Store,
          MakeApprovalKey(TOOL_RUN_AGENT, '{"prompt":"sub task"}'), True);
      Rt.Assembly.SetApprovalStore(Store);

      B85ConfirmN := 0;
      B85DeniedErr := '';
      B85PlanApproved := False;
      B87FailCallback := AFailCallback;
      if not ANoCallback then
        Rt.Assembly.SetConfirmCallback(@B85ConfirmHandler);

      Rt.Assembly.EnableSessionPersist(Home, WKey);
      Rt.RunTurnText('analyze repo');

      CheckEqual(AWantErr, B85DeniedErr, ATag + ': sub error text');
      CheckEqual(AWantAsks, B85ConfirmN, ATag + ': asks');
      LFinal := '';
      for MI := 0 to Sess.MessageCount - 1 do
        for PI := 0 to High(Sess.GetMessage(MI).Parts) do
          if Sess.GetMessage(MI).Parts[PI].Kind = pkText then
            LFinal := LFinal + Sess.GetMessage(MI).Parts[PI].Text;
      CheckTrue(Pos('main final', LFinal) > 0, ATag + ': main turn completes');
    finally
      Rt.Free;
      Sess.Free;
      ClearTools;
      try RemoveAll(Home); except end;
      try RemoveAll(TmpDir); except end;
    end;
  end;

begin
  { 存储重放拒绝保持裸文且不再问 plan（仅 run_agent 问一次） }
  RunCase('store-deny', True, False, False, False,
    '[Authorizing] user denied: plan', 1);
  { 回调失败独立错误面 }
  RunCase('callback-fail', False, True, False, False,
    '[Authorizing] ' + ConfirmCallbackFailedText, 2);
  { 无回调（run_agent 走存储批准）→ needs-confirm }
  RunCase('no-callback', False, False, True, True,
    '[Authorizing] ' + NeedsConfirmText('plan'), 0);
end;

function RuntimeFactsToolRound(const ACalls: TToolCallArray): TStreamDeltaArray;
var
  I: Integer;
begin
  SetLength(Result, Length(ACalls) * 2 + 1);
  for I := 0 to High(ACalls) do
  begin
    Result[I * 2] := EmptyStreamDelta;
    Result[I * 2].Kind := sdkToolUseStart;
    Result[I * 2].ToolId := ACalls[I].Id;
    Result[I * 2].ToolName := ACalls[I].Name;
    Result[I * 2].ToolIndex := I;
    Result[I * 2 + 1] := EmptyStreamDelta;
    Result[I * 2 + 1].Kind := sdkToolUseEnd;
    Result[I * 2 + 1].ToolId := ACalls[I].Id;
    Result[I * 2 + 1].ToolInput := ACalls[I].Input;
  end;
  Result[High(Result)] := EmptyStreamDelta;
  Result[High(Result)].Kind := sdkMessageEnd;
  Result[High(Result)].FinishReason := frToolCalls;
  Result[High(Result)].Done := True;
end;

function RuntimeFactsPatchFulfilled(const ACtx: TExecCtx; const AInput: TJsonValue;
  out AResult: TToolResult): Boolean;
begin
  ToolApplyPatch(ACtx, AInput, AResult);
  Result := True;
end;

function RuntimeFactsPatchEmptyError(const ACtx: TExecCtx; const AInput: TJsonValue;
  out AResult: TToolResult): Boolean;
begin
  Result := ToolApplyPatch(ACtx, AInput, AResult);
  if not Result then AResult.Error := '';
end;

function RuntimeFactsWriteLongBody(const ACtx: TExecCtx; const AInput: TJsonValue;
  out AResult: TToolResult): Boolean;
begin
  Result := ToolWriteFile(ACtx, AInput, AResult);
  if Result then
    AResult.Text := StringOfChar('x', MAX_TOOL_OUTPUT_BYTES + 100);
end;

procedure RunRuntimeFactsCase(AMode: Integer);
const
  FirstPatch = '--- a/note.txt'#10'+++ b/note.txt'#10'@@ -1,1 +1,1 @@'#10'-one'#10'+two'#10;
  MissingPatch = '--- a/missing.txt'#10'+++ b/missing.txt'#10'@@ -1,1 +1,1 @@'#10'-old'#10'+new'#10;
var
  Home, Root, WKey, Patch, Err: string;
  Reg: TToolRegistry;
  Spec: TToolSpec;
  Rt: TRuntime;
  Sess, Loaded: TSession;
  Ctx: TToolContext;
  Perm: TPermissionContext;
  Prov: TMultiTurnProvider;
  Calls: TToolCallArray;
  D1, D2: TStreamDeltaArray;
  B: IJsonBuilder;
  Res, EventRes, RestoredRes: TToolResultArray;
  Facts: TFileChanges;
  M: TMessage;
  E: TEvent;
  I, J, FoundEvents: Integer;
  Applied, WantOk: Boolean;
begin
  Root := TempDir('', 'code888-runtime-facts-');
  Home := TempDir('', 'code888-runtime-facts-home-');
  WKey := EncodeWorkspaceKey(Root);
  Reg := RequireDefaultRegistry(Err);
  CheckTrue(Reg <> nil, 'default registry available: ' + Err);
  Reg.Clear;
  CheckTrue(RegisterPhase3ToolsTo(Reg), 'production tools registered');
  Rt := nil;
  Sess := nil;
  Loaded := nil;
  try
    if (AMode = 1) or (AMode = 2) then
    begin
      CheckTrue(RequireToolSpec(Reg, TOOL_APPLYPATCH, Spec, Err), 'real patch spec');
      if AMode = 1 then
        CheckTrue(Reg.RegisterExecInvoke(Spec.Name, Spec.Description, Spec.Input,
          Spec.Class_, Spec.SideEffect, @RuntimeFactsPatchFulfilled, Spec.Capabilities), 'fulfilled adapter')
      else
        CheckTrue(Reg.RegisterExecInvoke(Spec.Name, Spec.Description, Spec.Input,
          Spec.Class_, Spec.SideEffect, @RuntimeFactsPatchEmptyError, Spec.Capabilities), 'empty error adapter');
    end;
    if AMode = 7 then
    begin
      CheckTrue(RequireToolSpec(Reg, TOOL_WRITEFILE, Spec, Err), 'real write spec');
      CheckTrue(Reg.RegisterExecInvoke(Spec.Name, Spec.Description, Spec.Input,
        Spec.Class_, Spec.SideEffect, @RuntimeFactsWriteLongBody, Spec.Capabilities), 'long model body adapter');
    end;
    WriteFileText(PathJoin2(Root, 'note.txt'), 'one'#10);
    if (AMode = 6) or (AMode = 7) then
    begin
      SetLength(Calls, 1);
      Calls[0] := MakeToolCall('facts-call', TOOL_WRITEFILE,
        '{"path":"note.txt","content":"two\n"}', tsPending);
      if AMode = 6 then
      begin
        SetLength(Calls, 2);
        Calls[1] := MakeToolCall('facts-next', TOOL_WRITEFILE,
          '{"path":"note.txt","content":"three\n"}', tsPending);
      end;
    end
    else
    begin
      Patch := FirstPatch;
      if AMode <= 2 then Patch := Patch + MissingPatch;
      B := JsonBuilder(256);
      B.BeginObject;
      B.Key('patch'); B.Str(Patch);
      B.Key('dry_run'); B.Bool(AMode = 3);
      B.EndObject;
      SetLength(Calls, 1);
      Calls[0] := MakeToolCall('facts-call', TOOL_APPLYPATCH,
        TOwnedJson(B.ToString), tsPending);
    end;
    D1 := RuntimeFactsToolRound(Calls);
    SetLength(D2, 2);
    D2[0] := EmptyStreamDelta;
    D2[0].Kind := sdkTextDelta;
    D2[0].Text := 'finished';
    D2[1] := EmptyStreamDelta;
    D2[1].Kind := sdkMessageEnd;
    D2[1].FinishReason := frStop;
    D2[1].Done := True;
    Sess := TSession.Create('runtime-facts', Root);
    Rt := TRuntime.Create;
    Prov := TMultiTurnProvider.Create(D1, D2);
    Rt.SetTools(Reg.ListSpecs);
    Rt.BindSession(Sess, False);
    Rt.SetProvider(Prov);
    Perm := DefaultPermissionContext;
    Perm.LogicalRoot := Root;
    Perm.Trusted := AMode <> 4;
    Rt.Assembly.SetPermissionContext(Perm);
    Ctx := Default(TToolContext);
    Ctx.LogicalRoot := Root;
    Rt.Assembly.SetToolContext(Ctx);
    Rt.Assembly.EnableSessionPersist(Home, WKey);
    Rt.RunTurnText('apply actual file change');
    CheckEqual(2, Prov.CallCount, 'provider completed real tool round');
    Res := CollectToolResults(Sess.GetMessage(2));
    CheckEqual(Length(Calls), Length(Res), 'one result per actual call');
    Applied := (AMode <> 3) and (AMode <> 4);
    WantOk := (AMode >= 3) and (AMode <> 4);
    for I := 0 to High(Res) do
    begin
      CheckEqual(Calls[I].Id, Res[I].Id, 'normalized call id');
      CheckEqual(WantOk, Res[I].Ok, 'execution status preserved');
      if Applied then
      begin
        CheckTrue(Res[I].FileChanges <> '', 'runtime retains applied snapshot');
        CheckTrue(TryFileChangesFromJSON(string(Res[I].FileChanges), Facts, Err), 'valid snapshot: ' + Err);
        CheckEqual(1, Length(Facts.Files), 'only successfully applied operation');
        CheckEqual('note.txt', Facts.Files[0].Path, 'actual path');
        CheckEqual(Ord(fcaUpdate), Ord(Facts.Files[0].Action), 'actual action');
        CheckTrue(Facts.Files[0].OldKnown and Facts.Files[0].NewKnown, 'complete owned images');
        if I = 0 then
        begin
          CheckEqual('one'#10, Facts.Files[0].OldText, 'first call before');
          CheckEqual('two'#10, Facts.Files[0].NewText, 'first call after');
        end
        else
        begin
          CheckEqual('two'#10, Facts.Files[0].OldText, 'second call before');
          CheckEqual('three'#10, Facts.Files[0].NewText, 'second call after');
        end;
      end
      else
        CheckEqual('', string(Res[I].FileChanges), 'dry or denied has no snapshot');
      if not WantOk then
      begin
        CheckEqual(Ord(trbError), Ord(Res[I].BodyKind), 'error body normalized');
        CheckEqual('', string(Res[I].Output), 'error output empty');
        if AMode = 4 then
          CheckEqual(1, Pos('[Authorizing] ', Res[I].Error), 'denied stage')
        else
        begin
          CheckEqual(1, Pos('[Executing] ', Res[I].Error), 'executing stage');
          if AMode = 2 then
            CheckTrue(Pos(SubagentToolReturnedFalseText, Res[I].Error) > 0, 'empty error fallback unchanged')
          else
            CheckTrue(Pos('missing.txt', Res[I].Error) > 0, 'actual later error preserved');
        end;
      end;
    end;
    if not Applied then
      CheckEqual('one'#10, ReadFileText(PathJoin2(Root, 'note.txt')), 'not executed or dry disk unchanged')
    else if AMode = 6 then
      CheckEqual('three'#10, ReadFileText(PathJoin2(Root, 'note.txt')), 'second actual write on disk')
    else
      CheckEqual('two'#10, ReadFileText(PathJoin2(Root, 'note.txt')), 'first actual patch applied');
    if AMode = 7 then
    begin
      CheckTrue(Pos('...[truncated: 100 more bytes]', Res[0].Text) > 0, 'real runtime output truncated');
      CheckTrue(Length(Res[0].Text) < MAX_TOOL_OUTPUT_BYTES + 100, 'model body bounded');
    end;
    CheckFalse(Exists(PathJoin2(Root, 'missing.txt')), 'failed target never created');
    FoundEvents := 0;
    for I := 0 to Sess.EventCount - 1 do
    begin
      E := Sess.GetEvent(I);
      if E.Kind <> EK_MESSAGE_APPENDED then Continue;
      CheckTrue(TryMessageFromJSON(string(E.Payload), M, Err), 'message event decodes');
      EventRes := CollectToolResults(M);
      if Length(EventRes) = 0 then Continue;
      Inc(FoundEvents);
      CheckEqual(Length(Res), Length(EventRes), 'event result count');
      for J := 0 to High(Res) do
        CheckEqual(string(Res[J].FileChanges), string(EventRes[J].FileChanges), 'event snapshot exact');
    end;
    CheckEqual(1, FoundEvents, 'result recorded once');
    Rt.Free; Rt := nil;
    Sess.Free; Sess := nil;
    WriteFileText(PathJoin2(Root, 'note.txt'), 'external-change-after-turn');
    Loaded := LoadSession(Home, WKey, 'runtime-facts');
    RestoredRes := CollectToolResults(Loaded.GetMessage(2));
    CheckEqual(Length(Res), Length(RestoredRes), 'restored result count');
    for I := 0 to High(Res) do
    begin
      CheckEqual(Res[I].Id, RestoredRes[I].Id, 'restored call id');
      CheckEqual(Res[I].Error, RestoredRes[I].Error, 'restored error');
      CheckEqual(string(Res[I].FileChanges), string(RestoredRes[I].FileChanges), 'restored execution snapshot exact');
    end;
  finally
    Rt.Free;
    Sess.Free;
    Loaded.Free;
    Reg.Clear;
    RemoveAll(Home);
    RemoveAll(Root);
  end;
end;

procedure TestRuntimeFactsPartial;
begin RunRuntimeFactsCase(0); end;
procedure TestRuntimeFactsFulfilledError;
begin RunRuntimeFactsCase(1); end;
procedure TestRuntimeFactsEmptyError;
begin RunRuntimeFactsCase(2); end;
procedure TestRuntimeFactsDryRun;
begin RunRuntimeFactsCase(3); end;
procedure TestRuntimeFactsDenied;
begin RunRuntimeFactsCase(4); end;
procedure TestRuntimeFactsSuccess;
begin RunRuntimeFactsCase(5); end;
procedure TestRuntimeFactsConsecutive;
begin RunRuntimeFactsCase(6); end;
procedure TestRuntimeFactsTruncated;
begin RunRuntimeFactsCase(7); end;

procedure TestRuntimeToolPermissionDenied;
var
  Home, WKey, TmpDir: string;
  Sess: TSession;
  Rt: TRuntime;
  Specs: TToolSpecArray;
  PermCtx: TPermissionContext;
  ToolCtx: TToolContext;
  Prov: TMultiTurnProvider;
  D1, D2: array of TStreamDelta;
  D: TStreamDelta;
  Msg: TMessage;
  ToolResults: TToolResultArray;
begin
  ClearTools;
  CheckTrue(RegisterPhase3Tools, 'register phase 3');
  Specs := ListToolSpecs;

  TmpDir := TmpRoot('s3_deny') + IntToStr(GetTickCount64);
  MkdirAll(TmpDir, PermDirDefault);

  Home := PathJoinN([GetTempDir, 'code888-s3-deny-' + IntToStr(GetTickCount64 mod 1000000)]);
  WKey := EncodeWorkspaceKey('/ws/s3d');
  Sess := TSession.Create('s3-deny', '/ws/s3d');
  Rt := TRuntime.Create;
  try
    { 第一次返 WriteFile tool_use（需要 trusted），第二次返 text }
    SetLength(D1, 3);
    D := EmptyStreamDelta;
    D.Kind := sdkToolUseStart;
    D.ToolId := 'call_1';
    D.ToolName := TOOL_WRITEFILE;
    D.ToolIndex := 0;
    D1[0] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkToolUseEnd;
    D.ToolId := 'call_1';
    D.ToolInput := TOwnedJson('{"path":"evil.txt","content":"x"}');
    D1[1] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkMessageEnd;
    D.FinishReason := frToolCalls;
    D.Done := True;
    D1[2] := D;

    SetLength(D2, 2);
    D := EmptyStreamDelta;
    D.Kind := sdkTextDelta;
    D.Text := 'denied';
    D2[0] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkMessageEnd;
    D.FinishReason := frStop;
    D.Done := True;
    D2[1] := D;

    Prov := TMultiTurnProvider.Create(D1, D2);

    Rt.SetTools(Specs);
    Rt.BindSession(Sess, False);
    Rt.SetProvider(Prov);

    { 权限：NOT trusted → Write 被 deny }
    PermCtx := DefaultPermissionContext;
    PermCtx.LogicalRoot := TmpDir;
    PermCtx.Trusted := False;
    Rt.Assembly.SetPermissionContext(PermCtx);

    ToolCtx.LogicalRoot := TmpDir;
    ToolCtx.GitRepo := nil;
    Rt.Assembly.SetToolContext(ToolCtx);

    Rt.Assembly.EnableSessionPersist(Home, WKey);
    Rt.RunTurnText('write evil.txt');

    { tool_result 应为 error（权限拒绝） }
    Msg := Sess.GetMessage(2);
    CheckEqual(Ord(mrTool), Ord(Msg.Role), 'msg 3 is tool role');
    ToolResults := CollectToolResults(Msg);
    CheckEqual(1, Length(ToolResults), '1 tool result');
    CheckFalse(ToolResults[0].Ok, 'tool result denied');
    CheckTrue(Pos('not trusted', ToolResults[0].Error) > 0, 'deny reason');
    CheckEqual('', string(ToolResults[0].FileChanges), 'denied invocation has no applied facts');
    CheckFalse(Exists(PathJoin2(TmpDir, 'evil.txt')), 'denied invocation writes nothing');
  finally
    Rt.Free;
    Sess.Free;
    ClearTools;
    try RemoveAll(Home); except end;
    try RemoveAll(TmpDir); except end;
  end;
end;

{ S10: 审批确认测试 }
var
  S10ConfirmCount: Integer;
  S10LastToolName: string;
  S10LastReason: string;
  S10ConfirmResult: Boolean;
  { F-F always 脚本面（首轮批准+always，次轮若复调则拒绝——前缀命中免问时
    次轮回调零复调，复调即红）。 }
  S10AlwaysArmed: Boolean;
  { R-B35：once 脚本面（首问批准，第二问拒绝；调用次数即是否复问）。 }
  S10OnceCount: Integer;

function S10ConfirmHandler(const AToolName, AReason: string;
  out AApproved: Boolean; out AFeedback: string;
  out AAlways: Boolean): Boolean;
begin
  Inc(S10ConfirmCount);
  S10LastToolName := AToolName;
  S10LastReason := AReason;
  AApproved := S10ConfirmResult;
  AFeedback := '';
  AAlways := False;
  Result := True;
end;

{ R-B35：首问“允许一次”，同调用第二次必须复问；第二问拒绝。 }
function S10OnceHandler(const AToolName, AReason: string;
  out AApproved: Boolean; out AFeedback: string;
  out AAlways: Boolean): Boolean;
begin
  Inc(S10ConfirmCount);
  Inc(S10OnceCount);
  S10LastToolName := AToolName;
  S10LastReason := AReason;
  AFeedback := '';
  AAlways := False;
  AApproved := S10OnceCount = 1;
  Result := True;
end;

function S10ConfirmFailHandler(const AToolName, AReason: string;
  out AApproved: Boolean; out AFeedback: string;
  out AAlways: Boolean): Boolean;
begin
  AFeedback := '';
  AAlways := False;
  Result := False;
end;

{ F-F turn 级 always 回调（首轮批准+always 沉淀；次轮复调即拒绝——
  前缀命中免问时次轮零复调）。 }
function S10AlwaysHandler(const AToolName, AReason: string;
  out AApproved: Boolean; out AFeedback: string;
  out AAlways: Boolean): Boolean;
begin
  Inc(S10ConfirmCount);
  S10LastToolName := AToolName;
  S10LastReason := AReason;
  AFeedback := '';
  if S10AlwaysArmed then
  begin
    { 首轮：批准 + always（沉淀臂经 ConfirmAlways 直写前缀键）。 }
    S10AlwaysArmed := False;
    AApproved := True;
    AAlways := True;
  end
  else
  begin
    { 次轮复调：拒绝（前缀命中免问时不可达；可达即红）。 }
    AApproved := False;
    AAlways := False;
  end;
  Result := True;
end;

procedure TestRuntimeToolConfirmApproved;
var
  Home, WKey, TmpDir: string;
  Sess: TSession;
  Rt: TRuntime;
  Specs: TToolSpecArray;
  PermCtx: TPermissionContext;
  ToolCtx: TToolContext;
  Prov: TMultiTurnProvider;
  D1, D2: array of TStreamDelta;
  D: TStreamDelta;
  Msg: TMessage;
  ToolResults: TToolResultArray;
  Store: TApprovalStore;
  Dummy: Boolean;
begin
  ClearTools;
  CheckTrue(RegisterPhase3Tools, 'register phase 3');
  Specs := ListToolSpecs;

  TmpDir := TmpRoot('s10_apr') + IntToStr(GetTickCount64);
  MkdirAll(TmpDir, PermDirDefault);
  Home := PathJoinN([GetTempDir, 'code888-s10-apr-' + IntToStr(GetTickCount64 mod 1000000)]);
  WKey := EncodeWorkspaceKey('/ws/s10');
  Sess := TSession.Create('s10-apr', '/ws/s10');
  Rt := TRuntime.Create;
  try
    SetLength(D1, 3);
    D := EmptyStreamDelta;
    D.Kind := sdkToolUseStart;
    D.ToolId := 'call_1';
    D.ToolName := TOOL_READFILE;
    D.ToolIndex := 0;
    D1[0] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkToolUseEnd;
    D.ToolId := 'call_1';
    D.ToolInput := TOwnedJson('{"path":"test.txt"}');
    D1[1] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkMessageEnd;
    D.FinishReason := frToolCalls;
    D.Done := True;
    D1[2] := D;

    SetLength(D2, 2);
    D := EmptyStreamDelta;
    D.Kind := sdkTextDelta;
    D.Text := 'done';
    D2[0] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkMessageEnd;
    D.FinishReason := frStop;
    D.Done := True;
    D2[1] := D;

    Prov := TMultiTurnProvider.Create(D1, D2);

    Rt.SetTools(Specs);
    Rt.BindSession(Sess, False);
    Rt.SetProvider(Prov);

    PermCtx := DefaultPermissionContext;
    PermCtx.LogicalRoot := TmpDir;
    PermCtx.Trusted := False;
    Rt.Assembly.SetPermissionContext(PermCtx);

    ToolCtx.LogicalRoot := TmpDir;
    ToolCtx.GitRepo := nil;
    Rt.Assembly.SetToolContext(ToolCtx);

    WriteFileText(PathJoinN([TmpDir, 'test.txt']), 'hello', PermDefault);

    Store := EmptyApprovalStore;
    Rt.Assembly.SetApprovalStore(Store);
    S10ConfirmCount := 0;
    S10ConfirmResult := True;
    Rt.Assembly.SetConfirmCallback(@S10ConfirmHandler);

    Rt.Assembly.EnableSessionPersist(Home, WKey);
    Rt.RunTurnText('read test.txt');

    CheckEqual(1, S10ConfirmCount, 'confirm called once');
    CheckEqual(TOOL_READFILE, S10LastToolName, 'tool name');
    CheckEqual(code888.runtime.subagent.SubagentConfirmReason(True), S10LastReason,
      'permission confirmation reason');

    Msg := Sess.GetMessage(2);
    CheckEqual(Ord(mrTool), Ord(Msg.Role), 'msg 3 is tool role');
    ToolResults := CollectToolResults(Msg);
    CheckEqual(1, Length(ToolResults), '1 tool result');
    CheckTrue(ToolResults[0].Ok, 'tool result ok');

    { R-B35：交互批准不写精确键——“允许一次”只作用于本次调用。 }
    Dummy := False;
    CheckFalse(ApprovalStoreHas(Rt.Assembly.GetApprovalStore,
      MakeApprovalKey(TOOL_READFILE, '{"path":"test.txt"}'), Dummy),
      'interactive approval not cached');
  finally
    Rt.Free;
    Sess.Free;
    ClearTools;
    try RemoveAll(Home); except end;
    try RemoveAll(TmpDir); except end;
  end;
end;

procedure TestRuntimeToolConfirmDenied;
var
  Home, WKey, TmpDir: string;
  Sess: TSession;
  Rt: TRuntime;
  Specs: TToolSpecArray;
  PermCtx: TPermissionContext;
  ToolCtx: TToolContext;
  Prov: TMultiTurnProvider;
  D1, D2: array of TStreamDelta;
  D: TStreamDelta;
  Msg: TMessage;
  ToolResults: TToolResultArray;
  Store: TApprovalStore;
begin
  ClearTools;
  CheckTrue(RegisterPhase3Tools, 'register phase 3');
  Specs := ListToolSpecs;

  TmpDir := TmpRoot('s10_den') + IntToStr(GetTickCount64);
  MkdirAll(TmpDir, PermDirDefault);
  Home := PathJoinN([GetTempDir, 'code888-s10-den-' + IntToStr(GetTickCount64 mod 1000000)]);
  WKey := EncodeWorkspaceKey('/ws/s10d');
  Sess := TSession.Create('s10-den', '/ws/s10d');
  Rt := TRuntime.Create;
  try
    SetLength(D1, 3);
    D := EmptyStreamDelta;
    D.Kind := sdkToolUseStart;
    D.ToolId := 'call_1';
    D.ToolName := TOOL_READFILE;
    D.ToolIndex := 0;
    D1[0] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkToolUseEnd;
    D.ToolId := 'call_1';
    D.ToolInput := TOwnedJson('{"path":"secret.txt"}');
    D1[1] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkMessageEnd;
    D.FinishReason := frToolCalls;
    D.Done := True;
    D1[2] := D;

    SetLength(D2, 2);
    D := EmptyStreamDelta;
    D.Kind := sdkTextDelta;
    D.Text := 'denied';
    D2[0] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkMessageEnd;
    D.FinishReason := frStop;
    D.Done := True;
    D2[1] := D;

    Prov := TMultiTurnProvider.Create(D1, D2);

    Rt.SetTools(Specs);
    Rt.BindSession(Sess, False);
    Rt.SetProvider(Prov);

    PermCtx := DefaultPermissionContext;
    PermCtx.LogicalRoot := TmpDir;
    PermCtx.Trusted := False;
    Rt.Assembly.SetPermissionContext(PermCtx);

    ToolCtx.LogicalRoot := TmpDir;
    ToolCtx.GitRepo := nil;
    Rt.Assembly.SetToolContext(ToolCtx);

    WriteFileText(PathJoinN([TmpDir, 'secret.txt']), 'secret', PermDefault);

    Store := EmptyApprovalStore;
    Rt.Assembly.SetApprovalStore(Store);
    S10ConfirmCount := 0;
    S10ConfirmResult := False;
    Rt.Assembly.SetConfirmCallback(@S10ConfirmHandler);

    Rt.Assembly.EnableSessionPersist(Home, WKey);
    Rt.RunTurnText('read secret.txt');

    CheckEqual(1, S10ConfirmCount, 'confirm called once');
    CheckEqual(TOOL_READFILE, S10LastToolName, 'tool name');

    Msg := Sess.GetMessage(2);
    CheckEqual(Ord(mrTool), Ord(Msg.Role), 'msg 3 is tool role');
    ToolResults := CollectToolResults(Msg);
    CheckEqual(1, Length(ToolResults), '1 tool result');
    CheckFalse(ToolResults[0].Ok, 'tool result denied');
    CheckTrue(Pos('denied', ToolResults[0].Error) > 0, 'deny reason');
  finally
    Rt.Free;
    Sess.Free;
    ClearTools;
    try RemoveAll(Home); except end;
    try RemoveAll(TmpDir); except end;
  end;
end;

procedure TestRuntimeToolConfirmCached;
var
  Home, WKey, TmpDir: string;
  Sess: TSession;
  Rt: TRuntime;
  Specs: TToolSpecArray;
  PermCtx: TPermissionContext;
  ToolCtx: TToolContext;
  Prov: TMultiTurnProvider;
  D1, D2: array of TStreamDelta;
  D: TStreamDelta;
  Msg: TMessage;
  ToolResults: TToolResultArray;
  Store: TApprovalStore;
begin
  ClearTools;
  CheckTrue(RegisterPhase3Tools, 'register phase 3');
  Specs := ListToolSpecs;

  TmpDir := TmpRoot('s10_cache') + IntToStr(GetTickCount64);
  MkdirAll(TmpDir, PermDirDefault);
  Home := PathJoinN([GetTempDir, 'code888-s10-cache-' + IntToStr(GetTickCount64 mod 1000000)]);
  WKey := EncodeWorkspaceKey('/ws/s10c');
  Sess := TSession.Create('s10-cache', '/ws/s10c');
  Rt := TRuntime.Create;
  try
    SetLength(D1, 3);
    D := EmptyStreamDelta;
    D.Kind := sdkToolUseStart;
    D.ToolId := 'call_1';
    D.ToolName := TOOL_READFILE;
    D.ToolIndex := 0;
    D1[0] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkToolUseEnd;
    D.ToolId := 'call_1';
    D.ToolInput := TOwnedJson('{"path":"cached.txt"}');
    D1[1] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkMessageEnd;
    D.FinishReason := frToolCalls;
    D.Done := True;
    D1[2] := D;

    SetLength(D2, 2);
    D := EmptyStreamDelta;
    D.Kind := sdkTextDelta;
    D.Text := 'cached ok';
    D2[0] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkMessageEnd;
    D.FinishReason := frStop;
    D.Done := True;
    D2[1] := D;

    Prov := TMultiTurnProvider.Create(D1, D2);

    Rt.SetTools(Specs);
    Rt.BindSession(Sess, False);
    Rt.SetProvider(Prov);

    PermCtx := DefaultPermissionContext;
    PermCtx.LogicalRoot := TmpDir;
    PermCtx.Trusted := False;
    Rt.Assembly.SetPermissionContext(PermCtx);

    ToolCtx.LogicalRoot := TmpDir;
    ToolCtx.GitRepo := nil;
    Rt.Assembly.SetToolContext(ToolCtx);

    WriteFileText(PathJoinN([TmpDir, 'cached.txt']), 'cached', PermDefault);

    Store := EmptyApprovalStore;
    ApprovalStorePut(Store, MakeApprovalKey(TOOL_READFILE, '{"path":"cached.txt"}'), True);
    Rt.Assembly.SetApprovalStore(Store);
    S10ConfirmCount := 0;
    Rt.Assembly.SetConfirmCallback(@S10ConfirmHandler);

    Rt.Assembly.EnableSessionPersist(Home, WKey);
    Rt.RunTurnText('read cached.txt');

    CheckEqual(0, S10ConfirmCount, 'confirm not called (cached)');

    Msg := Sess.GetMessage(2);
    CheckEqual(Ord(mrTool), Ord(Msg.Role), 'msg 3 is tool role');
    ToolResults := CollectToolResults(Msg);
    CheckEqual(1, Length(ToolResults), '1 tool result');
    CheckTrue(ToolResults[0].Ok, 'tool result ok');
  finally
    Rt.Free;
    Sess.Free;
    ClearTools;
    try RemoveAll(Home); except end;
    try RemoveAll(TmpDir); except end;
  end;
end;

{ F-F turn 级 always 沉淀闭环（runtime 真路径：双工具轮 + 文本收尾。
  首轮 Exec 经确认回调批准+always（沉淀臂写精确键 + 前缀键）；
  次轮异参同前缀——前缀命中免问直行，确认回调零复调（复调即拒绝红），
  双轮工具结果恒 ok（执行走真 ToolExec `echo`，小输出内联无产物）。
  Decision 经真实 Decide（workspace 档 + confirm 规则，MakePermRule 单源），
  不手写 NeedConfirm。 }
procedure TestRuntimeToolConfirmAlwaysSettles;
var
  Home, WKey, TmpDir: string;
  Sess: TSession;
  Rt: TRuntime;
  Specs: TToolSpecArray;
  PermCtx: TPermissionContext;
  ToolCtx: TToolContext;
  Prov: TMultiTurn3Provider;
  D1, D2, D3: array of TStreamDelta;
  D: TStreamDelta;
  Msg: TMessage;
  ToolResults: TToolResultArray;
  Store: TApprovalStore;
  PrefixKey: string;
begin
  ClearTools;
  CheckTrue(RegisterPhase3Tools, 'register phase 3');
  Specs := ListToolSpecs;

  TmpDir := TmpRoot('s10_alw') + IntToStr(GetTickCount64);
  MkdirAll(TmpDir, PermDirDefault);
  Home := PathJoinN([GetTempDir, 'code888-s10-alw-' + IntToStr(GetTickCount64 mod 1000000)]);
  WKey := EncodeWorkspaceKey('/ws/s10a');
  Sess := TSession.Create('s10-alw', '/ws/s10a');
  Rt := TRuntime.Create;
  try
    { 首轮：Exec `echo first`（工具轮 D1）。 }
    SetLength(D1, 3);
    D := EmptyStreamDelta;
    D.Kind := sdkToolUseStart;
    D.ToolId := 'call_1';
    D.ToolName := TOOL_EXEC;
    D.ToolIndex := 0;
    D1[0] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkToolUseEnd;
    D.ToolId := 'call_1';
    D.ToolInput := TOwnedJson('{"command":"echo first"}');
    D1[1] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkMessageEnd;
    D.FinishReason := frToolCalls;
    D.Done := True;
    D1[2] := D;

    { 次轮：Exec `echo second`（异参同前缀 `exec:echo`，工具轮 D2）。 }
    SetLength(D2, 3);
    D := EmptyStreamDelta;
    D.Kind := sdkToolUseStart;
    D.ToolId := 'call_2';
    D.ToolName := TOOL_EXEC;
    D.ToolIndex := 0;
    D2[0] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkToolUseEnd;
    D.ToolId := 'call_2';
    D.ToolInput := TOwnedJson('{"command":"echo second"}');
    D2[1] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkMessageEnd;
    D.FinishReason := frToolCalls;
    D.Done := True;
    D2[2] := D;

    { 收尾：纯文本（D3）。 }
    SetLength(D3, 2);
    D := EmptyStreamDelta;
    D.Kind := sdkTextDelta;
    D.Text := 'always ok';
    D3[0] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkMessageEnd;
    D.FinishReason := frStop;
    D.Done := True;
    D3[1] := D;

    Prov := TMultiTurn3Provider.Create(D1, D2, D3);

    Rt.SetTools(Specs);
    Rt.BindSession(Sess, False);
    Rt.SetProvider(Prov);

    PermCtx := DefaultPermissionContext;
    PermCtx.LogicalRoot := TmpDir;
    PermCtx.Profile := ppWorkspace;
    SetLength(PermCtx.ExecAllowlist, 1);
    PermCtx.ExecAllowlist[0] := 'echo';
    SetLength(PermCtx.Rules, 1);
    PermCtx.Rules[0] := MakePermRule('', 'echo *', prdConfirm);
    Rt.Assembly.SetPermissionContext(PermCtx);

    ToolCtx := Default(TToolContext);
    ToolCtx.LogicalRoot := TmpDir;
    ToolCtx.GitRepo := nil;
    Rt.Assembly.SetToolContext(ToolCtx);

    Store := EmptyApprovalStore;
    Rt.Assembly.SetApprovalStore(Store);
    S10ConfirmCount := 0;
    S10AlwaysArmed := True;
    Rt.Assembly.SetConfirmCallback(@S10AlwaysHandler);

    PrefixKey := ExecAlwaysKey('echo first');
    CheckTrue(PrefixKey <> '', 'prefix key derives');
    CheckEqual(ExecAlwaysKey('echo second'), PrefixKey, 'same shape prefix');

    Rt.Assembly.EnableSessionPersist(Home, WKey);
    Rt.RunTurnText('always two exec turns');

    { 首轮问一次（批准+always），次轮前缀命中免问——回调零复调。 }
    CheckEqual(1, S10ConfirmCount, 'confirm asked once across two turns');

    Msg := Sess.GetMessage(2);
    CheckEqual(Ord(mrTool), Ord(Msg.Role), 'msg 3 is tool role');
    ToolResults := CollectToolResults(Msg);
    CheckEqual(1, Length(ToolResults), '1 tool result turn one');
    CheckTrue(ToolResults[0].Ok, 'turn one exec ok');
    CheckTrue(Pos('first', ToolResults[0].Text) > 0, 'turn one output intact');

    Msg := Sess.GetMessage(4);
    CheckEqual(Ord(mrTool), Ord(Msg.Role), 'msg 5 is tool role');
    ToolResults := CollectToolResults(Msg);
    CheckEqual(1, Length(ToolResults), '1 tool result turn two');
    CheckTrue(ToolResults[0].Ok, 'turn two exec ok via prefix (no re-prompt)');
    CheckTrue(Pos('second', ToolResults[0].Text) > 0, 'turn two output intact');
  finally
    Rt.Free;
    Sess.Free;
    ClearTools;
    try RemoveAll(Home); except end;
    try RemoveAll(TmpDir); except end;
  end;
end;

{ R-B34：always 前缀不得覆盖危险命令——同前缀 `echo` 的次轮命令带
  `rm -rf`，必须重新进确认卡（危险级隐藏 always、默认拒绝），不得因
  旧前缀批准静默放行。 }
procedure TestRuntimeAlwaysDoesNotCoverHighRisk;
var
  Home, WKey, TmpDir: string;
  Sess: TSession;
  Rt: TRuntime;
  Specs: TToolSpecArray;
  PermCtx: TPermissionContext;
  ToolCtx: TToolContext;
  Prov: TMultiTurn3Provider;
  D1, D2, D3: array of TStreamDelta;
  D: TStreamDelta;
  Msg: TMessage;
  ToolResults: TToolResultArray;
  Store: TApprovalStore;
begin
  ClearTools;
  CheckTrue(RegisterPhase3Tools, 'register phase 3');
  Specs := ListToolSpecs;

  TmpDir := TmpRoot('s10_hrisk') + IntToStr(GetTickCount64);
  MkdirAll(TmpDir, PermDirDefault);
  Home := PathJoinN([GetTempDir, 'code888-s10-hrisk-' + IntToStr(GetTickCount64 mod 1000000)]);
  WKey := EncodeWorkspaceKey('/ws/s10h');
  Sess := TSession.Create('s10-hrisk', '/ws/s10h');
  Rt := TRuntime.Create;
  try
    { 首轮：Exec `echo first`。 }
    SetLength(D1, 3);
    D := EmptyStreamDelta;
    D.Kind := sdkToolUseStart;
    D.ToolId := 'call_1';
    D.ToolName := TOOL_EXEC;
    D.ToolIndex := 0;
    D1[0] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkToolUseEnd;
    D.ToolId := 'call_1';
    D.ToolInput := TOwnedJson('{"command":"echo first"}');
    D1[1] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkMessageEnd;
    D.FinishReason := frToolCalls;
    D.Done := True;
    D1[2] := D;

    { 次轮：同前缀 `exec:echo`，但命令含 `rm -rf`（危险）。 }
    SetLength(D2, 3);
    D := EmptyStreamDelta;
    D.Kind := sdkToolUseStart;
    D.ToolId := 'call_2';
    D.ToolName := TOOL_EXEC;
    D.ToolIndex := 0;
    D2[0] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkToolUseEnd;
    D.ToolId := 'call_2';
    D.ToolInput := TOwnedJson('{"command":"echo rm -rf /tmp/never"}');
    D2[1] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkMessageEnd;
    D.FinishReason := frToolCalls;
    D.Done := True;
    D2[2] := D;

    { 收尾：纯文本（D3）。 }
    SetLength(D3, 2);
    D := EmptyStreamDelta;
    D.Kind := sdkTextDelta;
    D.Text := 'risk handled';
    D3[0] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkMessageEnd;
    D.FinishReason := frStop;
    D.Done := True;
    D3[1] := D;

    Prov := TMultiTurn3Provider.Create(D1, D2, D3);

    Rt.SetTools(Specs);
    Rt.BindSession(Sess, False);
    Rt.SetProvider(Prov);

    PermCtx := DefaultPermissionContext;
    PermCtx.LogicalRoot := TmpDir;
    PermCtx.Profile := ppWorkspace;
    SetLength(PermCtx.ExecAllowlist, 1);
    PermCtx.ExecAllowlist[0] := 'echo';
    SetLength(PermCtx.Rules, 1);
    PermCtx.Rules[0] := MakePermRule('', 'echo *', prdConfirm);
    Rt.Assembly.SetPermissionContext(PermCtx);

    ToolCtx.LogicalRoot := TmpDir;
    ToolCtx.GitRepo := nil;
    Rt.Assembly.SetToolContext(ToolCtx);

    Store := EmptyApprovalStore;
    Rt.Assembly.SetApprovalStore(Store);
    S10ConfirmCount := 0;
    S10AlwaysArmed := True;
    Rt.Assembly.SetConfirmCallback(@S10AlwaysHandler);

    CheckEqual(ExecAlwaysKey('echo rm -rf /tmp/never'), ExecAlwaysKey('echo first'),
      'same prefix by construction');

    Rt.Assembly.EnableSessionPersist(Home, WKey);
    Rt.RunTurnText('always must not cover high risk');

    { 首轮批准+always；次轮危险命令必须复调确认，回调第二问拒绝。 }
    CheckEqual(2, S10ConfirmCount, 'danger re-confirmed despite always prefix');

    Msg := Sess.GetMessage(2);
    CheckEqual(Ord(mrTool), Ord(Msg.Role), 'msg 3 is tool role');
    ToolResults := CollectToolResults(Msg);
    CheckEqual(1, Length(ToolResults), '1 tool result turn one');
    CheckTrue(ToolResults[0].Ok, 'turn one benign exec ok');

    Msg := Sess.GetMessage(4);
    CheckEqual(Ord(mrTool), Ord(Msg.Role), 'msg 5 is tool role');
    ToolResults := CollectToolResults(Msg);
    CheckEqual(1, Length(ToolResults), '1 tool result turn two');
    CheckFalse(ToolResults[0].Ok, 'danger not executed after deny');
    CheckTrue(Pos('user denied', ToolResults[0].Error) > 0,
      'danger deny reaches model');
  finally
    Rt.Free;
    Sess.Free;
    ClearTools;
    try RemoveAll(Home); except end;
    try RemoveAll(TmpDir); except end;
  end;
end;

{ R-B35：交互确认不写精确键——“允许一次”只作用于本次调用；同一
  tool+input 的第二次调用必须重新进确认卡，拒绝后也不自动拒绝下一次。 }
procedure TestRuntimeOnceConfirmNotCached;
var
  Home, WKey, TmpDir: string;
  Sess: TSession;
  Rt: TRuntime;
  Specs: TToolSpecArray;
  PermCtx: TPermissionContext;
  ToolCtx: TToolContext;
  Prov: TMultiTurn3Provider;
  D1, D2, D3: array of TStreamDelta;
  D: TStreamDelta;
  Msg: TMessage;
  ToolResults: TToolResultArray;
  Store: TApprovalStore;
  Dummy: Boolean;
begin
  ClearTools;
  CheckTrue(RegisterPhase3Tools, 'register phase 3');
  Specs := ListToolSpecs;

  TmpDir := TmpRoot('s10_once') + IntToStr(GetTickCount64);
  MkdirAll(TmpDir, PermDirDefault);
  Home := PathJoinN([GetTempDir, 'code888-s10-once-' + IntToStr(GetTickCount64 mod 1000000)]);
  WKey := EncodeWorkspaceKey('/ws/s10o');
  Sess := TSession.Create('s10-once', '/ws/s10o');
  Rt := TRuntime.Create;
  try
    { 首轮：Exec `echo once`；次轮同命令（同 tool+input）；收尾文本。 }
    SetLength(D1, 3);
    D := EmptyStreamDelta;
    D.Kind := sdkToolUseStart;
    D.ToolId := 'call_1';
    D.ToolName := TOOL_EXEC;
    D.ToolIndex := 0;
    D1[0] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkToolUseEnd;
    D.ToolId := 'call_1';
    D.ToolInput := TOwnedJson('{"command":"echo once"}');
    D1[1] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkMessageEnd;
    D.FinishReason := frToolCalls;
    D.Done := True;
    D1[2] := D;

    SetLength(D2, 3);
    D := EmptyStreamDelta;
    D.Kind := sdkToolUseStart;
    D.ToolId := 'call_2';
    D.ToolName := TOOL_EXEC;
    D.ToolIndex := 0;
    D2[0] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkToolUseEnd;
    D.ToolId := 'call_2';
    D.ToolInput := TOwnedJson('{"command":"echo once"}');
    D2[1] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkMessageEnd;
    D.FinishReason := frToolCalls;
    D.Done := True;
    D2[2] := D;

    SetLength(D3, 2);
    D := EmptyStreamDelta;
    D.Kind := sdkTextDelta;
    D.Text := 'once handled';
    D3[0] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkMessageEnd;
    D.FinishReason := frStop;
    D.Done := True;
    D3[1] := D;

    Prov := TMultiTurn3Provider.Create(D1, D2, D3);

    Rt.SetTools(Specs);
    Rt.BindSession(Sess, False);
    Rt.SetProvider(Prov);

    PermCtx := DefaultPermissionContext;
    PermCtx.LogicalRoot := TmpDir;
    PermCtx.Profile := ppWorkspace;
    SetLength(PermCtx.ExecAllowlist, 1);
    PermCtx.ExecAllowlist[0] := 'echo';
    SetLength(PermCtx.Rules, 1);
    PermCtx.Rules[0] := MakePermRule('', 'echo *', prdConfirm);
    Rt.Assembly.SetPermissionContext(PermCtx);

    ToolCtx.LogicalRoot := TmpDir;
    ToolCtx.GitRepo := nil;
    Rt.Assembly.SetToolContext(ToolCtx);

    Store := EmptyApprovalStore;
    Rt.Assembly.SetApprovalStore(Store);
    S10ConfirmCount := 0;
    S10OnceCount := 0;
    Rt.Assembly.SetConfirmCallback(@S10OnceHandler);

    Rt.Assembly.EnableSessionPersist(Home, WKey);
    Rt.RunTurnText('once means once');

    CheckEqual(2, S10ConfirmCount, 'second identical call re-confirms');
    CheckEqual(2, S10OnceCount, 'once handler called twice');

    Msg := Sess.GetMessage(2);
    CheckEqual(Ord(mrTool), Ord(Msg.Role), 'msg 3 is tool role');
    ToolResults := CollectToolResults(Msg);
    CheckEqual(1, Length(ToolResults), '1 tool result turn one');
    CheckTrue(ToolResults[0].Ok, 'turn one approved once executes');

    Msg := Sess.GetMessage(4);
    CheckEqual(Ord(mrTool), Ord(Msg.Role), 'msg 5 is tool role');
    ToolResults := CollectToolResults(Msg);
    CheckEqual(1, Length(ToolResults), '1 tool result turn two');
    CheckFalse(ToolResults[0].Ok, 'turn two denied after re-ask');
    CheckTrue(Pos('user denied', ToolResults[0].Error) > 0,
      'second denial reaches model');

    Dummy := False;
    CheckFalse(ApprovalStoreHas(Rt.Assembly.GetApprovalStore,
      MakeApprovalKey(TOOL_EXEC, '{"command":"echo once"}'), Dummy),
      'once approval never enters exact-key store');
  finally
    Rt.Free;
    Sess.Free;
    ClearTools;
    try RemoveAll(Home); except end;
    try RemoveAll(TmpDir); except end;
  end;
end;

{ R-B43：审批表并发安全。turn 线程持续 ApprovalPutAlways，UI 侧反复
  原子镜像；断言：不丢并发写入、镜像后表结构可读（无撕裂）、
  精确键始终保留。修前 Get→改→Set 三段跨锁会覆盖并发写入。 }
type
  TRB43Ctx = record
    Ops: code888.runtime.ops.TOpsShared;
    Stop: IEvent;
    Done: IEvent;
    Written: Integer;
    Failed: Integer;
  end;
  PRB43Ctx = ^TRB43Ctx;

procedure RB43Writer(AData: Pointer);
var
  C: PRB43Ctx;
  I: Integer;
begin
  C := PRB43Ctx(AData);
  I := 0;
  while not C^.Stop.WaitTimeout(0) and (I < 3000) do
  begin
    if C^.Ops.ApprovalPutAlways('exec:gen' + IntToStr(I), True) then
      Inc(C^.Written)
    else
      Inc(C^.Failed);
    Inc(I);
  end;
  C^.Done.SetEvent;
end;

procedure TestRB43ApprovalConcurrency;
var
  Ops: code888.runtime.ops.TOpsShared;
  Ctx: TRB43Ctx;
  Pool: IThreadPool;
  LStore: TApprovalStore;
  LKeys: TApprovalKeyArray;
  LSurvived: Boolean;
  LFound: Boolean;
  LMirrorN: Integer;
  I, J: Integer;
begin
  { 锁在 TOpsShared（审批表的唯一持有者）——直造该类，不经 assembly，
    避免把 runtime 装配依赖引入本门测。 }
  Ops := code888.runtime.ops.TOpsShared.Create(nil, nil, nil, nil, nil, '');
  Pool := nil;
  try
    { 预置精确键也必须走原子路径：Get→改→Set 在锁外会覆盖并发写入
      （这正是本刀要消除的模式，测试自己不能再用）。 }
    Ops.ApprovalPut('exact:keep', True);

    Ctx.Ops := Ops;
    Ctx.Stop := Event(False);
    Ctx.Done := Event(False);
    Ctx.Written := 0;
    Ctx.Failed := 0;
    Pool := ThreadPool(1);
    Pool.SubmitDirect(@Ctx, @RB43Writer);

    for I := 1 to 800 do
    begin
      Ops.ApprovalMirrorAlways(['exec:mirror' + IntToStr(I)]);
      { 读取走锁内快照（值拷贝）。注意 writer 是并发的：mirror 之后它可能
        立刻再写一个键，此时看到 2 个是正确行为——本断言只钉「镜像键可见
        且表未被撕裂（长度只可能 1 或 2）」，不钉「恰好 1」。 }
      LStore := Ops.GetApproval;
      LKeys := ApprovalStoreAlwaysKeys(LStore);
      CheckTrue((Length(LKeys) = 1) or (Length(LKeys) = 2),
        'mirror leaves a coherent table at ' + IntToStr(I) + ', n=' +
        IntToStr(Length(LKeys)));
      LFound := False;
      { 撕裂检测：镜像键最多只应有一个 `exec:mirror*`（旧镜像键必须已被
        整体替换）。并发 writer 只写 `exec:gen*`，不会污染这一族。若读到
        两个以上 mirror 键，说明读到了半更新的数组——无锁时的典型撕裂。 }
      LMirrorN := 0;
      for J := 0 to High(LKeys) do
      begin
        if LKeys[J] = 'exec:mirror' + IntToStr(I) then
          LFound := True;
        if System.Copy(LKeys[J], 1, 11) = 'exec:mirror' then
          Inc(LMirrorN);
      end;
      CheckTrue(LFound, 'mirror key visible at ' + IntToStr(I));
      CheckEqual(1, LMirrorN, 'exactly one mirror key at ' + IntToStr(I));
    end;

    { 等待 writer 真正跑完（Sleep 是兜底；先等它至少写进一批）。 }
    for I := 1 to 200 do
    begin
      if Ctx.Written > 0 then
        Break;
      Sleep(10);
    end;
    Ctx.Stop.SetEvent;
    { 必须等 worker 真退出再 Free Ops：仅丢 Pool 引用不保证线程结束，
      teardown 与写入竞态会 AV（本条最初就是这么红的）。 }
    CheckTrue(Ctx.Done.WaitTimeout(60 * Int64(1000000000)),
      'writer thread finished');
    Pool.ShutdownTimeout(60 * Int64(1000000000));
    Pool := nil;

    Ops.ApprovalMirrorAlways(['exec:final']);
    LStore := Ops.GetApproval;
    LKeys := ApprovalStoreAlwaysKeys(LStore);
    CheckEqual(1, Length(LKeys), 'final always set is last mirror');
    CheckEqual('exec:final', LKeys[0], 'final mirror key');
    CheckTrue(Ops.ApprovalHas('exact:keep', LSurvived),
      'exact key survived mirroring');
    CheckTrue(LSurvived, 'exact key approved');
    CheckTrue(Ctx.Written > 0, 'writer made progress, n=' +
      IntToStr(Ctx.Written));
  finally
    { 先排空池再 Free：worker 还持有 Ops 指针时 Free 会 AV。 }
    if Pool <> nil then
    begin
      Pool.ShutdownTimeout(60 * Int64(1000000000));
      Pool := nil;
    end;
    Ops.Free;
  end;
end;

{ R-B36：非 Exec 的 always 也要真正沉淀——ReadFile 同路径第二轮免问。 }
procedure TestRuntimeNonExecAlwaysSettles;
var
  Home, WKey, TmpDir: string;
  Sess: TSession;
  Rt: TRuntime;
  Specs: TToolSpecArray;
  PermCtx: TPermissionContext;
  ToolCtx: TToolContext;
  Prov: TMultiTurn3Provider;
  D1, D2, D3: array of TStreamDelta;
  D: TStreamDelta;
  Msg: TMessage;
  ToolResults: TToolResultArray;
  Store: TApprovalStore;
  AlwaysKey: string;
  Ok: Boolean;
begin
  ClearTools;
  CheckTrue(RegisterPhase3Tools, 'register phase 3');
  Specs := ListToolSpecs;

  TmpDir := TmpRoot('s10_nalw') + IntToStr(GetTickCount64);
  MkdirAll(TmpDir, PermDirDefault);
  Home := PathJoinN([GetTempDir, 'code888-s10-nalw-' +
    IntToStr(GetTickCount64 mod 1000000)]);
  WKey := EncodeWorkspaceKey('/ws/s10n');
  Sess := TSession.Create('s10-nalw', '/ws/s10n');
  Rt := TRuntime.Create;
  try
    WriteFileText(PathJoinN([TmpDir, 'test.txt']), 'hello', PermDefault);

    SetLength(D1, 3);
    D := EmptyStreamDelta;
    D.Kind := sdkToolUseStart;
    D.ToolId := 'call_1';
    D.ToolName := TOOL_READFILE;
    D.ToolIndex := 0;
    D1[0] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkToolUseEnd;
    D.ToolId := 'call_1';
    D.ToolInput := TOwnedJson('{"path":"test.txt"}');
    D1[1] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkMessageEnd;
    D.FinishReason := frToolCalls;
    D.Done := True;
    D1[2] := D;

    SetLength(D2, 3);
    D := EmptyStreamDelta;
    D.Kind := sdkToolUseStart;
    D.ToolId := 'call_2';
    D.ToolName := TOOL_READFILE;
    D.ToolIndex := 0;
    D2[0] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkToolUseEnd;
    D.ToolId := 'call_2';
    D.ToolInput := TOwnedJson('{"path":"test.txt"}');
    D2[1] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkMessageEnd;
    D.FinishReason := frToolCalls;
    D.Done := True;
    D2[2] := D;

    SetLength(D3, 2);
    D := EmptyStreamDelta;
    D.Kind := sdkTextDelta;
    D.Text := 'non-exec always ok';
    D3[0] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkMessageEnd;
    D.FinishReason := frStop;
    D.Done := True;
    D3[1] := D;

    Prov := TMultiTurn3Provider.Create(D1, D2, D3);
    Rt.SetTools(Specs);
    Rt.BindSession(Sess, False);
    Rt.SetProvider(Prov);

    PermCtx := DefaultPermissionContext;
    PermCtx.LogicalRoot := TmpDir;
    PermCtx.Trusted := False;
    Rt.Assembly.SetPermissionContext(PermCtx);

    ToolCtx.LogicalRoot := TmpDir;
    ToolCtx.GitRepo := nil;
    Rt.Assembly.SetToolContext(ToolCtx);

    Store := EmptyApprovalStore;
    Rt.Assembly.SetApprovalStore(Store);
    S10ConfirmCount := 0;
    S10AlwaysArmed := True;
    Rt.Assembly.SetConfirmCallback(@S10AlwaysHandler);

    AlwaysKey := ToolAlwaysKey(TOOL_READFILE, '{"path":"test.txt"}');
    CheckTrue(AlwaysKey <> '', 'read always key derives');

    Rt.Assembly.EnableSessionPersist(Home, WKey);
    Rt.RunTurnText('non-exec always');

    CheckEqual(1, S10ConfirmCount, 'same path confirmed once');
    CheckTrue(ApprovalStoreHas(Rt.Assembly.GetApprovalStore, AlwaysKey, Ok) and Ok,
      'read always key persisted');

    Msg := Sess.GetMessage(2);
    ToolResults := CollectToolResults(Msg);
    CheckTrue(ToolResults[0].Ok, 'turn one read ok');
    Msg := Sess.GetMessage(4);
    ToolResults := CollectToolResults(Msg);
    CheckTrue(ToolResults[0].Ok, 'turn two read ok via always');
  finally
    Rt.Free;
    Sess.Free;
    ClearTools;
    try RemoveAll(Home); except end;
    try RemoveAll(TmpDir); except end;
  end;
end;

{ R-B36：always 路径 scope 有界——同工具异路径必须重新确认。 }
procedure TestRuntimeNonExecAlwaysScopedByPath;
var
  Home, WKey, TmpDir: string;
  Sess: TSession;
  Rt: TRuntime;
  Specs: TToolSpecArray;
  PermCtx: TPermissionContext;
  ToolCtx: TToolContext;
  Prov: TMultiTurn3Provider;
  D1, D2, D3: array of TStreamDelta;
  D: TStreamDelta;
  Msg: TMessage;
  ToolResults: TToolResultArray;
  Store: TApprovalStore;
  OtherKey: string;
  Ok: Boolean;
begin
  ClearTools;
  CheckTrue(RegisterPhase3Tools, 'register phase 3');
  Specs := ListToolSpecs;

  TmpDir := TmpRoot('s10_nalw2') + IntToStr(GetTickCount64);
  MkdirAll(TmpDir, PermDirDefault);
  Home := PathJoinN([GetTempDir, 'code888-s10-nalw2-' +
    IntToStr(GetTickCount64 mod 1000000)]);
  WKey := EncodeWorkspaceKey('/ws/s10n2');
  Sess := TSession.Create('s10-nalw2', '/ws/s10n2');
  Rt := TRuntime.Create;
  try
    WriteFileText(PathJoinN([TmpDir, 'test.txt']), 'hello', PermDefault);
    WriteFileText(PathJoinN([TmpDir, 'other.txt']), 'other', PermDefault);

    SetLength(D1, 3);
    D := EmptyStreamDelta;
    D.Kind := sdkToolUseStart;
    D.ToolId := 'call_1';
    D.ToolName := TOOL_READFILE;
    D.ToolIndex := 0;
    D1[0] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkToolUseEnd;
    D.ToolId := 'call_1';
    D.ToolInput := TOwnedJson('{"path":"test.txt"}');
    D1[1] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkMessageEnd;
    D.FinishReason := frToolCalls;
    D.Done := True;
    D1[2] := D;

    SetLength(D2, 3);
    D := EmptyStreamDelta;
    D.Kind := sdkToolUseStart;
    D.ToolId := 'call_2';
    D.ToolName := TOOL_READFILE;
    D.ToolIndex := 0;
    D2[0] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkToolUseEnd;
    D.ToolId := 'call_2';
    D.ToolInput := TOwnedJson('{"path":"other.txt"}');
    D2[1] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkMessageEnd;
    D.FinishReason := frToolCalls;
    D.Done := True;
    D2[2] := D;

    SetLength(D3, 2);
    D := EmptyStreamDelta;
    D.Kind := sdkTextDelta;
    D.Text := 'scoped';
    D3[0] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkMessageEnd;
    D.FinishReason := frStop;
    D.Done := True;
    D3[1] := D;

    Prov := TMultiTurn3Provider.Create(D1, D2, D3);
    Rt.SetTools(Specs);
    Rt.BindSession(Sess, False);
    Rt.SetProvider(Prov);

    PermCtx := DefaultPermissionContext;
    PermCtx.LogicalRoot := TmpDir;
    PermCtx.Trusted := False;
    Rt.Assembly.SetPermissionContext(PermCtx);

    ToolCtx.LogicalRoot := TmpDir;
    ToolCtx.GitRepo := nil;
    Rt.Assembly.SetToolContext(ToolCtx);

    Store := EmptyApprovalStore;
    Rt.Assembly.SetApprovalStore(Store);
    S10ConfirmCount := 0;
    S10AlwaysArmed := True;
    Rt.Assembly.SetConfirmCallback(@S10AlwaysHandler);

    OtherKey := ToolAlwaysKey(TOOL_READFILE, '{"path":"other.txt"}');
    CheckTrue(OtherKey <> '', 'other path key derives');
    CheckTrue(OtherKey <> ToolAlwaysKey(TOOL_READFILE, '{"path":"test.txt"}'),
      'different path different key');

    Rt.Assembly.EnableSessionPersist(Home, WKey);
    Rt.RunTurnText('non-exec always scoped');

    CheckEqual(2, S10ConfirmCount, 'different path re-confirms');
    CheckFalse(ApprovalStoreHas(Rt.Assembly.GetApprovalStore, OtherKey, Ok) and Ok,
      'other path never auto-approved');

    Msg := Sess.GetMessage(2);
    ToolResults := CollectToolResults(Msg);
    CheckTrue(ToolResults[0].Ok, 'first path read ok');
    Msg := Sess.GetMessage(4);
    ToolResults := CollectToolResults(Msg);
    CheckFalse(ToolResults[0].Ok, 'different path denied after re-ask');
    CheckTrue(Pos('user denied', ToolResults[0].Error) > 0,
      'different path deny reaches model');
  finally
    Rt.Free;
    Sess.Free;
    ClearTools;
    try RemoveAll(Home); except end;
    try RemoveAll(TmpDir); except end;
  end;
end;

procedure TestRuntimeToolConfirmCallbackFail;
var
  Home, WKey, TmpDir: string;
  Sess: TSession;
  Rt: TRuntime;
  Specs: TToolSpecArray;
  PermCtx: TPermissionContext;
  ToolCtx: TToolContext;
  Prov: TMultiTurnProvider;
  D1, D2: array of TStreamDelta;
  D: TStreamDelta;
  Msg: TMessage;
  ToolResults: TToolResultArray;
  Store: TApprovalStore;
begin
  ClearTools;
  CheckTrue(RegisterPhase3Tools, 'register phase 3');
  Specs := ListToolSpecs;

  TmpDir := TmpRoot('s10_fail') + IntToStr(GetTickCount64);
  MkdirAll(TmpDir, PermDirDefault);
  Home := PathJoinN([GetTempDir, 'code888-s10-fail-' + IntToStr(GetTickCount64 mod 1000000)]);
  WKey := EncodeWorkspaceKey('/ws/s10f');
  Sess := TSession.Create('s10-fail', '/ws/s10f');
  Rt := TRuntime.Create;
  try
    SetLength(D1, 3);
    D := EmptyStreamDelta;
    D.Kind := sdkToolUseStart;
    D.ToolId := 'call_1';
    D.ToolName := TOOL_READFILE;
    D.ToolIndex := 0;
    D1[0] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkToolUseEnd;
    D.ToolId := 'call_1';
    D.ToolInput := TOwnedJson('{"path":"x.txt"}');
    D1[1] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkMessageEnd;
    D.FinishReason := frToolCalls;
    D.Done := True;
    D1[2] := D;

    SetLength(D2, 2);
    D := EmptyStreamDelta;
    D.Kind := sdkTextDelta;
    D.Text := 'callback failed';
    D2[0] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkMessageEnd;
    D.FinishReason := frStop;
    D.Done := True;
    D2[1] := D;

    Prov := TMultiTurnProvider.Create(D1, D2);

    Rt.SetTools(Specs);
    Rt.BindSession(Sess, False);
    Rt.SetProvider(Prov);

    PermCtx := DefaultPermissionContext;
    PermCtx.LogicalRoot := TmpDir;
    PermCtx.Trusted := False;
    Rt.Assembly.SetPermissionContext(PermCtx);

    ToolCtx.LogicalRoot := TmpDir;
    ToolCtx.GitRepo := nil;
    Rt.Assembly.SetToolContext(ToolCtx);

    Store := EmptyApprovalStore;
    Rt.Assembly.SetApprovalStore(Store);
    Rt.Assembly.SetConfirmCallback(@S10ConfirmFailHandler);

    Rt.Assembly.EnableSessionPersist(Home, WKey);
    Rt.RunTurnText('read x.txt');

    Msg := Sess.GetMessage(2);
    CheckEqual(Ord(mrTool), Ord(Msg.Role), 'msg 3 is tool role');
    ToolResults := CollectToolResults(Msg);
    CheckEqual(1, Length(ToolResults), '1 tool result');
    CheckFalse(ToolResults[0].Ok, 'tool result denied');
    CheckTrue(Pos('callback failed', ToolResults[0].Error) > 0, 'callback error');
  finally
    Rt.Free;
    Sess.Free;
    ClearTools;
    try RemoveAll(Home); except end;
    try RemoveAll(TmpDir); except end;
  end;
end;

{ M8: Turn 预算执行（S11） }

type
  { 每轮都返回同一批 deltas 的 provider（预算耗尽测试用） }
  TRepeatProvider = class(TInterfacedObject, TLLMProvider)
  private
    FCallCount: Integer;
    FDeltas: TStreamDeltaArray;
  public
    constructor Create(AD: array of TStreamDelta);
    procedure SetAPIKey(const Key: string);
    function APIKey: string;
    procedure SetKeyEnvName(const AName: string);
    function RefreshAPIKey: Boolean;
    procedure SetBaseURL(const URL: string);
    function ChatCompletion(const Messages: array of TMessage;
      const Tools: array of TToolSpec): ILLMCompletion;
    function GetModels: specialize TArray<TLLMModel>;
    property CallCount: Integer read FCallCount;
  end;

constructor TRepeatProvider.Create(AD: array of TStreamDelta);
var
  I: Integer;
begin
  inherited Create;
  SetLength(FDeltas, Length(AD));
  for I := 0 to High(AD) do
    FDeltas[I] := AD[I];
  FCallCount := 0;
end;

procedure TRepeatProvider.SetAPIKey(const Key: string);
begin
end;

{ B8：测试替身无 key 来源 }
procedure TRepeatProvider.SetKeyEnvName(const AName: string);
begin
end;

function TRepeatProvider.RefreshAPIKey: Boolean;
begin
  Result := False;
end;

function TRepeatProvider.APIKey: string;
begin
  Result := '';
end;

procedure TRepeatProvider.SetBaseURL(const URL: string);
begin
end;

function TRepeatProvider.ChatCompletion(const Messages: array of TMessage;
  const Tools: array of TToolSpec): ILLMCompletion;
begin
  Inc(FCallCount);
  Result := TBufferedCompletion.Create(FDeltas);
end;

function TRepeatProvider.GetModels: specialize TArray<TLLMModel>;
begin
  Result := nil;
end;

{ 每次调用都抛 provider 错误的 provider（S12 异常转 Failed 测试用） }
type
  TErrorProvider = class(TInterfacedObject, TLLMProvider)
  public
    procedure SetAPIKey(const Key: string);
    function APIKey: string;
    procedure SetKeyEnvName(const AName: string);
    function RefreshAPIKey: Boolean;
    procedure SetBaseURL(const URL: string);
    function ChatCompletion(const Messages: array of TMessage;
      const Tools: array of TToolSpec): ILLMCompletion;
    function GetModels: specialize TArray<TLLMModel>;
  end;

procedure TErrorProvider.SetAPIKey(const Key: string);
begin
end;

{ B8：测试替身无 key 来源 }
procedure TErrorProvider.SetKeyEnvName(const AName: string);
begin
end;

function TErrorProvider.RefreshAPIKey: Boolean;
begin
  Result := False;
end;

function TErrorProvider.APIKey: string;
begin
  Result := '';
end;

procedure TErrorProvider.SetBaseURL(const URL: string);
begin
end;

function TErrorProvider.ChatCompletion(const Messages: array of TMessage;
  const Tools: array of TToolSpec): ILLMCompletion;
begin
  Result := nil;
  raise ELLMError.CreateEx(lecOther, 'provider boom');
end;

function TErrorProvider.GetModels: specialize TArray<TLLMModel>;
begin
  Result := nil;
end;

{ M8 S14: 脚本化 provider——每步返回 deltas 或抛指定错误（重试测试用） }
type
  TScriptedStep = record
    HasError: Boolean;
    Code: TLLMErrorCode;
    RetryMs: Int64;
    Deltas: TStreamDeltaArray;
  end;

  TScriptedProvider = class(TInterfacedObject, TLLMProvider)
  private
    FSteps: array of TScriptedStep;
    FCallCount: Integer;
    FIndex: Integer;
    FSignal: IEvent;
  public
    property SignalOnError: IEvent read FSignal write FSignal;
    procedure AddDeltas(const ADeltas: array of TStreamDelta);
    procedure AddError(ACode: TLLMErrorCode; ARetryMs: Int64 = -1);
    procedure SetAPIKey(const Key: string);
    function APIKey: string;
    procedure SetKeyEnvName(const AName: string);
    function RefreshAPIKey: Boolean;
    procedure SetBaseURL(const URL: string);
    function ChatCompletion(const Messages: array of TMessage;
      const Tools: array of TToolSpec): ILLMCompletion;
    function GetModels: specialize TArray<TLLMModel>;
    property CallCount: Integer read FCallCount;
  end;

procedure TScriptedProvider.AddDeltas(const ADeltas: array of TStreamDelta);
var
  I: Integer;
begin
  SetLength(FSteps, Length(FSteps) + 1);
  FSteps[High(FSteps)].HasError := False;
  SetLength(FSteps[High(FSteps)].Deltas, Length(ADeltas));
  for I := 0 to High(ADeltas) do
    FSteps[High(FSteps)].Deltas[I] := ADeltas[I];
end;

procedure TScriptedProvider.AddError(ACode: TLLMErrorCode; ARetryMs: Int64);
begin
  SetLength(FSteps, Length(FSteps) + 1);
  FSteps[High(FSteps)].HasError := True;
  FSteps[High(FSteps)].Code := ACode;
  FSteps[High(FSteps)].RetryMs := ARetryMs;
end;

procedure TScriptedProvider.SetAPIKey(const Key: string);
begin
end;

{ B8：测试替身无 key 来源 }
procedure TScriptedProvider.SetKeyEnvName(const AName: string);
begin
end;

function TScriptedProvider.RefreshAPIKey: Boolean;
begin
  Result := False;
end;

procedure TScriptedProvider.SetBaseURL(const URL: string);
begin
end;

function TScriptedProvider.APIKey: string;
begin
  Result := '';
end;

function TScriptedProvider.ChatCompletion(const Messages: array of TMessage;
  const Tools: array of TToolSpec): ILLMCompletion;
var
  S: TScriptedStep;
begin
  Inc(FCallCount);
  if FIndex > High(FSteps) then
    raise ELLMError.CreateEx(lecOther, 'script exhausted');
  S := FSteps[FIndex];
  Inc(FIndex);
  if S.HasError then
  begin
    if Assigned(FSignal) then
      FSignal.SetEvent;
    raise ELLMError.CreateExRetry(S.Code, 'scripted provider error', S.RetryMs);
  end;
  Result := TBufferedCompletion.Create(S.Deltas);
end;

function TScriptedProvider.GetModels: specialize TArray<TLLMModel>;
begin
  Result := nil;
end;

{ 一次成功推理的 deltas：文本 + message_end }
function RetryOkDeltas: TStreamDeltaArray;
var
  D: TStreamDelta;
begin
  Result := nil;
  SetLength(Result, 2);
  D := EmptyStreamDelta;
  D.Kind := sdkTextDelta;
  D.Text := 'retry ok';
  Result[0] := D;
  D := EmptyStreamDelta;
  D.Kind := sdkMessageEnd;
  D.FinishReason := frStop;
  D.Done := True;
  Result[1] := D;
end;

{ K71：头后流中断 deltas——半截文本 + transport_error，无 message_end
  （Fold 必败，K69 链路） }
function StreamBrokenDeltas: TStreamDeltaArray;
var
  D: TStreamDelta;
begin
  Result := nil;
  SetLength(Result, 2);
  D := EmptyStreamDelta;
  D.Kind := sdkTextDelta;
  D.Text := 'par';
  Result[0] := D;
  D := EmptyStreamDelta;
  D.Kind := sdkError;
  D.ErrorCode := 'transport_error';
  D.ErrorMessage := 'connection reset by peer';
  Result[1] := D;
end;

{ K73：drain 多窗口测量——think/text/think/text 序列产两段独立时长
  （K68 单窗口语义的推广：第二窗不再丢弃） }
procedure TestK73DrainMultiThinkWindows;
var
  Rt: TRuntime;
  Ds: TStreamDeltaArray;
  D: TStreamDelta;
  Deltas: specialize TArray<TStreamDelta>;
  L: TInt64Array;
begin
  SetLength(Ds, 5);
  D := EmptyStreamDelta;
  D.Kind := sdkThinkingDelta;
  D.Text := 'w1';
  Ds[0] := D;
  D := EmptyStreamDelta;
  D.Kind := sdkTextDelta;
  D.Text := 'mid';
  Ds[1] := D;
  D := EmptyStreamDelta;
  D.Kind := sdkThinkingDelta;
  D.Text := 'w2';
  Ds[2] := D;
  D := EmptyStreamDelta;
  D.Kind := sdkTextDelta;
  D.Text := 'tail';
  Ds[3] := D;
  D := EmptyStreamDelta;
  D.Kind := sdkMessageEnd;
  D.FinishReason := frStop;
  D.Done := True;
  Ds[4] := D;

  Rt := TRuntime.Create;
  try
    TRuntimeTestHook.Drain(Rt, TBufferedCompletion.Create(Ds), Deltas, L);
    CheckEqual(2, Int64(Length(L)), 'two windows measured');
    CheckTrue(L[0] >= 0, 'window1 non-negative');
    CheckTrue(L[1] >= 0, 'window2 non-negative');
  finally
    Rt.Free;
  end;

  { 无思考流 → nil 列表 }
  SetLength(Ds, 1);
  Ds[0] := EmptyStreamDelta;
  Ds[0].Kind := sdkTextDelta;
  Ds[0].Text := 'plain';
  Rt := TRuntime.Create;
  try
    TRuntimeTestHook.Drain(Rt, TBufferedCompletion.Create(Ds), Deltas, L);
    CheckEqual(0, Int64(Length(L)), 'no think = no windows');
  finally
    Rt.Free;
  end;
end;

{ K75：异常路径 Retry-After 同帽收敛——>cap 钳到共享帽（防服务端长窗
  静默冻结，舒适优先）；小提示/0 值原样优先于配置退避；无提示回退
  M8 配置退避语义保持（initial·2^(n-1) cap max） }
procedure TestK75RetryHintClamped;
var
  Rt: TRuntime;
  E: ELLMError;
begin
  Rt := TRuntime.Create;
  try
    E := ELLMError.CreateExRetry(lecRateLimited, 'HTTP 429', 999999);
    try
      CheckEqual(Int64(10000), TRuntimeTestHook.RetryDelay(Rt, E, 1),
        'huge hint clamped to shared cap');
    finally
      E.Free;
    end;

    E := ELLMError.CreateExRetry(lecRateLimited, 'HTTP 429', 1500);
    try
      CheckEqual(Int64(1500), TRuntimeTestHook.RetryDelay(Rt, E, 3),
        'small hint honored over backoff');
    finally
      E.Free;
    end;

    E := ELLMError.CreateExRetry(lecRateLimited, 'HTTP 429', 0);
    try
      CheckEqual(Int64(0), TRuntimeTestHook.RetryDelay(Rt, E, 2),
        'zero hint honored');
    finally
      E.Free;
    end;

    { 无提示 → M8 配置退避（默认 initial=2000：attempt3 = 8000，C1 叠加 0.1 jitter → [7200,8800]） }
    E := ELLMError.CreateEx(lecRateLimited, 'HTTP 429');
    try
      CheckTrue((TRuntimeTestHook.RetryDelay(Rt, E, 3) >= 7200) and
        (TRuntimeTestHook.RetryDelay(Rt, E, 3) <= 8800),
        'no hint falls back to configured backoff with jitter');
    finally
      E.Free;
    end;
  finally
    Rt.Free;
  end;
end;

{ K72：子代理流中断弹性——主 turn 发 run_agent；子代理首次流中断
  （transport_error）→ 预算内整轮重启成功 }
type
  TSubagentBreakProvider = class(TInterfacedObject, TLLMProvider)
  private
    FCallCount: Integer;      { 全局调用计数（主/子共用 provider 实例） }
    FSubCalls: Integer;       { 子代理调用数（CallCount>1 的次数） }
    FSubScript: Integer;      { 子代理脚本步：0=broken 1=ok 2+=broken }
    FMainFinal: string;
    function ToolUseDeltas: TStreamDeltaArray;
  public
    constructor Create;
    procedure SetAPIKey(const Key: string);
    function APIKey: string;
    procedure SetKeyEnvName(const AName: string);
    function RefreshAPIKey: Boolean;
    procedure SetBaseURL(const URL: string);
    function ChatCompletion(const Messages: array of TMessage;
      const Tools: array of TToolSpec): ILLMCompletion;
    function GetModels: specialize TArray<TLLMModel>;
    property CallCount: Integer read FCallCount;
    property SubCalls: Integer read FSubCalls;
    property SubScript: Integer write FSubScript;
    property MainFinal: string write FMainFinal;
  end;

constructor TSubagentBreakProvider.Create;
begin
  inherited Create;
  FCallCount := 0;
  FSubCalls := 0;
  FSubScript := 1;
  FMainFinal := 'main final';
end;

procedure TSubagentBreakProvider.SetAPIKey(const Key: string);
begin
end;

{ B8：测试替身无 key 来源 }
procedure TSubagentBreakProvider.SetKeyEnvName(const AName: string);
begin
end;

function TSubagentBreakProvider.RefreshAPIKey: Boolean;
begin
  Result := False;
end;

procedure TSubagentBreakProvider.SetBaseURL(const URL: string);
begin
end;

function TSubagentBreakProvider.APIKey: string;
begin
  Result := '';
end;

function TSubagentBreakProvider.ToolUseDeltas: TStreamDeltaArray;
var
  D: TStreamDelta;
begin
  Result := nil;
  SetLength(Result, 3);
  D := EmptyStreamDelta;
  D.Kind := sdkToolUseStart;
  D.ToolId := 'call_k72';
  D.ToolName := TOOL_RUN_AGENT;
  D.ToolIndex := 0;
  Result[0] := D;
  D := EmptyStreamDelta;
  D.Kind := sdkToolUseEnd;
  D.ToolId := 'call_k72';
  D.ToolInput := TOwnedJson('{"prompt":"sub k72"}');
  Result[1] := D;
  D := EmptyStreamDelta;
  D.Kind := sdkMessageEnd;
  D.FinishReason := frToolCalls;
  D.Done := True;
  Result[2] := D;
end;

function TSubagentBreakProvider.ChatCompletion(
  const Messages: array of TMessage;
  const Tools: array of TToolSpec): ILLMCompletion;
var
  D: TStreamDelta;
  Arr: TStreamDeltaArray;
begin
  Inc(FCallCount);
  if FCallCount = 1 then
    Exit(TBufferedCompletion.Create(ToolUseDeltas));   { 主 turn：发起 run_agent }
  if Pos('sub k72', FirstTextOf(Messages)) > 0 then
  begin
    { 子代理请求：按脚本步返回 broken / ok / malformed }
    Inc(FSubCalls);
    if ((FSubScript = 0) and (FSubCalls = 1)) or (FSubScript = 9) then
      Exit(TBufferedCompletion.Create(StreamBrokenDeltas));
    if FSubScript < 0 then
    begin
      { 确定性 Fold 失败：malformed 错误 delta，无 message_end }
      SetLength(Arr, 1);
      D := EmptyStreamDelta;
      D.Kind := sdkError;
      D.ErrorCode := 'protocol_malformed';
      D.ErrorMessage := 'bad frame';
      Arr[0] := D;
      Exit(TBufferedCompletion.Create(Arr));
    end;
    SetLength(Arr, 2);
    D := EmptyStreamDelta;
    D.Kind := sdkTextDelta;
    D.Text := 'subagent report: ok';
    Arr[0] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkMessageEnd;
    D.FinishReason := frStop;
    D.Done := True;
    Arr[1] := D;
    Exit(TBufferedCompletion.Create(Arr));
  end;
  { 主收尾 }
  SetLength(Arr, 2);
  D := EmptyStreamDelta;
  D.Kind := sdkTextDelta;
  D.Text := FMainFinal;
  Arr[0] := D;
  D := EmptyStreamDelta;
  D.Kind := sdkMessageEnd;
  D.FinishReason := frStop;
  D.Done := True;
  Arr[1] := D;
  Result := TBufferedCompletion.Create(Arr);
end;

function TSubagentBreakProvider.GetModels: specialize TArray<TLLMModel>;
begin
  Result := nil;
end;

{ K72 共用装配：run_agent 免确认放行（confirm 回调恒批准） }
procedure K72AssembleRt(var Rt: TRuntime; var Sess: TSession;
  const ATag: string; const Prov: TLLMProvider);
var
  Specs: TToolSpecArray;
  PermCtx: TPermissionContext;
  ToolCtx: TToolContext;
  Store: TApprovalStore;
begin
  ClearTools;
  RegisterPhase3Tools;
  Specs := ListToolSpecs;
  Sess := TSession.Create('k72-' + ATag, '/ws/k72-' + ATag);
  Rt := TRuntime.Create;
  Rt.SetTools(Specs);
  Rt.BindSession(Sess, False);
  Rt.SetProvider(Prov);
  PermCtx := DefaultPermissionContext;
  PermCtx.LogicalRoot := '/tmp';
  PermCtx.Trusted := False;
  Rt.Assembly.SetPermissionContext(PermCtx);
  ToolCtx.LogicalRoot := '/tmp';
  ToolCtx.GitRepo := nil;
  Rt.Assembly.SetToolContext(ToolCtx);
  Store := EmptyApprovalStore;
  Rt.Assembly.SetApprovalStore(Store);
  S32ConfirmResult := True;
  Rt.Assembly.SetConfirmCallback(@S32ConfirmHandler);
end;

{ K72①：子代理流中断 → 整轮重启成功，tool_result 收到完整重试产出 }
procedure TestK72SubagentBreakRetriesSucceeds;
var
  Sess: TSession;
  Rt: TRuntime;
  Prov: TSubagentBreakProvider;
  Msg: TMessage;
  ToolResults: TToolResultArray;
begin
  Prov := TSubagentBreakProvider.Create;
  Prov.SubScript := 0;   { 第 1 次子调用 broken，第 2 次 ok }
  K72AssembleRt(Rt, Sess, 'retry', Prov);
  try
    Rt.Assembly.SetProviderRetryPolicy(2, 0, 0);
    Rt.RunTurnText('analyze k72');
    CheckEqual(4, Prov.CallCount, 'main + sub broken + sub ok + main final');
    CheckEqual(2, Prov.SubCalls, 'subagent called twice (break + retry)');
    Msg := Sess.GetMessage(2);
    CheckEqual(Ord(mrTool), Ord(Msg.Role), 'msg 3 is tool role');
    ToolResults := CollectToolResults(Msg);
    CheckTrue(ToolResults[0].Ok, 'run_agent tool ok after retry');
    CheckTrue(Pos('subagent report: ok', ToolResults[0].Text) > 0,
      'retried subagent text delivered');
    CheckTrue(Pos('par', ToolResults[0].Text) = 0, 'no partial leakage');
  finally
    Rt.Free;
    Sess.Free;
    ClearTools;
  end;
end;

{ K72②：子代理流中断预算耗尽 → soAbort 出口，tool_result 失败带因，
  主 turn 继续（不 Failed） }
procedure TestK72SubagentBreakBudgetExhausted;
var
  Sess: TSession;
  Rt: TRuntime;
  Prov: TSubagentBreakProvider;
  Msg: TMessage;
  ToolResults: TToolResultArray;
begin
  Prov := TSubagentBreakProvider.Create;
  Prov.SubScript := 9;   { 子代理恒 broken }
  Prov.MainFinal := 'main continued after failure';
  K72AssembleRt(Rt, Sess, 'budget', Prov);
  try
    Rt.Assembly.SetProviderRetryPolicy(2, 0, 0);
    Rt.RunTurnText('analyze k72 budget');
    CheckEqual(3, Prov.SubCalls, 'initial + 2 retries');
    Msg := Sess.GetMessage(2);
    ToolResults := CollectToolResults(Msg);
    CheckFalse(ToolResults[0].Ok, 'run_agent tool failed');
    CheckTrue(Pos('connection reset', ToolResults[0].Error) > 0,
      'transport reason surfaced');
    Msg := Sess.GetMessage(3);
    CheckTrue(Pos('main continued', Msg.Parts[0].Text) > 0,
      'main turn continues to final');
    CheckEqual('Idle', Rt.GetState.State, 'main stays Idle');
  finally
    Rt.Free;
    Sess.Free;
    ClearTools;
  end;
end;

{ K72③：确定性 Fold 失败（malformed）不重试 → soFoldError 出口 =
  S32 既有语义（tool_result 错误呈现、主 turn 继续） }
procedure TestK72SubagentNonTransportNotRetried;
var
  Sess: TSession;
  Rt: TRuntime;
  Prov: TSubagentBreakProvider;
  Msg: TMessage;
  ToolResults: TToolResultArray;
begin
  Prov := TSubagentBreakProvider.Create;
  Prov.SubScript := -1;   { 走 malformed 分支：见 ChatCompletion 内 SubScript<0 }
  K72AssembleRt(Rt, Sess, 'malformed', Prov);
  try
    Rt.Assembly.SetProviderRetryPolicy(2, 0, 0);
    Rt.RunTurnText('analyze k72 malformed');
    CheckEqual(1, Prov.SubCalls, 'no retry on deterministic error');
    Msg := Sess.GetMessage(2);
    ToolResults := CollectToolResults(Msg);
    CheckFalse(ToolResults[0].Ok, 'fold error surfaces as error result');
    CheckTrue(Pos('run_agent:', ToolResults[0].Error) > 0,
      'error string surfaced as tool result');
  finally
    Rt.Free;
    Sess.Free;
    ClearTools;
  end;
end;


procedure TestRuntimeRetryRateLimitedSucceeds;
var
  Sess: TSession;
  Rt: TRuntime;
  Prov: TScriptedProvider;
begin
  Sess := TSession.Create('m8-retry-429');
  Rt := TRuntime.Create;
  try
    Rt.BindSession(Sess, False);
    Prov := TScriptedProvider.Create;
    Prov.AddError(lecRateLimited);
    Prov.AddDeltas(RetryOkDeltas);
    Rt.SetProvider(Prov);
    Rt.Assembly.SetProviderRetryPolicy(2, 0, 0);

    Rt.RunTurnText('ping');

    CheckEqual(2, Prov.CallCount, '429 retried once then ok');
    CheckEqual('Idle', Rt.GetState.State, 'end Idle');
  finally
    Rt.Free;
    Sess.Free;
  end;
end;

procedure TestRuntimeRetryTransportSucceeds;
var
  Sess: TSession;
  Rt: TRuntime;
  Prov: TScriptedProvider;
begin
  Sess := TSession.Create('m8-retry-transport');
  Rt := TRuntime.Create;
  try
    Rt.BindSession(Sess, False);
    Prov := TScriptedProvider.Create;
    Prov.AddError(lecTransport);
    Prov.AddDeltas(RetryOkDeltas);
    Rt.SetProvider(Prov);
    Rt.Assembly.SetProviderRetryPolicy(2, 0, 0);

    Rt.RunTurnText('ping');

    CheckEqual(2, Prov.CallCount, 'transport retried once then ok');
    CheckEqual('Idle', Rt.GetState.State, 'end Idle');
  finally
    Rt.Free;
    Sess.Free;
  end;
end;

{ K71：头后流中断（transport_error）→ 清半截草稿整轮重试后成功——
  半截 'par' 绝不入库，最终 assistant 只有重试产出 }
procedure TestRuntimeStreamBreakRetriesSucceeds;
var
  Sess: TSession;
  Rt: TRuntime;
  Prov: TScriptedProvider;
  M: TMessage;
begin
  Sess := TSession.Create('k71-break-retry');
  Rt := TRuntime.Create;
  try
    Rt.BindSession(Sess, False);
    Prov := TScriptedProvider.Create;
    Prov.AddDeltas(StreamBrokenDeltas);
    Prov.AddDeltas(RetryOkDeltas);
    Rt.SetProvider(Prov);
    Rt.Assembly.SetProviderRetryPolicy(2, 0, 0);

    Rt.RunTurnText('ping');

    CheckEqual(2, Prov.CallCount, 'stream break retried once then ok');
    CheckEqual('Idle', Rt.GetState.State, 'end Idle');
    M := Sess.GetMessage(Sess.MessageCount - 1);
    CheckEqual(Int64(1), Int64(Length(M.Parts)), 'single part');
    CheckTrue((M.Parts[0].Kind = pkText) and (M.Parts[0].Text = 'retry ok'),
      'final text from retry, partial discarded');
    CheckTrue(Pos('par', M.Parts[0].Text) = 0, 'no partial leakage');
  finally
    Rt.Free;
    Sess.Free;
  end;
end;

{ K71：流中断预算耗尽 → Failed 呈现，尝试数=initial+Max }
procedure TestRuntimeStreamBreakBudgetExhausted;
var
  Sess: TSession;
  Rt: TRuntime;
  Prov: TScriptedProvider;
  Raised: Boolean;
begin
  Sess := TSession.Create('k71-break-budget');
  Rt := TRuntime.Create;
  Raised := False;
  try
    Rt.BindSession(Sess, False);
    Prov := TScriptedProvider.Create;
    Prov.AddDeltas(StreamBrokenDeltas);
    Prov.AddDeltas(StreamBrokenDeltas);
    Prov.AddDeltas(StreamBrokenDeltas);
    Rt.SetProvider(Prov);
    Rt.Assembly.SetProviderRetryPolicy(2, 0, 0);

    try
      Rt.RunTurnText('ping');
    except
      on E: ERuntimeError do
        Raised := True;
    end;
    CheckTrue(Raised, 'raised after budget exhausted');
    CheckEqual(3, Prov.CallCount, 'initial + 2 retries');
    CheckEqual('Failed', Rt.GetState.State, 'end Failed');
  finally
    Rt.Free;
    Sess.Free;
  end;
end;

{ K71：非 transport 类流错误（protocol_malformed）不重试——确定性
  失败立即呈现 }
procedure TestRuntimeStreamBreakNonTransportNotRetried;
var
  Sess: TSession;
  Rt: TRuntime;
  Prov: TScriptedProvider;
  Bad: TStreamDeltaArray;
  D: TStreamDelta;
  Raised: Boolean;
begin
  Sess := TSession.Create('k71-malformed');
  Rt := TRuntime.Create;
  Raised := False;
  try
    Rt.BindSession(Sess, False);
    SetLength(Bad, 1);
    D := EmptyStreamDelta;
    D.Kind := sdkError;
    D.ErrorCode := 'protocol_malformed';
    D.ErrorMessage := 'bad frame';
    Bad[0] := D;
    Prov := TScriptedProvider.Create;
    Prov.AddDeltas(Bad);
    Prov.AddDeltas(RetryOkDeltas);   { 不应被消费 }
    Rt.SetProvider(Prov);
    Rt.Assembly.SetProviderRetryPolicy(2, 0, 0);

    try
      Rt.RunTurnText('ping');
    except
      on E: ERuntimeError do
        Raised := True;
    end;
    CheckTrue(Raised, 'raised on malformed stream');
    CheckEqual(1, Prov.CallCount, 'no retry on deterministic error');
    CheckEqual('Failed', Rt.GetState.State, 'end Failed');
  finally
    Rt.Free;
    Sess.Free;
  end;
end;

procedure TestRuntimeRetryContextOverflowFails;
var
  Sess: TSession;
  Rt: TRuntime;
  Prov: TScriptedProvider;
  Raised: Boolean;
begin
  Sess := TSession.Create('m8-retry-overflow');
  Rt := TRuntime.Create;
  Raised := False;
  try
    Rt.BindSession(Sess, False);
    Prov := TScriptedProvider.Create;
    Prov.AddError(lecContextOverflow);
    Prov.AddDeltas(RetryOkDeltas);
    Rt.SetProvider(Prov);
    Rt.Assembly.SetProviderRetryPolicy(2, 0, 0);
    { M8 S15: 关闭压缩——本测试验证重试层面 overflow 不重试 }
    Rt.Assembly.SetCompactionBudget(0);

    try
      Rt.RunTurnText('ping');
    except
      on E: ELLMError do
        Raised := True;
    end;

    CheckTrue(Raised, 'context overflow propagates');
    CheckEqual(1, Prov.CallCount, 'no retry for context overflow');
    CheckEqual('Failed', Rt.GetState.State, 'state Failed');
  finally
    Rt.Free;
    Sess.Free;
  end;
end;

{ 找第一条含指定文本的 session_state Event payload }
function FindStatePayload(Sess: TSession; const ANeedle: string): string;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to Sess.EventCount - 1 do
    if (Sess.GetEvent(I).Kind = EK_SESSION_STATE) and
       (Pos(ANeedle, string(Sess.GetEvent(I).Payload)) > 0) then
    begin
      Result := string(Sess.GetEvent(I).Payload);
      Exit;
    end;
end;

procedure TestRuntimeRetryRetryAfterEvent;
var
  Sess: TSession;
  Rt: TRuntime;
  Prov: TScriptedProvider;
  Pay: string;
begin
  Sess := TSession.Create('m8-retry-retryafter');
  Rt := TRuntime.Create;
  try
    Rt.BindSession(Sess, False);
    Prov := TScriptedProvider.Create;
    Prov.AddError(lecRateLimited, 0);
    Prov.AddDeltas(RetryOkDeltas);
    Rt.SetProvider(Prov);
    Rt.Assembly.SetProviderRetryPolicy(2, 0, 0);

    Rt.RunTurnText('ping');

    CheckEqual(2, Prov.CallCount, 'retried');
    Pay := FindStatePayload(Sess, 'retry_attempt');
    CheckTrue(Pay <> '', 'retry event exists');
    CheckTrue(Pos('"state":"Inferring"', Pay) > 0, 'state Inferring: ' + Pay);
    CheckTrue(Pos('"retry_attempt":1', Pay) > 0, 'attempt 1: ' + Pay);
    CheckTrue(Pos('"retry_max":2', Pay) > 0, 'max 2: ' + Pay);
    CheckTrue(Pos('"error_code":"rate_limited"', Pay) > 0, 'code: ' + Pay);
    CheckTrue(Pos('"delay_ms":0', Pay) > 0, 'delay 0 from retry-after: ' + Pay);
    CheckTrue(Pos('"reason":"scripted provider error"', Pay) > 0, 'reason escaped: ' + Pay);
  finally
    Rt.Free;
    Sess.Free;
  end;
end;

procedure TestRuntimeRetryBackoffCapEvent;
var
  Sess: TSession;
  Rt: TRuntime;
  Prov: TScriptedProvider;
  P1, P2: string;
  I: Integer;
begin
  Sess := TSession.Create('m8-retry-backoff');
  Rt := TRuntime.Create;
  try
    Rt.BindSession(Sess, False);
    Prov := TScriptedProvider.Create;
    Prov.AddError(lecTransport);
    Prov.AddError(lecTransport);
    Prov.AddDeltas(RetryOkDeltas);
    Rt.SetProvider(Prov);
    { initial=2ms, max=3ms：attempt1=2ms，attempt2=2*2>3 → cap 3ms }
    Rt.Assembly.SetProviderRetryPolicy(2, 2, 3);

    Rt.RunTurnText('ping');

    CheckEqual(3, Prov.CallCount, 'two retries then ok');
    P1 := '';
    P2 := '';
    for I := 0 to Sess.EventCount - 1 do
      if (Sess.GetEvent(I).Kind = EK_SESSION_STATE) and
         (Pos('retry_attempt', string(Sess.GetEvent(I).Payload)) > 0) then
      begin
        if P1 = '' then
          P1 := string(Sess.GetEvent(I).Payload)
        else if P2 = '' then
          P2 := string(Sess.GetEvent(I).Payload);
      end;
    CheckTrue(P1 <> '', 'first retry event');
    CheckTrue(P2 <> '', 'second retry event');
    CheckTrue(Pos('"retry_attempt":1', P1) > 0, 'attempt 1: ' + P1);
    CheckTrue(Pos('"delay_ms":2', P1) > 0, 'attempt 1 delay 2ms: ' + P1);
    CheckTrue(Pos('"retry_attempt":2', P2) > 0, 'attempt 2: ' + P2);
    CheckTrue(Pos('"delay_ms":3', P2) > 0, 'attempt 2 delay capped 3ms: ' + P2);
  finally
    Rt.Free;
    Sess.Free;
  end;
end;

{ M8 S14: 退避等待期间取消——不再调用 provider、状态 Cancelled }
type
  PRetryCancelTask = ^TRetryCancelTask;
  TRetryCancelTask = record
    Rt: TRuntime;
    Prov: TScriptedProvider;
    Done: IEvent;
  end;

procedure RetryCancelTaskProc(AData: Pointer);
var
  Task: PRetryCancelTask;
begin
  Task := PRetryCancelTask(AData);
  try
    Task^.Rt.RunTurnText('ping');
  except
    on E: ECore do
      { 取消路径不抛；若抛则 Done 仍置位避免测试挂死 }
      ;
  end;
  Task^.Done.SetEvent;
end;

procedure TestRuntimeRetryCancelledDuringBackoff;
var
  Sess: TSession;
  Rt: TRuntime;
  Prov: TScriptedProvider;
  Sig: IEvent;
  Task: TRetryCancelTask;
  Pool: IThreadPool;
begin
  Sess := TSession.Create('m8-retry-cancel');
  Rt := TRuntime.Create;
  try
    Rt.BindSession(Sess, False);
    Prov := TScriptedProvider.Create;
    Sig := Event(False);
    Prov.SignalOnError := Sig;
    Prov.AddError(lecRateLimited, 60000);
    Prov.AddDeltas(RetryOkDeltas);
    Rt.SetProvider(Prov);
    Rt.Assembly.SetProviderRetryPolicy(1, 0, 0);

    Pool := ThreadPool(1);
    Task.Rt := Rt;
    Task.Prov := Prov;
    Task.Done := Event(True);
    Pool.SubmitDirect(@Task, @RetryCancelTaskProc);

    { 等 provider 首次错误发生（5s 超时兜底） }
    CheckTrue(Sig.WaitTimeout(5 * Int64(1000000000)), 'error signaled');

    Rt.Cancel;

    { 等 turn 在取消后结束 }
    CheckTrue(Task.Done.WaitTimeout(5 * Int64(1000000000)), 'turn finished after cancel');

    CheckEqual(1, Prov.CallCount, 'no retry after cancel');
    CheckEqual('Cancelled', Rt.GetState.State, 'state Cancelled');
  finally
    Rt.Free;
    Sess.Free;
  end;
end;

procedure TestRuntimeRetryReInfer;
var
  TmpDir: string;
  PermCtx: TPermissionContext;
  ToolCtx: TToolContext;
  Sess: TSession;
  Rt: TRuntime;
  Prov: TScriptedProvider;
  D1, D2: TStreamDeltaArray;
  D: TStreamDelta;
  Msg: TMessage;
  ToolResults: TToolResultArray;
begin
  ClearTools;
  CheckTrue(RegisterPhase3Tools, 'register phase 3');

  TmpDir := TmpRoot('m8_retry_reinf') + IntToStr(GetTickCount64 mod 1000000);
  MkdirAll(TmpDir, PermDirDefault);
  WriteFileText(PathJoinN([TmpDir, 'a.txt']), 'retry', PermDefault);

  Sess := TSession.Create('m8-retry-reinfer');
  Rt := TRuntime.Create;
  try
    Rt.SetTools(ListToolSpecs);
    Rt.BindSession(Sess, False);

    { 1. 第一轮 tool_use；2. re-infer 时 transport 错误；3. re-infer 成功 }
    SetLength(D1, 3);
    D := EmptyStreamDelta;
    D.Kind := sdkToolUseStart;
    D.ToolId := 'call_1';
    D.ToolName := TOOL_READFILE;
    D.ToolIndex := 0;
    D1[0] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkToolUseEnd;
    D.ToolId := 'call_1';
    D.ToolInput := TOwnedJson('{"path":"a.txt"}');
    D1[1] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkMessageEnd;
    D.FinishReason := frToolCalls;
    D.Done := True;
    D1[2] := D;

    D2 := RetryOkDeltas;

    Prov := TScriptedProvider.Create;
    Prov.AddDeltas(D1);
    Prov.AddError(lecTransport);
    Prov.AddDeltas(D2);
    Rt.SetProvider(Prov);
    Rt.Assembly.SetProviderRetryPolicy(2, 0, 0);

    PermCtx := DefaultPermissionContext;
    PermCtx.LogicalRoot := TmpDir;
    PermCtx.Trusted := True;
    Rt.Assembly.SetPermissionContext(PermCtx);
    ToolCtx := Default(TToolContext);
    ToolCtx.LogicalRoot := TmpDir;
    Rt.Assembly.SetToolContext(ToolCtx);

    Rt.RunTurnText('read');

    CheckEqual(3, Prov.CallCount, '3 calls: tool round + retry + ok');
    CheckEqual('Idle', Rt.GetState.State, 'end Idle');

    { 工具结果在 msg index 2 }
    Msg := Sess.GetMessage(2);
    ToolResults := CollectToolResults(Msg);
    CheckEqual(1, Length(ToolResults), '1 tool result');
    CheckTrue(ToolResults[0].Ok, 'tool result ok: ' + ToolResults[0].Error);
  finally
    Rt.Free;
    Sess.Free;
    ClearTools;
    try RemoveAll(TmpDir); except end;
  end;
end;

procedure TestRuntimeRetryExhausted;
var
  Sess: TSession;
  Rt: TRuntime;
  Prov: TScriptedProvider;
  Raised: Boolean;
  FoundFailed: Boolean;
  I: Integer;
begin
  Sess := TSession.Create('m8-retry-exhausted');
  Rt := TRuntime.Create;
  Raised := False;
  try
    Rt.BindSession(Sess, False);
    Prov := TScriptedProvider.Create;
    Prov.AddError(lecRateLimited);
    Prov.AddError(lecRateLimited);
    Prov.AddError(lecRateLimited);
    Prov.AddDeltas(RetryOkDeltas);
    Rt.SetProvider(Prov);
    { 1 初始 + 2 重试 = 3 次调用后耗尽 }
    Rt.Assembly.SetProviderRetryPolicy(2, 0, 0);

    try
      Rt.RunTurnText('ping');
    except
      on E: ELLMError do
        Raised := True;
    end;

    CheckTrue(Raised, 'error propagates after exhaustion');
    CheckEqual(3, Prov.CallCount, 'initial + 2 retries');
    CheckEqual('Failed', Rt.GetState.State, 'state Failed');

    FoundFailed := False;
    for I := 0 to Sess.EventCount - 1 do
      if (Sess.GetEvent(I).Kind = EK_SESSION_STATE) and
         (Pos('Failed', string(Sess.GetEvent(I).Payload)) > 0) then
        FoundFailed := True;
    CheckTrue(FoundFailed, 'session_state Failed event');
  finally
    Rt.Free;
    Sess.Free;
  end;
end;

{ 摘要成功返回的 deltas：system 摘要文本 + message_end }
function SummaryOkDeltas: TStreamDeltaArray;
var
  D: TStreamDelta;
begin
  Result := nil;
  SetLength(Result, 2);
  D := EmptyStreamDelta;
  D.Kind := sdkTextDelta;
  D.Text := 'summary of the conversation';
  Result[0] := D;
  D := EmptyStreamDelta;
  D.Kind := sdkMessageEnd;
  D.FinishReason := frStop;
  D.Done := True;
  Result[1] := D;
end;

procedure TestRuntimeCompactionDisabled;
var
  Sess: TSession;
  Rt: TRuntime;
  Prov: TScriptedProvider;
  Raised: Boolean;
begin
  Sess := TSession.Create('m8-compact-off');
  Rt := TRuntime.Create;
  Raised := False;
  try
    Rt.BindSession(Sess, False);
    Prov := TScriptedProvider.Create;
    Prov.AddError(lecContextOverflow);
    Prov.AddDeltas(SummaryOkDeltas);
    Prov.AddDeltas(RetryOkDeltas);
    Rt.SetProvider(Prov);
    Rt.Assembly.SetProviderRetryPolicy(0, 0, 0);
    Rt.Assembly.SetCompactionBudget(0);

    try
      Rt.RunTurnText('ping');
    except
      on E: ELLMError do
        Raised := True;
    end;

    CheckTrue(Raised, 'overflow propagates when compaction disabled');
    CheckEqual(1, Prov.CallCount, 'no summary call when disabled');
    CheckEqual('Failed', Rt.GetState.State, 'state Failed');
  finally
    Rt.Free;
    Sess.Free;
  end;
end;

procedure TestRuntimeCompactionSucceeds;
var
  Sess: TSession;
  Rt: TRuntime;
  Prov: TScriptedProvider;
  FoundSummary: Boolean;
  FoundCompact: Boolean;
  I: Integer;
begin
  Sess := TSession.Create('m8-compact-ok');
  Rt := TRuntime.Create;
  try
    Rt.BindSession(Sess, False);
    Prov := TScriptedProvider.Create;
    Prov.AddError(lecContextOverflow);
    Prov.AddDeltas(SummaryOkDeltas);
    Prov.AddDeltas(RetryOkDeltas);
    Rt.SetProvider(Prov);
    Rt.Assembly.SetProviderRetryPolicy(0, 0, 0);

    Rt.RunTurnText('ping');

    CheckEqual(3, Prov.CallCount, 'overflow + summary + retry ok');
    CheckEqual('Idle', Rt.GetState.State, 'end Idle');

    { 摘要以 mrSystem 记录 }
    FoundSummary := False;
    for I := 0 to Sess.MessageCount - 1 do
      if Sess.GetMessage(I).Role = mrSystem then
        FoundSummary := True;
    CheckTrue(FoundSummary, 'summary recorded as mrSystem');

    { meta_compacted Event 存在 }
    FoundCompact := False;
    for I := 0 to Sess.EventCount - 1 do
      if Sess.GetEvent(I).Kind = EK_META_COMPACTED then
        FoundCompact := True;
    CheckTrue(FoundCompact, 'meta_compacted event');
  finally
    Rt.Free;
    Sess.Free;
  end;
end;

procedure TestRuntimeCompactionExhausted;
var
  Sess: TSession;
  Rt: TRuntime;
  Prov: TScriptedProvider;
  Raised: Boolean;
begin
  Sess := TSession.Create('m8-compact-exhausted');
  Rt := TRuntime.Create;
  Raised := False;
  try
    Rt.BindSession(Sess, False);
    Prov := TScriptedProvider.Create;
    Prov.AddError(lecContextOverflow);
    Prov.AddDeltas(SummaryOkDeltas);
    Prov.AddError(lecContextOverflow);
    Prov.AddDeltas(RetryOkDeltas);
    Rt.SetProvider(Prov);
    Rt.Assembly.SetProviderRetryPolicy(0, 0, 0);

    try
      Rt.RunTurnText('ping');
    except
      on E: ELLMError do
        Raised := True;
    end;

    CheckTrue(Raised, 'second overflow propagates');
    CheckEqual(3, Prov.CallCount, 'overflow + summary + overflow, no 4th call');
    CheckEqual('Failed', Rt.GetState.State, 'state Failed');
  finally
    Rt.Free;
    Sess.Free;
  end;
end;

procedure TestRuntimeCompactionSummaryFails;
var
  Sess: TSession;
  Rt: TRuntime;
  Prov: TScriptedProvider;
  Raised: Boolean;
begin
  Sess := TSession.Create('m8-compact-summary-fail');
  Rt := TRuntime.Create;
  Raised := False;
  try
    Rt.BindSession(Sess, False);
    Prov := TScriptedProvider.Create;
    Prov.AddError(lecContextOverflow);
    Prov.AddError(lecTransport);
    Prov.AddDeltas(RetryOkDeltas);
    Rt.SetProvider(Prov);
    Rt.Assembly.SetProviderRetryPolicy(0, 0, 0);

    try
      Rt.RunTurnText('ping');
    except
      on E: ELLMError do
        Raised := True;
    end;

    CheckTrue(Raised, 'summary failure propagates');
    CheckEqual(2, Prov.CallCount, 'overflow + failed summary, no retry');
    CheckEqual('Failed', Rt.GetState.State, 'state Failed');
  finally
    Rt.Free;
    Sess.Free;
  end;
end;

{ B63 痛点探针共享状态（摘要慢排空开始事件 + 已排空计数） }
var
  GCompactDrainStarted: IEvent;
  GCompactDrained: Integer;

type
  TCompactDrainCompletion = class(TInterfacedObject, ILLMCompletion)
  private
    FLeft: Integer;
    FEndSent: Boolean;
  public
    constructor Create(ADeltas: Integer);
    function NextDelta(out Delta: TStreamDelta): Boolean;
    procedure Cancel;
  end;

  { call1 抛 overflow，call2 摘要慢排空（400×5ms），call3+ 收尾终文本 }
  TCompactCancelProvider = class(TInterfacedObject, TLLMProvider)
  private
    FCallCount: Integer;
  public
    procedure SetAPIKey(const Key: string);
    function APIKey: string;
    procedure SetKeyEnvName(const AName: string);
    function RefreshAPIKey: Boolean;
    procedure SetBaseURL(const URL: string);
    function ChatCompletion(const Messages: array of TMessage;
      const Tools: array of TToolSpec): ILLMCompletion;
    function GetModels: specialize TArray<TLLMModel>;
    property CallCount: Integer read FCallCount;
  end;

  PCompactCancelTask = ^TCompactCancelTask;
  TCompactCancelTask = record
    Rt: TRuntime;
    Done: IEvent;
  end;

constructor TCompactDrainCompletion.Create(ADeltas: Integer);
begin
  inherited Create;
  FLeft := ADeltas;
  FEndSent := False;
end;

function TCompactDrainCompletion.NextDelta(out Delta: TStreamDelta): Boolean;
begin
  if Assigned(GCompactDrainStarted) then
    GCompactDrainStarted.SetEvent;
  if FLeft > 0 then
  begin
    Dec(FLeft);
    Inc(GCompactDrained);
    MsSleep(5);
    Delta := EmptyStreamDelta;
    Delta.Kind := sdkTextDelta;
    Delta.Text := 's';
    Exit(True);
  end;
  if not FEndSent then
  begin
    FEndSent := True;
    Delta := EmptyStreamDelta;
    Delta.Kind := sdkMessageEnd;
    Delta.FinishReason := frStop;
    Delta.Done := True;
    Exit(True);
  end;
  Delta := EmptyStreamDelta;
  Result := False;
end;

procedure TCompactDrainCompletion.Cancel;
begin
end;

procedure TCompactCancelProvider.SetAPIKey(const Key: string);
begin
end;

function TCompactCancelProvider.APIKey: string;
begin
  Result := '';
end;

procedure TCompactCancelProvider.SetKeyEnvName(const AName: string);
begin
end;

function TCompactCancelProvider.RefreshAPIKey: Boolean;
begin
  Result := False;
end;

procedure TCompactCancelProvider.SetBaseURL(const URL: string);
begin
end;

function TCompactCancelProvider.ChatCompletion(const Messages: array of TMessage;
  const Tools: array of TToolSpec): ILLMCompletion;
var
  D: TStreamDeltaArray;
begin
  Inc(FCallCount);
  if FCallCount = 1 then
    raise ELLMError.CreateEx(lecContextOverflow, 'context full');
  if FCallCount = 2 then
  begin
    Result := TCompactDrainCompletion.Create(400);
    Exit;
  end;
  SetLength(D, 2);
  D[0] := EmptyStreamDelta;
  D[0].Kind := sdkTextDelta;
  D[0].Text := 'retry ok';
  D[1] := EmptyStreamDelta;
  D[1].Kind := sdkMessageEnd;
  D[1].FinishReason := frStop;
  D[1].Done := True;
  Result := TBufferedCompletion.Create(D);
end;

function TCompactCancelProvider.GetModels: specialize TArray<TLLMModel>;
begin
  Result := nil;
end;

procedure CompactCancelTurnProc(AData: Pointer);
var
  Task: PCompactCancelTask;
begin
  Task := PCompactCancelTask(AData);
  try
    Task^.Rt.RunTurnText('ping');
  except
    on E: ECore do
      { 取消路径不抛；若抛则 Done 仍置位避免测试挂死（M8 S14 同例） }
      ;
  end;
  Task^.Done.SetEvent;
end;

{ B63 痛点回归：压缩摘要排空中取消必须即时打断（B61/B62 三部曲收官；
  锚 codex ShutdownFirst / grok Effect::Quit / opencode SSE abort，压缩层无
  独立取消语义公开证据，沿用通用取消传导结论）。
  修前摘要吃满自然时长后照常压缩重发（3 次 provider 调用），修后打断即停
  （2 次调用、无压缩、中止态）。 }
procedure TestRuntimeCompactionCancelMidSummary;
var
  Sess: TSession;
  Rt: TRuntime;
  Prov: TCompactCancelProvider;
  Task: TCompactCancelTask;
  Pool: IThreadPool;
  T0, T1: UInt64;
begin
  Sess := TSession.Create('m8-compact-cancel');
  Rt := TRuntime.Create;
  try
    Rt.BindSession(Sess, False);
    Prov := TCompactCancelProvider.Create;
    Rt.SetProvider(Prov);
    Rt.Assembly.SetProviderRetryPolicy(0, 0, 0);

    GCompactDrained := 0;
    GCompactDrainStarted := Event(False);
    Pool := ThreadPool(1);
    Task.Rt := Rt;
    Task.Done := Event(True);
    Pool.SubmitDirect(@Task, @CompactCancelTurnProc);

    { 等摘要排空开始（5s 超时兜底），再取消 }
    CheckTrue(GCompactDrainStarted.WaitTimeout(5 * Int64(1000000000)), 'summary drain started');
    T0 := GetTickCount64;
    Rt.RequestCancel;
    CheckTrue(Task.Done.WaitTimeout(5 * Int64(1000000000)), 'turn ended after cancel');
    T1 := GetTickCount64;
    CheckTrue(T1 - T0 < 1000, 'summary drain aborted fast, ms=' +
      IntToStr(T1 - T0));
    CheckTrue(GCompactDrained < 100, 'summary drain cut short, n=' +
      IntToStr(GCompactDrained));
    { 修后：摘要中止→取消停止，无压缩重发（修前 3 次调用） }
    CheckEqual(2, Prov.CallCount, 'overflow + aborted summary, no re-infer');
    CheckEqual('Cancelled', Rt.GetState.State, 'state Cancelled');
  finally
    Rt.Free;
    Sess.Free;
  end;
end;

{ M8 S16: 流式观察者——全局收集 delta 序列 }
var
  GObservedKinds: array of TStreamDeltaKind;
  GObservedTexts: array of string;

procedure ClearObserved;
begin
  SetLength(GObservedKinds, 0);
  SetLength(GObservedTexts, 0);
end;

function ObservedCount: Integer;
begin
  Result := Length(GObservedKinds);
end;

procedure StreamObserver(const ADelta: TStreamDelta);
begin
  SetLength(GObservedKinds, Length(GObservedKinds) + 1);
  GObservedKinds[High(GObservedKinds)] := ADelta.Kind;
  SetLength(GObservedTexts, Length(GObservedTexts) + 1);
  GObservedTexts[High(GObservedTexts)] := ADelta.Text;
end;

procedure TestRuntimeStreamObserverMain;
var
  Sess: TSession;
  Rt: TRuntime;
  Prov: TScriptedProvider;
begin
  ClearObserved;
  Sess := TSession.Create('m8-stream-main');
  Rt := TRuntime.Create;
  try
    Rt.BindSession(Sess, False);
    Prov := TScriptedProvider.Create;
    Prov.AddDeltas(RetryOkDeltas);
    Rt.SetProvider(Prov);
    Rt.Assembly.SetProviderRetryPolicy(0, 0, 0);
    Rt.Assembly.SetAssistantStreamCallback(@StreamObserver);

    Rt.RunTurnText('ping');

    CheckTrue(ObservedCount >= 2, 'observed text + message_end, got ' + IntToStr(ObservedCount));
    CheckEqual(Ord(sdkTextDelta), Ord(GObservedKinds[0]), 'first delta text');
    CheckEqual('retry ok', GObservedTexts[0], 'text content');
    CheckEqual(Ord(sdkMessageEnd), Ord(GObservedKinds[High(GObservedKinds)]), 'last delta message_end');
  finally
    Rt.Free;
    Sess.Free;
  end;
end;

procedure TestRuntimeStreamObserverReInfer;
var
  TmpDir: string;
  PermCtx: TPermissionContext;
  ToolCtx: TToolContext;
  Sess: TSession;
  Rt: TRuntime;
  Prov: TScriptedProvider;
  D1: TStreamDeltaArray;
  D: TStreamDelta;
  I: Integer;
  FoundTool: Boolean;
begin
  ClearTools;
  CheckTrue(RegisterPhase3Tools, 'register phase 3');

  TmpDir := TmpRoot('m8_stream') + IntToStr(GetTickCount64 mod 1000000);
  MkdirAll(TmpDir, PermDirDefault);
  WriteFileText(PathJoinN([TmpDir, 'a.txt']), 'stream', PermDefault);

  ClearObserved;
  Sess := TSession.Create('m8-stream-reinfer');
  Rt := TRuntime.Create;
  try
    Rt.SetTools(ListToolSpecs);
    Rt.BindSession(Sess, False);

    SetLength(D1, 3);
    D := EmptyStreamDelta;
    D.Kind := sdkToolUseStart;
    D.ToolId := 'call_1';
    D.ToolName := TOOL_READFILE;
    D.ToolIndex := 0;
    D1[0] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkToolUseEnd;
    D.ToolId := 'call_1';
    D.ToolInput := TOwnedJson('{"path":"a.txt"}');
    D1[1] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkMessageEnd;
    D.FinishReason := frToolCalls;
    D.Done := True;
    D1[2] := D;

    Prov := TScriptedProvider.Create;
    Prov.AddDeltas(D1);
    Prov.AddDeltas(RetryOkDeltas);
    Rt.SetProvider(Prov);
    Rt.Assembly.SetProviderRetryPolicy(0, 0, 0);
    Rt.Assembly.SetAssistantStreamCallback(@StreamObserver);

    PermCtx := DefaultPermissionContext;
    PermCtx.LogicalRoot := TmpDir;
    PermCtx.Trusted := True;
    Rt.Assembly.SetPermissionContext(PermCtx);
    ToolCtx := Default(TToolContext);
    ToolCtx.LogicalRoot := TmpDir;
    Rt.Assembly.SetToolContext(ToolCtx);

    Rt.RunTurnText('read');

    { 观察者应看到 tool_use（第一轮）与文本（re-infer 轮） }
    FoundTool := False;
    for I := 0 to ObservedCount - 1 do
      if GObservedKinds[I] = sdkToolUseStart then
        FoundTool := True;
    CheckTrue(FoundTool, 'tool_use observed');
    CheckTrue(ObservedCount >= 4, 'observed both calls, got ' + IntToStr(ObservedCount));
  finally
    Rt.Free;
    Sess.Free;
    ClearTools;
    try RemoveAll(TmpDir); except end;
  end;
end;

procedure TestRuntimeStreamObserverCompaction;
var
  Sess: TSession;
  Rt: TRuntime;
  Prov: TScriptedProvider;
  I: Integer;
  FoundSummary: Boolean;
begin
  ClearObserved;
  Sess := TSession.Create('m8-stream-compact');
  Rt := TRuntime.Create;
  try
    Rt.BindSession(Sess, False);
    Prov := TScriptedProvider.Create;
    Prov.AddError(lecContextOverflow);
    Prov.AddDeltas(SummaryOkDeltas);
    Prov.AddDeltas(RetryOkDeltas);
    Rt.SetProvider(Prov);
    Rt.Assembly.SetProviderRetryPolicy(0, 0, 0);
    Rt.Assembly.SetAssistantStreamCallback(@StreamObserver);

    Rt.RunTurnText('ping');

    { 摘要调用也走观察者 }
    FoundSummary := False;
    for I := 0 to ObservedCount - 1 do
      if (GObservedKinds[I] = sdkTextDelta) and (GObservedTexts[I] = 'summary of the conversation') then
        FoundSummary := True;
    CheckTrue(FoundSummary, 'summary deltas observed');
  finally
    Rt.Free;
    Sess.Free;
  end;
end;

{ M10 S2: hooks 触发点接线——全局收集 }
var
  GHookLog: array of string;
  GHookKinds: array of string;
  GHookPayloads: array of string;

procedure ClearHookLog;
begin
  SetLength(GHookLog, 0);
  SetLength(GHookKinds, 0);
  SetLength(GHookPayloads, 0);
end;

procedure HookCb(const ACtx: THookContext);
var
  N: Integer;
begin
  N := Length(GHookKinds);
  SetLength(GHookKinds, N + 1);
  GHookKinds[N] := ACtx.Event.Kind;
  SetLength(GHookPayloads, N + 1);
  GHookPayloads[N] := string(ACtx.Event.Payload);
end;

procedure HookCbPre(const ACtx: THookContext);
var
  N: Integer;
begin
  N := Length(GHookLog);
  SetLength(GHookLog, N + 1);
  GHookLog[N] := 'pre';
  N := Length(GHookKinds);
  SetLength(GHookKinds, N + 1);
  GHookKinds[N] := ACtx.Event.Kind;
  SetLength(GHookPayloads, N + 1);
  GHookPayloads[N] := string(ACtx.Event.Payload);
end;

procedure HookCbPost(const ACtx: THookContext);
var
  N: Integer;
begin
  N := Length(GHookLog);
  SetLength(GHookLog, N + 1);
  GHookLog[N] := 'post';
  N := Length(GHookKinds);
  SetLength(GHookKinds, N + 1);
  GHookKinds[N] := ACtx.Event.Kind;
  SetLength(GHookPayloads, N + 1);
  GHookPayloads[N] := string(ACtx.Event.Payload);
end;

{ 替身工具：执行体在 log 打 exec 标记 }
function HookProbeInvoke(const ACtx: TToolContext;
  const AInput: TJsonValue; out AResult: TToolResult): Boolean;
var
  N: Integer;
begin
  N := Length(GHookLog);
  SetLength(GHookLog, N + 1);
  GHookLog[N] := 'exec:hooks_probe';
  AResult := MakeToolResultOkText('probe', 'ok');
  Result := True;
end;

function HookLogJoined: string;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to Length(GHookLog) - 1 do
  begin
    if I > 0 then
      Result := Result + ',';
    Result := Result + GHookLog[I];
  end;
end;

function HookHasKind(const K: string): Boolean;
var
  I: Integer;
begin
  Result := False;
  for I := 0 to Length(GHookKinds) - 1 do
    if GHookKinds[I] = K then
      Exit(True);
end;

{ session_start / session_end 触发 }
procedure TestHooksSessionStartEnd;
var
  Sess: TSession;
  Rt: TRuntime;
  H: THookRegistry;
begin
  ClearHookLog;
  Sess := TSession.Create('m10-hooks-sess');
  Rt := TRuntime.Create;
  H := THookRegistry.Create;
  try
    Rt.Assembly.SetHookRegistry(H);
    H.RegisterHook(htSessionStart, @HookCb, 'ss');
    H.RegisterHook(htSessionEnd, @HookCb, 'se');
    Rt.BindSession(Sess, False);
    CheckTrue(HookHasKind('session_start'), 'session_start fired');
    CheckTrue(Pos('m10-hooks-sess', GHookPayloads[0]) > 0, 'payload has session id');
    Rt.Free;
    CheckTrue(HookHasKind('session_end'), 'session_end fired');
    Rt := nil;
  finally
    if Rt <> nil then
      Rt.Free;
    H.Free;
    Sess.Free;
  end;
end;

{ budget_exhausted 触发 }
procedure TestHooksBudgetExhausted;
var
  Sess: TSession;
  Rt: TRuntime;
  Prov: TScriptedProvider;
  H: THookRegistry;
  D1: array of TStreamDelta;
  D: TStreamDelta;
  TmpDir: string;
  PermCtx: TPermissionContext;
  ToolCtx: TToolContext;
begin
  ClearHookLog;
  ClearTools;
  CheckTrue(RegisterPhase3Tools, 'register phase 3');
  TmpDir := TmpRoot('m10_bh');
  MkdirAll(TmpDir, PermDirDefault);
  WriteFileText(PathJoinN([TmpDir, 'a.txt']), 'budget', PermDefault);

  Sess := TSession.Create('m10-hooks-budget');
  Rt := TRuntime.Create;
  H := THookRegistry.Create;
  try
    Rt.Assembly.SetHookRegistry(H);
    H.RegisterHook(htBudgetExhausted, @HookCb, 'be');
    Rt.SetTools(ListToolSpecs);
    Rt.BindSession(Sess, False);

    SetLength(D1, 3);
    D := EmptyStreamDelta;
    D.Kind := sdkToolUseStart;
    D.ToolId := 'call_1';
    D.ToolName := TOOL_READFILE;
    D.ToolIndex := 0;
    D1[0] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkToolUseEnd;
    D.ToolId := 'call_1';
    D.ToolInput := TOwnedJson('{"path":"a.txt"}');
    D1[1] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkMessageEnd;
    D.FinishReason := frToolCalls;
    D.HasUsage := True;
    D.Usage.InputTokens := 5;
    D.Usage.OutputTokens := 5;
    D.Usage.TotalTokens := 10;
    D.Done := True;
    D1[2] := D;

    Prov := TScriptedProvider.Create;
    Prov.AddDeltas(D1);
    Prov.AddDeltas(D1);
    Rt.SetProvider(Prov);
    Rt.Assembly.SetMaxToolRounds(5);

    Sess.InitBudget(15, 0);
    PermCtx := DefaultPermissionContext;
    PermCtx.LogicalRoot := TmpDir;
    PermCtx.Trusted := True;
    Rt.Assembly.SetPermissionContext(PermCtx);
    ToolCtx := Default(TToolContext);
    ToolCtx.LogicalRoot := TmpDir;
    Rt.Assembly.SetToolContext(ToolCtx);

    Rt.RunTurnText('read');
    CheckTrue(HookHasKind('budget_exhausted'), 'budget_exhausted fired');
    CheckTrue(Pos('reason', GHookPayloads[Length(GHookPayloads) - 1]) > 0, 'payload non-empty');
  finally
    Rt.Free;
    H.Free;
    Sess.Free;
  end;
end;

{ Pre < exec < Post 顺序 + 载荷 }
procedure TestHooksPrePostOrder;
var
  Sess: TSession;
  Rt: TRuntime;
  Prov: TScriptedProvider;
  H: THookRegistry;
  Specs: array of TToolSpec;
  D1, D2: array of TStreamDelta;
  D: TStreamDelta;
  I: Integer;
  PermCtx: TPermissionContext;
  ToolCtx: TToolContext;
  FoundPre, FoundPost: Boolean;
begin
  ClearHookLog;
  ClearTools;
  CheckTrue(RegisterToolCap('hooks_probe', 'probe', TOwnedJson('{}'),
    pcRead, seNone, @HookProbeInvoke, DefaultToolCapabilities), 'register probe');

  Sess := TSession.Create('m10-hooks-probe');
  Rt := TRuntime.Create;
  H := THookRegistry.Create;
  try
    Rt.Assembly.SetHookRegistry(H);
    H.RegisterHook(htPreToolUse, @HookCbPre, 'pre');
    H.RegisterHook(htPostToolUse, @HookCbPost, 'post');
    SetLength(Specs, 1);
    Specs[0] := MakeToolSpecCap('hooks_probe', 'probe', TOwnedJson('{}'),
      pcRead, seNone, teDirect, DefaultToolCapabilities);
    Rt.SetTools(Specs);
    Rt.BindSession(Sess, False);
    PermCtx := DefaultPermissionContext;
    PermCtx.LogicalRoot := '/tmp';
    PermCtx.Trusted := True;
    Rt.Assembly.SetPermissionContext(PermCtx);
    ToolCtx := Default(TToolContext);
    ToolCtx.LogicalRoot := '/tmp';
    Rt.Assembly.SetToolContext(ToolCtx);

    SetLength(D1, 3);
    D := EmptyStreamDelta;
    D.Kind := sdkToolUseStart;
    D.ToolId := 'call_1';
    D.ToolName := 'hooks_probe';
    D.ToolIndex := 0;
    D1[0] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkToolUseEnd;
    D.ToolId := 'call_1';
    D.ToolInput := TOwnedJson('{"x":1}');
    D1[1] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkMessageEnd;
    D.FinishReason := frToolCalls;
    D.Done := True;
    D1[2] := D;

    SetLength(D2, 2);
    D := EmptyStreamDelta;
    D.Kind := sdkTextDelta;
    D.Text := 'done';
    D2[0] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkMessageEnd;
    D.FinishReason := frStop;
    D.Done := True;
    D2[1] := D;

    Prov := TScriptedProvider.Create;
    Prov.AddDeltas(D1);
    Prov.AddDeltas(D2);
    Rt.SetProvider(Prov);

    Rt.RunTurnText('run probe');
    CheckEqual('pre,exec:hooks_probe,post', HookLogJoined,
      'pre < exec < post');
    CheckTrue(Pos('"tool":"hooks_probe"', GHookPayloads[0]) > 0, 'pre payload tool name');
    CheckTrue(Pos('"input"', GHookPayloads[0]) > 0, 'pre payload has input');
    CheckEqual('tool_use', GHookKinds[0], 'pre kind tool_use');
    CheckEqual('tool_result', GHookKinds[1], 'post kind tool_result');
    CheckTrue(Pos('"ok":true', GHookPayloads[1]) > 0, 'post payload ok');

    FoundPre := False;
    FoundPost := False;
    for I := 0 to Length(GHookLog) - 1 do
    begin
      if GHookLog[I] = 'pre' then
        FoundPre := True;
      if GHookLog[I] = 'post' then
        FoundPost := True;
    end;
    CheckTrue(FoundPre, 'pre fired');
    CheckTrue(FoundPost, 'post fired');
  finally
    Rt.Free;
    H.Free;
    Sess.Free;
  end;
end;

{ R832 hook kind 文面单源：9 常量全串 + 三条真实路径腿
  （此前 9 种 hook kind 散落 27 处手写字面量；本测试钉常量全文 +
  session 生命周期 / cancel 中断 / 工具轮三条真路断言捕获 kind 等值；
  pre/post_compact 两 kind 的真路在 test_compact——同轮零覆盖补齐） }
procedure TestHookKindTextSingleSource;
var
  Sess: TSession;
  Rt: TRuntime;
  Prov: TScriptedProvider;
  H: THookRegistry;
  Specs: array of TToolSpec;
  D1, D2: array of TStreamDelta;
  D: TStreamDelta;
  PermCtx: TPermissionContext;
  ToolCtx: TToolContext;
begin
  { 常量全文 }
  CheckEqual('tool_use', kHookKindToolUse, 'kind tool_use text');
  CheckEqual('tool_result', kHookKindToolResult, 'kind tool_result text');
  CheckEqual('oom_killed', kHookKindOomKilled, 'kind oom_killed text');
  CheckEqual('session_start', kHookKindSessionStart, 'kind session_start text');
  CheckEqual('session_end', kHookKindSessionEnd, 'kind session_end text');
  CheckEqual('turn_interrupt', kHookKindTurnInterrupt, 'kind turn_interrupt text');
  CheckEqual('pre_compact', kHookKindPreCompact, 'kind pre_compact text');
  CheckEqual('post_compact', kHookKindPostCompact, 'kind post_compact text');
  CheckEqual('budget_exhausted', kHookKindBudgetExhausted,
    'kind budget_exhausted text');

  { 腿 1：session 生命周期真路（BindSession → session_start；析构 → session_end） }
  ClearHookLog;
  ClearTools;
  Sess := TSession.Create('r832-kind-sess');
  Rt := TRuntime.Create;
  H := THookRegistry.Create;
  try
    Rt.Assembly.SetHookRegistry(H);
    H.RegisterHook(htSessionStart, @HookCb, 'ss');
    H.RegisterHook(htSessionEnd, @HookCb, 'se');
    Rt.BindSession(Sess, False);
    CheckTrue(Length(GHookKinds) >= 1, 'session_start captured');
    CheckEqual(kHookKindSessionStart, GHookKinds[0], 'session_start leg kind');
    Rt.Free;
    Rt := nil;
    CheckTrue(HookHasKind(kHookKindSessionEnd), 'session_end leg kind');
  finally
    if Rt <> nil then
      Rt.Free;
    H.Free;
    Sess.Free;
  end;

  { 腿 2：cancel 中断真路（turn_interrupt 生产路径首覆盖） }
  ClearHookLog;
  Sess := TSession.Create('r832-kind-int');
  Rt := TRuntime.Create;
  H := THookRegistry.Create;
  try
    Rt.Assembly.SetHookRegistry(H);
    H.RegisterHook(htTurnInterrupt, @HookCb, 'ti');
    Rt.BindSession(Sess, False);
    ClearHookLog;
    Rt.Cancel;
    CheckTrue(HookHasKind(kHookKindTurnInterrupt), 'turn_interrupt leg kind');
    CheckTrue(Pos('"source":"cancel"', GHookPayloads[0]) > 0,
      'interrupt payload source');
  finally
    Rt.Free;
    H.Free;
    Sess.Free;
  end;

  { 腿 3：工具轮真路（pre → tool_use；post → tool_result） }
  ClearHookLog;
  ClearTools;
  CheckTrue(RegisterToolCap('hooks_probe', 'probe', TOwnedJson('{}'),
    pcRead, seNone, @HookProbeInvoke, DefaultToolCapabilities), 'register probe');
  Sess := TSession.Create('r832-kind-tool');
  Rt := TRuntime.Create;
  H := THookRegistry.Create;
  try
    Rt.Assembly.SetHookRegistry(H);
    H.RegisterHook(htPreToolUse, @HookCb, 'pre');
    H.RegisterHook(htPostToolUse, @HookCb, 'post');
    SetLength(Specs, 1);
    Specs[0] := MakeToolSpecCap('hooks_probe', 'probe', TOwnedJson('{}'),
      pcRead, seNone, teDirect, DefaultToolCapabilities);
    Rt.SetTools(Specs);
    Rt.BindSession(Sess, False);
    PermCtx := DefaultPermissionContext;
    PermCtx.LogicalRoot := '/tmp';
    PermCtx.Trusted := True;
    Rt.Assembly.SetPermissionContext(PermCtx);
    ToolCtx := Default(TToolContext);
    ToolCtx.LogicalRoot := '/tmp';
    Rt.Assembly.SetToolContext(ToolCtx);

    SetLength(D1, 3);
    D := EmptyStreamDelta;
    D.Kind := sdkToolUseStart;
    D.ToolId := 'call_1';
    D.ToolName := 'hooks_probe';
    D.ToolIndex := 0;
    D1[0] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkToolUseEnd;
    D.ToolId := 'call_1';
    D.ToolInput := TOwnedJson('{"x":1}');
    D1[1] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkMessageEnd;
    D.FinishReason := frToolCalls;
    D.Done := True;
    D1[2] := D;

    SetLength(D2, 2);
    D := EmptyStreamDelta;
    D.Kind := sdkTextDelta;
    D.Text := 'done';
    D2[0] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkMessageEnd;
    D.FinishReason := frStop;
    D.Done := True;
    D2[1] := D;

    Prov := TScriptedProvider.Create;
    Prov.AddDeltas(D1);
    Prov.AddDeltas(D2);
    Rt.SetProvider(Prov);

    ClearHookLog;
    Rt.RunTurnText('run probe');
    CheckEqual(kHookKindToolUse, GHookKinds[0], 'tool_use leg kind');
    CheckEqual(kHookKindToolResult, GHookKinds[1], 'tool_result leg kind');
  finally
    Rt.Free;
    H.Free;
    Sess.Free;
  end;
end;

{ 被 deny 的工具不触发 Pre/Post }
procedure TestHooksDeniedNoFire;
var
  Sess: TSession;
  Rt: TRuntime;
  Prov: TScriptedProvider;
  H: THookRegistry;
  D1, D2: array of TStreamDelta;
  D: TStreamDelta;
  TmpDir: string;
  PermCtx: TPermissionContext;
  ToolCtx: TToolContext;
begin
  ClearHookLog;
  ClearTools;
  CheckTrue(RegisterPhase3Tools, 'register phase 3');
  TmpDir := TmpRoot('m10_deny');
  MkdirAll(TmpDir, PermDirDefault);
  WriteFileText(PathJoinN([TmpDir, 'a.txt']), 'secret', PermDefault);

  Sess := TSession.Create('m10-hooks-deny');
  Rt := TRuntime.Create;
  H := THookRegistry.Create;
  try
    Rt.Assembly.SetHookRegistry(H);
    H.RegisterHook(htPreToolUse, @HookCbPre, 'pre');
    H.RegisterHook(htPostToolUse, @HookCbPost, 'post');
    Rt.SetTools(ListToolSpecs);
    Rt.BindSession(Sess, False);

    SetLength(D1, 3);
    D := EmptyStreamDelta;
    D.Kind := sdkToolUseStart;
    D.ToolId := 'call_1';
    D.ToolName := TOOL_READFILE;
    D.ToolIndex := 0;
    D1[0] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkToolUseEnd;
    D.ToolId := 'call_1';
    D.ToolInput := TOwnedJson('{"path":"a.txt"}');
    D1[1] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkMessageEnd;
    D.FinishReason := frToolCalls;
    D.Done := True;
    D1[2] := D;

    SetLength(D2, 2);
    D := EmptyStreamDelta;
    D.Kind := sdkTextDelta;
    D.Text := 'denied';
    D2[0] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkMessageEnd;
    D.FinishReason := frStop;
    D.Done := True;
    D2[1] := D;

    Prov := TScriptedProvider.Create;
    Prov.AddDeltas(D1);
    Prov.AddDeltas(D2);
    Rt.SetProvider(Prov);

    { 不信任 + 逻辑根内文件 → 权限 deny }
    PermCtx := DefaultPermissionContext;
    PermCtx.LogicalRoot := TmpDir;
    PermCtx.Trusted := False;
    Rt.Assembly.SetPermissionContext(PermCtx);
    ToolCtx := Default(TToolContext);
    ToolCtx.LogicalRoot := TmpDir;
    Rt.Assembly.SetToolContext(ToolCtx);

    Rt.RunTurnText('read a.txt');
    CheckEqual(0, Length(GHookLog), 'no pre/post for denied tool');
  finally
    Rt.Free;
    H.Free;
    Sess.Free;
  end;
end;

{ M8/M9: ApplyConfig——TOML 驱动编排 setter }
function ExecCount: Integer;
var
  I: Integer;
begin
  Result := 0;
  for I := 0 to Length(GHookLog) - 1 do
    if GHookLog[I] = 'exec:hooks_probe' then
      Inc(Result);
end;

procedure TestRuntimeApplyConfig;
var
  Sess: TSession;
  Rt: TRuntime;
  Prov: TRepeatProvider;
  Cfg: TConfig;
  Specs: array of TToolSpec;
  D1: array of TStreamDelta;
  D: TStreamDelta;
  PermCtx: TPermissionContext;
  ToolCtx: TToolContext;
  CfgPath: string;
begin
  ClearHookLog;
  ClearTools;
  CheckTrue(RegisterToolCap('hooks_probe', 'probe', TOwnedJson('{}'),
    pcRead, seNone, @HookProbeInvoke, DefaultToolCapabilities), 'register probe');

  { config：max_rounds=1 }
  CfgPath := PathJoinN([CfgBase(), 'rt.toml']);
  MkdirAll(PathDir(CfgPath), PermDirDefault);
  WriteFileText(CfgPath,
    '[agent]' + #10 +
    'max_rounds = 1' + #10, PermDefault);

  Sess := TSession.Create('m89-cfg');
  Rt := TRuntime.Create;
  try
    Rt.BindSession(Sess, False);
    SetLength(Specs, 1);
    Specs[0] := MakeToolSpecCap('hooks_probe', 'probe', TOwnedJson('{}'),
      pcRead, seNone, teDirect, DefaultToolCapabilities);
    Rt.SetTools(Specs);
    Cfg := TConfig.Create(CfgPath);
    try
      Rt.Assembly.ApplyConfig(Cfg);
    finally
      Cfg.Free;
    end;

    { 每轮都返回 hooks_probe tool_use（永远不结束） }
    SetLength(D1, 3);
    D := EmptyStreamDelta;
    D.Kind := sdkToolUseStart;
    D.ToolId := 'call_1';
    D.ToolName := 'hooks_probe';
    D.ToolIndex := 0;
    D1[0] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkToolUseEnd;
    D.ToolId := 'call_1';
    D.ToolInput := TOwnedJson('{"x":1}');
    D1[1] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkMessageEnd;
    D.FinishReason := frToolCalls;
    D.Done := True;
    D1[2] := D;

    Prov := TRepeatProvider.Create(D1);
    Rt.SetProvider(Prov);

    PermCtx := DefaultPermissionContext;
    PermCtx.LogicalRoot := '/tmp';
    PermCtx.Trusted := True;
    Rt.Assembly.SetPermissionContext(PermCtx);
    ToolCtx := Default(TToolContext);
    ToolCtx.LogicalRoot := '/tmp';
    Rt.Assembly.SetToolContext(ToolCtx);

    Rt.RunTurnText('probe');
    { max_rounds=1：仅第 1 轮工具执行；re-infer 后达上限回填 + 纯文本收尾推理（M8 ③） }
    CheckTrue(Length(GHookLog) > 0, 'log: ' + HookLogJoined);
    CheckEqual(1, ExecCount, 'tool executed once');
    CheckEqual(3, Prov.CallCount, 'infer + re-infer + text finish');
  finally
    Rt.Free;
    Sess.Free;
  end;
end;

{ D29: tools.sandbox 档位解析单点（ParseSandboxMode/SandboxModeToStr；
  未知/空 fail-closed 到 none，档位名只在 runtime 出现一次） }
procedure TestSandboxModeParse;
begin
  Check(ParseSandboxMode('bwrap') = sbmBwrap, 'bwrap parses');
  Check(ParseSandboxMode('none') = sbmNone, 'none parses');
  Check(ParseSandboxMode('') = sbmNone, 'empty fails closed to none');
  Check(ParseSandboxMode('landlock') = sbmNone, 'unknown fails closed to none');
  Check(ParseSandboxMode('BWRAP') = sbmNone, 'case sensitive unknown → none');
  CheckEqual('bwrap', SandboxModeToStr(sbmBwrap), 'bwrap str');
  CheckEqual('none', SandboxModeToStr(sbmNone), 'none str');
  { 往返恒等：ToStr→Parse }
  Check(ParseSandboxMode(SandboxModeToStr(sbmBwrap)) = sbmBwrap, 'roundtrip bwrap');
  Check(ParseSandboxMode(SandboxModeToStr(sbmNone)) = sbmNone, 'roundtrip none');
end;

{ M7×D19 刀 4：执行上下文恢复对比——match / drift（note 双值，grok
  requested/source 风格）/ 无记录不校验（不打扰） }
procedure TestCompareResumeExecContext;
var
  RecTxt, ReqTxt, Note: string;
  Eq: Boolean;
begin
  Eq := code888.runtime.env.CompareResumeExecContext('read-only', 'bwrap', 'read-only', 'bwrap',
    RecTxt, ReqTxt, Note);
  Check(Eq, 'identical context matches');
  CheckEqual('', Note, 'match yields no note');

  Eq := code888.runtime.env.CompareResumeExecContext('read-only', 'bwrap', 'workspace', 'none',
    RecTxt, ReqTxt, Note);
  Check(not Eq, 'drift detected');
  CheckTrue(Pos('sandbox_profile=read-only', RecTxt) > 0, 'rec text has profile');
  CheckTrue(Pos('sandbox_mode=bwrap', RecTxt) > 0, 'rec text has mode');
  CheckTrue(Pos('workspace', ReqTxt) > 0, 'req text has profile');
  CheckTrue(Pos('none', ReqTxt) > 0, 'req text has mode');
  CheckTrue(Note <> '', 'drift note present');
  CheckTrue(Pos('session', Note) > 0, 'note names session side');
  CheckTrue(Pos('migrated', Note) > 0, 'note names migration');

  Eq := code888.runtime.env.CompareResumeExecContext('', '', 'workspace', 'none',
    RecTxt, ReqTxt, Note);
  Check(Eq, 'no record → match (no validation)');
  CheckEqual('', Note, 'no record yields no note');
end;

{ M7×D19 刀 5：逻辑根装配——SetLogicalRoot 同时注入权限/工具上下文根；
  exec cwd 端到端：`pwd` 输出=逻辑根、相对路径文件在逻辑根内解析
  （此前生产装配恒空根=进程 cwd 隐含根） }
procedure TestLogicalRootAssembly;
var
  Home, TmpDir, FilePath: string;
  Sess: TSession;
  Rt: TRuntime;
  Specs: TToolSpecArray;
  PermCtx: TPermissionContext;
  Prov: TMultiTurnProvider;
  D1, D2: array of TStreamDelta;
  D: TStreamDelta;
  Msg: TMessage;
  ToolResults: TToolResultArray;
  OutPwd, OutCat: string;
begin
  ClearTools;
  CheckTrue(RegisterPhase3Tools, 'register phase 3');
  Specs := ListToolSpecs;

  TmpDir := TmpRoot('k5') + IntToStr(GetTickCount64);
  MkdirAll(TmpDir, PermDirDefault);
  FilePath := PathJoinN([TmpDir, 'marker.txt']);
  WriteFileText(FilePath, 'A content', PermDefault);

  Home := PathJoinN([GetTempDir, 'code888-k5-home-' + IntToStr(GetTickCount64 mod 1000000)]);
  Sess := TSession.Create('k5-sess', '/ws/k5');
  Rt := TRuntime.Create;
  try
    { 第一轮：两个 tool_use——Exec pwd / Exec cat marker.txt }
    SetLength(D1, 5);
    D := EmptyStreamDelta;
    D.Kind := sdkToolUseStart;
    D.ToolId := 'call_1';
    D.ToolName := TOOL_EXEC;
    D.ToolIndex := 0;
    D1[0] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkToolUseEnd;
    D.ToolId := 'call_1';
    D.ToolInput := TOwnedJson('{"command":"pwd"}');
    D1[1] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkToolUseStart;
    D.ToolId := 'call_2';
    D.ToolName := TOOL_EXEC;
    D.ToolIndex := 1;
    D1[2] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkToolUseEnd;
    D.ToolId := 'call_2';
    D.ToolInput := TOwnedJson('{"command":"cat marker.txt"}');
    D1[3] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkMessageEnd;
    D.FinishReason := frStop;
    D.Done := True;
    D1[4] := D;

    { 第二轮：assistant 收尾文本 }
    SetLength(D2, 2);
    D := EmptyStreamDelta;
    D.Kind := sdkTextDelta;
    D.Text := 'k5 done';
    D2[0] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkMessageEnd;
    D.FinishReason := frStop;
    D.Done := True;
    D2[1] := D;

    Prov := TMultiTurnProvider.Create(D1, D2);

    Rt.SetTools(Specs);
    Rt.BindSession(Sess, False);
    Rt.SetProvider(Prov);
    PermCtx := DefaultPermissionContext;
    PermCtx.Trusted := True;
    { exec 白名单（空表 fail-closed 全拒是产品语义，测试按真实装配放行命令） }
    SetLength(PermCtx.ExecAllowlist, 2);
    PermCtx.ExecAllowlist[0] := 'pwd';
    PermCtx.ExecAllowlist[1] := 'cat';
    Rt.Assembly.SetPermissionContext(PermCtx);
    { Exec 能力声明 NeedsConfirm=true；测试用默认放行回调 }
    S10ConfirmResult := True;
    Rt.Assembly.SetConfirmCallback(@S10ConfirmHandler);
    { 刀 5 装配 API：逻辑根单点注入（权限+工具两上下文） }
    Rt.Assembly.SetLogicalRoot(TmpDir);
    CheckEqual(TmpDir, Rt.Assembly.ToolLogicalRoot, 'logical root injected');

    Rt.Assembly.EnableSessionPersist(Home, EncodeWorkspaceKey('/ws/k5'));
    Rt.RunTurnText('run pwd and cat');

    { tool_result 消息（第 3 条）含两工具结果 }
    Msg := Sess.GetMessage(2);
    CheckEqual(Ord(mrTool), Ord(Msg.Role), 'msg 3 is tool role');
    ToolResults := CollectToolResults(Msg);
    CheckEqual(2, Length(ToolResults), '2 tool results');
    OutPwd := Trim(ToolResults[0].Text);
    OutCat := Trim(ToolResults[1].Text);
    CheckTrue((OutPwd = TmpDir) or (Pos(TmpDir, OutPwd) > 0) or (Pos(OutPwd, TmpDir) > 0)
      or (PathRealPath(OutPwd) = PathRealPath(TmpDir)), 'pwd ran in logical root: ' + OutPwd + ' vs ' + TmpDir);
    CheckEqual('A content', OutCat, 'relative path resolved in logical root');
  finally
    Rt.Free;
    Sess.Free;
    try
      RemoveAll(TmpDir);
      RemoveAll(Home);
    except
    end;
  end;
end;

{ M7×D19 刀 6：CanonicalRoot 符号链接防护——SetLogicalRoot 对 symlink 逻辑根
  realpath 填充 CanonicalRoot；相对路径双拼写均放行；「逻辑绝对路径」
  （link 下路径）canonical 拼写出根 → deny（旧纯 lexical 行为会放行） }
procedure TestCanonicalRootAssembly;
var
  RealDir, Link, Marker: string;
  Sess: TSession;
  Rt: TRuntime;
  Specs: TToolSpecArray;
  PermCtx: TPermissionContext;
  Prov: TMultiTurnProvider;
  D1, D2: array of TStreamDelta;
  D: TStreamDelta;
  Msg: TMessage;
  ToolResults: TToolResultArray;
begin
  ClearTools;
  CheckTrue(RegisterPhase3Tools, 'register phase 3');
  Specs := ListToolSpecs;

  RealDir := TmpRoot('k6-real') + IntToStr(GetTickCount64);
  Link := TmpRoot('k6-link') + IntToStr(GetTickCount64);
  MkdirAll(RealDir, PermDirDefault);
  Marker := PathJoinN([RealDir, 'marker.txt']);
  WriteFileText(Marker, 'K6 content', PermDefault);
  { 逻辑根 = symlink（link → real） }
  Symlink(RealDir, Link);

  Sess := TSession.Create('k6-sess', '/ws/k6');
  Rt := TRuntime.Create;
  try
    { 第一轮：两个 ReadFile——相对路径 + 逻辑绝对路径 }
    SetLength(D1, 5);
    D := EmptyStreamDelta;
    D.Kind := sdkToolUseStart;
    D.ToolId := 'call_1';
    D.ToolName := TOOL_READFILE;
    D.ToolIndex := 0;
    D1[0] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkToolUseEnd;
    D.ToolId := 'call_1';
    D.ToolInput := TOwnedJson('{"path":"marker.txt"}');
    D1[1] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkToolUseStart;
    D.ToolId := 'call_2';
    D.ToolName := TOOL_READFILE;
    D.ToolIndex := 1;
    D1[2] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkToolUseEnd;
    D.ToolId := 'call_2';
    D.ToolInput := TOwnedJson('{"path":"' + Link + '/marker.txt"}');
    D1[3] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkMessageEnd;
    D.FinishReason := frStop;
    D.Done := True;
    D1[4] := D;

    { 第二轮：收尾文本 }
    SetLength(D2, 2);
    D := EmptyStreamDelta;
    D.Kind := sdkTextDelta;
    D.Text := 'k6 done';
    D2[0] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkMessageEnd;
    D.FinishReason := frStop;
    D.Done := True;
    D2[1] := D;

    Prov := TMultiTurnProvider.Create(D1, D2);

    Rt.SetTools(Specs);
    Rt.BindSession(Sess, False);
    Rt.SetProvider(Prov);
    PermCtx := DefaultPermissionContext;
    PermCtx.Trusted := True;
    Rt.Assembly.SetPermissionContext(PermCtx);
    { 刀 6 装配 API：symlink 逻辑根 → CanonicalRoot = realpath 目标 }
    Rt.Assembly.SetLogicalRoot(Link);
    CheckEqual(Link, Rt.Assembly.ToolLogicalRoot, 'logical root = link path');
    CheckTrue(Rt.Assembly.PermissionCanonicalRoot <> '', 'canonical root filled');
    CheckEqual(PathRealPath(RealDir), Rt.Assembly.PermissionCanonicalRoot,
      'canonical root = realpath(link)');

    Rt.Assembly.EnableSessionPersist(
      TrackTempPath(PathJoinN([GetTempDir, 'code888-k6-home-' +
        IntToStr(GetTickCount64 mod 1000000)])),
      EncodeWorkspaceKey('/ws/k6'));
    Rt.RunTurnText('read marker via link');

    { tool_result 消息（第 3 条）含两工具结果 }
    Msg := Sess.GetMessage(2);
    CheckEqual(Ord(mrTool), Ord(Msg.Role), 'msg 3 is tool role');
    ToolResults := CollectToolResults(Msg);
    CheckEqual(2, Length(ToolResults), '2 tool results');
    { 相对路径：lexical+canonical 双拼写均在根内 → 放行 }
    CheckTrue(ToolResults[0].Ok, 'relative path read allowed');
    CheckEqual('K6 content', Trim(ToolResults[0].Text),
      'relative path content read via link');
    { 逻辑绝对路径：canonical 拼写出根 → deny（fail-closed） }
    CheckFalse(ToolResults[1].Ok, 'logical absolute path denied by canonical');
    CheckTrue(Pos('path outside', ToolResults[1].Error) > 0,
      'deny reason mentions path outside: ' + ToolResults[1].Error);
  finally
    Rt.Free;
    Sess.Free;
    try
      RemoveAll(RealDir);
      RemoveAll(Link);
    except
    end;
  end;
end;

{ S12: ApplyConfig tools.exec_timeout_ms → Exec 工具实际超时（端到端） }
procedure TestRuntimeExecTimeoutConfig;
var
  Sess: TSession;
  Rt: TRuntime;
  Prov: TMultiTurnProvider;
  Cfg: TConfig;
  Specs: array of TToolSpec;
  D1, D2: array of TStreamDelta;
  D: TStreamDelta;
  PermCtx: TPermissionContext;
  ToolCtx: TToolContext;
  CfgPath: string;
  Msg: TMessage;
  ToolResults: TToolResultArray;
begin
  ClearTools;
  CheckTrue(RegisterPhase3Tools, 'register phase 3');
  Specs := ListToolSpecs;

  { config：exec_timeout_ms=100 }
  CfgPath := PathJoinN([CfgBase(), 'exec-timeout.toml']);
  MkdirAll(PathDir(CfgPath), PermDirDefault);
  WriteFileText(CfgPath,
    '[tools]' + #10 +
    'exec_timeout_ms = 100' + #10, PermDefault);

  { 第一轮 Exec tool_use（sleep 2）；第二轮 text }
  SetLength(D1, 3);
  D := EmptyStreamDelta;
  D.Kind := sdkToolUseStart;
  D.ToolId := 'call_1';
  D.ToolName := TOOL_EXEC;
  D.ToolIndex := 0;
  D1[0] := D;
  D := EmptyStreamDelta;
  D.Kind := sdkToolUseEnd;
  D.ToolId := 'call_1';
  D.ToolInput := TOwnedJson('{"command":"sleep 2"}');
  D1[1] := D;
  D := EmptyStreamDelta;
  D.Kind := sdkMessageEnd;
  D.FinishReason := frToolCalls;
  D.Done := True;
  D1[2] := D;

  SetLength(D2, 2);
  D := EmptyStreamDelta;
  D.Kind := sdkTextDelta;
  D.Text := 'finished';
  D2[0] := D;
  D := EmptyStreamDelta;
  D.Kind := sdkMessageEnd;
  D.FinishReason := frStop;
  D.Done := True;
  D2[1] := D;

  Prov := TMultiTurnProvider.Create(D1, D2);

  Sess := TSession.Create('s12-exec-timeout');
  Rt := TRuntime.Create;
  try
    Cfg := TConfig.Create(CfgPath);
    try
      Rt.Assembly.ApplyConfig(Cfg);
    finally
      Cfg.Free;
    end;
    Rt.BindSession(Sess, False);
    Rt.SetProvider(Prov);
    Rt.SetTools(Specs);
    PermCtx := DefaultPermissionContext;
    PermCtx.LogicalRoot := '/tmp';
    PermCtx.Trusted := True;
    SetLength(PermCtx.ExecAllowlist, 1);
    PermCtx.ExecAllowlist[0] := 'sleep';
    Rt.Assembly.SetPermissionContext(PermCtx);
    { Exec 能力声明 NeedsConfirm=true；测试用默认放行回调 }
    S10ConfirmResult := True;
    Rt.Assembly.SetConfirmCallback(@S10ConfirmHandler);
    ToolCtx := Default(TToolContext);
    ToolCtx.LogicalRoot := '/tmp';
    Rt.Assembly.SetToolContext(ToolCtx);

    Rt.RunTurnText('run sleep');

    CheckEqual(2, Prov.CallCount, 'tool round + finish text');
    CheckEqual(4, Sess.MessageCount, '4 messages');
    Msg := Sess.GetMessage(2);
    CheckEqual(Ord(mrTool), Ord(Msg.Role), 'msg 3 is tool role');
    ToolResults := CollectToolResults(Msg);
    CheckEqual(1, Length(ToolResults), '1 tool result');
    CheckFalse(ToolResults[0].Ok, 'exec killed by timeout');
    CheckTrue(Pos('timed out', ToolResults[0].Error) > 0,
      'tool result mentions timeout: ' + ToolResults[0].Error);
  finally
    Rt.Free;
    Sess.Free;
  end;
end;

{ B65：turn 中途取消直达 Exec Kill（端到端）：sleep 15 跑在池线程，
  主线程 +200ms RequestCancel；spawn 前拒收/中途 Kill 两条取消路径都收敛
  为取消错，且 turn 中止（对照 opencode shell abort；断言与取消到达时序
  无关：取消早到走拒收、晚到走 Kill）。注：第二轮 provider 调用或已发出，
  但排空打断（B61 AAbortOnCancel 语义）→ 无文本落盘、无进一步工具执行。 }
type
  PExecCancelTask = ^TExecCancelTask;
  TExecCancelTask = record
    Rt: TRuntime;
    Done: IEvent;
  end;

procedure ExecCancelTurnProc(AData: Pointer);
var
  Task: PExecCancelTask;
begin
  Task := PExecCancelTask(AData);
  try
    Task^.Rt.RunTurnText('run sleep');
  except
    on E: ECore do
      { 取消路径不抛；若抛则 Done 仍置位避免测试挂死（M8 S14 同例） }
      ;
  end;
  Task^.Done.SetEvent;
end;

procedure TestRuntimeExecCancelMidRun;
var
  Sess: TSession;
  Rt: TRuntime;
  Prov: TMultiTurnProvider;
  Specs: array of TToolSpec;
  D1, D2: array of TStreamDelta;
  D: TStreamDelta;
  PermCtx: TPermissionContext;
  ToolCtx: TToolContext;
  Msg: TMessage;
  ToolResults: TToolResultArray;
  Task: TExecCancelTask;
  Pool: IThreadPool;
  Delay: IEvent;
  T0, T1: UInt64;
begin
  ClearTools;
  CheckTrue(RegisterPhase3Tools, 'register phase 3');
  Specs := ListToolSpecs;

  { 第一轮 Exec tool_use（sleep 15；取消后中止，第二轮 text 不应被消费） }
  SetLength(D1, 3);
  D := EmptyStreamDelta;
  D.Kind := sdkToolUseStart;
  D.ToolId := 'call_1';
  D.ToolName := TOOL_EXEC;
  D.ToolIndex := 0;
  D1[0] := D;
  D := EmptyStreamDelta;
  D.Kind := sdkToolUseEnd;
  D.ToolId := 'call_1';
  D.ToolInput := TOwnedJson('{"command":"sleep 15"}');
  D1[1] := D;
  D := EmptyStreamDelta;
  D.Kind := sdkMessageEnd;
  D.FinishReason := frToolCalls;
  D.Done := True;
  D1[2] := D;

  SetLength(D2, 2);
  D := EmptyStreamDelta;
  D.Kind := sdkTextDelta;
  D.Text := 'finished';
  D2[0] := D;
  D := EmptyStreamDelta;
  D.Kind := sdkMessageEnd;
  D.FinishReason := frStop;
  D.Done := True;
  D2[1] := D;

  Prov := TMultiTurnProvider.Create(D1, D2);

  Sess := TSession.Create('b65-exec-cancel');
  Rt := TRuntime.Create;
  try
    Rt.BindSession(Sess, False);
    Rt.SetProvider(Prov);
    Rt.SetTools(Specs);
    PermCtx := DefaultPermissionContext;
    PermCtx.LogicalRoot := '/tmp';
    PermCtx.Trusted := True;
    SetLength(PermCtx.ExecAllowlist, 1);
    PermCtx.ExecAllowlist[0] := 'sleep';
    Rt.Assembly.SetPermissionContext(PermCtx);
    { Exec 能力声明 NeedsConfirm=true；测试用默认放行回调（S12 同例） }
    S10ConfirmResult := True;
    Rt.Assembly.SetConfirmCallback(@S10ConfirmHandler);
    ToolCtx := Default(TToolContext);
    ToolCtx.LogicalRoot := '/tmp';
    Rt.Assembly.SetToolContext(ToolCtx);

    Pool := ThreadPool(1);
    Task.Rt := Rt;
    Task.Done := Event(True);
    Pool.SubmitDirect(@Task, @ExecCancelTurnProc);

    { +200ms 再取消：spawn 已发生走 Kill，未发生走 spawn 拒收 }
    Delay := Event(False);
    Delay.WaitTimeout(200 * Int64(1000000));
    T0 := GetTickCount64;
    Rt.RequestCancel;
    { Done 25s：变异红（接线被掐断）跑满 sleep 15，超时必须大于它，否则
      主线程先行释放 Rt，池线程回写悬垂（M2 实测 AV）。绿时约 1ms 即返。 }
    CheckTrue(Task.Done.WaitTimeout(25 * Int64(1000000000)), 'turn ended after cancel');
    T1 := GetTickCount64;
    CheckTrue(T1 - T0 < 5000, 'no 15s wait, ms=' + IntToStr(T1 - T0));

    { turn 中止：第二轮排空打断（调用已发出但无落盘），取消错落在
      tool_result，状态 Cancelled }
    CheckEqual(2, Prov.CallCount, 'rounds started (2nd drain aborted)');
    CheckEqual(3, Sess.MessageCount, '3 messages');
    Msg := Sess.GetMessage(2);
    CheckEqual(Ord(mrTool), Ord(Msg.Role), 'msg 3 is tool role');
    ToolResults := CollectToolResults(Msg);
    CheckEqual(1, Length(ToolResults), '1 tool result');
    CheckFalse(ToolResults[0].Ok, 'cancelled exec not ok');
    CheckTrue(Pos('cancel', ToolResults[0].Error) > 0,
      'tool result mentions cancel: ' + Copy(ToolResults[0].Error, 1, 120));
    CheckEqual('Cancelled', Rt.GetState.State, 'state Cancelled');
  finally
    Rt.Free;
    Sess.Free;
  end;
end;

{ B66：正常收尾的状态轨——工具段记 Observing、尾段记 Completing 后 Idle，
  全程无 Cancelled（turn.pas 序数与注释错位 +1 的回归网；Completing/Cancelled
  在事件流里必须可区分，对照 codex TurnComplete/TurnAborted 分事件）。 }
procedure TestRuntimeTurnCompletionStates;
var
  Sess: TSession;
  Rt: TRuntime;
  Prov: TMultiTurnProvider;
  Specs: array of TToolSpec;
  D1, D2: array of TStreamDelta;
  D: TStreamDelta;
  PermCtx: TPermissionContext;
  ToolCtx: TToolContext;
  Msg: TMessage;
  I, P, NCancel, NObserve: Integer;
  States, Pay, S: string;
  Ev: TEvent;
begin
  ClearTools;
  CheckTrue(RegisterPhase3Tools, 'register phase 3');
  Specs := ListToolSpecs;

  { 第一轮 Exec tool_use（sleep 0 即返）；第二轮 text 收尾 }
  SetLength(D1, 3);
  D := EmptyStreamDelta;
  D.Kind := sdkToolUseStart;
  D.ToolId := 'call_1';
  D.ToolName := TOOL_EXEC;
  D.ToolIndex := 0;
  D1[0] := D;
  D := EmptyStreamDelta;
  D.Kind := sdkToolUseEnd;
  D.ToolId := 'call_1';
  D.ToolInput := TOwnedJson('{"command":"sleep 0"}');
  D1[1] := D;
  D := EmptyStreamDelta;
  D.Kind := sdkMessageEnd;
  D.FinishReason := frToolCalls;
  D.Done := True;
  D1[2] := D;

  SetLength(D2, 2);
  D := EmptyStreamDelta;
  D.Kind := sdkTextDelta;
  D.Text := 'done';
  D2[0] := D;
  D := EmptyStreamDelta;
  D.Kind := sdkMessageEnd;
  D.FinishReason := frStop;
  D.Done := True;
  D2[1] := D;

  Prov := TMultiTurnProvider.Create(D1, D2);

  Sess := TSession.Create('b66-turn-states');
  Rt := TRuntime.Create;
  try
    Rt.BindSession(Sess, False);
    Rt.SetProvider(Prov);
    Rt.SetTools(Specs);
    PermCtx := DefaultPermissionContext;
    PermCtx.LogicalRoot := '/tmp';
    PermCtx.Trusted := True;
    SetLength(PermCtx.ExecAllowlist, 1);
    PermCtx.ExecAllowlist[0] := 'sleep';
    Rt.Assembly.SetPermissionContext(PermCtx);
    { Exec 能力声明 NeedsConfirm=true；测试用默认放行回调（S12 同例） }
    S10ConfirmResult := True;
    Rt.Assembly.SetConfirmCallback(@S10ConfirmHandler);
    ToolCtx := Default(TToolContext);
    ToolCtx.LogicalRoot := '/tmp';
    Rt.Assembly.SetToolContext(ToolCtx);

    Rt.RunTurnText('run sleep');

    CheckEqual('Idle', Rt.GetState.State, 'final state Idle');
    CheckEqual(4, Sess.MessageCount, '4 messages');
    Msg := Sess.GetMessage(2);
    CheckEqual(Ord(mrTool), Ord(Msg.Role), 'msg 3 is tool role');

    NCancel := 0; NObserve := 0; States := '';
    for I := 0 to Sess.EventCount - 1 do
    begin
      Ev := Sess.GetEvent(I);
      if Ev.Kind <> EK_SESSION_STATE then Continue;
      Pay := string(Ev.Payload);
      P := Pos('"state":"', Pay);
      if P = 0 then Continue;
      S := Copy(Pay, P + 9, 64);
      S := Copy(S, 1, Pos('"', S) - 1);
      States := States + S + '|';
      if S = 'Cancelled' then Inc(NCancel);
      if S = 'Observing' then Inc(NObserve);
    end;
    CheckEqual(0, NCancel, 'no spurious Cancelled, seq=' + Copy(States, 1, 200));
    CheckTrue(NObserve > 0, 'Observing recorded while tools run, seq=' + Copy(States, 1, 200));
    CheckTrue(Pos('Completing|Idle|', States) > 0,
      'tail is Completing then Idle, seq=' + Copy(States, 1, 200));
  finally
    Rt.Free;
    Sess.Free;
  end;
end;

{ S11: 调用侧 schema 校验——类型不符的输入不入 Invoke（runtime 集成）。
  用 WriteFile：path 在根内（permission 放行）+ content 类型错（schema 拦截） }
procedure TestRuntimeInvalidToolInput;
var
  Sess: TSession;
  Rt: TRuntime;
  Prov: TMultiTurnProvider;
  Specs: array of TToolSpec;
  D1, D2: array of TStreamDelta;
  D: TStreamDelta;
  PermCtx: TPermissionContext;
  ToolCtx: TToolContext;
  Msg: TMessage;
  ToolResults: TToolResultArray;
begin
  ClearTools;
  CheckTrue(RegisterPhase3Tools, 'register phase 3');
  Specs := ListToolSpecs;

  { 第一轮 WriteFile tool_use：content 是 number（schema 要求 string）→ 校验拦截 }
  SetLength(D1, 3);
  D := EmptyStreamDelta;
  D.Kind := sdkToolUseStart;
  D.ToolId := 'call_1';
  D.ToolName := TOOL_WRITEFILE;
  D.ToolIndex := 0;
  D1[0] := D;
  D := EmptyStreamDelta;
  D.Kind := sdkToolUseEnd;
  D.ToolId := 'call_1';
  D.ToolInput := TOwnedJson('{"path":"a.txt","content":123}');
  D1[1] := D;
  D := EmptyStreamDelta;
  D.Kind := sdkMessageEnd;
  D.FinishReason := frToolCalls;
  D.Done := True;
  D1[2] := D;

  SetLength(D2, 2);
  D := EmptyStreamDelta;
  D.Kind := sdkTextDelta;
  D.Text := 'ignored';
  D2[0] := D;
  D := EmptyStreamDelta;
  D.Kind := sdkMessageEnd;
  D.FinishReason := frStop;
  D.Done := True;
  D2[1] := D;

  Prov := TMultiTurnProvider.Create(D1, D2);

  Sess := TSession.Create('s11-bad-input');
  Rt := TRuntime.Create;
  try
    Rt.BindSession(Sess, False);
    Rt.SetProvider(Prov);
    Rt.SetTools(Specs);
    PermCtx := DefaultPermissionContext;
    PermCtx.LogicalRoot := '/tmp';
    PermCtx.Trusted := True;
    Rt.Assembly.SetPermissionContext(PermCtx);
    ToolCtx := Default(TToolContext);
    ToolCtx.LogicalRoot := '/tmp';
    Rt.Assembly.SetToolContext(ToolCtx);

    Rt.RunTurnText('write');

    CheckEqual(2, Prov.CallCount, 'tool round + finish text');
    CheckEqual(4, Sess.MessageCount, '4 messages');
    Msg := Sess.GetMessage(2);
    CheckEqual(Ord(mrTool), Ord(Msg.Role), 'msg 3 is tool role');
    ToolResults := CollectToolResults(Msg);
    CheckEqual(1, Length(ToolResults), '1 tool result');
    CheckFalse(ToolResults[0].Ok, 'invalid input rejected');
    CheckTrue(Pos('tool_input_invalid', ToolResults[0].Error) > 0,
      'tool result mentions schema violation: ' + ToolResults[0].Error);
  finally
    Rt.Free;
    Sess.Free;
  end;
end;

{ R924：模型给的参数原文不是合法 JSON 时必须 fail-closed（旧实现静默
  替换成 {} 再跑 schema——对无 required 的工具会以空参数进 Invoke，对
  有 required 的工具则谎报 missing required，掩盖真实原因）。
  用 ReadFile：schema 要求 path；参数 JSON 截断。 }
procedure TestRuntimeMalformedToolInput;
var
  Sess: TSession;
  Rt: TRuntime;
  Prov: TMultiTurnProvider;
  Specs: array of TToolSpec;
  D1, D2: array of TStreamDelta;
  D: TStreamDelta;
  PermCtx: TPermissionContext;
  ToolCtx: TToolContext;
  Msg: TMessage;
  ToolResults: TToolResultArray;
begin
  ClearTools;
  CheckTrue(RegisterPhase3Tools, 'register phase 3');
  Specs := ListToolSpecs;

  SetLength(D1, 3);
  D := EmptyStreamDelta;
  D.Kind := sdkToolUseStart;
  D.ToolId := 'call_bad_json';
  D.ToolName := TOOL_READFILE;
  D.ToolIndex := 0;
  D1[0] := D;
  D := EmptyStreamDelta;
  D.Kind := sdkToolUseEnd;
  D.ToolId := 'call_bad_json';
  D.ToolInput := TOwnedJson('{"path":');     { 截断的模型参数 }
  D1[1] := D;
  D := EmptyStreamDelta;
  D.Kind := sdkMessageEnd;
  D.FinishReason := frToolCalls;
  D.Done := True;
  D1[2] := D;

  SetLength(D2, 2);
  D := EmptyStreamDelta;
  D.Kind := sdkTextDelta;
  D.Text := 'recovered';
  D2[0] := D;
  D := EmptyStreamDelta;
  D.Kind := sdkMessageEnd;
  D.FinishReason := frStop;
  D.Done := True;
  D2[1] := D;

  Prov := TMultiTurnProvider.Create(D1, D2);

  Sess := TSession.Create('r924-bad-args');
  Rt := TRuntime.Create;
  try
    Rt.BindSession(Sess, False);
    Rt.SetProvider(Prov);
    Rt.SetTools(Specs);
    PermCtx := DefaultPermissionContext;
    PermCtx.LogicalRoot := '/tmp';
    PermCtx.Trusted := True;
    Rt.Assembly.SetPermissionContext(PermCtx);
    ToolCtx := Default(TToolContext);
    ToolCtx.LogicalRoot := '/tmp';
    Rt.Assembly.SetToolContext(ToolCtx);

    Rt.RunTurnText('read');

    CheckEqual(2, Prov.CallCount, 'tool round + finish text');
    Msg := Sess.GetMessage(2);
    CheckEqual(Ord(mrTool), Ord(Msg.Role), 'msg 3 is tool role');
    ToolResults := CollectToolResults(Msg);
    CheckEqual(1, Length(ToolResults), '1 tool result');
    CheckFalse(ToolResults[0].Ok, 'malformed args rejected');
    CheckTrue(Pos('not valid JSON', ToolResults[0].Error) > 0,
      'named parse error, not missing-required: ' + ToolResults[0].Error);
  finally
    Rt.Free;
    Sess.Free;
  end;
end;

{ R929：文本被输出上限截断（finish_reason=length）不是正常完成——部分正文
  保留入会话，但整轮必须具名失败，不能静默 Idle。真机旧行为：EXIT=0、状态
  Idle、无任何错误。 }
procedure TestR929LengthTruncatedTextFailsTurn;
var
  Sess: TSession;
  Rt: TRuntime;
  Prov: TMultiTurnProvider;
  Specs: array of TToolSpec;
  D1, D2: array of TStreamDelta;
  D: TStreamDelta;
  PermCtx: TPermissionContext;
  ToolCtx: TToolContext;
  Raised: Boolean;
  ErrText: string;
begin
  ClearTools;
  CheckTrue(RegisterPhase3Tools, 'register phase 3');
  Specs := ListToolSpecs;
  SetLength(D1, 2);
  D := EmptyStreamDelta;
  D.Kind := sdkTextDelta;
  D.Text := 'truncated partial answer';
  D1[0] := D;
  D := EmptyStreamDelta;
  D.Kind := sdkMessageEnd;
  D.FinishReason := frLength;
  D.Done := True;
  D1[1] := D;
  Prov := TMultiTurnProvider.Create(D1, D2);
  Sess := TSession.Create('r929-length-text');
  Rt := TRuntime.Create;
  try
    Rt.BindSession(Sess, False);
    Rt.SetProvider(Prov);
    Rt.SetTools(Specs);
    PermCtx := DefaultPermissionContext;
    PermCtx.LogicalRoot := '/tmp';
    PermCtx.Trusted := True;
    Rt.Assembly.SetPermissionContext(PermCtx);
    ToolCtx := Default(TToolContext);
    ToolCtx.LogicalRoot := '/tmp';
    Rt.Assembly.SetToolContext(ToolCtx);
    Raised := False;
    ErrText := '';
    try
      Rt.RunTurnText('answer');
    except
      on E: ERuntimeError do
      begin
        Raised := True;
        ErrText := E.Message;
      end;
    end;
    CheckTrue(Raised, 'length truncation fails the turn');
    CheckTrue(Pos('length', ErrText) > 0, 'named length error: ' + ErrText);
    CheckEqual('Failed', Rt.GetState.State, 'state Failed');
    CheckEqual(2, Sess.MessageCount, 'partial assistant kept (user + asst)');
    CheckEqual('truncated partial answer', Sess.GetMessage(1).Parts[0].Text,
      'partial text preserved');
    CheckEqual(1, Prov.CallCount, 'single inference');
  finally
    Rt.Free;
    Sess.Free;
  end;
end;

{ R927：内容过滤响应必须失败整轮且不落被过滤正文（真机旧行为：EXIT=0、
  原文打印、状态 Idle；带工具时还进审批）。 }
procedure TestR927ContentFilterFailsTurn;
var
  Sess: TSession;
  Rt: TRuntime;
  Prov: TMultiTurnProvider;
  Specs: array of TToolSpec;
  D1, D2: array of TStreamDelta;
  D: TStreamDelta;
  PermCtx: TPermissionContext;
  ToolCtx: TToolContext;
  Raised: Boolean;
  ErrText: string;
begin
  ClearTools;
  CheckTrue(RegisterPhase3Tools, 'register phase 3');
  Specs := ListToolSpecs;
  SetLength(D1, 2);
  D := EmptyStreamDelta;
  D.Kind := sdkTextDelta;
  D.Text := 'filtered text must not be recorded';
  D1[0] := D;
  D := EmptyStreamDelta;
  D.Kind := sdkMessageEnd;
  D.FinishReason := frContentFilter;
  D.Done := True;
  D1[1] := D;
  Prov := TMultiTurnProvider.Create(D1, D2);
  Sess := TSession.Create('r927-content-filter');
  Rt := TRuntime.Create;
  try
    Rt.BindSession(Sess, False);
    Rt.SetProvider(Prov);
    Rt.SetTools(Specs);
    PermCtx := DefaultPermissionContext;
    PermCtx.LogicalRoot := '/tmp';
    PermCtx.Trusted := True;
    Rt.Assembly.SetPermissionContext(PermCtx);
    ToolCtx := Default(TToolContext);
    ToolCtx.LogicalRoot := '/tmp';
    Rt.Assembly.SetToolContext(ToolCtx);
    Raised := False;
    ErrText := '';
    try
      Rt.RunTurnText('answer');
    except
      on E: ERuntimeError do
      begin
        Raised := True;
        ErrText := E.Message;
      end;
    end;
    CheckTrue(Raised, 'content filter fails the turn');
    CheckTrue(Pos('content_filter', ErrText) > 0,
      'named content_filter error: ' + ErrText);
    CheckEqual('Failed', Rt.GetState.State, 'state Failed');
    CheckEqual(1, Sess.MessageCount, 'filtered assistant not recorded');
    CheckEqual(1, Prov.CallCount, 'single inference');
  finally
    Rt.Free;
    Sess.Free;
  end;
end;

{ R925：流在 message_end 前截断（tool_use 未闭合）→ 合成带 InputError
  的调用，runtime 回工具错误，turn 继续（旧行为 FoldStreamDeltas 硬失败
  → ERuntimeError）。用 WriteFile：参数只到一半就遇 output limit。 }
procedure TestRuntimeIncompleteToolInput;
var
  Sess: TSession;
  Rt: TRuntime;
  Prov: TMultiTurnProvider;
  Specs: array of TToolSpec;
  D1, D2: array of TStreamDelta;
  D: TStreamDelta;
  PermCtx: TPermissionContext;
  ToolCtx: TToolContext;
  Msg: TMessage;
  ToolResults: TToolResultArray;
begin
  ClearTools;
  CheckTrue(RegisterPhase3Tools, 'register phase 3');
  Specs := ListToolSpecs;
  SetLength(D1, 2);
  D := EmptyStreamDelta;
  D.Kind := sdkToolUseStart;
  D.ToolId := 'call_trunc';
  D.ToolName := TOOL_WRITEFILE;
  D.ToolIndex := 0;
  D1[0] := D;
  D := EmptyStreamDelta;
  D.Kind := sdkMessageEnd;
  D.FinishReason := frLength;
  D.Done := True;
  D1[1] := D;
  SetLength(D2, 2);
  D := EmptyStreamDelta;
  D.Kind := sdkTextDelta;
  D.Text := 'recovered';
  D2[0] := D;
  D := EmptyStreamDelta;
  D.Kind := sdkMessageEnd;
  D.FinishReason := frStop;
  D.Done := True;
  D2[1] := D;
  Prov := TMultiTurnProvider.Create(D1, D2);
  Sess := TSession.Create('r925-incomplete');
  Rt := TRuntime.Create;
  try
    Rt.BindSession(Sess, False);
    Rt.SetProvider(Prov);
    Rt.SetTools(Specs);
    PermCtx := DefaultPermissionContext;
    PermCtx.LogicalRoot := '/tmp';
    PermCtx.Trusted := True;
    Rt.Assembly.SetPermissionContext(PermCtx);
    ToolCtx := Default(TToolContext);
    ToolCtx.LogicalRoot := '/tmp';
    Rt.Assembly.SetToolContext(ToolCtx);
    Rt.RunTurnText('write');
    CheckEqual(2, Prov.CallCount, 'turn recovered after truncated tool');
    Msg := Sess.GetMessage(2);
    ToolResults := CollectToolResults(Msg);
    CheckEqual(1, Length(ToolResults), '1 tool result');
    CheckFalse(ToolResults[0].Ok, 'truncated tool rejected');
    CheckTrue(Pos('tool_input_invalid', ToolResults[0].Error) > 0,
      'input error prefix: ' + ToolResults[0].Error);
    CheckTrue(Pos('output token limit', ToolResults[0].Error) > 0,
      'length reason: ' + ToolResults[0].Error);
  finally
    Rt.Free;
    Sess.Free;
  end;
end;

{ R924：坏参数必须在权限/审批门之前被拦下——Exec 声明 NeedsConfirm，
  旧时序会先弹人工确认再报 schema 错；坏参数根本不可能执行，不能浪费
  人工确认。断言确认回调零调用 + 工具错误具名。 }
procedure TestRuntimeMalformedToolInputNoConfirm;
var
  Sess: TSession;
  Rt: TRuntime;
  Prov: TMultiTurnProvider;
  Specs: array of TToolSpec;
  D1, D2: array of TStreamDelta;
  D: TStreamDelta;
  PermCtx: TPermissionContext;
  ToolCtx: TToolContext;
  Msg: TMessage;
  ToolResults: TToolResultArray;
begin
  ClearTools;
  CheckTrue(RegisterPhase3Tools, 'register phase 3');
  Specs := ListToolSpecs;
  SetLength(D1, 3);
  D := EmptyStreamDelta;
  D.Kind := sdkToolUseStart;
  D.ToolId := 'call_bad_exec';
  D.ToolName := TOOL_EXEC;
  D.ToolIndex := 0;
  D1[0] := D;
  D := EmptyStreamDelta;
  D.Kind := sdkToolUseEnd;
  D.ToolId := 'call_bad_exec';
  D.ToolInput := TOwnedJson('{"command":');
  D1[1] := D;
  D := EmptyStreamDelta;
  D.Kind := sdkMessageEnd;
  D.FinishReason := frToolCalls;
  D.Done := True;
  D1[2] := D;
  SetLength(D2, 2);
  D := EmptyStreamDelta;
  D.Kind := sdkTextDelta;
  D.Text := 'recovered';
  D2[0] := D;
  D := EmptyStreamDelta;
  D.Kind := sdkMessageEnd;
  D.FinishReason := frStop;
  D.Done := True;
  D2[1] := D;
  Prov := TMultiTurnProvider.Create(D1, D2);
  Sess := TSession.Create('r924-bad-exec');
  Rt := TRuntime.Create;
  try
    Rt.BindSession(Sess, False);
    Rt.SetProvider(Prov);
    Rt.SetTools(Specs);
    PermCtx := DefaultPermissionContext;
    PermCtx.LogicalRoot := '/tmp';
    PermCtx.Trusted := True;
    Rt.Assembly.SetPermissionContext(PermCtx);
    ToolCtx := Default(TToolContext);
    ToolCtx.LogicalRoot := '/tmp';
    Rt.Assembly.SetToolContext(ToolCtx);
    S10ConfirmCount := 0;
    S10ConfirmResult := True;
    Rt.Assembly.SetConfirmCallback(@S10ConfirmHandler);
    Rt.RunTurnText('run');
    CheckEqual(0, S10ConfirmCount,
      'malformed args must not reach approval gate');
    CheckEqual(2, Prov.CallCount, 'turn recovered after tool error');
    Msg := Sess.GetMessage(2);
    ToolResults := CollectToolResults(Msg);
    CheckEqual(1, Length(ToolResults), '1 tool result');
    CheckFalse(ToolResults[0].Ok, 'malformed exec rejected');
    CheckTrue(Pos('not valid JSON', ToolResults[0].Error) > 0,
      'named parse error: ' + ToolResults[0].Error);
  finally
    Rt.Free;
    Sess.Free;
  end;
end;

{ 缺省 config：setter 默认保持（默认 10 轮工具上限） }
procedure TestRuntimeApplyConfigDefaults;
var
  Sess: TSession;
  Rt: TRuntime;
  Prov: TRepeatProvider;
  Cfg: TConfig;
  Specs: array of TToolSpec;
  D1: array of TStreamDelta;
  D: TStreamDelta;
  PermCtx: TPermissionContext;
  ToolCtx: TToolContext;
  CfgPath: string;
begin
  ClearHookLog;
  ClearTools;
  CheckTrue(RegisterToolCap('hooks_probe', 'probe', TOwnedJson('{}'),
    pcRead, seNone, @HookProbeInvoke, DefaultToolCapabilities), 'register probe');

  CfgPath := PathJoinN([CfgBase(), 'rt_empty.toml']);
  WriteFileText(CfgPath,
    '[agent]' + #10 +
    'verbose = true' + #10, PermDefault);

  Sess := TSession.Create('m89-cfg2');
  Rt := TRuntime.Create;
  try
    Rt.BindSession(Sess, False);
    SetLength(Specs, 1);
    Specs[0] := MakeToolSpecCap('hooks_probe', 'probe', TOwnedJson('{}'),
      pcRead, seNone, teDirect, DefaultToolCapabilities);
    Rt.SetTools(Specs);
    Cfg := TConfig.Create(CfgPath);
    try
      Rt.Assembly.ApplyConfig(Cfg);
    finally
      Cfg.Free;
    end;

    SetLength(D1, 3);
    D := EmptyStreamDelta;
    D.Kind := sdkToolUseStart;
    D.ToolId := 'call_1';
    D.ToolName := 'hooks_probe';
    D.ToolIndex := 0;
    D1[0] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkToolUseEnd;
    D.ToolId := 'call_1';
    D.ToolInput := TOwnedJson('{"x":1}');
    D1[1] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkMessageEnd;
    D.FinishReason := frToolCalls;
    D.Done := True;
    D1[2] := D;

    Prov := TRepeatProvider.Create(D1);
    Rt.SetProvider(Prov);

    PermCtx := DefaultPermissionContext;
    PermCtx.LogicalRoot := '/tmp';
    PermCtx.Trusted := True;
    Rt.Assembly.SetPermissionContext(PermCtx);
    ToolCtx := Default(TToolContext);
    ToolCtx.LogicalRoot := '/tmp';
    Rt.Assembly.SetToolContext(ToolCtx);

    Rt.RunTurnText('probe');
    { 默认 max_rounds=10：工具执行 10 轮 }
    CheckEqual(10, ExecCount, 'default 10 tool rounds');
  finally
    Rt.Free;
    Sess.Free;
  end;
end;

procedure TestRuntimeQueueAdmitRunOrder;
var
  Sess: TSession;
  Rt: TRuntime;
  Msg: TMessage;
begin
  Sess := TSession.Create('m8-queue-order');
  Rt := TRuntime.Create;
  try
    Rt.SetProvider(TFakeProvider.Create('reply'));
    Rt.BindSession(Sess, False);

    CheckEqual(0, Rt.Queue.Count, 'queue empty initially');
    Rt.Queue.AdmitText('first');
    Rt.Queue.AdmitText('second');
    CheckEqual(2, Rt.Queue.Count, '2 admitted');

    CheckTrue(Rt.Queue.RunNext, 'run first');
    Msg := Sess.GetMessage(0);
    CheckEqual(Ord(mrUser), Ord(Msg.Role), 'msg0 user');
    CheckEqual('first', Msg.Parts[0].Text, 'msg0 is first');
    CheckEqual(1, Rt.Queue.Count, '1 remaining');

    CheckTrue(Rt.Queue.RunNext, 'run second');
    Msg := Sess.GetMessage(2);
    CheckEqual(Ord(mrUser), Ord(Msg.Role), 'msg2 user');
    CheckEqual('second', Msg.Parts[0].Text, 'msg2 is second');
    CheckEqual(0, Rt.Queue.Count, 'queue drained');

    CheckFalse(Rt.Queue.RunNext, 'no more queued');
  finally
    Rt.Free;
    Sess.Free;
  end;
end;

procedure TestRuntimeQueueEvents;
var
  Sess: TSession;
  Rt: TRuntime;
  I, Queued, Promoted: Integer;
  E: TEvent;
begin
  Sess := TSession.Create('m8-queue-events');
  Rt := TRuntime.Create;
  try
    Rt.SetProvider(TFakeProvider.Create('reply'));
    Rt.BindSession(Sess, False);
    Rt.Queue.AdmitText('one');
    Rt.Queue.AdmitText('two');
    Rt.Queue.RunNext;

    Queued := 0;
    Promoted := 0;
    for I := 0 to Sess.EventCount - 1 do
    begin
      E := Sess.GetEvent(I);
      if E.Kind = EK_USER_MESSAGE_QUEUED then
        Inc(Queued);
      if E.Kind = EK_USER_MESSAGE_PROMOTED then
        Inc(Promoted);
    end;
    CheckEqual(2, Queued, '2 queued events');
    CheckEqual(1, Promoted, '1 promoted event');
  finally
    Rt.Free;
    Sess.Free;
  end;
end;

procedure TestRuntimeQueueCancelPreserves;
var
  Sess: TSession;
  Rt: TRuntime;
begin
  Sess := TSession.Create('m8-queue-cancel');
  Rt := TRuntime.Create;
  try
    Rt.SetProvider(TFakeProvider.Create('reply'));
    Rt.BindSession(Sess, False);
    Rt.Queue.AdmitText('pending-a');
    Rt.Queue.AdmitText('pending-b');
    Rt.Cancel;
    CheckEqual(2, Rt.Queue.Count, 'cancel preserves queue');
    CheckTrue(Rt.Queue.RunNext, 'still runnable after cancel');
    CheckTrue(Rt.Queue.RunNext, 'second runnable after cancel');
    CheckEqual(0, Rt.Queue.Count, 'drained');
  finally
    Rt.Free;
    Sess.Free;
  end;
end;

procedure TestRuntimeQueueRestore;
var
  Sess: TSession;
  Rt1, Rt2: TRuntime;
  Msg: TMessage;
begin
  Sess := TSession.Create('m8-queue-restore');
  Rt1 := TRuntime.Create;
  Rt2 := TRuntime.Create;
  try
    Rt1.SetProvider(TFakeProvider.Create('reply'));
    Rt1.BindSession(Sess, False);
    Rt1.Queue.AdmitText('first');
    Rt1.Queue.AdmitText('second');
    Rt1.Queue.RunNext; { 跑掉 'first' }
    CheckEqual(1, Rt1.Queue.Count, 'one left before restore');

    { 新 runtime 绑定同一 session，从事件轨恢复队列 }
    Rt2.SetProvider(TFakeProvider.Create('reply'));
    Rt2.BindSession(Sess, False);
    CheckEqual(0, Rt2.Queue.Count, 'fresh runtime starts empty');
    Rt2.Queue.Restore;
    CheckEqual(1, Rt2.Queue.Count, 'restored 1 queued');
    CheckTrue(Rt2.Queue.RunNext, 'run restored');
    Msg := Sess.GetMessage(2);
    CheckEqual('second', Msg.Parts[0].Text, 'restored input is second');
  finally
    Rt2.Free;
    Rt1.Free;
    Sess.Free;
  end;
end;

procedure TestRuntimeQueueRunTurnCompat;
var
  Sess: TSession;
  Rt: TRuntime;
  Msg: TMessage;
begin
  Sess := TSession.Create('m8-queue-compat');
  Rt := TRuntime.Create;
  try
    Rt.SetProvider(TFakeProvider.Create('hello'));
    Rt.BindSession(Sess, False);
    Rt.RunTurnText('direct');
    CheckEqual(0, Rt.Queue.Count, 'queue empty after compat run');
    Msg := Sess.GetMessage(0);
    CheckEqual('direct', Msg.Parts[0].Text, 'direct text ran immediately');
    Msg := Sess.GetMessage(1);
    CheckEqual(Ord(mrAssistant), Ord(Msg.Role), 'assistant replied');
  finally
    Rt.Free;
    Sess.Free;
  end;
end;

procedure TestRuntimeBudgetWeighted;
var
  Sess: TSession;
  Rt: TRuntime;
begin
  Sess := TSession.Create('m8-budget-weighted');
  Rt := TRuntime.Create;
  try
    Rt.SetProvider(TFakeProvider.Create('reply')); { usage: in=1 out=5 → 加权 5×4+1=21 }
    Rt.BindSession(Sess, False);
    { 未设阈值：warning 不触发 }
    Sess.InitBudget(100, 0);
    Rt.RunTurnText('go');
    CheckEqual(Int64(79), Sess.BudgetRemainingTokens, 'weighted 21 deducted (4×out+1×in)');
  finally
    Rt.Free;
    Sess.Free;
  end;
end;

procedure TestRuntimeBudgetWarnEvent;
var
  Sess: TSession;
  Rt: TRuntime;
  I, Warn: Integer;
  E: TEvent;
begin
  Sess := TSession.Create('m8-budget-warn');
  Rt := TRuntime.Create;
  try
    Rt.SetProvider(TFakeProvider.Create('reply'));
    Rt.BindSession(Sess, False);
    Sess.InitBudget(30, 0);   { 加权 21 → 扣后 9 }
    Rt.Assembly.SetBudgetWarnThreshold(15); { 9 ≤ 15 → warning }
    Rt.RunTurnText('go');

    Warn := 0;
    for I := 0 to Sess.EventCount - 1 do
    begin
      E := Sess.GetEvent(I);
      if E.Kind = EK_BUDGET_WARNING then
        Inc(Warn);
    end;
    CheckEqual(1, Warn, 'budget_warning emitted');
    CheckEqual(Int64(9), Sess.BudgetRemainingTokens, 'remaining 9');
  finally
    Rt.Free;
    Sess.Free;
  end;
end;

procedure TestRuntimeBudgetWarnOnce;
var
  TmpDir: string;
  Sess: TSession;
  Rt: TRuntime;
  Prov: TRepeatProvider;
  ToolCtx: TToolContext;
  PermCtx: TPermissionContext;
  D1: TStreamDeltaArray;
  D: TStreamDelta;
  I, Warn: Integer;
  E: TEvent;
begin
  ClearTools;
  CheckTrue(RegisterPhase3Tools, 'register phase 3');

  TmpDir := TmpRoot('m8_bw') + IntToStr(GetTickCount64);
  MkdirAll(TmpDir, PermDirDefault);
  WriteFileText(PathJoinN([TmpDir, 'a.txt']), 'budget', PermDefault);

  Sess := TSession.Create('m8-budget-warn-once');
  Rt := TRuntime.Create;
  try
    Rt.SetTools(ListToolSpecs);
    Rt.BindSession(Sess, False);

    SetLength(D1, 3);
    D := EmptyStreamDelta;
    D.Kind := sdkToolUseStart;
    D.ToolId := 'call_1';
    D.ToolName := TOOL_READFILE;
    D.ToolIndex := 0;
    D1[0] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkToolUseEnd;
    D.ToolId := 'call_1';
    D.ToolInput := TOwnedJson('{"path":"a.txt"}');
    D1[1] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkMessageEnd;
    D.FinishReason := frToolCalls;
    D.HasUsage := True;
    D.Usage.InputTokens := 5;
    D.Usage.OutputTokens := 5;
    D.Usage.TotalTokens := 10;
    D.Done := True;
    D1[2] := D;

    Prov := TRepeatProvider.Create(D1);
    Rt.SetProvider(Prov);
    Rt.Assembly.SetMaxToolRounds(10);

    { 加权 25/轮：预算 200 → 轮5 后剩 75 ≤ 阈值 80 触发一次；此后不再发 }
    Sess.InitBudget(200, 0);
    Rt.Assembly.SetBudgetWarnThreshold(80);
    PermCtx := DefaultPermissionContext;
    PermCtx.LogicalRoot := TmpDir;
    PermCtx.Trusted := True;
    Rt.Assembly.SetPermissionContext(PermCtx);
    ToolCtx := Default(TToolContext);
    ToolCtx.LogicalRoot := TmpDir;
    Rt.Assembly.SetToolContext(ToolCtx);

    Rt.RunTurnText('read');

    Warn := 0;
    for I := 0 to Sess.EventCount - 1 do
    begin
      E := Sess.GetEvent(I);
      if E.Kind = EK_BUDGET_WARNING then
        Inc(Warn);
    end;
    CheckEqual(1, Warn, 'budget_warning once per turn');
    CheckTrue(Prov.CallCount >= 5, 'multiple infer rounds ran');
  finally
    Rt.Free;
    Sess.Free;
    ClearTools;
    try RemoveAll(TmpDir); except end;
  end;
end;

procedure TestRuntimeBudgetTokensExhausted;
var
  TmpDir: string;
  PermCtx: TPermissionContext;
  Sess: TSession;
  Rt: TRuntime;
  Prov: TRepeatProvider;
  ToolCtx: TToolContext;
  D1: TStreamDeltaArray;
  D: TStreamDelta;
  Msg: TMessage;
  ToolResults: TToolResultArray;
begin
  ClearTools;
  CheckTrue(RegisterPhase3Tools, 'register phase 3');

  TmpDir := TmpRoot('m8_bt') + IntToStr(GetTickCount64);
  MkdirAll(TmpDir, PermDirDefault);
  WriteFileText(PathJoinN([TmpDir, 'a.txt']), 'budget', PermDefault);

  Sess := TSession.Create('m8-budget-tokens');
  Rt := TRuntime.Create;
  try
    Rt.SetTools(ListToolSpecs);
    Rt.BindSession(Sess, False);

    { 每轮都返回 ReadFile tool_use；usage 每轮 10 tokens }
    SetLength(D1, 3);
    D := EmptyStreamDelta;
    D.Kind := sdkToolUseStart;
    D.ToolId := 'call_1';
    D.ToolName := TOOL_READFILE;
    D.ToolIndex := 0;
    D1[0] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkToolUseEnd;
    D.ToolId := 'call_1';
    D.ToolInput := TOwnedJson('{"path":"a.txt"}');
    D1[1] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkMessageEnd;
    D.FinishReason := frToolCalls;
    D.HasUsage := True;
    D.Usage.InputTokens := 5;
    D.Usage.OutputTokens := 5;
    D.Usage.TotalTokens := 10;
    D.Done := True;
    D1[2] := D;

    Prov := TRepeatProvider.Create(D1);
    Rt.SetProvider(Prov);
    Rt.Assembly.SetMaxToolRounds(5);

    { M8 ②: 加权扣减 input×1+output×4 = 5 + 5×4 = 25/轮。
      预算 45：第一轮剩 20（工具执行）；第二轮 re-infer 扣 25 超限停止 }
    Sess.InitBudget(45, 0);
    PermCtx := DefaultPermissionContext;
    PermCtx.LogicalRoot := TmpDir;
    PermCtx.Trusted := True;
    Rt.Assembly.SetPermissionContext(PermCtx);
    ToolCtx := Default(TToolContext);
    ToolCtx.LogicalRoot := TmpDir;
    Rt.Assembly.SetToolContext(ToolCtx);

    Rt.RunTurnText('read');

    { 第一轮 infer + 工具执行后 re-infer，第二轮超限后不再继续 }
    CheckEqual(2, Prov.CallCount, 'budget stop after 2nd infer');
    CheckEqual(Int64(20), Sess.BudgetRemainingTokens, 'remaining 20 tokens');
    CheckEqual('Idle', Rt.GetState.State, 'end Idle');

    { 第一轮工具仍执行了 }
    Msg := Sess.GetMessage(2);
    CheckEqual(Ord(mrTool), Ord(Msg.Role), 'msg 3 is tool role');
    ToolResults := CollectToolResults(Msg);
    CheckEqual(1, Length(ToolResults), '1 tool result');
    CheckTrue(ToolResults[0].Ok, 'tool result ok: ' + ToolResults[0].Error);
  finally
    Rt.Free;
    Sess.Free;
    ClearTools;
    try RemoveAll(TmpDir); except end;
  end;
end;

procedure TestRuntimeBudgetToolsExhausted;
var
  Sess: TSession;
  Rt: TRuntime;
  Prov: TRepeatProvider;
  ToolCtx: TToolContext;
  D1: TStreamDeltaArray;
  D: TStreamDelta;
begin
  ClearTools;
  CheckTrue(RegisterPhase3Tools, 'register phase 3');

  Sess := TSession.Create('m8-budget-tools');
  Rt := TRuntime.Create;
  try
    Rt.SetTools(ListToolSpecs);
    Rt.BindSession(Sess, False);

    SetLength(D1, 3);
    D := EmptyStreamDelta;
    D.Kind := sdkToolUseStart;
    D.ToolId := 'call_1';
    D.ToolName := TOOL_READFILE;
    D.ToolIndex := 0;
    D1[0] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkToolUseEnd;
    D.ToolId := 'call_1';
    D.ToolInput := TOwnedJson('{"path":"a.txt"}');
    D1[1] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkMessageEnd;
    D.FinishReason := frToolCalls;
    D.HasUsage := True;
    D.Usage.InputTokens := 1;
    D.Usage.OutputTokens := 1;
    D.Usage.TotalTokens := 2;
    D.Done := True;
    D1[2] := D;

    Prov := TRepeatProvider.Create(D1);
    Rt.SetProvider(Prov);
    Rt.Assembly.SetMaxToolRounds(5);

    { 工具预算：1 次调用，第一轮后耗尽 }
    Sess.InitBudget(0, 1);
    Rt.Assembly.SetPermissionContext(DefaultPermissionContext);
    ToolCtx := Default(TToolContext);
    Rt.Assembly.SetToolContext(ToolCtx);

    Rt.RunTurnText('read');

    { 第一轮工具扣掉 1 后工具预算耗尽 → 不再 re-infer }
    CheckEqual(1, Prov.CallCount, 'budget stop after 1 infer');
    CheckTrue(Sess.BudgetIsExhausted, 'tools budget exhausted');
    CheckEqual('Idle', Rt.GetState.State, 'end Idle');
  finally
    Rt.Free;
    Sess.Free;
    ClearTools;
  end;
end;

procedure TestRuntimeProviderErrorToFailed;
var
  Sess: TSession;
  Rt: TRuntime;
  Prov: TErrorProvider;
  Raised: Boolean;
  Ei: Integer;
  FoundFailed: Boolean;
begin
  Sess := TSession.Create('m8-provider-error');
  Rt := TRuntime.Create;
  Raised := False;
  try
    Rt.BindSession(Sess, False);
    Prov := TErrorProvider.Create;
    Rt.SetProvider(Prov);

    try
      Rt.RunTurnText('ping');
    except
      on E: ELLMError do
        Raised := True;
    end;

    CheckTrue(Raised, 'provider error propagates');
    CheckEqual('Failed', Rt.GetState.State, 'state Failed');

    { 事件流里有 session_state Failed }
    FoundFailed := False;
    for Ei := 0 to Sess.EventCount - 1 do
      if (Sess.GetEvent(Ei).Kind = EK_SESSION_STATE) and
         (Pos('Failed', string(Sess.GetEvent(Ei).Payload)) > 0) then
        FoundFailed := True;
    CheckTrue(FoundFailed, 'session_state Failed event');
  finally
    Rt.Free;
    Sess.Free;
  end;
end;

procedure TestTurnHostLacksTextSingleSource;
var
  S: string;
begin
  S := code888.runtime.turn.TurnHostLacksText('IBudgetHost');
  CheckEqual(S, code888.runtime.turn.TurnHostLacksText('IBudgetHost'),
    'host-lacks wrapper deterministic');
  CheckEqual('TTurnRunner: host lacks IBudgetHost', S, 'host-lacks word pinned');
  CheckEqual('TTurnRunner: host lacks ITeamHost',
    code888.runtime.turn.TurnHostLacksText('ITeamHost'), 'host-lacks tail leg same ring');
end;

{ P2-108：推理宿主缺席文面单源（纯面直测：纯函数确定 + 字面全串钉住；
  构造 SubHost 空守卫生产同调，改词即红）。 }
procedure TestTurnSubHostNilTextSingleSource;
var
  S: string;
begin
  S := code888.runtime.turn.TurnSubHostNilText;
  CheckEqual(S, code888.runtime.turn.TurnSubHostNilText,
    'subhost-nil wrapper deterministic');
  CheckEqual('TTurnRunner: host SubHost is nil', S, 'subhost-nil word pinned');
end;

procedure TestRuntimeStepLimit;
var
  Sess: TSession;
  Rt: TRuntime;
  Prov: TMultiTurnProvider;
  ToolCtx: TToolContext;
  D1, D2: array of TStreamDelta;
  D: TStreamDelta;
  Msg: TMessage;
  ToolResults: TToolResultArray;
  I: Integer;
begin
  ClearTools;
  CheckTrue(RegisterPhase3Tools, 'register phase 3');

  Sess := TSession.Create('m8-step-limit');
  Rt := TRuntime.Create;
  try
    Rt.SetTools(ListToolSpecs);
    Rt.BindSession(Sess, False);

    { 第一轮 ReadFile，第二轮仍 ReadFile（触发步数上限） }
    SetLength(D1, 3);
    D := EmptyStreamDelta;
    D.Kind := sdkToolUseStart;
    D.ToolId := 'call_1';
    D.ToolName := TOOL_READFILE;
    D.ToolIndex := 0;
    D1[0] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkToolUseEnd;
    D.ToolId := 'call_1';
    D.ToolInput := TOwnedJson('{"path":"a.txt"}');
    D1[1] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkMessageEnd;
    D.FinishReason := frToolCalls;
    D.Done := True;
    D1[2] := D;

    SetLength(D2, 3);
    D := EmptyStreamDelta;
    D.Kind := sdkToolUseStart;
    D.ToolId := 'call_2';
    D.ToolName := TOOL_READFILE;
    D.ToolIndex := 0;
    D2[0] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkToolUseEnd;
    D.ToolId := 'call_2';
    D.ToolInput := TOwnedJson('{"path":"b.txt"}');
    D2[1] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkMessageEnd;
    D.FinishReason := frToolCalls;
    D.Done := True;
    D2[2] := D;

    Prov := TMultiTurnProvider.Create(D1, D2);
    Rt.SetProvider(Prov);
    Rt.Assembly.SetMaxToolRounds(1);

    Rt.Assembly.SetPermissionContext(DefaultPermissionContext);
    ToolCtx := Default(TToolContext);
    Rt.Assembly.SetToolContext(ToolCtx);

    Rt.RunTurnText('read twice');

    { 第二轮 tool_calls 因步数上限未执行，回填错误；随后纯文本收尾推理（M8 ③） }
    CheckEqual(3, Prov.CallCount, 'provider called 3x (2 tool rounds + 1 text finish)');
    Msg := Sess.GetMessage(4);
    CheckEqual(Ord(mrTool), Ord(Msg.Role), 'msg 5 is tool role');
    ToolResults := CollectToolResults(Msg);
    CheckEqual(1, Length(ToolResults), '1 tool result');
    CheckFalse(ToolResults[0].Ok, 'step limit error');
    CheckTrue(Pos(code888.runtime.turn.kTurnStepLimitPrefix, ToolResults[0].Error) > 0, 'limit reason');
    { 收尾总结为纯文本（无 tool_use） }
    Msg := Sess.GetMessage(6);
    CheckEqual(Ord(mrAssistant), Ord(Msg.Role), 'msg 7 assistant finish');
    { turn_finished(reason=max_steps) 事件（M8 ③） }
    Msg := Sess.GetMessage(5);
    CheckEqual(Ord(mrSystem), Ord(Msg.Role), 'msg 6 is system finish directive');
    I := 0;
    while (I < Sess.EventCount) and (Sess.GetEvent(I).Kind <> EK_TURN_FINISHED) do
      Inc(I);
    CheckTrue(I < Sess.EventCount, 'turn_finished present');
    CheckTrue(Pos('max_steps', string(Sess.GetEvent(I).Payload)) > 0, 'max_steps reason');
    { 收尾推理即使模型文本带 tool_use 也不执行（无后续 tool 消息） }
    CheckEqual(7, Sess.MessageCount, 'no tool executed after text finish');
    CheckEqual('Idle', Rt.GetState.State, 'end Idle');
  finally
    Rt.Free;
    Sess.Free;
    ClearTools;
  end;
end;

{ ── M8 ③: doom-loop 检测 ─────────────────────────────────────────────────── }

procedure TestRuntimeDoomLoopAskStop;
var
  TmpDir: string;
  Sess: TSession;
  Rt: TRuntime;
  Prov: TRepeatProvider;
  ToolCtx: TToolContext;
  PermCtx: TPermissionContext;
  D1: TStreamDeltaArray;
  D: TStreamDelta;
  I: Integer;
begin
  ClearTools;
  CheckTrue(RegisterPhase3Tools, 'register phase 3');

  TmpDir := TmpRoot('m8_dl_stop') + IntToStr(GetTickCount64);
  MkdirAll(TmpDir, PermDirDefault);
  WriteFileText(PathJoinN([TmpDir, 'a.txt']), 'budget', PermDefault);

  Sess := TSession.Create('m8-doomloop-stop');
  Rt := TRuntime.Create;
  try
    Rt.SetTools(ListToolSpecs);
    Rt.BindSession(Sess, False);

    SetLength(D1, 3);
    D := EmptyStreamDelta;
    D.Kind := sdkToolUseStart;
    D.ToolId := 'call_1';
    D.ToolName := TOOL_READFILE;
    D.ToolIndex := 0;
    D1[0] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkToolUseEnd;
    D.ToolId := 'call_1';
    D.ToolInput := TOwnedJson('{"path":"a.txt"}');
    D1[1] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkMessageEnd;
    D.FinishReason := frToolCalls;
    D.Done := True;
    D1[2] := D;

    Prov := TRepeatProvider.Create(D1);
    Rt.SetProvider(Prov);
    Rt.Assembly.SetMaxToolRounds(10);
    { 连续 2 次同 tool+input → doom-loop 问询 }
    Rt.Assembly.SetDoomLoopThreshold(2);
    S10ConfirmCount := 0;
    S10ConfirmResult := False; { 拒绝 → 终止 }
    Rt.Assembly.SetConfirmCallback(@S10ConfirmHandler);

    PermCtx := DefaultPermissionContext;
    PermCtx.LogicalRoot := TmpDir;
    PermCtx.Trusted := True;
    Rt.Assembly.SetPermissionContext(PermCtx);
    ToolCtx := Default(TToolContext);
    ToolCtx.LogicalRoot := TmpDir;
    Rt.Assembly.SetToolContext(ToolCtx);

    Rt.RunTurnText('read');

    { 轮1 执行；轮2 触发 doom-loop 问询 → 拒绝终止，不再执行/再推理 }
    CheckEqual(2, Prov.CallCount, 'stopped after 2nd infer');
    CheckTrue(S10ConfirmCount >= 1, 'confirm asked');
    CheckEqual('__doom_loop__', S10LastToolName, 'doom-loop confirm key');
    I := 0;
    while (I < Sess.EventCount) and (Sess.GetEvent(I).Kind <> EK_TURN_FINISHED) do
      Inc(I);
    CheckTrue(I < Sess.EventCount, 'turn_finished present');
    CheckTrue(Pos('doom_loop', string(Sess.GetEvent(I).Payload)) > 0, 'doom_loop reason');
    CheckEqual('Idle', Rt.GetState.State, 'end Idle');
  finally
    Rt.Free;
    Sess.Free;
    ClearTools;
    try RemoveAll(TmpDir); except end;
  end;
end;

procedure TestRuntimeDoomLoopAskContinue;
var
  TmpDir: string;
  Sess: TSession;
  Rt: TRuntime;
  Prov: TMultiTurn3Provider;
  ToolCtx: TToolContext;
  PermCtx: TPermissionContext;
  D1, D2, D3: TStreamDeltaArray;
  D: TStreamDelta;
  I: Integer;
begin
  ClearTools;
  CheckTrue(RegisterPhase3Tools, 'register phase 3');

  TmpDir := TmpRoot('m8_dl_go') + IntToStr(GetTickCount64);
  MkdirAll(TmpDir, PermDirDefault);
  WriteFileText(PathJoinN([TmpDir, 'a.txt']), 'budget', PermDefault);

  Sess := TSession.Create('m8-doomloop-continue');
  Rt := TRuntime.Create;
  try
    Rt.SetTools(ListToolSpecs);
    Rt.BindSession(Sess, False);

    SetLength(D1, 3);
    D := EmptyStreamDelta;
    D.Kind := sdkToolUseStart;
    D.ToolId := 'call_1';
    D.ToolName := TOOL_READFILE;
    D.ToolIndex := 0;
    D1[0] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkToolUseEnd;
    D.ToolId := 'call_1';
    D.ToolInput := TOwnedJson('{"path":"a.txt"}');
    D1[1] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkMessageEnd;
    D.FinishReason := frToolCalls;
    D.Done := True;
    D1[2] := D;
    { 轮2 同 tool+input（触发 doom-loop 问询） }
    D2 := D1;
    { 轮3 纯文本结束 }
    SetLength(D3, 2);
    D := EmptyStreamDelta;
    D.Kind := sdkTextDelta;
    D.Text := 'done';
    D3[0] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkMessageEnd;
    D.FinishReason := frStop;
    D.Done := True;
    D3[1] := D;

    Prov := TMultiTurn3Provider.Create(D1, D2, D3);
    Rt.SetProvider(Prov);
    Rt.Assembly.SetMaxToolRounds(10);
    Rt.Assembly.SetDoomLoopThreshold(2);
    S10ConfirmCount := 0;
    S10ConfirmResult := True; { 批准 → 继续 }
    Rt.Assembly.SetConfirmCallback(@S10ConfirmHandler);

    PermCtx := DefaultPermissionContext;
    PermCtx.LogicalRoot := TmpDir;
    PermCtx.Trusted := True;
    Rt.Assembly.SetPermissionContext(PermCtx);
    ToolCtx := Default(TToolContext);
    ToolCtx.LogicalRoot := TmpDir;
    Rt.Assembly.SetToolContext(ToolCtx);

    Rt.RunTurnText('read');

    { 批准后继续执行：轮3 纯文本正常收尾（轮2 问询后非终结） }
    CheckEqual(3, Prov.CallCount, 'continued after approval');
    CheckTrue(S10ConfirmCount >= 1, 'confirm asked');
    for I := 0 to Sess.EventCount - 1 do
      CheckTrue(Sess.GetEvent(I).Kind <> EK_TURN_FINISHED, 'no turn_finished on continue');
    CheckEqual('Idle', Rt.GetState.State, 'end Idle');
  finally
    Rt.Free;
    Sess.Free;
    ClearTools;
    try RemoveAll(TmpDir); except end;
  end;
end;

procedure TestRuntimeDoomLoopNoCallbackStops;
var
  TmpDir: string;
  Sess: TSession;
  Rt: TRuntime;
  Prov: TRepeatProvider;
  ToolCtx: TToolContext;
  PermCtx: TPermissionContext;
  D1: TStreamDeltaArray;
  D: TStreamDelta;
  I: Integer;
begin
  ClearTools;
  CheckTrue(RegisterPhase3Tools, 'register phase 3');

  TmpDir := TmpRoot('m8_dl_none') + IntToStr(GetTickCount64);
  MkdirAll(TmpDir, PermDirDefault);
  WriteFileText(PathJoinN([TmpDir, 'a.txt']), 'budget', PermDefault);

  Sess := TSession.Create('m8-doomloop-none');
  Rt := TRuntime.Create;
  try
    Rt.SetTools(ListToolSpecs);
    Rt.BindSession(Sess, False);

    SetLength(D1, 3);
    D := EmptyStreamDelta;
    D.Kind := sdkToolUseStart;
    D.ToolId := 'call_1';
    D.ToolName := TOOL_READFILE;
    D.ToolIndex := 0;
    D1[0] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkToolUseEnd;
    D.ToolId := 'call_1';
    D.ToolInput := TOwnedJson('{"path":"a.txt"}');
    D1[1] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkMessageEnd;
    D.FinishReason := frToolCalls;
    D.Done := True;
    D1[2] := D;

    Prov := TRepeatProvider.Create(D1);
    Rt.SetProvider(Prov);
    Rt.Assembly.SetMaxToolRounds(10);
    Rt.Assembly.SetDoomLoopThreshold(2);
    { 无确认回调（headless）→ fail-closed 终止 }

    PermCtx := DefaultPermissionContext;
    PermCtx.LogicalRoot := TmpDir;
    PermCtx.Trusted := True;
    Rt.Assembly.SetPermissionContext(PermCtx);
    ToolCtx := Default(TToolContext);
    ToolCtx.LogicalRoot := TmpDir;
    Rt.Assembly.SetToolContext(ToolCtx);

    Rt.RunTurnText('read');

    CheckEqual(2, Prov.CallCount, 'headless doom-loop stops');
    I := 0;
    while (I < Sess.EventCount) and (Sess.GetEvent(I).Kind <> EK_TURN_FINISHED) do
      Inc(I);
    CheckTrue(I < Sess.EventCount, 'turn_finished present (no callback)');
    CheckTrue(Pos('doom_loop', string(Sess.GetEvent(I).Payload)) > 0, 'doom_loop reason');
    CheckEqual('Idle', Rt.GetState.State, 'end Idle');
  finally
    Rt.Free;
    Sess.Free;
    ClearTools;
    try RemoveAll(TmpDir); except end;
  end;
end;

{ ── M8 ④: 子代理控制面（薄句柄 + 弱注册表） ─────────────────────────────── }

procedure TestRuntimeSubagentRegistry;
var
  Sess: TSession;
  Rt: TRuntime;
  Prov: TMultiTurn3Provider;
  ToolCtx: TToolContext;
  PermCtx: TPermissionContext;
  D1, D2, D3: TStreamDeltaArray;
  D: TStreamDelta;
  H: code888.runtime.subagent.TSubagentHandle;
begin
  ClearTools;
  CheckTrue(RegisterPhase3Tools, 'register phase 3');

  Sess := TSession.Create('m8-sub-reg');
  Rt := TRuntime.Create;
  try
    Rt.SetTools(ListToolSpecs);
    Rt.BindSession(Sess, False);

    { 主 turn 触发 run_agent；子代理首轮纯文本结束；主 re-infer 纯文本 }
    SetLength(D1, 3);
    D := EmptyStreamDelta;
    D.Kind := sdkToolUseStart;
    D.ToolId := 'call_1';
    D.ToolName := TOOL_RUN_AGENT;
    D.ToolIndex := 0;
    D1[0] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkToolUseEnd;
    D.ToolId := 'call_1';
    D.ToolInput := TOwnedJson('{"prompt":"sub task"}');
    D1[1] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkMessageEnd;
    D.FinishReason := frToolCalls;
    D.Done := True;
    D1[2] := D;
    SetLength(D2, 2);
    D := EmptyStreamDelta;
    D.Kind := sdkTextDelta;
    D.Text := 'sub-reply';
    D2[0] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkMessageEnd;
    D.FinishReason := frStop;
    D.Done := True;
    D2[1] := D;
    D3 := D2;

    Prov := TMultiTurn3Provider.Create(D1, D2, D3);
    Rt.SetProvider(Prov);

    { run_agent 需确认（AgentCap.NeedsConfirm）→ 批准 }
    S32ConfirmCount := 0;
    S32ConfirmResult := True;
    Rt.Assembly.SetConfirmCallback(@S32ConfirmHandler);

    PermCtx := DefaultPermissionContext;
    PermCtx.Trusted := True;
    Rt.Assembly.SetPermissionContext(PermCtx);
    ToolCtx := Default(TToolContext);
    Rt.Assembly.SetToolContext(ToolCtx);

    Rt.RunTurnText('run sub');

    { 诊断：主 tool + 子代理 + 主收尾 }
    CheckEqual(3, Prov.CallCount, 'provider called 3 times');
    { 子代理句柄已登记（值语义注册表——不持引用） }
    CheckEqual(1, Rt.Subagents.Count, '1 subagent registered');
    H := Rt.Subagents.At(0);
    CheckTrue(H.Id <> '', 'handle id');
    CheckEqual('sub task', H.Prompt, 'handle prompt');
    CheckEqual(Ord(ssDone), Ord(H.State), 'handle done');
    CheckTrue(H.Ok, 'handle ok');
    CheckEqual('sub-reply', H.Output, 'handle output');
    CheckTrue(H.CreatedTs <> '', 'created ts');
    CheckTrue(H.DoneTs <> '', 'done ts');
  finally
    Rt.Free;
    Sess.Free;
    ClearTools;
  end;
end;

procedure TestRuntimeSubagentRegistryFail;
var
  Sess: TSession;
  Rt: TRuntime;
  Prov: TSubFailProvider;
  ToolCtx: TToolContext;
  PermCtx: TPermissionContext;
  D1, D3: TStreamDeltaArray;
  D: TStreamDelta;
  H: code888.runtime.subagent.TSubagentHandle;
begin
  ClearTools;
  CheckTrue(RegisterPhase3Tools, 'register phase 3');

  Sess := TSession.Create('m8-sub-reg-fail');
  Rt := TRuntime.Create;
  try
    Rt.SetTools(ListToolSpecs);
    Rt.BindSession(Sess, False);

    SetLength(D1, 3);
    D := EmptyStreamDelta;
    D.Kind := sdkToolUseStart;
    D.ToolId := 'call_1';
    D.ToolName := TOOL_RUN_AGENT;
    D.ToolIndex := 0;
    D1[0] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkToolUseEnd;
    D.ToolId := 'call_1';
    D.ToolInput := TOwnedJson('{"prompt":"sub task"}');
    D1[1] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkMessageEnd;
    D.FinishReason := frToolCalls;
    D.Done := True;
    D1[2] := D;
    SetLength(D3, 2);
    D := EmptyStreamDelta;
    D.Kind := sdkTextDelta;
    D.Text := 'done';
    D3[0] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkMessageEnd;
    D.FinishReason := frStop;
    D.Done := True;
    D3[1] := D;

    Prov := TSubFailProvider.Create(D1, D3);
    Rt.SetProvider(Prov);

    { run_agent 需确认 → 批准 }
    S32ConfirmCount := 0;
    S32ConfirmResult := True;
    Rt.Assembly.SetConfirmCallback(@S32ConfirmHandler);

    PermCtx := DefaultPermissionContext;
    PermCtx.Trusted := True;
    Rt.Assembly.SetPermissionContext(PermCtx);
    ToolCtx := Default(TToolContext);
    Rt.Assembly.SetToolContext(ToolCtx);

    Rt.RunTurnText('run sub');

    { 子代理推理错误 → 句柄 failed；主 turn 继续正常收尾 }
    CheckEqual(1, Rt.Subagents.Count, '1 subagent registered (fail)');
    H := Rt.Subagents.At(0);
    CheckEqual(Ord(ssFailed), Ord(H.State), 'handle failed');
    CheckFalse(H.Ok, 'handle not ok');
    CheckTrue(Pos('sub boom', H.Output) > 0, 'error text captured');
    CheckEqual('Idle', Rt.GetState.State, 'main turn idle');
  finally
    Rt.Free;
    Sess.Free;
    ClearTools;
  end;
end;

{ ── 刀 77: 子代理登记簿单源（code888.runtime.subagent）门测 ────────────── }

type
  { 确定性依赖源替身——Id 序号递增、时钟回放固定值 }
  TFakeSubSources = class
  public
    FSeq: Integer;
    FTs: string;
    function NextId(const APrefix: string): string;
    function Now: string;
  end;

function TFakeSubSources.NextId(const APrefix: string): string;
var
  N: string;
begin
  Inc(FSeq);
  Str(FSeq, N);
  Result := APrefix + '-' + N;
end;

function TFakeSubSources.Now: string;
begin
  Result := FTs;
end;

procedure TestK77RegistryLifecycle;
var
  Src: TFakeSubSources;
  Reg: TSubagentRegistry;
  H: TSubagentHandle;
begin
  Src := TFakeSubSources.Create;
  Reg := TSubagentRegistry.Create(@Src.NextId, @Src.Now);
  try
    CheckEqual(0, Reg.RegisterStart('{"prompt":"p1"}', 't0'), 'first index');
    CheckEqual(1, Reg.RegisterStart('not json', 't1'), 'second index');
    CheckEqual(2, Reg.RegisterStart('{"other":1}', 't2'), 'third index');
    CheckEqual(3, Reg.Count, 'count 3');

    { id 全部来自注入源、前缀 sa、序号递增 }
    H := Reg.HandleAt(0);
    CheckEqual('sa-1', H.Id, 'id from source');
    CheckEqual(Ord(ssRunning), Ord(H.State), 'start state');
    CheckEqual('t0', H.CreatedTs, 'created ts passed through');
    CheckEqual('p1', H.Prompt, 'prompt extracted');
    CheckEqual('', H.Output, 'output empty at start');
    CheckFalse(H.Ok, 'ok false at start');

    { 宽松提取：坏 JSON / 缺键 → prompt 空 }
    CheckEqual('', Reg.HandleAt(1).Prompt, 'bad json empty prompt');
    CheckEqual('', Reg.HandleAt(2).Prompt, 'missing key empty prompt');

    { 值拷贝语义：改局部副本不影响登记簿条目 }
    H := Reg.HandleAt(0);
    H.Prompt := 'mutated';
    CheckEqual('p1', Reg.HandleAt(0).Prompt, 'value copy isolation');
  finally
    Reg.Free;
    Src.Free;
  end;
end;

procedure TestK77RegistryEndStates;
var
  Src: TFakeSubSources;
  Reg: TSubagentRegistry;
begin
  Src := TFakeSubSources.Create;
  Reg := TSubagentRegistry.Create(@Src.NextId, @Src.Now);
  try
    Reg.RegisterStart('{}', 't0');
    Reg.RegisterStart('{}', 't0');
    Reg.RegisterStart('{}', 't0');

    Src.FTs := 'done-ts';
    Reg.RegisterEnd(0, 'out-ok', True, False);
    CheckEqual(Ord(ssDone), Ord(Reg.HandleAt(0).State), 'ok -> done');
    CheckTrue(Reg.HandleAt(0).Ok, 'ok flag set');
    CheckEqual('out-ok', Reg.HandleAt(0).Output, 'output stored');
    CheckEqual('done-ts', Reg.HandleAt(0).DoneTs, 'done ts from clock');

    Reg.RegisterEnd(1, '', False, False);
    CheckEqual(Ord(ssFailed), Ord(Reg.HandleAt(1).State), 'not ok -> failed');

    { cancel 优先于 ok }
    Reg.RegisterEnd(2, 'x', True, True);
    CheckEqual(Ord(ssCancelled), Ord(Reg.HandleAt(2).State), 'cancel wins');
  finally
    Reg.Free;
    Src.Free;
  end;
end;

procedure TestK77RegistryBoundsReset;
var
  Src: TFakeSubSources;
  Reg: TSubagentRegistry;
  H: TSubagentHandle;
begin
  Src := TFakeSubSources.Create;
  Reg := TSubagentRegistry.Create(@Src.NextId, @Src.Now);
  try
    { 越界终态更新：静默忽略且不追加条目 }
    Reg.RegisterEnd(-1, 'x', True, False);
    Reg.RegisterEnd(0, 'x', True, False);
    Reg.RegisterEnd(99, 'x', True, False);
    CheckEqual(0, Reg.Count, 'no entries after oob end');

    { 越界查询：返回空句柄 }
    H := Reg.HandleAt(-1);
    CheckEqual('', H.Id, 'oob handle empty id');
    H := Reg.HandleAt(3);
    CheckEqual('', H.Id, 'oob high handle empty id');

    CheckEqual(0, Reg.RegisterStart('{}', 't'), 'index starts fresh');
    CheckEqual(1, Reg.Count, 'one entry');
    Reg.Reset;
    CheckEqual(0, Reg.Count, 'reset clears');
    CheckEqual(0, Reg.RegisterStart('{"prompt":"again"}', 't2'), 'reuse after reset');
    CheckEqual('again', Reg.HandleAt(0).Prompt, 'fresh entry after reset');
  finally
    Reg.Free;
    Src.Free;
  end;
end;

{ ── K78：子代理编排簇端口级直测（刀 78 迁出 code888.runtime 后的看守；
   经 ISubagentHost 桩直驱编排函数，不经完整 runtime 装配） ──────────────── }

type
  { 取消令牌桩：永不取消；Wait 次数回写宿主计数 }
  TK78FakeToken = class(TInterfacedObject, ICancellationToken)
  private
    FWaits: PInteger;
  public
    constructor Create(AWaits: PInteger);
    function IsCancelled: Boolean;
    procedure ThrowIfCancelled;
    function WaitCancellation(const ATimeoutNs: Int64): Boolean;
  end;

  { 取消源桩：共享同一令牌 }
  TK78FakeSource = class(TInterfacedObject, ICancellationSource)
  private
    FToken: ICancellationToken;
  public
    constructor Create(AToken: ICancellationToken);
    function Token: ICancellationToken;
    procedure Cancel;
  end;

  { 宿主端口桩：脚本化 completion 队列 + 全端口调用计数 }
  TK78StubHost = class(TInterfacedObject, ISubagentHost)
  private
    FScript: array of ILLMCompletion;
    FScriptIdx: Integer;
    FCancelSrc: ICancellationSource;
    FCtxOut: TPermissionContext;
  public
    ChatCount: Integer;
    RetryEvents: Integer;
    Resumed: Integer;
    Waits: Integer;
    DeductCalls: Integer;
    DeductToolsSum: Integer;
    MaxRetriesOut: Integer;
    MaxRoundsOut: Integer;
    BackoffMsOut: Int64;
    ToolsOut: TToolSpecArray;
    LastSubTools: TToolSpecArray;
    BudgetExhaustedOut: Boolean;
    CancelPendingOut: Boolean;
    ConfirmAsks: Integer;
    constructor Create;
    destructor Destroy; override;
    procedure PushComp(const ADeltas: array of TStreamDelta);
    { ISubagentHost }
    function ChatComplete(const AMessages: TMessageArray;
      const ATools: TToolSpecArray): ILLMCompletion;
    procedure DrainObserved(const AComp: ILLMCompletion;
      out ADeltas: specialize TArray<TStreamDelta>;
      out AThinkMsList: TInt64Array);
    function ProviderMaxRetries: Integer;
    function ErrorRetryable(const E: ELLMError): Boolean;
    function RetryDelayMs(const E: ELLMError; AAttempt: Integer): Int64;
    function BackoffMs(AAttempt: Integer): Int64;
    function TurnCancel: ICancellationSource;
    function CancelPendingNow: Boolean;
    procedure StreamRetryEvent(const AReason: string;
      AAttempt, AMax: Integer; ADelayMs: Int64);
    procedure StreamResumed;
    function RestartCallback: TRuntimeRestartCallback;
    function NextMessageId: string;
    function BudgetExhausted: Boolean;
    function AllTools: TToolSpecArray;
    function DecisionContext(const ASpec: TToolSpec;
      const AInput: string): TPermissionContext;
    function AcquireToolCtx: TToolContext;
    function AcquireExecCtx: TExecCtx;
    function FireHook(AType: THookType; const AKind: string;
      const APayload: string): THookFireResult;
    function HasConfirmCallback: Boolean;
    function ConfirmAsk(const AName, AReason: string;
      out AApproved: Boolean; out AFeedback: string;
      out AAlways: Boolean): Boolean;
    function ApprovalCheck(const AKey: string;
      out AApproved: Boolean): Boolean;
    procedure ApprovePut(const AKey: string; AApproved: Boolean);
    function ApprovePutAlways(const AKey: string;
      AApproved: Boolean): Boolean;
    procedure AuditPlanDecision(const ACallId, AToolName: string;
      AApproved: Boolean; const AFeedback: string);
    function MaxToolRounds: Integer;
    procedure BudgetDeduct(ATokens, ATools: Int64);
    { T2 单源同公式：stub 无 budget，经 message_end 用量直算
      （output×4+input×1，M8②——与 TRuntimeBudget.WeightedTokens 同口径） }
    function WeightedTokens(
      const ADeltas: specialize TArray<TStreamDelta>): Int64;
  end;

constructor TK78FakeToken.Create(AWaits: PInteger);
begin
  inherited Create;
  FWaits := AWaits;
end;

function TK78FakeToken.IsCancelled: Boolean;
begin
  Result := False;
end;

procedure TK78FakeToken.ThrowIfCancelled;
begin
end;

function TK78FakeToken.WaitCancellation(const ATimeoutNs: Int64): Boolean;
begin
  if FWaits <> nil then
    Inc(FWaits^);
  Result := False;
end;

constructor TK78FakeSource.Create(AToken: ICancellationToken);
begin
  inherited Create;
  FToken := AToken;
end;

function TK78FakeSource.Token: ICancellationToken;
begin
  Result := FToken;
end;

procedure TK78FakeSource.Cancel;
begin
end;

constructor TK78StubHost.Create;
begin
  inherited Create;
  FScriptIdx := 0;
  ChatCount := 0;
  RetryEvents := 0;
  Waits := 0;
  DeductCalls := 0;
  ConfirmAsks := 0;
  DeductToolsSum := 0;
  MaxRetriesOut := 3;
  MaxRoundsOut := 5;
  BackoffMsOut := 1;
  BudgetExhaustedOut := False;
  CancelPendingOut := False;
  FCtxOut := DefaultPermissionContext;
  FCancelSrc := TK78FakeSource.Create(TK78FakeToken.Create(@Waits));
end;

destructor TK78StubHost.Destroy;
begin
  FCancelSrc := nil;
  inherited Destroy;
end;

procedure TK78StubHost.PushComp(const ADeltas: array of TStreamDelta);
var
  N: Integer;
begin
  N := Length(FScript);
  SetLength(FScript, N + 1);
  FScript[N] := TBufferedCompletion.Create(ADeltas);
end;

{ K78 重启通知计数——TRuntimeRestartCallback 是普通过程指针，
  经全局函数回写（呈现层回调形状与 runtime 侧一致） }
var
  K78RestartCount: Integer = 0;

procedure K78GlobalRestart;
begin
  Inc(K78RestartCount);
end;

function TK78StubHost.ChatComplete(const AMessages: TMessageArray;
  const ATools: TToolSpecArray): ILLMCompletion;
begin
  Inc(ChatCount);
  LastSubTools := Copy(ATools, 0, Length(ATools));
  if (FScriptIdx < 0) or (FScriptIdx > High(FScript)) then
    Exit(nil);
  Result := FScript[FScriptIdx];
  Inc(FScriptIdx);
end;

procedure TK78StubHost.DrainObserved(const AComp: ILLMCompletion;
  out ADeltas: specialize TArray<TStreamDelta>;
  out AThinkMsList: TInt64Array);
var
  D: TStreamDelta;
  N: Integer;
begin
  SetLength(ADeltas, 0);
  AThinkMsList := nil;
  N := 0;
  while AComp.NextDelta(D) do
  begin
    SetLength(ADeltas, N + 1);
    ADeltas[N] := D;
    Inc(N);
  end;
end;

function TK78StubHost.ProviderMaxRetries: Integer;
begin
  Result := MaxRetriesOut;
end;

function TK78StubHost.ErrorRetryable(const E: ELLMError): Boolean;
begin
  Result := True;
end;

function TK78StubHost.RetryDelayMs(const E: ELLMError;
  AAttempt: Integer): Int64;
begin
  Result := BackoffMsOut;
end;

function TK78StubHost.BackoffMs(AAttempt: Integer): Int64;
begin
  Result := BackoffMsOut;
end;

function TK78StubHost.TurnCancel: ICancellationSource;
begin
  Result := FCancelSrc;
end;

function TK78StubHost.CancelPendingNow: Boolean;
begin
  Result := CancelPendingOut;
end;

procedure TK78StubHost.StreamRetryEvent(const AReason: string;
  AAttempt, AMax: Integer; ADelayMs: Int64);
begin
  Inc(RetryEvents);
end;

procedure TK78StubHost.StreamResumed;
begin
  { K83：恢复信号计数（编排单源调用面看守） }
  Inc(Resumed);
end;

function TK78StubHost.RestartCallback: TRuntimeRestartCallback;
begin
  Result := @K78GlobalRestart;
end;

function TK78StubHost.NextMessageId: string;
begin
  Result := 'msg-k78-' + IntToStr(ChatCount);
end;

function TK78StubHost.BudgetExhausted: Boolean;
begin
  Result := BudgetExhaustedOut;
end;

function TK78StubHost.AllTools: TToolSpecArray;
begin
  Result := Copy(ToolsOut, 0, Length(ToolsOut));
end;

function TK78StubHost.DecisionContext(const ASpec: TToolSpec;
  const AInput: string): TPermissionContext;
begin
  Result := FCtxOut;
end;

function TK78StubHost.AcquireToolCtx: TToolContext;
begin
  Result := Default(TToolContext);
end;

function TK78StubHost.AcquireExecCtx: TExecCtx;
begin
  { L6 T2：stub 无 env，投影走 Resolve 缺省（生产经 TRuntimeSubagentHost 覆盖）。 }
  Result := ExecCtxFromToolCtx(Default(TToolContext));
end;

function TK78StubHost.FireHook(AType: THookType; const AKind: string;
  const APayload: string): THookFireResult;
begin
  Result := hfrContinue;
end;

function TK78StubHost.HasConfirmCallback: Boolean;
begin
  Result := False;
end;

function TK78StubHost.ConfirmAsk(const AName, AReason: string;
  out AApproved: Boolean; out AFeedback: string;
  out AAlways: Boolean): Boolean;
begin
  Inc(ConfirmAsks);
  AApproved := True;
  AFeedback := '';
  AAlways := False;
  Result := True;
end;

function TK78StubHost.ApprovalCheck(const AKey: string;
  out AApproved: Boolean): Boolean;
begin
  Result := False;
end;

procedure TK78StubHost.ApprovePut(const AKey: string; AApproved: Boolean);
begin
end;

function TK78StubHost.ApprovePutAlways(const AKey: string;
  AApproved: Boolean): Boolean;
begin
  Result := False;
end;

procedure TK78StubHost.AuditPlanDecision(const ACallId, AToolName: string;
  AApproved: Boolean; const AFeedback: string);
begin
end;

function TK78StubHost.MaxToolRounds: Integer;
begin
  Result := MaxRoundsOut;
end;

procedure TK78StubHost.BudgetDeduct(ATokens, ATools: Int64);
begin
  Inc(DeductCalls);
  DeductToolsSum := DeductToolsSum + ATools;
end;

function TK78StubHost.WeightedTokens(
  const ADeltas: specialize TArray<TStreamDelta>): Int64;
var
  I: Integer;
begin
  Result := 0;
  for I := 0 to High(ADeltas) do
    if (ADeltas[I].Kind = sdkMessageEnd) and ADeltas[I].HasUsage then
      Inc(Result, ADeltas[I].Usage.OutputTokens * 4 +
        ADeltas[I].Usage.InputTokens);
end;

{ R929：长度截断的文本子代理响应——父级拿工具错误，不把半截答案当完成。 }
function K78TruncatedTextDeltas: TStreamDeltaArray;
var
  D: TStreamDelta;
begin
  Result := nil;
  SetLength(Result, 2);
  D := EmptyStreamDelta;
  D.Kind := sdkTextDelta;
  D.Text := 'half an answer';
  Result[0] := D;
  D := EmptyStreamDelta;
  D.Kind := sdkMessageEnd;
  D.FinishReason := frLength;
  D.Done := True;
  Result[1] := D;
end;

{ K78 deltas 辅助：文本收尾 / 工具发起 / 确定性 Fold 失败 }
function K78TextDeltas(const ATxt: string): TStreamDeltaArray;
var
  D: TStreamDelta;
begin
  Result := nil;
  SetLength(Result, 2);
  D := EmptyStreamDelta;
  D.Kind := sdkTextDelta;
  D.Text := ATxt;
  Result[0] := D;
  D := EmptyStreamDelta;
  D.Kind := sdkMessageEnd;
  D.FinishReason := frStop;
  D.Done := True;
  Result[1] := D;
end;

function K78ToolUseDeltas(const AName, AInputJson: string): TStreamDeltaArray;
var
  D: TStreamDelta;
begin
  Result := nil;
  SetLength(Result, 3);
  D := EmptyStreamDelta;
  D.Kind := sdkToolUseStart;
  D.ToolId := 'call_k78';
  D.ToolName := AName;
  D.ToolIndex := 0;
  Result[0] := D;
  D := EmptyStreamDelta;
  D.Kind := sdkToolUseEnd;
  D.ToolId := 'call_k78';
  D.ToolInput := TOwnedJson(AInputJson);
  Result[1] := D;
  D := EmptyStreamDelta;
  D.Kind := sdkMessageEnd;
  D.FinishReason := frToolCalls;
  D.Done := True;
  Result[2] := D;
end;

function K78ContentFilterDeltas: TStreamDeltaArray;
var
  D: TStreamDelta;
begin
  Result := nil;
  SetLength(Result, 2);
  D := EmptyStreamDelta;
  D.Kind := sdkTextDelta;
  D.Text := 'filtered';
  Result[0] := D;
  D := EmptyStreamDelta;
  D.Kind := sdkMessageEnd;
  D.FinishReason := frContentFilter;
  D.Done := True;
  Result[1] := D;
end;

function K78MalformedDeltas: TStreamDeltaArray;
var
  D: TStreamDelta;
begin
  Result := nil;
  SetLength(Result, 1);
  D := EmptyStreamDelta;
  D.Kind := sdkError;
  D.ErrorCode := 'protocol_malformed';
  D.ErrorMessage := 'bad frame';
  Result[0] := D;
end;

{ K78①：首轮成功直通 soOk——单次推理、零重试事件、零重启通知 }
procedure TestK78ResilientFirstTryOk;
var
  H: TK78StubHost;
  Msgs: TMessageArray;
  Specs: TToolSpecArray;
  Asst: TMessage;
  Deltas: specialize TArray<TStreamDelta>;
  ThinkMs: TInt64Array;
  Err: string;
  RestartBase: Integer;
begin
  H := TK78StubHost.Create;
  try
    SetLength(Specs, 0);
    H.PushComp(K78TextDeltas('sub ok'));
    SetLength(Msgs, 1);
    Msgs[0] := MakeTextMessage('m0', mrUser, 'hi');
    RestartBase := K78RestartCount;
    CheckEqual(Ord(soOk), Ord(SubagentResilient(H, Msgs, Specs, Asst,
      Deltas, ThinkMs, Err)), 'first try ok');
    CheckEqual('sub ok', FirstTextOf([Asst]), 'assistant text folded');
    CheckEqual(1, H.ChatCount, 'one chat call');
    CheckEqual(0, H.RetryEvents, 'no retry events');
    CheckEqual(RestartBase, K78RestartCount, 'no restarts');
    CheckEqual('', Err, 'no error');
  finally
    H.Free;
  end;
end;

{ R929：子代理文本被长度截断 → soFoldError（父级不把半截答案当完成）。 }
procedure TestK78ResilientTruncatedText;
var
  H: TK78StubHost;
  Msgs: TMessageArray;
  Specs: TToolSpecArray;
  Asst: TMessage;
  Deltas: specialize TArray<TStreamDelta>;
  ThinkMs: TInt64Array;
  Err: string;
begin
  H := TK78StubHost.Create;
  try
    SetLength(Specs, 0);
    H.PushComp(K78TruncatedTextDeltas);
    SetLength(Msgs, 1);
    Msgs[0] := MakeTextMessage('m0', mrUser, 'hi');
    CheckEqual(Ord(soFoldError), Ord(SubagentResilient(H, Msgs, Specs, Asst,
      Deltas, ThinkMs, Err)), 'length truncation is not ok');
    CheckTrue(Pos('length', Err) > 0, 'named reason: ' + Err);
    CheckEqual(1, H.ChatCount, 'single chat call');
  finally
    H.Free;
  end;
end;

{ R927：子代理收到内容过滤同样不得当正常完成——soFoldError，父级拿
  工具错误而非继续执行被过滤响应里的工具调用。 }
procedure TestK78ResilientContentFilter;
var
  H: TK78StubHost;
  Msgs: TMessageArray;
  Specs: TToolSpecArray;
  Asst: TMessage;
  Deltas: specialize TArray<TStreamDelta>;
  ThinkMs: TInt64Array;
  Err: string;
begin
  H := TK78StubHost.Create;
  try
    SetLength(Specs, 0);
    H.PushComp(K78ContentFilterDeltas);
    SetLength(Msgs, 1);
    Msgs[0] := MakeTextMessage('m0', mrUser, 'hi');
    CheckEqual(Ord(soFoldError), Ord(SubagentResilient(H, Msgs, Specs, Asst,
      Deltas, ThinkMs, Err)), 'content filter is not ok');
    CheckTrue(Pos('content_filter', Err) > 0, 'named reason: ' + Err);
    CheckEqual(1, H.ChatCount, 'single chat call');
  finally
    H.Free;
  end;
end;

{ K78②：确定性 Fold 失败不重试——soFoldError 出口、恰好一次推理 }
procedure TestK78ResilientFoldErrorNoRetry;
var
  H: TK78StubHost;
  Msgs: TMessageArray;
  Specs: TToolSpecArray;
  Asst: TMessage;
  Deltas: specialize TArray<TStreamDelta>;
  ThinkMs: TInt64Array;
  Err: string;
begin
  H := TK78StubHost.Create;
  try
    SetLength(Specs, 0);
    H.PushComp(K78MalformedDeltas);
    SetLength(Msgs, 1);
    Msgs[0] := MakeTextMessage('m0', mrUser, 'hi');
    CheckEqual(Ord(soFoldError), Ord(SubagentResilient(H, Msgs, Specs, Asst,
      Deltas, ThinkMs, Err)), 'fold error exit');
    CheckEqual(1, H.ChatCount, 'malformed not retried');
    CheckContains(Err, 'bad frame');
    CheckEqual(0, H.RetryEvents, 'no retry events on fold error');
  finally
    H.Free;
  end;
end;

{ K78③：流中断预算内重启——broken→ok 收敛 soOk，事件/通知/退避各一次 }
procedure TestK78ResilientTransportRetryThenOk;
var
  H: TK78StubHost;
  Msgs: TMessageArray;
  Specs: TToolSpecArray;
  Asst: TMessage;
  Deltas: specialize TArray<TStreamDelta>;
  ThinkMs: TInt64Array;
  Err: string;
  RestartBase: Integer;
begin
  H := TK78StubHost.Create;
  try
    SetLength(Specs, 0);
    H.PushComp(StreamBrokenDeltas);
    H.PushComp(K78TextDeltas('recovered'));
    SetLength(Msgs, 1);
    Msgs[0] := MakeTextMessage('m0', mrUser, 'hi');
    RestartBase := K78RestartCount;
    CheckEqual(Ord(soOk), Ord(SubagentResilient(H, Msgs, Specs, Asst,
      Deltas, ThinkMs, Err)), 'retry converges ok');
    CheckEqual(2, H.ChatCount, 'two chat calls');
    CheckEqual(1, H.RetryEvents, 'one stream retry event');
    CheckEqual(RestartBase + 1, K78RestartCount, 'one restart notify');
    CheckEqual(1, H.Waits, 'one backoff wait');
  finally
    H.Free;
  end;
end;

{ K78④：无工具轮文本完成——结果聚合与占位串两态 }
procedure TestK78RunTextNoToolsPlaceholder;
var
  H: TK78StubHost;
  OutTxt: string;
  OkFlag: Boolean;
begin
  H := TK78StubHost.Create;
  try
    { 有文本：聚合最终 assistant 文本 }
    H.PushComp(K78TextDeltas('final report'));
    CheckTrue(RunSubagentText(H, '{"prompt":"do it"}', OutTxt, OkFlag),
      'completed not cancelled');
    CheckTrue(OkFlag, 'ok flag set');
    CheckEqual('final report', OutTxt, 'text aggregated');

    { 无文本：占位串兜底 }
    H.PushComp(K78TextDeltas(''));
    CheckTrue(RunSubagentText(H, '{"prompt":"do it"}', OutTxt, OkFlag),
      'second run completes');
    CheckEqual('(subagent completed)', OutTxt, 'placeholder for empty text');
  finally
    H.Free;
  end;
end;

{ B128：plan 审批审计载荷直测（主 turn/子代理双消费单源；字段漂移即审计失联）。
  解析断言防键序/转义偶合。 }
procedure TestPlanAuditPayloadShapes;
var
  Doc: IJsonDocument;
begin
  CheckTrue(TryJsonParse(PlanAuditPayload('c1', 'plan', '', True), Doc),
    'approved parses');
  CheckEqual('c1', Doc.Root.ObjectGet('call_id').AsStr.ToString, 'call_id kept');
  CheckEqual('plan', Doc.Root.ObjectGet('tool').AsStr.ToString, 'tool kept');
  CheckFalse(Doc.Root.ObjectGet('feedback').IsValid, 'approved omits feedback');

  CheckTrue(TryJsonParse(PlanAuditPayload('c2', 'plan', 'too vague', False), Doc),
    'denied parses');
  CheckEqual('c2', Doc.Root.ObjectGet('call_id').AsStr.ToString, 'denied call_id');
  CheckEqual('too vague', Doc.Root.ObjectGet('feedback').AsStr.ToString,
    'denied feedback verbatim');
end;

{ F-16（core 6b713a7997 接口加法）：可判别注销的行为门测。
  `TryRemoveOnCancel` 必须报告「是否真的摘到」——注册过的回调 True，
  再删（或从未注册）False；且被摘掉的回调绝不再触发。 }
var
  GF16Hits: Integer;

procedure F16Callback(AContext: Pointer);
begin
  Inc(GF16Hits);
end;

{ B128：turn 取消异步视图工厂直测（B117 语义：nil 源/空令牌 → nil，
  旧空语义不变；非空给视图且初始未取消）。 }
procedure TestAsyncTurnCancelLegs;
var
  Src: ICancellationSource;
  Tok: IAsyncCancellationToken;
  Waits: Integer;
  FakeTok: TK78FakeToken;
begin
  CheckTrue(AsyncTurnCancel(nil) = nil, 'nil source -> nil token');
  Src := TK78FakeSource.Create(nil);
  CheckTrue(AsyncTurnCancel(Src) = nil, 'nil inner token -> nil');
  Waits := 0;
  FakeTok := TK78FakeToken.Create(@Waits);
  Src := TK78FakeSource.Create(FakeTok);
  Tok := AsyncTurnCancel(Src);
  CheckTrue(Tok <> nil, 'live token -> view');
  CheckFalse(Tok.IsCancelled, 'view not cancelled initially');
  { F-16：可判别注销（core 契约加法，两个实现者都必须满足）。 }
  GF16Hits := 0;
  CheckFalse(Tok.TryRemoveOnCancel(@F16Callback, nil),
    'nothing registered -> False');
  Tok.OnCancel(@F16Callback, nil);
  CheckTrue(Tok.TryRemoveOnCancel(@F16Callback, nil),
    'registered callback -> True');
  CheckFalse(Tok.TryRemoveOnCancel(@F16Callback, nil),
    'already removed -> False');
  CheckEqual(0, GF16Hits, 'removed callback never fires');
end;

{ K78⑤：预算闸门前置——耗尽即拒，零推理 }
procedure TestK78RunTextBudgetGate;
var
  H: TK78StubHost;
  OutTxt: string;
  OkFlag: Boolean;
begin
  H := TK78StubHost.Create;
  try
    H.BudgetExhaustedOut := True;
    CheckTrue(RunSubagentText(H, '{"prompt":"x"}', OutTxt, OkFlag),
      'budget gate is a completed failure');
    CheckFalse(OkFlag, 'not ok at budget gate');
    { P2-94：预算耗尽文面与生产同环（subagent 叶常量；改词即红）。 }
    CheckEqual(code888.runtime.subagent.kSubagentBudgetExhausted, OutTxt, 'budget reason');
    CheckEqual(0, H.ChatCount, 'no inference at budget gate');
  finally
    H.Free;
  end;
end;

{ K78⑥：工具循环接线——未知工具裁决拒绝回填后第二轮收尾；
   子代理可见工具剔除 run_agent；轮末预算扣减计入 }
procedure TestK78RunTextUnknownToolLoop;
var
  H: TK78StubHost;
  OutTxt: string;
  OkFlag: Boolean;
  I: Integer;
  HasRunAgent: Boolean;
begin
  H := TK78StubHost.Create;
  try
    SetLength(H.ToolsOut, 2);
    H.ToolsOut[0].Name := TOOL_RUN_AGENT;
    H.ToolsOut[1].Name := 'read_file';
    H.PushComp(K78ToolUseDeltas('no_such_tool', '{}'));
    H.PushComp(K78TextDeltas('loop done'));
    CheckTrue(RunSubagentText(H, '{"prompt":"use tools"}', OutTxt, OkFlag),
      'tool loop completes');
    CheckTrue(OkFlag, 'tool loop ok');
    CheckEqual('loop done', OutTxt, 'final text after loop');
    CheckEqual(2, H.ChatCount, 'two rounds');
    { T2 推理计费：首轮推理 + 工具轮 + 循环底推理各一次 BudgetDeduct
      （本例 deltas 无 usage，token 零但调用仍过 BudgetDeduct） }
    CheckEqual(3, H.DeductCalls, 'budget deducted per inference + tool round');
    CheckEqual(1, H.DeductToolsSum, 'one call deducted');
    HasRunAgent := False;
    for I := 0 to High(H.LastSubTools) do
      if H.LastSubTools[I].Name = TOOL_RUN_AGENT then
        HasRunAgent := True;
    CheckFalse(HasRunAgent, 'run_agent stripped from sub tools');
    CheckEqual(1, Length(H.LastSubTools), 'visible tools passed through');
  finally
    H.Free;
  end;
end;

{ ── K79：hook payload builders 单源直测（刀 79 自 runtime 迁入 code888.hooks；
   经 JSON 回读断言字段契约，对内嵌引号转义免疫） ────────────────────────── }

procedure TestK79HookPayloadToolBuilders;
var
  Doc: IJsonDocument;
  Res: TToolResult;
begin
  { tool_use：tool + input（input 为字符串值，内嵌引号须原样往返） }
  CheckTrue(TryJsonParse(HookPayloadToolUse('read_file', '{"path":"a"}'), Doc)
    and Assigned(Doc), 'tool_use payload parses');
  CheckEqual('read_file', Doc.Root.ObjectGet('tool').AsStr.ToString,
    'tool_use field tool');
  CheckEqual('{"path":"a"}', Doc.Root.ObjectGet('input').AsStr.ToString,
    'tool_use field input roundtrip');

  { tool_result 成功态：tool + ok + error }
  Res := Default(TToolResult);
  Res.Ok := True;
  Res.Error := '';
  CheckTrue(TryJsonParse(HookPayloadToolResult('exec', Res), Doc)
    and Assigned(Doc), 'tool_result payload parses');
  CheckEqual('exec', Doc.Root.ObjectGet('tool').AsStr.ToString,
    'tool_result field tool');
  CheckTrue(Doc.Root.ObjectGet('ok').AsBool, 'tool_result ok true');
  CheckEqual('', Doc.Root.ObjectGet('error').AsStr.ToString,
    'tool_result error empty');

  { tool_result 失败态 }
  Res := Default(TToolResult);
  Res.Ok := False;
  Res.Error := 'boom';
  CheckTrue(TryJsonParse(HookPayloadToolResult('exec', Res), Doc)
    and Assigned(Doc), 'failed tool_result parses');
  CheckFalse(Doc.Root.ObjectGet('ok').AsBool, 'tool_result ok false');
  CheckEqual('boom', Doc.Root.ObjectGet('error').AsStr.ToString,
    'tool_result error text');
end;

procedure TestK79HookPayloadSessionBudget;
var
  Doc: IJsonDocument;
begin
  { session_start/session_end 共用壳段：session_id }
  CheckTrue(TryJsonParse(HookPayloadSessionId('s-1'), Doc) and Assigned(Doc),
    'session payload parses');
  CheckEqual('s-1', Doc.Root.ObjectGet('session_id').AsStr.ToString,
    'session_id roundtrip');

  { budget_exhausted：reason }
  CheckTrue(TryJsonParse(HookPayloadBudgetExhausted('tokens gone'), Doc)
    and Assigned(Doc), 'budget payload parses');
  CheckEqual('tokens gone', Doc.Root.ObjectGet('reason').AsStr.ToString,
    'reason roundtrip');
end;

{ ── K80：输入队列簇单源直测（刀 80 自 runtime 迁入 code888.runtime.queue；
   TInputQueue 纯簿记 + RebuildQueuedInputs 纯重建，零注入确定性门测） ───── }

procedure TestK80QueueBookkeeping;
var
  Q: TInputQueue;
  It, Head: TQueuedInput;
begin
  Q := TInputQueue.Create;
  try
    CheckEqual(0, Q.Count, 'fresh queue empty');
    CheckFalse(Q.DequeueHead(Head), 'dequeue empty false');

    It := Default(TQueuedInput);
    It.QueueId := 'q-1';
    It.Text := 'first';
    Q.Enqueue(It);
    It := Default(TQueuedInput);
    It.QueueId := 'q-2';
    It.Text := 'second';
    Q.Enqueue(It);
    CheckEqual(2, Q.Count, 'two enqueued');

    { FIFO：队首先出；值语义拷贝 }
    CheckTrue(Q.DequeueHead(Head), 'first dequeue ok');
    CheckEqual('q-1', Head.QueueId, 'FIFO head order');
    CheckEqual(1, Q.Count, 'one left after dequeue');
    { 出队条目为值拷贝——容器后续变动不影响已取出的副本 }
    CheckEqual('first', Head.Text, 'dequeued copy retained');

    Q.Clear;
    CheckEqual(0, Q.Count, 'clear empties');
    { out 契约确定化：空队列路径也初始化 AItem（不残留旧值） }
    CheckFalse(Q.DequeueHead(Head), 'empty after clear');
    CheckEqual('', Head.QueueId, 'empty dequeue resets item');
  finally
    Q.Free;
  end;
end;

procedure TestK80RebuildFromEvents;
var
  Evs: array of TEvent;
  OutItems: specialize TArray<TQueuedInput>;
  DeepMsg: TMessage;
  B: IJsonBuilder;
  I: Integer;
begin
  { 事件轨脚本：queued a → queued b → promoted b（跑掉）→ queued c →
    queued d（msg 通道，JsonBuilder 组装与生产路径同源——内嵌引号转义）→
    坏 JSON 跳过 }
  SetLength(Evs, 6);
  Evs[0] := MakeEvent('e0', 't', 'runtime', EK_USER_MESSAGE_QUEUED,
    TOwnedJson('{"id":"qa","text":"a"}'));
  Evs[1] := MakeEvent('e1', 't', 'runtime', EK_USER_MESSAGE_QUEUED,
    TOwnedJson('{"id":"qb","text":"b"}'));
  Evs[2] := MakeEvent('e2', 't', 'runtime', EK_USER_MESSAGE_PROMOTED,
    TOwnedJson('{"id":"qb","msg_id":"m2"}'));
  Evs[3] := MakeEvent('e3', 't', 'runtime', EK_USER_MESSAGE_QUEUED,
    TOwnedJson('{"id":"qc","text":"c"}'));
  DeepMsg := MakeTextMessage('m9', mrUser, 'deep');
  B := JsonBuilder(256);
  B.BeginObject;
  B.Key('id'); B.Str('qd');
  B.Key('msg'); B.Str(MessageToJSON(DeepMsg));
  B.EndObject;
  Evs[4] := MakeEvent('e4', 't', 'runtime', EK_USER_MESSAGE_QUEUED,
    TOwnedJson(B.ToString));
  Evs[5] := MakeEvent('e5', 't', 'runtime', EK_USER_MESSAGE_QUEUED,
    TOwnedJson('not json'));

  OutItems := RebuildQueuedInputs(Evs);
  CheckEqual(3, Length(OutItems), 'promoted deduped + bad skipped');

  CheckEqual('qa', OutItems[0].QueueId, 'order first');
  CheckFalse(OutItems[0].IsMessage, 'text channel flag');
  CheckEqual('a', OutItems[0].Text, 'text channel payload');
  CheckEqual('qc', OutItems[1].QueueId, 'order second after dedup');
  CheckEqual('qd', OutItems[2].QueueId, 'order third msg channel');
  CheckTrue(OutItems[2].IsMessage, 'msg channel flag');
  CheckEqual('deep', OutItems[2].Msg.Parts[0].Text, 'message rebuilt');

  { 纯函数无状态——同输入重跑幂等（restore 可重复调用语义） }
  for I := 1 to 2 do
    CheckEqual(3, Length(RebuildQueuedInputs(Evs)), 'rerun idempotent');
end;

{ R708: queued重复id去重 + 空载荷跳过（纯面直测零 IO；首跑应红） }
procedure TestK80RebuildDupEmpty;
var
  Evs: array of TEvent;
  OutItems: specialize TArray<TQueuedInput>;
  I: Integer;
  HasQe: Boolean;
begin
  SetLength(Evs, 5);
  Evs[0] := MakeEvent('e0', 't', 'runtime', EK_USER_MESSAGE_QUEUED,
    TOwnedJson('{"id":"qa","text":"a"}'));
  Evs[1] := MakeEvent('e1', 't', 'runtime', EK_USER_MESSAGE_QUEUED,
    TOwnedJson('{"id":"qa","text":"a-dup"}'));
  Evs[2] := MakeEvent('e2', 't', 'runtime', EK_USER_MESSAGE_QUEUED,
    TOwnedJson('{"id":"qe"}'));
  Evs[3] := MakeEvent('e3', 't', 'runtime', EK_USER_MESSAGE_QUEUED,
    TOwnedJson('{"id":"qb","text":"b"}'));
  Evs[4] := MakeEvent('e4', 't', 'runtime', EK_USER_MESSAGE_PROMOTED,
    TOwnedJson('{"id":"qb","msg_id":"m2"}'));
  OutItems := RebuildQueuedInputs(Evs);
  CheckEqual(1, Length(OutItems), 'dup queued deduped + empty skipped + promoted removed');
  CheckEqual('qa', OutItems[0].QueueId, 'dup keeps first');
  HasQe := False;
  for I := 0 to High(OutItems) do
    if OutItems[I].QueueId = 'qe' then
      HasQe := True;
  CheckFalse(HasQe, 'empty payload skipped');
end;

{ ── K83：重试会话事件 UI 可视化——runtime note 真源 + 快照投影 ────────── }
{ opencode 锚：retry 为会话级 status 投影（attempt/message/next），TUI
  状态行承载；codex 无通用呈现、grok-build 仓内无此面证据。
  Append*/SetState 为私有过程态注入器——经 SetRetryNoteCallback 推送
  通道做行为级断言（桥同款消费面），不提升公开面 }

procedure TestK83RetryNoteText;
begin
  { K88：delay 转结构化 RetryRemainMs——文案不再内嵌「等 X.Xs」，
    呈现职责迁移 UI 活组装（StatusLinePreview） }
  CheckEqual('重试 2/5 · transport',
    RetryNoteText(2, 5, 'transport'), 'note format');
  CheckEqual('重试 1/3 · rate_limited',
    RetryNoteText(1, 3, 'rate_limited'), 'note format code');
end;

var
  K83Notes: Integer;
  K83Last: string;
  K83First: string;
  K83SnapAtRestart: string;
  K83Rt: TRuntime;

procedure K83NoteSink(const ANote: string);
begin
  Inc(K83Notes);
  K83Last := ANote;
  if (ANote <> '') and (K83First = '') then
    K83First := ANote;
end;

{ K71 重启回调时机 = AppendStreamRetryEvent 之后同步——此处抓快照即
  「设置态投影」直证（GetState 必须带出 FRetryNote，否则 UI 永不见） }
procedure K83RestartProbe;
begin
  if K83Rt <> nil then
    K83SnapAtRestart := K83Rt.GetState.RetryNote;
end;

procedure TestK83RetryNoteErrorPath;
var
  Sess: TSession;
  Rt: TRuntime;
  Prov: TScriptedProvider;
begin
  Sess := TSession.Create('sess-k83');
  Rt := TRuntime.Create;
  try
    Rt.BindSession(Sess, False);
    Prov := TScriptedProvider.Create;
    Prov.AddError(lecRateLimited);
    Prov.AddDeltas(RetryOkDeltas);
    Rt.SetProvider(Prov);
    Rt.Assembly.SetProviderRetryPolicy(2, 0, 0);
    K83Notes := 0;
    K83Last := '';
    K83First := '';
    Rt.Assembly.SetRetryNoteCallback(@K83NoteSink);

    Rt.RunTurnText('ping');

    CheckEqual(2, Prov.CallCount, '429 retried once then ok');
    { 重试发生时推送非空 note（attempt/code 编入；reason 不入——状态行
      宽度纪律，完整 reason 在事件轨） }
    CheckTrue(K83Notes >= 2, 'set + clear pushes');
    CheckTrue(Pos('重试 1/2', K83First) > 0, 'attempt/max in note');
    CheckTrue(Pos('rate_limited', K83First) > 0, 'code in note');
    { turn 收束终态清除推送（''——快照派生态归零，UI 无残留） }
    CheckEqual('', K83Last, 'cleared push at turn end');
    CheckEqual('', Rt.GetState.RetryNote, 'snapshot clean after turn');
    Rt.Assembly.SetRetryNoteCallback(nil);
  finally
    Rt.Free;
    Sess.Free;
  end;
end;

procedure TestK83RetryNoteTransportPath;
var
  Sess: TSession;
  Rt: TRuntime;
  Prov: TScriptedProvider;
begin
  Sess := TSession.Create('sess-k83b');
  Rt := TRuntime.Create;
  try
    Rt.BindSession(Sess, False);
    Prov := TScriptedProvider.Create;
    { 头后流中断指纹 deltas（K71 路径——触发重启回调；AddError 是头前
      异常路径，无重启回调） }
    Prov.AddDeltas(StreamBrokenDeltas);
    Prov.AddDeltas(RetryOkDeltas);
    Rt.SetProvider(Prov);
    Rt.Assembly.SetProviderRetryPolicy(2, 0, 0);
    K83Notes := 0;
    K83Last := '';
    K83First := '';
    K83SnapAtRestart := '';
    K83Rt := Rt;
    Rt.Assembly.SetRetryNoteCallback(@K83NoteSink);
    Rt.Assembly.SetTurnRestartCallback(@K83RestartProbe);

    Rt.RunTurnText('ping');

    CheckEqual(2, Prov.CallCount, 'transport retried once then ok');
    CheckTrue(K83Notes >= 2, 'set + clear pushes');
    CheckTrue(Pos('重试 1/2', K83First) > 0, 'attempt/max in note');
    CheckTrue(Pos('transport', K83First) > 0, 'stream break code in note');
    { 快照投影直证：重启时机 GetState 已带出 note（断链即红） }
    CheckTrue(Pos('重试 1/2', K83SnapAtRestart) > 0, 'snapshot carries note at restart');
    CheckEqual('', K83Last, 'cleared at idle');
    CheckEqual('', Rt.GetState.RetryNote, 'snapshot clean after turn');
    K83Rt := nil;
    Rt.Assembly.SetRetryNoteCallback(nil);
    Rt.Assembly.SetTurnRestartCallback(nil);
  finally
    Rt.Free;
    Sess.Free;
  end;
end;

{ ── K88：重试倒计时——结构化 remain + 快照投影 ────────────────────── }
{ 三家静态呈现（codex attempt 文案/opencode retry-status/grok-build 无此面），
  code888 结构化 RemainMs wire + UI 有界窗口活倒数首开先例 }

procedure TestK88RetryRemainNow;
begin
  { 单调递减 }
  CheckEqual(Int64(1700), RetryRemainNow(3000, 1000, 2300), 'decrement');
  { 负窗 clamp 0——sleep 已过、下次推送未到的过渡瞬态诚实留白 }
  CheckEqual(Int64(0), RetryRemainNow(3000, 1000, 9999), 'clamped at zero');
  { 零窗恒 0 }
  CheckEqual(Int64(0), RetryRemainNow(0, 500, 600), 'zero window');
  { 时钟回绕防御（now<set 视为未流逝） }
  CheckEqual(Int64(3000),
    RetryRemainNow(3000, 2000, 1000), 'tick regression guarded');
end;

procedure TestK88SnapshotRemainProjection;
var
  Sess: TSession;
  Rt: TRuntime;
  Snap: TSessionSnapshot;
begin
  Sess := TSession.Create('sess-k88');
  Rt := TRuntime.Create;
  try
    Rt.BindSession(Sess, False);
    { K88 note 投影（经 TestHook 友元写入）：note + 窗口长度入快照 }
    TRuntimeTestHook.SetNote(Rt, '重试 1/2 · transport', 3000);
    Snap := Rt.GetState;
    CheckEqual('重试 1/2 · transport', Snap.RetryNote, 'note projected');
    CheckEqual(Int64(3000), Snap.RetryRemainMs,
      'remain window projected (UI owns decay)');
    { 清除归零断链看守——终态残留即红 }
    TRuntimeTestHook.SetNote(Rt, '', 0);
    Snap := Rt.GetState;
    CheckEqual('', Snap.RetryNote, 'cleared note');
    CheckEqual(Int64(0), Snap.RetryRemainMs, 'cleared remain');
  finally
    Rt.Free;
    Sess.Free;
  end;
end;

{ ── K85：绑定中会话重命名——runtime SetSessionTitle 公开出口 ─────────── }

procedure TestK85SetSessionTitle;
var
  Sess: TSession;
  Rt: TRuntime;
  Raised: Boolean;
begin
  Sess := TSession.Create('sess-k85');
  Rt := TRuntime.Create;
  try
    { 未绑定调用 → 端口 RequireSession 纪律（EClusterRuntimeError；
      旧门面 RequireBound 的 ERuntimeError 已随垫片删除收敛到端口） }
    Raised := False;
    try
      Rt.Assembly.SetSessionTitle('x');
    except
      on E: EClusterRuntimeError do
        Raised := True;
    end;
    CheckTrue(Raised, 'unbound raises');

    Rt.BindSession(Sess, False);
    Rt.Assembly.SetSessionTitle('bound title');
    CheckEqual('bound title', Sess.Title, 'title via runtime exit');
  finally
    Rt.Free;
    Sess.Free;
  end;
end;

{ ── M10 S4/S5: runtime × hooks 门档集成 ────────────────────────────────── }

function GateCbBlockAll(const ACtx: THookContext): THookDecision;
begin
  Result := hdBlock;
end;

function GateCbStopAll(const ACtx: THookContext): THookDecision;
begin
  Result := hdStop;
end;

{ 试点接线：外部执行器下 PreTool Block 语义与同步核一致（M10 §3.2 落地） }
procedure TestRuntimePreToolBlockedWithExecutor;
var
  Sess: TSession;
  Rt: TRuntime;
  Prov: TScriptedProvider;
  H: THookRegistry;
  Impl: THookExecutor;
  Specs: array of TToolSpec;
  D1, D2: array of TStreamDelta;
  D: TStreamDelta;
  Msg: TMessage;
  ToolResults: TToolResultArray;
  PermCtx: TPermissionContext;
  ToolCtx: TToolContext;
  I: Integer;
begin
  ClearHookLog;
  ClearTools;
  CheckTrue(RegisterToolCap('hooks_probe', 'probe', TOwnedJson('{}'),
    pcRead, seNone, @HookProbeInvoke, DefaultToolCapabilities), 'register probe');

  Sess := TSession.Create('m10-exec-block');
  Rt := TRuntime.Create;
  H := THookRegistry.Create;
  Impl := THookExecutorImpl.Create(4096, 5000);
  try
    SetExternalExecutor(Impl);
    Rt.Assembly.SetHookRegistry(H);
    H.SetToolGateEnabled(True);
    H.SetTrustedSources(['config']);
    H.RegisterGateHook(htPreToolUse, @GateCbBlockAll, gkTool, 'hooks_probe', 'config');
    H.RegisterHook(htPostToolUse, @HookCbPost, 'post');

    SetLength(Specs, 1);
    Specs[0] := MakeToolSpecCap('hooks_probe', 'probe', TOwnedJson('{}'),
      pcRead, seNone, teDirect, DefaultToolCapabilities);
    Rt.SetTools(Specs);
    Rt.BindSession(Sess, False);
    PermCtx := DefaultPermissionContext;
    PermCtx.LogicalRoot := '/tmp';
    PermCtx.Trusted := True;
    Rt.Assembly.SetPermissionContext(PermCtx);
    ToolCtx := Default(TToolContext);
    ToolCtx.LogicalRoot := '/tmp';
    Rt.Assembly.SetToolContext(ToolCtx);

    SetLength(D1, 3);
    D := EmptyStreamDelta;
    D.Kind := sdkToolUseStart;
    D.ToolId := 'call_1';
    D.ToolName := 'hooks_probe';
    D.ToolIndex := 0;
    D1[0] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkToolUseEnd;
    D.ToolId := 'call_1';
    D.ToolInput := TOwnedJson('{"x":1}');
    D1[1] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkMessageEnd;
    D.FinishReason := frToolCalls;
    D.Done := True;
    D1[2] := D;

    SetLength(D2, 2);
    D := EmptyStreamDelta;
    D.Kind := sdkTextDelta;
    D.Text := 'done';
    D2[0] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkMessageEnd;
    D.FinishReason := frStop;
    D.Done := True;
    D2[1] := D;

    Prov := TScriptedProvider.Create;
    Prov.AddDeltas(D1);
    Prov.AddDeltas(D2);
    Rt.SetProvider(Prov);

    Rt.RunTurnText('run probe');

    { 外部执行器路径下：Block 裁决与同步核一致——执行体不跑、回填 blocked、流程继续 }
    CheckEqual(2, Prov.CallCount, '2 inferences (tool round + text round)');
    CheckTrue(Pos('exec', HookLogJoined) = 0, 'probe not executed');
    I := 0;
    while (I < Sess.MessageCount) and
          (Ord(Sess.GetMessage(I).Role) <> Ord(mrTool)) do
      Inc(I);
    CheckTrue(I < Sess.MessageCount, 'tool result message present');
    Msg := Sess.GetMessage(I);
    CheckEqual(Ord(mrTool), Ord(Msg.Role), 'tool result message');
    ToolResults := CollectToolResults(Msg);
    CheckEqual(1, Length(ToolResults), '1 tool result');
    CheckFalse(ToolResults[0].Ok, 'blocked error');
    CheckTrue(Pos(code888.runtime.turn.kTurnPreToolBlockedPrefix, ToolResults[0].Error) > 0,
      'blocked reason');
    CheckEqual('Idle', Rt.GetState.State, 'end Idle');
  finally
    SetExternalExecutor(nil);
    Impl := nil;
    Rt.Free;
    H.Free;
    Sess.Free;
    ClearTools;
  end;
end;

procedure TestRuntimePreToolBlocked;
var
  Sess: TSession;
  Rt: TRuntime;
  Prov: TScriptedProvider;
  H: THookRegistry;
  Specs: array of TToolSpec;
  D1, D2: array of TStreamDelta;
  D: TStreamDelta;
  Msg: TMessage;
  ToolResults: TToolResultArray;
  PermCtx: TPermissionContext;
  ToolCtx: TToolContext;
  I: Integer;
begin
  ClearHookLog;
  ClearTools;
  CheckTrue(RegisterToolCap('hooks_probe', 'probe', TOwnedJson('{}'),
    pcRead, seNone, @HookProbeInvoke, DefaultToolCapabilities), 'register probe');

  Sess := TSession.Create('m10-gate-block');
  Rt := TRuntime.Create;
  H := THookRegistry.Create;
  try
    Rt.Assembly.SetHookRegistry(H);
    H.SetToolGateEnabled(True);
    H.SetTrustedSources(['config']);
    H.RegisterGateHook(htPreToolUse, @GateCbBlockAll, gkTool, 'hooks_probe', 'config');
    H.RegisterHook(htPostToolUse, @HookCbPost, 'post');

    SetLength(Specs, 1);
    Specs[0] := MakeToolSpecCap('hooks_probe', 'probe', TOwnedJson('{}'),
      pcRead, seNone, teDirect, DefaultToolCapabilities);
    Rt.SetTools(Specs);
    Rt.BindSession(Sess, False);
    PermCtx := DefaultPermissionContext;
    PermCtx.LogicalRoot := '/tmp';
    PermCtx.Trusted := True;
    Rt.Assembly.SetPermissionContext(PermCtx);
    ToolCtx := Default(TToolContext);
    ToolCtx.LogicalRoot := '/tmp';
    Rt.Assembly.SetToolContext(ToolCtx);

    SetLength(D1, 3);
    D := EmptyStreamDelta;
    D.Kind := sdkToolUseStart;
    D.ToolId := 'call_1';
    D.ToolName := 'hooks_probe';
    D.ToolIndex := 0;
    D1[0] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkToolUseEnd;
    D.ToolId := 'call_1';
    D.ToolInput := TOwnedJson('{"x":1}');
    D1[1] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkMessageEnd;
    D.FinishReason := frToolCalls;
    D.Done := True;
    D1[2] := D;

    SetLength(D2, 2);
    D := EmptyStreamDelta;
    D.Kind := sdkTextDelta;
    D.Text := 'done';
    D2[0] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkMessageEnd;
    D.FinishReason := frStop;
    D.Done := True;
    D2[1] := D;

    Prov := TScriptedProvider.Create;
    Prov.AddDeltas(D1);
    Prov.AddDeltas(D2);
    Rt.SetProvider(Prov);

    Rt.RunTurnText('run probe');

    { Block 裁决：执行体不跑，回填 blocked 错误 tool_result，流程继续 }
    CheckEqual(2, Prov.CallCount, '2 inferences (tool round + text round)');
    CheckTrue(Pos('exec', HookLogJoined) = 0, 'probe not executed');
    I := 0;
    while (I < Sess.MessageCount) and
          (Ord(Sess.GetMessage(I).Role) <> Ord(mrTool)) do
      Inc(I);
    CheckTrue(I < Sess.MessageCount, 'tool result message present');
    Msg := Sess.GetMessage(I);
    CheckEqual(Ord(mrTool), Ord(Msg.Role), 'tool result message');
    ToolResults := CollectToolResults(Msg);
    CheckEqual(1, Length(ToolResults), '1 tool result');
    CheckFalse(ToolResults[0].Ok, 'blocked error');
    CheckTrue(Pos(code888.runtime.turn.kTurnPreToolBlockedPrefix, ToolResults[0].Error) > 0,
      'blocked reason');
    { post hook 观察到被拦结果 }
    I := 0;
    while (I < Length(GHookKinds)) and (GHookKinds[I] <> 'tool_result') do
      Inc(I);
    CheckTrue(I < Length(GHookKinds), 'post tool_result fired');
    CheckTrue(Pos(code888.runtime.turn.kTurnPreToolBlockedPrefix, GHookPayloads[I]) > 0,
      'post payload blocked');
    CheckEqual('Idle', Rt.GetState.State, 'end Idle');
  finally
    Rt.Free;
    H.Free;
    Sess.Free;
    ClearTools;
  end;
end;

procedure TestRuntimePreToolStop;
var
  Sess: TSession;
  Rt: TRuntime;
  Prov: TScriptedProvider;
  H: THookRegistry;
  Specs: array of TToolSpec;
  D1: array of TStreamDelta;
  D: TStreamDelta;
  PermCtx: TPermissionContext;
  ToolCtx: TToolContext;
  I: Integer;
begin
  ClearHookLog;
  ClearTools;
  CheckTrue(RegisterToolCap('hooks_probe', 'probe', TOwnedJson('{}'),
    pcRead, seNone, @HookProbeInvoke, DefaultToolCapabilities), 'register probe');

  Sess := TSession.Create('m10-gate-stop');
  Rt := TRuntime.Create;
  H := THookRegistry.Create;
  try
    Rt.Assembly.SetHookRegistry(H);
    H.SetTrustedSources(['config']);
    H.RegisterGateHook(htPreToolUse, @GateCbStopAll, gkStop, '', 'config');

    SetLength(Specs, 1);
    Specs[0] := MakeToolSpecCap('hooks_probe', 'probe', TOwnedJson('{}'),
      pcRead, seNone, teDirect, DefaultToolCapabilities);
    Rt.SetTools(Specs);
    Rt.BindSession(Sess, False);
    PermCtx := DefaultPermissionContext;
    PermCtx.LogicalRoot := '/tmp';
    PermCtx.Trusted := True;
    Rt.Assembly.SetPermissionContext(PermCtx);
    ToolCtx := Default(TToolContext);
    ToolCtx.LogicalRoot := '/tmp';
    Rt.Assembly.SetToolContext(ToolCtx);

    SetLength(D1, 3);
    D := EmptyStreamDelta;
    D.Kind := sdkToolUseStart;
    D.ToolId := 'call_1';
    D.ToolName := 'hooks_probe';
    D.ToolIndex := 0;
    D1[0] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkToolUseEnd;
    D.ToolId := 'call_1';
    D.ToolInput := TOwnedJson('{"x":1}');
    D1[1] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkMessageEnd;
    D.FinishReason := frToolCalls;
    D.Done := True;
    D1[2] := D;

    Prov := TScriptedProvider.Create;
    Prov.AddDeltas(D1);
    Rt.SetProvider(Prov);

    Rt.RunTurnText('run probe');

    { Stop 裁决：工具不执行、无 tool_result 消息、无二次推理，回合直接收尾 }
    CheckEqual(1, Prov.CallCount, '1 inference only');
    CheckTrue(Pos('exec', HookLogJoined) = 0, 'probe not executed');
    I := 0;
    while (I < Sess.MessageCount) and
          (Ord(Sess.GetMessage(I).Role) <> Ord(mrTool)) do
      Inc(I);
    CheckTrue(I >= Sess.MessageCount, 'no tool message appended');
    I := 0;
    while (I < Sess.EventCount) and (Sess.GetEvent(I).Kind <> EK_TURN_FINISHED) do
      Inc(I);
    CheckTrue(I < Sess.EventCount, 'turn_finished present');
    CheckTrue(Pos('hook_stop', string(Sess.GetEvent(I).Payload)) > 0,
      'hook_stop reason');
    CheckEqual('Idle', Rt.GetState.State, 'end Idle');
  finally
    Rt.Free;
    H.Free;
    Sess.Free;
    ClearTools;
  end;
end;

procedure TestRuntimeHookConfig;
var
  Rt: TRuntime;
  H: THookRegistry;
  Cfg: TConfig;
  CfgPath: string;
begin
  Rt := TRuntime.Create;
  H := THookRegistry.Create;
  try
    Rt.Assembly.SetHookRegistry(H);
    CfgPath := PathJoinN([CfgBase(), 'hooks.toml']);
    MkdirAll(PathDir(CfgPath), PermDirDefault);
    WriteFileText(CfgPath,
      '[hooks]' + #10 +
      'tool_gate = true' + #10 +
      'trusted_sources = ["config"]' + #10, PermDefault);
    Cfg := TConfig.Create(CfgPath);
    try
      Rt.Assembly.ApplyConfig(Cfg);
    finally
      Cfg.Free;
    end;
    { config 键 → 工具门开启 + 信任白名单生效 }
    CheckTrue(H.RegisterGateHook(htPreToolUse, @GateCbBlockAll,
      gkTool, 'WriteFile', 'config') > 0, 'config trust accepted');
    CheckEqual(0, H.RegisterGateHook(htPreToolUse, @GateCbBlockAll,
      gkTool, 'WriteFile', 'evil'), 'untrusted rejected after config');
  finally
    Rt.Free;
    H.Free;
  end;
end;

{ ── S5: 并行工具执行 ─────────────────────────────────────────────────────── }

procedure TestRuntimeToolParallelExec;
var
  Home, WKey, TmpDir: string;
  Sess: TSession;
  Rt: TRuntime;
  Specs: TToolSpecArray;
  PermCtx: TPermissionContext;
  ToolCtx: TToolContext;
  Prov: TMultiTurnProvider;
  D1, D2: array of TStreamDelta;
  D: TStreamDelta;
  Msg: TMessage;
  ToolResults: TToolResultArray;
begin
  ClearTools;
  CheckTrue(RegisterPhase3Tools, 'register phase 3');
  Specs := ListToolSpecs;

  TmpDir := TmpRoot('s5') + IntToStr(GetTickCount64);
  MkdirAll(TmpDir, PermDirDefault);
  WriteFileText(PathJoinN([TmpDir, 'a.txt']), 'content_a', PermDefault);
  WriteFileText(PathJoinN([TmpDir, 'b.txt']), 'content_b', PermDefault);

  Home := PathJoinN([GetTempDir, 'code888-s5-' + IntToStr(GetTickCount64 mod 1000000)]);
  WKey := EncodeWorkspaceKey('/ws/s5');
  Sess := TSession.Create('s5-sess', '/ws/s5');
  Rt := TRuntime.Create;
  try
    { 第一次返 2 个 ReadFile tool_use（可并行），第二次返 text }
    SetLength(D1, 5);
    D := EmptyStreamDelta;
    D.Kind := sdkToolUseStart;
    D.ToolId := 'call_1';
    D.ToolName := TOOL_READFILE;
    D.ToolIndex := 0;
    D1[0] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkToolUseEnd;
    D.ToolId := 'call_1';
    D.ToolInput := TOwnedJson('{"path":"a.txt"}');
    D1[1] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkToolUseStart;
    D.ToolId := 'call_2';
    D.ToolName := TOOL_READFILE;
    D.ToolIndex := 1;
    D1[2] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkToolUseEnd;
    D.ToolId := 'call_2';
    D.ToolInput := TOwnedJson('{"path":"b.txt"}');
    D1[3] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkMessageEnd;
    D.FinishReason := frToolCalls;
    D.Done := True;
    D1[4] := D;

    SetLength(D2, 2);
    D := EmptyStreamDelta;
    D.Kind := sdkTextDelta;
    D.Text := 'both files read';
    D2[0] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkMessageEnd;
    D.FinishReason := frStop;
    D.Done := True;
    D2[1] := D;

    Prov := TMultiTurnProvider.Create(D1, D2);

    Rt.SetTools(Specs);
    Rt.BindSession(Sess, False);
    Rt.SetProvider(Prov);

    PermCtx := DefaultPermissionContext;
    PermCtx.LogicalRoot := TmpDir;
    PermCtx.Trusted := True;
    Rt.Assembly.SetPermissionContext(PermCtx);

    ToolCtx.LogicalRoot := TmpDir;
    ToolCtx.GitRepo := nil;
    Rt.Assembly.SetToolContext(ToolCtx);

    Rt.Assembly.EnableSessionPersist(Home, WKey);
    Rt.RunTurnText('read a.txt and b.txt');

    { provider 被调用 2 次 }
    CheckEqual(2, Prov.CallCount, 'provider called twice');

    { session 有 4 条消息 }
    CheckEqual(4, Sess.MessageCount, '4 messages');

    { 第 3 条是 tool_result（2 个结果） }
    Msg := Sess.GetMessage(2);
    CheckEqual(Ord(mrTool), Ord(Msg.Role), 'msg 3 is tool role');
    ToolResults := CollectToolResults(Msg);
    CheckEqual(2, Length(ToolResults), '2 tool results');

    { 验证两个结果都正确 }
    CheckTrue(ToolResults[0].Ok, 'result 1 ok');
    CheckTrue(Pos('content_a', ToolResults[0].Text) > 0, 'result 1 content');
    CheckTrue(ToolResults[1].Ok, 'result 2 ok');
    CheckTrue(Pos('content_b', ToolResults[1].Text) > 0, 'result 2 content');
  finally
    Rt.Free;
    Sess.Free;
    ClearTools;
    try RemoveAll(Home); except end;
    try RemoveAll(TmpDir); except end;
  end;
end;

procedure TestRuntimeToolWriteNotParallel;
var
  Home, WKey, TmpDir: string;
  Sess: TSession;
  Rt: TRuntime;
  Specs: TToolSpecArray;
  PermCtx: TPermissionContext;
  ToolCtx: TToolContext;
  Prov: TMultiTurnProvider;
  D1, D2: array of TStreamDelta;
  D: TStreamDelta;
  Msg: TMessage;
  ToolResults: TToolResultArray;
begin
  ClearTools;
  CheckTrue(RegisterPhase3Tools, 'register phase 3');
  Specs := ListToolSpecs;

  TmpDir := TmpRoot('s5wp') + IntToStr(GetTickCount64);
  MkdirAll(TmpDir, PermDirDefault);

  Home := PathJoinN([GetTempDir, 'code888-s5wp-' + IntToStr(GetTickCount64 mod 1000000)]);
  WKey := EncodeWorkspaceKey('/ws/s5wp');
  Sess := TSession.Create('s5wp-sess', '/ws/s5wp');
  Rt := TRuntime.Create;
  try
    { 2 个 WriteFile tool_use（pcWrite 不可并行 → 串行执行） }
    SetLength(D1, 5);
    D := EmptyStreamDelta;
    D.Kind := sdkToolUseStart;
    D.ToolId := 'call_1';
    D.ToolName := TOOL_WRITEFILE;
    D.ToolIndex := 0;
    D1[0] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkToolUseEnd;
    D.ToolId := 'call_1';
    D.ToolInput := TOwnedJson('{"path":"w1.txt","content":"hello1"}');
    D1[1] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkToolUseStart;
    D.ToolId := 'call_2';
    D.ToolName := TOOL_WRITEFILE;
    D.ToolIndex := 1;
    D1[2] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkToolUseEnd;
    D.ToolId := 'call_2';
    D.ToolInput := TOwnedJson('{"path":"w2.txt","content":"hello2"}');
    D1[3] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkMessageEnd;
    D.FinishReason := frToolCalls;
    D.Done := True;
    D1[4] := D;

    SetLength(D2, 2);
    D := EmptyStreamDelta;
    D.Kind := sdkTextDelta;
    D.Text := 'files written';
    D2[0] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkMessageEnd;
    D.FinishReason := frStop;
    D.Done := True;
    D2[1] := D;

    Prov := TMultiTurnProvider.Create(D1, D2);

    Rt.SetTools(Specs);
    Rt.BindSession(Sess, False);
    Rt.SetProvider(Prov);

    PermCtx := DefaultPermissionContext;
    PermCtx.LogicalRoot := TmpDir;
    PermCtx.Trusted := True;
    Rt.Assembly.SetPermissionContext(PermCtx);

    ToolCtx.LogicalRoot := TmpDir;
    ToolCtx.GitRepo := nil;
    Rt.Assembly.SetToolContext(ToolCtx);

    Rt.Assembly.EnableSessionPersist(Home, WKey);
    Rt.RunTurnText('write two files');

    CheckEqual(2, Prov.CallCount, 'provider called twice');

    { 2 个 tool_result 都 ok }
    Msg := Sess.GetMessage(2);
    ToolResults := CollectToolResults(Msg);
    CheckEqual(2, Length(ToolResults), '2 tool results');
    CheckTrue(ToolResults[0].Ok, 'result 1 ok');
    CheckTrue(ToolResults[1].Ok, 'result 2 ok');

    { 文件确实写入 }
    CheckTrue(Exists(PathJoinN([TmpDir, 'w1.txt'])), 'w1.txt exists');
    CheckTrue(Exists(PathJoinN([TmpDir, 'w2.txt'])), 'w2.txt exists');
  finally
    Rt.Free;
    Sess.Free;
    ClearTools;
    try RemoveAll(Home); except end;
    try RemoveAll(TmpDir); except end;
  end;
end;

{ B3b：plan 提案确认三态（默认档 Trusted=False → 确认通道；无回调
  needs-confirm 落盘；批准执行 ok；拒绝记 denied；headless 自动批准仅放 plan） }
{ B88: 主 turn 确认梯子探针状态（回调失败可配；B85 探针只录错）。
  与 S32/B85 全局隔离——回调失败开关自有，不碰共享回调 }
var
  B88ConfirmN: Integer;
  B88DeniedErr: string;
  B88FailCallback: Boolean;

function B88ConfirmHandler(const AToolName, AReason: string;
  out AApproved: Boolean; out AFeedback: string;
  out AAlways: Boolean): Boolean;
begin
  Inc(B88ConfirmN);
  if B88FailCallback then
    Exit(False);
  AApproved := False;
  AFeedback := '';
  AAlways := False;
  Result := True;
end;

{ B88: 主 turn 确认梯子两终端分支（存储重放拒绝裸文／回调失败独立错误面；
  无回调分支由 B69 既有用例钉，此处不重复。B87 子路径的完整三段成对） }
procedure TestRuntimeMainConfirmLadder;

  procedure RunCase(const ATag: string; ASeedDeny, AFailCallback: Boolean;
    const AWantErr: string; AWantAsks: Integer);
  var
    Sess: TSession;
    Rt: TRuntime;
    Prov: TMultiTurnProvider;
    ToolCtx: TToolContext;
    PermCtx: TPermissionContext;
    Store: TApprovalStore;
    D1, D2: TStreamDeltaArray;
    D: TStreamDelta;
    MI, PI, EI: Integer;
    M: TMessage;
    LApprovedN, LDeniedN: Integer;
  begin
    ClearTools;
    CheckTrue(RegisterPhase3Tools, 'register phase 3: ' + ATag);
    Sess := TSession.Create('m8-plan-ladder');
    Rt := TRuntime.Create;
    try
      SetLength(D1, 3);
      D := EmptyStreamDelta;
      D.Kind := sdkToolUseStart;
      D.ToolId := 'call_b88plan';
      D.ToolName := TOOL_PLAN;
      D.ToolIndex := 0;
      D1[0] := D;
      D := EmptyStreamDelta;
      D.Kind := sdkToolUseEnd;
      D.ToolId := 'call_b88plan';
      D.ToolInput := TOwnedJson('{"content":"step one"}');
      D1[1] := D;
      D := EmptyStreamDelta;
      D.Kind := sdkMessageEnd;
      D.FinishReason := frToolCalls;
      D.Done := True;
      D1[2] := D;
      SetLength(D2, 2);
      D := EmptyStreamDelta;
      D.Kind := sdkTextDelta;
      D.Text := 'done';
      D2[0] := D;
      D := EmptyStreamDelta;
      D.Kind := sdkMessageEnd;
      D.FinishReason := frStop;
      D.Done := True;
      D2[1] := D;
      Prov := TMultiTurnProvider.Create(D1, D2);
      Rt.SetTools(ListToolSpecs);
      Rt.BindSession(Sess, False);
      Rt.SetProvider(Prov);
      PermCtx := DefaultPermissionContext;   { Trusted=False 默认档 }
      Rt.Assembly.SetPermissionContext(PermCtx);
      ToolCtx := Default(TToolContext);
      Rt.Assembly.SetToolContext(ToolCtx);
      Store := EmptyApprovalStore;
      if ASeedDeny then
        ApprovalStorePut(Store,
          MakeApprovalKey(TOOL_PLAN, '{"content":"step one"}'), False);
      Rt.Assembly.SetApprovalStore(Store);
      B88ConfirmN := 0;
      B88DeniedErr := '';
      B88FailCallback := AFailCallback;
      Rt.Assembly.SetConfirmCallback(@B88ConfirmHandler);
      Rt.RunTurnText('make a plan');
      for MI := 0 to Sess.MessageCount - 1 do
      begin
        M := Sess.GetMessage(MI);
        for PI := 0 to High(M.Parts) do
          if (M.Parts[PI].Kind = pkToolResult) and
             (M.Parts[PI].ToolResult.Id = 'call_b88plan') then
            B88DeniedErr := M.Parts[PI].ToolResult.Error;
      end;
      CheckEqual(AWantErr, B88DeniedErr, ATag + ': main error text');
      CheckEqual(AWantAsks, B88ConfirmN, ATag + ': asks');
      LApprovedN := 0;
      LDeniedN := 0;
      for EI := 0 to Sess.EventCount - 1 do
      begin
        if (Sess.GetEvent(EI).Kind = EK_PLAN_APPROVED) and
           (Pos('call_b88plan', string(Sess.GetEvent(EI).Payload)) > 0) then
          Inc(LApprovedN);
        if (Sess.GetEvent(EI).Kind = EK_PLAN_DENIED) and
           (Pos('call_b88plan', string(Sess.GetEvent(EI).Payload)) > 0) then
          Inc(LDeniedN);
      end;
      CheckEqual(0, LApprovedN + LDeniedN, ATag + ': terminal branch leaves no audit');
    finally
      Rt.Free;
      Sess.Free;
      ClearTools;
    end;
  end;

begin
  { 存储重放拒绝保持裸文且不再问 }
  RunCase('store-deny', True, False, '[Authorizing] user denied: plan', 0);
  { 回调失败独立错误面 }
  RunCase('callback-fail', False, True, '[Authorizing] ' + ConfirmCallbackFailedText, 1);
end;

procedure TestRuntimePlanConfirm;
var
  D1, D2: TStreamDeltaArray;
  D: TStreamDelta;

  procedure BuildDeltas;
  begin
    SetLength(D1, 3);
    D := EmptyStreamDelta;
    D.Kind := sdkToolUseStart;
    D.ToolId := 'call_plan1';
    D.ToolName := TOOL_PLAN;
    D.ToolIndex := 0;
    D1[0] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkToolUseEnd;
    D.ToolId := 'call_plan1';
    D.ToolInput := TOwnedJson('{"content":"step one"}');
    D1[1] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkMessageEnd;
    D.FinishReason := frToolCalls;
    D.Done := True;
    D1[2] := D;
    SetLength(D2, 2);
    D := EmptyStreamDelta;
    D.Kind := sdkTextDelta;
    D.Text := 'done';
    D2[0] := D;
    D := EmptyStreamDelta;
    D.Kind := sdkMessageEnd;
    D.FinishReason := frStop;
    D.Done := True;
    D2[1] := D;
  end;

  { 一轮 plan turn；AUseCallback=False=无回调；返回 plan 配对结果断言点 }
  procedure RunCase(AUseCallback, AApprove: Boolean; out AConfirmN: Integer;
    out ALastTool, AErrText: string; out AOkFound: Boolean;
    out AApprovedN: Integer; out ADeniedN: Integer;
    const AFeedback: string = '');
  var
    Sess: TSession;
    Rt: TRuntime;
    Prov: TMultiTurnProvider;
    ToolCtx: TToolContext;
    PermCtx: TPermissionContext;
    MI, PI, EI: Integer;
    M: TMessage;
  begin
    AConfirmN := 0;
    ALastTool := '';
    AErrText := '';
    AOkFound := False;
    AApprovedN := 0;
    ADeniedN := 0;
    ClearTools;
    CheckTrue(RegisterPhase3Tools, 'register phase 3');
    Sess := TSession.Create('m8-plan-confirm');
    Rt := TRuntime.Create;
    try
      BuildDeltas;
      Prov := TMultiTurnProvider.Create(D1, D2);
      Rt.SetTools(ListToolSpecs);
      Rt.BindSession(Sess, False);
      Rt.SetProvider(Prov);
      PermCtx := DefaultPermissionContext;   { Trusted=False 默认档 }
      Rt.Assembly.SetPermissionContext(PermCtx);
      ToolCtx := Default(TToolContext);
      Rt.Assembly.SetToolContext(ToolCtx);
      if AUseCallback then
      begin
        S32ConfirmCount := 0;
        S32ConfirmResult := AApprove;
        S32Feedback := AFeedback;
        S32LastToolName := '';
        Rt.Assembly.SetConfirmCallback(@S32ConfirmHandler);
      end;
      Rt.RunTurnText('make a plan');
      AConfirmN := S32ConfirmCount;
      ALastTool := S32LastToolName;
      for MI := 0 to Sess.MessageCount - 1 do
      begin
        M := Sess.GetMessage(MI);
        for PI := 0 to High(M.Parts) do
          if (M.Parts[PI].Kind = pkToolResult) and
             (M.Parts[PI].ToolResult.Id = 'call_plan1') then
          begin
            AOkFound := M.Parts[PI].ToolResult.Ok;
            AErrText := M.Parts[PI].ToolResult.Error;
          end;
      end;
      { B68：批准审计——仅交互式批准落 plan_approved（含本次 call id） }
      for EI := 0 to Sess.EventCount - 1 do
      begin
        if (Sess.GetEvent(EI).Kind = EK_PLAN_APPROVED) and
           (Pos('call_plan1', string(Sess.GetEvent(EI).Payload)) > 0) then
          Inc(AApprovedN);
        { B69：拒绝审计——拒因落 plan_denied（含本次 call id） }
        if (Sess.GetEvent(EI).Kind = EK_PLAN_DENIED) and
           (Pos('call_plan1', string(Sess.GetEvent(EI).Payload)) > 0) then
          Inc(ADeniedN);
      end;
    finally
      Rt.Free;
      Sess.Free;
      ClearTools;
    end;
  end;

var
  LConfirmN: Integer;
  LLastTool, LErr: string;
  LOk: Boolean;
  LApproved: Boolean;
  LApprovedN: Integer;
  LDeniedN: Integer;
  LAlwaysSink: Boolean;
begin
  { 无回调 → needs-confirm 落盘，不问询 }
  RunCase(False, False, LConfirmN, LLastTool, LErr, LOk, LApprovedN,
    LDeniedN);
  CheckFalse(LOk, 'no callback: plan not executed');
  CheckTrue(Pos(NeedsConfirmText('plan'), LErr) > 0, 'needs-confirm recorded');
  CheckEqual(0, LApprovedN, 'no callback: no approval audit');
  CheckEqual(0, LDeniedN, 'no callback: no deny audit');
  { 批准 → 执行 ok，经 plan 回调 }
  RunCase(True, True, LConfirmN, LLastTool, LErr, LOk, LApprovedN,
    LDeniedN);
  CheckEqual(1, LConfirmN, 'approve asked once');
  CheckEqual('plan', LLastTool, 'asked tool is plan');
  CheckTrue(LOk, 'approved plan executed');
  CheckEqual(1, LApprovedN, 'interactive approval audited once');
  CheckEqual(0, LDeniedN, 'approve leaves no deny audit');
  { 拒绝 → denied 落盘 }
  RunCase(True, False, LConfirmN, LLastTool, LErr, LOk, LApprovedN,
    LDeniedN);
  CheckEqual(1, LConfirmN, 'deny asked once');
  CheckFalse(LOk, 'denied plan not executed');
  CheckTrue(Pos('user denied: plan', LErr) > 0, 'denied recorded');
  CheckEqual(0, LApprovedN, 'deny leaves no approval audit');
  CheckEqual(1, LDeniedN, 'bare deny audited once');
  { B69：拒绝附理由 → 拒因进错误文面 + 拒绝审计 }
  RunCase(True, False, LConfirmN, LLastTool, LErr, LOk, LApprovedN,
    LDeniedN, 'too vague');
  CheckFalse(LOk, 'feedback deny not executed');
  CheckTrue(Pos('user denied: plan (feedback: too vague)', LErr) > 0,
    'feedback reaches model verbatim');
  CheckEqual(1, LDeniedN, 'feedback deny audited once');
  { headless 自动批准：仅 plan 放行（F-F always 通道恒 False） }
  CheckTrue(AutoApprovePlanCallback('plan', '', LApproved, LErr, LAlwaysSink), 'auto answered');
  CheckTrue(LApproved, 'plan auto approved');
  CheckFalse(LAlwaysSink, 'headless never always');
  CheckTrue(AutoApprovePlanCallback('Exec', '', LApproved, LErr, LAlwaysSink), 'auto answered');
  CheckFalse(LApproved, 'non-plan not auto approved');
end;

{ R-B3 刀 3：config → 装配注入（失败优先 + 负控）。
  临时 HOME 写 config.toml + key_file，零 env；断言注入值被装配点读回；
  key_file 权限非 0600 必须具名拒且不注入。 }
procedure TestApplyProviderConfig;
var
  Base, KeyFile, CfgPath, B, K, M, S: string;
  C: TConfig;
  Err: string;
begin
  Base := PathJoinN([CfgBase, 'rb3']);
  MkdirAll(Base, PermDirDefault);
  KeyFile := PathJoinN([Base, 'provider.key']);
  WriteFileText(KeyFile, 'sk-rb3-test' + #10, PermDefault);
  Chmod(KeyFile, TFilePermission($180)); { 0600 }
  CfgPath := PathJoinN([Base, 'config.toml']);
  WriteFileText(CfgPath,
    'provider.base_url = "https://rb3.example/v1"' + #10 +
    'provider.key_file = "' + KeyFile + '"' + #10 +
    'provider.model = "hy4free"' + #10 +
    'provider.stream = "1"' + #10, PermDefault);

  { 1) 正常注入 }
  C := TConfig.Create([CfgPath]);
  try
    Err := ApplyProviderConfig(C);
    CheckEqual('', Err, 'apply ok: ' + Err);
  finally
    C.Free;
  end;
  CheckTrue(InjectedOpenAIConfig(B, K, M, S), 'injection flag');
  CheckEqual('https://rb3.example/v1', B, 'base from config');
  CheckEqual('sk-rb3-test', K, 'key from key_file (trimmed)');
  CheckEqual('hy4free', M, 'model from config');
  CheckEqual('1', S, 'stream from config');

  { 2) 负控：权限非 0600 → 具名拒，且不改变既有注入 }
  Chmod(KeyFile, TFilePermission($1A4)); { 0644 }
  C := TConfig.Create([CfgPath]);
  try
    Err := ApplyProviderConfig(C);
    CheckTrue(Pos('must be 0600', Err) > 0, 'perm rejected: ' + Err);
  finally
    C.Free;
  end;
  CheckEqual('https://rb3.example/v1', B, 'rejected apply kept old injection');

  { 3) 负控：key_file 缺席 → 具名拒（fail-closed，不静默吞） }
  WriteFileText(CfgPath,
    'provider.key_file = "' + PathJoinN([Base, 'missing.key']) + '"' + #10,
    PermDefault);
  C := TConfig.Create([CfgPath]);
  try
    Err := ApplyProviderConfig(C);
    CheckTrue(Pos('not found', Err) > 0, 'missing key_file rejected: ' + Err);
  finally
    C.Free;
  end;

  { 4) 全空配置 = 旧行为零变（不报错、不覆盖） }
  WriteFileText(CfgPath, 'provider.model = ""' + #10, PermDefault);
  C := TConfig.Create([CfgPath]);
  try
    Err := ApplyProviderConfig(C);
    CheckEqual('', Err, 'empty config no-op');
  finally
    C.Free;
  end;

  { 收尾：重置注入，避免污染同进程后续套件 }
  ClearOpenAIProviderConfig;
  CheckFalse(InjectedOpenAIConfig(B, K, M, S), 'clear drops injection flag');
  RemoveAll(Base);
end;

{ R-B60：config 注入必须可清除（失败优先门）。
  缺陷：SetOpenAIProviderConfig 写进程级全局且无清除路径，
  SetOpenAIProviderConfig('','','','') 只清值不清 GInjected 标志；
  同进程内第二次 RunCli 的 analyze 会沿用上一次注入的端点/模型。
  门 1：显式清除后标志必须为 False（旧实现恒 True → 红）。
  门 2：一次 RunCli（读含 provider 的 config）不得把端点泄漏给
        同进程后续装配（旧实现泄漏 → 红）。 }
procedure TestProviderInjectionClearable;
var
  B, K, M, S: string;
begin
  SetOpenAIProviderConfig('https://leak.example/v1', 'sk-leak', 'leak-model', '1');
  CheckTrue(InjectedOpenAIConfig(B, K, M, S), 'injection set');
  ClearOpenAIProviderConfig;
  CheckFalse(InjectedOpenAIConfig(B, K, M, S),
    'clear must drop the flag, not just the values');
  CheckEqual('', B, 'clear drops base');
  CheckEqual('', M, 'clear drops model');
end;

{ 门 2：RunCli 边界必须自带注入复位——上一次调用的 config 值不得
  跨调用存活（这是 test-phase1 内 10 条 analyze 红的真实根因）。
  测的是行为面（第二次调用不得沿用第一次的端点），不是出口是否残留：
  入口复位后残留无害，真正会害人的是「沿用」。 }
procedure TestRunCliDoesNotLeakProviderInjection;
var
  HomeA, HomeB, CfgPath, KeyFile, B, K, M, S: string;
  NameAnsi, ValAnsi: AnsiString;
  Rc: Integer;

  procedure SetHome(const AH: string);
  begin
    ValAnsi := AnsiString(AH);
    platform_env_set(PAnsiChar(NameAnsi), PAnsiChar(ValAnsi));
  end;

begin
  NameAnsi := 'CODE888_HOME';
  { A：含 provider 的 config —— 第一次调用会把端点写进进程级注入 }
  HomeA := PathJoinN([CfgBase(), 'rb60a-' + IntToStr(GetTickCount64 mod 1000000)]);
  MkdirAll(HomeA, PermDirDefault);
  KeyFile := PathJoinN([HomeA, 'provider.key']);
  WriteFileText(KeyFile, 'sk-rb60' + #10, PermDefault);
  Chmod(KeyFile, TFilePermission($180)); { 0600 }
  CfgPath := PathJoinN([HomeA, 'config.toml']);
  WriteFileText(CfgPath,
    'provider.base_url = "https://rb60.example/v1"' + #10 +
    'provider.key_file = "' + KeyFile + '"' + #10 +
    'provider.model = "rb60-model"' + #10, PermDefault);

  { B：干净 config（无 provider 键）——第二次调用不得看到 A 的值 }
  HomeB := PathJoinN([CfgBase(), 'rb60b-' + IntToStr(GetTickCount64 mod 1000000)]);
  MkdirAll(HomeB, PermDirDefault);
  WriteFileText(PathJoinN([HomeB, 'config.toml']),
    '[agent]' + #10 + 'max_rounds = 1' + #10, PermDefault);

  try
    SetHome(HomeA);
    Rc := RunCli(['session', 'list']);
    CheckEqual(Int64(0), Int64(Rc), 'session list with provider config -> 0');
    CheckTrue(InjectedOpenAIConfig(B, K, M, S),
      'first call injected (precondition): model=[' + M + ']');

    SetHome(HomeB);
    Rc := RunCli(['session', 'list']);
    CheckEqual(Int64(0), Int64(Rc), 'session list with clean config -> 0');
    CheckFalse(InjectedOpenAIConfig(B, K, M, S),
      'second call must not inherit first call injection (leak: model=[' +
      M + '] base=[' + B + '])');
  finally
    platform_env_unset(PAnsiChar(NameAnsi));
    try
      RemoveAll(HomeA);
      RemoveAll(HomeB);
    except
    end;
  end;
end;

var
  HomeOld, HomeTmp, LocalExclOld: string;
  RanOk: Boolean;

{ 0.3.0：doctor 的 provider model 行——此前 doctor 完全不读配置（自救命令跳过
  加载），于是配置里指向不存在的模型时它报全绿，用户跑起来才吃 provider 400。
  这条锁三件事：配置里的名字被读出来、目录外的名字被点名（passthrough 说明）、
  未配置时明确说 unset 而不是假装健康。 }
procedure TestDoctorProviderModelRow;
var
  CfgPath, LDetail: string;
  Cfg: TConfig;
  Diag: TDiagItemArray;
begin
  CfgPath := PathJoinN([CfgBase(), 'doctor-provider-model.toml']);
  WriteFileText(CfgPath,
    '[provider]' + #10 +
    'model = "definitely-not-a-builtin-model"' + #10, PermDefault);
  Cfg := TConfig.Create(CfgPath);
  try
    Diag := BuildDoctorDiag(ParamStr(0), '/nonexistent-home-64',
      '/nonexistent-cwd-64', Cfg);
    CheckTrue(System.Length(Diag) > 10, 'doctor exposes the provider model row');
    CheckTrue(Diag[10].Name = 'provider model', 'row name is stable');
    LDetail := Diag[10].Detail;
    CheckTrue(Pos('definitely-not-a-builtin-model', LDetail) > 0,
      'the configured name is read, not skipped: ' + LDetail);
    CheckTrue(Pos('not a builtin model', LDetail) > 0,
      'an off-catalog name is named explicitly: ' + LDetail);
    CheckTrue(Pos('code888 models', LDetail) > 0,
      'the row tells the user where to look next: ' + LDetail);
    { passthrough 是受支持的能力：不在目录里不等于这一行为红。 }
    CheckTrue(Diag[10].Ok, 'passthrough stays healthy');
  finally
    Cfg.Free;
  end;
  { 没有配置时明确说 unset，而不是静默 ok 无信息。 }
  Diag := BuildDoctorDiag(ParamStr(0), '/nonexistent-home-64',
    '/nonexistent-cwd-64');
  CheckTrue(Diag[10].Ok, 'unset model is healthy');
  CheckTrue(Pos('unset', Diag[10].Detail) > 0,
    'unset is stated, not silent: ' + Diag[10].Detail);
end;

begin
  { 套件级 HOME 隔离：本套件大量用例在进程内直调 RunCli，而 RunCli 会按
    Code888Home 读用户配置(~/.code888/config.toml)与会话库；开发者本机若
    有真实 provider 配置/同 id 会话，用例会被本机状态染红（实测 4 条 CLI
    门 provider mismatch：cli exit codes D22 / --format / --allow-deny /
    small provider assembly；隔离 HOME 后 243/0 全绿）。整轮改用临时 HOME，
    收尾恢复并清理。 }
  HomeOld := platform_env_get_str('HOME');
  HomeTmp := PathJoinN([GetTempDir, 'code888-phase1-home-' +
    IntToStr(GetTickCount64 mod 1000000)]);
  MkdirAll(HomeTmp, PermDirDefault);
  platform_env_set(PAnsiChar('HOME'), PAnsiChar(AnsiString(HomeTmp)));
  platform_env_unset(PAnsiChar('CODE888_HOME'));
  { R179：本机常驻 magpie:3425 时，零凭据用例必须仍能测 fake 回退；
    套件级排除 3425，避免真实本地端点污染 15 条 CLI/运行时门。 }
  LocalExclOld := platform_env_get_str('CODE888_LOCAL_EXCLUDE_PORTS');
  platform_env_set(PAnsiChar('CODE888_LOCAL_EXCLUDE_PORTS'),
    PAnsiChar(AnsiString('3425')));
  { seed via tick }
  T := TTestSuite.Create('code888.phase1');
  T.Test('core facade linked', @TestCoreFacadeLinked);
  T.Test('protocol types', @TestProtocolTypes);
  T.Test('fake provider deltas + fold', @TestFakeProviderDeltas);
  T.Test('runtime fold main path D21', @TestRuntimeEmptyTurn);
  T.Test('runtime requires bind', @TestRuntimeRequiresBind);
  T.Test('R830 turn guard text single-source', @TestTurnGuardTextSingleSource);
  T.Test('runtime persist turn writes jsonl', @TestRuntimePersistTurn);
  T.Test('runtime cancel writes session_state', @TestRuntimeCancelWritesEvent);
  T.Test('session events.jsonl persist D19', @TestSessionPersistEvents);
  T.Test('session LoadSessionById scan', @TestLoadSessionByIdScan);
  T.Test('cli parse', @TestCliParse);
  T.Test('cli resume missing exit 1', @TestCliResumeMissing);
  T.Test('cli resume corrupt exit 2', @TestCliResumeCorruptExit2);
  T.Test('cli continue empty exit 1', @TestCliContinueEmptyExit1);
  T.Test('cli continue ok exit 0', @TestCliContinueOk);
  T.Test('cli continue corrupt exit 2', @TestCliContinueCorruptExit2);
  T.Test('cli -s create and load', @TestCliSessionIdCreateAndLoad);
  T.Test('cli -s corrupt exit 2', @TestCliSessionIdCorruptExit2);
  T.Test('cli exit codes D22', @TestCliExits);
  T.Test('cli --config flag (M11)', @TestCliConfigFlag);
  T.Test('cli fetch config keys (K3)', @TestCliFetchConfigKeys);
  T.Test('cli --format (M11)', @TestCliM11Format);
  T.Test('cli --allow/--deny (M11)', @TestCliM11AllowDeny);
  T.Test('T23 CLI model selection', @TestT23CliModelSelection);
  T.Test('cli tools scope session flags (B176)', @TestCliToolsScopeSession);
  T.Test('cli build analyze perm ctx single point (M11/D-Deep7)', @TestBuildAnalyzePermissionContext);
  T.Test('cli session list format + parse (D19)', @TestSessionListFormat);
  T.Test('cli worktree parse (B154)', @TestWorktreeCliParse);
  T.Test('cli worktree pure format (B154)', @TestWorktreeCliPure);
  T.Test('cli export parse (k18)', @TestExportCliParse);
  T.Test('cli export guards (k18)', @TestExportCliGuards);
  T.Test('cli permission rules parse (P2 knife-1)', @TestPermissionRulesCliParse);
  T.Test('cli permission rules dispatch (P2 knife-1)', @TestPermissionRulesCliDispatch);
  T.Test('cli breakpoint parse (P3-bpcli)', @TestBreakpointCliParse);
  T.Test('cli breakpoint options (P3-bpcli)', @TestBreakpointOptionsParse);
  T.Test('P2-134 cli duplicate prefix single-source', @TestCliDuplicateTextSingleSource);
  T.Test('R711 cli duplicate globals single-source', @TestCliDuplicateGlobalsSingleSource);
  T.Test('P2-143 cli duplicate-direct single-source', @TestCliDuplicateDirectSingleSource);
  T.Test('P2-135 cli requires suffix single-source', @TestCliRequiresTextSingleSource);
  T.Test('P2-144 cli requires-direct single-source', @TestCliRequiresDirectSingleSource);
  T.Test('P2-145 cli session-required single-source', @TestCliSessionRequiredSingleSource);
  T.Test('P2-146 cli breakpoint-required single-source', @TestCliBreakpointRequiredSingleSource);
  T.Test('P2-147 cli mutex-pair single-source', @TestCliMutexPairSingleSource);
  T.Test('R703 cli export-switch duplicate single-source', @TestCliExportSwitchDuplicateSingleSource);
  T.Test('P2-148 cli domain-validity single-source', @TestCliDomainValiditySingleSource);
  T.Test('P2-149 cli daemon-port-invalid single-source', @TestCliDaemonPortInvalidSingleSource);
  T.Test('P2-136 cli unknown prefix single-source', @TestCliUnknownTextSingleSource);
  T.Test('R827 server-daemon err line single-source', @TestServerDaemonErrTextSingleSource);
  T.Test('R828 cli session err line single-source', @TestCliSessionErrLineSingleSource);
  T.Test('P2-137 cli uds-tcp mutex single-source', @TestCliUdsTcpMutexSingleSource);
  T.Test('P2-138 cli tcp pair single-source', @TestCliTcpPairSingleSource);
  T.Test('P2-139 cli port-invalid single-source', @TestCliPortInvalidSingleSource);
  T.Test('P2-140 cli unknown-endpoint single-source', @TestCliUnknownEndpointSingleSource);
  T.Test('P2-141 cli unknown-export-state single-source', @TestCliUnknownExportStateSingleSource);
  T.Test('P2-142 cli uds-path single-source', @TestCliUdsPathSingleSource);
  T.Test('cli breakpoint prescan (P3-bpcli)', @TestBreakpointPreScan);
  T.Test('cli breakpoint params json (P3-bpcli)', @TestBreakpointParamsJson);
  T.Test('cli breakpoint list text (P3-bpcli)', @TestBreakpointListText);
  T.Test('cli breakpoint dispatch (P3-bpcli)', @TestBreakpointCliDispatch);
  T.Test('cli jobs parse (P2-9)', @TestJobsCliParse);
  T.Test('cli jobs list text (P2-9)', @TestJobsListText);
  T.Test('cli jobs dispatch (P2-9)', @TestJobsCliDispatch);
  T.Test('cli turn cancel parse (P2-40)', @TestTurnCancelCliParse);
  T.Test('cli turn cancel params (P2-40)', @TestTurnCancelParamsJson);
  T.Test('cli turn cancel dispatch (P2-40)', @TestTurnCancelCliDispatch);
  T.Test('cli small provider assembly (P2 knife-12)', @TestSmallProviderAssembly);
  T.Test('cli worktree apply mode pure (B172)', @TestWorktreeApplyModePure);
  T.Test('cli worktree non-repo fail-closed (B155)', @TestWorktreeCliNonRepo);
  T.Test('cli worktree e2e (B154)', @TestWorktreeCliE2E);
  T.Test('cli worktree in-tree root (B158)', @TestWorktreeCliInsideWorktree);
  T.Test('runtime default perm ctx factory (M13 assemble)', @TestBuildDefaultPermissionContext);
  T.Test('runtime permission profile from config (M13/D-Deep7)', @TestPermissionProfileFromConfig);
  T.Test('permission profile without env view (D4)', @TestPermissionProfileWithoutEnv);
  T.Test('server trusted profile warning (B79)', @TestTrustedServerProfileWarning);
  T.Test('cli restore session workspace (M7xD19 knife-1)', @TestRestoreSessionWorkspace);
  T.Test('cli doctor (M11)', @TestCliM11Doctor);
  T.Test('cli doctor binary present (B25)', @TestCliDoctorBinaryPresent);
  T.Test('cli doctor diag rows (B64)', @TestCliDoctorDiag);
  T.Test('daemon limits snapshot line (F-H)', @TestDaemonLimitsSnapshotLine);
  T.Test('cli doctor row wording (B77)', @TestCliDoctorRowText);
  T.Test('cli safe port parse (B94)', @TestStrToUInt16Safe);
  T.Test('cli loopback address (B100)', @TestIsLoopbackAddress);
  T.Test('cli daemon options strict (B164)', @TestParseServerDaemonOptions);
  T.Test('R174 secret path redaction', @TestSecretDisplayPath);
  T.Test('cli lan bind class (M14-L5-2)', @TestLanBindClass);
  T.Test('cli lan dial host (M14-L5-2)', @TestLanDialHost);
  T.Test('cli lan non-loopback parity (M14-L5-2)', @TestLanBindIsNonLoopback);
  T.Test('cli tcp endpoint options (M14-L5-2 T-X2)', @TestParseTcpEndpointOptions);
  T.Test('cli tui uds override options (P2-15)', @TestParseTuiOptions);
  T.Test('cli tui uds override dispatch (P2-15)', @TestTuiUdsDispatch);
  T.Test('cli state options tcp (M14-L5-2 T-X2)', @TestParseStateOptionsTcp);
  T.Test('cli rewind options (T-32)', @TestParseRewindOptions);
  T.Test('cli replay options (R906)', @TestParseReplayOptions);
  T.Test('R913 verify repair options', @TestParseVerifyOptions);
  T.Test('cli completion (M11)', @TestCliM11Completion);
  T.Test('cli auto-discover config (M9 S3)', @TestCliAutoDiscoverConfig);
  T.Test('H15 user config not project layer', @TestCliUserConfigNotTreatedAsProject);
  T.Test('env allowlist schema consistency (D3)', @TestEnvAllowlistSchemaConsistency);
  T.Test('hub exec schema keys (L6)', @TestHubExecSchemaKeys);
  T.Test('cli session bad home fail-closed (B168)', @TestCliSessionBadHome);
  T.Test('cli analyze mid-turn persist fail-closed (B171)', @TestCliAnalyzeMidTurnPersistFailClosed);
  T.Test('cli render_mermaid schema (K38)', @TestCliRenderMermaidSchema);
  T.Test('cli status_line schema (K40)', @TestCliStatusLineSchema);
  T.Test('cli clipboard schema (K48)', @TestCliClipboardSchema);
  T.Test('cli analyze runs (M11)', @TestCliAnalyzeRuns);
  T.Test('cli analyze routing pure (L2-A D5)', @TestCliAnalyzeRoutingPure);
  T.Test('cli analyze turn err to exit (L2-A D7)', @TestCliAnalyzeTurnErrToExit);
  T.Test('P2-159 daemon turn texts single-source', @TestCliAnalyzeDaemonTurnTextsSingleSource);
  T.Test('cli local flag (L2-A D1)', @TestCliLocalFlag);
  T.Test('cli output-last-message stripped (B177)', @TestCliOutputLastMessageStripped);
  T.Test('cli analyze honors session flags (B178)', @TestCliAnalyzeHonorsSessionFlags);
  T.Test('cli analyze workspace resume guard (R168)', @TestCliAnalyzeWorkspaceGuard);
  T.Test('cli session flag scope (B179)', @TestCliSessionFlagScope);
  T.Test('cli analyze rejects foreign flags (B180)', @TestCliAnalyzeRejectsForeignFlags);
  T.Test('cli analyze provider (B186)', @TestCliAnalyzeProvider);
  T.Test('cli analyze provider drift (B188)', @TestCliAnalyzeProviderDrift);
  T.Test('cli exec context report text (B189)', @TestCliExecContextReportText);
  T.Test('cli completion words (B191)', @TestCliCompletionWords);
  T.Test('cli completion zsh (B192)', @TestCliCompletionZsh);
  T.Test('workflow cli parse (T-31)', @TestT31WorkflowParse);
  T.Test('workflow cli e2e (T-31)', @TestT31WorkflowCli);
  T.Test('session rewind cli e2e (T-32)', @TestT32RewindCli);
  T.Test('session recover cli e2e (T-32)', @TestT32JournalCli);
  T.Test('cli analyze help singleton (B181)', @TestCliAnalyzeHelpSingleton);
  T.Test('cli analyze version singleton (B182)', @TestCliAnalyzeVersionSingleton);
  T.Test('cli analyze empty prompt (B184)', @TestCliAnalyzeEmptyPrompt);
  T.Test('cli exec identity flags (M7xD19 knife-7)', @TestCliExecIdentityFlags);
  T.Test('tui trusted profile confirm (M7xD19 knife-8)', @TestConfirmTrustedProfile);
  T.Test('tui launch project roots resolve (R7)', @TestResolveProjectRoots);
  T.Test('tui launch presentation config resolve (t13r)', @TestLaunchPresentation);
  T.Test('runtime apply config (M8/M9)', @TestRuntimeApplyConfig);
  T.Test('runtime apply config defaults (M8/M9)', @TestRuntimeApplyConfigDefaults);
  T.Test('runtime exec timeout config (S12)', @TestRuntimeExecTimeoutConfig);
  T.Test('runtime exec cancel mid-run kills (B65)', @TestRuntimeExecCancelMidRun);
  T.Test('runtime turn completion states (B66)', @TestRuntimeTurnCompletionStates);
  T.Test('runtime sandbox mode parse single point (D29)', @TestSandboxModeParse);
  T.Test('runtime exec context compare (M7xD19 knife-4)', @TestCompareResumeExecContext);
  T.Test('runtime logical root assembly (M7xD19 knife-5)', @TestLogicalRootAssembly);
  T.Test('runtime canonical root symlink guard (M7xD19 knife-6)', @TestCanonicalRootAssembly);
  T.Test('runtime invalid tool input (S11)', @TestRuntimeInvalidToolInput);
  T.Test('R924 runtime malformed tool input', @TestRuntimeMalformedToolInput);
  T.Test('R924 malformed input skips approval', @TestRuntimeMalformedToolInputNoConfirm);
  T.Test('R925 runtime incomplete tool input', @TestRuntimeIncompleteToolInput);
  T.Test('R927 content filter fails turn', @TestR927ContentFilterFailsTurn);
  T.Test('R929 length truncated text fails turn', @TestR929LengthTruncatedTextFailsTurn);

  T.Test('runtime tools inject (Phase 3)', @TestRuntimeToolsInject);
  T.Test('runtime tool exec loop (S3)', @TestRuntimeToolExecLoop);
  T.Test('runtime subagent nested turn (S32)', @TestRuntimeSubagentFlow);
  T.Test('runtime subagent deny feedback (B85)', @TestRuntimeSubagentDenyFeedback);
  T.Test('runtime subagent plan audit (B86)', @TestRuntimeSubagentPlanAudit);
  T.Test('runtime subagent confirm ladder (B87)', @TestRuntimeSubagentConfirmLadder);
  T.Test('runtime subagent cancel mid drain (B62)', @TestRuntimeSubagentCancelMidDrain);
  T.Test('runtime plan confirm (B3b)', @TestRuntimePlanConfirm);
  T.Test('runtime main confirm ladder (B88)', @TestRuntimeMainConfirmLadder);
  T.Test('K73 drain measures multi think windows', @TestK73DrainMultiThinkWindows);
  T.Test('K75 retry hint clamped', @TestK75RetryHintClamped);
  T.Test('K72 subagent break retries succeeds', @TestK72SubagentBreakRetriesSucceeds);
  T.Test('K72 subagent break budget exhausted', @TestK72SubagentBreakBudgetExhausted);
  T.Test('K72 subagent non-transport not retried', @TestK72SubagentNonTransportNotRetried);
  T.Test('K78 resilient first try ok', @TestK78ResilientFirstTryOk);
  T.Test('R927 k78 content filter', @TestK78ResilientContentFilter);
  T.Test('R929 k78 truncated text', @TestK78ResilientTruncatedText);
  T.Test('K78 resilient fold error no retry', @TestK78ResilientFoldErrorNoRetry);
  T.Test('K78 resilient transport retry then ok', @TestK78ResilientTransportRetryThenOk);
  T.Test('K78 run text no tools placeholder', @TestK78RunTextNoToolsPlaceholder);
  T.Test('K78 run text budget gate', @TestK78RunTextBudgetGate);
  T.Test('subagent plan audit payload shapes (B128)', @TestPlanAuditPayloadShapes);
  T.Test('subagent async turn cancel legs (B128)', @TestAsyncTurnCancelLegs);
  T.Test('K78 run text unknown tool loop', @TestK78RunTextUnknownToolLoop);
  T.Test('K79 hook payload tool builders', @TestK79HookPayloadToolBuilders);
  T.Test('K79 hook payload session budget', @TestK79HookPayloadSessionBudget);
  T.Test('K80 queue bookkeeping', @TestK80QueueBookkeeping);
  T.Test('K80 rebuild from events', @TestK80RebuildFromEvents);
  T.Test('R708 rebuild dup empty', @TestK80RebuildDupEmpty);
  T.Test('K83 retry note text', @TestK83RetryNoteText);
  T.Test('K83 retry note error path', @TestK83RetryNoteErrorPath);
  T.Test('K83 retry note transport path', @TestK83RetryNoteTransportPath);
  T.Test('K88 retry remain now', @TestK88RetryRemainNow);
  T.Test('K88 snapshot remain projection', @TestK88SnapshotRemainProjection);
  T.Test('K85 set session title', @TestK85SetSessionTitle);
  T.Test('runtime file facts partial failure', @TestRuntimeFactsPartial);
  T.Test('runtime file facts fulfilled error', @TestRuntimeFactsFulfilledError);
  T.Test('runtime file facts empty error', @TestRuntimeFactsEmptyError);
  T.Test('runtime file facts dry run', @TestRuntimeFactsDryRun);
  T.Test('runtime file facts denied', @TestRuntimeFactsDenied);
  T.Test('runtime file facts success', @TestRuntimeFactsSuccess);
  T.Test('runtime file facts consecutive writes', @TestRuntimeFactsConsecutive);
  T.Test('runtime file facts truncated body', @TestRuntimeFactsTruncated);
  T.Test('runtime tool permission denied (S3)', @TestRuntimeToolPermissionDenied);
  T.Test('runtime tool parallel exec (S5)', @TestRuntimeToolParallelExec);
  T.Test('runtime tool write not parallel (S5)', @TestRuntimeToolWriteNotParallel);
  T.Test('runtime tool confirm approved (S10)', @TestRuntimeToolConfirmApproved);
  T.Test('runtime tool confirm denied (S10)', @TestRuntimeToolConfirmDenied);
  T.Test('runtime tool confirm cached (S10)', @TestRuntimeToolConfirmCached);
  T.Test('runtime tool confirm always settles (S10/F-F)', @TestRuntimeToolConfirmAlwaysSettles);
  T.Test('runtime always does not cover high risk (R-B34)', @TestRuntimeAlwaysDoesNotCoverHighRisk);
  T.Test('approval concurrency (R-B43)', @TestRB43ApprovalConcurrency);
  T.Test('runtime once confirm not cached (R-B35)', @TestRuntimeOnceConfirmNotCached);
  T.Test('runtime non-exec always settles (R-B36)', @TestRuntimeNonExecAlwaysSettles);
  T.Test('runtime non-exec always scoped by path (R-B36)', @TestRuntimeNonExecAlwaysScopedByPath);
  T.Test('runtime tool confirm callback fail (S10)', @TestRuntimeToolConfirmCallbackFail);
  T.Test('runtime budget tokens (M8 S11)', @TestRuntimeBudgetTokensExhausted);
  T.Test('runtime input queue admit/run order (M8 ①)', @TestRuntimeQueueAdmitRunOrder);
  T.Test('runtime input queue events (M8 ①)', @TestRuntimeQueueEvents);
  T.Test('runtime input queue cancel preserves (M8 ①)', @TestRuntimeQueueCancelPreserves);
  T.Test('runtime input queue restore (M8 ①)', @TestRuntimeQueueRestore);
  T.Test('runtime input queue runturn compat (M8 ①)', @TestRuntimeQueueRunTurnCompat);
  T.Test('runtime budget weighted (M8 ②)', @TestRuntimeBudgetWeighted);
  T.Test('runtime budget warn event (M8 ②)', @TestRuntimeBudgetWarnEvent);
  T.Test('runtime budget warn once per turn (M8 ②)', @TestRuntimeBudgetWarnOnce);
  T.Test('runtime budget tools (M8 S11)', @TestRuntimeBudgetToolsExhausted);
  T.Test('runtime provider error to failed (M8 S12)', @TestRuntimeProviderErrorToFailed);
  T.Test('runtime step limit (M8 S13)', @TestRuntimeStepLimit);
  T.Test('turn host-lacks text single-source (P2-104)', @TestTurnHostLacksTextSingleSource);
  T.Test('turn subhost-nil text single-source (P2-108)', @TestTurnSubHostNilTextSingleSource);
  T.Test('runtime doom-loop ask stop (M8 ③)', @TestRuntimeDoomLoopAskStop);
  T.Test('runtime doom-loop ask continue (M8 ③)', @TestRuntimeDoomLoopAskContinue);
  T.Test('runtime doom-loop no callback stops (M8 ③)', @TestRuntimeDoomLoopNoCallbackStops);
  T.Test('runtime subagent registry (M8 ④)', @TestRuntimeSubagentRegistry);
  T.Test('runtime subagent registry fail (M8 ④)', @TestRuntimeSubagentRegistryFail);
  T.Test('K77 subagent registry lifecycle', @TestK77RegistryLifecycle);
  T.Test('K77 subagent registry end states', @TestK77RegistryEndStates);
  T.Test('K77 subagent registry bounds+reset', @TestK77RegistryBoundsReset);
  T.Test('runtime pre-tool blocked (M10 S4)', @TestRuntimePreToolBlocked);
  T.Test('runtime pre-tool blocked w/ external executor (M10 §3.2)', @TestRuntimePreToolBlockedWithExecutor);
  T.Test('runtime pre-tool stop (M10 S4)', @TestRuntimePreToolStop);
  T.Test('runtime hook config (M10 S5)', @TestRuntimeHookConfig);
  T.Test('runtime retry rate limited (M8 S14)', @TestRuntimeRetryRateLimitedSucceeds);
  T.Test('runtime retry transport (M8 S14)', @TestRuntimeRetryTransportSucceeds);
  T.Test('K71 stream break retries succeeds', @TestRuntimeStreamBreakRetriesSucceeds);
  T.Test('K71 stream break budget exhausted', @TestRuntimeStreamBreakBudgetExhausted);
  T.Test('K71 non-transport break not retried', @TestRuntimeStreamBreakNonTransportNotRetried);
  T.Test('runtime retry context overflow no (M8 S14)', @TestRuntimeRetryContextOverflowFails);
  T.Test('runtime retry event retry-after (M8 S14)', @TestRuntimeRetryRetryAfterEvent);
  T.Test('runtime retry backoff cap event (M8 S14)', @TestRuntimeRetryBackoffCapEvent);
  T.Test('runtime retry cancel during backoff (M8 S14)', @TestRuntimeRetryCancelledDuringBackoff);
  T.Test('runtime retry re-infer (M8 S14)', @TestRuntimeRetryReInfer);
  T.Test('runtime retry exhausted (M8 S14)', @TestRuntimeRetryExhausted);
  T.Test('runtime compaction disabled (M8 S15)', @TestRuntimeCompactionDisabled);
  T.Test('runtime compaction succeeds (M8 S15)', @TestRuntimeCompactionSucceeds);
  T.Test('runtime compaction exhausted (M8 S15)', @TestRuntimeCompactionExhausted);
  T.Test('runtime compaction summary fails (M8 S15)', @TestRuntimeCompactionSummaryFails);
  T.Test('runtime compaction cancel mid summary (B63)', @TestRuntimeCompactionCancelMidSummary);
  T.Test('runtime stream observer main (M8 S16)', @TestRuntimeStreamObserverMain);
  T.Test('runtime stream observer re-infer (M8 S16)', @TestRuntimeStreamObserverReInfer);
  T.Test('runtime stream observer compaction (M8 S16)', @TestRuntimeStreamObserverCompaction);
  T.Test('runtime hooks session start/end (M10 S2)', @TestHooksSessionStartEnd);
  T.Test('runtime hooks budget exhausted (M10 S2)', @TestHooksBudgetExhausted);
  T.Test('runtime hooks pre/post order (M10 S2)', @TestHooksPrePostOrder);
  T.Test('R832 hook kind text single-source', @TestHookKindTextSingleSource);
  T.Test('runtime hooks denied no fire (M10 S2)', @TestHooksDeniedNoFire);

  { R-B3 刀 3：config → 装配注入（失败优先 + 负控） }
  T.Test('doctor provider model row is honest', @TestDoctorProviderModelRow);
  T.Test('RB3 apply provider config', @TestApplyProviderConfig);
  { R-B60：注入必须可清除，且不得跨 RunCli 调用存活 }
  T.Test('R-B60 provider injection clearable', @TestProviderInjectionClearable);
  T.Test('R-B60 RunCli does not leak injection', @TestRunCliDoesNotLeakProviderInjection);
  RanOk := T.Run;
  if LocalExclOld = '' then
    platform_env_unset(PAnsiChar('CODE888_LOCAL_EXCLUDE_PORTS'))
  else
    platform_env_set(PAnsiChar('CODE888_LOCAL_EXCLUDE_PORTS'),
      PAnsiChar(AnsiString(LocalExclOld)));
  if HomeOld = '' then
    platform_env_unset(PAnsiChar('HOME'))
  else
    platform_env_set(PAnsiChar('HOME'), PAnsiChar(HomeOld));
  try
    RemoveAll(HomeTmp);
  except
  end;
  CleanupTempPaths;
  if not RanOk then
    Halt(1);
end.
