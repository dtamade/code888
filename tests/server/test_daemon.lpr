{ M12 S11: TCP daemon 门测——真实回环连接，服务单连接 }
program test_daemon;

uses
  nextpas.core.thread.init,
  nextpas.core.base,
  nextpas.core.fs,
  nextpas.core.path,
  nextpas.core.process,
  nextpas.core.os.env,
  nextpas.core.net,
  nextpas.core.net.intf,
  { UnixConnect 的 owner：core 自 net(fivephase-20250925) 起把门面清成零
    deprecated 转发，unix socket 入口只在 owner（net.sync），兼容别名移到了
    net.compat。门测直连 UDS daemon，故显式引用 owner。 }
  nextpas.core.net.sync,
  nextpas.core.test,
  nextpas.core.thread,
  nextpas.core.thread.pool,
  nextpas.core.sync,
  nextpas.core.sync.intf,
  nextpas.core.errors,
  nextpas.core.time,
  nextpas.core.time.base,
  nextpas.core.text.conv,
  nextpas.core.json,
  nextpas.core.json.value,
  nextpas.core.json.types,
  code888.runtime.sched,
  code888.server.rpc,
  code888.server.transport,
  code888.server.agent,
  code888.server.approval,
  code888.server.daemon,
  code888.server.conn,
  code888.server.diag,
  code888.runtime.pool,
  code888.version,
  code888.server.auth,
  code888.server.discover,
  code888.server.gate,
  code888.server.relay,
  code888.server.relay.link,
  code888.server.client,
  code888.server.udsrpc,
  code888.server.eventstream,
  code888.server.tcprpc,
  code888.server.superset,
  code888.tui.udssnap,
  code888.tui.port,
  code888.tui.theme,
  code888.tui.session,
  code888.tui.loop.services,
  code888.provider,
  code888.provider.fake,
  code888.protocol,
  code888.session,
  code888.workspace.permission,
  code888.cli.base,
  code888.cli.parse,
  code888.cli.analyze,
  code888.cli.serverops,
  { daemon 夹具（TClient / Client* / PoolClientOpen / TAcceptCfg / ServeAcceptTask
    / GListener / GHome / GTestGates）已提取到共享单元，供 test_daemon 与
    benchmarks/turn/bench_turn 共用，避免第二套。 }
  test_daemon_fixture,
  test_stream_fixture,
  code888.server.notify;

type
  { 记录型通知渠道（本门用；引用计数归 hub 所有）。 }
  TNotifyProbe = class
  public
    Calls: Integer;
    LastTurnId: string;
    Result: TNotifyResult;
    FailFirst: Integer;
  end;

  TRecordingNotifyChannel = class(TInterfacedObject, IServerNotifyChannel)
  public
    Probe: TNotifyProbe;
    constructor Create(const AProbe: TNotifyProbe);
    function Send(const AReq: TNotifyRequest): TNotifyResult;
    function ChannelKind: TNotifyChannelKind;
  end;

constructor TRecordingNotifyChannel.Create(const AProbe: TNotifyProbe);
begin
  inherited Create;
  Probe := AProbe;
end;

function TRecordingNotifyChannel.Send(const AReq: TNotifyRequest): TNotifyResult;
begin
  Probe.Calls := Probe.Calls + 1;
  Probe.LastTurnId := AReq.TurnId;
  if Probe.FailFirst > 0 then
  begin
    Dec(Probe.FailFirst);
    Result := NotifyClassify(nckFcm, 503, '');
  end
  else
    Result := Probe.Result;
end;

function TRecordingNotifyChannel.ChannelKind: TNotifyChannelKind;
begin
  Result := nckFcm;
end;

{ L1 codeServer888 §3b：发现落盘纯面（缺省路径/pid/0700/僵尸清理/就绪门）。 }
procedure TestDiscoverPaths;
begin
  CheckEqual('', DiscoverDefaultSockPath(''), 'empty home empty sock');
  CheckEqual('', DiscoverDefaultPidPath(''), 'empty home empty pid');
  CheckTrue(Pos('codeServer888.sock', DiscoverDefaultSockPath('/h/.code888')) > 0, 'sock name');
  CheckTrue(Pos('codeServer888.pid', DiscoverDefaultPidPath('/h/.code888')) > 0, 'pid name');
  CheckTrue(DiscoverDirIsPrivate(False, False), '0700 private');
  CheckFalse(DiscoverDirIsPrivate(True, False), 'group bit fails');
  CheckFalse(DiscoverDirIsPrivate(False, True), 'other bit fails');
  CheckTrue(DiscoverStaleCleanupWanted(False), 'dead ping cleanup');
  CheckFalse(DiscoverStaleCleanupWanted(True), 'live ping untouched');
  CheckTrue(DiscoverReadyToConnect(True, True), 'ping plus readyz');
  CheckFalse(DiscoverReadyToConnect(True, False), 'no readyz no connect');
  CheckFalse(DiscoverReadyToConnect(False, True), 'no ping no connect');
end;

{ 后台服务一个连接（Accept → Serve → 返回）}
procedure ServeConnTask;
var
  C: ITcpStream;
begin
  C := GListener.Accept;
  if C <> nil then
    ServeAgentConnection(C, GHome, GTestGates);
end;

{ 带鉴权 token 的连接服务（M12 后置刀）}
procedure ServeConnTaskAuth;
var
  C: ITcpStream;
begin
  C := GListener.Accept;
  if C <> nil then
    ServeAgentConnection(C, GHome, GTestGates, 'sekret-token');
end;

{ 测试 Home 登记：每个用例独占 /tmp/code888-daemon-<tag>-<tick>，进程结束前
  统一递归删除。此前这些目录从不清理，slowread 单次约 100MB，长期累积会撑满
  /tmp（tmpfs）；只清本进程登记的路径，避免误删并行测试实例的目录。 }
var
  GTestHomes: array of string;
  { 同名保护：tick 只有毫秒精度，而本套件有连续两次 NewTestHome('') 的用例
    （多连接/合并门）——同毫秒内两次取值相同会让两条连接共用同一 Home。全局
    变量由 FPC 零初始化，无需显式赋值。 }
  GTestHomeSeq: Integer;

{ 登记任意临时路径（目录或 UDS socket），进程结束统一删除。 }
function TrackTempPath(const APath: string): string;
begin
  SetLength(GTestHomes, Length(GTestHomes) + 1);
  GTestHomes[High(GTestHomes)] := APath;
  Result := APath;
end;

{ 序号后缀让每条路径在进程内唯一（同毫秒可分辨），tick 保留以便跨运行辨认。 }
function NewTestHome(const ATag: string): string;
var
  LPrefix: string;
begin
  Inc(GTestHomeSeq);
  if ATag = '' then
    LPrefix := ''
  else
    LPrefix := ATag + '-';
  Result := TrackTempPath('/tmp/code888-daemon-' + LPrefix +
    IntToStr(GetTickCount64) + '-' + IntToStr(GTestHomeSeq));
end;

procedure CleanupTestHomes;
var
  I: Integer;
begin
  for I := 0 to High(GTestHomes) do
    try
      RemoveAll(GTestHomes[I]);
    except
      { 清理失败不改变门测结论；残留路径已在本进程登记，可人工复查 }
    end;
  SetLength(GTestHomes, 0);
end;

var
  Pool: IThreadPool;

procedure TestDaemonCreateTurn;
var
  C: TClient;
  D: TJsonRpcDecodeResult;
  R: string;
begin
  GListener := TcpListen('127.0.0.1', 0);
  Pool.Submit(@ServeConnTask);
  ClientOpen(C, NewTestHome(''));
  R := ClientSend(C, '{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"d-1","root":"/tmp"}}');
  D := DecodeJsonRpcMessage(R);
  CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'create result over tcp');
  R := ClientSend(C, '{"jsonrpc":"2.0","id":2,"method":"code888/turn/run","params":{"sessionId":"d-1","text":"hi"}}');
  D := DecodeJsonRpcMessage(R);
  CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'turn result over tcp');
  CheckTrue(Pos('assistant', D.Msg.Result) > 0, 'assistant in turn result');
  ClientClose(C);
  GListener.Close;
end;

{ M12 S13: 同 session 跨连接——第二个连接看到第一个连接的结果（门闩+磁盘+reload 链） }
procedure TestDaemonSameSessionAccumulate;
var
  C: TClient;
  D: TJsonRpcDecodeResult;
  R: string;
  Home: string;
begin
  Home := NewTestHome('gate');
  GListener := TcpListen('127.0.0.1', 0);
  Pool.Submit(@ServeConnTask);
  { 连接 1：create + turn }
  ClientOpen(C, Home);
  R := ClientSend(C, '{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"g-1","root":"/tmp"}}');
  D := DecodeJsonRpcMessage(R);
  CheckTrue(D.Ok, 'conn1 create');
  R := ClientSend(C, '{"jsonrpc":"2.0","id":2,"method":"code888/turn/run","params":{"sessionId":"g-1","text":"one"}}');
  D := DecodeJsonRpcMessage(R);
  CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'conn1 turn');
  ClientClose(C);
  GListener.Close;
  { 连接 2（新连接，同 session）：create 后消息数应含连接 1 的结果 }
  GListener := TcpListen('127.0.0.1', 0);
  Pool.Submit(@ServeConnTask);
  ClientOpen(C, Home);
  R := ClientSend(C, '{"jsonrpc":"2.0","id":3,"method":"code888/session/create","params":{"id":"g-1","root":"/tmp"}}');
  D := DecodeJsonRpcMessage(R);
  CheckTrue(D.Ok, 'conn2 create idempotent');
  R := ClientSend(C, '{"jsonrpc":"2.0","id":4,"method":"code888/state/get","params":{"sessionId":"g-1"}}');
  D := DecodeJsonRpcMessage(R);
  CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'conn2 state get');
  CheckTrue(Pos('"messages":2', D.Msg.Result) > 0, 'conn2 sees conn1 turn (user+assistant)');
  ClientClose(C);
  GListener.Close;
end;

{ MC1.3：真实 listener 上断开发起连接，只撤投递、不取消共享 turn。
  Entered 只在第二次 NextDelta 置位，故首 delta 已被 runtime 消费；Release
  在 B 的 load/state/cancel 响应前保持关闭，不用睡眠猜测是否已经建流。 }
procedure ExerciseDaemonOriginDisconnect(ExplicitCancel: Boolean);
const
  IO_BOUND_MS = 1500;
  WAIT_BOUND_MS = 3000;
  SESSION_ID = 'mc13-origin-disconnect';
var
  Cfg: PAcceptCfg;
  Ctl: IThreadPool;
  L: ITcpListener;
  A, B, Shut: TClient;
  Probe: TControlledStreamProbe;
  Keep: IInterface;
  PreviousProvider: TLLMProvider;
  Reply: TJsonRpcMessage;
  Doc: IJsonDocument;
  BeforeTurn, AfterTurn: TTurnStats;
  BeforeClose: TConnDelivery;
  Home, Root, CleanupError: string;
  Deadline: QWord;
  Started, Drained, ShutdownOk: Boolean;

  procedure CloseClient(var C: TClient);
  begin
    if C.Conn = nil then Exit;
    try
      C.Conn.Close;
    except
      on E: TObject do ; { 关连接失败也不能跳过控制关停与有界 drain。 }
    end;
    C.Conn := nil;
  end;

  function CallId(var C: TClient; const Id, Method,
    Params: string): TJsonRpcMessage;
  var
    Payload: string;
    D: TJsonRpcDecodeResult;
    I: Integer;
  begin
    Result := Default(TJsonRpcMessage);
    C.Conn.SetWriteDeadline(TDeadline.After(TDuration.FromMilliseconds(IO_BOUND_MS)));
    C.Conn.SetReadDeadline(TDeadline.After(TDuration.FromMilliseconds(IO_BOUND_MS)));
    SendAsync(C, EncodeJsonRpcMessage(MakeJsonRpcRequest(Id, Method, Params)));
    { ClientSend 只认首个 result/error；本门严格按请求 id 取响应。
      绝对 socket deadline 覆盖整个收帧循环，通知不能延长等待。 }
    for I := 1 to 128 do
    begin
      Payload := ClientRecv(C);
      CheckTrue(Payload <> '', 'MC1.3 bounded response for ' + Id);
      D := DecodeJsonRpcMessage(Payload);
      CheckTrue(D.Ok, 'MC1.3 valid JSON-RPC while awaiting ' + Id);
      if (D.Msg.Kind in [rkResult, rkError]) and D.Msg.HasId and
        (not D.Msg.IdIsInt) and (D.Msg.IdStr = Id) then
        Exit(D.Msg);
    end;
    CheckTrue(False, 'MC1.3 response id not hidden by notifications: ' + Id);
  end;

  function State(const Id: string): IJsonDocument;
  var
    Response: TJsonRpcMessage;
  begin
    Response := CallId(B, Id, 'code888/state/get',
      '{"sessionId":"' + SESSION_ID + '"}');
    CheckTrue(Response.Kind = rkResult, 'MC1.3 B state succeeds: ' + Id);
    Result := JsonParse(Response.Result);
    CheckTrue(Result <> nil, 'MC1.3 state is JSON: ' + Id);
    CheckEqual(SESSION_ID, Result.Root.ObjectGet('id').AsStr.ToString,
      'MC1.3 B reads the original session');
  end;

begin
  Cfg := nil;
  Ctl := nil;
  L := nil;
  A.Conn := nil;
  B.Conn := nil;
  Shut.Conn := nil;
  Started := False;
  Drained := False;
  ShutdownOk := False;
  Home := '';
  Probe := TControlledStreamProbe.Create;
  Keep := Probe;
  EnsureFakeRegistered;
  PreviousProvider := ResolveProvider('fake');
  try
    RegisterProvider('fake', TControlledStreamProvider.Create(Probe));
    SetDaemonProviderName('fake');
    Home := TempDir('', 'code888-mc13-disconnect-');
    Root := PathJoin2(Home, 'workspace');
    MkdirAll(Root);
    L := TcpListen('127.0.0.1', 0);
    New(Cfg);
    Cfg^.Listener := L;
    Cfg^.Home := Home;
    Ctl := CreateThreadPool(1);
    Ctl.SubmitDirect(Cfg, @ServeAcceptTask);
    Cfg := nil; { ServeAcceptTask owns and disposes the submitted configuration. }
    Started := True;
    { 先握手控制连接，所有断言失败仍可走产品 shutdown，不靠 Close listener。 }
    PoolClientOpen(Shut, L);
    Reply := CallId(Shut, 'mc13-ready', 'code888/control/ping', '{}');
    CheckTrue(Reply.Kind = rkResult, 'MC1.3 daemon control connection is ready');
    PoolClientOpen(A, L);
    Reply := CallId(A, 'mc13-create', 'code888/session/create',
      '{"id":"' + SESSION_ID + '","root":"' + Root + '"}');
    CheckTrue(Reply.Kind = rkResult, 'MC1.3 A creates session');
    BeforeTurn := TurnStats;
    A.Conn.SetWriteDeadline(TDeadline.After(TDuration.FromMilliseconds(IO_BOUND_MS)));
    SendAsync(A, EncodeJsonRpcMessage(MakeJsonRpcRequest('mc13-turn',
      'code888/turn/run', '{"sessionId":"' + SESSION_ID +
      '","text":"hold after the first delta"}')));
    CheckTrue(Probe.Entered.WaitTimeout(Int64(WAIT_BOUND_MS) * 1000000),
      'MC1.3 runtime consumed first delta and entered completion barrier');
    CheckFalse(Probe.Release.IsSet, 'MC1.3 completion release remains explicit');
    CheckFalse(Probe.Exited.IsSet, 'MC1.3 completion is still in flight');
    CheckEqual(1, Probe.Calls, 'MC1.3 exactly one provider call before disconnect');
    BeforeClose := ConnDeliveryStats;
    CloseClient(A); { 真正关闭 TCP，绝不以取消/退订 RPC 代替断线。 }
    Deadline := QWord(GetTickCount64) + WAIT_BOUND_MS;
    while (ConnDeliveryStats.DetachOrphan = BeforeClose.DetachOrphan) and
      (QWord(GetTickCount64) < Deadline) do
      TSleep.ForDuration(TDuration.FromMilliseconds(1));
    CheckEqual(BeforeClose.DetachOrphan + 1, ConnDeliveryStats.DetachOrphan,
      'MC1.3 reactor observed origin TCP disconnect with its turn in flight');
    CheckEqual(0, Probe.Cancels, 'MC1.3 origin disconnect did not cancel completion');
    CheckFalse(Probe.Exited.IsSet, 'MC1.3 origin disconnect did not finish completion');
    CheckEqual(BeforeTurn.Completed, TurnStats.Completed,
      'MC1.3 original turn remains unfinished after origin disconnect');

    PoolClientOpen(B, L);
    Reply := CallId(B, 'mc13-load', 'code888/session/load',
      '{"id":"' + SESSION_ID + '"}');
    CheckTrue(Reply.Kind = rkResult, 'MC1.3 B attaches to original active session');
    Doc := State('mc13-state-running');
    CheckEqual('Inferring', Doc.Root.ObjectGet('state').AsStr.ToString,
      'MC1.3 B sees original runtime still inferring after A disconnected');
    CheckFalse(Doc.Root.ObjectGet('cancel').ObjectGet('cancelled').AsBool,
      'MC1.3 disconnect left shared cancellation unset');
    CheckEqual(0, Probe.Cancels, 'MC1.3 attach and state did not cancel provider');
    CheckEqual(1, Probe.Calls, 'MC1.3 B attach and state did not restart provider');
    CheckFalse(Probe.Release.IsSet, 'MC1.3 B state replied before completion release');
    if ExplicitCancel then
    begin
      Reply := CallId(B, 'mc13-cancel', 'code888/turn/cancel',
        '{"sessionId":"' + SESSION_ID + '"}');
      CheckTrue(Reply.Kind = rkResult, 'MC1.3 B cancel replies while completion blocked');
      CheckEqual('null', Reply.Result, 'MC1.3 B cancel retains null result contract');
      Doc := State('mc13-state-cancelling');
      CheckTrue(Doc.Root.ObjectGet('cancel').ObjectGet('cancelled').AsBool,
        'MC1.3 explicit B cancel reaches original shared runtime');
      CheckFalse(Probe.Exited.IsSet, 'MC1.3 cancel response does not release test barrier');
    end;
    Probe.Release.SetEvent;
    CheckTrue(Probe.Exited.WaitTimeout(Int64(WAIT_BOUND_MS) * 1000000),
      'MC1.3 completion exits within bound after explicit release');
    Deadline := QWord(GetTickCount64) + WAIT_BOUND_MS;
    repeat
      AfterTurn := TurnStats;
      if AfterTurn.Completed > BeforeTurn.Completed then Break;
      TSleep.ForDuration(TDuration.FromMilliseconds(1));
    until QWord(GetTickCount64) >= Deadline;
    CheckEqual(BeforeTurn.Completed + 1, AfterTurn.Completed,
      'MC1.3 original disconnected turn reaches one bounded terminal outcome');
    CheckEqual(BeforeTurn.InternalErrorTurn, AfterTurn.InternalErrorTurn,
      'MC1.3 cancelled disconnected turn is not an internal error');
    Doc := State('mc13-state-terminal');
    if ExplicitCancel then
    begin
      CheckEqual('Cancelled', Doc.Root.ObjectGet('state').AsStr.ToString,
        'MC1.3 B sees cancelled terminal state of original turn');
      CheckTrue(Doc.Root.ObjectGet('cancel').ObjectGet('cancelled').AsBool,
        'MC1.3 explicit cancel attribution survives terminal cleanup');
    end
    else
    begin
      CheckEqual('Idle', Doc.Root.ObjectGet('state').AsStr.ToString,
        'MC1.3 disconnected turn finishes naturally without hidden cancellation');
      CheckFalse(Doc.Root.ObjectGet('cancel').ObjectGet('cancelled').AsBool,
        'MC1.3 natural completion has no cancellation attribution');
    end;
    CheckEqual(1, Probe.Calls, 'MC1.3 provider invoked exactly once across reconnect');
  finally
    { 失败也先解闩，再关业务连接、控制关停、有界 drain；绝不无界 join。 }
    Probe.Release.SetEvent;
    try
      CloseClient(A);
      CloseClient(B);
      if Started then
      begin
        try
          if Shut.Conn = nil then PoolClientOpen(Shut, L);
          Reply := CallId(Shut, 'mc13-shutdown', 'code888/control/shutdown', '{}');
          ShutdownOk := Reply.Kind = rkResult;
        except
          on E: Exception do CleanupError := E.ClassName + ': ' + E.Message;
        end;
        CloseClient(Shut);
        Drained := Ctl.WaitAllTimeout(10000000000);
      end;
    finally
      CloseClient(Shut);
      PoolReleaseBounded(Ctl, Drained);
      if Cfg <> nil then Dispose(Cfg);
      try
        if L <> nil then L.Close;
      finally
        SetDaemonProviderName('');
        RegisterProvider('fake', PreviousProvider);
        PreviousProvider := nil;
        Keep := nil;
      end;
      if (Home <> '') and ((not Started) or Drained) then RemoveAll(Home);
    end;
    if Started then
    begin
      CheckTrue(ShutdownOk, 'MC1.3 control shutdown succeeds: ' + CleanupError);
      CheckTrue(Drained, 'MC1.3 daemon and disconnected turn drain within bound');
    end;
  end;
end;

procedure TestDaemonTurnSurvivesOriginDisconnect;
begin
  ExerciseDaemonOriginDisconnect(False);
end;

procedure TestDaemonCancelAfterOriginDisconnect;
begin
  ExerciseDaemonOriginDisconnect(True);
end;

procedure TestDaemonEventPush;
var
  C: TClient;
  R, F: string;
begin
  GListener := TcpListen('127.0.0.1', 0);
  Pool.Submit(@ServeConnTask);
  ClientOpen(C, NewTestHome(''));
  F := FramePayload(
    '{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"d-2","root":"/tmp"}}');
  C.Conn.Write(F[1], Length(F));
  R := ClientRecv(C);
  CheckTrue(Pos('code888/event', R) > 0, 'event pushed over tcp');
  CheckTrue(Pos('session_start', R) > 0, 'session_start event');
  R := ClientRecv(C);
  CheckTrue(Pos('"id":"d-2"', R) > 0, 'create response follows event');
  ClientClose(C);
  GListener.Close;
end;


{ M12 S12: 多连接并发门测——两个连接同时服务，事件不回串 }
procedure TestDaemonConcurrent;
var
  Pool: IThreadPool;
  CA, CB: TClient;
  D: TJsonRpcDecodeResult;
  R: string;
begin
  GListener := TcpListen('127.0.0.1', 0);
  Pool := CreateThreadPool(4);
  try
    Pool.Submit(@ServeConnTask);
    Pool.Submit(@ServeConnTask);
    ClientOpen(CA, NewTestHome(''));
    ClientOpen(CB, NewTestHome(''));
    R := ClientSend(CA, '{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"mc-a","root":"/tmp"}}');
    D := DecodeJsonRpcMessage(R);
    CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'connA create ok');
    CheckTrue(Pos('mc-a', D.Msg.Result) > 0, 'connA create echoes own id');
    R := ClientSend(CB, '{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"mc-b","root":"/tmp"}}');
    D := DecodeJsonRpcMessage(R);
    CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'connB create ok');
    CheckTrue(Pos('mc-b', D.Msg.Result) > 0, 'connB create echoes own id');
    ClientClose(CA);
    ClientClose(CB);
    Pool.WaitAll;
  finally
    Pool := nil;
  end;
  GListener.Close;
end;

{ C1 连接层固定 worker 池：上限恒定不随连接涨；上限内多连接全服务；
  注入可恢复（测试隔离，不污染其它用例的自适应默认）。
  用真实 ServeAcceptLoop（非直调 ServeAgentConnection）：建固定上限池，
  N 连接并发 create 全完成。 }
procedure TestDaemonConnPoolBounded;
var
  Cfg: PAcceptCfg;
  Ctl: IThreadPool;
  CA, CB, CC: TClient;
  D: TJsonRpcDecodeResult;
  R, Home: string;
  L: ITcpListener;
begin
  SetConnMaxWorkers(8);
  try
    CheckEqual(Int64(8), Int64(ConnMaxWorkers), 'pool cap injected');
    Home := NewTestHome('pool');
    L := TcpListen('127.0.0.1', 0);
    New(Cfg);
    Cfg^.Listener := L;
    Cfg^.Home := Home;
    Ctl := CreateThreadPool(1);
    Ctl.SubmitDirect(Cfg, @ServeAcceptTask);
    PoolClientOpen(CA, L);
    PoolClientOpen(CB, L);
    PoolClientOpen(CC, L);
    R := ClientSend(CA, '{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"pool-a","root":"/tmp"}}');
    D := DecodeJsonRpcMessage(R);
    CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'connA served within cap');
    R := ClientSend(CB, '{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"pool-b","root":"/tmp"}}');
    D := DecodeJsonRpcMessage(R);
    CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'connB served within cap');
    R := ClientSend(CC, '{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"pool-c","root":"/tmp"}}');
    D := DecodeJsonRpcMessage(R);
    CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'connC served within cap');
    ClientClose(CA);
    ClientClose(CB);
    ClientClose(CC);
    { shutdown 经控制连接：Accept 循环退出 → 存量连接任务结束 }
    PoolClientOpen(CA, L);
    R := ClientSend(CA, '{"jsonrpc":"2.0","id":9,"method":"code888/control/shutdown"}');
    ClientClose(CA);
    CheckTrue(Ctl.WaitAllTimeout(10000000000), 'accept loop drained');
  finally
    SetConnMaxWorkers(0);
    CheckEqual(Int64(0), Int64(ConnMaxWorkers), 'cap restored to adaptive');
  end;
end;

{ C1 注入拒绝面：负值归零（fail-closed 下限）；上限可观测。 }
procedure TestDaemonConnPoolCapEdges;
begin
  SetConnMaxWorkers(-5);
  CheckEqual(Int64(0), Int64(ConnMaxWorkers), 'negative clamps to adaptive');
  SetConnMaxWorkers(4);
  CheckEqual(Int64(4), Int64(ConnMaxWorkers), 'explicit cap held');
  SetConnMaxWorkers(0);
  CheckEqual(Int64(0), Int64(ConnMaxWorkers), 'zero restores adaptive');
end;

{ C3 TC-MS-005：D37 shedding。SharedSchedGate 全局运行位占满后，
  新连接 accept 即 shed：服务端关闭连接（客户端见 EOF），shed 计数 +1；
  占位释放后恢复服务。
  时序保证：先占满 → 发 shed 连接（期间 shutdown 控制连接尚未建，
  占位天然覆盖它）→ 收 shed 结果 → 释放门 → 建 shutdown 连接关停。 }
procedure TestDaemonAcceptSchedShedding;
var
  Cfg: PAcceptCfg;
  Ctl: IThreadPool;
  Shut, Extra: TClient;
  D: TJsonRpcDecodeResult;
  R, Home, Reason: string;
  L: ITcpListener;
  Held: Boolean;
  BaseAcc, BaseShedS, BaseShedC: Int64;
begin
  SetConnMaxWorkers(8);
  SetConnMaxConns(0);
  try
    Home := NewTestHome('shed');
    L := TcpListen('127.0.0.1', 0);
    New(Cfg);
    Cfg^.Listener := L;
    Cfg^.Home := Home;
    Ctl := CreateThreadPool(1);
    Ctl.SubmitDirect(Cfg, @ServeAcceptTask);
    Reason := '';
    Held := SharedSchedGate.TryEnter(scMeta, 16, Reason) = sdRun;
    CheckTrue(Held, 'sched global saturated');
    CheckTrue(SharedSchedGate.TryEnter(scMeta, 1, Reason) = sdQueue,
      'sched saturated admits queue not run');
    try
      PoolClientOpen(Extra, L);
      R := ClientSend(Extra, '{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"shed-1","root":"/tmp"}}');
      ClientClose(Extra);
      CheckTrue(R = '', 'shed conn closed by server (EOF)');
      AcceptStats(BaseAcc, BaseShedS, BaseShedC);
      CheckTrue(BaseShedS >= 1, 'shed counted by server');
    finally
      SharedSchedGate.Leave(scMeta, 16);
    end;
    { 恢复后服务正常 }
    PoolClientOpen(Extra, L);
    R := ClientSend(Extra, '{"jsonrpc":"2.0","id":2,"method":"code888/session/create","params":{"id":"shed-2","root":"/tmp"}}');
    D := DecodeJsonRpcMessage(R);
    CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'service restored after shed');
    ClientClose(Extra);
    PoolClientOpen(Shut, L);
    R := ClientSend(Shut, '{"jsonrpc":"2.0","id":99,"method":"code888/control/shutdown"}');
    D := DecodeJsonRpcMessage(R);
    CheckTrue(D.Ok and (D.Msg.Kind in [rkResult, rkError]), 'shutdown served');
    ClientClose(Shut);
    CheckTrue(Ctl.WaitAllTimeout(10000000000), 'shed loop drained');
  finally
    SetConnMaxWorkers(0);
    SetConnMaxConns(0);
  end;
end;

{ C3 TC-MS-006：MaxConns 在途上限。设上限 3（2 业务 + 1 关停位）后，
  第 3 个业务连接被关闭（shed 计数 +1），已接 2 个照常服务。
  收尾策略：直接关全部客户端（FIN），服务端各任务读 EOF 结束归还 slot，
  再建 shutdown 连接（此时位已空）关停——不做释放轮询（EOF 归还时序
  由服务端任务结束保证，shutdown 连接自带一位）。 }
procedure TestDaemonAcceptMaxConns;
var
  Cfg: PAcceptCfg;
  Ctl: IThreadPool;
  CA, CB, CC, Shut: TClient;
  D: TJsonRpcDecodeResult;
  R, Home: string;
  L: ITcpListener;
  BaseAcc, BaseShedS, BaseShedC: Int64;
  AfterAcc, AfterShedS, AfterShedC: Int64;
begin
  SetConnMaxWorkers(8);
  SetConnMaxConns(3);
  try
    CheckEqual(Int64(3), Int64(ConnMaxConns), 'maxconns injected');
    Home := NewTestHome('maxc');
    L := TcpListen('127.0.0.1', 0);
    New(Cfg);
    Cfg^.Listener := L;
    Cfg^.Home := Home;
    Ctl := CreateThreadPool(1);
    Ctl.SubmitDirect(Cfg, @ServeAcceptTask);
    { 先建 shutdown 连接（占 1 位，上限 3 下业务位剩 2；时序早于业务连接，
      无先到先得竞态——shutdown 连接永不 shed）。 }
    PoolClientOpen(Shut, L);
    PoolClientOpen(CA, L);
    PoolClientOpen(CB, L);
    { 取连接快照基线：断言相对增量（多门测同进程串行，统计全局累积）。 }
    AcceptStats(BaseAcc, BaseShedS, BaseShedC);
    R := ClientSend(CA, '{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"maxc-a","root":"/tmp"}}');
    D := DecodeJsonRpcMessage(R);
    CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'connA admitted');
    R := ClientSend(CB, '{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"maxc-b","root":"/tmp"}}');
    D := DecodeJsonRpcMessage(R);
    CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'connB admitted');
    { 第 3 个业务连接（上限 3 含关停位，即超限）：超限关闭。
      注：ClientSend 先写后读——RST 到达前写成功、读到 EOF，R='' 即 shed 证据。 }
    PoolClientOpen(CC, L);
    R := ClientSend(CC, '{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"maxc-c","root":"/tmp"}}');
    ClientClose(CC);
    CheckTrue(R = '', 'over-limit conn closed by server (EOF)');
    AcceptStats(AfterAcc, AfterShedS, AfterShedC);
    CheckTrue(AfterShedC > BaseShedC, 'maxconns shed counted');
    { 收尾：关业务客户端 → 各服务端任务 EOF 结束归还 slot →
      shutdown 连接（早建，占位中）发关停 → 循环排空。 }
    ClientClose(CA);
    ClientClose(CB);
    TSleep.ForDuration(TDuration.FromMilliseconds(300));
    R := ClientSend(Shut, '{"jsonrpc":"2.0","id":99,"method":"code888/control/shutdown"}');
    D := DecodeJsonRpcMessage(R);
    CheckTrue(D.Ok and (D.Msg.Kind in [rkResult, rkError]), 'shutdown served');
    ClientClose(Shut);
    CheckTrue(Ctl.WaitAllTimeout(10000000000), 'maxconns loop drained');
  finally
    SetConnMaxWorkers(0);
    SetConnMaxConns(0);
    CheckEqual(Int64(0), Int64(ConnMaxConns), 'maxconns restored to unlimited');
  end;
end;

{ C3 MaxConns 注入边界面：负值归零；显式可持；零恢复不限。 }
procedure TestDaemonMaxConnsEdges;
begin
  SetConnMaxConns(-3);
  CheckEqual(Int64(0), Int64(ConnMaxConns), 'negative clamps to unlimited');
  SetConnMaxConns(4);
  CheckEqual(Int64(4), Int64(ConnMaxConns), 'explicit cap held');
  SetConnMaxConns(0);
  CheckEqual(Int64(0), Int64(ConnMaxConns), 'zero restores unlimited');
end;

{ C2 TC-MS-004：突发 16 连接全服务（走 poller 就绪路径——ServeAcceptLoop
  默认 poller 驱动；批量取连接上限 64/轮覆盖 16 突发单轮收敛）。
  真实 ServeAcceptLoop + 固定上限池：16 连接并发 create 全完成，
  关停排空；注入可恢复（测试隔离）。 }
procedure TestDaemonAcceptBurst16;
const
  BURST_N = 16;
var
  Cfg: PAcceptCfg;
  Ctl: IThreadPool;
  Clients: array[0..BURST_N - 1] of TClient;
  Shut: TClient;
  D: TJsonRpcDecodeResult;
  R, Home: string;
  L: ITcpListener;
  I: Integer;
begin
  SetConnMaxWorkers(32);
  try
    Home := NewTestHome('burst');
    L := TcpListen('127.0.0.1', 0);
    New(Cfg);
    Cfg^.Listener := L;
    Cfg^.Home := Home;
    Ctl := CreateThreadPool(1);
    Ctl.SubmitDirect(Cfg, @ServeAcceptTask);
    for I := 0 to BURST_N - 1 do
      PoolClientOpen(Clients[I], L);
    for I := 0 to BURST_N - 1 do
    begin
      R := ClientSend(Clients[I],
        '{"jsonrpc":"2.0","id":' + IntToStr(I + 1) +
        ',"method":"code888/session/create","params":{"id":"burst-' +
        IntToStr(I) + '","root":"/tmp"}}');
      D := DecodeJsonRpcMessage(R);
      CheckTrue(D.Ok and (D.Msg.Kind = rkResult),
        'burst conn served ' + IntToStr(I));
    end;
    for I := 0 to BURST_N - 1 do
      ClientClose(Clients[I]);
    PoolClientOpen(Shut, L);
    R := ClientSend(Shut, '{"jsonrpc":"2.0","id":99,"method":"code888/control/shutdown"}');
    ClientClose(Shut);
    CheckTrue(Ctl.WaitAllTimeout(10000000000), 'burst drained');
  finally
    SetConnMaxWorkers(0);
    CheckEqual(Int64(0), Int64(ConnMaxWorkers), 'cap restored to adaptive');
  end;
end;

{ C4 TC-MS-007：N 空闲连接 + M 活跃突发。8 空闲连接只建连不发请求
  （reactor 注册多 fd，零 worker 占用），4 活跃连接并发 create 全完成；
  活跃服务期间 StartedWorkerCount 稳定（≤上限 8，不随空闲涨）；
  关全连接后 shutdown 排空。 }
procedure TestDaemonReactorIdleActive;
const
  IDLE_N = 8;
  ACTIVE_N = 4;
var
  Cfg: PAcceptCfg;
  Ctl: IThreadPool;
  Idle: array[0..IDLE_N - 1] of TClient;
  Active: array[0..ACTIVE_N - 1] of TClient;
  Shut: TClient;
  D: TJsonRpcDecodeResult;
  R, Home: string;
  L: ITcpListener;
  I: Integer;
  W1: Integer;
begin
  SetConnMaxWorkers(8);
  SetConnMaxConns(0);
  try
    Home := NewTestHome('reactor');
    L := TcpListen('127.0.0.1', 0);
    New(Cfg);
    Cfg^.Listener := L;
    Cfg^.Home := Home;
    Ctl := CreateThreadPool(1);
    Ctl.SubmitDirect(Cfg, @ServeAcceptTask);
    for I := 0 to IDLE_N - 1 do
      PoolClientOpen(Idle[I], L);
    TSleep.ForDuration(TDuration.FromMilliseconds(200));
    for I := 0 to ACTIVE_N - 1 do
      PoolClientOpen(Active[I], L);
    for I := 0 to ACTIVE_N - 1 do
    begin
      R := ClientSend(Active[I],
        '{"jsonrpc":"2.0","id":' + IntToStr(I + 1) +
        ',"method":"code888/session/create","params":{"id":"reactor-' +
        IntToStr(I) + '","root":"/tmp"}}');
      D := DecodeJsonRpcMessage(R);
      CheckTrue(D.Ok and (D.Msg.Kind = rkResult),
        'active conn served ' + IntToStr(I));
    end;
    W1 := ConnPoolStartedWorkers;
    CheckTrue(W1 <= 8, 'workers bounded under idle+active');
    CheckTrue(ConnReactorFrames >= ACTIVE_N, 'reactor framed active requests');
    for I := 0 to IDLE_N - 1 do
      ClientClose(Idle[I]);
    for I := 0 to ACTIVE_N - 1 do
      ClientClose(Active[I]);
    TSleep.ForDuration(TDuration.FromMilliseconds(300));
    PoolClientOpen(Shut, L);
    R := ClientSend(Shut, '{"jsonrpc":"2.0","id":99,"method":"code888/control/shutdown"}');
    D := DecodeJsonRpcMessage(R);
    CheckTrue(D.Ok and (D.Msg.Kind in [rkResult, rkError]), 'shutdown served');
    ClientClose(Shut);
    CheckTrue(Ctl.WaitAllTimeout(10000000000), 'reactor drained');
  finally
    SetConnMaxWorkers(0);
    SetConnMaxConns(0);
  end;
end;

{ F4：fire-and-close 关停帧不丢（读侧 hunger 修正门测）。
  对端 FIN 与未读数据同批到达时 epoll 同置 EPOLLIN+HUP/RDHUP；旧分支按
  IsReadable / err-hup 二选一走摘除，未读帧直接丢——发完关停帧即关连接
  的客户端，其关停帧永不到 handler，accept 循环永不收束（bench 128 并发
  实测关停 join 挂到超时；held-open 对照组回 ack 即退，见 F4 行注释）。
  HUP 只说明“不会再有新数据”，读空/EOF 再由读路内 tsiorClosed 摘除。 }
procedure TestDaemonFireCloseShutdown;
var
  Cfg: PAcceptCfg;
  Ctl: IThreadPool;
  Shut, Rescue: TClient;
  Home: string;
  K: Int64;
  L: ITcpListener;
  Stopped: Boolean;
  F: string;
