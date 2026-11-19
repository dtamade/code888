{ M12 S14: 连接写队列——复用 core IChannel 做每连接出站帧 FIFO。
  读写分离：异步 turn / 事件（池任务线程）TryEnqueue → 独立 writer 线程 RecvFrame 写 socket。
  IChannel 运载 Pointer 不拥有负载——PFrame 堆分配 record（内嵌 AnsiString 引用计数），
  消费端 Dispose 释放。 }
unit code888.server.conn;

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.sync,
  nextpas.core.sync.base;

type
  { 出站帧（堆分配；内嵌 string 引用计数，跨线程传递安全） }
  PFrame = ^TFrame;
  TFrame = record
    Bytes: string;
    IsReply: Boolean;
  end;

  IConnSink = interface
    function TryEnqueue(const AFrame: string): Boolean;
    { Explicit RPC reply classification; preserves the same bounded FIFO. }
    function TryEnqueueReply(const AFrame: string): Boolean;
    function RecvFrame(out AFrame: string): Boolean;
    function RecvFrameTimeout(out AFrame: string; const ATimeoutNs: Int64): Boolean;
    procedure Close;
    function IsClosed: Boolean;
    { F10：普通数据额度或物理队列是否已满（慢连接判定）。启用保留槽时
      IsFull=True 不代表 reply 一定不能入队；reply 使用显式入口。 }
    function IsFull: Boolean;
    { C11：队列余量字节（摘除孤儿记账用；实现见 TConnSink.PendingBytes）。 }
    function PendingBytes: Int64;
  end;

  { 每连接出站队列：任意线程 TryEnqueue → 单 writer 线程 RecvFrame。
    复用 core IChannel（有界环形缓冲 + mutex + condvar）。
    C11：TryEnqueue 侧字节记账（Enqueued/DropClosed）收在本单元——调用点
    全调这里，单点计数覆盖现在与未来；泵侧 Flushed 由泵（daemon 侧
    ReactorPumpConn/RunConnWriter，唯一真实送达点 TryWrite/Write 成功）
    经 OutStatFlushed 回记。记账只数出站 Sink：入站 Inbox（DrainNew）建时
    显式关掉（ACountDelivery=False），不污染送达口径。 }
  TConnSink = class(TInterfacedObject, IConnSink)
  private
    FCh: IChannel;
    FCountDelivery: Boolean;
    { H-A：队列余量字节累加（TryEnqueue +Len，出队 -Len；IChannel 只给帧数，
      字节需自记。供摘除孤儿记账）。生产者在池任务线程、消费在 writer/pump
      线程——Inc/Dec/读经 FMu 同锁；通道锁不覆盖本字段（C11 旧注记已正）。
      构造期建锁，无首用竞态。 }
    FPendingBytes: Int64;
    FMu: INativeMutex;
    FReserveReplySlot: Boolean;
    FNormalLimit, FNormalQueued: SizeInt;
    function EnqueueFrame(const AFrame: string; AIsReply: Boolean): Boolean;
    procedure TakeFrame(APointer: Pointer; out AFrame: string);
  public
    { Reservation is opt-in. Total capacity stays ACapacity; normal data may
      occupy at most ACapacity-1 slots, leaving one usable by a reply. }
    constructor Create(const ACapacity: SizeInt; ACountDelivery: Boolean = True;
      AReserveReplySlot: Boolean = False);
    { 非阻塞入队一帧；满或已关 → False，永不阻塞（F5：唯一入队口）。 }
    function TryEnqueue(const AFrame: string): Boolean;
    function TryEnqueueReply(const AFrame: string): Boolean;
    { 出队一帧（writer 线程阻塞消费）；连接已关且空 → False }
    function RecvFrame(out AFrame: string): Boolean;
    { 限时出队一帧；超时 → False }
    function RecvFrameTimeout(out AFrame: string; const ATimeoutNs: Int64): Boolean;
    procedure Close;
    function IsClosed: Boolean;
    function IsFull: Boolean;
    { C11：队列余量字节（摘除孤儿记账用；IChannel Len×指针字节无意义，
      故按帧头长度累加——见 TryEnqueue 侧记账）。 }
    function PendingBytes: Int64;
  end;

{ C11：出站送达记账（只数出站 Sink，见 TConnSink 注释）。
  Enqueued/Flushed 为字节（partial 写下帧边界记账不准，字节恒准）；
  DropClosed 为帧数（关后入队 attempt）。单锁守护，
  读走 ConnDeliveryStats 快照。 }
