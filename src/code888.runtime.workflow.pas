unit code888.runtime.workflow;

{**
 * K11 workflow 编排域（Wave 4 单刀；确定性编排 DSL + host 通道 + journal）。
 *
 * 脚本语言裁决见 docs/runtime/workflow-script-ruling.md（拒 Rhai 绑定 /
 * 拒 Pascal 子集，取拒脚本 DSL=数据驱动编排；三仓对照强制已写）。
 * 本单元为数据驱动编排：Phase 列表 + host 请求通道 + journal 落轨 +
 * validate 先行；无解释器、无 wall-clock、无脚本 eval。
 *
 * 对照 grok-build crates/codegen/xai-workflow（借 journal seq/kind/hash/
 * value + replay/record/covers/prune + parallel 先 Reserve 再 spawn +
 * pause/await_user + validate 禁 eval/sleep/exit/timestamp + 常量护栏；
 * 拒 Rhai 引擎——需 core Rhai 绑定 + worktree，见裁决书 K0b 排队）+
 * codex（借无脚本 DSL 只走任务装配，拒其隐式并行）+
 * opencode（借 agent mode 分级思想，拒其 JS Effect fiber 调度）。
 *
 * 常量护栏单源 code888.version（K11 家族）；默认关
 * （WorkflowEnabled=False，老 jobs 行为零变化，D32 不退化）。
 * Jobs journal 兼容见 code888.runtime.jobs.JobJournalCovers（D32 落轨
 * job_started/finished 即 journal 条目，本单元 Covers 认领）。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.exception,
  nextpas.core.json,
  nextpas.core.json.builder,
  nextpas.core.json.value,
  nextpas.core.json.types,
  nextpas.core.sync,
  nextpas.core.text.conv,
  nextpas.core.checksum.fnv64,
  code888.protocol,
  code888.version;

const
  { CONTRACT 名（host 请求通道子集；字符串单源，本单元 ToStr 唯一出口） }
  kWorkflowHostSpawnAgent = 'SpawnAgent';
  kWorkflowHostReserve = 'ReserveAgentCalls';
  kWorkflowHostPhase = 'Phase';
  kWorkflowHostLog = 'Log';
  kWorkflowHostTelemetry = 'Telemetry';
  kWorkflowHostBudgetQuery = 'BudgetQuery';
  kWorkflowHostRenderTemplate = 'RenderTemplate';
  kWorkflowHostScratchFile = 'ScratchFile';
  kWorkflowHostGitDiffSince = 'GitDiffSince';
  { pause/await_user 控制令牌（grok pause(kind,msg)/await_user 映射） }
  kWorkflowPauseToken = 'pause';
  kWorkflowAwaitUser = 'await_user';
  { validate 禁令子串（小写归一后命中即拒；timestamp 等价物含 wall-clock 源） }
  kWorkflowBanEval = 'eval';
  kWorkflowBanSleep = 'sleep';
  kWorkflowBanExit = 'exit';
  kWorkflowBanTimestamp = 'timestamp';
  { P2-154 校验错误文本叶常量唯一文本环（banned 前缀单件 + 缺名/超帽/缺标题三整句；
    ValidateScript 五腿 + ValidateMeta 三腿共八腿同词消费，门测同词钉住） }
  kWorkflowBannedPrefix = 'workflow banned: ';
  kWorkflowMissingNameText = 'workflow missing name';
  kWorkflowTooManyPhasesText = 'workflow too many phases';
  kWorkflowPhaseMissingTitleText = 'workflow phase missing title';

type
  EWorkflowError = class(ECore);

  { host 请求通道（CONTRACT 点名 8 种 + Release 为 Reserve 配对内部种） }
  TWorkflowHostKind = (whSpawnAgent, whReserveAgentCalls, whReleaseAgentCalls,
    whPhase, whLog, whTelemetry, whBudgetQuery, whRenderTemplate,
    whScratchFile, whGitDiffSince);

  TWorkflowHostRequest = record
    Kind: TWorkflowHostKind;
    Name: string;
    Payload: string;
  end;

  { 编排元（拒脚本 DSL 的数据形：名 + 描述 + Phase 列表；Phase 数护栏） }
  TWorkflowPhase = record
    Title: string;
    Detail: string;
  end;

  TWorkflowMeta = record
    Name: string;
    Description: string;
    Phases: array of TWorkflowPhase;
  end;

  { journal 条目（seq/kind/hash/value；hash=Fnv1a64Hex(kind+value)） }
  TWorkflowJournalEntry = record
    Seq: QWord;
    Kind: string;
    Hash: string;
    Value: string;
  end;

  { 内存 journal（锁守卫；落轨经调用方 AppendEvent，见 JournalToEvent） }
  TWorkflowJournal = class
  private
    FMu: INativeMutex;
    FEntries: array of TWorkflowJournalEntry;
    FBytes: Int64;
  public
    constructor Create;
    destructor Destroy; override;
    function Count: Integer;
    function EntryAt(AIndex: Integer): TWorkflowJournalEntry;
    { 记录（seq=Count；超 journal 字节帽即 False，不落条） }
    function RecordEntry(const AKind, AValue: string): Boolean;
    { 重放（seq 越界=False；hash 失配=False 即分叉；命中则 AValue 回填） }
    function Replay(ASeq: QWord; const AKind, AHash: string;
      out AValue: string): Boolean;
    { 覆盖（本 journal 含该 kind 即 True；jobs 落轨认领见 CoversJobKind） }
    function Covers(const AKind: string): Boolean;
    { 裁剪（仅保留尾部 AKeep 条；返回裁掉条数） }
    function Prune(AKeep: Integer): Integer;
    procedure Clear;
  end;

  { 运行态（validate 先行 + 预算预留 + journal；默认关由调用方守门） }
  TWorkflowRun = class
  private
    FMeta: TWorkflowMeta;
    FJournal: TWorkflowJournal;
    FHostCalls: QWord;
    FReserved: QWord;
    FSpawned: QWord;
    FPaused: Boolean;
    FPauseKind: string;
    function ChargeHostCall: Boolean;
  public
    constructor Create(const AMeta: TWorkflowMeta);
    destructor Destroy; override;
    function Journal: TWorkflowJournal;
    function HostCalls: QWord;
    function ReservedCalls: QWord;
    function IsPaused: Boolean;
    function PauseKind: string;
    { host 通道（每调用耗 1 host 预算；超 MAX_HOST_CALLS 即 False） }
    function Phase(const ATitle: string): Boolean;
    function Log(const AMessage: string): Boolean;
    function Telemetry(const AName, AFieldsJson: string): Boolean;
    function BudgetQuery(out AStateJson: string): Boolean;
    function RenderTemplate(const AName, AVarsJson: string;
      out ARendered: string): Boolean;
    function ScratchFile(const AName, AContent: string;
      out APath: string): Boolean;
    function GitDiffSince(const ACommit: string; out ADiff: string): Boolean;
    { Reserve 先行 + Spawn（parallel 语义见 ParallelSpawn） }
    function ReserveAgentCalls(ACount: QWord): Boolean;
    function ReleaseAgentCalls(ACount: QWord): Boolean;
    function SpawnAgent(const APrompt: string): Boolean;
    { parallel() 预算预留：先 Reserve(N) 再逐个 Spawn；任一失败即 False
      （已 Reserve 不自动释放，调用方显式 Release；超并行帽即拒） }
    function ParallelSpawn(const APrompts: array of string): Boolean;
    { pause/await_user（置位 + journal 落 pause 条；resume 由调用方清位） }
    function Pause(const AKind, AMessage: string): Boolean;
    function AwaitUser(const AMessage: string): Boolean;
    procedure Resume;
  end;

{ 开关（默认关；开即允许装配 workflow 面，老 jobs 路零变化） }
function WorkflowEnabled: Boolean;
procedure SetWorkflowEnabled(AValue: Boolean);

{ host 种转 CONTRACT 名（未知回空串） }
function WorkflowHostKindToStr(AKind: TWorkflowHostKind): string;
function TryStrToWorkflowHostKind(const S: string;
  out AKind: TWorkflowHostKind): Boolean;

{ 构造 helper（纯函数） }
function MakeWorkflowRequest(AKind: TWorkflowHostKind; const AName,
  APayload: string): TWorkflowHostRequest;
function WorkflowHashOf(const AKind, AValue: string): string;

{ validate 先行（False=拒，AErr 具名；禁 eval/sleep/exit/timestamp 等价物 +
  Phase 数/并行/长度上限；确定性：禁 wall-clock 源 now/gettick/datetime） }
function WorkflowValidateMeta(const AMeta: TWorkflowMeta;
  out AErr: string): Boolean;
function WorkflowValidateScriptText(const AScript: string;
  out AErr: string): Boolean;
{ P2-154 拦截句纯函数（叶常量前缀唯一文本环；ValidateScript 五腿同词消费，门测同词钉住） }
function WorkflowBannedText(const ABan: string): string; inline;

{ journal 兼容（jobs 落轨 kind 认领；D32 不退化） }
function WorkflowJournalCoversJobKind(const AKind: string): Boolean;
function WorkflowJournalEntryFromJob(ASeq: QWord; const AKind, AJobId,
  AState, AOutput: string): TWorkflowJournalEntry;

{ journal 落轨（调用方 session.AppendEvent；kind=workflow_journal） }
function WorkflowJournalToEventPayload(const AEntry: TWorkflowJournalEntry): string;

implementation

uses
  code888.runtime.jobs;

var
  GWorkflowEnabled: Boolean = False;

function WorkflowEnabled: Boolean;
begin
  Result := GWorkflowEnabled;
end;

procedure SetWorkflowEnabled(AValue: Boolean);
begin
  GWorkflowEnabled := AValue;
end;

function WorkflowHostKindToStr(AKind: TWorkflowHostKind): string;
begin
  case AKind of
    whSpawnAgent: Result := kWorkflowHostSpawnAgent;
    whReserveAgentCalls: Result := kWorkflowHostReserve;
    whReleaseAgentCalls: Result := 'ReleaseAgentCalls';
    whPhase: Result := kWorkflowHostPhase;
    whLog: Result := kWorkflowHostLog;
    whTelemetry: Result := kWorkflowHostTelemetry;
    whBudgetQuery: Result := kWorkflowHostBudgetQuery;
    whRenderTemplate: Result := kWorkflowHostRenderTemplate;
    whScratchFile: Result := kWorkflowHostScratchFile;
    whGitDiffSince: Result := kWorkflowHostGitDiffSince;
  end;
end;

function TryStrToWorkflowHostKind(const S: string;
  out AKind: TWorkflowHostKind): Boolean;
begin
  Result := True;
  if S = kWorkflowHostSpawnAgent then
    AKind := whSpawnAgent
  else if S = kWorkflowHostReserve then
    AKind := whReserveAgentCalls
  else if S = 'ReleaseAgentCalls' then
    AKind := whReleaseAgentCalls
  else if S = kWorkflowHostPhase then
    AKind := whPhase
  else if S = kWorkflowHostLog then
    AKind := whLog
  else if S = kWorkflowHostTelemetry then
    AKind := whTelemetry
  else if S = kWorkflowHostBudgetQuery then
    AKind := whBudgetQuery
  else if S = kWorkflowHostRenderTemplate then
    AKind := whRenderTemplate
  else if S = kWorkflowHostScratchFile then
    AKind := whScratchFile
  else if S = kWorkflowHostGitDiffSince then
    AKind := whGitDiffSince
  else
    Result := False;
end;

function MakeWorkflowRequest(AKind: TWorkflowHostKind; const AName,
  APayload: string): TWorkflowHostRequest;
begin
  Result.Kind := AKind;
  Result.Name := AName;
  Result.Payload := APayload;
end;

function WorkflowHashOf(const AKind, AValue: string): string;
begin
  Result := Fnv1a64HexStr(AKind + #10 + AValue);
end;

function HasBanWord(const ALower, ABan: string): Boolean;
var
  P: Integer;
begin
  P := Pos(ABan, ALower);
  Result := P > 0;
end;

{ P2-154 拦截句纯函数（叶常量前缀唯一文本环） }
function WorkflowBannedText(const ABan: string): string; inline;
begin
  Result := kWorkflowBannedPrefix + ABan;
end;

function WorkflowValidateScriptText(const AScript: string;
  out AErr: string): Boolean;
var
  L: string;
begin
  Result := False;
  AErr := '';
  L := LowerCase(AScript);
  if HasBanWord(L, kWorkflowBanEval) then
  begin
    AErr := WorkflowBannedText(kWorkflowBanEval);
    Exit;
  end;
  if HasBanWord(L, kWorkflowBanSleep) then
  begin
    AErr := WorkflowBannedText(kWorkflowBanSleep);
    Exit;
  end;
  if HasBanWord(L, kWorkflowBanExit) then
  begin
    AErr := WorkflowBannedText(kWorkflowBanExit);
    Exit;
  end;
  if HasBanWord(L, kWorkflowBanTimestamp) then
  begin
    AErr := WorkflowBannedText(kWorkflowBanTimestamp);
    Exit;
  end;
  if HasBanWord(L, 'now(') or HasBanWord(L, 'gettick') or
    HasBanWord(L, 'datetime') or HasBanWord(L, 'wall-clock') or
    HasBanWord(L, 'wallclock') then
  begin
    AErr := WorkflowBannedText('wall-clock');
    Exit;
  end;
  Result := True;
end;

function WorkflowValidateMeta(const AMeta: TWorkflowMeta;
  out AErr: string): Boolean;
var
  I: Integer;
begin
  Result := False;
  AErr := '';
  if Trim(AMeta.Name) = '' then
  begin
    AErr := kWorkflowMissingNameText;
    Exit;
  end;
  if Length(AMeta.Phases) > CODE888_WORKFLOW_MAX_PHASES then
  begin
    AErr := kWorkflowTooManyPhasesText;
    Exit;
  end;
  for I := 0 to High(AMeta.Phases) do
  begin
    if Trim(AMeta.Phases[I].Title) = '' then
    begin
      AErr := kWorkflowPhaseMissingTitleText;
      Exit;
    end;
    if not WorkflowValidateScriptText(AMeta.Phases[I].Title + #10 +
      AMeta.Phases[I].Detail, AErr) then
      Exit;
  end;
  if not WorkflowValidateScriptText(AMeta.Name + #10 + AMeta.Description,
    AErr) then
    Exit;
  Result := True;
end;

function WorkflowJournalCoversJobKind(const AKind: string): Boolean;
begin
  { 薄接线 jobs/subagent：D32 落轨即 journal（执行语义零改；
    与 jobs.JobJournalCovers 同义，子代理登记簿经 jobs 侧 team Spawn 承担） }
  Result := JobJournalCovers(AKind) or (AKind = 'workflow_journal');
end;

function WorkflowJournalEntryFromJob(ASeq: QWord; const AKind, AJobId,
  AState, AOutput: string): TWorkflowJournalEntry;
var
  B: IJsonBuilder;
begin
  B := JsonBuilder(128);
  B.BeginObject;
  B.Key('id'); B.Str(AJobId);
  B.Key('state'); B.Str(AState);
  B.Key('output'); B.Str(AOutput);
  B.EndObject;
  Result.Seq := ASeq;
  Result.Kind := AKind;
  Result.Value := B.ToString;
  Result.Hash := WorkflowHashOf(AKind, Result.Value);
end;

function WorkflowJournalToEventPayload(
  const AEntry: TWorkflowJournalEntry): string;
var
  B: IJsonBuilder;
begin
  B := JsonBuilder(192);
  B.BeginObject;
  B.Key('seq'); B.Int(Int64(AEntry.Seq));
  B.Key('kind'); B.Str(AEntry.Kind);
  B.Key('hash'); B.Str(AEntry.Hash);
  B.Key('value'); B.Str(AEntry.Value);
  B.EndObject;
  Result := B.ToString;
end;

{ ── journal ── }

constructor TWorkflowJournal.Create;
begin
  inherited Create;
  FMu := Mutex;
  FBytes := 0;
end;

destructor TWorkflowJournal.Destroy;
begin
  FMu := nil;
  inherited Destroy;
end;

function TWorkflowJournal.Count: Integer;
begin
  FMu.Acquire;
  try
    Result := Length(FEntries);
  finally
    FMu.Release;
  end;
end;

function TWorkflowJournal.EntryAt(AIndex: Integer): TWorkflowJournalEntry;
begin
  Result := Default(TWorkflowJournalEntry);
  FMu.Acquire;
  try
    if (AIndex >= 0) and (AIndex < Length(FEntries)) then
      Result := FEntries[AIndex];
  finally
    FMu.Release;
  end;
end;

function TWorkflowJournal.RecordEntry(const AKind, AValue: string): Boolean;
var
  E: TWorkflowJournalEntry;
  N: Integer;
begin
  Result := False;
  FMu.Acquire;
  try
    if FBytes + Length(AKind) + Length(AValue) + 32 >
      CODE888_WORKFLOW_JOURNAL_MAX_BYTES then
      Exit;
    N := Length(FEntries);
    E.Seq := QWord(N);
    E.Kind := AKind;
    E.Value := AValue;
    E.Hash := WorkflowHashOf(AKind, AValue);
    SetLength(FEntries, N + 1);
    FEntries[N] := E;
    FBytes := FBytes + Length(AKind) + Length(AValue) + 32;
    Result := True;
  finally
    FMu.Release;
  end;
end;

function TWorkflowJournal.Replay(ASeq: QWord; const AKind, AHash: string;
  out AValue: string): Boolean;
begin
  Result := False;
  AValue := '';
  FMu.Acquire;
  try
    if ASeq >= QWord(Length(FEntries)) then
      Exit;
    if FEntries[ASeq].Kind <> AKind then
      Exit;
    if FEntries[ASeq].Hash <> AHash then
      Exit;
    AValue := FEntries[ASeq].Value;
    Result := True;
  finally
    FMu.Release;
  end;
end;

function TWorkflowJournal.Covers(const AKind: string): Boolean;
var
  I: Integer;
begin
  if WorkflowJournalCoversJobKind(AKind) then
    Exit(True);
  FMu.Acquire;
  try
    for I := 0 to High(FEntries) do
      if FEntries[I].Kind = AKind then
        Exit(True);
  finally
    FMu.Release;
  end;
  Result := (AKind = kWorkflowHostPhase) or (AKind = kWorkflowHostLog) or
    (AKind = kWorkflowHostTelemetry) or (AKind = kWorkflowHostSpawnAgent) or
    (AKind = kWorkflowHostReserve) or (AKind = kWorkflowHostBudgetQuery) or
    (AKind = kWorkflowHostRenderTemplate) or (AKind = kWorkflowHostScratchFile) or
    (AKind = kWorkflowHostGitDiffSince) or (AKind = kWorkflowPauseToken) or
    (AKind = kWorkflowAwaitUser);
end;

function TWorkflowJournal.Prune(AKeep: Integer): Integer;
var
  N, DropN, I: Integer;
begin
  Result := 0;
  if AKeep < 0 then
    AKeep := 0;
  FMu.Acquire;
  try
    N := Length(FEntries);
    if N <= AKeep then
      Exit(0);
    DropN := N - AKeep;
    for I := 0 to AKeep - 1 do
    begin
      FEntries[I] := FEntries[I + DropN];
      FEntries[I].Seq := QWord(I);
    end;
    SetLength(FEntries, AKeep);
    FBytes := 0;
    for I := 0 to High(FEntries) do
      FBytes := FBytes + Length(FEntries[I].Kind) +
        Length(FEntries[I].Value) + 32;
    Result := DropN;
  finally
    FMu.Release;
  end;
end;

procedure TWorkflowJournal.Clear;
begin
  FMu.Acquire;
  try
    SetLength(FEntries, 0);
    FBytes := 0;
  finally
    FMu.Release;
  end;
end;

{ ── run ── }

constructor TWorkflowRun.Create(const AMeta: TWorkflowMeta);
begin
  inherited Create;
  FMeta := AMeta;
  FJournal := TWorkflowJournal.Create;
  FHostCalls := 0;
  FReserved := 0;
  FSpawned := 0;
  FPaused := False;
  FPauseKind := '';
end;

destructor TWorkflowRun.Destroy;
begin
  FJournal.Free;
  inherited Destroy;
end;

function TWorkflowRun.Journal: TWorkflowJournal;
begin
  Result := FJournal;
end;

function TWorkflowRun.HostCalls: QWord;
begin
  Result := FHostCalls;
end;

function TWorkflowRun.ReservedCalls: QWord;
begin
  Result := FReserved;
end;

function TWorkflowRun.IsPaused: Boolean;
begin
  Result := FPaused;
end;

function TWorkflowRun.PauseKind: string;
begin
  Result := FPauseKind;
end;

function TWorkflowRun.ChargeHostCall: Boolean;
begin
  if FHostCalls >= QWord(CODE888_WORKFLOW_MAX_HOST_CALLS) then
    Exit(False);
  Inc(FHostCalls);
  Result := True;
end;

function TWorkflowRun.Phase(const ATitle: string): Boolean;
begin
  Result := False;
  if FPaused then
    Exit;
  if not ChargeHostCall then
    Exit;
  Result := FJournal.RecordEntry(kWorkflowHostPhase, ATitle);
end;

function TWorkflowRun.Log(const AMessage: string): Boolean;
begin
  Result := False;
  if FPaused then
    Exit;
  if not ChargeHostCall then
    Exit;
  Result := FJournal.RecordEntry(kWorkflowHostLog, AMessage);
end;

function TWorkflowRun.Telemetry(const AName, AFieldsJson: string): Boolean;
var
  B: IJsonBuilder;
begin
  Result := False;
  if FPaused then
    Exit;
  if not ChargeHostCall then
    Exit;
  B := JsonBuilder(128);
  B.BeginObject;
  B.Key('name'); B.Str(AName);
  B.Key('fields'); B.Str(AFieldsJson);
  B.EndObject;
  Result := FJournal.RecordEntry(kWorkflowHostTelemetry, B.ToString);
end;

function TWorkflowRun.BudgetQuery(out AStateJson: string): Boolean;
begin
  Result := False;
  AStateJson := '';
  if FPaused then
    Exit;
  if not ChargeHostCall then
    Exit;
  AStateJson := '{"host_calls":' + IntToStr(Int64(FHostCalls)) +
    ',"reserved":' + IntToStr(Int64(FReserved)) + '}';
  Result := FJournal.RecordEntry(kWorkflowHostBudgetQuery, AStateJson);
end;

function TWorkflowRun.RenderTemplate(const AName, AVarsJson: string;
  out ARendered: string): Boolean;
begin
  Result := False;
  ARendered := '';
  if FPaused then
    Exit;
  if not ChargeHostCall then
    Exit;
  ARendered := AName + ':' + AVarsJson;
  Result := FJournal.RecordEntry(kWorkflowHostRenderTemplate, ARendered);
end;

function TWorkflowRun.ScratchFile(const AName, AContent: string;
  out APath: string): Boolean;
begin
  Result := False;
  APath := '';
  if FPaused then
    Exit;
  if not ChargeHostCall then
    Exit;
  APath := 'scratch/' + AName;
  Result := FJournal.RecordEntry(kWorkflowHostScratchFile,
    AName + #10 + AContent);
end;

function TWorkflowRun.GitDiffSince(const ACommit: string;
  out ADiff: string): Boolean;
begin
  Result := False;
  ADiff := '';
  if FPaused then
    Exit;
  if not ChargeHostCall then
    Exit;
  ADiff := 'diff-since:' + ACommit;
  Result := FJournal.RecordEntry(kWorkflowHostGitDiffSince, ADiff);
end;

function TWorkflowRun.ReserveAgentCalls(ACount: QWord): Boolean;
begin
  Result := False;
  if FPaused then
    Exit;
  if not ChargeHostCall then
    Exit;
  if FReserved + ACount > QWord(CODE888_WORKFLOW_MAX_HOST_CALLS) then
    Exit;
  FReserved := FReserved + ACount;
  Result := FJournal.RecordEntry(kWorkflowHostReserve, IntToStr(Int64(ACount)));
end;

function TWorkflowRun.ReleaseAgentCalls(ACount: QWord): Boolean;
begin
  Result := False;
  if FPaused then
    Exit;
  if ACount > FReserved then
    ACount := FReserved;
  FReserved := FReserved - ACount;
  Result := FJournal.RecordEntry('ReleaseAgentCalls',
    IntToStr(Int64(ACount)));
end;

function TWorkflowRun.SpawnAgent(const APrompt: string): Boolean;
var
  E: string;
begin
  Result := False;
  if FPaused then
    Exit;
  if Trim(APrompt) = '' then
    Exit;
  if not WorkflowValidateScriptText(APrompt, E) then
    Exit;
  if FSpawned >= FReserved then
    Exit;
  if not ChargeHostCall then
    Exit;
  Inc(FSpawned);
  Result := FJournal.RecordEntry(kWorkflowHostSpawnAgent, APrompt);
end;

function TWorkflowRun.ParallelSpawn(
  const APrompts: array of string): Boolean;
var
  I: Integer;
begin
  Result := False;
  if FPaused then
    Exit;
  if Length(APrompts) = 0 then
    Exit(True);
  if Length(APrompts) > CODE888_WORKFLOW_MAX_PARALLEL then
    Exit;
  if not ReserveAgentCalls(QWord(Length(APrompts))) then
    Exit;
  for I := 0 to High(APrompts) do
    if not SpawnAgent(APrompts[I]) then
      Exit;
  Result := True;
end;

function TWorkflowRun.Pause(const AKind, AMessage: string): Boolean;
begin
  Result := False;
  if FPaused then
    Exit;
  if not ChargeHostCall then
    Exit;
  FPaused := True;
  FPauseKind := AKind;
  Result := FJournal.RecordEntry(kWorkflowPauseToken, AKind + #10 + AMessage);
end;

function TWorkflowRun.AwaitUser(const AMessage: string): Boolean;
begin
  Result := Pause(kWorkflowAwaitUser, AMessage);
end;

procedure TWorkflowRun.Resume;
begin
  FPaused := False;
  FPauseKind := '';
end;

end.