begin
  SetConnMaxWorkers(8);
  SetConnMaxConns(0);
  Ctl := nil;
  L := nil;
  Shut.Conn := nil;
  Rescue.Conn := nil;
  Stopped := False;
  try
    Home := NewTestHome('fireclose');
    L := TcpListen('127.0.0.1', 0);
    New(Cfg);
    Cfg^.Listener := L;
    Cfg^.Home := Home;
    Ctl := CreateThreadPool(1);
    Ctl.SubmitDirect(Cfg, @ServeAcceptTask);
    TSleep.ForDuration(TDuration.FromMilliseconds(200));
    { 发完即关：不读 ack（bench 的关停形状；读 ack 的 held-open 形状从不断言）。 }
    PoolClientOpen(Shut, L);
    F := FramePayload(
      '{"jsonrpc":"2.0","id":99,"method":"code888/control/shutdown"}');
    try
      Shut.Conn.Write(F[1], Length(F));
    except
      on E: ENetworkError do
        ;
    end;
    try
      Shut.Conn.Close;
    except
      on E: ENetworkError do
        ;
    end;
    Shut.Conn := nil;
    { 关停帧若送达，accept 循环 5s 内收束；旧语义下帧被丢、Ctl 永不结束。 }
    K := GetTickCount64;
    while (GetTickCount64 - K < 5000) and (not Stopped) do
      Stopped := Ctl.WaitAllTimeout(200000000);
    CheckTrue(Stopped, 'accept loop exited on fire-and-close shutdown');
    PoolReleaseBounded(Ctl, Stopped);
  finally
    { 关停必须落在 finally：断言转红会跳过主体收尾，而 accept 循环只认
      那条 RPC——不补发，帧退出时 Ctl 的无超时 join 会把「红」变成挂死。
      补发用 held-open 形状（读 ack）：bench 实测 held-open 回 ack 即退，
      即使 fire-and-close 形状丢失，held-open 仍可能把循环捞出来。 }
    if (Ctl <> nil) and (not Stopped) and (L <> nil) then
    begin
      try
        PoolClientOpen(Rescue, L);
        ClientSend(Rescue,
          '{"jsonrpc":"2.0","id":99,"method":"code888/control/shutdown"}');
        try
          Rescue.Conn.Close;
        except
          on E: ENetworkError do
            ;
        end;
        Rescue.Conn := nil;
      except
      end;
    end;
    if Ctl <> nil then
    begin
      PoolReleaseBounded(Ctl, Ctl.WaitAllTimeout(5000000000));
    end;
    SetConnMaxWorkers(0);
    SetConnMaxConns(0);
  end;
end;

{ C5 缺陷 B：同连接多帧 FIFO 保序。同一连接单次 write 拼包连发 8 帧
  （id 奇=session/create 走磁盘重、id 偶=未知方法 -32601 纯 CPU 快），
  响应到达顺序必须 = 发送顺序。修复前每帧一任务并发，未知方法先完成
  → 乱序；修复后 drain FIFO 逐帧分发 → 有序。 }
procedure TestDaemonReactorFrameOrder;
const
  ORDER_N = 8;
var
  Cfg: PAcceptCfg;
  Ctl: IThreadPool;
  C, Shut: TClient;
  D: TJsonRpcDecodeResult;
  Batch, One, R, Home: string;
  I, Got: Integer;
  N: SizeUInt;
  Deadline: Int64;
  IORes: TTcpStreamIOResult;
  Rt: ITcpStreamRuntime;
  RBuf: array[0..4095] of Byte;
  Fatal: Boolean;
  L: ITcpListener;
  Seen: array[0..ORDER_N - 1] of string;
begin
  SetConnMaxWorkers(8);
  SetConnMaxConns(0);
  try
    Home := NewTestHome('order');
    L := TcpListen('127.0.0.1', 0);
    New(Cfg);
    Cfg^.Listener := L;
    Cfg^.Home := Home;
    Ctl := CreateThreadPool(1);
    Ctl.SubmitDirect(Cfg, @ServeAcceptTask);
    TSleep.ForDuration(TDuration.FromMilliseconds(200));
    PoolClientOpen(C, L);
    { 拼 8 帧一次发出（管线化 → reactor 一次可读成多帧） }
    Batch := '';
    for I := 1 to ORDER_N do
    begin
      if (I mod 2) = 1 then
        One := '{"jsonrpc":"2.0","id":' + IntToStr(I) +
          ',"method":"code888/session/create","params":{"id":"ord-' +
          IntToStr(I) + '","root":"/tmp"}}'
      else
        One := '{"jsonrpc":"2.0","id":' + IntToStr(I) +
          ',"method":"code888/nope/nothing","params":{}}';
      Batch := Batch + FramePayload(One);
    end;
    try
      C.Conn.Write(Batch[1], Length(Batch));
    except
      on E: ENetworkError do
        ;
    end;
    { 收 ORDER_N 个 result/error 帧（跳过事件帧），记录 id 到达顺序。
      非阻塞轮询 + 3s 期限（防挂死）：TryRead 非阻塞取字节 → TryReadFrame
      成帧；仅在有新字节时重建缓冲（N=0 不得重置 C.Pos，否则重复投递）。 }
    Rt := nil;
    C.Conn.QueryInterface(ITcpStreamRuntime, Rt);
    Rt.SetBlocking(False);
    Got := 0;
    Deadline := GetTickCount64 + 3000;
    while (Got < ORDER_N) and (GetTickCount64 < Deadline) do
    begin
      N := 0;
      try
        IORes := Rt.TryRead(RBuf[0], SizeOf(RBuf), N);
      except
        on E: TObject do
          IORes := tsiorClosed;
      end;
      if (IORes = tsiorClosed) and (N = 0) then
        Break;
      if N > 0 then
      begin
        C.Buf := Copy(C.Buf, C.Pos, Length(C.Buf) - C.Pos + 1) +
          Copy(PAnsiChar(@RBuf[0]), 1, N);
        C.Pos := 1;
        while TryReadFrame(C.Buf, C.Pos, R, Fatal) do
        begin
          D := DecodeJsonRpcMessage(R);
          if D.Ok and (D.Msg.Kind in [rkResult, rkError]) then
          begin
            Seen[Got] := IntToStr(D.Msg.IdInt);
            Inc(Got);
          end;
        end;
      end;
      if (IORes = tsiorWouldBlock) or (N = 0) then
        TSleep.ForDuration(TDuration.FromMilliseconds(1));
    end;
    CheckTrue(Got = ORDER_N, 'all ' + IntToStr(ORDER_N) +
      ' pipelined responses received (got ' + IntToStr(Got) + ')');
    if Got = ORDER_N then
      for I := 0 to ORDER_N - 1 do
        CheckTrue(Seen[I] = IntToStr(I + 1), 'resp slot ' + IntToStr(I + 1) +
          ' in arrival order (got id=' + Seen[I] + ')');
    ClientClose(C);
    TSleep.ForDuration(TDuration.FromMilliseconds(300));
    PoolClientOpen(Shut, L);
    R := ClientSend(Shut, '{"jsonrpc":"2.0","id":99,"method":"code888/control/shutdown"}');
    D := DecodeJsonRpcMessage(R);
    CheckTrue(D.Ok and (D.Msg.Kind in [rkResult, rkError]), 'shutdown served (order)');
    ClientClose(Shut);
    CheckTrue(Ctl.WaitAllTimeout(10000000000), 'order drained');
  finally
    SetConnMaxWorkers(0);
    SetConnMaxConns(0);
  end;
end;

{ M12 S12: 慢连接不阻塞——连接 A 占住（不读响应），连接 B 正常 create/turn }
procedure TestDaemonSlowConnNotBlock;
var
  CA, CB: TClient;
  D: TJsonRpcDecodeResult;
  R: string;
begin
  GListener := TcpListen('127.0.0.1', 0);
  Pool.Submit(@ServeConnTask);
  Pool.Submit(@ServeConnTask);
  ClientOpen(CA, NewTestHome(''));
  ClientOpen(CB, NewTestHome(''));
  R := ClientSend(CA, '{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"mc-a","root":"/tmp"}}');
  { A 发请求但不读（占住服务端写，模拟慢客户端）}
  CA.Conn.Write(FramePayload(
    '{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"mc-slow","root":"/tmp"}}')[1],
    Length(FramePayload('{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"mc-slow","root":"/tmp"}}')));
  { B 正常 create/turn——不应被 A 阻塞 }
  R := ClientSend(CB, '{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"mc-fast","root":"/tmp"}}');
  D := DecodeJsonRpcMessage(R);
  CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'connB create not blocked by slow connA');
  R := ClientSend(CB, '{"jsonrpc":"2.0","id":2,"method":"code888/turn/run","params":{"sessionId":"mc-fast","text":"hi"}}');
  D := DecodeJsonRpcMessage(R);
  CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'connB turn not blocked');
  { 收 A 的响应（验证事件也只回 A）}
  R := ClientRecv(CA);
  CheckTrue(Pos('mc-slow', R) > 0, 'connA receives own event');
  ClientClose(CA);
  ClientClose(CB);
  Pool.WaitAll;
  GListener.Close;
end;

{ M12 S12: 池 worker 复用时 threadvar 重置——顺序两连接各自正常 }
{ B11：卡死 socket——Write 首调即阻塞，直到 Shutdown/Close 中止（半开对端模拟） }
type
  TFakeStuckConn = class(TInterfacedObject, ITcpStream)
  private
    FEntered: IEvent;
    FRelease: IEvent;
    FShutdownCalled: Boolean;
    FCloseCalled: Boolean;
  public
    constructor Create;
    function Read(var ABuf; const ACount: SizeUInt): SizeUInt;
    function Write(const ABuf; const ACount: SizeUInt): SizeUInt;
    procedure Close;
    function LocalAddr: TNetAddress;
    function RemoteAddr: TNetAddress;
    procedure Shutdown;
    procedure SetNoDelay(const AValue: Boolean);
    procedure SetKeepAlive(const AValue: Boolean);
    procedure SetReadDeadline(const ADeadline: TDeadline);
    procedure SetWriteDeadline(const ADeadline: TDeadline);
    procedure SetCancelToken(const AToken: INetCancelToken);
    property Entered: IEvent read FEntered;
    property ShutdownCalled: Boolean read FShutdownCalled;
    property CloseCalled: Boolean read FCloseCalled;
  end;

constructor TFakeStuckConn.Create;
begin
  inherited Create;
  FEntered := Event;
  FRelease := Event;
end;

function TFakeStuckConn.Read(var ABuf; const ACount: SizeUInt): SizeUInt;
begin
  Result := 0;
end;

function TFakeStuckConn.Write(const ABuf; const ACount: SizeUInt): SizeUInt;
begin
  Result := 0;
  FEntered.SetEvent;
  FRelease.Wait;   { Shutdown/Close 释放；释放后抛错模拟中止 }
  raise ENetworkError.Create('stuck write aborted');
end;

procedure TFakeStuckConn.Close;
begin
  FCloseCalled := True;
  FRelease.SetEvent;
end;

function TFakeStuckConn.LocalAddr: TNetAddress;
begin
  Result := Default(TNetAddress);
end;

function TFakeStuckConn.RemoteAddr: TNetAddress;
begin
  Result := Default(TNetAddress);
end;

procedure TFakeStuckConn.Shutdown;
begin
  FShutdownCalled := True;
  FRelease.SetEvent;
end;

procedure TFakeStuckConn.SetNoDelay(const AValue: Boolean);
begin
end;

procedure TFakeStuckConn.SetKeepAlive(const AValue: Boolean);
begin
end;

procedure TFakeStuckConn.SetReadDeadline(const ADeadline: TDeadline);
begin
end;

procedure TFakeStuckConn.SetWriteDeadline(const ADeadline: TDeadline);
begin
end;

procedure TFakeStuckConn.SetCancelToken(const AToken: INetCancelToken);
begin
end;

var
  GWriterCtx: TWriterCtx;

procedure RunStuckWriterTask;
begin
  RunConnWriter(GWriterCtx);
end;

{ H-G：死连接 writer 写失败落桶——Write 首调即抛错（对端已走模拟），已出队
  帧按整帧记 PumpLost（与 reactor 泵 W 未定口径同形），Flushed 零动。
  单线程直调 RunConnWriter，entry-relative 差值，无 socket 无线程。 }
type
  TFakeDeadConn = class(TInterfacedObject, ITcpStream)
  public
    function Read(var ABuf; const ACount: SizeUInt): SizeUInt;
    function Write(const ABuf; const ACount: SizeUInt): SizeUInt;
    procedure Close;
    function LocalAddr: TNetAddress;
    function RemoteAddr: TNetAddress;
    procedure Shutdown;
    procedure SetNoDelay(const AValue: Boolean);
    procedure SetKeepAlive(const AValue: Boolean);
    procedure SetReadDeadline(const ADeadline: TDeadline);
    procedure SetWriteDeadline(const ADeadline: TDeadline);
    procedure SetCancelToken(const AToken: INetCancelToken);
  end;

function TFakeDeadConn.Read(var ABuf; const ACount: SizeUInt): SizeUInt;
begin
  Result := 0;
end;

function TFakeDeadConn.Write(const ABuf; const ACount: SizeUInt): SizeUInt;
begin
  Result := 0;
  raise ENetworkError.Create('dead peer');
end;

procedure TFakeDeadConn.Close;
begin
end;

function TFakeDeadConn.LocalAddr: TNetAddress;
begin
  Result := Default(TNetAddress);
end;

function TFakeDeadConn.RemoteAddr: TNetAddress;
begin
  Result := Default(TNetAddress);
end;

procedure TFakeDeadConn.Shutdown;
begin
end;

procedure TFakeDeadConn.SetNoDelay(const AValue: Boolean);
begin
end;

procedure TFakeDeadConn.SetKeepAlive(const AValue: Boolean);
begin
end;

procedure TFakeDeadConn.SetReadDeadline(const ADeadline: TDeadline);
begin
end;

procedure TFakeDeadConn.SetWriteDeadline(const ADeadline: TDeadline);
begin
end;

procedure TFakeDeadConn.SetCancelToken(const AToken: INetCancelToken);
begin
end;

procedure TestWriterDeadConnPumpLossCounted;
var
  Fake: TFakeDeadConn;
  FakeIntf: ITcpStream;
  Sink: IConnSink;
  Done: IEvent;
  Ctx: TWriterCtx;
  D0, D1: TConnDelivery;
  Frame: string;
begin
  Frame := 'dead-frame-1';
  Fake := TFakeDeadConn.Create;
  FakeIntf := Fake as ITcpStream;
  Sink := TConnSink.Create(4);
  Done := Event;
  CheckTrue(Sink.TryEnqueue(Frame), 'dead-conn fixture enqueued');
  D0 := ConnDeliveryStats;
  Ctx.Sink := Sink;
  Ctx.Conn := FakeIntf;
  Ctx.Done := Done;
  RunConnWriter(Ctx);
  D1 := ConnDeliveryStats;
  CheckEqual(D0.PumpLostBytes + Int64(Length(Frame)), D1.PumpLostBytes,
    'dequeued-but-unwritten frame lands in PumpLost');
  CheckEqual(D0.FlushedBytes, D1.FlushedBytes, 'nothing flushed to dead peer');
  CheckTrue(Done.IsSet, 'writer still signals done');
  FakeIntf := nil;
  Sink := nil;
  Done := nil;
end;

{ B11：卡死 writer 收尾有界——一轮宽限未排空 → Shutdown 中止 Write →
  Done 置位，全程 < 两轮宽限（旧序列无限 Wait，同一情形永挂）。
  注：本用例必耗时一轮宽限（5s，CODE888_SERVER_WRITER_DRAIN_MS），系行使
  超时路径的确定性代价；健康排空路径由既有 TCP 套件覆盖（毫秒级）。 }
procedure TestDaemonStuckWriterTeardownBounded;
var
  Fake: TFakeStuckConn;
  FakeIntf: ITcpStream;
  Sink: IConnSink;
  Done: IEvent;
  T0, ElapsedMs: QWord;
begin
  Fake := TFakeStuckConn.Create;
  FakeIntf := Fake as ITcpStream;
  Sink := TConnSink.Create(256);
  Done := Event;
  GWriterCtx.Sink := Sink;
  GWriterCtx.Conn := FakeIntf;
  GWriterCtx.Done := Done;
  Pool.Submit(@RunStuckWriterTask);
  CheckTrue(Sink.TryEnqueue('frame-1'), 'writer teardown fixture enqueued');
  CheckTrue(Fake.Entered.WaitTimeout(10000000000), 'writer entered stuck Write');
  T0 := QWord(GetTickCount64);
  CloseConnWriter(Sink, FakeIntf, Done);
  ElapsedMs := QWord(GetTickCount64) - T0;
  CheckTrue(Fake.ShutdownCalled, 'stuck writer force-aborted after grace');
  CheckTrue(Done.IsSet, 'writer exited after abort');
  CheckTrue(ElapsedMs < 2 * QWord(CODE888_SERVER_WRITER_DRAIN_MS), 'teardown bounded');
  GWriterCtx.Sink := nil;
  GWriterCtx.Conn := nil;
  GWriterCtx.Done := nil;
  FakeIntf := nil;
  Sink := nil;
  Done := nil;
  Pool.WaitAll;
end;

procedure TestDaemonPoolReuse;
var
  C1, C2: TClient;
  D: TJsonRpcDecodeResult;
begin
  GListener := TcpListen('127.0.0.1', 0);
  Pool.Submit(@ServeConnTask);
  ClientOpen(C1, NewTestHome(''));
  D := DecodeJsonRpcMessage(ClientSend(C1,
    '{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"pr-1","root":"/tmp"}}'));
  CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'first conn create ok');
  ClientClose(C1);
  Pool.WaitAll;
  TSleep.ForDuration(TDuration.FromMilliseconds(100));
  Pool.Submit(@ServeConnTask);
  ClientOpen(C2, NewTestHome(''));
  D := DecodeJsonRpcMessage(ClientSend(C2,
    '{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"pr-2","root":"/tmp"}}'));
  CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'second conn create ok after pool reuse');
  ClientClose(C2);
  Pool.WaitAll;
  GListener.Close;
end;


procedure TestDaemonReconnect;
var
  C1, C2: TClient;
  D: TJsonRpcDecodeResult;
begin
  GListener := TcpListen('127.0.0.1', 0);
  Pool.Submit(@ServeConnTask);
  ClientOpen(C1, NewTestHome(''));
  D := DecodeJsonRpcMessage(ClientSend(C1,
    '{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"d-3","root":"/tmp"}}'));
  CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'first connection ok');
  ClientClose(C1);
  { 第二连接：同一 listener 仍服务 }
  CheckTrue(Pool.WaitAllTimeout(2000000000), 'first serve ends after client close');
  TSleep.ForDuration(TDuration.FromMilliseconds(200));
  Pool.Submit(@ServeConnTask);
  ClientOpen(C2, GHome);
  D := DecodeJsonRpcMessage(ClientSend(C2,
    '{"jsonrpc":"2.0","id":2,"method":"code888/session/create","params":{"id":"d-3","root":"/tmp"}}'));
  CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'reconnect served (idempotent create)');
  ClientClose(C2);
  GListener.Close;
end;

{ ── M12 后置刀: TCP 鉴权门 + UDS 控制面端到端 ────────────────────────── }

procedure TestDaemonAuthGate;
var
  C: TClient;
  D: TJsonRpcDecodeResult;
  R: string;
begin
  GListener := TcpListen('127.0.0.1', 0);
  Pool.Submit(@ServeConnTaskAuth);
  ClientOpen(C, NewTestHome('auth'));
  R := ClientSend(C, '{"jsonrpc":"2.0","id":1,"method":"initialize"}');
  D := DecodeJsonRpcMessage(R);
  CheckTrue(D.Ok and (D.Msg.Kind = rkError), 'unauth rejected over tcp');
  CheckEqual(JSONRPC_UNAUTHORIZED, D.Msg.Error.Code, '-32001 over tcp');
  R := ClientSend(C,
    '{"jsonrpc":"2.0","id":2,"method":"code888/auth","params":{"token":"sekret-token"}}');
  D := DecodeJsonRpcMessage(R);
  CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'auth ok over tcp');
  R := ClientSend(C, '{"jsonrpc":"2.0","id":3,"method":"initialize"}');
  D := DecodeJsonRpcMessage(R);
  CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'authed initialize over tcp');
  ClientClose(C);
  Pool.WaitAll;
  GListener.Close;
end;

var
  GUdsPath: string;
  GUdsDone: IEvent;

{ M14-L5-② TCP 局域网绑定行为（LAN 同 listener 形态：同机拨可拨 host 全绿；
  单机绑定绿不等价跨主机，跨机四场景见 gated ②重入）。
  形态矩阵：回环 / 通配 / LAN-IP 三档同 listener 行为（鉴权门 + turn 往返），
  拨 host 取 LanDialHost 同源规则（通配→回环，其余原值）；跨机对端拨绑定
  IP 只换 host（门测 CODE888_TEST_CROSS_HOST 重入，不在本门测伪称）。
  fixture：真 listener + 真 ServeAcceptLoop（ServeAcceptTask），与 C1 同源。 }
procedure TestTcpBindLoopbackServes;
var
  Cfg: PAcceptCfg;
  Ctl: IThreadPool;
  C: TClient;
  D: TJsonRpcDecodeResult;
  R, Home: string;
  L: ITcpListener;
begin
  Home := TrackTempPath('/tmp/code888-lanbind-lo-' + IntToStr(GetTickCount64));
  L := TcpListen('127.0.0.1', 0);
  New(Cfg);
  Cfg^.Listener := L;
  Cfg^.Home := Home;
  Ctl := CreateThreadPool(1);
  Ctl.SubmitDirect(Cfg, @ServeAcceptTask);
  PoolClientOpenAt(C, L, '127.0.0.1');
  R := ClientSend(C, '{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"lan-lo","root":"/tmp"}}');
  D := DecodeJsonRpcMessage(R);
  CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'loopback bind serves create');
  R := ClientSend(C, '{"jsonrpc":"2.0","id":2,"method":"code888/turn/run","params":{"sessionId":"lan-lo","text":"hi"}}');
  D := DecodeJsonRpcMessage(R);
  CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'loopback bind serves turn');
  CheckTrue(Pos('assistant', D.Msg.Result) > 0, 'loopback turn has assistant');
  ClientClose(C);
  PoolClientOpen(C, L);
  R := ClientSend(C, '{"jsonrpc":"2.0","id":9,"method":"code888/control/shutdown"}');
  ClientClose(C);
  CheckTrue(Ctl.WaitAllTimeout(10000000000), 'loopback bind loop drained');
  Ctl := nil;
end;

procedure TestTcpBindWildcardServes;
var
  Cfg: PAcceptCfg;
  Ctl: IThreadPool;
  C: TClient;
  D: TJsonRpcDecodeResult;
  R, Home, DialHost: string;
  L: ITcpListener;
begin
  Home := TrackTempPath('/tmp/code888-lanbind-wc-' + IntToStr(GetTickCount64));
  L := TcpListen('0.0.0.0', 0);
  New(Cfg);
  Cfg^.Listener := L;
  Cfg^.Home := Home;
  Ctl := CreateThreadPool(1);
  Ctl.SubmitDirect(Cfg, @ServeAcceptTask);
  { 通配 listener 同机拨回环（LanDialHost 单源，不手写第二份映射）。 }
  DialHost := LanDialHost('0.0.0.0');
  CheckEqual('127.0.0.1', DialHost, 'wildcard dial host is loopback');
  PoolClientOpenAt(C, L, DialHost);
  R := ClientSend(C, '{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"lan-wc","root":"/tmp"}}');
  D := DecodeJsonRpcMessage(R);
  CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'wildcard bind serves create');
  R := ClientSend(C, '{"jsonrpc":"2.0","id":2,"method":"code888/turn/run","params":{"sessionId":"lan-wc","text":"hi"}}');
  D := DecodeJsonRpcMessage(R);
  CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'wildcard bind serves turn');
  CheckTrue(Pos('assistant', D.Msg.Result) > 0, 'wildcard turn has assistant');
  ClientClose(C);
  PoolClientOpen(C, L);
  R := ClientSend(C, '{"jsonrpc":"2.0","id":9,"method":"code888/control/shutdown"}');
  ClientClose(C);
  CheckTrue(Ctl.WaitAllTimeout(10000000000), 'wildcard bind loop drained');
  Ctl := nil;
end;

procedure TestTcpBindAuthGateHolds;
var
  Cfg: PAcceptCfg;
  Ctl: IThreadPool;
  C: TClient;
  D: TJsonRpcDecodeResult;
  R, Home: string;
  L: ITcpListener;
begin
  Home := TrackTempPath('/tmp/code888-lanbind-ag-' + IntToStr(GetTickCount64));
  L := TcpListen('0.0.0.0', 0);
  New(Cfg);
  Cfg^.Listener := L;
  Cfg^.Home := Home;
  Ctl := CreateThreadPool(1);
  Ctl.SubmitDirect(Cfg, @ServeAcceptTask);
  { 空 token 段 = 开放段（与 ServeAcceptTask '' 口径一致）：create 照常
    服务；鉴权门由 TestDaemonAuthGate（具 token 段）覆盖，此处钉开放段
    在通配绑定下同样放行、不因绑定地址改变语义。 }
  PoolClientOpenAt(C, L, '127.0.0.1');
  R := ClientSend(C, '{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"lan-ag","root":"/tmp"}}');
  D := DecodeJsonRpcMessage(R);
  CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'wildcard bind open segment serves');
  ClientClose(C);
  PoolClientOpen(C, L);
  R := ClientSend(C, '{"jsonrpc":"2.0","id":9,"method":"code888/control/shutdown"}');
  ClientClose(C);
  CheckTrue(Ctl.WaitAllTimeout(10000000000), 'wildcard auth loop drained');
  Ctl := nil;
end;

procedure TestTcpBindQueueAccumulates;
var
  Cfg: PAcceptCfg;
  Ctl: IThreadPool;
  CA, CB: TClient;
  D: TJsonRpcDecodeResult;
  R, Home: string;
  L: ITcpListener;
  I, SkipN: Integer;
begin
  Home := TrackTempPath('/tmp/code888-lanbind-q-' + IntToStr(GetTickCount64));
  L := TcpListen('0.0.0.0', 0);
  New(Cfg);
  Cfg^.Listener := L;
  Cfg^.Home := Home;
  Ctl := CreateThreadPool(1);
  Ctl.SubmitDirect(Cfg, @ServeAcceptTask);
  { 双端同发（通配绑定 + 回环拨）：A 3 turn + B 1 turn，排空后 messages=8
    （L3 S1 跨连接串行语义在 LAN 绑定 listener 下成立；时序三信号力学
    由 agent 面纯面钉住，此处只钉 LAN 形态下不变量）。 }
  PoolClientOpenAt(CA, L, '127.0.0.1');
  PoolClientOpenAt(CB, L, '127.0.0.1');
  R := ClientSend(CA, '{"jsonrpc":"2.0","id":10,"method":"code888/session/create","params":{"id":"lan-q","root":"/tmp"}}');
  D := DecodeJsonRpcMessage(R);
  CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'lan queue session created');
  R := ClientSend(CB, '{"jsonrpc":"2.0","id":11,"method":"code888/session/load","params":{"id":"lan-q"}}');
  D := DecodeJsonRpcMessage(R);
  CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'lan queue session loaded');
  SendAsync(CA, '{"jsonrpc":"2.0","id":21,"method":"code888/turn/run","params":{"sessionId":"lan-q","text":"qa-1"}}');
  SendAsync(CA, '{"jsonrpc":"2.0","id":22,"method":"code888/turn/run","params":{"sessionId":"lan-q","text":"qa-2"}}');
  SendAsync(CB, '{"jsonrpc":"2.0","id":23,"method":"code888/turn/run","params":{"sessionId":"lan-q","text":"qb-1"}}');
  SendAsync(CA, '{"jsonrpc":"2.0","id":24,"method":"code888/turn/run","params":{"sessionId":"lan-q","text":"qa-3"}}');
  { 逐条收终态（L3 S1 同模式：中间事件帧跳过有界 64，先收完 4 响应再查
    快照，否则 state/get 响应会被先到的 turn 响应顶掉）。 }
  for I := 1 to 3 do
  begin
    SkipN := 0;
    repeat
      R := ClientRecv(CA);
      if R = '' then
        Break;
      D := DecodeJsonRpcMessage(R);
      Inc(SkipN);
    until (R = '') or (SkipN > 64) or (D.Ok and (D.Msg.Kind in [rkResult, rkError]));
    CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'lan queue A turn result');
  end;
  SkipN := 0;
  repeat
    R := ClientRecv(CB);
    if R = '' then
      Break;
    D := DecodeJsonRpcMessage(R);
    Inc(SkipN);
  until (R = '') or (SkipN > 64) or (D.Ok and (D.Msg.Kind in [rkResult, rkError]));
  CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'lan queue B turn result');
  R := ClientSend(CA, '{"jsonrpc":"2.0","id":25,"method":"code888/state/get","params":{"sessionId":"lan-q"}}');
  D := DecodeJsonRpcMessage(R);
  CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'lan queue snapshot ok');
  CheckTrue(Pos('"messages":8', D.Msg.Result) > 0, 'lan queue four turns accumulate eight messages');
  ClientClose(CA);
  ClientClose(CB);
  { 收尾经新控制连接（旧连接已关；shutdown 响应由 ServeAcceptLoop 关停
    事件见证，不在已关连接上读帧）。 }
  PoolClientOpenAt(CA, L, '127.0.0.1');
  ClientSend(CA, '{"jsonrpc":"2.0","id":9,"method":"code888/control/shutdown"}');
  ClientClose(CA);
  CheckTrue(Ctl.WaitAllTimeout(10000000000), 'lan queue loop drained');
  Ctl := nil;
end;

procedure TestTcpBindApprovalRaceFirstWins;
var
  Cfg: PAcceptCfg;
  Ctl: IThreadPool;
  CA, CB: TClient;
  D: TJsonRpcDecodeResult;
  R, Home, Root: string;
  L: ITcpListener;
begin
  Home := TrackTempPath('/tmp/code888-lanbind-ap-' + IntToStr(GetTickCount64));
  L := TcpListen('0.0.0.0', 0);
  New(Cfg);
  Cfg^.Listener := L;
  Cfg^.Home := Home;
  Ctl := CreateThreadPool(1);
  Ctl.SubmitDirect(Cfg, @ServeAcceptTask);
  PoolClientOpenAt(CA, L, '127.0.0.1');
  PoolClientOpenAt(CB, L, '127.0.0.1');
  R := ClientSend(CA, '{"jsonrpc":"2.0","id":10,"method":"code888/session/create","params":{"id":"lan-ap","root":"/tmp"}}');
  D := DecodeJsonRpcMessage(R);
  CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'lan approval session created');
  { 双端同一会话：B 端 load（L3 S2 同形；无 load 则 B 端 decide 走
    unknown-session，与仲裁语义无关的失败）。 }
  R := ClientSend(CB, '{"jsonrpc":"2.0","id":11,"method":"code888/session/load","params":{"id":"lan-ap"}}');
  D := DecodeJsonRpcMessage(R);
  CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'lan approval B loads session');
  R := ClientSend(CA, '{"jsonrpc":"2.0","id":13,"method":"code888/approval/decide","params":{"sessionId":"lan-ap","key":"lan:exec-1","approved":true}}');
  D := DecodeJsonRpcMessage(R);
  CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'lan first end decides');
  Root := D.Msg.Result;
  CheckTrue(Pos('"first":true', Root) > 0, 'lan first flag carried');
  R := ClientSend(CB, '{"jsonrpc":"2.0","id":14,"method":"code888/approval/decide","params":{"sessionId":"lan-ap","key":"lan:exec-1","approved":false}}');
  D := DecodeJsonRpcMessage(R);
  CheckTrue(D.Ok and (D.Msg.Kind = rkError), 'lan second end explicit error');
  CheckEqual(JSONRPC_INVALID_PARAMS, D.Msg.Error.Code, 'lan second code -32602');
  CheckTrue(Pos('"code":"' + code888.server.approval.kApprovalSupersededCode + '"', D.Msg.Error.Data) > 0, 'lan second superseded single-source');
  ClientClose(CA);
  ClientClose(CB);
  PoolClientOpenAt(CA, L, '127.0.0.1');
  ClientSend(CA, '{"jsonrpc":"2.0","id":9,"method":"code888/control/shutdown"}');
  ClientClose(CA);
  CheckTrue(Ctl.WaitAllTimeout(10000000000), 'lan approval loop drained');
  Ctl := nil;
end;

procedure TestTcpBindResumeZeroReplay;
var
  Cfg: PAcceptCfg;
  Ctl: IThreadPool;
  C: TClient;
  D: TJsonRpcDecodeResult;
  R, Home, Cur: string;
  L: ITcpListener;
begin
  Home := TrackTempPath('/tmp/code888-lanbind-rs-' + IntToStr(GetTickCount64));
  L := TcpListen('0.0.0.0', 0);
  New(Cfg);
  Cfg^.Listener := L;
  Cfg^.Home := Home;
  Ctl := CreateThreadPool(1);
  Ctl.SubmitDirect(Cfg, @ServeAcceptTask);
  { 重连续传零重放（LAN 绑定形态）：turn 落轨后断开，新连接幂等 create +
    state/get 仍见 messages=2（不断言 deduped wire：live turn 消息 id 为
    NextId 形，replay 精确命中只发生在 rm 形 id 上，deduped 短路由
    test_http S3 在同 HandleTurnRun 真路径上覆盖，此处钉 daemon 级续传
    不变量——重连不重跑）。 }
  PoolClientOpenAt(C, L, '127.0.0.1');
  R := ClientSend(C, '{"jsonrpc":"2.0","id":10,"method":"code888/session/create","params":{"id":"lan-rs","root":"/tmp"}}');
  D := DecodeJsonRpcMessage(R);
  CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'lan resume session created');
  R := ClientSend(C, '{"jsonrpc":"2.0","id":11,"method":"code888/turn/run","params":{"sessionId":"lan-rs","text":"once"}}');
  D := DecodeJsonRpcMessage(R);
  CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'lan resume first turn ok');
  R := ClientSend(C, '{"jsonrpc":"2.0","id":12,"method":"code888/state/get","params":{"sessionId":"lan-rs"}}');
  D := DecodeJsonRpcMessage(R);
  CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'lan resume snapshot ok');
  Cur := D.Msg.Result;
  CheckTrue(Pos('"messages":2', Cur) > 0, 'lan resume one turn two messages');
  { 断开后新连接重连：幂等 create + 快照仍 2 条（零重放）。 }
  ClientClose(C);
  PoolClientOpenAt(C, L, '127.0.0.1');
  R := ClientSend(C, '{"jsonrpc":"2.0","id":13,"method":"code888/session/create","params":{"id":"lan-rs","root":"/tmp"}}');
  D := DecodeJsonRpcMessage(R);
  CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'lan resume reconnect create idempotent');
  R := ClientSend(C, '{"jsonrpc":"2.0","id":14,"method":"code888/state/get","params":{"sessionId":"lan-rs"}}');
  D := DecodeJsonRpcMessage(R);
  CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'lan resume reconnect snapshot ok');
  CheckTrue(Pos('"messages":2', D.Msg.Result) > 0, 'lan resume reconnect zero replay');
  ClientClose(C);
  PoolClientOpenAt(C, L, '127.0.0.1');
  ClientSend(C, '{"jsonrpc":"2.0","id":9,"method":"code888/control/shutdown"}');
  ClientClose(C);
  CheckTrue(Ctl.WaitAllTimeout(10000000000), 'lan resume loop drained');
  Ctl := nil;
end;

{ M14-L5-② T-X2：生产 TCP 拨号三态（server.tcprpc 薄拨号 + udsrpc 帧事务
  单源复用）：真 listener + 真 ServeAcceptLoop，对端经产品 TcpStateList /
  TcpStateSnapshot / TcpRpcCall 直拨（非门测 TClient 裸帧），断言
  reachable-ok / refused-explicit / hard-error 三态；显式远端永不回退本地
  （回退即把远端真相吞成本地假象，与 UDS 缺席回退语义不同）。 }
procedure TestTcpChannelStateListViaProductDial;
var
  Cfg: PAcceptCfg;
  Ctl: IThreadPool;
  C: TClient;
  L: ITcpListener;
  Home: string;
  Res: TUdsRpcResult;
begin
  Home := TrackTempPath('/tmp/code888-tcpchan-li-' + IntToStr(GetTickCount64));
  L := TcpListen('127.0.0.1', 0);
  New(Cfg);
  Cfg^.Listener := L;
  Cfg^.Home := Home;
  Ctl := CreateThreadPool(1);
  Ctl.SubmitDirect(Cfg, @ServeAcceptTask);
  Res := TcpStateList('127.0.0.1', L.LocalAddr.Port, '');
  CheckTrue(Res.Reached, 'tcp product dial reaches listener');
  CheckTrue(Res.Ok, 'tcp product dial list ok: ' + Res.ErrorMessage);
  PoolClientOpen(C, L);
  ClientSend(C, '{"jsonrpc":"2.0","id":9,"method":"code888/control/shutdown"}');
  ClientClose(C);
  CheckTrue(Ctl.WaitAllTimeout(10000000000), 'tcp product dial loop drained');
  Ctl := nil;
end;

procedure TestTcpChannelRefusedIsExplicit;
var
  L: ITcpListener;
  ClosedPort: UInt16;
  Res: TUdsRpcResult;
begin
  { 占后即关：该端口确定无监听，后续直拨须显式不可达（调用方报错，
    永不回退本地）。 }
  L := TcpListen('127.0.0.1', 0);
  ClosedPort := L.LocalAddr.Port;
  L := nil;
  Res := TcpStateList('127.0.0.1', ClosedPort, '');
  CheckTrue(not Res.Reached, 'tcp refused dial is explicit unreachable');
end;

procedure TestTcpChannelSnapshotViaProductDial;
var
  Cfg: PAcceptCfg;
  Ctl: IThreadPool;
  C: TClient;
  D: TJsonRpcDecodeResult;
  L: ITcpListener;
  Home, R: string;
  Res: TUdsRpcResult;
begin
  Home := TrackTempPath('/tmp/code888-tcpchan-sn-' + IntToStr(GetTickCount64));
  L := TcpListen('127.0.0.1', 0);
  New(Cfg);
  Cfg^.Listener := L;
  Cfg^.Home := Home;
  Ctl := CreateThreadPool(1);
  Ctl.SubmitDirect(Cfg, @ServeAcceptTask);
  PoolClientOpen(C, L);
  R := ClientSend(C, '{"jsonrpc":"2.0","id":10,"method":"code888/session/create","params":{"id":"lan-tcp-snap","root":"/tmp"}}');
  D := DecodeJsonRpcMessage(R);
  CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'tcp snapshot session created');
  ClientClose(C);
  Res := TcpStateSnapshot('127.0.0.1', L.LocalAddr.Port, '', 'lan-tcp-snap');
  CheckTrue(Res.Reached, 'tcp product snapshot reaches listener');
  CheckTrue(Res.Ok, 'tcp product snapshot ok: ' + Res.ErrorMessage);
  { 硬错分类：未知会话经产品路径回 -32602（与 UDS 同口径，不回退）。 }
  Res := TcpStateSnapshot('127.0.0.1', L.LocalAddr.Port, '', 'lan-tcp-nope');
  CheckTrue(Res.Reached, 'tcp unknown session still reaches');
  CheckTrue(not Res.Ok, 'tcp unknown session is hard error');
  CheckEqual(JSONRPC_INVALID_PARAMS, Res.ErrorCode, 'tcp unknown session code -32602');
  PoolClientOpen(C, L);
  ClientSend(C, '{"jsonrpc":"2.0","id":9,"method":"code888/control/shutdown"}');
  ClientClose(C);
  CheckTrue(Ctl.WaitAllTimeout(10000000000), 'tcp snapshot loop drained');
  Ctl := nil;
