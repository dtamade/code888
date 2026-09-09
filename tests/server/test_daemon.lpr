{ M12 S11: TCP daemon 门测——真实回环连接，服务单连接 }
program test_daemon;

uses
  nextpas.core.thread.init,
  nextpas.core.base,
  nextpas.core.fs,
  nextpas.core.os.env,
  nextpas.core.net,
  nextpas.core.test,
  nextpas.core.thread,
  nextpas.core.thread.pool,
  nextpas.core.sync,
  nextpas.core.sync.intf,
  nextpas.core.errors,
  nextpas.core.time,
  nextpas.core.time.base,
  nextpas.core.json,
  code888.server.rpc,
  code888.server.transport,
  code888.server.agent,
  code888.server.daemon,
  code888.server.conn,
  code888.version,
  code888.server.auth,
  code888.server.gate;

var
  GListener: ITcpListener;
  GHome: string;
  { M12 S13: 测试共享门闩表（跨连接同 session 串行）}
  GTestGates: TSessionGateTable;

{ 客户端：连接 → 发请求 → 收集响应帧（按 id 取）}
type
  TClient = record
    Conn: ITcpStream;
    Buf: string;
    Pos: Integer;
  end;

procedure ClientOpen(var C: TClient; const AHome: string);
var
  Port: UInt16;
begin
  GHome := AHome;
  Port := GListener.LocalAddr.Port;
  C.Conn := TcpConnect('127.0.0.1', Port);
  C.Buf := '';
  C.Pos := 1;
end;

function ClientRecv(var C: TClient): string;
var
  Payload: string;
  Fatal: Boolean;
  N: LongInt;
begin
  Result := '';
  repeat
    if TryReadFrame(C.Buf, C.Pos, Payload, Fatal) then
      Exit(Payload);
    if Fatal then
      Exit('');
    { 精确扩展：只保留未消费部分 + 新读入（SetLength 扩展区未初始化，
      垃圾会误导 TryReadFrame 的帧长判断——服务端用 Chunk+Move 无此问题）}
    C.Buf := Copy(C.Buf, C.Pos, Length(C.Buf) - C.Pos + 1);
    C.Pos := 1;
    SetLength(C.Buf, Length(C.Buf) + 4096);
    N := C.Conn.Read(C.Buf[Length(C.Buf) - 4096 + 1], 4096);
    if N = 0 then
      Exit('');                     { EOF：连接已结束 }
    SetLength(C.Buf, C.Pos - 1 + N);
  until False;
end;

{ 发请求 → 循环收帧直到响应（跳过事件帧）}
function ClientSend(var C: TClient; const AJson: string): string;
var
  F, Payload: string;
  D: TJsonRpcDecodeResult;
begin
  F := FramePayload(AJson);
  C.Conn.Write(F[1], Length(F));
  repeat
    Payload := ClientRecv(C);
    if Payload = '' then
      Exit('');
    D := DecodeJsonRpcMessage(Payload);
    if D.Ok and (D.Msg.Kind in [rkResult, rkError]) then
      Exit(Payload);
  until False;
end;

procedure ClientClose(var C: TClient);
begin
  C.Conn.Close;
end;

{ 后台服务一个连接（Accept → Serve → 返回）}
procedure ServeConnTask;
var
  C: ITcpStream;
begin
  C := GListener.Accept;
  if C <> nil then
    ServeAgentConnection(C, GHome, GTestGates);
end;

{ 带鉴权 token 的连接服务（M12 后置刀）}
procedure ServeConnTaskAuth;
var
  C: ITcpStream;
begin
  C := GListener.Accept;
  if C <> nil then
    ServeAgentConnection(C, GHome, GTestGates, 'sekret-token');
end;

var
  Pool: IThreadPool;

procedure TestDaemonCreateTurn;
var
  C: TClient;
  D: TJsonRpcDecodeResult;
  R: string;
begin
  GListener := TcpListen('127.0.0.1', 0);
  Pool.Submit(@ServeConnTask);
  ClientOpen(C, '/tmp/code888-daemon-' + IntToStr(GetTickCount64));
  R := ClientSend(C, '{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"d-1","root":"/tmp"}}');
  D := DecodeJsonRpcMessage(R);
  CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'create result over tcp');
  R := ClientSend(C, '{"jsonrpc":"2.0","id":2,"method":"code888/turn/run","params":{"sessionId":"d-1","text":"hi"}}');
  D := DecodeJsonRpcMessage(R);
  CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'turn result over tcp');
  CheckTrue(Pos('assistant', D.Msg.Result) > 0, 'assistant in turn result');
  ClientClose(C);
  GListener.Close;
