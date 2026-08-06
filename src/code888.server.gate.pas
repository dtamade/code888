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
 *}

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.sync,
  nextpas.core.sync.intf;

type
  TSessionGate = record
    Mut: INativeMutex;   { 保护 Next/Grant（无竞争快路径 ~100ns） }
    Cond: ICondVar;
    Next: Int64;         { 取号计数 }
    Grant: Int64;        { 放行计数 }
  end;
  PSessionGate = ^TSessionGate;

  { 每 session 排号门闩表：跨连接共享；条目懒建、生命周期内不删。
    数组追加只移动记录（含 gate 指针），gate 本体堆分配地址稳定。 }
  TSessionGateTable = class
  private
    type
      TItem = record
        Id: string;
        G: PSessionGate;
      end;
    var
      FItems: array of TItem;
      FLock: ISpinLock;  { 保护 items（短临界：查/建） }
    function FindOrCreate(const AId: string): PSessionGate;
  public
    constructor Create;
    procedure Acquire(const AId: string);
    procedure Release(const AId: string);
  end;

implementation

constructor TSessionGateTable.Create;
begin
  inherited Create;
  FLock := SpinLock;
end;

function TSessionGateTable.FindOrCreate(const AId: string): PSessionGate;
var
  I: Integer;
  N: Integer;
begin
  FLock.Acquire;
  try
    for I := 0 to High(FItems) do
      if FItems[I].Id = AId then
        Exit(FItems[I].G);
    New(Result);
    Result^.Mut := Mutex;
    Result^.Cond := CondVar;
    Result^.Next := 0;
    Result^.Grant := 0;
    N := Length(FItems);
    SetLength(FItems, N + 1);
    FItems[N].Id := AId;
    FItems[N].G := Result;
  finally
    FLock.Release;
  end;
end;

procedure TSessionGateTable.Acquire(const AId: string);
var
  G: PSessionGate;
  My: Int64;
begin
  G := FindOrCreate(AId);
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
end;

procedure TSessionGateTable.Release(const AId: string);
var
  G: PSessionGate;
begin
  G := FindOrCreate(AId);
  G^.Mut.Acquire;
  try
    Inc(G^.Grant);
    { 持锁内广播：等待者全部唤醒自查排号（编辑器连接量级，广播成本可忽略） }
    G^.Cond.Broadcast;
  finally
    G^.Mut.Release;
  end;
end;

end.
