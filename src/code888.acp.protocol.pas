{ acp.protocol — Agent Client Protocol v1 JSON-RPC engine (I01a).

  Transport-agnostic: the CLI feeds newline-delimited JSON and receives encoded
  JSON lines through a write callback. Hosts implement IAcpHost (session
  create/load/prompt/cancel) and receive an IAcpPermissionBroker so a turn can
  ask the editor through session/request_permission (bidirectional requests:
  prompt jobs run on an executor while the read loop routes responses back).

  Writes are serialized (worker + read loop); permission outcomes are matched
  by JSON-RPC request id and bounded by PermissionTimeoutMs. }
unit code888.acp.protocol;

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.sync,
  nextpas.core.json,
  nextpas.core.json.value,
  nextpas.core.json.types,
  nextpas.core.json.builder,
  nextpas.core.text.conv;

type
  TAcpWriteProc = procedure(const ALine: string);
  TAcpUpdateSink = procedure(const AText: string) of object;
  { Structured session/update sink: the raw update object (tool_call,
    tool_call_update, ...) is embedded under params.update unchanged. }
  TAcpUpdateProc = procedure(const ASessionId, AUpdateJson: string) of object;

  { Prompt/load/resume share one executor (CLI: one pool worker), leaving
    the read loop available for cancellation and permission responses. }
  TAcpJobProc = reference to procedure;

  IAcpExecutor = interface
    ['{C0DE8880-AC01-4F01-9E11-000000000002}']
    procedure Submit(const AJob: TAcpJobProc);
  end;

  IAcpPermissionBroker = interface
    ['{C0DE8880-AC01-4F01-9E11-000000000003}']
    function Ask(const ASessionId, AToolName, AReason: string;
      out AApproved, AAlways: Boolean; out AFeedback, AErr: string): Boolean;
  end;

  IAcpRequestControl = interface
    ['{C0DE8880-AC01-4F01-9E11-000000000004}']
    function CancellationEvent: IEvent;
    procedure Cancel;
    function TryComplete: Boolean;
  end;

  TAcpJobKind = (ajPrompt, ajLoad, ajResume);

  TAcpDeleteStatus = (adsDeleted, adsInvalid, adsBusy, adsFailed);

  IAcpHost = interface
    ['{C0DE8880-AC01-4F01-9E11-000000000001}']
    function NewSession(const ACwd: string; out AId, AErr: string): Boolean;
    { Caller reserves the session against prompt/load/resume. The host checks
      cancellation and wins TryComplete before publishing a fresh owner. }
    function LoadSession(const AId, ACwd: string; AReplayHistory: Boolean;
      const AControl: IAcpRequestControl; out AErr: string): Boolean;
    { Caller excludes queued/active requests; the host closes and deletes the
      persisted session through the existing session lifecycle APIs. }
    function DeleteSession(const AId: string; out AErr: string): TAcpDeleteStatus;
    { Caller guarantees no queued or active request for AId. }
    function CloseSession(const AId: string; out AErr: string): Boolean;
    function Prompt(const AId, AText: string; const AEmit: TAcpUpdateSink;
      const ACancel: IEvent; out AStopReason, AErr: string): Boolean;
    procedure Cancel(const AId: string);
    procedure SetPermissionBroker(const ABroker: IAcpPermissionBroker);
    procedure SetUpdateSink(const ASink: TAcpUpdateProc);
  end;

  TAcpBrokerProxy = class;

  { One accepted request owns its cancellation and response-write lifetime. }
  TAcpRequestJob = class
  public
    SessionId, RequestIdJson, RequestKey: string;
    Kind: TAcpJobKind;
    FrameBytes: SizeUInt;
    PayloadText, PayloadCwd: string;
    HostReleased: Boolean;
    Control: IAcpRequestControl;
    function CancelEvent: IEvent;
  end;

  TAcpServer = class(TInterfacedObject)
  private
    FHost: IAcpHost;
    FWrite: TAcpWriteProc;
    FExecutor: IAcpExecutor;
    FBroker: IAcpPermissionBroker;
    FWriteMu: INativeMutex;
    FPendingMu: INativeMutex;
    FJobsMu: INativeMutex;
    FPendingEvent: IEvent;
    FPendingId: Int64;
    FPendingSessionId: string;
    FPendingDone: Boolean;
    FPendingOutcome: string;
    FPendingErr: string;
    FNextReqId: Int64;
    FUpdateSessionId: string;
    FActivePromptJob: TAcpRequestJob;
    FPermissionTimeoutMs: Int64;
    FJobsActive: Integer;
    FJobsBytes: SizeUInt;
    FStopping: Boolean;
    FJobs: array of TAcpRequestJob;
    FIdleEvent: IEvent;
    procedure WriteLine(const ALine: string);
    function BeginJob(const ASessionId, AReqIdJson: string; AKind: TAcpJobKind;
      const AFrameBytes: SizeUInt; out AJob: TAcpRequestJob;
      out ACode: Integer; out AErr: string): Boolean;
    procedure BeginShutdown;
    function ReleaseSession(AJob: TAcpRequestJob): Boolean;
    procedure CancelJobsLocked(const ASessionId: string);
    procedure CancelAllJobsLocked;
    procedure EndJob(AJob: TAcpRequestJob);
    function RequestPending(const AKey: string): Boolean;
    function SessionBusy(const ASessionId: string): Boolean;
    procedure RunPromptJob(AJob: TAcpRequestJob);
    procedure SubmitPromptJob(const ASessionId, AText, AReqIdJson: string;
      const AFrameBytes: SizeUInt);
    procedure SubmitLoadJob(const ASessionId, ACwd, AReqIdJson: string;
      const AFrameBytes: SizeUInt; AReplay: Boolean);
    procedure RunLoadJob(AJob: TAcpRequestJob);
    procedure CancelRequest(const AKey: string);
    procedure HandleClientResponse(const ADoc: IJsonDocument);
    procedure WritePermissionRequest(const AReqId: Int64;
      const ASessionId, AToolName, AReason: string);
    procedure EmitUpdate(const AText: string);
    function HandleRequest(const ADoc: IJsonDocument; const AIdJson: string;
      const AMethod: string; const AFrameBytes: SizeUInt): Boolean;
    procedure WriteResult(const AIdJson, AResultJson: string);
    procedure WriteError(const AIdJson: string; ACode: Integer;
      const AMessage: string);
    procedure WriteUpdate(const ASessionId, AText: string);
    procedure EmitRawUpdate(const ASessionId, AUpdateJson: string);
    procedure ResolvePendingCancel(const ASessionId: string);
  public
    constructor Create(const AHost: IAcpHost; const AWrite: TAcpWriteProc;
      const AExecutor: IAcpExecutor = nil);
    destructor Destroy; override;
    { Feed one LF-delimited JSON frame. AFrameBytes counts bytes before LF
      (including CR in CRLF); zero derives the line byte count. A nonzero
      count cannot under-report ALine. Oversized or inconsistent input raises.
      Returns False only for empty input. }
    function HandleLine(const ALine: string;
      const AFrameBytes: SizeUInt = 0): Boolean;
    { Bounded observation of all queued requests and response writes. }
    function WaitIdle(const ATimeoutMs: Int64): Boolean;
    { EOF closes admission after a grace period, then joins all jobs. The
      second deadline emits a diagnostic; owners remain alive until joined. }
    procedure Drain(const AGraceMs: Int64 = 2000;
      const ADiagnosticMs: Int64 = 10000; const AWarning: TAcpWriteProc = nil);
    { Cancel all accepted requests and active prompt permission waits. }
    procedure CancelActive;
    function Ask(const ASessionId, AToolName, AReason: string;
      out AApproved, AAlways: Boolean;
      out AFeedback, AErr: string): Boolean;
    property PermissionTimeoutMs: Int64 read FPermissionTimeoutMs
      write FPermissionTimeoutMs;
  end;

  { The host holds this proxy instead of the server itself: a direct
    server<->host interface cycle would auto-destroy the server at refcount 0
    while its explicit destructor is still running. }
  TAcpBrokerProxy = class(TInterfacedObject, IAcpPermissionBroker)
  private
    FServer: TAcpServer;
  public
    constructor Create(AServer: TAcpServer);
    function Ask(const ASessionId, AToolName, AReason: string;
      out AApproved, AAlways: Boolean;
      out AFeedback, AErr: string): Boolean;
  end;