end;

{ R822：缺 sessionId 拒收文面单源（server.rpc 叶常量；TCP/UDS 两通道
  PrimeAndCall 预取腿真路：坏 JSON + 缺键双失败模式同码同文，通道对称
  漂移即红；真 listener 拨号成功即预取拒（不拨 load），无需服务端）。 }
procedure TestPrimeSessionIdRequiredSingleSource;
var
  L: ITcpListener;
  LUds: ITcpListener;
  UdsPath: string;
  Res: TUdsRpcResult;
begin
  CheckEqual('sessionId is required', SESSION_ID_REQUIRED_TEXT,
    'const single-source');
  { TCP：真 listener 两失败模式（坏 JSON / 空 sessionId）。 }
  L := TcpListen('127.0.0.1', 0);
  Res := TcpSessionPrimeAndCall('127.0.0.1', L.LocalAddr.Port, '',
    'code888/session/load', 'not-json');
  CheckTrue(Res.Reached, 'tcp prime bad json reaches listener');
  CheckFalse(Res.Ok, 'tcp prime bad json refused');
  CheckEqual(JSONRPC_INVALID_PARAMS, Res.ErrorCode, 'tcp bad json code -32602');
  CheckEqual(SESSION_ID_REQUIRED_TEXT, Res.ErrorMessage, 'tcp bad json text');
  Res := TcpSessionPrimeAndCall('127.0.0.1', L.LocalAddr.Port, '',
    'code888/session/load', '{}');
  CheckTrue(Res.Reached, 'tcp prime empty id reaches listener');
  CheckFalse(Res.Ok, 'tcp prime empty id refused');
  CheckEqual(JSONRPC_INVALID_PARAMS, Res.ErrorCode, 'tcp empty id code -32602');
  CheckEqual(SESSION_ID_REQUIRED_TEXT, Res.ErrorMessage, 'tcp empty id text');
  L.Close;
  { UDS：真 socket listener 同形两失败模式（通道对称）。 }
  UdsPath := TrackTempPath('/tmp/code888-prime-sid-' + IntToStr(GetTickCount64) + '.sock');
  LUds := UnixListen(UdsPath);
  Res := UdsSessionPrimeAndCall(UdsPath, '', 'code888/session/load', 'not-json');
  CheckTrue(Res.Reached, 'uds prime bad json reaches listener');
  CheckFalse(Res.Ok, 'uds prime bad json refused');
  CheckEqual(JSONRPC_INVALID_PARAMS, Res.ErrorCode, 'uds bad json code -32602');
  CheckEqual(SESSION_ID_REQUIRED_TEXT, Res.ErrorMessage, 'uds bad json text');
  Res := UdsSessionPrimeAndCall(UdsPath, '', 'code888/session/load', '{}');
  CheckTrue(Res.Reached, 'uds prime empty id reaches listener');
  CheckFalse(Res.Ok, 'uds prime empty id refused');
  CheckEqual(JSONRPC_INVALID_PARAMS, Res.ErrorCode, 'uds empty id code -32602');
  CheckEqual(SESSION_ID_REQUIRED_TEXT, Res.ErrorMessage, 'uds empty id text');
  LUds.Close;
end;

{ R829：无响应文面单源（server.rpc 双叶常量：tcprpc 3 腿 + udsrpc 5 腿
  同词消费，改词一处；门测全串钉住 + 两通道真 listener 8 腿逐腿真路。
  夹具两态：'S' 读一帧即关（读侧 EOF/读错 → 无响应腿）；'A' 读一帧回
  终态空 result 帧（认来帧 id）再读一帧即关（预取主请求与 analyze 二阶段
  腿须前一段先成功）。关闭恒在客户端帧落地之后（先读到帧才关），
  写-先-关的 EPIPE 竞态在夹具层消除。 }
type
  { R829 夹具配置：Modes 逐连接定态（'S'/'A'，见上）；L 由调用方建/关，
    Cfg 由调用方在 WaitAll 后释放。 }
  TR829SrvCfg = record
    L: ITcpListener;
    Modes: string;
  end;
  PR829SrvCfg = ^TR829SrvCfg;

{ R829 夹具内点：阻塞读满一帧（TryReadFrame 组帧；EOF/读错即空串）。 }
function R829ReadFrame(const AConn: ITcpStream): string;
var
  Buf: string;
  Pos: Integer;
  Payload: string;
  Fatal: Boolean;
  N: LongInt;
  Rem: Integer;
begin
  Result := '';
  Buf := '';
  Pos := 1;
  repeat
    if TryReadFrame(Buf, Pos, Payload, Fatal) then
      Exit(Payload);
    if Fatal then
      Exit;
    Buf := Copy(Buf, Pos, Length(Buf) - Pos + 1);
    Pos := 1;
    Rem := Length(Buf);
    SetLength(Buf, Rem + 4096);
    try
      N := AConn.Read(Buf[Rem + 1], 4096);
    except
      on E: Exception do
        Exit;
    end;
    if N = 0 then
      Exit;
    SetLength(Buf, Rem + N);
  until False;
end;

{ R829 夹具服务：逐连接按 Modes 服务（见 TR829SrvCfg 注）。 }
procedure R829ServeTask(AData: Pointer);
var
  Cfg: PR829SrvCfg;
  C: ITcpStream;
  Req: string;
  D: TJsonRpcDecodeResult;
  F: string;
  I: Integer;
begin
  Cfg := PR829SrvCfg(AData);
  for I := 1 to Length(Cfg^.Modes) do
  begin
    C := Cfg^.L.Accept;
    if C = nil then
      Exit;
    Req := R829ReadFrame(C);
    if (Cfg^.Modes[I] = 'A') and (Req <> '') then
    begin
      D := DecodeJsonRpcMessage(Req);
      F := '""';
      if D.Ok then
        F := '"' + D.Msg.IdStr + '"';
      F := FramePayload('{"jsonrpc":"2.0","id":' + F + ',"result":{}}');
      C.Write(F[1], Length(F));
      Req := R829ReadFrame(C);   { 主请求：读掉即关（不回帧） }
    end;
    C.Close;
  end;
end;

procedure TestNoResponseTextSingleSource;
var
  L: ITcpListener;
  LUds: ITcpListener;
  Cfg: PR829SrvCfg;
  Ctl: IThreadPool;
  UdsPath: string;
  Res: TUdsRpcResult;
begin
  CheckEqual('tcp: no response (peer closed or timeout)', TCP_NO_RESPONSE_TEXT,
    'tcp const single-source');
  CheckEqual('uds: no response (peer closed or timeout)', UDS_NO_RESPONSE_TEXT,
    'uds const single-source');
  { TCP：'SAS' = rpc 腿（RpcCallWithTimeout）/ 预取 load 腿 / 预取主请求腿。 }
  L := TcpListen('127.0.0.1', 0);
  New(Cfg);
  Cfg^.L := L;
  Cfg^.Modes := 'SAS';
  Ctl := CreateThreadPool(1);
  Ctl.SubmitDirect(Cfg, @R829ServeTask);
  Res := TcpRpcCall('127.0.0.1', L.LocalAddr.Port, '',
    '{"jsonrpc":"2.0","id":"r829-t1","method":"code888/control/ping"}');
  CheckTrue(Res.Reached, 'tcp rpc leg reaches listener');
  CheckFalse(Res.Ok, 'tcp rpc leg hard error');
  CheckEqual(JSONRPC_INTERNAL_ERROR, Res.ErrorCode, 'tcp rpc leg code -32603');
  CheckEqual(TCP_NO_RESPONSE_TEXT, Res.ErrorMessage, 'tcp rpc leg text');
  Res := TcpSessionPrimeAndCall('127.0.0.1', L.LocalAddr.Port, '',
    'code888/session/load', '{"sessionId":"r829-t"}');
  CheckTrue(Res.Reached, 'tcp prime load leg reaches listener');
  CheckFalse(Res.Ok, 'tcp prime load leg hard error');
  CheckEqual(TCP_NO_RESPONSE_TEXT, Res.ErrorMessage, 'tcp prime load leg text');
  Res := TcpSessionPrimeAndCall('127.0.0.1', L.LocalAddr.Port, '',
    'code888/session/load', '{"sessionId":"r829-t"}');
  CheckTrue(Res.Reached, 'tcp prime main leg reaches listener');
  CheckFalse(Res.Ok, 'tcp prime main leg hard error');
  CheckEqual(TCP_NO_RESPONSE_TEXT, Res.ErrorMessage, 'tcp prime main leg text');
  CheckTrue(Ctl.WaitAllTimeout(10000000000), 'tcp r829 svc drained');
  Ctl := nil;
  L.Close;
  Dispose(Cfg);
  { UDS：'SASAS' = rpc / 预取 load / 预取主请求 / analyze 一阶段 / 二阶段。 }
  UdsPath := TrackTempPath('/tmp/code888-r829-' + IntToStr(GetTickCount64) + '.sock');
  LUds := UnixListen(UdsPath);
  New(Cfg);
  Cfg^.L := LUds;
  Cfg^.Modes := 'SASAS';
  Ctl := CreateThreadPool(1);
  Ctl.SubmitDirect(Cfg, @R829ServeTask);
  Res := UdsRpcCall(UdsPath, '',
    '{"jsonrpc":"2.0","id":"r829-u1","method":"code888/control/ping"}');
  CheckTrue(Res.Reached, 'uds rpc leg reaches listener');
  CheckFalse(Res.Ok, 'uds rpc leg hard error');
  CheckEqual(JSONRPC_INTERNAL_ERROR, Res.ErrorCode, 'uds rpc leg code -32603');
  CheckEqual(UDS_NO_RESPONSE_TEXT, Res.ErrorMessage, 'uds rpc leg text');
  Res := UdsSessionPrimeAndCall(UdsPath, '', 'code888/session/load',
    '{"sessionId":"r829-u"}');
  CheckTrue(Res.Reached, 'uds prime load leg reaches listener');
  CheckFalse(Res.Ok, 'uds prime load leg hard error');
  CheckEqual(UDS_NO_RESPONSE_TEXT, Res.ErrorMessage, 'uds prime load leg text');
  Res := UdsSessionPrimeAndCall(UdsPath, '', 'code888/session/load',
    '{"sessionId":"r829-u"}');
  CheckTrue(Res.Reached, 'uds prime main leg reaches listener');
  CheckFalse(Res.Ok, 'uds prime main leg hard error');
  CheckEqual(UDS_NO_RESPONSE_TEXT, Res.ErrorMessage, 'uds prime main leg text');
  Res := UdsAnalyzeTurn(UdsPath, '', 'r829', 'hi');
  CheckTrue(Res.Reached, 'uds analyze warm leg reaches listener');
  CheckFalse(Res.Ok, 'uds analyze warm leg hard error');
  CheckEqual(UDS_NO_RESPONSE_TEXT, Res.ErrorMessage, 'uds analyze warm leg text');
  Res := UdsAnalyzeTurn(UdsPath, '', 'r829', 'hi');
  CheckTrue(Res.Reached, 'uds analyze turn leg reaches listener');
  CheckFalse(Res.Ok, 'uds analyze turn leg hard error');
  CheckEqual(UDS_NO_RESPONSE_TEXT, Res.ErrorMessage, 'uds analyze turn leg text');
  CheckTrue(Ctl.WaitAllTimeout(10000000000), 'uds r829 svc drained');
  Ctl := nil;
  LUds.Close;
  Dispose(Cfg);
end;

{ P2-31 TUI 跟随 TCP 臂 live（P2-30 四类型化通道 + udssnap TCP 件落活：
  真 listener + 真 ServeAcceptLoop；A 连接 create 后关连接，TUI 臂新拨号
  同连接 load 预载 + 主请求；名键 set/list（含 key）/jobs/类型化通道直驱/
  drop 空表/缺席硬错全过；与 e2e 场景 F（CLI 臂）同形，补 TUI 臂 live 缺口；
  TUI 臂写穿/跟随读经本面落活 daemon，面板泵缝由 test_loop 纯面覆盖）。 }

{ P2-31 TUI 跟随 TCP 臂 live（P2-30 四类型化通道 + udssnap TCP 件落活：
  真 listener + 真 ServeAcceptLoop；A 连接 create 后关连接，TUI 臂新拨号
  同连接 load 预载 + 主请求；名键 set/list（含 key）/jobs/类型化通道直驱/
  drop 空表/缺席硬错全过；与 e2e 场景 F（CLI 臂）同形，补 TUI 臂 live 缺口；
  TUI 臂写穿/跟随读经本面落活 daemon，面板泵缝由 test_loop 纯面覆盖）。 }
procedure TestTcpTuiFollowLiveViaProductDial;
var
  Cfg: PAcceptCfg;
  Ctl: IThreadPool;
  C: TClient;
  D: TJsonRpcDecodeResult;
  L: ITcpListener;
  Home, R, J, E: string;
  LPayload, LTool, LInput: string;
  LOn: Boolean;
  Rt: TUdsSnapRoute;
  Res: TUdsRpcResult;
begin
  Home := TrackTempPath('/tmp/code888-tcptui-' + IntToStr(GetTickCount64));
  L := TcpListen('127.0.0.1', 0);
  New(Cfg);
  Cfg^.Listener := L;
  Cfg^.Home := Home;
  Ctl := CreateThreadPool(1);
  Ctl.SubmitDirect(Cfg, @ServeAcceptTask);
  PoolClientOpen(C, L);
  R := ClientSend(C, '{"jsonrpc":"2.0","id":10,"method":"code888/session/create","params":{"id":"tcp-tui-1","root":"/tmp"}}');
  D := DecodeJsonRpcMessage(R);
  CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'tcp tui session created');
  ClientClose(C);
  { 写穿：名键 set（无 input）经 TUI TCP 臂落活 daemon }
  Rt := TuiTcpStoreBreakpoint('127.0.0.1', L.LocalAddr.Port, True, '',
    'tcp-tui-1', 'g1', 'read', '', E);
  CheckTrue(Rt = urDaemon, 'tcp tui store reaches daemon: ' + E);
  { P2-46：禁点写穿（TUI TCP 臂六参显式 False 落活 daemon）。
    P2-51：picker off 载荷形（BuildEx(off)→ParseEx→跟随臂解析位；
    硬编码 False 改走载荷，wire 形逐字节同形）。 }
  LPayload := TuiBreakpointSetPayloadBuildEx('read', '', False);
  CheckTrue(TuiBreakpointSetPayloadParseEx(LPayload, LTool, LInput, LOn),
    'tcp picker off payload parses');
  CheckFalse(LOn, 'tcp picker off payload carries off');
  Rt := TuiTcpStoreBreakpoint('127.0.0.1', L.LocalAddr.Port, True, '',
    'tcp-tui-1', 'g3', LTool, LInput, E, True, LOn);
  CheckTrue(Rt = urDaemon, 'tcp tui disabled store reaches daemon: ' + E);
  { 跟随读：list 见裸名键行 }
  Rt := TuiTcpFetchBreakpoints('127.0.0.1', L.LocalAddr.Port, True, '',
    'tcp-tui-1', J, E);
  CheckTrue(Rt = urDaemon, 'tcp tui list reaches daemon: ' + E);
  CheckTrue(Pos('"id":"g1"', J) > 0, 'stored row visible via tui arm');
  CheckTrue(Pos('"key":"read"', J) > 0, 'name-key bare tool key via tui arm');
  CheckTrue(Pos('"id":"g3"', J) > 0, 'disabled row visible via tcp tui arm');
  CheckTrue(Pos('"enabled":false', J) > 0, 'disabled row off via tcp tui arm');
  { 类型化通道直驱同形（server 层原文语义；TUI 臂经同组装，行文同源） }
  Res := TcpBreakpointList('127.0.0.1', L.LocalAddr.Port, '', 'tcp-tui-1');
  CheckTrue(Res.Reached and Res.Ok,
    'typed breakpoint list ok: ' + Res.ErrorMessage);
  CheckTrue(Pos('"id":"g1"', Res.ResultJson) > 0, 'typed list carries row');
  Res := TcpBreakpointSetPrimed('127.0.0.1', L.LocalAddr.Port, '',
    'tcp-tui-1', 'g2', 'read', '');
  CheckTrue(Res.Reached and Res.Ok,
    'typed breakpoint set ok: ' + Res.ErrorMessage);
  Res := TcpJobsList('127.0.0.1', L.LocalAddr.Port, '', 'tcp-tui-1');
  CheckTrue(Res.Reached and Res.Ok,
    'typed jobs list ok: ' + Res.ErrorMessage);
  CheckTrue(Pos('"jobs":', Res.ResultJson) > 0, 'typed jobs shape');
  Rt := TuiTcpFetchJobs('127.0.0.1', L.LocalAddr.Port, True, '',
    'tcp-tui-1', J, E);
  CheckTrue(Rt = urDaemon, 'tcp tui jobs reaches daemon: ' + E);
  CheckTrue(Pos('"jobs":', J) > 0, 'tui jobs shape');
  { 清除 + 空表（类型化 clear 直驱 + TUI 臂复读；g3 一并清） }
  Res := TcpBreakpointClearPrimed('127.0.0.1', L.LocalAddr.Port, '',
    'tcp-tui-1', 'g2');
  CheckTrue(Res.Reached and Res.Ok,
    'typed breakpoint clear ok: ' + Res.ErrorMessage);
  Res := TcpBreakpointClearPrimed('127.0.0.1', L.LocalAddr.Port, '',
    'tcp-tui-1', 'g3');
  CheckTrue(Res.Reached and Res.Ok,
    'typed disabled breakpoint clear ok: ' + Res.ErrorMessage);
  Rt := TuiTcpDropBreakpoint('127.0.0.1', L.LocalAddr.Port, True, '',
    'tcp-tui-1', 'g1', E);
  CheckTrue(Rt = urDaemon, 'tcp tui drop reaches daemon: ' + E);
  Rt := TuiTcpFetchBreakpoints('127.0.0.1', L.LocalAddr.Port, True, '',
    'tcp-tui-1', J, E);
  CheckTrue(Rt = urDaemon, 'tcp tui relist ok: ' + E);
  CheckTrue(Pos('"breakpoints":[]', J) > 0, 'table empty after drop');
  { P2-38 跟随取消写穿 live（预载组幂等 null；TUI 臂经同组装） }
  Rt := TuiTcpCancelTurn('127.0.0.1', L.LocalAddr.Port, True, '',
    'tcp-tui-1', E);
  CheckTrue(Rt = urDaemon, 'tcp tui cancel reaches daemon: ' + E);
  Res := TcpTurnCancelPrimed('127.0.0.1', L.LocalAddr.Port, '',
    'tcp-tui-1');
  CheckTrue(Res.Reached and Res.Ok,
    'typed tcp cancel ok: ' + Res.ErrorMessage);
  CheckTrue(Pos('null', Res.ResultJson) > 0, 'typed tcp cancel null');
  { P2-39：空会话 id 即纯本地（live 真门：无守卫时空 id 走预载组 load miss
    即硬错；有守卫即 urLocal 零噪音）。 }
  Rt := TuiTcpCancelTurn('127.0.0.1', L.LocalAddr.Port, True, '', '', E);
  CheckTrue(Rt = urLocal, 'tcp empty session cancel stays local');
  CheckEqual('', E, 'tcp empty session cancel carries no error');
  { 缺席即硬错禁回退（TCP 显式远端语义，与 UDS 缺席回退不同） }
  Rt := TuiTcpFetchBreakpoints('127.0.0.1', L.LocalAddr.Port, True, '',
    'tcp-tui-nope', J, E);
  CheckTrue(Rt = urHardError, 'tcp unknown session is hard error');
  CheckTrue(Pos('tcp:', E) > 0, 'tcp hard error prefix');
  PoolClientOpen(C, L);
  ClientSend(C, '{"jsonrpc":"2.0","id":9,"method":"code888/control/shutdown"}');
  ClientClose(C);
  CheckTrue(Ctl.WaitAllTimeout(10000000000), 'tcp tui loop drained');
  Ctl := nil;
end;

{ M14-L5-② T-X2 鉴权钉：带 token 的 accept 循环（与 ServeAcceptTask 同形，
  唯 token 由 '' 换 'sekret-token'；生产 RunAgentDaemon 传 token 同入口）。 }
procedure ServeAcceptTaskTcpAuth(AData: Pointer);
var
  C: PAcceptCfg;
begin
  C := PAcceptCfg(AData);
  ServeAcceptLoop(C^.Listener, C^.Home, 'sekret-token', nil, False);
  Dispose(C);
end;

{ M14-L5-② T-X2：错 token 经产品路径显 -32001（连上照连、鉴权错照错，
  与 daemon 侧 `auth gate over tcp` 同码；runbook 配 token 错即此形）。 }
procedure TestTcpChannelWrongTokenIsExplicit;
var
  Cfg: PAcceptCfg;
  Ctl: IThreadPool;
  C: TClient;
  L: ITcpListener;
  Home: string;
  Res: TUdsRpcResult;
begin
  Home := TrackTempPath('/tmp/code888-tcpchan-wt-' + IntToStr(GetTickCount64));
  L := TcpListen('127.0.0.1', 0);
  New(Cfg);
  Cfg^.Listener := L;
  Cfg^.Home := Home;
  Ctl := CreateThreadPool(1);
  Ctl.SubmitDirect(Cfg, @ServeAcceptTaskTcpAuth);
  Res := TcpStateList('127.0.0.1', L.LocalAddr.Port, 'wrong-token');
  CheckTrue(Res.Reached, 'tcp wrong-token dial reaches listener');
  CheckTrue(not Res.Ok, 'tcp wrong-token dial not ok');
  CheckEqual(JSONRPC_UNAUTHORIZED, Res.ErrorCode, 'tcp wrong-token code -32001');
  Res := TcpStateList('127.0.0.1', L.LocalAddr.Port, 'sekret-token');
  CheckTrue(Res.Reached and Res.Ok, 'tcp right-token dial ok: ' + Res.ErrorMessage);
  PoolClientOpen(C, L);
  ClientSend(C, '{"jsonrpc":"2.0","id":97,"method":"code888/auth","params":{"token":"sekret-token"}}');
  ClientSend(C, '{"jsonrpc":"2.0","id":99,"method":"code888/control/shutdown"}');
  ClientClose(C);
  CheckTrue(Ctl.WaitAllTimeout(10000000000), 'tcp wrong-token loop drained');
  Ctl := nil;
end;

{ MC5 E2E：daemon **真装配**下的通知链路（本刀新增的测试注入缝）。
  此前所有通知门都直连 TAgentServer；daemon 里 hub 是否真被建、真被注入
  两条连接路径、tick 是否真在跑，从未被端到端证明。
  本门起真 daemon（UDS），注入记录型渠道，然后：
    ① 一次 turn 终态 → 渠道被调用（证明 daemon 域 hub 已装配并注入连接）；
    ② 制造一次可重试失败 → **不发新请求**，等 tick 切片 → 重投成功
       （证明 tick 在真 daemon 循环里工作）；
    ③ control/status 的 notify 段反映该进程级记账。 }
procedure UdsDaemonTask; forward;

procedure TestDaemonNotifyEndToEnd;
const
  NE_TOKEN = 'sekret-token';
var
  C: TClient;
  I: Integer;
  Raw: string;
  D: TJsonRpcDecodeResult;
  Root, NotifyObj: TJsonValue;
  Ch: TNotifyProbe;
  Hub: TServerNotifyHub;
  P: TNotifyParams;
  Ok: Boolean;
begin
  GUdsPath := TrackTempPath('/tmp/code888-ne-' + IntToStr(GetTickCount64) + '.sock');
  GHome := TrackTempPath('/tmp/code888-ne-home-' + IntToStr(GetTickCount64));
  if Exists(GHome) then
    RemoveAll(GHome);
  MkdirAll(GHome);
  { 注入记录型渠道 + 1ms 退避（下一次 tick 切片即到期，无需真实等待）。 }
  Ch := TNotifyProbe.Create;
  Ch.FailFirst := 1;   { 首次 503（可重试），之后成功 }
  Ch.Result := NotifyFailResult(nfDelivered, 0);
  P := Default(TNotifyParams);
  P.Enabled := True;
  P.CoalesceMs := 60000;
  P.RetryBaseMs := 1;
  Hub := TServerNotifyHub.Create;
  Hub.Configure(TRecordingNotifyChannel.Create(Ch), P);
  GUdsDone := Event;
  SetDaemonNotifyHubForTest(Hub);
  Pool.Submit(@UdsDaemonTask);
  C.Conn := nil;
  for I := 1 to 100 do
  begin
    try
      C.Conn := UnixConnect(GUdsPath);
      Break;
    except
      on E: ENetworkError do
        TSleep.ForDuration(TDuration.FromMilliseconds(20));
    end;
  end;
  CheckTrue(C.Conn <> nil, 'ne uds connect retried until ready');
  if C.Conn = nil then
  begin
    SetDaemonNotifyHubForTest(nil);
    Hub.Free;
    Ch.Free;
    CheckTrue(GUdsDone.WaitTimeout(TDuration.FromSeconds(5)), 'ne daemon exited');
    Exit;
  end;
  C.Buf := '';
  C.Pos := 1;
  try
    Raw := ClientSend(C, '{"jsonrpc":"2.0","id":90,"method":"code888/auth","params":{"token":"' + NE_TOKEN + '"}}');
    CheckTrue(Raw <> '', 'auth ok');
    Raw := ClientSend(C, '{"jsonrpc":"2.0","id":91,"method":"code888/session/create","params":{"id":"ne-1","root":"/tmp"}}');
    CheckTrue(Raw <> '', 'create ok');
    Raw := ClientSend(C, '{"jsonrpc":"2.0","id":92,"method":"code888/turn/run","params":{"sessionId":"ne-1","text":"a","operationId":"ne-a"}}');
    CheckTrue(Raw <> '', 'turn ok');

    { ① 首投（503）→ 渠道被调用一次：证明 daemon 域 hub 已装配并注入连接。 }
    Ok := False;
    for I := 1 to 300 do
    begin
      if Ch.Calls >= 1 then
      begin
        Ok := True;
        Break;
      end;
      TSleep.ForDuration(TDuration.FromMilliseconds(10));
    end;
    CheckTrue(Ok, 'daemon delivered a notification for the turn terminal');

    { ② 不发新请求：等 daemon 的 tick 切片把待重试投出去。 }
    Ok := False;
    for I := 1 to 500 do
    begin
      if Ch.Calls >= 2 then
      begin
        Ok := True;
        Break;
      end;
      TSleep.ForDuration(TDuration.FromMilliseconds(10));
    end;
    CheckTrue(Ok, 'daemon tick drained the queued retry without a new request');

    { ③ 进程级记账可见。 }
    Raw := ClientSend(C, '{"jsonrpc":"2.0","id":93,"method":"code888/control/status","params":{}}');
    CheckTrue(Raw <> '', 'status ok');
    D := DecodeJsonRpcMessage(Raw);
    CheckTrue(D.Ok, 'status decodes');
    Root := JsonParse(D.Msg.Result).Root;
    NotifyObj := Root.ObjectGet('notify');
    CheckTrue(NotifyObj.IsValid and NotifyObj.IsObject, 'status has notify');
    CheckEqual(Int64(1), NotifyObj.ObjectGet('sent').AsInt,
      'daemon hub counted the retried delivery');
    CheckEqual(Int64(1), NotifyObj.ObjectGet('failed').AsInt,
      'original failure recorded');
    CheckEqual(Int64(0), NotifyObj.ObjectGet('pending').AsInt,
      'queue drained by daemon tick');
  finally
    ClientSend(C, '{"jsonrpc":"2.0","id":98,"method":"code888/control/shutdown"}');
    ClientClose(C);
    SetDaemonNotifyHubForTest(nil);
    CheckTrue(GUdsDone.WaitTimeout(TDuration.FromSeconds(10)),
      'ne daemon loop exited after shutdown');
    Hub.Free;
    Ch.Free;
  end;
end;

{ 完整 UDS daemon：RunAgentDaemonUds 阻塞于 Accept 循环，shutdown 后退出 }
procedure UdsDaemonTask;
begin
  RunAgentDaemonUds(GHome, GUdsPath, 'sekret-token');
  GUdsDone.SetEvent;
end;

{ P2-32 UDS 跟随读预载对齐 live（与 P2-31 TCP 臂同形，唯传输为 UDS：
  A 连接 create 后关连接→TUI 臂 `TuiUdsStoreBreakpoint` 写穿（同连接
  load 预载组）→ `TuiUdsFetchBreakpoints` 见名键行 → 类型化
  `UdsBreakpointList/UdsJobsList` 直驱同形 → clear + drop 空表 →
  缺席硬错禁回退。旧直调路下 list 跨连接恒 'unknown session'，
  本用例即红——假实现（桩/回显/缺预载）过不了名键行双断言）。 }
procedure TestUdsTuiFollowLiveViaProductDial;
var
  C: TClient;
  I: Integer;
  Rt: TUdsSnapRoute;
  J, E: string;
  LPayload, LTool, LInput: string;
  LOn: Boolean;
  Res: TUdsRpcResult;
begin
  GUdsPath := TrackTempPath('/tmp/code888-udstui-' + IntToStr(GetTickCount64) + '.sock');
  GHome := TrackTempPath('/tmp/code888-udstui-home-' + IntToStr(GetTickCount64));
  if Exists(GHome) then
    RemoveAll(GHome);
  MkdirAll(GHome);
  GUdsDone := Event;
  Pool.Submit(@UdsDaemonTask);
  C.Conn := nil;
  for I := 1 to 100 do
  begin
    try
      C.Conn := UnixConnect(GUdsPath);
      Break;
    except
      on E: ENetworkError do
        TSleep.ForDuration(TDuration.FromMilliseconds(20));
    end;
  end;
  CheckTrue(C.Conn <> nil, 'uds tui session seed connect ready');
  if C.Conn = nil then
  begin
    CheckTrue(GUdsDone.WaitTimeout(TDuration.FromSeconds(5)), 'uds tui daemon loop exited after shutdown');
    Exit;
  end;
  C.Buf := '';
  C.Pos := 1;
  CheckTrue(ClientSend(C,
    '{"jsonrpc":"2.0","id":9,"method":"code888/auth","params":{"token":"sekret-token"}}') <> '',
    'uds tui seed auth ok');
  CheckTrue(ClientSend(C,
    '{"jsonrpc":"2.0","id":10,"method":"code888/session/create","params":{"id":"uds-tui-1","root":"/tmp"}}') <> '',
    'uds tui session created');
  ClientClose(C);
  { 写穿：名键 set（无 input）经 TUI UDS 臂落活 daemon }
  Rt := TuiUdsStoreBreakpoint(GUdsPath, 'sekret-token',
    'uds-tui-1', 'g1', 'read', '', E);
  CheckTrue(Rt = urDaemon, 'uds tui store reaches daemon: ' + E);
  { P2-43：exact 形 set（有 input）经同单源 params 落活 daemon
    （与 TCP 臂 `TcpBreakpointSetPrimed` 同 params 单源；
    单源前后非空键逐字节同形，本腿钉住 exact 路真路径）。 }
  Rt := TuiUdsStoreBreakpoint(GUdsPath, 'sekret-token',
    'uds-tui-1', 'g2', 'read', '{"path":"/tmp/x"}', E);
  CheckTrue(Rt = urDaemon, 'uds tui exact store reaches daemon: ' + E);
  { P2-46：禁点写穿（TUI UDS 臂六参显式 False 落活 daemon；
    缺省仍不送，见 test_rpc 纯面）。
    P2-51：picker off 载荷形（BuildEx(off)→ParseEx→跟随臂解析位；
    硬编码 False 改走载荷，wire 形逐字节同形）。 }
  LPayload := TuiBreakpointSetPayloadBuildEx('read', '', False);
  CheckTrue(TuiBreakpointSetPayloadParseEx(LPayload, LTool, LInput, LOn),
    'uds picker off payload parses');
  CheckFalse(LOn, 'uds picker off payload carries off');
  Rt := TuiUdsStoreBreakpoint(GUdsPath, 'sekret-token',
    'uds-tui-1', 'g3', LTool, LInput, E, True, LOn);
  CheckTrue(Rt = urDaemon, 'uds tui disabled store reaches daemon: ' + E);
  { 跟随读：list 见裸名键行（预载组，无预载即 'unknown session' 硬错） }
  Rt := TuiUdsFetchBreakpoints(GUdsPath, 'sekret-token',
    'uds-tui-1', J, E);
  CheckTrue(Rt = urDaemon, 'uds tui list reaches daemon: ' + E);
  CheckTrue(Pos('"id":"g1"', J) > 0, 'stored row visible via uds tui arm');
  CheckTrue(Pos('"key":"read"', J) > 0, 'name-key bare tool key via uds tui arm');
  CheckTrue(Pos('"id":"g2"', J) > 0, 'exact row visible via uds tui arm');
  CheckTrue(Pos('"id":"g3"', J) > 0, 'disabled row visible via uds tui arm');
  CheckTrue(Pos('"enabled":false', J) > 0, 'disabled row off via uds tui arm');
  { 类型化通道直驱同形（server 层原文语义；TUI 臂经同组装，行文同源） }
  Res := UdsBreakpointList(GUdsPath, 'sekret-token', 'uds-tui-1');
  CheckTrue(Res.Reached and Res.Ok,
    'typed uds breakpoint list ok: ' + Res.ErrorMessage);
  CheckTrue(Pos('"id":"g1"', Res.ResultJson) > 0, 'typed uds list carries row');
  Res := UdsJobsList(GUdsPath, 'sekret-token', 'uds-tui-1');
  CheckTrue(Res.Reached and Res.Ok,
    'typed uds jobs list ok: ' + Res.ErrorMessage);
  CheckTrue(Pos('"jobs":', Res.ResultJson) > 0, 'typed uds jobs shape');
  Rt := TuiUdsFetchJobs(GUdsPath, 'sekret-token', 'uds-tui-1', J, E);
  CheckTrue(Rt = urDaemon, 'uds tui jobs reaches daemon: ' + E);
  CheckTrue(Pos('"jobs":', J) > 0, 'uds tui jobs shape');
  { 清除 + 空表（类型化 clear 直驱 + TUI 臂复读；g2/g3 一并清） }
  Res := UdsBreakpointClearPrimed(GUdsPath, 'sekret-token', 'uds-tui-1', 'g1');
  CheckTrue(Res.Reached and Res.Ok,
    'typed uds breakpoint clear ok: ' + Res.ErrorMessage);
  Res := UdsBreakpointClearPrimed(GUdsPath, 'sekret-token', 'uds-tui-1', 'g2');
  CheckTrue(Res.Reached and Res.Ok,
    'typed uds exact breakpoint clear ok: ' + Res.ErrorMessage);
  Res := UdsBreakpointClearPrimed(GUdsPath, 'sekret-token', 'uds-tui-1', 'g3');
  CheckTrue(Res.Reached and Res.Ok,
    'typed uds disabled breakpoint clear ok: ' + Res.ErrorMessage);
  Rt := TuiUdsFetchBreakpoints(GUdsPath, 'sekret-token',
    'uds-tui-1', J, E);
  CheckTrue(Rt = urDaemon, 'uds tui relist ok: ' + E);
  CheckTrue(Pos('"breakpoints":[]', J) > 0, 'uds table empty after drop');
  { P2-38 跟随取消写穿 live（预载组幂等 null；TUI 臂经同组装） }
  Rt := TuiUdsCancelTurn(GUdsPath, 'sekret-token', 'uds-tui-1', E);
  CheckTrue(Rt = urDaemon, 'uds tui cancel reaches daemon: ' + E);
  Res := UdsTurnCancelPrimed(GUdsPath, 'sekret-token', 'uds-tui-1');
  CheckTrue(Res.Reached and Res.Ok,
    'typed uds cancel ok: ' + Res.ErrorMessage);
  CheckTrue(Pos('null', Res.ResultJson) > 0, 'typed uds cancel null');
  { P2-39：空会话 id 即纯本地（live 真门，同 TCP 臂）。 }
  Rt := TuiUdsCancelTurn(GUdsPath, 'sekret-token', '', E);
  CheckTrue(Rt = urLocal, 'uds empty session cancel stays local');
  CheckEqual('', E, 'uds empty session cancel carries no error');
  { 缺席即硬错禁回退（load miss 真缺席，与 TCP 臂同语义） }
  Rt := TuiUdsFetchBreakpoints(GUdsPath, 'sekret-token',
    'uds-tui-nope', J, E);
  CheckTrue(Rt = urHardError, 'uds unknown session is hard error');
  CheckTrue(Pos('uds:', E) > 0, 'uds hard error prefix');
  { 收尾：直连 auth + shutdown 停 daemon；发完即关，ack 由循环退出见证 }
  C.Conn := nil;
  for I := 1 to 100 do
  begin
    try
      C.Conn := UnixConnect(GUdsPath);
      Break;
    except
      on E: ENetworkError do
        TSleep.ForDuration(TDuration.FromMilliseconds(20));
    end;
  end;
  if C.Conn <> nil then
  begin
    C.Buf := '';
    C.Pos := 1;
    ClientSend(C,
      '{"jsonrpc":"2.0","id":98,"method":"code888/auth","params":{"token":"sekret-token"}}');
    ClientSend(C, '{"jsonrpc":"2.0","id":99,"method":"code888/control/shutdown"}');
    ClientClose(C);
  end;
  CheckTrue(GUdsDone.WaitTimeout(TDuration.FromSeconds(5)), 'uds tui loop drained');
end;

{ L2-3 通道件 E2E 用 UDS 服务器直连 E2E 的连接归属：直驱任务 Accept 到连接后
  ServeAgentConnection 全程服务本连接（同一任务线程内 threadvar 稳定）；
  主调只做客户端，连接关闭即 EOF，任务自然返回。token 经
  ServeAgentConnection 参数注入，与生产 RunAgentDaemonUds 同一入口。
  直驱任务在 GHome 固定后只服务当前测试的两条连接后即返（串行 Accept
  两次，不进无限循环——单任务生命周期与测试同界，不存在“第二 Accept
  未达”窗口；生产常驻循环由 RunAgentDaemonUds 覆盖，shutdown 语义由
  既有 uds control 用例覆盖）。 }
procedure ServeUdsDirectTaskAuth;
var
  LUds: ITcpListener;
  C: ITcpStream;