end;

{ M12 S13: 同 session 跨连接——第二个连接看到第一个连接的结果（门闩+磁盘+reload 链） }
procedure TestDaemonSameSessionAccumulate;
var
  C: TClient;
  D: TJsonRpcDecodeResult;
  R: string;
  Home: string;
begin
  Home := '/tmp/code888-daemon-gate-' + IntToStr(GetTickCount64 mod 1000000);
  GListener := TcpListen('127.0.0.1', 0);
  Pool.Submit(@ServeConnTask);
  { 连接 1：create + turn }
  ClientOpen(C, Home);
  R := ClientSend(C, '{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"g-1","root":"/tmp"}}');
  D := DecodeJsonRpcMessage(R);
  CheckTrue(D.Ok, 'conn1 create');
  R := ClientSend(C, '{"jsonrpc":"2.0","id":2,"method":"code888/turn/run","params":{"sessionId":"g-1","text":"one"}}');
  D := DecodeJsonRpcMessage(R);
  CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'conn1 turn');
  ClientClose(C);
  GListener.Close;
  { 连接 2（新连接，同 session）：create 后消息数应含连接 1 的结果 }
  GListener := TcpListen('127.0.0.1', 0);
  Pool.Submit(@ServeConnTask);
  ClientOpen(C, Home);
  R := ClientSend(C, '{"jsonrpc":"2.0","id":3,"method":"code888/session/create","params":{"id":"g-1","root":"/tmp"}}');
  D := DecodeJsonRpcMessage(R);
  CheckTrue(D.Ok, 'conn2 create idempotent');
  R := ClientSend(C, '{"jsonrpc":"2.0","id":4,"method":"code888/state/get","params":{"sessionId":"g-1"}}');
  D := DecodeJsonRpcMessage(R);
  CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'conn2 state get');
  CheckTrue(Pos('"messages":2', D.Msg.Result) > 0, 'conn2 sees conn1 turn (user+assistant)');
  ClientClose(C);
  GListener.Close;
end;

procedure TestDaemonEventPush;
var
  C: TClient;
  R, F: string;
begin
  GListener := TcpListen('127.0.0.1', 0);
  Pool.Submit(@ServeConnTask);
  ClientOpen(C, '/tmp/code888-daemon-' + IntToStr(GetTickCount64));
  F := FramePayload(
    '{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"d-2","root":"/tmp"}}');
  C.Conn.Write(F[1], Length(F));
  R := ClientRecv(C);
  CheckTrue(Pos('code888/event', R) > 0, 'event pushed over tcp');
  CheckTrue(Pos('session_start', R) > 0, 'session_start event');
  R := ClientRecv(C);
  CheckTrue(Pos('"id":"d-2"', R) > 0, 'create response follows event');
  ClientClose(C);
  GListener.Close;
end;


{ M12 S12: 多连接并发门测——两个连接同时服务，事件不回串 }
procedure TestDaemonConcurrent;
var
  CA, CB: TClient;
  D: TJsonRpcDecodeResult;
  R: string;
begin
  GListener := TcpListen('127.0.0.1', 0);
  Pool.Submit(@ServeConnTask);
  Pool.Submit(@ServeConnTask);
  ClientOpen(CA, '/tmp/code888-daemon-' + IntToStr(GetTickCount64));
  ClientOpen(CB, '/tmp/code888-daemon-' + IntToStr(GetTickCount64));
  R := ClientSend(CA, '{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"mc-a","root":"/tmp"}}');
  D := DecodeJsonRpcMessage(R);
  CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'connA create ok');
  CheckTrue(Pos('mc-a', D.Msg.Result) > 0, 'connA create echoes own id');
  R := ClientSend(CB, '{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"mc-b","root":"/tmp"}}');
  D := DecodeJsonRpcMessage(R);
  CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'connB create ok');
  CheckTrue(Pos('mc-b', D.Msg.Result) > 0, 'connB create echoes own id');
  ClientClose(CA);
  ClientClose(CB);
  Pool.WaitAll;
  GListener.Close;
end;

