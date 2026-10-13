unit code888.server.relay.dial;

{**
 * server/relay.dial — 出站 ConnectWebSocket 第一跳（R3 relay-dial）。
 *
 * P0-2 出站移交注记：出站 WSS 持有主体归 codelink888；本单元为参照实现
 * （codelink 按它重写），daemon 不再启动，逻辑零改。
 * E-T3 抬走清单（docs-only）：dial 可抬走 / link 随行 / tcprpc 留仓三分
 * （本单元为可抬走件，link 随行，tcprpc 留仓；P0-2 冻结不变，daemon 只接回环）。
 *
 * 薄装配：只经 `nextpas.core.http` facade 的 `ConnectWebSocket` 出站，
 * 不直链 `http.impl.*`；回环 serve 走 `THttpServer` 全栈 + ListenAndServe
 * （与 core `test_http_websocket_client` 门测同形——对象经接口持有，
 * class 只做构造跳板，禁止裸 class 指针跨线程）；退避心跳复用
 * `code888.server.relay` 纯面（调用方按 L2 窗执行重拨）。
 *
 * 首版形态：同一二进制内 serve + dial 回环即闭环证据；公网 wss 换 url +
 * 鉴权头，同一函数。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.http,
  nextpas.core.http.base,
  nextpas.core.http.intf,
  nextpas.core.http.server,
  nextpas.core.http.router,
  nextpas.core.http.websocket,
  nextpas.core.platform.thread;

{ 回环 serve 器：THttpServer 全栈（与 core 门测同形——经接口持有）。 }
type
  TRelayDialServerHolder = class
  public
    Router: THttpRouter;
    Server: THttpServer;
    IServ: IHttpServer;
    IRte: IHttpRouter;
    constructor Create;
    procedure ServeWs(const AReq: IHttpRequest; const AW: IHttpResponseWriter);
  end;

{ 回环拨号一轮：serve 线程 ListenAndServe + 主线程 dial 发一帧收一帧
  （门测直驱；AHintPort 仅透传，0 即系统分配）。 }
function RelayDialLoopbackOk(const AHost: string; AHintPort: UInt16): Boolean;

implementation

uses
  nextpas.core.text.conv,
  nextpas.core.bytes.ops.text,
  nextpas.core.net,
  nextpas.core.time;

type
  PRelayDialServeArgs = ^TRelayDialServeArgs;
  TRelayDialServeArgs = record
    IServ: IHttpServer;
    Host: string;
    HintPort: UInt16;
  end;

constructor TRelayDialServerHolder.Create;
begin
  inherited Create;
  Router := THttpRouter.Create;
  IRte := Router as IHttpRouter;
  IRte.Get('/ws', @ServeWs);
  Server := THttpServer.Create(IRte as IHttpHandler, THttpServerOptions.Default);
  IServ := Server as IHttpServer;
end;

procedure TRelayDialServerHolder.ServeWs(const AReq: IHttpRequest;
  const AW: IHttpResponseWriter);
var
  LSock: IWebSocket;
  LFrame: TWebSocketFrame;
begin
  LSock := UpgradeWebSocket(AReq, AW);
  LFrame := LSock.ReadMessage;
  LSock.WriteText('{"ok":true}');
  LSock.Close(1000, '');
end;

function RelayDialListenProc(AData: Pointer): Pointer; cdecl;
var
  LArgs: PRelayDialServeArgs;
begin
  Result := nil;
  LArgs := PRelayDialServeArgs(AData);
  try
    try
      LArgs^.IServ.ListenAndServe(LArgs^.Host, LArgs^.HintPort);
    except
      on E: TObject do
        ;
    end;
  finally
    Dispose(LArgs);
  end;
end;

function RelayDialLoopbackOk(const AHost: string; AHintPort: UInt16): Boolean;
var
  LHolder: TRelayDialServerHolder;
  LPort: UInt16;
  LArgs: PRelayDialServeArgs;
  LThread: TPlatformThreadHandle;
  LDummy: Pointer;
  LWait: Integer;
  LSock: IWebSocket;
  LFrame: TWebSocketFrame;
  LText: string;
begin
  Result := False;
  LHolder := nil;
  try
    LHolder := TRelayDialServerHolder.Create;
  except
    Exit;
  end;
  if LHolder = nil then
    Exit;
  try
    New(LArgs);
    LArgs^.IServ := LHolder.IServ;
    LArgs^.Host := AHost;
    LArgs^.HintPort := AHintPort;
    if platform_thread_create(LThread, @RelayDialListenProc, LArgs) <> 0 then
    begin
      Dispose(LArgs);
      Exit;
    end;
    LWait := 0;
    while (not LHolder.IServ.IsRunning) and (LWait < 200) do
    begin
      TSleep.ForDuration(TDuration.FromMilliseconds(5));
      Inc(LWait);
    end;
    if not LHolder.IServ.IsRunning then
    begin
      LHolder.IServ.Shutdown;
      platform_thread_join(LThread, LDummy);
      Exit;
    end;
    try
      LPort := LHolder.IServ.LocalAddr.Port;
    except
      { Getter 抛异常也必须 Shutdown+join，否则 serve 线程泄漏。 }
      LHolder.IServ.Shutdown;
      platform_thread_join(LThread, LDummy);
      Exit;
    end;
    if LPort = 0 then
    begin
      LHolder.IServ.Shutdown;
      platform_thread_join(LThread, LDummy);
      Exit;
    end;
    try
      LSock := ConnectWebSocket('ws://' + AHost + ':' + IntToStr(LPort) + '/ws');
    except
      LHolder.IServ.Shutdown;
      platform_thread_join(LThread, LDummy);
      Exit;
    end;
    try
      try
        LSock.WriteText('{"jsonrpc":"2.0","id":"9","method":"code888/control/ping","params":{}}');
        LFrame := LSock.ReadMessage;
        LText := BytesToString(LFrame.Payload);
        Result := Pos('"ok":true', LText) > 0;
      finally
        LSock.Close(1000, '');
      end;
    except
      Result := False;
    end;
    LHolder.IServ.Shutdown;
    platform_thread_join(LThread, LDummy);
  finally
    LHolder.Free;
  end;
end;

end.
