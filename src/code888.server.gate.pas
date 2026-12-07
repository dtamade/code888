unit code888.server.gate;

{**
 * M12 S13: 每 session 排号门闩表。
 *
 * 跨连接共享：同 sessionId 的 create/turn 全局 FIFO 串行（排号制 ticket），
 * 跨 sessionId 完全并行。等待 = condvar 阻塞（零 CPU 空转）。
 *
 * 排号制：Acquire 取 My := Next++，等待 Grant >= My；Release 时 Grant++
 * 并 Broadcast。严格 FIFO、无队列结构、无 owner 状态；等待者全部唤醒自查
 * （编辑器连接量级，广播成本可忽略）。
 *
 * P2-4: 有序数组二分 map（Id 精确匹配，查找 O(log n) 零拷贝比较）+ 过期
 * 上限（默认关闭防误踢长服，上限 10000，1000 条目 Find p99 <1ms 目标）。
 * 淘汰仅删空闲（UseCount=0 且 Next=Grant）条目；在用条目宁可超上限不误踢。
 *}

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.sync,
  nextpas.core.sync.intf,
  nextpas.core.time;

const
  { T7 冻结（2026-10-04，目标 8）：值不动，只冻语义。
    10000 条目容 256 并发洪泛 + 余量；0 = 永不过期（超限宁超限不断
    correctness，见 server/CONTRACT.md T7 行）。改任一值即改多会话
    形状假设，先改 CONTRACT 再改值。 }
  GATE_DEFAULT_MAX_ENTRIES = 10000;
  GATE_DEFAULT_EXPIRE_MS: QWord = 0;
  GATE_PERF_ENTRIES = 1000;
  GATE_PERF_FIND_P99_MS = 1;