{ M12 S12: 慢连接不阻塞——连接 A 占住（不读响应），连接 B 正常 create/turn }
procedure TestDaemonSlowConnNotBlock;
var
  CA, CB: TClient;
  D: TJsonRpcDecodeResult;
  R: string;
begin
  GListener := TcpListen('127.0.0.1', 0);
  Pool.Submit(@ServeConnTask);
  Pool.Submit(@ServeConnTask);
  ClientOpen(CA, '/tmp/code888-daemon-' + IntToStr(GetTickCount64));
  ClientOpen(CB, '/tmp/code888-daemon-' + IntToStr(GetTickCount64));
  { A 发请求但不读（占住服务端写，模拟慢客户端）}
  CA.Conn.Write(FramePayload(
    '{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"mc-slow","root":"/tmp"}}')[1],
    Length(FramePayload('{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"mc-slow","root":"/tmp"}}')));
  { B 正常 create/turn——不应被 A 阻塞 }
  R := ClientSend(CB, '{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"mc-fast","root":"/tmp"}}');
  D := DecodeJsonRpcMessage(R);
  CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'connB create not blocked by slow connA');
  R := ClientSend(CB, '{"jsonrpc":"2.0","id":2,"method":"code888/turn/run","params":{"sessionId":"mc-fast","text":"hi"}}');
  D := DecodeJsonRpcMessage(R);
  CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'connB turn not blocked');
  { 收 A 的响应（验证事件也只回 A）}
  R := ClientRecv(CA);
  CheckTrue(Pos('mc-slow', R) > 0, 'connA receives own event');
  ClientClose(CA);
  ClientClose(CB);
  Pool.WaitAll;
  GListener.Close;
end;

{ M12 S12: 池 worker 复用时 threadvar 重置——顺序两连接各自正常 }
{ B11：卡死 socket——Write 首调即阻塞，直到 Shutdown/Close 中止（半开对端模拟） }
type
  TFakeStuckConn = class(TInterfacedObject, ITcpStream)
  private
    FEntered: IEvent;
    FRelease: IEvent;
    FShutdownCalled: Boolean;
    FCloseCalled: Boolean;
  public
    constructor Create;
    function Read(var ABuf; const ACount: SizeUInt): SizeUInt;
    function Write(const ABuf; const ACount: SizeUInt): SizeUInt;
    procedure Close;
    function LocalAddr: TNetAddress;
    function RemoteAddr: TNetAddress;
    procedure Shutdown;
    procedure SetNoDelay(const AValue: Boolean);
    procedure SetKeepAlive(const AValue: Boolean);
    procedure SetReadDeadline(const ADeadline: TDeadline);
    procedure SetWriteDeadline(const ADeadline: TDeadline);
    procedure SetCancelToken(const AToken: INetCancelToken);
    property Entered: IEvent read FEntered;
    property ShutdownCalled: Boolean read FShutdownCalled;
    property CloseCalled: Boolean read FCloseCalled;
  end;

constructor TFakeStuckConn.Create;
begin
  inherited Create;
  FEntered := Event;
  FRelease := Event;
end;

function TFakeStuckConn.Read(var ABuf; const ACount: SizeUInt): SizeUInt;
begin
  Result := 0;
end;

function TFakeStuckConn.Write(const ABuf; const ACount: SizeUInt): SizeUInt;
begin
  Result := 0;
  FEntered.SetEvent;
  FRelease.Wait;   { Shutdown/Close 释放；释放后抛错模拟中止 }
  raise ENetworkError.Create('stuck write aborted');
end;

procedure TFakeStuckConn.Close;
begin
  FCloseCalled := True;
  FRelease.SetEvent;
end;

function TFakeStuckConn.LocalAddr: TNetAddress;
begin
  Result := Default(TNetAddress);
end;

function TFakeStuckConn.RemoteAddr: TNetAddress;
begin
  Result := Default(TNetAddress);
end;

procedure TFakeStuckConn.Shutdown;
begin
  FShutdownCalled := True;
  FRelease.SetEvent;
end;

procedure TFakeStuckConn.SetNoDelay(const AValue: Boolean);
begin
end;

procedure TFakeStuckConn.SetKeepAlive(const AValue: Boolean);
begin
end;

procedure TFakeStuckConn.SetReadDeadline(const ADeadline: TDeadline);
begin
end;

procedure TFakeStuckConn.SetWriteDeadline(const ADeadline: TDeadline);
begin
end;

