{ M14 server.http/web 门测：桥接纯函数 + 鉴权通道 + 路由装配 + 跟随会话维 + 事件驱动缺省。
  薄覆盖：HandleRpcJson 复用 TAgentServer.Handle；token 提取双通道；
  路由 /healthz + /readyz 免鉴权，/rpc + /ws + /event 存在；
  Bearer 经 core.text.strings 单源剥离；ServerHttpOptions 禁 threaded 回退。 }
program test_http;

{$I nextpas.core.settings.inc}

uses
  nextpas.core.base,
  nextpas.core.json,
  nextpas.core.test,
  nextpas.core.http.base,
  nextpas.core.http.intf,
  nextpas.core.http.server,
  nextpas.core.http.router,
  nextpas.core.http.headers,
  nextpas.core.http.middleware.healthcheck,
  nextpas.core.net.server.base,
  code888.server.rpc,
  code888.server.agent,
  code888.server.gate,
  code888.server.http,
  code888.server.web,
  code888.session;

procedure TestRpcBridgeRoundtrip;
var
  LServer: TAgentServer;
  LGates: TSessionGateTable;
  LResp: string;
  LDec: TJsonRpcDecodeResult;
begin
  LGates := TSessionGateTable.Create;
  try
    LServer := TAgentServer.Create('/tmp/code888-http-test', nil, LGates, nil, '', nil);
    try
      LResp := THttpAgentBridge.HandleRpcJson(
        EncodeJsonRpcMessage(MakeJsonRpcRequest('1', 'code888/control/ping', '{}')), LServer);
      LDec := DecodeJsonRpcMessage(LResp);
      CheckTrue(LDec.Ok, 'bridge response decodes');
      CheckTrue(LDec.Msg.Kind = rkResult, 'ping returns result');
    finally
      LServer.Free;
    end;
  finally
    LGates.Free;
  end;
end;

procedure TestRpcBridgeBadFrame;
var
  LServer: TAgentServer;
  LGates: TSessionGateTable;
  LResp: string;
  LDec: TJsonRpcDecodeResult;
begin
  LGates := TSessionGateTable.Create;
  try
    LServer := TAgentServer.Create('/tmp/code888-http-test', nil, LGates, nil, '', nil);
    try
      LResp := THttpAgentBridge.HandleRpcJson('{not json', LServer);
      LDec := DecodeJsonRpcMessage(LResp);
      CheckTrue(LDec.Ok, 'bridge error envelope decodes');
      CheckTrue(LDec.Msg.Kind = rkError, 'bad frame returns error');
      CheckEqual(-32700, LDec.Msg.Error.Code, 'parse error code');
    finally
      LServer.Free;
    end;
  finally
    LGates.Free;
  end;
end;

procedure TestRpcBridgeUnauthorized;
var
  LServer: TAgentServer;
  LGates: TSessionGateTable;
  LResp: string;
  LDec: TJsonRpcDecodeResult;
begin
  LGates := TSessionGateTable.Create;
  try
    LServer := TAgentServer.Create('/tmp/code888-http-test', nil, LGates, nil, 'secret', nil);
    try
      LResp := THttpAgentBridge.HandleRpcJson(
        EncodeJsonRpcMessage(MakeJsonRpcRequest('2', 'code888/control/ping', '{}')), LServer);
      LDec := DecodeJsonRpcMessage(LResp);
      CheckTrue(LDec.Ok, 'auth error envelope decodes');
      CheckTrue(LDec.Msg.Kind = rkError, 'unauthenticated blocked');
      CheckEqual(-32001, LDec.Msg.Error.Code, 'unauthorized code');
    finally
      LServer.Free;
    end;
  finally
    LGates.Free;
  end;
end;

procedure TestRouterAssembly;
var
  LGates: TSessionGateTable;
  LRouter: IHttpRouter;
begin
  LGates := TSessionGateTable.Create;
  try
    LRouter := NewServerHttpRouter('/tmp/code888-http-test', LGates, 'secret');
    CheckTrue(LRouter <> nil, 'router assembled');
  finally
    LGates.Free;
  end;
end;

procedure TestFollowFilter;
var
  LServer: TAgentServer;
  LGates: TSessionGateTable;
  LDec: TJsonRpcDecodeResult;
  LResp: TJsonRpcMessage;
  LHas: Boolean;
  LStop: Boolean;
