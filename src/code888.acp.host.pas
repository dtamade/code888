{ acp.host — runtime-backed ACP host (I01a golden slice).

  One Host owns a small map of ACP session ids -> TSession/TRuntime. Prompt is
  synchronous in this slice: RunTurnText then emit the last assistant text as
  one agent_message_chunk. Tools stay off so no permission prompt is needed;
  permission remains a later I01a slice. }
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
  code888.protocol.types,
  code888.session,
  code888.runtime,
  code888.provider,
  code888.provider.assemble;

type
  TAcpSession = record
    Id: string;
    Root: string;
    Sess: TSession;
    Rt: TRuntime;
  end;

  TAcpRuntimeHost = class(TInterfacedObject, IAcpHost)
  private
    FHome: string;
    FCfg: TConfig;
    FSessions: array of TAcpSession;
    function Find(const AId: string): Integer;
    function AddSession(ASess: TSession; ARt: TRuntime): string;
  public
    constructor Create(const ACfg: TConfig);
    destructor Destroy; override;
    function NewSession(const ACwd: string; out AId, AErr: string): Boolean;
    function LoadSession(const AId, ACwd: string; out AErr: string): Boolean;
    function Prompt(const AId, AText: string; const AEmit: TAcpUpdateSink;
      out AStopReason, AErr: string): Boolean;
    procedure Cancel(const AId: string);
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
  for I := 0 to High(FSessions) do
  begin
    FSessions[I].Rt.Free;
    FSessions[I].Sess.Free;
  end;
  SetLength(FSessions, 0);
  inherited Destroy;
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

function TAcpRuntimeHost.AddSession(ASess: TSession; ARt: TRuntime): string;
var
  N: Integer;
begin
  N := Length(FSessions);
  SetLength(FSessions, N + 1);
  FSessions[N].Id := ASess.Id;
  FSessions[N].Root := ASess.Root;
  FSessions[N].Sess := ASess;
  FSessions[N].Rt := ARt;
  Result := ASess.Id;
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
      Rt.SetProvider(ResolveNamedProvider(ConfiguredProviderName));
      if FCfg <> nil then
        Rt.Assembly.ApplyConfig(FCfg);
      Rt.BindSession(Sess, False);
      Rt.SetTools([]);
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
begin
  Result := False;
  AErr := '';
  if Find(AId) >= 0 then
    Exit(True);
  try
    Sess := LoadSessionByIdInWorkspace(FHome, EncodeWorkspaceKey(ACwd), AId);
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
      Rt.SetProvider(ResolveNamedProvider(ConfiguredProviderName));
      if FCfg <> nil then
        Rt.Assembly.ApplyConfig(FCfg);
      Rt.BindSession(Sess, False);
      Rt.SetTools([]);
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
  try
    FSessions[I].Rt.RunTurnText(AText);
    Text := LastAssistantText(FSessions[I].Sess);
    if Assigned(AEmit) and (Text <> '') then
      AEmit(Text);
    AStopReason := 'end_turn';
    Result := True;
  except
    on E: TObject do
    begin
      AErr := 'prompt failed: ' + CurrentExceptionMessage;
      AStopReason := 'refusal';
    end;
  end;
end;

procedure TAcpRuntimeHost.Cancel(const AId: string);
var
  I: Integer;
begin
  I := Find(AId);
  if I >= 0 then
    FSessions[I].Rt.RequestCancel;
end;

function NewAcpRuntimeHost(const ACfg: TConfig): IAcpHost;
begin
  Result := TAcpRuntimeHost.Create(ACfg);
end;

end.
