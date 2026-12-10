program test_acp;

{$I nextpas.core.settings.inc}

uses
  nextpas.core.thread.init,
  nextpas.core.base,
  nextpas.core.test,
  nextpas.core.sync,
  nextpas.core.thread,
  nextpas.core.thread.intf,
  nextpas.core.time,
  nextpas.core.json,
  nextpas.core.json.value,
  nextpas.core.json.types,
  nextpas.core.text.conv,
  code888.acp.protocol;

var
  T: TTestSuite;

type
  TFakeHost = class(TInterfacedObject, IAcpHost)
  private
    FCancelled: string;
    FClosed: string;
    FBroker: IAcpPermissionBroker;
    FCancelEvent: IEvent;
    FActivePromptId: string;
    FNextSession: Integer;
    FHoldEntered, FHoldRelease: IEvent;
    FPromptCalls: Integer;
    FPostStopAskRejected: Boolean;
  public
    constructor Create;
    function NewSession(const ACwd: string; out AId, AErr: string): Boolean;
    function LoadSession(const AId, ACwd: string; out AErr: string): Boolean;
    function Prompt(const AId, AText: string; const AEmit: TAcpUpdateSink;
      out AStopReason, AErr: string): Boolean;
    procedure Cancel(const AId: string);
    function CloseSession(const AId: string; out AErr: string): Boolean;
    procedure SetPermissionBroker(const ABroker: IAcpPermissionBroker);
    procedure SetUpdateSink(const ASink: TAcpUpdateProc);
    property HoldEntered: IEvent read FHoldEntered;
    property HoldRelease: IEvent read FHoldRelease;
    property PromptCalls: Integer read FPromptCalls;
    property PostStopAskRejected: Boolean read FPostStopAskRejected;
    property Cancelled: string read FCancelled;
    property Closed: string read FClosed;
    property CancelEvent: IEvent read FCancelEvent;
  end;

  TPoolExecutor = class(TInterfacedObject, IAcpExecutor)
  private
    FPool: IThreadPool;
  public
    constructor Create(const APool: IThreadPool);
    procedure Submit(const AJob: TAcpJobProc);
  end;

var
  GCaptured: TStringArray;
  GCaptureMu: INativeMutex;
  GDrainDone, GDrainWarning, GWriteEntered, GWriteRelease: IEvent;
  GBlockedWriteId: Integer;

procedure CaptureLine(const ALine: string);
begin
  GCaptureMu.Acquire;
  try
    SetLength(GCaptured, Length(GCaptured) + 1);
    GCaptured[High(GCaptured)] := ALine;
  finally
    GCaptureMu.Release;
  end;
  if (GBlockedWriteId <> 0) and
    (Pos('"id":' + IntToStr(GBlockedWriteId) + ',', ALine) > 0) then
  begin
    GWriteEntered.SetEvent;
    GWriteRelease.Wait;
  end;
end;

procedure CaptureDrainWarning(const ALine: string);
begin
  if Pos('waiting', ALine) > 0 then
    GDrainWarning.SetEvent;
end;

procedure ResetCapture;
begin
  GCaptureMu.Acquire;
  try
    GCaptured := nil;
  finally
    GCaptureMu.Release;
  end;
end;

function CapturedCount: Integer;
begin
  GCaptureMu.Acquire;
  try
    Result := Length(GCaptured);
  finally
    GCaptureMu.Release;
  end;
end;

function CapturedAt(const AIndex: Integer): string;
begin
  GCaptureMu.Acquire;
  try
    if (AIndex >= 0) and (AIndex < Length(GCaptured)) then
      Result := GCaptured[AIndex]
    else
      Result := '';
  finally
    GCaptureMu.Release;
  end;
end;

constructor TFakeHost.Create;
begin
  inherited Create;
  FCancelEvent := Event(True);
  FNextSession := 1;
  FHoldEntered := Event(True);
  FHoldRelease := Event(True);
end;

procedure TFakeHost.SetPermissionBroker(const ABroker: IAcpPermissionBroker);
begin
  FBroker := ABroker;
end;

procedure TFakeHost.SetUpdateSink(const ASink: TAcpUpdateProc);
begin
end;

function TFakeHost.NewSession(const ACwd: string; out AId, AErr: string): Boolean;
begin
  AErr := '';
  AId := 'sess-' + IntToStr(FNextSession);
  Inc(FNextSession);
  Result := True;
