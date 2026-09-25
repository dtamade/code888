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
  nextpas.core.net.sync,
  nextpas.core.thread,
  nextpas.core.time.cpu,
  nextpas.core.errors,
  nextpas.core.sync,
  code888.version,
  code888.runtime.sched,
  code888.config,
  code888.server.rpc,
  code888.server.agent,
  code888.server.gate,
  code888.server.conn,
  code888.server.transport,
  code888.server.diag,
  nextpas.core.thread.intf;

{ 服务单连接：独立 AgentServer（GAgentNotifier 不串扰）+ JSON-RPC 循环；
  连接 EOF/坏帧 → 返回（由调用方关闭连接、继续 Accept）。
  AGates = 跨连接 session 门闩（同 session 串行，M12 S13）。
  AAuthToken 非空 → 连接须先 code888/auth 放行（M12 后置刀）。
  ACfg = server 装配 config（nil=无；不 owns，cli 生命周期内有效）。
  AToolsEnabled = cli --tools（M12 S5 开工具面，刀 13）。 }
procedure ServeAgentConnection(const AConn: ITcpStream; const AHome: string;
  const AGates: TSessionGateTable; const AAuthToken: string = '';
  const ACfg: TConfig = nil; const AToolsEnabled: Boolean = False);

{ writer 线程上下文（ServeAgentConnection 内装配；公开以便门测直驱 writer） }
type
  PWriterCtx = ^TWriterCtx;
  TWriterCtx = record
    Sink: IConnSink;
    Conn: ITcpStream;
    Done: IEvent;
  end;

{ B11：出站 writer 循环本体（WriterThread 入口；公开供门测直驱——
  DrainCompletionObserved 同例）。Write 失败 = socket 已死（半开对端/收尾
  中止）→ 停写退出（旧代码逃逸线程异常）；Done 照常置位。 }
procedure RunConnWriter(const ACtx: TWriterCtx);

{ B11：连接 writer 收尾（有界排空 + 强制关闭；三仓同形：codex 断半 abort /
  opencode 关闭限时 / grok 宽限排空后强制关）。顺序 = 停新帧 → 有界等排空
  （健康连接毫秒级排空，响应帧完整送达；中止前置会丢弃排空中的帧，已实证）→
  超时才中止 socket（卡在 Write 的 writer 立即失败退出）→ 再等一轮。
  socket 已死的异常一律吞（收尾路无错可报；两轮皆超时则放弃等待）。 }
procedure CloseConnWriter(const ASink: IConnSink; const AConn: ITcpStream;
  const ADone: IEvent);

{ 常驻循环：TcpListen → Accept → ServeAgentConnection → 关连接。
  AAddr 如 '127.0.0.1'；APort=0 由系统分配。阻塞直到监听失败或
  code888/control/shutdown（优雅关停：停止 Accept，存量连接自然结束）。 }
procedure RunAgentDaemon(const AHome, AAddr: string; const APort: UInt16;
  const AAuthToken: string = ''; const ACfg: TConfig = nil;
  const AToolsEnabled: Boolean = False);

{ UDS 控制面入口（Unix：AF_UNIX + 0600 socket 文件；Windows 抛 unsupported）。
  复用同一 Accept 循环与鉴权语义；AUdsPath 所在目录权限由 cli 保证 0700
  （借鉴 codex/grok-build 文件权限即访问控制）。 }
procedure RunAgentDaemonUds(const AHome, AUdsPath: string;
  const AAuthToken: string = ''; const ACfg: TConfig = nil;
  const AToolsEnabled: Boolean = False);

{ C1：连接层 Accept 主循环（TCP/UDS 共用；公开供门测直驱完整循环）。
  非阻塞 TryAccept + 50ms 事件节拍；每连接一个池任务（上限经
  GConnMaxWorkers 固定，默认 0 自适应）；优雅关停等存量结束。 }
