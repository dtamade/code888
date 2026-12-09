unit code888.runtime.state;
{**
 * runtime state 簇（God-object 拆分第六片）。
 * AgentState FSM + Cancel 状态机单源，资源/异常路径完整。
 * 对照 codex session state machine 显式转移表。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.time,
  nextpas.core.thread.intf,
  code888.protocol,
  code888.session;

type
  TStateEnum = (
    seIdle,
    sePreparing,
    seInferring,
    seToolPending,
    seAuthorizing,
    seExecuting,
    seObserving,
    seCompleting,
    seCancelled,
    seFailed,
    sePausedWorkspace
  );

  TRuntimeState = class
  private
    FSession: TSession;
    FState: TStateEnum;
    FTurnCancel: ICancellationSource;
    FCancelEventRecorded: Boolean;
    function NowTs: string;
    function StateName(const S: TStateEnum): string;
  public
    constructor Create;
    procedure BindSession(ASession: TSession);
    procedure SetState(const NewState: TStateEnum; AOnRetryClear: TProcedure = nil);
    { 事件单源：turn_finished / Failed 落轨（门面薄委托；nil 会话 no-op） }
    procedure AppendTurnFinished(const AReason: string);
    procedure AppendFail(const AReason: string);
    function CancelPending: Boolean;
    procedure RequestCancel;
    procedure CancelSync;
    procedure NewTurnCancel;
    function AgentState: TStateEnum;
    function StateStr: string;
    property TurnCancel: ICancellationSource read FTurnCancel;
    property CancelEventRecorded: Boolean read FCancelEventRecorded write FCancelEventRecorded;
  end;

{ E-T2 turn_finished reason 枚举冻结单源（开放串备选已否决：开放串不可断言，
  冻结可测；越界 other 兜底；改词即红；turn/compact/hosts 三调用方经
  AppendTurnFinished 统一归一，调用方传裸词亦收敛）。 }
const
  kTurnFinishedMaxSteps = 'max_steps';
  kTurnFinishedDoomLoop = 'doom_loop';
  kTurnFinishedHookStop = 'hook_stop';
  kTurnFinishedOther = 'other';

function TurnFinishedReasonNormalize(const AReason: string): string; inline;

function AgentStateToStr(const S: TStateEnum): string;

implementation

uses
  nextpas.core.json,
  nextpas.core.json.builder,
  nextpas.core.thread.cancel,
  code888.runtime.outcome;

function AgentStateToStr(const S: TStateEnum): string;
begin
  case S of
    seIdle: Result := 'Idle';
    sePreparing: Result := 'Preparing';
    seInferring: Result := 'Inferring';
    seToolPending: Result := 'ToolPending';
    seAuthorizing: Result := 'Authorizing';
    seExecuting: Result := 'Executing';
    seObserving: Result := 'Observing';
    seCompleting: Result := 'Completing';
    seCancelled: Result := 'Cancelled';
    seFailed: Result := 'Failed';
    sePausedWorkspace: Result := 'PausedWorkspace';
  end;
end;

{ E-T2 turn_finished reason 归一实体（冻结三值透传，越界 other 兜底；
  turn/compact/hosts 三调用方经 AppendTurnFinished 统一归一）。 }
function TurnFinishedReasonNormalize(const AReason: string): string; inline;
begin
  if (AReason = kTurnFinishedMaxSteps) or
    (AReason = kTurnFinishedDoomLoop) or
    (AReason = kTurnFinishedHookStop) then
    Exit(AReason);
  Result := kTurnFinishedOther;
end;

constructor TRuntimeState.Create;
begin
  inherited Create;
  FState := seIdle;
  FTurnCancel := nil;
  FCancelEventRecorded := False;
end;

procedure TRuntimeState.BindSession(ASession: TSession);
begin
  FSession := ASession;
  FState := seIdle;
end;

function TRuntimeState.NowTs: string;
begin
  Result := FormatDateTime('%Y-%m-%dT%H:%M:%S', DateTimeNow);
end;

function TRuntimeState.StateName(const S: TStateEnum): string;
begin
  Result := AgentStateToStr(S);
end;

procedure TRuntimeState.SetState(const NewState: TStateEnum; AOnRetryClear: TProcedure);
var
  Ev: TEvent;
  B: IJsonBuilder;
begin
  FState := NewState;
  if Assigned(AOnRetryClear) then
    AOnRetryClear();
  if FSession <> nil then
  begin
    B := JsonBuilder(64);
    B.BeginObject;
    B.Key('state'); B.Str(StateName(FState));
    B.EndObject;
    Ev := MakeSessionStateEvent(FSession.NextId('ev'), NowTs, 'runtime', B.ToString);
    FSession.AppendEvent(Ev);
  end;
end;

procedure TRuntimeState.AppendTurnFinished(const AReason: string);
var
  B: IJsonBuilder;
  N: string;
  Inp: TTurnOutcomeInputs;
  Outc: TTurnOutcome;
begin
  if FSession = nil then
    Exit;
  N := TurnFinishedReasonNormalize(AReason);
  B := JsonBuilder(64);
  B.BeginObject;
  B.Key('reason'); B.Str(N);
  B.EndObject;
  FSession.AppendEvent(MakeEvent(FSession.NextId('ev'), NowTs, 'runtime',
    EK_TURN_FINISHED, TOwnedJson(B.ToString)));
  { F03：终态代数事件（与 turn_finished 同域；reason 保留原词）。 }
  Inp := DefaultTurnOutcomeInputs;
  if N = kTurnFinishedMaxSteps then Inp.MaxSteps := True
  else if N = kTurnFinishedDoomLoop then Inp.Failed := True
  else if N = kTurnFinishedHookStop then Inp.HookStop := True
  else Inp.Failed := True;
  Outc := TurnOutcomeOf(Inp);
  B := JsonBuilder(128);
  B.BeginObject;
  B.Key('reason'); B.Str(N);
  B.Key('outcome'); B.Str(TurnOutcomeToStr(Outc));
  B.EndObject;
  FSession.AppendEvent(MakeEvent(FSession.NextId('ev'), NowTs, 'runtime',
    EK_TURN_OUTCOME, TOwnedJson(B.ToString)));
end;

procedure TRuntimeState.AppendFail(const AReason: string);
var
  Ev: TEvent;
  B: IJsonBuilder;
begin
  if FSession = nil then
    Exit;
  B := JsonBuilder(64);
  B.BeginObject;
  B.Key('state'); B.Str('Failed');
  B.Key('reason'); B.Str(AReason);
  B.EndObject;
  Ev := MakeSessionStateEvent(
    FSession.NextId('ev'),
    NowTs,
    'runtime',
    B.ToString
  );
  FSession.AppendEvent(Ev);
end;

function TRuntimeState.CancelPending: Boolean;
var
  Ev: TEvent;
  B: IJsonBuilder;
begin
  { 令牌直查（M8 S14 C1 同式）：turn 中途的 SetState 转移会覆盖 seCancelled，
    仅读 FState 会在“取消落在工具执行段”时误判为未取消（B65 实测：exec 被
    Kill 后 turn 照常 asObserving/asInferring 转移，ReInfer 打断处按
    CancelPending 落 asFailed）。令牌同 turn 内只置位不清除，跨 turn 由
    NewTurnCancel 重建，故稳定。 }
  Result := (FState = seCancelled) or
    ((FTurnCancel <> nil) and (FTurnCancel.Token <> nil) and
     FTurnCancel.Token.IsCancelled);
  if not Result then Exit;
  if FCancelEventRecorded then Exit;
  FCancelEventRecorded := True;
  if FSession = nil then Exit;
  B := JsonBuilder(64);
  B.BeginObject;
  B.Key('state'); B.Str('Cancelled');
  B.Key('reason'); B.Str('user_cancel');
  B.EndObject;
  Ev := MakeSessionStateEvent(FSession.NextId('ev'), NowTs, 'runtime', B.ToString);
  try
    FSession.AppendEvent(Ev);
  except
    on E: ESessionOpFailed do
      ;
  end;
end;

procedure TRuntimeState.RequestCancel;
begin
  if FTurnCancel <> nil then
    FTurnCancel.Cancel;
  FState := seCancelled;
end;

procedure TRuntimeState.CancelSync;
begin
  if FSession = nil then
  begin
    FState := seCancelled;
    Exit;
  end;
  if FTurnCancel <> nil then
    FTurnCancel.Cancel;
  FState := seCancelled;
  FCancelEventRecorded := False;
  CancelPending;
  if FSession.PersistEnabled then
    FSession.FlushPersist;
end;

procedure TRuntimeState.NewTurnCancel;
begin
  FTurnCancel := CreateCancellationSource;
  FCancelEventRecorded := False;
end;

function TRuntimeState.AgentState: TStateEnum;
begin
  Result := FState;
end;

function TRuntimeState.StateStr: string;
begin
  Result := AgentStateToStr(FState);
end;

end.
