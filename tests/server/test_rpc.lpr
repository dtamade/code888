program test_rpc;

{$I nextpas.core.settings.inc}

uses
  nextpas.core.base,
  nextpas.core.exception,
  nextpas.core.json,
  nextpas.core.test,
  code888.server.rpc,
  code888.server.client,
  code888.server.udsrpc,
  code888.server.tcprpc;

procedure TestEncodeDecodeRequest;
var
  E: string;
  D: TJsonRpcDecodeResult;
begin
  E := EncodeJsonRpcMessage(MakeJsonRpcRequest('42', 'initialize', '{"x":1}'));
  D := DecodeJsonRpcMessage(E);
  CheckTrue(D.Ok, 'decode ok: ' + E);
  CheckTrue(D.Msg.Kind = rkRequest, 'kind request');
  CheckTrue(D.Msg.HasId, 'has id');
  CheckEqual('42', D.Msg.IdStr, 'id str');
  CheckEqual('initialize', D.Msg.Method, 'method');
  CheckEqual('{"x":1}', D.Msg.Params, 'params');
end;

procedure TestEncodeDecodeNotification;
var
  E: string;
  D: TJsonRpcDecodeResult;
begin
  E := EncodeJsonRpcMessage(MakeJsonRpcNotification('code888/event', '{"s":1}'));
  D := DecodeJsonRpcMessage(E);
  CheckTrue(D.Ok, 'decode ok: ' + E);
  CheckTrue(D.Msg.Kind = rkNotification, 'kind notification');
  CheckFalse(D.Msg.HasId, 'no id');
  CheckEqual('code888/event', D.Msg.Method, 'method');
  CheckEqual('{"s":1}', D.Msg.Params, 'params');
end;

procedure TestEncodeDecodeResult;
var
  E: string;
  D: TJsonRpcDecodeResult;
begin
  E := EncodeJsonRpcMessage(MakeJsonRpcResult('7', '{"ok":true}'));
  D := DecodeJsonRpcMessage(E);
  CheckTrue(D.Ok, 'decode ok: ' + E);
  CheckTrue(D.Msg.Kind = rkResult, 'kind result');
  CheckEqual('7', D.Msg.IdStr, 'id');
  CheckEqual('{"ok":true}', D.Msg.Result, 'result');
end;

procedure TestEncodeDecodeError;
var
  E: string;
  D: TJsonRpcDecodeResult;
begin
  E := EncodeJsonRpcMessage(MakeJsonRpcError('7', JSONRPC_METHOD_NOT_FOUND, 'method not found', ''));
  D := DecodeJsonRpcMessage(E);
  CheckTrue(D.Ok, 'decode ok: ' + E);
  CheckTrue(D.Msg.Kind = rkError, 'kind error');
  CheckEqual('7', D.Msg.IdStr, 'id');
  CheckEqual(JSONRPC_METHOD_NOT_FOUND, D.Msg.Error.Code, 'error code');
  CheckEqual('method not found', D.Msg.Error.Message, 'error message');
end;

procedure TestIntIdRoundtrip;
var
  E: string;
  D: TJsonRpcDecodeResult;
  M: TJsonRpcMessage;
begin
  M := Default(TJsonRpcMessage);
  M.Kind := rkRequest;
  M.HasId := True;
  M.IdIsInt := True;
  M.IdInt := 42;
  M.Method := 'code888/state/get';
  E := EncodeJsonRpcMessage(M);
  D := DecodeJsonRpcMessage(E);
  CheckTrue(D.Ok, 'decode ok: ' + E);
  CheckTrue(D.Msg.IdIsInt, 'id is int');
  CheckEqual(42, D.Msg.IdInt, 'id value');
end;

procedure TestRejectInvalid;
var
  D: TJsonRpcDecodeResult;
