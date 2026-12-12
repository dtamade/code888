{ acp.host — runtime-backed ACP host (I01a).

  One Host owns a small map of ACP session ids -> TSession/TRuntime. Prompt
  runs the real turn with the built-in tool table; permission decisions go
  through the broker installed by TAcpServer (session/request_permission).
  Assistant deltas stream through SetAssistantStreamCallback; a turn without
  deltas falls back to the final assistant text. Prompts are serialized by the
  server executor, so the active-session pointer below sees one turn at a
  time. }
unit code888.acp.host;

{$I nextpas.core.settings.inc}

interface

uses
  code888.config,
  code888.acp.protocol;

function NewAcpRuntimeHost(const ACfg: TConfig): IAcpHost;

implementation

uses
  nextpas.core.base,
  nextpas.core.exception,
  nextpas.core.id.uuid,
  nextpas.core.id.v7.monotonic,
  nextpas.core.sync,
  nextpas.core.os.env,
  nextpas.core.text.conv,
  nextpas.core.json,
  nextpas.core.json.value,
  nextpas.core.json.types,
  code888.protocol.types,
  code888.acp.replay,
  code888.acp.toolresult,
  code888.session,
  code888.session.gc,
  code888.runtime,
  code888.provider,
  code888.provider.assemble,
  code888.runtime.env,
  code888.tools.base,
  code888.workspace.permission;

type
  { Sessions are heap objects: the read loop can append while a prompt worker
    holds a session pointer, and SetLength on a record array would move it. }
  TAcpSession = class
  public
    Id: string;
    Root: string;
    Sess: TSession;
    Rt: TRuntime;
    destructor Destroy; override;
  end;

  TAcpRuntimeHost = class(TInterfacedObject, IAcpHost)
  private
    FHome: string;
    FCfg: TConfig;
    FSessions: array of TAcpSession;
    FSessionsMu: INativeMutex;
    FBroker: IAcpPermissionBroker;
    FUpdateSink: TAcpUpdateProc;
    FActiveSessionId: string;
    FActiveEmit: TAcpUpdateSink;
    FSawDelta: Boolean;
    FActiveCancel: IEvent;
    function Find(const AId: string): TAcpSession;
    function AddSession(ASess: TSession; ARt: TRuntime;
      out AId: string): Boolean;
    procedure SetupRuntime(ARt: TRuntime; ASess: TSession;
      const ARoot: string);
    function AskPermission(const AToolName, AReason: string;
      out AApproved: Boolean; out AFeedback: string;
      out AAlways: Boolean): Boolean;
    procedure ObserveDelta(const ADelta: TStreamDelta);
    procedure ObserveSession(const ASessionId, AKind, APayload: string);
    procedure EmitToolCall(const ASessionId: string; const APart: TJsonValue);
    procedure EmitToolResult(const ASessionId: string; const APart: TJsonValue);
  public
    constructor Create(const ACfg: TConfig);
    destructor Destroy; override;
    function NewSession(const ACwd: string; out AId, AErr: string): Boolean;
    function LoadSession(const AId, ACwd: string; AReplayHistory: Boolean;
      const AControl: IAcpRequestControl; out AErr: string): Boolean;
    function DeleteSession(const AId: string; out AErr: string): TAcpDeleteStatus;
    function CloseSession(const AId: string; out AErr: string): Boolean;
    function Prompt(const AId, AText: string; const AEmit: TAcpUpdateSink;
      const ACancel: IEvent; out AStopReason, AErr: string): Boolean;
    procedure Cancel(const AId: string);
    procedure SetPermissionBroker(const ABroker: IAcpPermissionBroker);
    procedure SetUpdateSink(const ASink: TAcpUpdateProc);
  end;

var
  { Permission and delta callbacks are plain procedure pointers (no context
    argument), so the serialized prompt path publishes the active host here. }
  GAcpHost: TAcpRuntimeHost = nil;

function AcpConfirm(const AToolName, AReason: string;
  out AApproved: Boolean; out AFeedback: string;
  out AAlways: Boolean): Boolean;
begin
  AApproved := False;
  AFeedback := '';
  AAlways := False;
  if GAcpHost = nil then
    Exit(False);
  Result := GAcpHost.AskPermission(AToolName, AReason, AApproved, AFeedback,
    AAlways);
end;

procedure AcpDelta(const ADelta: TStreamDelta);
begin
  if GAcpHost <> nil then
    GAcpHost.ObserveDelta(ADelta);
end;

function LastAssistantText(const ASess: TSession; AFromMessage: Integer): string;
var
  M: TMessage;
  I, J: Integer;