procedure ServeAcceptLoop(const AListener: ITcpListener; const AHome: string;
  const AAuthToken: string; const ACfg: TConfig;
  const AToolsEnabled: Boolean);

{ C1：连接层 worker 上限注入（0=自适应 core 按需启动；测试/运维可配固定值；
  负值归零；调用期解引，运行中 daemon 下次建池生效） }
procedure SetConnMaxWorkers(AMax: Integer);
function ConnMaxWorkers: Integer;

{ C3：MaxConns 在途上限注入（0=不限；负值归零；调用期解引，下次建循环生效） }
procedure SetConnMaxConns(AMax: Integer);
function ConnMaxConns: Integer;
{ C3：accept 判决计数快照（Accepted=已提交；ShedSched=D37 shed；ShedConns=MaxConns shed） }
procedure AcceptStats(out AAccepted, AShedSched, AShedConns: Int64);
function AcceptShedSched: Int64;
function AcceptShedConns: Int64;

implementation

uses
  nextpas.core.sync.intf,
  nextpas.core.platform.io,
  nextpas.core.platform.io.base,
  nextpas.core.net.server.base;

{ C2：accept 就绪态（poller 全局句柄；shutdown 路径 best-effort 唤醒）。
  poller 由 Accept 循环线程创建/关闭；GAcceptPollerValid 为 false 时
  唤醒为无操作（循环未建或已拆，StopEv 照常收敛关停）。 }
var
  GAcceptPoller: TPlatformPoller;
  GAcceptPollerValid: Boolean = False;

{ C2：唤醒阻塞于 poller_wait 的 Accept 循环（shutdown 即时性；eventfd
  水平语义——wake 早于 wait 不丢失，wait 立即返回；返回值忽略）。 }
procedure WakeAcceptPoller;
begin
  if GAcceptPollerValid then
    platform_poller_wake(GAcceptPoller);
end;

{ 处理器线程专属（M12 S14）：读 socket 直连；写经 GCurSink 入队。
  异步 turn / writer 线程用 TAgentServer.FSink / 显式 sink 引用，不依赖本 threadvar。 }
threadvar
  GConn: ITcpStream;
  GCurSink: IConnSink;

{ 单进程单池（RunAgentDaemon 建一次）；供处理器提交异步 turn 任务 }
var
  GPool: IThreadPool;

{ C1 连接层固定 worker 池：上限恒定，不随连接数涨。
  连接任务（ServeConnDirect + writer + 异步 turn）全进此池；
  默认 0 = 自适应（core platform_cpu_count，按需启动）；显式值覆盖。
  调用期解引（ServeAcceptLoop 建池时读），运行中 daemon 下次建池生效。 }
var
  GConnMaxWorkers: Integer = 0;

{ C1：连接层 worker 上限注入（0=自适应；测试/运维可配固定值；负值归零） }
procedure SetConnMaxWorkers(AMax: Integer);
begin
  if AMax < 0 then
    AMax := 0;
  GConnMaxWorkers := AMax;
end;

function ConnMaxWorkers: Integer;
begin
  Result := GConnMaxWorkers;
end;

{ C2：accept 就绪态（poller 全局句柄；shutdown 路径 best-effort 唤醒）。
  poller 由 Accept 循环线程创建/关闭；GAcceptPollerValid 为 false 时
  唤醒为无操作（循环未建或已拆，StopEv 照常收敛关停）。 }
{ C3：在途上限与判决计数（GConnMaxConns=0 不限；计数本地，observer 后继；
  accept 单线程写 + 门测读，GStatsMu 守护）。 }
var
  GConnMaxConns: Integer = 0;
  GAccepted, GShedSched, GShedConns: Int64;
  GStatsMu: INativeMutex;

function StatsMu: INativeMutex;
begin
  if GStatsMu = nil then
    GStatsMu := Mutex;
  Result := GStatsMu;
end;

{ C3：MaxConns 注入（0=不限；负值归零；调用期解引，下次建循环生效） }
procedure SetConnMaxConns(AMax: Integer);
begin
  if AMax < 0 then
    AMax := 0;
  GConnMaxConns := AMax;
