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
  TSessionGate = record
    Mut: INativeMutex;   { 保护 Next/Grant（无竞争快路径 ~100ns） }
    Cond: ICondVar;
    Next: Int64;         { 取号计数 }
    Grant: Int64;        { 放行计数 }
  end;
  PSessionGate = ^TSessionGate;

  { 每 session 排号门闩表：跨连接共享；条目懒建、有序保存、二分查找。
    淘汰仅删空闲条目（防误踢长服与在用悬垂）；gate 本体堆分配地址稳定。 }
  TSessionGateTable = class
  private
    type
      TItem = record
        Id: string;
        G: PSessionGate;
        LastMs: QWord;
        UseCount: Integer;
      end;
    var
      FItems: array of TItem;
      FLock: ISpinLock;  { 保护 items/计数/时间戳（短临界：查/建/淘汰） }
      FMaxEntries: Integer;
      FExpireMs: QWord;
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
    { L3 codeServer888 §6：在队深度读面（Next-Grant 钳零；条目缺席即 0）。
      调用方经本读数 + signals.QueuePosition 算排队位回显；本函数只读不阻塞。 }
    function QueueDepth(const AId: string): Int64;
    procedure SetLimits(AMaxEntries: Integer; AExpireMs: QWord);
    function EntryCount: Integer;
    function Contains(const AId: string): Boolean;
    function SweepExpired: Integer;
    function GetMaxEntries: Integer;
    function GetExpireMs: QWord;
  end;

implementation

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
begin
  if FLock <> nil then
    FLock.Acquire;
  try
    for I := 0 to High(FItems) do
      if FItems[I].G <> nil then
        Dispose(FItems[I].G);
    SetLength(FItems, 0);
  finally
    if FLock <> nil then
      FLock.Release;
  end;
  FItems := nil;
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
var
  G: PSessionGate;
  My: Int64;
begin
  G := RefGate(AId);
  try
    G^.Mut.Acquire;
    try
      My := G^.Next;
      Inc(G^.Next);
      { 排号等待：Grant >= My 即轮到（严格 FIFO）。
        无竞争快路径：Next/Grant 相等 → 不进内核直接通过（~100ns）。 }
      while G^.Grant < My do
        G^.Cond.Wait(G^.Mut);
    finally
      G^.Mut.Release;
    end;
  finally
    UnrefGate(AId);
  end;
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