function NewAcpRequestControl: IAcpRequestControl;

const
  kAcpMaxPendingJobs = 128;
  kAcpMaxFrameBytes = 4 * 1024 * 1024;
  kAcpMaxPendingRequestBytes = 16 * 1024 * 1024;

{ Advisory display vocabulary shared by permission requests and tool calls. }
function AcpToolKind(const AToolName: string): string;
function AcpMessageChunkUpdate(const AKind, AText: string;
  const AMessageId: string = ''; ACancelled: Boolean = False): string;

implementation

uses
  nextpas.core.exception,
  nextpas.core.mem.allocator.base,
  nextpas.core.mem.allocator.bounded,
  nextpas.core.mem.default,
  nextpas.core.text.view;

const
  kAcpPermissionTimeoutMs = 300000;
  kAcpMaxParserAllocationBytes = 64 * 1024 * 1024;
  kAcpParserAllocationError = 'JSON parser allocation budget exceeded';

type
  TAcpRequestControl = class(TInterfacedObject, IAcpRequestControl)
  private
    FCancel: IEvent;
    FMu: INativeMutex;
    FComplete: Boolean;
  public
    constructor Create;
    function CancellationEvent: IEvent;
    procedure Cancel;
    function TryComplete: Boolean;
  end;

function AcpJsonContentView(const AText: string): TStringView;
var
  LStart, LStop: SizeUInt;
begin
  LStart := 0;
  LStop := SizeUInt(Length(AText));
  { Match the parser's existing outer-byte whitespace rule while keeping
    padding out of its input-length-based node-capacity estimate. }
  while (LStart < LStop) and (Byte(AText[LStart + 1]) <= 32) do
    Inc(LStart);
  while (LStop > LStart) and (Byte(AText[LStop]) <= 32) do
    Dec(LStop);
  if LStart = LStop then
    Exit(TStringView.Empty);
  Result := TStringView.Create(PAnsiChar(AText) + LStart, LStop - LStart);
end;

constructor TAcpRequestControl.Create;
begin
  inherited Create;
  FCancel := Event(True);
  FMu := Mutex;
end;

function TAcpRequestControl.CancellationEvent: IEvent;
begin
  Result := FCancel;
end;

procedure TAcpRequestControl.Cancel;
begin
  FMu.Acquire;
  try
    if not FComplete then FCancel.SetEvent;
  finally
    FMu.Release;
  end;
end;

function TAcpRequestControl.TryComplete: Boolean;
begin
  FMu.Acquire;
  try
    Result := not FCancel.IsSet;
    if Result then FComplete := True;
  finally
    FMu.Release;
  end;
end;

function NewAcpRequestControl: IAcpRequestControl;
begin
  Result := TAcpRequestControl.Create;