end;

function TFakeHost.LoadSession(const AId, ACwd: string; out AErr: string): Boolean;
begin
  AErr := '';
  Result := (AId = 'sess-1') or (AId = 'sess-2');
  if not Result then
    AErr := 'unknown session: ' + AId;
end;

function TFakeHost.Prompt(const AId, AText: string; const AEmit: TAcpUpdateSink;
  out AStopReason, AErr: string): Boolean;
var
  Ok, Always: Boolean;
  Feedback, Err: string;
begin
  Inc(FPromptCalls);
  AErr := '';
  AStopReason := 'end_turn';
  Result := (AId = 'sess-1') or (AId = 'sess-2');
  if not Result then
  begin
    AErr := 'unknown session: ' + AId;
    Exit;
  end;
  FActivePromptId := AId;
  if AText = 'hold after cancel' then
  begin
    FHoldEntered.SetEvent;
    FHoldRelease.Wait;
    FBroker.Ask(AId, 'WriteFile', 'after shutdown', Ok, Always, Feedback, Err);
    FPostStopAskRejected := (not Ok) and (Err = 'server is shutting down');
    Exit;
  end;
  if (AText = 'ask allow') or (AText = 'ask reject') or (AText = 'ask timeout')
    or (AText = 'ask cancel') then
  begin
    if FBroker = nil then
    begin
      AErr := 'no permission broker';
      Result := False;
      Exit;
    end;
    FBroker.Ask(AId, 'WriteFile', 'write file', Ok, Always, Feedback, Err);
    if Err <> '' then
    begin
      AErr := Err;
      Result := False;
      Exit;
    end;
    if Assigned(AEmit) then
    begin
      if Ok then
        AEmit('approved')
      else
        AEmit('denied');
    end;
    if CancelEvent.IsSet then
      AStopReason := 'cancelled';
    Exit;
  end;
  if Assigned(AEmit) then
    AEmit('hello ' + AText);
end;

procedure TFakeHost.Cancel(const AId: string);
begin
  FCancelled := AId;
  if AId = FActivePromptId then
    FCancelEvent.SetEvent;
end;

function TFakeHost.CloseSession(const AId: string; out AErr: string): Boolean;
begin
  FClosed := AId;
  AErr := '';
  Result := True;
end;

constructor TPoolExecutor.Create(const APool: IThreadPool);
begin
  inherited Create;
  FPool := APool;
end;

procedure TPoolExecutor.Submit(const AJob: TAcpJobProc);
begin
  FPool.Submit(procedure
    begin
      AJob();
    end);
end;

function LastJson: IJsonDocument;
begin
  Result := JsonParse(CapturedAt(CapturedCount - 1));
end;

function WaitForMethod(const AMethod: string; const AFrom: Integer;
  const ATimeoutMs: Integer; out AIndex: Integer): Boolean;
var
  T0: UInt64;
  I: Integer;
  Doc: IJsonDocument;
  MV: TJsonValue;
begin
  Result := False;
  AIndex := -1;
  T0 := GetTickCount64;
  repeat
    for I := AFrom to CapturedCount - 1 do
    begin
      Doc := JsonParse(CapturedAt(I));
      if Doc.HasError then
        Continue;
      MV := Doc.Root.ObjectGet('method');
      if MV.IsValid and (MV.Kind = jnkString) and
        (MV.AsStr.ToString = AMethod) then
      begin
        AIndex := I;
        Exit(True);
      end;
    end;
    SleepMs(5);
  until GetTickCount64 - T0 > UInt64(ATimeoutMs);
end;

function WaitForResult(const AId: Int64; const AFrom: Integer;
  const ATimeoutMs: Integer; out ALine: string): Boolean;
var
  T0: UInt64;
  I: Integer;
  Doc: IJsonDocument;
  IdV: TJsonValue;
