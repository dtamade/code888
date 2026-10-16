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
 * R-G26 进度纪律（grok 形）：Progress 可丢（DrainFinished 只收 terminal，
 * 运行中即 False，进度不影响终态）/ Terminal 恰一次（RecordLocked 幂等，
 * Wait 已落轨后 Drain 即 False，见 JobsDrainTerminalOnce）。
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
  code888.runtime.sched,
  code888.runtime.subagent;

const
  { 注册表上限（与 team/steer 同量级） }
  kJobMaxJobs = 8;
  { 事件载荷输出截帽（全量经 Wait/Promote 取） }
  kJobEventMaxChars = 4000;
  { J-T1 等待封顶（grok MAX_WAIT_BLOCK_MS_DEFAULT=1h 同源；Wait/WaitAny
    传大值钳制到此帽，<0 仍为无限语义由调用方显式选择；缺省上限成文，
    不钉单点时序）。 }
  kJobWaitMaxMs = 3600000;

  { P2-125 输入校验叶常量唯一文本环（校验三裸形 + 表满裸形 + 落子失败裸形；
    JobValidateInput 三腿 + StartJob 表满双腿 + 落子失败一腿同词消费，
    门测同词钉住）。 }
  kJobInputMustBeObjectText = 'job input must be an object';
  kJobMissingPromptText = 'job missing required field: prompt';
  kJobPromptEmptyText = 'job prompt must not be empty';
  kJobTableFullText = 'job table full';
  kJobSpawnFailedText = 'job spawn failed';