end;

function TAcpRequestJob.CancelEvent: IEvent;
begin
  Result := Control.CancellationEvent;
end;

function AcpRequestKey(const V: TJsonValue): string;
begin
  case V.Kind of
    jnkString: Result := 's:' + V.AsStr.ToString;
    jnkInt: Result := 'n:' + IntToStr(V.AsInt);
  else
    Result := '';
  end;
end;

constructor TAcpServer.Create(const AHost: IAcpHost;
  const AWrite: TAcpWriteProc; const AExecutor: IAcpExecutor);
begin
  inherited Create;
  FHost := AHost;
  FWrite := AWrite;
  FExecutor := AExecutor;
  FWriteMu := Mutex;
  FPendingMu := Mutex;
  FJobsMu := Mutex;
  FIdleEvent := Event(True);
  FIdleEvent.SetEvent;
  FPermissionTimeoutMs := kAcpPermissionTimeoutMs;
  if FHost <> nil then
  begin
    FBroker := TAcpBrokerProxy.Create(Self);
    FHost.SetPermissionBroker(FBroker);
    FHost.SetUpdateSink(@EmitRawUpdate);
  end;
end;

destructor TAcpServer.Destroy;
begin
  { Drop the host's broker/update references before the object memory goes
    away: the host may otherwise call into freed memory after Free. }
  if FHost <> nil then
  begin
    FHost.SetUpdateSink(nil);
    FHost.SetPermissionBroker(nil);
  end;
  FBroker := nil;
  inherited Destroy;
end;

constructor TAcpBrokerProxy.Create(AServer: TAcpServer);
begin
  inherited Create;
  FServer := AServer;
end;

function TAcpBrokerProxy.Ask(const ASessionId, AToolName, AReason: string;
  out AApproved, AAlways: Boolean;
  out AFeedback, AErr: string): Boolean;
begin
  Result := FServer.Ask(ASessionId, AToolName, AReason, AApproved, AAlways,
    AFeedback, AErr);
end;

procedure TAcpServer.WriteLine(const ALine: string);
begin
  FWriteMu.Acquire;
  try
    if Assigned(FWrite) then
      FWrite(ALine);
  finally
    FWriteMu.Release;
  end;
end;

procedure TAcpServer.WriteResult(const AIdJson, AResultJson: string);
var
  B: IJsonBuilder;
begin
  B := JsonBuilder(256);
  B.BeginObject;
  B.Key('jsonrpc'); B.Str('2.0');
  B.Key('id'); B.RawJson(AIdJson);
  B.Key('result'); B.RawJson(AResultJson);
  B.EndObject;
  WriteLine(B.ToString);
end;

procedure TAcpServer.WriteError(const AIdJson: string; ACode: Integer;
  const AMessage: string);
var
  B: IJsonBuilder;
begin
  B := JsonBuilder(256);
  B.BeginObject;
  B.Key('jsonrpc'); B.Str('2.0');
  B.Key('id'); B.RawJson(AIdJson);
  B.Key('error'); B.BeginObject;
  B.Key('code'); B.Int(ACode);
  B.Key('message'); B.Str(AMessage);
  B.EndObject;
  B.EndObject;
  WriteLine(B.ToString);
end;

function AcpMessageChunkUpdate(const AKind, AText, AMessageId: string;
  ACancelled: Boolean): string;
var B: IJsonBuilder;
begin
  B := JsonBuilder(256);
  B.BeginObject;
  B.Key('sessionUpdate'); B.Str(AKind);
  if AMessageId <> '' then begin B.Key('messageId'); B.Str(AMessageId); end;
  B.Key('content'); B.BeginObject;
  B.Key('type'); B.Str('text');
  B.Key('text'); B.Str(AText);
  B.EndObject;
  if ACancelled then
  begin
    B.Key('_meta'); B.BeginObject;
    B.Key('code888.cancelled'); B.Bool(True);
    B.EndObject;
  end;
  B.EndObject;
  Result := B.ToString;
end;

procedure TAcpServer.WriteUpdate(const ASessionId, AText: string);
begin
  EmitRawUpdate(ASessionId, AcpMessageChunkUpdate('agent_message_chunk', AText));
end;

procedure TAcpServer.EmitUpdate(const AText: string);
begin
  WriteUpdate(FUpdateSessionId, AText);
end;

procedure TAcpServer.EmitRawUpdate(const ASessionId, AUpdateJson: string);
var
  B: IJsonBuilder;
begin
  B := JsonBuilder(512);
  B.BeginObject;
  B.Key('jsonrpc'); B.Str('2.0');
  B.Key('method'); B.Str('session/update');
  B.Key('params'); B.BeginObject;
  B.Key('sessionId'); B.Str(ASessionId);
  B.Key('update'); B.RawJson(AUpdateJson);
  B.EndObject;
  B.EndObject;
  WriteLine(B.ToString);
end;

function TAcpServer.BeginJob(const ASessionId, AReqIdJson: string;
  AKind: TAcpJobKind; const AFrameBytes: SizeUInt;
  out AJob: TAcpRequestJob; out ACode: Integer; out AErr: string): Boolean;
var
  I: Integer;
  Key: string;