end;

function ConnMaxConns: Integer;
begin
  Result := GConnMaxConns;
end;

procedure AcceptStats(out AAccepted, AShedSched, AShedConns: Int64);
begin
  StatsMu.Acquire;
  try
    AAccepted := GAccepted;
    AShedSched := GShedSched;
    AShedConns := GShedConns;
  finally
    StatsMu.Release;
  end;
end;

function AcceptShedSched: Int64;
var
  A, S, C: Int64;
begin
  AcceptStats(A, S, C);
  Result := S;
end;

function AcceptShedConns: Int64;
var
  A, S, C: Int64;
begin
  AcceptStats(A, S, C);
  Result := C;
end;

{ M12 后置刀: 全局关停事件（control/shutdown 置位；Accept 轮询线程据此
  退出——阻塞 accept 无法被 close 唤醒，用非阻塞 TryAccept + 50ms 事件
  等待节拍，shutdown 立即唤醒）。单 daemon 进程内单实例。 }
var
  GStopEvent: IEvent;
  { 非阻塞 accept 轮询间隔（ns）}
const
  POLL_INTERVAL_NS = 50 * 1000000;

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

{ writer 线程上下文已上收接口（门测直驱）；此处仅剩异步 turn 任务参数 }
type
  PTurnArgs = ^TTurnArgs;
  TTurnArgs = record
    Server: TAgentServer;
    Msg: TJsonRpcMessage;
  end;

{ B11：writer 排空宽限（ms；单源 CODE888_SERVER_WRITER_DRAIN_MS） }
const
  kWriterDrainMs = CODE888_SERVER_WRITER_DRAIN_MS;

{ 每连接 writer 线程：队列关闭并排空 → 退出。AData 堆分配，退出时释放；
  Done 置位在 RunConnWriter 内（直驱门测同语义）。 }
procedure WriterThread(AData: Pointer);
var
  C: PWriterCtx;
begin
  C := PWriterCtx(AData);
  try
    RunConnWriter(C^);
  finally
    Dispose(C);
  end;
end;

procedure RunConnWriter(const ACtx: TWriterCtx);
var
  F: string;
begin
  try
    while ACtx.Sink.RecvFrame(F) do
      if Length(F) > 0 then
        try
          ACtx.Conn.Write(F[1], SizeUInt(Length(F)));
        except
          on E: TObject do
          begin
            { B11：socket 已死即停写（收尾中止/半开对端常见；旧代码逃逸异常）。
              写线程无错可报上游——一律 Break，Done 照常置位。 }
            Break;
          end;
        end;
  finally
    ACtx.Done.SetEvent;
  end;
end;

procedure CloseConnWriter(const ASink: IConnSink; const AConn: ITcpStream;
  const ADone: IEvent);
var
  LBoundNs: Int64;
begin
  LBoundNs := Int64(kWriterDrainMs) * 1000000;
  ASink.Close;   { 停新帧；writer 排空剩余后退出 }
  if ADone.WaitTimeout(LBoundNs) then
    Exit;   { 优雅排空完成：健康路径与旧语义一致，不碰 socket }
  try
    AConn.Shutdown;   { 宽限内未排空（writer 卡死）：强制中止 }
  except
    on E: TObject do
      ;   { 已死 socket 的中止失败非错（第二轮兜底在后） }
  end;
  try
    AConn.Close;   { 释放句柄（与任务结束时 refcount 释放幂等） }
  except
    on E: TObject do
      ;
  end;
  ADone.WaitTimeout(LBoundNs);   { 二轮：socket 已中止，writer 必退；超时则放弃 }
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
  { M12 后置刀: control/shutdown → 置关停事件（Accept 轮询退出；响应帧已由
    Handle 生成，AStop 让本连接读循环退出）。
    C2：同步唤醒 poller（Accept 循环阻塞于 poller_wait 即时返回；
    GStopEvent 为 nil（无 daemon 直调）时只唤醒 poller，不崩）。 }
  if (AMsg.Method = 'code888/control/shutdown') and (not ADeferred) then
  begin
    if GStopEvent <> nil then
      GStopEvent.SetEvent;
    WakeAcceptPoller;
  end;
