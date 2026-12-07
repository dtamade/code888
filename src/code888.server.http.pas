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
  nextpas.core.net.server,
  nextpas.core.net.server.ws,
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

{ MC1.3：WS 帧分派回调。daemon 装配时注入 AgentHandlerDaemon 的包装，
  避免 http→daemon 循环 uses。返回 True=响应已写回或已 defer，
  False=无响应（调用方按需回 method not found）。 }
type
  TWsRpcDispatch = function(const AMsg: TJsonRpcMessage;
    const AServer: TAgentServer;
    const ASession: IWebSocketFrameSession): Boolean;

{ MC1.3：注册/注销 WS 分派回调（daemon 装配与关停时调用；
  未注册时 /ws 走旧同步 UpgradeWebSocket 回环，行为不变）。 }
procedure SetWsRpcDispatch(const ADispatch: TWsRpcDispatch);
function WsRpcDispatchInstalled: Boolean;

implementation

uses
  nextpas.core.text.conv,
  nextpas.core.text.strings,
  nextpas.core.bytes.ops.text,
  nextpas.core.http.headers,
  nextpas.core.net.server.ws.session,
  nextpas.core.io,
  nextpas.core.fs,
  code888.server.transport;

{ MC1.3：注册/注销 WS 分派回调（daemon 装配与关停时调用；
  未注册时 /ws 走旧同步 UpgradeWebSocket 回环，行为不变）。 }
var
  GWsRpcDispatch: TWsRpcDispatch = nil;

procedure SetWsRpcDispatch(const ADispatch: TWsRpcDispatch);
begin
  GWsRpcDispatch := ADispatch;
end;

{ LR-22a: browser origin allowlist. Empty Origin is allowed (non-browser CLI);
  localhost/loopback origins are allowed; everything else is rejected. }
function HttpOriginAllowed(const AOrigin: string): Boolean;
var
  O: string;
begin
  O := LowerCase(Trim(AOrigin));
  if O = '' then
    Exit(True);
  if O = 'null' then
    Exit(False);
  Result := (Pos('http://127.0.0.1:', O) = 1) or
    (O = 'http://127.0.0.1') or
    (Pos('http://localhost:', O) = 1) or
    (O = 'http://localhost') or
    (Pos('http://[::1]', O) = 1) or
    (Pos('https://127.0.0.1', O) = 1) or
    (Pos('https://localhost', O) = 1);
end;

function WsRpcDispatchInstalled: Boolean;
begin
  Result := GWsRpcDispatch <> nil;
end;

const
  { MC1.3 第二次反哺：WS 帧会话 reply 保留槽（默认出站上限 64KiB 的 1/4）。
    通知只能用 64KiB−16KiB；reply/控制/关帧可用满全部额度。不扩大总容量。 }
  NET_WS_REPLY_RESERVE_BYTES = 16 * 1024;

type
  { MC1.3：/ws 事件驱动 sink。连接生命周期归 core 帧会话；本 sink 强引用
    agent server 保活（turn 异步任务的响应在 server 终态后仍需写回），
    reactor 上下文里分发 JSON-RPC，deferred 响应经 SendTextFromWorker
    回投（原请求 ID 由 agent 构造的响应自带）。 }
  TWsAgentSink = class(TInterfacedObject, IWebSocketFrameSink)
  private
    FServer: TAgentServer;
    FDispatch: TWsRpcDispatch;
    FSession: IWebSocketFrameSession;
    FClosed: Boolean;
  public
    constructor Create(const AServer: TAgentServer;
      const ADispatch: TWsRpcDispatch);
    destructor Destroy; override;
    procedure SessionTo(const ASession: IWebSocketFrameSession);
    procedure OnSessionEvent(const AEvent: TNetWsSessionEvent;
      const AFrame: TNetWsFrame);
  end;

constructor TWsAgentSink.Create(const AServer: TAgentServer;
  const ADispatch: TWsRpcDispatch);
begin
  inherited Create;
  FServer := AServer;
  FDispatch := ADispatch;
  FClosed := False;
  { 生命周期对齐 daemon 连接模型：在飞 +1 覆盖「移交后连接仍活」窗口；
    Closed 时 FreeDeferred（在飞 0 当场释放，否则交最后退出者）。 }
  FServer.RetainInFlight;
end;

destructor TWsAgentSink.Destroy;
begin
  if (FServer <> nil) and (not FClosed) then
    FServer.ReleaseInFlight;
  FSession := nil;
  FServer := nil;
  inherited Destroy;
end;

procedure TWsAgentSink.SessionTo(const ASession: IWebSocketFrameSession);
begin
  FSession := ASession;
  { daemon 分派回调经 server.RpcSinkCtx 找回本连接出站端点（原子引用）。 }
  if FServer <> nil then
    FServer.SetRpcSinkCtx(ASession);
end;

procedure TWsAgentSink.OnSessionEvent(const AEvent: TNetWsSessionEvent;
  const AFrame: TNetWsFrame);
var
  D: TJsonRpcDecodeResult;
  Resp: TJsonRpcMessage;