type
  TJobState = (jsRunning, jsDone, jsFailed, jsCancelled);

  { J-T1 取消三值（grok KillOutcome 思想，Pascal 域实现）：
    koKilled=运行中打断；koAlreadyExited=已终态；koNotFound=无此 id。
    纯映射，不持锁不碰 IO。 }
  TJobKillOutcome = (koKilled, koAlreadyExited, koNotFound);
  TJobIdArray = array of string;

  { P2-5 状态快照行（单锁整表值拷贝：Id + State + Beat + Recorded；
    只读不收割——收割仍归 Tick/Wait/Drain，见 Snapshot 注记）。 }
  TJobSnapshot = record
    Id: string;
    State: TJobState;
    Beat: Int64;
    Recorded: Boolean;
  end;
  TJobSnapshotArray = array of TJobSnapshot;

  { 后台任务注册表（拥有全部 team；锁守卫；不持 session——回注需调用方
    传入 session + 时间戳，turn 线程 / TUI 线程皆可驱动；锁序恒为
    注册表锁 → session 锁，session 永不反向持有注册表；
    E2：每在表任务占 1 个 agent lane 门席位（进程共享默认门）。
    门互斥为叶锁（只增减计数，不回调注册表），锁序恒安全。
    席位引用按任务存（换门不串扰）；完成落轨即释（RecordLocked），
    淘汰/析构兜底释（DeleteLocked/Destroy）。StartJob 非阻塞占位，
    门满即具名拒绝，不排队（turn 线程不等后台）。） }
  TJobRegistry = class
  private
    FHost: ISubagentHost;
    FReg: TSubagentRegistry;
    FMu: INativeMutex;
    FGate: TSchedGate;
    FSeq: Integer;
    FIds: array of string;
    FTeams: array of TSubagentTeam;
    FRecorded: array of Boolean;
    FGateHeld: array of Boolean;
    FGates: array of TSchedGate;
    { P2-4 jobs Tick 收割：每在表任务心跳计数（running 即 +1，终态保持；
      与 FIds 同伸缩，见 StartJob/DeleteLocked；纯计数可观测，不持线程）。 }
    FBeat: array of Int64;
    { J-T1/T2：归属会话 + 追料计数 + 静默开关（wire 不扩，仅内部用）。
      FOwner 与 FIds 同伸缩；FExtendPending 计 Extend 追料次数；
      FSilent 缺省 False（保持现行全量回注）。 }
    FOwner: array of string;
    FExtendPending: array of Integer;
    FKillFlags: array of Byte;
    FSilent: Boolean;
    function JobGate: TSchedGate;
    { 锁内调用：首个已落轨完成项下标（无则 -1；锁内调用） }
    function FindEvictableLocked: Integer;
    { 锁内调用：已落轨完成即释席位（幂等） }
    procedure ReleaseGateLocked(AIndex: Integer);
    function FindLocked(const AId: string): Integer;
    function TeamStateLocked(AIndex: Integer; out AOut: string;
      out AOk: Boolean): TJobState;
    { 完成即记：释席位 + 事件落轨 + 标已记录（幂等；仅完成态；锁内调用） }
    procedure RecordLocked(ASession: TSession; const ANowTs: string;
      AIndex: Integer);
    procedure DeleteLocked(AIndex: Integer);
  public
    constructor Create(AHost: ISubagentHost; AReg: TSubagentRegistry);
    destructor Destroy; override;
    { 准入门注入（nil=进程共享默认门；测试隔离用；在表任务换门不串扰） }
    procedure SetSchedGate(AGate: TSchedGate);
    { 启动（门占位 + 单成员 team 即跑 + job_started 落轨）；
      False=校验非法/门满具名拒绝/表满且无可淘汰（AErr 载因） }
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
    { J-T1 三值取消（codex 快照先行对标）：锁内 TeamStateLocked 快照先于
      Interrupt；AOutcome=koKilled（运行中打断）/koAlreadyExited（已终态，
      仍 True 幂等）/koNotFound（无此 id，False）；APrev 为打断前状态，
      无此 id 时为 jsRunning 缺省。旧 CancelJob 为本函数薄转发（丢 Prev）。 }
    function CancelJobPrev(const AId: string; out APrev: TJobState;
      out AOutcome: TJobKillOutcome): Boolean;
    { J-T1 在表 ID 快照（unknown 附 knownIds 用；值拷贝，不抛）。 }
    function KnownIds: TJobIdArray;
    { 转前台：无限等待 + 取回全量输出（兼落轨） }
    function PromoteJob(const AId: string; ASession: TSession;
      const ANowTs: string; out AOut: string; out AOk: Boolean): Boolean;
    { J-T1 首个终态等待（grok wait_any 思想，Drain 只读扫实现）：
      返回 AIds 中首个终态下标，无终态=-1；ATimeoutMs<0=无限（钳 kJobWaitMaxMs），
      0=立即扫一次；只读不收割不落轨（收割仍归 Tick/Wait/Drain）；不抛。 }
    function WaitAny(const AIds: array of string; ATimeoutMs: Int64): Integer;
    { J-T1 追料（opencode extend 尾链思想，Effect 换锁+队实现）：
      同 JobValidateInput 校验（非法具名拒）；运行中即经成员盒 SendMessage(0)
      投递 + FExtendPending 计数；终态/无此 id=False；不动 FRecorded 幂等。 }
    function ExtendJob(const AId, AInputJson: string; out AErr: string): Boolean;
    { J-T2 会话级联（opencode BFS 思想，单表精确匹配实现）：
      取消 Owner 在 AIds 任一中的全部在表任务（防 lane 泄漏）；返回取消数。 }
    function CancelSessionJobs(const AIds: array of string): Integer;
    { J-T2 静默开关（opencode 成功静默思想）：缺省 False 保持现行全量回注；
      True 后 DrainFinished 只回注非 done（failed/cancelled），done 仍
      RecordLocked 落轨但不组 job: 件；wire 不变。 }
    procedure SetSilent(AOn: Boolean);
    { 回收全部新完成项为一条 tool 消息（合成 id `job:<id>` 命名空间；
      调用方 RecordMessage；无新完成=False） }
    function DrainFinished(ASession: TSession; const ANowTs: string;
      out AMsg: TMessage): Boolean;
    { P2-4 宿主节拍收割（无前台 turn 时的完成/心跳推进：running 即心跳+1，
      终态即 RecordLocked 落轨一次；只落轨不组 `job:` 消息——回注仍由
      DrainFinished 做，FRecorded 幂等保证不双记；返回收割到的终态数；
      ASession=nil 即只推心跳不落轨，fail-closed 不抛）。 }
    function Tick(ASession: TSession; const ANowTs: string): Integer;
    { P2-4 心跳只读（值拷贝查询；False=无此 id）。 }
    function BeatById(const AId: string; out ABeat: Int64): Boolean;
    { P2-5 状态快照（单锁整表值拷贝：Id/State/Beat/Recorded；
      只读不收割不落轨——宿主节拍驱动与观测面板共用，收割语义恒归
      Tick/Wait/Drain；空表即空数组，不抛）。 }
    function Snapshot: TJobSnapshotArray;
  end;

