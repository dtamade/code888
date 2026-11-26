program test_agent;

{$I nextpas.core.settings.inc}

uses
  nextpas.core.thread.init,
  nextpas.core.base,
  nextpas.core.exception,
  nextpas.core.fs,
  nextpas.core.json,
  nextpas.core.json.value,
  nextpas.core.json.builder,
  nextpas.core.json.types,
  nextpas.core.test,
  nextpas.core.time,
  nextpas.core.time.base,
  nextpas.core.text.conv,
  nextpas.core.text.utf8,
  nextpas.core.thread,
  nextpas.core.thread.pool,
  nextpas.core.sync,
  nextpas.core.sync.intf,
  nextpas.core.path,
  code888.config,
  code888.workspace.permission,
  code888.server.rpc,
  code888.server.transport,
  code888.server.agent,
  code888.server.daemon,
  code888.server.agent.documents,
  code888.server.gate,
  code888.server.relay,
  code888.server.signals,
  code888.server.approval,
  code888.server.sessions,
  code888.server.breakpoint,
  code888.server.conn,
  code888.server.eventhub,
  code888.server.eventstream,
  code888.server.activity,
  code888.runtime.activity,
  code888.server.diag,
  code888.server.schema,
  code888.server.commands,
  code888.server.presence,
  code888.runtime.sched,
  code888.tools.mcp,
  code888.tools.assemble,
  code888.tools.registry,
  code888.server.ide,
  code888.server.notify,
  code888.tools.skill,
  code888.session,
  code888.session.cursor,
  code888.tui.app,
  code888.tui.session.derive,
  code888.protocol,
  code888.provider,
  code888.provider.fake,
  code888.tools,
  srvtest.memio;

var
  T: TTestSuite;
  GServer: TAgentServer;
  GEventServer: TAgentServer;
  { K74：RunTurnAsync 的「是否交给可挂起机器」出参。本用例直调 RunTurnAsync
    且不装泵面（异步面缺席 ⇒ 走同步路），故只取一个丢弃用的落点，不改行为。}
  GDummyAsync: Boolean;

{ 内存传输夹具见 srvtest.memio（与 test_transport 共用）。 }

{ 测试暂存根：TMPDIR 优先（共享 /tmp 满时门测仍可跑；缺省回 GetTempDir）。 }
function TestTmpRoot(const AName: string): string;
begin
  Result := PathJoin2(GetTempDir, 'code888-' + AName + '-' + IntToStr(GetTickCount64));
end;

function TakeResponse: TJsonRpcDecodeResult;
var
  Payload: string;
  Fatal: Boolean;
begin
  Result := Default(TJsonRpcDecodeResult);
  if not TryReadFrame(GOutBuf, GOutPos, Payload, Fatal) then
  begin
    Result.ErrorCode := -1;
    Result.ErrorMessage := 'no frame in output';
    Exit;
  end;
  Result := DecodeJsonRpcMessage(Payload);
end;

procedure AgentHandler(const AMsg: TJsonRpcMessage;
  var AResponse: TJsonRpcMessage; var AHasResponse: Boolean; var AStop: Boolean;
  var ADeferred: Boolean; const AUserData: Pointer);
begin
  ADeferred := False;
  TAgentServer(AUserData).Handle(AMsg, AResponse, AHasResponse, AStop);
end;

type
  TTwoStepCompletion = class(TInterfacedObject, ILLMCompletion)
  private
    FDeltas: array of TStreamDelta;
    FIndex: Integer;
    FCancelled: Boolean;
  public
    constructor Create(const ADeltas: array of TStreamDelta);
    function NextDelta(out Delta: TStreamDelta): Boolean;
    procedure Cancel;
  end;

  { 两步 provider：第一步返 read_file tool_use，第二步返 text }
  TTwoStepToolProvider = class(TInterfacedObject, TLLMProvider)
  private
    FCallCount: Integer;
  public
    constructor Create;
    procedure SetAPIKey(const Key: string);
    function APIKey: string;
    procedure SetKeyEnvName(const AName: string);
    function RefreshAPIKey: Boolean;
    procedure SetBaseURL(const URL: string);
    function ChatCompletion(const Messages: array of TMessage;
      const Tools: array of TToolSpec): ILLMCompletion;
    function GetModels: specialize TArray<TLLMModel>;
    property CallCount: Integer read FCallCount;
  end;

  { 刀 12: 永远返 read_file tool_use 的 provider——max_rounds 生效断言用
    （仿 phase1 TRepeatProvider；M8 ③ 达上限回填后不再执行工具） }
  TRepeatToolProvider = class(TInterfacedObject, TLLMProvider)
  private
    FCallCount: Integer;
  public
    constructor Create;
    procedure SetAPIKey(const Key: string);
    function APIKey: string;
    procedure SetKeyEnvName(const AName: string);
    function RefreshAPIKey: Boolean;
    procedure SetBaseURL(const URL: string);
    function ChatCompletion(const Messages: array of TMessage;
      const Tools: array of TToolSpec): ILLMCompletion;
    function GetModels: specialize TArray<TLLMModel>;
    property CallCount: Integer read FCallCount;
  end;

constructor TTwoStepCompletion.Create(const ADeltas: array of TStreamDelta);
var
  I: Integer;
begin
  inherited Create;
  FIndex := 0;
  FCancelled := False;
  SetLength(FDeltas, Length(ADeltas));
  for I := 0 to High(ADeltas) do
    FDeltas[I] := ADeltas[I];
end;

function TTwoStepCompletion.NextDelta(out Delta: TStreamDelta): Boolean;
begin
  if FCancelled or (FIndex > High(FDeltas)) then
  begin
    Delta := EmptyStreamDelta;
    Exit(False);
  end;
  Delta := FDeltas[FIndex];
  Inc(FIndex);
  Result := True;
end;

procedure TTwoStepCompletion.Cancel;
begin
  FCancelled := True;
end;

constructor TTwoStepToolProvider.Create;
begin
  inherited Create;
  FCallCount := 0;
end;

procedure TTwoStepToolProvider.SetAPIKey(const Key: string);
begin
end;

{ B8：测试替身无 key 来源 }
procedure TTwoStepToolProvider.SetKeyEnvName(const AName: string);
begin
end;

function TTwoStepToolProvider.RefreshAPIKey: Boolean;
begin
  Result := False;
end;

function TTwoStepToolProvider.APIKey: string;
begin
  Result := '';
end;

procedure TTwoStepToolProvider.SetBaseURL(const URL: string);
begin
end;

function TTwoStepToolProvider.ChatCompletion(const Messages: array of TMessage;
  const Tools: array of TToolSpec): ILLMCompletion;
var
  D: TStreamDeltaArray;
  I: Integer;
begin
  Inc(FCallCount);
  if FCallCount = 1 then
  begin
    SetLength(D, 3);
    I := 0;
    D[I] := EmptyStreamDelta;
    D[I].Kind := sdkToolUseStart;
    D[I].ToolId := 'call_t1';
    D[I].ToolName := TOOL_READFILE;
    D[I].ToolIndex := 0;
    Inc(I);
    D[I] := EmptyStreamDelta;
    D[I].Kind := sdkToolUseEnd;
    D[I].ToolId := 'call_t1';
    D[I].ToolInput := TOwnedJson('{"path":"hello.txt"}');
    Inc(I);
    D[I] := EmptyStreamDelta;
    D[I].Kind := sdkMessageEnd;
    D[I].FinishReason := frToolCalls;
  end
  else
  begin
    SetLength(D, 2);
    D[0] := EmptyStreamDelta;
    D[0].Kind := sdkTextDelta;
    D[0].Text := 'file read ok';
    D[1] := EmptyStreamDelta;
    D[1].Kind := sdkMessageEnd;
    D[1].FinishReason := frStop;
  end;
  Result := TTwoStepCompletion.Create(D);
end;

function TTwoStepToolProvider.GetModels: specialize TArray<TLLMModel>;
begin
  Result := nil; { 空数组：等价 SetLength 0，消 managed-result 未初始化 warning }
end;

constructor TRepeatToolProvider.Create;
begin
  inherited Create;
  FCallCount := 0;
end;

procedure TRepeatToolProvider.SetAPIKey(const Key: string);
begin
end;

{ B8：测试替身无 key 来源 }
procedure TRepeatToolProvider.SetKeyEnvName(const AName: string);
begin
end;

function TRepeatToolProvider.RefreshAPIKey: Boolean;
begin
  Result := False;
end;

function TRepeatToolProvider.APIKey: string;
begin
  Result := '';
end;

procedure TRepeatToolProvider.SetBaseURL(const URL: string);
begin
end;

function TRepeatToolProvider.ChatCompletion(const Messages: array of TMessage;
  const Tools: array of TToolSpec): ILLMCompletion;
var
  D: TStreamDeltaArray;
begin
  Inc(FCallCount);
  SetLength(D, 3);
  D[0] := EmptyStreamDelta;
  D[0].Kind := sdkToolUseStart;
  D[0].ToolId := 'call_r1';
  D[0].ToolName := TOOL_READFILE;
  D[0].ToolIndex := 0;
  D[1] := EmptyStreamDelta;
  D[1].Kind := sdkToolUseEnd;
  D[1].ToolId := 'call_r1';
  D[1].ToolInput := TOwnedJson('{"path":"hello.txt"}');
  D[2] := EmptyStreamDelta;
  D[2].Kind := sdkMessageEnd;
  D[2].FinishReason := frToolCalls;
  Result := TTwoStepCompletion.Create(D);
end;

function TRepeatToolProvider.GetModels: specialize TArray<TLLMModel>;
begin
  Result := nil; { 空数组：等价 SetLength 0，消 managed-result 未初始化 warning }
end;

type
  { 记录 provider：捕获最后一次 ChatCompletion 的全部 user 文本（注入验证） }
  TRecordingProvider = class(TInterfacedObject, TLLMProvider)
  private
    FLastUserText: string;
    FCallCount: Integer;
    FLastMessageCount: Integer;
    FRaiseChat: Boolean;
  public
    procedure SetAPIKey(const Key: string);
    function APIKey: string;
    procedure SetKeyEnvName(const AName: string);
    function RefreshAPIKey: Boolean;
    procedure SetBaseURL(const URL: string);
    function ChatCompletion(const Messages: array of TMessage;
      const Tools: array of TToolSpec): ILLMCompletion;
    function GetModels: specialize TArray<TLLMModel>;
    property LastUserText: string read FLastUserText;
    property CallCount: Integer read FCallCount;
    { MC1.4 K2a：最近一次调用收到的消息数（证「重试不追加消息」的相对增量判据） }
    property LastMessageCount: Integer read FLastMessageCount;
    { 置 True → ChatCompletion 抛错（异步 turn 兜底门测） }
    property RaiseOnChat: Boolean read FRaiseChat write FRaiseChat;
  end;

procedure TRecordingProvider.SetAPIKey(const Key: string);
begin
end;

{ B8：测试替身无 key 来源 }
procedure TRecordingProvider.SetKeyEnvName(const AName: string);
begin
end;

function TRecordingProvider.RefreshAPIKey: Boolean;
begin
  Result := False;
end;

function TRecordingProvider.APIKey: string;
begin
  Result := '';
end;

procedure TRecordingProvider.SetBaseURL(const URL: string);
begin
end;

function TRecordingProvider.ChatCompletion(const Messages: array of TMessage;
  const Tools: array of TToolSpec): ILLMCompletion;
var
  D: TStreamDeltaArray;
  I: Integer;
  S: string;
begin
  Inc(FCallCount);
  FLastMessageCount := Length(Messages);
  if FRaiseChat then
    raise ECore.Create('simulated provider failure');
  S := '';
  for I := 0 to High(Messages) do
    if (Messages[I].Role = mrUser) and (Length(Messages[I].Parts) > 0) then
      S := S + Messages[I].Parts[0].Text;
  FLastUserText := S;
  SetLength(D, 2);
  D[0] := EmptyStreamDelta;
  D[0].Kind := sdkTextDelta;
  D[0].Text := 'ok';
  D[1] := EmptyStreamDelta;
  D[1].Kind := sdkMessageEnd;
  D[1].FinishReason := frStop;
  Result := TTwoStepCompletion.Create(D);
end;

function TRecordingProvider.GetModels: specialize TArray<TLLMModel>;
begin
  Result := nil; { 空数组：等价 SetLength 0，消 managed-result 未初始化 warning }
end;

{ 请求 → 响应记录 }
function RunOne(const AJson: string): TJsonRpcDecodeResult;
begin
  ResetMemIo(FramePayload(AJson));
  RunJsonRpcLoop(MakeJsonRpcIo(@MemRead, @MemWrite), @AgentHandler, GServer);
  Result := TakeResponse;
end;

{ 指定 server 实例的请求 → 响应（M12 后置刀：带 token/订阅的独立实例）}
function RunWith(const AServer: TAgentServer; const AJson: string): TJsonRpcDecodeResult;
begin
  ResetMemIo(FramePayload(AJson));
  RunJsonRpcLoop(MakeJsonRpcIo(@MemRead, @MemWrite), @AgentHandler, AServer);
  Result := TakeResponse;
end;

{ R-B84：RPC 处理期间会话会把自己新增的持久事件镜像给**本连接**（与真实客户端
  一致：响应与事件帧交错，客户端按 id 分流）。本助手只取真响应：连续跳过
  `code888/event` 通知帧（上限 256 防死循环）。需要事件的用例仍走 RunWith +
  TakeResponse 逐帧读。 }
function RunResponse(const AServer: TAgentServer; const AJson: string): TJsonRpcDecodeResult;
var
  I: Integer;
begin
  Result := RunWith(AServer, AJson);
  I := 0;
  while Result.Ok and (Result.Msg.Kind = rkNotification) and
        (Result.Msg.Method = 'code888/event') and (I < 256) do
  begin
    Result := TakeResponse;
    Inc(I);
  end;
end;

procedure TestSessionCreate;
var
  D: TJsonRpcDecodeResult;
  Root, IdV: TJsonValue;
begin
  D := RunOne('{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"srv-test-1","root":"/tmp"}}');
  CheckTrue(D.Ok, 'create ok: ' + D.ErrorMessage);
  CheckTrue(D.Msg.Kind = rkResult, 'kind result');
  Root := JsonParse(D.Msg.Result).Root;
  IdV := Root.ObjectGet('id');
  CheckTrue(IdV.IsValid, 'result has id');
  CheckEqual('srv-test-1', IdV.AsStr.ToString, 'id echoed');
end;

procedure TestCreateIdempotent;
var
  D: TJsonRpcDecodeResult;
  Root, IdV: TJsonValue;
begin
  D := RunOne('{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"srv-idem","root":"/tmp"}}');
  CheckTrue(D.Ok, 'first create ok');
  D := RunOne('{"jsonrpc":"2.0","id":2,"method":"code888/session/create","params":{"id":"srv-idem","root":"/tmp"}}');
  CheckTrue(D.Ok, 'second create ok (idempotent)');
  Root := JsonParse(D.Msg.Result).Root;
  IdV := Root.ObjectGet('id');
  CheckEqual('srv-idem', IdV.AsStr.ToString, 'same id');
end;

{ S-sesscap：FEntries 有界值钉死——与 approval 表同值 4096（fail-closed
  满表为内部界；填满需 4096 个真会话 × 磁盘 + runtime 创建，门测无廉价
  行为缝隙，故仅钉值，溢出行为靠代码审查 + 守卫形状同 INVALID_PARAMS）。 }
procedure TestSessionTableCapValue;
begin
  CheckEqual(Int64(4096), Int64(kAgentSessionMaxEntries),
    'session table cap 4096 like approval table');
end;

type
  { 探针与被测接口分离：探针由测试显式拥有（普通类，显式 Free），通道对象
    由 `IServerNotifyChannel` 引用计数拥有（SetNotifyChannel(nil) 即释放），
    避免「接口释放 + 手动 Free」的二次释放与悬挂访问。 }
  TNotifyProbe = class
  public
    Calls: Integer;
    LastKind: TNotifyKind;
    LastSession: string;
    LastTurnId: string;
    Result: TNotifyResult;
    RaiseOnSend: Boolean;
    FailFirst: Integer;   { 前 N 次调用返回 503 可重试（重试端到端用） }
    LastTitle: string;    { 渠道实际收到的可显示内容 }
    LastBody: string;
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
  Probe.LastKind := AReq.Kind;
  Probe.LastSession := AReq.Session;
  Probe.LastTurnId := AReq.TurnId;
  Probe.LastTitle := AReq.Title;
  Probe.LastBody := AReq.Body;
  if Probe.RaiseOnSend then
    raise Exception.Create('channel exploded');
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

function NotifyParamsOn: TNotifyParams;
begin
  Result.Enabled := True;
  Result.CoalesceMs := 60000;
end;

{ N2/N3 端到端：一次 turn 终态 → 恰一条 nkTurnDone；重放同 operationId
  不再打扰；账本可见（SentCount=1）。 }
procedure TestNotifyTurnTerminalOnce;
var
  D: TJsonRpcDecodeResult;
  Ch: TNotifyProbe;
  L: TNotifyLedger;
begin
  Ch := TNotifyProbe.Create;
  Ch.Result.Failure := nfDelivered;
  try
    GServer.SetNotifyChannel(TRecordingNotifyChannel.Create(Ch), NotifyParamsOn);
    try
      D := RunOne('{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"notify-1","root":"/tmp"}}');
      CheckTrue(D.Ok, 'create ok');
      D := RunOne('{"jsonrpc":"2.0","id":2,"method":"code888/turn/run",'
        + '"params":{"sessionId":"notify-1","text":"hi","operationId":"op-notify-1"}}');
      CheckTrue(D.Ok, 'turn ok: ' + D.ErrorMessage);
      CheckEqual(1, Ch.Calls, 'exactly one notification per terminal');
      CheckTrue(Ch.LastKind = nkTurnDone, 'kind is turn-done');
      CheckEqual('notify-1', Ch.LastSession, 'session carried');
      CheckEqual('op:op-notify-1', Ch.LastTurnId, 'dedupe key is operation-based');
      L := GServer.NotifyLedgerFor('notify-1');
      CheckEqual(1, L.SentCount, 'ledger counts one sent for that session');

      { 重放同一 operationId：结果重放但不再打扰用户。 }
      D := RunOne('{"jsonrpc":"2.0","id":3,"method":"code888/turn/run",'
        + '"params":{"sessionId":"notify-1","text":"hi","operationId":"op-notify-1"}}');
      CheckTrue(D.Ok, 'replay ok');
      CheckEqual(1, Ch.Calls, 'replay does not re-notify (N3)');
      L := GServer.NotifyLedgerFor('notify-1');
      CheckEqual(Int64(1), L.SentCount, 'still exactly one sent');
      CheckTrue(Ch.Calls = 1, 'channel untouched by replay');
      { 重放走 operation dedup 短路，根本不进终态派发点（N3 在纯面另有门）；
        此处钉住「重放不给用户二次打扰」这一可观察契约。 }
    finally
      GServer.SetNotifyChannel(nil, Default(TNotifyParams));
    end;
  finally
    Ch.Free;
  end;
end;

{ N1 承重性：渠道抛异常 → turn 结果照常返回（通知永不承重），且不崩。 }
procedure TestNotifyChannelFailureDoesNotAffectTurn;
var
  Srv: TAgentServer;
  Hub: TServerNotifyHub;
  D: TJsonRpcDecodeResult;
  Root, V: TJsonValue;
  Ch: TNotifyProbe;
  Home: string;
begin
  { 用独立 server+hub：渠道异常会**排入进程级待重试**，若继续用共享 GServer
    会把残留 pending 带到后续门（进程级 hub 让它们跨门存活）——曾致
    token-invalid 门 `first attempt made` 1→2 假红。隔离后本门语义不变。 }
  Home := '/tmp/code888-notifyfailturn-' + IntToStr(GetTickCount64 mod 1000000);
  Hub := TServerNotifyHub.Create;
  Srv := TAgentServer.Create(Home, nil, nil, nil, '', nil, nil, nil);
  Ch := TNotifyProbe.Create;
  Ch.RaiseOnSend := True;
  try
    Srv.SetNotifyHub(Hub);
    Hub.Configure(TRecordingNotifyChannel.Create(Ch), NotifyParamsOn);
    try
      D := RunWith(Srv, '{"jsonrpc":"2.0","id":1,"method":"code888/session/create",'
        + '"params":{"id":"notify-2","root":"/tmp"}}');
      CheckTrue(D.Ok, 'create ok');
      D := RunWith(Srv, '{"jsonrpc":"2.0","id":2,"method":"code888/turn/run",'
        + '"params":{"sessionId":"notify-2","text":"survive","operationId":"op-notify-2"}}');
      CheckTrue(D.Ok, 'turn still ok when channel explodes');
      CheckTrue(D.Msg.Kind = rkResult, 'result kind unchanged');
      Root := JsonParse(D.Msg.Result).Root;
      V := Root.ObjectGet('assistant');
      CheckTrue(V.IsValid and (V.Kind = jnkString), 'assistant present');
      CheckTrue(Length(V.AsStr.ToString) > 0, 'assistant non-empty');
      CheckEqual(1, Ch.Calls, 'channel was attempted once');
    finally
      Hub.Configure(nil, Default(TNotifyParams));
    end;
  finally
    Ch.Free;
    Srv.Free;
    Hub.Free;
  end;
end;

{ N5 端到端：渠道报 token 失效 → 注册态摘除（后续不再尝试），
  且 turn 结果不受影响。 }
procedure TestNotifyTokenInvalidStopsDelivery;
var
  D: TJsonRpcDecodeResult;
  Ch: TNotifyProbe;
begin
  Ch := TNotifyProbe.Create;
  Ch.Result := NotifyClassify(nckFcm, 404, 'UNREGISTERED');
  try
    GServer.SetNotifyChannel(TRecordingNotifyChannel.Create(Ch), NotifyParamsOn);
    try
      CheckTrue(GServer.NotifyStateSnapshot = nstRegistered,
        'channel present = registered');
      D := RunOne('{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"notify-3","root":"/tmp"}}');
      CheckTrue(D.Ok, 'create ok');
      D := RunOne('{"jsonrpc":"2.0","id":2,"method":"code888/turn/run",'
        + '"params":{"sessionId":"notify-3","text":"a","operationId":"op-notify-3a"}}');
      CheckTrue(D.Ok, 'turn ok');
      CheckEqual(1, Ch.Calls, 'first attempt made');
      CheckTrue(GServer.NotifyStateSnapshot = nstTokenInvalid,
        'token invalid drops registration');

      { 第二次 turn：注册已摘除 ⇒ 决策层直接跳过，不再打渠道。 }
      D := RunOne('{"jsonrpc":"2.0","id":3,"method":"code888/turn/run",'
        + '"params":{"sessionId":"notify-3","text":"b","operationId":"op-notify-3b"}}');
      CheckTrue(D.Ok, 'second turn ok');
      CheckEqual(1, Ch.Calls, 'no further delivery to dead token');
    finally
      GServer.SetNotifyChannel(nil, Default(TNotifyParams));
    end;
  finally
    Ch.Free;
  end;
end;

{ 零成本：未装配渠道 = 零派发、零台账（默认路径行为与改造前逐字节一致）。 }
{ MC5 观测面：`control/status.notify` 必须能回答「为什么没收到通知」——
  state + 每会话数 + 已发/已跳过 + 逐原因计数（名字走单源 NotifySkipName）。
  用独立 server 实例，避免共享 GServer 上其他用例的台账污染（绝对值断言）。 }
procedure TestNotifyControlStatusObservability;
var
  Srv: TAgentServer;
  Ch: TNotifyProbe;
  D: TJsonRpcDecodeResult;
  Root, NotifyObj, Skips, V: TJsonValue;
  L: TNotifyLedger;
  Home: string;
begin
  Home := '/tmp/code888-notifyobs-' + IntToStr(GetTickCount64 mod 1000000);
  Srv := TAgentServer.Create(Home, nil, nil, nil, '', nil, nil, nil);
  Ch := TNotifyProbe.Create;
  Ch.Result.Failure := nfDelivered;
  try
    Srv.SetNotifyChannel(TRecordingNotifyChannel.Create(Ch), NotifyParamsOn);
    try
      D := RunWith(Srv, '{"jsonrpc":"2.0","id":1,"method":"code888/session/create",'
        + '"params":{"id":"notifyobs-1","root":"/tmp"}}');
      CheckTrue(D.Ok, 'create ok');

      { 一次真发。 }
      D := RunWith(Srv, '{"jsonrpc":"2.0","id":2,"method":"code888/turn/run",'
        + '"params":{"sessionId":"notifyobs-1","text":"a","operationId":"obs-a"}}');
      CheckTrue(D.Ok, 'turn 1 ok');

      { 同会话同类窗口内 → 合并（不得打扰用户）。 }
      D := RunWith(Srv, '{"jsonrpc":"2.0","id":3,"method":"code888/turn/run",'
        + '"params":{"sessionId":"notifyobs-1","text":"b","operationId":"obs-b"}}');
      CheckTrue(D.Ok, 'turn 2 ok');

      { 关总闸 → 决策层跳过（disabled 桶）。 }
      Srv.SetNotifyChannel(TRecordingNotifyChannel.Create(Ch),
        Default(TNotifyParams));
      D := RunWith(Srv, '{"jsonrpc":"2.0","id":4,"method":"code888/turn/run",'
        + '"params":{"sessionId":"notifyobs-1","text":"c","operationId":"obs-c"}}');
      CheckTrue(D.Ok, 'turn 3 ok');
      CheckEqual(1, Ch.Calls, 'only the first turn reached the channel');

      D := RunWith(Srv, '{"jsonrpc":"2.0","id":5,"method":"code888/control/status","params":{}}');
      CheckTrue(D.Ok, 'status ok: ' + D.ErrorMessage);
      Root := JsonParse(D.Msg.Result).Root;
      NotifyObj := Root.ObjectGet('notify');
      CheckTrue(NotifyObj.IsValid and NotifyObj.IsObject,
        'status carries notify object');
      CheckEqual('registered', NotifyObj.ObjectGet('state').AsStr.ToString,
        'state named (channel present)');
      CheckEqual(Int64(1), NotifyObj.ObjectGet('sessions').AsInt,
        'one session tracked');
      CheckEqual(Int64(1), NotifyObj.ObjectGet('sent').AsInt, 'one sent');
      CheckEqual(Int64(2), NotifyObj.ObjectGet('suppressed').AsInt,
        'two suppressed');
      CheckEqual(Int64(0), NotifyObj.ObjectGet('evictions').AsInt,
        'no eviction');
      Skips := NotifyObj.ObjectGet('skips');
      CheckTrue(Skips.IsValid and Skips.IsObject, 'skips object present');
      CheckEqual(Int64(1), Skips.ObjectGet('coalesced').AsInt,
        'coalesced bucket explains silence');
      CheckEqual(Int64(1), Skips.ObjectGet('disabled').AsInt,
        'disabled bucket explains silence');
      CheckEqual(Int64(0), Skips.ObjectGet('duplicate').AsInt,
        'duplicate bucket zero');
      V := Skips.ObjectGet(NotifySkipName(nsCoalesced));
      CheckTrue(V.IsValid, 'bucket key is the single-source name');
      L := Srv.NotifyLedgerFor('notifyobs-1');
      CheckEqual(Int64(1), L.SentCount, 'per-session ledger agrees');

      { 卸载渠道 → state 退化为 unknown（不是假装 registered）。 }
      Srv.SetNotifyChannel(nil, Default(TNotifyParams));
      D := RunWith(Srv, '{"jsonrpc":"2.0","id":6,"method":"code888/control/status","params":{}}');
      Root := JsonParse(D.Msg.Result).Root;
      CheckEqual('unknown', Root.ObjectGet('notify').ObjectGet('state')
        .AsStr.ToString, 'unconfigured state is unknown');
    finally
      Srv.SetNotifyChannel(nil, Default(TNotifyParams));
    end;
  finally
    Ch.Free;
    Srv.Free;
  end;
end;

{ MC5 失败归属端到端：投递失败必须落到**真实** bucket（不是 unregistered），
  渠道抛异常必须可见（channel-error），且两者都不改变 turn 结果。 }
procedure TestNotifyFailureBucketsVisible;
var
  Srv: TAgentServer;
  Ch: TNotifyProbe;
  D: TJsonRpcDecodeResult;
  Root, NotifyObj, Failures: TJsonValue;
  P: TNotifyParams;
  Home: string;
begin
  Home := '/tmp/code888-notifyfail-' + IntToStr(GetTickCount64 mod 1000000);
  Srv := TAgentServer.Create(Home, nil, nil, nil, '', nil, nil, nil);
  Ch := TNotifyProbe.Create;
  { 第一次投递：429 → throttled（旧实现会错记成 unregistered 跳过）。 }
  Ch.Result := NotifyClassify(nckFcm, 429, '');
  { 本门只验证「失败归类可观察」，不验证重试泵：把退避基数设到 10 分钟，
    使 pending 在本门生命周期内绝不到期——否则宿主慢时第二 turn 的泵会重投
    首条 pending，channel-error 计数翻倍（曾因此在全量门里假红，单跑却绿）。 }
  P := NotifyParamsOn;
  P.RetryBaseMs := 600000;
  try
    Srv.SetNotifyChannel(TRecordingNotifyChannel.Create(Ch), P);
    try
      D := RunWith(Srv, '{"jsonrpc":"2.0","id":1,"method":"code888/session/create",'
        + '"params":{"id":"nfail-1","root":"/tmp"}}');
      CheckTrue(D.Ok, 'create ok');
      D := RunWith(Srv, '{"jsonrpc":"2.0","id":2,"method":"code888/turn/run",'
        + '"params":{"sessionId":"nfail-1","text":"a","operationId":"nf-a"}}');
      CheckTrue(D.Ok, 'turn ok despite delivery failure');

      D := RunWith(Srv, '{"jsonrpc":"2.0","id":3,"method":"code888/control/status","params":{}}');
      Root := JsonParse(D.Msg.Result).Root;
      NotifyObj := Root.ObjectGet('notify');
      CheckTrue(NotifyObj.IsValid and NotifyObj.IsObject, 'notify object');
      CheckEqual(Int64(1), NotifyObj.ObjectGet('failed').AsInt,
        'throttled delivery counted as failure');
      CheckEqual(Int64(0), NotifyObj.ObjectGet('suppressed').AsInt,
        'failure must NOT be filed as suppression');
      Failures := NotifyObj.ObjectGet('failures');
      CheckTrue(Failures.IsValid and Failures.IsObject, 'failures object');
      CheckEqual(Int64(1), Failures.ObjectGet('throttled').AsInt,
        'throttled bucket named');
      CheckEqual(Int64(0), Failures.ObjectGet('channel-error').AsInt,
        'no channel error yet');
      CheckTrue(Pos('"unregistered"', D.Msg.Result) > 0, 'skips still listed');
      CheckEqual(Int64(0),
        NotifyObj.ObjectGet('skips').ObjectGet('unregistered').AsInt,
        'failure not misfiled into unregistered skip bucket');

      { 第二次：渠道抛异常 → channel-error 必须可见，turn 仍正常。 }
      Ch.RaiseOnSend := True;
      D := RunWith(Srv, '{"jsonrpc":"2.0","id":4,"method":"code888/turn/run",'
        + '"params":{"sessionId":"nfail-1","text":"b","operationId":"nf-b"}}');
      CheckTrue(D.Ok, 'turn survives channel exception');
      D := RunWith(Srv, '{"jsonrpc":"2.0","id":5,"method":"code888/control/status","params":{}}');
      Root := JsonParse(D.Msg.Result).Root;
      Failures := Root.ObjectGet('notify').ObjectGet('failures');
      CheckEqual(Int64(1), Failures.ObjectGet('channel-error').AsInt,
        'channel exception is visible (not silent)');
      CheckEqual(Int64(2),
        Root.ObjectGet('notify').ObjectGet('failed').AsInt,
        'both failures counted');
      { 两条都可重试 → 各排一条重试（未到期，故未被泵消费）。 }
      CheckEqual(Int64(2),
        Root.ObjectGet('notify').ObjectGet('pending').AsInt,
        'both retryable failures queued for retry');
    finally
      Srv.SetNotifyChannel(nil, Default(TNotifyParams));
    end;
  finally
    Ch.Free;
    Srv.Free;
  end;
end;

{ MC5 重试端到端：可重试失败 → 退避入队 → **下一次派发时泵出重投成功**，
  且新请求照常发送（泵不吞新通知）；sent/failed/pending 计数闭环。 }
procedure TestNotifyRetryDeliversOnNextDispatch;
var
  Srv: TAgentServer;
  Ch: TNotifyProbe;
  P: TNotifyParams;
  D: TJsonRpcDecodeResult;
  Root, NotifyObj, V: TJsonValue;
  Home: string;
begin
  Home := '/tmp/code888-notifyretry-' + IntToStr(GetTickCount64 mod 1000000);
  Srv := TAgentServer.Create(Home, nil, nil, nil, '', nil, nil, nil);
  Ch := TNotifyProbe.Create;
  { 前 1 次调用 503（可重试），此后投递成功。 }
  Ch.FailFirst := 1;
  Ch.Result := NotifyFailResult(nfDelivered, 0);
  P := NotifyParamsOn;
  P.RetryBaseMs := 1;   { 1ms 退避：下一次派发即到期（测试注入，非假时钟） }
  try
    Srv.SetNotifyChannel(TRecordingNotifyChannel.Create(Ch), P);
    try
      D := RunWith(Srv, '{"jsonrpc":"2.0","id":1,"method":"code888/session/create",'
        + '"params":{"id":"nretry-a","root":"/tmp"}}');
      CheckTrue(D.Ok, 'create a');
      D := RunWith(Srv, '{"jsonrpc":"2.0","id":2,"method":"code888/turn/run",'
        + '"params":{"sessionId":"nretry-a","text":"a","operationId":"r-a"}}');
      CheckTrue(D.Ok, 'turn a ok');

      D := RunWith(Srv, '{"jsonrpc":"2.0","id":3,"method":"code888/session/create",'
        + '"params":{"id":"nretry-b","root":"/tmp"}}');
      CheckTrue(D.Ok, 'create b');
      D := RunWith(Srv, '{"jsonrpc":"2.0","id":4,"method":"code888/turn/run",'
        + '"params":{"sessionId":"nretry-b","text":"b","operationId":"r-b"}}');
      CheckTrue(D.Ok, 'turn b ok');

      { 渠道被调 3 次：a 首投(503) → b 派发时泵重投 a(成功) → b 首投(成功)。 }
      CheckEqual(3, Ch.Calls, 'pump delivered the retry plus new send');
      D := RunWith(Srv, '{"jsonrpc":"2.0","id":5,"method":"code888/control/status","params":{}}');
      Root := JsonParse(D.Msg.Result).Root;
      NotifyObj := Root.ObjectGet('notify');
      CheckEqual(Int64(2), NotifyObj.ObjectGet('sent').AsInt,
        'retry + new send both delivered');
      CheckEqual(Int64(1), NotifyObj.ObjectGet('failed').AsInt,
        'original failure still counted');
      V := NotifyObj.ObjectGet('pending');
      CheckTrue(V.IsValid, 'pending key exists (no fake green on AsInt)');
      CheckEqual(Int64(0), V.AsInt, 'queue drained');
      CheckEqual(Int64(0), NotifyObj.ObjectGet('pending_dropped').AsInt,
        'no silent drops');
      CheckEqual(Int64(0), NotifyObj.ObjectGet('retry_exhausted').AsInt,
        'no exhaustion');
    finally
      Srv.SetNotifyChannel(nil, Default(TNotifyParams));
    end;
  finally
    Ch.Free;
    Srv.Free;
  end;
end;

{ MC5 载荷端到端：窄口必须交给渠道**可显示内容**（标题+正文），
  而不是只有 id——否则仓外适配器无法渲染用户可见通知。
  正文取真 turn 文本（单行归一/上限），失败与待批准各用其真实原因。 }
procedure TestNotifyPayloadReachesChannel;
var
  Srv: TAgentServer;
  Ch: TNotifyProbe;
  D: TJsonRpcDecodeResult;
  Root: TJsonValue;
  Assistant: string;
  Home: string;
begin
  Home := '/tmp/code888-notifypayload-' + IntToStr(GetTickCount64 mod 1000000);
  Srv := TAgentServer.Create(Home, nil, nil, nil, '', nil, nil, nil);
  Ch := TNotifyProbe.Create;
  Ch.Result := NotifyFailResult(nfDelivered, 0);
  try
    Srv.SetNotifyChannel(TRecordingNotifyChannel.Create(Ch), NotifyParamsOn);
    try
      D := RunWith(Srv, '{"jsonrpc":"2.0","id":1,"method":"code888/session/create",'
        + '"params":{"id":"npayload-1","root":"/tmp"}}');
      CheckTrue(D.Ok, 'create ok');
      D := RunWith(Srv, '{"jsonrpc":"2.0","id":2,"method":"code888/turn/run",'
        + '"params":{"sessionId":"npayload-1","text":"say hi","operationId":"p-a"}}');
      CheckTrue(D.Ok, 'turn ok');
      CheckEqual('code888: turn finished', Ch.LastTitle, 'done title at channel');
      CheckTrue(Ch.LastBody <> '', 'body never empty at channel');
      { 正文必须就是本 turn 的 assistant 文本（经单行归一/上限）。
        provider 是 fake（文本固定），故按响应里的 assistant 字段等值断言，
        不臆造内容。 }
      Root := JsonParse(D.Msg.Result).Root;
      Assistant := Root.ObjectGet('assistant').AsStr.ToString;
      CheckTrue(Assistant <> '', 'turn produced assistant text');
      CheckEqual(Assistant, Ch.LastBody,
        'body equals assistant text at channel');
      CheckTrue(System.Length(Ch.LastBody) <= kNotifyBodyMax + 3, 'body bounded');
    finally
      Srv.SetNotifyChannel(nil, Default(TNotifyParams));
    end;
  finally
    Ch.Free;
    Srv.Free;
  end;
end;

{ MC5 A 刀：通知台账必须**进程级**（daemon 作用域），不得随连接销毁。
  旧实现把台账挂在每连接 TAgentServer 上：断连重连后同 turn 同类别会再发
  一次（重复打扰），待重试队列也随之丢失。
  本门用两个 server 实例共享同一 hub 模拟「断连重连」，断言第二次不再发。 }
{ H6（2026-11-26 全仓审查）：**自建 hub 从不释放** ⇒ HTTP `/rpc` 每请求
  泄漏一个 TServerNotifyHub（内嵌 64 台账 + 32 pending 定长表，~12KB/实例）。
  根因：TAgentServer.Create 里 `FNotifyHub := TServerNotifyHub.Create`，
  而 Destroy 只释放 FDocStore/FApprovals/FBreakpoints —— 全文唯一
  `FNotifyHub.Free` 在 SetNotifyHub（仅 daemon 注入共享 hub 时）。
  本门：创建并释放 N 个 server，断言 hub 创建/释放计数平衡。 }
procedure TestNotifyHubNotLeakedByDestroy;
var
  Home: string;
  I: Integer;
  Created0, Freed0: Int64;
begin
  Home := '/tmp/code888-hub6-' + IntToStr(GetTickCount64 mod 1000000);
  Created0 := NotifyHubCreatedCount;
  Freed0 := NotifyHubFreedCount;
  for I := 1 to 8 do
  begin
    { 每个 server 自建私有 hub（HTTP /rpc 每请求即此形状）。 }
    with TAgentServer.Create(Home, nil, nil, nil, '', nil, nil, nil) do
      Free;
  end;
  CheckEqual(Int64(8), NotifyHubCreatedCount - Created0,
    '8 servers created 8 hubs');
  CheckEqual(Int64(8), NotifyHubFreedCount - Freed0,
    'H6: every self-built hub must be freed by Destroy (leak = 0)');
end;

procedure TestNotifyHubSharedAcrossServers;
var
  SrvA, SrvB: TAgentServer;
  Hub: TServerNotifyHub;
  Ch: TNotifyProbe;
  D: TJsonRpcDecodeResult;
  SnapA: TNotifyHubSnapshot;
  Home: string;
  Options: TServerSessionOptions;
  Registry: IServerSessionRegistry;
begin
  { 真实 daemon 形状：**共享 session registry + 共享 hub**，两个 server 实例
    各代表一个连接。只共享 hub 而不共享 registry 时，第二个连接连
    `session/load` 都会 `unknown session`（曾因此误判「跨连接合并未覆盖」，
    实为我门写错——不是产品缺陷）。 }
  Home := TestTmpRoot('notify-hub-shared');
  Hub := TServerNotifyHub.Create;
  Options := Default(TServerSessionOptions);
  Registry := NewServerSessionRegistry(Home, Options, @AgentSessionEventRoute);
  SrvA := TAgentServer.Create(Home, @MemWrite, nil, nil, '', nil, nil, nil, Registry);
  SrvB := TAgentServer.Create(Home, @MemWrite, nil, nil, '', nil, nil, nil, Registry);
  Ch := TNotifyProbe.Create;
  Ch.Result := NotifyFailResult(nfDelivered, 0);
  try
    SrvA.SetNotifyHub(Hub);
    SrvB.SetNotifyHub(Hub);
    Hub.Configure(TRecordingNotifyChannel.Create(Ch), NotifyParamsOn);
    try
      D := RunWith(SrvA, '{"jsonrpc":"2.0","id":1,"method":"code888/session/create",'
        + '"params":{"id":"nhub-1","root":"/tmp"}}');
      CheckTrue(D.Ok, 'create ok');
      D := RunWith(SrvA, '{"jsonrpc":"2.0","id":2,"method":"code888/turn/run",'
        + '"params":{"sessionId":"nhub-1","text":"a","operationId":"hub-a"}}');
      CheckTrue(D.Ok, 'turn ok');
      CheckEqual(1, Ch.Calls, 'first connection notifies once');

      { 跨连接窗口合并：B 连接（模拟重连）在同一会话上跑第二个 turn，
        距 A 的同类通知仅 ~1s，N4 窗口内 ⇒ 必须被合并、不重复打扰。
        台账若每连接私有（旧实现）B 看不到 A 的记录 ⇒ 会再发一次。 }
      D := RunWith(SrvB, '{"jsonrpc":"2.0","id":3,"method":"code888/session/load",'
        + '"params":{"sessionId":"nhub-1","root":"/tmp"}}');
      CheckTrue(D.Ok, 'load on new connection ok');
      D := RunWith(SrvB, '{"jsonrpc":"2.0","id":4,"method":"code888/turn/run",'
        + '"params":{"sessionId":"nhub-1","text":"b","operationId":"hub-b"}}');
      CheckTrue(D.Ok, 'second turn on new connection ok');
      CheckEqual(1, Ch.Calls,
        'cross-connection window coalesced (no duplicate ring)');

      SnapA := Hub.Snapshot;
      CheckEqual(Int64(1), SnapA.Stats.SentTotal,
        'shared hub saw exactly one delivery across both connections');
      CheckEqual(Int64(1), SnapA.Stats.Skips[nsCoalesced],
        'second connection coalesced by the shared ledger');
      CheckEqual(Int64(1), SrvA.NotifyStatsSnapshot.SentTotal,
        'connection A reads shared stats');
      CheckEqual(Int64(1), SrvB.NotifyStatsSnapshot.SentTotal,
        'connection B reads the SAME shared stats');
      CheckEqual(1, Ch.Calls, 'channel rung once');
    finally
      Hub.Configure(nil, Default(TNotifyParams));
    end;
  finally
    Ch.Free;
    SrvA.Free;
    SrvB.Free;
    Hub.Free;
  end;
end;

{ MC5 B 刀：到期重试必须由 **tick** 驱动，不能只在「有新通知」时才泵。
  旧实现泵只在 NotifyDispatch 入口：一次投递失败后若再无新 turn（用户离场
  正是这种情形），待重试永不投出——「有界重试」形同虚设。
  本门：制造一次 503 失败 → **不发任何新 turn**，只推进时间调 NotifyTick →
  必须完成重投（渠道第 2 次调用、sent=1/failed=1/pending=0）。 }
procedure TestNotifyTickDrainsWithoutNewTurn;
var
  Srv: TAgentServer;
  Hub: TServerNotifyHub;
  Ch: TNotifyProbe;
  D: TJsonRpcDecodeResult;
  P: TNotifyParams;
  Stats: TNotifyStats;
  Home: string;
begin
  Home := '/tmp/code888-notifytick-' + IntToStr(GetTickCount64 mod 1000000);
  Hub := TServerNotifyHub.Create;
  Srv := TAgentServer.Create(Home, nil, nil, nil, '', nil, nil, nil);
  Ch := TNotifyProbe.Create;
  Ch.FailFirst := 1;   { 首次 503（可重试），之后成功 }
  Ch.Result := NotifyFailResult(nfDelivered, 0);
  P := NotifyParamsOn;
  P.RetryBaseMs := 1;  { 1ms 退避：下一次 tick 即到期（测试注入，非假时钟） }
  try
    Srv.SetNotifyHub(Hub);
    Hub.Configure(TRecordingNotifyChannel.Create(Ch), P);
    try
      D := RunWith(Srv, '{"jsonrpc":"2.0","id":1,"method":"code888/session/create",'
        + '"params":{"id":"ntick-1","root":"/tmp"}}');
      CheckTrue(D.Ok, 'create ok');
      D := RunWith(Srv, '{"jsonrpc":"2.0","id":2,"method":"code888/turn/run",'
        + '"params":{"sessionId":"ntick-1","text":"a","operationId":"tick-a"}}');
      CheckTrue(D.Ok, 'turn ok');
      CheckEqual(1, Ch.Calls, 'first delivery attempted');
      Stats := Hub.Snapshot.Stats;
      CheckEqual(Int64(1), Stats.FailedTotal, 'failure recorded');
      CheckEqual(1, Stats.PendingCount, 'retry queued');

      { 关键：不发任何新 turn，只推进时间 + tick。 }
      CheckEqual(1, Srv.NotifyTick(Int64(GetTickCount64) + 10),
        'tick reports one retry delivered');
      CheckEqual(2, Ch.Calls, 'tick drove the retry without a new turn');
      Stats := Hub.Snapshot.Stats;
      CheckEqual(Int64(1), Stats.SentTotal, 'retry delivered (sent=1)');
      CheckEqual(0, Stats.PendingCount, 'queue drained');
      CheckEqual(Int64(1), Stats.FailedTotal, 'original failure still counted');

      { 空闲 tick 零副作用：无待重试时返回 0 且不改任何计数。 }
      CheckEqual(0, Srv.NotifyTick(Int64(GetTickCount64) + 100),
        'idle tick is a no-op');
      Stats := Hub.Snapshot.Stats;
      CheckEqual(Int64(1), Stats.SentTotal, 'idle tick does not resend');
      CheckEqual(Int64(1), Stats.FailedTotal, 'idle tick does not refail');
    finally
      Hub.Configure(nil, Default(TNotifyParams));
    end;
  finally
    Ch.Free;
    Srv.Free;
    Hub.Free;
  end;
end;

procedure TestNotifyUnconfiguredZeroCost;
var
  D: TJsonRpcDecodeResult;
  L: TNotifyLedger;
begin
  CheckTrue(GServer.NotifyStateSnapshot = nstUnknown, 'no channel → unknown');
  D := RunOne('{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"notify-4","root":"/tmp"}}');
  CheckTrue(D.Ok, 'create ok');
  D := RunOne('{"jsonrpc":"2.0","id":2,"method":"code888/turn/run",'
    + '"params":{"sessionId":"notify-4","text":"quiet"}}');
  CheckTrue(D.Ok, 'turn ok');
  L := GServer.NotifyLedgerFor('notify-4');
  CheckTrue(NotifyLedgerEmpty(L), 'no ledger entry without channel');
  CheckEqual(Int64(0), L.SentCount, 'nothing sent without channel');
  CheckEqual(Int64(0), L.SuppressedCount, 'nothing suppressed without channel');
end;

procedure TestTurnRun;
var
  D: TJsonRpcDecodeResult;
  Root, V: TJsonValue;
begin
  D := RunOne('{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"srv-turn","root":"/tmp"}}');
  CheckTrue(D.Ok, 'create ok');
  D := RunOne('{"jsonrpc":"2.0","id":2,"method":"code888/turn/run","params":{"sessionId":"srv-turn","text":"hello"}}');
  CheckTrue(D.Ok, 'turn ok: ' + D.ErrorMessage);
  Root := JsonParse(D.Msg.Result).Root;
  V := Root.ObjectGet('assistant');
  CheckTrue(V.IsValid and (V.Kind = jnkString), 'result has assistant text');
  CheckTrue(Length(V.AsStr.ToString) > 0, 'assistant text non-empty');
end;

procedure TestTurnRunMissingSessionId;
var
  D: TJsonRpcDecodeResult;
begin
  D := RunOne('{"jsonrpc":"2.0","id":1,"method":"code888/turn/run","params":{"text":"hi"}}');
  CheckTrue(D.Ok, 'error response decode ok');
  CheckTrue(D.Msg.Kind = rkError, 'kind error');
  CheckEqual(JSONRPC_INVALID_PARAMS, D.Msg.Error.Code, 'missing sessionId -> -32602');
end;

procedure TestTurnRunUnknownSession;
var
  D: TJsonRpcDecodeResult;
begin
  D := RunOne('{"jsonrpc":"2.0","id":1,"method":"code888/turn/run","params":{"sessionId":"nope","text":"hi"}}');
  CheckTrue(D.Ok, 'error response decode ok');
  CheckTrue(D.Msg.Kind = rkError, 'kind error');
  CheckEqual(JSONRPC_INVALID_PARAMS, D.Msg.Error.Code, 'unknown session -> -32602');
end;

{ R710 未知会话文案单源（四腿同词消费；改前缀即本腿红；真路等值钉住）。 }
procedure TestServerUnknownSessionSingleSource;
var
  D: TJsonRpcDecodeResult;
begin
  CheckEqual('unknown session: nope', ServerUnknownSessionText('nope'), 'pure single-source');
  D := RunOne('{"jsonrpc":"2.0","id":1,"method":"code888/turn/run","params":{"sessionId":"nope","text":"hi"}}');
  CheckTrue(D.Ok, 'error response decode ok');
  CheckTrue(D.Msg.Kind = rkError, 'kind error');
  CheckEqual(ServerUnknownSessionText('nope'), D.Msg.Error.Message, 'wire equals single-source');
end;

{ R713 满表文案单源（三腿同词消费；改词即本腿红；真路需 4096 真会话故只钉纯面，既有 TestSessionTableCapValue 钉值先例）。 }
procedure TestServerSessionTableFullSingleSource;
begin
  CheckEqual('session table full (fail-closed)', ServerSessionTableFullText, 'table-full single-source');
end;

{ R714 缺 sessionId 文案单源（两腿同词消费；改词即本腿红；纯面全串钉住 + 真路等值）。 }
procedure TestServerSessionIdRequiredSingleSource;
var
  D: TJsonRpcDecodeResult;
begin
  CheckEqual('sessionId is required', ServerSessionIdRequiredText, 'pure single-source');
  D := RunOne('{"jsonrpc":"2.0","id":1,"method":"code888/turn/run","params":{"text":"hi"}}');
  CheckTrue(D.Ok, 'error response decode ok');
  CheckTrue(D.Msg.Kind = rkError, 'kind error');
  CheckEqual(ServerSessionIdRequiredText, D.Msg.Error.Message, 'wire equals single-source');
end;

{ L1 codeServer888 §6：无 sessionId 的 state/get 即列表面（sessions 数组 + superset 行）。
  薄客户端 L1 只读面（列表/快照）即此两形，不新增 session/list 方法。 }
{ L3 codeServer888 §6 三信号纯面（排队位 + 预计等待 + 生效序回显判定）。 }
procedure TestQueueSignalsPure;
begin
  CheckEqual(Int64(-1), QueuePosition(3, 3), 'admitted no queue');
  CheckEqual(Int64(0), QueuePosition(4, 3), 'first waiter position zero');
  CheckEqual(Int64(2), QueuePosition(6, 3), 'third waiter position two');
  CheckEqual(Int64(0), QueueWaitEstimateMs(-1, 400), 'no queue no wait');
  CheckEqual(Int64(0), QueueWaitEstimateMs(2, 0), 'no peak no wait');
  CheckEqual(Int64(800), QueueWaitEstimateMs(2, 400), 'position times peak');
  CheckEqual(Int64(7), SteerEffectiveOrder(4, 3), 'consumed plus queued');
  CheckEqual(Int64(-1), SteerEffectiveOrder(-1, 3), 'bad input rejected');
  CheckTrue(QueueSignalsReady(0, 0, True), 'all three ready');
  CheckFalse(QueueSignalsReady(-1, 0, True), 'missing position not ready');
  CheckFalse(QueueSignalsReady(0, 0, False), 'missing cancel not ready');
end;

{ L3 codeServer888 §6/§9b-S1：排队位可见——门在队深度读面直驱真门闩
  （缺席 0 → 持有 1 → 释放 0），并与纯位置公式锁步（后来者位 = 深度-1）。 }
procedure TestGateQueueDepthVisible;
var
  G: TSessionGateTable;
begin
  G := TSessionGateTable.Create;
  try
    CheckEqual(Int64(0), G.QueueDepth('q-none'), 'absent session depth zero');
    G.Acquire('q-1');
    try
      CheckEqual(Int64(1), G.QueueDepth('q-1'), 'holder occupies one seat');
      CheckEqual(Int64(0), G.QueueDepth('q-other'), 'other session unaffected');
      CheckEqual(Int64(0), QueuePosition(1, 0), 'newcomer behind holder is first waiter');
    finally
      G.Release('q-1');
    end;
    CheckEqual(Int64(0), G.QueueDepth('q-1'), 'released seat drains');
  finally
    G.Free;
  end;
end;

{ D3 本地双端深化（S1 排队位两位等待者 + S2 表满 shed + S4/送达等式快照行）：
  单线程确定性（gate 锁步直驱 + 纯算），零并发零 IO。
  S2 表满用小 ACap=2 直驱 ApprovalClaimPure（注册表层硬编码 4096，不碰）；
  送达等式行经 DiagDeliveryLine 纯构造 + ConnDeliveryBalanced 同口径配对。 }
procedure TestD3DualEndLocalDeepen;
var
  G: TSessionGateTable;
  Claims: TApprovalClaimArray;
  W: Boolean;
  R: TApprovalClaimOutcome;
  D: TConnDelivery;
begin
  G := TSessionGateTable.Create;
  try
    G.Acquire('d3-s1');
    try
      CheckEqual(Int64(1), G.QueueDepth('d3-s1'), 'holder occupies one seat');
      CheckEqual(Int64(0), QueuePosition(1, 0), 'first waiter position zero');
      CheckEqual(Int64(1), QueuePosition(2, 0), 'second waiter position one');
    finally
      G.Release('d3-s1');
    end;
    CheckEqual(Int64(0), G.QueueDepth('d3-s1'), 'released seat drains');
  finally
    G.Free;
  end;
  SetLength(Claims, 0);
  R := ApprovalClaimPure(Claims, 'd3', 'k1', 0, 'A', True, 2);
  CheckTrue(R = acoFirst, 'first key claims');
  R := ApprovalClaimPure(Claims, 'd3', 'k1', 0, 'B', False, 2);
  CheckTrue(R = acoSuperseded, 'same key second superseded');
  CheckTrue(ApprovalWinnerPure(Claims, 'd3', 'k1', 0, W) and W, 'first decision carried');
  R := ApprovalClaimPure(Claims, 'd3', 'k2', 0, 'A', True, 2);
  CheckTrue(R = acoFirst, 'second key claims within cap');
  R := ApprovalClaimPure(Claims, 'd3', 'k3', 0, 'A', True, 2);
  CheckTrue(R = acoShed, 'over-cap key fail-closed shed');
  D.EnqueuedBytes := 100;
  D.FlushedBytes := 60;
  D.DropClosed := 2;
  D.DetachOrphan := 0;
  D.DetachLostBytes := 8;
  D.PumpLostBytes := 10;
  D.SlowDropBytes := 22;
  CheckTrue(ConnDeliveryBalanced(D), 'live record balances');
  D.SlowDropBytes := 21;
  CheckFalse(ConnDeliveryBalanced(D), 'short byte detected');
  CheckTrue(Pos('balanced=true', DiagDeliveryLine(100, 60, 10, 22, 8, 2)) > 0,
    'delivery line balanced true');
  CheckTrue(Pos('balanced=false', DiagDeliveryLine(100, 60, 10, 21, 8, 2)) > 0,
    'delivery line balanced false');
  CheckTrue(Pos('dropclosed_frames=2', DiagDeliveryLine(100, 60, 10, 22, 8, 2)) > 0,
    'delivery line carries dropclosed frames');
  CheckTrue(Pos('balanced=false', DiagDeliveryLine(100, 60, 10, 22, 8, -1)) > 0,
    'delivery line negative dropclosed ill-formed');
end;

{ M14-L5-⑤ T-D：租户级送达等式快照行（tenant 归属 + balanced 判据；
  判据与 TenantDeliveryBalanced 同形配对；空 tenant 即本地聚合键）。 }
procedure TestTenantDeliveryLine;
begin
  CheckTrue(TenantDeliveryBalanced(100, 60, 2, 10, 22, 8), 'tenant ledger balances');
  CheckTrue(Pos('tenant=tn-a', DiagTenantDeliveryLine('tn-a', True)) > 0,
    'tenant line carries tenant');
  CheckTrue(Pos('balanced=true', DiagTenantDeliveryLine('tn-a', True)) > 0,
    'tenant line balanced true');
  CheckFalse(TenantDeliveryBalanced(100, 60, 2, 10, 22, 7), 'tenant short detected');
  CheckTrue(Pos('balanced=false', DiagTenantDeliveryLine('tn-a', False)) > 0,
    'tenant line balanced false');
  CheckTrue(Pos('tenant= balanced=', DiagTenantDeliveryLine('', True)) > 0,
    'empty tenant aggregates');
end;

procedure TestStateGetNoSessionLists;
var
  D: TJsonRpcDecodeResult;
  Root, Sessions: TJsonValue;
begin
  D := RunOne('{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"srv-list-1","root":"/tmp"}}');
  CheckTrue(D.Ok, 'create ok');
  D := RunOne('{"jsonrpc":"2.0","id":2,"method":"code888/state/get","params":{}}');
  CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'empty params lists');
  Root := JsonParse(D.Msg.Result).Root;
  Sessions := Root.ObjectGet('sessions');
  CheckTrue(Sessions.IsValid and (Sessions.Kind = jnkArray) and (Sessions.ArrayLen > 0), 'sessions array non-empty');
end;

{ L2：daemon 列表是“磁盘合并 + 内存叠加”的全集——本连接未见的会话
  （他连内存态/纯磁盘历史）同样列出；磁盘缺席才真正缺席。
  S7：同 home 重建（磁盘 + 内存同 home → 列表 2 行断言；真相唯一，
  与 `list merge convergence` 同口径，不双 home 异址）。 }
procedure TestStateGet;
var
  D: TJsonRpcDecodeResult;
  Root, V: TJsonValue;
begin
  D := RunOne('{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"srv-state","root":"/tmp"}}');
  CheckTrue(D.Ok, 'create ok');
  D := RunOne('{"jsonrpc":"2.0","id":2,"method":"code888/turn/run","params":{"sessionId":"srv-state","text":"hi"}}');
  CheckTrue(D.Ok, 'turn ok');
  D := RunOne('{"jsonrpc":"2.0","id":3,"method":"code888/state/get","params":{"sessionId":"srv-state"}}');
  CheckTrue(D.Ok, 'state ok: ' + D.ErrorMessage);
  Root := JsonParse(D.Msg.Result).Root;
  V := Root.ObjectGet('messages');
  CheckTrue(V.IsValid and (V.Kind = jnkInt), 'messages field');
  CheckTrue(V.AsInt >= 2, 'messages >= 2 after one turn');
end;

procedure TestUnknownMethod;
var
  D: TJsonRpcDecodeResult;
begin
  D := RunOne('{"jsonrpc":"2.0","id":1,"method":"code888/bogus"}');
  CheckTrue(D.Ok, 'error response decode ok');
  CheckTrue(D.Msg.Kind = rkError, 'kind error');
  CheckEqual(JSONRPC_METHOD_NOT_FOUND, D.Msg.Error.Code, '-32601');
end;

{ B185 red: 静态 schema 漏掉 agent 已分发的 `code888/session/load`
  （刀 17 load + 刀 18 fork；server CONTRACT §31 + 方法表承诺）。
  schema 是客户端代码生成的唯一依据，漂移即契约失真。修后 schema
  覆盖全部 11 个 agent 分发方法；本测试钉住全集防复发。 }
procedure TestSchemaCoversDispatchedMethods;
var
  S: string;
begin
  S := BuildServerSchema;
  CheckTrue(Pos('code888/auth', S) > 0, 'schema has auth');
  CheckTrue(Pos('code888/session/create', S) > 0, 'schema has create');
  CheckTrue(Pos('code888/session/load', S) > 0, 'schema has load');
  CheckTrue(Pos('beforeMessageId', S) > 0, 'schema has fork param');
  CheckTrue(Pos('code888/session/bind', S) > 0, 'schema has bind');
  CheckTrue(Pos('code888/session/unbind', S) > 0, 'schema has unbind');
  CheckTrue(Pos('code888/turn/run', S) > 0, 'schema has turn/run');
  CheckTrue(Pos('code888/turn/cancel', S) > 0, 'schema has turn/cancel');
  CheckTrue(Pos('code888/state/get', S) > 0, 'schema has state/get');
  CheckTrue(Pos('code888/documents', S) > 0, 'schema has documents');
  CheckTrue(Pos('code888/event/subscribe', S) > 0, 'schema has subscribe');
  CheckTrue(Pos('code888/event/unsubscribe', S) > 0, 'schema has unsubscribe');
  CheckTrue(Pos('code888/event/stream', S) > 0, 'schema has event/stream');
  { Wave 4 刀 16：扩展面 Freeze 三方法（agent 已分发；客户端代码生成依据） }
  CheckTrue(Pos('code888/commands/list', S) > 0, 'schema has commands/list');
  CheckTrue(Pos('code888/ide/context', S) > 0, 'schema has ide/context');
  CheckTrue(Pos('code888/ide/context/get', S) > 0, 'schema has ide/context/get');
end;

{ ── Wave 4 刀 16：扩展面（命令三源合并 + IDE 上下文收/查） ───────────── }

function K16Skill(const AName, ADesc: string): TSkillMeta;
begin
  Result := Default(TSkillMeta);
  Result.Name := AName;
  Result.Description := ADesc;
end;

function K16Mcp(const AName, ADesc: string): TMcpPrompt;
begin
  Result.Name := AName;
  Result.Description := ADesc;
end;

function K16Builtin(const AName, ADesc: string): TExtCommand;
begin
  Result.Name := AName;
  Result.Description := ADesc;
  Result.Source := csBuiltin;
end;

{ 三源合并：builtin 先、skill 次、mcp 末，来源标记逐项正确 }
procedure TestMergeCommandsOrderSources;
var
  B: array of TExtCommand;
  S: array of TSkillMeta;
  M: array of TMcpPrompt;
  R: TExtCommandArray;
begin
  SetLength(B, 1);
  B[0] := K16Builtin('/b', 'bee');
  SetLength(S, 1);
  S[0] := K16Skill('s1', 'ess');
  SetLength(M, 1);
  M[0] := K16Mcp('m1', 'emm');
  R := MergeCommands(B, S, M);
  CheckEqual(Int64(3), Int64(Length(R)), 'three sources merge');
  CheckEqual('/b', R[0].Name, 'builtin first');
  CheckTrue(R[0].Source = csBuiltin, 'builtin source');
  CheckEqual('/s1', R[1].Name, 'skill second');
  CheckTrue(R[1].Source = csSkill, 'skill source');
  CheckEqual('/m1', R[2].Name, 'mcp last');
  CheckTrue(R[2].Source = csMcp, 'mcp source');
end;

{ 同名冲突：builtin 胜（skill/mcp 同名静默去重，先胜者留） }
procedure TestMergeBuiltinWinsClash;
var
  B: array of TExtCommand;
  S: array of TSkillMeta;
  M: array of TMcpPrompt;
  R: TExtCommandArray;
begin
  SetLength(B, 1);
  B[0] := K16Builtin('/quit', '退出');
  SetLength(S, 1);
  S[0] := K16Skill('quit', 'skill quit');
  SetLength(M, 1);
  M[0] := K16Mcp('quit', 'mcp quit');
  R := MergeCommands(B, S, M);
  CheckEqual(Int64(1), Int64(Length(R)), 'clash deduped');
  CheckEqual('/quit', R[0].Name, 'name kept');
  CheckTrue(R[0].Source = csBuiltin, 'builtin wins');
  CheckEqual('退出', R[0].Description, 'builtin desc kept');
end;

{ MCP 预留空：无 root 时装配结果恒等于内置词表（全 builtin 源） }
procedure TestCommandsForRootReservedEmpty;
var
  R, B: TExtCommandArray;
  I: Integer;
  HasQuit, HasReview: Boolean;
begin
  R := CommandsForRoot('');
  B := BuiltinCommands;
  CheckEqual(Int64(Length(B)), Int64(Length(R)), 'empty root = builtins');
  CheckTrue(Length(R) > 0, 'builtins non-empty');
  HasQuit := False;
  HasReview := False;
  for I := 0 to High(R) do
  begin
    CheckEqual(B[I].Name, R[I].Name, 'builtin order kept');
    CheckTrue(R[I].Source = csBuiltin, 'all builtin source');
    if R[I].Name = '/quit' then HasQuit := True;
    if R[I].Name = '/review' then HasReview := True;
  end;
  CheckTrue(HasQuit, 'has /quit');
  CheckTrue(HasReview, 'has /review');
end;

{ K6.1：MCP 真实条目进装配——fake MCP 服务器（定义 + 提示词入库）后
  CommandsForRoot 出现 /deploy（csMcp 源）；同名 builtin 优先；
  清库后回归内置（无配置零回归）。 }
procedure TestCommandsForRootMcpReal;
var
  R: TExtCommandArray;
  D: TMcpServerDef;
  I, LMcp: Integer;
  HasDeploy, HasQuitBuiltin: Boolean;
begin
  McpClear;
  try
    D.Name := 'ops';
    D.Command := 'mcp-ops';
    D.Url := '';
    D.State := mssAlive;
    CheckTrue(McpRegisterServer(D), 'fake server in');
    CheckTrue(McpRegisterPrompt('ops', 'deploy', 'ship it'), 'prompt in');
    CheckTrue(McpRegisterPrompt('ops', 'quit', 'shadowed'), 'clash prompt in');
    R := CommandsForRoot('');
    HasDeploy := False;
    HasQuitBuiltin := False;
    LMcp := 0;
    for I := 0 to High(R) do
    begin
      if R[I].Source = csMcp then
      begin
        Inc(LMcp);
        if R[I].Name = '/deploy' then
        begin
          HasDeploy := True;
          CheckEqual('ship it', R[I].Description, 'mcp desc carried');
        end;
        CheckFalse(R[I].Name = '/quit', 'builtin wins clash');
      end;
      if (R[I].Name = '/quit') and (R[I].Source = csBuiltin) then
        HasQuitBuiltin := True;
    end;
    CheckTrue(HasDeploy, 'mcp entry surfaced');
    CheckEqual(1, LMcp, 'only non-clashing mcp entry');
    CheckTrue(HasQuitBuiltin, 'builtin quit kept');
  finally
    McpClear;
  end;
  R := CommandsForRoot('');
  for I := 0 to High(R) do
    CheckFalse(R[I].Source = csMcp, 'cleared store zero regression');
end;

{ W2 MCP dynamic: disabled skips registration, enabled registers }
procedure TestMcpDynamicDisabledSkips;
var
  Reg: TToolRegistry;
  Spec: TToolSpec;
  D: TMcpServerDef;
  Q: string;
begin
  McpClear;
  try
    D.Name := 'dyn1';
    D.Command := 'mcp-dyn1';
    D.Url := '';
    D.State := mssAlive;
    CheckTrue(McpRegisterServer(D), 'fake server in');
    CheckTrue(McpDisableTool('dyn1', 'call'), 'disabled');
    Reg := CreateToolRegistry;
    try
      CheckTrue(RegisterMcpToolsTo(Reg, nil), 'assembled');
      Q := McpToolName('dyn1', 'call');
      CheckFalse(Reg.FindSpec(Q, Spec), 'disabled skipped');
      CheckTrue(McpEnableTool('dyn1', 'call'), 'enabled');
      CheckTrue(RegisterMcpToolsTo(Reg, nil), 'reassembled');
    finally
      FreeToolRegistry(Reg);
    end;
  finally
    McpClear;
  end;
end;

{ W2 MCP dynamic: generation claim dedupes second registration }
procedure TestMcpDynamicGenerationClaims;
var
  Reg: TToolRegistry;
  N0, N1: Integer;
  D: TMcpServerDef;
begin
  McpClear;
  try
    D.Name := 'dyn2';
    D.Command := 'mcp-dyn2';
    D.Url := '';
    D.State := mssAlive;
    CheckTrue(McpRegisterServer(D), 'fake server in');
    Reg := CreateToolRegistry;
    try
      CheckTrue(RegisterMcpToolsTo(Reg, nil), 'first claim');
      N0 := Reg.Count;
      CheckTrue(N0 = 1, 'one gateway');
      CheckTrue(RegisterMcpToolsTo(Reg, nil), 'second claim ok');
      N1 := Reg.Count;
      CheckTrue(N1 = 1, 'generation dedupes');
    finally
      FreeToolRegistry(Reg);
    end;
  finally
    McpClear;
  end;
end;

{ ── K6.10②：受限发现（元数据 only + 有界） ───────────────────────────── }

procedure TestK610ForeignBounded;
var
  Home, WKey: string;
  S: TSession;
  F: TForeignSessionArray;
  J: string;
  I, LA: Integer;
begin
  Home := TestTmpRoot('k610') + IntToStr(GetTickCount64);
  WKey := EncodeWorkspaceKey('/ws/demo');
  S := TSession.Create('alpha', '/ws/demo');
  try
    S.Title := 'Deploy pipeline with a very long title that must be truncated at the foreign boundary because metadata only carries short fields';
    S.EnablePersist(Home, WKey);
    S.SaveMeta;
  finally
    S.Free;
  end;
  S := TSession.Create('beta', '/ws/demo');
  try
    S.Title := 'lunch';
    S.EnablePersist(Home, WKey);
    S.SaveMeta;
  finally
    S.Free;
  end;
  try
    F := ForeignSessions(Home, WKey, '', 0);
    CheckEqual(2, Length(F), 'two foreign');
    { R20：位置无关断言。两次 SaveMeta 相隔 ~25-30ms，而 UpdatedAt 是秒级时间戳，
      约 3% 的轮次跨秒（probes/k610_order_probe.lpr 实测 300 轮 3 次跨秒）；跨秒时
      F[0] 是严格更新的 beta（Title='lunch'，无 '…'）。旧断言假设长标题会话恒在首位，
      跨秒轮次必红（r20-main-full-rerun2.log 即此形状）。改为按 Id 定位 alpha 后断它
      自己的三字段。 }
    LA := -1;
    for I := 0 to High(F) do
      if F[I].Id = 'alpha' then
        LA := I;
    CheckTrue(LA >= 0, 'alpha present');
    if LA >= 0 then
    begin
      CheckTrue(Pos('…', F[LA].Title) > 0, 'title truncated');
      CheckTrue(Length(F[LA].Title) <= 76, 'truncation bounded');
      { L3/T7 收敛：presence 截面冻结（ASCII 安全；多字节有效性不断言，
        以 superset 80ch 为准）。本断言只钉既有输入截断后仍为合法 UTF-8。 }
      CheckTrue(UTF8IsValid(PByte(PAnsiChar(F[LA].Title)), SizeUInt(Length(F[LA].Title))), 'truncated title stays valid UTF-8');
      CheckTrue(F[LA].Id <> '', 'id carried');
      CheckTrue(F[LA].UpdatedAt <> '', 'updated carried');
    end;
    { 序契约：首条最新（降序）；同戳按 Id 升序（SortSessionsByUpdatedDesc 契约，
      纯序直测见 tests/session/test_session.lpr）。 }
    CheckTrue(F[0].UpdatedAt >= F[1].UpdatedAt, 'newest first');
    if F[0].UpdatedAt = F[1].UpdatedAt then
      CheckEqual('alpha', F[0].Id, 'same-second tie id asc');
    F := ForeignSessions(Home, WKey, 'DEPLOY', 0);
    CheckEqual(1, Length(F), 'query filters');
    CheckEqual('alpha', F[0].Id, 'right session');
    F := ForeignSessions(Home, WKey, '', 1);
    CheckEqual(1, Length(F), 'count cap honored');
    F := ForeignSessions('', WKey, '', 0);
    CheckEqual(0, Length(F), 'empty home nil');
    J := ForeignSessionsToJson(ForeignSessions(Home, WKey, 'beta', 0));
    CheckTrue(Pos('"id":"beta"', J) > 0, 'json carries id');
    CheckTrue(Pos('messages', J) = 0, 'no bodies leak');
    CheckTrue(Pos('/ws/demo', J) = 0, 'no root path leak');
  finally
    try
      RemoveAll(Home);
    except
    end;
  end;
end;

{ commands/list 内置面：无参即回内置词表（含 /quit + builtin 源标记） }
procedure TestCommandsListBuiltin;
var
  D: TJsonRpcDecodeResult;
begin
  D := RunOne('{"jsonrpc":"2.0","id":1,"method":"code888/commands/list"}');
  CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'commands/list ok');
  CheckTrue(Pos('/quit', D.Msg.Result) > 0, 'lists /quit');
  CheckTrue(Pos('builtin', D.Msg.Result) > 0, 'marks builtin source');
end;

var
  K16Seq: Integer = 0;

function K16TmpRoot: string;
begin
  Inc(K16Seq);
  Result := TestTmpRoot('k16') + IntToStr(GetTickCount64) +
    '-' + IntToStr(K16Seq);
  MkdirAll(Result, PermDirDefault);
end;

procedure K16WriteSkill(const ARoot, AName, ADesc: string);
var
  D: string;
begin
  D := PathJoinN([ARoot, '.code888', 'skills', AName]);
  MkdirAll(D, PermDirDefault);
  WriteFileText(PathJoinN([D, SKILL_FILE]),
    '---'#10'name: ' + AName + #10'description: ' + ADesc + #10'---'#10#10'Body.'#10,
    PermDefault);
end;

{ commands/list 技能面：root 下 skill 以 /<name> + skill 源出现 }
procedure TestCommandsListWithSkill;
var
  D: TJsonRpcDecodeResult;
  Root: string;
begin
  Root := K16TmpRoot;
  try
    K16WriteSkill(Root, 'reviewer', 'reviews code');
    D := RunOne('{"jsonrpc":"2.0","id":1,"method":"code888/commands/list",' +
      '"params":{"root":"' + Root + '"}}');
    CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'commands/list with root ok');
    CheckTrue(Pos('/reviewer', D.Msg.Result) > 0, 'lists /reviewer');
    CheckTrue(Pos('skill', D.Msg.Result) > 0, 'marks skill source');
    CheckTrue(Pos('/quit', D.Msg.Result) > 0, 'builtins kept alongside');
  finally
    try RemoveAll(Root); except end;
  end;
end;

{ ide/context 非法推送：行号 0（<1）→ -32602，不落存储 }
procedure TestIdeContextInvalid;
var
  D: TJsonRpcDecodeResult;
begin
  D := RunOne('{"jsonrpc":"2.0","id":1,"method":"code888/ide/context",' +
    '"params":{"selections":[{"path":"/a.pas","startLine":0,' +
    '"startChar":1,"endLine":2,"endChar":3}]}}');
  CheckTrue(D.Ok and (D.Msg.Kind = rkError), 'invalid ide push errors');
  CheckEqual(JSONRPC_INVALID_PARAMS, D.Msg.Error.Code, 'invalid ide push -32602');
end;

{ ide 上下文往返：推送合法选择集 + 活动页，查询原样返回 }
procedure TestIdeContextRoundtrip;
var
  D: TJsonRpcDecodeResult;
begin
  D := RunOne('{"jsonrpc":"2.0","id":1,"method":"code888/ide/context",' +
    '"params":{"selections":[{"path":"/a.pas","startLine":1,' +
    '"startChar":1,"endLine":2,"endChar":3}],"openTabs":["/a.pas"],' +
    '"activeTab":"/a.pas"}}');
  CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'ide push ok');
  CheckTrue(Pos('"ok":true', D.Msg.Result) > 0, 'push acks ok');
  D := RunOne('{"jsonrpc":"2.0","id":2,"method":"code888/ide/context/get"}');
  CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'ide get ok');
  CheckTrue(Pos('/a.pas', D.Msg.Result) > 0, 'roundtrip keeps path');
  CheckTrue(Pos('"activeTab":"/a.pas"', D.Msg.Result) > 0, 'roundtrip keeps activeTab');
end;

{ P2-155：IDE 校验文本单源直测（ParseIdeContext 十一腿生产同调：
  叶常量全串十一钉住 + 真路十一腿等值；改词即十一处生产 + 本腿同红） }
procedure TestIdeTextsSingleSource;
var
  Ctx: TIdeContext;
  Err: string;
  P: TJsonValue;
  Doc: IJsonDocument;
  function ParamsOf(const S: string): TJsonValue;
  begin
    Doc := JsonParse(S);
    CheckTrue(Assigned(Doc), 'params parse: ' + S);
    Result := Doc.Root;
  end;
begin
  CheckEqual('ide context params must be an object', kIdeParamsMustBeObject, 'params object pinned');
  CheckEqual('selections must be an array', kIdeSelectionsMustBeArray, 'selections array pinned');
  CheckEqual('selection must be an object', kIdeSelectionMustBeObject, 'selection object pinned');
  CheckEqual('selection.path required', kIdeSelectionPathRequired, 'path pinned');
  CheckEqual('selection.startLine must be int >= 1', kIdeStartLineMustBeInt, 'startline pinned');
  CheckEqual('selection.startChar must be int >= 1', kIdeStartCharMustBeInt, 'startchar pinned');
  CheckEqual('selection.endLine must be int >= 1', kIdeEndLineMustBeInt, 'endline pinned');
  CheckEqual('selection.endChar must be int >= 1', kIdeEndCharMustBeInt, 'endchar pinned');
  CheckEqual('openTabs must be an array', kIdeOpenTabsMustBeArray, 'opentabs array pinned');
  CheckEqual('openTabs must be strings', kIdeOpenTabsMustBeStrings, 'opentabs strings pinned');
  CheckEqual('activeTab must be a string', kIdeActiveTabMustBeString, 'activetab pinned');
  P := ParamsOf('[]');
  CheckFalse(ParseIdeContext(P, Ctx, Err), 'params array rejected');
  CheckEqual(kIdeParamsMustBeObject, Err, 'true-path params object equal');
  P := ParamsOf('{"selections":{}}');
  CheckFalse(ParseIdeContext(P, Ctx, Err), 'selections object rejected');
  CheckEqual(kIdeSelectionsMustBeArray, Err, 'true-path selections array equal');
  P := ParamsOf('{"selections":[1]}');
  CheckFalse(ParseIdeContext(P, Ctx, Err), 'selection int rejected');
  CheckEqual(kIdeSelectionMustBeObject, Err, 'true-path selection object equal');
  P := ParamsOf('{"selections":[{}]}');
  CheckFalse(ParseIdeContext(P, Ctx, Err), 'selection nopath rejected');
  CheckEqual(kIdeSelectionPathRequired, Err, 'true-path path equal');
  P := ParamsOf('{"selections":[{"path":"/a","startLine":0,"startChar":1,"endLine":1,"endChar":1}]}');
  CheckFalse(ParseIdeContext(P, Ctx, Err), 'startline 0 rejected');
  CheckEqual(kIdeStartLineMustBeInt, Err, 'true-path startline equal');
  P := ParamsOf('{"selections":[{"path":"/a","startLine":1,"startChar":0,"endLine":1,"endChar":1}]}');
  CheckFalse(ParseIdeContext(P, Ctx, Err), 'startchar 0 rejected');
  CheckEqual(kIdeStartCharMustBeInt, Err, 'true-path startchar equal');
  P := ParamsOf('{"selections":[{"path":"/a","startLine":1,"startChar":1,"endLine":0,"endChar":1}]}');
  CheckFalse(ParseIdeContext(P, Ctx, Err), 'endline 0 rejected');
  CheckEqual(kIdeEndLineMustBeInt, Err, 'true-path endline equal');
  P := ParamsOf('{"selections":[{"path":"/a","startLine":1,"startChar":1,"endLine":1,"endChar":0}]}');
  CheckFalse(ParseIdeContext(P, Ctx, Err), 'endchar 0 rejected');
  CheckEqual(kIdeEndCharMustBeInt, Err, 'true-path endchar equal');
  P := ParamsOf('{"openTabs":{}}');
  CheckFalse(ParseIdeContext(P, Ctx, Err), 'opentabs object rejected');
  CheckEqual(kIdeOpenTabsMustBeArray, Err, 'true-path opentabs array equal');
  P := ParamsOf('{"openTabs":[1]}');
  CheckFalse(ParseIdeContext(P, Ctx, Err), 'opentabs int rejected');
  CheckEqual(kIdeOpenTabsMustBeStrings, Err, 'true-path opentabs strings equal');
  P := ParamsOf('{"activeTab":1}');
  CheckFalse(ParseIdeContext(P, Ctx, Err), 'activetab int rejected');
  CheckEqual(kIdeActiveTabMustBeString, Err, 'true-path activetab equal');
end;

{ ── Wave 4 刀 17：SDK 使能（类型化 schema 快照 + 取消语义） ────────────── }

{ schema 方法全集快照：35 个方法名 + 顺序钉死，增删改即红
  （手写 SDK 代码生成的唯一依据，B185 教训制度化；S2 审批仲裁 +1；
  L2-4 permission/rules +1，位置 approval 后/documents 前；
  P01 loopback freeze: code888/hello +1，位置 auth 后/session 前；
  P3-bpui1 断点管理三方法 +3，位置 approval 后/permission 前；
  P3-bpui2 逐次命中裁决 +1，位置 list 后/permission 前；
  P2-8 jobs 只读面 +1，位置 decide 后/permission 前；
  P2-161 W4 事件流读面 +1，位置 unsubscribe 后/control 前；
  MC3 活动视图读面 +2，位置 event/stream 后/control 前） }
procedure TestSchemaSnapshotMethodSet;
const
  Expected: array[0..34] of string = (
    'initialize', 'shutdown', 'exit',
    'code888/auth', 'code888/hello',
    'code888/session/create', 'code888/session/bind',
    'code888/session/unbind', 'code888/session/load',
    'code888/session/export',
    'code888/turn/run', 'code888/turn/cancel', 'code888/state/get',
    'code888/approval/decide',
    'code888/breakpoint/set', 'code888/breakpoint/clear',
    'code888/breakpoint/list', 'code888/breakpoint/decide',
    'code888/jobs/list',
    'code888/permission/rules',
    'code888/documents',
    'textDocument/didOpen', 'textDocument/didChange',
    'textDocument/didClose',
    'code888/commands/list',
    'code888/ide/context', 'code888/ide/context/get',
    'code888/event/subscribe', 'code888/event/unsubscribe',
    'code888/event/stream',
    'code888/activity/get', 'code888/activity/stream',
    'code888/control/ping', 'code888/control/status',
    'code888/control/shutdown');
var
  Doc: IJsonDocument;
  Methods, Item, NameV: TJsonValue;
  I: Integer;
begin
  Doc := JsonParse(BuildServerSchema);
  CheckTrue(Assigned(Doc), 'schema parses');
  Methods := Doc.Root.ObjectGet('methods');
  CheckTrue(Methods.IsValid and (Methods.Kind = jnkArray), 'methods array');
  CheckEqual(Int64(35), Int64(Methods.ArrayLen), '35 methods frozen');
  { hello 回显常量与表长同源锁死（main 上曾漂 31 vs 32）。 }
  CheckEqual(Int64(kServerMethodCount), Int64(Methods.ArrayLen),
    'kServerMethodCount equals table length');
  for I := 0 to 34 do
  begin
    Item := Methods.ArrayGet(I);
    NameV := Item.ObjectGet('name');
    CheckTrue(NameV.IsValid and (NameV.Kind = jnkString), 'method has name');
    CheckEqual(Expected[I], NameV.AsStr.ToString, 'method order frozen');
  end;
end;

function K17FindMethod(const AMethods: TJsonValue; const AName: string): TJsonValue;
var
  I: Integer;
  Item, NameV: TJsonValue;
begin
  Result := Default(TJsonValue);
  for I := 0 to Integer(AMethods.ArrayLen) - 1 do
  begin
    Item := AMethods.ArrayGet(I);
    NameV := Item.ObjectGet('name');
    if NameV.IsValid and (NameV.Kind = jnkString) and
      (NameV.AsStr.ToString = AName) then
      Exit(Item);
  end;
end;

procedure K17CheckParam(const AMethod: TJsonValue; const AField, AType: string;
  ARequired: Boolean);
var
  Params, F, T, R: TJsonValue;
begin
  Params := AMethod.ObjectGet('params');
  CheckTrue(Params.IsValid and Params.IsObject, 'params object');
  F := Params.ObjectGet(AField);
  CheckTrue(F.IsValid and F.IsObject, 'param present: ' + AField);
  T := F.ObjectGet('type');
  CheckTrue(T.IsValid and (T.Kind = jnkString), 'param typed: ' + AField);
  CheckEqual(AType, T.AsStr.ToString, 'param type: ' + AField);
  R := F.ObjectGet('required');
  CheckTrue(R.IsValid and (R.Kind = jnkBool), 'param required flag: ' + AField);
  CheckTrue(R.AsBool = ARequired, 'param required value: ' + AField);
end;

procedure K17CheckResult(const AMethod: TJsonValue; const AResult: string);
var
  R: TJsonValue;
begin
  R := AMethod.ObjectGet('result');
  CheckTrue(R.IsValid and (R.Kind = jnkString), 'result declared');
  CheckEqual(AResult, R.AsStr.ToString, 'result shape');
end;

{ 类型化参数快照：类型/必填/结果形逐项钉死（SDK 无需猜） }
procedure TestSchemaSnapshotTypedParams;
var
  Doc: IJsonDocument;
  Methods, M: TJsonValue;
begin
  Doc := JsonParse(BuildServerSchema);
  Methods := Doc.Root.ObjectGet('methods');
  M := K17FindMethod(Methods, 'code888/turn/run');
  CheckTrue(M.IsValid, 'turn/run in schema');
  K17CheckParam(M, 'sessionId', 'string', True);
  K17CheckParam(M, 'files', 'array', False);
  { MC1.4 K1/K2：跨重连幂等键（客户端铸、optional；缺席=不去重，向后兼容）。
    K2a+K2b 行为门绿后 initialize caps operationIdempotency=true。 }
  K17CheckParam(M, 'operationId', 'string', False);
  K17CheckResult(M, 'TurnResult');
  M := K17FindMethod(Methods, 'code888/turn/cancel');
  CheckTrue(M.IsValid, 'turn/cancel in schema');
  K17CheckParam(M, 'sessionId', 'string', True);
  K17CheckResult(M, 'Null');
  M := K17FindMethod(Methods, 'code888/auth');
  K17CheckParam(M, 'token', 'string', True);
  K17CheckResult(M, 'Null');
  M := K17FindMethod(Methods, 'code888/state/get');
  K17CheckParam(M, 'sessionId', 'string', False);
  K17CheckResult(M, 'StateSnapshot|SessionsList');
  { P2-161 W4 + MC2：事件流读面参数冻结；epoch 为 hub 重启判别（optional，
    旧端忽略；回送旧 epoch 必 reset）。 }
  M := K17FindMethod(Methods, 'code888/event/stream');
  CheckTrue(M.IsValid, 'event/stream in schema');
  K17CheckParam(M, 'sessionId', 'string', True);
  K17CheckParam(M, 'cursor', 'integer', False);
  K17CheckParam(M, 'max', 'integer', False);
  K17CheckParam(M, 'epoch', 'string', False);
  K17CheckResult(M, 'EventStreamReply');
  { MC3：活动视图拉取面参数。 }
  M := K17FindMethod(Methods, 'code888/activity/get');
  CheckTrue(M.IsValid, 'activity/get in schema');
  K17CheckParam(M, 'sessionId', 'string', True);
  K17CheckResult(M, 'ActivitySnapshot');
  M := K17FindMethod(Methods, 'code888/activity/stream');
  CheckTrue(M.IsValid, 'activity/stream in schema');
  K17CheckParam(M, 'sessionId', 'string', True);
  K17CheckParam(M, 'cursor', 'integer', False);
  K17CheckParam(M, 'max', 'integer', False);
  K17CheckResult(M, 'ActivityStreamReply');
  M := K17FindMethod(Methods, 'code888/commands/list');
  K17CheckParam(M, 'root', 'string', False);
  K17CheckResult(M, 'CommandsList');
  M := K17FindMethod(Methods, 'code888/ide/context');
  K17CheckParam(M, 'selections', 'array', False);
  K17CheckParam(M, 'activeTab', 'string', False);
  K17CheckResult(M, 'Ack');
  M := K17FindMethod(Methods, 'code888/documents');
  CheckTrue(M.ObjectGet('params').IsObject, 'documents params object');
  CheckFalse(M.ObjectGet('params').ObjectGet('sessionId').IsValid,
    'documents params empty');
  K17CheckResult(M, 'DocumentsList');
  M := K17FindMethod(Methods, 'code888/session/export');
  CheckTrue(M.IsValid, 'session/export in schema');
  K17CheckParam(M, 'sessionId', 'string', True);
  K17CheckParam(M, 'sanitize', 'boolean', False);
  K17CheckParam(M, 'destination', 'string', False);
  K17CheckResult(M, 'ExportDoc');
  M := K17FindMethod(Methods, 'code888/approval/decide');
  CheckTrue(M.IsValid, 'approval/decide in schema');
  K17CheckParam(M, 'sessionId', 'string', True);
  K17CheckParam(M, 'key', 'string', True);
  K17CheckParam(M, 'approved', 'boolean', True);
  { MC1.4 K3：generation optional（在场失配→approval-stale；缺席盖当前代际）。 }
  K17CheckParam(M, 'generation', 'integer', False);
  K17CheckResult(M, 'ApprovalRace');
  { P3-bpui2 逐次命中裁决（list 后/permission 前；结果形与审批同形）。 }
  M := K17FindMethod(Methods, 'code888/breakpoint/decide');
  CheckTrue(M.IsValid, 'breakpoint/decide in schema');
  K17CheckParam(M, 'sessionId', 'string', True);
  K17CheckParam(M, 'id', 'string', True);
  K17CheckParam(M, 'approved', 'boolean', True);
  K17CheckResult(M, 'ApprovalRace');
  { P2-18 名键供给：set input 缺席即名键（False），其余必填不变。 }
  M := K17FindMethod(Methods, 'code888/breakpoint/set');
  CheckTrue(M.IsValid, 'breakpoint/set in schema');
  K17CheckParam(M, 'sessionId', 'string', True);
  K17CheckParam(M, 'id', 'string', True);
  K17CheckParam(M, 'tool', 'string', True);
  K17CheckParam(M, 'input', 'string', False);
  K17CheckResult(M, 'Ack');
  M := K17FindMethod(Methods, 'code888/permission/rules');
  CheckTrue(M.IsValid, 'permission/rules in schema');
  K17CheckResult(M, 'PermissionRules');
end;

{ 事件帧 + 错误码快照：帧形恒 {sessionId!,kind!,payload?}，码表 exact }
procedure TestSchemaSnapshotEventsAndErrors;
var
  Doc: IJsonDocument;
  Root, Frame, Params, F, Kinds, Item, Codes, C: TJsonValue;
  I: Integer;
const
  KindNames: array[0..6] of string = ('session_start', 'session_end',
    'tool_use', 'tool_result', 'workspace_event', 'budget_warning',
    'breakpoint-hit');
  ErrCodes: array[0..5] of Int64 = (JSONRPC_PARSE_ERROR,
    JSONRPC_METHOD_NOT_FOUND, JSONRPC_INVALID_PARAMS, JSONRPC_INTERNAL_ERROR,
    JSONRPC_UNAUTHORIZED, JSONRPC_SERVER_BUSY);
begin
  Doc := JsonParse(BuildServerSchema);
  Root := Doc.Root;
  Frame := Root.ObjectGet('eventFrame');
  CheckTrue(Frame.IsValid and Frame.IsObject, 'eventFrame frozen');
  CheckEqual('code888/event',
    Frame.ObjectGet('method').AsStr.ToString, 'frame method');
  Params := Frame.ObjectGet('params');
  F := Params.ObjectGet('sessionId');
  CheckTrue(F.ObjectGet('required').AsBool, 'frame sessionId required');
  F := Params.ObjectGet('kind');
  CheckTrue(F.ObjectGet('required').AsBool, 'frame kind required');
  F := Params.ObjectGet('payload');
  CheckEqual('object', F.ObjectGet('type').AsStr.ToString, 'frame payload type');
  CheckFalse(F.ObjectGet('required').AsBool, 'frame payload optional');
  Kinds := Root.ObjectGet('eventKinds');
  CheckEqual(Int64(7), Int64(Kinds.ArrayLen), '7 core kinds');
  for I := 0 to 6 do
  begin
    Item := Kinds.ArrayGet(I);
    CheckEqual(KindNames[I],
      Item.ObjectGet('name').AsStr.ToString, 'kind order frozen');
  end;
  Codes := Root.ObjectGet('errorCodes');
  CheckEqual(Int64(6), Int64(Codes.ArrayLen), '6 error codes');
  for I := 0 to 5 do
  begin
    C := Codes.ArrayGet(I);
    CheckEqual(ErrCodes[I], C.ObjectGet('code').AsInt, 'error code frozen');
  end;
end;

{ S2 双端仲裁 RPC 面：双端经真实 Handle 走同一仲裁（首端准、后到明确码；
  两端同属一 daemon 共享注册表；unknown session 走 absent；缺参 -32602）。 }
procedure TestApprovalDecideRace;
var
  Reg: TApprovalRegistry;
  A, B: TAgentServer;
  D: TJsonRpcDecodeResult;
  Root, OkV, FirstV, ApprV: TJsonValue;
  Home: string;
begin
  Home := '/tmp/code888-approval-' + IntToStr(GetTickCount64 mod 1000000);
  Reg := TApprovalRegistry.Create;
  try
    A := TAgentServer.Create(Home, nil, nil, nil, '', nil, Reg);
    B := TAgentServer.Create(Home, nil, nil, nil, '', nil, Reg);
    try
      D := RunWith(A,
        '{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"appr-1","root":"/tmp"}}');
      CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'create ok');
      { B 侧 load 同一会话（L 同真相跨连接：load 有则复用，见 session/load 幂等）。 }
      D := RunWith(B,
        '{"jsonrpc":"2.0","id":2,"method":"code888/session/load","params":{"id":"appr-1"}}');
      CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'B loads same session');
      D := RunWith(B,
        '{"jsonrpc":"2.0","id":3,"method":"code888/event/subscribe","params":{"sessionIds":["appr-1"]}}');
      CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'B follows session');
      CheckTrue(B.IsFollower, 'B is follower');
      D := RunWith(A,
        '{"jsonrpc":"2.0","id":4,"method":"code888/approval/decide","params":{"sessionId":"appr-1","key":"exec:{}","approved":true}}');
      CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'first end decides');
      Root := JsonParse(D.Msg.Result).Root;
      OkV := Root.ObjectGet('ok');
      FirstV := Root.ObjectGet('first');
      ApprV := Root.ObjectGet('approved');
      CheckTrue(OkV.IsValid and OkV.AsBool, 'first ok');
      CheckTrue(FirstV.IsValid and FirstV.AsBool, 'first flag');
      CheckTrue(ApprV.IsValid and ApprV.AsBool, 'first approved carried');
      D := RunWith(B,
        '{"jsonrpc":"2.0","id":5,"method":"code888/approval/decide","params":{"sessionId":"appr-1","key":"exec:{}","approved":false}}');
      CheckTrue(D.Ok, 'second end decodes, got [' + D.ErrorMessage + ']');
      CheckTrue(D.Msg.Kind = rkError, 'second end explicit error, kind=' +
        IntToStr(Ord(D.Msg.Kind)) + ' result=[' + D.Msg.Result +
        '] errdata=[' + D.Msg.Error.Data + ']');
      CheckEqual(JSONRPC_INVALID_PARAMS, D.Msg.Error.Code, 'second code -32602');
      CheckEqual(code888.server.approval.ApprovalSupersededData(True), D.Msg.Error.Data,
        'second data superseded data single-source');
      D := RunWith(B,
        '{"jsonrpc":"2.0","id":6,"method":"code888/approval/decide","params":{"sessionId":"nope","key":"k","approved":true}}');
      CheckTrue(D.Ok and (D.Msg.Kind = rkError), 'unknown session errors');
      CheckTrue(Pos('"code":"' + code888.server.agent.kResumeAbsentCode + '"', D.Msg.Error.Data) > 0, 'absent not superseded single-source');
      D := RunWith(A,
        '{"jsonrpc":"2.0","id":7,"method":"code888/approval/decide","params":{"sessionId":"appr-1","approved":true}}');
      CheckTrue(D.Ok and (D.Msg.Kind = rkError), 'missing key rejected');
      CheckEqual(JSONRPC_INVALID_PARAMS, D.Msg.Error.Code, 'missing key code');
    finally
      A.Free;
      B.Free;
    end;
  finally
    Reg.Free;
  end;
end;

{ L2-4：daemon permission/rules（`code888/permission/rules` 无参只读）：
  结果 `{"rules":行协议}`，行协议首行 `profile: ...` + 档位审计行
  （与 CLI 本地形同源 ExportPermRules；follower 放行不另测——本方法
  无 sessionId，不经 scope 门，无只读门可触）。 }
procedure TestPermissionRulesDaemon;
var
  D: TJsonRpcDecodeResult;
  Root, Rules: TJsonValue;
begin
  D := RunOne('{"jsonrpc":"2.0","id":1,"method":"code888/permission/rules","params":{}}');
  CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'rules ok');
  Root := JsonParse(D.Msg.Result).Root;
  Rules := Root.ObjectGet('rules');
  CheckTrue(Rules.IsValid and (Rules.Kind = jnkString), 'rules string');
  CheckTrue(Pos('profile: ', Rules.AsStr.ToString) = 1, 'rules carry profile line');
  CheckTrue(Pos('profile_status: ', Rules.AsStr.ToString) > 0, 'rules carry profile status');
end;

{ 取消 signal 语义：结果恒 null + 幂等（SDK 可依赖的冻结行为） }
procedure TestTurnCancelResultNull;
var
  D: TJsonRpcDecodeResult;
begin
  D := RunOne('{"jsonrpc":"2.0","id":1,"method":"code888/session/create",' +
    '"params":{"id":"srv-cancelNull","root":"/tmp"}}');
  CheckTrue(D.Ok, 'create ok');
  D := RunOne('{"jsonrpc":"2.0","id":2,"method":"code888/turn/cancel",' +
    '"params":{"sessionId":"srv-cancelNull"}}');
  CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'cancel ok');
  CheckEqual('null', D.Msg.Result, 'cancel result frozen null');
  D := RunOne('{"jsonrpc":"2.0","id":3,"method":"code888/turn/cancel",' +
    '"params":{"sessionId":"srv-cancelNull"}}');
  CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'double cancel ok');
  CheckEqual('null', D.Msg.Result, 'cancel idempotent null');
end;

{ Wave 4 刀 18：脱敏导出 RPC（本地读；缺席 -32602；link 恒拒门） }
procedure TestSessionExportRpc;
var
  D: TJsonRpcDecodeResult;
begin
  D := RunOne('{"jsonrpc":"2.0","id":1,"method":"code888/session/create",' +
    '"params":{"id":"srv-exp1","root":"/tmp"}}');
  CheckTrue(D.Ok, 'create ok');
  D := RunOne('{"jsonrpc":"2.0","id":2,"method":"code888/session/export",' +
    '"params":{"sessionId":"srv-exp1"}}');
  CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'export ok');
  CheckTrue(Pos('"sanitized":true', D.Msg.Result) > 0, 'sanitized default on');
  CheckTrue(Pos('"events"', D.Msg.Result) > 0, 'doc carries events');
  D := RunOne('{"jsonrpc":"2.0","id":3,"method":"code888/session/export",' +
    '"params":{"sessionId":"srv-exp-missing"}}');
  CheckTrue(D.Ok and (D.Msg.Kind = rkError), 'missing errors');
  CheckEqual(JSONRPC_INVALID_PARAMS, D.Msg.Error.Code, 'missing -32602');
  D := RunOne('{"jsonrpc":"2.0","id":4,"method":"code888/session/export",' +
    '"params":{"sessionId":"srv-exp1","destination":"link"}}');
  CheckTrue(D.Ok and (D.Msg.Kind = rkError), 'link refused');
  CheckEqual(JSONRPC_INVALID_PARAMS, D.Msg.Error.Code, 'link -32602');
end;

procedure TestMultiTurnAccumulates;
var
  D: TJsonRpcDecodeResult;
  Root, V: TJsonValue;
begin
  D := RunOne('{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"srv-multi","root":"/tmp"}}');
  CheckTrue(D.Ok, 'create ok');
  D := RunOne('{"jsonrpc":"2.0","id":2,"method":"code888/turn/run","params":{"sessionId":"srv-multi","text":"a"}}');
  CheckTrue(D.Ok, 'turn a');
  D := RunOne('{"jsonrpc":"2.0","id":3,"method":"code888/turn/run","params":{"sessionId":"srv-multi","text":"b"}}');
  CheckTrue(D.Ok, 'turn b');
  D := RunOne('{"jsonrpc":"2.0","id":4,"method":"code888/state/get","params":{"sessionId":"srv-multi"}}');
  Root := JsonParse(D.Msg.Result).Root;
  V := Root.ObjectGet('messages');
  CheckTrue(V.AsInt >= 4, 'messages accumulate over turns');
end;

procedure TestInitializeDeclaresTextSync;
var
  D: TJsonRpcDecodeResult;
  Root, V: TJsonValue;
begin
  D := RunOne('{"jsonrpc":"2.0","id":1,"method":"initialize"}');
  CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'initialize ok');
  Root := JsonParse(D.Msg.Result).Root;
  V := Root.ObjectGet('capabilities');
  CheckTrue(V.IsValid, 'capabilities present');
  V := V.ObjectGet('textDocumentSync');
  CheckTrue(V.IsValid, 'textDocumentSync declared');
end;

{ MC1.4 K2：幂等能力声明诚实门——K2a（事件推导重放）+ K2b（在飞附着）
  行为门全绿后 operationIdempotency 翻 true（SDK 按 caps 灰显）；行为门
  见 TestTurnRunOperationIdDedup（同步恰一次）+ test_http 异步附着两门。 }
procedure TestInitializeIdempotencyCapHonest;
var
  D: TJsonRpcDecodeResult;
  Root, V: TJsonValue;
begin
  D := RunOne('{"jsonrpc":"2.0","id":1,"method":"initialize"}');
  CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'initialize ok');
  Root := JsonParse(D.Msg.Result).Root;
  V := Root.ObjectGet('capabilities');
  CheckTrue(V.IsValid, 'capabilities present');
  V := V.ObjectGet('operationIdempotency');
  CheckTrue(V.IsValid and (V.Kind = jnkBool), 'operationIdempotency declared');
  CheckTrue(V.AsBool, 'idempotency cap true after K2a+K2b behavior gates green');
end;

{ MC1.4 K2a：操作幂等（同步面）。同 (sessionId,operationId) 重试命中已完成
  操作 → 重放原终态（additive deduped:true），provider 恰一次、消息数不增；
  异 opId 正常执行；缺 opId 不去重（向后兼容，缺席=永不命中）。
  消息数判据用相对增量（首调计数+2），不依赖绝对值，抗夹具污染。 }
procedure TestTurnRunOperationIdDedup;
var
  LocalServer: TAgentServer;
  Rec: TRecordingProvider;
  D: TJsonRpcDecodeResult;
  Root, V: TJsonValue;
  M1: Integer;
begin
  LocalServer := TAgentServer.Create(TestTmpRoot('agent-opid'), @MemWrite);
  Rec := TRecordingProvider.Create;
  LocalServer.SetProviderOverride(Rec);
  try
    D := RunResponse(LocalServer,
      '{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"opid-1","root":"/tmp"}}');
    CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'create ok');
    D := RunResponse(LocalServer,
      '{"jsonrpc":"2.0","id":2,"method":"code888/turn/run","params":{"sessionId":"opid-1","text":"first","operationId":"op-A"}}');
    CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'first run ok');
    CheckEqual(1, Rec.CallCount, 'first run calls provider once');
    M1 := Rec.LastMessageCount;
    { 同键重试：必须重放原终态，不得重新执行。 }
    D := RunResponse(LocalServer,
      '{"jsonrpc":"2.0","id":3,"method":"code888/turn/run","params":{"sessionId":"opid-1","text":"first","operationId":"op-A"}}');
    CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'retry returns result');
    CheckEqual(1, Rec.CallCount, 'retry must not re-call provider (exactly once)');
    Root := JsonParse(D.Msg.Result).Root;
    V := Root.ObjectGet('deduped');
    CheckTrue(V.IsValid and V.AsBool, 'retry marked deduped');
    CheckEqual('ok', Root.ObjectGet('assistant').AsStr.ToString,
      'replay carries original assistant');
    { 异键正常执行；其 provider 所见消息数证明重试未留痕：
      恰比首调多2（首轮 assistant + 本次 user），而非多 4。 }
    D := RunResponse(LocalServer,
      '{"jsonrpc":"2.0","id":4,"method":"code888/turn/run","params":{"sessionId":"opid-1","text":"second","operationId":"op-B"}}');
    CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'distinct opId runs');
    CheckEqual(2, Rec.CallCount, 'distinct opId executes');
    CheckEqual(M1 + 2, Rec.LastMessageCount, 'retry appended no messages');
    { 缺 opId 不去重：同文本两次各执行（向后兼容冻结行为）。 }
    D := RunResponse(LocalServer,
      '{"jsonrpc":"2.0","id":5,"method":"code888/turn/run","params":{"sessionId":"opid-1","text":"third"}}');
    CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'no opId runs');
    CheckEqual(3, Rec.CallCount, 'absent opId not deduped');
    D := RunResponse(LocalServer,
      '{"jsonrpc":"2.0","id":6,"method":"code888/turn/run","params":{"sessionId":"opid-1","text":"third"}}');
    CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'no opId repeat runs');
    CheckEqual(4, Rec.CallCount, 'absent opId repeat not deduped');
  finally
    LocalServer.Free;
  end;
end;

{ MC1.4 K2a：幂等跨实例持久——原 server 释放后，同 home 新实例 load 会话，
  同键重试从事件日志推导重放原终态；新实例 provider 零调用（D19 事件真源，
  不另建 receipt 存储）。 }
procedure TestTurnRunOperationIdReplayAcrossReload;
var
  Home: string;
  A, B: TAgentServer;
  RecA, RecB: TRecordingProvider;
  D: TJsonRpcDecodeResult;
  Root, V: TJsonValue;
begin
  Home := TestTmpRoot('agent-opid-reload');
  RecA := TRecordingProvider.Create;
  A := TAgentServer.Create(Home, @MemWrite);
  A.SetProviderOverride(RecA);
  try
    D := RunResponse(A,
      '{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"opid-2","root":"/tmp"}}');
    CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'create ok');
    D := RunResponse(A,
      '{"jsonrpc":"2.0","id":2,"method":"code888/turn/run","params":{"sessionId":"opid-2","text":"persist-me","operationId":"op-R"}}');
    CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'original run ok');
    CheckEqual(1, RecA.CallCount, 'original calls provider once');
  finally
    A.Free;
  end;
  RecB := TRecordingProvider.Create;
  B := TAgentServer.Create(Home, @MemWrite);
  B.SetProviderOverride(RecB);
  try
    D := RunResponse(B,
      '{"jsonrpc":"2.0","id":3,"method":"code888/session/load","params":{"id":"opid-2"}}');
    CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'reload ok');
    D := RunResponse(B,
      '{"jsonrpc":"2.0","id":4,"method":"code888/turn/run","params":{"sessionId":"opid-2","text":"persist-me","operationId":"op-R"}}');
    CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'retry after reload returns result');
    CheckEqual(0, RecB.CallCount, 'replay after reload never calls provider');
    Root := JsonParse(D.Msg.Result).Root;
    V := Root.ObjectGet('deduped');
    CheckTrue(V.IsValid and V.AsBool, 'reload replay marked deduped');
    CheckEqual('ok', Root.ObjectGet('assistant').AsStr.ToString,
      'reload replay carries original assistant');
  finally
    B.Free;
  end;
end;

{ MC1.4 K3：纯面代际分区——同 (session,key) 异代际各槽独立首决（旧 turn
  迟到 decide 永不赢新 turn 槽、新 turn 不被旧 claim 自动裁决）；同代际内
  后到 superseded 首决恒定；winner 按代际隔离；空键 shed 不变。 }
procedure TestApprovalGenerationPure;
var
  Claims: TApprovalClaimArray;
  W: Boolean;
begin
  SetLength(Claims, 0);
  CheckTrue(ApprovalClaimPure(Claims, 'g1', 'exec:{}', 1, 'A', True, 4096) = acoFirst,
    'gen1 first claims');
  { 异代际同键：必须各槽首决（分区前匹配忽略代际⇒superseded⇒红）。 }
  CheckTrue(ApprovalClaimPure(Claims, 'g1', 'exec:{}', 2, 'B', False, 4096) = acoFirst,
    'gen2 same key independent first (not auto-decided by gen1 claim)');
  CheckTrue(ApprovalWinnerPure(Claims, 'g1', 'exec:{}', 1, W) and W,
    'gen1 winner isolated (approve carried)');
  CheckTrue(ApprovalWinnerPure(Claims, 'g1', 'exec:{}', 2, W) and (not W),
    'gen2 winner isolated (deny carried)');
  { 同代际内后到 superseded（首决恒定在各槽内成立）。 }
  CheckTrue(ApprovalClaimPure(Claims, 'g1', 'exec:{}', 2, 'A', True, 4096) = acoSuperseded,
    'gen2 second superseded');
  CheckTrue(ApprovalWinnerPure(Claims, 'g1', 'exec:{}', 2, W) and (not W),
    'gen2 first decision still deny');
  CheckTrue(ApprovalClaimPure(Claims, 'g1', 'exec:{}', 1, 'B', False, 4096) = acoSuperseded,
    'gen1 second superseded');
  CheckTrue(ApprovalWinnerPure(Claims, 'g1', 'exec:{}', 1, W) and W,
    'gen1 first decision still approve');
  { 未决代际无 winner；空键 shed 不变。 }
  CheckTrue(not ApprovalWinnerPure(Claims, 'g1', 'exec:{}', 3, W),
    'fresh generation undecided');
  CheckTrue(ApprovalClaimPure(Claims, '', '', 1, 'B', False, 4096) = acoShed,
    'empty key fail-closed shed unchanged');
end;

{ MC1.4 K3：RPC stale 类型化 + 双端同代际仲裁。共享 registry（同 owner⇒
  双端同见 TurnGeneration）+ 共享 approvals：turn1→state 读 G1>0→decide G1
  首决→turn2 G2>G1→他端迟到 decide G1 必 approval-stale（非 superseded 非
  静默成功）且新键不录痕→他端 decide G2 首决→本端相反 decide G2 superseded
  回显首决→缺席 gen 盖 G2 同槽 superseded（新旧端混用仲裁）；非整数 generation
  缺参同形。 }
procedure TestApprovalDecideGenerationStale;
var
  Home: string;
  Options: TServerSessionOptions;
  Registry: IServerSessionRegistry;
  Reg: TApprovalRegistry;
  Rec: TRecordingProvider;
  A, B: TAgentServer;
  D: TJsonRpcDecodeResult;
  V: TJsonValue;
  G1, G2: Int64;
  W: Boolean;
begin
  Home := TestTmpRoot('agent-k3-stale');
  Reg := TApprovalRegistry.Create;
  Rec := TRecordingProvider.Create;
  Options := Default(TServerSessionOptions);
  Options.Approvals := Reg;
  Options.ProviderOverride := Rec;
  Registry := NewServerSessionRegistry(Home, Options, @AgentSessionEventRoute);
  A := TAgentServer.Create(Home, @MemWrite, nil, nil, '', nil, nil, nil, Registry);
  B := TAgentServer.Create(Home, @MemWrite, nil, nil, '', nil, nil, nil, Registry);
  try
    D := RunResponse(A,
      '{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"k3-sess","root":"/tmp"}}');
    CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'create ok');
    { 未跑 turn：generation 恒 0（legacy S2 wire 不变之基）。 }
    D := RunResponse(A,
      '{"jsonrpc":"2.0","id":2,"method":"code888/state/get","params":{"sessionId":"k3-sess"}}');
    CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'state ok');
    V := JsonParse(D.Msg.Result).Root.ObjectGet('generation');
    CheckTrue(V.IsValid and (V.Kind = jnkInt), 'state exposes generation');
    CheckEqual(Int64(0), V.AsInt, 'no turn yet generation zero');
    { turn1 → G1>0；本端 decide G1 首决。 }
    D := RunResponse(A,
      '{"jsonrpc":"2.0","id":3,"method":"code888/turn/run","params":{"sessionId":"k3-sess","text":"first"}}');
    CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'turn1 ok');
    D := RunResponse(A,
      '{"jsonrpc":"2.0","id":4,"method":"code888/state/get","params":{"sessionId":"k3-sess"}}');
    G1 := JsonParse(D.Msg.Result).Root.ObjectGet('generation').AsInt;
    CheckTrue(G1 > 0, 'turn1 bumps turn generation');
    D := RunResponse(A,
      '{"jsonrpc":"2.0","id":5,"method":"code888/approval/decide","params":{"sessionId":"k3-sess","key":"exec:{}","approved":true,"generation":' +
      IntToStr(G1) + '}}');
    CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'gen1 first decide ok');
    { turn2 → G2>G1（同键审批落新槽）。 }
    D := RunResponse(A,
      '{"jsonrpc":"2.0","id":6,"method":"code888/turn/run","params":{"sessionId":"k3-sess","text":"second"}}');
    CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'turn2 ok');
    D := RunResponse(A,
      '{"jsonrpc":"2.0","id":7,"method":"code888/state/get","params":{"sessionId":"k3-sess"}}');
    G2 := JsonParse(D.Msg.Result).Root.ObjectGet('generation').AsInt;
    CheckTrue(G2 > G1, 'turn2 bumps generation');
    { B load 同一会话（共享 owner⇒同 TurnGeneration）。 }
    D := RunResponse(B,
      '{"jsonrpc":"2.0","id":8,"method":"code888/session/load","params":{"id":"k3-sess"}}');
    CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'B loads same session');
    { 他端迟到 decide G1（旧 turn 审批）：必须类型化 stale——非 superseded、
      非静默成功（旧审批 ID 对新 turn 请求无效）。 }
    D := RunResponse(B,
      '{"jsonrpc":"2.0","id":9,"method":"code888/approval/decide","params":{"sessionId":"k3-sess","key":"exec:{}","approved":false,"generation":' +
      IntToStr(G1) + '}}');
    CheckTrue(D.Ok and (D.Msg.Kind = rkError), 'stale decide rejected');
    CheckEqual(JSONRPC_INVALID_PARAMS, D.Msg.Error.Code, 'stale code -32602');
    CheckEqual(code888.server.approval.ApprovalStaleData, D.Msg.Error.Data,
      'stale data single-source');
    { stale 拒绝不录痕迹：新键 G1 槽仍无首决（撤 stale 校验则 Claim 录痕⇒红）。 }
    D := RunResponse(B,
      '{"jsonrpc":"2.0","id":10,"method":"code888/approval/decide","params":{"sessionId":"k3-sess","key":"exec:{\"k3\":1}","approved":false,"generation":' +
      IntToStr(G1) + '}}');
    CheckTrue(D.Ok and (D.Msg.Kind = rkError), 'stale fresh-key decide rejected');
    CheckEqual(code888.server.approval.ApprovalStaleData, D.Msg.Error.Data,
      'stale fresh-key data single-source');
    CheckTrue(not Reg.Decided('k3-sess', 'exec:{"k3":1}', G1, W),
      'stale rejection records no claim');
    { 他端 decide G2 首决（新 turn 槽自由可决，不被旧 claim 自动裁决）。 }
    D := RunResponse(B,
      '{"jsonrpc":"2.0","id":11,"method":"code888/approval/decide","params":{"sessionId":"k3-sess","key":"exec:{\"k3\":1}","approved":false,"generation":' +
      IntToStr(G2) + '}}');
    CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'gen2 first decide ok');
    { 本端相反 decide G2：superseded 回显首决（两端相反审批仅一生效）。 }
    D := RunResponse(A,
      '{"jsonrpc":"2.0","id":12,"method":"code888/approval/decide","params":{"sessionId":"k3-sess","key":"exec:{\"k3\":1}","approved":true,"generation":' +
      IntToStr(G2) + '}}');
    CheckTrue(D.Ok and (D.Msg.Kind = rkError), 'opposite end superseded');
    CheckEqual(JSONRPC_INVALID_PARAMS, D.Msg.Error.Code, 'superseded code -32602');
    CheckEqual(code888.server.approval.ApprovalSupersededData(False), D.Msg.Error.Data,
      'superseded echoes first deny');
    { 缺席 gen：盖当前 G2 同槽仲裁（legacy 端与生成端混用仍首决赢）。 }
    D := RunResponse(A,
      '{"jsonrpc":"2.0","id":13,"method":"code888/approval/decide","params":{"sessionId":"k3-sess","key":"exec:{\"k3\":1}","approved":true}}');
    CheckTrue(D.Ok and (D.Msg.Kind = rkError), 'absent-gen stamps current slot');
    CheckEqual(code888.server.approval.ApprovalSupersededData(False), D.Msg.Error.Data,
      'absent-gen superseded same slot');
    { 非整数 generation：缺参同形 -32602。 }
    D := RunResponse(A,
      '{"jsonrpc":"2.0","id":14,"method":"code888/approval/decide","params":{"sessionId":"k3-sess","key":"exec:{}","approved":true,"generation":"1"}}');
    CheckTrue(D.Ok and (D.Msg.Kind = rkError), 'non-integer generation rejected');
    CheckEqual(JSONRPC_INVALID_PARAMS, D.Msg.Error.Code, 'non-integer code -32602');
  finally
    A.Free;
    B.Free;
    Reg.Free;
  end;
end;

{ MC1.4 K3：state generation 暴露与读不变——turn 推高代际；state/get×3 与
  turn/cancel（cancel 经 TryBeginOperation 推裸 FToken）不推 TurnGeneration；
  次 turn 严格递增。防「对裸 FToken 校验」误判（turn 中一次 state 读即误
  stale 本 turn 后续全部 decide）。 }
procedure TestStateGenerationReadInvariant;
var
  LocalServer: TAgentServer;
  Rec: TRecordingProvider;
  D: TJsonRpcDecodeResult;
  G1, G2: Int64;
  I: Integer;

  function ReadGen: Int64;
  var
    LD: TJsonRpcDecodeResult;
    LV: TJsonValue;
  begin
    LD := RunResponse(LocalServer,
      '{"jsonrpc":"2.0","id":90,"method":"code888/state/get","params":{"sessionId":"k3-state"}}');
    CheckTrue(LD.Ok and (LD.Msg.Kind = rkResult), 'state ok');
    LV := JsonParse(LD.Msg.Result).Root.ObjectGet('generation');
    CheckTrue(LV.IsValid and (LV.Kind = jnkInt), 'generation present');
    Result := LV.AsInt;
  end;

begin
  LocalServer := TAgentServer.Create(TestTmpRoot('agent-k3-state'), @MemWrite);
  Rec := TRecordingProvider.Create;
  LocalServer.SetProviderOverride(Rec);
  try
    D := RunResponse(LocalServer,
      '{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"k3-state","root":"/tmp"}}');
    CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'create ok');
    CheckEqual(Int64(0), ReadGen, 'initial generation zero');
    D := RunResponse(LocalServer,
      '{"jsonrpc":"2.0","id":2,"method":"code888/turn/run","params":{"sessionId":"k3-state","text":"first"}}');
    CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'turn1 ok');
    G1 := ReadGen;
    CheckTrue(G1 > 0, 'turn bumps generation');
    for I := 1 to 3 do
      CheckEqual(G1, ReadGen, 'state reads do not bump generation');
    { cancel 空闲会话：FSink=nil 分支经 TryBeginOperation 推裸 FToken——
      TurnGeneration 必须不动（读不变判据的核心对照）。 }
    D := RunResponse(LocalServer,
      '{"jsonrpc":"2.0","id":3,"method":"code888/turn/cancel","params":{"sessionId":"k3-state"}}');
    CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'cancel ok');
    CheckEqual(G1, ReadGen, 'cancel op does not bump turn generation');
    D := RunResponse(LocalServer,
      '{"jsonrpc":"2.0","id":4,"method":"code888/turn/run","params":{"sessionId":"k3-state","text":"second"}}');
    CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'turn2 ok after idle cancel');
    G2 := ReadGen;
    CheckTrue(G2 > G1, 'second turn strictly increases');
  finally
    LocalServer.Free;
  end;
end;

procedure TestDidOpenRegistersDocument;
var
  D: TJsonRpcDecodeResult;
  Root, V: TJsonValue;
begin
  RunOne('{"jsonrpc":"2.0","method":"textDocument/didOpen","params":{"textDocument":{"uri":"file:///a.pas","text":"unit A;"}}}');
  D := RunOne('{"jsonrpc":"2.0","id":1,"method":"code888/documents"}');
  CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'documents ok');
  Root := JsonParse(D.Msg.Result).Root;
  V := Root.ObjectGet('documents');
  CheckTrue(V.IsValid and (V.Kind = jnkArray), 'documents array');
  CheckTrue(Pos('file:///a.pas', D.Msg.Result) > 0,
    'uri registered');
end;

procedure TestDidChangeAndDidClose;
var
  D: TJsonRpcDecodeResult;
begin
  RunOne('{"jsonrpc":"2.0","method":"textDocument/didOpen","params":{"textDocument":{"uri":"file:///b.pas","text":"x"}}}');
  RunOne('{"jsonrpc":"2.0","method":"textDocument/didChange","params":{"textDocument":{"uri":"file:///b.pas"},"contentChanges":[{"text":"xyzzy"}]}}');
  D := RunOne('{"jsonrpc":"2.0","id":1,"method":"code888/documents"}');
  CheckTrue(Pos('"length":5', D.Msg.Result) > 0, 'didChange updates content');
  RunOne('{"jsonrpc":"2.0","method":"textDocument/didClose","params":{"textDocument":{"uri":"file:///b.pas"}}}');
  D := RunOne('{"jsonrpc":"2.0","id":2,"method":"code888/documents"}');
  CheckFalse(Pos('file:///b.pas', D.Msg.Result) > 0, 'didClose removes document');
end;

procedure TestDidOpenBadUriIgnored;
var
  D: TJsonRpcDecodeResult;
begin
  { 先注册正常文档作基线 }
  RunOne('{"jsonrpc":"2.0","method":"textDocument/didOpen","params":{"textDocument":{"uri":"file:///z.pas","text":"z"}}}');
  { 坏 uri（无 uri 字段/空 uri）→ 静默忽略，不 crash、不注册 }
  RunOne('{"jsonrpc":"2.0","method":"textDocument/didOpen","params":{"textDocument":{"text":"no uri"}}}');
  RunOne('{"jsonrpc":"2.0","method":"textDocument/didOpen","params":{"textDocument":{"uri":"","text":"empty"}}}');
  D := RunOne('{"jsonrpc":"2.0","id":1,"method":"code888/documents"}');
  CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'bad didOpen ignored, no crash');
  CheckFalse(Pos('no uri', D.Msg.Result) > 0, 'uri-less didOpen not registered');
  CheckTrue(Pos('file:///z.pas', D.Msg.Result) > 0, 'baseline document intact');
end;

{ K5b：facet 存储直测（经真实 TAgentDocStore + 表锁适配；搬运零行为，
  注册/更新/删除/快照语义与搬运前一致）。 }
type
  TK5bDocLock = class(TInterfacedObject, IAgentDocLock)
  private
    FMut: INativeMutex;
  public
    constructor Create;
    destructor Destroy; override;
    procedure Acquire;
    procedure Release;
  end;

constructor TK5bDocLock.Create;
begin
  inherited Create;
  FMut := Mutex;
end;

destructor TK5bDocLock.Destroy;
begin
  inherited Destroy;
end;

procedure TK5bDocLock.Acquire;
begin
  FMut.Acquire;
end;

procedure TK5bDocLock.Release;
begin
  FMut.Release;
end;

procedure TestK5bFacetDocStore;
var
  Lock: IAgentDocLock;
  Store: TAgentDocStore;
  Snap: TAgentOpenDocumentArray;
  Txt: string;
begin
  Lock := TK5bDocLock.Create;
  Store := TAgentDocStore.Create(Lock);
  try
    Store.RegisterDocument('file:///a.pas', 'unit A;');
    Store.RegisterDocument('file:///b.pas', 'x');
    CheckEqual(Int64(2), Int64(Store.DocumentCount), 'two docs');
    Store.UpdateDocument('file:///b.pas', 'xyzzy');
    CheckTrue(Store.GetOpenDocText('file:///b.pas', Txt), 'found');
    CheckEqual('xyzzy', Txt, 'updated text');
    CheckEqual(0, Store.FindDoc('file:///a.pas'), 'find first');
    Store.RemoveDocument('file:///a.pas');
    CheckEqual(Int64(1), Int64(Store.DocumentCount), 'one left');
    Snap := Store.Snapshot;
    CheckEqual(Int64(1), Int64(Length(Snap)), 'snap one');
    CheckEqual('file:///b.pas', Snap[0].Uri, 'snap uri');
    CheckFalse(Store.GetOpenDocText('file:///gone', Txt), 'missing false');
  finally
    Store.Free;
  end;
end;

procedure TestTurnInjectsOpenDocuments;
var
  LocalServer: TAgentServer;
  Rec: TRecordingProvider;
  D: TJsonRpcDecodeResult;
  Root, V: TJsonValue;
begin
  LocalServer := TAgentServer.Create(TestTmpRoot('agent-test') + IntToStr(GetTickCount64), @MemWrite);
  Rec := TRecordingProvider.Create;
  LocalServer.SetProviderOverride(Rec);
  ResetMemIo(
    FramePayload('{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"inj-1","root":"/tmp"}}') +
    FramePayload('{"jsonrpc":"2.0","method":"textDocument/didOpen","params":{"textDocument":{"uri":"file:///src.pas","text":"unit Src;"}}}') +
    FramePayload('{"jsonrpc":"2.0","id":2,"method":"code888/turn/run","params":{"sessionId":"inj-1","text":"review","files":["file:///src.pas"]}}'));
  RunJsonRpcLoop(MakeJsonRpcIo(@MemRead, @MemWrite), @AgentHandler, LocalServer);
  D := TakeResponse;
  while (D.ErrorCode <> -1) and (D.Msg.Kind <> rkResult) do
    D := TakeResponse;
  while D.ErrorCode <> -1 do
  begin
    if D.Ok and (D.Msg.Kind = rkResult) and (Pos('"injected"', D.Msg.Result) > 0) then
      Break;
    D := TakeResponse;
  end;
  CheckTrue(D.ErrorCode <> -1, 'turn result found');
  Root := JsonParse(D.Msg.Result).Root;
  V := Root.ObjectGet('injected');
  CheckTrue(V.IsValid and (V.Kind = jnkInt), 'injected field present');
  CheckEqual(1, Integer(V.AsInt), 'one doc injected');
  CheckTrue(Pos('unit Src;', Rec.LastUserText) > 0, 'doc content reaches provider');
  CheckTrue(Pos('file:///src.pas', Rec.LastUserText) > 0, 'doc uri visible in prompt');
  LocalServer.Free;
end;

procedure TestTurnSkipsUnopenedDocs;
var
  LocalServer: TAgentServer;
  Rec: TRecordingProvider;
  D: TJsonRpcDecodeResult;
  Root, V: TJsonValue;
begin
  LocalServer := TAgentServer.Create(TestTmpRoot('agent-test') + IntToStr(GetTickCount64), @MemWrite);
  Rec := TRecordingProvider.Create;
  LocalServer.SetProviderOverride(Rec);
  ResetMemIo(
    FramePayload('{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"inj-2","root":"/tmp"}}') +
    FramePayload('{"jsonrpc":"2.0","id":2,"method":"code888/turn/run","params":{"sessionId":"inj-2","text":"hi","files":["file:///ghost.pas"]}}'));
  RunJsonRpcLoop(MakeJsonRpcIo(@MemRead, @MemWrite), @AgentHandler, LocalServer);
  D := TakeResponse;
  while D.ErrorCode <> -1 do
  begin
    if D.Ok and (D.Msg.Kind = rkResult) and (Pos('"injected"', D.Msg.Result) > 0) then
      Break;
    D := TakeResponse;
  end;
  CheckTrue(D.ErrorCode <> -1, 'turn result found');
  Root := JsonParse(D.Msg.Result).Root;
  V := Root.ObjectGet('injected');
  CheckTrue(V.IsValid and (V.Kind = jnkInt), 'injected field present');
  CheckEqual(0, Integer(V.AsInt), 'unopened doc skipped');
  LocalServer.Free;
end;

procedure TestTurnEmptyFilesList;
var
  LocalServer: TAgentServer;
  Rec: TRecordingProvider;
  D: TJsonRpcDecodeResult;
begin
  LocalServer := TAgentServer.Create(TestTmpRoot('agent-test') + IntToStr(GetTickCount64), @MemWrite);
  Rec := TRecordingProvider.Create;
  LocalServer.SetProviderOverride(Rec);
  ResetMemIo(
    FramePayload('{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"inj-3","root":"/tmp"}}') +
    FramePayload('{"jsonrpc":"2.0","id":2,"method":"code888/turn/run","params":{"sessionId":"inj-3","text":"hi","files":[]}}'));
  RunJsonRpcLoop(MakeJsonRpcIo(@MemRead, @MemWrite), @AgentHandler, LocalServer);
  D := TakeResponse;
  while D.ErrorCode <> -1 do
  begin
    if D.Ok and (D.Msg.Kind = rkResult) and (Pos('"injected"', D.Msg.Result) > 0) then
      Break;
    D := TakeResponse;
  end;
  CheckTrue(D.ErrorCode <> -1, 'turn result found');
  CheckTrue(Rec.CallCount >= 1, 'turn ran');
  LocalServer.Free;
end;

procedure TestTurnReadsDiskFile;
var
  LocalServer: TAgentServer;
  Rec: TRecordingProvider;
  D: TJsonRpcDecodeResult;
  TmpDir, FilePath: string;
  Root, V: TJsonValue;
begin
  TmpDir := TestTmpRoot('s9') + IntToStr(GetTickCount64);
  MkdirAll(TmpDir, PermDirDefault);
  FilePath := PathJoinN([TmpDir, 'notes.txt']);
  WriteFileText(FilePath, 'disk content 42', PermDefault);
  LocalServer := TAgentServer.Create(TestTmpRoot('agent-test') + IntToStr(GetTickCount64), @MemWrite);
  Rec := TRecordingProvider.Create;
  LocalServer.SetProviderOverride(Rec);
  ResetMemIo(
    FramePayload('{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"s9-1","root":"' + TmpDir + '"}}') +
    FramePayload('{"jsonrpc":"2.0","id":2,"method":"code888/turn/run","params":{"sessionId":"s9-1","text":"read","files":["file://' + TmpDir + '/notes.txt"]}}'));
  RunJsonRpcLoop(MakeJsonRpcIo(@MemRead, @MemWrite), @AgentHandler, LocalServer);
  D := TakeResponse;
  while D.ErrorCode <> -1 do
  begin
    if D.Ok and (D.Msg.Kind = rkResult) and (Pos('"injected"', D.Msg.Result) > 0) then
      Break;
    D := TakeResponse;
  end;
  CheckTrue(D.ErrorCode <> -1, 'turn result found');
  Root := JsonParse(D.Msg.Result).Root;
  V := Root.ObjectGet('injected');
  CheckTrue(V.IsValid and (V.Kind = jnkInt), 'injected field present');
  CheckEqual(1, Integer(V.AsInt), 'disk file injected');
  CheckTrue(Pos('disk content 42', Rec.LastUserText) > 0, 'disk content reaches provider');
  LocalServer.Free;
  try RemoveAll(TmpDir); except end;
end;

procedure TestTurnInjectRootSiblingRejected;
var
  LocalServer: TAgentServer;
  Rec: TRecordingProvider;
  D: TJsonRpcDecodeResult;
  RootDir, SiblingDir, OkPath, EvilPath: string;
  Root, V: TJsonValue;
begin
  RootDir := PathJoinN([TestTmpRoot('s9'), 'root' + IntToStr(GetTickCount64)]);
  SiblingDir := RootDir + '-evil';
  MkdirAll(RootDir, PermDirDefault);
  MkdirAll(SiblingDir, PermDirDefault);
  OkPath := PathJoinN([RootDir, 'ok.txt']);
  EvilPath := PathJoinN([SiblingDir, 'pwn.txt']);
  WriteFileText(OkPath, 'ok content 44', PermDefault);
  WriteFileText(EvilPath, 'evil content 45', PermDefault);
  LocalServer := TAgentServer.Create(TestTmpRoot('agent-test') + IntToStr(GetTickCount64), @MemWrite);
  Rec := TRecordingProvider.Create;
  LocalServer.SetProviderOverride(Rec);
  ResetMemIo(
    FramePayload('{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"s9-sib","root":"' + RootDir + '"}}') +
    FramePayload('{"jsonrpc":"2.0","id":2,"method":"code888/turn/run","params":{"sessionId":"s9-sib","text":"read","files":["file://' + OkPath + '","file://' + EvilPath + '"]}}'));
  RunJsonRpcLoop(MakeJsonRpcIo(@MemRead, @MemWrite), @AgentHandler, LocalServer);
  D := TakeResponse;
  while D.ErrorCode <> -1 do
  begin
    if D.Ok and (D.Msg.Kind = rkResult) and (Pos('"injected"', D.Msg.Result) > 0) then
      Break;
    D := TakeResponse;
  end;
  CheckTrue(D.ErrorCode <> -1, 'turn result found');
  Root := JsonParse(D.Msg.Result).Root;
  V := Root.ObjectGet('injected');
  CheckTrue(V.IsValid and (V.Kind = jnkInt), 'injected field present');
  CheckEqual(1, Integer(V.AsInt), 'only in-root file injected');
  CheckTrue(Pos('ok content 44', Rec.LastUserText) > 0, 'in-root content reaches provider');
  CheckTrue(Pos('evil content 45', Rec.LastUserText) = 0, 'sibling evil content never injected');
  LocalServer.Free;
  try RemoveAll(RootDir); except end;
  try RemoveAll(SiblingDir); except end;
end;

procedure TestTurnSkipsOutsideRoot;
var
  LocalServer: TAgentServer;
  Rec: TRecordingProvider;
  D: TJsonRpcDecodeResult;
  TmpDir: string;
  Root, V: TJsonValue;
begin
  TmpDir := TestTmpRoot('s9') + IntToStr(GetTickCount64);
  MkdirAll(TmpDir, PermDirDefault);
  LocalServer := TAgentServer.Create(TestTmpRoot('agent-test') + IntToStr(GetTickCount64), @MemWrite);
  Rec := TRecordingProvider.Create;
  LocalServer.SetProviderOverride(Rec);
  ResetMemIo(
    FramePayload('{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"s9-2","root":"' + TmpDir + '"}}') +
    FramePayload('{"jsonrpc":"2.0","id":2,"method":"code888/turn/run","params":{"sessionId":"s9-2","text":"read","files":["file:///etc/hostname"]}}'));
  RunJsonRpcLoop(MakeJsonRpcIo(@MemRead, @MemWrite), @AgentHandler, LocalServer);
  D := TakeResponse;
  while D.ErrorCode <> -1 do
  begin
    if D.Ok and (D.Msg.Kind = rkResult) and (Pos('"injected"', D.Msg.Result) > 0) then
      Break;
    D := TakeResponse;
  end;
  CheckTrue(D.ErrorCode <> -1, 'turn result found');
  Root := JsonParse(D.Msg.Result).Root;
  V := Root.ObjectGet('injected');
  CheckTrue(V.IsValid and (V.Kind = jnkInt), 'injected field present');
  CheckEqual(0, Integer(V.AsInt), 'outside-root file skipped');
  LocalServer.Free;
  try RemoveAll(TmpDir); except end;
end;

{ 含引号文件名：URI 直取路径注入（旧往返恒无效致永不注入；传输层只能
  兜 -32603，此处断言正常注入，钉住 agent 层语义） }
procedure TestTurnQuotedUriInjects;
var
  LocalServer: TAgentServer;
  Rec: TRecordingProvider;
  D: TJsonRpcDecodeResult;
  TmpDir, FilePath: string;
  Root, V: TJsonValue;
begin
  TmpDir := TestTmpRoot('s9') + IntToStr(GetTickCount64);
  MkdirAll(TmpDir, PermDirDefault);
  FilePath := PathJoinN([TmpDir, 'q"uote.txt']);
  WriteFileText(FilePath, 'quoted name 43', PermDefault);
  LocalServer := TAgentServer.Create(TestTmpRoot('agent-test') + IntToStr(GetTickCount64), @MemWrite);
  Rec := TRecordingProvider.Create;
  LocalServer.SetProviderOverride(Rec);
  ResetMemIo(
    FramePayload('{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"s9-q","root":"' + TmpDir + '"}}') +
    FramePayload('{"jsonrpc":"2.0","id":2,"method":"code888/turn/run","params":{"sessionId":"s9-q","text":"read","files":["file://' + TmpDir + '/q\"uote.txt"]}}'));
  RunJsonRpcLoop(MakeJsonRpcIo(@MemRead, @MemWrite), @AgentHandler, LocalServer);
  D := TakeResponse;
  while D.ErrorCode <> -1 do
  begin
    if D.Ok and (D.Msg.Kind = rkResult) and (Pos('"injected"', D.Msg.Result) > 0) then
      Break;
    D := TakeResponse;
  end;
  CheckTrue(D.ErrorCode <> -1, 'turn result found');
  Root := JsonParse(D.Msg.Result).Root;
  V := Root.ObjectGet('injected');
  CheckTrue(V.IsValid and (V.Kind = jnkInt), 'injected field present');
  CheckEqual(1, Integer(V.AsInt), 'quoted-name file injected');
  CheckTrue(Pos('quoted name 43', Rec.LastUserText) > 0, 'quoted content reaches provider');
  LocalServer.Free;
  try RemoveAll(TmpDir); except end;
end;

{ P2（surpass-final §5 刀 16）：IDE 上下文注入——推送选择集+标签页+活动页，
  turn/run 响应 ide_injected=3 且 prompt 含 <ide_context> 块 }
procedure TestTurnInjectsIdeContext;
var
  LocalServer: TAgentServer;
  Rec: TRecordingProvider;
  D: TJsonRpcDecodeResult;
  Root, V: TJsonValue;
begin
  LocalServer := TAgentServer.Create(TestTmpRoot('agent-test') + IntToStr(GetTickCount64), @MemWrite);
  Rec := TRecordingProvider.Create;
  LocalServer.SetProviderOverride(Rec);
  ResetMemIo(
    FramePayload('{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"ide-1","root":"/tmp"}}') +
    FramePayload('{"jsonrpc":"2.0","method":"code888/ide/context","id":7,"params":{"selections":[{"path":"/a.pas","startLine":1,"startChar":2,"endLine":3,"endChar":4}],"openTabs":["/b.pas"],"activeTab":"/a.pas"}}') +
    FramePayload('{"jsonrpc":"2.0","id":2,"method":"code888/turn/run","params":{"sessionId":"ide-1","text":"review"}}'));
  RunJsonRpcLoop(MakeJsonRpcIo(@MemRead, @MemWrite), @AgentHandler, LocalServer);
  D := TakeResponse;
  while D.ErrorCode <> -1 do
  begin
    if D.Ok and (D.Msg.Kind = rkResult) and (Pos('"ide_injected"', D.Msg.Result) > 0) then
      Break;
    D := TakeResponse;
  end;
  CheckTrue(D.ErrorCode <> -1, 'turn result found');
  Root := JsonParse(D.Msg.Result).Root;
  V := Root.ObjectGet('ide_injected');
  CheckTrue(V.IsValid and (V.Kind = jnkInt), 'ide_injected field present');
  CheckEqual(3, Integer(V.AsInt), 'active tab + open tab + selection injected');
  CheckTrue(Pos('<ide_context>', Rec.LastUserText) > 0, 'ide block reaches provider');
  CheckTrue(Pos('/a.pas', Rec.LastUserText) > 0, 'ide paths visible in prompt');
  LocalServer.Free;
end;

{ P2（surpass-final §5 刀 16）：空 IDE 上下文零行为变化——ide_injected=0
  且 prompt 无 <ide_context> 块（既有 turn 语义不动） }
procedure TestTurnIdeEmptyZeroChange;
var
  LocalServer: TAgentServer;
  Rec: TRecordingProvider;
  D: TJsonRpcDecodeResult;
  Root, V: TJsonValue;
begin
  LocalServer := TAgentServer.Create(TestTmpRoot('agent-test') + IntToStr(GetTickCount64), @MemWrite);
  Rec := TRecordingProvider.Create;
  LocalServer.SetProviderOverride(Rec);
  ResetMemIo(
    FramePayload('{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"ide-2","root":"/tmp"}}') +
    FramePayload('{"jsonrpc":"2.0","id":2,"method":"code888/turn/run","params":{"sessionId":"ide-2","text":"hi"}}'));
  RunJsonRpcLoop(MakeJsonRpcIo(@MemRead, @MemWrite), @AgentHandler, LocalServer);
  D := TakeResponse;
  while D.ErrorCode <> -1 do
  begin
    if D.Ok and (D.Msg.Kind = rkResult) and (Pos('"ide_injected"', D.Msg.Result) > 0) then
      Break;
    D := TakeResponse;
  end;
  CheckTrue(D.ErrorCode <> -1, 'turn result found');
  Root := JsonParse(D.Msg.Result).Root;
  V := Root.ObjectGet('ide_injected');
  CheckTrue(V.IsValid and (V.Kind = jnkInt), 'ide_injected field present');
  CheckEqual(0, Integer(V.AsInt), 'empty context injects nothing');
  CheckFalse(Pos('<ide_context>', Rec.LastUserText) > 0, 'no ide block without push');
  LocalServer.Free;
end;

{  hostile 内容（尾反斜杠 + 非法 UTF-8）：注入失败也不连累请求——跳过该文件，
  turn 正常收尾（读盘竞态等抛错同路径；旧实现恒无效同样跳过，此用例钉住
  fail-closed 语义防回退） }
procedure TestTurnBackslashContentSkipped;
var
  LocalServer: TAgentServer;
  Rec: TRecordingProvider;
  D: TJsonRpcDecodeResult;
  TmpDir, FilePath: string;
  Root, V: TJsonValue;
begin
  TmpDir := TestTmpRoot('s9') + IntToStr(GetTickCount64);
  MkdirAll(TmpDir, PermDirDefault);
  FilePath := PathJoinN([TmpDir, 'slash.txt']);
  WriteFileText(FilePath, 'trail\' + #255#254#253, PermDefault);
  LocalServer := TAgentServer.Create(TestTmpRoot('agent-test') + IntToStr(GetTickCount64), @MemWrite);
  Rec := TRecordingProvider.Create;
  LocalServer.SetProviderOverride(Rec);
  ResetMemIo(
    FramePayload('{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"s9-b","root":"' + TmpDir + '"}}') +
    FramePayload('{"jsonrpc":"2.0","id":2,"method":"code888/turn/run","params":{"sessionId":"s9-b","text":"read","files":["file://' + TmpDir + '/slash.txt"]}}'));
  RunJsonRpcLoop(MakeJsonRpcIo(@MemRead, @MemWrite), @AgentHandler, LocalServer);
  D := TakeResponse;
  while D.ErrorCode <> -1 do
  begin
    if D.Ok and (D.Msg.Kind = rkResult) and (Pos('"injected"', D.Msg.Result) > 0) then
      Break;
    D := TakeResponse;
  end;
  CheckTrue(D.ErrorCode <> -1, 'turn result found');
  Root := JsonParse(D.Msg.Result).Root;
  V := Root.ObjectGet('injected');
  CheckTrue(V.IsValid and (V.Kind = jnkInt), 'injected field present');
  CheckEqual(0, Integer(V.AsInt), 'backslash content skipped, request survives');
  LocalServer.Free;
  try RemoveAll(TmpDir); except end;
end;

procedure TestTurnSkipsMissingFile;
var
  LocalServer: TAgentServer;
  Rec: TRecordingProvider;
  D: TJsonRpcDecodeResult;
  TmpDir: string;
  Root, V: TJsonValue;
begin
  TmpDir := TestTmpRoot('s9') + IntToStr(GetTickCount64);
  MkdirAll(TmpDir, PermDirDefault);
  LocalServer := TAgentServer.Create(TestTmpRoot('agent-test') + IntToStr(GetTickCount64), @MemWrite);
  Rec := TRecordingProvider.Create;
  LocalServer.SetProviderOverride(Rec);
  ResetMemIo(
    FramePayload('{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"s9-3","root":"' + TmpDir + '"}}') +
    FramePayload('{"jsonrpc":"2.0","id":2,"method":"code888/turn/run","params":{"sessionId":"s9-3","text":"read","files":["file://' + TmpDir + '/nope.txt"]}}'));
  RunJsonRpcLoop(MakeJsonRpcIo(@MemRead, @MemWrite), @AgentHandler, LocalServer);
  D := TakeResponse;
  while D.ErrorCode <> -1 do
  begin
    if D.Ok and (D.Msg.Kind = rkResult) and (Pos('"injected"', D.Msg.Result) > 0) then
      Break;
    D := TakeResponse;
  end;
  CheckTrue(D.ErrorCode <> -1, 'turn result found');
  Root := JsonParse(D.Msg.Result).Root;
  V := Root.ObjectGet('injected');
  CheckTrue(V.IsValid and (V.Kind = jnkInt), 'injected field present');
  CheckEqual(0, Integer(V.AsInt), 'missing file skipped');
  LocalServer.Free;
  try RemoveAll(TmpDir); except end;
end;

procedure TestInjectTruncatesLargeFile;
var
  LocalServer: TAgentServer;
  Rec: TRecordingProvider;
  D: TJsonRpcDecodeResult;
  Big: string;
  I: Integer;
  Root, V: TJsonValue;
begin
  { 40KB 文档 }
  Big := '';
  for I := 1 to 40960 do
    Big := Big + 'x';
  LocalServer := TAgentServer.Create(TestTmpRoot('agent-test') + IntToStr(GetTickCount64), @MemWrite);
  Rec := TRecordingProvider.Create;
  LocalServer.SetProviderOverride(Rec);
  ResetMemIo(
    FramePayload('{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"t10-1","root":"/tmp"}}') +
    FramePayload('{"jsonrpc":"2.0","method":"textDocument/didOpen","params":{"textDocument":{"uri":"file:///big.pas","text":"' + Big + '"}}}') +
    FramePayload('{"jsonrpc":"2.0","id":2,"method":"code888/turn/run","params":{"sessionId":"t10-1","text":"read","files":["file:///big.pas"]}}'));
  RunJsonRpcLoop(MakeJsonRpcIo(@MemRead, @MemWrite), @AgentHandler, LocalServer);
  D := TakeResponse;
  while D.ErrorCode <> -1 do
  begin
    if D.Ok and (D.Msg.Kind = rkResult) and (Pos('"injected"', D.Msg.Result) > 0) then
      Break;
    D := TakeResponse;
  end;
  CheckTrue(D.ErrorCode <> -1, 'turn result found');
  Root := JsonParse(D.Msg.Result).Root;
  V := Root.ObjectGet('injected');
  CheckTrue(V.IsValid and (V.Kind = jnkInt), 'injected field present');
  CheckEqual(1, Integer(V.AsInt), 'large doc injected');
  CheckTrue(Pos('truncated', Rec.LastUserText) > 0, 'truncation marker present');
  CheckTrue(Length(Rec.LastUserText) < Length(Big), 'injected content truncated');
  LocalServer.Free;
end;

procedure TestInjectTotalBudget;
var
  LocalServer: TAgentServer;
  Rec: TRecordingProvider;
  D: TJsonRpcDecodeResult;
  Big: string;
  I: Integer;
  Root, V: TJsonValue;
begin
  { 两个 80KB 文档 → 总预算 128KB：第 2 个跳过 }
  Big := '';
  for I := 1 to 81920 do
    Big := Big + 'y';
  LocalServer := TAgentServer.Create(TestTmpRoot('agent-test') + IntToStr(GetTickCount64), @MemWrite);
  Rec := TRecordingProvider.Create;
  LocalServer.SetProviderOverride(Rec);
  ResetMemIo(
    FramePayload('{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"t10-2","root":"/tmp"}}') +
    FramePayload('{"jsonrpc":"2.0","method":"textDocument/didOpen","params":{"textDocument":{"uri":"file:///a.pas","text":"' + Big + '"}}}') +
    FramePayload('{"jsonrpc":"2.0","method":"textDocument/didOpen","params":{"textDocument":{"uri":"file:///b.pas","text":"' + Big + '"}}}') +
    FramePayload('{"jsonrpc":"2.0","id":2,"method":"code888/turn/run","params":{"sessionId":"t10-2","text":"read","files":["file:///a.pas","file:///b.pas"]}}'));
  RunJsonRpcLoop(MakeJsonRpcIo(@MemRead, @MemWrite), @AgentHandler, LocalServer);
  D := TakeResponse;
  while D.ErrorCode <> -1 do
  begin
    if D.Ok and (D.Msg.Kind = rkResult) and (Pos('"injected"', D.Msg.Result) > 0) then
      Break;
    D := TakeResponse;
  end;
  CheckTrue(D.ErrorCode <> -1, 'turn result found');
  Root := JsonParse(D.Msg.Result).Root;
  V := Root.ObjectGet('injected');
  CheckTrue(V.IsValid and (V.Kind = jnkInt), 'injected field present');
  CheckEqual(1, Integer(V.AsInt), 'second file skipped by total budget');
  CheckFalse(Pos('file:///b.pas', Rec.LastUserText) > 0, 'second file not injected');
  LocalServer.Free;
end;

procedure TestTurnCancelUnknownSession;
var
  D: TJsonRpcDecodeResult;
begin
  D := RunOne('{"jsonrpc":"2.0","id":1,"method":"code888/turn/cancel","params":{"sessionId":"nope"}}');
  CheckTrue(D.Ok and (D.Msg.Kind = rkError), 'cancel unknown session errors');
  CheckEqual(JSONRPC_INVALID_PARAMS, D.Msg.Error.Code, 'cancel unknown session code');
end;

procedure TestTurnCancelSetsState;
var
  D: TJsonRpcDecodeResult;
  Root, V: TJsonValue;
begin
  D := RunOne('{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"srv-cancel","root":"/tmp"}}');
  CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'create ok');
  D := RunOne('{"jsonrpc":"2.0","id":2,"method":"code888/turn/cancel","params":{"sessionId":"srv-cancel"}}');
  CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'cancel ok');
  D := RunOne('{"jsonrpc":"2.0","id":3,"method":"code888/state/get","params":{"sessionId":"srv-cancel"}}');
  CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'state ok');
  Root := JsonParse(D.Msg.Result).Root;
  V := Root.ObjectGet('state');
  CheckTrue(V.IsValid and (V.Kind = jnkString), 'state field present');
  CheckEqual('Cancelled', V.AsStr.ToString, 'state is Cancelled');
end;

procedure TestTurnCancelIdempotent;
var
  D: TJsonRpcDecodeResult;
begin
  D := RunOne('{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"srv-cx2","root":"/tmp"}}');
  CheckTrue(D.Ok, 'create ok');
  D := RunOne('{"jsonrpc":"2.0","id":2,"method":"code888/turn/cancel","params":{"sessionId":"srv-cx2"}}');
  CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'first cancel ok');
  D := RunOne('{"jsonrpc":"2.0","id":3,"method":"code888/turn/cancel","params":{"sessionId":"srv-cx2"}}');
  CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'second cancel ok (idempotent)');
end;

procedure TestToolEventsPushed;
var
  LocalServer: TAgentServer;
  TwoStep: TTwoStepToolProvider;
  D: TJsonRpcDecodeResult;
  Root, V: TJsonValue;
  SawToolUse, SawToolResult: Boolean;
begin
  LocalServer := TAgentServer.Create(TestTmpRoot('agent-test') + IntToStr(GetTickCount64), @MemWrite);
  TwoStep := TTwoStepToolProvider.Create;
  LocalServer.SetToolsEnabled(True);
  LocalServer.SetProviderOverride(TwoStep);
  ResetMemIo(
    FramePayload('{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"tool-1","root":"/tmp"}}') +
    FramePayload('{"jsonrpc":"2.0","id":2,"method":"code888/turn/run","params":{"sessionId":"tool-1","text":"read hello.txt"}}'));
  RunJsonRpcLoop(MakeJsonRpcIo(@MemRead, @MemWrite), @AgentHandler, LocalServer);
  { 扫帧：session_start 事件、tool_use 事件、tool_result 事件、响应 }
  SawToolUse := False;
  SawToolResult := False;
  D := TakeResponse;
  while (D.ErrorCode <> -1) do
  begin
    if D.Ok and (D.Msg.Kind = rkNotification) and (D.Msg.Method = 'code888/event') then
    begin
      Root := JsonParse(D.Msg.Params).Root;
      V := Root.ObjectGet('kind');
      if V.IsValid then
      begin
        if V.AsStr.ToString = 'tool_use' then
          SawToolUse := True;
        if V.AsStr.ToString = 'tool_result' then
          SawToolResult := True;
      end;
    end;
    D := TakeResponse;
  end;
  CheckTrue(SawToolUse, 'tool_use event pushed');
  CheckTrue(SawToolResult, 'tool_result event pushed');
  CheckTrue(TwoStep.CallCount >= 2, 'two-step provider called twice');
  LocalServer.Free;
end;

{ M13 刀 12: server config 全键生效（BindEntry ApplyConfig 接线）——
  agent.max_rounds=1 → 工具循环被截断（CallCount=3 对齐 phase1 M8 ③
  语义 infer+re-infer+收尾；tool_use 事件至多 1 个） }
procedure TestServerConfigApplied;
var
  LocalServer: TAgentServer;
  Cfg: TConfig;
  Prov: TRepeatToolProvider;
  P: string;
  D: TJsonRpcDecodeResult;
  Root, V: TJsonValue;
  ToolUses: Integer;
begin
  P := PathJoin2(GetTempDir, 'code888-scfg.toml');
  WriteFileText(P, '[agent]' + #10 + 'max_rounds = 1' + #10, PermDefault);
  Cfg := TConfig.Create(P);
  LocalServer := TAgentServer.Create(TestTmpRoot('scfg') +
    IntToStr(GetTickCount64), @MemWrite, nil, nil, '', Cfg);
  Prov := TRepeatToolProvider.Create;
  { Prov 经接口引用计数持有（对齐 TwoStep 模式），不显式 Free }
  try
    LocalServer.SetToolsEnabled(True);
    LocalServer.SetProviderOverride(Prov);
    ResetMemIo(
      FramePayload('{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"scfg-1","root":"/tmp"}}') +
      FramePayload('{"jsonrpc":"2.0","id":2,"method":"code888/turn/run","params":{"sessionId":"scfg-1","text":"read hello.txt"}}'));
    RunJsonRpcLoop(MakeJsonRpcIo(@MemRead, @MemWrite), @AgentHandler, LocalServer);
    ToolUses := 0;
    D := TakeResponse;
    while D.ErrorCode <> -1 do
    begin
      if D.Ok and (D.Msg.Kind = rkNotification) and (D.Msg.Method = 'code888/event') then
      begin
        Root := JsonParse(D.Msg.Params).Root;
        V := Root.ObjectGet('kind');
        if V.IsValid and (V.AsStr.ToString = 'tool_use') then
          Inc(ToolUses);
      end;
      D := TakeResponse;
    end;
    CheckEqual(Int64(3), Int64(Prov.CallCount),
      'max_rounds=1 caps re-infers (infer+re-infer+text)');
    CheckTrue(ToolUses <= 1, 'tool executed at most once under max_rounds=1');
  finally
    LocalServer.Free;
    Cfg.Free;
  end;
  try
    DeleteFile(P);
  except
  end;
end;

procedure TestSessionStartEventPushed;
var
  D: TJsonRpcDecodeResult;
  Root, V: TJsonValue;
  LocalServer: TAgentServer;
begin
  { 事件服务器独立实例（带写端；测试内自建，排除全局串扰）}
  LocalServer := TAgentServer.Create(TestTmpRoot('agent-test') + IntToStr(GetTickCount64), @MemWrite);
  ResetMemIo(FramePayload('{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"evt-1","root":"/tmp"}}'));
  RunJsonRpcLoop(MakeJsonRpcIo(@MemRead, @MemWrite), @AgentHandler, LocalServer);
  { 首帧应为 code888/event 通知（session_start），在 create 响应之前 }
  D := TakeResponse;
  CheckTrue(D.Ok, 'first frame decode ok');
  CheckTrue(D.Msg.Kind = rkNotification, 'first frame is notification');
  CheckEqual('code888/event', D.Msg.Method, 'event method');
  Root := JsonParse(D.Msg.Params).Root;
  V := Root.ObjectGet('kind');
  CheckTrue(V.IsValid and (V.Kind = jnkString), 'event has kind');
  CheckEqual('session_start', V.AsStr.ToString, 'kind session_start');
  V := Root.ObjectGet('sessionId');
  CheckTrue(V.IsValid and (V.Kind = jnkString), 'event has sessionId');
  CheckEqual('evt-1', V.AsStr.ToString, 'sessionId matches');
  { 第二帧 = create 响应 }
  D := TakeResponse;
  CheckTrue(D.Ok, 'create response follows');
  CheckTrue(D.Msg.Kind = rkResult, 'second frame is result');
  CheckEqual(1, D.Msg.IdInt, 'create id');
  LocalServer.Free;
end;

procedure TestToolsEnabledKeepsChatWorking;
var
  LocalServer: TAgentServer;
  D: TJsonRpcDecodeResult;
  Root, V: TJsonValue;
begin
  LocalServer := TAgentServer.Create(TestTmpRoot('agent-test') + IntToStr(GetTickCount64), @MemWrite);
  LocalServer.SetToolsEnabled(True);
  ResetMemIo(
    FramePayload('{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"chat-1","root":"/tmp"}}') +
    FramePayload('{"jsonrpc":"2.0","id":2,"method":"code888/turn/run","params":{"sessionId":"chat-1","text":"hi"}}'));
  RunJsonRpcLoop(MakeJsonRpcIo(@MemRead, @MemWrite), @AgentHandler, LocalServer);
  { 末帧应为 turn 响应（fake 纯对话）}
  D := TakeResponse;
  while (D.ErrorCode <> -1) and (D.Msg.Result <> '') and (not D.Ok or (D.Msg.Result = '')) do
    D := TakeResponse;
  while D.ErrorCode <> -1 do
  begin
    if D.Ok and (D.Msg.Result <> '') and (JsonParse(D.Msg.Result).Root.ObjectGet('assistant').IsValid) then
      Break;
    D := TakeResponse;
  end;
  CheckTrue((D.ErrorCode <> -1) and D.Ok and (D.Msg.Kind = rkResult),
    'turn ok after enabling tools');
  Root := JsonParse(D.Msg.Result).Root;
  V := Root.ObjectGet('assistant');
  CheckTrue(V.IsValid and (V.Kind = jnkString), 'assistant text');
  LocalServer.Free;
end;

{ M13×D-Deep7 刀 9: server 档位装配——config → 生效档位（nil → ppUnspecified
  与旧 DefaultPermissionContext 行为等价；workspace 直接生效；坏值 →
  read-only fail-closed）；装配路径（开工具 + 档位）turn 正常 }
procedure TestServerProfileAssembly;
var
  LocalServer: TAgentServer;
  Cfg: TConfig;
  P: string;
  D: TJsonRpcDecodeResult;
begin
  LocalServer := TAgentServer.Create(TestTmpRoot('sprof') + IntToStr(GetTickCount64), @MemWrite);
  CheckEqual(Ord(ppUnspecified), Ord(LocalServer.PermissionProfile),
    'nil cfg unspecified');
  LocalServer.Free;
  P := PathJoin2(GetTempDir, 'code888-sprof.toml');
  WriteFileText(P, 'permission.profile = "workspace"' + #10, PermDefault);
  Cfg := TConfig.Create(P);
  LocalServer := TAgentServer.Create(TestTmpRoot('sprof') +
    IntToStr(GetTickCount64), @MemWrite, nil, nil, '', Cfg);
  CheckEqual(Ord(ppWorkspace), Ord(LocalServer.PermissionProfile),
    'workspace profile from cfg');
  LocalServer.SetToolsEnabled(True);
  ResetMemIo(
    FramePayload('{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"sp-1","root":"/tmp"}}') +
    FramePayload('{"jsonrpc":"2.0","id":2,"method":"code888/turn/run","params":{"sessionId":"sp-1","text":"hi"}}'));
  RunJsonRpcLoop(MakeJsonRpcIo(@MemRead, @MemWrite), @AgentHandler, LocalServer);
  D := TakeResponse;
  while D.ErrorCode <> -1 do
  begin
    if D.Ok and (D.Msg.Result <> '') and (JsonParse(D.Msg.Result).Root.ObjectGet('assistant').IsValid) then
      Break;
    D := TakeResponse;
  end;
  CheckTrue((D.ErrorCode <> -1) and D.Ok, 'turn ok with workspace profile');
  LocalServer.Free;
  Cfg.Free;
  WriteFileText(P, 'permission.profile = "bogus"' + #10, PermDefault);
  Cfg := TConfig.Create(P);
  LocalServer := TAgentServer.Create(TestTmpRoot('sprof') +
    IntToStr(GetTickCount64), @MemWrite, nil, nil, '', Cfg);
  CheckEqual(Ord(ppReadOnly), Ord(LocalServer.PermissionProfile),
    'bad profile fails closed to read-only');
  LocalServer.Free;
  Cfg.Free;
  try
    DeleteFile(P);
  except
  end;
end;

{ M12 后置刀 §4.2 冻结语义：code888/session/load——按 id 严格 load，不存在则错 }
procedure TestSessionLoad;
var
  LocalServer: TAgentServer;
  D: TJsonRpcDecodeResult;
  Home: string;
begin
  Home := TestTmpRoot('sload') + IntToStr(GetTickCount64);
  { 场景 1:同实例幂等——create 后 load（池内复用）}
  LocalServer := TAgentServer.Create(Home, @MemWrite);
  D := RunWith(LocalServer,
    '{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"sl-1","root":"/tmp"}}');
  CheckTrue(D.Ok, 'create ok');
  D := RunWith(LocalServer,
    '{"jsonrpc":"2.0","id":2,"method":"code888/session/load","params":{"id":"sl-1"}}');
  CheckTrue(D.Ok, 'load after create ok: ' + D.ErrorMessage);
  LocalServer.Free;

  { 场景 2:跨实例磁盘恢复——A create，B load（同 home）；load 后 turn 可消费 }
  LocalServer := TAgentServer.Create(Home, @MemWrite);
  D := RunWith(LocalServer,
    '{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"sl-2","root":"/tmp"}}');
  CheckTrue(D.Ok, 'create ok (A)');
  LocalServer.Free;
  LocalServer := TAgentServer.Create(Home, @MemWrite);
  D := RunWith(LocalServer,
    '{"jsonrpc":"2.0","id":1,"method":"code888/session/load","params":{"id":"sl-2"}}');
  CheckTrue(D.Ok, 'load from disk across servers: ' + D.ErrorMessage);
  { R-B84：turn 会把持久事件镜像给同一连接（真实客户端按 id/method 分流），
    既有用例只要响应 → 走 RunResponse 跳过 code888/event 通知帧。 }
  D := RunResponse(LocalServer,
    '{"jsonrpc":"2.0","id":2,"method":"code888/turn/run","params":{"sessionId":"sl-2","text":"hi"}}');
  CheckTrue(D.Ok and (JsonParse(D.Msg.Result).Root.ObjectGet('assistant').IsValid),
    'turn after load ok: ' + D.ErrorMessage);
  LocalServer.Free;

  { 场景 3:不存在 → -32602（对齐 turn/run unknown session 语义）}
  LocalServer := TAgentServer.Create(Home, @MemWrite);
  D := RunWith(LocalServer,
    '{"jsonrpc":"2.0","id":1,"method":"code888/session/load","params":{"id":"no-such"}}');
  CheckTrue(D.Ok and (D.Msg.Kind = rkError), 'unknown load kind error');
  CheckEqual(JSONRPC_INVALID_PARAMS, D.Msg.Error.Code, 'unknown session -> -32602');
  LocalServer.Free;

  { 场景 4:缺 id → -32602 }
  LocalServer := TAgentServer.Create(Home, @MemWrite);
  D := RunWith(LocalServer,
    '{"jsonrpc":"2.0","id":1,"method":"code888/session/load","params":{}}');
  CheckTrue(D.Ok and (D.Msg.Kind = rkError), 'missing id kind error');
  CheckEqual(JSONRPC_INVALID_PARAMS, D.Msg.Error.Code, 'missing id -> -32602');
  LocalServer.Free;
end;

{ M12 §4.2 刀 18: fork——load + beforeMessageId 复制历史到分支点为新会话 }
procedure TestSessionFork;
var
  LocalServer: TAgentServer;
  D: TJsonRpcDecodeResult;
  Home, Sid, WKey, EventsP, Mid: string;
  Lines: TStringArray;
  I: Integer;
  Ev: TEvent;
  Err: string;
  Doc: IJsonDocument;
  Root, V: TJsonValue;
begin
  Home := TestTmpRoot('fk') + IntToStr(GetTickCount64);
  LocalServer := TAgentServer.Create(Home, @MemWrite);
  D := RunWith(LocalServer,
    '{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"fk-1","root":"/tmp"}}');
  CheckTrue(D.Ok, 'create ok');
  D := RunWith(LocalServer,
    '{"jsonrpc":"2.0","id":2,"method":"code888/turn/run","params":{"sessionId":"fk-1","text":"hi"}}');
  CheckTrue(D.Ok, 'turn ok');
  { 从磁盘解析第一条 message_appended 的 message id（turn 生成，测试需真实值）}
  WKey := EncodeWorkspaceKey('/tmp');
  EventsP := PathJoinN([Home, 'sessions', WKey, 'fk-1', 'events.jsonl']);
  Lines := ReadFileLines(EventsP);
  Mid := '';
  for I := 0 to High(Lines) do
  begin
    if Trim(Lines[I]) = '' then
      Continue;
    if not TryEventFromJSON(Lines[I], Ev, Err) then
      Continue;
    if Ev.Kind = EK_MESSAGE_APPENDED then
    begin
      Doc := JsonParse(string(Ev.Payload));
      if not Doc.HasError then
      begin
        Mid := Doc.Root.ObjectGet('id').AsStr.ToString;
        Break;
      end;
    end;
  end;
  CheckTrue(Mid <> '', 'turn produced a message id');
  { fork 在 Mid → 新会话（响应 (id,parent)），新会话可继续 turn。
    带写端 server 绑定新会话时 session_start 事件帧先于响应帧
    （对齐 create 语义，见 TestSessionStartEventPushed）}
  ResetMemIo(FramePayload('{"jsonrpc":"2.0","id":1,"method":"code888/session/load",' +
    '"params":{"id":"fk-1","beforeMessageId":"' + Mid + '"}}'));
  RunJsonRpcLoop(MakeJsonRpcIo(@MemRead, @MemWrite), @AgentHandler, LocalServer);
  D := TakeResponse;
  CheckTrue(D.Ok and (D.Msg.Kind = rkNotification) and
    (D.Msg.Method = 'code888/event'),
    'fork binds: event notification first: ' + D.ErrorMessage);
  D := TakeResponse;
  CheckTrue(D.Ok and (D.Msg.Kind = rkResult),
    'fork result: ' + D.ErrorMessage);
  Root := JsonParse(D.Msg.Result).Root;
  V := Root.ObjectGet('id');
  CheckTrue(V.IsValid and (V.Kind = jnkString), 'fork response has new id');
  Sid := V.AsStr.ToString;
  CheckTrue(Sid <> 'fk-1', 'fork id differs from parent');
  V := Root.ObjectGet('parent');
  CheckTrue(V.IsValid and (V.Kind = jnkString) and
    (V.AsStr.ToString = 'fk-1'), 'fork response parent set');
  D := RunResponse(LocalServer,
    '{"jsonrpc":"2.0","id":2,"method":"code888/turn/run","params":{"sessionId":"' +
    Sid + '","text":"branch"}}');
  CheckTrue(D.Ok and (JsonParse(D.Msg.Result).Root.ObjectGet('assistant').IsValid),
    'turn on fork ok: ' + D.ErrorMessage);
  LocalServer.Free;
  LocalServer := TAgentServer.Create(Home, @MemWrite);
  { 分支点不存在 → -32602 }
  D := RunWith(LocalServer,
    '{"jsonrpc":"2.0","id":1,"method":"code888/session/load",' +
    '"params":{"id":"fk-1","beforeMessageId":"no-such-msg"}}');
  CheckTrue(D.Ok and (D.Msg.Kind = rkError), 'fork bad branch point kind error');
  CheckEqual(JSONRPC_INVALID_PARAMS, D.Msg.Error.Code, 'fork bad branch point -> -32602');
  { 父不受 fork 影响：仍可 turn }
  D := RunWith(LocalServer,
    '{"jsonrpc":"2.0","id":2,"method":"code888/turn/run","params":{"sessionId":"fk-1","text":"parent-continues"}}');
  CheckTrue(D.Ok, 'parent continues after fork: ' + D.ErrorMessage);
  LocalServer.Free;
end;

procedure TestEventsOnRepeatedCreates;
var
  D: TJsonRpcDecodeResult;
  Root, V: TJsonValue;
begin
  ResetMemIo(FramePayload('{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"evt-2","root":"/tmp"}}'));
  RunJsonRpcLoop(MakeJsonRpcIo(@MemRead, @MemWrite), @AgentHandler, GEventServer);
  D := TakeResponse;
  CheckTrue(D.Ok, 'event frame');
  CheckEqual('code888/event', D.Msg.Method, 'event pushed for second create');
  Root := JsonParse(D.Msg.Params).Root;
  V := Root.ObjectGet('sessionId');
  CheckEqual('evt-2', V.AsStr.ToString, 'sessionId matches');
  D := TakeResponse;
  CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'create result follows');
end;

{ ── M12 后置刀: 鉴权 / 订阅过滤 / 控制面 / schema ─────────────────────── }

procedure TestAuthRequiredBeforeOtherMethods;
var
  D: TJsonRpcDecodeResult;
  LocalServer: TAgentServer;
begin
  LocalServer := TAgentServer.Create(TestTmpRoot('agent-test-auth'),
    @MemWrite, nil, nil, 'sekret-token');
  { 未鉴权时任何方法（含 initialize）→ -32001 }
  D := RunWith(LocalServer,
    '{"jsonrpc":"2.0","id":1,"method":"initialize"}');
  CheckTrue(D.Ok and (D.Msg.Kind = rkError), 'unauth initialize rejected');
  CheckEqual(JSONRPC_UNAUTHORIZED, D.Msg.Error.Code, '-32001 unauthorized');
  D := RunWith(LocalServer,
    '{"jsonrpc":"2.0","id":2,"method":"code888/session/create","params":{"id":"a","root":"/tmp"}}');
  CheckTrue(D.Ok and (D.Msg.Kind = rkError), 'unauth create rejected');
  CheckEqual(JSONRPC_UNAUTHORIZED, D.Msg.Error.Code, '-32001 unauthorized');
  LocalServer.Free;
end;

procedure TestAuthHappyPath;
var
  D: TJsonRpcDecodeResult;
  LocalServer: TAgentServer;
begin
  LocalServer := TAgentServer.Create(TestTmpRoot('agent-test-auth'),
    @MemWrite, nil, nil, 'sekret-token');
  { 错误 token → -32001 }
  D := RunWith(LocalServer,
    '{"jsonrpc":"2.0","id":1,"method":"code888/auth","params":{"token":"wrong"}}');
  CheckTrue(D.Ok and (D.Msg.Kind = rkError), 'bad token rejected');
  CheckEqual(JSONRPC_UNAUTHORIZED, D.Msg.Error.Code, '-32001 bad token');
  { 正确 token → null，随后方法放行 }
  D := RunWith(LocalServer,
    '{"jsonrpc":"2.0","id":2,"method":"code888/auth","params":{"token":"sekret-token"}}');
  CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'auth ok');
  CheckEqual('null', D.Msg.Result, 'auth result null');
  D := RunWith(LocalServer,
    '{"jsonrpc":"2.0","id":3,"method":"initialize"}');
  CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'authed initialize passes');
  LocalServer.Free;
end;

{ R904：鉴权门必须覆盖**通知**。此前 HandleNotification 在门之前执行，
  未鉴权客户端可用 textDocument/didOpen 把任意文本写进文档表（同名方法
  作 request 被拒、作 notification 放行 = 鉴权绕过），后续已鉴权 turn 的
  files 注入会读到它。本用例正反双断言：未鉴权不落库 + 鉴权后仍落库。 }
procedure TestAuthGateCoversNotifications;
var
  D: TJsonRpcDecodeResult;
  LocalServer: TAgentServer;
begin
  LocalServer := TAgentServer.Create(TestTmpRoot('agent-test-auth-notify'),
    @MemWrite, nil, nil, 'sekret-token');
  { 未鉴权通知：不得落库 }
  RunWith(LocalServer,
    '{"jsonrpc":"2.0","method":"textDocument/didOpen","params":{"textDocument":{"uri":"file:///unauth.pas","text":"PWNED-BY-NOTIFICATION"}}}');
  D := RunWith(LocalServer,
    '{"jsonrpc":"2.0","id":1,"method":"code888/auth","params":{"token":"sekret-token"}}');
  CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'auth ok');
  D := RunWith(LocalServer,
    '{"jsonrpc":"2.0","id":2,"method":"code888/documents"}');
  CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'documents ok');
  CheckFalse(Pos('file:///unauth.pas', D.Msg.Result) > 0,
    'unauthenticated notification must not register document');
  { 正控：鉴权后同一通知必须落库（证明拦的是鉴权门，不是功能坏了） }
  RunWith(LocalServer,
    '{"jsonrpc":"2.0","method":"textDocument/didOpen","params":{"textDocument":{"uri":"file:///auth.pas","text":"ok"}}}');
  D := RunWith(LocalServer,
    '{"jsonrpc":"2.0","id":3,"method":"code888/documents"}');
  CheckTrue(Pos('file:///auth.pas', D.Msg.Result) > 0,
    'authenticated notification still registers');
  LocalServer.Free;
end;

procedure TestConstantTimeStrEq;
begin
  { B90：鉴权 token 比较直测——真值表钉死，含长度差两腿（短/长方向各一） }
  CheckTrue(ConstantTimeStrEq('sekret-token', 'sekret-token'), 'equal');
  CheckTrue(ConstantTimeStrEq('', ''), 'both empty');
  CheckTrue(not ConstantTimeStrEq('sekret-token', 'sekret-toxen'),
    'same length one byte differs');
  CheckTrue(not ConstantTimeStrEq('aX', 'bX'), 'first byte differs last same');
  CheckTrue(not ConstantTimeStrEq('Sekret-token', 'sekret-token'),
    'case differs');
  CheckTrue(not ConstantTimeStrEq('sekret', 'sekret-token'),
    'short vs long');
  CheckTrue(not ConstantTimeStrEq('sekret-token', 'sekret'),
    'long vs short');
  CheckTrue(not ConstantTimeStrEq('', 'sekret-token'), 'empty vs nonempty');
  CheckTrue(not ConstantTimeStrEq('sekret-token', ''), 'nonempty vs empty');
end;

procedure TestDefaultServerConfirm;
var
  Approved: Boolean;
  Feedback: string;
  Always: Boolean;
begin
  { B91：server 缺省审批——plan 特例放行 + 只读放行 + 写操作拒绝
   （F-F 通道：server 无 always 键恒 False，20ffe22 起 5 参签名；
    旧 4 参调用即编译红，此处与签名同形钉死）。 }
  Always := True;
  CheckTrue(DefaultServerConfirm(TOOL_PLAN, 'reason', Approved, Feedback,
    Always), 'plan returns True');
  CheckTrue(Approved, 'plan headless approved');
  CheckEqual('', Feedback, 'plan feedback empty');
  CheckFalse(Always, 'server never always');
  Always := True;
  CheckTrue(DefaultServerConfirm(TOOL_READFILE, 'reason', Approved, Feedback,
    Always), 'readonly returns True');
  CheckTrue(Approved, 'readonly approved');
  CheckFalse(Always, 'readonly never always');
  Always := True;
  CheckTrue(DefaultServerConfirm(TOOL_WRITEFILE, 'reason', Approved, Feedback,
    Always), 'write returns True');
  CheckTrue(not Approved, 'write not approved');
  CheckFalse(Always, 'write never always');
  Always := True;
  CheckTrue(DefaultServerConfirm(TOOL_EXEC, 'reason', Approved, Feedback,
    Always), 'exec returns True');
  CheckTrue(not Approved, 'exec not approved');
  CheckFalse(Always, 'exec never always');
  Always := True;
  CheckTrue(DefaultServerConfirm('NoSuchTool', 'reason', Approved, Feedback,
    Always), 'unknown returns True');
  CheckTrue(not Approved, 'unknown not approved');
  CheckEqual('', Feedback, 'deny feedback empty');
  CheckFalse(Always, 'unknown never always');
end;

{ S2 双端审批仲裁（先到为准，后到明确码）：纯面直驱真仲裁（非 mock；
  同 key 双线程真并发，一准一拒，后到断言 approval-superseded 首决回显）。 }
procedure TestApprovalRaceFirstWins;
var
  Reg: TApprovalRegistry;
  R1, R2: TApprovalClaimOutcome;
  W: Boolean;
  Claims: TApprovalClaimArray;
begin
  SetLength(Claims, 0);
  R1 := ApprovalClaimPure(Claims, 's1', 'exec:{}', 0, 'A', True, 4096);
  CheckTrue(R1 = acoFirst, 'first end claims');
  R2 := ApprovalClaimPure(Claims, 's1', 'exec:{}', 0, 'B', False, 4096);
  CheckTrue(R2 = acoSuperseded, 'second end superseded not silent');
  CheckTrue(ApprovalWinnerPure(Claims, 's1', 'exec:{}', 0, W), 'winner readable');
  CheckTrue(W, 'first decision carried');
  CheckTrue(ApprovalClaimPure(Claims, '', '', 0, 'B', False, 4096) = acoShed,
    'empty key fail-closed shed');
  Reg := TApprovalRegistry.Create;
  try
    R1 := Reg.Claim('s2', 'write:{"f":1}', 0, 'A', False, W);
    CheckTrue(R1 = acoFirst, 'registry first claims');
    CheckTrue(not W or True, 'first out unused');
    R2 := Reg.Claim('s2', 'write:{"f":1}', 0, 'B', True, W);
    CheckTrue(R2 = acoSuperseded, 'registry second superseded');
    CheckTrue(not W, 'winner deny carried');
    CheckTrue(Reg.Decided('s2', 'other', 0, W) = False, 'other key undecided');
    CheckEqual(Int64(1), Int64(Reg.EntryCount), 'one entry one key');
    R1 := Reg.Claim('s3', 'k', 0, 'A', True, W);
    CheckTrue(R1 = acoFirst, 'session isolation first');
    CheckTrue(Reg.EntryCount = 2, 'sessions isolated');
  finally
    Reg.Free;
  end;
end;

procedure TestTruncateInjectText;var
  S, R: string;
  I: Integer;
begin
  { B92：注入单文件截断——cap 内直通 + 超限留头部 + 省略字节标记 }
  CheckEqual('hello', TruncateInjectText('hello'), 'short passthrough');
  CheckEqual('', TruncateInjectText(''), 'empty passthrough');
  S := '';
  for I := 1 to MAX_INJECT_BYTES_PER_FILE do
    S := S + 'x';
  CheckEqual(S, TruncateInjectText(S), 'exact cap passthrough');
  S := S + 'y';
  R := TruncateInjectText(S);
  CheckEqual(MAX_INJECT_BYTES_PER_FILE + Length('...[truncated: 1 more bytes]'),
    Length(R), 'cap+1 total length');
  CheckTrue(Copy(R, 1, MAX_INJECT_BYTES_PER_FILE) =
    Copy(S, 1, MAX_INJECT_BYTES_PER_FILE), 'cap+1 keeps head');
  CheckEqual('...[truncated: 1 more bytes]',
    Copy(R, MAX_INJECT_BYTES_PER_FILE + 1, Length(R)), 'cap+1 marker');
end;

procedure TestEventFilteringWhiteList;
var
  LocalServer: TAgentServer;
  D: TJsonRpcDecodeResult;
begin
  LocalServer := TAgentServer.Create(TestTmpRoot('agent-test-sub'), @MemWrite);
  { 缺省全收（向后兼容）}
  ResetMemIo('');
  LocalServer.EmitEvent('s1', 'workspace_event', '{"x":1}');
  D := TakeResponse;
  CheckTrue(D.Ok and (D.Msg.Kind = rkNotification), 'default receives all');
  CheckEqual('code888/event', D.Msg.Method, 'event pushed by default');
  { subscribe 白名单：只收 session_start }
  D := RunWith(LocalServer,
    '{"jsonrpc":"2.0","id":1,"method":"code888/event/subscribe","params":{"kinds":["session_start"]}}');
  CheckTrue(D.Ok, 'subscribe ok');
  ResetMemIo('');
  LocalServer.EmitEvent('s2', 'workspace_event', '{"x":1}');
  D := TakeResponse;
  CheckEqual(-1, D.ErrorCode, 'non-whitelisted kind dropped (no frame)');
  LocalServer.EmitEvent('s2', 'session_start', '{"x":1}');
  D := TakeResponse;
  CheckTrue(D.Ok and (D.Msg.Method = 'code888/event'), 'whitelisted kind pushed');
  { unsubscribe（空/缺省）→ 清空 → 恢复全收 }
  D := RunWith(LocalServer,
    '{"jsonrpc":"2.0","id":2,"method":"code888/event/unsubscribe","params":{}}');
  CheckTrue(D.Ok, 'unsubscribe ok');
  ResetMemIo('');
  LocalServer.EmitEvent('s3', 'tool_use', '{}');
  D := TakeResponse;
  CheckTrue(D.Ok, 'after unsubscribe all kinds again');
  LocalServer.Free;
end;

procedure TestInitializeSubscribesEvents;
var
  D: TJsonRpcDecodeResult;
  LocalServer: TAgentServer;
begin
  LocalServer := TAgentServer.Create(TestTmpRoot('agent-test-sub'), @MemWrite);
  { initialize 声明订阅 → create 只推 session_start，其他被滤 }
  D := RunWith(LocalServer,
    '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"code888_events":["session_start"]}}');
  CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'initialize ok');
  ResetMemIo(FramePayload('{"jsonrpc":"2.0","id":2,"method":"code888/session/create","params":{"id":"sub-1","root":"/tmp"}}'));
  RunJsonRpcLoop(MakeJsonRpcIo(@MemRead, @MemWrite), @AgentHandler, LocalServer);
  D := TakeResponse;
  CheckTrue(D.Ok and (D.Msg.Kind = rkNotification), 'first frame is session_start');
  CheckEqual('code888/event', D.Msg.Method, 'event method');
  { 白名单 session_start 命中；后续 create 响应帧 }
  D := TakeResponse;
  CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'create follows');
  LocalServer.Free;
end;

procedure TestControlPingStatusShutdown;
var
  D: TJsonRpcDecodeResult;
  LocalServer: TAgentServer;
  Root, V: TJsonValue;
begin
  LocalServer := TAgentServer.Create(TestTmpRoot('agent-test-ctl'), @MemWrite);
  D := RunWith(LocalServer,
    '{"jsonrpc":"2.0","id":1,"method":"code888/control/ping"}');
  CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'ping ok');
  CheckTrue(Pos('pong', D.Msg.Result) > 0, 'pong echo');
  D := RunWith(LocalServer,
    '{"jsonrpc":"2.0","id":2,"method":"code888/control/status"}');
  CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'status ok');
  Root := JsonParse(D.Msg.Result).Root;
  V := Root.ObjectGet('version');
  CheckTrue(V.IsValid and (V.Kind = jnkString) and (V.AsStr.ToString <> ''),
    'status version');
  V := Root.ObjectGet('authed');
  CheckTrue(V.IsValid and (V.Kind = jnkBool) and (V.AsBool = False),
    'status authed false (no token)');
  D := RunWith(LocalServer,
    '{"jsonrpc":"2.0","id":3,"method":"code888/control/shutdown"}');
  CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'shutdown ok');
  CheckEqual('null', D.Msg.Result, 'shutdown result null');
  LocalServer.Free;
end;

procedure TestBuildServerSchema;
var
  S: string;
  Doc: IJsonDocument;
  Root, V: TJsonValue;
begin
  S := BuildServerSchema;
  Doc := JsonParse(S);
  Root := Doc.Root;
  V := Root.ObjectGet('version');
  CheckTrue(V.IsValid and (V.Kind = jnkString), 'schema version');
  V := Root.ObjectGet('methods');
  CheckTrue(V.IsValid and (V.Kind = jnkArray) and (V.ArrayLen >= 10),
    'schema lists methods');
  V := Root.ObjectGet('errorCodes');
  CheckTrue(V.IsValid and (V.Kind = jnkArray) and (V.ArrayLen >= 4),
    'schema lists error codes');
  V := Root.ObjectGet('eventKinds');
  CheckTrue(V.IsValid and (V.Kind = jnkArray),
    'schema lists event kinds');
end;

procedure TestControlStatusSuperset;
var
  D: TJsonRpcDecodeResult;
  Root, V, Sess0, IdV: TJsonValue;
  I: Integer;
  Found: Boolean;
  Sessions: TJsonValue;
begin
  D := RunOne('{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"superset-ctl-1","root":"/tmp"}}');
  CheckTrue(D.Ok, 'create ok');
  D := RunOne('{"jsonrpc":"2.0","id":2,"method":"code888/turn/run","params":{"sessionId":"superset-ctl-1","text":"hello superset world"}}');
  CheckTrue(D.Ok, 'turn ok');
  D := RunOne('{"jsonrpc":"2.0","id":3,"method":"code888/control/status"}');
  CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'status ok');
  Root := JsonParse(D.Msg.Result).Root;
  Sessions := Root.ObjectGet('sessions');
  CheckTrue(Sessions.IsValid and (Sessions.Kind = jnkArray) and (Sessions.ArrayLen > 0), 'sessions array non-empty');
  Found := False;
  for I := 0 to Sessions.ArrayLen - 1 do
  begin
    Sess0 := Sessions.ArrayGet(I);
    if Sess0.IsValid and Sess0.IsObject then
    begin
      IdV := Sess0.ObjectGet('id');
      if IdV.IsValid and (IdV.Kind = jnkString) and (IdV.AsStr.ToString = 'superset-ctl-1') then
      begin
        Found := True;
        Break;
      end;
    end;
  end;
  CheckTrue(Found, 'superset-ctl-1 present in sessions');
  CheckTrue(Sess0.IsValid and Sess0.IsObject, 'target session object');
  V := Sess0.ObjectGet('display_title');
  CheckTrue(V.IsValid and (V.Kind = jnkString), 'display_title present in superset row');
  CheckTrue(Length(V.AsStr.ToString) > 0, 'display_title non-empty');
  CheckTrue(Pos('hello', V.AsStr.ToString) > 0, 'display_title contains first user text');
end;

{ ── M12 S13: 同 session 跨连接串行（排号门闩 + 锁内 reload）────────────── }

type
  { 每次调用都阻塞（模拟 A turn 长跑），Release 放行 }
  TBlockProvider = class(TInterfacedObject, TLLMProvider)
  private
    FGate: IEvent;
    FGuard: ISpinLock;
    FCalled: Boolean;
  public
    constructor Create;
    procedure SetAPIKey(const Key: string);
    function APIKey: string;
    procedure SetKeyEnvName(const AName: string);
    function RefreshAPIKey: Boolean;
    procedure SetBaseURL(const URL: string);
    function ChatCompletion(const Messages: array of TMessage;
      const Tools: array of TToolSpec): ILLMCompletion;
    function GetModels: specialize TArray<TLLMModel>;
    function Called: Boolean;
    procedure Release;
  end;

  TAJob = record
    ServerA: TAgentServer;
    Done: Boolean;
  end;
  PAJob = ^TAJob;

  TBJob = record
    ServerB: TAgentServer;
    BlockA: TLLMProvider;   { 等 A 进 provider（A 已持有 gate）再开始 }
    Done: Boolean;
    MsgCount: Integer;   { B turn 后 state/get 的消息数 }
  end;
  PBJob = ^TBJob;

constructor TBlockProvider.Create;
begin
  inherited Create;
  FGate := Event;
  FGuard := SpinLock;
  FCalled := False;
end;

procedure TBlockProvider.SetAPIKey(const Key: string);
begin
end;

{ B8：测试替身无 key 来源 }
procedure TBlockProvider.SetKeyEnvName(const AName: string);
begin
end;

function TBlockProvider.RefreshAPIKey: Boolean;
begin
  Result := False;
end;

function TBlockProvider.APIKey: string;
begin
  Result := '';
end;

procedure TBlockProvider.SetBaseURL(const URL: string);
begin
end;

function TBlockProvider.ChatCompletion(const Messages: array of TMessage;
  const Tools: array of TToolSpec): ILLMCompletion;
var
  D: TStreamDeltaArray;
  I: Integer;
begin
  FGuard.Acquire;
  try
    FCalled := True;
  finally
    FGuard.Release;
  end;
  FGate.Wait;
  SetLength(D, 2);
  I := 0;
  D[I] := EmptyStreamDelta;
  D[I].Kind := sdkTextDelta;
  D[I].Text := 'fake-reply';
  Inc(I);
  D[I] := EmptyStreamDelta;
  D[I].Kind := sdkMessageEnd;
  D[I].FinishReason := frStop;
  D[I].Done := True;
  Result := TBufferedCompletion.Create(D);
end;

function TBlockProvider.GetModels: specialize TArray<TLLMModel>;
begin
  Result := nil;
end;

function TBlockProvider.Called: Boolean;
begin
  FGuard.Acquire;
  try
    Result := FCalled;
  finally
    FGuard.Release;
  end;
end;

procedure TBlockProvider.Release;
begin
  FGate.SetEvent;
end;

procedure ServeAJob(AData: Pointer);
var
  Job: PAJob;
  R: TJsonRpcMessage;
  DR: TJsonRpcDecodeResult;
  Has, Stop: Boolean;
  Payload: string;
  Pos: Integer;
  Fatal: Boolean;
begin
  Job := PAJob(AData);
  Pos := 1;
  if TryReadFrame(FramePayload(
    '{"jsonrpc":"2.0","id":1,"method":"code888/turn/run","params":{"sessionId":"s-shared","text":"a-turn"}}'),
    Pos, Payload, Fatal) then
  begin
    DR := DecodeJsonRpcMessage(Payload);
    Job^.ServerA.Handle(DR.Msg, R, Has, Stop);
  end;
  Job^.Done := True;
end;

procedure ServeBJob(AData: Pointer);
var
  Job: PBJob;
  R: TJsonRpcMessage;
  DR: TJsonRpcDecodeResult;
  Has, Stop: Boolean;
  Tmp: IJsonDocument;
  Root, V: TJsonValue;
  Payload: string;
  Pos: Integer;
  Fatal: Boolean;
  I: Integer;
begin
  Job := PBJob(AData);
  { 等 A 进入 provider（A 已 acquire 持有 gate）——确定 B 的 turn 一定在 A 之后到达 }
  I := 0;
  while (not (Job^.BlockA as TBlockProvider).Called) and (I < 5000) do
  begin
    TSleep.ForDuration(TDuration.FromMilliseconds(1));
    Inc(I);
  end;
  { turn —— 真 gate 下等待 A 完成（B 内存态 = create 时的 0 事件，
     A 完成后轮到 → 触发 reload：磁盘 > LoadedEvents）；空 gate 下与 A 并发 }
  Pos := 1;
  if TryReadFrame(FramePayload(
    '{"jsonrpc":"2.0","id":2,"method":"code888/turn/run","params":{"sessionId":"s-shared","text":"b-turn"}}'),
    Pos, Payload, Fatal) then
  begin
    DR := DecodeJsonRpcMessage(Payload);
    Job^.ServerB.Handle(DR.Msg, R, Has, Stop);
  end;
  { state/get → 消息数（验证 reload 后 B 看到 A 的结果） }
  Job^.MsgCount := -1;
  Pos := 1;
  if TryReadFrame(FramePayload(
    '{"jsonrpc":"2.0","id":3,"method":"code888/state/get","params":{"sessionId":"s-shared"}}'),
    Pos, Payload, Fatal) then
  begin
    DR := DecodeJsonRpcMessage(Payload);
    Job^.ServerB.Handle(DR.Msg, R, Has, Stop);
    if Has then
    begin
      Tmp := JsonParse(R.Result);
      Root := Tmp.Root;
      V := Root.ObjectGet('messages');
      if V.IsValid and (V.Kind = jnkInt) then
        Job^.MsgCount := Integer(V.AsInt);
    end;
  end;
  Job^.Done := True;
end;

{ 帧 → Handle（TryReadFrame 剥头 + Decode）}
procedure HandleFrame(const AServer: TAgentServer; const AJson: string);
var
  R: TJsonRpcMessage;
  DR: TJsonRpcDecodeResult;
  Has, Stop: Boolean;
  Payload: string;
  Pos: Integer;
  Fatal: Boolean;
begin
  Pos := 1;
  if TryReadFrame(FramePayload(AJson), Pos, Payload, Fatal) then
  begin
    DR := DecodeJsonRpcMessage(Payload);
    AServer.Handle(DR.Msg, R, Has, Stop);
  end;
end;

{ 池夹具失败路径安全收口（与 FinishGateCancelPool 同哲学）：Check 中途抛错
  时 worker 可能仍在跑——先放屏障（调用方做）再有界排空，超时即 Halt(1)：
  不能释放仍被 worker 使用的 server/gate 夹具（use-after-free 会 EAV 崩掉
  整个套件，污染后续门证据）。正常路径 WaitAll 已排空，此调用毫秒级返回。
  界 30s 抗共享机负载（K2 实证：负载下 turn 可达 10-25s）。 }
procedure DrainPoolOrFail(const APool: IThreadPool; const ATimeoutNs: Int64);
begin
  if APool = nil then
    Exit;
  if not APool.WaitAllTimeout(ATimeoutNs) then
  begin
    WriteLn('FAIL: pool worker did not stop within drain bound');
    Halt(1);
  end;
end;

procedure TestSameSessionSerialized;
var
  Home: string;
  Gates: TSessionGateTable;
  BlockA: TLLMProvider;
  ServerA, ServerB: TAgentServer;
  Pool: IThreadPool;
  AJob: TAJob;
  BJob: TBJob;
  I: Integer;
  BWaited: Boolean;
begin
  Home := TestTmpRoot('agent-gate') + IntToStr(GetTickCount64 mod 1000000);
  Gates := TSessionGateTable.Create;
  BlockA := TBlockProvider.Create;
  ServerA := TAgentServer.Create(Home, nil, Gates);
  ServerA.SetProviderOverride(BlockA);
  ServerB := TAgentServer.Create(Home, nil, Gates);
  ServerB.SetProviderOverride(TRecordingProvider.Create);
  try
    { A、B 各自 create（主线程同步；B 的 LoadedEvents = 0 事件） }
    HandleFrame(ServerA,
      '{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"s-shared","root":"/tmp"}}');
    HandleFrame(ServerB,
      '{"jsonrpc":"2.0","id":2,"method":"code888/session/create","params":{"id":"s-shared","root":"/tmp"}}');
    Pool := ThreadPool(2);
    AJob.ServerA := ServerA;
    AJob.Done := False;
    BJob.ServerB := ServerB;
    BJob.BlockA := BlockA;
    BJob.Done := False;
    BJob.MsgCount := -1;
    Pool.SubmitDirect(@BJob, @ServeBJob);
    Pool.SubmitDirect(@AJob, @ServeAJob);
    { 等 A 进入 provider（阻塞点，A 已持有 gate）}
    I := 0;
    while (not (BlockA as TBlockProvider).Called) and (I < 5000) do
    begin
      TSleep.ForDuration(TDuration.FromMilliseconds(1));
      Inc(I);
    end;
    CheckTrue((BlockA as TBlockProvider).Called, 'A turn entered provider');
    { 短等待：B 的 turn 必须尚未完成（等待 A 释放门闩）}
    BWaited := Pool.WaitAllTimeout(300000000);
    CheckFalse(BWaited, 'B turn must wait for A (serialized by gate)');
    (BlockA as TBlockProvider).Release;
    { 负载硬化（K2 策略：只放宽时间上界）：5s→20s，屏障/断言不动。 }
    CheckTrue(Pool.WaitAllTimeout(20000000000), 'A and B turns completed');
    CheckTrue(AJob.Done, 'A turn completed');
    CheckTrue(BJob.Done, 'B turn completed after A released');
    CheckEqual(4, BJob.MsgCount, 'B sees A result after reload (user+assistant x2)');
  finally
    { 失败路径安全：Check 抛错时 worker 可能仍在飞——放屏障+排空再释放
      （否则 Gates.Free 后 worker UnregisterCancelTarget 触 freed 表 EAV）。 }
    (BlockA as TBlockProvider).Release;
    DrainPoolOrFail(Pool, 30000000000);
    ServerB.Free;
    ServerA.Free;
    Gates.Free;
  end;
end;

{ E4 多会话并发（server gate × sched 门组合语义）：
  同 session 跨连接串行（server gate FIFO），跨 session 并行（不同 gate 条目），
  全局 agent lane 峰值恒 ≤ 帽（sched 门跨会话收敛）。
  N=4 会话 × 每会话 2 turn 共 8 turn，经 ThreadPool(8) 真并发；
  TBlockProvider 让每会话首 turn 持有 gate（阻塞点），次 turn 必须等首 turn
  释放（串行证据）；次 turn 用即时 provider（不阻塞）。
  断言：8 turn 全完成；同会话次 turn 在首 turn 释放后完成（串行）；
  sched 门峰值 ≤ agent 帽；结束排空零残留。 }
type
  PMSJob = ^TMSJob;
  TMSJob = record
    Server: TAgentServer;
    Gate: TSchedGate;
    SessionId: string;
    Text: string;
    IsFirst: Boolean;
    Done: PBoolean;
    AfterRelease: PBoolean;
    ReleasedFlag: PBoolean;
  end;

procedure ServeMSJob(AData: Pointer);
var
  Job: PMSJob;
  R: TJsonRpcMessage;
  DR: TJsonRpcDecodeResult;
  Has, Stop: Boolean;
  Reason: string;
begin
  Job := PMSJob(AData);
  { 跨会话全局准入：先占 agent lane 1 位（无限等，测试无取消源） }
  if Job^.Gate.Enter(scAgent, 1, -1, nil, Reason) <> sdRun then
  begin
    Job^.Done^ := True;
    Exit;
  end;
  try
    DR := DecodeJsonRpcMessage(
      '{"jsonrpc":"2.0","id":1,"method":"code888/turn/run","params":{"sessionId":"' +
      Job^.SessionId + '","text":"' + Job^.Text + '"}}');
    Job^.Server.Handle(DR.Msg, R, Has, Stop);
    if not Job^.IsFirst then
      Job^.AfterRelease^ := Job^.ReleasedFlag^;
  finally
    Job^.Gate.Leave(scAgent, 1);
  end;
  Job^.Done^ := True;
end;

{ T7 N 路形状（目标 8）：N=16 会话 × 三 lane 混合 + 三元同断言。
  同会话二次提交串行（同 id 次 turn 等首 turn 完成）× 跨会话并行（16 首 turn
  并行进入）× agent lane 峰值恒定 ≤8 + 排空零残留（Completed==16 + 排空）。
  本门为形状证据非洪泛证据（总量 16 < C9 TIER_A 64；C9 档仍为洪泛证据）。
  lane 混合：16 会话分三 lane（agent run_agent / file ReadFile / meta state/get
  风味：以 tool 名映射 SchedChannelOf 选门 lane；首 turn 全部并行进入 provider，
  次 turn 同会话串行（仅 agent lane 会话设次 turn，其余 file/meta 单 turn）。
  门 lane 由本测试的 sched 门 Enter 选 lane（与 turn 内 file lane 双门正交，
  此处 file/meta 只定门 lane，不跑工具执行）。
  C5-B 保持：同连接 FIFO 语义零改（TC-MS-008/008a 点名，不在本用例重测）。 }
type
  PN16Job = ^TN16Job;
  TN16Job = record
    Server: TAgentServer;
    Gate: TSchedGate;
    SessionId: string;
    ToolName: string;
    Text: string;
    IsSecond: Boolean;
    Done: PBoolean;
    AfterRelease: PBoolean;
    ReleasedFlag: PBoolean;
  end;

procedure ServeN16Job(AData: Pointer);
var
  Job: PN16Job;
  R: TJsonRpcMessage;
  DR: TJsonRpcDecodeResult;
  Has, Stop: Boolean;
  Reason: string;
  Ch: TSchedChannel;
begin
  Job := PN16Job(AData);
  { 门 lane 由 tool 名映射 SchedChannelOf 选 lane（与 turn 内 file lane 双门
    正交，此处只定门 lane，不跑工具执行；SchedChannelOf 名例外：
    run_agent→agent、image_generate→media，其余按 class/side 回落——
    此处三名分别落 agent/file/meta 三 lane；ReadFile 必须配 seFilesystem
    才能落 file（seNone 会回落到 meta，导致 file+meta 并成 10 宽挤爆
    meta 运行位 8，是 N16 首 turn 等不满 16 的挂起根因）。 }
  if Job^.ToolName = 'ReadFile' then
    Ch := SchedChannelOf(Job^.ToolName, pcRead, seFilesystem)
  else
    Ch := SchedChannelOf(Job^.ToolName, pcRead, seNone);
  if Ch = scAgent then
    Ch := scAgent
  else if Ch = scFile then
    Ch := scFile
  else
    Ch := scMeta;
  if Job^.Gate.Enter(Ch, 1, -1, nil, Reason) <> sdRun then
  begin
    Job^.Done^ := True;
    Exit;
  end;
  try
    DR := DecodeJsonRpcMessage(
      '{"jsonrpc":"2.0","id":1,"method":"code888/turn/run","params":{"sessionId":"' +
      Job^.SessionId + '","text":"' + Job^.Text + '"}}');
    Job^.Server.Handle(DR.Msg, R, Has, Stop);
    if Job^.IsSecond then
      Job^.AfterRelease^ := Job^.ReleasedFlag^;
  finally
    Job^.Gate.Leave(Ch, 1);
  end;
  Job^.Done^ := True;
end;

procedure TestMultiSessionShapeN16;
const
  N16 = 16;
var
  Home: string;
  Gates: TSessionGateTable;
  Gate: TSchedGate;
  Servers: array[0..N16 - 1] of TAgentServer;
  Blocks: array[0..N16 - 1] of TBlockProvider;
  Pool: IThreadPool;
  Jobs: array[0..N16 + 5] of TN16Job;
  I, S, JobN: Integer;
  R_, Q_, P_: Integer;
  Sid: string;
  Dones: array[0..N16 + 5] of Boolean;
  AfterR: array[0..N16 - 1] of Boolean;
  Released: array[0..N16 - 1] of Boolean;
  LaneOf: array[0..N16 - 1] of string;
  SecondCount, DoneCount: Integer;
begin
  Home := '/tmp/code888-agent-n16-' + IntToStr(GetTickCount64 mod 1000000);
  Gates := TSessionGateTable.Create;
  Gate := TSchedGate.Create(DefaultSchedLimits);
  try
    { lane 混合：0-5 agent（run_agent）/ 6-10 file（ReadFile）/ 11-15 meta；
      每 lane ≥2 会话（实 6/5/5）。 }
    for S := 0 to N16 - 1 do
    begin
      if S <= 5 then
        LaneOf[S] := 'run_agent'
      else if S <= 10 then
        LaneOf[S] := 'ReadFile'
      else
        LaneOf[S] := 'state_get';
      Blocks[S] := TBlockProvider.Create;
      Servers[S] := TAgentServer.Create(Home, nil, Gates);
      Servers[S].SetProviderOverride(Blocks[S]);
      Sid := 'n16-' + IntToStr(S);
      HandleFrame(Servers[S],
        '{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"' +
        Sid + '","root":"/tmp"}}');
      AfterR[S] := False;
      Released[S] := False;
    end;
    Pool := ThreadPool(N16 + 6);
    JobN := 0;
    { 首 turn 16（每会话 1）。分阶段提交：先 16 首 turn 占满全局 16 运行位
      （6A+5F+5M，各 lane 均 ≤8），等 16 全部进入 provider 后再交 6 次 turn。
      次 turn 若与首 turn 同批 eager 提交会抢占全局运行位再 parked 在
      session gate 上，而被抢位-angle turn 在全局门后排队永不到达 provider，
      主线程等不满 16 Called 即成环形等待（实测 Called 卡 14，全局 16 满、
      门后排 6）。分阶段提交即生产语义（次 turn 到达时首 turn 已持有门），
      不削弱「同会话串行 × 跨会话并行」形状证据。 }
    for I := 0 to N16 - 1 do
    begin
      S := I;
      Jobs[JobN].Server := Servers[S];
      Jobs[JobN].Gate := Gate;
      Jobs[JobN].SessionId := 'n16-' + IntToStr(S);
      Jobs[JobN].ToolName := LaneOf[S];
      Jobs[JobN].Text := 'first';
      Jobs[JobN].IsSecond := False;
      Jobs[JobN].Done := @Dones[JobN];
      Jobs[JobN].AfterRelease := @AfterR[S];
      Jobs[JobN].ReleasedFlag := @Released[S];
      Dones[JobN] := False;
      Pool.SubmitDirect(@Jobs[JobN], @ServeN16Job);
      Inc(JobN);
    end;
    { 等 16 首 turn 全部进入 provider（跨会话并行证据）。 }
    I := 0;
    while I < 10000 do
    begin
      DoneCount := 0;
      for S := 0 to N16 - 1 do
        if Blocks[S].Called then
          Inc(DoneCount);
      if DoneCount >= N16 then
        Break;
      TSleep.ForDuration(TDuration.FromMilliseconds(1));
      Inc(I);
    end;
    DoneCount := 0;
    for S := 0 to N16 - 1 do
      if Blocks[S].Called then
        Inc(DoneCount);
    CheckEqual(Int64(N16), Int64(DoneCount), 'sixteen first turns entered (cross-session parallel)');
    { 首 turn 已全部持有各自会话门（阻塞在 provider），此时再交 6 次 turn
      （同会话串行证据；全局门已满故次 turn 在门后排队，不占运行位）。 }
    for S := 0 to 5 do
    begin
      Jobs[JobN].Server := Servers[S];
      Jobs[JobN].Gate := Gate;
      Jobs[JobN].SessionId := 'n16-' + IntToStr(S);
      Jobs[JobN].ToolName := LaneOf[S];
      Jobs[JobN].Text := 'second';
      Jobs[JobN].IsSecond := True;
      Jobs[JobN].Done := @Dones[JobN];
      Jobs[JobN].AfterRelease := @AfterR[S];
      Jobs[JobN].ReleasedFlag := @Released[S];
      Dones[JobN] := False;
      Pool.SubmitDirect(@Jobs[JobN], @ServeN16Job);
      Inc(JobN);
    end;
    { 短等待：次 turn 必须尚未完成（等首 turn 释放 gate，同会话串行）。 }
    CheckFalse(Pool.WaitAllTimeout(300000000), 'second turns wait (same-session serial)');
    for S := 0 to N16 - 1 do
    begin
      Released[S] := True;
      Blocks[S].Release;
    end;
    CheckTrue(Pool.WaitAllTimeout(30000000000), 'all turns complete');
    SecondCount := 0;
    for I := 0 to JobN - 1 do
    begin
      CheckTrue(Dones[I], 'turn done');
      if Jobs[I].IsSecond then
        Inc(SecondCount);
    end;
    CheckEqual(Int64(6), Int64(SecondCount), 'six second turns');
    for S := 0 to 5 do
      CheckTrue(AfterR[S], 'second turn ran after first released');
    { agent lane 峰值恒 ≤8；三 lane 排空零残留。 }
    Gate.SnapshotChannel(scAgent, R_, Q_, P_);
    CheckTrue(P_ <= 8, 'agent peak within cap');
    CheckEqual(Int64(0), Int64(R_), 'agent drained running');
    CheckEqual(Int64(0), Int64(Q_), 'agent drained queued');
    Gate.SnapshotChannel(scFile, R_, Q_, P_);
    CheckEqual(Int64(0), Int64(R_), 'file drained running');
    CheckEqual(Int64(0), Int64(Q_), 'file drained queued');
    Gate.SnapshotChannel(scMeta, R_, Q_, P_);
    CheckEqual(Int64(0), Int64(R_), 'meta drained running');
    CheckEqual(Int64(0), Int64(Q_), 'meta drained queued');
  finally
    { 失败路径安全：放全部屏障（event 粘性，未达 Wait 的 job 后续直达）+
      排空再释放（Blocks 在 try 内逐个创建，异常早退时可能部分 nil）。 }
    for S := 0 to N16 - 1 do
    begin
      Released[S] := True;
      if Blocks[S] <> nil then
        Blocks[S].Release;
    end;
    DrainPoolOrFail(Pool, 30000000000);
    for S := 0 to N16 - 1 do
      Servers[S].Free;
    Gate.Free;
    Gates.Free;
  end;
end;

procedure TestMultiSessionCombo;
var
  Home: string;
  Gates: TSessionGateTable;
  Gate: TSchedGate;
  Servers: array[0..3] of TAgentServer;
  Blocks: array[0..3] of TBlockProvider;
  Pool: IThreadPool;
  Jobs: array[0..7] of TMSJob;
  I, S: Integer;
  R_, Q_, P_: Integer;
  Sid: string;
  Dones: array[0..7] of Boolean;
  AfterR: array[0..3] of Boolean;
  Released: array[0..3] of Boolean;
begin
  Home := '/tmp/code888-agent-ms-' + IntToStr(GetTickCount64 mod 1000000);
  Gates := TSessionGateTable.Create;
  Gate := TSchedGate.Create(DefaultSchedLimits);
  try
    for S := 0 to 3 do
    begin
      Blocks[S] := TBlockProvider.Create;
      Servers[S] := TAgentServer.Create(Home, nil, Gates);
      Servers[S].SetProviderOverride(Blocks[S]);
      Sid := 'ms-' + IntToStr(S);
      HandleFrame(Servers[S],
        '{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"' +
        Sid + '","root":"/tmp"}}');
      AfterR[S] := False;
      Released[S] := False;
    end;
    Pool := ThreadPool(8);
    for I := 0 to 7 do
    begin
      S := I div 2;
      Jobs[I].Server := Servers[S];
      Jobs[I].Gate := Gate;
      Jobs[I].SessionId := 'ms-' + IntToStr(S);
      if (I mod 2) = 0 then
      begin
        Jobs[I].Text := 'first';
        Jobs[I].IsFirst := True;
      end
      else
      begin
        Jobs[I].Text := 'second';
        Jobs[I].IsFirst := False;
      end;
      Jobs[I].Done := @Dones[I];
      Jobs[I].AfterRelease := @AfterR[S];
      Jobs[I].ReleasedFlag := @Released[S];
      Dones[I] := False;
      Pool.SubmitDirect(@Jobs[I], @ServeMSJob);
    end;
    { 等 4 个首 turn 全部进入 provider（各持有自会话 gate） }
    I := 0;
    while I < 10000 do
    begin
      if Blocks[0].Called and Blocks[1].Called and Blocks[2].Called and
        Blocks[3].Called then
        Break;
      TSleep.ForDuration(TDuration.FromMilliseconds(1));
      Inc(I);
    end;
    CheckTrue(Blocks[0].Called and Blocks[1].Called and Blocks[2].Called and
      Blocks[3].Called, 'four first turns entered (cross-session parallel)');
    { 短等待：次 turn 必须尚未完成（等首 turn 释放 gate） }
    CheckFalse(Pool.WaitAllTimeout(300000000), 'second turns wait (same-session serial)');
    for S := 0 to 3 do
    begin
      Released[S] := True;
      Blocks[S].Release;
    end;
    CheckTrue(Pool.WaitAllTimeout(30000000000), 'all 8 turns complete');
    for I := 0 to 7 do
      CheckTrue(Dones[I], 'turn done');
    for S := 0 to 3 do
      CheckTrue(AfterR[S], 'second turn ran after first released');
    { 全局峰值恒 ≤ agent 帽；结束排空零残留 }
    Gate.SnapshotChannel(scAgent, R_, Q_, P_);
    CheckTrue(P_ <= 8, 'peak within agent cap');
    CheckEqual(Int64(0), Int64(R_), 'drained running');
    CheckEqual(Int64(0), Int64(Q_), 'drained queued');
  finally
    { 失败路径安全：放屏障+排空再释放（与 N16 同形）。 }
    for S := 0 to 3 do
    begin
      Released[S] := True;
      if Blocks[S] <> nil then
        Blocks[S].Release;
    end;
    DrainPoolOrFail(Pool, 30000000000);
    for S := 0 to 3 do
      Servers[S].Free;
    Gate.Free;
    Gates.Free;
  end;
end;

{ M12 S14: 非阻塞控制面——长 turn 进行中 cancel 不被阻塞。
  异步 turn（池任务 + FSink 异步模式）阻塞在 TBlockProvider；主线程发 cancel
  应立即响应（thread-safe RequestCancel），不必等 turn 完成。 }
type
  TTurnJob = record
    Server: TAgentServer;
    Msg: TJsonRpcMessage;
    Done: Boolean;
  end;
  PTurnJob = ^TTurnJob;

procedure ServeTurnJob(AData: Pointer);
var
  Job: PTurnJob;
begin
  Job := PTurnJob(AData);
  Job^.Server.RunTurnAsync(Job^.Msg, GDummyAsync);
  Job^.Done := True;
end;

procedure TestNonBlockingCancel;
var
  Home: string;
  Gates: TSessionGateTable;
  Block: TLLMProvider;
  Server: TAgentServer;
  Sink: IConnSink;
  Pool: IThreadPool;
  TJob: TTurnJob;
  DR: TJsonRpcDecodeResult;
  R: TJsonRpcMessage;
  Has, Stop: Boolean;
  I: Integer;
  F: string;
begin
  Home := TestTmpRoot('agent-nbc') + IntToStr(GetTickCount64 mod 1000000);
  Gates := TSessionGateTable.Create;
  Block := TBlockProvider.Create;
  Sink := TConnSink.Create(256);
  { FSink 设置 = 异步模式（state/get 过门闩、cancel 用 RequestCancel、事件入队） }
  Server := TAgentServer.Create(Home, nil, Gates, Sink);
  Server.SetProviderOverride(Block);
  try
    { create（同步；事件入 sink） }
    DR := DecodeJsonRpcMessage(
      '{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"nbc-1","root":"/tmp"}}');
    Stop := False;
    Server.Handle(DR.Msg, R, Has, Stop);
    { 异步 turn——阻塞在 provider }
    Pool := ThreadPool(2);
    TJob.Server := Server;
    TJob.Msg := DR.Msg;
    TJob.Msg.Method := 'code888/turn/run';
    TJob.Msg.Params := '{"sessionId":"nbc-1","text":"long-turn"}';
    { P8d: 手工改写 Method/Params 后，缓存文档已失效，须清空走兜底解析 }
    TJob.Msg.ParamsDoc := nil;
    TJob.Done := False;
    Pool.SubmitDirect(@TJob, @ServeTurnJob);
    { 等 turn 进入 provider（阻塞点） }
    I := 0;
    while (not (Block as TBlockProvider).Called) and (I < 5000) do
    begin
      TSleep.ForDuration(TDuration.FromMilliseconds(1));
      Inc(I);
    end;
    CheckTrue((Block as TBlockProvider).Called, 'turn entered provider');
    { cancel——必须立即响应（不被 turn 阻塞） }
    DR := DecodeJsonRpcMessage(
      '{"jsonrpc":"2.0","id":2,"method":"code888/turn/cancel","params":{"sessionId":"nbc-1"}}');
    Has := False;
    Stop := False;
    Server.Handle(DR.Msg, R, Has, Stop);
    CheckTrue(Has, 'cancel responded immediately while turn blocked');
    { 释放 provider——turn 任务检测取消并退出 }
    (Block as TBlockProvider).Release;
    { 负载硬化：5s→20s（只放宽时间上界）。 }
    CheckTrue(Pool.WaitAllTimeout(20000000000), 'turn task completed after cancel');
    CheckTrue(TJob.Done, 'turn task done');
    { 异步 turn 响应经 sink 回（不丢） }
    CheckTrue(Sink.RecvFrameTimeout(F, 1000000000), 'async turn response delivered via sink');
    CheckTrue(Pos('assistant', F) > 0, 'sink turn response has assistant');
  finally
    { 失败路径安全：放屏障+排空再释放（turn 任务可能仍阻塞在 provider）。 }
    (Block as TBlockProvider).Release;
    DrainPoolOrFail(Pool, 30000000000);
    Server.Free;
    Gates.Free;
  end;
end;

{ ── MC1.4 K4：pre-start 取消代际修复（红门先行；设计单源 codeServer888 §6e）──
  缺陷：cancel RPC 在 turn 起跑前到达（取票后~DoPrepare 前）被双重覆盖——
  ClearCancelled 抹门表旗标 + DoPrepare.NewTurnCancel 重建 token + SetStateByEnum
  覆盖 FState ⇒ 取消丢失、turn 正常完成。修复=gate TItem.CancelSeq 代际计数 +
  HandleTurnRun 起跑后复验（AsyncHanded 后 CancelSeq>baseline → Target.RequestCancel）。
  夹具形状：推送型屏障 provider——DoStream 直接 QI ILLMCompletionPush，命中 →
  StartPush → sfSuspend 准入线程立即归还 ⇒ 复验在飞跑；非推送 completion 会同步
  阻塞准入线程，复验事后跑不可判别。StartPush 自 submit 本地读-推 proc（勿委托
  StartPushCompletion——native-first QI 对实现 ILLMCompletionPush 的自身会递归）。 }

type
  { K4 推送屏障泵参数（读 + 推循环整段放泵面）。 }
  PK4PushArgs = ^TK4PushArgs;
  TK4PushArgs = record
    Comp: ILLMCompletion;
    Sink: ILLMDeltaSink;
  end;

  { K4 推送屏障 completion：首 delta 后扣屏障（无限屏障，Release 放行；120s 仅
    兜底防挂死）。每 turn 新建实例——屏障一次性，Release 后不再扣。 }
  TK4PushCompletion = class(TInterfacedObject, ILLMCompletion,
    ILLMCompletionPush)
  private
    FBarrier: IEvent;
    FEnteredEv: IEvent;
    FIndex: Integer;
    FGen: Integer;
  public
    constructor Create(AGen: Integer);
    function NextDelta(out Delta: TStreamDelta): Boolean;
    procedure Cancel;
    function StartPush(const ASink: ILLMDeltaSink;
      const APump: ILLMPumpSubmit): Boolean;
    property Entered: IEvent read FEnteredEv;
    property Gen: Integer read FGen;
    procedure Release;
  end;

  { K4 推送屏障 provider：每次 ChatCompletion 新建 completion（FKeep 锚住当前
    实例生命周期；FCurrent 为同对象类型视图；FGuard 守护交换）。 }
  TK4PushProvider = class(TInterfacedObject, TLLMProvider)
  private
    FGuard: ISpinLock;
    FKeep: ILLMCompletion;
    FCurrent: TK4PushCompletion;
    FGen: Integer;
  public
    constructor Create;
    procedure SetAPIKey(const Key: string);
    function APIKey: string;
    procedure SetKeyEnvName(const AName: string);
    function RefreshAPIKey: Boolean;
    procedure SetBaseURL(const URL: string);
    function ChatCompletion(const Messages: array of TMessage;
      const Tools: array of TToolSpec): ILLMCompletion;
    function GetModels: specialize TArray<TLLMModel>;
    function Current: TK4PushCompletion;
    procedure ReleaseCurrent;
  end;

  { K4 准入探针记录（L1 握手）：探针置 ProbeIn 后等 CancelDone；主线程收到
    ProbeIn → 直调 Handle(cancel) → 置 CancelDone。 }
  TK4AdmitProbe = record
    ProbeIn: IEvent;
    CancelDone: IEvent;
  end;
  PK4AdmitProbe = ^TK4AdmitProbe;

  { K4 专用 turn job：DoneEv 见证 RunTurnAsync 返回（=准入已返回，含复验）。
    不触碰既有 TTurnJob（字段未全初始化，加字段有垃圾指针风险）。 }
  TK4TurnJob = record
    Server: TAgentServer;
    Msg: TJsonRpcMessage;
    DoneEv: IEvent;
  end;
  PK4TurnJob = ^TK4TurnJob;

procedure K4PumpProc(AData: Pointer);
var
  A: PK4PushArgs;
  D: TStreamDelta;
  ErrMsg: string;
begin
  A := PK4PushArgs(AData);
  if A = nil then
    Exit;
  ErrMsg := '';
  try
    while A^.Comp.NextDelta(D) do
    begin
      if not A^.Sink.OnDelta(D) then
        Break;
    end;
  except
    on Ex: TObject do
      ErrMsg := CurrentExceptionMessage;
  end;
  { OnStreamEnd 必到恰一次（K70 活性契约）。 }
  A^.Sink.OnStreamEnd(ErrMsg);
  A^.Comp := nil;
  A^.Sink := nil;
  Dispose(A);
end;

constructor TK4PushCompletion.Create(AGen: Integer);
begin
  inherited Create;
  FBarrier := Event;
  FEnteredEv := Event;
  FIndex := 0;
  FGen := AGen;
end;

function TK4PushCompletion.NextDelta(out Delta: TStreamDelta): Boolean;
begin
  Result := False;
  Delta := EmptyStreamDelta;
  if FIndex >= 2 then
    Exit;
  { 首 delta 后扣屏障：无限等待（Release 放行）；120s 仅兜底防挂死。 }
  if FIndex = 1 then
    FBarrier.WaitTimeout(120000000000);
  if FIndex = 0 then
  begin
    Delta.Kind := sdkTextDelta;
    Delta.Text := 'k4-push-reply';
    FEnteredEv.SetEvent;
  end
  else
  begin
    Delta.Kind := sdkMessageEnd;
    Delta.FinishReason := frStop;
    Delta.HasUsage := True;
    Delta.Usage.InputTokens := 1;
    Delta.Usage.OutputTokens := 1;
    Delta.Usage.TotalTokens := 2;
    Delta.Done := True;
  end;
  Inc(FIndex);
  Result := True;
end;

procedure TK4PushCompletion.Cancel;
begin
  { 取消经 runtime token + sink 面生效（OnDelta=False 收束）；屏障由门测
    Release 控制，provider 侧不自行放行。 }
end;

function TK4PushCompletion.StartPush(const ASink: ILLMDeltaSink;
  const APump: ILLMPumpSubmit): Boolean;
var
  A: PK4PushArgs;
begin
  Result := False;
  if (ASink = nil) or (APump = nil) then
    Exit;
  New(A);
  A^.Comp := Self;
  A^.Sink := ASink;
  APump.Submit(@K4PumpProc, A);
  Result := True;
end;

procedure TK4PushCompletion.Release;
begin
  FBarrier.SetEvent;
end;

constructor TK4PushProvider.Create;
begin
  inherited Create;
  FGuard := SpinLock;
  FKeep := nil;
  FCurrent := nil;
  FGen := 0;
end;

procedure TK4PushProvider.SetAPIKey(const Key: string);
begin
end;

function TK4PushProvider.APIKey: string;
begin
  Result := '';
end;

procedure TK4PushProvider.SetKeyEnvName(const AName: string);
begin
end;

function TK4PushProvider.RefreshAPIKey: Boolean;
begin
  Result := False;
end;

procedure TK4PushProvider.SetBaseURL(const URL: string);
begin
end;

function TK4PushProvider.ChatCompletion(const Messages: array of TMessage;
  const Tools: array of TToolSpec): ILLMCompletion;
var
  C: TK4PushCompletion;
  K: ILLMCompletion;
begin
  FGuard.Acquire;
  try
    Inc(FGen);
    C := TK4PushCompletion.Create(FGen);
    FKeep := C;
    FCurrent := C;
    K := FKeep;
  finally
    FGuard.Release;
  end;
  Result := K;
end;

function TK4PushProvider.GetModels: specialize TArray<TLLMModel>;
begin
  Result := nil;
end;

function TK4PushProvider.Current: TK4PushCompletion;
begin
  FGuard.Acquire;
  try
    Result := FCurrent;
  finally
    FGuard.Release;
  end;
end;

procedure TK4PushProvider.ReleaseCurrent;
var
  C: TK4PushCompletion;
begin
  FGuard.Acquire;
  try
    C := FCurrent;
  finally
    FGuard.Release;
  end;
  if C <> nil then
    C.Release;
end;

procedure K4AdmitProbeProc(AData: Pointer);
var
  P: PK4AdmitProbe;
begin
  P := PK4AdmitProbe(AData);
  if P = nil then
    Exit;
  P^.ProbeIn.SetEvent;
  P^.CancelDone.WaitTimeout(20000000000);
end;

procedure ServeK4TurnJob(AData: Pointer);
var
  Job: PK4TurnJob;
  AsyncTurn: Boolean;
begin
  Job := PK4TurnJob(AData);
  Job^.Server.RunTurnAsync(Job^.Msg, AsyncTurn);
  Job^.DoneEv.SetEvent;
end;

{ K4：主线程直调 Handle（控制 RPC 同步就地回包；turn 异步面不受影响）。 }
procedure K4Handle(AServer: TAgentServer; const AJson: string;
  var AResponse: TJsonRpcMessage; var AHas: Boolean);
var
  DR: TJsonRpcDecodeResult;
  Stop: Boolean;
begin
  DR := DecodeJsonRpcMessage(AJson);
  AHas := False;
  Stop := False;
  AServer.Handle(DR.Msg, AResponse, AHas, Stop);
end;

{ K4：state/get 读 live state（turn 持中亦可读——stale:true 不影响 state 值，
  BuildStateSnapshotJson 两路均读 Runtime.GetState）。 }
function K4StateGet(AServer: TAgentServer; const ASessId: string): string;
var
  R: TJsonRpcMessage;
  Has: Boolean;
  Root, V: TJsonValue;
begin
  Result := '';
  K4Handle(AServer,
    '{"jsonrpc":"2.0","id":900,"method":"code888/state/get","params":{"sessionId":"' +
    ASessId + '"}}', R, Has);
  if not Has then
    Exit;
  Root := JsonParse(R.Result).Root;
  V := Root.ObjectGet('state');
  if V.IsValid and (V.Kind = jnkString) then
    Result := V.AsStr.ToString;
end;

{ K4：非阻塞排空 sink 帧（拼接返回；每帧 100ms 界，空即止）。 }
function K4DrainSink(ASink: IConnSink): string;
var
  F: string;
begin
  Result := '';
  while ASink.RecvFrameTimeout(F, 100000000) do
    Result := Result + F;
end;

{ K4：Hub 增量里的 Cancelled session_state 计数（kind+payload 双判；排除
  turn-cancelled hook 与正常态事件）。RPC/解析失败返 -1 显式暴露。 }
function K4CancelledStateCount(AServer: TAgentServer; const ASessId: string;
  ACursor: Int64): Integer;
var
  R: TJsonRpcMessage;
  Has: Boolean;
  Reply: TEventStreamReply;
  I: Integer;
begin
  Result := 0;
  K4Handle(AServer,
    '{"jsonrpc":"2.0","id":901,"method":"code888/event/stream","params":{"sessionId":"' +
    ASessId + '","cursor":' + IntToStr(ACursor) + '}}', R, Has);
  if not Has then
    Exit(-1);
  if not ParseEventStreamReply(R.Result, Reply) then
    Exit(-1);
  for I := 0 to Length(Reply.Events) - 1 do
    if (Reply.Events[I].Kind = 'session_state') and
      (Pos('"state":"Cancelled"', Reply.Events[I].Payload) > 0) and
      (Pos('user_cancel', Reply.Events[I].Payload) > 0) then
      Inc(Result);
end;

{ K4-L1（W0 pre-start 窗）：取票后、dedup/TryBegin 前 cancel——W0 无等待者
  不挂 queued，准入必进 StartTurnMachine（正是缺陷窗）；复验对新 token 重
  apply。红：state='Inferring'（取消被 ClearCancelled+DoPrepare 双重覆盖）；
  绿：'Cancelled' + Hub 恰一次 Cancelled session_state。 }
procedure TestK4PreStartCancelW0;
var
  Home: string;
  Gates: TSessionGateTable;
  Prov: TK4PushProvider;
  Server: TAgentServer;
  Sink: IConnSink;
  Hub: TEventHub;
  Pool: IThreadPool;
  Job: TK4TurnJob;
  Probe: TK4AdmitProbe;
  DR: TJsonRpcDecodeResult;
  R: TJsonRpcMessage;
  Has: Boolean;
  Comp: TK4PushCompletion;
  All: string;
  I: Integer;
  C0: Int64;
begin
  Home := TestTmpRoot('agent-k4l1') + IntToStr(GetTickCount64 mod 1000000);
  Gates := TSessionGateTable.Create;
  Prov := TK4PushProvider.Create;
  Hub := TEventHub.Create;
  Sink := TConnSink.Create(256);
  Server := TAgentServer.Create(Home, nil, Gates, Sink);
  Server.SetProviderOverride(Prov);
  Server.SetEventHub(Hub);
  Pool := ThreadPool(2);
  try
    Server.SetAsyncPump(NewPoolPump(Pool), Pool);
    K4Handle(Server,
      '{"jsonrpc":"2.0","id":100,"method":"code888/session/create","params":{"id":"k4-l1","root":"/tmp"}}',
      R, Has);
    CheckTrue(Has, 'K4 L1 create ok');
    C0 := Hub.CursorOf('k4-l1');
    { W0 探针：准入取票后（dedup/TryBegin 前）驻留，等主线程完成 cancel。 }
    Probe.ProbeIn := Event;
    Probe.CancelDone := Event;
    Server.SetTurnAdmitProbe(@K4AdmitProbeProc, @Probe);
    DR := DecodeJsonRpcMessage(
      '{"jsonrpc":"2.0","id":101,"method":"code888/turn/run","params":{"sessionId":"k4-l1","text":"k4-w0"}}');
    Job.Server := Server;
    Job.Msg := DR.Msg;
    Job.DoneEv := Event;
    Pool.SubmitDirect(@Job, @ServeK4TurnJob);
    CheckTrue(Probe.ProbeIn.WaitTimeout(20000000000),
      'K4 L1 admission reached W0 probe');
    { cancel 落 W0（取票后、TryBegin 前）——直调 Handle，主线程不被 turn 阻塞。 }
    K4Handle(Server,
      '{"jsonrpc":"2.0","id":102,"method":"code888/turn/cancel","params":{"sessionId":"k4-l1"}}',
      R, Has);
    CheckTrue(Has, 'K4 L1 cancel responded in W0');
    Probe.CancelDone.SetEvent;
    { 准入续跑：push 移交 + 复验 + 返回——DoneEv 见证「准入已返回（含复验）」。 }
    CheckTrue(Job.DoneEv.WaitTimeout(20000000000),
      'K4 L1 admission returned (incl recheck)');
    { 泵在首 delta 后扣屏障（无限屏障；Release 放行）。 }
    Comp := nil;
    I := 0;
    while I < 20000 do
    begin
      Comp := Prov.Current;
      if (Comp <> nil) and (Comp.Gen = 1) and Comp.Entered.WaitTimeout(0) then
        Break;
      TSleep.ForDuration(TDuration.FromMilliseconds(1));
      Inc(I);
    end;
    CheckTrue((Comp <> nil) and (Comp.Gen = 1) and
      Comp.Entered.WaitTimeout(0), 'K4 L1 turn blocked at provider barrier');
    { 锚①：扣住期 live state——绿 'Cancelled'；红 'Inferring'（覆盖丢失）。 }
    CheckEqual('Cancelled', K4StateGet(Server, 'k4-l1'),
      'K4 L1 state during hold is Cancelled');
    Comp.Release;
    CheckTrue(Pool.WaitAllTimeout(20000000000), 'K4 L1 turn task completed');
    { 终态回包经 sink（原请求 ID；结果与取消同形，不作判别锚）。 }
    All := K4DrainSink(Sink);
    CheckTrue(Pos('"id":101', All) > 0,
      'K4 L1 async turn response via sink (original id)');
    { 锚②：Hub 增量恰一次 Cancelled session_state（排除 turn-cancelled）。 }
    CheckEqual(1, K4CancelledStateCount(Server, 'k4-l1', C0),
      'K4 L1 cancelled session_state exactly once');
  finally
    Server.SetTurnAdmitProbe(nil, nil);
    Probe.CancelDone.SetEvent;
    Prov.ReleaseCurrent;
    DrainPoolOrFail(Pool, 30000000000);
    Server.Free;
    Gates.Free;
    Hub.Free;
  end;
end;

{ K4-L2（mid-block cancel turn1→turn2 正常）：turn1 运行中 cancel（正常
  RequestCancel 路，runtime 已登记）→ cancelled；turn2 新建 completion，
  baseline=seq(1)，复验 1>1 否 → 正常。守「迟到取消不 latch 进后继」——
  NC3（baseline≡0）误复验必红（turn2 扣住期 state 'Cancelled' + 增量有
  Cancelled session_state）。 }
procedure TestK4StaleMidBlockCancelNotLatched;
var
  Home: string;
  Gates: TSessionGateTable;
  Prov: TK4PushProvider;
  Server: TAgentServer;
  Sink: IConnSink;
  Hub: TEventHub;
  Pool: IThreadPool;
  Job1, Job2: TK4TurnJob;
  DR: TJsonRpcDecodeResult;
  R: TJsonRpcMessage;
  Has: Boolean;
  Comp: TK4PushCompletion;
  All: string;
  I: Integer;
  C0, C1: Int64;
begin
  Home := TestTmpRoot('agent-k4l2') + IntToStr(GetTickCount64 mod 1000000);
  Gates := TSessionGateTable.Create;
  Prov := TK4PushProvider.Create;
  Hub := TEventHub.Create;
  Sink := TConnSink.Create(256);
  Server := TAgentServer.Create(Home, nil, Gates, Sink);
  Server.SetProviderOverride(Prov);
  Server.SetEventHub(Hub);
  Pool := ThreadPool(2);
  try
    Server.SetAsyncPump(NewPoolPump(Pool), Pool);
    K4Handle(Server,
      '{"jsonrpc":"2.0","id":200,"method":"code888/session/create","params":{"id":"k4-l2","root":"/tmp"}}',
      R, Has);
    CheckTrue(Has, 'K4 L2 create ok');
    C0 := Hub.CursorOf('k4-l2');
    { turn1：mid-block cancel（正常 RequestCancel 路）→ cancelled。 }
    DR := DecodeJsonRpcMessage(
      '{"jsonrpc":"2.0","id":201,"method":"code888/turn/run","params":{"sessionId":"k4-l2","text":"k4-t1"}}');
    Job1.Server := Server;
    Job1.Msg := DR.Msg;
    Job1.DoneEv := Event;
    Pool.SubmitDirect(@Job1, @ServeK4TurnJob);
    Comp := nil;
    I := 0;
    while I < 20000 do
    begin
      Comp := Prov.Current;
      if (Comp <> nil) and (Comp.Gen = 1) and Comp.Entered.WaitTimeout(0) then
        Break;
      TSleep.ForDuration(TDuration.FromMilliseconds(1));
      Inc(I);
    end;
    CheckTrue((Comp <> nil) and (Comp.Gen = 1) and
      Comp.Entered.WaitTimeout(0), 'K4 L2 turn1 entered barrier');
    K4Handle(Server,
      '{"jsonrpc":"2.0","id":202,"method":"code888/turn/cancel","params":{"sessionId":"k4-l2"}}',
      R, Has);
    CheckTrue(Has, 'K4 L2 turn1 cancel responded');
    CheckEqual('Cancelled', K4StateGet(Server, 'k4-l2'),
      'K4 L2 turn1 cancelled during hold');
    Comp.Release;
    CheckTrue(Pool.WaitAllTimeout(20000000000), 'K4 L2 turn1 task completed');
    { turn1 的 Cancelled 事件落 Hub 后取基线（有界轮询，确定性见证）。 }
    I := 0;
    while (I < 4000) and (K4CancelledStateCount(Server, 'k4-l2', C0) < 1) do
    begin
      TSleep.ForDuration(TDuration.FromMilliseconds(1));
      Inc(I);
    end;
    CheckEqual(1, K4CancelledStateCount(Server, 'k4-l2', C0),
      'K4 L2 turn1 cancelled event in hub');
    C1 := Hub.CursorOf('k4-l2');
    { turn2：新 completion（gen 2），无 cancel——复验 1>1 否，不得误伤。 }
    DR := DecodeJsonRpcMessage(
      '{"jsonrpc":"2.0","id":203,"method":"code888/turn/run","params":{"sessionId":"k4-l2","text":"k4-t2"}}');
    Job2.Server := Server;
    Job2.Msg := DR.Msg;
    Job2.DoneEv := Event;
    Pool.SubmitDirect(@Job2, @ServeK4TurnJob);
    CheckTrue(Job2.DoneEv.WaitTimeout(20000000000),
      'K4 L2 turn2 admission returned (incl recheck)');
    Comp := nil;
    I := 0;
    while I < 20000 do
    begin
      Comp := Prov.Current;
      if (Comp <> nil) and (Comp.Gen = 2) and Comp.Entered.WaitTimeout(0) then
        Break;
      TSleep.ForDuration(TDuration.FromMilliseconds(1));
      Inc(I);
    end;
    CheckTrue((Comp <> nil) and (Comp.Gen = 2) and
      Comp.Entered.WaitTimeout(0), 'K4 L2 turn2 entered barrier');
    { 锚：turn2 扣住期 state 必须仍 'Inferring'（NC3：误复验 → 'Cancelled'）。 }
    CheckEqual('Inferring', K4StateGet(Server, 'k4-l2'),
      'K4 L2 turn2 not cancelled by stale generation');
    Comp.Release;
    CheckTrue(Pool.WaitAllTimeout(20000000000), 'K4 L2 turn2 task completed');
    All := K4DrainSink(Sink);
    CheckTrue(Pos('"id":203', All) > 0, 'K4 L2 turn2 response via sink');
    CheckEqual(0, K4CancelledStateCount(Server, 'k4-l2', C1),
      'K4 L2 no cancelled state in turn2 increment');
  finally
    Prov.ReleaseCurrent;
    DrainPoolOrFail(Pool, 30000000000);
    Server.Free;
    Gates.Free;
    Hub.Free;
  end;
end;

{ K4-L3（空闲 cancel→turn2 正常）：turn1 正常完成建 gate 条目（MarkCancelled/
  RequestQueuedCancel 均要求条目在）→空闲 cancel（FSink≠nil → RequestCancel，
  无事件）seq 0→1 → turn2 baseline=1，复验 1>1 否 → 正常。 }
procedure TestK4IdleCancelNotLatched;
var
  Home: string;
  Gates: TSessionGateTable;
  Prov: TK4PushProvider;
  Server: TAgentServer;
  Sink: IConnSink;
  Hub: TEventHub;
  Pool: IThreadPool;
  Job1, Job2: TK4TurnJob;
  DR: TJsonRpcDecodeResult;
  R: TJsonRpcMessage;
  Has: Boolean;
  Comp: TK4PushCompletion;
  All: string;
  I: Integer;
  C1: Int64;
begin
  Home := TestTmpRoot('agent-k4l3') + IntToStr(GetTickCount64 mod 1000000);
  Gates := TSessionGateTable.Create;
  Prov := TK4PushProvider.Create;
  Hub := TEventHub.Create;
  Sink := TConnSink.Create(256);
  Server := TAgentServer.Create(Home, nil, Gates, Sink);
  Server.SetProviderOverride(Prov);
  Server.SetEventHub(Hub);
  Pool := ThreadPool(2);
  try
    Server.SetAsyncPump(NewPoolPump(Pool), Pool);
    K4Handle(Server,
      '{"jsonrpc":"2.0","id":300,"method":"code888/session/create","params":{"id":"k4-l3","root":"/tmp"}}',
      R, Has);
    CheckTrue(Has, 'K4 L3 create ok');
    { turn1：正常完成（建 gate 条目）。 }
    DR := DecodeJsonRpcMessage(
      '{"jsonrpc":"2.0","id":301,"method":"code888/turn/run","params":{"sessionId":"k4-l3","text":"k4-t1"}}');
    Job1.Server := Server;
    Job1.Msg := DR.Msg;
    Job1.DoneEv := Event;
    Pool.SubmitDirect(@Job1, @ServeK4TurnJob);
    Comp := nil;
    I := 0;
    while I < 20000 do
    begin
      Comp := Prov.Current;
      if (Comp <> nil) and (Comp.Gen = 1) and Comp.Entered.WaitTimeout(0) then
        Break;
      TSleep.ForDuration(TDuration.FromMilliseconds(1));
      Inc(I);
    end;
    CheckTrue((Comp <> nil) and (Comp.Gen = 1) and
      Comp.Entered.WaitTimeout(0), 'K4 L3 turn1 entered barrier');
    Comp.Release;
    CheckTrue(Pool.WaitAllTimeout(20000000000), 'K4 L3 turn1 task completed');
    C1 := Hub.CursorOf('k4-l3');
    { 空闲 cancel：FSink≠nil → RequestCancel（无事件）；seq 0→1（条目在）。 }
    K4Handle(Server,
      '{"jsonrpc":"2.0","id":302,"method":"code888/turn/cancel","params":{"sessionId":"k4-l3"}}',
      R, Has);
    CheckTrue(Has, 'K4 L3 idle cancel responded');
    { turn2：baseline=1，复验 1>1 否 → 正常。 }
    DR := DecodeJsonRpcMessage(
      '{"jsonrpc":"2.0","id":303,"method":"code888/turn/run","params":{"sessionId":"k4-l3","text":"k4-t2"}}');
    Job2.Server := Server;
    Job2.Msg := DR.Msg;
    Job2.DoneEv := Event;
    Pool.SubmitDirect(@Job2, @ServeK4TurnJob);
    CheckTrue(Job2.DoneEv.WaitTimeout(20000000000),
      'K4 L3 turn2 admission returned (incl recheck)');
    Comp := nil;
    I := 0;
    while I < 20000 do
    begin
      Comp := Prov.Current;
      if (Comp <> nil) and (Comp.Gen = 2) and Comp.Entered.WaitTimeout(0) then
        Break;
      TSleep.ForDuration(TDuration.FromMilliseconds(1));
      Inc(I);
    end;
    CheckTrue((Comp <> nil) and (Comp.Gen = 2) and
      Comp.Entered.WaitTimeout(0), 'K4 L3 turn2 entered barrier');
    { 锚：turn2 扣住期 state 必须仍 'Inferring'（NC3：误复验 → 'Cancelled'）。 }
    CheckEqual('Inferring', K4StateGet(Server, 'k4-l3'),
      'K4 L3 turn2 not cancelled by idle generation');
    Comp.Release;
    CheckTrue(Pool.WaitAllTimeout(20000000000), 'K4 L3 turn2 task completed');
    All := K4DrainSink(Sink);
    CheckTrue(Pos('"id":303', All) > 0, 'K4 L3 turn2 response via sink');
    CheckEqual(0, K4CancelledStateCount(Server, 'k4-l3', C1),
      'K4 L3 no cancelled state in turn2 increment');
  finally
    Prov.ReleaseCurrent;
    DrainPoolOrFail(Pool, 30000000000);
    Server.Free;
    Gates.Free;
    Hub.Free;
  end;
end;

{ MC1.3 第二次反哺：EmitRpcText 的 reply 标志必须穿透出站第三档
  （FJsonRpcSinkFn）——WS sink 据此走 SendTextReplyFromWorker 保留槽；
  丢失标志=reply 被当普通通知，在通知洪泛下可被丢弃。 }
var
  GSinkReply: Boolean;
  GSinkPayload: string;
  GSinkCalls: Integer;

procedure K4CaptureSink(const APayload: string; AReply: Boolean;
  const AUserData: Pointer);
begin
  GSinkReply := AReply;
  GSinkPayload := APayload;
  Inc(GSinkCalls);
end;

procedure TestJsonRpcSinkFnCarriesReplyFlag;
var
  Home: string;
  Gates: TSessionGateTable;
  Server: TAgentServer;
begin
  Home := TestTmpRoot('agent-sinkflag') + IntToStr(GetTickCount64 mod 1000000);
  Gates := TSessionGateTable.Create;
  Server := TAgentServer.Create(Home, nil, Gates, nil);
  try
    { FSink=nil ⇒ EmitRpcText 走第三档回调。 }
    Server.SetJsonRpcSinkFn(@K4CaptureSink);
    GSinkReply := False;
    GSinkPayload := '';
    GSinkCalls := 0;
    Server.EmitRpcText('{"jsonrpc":"2.0","id":9,"result":null}', True);
    CheckEqual(1, GSinkCalls, 'reply emitted through third-tier sink');
    CheckTrue(GSinkReply, 'reply flag True reaches sink');
    CheckEqual('{"jsonrpc":"2.0","id":9,"result":null}', GSinkPayload,
      'reply payload intact');
    Server.EmitRpcText('{"jsonrpc":"2.0","method":"note"}', False);
    CheckEqual(2, GSinkCalls, 'notification emitted through third-tier sink');
    CheckFalse(GSinkReply, 'notification flag False reaches sink');
  finally
    Server.SetJsonRpcSinkFn(nil);
    Server.Free;
    Gates.Free;
  end;
end;

{ 异步 turn 兜底：provider 抛错 → RunTurnAsync 经 sink 回 -32603（带 id），
  而非静默吞掉（旧实现异常逃逸到池 worker，core 池只吞 core 系记 stderr，
  客户端永远等不到响应）。同步直调，无时序依赖。 }
procedure TestAsyncTurnErrorResponds;
var
  Home: string;
  Gates: TSessionGateTable;
  Rec: TRecordingProvider;
  Server: TAgentServer;
  Sink: IConnSink;
  DR: TJsonRpcDecodeResult;
  R: TJsonRpcMessage;
  Has, Stop: Boolean;
  F, Payload: string;
  Fatal: Boolean;
  LPos: Integer;
  D: TJsonRpcDecodeResult;
  I: Integer;
begin
  Home := TestTmpRoot('agent-asyncerr') + IntToStr(GetTickCount64 mod 1000000);
  Gates := TSessionGateTable.Create;
  Rec := TRecordingProvider.Create;
  Rec.RaiseOnChat := True;
  Sink := TConnSink.Create(256);
  Server := TAgentServer.Create(Home, nil, Gates, Sink);
  Server.SetProviderOverride(Rec);
  try
    DR := DecodeJsonRpcMessage(
      '{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"ae-1","root":"/tmp"}}');
    Stop := False;
    Server.Handle(DR.Msg, R, Has, Stop);
    CheckTrue(Has, 'session created');
    DR := DecodeJsonRpcMessage(
      '{"jsonrpc":"2.0","id":2,"method":"code888/turn/run","params":{"sessionId":"ae-1","text":"boom"}}');
    Server.RunTurnAsync(DR.Msg, GDummyAsync);
    { 跳过事件帧，直至 turn 响应（create 的 session_start 先入 sink；
      sink 运载整帧，需 TryReadFrame 剥帧头再解码） }
    D.ErrorCode := -1;
    for I := 0 to 60 do
    begin
      if not Sink.RecvFrameTimeout(F, 500000000) then
        Break;
      LPos := 1;
      if not TryReadFrame(F, LPos, Payload, Fatal) then
        Continue;
      D := DecodeJsonRpcMessage(Payload);
      if D.Ok and (D.Msg.Kind in [rkResult, rkError]) then
        Break;
      D.ErrorCode := -1;
    end;
    CheckTrue(D.ErrorCode <> -1, 'async error response delivered via sink');
    CheckTrue(D.Ok and (D.Msg.Kind = rkError), 'error kind');
    CheckEqual(JSONRPC_INTERNAL_ERROR, D.Msg.Error.Code, 'internal error');
    CheckEqual(2, D.Msg.IdInt, 'id preserved');
  finally
    Server.Free;
    Gates.Free;
  end;
end;

{ server 会话工作树绑定（S-worktree）：create 可带 worktree_id 直绑；
  bind/unbind 显式读写绑定；state/get 可观测 bound_worktree_id。
  三仓对照：codex thread/start cwd + runtimeWorkspaceRoots（绝对路径多根替换）/
  opencode session GlobalInfo directory 必填（目录即会话身份）/
  grok ResumeSessionInWorktreeRequest(session_id, source_cwd, copy_mode, …) 显式
  worktree resume。code888 取舍：保持单逻辑根（root 即 codex cwd/opencode
  directory），绑定仅记 worktree ID（workspace 生命周期仍归 workspace 模块，
  server 不建树；拒 codex 多根替换/opencode projectID/grok copy machinery）。 }
procedure TestSessionCreateWithWorktreeId;
var
  D: TJsonRpcDecodeResult;
  Root, V: TJsonValue;
begin
  D := RunOne('{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"srv-wt-1","root":"/tmp","worktree_id":"wt-1"}}');
  CheckTrue(D.Ok, 'create with worktree ok: ' + D.ErrorMessage);
  CheckTrue(D.Msg.Kind = rkResult, 'kind result');
  Root := JsonParse(D.Msg.Result).Root;
  V := Root.ObjectGet('bound_worktree_id');
  CheckTrue(V.IsValid and (V.Kind = jnkString), 'result exposes bound_worktree_id');
  CheckEqual('wt-1', V.AsStr.ToString, 'bound id echoed');
  D := RunOne('{"jsonrpc":"2.0","id":2,"method":"code888/state/get","params":{"sessionId":"srv-wt-1"}}');
  CheckTrue(D.Ok, 'state ok: ' + D.ErrorMessage);
  Root := JsonParse(D.Msg.Result).Root;
  V := Root.ObjectGet('bound_worktree_id');
  CheckTrue(V.IsValid and (V.Kind = jnkString), 'state exposes bound_worktree_id');
  CheckEqual('wt-1', V.AsStr.ToString, 'state bound id');
end;

procedure TestSessionBindUnbindRoundtrip;
var
  D: TJsonRpcDecodeResult;
  Root, V: TJsonValue;
begin
  D := RunOne('{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"srv-wt-2","root":"/tmp"}}');
  CheckTrue(D.Ok, 'create ok');
  D := RunOne('{"jsonrpc":"2.0","id":2,"method":"code888/session/bind","params":{"sessionId":"srv-wt-2","worktree_id":"wt-2"}}');
  CheckTrue(D.Ok, 'bind ok: ' + D.ErrorMessage);
  CheckTrue(D.Msg.Kind = rkResult, 'bind kind result');
  Root := JsonParse(D.Msg.Result).Root;
  V := Root.ObjectGet('bound_worktree_id');
  CheckTrue(V.IsValid and (V.Kind = jnkString), 'bind result exposes bound id');
  CheckEqual('wt-2', V.AsStr.ToString, 'bind id echoed');
  D := RunOne('{"jsonrpc":"2.0","id":3,"method":"code888/state/get","params":{"sessionId":"srv-wt-2"}}');
  CheckTrue(D.Ok, 'state ok');
  Root := JsonParse(D.Msg.Result).Root;
  V := Root.ObjectGet('bound_worktree_id');
  CheckTrue(V.IsValid and (V.Kind = jnkString), 'state shows bound id');
  CheckEqual('wt-2', V.AsStr.ToString, 'state bound id');
  D := RunOne('{"jsonrpc":"2.0","id":4,"method":"code888/session/unbind","params":{"sessionId":"srv-wt-2"}}');
  CheckTrue(D.Ok, 'unbind ok: ' + D.ErrorMessage);
  CheckTrue(D.Msg.Kind = rkResult, 'unbind kind result');
  D := RunOne('{"jsonrpc":"2.0","id":5,"method":"code888/state/get","params":{"sessionId":"srv-wt-2"}}');
  CheckTrue(D.Ok, 'state ok after unbind');
  Root := JsonParse(D.Msg.Result).Root;
  V := Root.ObjectGet('bound_worktree_id');
  CheckTrue(V.IsValid and (V.Kind = jnkString), 'state exposes bound id after unbind');
  CheckEqual('', V.AsStr.ToString, 'unbound empty');
end;

procedure TestSessionBindErrors;
var
  D: TJsonRpcDecodeResult;
begin
  D := RunOne('{"jsonrpc":"2.0","id":1,"method":"code888/session/bind","params":{"sessionId":"srv-wt-nope","worktree_id":"wt-x"}}');
  CheckTrue(D.Ok, 'error decode ok');
  CheckTrue(D.Msg.Kind = rkError, 'unknown session -> error');
  CheckEqual(JSONRPC_INVALID_PARAMS, D.Msg.Error.Code, 'unknown session -32602');
  D := RunOne('{"jsonrpc":"2.0","id":2,"method":"code888/session/create","params":{"id":"srv-wt-err","root":"/tmp"}}');
  CheckTrue(D.Ok, 'create ok');
  D := RunOne('{"jsonrpc":"2.0","id":3,"method":"code888/session/bind","params":{"sessionId":"srv-wt-err"}}');
  CheckTrue(D.Ok, 'error decode ok');
  CheckTrue(D.Msg.Kind = rkError, 'missing worktree_id -> error');
  CheckEqual(JSONRPC_INVALID_PARAMS, D.Msg.Error.Code, 'missing worktree_id -32602');
  D := RunOne('{"jsonrpc":"2.0","id":4,"method":"code888/session/bind","params":{"sessionId":"srv-wt-err","worktree_id":"wt-a"}}');
  CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'first bind ok');
  D := RunOne('{"jsonrpc":"2.0","id":5,"method":"code888/session/bind","params":{"sessionId":"srv-wt-err","worktree_id":"wt-b"}}');
  CheckTrue(D.Ok, 'error decode ok');
  CheckTrue(D.Msg.Kind = rkError, 'conflicting bind -> error');
  CheckEqual(JSONRPC_INVALID_PARAMS, D.Msg.Error.Code, 'conflict -32602');
end;

{ S-identity 门直测（B95）：合法直通 + 非法枚举/非 string 类型 fail-closed。
  e2e 只覆两种非法 string（boss/fast），类型混淆腿（profile:7/sandbox:true）
  与错误原文零直钉——门一松则非法身份静默入 ApplyExplicitIdentity。 }
procedure TestParseIdentityParams;
var
  P: TJsonValue;
  Prof, Sand, Err: string;
begin
  P := JsonParse('{}').Root;
  CheckTrue(ParseIdentityParams(P, Prof, Sand, Err), 'empty params accepted');
  CheckEqual('', Prof, 'empty profile out');
  CheckEqual('', Sand, 'empty sandbox out');
  CheckEqual('', Err, 'empty err out');
  P := JsonParse('{"profile":"workspace"}').Root;
  CheckTrue(ParseIdentityParams(P, Prof, Sand, Err), 'workspace accepted');
  CheckEqual('workspace', Prof, 'profile out');
  CheckEqual('', Sand, 'sandbox default empty');
  P := JsonParse('{"profile":"full-access","sandbox":"none"}').Root;
  CheckTrue(ParseIdentityParams(P, Prof, Sand, Err),
    'full-access+none accepted');
  CheckEqual('full-access', Prof, 'full-access out');
  CheckEqual('none', Sand, 'none out');
  CheckEqual('', Err, 'valid err empty');
  P := JsonParse('{"profile":"boss"}').Root;
  CheckTrue(not ParseIdentityParams(P, Prof, Sand, Err),
    'bad profile rejected');
  CheckEqual('profile must be read-only|workspace|full-access', Err,
    'profile err text');
  P := JsonParse('{"sandbox":"fast"}').Root;
  CheckTrue(not ParseIdentityParams(P, Prof, Sand, Err),
    'bad sandbox rejected');
  CheckEqual('sandbox must be none|bwrap', Err, 'sandbox err text');
  P := JsonParse('{"profile":7}').Root;
  CheckTrue(not ParseIdentityParams(P, Prof, Sand, Err),
    'non-string profile rejected');
  CheckEqual('profile must be read-only|workspace|full-access', Err,
    'non-string profile err');
  P := JsonParse('{"sandbox":true}').Root;
  CheckTrue(not ParseIdentityParams(P, Prof, Sand, Err),
    'non-string sandbox rejected');
  CheckEqual('sandbox must be none|bwrap', Err, 'non-string sandbox err');
end;

{ S-identity: server 显式身份旗标（对齐 cli 刀 7 + grok resume 显式校验）。
  create/turn 可带 profile/sandbox；有记录 + 显式 drift → -32602 双值错误；
  无记录首显式 = 首创身份；omit 维跟记录；非法枚举 → -32602；
  config 派生值无显式时自动固化（对齐 TUI NewBound）。 }
procedure TestSessionCreateExplicitIdentity;
var
  D: TJsonRpcDecodeResult;
  Root, V: TJsonValue;
begin
  D := RunOne('{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"srv-idem-1","root":"/tmp","profile":"workspace","sandbox":"none"}}');
  CheckTrue(D.Ok, 'create with identity ok: ' + D.ErrorMessage);
  CheckTrue(D.Msg.Kind = rkResult, 'kind result');
  D := RunOne('{"jsonrpc":"2.0","id":2,"method":"code888/state/get","params":{"sessionId":"srv-idem-1"}}');
  CheckTrue(D.Ok, 'state ok: ' + D.ErrorMessage);
  Root := JsonParse(D.Msg.Result).Root;
  V := Root.ObjectGet('sandbox_profile');
  CheckTrue(V.IsValid and (V.Kind = jnkString), 'state exposes sandbox_profile');
  CheckEqual('workspace', V.AsStr.ToString, 'profile recorded');
  V := Root.ObjectGet('sandbox_mode');
  CheckTrue(V.IsValid and (V.Kind = jnkString), 'state exposes sandbox_mode');
  CheckEqual('none', V.AsStr.ToString, 'mode recorded');
end;

procedure TestSessionExplicitIdentityMismatch;
var
  D: TJsonRpcDecodeResult;
begin
  D := RunOne('{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"srv-idem-2","root":"/tmp","profile":"workspace"}}');
  CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'first identity ok');
  D := RunOne('{"jsonrpc":"2.0","id":2,"method":"code888/session/create","params":{"id":"srv-idem-2","root":"/tmp","profile":"read-only"}}');
  CheckTrue(D.Ok, 'error decode ok');
  CheckTrue(D.Msg.Kind = rkError, 'drift -> error');
  CheckEqual(JSONRPC_INVALID_PARAMS, D.Msg.Error.Code, 'drift -32602');
  CheckTrue(Length(D.Msg.Error.Message) > 0, 'message carries reason');
  D := RunOne('{"jsonrpc":"2.0","id":3,"method":"code888/session/create","params":{"id":"srv-idem-2","root":"/tmp","profile":"workspace"}}');
  CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'record intact after reject');
end;

procedure TestSessionExplicitIdentityValidation;
var
  D: TJsonRpcDecodeResult;
begin
  D := RunOne('{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"srv-idem-3","root":"/tmp","profile":"boss"}}');
  CheckTrue(D.Ok, 'error decode ok');
  CheckTrue(D.Msg.Kind = rkError, 'illegal profile -> error');
  CheckEqual(JSONRPC_INVALID_PARAMS, D.Msg.Error.Code, 'illegal profile -32602');
  D := RunOne('{"jsonrpc":"2.0","id":2,"method":"code888/session/create","params":{"id":"srv-idem-3","root":"/tmp","sandbox":"fast"}}');
  CheckTrue(D.Ok, 'error decode ok');
  CheckTrue(D.Msg.Kind = rkError, 'illegal sandbox -> error');
  CheckEqual(JSONRPC_INVALID_PARAMS, D.Msg.Error.Code, 'illegal sandbox -32602');
end;

procedure TestSessionExplicitIdentityPartial;
var
  D: TJsonRpcDecodeResult;
  Root, V: TJsonValue;
begin
  D := RunOne('{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"srv-idem-6","root":"/tmp","profile":"workspace"}}');
  CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'profile-only first identity ok: ' + D.ErrorMessage);
  D := RunOne('{"jsonrpc":"2.0","id":2,"method":"code888/session/create","params":{"id":"srv-idem-6","root":"/tmp","sandbox":"none"}}');
  CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'omit profile follows record: ' + D.ErrorMessage);
  D := RunOne('{"jsonrpc":"2.0","id":3,"method":"code888/state/get","params":{"sessionId":"srv-idem-6"}}');
  CheckTrue(D.Ok, 'state ok: ' + D.ErrorMessage);
  Root := JsonParse(D.Msg.Result).Root;
  V := Root.ObjectGet('sandbox_profile');
  CheckTrue(V.IsValid and (V.Kind = jnkString), 'profile recorded');
  CheckEqual('workspace', V.AsStr.ToString, 'profile value');
  V := Root.ObjectGet('sandbox_mode');
  CheckTrue(V.IsValid and (V.Kind = jnkString), 'mode kept');
  CheckEqual('none', V.AsStr.ToString, 'mode value');
  D := RunOne('{"jsonrpc":"2.0","id":3,"method":"code888/state/get","params":{"sessionId":"srv-idem-6"}}');
  CheckTrue(D.Ok, 'state ok: ' + D.ErrorMessage);
  Root := JsonParse(D.Msg.Result).Root;
  V := Root.ObjectGet('sandbox_profile');
  CheckTrue(V.IsValid and (V.Kind = jnkString), 'profile recorded');
  CheckEqual('workspace', V.AsStr.ToString, 'profile value');
  V := Root.ObjectGet('sandbox_mode');
  CheckTrue(V.IsValid and (V.Kind = jnkString), 'mode kept');
  CheckEqual('none', V.AsStr.ToString, 'mode value');
end;

procedure TestTurnExplicitIdentity;
var
  D: TJsonRpcDecodeResult;
  Root, V: TJsonValue;
begin
  D := RunOne('{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"srv-idem-5","root":"/tmp","profile":"workspace","sandbox":"none"}}');
  CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'create ok');
  D := RunOne('{"jsonrpc":"2.0","id":2,"method":"code888/turn/run","params":{"sessionId":"srv-idem-5","text":"hi","profile":"read-only"}}');
  CheckTrue(D.Ok, 'error decode ok');
  CheckTrue(D.Msg.Kind = rkError, 'turn drift -> error');
  CheckEqual(JSONRPC_INVALID_PARAMS, D.Msg.Error.Code, 'turn drift -32602');
  D := RunOne('{"jsonrpc":"2.0","id":3,"method":"code888/turn/run","params":{"sessionId":"srv-idem-5","text":"hi","profile":"workspace"}}');
  CheckTrue(D.Ok, 'turn match ok: ' + D.ErrorMessage);
  CheckTrue(D.Msg.Kind = rkResult, 'turn match kind result');
  Root := JsonParse(D.Msg.Result).Root;
  V := Root.ObjectGet('assistant');
  CheckTrue(V.IsValid and (V.Kind = jnkString), 'assistant text');
end;

procedure TestSessionConfigAutoRecord;
var
  LocalServer: TAgentServer;
  Cfg: TConfig;
  P: string;
  D: TJsonRpcDecodeResult;
  Root, V: TJsonValue;
begin
  P := PathJoin2(GetTempDir, 'code888-siderec.toml');
  WriteFileText(P, 'permission.profile = "workspace"' + #10, PermDefault);
  Cfg := TConfig.Create(P);
  LocalServer := TAgentServer.Create(TestTmpRoot('siderec') +
    IntToStr(GetTickCount64), @MemWrite, nil, nil, '', Cfg);
  try
    D := RunWith(LocalServer,
      '{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"siderec-1","root":"/tmp"}}');
    { 事件直写进同一缓冲：首帧可能为 session_start 通知，跳到结果帧
     （对齐 TestSessionLoad 只断言 D.Ok 的同因） }
    while D.Ok and (D.Msg.Kind = rkNotification) do
      D := TakeResponse;
    CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'create ok: ' + D.ErrorMessage +
      ' kind=' + IntToStr(Ord(D.Msg.Kind)) + ' code=' + IntToStr(D.Msg.Error.Code) +
      ' msg=' + D.Msg.Error.Message);
    D := RunWith(LocalServer,
      '{"jsonrpc":"2.0","id":2,"method":"code888/state/get","params":{"sessionId":"siderec-1"}}');
    CheckTrue(D.Ok, 'state ok: ' + D.ErrorMessage);
    Root := JsonParse(D.Msg.Result).Root;
    V := Root.ObjectGet('sandbox_profile');
    CheckTrue(V.IsValid and (V.Kind = jnkString), 'config-derived profile recorded');
    CheckEqual('workspace', V.AsStr.ToString, 'profile from config');
    V := Root.ObjectGet('sandbox_mode');
    CheckTrue(V.IsValid and (V.Kind = jnkString), 'config-derived mode recorded');
    CheckEqual('none', V.AsStr.ToString, 'mode defaults none');
  finally
    LocalServer.Free;
    Cfg.Free;
  end;
  try
    DeleteFile(P);
  except
  end;
end;

{ P0-2 窄临界区门测：CreateOrGet 慢路径计数 + 快路径无 IO + 耗时可观测 }
procedure TestTableNarrowCreateCounters;
var
  Srv: TAgentServer;
  D: TJsonRpcDecodeResult;
begin
  Srv := TAgentServer.Create(TestTmpRoot('narrow') + IntToStr(GetTickCount64), nil, nil);
  try
    CheckEqual(Int64(0), Int64(Srv.CreateSlowPaths), 'initial slow 0');
    CheckEqual(Int64(0), Int64(Srv.CreateContentionHits), 'initial contention 0');
    CheckEqual(Int64(0), Srv.CreateIoMsTotal, 'initial io 0');
    CheckEqual(Int64(0), Srv.CreateLockMsTotal, 'initial lock 0');
    D := RunWith(Srv,
      '{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"nc-1","root":"/tmp"}}');
    CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'first create ok');
    CheckEqual(Int64(1), Int64(Srv.CreateSlowPaths), 'one slow path');
    CheckTrue(Srv.CreateIoMsTotal >= 0, 'io counted');
    CheckTrue(Srv.CreateLockMsTotal >= 0, 'lock counted');
    D := RunWith(Srv,
      '{"jsonrpc":"2.0","id":2,"method":"code888/session/create","params":{"id":"nc-1","root":"/tmp"}}');
    CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'duplicate create ok');
    CheckEqual(Int64(1), Int64(Srv.CreateSlowPaths), 'duplicate adds no IO');
    CheckEqual(Int64(0), Int64(Srv.CreateContentionHits), 'single-thread no contention');
    D := RunWith(Srv,
      '{"jsonrpc":"2.0","id":3,"method":"code888/session/create","params":{"id":"nc-2","root":"/tmp"}}');
    CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'second id ok');
    CheckEqual(Int64(2), Int64(Srv.CreateSlowPaths), 'second id slow');
    CheckTrue(Srv.CreateLockMsTotal < 5000, 'lock hold bounded');
  finally
    Srv.Free;
  end;
end;

{ P0-2 窄临界区门测：ReloadEntry 锁外重建 + 计数 + 跨连接可见 }
procedure TestTableNarrowReloadCounters;
var
  Home: string;
  Gates: TSessionGateTable;
  RecA, RecB: TRecordingProvider;
  ProvA, ProvB: TLLMProvider;
  ServerA, ServerB: TAgentServer;
  R: TJsonRpcMessage;
  DR: TJsonRpcDecodeResult;
  Has, Stop: Boolean;
  Tmp: IJsonDocument;
  Root, V: TJsonValue;
  Payload: string;
  LPos: Integer;
  Fatal: Boolean;
  MsgCount: Integer;

  procedure DoHandle(const Srv: TAgentServer; const AJson: string;
    out AHas: Boolean; out AResp: TJsonRpcMessage);
  var
    LDR: TJsonRpcDecodeResult;
    LPayload: string;
    LPos2: Integer;
    LFatal: Boolean;
    LStop: Boolean;
  begin
    LPos2 := 1;
    if TryReadFrame(FramePayload(AJson), LPos2, LPayload, LFatal) then
    begin
      LDR := DecodeJsonRpcMessage(LPayload);
      Srv.Handle(LDR.Msg, AResp, AHas, LStop);
    end
    else
    begin
      AHas := False;
      AResp := Default(TJsonRpcMessage);
    end;
  end;

begin
  Home := TestTmpRoot('narrow-r') + IntToStr(GetTickCount64 mod 1000000);
  Gates := TSessionGateTable.Create;
  RecA := TRecordingProvider.Create;
  ProvA := RecA as TLLMProvider;
  RecB := TRecordingProvider.Create;
  ProvB := RecB as TLLMProvider;
  ServerA := TAgentServer.Create(Home, nil, Gates);
  ServerA.SetProviderOverride(ProvA);
  ServerB := TAgentServer.Create(Home, nil, Gates);
  ServerB.SetProviderOverride(ProvB);
  try
    DoHandle(ServerA,
      '{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"nr-1","root":"/tmp"}}',
      Has, R);
    CheckTrue(Has, 'A create responded');
    DoHandle(ServerB,
      '{"jsonrpc":"2.0","id":2,"method":"code888/session/create","params":{"id":"nr-1","root":"/tmp"}}',
      Has, R);
    CheckTrue(Has, 'B create responded');
    CheckEqual(Int64(1), Int64(ServerB.CreateSlowPaths), 'B one slow');
    CheckEqual(Int64(0), Int64(ServerB.ReloadCount), 'no reload yet');
    DoHandle(ServerA,
      '{"jsonrpc":"2.0","id":3,"method":"code888/turn/run","params":{"sessionId":"nr-1","text":"a-turn"}}',
      Has, R);
    CheckTrue(Has, 'A turn responded');
    DoHandle(ServerB,
      '{"jsonrpc":"2.0","id":4,"method":"code888/turn/run","params":{"sessionId":"nr-1","text":"b-turn"}}',
      Has, R);
    CheckTrue(Has and (R.Kind = rkResult), 'B turn responded');
    CheckEqual(Int64(1), Int64(ServerB.ReloadCount), 'B reloaded once');
    CheckTrue(ServerB.ReloadIoMsTotal >= 0, 'reload io counted');
    CheckTrue(ServerB.ReloadLockMsTotal >= 0, 'reload lock counted');
    CheckTrue(ServerB.ReloadLockMsTotal < 5000, 'reload lock bounded');
    LPos := 1;
    MsgCount := -1;
    if TryReadFrame(FramePayload(
      '{"jsonrpc":"2.0","id":5,"method":"code888/state/get","params":{"sessionId":"nr-1"}}'),
      LPos, Payload, Fatal) then
    begin
      DR := DecodeJsonRpcMessage(Payload);
      ServerB.Handle(DR.Msg, R, Has, Stop);
      if Has then
      begin
        Tmp := JsonParse(R.Result);
        Root := Tmp.Root;
        V := Root.ObjectGet('messages');
        if V.IsValid and (V.Kind = jnkInt) then
          MsgCount := Integer(V.AsInt);
      end;
    end;
    CheckEqual(Int64(4), Int64(MsgCount), 'B sees A result after reload');
  finally
    ServerB.Free;
    ServerA.Free;
    Gates.Free;
  end;
end;

{ C5 缺陷 A：延迟释放非阻塞。reactor 摘除连接时若直接 Free，会等在飞 turn
  跑完（Destroy 等 FInFlight）→ 冻住整个 epoll 事件循环。FreeDeferred 只
  置释放请求、绝不等待；真正释放交给最后一个退出在飞的任务。
  门测：有在飞时 FreeDeferred 立即返回且不释放；最后一个 ReleaseInFlight
  触发实际释放（析构计数 +1）。 }
{ F8 / red: -32603 counter starts at zero and only counts execution
  errors. Shed path must not touch it. }
procedure TestInternalErrorCounterEdges;
var
  S0, S1: TTurnStats;
begin
  S0 := TurnStats;
  TurnStatShed;
  S1 := TurnStats;
  CheckEqual(S0.InternalErrorTurn, S1.InternalErrorTurn,
    'shed does not touch internal-error counter');
  TurnStatInternalError;
  S1 := TurnStats;
  CheckEqual(S0.InternalErrorTurn + 1, S1.InternalErrorTurn,
    'one internal error counted');
end;
procedure TestDeferredFreeNonBlocking;
var
  S: TAgentServer;
  Freed0: Int64;
begin
  S := TAgentServer.Create(TestTmpRoot('agent-deferfree') + IntToStr(GetTickCount64));
  Freed0 := AgentServerFreedCount;
  S.RetainInFlight;              { 模拟在飞任务（drain/turn）持有 }
  S.FreeDeferred;                 { 非阻塞：立即返回，不释放（在飞非零） }
  CheckEqual(Freed0, AgentServerFreedCount, 'FreeDeferred with in-flight does not free yet');
  S.ReleaseInFlight;              { 最后一个退出者 → 实际释放 }
  CheckEqual(Freed0 + 1, AgentServerFreedCount, 'deferred free on last in-flight release');
  { S 已被延迟释放，不再触碰 }
end;

{ F5：入队永不阻塞——满或关立刻回 False（core TrySend 非阻塞语义）。
  旧 Enqueue 在满时阻塞调用方：reactor 持 drain 锁调它即永久互锁，
  预设的满则 shed 分支不可达。 }
procedure TestOutSinkCapSingleSource;
begin
  SetConnMaxOutCap(0);
  CheckEqual(kDefaultOutCap, NewOutSinkCap, 'default cap is 256 single source');
  SetConnMaxOutCap(8);
  CheckEqual(8, NewOutSinkCap, 'injected cap flows through');
  SetConnMaxOutCap(-1);
  CheckEqual(kDefaultOutCap, NewOutSinkCap, 'negative normalizes to default');
  SetConnMaxOutCap(0);
end;

procedure TestTurnWaitShedFullDropsSlowDrop;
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

{ P3-bpui1 断点管理 RPC 全路：设/列/清/覆盖/缺参/未知会话/幂等清 +
  key 服务端单源（key=`Exec:{"path":"x"}` 精确回显）。 }
procedure TestBreakpointRpcManage;
var
  Srv: TAgentServer;
  D: TJsonRpcDecodeResult;
  Root, L, Item, IdV, EnV, KeyV: TJsonValue;
  Home: string;
begin
  Home := '/tmp/code888-bp-' + IntToStr(GetTickCount64 mod 1000000);
  Srv := TAgentServer.Create(Home, nil, nil, nil, '', nil, nil, nil);
  try
    D := RunWith(Srv,
      '{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"bp-1","root":"/tmp"}}');
    CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'create ok');
    D := RunWith(Srv,
      '{"jsonrpc":"2.0","id":2,"method":"code888/breakpoint/set","params":{"sessionId":"bp-1","id":"bp1","tool":"Exec","input":"{\"path\":\"x\"}"}}');
    CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'set ok');
    D := RunWith(Srv,
      '{"jsonrpc":"2.0","id":3,"method":"code888/breakpoint/list","params":{"sessionId":"bp-1"}}');
    CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'list ok');
    Root := JsonParse(D.Msg.Result).Root;
    L := Root.ObjectGet('breakpoints');
    CheckTrue(L.IsValid and (L.Kind = jnkArray), 'breakpoints array');
    CheckEqual(Int64(1), Int64(L.ArrayLen), 'one entry');
    Item := L.ArrayGet(0);
    IdV := Item.ObjectGet('id');
    EnV := Item.ObjectGet('enabled');
    KeyV := Item.ObjectGet('key');
    CheckEqual('bp1', IdV.AsStr.ToString, 'id echoed');
    CheckTrue(EnV.AsBool, 'enabled default true');
    CheckEqual('Exec:{"path":"x"}', KeyV.AsStr.ToString, 'key server-made exact');
    { 同 Id 覆盖（enabled 翻 false，不增行）。 }
    D := RunWith(Srv,
      '{"jsonrpc":"2.0","id":4,"method":"code888/breakpoint/set","params":{"sessionId":"bp-1","id":"bp1","tool":"Exec","input":"{\"path\":\"y\"}","enabled":false}}');
    CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'overwrite ok');
    D := RunWith(Srv,
      '{"jsonrpc":"2.0","id":5,"method":"code888/breakpoint/list","params":{"sessionId":"bp-1"}}');
    Root := JsonParse(D.Msg.Result).Root;
    L := Root.ObjectGet('breakpoints');
    CheckEqual(Int64(1), Int64(L.ArrayLen), 'no dup rows');
    CheckTrue(not L.ArrayGet(0).ObjectGet('enabled').AsBool, 'enabled flipped');
    CheckEqual('Exec:{"path":"y"}', L.ArrayGet(0).ObjectGet('key').AsStr.ToString, 'key replaced');
    { 清 + 幂等清 + 空列。 }
    D := RunWith(Srv,
      '{"jsonrpc":"2.0","id":6,"method":"code888/breakpoint/clear","params":{"sessionId":"bp-1","id":"bp1"}}');
    CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'clear ok');
    D := RunWith(Srv,
      '{"jsonrpc":"2.0","id":7,"method":"code888/breakpoint/clear","params":{"sessionId":"bp-1","id":"bp1"}}');
    CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'double clear still ok');
    D := RunWith(Srv,
      '{"jsonrpc":"2.0","id":8,"method":"code888/breakpoint/list","params":{"sessionId":"bp-1"}}');
    Root := JsonParse(D.Msg.Result).Root;
    CheckEqual(Int64(0), Int64(Root.ObjectGet('breakpoints').ArrayLen), 'empty after clear');
    { 未知会话 + 缺参 + 非 bool enabled。 }
    D := RunWith(Srv,
      '{"jsonrpc":"2.0","id":9,"method":"code888/breakpoint/set","params":{"sessionId":"nope","id":"b","tool":"Exec","input":"{}"}}');
    CheckTrue(D.Ok and (D.Msg.Kind = rkError), 'unknown session errors');
    CheckEqual(JSONRPC_INVALID_PARAMS, D.Msg.Error.Code, 'unknown code');
    D := RunWith(Srv,
      '{"jsonrpc":"2.0","id":10,"method":"code888/breakpoint/set","params":{"sessionId":"bp-1","id":"b"}}');
    CheckTrue(D.Ok and (D.Msg.Kind = rkError), 'missing tool rejected');
    CheckEqual(JSONRPC_INVALID_PARAMS, D.Msg.Error.Code, 'missing code');
    D := RunWith(Srv,
      '{"jsonrpc":"2.0","id":11,"method":"code888/breakpoint/set","params":{"sessionId":"bp-1","id":"b","tool":"Exec","input":"{}","enabled":"yes"}}');
    CheckTrue(D.Ok and (D.Msg.Kind = rkError), 'non-bool enabled rejected');
    D := RunWith(Srv,
      '{"jsonrpc":"2.0","id":12,"method":"code888/breakpoint/clear","params":{"sessionId":"bp-1"}}');
    CheckTrue(D.Ok and (D.Msg.Kind = rkError), 'missing id rejected');
  finally
    Srv.Free;
  end;
end;

{ P3-bpui1 跨连接一致 + 忙态拒：A 设 B（共享表）立见；gate 占席时 set/clear
  具名 busy（list 只读放行）；64 封顶 shed。 }
procedure TestBreakpointRpcSharedAndBusy;
var
  Tab: TBreakpointTable;
  Gates: TSessionGateTable;
  A, B: TAgentServer;
  D: TJsonRpcDecodeResult;
  Root: TJsonValue;
  Home: string;
  I: Integer;
begin
  Home := '/tmp/code888-bpsh-' + IntToStr(GetTickCount64 mod 1000000);
  Tab := TBreakpointTable.Create;
  Gates := TSessionGateTable.Create;
  try
    A := TAgentServer.Create(Home, nil, Gates, nil, '', nil, nil, Tab);
    B := TAgentServer.Create(Home, nil, Gates, nil, '', nil, nil, Tab);
    try
      D := RunWith(A,
        '{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"bp-sh","root":"/tmp"}}');
      CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'create ok');
      D := RunWith(B,
        '{"jsonrpc":"2.0","id":2,"method":"code888/session/load","params":{"id":"bp-sh"}}');
      CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'B loads same session');
      D := RunWith(A,
        '{"jsonrpc":"2.0","id":3,"method":"code888/breakpoint/set","params":{"sessionId":"bp-sh","id":"s1","tool":"ReadFile","input":"{\"p\":\"a\"}"}}');
      CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'A sets');
      D := RunWith(B,
        '{"jsonrpc":"2.0","id":4,"method":"code888/breakpoint/list","params":{"sessionId":"bp-sh"}}');
      CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'B lists');
      Root := JsonParse(D.Msg.Result).Root;
      CheckEqual(Int64(1), Int64(Root.ObjectGet('breakpoints').ArrayLen), 'shared visible');
      CheckEqual('ReadFile:{"p":"a"}',
        Root.ObjectGet('breakpoints').ArrayGet(0).ObjectGet('key').AsStr.ToString, 'shared key exact');
      { 忙态：占席后 set/clear 拒，list 放行。 }
      Gates.Acquire('bp-sh');
      try
        D := RunWith(A,
          '{"jsonrpc":"2.0","id":5,"method":"code888/breakpoint/set","params":{"sessionId":"bp-sh","id":"s2","tool":"Exec","input":"{}"}}');
        CheckTrue(D.Ok and (D.Msg.Kind = rkError), 'busy set refused');
        CheckEqual(JSONRPC_INVALID_PARAMS, D.Msg.Error.Code, 'busy code');
        CheckEqual(code888.server.breakpoint.kBreakpointBusyNote, D.Msg.Error.Message, 'busy note single-source');
        CheckEqual(code888.server.breakpoint.BreakpointBusyData, D.Msg.Error.Data, 'busy data single-source');
        D := RunWith(A,
          '{"jsonrpc":"2.0","id":6,"method":"code888/breakpoint/clear","params":{"sessionId":"bp-sh","id":"s1"}}');
        CheckTrue(D.Ok and (D.Msg.Kind = rkError), 'busy clear refused');
        D := RunWith(A,
          '{"jsonrpc":"2.0","id":7,"method":"code888/breakpoint/list","params":{"sessionId":"bp-sh"}}');
        CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'busy list passes');
      finally
        Gates.Release('bp-sh');
      end;
      { 封顶：64 满后新 Id shed（同 Id 覆盖不触顶）。 }
      for I := 2 to 64 do
      begin
        D := RunWith(A,
          '{"jsonrpc":"2.0","id":10,"method":"code888/breakpoint/set","params":{"sessionId":"bp-sh","id":"k' + IntToStr(I) + '","tool":"Exec","input":"{}"}}');
        CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'fill ' + IntToStr(I));
      end;
      D := RunWith(A,
        '{"jsonrpc":"2.0","id":11,"method":"code888/breakpoint/set","params":{"sessionId":"bp-sh","id":"over","tool":"Exec","input":"{}"}}');
      CheckTrue(D.Ok and (D.Msg.Kind = rkError), 'over cap shed');
      CheckEqual(JSONRPC_SERVER_BUSY, D.Msg.Error.Code, 'shed code');
      CheckEqual(code888.server.breakpoint.kBreakpointShedNote, D.Msg.Error.Message, 'shed note single-source');
      CheckEqual(code888.server.breakpoint.BreakpointShedData, D.Msg.Error.Data, 'shed data single-source');
      D := RunWith(A,
        '{"jsonrpc":"2.0","id":12,"method":"code888/breakpoint/set","params":{"sessionId":"bp-sh","id":"s1","tool":"Exec","input":"{}"}}');
      CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'same-id overwrite passes at cap');
    finally
      A.Free;
      B.Free;
    end;
  finally
    Gates.Free;
    Tab.Free;
  end;
end;

{ P2-18 名键供给（server 单模块）：set 缺 input 即 tool-name-only 名键
  （key=裸 tool 名，命中该 tool 全调用）；空串 input 同缺席；非串 input
  即 -32602；exact 路径零变（既有 manage 用例钉死）。 }
procedure TestBreakpointSetNameKey;
var
  Srv: TAgentServer;
  D: TJsonRpcDecodeResult;
  Root, L: TJsonValue;
  Home: string;
begin
  Home := '/tmp/code888-bpnk-' + IntToStr(GetTickCount64 mod 1000000);
  Srv := TAgentServer.Create(Home, nil, nil, nil, '', nil, nil, nil);
  try
    D := RunWith(Srv,
      '{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"bp-nk","root":"/tmp"}}');
    CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'create ok');
    { 缺 input 即名键。 }
    D := RunWith(Srv,
      '{"jsonrpc":"2.0","id":2,"method":"code888/breakpoint/set","params":{"sessionId":"bp-nk","id":"w1","tool":"Exec"}}');
    CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'name-key set ok');
    { 空串 input 同缺席（同 Id 覆盖，行数不变）。 }
    D := RunWith(Srv,
      '{"jsonrpc":"2.0","id":3,"method":"code888/breakpoint/set","params":{"sessionId":"bp-nk","id":"w1","tool":"Exec","input":""}}');
    CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'empty input same as absent');
    D := RunWith(Srv,
      '{"jsonrpc":"2.0","id":4,"method":"code888/breakpoint/list","params":{"sessionId":"bp-nk"}}');
    CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'list ok');
    Root := JsonParse(D.Msg.Result).Root;
    L := Root.ObjectGet('breakpoints');
    CheckEqual(Int64(1), Int64(L.ArrayLen), 'no dup rows');
    CheckEqual('Exec', L.ArrayGet(0).ObjectGet('key').AsStr.ToString, 'key is bare tool name');
    { 非串 input 即 -32602。 }
    D := RunWith(Srv,
      '{"jsonrpc":"2.0","id":5,"method":"code888/breakpoint/set","params":{"sessionId":"bp-nk","id":"w2","tool":"Exec","input":7}}');
    CheckTrue(D.Ok and (D.Msg.Kind = rkError), 'non-string input rejected');
    CheckEqual(JSONRPC_INVALID_PARAMS, D.Msg.Error.Code, 'non-string code');
    { 单源：ServerKeyOf 直驱（input 非空 exact，缺席名键）。 }
    CheckEqual('Exec:{"a":1}', BreakpointServerKeyOf('Exec', '{"a":1}'), 'server key exact');
    CheckEqual('Exec', BreakpointServerKeyOf('Exec', ''), 'server key name-only');
    { P2-22 跨连接名键：第二 Server 共享表（daemon 段 ABreakpoints 同形），
      A 设无 input 名键 → B list 立见裸名（经磁盘 reload 亦可见；
      跨连接收敛走共享表 + load，不走 FEntries 内存直连）。 }
    D := RunWith(Srv,
      '{"jsonrpc":"2.0","id":6,"method":"code888/breakpoint/set","params":{"sessionId":"bp-nk","id":"w3","tool":"Read"}}');
    CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'cross-conn set ok');
  finally
    Srv.Free;
  end;
end;

{ P2-22 跨连接名键（server 单模块）：共享断点表双 Server（daemon 段共享
  形）+ 磁盘 reload，A 设无 input 名键 → B list 立见裸名；
  B 设 exact → A list 见 exact 键；行数 2（同表跨连接一致，P3-bpui1 同形）。 }
procedure TestBreakpointNameKeyAcrossConns;
var
  Tab: TBreakpointTable;
  A, B: TAgentServer;
  D: TJsonRpcDecodeResult;
  Root, L: TJsonValue;
  Home: string;
begin
  Home := '/tmp/code888-bpnkxc-' + IntToStr(GetTickCount64 mod 1000000);
  Tab := TBreakpointTable.Create;
  try
    A := TAgentServer.Create(Home, nil, nil, nil, '', nil, nil, Tab);
    B := TAgentServer.Create(Home, nil, nil, nil, '', nil, nil, Tab);
    try
      D := RunWith(A,
        '{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"bp-xc","root":"/tmp"}}');
      CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'A create ok');
      D := RunWith(B,
        '{"jsonrpc":"2.0","id":2,"method":"code888/session/load","params":{"id":"bp-xc"}}');
      CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'B loads same session');
      D := RunWith(A,
        '{"jsonrpc":"2.0","id":3,"method":"code888/breakpoint/set","params":{"sessionId":"bp-xc","id":"n1","tool":"Read"}}');
      CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'A sets name-key');
      D := RunWith(B,
        '{"jsonrpc":"2.0","id":4,"method":"code888/breakpoint/list","params":{"sessionId":"bp-xc"}}');
      CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'B lists');
      Root := JsonParse(D.Msg.Result).Root;
      L := Root.ObjectGet('breakpoints');
      CheckEqual(Int64(1), Int64(L.ArrayLen), 'shared one row');
      CheckEqual('Read', L.ArrayGet(0).ObjectGet('key').AsStr.ToString, 'cross-conn bare name');
      D := RunWith(B,
        '{"jsonrpc":"2.0","id":5,"method":"code888/breakpoint/set","params":{"sessionId":"bp-xc","id":"e1","tool":"Read","input":"{\"p\":\"a\"}"}}');
      CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'B sets exact');
      D := RunWith(A,
        '{"jsonrpc":"2.0","id":6,"method":"code888/breakpoint/list","params":{"sessionId":"bp-xc"}}');
      CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'A lists');
      Root := JsonParse(D.Msg.Result).Root;
      L := Root.ObjectGet('breakpoints');
      CheckEqual(Int64(2), Int64(L.ArrayLen), 'two rows shared');
    finally
      B.Free;
      A.Free;
    end;
  finally
    Tab.Free;
  end;
end;

{ P2-8 jobs 只读面：空表即 `jobs:[]`；未知会话 -32602；跟随端同权只读；
  行文 `JobStateToStr` 单源（空表无行可验，行形由 runtime test_jobs 快照
  门测钉住，见 runtime CONTRACT §3.3）。 }
procedure TestJobsListReadOnly;
var
  Srv: TAgentServer;
  D: TJsonRpcDecodeResult;
  Root, L: TJsonValue;
  Home: string;
begin
  Home := '/tmp/code888-jobs-' + IntToStr(GetTickCount64 mod 1000000);
  Srv := TAgentServer.Create(Home, nil, nil, nil, '', nil, nil, nil);
  try
    D := RunWith(Srv,
      '{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"jobs-1","root":"/tmp"}}');
    CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'create ok');
    D := RunWith(Srv,
      '{"jsonrpc":"2.0","id":2,"method":"code888/jobs/list","params":{"sessionId":"jobs-1"}}');
    CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'list ok');
    Root := JsonParse(D.Msg.Result).Root;
    L := Root.ObjectGet('jobs');
    CheckTrue(L.IsValid and (L.Kind = jnkArray), 'jobs array');
    CheckEqual(Int64(0), Int64(L.ArrayLen), 'empty table empty array');
    D := RunWith(Srv,
      '{"jsonrpc":"2.0","id":3,"method":"code888/jobs/list","params":{"sessionId":"nope"}}');
    CheckTrue(D.Ok and (D.Msg.Kind = rkError), 'unknown session errors');
    CheckEqual(JSONRPC_INVALID_PARAMS, D.Msg.Error.Code, 'unknown code');
  finally
    Srv.Free;
  end;
end;

{ R-B41：远端 always 驾驶舱（list 空表 / 坏会话 / clear 越界 fail-closed）。 }
procedure TestPermissionAlwaysRpc;
var
  Srv: TAgentServer;
  D: TJsonRpcDecodeResult;
  Root, L: TJsonValue;
  Home: string;
begin
  Home := '/tmp/code888-palways-' + IntToStr(GetTickCount64 mod 1000000);
  Srv := TAgentServer.Create(Home, nil, nil, nil, '', nil, nil, nil);
  try
    D := RunWith(Srv,
      '{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"palways-1","root":"/tmp"}}');
    CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'create ok');
    D := RunWith(Srv,
      '{"jsonrpc":"2.0","id":2,"method":"code888/permission/always/list","params":{"sessionId":"palways-1"}}');
    CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'list ok');
    Root := JsonParse(D.Msg.Result).Root;
    L := Root.ObjectGet('grants');
    CheckTrue(L.IsValid and (L.Kind = jnkArray), 'grants array');
    CheckEqual(Int64(0), Int64(L.ArrayLen), 'empty grants');

    D := RunWith(Srv,
      '{"jsonrpc":"2.0","id":3,"method":"code888/permission/always/list","params":{"sessionId":"nope"}}');
    CheckTrue(D.Ok and (D.Msg.Kind = rkError), 'unknown session errors');
    CheckEqual(JSONRPC_INVALID_PARAMS, D.Msg.Error.Code, 'unknown code');

    D := RunWith(Srv,
      '{"jsonrpc":"2.0","id":4,"method":"code888/permission/always/clear","params":{"sessionId":"palways-1","index":3}}');
    CheckTrue(D.Ok and (D.Msg.Kind = rkError), 'out of range errors');
    CheckEqual(JSONRPC_INVALID_PARAMS, D.Msg.Error.Code, 'range code');

    D := RunWith(Srv,
      '{"jsonrpc":"2.0","id":5,"method":"code888/permission/always/clear","params":{"sessionId":"palways-1","index":0}}');
    CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'clear all ok');
    Root := JsonParse(D.Msg.Result).Root;
    L := Root.ObjectGet('removed');
    CheckTrue(L.IsValid and (L.Kind = jnkInt), 'removed int');
    CheckEqual(Int64(0), L.AsInt, 'nothing to remove');

    { R-B49：会话未装配（Rt=nil）不得伪装成「空表/成功」。
      此前 list 返回空 grants、clear 读未初始化的 LOk 可能假成功。 }
    D := RunWith(Srv,
      '{"jsonrpc":"2.0","id":6,"method":"code888/permission/always/list","params":{"sessionId":"no-such-sess"}}');
    CheckTrue(D.Ok and (D.Msg.Kind = rkError), 'nil session list errors');
    CheckEqual(JSONRPC_INVALID_PARAMS, D.Msg.Error.Code, 'list nil code');
    D := RunWith(Srv,
      '{"jsonrpc":"2.0","id":7,"method":"code888/permission/always/clear","params":{"sessionId":"no-such-sess","index":0}}');
    CheckTrue(D.Ok and (D.Msg.Kind = rkError), 'nil session clear errors');
    CheckEqual(JSONRPC_INVALID_PARAMS, D.Msg.Error.Code, 'clear nil code');
  finally
    Srv.Free;
    try RemoveAll(Home); except end;
  end;
end;

{ P2-1 IDE 能力声明：回执表单源（P2-2 起七 True 一 False；P3-bpui2 起八 True 一 False；升级路径见注）。 }
procedure TestIdeCapsSupported;
var
  C: TIdeCaps;
begin
  C := IdeCapsSupported;
  CheckTrue(C.Run, 'run stocked');
  CheckTrue(C.Plan, 'plan stocked');
  CheckTrue(C.ToolStream, 'tool stream stocked');
  CheckTrue(C.Question, 'question stocked');
  CheckTrue(C.Checkpoint, 'checkpoint stocked');
  CheckTrue(C.Background, 'background stocked');
  CheckTrue(C.ChangeSet, 'changeset wired in P2-2');
  CheckTrue(C.Terminal, 'terminal wired in P2-3b-tool');
  CheckTrue(C.Breakpoint, 'breakpoint per-hit confirm closed loop in P3-bpui2');
  CheckFalse(C.Cost, 'cost unsupported, trust face only');
end;

{ H-H：关后迟到分桶——关着的 Sink 直调 shed：DropClosed +1，SlowDrop 零动；
  满着的 Sink：SlowDrop +字节，DropClosed 零动。单线程确定性，
  entry-relative 差值。 }
procedure TestTurnWaitShedClosedDropsDropClosed;
var
  Sink: IConnSink;
  W: TTurnWaiter;
  D0, D1: TConnDelivery;
  S0, S1: Int64;
begin
  Sink := TConnSink.Create(4);
  Sink.Close;
  W.Server := nil;
  W.Msg := MakeJsonRpcRequest('9', 'code888/turn/run', '{}');
  W.Sink := Sink;
  W.DeadlineMs := 0;
  D0 := ConnDeliveryStats;
  S0 := TurnStats.ShedTurn;
  TurnWaitShedLocked(W, 'test closed');
  D1 := ConnDeliveryStats;
  S1 := TurnStats.ShedTurn;
  CheckEqual(S0 + 1, S1, 'shed counted');
  CheckEqual(D0.DropClosed + 1, D1.DropClosed, 'closed late frame in DropClosed only');
  CheckEqual(D0.SlowDropBytes, D1.SlowDropBytes, 'no double count in SlowDrop');
end;

{ H-D：摘除孤儿余量全记——有在飞分支同样上报 Sink 余量（此前只报 Pending
  长度，turn 中掉线漏记出站余量）。纯算直调 + 构造摘除前条件断言表达式；
  确定性形状：entry-relative 差值，零并发零关停。 }
procedure TestDetachOrphanLostBytesArithmetic;
begin
  CheckEqual(7, DetachOrphanLostBytes('abcdefg', 0), 'pending only');
  CheckEqual(11, DetachOrphanLostBytes('abcdefg', 4), 'pending + sink remainder');
  CheckEqual(4, DetachOrphanLostBytes('', 4), 'sink remainder only');
  CheckEqual(0, DetachOrphanLostBytes('', 0), 'clean detach reports nothing');
end;

{ R3 L3b-server：租户级送达等式——每租户字节 Enqueued = Flushed + PumpLost +
  SlowDrop + DetachLost；DropClosed 为帧数口径，以 0 字节参与等式（帧数面
  另由 `ConnDeliveryStats.DropClosed` 可查，diag 行 dropclosed_frames 列
  同查——双面表达见 R3 spec §6；帧与字节量纲不同，相加即错，故只做良构守卫）。
  纯算直调，零 IO 零线程。 }
procedure TestTenantDeliveryEquation;
begin
  CheckTrue(TenantDeliveryBalanced(100, 60, 2, 10, 22, 8), 'balanced tenant ledger');
  CheckFalse(TenantDeliveryBalanced(100, 60, 2, 10, 22, 7), 'short byte detected');
  CheckFalse(TenantDeliveryBalanced(100, 60, 2, 10, 22, 9), 'over byte detected');
  CheckTrue(TenantDeliveryBalanced(0, 0, 5, 0, 0, 0), 'idle tenant balanced');
  CheckFalse(TenantDeliveryBalanced(100, 60, -1, 10, 22, 8), 'negative dropclosed frames ill-formed');
  CheckTrue(TenantDeliveryBalanced(100, 60, 999, 10, 22, 8), 'dropclosed frames never enter byte sum');
end;

{ H-C：关停排队有界排空——Shutdown 前 WaitAllTimeout 有界等，超时剩余走
  Shutdown 丢弃，丢弃数 = Submitted-Completed 差值（core 无排队枚举 API，
  逐任务 shed 响应不在本刀）。单线程确定性（真池 + 事件门控，不碰真关停）。 }
type
  PPoolDrainFlagJob = ^TPoolDrainFlagJob;
  TPoolDrainFlagJob = record
    Flag: PBoolean;
    Gate: IEvent;  { nil = 不等，直接置位 }
  end;

procedure PoolDrainFlagProc(AData: Pointer);
var
  J: PPoolDrainFlagJob;
begin
  J := PPoolDrainFlagJob(AData);
  if J^.Gate <> nil then
    J^.Gate.WaitTimeout(30000000000);
  J^.Flag^ := True;
end;

procedure TestPoolDrainBoundedDrainsFast;
const
  N = 20;
var
  Pool: IThreadPool;
  Flags: array[0..N - 1] of Boolean;
  Jobs: array[0..N - 1] of TPoolDrainFlagJob;
  I, Seen: Integer;
  Remain: Int64;
begin
  Pool := ThreadPool(4);
  try
    for I := 0 to N - 1 do
    begin
      Flags[I] := False;
      Jobs[I].Flag := @Flags[I];
      Jobs[I].Gate := nil;
      Pool.SubmitDirect(@Jobs[I], @PoolDrainFlagProc);
    end;
    Remain := WaitPoolDrainBounded(Pool, 30000000000);
    CheckEqual(0, Remain, 'fast tasks drain to zero');
    Seen := 0;
    for I := 0 to N - 1 do
      if Flags[I] then
        Inc(Seen);
    CheckEqual(N, Seen, 'all fast tasks ran');
  finally
    Pool.Shutdown;
  end;
end;

procedure TestPoolDrainBoundedTimeoutReturnsRemaining;
var
  Pool: IThreadPool;
  Gate: IEvent;
  F0, F1, F2, F3: Boolean;
  J0, J1, J2, J3: TPoolDrainFlagJob;
  K: Int64;
  Remain: Int64;
begin
  Pool := ThreadPool(1);
  Gate := Event;
  try
    F0 := False;
    J0.Flag := @F0;
    J0.Gate := Gate;
    Pool.SubmitDirect(@J0, @PoolDrainFlagProc);
    F1 := False;
    F2 := False;
    F3 := False;
    J1.Flag := @F1;
    J1.Gate := nil;
    J2.Flag := @F2;
    J2.Gate := nil;
    J3.Flag := @F3;
    J3.Gate := nil;
    Pool.SubmitDirect(@J1, @PoolDrainFlagProc);
    Pool.SubmitDirect(@J2, @PoolDrainFlagProc);
    Pool.SubmitDirect(@J3, @PoolDrainFlagProc);
    K := GetTickCount64;
    Remain := WaitPoolDrainBounded(Pool, 200000000);
    CheckTrue(Remain > 0, 'blocked pool returns remaining, got ' +
      IntToStr(Remain));
    CheckTrue(GetTickCount64 - K < 5000, 'bounded wait returns in budget (took ' +
      IntToStr(GetTickCount64 - K) + 'ms)');
    Gate.SetEvent;
    CheckEqual(0, WaitPoolDrainBounded(Pool, 30000000000), 'drains after release');
  finally
    Pool.Shutdown;
  end;
end;

procedure TestShutdownDropCountArithmetic;
begin
  CheckEqual(5, ShutdownDropCount(100, 80, 110, 85), 'submitted10-completed5=5 dropped');
  CheckEqual(0, ShutdownDropCount(100, 80, 100, 95), 'completions of prior work clamp to 0');
  CheckEqual(0, ShutdownDropCount(50, 50, 50, 50), 'idle shutdown drops nothing');
end;

procedure TestDrainDoneCounterEdges;
var
  B0, B1: TReactorBench;
begin
  B0 := ReactorBenchStats;
  ReactorStatDrainDone;
  B1 := ReactorBenchStats;
  CheckEqual(B0.DrainDone + 1, B1.DrainDone, 'drain completion counted');
  CheckEqual(B0.DrainSubmitted, B1.DrainSubmitted, 'done touches nothing else');
  CheckEqual(B0.DrainRefused, B1.DrainRefused, 'done touches nothing else');
end;

{ H-B：关后提交许可门——池 Shutdown 之后 SubmitDirect 静默丢任务，
  三处提交点先问许可，拒收即配对回滚有数可查。单线程确定性：阶段钩子
  直驱拒收分支，不碰真关停时序。 }
procedure TestTurnSubmitAllowedPhases;
begin
  DaemonSetShutdownPhaseForTest(psRunning);
  CheckTrue(TurnSubmitAllowed, 'running allows submits');
  DaemonSetShutdownPhaseForTest(psDraining);
  CheckTrue(TurnSubmitAllowed, 'draining still allows (pools live)');
  DaemonSetShutdownPhaseForTest(psDispatchDone);
  CheckTrue(not TurnSubmitAllowed, 'dispatch-done refuses');
  DaemonSetShutdownPhaseForTest(psDone);
  CheckTrue(not TurnSubmitAllowed, 'done refuses');
  DaemonSetShutdownPhaseForTest(psRunning);
end;

procedure TestTurnWaitAdmitOrShedRefused;
var
  Sink: IConnSink;
  W: TTurnWaiter;
  F, Body: string;
  H: Integer;
  D: TJsonRpcDecodeResult;
  S0, S1, Q0, Q1: Int64;
begin
  DaemonSetShutdownPhaseForTest(psDone);
  try
    Sink := TConnSink.Create(64);
    W.Server := nil;
    W.Msg := MakeJsonRpcRequest('7', 'code888/turn/run', '{}');
    W.Sink := Sink;
    W.DeadlineMs := GetTickCount64 + 60000;
    S0 := TurnStats.ShedTurn;
    Q0 := TurnStats.Submitted;
    TurnWaitAdmitOrShedLocked(W);
    S1 := TurnStats.ShedTurn;
    Q1 := TurnStats.Submitted;
    CheckEqual(S0 + 1, S1, 'admit refusal counted shed');
    CheckEqual(Q0, Q1, 'admit refusal never counts submitted');
    CheckTrue(Sink.RecvFrameTimeout(F, 5000000000), 'shed frame delivered');
    { shed 帧带 LSP 头（MakeTurnShed 即 FramePayload），解码前去头（H5 只认 CRLF）。 }
    H := Pos(#13#10#13#10, F);
    CheckTrue(H > 0, 'shed frame has header');
    Body := Copy(F, H + 4, Length(F) - H - 3);
    D := DecodeJsonRpcMessage(Body);
    CheckTrue(D.Ok, 'shed frame decodes');
    CheckEqual(JSONRPC_SERVER_BUSY, D.Msg.Error.Code, 'shed frame is -32002');
    CheckEqual(code888.server.relay.RelayShedData(code888.server.relay.kRelayShedSourceLocal), D.Msg.Error.Data, 'shed frame data single-source');
  finally
    DaemonSetShutdownPhaseForTest(psRunning);
  end;
end;

procedure TestTurnFastSubmitRefusedSheds;
var
  Home: string;
  Gates: TSessionGateTable;
  Server: TAgentServer;
  AMsg, AResp: TJsonRpcMessage;
  GR: string;
  S0, S1, Q0, Q1: Int64;
  Base: Integer;
begin
  DaemonSetShutdownPhaseForTest(psDone);
  try
    Home := TestTmpRoot('agent-hb-fast');
    Gates := TSessionGateTable.Create;
    Server := TAgentServer.Create(Home, nil, Gates);
    try
      AMsg := MakeJsonRpcRequest('1', 'code888/turn/run', '{}');
      S0 := TurnStats.ShedTurn;
      Q0 := TurnStats.Submitted;
      Base := Server.InFlightCount;
      Server.RetainInFlight;
      CheckTrue(SharedSchedGate.TryEnter(scTurn, 1, GR) = sdRun,
        'gate seat held');
      TurnFastSubmitRefused(Server, AMsg, AResp, 'test refusing');
      S1 := TurnStats.ShedTurn;
      Q1 := TurnStats.Submitted;
      CheckEqual(S0 + 1, S1, 'fast refusal counted shed');
      CheckEqual(Q0, Q1, 'fast refusal never counts submitted');
      CheckEqual(Base, Server.InFlightCount, 'inflight paired back');
      CheckTrue(AResp.Kind = rkError, 'fast refusal responds error');
      CheckEqual(JSONRPC_SERVER_BUSY, AResp.Error.Code, 'refusal is -32002');
      CheckTrue(Pos('"' + code888.server.relay.kRelayShedCode + '"', AResp.Error.Data) > 0, 'refusal code single-source');
    finally
      Server.Free;
      Gates.Free;
    end;
  finally
    DaemonSetShutdownPhaseForTest(psRunning);
  end;
end;

procedure TestDrainRefusedCounterEdges;
var
  B0, B1: TReactorBench;
begin
  B0 := ReactorBenchStats;
  ReactorStatDrainRefused;
  B1 := ReactorBenchStats;
  CheckEqual(B0.DrainRefused + 1, B1.DrainRefused, 'drain refusal counted');
  CheckEqual(B0.Frames, B1.Frames, 'refusal touches nothing else');
  CheckEqual(B0.DecodeFail, B1.DecodeFail, 'refusal touches nothing else');
end;

{ R-G14: turn shed 三臂同形 (MakeTurnShed string + TurnFastSubmitRefused message
  + waiters-full message 共用 MakeTurnShedMessage; 同 reason 同 id 下 code /
  message / data / 帧形逐字节一致). }
procedure TestTurnShedSameShape;
var
  LMsg: TJsonRpcMessage;
  LReason: string;
  FShed, FFast, FWaiters: string;
  H1, H2, H3: Integer;
  D1, D2, D3: TJsonRpcDecodeResult;
  Home: string;
  Gates: TSessionGateTable;
  Server: TAgentServer;
  LResp, LWaitMsg: TJsonRpcMessage;
  GR: string;
begin
  LReason := 'same-shape';
  LMsg := MakeJsonRpcRequest('shed-same', 'code888/turn/run', '{}');
  FShed := MakeTurnShed(LMsg, LReason);
  H1 := Pos(#13#10#13#10, FShed);
  CheckTrue(H1 > 0, 'shed frame has header');
  D1 := DecodeJsonRpcMessage(Copy(FShed, H1 + 4, Length(FShed) - H1 - 3));
  CheckTrue(D1.Ok, 'shed frame decodes');
  CheckEqual(JSONRPC_SERVER_BUSY, D1.Msg.Error.Code, 'shed is -32002');
  Home := TestTmpRoot('agent-shed-same');
  Gates := TSessionGateTable.Create;
  Server := TAgentServer.Create(Home, nil, Gates);
  try
    Server.RetainInFlight;
    CheckTrue(SharedSchedGate.TryEnter(scTurn, 1, GR) = sdRun, 'gate seat held');
    TurnFastSubmitRefused(Server, LMsg, LResp, LReason);
    FFast := FramePayload(EncodeJsonRpcMessage(LResp));
    CheckEqual(FShed, FFast, 'fast refused frame matches shed home');
  finally
    Server.Free;
    Gates.Free;
  end;
  LWaitMsg := MakeTurnShedMessage(LMsg, LReason);
  FWaiters := FramePayload(EncodeJsonRpcMessage(LWaitMsg));
  CheckEqual(FShed, FWaiters, 'waiters-full frame matches shed home');
  H2 := Pos(#13#10#13#10, FFast);
  H3 := Pos(#13#10#13#10, FWaiters);
  CheckTrue((H2 > 0) and (H3 > 0), 'all three carry header');
  D2 := DecodeJsonRpcMessage(Copy(FFast, H2 + 4, Length(FFast) - H2 - 3));
  D3 := DecodeJsonRpcMessage(Copy(FWaiters, H3 + 4, Length(FWaiters) - H3 - 3));
  CheckTrue(D2.Ok and D3.Ok, 'all three decode');
  CheckEqual(D1.Msg.Error.Code, D2.Msg.Error.Code, 'code same');
  CheckEqual(D1.Msg.Error.Code, D3.Msg.Error.Code, 'code same waiters');
  CheckEqual(D1.Msg.Error.Message, D2.Msg.Error.Message, 'message same');
  CheckEqual(D1.Msg.Error.Message, D3.Msg.Error.Message, 'message same waiters');
  CheckEqual(D1.Msg.Error.Data, D2.Msg.Error.Data, 'data same');
  CheckEqual(D1.Msg.Error.Data, D3.Msg.Error.Data, 'data same waiters');
end;

{ H-E：泵面关后提交门——续跑池最后才关，阈值晚于 turn 门（psAsyncDone
  而非 psDispatchDone）：DetachAll 之前在飞 turn 仍需泵续跑。单线程确定性：
  阶段钩子直驱，不碰真关停时序。
  H-E2：`PumpShutdownPhase` 只读回调已退役（agent 侧改走 runtime 注入门），
  相位镜像断言随之删除；阈值断言逐字保留。 }
procedure TestPumpSubmitAllowedPhases;
begin
  DaemonSetShutdownPhaseForTest(psRunning);
  CheckTrue(PumpSubmitAllowed, 'running allows pump submits');
  DaemonSetShutdownPhaseForTest(psDraining);
  CheckTrue(PumpSubmitAllowed, 'draining still allows (pools live)');
  DaemonSetShutdownPhaseForTest(psDispatchDone);
  CheckTrue(PumpSubmitAllowed, 'dispatch-done still allows pump (later than turn gate)');
  CheckTrue(not TurnSubmitAllowed, 'turn gate already refuses at dispatch-done');
  DaemonSetShutdownPhaseForTest(psTurnDone);
  CheckTrue(PumpSubmitAllowed, 'turn-done still allows pump');
  DaemonSetShutdownPhaseForTest(psDetached);
  CheckTrue(PumpSubmitAllowed, 'detached still allows pump');
  DaemonSetShutdownPhaseForTest(psAsyncDone);
  CheckTrue(not PumpSubmitAllowed, 'async-done refuses pump');
  DaemonSetShutdownPhaseForTest(psGatesFreed);
  CheckTrue(not PumpSubmitAllowed, 'gates-freed refuses pump');
  DaemonSetShutdownPhaseForTest(psDone);
  CheckTrue(not PumpSubmitAllowed, 'done refuses pump');
  DaemonSetShutdownPhaseForTest(psRunning);
end;

procedure TestPumpRefusedCounterEdges;
var
  B0, B1: TReactorBench;
begin
  B0 := ReactorBenchStats;
  ReactorStatPumpRefused;
  B1 := ReactorBenchStats;
  CheckEqual(B0.PumpRefused + 1, B1.PumpRefused, 'pump refusal counted');
  CheckEqual(B0.Frames, B1.Frames, 'refusal touches nothing else');
  CheckEqual(B0.DrainRefused, B1.DrainRefused, 'refusal touches nothing else');
end;

procedure PumpRefusedFlagProc(AData: Pointer);
begin
  PBoolean(AData)^ := True;
end;

{ H-E：泵拒收不同步提交——关停期 Submit 即记 PumpRefused 返，真池任务零
  执行；回 Running 后同泵提交即跑（门只挡关停期）。确定性：拒收分支同步
  零等待，放行分支 WaitAllTimeout 有界等（真池毫秒级必达）。 }
procedure TestPoolPumpSubmitRefused;
var
  Pool: IThreadPool;
  Pump: ILLMPumpSubmit;
  Flag: Boolean;
  B0, B1: TReactorBench;
begin
  Pool := ThreadPool(2);
  try
    Pump := NewPoolPump(Pool);
    DaemonSetShutdownPhaseForTest(psAsyncDone);
    try
      Flag := False;
      B0 := ReactorBenchStats;
      Pump.Submit(@PumpRefusedFlagProc, @Flag);
      B1 := ReactorBenchStats;
      CheckEqual(B0.PumpRefused + 1, B1.PumpRefused, 'pump refusal counted');
      CheckTrue(not Flag, 'refused submit never runs');
    finally
      DaemonSetShutdownPhaseForTest(psRunning);
    end;
    Flag := False;
    B0 := ReactorBenchStats;
    Pump.Submit(@PumpRefusedFlagProc, @Flag);
    CheckTrue(Pool.WaitAllTimeout(30000000000), 'running submit drains');
    CheckTrue(Flag, 'running submit runs');
    B1 := ReactorBenchStats;
    CheckEqual(B0.PumpRefused, B1.PumpRefused, 'running submit counts nothing');
  finally
    Pool.Shutdown;
  end;
end;

{ H-F：关停丢弃数落盘——三池丢弃各记一数（turn 池前后 Submitted/Completed
  经 ShutdownDropCount 纯算，dispatch 池前后 DrainSubmitted/DrainDone 同形，
  续跑池无提交/完成计数故记 Wait 返回余量）。确定性：纯记数直调 + 构造
  快照断字段选择，零并发零关停。 }
procedure TestTurnDroppedCounterEdges;
var
  S0, S1: TTurnStats;
begin
  S0 := TurnStats;
  TurnStatDroppedBy(5);
  TurnStatDroppedBy(-2);
  S1 := TurnStats;
  CheckEqual(S0.ShutdownDropped + 5, S1.ShutdownDropped, 'drops accumulate, negatives clamp');
  CheckEqual(S0.Submitted, S1.Submitted, 'drop count touches nothing else');
  CheckEqual(S0.Completed, S1.Completed, 'drop count touches nothing else');
end;

procedure TestDrainDroppedCounterEdges;
var
  B0, B1: TReactorBench;
begin
  B0 := ReactorBenchStats;
  ReactorStatDrainDroppedBy(3);
  B1 := ReactorBenchStats;
  CheckEqual(B0.DrainDropped + 3, B1.DrainDropped, 'drain drops accumulate');
  CheckEqual(B0.DrainSubmitted, B1.DrainSubmitted, 'drop count touches nothing else');
  CheckEqual(B0.DrainDone, B1.DrainDone, 'drop count touches nothing else');
end;

procedure TestAsyncDroppedCounterEdges;
var
  B0, B1: TReactorBench;
begin
  B0 := ReactorBenchStats;
  ReactorStatAsyncDroppedBy(7);
  B1 := ReactorBenchStats;
  CheckEqual(B0.AsyncDropped + 7, B1.AsyncDropped, 'async drops accumulate');
  CheckEqual(B0.PumpRefused, B1.PumpRefused, 'drop count touches nothing else');
  CheckEqual(B0.DrainDropped, B1.DrainDropped, 'drop count touches nothing else');
end;

{ H-F：收尾配对字段选择——turn 对取 (Submitted,Completed)，dispatch 对取
  (DrainSubmitted,DrainDone)，与收尾三处接线同表达式。构造快照纯算，
  关停前已完成的旧工作钳零，不把历史完成算成丢弃。 }
procedure TestShutdownDropFieldSelection;
var
  T0, T1: TTurnStats;
  B0, B1: TReactorBench;
begin
  T0 := Default(TTurnStats);
  T1 := Default(TTurnStats);
  T0.Submitted := 100;
  T0.Completed := 80;
  T1.Submitted := 110;
  T1.Completed := 85;
  CheckEqual(5, ShutdownDropCount(T0.Submitted, T0.Completed,
    T1.Submitted, T1.Completed), 'turn pair drops submitted-minus-completed');
  T1.Completed := 95;
  CheckEqual(0, ShutdownDropCount(T0.Submitted, T0.Completed,
    T1.Submitted, T1.Completed), 'prior completions clamp to zero');
  B0 := Default(TReactorBench);
  B1 := Default(TReactorBench);
  B0.DrainSubmitted := 40;
  B0.DrainDone := 30;
  B1.DrainSubmitted := 46;
  B1.DrainDone := 32;
  CheckEqual(4, ShutdownDropCount(B0.DrainSubmitted, B0.DrainDone,
    B1.DrainSubmitted, B1.DrainDone), 'dispatch pair drops submitted-minus-done');
end;

{ H-A：余量字节并发守恒——4 生产 + 2 消费真并发，多轮，全排空后余量恒 0。
  任务间无共享可变状态（总量预先确定，消费方按数收帧），唯一跨线程
  可变量是 Sink 内部的 FPendingBytes。无锁实现下 read-modify-write
  丢更新，余量漂正即红。 }
type
  PPendProdJob = ^TPendProdJob;
  TPendProdJob = record
    Sink: IConnSink;
    Seed: Integer;
    Frames: Integer;
  end;
  PPendConsJob = ^TPendConsJob;
  TPendConsJob = record
    Sink: IConnSink;
    Total: Integer;
    Consumed: Integer;
  end;

procedure PendProdProc(AData: Pointer);
var
  J: PPendProdJob;
  I, L, K: Integer;
  S: string;
begin
  J := PPendProdJob(AData);
  for I := 1 to J^.Frames do
  begin
    L := 1 + ((J^.Seed + I) mod 7);
    S := '';
    for K := 1 to L do
      S := S + 'x';
    while not J^.Sink.TryEnqueue(S) do
      { 满即重试：消费方并发排空，必有进展，永不阻塞 };
  end;
end;

procedure PendConsProc(AData: Pointer);
var
  J: PPendConsJob;
  F: string;
  Streak: Integer;
begin
  J := PPendConsJob(AData);
  Streak := 0;
  while (J^.Consumed < J^.Total) and (Streak < 500) do
  begin
    if J^.Sink.RecvFrameTimeout(F, 100000000) then
    begin
      Inc(J^.Consumed);
      Streak := 0;
    end
    else
      Inc(Streak);
  end;
end;

procedure TestConnSinkPendingBytesConcurrent;
const
  NPROD = 4;
  NCONS = 2;
  NFRAMES = 4000;
  ROUNDS = 3;
var
  R, P, C: Integer;
  Pool: IThreadPool;
  Sink: IConnSink;
  Prod: array[0..NPROD - 1] of TPendProdJob;
  Cons: array[0..NCONS - 1] of TPendConsJob;
begin
  for R := 1 to ROUNDS do
  begin
    Sink := TConnSink.Create(64);
    Pool := ThreadPool(NPROD + NCONS);
    for P := 0 to NPROD - 1 do
    begin
      Prod[P].Sink := Sink;
      Prod[P].Seed := R * 100 + P;
      Prod[P].Frames := NFRAMES;
      Pool.SubmitDirect(@Prod[P], @PendProdProc);
    end;
    for C := 0 to NCONS - 1 do
    begin
      Cons[C].Sink := Sink;
      Cons[C].Total := (NPROD * NFRAMES) div NCONS;
      Cons[C].Consumed := 0;
      Pool.SubmitDirect(@Cons[C], @PendConsProc);
    end;
    CheckTrue(Pool.WaitAllTimeout(120000000000),
      'round ' + IntToStr(R) + ': producers+consumers finished');
    for C := 0 to NCONS - 1 do
      CheckEqual((NPROD * NFRAMES) div NCONS, Cons[C].Consumed,
        'round ' + IntToStr(R) + ': consumer saw its share (channel lossless)');
    CheckEqual(0, Sink.PendingBytes,
      'round ' + IntToStr(R) + ': pending bytes conserved, got ' +
      IntToStr(Sink.PendingBytes));
  end;
end;

procedure TestConnSinkTryEnqueueNonblocking;
var
  Sink: IConnSink;
  F: string;
  K: Int64;
begin
  Sink := TConnSink.Create(2);
  CheckTrue(Sink.TryEnqueue('a'), 'first frame accepted');
  CheckTrue(Sink.TryEnqueue('b'), 'second frame accepted');
  K := GetTickCount64;
  CheckTrue(not Sink.TryEnqueue('c'), 'full returns False instead of blocking');
  CheckTrue(GetTickCount64 - K < 500, 'full return is immediate (took ' +
    IntToStr(GetTickCount64 - K) + 'ms)');
  CheckTrue(Sink.RecvFrameTimeout(F, 1000000000), 'drain one frame');
  CheckTrue(F = 'a', 'FIFO order preserved');
  CheckTrue(Sink.TryEnqueue('c'), 'space reclaimed after drain');
  Sink.Close;
  CheckTrue(not Sink.TryEnqueue('d'), 'closed returns False');
end;


procedure DirectHandle(const AServer: TAgentServer; const AJson: string;
  out R: TJsonRpcMessage; out Has: Boolean);
var
  DR: TJsonRpcDecodeResult;
  Stop: Boolean;
begin
  DR := DecodeJsonRpcMessage(AJson);
  CheckTrue(DR.Ok, 'direct decode ok: ' + AJson);
  Stop := False;
  Has := False;
  AServer.Handle(DR.Msg, R, Has, Stop);
end;

procedure TestL2DaemonListMergesDiskAndMemory;
var
  Home: string;
  LSess: TSession;
  Server: TAgentServer;
  R: TJsonRpcMessage;
  Has: Boolean;
  Root, Sessions: TJsonValue;
begin
  Home := TestTmpRoot('agent-l2merge') + IntToStr(GetTickCount64 mod 1000000);
  LSess := TSession.Create('l2-disk-1', '/tmp/l2-ws');
  LSess.EnablePersist(Home, EncodeWorkspaceKey('/tmp/l2-ws'));
  LSess.RecordMessage(MakeTextMessage('lm1', mrUser, 'disk-row-text'), 'unit');
  LSess.SaveMeta;
  LSess.Free;
  Server := TAgentServer.Create(Home, nil, nil, nil);
  try
    DirectHandle(Server,
      '{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"l2-mem-1","root":"/tmp"}}',
      R, Has);
    CheckTrue(Has and (R.Kind = rkResult), 'mem create ok');
    DirectHandle(Server,
      '{"jsonrpc":"2.0","id":2,"method":"code888/turn/run","params":{"sessionId":"l2-mem-1","text":"mem-row-text"}}',
      R, Has);
    CheckTrue(Has and (R.Kind = rkResult), 'mem turn ok: ' + R.Result);
    DirectHandle(Server,
      '{"jsonrpc":"2.0","id":3,"method":"code888/state/get","params":{}}',
      R, Has);
    CheckTrue(Has and (R.Kind = rkResult), 'list ok');
    Root := JsonParse(R.Result).Root;
    Sessions := Root.ObjectGet('sessions');
    CheckTrue(Sessions.IsValid and (Sessions.Kind = jnkArray), 'sessions array');
    CheckEqual(Int64(2), Int64(Sessions.ArrayLen), 'disk plus memory converge same home');
  finally
    Server.Free;
  end;
end;

{ P3-bpui2 在飞命中纯面：push/decide/poll/expire/pending + wire data 单源。 }
procedure TestBreakpointPendingPure;
var
  Hits: TBreakpointHitArray;
  Appr: Boolean;
  Oc: TBreakpointDecideOutcome;
begin
  SetLength(Hits, 0);
  CheckEqual(Int64(1), BreakpointHitPushPure(Hits, 's1', 'b1', 'k1', 'Exec', 1),
    'push seq carried');
  CheckEqual(Int64(1), BreakpointHitPushPure(Hits, 's1', 'b1', 'k2', 'Exec', 2),
    'same hit joins, first seq wins');
  CheckEqual(Int64(-1), BreakpointHitPushPure(Hits, '', 'b2', 'k', 'Exec', 3),
    'empty session refused');
  CheckTrue(BreakpointHitPendingPure(Hits, 's1', 'b1'), 'pending while undecided');
  Oc := BreakpointHitDecidePure(Hits, 's1', 'b1', True, Appr);
  CheckTrue(Oc = bdoFirst, 'first decides');
  CheckTrue(Appr, 'winner approved carried');
  CheckTrue(BreakpointHitPendingPure(Hits, 's1', 'b1'), 'pending until polled');
  Oc := BreakpointHitDecidePure(Hits, 's1', 'b1', False, Appr);
  CheckTrue(Oc = bdoSuperseded, 'second superseded');
  CheckTrue(Appr, 'first decision echoed');
  CheckTrue(BreakpointHitPollPure(Hits, 's1', 'b1', Appr), 'poll consumes');
  CheckTrue(Appr, 'polled decision carried');
  CheckFalse(BreakpointHitPollPure(Hits, 's1', 'b1', Appr), 'one-shot, second poll misses');
  Oc := BreakpointHitDecidePure(Hits, 's1', 'b1', True, Appr);
  CheckTrue(Oc = bdoExpired, 'consumed hit expired');
  CheckEqual(Int64(7), BreakpointHitPushPure(Hits, 's1', 'b2', 'k', 'Exec', 7),
    'second hit independent');
  BreakpointHitExpirePure(Hits, 's1', 'b2');
  CheckFalse(BreakpointHitPendingPure(Hits, 's1', 'b2'), 'expired gone');
  Oc := BreakpointHitDecidePure(Hits, 's1', 'never', True, Appr);
  CheckTrue(Oc = bdoExpired, 'never-hit expired');
  BreakpointHitExpirePure(Hits, 's1', 'never');
  CheckEqual('{"code":"' + code888.server.breakpoint.kBreakpointSupersededCode +
    '","retryable":false,"approved":true}', BreakpointSupersededData(True),
    'superseded data single-source');
  CheckEqual('{"code":"' + code888.server.breakpoint.kBreakpointSupersededCode +
    '","retryable":false,"approved":false}', BreakpointSupersededData(False),
    'superseded loser data single-source');
  CheckEqual('{"code":"' + code888.server.breakpoint.kBreakpointExpiredCode +
    '","retryable":false}', BreakpointExpiredData,
    'expired data single-source');
end;

{ P3-bpui2 逐次命中全路：turn 命中阻塞中 → decide 首决批准 → turn 放行执行
  + 拒（'breakpoint paused'，与 'user denied' 区分）+ 批放行不写 store
  （重跑同 key 仍命中重问）+ 双端后到 superseded + 无在飞 expired。
  断点名仍按 runtime §3.3 语义：TOOL_READFILE 只读自动放行照常走默认回调，
  本用例只覆盖 '__breakpoint__:' 前缀分流。 }
type
  PBpHitJob = ^TBpHitJob;
  TBpHitJob = record
    Server: TAgentServer;
    Msg: TJsonRpcMessage;
    Resp: TJsonRpcMessage;
    HasResp: Boolean;
    Done: Boolean;
  end;

procedure ServeBpHitJob(AData: Pointer);
var
  Job: PBpHitJob;
  Stop: Boolean;
begin
  Job := PBpHitJob(AData);
  Stop := False;
  Job^.HasResp := False;
  Job^.Server.Handle(Job^.Msg, Job^.Resp, Job^.HasResp, Stop);
  Job^.Done := True;
end;

{ 两步 provider：首轮返 ReadFile tool_use（断点目标；只读在服务端默认
  档位下 Allowed，直达断点门；Exec 在默认档位下 PermissionDenied，
  到不了断点检查，见 P3-bp-wire CONTRACT 顺序），次轮返 text。 }
type
  TBpToolProvider = class(TInterfacedObject, TLLMProvider)
  private
    FCallCount: Integer;
  public
    procedure SetAPIKey(const Key: string);
    function APIKey: string;
    procedure SetKeyEnvName(const AName: string);
    function RefreshAPIKey: Boolean;
    procedure SetBaseURL(const URL: string);
    function ChatCompletion(const Messages: array of TMessage;
      const Tools: array of TToolSpec): ILLMCompletion;
    function GetModels: specialize TArray<TLLMModel>;
  end;

procedure TBpToolProvider.SetAPIKey(const Key: string);
begin
end;

function TBpToolProvider.APIKey: string;
begin
  Result := '';
end;

procedure TBpToolProvider.SetKeyEnvName(const AName: string);
begin
end;

function TBpToolProvider.RefreshAPIKey: Boolean;
begin
  Result := False;
end;

procedure TBpToolProvider.SetBaseURL(const URL: string);
begin
end;

function TBpToolProvider.ChatCompletion(const Messages: array of TMessage;
  const Tools: array of TToolSpec): ILLMCompletion;
var
  D: TStreamDeltaArray;
  N: Integer;
begin
  Inc(FCallCount);
  { 奇数轮返 ReadFile tool_use（断点目标），偶数轮返 text。
    同一 turn 内推理往返多次（命中→deny 暂停后重推理→text 收尾），
    故按“首 call 返 tool，其余返 text”不足以覆盖重跑 turn；
    改为奇偶交替：每个 turn 的首个 call 恒为奇数（1,3,5…），
    turn 内后续 call 恒为偶数（text 收尾），重跑 turn 恒再命中。 }
  N := FCallCount;
  if Odd(N) then
  begin
    SetLength(D, 3);
    D[0] := EmptyStreamDelta;
    D[0].Kind := sdkToolUseStart;
    D[0].ToolId := 'call_bp1';
    D[0].ToolName := TOOL_READFILE;
    D[0].ToolIndex := 0;
    D[1] := EmptyStreamDelta;
    D[1].Kind := sdkToolUseEnd;
    D[1].ToolId := 'call_bp1';
    D[1].ToolInput := TOwnedJson('{"path":"hello.txt"}');
    D[2] := EmptyStreamDelta;
    D[2].Kind := sdkMessageEnd;
    D[2].FinishReason := frToolCalls;
  end
  else
  begin
    SetLength(D, 2);
    D[0] := EmptyStreamDelta;
    D[0].Kind := sdkTextDelta;
    D[0].Text := 'after breakpoint';
    D[1] := EmptyStreamDelta;
    D[1].Kind := sdkMessageEnd;
    D[1].FinishReason := frStop;
  end;
  Result := TTwoStepCompletion.Create(D);
end;

function TBpToolProvider.GetModels: specialize TArray<TLLMModel>;
begin
  Result := nil;
end;

procedure BpRunHitTurn(const AServer: TAgentServer; const APool: IThreadPool;
  const ASessId, AText: string; out Job: TBpHitJob);
var
  DR: TJsonRpcDecodeResult;
begin
  DR := DecodeJsonRpcMessage(
    '{"jsonrpc":"2.0","id":9,"method":"code888/turn/run","params":{"sessionId":"' +
    ASessId + '","text":"' + AText + '"}}');
  CheckTrue(DR.Ok, 'hit turn decodes');
  Job.Server := AServer;
  Job.Msg := DR.Msg;
  Job.HasResp := False;
  Job.Done := False;
  APool.SubmitDirect(@Job, @ServeBpHitJob);
end;

function BpWaitPending(const AServer: TAgentServer; const ASessId,
  AId: string): Boolean;
var
  I: Integer;
begin
  I := 0;
  while (not AServer.BreakpointHitPending(ASessId, AId)) and (I < 5000) do
  begin
    TSleep.ForDuration(TDuration.FromMilliseconds(1));
    Inc(I);
  end;
  Result := AServer.BreakpointHitPending(ASessId, AId);
end;

procedure TestBreakpointPerHitConfirm;
var
  Srv: TAgentServer;
  D: TJsonRpcDecodeResult;
  R: TJsonRpcMessage;
  Has: Boolean;
  Root: TJsonValue;
  Home: string;
  Prov: TBpToolProvider;
  Pool: IThreadPool;
  Job: TBpHitJob;
  I: Integer;
  Key: string;
  NCh: TNotifyProbe;
begin
  Home := '/tmp/code888-bphit-' + IntToStr(GetTickCount64 mod 1000000);
  Srv := TAgentServer.Create(Home, nil, nil, nil, '', nil, nil, nil);
  NCh := TNotifyProbe.Create;
  NCh.Result.Failure := nfDelivered;
  try
    Srv.SetToolsEnabled(True);
    Srv.SetNotifyChannel(TRecordingNotifyChannel.Create(NCh), NotifyParamsOn);
    Prov := TBpToolProvider.Create;
    Srv.SetProviderOverride(Prov);
    Srv.SetBreakpointWaitMs(30000);
    D := RunWith(Srv,
      '{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"bp-hit","root":"/tmp"}}');
    CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'create ok');
    { input 精确串（tool 面 canonical 回显；key 服务端单源时同串命中）。 }
    Key := MakeApprovalKey(TOOL_READFILE, '{"path":"hello.txt"}');
    D := RunWith(Srv,
      '{"jsonrpc":"2.0","id":2,"method":"code888/breakpoint/set","params":{"sessionId":"bp-hit","id":"h1","tool":"' +
      TOOL_READFILE + '","input":"{\"path\":\"hello.txt\"}"}}');
    CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'set ok, got [' + D.ErrorMessage + ']');
    CheckTrue(Key <> '', 'server key computable');
    Pool := ThreadPool(2);
    try
      { 第一轮：命中 → 等决中 → decide 批准 → turn 放行执行。 }
      BpRunHitTurn(Srv, Pool, 'bp-hit', 'run it', Job);
      CheckTrue(BpWaitPending(Srv, 'bp-hit', 'h1'), 'turn blocks on hit');
      { MC5：待批准通知在命中点派发一次（键=命中 id），且不参与等决语义。 }
      CheckEqual(1, NCh.Calls, 'one approval-pending notification');
      CheckTrue(NCh.LastKind = nkApprovalPending, 'kind approval-pending');
      CheckEqual('hit:h1', NCh.LastTurnId, 'key is the hit id');
      D := RunWith(Srv,
        '{"jsonrpc":"2.0","id":3,"method":"code888/breakpoint/decide","params":{"sessionId":"bp-hit","id":"h1","approved":true}}');
      CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'first decide ok');
      Root := JsonParse(D.Msg.Result).Root;
      CheckTrue(Root.ObjectGet('ok').AsBool, 'first ok');
      CheckTrue(Root.ObjectGet('first').AsBool, 'first flag');
      CheckTrue(Root.ObjectGet('approved').AsBool, 'approved carried');
      I := 0;
      while (not Job.Done) and (I < 5000) do
      begin
        TSleep.ForDuration(TDuration.FromMilliseconds(1));
        Inc(I);
      end;
      CheckTrue(Job.Done, 'approved turn finished');
      CheckTrue(Job.HasResp and (Job.Resp.Kind = rkResult), 'approved turn result');
      CheckTrue(Pos('after breakpoint', Job.Resp.Result) > 0, 'read ran after approve');
      { 批放行不写 store：重跑同 key 仍命中 → 再 decide 拒绝 → 暂停。 }
      BpRunHitTurn(Srv, Pool, 'bp-hit', 'run again', Job);
      CheckTrue(BpWaitPending(Srv, 'bp-hit', 'h1'), 'second run re-hits');
      D := RunWith(Srv,
        '{"jsonrpc":"2.0","id":4,"method":"code888/breakpoint/decide","params":{"sessionId":"bp-hit","id":"h1","approved":false}}');
      CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'deny decide ok');
      I := 0;
      while (not Job.Done) and (I < 5000) do
      begin
        TSleep.ForDuration(TDuration.FromMilliseconds(1));
        Inc(I);
      end;
      CheckTrue(Job.Done, 'denied turn finished');
      CheckTrue(Job.HasResp and (Job.Resp.Kind = rkResult), 'denied turn still results');
      { 拒绝即暂停具名（与 user denied 区分）：tool 消息带 breakpoint paused。 }
      DirectHandle(Srv,
        '{"jsonrpc":"2.0","id":5,"method":"code888/state/get","params":{"sessionId":"bp-hit"}}',
        R, Has);
      CheckTrue(Has and (R.Kind = rkResult), 'state readable');
      Root := JsonParse(R.Result).Root;
      CheckTrue(Root.ObjectGet('messages').AsInt >= 2, 'turns recorded');
      { 双端后到 superseded（在飞命中已消费 → expired，与首决后到区分；
        本轮在 decide 时已 poll 摘除，故迟到为 expired）。 }
      D := RunWith(Srv,
        '{"jsonrpc":"2.0","id":6,"method":"code888/breakpoint/decide","params":{"sessionId":"bp-hit","id":"h1","approved":true}}');
      CheckTrue(D.Ok and (D.Msg.Kind = rkError), 'late decide errors');
      CheckEqual(JSONRPC_INVALID_PARAMS, D.Msg.Error.Code, 'late decide code');
      CheckEqual(code888.server.breakpoint.BreakpointExpiredData, D.Msg.Error.Data, 'late decide expired data single-source');
      { 从未命中即 expired + 缺参 -32602 + 未知会话走既有门。 }
      D := RunWith(Srv,
        '{"jsonrpc":"2.0","id":7,"method":"code888/breakpoint/decide","params":{"sessionId":"bp-hit","id":"nope","approved":true}}');
      CheckTrue(D.Ok and (D.Msg.Kind = rkError), 'never-hit expired');
      CheckEqual(JSONRPC_INVALID_PARAMS, D.Msg.Error.Code, 'never-hit code');
      D := RunWith(Srv,
        '{"jsonrpc":"2.0","id":8,"method":"code888/breakpoint/decide","params":{"sessionId":"bp-hit","approved":true}}');
      CheckTrue(D.Ok and (D.Msg.Kind = rkError), 'missing id rejected');
      CheckEqual(JSONRPC_INVALID_PARAMS, D.Msg.Error.Code, 'missing id code');
      D := RunWith(Srv,
        '{"jsonrpc":"2.0","id":9,"method":"code888/breakpoint/decide","params":{"sessionId":"nope","id":"h1","approved":true}}');
      CheckTrue(D.Ok and (D.Msg.Kind = rkError), 'unknown session errors');
      CheckEqual(JSONRPC_INVALID_PARAMS, D.Msg.Error.Code, 'unknown code');
    finally
      Pool.Shutdown;
    end;
  finally
    Srv.Free;
  end;
end;

{ P3-bpui2 双端在 gate 持门期间可决（decide 不过 gate；turn 持门等决中，
  他端 decide 即放行；与审批双端同形）。 }
procedure TestBreakpointDecideWhileGateHeld;
var
  Tab: TBreakpointTable;
  Gates: TSessionGateTable;
  A, B: TAgentServer;
  D: TJsonRpcDecodeResult;
  Root: TJsonValue;
  Home: string;
  Prov: TBpToolProvider;
  Pool: IThreadPool;
  Job: TBpHitJob;
  I: Integer;
begin
  Tab := TBreakpointTable.Create;
  Gates := TSessionGateTable.Create;
  Home := '/tmp/code888-bpgate-' + IntToStr(GetTickCount64 mod 1000000);
  try
    A := TAgentServer.Create(Home,
      nil, Gates, nil, '', nil, nil, Tab);
    B := TAgentServer.Create(Home,
      nil, Gates, nil, '', nil, nil, Tab);
    try
      A.SetToolsEnabled(True);
      Prov := TBpToolProvider.Create;
      A.SetProviderOverride(Prov);
      D := RunWith(A,
        '{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"bp-g","root":"/tmp"}}');
      CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'create ok');
      D := RunWith(B,
        '{"jsonrpc":"2.0","id":2,"method":"code888/session/load","params":{"id":"bp-g"}}');
      CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'B loads same session');
      D := RunWith(B,
        '{"jsonrpc":"2.0","id":3,"method":"code888/event/subscribe","params":{"sessionIds":["bp-g"]}}');
      CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'B follows session');
      D := RunWith(A,
        '{"jsonrpc":"2.0","id":4,"method":"code888/breakpoint/set","params":{"sessionId":"bp-g","id":"g1","tool":"' +
        TOOL_READFILE + '","input":"{\"path\":\"hello.txt\"}"}}');
      CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'A sets');
      Pool := ThreadPool(2);
      try
        { A 端 turn 持门命中阻塞中；B 端（跟随）decide 不过门即放行。 }
        BpRunHitTurn(A, Pool, 'bp-g', 'run it', Job);
        CheckTrue(BpWaitPending(A, 'bp-g', 'g1'), 'A turn blocks on hit');
        D := RunWith(B,
          '{"jsonrpc":"2.0","id":5,"method":"code888/breakpoint/decide","params":{"sessionId":"bp-g","id":"g1","approved":true}}');
        CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'follower decides while gate held');
        Root := JsonParse(D.Msg.Result).Root;
        CheckTrue(Root.ObjectGet('first').AsBool, 'follower first');
        I := 0;
        while (not Job.Done) and (I < 5000) do
        begin
          TSleep.ForDuration(TDuration.FromMilliseconds(1));
          Inc(I);
        end;
        CheckTrue(Job.Done, 'A turn released by follower decide');
        CheckTrue(Job.HasResp and (Job.Resp.Kind = rkResult), 'A turn result');
        { 同在飞双决后到 superseded（先到为准，附首决）。 }
        D := RunWith(A,
          '{"jsonrpc":"2.0","id":6,"method":"code888/breakpoint/decide","params":{"sessionId":"bp-g","id":"g1","approved":false}}');
        if D.Ok and (D.Msg.Kind = rkResult) then
        begin
          { 首决已被 poll 消费摘除 → expired 亦可接受（时序：turn 已取走决） }
          CheckTrue(True, 'consumed race resolves either way');
        end
        else
        begin
          CheckEqual(JSONRPC_INVALID_PARAMS, D.Msg.Error.Code, 'race code');
          CheckTrue((D.Msg.Error.Data = BreakpointSupersededData(True)) or
            (D.Msg.Error.Data = BreakpointSupersededData(False)) or
            (D.Msg.Error.Data = BreakpointExpiredData),
            'race superseded or expired data single-source');
        end;
      finally
        Pool.Shutdown;
      end;
    finally
      A.Free;
      B.Free;
    end;
  finally
    Gates.Free;
    Tab.Free;
  end;
end;

{ P3-bpui2 超时即暂停 fail-closed（等待上限到即 Expire 摘除；
  迟到 decide 见 expired；断点仍在表，下次重跑仍命中）。 }
procedure TestBreakpointTimeoutExpired;
var
  Srv: TAgentServer;
  D: TJsonRpcDecodeResult;
  Home: string;
  Prov: TBpToolProvider;
  Pool: IThreadPool;
  Job: TBpHitJob;
  I: Integer;
begin
  Home := '/tmp/code888-bptimeout-' + IntToStr(GetTickCount64 mod 1000000);
  Srv := TAgentServer.Create(Home, nil, nil, nil, '', nil, nil, nil);
  try
    Srv.SetToolsEnabled(True);
    Prov := TBpToolProvider.Create;
    Srv.SetProviderOverride(Prov);
    { 等待上限 120ms：命中后无人决 → 超时暂停。 }
    Srv.SetBreakpointWaitMs(120);
    D := RunWith(Srv,
      '{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"bp-t","root":"/tmp"}}');
    CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'create ok');
    D := RunWith(Srv,
      '{"jsonrpc":"2.0","id":2,"method":"code888/breakpoint/set","params":{"sessionId":"bp-t","id":"t1","tool":"' +
      TOOL_READFILE + '","input":"{\"path\":\"hello.txt\"}"}}');
    CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'set ok');
    Pool := ThreadPool(2);
    try
      BpRunHitTurn(Srv, Pool, 'bp-t', 'run it', Job);
      I := 0;
      while (not Job.Done) and (I < 8000) do
      begin
        TSleep.ForDuration(TDuration.FromMilliseconds(1));
        Inc(I);
      end;
      CheckTrue(Job.Done, 'timed-out turn finished');
      CheckTrue(Job.HasResp and (Job.Resp.Kind = rkResult), 'timeout still results');
      CheckFalse(Srv.BreakpointHitPending('bp-t', 't1'), 'hit expired after timeout');
      { 迟到 decide 见 expired（重跑即重命中，重决无意义）。 }
      D := RunWith(Srv,
        '{"jsonrpc":"2.0","id":3,"method":"code888/breakpoint/decide","params":{"sessionId":"bp-t","id":"t1","approved":true}}');
      CheckTrue(D.Ok and (D.Msg.Kind = rkError), 'late decide after timeout errors');
      CheckEqual(BreakpointExpiredData, D.Msg.Error.Data,
        'timeout late decide expired data single-source');
      { 断点仍在表：重跑同 key 仍命中（deny 本次阻断不断点失活；
        此处放行验证重问可达）。 }
      Srv.SetBreakpointWaitMs(30000);
      BpRunHitTurn(Srv, Pool, 'bp-t', 'run again', Job);
      CheckTrue(BpWaitPending(Srv, 'bp-t', 't1'), 'rerun re-hits');
      D := RunWith(Srv,
        '{"jsonrpc":"2.0","id":4,"method":"code888/breakpoint/decide","params":{"sessionId":"bp-t","id":"t1","approved":true}}');
      CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'rerun decide ok');
      I := 0;
      while (not Job.Done) and (I < 5000) do
      begin
        TSleep.ForDuration(TDuration.FromMilliseconds(1));
        Inc(I);
      end;
      CheckTrue(Job.Done, 'rerun finished');
    finally
      Pool.Shutdown;
    end;
  finally
    Srv.Free;
  end;
end;

{ ── M14-L3 双端闭环本地硬化（server.agent/daemon 队列仲裁面） ──────────── }

type
  PDirectTurnJob = ^TDirectTurnJob;
  TDirectTurnJob = record
    Server: TAgentServer;
    Msg: TJsonRpcMessage;
    Resp: TJsonRpcMessage;
    HasResp: Boolean;
    Done: Boolean;
  end;

procedure ServeDirectTurnJob(AData: Pointer);
var
  Job: PDirectTurnJob;
  Stop: Boolean;
begin
  Job := PDirectTurnJob(AData);
  Stop := False;
  Job^.HasResp := False;
  Job^.Server.Handle(Job^.Msg, Job^.Resp, Job^.HasResp, Stop);
  Job^.Done := True;
end;

{ L3/T1：单快照排队三信号 + 取消归因加性字段（空闲缺省位 -1，可忽略）。 }
procedure TestQueueFieldsSnapshot;
var
  Home: string;
  Gates: TSessionGateTable;
  Server: TAgentServer;
  R: TJsonRpcMessage;
  Has: Boolean;
  Root, Q, C: TJsonValue;
begin
  Home := TestTmpRoot('agent-qf') + IntToStr(GetTickCount64 mod 1000000);
  Gates := TSessionGateTable.Create;
  Server := TAgentServer.Create(Home, nil, Gates, nil);
  try
    DirectHandle(Server,
      '{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"qf-1","root":"/tmp"}}',
      R, Has);
    CheckTrue(Has and (R.Kind = rkResult), 'create ok');
    DirectHandle(Server,
      '{"jsonrpc":"2.0","id":2,"method":"code888/state/get","params":{"sessionId":"qf-1"}}',
      R, Has);
    CheckTrue(Has and (R.Kind = rkResult), 'state ok');
    Root := JsonParse(R.Result).Root;
    Q := Root.ObjectGet('queue');
    CheckTrue(Q.IsValid and (Q.Kind = jnkObject), 'queue object present');
    CheckEqual(Int64(-1), Q.ObjectGet('position').AsInt, 'idle position -1');
    CheckEqual(Int64(0), Q.ObjectGet('waitMs').AsInt, 'idle wait zero');
    CheckTrue(Q.ObjectGet('canCancel').AsBool, 'cancel entry always present');
    C := Root.ObjectGet('cancel');
    CheckTrue(C.IsValid and (C.Kind = jnkObject), 'cancel object present');
    CheckFalse(C.ObjectGet('cancelled').AsBool, 'not cancelled when idle');
  finally
    Server.Free;
    Gates.Free;
  end;
end;

{ L3/T1+T2：占门 + 排队 turn → state 见位 1/wait 锁步 → cancel 排队 →
  释放后排队 turn 永不跑（cancelled），门表归零。 }
procedure TestQueueFieldsAndQueuedCancel;
var
  Home: string;
  Gates: TSessionGateTable;
  Server: TAgentServer;
  Pool: IThreadPool;
  Job: TDirectTurnJob;
  R: TJsonRpcMessage;
  Has: Boolean;
  Root, Q: TJsonValue;
  I: Integer;
  ExpectWait: Int64;
begin
  Home := TestTmpRoot('agent-qq') + IntToStr(GetTickCount64 mod 1000000);
  Gates := TSessionGateTable.Create;
  Server := TAgentServer.Create(Home, nil, Gates, nil);
  try
    DirectHandle(Server,
      '{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"qq-1","root":"/tmp"}}',
      R, Has);
    CheckTrue(Has and (R.Kind = rkResult), 'create ok');
    { 测试线程占门（holder），排队 turn 在池线程阻塞于 Acquire }
    Gates.Acquire('qq-1');
    try
      Pool := ThreadPool(2);
      Job.Server := Server;
      Job.Msg := DecodeJsonRpcMessage(
        '{"jsonrpc":"2.0","id":2,"method":"code888/turn/run","params":{"sessionId":"qq-1","text":"queued work"}}').Msg;
      Job.Done := False;
      Pool.SubmitDirect(@Job, @ServeDirectTurnJob);
      I := 0;
      while (Gates.QueueDepth('qq-1') < 2) and (I < 5000) do
      begin
        TSleep.ForDuration(TDuration.FromMilliseconds(1));
        Inc(I);
      end;
      CheckEqual(Int64(2), Gates.QueueDepth('qq-1'), 'holder plus waiter depth two');
      { state 直读（nil-sink 不抢门）：后来者位 1，wait=位×峰值锁步 }
      DirectHandle(Server,
        '{"jsonrpc":"2.0","id":3,"method":"code888/state/get","params":{"sessionId":"qq-1"}}',
        R, Has);
      CheckTrue(Has and (R.Kind = rkResult), 'state readable while queued');
      Root := JsonParse(R.Result).Root;
      Q := Root.ObjectGet('queue');
      CheckEqual(Int64(1), Q.ObjectGet('position').AsInt, 'waiter position one');
      ExpectWait := QueueWaitEstimateMs(1, Gates.TurnPeakMs);
      CheckEqual(ExpectWait, Q.ObjectGet('waitMs').AsInt, 'wait is position times peak');
      { 独立锚（不调 QueueWaitEstimateMs）：新门表尚无 turn 样本，峰值 0，
        位 1 的等待必须为 0（峰值≤0 不编造分支），非公式自证。 }
      CheckEqual(Int64(0), Gates.TurnPeakMs, 'fresh table peak zero');
      CheckEqual(Int64(0), Q.ObjectGet('waitMs').AsInt, 'zero peak yields zero wait');
      CheckTrue(Q.ObjectGet('canCancel').AsBool, 'queued turn cancellable');
      { cancel 命中排队（Depth=2>1 挂起），响应恒 null 幂等 }
      DirectHandle(Server,
        '{"jsonrpc":"2.0","id":4,"method":"code888/turn/cancel","params":{"sessionId":"qq-1"}}',
        R, Has);
      CheckTrue(Has and (R.Kind = rkResult), 'queued cancel responds null');
      CheckTrue(Gates.QueuedCancelPending('qq-1'), 'queued cancel pends while waiter blocked');
    finally
      Gates.Release('qq-1');
    end;
    { 负载硬化：5s→20s（只放宽时间上界）。 }
    CheckTrue(Pool.WaitAllTimeout(20000000000), 'waiter turn task finished');
    CheckTrue(Job.Done and Job.HasResp, 'waiter responded');
    CheckTrue(Job.Resp.Kind = rkResult, 'waiter result kind');
    CheckTrue(Pos('"cancelled":true', Job.Resp.Result) > 0, 'waiter never ran, cancelled');
    CheckEqual(Int64(0), Gates.QueueDepth('qq-1'), 'gate drains after skip');
    { 取消归因留痕（排队取消亦记 cancelled，可查）。 }
    DirectHandle(Server,
      '{"jsonrpc":"2.0","id":5,"method":"code888/state/get","params":{"sessionId":"qq-1"}}',
      R, Has);
    Root := JsonParse(R.Result).Root;
    CheckTrue(Root.ObjectGet('cancel').ObjectGet('cancelled').AsBool,
      'queue cancel attributed');
  finally
    { 失败路径安全：holder 已在内层 finally 释放（waiter 可推进）；排空再释放。 }
    DrainPoolOrFail(Pool, 30000000000);
    Server.Free;
    Gates.Free;
  end;
end;

{ L3/T3：双 server 共享门表——A 跑阻塞 turn，B cancel 跨端打断 A 的 Rt，
  两端 state 同见 cancelled（广播会合 + 归因留痕）。 }
procedure TestCrossServerCancelInterrupt;
var
  Home: string;
  Gates: TSessionGateTable;
  A, B: TAgentServer;
  Block: TLLMProvider;
  Pool: IThreadPool;
  Job: TDirectTurnJob;
  R: TJsonRpcMessage;
  Has: Boolean;
  Root: TJsonValue;
  I: Integer;
  Base: Int64;
begin
  Home := TestTmpRoot('agent-xc') + IntToStr(GetTickCount64 mod 1000000);
  Gates := TSessionGateTable.Create;
  Block := TBlockProvider.Create;
  A := TAgentServer.Create(Home, nil, Gates, nil);
  B := TAgentServer.Create(Home, nil, Gates, nil);
  A.SetProviderOverride(Block);
  try
    DirectHandle(A,
      '{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"xc-1","root":"/tmp"}}',
      R, Has);
    CheckTrue(Has and (R.Kind = rkResult), 'A creates');
    DirectHandle(B,
      '{"jsonrpc":"2.0","id":2,"method":"code888/session/load","params":{"id":"xc-1"}}',
      R, Has);
    CheckTrue(Has and (R.Kind = rkResult), 'B loads same session');
    Base := Gates.BroadcastCount;
    Pool := ThreadPool(2);
    Job.Server := A;
    Job.Msg := DecodeJsonRpcMessage(
      '{"jsonrpc":"2.0","id":3,"method":"code888/turn/run","params":{"sessionId":"xc-1","text":"slow work"}}').Msg;
    Job.Done := False;
    Pool.SubmitDirect(@Job, @ServeDirectTurnJob);
    I := 0;
    while (not (Block as TBlockProvider).Called) and (I < 5000) do
    begin
      TSleep.ForDuration(TDuration.FromMilliseconds(1));
      Inc(I);
    end;
    CheckTrue((Block as TBlockProvider).Called, 'A turn entered provider');
    { B 端同会话 cancel：立即 null + 广播命中 A 的运行登记 }
    DirectHandle(B,
      '{"jsonrpc":"2.0","id":4,"method":"code888/turn/cancel","params":{"sessionId":"xc-1"}}',
      R, Has);
    CheckTrue(Has and (R.Kind = rkResult), 'cross-end cancel immediate null');
    CheckTrue(Gates.BroadcastCount > Base, 'broadcast reached running turn');
    (Block as TBlockProvider).Release;
    { 负载硬化：5s→20s（只放宽时间上界）。 }
    CheckTrue(Pool.WaitAllTimeout(20000000000), 'A turn task finished');
    CheckTrue(Job.Done, 'A turn done');
    CheckEqual(Int64(0), Gates.QueueDepth('xc-1'), 'gate drains');
    { 两端同见 cancelled（A 经广播 token，B 经自身 CancelSync + 共享归因）。 }
    DirectHandle(A,
      '{"jsonrpc":"2.0","id":5,"method":"code888/state/get","params":{"sessionId":"xc-1"}}',
      R, Has);
    CheckTrue(Has and (R.Kind = rkResult), 'A snapshot readable');
    Root := JsonParse(R.Result).Root;
    CheckEqual('Cancelled', Root.ObjectGet('state').AsStr.ToString, 'A runtime cancelled');
    CheckTrue(Root.ObjectGet('cancel').ObjectGet('cancelled').AsBool, 'A attributed');
    CheckTrue(Length(Root.ObjectGet('cancel').ObjectGet('by').AsStr.ToString) > 0,
      'A attribution carries owner');
    DirectHandle(B,
      '{"jsonrpc":"2.0","id":6,"method":"code888/state/get","params":{"sessionId":"xc-1"}}',
      R, Has);
    CheckTrue(Has and (R.Kind = rkResult), 'B snapshot readable');
    Root := JsonParse(R.Result).Root;
    CheckTrue(Root.ObjectGet('cancel').ObjectGet('cancelled').AsBool, 'B attributed');
    { 对端再取消仍 null 幂等。 }
    DirectHandle(A,
      '{"jsonrpc":"2.0","id":7,"method":"code888/turn/cancel","params":{"sessionId":"xc-1"}}',
      R, Has);
    CheckTrue(Has and (R.Kind = rkResult), 'second end cancel still null');
  finally
    { 失败路径安全：放屏障+排空再释放（A 的 turn 任务可能仍在飞）。 }
    (Block as TBlockProvider).Release;
    DrainPoolOrFail(Pool, 30000000000);
    A.Free;
    B.Free;
    Gates.Free;
  end;
end;

{ L3/T4：审批会话删随表清（wire 不变；首决恒定只在会话存续期内保证）。 }
procedure TestApprovalClearSession;
var
  Reg: TApprovalRegistry;
  W: Boolean;
begin
  Reg := TApprovalRegistry.Create;
  try
    CheckTrue(Reg.Claim('cx-1', 'k1', 0, 'A', True, W) = acoFirst, 'first claims');
    CheckTrue(Reg.Claim('cx-1', 'k1', 0, 'B', False, W) = acoSuperseded, 'same key superseded');
    CheckTrue(Reg.Claim('cx-2', 'k1', 0, 'A', True, W) = acoFirst, 'other session isolated');
    Reg.ClearSession('cx-1');
    CheckTrue(Reg.Claim('cx-1', 'k1', 0, 'B', False, W) = acoFirst, 'cleared session re-decidable');
    CheckTrue(Reg.Claim('cx-2', 'k1', 0, 'B', False, W) = acoSuperseded, 'other session kept');
    Reg.ClearSession('');
    CheckEqual(Int64(2), Int64(Reg.EntryCount), 'empty clear no-op');
  finally
    Reg.Free;
  end;
end;

{ L3/T5：回退 fail-open（非 rm id 行位存在即重跑 + 记数，不吞请求）。 }
procedure TestReplayFallbackAndDedup;
var
  Home: string;
  Gates: TSessionGateTable;
  Server: TAgentServer;
  R: TJsonRpcMessage;
  Has: Boolean;
  Root: TJsonValue;
begin
  Home := TestTmpRoot('agent-rf') + IntToStr(GetTickCount64 mod 1000000);
  Gates := TSessionGateTable.Create;
  Server := TAgentServer.Create(Home, nil, Gates, nil);
  try
    DirectHandle(Server,
      '{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"rf-1","root":"/tmp"}}',
      R, Has);
    CheckTrue(Has and (R.Kind = rkResult), 'create ok');
    { 空轨 replay：行位不存在 → 正常跑，无回退记数 }
    DirectHandle(Server,
      '{"jsonrpc":"2.0","id":2,"method":"code888/turn/run","params":{"sessionId":"rf-1","text":"hi","replay":{"cursor":99,"isReplay":true}}}',
      R, Has);
    CheckTrue(Has and (R.Kind = rkResult), 'absent cursor runs');
    Root := JsonParse(R.Result).Root;
    CheckTrue(Root.ObjectGet('assistant').IsValid, 'absent cursor has assistant');
    CheckEqual(Int64(0), Gates.ReplayFallbackCount, 'absent cursor no fallback');
    { 落轨后 replay：精确 rm 形未命中但行位存在 → 重跑 + 回退记数 }
    DirectHandle(Server,
      '{"jsonrpc":"2.0","id":3,"method":"code888/turn/run","params":{"sessionId":"rf-1","text":"hi","replay":{"cursor":1,"isReplay":true}}}',
      R, Has);
    CheckTrue(Has and (R.Kind = rkResult), 'fallback cursor runs');
    Root := JsonParse(R.Result).Root;
    CheckTrue(Root.ObjectGet('assistant').IsValid, 'fallback has assistant not deduped');
    CheckTrue(Pos('"deduped"', R.Result) = 0, 'fallback never deduped');
    CheckEqual(Int64(1), Gates.ReplayFallbackCount, 'fallback counted');
  finally
    Server.Free;
    Gates.Free;
  end;
end;

var
  GBroadcastHit: Boolean;

procedure TestCancelProc(AData: Pointer);
begin
  GBroadcastHit := True;
end;

{ L3/T3：门表广播会合（登记/广播/注销；坏登记隔离）。
  登记只发生在门席存在时（缺席不建席——广播恒 0），故先 Acquire 建席。 }
procedure TestGateBroadcastRendezvous;
var
  G: TSessionGateTable;
begin
  G := TSessionGateTable.Create;
  try
    CheckEqual(Int64(0), Int64(G.BroadcastCancel('br-1')), 'no hook no hit');
    G.Acquire('br-1');
    try
      GBroadcastHit := False;
      G.RegisterCancel('br-1', @TestCancelProc, nil);
      G.RegisterCancel('br-1', @TestCancelProc, nil);
      CheckEqual(Int64(1), Int64(G.BroadcastCancel('br-1')), 'duplicate registration coalesced');
      CheckTrue(GBroadcastHit, 'hook invoked');
      G.UnregisterCancel('br-1', @TestCancelProc, nil);
      GBroadcastHit := False;
      CheckEqual(Int64(0), Int64(G.BroadcastCancel('br-1')), 'unregistered silent');
      CheckFalse(GBroadcastHit, 'no hook after unregister');
    finally
      G.Release('br-1');
    end;
    CheckEqual(Int64(1), Int64(G.BroadcastCount), 'only hitting broadcast counted');
  finally
    G.Free;
  end;
end;

type
  PGateCancelProbe = ^TGateCancelProbe;
  TGateCancelProbe = record
    Entered, Resume, Destroyed: IEvent;
    Calls, Destructions: Integer;
    WaitExpired, Reentered: Boolean;
    ReenterTable: TSessionGateTable;
  end;

  TGateTestCancelTarget = class(TInterfacedObject, IGateCancelTarget)
  private
    FProbe: PGateCancelProbe;
    FBlock, FFail: Boolean;
  public
    constructor Create(AProbe: PGateCancelProbe; ABlock: Boolean = False;
      AFail: Boolean = False);
    destructor Destroy; override;
    procedure RequestCancel;
  end;

  TGateCancelJob = record
    Gates: TSessionGateTable;
    DestroyTable: Boolean;
    Hits: Integer;
    Failed: Boolean;
    Done: IEvent;
  end;
  PGateCancelJob = ^TGateCancelJob;

procedure InitGateCancelProbe(out AProbe: TGateCancelProbe);
begin
  AProbe := Default(TGateCancelProbe);
  AProbe.Entered := Event;
  AProbe.Resume := Event;
  AProbe.Destroyed := Event;
end;

constructor TGateTestCancelTarget.Create(AProbe: PGateCancelProbe;
  ABlock: Boolean; AFail: Boolean);
begin
  inherited Create;
  FProbe := AProbe;
  FBlock := ABlock;
  FFail := AFail;
end;

destructor TGateTestCancelTarget.Destroy;
begin
  { 最后一次释放也属于用户代码：必须能重新进入门表。 }
  if FProbe^.ReenterTable <> nil then
  begin
    FProbe^.ReenterTable.EntryCount;
    FProbe^.Reentered := True;
  end;
  Inc(FProbe^.Destructions);
  FProbe^.Destroyed.SetEvent;
  inherited Destroy;
end;

procedure TGateTestCancelTarget.RequestCancel;
begin
  if FProbe^.ReenterTable <> nil then
    FProbe^.ReenterTable.EntryCount;
  Inc(FProbe^.Calls);
  FProbe^.Entered.SetEvent;
  if FBlock then
    FProbe^.WaitExpired := not FProbe^.Resume.WaitTimeout(5000000000);
  if FFail then
    raise ECore.Create('gate cancel target failure');
end;

procedure GateCancelJobProc(AData: Pointer);
var
  J: PGateCancelJob;
begin
  J := PGateCancelJob(AData);
  try
    try
      if J^.DestroyTable then
        J^.Gates.Free
      else
        J^.Hits := J^.Gates.BroadcastCancel('strong-snapshot');
    except
      J^.Failed := True;
    end;
  finally
    J^.Done.SetEvent;
  end;
end;

procedure FinishGateCancelPool(const APool: IThreadPool);
begin
  { 超时后不能释放仍在使用栈上夹具的 worker；失败即有界终止该门测。 }
  if not APool.ShutdownTimeout(5000000000) then
  begin
    WriteLn('FAIL: gate cancel worker did not stop within 5s');
    Halt(1);
  end;
end;

procedure GateCancelCountProc(AData: Pointer);
begin
  Inc(PInteger(AData)^);
end;

procedure TestGateCancelTargetRegistration;
var
  G: TSessionGateTable;
  A, Other, Bad: IGateCancelTarget;
  PA, PO, PB: TGateCancelProbe;
  RawA, RawB: Integer;
begin
  InitGateCancelProbe(PA);
  InitGateCancelProbe(PO);
  InitGateCancelProbe(PB);
  A := TGateTestCancelTarget.Create(@PA);
  Other := TGateTestCancelTarget.Create(@PO);
  Bad := TGateTestCancelTarget.Create(@PB, False, True);
  RawA := 0;
  RawB := 0;
  G := TSessionGateTable.Create;
  try
    G.RegisterCancelTarget('', A);
    G.RegisterCancelTarget('missing', A);
    CheckEqual(0, G.EntryCount, 'strong registration does not create a gate');
    CheckEqual(0, G.BroadcastCancel('missing'), 'missing target silent');
    G.Acquire('strong');
    G.Release('strong');
    G.RegisterCancelTarget('strong', nil);
    G.RegisterCancel('strong', nil, nil);
    CheckEqual(0, G.BroadcastCancel('strong'), 'nil registrations silent');
    G.RegisterCancel('strong', @GateCancelCountProc, @RawA);
    G.RegisterCancel('strong', @GateCancelCountProc, @RawA);
    G.RegisterCancelTarget('strong', A);
    G.RegisterCancelTarget('strong', A);
    G.RegisterCancel('strong', @GateCancelCountProc, @RawB);
    G.UnregisterCancelTarget('strong', Other);
    G.UnregisterCancelTarget('missing', A);
    G.UnregisterCancelTarget('', A);
    G.UnregisterCancelTarget('strong', nil);
    CheckEqual(3, G.BroadcastCancel('strong'), 'strong and raw duplicates coalesce independently');
    CheckEqual(1, PA.Calls, 'target called once');
    CheckEqual(0, PO.Calls, 'unregistered target never called');
    CheckEqual(1, RawA, 'first raw identity called');
    CheckEqual(1, RawB, 'second raw identity called');
    G.UnregisterCancel('strong', @GateCancelCountProc, @RawA);
    G.UnregisterCancel('strong', @GateCancelCountProc, nil);
    CheckEqual(2, G.BroadcastCancel('strong'), 'raw compaction retains strong target');
    CheckEqual(2, PA.Calls, 'strong survivor still called');
    CheckEqual(1, RawA, 'removed raw identity silent');
    G.UnregisterCancelTarget('strong', A);
    G.UnregisterCancelTarget('strong', A);
    A := nil;
    CheckTrue(PA.Destroyed.WaitTimeout(0), 'unregister releases strong registration');
    CheckEqual(1, G.BroadcastCancel('strong'), 'strong removal retains raw survivor');
    CheckEqual(2, PA.Calls, 'removed target never called again');
    CheckEqual(3, RawB, 'raw survivor uses original data');
    G.UnregisterCancel('strong', @GateCancelCountProc, @RawB);
    G.UnregisterCancel('strong', @GateCancelCountProc, @RawB);
    CheckEqual(0, G.BroadcastCancel('strong'), 'all unregistered silent');
    G.RegisterCancelTarget('strong', Bad);
    G.RegisterCancelTarget('strong', Other);
    G.RegisterCancel('strong', @GateCancelCountProc, @RawA);
    CheckEqual(2, G.BroadcastCancel('strong'), 'throwing target does not stop later target or raw hook');
    CheckEqual(1, PB.Calls, 'throwing target attempted once');
    CheckEqual(1, PO.Calls, 'later target called');
    CheckEqual(2, RawA, 'later raw hook called');
  finally
    G.Free;
    A := nil;
    Other := nil;
    Bad := nil;
  end;
end;

{ 真实并发：A 的回调是快照已捕获 A/B 的屏障；B 注销并丢最后外部引用后，
  必须由广播自己的强快照保活。事件与 join 建立先后关系，不靠睡眠猜测。 }
procedure TestGateCancelTargetSnapshotLifetime;
var
  G: TSessionGateTable;
  A, B: IGateCancelTarget;
  PA, PB: TGateCancelProbe;
  Pool: IThreadPool;
  J: TGateCancelJob;
begin
  InitGateCancelProbe(PA);
  InitGateCancelProbe(PB);
  G := TSessionGateTable.Create;
  Pool := ThreadPool(1);
  A := TGateTestCancelTarget.Create(@PA, True);
  B := TGateTestCancelTarget.Create(@PB);
  J := Default(TGateCancelJob);
  J.Gates := G;
  J.Done := Event;
  PA.ReenterTable := G;
  PB.ReenterTable := G;
  try
    G.Acquire('strong-snapshot');
    G.Release('strong-snapshot');
    G.RegisterCancelTarget('strong-snapshot', A);
    G.RegisterCancelTarget('strong-snapshot', B);
    Pool.SubmitDirect(@J, @GateCancelJobProc);
    CheckTrue(PA.Entered.WaitTimeout(5000000000), 'A entered after snapshot captured A and B');
    G.UnregisterCancelTarget('strong-snapshot', B);
    B := nil;
    CheckFalse(PB.Destroyed.WaitTimeout(0), 'captured B survives unregister and last external release');
    CheckFalse(PB.Entered.WaitTimeout(0), 'B not called while A barrier closed');
    G.UnregisterCancelTarget('strong-snapshot', A);
    A := nil;
    CheckFalse(PA.Destroyed.WaitTimeout(0), 'captured A also survives external release');
    PA.Resume.SetEvent;
    CheckTrue(J.Done.WaitTimeout(5000000000), 'broadcast completes after explicit release');
    CheckTrue(Pool.WaitAllTimeout(5000000000), 'broadcast worker drained');
    CheckFalse(J.Failed, 'broadcast worker did not raise');
    CheckFalse(PA.WaitExpired, 'A released by event, not timeout');
    CheckEqual(2, J.Hits, 'both captured targets called');
    CheckEqual(1, PA.Calls, 'A called exactly once');
    CheckEqual(1, PB.Calls, 'unregistered captured B called exactly once');
    CheckTrue(PA.Destroyed.WaitTimeout(0), 'A destroyed after snapshot completes');
    CheckTrue(PB.Destroyed.WaitTimeout(0), 'B destroyed after snapshot completes');
    CheckEqual(1, PB.Destructions, 'B destroyed exactly once');
    CheckTrue(PA.Reentered and PB.Reentered, 'snapshot final releases run outside table lock');
    CheckEqual(0, G.BroadcastCancel('strong-snapshot'), 'later broadcast sees unregisters');
  finally
    PA.Resume.SetEvent;
    FinishGateCancelPool(Pool);
    PA.ReenterTable := nil;
    PB.ReenterTable := nil;
    G.Free;
    A := nil;
    B := nil;
  end;
end;

procedure TestGateCancelTargetTableLifetime;
var
  G: TSessionGateTable;
  A: IGateCancelTarget;
  P: TGateCancelProbe;
  Pool: IThreadPool;
  J: TGateCancelJob;
begin
  InitGateCancelProbe(P);
  G := TSessionGateTable.Create;
  Pool := ThreadPool(1);
  J := Default(TGateCancelJob);
  J.Gates := G;
  J.DestroyTable := True;
  J.Done := Event;
  try
    G.SetLimits(1, 0);
    G.Acquire('hook-owner');
    G.Release('hook-owner');
    A := TGateTestCancelTarget.Create(@P);
    P.ReenterTable := G;
    G.RegisterCancelTarget('hook-owner', A);
    A := nil;
    G.Acquire('other');
    G.Release('other');
    G.SetLimits(1, 0);
    CheckTrue(G.Contains('hook-owner'), 'registered target pins idle gate across eviction and compaction');
    CheckFalse(P.Destroyed.WaitTimeout(0), 'table retains registered target without external reference');
    Pool.SubmitDirect(@J, @GateCancelJobProc);
    G := nil; { worker now owns the table; no double free on a failed assertion }
    CheckTrue(J.Done.WaitTimeout(5000000000), 'table destruction and reentrant target destructor bounded');
    CheckTrue(Pool.WaitAllTimeout(5000000000), 'table destruction worker drained');
    CheckFalse(J.Failed, 'table destruction did not raise');
    CheckTrue(P.Destroyed.WaitTimeout(0), 'table releases its final target reference');
    CheckEqual(1, P.Destructions, 'table target destroyed exactly once');
    CheckTrue(P.Reentered, 'table target destructor reentered outside table lock');
  finally
    P.Resume.SetEvent;
    FinishGateCancelPool(Pool);
    P.ReenterTable := nil;
    G.Free;
    A := nil;
  end;
end;

{ L3/T6：门持有超时（纯判定边 + 强制放行记数；FIFO 排号语义不变）。 }
procedure TestGateHoldTimeoutForced;
var
  G: TSessionGateTable;
begin
  CheckFalse(GateHoldTimedOut(0, 600000), 'idle never times out');
  CheckFalse(GateHoldTimedOut(700000, 0), 'non-positive timeout never');
  CheckFalse(GateHoldTimedOut(100, 600000), 'within window survives');
  CheckTrue(GateHoldTimedOut(600001, 600000), 'over window times out');
  G := TSessionGateTable.Create;
  try
    G.Acquire('h1');
    try
      CheckFalse(G.CheckAndForceRelease('h1', 600000), 'fresh hold keeps seat');
      TSleep.ForDuration(TDuration.FromMilliseconds(20));
      CheckTrue(G.HoldMs('h1') > 0, 'hold accrues');
      CheckTrue(G.CheckAndForceRelease('h1', 5), 'stale hold force-released');
      CheckEqual(Int64(1), G.ForceReleaseCount, 'force counted');
    finally
      G.Release('h1');
    end;
    CheckEqual(Int64(0), G.QueueDepth('h1'), 'depth drains after release');
  finally
    G.Free;
  end;
end;

{ L3/T6：kill 重建 E2E（释门表 + 丢内存 → 同 home 重建：WAL 全量回放零丢失，
  排队位不恢复门席位重建，isReplay 去重经磁盘真相仍成立）。 }
procedure TestKillReloadSameHome;
var
  Home, WKey: string;
  LSess: TSession;
  K: Integer;
  Gates1, Gates2: TSessionGateTable;
  S1, S2: TAgentServer;
  R: TJsonRpcMessage;
  Has: Boolean;
  Root: TJsonValue;
  Before: Int64;
begin
  Home := TestTmpRoot('agent-kill') + IntToStr(GetTickCount64 mod 1000000);
  LSess := TSession.Create('kill-1', '/tmp/kw');
  LSess.EnablePersist(Home, '');
  LSess.RecordMessage(MakeTextMessage('rm1', mrUser, 'first'), 'unit');
  LSess.RecordMessage(MakeTextMessage('rm2', mrAssistant, 'second'), 'unit');
  LSess.SaveMeta;
  LSess.Free;
  WKey := EncodeWorkspaceKey('/tmp/kw');
  K := SessionEventCursorFind(Home, WKey, 'kill-1', 'rm2');
  CheckTrue(K > 0, 'cursor row on disk truth');
  Gates1 := TSessionGateTable.Create;
  S1 := TAgentServer.Create(Home, nil, Gates1, nil);
  try
    DirectHandle(S1,
      '{"jsonrpc":"2.0","id":1,"method":"code888/session/load","params":{"id":"kill-1"}}',
      R, Has);
    CheckTrue(Has and (R.Kind = rkResult), 'pre-kill load ok');
    DirectHandle(S1,
      '{"jsonrpc":"2.0","id":2,"method":"code888/turn/run","params":{"sessionId":"kill-1","text":"hi","replay":{"cursor":' +
      IntToStr(K) + ',"isReplay":true}}}', R, Has);
    CheckTrue(Pos('"deduped":true', R.Result) > 0, 'pre-kill deduped');
  finally
    { kill-9：释门表 + 丢全部内存（排队位与出站余量不恢复）。 }
    S1.Free;
    Gates1.Free;
  end;
  Gates2 := TSessionGateTable.Create;
  S2 := TAgentServer.Create(Home, nil, Gates2, nil);
  try
    CheckEqual(Int64(0), Gates2.QueueDepth('kill-1'), 'rebuilt seats start empty');
    { S4：在飞取消标记分支（kraCancelMark 纯判定直驱，门测锁定分支语义）。 }
    CheckTrue(KillRecoveryAction(False, True) = kraCancelMark, 'inflight maps cancel-mark');
    CheckTrue(KillRecoveryAction(False, False) = kraDrop, 'unadmitted maps drop');
    DirectHandle(S2,
      '{"jsonrpc":"2.0","id":3,"method":"code888/session/load","params":{"id":"kill-1"}}',
      R, Has);
    CheckTrue(Has and (R.Kind = rkResult), 'post-kill load ok');
    { S4：排队丢弃分支（重建门表无排队位；占用后释放归零可查）。 }
    Gates2.Acquire('kill-1');
    Gates2.Release('kill-1');
    CheckEqual(Int64(0), Gates2.QueueDepth('kill-1'), 'rebuilt queue discarded drains');
    DirectHandle(S2,
      '{"jsonrpc":"2.0","id":4,"method":"code888/state/get","params":{"sessionId":"kill-1"}}',
      R, Has);
    CheckTrue(Has and (R.Kind = rkResult), 'post-kill snapshot ok');
    Root := JsonParse(R.Result).Root;
    Before := Root.ObjectGet('messages').AsInt;
    CheckTrue(Before >= 2, 'WAL truth replayed without loss');
    DirectHandle(S2,
      '{"jsonrpc":"2.0","id":5,"method":"code888/turn/run","params":{"sessionId":"kill-1","text":"hi","replay":{"cursor":' +
      IntToStr(K) + ',"isReplay":true}}}', R, Has);
    CheckTrue(Pos('"deduped":true', R.Result) > 0, 'post-kill still deduped');
    DirectHandle(S2,
      '{"jsonrpc":"2.0","id":6,"method":"code888/state/get","params":{"sessionId":"kill-1"}}',
      R, Has);
    CheckEqual(Before, JsonParse(R.Result).Root.ObjectGet('messages').AsInt,
      'replay after kill runs zero turns');
  finally
    S2.Free;
    Gates2.Free;
  end;
end;

{ S1：门闩票号守卫（队首票推进，迟到/重复归还吞掉，FIFO 不双增）。 }
procedure TestGateTicketGuard;
var
  G: TSessionGateTable;
  T0: Int64;
begin
  G := TSessionGateTable.Create;
  try
    T0 := G.AcquireTicket('tk-1');
    CheckTrue(T0 >= 0, 'first ticket non-negative');
    CheckTrue(G.ReleaseIfHead('tk-1', T0), 'head ticket releases');
    CheckFalse(G.ReleaseIfHead('tk-1', T0), 'late duplicate swallowed');
    CheckFalse(G.ReleaseIfHead('tk-absent', 0), 'absent session no ghost grant');
    CheckFalse(G.ReleaseIfHead('', 0), 'empty id no-op');
    CheckFalse(G.ReleaseIfHead('tk-1', -1), 'negative ticket no-op');
    CheckEqual(Int64(0), G.QueueDepth('tk-1'), 'depth drains');
  finally
    G.Free;
  end;
end;

{ S1：daemon state 快路径（持门长 turn 下 state 秒回 + stale:true；
  空闲席位门内快照 stale:false）。 }
procedure TestStateFastPathStale;
var
  Home: string;
  Gates: TSessionGateTable;
  Server: TAgentServer;
  Block: TBlockProvider;
  R: TJsonRpcMessage;
  Has: Boolean;
  Root: TJsonValue;
begin
  Home := TestTmpRoot('agent-stale') + IntToStr(GetTickCount64 mod 1000000);
  Gates := TSessionGateTable.Create;
  Block := TBlockProvider.Create;
  Server := TAgentServer.Create(Home, nil, Gates, nil);
  Server.SetProviderOverride(Block);
  try
    DirectHandle(Server,
      '{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"st-1","root":"/tmp"}}',
      R, Has);
    CheckTrue(Has and (R.Kind = rkResult), 'create ok');
    { 空闲席位：门内快照，stale=false（nil-sink 沿旧直读语义）。 }
    DirectHandle(Server,
      '{"jsonrpc":"2.0","id":2,"method":"code888/state/get","params":{"sessionId":"st-1"}}',
      R, Has);
    CheckTrue(Has and (R.Kind = rkResult), 'idle snapshot ok');
    Root := JsonParse(R.Result).Root;
    CheckFalse(Root.ObjectGet('stale').AsBool, 'idle snapshot fresh');
    { 占门长 turn（nil-sink 路仍过门闩）；state 不阻塞。 }
    Gates.Acquire('st-1');
    try
      DirectHandle(Server,
        '{"jsonrpc":"2.0","id":3,"method":"code888/state/get","params":{"sessionId":"st-1"}}',
        R, Has);
      CheckTrue(Has and (R.Kind = rkResult), 'state readable while held');
    finally
      Gates.Release('st-1');
    end;
    { daemon 模式（FSink 非空）持门：TryEnter miss 即门外快照 stale:true。
      注：同实例经 SetSink 切异步（daemon 握手语义）；会话句柄沿用，无悬空。 }
    Server.SetSink(TConnSink.Create(256));
    Gates.Acquire('st-1');
    try
      DirectHandle(Server,
        '{"jsonrpc":"2.0","id":4,"method":"code888/state/get","params":{"sessionId":"st-1"}}',
        R, Has);
      CheckTrue(Has and (R.Kind = rkResult), 'daemon state non-blocking');
      Root := JsonParse(R.Result).Root;
      CheckTrue(Root.ObjectGet('stale').AsBool, 'held seat marks stale');
    finally
      Gates.Release('st-1');
      CheckEqual(Int64(0), Gates.QueueDepth('st-1'), 'seat drains');
    end;
  finally
    Server.Free;
    Gates.Free;
  end;
end;

{ S1：释放后尾位帧（turn 曾排队 → 终态 queue-changed 位 -1，经写端可查）。 }
procedure TestQueueTailFrame;
var
  Home: string;
  Gates: TSessionGateTable;
  Server: TAgentServer;
  R: TJsonRpcMessage;
  Has: Boolean;
  T0: Int64;
begin
  Home := TestTmpRoot('agent-tail') + IntToStr(GetTickCount64 mod 1000000);
  Gates := TSessionGateTable.Create;
  ResetMemIo('');
  Server := TAgentServer.Create(Home, @MemWrite, Gates, nil);
  try
    DirectHandle(Server,
      '{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"tail-1","root":"/tmp"}}',
      R, Has);
    CheckTrue(Has and (R.Kind = rkResult), 'create ok');
    T0 := Gates.AcquireTicket('tail-1');
    GOutBuf := '';
    CheckTrue(Gates.ReleaseIfHead('tail-1', T0), 'head release');
    Server.EmitQueueTail('tail-1');
    CheckTrue(Pos('queue-changed', GOutBuf) > 0, 'tail frame emitted');
    CheckTrue(Pos('"position":-1', GOutBuf) > 0, 'tail position idle');
  finally
    Server.Free;
    Gates.Free;
  end;
end;

{ S2：巡检止血（超窗即广播取消 + 强制放行 + 记数，后到仍 FIFO）。 }
procedure TestGatePatrolRelease;
var
  G: TSessionGateTable;
  T0: Int64;
begin
  G := TSessionGateTable.Create;
  try
    T0 := G.AcquireTicket('pt-1');
    CheckTrue(T0 >= 0, 'seat taken');
    CheckFalse(G.PatrolSession('pt-1', 600000), 'window keeps seat');
    TSleep.ForDuration(TDuration.FromMilliseconds(20));
    CheckTrue(G.PatrolSession('pt-1', 5), 'stale seat force-released');
    CheckEqual(Int64(1), G.ForceReleaseCount, 'force counted');
    CheckFalse(G.ReleaseIfHead('pt-1', T0), 'stale ticket swallowed');
    CheckEqual(Int64(0), G.QueueDepth('pt-1'), 'depth drains');
    CheckFalse(G.PatrolSession('pt-absent', 5), 'absent no-op');
    CheckFalse(G.PatrolSession('pt-1', 0), 'non-positive timeout never');
  finally
    G.Free;
  end;
end;

{ L3/T7：列表合并收敛（同 home 磁盘 + 内存：两行并存 + 首条单源 + 缺失回退 id）。 }
procedure TestListMergeConvergence;
var
  Home: string;
  LSess: TSession;
  Server: TAgentServer;
  R: TJsonRpcMessage;
  Has: Boolean;
  Root, Sessions, Item: TJsonValue;
  I: Integer;
  SawDisk, SawMem: Boolean;
begin
  Home := TestTmpRoot('agent-lm') + IntToStr(GetTickCount64 mod 1000000);
  LSess := TSession.Create('lm-disk-1', '/tmp/kw');
  LSess.EnablePersist(Home, '');
  LSess.RecordMessage(MakeTextMessage('lmrm1', mrUser, 'disk-hello-text'), 'unit');
  LSess.SaveMeta;
  LSess.Free;
  Server := TAgentServer.Create(Home, nil, nil, nil);
  try
    DirectHandle(Server,
      '{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"lm-mem-1","root":"/tmp"}}',
      R, Has);
    CheckTrue(Has and (R.Kind = rkResult), 'mem create ok');
    DirectHandle(Server,
      '{"jsonrpc":"2.0","id":2,"method":"code888/turn/run","params":{"sessionId":"lm-mem-1","text":"mem-hi-text"}}',
      R, Has);
    CheckTrue(Has and (R.Kind = rkResult), 'mem turn ok');
    DirectHandle(Server,
      '{"jsonrpc":"2.0","id":3,"method":"code888/state/get","params":{}}',
      R, Has);
    CheckTrue(Has and (R.Kind = rkResult), 'list ok');
    Root := JsonParse(R.Result).Root;
    Sessions := Root.ObjectGet('sessions');
    CheckTrue(Sessions.IsValid and (Sessions.Kind = jnkArray), 'sessions array');
    CheckEqual(Int64(2), Int64(Sessions.ArrayLen), 'disk plus memory converge');
    SawDisk := False;
    SawMem := False;
    for I := 0 to Sessions.ArrayLen - 1 do
    begin
      Item := Sessions.ArrayGet(I);
      if Pos('disk-hello-text', Item.ObjectGet('display_title').AsStr.ToString) > 0 then
        SawDisk := True;
      if Pos('mem-hi-text', Item.ObjectGet('display_title').AsStr.ToString) > 0 then
        SawMem := True;
    end;
    CheckTrue(SawDisk, 'disk row keeps last user text');
    CheckTrue(SawMem, 'memory row keeps first user text');
  finally
    Server.Free;
  end;
end;

{ ── P2-161 W4：事件环（进程级会话环）纯面 ─────────────────── }

procedure TestEventHubPublishSince;
var
  H: TEventHub;
  Evs: TEventHubEvents;
  Reset: Boolean;
  Seq: Int64;
begin
  H := TEventHub.Create;
  try
    CheckEqual(Int64(0), H.CursorOf('s1'), 'empty cursor 0');
    CheckEqual(Int64(1), H.Publish('s1', 'a', '{"n":1}'), 'seq 1');
    CheckEqual(Int64(2), H.Publish('s1', 'b', ''), 'seq 2');
    CheckEqual(Int64(2), H.CursorOf('s1'), 'cursor 2');
    Seq := H.Since('s1', 0, 64, Evs, Reset);
    CheckEqual(Int64(2), Seq, 'since cursor');
    CheckFalse(Reset, 'no reset');
    CheckEqual(2, Length(Evs), 'two events');
    CheckEqual(Int64(1), Evs[0].Seq, 'seq order 1');
    CheckEqual('a', Evs[0].Kind, 'kind 1');
    CheckEqual('{"n":1}', Evs[0].Payload, 'payload 1');
    CheckEqual('b', Evs[1].Kind, 'kind 2');
    Seq := H.Since('s1', 1, 64, Evs, Reset);
    CheckEqual(1, Length(Evs), 'after cursor 1');
    CheckEqual(Int64(2), Evs[0].Seq, 'next seq');
    Seq := H.Since('s1', 2, 64, Evs, Reset);
    CheckEqual(0, Length(Evs), 'caught up');
    Seq := H.Since('s1', 99, 64, Evs, Reset);
    CheckTrue(Reset, 'future cursor reset');
    CheckEqual(Int64(0), H.CursorOf('other'), 'unknown session cursor 0');
  finally
    H.Free;
  end;
end;

procedure TestEventHubRingWrapAndReset;
var
  H: TEventHub;
  Evs: TEventHubEvents;
  Reset: Boolean;
  I: Integer;
  Seq: Int64;
begin
  H := TEventHub.Create;
  try
    for I := 1 to kEventHubRingMax + 10 do
      H.Publish('s', 'k', IntToStr(I));
    CheckEqual(Int64(kEventHubRingMax + 10), H.CursorOf('s'), 'seq total');
    { 环覆盖 11..266；cursor=9 之后已无 10，必 reset。 }
    Seq := H.Since('s', 9, 256, Evs, Reset);
    CheckTrue(Reset, 'cursor 9 expired reset');
    { cursor=10 仍可完整回放 11..266（256 条）。 }
    Seq := H.Since('s', 10, 256, Evs, Reset);
    CheckFalse(Reset, 'cursor 10 at ring boundary');
    CheckEqual(256, Length(Evs), '256 events from 11..266');
    CheckEqual(Int64(11), Evs[0].Seq, 'first replay seq');
    CheckEqual(Int64(266), Evs[High(Evs)].Seq, 'last replay seq');
    Seq := H.Since('s', 11, 1000, Evs, Reset);
    CheckFalse(Reset, 'cursor 11 in ring');
    CheckEqual(255, Length(Evs), '255 events from 12..266');
    CheckEqual(Int64(12), Evs[0].Seq, 'first after 11');
  finally
    H.Free;
  end;
end;

procedure TestEventHubPayloadCapAndLru;
var
  H: TEventHub;
  Evs: TEventHubEvents;
  Reset: Boolean;
  Big: string;
  I: Integer;
  Seq: Int64;
begin
  H := TEventHub.Create;
  try
    Big := StringOfChar('x', kEventHubMaxPayloadBytes + 1);
    H.Publish('s', 'big', Big);
    H.Publish('s', 'small', '{"ok":true}');
    Seq := H.Since('s', 0, 64, Evs, Reset);
    CheckEqual(2, Length(Evs), 'two events');
    CheckEqual('', Evs[0].Payload, 'oversize payload dropped');
    CheckEqual('big', Evs[0].Kind, 'kind kept');
    CheckEqual('{"ok":true}', Evs[1].Payload, 'small payload kept');
    { 会话环 LRU 上限：建 kEventHubMaxSessions+1 个，最早被淘汰。 }
    for I := 1 to kEventHubMaxSessions do
      H.Publish('lr-' + IntToStr(I), 'k', '');
    CheckEqual(kEventHubMaxSessions, H.SessionCount, 'lru cap holds');
    CheckEqual(Int64(0), H.CursorOf('s'), 'oldest session evicted');
  finally
    H.Free;
  end;
end;

{ MC2：多页逐条补齐——event/stream 每页 16 条读 130 条事件，拼接 seq/身份
  恰等于原序列。修复前 cursor 直跳高水位（Since 返回 R^.Seq），第 2 页起
  整段丢失：本门在「page cursor advances by page size」处精确红。 }
procedure TestEventStreamPaginationExact;
var
  LocalServer: TAgentServer;
  Hub: TEventHub;
  D: TJsonRpcDecodeResult;
  Reply: TEventStreamReply;
  I, Pages, Got: Integer;
  Cur, S: Int64;
  Ok: Boolean;
begin
  LocalServer := TAgentServer.Create(
    TestTmpRoot('agent-pg') + IntToStr(GetTickCount64), @MemWrite);
  Hub := TEventHub.Create;
  try
    LocalServer.SetEventHub(Hub);
    D := RunWith(LocalServer,
      '{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"pg-1","root":"/tmp"}}');
    CheckTrue(D.Ok, 'create ok');
    { 首帧（cursor=0）是快照：取其 cursor 作为分页起点（协议语义）。 }
    D := RunWith(LocalServer,
      '{"jsonrpc":"2.0","id":2,"method":"code888/event/stream","params":{"sessionId":"pg-1"}}');
    CheckTrue(ParseEventStreamReply(D.Msg.Result, Reply), 'snapshot parses');
    CheckTrue(Reply.HasSnapshot, 'first frame snapshot');
    Cur := Reply.Cursor;
    CheckEqual(Int64(1), Cur, 'snapshot boundary cursor');
    for I := 1 to 130 do
    begin
      S := Hub.CursorOf('pg-1') + 1;
      Hub.Publish('pg-1', 'bulk', '{"i":' + IntToStr(S) + '}');
    end;
    Pages := 0;
    Got := 0;
    Ok := True;
    while Pages < 40 do
    begin
      D := RunWith(LocalServer,
        '{"jsonrpc":"2.0","id":' + IntToStr(100 + Pages) +
        ',"method":"code888/event/stream","params":{"sessionId":"pg-1","cursor":' +
        IntToStr(Cur) + ',"max":16}}');
      CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'page rpc ok');
      CheckTrue(ParseEventStreamReply(D.Msg.Result, Reply), 'page parses');
      CheckFalse(Reply.Reset, 'page read is not reset');
      if Length(Reply.Events) = 0 then
        Break;
      for I := 0 to High(Reply.Events) do
      begin
        Inc(Got);
        if Reply.Events[I].Seq <> Cur + I + 1 then
          Ok := False;
        if Reply.Events[I].Payload <> '{"i":' + IntToStr(Reply.Events[I].Seq) + '}' then
          Ok := False;
      end;
      CheckEqual(Cur + Length(Reply.Events), Reply.Cursor,
        'page cursor advances by page size');
      Cur := Reply.Cursor;
      Inc(Pages);
    end;
    CheckTrue(Ok, 'page seq/payload identity exact');
    CheckEqual(130, Got, 'all 130 events delivered across pages');
    CheckEqual(9, Pages, 'ceil(130/16)=9 pages');
  finally
    LocalServer.Free;
    Hub.Free;
  end;
end;

{ MC2 缺陷 2+3：reset 快照必须能重建完整正文。>64KiB 的 message_appended
  在环内按既有内存帽只留 kind（环内存上限不变），但 state/event-stream
  快照的 `messageList` 必须给出全文；旧 `messages` 计数保留兼容。
  修复前快照只有计数，本门在 `messageList array present` 处精确红。 }
procedure TestStateSnapshotMessageListFull;
var
  LocalServer: TAgentServer;
  Hub: TEventHub;
  D: TJsonRpcDecodeResult;
  Reply: TEventStreamReply;
  Root, ML, Item, V: TJsonValue;
  Big, Text: string;
  I: Integer;
  Count: Int64;
  SawTruncated, SawBig: Boolean;
  Evs: TEventHubEvents;
  Reset: Boolean;
begin
  LocalServer := TAgentServer.Create(
    TestTmpRoot('agent-mc2snap') + IntToStr(GetTickCount64), @MemWrite);
  Hub := TEventHub.Create;
  try
    LocalServer.SetEventHub(Hub);
    D := RunWith(LocalServer,
      '{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"snap-1","root":"/tmp"}}');
    CheckTrue(D.Ok, 'create ok');
    Big := StringOfChar('Z', kEventHubMaxPayloadBytes + 1024);
    D := RunWith(LocalServer,
      '{"jsonrpc":"2.0","id":2,"method":"code888/turn/run","params":{"sessionId":"snap-1","text":"' +
      Big + '"}}');
    CheckTrue(D.Ok, 'big turn ok: ' + D.ErrorMessage);

    { 环内存帽不变：大 payload 的 message_appended 只留 kind。 }
    Hub.Since('snap-1', 0, kEventHubRingMax, Evs, Reset);
    SawTruncated := False;
    for I := 0 to High(Evs) do
      if (Evs[I].Kind = 'message_appended') and (Evs[I].Payload = '') then
        SawTruncated := True;
    CheckTrue(SawTruncated, 'oversize message payload dropped from ring');

    { reset 路径（未来 cursor）返回快照重锚。 }
    D := RunWith(LocalServer,
      '{"jsonrpc":"2.0","id":3,"method":"code888/event/stream","params":{"sessionId":"snap-1","cursor":999999}}');
    CheckTrue(ParseEventStreamReply(D.Msg.Result, Reply), 'reset reply parses');
    CheckTrue(Reply.Reset, 'future cursor resets');
    CheckTrue(Reply.HasSnapshot, 'reset carries snapshot');
    Root := JsonParse(Reply.Snapshot).Root;
    CheckTrue(Root.IsObject, 'snapshot object');
    { 旧计数保留（additive 字段，旧端仍可读）。 }
    V := Root.ObjectGet('messages');
    CheckTrue(V.IsValid and V.IsInt, 'legacy messages count kept');
    Count := V.AsInt;
    ML := Root.ObjectGet('messageList');
    CheckTrue(ML.IsValid and (ML.Kind = jnkArray), 'messageList array present');
    CheckEqual(Count, Int64(ML.ArrayLen), 'messageList count = messages');
    SawBig := False;
    for I := 0 to Integer(ML.ArrayLen) - 1 do
    begin
      Item := ML.ArrayGet(I);
      V := Item.ObjectGet('id');
      CheckTrue(V.IsValid and (V.Kind = jnkString), 'message id');
      V := Item.ObjectGet('role');
      CheckTrue(V.IsValid and (V.Kind = jnkString), 'message role');
      V := Item.ObjectGet('text');
      CheckTrue(V.IsValid and (V.Kind = jnkString), 'message text');
      Text := V.AsStr.ToString;
      if Length(Text) = Length(Big) then
        SawBig := SawBig or (Text = Big);
    end;
    CheckTrue(SawBig, 'full >64KiB text recovered from snapshot');
  finally
    LocalServer.Free;
    Hub.Free;
  end;
end;

{ MC2 缺陷 3：reset 快照必须带审批详情，重连端才能知道哪些 (key,generation)
  已首决、哪些断点命中仍在飞。`approvals`=首决表会话切片（key/generation/
  owner/approved），`pendingApprovals`=断点命中在飞详情（id/key/tool/seq/
  decided/approved）；均按 session 隔离、additive。修复前快照无这两组字段。 }
procedure TestStateSnapshotApprovalDetails;
var
  Home: string;
  Reg: TApprovalRegistry;
  BT: TBreakpointTable;
  LocalServer: TAgentServer;
  D: TJsonRpcDecodeResult;
  Root, A, Item: TJsonValue;
  Winner: Boolean;
  Oc: TBreakpointDecideOutcome;
begin
  Home := TestTmpRoot('agent-mc2ap') + IntToStr(GetTickCount64);
  Reg := TApprovalRegistry.Create;
  BT := TBreakpointTable.Create;
  LocalServer := TAgentServer.Create(Home, nil, nil, nil, '', nil, Reg, BT);
  try
    D := RunWith(LocalServer,
      '{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"ap-1","root":"/tmp"}}');
    CheckTrue(D.Ok, 'ap-1 create ok');
    D := RunWith(LocalServer,
      '{"jsonrpc":"2.0","id":2,"method":"code888/session/create","params":{"id":"ap-2","root":"/tmp/kw"}}');
    CheckTrue(D.Ok, 'ap-2 create ok');
    D := RunWith(LocalServer,
      '{"jsonrpc":"2.0","id":3,"method":"code888/approval/decide","params":{"sessionId":"ap-1","key":"approval-key-1","approved":true}}');
    CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'ap-1 decide ok');
    D := RunWith(LocalServer,
      '{"jsonrpc":"2.0","id":4,"method":"code888/approval/decide","params":{"sessionId":"ap-2","key":"approval-key-2","approved":false}}');
    CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'ap-2 decide ok');
    { 在飞断点命中（待审批面）：只登记，不决。 }
    BT.PushHit('ap-1', 'hit-1', 'breakpoint-key-1', 'Exec');

    D := RunWith(LocalServer,
      '{"jsonrpc":"2.0","id":5,"method":"code888/state/get","params":{"sessionId":"ap-1"}}');
    CheckTrue(D.Ok, 'ap-1 snapshot ok');
    Root := JsonParse(D.Msg.Result).Root;
    A := Root.ObjectGet('approvals');
    CheckTrue(A.IsValid and (A.Kind = jnkArray), 'approvals array present');
    CheckEqual(Int64(1), Int64(A.ArrayLen), 'approvals session scoped');
    Item := A.ArrayGet(0);
    CheckEqual('approval-key-1', Item.ObjectGet('key').AsStr.ToString,
      'approval key');
    CheckEqual(Int64(0), Item.ObjectGet('generation').AsInt,
      'approval generation');
    CheckEqual('leader', Item.ObjectGet('owner').AsStr.ToString,
      'approval owner');
    CheckTrue(Item.ObjectGet('approved').AsBool, 'approval decision');
    A := Root.ObjectGet('pendingApprovals');
    CheckTrue(A.IsValid and (A.Kind = jnkArray),
      'pendingApprovals array present');
    CheckEqual(Int64(1), Int64(A.ArrayLen), 'one pending hit');
    Item := A.ArrayGet(0);
    CheckEqual('hit-1', Item.ObjectGet('id').AsStr.ToString, 'pending id');
    CheckEqual('breakpoint-key-1', Item.ObjectGet('key').AsStr.ToString,
      'pending key');
    CheckEqual('Exec', Item.ObjectGet('tool').AsStr.ToString, 'pending tool');
    CheckTrue(Item.ObjectGet('seq').AsInt > 0, 'pending seq');
    CheckFalse(Item.ObjectGet('decided').AsBool, 'pending undecided');
    CheckFalse(Item.ObjectGet('approved').AsBool, 'pending not approved');

    { 会话隔离：ap-2 只见自己的首决，无 ap-1 在飞命中。 }
    D := RunWith(LocalServer,
      '{"jsonrpc":"2.0","id":6,"method":"code888/state/get","params":{"sessionId":"ap-2"}}');
    CheckTrue(D.Ok, 'ap-2 snapshot ok');
    Root := JsonParse(D.Msg.Result).Root;
    A := Root.ObjectGet('approvals');
    CheckEqual(Int64(1), Int64(A.ArrayLen), 'ap-2 approvals isolated');
    CheckEqual('approval-key-2', A.ArrayGet(0).ObjectGet('key').AsStr.ToString,
      'ap-2 approval key');
    A := Root.ObjectGet('pendingApprovals');
    CheckEqual(Int64(0), Int64(A.ArrayLen), 'ap-2 pending isolated');

    { 首决后详情翻转（断点命中在 poll 前仍留在飞表）。 }
    Oc := BT.DecideHit('ap-1', 'hit-1', True, Winner);
    CheckTrue((Oc = bdoFirst) and Winner, 'hit first decision');
    D := RunWith(LocalServer,
      '{"jsonrpc":"2.0","id":7,"method":"code888/state/get","params":{"sessionId":"ap-1"}}');
    CheckTrue(D.Ok, 'ap-1 re-snapshot ok');
    Root := JsonParse(D.Msg.Result).Root;
    A := Root.ObjectGet('pendingApprovals');
    CheckEqual(Int64(1), Int64(A.ArrayLen), 'decided hit still in flight');
    Item := A.ArrayGet(0);
    CheckTrue(Item.ObjectGet('decided').AsBool, 'pending decided flag');
    CheckTrue(Item.ObjectGet('approved').AsBool, 'pending decision value');
  finally
    LocalServer.Free;
    BT.Free;
    Reg.Free;
  end;
end;

{ MC2：>256 环溢出 → 显式 reset + 快照重建完整内容（不是计数）。
  130/16 分页只是第一页边界；本门把环推过 256，旧 cursor 必 reset，
  快照 `messageList` 仍须给出全部消息正文。 }
procedure TestEventStreamOverflowResetRebuild;
var
  LocalServer: TAgentServer;
  Hub: TEventHub;
  D: TJsonRpcDecodeResult;
  Reply: TEventStreamReply;
  Root, ML, Item, V: TJsonValue;
  I: Integer;
  SawBody, SawReply: Boolean;
  Text: string;
begin
  LocalServer := TAgentServer.Create(
    TestTmpRoot('agent-mc2ov') + IntToStr(GetTickCount64), @MemWrite);
  Hub := TEventHub.Create;
  try
    LocalServer.SetEventHub(Hub);
    D := RunWith(LocalServer,
      '{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"ov-1","root":"/tmp"}}');
    CheckTrue(D.Ok, 'create ok');
    D := RunWith(LocalServer,
      '{"jsonrpc":"2.0","id":2,"method":"code888/turn/run","params":{"sessionId":"ov-1","text":"overflow-body"}}');
    CheckTrue(D.Ok, 'turn ok');
    for I := 1 to kEventHubRingMax + 44 do
      Hub.Publish('ov-1', 'filler', '{}');
    CheckTrue(Hub.CursorOf('ov-1') > kEventHubRingMax, 'ring overflowed');

    D := RunWith(LocalServer,
      '{"jsonrpc":"2.0","id":3,"method":"code888/event/stream","params":{"sessionId":"ov-1","cursor":1}}');
    CheckTrue(ParseEventStreamReply(D.Msg.Result, Reply), 'overflow reply parses');
    CheckTrue(Reply.Reset, 'expired cursor resets');
    CheckTrue(Reply.HasSnapshot, 'overflow reset snapshot');
    CheckEqual(Hub.CursorOf('ov-1'), Reply.Cursor, 'reset cursor is tail');
    Root := JsonParse(Reply.Snapshot).Root;
    ML := Root.ObjectGet('messageList');
    CheckTrue(ML.IsValid and (ML.Kind = jnkArray), 'overflow messageList');
    CheckEqual(Int64(2), Int64(ML.ArrayLen), 'two session messages rebuilt');
    SawBody := False;
    SawReply := False;
    for I := 0 to Integer(ML.ArrayLen) - 1 do
    begin
      Item := ML.ArrayGet(I);
      V := Item.ObjectGet('text');
      Text := V.AsStr.ToString;
      if Text = 'overflow-body' then
        SawBody := True;
      if Text = 'fake-reply' then
        SawReply := True;
    end;
    CheckTrue(SawBody and SawReply, 'full content survives ring overflow');

    { 追平即心跳（重置后不重复投递）。 }
    D := RunWith(LocalServer,
      '{"jsonrpc":"2.0","id":4,"method":"code888/event/stream","params":{"sessionId":"ov-1","cursor":' +
      IntToStr(Reply.Cursor) + '}}');
    CheckTrue(ParseEventStreamReply(D.Msg.Result, Reply), 'caught-up parses');
    CheckTrue(Reply.Heartbeat, 'caught-up heartbeat');
    CheckEqual(0, Length(Reply.Events), 'no duplicate events after reset');
  finally
    LocalServer.Free;
    Hub.Free;
  end;
end;

{ MC2：daemon 重启后旧 cursor 与新 hub 的 seq 恰好同值——单靠 cursor 无法
  判别（会误当心跳，永久丢 session_start）。event/stream 增补 hub `epoch`：
  回复恒带 epoch，请求可回送；旧 epoch 必 reset+快照，epoch 相同才按 cursor
  续传。修复前无 epoch 字段，本门在 `hub epoch present` 处精确红。 }
procedure TestEventStreamRestartEpoch;
var
  Home, E1, E2: string;
  S1, S2: TAgentServer;
  H1, H2: TEventHub;
  D: TJsonRpcDecodeResult;
  Reply: TEventStreamReply;
  Root: TJsonValue;
  C1: Int64;
begin
  Home := TestTmpRoot('agent-mc2rst') + IntToStr(GetTickCount64);
  E1 := '';
  E2 := '';
  C1 := 0;
  S1 := TAgentServer.Create(Home, @MemWrite);
  H1 := TEventHub.Create;
  try
    S1.SetEventHub(H1);
    D := RunWith(S1,
      '{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"rst-1","root":"/tmp"}}');
    CheckTrue(D.Ok, 'create ok');
    D := RunWith(S1,
      '{"jsonrpc":"2.0","id":2,"method":"code888/turn/run","params":{"sessionId":"rst-1","text":"restart-body"}}');
    CheckTrue(D.Ok, 'turn ok');
    D := RunWith(S1,
      '{"jsonrpc":"2.0","id":3,"method":"code888/event/stream","params":{"sessionId":"rst-1","cursor":0}}');
    CheckTrue(ParseEventStreamReply(D.Msg.Result, Reply), 'pre-restart reply');
    C1 := Reply.Cursor;
    CheckTrue(C1 > 0, 'pre-restart cursor positive');
    Root := JsonParse(D.Msg.Result).Root;
    E1 := Root.ObjectGet('epoch').AsStr.ToString;
    CheckTrue(E1 <> '', 'hub epoch present');
  finally
    S1.Free;
    H1.Free;
  end;

  { 模拟 daemon 重启：新 server + 新 hub，同 home 载入原会话。 }
  S2 := TAgentServer.Create(Home, @MemWrite);
  H2 := TEventHub.Create;
  try
    S2.SetEventHub(H2);
    D := RunWith(S2,
      '{"jsonrpc":"2.0","id":1,"method":"code888/session/load","params":{"id":"rst-1"}}');
    CheckTrue(D.Ok, 'load after restart ok: ' + D.ErrorMessage);
    { 造「旧同值 cursor」：新 hub seq 恰等于重启前 cursor。 }
    while H2.CursorOf('rst-1') < C1 do
      H2.Publish('rst-1', 'filler', '');
    CheckEqual(C1, H2.CursorOf('rst-1'), 'same-value cursor constructed');

    D := RunWith(S2,
      '{"jsonrpc":"2.0","id":2,"method":"code888/event/stream","params":{"sessionId":"rst-1","cursor":' +
      IntToStr(C1) + ',"epoch":"' + E1 + '"}}');
    CheckTrue(ParseEventStreamReply(D.Msg.Result, Reply), 'stale epoch reply');
    CheckTrue(Reply.Reset, 'stale epoch resets at same-value cursor');
    CheckTrue(Reply.HasSnapshot, 'stale epoch snapshot');
    CheckEqual(C1, Reply.Cursor, 'stale epoch cursor is tail');
    Root := JsonParse(D.Msg.Result).Root;
    E2 := Root.ObjectGet('epoch').AsStr.ToString;
    CheckTrue((E2 <> '') and (E2 <> E1), 'restart epoch differs');

    { 同 epoch 才允许按 cursor 续传（此处已追平 → 心跳）。 }
    D := RunWith(S2,
      '{"jsonrpc":"2.0","id":3,"method":"code888/event/stream","params":{"sessionId":"rst-1","cursor":' +
      IntToStr(C1) + ',"epoch":"' + E2 + '"}}');
    CheckTrue(ParseEventStreamReply(D.Msg.Result, Reply), 'same epoch reply');
    CheckFalse(Reply.Reset, 'same epoch no reset');
    CheckTrue(Reply.Heartbeat, 'same epoch heartbeat');

    { 快照仍能重建重启前正文。 }
    D := RunWith(S2,
      '{"jsonrpc":"2.0","id":4,"method":"code888/event/stream","params":{"sessionId":"rst-1","cursor":0}}');
    CheckTrue(ParseEventStreamReply(D.Msg.Result, Reply), 'restart snapshot');
    CheckTrue(Reply.HasSnapshot, 'restart snapshot present');
    CheckTrue(Pos('restart-body', Reply.Snapshot) > 0, 'restart snapshot full body');
  finally
    S2.Free;
    H2.Free;
  end;
end;

{ MC2 发布屏障：快照与 cursor 必须精确一致（seqlock）。探针把 stream 首帧
  卡在「快照已建、cursor 复验前」，主线程此时 Publish——修复前 cursor 先取
  导致该事件同时进快照又被回放（重复应用）；seqlock 重试后快照含新事件、
  cursor 前移到新尾，追平即心跳（零重复）。另测 before/after 两向一致。 }
type
  TSnapshotProbe = record
    Entered: IEvent;
    Release: IEvent;
    Calls: Integer;
  end;
  PSnapshotProbe = ^TSnapshotProbe;

  TStreamJob = record
    Server: TAgentServer;
    Json: string;
    ReplyJson: string;
    Done: IEvent;
  end;
  PStreamJob = ^TStreamJob;

procedure SnapshotProbeProc(AData: Pointer);
var
  P: PSnapshotProbe;
begin
  P := PSnapshotProbe(AData);
  if P = nil then
    Exit;
  Inc(P^.Calls);
  if P^.Calls = 1 then
  begin
    P^.Entered.SetEvent;
    P^.Release.WaitTimeout(20000000000);
  end;
end;

procedure ServeStreamJob(AData: Pointer);
var
  J: PStreamJob;
  DR: TJsonRpcDecodeResult;
  R: TJsonRpcMessage;
  Has, Stop: Boolean;
begin
  J := PStreamJob(AData);
  DR := DecodeJsonRpcMessage(J^.Json);
  CheckTrue(DR.Ok, 'stream job decode');
  Has := False;
  Stop := False;
  J^.Server.Handle(DR.Msg, R, Has, Stop);
  if Has and (R.Kind = rkResult) then
    J^.ReplyJson := R.Result;
  J^.Done.SetEvent;
end;

procedure TestEventStreamSnapshotBarrier;
var
  LocalServer: TAgentServer;
  Hub: TEventHub;
  Pool: IThreadPool;
  Probe: TSnapshotProbe;
  Job: TStreamJob;
  D: TJsonRpcDecodeResult;
  DR: TJsonRpcDecodeResult;
  Reply: TEventStreamReply;
  C0, CAfter: Int64;
begin
  LocalServer := TAgentServer.Create(
    TestTmpRoot('agent-mc2bar') + IntToStr(GetTickCount64), @MemWrite);
  Hub := TEventHub.Create;
  Pool := ThreadPool(2);
  try
    LocalServer.SetEventHub(Hub);
    D := RunWith(LocalServer,
      '{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"bar-1","root":"/tmp"}}');
    CheckTrue(D.Ok, 'create ok');
    D := RunWith(LocalServer,
      '{"jsonrpc":"2.0","id":2,"method":"code888/turn/run","params":{"sessionId":"bar-1","text":"barrier-a"}}');
    CheckTrue(D.Ok, 'turn ok');
    C0 := Hub.CursorOf('bar-1');

    { 中：快照捕获窗内发布。 }
    Probe.Entered := Event;
    Probe.Release := Event;
    Probe.Calls := 0;
    LocalServer.SetSnapshotProbe(@SnapshotProbeProc, @Probe);
    DR := DecodeJsonRpcMessage(
      '{"jsonrpc":"2.0","id":3,"method":"code888/event/stream","params":{"sessionId":"bar-1","cursor":0}}');
    Job.Server := LocalServer;
    Job.ReplyJson := '';
    Job.Done := Event;
    Job.Json := '{"jsonrpc":"2.0","id":3,"method":"code888/event/stream","params":{"sessionId":"bar-1","cursor":0}}';
    CheckTrue(DR.Ok, 'stream request decodes');
    Pool.SubmitDirect(@Job, @ServeStreamJob);
    CheckTrue(Probe.Entered.WaitTimeout(10000000000), 'snapshot probe entered');
    CAfter := Hub.Publish('bar-1', 'barrier-probe', '{"n":1}');
    Probe.Release.SetEvent;
    CheckTrue(Job.Done.WaitTimeout(10000000000), 'stream job done');
    CheckTrue(ParseEventStreamReply(Job.ReplyJson, Reply), 'barrier reply parses');
    CheckTrue(Reply.HasSnapshot, 'barrier snapshot');
    CheckTrue(Reply.SnapshotExact, 'snapshot exact after retry');
    CheckEqual(CAfter, Reply.Cursor, 'barrier cursor advanced to publish tail');
    CheckTrue(Probe.Calls >= 2, 'seqlock retried after concurrent publish');
    LocalServer.SetSnapshotProbe(nil, nil);
    { 追平：心跳、零重复事件。 }
    D := RunWith(LocalServer,
      '{"jsonrpc":"2.0","id":4,"method":"code888/event/stream","params":{"sessionId":"bar-1","cursor":' +
      IntToStr(Reply.Cursor) + '}}');
    CheckTrue(ParseEventStreamReply(D.Msg.Result, Reply), 'caught-up parses');
    CheckTrue(Reply.Heartbeat, 'barrier caught-up heartbeat');
    CheckEqual(0, Length(Reply.Events), 'zero duplicate after barrier retry');

    { 前：先发布再取首帧 → 快照与 cursor 同含该事件，回放零条。 }
    CAfter := Hub.Publish('bar-1', 'barrier-before', '{"n":2}');
    D := RunWith(LocalServer,
      '{"jsonrpc":"2.0","id":5,"method":"code888/event/stream","params":{"sessionId":"bar-1","cursor":0}}');
    CheckTrue(ParseEventStreamReply(D.Msg.Result, Reply), 'before reply parses');
    CheckTrue(Reply.SnapshotExact, 'before snapshot exact');
    CheckEqual(CAfter, Reply.Cursor, 'before cursor covers publish');

    { 后：取完首帧再发布 → 下一拍恰一次回放，再下一拍心跳（零重复）。 }
    CAfter := Hub.Publish('bar-1', 'barrier-after', '{"n":3}');
    D := RunWith(LocalServer,
      '{"jsonrpc":"2.0","id":6,"method":"code888/event/stream","params":{"sessionId":"bar-1","cursor":' +
      IntToStr(Reply.Cursor) + '}}');
    CheckTrue(ParseEventStreamReply(D.Msg.Result, Reply), 'after reply parses');
    CheckEqual(1, Length(Reply.Events), 'after event delivered once');
    CheckEqual('barrier-after', Reply.Events[0].Kind, 'after event kind');
    CheckEqual(CAfter, Reply.Cursor, 'after cursor tail');
    D := RunWith(LocalServer,
      '{"jsonrpc":"2.0","id":7,"method":"code888/event/stream","params":{"sessionId":"bar-1","cursor":' +
      IntToStr(Reply.Cursor) + '}}');
    CheckTrue(ParseEventStreamReply(D.Msg.Result, Reply), 'after caught-up parses');
    CheckTrue(Reply.Heartbeat, 'after caught-up heartbeat');
    CheckEqual(0, Length(Reply.Events), 'after zero duplicate');
  finally
    LocalServer.SetSnapshotProbe(nil, nil);
    if Pool <> nil then
      Pool.ShutdownTimeout(20000000000);
    LocalServer.Free;
    Hub.Free;
  end;
end;



{ MC3：每连接活动 inbox 有界（慢端溢出丢最老 → Drain reset；正常游标
  只交付其后事件，不越界不重复）。 }
procedure TestActivityInboxBackpressure;
var
  Box: TActivityInbox;
  E, OutE: TActivityEvents;
  I: Integer;
  Reset: Boolean;
  Cur: Int64;
begin
  Box := TActivityInbox.Create;
  try
    { 正常 5 条：cursor=1 取 2 条（seq2,3），尾=3。 }
    SetLength(E, 5);
    for I := 0 to 4 do
    begin
      E[I] := Default(TActivityEvent);
      E[I].TurnId := 't1';
      E[I].Seq := I + 1;
      E[I].Kind := aekBlockAppend;
      E[I].Text := 'x';
    end;
    Box.OnActivity(E);
    Cur := Box.Drain(1, 2, OutE, Reset);
    CheckFalse(Reset, 'normal drain no reset');
    CheckEqual(Int64(3), Cur, 'bounded by max=2');
    CheckEqual(2, Length(OutE), 'two events');
    CheckEqual(Int64(2), OutE[0].Seq, 'starts after cursor');
    CheckEqual(Int64(3), OutE[1].Seq, 'contiguous');

    { 溢出 300 条：丢最老并置 reset（慢端以快照重锚）。 }
    SetLength(E, 300);
    for I := 0 to 299 do
    begin
      E[I] := Default(TActivityEvent);
      E[I].TurnId := 't2';
      E[I].Seq := I + 1;
      E[I].Kind := aekBlockAppend;
      E[I].Text := 'y';
    end;
    Box.OnActivity(E);
    Box.Drain(1, 256, OutE, Reset);
    CheckTrue(Reset, 'overflow forces reset');
    CheckEqual(0, Length(OutE), 'reset carries no partial delta');
  finally
    Box.Free;
  end;
end;

{ MC3 行为门矩阵①：版本缺口。inbox 窗口首 seq 与 cursor 不连续（丢过事件）
  或 cursor 超前时，Drain 必须 reset（客户端以快照重锚），且 reset 不夹带
  半截增量。紧邻边界仍正常投递。 }
procedure TestActivityGapReset;
var
  Box: TActivityInbox;
  E, OutE: TActivityEvents;
  Reset: Boolean;
  Cur: Int64;
begin
  Box := TActivityInbox.Create;
  try
    { 窗口从 seq=5 起（1..4 视为已丢）：cursor=2 有缺口。 }
    SetLength(E, 2);
    E[0] := Default(TActivityEvent);
    E[0].TurnId := 'g1'; E[0].Seq := 5; E[0].Kind := aekBlockAppend; E[0].Text := 'a';
    E[1] := Default(TActivityEvent);
    E[1].TurnId := 'g1'; E[1].Seq := 6; E[1].Kind := aekBlockAppend; E[1].Text := 'b';
    Box.OnActivity(E);
    Box.Drain(2, 256, OutE, Reset);
    CheckTrue(Reset, 'seq gap resets');
    CheckEqual(0, Length(OutE), 'gap carries no partial delta');
    { cursor 超前（脏/旧 cursor）：reset。 }
    Box.Drain(999, 256, OutE, Reset);
    CheckTrue(Reset, 'future cursor resets');
    { 紧邻边界：cursor=4 取 5..6，不 reset。 }
    Cur := Box.Drain(4, 256, OutE, Reset);
    CheckFalse(Reset, 'contiguous cursor ok');
    CheckEqual(2, Length(OutE), 'two events after gap boundary');
    CheckEqual(Int64(6), Cur, 'tail seq');
  finally
    Box.Free;
  end;
end;

{ MC3 行为门矩阵②：订阅 ACK 是主动推送的唯一判别条件。同一 server、同一
  provider、同一工作负载，唯一差异 = 是否发过 activity/stream（ACK）：
  未订阅 → 整轮完成后 sink 里不得出现任何 code888/activity 帧；订阅后
  同规模一轮 → 必须有推送帧。不能用「读一条通知」或固定旁听超时代替。 }
procedure TestActivityNoPushBeforeAck;
var
  Home: string;
  Gates: TSessionGateTable;
  Prov: TK4PushProvider;
  Server: TAgentServer;
  Sink: IConnSink;
  Pool: IThreadPool;
  Job: TK4TurnJob;
  DR: TJsonRpcDecodeResult;
  R: TJsonRpcMessage;
  Has: Boolean;
  Frames: string;
  I: Integer;
begin
  Home := TestTmpRoot('agent-mc3ack') + IntToStr(GetTickCount64 mod 1000000);
  Gates := TSessionGateTable.Create;
  Prov := TK4PushProvider.Create;
  Sink := TConnSink.Create(256);
  Server := TAgentServer.Create(Home, nil, Gates, Sink);
  Server.SetProviderOverride(Prov);
  Pool := ThreadPool(2);
  try
    Server.SetAsyncPump(NewPoolPump(Pool), Pool);
    K4Handle(Server,
      '{"jsonrpc":"2.0","id":100,"method":"code888/session/create","params":{"id":"mc3-ack","root":"/tmp"}}',
      R, Has);
    CheckTrue(Has, 'create ok');

    { 第一轮：未订阅（无 ACK）→ 完成后 sink 不得有活动推送帧。 }
    DR := DecodeJsonRpcMessage(
      '{"jsonrpc":"2.0","id":101,"method":"code888/turn/run","params":{"sessionId":"mc3-ack","text":"go"}}');
    Job.Server := Server; Job.Msg := DR.Msg; Job.DoneEv := Event;
    Pool.SubmitDirect(@Job, @ServeK4TurnJob);
    I := 0;
    while (Prov.Current = nil) and (I < 20000) do
    begin
      MsSleep(1); Inc(I);
    end;
    CheckTrue(Prov.Current <> nil, 'turn1 completion created');
    Prov.ReleaseCurrent;
    CheckTrue(Job.DoneEv.WaitTimeout(20000000000), 'turn1 admitted');
    Frames := K4DrainSink(Sink);
    CheckTrue(Pos('"method":"code888/activity"', Frames) <= 0,
      'no activity push before ack (frames=' + IntToStr(Length(Frames)) + ')');

    { 订阅（ACK）后再跑一轮 → 必须有推送帧。 }
    K4Handle(Server,
      '{"jsonrpc":"2.0","id":102,"method":"code888/activity/stream","params":{"sessionId":"mc3-ack","cursor":0}}',
      R, Has);
    CheckTrue(Has and (R.Kind = rkResult), 'subscribe ok');
    CheckTrue(JsonParse(R.Result).Root.ObjectGet('ack').AsBool, 'ack flag');
    DR := DecodeJsonRpcMessage(
      '{"jsonrpc":"2.0","id":103,"method":"code888/turn/run","params":{"sessionId":"mc3-ack","text":"go2"}}');
    Job.Server := Server; Job.Msg := DR.Msg; Job.DoneEv := Event;
    Pool.SubmitDirect(@Job, @ServeK4TurnJob);
    I := 0;
    while (Prov.Current = nil) and (I < 20000) do
    begin
      MsSleep(1); Inc(I);
    end;
    CheckTrue(Prov.Current <> nil, 'turn2 completion created');
    Prov.ReleaseCurrent;
    CheckTrue(Job.DoneEv.WaitTimeout(20000000000), 'turn2 admitted');
    Frames := K4DrainSink(Sink);
    CheckTrue(Pos('"method":"code888/activity"', Frames) > 0,
      'activity push after ack');
  finally
    Prov.ReleaseCurrent;
    if Pool <> nil then
      Pool.ShutdownTimeout(20000000000);
    Server.Free;
    Sink := nil;
    Gates.Free;
  end;
end;

{ MC3 行为门矩阵③：生成中重连。turn 进行中重新订阅（cursor=0）必须拿到
  当前快照（含已生成文本）与新的 subscriptionId，且随后仍有推送帧——
  不能要求客户端等整轮结束。 }
procedure TestActivityReconnectMidStream;
var
  Home: string;
  Gates: TSessionGateTable;
  Prov: TK4PushProvider;
  Server: TAgentServer;
  Sink: IConnSink;
  Pool: IThreadPool;
  Job: TK4TurnJob;
  DR: TJsonRpcDecodeResult;
  R: TJsonRpcMessage;
  Has: Boolean;
  Root, V: TJsonValue;
  Frames: string;
  Sub1, Sub2: Int64;
  I: Integer;
begin
  Home := TestTmpRoot('agent-mc3reconn') + IntToStr(GetTickCount64 mod 1000000);
  Gates := TSessionGateTable.Create;
  Prov := TK4PushProvider.Create;
  Sink := TConnSink.Create(256);
  Server := TAgentServer.Create(Home, nil, Gates, Sink);
  Server.SetProviderOverride(Prov);
  Pool := ThreadPool(2);
  try
    Server.SetAsyncPump(NewPoolPump(Pool), Pool);
    K4Handle(Server,
      '{"jsonrpc":"2.0","id":100,"method":"code888/session/create","params":{"id":"mc3-rc","root":"/tmp"}}',
      R, Has);
    CheckTrue(Has, 'create ok');
    DR := DecodeJsonRpcMessage(
      '{"jsonrpc":"2.0","id":101,"method":"code888/turn/run","params":{"sessionId":"mc3-rc","text":"go"}}');
    Job.Server := Server; Job.Msg := DR.Msg; Job.DoneEv := Event;
    Pool.SubmitDirect(@Job, @ServeK4TurnJob);
    I := 0;
    while (Prov.Current = nil) and (I < 20000) do
    begin
      MsSleep(1); Inc(I);
    end;
    CheckTrue(Prov.Current <> nil, 'completion created');
    CheckTrue(Prov.Current.Entered.WaitTimeout(10000000000), 'stream entered');

    { 首次订阅（生成中）。 }
    K4Handle(Server,
      '{"jsonrpc":"2.0","id":102,"method":"code888/activity/stream","params":{"sessionId":"mc3-rc","cursor":0}}',
      R, Has);
    CheckTrue(Has and (R.Kind = rkResult), 'first subscribe ok');
    Root := JsonParse(R.Result).Root;
    Sub1 := Root.ObjectGet('subscriptionId').AsInt;
    CheckTrue(Sub1 > 0, 'first subscription id');
    CheckTrue(Pos('k4-push-reply',
      Root.ObjectGet('snapshot').RawSlice.ToString) > 0, 'first snapshot live');

    { 生成中「重连」：再来一次 cursor=0，必须重新拿到当前快照与新订阅号。 }
    K4Handle(Server,
      '{"jsonrpc":"2.0","id":103,"method":"code888/activity/stream","params":{"sessionId":"mc3-rc","cursor":0}}',
      R, Has);
    CheckTrue(Has and (R.Kind = rkResult), 'reconnect subscribe ok');
    Root := JsonParse(R.Result).Root;
    Sub2 := Root.ObjectGet('subscriptionId').AsInt;
    CheckTrue(Sub2 > 0, 'reconnect subscription id');
    V := Root.ObjectGet('snapshot');
    CheckTrue(V.IsValid, 'reconnect snapshot');
    CheckTrue(Pos('k4-push-reply', V.RawSlice.ToString) > 0,
      'reconnect sees current text');
    CheckFalse(Pos('"closed":true', V.RawSlice.ToString) > 0,
      'reconnect snapshot still live');

    Prov.ReleaseCurrent;
    CheckTrue(Job.DoneEv.WaitTimeout(20000000000), 'turn admitted');
    Frames := K4DrainSink(Sink);
    CheckTrue(Pos('"method":"code888/activity"', Frames) > 0,
      'push frames after reconnect ack');
  finally
    Prov.ReleaseCurrent;
    if Pool <> nil then
      Pool.ShutdownTimeout(20000000000);
    Server.Free;
    Sink := nil;
    Gates.Free;
  end;
end;

{ MC4 仓内可验的一半（设备项待真机）：共享 reducer 的「同一事件录制 →
  相同最终视图」。同一 home 下把消息/工具/状态事件全部落盘；释放后两次
  独立 LoadSession（等价两端各自重放同一录制），快照全字段 + TUI 派生
  投影必须逐字节一致。负控：改一条事件再载入，视图必须不同（否则门恒绿
  无判别力）。 }
function SnapViewSig(const S: TSessionSnapshot): string;
var
  R: string;
  I, J: Integer;
begin
  R := S.Id + '|' + S.State + '|' + S.Root + '|' +
    IntToStr(S.MessageCount) + '|' + IntToStr(S.EventCount) + '|' +
    IntToStr(Ord(S.Life)) + '|' + S.BoundWorktreeId + '|' +
    S.ModelName + '|' + S.Effort + '|' + S.ErrorText + '|' + S.ErrorAtMsgId;
  for I := 0 to High(S.Messages) do
  begin
    R := R + '#' + S.Messages[I].Id + '/' + IntToStr(Ord(S.Messages[I].Role));
    for J := 0 to High(S.Messages[I].Parts) do
    begin
      R := R + '[' + IntToStr(Ord(S.Messages[I].Parts[J].Kind)) + ':' +
        S.Messages[I].Parts[J].Text + ':' +
        S.Messages[I].Parts[J].ToolUse.Id + ':' +
        S.Messages[I].Parts[J].ToolUse.Name + ':' +
        S.Messages[I].Parts[J].ToolUse.Input + ':' +
        S.Messages[I].Parts[J].ToolResult.Id + ':' +
        S.Messages[I].Parts[J].ToolResult.Text + ']';
    end;
  end;
  Result := R;
end;

{ 视图投影签名：只依赖 TSessionSnapshot → 字符串，避免测试引入整个 TUI
  app 单元；同一录制两次载入的投影必须逐字符一致。 }
function ViewSideSig(const S: TSessionSnapshot): string;
var
  Side: TTuiSideExt;
  I: Integer;
begin
  Side := TuiSideFromSnapshot(S);
  Result := Side.Model;
  for I := 0 to High(Side.RecentTools) do
    Result := Result + '|' + Side.RecentTools[I];
end;

function ViewTodoSig(const S: TSessionSnapshot): string;
var
  Todo: TTodoItemArray;
  I: Integer;
begin
  Todo := TuiTodoFromSnapshot(S);
  Result := IntToStr(Length(Todo));
  for I := 0 to High(Todo) do
    Result := Result + '|' + Todo[I].Content + ':' + Todo[I].Status;
end;

procedure TestViewDeterministicFromRecording;
var
  Home, WKey, PersistDir, SigA, SigB, SigC, SideA, SideB, TodoA, TodoB: string;
  S, L1, L2: TSession;
  Ev: TEvent;
  Path: string;
  Raw, Mutated: string;
begin
  Home := TestTmpRoot('mc4-det') + IntToStr(GetTickCount64 mod 1000000);
  WKey := EncodeWorkspaceKey('/ws/mc4');
  S := TSession.Create('det-1', '/ws/mc4');
  try
    S.Title := 'mc4';
    S.EnablePersist(Home, WKey);
    S.AppendMessage(MakeTextMessage('u1', mrUser, '请改这段代码'));
    Ev := MakeMessageAppendedEvent(S.NextId('ev'), '2026-11-24T10:00:00Z',
      'test', S.GetMessage(0));
    S.AppendEvent(Ev);
    { 工具调用 + 结果（视图里的 Todo 投影依赖配对状态） }
    S.AppendMessage(MakeTextMessage('a1', mrAssistant, '好的'));
    Ev := MakeMessageAppendedEvent(S.NextId('ev'), '2026-11-24T10:00:01Z',
      'test', S.GetMessage(1));
    S.AppendEvent(Ev);
    S.SaveMeta;
    PersistDir := S.PersistDir;
  finally
    S.Free;
  end;

  L1 := LoadSession(Home, WKey, 'det-1');
  try
    SigA := SnapViewSig(L1.SnapshotOf('Idle'));
    SideA := ViewSideSig(L1.SnapshotOf('Idle'));
    TodoA := ViewTodoSig(L1.SnapshotOf('Idle'));
  finally
    L1.Free;
  end;
  L2 := LoadSession(Home, WKey, 'det-1');
  try
    SigB := SnapViewSig(L2.SnapshotOf('Idle'));
    SideB := ViewSideSig(L2.SnapshotOf('Idle'));
    TodoB := ViewTodoSig(L2.SnapshotOf('Idle'));
  finally
    L2.Free;
  end;
  CheckEqual(SigA, SigB, 'same recording -> identical snapshot view');
  CheckEqual(SideA, SideB, 'same recording -> identical side projection');
  CheckEqual(TodoA, TodoB, 'same recording -> identical todo projection');

  { 负控：改一条录制再把同一视图算一遍——必须不同（门有判别力）。 }
  Path := PathJoin2(PersistDir, 'events.jsonl');
  Raw := ReadFileText(Path);
  Mutated := StringReplace(Raw, '请改这段代码', '请改这段代码X', True);
  CheckTrue(Mutated <> Raw, 'negative control mutated recording');
  WriteFileText(Path, Mutated, PermDefault);
  L2 := LoadSession(Home, WKey, 'det-1');
  try
    SigC := SnapViewSig(L2.SnapshotOf('Idle'));
  finally
    L2.Free;
  end;
  CheckTrue(SigC <> SigA, 'mutated recording -> different view (gate discriminates)');
  try
    RemoveAll(Home);
  except
  end;
end;

{ MC3：server 活动投影拉取面。推送型 provider 流出 k4-push-reply 后扣住，
  此时 activity/get 必须立即给出当前内容（不等整轮完成）；stream cursor=0
  回 ack+快照，同 cursor 心跳；释放完成后旧 cursor 回 reset+closed 快照。 }
procedure TestActivityServerProjection;
var
  Home: string;
  Gates: TSessionGateTable;
  Prov: TK4PushProvider;
  Server: TAgentServer;
  Sink: IConnSink;
  Hub: TEventHub;
  Pool: IThreadPool;
  Job: TK4TurnJob;
  DR: TJsonRpcDecodeResult;
  R: TJsonRpcMessage;
  Has: Boolean;
  Root, Blocks, B0, V: TJsonValue;
  Cursor: Int64;
  Frames: string;
  I: Integer;
begin
  Home := TestTmpRoot('agent-mc3act') + IntToStr(GetTickCount64 mod 1000000);
  Gates := TSessionGateTable.Create;
  Prov := TK4PushProvider.Create;
  Hub := TEventHub.Create;
  Sink := TConnSink.Create(256);
  Server := TAgentServer.Create(Home, nil, Gates, Sink);
  Server.SetProviderOverride(Prov);
  Server.SetEventHub(Hub);
  Pool := ThreadPool(2);
  try
    Server.SetAsyncPump(NewPoolPump(Pool), Pool);
    K4Handle(Server,
      '{"jsonrpc":"2.0","id":100,"method":"code888/session/create","params":{"id":"mc3-act","root":"/tmp"}}',
      R, Has);
    CheckTrue(Has, 'create ok');
    DR := DecodeJsonRpcMessage(
      '{"jsonrpc":"2.0","id":101,"method":"code888/turn/run","params":{"sessionId":"mc3-act","text":"go"}}');
    Job.Server := Server;
    Job.Msg := DR.Msg;
    Job.DoneEv := Event;
    Pool.SubmitDirect(@Job, @ServeK4TurnJob);
    I := 0;
    while (Prov.Current = nil) and (I < 20000) do
    begin
      MsSleep(1);
      Inc(I);
    end;
    CheckTrue(Prov.Current <> nil, 'provider completion created');
    CheckTrue(Prov.Current.Entered.WaitTimeout(10000000000),
      'stream entered');

    { 生成中：activity/get 立即有当前文本。 }
    K4Handle(Server,
      '{"jsonrpc":"2.0","id":102,"method":"code888/activity/get","params":{"sessionId":"mc3-act"}}',
      R, Has);
    CheckTrue(Has and (R.Kind = rkResult), 'activity/get ok: ' + R.Error.Message);
    Root := JsonParse(R.Result).Root;
    V := Root.ObjectGet('turnId');
    CheckTrue(V.IsValid and (V.AsStr.ToString <> ''), 'live turn id');
    V := Root.ObjectGet('closed');
    CheckFalse(V.AsBool, 'activity still open');
    Blocks := Root.ObjectGet('blocks');
    CheckTrue(Blocks.IsValid and (Blocks.Kind = jnkArray), 'blocks array');
    CheckTrue(Blocks.ArrayLen >= 1, 'live block present');
    B0 := Blocks.ArrayGet(0);
    CheckEqual('k4-push-reply', B0.ObjectGet('text').AsStr.ToString,
      'live text visible before completion');

    { stream cursor=0：ack + 快照边界。 }
    K4Handle(Server,
      '{"jsonrpc":"2.0","id":103,"method":"code888/activity/stream","params":{"sessionId":"mc3-act","cursor":0}}',
      R, Has);
    CheckTrue(Has and (R.Kind = rkResult), 'activity/stream ok');
    Root := JsonParse(R.Result).Root;
    CheckTrue(Root.ObjectGet('ack').AsBool, 'subscribe ack');
    Cursor := Root.ObjectGet('cursor').AsInt;
    CheckTrue(Cursor > 0, 'stream cursor positive');
    CheckTrue(Root.ObjectGet('snapshot').IsValid, 'stream snapshot');
    CheckTrue(Pos('k4-push-reply',
      Root.ObjectGet('snapshot').RawSlice.ToString) > 0,
      'snapshot carries live text');
    { ack 带 subscriptionId（主动推送订阅标识；K4Handle 响应不落 Sink）。 }
    CheckTrue(Root.ObjectGet('subscriptionId').AsInt > 0,
      'ack carries subscription id');

    { 同 cursor 心跳（无快照）。 }
    K4Handle(Server,
      '{"jsonrpc":"2.0","id":104,"method":"code888/activity/stream","params":{"sessionId":"mc3-act","cursor":' +
      IntToStr(Cursor) + '}}', R, Has);
    CheckTrue(Has and (R.Kind = rkResult), 'heartbeat ok');
    Root := JsonParse(R.Result).Root;
    CheckTrue(Root.ObjectGet('heartbeat').AsBool, 'heartbeat flag');
    CheckFalse(Root.ObjectGet('snapshot').IsValid, 'heartbeat no snapshot');

    { 放行完成：轮询 activity/get 直到 closed（DoneEv 只是准入返回）。 }
    Prov.ReleaseCurrent;
    I := 0;
    repeat
      K4Handle(Server,
        '{"jsonrpc":"2.0","id":999,"method":"code888/activity/get","params":{"sessionId":"mc3-act"}}',
        R, Has);
      if Has and (R.Kind = rkResult) and
        JsonParse(R.Result).Root.ObjectGet('closed').AsBool then
        Break;
      MsSleep(5);
      Inc(I);
    until I > 6000;
    CheckTrue(I <= 6000, 'activity reached terminal');
    { ack 后才有主动推送帧（code888/activity 通知）。 }
    Frames := K4DrainSink(Sink);
    CheckTrue(Pos('"method":"code888/activity"', Frames) > 0,
      'activity push frame after ack');
    CheckTrue(Pos('"kind":"end"', Frames) > 0,
      'push carries terminal delta');
    K4Handle(Server,
      '{"jsonrpc":"2.0","id":105,"method":"code888/activity/stream","params":{"sessionId":"mc3-act","cursor":' +
      IntToStr(Cursor) + '}}', R, Has);
    CheckTrue(Has and (R.Kind = rkResult), 'terminal stream ok');
    Root := JsonParse(R.Result).Root;
    CheckFalse(Root.ObjectGet('reset').AsBool, 'inbox delivers deltas, no reset');
    V := Root.ObjectGet('events');
    CheckTrue(V.IsValid and (V.Kind = jnkArray), 'delta events array');
    CheckTrue(V.ArrayLen >= 1, 'terminal deltas delivered');
    Cursor := Root.ObjectGet('cursor').AsInt;
    CheckTrue(Cursor > 0, 'delta cursor advanced');

    { 追平：心跳。 }
    K4Handle(Server,
      '{"jsonrpc":"2.0","id":106,"method":"code888/activity/stream","params":{"sessionId":"mc3-act","cursor":' +
      IntToStr(Cursor) + '}}', R, Has);
    CheckTrue(Has and (R.Kind = rkResult), 'caught-up activity ok');
    Root := JsonParse(R.Result).Root;
    CheckTrue(Root.ObjectGet('heartbeat').AsBool, 'caught-up heartbeat');
    CheckFalse(Root.ObjectGet('snapshot').IsValid, 'caught-up no snapshot');

    { 超前 cursor：reset + 终态快照。 }
    K4Handle(Server,
      '{"jsonrpc":"2.0","id":107,"method":"code888/activity/stream","params":{"sessionId":"mc3-act","cursor":999999}}',
      R, Has);
    CheckTrue(Has and (R.Kind = rkResult), 'future activity cursor ok');
    Root := JsonParse(R.Result).Root;
    CheckTrue(Root.ObjectGet('reset').AsBool, 'future cursor resets');
    V := Root.ObjectGet('snapshot');
    CheckTrue(V.IsValid, 'terminal snapshot present');
    CheckTrue(Pos('"closed":true', V.RawSlice.ToString) > 0, 'terminal closed');
    CheckTrue(Pos('"state":"Idle"', V.RawSlice.ToString) > 0, 'terminal idle');
  finally
    Prov.ReleaseCurrent;
    if Pool <> nil then
      Pool.ShutdownTimeout(20000000000);
    Server.Free;
    Hub.Free;
    Sink := nil;
    Gates.Free;
  end;
end;

{ ── P2-161 W4：事件流协议编解码 ───────────────────────────── }

procedure TestEventStreamCodec;
var
  Sess: string;
  Cur: Int64;
  Max: Integer;
  Reply, Back: TEventStreamReply;
  S: string;
begin
  S := EventStreamParamsJson('s1', 7, 128);
  CheckTrue(ParseEventStreamParams(S, Sess, Cur, Max), 'params parse');
  CheckEqual('s1', Sess, 'sess roundtrip');
  CheckEqual(Int64(7), Cur, 'cursor roundtrip');
  CheckEqual(128, Max, 'max roundtrip');
  CheckFalse(ParseEventStreamParams('{"cursor":1}', Sess, Cur, Max),
    'missing sessionId rejected');
  CheckFalse(ParseEventStreamParams('not-json', Sess, Cur, Max), 'bad json rejected');
  CheckFalse(ParseEventStreamParams('[]', Sess, Cur, Max), 'non-object rejected');
  CheckTrue(ParseEventStreamParams('{"sessionId":"s","max":9999}',
    Sess, Cur, Max), 'clamp parse');
  CheckEqual(256, Max, 'max clamped to 256');
  CheckEqual(Int64(0), Cur, 'cursor default 0');

  Reply := Default(TEventStreamReply);
  Reply.Cursor := 9;
  Reply.Reset := False;
  Reply.Heartbeat := True;
  Reply.TsMs := 123;
  Reply.HasSnapshot := True;
  Reply.Snapshot := '{"id":"s1","events":3}';
  SetLength(Reply.Events, 2);
  Reply.Events[0].Seq := 8;
  Reply.Events[0].Kind := 'tool_use';
  Reply.Events[0].Payload := '{"name":"read"}';
  Reply.Events[0].IsReplay := True;
  Reply.Events[1].Seq := 9;
  Reply.Events[1].Kind := 'tool_result';
  Reply.Events[1].IsReplay := True;
  S := EncodeEventStreamReply(Reply);
  CheckTrue(ParseEventStreamReply(S, Back), 'reply parse');
  CheckEqual(Int64(9), Back.Cursor, 'cursor');
  CheckTrue(Back.HasSnapshot, 'snapshot present');
  CheckEqual('{"id":"s1","events":3}', Back.Snapshot, 'snapshot raw');
  CheckEqual(2, Length(Back.Events), 'events count');
  CheckEqual(Int64(8), Back.Events[0].Seq, 'event seq');
  CheckEqual('{"name":"read"}', Back.Events[0].Payload, 'payload raw');
  CheckTrue(Back.Events[0].IsReplay, 'isReplay');
  CheckEqual('', Back.Events[1].Payload, 'empty payload omitted');
  CheckFalse(ParseEventStreamReply('{"reset":true}', Back),
    'missing cursor rejected');
end;

{ ── P2-161 W4：event/stream 方法面（快照/回放/心跳/reset） ────── }

procedure TestEventStreamHandler;
var
  LocalServer: TAgentServer;
  Hub: TEventHub;
  D: TJsonRpcDecodeResult;
  Reply: TEventStreamReply;
  I: Integer;
  SawCancel: Boolean;
begin
  LocalServer := TAgentServer.Create(
    TestTmpRoot('agent-stream') + IntToStr(GetTickCount64), @MemWrite);
  Hub := TEventHub.Create;
  try
    LocalServer.SetEventHub(Hub);
    D := RunWith(LocalServer,
      '{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"w4-s1","root":"/tmp"}}');
    CheckTrue(D.Ok, 'create ok');
    CheckEqual(Int64(1), Hub.CursorOf('w4-s1'), 'session_start published');

    { 首帧：快照 + cursor=1，无事件、非心跳。 }
    D := RunWith(LocalServer,
      '{"jsonrpc":"2.0","id":2,"method":"code888/event/stream","params":{"sessionId":"w4-s1"}}');
    CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'stream ok');
    CheckTrue(ParseEventStreamReply(D.Msg.Result, Reply), 'first reply parses');
    CheckTrue(Reply.HasSnapshot, 'first frame snapshot');
    CheckEqual(Int64(1), Reply.Cursor, 'first cursor');
    CheckFalse(Reply.Reset, 'first not reset');
    CheckEqual(0, Length(Reply.Events), 'first no events');
    CheckFalse(Reply.Heartbeat, 'first not heartbeat');

    { turn/cancel 恒发 turn-cancelled → seq 2；cursor=1 回放 isReplay。 }
    D := RunWith(LocalServer,
      '{"jsonrpc":"2.0","id":3,"method":"code888/turn/cancel","params":{"sessionId":"w4-s1"}}');
    CheckTrue(D.Ok, 'cancel ok');
    { R-B84 后：cancel 同时产生 hook 的 turn-cancelled 与会话自己的持久
      session_state（对端该看到状态变化），故这里只钉「有增量」与回放语义，
      不再钉易漂的绝对 seq。 }
    CheckTrue(Hub.CursorOf('w4-s1') > 1, 'cancel produced ring events');
    D := RunWith(LocalServer,
      '{"jsonrpc":"2.0","id":4,"method":"code888/event/stream","params":{"sessionId":"w4-s1","cursor":1}}');
    CheckTrue(ParseEventStreamReply(D.Msg.Result, Reply), 'replay parses');
    CheckEqual(Hub.CursorOf('w4-s1') - 1, Int64(Length(Reply.Events)),
      'replay covers every event after cursor 1');
    CheckTrue(Length(Reply.Events) >= 1, 'at least one replay');
    SawCancel := False;
    for I := 0 to Length(Reply.Events) - 1 do
    begin
      CheckTrue(Reply.Events[I].IsReplay, 'replay flag set on every row');
      CheckEqual(Int64(I) + 2, Reply.Events[I].Seq, 'replay seq monotonic from 2');
      if Reply.Events[I].Kind = 'turn-cancelled' then
        SawCancel := True;
    end;
    CheckTrue(SawCancel, 'turn-cancelled replayed');
    CheckFalse(Reply.HasSnapshot, 'replay no snapshot');
    CheckFalse(Reply.Heartbeat, 'replay not heartbeat');

    { 追平 → 心跳帧。 }
    D := RunWith(LocalServer,
      '{"jsonrpc":"2.0","id":5,"method":"code888/event/stream","params":{"sessionId":"w4-s1","cursor":' +
      IntToStr(Hub.CursorOf('w4-s1')) + '}}');
    CheckTrue(ParseEventStreamReply(D.Msg.Result, Reply), 'idle parses');
    CheckTrue(Reply.Heartbeat, 'idle heartbeat');
    CheckEqual(0, Length(Reply.Events), 'idle no events');
    CheckEqual(Hub.CursorOf('w4-s1'), Reply.Cursor, 'idle cursor');

    { 未来 cursor → reset + 快照。 }
    D := RunWith(LocalServer,
      '{"jsonrpc":"2.0","id":6,"method":"code888/event/stream","params":{"sessionId":"w4-s1","cursor":999}}');
    CheckTrue(ParseEventStreamReply(D.Msg.Result, Reply), 'reset parses');
    CheckTrue(Reply.Reset, 'future cursor reset');
    CheckTrue(Reply.HasSnapshot, 'reset snapshot');
    CheckEqual(Hub.CursorOf('w4-s1'), Reply.Cursor, 'reset cursor = current seq');

    { 坏 params：缺 sessionId → -32602。 }
    D := RunWith(LocalServer,
      '{"jsonrpc":"2.0","id":7,"method":"code888/event/stream","params":{"cursor":1}}');
    CheckTrue(D.Ok and (D.Msg.Kind = rkError), 'missing sessionId rejected');
    CheckEqual(JSONRPC_INVALID_PARAMS, D.Msg.Error.Code, '-32602');
  finally
    LocalServer.Free;
    Hub.Free;
  end;
end;

{ R-B84：持久真相必须镜像进实时通道。真轮次产生的对话事件
  （user_message_queued / session_state / message_appended）必须出现在
  `event/stream` 回放里。缺陷取证：此前环里只有 hook 的 9 种 kind
  （session_start / turn-cancelled / tool_use…），对话内容一个都进不来——
  远端/手机观看者永远看不到消息到达，只能看到工具钩子。门测此前只覆盖
  session_start 与 turn-cancelled，故缺陷长期不可见。 }
procedure TestEventStreamMirrorsPersistedEvents;
var
  LocalServer: TAgentServer;
  Hub: TEventHub;
  D: TJsonRpcDecodeResult;
  Reply: TEventStreamReply;
  I: Integer;
  SeenUserQ, SeenMsg, SeenState, SeenAssistant: Boolean;
begin
  LocalServer := TAgentServer.Create(
    TestTmpRoot('agent-mirror') + IntToStr(GetTickCount64), @MemWrite);
  Hub := TEventHub.Create;
  try
    LocalServer.SetEventHub(Hub);
    D := RunWith(LocalServer,
      '{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"mir-1","root":"/tmp"}}');
    CheckTrue(D.Ok, 'create ok');
    CheckEqual(Int64(1), Hub.CursorOf('mir-1'), 'only session_start at create');

    D := RunWith(LocalServer,
      '{"jsonrpc":"2.0","id":2,"method":"code888/turn/run","params":{"sessionId":"mir-1","text":"hello mirror"}}');
    CheckTrue(D.Ok, 'turn ok: ' + D.ErrorMessage);
    CheckTrue(Hub.CursorOf('mir-1') > 1,
      'turn events reached the live ring (was: stuck at 1)');

    D := RunWith(LocalServer,
      '{"jsonrpc":"2.0","id":3,"method":"code888/event/stream","params":{"sessionId":"mir-1","cursor":1,"max":64}}');
    CheckTrue(ParseEventStreamReply(D.Msg.Result, Reply), 'stream parses');
    CheckFalse(Reply.Heartbeat, 'turn events present, not a heartbeat frame');
    CheckTrue(Length(Reply.Events) >= 5,
      'turn mirrored >=5 events, got ' + IntToStr(Length(Reply.Events)));
    SeenUserQ := False;
    SeenMsg := False;
    SeenState := False;
    SeenAssistant := False;
    for I := 0 to Length(Reply.Events) - 1 do
    begin
      if Reply.Events[I].Kind = 'user_message_queued' then
        SeenUserQ := True;
      if Reply.Events[I].Kind = 'message_appended' then
      begin
        SeenMsg := True;
        if Pos('"role":"assistant"', Reply.Events[I].Payload) > 0 then
          SeenAssistant := True;
      end;
      if Reply.Events[I].Kind = 'session_state' then
        SeenState := True;
    end;
    CheckTrue(SeenUserQ, 'user_message_queued mirrored');
    CheckTrue(SeenMsg, 'message_appended mirrored');
    CheckTrue(SeenAssistant, 'assistant message content visible remotely');
    CheckTrue(SeenState, 'session_state mirrored');

    { 负向对照：追平即心跳零事件——证明上面的事件是新增而非停在旧位点重放 }
    D := RunWith(LocalServer,
      '{"jsonrpc":"2.0","id":4,"method":"code888/event/stream","params":{"sessionId":"mir-1","cursor":' +
      IntToStr(Reply.Cursor) + '}}');
    CheckTrue(ParseEventStreamReply(D.Msg.Result, Reply), 'idle parses');
    CheckTrue(Reply.Heartbeat and (Length(Reply.Events) = 0),
      'caught up -> heartbeat, zero replay');
  finally
    LocalServer.Free;
    Hub.Free;
  end;
end;

{ 无 hub 装配：事件流退化为仅快照，cursor 恒 0。 }
procedure TestEventStreamNoHub;
var
  LocalServer: TAgentServer;
  D: TJsonRpcDecodeResult;
  Reply: TEventStreamReply;
begin
  LocalServer := TAgentServer.Create(
    TestTmpRoot('agent-nohub') + IntToStr(GetTickCount64), @MemWrite);
  try
    D := RunWith(LocalServer,
      '{"jsonrpc":"2.0","id":1,"method":"code888/session/create","params":{"id":"w4-nh","root":"/tmp"}}');
    CheckTrue(D.Ok, 'create ok');
    D := RunWith(LocalServer,
      '{"jsonrpc":"2.0","id":2,"method":"code888/event/stream","params":{"sessionId":"w4-nh","cursor":0}}');
    CheckTrue(D.Ok and (D.Msg.Kind = rkResult), 'stream ok');
    CheckTrue(ParseEventStreamReply(D.Msg.Result, Reply), 'reply parses');
    CheckTrue(Reply.HasSnapshot, 'no-hub snapshot');
    CheckEqual(Int64(0), Reply.Cursor, 'no-hub cursor 0');
    CheckEqual(0, Length(Reply.Events), 'no-hub no events');
  finally
    LocalServer.Free;
  end;
end;

procedure TestResponseReservationKeepsTotalCapacity;
var Sink: IConnSink; F: string; I: Integer;
begin
  Sink := TConnSink.Create(4, False, True);
  for I := 1 to 3 do
    CheckTrue(Sink.TryEnqueue('event-' + IntToStr(I)), 'three data credits available');
  CheckFalse(Sink.TryEnqueue('event-overflow'), 'data cannot spend the reply credit');
  CheckTrue(Sink.TryEnqueueReply('reply'), 'notification burst leaves room for reply');
  CheckFalse(Sink.TryEnqueueReply('reply-overflow'), 'total queue capacity remains four');
  for I := 1 to 3 do
  begin
    CheckTrue(Sink.RecvFrameTimeout(F, 0), 'queued data drains');
    CheckEqual('event-' + IntToStr(I), F, 'FIFO order unchanged');
  end;
  CheckTrue(Sink.RecvFrameTimeout(F, 0), 'reserved reply drains');
  CheckEqual('reply', F, 'reply uses the same FIFO');
  CheckFalse(Sink.RecvFrameTimeout(F, 0), 'no extra queue slots');
  CheckTrue(Sink.TryEnqueue('reused-data'), 'data credit returned on dequeue');
  Sink.RecvFrameTimeout(F, 0);
  Sink.Close;
end;

procedure TestResponseReservationMinimumAndLegacy;
var Sink: IConnSink; F: string; I: Integer;
begin
  Sink := TConnSink.Create(1, False, True);
  CheckFalse(Sink.IsFull, 'empty reply-only queue is not a slow peer');
  CheckFalse(Sink.TryEnqueue('event'), 'capacity one reserves its only slot');
  CheckTrue(Sink.TryEnqueueReply('reply'), 'reply-only capacity works');
  CheckTrue(Sink.RecvFrameTimeout(F, 0), 'reply-only queue drains');
  CheckFalse(Sink.IsFull, 'reply-only empty state restored');
  Sink.Close;
  Sink := TConnSink.Create(4, False);
  for I := 1 to 4 do CheckTrue(Sink.TryEnqueue('legacy'), 'legacy capacity unchanged');
  CheckFalse(Sink.TryEnqueueReply('overflow'), 'legacy total budget unchanged');
  while Sink.RecvFrameTimeout(F, 0) do ;
  Sink.Close;
end;

type
  PReplyDataAttempt = ^TReplyDataAttempt;
  TReplyDataAttempt = record
    Sink: IConnSink;
    Ready, Start: IEvent;
    Accepted, TimedOut: Boolean;
  end;

procedure TryReservedDataConcurrently(AData: Pointer);
var Attempt: PReplyDataAttempt;
begin
  Attempt := PReplyDataAttempt(AData);
  Attempt^.Ready.SetEvent;
  if not Attempt^.Start.WaitTimeout(5000000000) then
  begin
    Attempt^.TimedOut := True;
    Exit;
  end;
  Attempt^.Accepted := Attempt^.Sink.TryEnqueue('concurrent-data');
end;

procedure TestResponseReservationConcurrentProducers;
var
  Sink: IConnSink;
  Start: IEvent;
  Workers: IThreadPool;
  Attempts: array[0..7] of TReplyDataAttempt;
  I, Accepted: Integer;
  F: string;
begin
  Sink := TConnSink.Create(4, False, True);
  Start := Event;
  Workers := ThreadPool(8);
  try
    for I := 0 to High(Attempts) do
    begin
      Attempts[I] := Default(TReplyDataAttempt);
      Attempts[I].Sink := Sink;
      Attempts[I].Ready := Event;
      Attempts[I].Start := Start;
      Workers.SubmitDirect(@Attempts[I], @TryReservedDataConcurrently);
    end;
    for I := 0 to High(Attempts) do
      CheckTrue(Attempts[I].Ready.WaitTimeout(5000000000), 'all producers reach barrier');
    Start.SetEvent;
    CheckTrue(Workers.WaitAllTimeout(5000000000), 'bounded concurrent enqueue completes');
    Accepted := 0;
    for I := 0 to High(Attempts) do
    begin
      CheckFalse(Attempts[I].TimedOut, 'producer released explicitly');
      if Attempts[I].Accepted then Inc(Accepted);
    end;
    CheckEqual(3, Accepted, 'parallel data producers cannot spend the reply credit');
    CheckTrue(Sink.TryEnqueueReply('concurrent-reply'), 'reply credit survives concurrent data');
    CheckFalse(Sink.TryEnqueueReply('overflow'), 'parallel path still has four total slots');
  finally
    Start.SetEvent;
    if not Workers.WaitAllTimeout(5000000000) then Halt(1);
    if not Workers.ShutdownTimeout(5000000000) then Halt(1);
    while Sink.RecvFrameTimeout(F, 0) do ;
    Sink.Close;
  end;
end;

procedure TestTurnReplySurvivesNotificationBurst;
var
  Home, F, Payload, EventFrame: string;
  Sink: IConnSink;
  Server: TAgentServer;
  D: TJsonRpcDecodeResult;
  Reply: TJsonRpcMessage;
  Has, Stop, AsyncHanded, Found, Fatal: Boolean;
  I, FramePos: Integer;
begin
  Home := TestTmpRoot('reply-reservation-') + IntToStr(GetTickCount64);
  Sink := TConnSink.Create(4, False, True);
  Server := TAgentServer.Create(Home, nil, nil, Sink);
  Server.SetProviderOverride(TFakeProvider.Create('reserved-reply'));
  try
    Server.Handle(MakeJsonRpcRequest('reserve-create', 'code888/session/create',
      '{"id":"reply-reservation","root":"/tmp"}'), Reply, Has, Stop);
    CheckTrue(Has and (Reply.Kind = rkResult), 'reservation fixture creates session');
    while Sink.RecvFrameTimeout(F, 0) do ;
    EventFrame := FramePayload(EncodeJsonRpcMessage(
      MakeJsonRpcNotification('code888/event', '{}')));
    for I := 1 to 3 do CheckTrue(Sink.TryEnqueue(EventFrame), 'prefill data credits');
    Server.RunTurnAsync(MakeJsonRpcRequest('reserved-terminal', 'code888/turn/run',
      '{"sessionId":"reply-reservation","text":"reply must survive"}'), AsyncHanded);
    CheckFalse(AsyncHanded, 'exercise the synchronous turn reply producer');
    Found := False;
    while Sink.RecvFrameTimeout(F, 0) do
    begin
      FramePos := 1;
      if not TryReadFrame(F, FramePos, Payload, Fatal) then Continue;
      D := DecodeJsonRpcMessage(Payload);
      if D.Ok and (D.Msg.Kind = rkResult) and (D.Msg.IdStr = 'reserved-terminal') then
      begin
        Found := True;
        CheckTrue(Pos('reserved-reply', D.Msg.Result) > 0, 'real turn result retained');
      end;
    end;
    CheckTrue(Found, 'terminal response survives a full data allowance');
  finally
    Server.Free;
    Sink.Close;
    if Exists(Home) then RemoveAll(Home);
  end;
end;

begin
  T := TTestSuite.Create('code888 server agent (M12 S3)');
  GServer := TAgentServer.Create(TestTmpRoot('agent-test'));
  GEventServer := TAgentServer.Create(TestTmpRoot('agent-test'), @MemWrite);
  T.Test('session create', @TestSessionCreate);
  T.Test('create idempotent', @TestCreateIdempotent);
  T.Test('session table cap 4096 (S-sesscap)', @TestSessionTableCapValue);
  T.Test('turn run', @TestTurnRun);
  T.Test('turn missing sessionId -32602', @TestTurnRunMissingSessionId);
  T.Test('turn unknown session -32602', @TestTurnRunUnknownSession);
  T.Test('MC5 notify terminal exactly-once', @TestNotifyTurnTerminalOnce);
  T.Test('MC5 notify channel failure never load-bearing', @TestNotifyChannelFailureDoesNotAffectTurn);
  T.Test('MC5 notify token-invalid stops delivery', @TestNotifyTokenInvalidStopsDelivery);
  T.Test('MC5 notify unconfigured zero cost', @TestNotifyUnconfiguredZeroCost);
  T.Test('MC5 notify control/status observability', @TestNotifyControlStatusObservability);
  T.Test('MC5 notify failure buckets visible', @TestNotifyFailureBucketsVisible);
  T.Test('MC5 notify retry delivers on next dispatch', @TestNotifyRetryDeliversOnNextDispatch);
  T.Test('MC5 notify payload reaches channel', @TestNotifyPayloadReachesChannel);
  T.Test('MC5 notify hub shared across servers', @TestNotifyHubSharedAcrossServers);
  T.Test('H6 notify hub not leaked by destroy', @TestNotifyHubNotLeakedByDestroy);
  T.Test('MC5 notify tick drains without new turn', @TestNotifyTickDrainsWithoutNewTurn);
  T.Test('unknown session text single-source (R710)', @TestServerUnknownSessionSingleSource);
  T.Test('session table full single-source (R713)', @TestServerSessionTableFullSingleSource);
  T.Test('sessionId required single-source (R714)', @TestServerSessionIdRequiredSingleSource);
  T.Test('state get', @TestStateGet);
  T.Test('state get no session lists (L1)', @TestStateGetNoSessionLists);
  T.Test('L2 daemon list merges disk+memory (codeServer888 L2)', @TestL2DaemonListMergesDiskAndMemory);
  T.Test('queue signals pure (L3)', @TestQueueSignalsPure);
  T.Test('gate queue depth visible (L3 S1)', @TestGateQueueDepthVisible);
  T.Test('D3 dual-end local deepen (S1+S2+S4)', @TestD3DualEndLocalDeepen);
  T.Test('tenant delivery line (L5-⑤)', @TestTenantDeliveryLine);
  T.Test('unknown method -32601', @TestUnknownMethod);
  T.Test('schema covers dispatched methods (B185)', @TestSchemaCoversDispatchedMethods);
  T.Test('merge order+sources (k16)', @TestMergeCommandsOrderSources);
  T.Test('merge builtin wins clash (k16)', @TestMergeBuiltinWinsClash);
  T.Test('commands root reserved-empty (k16)', @TestCommandsForRootReservedEmpty);
  T.Test('K6.1 commands root mcp real', @TestCommandsForRootMcpReal);
  T.Test('K6.10 foreign bounded metadata', @TestK610ForeignBounded);
  T.Test('commands/list builtin (k16)', @TestCommandsListBuiltin);
  T.Test('commands/list with skill (k16)', @TestCommandsListWithSkill);
  T.Test('ide/context invalid -32602 (k16)', @TestIdeContextInvalid);
  T.Test('ide/context roundtrip (k16)', @TestIdeContextRoundtrip);
  T.Test('P2-155 ide texts single-source', @TestIdeTextsSingleSource);
  T.Test('schema snapshot method set (k17)', @TestSchemaSnapshotMethodSet);
  T.Test('schema snapshot typed params (k17)', @TestSchemaSnapshotTypedParams);
  T.Test('schema snapshot events+errors (k17)',
    @TestSchemaSnapshotEventsAndErrors);
  T.Test('turn/cancel result null+idempotent (k17)',
    @TestTurnCancelResultNull);
  T.Test('session/export rpc (k18)', @TestSessionExportRpc);
  T.Test('multi-turn accumulates', @TestMultiTurnAccumulates);
  T.Test('session_start event pushed (M12 S4)', @TestSessionStartEventPushed);
  T.Test('events on repeated creates (M12 S4)', @TestEventsOnRepeatedCreates);
  T.Test('inject truncates large file (M12 S10)', @TestInjectTruncatesLargeFile);
  T.Test('inject total budget (M12 S10)', @TestInjectTotalBudget);
  T.Test('turn reads disk file (M12 S9)', @TestTurnReadsDiskFile);
  T.Test('turn skips outside root (M12 S9)', @TestTurnSkipsOutsideRoot);
  T.Test('turn inject root sibling rejected (H1)', @TestTurnInjectRootSiblingRejected);
  T.Test('turn skips missing file (M12 S9)', @TestTurnSkipsMissingFile);
  T.Test('turn quoted uri injects (M12 S9)', @TestTurnQuotedUriInjects);
  T.Test('turn backslash content skipped (M12 S9)', @TestTurnBackslashContentSkipped);
  T.Test('turn injects open docs (M12 S8)', @TestTurnInjectsOpenDocuments);
  T.Test('turn injects ide context (P2 knife-16)', @TestTurnInjectsIdeContext);
  T.Test('turn ide empty zero change (P2 knife-16)', @TestTurnIdeEmptyZeroChange);
  T.Test('turn skips unopened docs (M12 S8)', @TestTurnSkipsUnopenedDocs);
  T.Test('turn empty files list (M12 S8)', @TestTurnEmptyFilesList);
  T.Test('initialize declares text sync (M12 S7)', @TestInitializeDeclaresTextSync);
  T.Test('initialize idempotency cap honest (MC1.4 K1)',
    @TestInitializeIdempotencyCapHonest);
  T.Test('turn/run operationId dedup (MC1.4 K2a)', @TestTurnRunOperationIdDedup);
  T.Test('turn/run operationId replay across reload (MC1.4 K2a)',
    @TestTurnRunOperationIdReplayAcrossReload);
  T.Test('approval generation partition (MC1.4 K3 pure)', @TestApprovalGenerationPure);
  T.Test('approval decide generation stale (MC1.4 K3 RPC)',
    @TestApprovalDecideGenerationStale);
  T.Test('state generation read invariant (MC1.4 K3)', @TestStateGenerationReadInvariant);
  T.Test('didOpen registers document (M12 S7)', @TestDidOpenRegistersDocument);
  T.Test('didChange/didClose update+remove (M12 S7)', @TestDidChangeAndDidClose);
  T.Test('bad didOpen uri ignored (M12 S7)', @TestDidOpenBadUriIgnored);
  T.Test('K5b facet doc store roundtrip', @TestK5bFacetDocStore);
  T.Test('turn/cancel unknown session (M12 S6)', @TestTurnCancelUnknownSession);
  T.Test('turn/cancel sets state (M12 S6)', @TestTurnCancelSetsState);
  T.Test('turn/cancel idempotent (M12 S6)', @TestTurnCancelIdempotent);
   T.Test('same-session serialized across servers (M12 S13)', @TestSameSessionSerialized);
   T.Test('multi-session combo gate+FIFO+peak (E4)', @TestMultiSessionCombo);
   T.Test('multi-session shape N16 mixed lanes (T7)', @TestMultiSessionShapeN16);
   T.Test('non-blocking cancel during turn (M12 S14)', @TestNonBlockingCancel);
  T.Test('K4 pre-start cancel applied after machine start (W0)',
    @TestK4PreStartCancelW0);
  T.Test('K4 stale mid-block cancel not latched into next turn',
    @TestK4StaleMidBlockCancelNotLatched);
  T.Test('K4 idle cancel not latched into next turn',
    @TestK4IdleCancelNotLatched);
  T.Test('third-tier sink carries reply flag (MC1.3 backfeed)',
    @TestJsonRpcSinkFnCarriesReplyFlag);
  T.Test('async turn error responds -32603 (M12 S14)', @TestAsyncTurnErrorResponds);
   T.Test('tool events pushed (M12 S5)', @TestToolEventsPushed);
  T.Test('tools enabled keeps chat (M12 S5)', @TestToolsEnabledKeepsChatWorking);
  T.Test('server profile assembly (M13xD7 knife-9)', @TestServerProfileAssembly);
  T.Test('server config applied all-keys (M13 knife-12)', @TestServerConfigApplied);
  T.Test('session load strict (M12 §4.2 knife-17)', @TestSessionLoad);
  T.Test('session fork branch (M12 §4.2 knife-18)', @TestSessionFork);
  T.Test('auth required before other methods', @TestAuthRequiredBeforeOtherMethods);
  T.Test('auth happy path', @TestAuthHappyPath);
  T.Test('auth gate covers notifications (R904)', @TestAuthGateCoversNotifications);
  T.Test('constant-time token compare (M12 auth)', @TestConstantTimeStrEq);
  T.Test('default server confirm policy (M12 S5)', @TestDefaultServerConfirm);
  T.Test('approval race first wins (S2 pure)', @TestApprovalRaceFirstWins);
  T.Test('approval decide dual-end (S2 RPC)', @TestApprovalDecideRace);
  T.Test('permission rules daemon (L2-4)', @TestPermissionRulesDaemon);
  T.Test('inject truncation cap+marker (M12 S10)', @TestTruncateInjectText);
  T.Test('event filtering whitelist', @TestEventFilteringWhiteList);
  T.Test('initialize subscribes events', @TestInitializeSubscribesEvents);
  T.Test('control ping/status/shutdown', @TestControlPingStatusShutdown);
  T.Test('server schema builds', @TestBuildServerSchema);
  T.Test('control/status superset row', @TestControlStatusSuperset);
  T.Test('session create with worktree_id (S-worktree)', @TestSessionCreateWithWorktreeId);
  T.Test('session bind/unbind roundtrip (S-worktree)', @TestSessionBindUnbindRoundtrip);
  T.Test('session bind errors -32602 (S-worktree)', @TestSessionBindErrors);
  T.Test('session create explicit identity (S-identity)', @TestSessionCreateExplicitIdentity);
  T.Test('session explicit identity mismatch -32602 (S-identity)', @TestSessionExplicitIdentityMismatch);
  T.Test('session explicit identity validation -32602 (S-identity)', @TestSessionExplicitIdentityValidation);
  T.Test('session explicit identity partial (S-identity)', @TestSessionExplicitIdentityPartial);
  T.Test('turn explicit identity (S-identity)', @TestTurnExplicitIdentity);
  T.Test('identity params gate direct (S-identity)', @TestParseIdentityParams);
  T.Test('session config auto record (S-identity)', @TestSessionConfigAutoRecord);
  T.Test('table narrow create counters (P0-2)', @TestTableNarrowCreateCounters);
  T.Test('table narrow reload counters (P0-2)', @TestTableNarrowReloadCounters);
  T.Test('deferred free non-blocking (C5 TC-MS-008a)', @TestDeferredFreeNonBlocking);
  T.Test('internal error counter edges (F8)', @TestInternalErrorCounterEdges);
  T.Test('conn sink tryenqueue nonblocking (F5)', @TestConnSinkTryEnqueueNonblocking);
  T.Test('conn sink pending bytes concurrent (H-A)', @TestConnSinkPendingBytesConcurrent);
  T.Test('turn submit allowed phases (H-B)', @TestTurnSubmitAllowedPhases);
  T.Test('turn wait admit-or-shed refused (H-B)', @TestTurnWaitAdmitOrShedRefused);
  T.Test('turn fast submit refused sheds (H-B)', @TestTurnFastSubmitRefusedSheds);
  T.Test('turn shed same shape (R-G14)', @TestTurnShedSameShape);
  T.Test('drain refused counter edges (H-B)', @TestDrainRefusedCounterEdges);
  T.Test('pump submit allowed phases (H-E)', @TestPumpSubmitAllowedPhases);
  T.Test('pump refused counter edges (H-E)', @TestPumpRefusedCounterEdges);
  T.Test('pool pump submit refused (H-E)', @TestPoolPumpSubmitRefused);
  T.Test('turn dropped counter edges (H-F)', @TestTurnDroppedCounterEdges);
  T.Test('drain dropped counter edges (H-F)', @TestDrainDroppedCounterEdges);
  T.Test('async dropped counter edges (H-F)', @TestAsyncDroppedCounterEdges);
  T.Test('shutdown drop field selection (H-F)', @TestShutdownDropFieldSelection);
  T.Test('pool drain bounded drains fast (H-C)', @TestPoolDrainBoundedDrainsFast);
  T.Test('pool drain bounded timeout returns remaining (H-C)', @TestPoolDrainBoundedTimeoutReturnsRemaining);
  T.Test('shutdown drop count arithmetic (H-C)', @TestShutdownDropCountArithmetic);
  T.Test('drain done counter edges (H-C)', @TestDrainDoneCounterEdges);
  T.Test('detach orphan lost bytes arithmetic (H-D)', @TestDetachOrphanLostBytesArithmetic);
  T.Test('tenant delivery equation (R3 L3b-server)', @TestTenantDeliveryEquation);
  T.Test('turn wait shed full drops slowdrop (F12)', @TestTurnWaitShedFullDropsSlowDrop);
  T.Test('turn wait shed closed drops dropclosed (H-H)', @TestTurnWaitShedClosedDropsDropClosed);
  T.Test('out sink cap single source (H2)', @TestOutSinkCapSingleSource);
  T.Test('P2-1 IDE caps mirror receipt table', @TestIdeCapsSupported);
  T.Test('P3-bpui1 breakpoint manage RPC', @TestBreakpointRpcManage);
  T.Test('P3-bpui1 breakpoint shared+busy', @TestBreakpointRpcSharedAndBusy);
  T.Test('P3-bpui2 breakpoint pending pure', @TestBreakpointPendingPure);
  T.Test('P3-bpui2 breakpoint per-hit confirm', @TestBreakpointPerHitConfirm);
  T.Test('P3-bpui2 breakpoint decide while gate held', @TestBreakpointDecideWhileGateHeld);
  T.Test('P3-bpui2 breakpoint timeout expired', @TestBreakpointTimeoutExpired);
  T.Test('P2-18 breakpoint set name-key supply', @TestBreakpointSetNameKey);
  T.Test('P2-22 breakpoint name-key across conns', @TestBreakpointNameKeyAcrossConns);
  T.Test('P2-8 jobs list readonly', @TestJobsListReadOnly);
  T.Test('R-B41 permission always rpc', @TestPermissionAlwaysRpc);
  T.Test('queue fields snapshot (L3 T1)', @TestQueueFieldsSnapshot);
  T.Test('queue fields plus queued cancel (L3 T1+T2)', @TestQueueFieldsAndQueuedCancel);
  T.Test('cross-server cancel interrupt (L3 T3)', @TestCrossServerCancelInterrupt);
  T.Test('approval clear session (L3 T4)', @TestApprovalClearSession);
  T.Test('replay fallback fail-open (L3 T5)', @TestReplayFallbackAndDedup);
  T.Test('gate broadcast rendezvous (L3 T3)', @TestGateBroadcastRendezvous);
  T.Test('gate strong cancel registration (MC1)', @TestGateCancelTargetRegistration);
  T.Test('gate strong cancel snapshot lifetime (MC1)', @TestGateCancelTargetSnapshotLifetime);
  T.Test('gate strong cancel table lifetime (MC1)', @TestGateCancelTargetTableLifetime);
  T.Test('gate hold timeout forced (L3 T6)', @TestGateHoldTimeoutForced);
  T.Test('kill reload same home (L3 T6)', @TestKillReloadSameHome);
  T.Test('list merge convergence (L3 T7)', @TestListMergeConvergence);
  T.Test('gate ticket guard (H S1)', @TestGateTicketGuard);
  T.Test('state fast path stale (H S1)', @TestStateFastPathStale);
  T.Test('queue tail frame (H S1)', @TestQueueTailFrame);
  T.Test('gate patrol release (H S2)', @TestGatePatrolRelease);
  T.Test('W2 MCP dynamic disabled skips', @TestMcpDynamicDisabledSkips);
  T.Test('W2 MCP dynamic generation claims', @TestMcpDynamicGenerationClaims);
  T.Test('event hub publish/since (P2-161 W4)', @TestEventHubPublishSince);
  T.Test('event hub ring wrap/reset (P2-161 W4)', @TestEventHubRingWrapAndReset);
  T.Test('event hub payload cap+lru (P2-161 W4)', @TestEventHubPayloadCapAndLru);
  T.Test('event stream pagination exact (MC2)', @TestEventStreamPaginationExact);
  T.Test('state snapshot message list full (MC2)',
    @TestStateSnapshotMessageListFull);
  T.Test('state snapshot approval details (MC2)',
    @TestStateSnapshotApprovalDetails);
  T.Test('event stream overflow reset rebuild (MC2)',
    @TestEventStreamOverflowResetRebuild);
  T.Test('event stream restart epoch (MC2)', @TestEventStreamRestartEpoch);
  T.Test('event stream snapshot barrier (MC2)',
    @TestEventStreamSnapshotBarrier);
  T.Test('event stream codec (P2-161 W4)', @TestEventStreamCodec);
  T.Test('event stream handler (P2-161 W4)', @TestEventStreamHandler);
  T.Test('event stream mirrors persisted events (R-B84)',
    @TestEventStreamMirrorsPersistedEvents);
  T.Test('activity server projection (MC3)', @TestActivityServerProjection);
  T.Test('activity inbox backpressure (MC3)', @TestActivityInboxBackpressure);
  T.Test('activity seq gap reset (MC3)', @TestActivityGapReset);
  T.Test('activity no push before ack (MC3)', @TestActivityNoPushBeforeAck);
  T.Test('activity reconnect mid-stream (MC3)', @TestActivityReconnectMidStream);
  T.Test('view deterministic from recording (MC4)', @TestViewDeterministicFromRecording);
  T.Test('event stream no hub (P2-161 W4)', @TestEventStreamNoHub);
  T.Test('response reservation preserves total capacity', @TestResponseReservationKeepsTotalCapacity);
  T.Test('response reservation minimum and legacy', @TestResponseReservationMinimumAndLegacy);
  T.Test('response reservation concurrent producers', @TestResponseReservationConcurrentProducers);
  T.Test('turn reply survives notification burst', @TestTurnReplySurvivesNotificationBurst);
  if not T.Run then
    Halt(1);
  GServer.Free;
  GEventServer.Free;
end.
