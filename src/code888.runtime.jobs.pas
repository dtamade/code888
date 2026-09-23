unit code888.runtime.jobs;

{**
 * runtime 后台任务簇（Wave 2 刀 7，D32 落定）。
 * 前台可转后台：`run_agent` 输入键 `background:true` 即进 jobs 注册表，
 * 调用点立即得 `job <id> started` 回执；结果在 turn 轮次边界（及下轮首轮
 * 推理前）以 tool_result 消息自动回注上下文，同时落 `job_finished` 事件
 * （D32：结果回注事件轨，拒内存态结果）。
 * 执行复用刀 6 `TSubagentTeam`（单成员；确认 fail-closed、共享账户记账、
 * 成员进子代理登记簿可观测）。完成事件载荷截帽（`kJobEventMaxChars`），
 * 全量输出经 `PromoteJob`/`WaitJob` 同步取回（注册表持有期间）。
 * 注册表有界（`kJobMaxJobs`）：`StartJob` 时先淘汰已落轨的最旧完成项；
 * 无可淘汰即拒绝（`job table full`，调用方 fail 可见，不静默丢；
 * 未落轨的完成项永不淘汰——D32）。
 * 对照 opencode BackgroundJob（借 started/running/done/failed 状态机，
 * 拒其内存态结果）+ grok TasksPane（借回注语义；托盘 UI 挂 Wave 4）。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.exception,
  nextpas.core.json,
  nextpas.core.json.builder,
  nextpas.core.json.types,
  nextpas.core.json.value,
  nextpas.core.sync,
  code888.protocol,
  code888.session,
  code888.runtime.subagent;

const
  { 注册表上限（与 team/steer 同量级） }
  kJobMaxJobs = 8;
  { 事件载荷输出截帽（全量经 Wait/Promote 取） }
  kJobEventMaxChars = 4000;

type
  TJobState = (jsRunning, jsDone, jsFailed, jsCancelled);

  { 后台任务注册表（拥有全部 team；锁守卫；不持 session——回注需调用方
    传入 session + 时间戳，turn 线程 / TUI 线程皆可驱动；锁序恒为
    注册表锁 → session 锁，session 永不反向持有注册表） }
  TJobRegistry = class
  private
    FHost: ISubagentHost;
    FReg: TSubagentRegistry;
    FMu: INativeMutex;
    FSeq: Integer;
    FIds: array of string;
    FTeams: array of TSubagentTeam;
    FRecorded: array of Boolean;
    function FindLocked(const AId: string): Integer;
    function TeamStateLocked(AIndex: Integer; out AOut: string;
      out AOk: Boolean): TJobState;
    { 完成即记：事件落轨 + 标已记录（幂等；仅完成态；锁内调用） }
    procedure RecordLocked(ASession: TSession; const ANowTs: string;
      AIndex: Integer);
    procedure DeleteLocked(AIndex: Integer);
  public
    constructor Create(AHost: ISubagentHost; AReg: TSubagentRegistry);
    destructor Destroy; override;
    { 启动（单成员 team 即跑 + job_started 落轨）；
      False=表满且无可淘汰（AErr 载因） }
    function StartJob(const AInputJson: string;
      const AParent: array of TMessage; ASession: TSession;
      const ANowTs: string; out AId: string; out AErr: string): Boolean;
    function JobCount: Integer;
    { 值拷贝查询（False=无此 id） }
    function JobAt(AIndex: Integer; out AId: string;
      out AState: TJobState): Boolean;
    function JobById(const AId: string; out AState: TJobState): Boolean;
    { 等待结束（<0 无限）；True=已结束（落轨已记，输出有效） }
    function WaitJob(const AId: string; ASession: TSession;
      const ANowTs: string; ATimeoutMs: Int64; out AOut: string;
      out AOk: Boolean): Boolean;
    { 中断（运行中成员；幂等，无此 id=False） }
    function CancelJob(const AId: string): Boolean;
    { 转前台：无限等待 + 取回全量输出（兼落轨） }
    function PromoteJob(const AId: string; ASession: TSession;
      const ANowTs: string; out AOut: string; out AOk: Boolean): Boolean;
    { 回收全部新完成项为一条 tool 消息（合成 id `job:<id>` 命名空间；
      调用方 RecordMessage；无新完成=False） }
    function DrainFinished(ASession: TSession; const ANowTs: string;
      out AMsg: TMessage): Boolean;
  end;

{ run_agent 输入键 `background` 严格判定（true 布尔方为后台；缺省/异型=前台） }
function InputWantsBackground(const AInputJson: string): Boolean;
{ K6.4 启动前校验（纯函数）：输入须为 JSON 对象 + `prompt` 非空串；
  失败 AErr 具名（'not an object' / 'missing required field: prompt' /
  'prompt must not be empty'），供 StartJob 先行拒绝（未建 team，无副作用）。 }
function JobValidateInput(const AInputJson: string; out AErr: string): Boolean;
{ 后台回执 tool 结果文面（单源，turn 与测试共用） }
function JobStartedText(const AId: string): string;

implementation

uses
  nextpas.core.text.conv;

function InputWantsBackground(const AInputJson: string): Boolean;
var
  Doc: IJsonDocument;
  V: TJsonValue;
begin
  Result := False;
  if not (TryJsonParse(AInputJson, Doc) and Assigned(Doc)) then
    Exit;
  if not Doc.Root.IsObject then
    Exit;
  V := Doc.Root.ObjectGet('background');
  Result := V.IsValid and (V.Kind = jnkBool) and V.AsBool;
end;

function JobValidateInput(const AInputJson: string; out AErr: string): Boolean;
var
  Doc: IJsonDocument;
  V: TJsonValue;
begin
  Result := False;
  AErr := '';
  if not (TryJsonParse(AInputJson, Doc) and Assigned(Doc)) or
    not Doc.Root.IsObject then
  begin
    AErr := 'job input must be an object';
    Exit;
  end;
  V := Doc.Root.ObjectGet('prompt');
  if not V.IsValid or (V.Kind <> jnkString) then
  begin
    AErr := 'job missing required field: prompt';
    Exit;
  end;
  if Trim(V.AsStr.ToString) = '' then
  begin
    AErr := 'job prompt must not be empty';
    Exit;
  end;
  Result := True;
end;

function JobStartedText(const AId: string): string;
begin
  Result := 'job ' + AId +
    ' started in background; its result will be delivered automatically';
end;

function JobPromptOf(const AInputJson: string): string;
var
  Doc: IJsonDocument;
  V: TJsonValue;
begin
  Result := '';
  if not (TryJsonParse(AInputJson, Doc) and Assigned(Doc)) then
    Exit;
  if not Doc.Root.IsObject then
    Exit;
  V := Doc.Root.ObjectGet('prompt');
  if V.IsValid and (V.Kind = jnkString) then
    Result := V.AsStr.ToString;
end;

function TruncJobStr(const S: string): string;
begin
  if Length(S) > kJobEventMaxChars then
    Result := Copy(S, 1, kJobEventMaxChars) + '...[truncated]'
  else
    Result := S;
end;

procedure AppendJobEvent(ASession: TSession; const ANowTs, AKind, AId: string;
  AOk: Boolean; const AState, AOutput: string);
var
  B: IJsonBuilder;
begin
  B := JsonBuilder(256);
  B.BeginObject;
  B.Key('id'); B.Str(AId);
  B.Key('ok'); B.Bool(AOk);
  B.Key('state'); B.Str(AState);
  B.Key('output'); B.Str(TruncJobStr(AOutput));
  B.EndObject;
  ASession.AppendEvent(MakeEvent(ASession.NextId('e'), ANowTs, 'runtime',
    AKind, TOwnedJson(B.ToString)));
end;

function JobStateToStr(S: TJobState): string;
begin
  case S of
    jsRunning: Result := 'running';
    jsDone: Result := 'done';
    jsFailed: Result := 'failed';
    jsCancelled: Result := 'cancelled';
  end;
end;

constructor TJobRegistry.Create(AHost: ISubagentHost; AReg: TSubagentRegistry);
begin
  inherited Create;
  FHost := AHost;
  FReg := AReg;
  FMu := Mutex;
end;

destructor TJobRegistry.Destroy;
var
  I: Integer;
begin
  { 先中断再释放：team 析构 Shutdown 兜底阻塞至成员退出 }
  for I := 0 to High(FTeams) do
    if FTeams[I] <> nil then
      FTeams[I].Interrupt(-1);
  for I := 0 to High(FTeams) do
    FTeams[I].Free;
  FHost := nil;
  FMu := nil;
  inherited Destroy;
end;

function TJobRegistry.FindLocked(const AId: string): Integer;
var
  I: Integer;
begin
  Result := -1;
  for I := 0 to High(FIds) do
    if FIds[I] = AId then
      Exit(I);
end;

function TJobRegistry.TeamStateLocked(AIndex: Integer; out AOut: string;
  out AOk: Boolean): TJobState;
var
  St: TSubagentTeamState;
begin
  AOut := '';
  AOk := False;
  if not FTeams[AIndex].MemberResult(0, AOut, AOk, St) then
    Exit(jsRunning);
  case St of
    tsDone: Result := jsDone;
    tsFailed: Result := jsFailed;
    tsCancelled: Result := jsCancelled;
  else
    Result := jsRunning;
  end;
end;

procedure TJobRegistry.RecordLocked(ASession: TSession; const ANowTs: string;
  AIndex: Integer);
var
  OutTxt: string;
  Ok: Boolean;
  St: TJobState;
begin
  if FRecorded[AIndex] then
    Exit;
  St := TeamStateLocked(AIndex, OutTxt, Ok);
  if St = jsRunning then
    Exit;
  AppendJobEvent(ASession, ANowTs, EK_JOB_FINISHED, FIds[AIndex], Ok,
    JobStateToStr(St), OutTxt);
  FRecorded[AIndex] := True;
end;

procedure TJobRegistry.DeleteLocked(AIndex: Integer);
var
  I: Integer;
begin
  FTeams[AIndex].Free;
  for I := AIndex to High(FIds) - 1 do
  begin
    FIds[I] := FIds[I + 1];
    FTeams[I] := FTeams[I + 1];
    FRecorded[I] := FRecorded[I + 1];
  end;
  SetLength(FIds, High(FIds));
  SetLength(FTeams, High(FTeams));
  SetLength(FRecorded, High(FRecorded));
end;

function TJobRegistry.StartJob(const AInputJson: string;
  const AParent: array of TMessage; ASession: TSession;
  const ANowTs: string; out AId: string; out AErr: string): Boolean;
var
  Team: TSubagentTeam;
  Inputs: array of string;
  I, Victim: Integer;
begin
  Result := False;
  AId := '';
  AErr := '';
  { K6.4 校验先行：非法工作流在建 team 前拒绝（无 worker、无落轨） }
  if not JobValidateInput(AInputJson, AErr) then
    Exit(False);
  Team := TSubagentTeam.Create(FHost, FReg, 1);
  try
    SetLength(Inputs, 1);
    Inputs[0] := AInputJson;
    if not Team.Spawn(Inputs, AParent, ANowTs) then
    begin
      AErr := 'job spawn failed';
      Exit(False);
    end;
    FMu.Acquire;
    try
      { 淘汰已落轨的最旧完成项；未落轨完成项保留（D32） }
      while Length(FIds) >= kJobMaxJobs do
      begin
        Victim := -1;
        for I := 0 to High(FIds) do
          if FRecorded[I] then
          begin
            Victim := I;
            Break;
          end;
        if Victim < 0 then
        begin
          AErr := 'job table full';
          Exit(False);
        end;
        DeleteLocked(Victim);
      end;
      Inc(FSeq);
      AId := 'job' + IntToStr(FSeq);
      SetLength(FIds, Length(FIds) + 1);
      FIds[High(FIds)] := AId;
      SetLength(FTeams, Length(FTeams) + 1);
      FTeams[High(FTeams)] := Team;
      SetLength(FRecorded, Length(FRecorded) + 1);
      FRecorded[High(FRecorded)] := False;
      Team := nil;
      Result := True;
    finally
      FMu.Release;
    end;
  finally
    { 装配失败（表满）时释放未接管的 team（含 worker 终止） }
    Team.Free;
  end;
  if Result then
    AppendJobEvent(ASession, ANowTs, EK_JOB_STARTED, AId, True, 'running',
      JobPromptOf(AInputJson));
end;

function TJobRegistry.JobCount: Integer;
begin
  FMu.Acquire;
  try
    Result := Length(FIds);
  finally
    FMu.Release;
  end;
end;

function TJobRegistry.JobAt(AIndex: Integer; out AId: string;
  out AState: TJobState): Boolean;
var
  OutTxt: string;
  Ok: Boolean;
begin
  Result := False;
  AId := '';
  AState := jsRunning;
  FMu.Acquire;
  try
    if (AIndex < 0) or (AIndex > High(FIds)) then
      Exit;
    AId := FIds[AIndex];
    AState := TeamStateLocked(AIndex, OutTxt, Ok);
    Result := True;
  finally
    FMu.Release;
  end;
end;

function TJobRegistry.JobById(const AId: string;
  out AState: TJobState): Boolean;
var
  Idx: Integer;
  OutTxt: string;
  Ok: Boolean;
begin
  Result := False;
  AState := jsRunning;
  FMu.Acquire;
  try
    Idx := FindLocked(AId);
    if Idx < 0 then
      Exit;
    AState := TeamStateLocked(Idx, OutTxt, Ok);
    Result := True;
  finally
    FMu.Release;
  end;
end;

function TJobRegistry.WaitJob(const AId: string; ASession: TSession;
  const ANowTs: string; ATimeoutMs: Int64; out AOut: string;
  out AOk: Boolean): Boolean;
var
  Idx: Integer;
  Team: TSubagentTeam;
  St: TSubagentTeamState;
begin
  Result := False;
  AOut := '';
  AOk := False;
  FMu.Acquire;
  try
    Idx := FindLocked(AId);
    if Idx < 0 then
      Exit;
    Team := FTeams[Idx];
  finally
    FMu.Release;
  end;
  { 锁外等待（成员回填只取 team 锁，无交叉持有） }
  if not Team.WaitAll(ATimeoutMs) then
    Exit(False);
  FMu.Acquire;
  try
    if FindLocked(AId) <> Idx then
      Exit(False);
    if not FTeams[Idx].MemberResult(0, AOut, AOk, St) then
      Exit(False);
    RecordLocked(ASession, ANowTs, Idx);
    Result := True;
  finally
    FMu.Release;
  end;
end;

function TJobRegistry.CancelJob(const AId: string): Boolean;
var
  Idx: Integer;
begin
  Result := False;
  FMu.Acquire;
  try
    Idx := FindLocked(AId);
    if Idx < 0 then
      Exit;
    FTeams[Idx].Interrupt(-1);
    Result := True;
  finally
    FMu.Release;
  end;
end;

function TJobRegistry.PromoteJob(const AId: string; ASession: TSession;
  const ANowTs: string; out AOut: string; out AOk: Boolean): Boolean;
begin
  Result := WaitJob(AId, ASession, ANowTs, -1, AOut, AOk);
end;

function TJobRegistry.DrainFinished(ASession: TSession; const ANowTs: string;
  out AMsg: TMessage): Boolean;
var
  I: Integer;
  OutTxt: string;
  Ok: Boolean;
  St: TJobState;
  Res: TToolResult;
begin
  Result := False;
  AMsg := Default(TMessage);
  FMu.Acquire;
  try
    for I := 0 to High(FIds) do
    begin
      if FRecorded[I] then
        Continue;
      St := TeamStateLocked(I, OutTxt, Ok);
      if St = jsRunning then
        Continue;
      RecordLocked(ASession, ANowTs, I);
      if St = jsDone then
        Res := MakeToolResultOkText('job:' + FIds[I], OutTxt)
      else
        Res := MakeToolResultError('job:' + FIds[I], esExecuting, OutTxt);
      if not Result then
      begin
        AMsg := Default(TMessage);
        AMsg.Id := ASession.NextId('msg');
        AMsg.Role := mrTool;
        SetLength(AMsg.Parts, 0);
        Result := True;
      end;
      SetLength(AMsg.Parts, Length(AMsg.Parts) + 1);
      AMsg.Parts[High(AMsg.Parts)] := MakeToolResultPart(Res);
    end;
  finally
    FMu.Release;
  end;
end;

end.
