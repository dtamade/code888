unit code888.runtime.pool;

{**
 * runtime 命名池注册表（目标 8 T3：管理收敛单源）。
 * 建池单源（名/上限/长度类）+ 快照三指标；只做建池与快照，不做调度决策
 * （决策仍归 runtime.sched，防两门打架）。
 * 跨长度必分池（dispatch vs turn vs 泵跨长度必分池；同长度任务之间才收敛，
 * C6 实证：长 turn 与短分发挤一池即饥饿，单池回退门测挂死）。
 * 固定池内禁常驻阻塞任务（C4 根因：writer/读循环进池占满 worker 致帧任务饿死）。
 * 对照 grok-build 连接池（借在用不回收 + idle TTL 语义，拒 per-session 线程）
 * + codex 双循环（借按长度分离思想）；实现不 uses 对照仓。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.sync,
  nextpas.core.thread,
  nextpas.core.thread.intf;

type
  { 池长度类：跨类必分池（C6）；同类任务之间才收敛 }
  TPoolLengthClass = (plcDispatch, plcTurn, plcPump, plcTeam, plcAux);

  { 池快照三指标（T6 口径：Peak 峰值 + HitRate 复用命中 + DrainLeft 排空残留）。
    线程池 HitRate = 1 - 新起worker/任务数（StartedWorkerCount 差值口径）；
    连接/内存类预留零值（T8/T9 落地时填）。 }
  TPoolSnap = record
    Name: string;
    LengthClass: TPoolLengthClass;
    MaxWorkers: Integer;
    Started: Integer;
    Pending: Int64;
    Peak: Integer;
    HitRate: Double;
    DrainLeft: Int64;
  end;

  { 命名池注册表：建池单源 + 快照聚合（单锁一次取齐，GStatsMu 同形）。
    关停编排（WaitPoolDrainBounded + ShutdownTimeout 有界 join + 阶段机）仍归
    调用方（server.daemon），本表只管建池与读面。 }
  TPoolRegistry = class
  private
    type
      TEntry = record
        Name: string;
        LengthClass: TPoolLengthClass;
        MaxWorkers: Integer;
        Pool: IThreadPool;
        { Tasks: 已提交任务数（HitRate 分母）；PeakStarted: 历史峰值水位
          （worker 惰性启动只增不减，快照 max(水位, 当前在用)）。 }
        Tasks: Int64;
        PeakStarted: Int64;
      end;
    var
      FMu: INativeMutex;
      FEntries: array of TEntry;
    function FindLocked(const AName: string): Integer;
  public
    constructor Create;
    destructor Destroy; override;
    { 建池单源：同名同配复用（MaxWorkers/LengthClass 一致即返旧池）；
      同名异上限按新配重建（daemon 调用期解引：门测逐段注入不同上限，
      复用旧池即上限注入失效；旧池在飞任务由调用方 SHUT 编排先排空，
      本表只做引用切换；长度类不一致仍 EInvalidArgument，防跨长度混池）。 }
    function RegisterPool(const AName: string; AMaxWorkers: Integer;
      ALengthClass: TPoolLengthClass): IThreadPool;
    function FindPool(const AName: string): IThreadPool;
    { 释放条目引用（daemon 段收尾 SHUT 已 Shutdown 池后调用；Missing 即 no-op）。
      根因注记：Shutdown 后的池不可复用（core SubmitDirect 关后静默丢弃），
      段收尾必须释条目，下段重建新池——否则同名同配复用拿到已关池，
      提交全丢、客户端读侧永 block（C4→C5 同配相邻段挂死实证）。 }
    procedure ReleasePool(const AName: string);
    { 任务计数（HitRate 分母；调用方提交任务后调一次；快照单锁读）。 }
    procedure NoteTask(const AName: string);
    { 快照三指标（Peak 单调；HitRate/DrainLeft 见 TPoolSnap 口径）。 }
    procedure Snapshot(const AName: string; out ASnap: TPoolSnap);
    function PoolCount: Integer;
  end;

function PoolLengthClassToStr(AClass: TPoolLengthClass): string;

implementation

uses
  code888.protocol;

function PoolLengthClassToStr(AClass: TPoolLengthClass): string;
begin
  case AClass of
    plcDispatch: Result := 'dispatch';
    plcTurn: Result := 'turn';
    plcPump: Result := 'pump';
    plcTeam: Result := 'team';
    plcAux: Result := 'aux';
  else
    Result := 'unknown';
  end;
end;

constructor TPoolRegistry.Create;
begin
  inherited Create;
  FMu := Mutex;
  SetLength(FEntries, 0);
end;

destructor TPoolRegistry.Destroy;
var
  I: Integer;
begin
  { 多段 daemon 先后起停时旧段池若在运行中任务未收尾，Destroy 直释即悬垂
    调用方。收尾顺序：调用方先 WaitPoolDrainBounded + ShutdownTimeout 有界
    join（daemon SHUT 阶段机原序），空闲池此处不再二次 Shutdown；此处只释
    条目引用（接口计数归零时池自析构），不改调用方关停语义。 }
  FMu.Acquire;
  try
    for I := 0 to High(FEntries) do
      FEntries[I].Pool := nil;
    SetLength(FEntries, 0);
  finally
    FMu.Release;
  end;
  FMu := nil;
  inherited Destroy;
end;

function TPoolRegistry.FindLocked(const AName: string): Integer;
var
  I: Integer;
begin
  Result := -1;
  for I := 0 to High(FEntries) do
    if FEntries[I].Name = AName then
      Exit(I);
end;

function TPoolRegistry.RegisterPool(const AName: string; AMaxWorkers: Integer;
  ALengthClass: TPoolLengthClass): IThreadPool;
var
  Idx: Integer;
begin
  if AName = '' then
    raise EInvalidArgument.Create('pool registry: empty name');
  if AMaxWorkers < 0 then
    AMaxWorkers := 0;
  FMu.Acquire;
  try
    Idx := FindLocked(AName);
    if Idx >= 0 then
    begin
      if FEntries[Idx].LengthClass <> ALengthClass then
        raise EInvalidArgument.Create('pool registry: re-register length mismatch: ' + AName);
      if FEntries[Idx].MaxWorkers <> AMaxWorkers then
      begin
        { 同名异上限：释放旧引用按新上限重建。T4 关键语义：daemon 在
          “调用期解引”（读 GConnMaxWorkers 等注入值），0 = 自适应
          （core 按需启动）；随后门测注入改值时复用旧池即“上限注入失效”
          （C1 挂死根因：首段 dispatch 建 8-worker 池，shutdown 段注入 0
          仍复得旧 8-worker 池，旧池 worker 在关停链上永久 park，主线程
          WaitAllTimeout 永不到）。旧池在飞任务由调用方 SHUT 编排先排空，
          本表只做引用切换，不改关停语义。 }
        FEntries[Idx].Pool := nil;
        FEntries[Idx].MaxWorkers := AMaxWorkers;
        FEntries[Idx].Pool := ThreadPool(AMaxWorkers);
      end;
      Result := FEntries[Idx].Pool;
      Exit;
    end;
    SetLength(FEntries, Length(FEntries) + 1);
    Idx := High(FEntries);
    FEntries[Idx].Name := AName;
    FEntries[Idx].LengthClass := ALengthClass;
    FEntries[Idx].MaxWorkers := AMaxWorkers;
    FEntries[Idx].Pool := ThreadPool(AMaxWorkers);
    FEntries[Idx].Tasks := 0;
    FEntries[Idx].PeakStarted := 0;
    Result := FEntries[Idx].Pool;
  finally
    FMu.Release;
  end;
end;

function TPoolRegistry.FindPool(const AName: string): IThreadPool;
var
  Idx: Integer;
begin
  Result := nil;
  FMu.Acquire;
  try
    Idx := FindLocked(AName);
    if Idx >= 0 then
      Result := FEntries[Idx].Pool;
  finally
    FMu.Release;
  end;
end;

procedure TPoolRegistry.ReleasePool(const AName: string);
var
  Idx, I: Integer;
begin
  FMu.Acquire;
  try
    Idx := FindLocked(AName);
    if Idx < 0 then
      Exit;
    FEntries[Idx].Pool := nil;
    for I := Idx to High(FEntries) - 1 do
      FEntries[I] := FEntries[I + 1];
    SetLength(FEntries, Length(FEntries) - 1);
  finally
    FMu.Release;
  end;
end;

procedure TPoolRegistry.NoteTask(const AName: string);
var
  Idx: Integer;
begin
  FMu.Acquire;
  try
    Idx := FindLocked(AName);
    if Idx >= 0 then
      Inc(FEntries[Idx].Tasks);
  finally
    FMu.Release;
  end;
end;

procedure TPoolRegistry.Snapshot(const AName: string; out ASnap: TPoolSnap);
var
  Idx: Integer;
  StartedNow: Integer;
  NewStarted: Int64;
begin
  ASnap := Default(TPoolSnap);
  ASnap.Name := AName;
  FMu.Acquire;
  try
    Idx := FindLocked(AName);
    if Idx < 0 then
      Exit;
    ASnap.LengthClass := FEntries[Idx].LengthClass;
    ASnap.MaxWorkers := FEntries[Idx].MaxWorkers;
    if FEntries[Idx].Pool <> nil then
    begin
      StartedNow := FEntries[Idx].Pool.StartedWorkerCount;
      ASnap.Started := StartedNow;
      ASnap.Pending := FEntries[Idx].Pool.PendingCount;
      { Peak 单调：快照 max(历史峰值, 当前在用)，worker 只增不减故峰值不回落。 }
      NewStarted := StartedNow;
      if NewStarted > FEntries[Idx].PeakStarted then
        FEntries[Idx].PeakStarted := NewStarted;
      ASnap.Peak := Integer(FEntries[Idx].PeakStarted);
      { 线程池 HitRate：worker 复用恒成立，新起数相对任务数越小命中越高。
        任务数为 0 即 1.0（无任务无未命中）；否则 1 - 新起/任务，钳 [0,1]。 }
      if FEntries[Idx].Tasks <= 0 then
        ASnap.HitRate := 1.0
      else
      begin
        ASnap.HitRate := 1.0 - ASnap.Peak / FEntries[Idx].Tasks;
        if ASnap.HitRate < 0 then
          ASnap.HitRate := 0;
        if ASnap.HitRate > 1 then
          ASnap.HitRate := 1;
      end;
      ASnap.DrainLeft := FEntries[Idx].Pool.PendingCount;
    end;
  finally
    FMu.Release;
  end;
end;

function TPoolRegistry.PoolCount: Integer;
begin
  FMu.Acquire;
  try
    Result := Length(FEntries);
  finally
    FMu.Release;
  end;
end;

end.
