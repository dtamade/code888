unit code888.runtime;
{**
 * runtime FSM + BindSession + RunTurn（D21）。
 * 主路径：Provider → StreamDelta → protocol.FoldStreamDeltas → Session。
 * 禁止 uses FPC SysUtils。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.time,
  code888.protocol,
  code888.session,
  code888.provider,
  code888.tools,
  code888.workspace.permission;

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

  ERuntimeError = class(ECore);

  TRuntime = class
  private
    FSession: TSession;
    FProvider: TLLMProvider;
    FState: TAgentState;
    FOwnsSession: Boolean;
    FTools: array of TToolSpec;
    FPermCtx: TPermissionContext;
    FToolCtx: TToolContext;
    FMaxToolRounds: Integer;
    procedure SetState(const NewState: TAgentState);
    procedure RequireBound;
    procedure AppendStateEvent;
    function StateName(const S: TAgentState): string;
    function NowTs: string;
  public
    constructor Create;
    destructor Destroy; override;

    procedure BindSession(ASession: TSession; AOwnsSession: Boolean = False);
    function CurrentSessionId: string;
    procedure SetProvider(const AProvider: TLLMProvider);
    { S tools 注入：M7 tools Phase 3 注册表注入 runtime }
    procedure SetTools(const ATools: array of TToolSpec);
    { S3 工具执行闭环：权限裁决上下文 + 工具执行上下文 }
    procedure SetPermissionContext(const ACtx: TPermissionContext);
    procedure SetToolContext(const ACtx: TToolContext);
    procedure SetMaxToolRounds(AMax: Integer);
    { D19：Turn 中 AppendEvent 真写盘；Home 临时目录可测 }
    procedure EnableSessionPersist(const AHome, AWorkspaceKey: string);

    procedure RunTurnText(const UserText: string);
    procedure RunTurnMessage(const UserMessage: TMessage);
    procedure Cancel;
    function GetState: TSessionSnapshot;
    function AgentState: TAgentState;
  end;

function AgentStateToStr(const S: TAgentState): string;

implementation

uses
  nextpas.core.json,
  nextpas.core.json.types;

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
  end;
end;

constructor TRuntime.Create;
begin
  inherited Create;
  FSession := nil;
  FProvider := nil;
  FState := asIdle;
  FOwnsSession := False;
  FPermCtx := DefaultPermissionContext;
  FToolCtx.LogicalRoot := '';
  FToolCtx.GitRepo := nil;
  FMaxToolRounds := 10;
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

function TRuntime.NowTs: string;
begin
  { nextpas.core.time uses %Y/%m/%d/%H/%M/%S — not SysUtils patterns }
  Result := FormatDateTime('%Y-%m-%dT%H:%M:%S', DateTimeNow);
end;

procedure TRuntime.SetState(const NewState: TAgentState);
begin
  FState := NewState;
  if FSession <> nil then
    AppendStateEvent;
end;

procedure TRuntime.RequireBound;
begin
  if FSession = nil then
    raise ERuntimeError.Create('RunTurn*/GetState requires BindSession first');
end;

procedure TRuntime.AppendStateEvent;
var
  Ev: TEvent;
  Pay: string;
begin
  if FSession = nil then
    Exit;
  Pay := '{"state":"' + StateName(FState) + '"}';
  Ev := MakeSessionStateEvent(
    FSession.NextId('ev'),
    NowTs,
    'runtime',
    Pay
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

procedure TRuntime.SetTools(const ATools: array of TToolSpec);
var
  I: Integer;
begin
  SetLength(FTools, Length(ATools));
  for I := 0 to High(ATools) do
    FTools[I] := ATools[I];
end;

procedure TRuntime.SetPermissionContext(const ACtx: TPermissionContext);
begin
  FPermCtx := ACtx;
end;

procedure TRuntime.SetToolContext(const ACtx: TToolContext);
begin
  FToolCtx := ACtx;
end;

procedure TRuntime.SetMaxToolRounds(AMax: Integer);
begin
  if AMax < 0 then
    AMax := 0;
  FMaxToolRounds := AMax;
end;

procedure TRuntime.EnableSessionPersist(const AHome, AWorkspaceKey: string);
begin
  RequireBound;
  FSession.EnablePersist(AHome, AWorkspaceKey);
  FSession.SaveMeta;
end;

procedure TRuntime.RunTurnText(const UserText: string);
var
  Msg: TMessage;
begin
  RequireBound;
  Msg := MakeTextMessage(FSession.NextId('msg'), mrUser, UserText);
  RunTurnMessage(Msg);
end;

procedure TRuntime.RunTurnMessage(const UserMessage: TMessage);
var
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Comp: ILLMCompletion;
  Deltas: specialize TArray<TStreamDelta>;
  Asst: TMessage;
  I: Integer;
  Err: string;
  ToolCalls: TToolCallArray;
  Round: Integer;
  ToolMsg: TMessage;
  Parts: array of TPart;
  Spec: TToolSpec;
  Invoke: TToolInvoke;
  PermCtx: TPermissionContext;
  Decision: TPermissionDecision;
  ToolRes: TToolResult;
  Doc: IJsonDocument;
  InputVal: TJsonValue;
  FoundSpec: Boolean;
begin
  RequireBound;
  if FProvider = nil then
    raise ERuntimeError.Create('RunTurn requires SetProvider');

  if not (FState in [asIdle, asCancelled, asFailed, asCompleting]) then
    raise ERuntimeError.Create('illegal turn from state ' + StateName(FState));

  if FState = asCompleting then
    SetState(asIdle);

  SetState(asPreparing);

  FSession.RecordMessage(UserMessage, 'runtime');

  SetState(asInferring);

  SetLength(Msgs, FSession.MessageCount);
  for I := 0 to FSession.MessageCount - 1 do
    Msgs[I] := FSession.GetMessage(I);
  SetLength(Tools, Length(FTools));
  for I := 0 to High(FTools) do
    Tools[I] := FTools[I];

  Comp := FProvider.ChatCompletion(Msgs, Tools);
  Deltas := DrainCompletion(Comp);

  if FState = asCancelled then
    Exit;

  if not FoldStreamDeltas(Deltas, FSession.NextId('msg'), Asst, Err) then
  begin
    SetState(asFailed);
    raise ERuntimeError.Create('FoldStreamDeltas failed: ' + Err);
  end;

  FSession.RecordMessage(Asst, 'runtime');

  { S3: tool 执行闭环——assistant 有 tool_use 则执行并回填 tool_result }
  ToolCalls := CollectToolUses(Asst);
  Round := 0;
  while (Length(ToolCalls) > 0) and (Round < FMaxToolRounds) do
  begin
    if FState = asCancelled then
      Exit;

    SetState(asToolPending);

    SetLength(Parts, Length(ToolCalls));
    for I := 0 to High(ToolCalls) do
    begin
      { 裁决 }
      SetState(asAuthorizing);
      FoundSpec := FindToolSpec(ToolCalls[I].Name, Spec);
      if FoundSpec then
      begin
        PermCtx := FPermCtx;
        PermCtx.CallInput := string(ToolCalls[I].Input);
        Decision := Decide(Spec, PermCtx);
      end
      else
      begin
        Decision.Allowed := False;
        Decision.Reason := 'unknown tool: ' + ToolCalls[I].Name;
        Decision.NeedConfirm := False;
      end;

      if not Decision.Allowed then
      begin
        Parts[I] := MakeToolResultPart(
          MakeToolResultError(ToolCalls[I].Id, esAuthorizing, Decision.Reason));
        Continue;
      end;

      { 执行 }
      SetState(asExecuting);
      Invoke := FindTool(ToolCalls[I].Name);
      if not Assigned(Invoke) then
      begin
        Parts[I] := MakeToolResultPart(
          MakeToolResultError(ToolCalls[I].Id, esExecuting, 'tool invoke not found'));
        Continue;
      end;

      { 解析输入 JSON }
      if TryJsonParse(string(ToolCalls[I].Input), Doc) and Assigned(Doc) then
        InputVal := Doc.Root
      else
      begin
        TryJsonParse('{}', Doc);
        InputVal := Doc.Root;
      end;

      ToolRes := Default(TToolResult);
      if Invoke(FToolCtx, InputVal, ToolRes) then
      begin
        ToolRes.Id := ToolCalls[I].Id;
        if not ToolRes.Ok then
          ToolRes := MakeToolResultError(ToolCalls[I].Id, esExecuting, ToolRes.Error);
      end
      else
      begin
        if ToolRes.Error <> '' then
          ToolRes := MakeToolResultError(ToolCalls[I].Id, esExecuting, ToolRes.Error)
        else
          ToolRes := MakeToolResultError(ToolCalls[I].Id, esExecuting, 'tool returned false');
      end;
      Parts[I] := MakeToolResultPart(ToolRes);
    end;

    { 构建 tool_result 消息回填 session }
    SetState(asObserving);
    ToolMsg := Default(TMessage);
    ToolMsg.Id := FSession.NextId('msg');
    ToolMsg.Role := mrTool;
    ToolMsg.Parts := Parts;
    FSession.RecordMessage(ToolMsg, 'runtime');

    { 重新推理 }
    Inc(Round);
    SetState(asInferring);

    SetLength(Msgs, FSession.MessageCount);
    for I := 0 to FSession.MessageCount - 1 do
      Msgs[I] := FSession.GetMessage(I);

    Comp := FProvider.ChatCompletion(Msgs, Tools);
    Deltas := DrainCompletion(Comp);

    if FState = asCancelled then
      Exit;

    if not FoldStreamDeltas(Deltas, FSession.NextId('msg'), Asst, Err) then
    begin
      SetState(asFailed);
      raise ERuntimeError.Create('FoldStreamDeltas failed: ' + Err);
    end;

    FSession.RecordMessage(Asst, 'runtime');
    ToolCalls := CollectToolUses(Asst);
  end;

  { Turn 成功后刷 meta（RecordMessage 已刷；显式保证 counts/updated_at 对齐） }
  if FSession.PersistEnabled then
    FSession.SaveMeta;

  SetState(asCompleting);
  SetState(asIdle);
end;

procedure TRuntime.Cancel;
var
  Ev: TEvent;
  Pay: string;
begin
  if FSession = nil then
  begin
    FState := asCancelled;
    Exit;
  end;
  { 不经 SetState，避免无 reason 的重复行；一条带 reason 的 session_state }
  FState := asCancelled;
  Pay := '{"state":"Cancelled","reason":"user_cancel"}';
  Ev := MakeSessionStateEvent(
    FSession.NextId('ev'),
    NowTs,
    'runtime',
    Pay
  );
  try
    FSession.AppendEvent(Ev);
  except
    on E: ESessionOpFailed do
      { 落盘失败不吞状态；目录仍保留（D21） }
      ;
  end;
  if FSession.PersistEnabled then
    FSession.SaveMeta;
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