{ run_agent 输入键 `background` 严格判定（true 布尔方为后台；缺省/异型=前台） }
function InputWantsBackground(const AInputJson: string): Boolean;
{ K6.4 启动前校验（纯函数）：输入须为 JSON 对象 + `prompt` 非空串；
  失败 AErr 具名（'not an object' / 'missing required field: prompt' /
  'prompt must not be empty'），供 StartJob 先行拒绝（未建 team，无副作用）。 }
function JobValidateInput(const AInputJson: string; out AErr: string): Boolean;
{ P2-125 输入校验文面单源（JobValidateInput 三腿 + StartJob 表满双腿 +
  Team.Spawn 失败一腿共六处手写，改词须六改；
  此处叶常量唯一文本环 + 纯函数，六腿同词消费，门测同词钉住）。 }
function JobInputMustBeObjectText: string; inline;
function JobMissingPromptText: string; inline;
function JobPromptEmptyText: string; inline;
function JobTableFullText: string; inline;
function JobSpawnFailedText: string; inline;
{ R717 追料三文案单源（ExtendJob 未知/终态/拒收三腿各一处手写，改词须三改；
  此处叶常量三前缀唯一文本环 + 三纯函数，三腿同词消费，门测同词钉住）。 }
const
  kJobUnknownPrefix = 'unknown job: ';
  kJobFinishedPrefix = 'job already finished: ';
  kJobExtendRefusedPrefix = 'job extend refused: ';
function JobUnknownText(const AId: string): string; inline;
function JobFinishedText(const AId: string): string; inline;
function JobExtendRefusedText(const AId: string): string; inline;
{ 后台回执 tool 结果文面（单源，turn 与测试共用） }
function JobStartedText(const AId: string): string;
{ 任务状态串（单源：落轨载荷 + server 只读面同值；
  'running/done/failed/cancelled'）。 }
function JobStateToStr(S: TJobState): string;
{ J-T1 三值串（单源：RPC outcome + CLI 行文同值；
  'killed/already_exited/not_found'）。 }
function JobKillOutcomeToStr(O: TJobKillOutcome): string;
{ J-T2 终态归因（单源：job_finished reason 加性载荷；旧消费者忽略）：
  done→'completed'；failed→'failed'；cancelled→'interrupted'；
  'replaced/budget/table-full/gate-shed' 为保留值（淘汰/门满路径用）。 }
function JobReasonForState(S: TJobState): string;
{ J-T1 等待钳制（纯）：>kJobWaitMaxMs 即钳帽；<0 保持无限；其余直通。 }
function JobWaitClamp(ATimeoutMs: Int64): Int64;
{ J-T2 resume 只读提醒（纯，不恢复执行）：有未落轨 running 即
  'background jobs still running: <id...>'，无则 ''。 }
function JobsResumeReminder(const AJobs: TJobSnapshotArray): string;
{ 空表词（纯；'no background jobs' 单源：行渲染空数组 + 桥异常 +
  桩空表三处同词；P2-66 收敛手写字面，P2-65 断点空表词先例）。 }
function JobsEmptyNoteText: string;
{ M-P2L1 心跳（纯函数）：running 即 +1（调用方节拍驱动），终态保持
  （hold，不回退）；负基线钳零。 }
function JobHeartbeatTick(AState: TJobState; ALastBeat: Int64): Int64;
{ M-P2L1 终态判定（纯函数）：done/failed/cancelled 即终态。 }
function JobStateIsTerminal(AState: TJobState): Boolean;
{ D 章 T4：门拒绝审计（只审计不恢复；后台 lane=agent；载荷形状见
  protocol.types EK_SCHED_SHED 注记） }
procedure AppendSchedShedEvent(ASession: TSession; const ANowTs: string;
  AGate: TSchedGate; const AReason: string);
{ K11 journal 兼容（D32 落轨即 journal 条目；执行语义零改，薄接线） }
function JobJournalCovers(const AKind: string): Boolean;