end;

procedure ServeAgentConnection(const AConn: ITcpStream; const AHome: string;
  const AGates: TSessionGateTable; const AAuthToken: string; const ACfg: TConfig;
  const AToolsEnabled: Boolean);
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
  Server := TAgentServer.Create(AHome, @ConnWrite, AGates, Sink, AAuthToken, ACfg);
  if AToolsEnabled then
    Server.SetToolsEnabled(True);   { M12 S5: cli --tools 开工具面（刀 13） }
  try
    try
      RunJsonRpcLoop(MakeJsonRpcIo(@ConnRead, @ConnWrite), @AgentHandlerDaemon, Server);
    except
      on E: ENetworkError do
        { 对端断开（FIN/RST）= 连接正常结束，非协议错误 }
        ;
      on E: Exception do
      begin
        { K6.6 崩溃转储（版本化落盘 <home>/crashes，不进会话目录；
          落盘失败静默——stderr 行保留，行为不变） }
        CrashDumpWrite(AHome, 'serve-' + IntToStr(GetTickCount64),
          CrashDumpText(E.ClassName, E.Message,
            IntToStr(GetTickCount64)));
        WriteLn(StdErr, 'serve crashed: ' + E.ClassName + ': ' + E.Message);
      end;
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
      CloseConnWriter(Sink, AConn, Done);   { B11：有界排空 + 强制关闭 }
    GConn := nil;
    GCurSink := nil;
  end;
end;

type
  TConnArgs = record
    Conn: ITcpStream;
    Home: string;
    Gates: TSessionGateTable;
    Token: string;
    Cfg: TConfig;
    ToolsEnabled: Boolean;
  end;
  PTConnArgs = ^TConnArgs;

procedure ServeConnDirect(AData: Pointer);
begin
  ServeAgentConnection(PTConnArgs(AData)^.Conn, PTConnArgs(AData)^.Home,
    PTConnArgs(AData)^.Gates, PTConnArgs(AData)^.Token, PTConnArgs(AData)^.Cfg,
    PTConnArgs(AData)^.ToolsEnabled);
  Dispose(PTConnArgs(AData));
end;

{ 每连接任务提交（M12 S12/C1：Accept 循环与 poller 回调共用单源）。
  Args 堆分配（SubmitDirect 要求 AData 存活到任务完成，栈地址会被循环覆盖）。
  所有连接共享同一 Gates（M12 S13 同 session 串行）。 }
procedure SubmitAcceptedConn(const Pool: IThreadPool;
  const Gates: TSessionGateTable; const AConn: ITcpStream; const AHome: string;
  const AAuthToken: string; const ACfg: TConfig; const AToolsEnabled: Boolean);
var
  Args: PTConnArgs;
begin
  New(Args);
  Args^.Conn := AConn;
  Args^.Home := AHome;
  Args^.Gates := Gates;
  Args^.Token := AAuthToken;
  Args^.Cfg := ACfg;
  Args^.ToolsEnabled := AToolsEnabled;
  Pool.SubmitDirect(Args, @ServeConnDirect);
end;

{ C3：在途 slot（MaxConns 生命周期持有；接口持有防悬垂；server 释放后
  在飞连接仍可安全 Leave）。Slot 与 Args 同进同出（ServeConnSlotDirect
  收尾先服务后归还再释放）。 }
type
  PConnSlotArgs = ^TConnSlotArgs;
  TConnSlotArgs = record
    Args: PTConnArgs;
    Gate: ITcpServerConnGate;
  end;

procedure ServeConnSlotDirect(AData: Pointer);
var
  Slot: PConnSlotArgs;
