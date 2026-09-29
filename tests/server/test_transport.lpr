program test_transport;

{$I nextpas.core.settings.inc}

uses
  nextpas.core.base,
  nextpas.core.exception,
  nextpas.core.json,
  nextpas.core.test,
  code888.server.rpc,
  code888.server.transport,
  srvtest.memio;

var
  T: TTestSuite;

{ 内存传输夹具见 srvtest.memio（与 test_agent 共用）。 }

{ 服务端 handler：echo 请求；未知 → 无响应（loop 兜底 -32601）}
procedure EchoHandler(const AMsg: TJsonRpcMessage;
  var AResponse: TJsonRpcMessage; var AHasResponse: Boolean; var AStop: Boolean;
  var ADeferred: Boolean; const AUserData: Pointer);
begin
  AStop := False;
  AHasResponse := False;
  ADeferred := False;
  if AMsg.Kind = rkRequest then
  begin
    if AMsg.Method = 'echo' then
    begin
      AResponse := MakeJsonRpcResult(AMsg.IdStr, AMsg.Params);
      CopyJsonRpcId(AMsg, AResponse);
      AHasResponse := True;
    end
    else if AMsg.Method = 'stop' then
    begin
      AResponse := MakeJsonRpcResult(AMsg.IdStr, 'null');
      CopyJsonRpcId(AMsg, AResponse);
      AHasResponse := True;
      AStop := True;
    end;
  end;
end;

{ 从输出缓冲读一帧响应 }
function TakeResponse: TJsonRpcDecodeResult;
var
  Payload: string;
  Fatal: Boolean;
begin
  Result := Default(TJsonRpcDecodeResult);
  if not TryReadFrame(GOutBuf, GOutPos, Payload, Fatal) then
  begin
    Result.ErrorCode := -1;
    Result.ErrorMessage := 'no frame in output';
    Exit;
  end;
  Result := DecodeJsonRpcMessage(Payload);
end;

{ H-J RED 夹具：可控滴灌 `ReadFn` + 注入时钟。`MemReadDrip` 每次返回至多
  1 字节（首字节为合法帧头前缀，之后永不到完整帧，输入耗尽即 EOF）；
  `TransportTestClock` 恒返回 frame 窗口之外（frame 层到期），
  `TransportTestClockIdle` 恒返回 idle 窗口之外（idle 层到期）。时钟值经
  `TTransportReadProgress` 注入，产品路传 `nil` 即 `GetTickCount64` 实钟。 }
var
  GDripSeeded: Boolean;

function MemReadDrip(var ABuf; const ACount: SizeUInt): SizeUInt;
begin
  if not GDripSeeded then
  begin
    GInBuf := Copy(FramePayload('{"jsonrpc":"2.0","id":1,"method":"echo"}'), 1, 20);
    GInPos := 1;
    GDripSeeded := True;
  end;
  if GInPos > Length(GInBuf) then
  begin
    Result := 0;
    Exit;
  end;
  Move(GInBuf[GInPos], ABuf, 1);
  Inc(GInPos);
  Result := 1;
end;

function TransportTestClock: QWord;
begin
  Result := QWord(kTransportFrameTimeoutMs) + 1;
end;

function TransportTestClockIdle: QWord;
begin
  Result := QWord(kTransportIdleTimeoutMs) + 1;
end;

procedure TestRequestRoundtrip;
var
  D: TJsonRpcDecodeResult;
begin
  ResetMemIo(FramePayload('{"jsonrpc":"2.0","id":1,"method":"echo","params":{"x":1}}'));
  RunJsonRpcLoop(MakeJsonRpcIo(@MemRead, @MemWrite), @EchoHandler);
  D := TakeResponse;
  CheckTrue(D.Ok, 'response decode ok');
  CheckTrue(D.Msg.Kind = rkResult, 'kind result');
  CheckEqual(1, D.Msg.IdInt, 'id echoed');
  CheckEqual('{"x":1}', D.Msg.Result, 'params echoed');
end;

procedure TestNotificationNoResponse;
var
  D: TJsonRpcDecodeResult;
begin
  ResetMemIo(FramePayload('{"jsonrpc":"2.0","method":"ping"}'));
  RunJsonRpcLoop(MakeJsonRpcIo(@MemRead, @MemWrite), @EchoHandler);
  D := TakeResponse;
  CheckEqual(-1, D.ErrorCode, 'no response for notification');
end;

procedure TestUnknownMethod;
var
  D: TJsonRpcDecodeResult;
begin
  ResetMemIo(FramePayload('{"jsonrpc":"2.0","id":3,"method":"nope"}'));
  RunJsonRpcLoop(MakeJsonRpcIo(@MemRead, @MemWrite), @EchoHandler);
  D := TakeResponse;
  CheckTrue(D.Ok, 'response decode ok');
  CheckTrue(D.Msg.Kind = rkError, 'kind error');
  CheckEqual(JSONRPC_METHOD_NOT_FOUND, D.Msg.Error.Code, 'method not found');
  CheckEqual(3, D.Msg.IdInt, 'id preserved');
