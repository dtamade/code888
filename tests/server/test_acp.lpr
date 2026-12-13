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
  nextpas.core.exception,
  nextpas.core.os.env,
  nextpas.core.json,
  nextpas.core.json.value,
  nextpas.core.json.types,
  nextpas.core.text.conv,
  nextpas.core.mem.allocator.base,
  nextpas.core.mem.allocator.bounded,
  nextpas.core.mem.default,
  code888.protocol.types,
  code888.protocol.filechanges,
  code888.acp.toolresult,
  code888.acp.replay,
  code888.session,
  test_daemon_fixture,
  code888.acp.host,
  code888.acp.protocol;

var
  T: TTestSuite;

type
  TFakeHost = class(TInterfacedObject, IAcpHost)
  private
    FCancelled: string;
    FClosed, FDeleted: string;
    FBroker: IAcpPermissionBroker;
    FUpdateSink: TAcpUpdateProc;
    FCancelEvent: IEvent;
    FActivePromptId: string;
    FNextSession: Integer;
    FHoldEntered, FHoldRelease: IEvent;
    FPromptCalls, FLoadCalls: Integer;
    FPostStopAskRejected: Boolean;
  public
    constructor Create;
    function NewSession(const ACwd: string; out AId, AErr: string): Boolean;
    function LoadSession(const AId, ACwd: string; AReplayHistory: Boolean;
      const AControl: IAcpRequestControl; out AErr: string): Boolean;
    function Prompt(const AId, AText: string; const AEmit: TAcpUpdateSink;
      const ACancel: IEvent; out AStopReason, AErr: string): Boolean;
    procedure Cancel(const AId: string);
    function DeleteSession(const AId: string; out AErr: string): TAcpDeleteStatus;
    function CloseSession(const AId: string; out AErr: string): Boolean;
    procedure SetPermissionBroker(const ABroker: IAcpPermissionBroker);
    procedure SetUpdateSink(const ASink: TAcpUpdateProc);
    property HoldEntered: IEvent read FHoldEntered;
    property HoldRelease: IEvent read FHoldRelease;
    property PromptCalls: Integer read FPromptCalls;
    property LoadCalls: Integer read FLoadCalls;
    property PostStopAskRejected: Boolean read FPostStopAskRejected;
    property Cancelled: string read FCancelled;
    property Deleted: string read FDeleted;
    property Closed: string read FClosed;
    property CancelEvent: IEvent read FCancelEvent;
  end;

  TManualExecutor = class(TInterfacedObject, IAcpExecutor)
  private
    FJobs: array of TAcpJobProc;
  public
    procedure Submit(const AJob: TAcpJobProc);
    procedure RunNext;
    function PendingCount: Integer;
  end;

  TRejectExecutor = class(TInterfacedObject, IAcpExecutor)
  public
    procedure Submit(const AJob: TAcpJobProc);
  end;

  TReplayCancelSink = class
  public
    Control: IAcpRequestControl;
    Count: Integer;
    FailWrite: Boolean;
    procedure Emit(const ASessionId, AUpdateJson: string);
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
  GBlockedWriteId, GFailWriteId: Integer;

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
  if (GFailWriteId <> 0) and
    (Pos('"id":' + IntToStr(GFailWriteId) + ',', ALine) > 0) then
    raise ECore.Create('ACP test writer failure');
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
  FUpdateSink := ASink;
end;

function TFakeHost.NewSession(const ACwd: string; out AId, AErr: string): Boolean;
begin
  AErr := '';
  AId := 'sess-' + IntToStr(FNextSession);
  Inc(FNextSession);
  Result := True;
end;

function TFakeHost.LoadSession(const AId, ACwd: string; AReplayHistory: Boolean;
  const AControl: IAcpRequestControl; out AErr: string): Boolean;
begin
  AErr := '';
  Inc(FLoadCalls);
  if ACwd = 'throw' then raise ECore.Create('load fixture failure');
  if ACwd = 'hold load' then
  begin
    FHoldEntered.SetEvent;
    FHoldRelease.Wait;
  end;
  if AControl.CancellationEvent.IsSet then Exit(False);
  Result := (AId = 'sess-1') or (AId = 'sess-2');
  if not Result then
    AErr := 'unknown session: ' + AId;
  if Result and AReplayHistory and Assigned(FUpdateSink) then
  begin
    FUpdateSink(AId, '{"sessionUpdate":"user_message_chunk","messageId":"u1",' +
      '"content":{"type":"text","text":"hello"}}');
    FUpdateSink(AId, '{"sessionUpdate":"agent_message_chunk","messageId":"a1",' +
      '"content":{"type":"text","text":"answer"}}');
  end;
  if Result then Result := AControl.TryComplete;
end;

function TFakeHost.Prompt(const AId, AText: string; const AEmit: TAcpUpdateSink;
  const ACancel: IEvent; out AStopReason, AErr: string): Boolean;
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

function TFakeHost.DeleteSession(const AId: string; out AErr: string): TAcpDeleteStatus;
begin
  FDeleted := AId;
  AErr := 'delete fixture failure';
  if AId = 'invalid' then Exit(adsInvalid);
  if AId = 'busy' then Exit(adsBusy);
  if AId = 'failed' then Exit(adsFailed);
  AErr := '';
  Result := adsDeleted;
end;

function TFakeHost.CloseSession(const AId: string; out AErr: string): Boolean;
begin
  FClosed := AId;
  AErr := '';
  Result := True;
end;

procedure TManualExecutor.Submit(const AJob: TAcpJobProc);
begin
  SetLength(FJobs, Length(FJobs) + 1);
  FJobs[High(FJobs)] := AJob;
end;

procedure TManualExecutor.RunNext;
var Job: TAcpJobProc; I: Integer;
begin
  CheckTrue(Length(FJobs) > 0, 'a submitted job exists');
  Job := FJobs[0];
  for I := 0 to High(FJobs) - 1 do FJobs[I] := FJobs[I + 1];
  SetLength(FJobs, Length(FJobs) - 1);
  Job();
end;

function TManualExecutor.PendingCount: Integer;
begin
  Result := Length(FJobs);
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

procedure TestReplayMessageOrder;
var M: array of TMessage; U: TAcpReplayUpdateArray; Err: string;
  R: TToolResult; D: IJsonDocument;
begin
  SetLength(M, 5);
  M[0] := MakeMessage('s', mrSystem, [MakeTextPart('private system instructions')]);
  M[1] := MakeMessage('u', mrUser, [MakeTextPart('hello'), MakeImagePart('secret-ref')]);
  M[2] := MakeMessage('a', mrAssistant, [MakeThinkingPart('plan'),
    MakeTextPart('partial'), MakeToolUsePart(MakeToolCall('c', 'WriteFile', '{}', tsCompleted))]);
  M[2].Cancelled := True;
  R := MakeToolResultError('c', esExecuting, 'denied');
  M[3] := MakeMessage('t', mrTool, [MakeToolResultPart(R)]);
  M[4] := MakeMessage('a2', mrAssistant, [MakeTextPart('complete')]);
  CheckTrue(AcpReplayMessages(M, '/work', U, Err), Err);
  CheckEqual(7, Length(U), 'message/part order excludes system');
  CheckEqual('user_message_chunk', JsonParse(U[0]).Root.ObjectGet('sessionUpdate').AsStr.ToString, 'user chunk');
  CheckEqual('user_message_chunk', JsonParse(U[1]).Root.ObjectGet('sessionUpdate').AsStr.ToString, 'image notice preserves user role');
  CheckEqual(0, Pos('secret-ref', U[1]), 'image reference not exposed');
  CheckEqual('agent_thought_chunk', JsonParse(U[2]).Root.ObjectGet('sessionUpdate').AsStr.ToString, 'thinking chunk');
  CheckEqual('a', JsonParse(U[2]).Root.ObjectGet('messageId').AsStr.ToString, 'stable message identity');
  CheckTrue(JsonParse(U[3]).Root.ObjectGet('_meta').ObjectGet('code888.cancelled').AsBool, 'partial keeps cancellation');
  CheckEqual('tool_call', JsonParse(U[4]).Root.ObjectGet('sessionUpdate').AsStr.ToString, 'call before result');
  CheckEqual('c', JsonParse(U[4]).Root.ObjectGet('toolCallId').AsStr.ToString, 'owned call id');
  CheckEqual('failed', JsonParse(U[5]).Root.ObjectGet('status').AsStr.ToString, 'historical failure');
  D := JsonParse(U[6]);
  CheckFalse(D.Root.ObjectHas('_meta'), 'completed message has no cancelled marker');
  CheckTrue(M[2].Cancelled, 'source snapshot remains unchanged');
end;

procedure TestReplayEmptyAndInvalid;
var M: array of TMessage; U: TAcpReplayUpdateArray; Err: string;
begin
  M := nil;
  CheckTrue(AcpReplayMessages(M, '/work', U, Err), 'empty history valid');
  CheckEqual(0, Length(U), 'empty history zero updates');
  SetLength(M, 2);
  M[0] := MakeMessage('u', mrUser, [MakeTextPart('valid first')]);
  M[1] := MakeMessage('bad', mrAssistant,
    [MakeToolUsePart(MakeToolCall('c', 'WriteFile', '{broken', tsCompleted))]);
  CheckFalse(AcpReplayMessages(M, '/work', U, Err), 'invalid owned input rejected');
  CheckEqual(0, Length(U), 'invalid later part exposes no partial replay');
  CheckTrue(Err <> '', 'failure explains invalid content');
end;

procedure TestReplayBudget;
var M: array of TMessage; U: TAcpReplayUpdateArray; Err: string; I, Overhead: Integer;
begin
  SetLength(M, 1);
  M[0] := MakeMessage('u', mrUser, []);
  SetLength(M[0].Parts, 4096);
  for I := 0 to High(M[0].Parts) do M[0].Parts[I] := MakeTextPart('');
  CheckTrue(AcpReplayMessages(M, '/work', U, Err), 'exact update count accepted');
  CheckEqual(4096, Length(U), 'exact count preserved');
  SetLength(M[0].Parts, 4097);
  M[0].Parts[4096] := MakeTextPart('overflow');
  CheckFalse(AcpReplayMessages(M, '/work', U, Err), 'update count limit');
  CheckEqual(0, Length(U), 'count rejection clears whole replay');
  M[0] := MakeMessage('u', mrUser, [MakeTextPart(StringOfChar('x', kAcpReplayMaxBytes))]);
  CheckFalse(AcpReplayMessages(M, '/work', U, Err), 'encoded byte limit includes framing');
  CheckEqual(0, Length(U), 'byte rejection clears whole replay');
  Overhead := Length(AcpMessageChunkUpdate('user_message_chunk', '', 'u'));
  M[0] := MakeMessage('u', mrUser,
    [MakeTextPart(StringOfChar('x', kAcpReplayMaxBytes - Overhead))]);
  CheckTrue(AcpReplayMessages(M, '/work', U, Err), 'exact encoded byte limit accepted: ' + Err);
  CheckEqual(kAcpReplayMaxBytes, Length(U[0]), 'encoded limit measured exactly');
  M[0].Parts[0].Text := M[0].Parts[0].Text + 'x';
  CheckFalse(AcpReplayMessages(M, '/work', U, Err), 'one byte over encoded limit');
  CheckEqual(0, Length(U), 'encoded overflow atomically clears replay');
  M[0] := MakeMessage(StringOfChar('i', kAcpReplayMaxBytes + 1), mrUser, []);
  CheckFalse(AcpReplayMessages(M, '/work', U, Err),
    'message identity bytes count toward the source limit even without parts');
  CheckEqual(0, Length(U), 'identity-byte rejection exposes no updates');
  CheckTrue(Pos('source byte limit', Err) > 0,
    'identity-byte rejection reports the source budget');