begin
  AJob := nil;
  ACode := -32000;
  AErr := '';
  Key := AcpRequestKey(JsonParse(AReqIdJson).Root);
  FJobsMu.Acquire;
  try
    if FStopping then AErr := 'server is shutting down'
    else if Key = '' then
    begin
      ACode := -32600;
      AErr := 'request id must be a string or integer';
    end
    else if FJobsActive >= kAcpMaxPendingJobs then
      AErr := 'request queue limit reached'
    else if AFrameBytes > kAcpMaxPendingRequestBytes - FJobsBytes then
      AErr := 'request queue byte limit reached';
    if AErr <> '' then Exit(False);
    for I := 0 to High(FJobs) do
    begin
      if FJobs[I].RequestKey = Key then
      begin
        ACode := -32600;
        AErr := 'request id is already pending';
        Exit(False);
      end;
      if (not FJobs[I].HostReleased) and (FJobs[I].SessionId = ASessionId) and
        ((AKind <> ajPrompt) or (FJobs[I].Kind <> ajPrompt)) then
      begin
        AErr := 'session is busy; wait for the pending request';
        Exit(False);
      end;
    end;
    AJob := TAcpRequestJob.Create;
    try
      AJob.SessionId := ASessionId;
      AJob.RequestIdJson := AReqIdJson;
      AJob.RequestKey := Key;
      AJob.Kind := AKind;
      AJob.FrameBytes := AFrameBytes;
      AJob.Control := NewAcpRequestControl;
      SetLength(FJobs, Length(FJobs) + 1);
    except
      AJob.Free;
      AJob := nil;
      raise;
    end;
    FJobs[High(FJobs)] := AJob;
    Inc(FJobsActive);
    Inc(FJobsBytes, AFrameBytes);
    FIdleEvent.Reset;
    Result := True;
  finally
    FJobsMu.Release;
  end;
end;

function TAcpServer.ReleaseSession(AJob: TAcpRequestJob): Boolean;
begin
  FJobsMu.Acquire;
  try
    Result := FStopping or not AJob.Control.TryComplete;
    if FActivePromptJob = AJob then FActivePromptJob := nil;
    { Keep typed request identity until the terminal write has returned. }
    AJob.HostReleased := True;
  finally
    FJobsMu.Release;
  end;
end;

procedure TAcpServer.EndJob(AJob: TAcpRequestJob);
var I, J: Integer; Found: Boolean;
begin
  FJobsMu.Acquire;
  try
    Found := False;
    for I := 0 to High(FJobs) do
      if FJobs[I] = AJob then
      begin
        for J := I to High(FJobs) - 1 do FJobs[J] := FJobs[J + 1];
        SetLength(FJobs, Length(FJobs) - 1);
        Found := True;
        Break;
      end;
    if Found then
    begin
      Dec(FJobsBytes, AJob.FrameBytes);
      AJob.FrameBytes := 0;
      AJob.PayloadText := '';
      AJob.PayloadCwd := '';
      AJob.Free;
      Dec(FJobsActive);
      if FJobsActive = 0 then FIdleEvent.SetEvent;
    end;
  finally
    FJobsMu.Release;
  end;
end;

function TAcpServer.RequestPending(const AKey: string): Boolean;
var I: Integer;
begin
  Result := False;
  if AKey = '' then Exit;
  FJobsMu.Acquire;
  try
    for I := 0 to High(FJobs) do
      if FJobs[I].RequestKey = AKey then Exit(True);
  finally
    FJobsMu.Release;
  end;
end;

function TAcpServer.SessionBusy(const ASessionId: string): Boolean;
var
  I: Integer;
begin
  Result := False;
  FJobsMu.Acquire;
  try
    for I := 0 to High(FJobs) do
      if (not FJobs[I].HostReleased) and (FJobs[I].SessionId = ASessionId) then
        Exit(True);
  finally
    FJobsMu.Release;
  end;
end;

function TAcpServer.WaitIdle(const ATimeoutMs: Int64): Boolean;
begin
  Result := FIdleEvent.WaitTimeout(ATimeoutMs * 1000000);
  if Result then
  begin
    { EndJob signals under this lock; its final release must finish as well. }
    FJobsMu.Acquire;
    try
      Result := FJobsActive = 0;
    finally
      FJobsMu.Release;
    end;
  end;
end;

procedure TAcpServer.BeginShutdown;
begin
  FJobsMu.Acquire;
  try
    FStopping := True;
    CancelAllJobsLocked;
  finally
    FJobsMu.Release;
  end;
end;

procedure TAcpServer.Drain(const AGraceMs, ADiagnosticMs: Int64;
  const AWarning: TAcpWriteProc);
var
  Idle: Boolean;
begin
  Idle := WaitIdle(AGraceMs);
  try
    BeginShutdown;
    if (not Idle) and (not WaitIdle(ADiagnosticMs)) and Assigned(AWarning) then
      AWarning('acp: waiting for request jobs after EOF cancellation');
  finally
    FIdleEvent.Wait;
    FJobsMu.Acquire;
    FJobsMu.Release;
  end;
end;

procedure TAcpServer.CancelJobsLocked(const ASessionId: string);
var I: Integer;
begin
  for I := 0 to High(FJobs) do
    if (FJobs[I].Kind = ajPrompt) and (FJobs[I].SessionId = ASessionId) then
      FJobs[I].Control.Cancel;
  if (FActivePromptJob <> nil) and
    (FActivePromptJob.SessionId = ASessionId) then
  begin
    FHost.Cancel(ASessionId);
    ResolvePendingCancel(ASessionId);
  end;
end;

procedure TAcpServer.CancelAllJobsLocked;
var I: Integer;
begin
  for I := 0 to High(FJobs) do FJobs[I].Control.Cancel;
  if FActivePromptJob <> nil then
    CancelJobsLocked(FActivePromptJob.SessionId);
end;