begin
  Slot := PConnSlotArgs(AData);
  try
    ServeAgentConnection(Slot^.Args^.Conn, Slot^.Args^.Home,
      Slot^.Args^.Gates, Slot^.Args^.Token, Slot^.Args^.Cfg,
      Slot^.Args^.ToolsEnabled);
  finally
    Dispose(Slot^.Args);
    try
      Slot^.Gate.Leave;
    finally
      Dispose(Slot);
    end;
  end;
end;

{ C3：accept 判决提交单源（poller 批量循环与旧轮询单路共用）。
  顺序（单 accept 线程串行）：ConnGate.TryEnter（MaxConns>0 才建 gate 进；
  0=不限直通）→ SchedGate.TryEnter(scMeta, 1)（瞬时准入；提交后即 Leave，
  只占提交瞬间；queue/reject 统一按 shed 处理）→ 提交。
  任一步失败 → 关闭连接 + 归还已占位 + 计数；accept 线程永不阻塞
  （只用 TryEnter，不用 Enter）。Result=True=已提交；False=已 shed 关闭。 }
function TrySubmitAcceptedConn(const Pool: IThreadPool;
  const Gates: TSessionGateTable; const AConn: ITcpStream; const AHome: string;
  const AAuthToken: string; const ACfg: TConfig; const AToolsEnabled: Boolean;
  const ConnGate: ITcpServerConnGate; const SchedGate: TSchedGate): Boolean;
var
  Args: PTConnArgs;
  Slot: PConnSlotArgs;
  Reason: string;
  D: TSchedDecision;
begin
  Result := False;
  if (ConnGate <> nil) and (not ConnGate.TryEnter) then
  begin
    StatsMu.Acquire;
    try
      Inc(GShedConns);
    finally
      StatsMu.Release;
    end;
    try
      AConn.Close;
    except
      on E: TObject do
        ;
    end;
    Exit(False);
  end;
  Reason := '';
  D := SchedGate.TryEnter(scMeta, 1, Reason);
  if D <> sdRun then
  begin
    if ConnGate <> nil then
      ConnGate.Leave;
    StatsMu.Acquire;
    try
      Inc(GShedSched);
    finally
      StatsMu.Release;
    end;
    try
      AConn.Close;
    except
      on E: TObject do
        ;
    end;
    Exit(False);
  end;
  try
    SchedGate.Leave(scMeta, 1);
  except
    on E: TObject do
      ;
  end;
  StatsMu.Acquire;
  try
    Inc(GAccepted);
  finally
    StatsMu.Release;
  end;
  if ConnGate <> nil then
  begin
    { 在途持有：slot 与 args 同生命周期，经 ServeConnSlotDirect 收尾归还 }
    New(Args);
    Args^.Conn := AConn;
    Args^.Home := AHome;
    Args^.Gates := Gates;
    Args^.Token := AAuthToken;
    Args^.Cfg := ACfg;
    Args^.ToolsEnabled := AToolsEnabled;
    New(Slot);
    Slot^.Args := Args;
    Slot^.Gate := ConnGate;
    Pool.SubmitDirect(Slot, @ServeConnSlotDirect);
  end
  else
    SubmitAcceptedConn(Pool, Gates, AConn, AHome, AAuthToken, ACfg,
      AToolsEnabled);
  Result := True;
end;

{ C2：poller 唤醒标记（listener 条目 UserData=nil；wake 条目=本标记，
  与 core readiness WAKE_USERDATA 同形）。 }
const
  ACCEPT_WAKE_MARKER = Pointer(PtrUInt(1));
  { C2：单轮 accept 上限（连接风暴保护；core readiness 取 512，
    本机每连接成本高——任务 + writer + server，取 64；
    level-triggered 未清空 backlog 立即再触发，吞吐不减）。 }
  ACCEPT_BATCH_MAX = 64;