end;

procedure TestReplayHistoryPages;
const
  MessageTotal = 2105;
var
  Home, Root, WKey, Err: string;
  Sess: TSession;
  Reader: TSessionHistoryReader;
  Msg: TMessage;
  Updates: TAcpReplayUpdateArray;
  Doc: IJsonDocument;
  I, N: Integer;
begin
  Home := TestTempHome('acp-history-pages');
  Root := '/ws/acp-history-pages';
  WKey := EncodeWorkspaceKey(Root);
  Sess := TSession.Create('r34historypages', Root);
  try
    Sess.EnablePersist(Home, WKey);
    for I := 1 to MessageTotal do
    begin
      if I = kSessionHistoryMaxPageMessages then
      begin
        Sess.RecordMessage(MakeMessage('r34-page-use', mrAssistant,
          [MakeToolUsePart(MakeToolCall('r34-page-call', 'ReadFile',
            '{"path":"README.md"}', tsCompleted))]), 'r34-test');
        Sess.RecordMessage(MakeMessage('r34-page-result', mrTool,
          [MakeToolResultPart(MakeToolResultOkText('r34-page-call',
            'page-boundary-result'))]), 'r34-test');
      end;
      Msg := MakeTextMessage('history-' + IntToStr(I), mrUser,
        'message-' + IntToStr(I));
      Sess.RecordMessage(Msg, 'r34-test');
    end;
    Sess.FlushPersist;
  finally
    Sess.Free;
  end;

  Reader := OpenSessionHistoryReader(Home, WKey, 'r34historypages', Err);
  CheckTrue(Reader <> nil, 'long history reader opens: ' + Err);
  try
    CheckTrue(AcpReplayHistoryReader(Reader, Root, Updates, Err),
      'long transcript replays across pages: ' + Err);
    CheckEqual(MessageTotal + 2, Length(Updates),
      'all messages beyond the retained window are projected');
    CheckTrue(Length(Updates) > kSessionHistoryMaxPageMessages,
      'replay exceeds one bounded page');
    if Length(Updates) = MessageTotal + 2 then
      for I := 0 to MessageTotal - 1 do
      begin
        N := I;
        if I >= kSessionHistoryMaxPageMessages - 1 then Inc(N, 2);
        Doc := JsonParse(Updates[N]);
        CheckEqual('history-' + IntToStr(I + 1),
          Doc.Root.ObjectGet('messageId').AsStr.ToString,
          'message identity remains continuous across page boundaries');
        CheckEqual('message-' + IntToStr(I + 1),
          Doc.Root.ObjectGet('content').ObjectGet('text').AsStr.ToString,
          'message text remains ordered across page boundaries');
      end;
    Doc := JsonParse(Updates[kSessionHistoryMaxPageMessages - 1]);
    CheckEqual('tool_call', Doc.Root.ObjectGet('sessionUpdate').AsStr.ToString,
      'last message of first page preserves tool call');
    CheckEqual('r34-page-call', Doc.Root.ObjectGet('toolCallId').AsStr.ToString,
      'tool call has committed identity');
    Doc := JsonParse(Updates[kSessionHistoryMaxPageMessages]);
    CheckEqual('tool_call_update', Doc.Root.ObjectGet('sessionUpdate').AsStr.ToString,
      'first message of next page preserves tool result');
    CheckEqual('r34-page-call', Doc.Root.ObjectGet('toolCallId').AsStr.ToString,
      'cross-page tool result remains associated');
    CheckEqual('completed', Doc.Root.ObjectGet('status').AsStr.ToString,
      'cross-page tool result preserves completion');
  finally
    Reader.Free;
    TestTempRelease(Home);
  end;
end;

procedure TestReplayHistorySourceBudgetAcrossPages;
var
  Home, Root, WKey, Err: string;
  Sess: TSession;
  Reader: TSessionHistoryReader;
  Msg: TMessage;
  Updates: TAcpReplayUpdateArray;
  I: Integer;
begin
  Home := TestTempHome('acp-history-source-budget');
  Root := '/ws/acp-history-source-budget';
  WKey := EncodeWorkspaceKey(Root);
  Sess := TSession.Create('r34sourcebudget', Root);
  try
    Sess.EnablePersist(Home, WKey);
    for I := 1 to 3 do
    begin
      Msg := MakeTextMessage('source-' + IntToStr(I), mrUser, 'text');
      Msg.Parts[0].Metadata := '{"blob":"' + StringOfChar('m',
        (kAcpReplayMaxBytes div 3) + 100) + '"}';
      Sess.RecordMessage(Msg, 'r34-test');
    end;
    Sess.FlushPersist;
  finally
    Sess.Free;
  end;

  Reader := OpenSessionHistoryReader(Home, WKey, 'r34sourcebudget', Err);
  CheckTrue(Reader <> nil, 'source budget history reader opens: ' + Err);
  try
    CheckFalse(AcpReplayHistoryReader(Reader, Root, Updates, Err),
      'source field limit applies cumulatively across reader pages');
    CheckEqual(0, Length(Updates), 'source budget failure returns no partial replay');
    CheckTrue(Pos('source byte limit', Err) > 0,
      'source budget failure is distinguished');
  finally
    Reader.Free;
    TestTempRelease(Home);
  end;
end;

procedure TestReplayHistoryEncodedBudgetAcrossPages;
var
  Home, Root, WKey, Err: string;
  Sess: TSession;
  Reader: TSessionHistoryReader;
  Msg: TMessage;
  Updates: TAcpReplayUpdateArray;
  I: Integer;
begin
  Home := TestTempHome('acp-history-encoded-budget');
  Root := '/ws/acp-history-encoded-budget';
  WKey := EncodeWorkspaceKey(Root);
  Sess := TSession.Create('r34encodedbudget', Root);
  try
    Sess.EnablePersist(Home, WKey);
    for I := 1 to 2 do
    begin
      Msg := MakeTextMessage('encoded-' + IntToStr(I), mrUser,
        StringOfChar('"', 1100000));
      Sess.RecordMessage(Msg, 'r34-test');
    end;
    Sess.FlushPersist;
  finally
    Sess.Free;
  end;

  Reader := OpenSessionHistoryReader(Home, WKey, 'r34encodedbudget', Err);
  CheckTrue(Reader <> nil, 'encoded budget history reader opens: ' + Err);
  try
    CheckFalse(AcpReplayHistoryReader(Reader, Root, Updates, Err),
      'encoded update limit applies cumulatively across reader pages');
    CheckEqual(0, Length(Updates), 'encoded budget failure returns no partial replay');
    CheckTrue(Pos('encoded byte limit', Err) > 0,
      'encoded budget failure is distinguished');
  finally
    Reader.Free;
    TestTempRelease(Home);
  end;
end;

procedure TestReplayHistoryUpdateBudgetAcrossPages;
const
  MaxUpdates = kAcpReplayMaxUpdates;
var
  Home, Root, WKey, Err: string;
  Sess: TSession;
  Reader: TSessionHistoryReader;
  Msg: TMessage;
  Updates: TAcpReplayUpdateArray;
  I: Integer;
begin
  Home := TestTempHome('acp-history-update-budget');
  Root := '/ws/acp-history-update-budget';
  WKey := EncodeWorkspaceKey(Root);
  Sess := TSession.Create('r34updatebudget', Root);
  try
    Sess.EnablePersist(Home, WKey);
    for I := 1 to MaxUpdates do
    begin
      Msg := MakeTextMessage('update-' + IntToStr(I), mrUser, 'x');
      Sess.RecordMessage(Msg, 'r34-test');
    end;
    Sess.FlushPersist;

    Reader := OpenSessionHistoryReader(Home, WKey, 'r34updatebudget', Err);
    CheckTrue(Reader <> nil, 'exact update budget reader opens: ' + Err);
    try
      CheckTrue(AcpReplayHistoryReader(Reader, Root, Updates, Err),
        'exact global update budget accepted across pages: ' + Err);
      CheckEqual(MaxUpdates, Length(Updates),
        'all exact-limit updates are preserved');
    finally
      Reader.Free;
    end;

    Msg := MakeTextMessage('update-overflow', mrUser, 'x');
    Sess.RecordMessage(Msg, 'r34-test');
    Sess.FlushPersist;
    Reader := OpenSessionHistoryReader(Home, WKey, 'r34updatebudget', Err);
    CheckTrue(Reader <> nil, 'overflow update budget reader opens: ' + Err);
    try
      CheckFalse(AcpReplayHistoryReader(Reader, Root, Updates, Err),
        'global update limit applies cumulatively across pages');
      CheckEqual(0, Length(Updates),
        'update budget failure returns no partial replay');
      CheckTrue(Pos('update limit', Err) > 0,
        'update budget failure is distinguished');
    finally
      Reader.Free;
    end;
  finally
    Sess.Free;
    TestTempRelease(Home);
  end;
end;

procedure TestReplayHistoryLaterPageFailure;
const
  ValidMessages = 256;
var
  Home, Root, WKey, Err: string;
  Sess: TSession;
  Reader: TSessionHistoryReader;
  Msg: TMessage;
  Updates: TAcpReplayUpdateArray;
  I: Integer;
begin
  Home := TestTempHome('acp-history-late-page');
  Root := '/ws/acp-history-late-page';
  WKey := EncodeWorkspaceKey(Root);
  Sess := TSession.Create('r34latepage', Root);
  try
    Sess.EnablePersist(Home, WKey);
    for I := 1 to ValidMessages do
    begin
      Msg := MakeTextMessage('valid-' + IntToStr(I), mrUser, 'valid');
      Sess.RecordMessage(Msg, 'r34-test');
    end;
    Sess.AppendEvent(MakeEvent('r34-bad-page', '2026-12-12T00:00:00Z',
      'r34-test', EK_MESSAGE_APPENDED,
      '{"id":"bad-page","role":"wizard","parts":[{"kind":"text","text":"bad"}]}'));
    Sess.FlushPersist;
  finally
    Sess.Free;
  end;

  Reader := OpenSessionHistoryReader(Home, WKey, 'r34latepage', Err);
  CheckTrue(Reader <> nil, 'later-page fixture reader opens: ' + Err);
  try
    CheckFalse(AcpReplayHistoryReader(Reader, Root, Updates, Err),
      'a corrupt later page rejects the complete replay');
    CheckEqual(0, Length(Updates), 'later-page failure exposes no earlier updates');
    CheckTrue(Pos('bad message payload', Err) > 0,
      'later-page failure preserves the page decode error');
  finally
    Reader.Free;
    TestTempRelease(Home);
  end;
end;

procedure TestReplayPlanEmptyAndIndivisible;
var
  Home, Root, WKey, Err: string;
  Sess: TSession;
  Reader: TSessionHistoryReader;
  Plan: TAcpHistoryReplayPlan;
  Updates: TAcpReplayUpdateArray;
