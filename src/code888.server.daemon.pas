{ M12 S11: TCP daemon——Accept 循环 + 每连接独立 AgentServer
  对齐 stdio 单连接串行语义；会话经 home 持久化共享。
  底座仅 nextpas.core.net / nextpas.core.io。 }
unit code888.server.daemon;

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.base,
  nextpas.core.net,
  nextpas.core.errors,
  code888.server.rpc,
  code888.server.agent,
  code888.server.transport;

{ 服务单连接：独立 AgentServer（GAgentNotifier 不串扰）+ JSON-RPC 循环；
  连接 EOF/坏帧 → 返回（由调用方关闭连接、继续 Accept）。 }
procedure ServeAgentConnection(const AConn: ITcpStream; const AHome: string);

{ 常驻循环：TcpListen → Accept → ServeAgentConnection → 关连接。
  AAddr 如 '127.0.0.1'；APort=0 由系统分配。阻塞直到监听失败。 }
procedure RunAgentDaemon(const AHome, AAddr: string; const APort: UInt16);

implementation

{ 进程单连接语义（对齐 GAgentNotifier）：TJsonRpcIo 函数指针无状态，
  daemon 串行服务一个连接，读写经全局连接句柄。 }
var
  GDaemonConn: ITcpStream;

function ConnRead(var ABuf; const ACount: SizeUInt): SizeUInt;
begin
  Result := GDaemonConn.Read(ABuf, ACount);
end;

function ConnWrite(const ABuf; const ACount: SizeUInt): SizeUInt;
begin
  Result := GDaemonConn.Write(ABuf, ACount);
end;

procedure AgentHandlerDaemon(const AMsg: TJsonRpcMessage;
  var AResponse: TJsonRpcMessage; var AHasResponse: Boolean; var AStop: Boolean;
  const AUserData: Pointer);
begin
  TAgentServer(AUserData).Handle(AMsg, AResponse, AHasResponse, AStop);
end;

procedure ServeAgentConnection(const AConn: ITcpStream; const AHome: string);
var
  Server: TAgentServer;
begin
  GDaemonConn := AConn;
  Server := TAgentServer.Create(AHome, @ConnWrite);
  try
    try
      RunJsonRpcLoop(MakeJsonRpcIo(@ConnRead, @ConnWrite), @AgentHandlerDaemon, Server);
    except
      on E: ENetworkError do
        { 对端断开（FIN/RST）= 连接正常结束，非协议错误 }
        ;
      on E: Exception do
        WriteLn(StdErr, 'serve crashed: ' + E.ClassName + ': ' + E.Message);
    end;
  finally
    try
      Server.Free;
    except
      on E: ENetworkError do
        { 对端已断：session_end 写不出去，忽略 }
        ;
    end;
    GDaemonConn := nil;
  end;
end;

procedure RunAgentDaemon(const AHome, AAddr: string; const APort: UInt16);
var
  L: ITcpListener;
  Conn: ITcpStream;
begin
  L := TcpListen(AAddr, APort);
  try
    while True do
    begin
      Conn := L.Accept;
      if Conn = nil then
        Break;
      try
        ServeAgentConnection(Conn, AHome);
      finally
        Conn.Close;
      end;
    end;
  finally
    L.Close;
  end;
end;

end.