begin
  Result := False;
  ALine := '';
  T0 := GetTickCount64;
  repeat
    for I := AFrom to CapturedCount - 1 do
    begin
      Doc := JsonParse(CapturedAt(I));
      if Doc.HasError then
        Continue;
      IdV := Doc.Root.ObjectGet('id');
      if IdV.IsValid and (IdV.Kind = jnkInt) and
        (IdV.AsInt = AId) and
        (Doc.Root.ObjectGet('result').IsValid or
         Doc.Root.ObjectGet('error').IsValid) then
      begin
        ALine := CapturedAt(I);
        Exit(True);
      end;
    end;
    SleepMs(5);
  until GetTickCount64 - T0 > UInt64(ATimeoutMs);
end;

{ Existing golden frames run with the inline executor (no worker thread). }
procedure TestInitializeGolden;
var
  H: TFakeHost;
  S: TAcpServer;
  Doc: IJsonDocument;
  Root, Caps: TJsonValue;
begin
  ResetCapture;
  H := TFakeHost.Create;
  S := TAcpServer.Create(H, @CaptureLine);
  try
    CheckTrue(S.HandleLine('{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1}}'),
      'initialize handled');
    CheckEqual(1, CapturedCount, 'one initialize frame');
    Doc := LastJson;
    CheckTrue(not Doc.HasError, 'initialize json');
    Root := Doc.Root;
    CheckEqual(Int64(1), Root.ObjectGet('result').ObjectGet('protocolVersion').AsInt,
      'protocol version');
    Caps := Root.ObjectGet('result').ObjectGet('agentCapabilities');
    CheckTrue(Caps.ObjectGet('loadSession').AsBool, 'loadSession capability');
    CheckTrue(Root.ObjectGet('result').ObjectGet('authMethods').IsArray,
      'authMethods array');
  finally
    S.Free;
  end;
end;

procedure TestSessionNewGolden;
var
  H: TFakeHost;
  S: TAcpServer;
  Doc: IJsonDocument;
begin
  ResetCapture;
  H := TFakeHost.Create;
  S := TAcpServer.Create(H, @CaptureLine);
  try
    S.HandleLine('{"jsonrpc":"2.0","id":2,"method":"session/new","params":{"cwd":"/tmp","mcpServers":[]}}');
    Doc := LastJson;
    CheckTrue(not Doc.HasError, 'new json');
    CheckEqual('sess-1', Doc.Root.ObjectGet('result').ObjectGet('sessionId').AsStr.ToString,
      'session id');
  finally
    S.Free;
  end;
end;

procedure TestPromptGolden;
var
  H: TFakeHost;
  S: TAcpServer;
  Doc: IJsonDocument;
begin
  ResetCapture;
  H := TFakeHost.Create;
  S := TAcpServer.Create(H, @CaptureLine);
  try
    S.HandleLine('{"jsonrpc":"2.0","id":3,"method":"session/prompt","params":' +
      '{"sessionId":"sess-1","prompt":[{"type":"text","text":"world"}]}}');
    CheckEqual(2, CapturedCount, 'update then result');
    Doc := JsonParse(CapturedAt(0));
    CheckTrue(not Doc.HasError, 'update json');
    CheckEqual('session/update', Doc.Root.ObjectGet('method').AsStr.ToString,
      'update method');
    CheckEqual('hello world',
      Doc.Root.ObjectGet('params').ObjectGet('update').ObjectGet('content').ObjectGet('text').AsStr.ToString,
      'update text');
    Doc := JsonParse(CapturedAt(1));
    CheckEqual('end_turn',
      Doc.Root.ObjectGet('result').ObjectGet('stopReason').AsStr.ToString,
      'stop reason');
  finally
    S.Free;
  end;
end;

procedure TestCancelNotification;
var
  H: TFakeHost;
  S: TAcpServer;
begin
  ResetCapture;
  H := TFakeHost.Create;
  S := TAcpServer.Create(H, @CaptureLine);
  try
    S.HandleLine('{"jsonrpc":"2.0","method":"session/cancel","params":{"sessionId":"sess-1"}}');
    CheckEqual('sess-1', H.Cancelled, 'host cancel');
    CheckEqual(0, CapturedCount, 'cancel has no response');
  finally
    S.Free;
  end;
end;

procedure TestErrorsGolden;
var
  H: TFakeHost;
  S: TAcpServer;
  Doc: IJsonDocument;