begin
  Plan := nil;
  CheckFalse(AcpPrepareHistoryReplay(nil, '/ws/empty', Plan, Err), 'nil reader rejects');
  CheckTrue(Plan = nil, 'nil reader publishes no plan');
  Home := TestTempHome('acp-plan-empty');
  Root := '/ws/empty-plan';
  WKey := EncodeWorkspaceKey(Root);
  Reader := nil;
  Sess := CreatePersistedSession(Home, Root, 'r36emptyplan');
  try
    Reader := OpenSessionHistoryReader(Home, WKey, 'r36emptyplan', Err);
    CheckTrue(AcpPrepareHistoryReplay(Reader, Root, Plan, Err), 'empty preflight: ' + Err);
    CheckEqual(0, Plan.BatchCount, 'empty transcript needs no batch');
    CheckEqual(0, Plan.UpdateCount, 'empty transcript has no updates');
    CheckFalse(Plan.ReadBatch(0, Updates, Err), 'empty plan rejects batch access');
    CheckEqual(0, Length(Updates), 'invalid read returns no output');
    Plan.Free;
    Plan := nil;
    Reader.Free;
    Reader := nil;
    Sess.RecordMessage(MakeMessage(StringOfChar('i', 2200000), mrUser,
      [MakeTextPart('first'), MakeTextPart('second')]), 'r36-test');
    Sess.FlushPersist;
    Reader := OpenSessionHistoryReader(Home, WKey, 'r36emptyplan', Err);
    CheckFalse(AcpPrepareHistoryReplay(Reader, Root, Plan, Err),
      'one message cannot be split across batches');
    CheckTrue(Plan = nil, 'indivisible failure publishes no plan');
    CheckTrue(Pos('encoded byte limit', Err) > 0, 'single-message encoding cap distinguished');
  finally
    Plan.Free;
    Reader.Free;
    Sess.Free;
    TestTempRelease(Home);
  end;
end;

procedure TestReplayPlanLargeSnapshot;
var
  Home, Root, WKey, Err: string;
  Sess: TSession;
  Reader: TSessionHistoryReader;
  Plan: TAcpHistoryReplayPlan;
  Updates, Again: TAcpReplayUpdateArray;
  I, J, Seen: Integer;
  Doc: IJsonDocument;
begin
  Home := TestTempHome('acp-replay-plan-large');
  Root := '/ws/replay-plan';
  WKey := EncodeWorkspaceKey(Root);
  Reader := nil;
  Plan := nil;
  Sess := TSession.Create('r36large', Root);
  try
    Sess.EnablePersist(Home, WKey);
    for I := 1 to 4105 do
      if I = 256 then
        Sess.RecordMessage(MakeMessage('plan-use', mrAssistant,
          [MakeToolUsePart(MakeToolCall('plan-call', 'ReadFile', '{}', tsCompleted))]), 'r36-test')
      else if I = 257 then
        Sess.RecordMessage(MakeMessage('plan-result', mrTool,
          [MakeToolResultPart(MakeToolResultOkText('plan-call', 'result'))]), 'r36-test')
      else
        Sess.RecordMessage(MakeTextMessage('plan-' + IntToStr(I), mrUser,
          'text-' + IntToStr(I)), 'r36-test');
    Sess.FlushPersist;
    Reader := OpenSessionHistoryReader(Home, WKey, 'r36large', Err);
    CheckTrue(AcpPrepareHistoryReplay(Reader, Root, Plan, Err),
      'large history prepares: ' + Err);
    CheckTrue(Plan <> nil, 'successful preflight publishes a plan');
    CheckEqual(4105, Plan.UpdateCount, 'global count exceeds old limit');
    CheckTrue(Plan.BatchCount > 1, 'plan keeps bounded batches');
    CheckTrue(Plan.ReadBatch(0, Updates, Err), 'first batch materializes');
    CheckTrue(Plan.ReadBatch(0, Again, Err), 'batch retry materializes');
    CheckEqual(Updates[0], Again[0], 'same batch is byte-identical');
    CheckFalse(Plan.ReadBatch(-1, Again, Err), 'negative batch rejects');
    CheckEqual(0, Length(Again), 'invalid batch returns no updates');
    Sess.RecordMessage(MakeTextMessage('after-snapshot', mrUser, 'new'), 'r36-test');
    Sess.FlushPersist;
    Seen := 0;
    for I := 0 to Plan.BatchCount - 1 do
    begin
      CheckTrue(Plan.ReadBatch(I, Updates, Err), 'prepared batch: ' + Err);
      for J := 0 to High(Updates) do
      begin
        Inc(Seen);
        Doc := JsonParse(Updates[J]);
        if (Seen = 256) or (Seen = 257) then
        begin
          if Seen = 256 then
            CheckEqual('tool_call', Doc.Root.ObjectGet('sessionUpdate').AsStr.ToString,
              'call at first-batch boundary')
          else
            CheckEqual('tool_call_update', Doc.Root.ObjectGet('sessionUpdate').AsStr.ToString,
              'result at second-batch boundary');
          CheckEqual('plan-call', Doc.Root.ObjectGet('toolCallId').AsStr.ToString,
            'tool identity spans replay batches');
        end
        else
          CheckEqual('plan-' + IntToStr(Seen),
            Doc.Root.ObjectGet('messageId').AsStr.ToString, 'complete ordered identity');
      end;
    end;
    CheckEqual(4105, Seen, 'reader excludes later WAL append');
  finally
    Plan.Free;
    Reader.Free;
    Sess.Free;
    TestTempRelease(Home);
  end;
end;

procedure TestReplayPlanBatchSplit;
var
  Home, Root, WKey, Err: string;
  Sess: TSession;
  Reader: TSessionHistoryReader;
  Plan: TAcpHistoryReplayPlan;
  Msg: TMessage;
  Parts: array of TPart;
  Updates: TAcpReplayUpdateArray;
  I, J, N: Integer;
  Bytes: Int64;
begin
  Home := TestTempHome('acp-replay-plan-split');
  Root := '/ws/replay-plan-split';
  WKey := EncodeWorkspaceKey(Root);
  Reader := nil;
  Plan := nil;
  Sess := TSession.Create('r36split', Root);
  try
    Sess.EnablePersist(Home, WKey);
    SetLength(Parts, 200);
    for I := 0 to High(Parts) do Parts[I] := MakeTextPart('x');
    for I := 1 to 12 do
    begin
      Msg := MakeMessage(StringOfChar('i', 2048) + IntToStr(I), mrUser, Parts);
      Sess.RecordMessage(Msg, 'r36-test');
    end;
    Sess.FlushPersist;
    Reader := OpenSessionHistoryReader(Home, WKey, 'r36split', Err);
    CheckTrue(AcpPrepareHistoryReplay(Reader, Root, Plan, Err),
      'encoding-amplified history prepares: ' + Err);
    CheckTrue(Plan.EncodedBytes > kAcpReplayMaxBytes, 'total encoding exceeds old cap');
    CheckTrue(Plan.BatchCount > 1, 'encoding expands one source page into batches');
    N := 0;
    for I := 0 to Plan.BatchCount - 1 do
    begin
      CheckTrue(Plan.ReadBatch(I, Updates, Err), 'split batch');
      CheckTrue(Length(Updates) <= kAcpReplayMaxUpdates, 'batch update cap');
      Bytes := 0;
      for J := 0 to High(Updates) do Inc(Bytes, Length(Updates[J]));
      CheckTrue(Bytes <= kAcpReplayMaxBytes, 'batch encoded cap');
      Inc(N, Length(Updates));
    end;
    CheckEqual(2400, N, 'no part drops when shrinking batches');
  finally
    Plan.Free;
    Reader.Free;
    Sess.Free;
    TestTempRelease(Home);
  end;
end;

procedure TestReplayPlanGlobalLimit;
var
  Home, Root, WKey, Err: string;
  Sess: TSession;
  Reader: TSessionHistoryReader;
  Plan: TAcpHistoryReplayPlan;
  Parts: array of TPart;
  I: Integer;
begin
  Home := TestTempHome('acp-replay-plan-limit');
  Root := '/ws/replay-plan-limit';
  WKey := EncodeWorkspaceKey(Root);
  Reader := nil;
  Plan := nil;
  Sess := TSession.Create('r36limit', Root);
  try
    Sess.EnablePersist(Home, WKey);
    SetLength(Parts, 1024);
    for I := 0 to High(Parts) do Parts[I] := MakeTextPart('x');
    for I := 1 to 64 do
      Sess.RecordMessage(MakeMessage('limit-' + IntToStr(I), mrUser, Parts), 'r36-test');
    Sess.FlushPersist;
    Reader := OpenSessionHistoryReader(Home, WKey, 'r36limit', Err);
    CheckTrue(AcpPrepareHistoryReplay(Reader, Root, Plan, Err), 'exact total cap: ' + Err);
    CheckEqual(kAcpReplayMaxTotalUpdates, Plan.UpdateCount, 'exact global cap accepted');
    Plan.Free;
    Plan := nil;
    Reader.Free;
    Reader := nil;
    Sess.RecordMessage(MakeTextMessage('over', mrUser, 'x'), 'r36-test');
    Sess.FlushPersist;
    Reader := OpenSessionHistoryReader(Home, WKey, 'r36limit', Err);
    CheckFalse(AcpPrepareHistoryReplay(Reader, Root, Plan, Err), 'global overflow rejects');
    CheckTrue(Plan = nil, 'global rejection publishes no plan');
    CheckTrue(Pos('total update limit', Err) > 0, 'global failure distinguished');
  finally
    Plan.Free;
    Reader.Free;
    Sess.Free;
    TestTempRelease(Home);
  end;
end;

procedure TestReplayPlanLateFailure;
var
  Home, Root, WKey, Err: string;
  Sess: TSession;
  Reader: TSessionHistoryReader;
  Plan: TAcpHistoryReplayPlan;
  I: Integer;
begin
  Home := TestTempHome('acp-replay-plan-late');
  Root := '/ws/replay-plan-late';
  WKey := EncodeWorkspaceKey(Root);
  Reader := nil;
  Plan := nil;
  Sess := TSession.Create('r36late', Root);
  try
    Sess.EnablePersist(Home, WKey);
    for I := 1 to 4105 do
      Sess.RecordMessage(MakeTextMessage('valid-' + IntToStr(I), mrUser, 'x'), 'r36-test');
    Sess.AppendEvent(MakeEvent('bad-late', '2026-12-12T00:00:00Z', 'r36-test',
      EK_MESSAGE_APPENDED, '{"id":"bad","role":"wizard","parts":[]}'));
    Sess.FlushPersist;
    Reader := OpenSessionHistoryReader(Home, WKey, 'r36late', Err);
    CheckFalse(AcpPrepareHistoryReplay(Reader, Root, Plan, Err), 'bad later page rejects');
    CheckTrue(Plan = nil, 'no partially prepared plan');
    CheckTrue(Pos('bad message payload', Err) > 0, 'later payload failure retained');
  finally
    Plan.Free;
    Reader.Free;
    Sess.Free;
    TestTempRelease(Home);
  end;
end;

procedure TRejectExecutor.Submit(const AJob: TAcpJobProc);
begin
  raise ECore.Create('executor fixture failure');
end;

procedure TReplayCancelSink.Emit(const ASessionId, AUpdateJson: string);
begin
  Inc(Count);
  if FailWrite then raise ECore.Create('write fixture failure');
  Control.Cancel;
end;

procedure TestRequestControlArbitration;
var C: IAcpRequestControl;
begin
  C := NewAcpRequestControl;
  C.Cancel;
  CheckFalse(C.TryComplete, 'accepted cancellation wins completion');
  CheckTrue(C.CancellationEvent.IsSet, 'cancel signal retained');
  C := NewAcpRequestControl;
  CheckTrue(C.TryComplete, 'completion wins');
  C.Cancel;
  CheckFalse(C.CancellationEvent.IsSet, 'late cancel preserves completed request');
end;

procedure TestLoadTypedCancellation;
var H: TFakeHost; S: TAcpServer; M: TManualExecutor; E: IAcpExecutor;
  D: IJsonDocument;
