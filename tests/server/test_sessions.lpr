program test_server_sessions;

{$I nextpas.core.settings.inc}

uses
  nextpas.core.thread.init,
  nextpas.core.base,
  nextpas.core.exception,
  nextpas.core.fs,
  nextpas.core.json,
  nextpas.core.json.value,
  nextpas.core.path,
  nextpas.core.sync,
  nextpas.core.test,
  nextpas.core.text.conv,
  nextpas.core.thread,
  nextpas.core.time,
  code888.config,
  code888.protocol,
  code888.provider,
  code888.provider.fake,
  code888.session,
  code888.runtime,
  code888.hooks,
  code888.server.agent,
  code888.server.conn,
  code888.server.daemon,
  code888.server.eventhub,
  code888.server.gate,
  code888.server.rpc,
  code888.server.transport,
  code888.server.sessions;

var
  T: TTestSuite;
  RuntimeDrops: Integer;

type
  TTrackedRuntime = class(TRuntime)
    destructor Destroy; override;
  end;

destructor TTrackedRuntime.Destroy;
begin
  Inc(RuntimeDrops);
  inherited Destroy;
end;

function BuildPayload(const Registry: IServerSessionRegistry;
  const Id, Root: string; Tracked: Boolean = False): IServerSessionPayload;
var
  S: TSession;
  R: TRuntime;
  H: THookRegistry;
begin
  S := nil;
  R := nil;
  H := nil;
  try
    S := TSession.Create(Id, Root);
    if Tracked then
      R := TTrackedRuntime.Create
    else
      R := TRuntime.Create;
    H := THookRegistry.Create;
    R.BindSession(S, False);
    Result := Registry.AdoptPayload(S, R, H);
    CheckTrue((S = nil) and (R = nil) and (H = nil), 'payload takes ownership once');
  finally
    R.Free;
    S.Free;
    H.Free;
  end;
end;

procedure TestSharedOwnerIdentity;
var
  Registry: IServerSessionRegistry;
  Options: TServerSessionOptions;
  A, B: IServerSessionOwner;
  Calls: Integer;
begin
  Options := Default(TServerSessionOptions);
  Registry := NewServerSessionRegistry('owner-home', Options);
  Calls := 0;
  A := Registry.AcquireOrCreate('same', '/one',
    function: IServerSessionPayload
    begin
      Inc(Calls);
      Result := BuildPayload(Registry, 'same', '/one');
    end);
  B := Registry.AcquireOrCreate('same', '/one',
    function: IServerSessionPayload
    begin
      raise ECore.Create('duplicate builder must not execute');
      Result := nil;
    end);
  CheckTrue((A <> nil) and (A = B), 'same identity has one owner');
  CheckEqual(1, Calls, 'one builder');
  CheckEqual(1, Registry.Count, 'one registry slot');
  A := nil;
  A := Registry.AcquireExisting('same');
  CheckTrue(A = B, 'connection lease release does not remove owner');
  CheckTrue(Registry.AcquireExisting('absent') = nil, 'lookup never creates');
end;

procedure TestRootConflictFailsClosed;
var
  Registry: IServerSessionRegistry;
  Options: TServerSessionOptions;
  A: IServerSessionOwner;
  Raised: Boolean;
begin
  Options := Default(TServerSessionOptions);
  Registry := NewServerSessionRegistry('owner-home', Options);
  A := Registry.AcquireOrCreate('same', '/one',
    function: IServerSessionPayload
    begin
      Result := BuildPayload(Registry, 'same', '/one');
    end);
  Raised := False;
  try
    Registry.AcquireOrCreate('same', '/two',
      function: IServerSessionPayload
      begin
        raise ECore.Create('conflicting builder must not execute');
        Result := nil;
      end);
  except
    on E: ESessionError do
      Raised := True;
  end;
  CheckTrue(Raised, 'same bare id cannot alias a different workspace');
  CheckEqual('/one', A.Root, 'original identity unchanged');
  CheckEqual(1, Registry.Count, 'conflict does not add owner');
end;

procedure TestFailedClaimCanRetry;
var
  Registry: IServerSessionRegistry;
  Options: TServerSessionOptions;
  A: IServerSessionOwner;
  Raised: Boolean;
begin
  Options := Default(TServerSessionOptions);
  Registry := NewServerSessionRegistry('owner-home', Options);
  Raised := False;
  try
    Registry.AcquireOrCreate('retry', '/one',
      function: IServerSessionPayload
      begin
        raise ESessionError.Create('builder failure');
        Result := nil;
      end);
  except
    on E: ESessionError do
      Raised := Pos('builder failure', E.Message) > 0;
  end;
  CheckTrue(Raised, 'original builder failure retained');
  CheckEqual(0, Registry.Count, 'failed claim releases capacity');
  A := Registry.AcquireOrCreate('retry', '/one',
    function: IServerSessionPayload
    begin
      Result := BuildPayload(Registry, 'retry', '/one');
    end);
  CheckTrue(A <> nil, 'retry creates valid owner');
end;

procedure TestOperationOwnsRuntimeWindow;
var
  Registry: IServerSessionRegistry;
  Options: TServerSessionOptions;
  A: IServerSessionOwner;
  Op, Other: IServerSessionOperation;
  Target: IGateCancelTarget;
begin
  Options := Default(TServerSessionOptions);
  Registry := NewServerSessionRegistry('owner-home', Options);
  A := Registry.AcquireOrCreate('active', '/one',
    function: IServerSessionPayload
    begin
      Result := BuildPayload(Registry, 'active', '/one');
    end);
  CheckTrue(A.TryBeginOperation(Op), 'first operation admitted');
  Op.LockForExecution;
  CheckFalse(A.TryBeginOperation(Other), 'runtime cannot overlap operations');
  Target := Op.CancelTarget;
  Op := nil;
  CheckTrue(A.IsBusy, 'cancel snapshot reference keeps execution window reserved');
  Target.RequestCancel;
  Target := nil;
  CheckFalse(A.IsBusy, 'last operation reference returns runtime slot');
  CheckTrue(A.TryBeginOperation(Other), 'next operation after final release');
  Registry.BeginShutdown;
  CheckFalse(Registry.WaitQuiescent(0), 'shutdown sees operation lease');
  Other := nil;
  CheckTrue(Registry.WaitQuiescent(1000000000), 'shutdown drains released lease');
  CheckFalse(A.TryBeginOperation(Op), 'shutdown refuses new execution');
end;

procedure CreatePayloadLease(out P: IServerSessionPayload);
var
  Registry: IServerSessionRegistry;
  Options: TServerSessionOptions;
  A: IServerSessionOwner;
begin
  Options := Default(TServerSessionOptions);
  Registry := NewServerSessionRegistry('owner-home', Options);
  A := Registry.AcquireOrCreate('lifetime', '/one',
    function: IServerSessionPayload
    begin
      Result := BuildPayload(Registry, 'lifetime', '/one', True);
    end);
  P := A.Payload;
  P.Session.RecordMessage(MakeTextMessage('m1', mrUser, 'retained'), 'test');
  CheckEqual(Int64(1), A.EventCount, 'known waterline includes own append');
  A := nil;
  CheckEqual(0, RuntimeDrops, 'registry still owns resources');
  { End this lexical scope too: anonymous-builder interface temporaries may
    keep their captured registry alive until the caller frame is finalized. }
end;

procedure TestPayloadLifetimeAndKnownEvents;
var
  P: IServerSessionPayload;
begin
  RuntimeDrops := 0;
  CreatePayloadLease(P);
  CheckEqual(0, RuntimeDrops, 'pinned payload survives registry release');
  P.Session.RecordMessage(MakeTextMessage('m2', mrUser, 'after close'), 'test');
  CheckEqual(2, P.Session.MessageCount, 'observer does not dereference a freed connection');
  P := nil;
  CheckEqual(1, RuntimeDrops, 'runtime freed exactly once');
end;

procedure RaiseEventRoute(const AId, AKind, APayload: string);
begin
  raise ECore.Create('broken event consumer');
end;

procedure TestMirrorFailureCannotUndoAppend;
var
  Registry: IServerSessionRegistry;
  Options: TServerSessionOptions;
  A: IServerSessionOwner;
begin
  Options := Default(TServerSessionOptions);
  Registry := NewServerSessionRegistry('owner-home', Options, @RaiseEventRoute);
  A := Registry.AcquireOrCreate('mirror', '/one',
    function: IServerSessionPayload
    begin
      Result := BuildPayload(Registry, 'mirror', '/one');
    end);
  A.Payload.Session.RecordMessage(MakeTextMessage('m', mrUser, 'committed'), 'test');
  CheckEqual(Int64(1), A.EventCount, 'append remains successful');
  CheckEqual(Int64(1), Registry.EventFailures, 'failed mirror is observable');
end;