begin
  ResetCapture;
  H := TFakeHost.Create;
  S := TAcpServer.Create(H, @CaptureLine);
  try
    S.HandleLine('{not json');
    Doc := LastJson;
    CheckEqual(Int64(-32700), Doc.Root.ObjectGet('error').ObjectGet('code').AsInt,
      'parse error');
    S.HandleLine('{"jsonrpc":"2.0","id":4,"method":"no/such"}');
    Doc := LastJson;
    CheckEqual(Int64(-32601), Doc.Root.ObjectGet('error').ObjectGet('code').AsInt,
      'method not found');
    S.HandleLine('{"jsonrpc":"2.0","id":5,"method":"session/prompt",' +
      '"params":{"sessionId":"sess-1","prompt":[]}}');
    Doc := LastJson;
    CheckEqual(Int64(-32602), Doc.Root.ObjectGet('error').ObjectGet('code').AsInt,
      'missing prompt text');
  finally
    S.Free;
  end;
end;

procedure TestPermissionAllowGolden;
var
  H: TFakeHost;
  S: TAcpServer;
  Exec: IThreadPool;
  SrvExec: IAcpExecutor;
  Doc, ResDoc: IJsonDocument;
  ReqIdx, ResIdx: Integer;
  ReqLine, ResultLine, IdJson, Outcome: string;
  Params, Opts: TJsonValue;
begin
  ResetCapture;
  Exec := ThreadPool(1);
  H := TFakeHost.Create;
  SrvExec := TPoolExecutor.Create(Exec);
  S := TAcpServer.Create(H, @CaptureLine, SrvExec);
  try
    CheckTrue(S.HandleLine('{"jsonrpc":"2.0","id":10,"method":"session/prompt","params":' +
      '{"sessionId":"sess-1","prompt":[{"type":"text","text":"ask allow"}]}}'),
      'prompt accepted');
    CheckTrue(WaitForMethod('session/request_permission', 0, 5000, ReqIdx),
      'permission request emitted');
    ReqLine := CapturedAt(ReqIdx);
    Doc := JsonParse(ReqLine);
    IdJson := Doc.Root.ObjectGet('id').RawSlice.ToString;
    Params := Doc.Root.ObjectGet('params');
    CheckEqual('sess-1', Params.ObjectGet('sessionId').AsStr.ToString,
      'permission session id');
    CheckEqual('pending',
      Params.ObjectGet('toolCall').ObjectGet('status').AsStr.ToString,
      'tool call pending');
    CheckEqual('edit',
      Params.ObjectGet('toolCall').ObjectGet('kind').AsStr.ToString,
      'tool kind edit');
    Opts := Params.ObjectGet('options');
    CheckTrue(Opts.IsArray and (Opts.ArrayLen = 3), 'three options');
    CheckEqual('allow_once',
      Opts.ArrayGet(0).ObjectGet('optionId').AsStr.ToString, 'option id');
    CheckTrue(S.HandleLine('{"jsonrpc":"2.0","id":' + IdJson +
      ',"result":{"outcome":{"outcome":"selected","optionId":"allow_once"}}}'),
      'response accepted');
    CheckTrue(WaitForResult(10, ReqIdx + 1, 5000, ResultLine),
      'prompt result emitted');
    ResDoc := JsonParse(ResultLine);
    CheckEqual('end_turn',
      ResDoc.Root.ObjectGet('result').ObjectGet('stopReason').AsStr.ToString,
      'stop reason');
    Outcome := '';
    ResIdx := ReqIdx + 1;
    while ResIdx < CapturedCount do
    begin
      Doc := JsonParse(CapturedAt(ResIdx));
      if not Doc.HasError and Doc.Root.ObjectGet('method').IsValid and
        (Doc.Root.ObjectGet('method').AsStr.ToString = 'session/update') then
        Outcome := Doc.Root.ObjectGet('params').ObjectGet('update').
          ObjectGet('content').ObjectGet('text').AsStr.ToString;
      Inc(ResIdx);
    end;
    CheckTrue(Pos('approved', Outcome) > 0, 'approved text streamed');
  finally
    S.Free;
    Exec.Shutdown;
  end;
end;

procedure TestPermissionRejectGolden;
var
  H: TFakeHost;
  S: TAcpServer;
  Exec: IThreadPool;
  SrvExec: IAcpExecutor;
  ReqIdx: Integer;
  Doc: IJsonDocument;
  IdJson, ResultLine: string;