begin
  ResetCapture;
  H := TFakeHost.Create;
  M := TManualExecutor.Create;
  E := M;
  S := TAcpServer.Create(H, @CaptureLine, E);
  try
    S.HandleLine('{"id":210,"method":"session/load","params":{"sessionId":"sess-1"}}');
    S.HandleLine('{"id":"210","method":"session/resume","params":{"sessionId":"sess-2"}}');
    S.HandleLine('{"method":"$/cancel_request","params":{"requestId":"210"}}');
    M.RunNext;
    CheckTrue(LastJson.Root.ObjectGet('result').IsObject, 'numeric ID remains live');
    M.RunNext;
    D := LastJson;
    CheckEqual(Int64(-32800), D.Root.ObjectGet('error').ObjectGet('code').AsInt,
      'string ID cancelled');
    CheckEqual(1, H.LoadCalls, 'queued cancellation skips host');
    S.HandleLine('{"id":"escaped\u002dload","method":"session/load","params":{"sessionId":"sess-1"}}');
    S.HandleLine('{"method":"$/cancel_request","params":{"requestId":"escaped-load"}}');
    M.RunNext;
    CheckEqual(Int64(-32800), LastJson.Root.ObjectGet('error').ObjectGet('code').AsInt,
      'decoded string identity');
    S.HandleLine('{"method":"$/cancel_request","params":{"requestId":210}}');
    S.HandleLine('{"method":"$/cancel_request","params":{"requestId":null}}');
    S.HandleLine('{"method":"$/cancel_request","params":{"requestId":{}}}');
    S.HandleLine('{"id":211,"method":"session/load","params":{"sessionId":"sess-1"}}');
    S.HandleLine('{"method":"session/cancel","params":{"sessionId":"sess-1"}}');
    M.RunNext;
    CheckTrue(LastJson.Root.ObjectGet('result').IsObject, 'stale and session cancel leave new load live');
    CheckEqual('', H.Cancelled, 'load cancellation never reaches prompt cancel');
    CheckTrue(S.WaitIdle(0), 'all requests settled');
  finally
    while M.PendingCount > 0 do M.RunNext;
    S.Free;
  end;
end;

procedure TestLoadAdmissionAndLimit;
var H: TFakeHost; S: TAcpServer; M: TManualExecutor; E: IAcpExecutor;
  I: Integer;
const Methods: array[0..3] of string = ('session/load', 'session/resume',
  'session/close', 'session/delete');
begin
  ResetCapture;
  H := TFakeHost.Create;
  M := TManualExecutor.Create;
  E := M;
  S := TAcpServer.Create(H, @CaptureLine, E);
  try
    S.HandleLine('{"id":220,"method":"session/load","params":{"sessionId":"sess-1"}}');
    for I := 0 to High(Methods) do
    begin
      S.HandleLine('{"id":221,"method":"' + Methods[I] + '","params":{"sessionId":"sess-1"}}');
      CheckEqual(Int64(-32000), LastJson.Root.ObjectGet('error').ObjectGet('code').AsInt,
        'pending load reserves all same-session lifecycle');
    end;
    S.HandleLine('{"id":222,"method":"session/prompt","params":{"sessionId":"sess-1",' +
      '"prompt":[{"type":"text","text":"busy"}]}}');
    CheckEqual(Int64(-32000), LastJson.Root.ObjectGet('error').ObjectGet('code').AsInt,
      'pending load reserves prompt');
    S.HandleLine('{"id":220,"method":"session/resume","params":{"sessionId":"sess-2"}}');
    CheckEqual(Int64(-32600), LastJson.Root.ObjectGet('error').ObjectGet('code').AsInt,
      'duplicate pending ID rejected');
    S.HandleLine('{"id":null,"method":"session/load","params":{"sessionId":"sess-2"}}');
    CheckEqual(Int64(-32600), LastJson.Root.ObjectGet('error').ObjectGet('code').AsInt,
      'invalid request ID rejected');
    S.HandleLine('{"id":223,"method":"session/close","params":{"sessionId":"sess-2"}}');
    CheckTrue(LastJson.Root.ObjectGet('result').IsObject, 'sibling lifecycle remains responsive');
    for I := 1 to kAcpMaxPendingJobs - 1 do
      S.HandleLine('{"id":' + IntToStr(1000 + I) + ',"method":"session/resume",' +
        '"params":{"sessionId":"queued-' + IntToStr(I) + '"}}');
    CheckEqual(kAcpMaxPendingJobs, M.PendingCount, 'bounded accepted requests');
    S.HandleLine('{"id":2000,"method":"session/load","params":{"sessionId":"overflow"}}');
    CheckEqual(Int64(-32000), LastJson.Root.ObjectGet('error').ObjectGet('code').AsInt,
      'queue overflow rejected');
    CheckEqual(kAcpMaxPendingJobs, M.PendingCount, 'overflow reserves no job');
    S.CancelActive;
    while M.PendingCount > 0 do M.RunNext;
    CheckEqual(0, H.LoadCalls, 'cancelled queue never enters host');
    CheckTrue(S.WaitIdle(0), 'bounded queue fully settled');
  finally
    while M.PendingCount > 0 do M.RunNext;
    S.Free;
  end;
end;

procedure TestLoadFailuresReleaseJobs;
var H: TFakeHost; S: TAcpServer; E: IAcpExecutor;
begin
  ResetCapture;
  H := TFakeHost.Create;
  S := TAcpServer.Create(H, @CaptureLine);
  try
    S.HandleLine('{"id":230,"method":"session/load","params":{"sessionId":"sess-1","cwd":"throw"}}');
    CheckEqual(Int64(-32603), LastJson.Root.ObjectGet('error').ObjectGet('code').AsInt,
      'host exception becomes terminal error');
    CheckTrue(S.WaitIdle(0), 'exception releases job');
    S.HandleLine('{"id":231,"method":"session/load","params":{"sessionId":"sess-1"}}');
    CheckTrue(LastJson.Root.ObjectGet('result').IsObject, 'exception releases busy admission');
  finally S.Free; end;
  H := TFakeHost.Create;
  E := TRejectExecutor.Create;
  S := TAcpServer.Create(H, @CaptureLine, E);
  try
    S.HandleLine('{"id":232,"method":"session/load","params":{"sessionId":"sess-1"}}');
    CheckEqual(Int64(-32603), LastJson.Root.ObjectGet('error').ObjectGet('code').AsInt,
      'submit exception becomes terminal error');
    CheckTrue(S.WaitIdle(0), 'submit exception releases job');
    CheckEqual(0, H.LoadCalls, 'rejected executor never enters host');
  finally S.Free; end;
end;

procedure TestActiveLoadCancelAndDrain;
var H: TFakeHost; S: TAcpServer; Pool, Runner: IThreadPool;
  E: IAcpExecutor; Line: string;
begin
  ResetCapture;
  GDrainDone := Event(True);
  GDrainWarning := Event(True);
  Pool := ThreadPool(1);
  Runner := ThreadPool(1);
  E := TPoolExecutor.Create(Pool);
  H := TFakeHost.Create;
  S := TAcpServer.Create(H, @CaptureLine, E);
  try
    S.HandleLine('{"id":240,"method":"session/load","params":{"sessionId":"sess-1","cwd":"hold load"}}');
    CheckTrue(H.HoldEntered.WaitTimeout(5000000000), 'active load entered host');
    S.HandleLine('{"id":241,"method":"session/resume","params":{"sessionId":"sess-2"}}');
    S.HandleLine('{"method":"$/cancel_request","params":{"requestId":240}}');
    CheckFalse(S.WaitIdle(0), 'cancellation retains active host');
    Runner.Submit(procedure begin S.Drain(0, 0, @CaptureDrainWarning); GDrainDone.SetEvent; end);
    CheckTrue(GDrainWarning.WaitTimeout(5000000000), 'active load drain diagnosed');
    CheckFalse(GDrainDone.WaitTimeout(50000000), 'drain retains active host');
    H.HoldRelease.SetEvent;
    CheckTrue(GDrainDone.WaitTimeout(5000000000), 'load and response joined');
    CheckEqual(1, H.LoadCalls, 'EOF skips queued resume');
    CheckTrue(WaitForResult(240, 0, 5000, Line), 'active load settled');
    CheckEqual(Int64(-32800), JsonParse(Line).Root.ObjectGet('error').ObjectGet('code').AsInt,
      'active load cancellation result');
    CheckTrue(WaitForResult(241, 0, 5000, Line), 'queued resume settled');
    CheckEqual(Int64(-32800), JsonParse(Line).Root.ObjectGet('error').ObjectGet('code').AsInt,
      'queued resume cancellation result');
    CheckEqual(2, CapturedCount, 'cancel before replay emits no updates');
  finally
    H.HoldRelease.SetEvent;
    Runner.Shutdown;
    Pool.Shutdown;
    S.Free;
  end;
end;

procedure TestRequestCancelPermission;
var H: TFakeHost; S: TAcpServer; Pool: IThreadPool; E: IAcpExecutor;
  Idx: Integer; Line: string;
begin
  ResetCapture;
  Pool := ThreadPool(1);
  E := TPoolExecutor.Create(Pool);
  H := TFakeHost.Create;
  S := TAcpServer.Create(H, @CaptureLine, E);
  try
    S.HandleLine('{"id":245,"method":"session/prompt","params":' +
      '{"sessionId":"sess-1","prompt":[{"type":"text","text":"ask cancel"}]}}');
    CheckTrue(WaitForMethod('session/request_permission', 0, 5000, Idx), 'request permission barrier');
    S.HandleLine('{"id":246,"method":"session/prompt","params":' +
      '{"sessionId":"sess-1","prompt":[{"type":"text","text":"next"}]}}');
    S.HandleLine('{"method":"$/cancel_request","params":{"requestId":245}}');
    CheckTrue(WaitForResult(245, 0, 5000, Line), 'target request cancellation settles permission');
    CheckEqual('cancelled', JsonParse(Line).Root.ObjectGet('result').ObjectGet('stopReason').AsStr.ToString,
      'target prompt cancelled');
    CheckTrue(WaitForResult(246, 0, 5000, Line), 'same session sibling completes');
    CheckEqual('end_turn', JsonParse(Line).Root.ObjectGet('result').ObjectGet('stopReason').AsStr.ToString,
      'request cancel leaves queued same-session prompt live');
    CheckTrue(S.WaitIdle(5000), 'permission jobs settled');
  finally
    S.CancelActive;
    Pool.Shutdown;
    S.Free;
  end;
end;

procedure TestLoadResponseRetainsRequestId;
var H: TFakeHost; S: TAcpServer; Pool, Runner, Drainer: IThreadPool;
  E: IAcpExecutor; Submitted: IEvent;
begin
  ResetCapture;
  GWriteEntered := Event(True);
  GWriteRelease := Event(True);
  GBlockedWriteId := 250;
  Submitted := Event(True);
  GDrainDone := Event(True);
  GDrainWarning := Event(True);
  Pool := ThreadPool(1);
  Runner := ThreadPool(1);
  Drainer := ThreadPool(1);
  E := TPoolExecutor.Create(Pool);
  H := TFakeHost.Create;
  S := TAcpServer.Create(H, @CaptureLine, E);
  try
    S.HandleLine('{"id":250,"method":"session/resume","params":{"sessionId":"sess-1"}}');
    CheckTrue(GWriteEntered.WaitTimeout(5000000000), 'load response write barrier');
    Runner.Submit(procedure begin
      S.HandleLine('{"id":250,"method":"session/resume","params":{"sessionId":"sess-2"}}');
      Submitted.SetEvent;
    end);
    CheckFalse(Submitted.WaitTimeout(100000000), 'duplicate ID held through terminal write');
    CheckFalse(S.WaitIdle(0), 'write retains drain ownership');
    S.HandleLine('{"method":"$/cancel_request","params":{"requestId":250}}');
    Drainer.Submit(procedure begin S.Drain(0, 0, @CaptureDrainWarning); GDrainDone.SetEvent; end);
    CheckTrue(GDrainWarning.WaitTimeout(5000000000), 'load response drain warning');
    CheckFalse(GDrainDone.WaitTimeout(50000000), 'load drain retains blocked response');
    GWriteRelease.SetEvent;
    CheckTrue(GDrainDone.WaitTimeout(5000000000), 'load drain joins terminal write');
    CheckTrue(Submitted.WaitTimeout(5000000000), 'duplicate rejection written');
    CheckTrue(S.WaitIdle(5000), 'response jobs finished');
    CheckEqual(Int64(-32600), LastJson.Root.ObjectGet('error').ObjectGet('code').AsInt,
      'duplicate ID rejected until write completes');
    CheckEqual(1, H.LoadCalls, 'duplicate never reaches host');
  finally
    GWriteRelease.SetEvent;
    Drainer.Shutdown;
    Runner.Shutdown;
    Pool.Shutdown;
    S.Free;
    GBlockedWriteId := 0;
  end;
