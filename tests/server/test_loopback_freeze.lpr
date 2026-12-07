{ Loopback freeze golden (P01): frozen wire for codelink888 localhost client.

  Scope: UDS primary + TCP-loopback fallback + HTTP /rpc (+healthz/readyz
  boundary). stdio explicitly OUT-OF-SCOPE (contract, not code).
  Auth gate unchanged: only code888/auth + code888/hello are pre-auth.
  Hello policy: server always answers truthfully (never fails on version
  mismatch; negotiation is the CLIENT's job).

  Shape assertions tolerate timestamps/ids (Pos-based, no wall-clock). }
program test_loopback_freeze;

{$I nextpas.core.settings.inc}

uses
  nextpas.core.thread.init,
  nextpas.core.base,
  nextpas.core.fs,
  nextpas.core.json,
  nextpas.core.json.types,
  nextpas.core.json.value,
  nextpas.core.errors,
  nextpas.core.test,
  nextpas.core.net,
  nextpas.core.net.intf,
  nextpas.core.net.sync,
  nextpas.core.thread,
  nextpas.core.thread.pool,
  nextpas.core.sync,
  nextpas.core.sync.intf,
  nextpas.core.time,
  nextpas.core.time.base,
  nextpas.core.text.conv,
  nextpas.core.system.sysutils,
  nextpas.core.http.intf,
  nextpas.core.http.server,
  nextpas.core.http.router,
  nextpas.core.platform.thread,
  code888.version,
  code888.server.rpc,
  code888.server.agent,
  code888.server.gate,
  code888.server.daemon,
  code888.server.schema,
  code888.server.http,
  test_daemon_fixture;

function HandleOnce(const AServer: TAgentServer; const AReqJson: string;
  out AResp: TJsonRpcMessage): Boolean;
var
  LDec: TJsonRpcDecodeResult;
  LHas: Boolean;
  LStop: Boolean;
begin
  LDec := DecodeJsonRpcMessage(AReqJson);
  CheckTrue(LDec.Ok, 'freeze req decodes: ' + Copy(AReqJson, 1, 80));
  LHas := False;
  LStop := False;
  AServer.Handle(LDec.Msg, AResp, LHas, LStop);
  Result := LHas;
end;

function ReqJson(const AId, AMethod, AParams: string): string;
begin
  Result := EncodeJsonRpcMessage(MakeJsonRpcRequest(AId, AMethod, AParams));
end;

procedure CheckHelloResult(const AResultJson: string);
var
  Root, V: TJsonValue;
begin
  Root := JsonParse(AResultJson).Root;
  CheckTrue(Root.IsObject, 'hello result object');
  V := Root.ObjectGet('protocolVersion');
  CheckTrue(V.IsValid and (V.Kind = jnkInt), 'hello protocolVersion int');
  CheckEqual(Int64(1), V.AsInt, 'hello protocolVersion=1 frozen');
  V := Root.ObjectGet('serverVersion');
  CheckTrue(V.IsValid and (V.Kind = jnkString), 'hello serverVersion string');
  CheckEqual(CODE888_VERSION, V.AsStr.ToString, 'hello serverVersion=product');
  V := Root.ObjectGet('methods');
  CheckTrue(V.IsValid and (V.Kind = jnkInt), 'hello methods int');
  CheckTrue(V.AsInt >= 27, 'hello methods>=27 frozen count');
end;

procedure TestHelloPreAuthNoToken;
var
  G: TSessionGateTable;
  S: TAgentServer;
  R: TJsonRpcMessage;
begin
  G := TSessionGateTable.Create;
  try
    S := TAgentServer.Create(TestTempHome('freeze-hello'),
      nil, G, nil, '', nil);
    try
      CheckTrue(HandleOnce(S, ReqJson('h1', 'code888/hello',
        '{"protocolVersion":1}'), R), 'hello responds');
      CheckTrue(R.Kind = rkResult, 'hello pre-auth result, no token');
      CheckHelloResult(R.Result);
    finally
      S.Free;
    end;
  finally
    G.Free;
  end;
end;

procedure TestHelloPreAuthWithToken;
var
  G: TSessionGateTable;
  S: TAgentServer;
  R: TJsonRpcMessage;
begin
  G := TSessionGateTable.Create;
  try
    S := TAgentServer.Create(TestTempHome('freeze-hello-tok'),
      nil, G, nil, 'secret', nil);
    try
      CheckTrue(HandleOnce(S, ReqJson('h1', 'code888/hello',
        '{"protocolVersion":1,"client":"codelink888"}'), R), 'hello responds authed-conn');
      CheckTrue(R.Kind = rkResult, 'hello pre-auth result with token set');
      CheckHelloResult(R.Result);
      CheckTrue(HandleOnce(S, ReqJson('p1', 'code888/control/ping', '{}'), R), 'ping responds');
      CheckTrue((R.Kind = rkError) and (R.Error.Code = -32001), 'ping still gated -32001');
    finally
      S.Free;
    end;
  finally
    G.Free;
  end;
end;

procedure TestHelloMismatchTruthful;
var
  G: TSessionGateTable;
  S: TAgentServer;
  R: TJsonRpcMessage;
begin
  G := TSessionGateTable.Create;
  try
    S := TAgentServer.Create(TestTempHome('freeze-mismatch'),
      nil, G, nil, 'secret', nil);
    try
      CheckTrue(HandleOnce(S, ReqJson('h9', 'code888/hello',
        '{"protocolVersion":999}'), R), 'mismatch responds');
      CheckTrue((R.Kind = rkError) and (R.Error.Code = -32602),
        'future protocol rejected -32602 (LR-40)');
      CheckTrue(Pos('unsupported protocolVersion', R.Error.Message) > 0,
        'future protocol names the reason');
      CheckTrue(HandleOnce(S, ReqJson('h0', 'code888/hello',
        '{}'), R), 'missing version responds');
      CheckTrue((R.Kind = rkError) and (R.Error.Code = -32602), 'missing version -32602');
      CheckTrue(HandleOnce(S, ReqJson('hs', 'code888/hello',
        '{"protocolVersion":"1"}'), R), 'string version responds');
      CheckTrue((R.Kind = rkError) and (R.Error.Code = -32602), 'string version -32602');
    finally
      S.Free;
    end;
  finally
    G.Free;
  end;
end;

procedure TestSchemaRegistersHello;
var
  Txt: string;
  Root, Methods: TJsonValue;
  I: Integer;
  Found: Boolean;
  Item, Name: TJsonValue;
begin
  Txt := BuildServerSchema;
  CheckTrue(Pos('"code888/hello"', Txt) > 0, 'schema has hello method');
  CheckTrue(Pos('"protocolVersion"', Txt) > 0, 'schema has protocolVersion param');
  CheckTrue(Pos('"HelloInfo"', Txt) > 0, 'schema has HelloInfo result');
  CheckTrue(Pos('"code888/auth"', Txt) > 0, 'schema still has auth');
  Root := JsonParse(Txt).Root;
  Methods := Root.ObjectGet('methods');
  CheckTrue(Methods.IsValid and (Methods.Kind = jnkArray), 'schema methods array');
  Found := False;
  for I := 0 to Methods.ArrayLen - 1 do
  begin
    Item := Methods.ArrayGet(I);
    Name := Item.ObjectGet('name');
    if Name.IsValid and (Name.Kind = jnkString) and
      (Name.AsStr.ToString = 'code888/hello') then
      Found := True;
  end;
  CheckTrue(Found, 'hello in methods array');
  CheckTrue(Methods.ArrayLen >= 27, 'methods count>=27 frozen');
end;

procedure TestAuthGateUnchanged;
var
  G: TSessionGateTable;
  S: TAgentServer;
  R: TJsonRpcMessage;
begin
  G := TSessionGateTable.Create;
  try
    S := TAgentServer.Create(TestTempHome('freeze-gate'),
      nil, G, nil, 'secret', nil);
    try
      CheckTrue(HandleOnce(S, ReqJson('a0', 'code888/control/status', ''), R), 'status responds');
      CheckTrue((R.Kind = rkError) and (R.Error.Code = -32001), 'status gated -32001');
      CheckTrue(HandleOnce(S, ReqJson('a0', 'code888/session/create',
        '{"id":"g1","root":"/tmp"}'), R), 'create responds');
      CheckTrue((R.Kind = rkError) and (R.Error.Code = -32001), 'create gated -32001');
      CheckTrue(HandleOnce(S, ReqJson('a1', 'code888/auth',
        '{"token":"wrong"}'), R), 'wrong auth responds');
      CheckTrue((R.Kind = rkError) and (R.Error.Code = -32001), 'wrong token -32001');
      CheckTrue(HandleOnce(S, ReqJson('a2', 'code888/auth',
        '{"token":"secret"}'), R), 'auth responds');
      CheckTrue(R.Kind = rkResult, 'auth ok');
      CheckTrue(HandleOnce(S, ReqJson('a3', 'code888/control/ping', '{}'), R), 'ping responds');
      CheckTrue(R.Kind = rkResult, 'ping ok after auth');
      CheckTrue(Pos('pong', R.Result) > 0, 'ping pong shape');
    finally
      S.Free;
    end;
  finally
    G.Free;
  end;
end;

procedure TestFrozenWireDirect;
var
  G: TSessionGateTable;
  S: TAgentServer;
  R: TJsonRpcMessage;
  Sid: string;
begin
  Sid := 'frz-' + IntToStr(GetTickCount64);
  G := TSessionGateTable.Create;
  try
    S := TAgentServer.Create(TestTempHome('freeze-wire'),
      nil, G, nil, '', nil);
    try
      CheckTrue(HandleOnce(S, ReqJson('c1', 'code888/session/create',
        '{"id":"' + Sid + '","root":"/tmp"}'), R), 'create responds');
      CheckTrue(R.Kind = rkResult, 'create result');
      CheckTrue(Pos(Sid, R.Result) > 0, 'create echoes id');
      CheckTrue(HandleOnce(S, ReqJson('t1', 'code888/turn/run',
        '{"sessionId":"' + Sid + '","text":"hi"}'), R), 'turn responds');
      CheckTrue(R.Kind = rkResult, 'turn result');
      CheckTrue(Pos('assistant', R.Result) > 0, 'turn assistant shape');
      CheckTrue(HandleOnce(S, ReqJson('x1', 'code888/turn/cancel',
        '{"sessionId":"' + Sid + '"}'), R), 'cancel responds');
      CheckTrue(R.Kind = rkResult, 'cancel null shape');
      CheckTrue(HandleOnce(S, ReqJson('s1', 'code888/state/get',
        '{"sessionId":"' + Sid + '"}'), R), 'state responds');
      CheckTrue(R.Kind = rkResult, 'state result');
      CheckTrue(Pos('messages', R.Result) > 0, 'state messages shape');
      CheckTrue(HandleOnce(S, ReqJson('d1', 'code888/approval/decide',
        '{"sessionId":"' + Sid + '","key":"k1","approved":true}'), R), 'approval responds');
      CheckTrue(R.Kind = rkResult, 'approval first wins');
      CheckTrue(Pos('true', R.Result) > 0, 'approval approved shape');
      CheckTrue(HandleOnce(S, ReqJson('d2', 'code888/approval/decide',
        '{"sessionId":"' + Sid + '","key":"k1","approved":false}'), R), 'approval race responds');
      CheckTrue((R.Kind = rkError) and (R.Error.Code = -32602), 'approval race -32602');
      CheckTrue(HandleOnce(S, ReqJson('p1', 'code888/control/status', ''), R), 'status responds');
      CheckTrue(R.Kind = rkResult, 'status result');
      CheckTrue(Pos('"version"', R.Result) > 0, 'status version shape');
    finally
      S.Free;
    end;
  finally
    G.Free;
  end;
end;

procedure FreezeServeAuth;
var
  C: ITcpStream;
begin
  C := GListener.Accept;
  if C <> nil then
    ServeAgentConnection(C, GHome, GTestGates, 'sekret-token');
end;

procedure TestFrozenWireTcp;
var
  C: TClient;
  D: TJsonRpcDecodeResult;
  Rq, Rs, Sid: string;
  Pool: IThreadPool;
begin
  Sid := 'tcp-' + IntToStr(GetTickCount64);
  GListener := TcpListen('127.0.0.1', 0);
  Pool := CreateThreadPool(2);
  try
    Pool.Submit(@FreezeServeAuth);
    ClientOpen(C, TestTempHome('freeze-tcp'));
    Rq := '{"jsonrpc":"2.0","id":"h1","method":"code888/hello","params":{"protocolVersion":1}}';
    Rs := ClientSend(C, Rq);
    D := DecodeJsonRpcMessage(Rs);
    CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'tcp hello pre-auth result');
    CheckTrue(Pos('"protocolVersion":1', D.Msg.Result) > 0, 'tcp hello version frozen');
    Rs := ClientSend(C, '{"jsonrpc":"2.0","id":"p0","method":"code888/control/ping"}');
    D := DecodeJsonRpcMessage(Rs);
    CheckTrue(D.Ok and (D.Msg.Kind = rkError) and (D.Msg.Error.Code = -32001), 'tcp ping gated');
    Rs := ClientSend(C, '{"jsonrpc":"2.0","id":"a1","method":"code888/auth","params":{"token":"sekret-token"}}');
    D := DecodeJsonRpcMessage(Rs);
    CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'tcp auth ok');
    Rs := ClientSend(C, '{"jsonrpc":"2.0","id":"c1","method":"code888/session/create","params":{"id":"' + Sid + '","root":"/tmp"}}');
    D := DecodeJsonRpcMessage(Rs);
    CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'tcp create result');
    Rs := ClientSend(C, '{"jsonrpc":"2.0","id":"t1","method":"code888/turn/run","params":{"sessionId":"' + Sid + '","text":"hi"}}');
    D := DecodeJsonRpcMessage(Rs);
    CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'tcp turn result');
    CheckTrue(Pos('assistant', D.Msg.Result) > 0, 'tcp turn assistant');
    Rs := ClientSend(C, '{"jsonrpc":"2.0","id":"x1","method":"code888/turn/cancel","params":{"sessionId":"' + Sid + '"}}');
    D := DecodeJsonRpcMessage(Rs);
    CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'tcp cancel null');
    Rs := ClientSend(C, '{"jsonrpc":"2.0","id":"s1","method":"code888/state/get","params":{"sessionId":"' + Sid + '"}}');
    D := DecodeJsonRpcMessage(Rs);
    CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'tcp state result');
    Rs := ClientSend(C, '{"jsonrpc":"2.0","id":"d1","method":"code888/approval/decide","params":{"sessionId":"' + Sid + '","key":"k1","approved":true}}');
    D := DecodeJsonRpcMessage(Rs);
    CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'tcp approval first');
    Rs := ClientSend(C, '{"jsonrpc":"2.0","id":"p1","method":"code888/control/status"}');
    D := DecodeJsonRpcMessage(Rs);
    CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'tcp status result');
    ClientClose(C);
    CheckTrue(Pool.WaitAllTimeout(10000000000), 'tcp serve drained');
  finally
    Pool := nil;
  end;
  GListener.Close;