{ C2：poller 就绪 Accept 循环本体。True=已跑完整循环；
  False=poller 不可用（无原生句柄/建 poller 失败）→ 调用方回退旧轮询。
  无连接时阻塞于 poller_wait（零空转）；shutdown 经 WakeAcceptPoller
  即时唤醒（eventfd 水平语义不丢唤醒）；就绪后批量 TryAccept。 }
function RunAcceptPollerLoop(const Lr: ITcpListenerRuntime;
  const ASockRt: ITcpSocketRuntime; const AHome: string;
  const AAuthToken: string; const ACfg: TConfig; const AToolsEnabled: Boolean;
  const Pool: IThreadPool; const Gates: TSessionGateTable;
  const StopEv: IEvent; const ConnGate: ITcpServerConnGate;
  const SchedGate: TSchedGate): Boolean;
var
  Poller: TPlatformPoller;
  Entries: array[0..7] of TPlatformPollEntry;
  Count, LErr, I, Batch: Int32;
  Conn: ITcpStream;
begin
  Result := False;
  if platform_poller_create(Poller) <> 0 then
    Exit(False);
  try
    if platform_poller_enable_wake(Poller, ACCEPT_WAKE_MARKER) <> 0 then
      Exit(False);
    if platform_poller_add(Poller, ASockRt.NativeSocketHandle,
      [peReadable], nil) <> 0 then
      Exit(False);
    GAcceptPoller := Poller;
    GAcceptPollerValid := True;
    try
      while not StopEv.IsSet do
      begin
        LErr := platform_poller_wait(Poller, @Entries[0],
          Length(Entries), -1, Count);
        if LErr = 4 then
          Continue;   { ESysEINTR：信号中断常态，重试本轮（与 core 同款） }
        if LErr <> 0 then
        begin
          if StopEv.IsSet then
            Break;
          raise ENetworkError.Create('accept poller wait failed (' +
            IntToStr(LErr) + ')');
        end;
        for I := 0 to Count - 1 do
        begin
          if Entries[I].UserData = ACCEPT_WAKE_MARKER then
          begin
            platform_poller_drain_wake(Poller);
            Continue;
          end;
          { listener 就绪：批量取连接（单轮有界，防风暴独占；C3 双门判决） }
          Batch := 0;
          while Batch < ACCEPT_BATCH_MAX do
          begin
            Conn := nil;
            if Lr.TryAccept(Conn) <> tarAccepted then
              Break;
            TrySubmitAcceptedConn(Pool, Gates, Conn, AHome, AAuthToken,
              ACfg, AToolsEnabled, ConnGate, SchedGate);
            Inc(Batch);
          end;
        end;
      end;
    finally
      GAcceptPollerValid := False;
    end;
    Result := True;
  finally
    platform_poller_close(Poller);
  end;
end;

{ 旧轮询 Accept 循环（回退路径：无原生句柄/poller 不可用时原语义）。
  非阻塞 TryAccept + 50ms 事件节拍；shutdown 置位经 StopEv 即时唤醒。
  C3 双门判决与 poller 路同单源。 }
procedure RunAcceptPollLoop(const Lr: ITcpListenerRuntime; const AHome: string;
  const AAuthToken: string; const ACfg: TConfig; const AToolsEnabled: Boolean;
  const Pool: IThreadPool; const Gates: TSessionGateTable;
  const StopEv: IEvent; const ConnGate: ITcpServerConnGate;
  const SchedGate: TSchedGate);
var
  Conn: ITcpStream;
begin
  while not StopEv.IsSet do
  begin
    Conn := nil;
    if (Lr <> nil) and (Lr.TryAccept(Conn) = tarAccepted) then
      TrySubmitAcceptedConn(Pool, Gates, Conn, AHome, AAuthToken, ACfg,
        AToolsEnabled, ConnGate, SchedGate)
    else
    begin
      { 无连接：等到 50ms 节拍或 shutdown 置位（立即返回）}
      if StopEv.WaitTimeout(POLL_INTERVAL_NS) then
        Break;
    end;
  end;