type
  TConnDelivery = record
    EnqueuedBytes: Int64;  { TryEnqueue(True) 的字节和 }
    FlushedBytes: Int64;   { 泵 TryWrite/Write 成功的字节和（唯一送达点） }
    DropClosed: Int64;     { TryEnqueue(False) 帧数（sink 已关，迟到帧有去处） }
    DetachOrphan: Int64;   { 摘除时仍有在飞/余量的连接数（孤儿 Sink 计数） }
    DetachLostBytes: Int64;{ 摘除时丢弃的字节（Sink 余量 + Pending，由摘除方上报） }
    PumpLostBytes: Int64;  { 泵已出队但写失败的字节（对端已走；F9 前无计数） }
    SlowDropBytes: Int64;  { 生产者遇出站满丢弃的字节（F10；慢端不断生产者） }
  end;

procedure OutStatEnqueued(const ABytes: Int64);
procedure OutStatFlushed(const ABytes: Int64);
procedure OutStatDropClosed;
procedure OutStatDetachOrphan(const ALostBytes: Int64);
procedure OutStatPumpLost(const ABytes: Int64);
procedure OutStatSlowDrop(const ABytes: Int64);
{ H-H：关后迟到分桶（TryEnqueue 返 False 后调：Sink 已关即跳过，DropClosed
  已在 TryEnqueue 内部记；未关才记 SlowDrop。失败后查仍有 TOCTOU 窗口，
  不变量为“至多记一次”。调用方须在 TryEnqueue 失败分支内调。门测锚点）。 }
procedure OutStatSlowDropUnlessClosed(const ASink: IConnSink; const ABytes: Int64);
function ConnDeliveryStats: TConnDelivery;
{ D3 本地双端深化（S4/送达等式可观测）：活记录字节守恒纯算。
  Enq = Flush + PumpLost + SlowDrop + DetachLost；DropClosed 为帧数口径
  以 0 字节参与等式（帧数面由 ConnDeliveryStats.DropClosed 另查），与
  daemon 侧 TenantDeliveryBalanced 同口径（租户桶 vs 全局桶之差仅在作用域）。
  零 IO 零锁，门测直驱。 }
function ConnDeliveryBalanced(const D: TConnDelivery): Boolean;

var
  GDelivMu: INativeMutex;
  GDelivEnqueued, GDelivFlushed: Int64;
  GDelivDropClosed, GDelivOrphan, GDelivLost, GDelivPumpLost: Int64;
  GDelivSlowDrop: Int64;

implementation

function DelivMu: INativeMutex;
begin
  if GDelivMu = nil then
    GDelivMu := Mutex;
  Result := GDelivMu;
end;

procedure OutStatEnqueued(const ABytes: Int64);
begin
  DelivMu.Acquire;
  try
    Inc(GDelivEnqueued, ABytes);
  finally
    DelivMu.Release;
  end;
end;

procedure OutStatFlushed(const ABytes: Int64);
begin
  DelivMu.Acquire;
  try
    Inc(GDelivFlushed, ABytes);
  finally
    DelivMu.Release;
  end;
end;

procedure OutStatDropClosed;
begin
  DelivMu.Acquire;
  try
    Inc(GDelivDropClosed);
  finally
    DelivMu.Release;
  end;
end;

procedure OutStatDetachOrphan(const ALostBytes: Int64);
begin
  DelivMu.Acquire;
  try
    Inc(GDelivOrphan);
    Inc(GDelivLost, ALostBytes);
  finally
    DelivMu.Release;
  end;
end;

procedure OutStatPumpLost(const ABytes: Int64);
begin
  DelivMu.Acquire;
  try
    Inc(GDelivPumpLost, ABytes);
  finally
    DelivMu.Release;
  end;
end;

procedure OutStatSlowDrop(const ABytes: Int64);
begin
  DelivMu.Acquire;
  try
    Inc(GDelivSlowDrop, ABytes);
  finally
    DelivMu.Release;
  end;
end;

procedure OutStatSlowDropUnlessClosed(const ASink: IConnSink; const ABytes: Int64);
begin
  { 已关即跳过：DropClosed 已在 TryEnqueue 的 csrClosed 分支记过。
    失败后查仍有 TOCTOU 窗口（满后恰好关即两边都不记），不变量退为
    “至多记一次”，只影响可观测计数。 }
  if (ASink <> nil) and ASink.IsClosed then
    Exit;
  OutStatSlowDrop(ABytes);
end;

