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
  nextpas.core.thread.intf,
  nextpas.core.time,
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
{ 有界释放 accept 池（关停挂死修复）：AConverged=True（WaitAll 见证任务
  返回）直接释放，join 即时返回；否则走 core ShutdownTimeout 有界诊断，
  仍在跑则挂入永生表 GAbandonedPools（调用方套件已红），决不无超时 join。
  旧 GKeepAlive 语义（下个用例收尾释放）正是挂死本身：释放时任务若仍在跑，
  core 无超时 join 把套件永久钉死（C9 红 → C10 收尾释放长持 accept worker，
  gdb 取证循环健康 + StopEv 未置位）。 }
procedure PoolReleaseBounded(var APool: IThreadPool; AConverged: Boolean);
{ 永生表收尾（套件末门测调用）：逐个有界回收，返回仍未收束数；绿跑永生表
  为空，返回 0。调用方红 + fail-fast（Halt），进程退出前无悬挂 join。 }
function AbandonedPoolsReap(ABoundNs: Int64): Int64;
{ 永生表深度（门测断言 abandon 入表/收尾清零用；纯读数）。 }
function AbandonedPoolsDepth: Int64;
{ 慢任务（abandon→reap 回收路直驱）：睡眠 7s，真 worker 跑真任务。7s >
  诊断预算 5s 是实质条件（abandon 时任务必仍在跑，入表确定）。 }
procedure SlowSevenSecondTask(AData: Pointer);
{ 认领确认：池有 worker 启动即任务已被认领（上限 5s，超时返 False）。 }
function PoolTaskClaimed(const APool: IThreadPool): Boolean;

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

var
  GAbandonedPools: array of IThreadPool;

{ 有界销毁的诊断 join 预算（ns）：收敛等待由调用方的 WaitAllTimeout 承担，
  这里只给慢收尾多一轮机会；仍在跑即放弃（挂永生表），不等无限。 }
const
  kPoolReleaseJoinBudgetNs = 5000000000;

procedure PoolReleaseBounded(var APool: IThreadPool; AConverged: Boolean);
begin
  if APool = nil then
    Exit;
  if (not AConverged) and (not APool.ShutdownTimeout(kPoolReleaseJoinBudgetNs)) then
  begin
    { 未收束：挂永生表（intentional leak，失败路径专用；worker 触碰池内存，
      释放即 use-after-free）。套件已红（调用方的 CheckTrue 在前），此处
      只保证不挂死。 }
    SetLength(GAbandonedPools, Length(GAbandonedPools) + 1);
    GAbandonedPools[High(GAbandonedPools)] := APool;
    WriteLn(ErrOutput,
      'WARN: accept pool shutdown join timed out; pool listed for reap ' +
      '(continuing without unbounded join)');
  end;
  APool := nil;
end;

function AbandonedPoolsReap(ABoundNs: Int64): Int64;
var
  I: Integer;
begin
  Result := 0;
  for I := 0 to High(GAbandonedPools) do
    if (GAbandonedPools[I] <> nil) and
       (not GAbandonedPools[I].ShutdownTimeout(ABoundNs)) then
      Inc(Result);
  if Result = 0 then
    SetLength(GAbandonedPools, 0);
end;

function AbandonedPoolsDepth: Int64;
begin
  Result := Length(GAbandonedPools);
end;

procedure SlowSevenSecondTask(AData: Pointer);
begin
  TSleep.ForDuration(TDuration.FromMilliseconds(7000));
end;

function PoolTaskClaimed(const APool: IThreadPool): Boolean;
var
  LSpins: Integer;
begin
  Result := False;
  if APool = nil then
    Exit;
  LSpins := 0;
  while (APool.StartedWorkerCount < 1) and (LSpins < 5000) do
  begin
    TSleep.ForDuration(TDuration.FromMilliseconds(1));
    Inc(LSpins);
  end;
  Result := APool.StartedWorkerCount >= 1;
end;

end.