type
  { LR-50：关停期泵提交许可谓词的单源注册点。daemon 在段入口安装
    `PumpSubmitAllowed`，agent 只取指针装配 runtime——agent 不再 uses
    daemon，服务器 SCC 由 agent↔daemon↔http 收敛为 daemon→http→agent。
    nil = 永许（默认，行为与注入前一致）。 }
  TTurnAllowedProc = function: Boolean;

  TSessionGate = record    Mut: INativeMutex;   { 保护 Next/Grant（无竞争快路径 ~100ns） }
    Cond: ICondVar;
    Next: Int64;         { 取号计数 }
    Grant: Int64;        { 放行计数 }
    { L3/T6 门持有起点（Acquire 成功置 NowMs，Release 清零；Mut 守护）。
      持有超时只记数 + 强制放行，不改 FIFO 排号语义。 }
    HoldSinceMs: QWord;
  end;
  PSessionGate = ^TSessionGate;

  { L3/T3 跨端打断会合：daemon 段各连接 Server 共用门表，但运行中 turn 的
    归属 Rt 分属各连接实例——单连接 RequestCancel 到不了对端实例。
    运行方在 Acquire 后登记轻量取消过程（只调线程安全 RequestCancel，
    不碰门表，无重入）；取消方广播命中本 session 全部登记（含对端）。
    登记/注销与 turn 窗口同生共死（try..finally；异步路转交终态回调）；
    广播为快照锁外调用（被调过程须短平快，禁长 IO）。 }
  TGateCancelProc = procedure(AData: Pointer);
  IGateCancelTarget = interface
    procedure RequestCancel;
  end;
  TGateCancelHook = record
    Proc: TGateCancelProc;
    Data: Pointer;
    Target: IGateCancelTarget;
  end;

  { 每 session 排号门闩表：跨连接共享；条目懒建、有序保存、二分查找。
    淘汰仅删空闲条目（防误踢长服与在用悬垂）；gate 本体堆分配地址稳定。
    L3/T2+T3：排队取消与取消归因薄表（session 域，FLock 短临界；daemon
    段天然共享，收尾与门表同释，仿 approval 注册表；有界思想同 4096，
    本表随门条目懒建，不另设上限）。 }
  TSessionGateTable = class
  private
    type
      TItem = record
        Id: string;
        G: PSessionGate;
        LastMs: QWord;
        UseCount: Integer;
        { L3/T2：排队取消挂起（cancel 先置位，等待者 Acquire 后消费跳过）。 }
        QueuedCancel: Boolean;
        QueuedCancelBy: string;
        { L3/T3：取消归因（cancel 置位记 By；新 turn 起跑清零）。 }
        Cancelled: Boolean;
        CancelBy: string;
        { K4：取消代际计数（FLock 域单源；MarkCancelled 单 choke point Inc；
          ClearCancelled 只抹旗标不清 seq——pre-start 窗唯一存活信号）。 }
        CancelSeq: Int64;
        { L3/T3：跨端打断登记（运行中 turn 的取消过程；随 turn 窗口增删）。 }
        Hooks: array of TGateCancelHook;
      end;
      TItems = array of TItem;
    var
      FItems: TItems;
      FLock: ISpinLock;  { 保护 items/计数/时间戳（短临界：查/建/淘汰） }
      FMaxEntries: Integer;
      FExpireMs: QWord;
      { L3/T1：turn 延迟峰值（共享 max；wait=位×峰值，零 IO）。 }
      FTurnPeakMs: Int64;
      { L3/T6：持有超时强制放行计数 + 排队取消计数 + 回退计数（共享诊断数）。 }
      FForceReleases: Int64;
      FQueuedCancels: Int64;
      FReplayFallbacks: Int64;
      FBroadcasts: Int64;
    { 二分查找（须持 FLock）：命中 True，AIdx=下标；未命中 False，AIdx=插入位。 }
    function FindIndexLocked(const AId: string; out AIdx: Integer): Boolean;
    { 引用计数的 FindOrCreate：返回指针时对应条目 UseCount 已+1。 }
    function RefGate(const AId: string): PSessionGate;
    procedure UnrefGate(const AId: string);
    { 须持 FLock：过期空闲紧凑删除，原地 Dispose（无分配，异常安全）。 }
    procedure SweepExpiredUnderLock(ANow: QWord);
    { 须持 FLock：淘汰最久未用空闲一条；无可淘汰 False（宁超限不断 correctness）。 }
    function TryEvictOldestIdleUnderLock: Boolean;
  public
    constructor Create;
    destructor Destroy; override;
    procedure Acquire(const AId: string);
    procedure Release(const AId: string);
    { S1：取号并返回票号（与 Acquire 同语义：阻塞到轮到；调用方凭票
      ReleaseIfHead，避免强制放行后的迟到归还双增破坏 FIFO）。 }
    function AcquireTicket(const AId: string): Int64;
    { S1：非阻塞试入（state 快路径；席位空闲即占席返 True + 票号，
      调用方须 ReleaseIfHead；占席中即返 False，不等待不占席）。 }
    function TryEnter(const AId: string; out ATicket: Int64): Boolean;
    { S2：凭票归还（票号为当前队首 Grant 才推进 + 广播 + 返 True；
      缺席/迟到/重复归还即 no-op 返 False，不推进不记数）。 }
    function ReleaseIfHead(const AId: string; AMy: Int64): Boolean;
    { S2：巡检止血（持有超窗即先广播取消在飞、再强制放行，返 True；
      空闲/缺席/窗内即 False；超时 <=0 永不触发）。 }
    function PatrolSession(const AId: string; ATimeoutMs: Int64): Boolean;
    { L3 codeServer888 §6：在队深度读面（Next-Grant 钳零；条目缺席即 0）。
      调用方经本读数 + signals.QueuePosition 算排队位回显；本函数只读不阻塞。 }
    function QueueDepth(const AId: string): Int64;
    { L3/T6：门持有毫秒（持有中即 Now-HoldSince；空闲/缺席即 0；只读不阻塞）。 }
    function HoldMs(const AId: string): Int64;
    { L3/T6：持有超时强制放行（HoldMs > ATimeoutMs 即 Grant++ + 广播 + 记数，
      后到仍 FIFO；超时 <=0 即按永不超时；返回 True=本次强制放行）。 }
    function CheckAndForceRelease(const AId: string; ATimeoutMs: Int64): Boolean;
    function ForceReleaseCount: Int64;
    { L3/T1：turn 延迟峰值（共享 max；只读；0=尚无样本）。 }
    procedure RecordTurnLatency(AMs: Int64);
    function TurnPeakMs: Int64;
    { P3-bpui1：持有中读面（HoldSinceMs>0 即持有；只读不阻塞；
      HoldMs 同 tick 恒 0 歧义，本函数零歧义）。 }
    function IsHeld(const AId: string): Boolean;
    { L3/T2：排队取消（cancel 置位，等待者消费跳过；Depth=0 时调用方不置位）。
      Request 返回 True=已挂起；Consume 返回 True=本次消费到挂起并清零。 }
    function RequestQueuedCancel(const AId, ABy: string): Boolean;
    function ConsumeQueuedCancel(const AId: string): Boolean;
    function QueuedCancelPending(const AId: string): Boolean;
    function QueuedCancelCount: Int64;
    { L3/T3：取消归因（Mark 置位记 By；新 turn 起跑由调用方 Clear；读出 By）。 }
    procedure MarkCancelled(const AId, ABy: string);
    function IsCancelled(const AId: string; out ABy: string): Boolean;
    procedure ClearCancelled(const AId: string);
    { K4：取消代际读（FLock 短临界；缺席=0 不建条目；ClearCancelled 不清）。 }
    function CancelSeq(const AId: string): Int64;
    { L3/T3：跨端打断（运行方登记/注销，取消方广播；返回命中登记数）。 }
    procedure RegisterCancel(const AId: string; AProc: TGateCancelProc;
      AData: Pointer);
    procedure UnregisterCancel(const AId: string; AProc: TGateCancelProc;
      AData: Pointer);
    { 强登记与旧 (Proc,Data) 登记并存；按接口身份去重。广播锁内捕获强引用，
      锁外调用/释放；注销不撤回已捕获的广播，目标保活到该快照完成。 }
    procedure RegisterCancelTarget(const AId: string;
      const ATarget: IGateCancelTarget);
    procedure UnregisterCancelTarget(const AId: string;
      const ATarget: IGateCancelTarget);
    function BroadcastCancel(const AId: string): Integer;
    function BroadcastCount: Int64;
    { L3/T5：回退计数（非 rm id 回退重跑记数；调用方 fail-open 不吞请求）。 }
    procedure RecordReplayFallback;
    function ReplayFallbackCount: Int64;
    { L3/T6：kill 重建由调用方释放整表重建（释门表 + 丢内存 → 同 home 重建），
      单会话复位无生产调用方，不保留死码；真相重载由调用方 WAL 回放）。 }
    procedure SetLimits(AMaxEntries: Integer; AExpireMs: QWord);
    function EntryCount: Integer;
    function Contains(const AId: string): Boolean;
    function SweepExpired: Integer;
    function GetMaxEntries: Integer;
    function GetExpireMs: QWord;
  end;

