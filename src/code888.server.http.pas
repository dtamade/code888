{ M14 server.http — 同端口 HTTP 承载（R1 /rpc鉴权 + R2 /ws + /event + /ui）。
  薄装配：core http.server + router + healthcheck + websocket（阻塞 Upgrade 先行）现货；
  agent 语义复用 TAgentServer.Handle；背压/关停沿用 daemon 既有门闩，不另建池。
  同端口合流：daemon 首包 sniff 为 HTTP 时经 ServeAcceptedHttpConn 跑完 H1
  会话（core http.server 门面，prefix 重放落 core）；禁 impl 直链。 }
unit code888.server.http;

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.net.intf,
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
  code888.server.gate,
  code888.server.sessions,
  code888.server.eventhub,
  code888.server.web;

type
  { daemon 侧合流缝：IHttpHandler 别名经本单元导出，daemon 不直链 core http.intf。 }
  ICode888HttpHandler = nextpas.core.http.intf.IHttpHandler;
  { 每请求装配：router 级复用 registry，请求级新建 TAgentServer 直写响应体。
    Method 语义与 TCP LSP 帧完全一致：Decode → Handle → Encode。 }
  THttpAgentBridge = class
  public
    class function HandleRpcJson(const ABody: string; const AServer: TAgentServer): string; static;
    class function ExtractBearer(const AHeaders: IHttpHeaders): string; static;
    class function ExtractAuthToken(const AReq: IHttpRequest): string; static;
  end;

{ 路由装配：/healthz + /readyz 免鉴权，/rpc 走 TAgentServer，/ws 双向承载 JSON-RPC，/event SSE 订阅。
  nil ASessions = router 自持 registry；借用的 AGates/AEventHub 须活过 router。 }
function NewServerHttpRouter(const AHome: string; const AGates: TSessionGateTable;
  const AAuthToken: string; const AEventHub: TEventHub = nil;
  const ASessions: IServerSessionRegistry = nil): IHttpRouter;
{ Loopback freeze (P01): hello 帧判定纯函数（/rpc 传输门与门测共用单源：
  方法 == code888/hello 的 request 才免 bearer；余下一律走既有 401）。 }
function HttpRpcIsHello(const ABody: string): Boolean;
{ 独立 HTTP 监听（与 TCP daemon 同进程双监听由 daemon 侧装配）。
  后端一律事件驱动：threaded 回退到 epoll（经 http.base 复出枚举，不直链 impl）。 }
function NewServerHttpServer(const AHandler: IHttpHandler;
  const AOptions: THttpServerOptions): IHttpServer;
{ 生产缺省：Production + 事件驱动（禁 threaded 回退意图的单源）。 }
function ServerHttpOptions: THttpServerOptions;
{ 同端口合流：已 Accept 且 sniff 为 HTTP 的连接，同连接线程跑完 H1 会话。
  由 daemon 的 ServeConnDirect/ServeConnSlotDirect/reactor 转交调用；
  连接阻塞面由调用方在转交前切好，无新线程。 }
procedure ServeHttpConn(const AConn: ITcpStream; const AHandler: IHttpHandler;
  const AOptions: THttpServerOptions; const APrefix: string);
{ 首包动词判定（纯函数）：daemon 首包直判与回退 sniff 共用单源。 }
function HttpPrefixIsMethod(const ABuf: string): Boolean;
{ 非阻塞首段 sniff：HTTP 动词起首即 True 并带回已消费段；余下走 LSP 帧。
  最多读 7 字节，无线程、无语义改动。 }
function ConnSniffHttp(const AConn: ITcpStream; out ASniff: string): Boolean;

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
    { R904：与 stdio/daemon 同源构造（此前恒回 id:null，坏请求的 id 丢了，
      客户端无法与在飞请求对账）。 }
    LResp := MakeDecodeErrorResponse(ABody, LDec)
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

