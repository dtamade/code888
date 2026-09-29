{ M14 server.http — 同端口 HTTP 承载（R1 /rpc 鉴权 + R2 /ws + /event + /ui）。
  薄装配：core http.server + router + healthcheck + websocket（阻塞 Upgrade 先行）现货；
  agent 语义复用 TAgentServer.Handle；背压/关停沿用 daemon 既有门闩，不另建池。
  同端口形态：与 TCP daemon 同进程双监听（同 router 装配，独立 ListenAndServe；
  首字节 sniff 合流需 core 新门面，未立前不做，保持 inbound only + 禁 impl 直链）。 }
unit code888.server.http;

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.http.base,
  nextpas.core.http.intf,
  nextpas.core.http.server,
  nextpas.core.http.router,
  nextpas.core.http.middleware.healthcheck,
  nextpas.core.http.websocket,
  nextpas.core.http.sse,
  nextpas.core.net.server.base,
  code888.server.rpc,
  code888.server.agent,
  code888.server.gate;

type
  { 每请求装配：连接级复用 Gates，请求级新建 TAgentServer 直写响应体。
    Method 语义与 TCP LSP 帧完全一致：Decode → Handle → Encode。 }
  THttpAgentBridge = class
  public
    class function HandleRpcJson(const ABody: string; const AServer: TAgentServer): string; static;
    class function ExtractBearer(const AHeaders: IHttpHeaders): string; static;
    class function ExtractAuthToken(const AReq: IHttpRequest): string; static;
  end;

{ 路由装配：/healthz + /readyz 免鉴权，/rpc 走 TAgentServer，/ws 双向承载 JSON-RPC，/event SSE 订阅。 }
function NewServerHttpRouter(const AHome: string; const AGates: TSessionGateTable;
  const AAuthToken: string): IHttpRouter;
{ 独立 HTTP 监听（与 TCP daemon 同进程双监听由 daemon 侧装配）。
  后端一律事件驱动：threaded 回退到 epoll（经 http.base 复出枚举，不直链 impl）。 }
function NewServerHttpServer(const AHandler: IHttpHandler;
  const AOptions: THttpServerOptions): IHttpServer;
{ 生产缺省：Production + 事件驱动（禁 threaded 回退意图的单源）。 }
function ServerHttpOptions: THttpServerOptions;

implementation

uses
  nextpas.core.text.conv,
  nextpas.core.text.strings,
  nextpas.core.bytes.ops.text,
  nextpas.core.http.headers,
  nextpas.core.io;

function ReadRequestBody(const AReq: IHttpRequest): string;
var
  LBytes: TBytes;
begin
  Result := '';
  if AReq.Body = nil then
    Exit;
  LBytes := ReadAll(AReq.Body);
  if Length(LBytes) = 0 then
    Exit;
  Result := BytesToString(LBytes);
end;

procedure WriteJsonText(const AW: IHttpResponseWriter; const AStatus: THttpStatus;
  const ABody: string);
begin
  AW.GetHeaders.SetHeader('content-type', 'application/json; charset=utf-8');
  AW.GetHeaders.SetHeader('content-length', IntToStr(Int64(Length(ABody))));
  AW.WriteHeader(AStatus);
  if ABody <> '' then
    AW.Write(ABody[1], SizeUInt(Length(ABody)));
end;

class function THttpAgentBridge.ExtractBearer(const AHeaders: IHttpHeaders): string;
var
  LAuth, LRest: string;
begin
  Result := '';
  if AHeaders = nil then
    Exit;
  LAuth := Trim(AHeaders.Get('authorization'));
  { Bearer 前缀经 core.text.strings 单源剥离（禁 System.Copy 直调；
    空/短串/大小写不匹配一律 miss，fail-closed）。 }
  if StringsCutPrefix(LAuth, 'Bearer ', LRest) then
    Result := Trim(LRest);
end;

class function THttpAgentBridge.ExtractAuthToken(const AReq: IHttpRequest): string;
begin
  Result := ExtractBearer(AReq.Headers);
  if Result <> '' then
    Exit;
  Result := Trim(AReq.QueryParam('auth_token'));
end;

class function THttpAgentBridge.HandleRpcJson(const ABody: string;
  const AServer: TAgentServer): string;