end;

var
  GUdsPathF: string;
  GUdsDoneF: IEvent;

procedure UdsFreezeTask;
begin
  RunAgentDaemonUds(GHome, GUdsPathF, 'sekret-token');
  GUdsDoneF.SetEvent;
end;

procedure TestFrozenWireUds;
var
  C: TClient;
  D: TJsonRpcDecodeResult;
  Rs, Sid: string;
  I: Integer;
  Pool: IThreadPool;
begin
  Sid := 'uds-' + IntToStr(GetTickCount64);
  GUdsPathF := TestTempSocket('freeze');
  GHome := TestTempHome('freeze-uds-home');
  if Exists(GHome) then
    RemoveAll(GHome);
  MkdirAll(GHome);
  GUdsDoneF := Event;
  Pool := CreateThreadPool(1);
  try
    Pool.Submit(@UdsFreezeTask);
    C.Conn := nil;
    for I := 1 to 100 do
    begin
      try
        C.Conn := UnixConnect(GUdsPathF);
        Break;
      except
        on E: ENetworkError do
          TSleep.ForDuration(TDuration.FromMilliseconds(20));
      end;
    end;
    CheckTrue(C.Conn <> nil, 'uds connect ready');
    C.Buf := '';
    C.Pos := 1;
    Rs := ClientSend(C, '{"jsonrpc":"2.0","id":"h1","method":"code888/hello","params":{"protocolVersion":1}}');
    D := DecodeJsonRpcMessage(Rs);
    CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'uds hello pre-auth result');
    CheckTrue(Pos('"protocolVersion":1', D.Msg.Result) > 0, 'uds hello version frozen');
    Rs := ClientSend(C, '{"jsonrpc":"2.0","id":"p0","method":"code888/control/ping"}');
    D := DecodeJsonRpcMessage(Rs);
    CheckTrue(D.Ok and (D.Msg.Kind = rkError) and (D.Msg.Error.Code = -32001), 'uds ping gated');
    Rs := ClientSend(C, '{"jsonrpc":"2.0","id":"a1","method":"code888/auth","params":{"token":"sekret-token"}}');
    D := DecodeJsonRpcMessage(Rs);
    CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'uds auth ok');
    Rs := ClientSend(C, '{"jsonrpc":"2.0","id":"c1","method":"code888/session/create","params":{"id":"' + Sid + '","root":"/tmp"}}');
    D := DecodeJsonRpcMessage(Rs);
    CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'uds create result');
    Rs := ClientSend(C, '{"jsonrpc":"2.0","id":"t1","method":"code888/turn/run","params":{"sessionId":"' + Sid + '","text":"hi"}}');
    D := DecodeJsonRpcMessage(Rs);
    CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'uds turn result');
    Rs := ClientSend(C, '{"jsonrpc":"2.0","id":"s1","method":"code888/state/get","params":{"sessionId":"' + Sid + '"}}');
    D := DecodeJsonRpcMessage(Rs);
    CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'uds state result');
    Rs := ClientSend(C, '{"jsonrpc":"2.0","id":"p1","method":"code888/control/ping"}');
    D := DecodeJsonRpcMessage(Rs);
    CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'uds ping result');
    CheckTrue(Pos('pong', D.Msg.Result) > 0, 'uds pong shape');
    Rs := ClientSend(C, '{"jsonrpc":"2.0","id":"99","method":"code888/control/shutdown"}');
    ClientClose(C);
    CheckTrue(GUdsDoneF.WaitTimeout(TDuration.FromSeconds(30)), 'uds loop exited');
    CheckTrue(Pool.WaitAllTimeout(30000000000), 'uds serve drained');
  finally
    Pool := nil;
  end;