procedure TAcpServer.CancelActive;
begin
  FJobsMu.Acquire;
  try
    CancelAllJobsLocked;
  finally
    FJobsMu.Release;
  end;
end;

procedure TAcpServer.CancelRequest(const AKey: string);
var I: Integer;
begin
  if AKey = '' then Exit;
  FJobsMu.Acquire;
  try
    for I := 0 to High(FJobs) do
      if FJobs[I].RequestKey = AKey then
      begin
        FJobs[I].Control.Cancel;
        if FActivePromptJob = FJobs[I] then
        begin
          FHost.Cancel(FJobs[I].SessionId);
          ResolvePendingCancel(FJobs[I].SessionId);
        end;
        Exit;
      end;
  finally
    FJobsMu.Release;
  end;
end;

procedure TAcpServer.ResolvePendingCancel(const ASessionId: string);
begin
  { Cancelling one session must leave another session's pending permission
    alone; the wait is resolved only when the cancel targets its session. }
  FPendingMu.Acquire;
  try
    if (FPendingId <> 0) and (not FPendingDone) and
      (ASessionId <> '') and (FPendingSessionId = ASessionId) then
    begin
      FPendingDone := True;
      FPendingOutcome := 'cancelled';
      if FPendingEvent <> nil then
        FPendingEvent.SetEvent;
    end;
  finally
    FPendingMu.Release;
  end;
end;

{ Tool kind is advisory display vocabulary in ACP; map the safe tool families
  without importing tools units into this transport layer. }
function AcpToolKind(const AToolName: string): string;
var
  L: string;
begin
  L := LowerCase(AToolName);
  if (L = 'readfile') or (L = 'listdir') or (L = 'glob') then
    Result := 'read'
  else if (L = 'grep') then
    Result := 'search'
  else if (L = 'writefile') or (L = 'editfile') or (L = 'patch') then
    Result := 'edit'
  else if (L = 'exec') then
    Result := 'execute'
  else if (L = 'fetch') then
    Result := 'fetch'
  else
    Result := 'other';
end;

procedure TAcpServer.WritePermissionRequest(const AReqId: Int64;
  const ASessionId, AToolName, AReason: string);
var
  B: IJsonBuilder;
  Title: string;
begin
  if AReason <> '' then
    Title := AToolName + ': ' + AReason
  else
    Title := AToolName;
  B := JsonBuilder(512);
  B.BeginObject;
  B.Key('jsonrpc'); B.Str('2.0');
  B.Key('id'); B.Int(AReqId);
  B.Key('method'); B.Str('session/request_permission');
  B.Key('params'); B.BeginObject;
  B.Key('sessionId'); B.Str(ASessionId);
  B.Key('toolCall'); B.BeginObject;
  B.Key('toolCallId'); B.Str('acp-call-' + IntToStr(AReqId));
  B.Key('title'); B.Str(Title);
  B.Key('kind'); B.Str(AcpToolKind(AToolName));
  B.Key('status'); B.Str('pending');
  B.EndObject;
  B.Key('options'); B.BeginArray;
  B.BeginObject;
  B.Key('optionId'); B.Str('allow_once');
  B.Key('name'); B.Str('Allow once');
  B.Key('kind'); B.Str('allow_once');
  B.EndObject;
  B.BeginObject;
  B.Key('optionId'); B.Str('allow_always');
  B.Key('name'); B.Str('Always allow');
  B.Key('kind'); B.Str('allow_always');
  B.EndObject;
  B.BeginObject;
  B.Key('optionId'); B.Str('reject_once');
  B.Key('name'); B.Str('Reject');
  B.Key('kind'); B.Str('reject_once');
  B.EndObject;
  B.EndArray;
  B.EndObject;
  B.EndObject;
  WriteLine(B.ToString);
end;

function TAcpServer.Ask(const ASessionId, AToolName, AReason: string;
  out AApproved, AAlways: Boolean; out AFeedback, AErr: string): Boolean;
var
  LOutcome: string;
  LWoke: Boolean;
  LReqId: Int64;
begin
  Result := False;
  AApproved := False;
  AAlways := False;
  AFeedback := '';
  AErr := '';
  FJobsMu.Acquire;
  try
    if FStopping then
    begin
      AErr := 'server is shutting down';
      Exit;
    end;
    if (FActivePromptJob <> nil) and
      (FActivePromptJob.SessionId = ASessionId) and
      FActivePromptJob.CancelEvent.IsSet then
      Exit(True);
    FPendingMu.Acquire;
    try
      Inc(FNextReqId);
      LReqId := FNextReqId;
      FPendingId := LReqId;
      FPendingSessionId := ASessionId;
      FPendingDone := False;
      FPendingOutcome := '';
      FPendingErr := '';
      FPendingEvent := Event(True);
    finally
      FPendingMu.Release;
    end;
    WritePermissionRequest(LReqId, ASessionId, AToolName, AReason);
  finally
    FJobsMu.Release;
  end;
  LWoke := FPendingEvent.WaitTimeout(FPermissionTimeoutMs * 1000000);
  FPendingMu.Acquire;
  try
    if (not LWoke) or (not FPendingDone) then
    begin
      FPendingId := 0;
      FPendingSessionId := '';
      AErr := 'permission request timed out';
      Exit;
    end;
    FPendingId := 0;
    FPendingSessionId := '';
    LOutcome := FPendingOutcome;
    if LOutcome = 'error' then
    begin
      AErr := FPendingErr;
      if AErr = '' then
        AErr := 'permission request failed';
      Exit;
    end;
  finally
    FPendingMu.Release;
  end;
  if LOutcome = 'allow_once' then
  begin
    AApproved := True;
    Result := True;
  end
  else if LOutcome = 'allow_always' then
  begin
    AApproved := True;
    AAlways := True;
    Result := True;
  end
  else if (LOutcome = 'reject_once') or (LOutcome = 'cancelled') then
    Result := True
  else
  begin
    AErr := 'unexpected permission outcome: ' + LOutcome;
  end;