begin
  D := DecodeJsonRpcMessage('{}');
  CheckFalse(D.Ok, 'empty object rejected');
  CheckEqual(JSONRPC_INVALID_REQUEST, D.ErrorCode, 'invalid request code');

  D := DecodeJsonRpcMessage('{"jsonrpc":"2.0","method":"m"}');
  CheckTrue(D.Ok, 'no-id method is a valid notification');
  CheckTrue(D.Msg.Kind = rkNotification, 'kind notification');

  D := DecodeJsonRpcMessage('{"jsonrpc":"2.0","id":1,"method":"m","params":5}');
  CheckTrue(D.Ok, 'id+method is a valid request');
  CheckTrue(D.Msg.Kind = rkRequest, 'kind request');

  D := DecodeJsonRpcMessage('{"jsonrpc":"2.0","id":1,"result":1,"error":{"code":1,"message":"x"}}');
  CheckFalse(D.Ok, 'result+error both rejected');

  D := DecodeJsonRpcMessage('{"jsonrpc":"2.0","id":1,"error":{"message":"x"}}');
  CheckFalse(D.Ok, 'error without code rejected');

  D := DecodeJsonRpcMessage('[1,2]');
  CheckFalse(D.Ok, 'non-object rejected');

  D := DecodeJsonRpcMessage('{"jsonrpc":"2.0","id":true,"method":"m"}');
  CheckFalse(D.Ok, 'bool id rejected');

  { R920：JSON-RPC 2.0 Response MUST 含 result 或 error。
    旧 decoder 把「无 result 无 error 有 id」的畸形帧当 rkResult + 空结果成功。 }
  D := DecodeJsonRpcMessage('{"jsonrpc":"2.0","id":1}');
  CheckFalse(D.Ok, 'response without result rejected');
  CheckEqual(JSONRPC_INVALID_REQUEST, D.ErrorCode, 'invalid request code');

  { 正控：合法空结果是 result:null，不得被误拒（与编码器 B.Null 对称）。 }
  D := DecodeJsonRpcMessage('{"jsonrpc":"2.0","id":1,"result":null}');
  CheckTrue(D.Ok, 'result:null is a valid empty result');
  CheckTrue(D.Msg.Kind = rkResult, 'kind result');
  CheckEqual('null', D.Msg.Result, 'null result carried verbatim');
end;

{ R821：JSON-RPC 版本文面单源（编码 + 校验 + 错误文面三腿同词；round-trip 真路） }
procedure TestJsonRpcVersionSingleSource;
var
  E: string;
  D: TJsonRpcDecodeResult;
begin
  CheckEqual('2.0', JSONRPC_VERSION, 'const single-source');
  E := EncodeJsonRpcMessage(MakeJsonRpcRequest('1', 'm', '{}'));
  CheckTrue(Pos('"jsonrpc":"' + JSONRPC_VERSION + '"', E) > 0,
    'encoder leg single-source');
  D := DecodeJsonRpcMessage(E);
  CheckTrue(D.Ok, 'own version accepted');
  D := DecodeJsonRpcMessage('{"jsonrpc":"1.0","id":1,"method":"m"}');
  CheckFalse(D.Ok, 'foreign version rejected');
  CheckTrue(Pos('jsonrpc must be "' + JSONRPC_VERSION + '"', D.ErrorMessage) > 0,
    'error text leg single-source');
end;

procedure TestFrameRoundtrip;
var
  Payload: string;
  F: string;
  FramePos: Integer;
  OutP: string;
  Fatal: Boolean;
begin
  Payload := '{"jsonrpc":"2.0","id":1,"method":"m"}';
  F := FramePayload(Payload);
  CheckTrue(Pos('Content-Length: ' + IntToStr(Length(Payload)), F) > 0, 'header present');
  FramePos := 1;
  CheckTrue(TryReadFrame(F, FramePos, OutP, Fatal), 'frame read');
  CheckEqual(Payload, OutP, 'payload roundtrip');
  CheckTrue(FramePos > Length(F), 'consumed all');
end;

procedure TestFrameSplitAndMultiple;
var
  P1, P2, Buf: string;
  FramePos: Integer;
  OutP: string;
  Fatal: Boolean;
