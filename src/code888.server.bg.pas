{ server.bg — daemon-scoped background sessions (R01).

  A job owns a dedicated TAgentServer sharing the daemon session registry/gates
  and appends every raw JSON-RPC frame to a bounded-ish in-memory list. The
  command path itself runs on a TWorkerThread; the daemon read loop never
  blocks. Journal files under $CODE888_HOME/bg/<job>.json make an interrupted
  job visible after daemon restart so `bg respawn` can rerun it. }
unit code888.server.bg;

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.bytes.ops,
  nextpas.core.fs,
  nextpas.core.sync,
  nextpas.core.id.uuid,
  nextpas.core.id.v7.monotonic,
  nextpas.core.time,
  nextpas.core.exception,
  nextpas.core.json,
  nextpas.core.json.value,
  nextpas.core.json.builder,
  nextpas.core.text.conv,
  nextpas.core.thread,
  nextpas.core.thread.intf,
  nextpas.core.thread.base,
  code888.config,
  code888.runtime.pool,
  code888.server.agent,
  code888.server.rpc,
  code888.server.approval,
  code888.server.breakpoint,
  code888.server.gate,
  code888.server.eventhub,
  code888.server.sessions,
  code888.server.bg.intf;

type
  TServerBgDeps = record
    Home: string;
    Gates: TSessionGateTable;
    Config: TConfig;
    Approvals: TApprovalRegistry;
    Breakpoints: TBreakpointTable;
    Sessions: IServerSessionRegistry;
    EventHub: TEventHub;
    StopEvent: IEvent;
    PoolRegistry: TPoolRegistry;
  end;

  TServerBgJob = class(TObject)
  private
    FDeps: TServerBgDeps;
    FId, FSessionId, FRoot, FPrompt, FStartedAt, FEndedAt, FError: string;
    FState: TServerBgState;
    FMu: INativeMutex;
    FFrames: TStringArray;
    FTerminal, FStopRequested: Boolean;
    FServer: TAgentServer;
    FPool: IThreadPool;
    procedure Sink(const APayload: string; AReply: Boolean;
      const AUserData: Pointer);
    procedure SetTerminal(AFailed: Boolean; const AError: string);
    function InfoLocked: TServerBgJobInfo;
    procedure JournalWrite;
  public
    constructor Create(const ADeps: TServerBgDeps;
      const AId, ASessionId, ARoot, APrompt: string);
    destructor Destroy; override;
    procedure StartAsync;
    procedure Start;
    function Info: TServerBgJobInfo;
    function FramesAfter(AAfter: Int64): TServerBgFrames;
    function IsTerminal: Boolean;
    function StopRequested: Boolean;
    procedure RequestStop;
    procedure WaitDone(ATimeoutMs: Int64);
    property Id: string read FId;
  end;

  TServerBgRegistry = class(TInterfacedObject, IServerBgRegistry)
  private
    FDeps: TServerBgDeps;
    FMu: INativeMutex;
    FJobs: array of TServerBgJob;
    FLoaded: TServerBgJobInfos;
    FClosing: Boolean;
    FSeq: Int64;
    FJournalDir: string;
    FJobPools: TPoolRegistry;
    function FindJobLocked(const AId: string): Integer;
    function FindLoadedLocked(const AId: string): Integer;
    function BuildId: string;
    procedure LoadJournal;
    procedure SaveLoaded(const AInfo: TServerBgJobInfo);
    procedure RemoveLoadedFile(const AId: string);
  public
    constructor Create(const ADeps: TServerBgDeps);
    destructor Destroy; override;
    function Start(const ASessionId, APrompt, ARoot: string;
      out AInfo: TServerBgJobInfo; out AErr: string): Boolean;
    function List: TServerBgJobInfos;
    function Logs(const AJobId: string; AAfter: Int64;
      out AFrames: TServerBgFrames; out AInfo: TServerBgJobInfo;
      out AErr: string): Boolean;
    function Stop(const AJobId: string; out AInfo: TServerBgJobInfo;
      out AErr: string): Boolean;
    function Remove(const AJobId: string; out AErr: string): Boolean;
    function Respawn(const AJobId: string; out AInfo: TServerBgJobInfo;
      out AErr: string): Boolean;
    function Count: Integer;
    procedure Shutdown;
  end;

implementation

const
  kBgMaxJobs = 10;
  kBgMaxFrames = 4096;
  kBgRunTimeoutMs = 1800000;