end;

procedure TAcpServer.HandleClientResponse(const ADoc: IJsonDocument);
var
  Root, IdV, ResV, ErrV, OutcomeV, KindV, OptV, MsgV: TJsonValue;
  LId: Int64;
  LOutcome, LErr: string;
begin
  Root := ADoc.Root;
  IdV := Root.ObjectGet('id');
  if (not IdV.IsValid) or (IdV.Kind <> jnkInt) then
    Exit;
  LId := IdV.AsInt;
  LOutcome := '';
  LErr := '';
  ErrV := Root.ObjectGet('error');
  ResV := Root.ObjectGet('result');
  if ErrV.IsValid and ErrV.IsObject then
  begin
    LOutcome := 'error';
    MsgV := ErrV.ObjectGet('message');
    if MsgV.IsValid and (MsgV.Kind = jnkString) then
      LErr := MsgV.AsStr.ToString
    else
      LErr := 'permission request failed';
  end
  else if ResV.IsValid and ResV.IsObject then
  begin
    OutcomeV := ResV.ObjectGet('outcome');
    if OutcomeV.IsValid and OutcomeV.IsObject then
    begin
      KindV := OutcomeV.ObjectGet('outcome');
      if KindV.IsValid and (KindV.Kind = jnkString) then
      begin
        if KindV.AsStr.ToString = 'selected' then
        begin
          OptV := OutcomeV.ObjectGet('optionId');
          if OptV.IsValid and (OptV.Kind = jnkString) then
            LOutcome := OptV.AsStr.ToString
          else
            LOutcome := 'error';
        end
        else if KindV.AsStr.ToString = 'cancelled' then
          LOutcome := 'cancelled'
        else
          LOutcome := 'error';
      end;
    end;
  end
  else
    Exit;
  FPendingMu.Acquire;
  try
    if (FPendingId <> LId) or FPendingDone then
      Exit;
    FPendingDone := True;
    FPendingSessionId := '';
    FPendingOutcome := LOutcome;
    FPendingErr := LErr;
    if FPendingEvent <> nil then
      FPendingEvent.SetEvent;
  finally
    FPendingMu.Release;
  end;
end;

procedure TAcpServer.RunPromptJob(AJob: TAcpRequestJob);
var
  Stop, Err: string;
  Ok, Stopped: Boolean;
  B: IJsonBuilder;
begin
  Ok := False;
  try
    FJobsMu.Acquire;
    try
      Stopped := FStopping or AJob.CancelEvent.IsSet;
      if not Stopped then
        FActivePromptJob := AJob;
    finally
      FJobsMu.Release;
    end;
    FUpdateSessionId := AJob.SessionId;
    try
      if Stopped then
      begin
        Ok := True;
        Stop := 'cancelled';
      end
      else
        Ok := FHost.Prompt(AJob.SessionId, AJob.PayloadText, @EmitUpdate,
          AJob.CancelEvent, Stop, Err);
    finally
      FUpdateSessionId := '';
      if ReleaseSession(AJob) and Ok then
        Stop := 'cancelled';
    end;
    { No host access follows; close is safe once the response is received. }
    if Ok then
    begin
      if Stop = '' then
        Stop := 'end_turn';
      B := JsonBuilder(128);
      B.BeginObject;
      B.Key('stopReason'); B.Str(Stop);
      B.EndObject;
      WriteResult(AJob.RequestIdJson, B.ToString);
    end
    else
      WriteError(AJob.RequestIdJson, -32603, Err);
  finally
    { EOF drain includes writing the response, so the server stays alive. }
    EndJob(AJob);
  end;
end;

procedure TAcpServer.SubmitPromptJob(const ASessionId, AText,
  AReqIdJson: string; const AFrameBytes: SizeUInt);
var
  Job: TAcpJobProc;
  PromptJob: TAcpRequestJob;
  Code: Integer;
  Err: string;
begin
  if not BeginJob(ASessionId, AReqIdJson, ajPrompt, AFrameBytes,
    PromptJob, Code, Err) then
  begin
    WriteError(AReqIdJson, Code, Err);
    Exit;
  end;
  PromptJob.PayloadText := AText;
  if FExecutor = nil then
  begin
    RunPromptJob(PromptJob);
    Exit;
  end;
  Job := procedure
    begin
      RunPromptJob(PromptJob);
    end;
  try
    FExecutor.Submit(Job);
  except
    ReleaseSession(PromptJob);
    EndJob(PromptJob);
    raise;
  end;
end;

procedure TAcpServer.RunLoadJob(AJob: TAcpRequestJob);
var
  Ok: Boolean;
  Err: string;
  Code: Integer;
begin
  Ok := False;
  Err := '';
  Code := -32602;
  try
    try
      try
        if not AJob.CancelEvent.IsSet then
          Ok := FHost.LoadSession(AJob.SessionId, AJob.PayloadCwd,
            AJob.Kind = ajLoad, AJob.Control, Err);
      except
        on E: TObject do
        begin
          Code := -32603;
          Err := CurrentExceptionMessage;
        end;
      end;
    finally
      ReleaseSession(AJob);
    end;
    if AJob.CancelEvent.IsSet then
      WriteError(AJob.RequestIdJson, -32800, 'request cancelled')
    else if Ok then
      WriteResult(AJob.RequestIdJson, '{}')
    else
      WriteError(AJob.RequestIdJson, Code, Err);
  finally
    EndJob(AJob);
  end;
