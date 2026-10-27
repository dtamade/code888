unit code888.runtime.workflow.run;

{**
 * K11 workflow 顺序执行器（T-31 / G-14）。
 *
 * 语义（oracle 裁决 A）：一个 phase = 一次主 turn，顺序执行；
 *   - 执行前先 validate + max_steps 上限检查，失败零事件零 provider 调用；
 *   - 生命周期事件经 `TWorkflowEventSink` 交给调用方落轨（CLI/TUI 都追加
 *     `EK_WORKFLOW_JOURNAL` 到 session，形状单源
 *     `WorkflowJournalToEventPayload`）；
 *   - 事件序固定：run_started, Phase, step_finished, …, run_finished；
 *     失败尾：…, step_finished(ok=false), run_failed；取消尾：run_cancelled；
 *   - 取消只在 step 边界检查（确定性；turn 内取消由 runtime 自己处理）；
 *   - max_steps > 0 时是**绝对上限**：phase 数超限即 fail-fast，绝不截断。
 *
 * 边界：本单元不依赖 runtime/session/provider（回调注入），可纯内存门测；
 * 真实绑定见 code888.runtime.workflow.exec。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.json.builder,
  nextpas.core.text.conv,
  code888.runtime.workflow;

const
  { 生命周期 kind（journal 条目 kind；字符串单源，测试同词） }
  kWorkflowRunStarted = 'run_started';
  kWorkflowRunStepFinished = 'step_finished';
  kWorkflowRunFinished = 'run_finished';
  kWorkflowRunFailed = 'run_failed';
  kWorkflowRunCancelled = 'run_cancelled';

  { 错误文本单源 }
  kWorkflowRunNoPhasesText = 'workflow has no phases';
  kWorkflowRunMaxStepsPrefix = 'workflow max_steps exceeded: ';
  kWorkflowRunJournalFullText = 'workflow journal full';
  kWorkflowRunCancelledText = 'workflow cancelled';
  kWorkflowRunPhaseFailedPrefix = 'workflow phase failed: ';

type
  { 单 phase 主 turn：False = 失败（AErr 供 run_failed 记录）。 }
  TWorkflowTurnFunc = function(const APhaseTitle, APrompt: string;
    AIndex: Integer; out AErr: string): Boolean of object;
  { journal 载荷 sink（已是 WorkflowJournalToEventPayload 形）。 }
  TWorkflowEventSink = procedure(const APayload: string) of object;
  { step 边界取消检查；nil = 永不取消。 }
  TWorkflowCancelFunc = function: Boolean of object;

  TWorkflowRunResult = record
    Ok: Boolean;
    Cancelled: Boolean;
    Steps: Integer;
    FailedIndex: Integer;
    Error: string;
  end;

  TWorkflowRunner = class
  private
    FMeta: TWorkflowMeta;
    FMaxSteps: Integer;
    FRun: TWorkflowRun;
    FSink: TWorkflowEventSink;
    function Emit(const AKind, AValue: string): Boolean;
    function EmitLast: Boolean;
  public
    constructor Create(const AMeta: TWorkflowMeta; AMaxSteps: Integer);
    destructor Destroy; override;
    { 纯校验（meta 内容 + max_steps 上限）；不产生事件。 }
    function Validate(out AErr: string): Boolean;
    { 执行；Validate 失败时直接回 Error 且零事件。 }
    function Execute(ATurn: TWorkflowTurnFunc; ASink: TWorkflowEventSink;
      ACancelled: TWorkflowCancelFunc): TWorkflowRunResult;
    function Journal: TWorkflowJournal;
    function Meta: TWorkflowMeta;
  end;

{ phase 提示词（纯函数；确定性，无 wall-clock） }
function WorkflowPhasePrompt(const AMeta: TWorkflowMeta;
  AIndex: Integer): string;

implementation

constructor TWorkflowRunner.Create(const AMeta: TWorkflowMeta;
  AMaxSteps: Integer);
begin
  inherited Create;
  FMeta := AMeta;
  FMaxSteps := AMaxSteps;
  FRun := TWorkflowRun.Create(AMeta);
  FSink := nil;
end;

destructor TWorkflowRunner.Destroy;
begin
  FRun.Free;
  inherited Destroy;
end;

function TWorkflowRunner.Journal: TWorkflowJournal;
begin
  Result := FRun.Journal;
end;

function TWorkflowRunner.Meta: TWorkflowMeta;
begin
  Result := FMeta;
end;

function WorkflowPhasePrompt(const AMeta: TWorkflowMeta;
  AIndex: Integer): string;
begin
  Result := '';
  if (AIndex < 0) or (AIndex > High(AMeta.Phases)) then
    Exit;
  Result := 'Workflow: ' + AMeta.Name + #10 + 'Phase ' +
    IntToStr(AIndex + 1) + '/' + IntToStr(Length(AMeta.Phases)) + ': ' +
    AMeta.Phases[AIndex].Title;
  if Trim(AMeta.Phases[AIndex].Detail) <> '' then
    Result := Result + #10#10 + AMeta.Phases[AIndex].Detail;
end;

function TWorkflowRunner.Validate(out AErr: string): Boolean;
begin
  Result := False;
  AErr := '';
  if not WorkflowValidateMeta(FMeta, AErr) then
    Exit;
  if Length(FMeta.Phases) = 0 then
  begin
    AErr := kWorkflowRunNoPhasesText;
    Exit;
  end;
  if (FMaxSteps > 0) and (Length(FMeta.Phases) > FMaxSteps) then
  begin
    AErr := kWorkflowRunMaxStepsPrefix + IntToStr(Length(FMeta.Phases)) +
      ' phases > ' + IntToStr(FMaxSteps);
    Exit;
  end;
  Result := True;
end;

function TWorkflowRunner.Emit(const AKind, AValue: string): Boolean;
var
  E: TWorkflowJournalEntry;
begin
  Result := FRun.Journal.RecordEntry(AKind, AValue);
  if not Result then
    Exit;
  E := FRun.Journal.EntryAt(FRun.Journal.Count - 1);
  if Assigned(FSink) then
    FSink(WorkflowJournalToEventPayload(E));
end;

function TWorkflowRunner.EmitLast: Boolean;
var
  E: TWorkflowJournalEntry;
begin
  Result := FRun.Journal.Count > 0;
  if not Result then
    Exit;
  E := FRun.Journal.EntryAt(FRun.Journal.Count - 1);
  if Assigned(FSink) then
    FSink(WorkflowJournalToEventPayload(E));
end;

function BuildRunStartedJson(const AMeta: TWorkflowMeta;
  AMaxSteps: Integer): string;
var
  B: IJsonBuilder;
begin
  B := JsonBuilder(128);
  B.BeginObject;
  B.Key('name'); B.Str(AMeta.Name);
  B.Key('phases'); B.Int(Length(AMeta.Phases));
  B.Key('max_steps'); B.Int(AMaxSteps);
  B.EndObject;
  Result := B.ToString;
end;

function BuildStepFinishedJson(const AName: string; AIndex: Integer;
  const ATitle: string; AOk: Boolean): string;
var
  B: IJsonBuilder;
begin
  B := JsonBuilder(224);
  B.BeginObject;
  B.Key('name'); B.Str(AName);
  B.Key('index'); B.Int(AIndex);
  B.Key('title'); B.Str(ATitle);
  B.Key('ok'); B.Bool(AOk);
  B.EndObject;
  Result := B.ToString;
end;

function BuildRunFinishedJson(const AName: string; ASteps: Integer): string;
var
  B: IJsonBuilder;
begin
  B := JsonBuilder(96);
  B.BeginObject;
  B.Key('name'); B.Str(AName);
  B.Key('steps'); B.Int(ASteps);
  B.EndObject;
  Result := B.ToString;
end;

function BuildRunFailedJson(const AName: string; AIndex: Integer;
  const ATitle, AErr: string; ASteps: Integer): string;
var
  B: IJsonBuilder;
begin
  B := JsonBuilder(320);
  B.BeginObject;
  B.Key('name'); B.Str(AName);
  B.Key('index'); B.Int(AIndex);
  B.Key('title'); B.Str(ATitle);
  B.Key('steps'); B.Int(ASteps);
  B.Key('error'); B.Str(AErr);
  B.EndObject;
  Result := B.ToString;
end;

function BuildRunCancelledJson(const AName: string; ASteps: Integer): string;
var
  B: IJsonBuilder;
begin
  B := JsonBuilder(96);
  B.BeginObject;
  B.Key('name'); B.Str(AName);
  B.Key('steps'); B.Int(ASteps);
  B.EndObject;
  Result := B.ToString;
end;

function TWorkflowRunner.Execute(ATurn: TWorkflowTurnFunc;
  ASink: TWorkflowEventSink;
  ACancelled: TWorkflowCancelFunc): TWorkflowRunResult;
var
  LErr, LPhaseErr, LPrompt, LTitle: string;
  I: Integer;
begin
  Result := Default(TWorkflowRunResult);
  Result.FailedIndex := -1;
  FSink := ASink;
  if not Validate(LErr) then
  begin
    Result.Error := LErr;
    Exit;
  end;
  FRun.Journal.Clear;
  if Assigned(ACancelled) and ACancelled() then
  begin
    Result.Cancelled := True;
    Result.Error := kWorkflowRunCancelledText;
    Exit;
  end;
  if not Emit(kWorkflowRunStarted, BuildRunStartedJson(FMeta, FMaxSteps)) then
  begin
    Result.Error := kWorkflowRunJournalFullText;
    Exit;
  end;
  for I := 0 to High(FMeta.Phases) do
  begin
    if Assigned(ACancelled) and ACancelled() then
    begin
      Result.Cancelled := True;
      Result.Error := kWorkflowRunCancelledText;
      Emit(kWorkflowRunCancelled, BuildRunCancelledJson(FMeta.Name, I));
      Exit;
    end;
    LTitle := FMeta.Phases[I].Title;
    if not FRun.Phase(LTitle) then
    begin
      Result.Error := kWorkflowRunJournalFullText;
      Exit;
    end;
    if not EmitLast then
    begin
      Result.Error := kWorkflowRunJournalFullText;
      Exit;
    end;
    LPrompt := WorkflowPhasePrompt(FMeta, I);
    LPhaseErr := '';
    if ATurn(LTitle, LPrompt, I, LPhaseErr) then
    begin
      if not Emit(kWorkflowRunStepFinished,
        BuildStepFinishedJson(FMeta.Name, I, LTitle, True)) then
      begin
        Result.Error := kWorkflowRunJournalFullText;
        Exit;
      end;
      Result.Steps := I + 1;
      Continue;
    end;
    Result.FailedIndex := I;
    { TUI 取消会在 phase turn 内打断运行时；turn 侧回报失败时取消位已置，
      按「步边界取消」落 run_cancelled，不把用户取消写成 run_failed。 }
    if Assigned(ACancelled) and ACancelled() then
    begin
      Result.Cancelled := True;
      Result.Error := kWorkflowRunCancelledText;
      Emit(kWorkflowRunCancelled, BuildRunCancelledJson(FMeta.Name, I));
      Exit;
    end;
    if LPhaseErr = '' then
      LPhaseErr := kWorkflowRunPhaseFailedPrefix + LTitle;
    Result.Error := LPhaseErr;
    Emit(kWorkflowRunStepFinished, BuildStepFinishedJson(FMeta.Name, I, LTitle, False));
    Emit(kWorkflowRunFailed, BuildRunFailedJson(FMeta.Name, I, LTitle, LPhaseErr, Result.Steps));
    Exit;
  end;
  { 最后一步完成后再看一眼取消位：Esc 恰落在末 phase 内时，turn 可能已
    正常收尾；此时仍以用户取消为准，不写 run_finished。 }
  if Assigned(ACancelled) and ACancelled() then
  begin
    Result.Cancelled := True;
    Result.Error := kWorkflowRunCancelledText;
    Emit(kWorkflowRunCancelled, BuildRunCancelledJson(FMeta.Name, Result.Steps));
    Exit;
  end;
  if not Emit(kWorkflowRunFinished, BuildRunFinishedJson(FMeta.Name, Result.Steps)) then
  begin
    Result.Error := kWorkflowRunJournalFullText;
    Exit;
  end;
  Result.Ok := True;
end;

end.