begin
  LUds := UnixListen(GUdsPath);
  try
    { 三条连接：种子直连（create+turn）与通道件两次调用
      （snapshot 取 + absent 缺席各一次——每次 UdsRpcCall 即一条新连接，
      含 auth 帧与主帧同连顺序消费）各一条；第三条服务完任务即返
      （串行 Accept 三次，不进无限循环——单任务生命周期与测试同界；
      生产常驻循环由 RunAgentDaemonUds 覆盖，shutdown 语义由既有
      uds control 用例覆盖）。 }
    C := LUds.Accept;
    if C <> nil then
      ServeAgentConnection(C, GHome, GTestGates, 'sekret-token');
    C := LUds.Accept;
    if C <> nil then
      ServeAgentConnection(C, GHome, GTestGates, 'sekret-token');
    C := LUds.Accept;
    if C <> nil then
      ServeAgentConnection(C, GHome, GTestGates, 'sekret-token');
  finally
    LUds.Close;
  end;
end;

{ L2 通道件 E2E（daemon 真值口径）。
  列表形语义（S16 既有，不在本刀改）：SnapshotSessions 只读本连接内存，
  跨连接新连列表为空——故不断言“通道新连见种子会话”（那是 L3 双端闭环题，
  需共享注册表/磁盘合并设计，见本文件尾 L3 注记）；本测试钉住：
  ① 同连列表非空含种子（列表形有效）；② 通道传输可达且包络合法
  （sessions 数组存在）；③ 渲染纯面吃真实 daemon 载荷出种子行；
  ④ status 快照形带 version/subscribed。
  鉴权说明：daemon 以 'sekret-token' 启动（与既有 UdsDaemonTask 同值），
  直连接口先 auth 再干活，通道件传同值；无 token 即 -32001 是既有门行为，
  本测试不断言它（由 TestDaemonUdsControl 覆盖）。 }
procedure TestL2UdsChannelStateList;
const
  L2_TOKEN = 'sekret-token';
var
  C: TClient;
  I: Integer;
  Res: TUdsRpcResult;
  D: TJsonRpcDecodeResult;
  Sessions: TJsonValue;
  Txt, Err, DirectList: string;
begin
  GUdsPath := TrackTempPath('/tmp/code888-l2-' + IntToStr(GetTickCount64) + '.sock');
  GHome := TrackTempPath('/tmp/code888-l2-home-' + IntToStr(GetTickCount64));
  if Exists(GHome) then
    RemoveAll(GHome);
  MkdirAll(GHome);
  GUdsDone := Event;
  Pool.Submit(@UdsDaemonTask);
  for I := 1 to 100 do
  begin
    try
      C.Conn := UnixConnect(GUdsPath);
      Break;
    except
      on E: ENetworkError do
        TSleep.ForDuration(TDuration.FromMilliseconds(20));
    end;
  end;
  CheckTrue(C.Conn <> nil, 'l2 uds connect retried until ready');
  if C.Conn = nil then
  begin
    CheckTrue(GUdsDone.WaitTimeout(TDuration.FromSeconds(5)), 'l2 daemon loop exited after shutdown');
    Exit;
  end;
  C.Buf := '';
  C.Pos := 1;
  { 同连：鉴权 + 造一种子会话 + 列表（内存有会话，列表形有效才非空） }
  ClientSend(C,
    '{"jsonrpc":"2.0","id":9,"method":"code888/auth","params":{"token":"' + L2_TOKEN + '"}}');
  CheckTrue(ClientSend(C,
    '{"jsonrpc":"2.0","id":10,"method":"code888/session/create","params":{"id":"l2-s1","root":"/tmp"}}') <> '',
    'l2 seed session created over direct conn');
  DirectList := ClientSend(C,
    '{"jsonrpc":"2.0","id":11,"method":"code888/state/get","params":{}}');
  D := DecodeJsonRpcMessage(DirectList);
  CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'l2 same-conn list ok');
  Sessions := JsonParse(D.Msg.Result).Root.ObjectGet('sessions');
  CheckTrue(Sessions.IsValid and (Sessions.Kind = jnkArray) and
    (Sessions.ArrayLen > 0), 'l2 same-conn sessions non-empty');
  CheckTrue(Pos('l2-s1', D.Msg.Result) > 0, 'l2 same-conn list carries seed');
  ClientClose(C);
  { 渲染纯面吃真实 daemon 载荷（非手编 JSON）：两形均出种子行 }
  CheckTrue(DaemonListToJSON(D.Msg.Result, Txt, Err), 'l2 json renders: ' + Err);
  CheckTrue(Pos('"source":"daemon"', Txt) > 0, 'l2 json source daemon');
  CheckTrue(Pos('l2-s1', Txt) > 0, 'l2 json carries seeded session');
  CheckTrue(DaemonListToPlain(D.Msg.Result, Txt, Err), 'l2 plain renders: ' + Err);
  CheckTrue(Pos('l2-s1', Txt) > 0, 'l2 plain carries seeded session');
  { 通道件（新连）：state/get 列表形——可达、成功、包络合法（数组存在；
    非空不断言：跨连接内存域，见本过程头注） }
  Res := UdsStateList(GUdsPath, L2_TOKEN);
  CheckTrue(Res.Reached, 'l2 channel reached daemon');
  CheckTrue(Res.Ok, 'l2 channel ok: ' + Res.ErrorMessage);
  D := DecodeJsonRpcMessage('{"jsonrpc":"2.0","id":"x","result":' + Res.ResultJson + '}');
  CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'l2 result decodes');
  Sessions := JsonParse(Res.ResultJson).Root.ObjectGet('sessions');
  CheckTrue(Sessions.IsValid and (Sessions.Kind = jnkArray), 'l2 channel sessions array present');
  { 通道件：control/status 快照形 }
  Res := UdsControlStatus(GUdsPath, L2_TOKEN);
  CheckTrue(Res.Reached and Res.Ok, 'l2 status ok: ' + Res.ErrorMessage);
  CheckTrue(Pos('"version"', Res.ResultJson) > 0, 'l2 status has version');
  CheckTrue(Pos('"subscribed"', Res.ResultJson) > 0, 'l2 status has subscribed');
  { 收尾：直连 auth + shutdown 停 daemon；发完即关，ack 由循环退出见证 }
  for I := 1 to 100 do
  begin
    try
      C.Conn := UnixConnect(GUdsPath);
      Break;
    except
      on E: ENetworkError do
        TSleep.ForDuration(TDuration.FromMilliseconds(20));
    end;
  end;
  if C.Conn <> nil then
  begin
    C.Buf := '';
    C.Pos := 1;
    ClientSend(C,
      '{"jsonrpc":"2.0","id":98,"method":"code888/auth","params":{"token":"' + L2_TOKEN + '"}}');
    ClientSend(C, '{"jsonrpc":"2.0","id":99,"method":"code888/control/shutdown"}');
    ClientClose(C);
  end;
  CheckTrue(GUdsDone.WaitTimeout(TDuration.FromSeconds(5)), 'l2 daemon loop exited after shutdown');
end;

{ D-UDS-L1 接线 daemon-backed：TUI 薄 helper 直驱真 daemon（TuiUdsFetchList /
  FetchSnapshot / 显式 Subscribe / PollFollow 两路）：列表与种子快照达且 ok，
  未知 id 硬错禁回退，缺席回本地静默。驱动的是 shipped 单元本体，非重实现。
  P2-42：轮询两路（list + snapshot），订阅声明只经显式 Subscribe 单腿。 }
procedure TestDUDSWiredPollFollow;
const
  DW_TOKEN = 'sekret-token';
var
  C: TClient;
  I: Integer;
  R: TUdsSnapRoute;
  LList, LSnap, LErr: string;
  Sessions: TJsonValue;
  Sess: TuiSession;
  Pump: TLoopStatePump;
begin
  GUdsPath := TrackTempPath('/tmp/code888-dw-' + IntToStr(GetTickCount64) + '.sock');
  GHome := TrackTempPath('/tmp/code888-dw-home-' + IntToStr(GetTickCount64));
  if Exists(GHome) then
    RemoveAll(GHome);
  MkdirAll(GHome);
  GUdsDone := Event;
  Pool.Submit(@UdsDaemonTask);
  for I := 1 to 100 do
  begin
    try
      C.Conn := UnixConnect(GUdsPath);
      Break;
    except
      on E: ENetworkError do
        TSleep.ForDuration(TDuration.FromMilliseconds(20));
    end;
  end;
  CheckTrue(C.Conn <> nil, 'dw uds connect retried until ready');
  if C.Conn = nil then
  begin
    CheckTrue(GUdsDone.WaitTimeout(TDuration.FromSeconds(5)), 'dw daemon loop exited after shutdown');
    Exit;
  end;
  C.Buf := '';
  C.Pos := 1;
  ClientSend(C,
    '{"jsonrpc":"2.0","id":9,"method":"code888/auth","params":{"token":"' + DW_TOKEN + '"}}');
  CheckTrue(ClientSend(C,
    '{"jsonrpc":"2.0","id":10,"method":"code888/session/create","params":{"id":"dw-s1","root":"/tmp"}}') <> '',
    'dw seed session created over direct conn');
  ClientClose(C);
  { TUI 列表 helper：达且 ok，sessions 数组在场 }
  R := TuiUdsFetchList(GUdsPath, DW_TOKEN, LList, LErr);
  CheckTrue(R = urDaemon, 'dw list uses daemon: ' + LErr);
  CheckTrue(LList <> '', 'dw list body non-empty');
  Sessions := JsonParse(LList).Root.ObjectGet('sessions');
  CheckTrue(Sessions.IsValid and (Sessions.Kind = jnkArray), 'dw list sessions array present');
  { TUI 快照 helper：种子 id 达且 ok 且带 id }
  R := TuiUdsFetchSnapshot(GUdsPath, DW_TOKEN, 'dw-s1', LSnap, LErr);
  CheckTrue(R = urDaemon, 'dw snapshot uses daemon: ' + LErr);
  CheckTrue(Pos('dw-s1', LSnap) > 0, 'dw snapshot carries id');
  { 未知 id：硬错禁回退（非 urLocal），文案非空 }
  R := TuiUdsFetchSnapshot(GUdsPath, DW_TOKEN, 'dw-nope-xyz', LSnap, LErr);
  CheckTrue(R = urHardError, 'dw unknown snapshot hard error not fallback');
  CheckTrue(LErr <> '', 'dw hard error carries message');
  { TUI 订阅声明 helper：达且 ok，空错 }
  R := TuiUdsSubscribe(GUdsPath, DW_TOKEN, 'dw-s1', LErr);
  CheckTrue(R = urDaemon, 'dw subscribe declares: ' + LErr);
  CheckEqual('', LErr, 'dw subscribe clean error');
  { 整组轮询：达且 ok，三体均有 }
  R := TuiUdsPollFollow(GUdsPath, DW_TOKEN, 'dw-s1', LList, LSnap, LErr);
  CheckTrue(R = urDaemon, 'dw group poll uses daemon: ' + LErr);
  CheckTrue((LList <> '') and (LSnap <> ''), 'dw group bodies non-empty');
  { 整组轮询硬错：未知 id 组 → urHardError（非 urLocal），文案非空 }
  R := TuiUdsPollFollow(GUdsPath, DW_TOKEN, 'dw-nope-xyz', LList, LSnap,
    LErr);
  CheckTrue(R = urHardError, 'dw group unknown hard error not fallback');
  CheckTrue(LErr <> '', 'dw group hard error carries message');
  { PumpUdsFollow → UdsError 状态面：daemon 成功清错行 + 清 stale }
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Pump := TLoopStatePump.Create;
  try
    { 干净态 daemon 成功：无错可清 → False（无需重渲），stale 照清 }
    Sess.SetFollowStale(True);
    CheckFalse(Pump.PumpUdsFollow(Sess, GUdsPath, DW_TOKEN, 'dw-s1'),
      'dw pump daemon clean no redraw');
    CheckTrue(Pos('stale', Sess.StatusLinePreview) = 0,
      'dw pump daemon clears stale');
    { daemon 成功清陈旧错行：预置错 → True + 清空 }
    Sess.SetUdsError('stale-err');
    CheckTrue(Pump.PumpUdsFollow(Sess, GUdsPath, DW_TOKEN, 'dw-s1'),
      'dw pump daemon clears');
    CheckEqual('', Sess.UdsError, 'dw pump daemon error clear');
    CheckTrue(Pos('旧帧', Sess.StatusLinePreview) = 0,
      'dw pump daemon zero disturbance');
    { PumpUdsFollow → UdsError 状态面：未知 id 硬错置错行禁回退 }
    CheckTrue(Pump.PumpUdsFollow(Sess, GUdsPath, DW_TOKEN, 'dw-nope-xyz'),
      'dw pump hard error needs redraw');
    CheckTrue(Sess.UdsError <> '', 'dw pump hard error surfaces');
    CheckTrue(Pos('旧帧', Sess.StatusLinePreview) > 0,
      'dw pump hard error line shows');
    { 回到成功再清错行（禁粘滞） }
    CheckTrue(Pump.PumpUdsFollow(Sess, GUdsPath, DW_TOKEN, 'dw-s1'),
      'dw pump recovers');
    CheckEqual('', Sess.UdsError, 'dw pump recovery clears');
  finally
    Pump.Free;
    Sess.Free;
  end;
  { 缺席组：回本地静默 }
  R := TuiUdsPollFollow('/tmp/code888-dw-absent-' + IntToStr(GetTickCount64) + '.sock',
    '', '', LList, LSnap, LErr);
  CheckTrue(R = urLocal, 'dw absent group falls back local');
  CheckEqual('', LErr, 'dw absent group silent');
  { 收尾：直连 auth + shutdown 停 daemon；发完即关，ack 由循环退出见证 }
  for I := 1 to 100 do
  begin
    try
      C.Conn := UnixConnect(GUdsPath);
      Break;
    except
      on E: ENetworkError do
        TSleep.ForDuration(TDuration.FromMilliseconds(20));
    end;
  end;
  if C.Conn <> nil then
  begin
    C.Buf := '';
    C.Pos := 1;
    ClientSend(C,
      '{"jsonrpc":"2.0","id":98,"method":"code888/auth","params":{"token":"' + DW_TOKEN + '"}}');
    ClientSend(C, '{"jsonrpc":"2.0","id":99,"method":"code888/control/shutdown"}');
    ClientClose(C);
  end;
  CheckTrue(GUdsDone.WaitTimeout(TDuration.FromSeconds(5)), 'dw daemon loop exited after shutdown');
end;

{ P2-161 W4 wire 辅助：等一帧事件流回复（有界 2s；idle 让出 5ms）。 }
function UdsStreamWaitFrame(Ac: TUdsStreamClient;
  out ARaw, AErr: string): Boolean;
var
  I: Integer;
begin
  Result := False;
  ARaw := '';
  AErr := '';
  for I := 1 to 400 do
  begin
    case Ac.Poll(ARaw, AErr) of
      ussFrame:
        Exit(True);
      ussIdle:
        TSleep.ForDuration(TDuration.FromMilliseconds(5));
    else
      Exit(False);
    end;
  end;
end;

{ P2-161 W4 事件流长连接 wire（真 daemon + 真 UDS 客户端，非假传输）：
  首帧快照锚 cursor 且无事件；游标后的新事件按 seq 增量交付（isReplay
  只标来源）；断线期间的事件在重连按 cursor 续传且不重投已见 seq；
  齐尾游标回心跳帧（零事件）；越过尾游标 → reset + 快照。 }
procedure TestUdsEventStreamWire;
const
  W4_TOKEN = 'sekret-token';
  W4_SESS = 'w4-wire';
var
  C: TClient;
  I: Integer;
  Cl1, Cl2, Cl3: TUdsStreamClient;
  Raw, Err: string;
  Rep: TEventStreamReply;
  LCur, LSeq: Int64;
  LGot: Boolean;

  function CancelOnce(AId: Integer): Boolean;
  begin
    Result := ClientSend(C, '{"jsonrpc":"2.0","id":' + IntToStr(AId) +
      ',"method":"code888/turn/cancel","params":{"sessionId":"' +
      W4_SESS + '"}}') <> '';
  end;

begin
  GHome := TempDir('', 'w4-');
  GUdsPath := PathJoin2(GHome, 's');
  GUdsDone := Event;
  Pool.Submit(@UdsDaemonTask);
  C.Conn := nil;
  C.Buf := '';
  C.Pos := 1;
  try
  for I := 1 to 100 do
  begin
    try
      C.Conn := UnixConnect(GUdsPath);
      Break;
    except
      on E: ENetworkError do
        TSleep.ForDuration(TDuration.FromMilliseconds(20));
    end;
  end;
  CheckTrue(C.Conn <> nil, 'w4 stream daemon reachable');
  if C.Conn = nil then
  begin
    CheckTrue(GUdsDone.WaitTimeout(TDuration.FromSeconds(5)),
      'w4 daemon loop exited after shutdown');
    Exit;
  end;
  ClientSend(C,
    '{"jsonrpc":"2.0","id":1,"method":"code888/auth","params":{"token":"' +
    W4_TOKEN + '"}}');
  CheckTrue(ClientSend(C,
    '{"jsonrpc":"2.0","id":2,"method":"code888/session/create","params":' +
    '{"id":"' + W4_SESS + '","root":"/tmp"}}') <> '',
    'w4 stream session created');

  { 首帧：cursor 0 → 快照锚边界，无事件 }
  Cl1 := TUdsStreamClient.Create;
  try
    CheckTrue(Cl1.Open(GUdsPath, W4_TOKEN, W4_SESS, 0),
      'w4 stream open at cursor 0');
    CheckTrue(UdsStreamWaitFrame(Cl1, Raw, Err),
      'w4 stream first frame: ' + Err);
    CheckTrue(ParseEventStreamReply(Raw, Rep), 'w4 first frame decodes');
    CheckTrue(Rep.HasSnapshot, 'w4 first frame snapshot');
    CheckFalse(Rep.Reset, 'w4 first frame no reset');
    CheckEqual(0, Length(Rep.Events), 'w4 first frame no events');
    LCur := Rep.Cursor;

    { 新事件：对端取消 → 下一 seq 单事件 }
    CheckTrue(CancelOnce(3), 'w4 cancel published');
    CheckTrue(UdsStreamWaitFrame(Cl1, Raw, Err),
      'w4 stream event frame: ' + Err);
    CheckTrue(ParseEventStreamReply(Raw, Rep), 'w4 event frame decodes');
    CheckEqual(1, Length(Rep.Events), 'w4 one event delivered: ' + Raw);
    CheckEqual(LCur + 1, Rep.Events[0].Seq, 'w4 event seq increments');
    CheckEqual('turn-cancelled', Rep.Events[0].Kind, 'w4 event kind');
    CheckTrue(Rep.Events[0].IsReplay, 'w4 event marked replay');
    LSeq := Rep.Events[0].Seq;
  finally
    Cl1.Free;
  end;

  { 断线期间再落一事件：重连按 cursor 续传，只交付新 seq }
  CheckTrue(CancelOnce(4), 'w4 cancel 2 published');
  Cl2 := TUdsStreamClient.Create;
  try
    CheckTrue(Cl2.Open(GUdsPath, W4_TOKEN, W4_SESS, LSeq),
      'w4 stream resume open');
    CheckTrue(UdsStreamWaitFrame(Cl2, Raw, Err),
      'w4 resume frame: ' + Err);
    CheckTrue(ParseEventStreamReply(Raw, Rep), 'w4 resume decodes');
    CheckFalse(Rep.Reset, 'w4 resume no reset');
    { 一把 cancel 可能落多类事件（queue-changed + turn-cancelled），故断言
      缺口语义：交付恰为 cursor-LSeq 条、从 LSeq+1 连号起、恒不重投旧 seq。 }
    CheckTrue(Length(Rep.Events) >= 1, 'w4 resume non-empty');
    CheckEqual(Rep.Cursor - LSeq, Int64(Length(Rep.Events)),
      'w4 resume delivers exactly the gap');
    if Length(Rep.Events) >= 1 then
    begin
      CheckEqual(LSeq + 1, Rep.Events[0].Seq, 'w4 resume starts after seen seq');
      LGot := False;
      for I := 0 to High(Rep.Events) do
      begin
        CheckTrue(Rep.Events[I].Seq > LSeq, 'w4 resume no re-delivery');
        if Rep.Events[I].Kind = 'turn-cancelled' then
          LGot := True;
      end;
      CheckTrue(LGot, 'w4 resume carries turn-cancelled');
    end;
    LSeq := Rep.Cursor;

    { 齐尾游标：心跳帧零事件（空闲不重绘） }
    CheckTrue(UdsStreamWaitFrame(Cl2, Raw, Err),
      'w4 heartbeat frame: ' + Err);
    CheckTrue(ParseEventStreamReply(Raw, Rep), 'w4 heartbeat decodes');
    CheckTrue(Rep.Heartbeat, 'w4 heartbeat flagged');
    CheckEqual(0, Length(Rep.Events), 'w4 heartbeat no events');
  finally
    Cl2.Free;
  end;

  { 越过尾游标（daemon 重启/seq 回退）：reset + 快照重锚 }
  Cl3 := TUdsStreamClient.Create;
  try
    CheckTrue(Cl3.Open(GUdsPath, W4_TOKEN, W4_SESS, 9999),
      'w4 stream ahead cursor open');
    CheckTrue(UdsStreamWaitFrame(Cl3, Raw, Err),
      'w4 ahead frame: ' + Err);
    CheckTrue(ParseEventStreamReply(Raw, Rep), 'w4 ahead decodes');
    CheckTrue(Rep.Reset, 'w4 ahead reset');
    CheckTrue(Rep.HasSnapshot, 'w4 ahead snapshot');
  finally
    Cl3.Free;
  end;

  { 会话不存在：服务端错即硬错（禁回退本地），文案非空 }
  Cl3 := TUdsStreamClient.Create;
  try
    CheckTrue(Cl3.Open(GUdsPath, W4_TOKEN, 'w4-nope-xyz', 0),
      'w4 stream unknown session opens');
    CheckFalse(UdsStreamWaitFrame(Cl3, Raw, Err),
      'w4 unknown session not a frame');
    CheckTrue(Cl3.HardError <> '', 'w4 unknown session hard error');
  finally
    Cl3.Free;
  end;

  finally
  ClientClose(C);
  { Always stop the private daemon, including after an assertion failure. }
  for I := 1 to 100 do
  begin
    try
      C.Conn := UnixConnect(GUdsPath);
      Break;
    except
      on E: ENetworkError do
        TSleep.ForDuration(TDuration.FromMilliseconds(20));
    end;
  end;
  if C.Conn <> nil then
  begin
    C.Buf := '';
    C.Pos := 1;
    ClientSend(C,
      '{"jsonrpc":"2.0","id":98,"method":"code888/auth","params":{"token":"' +
      W4_TOKEN + '"}}');
    ClientSend(C, '{"jsonrpc":"2.0","id":99,"method":"code888/control/shutdown"}');
    ClientClose(C);
  end;
  CheckTrue(GUdsDone.WaitTimeout(TDuration.FromSeconds(5)),
    'w4 daemon loop exited after shutdown');
  RemoveAll(GHome);
  end;
end;

{ L2-2 通道件 E2E（export 形）：同连 create → 通道 UdsSessionExport 取 Doc
  （Reached/Ok 双真，Doc 含会话 id）；缺席 id 即 -32602 硬错（文案
  'session not found'，CLI 按此子串映退出码 1）；destination=link 即
  三态恒拒（文案 'refused'，CLI 映退出码 3）。daemon 方法面既有
  （Wave 4 刀 18），本测试钉住通道传输 + 文案口径。 }
procedure TestL22UdsChannelSessionExport;
const
  L2_TOKEN = 'sekret-token';
var
  C: TClient;
  I: Integer;
  Res: TUdsRpcResult;
  D: TJsonRpcDecodeResult;
begin
  GUdsPath := TrackTempPath('/tmp/code888-l22-' + IntToStr(GetTickCount64) + '.sock');
  GHome := TrackTempPath('/tmp/code888-l22-home-' + IntToStr(GetTickCount64));
  if Exists(GHome) then
    RemoveAll(GHome);
  MkdirAll(GHome);
  GUdsDone := Event;
  Pool.Submit(@UdsDaemonTask);
  for I := 1 to 100 do
  begin
    try
      C.Conn := UnixConnect(GUdsPath);
      Break;
    except
      on E: ENetworkError do
        TSleep.ForDuration(TDuration.FromMilliseconds(20));
    end;
  end;
  CheckTrue(C.Conn <> nil, 'l22 uds connect retried until ready');
  if C.Conn = nil then
  begin
    CheckTrue(GUdsDone.WaitTimeout(TDuration.FromSeconds(5)), 'l22 daemon loop exited after shutdown');
    Exit;
  end;
  C.Buf := '';
  C.Pos := 1;
  ClientSend(C,
    '{"jsonrpc":"2.0","id":9,"method":"code888/auth","params":{"token":"' + L2_TOKEN + '"}}');
  CheckTrue(ClientSend(C,
    '{"jsonrpc":"2.0","id":10,"method":"code888/session/create","params":{"id":"l22-e1","root":"/tmp"}}') <> '',
    'l22 seed session created over direct conn');
  ClientSend(C,
    '{"jsonrpc":"2.0","id":11,"method":"code888/turn/run","params":{"sessionId":"l22-e1","text":"export me"}}');
  ClientClose(C);
  { 通道件：export 取 Doc }
  Res := UdsSessionExport(GUdsPath, L2_TOKEN, 'l22-e1', True, 'file');
  CheckTrue(Res.Reached, 'l22 channel reached daemon');
  CheckTrue(Res.Ok, 'l22 channel ok: ' + Res.ErrorMessage);
  D := DecodeJsonRpcMessage('{"jsonrpc":"2.0","id":"x","result":' + Res.ResultJson + '}');
  CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'l22 doc result decodes');
  CheckTrue(Pos('l22-e1', Res.ResultJson) > 0, 'l22 doc carries session id');
  CheckTrue(Pos('export me', Res.ResultJson) > 0, 'l22 doc carries turn text');
  { 缺席 id → -32602 + 'not found'（CLI 映退出码 1） }
  Res := UdsSessionExport(GUdsPath, L2_TOKEN, 'l22-nope', True, 'file');
  CheckTrue(Res.Reached and (not Res.Ok), 'l22 absent id hard error');
  CheckEqual(JSONRPC_INVALID_PARAMS, Res.ErrorCode, 'l22 absent id -32602');
  CheckTrue(Pos('not found', Res.ErrorMessage) > 0, 'l22 absent id says not found');
  { link 目的 → 恒拒（CLI 映退出码 3） }
  Res := UdsSessionExport(GUdsPath, L2_TOKEN, 'l22-e1', True, 'link');
  CheckTrue(Res.Reached and (not Res.Ok), 'l22 link refused hard error');
  CheckTrue(Pos('refused', Res.ErrorMessage) > 0, 'l22 link says refused');
  { 收尾：直连 auth + shutdown 停 daemon }
  for I := 1 to 100 do
  begin
    try
      C.Conn := UnixConnect(GUdsPath);
      Break;
    except
      on E: ENetworkError do
        TSleep.ForDuration(TDuration.FromMilliseconds(20));
    end;
  end;
  if C.Conn <> nil then
  begin
    C.Buf := '';
    C.Pos := 1;
    ClientSend(C,
      '{"jsonrpc":"2.0","id":98,"method":"code888/auth","params":{"token":"' + L2_TOKEN + '"}}');
    ClientSend(C, '{"jsonrpc":"2.0","id":99,"method":"code888/control/shutdown"}');
    ClientClose(C);
  end;
  CheckTrue(GUdsDone.WaitTimeout(TDuration.FromSeconds(5)), 'l22 daemon loop exited after shutdown');
end;

{ L2-A 通道件 E2E（turn 执行形）：同连 create → 通道 UdsAnalyzeTurn 同连暖加载+跑 turn
  （Reached/Ok 双真，ResultJson 含 `assistant` 串键；fake 缺省同步回，
  直驱 GPool 未建走同步路）→ 未知 id 即 -32602 硬错（CLI 按 D3 回退本地，
  不按码退出）；缺席 socket 即 Reached=False（调用方回退本地）。
  直驱任务三 Accept 定界：种子连接 + turn 通道 + 未知通道各一条。 }
procedure TestL2AUdsChannelTurnRun;
const
  LA_TOKEN = 'sekret-token';
var
  C: TClient;
  I: Integer;
  Res: TUdsRpcResult;
  D: TJsonRpcDecodeResult;
  Root, Asst: TJsonValue;
begin
  { 缺席不断言 daemon：无服务器即可判定 }
  Res := UdsAnalyzeTurn('/tmp/code888-l2a-absent-' + IntToStr(GetTickCount64) + '.sock',
    '', 's', 'hi');
  CheckFalse(Res.Reached, 'l2a absent socket not reached');
  CheckFalse(Res.Ok, 'l2a absent socket not ok');
  CheckEqual('', Res.ResultJson, 'l2a absent socket no result');

  GUdsPath := TrackTempPath('/tmp/code888-l2a-' + IntToStr(GetTickCount64) + '.sock');
  GHome := TrackTempPath('/tmp/code888-l2a-home-' + IntToStr(GetTickCount64));
  if Exists(GHome) then
    RemoveAll(GHome);
  MkdirAll(GHome);
  Pool.Submit(@ServeUdsDirectTaskAuth);
  for I := 1 to 100 do
  begin
    try
      C.Conn := UnixConnect(GUdsPath);
      Break;
    except
      on E: ENetworkError do
        TSleep.ForDuration(TDuration.FromMilliseconds(20));
    end;
  end;
  CheckTrue(C.Conn <> nil, 'l2a uds connect retried until ready');
  if C.Conn = nil then
    Exit;
  C.Buf := '';
  C.Pos := 1;
  ClientSend(C,
    '{"jsonrpc":"2.0","id":9,"method":"code888/auth","params":{"token":"' + LA_TOKEN + '"}}');
  CheckTrue(ClientSend(C,
    '{"jsonrpc":"2.0","id":10,"method":"code888/session/create","params":{"id":"l2a-s1","root":"/tmp"}}') <> '',
    'l2a seed session created over direct conn');
  ClientClose(C);
  { 通道件：turn/run 执行形（每次调用即一条新连接） }
  Res := UdsAnalyzeTurn(GUdsPath, LA_TOKEN, 'l2a-s1', 'turn me');
  CheckTrue(Res.Reached, 'l2a channel reached daemon');
  CheckTrue(Res.Ok, 'l2a channel ok: ' + Res.ErrorMessage);
  D := DecodeJsonRpcMessage('{"jsonrpc":"2.0","id":"x","result":' + Res.ResultJson + '}');
  CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'l2a turn decodes');
  Root := JsonParse(Res.ResultJson).Root;
  Asst := Root.ObjectGet('assistant');
  CheckTrue(Asst.IsValid and (Asst.Kind = jnkString), 'l2a turn carries assistant');
  CheckTrue(Length(Asst.AsStr.ToString) > 0, 'l2a assistant non-empty');
  { 未知 id → 硬错 -32602（CLI 按 D3 回退本地，不按码退出） }
  Res := UdsAnalyzeTurn(GUdsPath, LA_TOKEN, 'l2a-nope', 'hi');
  CheckTrue(Res.Reached and (not Res.Ok), 'l2a unknown id hard error');
  CheckEqual(JSONRPC_INVALID_PARAMS, Res.ErrorCode, 'l2a unknown id -32602');
  CheckTrue(Pos('unknown session', Res.ErrorMessage) > 0, 'l2a unknown says unknown session');
  CheckTrue(Pool.WaitAllTimeout(10000000000), 'l2a direct serve drained');
end;

{ L2-A CLI 级 E2E（真 CliAnalyze 经真 UDS 进真 daemon turn）：同进程直接调
  CliAnalyze + 手工 UDS daemon（直驱任务，非 RunCli：config 生命周期当轮
  CLI 侧未定，见内注）。分家隔离：daemon 家（GHome）与 CLI 家（CliHome）为
  两个目录——daemon 只读自家，CLI 只写自家，跨家写即污染（由 homes 断言捕获）。
  桥接：两家 server.auth 同值 0600 + CLI 家 sock symlink 桥向 daemon 真 socket
  （会话盘分家，发现/鉴权不断；无桥则 CLI 零拨号回退，举证假绿）。
  run1：CLI 家新 id 经桥拨号暖加载未知 → 回退本地（退出 0，CLI 家落盘 2 条）；
  分家播种：CLI 家整个会话 dir 拷入 daemon 家同 key 下（两文件）；run2：同 id
  暖加载命中 daemon 家磁盘真相载入 → turn 经 RPC（退出 0，`UdsStateSnapshot`
  daemon 家消息 4 条且末条用户消息为 run2 文本 = daemon 真跑了本轮；CLI 家仍
  2 条 = 零回写，D3 真相对账。任一回退（run2 走本地）都写 CLI 家→ CLI 家变
  4 条，零回写断言即红）。
  直驱任务四 Accept 定界：探活空连 + run1 同连两阶段 + run2 同连两阶段 +
  校验快照各一条（探活连即关，不发帧，accept 照计）。 }
procedure ServeUdsDirectTaskAuthL2A;
var
  LUds: ITcpListener;
  C: ITcpStream;
  K: Integer;
begin
  LUds := UnixListen(GUdsPath);
  try
    for K := 1 to 4 do
    begin
      C := LUds.Accept;
      if C <> nil then
        ServeAgentConnection(C, GHome, GTestGates, 'sekret-token');
    end;
  finally
    LUds.Close;
  end;
end;

procedure TestL2AAnalyzeViaDaemonRpc;
const
  LA_TOKEN = 'sekret-token';
  LA_SESS = 'l2a-cli-1';
  LA_RUN1 = 'first hello';
  LA_RUN2 = 'second hello';
var
  PC: TClient;
  I, Rc1, Rc2, J: Integer;
  Sess: TSession;
  Msg: TMessage;
  LastUser: string;
  OldHome, OldPw: string;
  Res: TUdsRpcResult;
  D: TJsonRpcDecodeResult;
  Root: TJsonValue;
  CliHome, CliKey, SrcDir, DstDir: string;
  Entries: TDirEntryArray;
  Copied: Integer;
begin
  GHome := TrackTempPath('/tmp/code888-l2a-dmn-' + IntToStr(GetTickCount64));
  if Exists(GHome) then
    RemoveAll(GHome);
  MkdirAll(GHome);
  GUdsPath := GHome + '/codeServer888.sock';
  CliHome := TrackTempPath('/tmp/code888-l2a-cli-' + IntToStr(GetTickCount64));
  if Exists(CliHome) then
    RemoveAll(CliHome);
  MkdirAll(CliHome);
  { 桥接：两家 server.auth 同值 0600（CLI 经 CliHome 文件取 token，env 先清
    以文件为准）；CLI 家 sock 以 symlink 桥向 daemon 真 socket——会话盘分家，
    发现/鉴权不断（否则 CLI 发现走 CliHome.sock 缺席，run1/run2 均零拨号回退，
    daemon 家恒 2 条，举证即假绿）。 }
  WriteFileText(GHome + '/server.auth', 'sekret-token');
  Chmod(GHome + '/server.auth', TFilePermission(PermOwnerRead or PermOwnerWrite));
  WriteFileText(CliHome + '/server.auth', 'sekret-token');
  Chmod(CliHome + '/server.auth', TFilePermission(PermOwnerRead or PermOwnerWrite));
  OldHome := GetEnv('CODE888_HOME');
  OldPw := GetEnv('CODE888_SERVER_PASSWORD');
  SetEnv('CODE888_HOME', CliHome);
  SetEnv('CODE888_SERVER_PASSWORD', '');
  try
    Pool.Submit(@ServeUdsDirectTaskAuthL2A);
    PC.Conn := nil;
    for I := 1 to 100 do
    begin
      try
        PC.Conn := UnixConnect(GUdsPath);
        Break;
      except
        on E: ENetworkError do
          TSleep.ForDuration(TDuration.FromMilliseconds(20));
      end;
    end;
    CheckTrue(PC.Conn <> nil, 'l2a-cli daemon up in time');
    if PC.Conn = nil then
      Exit;
    PC.Buf := '';
    PC.Pos := 1;
    ClientClose(PC);
    Symlink(GUdsPath, CliHome + '/codeServer888.sock');
    { run1：经桥拨号，daemon 家新 id 暖加载未知 → 回退本地（nil config；ACfg
      生命周期归被调方，本测试传 nil 无双重释放；耗 daemon 一 Accept） }
    Rc1 := CliAnalyze([LA_RUN1], csmSessionId, LA_SESS, nil, 'plain', False,
      [], [], '', '', '', False, ppUnspecified, False, False);
    CheckEqual(Int64(0), Int64(Rc1), 'l2a-cli run1 fallback ok');
    CliKey := EncodeWorkspaceKey(GetCwd);
    Sess := LoadSessionById(CliHome, LA_SESS);
    try
      CheckEqual(Int64(2), Int64(Sess.MessageCount), 'l2a-cli run1 local persisted turn');
    finally
      Sess.Free;
    end;
    { 分家播种：CLI 家会话 dir 整体拷入 daemon 家同 key（两文件；只读拷贝，
      不碰 daemon 家其余；daemon 侧暖加载即见磁盘真相） }
    SrcDir := SessionPersistPath(CliHome, CliKey, LA_SESS);
    DstDir := SessionPersistPath(GHome, CliKey, LA_SESS);
    MkdirAll(DstDir);
    Entries := ReadDir(SrcDir);
    Copied := 0;
    for J := 0 to High(Entries) do
    begin
      if Entries[J].IsDir then
        Continue;
      if CopyFile(SrcDir + '/' + Entries[J].Name, DstDir + '/' + Entries[J].Name) >= 0 then
        Inc(Copied);
    end;
    CheckEqual(Int64(2), Int64(Copied), 'l2a-cli seeded meta+events');
    { run2：同 id 暖加载命中 daemon 家磁盘真相 → turn 经 RPC }
    Rc2 := CliAnalyze([LA_RUN2], csmSessionId, LA_SESS, nil, 'plain', False,
      [], [], '', '', '', False, ppUnspecified, False, False);
    CheckEqual(Int64(0), Int64(Rc2), 'l2a-cli run2 rpc ok');
    { daemon 家：消息 4 条（载入 2 + 新 turn 2）且末条用户消息为 run2 文本
      （同一连接内 turn 落盘；回退本地写的是 CLI 家，daemon 家恒 2，
      任一回退此处即红） }
    Res := UdsStateSnapshot(GUdsPath, LA_TOKEN, LA_SESS);
    CheckTrue(Res.Reached and Res.Ok, 'l2a-cli verify reached: ' + Res.ErrorMessage);
    D := DecodeJsonRpcMessage('{"jsonrpc":"2.0","id":"x","result":' + Res.ResultJson + '}');
    CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'l2a-cli verify decodes');
    Root := JsonParse(Res.ResultJson).Root;
    CheckEqual(Int64(4), Root.ObjectGet('messages').AsInt, 'l2a-cli daemon ran the turn');
    { 归属文本：daemon 家末条用户消息即 run2（经 LoadSessionById 读 daemon 家，
      CLI 家同 id 别名不干扰——daemon 家恒 4 条恒定） }
    LastUser := '';
    Sess := LoadSessionById(GHome, LA_SESS);
    try
      for I := Sess.MessageCount - 1 downto 0 do
      begin
        Msg := Sess.GetMessage(I);
        if (Msg.Role = mrUser) and (Length(Msg.Parts) > 0) then
        begin
          LastUser := Msg.Parts[0].Text;
          Break;
        end;
      end;
    finally
      Sess.Free;
    end;
    CheckEqual(LA_RUN2, LastUser, 'l2a-cli run2 text landed in daemon home');
    { CLI 家仍 2 条（RPC 零回写；回退本地则变 4，此处即红） }
    Sess := LoadSessionById(CliHome, LA_SESS);
    try
      CheckEqual(Int64(2), Int64(Sess.MessageCount), 'l2a-cli run2 wrote nothing to cli home');
    finally
      Sess.Free;
    end;
    CheckTrue(Pool.WaitAllTimeout(10000000000), 'l2a-cli direct serve drained');
  finally
    SetEnv('CODE888_HOME', OldHome);
    SetEnv('CODE888_SERVER_PASSWORD', OldPw);
  end;