procedure TFakeStuckConn.SetCancelToken(const AToken: INetCancelToken);
begin
end;

var
  GWriterCtx: TWriterCtx;

procedure RunStuckWriterTask;
begin
  RunConnWriter(GWriterCtx);
end;

{ B11：卡死 writer 收尾有界——一轮宽限未排空 → Shutdown 中止 Write →
  Done 置位，全程 < 两轮宽限（旧序列无限 Wait，同一情形永挂）。
  注：本用例必耗时一轮宽限（5s，CODE888_SERVER_WRITER_DRAIN_MS），系行使
  超时路径的确定性代价；健康排空路径由既有 TCP 套件覆盖（毫秒级）。 }
procedure TestDaemonStuckWriterTeardownBounded;
var
  Fake: TFakeStuckConn;
  FakeIntf: ITcpStream;
  Sink: IConnSink;
  Done: IEvent;
  T0, ElapsedMs: QWord;
begin
  Fake := TFakeStuckConn.Create;
  FakeIntf := Fake as ITcpStream;
  Sink := TConnSink.Create(256);
  Done := Event;
  GWriterCtx.Sink := Sink;
  GWriterCtx.Conn := FakeIntf;
  GWriterCtx.Done := Done;
  Pool.Submit(@RunStuckWriterTask);
  Sink.Enqueue('frame-1');
  CheckTrue(Fake.Entered.WaitTimeout(10000000000), 'writer entered stuck Write');
  T0 := QWord(GetTickCount64);
  CloseConnWriter(Sink, FakeIntf, Done);
  ElapsedMs := QWord(GetTickCount64) - T0;
  CheckTrue(Fake.ShutdownCalled, 'stuck writer force-aborted after grace');
  CheckTrue(Done.IsSet, 'writer exited after abort');
  CheckTrue(ElapsedMs < 2 * QWord(CODE888_SERVER_WRITER_DRAIN_MS), 'teardown bounded');
  GWriterCtx.Sink := nil;
  GWriterCtx.Conn := nil;
  GWriterCtx.Done := nil;
  FakeIntf := nil;
  Sink := nil;
  Done := nil;
  Pool.WaitAll;
end;

procedure TestDaemonPoolReuse;
var
  C1, C2: TClient;
  D: TJsonRpcDecodeResult;
begin
  GListener := TcpListen('127.0.0.1', 0);
  Pool.Submit(@ServeConnTask);
  ClientOpen(C1, '/tmp/code888-daemon-' + IntToStr(GetTickCount64));
  D := DecodeJsonRpcMessage(ClientSend(C1,
    '{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"pr-1","root":"/tmp"}}'));
  CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'first conn create ok');
  ClientClose(C1);
  Pool.WaitAll;
  TSleep.ForDuration(TDuration.FromMilliseconds(100));
  Pool.Submit(@ServeConnTask);
  ClientOpen(C2, '/tmp/code888-daemon-' + IntToStr(GetTickCount64));
  D := DecodeJsonRpcMessage(ClientSend(C2,
    '{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"pr-2","root":"/tmp"}}'));
  CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'second conn create ok after pool reuse');
  ClientClose(C2);
  Pool.WaitAll;
  GListener.Close;
end;


procedure TestDaemonReconnect;
var
  C1, C2: TClient;
  D: TJsonRpcDecodeResult;
begin
  GListener := TcpListen('127.0.0.1', 0);
  Pool.Submit(@ServeConnTask);
  ClientOpen(C1, '/tmp/code888-daemon-' + IntToStr(GetTickCount64));
  D := DecodeJsonRpcMessage(ClientSend(C1,
    '{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"d-3","root":"/tmp"}}'));
  CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'first connection ok');
  ClientClose(C1);
  { 第二连接：同一 listener 仍服务 }
  CheckTrue(Pool.WaitAllTimeout(2000000000), 'first serve ends after client close');
  TSleep.ForDuration(TDuration.FromMilliseconds(200));
  Pool.Submit(@ServeConnTask);
  ClientOpen(C2, GHome);
  D := DecodeJsonRpcMessage(ClientSend(C2,
    '{"jsonrpc":"2.0","id":2,"method":"code888/session/create","params":{"id":"d-3","root":"/tmp"}}'));
  CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'reconnect served (idempotent create)');
  ClientClose(C2);
  GListener.Close;
end;