{ LR-50：关停期泵提交许可谓词注册（进程级单值；daemon 段入口安装、
  收尾清除；agent 装配时读取）。nil = 永许。 }
procedure SetTurnAllowedProc(AProc: TTurnAllowedProc);
function TurnAllowedProc: TTurnAllowedProc;

implementation

var
  GTurnAllowedProc: TTurnAllowedProc = nil;

procedure SetTurnAllowedProc(AProc: TTurnAllowedProc);
begin
  GTurnAllowedProc := AProc;
end;

function TurnAllowedProc: TTurnAllowedProc;
begin
  Result := GTurnAllowedProc;
end;

constructor TSessionGateTable.Create;
begin
  inherited Create;
  FLock := SpinLock;
  FMaxEntries := GATE_DEFAULT_MAX_ENTRIES;
  FExpireMs := GATE_DEFAULT_EXPIRE_MS;
end;

destructor TSessionGateTable.Destroy;
var
  I: Integer;
  Retired: TItems;
begin
  if FLock <> nil then
    FLock.Acquire;
  try
    { 整表移交锁外释放；Target 最后一次 Release 可执行用户析构并重入门表。 }
    Retired := FItems;
    FItems := nil;
  finally
    if FLock <> nil then
      FLock.Release;
  end;
  for I := 0 to High(Retired) do
    if Retired[I].G <> nil then
      Dispose(Retired[I].G);
  Retired := nil;
  FLock := nil;
  inherited Destroy;
end;

function TSessionGateTable.FindIndexLocked(const AId: string; out AIdx: Integer): Boolean;
var
  Lo, Hi, Mid: Integer;
begin
  Lo := 0;
  Hi := Length(FItems) - 1;
  while Lo <= Hi do
  begin
    Mid := Lo + (Hi - Lo) div 2;
    if FItems[Mid].Id = AId then
    begin
      AIdx := Mid;
      Exit(True);
    end
    else if FItems[Mid].Id < AId then
      Lo := Mid + 1
    else
      Hi := Mid - 1;
  end;
  AIdx := Lo;
  Result := False;
end;

procedure TSessionGateTable.SweepExpiredUnderLock(ANow: QWord);
var
  I, J: Integer;
  Drop: Boolean;
begin
  if FExpireMs = 0 then
    Exit;
  if Length(FItems) = 0 then
    Exit;
  J := 0;
  for I := 0 to High(FItems) do
  begin
    Drop := (FItems[I].UseCount = 0) and (FItems[I].G <> nil) and
      (Length(FItems[I].Hooks) = 0) and
      (FItems[I].G^.Next = FItems[I].G^.Grant) and
      (ANow - FItems[I].LastMs >= FExpireMs);
    if Drop then
    begin
      Dispose(FItems[I].G);
      FItems[I].G := nil;
      FItems[I].Id := '';
    end
    else
    begin
      if J <> I then
        FItems[J] := FItems[I];
      Inc(J);
    end;
  end;
  SetLength(FItems, J);
end;

function TSessionGateTable.TryEvictOldestIdleUnderLock: Boolean;
var
  I, Victim: Integer;
  Oldest: QWord;
  First: Boolean;
  VG: PSessionGate;
begin
  Victim := -1;
  Oldest := 0;
  First := True;
  for I := 0 to High(FItems) do
  begin
    if FItems[I].UseCount <> 0 then
      Continue;
    { 已登记窗口仍在使用此会合点；不能淘汰或在锁内释放其用户目标。 }
    if Length(FItems[I].Hooks) <> 0 then
      Continue;
    if FItems[I].G = nil then
      Continue;
    if FItems[I].G^.Next <> FItems[I].G^.Grant then
      Continue;
    if First or (FItems[I].LastMs < Oldest) then
    begin
      Oldest := FItems[I].LastMs;
      Victim := I;
      First := False;
    end;
  end;
  if Victim < 0 then
    Exit(False);
  VG := FItems[Victim].G;
  for I := Victim to High(FItems) - 1 do
    FItems[I] := FItems[I + 1];
  SetLength(FItems, Length(FItems) - 1);
  if VG <> nil then
    Dispose(VG);
  Result := True;
end;

function TSessionGateTable.RefGate(const AId: string): PSessionGate;
var
  Idx, InsertPos, I, N: Integer;
  NowMs: QWord;
  NewGate, Extra: PSessionGate;
