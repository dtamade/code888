{ code888.server.agent — session 池 + code888/* 方法翻译（M12 S3）
 *
 * 每 session 独立 TRuntime（隔离优先，ARCH 二选一写死：不共享可变状态）。
 * 方法面：code888/session/create · code888/turn/run · code888/state/get。
 * 标准 LSP（initialize/shutdown/exit）在此处理；其余 → -32601。
 * 禁止 uses FPC SysUtils。
 }
unit code888.server.agent;

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.json,
  nextpas.core.json.builder,
  nextpas.core.json.types,
  nextpas.core.text.conv,
  nextpas.core.time,
  code888.server.rpc,
  code888.server.transport,
  code888.protocol,
  code888.hooks,
  code888.session,
  code888.runtime,
  code888.provider,
  code888.provider.fake;

type
  TAgentEntry = record
    Id: string;
    Sess: TSession;
    Rt: TRuntime;
    Hooks: THookRegistry;
  end;

  TAgentServer = class
  private
    FHome: string;
    FWriteFn: TJsonRpcWriteFn;
    FEntries: array of TAgentEntry;
    function Find(const AId: string): Integer;
    function CreateOrGet(const AId, ARoot: string): Integer;
    function EnsureProvider: TLLMProvider;
  public
    { AWriteFn = 事件推送写端；nil = 不推送 }
    constructor Create(const AHome: string; const AWriteFn: TJsonRpcWriteFn = nil);
    destructor Destroy; override;
    procedure EmitEvent(const ASessId, AKind, APayload: string);
    procedure HandleHook(const ACtx: THookContext);
    procedure Handle(const AMsg: TJsonRpcMessage;
      var AResponse: TJsonRpcMessage; var AHasResponse: Boolean; var AStop: Boolean);
  end;

{ 适配 TJsonRpcHandler（AUserData = TAgentServer） }
procedure AgentHandlerProc(const AMsg: TJsonRpcMessage;
  var AResponse: TJsonRpcMessage; var AHasResponse: Boolean; var AStop: Boolean;
  const AUserData: Pointer);

{ M12 S4: hook 回调为全局过程指针（Pascal 无闭包）；进程单服务器语义 }
var
  GAgentNotifier: TAgentServer;

procedure AgentHookCallback(const ACtx: THookContext);

implementation

{ ── 池 ─────────────────────────────────────────────────────────────────── }

constructor TAgentServer.Create(const AHome: string; const AWriteFn: TJsonRpcWriteFn);
begin
  inherited Create;
  FHome := AHome;
  FWriteFn := AWriteFn;
  SetLength(FEntries, 0);
  GAgentNotifier := Self;
end;

destructor TAgentServer.Destroy;
var
  I: Integer;
begin
  for I := 0 to High(FEntries) do
  begin
    { Rt 先释放（不 owns session），再释放 session }
    FEntries[I].Rt.Free;
    FEntries[I].Sess.Free;
    FEntries[I].Hooks.Free;
  end;
  if GAgentNotifier = Self then
    GAgentNotifier := nil;
  SetLength(FEntries, 0);
  inherited Destroy;
end;

function TAgentServer.Find(const AId: string): Integer;
var
  I: Integer;
begin
  Result := -1;
  for I := 0 to High(FEntries) do
    if FEntries[I].Id = AId then
      Exit(I);
end;

function TAgentServer.CreateOrGet(const AId, ARoot: string): Integer;
var
  N: Integer;
  Sess: TSession;
  Rt: TRuntime;
begin
  Result := Find(AId);
  if Result >= 0 then
    Exit(Result);
  { 有则载无则建（对齐 D23 -s 语义）}
  Sess := OpenOrCreateSession(FHome, ARoot, AId);
  Rt := TRuntime.Create;
  N := Length(FEntries);
  SetLength(FEntries, N + 1);
  FEntries[N].Id := AId;
  FEntries[N].Sess := Sess;
  FEntries[N].Rt := Rt;
  { M12 S4: 事件推送 hooks（6 类型全注册）。顺序关键：先 SetHookRegistry
    再 BindSession，否则 session_start 丢失（FireHook 遇 nil 静默）。
    通知帧先于 create 响应——同写顺序。}
  FEntries[N].Hooks := THookRegistry.Create;
  FEntries[N].Hooks.RegisterHook(htPreToolUse, @AgentHookCallback, 'agent-server');
  FEntries[N].Hooks.RegisterHook(htPostToolUse, @AgentHookCallback, 'agent-server');
  FEntries[N].Hooks.RegisterHook(htSessionStart, @AgentHookCallback, 'agent-server');
  FEntries[N].Hooks.RegisterHook(htSessionEnd, @AgentHookCallback, 'agent-server');
  FEntries[N].Hooks.RegisterHook(htBudgetExhausted, @AgentHookCallback, 'agent-server');
  FEntries[N].Hooks.RegisterHook(htWorkspaceEvent, @AgentHookCallback, 'agent-server');
  Rt.SetHookRegistry(FEntries[N].Hooks);
  Rt.BindSession(Sess, False);
  Rt.SetTools([]);
  Result := N;
end;

function TAgentServer.EnsureProvider: TLLMProvider;
begin
  Result := nil;
  try
    Result := ResolveProvider('fake');
  except
    on E: EInvalidArgument do
    begin
      EnsureFakeRegistered('fake-reply');
      Result := ResolveProvider('fake');
    end;
  end;
end;

{ ── 方法翻译 ───────────────────────────────────────────────────────────── }

procedure TAgentServer.Handle(const AMsg: TJsonRpcMessage;
  var AResponse: TJsonRpcMessage; var AHasResponse: Boolean; var AStop: Boolean);
var
  P: TJsonValue;
  IdV, RootV, TextV, Idx: TJsonValue;
  SessId, Root, Text, SessionId: string;
  Snapshot: TSessionSnapshot;
  B: IJsonBuilder;
  I, Ent: Integer;
  PrevNotifier: TAgentServer;
begin
  AStop := False;
  AHasResponse := False;
  { M12 S4: 单线程处理中实例即通知器（多实例测试/多服务器共存不串扰） }
  PrevNotifier := GAgentNotifier;
  GAgentNotifier := Self;
  if AMsg.Kind = rkNotification then
  begin
    if AMsg.Method = 'exit' then
      AStop := True;
    Exit;
  end;
  if AMsg.Kind <> rkRequest then
    Exit;

  if AMsg.Method = 'initialize' then
  begin
    AResponse := MakeJsonRpcResult(AMsg.IdStr, '{"capabilities":{}}');
    CopyJsonRpcId(AMsg, AResponse);
    AHasResponse := True;
    Exit;
  end;
  if AMsg.Method = 'shutdown' then
  begin
    AResponse := MakeJsonRpcResult(AMsg.IdStr, 'null');
    CopyJsonRpcId(AMsg, AResponse);
    AHasResponse := True;
    AStop := True;
    Exit;
  end;

  P := JsonParse(AMsg.Params).Root;

  if AMsg.Method = 'code888/session/create' then
  begin
    SessId := '';
    IdV := P.ObjectGet('id');
    if IdV.IsValid and (IdV.Kind = jnkString) then
      SessId := IdV.AsStr.ToString;
    Root := '';
    RootV := P.ObjectGet('root');
    if RootV.IsValid and (RootV.Kind = jnkString) then
      Root := RootV.AsStr.ToString;
    if SessId = '' then
      SessId := 'srv-' + IntToStr(GetTickCount64 mod 1000000);
    CreateOrGet(SessId, Root);
    B := JsonBuilder(32);
    B.BeginObject;
    B.Key('id');
    B.Str(SessId);
    B.EndObject;
    AResponse := MakeJsonRpcResult(AMsg.IdStr, B.ToString);
    CopyJsonRpcId(AMsg, AResponse);
    AHasResponse := True;
    Exit;
  end;

  if (AMsg.Method = 'code888/turn/run') or (AMsg.Method = 'code888/state/get') then
  begin
    SessId := '';
    IdV := P.ObjectGet('sessionId');
    if IdV.IsValid and (IdV.Kind = jnkString) then
      SessId := IdV.AsStr.ToString;
    if SessId = '' then
    begin
      AResponse := MakeJsonRpcError(AMsg.IdStr, JSONRPC_INVALID_PARAMS,
        'sessionId is required', '');
      CopyJsonRpcId(AMsg, AResponse);
      AHasResponse := True;
      Exit;
    end;
    Ent := Find(SessId);
    if Ent < 0 then
    begin
      AResponse := MakeJsonRpcError(AMsg.IdStr, JSONRPC_INVALID_PARAMS,
        'unknown session: ' + SessId, '');
      CopyJsonRpcId(AMsg, AResponse);
      AHasResponse := True;
      Exit;
    end;

    if AMsg.Method = 'code888/turn/run' then
    begin
      Text := '';
      TextV := P.ObjectGet('text');
      if TextV.IsValid and (TextV.Kind = jnkString) then
        Text := TextV.AsStr.ToString;
      try
        FEntries[Ent].Rt.SetProvider(EnsureProvider);
        FEntries[Ent].Rt.RunTurnText(Text);
      except
        on E: ERuntimeError do
        begin
          AResponse := MakeJsonRpcError(AMsg.IdStr, JSONRPC_INTERNAL_ERROR,
            'turn failed: ' + E.Message, '');
          CopyJsonRpcId(AMsg, AResponse);
          AHasResponse := True;
          Exit;
        end;
      end;
      { 响应 = 最后一条 assistant 消息文本 }
      Snapshot := FEntries[Ent].Rt.GetState;
      B := JsonBuilder(32);
      B.BeginObject;
      B.Key('assistant');
      Text := '';
      for I := Snapshot.MessageCount - 1 downto 0 do
        if Snapshot.Messages[I].Role = mrAssistant then
        begin
          Text := Snapshot.Messages[I].Parts[0].Text;
          Break;
        end;
      B.Str(Text);
      B.EndObject;
      AResponse := MakeJsonRpcResult(AMsg.IdStr, B.ToString);
      CopyJsonRpcId(AMsg, AResponse);
      AHasResponse := True;
      Exit;
    end;

    { state/get }
    Snapshot := FEntries[Ent].Rt.GetState;
    B := JsonBuilder(32);
    B.BeginObject;
    B.Key('id');
    B.Str(SessId);
    B.Key('messages');
    B.Int(Snapshot.MessageCount);
    B.Key('events');
    B.Int(Snapshot.EventCount);
    B.EndObject;
    AResponse := MakeJsonRpcResult(AMsg.IdStr, B.ToString);
    CopyJsonRpcId(AMsg, AResponse);
    AHasResponse := True;
    GAgentNotifier := PrevNotifier;
    Exit;
  end;

  { 未知方法：无响应 → loop 兜底 -32601 }
  GAgentNotifier := PrevNotifier;
end;

procedure AgentHandlerProc(const AMsg: TJsonRpcMessage;
  var AResponse: TJsonRpcMessage; var AHasResponse: Boolean; var AStop: Boolean;
  const AUserData: Pointer);
begin
  TAgentServer(AUserData).Handle(AMsg, AResponse, AHasResponse, AStop);
end;

procedure AgentHookCallback(const ACtx: THookContext);
begin
  if GAgentNotifier <> nil then
    GAgentNotifier.HandleHook(ACtx);
end;

procedure TAgentServer.EmitEvent(const ASessId, AKind, APayload: string);
var
  B: IJsonBuilder;
  N: TJsonRpcMessage;
  F: string;
begin
  if FWriteFn = nil then
    Exit;
  B := JsonBuilder(64);
  B.BeginObject;
  B.Key('sessionId');
  B.Str(ASessId);
  B.Key('kind');
  B.Str(AKind);
  if APayload <> '' then
  begin
    B.Key('payload');
    B.RawJson(APayload);
  end;
  B.EndObject;
  N := MakeJsonRpcNotification('code888/event', B.ToString);
  F := FramePayload(EncodeJsonRpcMessage(N));
  if Length(F) > 0 then
    FWriteFn(F[1], SizeUInt(Length(F)));
end;

procedure TAgentServer.HandleHook(const ACtx: THookContext);
var
  SessId: string;
begin
  SessId := '';
  if ACtx.Session <> nil then
    SessId := ACtx.Session.Id;
  EmitEvent(SessId, ACtx.Event.Kind, string(ACtx.Event.Payload));
end;

end.