begin
  ResetCapture;
  Exec := ThreadPool(1);
  H := TFakeHost.Create;
  SrvExec := TPoolExecutor.Create(Exec);
  S := TAcpServer.Create(H, @CaptureLine, SrvExec);
  try
    S.HandleLine('{"jsonrpc":"2.0","id":11,"method":"session/prompt","params":' +
      '{"sessionId":"sess-1","prompt":[{"type":"text","text":"ask reject"}]}}');
    CheckTrue(WaitForMethod('session/request_permission', 0, 5000, ReqIdx),
      'permission request emitted');
    Doc := JsonParse(CapturedAt(ReqIdx));
    IdJson := Doc.Root.ObjectGet('id').RawSlice.ToString;
    S.HandleLine('{"jsonrpc":"2.0","id":' + IdJson +
      ',"result":{"outcome":{"outcome":"selected","optionId":"reject_once"}}}');
    CheckTrue(WaitForResult(11, ReqIdx + 1, 5000, ResultLine),
      'rejected prompt completed');
    Doc := JsonParse(ResultLine);
    CheckEqual('end_turn',
      Doc.Root.ObjectGet('result').ObjectGet('stopReason').AsStr.ToString,
      'stop reason after rejection');
    CheckFalse(Pos('approved', CapturedAt(ReqIdx + 1)) > 0,
      'no approval update after rejection');
  finally
    S.Free;
    Exec.Shutdown;
  end;
end;

procedure TestPermissionTimeout;
var
  H: TFakeHost;
  S: TAcpServer;
  Exec: IThreadPool;
  SrvExec: IAcpExecutor;
  ReqIdx: Integer;
  Doc: IJsonDocument;
  ResultLine: string;
begin
  ResetCapture;
  Exec := ThreadPool(1);
  H := TFakeHost.Create;
  SrvExec := TPoolExecutor.Create(Exec);
  S := TAcpServer.Create(H, @CaptureLine, SrvExec);
  try
    S.PermissionTimeoutMs := 150;
    S.HandleLine('{"jsonrpc":"2.0","id":12,"method":"session/prompt","params":' +
      '{"sessionId":"sess-1","prompt":[{"type":"text","text":"ask timeout"}]}}');
    CheckTrue(WaitForMethod('session/request_permission', 0, 5000, ReqIdx),
      'permission request emitted');
    CheckTrue(WaitForResult(12, ReqIdx + 1, 5000, ResultLine),
      'timeout completes prompt');
    Doc := JsonParse(ResultLine);
    CheckTrue(Doc.Root.ObjectGet('error').IsValid, 'timeout is an error');
    CheckEqual(Int64(-32603), Doc.Root.ObjectGet('error').ObjectGet('code').AsInt,
      'host failure code');
    CheckTrue(Pos('timed out',
      Doc.Root.ObjectGet('error').ObjectGet('message').AsStr.ToString) > 0,
      'timeout message');
  finally
    S.Free;
    Exec.Shutdown;
  end;
end;

procedure TestCancelDuringPermission;
var
  H: TFakeHost;
  S: TAcpServer;
  Exec: IThreadPool;
  SrvExec: IAcpExecutor;
  ReqIdx: Integer;
  Doc: IJsonDocument;
  ResultLine: string;
begin
  ResetCapture;
  Exec := ThreadPool(1);
  H := TFakeHost.Create;
  SrvExec := TPoolExecutor.Create(Exec);
  S := TAcpServer.Create(H, @CaptureLine, SrvExec);
  try
    S.PermissionTimeoutMs := 30000;
    S.HandleLine('{"jsonrpc":"2.0","id":13,"method":"session/prompt","params":' +
      '{"sessionId":"sess-1","prompt":[{"type":"text","text":"ask cancel"}]}}');
    CheckTrue(WaitForMethod('session/request_permission', 0, 5000, ReqIdx),
      'permission request emitted');
    S.HandleLine('{"jsonrpc":"2.0","method":"session/cancel","params":{"sessionId":"sess-1"}}');
    CheckTrue(WaitForResult(13, ReqIdx + 1, 5000, ResultLine),
      'cancel resolves prompt');
    Doc := JsonParse(ResultLine);
    CheckEqual('cancelled',
      Doc.Root.ObjectGet('result').ObjectGet('stopReason').AsStr.ToString,
      'cancelled stop reason');
  finally
    S.Free;
    Exec.Shutdown;
  end;