end;

procedure TestHttpRpcHelloPreAuth;
var
  G: TSessionGateTable;
  S: TAgentServer;
  Resp: string;
  D: TJsonRpcDecodeResult;
begin
  G := TSessionGateTable.Create;
  try
    S := TAgentServer.Create(TestTempHome('freeze-http'), nil, G, nil, 'secret', nil);
    try
      Resp := THttpAgentBridge.HandleRpcJson(
        '{"jsonrpc":"2.0","id":"h1","method":"code888/hello","params":{"protocolVersion":1}}', S);
      D := DecodeJsonRpcMessage(Resp);
      CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'http rpc hello pre-auth result');
      CheckTrue(Pos('"protocolVersion":1', D.Msg.Result) > 0, 'http hello version frozen');
      Resp := THttpAgentBridge.HandleRpcJson(
        '{"jsonrpc":"2.0","id":"p1","method":"code888/control/ping","params":{}}', S);
      D := DecodeJsonRpcMessage(Resp);
      CheckTrue(D.Ok and (D.Msg.Kind = rkError) and (D.Msg.Error.Code = -32001), 'http rpc ping gated');
      Resp := THttpAgentBridge.HandleRpcJson(
        '{"jsonrpc":"2.0","id":"h9","method":"code888/hello","params":{"protocolVersion":999}}', S);
      D := DecodeJsonRpcMessage(Resp);
      CheckTrue(D.Ok and (D.Msg.Kind = rkError) and (D.Msg.Error.Code = -32602),
        'http future protocol rejected -32602 (LR-40)');
      CheckTrue(Pos('unsupported protocolVersion', D.Msg.Error.Message) > 0,
        'http future protocol names the reason');
    finally
      S.Free;
    end;
  finally
    G.Free;
  end;