begin
  Result := '';
  for I := ASess.MessageCount - 1 downto AFromMessage do
  begin
    M := ASess.GetMessage(I);
    if M.Role <> mrAssistant then
      Continue;
    for J := 0 to High(M.Parts) do
      if M.Parts[J].Kind = pkText then
      begin
        if Result <> '' then
          Result := Result + #10;
        Result := Result + M.Parts[J].Text;
      end;
    if Result <> '' then
      Exit;
  end;
end;

constructor TAcpRuntimeHost.Create(const ACfg: TConfig);
begin
  inherited Create;
  FHome := Code888Home;
  FCfg := ACfg;
  FSessions := nil;
  FSessionsMu := Mutex;
end;

destructor TAcpSession.Destroy;
begin
  Rt.Free;
  Sess.Free;
  inherited Destroy;
end;

destructor TAcpRuntimeHost.Destroy;
var
  I: Integer;
begin
  GAcpHost := nil;
  FSessionsMu.Acquire;
  try
    for I := 0 to High(FSessions) do
    begin
      FSessions[I].Sess.EventObserver := nil;
      FSessions[I].Free;
    end;
    SetLength(FSessions, 0);
  finally
    FSessionsMu.Release;
  end;
  FSessionsMu := nil;
  inherited Destroy;
end;

procedure TAcpRuntimeHost.SetPermissionBroker(
  const ABroker: IAcpPermissionBroker);
begin
  FBroker := ABroker;
end;

procedure TAcpRuntimeHost.SetUpdateSink(const ASink: TAcpUpdateProc);
begin
  FUpdateSink := ASink;
end;

function TAcpRuntimeHost.AskPermission(const AToolName, AReason: string;
  out AApproved: Boolean; out AFeedback: string;
  out AAlways: Boolean): Boolean;
var
  Err: string;
begin
  AApproved := False;
  AFeedback := '';
  AAlways := False;
  if FBroker = nil then
    Exit(False);
  Result := FBroker.Ask(FActiveSessionId, AToolName, AReason, AApproved,
    AAlways, AFeedback, Err);
end;

procedure TAcpRuntimeHost.ObserveDelta(const ADelta: TStreamDelta);
begin
  if (ADelta.Kind = sdkTextDelta) and Assigned(FActiveEmit) then
  begin
    FSawDelta := True;
    FActiveEmit(ADelta.Text);
  end;
end;

function JsonFieldStr(const AObj: TJsonValue; const AKey: string): string;
var
  V: TJsonValue;
begin
  Result := '';
  V := AObj.ObjectGet(AKey);
  if V.IsValid and (V.Kind = jnkString) then
    Result := V.AsStr.ToString;
end;

procedure TAcpRuntimeHost.EmitToolCall(const ASessionId: string;
  const APart: TJsonValue);
var Call: TToolCall; Name: string;
begin
  if not Assigned(FUpdateSink) then Exit;
  Call := Default(TToolCall);
  Call.Id := JsonFieldStr(APart, 'id');
  if Call.Id = '' then Exit;
  Name := JsonFieldStr(APart, 'name');
  if Name = '' then Name := 'tool';
  Call.Name := Name;
  if APart.ObjectGet('input').IsValid then
    Call.Input := TOwnedJson(APart.ObjectGet('input').RawSlice.ToString);
  FUpdateSink(ASessionId, AcpToolCallUpdate(Call));
end;

procedure TAcpRuntimeHost.EmitToolResult(const ASessionId: string;
  const APart: TJsonValue);
var
  S: TAcpSession;
  Root, Update: string;
begin
  if not Assigned(FUpdateSink) then
    Exit;
  Root := '';
  S := Find(ASessionId);
  if S <> nil then
    Root := S.Rt.Assembly.ToolLogicalRoot;
  Update := AcpToolResultUpdate(APart, Root);
  if Update <> '' then
    FUpdateSink(ASessionId, Update);
end;

procedure TAcpRuntimeHost.ObserveSession(const ASessionId, AKind,
  APayload: string);
var
  Doc: IJsonDocument;
  Root, Parts, Part: TJsonValue;
  I: Integer;
  Role, Kind: string;
  S: TAcpSession;
