{ M12 S11: TCP daemon 门测——真实回环连接，服务单连接 }
program test_daemon;

uses
  nextpas.core.thread.init,
  nextpas.core.base,
  nextpas.core.net,
  nextpas.core.test,
  nextpas.core.thread,
  nextpas.core.thread.pool,
  nextpas.core.time,
  nextpas.core.time.base,
  nextpas.core.json,
  code888.server.rpc,
  code888.server.transport,
  code888.server.daemon;

var
  GListener: ITcpListener;
  GHome: string;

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
    ServeAgentConnection(C, GHome);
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

var
  T: TTestSuite;
begin
  T := TTestSuite.Create('code888 server daemon (M12 S11)');
  Pool := CreateThreadPool(1);
  T.Test('create/turn over tcp', @TestDaemonCreateTurn);
  T.Test('event push over tcp', @TestDaemonEventPush);
  T.Test('reconnect served', @TestDaemonReconnect);
  if not T.Run then
    Halt(1);
end.