end;

type
  PHttpFreezeTask = ^THttpFreezeTask;
  THttpFreezeTask = record
    Conn: ITcpStream;
    Handler: IHttpHandler;
    Opts: THttpServerOptions;
    Prefix: string;
  end;

function HttpFreezeProc(AData: Pointer): Pointer; cdecl;
var
  A: PHttpFreezeTask;
begin
  Result := nil;
  A := PHttpFreezeTask(AData);
  try
    try
      ServeHttpConn(A^.Conn, A^.Handler, A^.Opts, A^.Prefix);
    finally
      try
        A^.Conn.Close;
      except
        on E: TObject do
          ;
      end;
    end;
  finally
    Dispose(A);
  end;
end;

procedure TestHttpRpcTransportBypass;
var
  G: TSessionGateTable;
  Router: IHttpRouter;
  L: ITcpListener;
  Cli, Srv: ITcpStream;
  Sniff, Piece, Resp, Body: string;
  Args: PHttpFreezeTask;
  Th: TPlatformThreadHandle;
  Dummy: Pointer;
  Chunk: array[0..4095] of Byte;
  N: SizeUInt;
begin
  G := TSessionGateTable.Create;
  try
    Router := NewServerHttpRouter(TestTempHome('freeze-http'), G, 'secret');
    L := TcpListen('127.0.0.1', 0);
    try
      Body := '{"jsonrpc":"2.0","id":"h1","method":"code888/hello","params":{"protocolVersion":1}}';
      Srv := nil;
      Cli := TcpConnect('127.0.0.1', L.LocalAddr.Port);
      try
        Resp := 'POST /rpc HTTP/1.1'#13#10'Host: 127.0.0.1'#13#10 +
          'Content-Type: application/json'#13#10 +
          'Content-Length: ' + IntToStr(Length(Body)) + #13#10 +
          'Connection: close'#13#10#13#10 + Body;
        Cli.Write(Resp[1], SizeUInt(Length(Resp)));
        Srv := L.Accept;
        CheckTrue(ConnSniffHttp(Srv, Sniff), 'rpc sniff http');
        New(Args);
        Args^.Conn := Srv;
        Args^.Handler := Router;
        Args^.Opts := ServerHttpOptions;
        Args^.Prefix := Sniff;
        Srv := nil;
        CheckTrue(platform_thread_create(Th, @HttpFreezeProc, Args) = 0, 'serve thread');
        try
          Cli.SetReadDeadline(TDeadline.After(TDuration.FromSeconds(5)));
          Resp := '';
          try
            repeat
              N := Cli.Read(Chunk[0], SizeOf(Chunk));
              if N = 0 then
                Break;
              SetString(Piece, PAnsiChar(@Chunk[0]), Integer(N));
              Resp := Resp + Piece;
            until False;
          except
            on E: Exception do
              ;
          end;
          CheckTrue(Pos(' 200 ', Resp) > 0, 'hello without token is 200, got: ' + Copy(Resp, 1, 64));
          CheckTrue(Pos('"protocolVersion":1', Resp) > 0, 'hello body carries frozen version');
        finally
          Args := nil;
          platform_thread_join(Th, Dummy);
        end;
      finally
        Cli.Close;
      end;
    finally
      L.Close;
    end;
  finally
    G.Free;
  end;
end;

var
  T: TTestSuite;
begin
  GTestGates := TSessionGateTable.Create;
  T := TTestSuite.Create('code888 loopback freeze (P01)');
  T.Test('hello pre-auth no token', @TestHelloPreAuthNoToken);
  T.Test('hello pre-auth with token', @TestHelloPreAuthWithToken);
  T.Test('hello mismatch rejected (LR-40)', @TestHelloMismatchTruthful);
  T.Test('schema registers hello', @TestSchemaRegistersHello);
  T.Test('auth gate unchanged', @TestAuthGateUnchanged);
  T.Test('frozen wire direct', @TestFrozenWireDirect);
  T.Test('frozen wire tcp loopback', @TestFrozenWireTcp);
  T.Test('frozen wire uds loopback', @TestFrozenWireUds);
  T.Test('http rpc hello pre-auth', @TestHttpRpcHelloPreAuth);
  T.Test('http rpc transport bypass', @TestHttpRpcTransportBypass);
  if not T.Run then
  begin
    TestTempCleanup;
    Halt(1);
  end;
  TestTempCleanup;
end.