end;

procedure TAcpServer.SubmitLoadJob(const ASessionId, ACwd, AReqIdJson: string;
  const AFrameBytes: SizeUInt; AReplay: Boolean);
var
  Job: TAcpRequestJob;
  Proc: TAcpJobProc;
  Kind: TAcpJobKind;
  Code: Integer;
  Err: string;
begin
  if AReplay then Kind := ajLoad else Kind := ajResume;
  if not BeginJob(ASessionId, AReqIdJson, Kind, AFrameBytes,
    Job, Code, Err) then
  begin
    WriteError(AReqIdJson, Code, Err);
    Exit;
  end;
  Job.PayloadCwd := ACwd;
  if FExecutor = nil then
  begin
    RunLoadJob(Job);
    Exit;
  end;
  Proc := procedure
    begin
      RunLoadJob(Job);
    end;
  try
    FExecutor.Submit(Proc);
  except
    on E: TObject do
    begin
      Err := CurrentExceptionMessage;
      ReleaseSession(Job);
      try
        WriteError(AReqIdJson, -32603, Err);
      finally
        EndJob(Job);
      end;
    end;
  end;
end;

function RequestIdJson(const ADoc: IJsonDocument): string;
var
  V: TJsonValue;
begin
  V := ADoc.Root.ObjectGet('id');
  if V.IsValid then
    Result := V.RawSlice.ToString
  else
    Result := 'null';
end;

function ParamsString(const ADoc: IJsonDocument; const AKey: string): string;
var
  P, V: TJsonValue;
begin
  Result := '';
  P := ADoc.Root.ObjectGet('params');
  if not (P.IsValid and P.IsObject) then
    Exit;
  V := P.ObjectGet(AKey);
  if V.IsValid and (V.Kind = jnkString) then
    Result := V.AsStr.ToString;
end;

function FirstPromptText(const ADoc: IJsonDocument): string;
var
  P, Prompt, Item, V: TJsonValue;
  I: Integer;
begin
  Result := '';
  P := ADoc.Root.ObjectGet('params');
  if not (P.IsValid and P.IsObject) then
    Exit;
  Prompt := P.ObjectGet('prompt');
  if not (Prompt.IsValid and Prompt.IsArray) then
    Exit;
  for I := 0 to Integer(Prompt.ArrayLen) - 1 do
  begin
    Item := Prompt.ArrayGet(UInt32(I));
    if not (Item.IsValid and Item.IsObject) then
      Continue;
    V := Item.ObjectGet('type');
    if (not V.IsValid) or (V.Kind <> jnkString) or (V.AsStr.ToString <> 'text') then
      Continue;
    V := Item.ObjectGet('text');
    if V.IsValid and (V.Kind = jnkString) then
    begin
      if Result <> '' then
        Result := Result + #10;
      Result := Result + V.AsStr.ToString;
    end;
  end;
end;

function TAcpServer.HandleRequest(const ADoc: IJsonDocument;
  const AIdJson: string; const AMethod: string;
  const AFrameBytes: SizeUInt): Boolean;
var
  Id, Cwd, Text, Err: string;
  B: IJsonBuilder;