implementation

uses
  nextpas.core.text.conv,
  nextpas.core.time;

{ P2-125 输入校验纯函数（叶常量唯一文本环） }
function JobInputMustBeObjectText: string; inline;
begin
  Result := kJobInputMustBeObjectText;
end;

function JobMissingPromptText: string; inline;
begin
  Result := kJobMissingPromptText;
end;

function JobPromptEmptyText: string; inline;
begin
  Result := kJobPromptEmptyText;
end;

function JobTableFullText: string; inline;
begin
  Result := kJobTableFullText;
end;

function JobSpawnFailedText: string; inline;
begin
  Result := kJobSpawnFailedText;
end;

{ R717 追料三文案单源实现（与三前缀同词；改词即三腿同红）。 }
function JobUnknownText(const AId: string): string; inline;
begin
  Result := kJobUnknownPrefix + AId;
end;

function JobFinishedText(const AId: string): string; inline;
begin
  Result := kJobFinishedPrefix + AId;
end;

function JobExtendRefusedText(const AId: string): string; inline;
begin
  Result := kJobExtendRefusedPrefix + AId;
end;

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
    AErr := JobInputMustBeObjectText;
    Exit;
  end;
  V := Doc.Root.ObjectGet('prompt');
  if not V.IsValid or (V.Kind <> jnkString) then
  begin
    AErr := JobMissingPromptText;
    Exit;
  end;
  if Trim(V.AsStr.ToString) = '' then
  begin
    AErr := JobPromptEmptyText;
    Exit;
  end;
  Result := True;
end;

function JobStartedText(const AId: string): string;
begin
  Result := 'job ' + AId +
    ' started in background; its result will be delivered automatically';
end;

function JobHeartbeatTick(AState: TJobState; ALastBeat: Int64): Int64;
begin
  if JobStateIsTerminal(AState) then
  begin
    if ALastBeat < 0 then
      Result := 0
    else
      Result := ALastBeat;
    Exit;
  end;
  if ALastBeat < 0 then
    Result := 1
  else
    Result := ALastBeat + 1;
end;

function JobStateIsTerminal(AState: TJobState): Boolean;
begin
  Result := AState <> jsRunning;
end;

function JobJournalCovers(const AKind: string): Boolean;
begin
  Result := (AKind = EK_JOB_STARTED) or (AKind = EK_JOB_FINISHED);
end;

{ D 章 T4：门拒绝审计（只审计不恢复；后台 lane=agent，turn 线程不等后台；
  载荷形状见 protocol.types EK_SCHED_SHED 注记） }
procedure AppendSchedShedEvent(ASession: TSession; const ANowTs: string;
  AGate: TSchedGate; const AReason: string);
var
  R, Q, P: Integer;
begin
  if ASession = nil then
    Exit;
  R := 0;
  Q := 0;
  P := 0;
  if AGate <> nil then
    AGate.SnapshotChannel(scAgent, R, Q, P);
  { 后台 shed 无门等待实测，waitMs 传 0 即未等待（共源构造负值钳零）。 }
  ASession.AppendEvent(MakeEvent(ASession.NextId('e'), ANowTs, 'runtime',
    EK_SCHED_SHED,
    TOwnedJson(BuildSchedShedPayload(scAgent, AReason, R, Q, P, 0))));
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

{ J-T1 三值串实现（见上注；改词即红）。 }
function JobKillOutcomeToStr(O: TJobKillOutcome): string;
begin
  case O of
    koKilled: Result := 'killed';
    koAlreadyExited: Result := 'already_exited';
    koNotFound: Result := 'not_found';
  end;
end;

{ J-T2 归因实现（见上注；保留值供淘汰/门满路径，当前映射三值）。 }
function JobReasonForState(S: TJobState): string;
begin
  case S of
    jsDone: Result := 'completed';
    jsFailed: Result := 'failed';
    jsCancelled: Result := 'interrupted';
  else
    Result := 'running';
  end;
end;