begin
  NowMs := QWord(GetTickCount64);
  FLock.Acquire;
  try
    if FindIndexLocked(AId, Idx) then
    begin
      Inc(FItems[Idx].UseCount);
      FItems[Idx].LastMs := NowMs;
      Result := FItems[Idx].G;
      Exit;
    end;
  finally
    FLock.Release;
  end;
  New(NewGate);
  try
    NewGate^.Mut := Mutex;
    NewGate^.Cond := CondVar;
    NewGate^.Next := 0;
    NewGate^.Grant := 0;
    NewGate^.HoldSinceMs := 0;
  except
    Dispose(NewGate);
    raise;
  end;
  Extra := nil;
  try
    FLock.Acquire;
    try
      if FindIndexLocked(AId, Idx) then
      begin
        Extra := NewGate;
        NewGate := nil;
        Inc(FItems[Idx].UseCount);
        FItems[Idx].LastMs := NowMs;
        Result := FItems[Idx].G;
      end
      else
      begin
        SweepExpiredUnderLock(NowMs);
        if Length(FItems) >= FMaxEntries then
          TryEvictOldestIdleUnderLock;
        if FindIndexLocked(AId, InsertPos) then
        begin
          Extra := NewGate;
          NewGate := nil;
          Inc(FItems[InsertPos].UseCount);
          FItems[InsertPos].LastMs := NowMs;
          Result := FItems[InsertPos].G;
        end
        else
        begin
          N := Length(FItems);
          SetLength(FItems, N + 1);
          for I := N - 1 downto InsertPos do
            FItems[I + 1] := FItems[I];
          FItems[InsertPos].Id := AId;
          FItems[InsertPos].G := NewGate;
          FItems[InsertPos].LastMs := NowMs;
          FItems[InsertPos].UseCount := 1;
          FItems[InsertPos].QueuedCancel := False;
          FItems[InsertPos].QueuedCancelBy := '';
          FItems[InsertPos].Cancelled := False;
          FItems[InsertPos].CancelBy := '';
          FItems[InsertPos].Hooks := nil;
          Result := NewGate;
          NewGate := nil;
        end;
      end;
    finally
      FLock.Release;
    end;
  except
    if NewGate <> nil then
    begin
      Dispose(NewGate);
      NewGate := nil;
    end;
    raise;
  end;
  if Extra <> nil then
    Dispose(Extra);
  if NewGate <> nil then
  begin
    Dispose(NewGate);
    NewGate := nil;
  end;
end;

procedure TSessionGateTable.UnrefGate(const AId: string);
var
  Idx: Integer;
  NowMs: QWord;
begin
  NowMs := QWord(GetTickCount64);
  FLock.Acquire;
  try
    if FindIndexLocked(AId, Idx) then
    begin
      if FItems[Idx].UseCount > 0 then
        Dec(FItems[Idx].UseCount);
      FItems[Idx].LastMs := NowMs;
    end;
  finally
    FLock.Release;
  end;
end;

procedure TSessionGateTable.Acquire(const AId: string);
begin
  AcquireTicket(AId);
end;

function TSessionGateTable.AcquireTicket(const AId: string): Int64;
var
  G: PSessionGate;
begin
  Result := 0;
  G := RefGate(AId);
  try
    G^.Mut.Acquire;
    try
      Result := G^.Next;
      Inc(G^.Next);
      { 排号等待：Grant >= 票号即轮到（严格 FIFO）。
        无竞争快路径：Next/Grant 相等 → 不进内核直接通过（~100ns）。 }
      while G^.Grant < Result do
        G^.Cond.Wait(G^.Mut);
      { L3/T6：持有起点（凭票归还/巡检清零；超时只记数 + 强制放行）。 }
      G^.HoldSinceMs := QWord(GetTickCount64);
    finally
      G^.Mut.Release;
    end;
  finally
    UnrefGate(AId);
  end;
end;

{ S1：state 快路径试入（席位空闲即占席；占席中/互斥瞬忙即 miss）。 }
function TSessionGateTable.TryEnter(const AId: string; out ATicket: Int64): Boolean;
var
  G: PSessionGate;
begin
  Result := False;
  ATicket := -1;
  if AId = '' then
    Exit;
  G := RefGate(AId);
  try
    { 互斥只做瞬时计数区：被占即 miss，走调用方 stale 路，绝不在此阻塞
      （Acquire 正持 Mut 跨 Cond.Wait，阻塞等会把快路径拖成慢路径）。 }
    if not G^.Mut.TryAcquire then
      Exit;
    try
      if G^.Grant = G^.Next then
      begin
        ATicket := G^.Next;
        Inc(G^.Next);
        G^.HoldSinceMs := QWord(GetTickCount64);
        Result := True;
      end;
    finally
      G^.Mut.Release;
    end;
  finally
    UnrefGate(AId);
  end;
end;

{ S2：凭票归还（队首票才推进；迟到/重复即 no-op）。 }
function TSessionGateTable.ReleaseIfHead(const AId: string; AMy: Int64): Boolean;
var
  Idx: Integer;
  G: PSessionGate;
  Has: Boolean;