{ ── M12 后置刀: TCP 鉴权门 + UDS 控制面端到端 ────────────────────────── }

procedure TestDaemonAuthGate;
var
  C: TClient;
  D: TJsonRpcDecodeResult;
  R: string;
begin
  GListener := TcpListen('127.0.0.1', 0);
  Pool.Submit(@ServeConnTaskAuth);
  ClientOpen(C, '/tmp/code888-daemon-auth-' + IntToStr(GetTickCount64));
  R := ClientSend(C, '{"jsonrpc":"2.0","id":1,"method":"initialize"}');
  D := DecodeJsonRpcMessage(R);
  CheckTrue(D.Ok and (D.Msg.Kind = rkError), 'unauth rejected over tcp');
  CheckEqual(JSONRPC_UNAUTHORIZED, D.Msg.Error.Code, '-32001 over tcp');
  R := ClientSend(C,
    '{"jsonrpc":"2.0","id":2,"method":"code888/auth","params":{"token":"sekret-token"}}');
  D := DecodeJsonRpcMessage(R);
  CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'auth ok over tcp');
  R := ClientSend(C, '{"jsonrpc":"2.0","id":3,"method":"initialize"}');
  D := DecodeJsonRpcMessage(R);
  CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'authed initialize over tcp');
  ClientClose(C);
  Pool.WaitAll;
  GListener.Close;
end;

var
  GUdsPath: string;
  GUdsDone: IEvent;

{ 完整 UDS daemon：RunAgentDaemonUds 阻塞于 Accept 循环，shutdown 后退出 }
procedure UdsDaemonTask;
begin
  RunAgentDaemonUds(GHome, GUdsPath, 'sekret-token');
  GUdsDone.SetEvent;
end;

{ UDS 客户端（复用 TClient 缓冲；连接重试等待 socket 就绪）}
procedure TestDaemonUdsControl;
var
  C: TClient;
  D: TJsonRpcDecodeResult;
  R: string;
  I: Integer;
begin
  GUdsPath := '/tmp/code888-daemon-' + IntToStr(GetTickCount64) + '.sock';
  GUdsDone := Event;
  Pool.Submit(@UdsDaemonTask);
  C.Buf := '';
  C.Pos := 1;
  C.Conn := nil;
  for I := 1 to 100 do
  begin
    try
      C.Conn := UnixConnect(GUdsPath);
      Break;
    except
      on E: ENetworkError do
        TSleep.ForDuration(TDuration.FromMilliseconds(20));
    end;
  end;
  CheckTrue(C.Conn <> nil, 'uds connect retried until ready');
  { 未鉴权 → -32001 }
  R := ClientSend(C, '{"jsonrpc":"2.0","id":1,"method":"code888/control/ping"}');
  D := DecodeJsonRpcMessage(R);
  CheckTrue(D.Ok and (D.Msg.Kind = rkError), 'unauth ping rejected over uds');
  CheckEqual(JSONRPC_UNAUTHORIZED, D.Msg.Error.Code, '-32001 over uds');
  { 鉴权 → 控制面可用 }
  R := ClientSend(C,
    '{"jsonrpc":"2.0","id":2,"method":"code888/auth","params":{"token":"sekret-token"}}');
  D := DecodeJsonRpcMessage(R);
  CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'auth ok over uds');
  R := ClientSend(C, '{"jsonrpc":"2.0","id":3,"method":"code888/control/status"}');
  D := DecodeJsonRpcMessage(R);
  CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'status over uds');
  CheckTrue(Pos('"version"', D.Msg.Result) > 0, 'status has version');
  { shutdown → Accept 循环退出（daemon 线程收尾）}
  R := ClientSend(C, '{"jsonrpc":"2.0","id":4,"method":"code888/control/shutdown"}');
  D := DecodeJsonRpcMessage(R);
  CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'shutdown over uds');
  ClientClose(C);
  CheckTrue(GUdsDone.WaitTimeout(5000000000), 'uds daemon loop exited after shutdown');
end;

{ B124：daemon token 解析直测（安全关键：env 优先/0600 强制/空拒收/首启落盘，
  全仓零引用——鉴权回归即绕过或锁死；product 侧 fail-closed 分支）。 }
function AuthIsHex(const S: string): Boolean;
var
  I: Integer;
begin
  Result := Length(S) > 0;
  for I := 1 to Length(S) do
    if not (S[I] in ['0'..'9', 'a'..'f', 'A'..'F']) then
      Exit(False);
