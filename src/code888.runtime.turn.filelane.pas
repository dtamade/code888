unit code888.runtime.turn.filelane;
{**
 * turn 工具 lane 准入叶（D 章 T1 全通道 + E3 文件双门 + T3 有界等待）。
 * 非 agent 工具先经 SchedChannelOf 定通道，再占该通道运行位：
 * file 通道叠加同路径锁（双门），exec/net/media/meta 为单门；
 * run_agent 永不到此（turn 内早退走 agent lane）。
 * Acquire 占位、Release 归还，跨 RunOneToolCall 调用对；拒绝具名
 * esExecuting 错 part + hook，不进 Invoke。
 * 等待一律有界（kSchedTurnEnterTimeoutMs，取消令牌可打断），超时/
 * 取消具名拒绝并归还已占位，不钉死 turn worker。
 * 宿主能力经显参注入（门/表/取消令牌/钩子桥），永不反指 runtime.turn。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.thread.intf,
  nextpas.core.json.value,
  nextpas.core.time,
  code888.protocol,
  code888.hooks,
  code888.runtime.sched,
  code888.tools.flock,
  code888.tools.registry,
  code888.tools.truncate;

type
  { 通道占位三元（Acquire 占位，Release 归还；GateChannel 为实际占位通道，
    file=双门其余=单门，Release 据此归还——通道与占位一一对应；
    D2-T6：GateWaitMs 为本次 Acquire 门侧等待毫秒，快径即 0，供审计载荷，
    只加观测不改判定）。 }
  TTurnFileLane = record
    GateHeld: Boolean;
    GateChannel: TSchedChannel;
    PathHeld: string;
    PathMode: TPathLockMode;
    GateWaitMs: Int64;
  end;

  { 钩子桥（TProcSegment 同形 plain-proc + ctx，无 of object） }
  TFileLaneHookFn = procedure(AHookCtx: Pointer; AType: THookType;
    const AKind, APayload: string);

  { T-22：批内 wave 规划资源键（纯数据；规划器只比较，不占位）。
    Parallel=能力声明可并行且只读且非硬独占通道（exec/agent 恒独占）；
    Channel=SchedChannelOfSpec 真身通道（配额分层）；
    Path/Exclusive=file 通道同路径冲突键（写独占；读共享）。 }
  TToolWaveItem = record
    Parallel: Boolean;
    Channel: TSchedChannel;
    Path: string;
    Exclusive: Boolean;
  end;

  TToolWaveSpan = record
    First: Integer;
    Last: Integer;
  end;
  TToolWaveSpanArray = array of TToolWaveSpan;

{ 单调用资源键提取（AInput 须为已解析对象；解析失败传空对象即可——
  file 通道无路径键，仍按通道配额分层）。 }
function ToolWaveItemOf(const ACall: TToolCall; const ASpec: TToolSpec;
  const AInput: TJsonValue): TToolWaveItem;

{ 两调用能否同 wave（False=必须分层：任一不可并行、或 file 同路径写冲突）。 }
function ToolWaveItemsConflict(const A, B: TToolWaveItem): Boolean;

{ T-22 批内拓扑分层（贪心首次适配；wave 为连续区间，序保持）：
  - 不可并行调用独占一 wave（前后不可并行项自动切断）；
  - 可并行调用仅当与当前 wave 全部成员相容且通道/全局运行帽未满才并入；
  - AGate=nil 用 D37 冻结常量帽（测试桩），否则取活帽。
  纯函数：零 IO、零分配除结果数组；门禁/占位仍归 FileLaneAcquire。 }
function ToolWavePlan(const AItems: array of TToolWaveItem;
  AGate: TSchedGate): TToolWaveSpanArray;

{ True=席位已占，调用方须 FileLaneRelease；False=已落具名错 part。
  AChannel 恒为解析通道（成功/拒绝皆有效，供调用方审计）；
  ARefusal 成功即 ''，拒绝即具名原因（门/锁），调用方落 sched_shed 轨。
  ASpec 为 PrepareToolCall 已解析的真身规格（Class_/SideEffect 定通道；
  调用方必传真身，不在此二次查表——单源防漂移）。
  D2-T2：单调用总预算 kSchedTurnEnterTimeoutMs（首段耗时扣减后余量给次段，
  取消全程可打断；超时具名归还已占位，不钉死 worker）。 }
function FileLaneAcquire(var ALane: TTurnFileLane; const ACall: TToolCall;
  const ASpec: TToolSpec; const AInput: TJsonValue; AGate: TSchedGate;
  ATbl: TPathLockTable;
  ACancel: ICancellationToken; AHook: TFileLaneHookFn; AHookCtx: Pointer;
  out APart: TPart; out AChannel: TSchedChannel; out ARefusal: string): Boolean;
procedure FileLaneRelease(var ALane: TTurnFileLane; AGate: TSchedGate;
  ATbl: TPathLockTable);
{ D2-T1：exec 单占位判定单源（filelane 已持 scExec 即 True，窄槽跳过二次占位；
  纯函数，turn 主路与门测同调它，不各写条件）。 }
function ExecLaneAlreadyHeld(const ALane: TTurnFileLane): Boolean;
{ D2-T2：剩余预算纯函数（max(0, total-elapsed)；门段耗时扣减后给路径段）。 }
function FileLaneBudgetLeft(ATotalMs, AElapsedMs: Int64): Int64;
{ D2-T2：预算可注入口（FileLaneAcquire 即 Budget(kSchedTurnEnterTimeoutMs)；
  门测注小预算复现超时 expiry，生产恒走默认 30s）。 }
function FileLaneAcquireBudget(var ALane: TTurnFileLane; const ACall: TToolCall;
  const ASpec: TToolSpec; const AInput: TJsonValue; AGate: TSchedGate;
  ATbl: TPathLockTable;
  ACancel: ICancellationToken; AHook: TFileLaneHookFn; AHookCtx: Pointer;
  ABudgetMs: Int64;
  out APart: TPart; out AChannel: TSchedChannel; out ARefusal: string): Boolean;

implementation

function FileLaneAcquire(var ALane: TTurnFileLane; const ACall: TToolCall;
  const ASpec: TToolSpec; const AInput: TJsonValue; AGate: TSchedGate;
  ATbl: TPathLockTable;
  ACancel: ICancellationToken; AHook: TFileLaneHookFn; AHookCtx: Pointer;
  out APart: TPart; out AChannel: TSchedChannel; out ARefusal: string): Boolean;
begin
  Result := FileLaneAcquireBudget(ALane, ACall, ASpec, AInput, AGate, ATbl,
    ACancel, AHook, AHookCtx, kSchedTurnEnterTimeoutMs, APart, AChannel, ARefusal);
end;

function ExecLaneAlreadyHeld(const ALane: TTurnFileLane): Boolean;
begin
  Result := ALane.GateHeld and (ALane.GateChannel = scExec);
end;

function FileLaneBudgetLeft(ATotalMs, AElapsedMs: Int64): Int64;
begin
  Result := ATotalMs - AElapsedMs;
  if Result < 0 then
    Result := 0;
end;

{ T-22：通道运行帽（活门优先；nil 门守 D37 冻结常量，测试桩不建门）。 }
function ToolWaveRunningCap(AGate: TSchedGate;
  AChannel: TSchedChannel): Integer;
begin
  if AGate <> nil then
    Result := AGate.RunningCap(AChannel)
  else
    Result := SchedChannelCapsOf(DefaultSchedLimits, AChannel).MaxRunning;
end;

function ToolWaveItemOf(const ACall: TToolCall; const ASpec: TToolSpec;
  const AInput: TJsonValue): TToolWaveItem;
var
  Kind: TPathExtractKind;
begin
  Result.Channel := SchedChannelOfSpec(ASpec);
  { 只读 + 能力声明 + 非硬独占通道才可并行：写/exec/agent 永不进并行 wave
    （Exec 通道含终端/长命令，agent 通道由 team 扇出单源承担）。 }
  Result.Parallel := ASpec.Capabilities.Parallel and
    ASpec.Capabilities.IsReadOnly and
    (Result.Channel <> scExec) and (Result.Channel <> scAgent);
  Result.Path := '';
  Result.Exclusive := False;
  if Result.Channel = scFile then
  begin
    Kind := PathExtractKindOf(ACall.Name);
    if Kind = pekSingle then
      Result.Path := PathExtractSingle(AInput)
    else if Kind = pekPatchFirst then
      Result.Path := PathExtractPatchFirst(AInput);
    if Result.Path <> '' then
      Result.Exclusive :=
        PathLockModeOf(ACall.Name, not ASpec.Capabilities.IsReadOnly) = plmWrite;
  end;
end;

function ToolWaveItemsConflict(const A, B: TToolWaveItem): Boolean;
begin
  if (not A.Parallel) or (not B.Parallel) then
    Exit(True);
  { 同路径读读可并行；任一侧写即分层（与 FileLaneAcquire 的锁模式同源）。 }
  Result := (A.Channel = scFile) and (B.Channel = scFile) and
    (A.Path <> '') and (A.Path = B.Path) and (A.Exclusive or B.Exclusive);
end;

function ToolWavePlan(const AItems: array of TToolWaveItem;
  AGate: TSchedGate): TToolWaveSpanArray;
var
  I, J, Start, Total: Integer;
  Counts: array[TSchedChannel] of Integer;
  Fits: Boolean;
  Ch: TSchedChannel;
begin
  Result := nil;
  if Length(AItems) = 0 then
    Exit;
  for Ch := Low(TSchedChannel) to High(TSchedChannel) do
    Counts[Ch] := 0;
  Start := 0;
  Total := 1;
  Counts[AItems[0].Channel] := 1;
  for I := 1 to High(AItems) do
  begin
    { 批内序拓扑：只尝试并入当前 wave；失败即开新 wave（后续不再回填，
      保证 wave 为连续区间、任意 wave k 的全部调用都排在 k+1 之前）。 }
    Fits := AItems[I].Parallel and (Total < kSchedGlobalMaxRunning);
    if Fits and (Counts[AItems[I].Channel] >=
      ToolWaveRunningCap(AGate, AItems[I].Channel)) then
      Fits := False;
    if Fits then
      for J := Start to I - 1 do
        if ToolWaveItemsConflict(AItems[I], AItems[J]) then
        begin
          Fits := False;
          Break;
        end;
    if not Fits then
    begin
      SetLength(Result, Length(Result) + 1);
      Result[High(Result)].First := Start;
      Result[High(Result)].Last := I - 1;
      Start := I;
      for Ch := Low(TSchedChannel) to High(TSchedChannel) do
        Counts[Ch] := 0;
      Total := 0;
    end;
    Inc(Counts[AItems[I].Channel]);
    Inc(Total);
  end;
  SetLength(Result, Length(Result) + 1);
  Result[High(Result)].First := Start;
  Result[High(Result)].Last := High(AItems);
end;

function FileLaneAcquireBudget(var ALane: TTurnFileLane; const ACall: TToolCall;
  const ASpec: TToolSpec; const AInput: TJsonValue; AGate: TSchedGate;
  ATbl: TPathLockTable;
  ACancel: ICancellationToken; AHook: TFileLaneHookFn; AHookCtx: Pointer;
  ABudgetMs: Int64;
  out APart: TPart; out AChannel: TSchedChannel; out ARefusal: string): Boolean;
var
  Ch: TSchedChannel;
  Mode: TPathLockMode;
  Kind: TPathExtractKind;
  LockPath: string;
  GateReason, LockReason: string;
  GateHeld: Boolean;
  ToolRes: TToolResult;
  StartTick, GateWaitMs: Int64;
  LeftMs: Int64;
begin
  Result := False;
  APart := Default(TPart);
  AChannel := scFile;
  ARefusal := '';
  ALane.GateHeld := False;
  ALane.GateChannel := scFile;
  ALane.PathHeld := '';
  ALane.GateWaitMs := 0;
  { T1：调用方传入的真身规格定通道（D2-T4b：显式 lane 优先，
    tlInherit 回落启发；与 PrepareToolCall 同一 ASpec，无二次查表漂移）。 }
  Ch := SchedChannelOfSpec(ASpec);
  AChannel := Ch;
  GateHeld := False;
  GateWaitMs := 0;
  { 通道位（各进各 lane；无路径工具同样占通道位，防通道超配）。
    D2-T2/T6：有界等待计时（预算可注入，生产恒 30s；取消可打断；
    EnterTimed 实测等待，快径即 0，供审计；超时具名拒绝）。 }
  StartTick := Int64(GetTickCount64);
  if AGate <> nil then
  begin
    if AGate.EnterTimed(Ch, 1, ABudgetMs, ACancel, GateReason,
      GateWaitMs) <> sdRun then
    begin
      ARefusal := GateReason;
      ALane.GateWaitMs := GateWaitMs;
      ToolRes := MakeToolResultError(ACall.Id, esExecuting, GateReason);
      TruncateToolResult(ToolRes);
      APart := MakeToolResultPart(ToolRes);
      if Assigned(AHook) then
        AHook(AHookCtx, htPostToolUse, kHookKindToolResult,
          HookPayloadToolResult(ACall.Name, ToolRes));
      Exit(False);
    end;
    GateHeld := True;
    ALane.GateHeld := True;
    ALane.GateChannel := Ch;
    ALane.GateWaitMs := GateWaitMs;
  end;
  { 同路径锁（仅 file 通道有路径工具；无路径/提取失败跳过；
    非 file 通道不进路径锁——通道拒绝更不进锁）。
    D2-T2：路径等待用剩余预算（总预算扣减门段耗时，余量零即时拒；
    拒绝时归还通道位）。 }
  Kind := PathExtractKindOf(ACall.Name);
  LockPath := '';
  if Ch = scFile then
  begin
    if Kind = pekSingle then
      LockPath := PathExtractSingle(AInput)
    else if Kind = pekPatchFirst then
      LockPath := PathExtractPatchFirst(AInput);
  end;
  if (LockPath <> '') and (ATbl <> nil) then
  begin
    { 锁模式取自同一 ASpec（只读共享/写独占；与通道判定同源）。 }
    Mode := PathLockModeOf(ACall.Name, not ASpec.Capabilities.IsReadOnly);
    LeftMs := FileLaneBudgetLeft(ABudgetMs, SchedElapsedMs(QWord(StartTick)));
    if ATbl.Acquire(LockPath, Mode, LeftMs, ACancel,
      LockReason) <> pldHold then
    begin
      ARefusal := LockReason;
      if GateHeld then
      begin
        AGate.Leave(Ch, 1);
        ALane.GateHeld := False;
      end;
      ToolRes := MakeToolResultError(ACall.Id, esExecuting, LockReason);
      TruncateToolResult(ToolRes);
      APart := MakeToolResultPart(ToolRes);
      if Assigned(AHook) then
        AHook(AHookCtx, htPostToolUse, kHookKindToolResult,
          HookPayloadToolResult(ACall.Name, ToolRes));
      Exit(False);
    end;
    ALane.PathHeld := LockPath;
    ALane.PathMode := Mode;
  end;
  Result := True;
end;

procedure FileLaneRelease(var ALane: TTurnFileLane; AGate: TSchedGate;
  ATbl: TPathLockTable);
begin
  if ALane.PathHeld <> '' then
  begin
    if ATbl <> nil then
      ATbl.Release(ALane.PathHeld, ALane.PathMode);
    ALane.PathHeld := '';
  end;
  if ALane.GateHeld then
  begin
    if AGate <> nil then
      AGate.Leave(ALane.GateChannel, 1);
    ALane.GateHeld := False;
  end;
end;

end.