end;

{ Accept 主循环（TCP/UDS 共用）：每连接一个池任务。
  C2：poller 就绪驱动（无连接时阻塞零空转；shutdown 即时唤醒；
  就绪后批量取连接，上限 64/轮；poller 不可用时回退旧 50ms 轮询）。
  C3：accept 双门（ConnGate 在途 + SchedGate scMeta 瞬时，TrySubmit 单源；
  默认全直通，行为不变）。
  停止时 GPool.Shutdown 等存量连接（含 writer）结束，进程可干净退出。
  C1：池上限经 GConnMaxWorkers 固定（默认 0 自适应）；线程按需启动，
  空闲容量不预创建 futex 睡眠线程（core 池语义）。 }
procedure ServeAcceptLoop(const AListener: ITcpListener; const AHome: string;
  const AAuthToken: string; const ACfg: TConfig;
  const AToolsEnabled: Boolean);
var
  Pool: IThreadPool;
  Gates: TSessionGateTable;
  StopEv: IEvent;
  Lr: ITcpListenerRuntime;
  SockRt: ITcpSocketRuntime;
  ConnGate: ITcpServerConnGate;
begin
  Pool := ThreadPool(GConnMaxWorkers);
  GPool := Pool;
  Gates := TSessionGateTable.Create;
  StopEv := Event;
  GStopEvent := StopEv;
  { C3：在途门（MaxConns>0 才建；调用期解引，下次建循环生效；
    接口持有，循环结束释放，在飞连接照常 Leave） }
  ConnGate := nil;
  if GConnMaxConns > 0 then
    ConnGate := TTcpServerConnGate.Create(UInt32(GConnMaxConns));
  { 切换非阻塞 accept（轮询/就绪两路皆需；退出无需唤醒阻塞调用）}
  Lr := nil;
  AListener.QueryInterface(ITcpListenerRuntime, Lr);
  if Lr <> nil then
    Lr.SetBlocking(False);
  SockRt := nil;
  AListener.QueryInterface(ITcpSocketRuntime, SockRt);
  try
    try
      if (Lr <> nil) and (SockRt <> nil) and
        (SockRt.NativeSocketHandle <> 0) and
        RunAcceptPollerLoop(Lr, SockRt, AHome, AAuthToken, ACfg,
          AToolsEnabled, Pool, Gates, StopEv, ConnGate,
          SharedSchedGate) then
        { poller 路径已跑完整循环 }
      else
        RunAcceptPollLoop(Lr, AHome, AAuthToken, ACfg, AToolsEnabled,
          Pool, Gates, StopEv, ConnGate, SharedSchedGate);
    except
      on E: ENetworkError do
        { fallback 阻塞 Accept 路径（Lr=nil 理论不可达）中的 listener 错误
          原样上抛（cli 报错退出）}
        raise;
    end;
  finally
    GStopEvent := nil;
    Gates.Free;
    ConnGate := nil;
    AListener.Close;
    { 优雅关停：等存量连接任务（处理 + writer）结束再返回 }
    if GPool <> nil then
      GPool.Shutdown;
    GPool := nil;
  end;
end;

procedure RunAgentDaemon(const AHome, AAddr: string; const APort: UInt16;
  const AAuthToken: string; const ACfg: TConfig;
  const AToolsEnabled: Boolean);
var
  L: ITcpListener;
begin
  L := TcpListen(AAddr, APort);
  ServeAcceptLoop(L, AHome, AAuthToken, ACfg, AToolsEnabled);
end;

procedure RunAgentDaemonUds(const AHome, AUdsPath: string;
  const AAuthToken: string; const ACfg: TConfig;
  const AToolsEnabled: Boolean);
var
  L: ITcpListener;
begin
  L := UnixListen(AUdsPath);
  ServeAcceptLoop(L, AHome, AAuthToken, ACfg, AToolsEnabled);
end;

end.