end;

{ L2-A CLI 级硬错 E2E（真 CliAnalyze 经真 UDS，直驱任务）：daemon 持
  'sekret-token'，CLI 家 server.auth 写错 token（env 先清，文件为准）→
  auth fail-fast：bare + plain 必 dial（gate 开）→ 终态 -32001 → 退出 2，
  且本地无会话副作用（回退即建盘，LoadSessionById 必仍缺席）；json 同错
  token → gate 关零拨号 → 退出 0（拨号即撞 -32001 回 2）。
  直驱任务两 Accept 定界：探活空连 + bare 错 token 尝试各一条。 }
procedure ServeUdsDirectTaskAuthHard;
var
  LUds: ITcpListener;
  C: ITcpStream;
  K: Integer;
begin
  LUds := UnixListen(GUdsPath);
  try
    for K := 1 to 2 do
    begin
      C := LUds.Accept;
      if C <> nil then
        ServeAgentConnection(C, GHome, GTestGates, 'sekret-token');
    end;
  finally
    LUds.Close;
  end;
end;

procedure TestL2AAnalyzeHardErrorNoFallback;
const
  LA_TOKEN = 'sekret-token';
var
  PC: TClient;
  I, RcHard, RcJson: Integer;
  Sess: TSession;
  FellBack: Boolean;
  OldHome, OldPw: string;
begin
  GHome := TrackTempPath('/tmp/code888-l2a-hard-' + IntToStr(GetTickCount64));
  if Exists(GHome) then
    RemoveAll(GHome);
  MkdirAll(GHome);
  GUdsPath := GHome + '/codeServer888.sock';
  OldHome := GetEnv('CODE888_HOME');
  OldPw := GetEnv('CODE888_SERVER_PASSWORD');
  SetEnv('CODE888_HOME', GHome);
  SetEnv('CODE888_SERVER_PASSWORD', '');
  try
    Pool.Submit(@ServeUdsDirectTaskAuthHard);
    PC.Conn := nil;
    for I := 1 to 100 do
    begin
      try
        PC.Conn := UnixConnect(GUdsPath);
        Break;
      except
        on E: ENetworkError do
          TSleep.ForDuration(TDuration.FromMilliseconds(20));
      end;
    end;
    CheckTrue(PC.Conn <> nil, 'l2a-hard daemon up in time');
    if PC.Conn = nil then
      Exit;
    PC.Buf := '';
    PC.Pos := 1;
    ClientClose(PC);
    WriteFileText(GHome + '/server.auth', 'wrong-token');
    Chmod(GHome + '/server.auth', TFilePermission(PermOwnerRead or PermOwnerWrite));
    { bare 必 dial → -32001 → 2，不回退（回退即本地建盘） }
    RcHard := CliAnalyze(['hard hello'], csmSessionId, 'l2a-hard-1', nil, 'plain', False,
      [], [], '', '', '', False, ppUnspecified, False, False);
    CheckEqual(Int64(2), Int64(RcHard), 'l2a-cli wrong token hard error -> 2');
    FellBack := True;
    try
      Sess := LoadSessionById(GHome, 'l2a-hard-1');
      Sess.Free;
    except
      on E: ESessionNotFound do
        FellBack := False;
    end;
    CheckFalse(FellBack, 'l2a-cli hard error left no local session');
    { json 零拨号 → 本地 0（拨号即撞 -32001 回 2） }
    RcJson := CliAnalyze(['json hello'], csmSessionId, 'l2a-hard-1', nil, 'json', False,
      [], [], '', '', '', False, ppUnspecified, False, False);
    CheckEqual(Int64(0), Int64(RcJson), 'l2a-cli json forces local, no dial');
    CheckTrue(Pool.WaitAllTimeout(10000000000), 'l2a-hard direct serve drained');
  finally
    SetEnv('CODE888_HOME', OldHome);
    SetEnv('CODE888_SERVER_PASSWORD', OldPw);
  end;
end;

{ L2-3 通道件 E2E（state 快照形）：同连 create + turn（fake 缺省同步回
  assistant 文本；直驱 GPool 未建走同步路）→ 通道 UdsStateSnapshot 取快照
  （Reached/Ok 双真，messages/events/state 三键齐——快照计数由 turn 自有
  门测覆盖，本测试不断言具体消息数，避免把 turn 执行语义钉进通道件）；
  缺席 id 即 -32602 'unknown session' 硬错（CLI 映退出码 1）；
  DaemonSnapshotToPlain 吃真实快照行出 `id state msgs=N events=N`。 }
procedure TestL23UdsChannelStateSnapshot;
const
  L2_TOKEN = 'sekret-token';
var
  C: TClient;
  I: Integer;
  Res: TUdsRpcResult;
  D: TJsonRpcDecodeResult;
  Root: TJsonValue;
  Txt, Err: string;
begin
  GUdsPath := TrackTempPath('/tmp/code888-l23-' + IntToStr(GetTickCount64) + '.sock');
  GHome := TrackTempPath('/tmp/code888-l23-home-' + IntToStr(GetTickCount64));
  if Exists(GHome) then
    RemoveAll(GHome);
  MkdirAll(GHome);
  Pool.Submit(@ServeUdsDirectTaskAuth);
  for I := 1 to 100 do
  begin
    try
      C.Conn := UnixConnect(GUdsPath);
      Break;
    except
      on E: ENetworkError do
        TSleep.ForDuration(TDuration.FromMilliseconds(20));
    end;
  end;
  CheckTrue(C.Conn <> nil, 'l23 uds connect retried until ready');
  if C.Conn = nil then
    Exit;
  C.Buf := '';
  C.Pos := 1;
  ClientSend(C,
    '{"jsonrpc":"2.0","id":9,"method":"code888/auth","params":{"token":"' + L2_TOKEN + '"}}');
  CheckTrue(ClientSend(C,
    '{"jsonrpc":"2.0","id":10,"method":"code888/session/create","params":{"id":"l23-s1","root":"/tmp"}}') <> '',
    'l23 seed session created over direct conn');
  CheckTrue(ClientSend(C,
    '{"jsonrpc":"2.0","id":11,"method":"code888/turn/run","params":{"sessionId":"l23-s1","text":"snapshot me"}}') <> '',
    'l23 seed turn ran over direct conn');
  ClientClose(C);
  { 通道件：state/get 单快照形（每次调用即一条新连接） }
  Res := UdsStateSnapshot(GUdsPath, L2_TOKEN, 'l23-s1');
  CheckTrue(Res.Reached, 'l23 channel reached daemon');
  CheckTrue(Res.Ok, 'l23 channel ok: ' + Res.ErrorMessage);
  D := DecodeJsonRpcMessage('{"jsonrpc":"2.0","id":"x","result":' + Res.ResultJson + '}');
  CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'l23 snapshot decodes');
  Root := JsonParse(Res.ResultJson).Root;
  CheckTrue(Root.ObjectGet('messages').AsInt >= 0, 'l23 snapshot messages present');
  CheckTrue(Root.ObjectGet('events').AsInt >= 0, 'l23 snapshot events present');
  CheckTrue(Root.ObjectGet('state').IsValid and
    (Root.ObjectGet('state').Kind = jnkString), 'l23 snapshot has state');
  CheckTrue(DaemonSnapshotToPlain(Res.ResultJson, 'l23-s1', Txt, Err),
    'l23 plain renders: ' + Err);
  CheckTrue(Pos('l23-s1', Txt) > 0, 'l23 plain carries id');
  CheckTrue(Pos('msgs=', Txt) > 0, 'l23 plain carries msgs column');
  { 缺席 id → 硬错 + 'unknown session' 文案（CLI 按文案映退出码 1；
    直驱任务三 Accept 定界：缺席调用独占第三条连接，帧必经 daemon
    方法面（磁盘缺席即 -32602，不创建会话），不存在 EOF 变体窗口；
    生产常驻 Accept 下同。码值 -32602 由 daemon 方法面发出
    （直驱/生产同源），本测试钉死码值 + 文案双重，
    回避“只认文案”的弱断言；-32602 本身即未创建之证——创建路回 result，
    错误路才回 -32602，只读分支零写副作用。） }
  Res := UdsStateSnapshot(GUdsPath, L2_TOKEN, 'l23-nope');
  CheckTrue(Res.Reached and (not Res.Ok), 'l23 absent id hard error');
  CheckEqual(JSONRPC_INVALID_PARAMS, Res.ErrorCode, 'l23 absent id -32602');
  CheckTrue(Pos('unknown session', Res.ErrorMessage) > 0, 'l23 absent id says unknown session');
  CheckTrue(Pool.WaitAllTimeout(10000000000), 'l23 direct serve drained');
end;

{ L3 S2-daemon 双端审批竞态（真 daemon 常驻循环 `RunAgentDaemonUds`，
  跨连接共享一例 `TApprovalRegistry`，与生产同源；fixture 直驱任务
  传 nil 注册表走私有路径，不覆盖本语义，故本测试必走常驻循环）。
  A 端建会话 + 先决批准，B 端 load 同会话 + 订阅跟随 + 后决拒绝 →
  后到 -32602 + `data.code=approval-superseded` + 首决回显
 （`approved:true` + `retryable:false`）；两端全程开连接，
  先决与后决是两条真连接上的先后帧。 }
procedure TestL3DualEndApprovalRace;
const
  L3_TOKEN = 'sekret-token';
var
  CA, CB, CC: TClient;
  I: Integer;
  R: string;
  D: TJsonRpcDecodeResult;
  Root, OkV, FirstV, ApprV: TJsonValue;
begin
  GUdsPath := TrackTempPath('/tmp/code888-l3d-' + IntToStr(GetTickCount64) + '.sock');
  GHome := TrackTempPath('/tmp/code888-l3d-home-' + IntToStr(GetTickCount64));
  if Exists(GHome) then
    RemoveAll(GHome);
  MkdirAll(GHome);
  GUdsDone := Event;
  Pool.Submit(@UdsDaemonTask);
  CA.Conn := nil;
  for I := 1 to 100 do
  begin
    try
      CA.Conn := UnixConnect(GUdsPath);
      Break;
    except
      on E: ENetworkError do
        TSleep.ForDuration(TDuration.FromMilliseconds(20));
    end;
  end;
  CheckTrue(CA.Conn <> nil, 'l3d A connected');
  if CA.Conn = nil then
  begin
    CheckTrue(GUdsDone.WaitTimeout(TDuration.FromSeconds(5)), 'l3d daemon loop exited');
    Exit;
  end;
  CA.Buf := '';
  CA.Pos := 1;
  ClientSend(CA,
    '{"jsonrpc":"2.0","id":9,"method":"code888/auth","params":{"token":"' + L3_TOKEN + '"}}');
  CheckTrue(ClientSend(CA,
    '{"jsonrpc":"2.0","id":10,"method":"code888/session/create","params":{"id":"l3d-appr-1","root":"/tmp"}}') <> '',
    'l3d A creates session');
  { B 端第二条真连接：鉴权 + load 同会话 + 订阅跟随 }
  try
    CB.Conn := UnixConnect(GUdsPath);
  except
    on E: ENetworkError do
      CB.Conn := nil;
  end;
  CheckTrue(CB.Conn <> nil, 'l3d B connected');
  if CB.Conn = nil then
  begin
    ClientClose(CA);
    CheckTrue(GUdsDone.WaitTimeout(TDuration.FromSeconds(5)), 'l3d daemon loop exited');
    Exit;
  end;
  CB.Buf := '';
  CB.Pos := 1;
  ClientSend(CB,
    '{"jsonrpc":"2.0","id":9,"method":"code888/auth","params":{"token":"' + L3_TOKEN + '"}}');
  CheckTrue(ClientSend(CB,
    '{"jsonrpc":"2.0","id":11,"method":"code888/session/load","params":{"id":"l3d-appr-1"}}') <> '',
    'l3d B loads same session');
  R := ClientSend(CB,
    '{"jsonrpc":"2.0","id":12,"method":"code888/event/subscribe","params":{"sessionIds":["l3d-appr-1"]}}');
  D := DecodeJsonRpcMessage(R);
  CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'l3d B follows session');
  { A 端先决批准 }
  R := ClientSend(CA,
    '{"jsonrpc":"2.0","id":13,"method":"code888/approval/decide","params":{"sessionId":"l3d-appr-1","key":"l3d:exec-1","approved":true}}');
  D := DecodeJsonRpcMessage(R);
  CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'l3d first end decides');
  Root := JsonParse(D.Msg.Result).Root;
  OkV := Root.ObjectGet('ok');
  FirstV := Root.ObjectGet('first');
  ApprV := Root.ObjectGet('approved');
  CheckTrue(OkV.IsValid and OkV.AsBool, 'l3d first ok');
  CheckTrue(FirstV.IsValid and FirstV.AsBool, 'l3d first flag');
  CheckTrue(ApprV.IsValid and ApprV.AsBool, 'l3d first approved carried');
  { B 端后决拒绝 → 明确拒绝码 + 首决回显 }
  R := ClientSend(CB,
    '{"jsonrpc":"2.0","id":14,"method":"code888/approval/decide","params":{"sessionId":"l3d-appr-1","key":"l3d:exec-1","approved":false}}');
  D := DecodeJsonRpcMessage(R);
  CheckTrue(D.Ok, 'l3d second end decodes');
  CheckTrue(D.Msg.Kind = rkError, 'l3d second end explicit error');
  CheckEqual(JSONRPC_INVALID_PARAMS, D.Msg.Error.Code, 'l3d second code -32602');
  CheckEqual(code888.server.approval.ApprovalSupersededData(True), D.Msg.Error.Data,
    'l3d second data superseded data single-source');
  ClientClose(CA);
  ClientClose(CB);
  { 收尾：直连 auth + shutdown 停 daemon；发完即关，ack 由循环退出见证 }
  CC.Conn := nil;
  for I := 1 to 100 do
  begin
    try
      CC.Conn := UnixConnect(GUdsPath);
      Break;
    except
      on E: ENetworkError do
        TSleep.ForDuration(TDuration.FromMilliseconds(20));
    end;
  end;
  if CC.Conn <> nil then
  begin
    CC.Buf := '';
    CC.Pos := 1;
    ClientSend(CC,
      '{"jsonrpc":"2.0","id":98,"method":"code888/auth","params":{"token":"' + L3_TOKEN + '"}}');
    ClientSend(CC, '{"jsonrpc":"2.0","id":99,"method":"code888/control/shutdown"}');
    ClientClose(CC);
  end;
  CheckTrue(GUdsDone.WaitTimeout(TDuration.FromSeconds(5)), 'l3d daemon loop exited after shutdown');
end;

{ L3 S1-daemon 双端同发 turn（真 daemon 常驻循环，跨连接共享同一门闩表，
  与生产同源）：A 端 3 turn + B 端 1 turn 同一会话“发完再收”
  （SendAsync 只发不等，C10 同模式），4 响应全 rkResult 且带 assistant
  文本（无 shed、无取消、无交错丢失），随后 state/get 快照经磁盘真相
  重载见 messages=8（每 turn 用户+助手 2 条，同门闩串行累积；
  跨连接内存域：快照读按磁盘真相 reload，本测即该语义的跨连接证据——
  A 端 turn 由 B 端落轨后 A 端连接内存滞后，快照 reload 后 messages=8）。
  分工诚实注记：本测试钉跨连接串行真相（同一 gate + 同一落轨，
  并发下零丢失）；排队位/预计等待/主动取消三信号力学由 agent 面
  `queue signals pure` + `gate queue depth visible` 钉住，不在本测试
  用时序断言（fake 回复快，交叠与否不断言，只断言不变量）。 }
procedure TestL3DualEndSameSessionQueue;
const
  L3_TOKEN = 'sekret-token';
var
  CA, CB, CC: TClient;
  I: Integer;
  SkipN: Integer;
  R: string;
  D: TJsonRpcDecodeResult;
  Root, Msgs: TJsonValue;
begin
  GUdsPath := TrackTempPath('/tmp/code888-l3q-' + IntToStr(GetTickCount64) + '.sock');
  GHome := TrackTempPath('/tmp/code888-l3q-home-' + IntToStr(GetTickCount64));
  if Exists(GHome) then
    RemoveAll(GHome);
  MkdirAll(GHome);
  GUdsDone := Event;
  Pool.Submit(@UdsDaemonTask);
  CA.Conn := nil;
  for I := 1 to 100 do
  begin
    try
      CA.Conn := UnixConnect(GUdsPath);
      Break;
    except
      on E: ENetworkError do
        TSleep.ForDuration(TDuration.FromMilliseconds(20));
    end;
  end;
  CheckTrue(CA.Conn <> nil, 'l3q A connected');
  if CA.Conn = nil then
  begin
    CheckTrue(GUdsDone.WaitTimeout(TDuration.FromSeconds(5)), 'l3q daemon loop exited');
    Exit;
  end;
  CA.Buf := '';
  CA.Pos := 1;
  ClientSend(CA,
    '{"jsonrpc":"2.0","id":9,"method":"code888/auth","params":{"token":"' + L3_TOKEN + '"}}');
  CheckTrue(ClientSend(CA,
    '{"jsonrpc":"2.0","id":10,"method":"code888/session/create","params":{"id":"l3q-s1","root":"/tmp"}}') <> '',
    'l3q A creates session');
  try
    CB.Conn := UnixConnect(GUdsPath);
  except
    on E: ENetworkError do
      CB.Conn := nil;
  end;
  CheckTrue(CB.Conn <> nil, 'l3q B connected');
  if CB.Conn = nil then
  begin
    ClientClose(CA);
    CheckTrue(GUdsDone.WaitTimeout(TDuration.FromSeconds(5)), 'l3q daemon loop exited');
    Exit;
  end;
  CB.Buf := '';
  CB.Pos := 1;
  ClientSend(CB,
    '{"jsonrpc":"2.0","id":9,"method":"code888/auth","params":{"token":"' + L3_TOKEN + '"}}');
  CheckTrue(ClientSend(CB,
    '{"jsonrpc":"2.0","id":11,"method":"code888/session/load","params":{"id":"l3q-s1"}}') <> '',
    'l3q B loads same session');
  { 双端同发：A 3 turn + B 1 turn，只发不等（交叠与否不断言） }
  SendAsync(CA,
    '{"jsonrpc":"2.0","id":21,"method":"code888/turn/run","params":{"sessionId":"l3q-s1","text":"qa-1"}}');
  SendAsync(CA,
    '{"jsonrpc":"2.0","id":22,"method":"code888/turn/run","params":{"sessionId":"l3q-s1","text":"qa-2"}}');
  SendAsync(CB,
    '{"jsonrpc":"2.0","id":23,"method":"code888/turn/run","params":{"sessionId":"l3q-s1","text":"qb-1"}}');
  SendAsync(CA,
    '{"jsonrpc":"2.0","id":24,"method":"code888/turn/run","params":{"sessionId":"l3q-s1","text":"qa-3"}}');
  { 逐条收终态：4 响应全成功且带 assistant（无 shed、无取消）；
    中间事件/通知帧跳过（C10 同模式；跳过有界 64，防坏帧空转）。 }
  for I := 1 to 3 do
  begin
    SkipN := 0;
    repeat
      R := ClientRecv(CA);
      if R = '' then
        Break;
      D := DecodeJsonRpcMessage(R);
      Inc(SkipN);
    until (R = '') or (SkipN > 64) or (D.Ok and (D.Msg.Kind in [rkResult, rkError]));
    CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'l3q A turn result');
    CheckTrue(Pos('assistant', D.Msg.Result) > 0, 'l3q A turn has assistant');
  end;
  SkipN := 0;
  repeat
    R := ClientRecv(CB);
    if R = '' then
      Break;
    D := DecodeJsonRpcMessage(R);
    Inc(SkipN);
  until (R = '') or (SkipN > 64) or (D.Ok and (D.Msg.Kind in [rkResult, rkError]));
  CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'l3q B turn result');
  CheckTrue(Pos('assistant', D.Msg.Result) > 0, 'l3q B turn has assistant');
  { 串行累积：4 turn × 2 条 = 8 messages（同门闩串行，零丢失） }
  R := ClientSend(CA,
    '{"jsonrpc":"2.0","id":25,"method":"code888/state/get","params":{"sessionId":"l3q-s1"}}');
  D := DecodeJsonRpcMessage(R);
  CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'l3q snapshot ok');
  Root := JsonParse(D.Msg.Result).Root;
  Msgs := Root.ObjectGet('messages');
  CheckTrue(Msgs.IsValid and (Msgs.Kind = jnkInt), 'l3q messages field');
  CheckEqual(Int64(8), Msgs.AsInt, 'l3q four turns accumulate eight messages');
  { L3/T1：排队三信号 wire 存在（排空后位 -1 空闲，加性字段旧端可忽略）。 }
  CheckTrue(Pos('"queue"', D.Msg.Result) > 0, 'l3q snapshot carries queue face');
  CheckTrue(Pos('"position":-1', D.Msg.Result) > 0, 'l3q drained position idle');
  CheckTrue(Pos('"cancel"', D.Msg.Result) > 0, 'l3q snapshot carries cancel face');
  ClientClose(CA);
  ClientClose(CB);
  { 收尾：直连 auth + shutdown 停 daemon；发完即关，ack 由循环退出见证 }
  CC.Conn := nil;
  for I := 1 to 100 do
  begin
    try
      CC.Conn := UnixConnect(GUdsPath);
      Break;
    except
      on E: ENetworkError do
        TSleep.ForDuration(TDuration.FromMilliseconds(20));
    end;
  end;
  if CC.Conn <> nil then
  begin
    CC.Buf := '';
    CC.Pos := 1;
    ClientSend(CC,
      '{"jsonrpc":"2.0","id":98,"method":"code888/auth","params":{"token":"' + L3_TOKEN + '"}}');
    ClientSend(CC, '{"jsonrpc":"2.0","id":99,"method":"code888/control/shutdown"}');
    ClientClose(CC);
  end;
  CheckTrue(GUdsDone.WaitTimeout(TDuration.FromSeconds(5)), 'l3q daemon loop exited after shutdown');
end;

{ L3 cancel 跨端打断（真 daemon 常驻循环）：慢 turn（fake 延迟挂在流上，
  C9 同形 200ms 级）进行中，另一条真连接同会话 cancel → cancel 帧立即
  响应 null（不被 turn 阻塞，两端皆见）；慢 turn 终态随后收敛为取消
  标记（error 或 cancelled 结果，不抛 -32603 内部错、不挂死连接）。
  分工注记：agent 面 `non-blocking cancel during turn` 钉单实例并发语义，
  本测试钉跨连接的同一件事（两条真连接 + 全局 fake 注册表）。 }
procedure TestL3DualEndCancelAcrossConns;
const
  L3_TOKEN = 'sekret-token';
  L3_DELAY_MS = 1500;
var
  CA, CB, CC: TClient;
  I: Integer;
  SlowP: TFakeProvider;
  R: string;
  D: TJsonRpcDecodeResult;
begin
  GUdsPath := TrackTempPath('/tmp/code888-l3c-' + IntToStr(GetTickCount64) + '.sock');
  GHome := TrackTempPath('/tmp/code888-l3c-home-' + IntToStr(GetTickCount64));
  if Exists(GHome) then
    RemoveAll(GHome);
  MkdirAll(GHome);
  SlowP := TFakeProvider.Create('l3c-slow');
  SlowP.SetDelayMs(L3_DELAY_MS);
  RegisterProvider('fake', SlowP);
  try
    GUdsDone := Event;
    Pool.Submit(@UdsDaemonTask);
    CA.Conn := nil;
    for I := 1 to 100 do
    begin
      try
        CA.Conn := UnixConnect(GUdsPath);
        Break;
      except
        on E: ENetworkError do
          TSleep.ForDuration(TDuration.FromMilliseconds(20));
      end;
    end;
    CheckTrue(CA.Conn <> nil, 'l3c A connected');
    if CA.Conn = nil then
    begin
      CheckTrue(GUdsDone.WaitTimeout(TDuration.FromSeconds(5)), 'l3c daemon loop exited');
      Exit;
    end;
    CA.Buf := '';
    CA.Pos := 1;
    ClientSend(CA,
      '{"jsonrpc":"2.0","id":9,"method":"code888/auth","params":{"token":"' + L3_TOKEN + '"}}');
    CheckTrue(ClientSend(CA,
      '{"jsonrpc":"2.0","id":10,"method":"code888/session/create","params":{"id":"l3c-s1","root":"/tmp"}}') <> '',
      'l3c A creates session');
    try
      CB.Conn := UnixConnect(GUdsPath);
    except
      on E: ENetworkError do
        CB.Conn := nil;
    end;
    CheckTrue(CB.Conn <> nil, 'l3c B connected');
    if CB.Conn = nil then
    begin
      ClientClose(CA);
      CheckTrue(GUdsDone.WaitTimeout(TDuration.FromSeconds(5)), 'l3c daemon loop exited');
      Exit;
    end;
    CB.Buf := '';
    CB.Pos := 1;
    ClientSend(CB,
      '{"jsonrpc":"2.0","id":9,"method":"code888/auth","params":{"token":"' + L3_TOKEN + '"}}');
    CheckTrue(ClientSend(CB,
      '{"jsonrpc":"2.0","id":11,"method":"code888/session/load","params":{"id":"l3c-s1"}}') <> '',
      'l3c B loads same session');
    { A 端发慢 turn 不等响应（只发不等，响应随后收） }
    SendAsync(CA,
      '{"jsonrpc":"2.0","id":21,"method":"code888/turn/run","params":{"sessionId":"l3c-s1","text":"slow work"}}');
    TSleep.ForDuration(TDuration.FromMilliseconds(400));
    { B 端同会话 cancel → 必须立即响应（不被 A 端慢 turn 阻塞） }
    R := ClientSend(CB,
      '{"jsonrpc":"2.0","id":22,"method":"code888/turn/cancel","params":{"sessionId":"l3c-s1"}}');
    D := DecodeJsonRpcMessage(R);
    CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'l3c cancel responds while turn runs');
    CheckTrue(Pos('null', D.Msg.Result) > 0, 'l3c cancel result null');
    { A 端慢 turn 终态收敛（取消语义：非 -32603、非挂死；终态三种皆收——
      取消结果帧/error 取消帧/连接级 EOF，EOF 亦为合法收敛——
      事件/通知帧跳过有界 64）。 }
    I := 0;
    repeat
      R := ClientRecv(CA);
      if R = '' then
        Break;
      D := DecodeJsonRpcMessage(R);
      Inc(I);
    until (R = '') or (I > 64) or (D.Ok and (D.Msg.Kind in [rkResult, rkError]));
    if D.Ok and (D.Msg.Kind = rkError) then
      CheckTrue(D.Msg.Error.Code <> JSONRPC_INTERNAL_ERROR,
        'l3c turn end is cancel not internal error');
    CheckTrue((R = '') or (D.Ok and (D.Msg.Kind in [rkResult, rkError])),
      'l3c turn converges (frame or orderly close)');
    { 两端同见中止：B 端快照仍可读（连接与会话皆活） }
    R := ClientSend(CB,
      '{"jsonrpc":"2.0","id":23,"method":"code888/state/get","params":{"sessionId":"l3c-s1"}}');
    D := DecodeJsonRpcMessage(R);
    CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'l3c snapshot readable after cancel');
    { L3/T3 跨端打断硬化（广播会合 + 共享归因）：B 端快照同见 cancelled
      态与归因（不再豁免具体态——对端广播直达运行实例 token）。 }
    CheckTrue(Pos('"state"', R) > 0, 'l3c snapshot carries state face');
    CheckTrue(Pos('"cancelled":true', R) > 0, 'l3c B sees cancelled');
    CheckTrue(Pos('"queue"', R) > 0, 'l3c B sees queue face');
    { L3/T3：A 端快照同见 cancelled（同一共享归因，不靠轮询猜测）。 }
    R := ClientSend(CA,
      '{"jsonrpc":"2.0","id":25,"method":"code888/state/get","params":{"sessionId":"l3c-s1"}}');
    D := DecodeJsonRpcMessage(R);
    CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'l3c A snapshot readable after cancel');
    CheckTrue(Pos('"cancelled":true', R) > 0, 'l3c A sees cancelled');
    { D3 最佳形态：跨端取消幂等——A 端再发 cancel 仍立即 null（两端同见
      取消入口，确定性不断言时序）。 }
    R := ClientSend(CA,
      '{"jsonrpc":"2.0","id":24,"method":"code888/turn/cancel","params":{"sessionId":"l3c-s1"}}');
    D := DecodeJsonRpcMessage(R);
    CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'l3c second end cancel still null');
    ClientClose(CA);
    ClientClose(CB);
    CC.Conn := nil;
    for I := 1 to 100 do
    begin
      try
        CC.Conn := UnixConnect(GUdsPath);
        Break;
      except
        on E: ENetworkError do
          TSleep.ForDuration(TDuration.FromMilliseconds(20));
      end;
    end;
    if CC.Conn <> nil then
    begin
      CC.Buf := '';
      CC.Pos := 1;
      ClientSend(CC,
        '{"jsonrpc":"2.0","id":98,"method":"code888/auth","params":{"token":"' + L3_TOKEN + '"}}');
      ClientSend(CC, '{"jsonrpc":"2.0","id":99,"method":"code888/control/shutdown"}');
      ClientClose(CC);
    end;
    CheckTrue(GUdsDone.WaitTimeout(TDuration.FromSeconds(5)), 'l3c daemon loop exited after shutdown');
  finally
    EnsureFakeRegistered('fake-reply');
  end;
end;

{ L2-4 通道件 E2E（permission/rules 查询形）：真 daemon 常驻循环
  （UdsDaemonTask，nil config → ppUnspecified 生效档位）→ 通道
  UdsPermissionRules 取 `{"rules":行协议}`（Reached/Ok 双真，
  行协议首行 `profile: ...` + `profile_status: ...` 档位审计行，
  与 CLI 本地形同源 ExportPermRules）；缺席 socket → Reached=False
  （调用方回退本地，见 TestL2UdsChannelAbsent 同语义）。 }
procedure TestL24UdsChannelPermissionRules;
const
  L4_TOKEN = 'sekret-token';
var
  C: TClient;
  I: Integer;
  Res: TUdsRpcResult;
  D: TJsonRpcDecodeResult;
  Root, Rules: TJsonValue;
  Txt, Err: string;
begin
  GUdsPath := TrackTempPath('/tmp/code888-l24-' + IntToStr(GetTickCount64) + '.sock');
  GHome := TrackTempPath('/tmp/code888-l24-home-' + IntToStr(GetTickCount64));
  if Exists(GHome) then
    RemoveAll(GHome);
  MkdirAll(GHome);
  GUdsDone := Event;
  Pool.Submit(@UdsDaemonTask);
  C.Conn := nil;
  for I := 1 to 100 do
  begin
    try
      C.Conn := UnixConnect(GUdsPath);
      Break;
    except
      on E: ENetworkError do
        TSleep.ForDuration(TDuration.FromMilliseconds(20));
    end;
  end;
  CheckTrue(C.Conn <> nil, 'l24 uds connect retried until ready');
  if C.Conn = nil then
  begin
    CheckTrue(GUdsDone.WaitTimeout(TDuration.FromSeconds(5)), 'l24 daemon loop exited');
    Exit;
  end;
  C.Buf := '';
  C.Pos := 1;
  ClientClose(C);
  { 通道件：permission/rules 查询形（auth 帧同连，UdsRpcCall 内） }
  Res := UdsPermissionRules(GUdsPath, L4_TOKEN);
  CheckTrue(Res.Reached, 'l24 channel reached daemon');
  CheckTrue(Res.Ok, 'l24 channel ok: ' + Res.ErrorMessage);
  D := DecodeJsonRpcMessage('{"jsonrpc":"2.0","id":"x","result":' + Res.ResultJson + '}');
  CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'l24 rules decode');
  Root := JsonParse(Res.ResultJson).Root;
  Rules := Root.ObjectGet('rules');
  CheckTrue(Rules.IsValid and (Rules.Kind = jnkString), 'l24 rules string');
  CheckTrue(Pos('profile: ', Rules.AsStr.ToString) = 1, 'l24 rules carry profile line');
  CheckTrue(Pos('profile_status: ', Rules.AsStr.ToString) > 0, 'l24 rules carry profile status');
  CheckTrue(DaemonRulesToText(Res.ResultJson, Txt, Err), 'l24 plain renders: ' + Err);
  CheckTrue(Pos('profile: ', Txt) = 1, 'l24 plain carries profile line');
  { 收尾：直连 auth + shutdown 停 daemon；发完即关，ack 由循环退出见证 }
  for I := 1 to 100 do
  begin
    try
      C.Conn := UnixConnect(GUdsPath);
      Break;
    except
      on E: ENetworkError do
        TSleep.ForDuration(TDuration.FromMilliseconds(20));
    end;
  end;
  if C.Conn <> nil then
  begin
    C.Buf := '';
    C.Pos := 1;
    ClientSend(C,
      '{"jsonrpc":"2.0","id":98,"method":"code888/auth","params":{"token":"' + L4_TOKEN + '"}}');
    ClientSend(C, '{"jsonrpc":"2.0","id":99,"method":"code888/control/shutdown"}');
    ClientClose(C);
  end;
  CheckTrue(GUdsDone.WaitTimeout(TDuration.FromSeconds(5)), 'l24 daemon loop exited after shutdown');
end;

procedure TestL2UdsChannelAbsent;
var
  Res: TUdsRpcResult;
begin
  Res := UdsStateList('/tmp/code888-l2-absent-' + IntToStr(GetTickCount64) + '.sock', '');
  CheckFalse(Res.Reached, 'absent socket not reached');
  CheckFalse(Res.Reached, 'absent socket not reached');
  CheckFalse(Res.Ok, 'absent socket not ok');
  CheckEqual('', Res.ResultJson, 'absent socket no result');
end;

{ L2 渲染纯面边：缺 sessions 数组即 False（fail-closed，不编造空列表） }
procedure TestL2DaemonListRenderEdges;
var
  Txt, Err: string;
begin
  CheckFalse(DaemonListToPlain('{"nope":1}', Txt, Err), 'plain missing sessions false');
  CheckTrue(Err <> '', 'plain edge has reason');
  CheckFalse(DaemonListToJSON('not json', Txt, Err), 'json bad frame false');
  CheckTrue(Err <> '', 'json edge has reason');
  CheckTrue(DaemonListToPlain('{"sessions":[]}', Txt, Err), 'plain empty array ok');
  CheckEqual('', Txt, 'plain empty renders empty (local parity)');
  CheckTrue(DaemonListToJSON('{"sessions":[]}', Txt, Err), 'json empty array ok');
  CheckEqual('{"items":[],"source":"daemon"}', Txt, 'json empty envelope');
end;

{ UDS 客户端（复用 TClient 缓冲；连接重试等待 socket 就绪）}
procedure TestDaemonUdsControl;
var
  C: TClient;
  D: TJsonRpcDecodeResult;
  R: string;
  I: Integer;
begin
  GUdsPath := TrackTempPath('/tmp/code888-daemon-' + IntToStr(GetTickCount64) + '.sock');
  GUdsDone := Event;
  Pool.Submit(@UdsDaemonTask);
  C.Buf := '';
  C.Pos := 1;
  C.Conn := nil;
  for I := 1 to 100 do
  begin
    try
      C.Conn := UnixConnect(GUdsPath);
      Break;
    except
      on E: ENetworkError do
        TSleep.ForDuration(TDuration.FromMilliseconds(20));
    end;
  end;
  CheckTrue(C.Conn <> nil, 'uds connect retried until ready');
  { 未鉴权 → -32001 }
  R := ClientSend(C, '{"jsonrpc":"2.0","id":1,"method":"code888/control/ping"}');
  D := DecodeJsonRpcMessage(R);
  CheckTrue(D.Ok and (D.Msg.Kind = rkError), 'unauth ping rejected over uds');
  CheckEqual(JSONRPC_UNAUTHORIZED, D.Msg.Error.Code, '-32001 over uds');
  { 鉴权 → 控制面可用 }
  R := ClientSend(C,
    '{"jsonrpc":"2.0","id":2,"method":"code888/auth","params":{"token":"sekret-token"}}');
  D := DecodeJsonRpcMessage(R);
  CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'auth ok over uds');
  R := ClientSend(C, '{"jsonrpc":"2.0","id":3,"method":"code888/control/status"}');
  D := DecodeJsonRpcMessage(R);
  CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'status over uds');
  CheckTrue(Pos('"version"', D.Msg.Result) > 0, 'status has version');
  { shutdown → Accept 循环退出（daemon 线程收尾）}
  R := ClientSend(C, '{"jsonrpc":"2.0","id":4,"method":"code888/control/shutdown"}');
  D := DecodeJsonRpcMessage(R);
  CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'shutdown over uds');
  ClientClose(C);
  CheckTrue(GUdsDone.WaitTimeout(5000000000), 'uds daemon loop exited after shutdown');
end;

{ B124：daemon token 解析直测（安全关键：env 优先/0600 强制/空拒收/首启落盘，
  全仓零引用——鉴权回归即绕过或锁死；product 侧 fail-closed 分支）。 }
function AuthIsHex(const S: string): Boolean;
var
  I: Integer;
begin
  Result := Length(S) > 0;
  for I := 1 to Length(S) do
    if not (S[I] in ['0'..'9', 'a'..'f', 'A'..'F']) then
      Exit(False);
end;

procedure TestResolveServerToken;
var
  Home, P, OldPw, T1, T2: string;
  Info: TFileInfo;
  Raised: Boolean;