begin
  P1 := '{"jsonrpc":"2.0","id":1,"method":"a"}';
  P2 := '{"jsonrpc":"2.0","id":2,"method":"b"}';
  Buf := FramePayload(P1) + FramePayload(P2);
  FramePos := 1;
  CheckTrue(TryReadFrame(Buf, FramePos, OutP, Fatal), 'first frame');
  CheckEqual(P1, OutP, 'first payload');
  CheckTrue(TryReadFrame(Buf, FramePos, OutP, Fatal), 'second frame');
  CheckEqual(P2, OutP, 'second payload');

  { 半帧分片：先喂半个头部 }
  Buf := FramePayload(P1);
  FramePos := 1;
  CheckFalse(TryReadFrame(Copy(Buf, 1, 7), FramePos, OutP, Fatal), 'half header waits');
  CheckFalse(Fatal, 'not fatal');
  Buf := Copy(Buf, 1, 7) + Copy(Buf, 8, Length(Buf) - 7);
  CheckTrue(TryReadFrame(Buf, FramePos, OutP, Fatal), 'rest completes');
  CheckEqual(P1, OutP, 'payload after split');
end;

procedure TestFrameBadHeaders;
var
  FramePos: Integer;
  OutP: string;
  Fatal: Boolean;
  Huge: string;
  I: Integer;