end;

procedure TestReplayPlanCancellation;
var Home, Err: string; Sess: TSession; Reader: TSessionHistoryReader;
  Plan: TAcpHistoryReplayPlan; Updates: TAcpReplayUpdateArray; C: IEvent;
begin
  Home := TestTempHome('r37-plan-cancel');
  Sess := CreatePersistedSession(Home, '/ws/r37-plan', 'r37plancancel');
  Reader := nil;
  Plan := nil;
  try
    Sess.RecordMessage(MakeMessage('r37m', mrUser, [MakeTextPart('cancel')]), 'r37');
    Sess.FlushPersist;
    Reader := OpenSessionHistoryReader(Home, Sess.WorkspaceKey, Sess.Id, Err);
    C := Event(True);
    C.SetEvent;
    CheckFalse(AcpPrepareHistoryReplay(Reader, Sess.Root, Plan, Err, C), 'cancelled preflight fails');
    CheckTrue(Plan = nil, 'cancelled preflight publishes no plan');
    C.Reset;
    CheckTrue(AcpPrepareHistoryReplay(Reader, Sess.Root, Plan, Err, C), 'uncancelled preflight succeeds');
    C.SetEvent;
    CheckFalse(Plan.ReadBatch(0, Updates, Err, C), 'cancelled batch fails');
    CheckEqual(0, Length(Updates), 'cancelled batch returns empty output');
    C.Reset;
    CheckTrue(Plan.ReadBatch(0, Updates, Err, C), 'same fixed batch remains retryable');
  finally
    Plan.Free;
    Reader.Free;
    Sess.Free;
    TestTempRelease(Home);
  end;
end;

procedure TestRuntimeLoadCancellationCleanup;
var Home, OldHome, OldProvider, Err, Stop: string; H: IAcpHost; Sess: TSession;
  Sink: TReplayCancelSink; C: IAcpRequestControl; Cancel: IEvent; I: Integer;
begin
  Home := TestTempHome('r37-host-cancel');
  OldHome := GetEnv('CODE888_HOME');
  OldProvider := GetEnv('CODE888_ACP_PROVIDER');
  Sink := TReplayCancelSink.Create;
  try
    SetEnv('CODE888_HOME', Home);
    SetEnv('CODE888_ACP_PROVIDER', 'fake');
    Sess := CreatePersistedSession(Home, '/ws/r37-host', 'r37hostcancel');
    try
      for I := 1 to 300 do
        Sess.RecordMessage(MakeMessage('r37-' + IntToStr(I), mrUser,
          [MakeTextPart('history')]), 'r37');
      Sess.FlushPersist;
    finally Sess.Free; end;
    H := NewAcpRuntimeHost(nil);
    H.SetUpdateSink(@Sink.Emit);
    Sink.Control := NewAcpRequestControl;
    CheckFalse(H.LoadSession('r37hostcancel', '/ws/r37-host', True, Sink.Control, Err),
      'cancel during first send exits host');
    CheckEqual(1, Sink.Count, 'only prefix before cancellation emitted');
    Cancel := Event(True);
    Cancel.SetEvent;
    CheckFalse(H.Prompt('r37hostcancel', 'unused', nil, Cancel, Stop, Err),
      'cancelled fresh load publishes no owner');
    C := NewAcpRequestControl;
    CheckTrue(H.LoadSession('r37hostcancel', '/ws/r37-host', False, C, Err),
      'cancelled fresh load releases lease for retry: ' + Err);
    Sink.Control := NewAcpRequestControl;
    Sink.Count := 0;
    CheckFalse(H.LoadSession('r37hostcancel', '/ws/r37-host', True, Sink.Control, Err),
      'existing owner replay can be cancelled');
    CheckTrue(H.Prompt('r37hostcancel', 'unused', nil, Cancel, Stop, Err),
      'existing owner preserved after replay cancellation');
    H.CloseSession('r37hostcancel', Err);
    Sink.Control := NewAcpRequestControl;
    Sink.FailWrite := True;
    try
      H.LoadSession('r37hostcancel', '/ws/r37-host', True, Sink.Control, Err);
      CheckTrue(False, 'write exception expected');
    except on E: ECore do CheckEqual('write fixture failure', E.Message, 'write failure preserved'); end;
    CheckFalse(H.Prompt('r37hostcancel', 'unused', nil, Cancel, Stop, Err),
      'failed write publishes no fresh owner');
    C := NewAcpRequestControl;
    CheckTrue(H.LoadSession('r37hostcancel', '/ws/r37-host', False, C, Err),
      'write exception releases plan/reader/runtime/session lease');
  finally
    H := nil;
    Sink.Free;
    if OldHome = '' then UnsetEnv('CODE888_HOME') else SetEnv('CODE888_HOME', OldHome);
    if OldProvider = '' then UnsetEnv('CODE888_ACP_PROVIDER') else SetEnv('CODE888_ACP_PROVIDER', OldProvider);
    TestTempRelease(Home);
  end;
end;

procedure TestLoadUsesExecutor;
var
  H: TFakeHost;
  S: TAcpServer;
  Manual: TManualExecutor;
  Executor: IAcpExecutor;
begin
  ResetCapture;
  H := TFakeHost.Create;
  Manual := TManualExecutor.Create;
  Executor := Manual;
  S := TAcpServer.Create(H, @CaptureLine, Executor);
  try
    S.HandleLine('{"jsonrpc":"2.0","id":200,"method":"session/load",' +
      '"params":{"sessionId":"sess-1","cwd":"/tmp"}}');
    CheckEqual(0, CapturedCount, 'load must yield to injected executor before touching host');
    CheckEqual(1, Manual.PendingCount, 'one load job reserved');
    CheckFalse(S.WaitIdle(0), 'queued load belongs to EOF drain');
    S.HandleLine('{"jsonrpc":"2.0","id":201,"method":"initialize",' +
      '"params":{"protocolVersion":1}}');
    CheckEqual(Int64(201), LastJson.Root.ObjectGet('id').AsInt,
      'read loop handles another request while load is pending');
    Manual.RunNext;
    CheckTrue(S.WaitIdle(100), 'load completes through response');
  finally
    while Manual.PendingCount > 0 do Manual.RunNext;
    S.Free;
  end;
end;

procedure TestLoadBusyGuard;
var H: TFakeHost; S: TAcpServer; Manual: TManualExecutor;
  Executor: IAcpExecutor; Doc: IJsonDocument;
begin
  ResetCapture;
  H := TFakeHost.Create;
  Manual := TManualExecutor.Create;
  Executor := Manual;
  S := TAcpServer.Create(H, @CaptureLine, Executor);
  try
    S.HandleLine('{"jsonrpc":"2.0","id":82,"method":"session/prompt",' +
      '"params":{"sessionId":"sess-1","prompt":[{"type":"text","text":"queued"}]}}');
    S.HandleLine('{"jsonrpc":"2.0","id":83,"method":"session/load",' +
      '"params":{"sessionId":"sess-1","cwd":"/tmp"}}');
    Doc := LastJson;
    CheckEqual(Int64(-32000), Doc.Root.ObjectGet('error').ObjectGet('code').AsInt,
      'queued session rejects load');
  finally
    Manual.RunNext;
    S.Free;
  end;
end;

procedure TestLoadReplaysButResumeSilent;
var
  H: TFakeHost;
  S: TAcpServer;
  Doc: IJsonDocument;
begin
  ResetCapture;
  H := TFakeHost.Create;
  S := TAcpServer.Create(H, @CaptureLine);
  try
    S.HandleLine('{"jsonrpc":"2.0","id":80,"method":"session/load",' +
      '"params":{"sessionId":"sess-1","cwd":"/tmp"}}');
    CheckEqual(3, CapturedCount, 'load history updates precede result');
    CheckEqual('user_message_chunk',
      JsonParse(CapturedAt(0)).Root.ObjectGet('params').ObjectGet('update').
        ObjectGet('sessionUpdate').AsStr.ToString, 'load user update');
    CheckEqual('hello',
      JsonParse(CapturedAt(0)).Root.ObjectGet('params').ObjectGet('update').
        ObjectGet('content').ObjectGet('text').AsStr.ToString, 'load user text');
    CheckEqual('agent_message_chunk',
      JsonParse(CapturedAt(1)).Root.ObjectGet('params').ObjectGet('update').
        ObjectGet('sessionUpdate').AsStr.ToString, 'load assistant update');
    Doc := JsonParse(CapturedAt(2));
    CheckTrue(Doc.Root.ObjectGet('result').IsObject, 'load result after history');

    ResetCapture;
    S.HandleLine('{"jsonrpc":"2.0","id":81,"method":"session/resume",' +
      '"params":{"sessionId":"sess-1","cwd":"/tmp"}}');
    CheckEqual(1, CapturedCount, 'resume stays silent');
    Doc := LastJson;
    CheckTrue(Doc.Root.ObjectGet('result').IsObject, 'resume result');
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
    CheckEqual('', H.Cancelled, 'idle notification has no active host turn');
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
    CheckEqual('', H.Cancelled, 'idle other session has no active host turn');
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
    S.CancelActive;
    Exec.Shutdown;
    S.Free;
  end;
end;

procedure TestDeleteSessionGolden;
var
  H: TFakeHost;
  S: TAcpServer;
  Doc: IJsonDocument;
begin
  ResetCapture;
  H := TFakeHost.Create;
  S := TAcpServer.Create(H, @CaptureLine);
  try
    S.HandleLine('{"jsonrpc":"2.0","id":50,"method":"session/delete","params":{"sessionId":"sess-1"}}');
    Doc := LastJson;
    CheckTrue(Doc.Root.ObjectGet('result').IsObject, 'delete returns object');
    CheckEqual('sess-1', H.Deleted, 'delete dispatched to host');
    S.HandleLine('{"jsonrpc":"2.0","id":51,"method":"initialize","params":{"protocolVersion":1}}');
    Doc := LastJson;
    CheckTrue(Doc.Root.ObjectGet('result').ObjectGet('agentCapabilities').
      ObjectGet('sessionCapabilities').ObjectGet('delete').IsObject,
      'delete capability');
  finally
    S.Free;
  end;
end;

procedure TestDeleteSessionErrors;
var
  H: TFakeHost;
  S: TAcpServer;
  Doc: IJsonDocument;
  I: Integer;
const
  Params: array[0..3] of string = ('{}', '{"sessionId":null}',
    '{"sessionId":42}', '{"sessionId":""}');
  Ids: array[0..2] of string = ('invalid', 'busy', 'failed');
  Codes: array[0..2] of Int64 = (-32602, -32000, -32603);