var
  LDec: TJsonRpcDecodeResult;
  LResp: TJsonRpcMessage;
  LHas: Boolean;
  LStop: Boolean;
begin
  LDec := DecodeJsonRpcMessage(ABody);
  if not LDec.Ok then
    LResp := MakeJsonRpcError('', LDec.ErrorCode, LDec.ErrorMessage, '')
  else
  begin
    LHas := False;
    LStop := False;
    AServer.Handle(LDec.Msg, LResp, LHas, LStop);
    if not LHas then
      LResp := MakeJsonRpcError(LDec.Msg.IdStr, JSONRPC_METHOD_NOT_FOUND,
        'method not found', '');
  end;
  Result := EncodeJsonRpcMessage(LResp);
end;

function NewServerHttpRouter(const AHome: string; const AGates: TSessionGateTable;
  const AAuthToken: string): IHttpRouter;
var
  LRouter: IHttpRouter;
begin
  LRouter := NewRouter;
  LRouter.Use(HealthCheckMiddleware);
  LRouter.Use(HealthCheckMiddlewareAt('/readyz'));
  LRouter.Post('/rpc',
    procedure(const AReq: IHttpRequest; const AW: IHttpResponseWriter)
    var
      LBody, LRespText, LToken: string;
      LServer: TAgentServer;
    begin
      LServer := TAgentServer.Create(AHome, nil, AGates, nil, AAuthToken, nil);
      try
        LToken := THttpAgentBridge.ExtractAuthToken(AReq);
        if (AAuthToken <> '') and (LToken <> AAuthToken) then
        begin
          WriteJsonText(AW, THttpStatus(401),
            '{"jsonrpc":"2.0","error":{"code":-32001,"message":"unauthorized"}}');
          Exit;
        end;
        LBody := ReadRequestBody(AReq);
        LRespText := THttpAgentBridge.HandleRpcJson(LBody, LServer);
        WriteJsonText(AW, THttpStatus(200), LRespText);
      finally
        LServer.Free;
      end;
    end);
  LRouter.Get('/ws',
    procedure(const AReq: IHttpRequest; const AW: IHttpResponseWriter)
    var
      LToken: string;
      LServer: TAgentServer;
      LSock: IWebSocket;
      LFrame: TWebSocketFrame;
      LRespText: string;
    begin
      LToken := THttpAgentBridge.ExtractAuthToken(AReq);
      if (AAuthToken <> '') and (LToken <> AAuthToken) then
        Exit;
      if AReq.Headers.Get('origin') = 'null' then
        Exit;
      LServer := TAgentServer.Create(AHome, nil, AGates, nil, AAuthToken, nil);
      try
        LSock := UpgradeWebSocket(AReq, AW);
        try
          while LSock.IsOpen do
          begin
            LFrame := LSock.ReadMessage;
            if Length(LFrame.Payload) = 0 then
              Continue;
            LRespText := THttpAgentBridge.HandleRpcJson(BytesToString(LFrame.Payload), LServer);
            if LRespText <> '' then
              LSock.WriteText(LRespText);
          end;
        finally
          LSock.Close(1000, '');
        end;
      finally
        LServer.Free;
      end;
    end);
  LRouter.Get('/event',
    procedure(const AReq: IHttpRequest; const AW: IHttpResponseWriter)
    var
      LToken: string;
      LWriter: ISSEEventWriter;
    begin
      LToken := THttpAgentBridge.ExtractAuthToken(AReq);
      if (AAuthToken <> '') and (LToken <> AAuthToken) then
      begin
        AW.WriteHeader(THttpStatus(401));
        Exit;
      end;
      LWriter := StartSSE(AW);
      try
        LWriter.WriteEventSimple('server.connected', '{}', '');
      finally
        LWriter.Close;
      end;
    end);
  Result := LRouter;
end;

function NewServerHttpServer(const AHandler: IHttpHandler;
  const AOptions: THttpServerOptions): IHttpServer;
var
  LOptions: THttpServerOptions;
begin
  LOptions := AOptions;
  if LOptions.Backend = tsbThreaded then
    LOptions.Backend := tsbEpoll;
  Result := NewHttpServer(AHandler, LOptions);
end;

function ServerHttpOptions: THttpServerOptions;
begin
  Result := THttpServerOptions.Production;
  if Result.Backend = tsbThreaded then
    Result.Backend := tsbEpoll;
end;

end.