begin
  Result := True;
  if AMethod = 'initialize' then
  begin
    B := JsonBuilder(256);
    B.BeginObject;
    B.Key('protocolVersion'); B.Int(1);
    B.Key('agentCapabilities'); B.BeginObject;
    B.Key('loadSession'); B.Bool(True);
    { Additive v2 capability; v1 clients ignore it when absent from their schema.
      session/resume is served by the same disk-load path as session/load. }
    B.Key('sessionCapabilities'); B.BeginObject;
    B.Key('resume'); B.BeginObject; B.EndObject;
    B.Key('close'); B.BeginObject; B.EndObject;
    B.Key('delete'); B.BeginObject; B.EndObject;
    B.EndObject;
    B.Key('promptCapabilities'); B.BeginObject;
    B.Key('image'); B.Bool(False);
    B.Key('audio'); B.Bool(False);
    B.Key('embeddedContext'); B.Bool(False);
    B.EndObject;
    B.EndObject;
    B.Key('authMethods'); B.BeginArray; B.EndArray;
    B.Key('agentInfo'); B.BeginObject;
    B.Key('name'); B.Str('code888');
    B.Key('version'); B.Str('0.3.0');
    B.EndObject;
    B.EndObject;
    WriteResult(AIdJson, B.ToString);
    Exit;
  end;

  if AMethod = 'session/new' then
  begin
    Cwd := ParamsString(ADoc, 'cwd');
    if Cwd = '' then
      Cwd := '.';
    if not FHost.NewSession(Cwd, Id, Err) then
    begin
      WriteError(AIdJson, -32602, Err);
      Exit;
    end;
    B := JsonBuilder(128);
    B.BeginObject;
    B.Key('sessionId'); B.Str(Id);
    B.EndObject;
    WriteResult(AIdJson, B.ToString);
    Exit;
  end;

  if (AMethod = 'session/load') or (AMethod = 'session/resume') then
  begin
    Id := ParamsString(ADoc, 'sessionId');
    Cwd := ParamsString(ADoc, 'cwd');
    if Id = '' then
    begin
      WriteError(AIdJson, -32602, 'sessionId is required');
      Exit;
    end;
    if Cwd = '' then
      Cwd := '.';
    if SessionBusy(Id) then
    begin
      WriteError(AIdJson, -32000, 'session is busy; wait for the pending request');
      Exit;
    end;
    SubmitLoadJob(Id, Cwd, AIdJson, AFrameBytes,
      AMethod = 'session/load');
    Exit;
  end;

  if AMethod = 'session/delete' then
  begin
    Id := ParamsString(ADoc, 'sessionId');
    if AIdJson = 'null' then
      WriteError(AIdJson, -32600, 'session/delete requires a request id')
    else if Id = '' then
      WriteError(AIdJson, -32602, 'sessionId is required')
    else if SessionBusy(Id) then
      WriteError(AIdJson, -32000, 'session is busy; wait for the pending request')
    else
      case FHost.DeleteSession(Id, Err) of
        adsDeleted: WriteResult(AIdJson, '{}');
        adsInvalid: WriteError(AIdJson, -32602, Err);
        adsBusy: WriteError(AIdJson, -32000, Err);
        adsFailed: WriteError(AIdJson, -32603, Err);
      end;
    Exit;
  end;

  if AMethod = 'session/close' then
  begin
    Id := ParamsString(ADoc, 'sessionId');
    if Id = '' then
      WriteError(AIdJson, -32602, 'sessionId is required')
    else if SessionBusy(Id) then
      WriteError(AIdJson, -32000, 'session is busy; wait for the pending request')
    else if not FHost.CloseSession(Id, Err) then
      WriteError(AIdJson, -32603, Err)
    else
      WriteResult(AIdJson, '{}');
    Exit;
  end;

  if AMethod = 'session/prompt' then
  begin
    Id := ParamsString(ADoc, 'sessionId');
    Text := FirstPromptText(ADoc);
    if Id = '' then
    begin
      WriteError(AIdJson, -32602, 'sessionId is required');
      Exit;
    end;
    if Text = '' then
    begin
      WriteError(AIdJson, -32602, 'prompt text is required');
      Exit;
    end;
    SubmitPromptJob(Id, Text, AIdJson, AFrameBytes);
    Exit;
  end;

  if AMethod = 'session/cancel' then
  begin
    Id := ParamsString(ADoc, 'sessionId');
    if Id <> '' then
    begin
      FJobsMu.Acquire;
      try
        CancelJobsLocked(Id);
      finally
        FJobsMu.Release;
      end;
    end;
    { ACP cancel is a notification: no response. }
    Exit;
  end;

  WriteError(AIdJson, -32601, 'method not found: ' + AMethod);
end;

function TAcpServer.HandleLine(const ALine: string;
  const AFrameBytes: SizeUInt): Boolean;
var
  Doc: IJsonDocument;
  Root, IdV, MethodV: TJsonValue;
  ParserInput: TStringView;
  ParserBudget: TBoundedAllocator;
  ParserAllocator: TMemAllocator;
  IdJson, Method: string;
  FrameBytes: SizeUInt;
begin
  Result := False;
  FrameBytes := AFrameBytes;
  if FrameBytes = 0 then
    FrameBytes := SizeUInt(Length(ALine))
  else if FrameBytes < SizeUInt(Length(ALine)) then
    raise ECore.Create('ACP input frame byte count is smaller than line');
  if FrameBytes > kAcpMaxFrameBytes then
    raise ECore.Create('ACP input frame exceeds 4 MiB limit');
  ParserInput := AcpJsonContentView(ALine);
  if ParserInput.Len = 0 then
    Exit;
  Result := True;
  ParserBudget := TBoundedAllocator.Create(DefaultAllocator,
    kAcpMaxParserAllocationBytes);
  ParserAllocator := ParserBudget;
  Doc := JsonParseWith(ParserInput, ParserAllocator);
  if Doc.HasError then
  begin
    if (ParserBudget.GetStats.RejectedCount > 0) or
      (Doc.Error.Message.ToString = 'out of memory') then
      WriteError('null', -32000, kAcpParserAllocationError)
    else
      WriteError('null', -32700, 'parse error');
    Exit;
  end;
  if not Doc.Root.IsObject then
  begin
    WriteError('null', -32700, 'parse error');
    Exit;
  end;
  Root := Doc.Root;
  MethodV := Root.ObjectGet('method');
  if not (MethodV.IsValid and (MethodV.Kind = jnkString)) then
  begin
    IdV := Root.ObjectGet('id');
    if IdV.IsValid and (Root.ObjectGet('result').IsValid or
      Root.ObjectGet('error').IsValid) then
    begin
      HandleClientResponse(Doc);
      Exit;
    end;
    WriteError(RequestIdJson(Doc), -32600, 'invalid request');
    Exit;
  end;
  Method := MethodV.AsStr.ToString;
  IdV := Root.ObjectGet('id');
  if not IdV.IsValid then
  begin
    { Notification. Only cancel is meaningful in this slice. }
    if Method = '$/cancel_request' then
      CancelRequest(AcpRequestKey(Root.ObjectGet('params').ObjectGet('requestId')))
    else if Method = 'session/cancel' then
    begin
      IdJson := ParamsString(Doc, 'sessionId');
      if IdJson <> '' then
      begin
        FJobsMu.Acquire;
        try
          CancelJobsLocked(IdJson);
        finally
          FJobsMu.Release;
        end;
      end;
    end;
    Exit;
  end;
  IdJson := RequestIdJson(Doc);
  if RequestPending(AcpRequestKey(IdV)) then
    WriteError(IdJson, -32600, 'request id is already pending')
  else
    HandleRequest(Doc, IdJson, Method, FrameBytes);
end;

end.
