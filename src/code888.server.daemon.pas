{ M12 S11: TCP daemon——Accept 循环 + 每连接独立 AgentServer
  对齐 stdio 单连接串行语义；会话经 home 持久化共享。
  底座仅 nextpas.core.net / nextpas.core.io。
  M12 S14: 读写分离——处理器读 socket + 派发；响应/事件入连接出站队列，
  独立 writer 线程写 socket；turn/run 提交池任务异步执行（读循环不阻塞）。 }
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
  code888.server.conn,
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

uses
  nextpas.core.sync.intf;

{ 处理器线程专属（M12 S14）：读 socket 直连；写经 GCurSink 入队。
  异步 turn / writer 线程用 TAgentServer.FSink / 显式 sink 引用，不依赖本 threadvar。 }
threadvar
  GConn: ITcpStream;
  GCurSink: IConnSink;

{ 单进程单池（RunAgentDaemon 建一次）；供处理器提交异步 turn 任务 }
var
  GPool: IThreadPool;

function ConnRead(var ABuf; const ACount: SizeUInt): SizeUInt;
begin
  Result := GConn.Read(ABuf, ACount);
end;

function ConnWrite(const ABuf; const ACount: SizeUInt): SizeUInt;
var
  S: string;
begin
  if GCurSink <> nil then
  begin
    SetString(S, PAnsiChar(@ABuf), ACount);
    GCurSink.Enqueue(S);
    Result := ACount;
  end
  else
    { M12 S14: 无出站队列（GPool 未建 / 测试直连）→ 同步直写 socket }
    Result := GConn.Write(ABuf, ACount);
end;

{ writer 线程上下文 + 异步 turn 任务参数 }
type
  PWriterCtx = ^TWriterCtx;
  TWriterCtx = record
    Sink: IConnSink;
    Conn: ITcpStream;
    Done: IEvent;
  end;

  PTurnArgs = ^TTurnArgs;
  TTurnArgs = record
    Server: TAgentServer;
    Msg: TJsonRpcMessage;
  end;

{ 每连接 writer 线程：从连接出站队列取帧写 socket；队列关闭并排空 → 退出。
  AData 持 sink/conn/done 引用；退出时 SetEvent。 }
procedure WriterThread(AData: Pointer);
var
  C: PWriterCtx;
  F: string;
begin
  C := PWriterCtx(AData);
  try
    while C^.Sink.RecvFrame(F) do
      if Length(F) > 0 then
        C^.Conn.Write(F[1], SizeUInt(Length(F)));
  finally
    C^.Done.SetEvent;
    Dispose(C);
  end;
end;

procedure TurnTaskProc(AData: Pointer);
var
  Args: PTurnArgs;
begin
  Args := PTurnArgs(AData);
  try
    Args^.Server.RunTurnAsync(Args^.Msg);
  finally
    Dispose(Args);
  end;
end;

procedure AgentHandlerDaemon(const AMsg: TJsonRpcMessage;
  var AResponse: TJsonRpcMessage; var AHasResponse: Boolean; var AStop: Boolean;
  var ADeferred: Boolean; const AUserData: Pointer);
var
  Server: TAgentServer;
  Args: PTurnArgs;
begin
  ADeferred := False;
  Server := TAgentServer(AUserData);
  { M12 S14: turn/run 异步——提交池任务执行（读循环不阻塞，可收 cancel/state）。
    响应由 RunTurnAsync 入连接出站队列；事件经 FSink 入队。
    ADeferred=True：loop 不兜底 -32601（响应稍后异步回）。
    无池（测试直连）→ 回退同步 Handle（旧语义）。 }
  if (AMsg.Method = 'code888/turn/run') and (GPool <> nil) then
  begin
    New(Args);
    Args^.Server := Server;
    Args^.Msg := AMsg;
    GPool.SubmitDirect(Args, @TurnTaskProc);
    AHasResponse := False;
    ADeferred := True;
    Exit;
  end;
  Server.Handle(AMsg, AResponse, AHasResponse, AStop);
end;

procedure ServeAgentConnection(const AConn: ITcpStream; const AHome: string;
  const AGates: TSessionGateTable);
var
  Server: TAgentServer;
  Sink: IConnSink;
  W: PWriterCtx;
  Done: IEvent;
begin
  GConn := AConn;
  GCurSink := nil;
  { M12 S14: daemon（GPool 已建）→ 读写分离（出站队列 + writer 线程 + 异步 turn）；
    否则（测试直连 / 无池）→ 同步直写（旧语义）。 }
  if GPool <> nil then
  begin
    Sink := TConnSink.Create(256);
    GCurSink := Sink;
    Done := Event;
    New(W);
    W^.Sink := Sink;
    W^.Conn := AConn;
    W^.Done := Done;
    GPool.SubmitDirect(W, @WriterThread);
  end;
  Server := TAgentServer.Create(AHome, @ConnWrite, AGates, Sink);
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
    if Sink <> nil then
    begin
      Sink.Close;     { writer 排空剩余帧后退出 }
      Done.Wait;      { 等 writer 写完剩余帧，避免 Conn 被提前释放 }
    end;
    GConn := nil;
    GCurSink := nil;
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
  GPool := Pool;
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