begin
  ResetCapture;
  H := TFakeHost.Create;
  S := TAcpServer.Create(H, @CaptureLine);
  try
    for I := 0 to High(Params) do
    begin
      S.HandleLine('{"jsonrpc":"2.0","id":52,"method":"session/delete","params":' + Params[I] + '}');
      Doc := LastJson;
      CheckEqual(Int64(-32602), Doc.Root.ObjectGet('error').ObjectGet('code').AsInt,
        'delete requires string session id');
      CheckEqual('', H.Deleted, 'invalid params do not reach host');
    end;
    S.HandleLine('{"jsonrpc":"2.0","method":"session/delete","params":{"sessionId":"sess-1"}}');
    CheckEqual('', H.Deleted, 'notification never deletes');
    S.HandleLine('{"jsonrpc":"2.0","id":null,"method":"session/delete","params":{"sessionId":"sess-1"}}');
    CheckEqual('', H.Deleted, 'null request id never deletes');
    for I := 0 to High(Ids) do
    begin
      S.HandleLine('{"jsonrpc":"2.0","id":53,"method":"session/delete","params":{"sessionId":"' + Ids[I] + '"}}');
      Doc := LastJson;
      CheckEqual(Codes[I], Doc.Root.ObjectGet('error').ObjectGet('code').AsInt,
        'typed host delete status maps to wire error');
      CheckEqual('delete fixture failure', Doc.Root.ObjectGet('error').ObjectGet('message').AsStr.ToString,
        'host delete diagnostic retained');
    end;
  finally
    S.Free;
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
    S.HandleLine('{"jsonrpc":"2.0","id":45,"method":"session/delete","params":{"sessionId":"sess-1"}}');
    Doc := LastJson;
    CheckEqual(Int64(-32000), Doc.Root.ObjectGet('error').ObjectGet('code').AsInt,
      'active session delete is busy');
    S.HandleLine('{"jsonrpc":"2.0","id":46,"method":"session/delete","params":{"sessionId":"sess-2"}}');
    Doc := LastJson;
    CheckEqual(Int64(-32000), Doc.Root.ObjectGet('error').ObjectGet('code').AsInt,
      'queued session delete is busy');
    CheckEqual('', H.Deleted, 'busy sessions never deleted');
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

procedure TestQueuedCancelOwnership;
var
  H: TFakeHost;
  S: TAcpServer;
  Manual: TManualExecutor;
  Executor: IAcpExecutor;
  Doc: IJsonDocument;
  I: Integer;
begin
  ResetCapture;
  H := TFakeHost.Create;
  Manual := TManualExecutor.Create;
  Executor := Manual;
  S := TAcpServer.Create(H, @CaptureLine, Executor);
  try
    for I := 70 to 71 do
      S.HandleLine('{"jsonrpc":"2.0","id":' + IntToStr(I) +
        ',"method":"session/prompt","params":{"sessionId":"sess-1",' +
        '"prompt":[{"type":"text","text":"queued"}]}}');
    S.HandleLine('{"jsonrpc":"2.0","method":"session/cancel","params":{"sessionId":"sess-1"}}');
    for I := 0 to 1 do
    begin
      Manual.RunNext;
      Doc := LastJson;
      CheckEqual('cancelled', Doc.Root.ObjectGet('result').ObjectGet('stopReason').AsStr.ToString,
        'each accepted queued job owns cancellation');
    end;
    CheckEqual(0, H.PromptCalls, 'cancelled queued work never invokes host');
    S.HandleLine('{"jsonrpc":"2.0","method":"session/cancel","params":{"sessionId":"sess-1"}}');
    S.HandleLine('{"jsonrpc":"2.0","id":72,"method":"session/prompt",' +
      '"params":{"sessionId":"sess-1","prompt":[{"type":"text","text":"fresh"}]}}');
    Manual.RunNext;
    Doc := LastJson;
    CheckEqual('end_turn', Doc.Root.ObjectGet('result').ObjectGet('stopReason').AsStr.ToString,
      'new admission owns a fresh signal');
    CheckEqual(1, H.PromptCalls, 'fresh turn reaches host after idle cancel');
    CheckTrue(S.WaitIdle(0), 'all job ownership drained');
  finally
    S.Free;
  end;
end;

function ProjectResult(const AFacts, ARoot: string): IJsonDocument;
var Input: IJsonDocument;
begin
  Input := JsonParse('{"id":"call","ok":false,"error":"partial failure",' +
    '"file_changes":' + AFacts + '}');
  CheckFalse(Input.HasError, 'valid input fixture');
  Result := JsonParse(AcpToolResultUpdate(Input.Root, ARoot));
  CheckFalse(Result.HasError, 'valid projected JSON');
  CheckEqual('failed', Result.Root.ObjectGet('status').AsStr.ToString,
    'original failure retained');
  CheckEqual('partial failure', Result.Root.ObjectGet('rawOutput').AsStr.ToString,
    'original output retained');
end;

function CompleteChange(const APath: string): TFileChange;
begin
  Result := Default(TFileChange);
  Result.Path := APath;
  Result.Action := fcaUpdate;
  Result.OldKnown := True;
  Result.NewKnown := True;
  Result.OldText := 'old' + #10;
  Result.NewText := 'new' + #10;
end;

procedure TestToolResultLegacy;
var Input: IJsonDocument;
begin
  Input := JsonParse('{"id":"legacy","ok":true,"text":"done"}');
  CheckEqual('{"sessionUpdate":"tool_call_update","toolCallId":"legacy",' +
    '"status":"completed","rawOutput":"done"}',
    AcpToolResultUpdate(Input.Root, ''), 'absent facts byte compatible');
  Input := JsonParse('{"id":"legacy","ok":false,"text":"","error":"bad"}');
  CheckEqual('{"sessionUpdate":"tool_call_update","toolCallId":"legacy",' +
    '"status":"failed","rawOutput":"bad"}',
    AcpToolResultUpdate(Input.Root, ''), 'error fallback byte compatible');
  Input := JsonParse('{"ok":true}');
  CheckEqual('', AcpToolResultUpdate(Input.Root, '/work'), 'missing call ignored');
  Input := JsonParse('[]');
  CheckEqual('', AcpToolResultUpdate(Input.Root, '/work'), 'non-object ignored');
end;

procedure TestToolResultAppliedOrder;
var
  C: TFileChanges;
  Doc: IJsonDocument;
  Items, Item: TJsonValue;