{ J-T1 钳制实现（见上注）。 }
function JobWaitClamp(ATimeoutMs: Int64): Int64;
begin
  if (ATimeoutMs >= 0) and (ATimeoutMs > kJobWaitMaxMs) then
    Result := kJobWaitMaxMs
  else
    Result := ATimeoutMs;
end;

{ J-T2 提醒实现（见上注；只读不恢复）。 }
function JobsResumeReminder(const AJobs: TJobSnapshotArray): string;
var
  I: Integer;
  First: Boolean;
begin
  Result := '';
  First := True;
  for I := 0 to High(AJobs) do
  begin
    if (AJobs[I].State = jsRunning) and (not AJobs[I].Recorded) then
    begin
      if First then
      begin
        Result := 'background jobs still running: ' + AJobs[I].Id;
        First := False;
      end
      else
        Result := Result + ',' + AJobs[I].Id;
    end;
  end;
end;

{ P2-66 空表词实现（见上注；与行渲染空数组同值）。 }
function JobsEmptyNoteText: string;
begin
  Result := 'no background jobs';
end;

constructor TJobRegistry.Create(AHost: ISubagentHost; AReg: TSubagentRegistry);
begin
  inherited Create;
  FHost := AHost;
  FReg := AReg;
  FMu := Mutex;
  FGate := nil;
end;

{ E2：准入门注入（调用期解引用启动新任务；在表任务换门不串扰，
  FGates 按任务存门引用） }
procedure TJobRegistry.SetSchedGate(AGate: TSchedGate);
begin
  FMu.Acquire;
  try
    FGate := AGate;
  finally
    FMu.Release;
  end;
end;

{ 锁外调用：nil 注入回落进程共享默认门（锁内不取全局单例，
  只读本字段，防初始化序交叉） }
function TJobRegistry.JobGate: TSchedGate;
begin
  if FGate <> nil then
    Result := FGate
  else
    Result := SharedSchedGate;
end;

function TJobRegistry.FindEvictableLocked: Integer;
var
  I: Integer;
begin
  Result := -1;
  for I := 0 to High(FIds) do
    if FRecorded[I] then
      Exit(I);
end;

procedure TJobRegistry.ReleaseGateLocked(AIndex: Integer);
begin
  if (AIndex < 0) or (AIndex > High(FGateHeld)) then
    Exit;
  if not FGateHeld[AIndex] then
    Exit;
  FGateHeld[AIndex] := False;
  if FGates[AIndex] <> nil then
    FGates[AIndex].Leave(scAgent, 1);
  FGates[AIndex] := nil;
end;

destructor TJobRegistry.Destroy;
var
  I: Integer;
begin
  { 先中断再释放：team 析构 Shutdown 兜底阻塞至成员退出；
    E2：析构兜底释全部在表席位（完成落轨已释则幂等）。
    门必须在注册表锁与 team 释放前归还：FGates 引用调用方门，
    调用方（如测试局部 Gate）可能先于本注册表析构，故析构时
    只要本注册表仍存活，门必存活——调用方须先释注册表再释门。 }
  for I := 0 to High(FTeams) do
    if FTeams[I] <> nil then
      FTeams[I].Interrupt(-1);
  FMu.Acquire;
  try
    for I := 0 to High(FIds) do
      ReleaseGateLocked(I);
  finally
    FMu.Release;
  end;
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
  { E2：完成落轨即释席位（D32 回注即完成；席位随任务终释放，
    不随淘汰释放——淘汰的必已落轨已释） }
  ReleaseGateLocked(AIndex);
  AppendJobEvent(ASession, ANowTs, EK_JOB_FINISHED, FIds[AIndex], Ok,
    JobStateToStr(St), OutTxt);
  FRecorded[AIndex] := True;
end;

procedure TJobRegistry.DeleteLocked(AIndex: Integer);
var
  I: Integer;