end;

procedure TestResolveServerToken;
var
  Home, P, OldPw, T1, T2: string;
  Info: TFileInfo;
  Raised: Boolean;
begin
  OldPw := GetEnv('CODE888_SERVER_PASSWORD');
  Home := '/tmp/code888-test-server-auth';
  if Exists(Home) then
    RemoveAll(Home);
  MkdirAll(Home);
  try
    { env 优先于文件 + 去空白 }
    WriteFileText(Home + '/server.auth', 'filetok');
    Chmod(Home + '/server.auth', TFilePermission(PermOwnerRead or PermOwnerWrite));
    SetEnv('CODE888_SERVER_PASSWORD', '  envtok  ');
    CheckEqual('envtok', ResolveServerToken(Home), 'env wins over file, trimmed');

    { 0600 文件直通 + 去空白 }
    SetEnv('CODE888_SERVER_PASSWORD', '');
    WriteFileText(Home + '/server.auth', '  filetok  ');
    Chmod(Home + '/server.auth', TFilePermission(PermOwnerRead or PermOwnerWrite));
    CheckEqual('filetok', ResolveServerToken(Home), '0600 file content, trimmed');

    { 组可读即拒收（fail-closed） }
    Chmod(Home + '/server.auth', TFilePermission(PermOwnerRead or PermOwnerWrite or PermGroupRead));
    Raised := False;
    try
      ResolveServerToken(Home);
    except
      on E: EInvalidArgument do Raised := True;
    end;
    CheckTrue(Raised, 'loose 0640 raises');

    { 空文件拒收 }
    WriteFileText(Home + '/server.auth', '   ');
    Chmod(Home + '/server.auth', TFilePermission(PermOwnerRead or PermOwnerWrite));
    Raised := False;
    try
      ResolveServerToken(Home);
    except
      on E: EInvalidArgument do Raised := True;
    end;
    CheckTrue(Raised, 'blank file raises');

    { 首启：生成 64 hex 落盘严格 0600，二次调用同一值 }
    if Exists(Home + '/server.auth') then
      Remove(Home + '/server.auth');
    T1 := ResolveServerToken(Home);
    CheckEqual(64, Length(T1), 'generated 64 hex chars');
    CheckTrue(AuthIsHex(T1), 'generated lowercase hex');
    CheckTrue(Exists(Home + '/server.auth'), 'token file created');
    Info := Stat(Home + '/server.auth');
    CheckEqual(Int64(PermOwnerRead or PermOwnerWrite), Int64(Info.Permission and $1FF),
      'token file strict 0600');
    T2 := ResolveServerToken(Home);
    CheckEqual(T1, T2, 'second call reuses persisted token');

    { 随机源两次输出不同 }
    CheckTrue(RandomHexToken <> RandomHexToken, 'two tokens differ');
    P := RandomHexToken;
    CheckEqual(64, Length(P), 'random token 64 chars');
    CheckTrue(AuthIsHex(P), 'random token hex');
  finally
    SetEnv('CODE888_SERVER_PASSWORD', OldPw);
    RemoveAll(Home);
  end;
end;

var
  T: TTestSuite;
begin
  T := TTestSuite.Create('code888 server daemon (M12 S11/S12/S13)');
  GTestGates := TSessionGateTable.Create;
  Pool := CreateThreadPool(2);
  T.Test('concurrent creates (M12 S12)', @TestDaemonConcurrent);
  T.Test('slow conn does not block (M12 S12)', @TestDaemonSlowConnNotBlock);
  T.Test('pool reuse resets state (M12 S12)', @TestDaemonPoolReuse);
  T.Test('create/turn over tcp', @TestDaemonCreateTurn);
  T.Test('same-session accumulates across conns (M12 S13)', @TestDaemonSameSessionAccumulate);
  T.Test('event push over tcp', @TestDaemonEventPush);
  T.Test('reconnect served', @TestDaemonReconnect);
  T.Test('auth gate over tcp', @TestDaemonAuthGate);
  T.Test('uds control + shutdown', @TestDaemonUdsControl);
  T.Test('stuck writer teardown bounded (B11)', @TestDaemonStuckWriterTeardownBounded);
  T.Test('server token resolve edges (B124)', @TestResolveServerToken);
  if not T.Run then
    Halt(1);
  GTestGates.Free;
end.