begin
  Result := False;
  if (AId = '') or (AMy < 0) then
    Exit;
  { 缺席即无席可归：不建条目，避免幽灵推进污染 Grant<=Next 不变量
    （新条目 Grant=0 恰与首票 AMy=0 相等，会误推进一次）。 }
  FLock.Acquire;
  try
    Has := FindIndexLocked(AId, Idx);
  finally
    FLock.Release;
  end;
  if not Has then
    Exit;
  G := RefGate(AId);
  try
    G^.Mut.Acquire;
    try
      if G^.Grant = AMy then
      begin
        Inc(G^.Grant);
        G^.HoldSinceMs := 0;
        { 持锁内广播：等待者全部唤醒自查排号（编辑器连接量级，广播成本可忽略） }
        G^.Cond.Broadcast;
        Result := True;
      end;
    finally
      G^.Mut.Release;
    end;
  finally
    UnrefGate(AId);
  end;
end;

{ S2：巡检止血（超窗即先取消在飞再强制放行）。 }
function TSessionGateTable.PatrolSession(const AId: string; ATimeoutMs: Int64): Boolean;
var
  Idx: Integer;
  G: PSessionGate;
  Since, NowMs: QWord;
  Has, Stale: Boolean;
begin
  Result := False;
  if (AId = '') or (ATimeoutMs <= 0) then
    Exit;
  FLock.Acquire;
  try
    Has := FindIndexLocked(AId, Idx);
  finally
    FLock.Release;
  end;
  if not Has then
    Exit;
  G := RefGate(AId);
  try
    G^.Mut.Acquire;
    try
      Since := G^.HoldSinceMs;
      NowMs := QWord(GetTickCount64);
      Stale := (Since <> 0) and (NowMs >= Since) and
        (Int64(NowMs - Since) > ATimeoutMs);
    finally
      G^.Mut.Release;
    end;
  finally
    UnrefGate(AId);
  end;
  if not Stale then
    Exit;
  { 先取消在飞（协作式；卡死机器收不到则其晚到凭票归还由队首守卫吞掉），
    再强制放行（记数，后到仍 FIFO）。锁外调用，不持任何门锁。 }
  BroadcastCancel(AId);
  Result := CheckAndForceRelease(AId, ATimeoutMs);
end;

procedure TSessionGateTable.Release(const AId: string);
var
  G: PSessionGate;
begin
  G := RefGate(AId);
  try
    G^.Mut.Acquire;
    try
      Inc(G^.Grant);
      G^.HoldSinceMs := 0;
      { 持锁内广播：等待者全部唤醒自查排号（编辑器连接量级，广播成本可忽略） }
      G^.Cond.Broadcast;
    finally
      G^.Mut.Release;
    end;
  finally
    UnrefGate(AId);
  end;
end;

{ L3 codeServer888 §6：在队深度读面（见接口注记）。 }
function TSessionGateTable.QueueDepth(const AId: string): Int64;
var
  Idx: Integer;
  G: PSessionGate;
begin
  Result := 0;
  FLock.Acquire;
  try
    if not FindIndexLocked(AId, Idx) then
      Exit;
    G := FItems[Idx].G;
    if G <> nil then
    begin
      Inc(FItems[Idx].UseCount);
      FItems[Idx].LastMs := QWord(GetTickCount64);
    end;
  finally
    FLock.Release;
  end;
  if G = nil then
    Exit;
  try
    G^.Mut.Acquire;
    try
      Result := G^.Next - G^.Grant;
      if Result < 0 then
        Result := 0;
    finally
      G^.Mut.Release;
    end;
  finally
    UnrefGate(AId);
  end;
end;

{ L3/T6：门持有毫秒（只读不阻塞；空闲/缺席即 0）。 }
function TSessionGateTable.HoldMs(const AId: string): Int64;
var
  Idx: Integer;
  G: PSessionGate;
  Since, NowMs: QWord;
begin
  Result := 0;
  FLock.Acquire;
  try
    if not FindIndexLocked(AId, Idx) then
      Exit;
    G := FItems[Idx].G;
    if G <> nil then
    begin
      Inc(FItems[Idx].UseCount);
      FItems[Idx].LastMs := QWord(GetTickCount64);
    end;
  finally
    FLock.Release;
  end;
  if G = nil then
    Exit;
  try
    G^.Mut.Acquire;
    try
      Since := G^.HoldSinceMs;
      if Since <> 0 then
      begin
        NowMs := QWord(GetTickCount64);
        if NowMs >= Since then
          Result := Int64(NowMs - Since)
        else
          Result := 0;
      end;
    finally
      G^.Mut.Release;
    end;
  finally
    UnrefGate(AId);
  end;
end;

{ P3-bpui1：持有中读面（HoldMs 同 tick 歧义的精确替代）。 }
function TSessionGateTable.IsHeld(const AId: string): Boolean;
var
  Idx: Integer;
  G: PSessionGate;