begin
  { E2：淘汰兜底释席位（已落轨已释则幂等 no-op） }
  ReleaseGateLocked(AIndex);
  FTeams[AIndex].Free;
  for I := AIndex to High(FIds) - 1 do
  begin
    FIds[I] := FIds[I + 1];
    FTeams[I] := FTeams[I + 1];
    FRecorded[I] := FRecorded[I + 1];
    FGateHeld[I] := FGateHeld[I + 1];
    FGates[I] := FGates[I + 1];
    FBeat[I] := FBeat[I + 1];
    FOwner[I] := FOwner[I + 1];
    FExtendPending[I] := FExtendPending[I + 1];
    FKillFlags[I] := FKillFlags[I + 1];
  end;
  SetLength(FIds, High(FIds));
  SetLength(FTeams, High(FTeams));
  SetLength(FRecorded, High(FRecorded));
  SetLength(FGateHeld, High(FGateHeld));
  SetLength(FGates, High(FGates));
  SetLength(FBeat, High(FBeat));
  SetLength(FOwner, High(FOwner));
  SetLength(FExtendPending, High(FExtendPending));
  SetLength(FKillFlags, High(FKillFlags));
end;

function TJobRegistry.StartJob(const AInputJson: string;
  const AParent: array of TMessage; ASession: TSession;
  const ANowTs: string; out AId: string; out AErr: string): Boolean;
var
  Team: TSubagentTeam;
  Inputs: array of string;
  I, Victim: Integer;
  Gate: TSchedGate;
  GateReason: string;
  SlotIdx: Integer;
  GateHeld: Boolean;
begin
  Result := False;
  AId := '';
  AErr := '';
  GateHeld := False;
  { K6.4 校验先行：非法工作流在占位前拒绝（无席位、无 worker、无落轨） }
  if not JobValidateInput(AInputJson, AErr) then
    Exit(False);
  { E2：表满预检先于门占位（两道门中表优先：表满即 'job table full'，
    不消耗门席位；门满即具名 agent 拒绝。锁内只读计数，不占位。） }
  FMu.Acquire;
  try
    if (Length(FIds) >= kJobMaxJobs) and (FindEvictableLocked < 0) then
    begin
      AErr := JobTableFullText;
      Exit(False);
    end;
  finally
    FMu.Release;
  end;
  { E2：门占位次之（TryEnter 非阻塞；门满具名拒绝，不排队——
    turn 线程不等后台）。D 章 T4：拒绝即落 sched_shed 审计（只审计不恢复）；
    D-G9：TryEnter 的 queue 位对后台即拒绝（不等位），空原因回退具名，
    拒绝永不无名。 }
  Gate := JobGate;
  if Gate.TryEnter(scAgent, 1, GateReason) <> sdRun then
  begin
    if GateReason = '' then
      GateReason :=
        'sched queue full: agent lane busy, background not queued';
    AppendSchedShedEvent(ASession, ANowTs, Gate, GateReason);
    AErr := GateReason;
    Exit(False);
  end;
  GateHeld := True;
  Team := nil;
  try
    Team := TSubagentTeam.Create(FHost, FReg, 1);
    SetLength(Inputs, 1);
    Inputs[0] := AInputJson;
    if not Team.Spawn(Inputs, AParent, ANowTs) then
    begin
      AErr := JobSpawnFailedText;
      Gate.Leave(scAgent, 1);
      GateHeld := False;
      Exit(False);
    end;
    FMu.Acquire;
    try
      { 淘汰已落轨的最旧完成项；占位与装配之间表被填满则归还席位
        并见表满（竞态窗口小而语义稳：先到先得，后到见表满）。 }
      while Length(FIds) >= kJobMaxJobs do
      begin
        Victim := FindEvictableLocked;
        if Victim < 0 then
        begin
          AErr := JobTableFullText;
          Gate.Leave(scAgent, 1);
          GateHeld := False;
          Exit(False);
        end;
        { E2：淘汰已落轨项的席位早已在 RecordLocked 释放；
          DeleteLocked 兜底幂等。 }
        DeleteLocked(Victim);
      end;
      Inc(FSeq);
      AId := 'job' + IntToStr(FSeq);
      SlotIdx := Length(FIds);
      SetLength(FIds, SlotIdx + 1);
      FIds[SlotIdx] := AId;
      SetLength(FTeams, SlotIdx + 1);
      FTeams[SlotIdx] := Team;
      SetLength(FRecorded, SlotIdx + 1);
      FRecorded[SlotIdx] := False;
      SetLength(FGateHeld, SlotIdx + 1);
      FGateHeld[SlotIdx] := True;
      SetLength(FGates, SlotIdx + 1);
      FGates[SlotIdx] := Gate;
      GateHeld := False;
      SetLength(FBeat, SlotIdx + 1);
      FBeat[SlotIdx] := 0;
      SetLength(FOwner, SlotIdx + 1);
      if ASession <> nil then
        FOwner[SlotIdx] := ASession.Id
      else
        FOwner[SlotIdx] := '';
      SetLength(FExtendPending, SlotIdx + 1);
      FExtendPending[SlotIdx] := 0;
      SetLength(FKillFlags, SlotIdx + 1);
      FKillFlags[SlotIdx] := 0;
      Team := nil;
      Result := True;
    finally
      FMu.Release;
    end;
  finally
    { 装配失败时释放未接管的 team；席位已在各失败分支归还，
      此处只处理 Spawn 前异常窗口（GateHeld 仍 True 即归还） }
    if GateHeld then
      Gate.Leave(scAgent, 1);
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
  Prev: TJobState;
  Outcome: TJobKillOutcome;
