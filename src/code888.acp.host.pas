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
  code888.protocol.types,
  code888.session,
  code888.runtime,
  code888.provider,
  code888.provider.assemble,
  code888.runtime.env,
  code888.tools.base,
  code888.workspace.permission;

type
  TAcpSession = record
    Id: string;
    Root: string;
    Sess: TSession;
    Rt: TRuntime;
    CancelEvent: IEvent;
  end;

  TAcpRuntimeHost = class(TInterfacedObject, IAcpHost)
  private
    FHome: string;
    FCfg: TConfig;
    FSessions: array of TAcpSession;
    FBroker: IAcpPermissionBroker;
    FActiveSessionId: string;
    FActiveEmit: TAcpUpdateSink;
    FSawDelta: Boolean;
    function Find(const AId: string): Integer;
    function AddSession(ASess: TSession; ARt: TRuntime): string;
    procedure SetupRuntime(ARt: TRuntime; ASess: TSession;
      const ARoot: string);
    function AskPermission(const AToolName, AReason: string;
      out AApproved: Boolean; out AFeedback: string;
      out AAlways: Boolean): Boolean;
    procedure ObserveDelta(const ADelta: TStreamDelta);
  public
    constructor Create(const ACfg: TConfig);
    destructor Destroy; override;
    function NewSession(const ACwd: string; out AId, AErr: string): Boolean;
    function LoadSession(const AId, ACwd: string; out AErr: string): Boolean;
    function Prompt(const AId, AText: string; const AEmit: TAcpUpdateSink;
      out AStopReason, AErr: string): Boolean;
    procedure Cancel(const AId: string);
    procedure SetPermissionBroker(const ABroker: IAcpPermissionBroker);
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

function LastAssistantText(const ASess: TSession): string;
var
  M: TMessage;
  I, J: Integer;
begin
  Result := '';
  for I := ASess.MessageCount - 1 downto 0 do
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
end;

destructor TAcpRuntimeHost.Destroy;
var
  I: Integer;
begin
  GAcpHost := nil;
  for I := 0 to High(FSessions) do
  begin
    FSessions[I].Rt.Free;
    FSessions[I].Sess.Free;
  end;
  SetLength(FSessions, 0);
  inherited Destroy;
end;

procedure TAcpRuntimeHost.SetPermissionBroker(
  const ABroker: IAcpPermissionBroker);
begin
  FBroker := ABroker;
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

function TAcpRuntimeHost.Find(const AId: string): Integer;
var
  I: Integer;
begin
  for I := 0 to High(FSessions) do
    if FSessions[I].Id = AId then
      Exit(I);
  Result := -1;
end;

function TAcpRuntimeHost.AddSession(ASess: TSession;
  ARt: TRuntime): string;
var
  N: Integer;
begin
  N := Length(FSessions);
  SetLength(FSessions, N + 1);
  FSessions[N].Id := ASess.Id;
  FSessions[N].Root := ASess.Root;
  FSessions[N].Sess := ASess;
  FSessions[N].Rt := ARt;
  FSessions[N].CancelEvent := Event(True);
  Result := ASess.Id;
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
  AId := AddSession(Sess, Rt);
  Result := True;
end;

function TAcpRuntimeHost.LoadSession(const AId, ACwd: string;
  out AErr: string): Boolean;
var
  Sess: TSession;
  Rt: TRuntime;
  Root: string;
begin
  Result := False;
  AErr := '';
  if Find(AId) >= 0 then
    Exit(True);
  Root := ACwd;
  if Root = '' then
    Root := '.';
  try
    Sess := LoadSessionByIdInWorkspace(FHome, EncodeWorkspaceKey(Root), AId);
  except
    on E: TObject do
    begin
      AErr := 'session load failed: ' + CurrentExceptionMessage;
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
  AddSession(Sess, Rt);
  Result := True;
end;

function TAcpRuntimeHost.Prompt(const AId, AText: string;
  const AEmit: TAcpUpdateSink; out AStopReason, AErr: string): Boolean;
var
  I: Integer;
  Text: string;
begin
  Result := False;
  AStopReason := '';
  AErr := '';
  I := Find(AId);
  if I < 0 then
  begin
    AErr := 'unknown session: ' + AId;
    Exit;
  end;
  { A cancel can arrive while the prompt job is still queued; honor it before
    the turn starts instead of resetting the signal away. }
  if FSessions[I].CancelEvent.IsSet then
  begin
    FSessions[I].CancelEvent.Reset;
    AStopReason := 'cancelled';
    Result := True;
    Exit;
  end;
  FSessions[I].CancelEvent.Reset;
  FActiveEmit := AEmit;
  FActiveSessionId := AId;
  FSawDelta := False;
  GAcpHost := Self;
  try
    FSessions[I].Rt.RunTurnText(AText);
    if FSessions[I].CancelEvent.IsSet then
      AStopReason := 'cancelled'
    else
      AStopReason := 'end_turn';
    if (not FSawDelta) and Assigned(AEmit) then
    begin
      Text := LastAssistantText(FSessions[I].Sess);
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
  FActiveEmit := nil;
  FActiveSessionId := '';
  GAcpHost := nil;
end;

procedure TAcpRuntimeHost.Cancel(const AId: string);
var
  I: Integer;
begin
  I := Find(AId);
  if I >= 0 then
  begin
    FSessions[I].CancelEvent.SetEvent;
    FSessions[I].Rt.RequestCancel;
  end;
end;

function NewAcpRuntimeHost(const ACfg: TConfig): IAcpHost;
begin
  Result := TAcpRuntimeHost.Create(ACfg);
end;

end.
