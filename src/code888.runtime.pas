unit code888.runtime;
{**
 * runtime 最小 FSM + BindSession + RunTurnText（Phase 1 / D21）。
 * 不 uses core.http / git / fs；只经 TLLMProvider。
 *}

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils,
  code888.protocol,
  code888.session,
  code888.provider;

type
  TAgentState = (
    asIdle,
    asPreparing,
    asInferring,
    asToolPending,
    asAuthorizing,
    asExecuting,
    asObserving,
    asCompleting,
    asCancelled,
    asFailed,
    asPausedWorkspace
  );

  ERuntimeError = class(Exception);

  TRuntime = class
  private
    FSession: TSession;
    FProvider: TLLMProvider;
    FState: TAgentState;
    FOwnsSession: Boolean;
    procedure SetState(const NewState: TAgentState);
    procedure RequireBound;
    procedure AppendStateEvent(const Kind: string);
    function StateName(const S: TAgentState): string;
  public
    constructor Create;
    destructor Destroy; override;

    procedure BindSession(ASession: TSession; AOwnsSession: Boolean = False);
    function CurrentSessionId: string;
    procedure SetProvider(const AProvider: TLLMProvider);

    procedure RunTurnText(const UserText: string);
    procedure RunTurnMessage(const UserMessage: TMessage);
    procedure Cancel;
    function GetState: TSessionSnapshot;
    function AgentState: TAgentState;
  end;

function AgentStateToStr(const S: TAgentState): string;

implementation

function AgentStateToStr(const S: TAgentState): string;
begin
  case S of
    asIdle: Result := 'Idle';
    asPreparing: Result := 'Preparing';
    asInferring: Result := 'Inferring';
    asToolPending: Result := 'ToolPending';
    asAuthorizing: Result := 'Authorizing';
    asExecuting: Result := 'Executing';
    asObserving: Result := 'Observing';
    asCompleting: Result := 'Completing';
    asCancelled: Result := 'Cancelled';
    asFailed: Result := 'Failed';
    asPausedWorkspace: Result := 'PausedWorkspace';
  else
    Result := 'Unknown';
  end;
end;

constructor TRuntime.Create;
begin
  inherited Create;
  FSession := nil;
  FProvider := nil;
  FState := asIdle;
  FOwnsSession := False;
end;

destructor TRuntime.Destroy;
begin
  if FOwnsSession and (FSession <> nil) then
    FSession.Free;
  FSession := nil;
  FProvider := nil;
  inherited Destroy;
end;

function TRuntime.StateName(const S: TAgentState): string;
begin
  Result := AgentStateToStr(S);
end;

procedure TRuntime.SetState(const NewState: TAgentState);
begin
  FState := NewState;
  if FSession <> nil then
    AppendStateEvent('session_state');
end;

procedure TRuntime.RequireBound;
begin
  if FSession = nil then
    raise ERuntimeError.Create('RunTurn*/GetState requires BindSession first');
end;

procedure TRuntime.AppendStateEvent(const Kind: string);
var
  Ev: TEvent;
begin
  if FSession = nil then
    Exit;
  Ev := MakeEvent(
    FSession.NextId('ev'),
    FormatDateTime('yyyy-mm-dd"T"hh:nn:ss', Now),
    'runtime',
    Kind,
    '{"state":"' + StateName(FState) + '"}'
  );
  FSession.AppendEvent(Ev);
end;

procedure TRuntime.BindSession(ASession: TSession; AOwnsSession: Boolean);
begin
  if FOwnsSession and (FSession <> nil) and (FSession <> ASession) then
    FSession.Free;
  FSession := ASession;
  FOwnsSession := AOwnsSession;
  FState := asIdle;
end;

function TRuntime.CurrentSessionId: string;
begin
  if FSession = nil then
    Result := ''
  else
    Result := FSession.Id;
end;

procedure TRuntime.SetProvider(const AProvider: TLLMProvider);
begin
  FProvider := AProvider;
end;

procedure TRuntime.RunTurnText(const UserText: string);
var
  Msg: TMessage;
begin
  RequireBound;
  Msg := MakeTextMessage(FSession.NextId('msg'), 'user', UserText);
  RunTurnMessage(Msg);
end;

procedure TRuntime.RunTurnMessage(const UserMessage: TMessage);
var
  LLMMsgs: array of TLLMMessage;
  Tools: array of TLLMToolSpec;
  Stream: TStream;
  Reply: string;
  Asst: TMessage;
  Ev: TEvent;
  I: Integer;
begin
  RequireBound;
  if FProvider = nil then
    raise ERuntimeError.Create('RunTurn requires SetProvider');

  { 合法路径：Idle → Preparing → Inferring → Completing → Idle
    禁止 Idle 直接 Executing 当成功 }
  if not (FState in [asIdle, asCancelled, asFailed, asCompleting]) then
    raise ERuntimeError.CreateFmt('illegal turn from state %s', [StateName(FState)]);

  if FState = asCompleting then
    SetState(asIdle);

  SetState(asPreparing);

  FSession.AppendMessage(UserMessage);
  Ev := MakeEvent(
    FSession.NextId('ev'),
    FormatDateTime('yyyy-mm-dd"T"hh:nn:ss', Now),
    'runtime',
    'message_appended',
    '{"role":"user"}'
  );
  FSession.AppendEvent(Ev);

  SetState(asInferring);

  SetLength(LLMMsgs, FSession.MessageCount);
  for I := 0 to FSession.MessageCount - 1 do
    LLMMsgs[I] := MessageToLLM(FSession.GetMessage(I));
  SetLength(Tools, 0);

  Stream := nil;
  try
    Stream := FProvider.ChatCompletion(LLMMsgs, Tools);
    Reply := ReadStreamToString(Stream);
  finally
    Stream.Free;
  end;

  if FState = asCancelled then
    Exit;

  Asst := MakeTextMessage(FSession.NextId('msg'), 'assistant', Reply);
  FSession.AppendMessage(Asst);
  Ev := MakeEvent(
    FSession.NextId('ev'),
    FormatDateTime('yyyy-mm-dd"T"hh:nn:ss', Now),
    'runtime',
    'message_appended',
    '{"role":"assistant"}'
  );
  FSession.AppendEvent(Ev);

  SetState(asCompleting);
  SetState(asIdle);
end;

procedure TRuntime.Cancel;
begin
  { Cancel ≠ 删会话目录 / 丢树（P1 无树）；只改状态 + Event }
  if FSession = nil then
  begin
    FState := asCancelled;
    Exit;
  end;
  SetState(asCancelled);
end;

function TRuntime.GetState: TSessionSnapshot;
begin
  RequireBound;
  Result := FSession.SnapshotOf(StateName(FState));
end;

function TRuntime.AgentState: TAgentState;
begin
  Result := FState;
end;

end.