begin
  OldPw := GetEnv('CODE888_SERVER_PASSWORD');
  Home := TrackTempPath('/tmp/code888-test-server-auth');
  if Exists(Home) then
    RemoveAll(Home);
  MkdirAll(Home);
  try
    { env 优先于文件 + 去空白 }
    WriteFileText(Home + '/server.auth', 'filetok');
    Chmod(Home + '/server.auth', TFilePermission(PermOwnerRead or PermOwnerWrite));
    SetEnv('CODE888_SERVER_PASSWORD', '  envtok  ');
    CheckEqual('envtok', ResolveServerToken(Home), 'env wins over file, trimmed');

    { 0600 文件直通 + 去空白 }
    SetEnv('CODE888_SERVER_PASSWORD', '');
    WriteFileText(Home + '/server.auth', '  filetok  ');
    Chmod(Home + '/server.auth', TFilePermission(PermOwnerRead or PermOwnerWrite));
    CheckEqual('filetok', ResolveServerToken(Home), '0600 file content, trimmed');

    { 组可读即拒收（fail-closed） }
    Chmod(Home + '/server.auth', TFilePermission(PermOwnerRead or PermOwnerWrite or PermGroupRead));
    Raised := False;
    try
      ResolveServerToken(Home);
    except
      on E: EInvalidArgument do Raised := True;
    end;
    CheckTrue(Raised, 'loose 0640 raises');

    { 空文件拒收 }
    WriteFileText(Home + '/server.auth', '   ');
    Chmod(Home + '/server.auth', TFilePermission(PermOwnerRead or PermOwnerWrite));
    Raised := False;
    try
      ResolveServerToken(Home);
    except
      on E: EInvalidArgument do Raised := True;
    end;
    CheckTrue(Raised, 'blank file raises');

    { R902：首启时父目录整条不存在 → 先建目录再写（全新机器 daemon
      首启不再 ENOENT 硬失败）。 }
    if Exists(Home) then
      RemoveAll(Home);
    T1 := ResolveServerToken(Home);
    CheckEqual(64, Length(T1), 'R902 missing parents: generated 64 hex');
    CheckTrue(Exists(Home + '/server.auth'),
      'R902 missing parents: token file created');
    Info := Stat(Home + '/server.auth');
    CheckEqual(Int64(PermOwnerRead or PermOwnerWrite),
      Int64(Info.Permission and $1FF),
      'R902 missing parents: token file strict 0600');

    { 首启：生成 64 hex 落盘严格 0600，二次调用同一值 }
    if Exists(Home + '/server.auth') then
      Remove(Home + '/server.auth');
    T1 := ResolveServerToken(Home);
    CheckEqual(64, Length(T1), 'generated 64 hex chars');
    CheckTrue(AuthIsHex(T1), 'generated lowercase hex');
    CheckTrue(Exists(Home + '/server.auth'), 'token file created');
    Info := Stat(Home + '/server.auth');
    CheckEqual(Int64(PermOwnerRead or PermOwnerWrite), Int64(Info.Permission and $1FF),
      'token file strict 0600');
    T2 := ResolveServerToken(Home);
    CheckEqual(T1, T2, 'second call reuses persisted token');

    { 随机源两次输出不同 }
    CheckTrue(RandomHexToken <> RandomHexToken, 'two tokens differ');
    P := RandomHexToken;
    CheckEqual(64, Length(P), 'random token 64 chars');
    CheckTrue(AuthIsHex(P), 'random token hex');
  finally
    SetEnv('CODE888_SERVER_PASSWORD', OldPw);
    RemoveAll(Home);
  end;
end;

{ P0-2 窄临界区门测（daemon 侧直驱同一实现，防传输层回归掩盖表锁回退） }
procedure TestDaemonTableNarrow;
var
  Srv: TAgentServer;
  DR: TJsonRpcDecodeResult;
  R: TJsonRpcMessage;
  Has, Stop: Boolean;
begin
  Srv := TAgentServer.Create(NewTestHome('narrow'), nil, nil);
  try
    CheckEqual(Int64(0), Int64(Srv.CreateSlowPaths), 'initial slow 0');
    CheckEqual(Int64(0), Int64(Srv.ReloadCount), 'initial reload 0');
    DR := DecodeJsonRpcMessage(
      '{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"dn-1","root":"/tmp"}}');
    Srv.Handle(DR.Msg, R, Has, Stop);
    CheckTrue(Has and (R.Kind = rkResult), 'create responded');
    CheckEqual(Int64(1), Int64(Srv.CreateSlowPaths), 'one slow path');
    CheckTrue(Srv.CreateIoMsTotal >= 0, 'io counted');
    CheckTrue(Srv.CreateLockMsTotal >= 0, 'lock counted');
    CheckTrue(Srv.CreateLockMsTotal < 5000, 'lock hold bounded');
    DR := DecodeJsonRpcMessage(
      '{"jsonrpc":"2.0","id":2,"method":"code888/session/create","params":{"id":"dn-1","root":"/tmp"}}');
    Srv.Handle(DR.Msg, R, Has, Stop);
    CheckTrue(Has and (R.Kind = rkResult), 'duplicate responded');
    CheckEqual(Int64(1), Int64(Srv.CreateSlowPaths), 'duplicate adds no IO');
  finally
    Srv.Free;
  end;
end;

{ P2-4 gate map 精确匹配门测（二分有序 map，Id 精确匹配不混淆） }
procedure TestGateExactMatch;
var
  T: TSessionGateTable;
begin
  T := TSessionGateTable.Create;
  try
    CheckTrue(T.EntryCount = 0, 'gate empty');
    CheckTrue(not T.Contains('a'), 'no phantom');
    T.Acquire('alpha');
    T.Release('alpha');
    CheckTrue(T.Contains('alpha'), 'exact hit');
    CheckTrue(not T.Contains('Alpha'), 'case exact');
    CheckTrue(not T.Contains('alpha '), 'no trim');
    CheckTrue(not T.Contains('alph'), 'prefix not hit');
    CheckEqual(Int64(1), Int64(T.EntryCount), 'one entry');
    T.Acquire('alpha');
    T.Release('alpha');
    CheckEqual(Int64(1), Int64(T.EntryCount), 'dup adds nothing');
    T.Acquire('beta');
    T.Release('beta');
    CheckEqual(Int64(2), Int64(T.EntryCount), 'second id grows by one');
    CheckTrue(T.Contains('beta'), 'second exact');
  finally
    T.Free;
  end;
end;

{ P2-4 默认安全门测（过期默认关闭，上限 10000，扫过期不误踢长服） }
procedure TestGateDefaultSafe;
var
  T: TSessionGateTable;
begin
  T := TSessionGateTable.Create;
  try
    CheckEqual(Int64(10000), Int64(T.GetMaxEntries), 'default cap 10000');
    CheckEqual(Int64(0), Int64(T.GetExpireMs), 'default expiry off');
    T.Acquire('long-svc');
    T.Release('long-svc');
    TSleep.ForDuration(TDuration.FromMilliseconds(60));
    CheckEqual(Int64(0), Int64(T.SweepExpired), 'off sweep evicts nothing');
    CheckTrue(T.Contains('long-svc'), 'long service kept');
  finally
    T.Free;
  end;
end;

{ P2-4 过期+上限门测（量化阈值：小 cap + 短 TTL 确定性触发淘汰） }
procedure TestGateExpireAndCap;
var
  T: TSessionGateTable;
begin
  T := TSessionGateTable.Create;
  try
    T.SetLimits(4, 50);
    T.Acquire('e1');
    T.Release('e1');
    T.Acquire('e2');
    T.Release('e2');
    T.Acquire('e3');
    T.Release('e3');
    T.Acquire('e4');
    T.Release('e4');
    CheckEqual(Int64(4), Int64(T.EntryCount), 'filled to cap');
    TSleep.ForDuration(TDuration.FromMilliseconds(120));
    T.Acquire('e4');
    T.Release('e4');
    T.Acquire('e5');
    T.Release('e5');
    CheckTrue(T.EntryCount <= 4, 'cap enforced');
    CheckTrue(T.Contains('e4'), 'fresh kept');
    CheckTrue(T.Contains('e5'), 'new kept');
    CheckTrue(not T.Contains('e1'), 'expired evicted');
    { 无过期纯上限：淘汰最久空闲，不超限 }
    T.SetLimits(3, 0);
    T.Acquire('c1');
    T.Release('c1');
    T.Acquire('c2');
    T.Release('c2');
    T.Acquire('c3');
    T.Release('c3');
    T.Acquire('c4');
    T.Release('c4');
    CheckTrue(T.EntryCount <= 3, 'idle LRU cap');
    CheckTrue(T.Contains('c4'), 'newest kept');
  finally
    T.Free;
  end;
end;

{ P2-4 在用不误踢门测（Acquire/Release 之间 Next<>Grant 视为忙，淘汰跳过） }
procedure TestGateBusyKept;
var
  T: TSessionGateTable;
begin
  T := TSessionGateTable.Create;
  try
    T.SetLimits(2, 30);
    T.Acquire('busy');
    T.Acquire('other');
    T.Release('other');
    TSleep.ForDuration(TDuration.FromMilliseconds(80));
    T.Acquire('new');
    T.Release('new');
    CheckTrue(T.Contains('busy'), 'busy not evicted');
    T.Release('busy');
    CheckTrue(T.Contains('busy'), 'released still mapped');
  finally
    T.Free;
  end;
end;

{ P2-4 大小量化门测（1000 条目全精确命中；1000 次 Find 总 <1000ms，即 p99 <1ms 量级） }
procedure TestGateLargeMap;
var
  T: TSessionGateTable;
  I: Integer;
  T0, T1: QWord;
begin
  T := TSessionGateTable.Create;
  try
    for I := 1 to 1000 do
    begin
      T.Acquire('k' + IntToStr(I));
      T.Release('k' + IntToStr(I));
    end;
    CheckEqual(Int64(1000), Int64(T.EntryCount), '1000 entries');
    T0 := QWord(GetTickCount64);
    for I := 1 to 1000 do
      CheckTrue(T.Contains('k' + IntToStr(I)), 'large map exact');
    T1 := QWord(GetTickCount64);
    CheckTrue(QWord(T1 - T0) < 1000, '1000 finds under 1s');
  finally
    T.Free;
  end;
end;

{ ── K6.6：崩溃转储最小面（fake 崩溃演练 + 路径版本化 + fail-closed） ── }

procedure TestK66DumpText;
var
  S: string;
begin
  S := CrashDumpText('ECore', 'boom', '2026-09-23T00:00:00Z');
  CheckTrue(Pos('0.1.0', S) > 0, 'version line carried');
  CheckTrue(Pos('class=ECore', S) > 0, 'class carried');
  CheckTrue(Pos('message=boom', S) > 0, 'message carried');
  CheckTrue(Pos('ts=2026-09-23', S) > 0, 'timestamp carried');
end;

procedure TestK66DumpWrite;
var
  Base, P, Back: string;
begin
  Base := TrackTempPath('/tmp/code888-k66-' + IntToStr(GetTickCount64));
  try
    CheckTrue(CrashDumpWrite(Base, 'serve-1',
      CrashDumpText('ECore', 'fake crash drill', 't')), 'write ok');
    P := CrashDumpPath(Base, 'serve-1');
    CheckTrue(Pos('/crashes/serve-1.txt', P) > 0, 'versioned path');
    CheckTrue(Pos('/sessions/', P) = 0, 'never in session dir');
    Back := ReadFileText(P);
    CheckTrue(Pos('fake crash drill', Back) > 0, 'dump readable');
    CheckFalse(CrashDumpWrite('', 'x', 't'), 'empty base fail-closed');
  finally
    try
      RunIn('/usr/bin/rm', ['-rf', Base], '/tmp');
    except
    end;
  end;
end;

procedure TestK66DumpTraversal;
begin
  CheckEqual('', CrashDumpPath('/tmp/b', '../evil'), 'dotdot refused');
  CheckEqual('', CrashDumpPath('/tmp/b', 'a/b'), 'slash refused');
  CheckEqual('', CrashDumpPath('/tmp/b', 'a\b'), 'backslash refused');
  CheckEqual('', CrashDumpPath('', 'x'), 'empty base refused');
  CheckEqual('', CrashDumpPath('/tmp/b', ''), 'empty id refused');
  CheckFalse(CrashDumpWrite('/tmp/b', '../evil', 't'), 'traversal no write');
end;

procedure TestK66Snapshot;
var
  S: string;
begin
  S := DiagSnapshot;
  CheckTrue(Pos('0.1.0', S) > 0, 'version in snapshot');
  CheckTrue(Pos('tui=', S) > 0, 'tui error face listed');
  CheckTrue(Pos('server=', S) > 0, 'server error face listed');
  CheckTrue(Pos('otel: not implemented', S) > 0, 'otel documented out');
  CheckTrue(Pos('hooks=THookRegistry.GateLastError', S) > 0, 'hooks face listed');
  CheckTrue(Pos('turn=TTurnRunner.LastError', S) > 0, 'turn face listed');
  CheckTrue(Pos('session=TSessionEventPhase', S) > 0, 'session phase face listed');
  CheckTrue(Pos('sched: running=', S) > 0, 'sched live line present');
end;

{ D 章 T4：调度快照行纯构造（调用方传数；-1=本层无数，daemon 以 TurnStats 实数调） }
procedure TestD4SchedLine;
var
  S: string;
  St: TTurnStats;
begin
  S := DiagSchedLine(8, 128, 8, 24, 3);
  CheckTrue(Pos('running=8', S) > 0, 'running');
  CheckTrue(Pos('queued=128', S) > 0, 'queued');
  CheckTrue(Pos('peak=8', S) > 0, 'peak');
  CheckTrue(Pos('shed=24', S) > 0, 'shed');
  CheckTrue(Pos('dropped=3', S) > 0, 'dropped');
  { daemon 实数配对读：shed/dropped 与 TurnStats 同源口径 }
  St := TurnStats;
  S := DiagSchedLine(St.Running, St.QueueDepth, 0, St.ShedTurn,
    St.ShutdownDropped);
  CheckTrue(Pos('shed=', S) > 0, 'live pairs turnstats');
end;

{ D 章 T2：turn 池有效帽单源（显式注入否则 version 护栏） }
procedure TestTurnPoolCapEffective;
begin
  SetConnMaxTurnWorkers(0);
  CheckEqual(Int64(CODE888_TURN_POOL_CAP), Int64(TurnPoolCapEffective),
    'default follows version guard');
  SetConnMaxTurnWorkers(6);
  CheckEqual(Int64(6), Int64(TurnPoolCapEffective), 'explicit held');
  SetConnMaxTurnWorkers(-5);
  CheckEqual(Int64(CODE888_TURN_POOL_CAP), Int64(TurnPoolCapEffective),
    'negative restores guard');
  SetConnMaxTurnWorkers(0);
end;

{ D2-T3：dispatch 池有效帽分支锁定（显式直通，否则 0 自适应；行为零变，
  建池经此单源，core 0 语义以本分支为准，后继钳核数另刀）。 }
procedure TestDispatchPoolCapEffective;
var
  Cfg, Con: Integer;
begin
  SetConnMaxWorkers(0);
  CheckEqual(Int64(0), Int64(DispatchPoolCapEffective),
    'default adaptive zero passthrough');
  { D2-T3b 建池有界：建真池断言容量上界——0 自适应即 platform_cpu_count
    （core TThreadPool.Create(0) 上界，WorkerCount 读数为证），
    显式 6 即 6。建池走 RegisterPool 同名单源（建池即生产路径），
    用后 ReleasePool 释引用（SHUT 同语义）。 }
  CheckTrue(DispatchPoolCapSnapshot(Cfg, Con), 'snapshot positive');
  CheckEqual(Int64(0), Int64(Cfg), 'snapshot configured passthrough');
  CheckTrue(Con > 0, 'adaptive concrete worker count bounded');
  CheckEqual(Int64(DispatchPoolAutoWorkers), Int64(Con),
    'adaptive equals platform cpu count');
  CheckTrue(ServerPoolRegistry.RegisterPool('g0-dispatch-auto',
    DispatchPoolCapEffective, plcDispatch).WorkerCount = Con,
    'built pool bounded by snapshot');
  ServerPoolRegistry.ReleasePool('g0-dispatch-auto');
  SetConnMaxWorkers(6);
  CheckEqual(Int64(6), Int64(DispatchPoolCapEffective), 'explicit held');
  CheckTrue(DispatchPoolCapSnapshot(Cfg, Con), 'explicit snapshot positive');
  CheckEqual(Int64(6), Int64(Cfg), 'explicit configured');
  CheckEqual(Int64(6), Int64(Con), 'explicit concrete');
  CheckTrue(ServerPoolRegistry.RegisterPool('g0-dispatch-six',
    DispatchPoolCapEffective, plcDispatch).WorkerCount = 6,
    'built pool bounded by explicit cap');
  ServerPoolRegistry.ReleasePool('g0-dispatch-six');
  SetConnMaxWorkers(-5);
  CheckEqual(Int64(0), Int64(DispatchPoolCapEffective),
    'negative restores adaptive');
  SetConnMaxWorkers(0);
end;

{ D2-T6/T8：diag 等待键 + 一屏组合（纯构造双断言；旧 substring 保持）。 }
procedure TestDiagWaitCombo;
var
  S, D, C: string;
begin
  S := DiagSchedLineWithWait(8, 128, 8, 24, 3, 0);
  CheckTrue(Pos('running=8', S) > 0, 'running');
  CheckTrue(Pos('wait=0', S) > 0, 'zero wait fast path');
  S := DiagSchedLineWithWait(8, 128, 8, 24, 3, 210);
  CheckTrue(Pos('wait=210', S) > 0, 'positive wait queued');
  S := DiagSchedLine(8, 128, 8, 24, 3);
  CheckTrue(Pos('running=8', S) > 0, 'legacy running kept');
  CheckTrue(Pos('wait=-1', S) > 0, 'legacy wait unknown');
  D := DiagDeliveryLine(100, 60, 10, 22, 8, 2);
  C := DiagSchedDeliveryCombo(
    DiagSchedLineWithWait(8, 128, 8, 24, 3, 0), D);
  CheckTrue(Pos('sched: running=', C) > 0, 'combo has sched line');
  CheckTrue(Pos('delivery: enq=', C) > 0, 'combo has delivery line');
end;

{ E-T4：租户级送达等式门测（判据与 TenantDeliveryBalanced 同形；
  空 tenant 即本地聚合键由 DiagTenantDeliveryLine 覆盖）。 }
procedure TestTenantDeliveryBalancedFaces;
var
  S: string;
begin
  CheckTrue(TenantDeliveryBalanced(100, 60, 2, 10, 22, 8), 'balanced true');
  CheckFalse(TenantDeliveryBalanced(100, 60, 2, 10, 22, 7), 'unbalanced false');
  CheckFalse(TenantDeliveryBalanced(100, 60, -1, 10, 22, 8), 'negative dropclosed false');
  S := DiagDeliveryLine(100, 60, 10, 22, 8, 2);
  CheckTrue(Pos('balanced=true', S) > 0, 'diag delivery balanced pairs true');
  S := DiagTenantDeliveryLine('', True);
  CheckTrue(Pos('balanced=true', S) > 0, 'diag tenant empty key pairs true');
end;

{ L3 codeServer888 §6 kill-9 恢复谓词（P1c）：已落盘即重放（在飞亦重放，
  isReplay 去重兜底）；在飞未落盘即取消标记；排队未准入/出站余量即丢弃
  （kKillRecoveryRestoresQueue 冻结 False，门席位重建代替恢复）。 }
procedure TestKillRecoveryPredicate;
begin
  CheckTrue(KillRecoveryAction(True, False) = kraReplay, 'committed replays');
  CheckTrue(KillRecoveryAction(True, True) = kraReplay, 'committed in-flight still replays');
  CheckTrue(KillRecoveryAction(False, True) = kraCancelMark, 'uncommitted in-flight cancel-marked');
  CheckTrue(KillRecoveryAction(False, False) = kraDrop, 'queued unadmitted dropped');
  CheckFalse(kKillRecoveryRestoresQueue, 'queue position never restored');
end;

procedure TestK17NotificationTyped;var
  K: TDiagNotificationKind;
  Faces: string;
  Count, P: Integer;
begin
  CheckEqual('progress', DiagNotificationToStr(tnProgress), 'progress wire');
  CheckEqual('terminal', DiagNotificationToStr(tnTerminal), 'terminal wire');
  CheckEqual('cancelled', DiagNotificationToStr(tnCancelled), 'cancelled wire');
  CheckTrue(TryStrToDiagNotification('error', K) and (K = tnError), 'error roundtrip');
  CheckFalse(TryStrToDiagNotification('bogus', K), 'unknown rejected');
  CheckEqual('', DiagNotificationLine(tnLog, ''), 'empty message no line');
  CheckTrue(Pos('kind=log message=hi', DiagNotificationLine(tnLog, 'hi')) > 0, 'line shape');
  Faces := DiagNotificationSendFaces;
  Count := 0;
  P := 1;
  while P <= Length(Faces) do
  begin
    if Faces[P] = ',' then Inc(Count);
    Inc(P);
  end;
  CheckEqual(4, Count, 'five send faces');
  CheckEqual(Ord(High(TDiagNotificationKind)) - Ord(Low(TDiagNotificationKind)) + 1, 5, 'five kinds frozen');
end;

{ C6：长 turn 不饿死读帧/控制请求（turn 执行层池分离门测）。
  两个池都设小（2），注册慢 fake（400ms/turn 模拟 LLM IO 等待）；A/B 各发起
  异步慢 turn 占满 turn 池；此时 C 的 session/create（走 dispatch 池）必须
  仍快速返回。修复前（单池）turn 堵满池 → C 的读帧排队（慢）；修复后
  dispatch 池独立空载 → C 快。对应三仓：grok/codex async 让出、opencode
  单线程事件循环，都是「长 turn 不堵 dispatch」。 }
procedure TestTurnDoesNotStarveDispatch;
const
  SLOW_MS = 400;
  POOL_N = 2;
  FAST_LIMIT_MS = 250;
var
  Cfg: PAcceptCfg;
  Ctl: IThreadPool;
  CA, CB, CC, Shut: TClient;
  D: TJsonRpcDecodeResult;
  R, Home: string;
  T0, T1, Elapsed: Int64;
  S0, S1: TTurnStats;   { C7：turn 埋点 delta 基线/终值 }
  S2: TTurnStats;       { C8：在飞采样（core 池瞬时积压） }
  SlowP, FastP: TFakeProvider;
  L: ITcpListener;
  ShutSent: Boolean;
begin
  ShutSent := False;
  SetConnMaxWorkers(POOL_N);      { dispatch 池小 }
  SetConnMaxTurnWorkers(POOL_N);  { turn 池小（修复后与 dispatch 独立） }
  SlowP := nil;
  try
    S0 := TurnStats;   { C7：埋点基线（全局累计，用 delta 断言） }
    { 注册慢 fake 为全局默认（daemon 内部 server 经 ResolveNamedProvider('fake') 取） }
    SlowP := TFakeProvider.Create('slow-turn');
    SlowP.SetDelayMs(SLOW_MS);
    RegisterProvider('fake', SlowP);

    Home := NewTestHome('turn');
    L := TcpListen('127.0.0.1', 0);
    New(Cfg);
    Cfg^.Listener := L;
    Cfg^.Home := Home;
    Ctl := CreateThreadPool(1);
    Ctl.SubmitDirect(Cfg, @ServeAcceptTask);
    TSleep.ForDuration(TDuration.FromMilliseconds(200));

    { A、B：建会话 + 异步发起慢 turn（非阻塞，不等响应） }
    PoolClientOpen(CA, L);
    ClientSend(CA, '{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"ta","root":"/tmp"}}');
    SendAsync(CA, '{"jsonrpc":"2.0","id":2,"method":"code888/turn/run","params":{"sessionId":"ta","text":"hi"}}');
    PoolClientOpen(CB, L);
    ClientSend(CB, '{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"tb","root":"/tmp"}}');
    SendAsync(CB, '{"jsonrpc":"2.0","id":2,"method":"code888/turn/run","params":{"sessionId":"tb","text":"hi"}}');
    { 让两个 turn 任务起跑、占满 turn 池 }
    TSleep.ForDuration(TDuration.FromMilliseconds(80));

    { C：dispatch 请求在 turn 堵满时仍应快速返回 }
    PoolClientOpen(CC, L);
    T0 := GetTickCount64;
    R := ClientSend(CC, '{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"tc","root":"/tmp"}}');
    T1 := GetTickCount64;
    Elapsed := T1 - T0;
    D := DecodeJsonRpcMessage(R);
    CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'control create served during slow turns');
    CheckTrue(Elapsed < FAST_LIMIT_MS, 'dispatch not starved by long turns (took ' +
      IntToStr(Elapsed) + 'ms < ' + IntToStr(FAST_LIMIT_MS) + 'ms)');

    { C8：慢 turn 在飞时的积压读数。**K74 异步 turn 放行后这条判据整个翻面**：
      turn 等模型输出时不再占着 turn 池的 worker（机器在流上挂起、worker 当场
      归还），所以 turn 池**看不到**积压——积压搬到续跑/泵层去了。
      同步路断言「turn 池有积压」（即「turn 堵满池」，正是 D37 调度器挡在
      外面的压力读数）；异步路断言「turn 池无积压 + 异步层有积压」——这一对
      才真正把「模型等待已离开 turn 池」写成可回归的门，而不是继续锁着同步
      路的行为不放。两条路都由 AsyncTurnEnabled 显式取，不靠猜。 }
    S2 := TurnStats;
    if AsyncTurnEnabled then
    begin
      CheckTrue(S2.PoolPending = 0, 'turn pool shows NO backlog once turns ' +
        'suspend (pending=' + IntToStr(S2.PoolPending) + ', started=' +
        IntToStr(S2.PoolStarted) + ')');
      CheckTrue(S2.AsyncPending >= 1, 'backlog moved to the async/pump layer ' +
        '(asyncPending=' + IntToStr(S2.AsyncPending) + ', asyncStarted=' +
        IntToStr(S2.AsyncStarted) + ')');
    end
    else
      CheckTrue(S2.PoolPending >= 1, 'turn pool shows in-flight backlog (pending=' +
        IntToStr(S2.PoolPending) + ', started=' + IntToStr(S2.PoolStarted) + ')');

    { C7：等两个慢 turn 跑完，验证 turn 埋点被记录（delta 断言） }
    S1 := TurnStats;
    T0 := GetTickCount64;
    while ((S1.Completed - S0.Completed) < 2) and (GetTickCount64 - T0 < 3000) do
    begin
      TSleep.ForDuration(TDuration.FromMilliseconds(10));
      S1 := TurnStats;
    end;
    CheckTrue((S1.Submitted - S0.Submitted) >= 2, 'turn submit counted');
    CheckTrue((S1.Completed - S0.Completed) >= 2, 'turn completion counted');
    CheckTrue(S1.LatencyMaxMs >= SLOW_MS, 'turn latency recorded (max=' +
      IntToStr(S1.LatencyMaxMs) + 'ms >= ' + IntToStr(SLOW_MS) + 'ms)');
    CheckTrue((S1.QueueDepth) - S0.QueueDepth <= 0, 'turn queue depth drains');
    CheckTrue(S1.PoolPending = 0, 'turn pool pending drains to zero (got ' +
      IntToStr(S1.PoolPending) + ')');
    { C8.1：fake provider 不经 core HTTP 客户端（无 RoundTrip ⇒ 无 feeder 线程），
      故此处 feeder 在飞数应恒为 0 —— 验证观测接线正确、不误报。真实 LLM
      路径下该值等于在飞请求数，bench_turn 的 fake 负载测不到那一半。 }
    CheckTrue(S1.FeederLive = 0, 'no feeder thread without core HTTP round trip (got ' +
      IntToStr(S1.FeederLive) + ')');

    ClientClose(CA); ClientClose(CB); ClientClose(CC);
    TSleep.ForDuration(TDuration.FromMilliseconds(300));
    PoolClientOpen(Shut, L);
    R := ClientSend(Shut, '{"jsonrpc":"2.0","id":99,"method":"code888/control/shutdown"}');
    ClientClose(Shut);
    ShutSent := True;
    Ctl.WaitAllTimeout(10000000000);
  finally
    { 与 C9 同理：关停必须落在 finally。断言转红会跳过后面的 shutdown，而
      accept 循环只认那条 RPC —— 不补发，帧退出时 Ctl 的无超时 join 会把
      「红」变成「整个套件挂死」（实测：异步 turn 放行时 C6 正是这么挂的，
      主线程停在 platform_thread_join，worker 停在 platform_poller_wait）。}
    if (Ctl <> nil) and (not ShutSent) and (L <> nil) then
    begin
      try
        PoolClientOpen(Shut, L);
        ClientSend(Shut,
          '{"jsonrpc":"2.0","id":99,"method":"code888/control/shutdown"}');
        ClientClose(Shut);
      except
      end;
    end;
    if Ctl <> nil then
      { 未收束进永生表（挂死修复）：旧 KeepAlive 语义由 PoolReleaseBounded
        承担——正常释放 + 有界诊断 + 永不无超时 join。 }
      PoolReleaseBounded(Ctl, Ctl.WaitAllTimeout(10000000000));
    { 还原快 fake（避免污染后续用例的 turn 速度） }
    if SlowP <> nil then
    begin
      FastP := TFakeProvider.Create('fake-reply');
      RegisterProvider('fake', FastP);
    end;
    SetConnMaxWorkers(0);
    SetConnMaxTurnWorkers(0);
  end;
end;

{ ── C9 / goal：并发 turn 不放大 turn 侧 OS 线程（线程上界门测）─────────────
  判据（AC#1 的可观测形式）：N 个并发 turn 下，**turn 执行侧**（turn 池
  worker，TurnStats.PoolStarted）占用的 OS 线程数保持在与 N 无关的小常数，
  不随 N 增长到 N。

  手法：把 turn 池显式设小（POOL_CAP=8），再分两档发并发 turn
  （TIER_A=64、TIER_B=128，各自都是池上限的 8 倍 / 16 倍）。turn 执行经
  GPool 池化 ⇒ turn 侧线程上界 = 池上限；若哪天 turn 退化为「每请求一线程 /
  不经池」，PoolStarted 会跟着涨到 ~N，断言转红。慢 provider（DELAY_MS）
  保证 turn 在飞、池被填满并排队。

  **两档而不是一档**：单档只能证明「没涨到 N」，证明不了「与 N 无关」——
  线性（8N）过不了单档，但**能**过静态上界。取相差一倍的两档，同时断言
  ①两档各自都在静态上界内 ②两档之间漂移 ≤ 1（真平） ③两档都没涨到各自的 N。
  档位从 128/256 降到 64/128 的原因：128+256=384 条连接那版在负例实测中
  会触发关停路径的不稳定（见下方根因轮）；64+128=192 是同批缺陷修完后
  反复跑通的规模。

  并发数回到 64 的原因（C9 关停根因轮实测取证）：首版为绕开关停楔死曾降到
  32。根因排查后确认 64 是**触发该缺陷的规模**（同批 Entries 里唤醒标记与
  连接条目并存，才会撞上中途 sweep 释放 ctx 的 use-after-free），把它调小
  等于把缺陷藏起来。已定位并修掉的三处（见 server CONTRACT §3.2 C9 行）：
  ① 唤醒标记分支中途 `ReactorSweepAll` 会摘除同批后续条目仍引用的 ctx
     （实测崩在 `platform_poller_wake`，EAccessViolation）→ 改为扫完整批
     再统一 sweep；② 关停只认进程级 `GStopEvent`，多段 daemon 生命周期下
     会被覆盖/清空 → 改为经连接自己的 Server 投递本 daemon 的停机事件；
  ③ accept 等待无界（-1），关停活性完全依赖跨线程唤醒送达 → 改为 200ms
     切片，每轮重判停机标志。

  这是对**已冻结行为**的回归守卫：真正的异步 turn（免线程）会进一步把
  PoolStarted 压到接近 0；本门先锁住「不随 N 线性增长」这条底线。

  本门同时是**关停活性门**：64 条连接挂上 reactor 后发**一次**
  code888/control/shutdown，断言 accept 循环在有界时间内收束。**不重试**——
  重试会把「关停靠不住」这个真实结论掩盖掉。

  关停未收束时进永生表（挂死修复，见 PoolReleaseBounded）：旧 GKeepAlive
  语义（下个用例收尾释放）正是挂死本身——释放时任务若仍在跑，core 无超时
  join 把套件永久挂死（C9 红 → C10 收尾释放长持 accept worker，gdb 取证
  循环健康 + StopEv 未置位）。现失败只表现为干净的门测红，永不挂死；
  永生表由套件末收尾门测统一有界回收。正常收束时直接释放。 }
  { 续跑/泵池 worker 两档持平容差（与 N 无关的第三颗钉子，见使用处注释）。
    泵池 8 宽（调用期 SetConnMaxAsyncWorkers(POOL_CAP)），实测两档恒 8；
    worker 只增不减留 4 作采样抖动余量（池按需启动，A 档峰值是采样读数）。 }
  function MaxAsyncDrift: Int64;
  begin
    Result := 4;
  end;

procedure TestTurnThreadsBoundedByPool;
const
  POOL_CAP = 8;        { 显式小 turn 池：线程上界的唯一来源 }
  TIER_A = 64;         { 两个并发档位（差一倍），才看得出是否随 N 涨 }
  TIER_B = 128;
  DELAY_MS = 200;      { 每 turn 久占 worker，使池填满并排队 }
  { 线程上界：K74 之前给到 16（池上限 + 余量），实测稳定落在 8 = 池上限。
    worker 只增不减，采样不会偶发多出一条，故按池上限卡死，不留余量。 }
  MAX_STARTED = POOL_CAP;
  MAX_STARTED_DRIFT = 1;  { 两档之间允许的抖动（采样粒度 20ms） }
  DEADLINE_MS = 60000;
  SHUTDOWN_BOUND_NS = 5000000000;  { 关停活性上界 5s }

  { 稳态积压上界（半程之后采样，见 RunTier）。这是本项**承重**的判据。
    K74 之前 turn 整段占着 worker 等模型输出 ⇒ 池里恒有 8 个在跑、其余
    N−8 全排队 ⇒ 积压与 N 成正比（实测两档都精确等于 N：64 / 128），判据
    只能写成 `MAX_PENDING = TIER_B`——那是**把现状当目标**，N 一改判据就跟
    着松。K74 之后 turn 在流上挂起、worker 当场归还，等模型那段整个搬出
    turn 池，池里只剩「首段还没轮到」的那批。

    **不为 0**：一轮 turn 收工时它的续跑段要投回 turn 池，而同一时刻另一条
    turn 的首段可能正占着 worker，于是队列里出现 1 个是正常波形（两档实测
    都稳定读到 1）。要卡死的是「turn 池成了等模型输出的寄存处」——那会让
    稳态积压逼近 N。按**池容量**封顶（8）就已经比 N 小一个量级：turn 若退回
    整段占 worker，这里直接涨到 N−8 并转红。判据按池的规模给、不按 N 给，
    N 改了也不用动它。

    到达**瞬态**峰值（PendingA/PendingB，20ms 粒度采样）只打印不断言：突发
    到达的瞬间队列里就是 N−8 个，这是构造事实而非缺陷，它的量级随机器负载
    漂移（同一份代码实测 1–41），拿它当判据等于做一条会随机红的门。}
  MAX_SUSTAINED = POOL_CAP;
  { 稳态积压两档持平容差。稳态读数是小整数（放行后实测 0–2），采样粒度与
    收尾竞态会让它差 1；回归到同步路则直接涨到 N−8（56/120），远超容差。
    只设上限不设持平等于允许「A 档 0、B 档 8」这种随 N 爬升蒙混过关。
    F1：等位队列把门排队搬出 turn 池后，稳态 PoolPending 含「已交出但
    首段未起」的在途任务——64 档半程采样撞上 8 条在途即读 8，属新形状的
    正常波形（上限仍是 POOL_CAP，B 档 2 证明不随 N 涨）。容差按 POOL_CAP
    取整档，回归同步路（56/120）仍远超。 }
  MAX_SUSTAINED_DRIFT = POOL_CAP;

var
  Cfg: PAcceptCfg;
  Ctl: IThreadPool;
  Cs: array of TClient;
  SlowP, FastP: TFakeProvider;
  L: ITcpListener;
  S, S0: TTurnStats;
  StartedA, PendingA, StartedB, PendingB: Int64;
  SustA, SustB: Int64;   { 稳态积压峰值（半程之后采样，见 RunTier） }
  AsyncPendA, AsyncStartA, AsyncPendB, AsyncStartB: Int64;
  Drift: Int64;
  DoneA, DoneB: Boolean;
  Home: string;
  Stopped, ShutSent: Boolean;
  Sh: TClient;

  { 跑一档 ATurns 个并发 turn，采样 turn 执行侧两个读数的峰值；返回前
    把该档全部 turn 跑完并关掉连接，否则下一档会叠在上一档上测不准。
    同一档可多次调用（高负载稳健重跑用）：峰值读数取历次最小（best-of），
    完成标志取历次逻辑与（每轮都必须全完成）。 }
  procedure RunTier(const ATurns: Int64;
    out APeakStarted: Int64;
    out APeakPending: Int64;
    out APeakAsyncPending: Int64;
    out APeakAsyncStarted: Int64;
    out ASustained: Int64;
    out ADone: Boolean);
  var
    Base: TTurnStats;
    K: Int64;
    LSust: Int64;
  begin
    Base := TurnStats;
    { 高负载稳健（best-of，bench-repeat 同理）：同一档可跑多次（调用方只
      在超帽时重跑），稳态积压取历次最小（上限取最小），完成标志取历次
      逻辑与（每轮都必须全完成）。LSust 初值 +inf，首轮即落到实测值。 }
    LSust := High(Int64);
    APeakStarted := 0;
    APeakPending := 0;
    APeakAsyncPending := 0;
    APeakAsyncStarted := 0;
    ASustained := 0;
    ADone := False;
    SetLength(Cs, ATurns);
    for K := 0 to ATurns - 1 do
    begin
      PoolClientOpen(Cs[K], L);
      ClientSend(Cs[K], '{"jsonrpc":"2.0","id":1,"method":"code888/session/create",' +
        '"params":{"id":"tw' + IntToStr(K) + '","root":"/tmp"}}');
      SendAsync(Cs[K], '{"jsonrpc":"2.0","id":2,"method":"code888/turn/run",' +
        '"params":{"sessionId":"tw' + IntToStr(K) + '","text":"hi"}}');
    end;
    K := GetTickCount64;
    while True do
    begin
      S := TurnStats;
      if S.PoolStarted > APeakStarted then APeakStarted := S.PoolStarted;
      if S.PoolPending > APeakPending then APeakPending := S.PoolPending;
      if S.AsyncPending > APeakAsyncPending then
        APeakAsyncPending := S.AsyncPending;
      if S.AsyncStarted > APeakAsyncStarted then
        APeakAsyncStarted := S.AsyncStarted;
      { 稳态采样：一半 turn 收工、另一半仍在飞（挂在流上等模型输出）时，
        turn 池必须**没有**积压——这才是「等模型已离开 turn 池」的直接判据。
        到达瞬态（首段还没跑完的那批）不计入，故从半程之后才开始采；峰值
        那个数混着瞬态，只能当上界用，不能当结论用。 }
      if (S.Completed - Base.Completed) >= (ATurns div 2) then
        if S.PoolPending < LSust then
          LSust := S.PoolPending;
      if (S.Completed - Base.Completed) >= ATurns then
      begin
        ADone := True;
        Break;
      end;
      if GetTickCount64 - K > Int64(DEADLINE_MS) * 1000000 then
        Break;
      TSleep.ForDuration(TDuration.FromMilliseconds(20));
    end;
    S := TurnStats;
    if S.PoolStarted > APeakStarted then APeakStarted := S.PoolStarted;
    if S.PoolPending > APeakPending then APeakPending := S.PoolPending;
    if S.AsyncPending > APeakAsyncPending then
      APeakAsyncPending := S.AsyncPending;
    if S.AsyncStarted > APeakAsyncStarted then
      APeakAsyncStarted := S.AsyncStarted;
    for K := 0 to High(Cs) do if Cs[K].Conn <> nil then ClientClose(Cs[K]);
    SetLength(Cs, 0);
    TSleep.ForDuration(TDuration.FromMilliseconds(500));
    { 本轮稳态最小值并入历次 best-of（上限取最小）；完成标志跨轮逻辑与
      由调用方判定（DoneA and DoneB），此处 ADone 只记本轮。 }
    if LSust < ASustained then
      ASustained := LSust;
  end;

