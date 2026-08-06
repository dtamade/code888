{ M12 S11: TCP daemon——Accept 循环 + 每连接独立 AgentServer
  对齐 stdio 单连接串行语义；会话经 home 持久化共享。
  底座仅 nextpas.core.net / nextpas.core.io。 }
unit code888.server.daemon;

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.base,
  nextpas.core.net,
  nextpas.core.thread,
  nextpas.core.errors,
  nextpas.core.sync,
  code888.server.rpc,
  code888.server.agent,
  code888.server.gate,
  code888.server.transport,
  nextpas.core.thread.intf;

{ 服务单连接：独立 AgentServer（GAgentNotifier 不串扰）+ JSON-RPC 循环；
  连接 EOF/坏帧 → 返回（由调用方关闭连接、继续 Accept）。
  AGates = 跨连接 session 门闩（同 session 串行，M12 S13）。 }
procedure ServeAgentConnection(const AConn: ITcpStream; const AHome: string;
  const AGates: TSessionGateTable);

{ 常驻循环：TcpListen → Accept → ServeAgentConnection → 关连接。
  AAddr 如 '127.0.0.1'；APort=0 由系统分配。阻塞直到监听失败。 }
procedure RunAgentDaemon(const AHome, AAddr: string; const APort: UInt16);

implementation

{ 每线程单连接语义（M12 S12）：TJsonRpcIo 函数指针无状态，
  每 worker 线程一个连接句柄（threadvar 天然隔离并发连接，
  池 worker 复用须任务入口重置）。 }
threadvar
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

procedure ServeAgentConnection(const AConn: ITcpStream; const AHome: string;
  const AGates: TSessionGateTable);
var
  Server: TAgentServer;
begin
  GDaemonConn := AConn;
  Server := TAgentServer.Create(AHome, @ConnWrite, AGates);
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

type
  TConnArgs = record
    Conn: ITcpStream;
    Home: string;
    Gates: TSessionGateTable;
  end;
  PTConnArgs = ^TConnArgs;

procedure ServeConnDirect(AData: Pointer);
begin
  ServeAgentConnection(PTConnArgs(AData)^.Conn, PTConnArgs(AData)^.Home,
    PTConnArgs(AData)^.Gates);
  Dispose(PTConnArgs(AData));
end;

procedure RunAgentDaemon(const AHome, AAddr: string; const APort: UInt16);
var
  L: ITcpListener;
  Conn: ITcpStream;
  Pool: IThreadPool;
  Args: PTConnArgs;
  Gates: TSessionGateTable;
begin
  L := TcpListen(AAddr, APort);
  Pool := ThreadPool(0);
  Gates := TSessionGateTable.Create;
  try
    while True do
    begin
      Conn := L.Accept;
      if Conn = nil then
        Break;
      { M12 S12: 每连接一个池任务——多客户端并发服务；
        连接关闭由 ServeAgentConnection 内部 EOF 结束，任务自然返回。
        Args 堆分配（SubmitDirect 要求 AData 存活到任务完成，栈地址会被循环覆盖）。
        M12 S13: 所有连接共享同一 Gates（同 session 跨连接串行）。 }
      New(Args);
      Args^.Conn := Conn;
      Args^.Home := AHome;
      Args^.Gates := Gates;
      Pool.SubmitDirect(Args, @ServeConnDirect);
    end;
  finally
    Gates.Free;
    L.Close;
  end;
end;

end.