type
  { Each integration case owns a fresh home, canonical daemon options and two
    independent connection objects. No global provider registration or pumps. }
  TAgentSessionFixture = class
  public
    Home, Root, OtherRoot: string;
    Config: TConfig;
    Gates: TSessionGateTable;
    Hub: TEventHub;
    Registry: IServerSessionRegistry;
    A, B: TAgentServer;
    constructor Create;
    destructor Destroy; override;
  end;
  TAgentSessionCase = procedure(F: TAgentSessionFixture);

constructor TAgentSessionFixture.Create;
var
  Options: TServerSessionOptions;
  ConfigPath: string;
begin
  inherited Create;
  Home := TempDir('', 'code888-mc12-sessions-');
  Root := PathJoin2(Home, 'workspace-a');
  OtherRoot := PathJoin2(Home, 'workspace-b');
  MkdirAll(Root, PermDirDefault);
  MkdirAll(OtherRoot, PermDirDefault);
  ConfigPath := PathJoin2(Home, 'daemon.toml');
  WriteFileText(ConfigPath, 'permission.profile = "read-only"'#10 +
    'tools.sandbox = "none"'#10, PermDefault);
  Config := TConfig.Create(ConfigPath);
  Gates := TSessionGateTable.Create;
  Hub := TEventHub.Create;
  Options := Default(TServerSessionOptions);
  Options.Gates := Gates;
  Options.Config := Config;
  Options.ProviderOverride := TFakeProvider.Create('mc12-shared-reply');
  Options.ToolsEnabled := False;
  Options.EventHub := Hub;
  Registry := NewServerSessionRegistry(Home, Options);
  A := TAgentServer.Create(Home, nil, nil, nil, '', nil, nil, nil, Registry);
  B := TAgentServer.Create(Home, nil, nil, nil, '', nil, nil, nil, Registry);
end;

destructor TAgentSessionFixture.Destroy;
begin
  A.Free;
  B.Free;
  Registry := nil;
  Hub.Free;
  Gates.Free;
  Config.Free;
  if Home <> '' then RemoveAll(Home);
  inherited Destroy;
end;

procedure RunAgentSessionCase(ACase: TAgentSessionCase);
var
  Fixture: TAgentSessionFixture;
  Home: string;
begin
  Fixture := TAgentSessionFixture.Create;
  Home := Fixture.Home;
  try
    { Interface-return temporaries belong to ACase's frame. Finalize all of
      them before fixture teardown, including any last session meta flush. }
    ACase(Fixture);
  finally
    Fixture.Free;
  end;
  CheckFalse(Exists(Home), 'private session home removed after payload finalization');
end;

{ Same direct Handle fixture used by test_agent's narrow reload gates. The
  response is separate from hook notifications, so no frame-skipping heuristic. }
function SessionRpc(AServer: TAgentServer; const AMethod,
  AParams: string): TJsonRpcMessage;
var
  HasResponse, Stop: Boolean;
begin
  Result := Default(TJsonRpcMessage);
  HasResponse := False;
  Stop := False;
  AServer.Handle(MakeJsonRpcRequest('mc12', AMethod, AParams),
    Result, HasResponse, Stop);
  CheckTrue(HasResponse, AMethod + ' responds');
  CheckFalse(Stop, AMethod + ' does not stop daemon');
  CheckEqual('mc12', Result.IdStr, AMethod + ' keeps request identity');
end;

function SessionResult(AServer: TAgentServer; const AMethod,
  AParams: string): IJsonDocument;
var
  Reply: TJsonRpcMessage;
begin
  Reply := SessionRpc(AServer, AMethod, AParams);
  CheckTrue(Reply.Kind = rkResult,
    AMethod + ': ' + EncodeJsonRpcMessage(Reply));
  Result := JsonParse(Reply.Result);
  CheckTrue(Result <> nil, AMethod + ' result is JSON');
end;

procedure CreateAgentSession(F: TAgentSessionFixture; const AId: string);
var
  Doc: IJsonDocument;
begin
  Doc := SessionResult(F.A, 'code888/session/create',
    '{"id":"' + AId + '","root":"' + F.Root + '"}');
  CheckEqual(AId, Doc.Root.ObjectGet('id').AsStr.ToString, 'created id');
  CheckTrue(F.Registry.AcquireExisting(AId) <> nil,
    'agent creation installs owner in shared registry');
end;

procedure CheckSharedRuntime(F: TAgentSessionFixture; const AId: string;
  const AOwner: IServerSessionOwner; ARuntime: TRuntime);
var
  Current: IServerSessionOwner;
begin
  Current := F.Registry.AcquireExisting(AId);
  CheckTrue(Current = AOwner, 'registry retains the original owner');
  CheckTrue(Current.Payload.Runtime = ARuntime, 'original runtime retained');
  CheckEqual(1, F.Registry.Count, 'only one owner for id');
  if F.A <> nil then CheckEqual(0, F.A.ReloadCount, 'A never reloads own events');
  if F.B <> nil then CheckEqual(0, F.B.ReloadCount, 'B never rebuilds shared runtime');
end;

procedure ExerciseAgentOwnerSurvivesConnection(F: TAgentSessionFixture);
var
  Owner: IServerSessionOwner;
  Runtime: TRuntime;
  Doc: IJsonDocument;
  Reply: TJsonRpcMessage;
begin
  try
    CreateAgentSession(F, 'survives');
    Owner := F.Registry.AcquireExisting('survives');
    Runtime := Owner.Payload.Runtime;
    F.A.Free;
    F.A := nil;
    CheckSharedRuntime(F, 'survives', Owner, Runtime);

    { Unknown ids must remain absent; an auto-create fallback cannot pass. }
    Reply := SessionRpc(F.B, 'code888/turn/run',
      '{"sessionId":"missing","text":"must not create"}');
    CheckTrue(Reply.Kind = rkError, 'unknown turn remains an error');
    CheckEqual(JSONRPC_INVALID_PARAMS, Reply.Error.Code, 'unknown id error code');
    CheckTrue(F.Registry.AcquireExisting('missing') = nil, 'unknown id not inserted');

    Doc := SessionResult(F.B, 'code888/turn/run',
      '{"sessionId":"survives","text":"after A is freed"}');
    CheckEqual('mc12-shared-reply',
      Doc.Root.ObjectGet('assistant').AsStr.ToString, 'canonical registry provider runs');
    CheckSharedRuntime(F, 'survives', Owner, Runtime);
    CheckEqual('read-only', Owner.Payload.Session.SandboxProfile,
      'canonical registry config applied despite nil connection config');
    Doc := SessionResult(F.B, 'code888/turn/cancel', '{"sessionId":"survives"}');
    Doc := SessionResult(F.B, 'code888/state/get', '{"sessionId":"survives"}');
    CheckEqual('Cancelled', Doc.Root.ObjectGet('state').AsStr.ToString,
      'state reads the original runtime after connection teardown');
    CheckTrue(Doc.Root.ObjectGet('messages').AsInt >= 2, 'turn history retained');
    CheckSharedRuntime(F, 'survives', Owner, Runtime);
  finally
    Owner := nil;
  end;
end;

function CountDiskEntries(const ADirectory: string): Integer;
var
  Entries: TDirEntryArray;
  I: Integer;
begin
  Result := 0;
  Entries := ReadDir(ADirectory);
  for I := 0 to High(Entries) do
  begin
    if (Entries[I].Name = '.') or (Entries[I].Name = '..') then Continue;
    Inc(Result);
    if Entries[I].IsDir then
      Inc(Result, CountDiskEntries(PathJoin2(ADirectory, Entries[I].Name)));
  end;
end;

procedure ExerciseAgentRootConflictPreservesOwnerAndDisk(F: TAgentSessionFixture);
var
  Owner: IServerSessionOwner;
  Runtime: TRuntime;
  Reply: TJsonRpcMessage;
  PersistDir, WalBefore, MetaBefore: string;
  EntriesBefore: Integer;
  EventsBefore: Int64;
begin
  try
    CreateAgentSession(F, 'root-conflict');
    Owner := F.Registry.AcquireExisting('root-conflict');
    Runtime := Owner.Payload.Runtime;
    Owner.Payload.Session.RecordMessage(
      MakeTextMessage('root-baseline', mrUser, 'original workspace history'), 'test');
    Owner.Payload.Session.FlushPersist;
    PersistDir := Owner.Payload.Session.PersistDir;
    WalBefore := ReadFileTextVerbatim(PathJoin2(PersistDir, 'events.jsonl'));
    MetaBefore := ReadFileTextVerbatim(PathJoin2(PersistDir, 'meta.json'));
    EntriesBefore := CountDiskEntries(F.Home);
    EventsBefore := Owner.EventCount;
    CheckFalse(Exists(SessionPersistPath(F.Home, EncodeWorkspaceKey(F.OtherRoot),
      'root-conflict')), 'conflicting workspace starts absent');

    Reply := SessionRpc(F.B, 'code888/session/create',
      '{"id":"root-conflict","root":"' + F.OtherRoot + '"}');
    CheckTrue(Reply.Kind = rkError, 'same id with different root rejected');
    CheckEqual(JSONRPC_INVALID_PARAMS, Reply.Error.Code, 'root conflict error code');
    CheckEqual(F.Root, Owner.Root, 'owner root not rebound');
    CheckEqual(F.Root, Owner.Payload.Session.Root, 'payload root not rebound');
    CheckSharedRuntime(F, 'root-conflict', Owner, Runtime);
    CheckEqual(EventsBefore, Owner.EventCount, 'rejected create appends no event');
    CheckEqual(EntriesBefore, CountDiskEntries(F.Home), 'rejected create adds no disk entries');
    CheckEqual(WalBefore, ReadFileTextVerbatim(PathJoin2(PersistDir, 'events.jsonl')),
      'original WAL bytes unchanged');
    CheckEqual(MetaBefore, ReadFileTextVerbatim(PathJoin2(PersistDir, 'meta.json')),
      'original metadata bytes unchanged');
    CheckFalse(Exists(PathJoinN([F.Home, 'sessions', EncodeWorkspaceKey(F.OtherRoot)])),
      'root conflict rejected before creating a workspace bucket');
  finally
    Owner := nil;
  end;
end;

procedure ExerciseAgentTwoLoadsKeepRuntime(F: TAgentSessionFixture);
var
  Seed: TSession;
  Owner: IServerSessionOwner;
  Runtime: TRuntime;
  Doc: IJsonDocument;
  EventsBefore, CursorBefore: Int64;
begin
  try
    { Start on disk, so this exercises the load builder as well as attach. }
    Seed := CreatePersistedSession(F.Home, F.Root, 'loaded');
    try
      Seed.RecordMessage(MakeTextMessage('seed', mrUser, 'disk history'), 'test');
      Seed.FlushPersist;
    finally
      Seed.Free;
    end;
    CheckEqual(0, F.Registry.Count, 'disk seed has no in-memory owner');
    Doc := SessionResult(F.A, 'code888/session/load', '{"id":"loaded"}');
    CheckEqual('loaded', Doc.Root.ObjectGet('id').AsStr.ToString, 'A loads disk id');
    Owner := F.Registry.AcquireExisting('loaded');
    CheckTrue(Owner <> nil, 'first load installs shared owner');
    Runtime := Owner.Payload.Runtime;
    EventsBefore := Owner.EventCount;
    CursorBefore := F.Hub.CursorOf('loaded');
    Doc := SessionResult(F.B, 'code888/session/load', '{"id":"loaded"}');
    CheckEqual('loaded', Doc.Root.ObjectGet('id').AsStr.ToString, 'B loads same id');
    Doc := SessionResult(F.A, 'code888/session/load', '{"id":"loaded"}');
    CheckSharedRuntime(F, 'loaded', Owner, Runtime);
    CheckEqual(EventsBefore, Owner.EventCount, 'repeat loads add no bind events');
    CheckEqual(CursorBefore, F.Hub.CursorOf('loaded'), 'loads do not republish history');
    CheckEqual(0, F.B.CreateSlowPaths, 'second connection attaches without builder');
    CheckEqual(1, Owner.Payload.Session.MessageCount, 'disk history loaded once');
  finally
    Owner := nil;
  end;
end;

procedure ExerciseAgentOwnAppendDoesNotReload(F: TAgentSessionFixture);
var
  Owner: IServerSessionOwner;
  Runtime: TRuntime;
  Doc: IJsonDocument;
  EventsBefore: Int64;
begin
  try
    CreateAgentSession(F, 'own-append');
    Owner := F.Registry.AcquireExisting('own-append');
    Runtime := Owner.Payload.Runtime;
    Doc := SessionResult(F.B, 'code888/session/load', '{"id":"own-append"}');
    EventsBefore := Owner.EventCount;
    Owner.Payload.Session.RecordMessage(
      MakeTextMessage('own-message', mrUser, 'owner append'), 'test');
    Owner.Payload.Session.FlushPersist;
    CheckEqual(EventsBefore + 1, Owner.EventCount, 'owner waterline advances on direct append');
    CheckEqual(Owner.EventCount, F.A.LoadedEventsOf('own-append'), 'A sees owner waterline');
    CheckEqual(Owner.EventCount, F.B.LoadedEventsOf('own-append'), 'B sees owner waterline');
    Doc := SessionResult(F.A, 'code888/turn/run',
      '{"sessionId":"own-append","text":"first turn"}');
    CheckSharedRuntime(F, 'own-append', Owner, Runtime);
    Doc := SessionResult(F.B, 'code888/turn/run',
      '{"sessionId":"own-append","text":"second connection turn"}');
    CheckEqual('mc12-shared-reply', Doc.Root.ObjectGet('assistant').AsStr.ToString,
      'B executes against the same provider and history');
    CheckSharedRuntime(F, 'own-append', Owner, Runtime);
    CheckTrue(Owner.Payload.Session.MessageCount >= 5, 'both turns retain owner history');
  finally
    Owner := nil;
  end;
end;

procedure ExerciseAgentTrimmedWindowDoesNotReload(F: TAgentSessionFixture);
const
  AppendCount = 2305; { Cross both the 2000-event cap and its 256-event trim slack. }
var
  Owner: IServerSessionOwner;
  Runtime: TRuntime;
  Doc: IJsonDocument;
  I: Integer;
  EventsBefore: Int64;
begin
  try
    CreateAgentSession(F, 'trimmed');
    Owner := F.Registry.AcquireExisting('trimmed');
    Runtime := Owner.Payload.Runtime;
    Doc := SessionResult(F.B, 'code888/session/load', '{"id":"trimmed"}');
    EventsBefore := Owner.EventCount;
    for I := 1 to AppendCount do
      Owner.Payload.Session.AppendEvent(MakeSessionStateEvent(
        'window-' + IntToStr(I), '2026-11-20T00:00:00', 'test', '{}'));
    Owner.Payload.Session.FlushPersist;
    CheckEqual(EventsBefore + AppendCount, Owner.EventCount, 'full waterline includes all appends');
    CheckTrue(Owner.Payload.Session.EventCount < Owner.EventCount,
      'fixture actually trimmed the in-memory event window');
    CheckEqual(Owner.EventCount, Int64(CountEventLinesOnDisk(F.Home,
      EncodeWorkspaceKey(F.Root), 'trimmed')), 'waterline equals full WAL, not memory window');
    Doc := SessionResult(F.B, 'code888/turn/run',
      '{"sessionId":"trimmed","text":"after window trimmed"}');
    CheckEqual('mc12-shared-reply', Doc.Root.ObjectGet('assistant').AsStr.ToString,
      'turn succeeds after trimming');
    CheckSharedRuntime(F, 'trimmed', Owner, Runtime);
    Doc := SessionResult(F.A, 'code888/state/get', '{"sessionId":"trimmed"}');
    CheckSharedRuntime(F, 'trimmed', Owner, Runtime);
  finally
    Owner := nil;
  end;
end;

procedure ExerciseAgentPersistentEventsPublishedOnce(F: TAgentSessionFixture);
var
  Owner: IServerSessionOwner;
  Doc: IJsonDocument;
  Events: TEventHubEvents;
  BeforeSeq, BeforeEvents: Int64;
  Reset: Boolean;
  I: Integer;
begin
  try
    CreateAgentSession(F, 'publish-once');
    Owner := F.Registry.AcquireExisting('publish-once');
    Doc := SessionResult(F.B, 'code888/session/load', '{"id":"publish-once"}');
    CheckEqual('publish-once', Doc.Root.ObjectGet('id').AsStr.ToString,
      'second connection holds the same session before publication interval');
    { Baselines exclude BindSession / turn hooks. Only direct persistent appends
      occur inside this interval, with both connection leases still present. }
    BeforeSeq := F.Hub.CursorOf('publish-once');
    BeforeEvents := Owner.EventCount;
    for I := 1 to 3 do
    begin
      Owner.Payload.Session.RecordMessage(
        MakeTextMessage('publish-' + IntToStr(I), mrUser, 'one durable event'), 'test');
      CheckEqual(Int64(I), Owner.EventCount - BeforeEvents, 'exactly one append per message');
      CheckEqual(Owner.EventCount - BeforeEvents,
        F.Hub.CursorOf('publish-once') - BeforeSeq, 'one hub publication per durable append');
    end;
    CheckEqual(BeforeSeq + 3, F.Hub.Since('publish-once', BeforeSeq, 8, Events, Reset),
      'hub cursor advances exactly three times');
    CheckFalse(Reset, 'fresh append interval stays in hub window');
    CheckEqual(3, Length(Events), 'no duplicate publications from connection observers');
    for I := 0 to High(Events) do
      CheckEqual(BeforeSeq + I + 1, Events[I].Seq, 'publication order has no gaps');
    CheckEqual(Int64(0), F.Registry.EventFailures, 'mirror did not swallow a delivery failure');

    F.A.Free;
    F.A := nil;
    { Start a new interval after teardown, so a session_end hook cannot count. }
    BeforeSeq := F.Hub.CursorOf('publish-once');
    BeforeEvents := Owner.EventCount;
    Owner.Payload.Session.RecordMessage(
      MakeTextMessage('after-close', mrUser, 'observer outlives creator'), 'test');
    CheckEqual(Int64(1), Owner.EventCount - BeforeEvents, 'post-close append committed');
    CheckEqual(Int64(1), F.Hub.CursorOf('publish-once') - BeforeSeq,
      'owner publishes once after creator connection is freed');
  finally
    Owner := nil;
  end;
end;

const
  OperationWaitNs: Int64 = 5000000000;

type
  POperationProbe = ^TOperationProbe;
  TOperationProbe = record
    Owner: IServerSessionOwner;
    Payload: IServerSessionPayload;
    Target: IGateCancelTarget;
    Started, Proceed, Done: IEvent;
    Rejected: Boolean;
    Detail, UnexpectedError: string;
    ElapsedMs: QWord;
  end;

{ A wedged production lock cannot be recovered safely by freeing a live worker
  and its stack data. Fail the process on the explicit deadline instead. }
procedure RequireProbeSignal(const AEvent: IEvent; const ADescription: string);
begin
  if AEvent.WaitTimeout(OperationWaitNs) then Exit;
  WriteLn('FAIL: ' + ADescription + ' exceeded 5s operation deadline');
  Halt(1);
end;

procedure ReplaceAfterExecution(AData: Pointer);
var
  Probe: POperationProbe;
  Op: IServerSessionOperation;
  Original: IServerSessionPayload;
  StartedMs: QWord;
begin
  Probe := POperationProbe(AData);
  try
    try
      if not Probe^.Owner.TryBeginOperation(Op) then
        raise ECore.Create('execution probe could not acquire operation');
      { Control: a blanket refusal of every replacement must not pass the
        execution-stage gate. Both swaps are legal before execution begins. }
      Original := Probe^.Owner.Payload;
      Probe^.Owner.ReplacePayload(Probe^.Payload, Op);
      if Probe^.Owner.Payload <> Probe^.Payload then
        raise ECore.Create('pre-execution replacement was not installed');
      Probe^.Owner.ReplacePayload(Original, Op);
      Op.LockForExecution;
      StartedMs := GetTickCount64;
      try
        Probe^.Owner.ReplacePayload(Probe^.Payload, Op);
      except
        on E: ESessionError do
        begin
          Probe^.Rejected := True;
          Probe^.Detail := E.Message;
        end;
      end;
      Probe^.ElapsedMs := GetTickCount64 - StartedMs;
      Op := nil;
    except
      on E: Exception do Probe^.UnexpectedError := E.Message;
    end;
  finally
    Probe^.Done.SetEvent;
  end;
end;

procedure ExerciseExecutingOperationRejectsReplacement(F: TAgentSessionFixture);
var
  Probe: TOperationProbe;
  Original: IServerSessionPayload;
  Pool: IThreadPool;
begin
  Probe := Default(TOperationProbe);
  try
    CreateAgentSession(F, 'execution-phase');
    Probe.Owner := F.Registry.AcquireExisting('execution-phase');
    Original := Probe.Owner.Payload;
    Probe.Payload := BuildPayload(F.Registry, 'execution-phase', F.Root);
    Probe.Done := Event;
    Pool := ThreadPool(1);
    Pool.SubmitDirect(@Probe, @ReplaceAfterExecution);
    RequireProbeSignal(Probe.Done, 'ReplacePayload after LockForExecution');
    CheckTrue(Pool.WaitAllTimeout(OperationWaitNs), 'execution probe drained');
    CheckEqual('', Probe.UnexpectedError, 'execution probe has no unrelated exception');
    CheckTrue(Probe.Rejected, 'execution-stage replacement raises ESessionError');
    CheckTrue(Pos('execution', Probe.Detail) > 0,
      'execution-stage refusal names the forbidden phase');
    CheckTrue(Probe.ElapsedMs < 1000, 'replacement fails immediately instead of waiting for itself');
    CheckTrue(Probe.Owner.Payload = Original, 'refusal preserves original payload');
    CheckFalse(Probe.Owner.IsBusy, 'refused replacement still releases operation');
  finally
    if Pool <> nil then
    begin
      if not Pool.ShutdownTimeout(OperationWaitNs) then Halt(1);
      Pool := nil;
    end;
    Probe := Default(TOperationProbe);
    Original := nil;
  end;
end;

procedure ReleaseCancelSnapshot(AData: Pointer);
var
  Probe: POperationProbe;
begin
  Probe := POperationProbe(AData);
  try
    try
      Probe^.Started.SetEvent;
      if not Probe^.Proceed.WaitTimeout(OperationWaitNs) then
        raise ECore.Create('cancel snapshot release barrier timed out');
      Probe^.Target.RequestCancel;
      Probe^.Target := nil; { Final operation reference dies on this worker. }
    except
      on E: Exception do Probe^.UnexpectedError := E.Message;
    end;
  finally
    Probe^.Done.SetEvent;
  end;
end;

procedure AcquireExecutionSnapshot(const AOwner: IServerSessionOwner;
  out ATarget: IGateCancelTarget);
var
  Op: IServerSessionOperation;
begin
  CheckTrue(AOwner.TryBeginOperation(Op), 'initial operation acquired');
  Op.LockForExecution;
  ATarget := Op.CancelTarget;
  Op := nil;
  { FPC can retain the interface-return temporary until this frame ends. End
    this scope before the worker is allowed to own the final snapshot. }
end;

procedure ExerciseCancelSnapshotLastReleaseOnOtherThread(F: TAgentSessionFixture);
var
  Probe: TOperationProbe;
  NextOp: IServerSessionOperation;
  Pool: IThreadPool;
begin
  Probe := Default(TOperationProbe);
  try
    CreateAgentSession(F, 'cross-thread');
    Probe.Owner := F.Registry.AcquireExisting('cross-thread');
    Probe.Started := Event;
    Probe.Proceed := Event;
    Probe.Done := Event;
    { Main thread starts execution; worker performs the final release. }
    AcquireExecutionSnapshot(Probe.Owner, Probe.Target);
    Pool := ThreadPool(1);
    Pool.SubmitDirect(@Probe, @ReleaseCancelSnapshot);
    RequireProbeSignal(Probe.Started, 'cancel snapshot worker start');
    try
      CheckTrue(Probe.Owner.IsBusy, 'strong cancel snapshot retains busy window');
      CheckFalse(Probe.Owner.TryBeginOperation(NextOp), 'snapshot prevents overlapping operation');
      CheckFalse(F.Registry.WaitQuiescent(0), 'registry still accounts for retained operation');
    finally
      Probe.Proceed.SetEvent;
      RequireProbeSignal(Probe.Done, 'cross-thread final cancel snapshot release');
    end;
    CheckTrue(Pool.WaitAllTimeout(OperationWaitNs), 'cancel snapshot worker drained');
    CheckEqual('', Probe.UnexpectedError, 'cross-thread final release is safe');
    CheckTrue(Probe.Target = nil, 'worker dropped the final cancel snapshot');
    CheckFalse(Probe.Owner.IsBusy, 'busy window ends after worker releases last reference');
    CheckTrue(F.Registry.WaitQuiescent(OperationWaitNs), 'registry observes final operation release');
    CheckTrue(Probe.Owner.TryBeginOperation(NextOp), 'next operation admitted after cross-thread release');
    NextOp.LockForExecution;
    NextOp := nil;
    CheckTrue(F.Registry.WaitQuiescent(OperationWaitNs), 'next operation releases normally');
  finally
    if Probe.Proceed <> nil then Probe.Proceed.SetEvent;
    if Pool <> nil then
    begin
      if not Pool.ShutdownTimeout(OperationWaitNs) then Halt(1);
      Pool := nil;
    end;
    NextOp := nil;
    Probe := Default(TOperationProbe);
  end;
end;

procedure TestAgentOwnerSurvivesConnection;
begin
  RunAgentSessionCase(@ExerciseAgentOwnerSurvivesConnection);
end;

procedure TestAgentRootConflictPreservesOwnerAndDisk;
begin
  RunAgentSessionCase(@ExerciseAgentRootConflictPreservesOwnerAndDisk);
end;

procedure TestAgentTwoLoadsKeepRuntime;
begin
  RunAgentSessionCase(@ExerciseAgentTwoLoadsKeepRuntime);
end;

procedure TestAgentOwnAppendDoesNotReload;
begin
  RunAgentSessionCase(@ExerciseAgentOwnAppendDoesNotReload);
end;

procedure TestAgentTrimmedWindowDoesNotReload;
begin
  RunAgentSessionCase(@ExerciseAgentTrimmedWindowDoesNotReload);
end;

procedure TestAgentPersistentEventsPublishedOnce;
begin
  RunAgentSessionCase(@ExerciseAgentPersistentEventsPublishedOnce);
end;

procedure TestExecutingOperationRejectsReplacement;
begin
  RunAgentSessionCase(@ExerciseExecutingOperationRejectsReplacement);
end;

procedure TestCancelSnapshotLastReleaseOnOtherThread;
begin
  RunAgentSessionCase(@ExerciseCancelSnapshotLastReleaseOnOtherThread);
end;

type
  PCreatingSlotProbe = ^TCreatingSlotProbe;
  TCreatingSlotProbe = record
    Registry: IServerSessionRegistry;
    Id, Root: string;
    CountMu: INativeMutex;
    BuilderCalls: Integer;
    BuilderEntered, ReleaseBuilder, DuplicateBuilderEntered: IEvent;
    FailFirstBuilder: Boolean;
  end;
  PCreatingSlotWorker = ^TCreatingSlotWorker;
  TCreatingSlotWorker = record
    Probe: PCreatingSlotProbe;
    Primary: Boolean;
    Started, Done: IEvent;
    Owner: IServerSessionOwner;
    SessionFailed: Boolean;
    Detail, UnexpectedError: string;
  end;

const
  CreatingBuilderFailure = 'creating-slot builder failure';
  CreatingPendingWaitNs: Int64 = 100000000;

procedure CountCreatingBuilder(P: PCreatingSlotProbe);
begin
  P^.CountMu.Acquire;
  try
    Inc(P^.BuilderCalls);
  finally
    P^.CountMu.Release;
  end;
end;

function CreatingBuilderCount(P: PCreatingSlotProbe): Integer;
begin
  P^.CountMu.Acquire;
  try
    Result := P^.BuilderCalls;
  finally
    P^.CountMu.Release;
  end;
end;

function BuildCreatingPayload(P: PCreatingSlotProbe;
  APrimary: Boolean): IServerSessionPayload;
begin
  CountCreatingBuilder(P);
  if APrimary then
  begin
    { The slot has been claimed, but no payload exists until main opens this
      barrier. The contender must attach to this creating slot, not build. }
    P^.BuilderEntered.SetEvent;
    if not P^.ReleaseBuilder.WaitTimeout(OperationWaitNs) then
      raise ECore.Create('creating-slot builder release timed out');
    if P^.FailFirstBuilder then
      raise ESessionError.Create(CreatingBuilderFailure);
  end
  else
    P^.DuplicateBuilderEntered.SetEvent;
  Result := BuildPayload(P^.Registry, P^.Id, P^.Root);
end;

procedure AcquireCreatingSlot(AData: Pointer);
var
  Job: PCreatingSlotWorker;
  Builder: TServerSessionBuilder;
begin
  Job := PCreatingSlotWorker(AData);
  try
    try
      Builder := function: IServerSessionPayload
        begin
          Result := BuildCreatingPayload(Job^.Probe, Job^.Primary);
        end;
      Job^.Started.SetEvent;
      Job^.Owner := Job^.Probe^.Registry.AcquireOrCreate(
        Job^.Probe^.Id, Job^.Probe^.Root, Builder);
    except
      on E: ESessionError do
      begin
        Job^.SessionFailed := True;
        Job^.Detail := E.Message;
      end;
      on E: Exception do Job^.UnexpectedError := E.Message;
    end;
  finally
    Builder := nil;
    Job^.Done.SetEvent;
  end;
end;

procedure ExerciseCreatingSlot(F: TAgentSessionFixture; AFailFirst: Boolean);
var
  Probe: TCreatingSlotProbe;
  Jobs: array[0..1] of TCreatingSlotWorker;
  Pool: IThreadPool;
  ReadyOwners: TServerSessionOwners;
  Owner, RetryOwner: IServerSessionOwner;
  RetryBuilder: TServerSessionBuilder;
  P: PCreatingSlotProbe;
  I: Integer;
begin
  Probe := Default(TCreatingSlotProbe);
  Jobs[0] := Default(TCreatingSlotWorker);
  Jobs[1] := Default(TCreatingSlotWorker);
  P := @Probe;
  Probe.Registry := F.Registry;
  Probe.Id := 'creating-slot';
  Probe.Root := F.Root;
  Probe.CountMu := Mutex;
  Probe.BuilderEntered := Event;
  Probe.ReleaseBuilder := Event;
  Probe.DuplicateBuilderEntered := Event;
  Probe.FailFirstBuilder := AFailFirst;
  for I := 0 to High(Jobs) do
  begin
    Jobs[I].Probe := P;
    Jobs[I].Primary := I = 0;
    Jobs[I].Started := Event;
    Jobs[I].Done := Event;
  end;
  try
    CheckEqual(0, F.Registry.Count, 'creating fixture starts empty');
    Pool := ThreadPool(2);
    Pool.SubmitDirect(@Jobs[0], @AcquireCreatingSlot);
    CheckTrue(Probe.BuilderEntered.WaitTimeout(OperationWaitNs),
      'first builder reached the held creating barrier');
    try
      CheckEqual(1, CreatingBuilderCount(P), 'first builder entered exactly once');
      CheckEqual(1, F.Registry.Count, 'one creating slot is already reserved');
      ReadyOwners := F.Registry.SnapshotOwners;
      CheckEqual(0, Length(ReadyOwners), 'creating slot is not advertised as ready');

      Pool.SubmitDirect(@Jobs[1], @AcquireCreatingSlot);
      CheckTrue(Jobs[1].Started.WaitTimeout(OperationWaitNs),
        'second worker competes while the first builder is held');
      { A bounded negative wait observes premature return without sleeping.
        Primary remains behind its barrier throughout this interval. }
      CheckFalse(Jobs[1].Done.WaitTimeout(CreatingPendingWaitNs),
        'contender waits for creating slot readiness instead of returning early');
      CheckFalse(Probe.DuplicateBuilderEntered.WaitTimeout(0),
        'contender must not enter a second builder');
      CheckEqual(1, CreatingBuilderCount(P), 'contention still invokes only one builder');
      CheckEqual(1, F.Registry.Count, 'contention does not reserve another slot');
    finally
      Probe.ReleaseBuilder.SetEvent;
    end;

    for I := 0 to High(Jobs) do
      CheckTrue(Jobs[I].Done.WaitTimeout(OperationWaitNs),
        'creating worker ' + IntToStr(I) + ' finishes after builder release');
    CheckTrue(Pool.WaitAllTimeout(OperationWaitNs), 'both creating workers drained');
    for I := 0 to High(Jobs) do
      CheckEqual('', Jobs[I].UnexpectedError, 'worker has no unrelated exception');
    CheckEqual(1, CreatingBuilderCount(P), 'only primary builder ran across both workers');
    CheckTrue(F.Registry.WaitQuiescent(OperationWaitNs), 'creating claim releases work accounting');

    if AFailFirst then
    begin
      for I := 0 to High(Jobs) do
      begin
        CheckTrue(Jobs[I].SessionFailed, 'builder failure reaches creator and waiter');
        CheckTrue(Pos(CreatingBuilderFailure, Jobs[I].Detail) > 0,
          'creator and waiter preserve the failed builder reason');
        CheckTrue(Jobs[I].Owner = nil, 'failed creating claim returns no ready owner');
      end;
      CheckEqual(0, F.Registry.Count, 'failed creating slot removed after waking waiter');
      CheckTrue(F.Registry.AcquireExisting(Probe.Id) = nil,
        'failed id has no retained registry slot');
      RetryBuilder := function: IServerSessionPayload
        begin
          CountCreatingBuilder(P);
          Result := BuildPayload(P^.Registry, P^.Id, P^.Root);
        end;
      RetryOwner := F.Registry.AcquireOrCreate(Probe.Id, Probe.Root, RetryBuilder);
      RetryBuilder := nil;
      CheckTrue(RetryOwner <> nil, 'same id can be retried after concurrent failure');
      CheckEqual(2, CreatingBuilderCount(P), 'retry invokes one fresh builder');
      Owner := F.Registry.AcquireExisting(Probe.Id);
      CheckTrue(Owner = RetryOwner, 'retry installs the new canonical owner');
      CheckTrue(Owner.Payload.Runtime <> nil, 'retried owner has a valid runtime');
    end
    else
    begin
      for I := 0 to High(Jobs) do
      begin
        CheckFalse(Jobs[I].SessionFailed, 'successful creating claim has no session error');
        CheckTrue(Jobs[I].Owner <> nil, 'each competing worker acquires an owner');
      end;
      CheckTrue(Jobs[0].Owner = Jobs[1].Owner, 'both workers acquire the same owner');
      CheckTrue(Jobs[0].Owner.Payload.Runtime = Jobs[1].Owner.Payload.Runtime,
        'both workers acquire the same runtime');
      Owner := F.Registry.AcquireExisting(Probe.Id);
      CheckTrue(Owner = Jobs[0].Owner, 'registry retains the concurrently created owner');
    end;
    CheckEqual(1, F.Registry.Count, 'one canonical ready owner remains');
  finally
    { CheckTrue raises on timeout: always open the builder barrier before the
      bounded pool join, including failures before the contender was started. }
    Probe.ReleaseBuilder.SetEvent;
    RetryBuilder := nil;
    if Pool <> nil then
    begin
      if not Pool.ShutdownTimeout(OperationWaitNs) then
      begin
        WriteLn('FAIL: creating-slot workers exceeded 5s shutdown deadline');
        Halt(1);
      end;
      Pool := nil;
    end;
    Jobs[0] := Default(TCreatingSlotWorker);
    Jobs[1] := Default(TCreatingSlotWorker);
    Owner := nil;
    RetryOwner := nil;
    ReadyOwners := nil;
    Probe := Default(TCreatingSlotProbe);
  end;
end;

procedure ExerciseCreatingSlotSharesOwner(F: TAgentSessionFixture);
begin
  ExerciseCreatingSlot(F, False);
end;

procedure ExerciseCreatingSlotFailureWakesWaiter(F: TAgentSessionFixture);
begin
  ExerciseCreatingSlot(F, True);
end;

procedure TestCreatingSlotSharesOwner;
begin
  RunAgentSessionCase(@ExerciseCreatingSlotSharesOwner);
end;

procedure TestCreatingSlotFailureWakesWaiter;
begin
  RunAgentSessionCase(@ExerciseCreatingSlotFailureWakesWaiter);
end;

type
  PMachineDoneProbe = ^TMachineDoneProbe;
  TMachineDoneProbe = record
    Entered, Proceed, Exited: IEvent;
    Mu: INativeMutex;
    Calls: Integer;
    RaiseAfterRelease, Raised, TimedOut: Boolean;
  end;
  PMachineRpcJob = ^TMachineRpcJob;
  TMachineRpcJob = record
    Server: TAgentServer;
    Request, Reply: TJsonRpcMessage;
    Started, Done: IEvent;
    AsyncCall, AsyncHanded, HasResponse, Stop: Boolean;
    Error: string;
  end;
  TReleaseProbePump = class(TInterfacedObject, ILLMPumpSubmit)
  private
    FInner: ILLMPumpSubmit;
    FReleased: IEvent;
  public
    constructor Create(const AInner: ILLMPumpSubmit; const AReleased: IEvent);
    destructor Destroy; override;
    procedure Submit(AProc: TPumpProc; AData: Pointer);
  end;

constructor TReleaseProbePump.Create(const AInner: ILLMPumpSubmit;
  const AReleased: IEvent);
begin
  inherited Create;
  FInner := AInner;
  FReleased := AReleased;
end;

destructor TReleaseProbePump.Destroy;
begin
  FInner := nil;
  FReleased.SetEvent;
  inherited Destroy;
end;

procedure TReleaseProbePump.Submit(AProc: TPumpProc; AData: Pointer);
begin
  FInner.Submit(AProc, AData);
end;

var
  GMachineDoneProbe: PMachineDoneProbe;

const
  MachineDoneBarrierWaitNs: Int64 = 15000000000;
  MachinePollWaitNs: Int64 = 2000000;

{ SetTurnDoneHook accepts a global procedure. Its barrier runs inside the real
  TurnMachineDoneTramp, after response construction and before context cleanup. }
procedure HoldActualMachineDone(ALatencyMs: Int64);
var
  P: PMachineDoneProbe;
begin
  if ALatencyMs < 0 then
    raise ECore.Create('negative actual turn latency');
  P := GMachineDoneProbe;
  if P = nil then raise ECore.Create('actual done probe is not installed');
  P^.Mu.Acquire;
  try
    Inc(P^.Calls);
  finally
    P^.Mu.Release;
  end;
  P^.Entered.SetEvent;
  try
    if not P^.Proceed.WaitTimeout(MachineDoneBarrierWaitNs) then
    begin
      P^.Mu.Acquire;
      try P^.TimedOut := True; finally P^.Mu.Release; end;
      raise ECore.Create('actual done callback barrier timed out');
    end;
    if P^.RaiseAfterRelease then
    begin
      P^.Mu.Acquire;
      try P^.Raised := True; finally P^.Mu.Release; end;
      raise ECore.Create('mc12 intentional done metrics failure');
    end;
  finally
    P^.Exited.SetEvent;
  end;
end;

procedure RunMachineRpcJob(AData: Pointer);
var
  Job: PMachineRpcJob;
begin
  Job := PMachineRpcJob(AData);
  try
    try
      if Job^.Started <> nil then Job^.Started.SetEvent;
      if Job^.AsyncCall then
        Job^.Server.RunTurnAsync(Job^.Request, Job^.AsyncHanded)
      else
        Job^.Server.Handle(Job^.Request, Job^.Reply,
          Job^.HasResponse, Job^.Stop);
    except
      on E: Exception do Job^.Error := E.Message;
    end;
  finally
    Job^.Done.SetEvent;
  end;
end;

function TakeMachineResponse(const ASink: IConnSink; const AId: string;
  out AReply: TJsonRpcMessage): Boolean;
var
  Frame, Payload: string;
  I, PosInFrame: Integer;
  Fatal: Boolean;
  Decoded: TJsonRpcDecodeResult;
begin
  Result := False;
  AReply := Default(TJsonRpcMessage);
  for I := 1 to 128 do
  begin
    if not ASink.RecvFrameTimeout(Frame, 0) then Exit;
    PosInFrame := 1;
    if not TryReadFrame(Frame, PosInFrame, Payload, Fatal) then Continue;
    Decoded := DecodeJsonRpcMessage(Payload);
    if Decoded.Ok and (Decoded.Msg.Kind in [rkResult, rkError]) and
      (Decoded.Msg.IdStr = AId) then
    begin
      AReply := Decoded.Msg;
      Exit(True);
    end;
  end;
end;

function DrainMachineWork(F: TAgentSessionFixture;
  const APumpPool, ATurnPool: IThreadPool): Boolean;
var
  FirstTurnDrain, PumpDrain, LastTurnDrain, Quiet: Boolean;
begin
  { Keep both pools open while draining: a pump may still submit a continuation
    after the first turn-pool observation. Every wait has its own hard bound. }
  FirstTurnDrain := ATurnPool.WaitAllTimeout(OperationWaitNs);
  PumpDrain := APumpPool.WaitAllTimeout(OperationWaitNs);
  LastTurnDrain := ATurnPool.WaitAllTimeout(OperationWaitNs);
  Quiet := F.Registry.WaitQuiescent(OperationWaitNs);
  Result := FirstTurnDrain and PumpDrain and LastTurnDrain and Quiet and
    (F.A.InFlightCount = 0) and (F.B.InFlightCount = 0);
end;

procedure ExerciseActualDoneBarrier(F: TAgentSessionFixture; ARaiseDone: Boolean);
var
  Probe: TMachineDoneProbe;
  Jobs: array[0..2] of TMachineRpcJob;
  PumpPool, TurnPool: IThreadPool;
  Pump: ILLMPumpSubmit;
  Sink: IConnSink;
  Owner: IServerSessionOwner;
  Runtime: TRuntime;
  Reply: TJsonRpcMessage;
  Doc: IJsonDocument;
  LastMessage: TMessage;
  EventsBefore, ForcedBefore: Int64;
  MessagesBefore, I: Integer;
  StartedMs: QWord;
  Released, Clean: Boolean;
  PumpReleased: IEvent;
begin
  PumpReleased := Event;
  Probe := Default(TMachineDoneProbe);
  for I := 0 to High(Jobs) do Jobs[I] := Default(TMachineRpcJob);
  Probe.Mu := Mutex;
  Probe.Entered := Event;
  Probe.Proceed := Event;
  Probe.Exited := Event;
  Probe.RaiseAfterRelease := ARaiseDone;
  try
    CreateAgentSession(F, 'actual-done');
    Owner := F.Registry.AcquireExisting('actual-done');
    Runtime := Owner.Payload.Runtime;
    PumpPool := ThreadPool(1);
    TurnPool := ThreadPool(2);
    Pump := TReleaseProbePump.Create(NewPoolPump(PumpPool), PumpReleased);
    Sink := TConnSink.Create(4, False, True);
    for I := 1 to 3 do
      CheckTrue(Sink.TryEnqueue(FramePayload(EncodeJsonRpcMessage(
        MakeJsonRpcNotification('code888/event', '{}')))),
        'actual machine fixture fills the data allowance');
    F.A.SetAsyncPump(Pump, TurnPool);
    F.B.SetAsyncPump(Pump, TurnPool);
    F.A.SetSink(Sink);
    F.B.SetSink(Sink);
    GMachineDoneProbe := @Probe;
    F.A.SetTurnDoneHook(@HoldActualMachineDone);
    for I := 0 to High(Jobs) do
    begin
      Jobs[I].Done := Event;
      Jobs[I].Server := F.B;
    end;
    Jobs[0].Server := F.A;
    Jobs[0].AsyncCall := True;
    Jobs[0].Request := MakeJsonRpcRequest('actual-first', 'code888/turn/run',
      '{"sessionId":"actual-done","text":"hold inside actual done callback"}');
    TurnPool.SubmitDirect(@Jobs[0], @RunMachineRpcJob);
    CheckTrue(Probe.Entered.WaitTimeout(OperationWaitNs),
      'real machine reaches the installed done callback');
    CheckFalse(Probe.Exited.WaitTimeout(0), 'actual done callback remains behind barrier');
    CheckTrue(Owner.IsBusy, 'owner busy spans the actual done callback');
    CheckTrue(F.A.InFlightCount > 0, 'actual machine still retains server in-flight');
    CheckFalse(F.Registry.WaitQuiescent(0), 'actual machine is still registry work');
    CheckTrue(F.Gates.IsHeld('actual-done'), 'actual turn still owns its gate ticket');
    CheckTrue(TakeMachineResponse(Sink, 'actual-first', Reply),
      'actual done callback follows a real queued turn response');
    CheckTrue(Reply.Kind = rkResult, 'actual first turn produced a result');
    Doc := JsonParse(Reply.Result);
    CheckEqual('mc12-shared-reply', Doc.Root.ObjectGet('assistant').AsStr.ToString,
      'actual machine consumed the canonical fixture provider');

    { Let the real hold clock cross a small patrol threshold without an
      unbounded poll or an arbitrary long sleep. The done barrier stays shut. }
    StartedMs := GetTickCount64;
    while (F.Gates.HoldMs('actual-done') <= 1) and
      (GetTickCount64 - StartedMs < 1000) do
      CheckFalse(Probe.Exited.WaitTimeout(MachinePollWaitNs),
        'done callback must not escape while waiting for the stale-gate threshold');
    ForcedBefore := F.Gates.ForceReleaseCount;
    if ARaiseDone then
      Released := F.Gates.PatrolSession('actual-done', 1)
    else
      Released := F.Gates.CheckAndForceRelease('actual-done', 1);
    CheckTrue(Released, 'real gate ticket was forcibly released while done is held');
    CheckEqual(ForcedBefore + 1, F.Gates.ForceReleaseCount, 'forced release counted once');
    CheckFalse(F.Gates.IsHeld('actual-done'), 'gate is now available to another connection');
    CheckEqual(Int64(0), F.Gates.QueueDepth('actual-done'), 'released gate has no queued seat');
    CheckTrue(Owner.IsBusy, 'gate patrol cannot end the actual operation lifetime');
    CheckSharedRuntime(F, 'actual-done', Owner, Runtime);

    EventsBefore := Owner.EventCount;
    MessagesBefore := Owner.Payload.Session.MessageCount;
    Jobs[1].Request := MakeJsonRpcRequest('actual-overlap', 'code888/turn/run',
      '{"sessionId":"actual-done","text":"must not reenter the runtime"}');
    TurnPool.SubmitDirect(@Jobs[1], @RunMachineRpcJob);
    CheckTrue(Jobs[1].Done.WaitTimeout(OperationWaitNs), 'other connection receives bounded busy response');
    CheckEqual('', Jobs[1].Error, 'busy response is a normal RPC result path');
    CheckTrue(Jobs[1].HasResponse and (Jobs[1].Reply.Kind = rkError),
      'other connection cannot start another actual turn');
    CheckEqual(JSONRPC_INVALID_PARAMS, Jobs[1].Reply.Error.Code, 'overlapping turn keeps busy error code');
    CheckTrue(Pos('busy', Jobs[1].Reply.Error.Message) > 0, 'overlap is explicitly refused as busy');
    CheckEqual(EventsBefore, Owner.EventCount, 'refused overlap appends no persistent event');
    CheckEqual(MessagesBefore, Owner.Payload.Session.MessageCount, 'refused overlap adds no prompt');
    CheckTrue(Owner.IsBusy, 'busy refusal does not release the original operation');
    CheckSharedRuntime(F, 'actual-done', Owner, Runtime);

    Probe.Proceed.SetEvent;
    CheckTrue(Probe.Exited.WaitTimeout(OperationWaitNs), 'actual done callback exits after release');
    CheckTrue(DrainMachineWork(F, PumpPool, TurnPool), 'actual machine drains after callback exit');
    CheckTrue(Jobs[0].AsyncHanded, 'first turn used the actual machine handoff');
    CheckEqual('', Jobs[0].Error, 'first async dispatch has no unrelated failure');
    CheckEqual(1, Probe.Calls, 'actual done callback invoked exactly once');
    CheckFalse(Probe.TimedOut, 'callback was released explicitly, not by its timeout');
    CheckTrue(Probe.Raised = ARaiseDone, 'independent metrics-failure mode actually raised');
    CheckFalse(Owner.IsBusy, 'operation ends after real callback and execution scope exit');
    CheckEqual(0, F.A.InFlightCount, 'creator in-flight returned to zero');
    CheckEqual(0, F.B.InFlightCount, 'contender in-flight returned to zero');
    CheckEqual(Int64(0), F.Gates.QueueDepth('actual-done'), 'late original ticket return preserves gate depth');
    CheckEqual(0, F.Gates.BroadcastCancel('actual-done'), 'no cancel registration survives done cleanup');
    CheckSharedRuntime(F, 'actual-done', Owner, Runtime);
    F.A.SetTurnDoneHook(nil);
    GMachineDoneProbe := nil;

    { A closed real output sink refuses frames. A subsequent real machine on B
      must still finish and release operation, ticket and in-flight accounting. }
    Sink.Close;
    MessagesBefore := Owner.Payload.Session.MessageCount;
    Jobs[2].AsyncCall := True;
    Jobs[2].Request := MakeJsonRpcRequest('actual-next', 'code888/turn/run',
      '{"sessionId":"actual-done","text":"continue after done callback"}');
    TurnPool.SubmitDirect(@Jobs[2], @RunMachineRpcJob);
    CheckTrue(Jobs[2].Done.WaitTimeout(OperationWaitNs), 'next turn dispatch finishes with closed sink');
    CheckTrue(DrainMachineWork(F, PumpPool, TurnPool), 'closed sink does not leak actual machine resources');
    CheckTrue(Jobs[2].AsyncHanded, 'next connection also uses the actual turn machine');
    CheckEqual('', Jobs[2].Error, 'closed sink does not break async dispatch');
    CheckEqual(MessagesBefore + 2, Owner.Payload.Session.MessageCount, 'next turn completes on original history');
    LastMessage := Owner.Payload.Session.GetMessage(Owner.Payload.Session.MessageCount - 1);
    CheckTrue((LastMessage.Role = mrAssistant) and (Length(LastMessage.Parts) > 0),
      'next actual turn stores its assistant message despite output refusal');
    CheckEqual('mc12-shared-reply', LastMessage.Parts[0].Text, 'next turn keeps canonical provider');
    CheckFalse(Owner.IsBusy, 'next machine releases its operation');
    CheckFalse(F.Gates.IsHeld('actual-done'), 'next machine releases its gate');
    CheckEqual(Int64(0), F.Gates.QueueDepth('actual-done'), 'next machine leaves no gate seats');
    CheckEqual(0, F.Gates.BroadcastCancel('actual-done'), 'next machine unregisters cancel target');
    CheckSharedRuntime(F, 'actual-done', Owner, Runtime);
  finally
    Probe.Proceed.SetEvent;
    if (PumpPool <> nil) and (TurnPool <> nil) then
    begin
      Clean := DrainMachineWork(F, PumpPool, TurnPool);
      if not Clean then
      begin
        WriteLn('FAIL: actual machine exceeded bounded drain; refusing an unbounded server destructor');
        Halt(1);
      end;
    end;
    F.A.SetTurnDoneHook(nil);
    GMachineDoneProbe := nil;
    F.A.SetAsyncPump(nil, nil);
    F.B.SetAsyncPump(nil, nil);
    F.A.SetSink(nil);
    F.B.SetSink(nil);
    Pump := nil;
    if PumpPool <> nil then
      if not PumpPool.ShutdownTimeout(OperationWaitNs) then Halt(1);
    if TurnPool <> nil then
      if not TurnPool.ShutdownTimeout(OperationWaitNs) then Halt(1);
    PumpPool := nil;
    TurnPool := nil;
    if Sink <> nil then Sink.Close;
    Sink := nil;
    Owner := nil;
    for I := 0 to High(Jobs) do Jobs[I] := Default(TMachineRpcJob);
    Probe := Default(TMachineDoneProbe);
  end;
  CheckTrue(PumpReleased.WaitTimeout(0),
    'finished turn machines release their pump even when done metrics throws');
end;

procedure ExerciseActualDoneKeepsOwnerBusy(F: TAgentSessionFixture);
begin
  ExerciseActualDoneBarrier(F, False);
end;

procedure ExerciseActualDoneFailureDrains(F: TAgentSessionFixture);
begin
  ExerciseActualDoneBarrier(F, True);
end;

procedure TestActualDoneKeepsOwnerBusy;
begin
  RunAgentSessionCase(@ExerciseActualDoneKeepsOwnerBusy);
end;

procedure TestActualDoneFailureDrains;
begin
  RunAgentSessionCase(@ExerciseActualDoneFailureDrains);
end;

type
  PQueuedUnbindReplacement = ^TQueuedUnbindReplacement;
  TQueuedUnbindReplacement = record
    Owner: IServerSessionOwner;
    Operation: IServerSessionOperation;
    Done: IEvent;
    Replaced: Boolean;
    Error: string;
  end;

procedure ReplaceWhileUnbindQueued(AData: Pointer);
var
  Probe: PQueuedUnbindReplacement;
  Payload: IServerSessionPayload;
begin
  Probe := PQueuedUnbindReplacement(AData);
  try
    try
      Payload := Probe^.Owner.Payload;
      Probe^.Owner.ReplacePayload(Payload, Probe^.Operation);
      Probe^.Replaced := True;
    except
      on E: Exception do Probe^.Error := E.Message;
    end;
  finally
    Probe^.Done.SetEvent;
  end;
end;

procedure ExerciseQueuedUnbindDoesNotPinRead(F: TAgentSessionFixture);
var
  Owner: IServerSessionOwner;
  Operation: IServerSessionOperation;
  Runtime: TRuntime;
  Unbind: TMachineRpcJob;
  Replacement: TQueuedUnbindReplacement;
  Pool: IThreadPool;
  Ticket: Int64;
  StartedMs: QWord;
  Queued, ReplacedBeforeRelease, GateStillHeld, WorkerStarted: Boolean;
  UnbindDrained, ReplacementDrained, PoolDrained, Released: Boolean;
begin
  Unbind := Default(TMachineRpcJob);
  Replacement := Default(TQueuedUnbindReplacement);
  Ticket := -1;
  Queued := False;
  ReplacedBeforeRelease := False;
  GateStillHeld := False;
  WorkerStarted := False;
  UnbindDrained := False;
  ReplacementDrained := False;
  PoolDrained := False;
  Released := False;
  try
    CreateAgentSession(F, 'unbind-lock-order');
    Owner := F.Registry.AcquireExisting('unbind-lock-order');
    Runtime := Owner.Payload.Runtime;
    CheckTrue(Owner.TryBeginOperation(Operation), 'reload probe holds its owner operation');
    { Do not begin execution: reload is legal in this operation's setup stage. }
    Unbind.Server := F.B;
    Unbind.Started := Event;
    Unbind.Done := Event;
    Unbind.Request := MakeJsonRpcRequest('queued-unbind', 'code888/session/unbind',
      '{"sessionId":"unbind-lock-order"}');
    Replacement.Owner := Owner;
    Replacement.Operation := Operation;
    Replacement.Done := Event;
    Pool := ThreadPool(2);
    Ticket := F.Gates.AcquireTicket('unbind-lock-order');
    try
      Pool.SubmitDirect(@Unbind, @RunMachineRpcJob);
      WorkerStarted := Unbind.Started.WaitTimeout(OperationWaitNs);
      if WorkerStarted then
      begin
        StartedMs := GetTickCount64;
        repeat
          { QueueDepth includes the manually held seat: two proves that B
            reached the gate, rather than accepting the holder as a waiter. }
          Queued := F.Gates.QueueDepth('unbind-lock-order') >= 2;
          if Queued then Break;
          if Unbind.Done.WaitTimeout(MachinePollWaitNs) then Break;
        until GetTickCount64 - StartedMs >= 5000;
      end;
      if Queued then
      begin
        Pool.SubmitDirect(@Replacement, @ReplaceWhileUnbindQueued);
        ReplacedBeforeRelease := Replacement.Done.WaitTimeout(OperationWaitNs);
        GateStillHeld := F.Gates.IsHeld('unbind-lock-order');
      end;
    finally
      { Record observations first. Even the old lock-order inversion recovers
        once gate release lets unbind drop its premature read pin. }
      Released := F.Gates.ReleaseIfHead('unbind-lock-order', Ticket);
      Ticket := -1;
      UnbindDrained := Unbind.Done.WaitTimeout(OperationWaitNs);
      if Queued then ReplacementDrained := Replacement.Done.WaitTimeout(OperationWaitNs);
      PoolDrained := Pool.WaitAllTimeout(OperationWaitNs);
      if not Pool.ShutdownTimeout(OperationWaitNs) then
      begin
        WriteLn('FAIL: queued-unbind lock-order probe exceeded bounded shutdown');
        Halt(1);
      end;
      Pool := nil;
      Replacement.Operation := nil;
      Operation := nil;
    end;

    { Assert only after releasing the gate and draining both workers. The old
      PinRead-before-gate implementation fails this bounded completion flag. }
    CheckTrue(WorkerStarted and Queued, 'B really queued behind the manually held gate');
    CheckTrue(Released, 'manual gate ticket released during cleanup');
    CheckTrue(UnbindDrained and ReplacementDrained and PoolDrained, 'lock-order workers fully drained');
    CheckTrue(ReplacedBeforeRelease, 'payload write completes while unbind is waiting for gate');
    CheckTrue(GateStillHeld, 'replacement completed before the manual gate was opened');
    CheckTrue(Replacement.Replaced, 'replacement reached and completed the payload write lock');
    CheckEqual('', Replacement.Error, 'same-payload write probe is valid before execution');
    CheckTrue((Unbind.Error = '') or (Pos('busy', Unbind.Error) > 0),
      'queued unbind finishes normally or reports the still-active owner operation');
    CheckFalse(Owner.IsBusy, 'lock-order probe releases the operation');
    CheckTrue(F.Registry.WaitQuiescent(OperationWaitNs), 'lock-order probe leaves registry quiescent');
    CheckEqual(Int64(0), F.Gates.QueueDepth('unbind-lock-order'), 'lock-order probe returns all gate seats');
    CheckSharedRuntime(F, 'unbind-lock-order', Owner, Runtime);
  finally
    if Ticket >= 0 then F.Gates.ReleaseIfHead('unbind-lock-order', Ticket);
    if Pool <> nil then
    begin
      if not Pool.ShutdownTimeout(OperationWaitNs) then Halt(1);
      Pool := nil;
    end;
    Replacement := Default(TQueuedUnbindReplacement);
    Unbind := Default(TMachineRpcJob);
    Operation := nil;
    Owner := nil;
  end;
end;

procedure TestQueuedUnbindDoesNotPinRead;
begin
  RunAgentSessionCase(@ExerciseQueuedUnbindDoesNotPinRead);
end;

procedure ExerciseCanonicalHubSurvivesNilArgument(F: TAgentSessionFixture);
var Doc: IJsonDocument; Cursor: Int64;
begin
  CreateAgentSession(F, 'canonical-hub');
  F.Hub.Publish('canonical-hub', 'hub-probe', '{}');
  Cursor := F.Hub.CursorOf('canonical-hub');
  CheckTrue(Cursor > 0, 'canonical hub has a positive cursor');
  F.A.SetEventHub(nil);
  Doc := SessionResult(F.A, 'code888/event/stream',
    '{"sessionId":"canonical-hub","cursor":0}');
  CheckEqual(Cursor, Doc.Root.ObjectGet('cursor').AsInt,
    'nil connection hub preserves canonical cursor');
end;

procedure TestCanonicalHubSurvivesNilArgument;
begin
  RunAgentSessionCase(@ExerciseCanonicalHubSurvivesNilArgument);
end;

begin
  T := TTestSuite.Create('server session owner (MC1.2)');
  T.Test('registry shares stable owner', @TestSharedOwnerIdentity);
  T.Test('registry root conflict fails closed', @TestRootConflictFailsClosed);
  T.Test('registry failed claim retry', @TestFailedClaimCanRetry);
  T.Test('operation owns runtime window', @TestOperationOwnsRuntimeWindow);
  T.Test('payload lifetime and own event waterline', @TestPayloadLifetimeAndKnownEvents);
  T.Test('mirror failure preserves append', @TestMirrorFailureCannotUndoAppend);
  T.Test('agent owner survives connection teardown', @TestAgentOwnerSurvivesConnection);
  T.Test('agent root conflict preserves owner and disk', @TestAgentRootConflictPreservesOwnerAndDisk);
  T.Test('agent two loads keep one runtime', @TestAgentTwoLoadsKeepRuntime);
  T.Test('agent own appends do not reload', @TestAgentOwnAppendDoesNotReload);
  T.Test('agent trimmed event window does not reload', @TestAgentTrimmedWindowDoesNotReload);
  T.Test('agent persistent events publish once', @TestAgentPersistentEventsPublishedOnce);
  T.Test('executing operation rejects payload replacement', @TestExecutingOperationRejectsReplacement);
  T.Test('cancel snapshot final release crosses threads', @TestCancelSnapshotLastReleaseOnOtherThread);
  T.Test('creating slot shares owner across concurrent claims', @TestCreatingSlotSharesOwner);
  T.Test('creating failure wakes waiter and permits retry', @TestCreatingSlotFailureWakesWaiter);
  T.Test('actual machine done barrier retains owner after forced gate release', @TestActualDoneKeepsOwnerBusy);
  T.Test('actual machine done exception drains leases and in-flight', @TestActualDoneFailureDrains);
  T.Test('queued unbind does not pin payload before gate', @TestQueuedUnbindDoesNotPinRead);
  T.Test('canonical hub survives nil connection argument', @TestCanonicalHubSurvivesNilArgument);
  if not T.Run then
    Halt(1);
end.