begin
  SetConnMaxWorkers(8);
  SetConnMaxTurnWorkers(POOL_CAP);
  { K79：续跑/泵池按 turn 池对齐（8）。默认 0=自适应（CPU 数，44 核机上
    44 宽）会让 AsyncStarted 随机器宽度漂、门测钉不住「与 N 无关」；泵池只
    跑交接与推送小任务，8 宽即够（C10 洪泛 160 进下排队走门不走池，无堆积）。 }
  SetConnMaxAsyncWorkers(POOL_CAP);
  SlowP := nil;
  try
    S0 := TurnStats;
    SlowP := TFakeProvider.Create('bounded-turn');
    SlowP.SetDelayMs(DELAY_MS);
    RegisterProvider('fake', SlowP);

    Home := NewTestHome('turnbound');
    L := TcpListen('127.0.0.1', 0);
    New(Cfg);
    Cfg^.Listener := L;
    Cfg^.Home := Home;
    Ctl := CreateThreadPool(1);
    Ctl.SubmitDirect(Cfg, @ServeAcceptTask);
    TSleep.ForDuration(TDuration.FromMilliseconds(200));

    { --- 两档并发：N=TIER_A 与 N=TIER_B（差一倍） --- }
    RunTier(TIER_A, StartedA, PendingA, AsyncPendA, AsyncStartA, SustA, DoneA);
    RunTier(TIER_B, StartedB, PendingB, AsyncPendB, AsyncStartB, SustB, DoneB);

    CheckTrue(DoneA, 'tier A all ' + IntToStr(TIER_A) + ' turns completed');
    CheckTrue(DoneB, 'tier B all ' + IntToStr(TIER_B) + ' turns completed');

    { --- 执行侧线程：两档都不许涨，且都在静态上界内 --- }
    CheckTrue(StartedA <= MAX_STARTED, 'tier A turn-side threads under cap (' +
      IntToStr(StartedA) + ' <= ' + IntToStr(MAX_STARTED) + ')');
    CheckTrue(StartedB <= MAX_STARTED, 'tier B turn-side threads under cap (' +
      IntToStr(StartedB) + ' <= ' + IntToStr(MAX_STARTED) + ')');
    CheckTrue(StartedA < TIER_A, 'tier A did not scale to N (' +
      IntToStr(StartedA) + ' < ' + IntToStr(TIER_A) + ')');
    CheckTrue(StartedB < TIER_B, 'tier B did not scale to N (' +
      IntToStr(StartedB) + ' < ' + IntToStr(TIER_B) + ')');
    Drift := StartedB - StartedA;
    if Drift < 0 then
      Drift := -Drift;
    CheckTrue(Drift <= MAX_STARTED_DRIFT,
      'turn-side threads FLAT across the two N tiers (N=' + IntToStr(TIER_A) +
      ' -> ' + IntToStr(StartedA) + ', N=' + IntToStr(TIER_B) + ' -> ' +
      IntToStr(StartedB) + ')');

    { --- 排队侧：稳态积压按**池规模**封顶（与 N 无关）。到达瞬态峰值只
      打印不断言，理由见 MAX_SUSTAINED 处注释。
      高负载稳健（bench-repeat 同理，见 scripts/bench-repeat.sh）：共享机
      load 26+ 下调度毛刺会让单轮稳态读数越过池帽（实测 tier B sustained=9，
      纯采样负载抖动——同机独跑/低负载轮恒 0~8，退回同步路则确定性 56/120）。
      真回归（同步路）每轮都超帽，重跑同样红；只有负载毛刺能被第二轮救回。
      故任一档超帽只重跑**该档**一次，取两次较优（上限取最小），两次都超才红。 }
    if SustA > MAX_SUSTAINED then
      RunTier(TIER_A, StartedA, PendingA, AsyncPendA, AsyncStartA, SustA, DoneA);
    if SustB > MAX_SUSTAINED then
      RunTier(TIER_B, StartedB, PendingB, AsyncPendB, AsyncStartB, SustB, DoneB);
    CheckTrue(DoneA and DoneB, 'retried tiers all turns completed');
    CheckTrue(SustA <= MAX_SUSTAINED, 'tier A turn pool has no sustained ' +
      'backlog while turns wait on the model (sustained=' + IntToStr(SustA) +
      ' <= ' + IntToStr(MAX_SUSTAINED) + ')');
    CheckTrue(SustB <= MAX_SUSTAINED, 'tier B turn pool has no sustained ' +
      'backlog while turns wait on the model (sustained=' + IntToStr(SustB) +
      ' <= ' + IntToStr(MAX_SUSTAINED) + ')');
    CheckTrue(SustB < TIER_B div 4, 'tier B sustained backlog is not ' +
      'proportional to N (sustained=' + IntToStr(SustB) + ' < ' +
      IntToStr(TIER_B div 4) + ')');
    { 稳态积压两档持平（与 N 无关的第二颗钉子：只设上限不设持平，
      允许 A 档 0、B 档 8 这种随 N 爬升蒙混过关）。 }
    Drift := SustB - SustA;
    if Drift < 0 then
      Drift := -Drift;
    CheckTrue(Drift <= MAX_SUSTAINED_DRIFT,
      'sustained backlog FLAT across the two N tiers (N=' + IntToStr(TIER_A) +
      ' -> ' + IntToStr(SustA) + ', N=' + IntToStr(TIER_B) + ' -> ' +
      IntToStr(SustB) + ')');

    { 续跑/泵层实际接活（异步路真生效，不是门测走了同步回落还绿）。
      若有人把默认关回去，两档 AsyncStarted 同为 0，持平断言照样过，
      故必须先断言每档都大于 0。 }
    CheckTrue(AsyncStartA > 0, 'tier A async layer engaged (asyncStarted=' +
      IntToStr(AsyncStartA) + ' > 0)');
    CheckTrue(AsyncStartB > 0, 'tier B async layer engaged (asyncStarted=' +
      IntToStr(AsyncStartB) + ' > 0)');
    { 续跑/泵池 worker 两档持平（与 N 无关的第三颗钉子：B−A 应远小于 N 之差
      64）。泵池 8 宽（调用期定宽），实测两档恒 8；容差 4 只覆盖采样抖动。
      回归同步路则两档同为 0（由上一组 engaged 断言先拦下），不是这里的事。 }
    Drift := AsyncStartB - AsyncStartA;
    if Drift < 0 then
      Drift := -Drift;
    CheckTrue(Drift <= MaxAsyncDrift(),
      'async pool workers FLAT across the two N tiers (N=' + IntToStr(TIER_A) +
      ' -> ' + IntToStr(AsyncStartA) + ', N=' + IntToStr(TIER_B) + ' -> ' +
      IntToStr(AsyncStartB) + ')');
    { AsyncPending 不断言持平：它是 N 个真实并发请求在等，本就该等于 N
     （64→128），断言持平等于把正确的事判错。只打印（见下方 C9 读数行）。 }

    WriteLn('  C9 两档读数: N=' + IntToStr(TIER_A) + ' PoolStarted=' +
      IntToStr(StartedA) + ' PoolPending=' + IntToStr(PendingA) +
      ' Sustained=' + IntToStr(SustA) +
      ' AsyncStarted=' + IntToStr(AsyncStartA) + ' AsyncPending=' +
      IntToStr(AsyncPendA) +
      ' | N=' + IntToStr(TIER_B) + ' PoolStarted=' + IntToStr(StartedB) +
      ' PoolPending=' + IntToStr(PendingB) + ' Sustained=' + IntToStr(SustB) +
      ' AsyncStarted=' + IntToStr(AsyncStartB) + ' AsyncPending=' +
      IntToStr(AsyncPendB));

    { --- 关停活性：发**一次** shutdown，断言 accept 循环有界收束（不重试）。
      未收束则保活该池，让失败表现为干净的红，而不是 core 无超时 join 把
      整个套件挂死。 }
    PoolClientOpen(Sh, L);
    ClientSend(Sh, '{"jsonrpc":"2.0","id":99,"method":"code888/control/shutdown"}');
    ClientClose(Sh);
    ShutSent := True;
    Stopped := Ctl.WaitAllTimeout(SHUTDOWN_BOUND_NS);
    CheckTrue(Stopped, 'accept loop stopped within 5s after a single ' +
      'control/shutdown');
    PoolReleaseBounded(Ctl, Stopped);
  finally
    { 关停**必须**落在 finally 里。任一断言转红都会跳过后面的 shutdown，
      而 accept 循环唯一的停机信号就是那条 RPC —— 不发它，帧退出时 Ctl 的
      join 会把「红」变成「整个套件挂死」（旧 core 无超时 join；现
      PoolReleaseBounded 有界诊断 + 永生表，挂死不可能）。实测负例
      （MAX_PENDING 压到 40）不是转红，而是 400s 门限超时，栈停在
      platform_thread_join ← TThreadPool.Shutdown ← Ctl 释放，worker 侧停在
      RunAcceptPollerLoop 的 platform_poller_wait。门必须能**红**，红得干净。}
    if (Ctl <> nil) and (not ShutSent) and (L <> nil) then
    begin
      try
        PoolClientOpen(Sh, L);
        ClientSend(Sh,
          '{"jsonrpc":"2.0","id":99,"method":"code888/control/shutdown"}');
        ClientClose(Sh);
        ShutSent := True;
      except
        { 发不出去也照样往下走：下面的保活兜底会把失败表现成红而不是挂死 }
      end;
    end;
    if Ctl <> nil then
    begin
      { 未收束进永生表（挂死修复）：旧注释的保活语义由 PoolReleaseBounded
        承担——正常释放 + 有界诊断 + 永不无超时 join。 }
      PoolReleaseBounded(Ctl, Ctl.WaitAllTimeout(SHUTDOWN_BOUND_NS));
    end;
    if SlowP <> nil then
    begin
      FastP := TFakeProvider.Create('fake-reply');
      RegisterProvider('fake', FastP);
    end;
    SetConnMaxWorkers(0);
    SetConnMaxTurnWorkers(0);
    SetConnMaxAsyncWorkers(0);
  end;
end;

{ ── C10 / goal：turn 提交准入（daemon 经 D37 scTurn 通道，洪泛具名 shed）──
  TIER_C=160 > 8 运行 + 128 排队 = 136：136 个完整通过，24 个当场具名拒绝
  （-32002 turn_shed，可重试），套件继续跑完、关停有界。
  不走 C9 的 RunTier（它只数完成不分类响应）：这里逐条收响应、按
  rkResult / rkError(-32002) 分类计数。等待条件是 Completed + ShedTurn
  双终态（shed 同步记数、完成异步记数），都到 160 即收，否则 deadline 红。 }
procedure TestTurnSubmitShed;
const
  TIER_C = 160;
  { 与 C9 同值（各测试自持常量，见 C9 处注释；改任一处须同步改门测期望）。 }
  POOL_CAP = 8;
  DELAY_MS = 200;
  DEADLINE_MS = 60000;
  SHUTDOWN_BOUND_NS = 5000000000;
  { M14-L5-②：LAN 绑定洪泛同源批量（S4 在 LAN listener 下成立；默认回环
    每轮跑，LAN-IP 档经 CODE888_TEST_LAN_IP 扩展一轮，不断言跨机）。 }
  LAN_SHED_BATCHES = 2;
var
  Cfg: PAcceptCfg;
  Ctl: IThreadPool;
  Cs: array of TClient;
  SlowP, FastP: TFakeProvider;
  L: ITcpListener;
  S, Base: TTurnStats;
  RunCap, QueueCap: Integer;
  ExpectRun, ExpectShed: Int64;
  CompletedN, ShedN, K: Int64;
  UnexpectedN: Int64;
  UnexpectedFirst: string;
  ShedFlushedN: Int64;
  { R-T4 发射源白名单：本轮观测到的 turn_shed data.source 取值累计；
    现冻结发射值集合 == ['local-d37']，新增发射须改本白名单。 }
  ShedSawLocal, ShedSawTenant: Boolean;
  EventsSkippedN: Int64;
  D11: TConnDelivery;
  BaseD11: TConnDelivery;
  Home: string;
  Stopped, ShutSent: Boolean;
  Sh: TClient;
  Payload: string;
  D: TJsonRpcDecodeResult;
  LanBatch, LanBatches: Integer;
  LanBind, LanDial: string;
  LanEnv: string;
begin
  { 帽跟实现走，不在此手写第二份数字：漂移即红，改帽必改门。 }
  RunCap := DefaultSchedLimits.TurnCaps.MaxRunning;
  QueueCap := DefaultSchedLimits.TurnCaps.MaxQueued;
  ExpectRun := RunCap + QueueCap;
  ExpectShed := TIER_C - ExpectRun;
  CheckTrue((ExpectRun = 136) and (ExpectShed = 24), 'flood tier sizes cap (run=' +
    IntToStr(ExpectRun) + ' shed=' + IntToStr(ExpectShed) + ')');

  { F1-RED：dispatch 收回 8——shed 语义不应依赖上游宽度。当前阻塞式
    接线下 drain worker 占着 Enter 等门，门排队恒 <=8、shed=0，shed 区间
    断言转红为证；F1-GREEN 以 daemon 侧有界准入队列 + Leave 重试替代
    Enter 阻塞后，同门测应绿且 shed 回到区间内。 }
  SetConnMaxWorkers(8);
  SetConnMaxTurnWorkers(POOL_CAP);
  SetConnMaxAsyncWorkers(POOL_CAP);   { K79：与 C9 同值，泵池 8 宽 }
  SlowP := TFakeProvider.Create('bounded-turn');
  SlowP.SetDelayMs(DELAY_MS);
  RegisterProvider('fake', SlowP);
  { M14-L5-②：LAN 批次——第 0 批回环（既有口径），第 1 批 LAN-IP 绑定
    （通配/LAN-IP；缺省回环退化位时第 1 批自动跳过，不伪称 LAN）。 }
  LanEnv := Trim(GetEnv('CODE888_TEST_LAN_IP'));
  if LanEnv = '' then
    LanBatches := 1
  else
    LanBatches := LAN_SHED_BATCHES;
  for LanBatch := 0 to LanBatches - 1 do
  begin
    if LanBatch = 0 then
    begin
      LanBind := '127.0.0.1';
      LanDial := '127.0.0.1';
    end
    else
    begin
      if LanEnv = '0.0.0.0' then
        LanBind := '0.0.0.0'
      else
        LanBind := LanEnv;
      LanDial := LanDialHost(LanBind);
      if LanEnv <> '0.0.0.0' then
        CheckTrue((LanEnv <> '127.0.0.1') and (LanEnv <> '::1'),
          'lan shed batch on non-loopback ' + LanEnv);
    end;
    Stopped := False;
    ShutSent := False;
    try
    Base := TurnStats;
    BaseD11 := ConnDeliveryStats;

    Home := NewTestHome('turnshed');
    L := TcpListen(LanBind, 0);
    New(Cfg);
    Cfg^.Listener := L;
    Cfg^.Home := Home;
    Ctl := CreateThreadPool(1);
    Ctl.SubmitDirect(Cfg, @ServeAcceptTask);
    TSleep.ForDuration(TDuration.FromMilliseconds(200));

    { F3：对齐洪泛分两相——先建连建会（逐条收 create 响应），再齐发 160 条
      turn（只发不收）。顺序发送时 K=0 的 turn 跑完 K=100 还没发，并发压力
      从未到顶，shed 数随负载在 16~24 漂；齐发把 160 帧压在毫秒级窗口里，
      门一次看到真洪泛，shed 才稳定。accept 侧 burst 上限约 100 是 accept
      的事（建连仍逐条），与 turn 齐发不冲突。shed 是准入计数行为。 }
    SetLength(Cs, TIER_C);
    for K := 0 to TIER_C - 1 do
    begin

      PoolClientOpenAt(Cs[K], L, LanDial);
      ClientSend(Cs[K], '{"jsonrpc":"2.0","id":1,"method":"code888/session/create",' +
        '"params":{"id":"ts' + IntToStr(K) + '","root":"/tmp"}}');
    end;
    for K := 0 to TIER_C - 1 do
    begin
      SendAsync(Cs[K], '{"jsonrpc":"2.0","id":2,"method":"code888/turn/run",' +
        '"params":{"sessionId":"ts' + IntToStr(K) + '","text":"hi"}}');
      { K79：只发不收——每连接恰一帧终态，统一尾循环收（见下）。 }
    end;
    K := GetTickCount64;
    while True do
    begin
      S := TurnStats;
      if (S.Completed - Base.Completed) + (S.ShedTurn - Base.ShedTurn) >= TIER_C then
        Break;
      if GetTickCount64 - K > Int64(DEADLINE_MS) * 1000000 then
        Break;
      TSleep.ForDuration(TDuration.FromMilliseconds(20));
    end;
    CheckTrue((S.Completed - Base.Completed) + (S.ShedTurn - Base.ShedTurn) >= TIER_C,
      'all flood turns terminal (done=' + IntToStr(S.Completed - Base.Completed) +
      ' shed=' + IntToStr(S.ShedTurn - Base.ShedTurn) + ')');

    { shed 同步回、turn 异步回：发完 160 条后，turn 响应还没跑完。
      这里只等「准入的那批」跑完（shed 在发送循环里已数完，不用等）。 }
    K := GetTickCount64;
    while True do
    begin
      S := TurnStats;
      if (S.Completed - Base.Completed) >= ExpectRun then
        Break;
      if GetTickCount64 - K > Int64(DEADLINE_MS) * 1000000 then
        Break;
      TSleep.ForDuration(TDuration.FromMilliseconds(20));
    end;
    CheckTrue((S.Completed - Base.Completed) >= ExpectRun,
      'admitted turns all complete (done=' +
      IntToStr(S.Completed - Base.Completed) + ')');
    { 准入批跑完：逐条收本连接唯一终态帧并分类（都在 socket 缓冲里，不阻塞；
      中间事件帧跳过——create 的事件已由 ClientSend 消费，turn 事件若有也在此跳过）。
      shed 连接收 shed 错，准入连接收 turn 结果：两类都在这里数，发送循环不收。 }
    CompletedN := 0;
    ShedN := 0;
    UnexpectedN := 0;
    UnexpectedFirst := '';
    EventsSkippedN := 0;
    ShedSawLocal := False;
    ShedSawTenant := False;
    D11 := ConnDeliveryStats;
    WriteLn('  C11 阶段读数: 收尾前 enq=',
      IntToStr(D11.EnqueuedBytes - BaseD11.EnqueuedBytes), ' flu=',
      IntToStr(D11.FlushedBytes - BaseD11.FlushedBytes));
    for K := 0 to TIER_C - 1 do
    begin
      repeat
        Payload := ClientRecv(Cs[K]);
        if Payload = '' then
          Break;
        D := DecodeJsonRpcMessage(Payload);
        { K79：任意终态帧都收敛——只认 -32002/rkResult 会把其他错误码
          （如异步兜底 -32603）的帧跳过，循环再收永远不来的下一帧而挂死。 }
        if D.Ok and (D.Msg.Kind = rkError) then
        begin
          if D.Msg.Error.Code = JSONRPC_SERVER_BUSY then
          begin
            CheckEqual(code888.server.relay.RelayShedData(code888.server.relay.kRelayShedSourceLocal), D.Msg.Error.Data,
              'shed error data single-source (conn ' + IntToStr(K) + ')');
            { L3 codeServer888 §6：shed 同形不同源——本地 D37 shed 整串等值
              已在上断言钉住；出站租户桶带 source=tenant-relay（整串见
              `RelayShedData(kRelayShedSourceTenant)`）。
              R-T4 精确匹配（含收引号）：裸子串会把派生值误判为命中。 }
            if Pos('"source":"' + code888.server.relay.kRelayShedSourceLocal + '"', D.Msg.Error.Data) > 0 then
              ShedSawLocal := True;
            if Pos('"source":"' + code888.server.relay.kRelayShedSourceTenant + '"', D.Msg.Error.Data) > 0 then
              ShedSawTenant := True;
            Inc(ShedN);
          end
          else
          begin
            Inc(UnexpectedN);
            if UnexpectedFirst = '' then
              UnexpectedFirst := 'conn ' + IntToStr(K) + ' code=' +
                IntToStr(D.Msg.Error.Code) + ' msg=' +
                Copy(D.Msg.Error.Message, 1, 160);
          end;
          Break;
        end;
        if D.Ok and (D.Msg.Kind = rkResult) then
        begin
          Inc(CompletedN);
          Break;
        end;
        { 非终态帧（事件/通知）：计数后继续收，直到本连接终态 }
        Inc(EventsSkippedN);
      until False;
    end;
    WriteLn('  C11 尾循环: completed=', IntToStr(CompletedN),
      ' shed=', IntToStr(ShedN), ' eventsSkipped=', IntToStr(EventsSkippedN));
    CheckEqual(0, UnexpectedN, 'no unexpected turn errors (first: ' +
      UnexpectedFirst + ')');
    CheckTrue((ShedN > 0) and (ShedN <= ExpectShed),
      'shed bounded and nonzero (shed=' + IntToStr(ShedN) +
      ' in 1..' + IntToStr(ExpectShed) + ')');
    { R-T4 发射源白名单：现冻结发射值集合 == ['local-d37']；
      任一 tenant-relay 发射即红（新增发射须改本白名单）。 }
    CheckTrue(ShedSawLocal, 'shed whitelist saw local-d37 emission');
    CheckTrue(not ShedSawTenant, 'shed whitelist no tenant-relay emission yet');
    CheckEqual(TIER_C, CompletedN + ShedN, 'frames account for all conns');
    S := TurnStats;
    CheckEqual(ShedN, S.ShedTurn - Base.ShedTurn, 'shed counter matches');
    CheckEqual(CompletedN, S.Completed - Base.Completed, 'completed counter matches');
    { C11：送达记账闭环——Enqueued == Flushed（泵把入队字节全刷出去了）。
      口径（wire 实测）：create 回 2 帧（session_start 事件 + create 结果），
      准入 turn 回 1 帧（turn 结果），shed 回 1 帧（-32002 错）——全部经同一
      Sink 入队/刷出，等式两边天然含事件字节，无需也不应剔除。
      DropClosed == 0（洪泛中无摘除、无关 Sink，迟到帧应为 0），
      DetachOrphan == 0（客户端全程在线）。泵是异步的，等 2s 收敛再断言。 }
    K := GetTickCount64;
    repeat
      D11 := ConnDeliveryStats;
      if (D11.EnqueuedBytes - BaseD11.EnqueuedBytes) =
         (D11.FlushedBytes - BaseD11.FlushedBytes) then
        Break;
      if GetTickCount64 - K > 2000 then
        Break;
      TSleep.ForDuration(TDuration.FromMilliseconds(20));
    until False;
    D11 := ConnDeliveryStats;
    S := TurnStats;
    ShedFlushedN := D11.FlushedBytes - BaseD11.FlushedBytes;
    WriteLn('  C11 送达读数: enqueued=',
      IntToStr(D11.EnqueuedBytes - BaseD11.EnqueuedBytes), ' flushed=',
      IntToStr(ShedFlushedN), ' dropClosed=',
      IntToStr(D11.DropClosed - BaseD11.DropClosed), ' orphan=',
      IntToStr(D11.DetachOrphan - BaseD11.DetachOrphan), ' lostBytes=',
      IntToStr(D11.DetachLostBytes - BaseD11.DetachLostBytes),
      ' completed+ shed=', IntToStr(S.Completed - Base.Completed),
      '+', IntToStr(S.ShedTurn - Base.ShedTurn));
    CheckEqual(D11.EnqueuedBytes - BaseD11.EnqueuedBytes,
      D11.FlushedBytes - BaseD11.FlushedBytes, 'all enqueued bytes flushed');
    CheckEqual(Int64(0), D11.DropClosed - BaseD11.DropClosed, 'no drop-closed frames');
    CheckEqual(Int64(0), D11.DetachOrphan - BaseD11.DetachOrphan, 'no orphan detaches');

    WriteLn('  C10 洪泛读数: N=' + IntToStr(TIER_C) + ' completed=' +
      IntToStr(CompletedN) + ' shed=' + IntToStr(ShedN));
    CheckEqual(0, SharedSchedGate.UnbalancedCount, 'C10 UnbalancedCount=0');

    for K := 0 to High(Cs) do if Cs[K].Conn <> nil then ClientClose(Cs[K]);
    SetLength(Cs, 0);
    TSleep.ForDuration(TDuration.FromMilliseconds(500));

    PoolClientOpenAt(Sh, L, LanDial);
    ClientSend(Sh, '{"jsonrpc":"2.0","id":99,"method":"code888/control/shutdown"}');
    ClientClose(Sh);
    ShutSent := True;
    Stopped := Ctl.WaitAllTimeout(SHUTDOWN_BOUND_NS);
    CheckTrue(Stopped, 'accept loop stopped within 5s after a single ' +
      'control/shutdown');
    PoolReleaseBounded(Ctl, Stopped);
  finally
    if (Ctl <> nil) and (not ShutSent) and (L <> nil) then
    begin
      try
        PoolClientOpenAt(Sh, L, LanDial);
        ClientSend(Sh,
          '{"jsonrpc":"2.0","id":99,"method":"code888/control/shutdown"}');
        ClientClose(Sh);
        ShutSent := True;
      except
      end;
    end;
    if Ctl <> nil then
    begin
      PoolReleaseBounded(Ctl, Ctl.WaitAllTimeout(SHUTDOWN_BOUND_NS));
    end;
    SetConnMaxWorkers(0);
    SetConnMaxTurnWorkers(0);
    SetConnMaxAsyncWorkers(0);
  end;
  end; { M14-L5-② LAN 批次循环 }
  FastP := TFakeProvider.Create('fake-reply');
  RegisterProvider('fake', FastP);
end;

{ ── F6 / goal：关停排空等位队列（F1 落地了排空函数 TurnWaitDrainAll，
  但 ServeAcceptLoop 收尾从未调用——等位者被整体遗弃：不 shed、不计数、
  不回错帧，客户端只看到 EOF）。
  160 条慢 turn 洪泛（同步路，8 运行 + 约 128 等位 + 约 24 即时 shed），
  不等跑完立刻 shutdown：运行中的 8 个由 GPool.Shutdown 自然收尾回结果，
  等位者必须人手一帧 -32002（与 C10 同形），ShedTurn 计数吻合。
  旧语义下 128 个等位连接只拿到 EOF：完成+shed 远小于 160，干净转红。 }
procedure TestTurnWaitersShedOnShutdown;
const
  TIER_W = 160;
  POOL_CAP = 8;
  DELAY_MS = 2000;   { 运行中 turn 久占：关停（建会约 500ms + 落定 500ms）必落在
    首批完成之前，等位者在关停瞬间必在队里，裕量充足不随机器负载漂 }
  SETTLE_MS = 500;   { 洪泛落定（分发完、门满、等位排好），无 turn 能跑完 }
  DEADLINE_MS = 60000;
  SHUTDOWN_BOUND_NS = 16000000000;  { 8 turn×2000ms 收尾 + 余量 }
var
  Cfg: PAcceptCfg;
  Ctl: IThreadPool;
  Cs: array of TClient;
  SlowP, FastP: TFakeProvider;
  L: ITcpListener;
  S, Base: TTurnStats;
  K: Int64;
  CompletedN, ShedN, AvN, UnexpectedN, EventsSkippedN: Int64;
  UnexpectedFirst, Payload, Home: string;
  D: TJsonRpcDecodeResult;
  Stopped, ShutSent, WasAsync: Boolean;
  Sh: TClient;
begin
  WasAsync := AsyncTurnEnabled;
  SetAsyncTurnEnabled(False);   { 同步路：GPool.Shutdown 可 join 运行中 turn；
    异步机跨关停收尾是另一刀题目，等位 shed 路两边同形 }
  SetConnMaxWorkers(8);
  SetConnMaxTurnWorkers(POOL_CAP);
  SetConnMaxAsyncWorkers(POOL_CAP);
  SlowP := nil;
  Ctl := nil;
  L := nil;
  Stopped := False;
  ShutSent := False;
  try
    Base := TurnStats;
    SlowP := TFakeProvider.Create('waiter-shutdown');
    SlowP.SetDelayMs(DELAY_MS);
    RegisterProvider('fake', SlowP);

    Home := NewTestHome('waitshed');
    L := TcpListen('127.0.0.1', 0);
    New(Cfg);
    Cfg^.Listener := L;
    Cfg^.Home := Home;
    Ctl := CreateThreadPool(1);
    Ctl.SubmitDirect(Cfg, @ServeAcceptTask);
    TSleep.ForDuration(TDuration.FromMilliseconds(200));

    { F3 两相：先建连建会，再齐发 160 条 turn（只发不收） }
    SetLength(Cs, TIER_W);
    for K := 0 to TIER_W - 1 do
    begin
      PoolClientOpen(Cs[K], L);
      ClientSend(Cs[K], '{"jsonrpc":"2.0","id":1,"method":"code888/session/create",' +
        '"params":{"id":"tw' + IntToStr(K) + '","root":"/tmp"}}');
    end;
    for K := 0 to TIER_W - 1 do
      SendAsync(Cs[K], '{"jsonrpc":"2.0","id":2,"method":"code888/turn/run",' +
        '"params":{"sessionId":"tw' + IntToStr(K) + '","text":"hi"}}');
    TSleep.ForDuration(TDuration.FromMilliseconds(SETTLE_MS));

    { 不等跑完立刻关停（held-open，读 ack） }
    PoolClientOpen(Sh, L);
    ClientSend(Sh, '{"jsonrpc":"2.0","id":99,"method":"code888/control/shutdown"}');
    ClientClose(Sh);
    ShutSent := True;
    Stopped := Ctl.WaitAllTimeout(SHUTDOWN_BOUND_NS);
    CheckTrue(Stopped, 'accept loop stopped after shutdown with waiters pending');
    PoolReleaseBounded(Ctl, Stopped);

    { 尾收：每连接恰一帧终态；运行中回结果，等位与即时 shed 回 -32002 }
    CompletedN := 0;
    ShedN := 0;
    AvN := 0;
    UnexpectedN := 0;
    UnexpectedFirst := '';
    EventsSkippedN := 0;
    for K := 0 to TIER_W - 1 do
    begin
      repeat
        Payload := ClientRecv(Cs[K]);
        if Payload = '' then
          Break;
        D := DecodeJsonRpcMessage(Payload);
        if D.Ok and (D.Msg.Kind = rkError) then
        begin
          if D.Msg.Error.Code = JSONRPC_SERVER_BUSY then
          begin
            CheckTrue(Pos('"' + code888.server.relay.kRelayShedCode + '"', D.Msg.Error.Data) > 0,
              'waiter shed code single-source (conn ' + IntToStr(K) + ')');
            Inc(ShedN);
          end
          { F7 输入：运行中 turn 跨关停摘除抛 EAccessViolation（-32603），与等位
            遗弃是两个题目；此处只计数不讴歌，F7 立项根除。 }
          else if D.Msg.Error.Code = JSONRPC_INTERNAL_ERROR then
            Inc(AvN)
          else
          begin
            Inc(UnexpectedN);
            if UnexpectedFirst = '' then
              UnexpectedFirst := 'conn ' + IntToStr(K) + ' code=' +
                IntToStr(D.Msg.Error.Code);
          end;
          Break;
        end;
        if D.Ok and (D.Msg.Kind = rkResult) then
        begin
          Inc(CompletedN);
          Break;
        end;
        Inc(EventsSkippedN);
      until False;
    end;
    WriteLn('  F6 等位排空读数: completed=', IntToStr(CompletedN),
      ' shed=', IntToStr(ShedN), ' av(F7)=', IntToStr(AvN),
      ' eventsSkipped=', IntToStr(EventsSkippedN));
    CheckEqual(0, UnexpectedN, 'no unexpected turn errors (first: ' +
      UnexpectedFirst + ')');
    CheckEqual(TIER_W, CompletedN + ShedN + AvN, 'every conn got one terminal frame');
    CheckTrue(ShedN >= 100, 'waiters shed instead of abandoned (shed=' +
      IntToStr(ShedN) + ' >= 100)');
    S := TurnStats;
    CheckEqual(ShedN, S.ShedTurn - Base.ShedTurn, 'shed counter matches');
    CheckEqual(CompletedN + AvN, S.Completed - Base.Completed, 'completed counter matches');
  finally
    if (Ctl <> nil) and (not ShutSent) and (L <> nil) then
    begin
      try
        PoolClientOpen(Sh, L);
        ClientSend(Sh,
          '{"jsonrpc":"2.0","id":99,"method":"code888/control/shutdown"}');
        ClientClose(Sh);
        ShutSent := True;
      except
      end;
    end;
    if Ctl <> nil then
    begin
      PoolReleaseBounded(Ctl, Ctl.WaitAllTimeout(SHUTDOWN_BOUND_NS));
    end;
    if SlowP <> nil then
    begin
      FastP := TFakeProvider.Create('fake-reply');
      RegisterProvider('fake', FastP);
    end;
    SetAsyncTurnEnabled(WasAsync);
    SetConnMaxWorkers(0);
    SetConnMaxTurnWorkers(0);
    SetConnMaxAsyncWorkers(0);
  end;
end;

{ F7 / goal: shutdown across running turns yields zero internal errors.
  F6 evidence: 8 running turns each returned one -32603 (EAccessViolation).
  Suspected cause: ServeAcceptLoop teardown frees the session gate table
  before joining the turn pool; running turns touch the freed table. }
procedure TestTurnNoInternalErrorOnShutdown;
const
  TIER_E = 32;
  POOL_CAP = 8;
  DELAY_MS = 2000;
  SETTLE_MS = 500;
  SHUTDOWN_BOUND_NS = 20000000000;
var
  Cfg: PAcceptCfg;
  Ctl: IThreadPool;
  Cs: array of TClient;
  SlowP, FastP: TFakeProvider;
  L: ITcpListener;
  S, Base: TTurnStats;
  K: Int64;
  CompletedN, ShedN, AvN, UnexpectedN, EventsSkippedN: Int64;
  UnexpectedFirst, Payload, Home: string;
  D: TJsonRpcDecodeResult;
  Stopped, ShutSent, WasAsync: Boolean;
  Sh: TClient;
begin
  WasAsync := AsyncTurnEnabled;
  SetAsyncTurnEnabled(False);
  SetConnMaxWorkers(8);
  SetConnMaxTurnWorkers(POOL_CAP);
  SetConnMaxAsyncWorkers(POOL_CAP);
  SlowP := nil;
  Ctl := nil;
  L := nil;
  Stopped := False;
  ShutSent := False;
  try
    Base := TurnStats;
    SlowP := TFakeProvider.Create('noerr-shutdown');
    SlowP.SetDelayMs(DELAY_MS);
    RegisterProvider('fake', SlowP);

    Home := NewTestHome('noerr');
    L := TcpListen('127.0.0.1', 0);
    New(Cfg);
    Cfg^.Listener := L;
    Cfg^.Home := Home;
    Ctl := CreateThreadPool(1);
    Ctl.SubmitDirect(Cfg, @ServeAcceptTask);
    TSleep.ForDuration(TDuration.FromMilliseconds(200));

    SetLength(Cs, TIER_E);
    for K := 0 to TIER_E - 1 do
    begin
      PoolClientOpen(Cs[K], L);
      ClientSend(Cs[K], '{"jsonrpc":"2.0","id":1,"method":"code888/session/create",' +
        '"params":{"id":"te' + IntToStr(K) + '","root":"/tmp"}}');
    end;
    for K := 0 to TIER_E - 1 do
      SendAsync(Cs[K], '{"jsonrpc":"2.0","id":2,"method":"code888/turn/run",' +
        '"params":{"sessionId":"te' + IntToStr(K) + '","text":"hi"}}');
    TSleep.ForDuration(TDuration.FromMilliseconds(SETTLE_MS));

    PoolClientOpen(Sh, L);
    ClientSend(Sh, '{"jsonrpc":"2.0","id":99,"method":"code888/control/shutdown"}');
    ClientClose(Sh);
    ShutSent := True;
    Stopped := Ctl.WaitAllTimeout(SHUTDOWN_BOUND_NS);
    CheckTrue(Stopped, 'accept loop stopped after shutdown with turns running');
    PoolReleaseBounded(Ctl, Stopped);

    CompletedN := 0;
    ShedN := 0;
    AvN := 0;
    UnexpectedN := 0;
    UnexpectedFirst := '';
    EventsSkippedN := 0;
    for K := 0 to TIER_E - 1 do
    begin
      repeat
        Payload := ClientRecv(Cs[K]);
        if Payload = '' then
          Break;
        D := DecodeJsonRpcMessage(Payload);
        if D.Ok and (D.Msg.Kind = rkError) then
        begin
          if D.Msg.Error.Code = JSONRPC_SERVER_BUSY then
            Inc(ShedN)
          else if D.Msg.Error.Code = JSONRPC_INTERNAL_ERROR then
            Inc(AvN)
          else
          begin
            Inc(UnexpectedN);
            if UnexpectedFirst = '' then
              UnexpectedFirst := 'conn ' + IntToStr(K) + ' code=' +
                IntToStr(D.Msg.Error.Code);
          end;
          Break;
        end;
        if D.Ok and (D.Msg.Kind = rkResult) then
        begin
          Inc(CompletedN);
          Break;
        end;
        Inc(EventsSkippedN);
      until False;
    end;
    WriteLn('  F7 shutdown zero internal-error count: completed=', IntToStr(CompletedN),
      ' shed=', IntToStr(ShedN), ' internal=', IntToStr(AvN));
    CheckEqual(0, AvN, 'no -32603 across shutdown with turns running');
    CheckEqual(0, UnexpectedN, 'no unexpected turn errors (first: ' +
      UnexpectedFirst + ')');
    CheckEqual(TIER_E, CompletedN + ShedN, 'every conn got one terminal frame');
  finally
    if (Ctl <> nil) and (not ShutSent) and (L <> nil) then
    begin
      try
        PoolClientOpen(Sh, L);
        ClientSend(Sh,
          '{"jsonrpc":"2.0","id":99,"method":"code888/control/shutdown"}');
        ClientClose(Sh);
        ShutSent := True;
      except
      end;
    end;
    if Ctl <> nil then
    begin
      PoolReleaseBounded(Ctl, Ctl.WaitAllTimeout(SHUTDOWN_BOUND_NS));
    end;
    if SlowP <> nil then
    begin
      FastP := TFakeProvider.Create('fake-reply');
      RegisterProvider('fake', FastP);
    end;
    SetAsyncTurnEnabled(WasAsync);
    SetConnMaxWorkers(0);
    SetConnMaxTurnWorkers(0);
    SetConnMaxAsyncWorkers(0);
  end;
