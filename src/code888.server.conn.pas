{ M12 S14: 连接写队列——复用 core IChannel 做每连接出站帧 FIFO。
  读写分离：异步 turn / 事件（池任务线程）Enqueue → 独立 writer 线程 RecvFrame 写 socket。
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
  end;

  IConnSink = interface
    function Enqueue(const AFrame: string): Boolean;
    function TryEnqueue(const AFrame: string): Boolean;
    function RecvFrame(out AFrame: string): Boolean;
    function RecvFrameTimeout(out AFrame: string; const ATimeoutNs: Int64): Boolean;
    procedure Close;
    function IsClosed: Boolean;
    { F10：队列是否已满（慢连接判定；泵零进展且满则断开慢端）。 }
    function IsFull: Boolean;
    { C11：队列余量字节（摘除孤儿记账用；实现见 TConnSink.PendingBytes）。 }
    function PendingBytes: Int64;
  end;

  { 每连接出站队列：任意线程 Enqueue → 单 writer 线程 RecvFrame。
    复用 core IChannel（有界环形缓冲 + mutex + condvar）。
    C11：Enqueue 侧字节记账（Enqueued/DropClosed）收在本单元——6 个调用点
    全调这里，单点计数覆盖现在与未来；泵侧 Flushed 由泵（daemon 侧
    ReactorPumpConn/RunConnWriter，唯一真实送达点 TryWrite/Write 成功）
    经 OutStatFlushed 回记。记账只数出站 Sink：入站 Inbox（DrainNew）建时
    显式关掉（ACountDelivery=False），不污染送达口径。 }
  TConnSink = class(TInterfacedObject, IConnSink)
  private
    FCh: IChannel;
    FCountDelivery: Boolean;
    { H-A：队列余量字节累加（Enqueue +Len，出队 -Len；IChannel 只给帧数，
      字节需自记。供摘除孤儿记账）。生产者在池任务线程、消费在 writer/pump
      线程——Inc/Dec/读经 FMu 同锁；通道锁不覆盖本字段（C11 旧注记已正）。
      构造期建锁，无首用竞态。 }
    FPendingBytes: Int64;
    FMu: INativeMutex;
  public
    constructor Create(const ACapacity: SizeInt; ACountDelivery: Boolean = True);
    { 入队一帧（线程安全）；连接已关 → False。
      F5：满时阻塞调用方（不回 False）——读侧 reactor 永不用它。 }
    function Enqueue(const AFrame: string): Boolean;
    { 非阻塞入队一帧；满或已关 → False，永不阻塞（F5：reactor 唯一入队口）。
      出站与旧直连路保留阻塞 Enqueue（生产者可被节流且无全局饥饿风险）。 }
    function TryEnqueue(const AFrame: string): Boolean;
    { 出队一帧（writer 线程阻塞消费）；连接已关且空 → False }
    function RecvFrame(out AFrame: string): Boolean;
    { 限时出队一帧；超时 → False }
    function RecvFrameTimeout(out AFrame: string; const ATimeoutNs: Int64): Boolean;
    procedure Close;
    function IsClosed: Boolean;
    function IsFull: Boolean;
    { C11：队列余量字节（摘除孤儿记账用；IChannel Len×指针字节无意义，
      故按帧头长度累加——见 Enqueue 侧缓存）。 }
    function PendingBytes: Int64;
  end;

{ C11：出站送达记账（只数出站 Sink，见 TConnSink 注释）。
  Enqueued/Flushed 为字节（partial 写下帧边界记账不准，字节恒准）；
  DropClosed 为帧数（关后入队 attempt）。单锁守护，
  读走 ConnDeliveryStats 快照。 }
type
  TConnDelivery = record
    EnqueuedBytes: Int64;  { Enqueue(True) 的字节和 }
    FlushedBytes: Int64;   { 泵 TryWrite/Write 成功的字节和（唯一送达点） }
    DropClosed: Int64;     { Enqueue(False) 帧数（sink 已关，迟到帧有去处） }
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
function ConnDeliveryStats: TConnDelivery;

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

constructor TConnSink.Create(const ACapacity: SizeInt;
  ACountDelivery: Boolean);
begin
  inherited Create;
  FCh := Channel(ACapacity);
  { H-A：实例锁构造期建（DelivMu 式懒建在首用并发下竞态，此处避开）。 }
  FMu := Mutex;
  FCountDelivery := ACountDelivery;
end;

function TConnSink.TryEnqueue(const AFrame: string): Boolean;
var
  F: PFrame;
begin
  New(F);
  F^.Bytes := AFrame;
  case FCh.TrySend(F) of
    csrOk:
      begin
        Result := True;
        if FCountDelivery then
        begin
          FMu.Acquire;
          try
            Inc(FPendingBytes, Length(AFrame));
          finally
            FMu.Release;
          end;
          OutStatEnqueued(Length(AFrame));
        end;
      end;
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

function TConnSink.Enqueue(const AFrame: string): Boolean;
var
  F: PFrame;
begin
  New(F);
  F^.Bytes := AFrame;
  Result := FCh.Send(F);
  if not Result then
    Dispose(F);
  { C11：入队即记账（True=字节 +Enqueued，False=帧 +DropClosed）。
    满时 core Send 阻塞生产者（不回 False），故 False 只发生在关后——
    迟到帧有去处、有计数，不再是沉默孤儿。余量字节同步累加（供摘除记账）。 }
  if FCountDelivery then
    if Result then
    begin
      FMu.Acquire;
      try
        Inc(FPendingBytes, Length(AFrame));
      finally
        FMu.Release;
      end;
      OutStatEnqueued(Length(AFrame));
    end
    else
      OutStatDropClosed;
end;

function TConnSink.RecvFrame(out AFrame: string): Boolean;
var
  P: Pointer;
begin
  AFrame := '';
  Result := FCh.Recv(P);
  if Result then
  begin
    AFrame := PFrame(P)^.Bytes;
    Dispose(PFrame(P));
    if FCountDelivery then
    begin
      FMu.Acquire;
      try
        Dec(FPendingBytes, Length(AFrame));
      finally
        FMu.Release;
      end;
    end;
  end;
end;

function TConnSink.RecvFrameTimeout(out AFrame: string; const ATimeoutNs: Int64): Boolean;
var
  P: Pointer;
begin
  AFrame := '';
  Result := FCh.RecvTimeout(P, ATimeoutNs) = crrOk;
  if Result then
  begin
    AFrame := PFrame(P)^.Bytes;
    Dispose(PFrame(P));
    if FCountDelivery then
    begin
      FMu.Acquire;
      try
        Dec(FPendingBytes, Length(AFrame));
      finally
        FMu.Release;
      end;
    end;
  end;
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
  Result := FCh.Len >= FCh.Cap;
end;

end.