begin
  C := Default(TFileChanges);
  SetLength(C.Files, 3);
  C.Files[0] := CompleteChange('sub/../created.txt');
  C.Files[0].Action := fcaCreate;
  C.Files[0].OldText := '';
  C.Files[1] := CompleteChange('/work/created.txt');
  C.Files[2] := CompleteChange('created.txt');
  C.Files[2].Action := fcaDelete;
  C.Files[2].NewText := '';
  Doc := ProjectResult(FileChangesToJSON(C), '/work');
  Items := Doc.Root.ObjectGet('content');
  CheckEqual(Int64(3), Int64(Items.ArrayLen), 'each applied operation retained');
  Item := Items.ArrayGet(0);
  CheckEqual('diff', Item.ObjectGet('type').AsStr.ToString, 'standard diff');
  CheckEqual('/work/created.txt', Item.ObjectGet('path').AsStr.ToString, 'absolute path');
  CheckEqual('null', Item.ObjectGet('oldText').RawSlice.ToString, 'create absent image');
  CheckEqual('new' + #10, Item.ObjectGet('newText').AsStr.ToString, 'new image');
  CheckEqual('create', Item.ObjectGet('_meta').ObjectGet('code888.action').AsStr.ToString,
    'create action metadata');
  CheckEqual('old' + #10, Items.ArrayGet(1).ObjectGet('oldText').AsStr.ToString,
    'update owns original content');
  CheckEqual('', Items.ArrayGet(2).ObjectGet('newText').AsStr.ToString,
    'delete absent new image');
  CheckEqual('delete', Items.ArrayGet(2).ObjectGet('_meta').ObjectGet('code888.action').AsStr.ToString,
    'delete action metadata');
end;

procedure TestToolResultIncomplete;
var C: TFileChanges; Doc: IJsonDocument; Items: TJsonValue;
begin
  C := Default(TFileChanges);
  SetLength(C.Files, 2);
  C.Files[0] := CompleteChange('binary.txt');
  C.Files[0].OldKnown := False;
  C.Files[0].OldText := '';
  C.Files[1] := C.Files[0];
  C.Files[1].Truncated := True;
  C.Omitted := 2;
  Doc := ProjectResult(FileChangesToJSON(C), '/work');
  Items := Doc.Root.ObjectGet('content');
  CheckEqual(Int64(3), Int64(Items.ArrayLen), 'unknown/truncated/omitted notices');
  CheckEqual('content', Items.ArrayGet(0).ObjectGet('type').AsStr.ToString, 'no fabricated diff');
  CheckContains(Items.ArrayGet(0).ObjectGet('content').ObjectGet('text').AsStr.ToString,
    'old_known=false', 'unknown explicit');
  CheckContains(Items.ArrayGet(1).ObjectGet('content').ObjectGet('text').AsStr.ToString,
    'truncated=true', 'truncated explicit');
  CheckContains(Items.ArrayGet(2).ObjectGet('content').ObjectGet('text').AsStr.ToString,
    'omitted: 2', 'omitted explicit');
end;

procedure TestToolResultPathBoundary;
var C: TFileChanges; Doc: IJsonDocument; I: Integer;
const Paths: array[0..2] of string = ('../escape.txt', '/work-sibling/a', '/other/a');
begin
  C := Default(TFileChanges);
  SetLength(C.Files, 1);
  for I := 0 to High(Paths) do
  begin
    C.Files[0] := CompleteChange(Paths[I]);
    Doc := ProjectResult(FileChangesToJSON(C), '/work');
    CheckEqual('content', Doc.Root.ObjectGet('content').ArrayGet(0).ObjectGet('type').AsStr.ToString,
      'out-of-root receives notice');
  end;
  C.Files[0] := CompleteChange('file.txt');
  Doc := ProjectResult(FileChangesToJSON(C), 'relative-root');
  CheckEqual('content', Doc.Root.ObjectGet('content').ArrayGet(0).ObjectGet('type').AsStr.ToString,
    'unknown absolute root receives notice');
end;

procedure TestToolResultInvalidFacts;
var Doc: IJsonDocument; I: Integer;
const Bad: array[0..3] of string = ('null', '[]', '{"files":[],"omitted":-1}',
  '{"files":[{"path":"a"}],"omitted":0}');
begin
  for I := 0 to High(Bad) do
  begin
    Doc := ProjectResult(Bad[I], '/work');
    CheckContains(Doc.Root.ObjectGet('content').ArrayGet(0).ObjectGet('content').ObjectGet('text').AsStr.ToString,
      'invalid', 'bad snapshot explicitly downgraded');
  end;
  Doc := ProjectResult('{"files":[],"omitted":0}', '/work');
  CheckEqual(Int64(0), Int64(Doc.Root.ObjectGet('content').ArrayLen), 'zero applications zero content');
end;

const
  kTestAcpFrameBytes = 4 * 1024 * 1024;
  kTestAcpPendingBytes = 16 * 1024 * 1024;
  { 1.2M nodes now fit under 64 MiB after R41; 1.7M stays inside the frame cap
    while exercising the parser allocator rejection path. }
  kAcpBudgetDenseItemCount = 1700000;

function PadAcpFrame(const AJson: string; const ASize: SizeInt): string;
begin
  CheckTrue(ASize >= Length(AJson), 'padded ACP frame size covers JSON');
  SetLength(Result, ASize);
  Move(AJson[1], Result[1], Length(AJson));
  if ASize > Length(AJson) then
    FillChar(Result[Length(AJson) + 1], ASize - Length(AJson), Ord(' '));
end;

function BuildDenseJsonArray(const AItemCount: SizeInt): string;
var
  I: SizeInt;
  LPos: SizeInt;
begin
  CheckTrue((AItemCount > 0) and (AItemCount <= High(SizeInt) div 2),
    'dense JSON fixture count is representable');
  SetLength(Result, AItemCount * 2 + 1);
  Result[1] := '[';
  LPos := 2;
  for I := 0 to AItemCount - 1 do
  begin
    if I > 0 then
    begin
      Result[LPos] := ',';
      Inc(LPos);
    end;
    Result[LPos] := '0';
    Inc(LPos);
  end;
  Result[LPos] := ']';
end;

procedure TestAcpParserAllocatorProfile;
const
  MEASUREMENT_BUDGET = 256 * 1024 * 1024;
var
  LAllocatorObj: TBoundedAllocator;
  LAllocator: TMemAllocator;
  LDoc: IJsonDocument;
  LJson: string;
  LStats: TBoundedStats;
begin
  LJson := PadAcpFrame('{"jsonrpc":"2.0","method":"session/cancel",' +
    '"params":{"sessionId":"unused"}}', kTestAcpFrameBytes);
  LAllocatorObj := TBoundedAllocator.Create(DefaultAllocator, MEASUREMENT_BUDGET);
  LAllocator := LAllocatorObj;
  LDoc := JsonParseWith(LJson, LAllocator);
  CheckFalse(LDoc.HasError, 'exact-cap sparse frame parses under measurement allocator');
  LStats := LAllocatorObj.GetStats;
  WriteLn('R39 allocator profile sparse: input=', Length(LJson),
    ' peak_bytes=', LStats.PeakBytes, ' rejected=', LStats.RejectedCount);
  CheckTrue(LStats.PeakBytes < 1024 * 1024,
    'sparse frame avoids a large parser node-table allocation');
  CheckEqual(UInt64(0), LStats.RejectedCount,
    'measurement budget admits the sparse frame');
  LDoc := nil;
  CheckEqual(UInt64(0), LAllocatorObj.ActiveBytes,
    'sparse parse releases all allocator-owned bytes');
  LAllocator := nil;
  LAllocatorObj := nil;

  LJson := '{"jsonrpc":"2.0","id":804,"method":"no/such",' +
    '"params":' + BuildDenseJsonArray(kAcpBudgetDenseItemCount) + '}';
  LAllocatorObj := TBoundedAllocator.Create(DefaultAllocator, MEASUREMENT_BUDGET);
  LAllocator := LAllocatorObj;
  LDoc := JsonParseWith(LJson, LAllocator);
  CheckFalse(LDoc.HasError, 'dense frame parses under measurement allocator');
  LStats := LAllocatorObj.GetStats;
  WriteLn('R39 allocator profile dense: input=', Length(LJson),
    ' peak_bytes=', LStats.PeakBytes, ' rejected=', LStats.RejectedCount);
  CheckTrue(LStats.PeakBytes < 80 * 1024 * 1024,
    'dense frame estimate keeps the parser peak near the final node table');
  LDoc := nil;
  CheckEqual(UInt64(0), LAllocatorObj.ActiveBytes,
    'dense parse releases all allocator-owned bytes');
  LAllocator := nil;
  LAllocatorObj := nil;

  LAllocatorObj := TBoundedAllocator.Create(DefaultAllocator,
    64 * 1024 * 1024);
  LAllocator := LAllocatorObj;
  LDoc := JsonParseWith(LJson, LAllocator);
  CheckTrue(LDoc.HasError,
    'dense parse is rejected when its live allocation exceeds the 64 MiB budget');
  LStats := LAllocatorObj.GetStats;
  CheckTrue(LStats.RejectedCount > 0,
    'bounded allocator records the rejected growth');
  LDoc := nil;
  CheckEqual(UInt64(0), LAllocatorObj.ActiveBytes,
    'failed parse releases all allocator-owned bytes');
  LAllocator := nil;
  LAllocatorObj := nil;
end;

procedure TestAcpParserAllocationBudget;
var
  H: TFakeHost;
  S: TAcpServer;
  LJson, SessionId, Err: string;
  Doc: IJsonDocument;
begin
  ResetCapture;
  H := TFakeHost.Create;
  H.NewSession('.', SessionId, Err);
  S := TAcpServer.Create(H, @CaptureLine);
  try
    LJson := PadAcpFrame('{"jsonrpc":"2.0","method":"session/cancel",' +
      '"params":{"sessionId":"unused"}}', kTestAcpFrameBytes);
    CheckTrue(S.HandleLine(LJson), 'exact-cap sparse ACP frame is handled');
    CheckEqual(0, CapturedCount, 'sparse ACP notification remains silent');

    LJson := '{"jsonrpc":"2.0","id":805,"method":"session/prompt",' +
      '"params":{"sessionId":"' + SessionId + '","prompt":[' +
      '{"type":"text","text":"x"}],"opaque":' +
      BuildDenseJsonArray(kAcpBudgetDenseItemCount) + '}}';
    CheckTrue(S.HandleLine(LJson), 'dense ACP request reaches parser budget handling');
    Doc := LastJson;
    CheckTrue(Doc.Root.ObjectGet('id').IsNull,
      'allocation failure uses null ID because the JSON-RPC envelope was not completed');
    CheckEqual(Int64(-32000), Doc.Root.ObjectGet('error').ObjectGet('code').AsInt,
      'parser allocation exhaustion maps to a resource error');
    CheckEqual('JSON parser allocation budget exceeded',
      Doc.Root.ObjectGet('error').ObjectGet('message').AsStr.ToString,
      'parser resource error has a stable diagnostic');
    CheckEqual(0, H.PromptCalls, 'resource-rejected request never enters the host');
  finally
    S.Free;
  end;
end;

function PromptFrame(const AId: Integer): string;
begin
  Result := '{"jsonrpc":"2.0","id":' + IntToStr(AId) +
    ',"method":"session/prompt","params":{"sessionId":"sess-1",' +
    '"prompt":[{"type":"text","text":"x"}]}}';
end;

procedure TestInputFrameByteLimit;
var H: TFakeHost; S: TAcpServer; Line: string; Raised: Boolean;
  Before: Integer;
begin
  ResetCapture;
  H := TFakeHost.Create;
  S := TAcpServer.Create(H, @CaptureLine);
  try
    Line := PadAcpFrame('{"jsonrpc":"2.0","id":801,"method":"initialize",' +
      '"params":{"protocolVersion":1}}', kTestAcpFrameBytes);
    CheckEqual(kTestAcpFrameBytes, Length(Line), 'exact frame size');
    S.HandleLine(Line);
    CheckEqual(1, CapturedCount, 'frame at byte cap is accepted');

    Line := PadAcpFrame('{"jsonrpc":"2.0","id":802,"method":"initialize",' +
      '"params":{"protocolVersion":1}}', kTestAcpFrameBytes + 1);
    Before := CapturedCount;
    Raised := False;
    try
      S.HandleLine(Line);
    except
      on E: TObject do Raised := True;
    end;
    CheckTrue(Raised, 'one-byte-over frame is rejected before JSON response');
    CheckEqual(Before, CapturedCount, 'oversized frame emits no JSON-RPC response');

    Line := '{"jsonrpc":"2.0","id":803,"method":"initialize",' +
      '"params":{"protocolVersion":1}}';
    Before := CapturedCount;
    Raised := False;
    try
      S.HandleLine(Line, 1);
    except
      on E: TObject do Raised := True;
    end;
    CheckTrue(Raised, 'reported frame byte count cannot be smaller than the line');
    CheckEqual(Before, CapturedCount, 'under-reported frame emits no JSON-RPC response');
  finally
    S.Free;
  end;
end;

procedure TestPendingRequestByteBudget;
var H: TFakeHost; S: TAcpServer; Manual: TManualExecutor;
  Executor: IAcpExecutor; Line: string;
  procedure RunCase(const AFinalBytes: SizeInt; const AAccept: Boolean);
  var J: Integer; D: IJsonDocument;
  begin
    ResetCapture;
    H := TFakeHost.Create;
    Manual := TManualExecutor.Create;
    Executor := Manual;
    S := TAcpServer.Create(H, @CaptureLine, Executor);
    try
      for J := 0 to 3 do
      begin
        Line := PadAcpFrame(PromptFrame(810 + J), 7 * 1024 * 1024 div 2);
        S.HandleLine(Line);
        Line := '';
      end;
      Line := PadAcpFrame(PromptFrame(814), AFinalBytes);
      S.HandleLine(Line);
      Line := '';
      if AAccept then
      begin
        CheckEqual(5, Manual.PendingCount,
          'exact total request-byte budget is admitted');
        CheckEqual(kTestAcpPendingBytes, 4 * (7 * 1024 * 1024 div 2) + AFinalBytes,
          'exact total request-byte calculation');
      end
      else
      begin
        CheckEqual(4, Manual.PendingCount,
          'one-byte-over total request-byte budget reserves no job');
        D := LastJson;
        CheckEqual(Int64(-32000), D.Root.ObjectGet('error').ObjectGet('code').AsInt,
          'one-byte-over total request-byte budget returns busy');
      end;
      if not AAccept then
        S.CancelActive;
      while Manual.PendingCount > 0 do Manual.RunNext;
      CheckTrue(S.WaitIdle(0), 'pending byte-budget jobs settle cleanly');

      for J := 0 to 3 do
      begin
        Line := PadAcpFrame(PromptFrame(820 + J), kTestAcpFrameBytes);
        S.HandleLine(Line);
        Line := '';
        CheckEqual(J + 1, Manual.PendingCount,
          'released byte budget admits exact-cap frames after cancellation');
      end;
      Line := PadAcpFrame(PromptFrame(824), 128);
      S.HandleLine(Line);
      Line := '';
      CheckEqual(4, Manual.PendingCount,
        'exact-cap queued bytes reject the next request without reserving it');
      D := LastJson;
      CheckEqual(Int64(-32000), D.Root.ObjectGet('error').ObjectGet('code').AsInt,
        'exact-cap retry queue rejects additional bytes');
      S.CancelActive;
      while Manual.PendingCount > 0 do Manual.RunNext;
      CheckTrue(S.WaitIdle(0), 'released-cap retry jobs settle cleanly');
    finally
      while Manual.PendingCount > 0 do Manual.RunNext;
      S.Free;
      Executor := nil;
    end;
  end;
begin
  RunCase(2 * 1024 * 1024, True);
  RunCase(2 * 1024 * 1024 + 1, False);
end;

procedure TestRequestByteBudgetFailureCleanup;
var
  H: TFakeHost;
  S: TAcpServer;
  Executor: IAcpExecutor;
  Line: string;
  I: Integer;
  D: IJsonDocument;
begin
  ResetCapture;
  H := TFakeHost.Create;
  Executor := TRejectExecutor.Create;
  S := TAcpServer.Create(H, @CaptureLine, Executor);
  try
    for I := 0 to 4 do
    begin
      Line := '{"jsonrpc":"2.0","id":' + IntToStr(840 + I) +
        ',"method":"session/load","params":{"sessionId":"sess-1"}}';
      S.HandleLine(Line, kTestAcpFrameBytes);
      D := LastJson;
      CheckEqual(Int64(-32603), D.Root.ObjectGet('error').ObjectGet('code').AsInt,
        'submit failure settles after reserving full frame charge');
      CheckTrue(S.WaitIdle(0), 'submit failure releases its byte charge');
    end;
  finally
    S.Free;
    Executor := nil;
  end;

  ResetCapture;
  H := TFakeHost.Create;
  S := TAcpServer.Create(H, @CaptureLine);
  try
    for I := 0 to 4 do
    begin
      Line := '{"jsonrpc":"2.0","id":' + IntToStr(850 + I) +
        ',"method":"session/load","params":{"sessionId":"sess-1",' +
        '"cwd":"throw"}}';
      S.HandleLine(Line, kTestAcpFrameBytes);
      D := LastJson;
      CheckEqual(Int64(-32603), D.Root.ObjectGet('error').ObjectGet('code').AsInt,
        'host failure settles after reserving full frame charge');
      CheckTrue(S.WaitIdle(0), 'host failure releases its byte charge');
    end;
  finally
    S.Free;
  end;
end;

procedure TestPendingRequestBudgetResponseBarrier;
var
  H: TFakeHost;
  S: TAcpServer;
  Pool, Runner: IThreadPool;
  Executor: IAcpExecutor;
  Line, ResponseLine: string;
  Submitted: IEvent;
  I: Integer;
  D: IJsonDocument;
begin
  ResetCapture;
  GWriteEntered := Event(True);
  GWriteRelease := Event(True);
  GBlockedWriteId := 830;
  Pool := ThreadPool(1);
  Runner := ThreadPool(1);
  Submitted := Event(True);
  Executor := TPoolExecutor.Create(Pool);
  H := TFakeHost.Create;
  S := TAcpServer.Create(H, @CaptureLine, Executor);
  try
    Line := PadAcpFrame(PromptFrame(830), kTestAcpFrameBytes);
    S.HandleLine(Line, kTestAcpFrameBytes);
    Line := '';
    CheckTrue(GWriteEntered.WaitTimeout(5000000000),
      'first terminal response reaches blocked writer');

    for I := 831 to 833 do
    begin
      Line := PadAcpFrame(PromptFrame(I), kTestAcpFrameBytes);
      S.HandleLine(Line, kTestAcpFrameBytes);
      Line := '';
    end;
    Line := PadAcpFrame(PromptFrame(834), 128);
    Runner.Submit(procedure
      begin
        S.HandleLine(Line, 128);
        Submitted.SetEvent;
      end);
    CheckFalse(Submitted.WaitTimeout(100000000),
      'byte-budget rejection waits only for terminal response writer');

    GWriteRelease.SetEvent;
    CheckTrue(Submitted.WaitTimeout(5000000000),
      'rejected request response finishes after writer release');
    ResponseLine := '';
    CheckTrue(WaitForResult(834, 0, 5000, ResponseLine),
      'busy response is written for byte-budget rejection');
    D := JsonParse(ResponseLine);
    CheckEqual(Int64(-32000), D.Root.ObjectGet('error').ObjectGet('code').AsInt,
      'response barrier retains full request byte charge');

    CheckTrue(S.WaitIdle(10000), 'all queued charged jobs complete after writer release');
    Line := PadAcpFrame(PromptFrame(835), kTestAcpFrameBytes);
    S.HandleLine(Line, kTestAcpFrameBytes);
    Line := '';
    CheckTrue(S.WaitIdle(10000), 'released response budget admits a full-cap retry');
  finally
    GWriteRelease.SetEvent;
    Runner.Shutdown;
    if S <> nil then
      S.Drain(0, 0);
    Pool.Shutdown;
    S.Free;
    GBlockedWriteId := 0;
    Executor := nil;
  end;
end;

procedure TestPendingRequestBudgetWriteFailure;
var
  H: TFakeHost;
  S: TAcpServer;
  Manual: TManualExecutor;
  Executor: IAcpExecutor;
  Line: string;
  I: Integer;
  Raised: Boolean;
  D: IJsonDocument;
begin
  ResetCapture;
  GFailWriteId := 860;
  H := TFakeHost.Create;
  Manual := TManualExecutor.Create;
  Executor := Manual;
  S := TAcpServer.Create(H, @CaptureLine, Executor);
  try
    Line := PadAcpFrame(PromptFrame(860), kTestAcpFrameBytes);
    S.HandleLine(Line, kTestAcpFrameBytes);
    Line := '';
    Raised := False;
    try
      Manual.RunNext;
    except
      on E: TObject do Raised := True;
    end;
    CheckTrue(Raised, 'terminal response writer failure propagates');
    CheckTrue(S.WaitIdle(0), 'response writer failure settles the job');
    GFailWriteId := 0;

    for I := 0 to 3 do
    begin
      Line := PadAcpFrame(PromptFrame(861 + I), kTestAcpFrameBytes);
      S.HandleLine(Line, kTestAcpFrameBytes);
      Line := '';
    end;
    CheckEqual(4, Manual.PendingCount,
      'response writer failure returns its full byte charge');
    Line := PadAcpFrame(PromptFrame(865), 128);
    S.HandleLine(Line, 128);
    Line := '';
    D := LastJson;
    CheckEqual(Int64(-32000), D.Root.ObjectGet('error').ObjectGet('code').AsInt,
      'returned writer-failure charge restores exact queue capacity');
    S.CancelActive;
    while Manual.PendingCount > 0 do Manual.RunNext;
    CheckTrue(S.WaitIdle(0), 'retry queue settles after write failure');
  finally
    GFailWriteId := 0;
    while Manual.PendingCount > 0 do Manual.RunNext;
    S.Free;
    Executor := nil;
  end;
end;

procedure TestToolResultBudget;
var Doc: IJsonDocument; Facts, RawItem, Many: string; I: Integer;
begin
  Facts := '{"files":[],"omitted":0,"padding":"' +
    StringOfChar('x', kFileChangesWireMaxBytes) + '"}';
  Doc := ProjectResult(Facts, '/work');
  CheckContains(Doc.Root.ObjectGet('content').ArrayGet(0).ObjectGet('content').ObjectGet('text').AsStr.ToString,
    'oversized', 'wire cap');
  RawItem := '{"path":"a","action":"update","old_known":true,"new_known":true,' +
    '"old_text":"' + StringOfChar('x', kFileChangeTextMaxBytes + 1) +
    '","new_text":"","truncated":false}';
  Doc := ProjectResult('{"files":[' + RawItem + '],"omitted":0}', '/work');
  CheckEqual('content', Doc.Root.ObjectGet('content').ArrayGet(0).ObjectGet('type').AsStr.ToString,
    'per-image cap notice');
  RawItem := '{"path":"a","action":"update","old_known":true,"new_known":true,' +
    '"old_text":"","new_text":"","truncated":false}';
  Many := '';
  for I := 0 to kFileChangesMaxFiles do
  begin
    if I > 0 then Many := Many + ',';
    Many := Many + RawItem;
  end;
  Doc := ProjectResult('{"files":[' + Many + '],"omitted":0}', '/work');
  CheckEqual('content', Doc.Root.ObjectGet('content').ArrayGet(0).ObjectGet('type').AsStr.ToString,
    'file count cap notice');
  RawItem := '{"path":"a","action":"update","old_known":true,"new_known":true,' +
    '"old_text":"' + StringOfChar('x', kFileChangeTextMaxBytes) +
    '","new_text":"' + StringOfChar('y', kFileChangeTextMaxBytes) +
    '","truncated":false}';
  Doc := ProjectResult('{"files":[' + RawItem + ',' + RawItem + ',' + RawItem +
    '],"omitted":0}', '/work');
  CheckEqual('content', Doc.Root.ObjectGet('content').ArrayGet(0).ObjectGet('type').AsStr.ToString,
    'decoded total cap notice');
end;

begin
  GCaptureMu := Mutex;
  T := TTestSuite.Create('code888.acp.protocol');
  T.Test('tool result legacy bytes', @TestToolResultLegacy);
  T.Test('tool result applied operation order', @TestToolResultAppliedOrder);
  T.Test('tool result incomplete facts', @TestToolResultIncomplete);
  T.Test('tool result workspace boundary', @TestToolResultPathBoundary);
  T.Test('tool result invalid facts', @TestToolResultInvalidFacts);
  T.Test('R39 JSON parser allocator profile', @TestAcpParserAllocatorProfile);
  T.Test('R39 ACP parser allocation budget', @TestAcpParserAllocationBudget);
  T.Test('R38 input frame byte cap', @TestInputFrameByteLimit);
  T.Test('R38 pending request byte cap', @TestPendingRequestByteBudget);
  T.Test('R38 submit and host failure release byte charge', @TestRequestByteBudgetFailureCleanup);
  T.Test('R38 response write retains byte charge', @TestPendingRequestBudgetResponseBarrier);
  T.Test('R38 response write failure releases byte charge', @TestPendingRequestBudgetWriteFailure);
  T.Test('tool result snapshot budgets', @TestToolResultBudget);
  T.Test('queued cancellation owns accepted jobs only', @TestQueuedCancelOwnership);
  T.Test('initialize golden', @TestInitializeGolden);
  T.Test('EOF drain retains active and skips queued', @TestDrainRetainsActiveAndSkipsQueued);
  T.Test('EOF drain waits for response write', @TestDrainWaitsForResponseWrite);
  T.Test('session delete golden', @TestDeleteSessionGolden);
  T.Test('session delete errors', @TestDeleteSessionErrors);
  T.Test('session close golden', @TestCloseSessionGolden);
  T.Test('session close/delete active and queued guard', @TestClosePendingSession);
  T.Test('session/new golden', @TestSessionNewGolden);
  T.Test('replay message order and cancellation', @TestReplayMessageOrder);
  T.Test('replay empty and invalid history', @TestReplayEmptyAndInvalid);
  T.Test('replay budgets', @TestReplayBudget);
  T.Test('replay semantic history pages', @TestReplayHistoryPages);
  T.Test('replay history source budget across pages', @TestReplayHistorySourceBudgetAcrossPages);
  T.Test('replay history encoded budget across pages', @TestReplayHistoryEncodedBudgetAcrossPages);
  T.Test('replay history update budget across pages', @TestReplayHistoryUpdateBudgetAcrossPages);
  T.Test('replay history later page failure is atomic', @TestReplayHistoryLaterPageFailure);
  T.Test('replay plan empty and indivisible limits', @TestReplayPlanEmptyAndIndivisible);
  T.Test('replay plan large fixed snapshot', @TestReplayPlanLargeSnapshot);
  T.Test('replay plan bounded encoding split', @TestReplayPlanBatchSplit);
  T.Test('replay plan exact global update limit', @TestReplayPlanGlobalLimit);
  T.Test('replay plan late failure atomic', @TestReplayPlanLateFailure);
  T.Test('R37 request completion arbitration', @TestRequestControlArbitration);
  T.Test('R37 typed request cancellation', @TestLoadTypedCancellation);
  T.Test('R37 load admission and queue limit', @TestLoadAdmissionAndLimit);
  T.Test('R37 load failure cleanup', @TestLoadFailuresReleaseJobs);
  T.Test('R37 active load cancellation and EOF', @TestActiveLoadCancelAndDrain);
  T.Test('R37 request cancel isolates permission and queued prompt', @TestRequestCancelPermission);
  T.Test('R37 response retains request identity', @TestLoadResponseRetainsRequestId);
  T.Test('R37 replay plan cancellation', @TestReplayPlanCancellation);
  T.Test('R37 runtime load cancellation cleanup', @TestRuntimeLoadCancellationCleanup);
  T.Test('load uses executor and leaves reader responsive', @TestLoadUsesExecutor);
  T.Test('session/load busy guard', @TestLoadBusyGuard);
  T.Test('session/load replays and resume stays silent', @TestLoadReplaysButResumeSilent);
  T.Test('prompt golden', @TestPromptGolden);
  T.Test('cancel notification', @TestCancelNotification);
  T.Test('errors golden', @TestErrorsGolden);
  T.Test('permission allow golden', @TestPermissionAllowGolden);
  T.Test('permission reject', @TestPermissionRejectGolden);
  T.Test('permission timeout', @TestPermissionTimeout);
  T.Test('cancel during permission', @TestCancelDuringPermission);
  T.Test('cancel other session keeps permission', @TestCancelOtherSessionPermission);
  if not T.Run then
  begin
    TestTempCleanup;
    Halt(1);
  end;
  TestTempCleanup;
end.