begin
  Result := False;
  if AId = '' then
    Exit;
  FLock.Acquire;
  try
    if not FindIndexLocked(AId, Idx) then
      Exit;
    G := FItems[Idx].G;
    if G <> nil then
    begin
      Inc(FItems[Idx].UseCount);
      FItems[Idx].LastMs := QWord(GetTickCount64);
    end;
  finally
    FLock.Release;
  end;
  if G = nil then
    Exit;
  try
    G^.Mut.Acquire;
    try
      Result := G^.HoldSinceMs <> 0;
    finally
      G^.Mut.Release;
    end;
  finally
    UnrefGate(AId);
  end;
end;

{ L3/T6：持有超时强制放行（后到仍 FIFO；只记数，不改排号语义）。 }
function TSessionGateTable.CheckAndForceRelease(const AId: string;
  ATimeoutMs: Int64): Boolean;
var
  Idx: Integer;
  G: PSessionGate;
  Since, NowMs: QWord;
  TimedOut: Boolean;
begin
  Result := False;
  if ATimeoutMs <= 0 then
    Exit;
  FLock.Acquire;
  try
    if not FindIndexLocked(AId, Idx) then
      Exit;
    G := FItems[Idx].G;
    if G <> nil then
    begin
      Inc(FItems[Idx].UseCount);
      FItems[Idx].LastMs := QWord(GetTickCount64);
    end;
  finally
    FLock.Release;
  end;
  if G = nil then
    Exit;
  try
    TimedOut := False;
    G^.Mut.Acquire;
    try
      Since := G^.HoldSinceMs;
      NowMs := QWord(GetTickCount64);
      if (Since <> 0) and (NowMs >= Since) and
        (Int64(NowMs - Since) > ATimeoutMs) then
      begin
        Inc(G^.Grant);
        G^.HoldSinceMs := 0;
        G^.Cond.Broadcast;
        TimedOut := True;
      end;
    finally
      G^.Mut.Release;
    end;
  finally
    UnrefGate(AId);
  end;
  if TimedOut then
  begin
    FLock.Acquire;
    try
      Inc(FForceReleases);
    finally
      FLock.Release;
    end;
    Result := True;
  end;
end;

function TSessionGateTable.ForceReleaseCount: Int64;
begin
  FLock.Acquire;
  try
    Result := FForceReleases;
  finally
    FLock.Release;
  end;
end;

{ L3/T1：turn 延迟峰值（共享 max）。 }
procedure TSessionGateTable.RecordTurnLatency(AMs: Int64);
begin
  if AMs < 0 then
    Exit;
  FLock.Acquire;
  try
    if AMs > FTurnPeakMs then
      FTurnPeakMs := AMs;
  finally
    FLock.Release;
  end;
end;

function TSessionGateTable.TurnPeakMs: Int64;
begin
  FLock.Acquire;
  try
    Result := FTurnPeakMs;
  finally
    FLock.Release;
  end;
end;

{ L3/T2：排队取消（仅 Depth>1 即确有等待者时挂起；holder-only 不挂，
  在飞打断已覆盖，避免下一 turn 误食 stale 挂起）。 }
function TSessionGateTable.RequestQueuedCancel(const AId, ABy: string): Boolean;
var
  Idx: Integer;
  G: PSessionGate;
  Depth: Int64;
begin
  Result := False;
  if AId = '' then
    Exit;
  FLock.Acquire;
  try
    if not FindIndexLocked(AId, Idx) then
      Exit;
    G := FItems[Idx].G;
    if G <> nil then
    begin
      Inc(FItems[Idx].UseCount);
      FItems[Idx].LastMs := QWord(GetTickCount64);
    end;
  finally
    FLock.Release;
  end;
  if G = nil then
    Exit;
  try
    G^.Mut.Acquire;
    try
      Depth := G^.Next - G^.Grant;
    finally
      G^.Mut.Release;
    end;
  finally
    UnrefGate(AId);
  end;
  if Depth <= 1 then
    Exit;
  FLock.Acquire;
  try
    if FindIndexLocked(AId, Idx) then
    begin
      FItems[Idx].QueuedCancel := True;
      FItems[Idx].QueuedCancelBy := ABy;
      Inc(FQueuedCancels);
      FItems[Idx].LastMs := QWord(GetTickCount64);
      Result := True;
    end;
  finally
    FLock.Release;
  end;
end;

function TSessionGateTable.ConsumeQueuedCancel(const AId: string): Boolean;
var
  Idx: Integer;
begin
  Result := False;
  if AId = '' then
    Exit;
  FLock.Acquire;
  try
    if FindIndexLocked(AId, Idx) then
      if FItems[Idx].QueuedCancel then
      begin
        FItems[Idx].QueuedCancel := False;
        FItems[Idx].QueuedCancelBy := '';
        Result := True;
      end;
  finally
    FLock.Release;
  end;
end;

function TSessionGateTable.QueuedCancelPending(const AId: string): Boolean;
var
  Idx: Integer;
begin
  Result := False;
  if AId = '' then
    Exit;
  FLock.Acquire;
  try
    if FindIndexLocked(AId, Idx) then
      Result := FItems[Idx].QueuedCancel;
  finally
    FLock.Release;
  end;
end;

function TSessionGateTable.QueuedCancelCount: Int64;
begin
  FLock.Acquire;
  try
    Result := FQueuedCancels;
  finally
    FLock.Release;
  end;
