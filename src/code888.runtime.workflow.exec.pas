unit code888.runtime.workflow.exec;

{**
 * K11 workflow 运行时绑定（T-31 / G-14）。
 *
 * 职责：把纯执行器 `runtime.workflow.run` 接到真实运行面：
 *   - 每个 phase 调 `TRuntime.RunTurnText`（一次主 turn，消息/工具/压缩全走
 *     既有链路，不复制第二套 turn 语义）；
 *   - 每条 journal 条目以 `EK_WORKFLOW_JOURNAL` 追加到 session（载荷单源
 *     `WorkflowJournalToEventPayload`）；
 *   - turn 异常转成具名 phase 失败，交由执行器写 `run_failed`。
 *
 * 单源：CLI `workflow run` 与 TUI `/workflow run` 共用本绑定，禁各自复制。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.errors,
  nextpas.core.text.conv,
  nextpas.core.json,
  nextpas.core.json.value,
  code888.protocol,
  code888.session,
  code888.runtime,
  code888.runtime.workflow,
  code888.runtime.workflow.run;

const
  { workflow run 状态词（CLI/TUI 共词；无 run_started = none） }
  kWorkflowStateNone = 'none';
  kWorkflowStateIncomplete = 'incomplete';
  kWorkflowStateFinished = 'finished';
  kWorkflowStateFailed = 'failed';
  kWorkflowStateCancelled = 'cancelled';

  { 无任何 workflow 事件时的状态行（CLI/TUI 共词） }
  kWorkflowNoRunsText = 'no workflow runs';

type
  TWorkflowStatus = record
    Name: string;
    State: string;
    Steps: Integer;
    Phases: Integer;
    Error: string;
  end;

{ 从 session 事件轨推导**最近一次** workflow run 的状态（只读；无事件 =
  state=none）。事件形状单源 EK_WORKFLOW_JOURNAL + WorkflowJournalToEventPayload。 }
function WorkflowStatusForSession(ASess: TSession): TWorkflowStatus;

{ 同上，只统计 name 匹配的 run（TUI 当前会话可先后跑多个 workflow；
  空 name = 最近一次，与无参版本逐字同义）。 }
function WorkflowStatusForSessionNamed(ASess: TSession;
  const AName: string): TWorkflowStatus;

{ 一次刚跑完的结果 → 状态（CLI/TUI 回执共用；失败只带 Error）。 }
function WorkflowStatusOfRun(const AMeta: TWorkflowMeta;
  const AResult: TWorkflowRunResult): TWorkflowStatus;

{ 状态行（单源；CLI `workflow status` 与 TUI `/workflow status` 同词）。 }
function WorkflowStatusLine(const AStatus: TWorkflowStatus): string;

{ TUI 命名查询的展示行：无记录时带 name（`workflow demo not run`），
  其余与 WorkflowStatusLine 逐字同文。 }
function WorkflowStatusNoteText(const AName: string;
  const AStatus: TWorkflowStatus): string;

{ 在已绑定 provider/session 的运行时上顺序跑完整个 workflow。
  False = 未成功（AResult.Error 具名；取消时 AResult.Cancelled=True）。 }
function WorkflowExecOnRuntime(ARt: TRuntime; ASess: TSession;
  const AMeta: TWorkflowMeta; AMaxSteps: Integer;
  ACancelled: TWorkflowCancelFunc;
  out AResult: TWorkflowRunResult): Boolean;

implementation

uses
  nextpas.core.time;

type
  TWorkflowRuntimeBinding = class
  private
    FRt: TRuntime;
    FSess: TSession;
  public
    constructor Create(ARt: TRuntime; ASess: TSession);
    function Turn(const APhaseTitle, APrompt: string; AIndex: Integer;
      out AErr: string): Boolean;
    procedure Sink(const APayload: string);
  end;

constructor TWorkflowRuntimeBinding.Create(ARt: TRuntime; ASess: TSession);
begin
  inherited Create;
  FRt := ARt;
  FSess := ASess;
end;

function TWorkflowRuntimeBinding.Turn(const APhaseTitle, APrompt: string;
  AIndex: Integer; out AErr: string): Boolean;
begin
  Result := False;
  AErr := '';
  if FRt = nil then
  begin
    AErr := 'workflow runtime unavailable';
    Exit;
  end;
  try
    FRt.RunTurnText(APrompt);
    Result := True;
  except
    on E: ERuntimeError do
      AErr := E.Message;
    on E: Exception do
      if Trim(E.Message) <> '' then
        AErr := E.Message
      else
        AErr := 'workflow phase failed: ' + APhaseTitle;
  end;
end;

procedure TWorkflowRuntimeBinding.Sink(const APayload: string);
begin
  if FSess = nil then
    Exit;
  FSess.AppendEvent(MakeEvent(FSess.NextId('ev'),
    FormatDateTime('%Y-%m-%dT%H:%M:%S', DateTimeNow), 'runtime',
    EK_WORKFLOW_JOURNAL, TOwnedJson(APayload)));
end;

{ ── 只读状态推导 ── }

function JsonStrField(const AJson, AKey: string): string;
var
  Doc: IJsonDocument;
  V: TJsonValue;
begin
  Result := '';
  if AJson = '' then
    Exit;
  Doc := JsonParse(AJson);
  if Doc.HasError then
    Exit;
  V := Doc.Root.Get(AKey);
  if V.IsValid and V.IsStr then
    Result := V.AsStr.ToString;
end;

function JsonIntField(const AJson, AKey: string): Integer;
var
  Doc: IJsonDocument;
  V: TJsonValue;
begin
  Result := 0;
  if AJson = '' then
    Exit;
  Doc := JsonParse(AJson);
  if Doc.HasError then
    Exit;
  V := Doc.Root.Get(AKey);
  if V.IsValid then
    Result := Integer(V.AsInt);
end;

function JsonBoolField(const AJson, AKey: string): Boolean;
var
  Doc: IJsonDocument;
  V: TJsonValue;
begin
  Result := False;
  if AJson = '' then
    Exit;
  Doc := JsonParse(AJson);
  if Doc.HasError then
    Exit;
  V := Doc.Root.Get(AKey);
  if V.IsValid and V.IsBool then
    Result := V.AsBool;
end;

function WorkflowStatusForSession(ASess: TSession): TWorkflowStatus;
begin
  Result := WorkflowStatusForSessionNamed(ASess, '');
end;

function WorkflowStatusForSessionNamed(ASess: TSession;
  const AName: string): TWorkflowStatus;
var
  I: Integer;
  Ev: TEvent;
  LKind, LValue, LName: string;
begin
  Result := Default(TWorkflowStatus);
  Result.State := kWorkflowStateNone;
  if ASess = nil then
    Exit;
  for I := 0 to ASess.EventCount - 1 do
  begin
    Ev := ASess.GetEvent(I);
    if Ev.Kind <> EK_WORKFLOW_JOURNAL then
      Continue;
    LKind := JsonStrField(string(Ev.Payload), 'kind');
    LValue := JsonStrField(string(Ev.Payload), 'value');
    LName := JsonStrField(LValue, 'name');
    if (AName <> '') and (LName <> AName) then
      Continue;
    { 终态事件自带 name/steps：即使 run_started 落在事件窗口外也能自证。 }
    if (LName <> '') and (Result.Name = '') then
      Result.Name := LName;
    if LKind = kWorkflowRunStarted then
    begin
      Result.Name := LName;
      Result.Phases := JsonIntField(LValue, 'phases');
      Result.Steps := 0;
      Result.Error := '';
      Result.State := kWorkflowStateIncomplete;
    end
    else if LKind = kWorkflowRunStepFinished then
    begin
      if (Result.State = kWorkflowStateIncomplete) and
        JsonBoolField(LValue, 'ok') then
        Inc(Result.Steps);
    end
    else if LKind = kWorkflowRunFinished then
    begin
      { 终端事件自带 name：窗口外合成的终态也要能刷新「最近一次」的名字。 }
      if LName <> '' then
        Result.Name := LName;
      Result.State := kWorkflowStateFinished;
      Result.Steps := JsonIntField(LValue, 'steps');
      Result.Error := '';
    end
    else if LKind = kWorkflowRunFailed then
    begin
      if LName <> '' then
        Result.Name := LName;
      Result.State := kWorkflowStateFailed;
      Result.Steps := JsonIntField(LValue, 'steps');
      Result.Error := JsonStrField(LValue, 'error');
    end
    else if LKind = kWorkflowRunCancelled then
    begin
      if LName <> '' then
        Result.Name := LName;
      Result.State := kWorkflowStateCancelled;
      Result.Steps := JsonIntField(LValue, 'steps');
      Result.Error := '';
    end;
  end;
end;

function WorkflowStatusLine(const AStatus: TWorkflowStatus): string;
begin
  if (AStatus.State = '') or (AStatus.State = kWorkflowStateNone) then
  begin
    Result := kWorkflowNoRunsText;
    Exit;
  end;
  Result := 'workflow ' + AStatus.Name + ' ' + AStatus.State +
    ' steps=' + IntToStr(AStatus.Steps);
  if Trim(AStatus.Error) <> '' then
    Result := Result + ' error=' + AStatus.Error;
end;

function WorkflowStatusNoteText(const AName: string;
  const AStatus: TWorkflowStatus): string;
begin
  if (AStatus.State = '') or (AStatus.State = kWorkflowStateNone) then
  begin
    if AName <> '' then
      Result := 'workflow ' + AName + ' not run'
    else
      Result := kWorkflowNoRunsText;
    Exit;
  end;
  Result := WorkflowStatusLine(AStatus);
end;

function WorkflowStatusOfRun(const AMeta: TWorkflowMeta;
  const AResult: TWorkflowRunResult): TWorkflowStatus;
begin
  Result := Default(TWorkflowStatus);
  Result.Name := AMeta.Name;
  Result.Phases := Length(AMeta.Phases);
  Result.Steps := AResult.Steps;
  if AResult.Ok then
    Result.State := kWorkflowStateFinished
  else if AResult.Cancelled then
    Result.State := kWorkflowStateCancelled
  else
  begin
    Result.State := kWorkflowStateFailed;
    Result.Error := AResult.Error;
  end;
end;

function WorkflowExecOnRuntime(ARt: TRuntime; ASess: TSession;
  const AMeta: TWorkflowMeta; AMaxSteps: Integer;
  ACancelled: TWorkflowCancelFunc;
  out AResult: TWorkflowRunResult): Boolean;
var
  Runner: TWorkflowRunner;
  Binding: TWorkflowRuntimeBinding;
begin
  AResult := Default(TWorkflowRunResult);
  AResult.FailedIndex := -1;
  Runner := TWorkflowRunner.Create(AMeta, AMaxSteps);
  try
    Binding := TWorkflowRuntimeBinding.Create(ARt, ASess);
    try
      AResult := Runner.Execute(@Binding.Turn, @Binding.Sink, ACancelled);
    finally
      Binding.Free;
    end;
  finally
    Runner.Free;
  end;
  Result := AResult.Ok;
end;

end.