var
  GBgSinkMu: INativeMutex;
  GBgSinkServers: array of TAgentServer;
  GBgSinkJobs: array of TServerBgJob;

procedure BgJobSink(const APayload: string; AReply: Boolean;
  const AUserData: Pointer); forward;

function NowTs: string; forward;

procedure BgSinkRegister(AServer: TAgentServer; AJob: TServerBgJob);
var
  N: Integer;
begin
  if GBgSinkMu = nil then
    Exit;
  GBgSinkMu.Acquire;
  try
    N := Length(GBgSinkServers);
    SetLength(GBgSinkServers, N + 1);
    SetLength(GBgSinkJobs, N + 1);
    GBgSinkServers[N] := AServer;
    GBgSinkJobs[N] := AJob;
  finally
    GBgSinkMu.Release;
  end;
end;

procedure BgSinkUnregister(AServer: TAgentServer);
var
  I, J: Integer;
begin
  if GBgSinkMu = nil then
    Exit;
  GBgSinkMu.Acquire;
  try
    for I := 0 to High(GBgSinkServers) do
      if GBgSinkServers[I] = AServer then
      begin
        for J := I to High(GBgSinkServers) - 1 do
        begin
          GBgSinkServers[J] := GBgSinkServers[J + 1];
          GBgSinkJobs[J] := GBgSinkJobs[J + 1];
        end;
        SetLength(GBgSinkServers, Length(GBgSinkServers) - 1);
        SetLength(GBgSinkJobs, Length(GBgSinkJobs) - 1);
        Exit;
      end;
  finally
    GBgSinkMu.Release;
  end;
end;

procedure BgJobSink(const APayload: string; AReply: Boolean;
  const AUserData: Pointer);
var
  I: Integer;
  Job: TServerBgJob;
begin
  Job := nil;
  if GBgSinkMu = nil then
    Exit;
  GBgSinkMu.Acquire;
  try
    for I := 0 to High(GBgSinkServers) do
      if Pointer(GBgSinkServers[I]) = AUserData then
      begin
        Job := GBgSinkJobs[I];
        Break;
      end;
  finally
    GBgSinkMu.Release;
  end;
  if Job <> nil then
    Job.Sink(APayload, AReply, AUserData);
end;

constructor TServerBgJob.Create(const ADeps: TServerBgDeps;
  const AId, ASessionId, ARoot, APrompt: string);
begin
  inherited Create;
  FDeps := ADeps;
  FId := AId;
  FSessionId := ASessionId;
  FRoot := ARoot;
  FPrompt := APrompt;
  FStartedAt := NowTs;
  FState := sbsRunning;
  FMu := Mutex;
  FFrames := nil;
  FTerminal := False;
  FStopRequested := False;
  FServer := TAgentServer.Create(FDeps.Home, nil, FDeps.Gates,
    nil, '', FDeps.Config, FDeps.Approvals, FDeps.Breakpoints,
    FDeps.Sessions);
  BgSinkRegister(FServer, Self);
  FPool := nil;
  JournalWrite;
end;

destructor TServerBgJob.Destroy;
begin
  if FPool <> nil then
  begin
    FPool.ShutdownTimeout(Int64(30000000000));
    FPool := nil;
  end;
  if FDeps.PoolRegistry <> nil then
    FDeps.PoolRegistry.ReleasePool('bg:' + FId);
  if FServer <> nil then
    BgSinkUnregister(FServer);
  FServer.Free;
  FServer := nil;
  FFrames := nil;
  inherited Destroy;
end;

procedure TServerBgJob.JournalWrite;
var
  B: IJsonBuilder;
  P: string;
begin
  B := JsonBuilder(256);
  B.BeginObject;
  B.StrField('id', FId);
  B.StrField('session_id', FSessionId);
  B.StrField('root', FRoot);
  B.StrField('prompt', FPrompt);
  B.StrField('state', ServerBgStateToStr(FState));
  B.StrField('started_at', FStartedAt);
  B.StrField('ended_at', FEndedAt);
  B.StrField('error', FError);
  B.EndObject;
  try
    MkdirAll(FDeps.Home + '/bg');
    P := FDeps.Home + '/bg/' + FId + '.json';
    WriteAtomic(P, StringToBytes(B.ToString), TFilePermission($180));
  except
    on E: TObject do ;
  end;
end;