begin
  LGates := TSessionGateTable.Create;
  try
    LServer := TAgentServer.Create('/tmp/code888-http-test', nil, LGates, nil, '', nil);
    try
      LDec := DecodeJsonRpcMessage(
        EncodeJsonRpcMessage(MakeJsonRpcRequest('1',
          'code888/event/subscribe', '{"sessionIds":["s1"]}')));
      CheckTrue(LDec.Ok, 'decode envelope ok');
      LServer.Handle(DecodeJsonRpcMessage(
        EncodeJsonRpcMessage(MakeJsonRpcRequest('1',
          'code888/event/subscribe', '{"sessionIds":["s1"]}'))).Msg,
        LResp, LHas, LStop);
      CheckTrue(LHas, 'subscribe responds');
      CheckTrue(LServer.IsFollower, 'follower flagged');
      LServer.Handle(DecodeJsonRpcMessage(
        EncodeJsonRpcMessage(MakeJsonRpcRequest('2',
          'code888/turn/cancel', '{"sessionId":"s1"}'))).Msg,
        LResp, LHas, LStop);
      CheckTrue(LHas and (LResp.Kind = rkError), 'follower cancel refused');
      LDec := DecodeJsonRpcMessage(EncodeJsonRpcMessage(LResp));
      CheckTrue(LDec.Ok, 'follower error envelope decodes');
      CheckEqual(-32602, LDec.Msg.Error.Code, 'follower cancel code');
      CheckTrue(LDec.Msg.Error.Message <> '', 'follower error message');
    finally
      LServer.Free;
    end;
  finally
    LGates.Free;
  end;
end;

procedure TestWebAssembly;
var
  LRouter: IHttpRouter;
begin
  LRouter := NewServerWebRouter('');
  CheckTrue(LRouter <> nil, 'web router assembled');
  CheckTrue(Pos('/ui/', WebIndexHtml) > 0, 'index self-contained');
  CheckTrue(Pos('manifest', WebIndexHtml) > 0, 'pwa manifest linked');
end;

procedure TestBearerSingleSource;
var
  LHeaders: IHttpHeaders;
begin
  LHeaders := NewHttpHeaders;
  LHeaders.SetHeader('authorization', 'Bearer secret123');
  CheckEqual('secret123', THttpAgentBridge.ExtractBearer(LHeaders), 'bearer happy');
  LHeaders.SetHeader('authorization', 'Bearer   spaced  ');
  CheckEqual('spaced', THttpAgentBridge.ExtractBearer(LHeaders), 'bearer trims');
  LHeaders.SetHeader('authorization', 'bearer lower');
  CheckEqual('', THttpAgentBridge.ExtractBearer(LHeaders), 'lowercase miss fail-closed');
  LHeaders.SetHeader('authorization', 'Bearer');
  CheckEqual('', THttpAgentBridge.ExtractBearer(LHeaders), 'short miss fail-closed');
  LHeaders.SetHeader('authorization', '');
  CheckEqual('', THttpAgentBridge.ExtractBearer(LHeaders), 'empty fail-closed');
  CheckEqual('', THttpAgentBridge.ExtractBearer(nil), 'nil fail-closed');
end;

procedure TestServerHttpOptionsEventDriven;
var
  LOpts: THttpServerOptions;
begin
  LOpts := ServerHttpOptions;
  CheckTrue(LOpts.Backend <> tsbThreaded, 'production options ban threaded');
end;

var
  T: TTestSuite;

begin
  T := TTestSuite.Create('code888 server http (M14 R2)');
  T.Test('rpc bridge roundtrip', @TestRpcBridgeRoundtrip);
  T.Test('rpc bridge bad frame', @TestRpcBridgeBadFrame);
  T.Test('rpc bridge unauthorized', @TestRpcBridgeUnauthorized);
  T.Test('router assembly', @TestRouterAssembly);
  T.Test('follow filter + cancel refused', @TestFollowFilter);
  T.Test('web assembly', @TestWebAssembly);
  T.Test('bearer single-source fail-closed', @TestBearerSingleSource);
  T.Test('server http options event-driven', @TestServerHttpOptionsEventDriven);
  if not T.Run then
    Halt(1);
end.