begin
  { Preparing is emitted after the runtime creates its new turn token. Recheck
    the job signal here to close the cancel-before-runtime-admission window. }
  if (AKind = EK_SESSION_STATE) and (ASessionId = FActiveSessionId) and
    (FActiveCancel <> nil) and FActiveCancel.IsSet then
  begin
    Doc := JsonParse(APayload);
    if (not Doc.HasError) and (JsonFieldStr(Doc.Root, 'state') = 'Preparing') then
    begin
      S := Find(ASessionId);
      if S <> nil then S.Rt.RequestCancel;
    end;
  end;
  if (AKind <> EK_MESSAGE_APPENDED) or (not Assigned(FUpdateSink)) then
    Exit;
  Doc := JsonParse(APayload);
  if Doc.HasError or (not Doc.Root.IsObject) then
    Exit;
  Root := Doc.Root;
  Role := JsonFieldStr(Root, 'role');
  if (Role <> 'assistant') and (Role <> 'tool') then
    Exit;
  Parts := Root.ObjectGet('parts');
  if not (Parts.IsValid and Parts.IsArray) then
    Exit;
  for I := 0 to Integer(Parts.ArrayLen) - 1 do
  begin
    Part := Parts.ArrayGet(UInt32(I));
    if not (Part.IsValid and Part.IsObject) then
      Continue;
    Kind := JsonFieldStr(Part, 'kind');
    if Kind = 'tool_use' then
      EmitToolCall(ASessionId, Part)
    else if Kind = 'tool_result' then
      EmitToolResult(ASessionId, Part);
  end;
end;

function TAcpRuntimeHost.Find(const AId: string): TAcpSession;
var
  I: Integer;
begin
  Result := nil;
  FSessionsMu.Acquire;
  try
    for I := 0 to High(FSessions) do
      if FSessions[I].Id = AId then
      begin
        Result := FSessions[I];
        Exit;
      end;
  finally
    FSessionsMu.Release;
  end;
end;

function TAcpRuntimeHost.AddSession(ASess: TSession; ARt: TRuntime;
  out AId: string): Boolean;
var
  I, N: Integer;
  S: TAcpSession;
begin
  Result := False;
  AId := '';
  FSessionsMu.Acquire;
  try
    for I := 0 to High(FSessions) do
      if FSessions[I].Id = ASess.Id then
        Exit;
    S := TAcpSession.Create;
    S.Id := ASess.Id;
    S.Root := ASess.Root;
    S.Sess := ASess;
    S.Rt := ARt;
    N := Length(FSessions);
    SetLength(FSessions, N + 1);
    FSessions[N] := S;
    AId := S.Id;
    Result := True;
  finally
    FSessionsMu.Release;
  end;
end;

procedure TAcpRuntimeHost.SetupRuntime(ARt: TRuntime; ASess: TSession;
  const ARoot: string);
var
  PermCtx: TPermissionContext;
  ToolCtx: TToolContext;
  ProvName: string;
  Prof: TPermissionProfile;
begin
  { ACP-local provider seam for editor smoke tests: the editor launches the
    agent with no args, so CODE888_ACP_PROVIDER selects a named provider. }
  ProvName := Trim(GetEnv('CODE888_ACP_PROVIDER'));
  if ProvName = '' then
    ProvName := ConfiguredProviderName;
  ARt.SetProvider(ResolveNamedProvider(ProvName));
  if FCfg <> nil then
    ARt.Assembly.ApplyConfig(FCfg);
  ARt.BindSession(ASess, False);
  { Editor sessions default to the trusted workspace profile; an explicit
    permission.profile (read-only/workspace/full-access) still wins. }
  Prof := PermissionProfileFromConfig(FCfg);
  if Prof = ppUnspecified then
    Prof := ppWorkspace;
  PermCtx := BuildDefaultPermissionContext(Prof, FCfg);
  PermCtx.LogicalRoot := ARoot;
  PermCtx.CanonicalRoot := ARoot;
  ToolCtx := Default(TToolContext);
  ToolCtx.LogicalRoot := ARoot;
  ARt.Assembly.SetToolContext(ToolCtx);
  { Registers the phase3 tool table (same entry point as TUI) and installs the
    permission context; MCP tools join when configured. }
  ARt.Assembly.EnablePhase3Tools(PermCtx);
  ARt.Assembly.SetConfirmCallback(@AcpConfirm);
  ARt.Assembly.SetAssistantStreamCallback(@AcpDelta);
  { Tool lifecycle: message_appended tool_use/tool_result -> ACP tool events. }
  ASess.EventObserver := @ObserveSession;
end;

function TAcpRuntimeHost.NewSession(const ACwd: string; out AId,
  AErr: string): Boolean;
var
  Id, Root: string;
  Sess: TSession;
  Rt: TRuntime;
