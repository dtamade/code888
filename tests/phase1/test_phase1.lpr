program test_phase1;
{**
 * Phase 1 必绿子集 + protocol 主路径 + session 落盘烟测。
 *}

{$I nextpas.core.settings.inc}

uses
  nextpas.core.base,
  nextpas.core.fs,
  nextpas.core.platform.env,
  nextpas.core.test,
  nextpas.core.text.conv,
  nextpas.core.time,
  code888.protocol,
  code888.session,
  code888.provider,
  code888.provider.fake,
  code888.runtime,
  code888.tools,
  code888.cli,
  code888.version;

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
  CheckEqual('0.1.0', CODE888_VERSION, 'code888 version const');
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
    CheckEqual(Ord(asIdle), Ord(Rt.AgentState), 'start Idle');
    Rt.RunTurnText('user says hi');
    CheckEqual(Ord(asIdle), Ord(Rt.AgentState), 'end Idle after turn');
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
    CheckEqual(Ord(asCancelled), Ord(Rt.AgentState), 'Cancel -> Cancelled');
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

procedure TestSessionPersistEvents;
var
  Home, WKey: string;
  Sess, Sess2: TSession;
  Ev: TEvent;
  N: Integer;
  Path: string;
begin
  Home := PathJoin2(GetTempDir, 'code888-test-home-' + IntToStr(Integer(GetTickCount64 mod 1000000)));
  WKey := EncodeWorkspaceKey('/tmp/ws-demo');
  Sess := TSession.Create('s-persist', '/tmp/ws-demo');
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
  Sess2 := TSession.Create('s-persist', '/tmp/ws-demo');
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

procedure TestCliExits;
begin
  CheckEqual(Int64(0), Int64(RunCli(['version'])), 'version -> 0');
  CheckEqual(Int64(0), Int64(RunCli(['--help'])), 'help -> 0');
  CheckEqual(Int64(0), Int64(RunCli([])), 'no args help -> 0');
  CheckEqual(Int64(1), Int64(RunCli(['no-such-cmd'])), 'unknown -> 1');
  CheckEqual(Int64(2), Int64(RunCli(['analyze', 'foo'])), 'analyze stub -> 2');
  CheckEqual(Int64(2), Int64(RunCli(['server', 'lsp'])), 'server lsp stub -> 2');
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
  Home := PathJoin2(GetTempDir, 'code888-rt-persist-' + IntToStr(Integer(GetTickCount64 mod 1000000)));
  WKey := EncodeWorkspaceKey('/ws/rt');
  ClearProviderRegistry;
  EnsureFakeRegistered('persist-fold-reply');
  Sess := TSession.Create('rt-sess', '/ws/rt');
  Rt := TRuntime.Create;
  try
    Rt.BindSession(Sess, False);
    Rt.SetProvider(ResolveProvider('fake'));
    Rt.EnableSessionPersist(Home, WKey);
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
  Home := PathJoin2(GetTempDir, 'code888-cli-corr-' + IntToStr(Integer(GetTickCount64 mod 1000000)));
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
  Home := PathJoin2(GetTempDir, 'code888-byid-' + IntToStr(Integer(GetTickCount64 mod 1000000)));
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
  Home := PathJoin2(GetTempDir, 'code888-cli-c-empty-' +
    IntToStr(Integer(GetTickCount64 mod 1000000)));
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

  Home := PathJoin2(GetTempDir, 'code888-cli-c-ok-' +
    IntToStr(Integer(GetTickCount64 mod 1000000)));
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
  Home := PathJoin2(GetTempDir, 'code888-cli-c-corr-' +
    IntToStr(Integer(GetTickCount64 mod 1000000)));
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

  Home := PathJoin2(GetTempDir, 'code888-cli-s-' +
    IntToStr(Integer(GetTickCount64 mod 1000000)));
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
  Home := PathJoin2(GetTempDir, 'code888-cli-s-corr-' +
    IntToStr(Integer(GetTickCount64 mod 1000000)));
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
  Home := PathJoin2(GetTempDir, 'code888-rt-cancel-' + IntToStr(Integer(GetTickCount64 mod 1000000)));
  WKey := EncodeWorkspaceKey('/ws/rt');
  ClearProviderRegistry;
  EnsureFakeRegistered('cancel-test');
  Sess := TSession.Create('cancel-sess', '/ws/rt');
  Rt := TRuntime.Create;
  try
    Rt.BindSession(Sess, False);
    Rt.SetProvider(ResolveProvider('fake'));
    Rt.EnableSessionPersist(Home, WKey);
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
  CheckEqual(6, Length(Names), '6 tools');

  Home := PathJoin2(GetTempDir, 'code888-rt-tools-' + IntToStr(Integer(GetTickCount64 mod 1000000)));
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
    Rt.EnableSessionPersist(Home, WKey);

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

begin
  { seed via tick }
  T := TTestSuite.Create('code888.phase1');
  T.Test('core facade linked', @TestCoreFacadeLinked);
  T.Test('protocol types', @TestProtocolTypes);
  T.Test('fake provider deltas + fold', @TestFakeProviderDeltas);
  T.Test('runtime fold main path D21', @TestRuntimeEmptyTurn);
  T.Test('runtime requires bind', @TestRuntimeRequiresBind);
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

  T.Test('runtime tools inject (Phase 3)', @TestRuntimeToolsInject);

  if not T.Run then
  if not T.Run then
    Halt(1);
end.
