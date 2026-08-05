program test_agent;

{$I nextpas.core.settings.inc}

uses
  nextpas.core.base,
  nextpas.core.exception,
  nextpas.core.fs,
  nextpas.core.json,
  nextpas.core.json.builder,
  nextpas.core.json.types,
  nextpas.core.test,
  nextpas.core.time,
  nextpas.core.text.conv,
  code888.server.rpc,
  code888.server.transport,
  code888.server.agent;

var
  T: TTestSuite;
  GServer: TAgentServer;
  GEventServer: TAgentServer;

{ 内存传输缓冲 }
var
  GInBuf: string;
  GOutBuf: string;
  GInPos: Integer;
  GOutPos: Integer;

function MemRead(var ABuf; const ACount: SizeUInt): SizeUInt;
var
  N: SizeUInt;
begin
  N := ACount;
  if (GInPos - 1 + N) > SizeUInt(Length(GInBuf)) then
    N := Length(GInBuf) - (GInPos - 1);
  Move(GInBuf[GInPos], ABuf, N);
  Inc(GInPos, Integer(N));
  Result := N;
end;

function MemWrite(const ABuf; const ACount: SizeUInt): SizeUInt;
var
  I: Integer;
  P: PByte;
begin
  SetLength(GOutBuf, Length(GOutBuf) + Integer(ACount));
  P := PByte(@ABuf);
  for I := 0 to Integer(ACount) - 1 do
    GOutBuf[Length(GOutBuf) - Integer(ACount) + I + 1] := AnsiChar(P[I]);
  Result := ACount;
end;

procedure ResetMemIo(const AInput: string);
begin
  GInBuf := AInput;
  GOutBuf := '';
  GInPos := 1;
  GOutPos := 1;
end;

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

procedure AgentHandler(const AMsg: TJsonRpcMessage;
  var AResponse: TJsonRpcMessage; var AHasResponse: Boolean; var AStop: Boolean;
  const AUserData: Pointer);
begin
  TAgentServer(AUserData).Handle(AMsg, AResponse, AHasResponse, AStop);
end;

{ 请求 → 响应记录 }
function RunOne(const AJson: string): TJsonRpcDecodeResult;
begin
  ResetMemIo(FramePayload(AJson));
  RunJsonRpcLoop(MakeJsonRpcIo(@MemRead, @MemWrite), @AgentHandler, GServer);
  Result := TakeResponse;
end;

procedure TestSessionCreate;
var
  D: TJsonRpcDecodeResult;
  Root, IdV: TJsonValue;
begin
  D := RunOne('{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"srv-test-1","root":"/tmp"}}');
  CheckTrue(D.Ok, 'create ok: ' + D.ErrorMessage);
  CheckTrue(D.Msg.Kind = rkResult, 'kind result');
  Root := JsonParse(D.Msg.Result).Root;
  IdV := Root.ObjectGet('id');
  CheckTrue(IdV.IsValid, 'result has id');
  CheckEqual('srv-test-1', IdV.AsStr.ToString, 'id echoed');
end;

procedure TestCreateIdempotent;
var
  D: TJsonRpcDecodeResult;
  Root, IdV: TJsonValue;
begin
  D := RunOne('{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"srv-idem","root":"/tmp"}}');
  CheckTrue(D.Ok, 'first create ok');
  D := RunOne('{"jsonrpc":"2.0","id":2,"method":"code888/session/create","params":{"id":"srv-idem","root":"/tmp"}}');
  CheckTrue(D.Ok, 'second create ok (idempotent)');
  Root := JsonParse(D.Msg.Result).Root;
  IdV := Root.ObjectGet('id');
  CheckEqual('srv-idem', IdV.AsStr.ToString, 'same id');
end;

procedure TestTurnRun;
var
  D: TJsonRpcDecodeResult;
  Root, V: TJsonValue;
begin
  D := RunOne('{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"srv-turn","root":"/tmp"}}');
  CheckTrue(D.Ok, 'create ok');
  D := RunOne('{"jsonrpc":"2.0","id":2,"method":"code888/turn/run","params":{"sessionId":"srv-turn","text":"hello"}}');
  CheckTrue(D.Ok, 'turn ok: ' + D.ErrorMessage);
  Root := JsonParse(D.Msg.Result).Root;
  V := Root.ObjectGet('assistant');
  CheckTrue(V.IsValid and (V.Kind = jnkString), 'result has assistant text');
  CheckTrue(Length(V.AsStr.ToString) > 0, 'assistant text non-empty');
end;

procedure TestTurnRunMissingSessionId;
var
  D: TJsonRpcDecodeResult;
begin
  D := RunOne('{"jsonrpc":"2.0","id":1,"method":"code888/turn/run","params":{"text":"hi"}}');
  CheckTrue(D.Ok, 'error response decode ok');
  CheckTrue(D.Msg.Kind = rkError, 'kind error');
  CheckEqual(JSONRPC_INVALID_PARAMS, D.Msg.Error.Code, 'missing sessionId -> -32602');
end;

procedure TestTurnRunUnknownSession;
var
  D: TJsonRpcDecodeResult;
begin
  D := RunOne('{"jsonrpc":"2.0","id":1,"method":"code888/turn/run","params":{"sessionId":"nope","text":"hi"}}');
  CheckTrue(D.Ok, 'error response decode ok');
  CheckTrue(D.Msg.Kind = rkError, 'kind error');
  CheckEqual(JSONRPC_INVALID_PARAMS, D.Msg.Error.Code, 'unknown session -> -32602');
end;

procedure TestStateGet;
var
  D: TJsonRpcDecodeResult;
  Root, V: TJsonValue;