begin
  Result := CancelJobPrev(AId, Prev, Outcome);
end;

{ J-T1 三值取消实现（快照先于打断；锁内快照 + 锁内 Interrupt；
  Interrupt 为成员唤醒非阻塞，锁内调用安全）。 }
function TJobRegistry.CancelJobPrev(const AId: string; out APrev: TJobState;
  out AOutcome: TJobKillOutcome): Boolean;
var
  Idx: Integer;
  OutTxt: string;
  Ok: Boolean;
begin
  Result := False;
  APrev := jsRunning;
  AOutcome := koNotFound;
  FMu.Acquire;
  try
    Idx := FindLocked(AId);
    if Idx < 0 then
      Exit;
    APrev := TeamStateLocked(Idx, OutTxt, Ok);
    FTeams[Idx].Interrupt(-1);
    if APrev = jsRunning then
      AOutcome := koKilled
    else
      AOutcome := koAlreadyExited;
    Result := True;
  finally
    FMu.Release;
  end;
end;

{ J-T1 在表 ID 快照实现（值拷贝，不抛）。 }
function TJobRegistry.KnownIds: TJobIdArray;
var
  I: Integer;
begin
  Result := nil;
  FMu.Acquire;
  try
    SetLength(Result, Length(FIds));
    for I := 0 to High(FIds) do
      Result[I] := FIds[I];
  finally
    FMu.Release;
  end;
end;

function TJobRegistry.PromoteJob(const AId: string; ASession: TSession;
  const ANowTs: string; out AOut: string; out AOk: Boolean): Boolean;
begin
  Result := WaitJob(AId, ASession, ANowTs, -1, AOut, AOk);
end;

{ J-T1 首个终态等待实现（只读扫：单锁逐个 TeamStateLocked；
  0=立即扫一次；>0 钳帽后轮询；<0 无限轮询；10ms 切片；不收割不落轨）。 }
function TJobRegistry.WaitAny(const AIds: array of string;
  ATimeoutMs: Int64): Integer;
var
  Budget: Int64;
  Start: UInt64;
  I, Idx: Integer;
  OutTxt: string;
  Ok: Boolean;
  St: TJobState;

  function ScanLocked: Integer;
  var
    J: Integer;
  begin
    Result := -1;
    for J := 0 to High(AIds) do
    begin
      Idx := FindLocked(AIds[J]);
      if Idx < 0 then
        Continue;
      St := TeamStateLocked(Idx, OutTxt, Ok);
      if St <> jsRunning then
        Exit(J);
    end;
  end;

begin
  Result := -1;
  if Length(AIds) = 0 then
    Exit;
  Budget := JobWaitClamp(ATimeoutMs);
  Start := GetTickCount64;
  FMu.Acquire;
  try
    Result := ScanLocked;
    if (Result >= 0) or (Budget = 0) then
      Exit;
  finally
    FMu.Release;
  end;
  while True do
  begin
    MsSleep(10);
    FMu.Acquire;
    try
      Result := ScanLocked;
      if Result >= 0 then
        Exit;
      if Budget > 0 then
      begin
        if SchedElapsedMs(Start) >= Budget then
        begin
          Result := -1;
          Exit;
        end;
      end;
    finally
      FMu.Release;
    end;
  end;