procedure TServerBgJob.SetTerminal(AFailed: Boolean; const AError: string);
begin
  FMu.Acquire;
  try
    if FTerminal then
      Exit;
    FTerminal := True;
    FEndedAt := NowTs;
    FError := AError;
    if FStopRequested then
      FState := sbsCancelled
    else if AFailed then
      FState := sbsFailed
    else
      FState := sbsCompleted;
  finally
    FMu.Release;
  end;
  JournalWrite;
end;

procedure TServerBgJob.Sink(const APayload: string; AReply: Boolean;
  const AUserData: Pointer);
var
  N: Integer;
  Failed: Boolean;
begin
  FMu.Acquire;
  try
    N := Length(FFrames);
    if N < kBgMaxFrames then
    begin
      SetLength(FFrames, N + 1);
      FFrames[N] := APayload;
      if AReply then
      begin
        Failed := Pos('"error"', APayload) > 0;
        FTerminal := True;
        FEndedAt := NowTs;
        if FStopRequested then
          FState := sbsCancelled
        else if Failed then
          FState := sbsFailed
        else
          FState := sbsCompleted;
        if Failed then
          FError := 'turn failed';
      end;
    end;
  finally
    FMu.Release;
  end;
  if AReply then
    JournalWrite;
end;

function TServerBgJob.InfoLocked: TServerBgJobInfo;
begin
  Result.JobId := FId;
  Result.SessionId := FSessionId;
  Result.Root := FRoot;
  Result.Prompt := FPrompt;
  Result.State := FState;
  Result.StartedAt := FStartedAt;
  Result.EndedAt := FEndedAt;
  Result.Error := FError;
  Result.FrameCount := Length(FFrames);
  Result.Cursor := Length(FFrames);
end;

function TServerBgJob.Info: TServerBgJobInfo;
begin
  FMu.Acquire;
  try Result := InfoLocked; finally FMu.Release; end;
end;

function TServerBgJob.FramesAfter(AAfter: Int64): TServerBgFrames;
var
  I, N: Integer;
begin
  Result := nil;
  FMu.Acquire;
  try
    N := 0;
    for I := 0 to High(FFrames) do
      if Int64(I + 1) > AAfter then
      begin
        SetLength(Result, N + 1);
        Result[N].Seq := I + 1;
        Result[N].Json := FFrames[I];
        Inc(N);
      end;
  finally
    FMu.Release;
  end;
end;

function TServerBgJob.IsTerminal: Boolean;
begin
  FMu.Acquire;
  try Result := FTerminal; finally FMu.Release; end;
end;

function TServerBgJob.StopRequested: Boolean;
begin
  FMu.Acquire;
  try Result := FStopRequested; finally FMu.Release; end;
end;

procedure TServerBgJob.RequestStop;
var
  Owner: IServerSessionOwner;
begin
  FMu.Acquire;
  try
    FStopRequested := True;
  finally
    FMu.Release;
  end;
  Owner := FDeps.Sessions.AcquireExisting(FSessionId);
  if Owner <> nil then
    try
      Owner.Payload.Runtime.RequestCancel;
    except
      on E: TObject do ;
    end;
end;

procedure TServerBgJob.WaitDone(ATimeoutMs: Int64);
begin
  if FPool <> nil then
    FPool.ShutdownTimeout(ATimeoutMs * 1000000);
end;

procedure TServerBgJob.StartAsync;
begin
  if FPool <> nil then
    Exit;
  if FDeps.PoolRegistry = nil then
    raise ECore.Create('background pool registry missing');
  FPool := FDeps.PoolRegistry.RegisterPool('bg:' + FId, 1, plcAux);
  FPool.Submit(procedure begin Start; end);
end;

procedure TServerBgJob.Start;
var
  CreateMsg, TurnMsg: TJsonRpcMessage;
  Response: TJsonRpcMessage;
  HasResponse, Stop: Boolean;
  ParamsJson: string;
  B: IJsonBuilder;
  AsyncTurn: Boolean;
  Deadline: QWord;