function ConnDeliveryStats: TConnDelivery;
begin
  DelivMu.Acquire;
  try
    Result.EnqueuedBytes := GDelivEnqueued;
    Result.FlushedBytes := GDelivFlushed;
    Result.DropClosed := GDelivDropClosed;
    Result.DetachOrphan := GDelivOrphan;
    Result.DetachLostBytes := GDelivLost;
    Result.PumpLostBytes := GDelivPumpLost;
    Result.SlowDropBytes := GDelivSlowDrop;
  finally
    DelivMu.Release;
  end;
end;

function ConnDeliveryBalanced(const D: TConnDelivery): Boolean;
begin
  Result := D.EnqueuedBytes = D.FlushedBytes + D.PumpLostBytes +
    D.SlowDropBytes + D.DetachLostBytes;
end;

constructor TConnSink.Create(const ACapacity: SizeInt;
  ACountDelivery: Boolean; AReserveReplySlot: Boolean);
begin
  inherited Create;
  FCh := Channel(ACapacity);
  { H-A：实例锁构造期建（DelivMu 式懒建在首用并发下竞态，此处避开）。 }
  FMu := Mutex;
  FCountDelivery := ACountDelivery;
  FNormalLimit := ACapacity;
  FReserveReplySlot := AReserveReplySlot and (ACapacity > 0);
  if FReserveReplySlot then Dec(FNormalLimit);
end;

function TConnSink.TryEnqueue(const AFrame: string): Boolean;
begin
  Result := EnqueueFrame(AFrame, False);
end;

function TConnSink.TryEnqueueReply(const AFrame: string): Boolean;
begin
  Result := EnqueueFrame(AFrame, True);
end;

function TConnSink.EnqueueFrame(const AFrame: string; AIsReply: Boolean): Boolean;
var
  F: PFrame;
  Sent: TChannelSendResult;
begin
  New(F);
  F^.Bytes := AFrame;
  F^.IsReply := AIsReply;
  { One bounded FIFO, not an extra response queue. Serialize admission and
    byte credits so a consumer cannot debit a frame before its enqueue credit. }
  FMu.Acquire;
  try
    if FCh.IsClosed then Sent := csrClosed
    else if FReserveReplySlot and (not AIsReply) and
      (FNormalQueued >= FNormalLimit) then Sent := csrFull
    else Sent := FCh.TrySend(F);
    if Sent = csrOk then
    begin
      if not AIsReply then Inc(FNormalQueued);
      if FCountDelivery then
      begin
        Inc(FPendingBytes, Length(AFrame));
        OutStatEnqueued(Length(AFrame));
      end;
    end;
  finally FMu.Release; end;
  case Sent of
    csrOk:
      Result := True;
    csrClosed:
      begin
        Dispose(F);
        Result := False;
        if FCountDelivery then
          OutStatDropClosed;
      end;
    else { csrFull / csrTimeout：满即回 False，永不阻塞 }
      begin
        Dispose(F);
        Result := False;
      end;
  end;
end;

procedure TConnSink.TakeFrame(APointer: Pointer; out AFrame: string);
var IsReply: Boolean;
begin
  AFrame := PFrame(APointer)^.Bytes;
  IsReply := PFrame(APointer)^.IsReply;
  Dispose(PFrame(APointer));
  FMu.Acquire;
  try
    if not IsReply then Dec(FNormalQueued);
    if FCountDelivery then Dec(FPendingBytes, Length(AFrame));
  finally FMu.Release; end;
end;

function TConnSink.RecvFrame(out AFrame: string): Boolean;
var
  P: Pointer;
begin
  AFrame := '';
  Result := FCh.Recv(P);
  if Result then
    TakeFrame(P, AFrame);
end;

function TConnSink.RecvFrameTimeout(out AFrame: string; const ATimeoutNs: Int64): Boolean;
var
  P: Pointer;
begin
  AFrame := '';
  Result := FCh.RecvTimeout(P, ATimeoutNs) = crrOk;
  if Result then
    TakeFrame(P, AFrame);
end;

function TConnSink.PendingBytes: Int64;
begin
  FMu.Acquire;
  try
    Result := FPendingBytes;
  finally
    FMu.Release;
  end;
  if Result < 0 then
    Result := 0;
end;

procedure TConnSink.Close;
begin
  FCh.Close;
end;

function TConnSink.IsClosed: Boolean;
begin
  Result := FCh.IsClosed;
end;

function TConnSink.IsFull: Boolean;
begin
  FMu.Acquire;
  try
    Result := (FCh.Len >= FCh.Cap) or
      (FReserveReplySlot and (FNormalLimit > 0) and (FNormalQueued >= FNormalLimit));
  finally FMu.Release; end;
end;

end.