begin
  FramePos := 1;
  CheckFalse(TryReadFrame('Content-Length: x'#13#10#13#10'{}', FramePos, OutP, Fatal), 'non-numeric length');
  CheckTrue(Fatal, 'non-numeric fatal');

  FramePos := 1;
  CheckFalse(TryReadFrame('Foo: bar'#13#10#13#10'{}', FramePos, OutP, Fatal), 'missing content-length');
  CheckTrue(Fatal, 'missing fatal');

  { 超长防御：9 MiB 头 }
  Huge := 'Content-Length: ';
  for I := 1 to 9 * 1024 * 1024 do
    Huge := Huge + '1';
  Huge := Huge + #13#10#13#10'{}';
  FramePos := 1;
  CheckFalse(TryReadFrame(Huge, FramePos, OutP, Fatal), 'oversized header');
  CheckTrue(Fatal, 'oversized fatal');

  { 多余头字段（Content-Type 等）应被忽略 }
  FramePos := 1;
  CheckTrue(TryReadFrame('Content-Type: application/vscode-jsonrpc; charset=utf-8'#13#10'Content-Length: 2'#13#10#13#10'{}',
    FramePos, OutP, Fatal), 'extra headers ok');
  CheckEqual('{}', OutP, 'extra headers payload');
end;

{ H5：分隔符只认 CRLF（注释曾写“或 \n\n”，实现从未支持）。
  纯 LF 按数据不足等待、非致命、位针不动；CRLF 正常成帧。 }
procedure TestFrameCrlfOnlyPinned;
var
  FramePos: Integer;
  OutP: string;
  Fatal: Boolean;
begin
  FramePos := 1;
  CheckTrue(TryReadFrame('Content-Length: 2'#13#10#13#10'{}', FramePos, OutP, Fatal), 'crlf frames');
  CheckEqual('{}', OutP, 'crlf payload');
  CheckFalse(Fatal, 'crlf not fatal');
  FramePos := 1;
  CheckFalse(TryReadFrame('Content-Length: 2'#10#10'{}', FramePos, OutP, Fatal), 'lf waits');
  CheckFalse(Fatal, 'lf not fatal');
  CheckEqual(1, FramePos, 'lf leaves position');
end;

{ ── K6.7：类型化客户端最小封装（wire 不变；spawn-CLI 明确拒绝） ── }

procedure TestK67ClientSessionCreate;
var
  D: TJsonRpcDecodeResult;
begin
  D := DecodeJsonRpcMessage(ClientSessionCreate('7'));
  CheckTrue(D.Ok, 'typed request decodes');
  CheckTrue(D.Msg.Kind = rkRequest, 'kind request');
  CheckEqual('code888/session/create', D.Msg.Method, 'method frozen');
  CheckEqual('7', D.Msg.IdStr, 'id carried');
end;

procedure TestK67ClientTurnRun;
var
  D: TJsonRpcDecodeResult;
begin
  D := DecodeJsonRpcMessage(ClientTurnRun('8', 's1', 'hi "q"'));
  CheckTrue(D.Ok, 'turn run decodes');
  CheckEqual('code888/turn/run', D.Msg.Method, 'method frozen');
  CheckTrue(Pos('"sessionId":"s1"', D.Msg.Params) > 0, 'session param camelCase (server reads sessionId)');
  CheckTrue(Pos('hi \"q\"', D.Msg.Params) > 0, 'text escaped not spliced');
end;

procedure TestK67ClientCancelGet;
var
  D: TJsonRpcDecodeResult;
begin
  D := DecodeJsonRpcMessage(ClientTurnCancel('9', 's1'));
  CheckTrue(D.Ok and (D.Msg.Method = 'code888/turn/cancel'), 'cancel method');
  CheckTrue(Pos('"sessionId":"s1"', D.Msg.Params) > 0, 'cancel session camelCase');
  D := DecodeJsonRpcMessage(ClientStateGet('10', 's1'));
  CheckTrue(D.Ok and (D.Msg.Method = 'code888/state/get'), 'get method');
  CheckTrue(Pos('"sessionId":"s1"', D.Msg.Params) > 0, 'get session camelCase');
end;

{ L2：auth/列表形/status 三构造器（方法 + 参数形钉住） }
procedure TestL2ClientAuth;
var
  D: TJsonRpcDecodeResult;
begin
  D := DecodeJsonRpcMessage(ClientAuth('a1', 'sekret-token'));
  CheckTrue(D.Ok and (D.Msg.Method = 'code888/auth'), 'auth method');
  CheckTrue(Pos('"token":"sekret-token"', D.Msg.Params) > 0, 'token param');
end;

procedure TestL2ClientStateList;
var
  D: TJsonRpcDecodeResult;
begin
  D := DecodeJsonRpcMessage(ClientStateList('l1'));
  CheckTrue(D.Ok and (D.Msg.Method = 'code888/state/get'), 'list method is state/get');
  CheckEqual('{}', D.Msg.Params, 'list params empty object (no sessionId = list)');
end;

procedure TestL2ClientControlStatus;
var
  D: TJsonRpcDecodeResult;
begin
  D := DecodeJsonRpcMessage(ClientControlStatus('s1'));
  CheckTrue(D.Ok and (D.Msg.Method = 'code888/control/status'), 'status method');
  CheckEqual('', D.Msg.Params, 'status has no params');
end;

{ L2-2：session/export 构造器（方法 + 三参形钉住） }
procedure TestL2ClientSessionExport;
var
  D: TJsonRpcDecodeResult;
begin
  D := DecodeJsonRpcMessage(ClientSessionExport('e1', 's9', True, 'file'));
  CheckTrue(D.Ok and (D.Msg.Method = 'code888/session/export'), 'export method');
  CheckTrue(Pos('"sessionId":"s9"', D.Msg.Params) > 0, 'export session camelCase');
  CheckTrue(Pos('"sanitize":true', D.Msg.Params) > 0, 'export sanitize bool (not string)');
  CheckTrue(Pos('"destination":"file"', D.Msg.Params) > 0, 'export destination file');
  D := DecodeJsonRpcMessage(ClientSessionExport('e2', 's9', False, 'link'));
  CheckTrue(D.Ok, 'export raw link decodes');
  CheckTrue(Pos('"sanitize":false', D.Msg.Params) > 0, 'export raw maps sanitize false');
  CheckTrue(Pos('"destination":"link"', D.Msg.Params) > 0, 'export destination link');
end;

{ P2-13：jobs/list 构造器（方法 + sessionId 形钉住，与 StateGet 同形）。 }
procedure TestP213ClientJobsList;
var
  D: TJsonRpcDecodeResult;
begin
  D := DecodeJsonRpcMessage(ClientJobsList('j1', 's9'));
  CheckTrue(D.Ok and (D.Msg.Method = 'code888/jobs/list'), 'jobs method');
  CheckTrue(Pos('"sessionId":"s9"', D.Msg.Params) > 0, 'jobs session camelCase');
end;

{ P2-28：session/load + 断点写穿构造器（方法 + 键形钉住；
  load 取 id 键（与 HandleSessionLoad 同形）；set 缺 input/enabled
  即不送（与 BpParamsJson 同形）；clear 取 id 键）。 }
procedure TestP28ClientPrimeShapes;
var
  D: TJsonRpcDecodeResult;
begin
  D := DecodeJsonRpcMessage(ClientSessionLoad('l1', 's9'));
  CheckTrue(D.Ok and (D.Msg.Method = 'code888/session/load'), 'load method');
  CheckTrue(Pos('"id":"s9"', D.Msg.Params) > 0, 'load id');
  D := DecodeJsonRpcMessage(ClientBreakpointSet('w1', 's9', 'b1', 'Read',
    '{"a":1}', False, True));
  CheckTrue(D.Ok and (D.Msg.Method = 'code888/breakpoint/set'), 'set method');
  CheckTrue(Pos('"sessionId":"s9"', D.Msg.Params) > 0, 'set session');
  CheckTrue(Pos('"input":"{', D.Msg.Params) > 0, 'set input');
  CheckFalse(Pos('enabled', D.Msg.Params) > 0, 'set no enabled by default');
  D := DecodeJsonRpcMessage(ClientBreakpointSet('w2', 's9', 'b1', 'Read',
    '', False, True));
  CheckFalse(Pos('input', D.Msg.Params) > 0, 'name-key no input key');
  D := DecodeJsonRpcMessage(ClientBreakpointClear('w3', 's9', 'b1'));
  CheckTrue(D.Ok and (D.Msg.Method = 'code888/breakpoint/clear'),
    'clear method');
  CheckTrue(Pos('"id":"b1"', D.Msg.Params) > 0, 'clear id');
end;

procedure TestK67ClientClassify;
var
  A: TClientAnswer;
begin
  A := ClientClassify(EncodeJsonRpcMessage(MakeJsonRpcResult('1', '{"ok":true}')));
  CheckTrue(A.Kind = cakResult, 'result classified');
  CheckTrue(Pos('"ok":true', A.ResultJson) > 0, 'result carried');
  A := ClientClassify(EncodeJsonRpcMessage(MakeJsonRpcError('1', JSONRPC_INVALID_PARAMS, 'bad params', '')));
  CheckTrue(A.Kind = cakError, 'error classified');
  CheckEqual(JSONRPC_INVALID_PARAMS, A.ErrorCode, 'code carried');
  CheckTrue(Pos('bad params', A.ErrorMessage) > 0, 'message carried');
  A := ClientClassify('this is not json');
  CheckTrue(A.Kind = cakBadFrame, 'bad frame classified');
  { R920：完整但畸形的响应帧（无 result/error）不得被分类为成功结果。 }
  A := ClientClassify('{"jsonrpc":"2.0","id":1}');
  CheckTrue(A.Kind = cakBadFrame, 'malformed response classified as bad frame');
end;

{ P2-29：TCP 期望 id 纯面（请求文取终态 id；bp-1 主请求此前被硬编码
  'tcp-1' 误收致永超时；无 id/坏帧即缺省 'tcp-1'）。 }
procedure TestP29TcpExpectedId;
begin
  CheckEqual('bp-1', TcpExpectedIdOf(
    '{"jsonrpc":"2.0","id":"bp-1","method":"code888/breakpoint/list",' +
    '"params":{"sessionId":"s9"}}'), 'bp-1 carried');
  CheckEqual('tcp-1', TcpExpectedIdOf(ClientStateList('tcp-1')), 'tcp-1 kept');
  CheckEqual('tcp-load', TcpExpectedIdOf(ClientSessionLoad('tcp-load', 's9')),
    'load id carried');
  CheckEqual('tcp-1', TcpExpectedIdOf('this is not json'), 'bad frame default');
end;

{ P2-33 UDS 跟随 params 内点（四参；缺席键不送；读形只 sessionId，
  写形加 id/tool/input；与 TCP `TcpFollowParams` 同形同语义；
  P2-45 六参：缺省不送 enabled 键）。 }
procedure TestP33UdsFollowParams;
var
  S: string;
begin
  S := UdsFollowParams('s9', '', '', '');
  CheckTrue(Pos('"sessionId":"s9"', S) > 0, 'read carries session');
  CheckFalse(Pos('"id"', S) > 0, 'read no id key');
  CheckFalse(Pos('enabled', S) > 0, 'read no enabled key');
  S := UdsFollowParams('s9', 'b1', 'Read', '{"a":1}');
  CheckTrue(Pos('"sessionId":"s9"', S) > 0, 'write carries session');
  CheckTrue(Pos('"id":"b1"', S) > 0, 'write carries id');
  CheckTrue(Pos('"tool":"Read"', S) > 0, 'write carries tool');
  CheckTrue(Pos('"input":"{', S) > 0, 'write carries input');
  CheckFalse(Pos('enabled', S) > 0, 'write default no enabled key');
  S := UdsFollowParams('s9', 'b1', 'Read', '');
  CheckFalse(Pos('input', S) > 0, 'name-key no input key');
  S := UdsFollowParams('s9', 'b1', '', '');
  CheckFalse(Pos('tool', S) > 0, 'clear no tool key');
end;

{ P2-34 跟随 params 跨传输单源（TCP 薄转发 UDS 同源：四形逐字等值；
  行为零变由 P2-32 live 双用例保证，本用例钉住等值防分叉；
  P2-45 六参同形跟进：enabled 缺省不送 + 显式双值等值）。 }
procedure TestP34FollowParamsParity;
var
  A, B: string;
begin
  A := UdsFollowParams('s9', '', '', '');
  B := TcpFollowParams('s9', '', '', '');
  CheckEqual(A, B, 'read parity');
  A := UdsFollowParams('s9', 'b1', 'Read', '{"a":1}');
  B := TcpFollowParams('s9', 'b1', 'Read', '{"a":1}');
  CheckEqual(A, B, 'write parity');
  A := UdsFollowParams('s9', 'b1', 'Read', '');
  B := TcpFollowParams('s9', 'b1', 'Read', '');
  CheckEqual(A, B, 'name-key parity');
  A := UdsFollowParams('s9', 'b1', '', '');
  B := TcpFollowParams('s9', 'b1', '', '');
  CheckEqual(A, B, 'clear parity');
  A := UdsFollowParams('s9', 'b1', 'Read', '{"a":1}');
  CheckFalse(Pos('enabled', A) > 0, 'write default no enabled key');
  A := UdsFollowParams('s9', 'b1', 'Read', '{"a":1}', True, True);
  B := TcpFollowParams('s9', 'b1', 'Read', '{"a":1}', True, True);
  CheckEqual(A, B, 'enabled true parity');
  CheckTrue(Pos('"enabled":true', A) > 0, 'enabled true carried');
  A := UdsFollowParams('s9', 'b1', 'Read', '{"a":1}', True, False);
  B := TcpFollowParams('s9', 'b1', 'Read', '{"a":1}', True, False);
  CheckEqual(A, B, 'enabled false parity');
  CheckTrue(Pos('"enabled":false', A) > 0, 'enabled false carried');
end;

{ R904：坏帧错误响应单源（三条传输共用）——id 尽力回传且保型；
  语法坏到取不到 id 才回落 null。 }
procedure TestDecodeErrorResponseShared;
var
  D: TJsonRpcDecodeResult;
  R: TJsonRpcMessage;
  E: string;
begin
  { 语法坏：id null }
  D := DecodeJsonRpcMessage('{not json');
  CheckFalse(D.Ok, 'syntax bad rejected');
  R := MakeDecodeErrorResponse('{not json', D);
  CheckTrue(R.Kind = rkError, 'error kind');
  CheckEqual(JSONRPC_PARSE_ERROR, R.Error.Code, '-32700');
  CheckFalse(R.HasId, 'unparseable -> id null');

  { 结构坏但 id 可解：int id 必须保型 }
  E := '{"jsonrpc":"1.0","id":7,"method":"x"}';
  D := DecodeJsonRpcMessage(E);
  CheckFalse(D.Ok, 'bad jsonrpc rejected');
  R := MakeDecodeErrorResponse(E, D);
  CheckTrue(R.HasId and R.IdIsInt, 'int id preserved as int');
  CheckEqual(7, R.IdInt, 'int id value');
  CheckEqual(JSONRPC_INVALID_REQUEST, R.Error.Code, '-32600');

  { 结构坏但 id 可解：string id 保型 }
  E := '{"jsonrpc":"1.0","id":"abc","method":"x"}';
  D := DecodeJsonRpcMessage(E);
  CheckFalse(D.Ok, 'bad jsonrpc rejected (string id)');
  R := MakeDecodeErrorResponse(E, D);
  CheckTrue(R.HasId and (not R.IdIsInt), 'string id preserved');
  CheckEqual('abc', R.IdStr, 'string id value');

  { id 为 null → 仍回 null（不是 "null" 字符串） }
  E := '{"jsonrpc":"2.0","id":null,"method":"x"}';
  D := DecodeJsonRpcMessage(E);
  CheckFalse(D.Ok, 'null id rejected as request id');
  R := MakeDecodeErrorResponse(E, D);
  CheckFalse(R.HasId, 'null id stays null');
end;

var
  T: TTestSuite;

begin
  T := TTestSuite.Create('code888 server rpc (M12 S1)');
  T.Test('request roundtrip', @TestEncodeDecodeRequest);
  T.Test('notification roundtrip', @TestEncodeDecodeNotification);
  T.Test('result roundtrip', @TestEncodeDecodeResult);
  T.Test('error roundtrip', @TestEncodeDecodeError);
  T.Test('decode error response single-source (R904)', @TestDecodeErrorResponseShared);
  T.Test('int id roundtrip', @TestIntIdRoundtrip);
  T.Test('strict rejection', @TestRejectInvalid);
  T.Test('R821 jsonrpc-version single-source', @TestJsonRpcVersionSingleSource);
  T.Test('frame roundtrip', @TestFrameRoundtrip);
  T.Test('frame split + multiple', @TestFrameSplitAndMultiple);
  T.Test('frame bad headers', @TestFrameBadHeaders);
  T.Test('frame crlf only pinned (H5)', @TestFrameCrlfOnlyPinned);
  T.Test('K6.7 client session create', @TestK67ClientSessionCreate);
  T.Test('K6.7 client turn run params', @TestK67ClientTurnRun);
  T.Test('K6.7 client cancel/get', @TestK67ClientCancelGet);
  T.Test('L2 client auth', @TestL2ClientAuth);
  T.Test('L2 client state list shape', @TestL2ClientStateList);
  T.Test('L2 client control status shape', @TestL2ClientControlStatus);
  T.Test('L2-2 client session export shape', @TestL2ClientSessionExport);
  T.Test('P2-13 client jobs list shape', @TestP213ClientJobsList);
  T.Test('P2-28 client prime shapes', @TestP28ClientPrimeShapes);
  T.Test('P2-29 tcp expected id', @TestP29TcpExpectedId);
  T.Test('P2-33 uds follow params', @TestP33UdsFollowParams);
  T.Test('P2-34 follow params parity', @TestP34FollowParamsParity);
  T.Test('K6.7 client classify roundtrip', @TestK67ClientClassify);
  if not T.Run then
    Halt(1);
end.