begin
  { session/create runs synchronously before the sink is installed: its reply
    must not be mistaken for the turn's terminal frame. }
  B := JsonBuilder(128);
  B.BeginObject;
  B.Key('id'); B.Str(FSessionId);
  B.Key('root'); B.Str(FRoot);
  B.EndObject;
  ParamsJson := B.ToString;
  CreateMsg := MakeJsonRpcRequest(FId + '-create', 'code888/session/create',
    ParamsJson);
  HasResponse := False;
  Stop := False;
  try
    FServer.Handle(CreateMsg, Response, HasResponse, Stop);
  except
    on E: TObject do
    begin
      SetTerminal(True, CurrentExceptionMessage);
      Exit;
    end;
  end;
  FServer.SetJsonRpcSinkFn(@BgJobSink);
  B := JsonBuilder(256);
  B.BeginObject;
  B.Key('sessionId'); B.Str(FSessionId);
  B.Key('text'); B.Str(FPrompt);
  B.EndObject;
  ParamsJson := B.ToString;
  TurnMsg := MakeJsonRpcRequest(FId + '-turn', 'code888/turn/run', ParamsJson);
  try
    AsyncTurn := False;
    FServer.RunTurnAsync(TurnMsg, AsyncTurn);
  except
    on E: TObject do
    begin
      SetTerminal(True, CurrentExceptionMessage);
      Exit;
    end;
  end;
  { Async machines respond later through the sink. Poll until terminal,
    shutdown, or the bounded deadline. }
  Deadline := GetTickCount64 + QWord(kBgRunTimeoutMs);
  while (not IsTerminal) and ((FDeps.StopEvent = nil) or
    (not FDeps.StopEvent.IsSet)) and (GetTickCount64 < Deadline) do
    MsSleep(10);
  if not IsTerminal then
  begin
    if (FDeps.StopEvent <> nil) and FDeps.StopEvent.IsSet then
      SetTerminal(False, '')
    else
      SetTerminal(True, 'background turn timed out');
  end;
end;

constructor TServerBgRegistry.Create(const ADeps: TServerBgDeps);
begin
  inherited Create;
  FDeps := ADeps;
  FMu := Mutex;
  FJobs := nil;
  FLoaded := nil;
  FClosing := False;
  FSeq := 0;
  FJournalDir := ADeps.Home + '/bg';
  FJobPools := TPoolRegistry.Create;
  FDeps.PoolRegistry := FJobPools;
  LoadJournal;
end;

destructor TServerBgRegistry.Destroy;
begin
  Shutdown;
  if FJobPools <> nil then
    FJobPools.Free;
  FJobPools := nil;
  inherited Destroy;
end;

function TServerBgRegistry.FindJobLocked(const AId: string): Integer;
var
  I: Integer;
begin
  for I := 0 to High(FJobs) do
    if FJobs[I].Id = AId then
      Exit(I);
  Result := -1;
end;

function TServerBgRegistry.FindLoadedLocked(const AId: string): Integer;
var
  I: Integer;
begin
  for I := 0 to High(FLoaded) do
    if FLoaded[I].JobId = AId then
      Exit(I);
  Result := -1;
end;

function TServerBgRegistry.BuildId: string;
begin
  Inc(FSeq);
  Result := 'bg-' + UuidV7MonotonicRaw.ToStringNoDash + '-' + IntToStr(FSeq);
end;

procedure TServerBgRegistry.LoadJournal;
var
  Entries: TDirEntryArray;
  I: Integer;
  Text, Err: string;
  Doc: IJsonDocument;
  Root, V: TJsonValue;
  Info: TServerBgJobInfo;
begin
  if not IsDir(FJournalDir) then
    Exit;
  Entries := ReadDir(FJournalDir);
  for I := 0 to High(Entries) do
  begin
    if (not Entries[I].IsDir) and (Length(Entries[I].Name) > 5) and
      (Copy(Entries[I].Name, Length(Entries[I].Name) - 4, 5) = '.json') then
    begin
      try
        Text := ReadFileText(PathJoin2(FJournalDir, Entries[I].Name));
        Doc := JsonParse(Text);
        if Doc.HasError or (not Doc.Root.IsObject) then
          Continue;
        Root := Doc.Root;
        Info.JobId := Root.ObjectGet('id').AsStr.ToString;
        Info.SessionId := Root.ObjectGet('session_id').AsStr.ToString;
        Info.Root := Root.ObjectGet('root').AsStr.ToString;
        Info.Prompt := Root.ObjectGet('prompt').AsStr.ToString;
        Info.StartedAt := Root.ObjectGet('started_at').AsStr.ToString;
        Info.EndedAt := Root.ObjectGet('ended_at').AsStr.ToString;
        Info.Error := Root.ObjectGet('error').AsStr.ToString;
        Info.Cursor := 0;
        Info.FrameCount := 0;
        V := Root.ObjectGet('state');
        if V.IsValid and (V.AsStr.ToString = 'running') then
        begin
          Info.State := sbsInterrupted;
          Info.EndedAt := NowTs;
          Info.Error := 'daemon restarted before terminal';
        end
        else if V.AsStr.ToString = 'completed' then Info.State := sbsCompleted
        else if V.AsStr.ToString = 'failed' then Info.State := sbsFailed
        else if V.AsStr.ToString = 'cancelled' then Info.State := sbsCancelled
        else Info.State := sbsInterrupted;
        if Info.JobId <> '' then
        begin
          SetLength(FLoaded, Length(FLoaded) + 1);
          FLoaded[High(FLoaded)] := Info;
          SaveLoaded(Info);
        end;
      except
        on E: TObject do ;
      end;
    end;
  end;
end;

procedure TServerBgRegistry.SaveLoaded(const AInfo: TServerBgJobInfo);
var
  B: IJsonBuilder;
begin
  B := JsonBuilder(256);
  B.BeginObject;
  B.StrField('id', AInfo.JobId);
  B.StrField('session_id', AInfo.SessionId);
  B.StrField('root', AInfo.Root);
  B.StrField('prompt', AInfo.Prompt);
  B.StrField('state', ServerBgStateToStr(AInfo.State));
  B.StrField('started_at', AInfo.StartedAt);
  B.StrField('ended_at', AInfo.EndedAt);
  B.StrField('error', AInfo.Error);
  B.EndObject;
  try
    MkdirAll(FJournalDir);
    WriteAtomic(PathJoin2(FJournalDir, AInfo.JobId + '.json'),
      StringToBytes(B.ToString), TFilePermission($180));
  except
    on E: TObject do ;
  end;
end;

procedure TServerBgRegistry.RemoveLoadedFile(const AId: string);
begin
  try
    DeleteFile(PathJoin2(FJournalDir, AId + '.json'));
  except
    on E: TObject do ;
  end;
end;

function TServerBgRegistry.Start(const ASessionId, APrompt, ARoot: string;
  out AInfo: TServerBgJobInfo; out AErr: string): Boolean;
var
  Job: TServerBgJob;
  Id: string;
  I, J: Integer;
begin
  AInfo := Default(TServerBgJobInfo);
  AErr := '';
  if (ASessionId = '') or (APrompt = '') or (ARoot = '') then
  begin
    AErr := 'sessionId, text and root are required';
    Exit(False);
  end;
  FMu.Acquire;
  try
    if FClosing then
    begin
      AErr := 'background registry is shutting down';
      Exit(False);
    end;
    if Length(FJobs) >= kBgMaxJobs then
    begin
      AErr := 'background job limit reached (10)';
      Exit(False);
    end;
    Id := BuildId;
    Job := TServerBgJob.Create(FDeps, Id, ASessionId, ARoot, APrompt);
    SetLength(FJobs, Length(FJobs) + 1);
    FJobs[High(FJobs)] := Job;
  finally
    FMu.Release;
  end;
  try
    Job.StartAsync;
  except
    on E: TObject do
    begin
      FMu.Acquire;
      try
        I := FindJobLocked(Id);
        if I >= 0 then
        begin
          for J := I to High(FJobs) - 1 do
            FJobs[J] := FJobs[J + 1];
          SetLength(FJobs, Length(FJobs) - 1);
        end;
      finally
        FMu.Release;
      end;
      Job.Free;
      AErr := 'failed to start background worker: ' + CurrentExceptionMessage;
      Exit(False);
    end;
  end;
  AInfo := Job.Info;
  Result := True;
end;

function TServerBgRegistry.List: TServerBgJobInfos;
var
  I, N: Integer;
begin
  Result := nil;
  FMu.Acquire;
  try
    SetLength(Result, Length(FLoaded) + Length(FJobs));
    N := 0;
    for I := 0 to High(FLoaded) do
    begin
      Result[N] := FLoaded[I];
      Inc(N);
    end;
    for I := 0 to High(FJobs) do
    begin
      Result[N] := FJobs[I].Info;
      Inc(N);
    end;
  finally
    FMu.Release;
  end;
end;

function TServerBgRegistry.Logs(const AJobId: string; AAfter: Int64;
  out AFrames: TServerBgFrames; out AInfo: TServerBgJobInfo;
  out AErr: string): Boolean;
var
  I: Integer;
begin
  AFrames := nil;
  AInfo := Default(TServerBgJobInfo);
  AErr := '';
  FMu.Acquire;
  try
    I := FindJobLocked(AJobId);
    if I >= 0 then
    begin
      AInfo := FJobs[I].Info;
      AFrames := FJobs[I].FramesAfter(AAfter);
      Exit(True);
    end;
    I := FindLoadedLocked(AJobId);
    if I >= 0 then
    begin
      AInfo := FLoaded[I];
      Exit(True);
    end;
    AErr := 'background job not found';
    Result := False;
  finally
    FMu.Release;
  end;
end;

function TServerBgRegistry.Stop(const AJobId: string;
  out AInfo: TServerBgJobInfo; out AErr: string): Boolean;
var
  I: Integer;
begin
  AInfo := Default(TServerBgJobInfo);
  AErr := '';
  FMu.Acquire;
  try
    I := FindJobLocked(AJobId);
    if I >= 0 then
    begin
      FJobs[I].RequestStop;
      AInfo := FJobs[I].Info;
      Exit(True);
    end;
    I := FindLoadedLocked(AJobId);
    if I >= 0 then
    begin
      AInfo := FLoaded[I];
      Exit(True);
    end;
    AErr := 'background job not found';
    Result := False;
  finally
    FMu.Release;
  end;
end;

function TServerBgRegistry.Remove(const AJobId: string; out AErr: string): Boolean;
var
  I, J: Integer;
  Job: TServerBgJob;
begin
  AErr := '';
  Job := nil;
  FMu.Acquire;
  try
    I := FindJobLocked(AJobId);
    if I >= 0 then
    begin
      if not FJobs[I].IsTerminal then
      begin
        AErr := 'background job still running';
        Exit(False);
      end;
      Job := FJobs[I];
      for J := I to High(FJobs) - 1 do
        FJobs[J] := FJobs[J + 1];
      SetLength(FJobs, Length(FJobs) - 1);
    end
    else
    begin
      I := FindLoadedLocked(AJobId);
      if I >= 0 then
      begin
        for J := I to High(FLoaded) - 1 do
          FLoaded[J] := FLoaded[J + 1];
        SetLength(FLoaded, Length(FLoaded) - 1);
      end
      else
      begin
        AErr := 'background job not found';
        Exit(False);
      end;
    end;
  finally
    FMu.Release;
  end;
  if Job <> nil then
    Job.Free;
  RemoveLoadedFile(AJobId);
  Result := True;
end;

function TServerBgRegistry.Respawn(const AJobId: string;
  out AInfo: TServerBgJobInfo; out AErr: string): Boolean;
var
  I: Integer;
  Info: TServerBgJobInfo;
begin
  AInfo := Default(TServerBgJobInfo);
  AErr := '';
  FMu.Acquire;
  try
    I := FindLoadedLocked(AJobId);
    if I >= 0 then
      Info := FLoaded[I]
    else
    begin
      I := FindJobLocked(AJobId);
      if I < 0 then
      begin
        AErr := 'background job not found';
        Exit(False);
      end;
      if not FJobs[I].IsTerminal then
      begin
        AErr := 'background job still running';
        Exit(False);
      end;
      Info := FJobs[I].Info;
    end;
  finally
    FMu.Release;
  end;
  Result := Start(Info.SessionId, Info.Prompt, Info.Root, AInfo, AErr);
end;

function TServerBgRegistry.Count: Integer;
begin
  FMu.Acquire;
  try Result := Length(FJobs) + Length(FLoaded); finally FMu.Release; end;
end;

procedure TServerBgRegistry.Shutdown;
var
  I: Integer;
  Jobs: array of TServerBgJob;
begin
  FMu.Acquire;
  try
    if FClosing then
      Exit;
    FClosing := True;
    SetLength(Jobs, Length(FJobs));
    for I := 0 to High(FJobs) do
      Jobs[I] := FJobs[I];
    FJobs := nil;
  finally
    FMu.Release;
  end;
  for I := 0 to High(Jobs) do
  begin
    Jobs[I].RequestStop;
    Jobs[I].WaitDone(30000);
    Jobs[I].Free;
  end;
  SetLength(Jobs, 0);
end;

function NowTs: string;
begin
  Result := FormatDateTime('%Y-%m-%dT%H:%M:%S', DateTimeNow);
end;

initialization
  GBgSinkMu := Mutex;

finalization
  GBgSinkMu := nil;

end.
