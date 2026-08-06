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
    function RecvFrame(out AFrame: string): Boolean;
    function RecvFrameTimeout(out AFrame: string; const ATimeoutNs: Int64): Boolean;
    procedure Close;
    function IsClosed: Boolean;
  end;

  { 每连接出站队列：任意线程 Enqueue → 单 writer 线程 RecvFrame。
    复用 core IChannel（有界环形缓冲 + mutex + condvar）。 }
  TConnSink = class(TInterfacedObject, IConnSink)
  private
    FCh: IChannel;
  public
    constructor Create(const ACapacity: SizeInt);
    { 入队一帧（线程安全）；连接已关 → False }
    function Enqueue(const AFrame: string): Boolean;
    { 出队一帧（writer 线程阻塞消费）；连接已关且空 → False }
    function RecvFrame(out AFrame: string): Boolean;
    { 限时出队一帧；超时 → False }
    function RecvFrameTimeout(out AFrame: string; const ATimeoutNs: Int64): Boolean;
    procedure Close;
    function IsClosed: Boolean;
  end;

implementation

constructor TConnSink.Create(const ACapacity: SizeInt);
begin
  inherited Create;
  FCh := Channel(ACapacity);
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
  end;
end;

procedure TConnSink.Close;
begin
  FCh.Close;
end;

function TConnSink.IsClosed: Boolean;
begin
  Result := FCh.IsClosed;
end;

end.