begin
  case AEvent of
    nwsEventFrame:
      begin
        if (AFrame.Opcode <> 1) or (Length(AFrame.Payload) = 0) then
          Exit;
        D := DecodeJsonRpcMessage(BytesToString(AFrame.Payload));
        if not D.Ok then
        begin
          Resp := MakeDecodeErrorResponse(BytesToString(AFrame.Payload), D);
          if FSession <> nil then
            FSession.SendTextReply(EncodeJsonRpcMessage(Resp));
          Exit;
        end;
        if (D.Msg.Kind = rkRequest) and (FSession <> nil) then
        begin
          { 请求：交 daemon 注入的分派回调（控制同步回复、turn 异步）。
            回调返回 False=方法未处理，按 JSON-RPC 回 -32601。 }
          if not FDispatch(D.Msg, FServer, FSession) then
          begin
            Resp := MakeJsonRpcError(D.Msg.IdStr, JSONRPC_METHOD_NOT_FOUND,
              'method not found: ' + D.Msg.Method, '');
            CopyJsonRpcId(D.Msg, Resp);
            FSession.SendTextReply(EncodeJsonRpcMessage(Resp));
          end;
        end;
      end;
    nwsEventClosed:
      begin
        { 传输终止：断开 sink 对 server 的引用链。turn 仍在飞时 FreeDeferred
          把释放交最后退出者（与 daemon reactor 摘除同模型）；在飞 0 当场
          释放。ctx 先清——迟到终态的回投在 daemon sink 里静默丢弃。 }
        FClosed := True;
        if FServer <> nil then
        begin
          FServer.SetRpcSinkCtx(nil);
          FServer.FreeDeferred;
          { 归还 sink 的连接占位：在飞归零者释放（turn 仍在飞则交其收尾）。
            漏还则 FFreeRequested 永悬、server 泄漏。 }
          FServer.ReleaseInFlight;
        end;
        FSession := nil;
        FServer := nil;
      end;
  end;
end;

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
  { LR-22a: bearer only. Long-lived tokens in URLs leak via logs/history/proxies;
    query-token clients must use the pairing/cookie flow (0.3) or Bearer. }
  Result := ExtractBearer(AReq.Headers);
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
  { LR-46: readyz checks the real local dependencies instead of a static 200. }
  LRouter.Get('/readyz',
    procedure(const AReq: IHttpRequest; const AW: IHttpResponseWriter)
    var
      OK: Boolean;
      Why: string;
    begin
      OK := True;
      Why := '';
      if Trim(AHome) = '' then
      begin
        OK := False;
        Why := 'home is empty';
      end
      else
      begin
        try
          if not IsDir(AHome) then
            MkdirAll(AHome);
          if not IsDir(PathJoin2(AHome, 'sessions')) then
            MkdirAll(PathJoin2(AHome, 'sessions'));
        except
          OK := False;
          Why := 'home/sessions is not writable';
        end;
      end;
      if OK then
        WriteJsonText(AW, THttpStatus(200), '{"status":"ready"}')
      else
        WriteJsonText(AW, THttpStatus(503),
          '{"status":"not-ready","reason":"' + Why + '"}');
    end);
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
      LSink: TWsAgentSink;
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
      if not HttpOriginAllowed(AReq.Headers.Get('origin')) then
      begin
        AW.WriteHeader(HTTP_STATUS_FORBIDDEN);
        Exit;
      end;
      LServer := TAgentServer.Create(AHome, nil, AGates, nil, AAuthToken, nil,
        nil, nil, LSessions);
      if WsRpcDispatchInstalled then
      begin
        { MC1.3：事件驱动 /ws——升级后连接交 core 帧会话（reactor 单
          I/O owner），控制请求在 reactor 上下文同步分发（state/cancel
          即时回复），turn/run 经 daemon 注入的分派回调异步执行、
          终态按原请求 ID 经 worker-push 回投。与 /rpc 同源：owner/hub
          随 registry，鉴权仍归本连接。移交后连接归新会话所有，
          LServer 由 sink 强引用保活，handler 不再 Free。 }
        if (AAuthToken = '') or ConstantTimeStrEq(LToken, AAuthToken) then
          LServer.MarkTransportAuthed;
        LSink := TWsAgentSink.Create(LServer, GWsRpcDispatch);
        try
          { MC1.3 第二次反哺：启用帧会话 reply 保留槽（16KiB）——通知洪泛
            只能用到 64KiB−16KiB，终态/控制回包可用满全部额度，不扩大总容量、
            不另建队列。 }
          LSink.SessionTo(UpgradeWebSocketHandoff(AReq, AW, LSink,
            TNetWsFrameSessionOptions.Default.WithReplyReserveBytes(
              NET_WS_REPLY_RESERVE_BYTES)));
        except
          { 升级失败：sink 析构已回滚在飞占位，此处补 server 释放
            （成功路径由 sink 的 Closed 分支 FreeDeferred 收口）。 }
          LServer.Free;
          raise;
        end;
        Exit;
      end;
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