end;

{ L3/T3：取消归因。 }
procedure TSessionGateTable.MarkCancelled(const AId, ABy: string);
var
  Idx: Integer;
begin
  if AId = '' then
    Exit;
  FLock.Acquire;
  try
    if FindIndexLocked(AId, Idx) then
    begin
      FItems[Idx].Cancelled := True;
      FItems[Idx].CancelBy := ABy;
      Inc(FItems[Idx].CancelSeq);
      FItems[Idx].LastMs := QWord(GetTickCount64);
    end;
  finally
    FLock.Release;
  end;
end;

function TSessionGateTable.IsCancelled(const AId: string;
  out ABy: string): Boolean;
var
  Idx: Integer;
begin
  Result := False;
  ABy := '';
  if AId = '' then
    Exit;
  FLock.Acquire;
  try
    if FindIndexLocked(AId, Idx) then
      if FItems[Idx].Cancelled then
      begin
        Result := True;
        ABy := FItems[Idx].CancelBy;
      end;
  finally
    FLock.Release;
  end;
end;

function TSessionGateTable.CancelSeq(const AId: string): Int64;
var
  Idx: Integer;
begin
  Result := 0;
  if AId = '' then
    Exit;
  FLock.Acquire;
  try
    if FindIndexLocked(AId, Idx) then
      Result := FItems[Idx].CancelSeq;
  finally
    FLock.Release;
  end;
end;

procedure TSessionGateTable.ClearCancelled(const AId: string);
var
  Idx: Integer;
begin
  if AId = '' then
    Exit;
  FLock.Acquire;
  try
    if FindIndexLocked(AId, Idx) then
    begin
      FItems[Idx].Cancelled := False;
      FItems[Idx].CancelBy := '';
    end;
  finally
    FLock.Release;
  end;
end;

{ L3/T3：跨端打断登记/注销/广播（快照锁外调用；同一 (Proc,Data) 重复登记
  只留一份，注销按身份精确摘除；
  AData=nil 亦为合法身份（测试直驱），不跳过）。 }
procedure TSessionGateTable.RegisterCancel(const AId: string;
  AProc: TGateCancelProc; AData: Pointer);
var
  Idx, I: Integer;
begin
  if (AId = '') or (not Assigned(AProc)) then
    Exit;
  FLock.Acquire;
  try
    { 未命中条目即按缺席处理（nil 条目不自动建：登记只发生在 Acquire 后的
      turn 窗口或测试直驱；缺席=尚无门席，广播恒 0）。 }
    if not FindIndexLocked(AId, Idx) then
      Exit;
    begin
      for I := 0 to High(FItems[Idx].Hooks) do
        if (FItems[Idx].Hooks[I].Proc = AProc) and
          (FItems[Idx].Hooks[I].Data = AData) then
          Exit;
      if FItems[Idx].G = nil then
        Exit;
      SetLength(FItems[Idx].Hooks, Length(FItems[Idx].Hooks) + 1);
      FItems[Idx].Hooks[High(FItems[Idx].Hooks)].Proc := AProc;
      FItems[Idx].Hooks[High(FItems[Idx].Hooks)].Data := AData;
      FItems[Idx].Hooks[High(FItems[Idx].Hooks)].Target := nil;
      FItems[Idx].LastMs := QWord(GetTickCount64);
    end;
  finally
    FLock.Release;
  end;
end;

procedure TSessionGateTable.UnregisterCancel(const AId: string;
  AProc: TGateCancelProc; AData: Pointer);
var
  Idx, I, J: Integer;
begin
  if (AId = '') or (not Assigned(AProc)) then
    Exit;
  FLock.Acquire;
  try
    if FindIndexLocked(AId, Idx) then
    begin
      J := 0;
      for I := 0 to High(FItems[Idx].Hooks) do
        if (FItems[Idx].Hooks[I].Proc = AProc) and
          (FItems[Idx].Hooks[I].Data = AData) then
          Continue
        else
        begin
          if J <> I then
            FItems[Idx].Hooks[J] := FItems[Idx].Hooks[I];
          Inc(J);
        end;
      SetLength(FItems[Idx].Hooks, J);
    end;
  finally
    FLock.Release;
  end;
end;

procedure TSessionGateTable.RegisterCancelTarget(const AId: string;
  const ATarget: IGateCancelTarget);
var
  Idx, I, N: Integer;
begin
  if (AId = '') or (ATarget = nil) then
    Exit;
  FLock.Acquire;
  try
    if not FindIndexLocked(AId, Idx) then
      Exit;
    if FItems[Idx].G = nil then
      Exit;
    for I := 0 to High(FItems[Idx].Hooks) do
      if FItems[Idx].Hooks[I].Target = ATarget then
        Exit;
    N := Length(FItems[Idx].Hooks);
    SetLength(FItems[Idx].Hooks, N + 1);
    FItems[Idx].Hooks[N].Proc := nil;
    FItems[Idx].Hooks[N].Data := nil;
    FItems[Idx].Hooks[N].Target := ATarget;
    FItems[Idx].LastMs := QWord(GetTickCount64);
  finally
    FLock.Release;
  end;