begin
  Result := False;
  AId := '';
  AErr := '';
  Root := ACwd;
  if Root = '' then
    Root := '.';
  Id := 'acp-' + UuidV7MonotonicRaw.ToStringNoDash;
  try
    Sess := OpenOrCreateSession(FHome, Root, Id);
  except
    on E: TObject do
    begin
      AErr := 'session create failed: ' + CurrentExceptionMessage;
      Exit;
    end;
  end;
  Rt := TRuntime.Create;
  try
    try
      SetupRuntime(Rt, Sess, Root);
    except
      on E: TObject do
      begin
        Rt.Free;
        Sess.Free;
        AErr := 'runtime init failed: ' + CurrentExceptionMessage;
        Exit;
      end;
    end;
  except
    Rt.Free;
    Sess.Free;
    raise;
  end;
  if not AddSession(Sess, Rt, AId) then
  begin
    Rt.Free;
    Sess.Free;
    AErr := 'session id already registered: ' + Id;
    Exit;
  end;
  Result := True;
end;

function TAcpRuntimeHost.LoadSession(const AId, ACwd: string;
  AReplayHistory: Boolean; const AControl: IAcpRequestControl;
  out AErr: string): Boolean;
var
  Sess: TSession;
  Rt: TRuntime;
  Root, LId, HistoryErr: string;
  Existing: TAcpSession;
  Updates: TAcpReplayUpdateArray;
  HistoryReader: TSessionHistoryReader;
  I, Batch: Integer;
  ReplayPlan: TAcpHistoryReplayPlan;
  LoadCancel: IEvent;
  function Cancelled: Boolean;
  begin
    Result := (LoadCancel <> nil) and LoadCancel.IsSet;
    if Result then AErr := 'session load cancelled';
  end;
begin
  Result := False;
  AErr := '';
  LoadCancel := nil;
  if AControl <> nil then LoadCancel := AControl.CancellationEvent;
  if Cancelled then Exit;
  Existing := Find(AId);
  Sess := nil;
  Rt := nil;
  HistoryReader := nil;
  ReplayPlan := nil;
  try
    if Existing <> nil then
    begin
      Root := Existing.Rt.Assembly.ToolLogicalRoot;
      if AReplayHistory then
      begin
        HistoryReader := OpenSessionHistoryReader(FHome,
          Existing.Sess.WorkspaceKey, AId, HistoryErr);
        if HistoryReader = nil then
        begin
          AErr := 'session load failed: ' + HistoryErr;
          Exit;
        end;
      end;
    end
    else
    begin
      Root := ACwd;
      if Root = '' then Root := '.';
      try
        Sess := LoadSessionByIdInWorkspace(FHome, EncodeWorkspaceKey(Root), AId);
        if AReplayHistory then
        begin
          HistoryReader := OpenSessionHistoryReader(FHome, Sess.WorkspaceKey,
            AId, HistoryErr);
          if HistoryReader = nil then
          begin
            AErr := 'session load failed: ' + HistoryErr;
            Exit;
          end;
        end;
        if Cancelled then Exit;
        Rt := TRuntime.Create;
        SetupRuntime(Rt, Sess, Root);
        Root := Rt.Assembly.ToolLogicalRoot;
      except
        on E: TObject do
        begin
          AErr := 'session load failed: ' + CurrentExceptionMessage;
          Exit;
        end;
      end;
    end;
    if AReplayHistory and not AcpPrepareHistoryReplay(HistoryReader,
      Root, ReplayPlan, AErr, LoadCancel) then Exit;
    { Protocol admission reserves this session; the serial executor keeps
      history and turn callbacks ordered while the read loop stays available. }
    if AReplayHistory and Assigned(FUpdateSink) then
      for Batch := 0 to ReplayPlan.BatchCount - 1 do
      begin
        if not ReplayPlan.ReadBatch(Batch, Updates, AErr, LoadCancel) then
          Exit;
        for I := 0 to High(Updates) do
        begin
          if Cancelled then Exit;
          FUpdateSink(AId, Updates[I]);
        end;
      end;
    if Cancelled then Exit;
    if (AControl <> nil) and not AControl.TryComplete then
    begin
      AErr := 'session load cancelled';
      Exit;
    end;
    if Sess <> nil then
    begin
      if not AddSession(Sess, Rt, LId) then
      begin
        AErr := 'session id already registered: ' + AId;
        Exit;
      end;
      Sess := nil;
      Rt := nil;
    end;
    Result := True;
  finally
    ReplayPlan.Free;
    HistoryReader.Free;
    Rt.Free;
    Sess.Free;
  end;
end;

function TAcpRuntimeHost.DeleteSession(const AId: string;
  out AErr: string): TAcpDeleteStatus;
var
  Owner: TAcpSession;
  Workspaces: TStringArray;
  Workspace: string;
  Bytes: Int64;
  Ok: Boolean;