begin
  D := RunOne('{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"srv-state","root":"/tmp"}}');
  CheckTrue(D.Ok, 'create ok');
  D := RunOne('{"jsonrpc":"2.0","id":2,"method":"code888/turn/run","params":{"sessionId":"srv-state","text":"hi"}}');
  CheckTrue(D.Ok, 'turn ok');
  D := RunOne('{"jsonrpc":"2.0","id":3,"method":"code888/state/get","params":{"sessionId":"srv-state"}}');
  CheckTrue(D.Ok, 'state ok: ' + D.ErrorMessage);
  Root := JsonParse(D.Msg.Result).Root;
  V := Root.ObjectGet('messages');
  CheckTrue(V.IsValid and (V.Kind = jnkInt), 'messages field');
  CheckTrue(V.AsInt >= 2, 'messages >= 2 after one turn');
end;

procedure TestUnknownMethod;
var
  D: TJsonRpcDecodeResult;
begin
  D := RunOne('{"jsonrpc":"2.0","id":1,"method":"code888/bogus"}');
  CheckTrue(D.Ok, 'error response decode ok');
  CheckTrue(D.Msg.Kind = rkError, 'kind error');
  CheckEqual(JSONRPC_METHOD_NOT_FOUND, D.Msg.Error.Code, '-32601');
end;

procedure TestMultiTurnAccumulates;
var
  D: TJsonRpcDecodeResult;
  Root, V: TJsonValue;
begin
  D := RunOne('{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"srv-multi","root":"/tmp"}}');
  CheckTrue(D.Ok, 'create ok');
  D := RunOne('{"jsonrpc":"2.0","id":2,"method":"code888/turn/run","params":{"sessionId":"srv-multi","text":"a"}}');
  CheckTrue(D.Ok, 'turn a');
  D := RunOne('{"jsonrpc":"2.0","id":3,"method":"code888/turn/run","params":{"sessionId":"srv-multi","text":"b"}}');
  CheckTrue(D.Ok, 'turn b');
  D := RunOne('{"jsonrpc":"2.0","id":4,"method":"code888/state/get","params":{"sessionId":"srv-multi"}}');
  Root := JsonParse(D.Msg.Result).Root;
  V := Root.ObjectGet('messages');
  CheckTrue(V.AsInt >= 4, 'messages accumulate over turns');
end;

procedure TestSessionStartEventPushed;
var
  D: TJsonRpcDecodeResult;
  Root, V: TJsonValue;
  LocalServer: TAgentServer;
begin
  { 事件服务器独立实例（带写端；测试内自建，排除全局串扰）}
  LocalServer := TAgentServer.Create('/tmp/code888-agent-test', @MemWrite);
  ResetMemIo(FramePayload('{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"evt-1","root":"/tmp"}}'));
  RunJsonRpcLoop(MakeJsonRpcIo(@MemRead, @MemWrite), @AgentHandler, LocalServer);
  { 首帧应为 code888/event 通知（session_start），在 create 响应之前 }
  D := TakeResponse;
  CheckTrue(D.Ok, 'first frame decode ok');
  CheckTrue(D.Msg.Kind = rkNotification, 'first frame is notification');
  CheckEqual('code888/event', D.Msg.Method, 'event method');
  Root := JsonParse(D.Msg.Params).Root;
  V := Root.ObjectGet('kind');
  CheckTrue(V.IsValid and (V.Kind = jnkString), 'event has kind');
  CheckEqual('session_start', V.AsStr.ToString, 'kind session_start');
  V := Root.ObjectGet('sessionId');
  CheckTrue(V.IsValid and (V.Kind = jnkString), 'event has sessionId');
  CheckEqual('evt-1', V.AsStr.ToString, 'sessionId matches');
  { 第二帧 = create 响应 }
  D := TakeResponse;
  CheckTrue(D.Ok, 'create response follows');
  CheckTrue(D.Msg.Kind = rkResult, 'second frame is result');
  CheckEqual(1, D.Msg.IdInt, 'create id');
  LocalServer.Free;
end;

procedure TestEventsOnRepeatedCreates;
var
  D: TJsonRpcDecodeResult;
  Root, V: TJsonValue;
begin
  ResetMemIo(FramePayload('{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"evt-2","root":"/tmp"}}'));
  RunJsonRpcLoop(MakeJsonRpcIo(@MemRead, @MemWrite), @AgentHandler, GEventServer);
  D := TakeResponse;
  CheckTrue(D.Ok, 'event frame');
  CheckEqual('code888/event', D.Msg.Method, 'event pushed for second create');
  Root := JsonParse(D.Msg.Params).Root;
  V := Root.ObjectGet('sessionId');
  CheckEqual('evt-2', V.AsStr.ToString, 'sessionId matches');
  D := TakeResponse;
  CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'create result follows');
end;

begin
  T := TTestSuite.Create('code888 server agent (M12 S3)');
  GServer := TAgentServer.Create('/tmp/code888-agent-test');
  GEventServer := TAgentServer.Create('/tmp/code888-agent-test', @MemWrite);
  T.Test('session create', @TestSessionCreate);
  T.Test('create idempotent', @TestCreateIdempotent);
  T.Test('turn run', @TestTurnRun);
  T.Test('turn missing sessionId -32602', @TestTurnRunMissingSessionId);
  T.Test('turn unknown session -32602', @TestTurnRunUnknownSession);
  T.Test('state get', @TestStateGet);
  T.Test('unknown method -32601', @TestUnknownMethod);
  T.Test('multi-turn accumulates', @TestMultiTurnAccumulates);
  T.Test('session_start event pushed (M12 S4)', @TestSessionStartEventPushed);
  T.Test('events on repeated creates (M12 S4)', @TestEventsOnRepeatedCreates);
  if not T.Run then
    Halt(1);
  GServer.Free;
  GEventServer.Free;
end.