end;

procedure TSessionGateTable.UnregisterCancelTarget(const AId: string;
  const ATarget: IGateCancelTarget);
var
  Idx, I, J: Integer;
  Retired: IGateCancelTarget;
begin
  if (AId = '') or (ATarget = nil) then
    Exit;
  Retired := nil;
  FLock.Acquire;
  try
    if not FindIndexLocked(AId, Idx) then
      Exit;
    for I := 0 to High(FItems[Idx].Hooks) do
      if FItems[Idx].Hooks[I].Target = ATarget then
      begin
        { 压缩会覆盖被删槽、缩短会 Finalize 尾槽；先保活被删目标，
          防止最后一次 Release 在 FLock 内执行用户析构。幸存槽均有前移副本。 }
        Retired := FItems[Idx].Hooks[I].Target;
        for J := I to High(FItems[Idx].Hooks) - 1 do
          FItems[Idx].Hooks[J] := FItems[Idx].Hooks[J + 1];
        SetLength(FItems[Idx].Hooks, Length(FItems[Idx].Hooks) - 1);
        Break;
      end;
  finally
    FLock.Release;
  end;
  if Retired <> nil then
    Retired := nil;
end;

function TSessionGateTable.BroadcastCancel(const AId: string): Integer;
var
  Idx, I: Integer;
  Snap: array of TGateCancelHook;
begin
  Result := 0;
  if AId = '' then
    Exit;
  FLock.Acquire;
  try
    if FindIndexLocked(AId, Idx) then
    begin
      SetLength(Snap, Length(FItems[Idx].Hooks));
      for I := 0 to High(FItems[Idx].Hooks) do
        Snap[I] := FItems[Idx].Hooks[I];
    end
    else
      SetLength(Snap, 0);
    { 空快照即空广播：无登记不记数（记数=命中会合的证据，不是调用次数）。 }
    if Length(Snap) > 0 then
      Inc(FBroadcasts);
  finally
    FLock.Release;
  end;
  for I := 0 to High(Snap) do
    try
      if Snap[I].Target <> nil then
      begin
        Snap[I].Target.RequestCancel;
        Inc(Result);
      end
      else if Assigned(Snap[I].Proc) then
      begin
        Snap[I].Proc(Snap[I].Data);
        Inc(Result);
      end;
    except
      { 登记过程只做 RequestCancel（不抛）；防御性吞掉单个坏登记，
        不连累其余对端（编辑器量级，记数不增）。 }
    end;
end;

function TSessionGateTable.BroadcastCount: Int64;
begin
  FLock.Acquire;
  try
    Result := FBroadcasts;
  finally
    FLock.Release;
  end;
end;

{ L3/T5：回退计数。 }
procedure TSessionGateTable.RecordReplayFallback;
begin
  FLock.Acquire;
  try
    Inc(FReplayFallbacks);
  finally
    FLock.Release;
  end;
end;

function TSessionGateTable.ReplayFallbackCount: Int64;
begin
  FLock.Acquire;
  try
    Result := FReplayFallbacks;
  finally
    FLock.Release;
  end;
end;

{ L3/T6：kill 重建复位（真相重载由调用方 WAL 回放；门席位重建代替恢复）。 }
procedure TSessionGateTable.SetLimits(AMaxEntries: Integer; AExpireMs: QWord);
var
  NowMs: QWord;
begin
  if AMaxEntries <= 0 then
    AMaxEntries := GATE_DEFAULT_MAX_ENTRIES;
  if AMaxEntries > 1000000 then
    AMaxEntries := 1000000;
  NowMs := QWord(GetTickCount64);
  FLock.Acquire;
  try
    FMaxEntries := AMaxEntries;
    FExpireMs := AExpireMs;
    SweepExpiredUnderLock(NowMs);
    while Length(FItems) > FMaxEntries do
      if not TryEvictOldestIdleUnderLock then
        Break;
  finally
    FLock.Release;
  end;
end;

function TSessionGateTable.EntryCount: Integer;
begin
  FLock.Acquire;
  try
    Result := Length(FItems);
  finally
    FLock.Release;
  end;
end;

function TSessionGateTable.Contains(const AId: string): Boolean;
var
  Idx: Integer;
begin
  FLock.Acquire;
  try
    Result := FindIndexLocked(AId, Idx);
  finally
    FLock.Release;
  end;
end;

function TSessionGateTable.SweepExpired: Integer;
var
  Before: Integer;
  NowMs: QWord;
begin
  NowMs := QWord(GetTickCount64);
  FLock.Acquire;
  try
    Before := Length(FItems);
    SweepExpiredUnderLock(NowMs);
    Result := Before - Length(FItems);
  finally
    FLock.Release;
  end;
end;

function TSessionGateTable.GetMaxEntries: Integer;
begin
  FLock.Acquire;
  try
    Result := FMaxEntries;
  finally
    FLock.Release;
  end;
end;

function TSessionGateTable.GetExpireMs: QWord;
begin
  FLock.Acquire;
  try
    Result := FExpireMs;
  finally
    FLock.Release;
  end;
end;

end.
