{ daemon 测试/基准共享夹具（M12 S11 / C8 并发 turn 压测共用）。

  原本这些类型与过程内联在 test_daemon.lpr 里。并发 turn 压测需要同样一套
  「起 daemon + JSON-RPC 客户端」能力，若照搬就成了第二套——故提取到本单元，
  test_daemon.lpr 与 benchmarks/turn/bench_turn.lpr 共用。

  只含测试夹具，不含任何断言逻辑。跨平台：全部走 nextpas.core 门面。 }
unit test_daemon_fixture;

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.net,
  nextpas.core.net.intf,
  code888.server.gate;

type
  { 客户端：连接 → 发请求 → 收集响应帧（按 id 取） }
  TClient = record
    Conn: ITcpStream;
    Buf: string;
    Pos: Integer;
  end;

  { 后台服务一个监听器直到 shutdown；Cfg 由 ServeAcceptTask 释放 }
  PAcceptCfg = ^TAcceptCfg;
  TAcceptCfg = record
    Listener: ITcpListener;
    Home: string;
  end;

var
  GListener: ITcpListener;
  GHome: string;
  GTestGates: TSessionGateTable;

procedure ClientOpen(var C: TClient; const AHome: string);
function ClientRecv(var C: TClient): string;
function ClientSend(var C: TClient; const AJson: string): string;
procedure SendAsync(var C: TClient; const AJson: string);
procedure ClientClose(var C: TClient);
procedure PoolClientOpen(var C: TClient; const L: ITcpListener);
procedure ServeAcceptTask(AData: Pointer);

implementation

uses
  nextpas.core.errors,
  code888.server.rpc,
  code888.server.agent,
  code888.server.daemon;

procedure ClientOpen(var C: TClient; const AHome: string);
var
  Port: UInt16;
begin
  GHome := AHome;
  Port := GListener.LocalAddr.Port;
  C.Conn := TcpConnect('127.0.0.1', Port);
  C.Buf := '';
  C.Pos := 1;
end;

function ClientRecv(var C: TClient): string;
var
  Payload: string;
  Fatal: Boolean;
  N: LongInt;
  Rem: Integer;
begin
  Result := '';
  repeat
    if TryReadFrame(C.Buf, C.Pos, Payload, Fatal) then
      Exit(Payload);
    if Fatal then
      Exit('');
    { 精确扩展：只保留未消费部分 + 新读入（SetLength 扩展区未初始化，
      垃圾会误导 TryReadFrame 的帧长判断——服务端用 Chunk+Move 无此问题）}
    C.Buf := Copy(C.Buf, C.Pos, Length(C.Buf) - C.Pos + 1);
    C.Pos := 1;
    Rem := Length(C.Buf);
    SetLength(C.Buf, Rem + 4096);
    try
      N := C.Conn.Read(C.Buf[Length(C.Buf) - 4096 + 1], 4096);
    except
      on E: ENetworkError do
        Exit('');                   { RST/对端已关：按 EOF 处理 }
      on E: Exception do
        if E is ETimeoutError then
          Exit('')                  { 读限时：按 EOF 处理（F10 慢端门测） }
        else
          raise;
    end;
    if N = 0 then
      Exit('');                     { EOF：连接已结束 }
    SetLength(C.Buf, Rem + N);
  until False;
end;

{ 发请求 → 循环收帧直到响应（跳过事件帧）。写侧 RST/EPIPE 抛错时按 shed
  处理（C3 超限关闭路径：写成功读 EOF 为常态，写抛错为竞态变体）。 }
function ClientSend(var C: TClient; const AJson: string): string;
var
  F, Payload: string;
  D: TJsonRpcDecodeResult;
begin
  F := FramePayload(AJson);
  try
    C.Conn.Write(F[1], Length(F));
  except
    on E: ENetworkError do
      Exit('');
  end;
  repeat
    Payload := ClientRecv(C);
    if Payload = '' then
      Exit('');
    D := DecodeJsonRpcMessage(Payload);
    if D.Ok and (D.Msg.Kind in [rkResult, rkError]) then
      Exit(Payload);
  until False;
end;

{ C6：非阻塞发一帧后不等响应（异步 turn 用；等响应会堵住调用方） }
procedure SendAsync(var C: TClient; const AJson: string);
var
  F: string;
begin
  F := FramePayload(AJson);
  try
    C.Conn.Write(F[1], Length(F));
  except
    on E: ENetworkError do
      ;
  end;
end;

procedure ClientClose(var C: TClient);
begin
  C.Conn.Close;
end;

procedure PoolClientOpen(var C: TClient; const L: ITcpListener);
var
  Port: UInt16;
begin
  Port := L.LocalAddr.Port;
  C.Conn := TcpConnect('127.0.0.1', Port);
  C.Buf := '';
  C.Pos := 1;
end;

procedure ServeAcceptTask(AData: Pointer);
var
  C: PAcceptCfg;
begin
  C := PAcceptCfg(AData);
  ServeAcceptLoop(C^.Listener, C^.Home, '', nil, False);
  Dispose(C);
end;

end.