end;

procedure TestBadJsonGetsParseError;
var
  D: TJsonRpcDecodeResult;
begin
  ResetMemIo(FramePayload('{not json'));
  RunJsonRpcLoop(MakeJsonRpcIo(@MemRead, @MemWrite), @EchoHandler);
  D := TakeResponse;
  CheckTrue(D.Ok, 'error response decode ok');
  CheckTrue(D.Msg.Kind = rkError, 'kind error');
  CheckEqual(JSONRPC_PARSE_ERROR, D.Msg.Error.Code, 'parse error');
end;

procedure TestBadFrameStops;
var
  D: TJsonRpcDecodeResult;
begin
  ResetMemIo('Content-Length: x'#13#10#13#10'{}');
  RunJsonRpcLoop(MakeJsonRpcIo(@MemRead, @MemWrite), @EchoHandler);
  D := TakeResponse;
  CheckEqual(-1, D.ErrorCode, 'loop stops silently on bad frame');
end;

{ H5：纯 LF 帧在循环层表现为静默等 EOF（无响应、无额外帧）。
  全程内存 IO，无 socket、无时钟。 }
procedure TestLfFrameEofNoResponse;
var
  D: TJsonRpcDecodeResult;
begin
  ResetMemIo('Content-Length: 2'#10#10'{}');
  RunJsonRpcLoop(MakeJsonRpcIo(@MemRead, @MemWrite), @EchoHandler);
  D := TakeResponse;
  CheckEqual(-1, D.ErrorCode, 'lf frame draws no response');
end;

procedure TestStopRequestEndsLoop;
var
  D: TJsonRpcDecodeResult;
begin
  ResetMemIo(FramePayload('{"jsonrpc":"2.0","id":9,"method":"stop"}'));
  RunJsonRpcLoop(MakeJsonRpcIo(@MemRead, @MemWrite), @EchoHandler);
  D := TakeResponse;
  CheckTrue(D.Ok, 'stop got a response');
  CheckEqual(9, D.Msg.IdInt, 'id preserved');
end;

{ 抛错 handler：boom 方法抛错，echo 正常（坏请求不断连接） }
procedure RaisingHandler(const AMsg: TJsonRpcMessage;
  var AResponse: TJsonRpcMessage; var AHasResponse: Boolean; var AStop: Boolean;
  var ADeferred: Boolean; const AUserData: Pointer);
begin
  AStop := False;
  AHasResponse := False;
  ADeferred := False;
  if AMsg.Kind = rkRequest then
  begin
    if AMsg.Method = 'boom' then
      raise ECore.Create('simulated handler failure');
    if AMsg.Method = 'echo' then
    begin
      AResponse := MakeJsonRpcResult(AMsg.IdStr, AMsg.Params);
      CopyJsonRpcId(AMsg, AResponse);
      AHasResponse := True;
    end;
  end;
end;

procedure TestSequentialRequests;
var
  D: TJsonRpcDecodeResult;
begin
  ResetMemIo(
    FramePayload('{"jsonrpc":"2.0","id":1,"method":"echo","params":"a"}') +
    FramePayload('{"jsonrpc":"2.0","id":2,"method":"echo","params":"b"}'));
  RunJsonRpcLoop(MakeJsonRpcIo(@MemRead, @MemWrite), @EchoHandler);
  D := TakeResponse;
  CheckTrue(D.Ok, 'first response ok');
  CheckEqual(1, D.Msg.IdInt, 'first id');
  CheckEqual('"a"', D.Msg.Result, 'first params');
  D := TakeResponse;
  CheckTrue(D.Ok, 'second response ok');
  CheckEqual(2, D.Msg.IdInt, 'second id');
  CheckEqual('"b"', D.Msg.Result, 'second params');
end;

procedure TestHandlerErrorIsolated;
var
  D: TJsonRpcDecodeResult;
begin
  ResetMemIo(
    FramePayload('{"jsonrpc":"2.0","id":1,"method":"boom"}') +
    FramePayload('{"jsonrpc":"2.0","id":2,"method":"echo","params":"a"}'));
  RunJsonRpcLoop(MakeJsonRpcIo(@MemRead, @MemWrite), @RaisingHandler);
  D := TakeResponse;
  CheckTrue(D.Ok, 'error response decode ok');
  CheckTrue(D.Msg.Kind = rkError, 'kind error');
  CheckEqual(JSONRPC_INTERNAL_ERROR, D.Msg.Error.Code, 'internal error');
  CheckEqual(1, D.Msg.IdInt, 'id preserved');
  D := TakeResponse;
  CheckTrue(D.Ok, 'next response ok (loop survived)');
  CheckEqual(2, D.Msg.IdInt, 'second id');
  CheckEqual('"a"', D.Msg.Result, 'echo works after handler error');
end;

{ H-I：半包 EOF 记一笔——头到体半截逢 EOF，循环 Break，无响应，
  `TruncatedFrames` +1、`MalformedFrames` 零动。 }
procedure TestTruncatedFrameAtEofCounted;
var
  D0, D1: TTransportReadStats;
  Full: string;
  Resp: TJsonRpcDecodeResult;
begin
  Full := FramePayload('{"jsonrpc":"2.0","id":1,"method":"echo","params":{"x":1}}');
  ResetMemIo(Copy(Full, 1, Length(Full) - 10));
  D0 := TransportReadStats;
  RunJsonRpcLoop(MakeJsonRpcIo(@MemRead, @MemWrite), @EchoHandler);
  D1 := TransportReadStats;
  Resp := TakeResponse;
  CheckEqual(-1, Resp.ErrorCode, 'truncated frame draws no response (semantics pinned)');
  CheckEqual(D0.TruncatedFrames + 1, D1.TruncatedFrames, 'truncated at EOF counted');
  CheckEqual(D0.MalformedFrames, D1.MalformedFrames, 'truncated never touches malformed');
end;

procedure TestMalformedHeaderCounted;
var
  D0, D1: TTransportReadStats;
  Resp: TJsonRpcDecodeResult;
begin
  ResetMemIo('Content-Length: x'#13#10#13#10'{}');
  D0 := TransportReadStats;
  RunJsonRpcLoop(MakeJsonRpcIo(@MemRead, @MemWrite), @EchoHandler);
  D1 := TransportReadStats;
  Resp := TakeResponse;
  CheckEqual(-1, Resp.ErrorCode, 'bad header draws no response (semantics pinned)');
  CheckEqual(D0.MalformedFrames + 1, D1.MalformedFrames, 'bad header counted');
  CheckEqual(D0.TruncatedFrames, D1.TruncatedFrames, 'malformed never touches truncated');
end;

{ H-J RED：frame 层慢滴到期——首字节到后 body 按 1 字节/次滴灌且时钟已越
  frame 窗口，循环必须结束（无响应），`TruncatedFrames` +1；引用尚不存在
  的 `TTransportReadProgress` + `TransportReadFrameProgress`（红态缺符号
  编译失败）。idle 层空转到期同理（无任何字节，时钟越 idle 窗口即结束，
  残留为空故两桶零动）。内存 IO 直驱 + 可控滴灌 `ReadFn` + 注入时钟，
  entry-relative 差值，单线程确定性。 }
procedure TestFrameDeadlineKillsSlowDrip;
var
  D0, D1: TTransportReadStats;
  P: TTransportReadProgress;
  Resp: TJsonRpcDecodeResult;
begin
  ResetMemIo('');
  P := TransportReadProgressInit(@TransportTestClock);
  D0 := TransportReadStats;
  RunJsonRpcLoopProgress(MakeJsonRpcIo(@MemReadDrip, @MemWrite),
    @EchoHandler, P);
  D1 := TransportReadStats;
  Resp := TakeResponse;
  CheckEqual(-1, Resp.ErrorCode, 'slow drip draws no response (semantics pinned)');
  CheckEqual(D0.TruncatedFrames + 1, D1.TruncatedFrames, 'slow drip counted truncated');
end;

procedure TestIdleDeadlineKillsQuietConn;
var
  D0, D1: TTransportReadStats;
  P: TTransportReadProgress;
  Resp: TJsonRpcDecodeResult;
begin
  ResetMemIo('');
  P := TransportReadProgressInit(@TransportTestClockIdle);
  D0 := TransportReadStats;
  RunJsonRpcLoopProgress(MakeJsonRpcIo(@MemRead, @MemWrite),
    @EchoHandler, P);
  D1 := TransportReadStats;
  Resp := TakeResponse;
  CheckEqual(-1, Resp.ErrorCode, 'quiet conn draws no response (semantics pinned)');
  CheckEqual(D0.TruncatedFrames, D1.TruncatedFrames, 'clean idle never touches truncated');
  CheckEqual(D0.MalformedFrames, D1.MalformedFrames, 'clean idle never touches malformed');
end;

begin
  T := TTestSuite.Create('code888 server transport (M12 S2)');
  T.Test('request roundtrip', @TestRequestRoundtrip);
  T.Test('notification no response', @TestNotificationNoResponse);
  T.Test('unknown method -32601', @TestUnknownMethod);
  T.Test('bad json -32700', @TestBadJsonGetsParseError);
  T.Test('bad frame stops', @TestBadFrameStops);
  T.Test('lf frame eof no response (H5)', @TestLfFrameEofNoResponse);
  T.Test('stop request ends loop', @TestStopRequestEndsLoop);
  T.Test('sequential requests', @TestSequentialRequests);
  T.Test('handler error isolated -32603', @TestHandlerErrorIsolated);
  T.Test('truncated frame at eof counted (H-I)', @TestTruncatedFrameAtEofCounted);
  T.Test('malformed header counted (H-I)', @TestMalformedHeaderCounted);
  T.Test('frame deadline kills slow drip (H-J)', @TestFrameDeadlineKillsSlowDrip);
  T.Test('idle deadline kills quiet conn (H-J)', @TestIdleDeadlineKillsQuietConn);
  if not T.Run then
    Halt(1);
end.