end;

{ Regression: cancelling an idle/other session must not resolve the active
  session's pending permission. }
procedure TestCancelOtherSessionPermission;
var
  H: TFakeHost;
  S: TAcpServer;
  Exec: IThreadPool;
  SrvExec: IAcpExecutor;
  ReqIdx, I: Integer;
  Doc: IJsonDocument;
  IdJson, ResultLine, Texts: string;
begin
  ResetCapture;
  Exec := ThreadPool(1);
  H := TFakeHost.Create;
  H.NewSession('.', IdJson, Texts); { consume sess-1 as the active thread }
  SrvExec := TPoolExecutor.Create(Exec);
  S := TAcpServer.Create(H, @CaptureLine, SrvExec);
  try
    S.PermissionTimeoutMs := 30000;
    S.HandleLine('{"jsonrpc":"2.0","id":20,"method":"session/prompt","params":' +
      '{"sessionId":"sess-1","prompt":[{"type":"text","text":"ask allow"}]}}');
    CheckTrue(WaitForMethod('session/request_permission', 0, 5000, ReqIdx),
      'permission request emitted');
    Doc := JsonParse(CapturedAt(ReqIdx));
    IdJson := Doc.Root.ObjectGet('id').RawSlice.ToString;
    { Cancel a different, idle session while sess-1 waits for permission. }
    S.HandleLine('{"jsonrpc":"2.0","method":"session/cancel",' +
      '"params":{"sessionId":"sess-2"}}');
    CheckEqual('sess-2', H.Cancelled, 'other session cancel reached host');
    S.HandleLine('{"jsonrpc":"2.0","id":' + IdJson +
      ',"result":{"outcome":{"outcome":"selected","optionId":"allow_once"}}}');
    CheckTrue(WaitForResult(20, ReqIdx + 1, 5000, ResultLine),
      'prompt still completes after other-session cancel');
    Doc := JsonParse(ResultLine);
    CheckEqual('end_turn',
      Doc.Root.ObjectGet('result').ObjectGet('stopReason').AsStr.ToString,
      'stop reason end_turn');
    Texts := '';
    for I := ReqIdx + 1 to CapturedCount - 1 do
    begin
      Doc := JsonParse(CapturedAt(I));
      if (not Doc.HasError) and Doc.Root.ObjectGet('method').IsValid then
        Texts := Texts + Doc.Root.ObjectGet('params').ObjectGet('update').
          ObjectGet('content').ObjectGet('text').AsStr.ToString;
    end;
    CheckTrue(Pos('approved', Texts) > 0,
      'allow_once still approved after other-session cancel');
  finally
    S.Free;
    Exec.Shutdown;
  end;
end;

procedure TestCloseSessionGolden;
var
  H: TFakeHost;
  S: TAcpServer;
  Doc: IJsonDocument;
begin
  ResetCapture;
  H := TFakeHost.Create;
  S := TAcpServer.Create(H, @CaptureLine);
  try
    S.HandleLine('{"jsonrpc":"2.0","id":30,"method":"session/close","params":{"sessionId":"sess-1"}}');
    Doc := LastJson;
    CheckTrue(Doc.Root.ObjectGet('result').IsObject, 'close returns object');
    CheckEqual('sess-1', H.Closed, 'close dispatched to host');
    S.HandleLine('{"jsonrpc":"2.0","id":31,"method":"session/close","params":{}}');
    Doc := LastJson;
    CheckEqual(Int64(-32602), Doc.Root.ObjectGet('error').ObjectGet('code').AsInt,
      'close requires session id');
    S.HandleLine('{"jsonrpc":"2.0","id":32,"method":"initialize","params":{"protocolVersion":1}}');
    Doc := LastJson;
    CheckTrue(Doc.Root.ObjectGet('result').ObjectGet('agentCapabilities').
      ObjectGet('sessionCapabilities').ObjectGet('close').IsObject,
      'close capability');
  finally
    S.Free;
  end;
end;

procedure TestClosePendingSession;
var
  H: TFakeHost;
  S: TAcpServer;
  Pool: IThreadPool;
  Executor: IAcpExecutor;
  ReqIdx: Integer;
  Doc: IJsonDocument;
  IdJson, Line: string;
begin
  ResetCapture;
  Pool := ThreadPool(1);
  Executor := TPoolExecutor.Create(Pool);
  H := TFakeHost.Create;
  S := TAcpServer.Create(H, @CaptureLine, Executor);
  try
    S.HandleLine('{"jsonrpc":"2.0","id":40,"method":"session/prompt","params":' +
      '{"sessionId":"sess-1","prompt":[{"type":"text","text":"ask allow"}]}}');
    CheckTrue(WaitForMethod('session/request_permission', 0, 5000, ReqIdx),
      'active permission barrier');
    Doc := JsonParse(CapturedAt(ReqIdx));
    IdJson := Doc.Root.ObjectGet('id').RawSlice.ToString;
    S.HandleLine('{"jsonrpc":"2.0","id":41,"method":"session/prompt","params":' +
      '{"sessionId":"sess-2","prompt":[{"type":"text","text":"queued"}]}}');
    S.HandleLine('{"jsonrpc":"2.0","id":42,"method":"session/close","params":{"sessionId":"sess-1"}}');
    Doc := LastJson;
    CheckEqual(Int64(-32000), Doc.Root.ObjectGet('error').ObjectGet('code').AsInt,
      'active session close is busy');
    S.HandleLine('{"jsonrpc":"2.0","id":43,"method":"session/close","params":{"sessionId":"sess-2"}}');
    Doc := LastJson;
    CheckEqual(Int64(-32000), Doc.Root.ObjectGet('error').ObjectGet('code').AsInt,
      'queued session close is busy');
    CheckEqual('', H.Closed, 'busy sessions never detached');
    S.HandleLine('{"jsonrpc":"2.0","id":' + IdJson +
      ',"result":{"outcome":{"outcome":"selected","optionId":"allow_once"}}}');
    CheckTrue(WaitForResult(40, ReqIdx + 1, 5000, Line), 'active completes');
    CheckTrue(WaitForResult(41, ReqIdx + 1, 5000, Line), 'queued completes');
    CheckTrue(S.WaitIdle(5000), 'all jobs settled');
    S.HandleLine('{"jsonrpc":"2.0","id":44,"method":"session/close","params":{"sessionId":"sess-2"}}');
    Doc := LastJson;
    CheckTrue(Doc.Root.ObjectGet('result').IsObject, 'settled session closes');
    CheckEqual('sess-2', H.Closed, 'only settled session detached');
  finally
    S.HandleLine('{"jsonrpc":"2.0","method":"session/cancel","params":{"sessionId":"sess-1"}}');
    Pool.Shutdown;
    S.Free;
  end;
end;

procedure TestDrainRetainsActiveAndSkipsQueued;
var
  H: TFakeHost;
  S: TAcpServer;
  Pool, Runner: IThreadPool;
  Executor: IAcpExecutor;
  Doc: IJsonDocument;
  Line: string;
begin
  ResetCapture;
  GDrainDone := Event(True);
  GDrainWarning := Event(True);
  Pool := ThreadPool(1);
  Runner := ThreadPool(1);
  Executor := TPoolExecutor.Create(Pool);
  H := TFakeHost.Create;
  S := TAcpServer.Create(H, @CaptureLine, Executor);
  try
    S.HandleLine('{"jsonrpc":"2.0","id":50,"method":"session/prompt","params":' +
      '{"sessionId":"sess-1","prompt":[{"type":"text","text":"hold after cancel"}]}}');
    CheckTrue(H.HoldEntered.WaitTimeout(5000000000), 'slow host entered');
    S.HandleLine('{"jsonrpc":"2.0","id":51,"method":"session/prompt","params":' +
      '{"sessionId":"sess-2","prompt":[{"type":"text","text":"queued"}]}}');
    Runner.Submit(procedure
      begin
        S.Drain(0, 0, @CaptureDrainWarning);
        GDrainDone.SetEvent;
      end);
    CheckTrue(GDrainWarning.WaitTimeout(5000000000), 'slow drain diagnosed');
    CheckFalse(GDrainDone.WaitTimeout(50000000), 'owner retained beyond diagnostic deadline');
    S.HandleLine('{"jsonrpc":"2.0","id":52,"method":"session/prompt","params":' +
      '{"sessionId":"sess-2","prompt":[{"type":"text","text":"late"}]}}');
    Doc := LastJson;
    CheckEqual(Int64(-32000), Doc.Root.ObjectGet('error').ObjectGet('code').AsInt,
      'shutdown rejects new prompt admission');
    H.HoldRelease.SetEvent;
    CheckTrue(GDrainDone.WaitTimeout(5000000000), 'drain joins slow host');
    CheckEqual(1, H.PromptCalls, 'queued turn never reaches host');
    CheckTrue(H.PostStopAskRejected, 'shutdown rejects late permission wait');
    CheckTrue(WaitForResult(50, 0, 5000, Line), 'active response written');
    Doc := JsonParse(Line);
    CheckEqual('cancelled', Doc.Root.ObjectGet('result').ObjectGet('stopReason').AsStr.ToString,
      'active shutdown result');
    CheckTrue(WaitForResult(51, 0, 5000, Line), 'queued response written');
    Doc := JsonParse(Line);
    CheckEqual('cancelled', Doc.Root.ObjectGet('result').ObjectGet('stopReason').AsStr.ToString,
      'queued shutdown result');
    S.Drain(0, 0, @CaptureDrainWarning);
    CheckTrue(S.WaitIdle(0), 'drain is idempotent');
  finally
    H.HoldRelease.SetEvent;
    Runner.Shutdown;
    Pool.Shutdown;
    S.Free;
  end;
end;

procedure TestDrainWaitsForResponseWrite;
var
  H: TFakeHost;
  S: TAcpServer;
  Pool, Runner: IThreadPool;
  Executor: IAcpExecutor;
begin
  ResetCapture;
  GDrainDone := Event(True);
  GDrainWarning := Event(True);
  GWriteEntered := Event(True);
  GWriteRelease := Event(True);
  GBlockedWriteId := 60;
  Pool := ThreadPool(1);
  Runner := ThreadPool(1);
  Executor := TPoolExecutor.Create(Pool);
  H := TFakeHost.Create;
  S := TAcpServer.Create(H, @CaptureLine, Executor);
  try
    S.HandleLine('{"jsonrpc":"2.0","id":60,"method":"session/prompt","params":' +
      '{"sessionId":"sess-1","prompt":[{"type":"text","text":"reply"}]}}');
    CheckTrue(GWriteEntered.WaitTimeout(5000000000), 'response write barrier');
    Runner.Submit(procedure
      begin
        S.Drain(0, 0, @CaptureDrainWarning);
        GDrainDone.SetEvent;
      end);
    CheckTrue(GDrainWarning.WaitTimeout(5000000000), 'blocked write diagnosed');
    CheckFalse(GDrainDone.WaitTimeout(50000000), 'drain includes response write lifetime');
    CheckFalse(S.WaitIdle(0), 'blocked response remains active');
    GWriteRelease.SetEvent;
    CheckTrue(GDrainDone.WaitTimeout(5000000000), 'writer joined');
    CheckTrue(S.WaitIdle(0), 'response completely drained');
  finally
    GWriteRelease.SetEvent;
    Runner.Shutdown;
    Pool.Shutdown;
    S.Free;
    GBlockedWriteId := 0;
  end;
end;

begin
  GCaptureMu := Mutex;
  T := TTestSuite.Create('code888.acp.protocol');
  T.Test('initialize golden', @TestInitializeGolden);
  T.Test('EOF drain retains active and skips queued', @TestDrainRetainsActiveAndSkipsQueued);
  T.Test('EOF drain waits for response write', @TestDrainWaitsForResponseWrite);
  T.Test('session close golden', @TestCloseSessionGolden);
  T.Test('session close active and queued guard', @TestClosePendingSession);
  T.Test('session/new golden', @TestSessionNewGolden);
  T.Test('prompt golden', @TestPromptGolden);
  T.Test('cancel notification', @TestCancelNotification);
  T.Test('errors golden', @TestErrorsGolden);
  T.Test('permission allow golden', @TestPermissionAllowGolden);
  T.Test('permission reject', @TestPermissionRejectGolden);
  T.Test('permission timeout', @TestPermissionTimeout);
  T.Test('cancel during permission', @TestCancelDuringPermission);
  T.Test('cancel other session keeps permission', @TestCancelOtherSessionPermission);
  if not T.Run then
    Halt(1);
end.