begin
  Result := adsFailed;
  AErr := '';
  if not IsValidSessionId(AId) then
  begin
    AErr := 'invalid session id: ' + AId;
    Exit(adsInvalid);
  end;
  try
    Owner := Find(AId);
    if Owner <> nil then
    begin
      Workspace := Owner.Sess.WorkspaceKey;
      { Dirty writes fail before detachment; clean history keeps its timestamp. }
      Owner.Sess.FlushAndAck(SessionAwaitAckMode);
      if not CloseSession(AId, AErr) then Exit;
    end
    else
    begin
      Workspaces := FindSessionWorkspaces(FHome, AId);
      if Length(Workspaces) = 0 then Exit(adsDeleted);
      if Length(Workspaces) <> 1 then
      begin
        AErr := 'session id exists in multiple workspaces: ' + AId;
        Exit(adsInvalid);
      end;
      Workspace := Workspaces[0];
    end;
    { Closing releases our shared lease. Any remaining holder stays protected
      by the same domain check used by CLI deletion and GC. }
    if SessionIsActive(FHome, Workspace, AId) then
    begin
      AppendSessionGcAudit(FHome, 'delete', Workspace, AId, 0, 'active', False);
      AErr := 'session is active: ' + AId;
      Exit(adsBusy);
    end;
    Bytes := SessionBytesAt(FHome, Workspace, AId);
    Ok := code888.session.DeleteSession(FHome, Workspace, AId);
    AppendSessionGcAudit(FHome, 'delete', Workspace, AId, Bytes, 'explicit', Ok);
    if not Ok then
    begin
      AErr := 'session delete failed: ' + AId;
      Exit;
    end;
    Result := adsDeleted;
  except
    on E: TObject do
      AErr := 'session delete failed: ' + CurrentExceptionMessage;
  end;
end;

function TAcpRuntimeHost.CloseSession(const AId: string;
  out AErr: string): Boolean;
var
  I, J: Integer;
  Sess: TAcpSession;
begin
  AErr := '';
  Sess := nil;
  { Protocol admission excludes queued/active prompts before this detachment. }
  FSessionsMu.Acquire;
  try
    for I := 0 to High(FSessions) do
      if FSessions[I].Id = AId then
      begin
        Sess := FSessions[I];
        for J := I to High(FSessions) - 1 do
          FSessions[J] := FSessions[J + 1];
        SetLength(FSessions, Length(FSessions) - 1);
        Break;
      end;
  finally
    FSessionsMu.Release;
  end;
  if Sess <> nil then
  begin
    Sess.Sess.EventObserver := nil;
    Sess.Free;
  end;
  Result := True;
end;

function TAcpRuntimeHost.Prompt(const AId, AText: string;
  const AEmit: TAcpUpdateSink; const ACancel: IEvent;
  out AStopReason, AErr: string): Boolean;
var
  Sess: TAcpSession;
  Text: string;
  MessageCount: Integer;
begin
  Result := False;
  AStopReason := '';
  AErr := '';
  Sess := Find(AId);
  if Sess = nil then
  begin
    AErr := 'unknown session: ' + AId;
    Exit;
  end;
  if (ACancel <> nil) and ACancel.IsSet then
  begin
    AStopReason := 'cancelled';
    Exit(True);
  end;
  MessageCount := Sess.Sess.MessageCount;
  FActiveEmit := AEmit;
  FActiveSessionId := AId;
  FActiveCancel := ACancel;
  FSawDelta := False;
  GAcpHost := Self;
  try
    try
      Sess.Rt.RunTurnText(AText);
      if (ACancel <> nil) and ACancel.IsSet then
        AStopReason := 'cancelled'
      else
        AStopReason := 'end_turn';
      if (not FSawDelta) and Assigned(AEmit) and
        (Sess.Sess.MessageCount > MessageCount) then
      begin
        Text := LastAssistantText(Sess.Sess, MessageCount);
        if Text <> '' then
          AEmit(Text);
      end;
      Result := True;
    except
      on E: TObject do
      begin
        AErr := 'prompt failed: ' + CurrentExceptionMessage;
        AStopReason := 'refusal';
      end;
    end;
  finally
    FActiveEmit := nil;
    FActiveSessionId := '';
    FActiveCancel := nil;
    GAcpHost := nil;
  end;
end;

procedure TAcpRuntimeHost.Cancel(const AId: string);
var
  Sess: TAcpSession;
begin
  Sess := Find(AId);
  if Sess <> nil then
    Sess.Rt.RequestCancel;
end;

function NewAcpRuntimeHost(const ACfg: TConfig): IAcpHost;
begin
  Result := TAcpRuntimeHost.Create(ACfg);
end;

end.