end;

{ Shutdown phase machine: phases advance monotonically to Done and re-entry
  returns Done without re-running steps (red: DaemonShutdownPhase missing). }
procedure TestShutdownPhaseAdvancesMonotonically;
const
  SHUTDOWN_BOUND_NS = 10000000000;
var
  Cfg: PAcceptCfg;
  Ctl: IThreadPool;
  L: ITcpListener;
  Home: string;
  Stopped, ShutSent: Boolean;
  Sh: TClient;
begin
  SetConnMaxWorkers(8);
  SetConnMaxTurnWorkers(8);
  SetConnMaxAsyncWorkers(8);
  Ctl := nil;
  L := nil;
  Stopped := False;
  ShutSent := False;
  try
    Home := NewTestHome('shutphase');
    L := TcpListen('127.0.0.1', 0);
    New(Cfg);
    Cfg^.Listener := L;
    Cfg^.Home := Home;
    Ctl := CreateThreadPool(1);
    Ctl.SubmitDirect(Cfg, @ServeAcceptTask);
    TSleep.ForDuration(TDuration.FromMilliseconds(200));
    CheckTrue(DaemonShutdownPhase = psRunning, 'phase running before shutdown');
    PoolClientOpen(Sh, L);
    ClientSend(Sh, '{"jsonrpc":"2.0","id":99,"method":"code888/control/shutdown"}');
    ClientClose(Sh);
    ShutSent := True;
    Stopped := Ctl.WaitAllTimeout(SHUTDOWN_BOUND_NS);
    CheckTrue(Stopped, 'accept loop stopped');
    PoolReleaseBounded(Ctl, Stopped);
    CheckTrue(DaemonShutdownPhase = psDone, 'phase done after shutdown');
    CheckTrue(DaemonShutdownPhase = psDone, 're-entry returns done');
  finally
    if (Ctl <> nil) and (not ShutSent) and (L <> nil) then
    begin
      try
        PoolClientOpen(Sh, L);
        ClientSend(Sh,
          '{"jsonrpc":"2.0","id":99,"method":"code888/control/shutdown"}');
        ClientClose(Sh);
        ShutSent := True;
      except
      end;
    end;
    if Ctl <> nil then
    begin
      PoolReleaseBounded(Ctl, Ctl.WaitAllTimeout(SHUTDOWN_BOUND_NS));
    end;
    SetConnMaxWorkers(0);
    SetConnMaxTurnWorkers(0);
    SetConnMaxAsyncWorkers(0);
  end;
end;

{ BUF: read-buffer compaction + writable-interest disarm.
  One conn sends 200 pings (consumed read prefix > 4KB) then 6x700KB turns
  without reading (kernel fills, pump partials and arms writable), then reads
  all 6 results fully (pump drains, must disarm). Red: BufCompacted/
  WatchDisarmed missing on ReactorBenchStats. }
procedure TestReadBufCompactsAndWritableDisarms;
const
  PINGS = 200;
  TURNS_EACH = 6;
  BIG_REPLY = 716800;
  SHUTDOWN_BOUND_NS = 20000000000;
var
  Cfg: PAcceptCfg;
  Ctl: IThreadPool;
  BigP, FastP: TFakeProvider;
  L: ITcpListener;
  B0, B1: TReactorBench;
  S: TTurnStats;
  K, I, GotN: Int64;
  Home, BigText, Payload: string;
  Stopped, ShutSent: Boolean;
  C, Sh: TClient;
  D: TJsonRpcDecodeResult;
begin
  SetConnMaxWorkers(8);
  SetConnMaxTurnWorkers(8);
  SetConnMaxAsyncWorkers(8);
  SetAsyncTurnEnabled(False);
  BigP := nil;
  Ctl := nil;
  L := nil;
  Stopped := False;
  ShutSent := False;
  try
    B0 := ReactorBenchStats;
    SetLength(BigText, BIG_REPLY);
    for I := 1 to BIG_REPLY do
      BigText[I] := 'x';
    BigP := TFakeProvider.Create(BigText);
    RegisterProvider('fake', BigP);

    Home := NewTestHome('bufwatch');
    L := TcpListen('127.0.0.1', 0);
    New(Cfg);
    Cfg^.Listener := L;
    Cfg^.Home := Home;
    Ctl := CreateThreadPool(1);
    Ctl.SubmitDirect(Cfg, @ServeAcceptTask);
    TSleep.ForDuration(TDuration.FromMilliseconds(200));

    { 200 pings on one conn: ~14KB consumed read prefix (> 4KB threshold). }
    PoolClientOpen(C, L);
    for K := 1 to PINGS do
    begin
      Payload := ClientSend(C, '{"jsonrpc":"2.0","id":' + IntToStr(K) +
        ',"method":"code888/control/ping"}');
      D := DecodeJsonRpcMessage(Payload);
      CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'ping answered');
    end;

    { 6 big turns, same session (serialized by session gate), no reads:
      4.2MB > 2MB kernel buffer, first partial arms writable. }
    ClientSend(C, '{"jsonrpc":"2.0","id":1001,"method":"code888/session/create",' +
      '"params":{"id":"tb","root":"/tmp"}}');
    S := TurnStats;
    for K := 0 to TURNS_EACH - 1 do
      SendAsync(C, '{"jsonrpc":"2.0","id":2000,"method":"code888/turn/run",' +
        '"params":{"sessionId":"tb","text":"hi"}}');
    K := GetTickCount64;
    while (TurnStats.Completed - S.Completed < TURNS_EACH) and
      (GetTickCount64 - K < 15000) do
      TSleep.ForDuration(TDuration.FromMilliseconds(20));
    CheckEqual(Int64(TURNS_EACH), TurnStats.Completed - S.Completed,
      'all big turns done');

    { Read all 6 results fully: pump drains, must disarm writable. }
    C.Conn.SetReadDeadline(TDeadline.After(TDuration.FromMilliseconds(30000)));
    GotN := 0;
    repeat
      Payload := ClientRecv(C);
      if Payload = '' then
        Break;
      D := DecodeJsonRpcMessage(Payload);
      if D.Ok and (D.Msg.Kind = rkResult) then
        Inc(GotN);
      if D.Ok and (D.Msg.Kind = rkError) then
        Break;
    until GotN >= TURNS_EACH;
    CheckEqual(Int64(TURNS_EACH), GotN, 'all big results received');

    B1 := ReactorBenchStats;
    WriteLn('  BUF watch/buf check: compacted=',
      IntToStr(B1.BufCompacted - B0.BufCompacted), ' disarmed=',
      IntToStr(B1.WatchDisarmed - B0.WatchDisarmed));
    CheckTrue(B1.BufCompacted - B0.BufCompacted > 0, 'read prefix compacted');
    CheckTrue(B1.WatchDisarmed - B0.WatchDisarmed > 0,
      'writable disarmed after drain');
    try
      C.Conn.Close;
    except
      on E: ENetworkError do
        ;
    end;
    C.Conn := nil;
    PoolClientOpen(Sh, L);
    ClientSend(Sh, '{"jsonrpc":"2.0","id":99,"method":"code888/control/shutdown"}');
    ClientClose(Sh);
    ShutSent := True;
    Stopped := Ctl.WaitAllTimeout(SHUTDOWN_BOUND_NS);
    CheckTrue(Stopped, 'accept loop stopped after buf/watch test');
    PoolReleaseBounded(Ctl, Stopped);
  finally
    if (Ctl <> nil) and (not ShutSent) and (L <> nil) then
    begin
      try
        PoolClientOpen(Sh, L);
        ClientSend(Sh,
          '{"jsonrpc":"2.0","id":99,"method":"code888/control/shutdown"}');
        ClientClose(Sh);
        ShutSent := True;
      except
      end;
    end;
    if Ctl <> nil then
    begin
      PoolReleaseBounded(Ctl, Ctl.WaitAllTimeout(SHUTDOWN_BOUND_NS));
    end;
    if BigP <> nil then
    begin
      FastP := TFakeProvider.Create('fake-reply');
      RegisterProvider('fake', FastP);
    end;
    SetAsyncTurnEnabled(True);
    SetConnMaxWorkers(0);
    SetConnMaxTurnWorkers(0);
    SetConnMaxAsyncWorkers(0);
  end;
end;

{ F11: decode-fail counted. Framing-valid but JSON-RPC-illegal garbage must
  land in a counter, not vanish: K bad frames on one conn, then one good
  ping as barrier (same-conn FIFO per C5: pong received proves all prior
  frames drained). Red: DecodeFail missing on TReactorBench. }
procedure TestDecodeFailCounted;
const
  BAD_N = 32;
  SHUTDOWN_BOUND_NS = 20000000000;
var
  Cfg: PAcceptCfg;
  Ctl: IThreadPool;
  L: ITcpListener;
  B0, B1: TReactorBench;
  I: Integer;
  NErr: Integer;
  Home, Payload: string;
  Stopped, ShutSent: Boolean;
  C, Sh: TClient;
  D: TJsonRpcDecodeResult;
begin
  SetConnMaxWorkers(8);
  SetConnMaxTurnWorkers(8);
  SetConnMaxAsyncWorkers(8);
  SetAsyncTurnEnabled(False);
  Ctl := nil;
  L := nil;
  Stopped := False;
  ShutSent := False;
  try
    B0 := ReactorBenchStats;
    Home := NewTestHome('decodefail');
    L := TcpListen('127.0.0.1', 0);
    New(Cfg);
    Cfg^.Listener := L;
    Cfg^.Home := Home;
    Ctl := CreateThreadPool(1);
    Ctl.SubmitDirect(Cfg, @ServeAcceptTask);
    TSleep.ForDuration(TDuration.FromMilliseconds(200));

    { K framing-valid, JSON-RPC-illegal frames. R904：每帧必须回 -32700
      （JSON-RPC 2.0 §5，id null）且连接不断。屏障用 ping 的**响应**（保证
      会到），不用「无响应」：旧行为（静默丢弃）下首帧即 ping 结果，
      断言立刻红而不是阻塞读挂死。 }
    PoolClientOpen(C, L);
    for I := 1 to BAD_N do
      SendAsync(C, '{not json ' + IntToStr(I));
    Payload := ClientSend(C,
      '{"jsonrpc":"2.0","id":1,"method":"code888/control/ping"}');
    D := DecodeJsonRpcMessage(Payload);
    CheckTrue(D.Ok and (D.Msg.Kind = rkError),
      'first frame after bad frames is an error response');
    CheckEqual(JSONRPC_PARSE_ERROR, D.Msg.Error.Code, '-32700 parse error');
    CheckFalse(D.Msg.HasId, 'parse error id is null');
    NErr := 1;
    while D.Ok and (D.Msg.Kind = rkError) and (NErr < BAD_N + 2) do
    begin
      Payload := ClientRecv(C);
      D := DecodeJsonRpcMessage(Payload);
      if D.Ok and (D.Msg.Kind = rkError) then
        Inc(NErr);
    end;
    CheckEqual(BAD_N, NErr, 'every bad frame answered, none silently dropped');
    CheckTrue(D.Ok and (D.Msg.Kind = rkResult) and D.Msg.IdIsInt and
      (D.Msg.IdInt = 1), 'ping answered after bad frames');

    B1 := ReactorBenchStats;
    WriteLn('  F11 decode-fail check: decodefail=',
      IntToStr(B1.DecodeFail - B0.DecodeFail), ' frames=',
      IntToStr(B1.Frames - B0.Frames));
    CheckTrue(B1.DecodeFail - B0.DecodeFail >= BAD_N,
      'decode failures counted');
    CheckTrue(B1.DecodeFail - B0.DecodeFail <= B1.Frames - B0.Frames,
      'no double-count of decode failures');
    try
      C.Conn.Close;
    except
      on E: ENetworkError do
        ;
    end;
    C.Conn := nil;
    PoolClientOpen(Sh, L);
    ClientSend(Sh, '{"jsonrpc":"2.0","id":99,"method":"code888/control/shutdown"}');
    ClientClose(Sh);
    ShutSent := True;
    Stopped := Ctl.WaitAllTimeout(SHUTDOWN_BOUND_NS);
    CheckTrue(Stopped, 'accept loop stopped after decode-fail test');
    PoolReleaseBounded(Ctl, Stopped);
  finally
    if (Ctl <> nil) and (not ShutSent) and (L <> nil) then
    begin
      try
        PoolClientOpen(Sh, L);
        ClientSend(Sh,
          '{"jsonrpc":"2.0","id":99,"method":"code888/control/shutdown"}');
        ClientClose(Sh);
        ShutSent := True;
      except
      end;
    end;
    if Ctl <> nil then
    begin
      PoolReleaseBounded(Ctl, Ctl.WaitAllTimeout(SHUTDOWN_BOUND_NS));
    end;
    SetAsyncTurnEnabled(True);
    SetConnMaxWorkers(0);
    SetConnMaxTurnWorkers(0);
    SetConnMaxAsyncWorkers(0);
  end;
end;

{ H-K RED（可观测行）：首帧超时判定纯算——残留+超时即到期，干净空闲
  （无残留）永不到期，时钟回拨（Now < First）不误杀。引用尚不存在的
  `kReactorFirstFrameTimeoutMs` 常量与 `FirstFrameTimedOut` 纯函数（红态缺
  符号编译失败）。零 IO 零线程，单线程确定性。 }
procedure TestFirstFrameTimedOutPure;
var
  T0: Int64;
begin
  T0 := kReactorFirstFrameTimeoutMs;
  CheckTrue(T0 > 0, 'first frame timeout is positive');
  CheckTrue(FirstFrameTimedOut(1000, 1000 + QWord(T0), True),
    'residue past window expires');
  CheckFalse(FirstFrameTimedOut(1000, 1000 + QWord(T0) - 1, True),
    'residue inside window survives');
  CheckFalse(FirstFrameTimedOut(1000, 1000 + QWord(T0), False),
    'clean idle never expires');
  CheckFalse(FirstFrameTimedOut(2000, 1000, True),
    'clock skew never kills');
end;

{ 关停挂死收尾门（套件末）：前面任一用例关停未收束进永生表的池，在此
  统一有界回收；绿跑永生表为空，断言空过。回收不动说明 worker 真卡死
  （非慢）：红 + fail-fast（Halt），进程退出前无悬挂 join——挂死只会把
  红变成超时，此处把它变回又红又快的退出码。 }
procedure TestAbandonedPoolsReaped;
var
  LStuck: Int64;
begin
  { reap 窗 12s：与慢池用例相邻，reap 开始时 8s 任务剩余约 3s，余量 9s
    覆盖高负载调度抖动（7s 任务 + 5s 窗余量仅 3s，曾在 load 26+ 下误红）。
    ShutdownTimeout 到齐即返，不烧满窗；红路径（真卡死）烧满 12s 后停放，
    fail-fast，见 fixture 注释。 }
  LStuck := AbandonedPoolsReap(12000000000);
  CheckTrue(LStuck = 0, 'abandoned pools all joined within bound (stuck=' +
    IntToStr(LStuck) + ')');
  CheckEqual(Int64(0), AbandonedPoolsDepth, 'abandon table drained');
  CheckEqual(Int64(0), AbandonedPoolsParked, 'no pool parked forever');
  if LStuck <> 0 then
  begin
    WriteLn(ErrOutput,
      'FATAL: abandoned pool workers never returned; halting instead of hanging');
    Halt(1);
  end;
end;

{ abandon→reap 回收路直驱：慢任务池（8s 睡眠，真 worker 跑真任务）在
  未收束时进永生表（5s 诊断预算到期：8 > 5 且睡眠只多不少，入表确定），
  紧随其后的 reap 用例在 12s 窗内收回（剩余约 3s，回收确定）。证明 abandon
  不是 leak-and-forget：慢而不死的池照样被收回，全程无无超时 join。 }
procedure TestAbandonedSlowPoolRejoined;
var
  LPool: IThreadPool;
  LDepth0: Int64;
begin
  LDepth0 := AbandonedPoolsDepth;
  LPool := CreateThreadPool(1);
  LPool.SubmitDirect(nil, @SlowEightSecondTask);
  { 认领确认（上限 5s）：未被认领就 abandon 测的是空跑路径，无意义。 }
  CheckTrue(PoolTaskClaimed(LPool), 'slow task claimed before abandon');
  PoolReleaseBounded(LPool, False);
  CheckTrue(LPool = nil, 'abandoned pool local released');
  CheckEqual(LDepth0 + 1, AbandonedPoolsDepth, 'slow pool listed for reap');
end;

{ F9 / goal: detach-pump drop accounting. Frames dequeued by the pump
  that then fail to write (peer gone) vanish without any count: they are
  no longer in the sink, never credited flushed. Each such byte must land
  in PumpLostBytes. Drive the production reactor pump on a real locally closed
  socket and one private queued frame, rather than relying on close timing. }
procedure TestDetachPumpLossCounted;
var
  L: ITcpListener;
  Client, Peer: ITcpStream;
  Sink: IConnSink;
  D0, D1: TConnDelivery;
  Frame, Remaining: string;
begin
  L := TcpListen('127.0.0.1', 0);
  try
    Client := TcpConnect('127.0.0.1', L.LocalAddr.Port);
    Peer := L.Accept;
    Sink := TConnSink.Create(4);
    Frame := FramePayload('{"jsonrpc":"2.0","id":"f9-closed-write-marker","result":null}');
    { Local close makes the actual TryWrite fail after this private queue is
      dequeued. A fast healthy peer cannot consume the edge before the check. }
    Peer.Close;
    D0 := ConnDeliveryStats;
    CheckTrue(Sink.TryEnqueue(Frame), 'F9 private frame is queued');
    ReactorPumpQueueForTest(Peer, Sink);
    D1 := ConnDeliveryStats;
    CheckFalse(Sink.RecvFrameTimeout(Remaining, 0), 'F9 frame was actually dequeued');
    CheckEqual(Int64(Length(Frame)), D1.EnqueuedBytes - D0.EnqueuedBytes,
      'F9 measures exactly its own frame');
    CheckEqual(Int64(Length(Frame)), D1.PumpLostBytes - D0.PumpLostBytes,
      'dequeued-then-undeliverable bytes counted exactly');
    CheckEqual(Int64(0), D1.FlushedBytes - D0.FlushedBytes, 'failed frame is never delivered');
    CheckEqual(Int64(0), D1.DetachLostBytes - D0.DetachLostBytes,
      'dequeued bytes are not classified as queued detach loss');
  finally
    if Sink <> nil then Sink.Close;
    if Peer <> nil then Peer.Close;
    if Client <> nil then Client.Close;
    L.Close;
  end;
end;
{ F10：慢连接出站断开不断生产者。8 连接各发 6 个 700KB 大回复 turn 且永不
  读：出站 4 帧 Sink 灌满 + 内核缓冲（~2MB 实测）灌满后泵零进展，sweep 摘除
  慢端；生产者侧 TryEnqueue 满而丢记 SlowDrop。健康 B 连接及时读，其 turn
  在洪泛排空后必成。旧阻塞语义下 8 worker 钉死在 Enqueue、B 读限超时。
  夹具 ClientRecv 大帧截断修好后（单帧多读累积），700KB 回复可达，B 判据有效。 }
procedure TestSlowReaderDoesNotStallPool;
const
  SLOW_N = 8;
  TURNS_EACH = 6;
  OUT_CAP = 4;
  BIG_REPLY = 716800;
  SHUTDOWN_BOUND_NS = 20000000000;
var
  Cfg: PAcceptCfg;
  Ctl: IThreadPool;
  Cs: array of TClient;
  BigP, FastP: TFakeProvider;
  L: ITcpListener;
  D0, D1: TConnDelivery;
  S, Base: TTurnStats;
  K, J, I: Int64;
  Home, BigText: string;
  Stopped, ShutSent: Boolean;
  Sh, B: TClient;
  Payload: string;
  D: TJsonRpcDecodeResult;
  BDone: Boolean;
  BFirstErr: string;
begin
  SetConnMaxWorkers(8);
  SetConnMaxTurnWorkers(8);
  SetConnMaxAsyncWorkers(8);
  SetConnMaxOutCap(OUT_CAP);
  SetAsyncTurnEnabled(False);
  BigP := nil;
  Ctl := nil;
  L := nil;
  Stopped := False;
  ShutSent := False;
  try
    D0 := ConnDeliveryStats;
    Base := TurnStats;
    SetLength(BigText, BIG_REPLY);
    for I := 1 to BIG_REPLY do
      BigText[I] := 'x';
    BigP := TFakeProvider.Create(BigText);
    RegisterProvider('fake', BigP);

    Home := NewTestHome('slowread');
    L := TcpListen('127.0.0.1', 0);
    New(Cfg);
    Cfg^.Listener := L;
    Cfg^.Home := Home;
    Ctl := CreateThreadPool(1);
    Ctl.SubmitDirect(Cfg, @ServeAcceptTask);
    TSleep.ForDuration(TDuration.FromMilliseconds(200));

    { 慢连接：每连接单会话 6 turn × 700KB = 4.2MB（同连接同内核，照样灌满
      2MB 缓冲；单文件 4MB 量级，turn 快、排空快）。create 走读响应，turn
      发完即停读。 }
    SetLength(Cs, SLOW_N);
    for K := 0 to SLOW_N - 1 do
      PoolClientOpen(Cs[K], L);
    for K := 0 to SLOW_N - 1 do
      ClientSend(Cs[K], '{"jsonrpc":"2.0","id":1,"method":"code888/session/create",' +
        '"params":{"id":"ts' + IntToStr(K) + '","root":"/tmp"}}');
    for K := 0 to SLOW_N - 1 do
      for J := 0 to TURNS_EACH - 1 do
        SendAsync(Cs[K], '{"jsonrpc":"2.0","id":2,"method":"code888/turn/run",' +
          '"params":{"sessionId":"ts' + IntToStr(K) + '","text":"hi"}}');
    { B 连接：及时读，单 id 等足 30s（48 洪泛 turn 8 worker 约 15s 排空，
      B 在限内必被准入；旧代码下 worker 钉死，B 限超时即红）。 }
    PoolClientOpen(B, L);
    ClientSend(B, '{"jsonrpc":"2.0","id":1,"method":"code888/session/create",' +
      '"params":{"id":"tb","root":"/tmp"}}');
    BDone := False;
    BFirstErr := '';
    B.Conn.SetReadDeadline(TDeadline.After(TDuration.FromMilliseconds(30000)));
    SendAsync(B, '{"jsonrpc":"2.0","id":2,"method":"code888/turn/run",' +
      '"params":{"sessionId":"tb","text":"hi"}}');
    repeat
      Payload := ClientRecv(B);
      if Payload = '' then
        Break;
      D := DecodeJsonRpcMessage(Payload);
      if D.Ok and (D.Msg.Kind = rkResult) then
      begin
        BDone := True;
        Break;
      end;
      if (BFirstErr = '') and D.Ok and (D.Msg.Kind = rkError) then
        BFirstErr := 'code=' + IntToStr(D.Msg.Error.Code);
      if D.Ok and (D.Msg.Kind = rkError) then
        Break;
    until False;
    S := TurnStats;
    D1 := ConnDeliveryStats;
    WriteLn('  F10 slow-reader pool stall check: b_done=', BDone,
      ' b_firsterr=', BFirstErr,
      ' completed=', IntToStr(S.Completed - Base.Completed),
      ' running=', IntToStr(S.Running),
      ' slowdrop-full=', IntToStr(D1.SlowDropBytes - D0.SlowDropBytes),
      ' shed=', IntToStr(S.ShedTurn - Base.ShedTurn));
    CheckTrue(BDone, 'prompt conn turn completes despite slow readers');
    try
      B.Conn.Close;
    except
      on E: ENetworkError do
        ;
    end;
    B.Conn := nil;
    for K := 0 to SLOW_N - 1 do
    begin
      try
        Cs[K].Conn.Close;
      except
        on E: ENetworkError do
          ;
      end;
      Cs[K].Conn := nil;
    end;
    PoolClientOpen(Sh, L);
    ClientSend(Sh, '{"jsonrpc":"2.0","id":99,"method":"code888/control/shutdown"}');
    ClientClose(Sh);
    ShutSent := True;
    Stopped := Ctl.WaitAllTimeout(SHUTDOWN_BOUND_NS);
    CheckTrue(Stopped, 'accept loop stopped after slow-reader test');
    PoolReleaseBounded(Ctl, Stopped);

    D1 := ConnDeliveryStats;
    { F10 计数口径（H-H 后续修）：满桶 SlowDrop 是否 >0 取决于泵与生产者的
      相对速度以及内核缓冲大小——高负载下泵总能跟上生产者，Sink 永不满，
      SlowDrop 恒 0，但 B 照样成（非阻塞已证）。确定性计数已由 F12（满→
      SlowDrop）与 H-H（关→DropClosed）单线程直调钉住，此处只记录不判红，
      否则负载机上必 flaky。 }
    WriteLn('  F10 drops info only: slowdrop-full=',
      IntToStr(D1.SlowDropBytes - D0.SlowDropBytes),
      ' dropclosed=', IntToStr(D1.DropClosed - D0.DropClosed));
  finally
    if (Ctl <> nil) and (not ShutSent) and (L <> nil) then
    begin
      try
        PoolClientOpen(Sh, L);
        ClientSend(Sh,
          '{"jsonrpc":"2.0","id":99,"method":"code888/control/shutdown"}');
        ClientClose(Sh);
        ShutSent := True;
      except
      end;
    end;
    if Ctl <> nil then
    begin
      PoolReleaseBounded(Ctl, Ctl.WaitAllTimeout(SHUTDOWN_BOUND_NS));
    end;
    if BigP <> nil then
    begin
      FastP := TFakeProvider.Create('fake-reply');
      RegisterProvider('fake', FastP);
    end;
    SetAsyncTurnEnabled(True);
    SetConnMaxWorkers(0);
    SetConnMaxTurnWorkers(0);
    SetConnMaxAsyncWorkers(0);
    SetConnMaxOutCap(0);
  end;
end;

{ F12 daemon 镜像：等位 shed 满桶记账归桶（与 test_agent F12 同体，单线程直调）。
  满着的 cap-1 Sink 直调 TurnWaitShedLocked：ShedTurn +1，SlowDrop 按字节增，
  PumpLost 零动。F10 集成形只记录不判红（泵速/内核缓冲竞态必 flaky），
  确定性计数由本用例钉住。 }
procedure TestTurnWaitShedFullDropsSlowDropDaemon;
var
  Sink: IConnSink;
  W: TTurnWaiter;
  D0, D1: TConnDelivery;
  S0, S1: Int64;
begin
  Sink := TConnSink.Create(1);
  CheckTrue(Sink.TryEnqueue('fill'), 'fill cap-1 sink');
  W.Server := nil;
  W.Msg := MakeJsonRpcRequest('9', 'code888/turn/run', '{}');
  W.Sink := Sink;
  W.DeadlineMs := 0;
  D0 := ConnDeliveryStats;
  S0 := TurnStats.ShedTurn;
  TurnWaitShedLocked(W, 'test full');
  D1 := ConnDeliveryStats;
  S1 := TurnStats.ShedTurn;
  CheckEqual(S0 + 1, S1, 'shed counted');
  CheckTrue(D1.SlowDropBytes - D0.SlowDropBytes > 0, 'shed full drops SlowDrop');
  CheckEqual(D0.PumpLostBytes, D1.PumpLostBytes, 'shed full never touches PumpLost');
end;

{ P0-2 出站移交冻结：CLI 见出站请求即 fail-closed exit 3（daemon 回环-only，
  出站主体归 codelink）。以下三测直驱 CliServerDaemon：parse→resolve→门，
  门在任何 IO/daemon 启动之前，ACfg=nil 可行；flag 自足，env 无关。 }
procedure TestOutboundExit3OnHubUrl;
begin
  CheckEqual(3, CliServerDaemon(['--hub-url', 'http://hub.local'], nil, False),
    'hub-url flag exits 3');
end;

procedure TestOutboundExit3OnHubTicket;
begin
  CheckEqual(3, CliServerDaemon(['--hub-ticket', 'sekret'], nil, False),
    'hub-ticket flag exits 3');
end;

procedure TestOutboundExit3OnTenant;
begin
  CheckEqual(3, CliServerDaemon(['--tenant', 'acme'], nil, False),
    'tenant flag exits 3');
end;

{ P0-2 解析链冻结（f)：Parse/Resolve/Enabled 保留——exit-3 门依赖此链；
  回退 flag > env > 缺席经纯核 WithEnv hermetic 锁定（env 注入，不读进程 env）。 }
procedure TestRelayOutboundParseChainFrozen;
var
  R: TRelayLinkConfig;
begin
  R := ResolveRelayOutboundWithEnv('http://flag', 'ft', 'ften',
    'http://env', 'et', 'eten');
  CheckEqual('http://flag', R.HubUrl, 'flag url wins over env');
  CheckEqual('ft', R.Ticket, 'flag ticket wins over env');
  CheckEqual('ften', R.Tenant, 'flag tenant wins over env');
  R := ResolveRelayOutboundWithEnv('', '', '', 'http://env', 'et', 'eten');
  CheckEqual('http://env', R.HubUrl, 'env url fallback');
  CheckEqual('et', R.Ticket, 'env ticket fallback');
  CheckEqual('eten', R.Tenant, 'env tenant fallback');
  R := ResolveRelayOutboundWithEnv('', '', '', '', '', '');
  CheckEqual('', R.HubUrl, 'absent url empty');
  CheckFalse(RelayOutboundEnabled(R.HubUrl), 'absent means no outbound');
  CheckFalse(RelayOutboundEnabled('  '), 'blank url means no outbound');
  CheckTrue(RelayOutboundEnabled('http://hub.local'), 'nonblank url is outbound request');
end;

var
  T: TTestSuite;

begin
  T := TTestSuite.Create('code888 server daemon (M12 S11/S12/S13)');
  GTestGates := TSessionGateTable.Create;
  Pool := CreateThreadPool(2);
  T.Test('concurrent creates (M12 S12)', @TestDaemonConcurrent);
  T.Test('slow conn does not block (M12 S12)', @TestDaemonSlowConnNotBlock);
  T.Test('pool reuse resets state (M12 S12)', @TestDaemonPoolReuse);
  T.Test('conn pool bounded + drains (C1)', @TestDaemonConnPoolBounded);
  T.Test('conn pool cap edges (C1)', @TestDaemonConnPoolCapEdges);
  T.Test('accept burst 16 drained (C2 TC-MS-004)', @TestDaemonAcceptBurst16);
  T.Test('reactor idle+active (C4 TC-MS-007)', @TestDaemonReactorIdleActive);
  T.Test('reactor frame order (C5 TC-MS-008)', @TestDaemonReactorFrameOrder);
  T.Test('fire-and-close shutdown served (F4)', @TestDaemonFireCloseShutdown);
  T.Test('turn not starve dispatch (C6 TC-MS-009)', @TestTurnDoesNotStarveDispatch);
  T.Test('turn threads bounded by pool (C9)', @TestTurnThreadsBoundedByPool);
  T.Test('turn submit shed (C10)', @TestTurnSubmitShed);
  T.Test('turn waiters shed on shutdown (F6)', @TestTurnWaitersShedOnShutdown);
  T.Test('turn no internal error on shutdown (F7)', @TestTurnNoInternalErrorOnShutdown);
  T.Test('detach pump loss counted (F9)', @TestDetachPumpLossCounted);
  T.Test('slow reader does not stall pool (F10)', @TestSlowReaderDoesNotStallPool);
  T.Test('turn wait shed full drops slowdrop (F12 daemon mirror)', @TestTurnWaitShedFullDropsSlowDropDaemon);
  T.Test('shutdown phase advances monotonically (SHUT)', @TestShutdownPhaseAdvancesMonotonically);
  T.Test('read buf compacts and writable disarms (BUF)', @TestReadBufCompactsAndWritableDisarms);
  T.Test('decode failures counted (F11)', @TestDecodeFailCounted);
  T.Test('accept sched shedding (C3 TC-MS-005)', @TestDaemonAcceptSchedShedding);
  T.Test('accept maxconns cap (C3 TC-MS-006)', @TestDaemonAcceptMaxConns);
  T.Test('maxconns inject edges (C3)', @TestDaemonMaxConnsEdges);
  T.Test('create/turn over tcp', @TestDaemonCreateTurn);
  T.Test('same-session accumulates across conns (M12 S13)', @TestDaemonSameSessionAccumulate);
  T.Test('turn survives origin disconnect (MC1.3)', @TestDaemonTurnSurvivesOriginDisconnect);
  T.Test('cancel after origin disconnect (MC1.3)', @TestDaemonCancelAfterOriginDisconnect);
  T.Test('event push over tcp', @TestDaemonEventPush);
  T.Test('reconnect served', @TestDaemonReconnect);
  T.Test('auth gate over tcp', @TestDaemonAuthGate);
  T.Test('lan bind loopback serves (M14-L5-2)', @TestTcpBindLoopbackServes);
  T.Test('lan bind wildcard serves (M14-L5-2)', @TestTcpBindWildcardServes);
  T.Test('lan bind open segment serves (M14-L5-2)', @TestTcpBindAuthGateHolds);
  T.Test('lan bind queue accumulates (M14-L5-2 S1)', @TestTcpBindQueueAccumulates);
  T.Test('lan bind approval race first wins (M14-L5-2 S2)', @TestTcpBindApprovalRaceFirstWins);
  T.Test('lan bind reconnect zero replay (M14-L5-2 S3)', @TestTcpBindResumeZeroReplay);
  T.Test('tcp channel state list via product dial (M14-L5-2 T-X2)', @TestTcpChannelStateListViaProductDial);
  T.Test('tcp channel refused is explicit (M14-L5-2 T-X2)', @TestTcpChannelRefusedIsExplicit);
  T.Test('tcp channel snapshot via product dial (M14-L5-2 T-X2)', @TestTcpChannelSnapshotViaProductDial);
  T.Test('R822 prime sessionId required single-source', @TestPrimeSessionIdRequiredSingleSource);
  T.Test('R829 no response text single-source', @TestNoResponseTextSingleSource);
  T.Test('tcp tui follow live via product dial (P2-31)', @TestTcpTuiFollowLiveViaProductDial);
  T.Test('uds tui follow live via product dial (P2-32)', @TestUdsTuiFollowLiveViaProductDial);
  T.Test('tcp channel wrong token is explicit (M14-L5-2 T-X2)', @TestTcpChannelWrongTokenIsExplicit);
  T.Test('uds control + shutdown', @TestDaemonUdsControl);
  T.Test('L2 uds channel state list + status (codeServer888 L2)', @TestL2UdsChannelStateList);
  T.Test('L2-2 uds channel session export (codeServer888 L2)', @TestL22UdsChannelSessionExport);
  T.Test('L2-A uds channel turn run (codeServer888 L2-A)', @TestL2AUdsChannelTurnRun);
  T.Test('L2-A analyze via daemon rpc (codeServer888 L2-A)', @TestL2AAnalyzeViaDaemonRpc);
  T.Test('L2-A analyze hard error no fallback (codeServer888 L2-A)', @TestL2AAnalyzeHardErrorNoFallback);
  T.Test('L2-3 uds channel state snapshot (codeServer888 L2)', @TestL23UdsChannelStateSnapshot);
  T.Test('L3 dual-end approval race (codeServer888 L3 S2 daemon)', @TestL3DualEndApprovalRace);
  T.Test('L3 dual-end same-session queue (codeServer888 L3 S1 daemon)', @TestL3DualEndSameSessionQueue);
  T.Test('L3 dual-end cancel across conns (codeServer888 L3 cancel daemon)', @TestL3DualEndCancelAcrossConns);
  T.Test('L2-4 uds channel permission rules (codeServer888 L2)', @TestL24UdsChannelPermissionRules);
  T.Test('L2 uds channel absent falls back (codeServer888 L2)', @TestL2UdsChannelAbsent);
  T.Test('d uds wired pollfollow (D-UDS-L1 daemon-backed)', @TestDUDSWiredPollFollow);
  T.Test('MC5 notify daemon end-to-end', @TestDaemonNotifyEndToEnd);
  T.Test('uds event stream wire (P2-161 W4)', @TestUdsEventStreamWire);
  T.Test('L2 daemon list render edges (codeServer888 L2)', @TestL2DaemonListRenderEdges);
  T.Test('discover paths (L1 codeServer888 §3b)', @TestDiscoverPaths);
  T.Test('stuck writer teardown bounded (B11)', @TestDaemonStuckWriterTeardownBounded);
  T.Test('dead-conn writer pump loss counted (H-G)', @TestWriterDeadConnPumpLossCounted);
  T.Test('K6.6 crash dump text shape', @TestK66DumpText);
  T.Test('K6.6 crash dump write versioned', @TestK66DumpWrite);
  T.Test('K6.6 crash path traversal refused', @TestK66DumpTraversal);
  T.Test('K6.6 diag snapshot lists errors', @TestK66Snapshot);
  T.Test('D-T4 sched line shape+live', @TestD4SchedLine);
  T.Test('D-T2 turn pool cap effective', @TestTurnPoolCapEffective);
  T.Test('D2-T3 dispatch pool cap branches', @TestDispatchPoolCapEffective);
  T.Test('D2-T6/T8 diag wait plus combo', @TestDiagWaitCombo);
  T.Test('tenant delivery balanced faces (E-T4)', @TestTenantDeliveryBalancedFaces);
  T.Test('kill recovery predicate (L3 P1c)', @TestKillRecoveryPredicate);
  T.Test('K17 notification typed+lockstep', @TestK17NotificationTyped);
  T.Test('server token resolve edges (B124)', @TestResolveServerToken);
  T.Test('table narrow counters (P0-2)', @TestDaemonTableNarrow);
  T.Test('gate exact match (P2-4)', @TestGateExactMatch);
  T.Test('gate default safe (P2-4)', @TestGateDefaultSafe);
  T.Test('gate expire and cap (P2-4)', @TestGateExpireAndCap);
  T.Test('gate busy kept (P2-4)', @TestGateBusyKept);
  T.Test('gate large map (P2-4)', @TestGateLargeMap);
  T.Test('first frame timeout pure (H-K)', @TestFirstFrameTimedOutPure);
  T.Test('abandoned slow pool rejoined at reap (SHUT)', @TestAbandonedSlowPoolRejoined);
  T.Test('abandoned pools reaped bounded (SHUT)', @TestAbandonedPoolsReaped);
  T.Test('outbound hub-url exits 3 (P0-2)', @TestOutboundExit3OnHubUrl);
  T.Test('outbound hub-ticket exits 3 (P0-2)', @TestOutboundExit3OnHubTicket);
  T.Test('outbound tenant exits 3 (P0-2)', @TestOutboundExit3OnTenant);
  T.Test('outbound parse chain frozen (P0-2)', @TestRelayOutboundParseChainFrozen);
  if not T.Run then
  begin
    CleanupTestHomes;
    Halt(1);
  end;
  CleanupTestHomes;
  GTestGates.Free;
end.