end;

{ J-T1 追料实现（先校验输入；运行中经成员盒投递 + 计数；
  终态/无此 id=False；不动 FRecorded）。 }
function TJobRegistry.ExtendJob(const AId, AInputJson: string;
  out AErr: string): Boolean;
var
  Idx: Integer;
  OutTxt: string;
  Ok: Boolean;
  St: TJobState;
begin
  Result := False;
  AErr := '';
  if not JobValidateInput(AInputJson, AErr) then
    Exit(False);
  FMu.Acquire;
  try
    Idx := FindLocked(AId);
    if Idx < 0 then
    begin
      AErr := JobUnknownText(AId);
      Exit(False);
    end;
    St := TeamStateLocked(Idx, OutTxt, Ok);
    if St <> jsRunning then
    begin
      AErr := JobFinishedText(AId);
      Exit(False);
    end;
    if not FTeams[Idx].SendMessage(0, AInputJson) then
    begin
      AErr := JobExtendRefusedText(AId);
      Exit(False);
    end;
    Inc(FExtendPending[Idx]);
    Result := True;
  finally
    FMu.Release;
  end;
end;

{ J-T2 会话级联实现（单表精确匹配 Owner；运行中即打断；返回打断数）。 }
function TJobRegistry.CancelSessionJobs(const AIds: array of string): Integer;
var
  I, J: Integer;
  OutTxt: string;
  Ok: Boolean;
  St: TJobState;
begin
  Result := 0;
  if Length(AIds) = 0 then
    Exit;
  FMu.Acquire;
  try
    for I := 0 to High(FIds) do
    begin
      for J := 0 to High(AIds) do
        if FOwner[I] = AIds[J] then
        begin
          St := TeamStateLocked(I, OutTxt, Ok);
          if St = jsRunning then
          begin
            FTeams[I].Interrupt(-1);
            Inc(Result);
          end;
          Break;
        end;
    end;
  finally
    FMu.Release;
  end;
end;

{ J-T2 静默开关实现（叶锁置位；缺省 False 保持全量回注）。 }
procedure TJobRegistry.SetSilent(AOn: Boolean);
begin
  FMu.Acquire;
  try
    FSilent := AOn;
  finally
    FMu.Release;
  end;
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
      { J-T2 静默：done 仍落轨但不组 job: 件；failed/cancelled 照常回注。 }
      if FSilent and (St = jsDone) then
        Continue;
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

function TJobRegistry.Tick(ASession: TSession; const ANowTs: string): Integer;
var
  I: Integer;
  OutTxt: string;
  Ok: Boolean;
  St: TJobState;
begin
  Result := 0;
  FMu.Acquire;
  try
    for I := 0 to High(FIds) do
    begin
      St := TeamStateLocked(I, OutTxt, Ok);
      FBeat[I] := JobHeartbeatTick(St, FBeat[I]);
      if (St = jsRunning) or FRecorded[I] then
        Continue;
      if ASession = nil then
        Continue;
      RecordLocked(ASession, ANowTs, I);
      Inc(Result);
    end;
  finally
    FMu.Release;
  end;
end;

function TJobRegistry.BeatById(const AId: string; out ABeat: Int64): Boolean;
var
  Idx: Integer;
begin
  Result := False;
  ABeat := 0;
  FMu.Acquire;
  try
    Idx := FindLocked(AId);
    if Idx < 0 then
      Exit;
    ABeat := FBeat[Idx];
    Result := True;
  finally
    FMu.Release;
  end;
end;

function TJobRegistry.Snapshot: TJobSnapshotArray;
var
  I: Integer;
  OutTxt: string;
  Ok: Boolean;
begin
  Result := nil;
  FMu.Acquire;
  try
    SetLength(Result, Length(FIds));
    for I := 0 to High(FIds) do
    begin
      Result[I].Id := FIds[I];
      Result[I].State := TeamStateLocked(I, OutTxt, Ok);
      Result[I].Beat := FBeat[I];
      Result[I].Recorded := FRecorded[I];
    end;
  finally
    FMu.Release;
  end;
end;

end.
