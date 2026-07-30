program test_phase1;
{**
 * Phase 1 必绿子集 — 使用 nextpas.core.test（TTestSuite + Check*）。
 *}

{$I nextpas.core.settings.inc}

uses
  Classes,
  SysUtils,
  nextpas.core.base,
  nextpas.core.test,
  code888.protocol,
  code888.session,
  code888.provider,
  code888.provider.fake,
  code888.runtime,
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
  CheckEqual('user', RoleToStr(M.Role), 'Message role str');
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

procedure TestFakeProvider;
var
  Fake: TFakeProvider;
  Prov: TLLMProvider;
  Stream: TStream;
  Models: specialize TArray<TLLMModel>;
  Msgs: array of TLLMMessage;
  Tools: array of TLLMToolSpec;
  Body: string;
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
  Msgs[0].Role := 'user';
  Msgs[0].Content := 'ping';
  SetLength(Tools, 0);
  Stream := Prov.ChatCompletion(Msgs, Tools);
  try
    Body := ReadStreamToString(Stream);
    CheckEqual('fake-reply', Body, 'ChatCompletion stream body');
    Check(Stream.Size > 0, 'stream non-empty');
  finally
    Stream.Free;
  end;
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
    CheckEqual('hello-from-fake', Last.Parts[0].Text, 'assistant text from fake');
    Check(Sess.EventCount >= 2, 'events appended');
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
  Rest: TStringArray;
  Rc: Integer;
begin
  Rc := ParseCliCommand(['version'], Cmd, Rest);
  CheckEqual(Int64(0), Int64(Rc), 'parse version rc');
  CheckEqual(Ord(ccVersion), Ord(Cmd), 'parse version cmd');
  Rc := ParseCliCommand(['analyze', 'x'], Cmd, Rest);
  CheckEqual(Int64(0), Int64(Rc), 'parse analyze rc');
  CheckEqual(Ord(ccAnalyze), Ord(Cmd), 'parse analyze cmd');
  CheckEqual(Int64(1), Int64(Length(Rest)), 'analyze rest len');
  Rc := ParseCliCommand(['bogus'], Cmd, Rest);
  CheckEqual(Int64(1), Int64(Rc), 'parse unknown rc');
  CheckEqual(Ord(ccUnknown), Ord(Cmd), 'parse unknown cmd');
end;

begin
  T := TTestSuite.Create('code888.phase1');
  T.Test('core facade linked', @TestCoreFacadeLinked);
  T.Test('protocol types', @TestProtocolTypes);
  T.Test('fake provider D22', @TestFakeProvider);
  T.Test('runtime empty turn D21', @TestRuntimeEmptyTurn);
  T.Test('runtime requires bind', @TestRuntimeRequiresBind);
  T.Test('cli parse', @TestCliParse);
  T.Test('cli exit codes D22', @TestCliExits);
  if not T.Run then
    Halt(1);
end.