{ Loopback freeze: 仅当 body 解码为 method == code888/hello 的 request 才 True；
  坏帧/通知/它法一律 False（fail-closed，走既有 401）。 }
function HttpRpcIsHello(const ABody: string): Boolean;
var
  LDec: TJsonRpcDecodeResult;
begin
  Result := False;
  LDec := DecodeJsonRpcMessage(ABody);
  Result := LDec.Ok and (LDec.Msg.Kind = rkRequest) and
    (LDec.Msg.Method = 'code888/hello');
end;

function NewServerHttpRouter(const AHome: string; const AGates: TSessionGateTable;
  const AAuthToken: string; const AEventHub: TEventHub;
  const ASessions: IServerSessionRegistry): IHttpRouter;
var
  LRouter: IHttpRouter;
  LSessions: IServerSessionRegistry;
  LOptions: TServerSessionOptions;
begin
  LSessions := ASessions;
  if LSessions = nil then
  begin
    LOptions := Default(TServerSessionOptions);
    LOptions.Gates := AGates;
    LOptions.EventHub := AEventHub;
    LSessions := NewServerSessionRegistry(AHome, LOptions,
      @AgentSessionEventRoute);
  end;
  { MC1.2：两个 handler 闭包强持同一个 registry，独立请求不再释放 owner。
    daemon 传入的 canonical 配置/provider/审批/断点由 agent 构造器消费；
    HTTP/WS 仍同步直回，不装配连接 Sink 或异步 pump。 }
  LRouter := NewRouter;
  LRouter.Use(HealthCheckMiddleware);
  LRouter.Use(HealthCheckMiddlewareAt('/readyz'));
  LRouter.Post('/rpc',
    procedure(const AReq: IHttpRequest; const AW: IHttpResponseWriter)
    var
      LBody, LRespText, LToken: string;
      LServer: TAgentServer;
    begin
      LServer := TAgentServer.Create(AHome, nil, AGates, nil, AAuthToken, nil,
        nil, nil, LSessions);
      try
        { R-B84 / MC1.2：共享 hub 随 registry 注入，不能用入口缺省值
          覆盖 daemon 的 canonical 运行上下文。 }
        LBody := ReadRequestBody(AReq);
        LToken := THttpAgentBridge.ExtractAuthToken(AReq);
        { Loopback freeze: hello pre-auth（传输门）。R905：传输门通过后必须
          把**消息层**门置为已放行——`/rpc` 每请求新建 TAgentServer
          （FAuthed=False），否则带合法 bearer 的普通方法仍回 -32001，
          HTTP 面除 hello/auth 外无方法可用（实测）。
          常量时间比较与 UDS `code888/auth` 同源：同一 secret 不因入口降级。 }
        if (AAuthToken <> '') and
          (not ConstantTimeStrEq(LToken, AAuthToken)) and
          (not HttpRpcIsHello(LBody)) then
        begin
          WriteJsonText(AW, THttpStatus(401),
            '{"jsonrpc":"2.0","error":{"code":-32001,"message":"unauthorized"}}');
          Exit;
        end;
        if (AAuthToken = '') or ConstantTimeStrEq(LToken, AAuthToken) then
          LServer.MarkTransportAuthed;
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
      { R905：拒绝必须诚实——此前裸 Exit 让 core 默认回 200 OK（客户端
        以为握手成功、实际未升级）；401/403 才是真话。 }
      if (AAuthToken <> '') and (not ConstantTimeStrEq(LToken, AAuthToken)) then
      begin
        AW.WriteHeader(HTTP_STATUS_UNAUTHORIZED);
        Exit;
      end;
      if AReq.Headers.Get('origin') = 'null' then
      begin
        AW.WriteHeader(HTTP_STATUS_FORBIDDEN);
        Exit;
      end;
      LServer := TAgentServer.Create(AHome, nil, AGates, nil, AAuthToken, nil,
        nil, nil, LSessions);
      try
        { 与 /rpc 同源：owner/hub 随 registry，鉴权仍归本连接。 }
        if (AAuthToken = '') or ConstantTimeStrEq(LToken, AAuthToken) then
          LServer.MarkTransportAuthed;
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
      if (AAuthToken <> '') and (not ConstantTimeStrEq(LToken, AAuthToken)) then
      begin
        AW.WriteHeader(HTTP_STATUS_UNAUTHORIZED);
        Exit;
      end;
      LWriter := StartSSE(AW);
      try
        LWriter.WriteEventSimple('server.connected', '{}', '');
      finally
        LWriter.Close;
      end;
    end);
  { R-B83：把 PWA（/ui/、/ui/chat、/ui/approve、manifest、sw.js）挂到**同一个**
    router 上。在此之前 `NewServerWebRouter` 只有单测在调用——生产 daemon 的
    HTTP 面没有 /ui/*，手机打开 `/ui/chat` 是 404（真机探针实测）。
    一个端口、一套路由：App/浏览器与 RPC 同源，无第二套反代。 }
  RegisterServerWeb(LRouter, '');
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

{ 同上：daemon 首包 sniff 消费段经 core prefix 重放回流上。 }
procedure ServeHttpConn(const AConn: ITcpStream; const AHandler: IHttpHandler;
  const AOptions: THttpServerOptions; const APrefix: string);
begin
  ServeAcceptedHttpConn(AConn, AHandler, AOptions, APrefix);
end;

{ M14: 首包动词判定纯算——GET/POST/PUT/DELETE/HEAD/OPTIONS/PATCH 起首
  （大小写折叠）；4 字节以下永假。 }
function HttpPrefixIsMethod(const ABuf: string): Boolean;
var
  LHead: string;
  I: Integer;
begin
  Result := False;
  if Length(ABuf) < 4 then
    Exit;
  LHead := System.Copy(ABuf, 1, 8);
  for I := 1 to Length(LHead) do
    if (LHead[I] >= 'a') and (LHead[I] <= 'z') then
      LHead[I] := AnsiChar(Ord(LHead[I]) - 32);
  Result := (System.Copy(LHead, 1, 4) = 'GET ') or (System.Copy(LHead, 1, 5) = 'POST ') or
    (System.Copy(LHead, 1, 4) = 'PUT ') or (System.Copy(LHead, 1, 7) = 'DELETE ') or
    (System.Copy(LHead, 1, 5) = 'HEAD ') or (System.Copy(LHead, 1, 8) = 'OPTIONS ') or
    (System.Copy(LHead, 1, 6) = 'PATCH ');
end;

{ M14: 首字节 sniff——HTTP 动词起首进 HTTP transport 同连接服务；余下走 LSP 帧。
  判定经 TryRead 非阻塞读首段（连接线程内一次，最多 7 字节快照进 sniff
  缓冲供 HTTP 侧重放），无线程、无语义改动。 }
function ConnSniffHttp(const AConn: ITcpStream; out ASniff: string): Boolean;
const
  SNIFF_N = 7;
var
  LBuf: array[0..SNIFF_N - 1] of Byte;
  LGot: SizeUInt;
  LText: string;
  LRt: ITcpStreamRuntime;
  LR: TTcpStreamIOResult;
begin
  Result := False;
  ASniff := '';
  FillChar(LBuf[0], SNIFF_N, 0);
  LRt := nil;
  try
    AConn.QueryInterface(ITcpStreamRuntime, LRt);
  except
    Exit;
  end;
  if LRt = nil then
    Exit;
  try
    LR := LRt.TryRead(LBuf[0], SNIFF_N, LGot);
  except
    Exit;
  end;
  if (LR <> tsiorOk) or (LGot < 4) then
    Exit;
  SetString(LText, PAnsiChar(@LBuf[0]), Integer(LGot));
  Result := HttpPrefixIsMethod(LText);
  if Result then
    ASniff := LText;
end;

end.
