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

  procedure ClientOpenAt(var C: TClient; const AHome, AHost: string);
{ M14-L5-②：显式 host 拨号注记（LAN 绑定 listener 同机拨可拨 host；
  通配/空映射回环规则单源见 code888.cli.parse.LanDialHost，本处只做
  传参，不写第二份映射）。 }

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
procedure PoolClientOpenAt(var C: TClient; const L: ITcpListener;
  const AHost: string);

{ 测试临时路径登记（T-1/T-2：临时 Home 必须在进程结束前回收）。

  缺陷形状：每个用例自建 /tmp/code888-* 却从不删除，slowread 单次约 101MB，
  实测 /tmp 攒到 1293 条 / 402MB，而套件永远全绿——泄漏对门测不可见。

  两条硬约束：
  1. 只清本进程登记过的路径，绝不按通配删 /tmp/code888-*——并行跑多个测试
     实例时不能误伤别人的目录；
  2. 清理必须在 Halt 与正常退出两条路径上都发生（见 finalization 兜底）。

  命名用 tick + 进程内序号：tick 只有毫秒精度，连续两次调用会撞名（曾让两条
  连接共用同一个 Home）；序号让路径在进程内唯一，tick 保留以便跨运行辨认。 }
function TestTempPath(const APath: string): string;
{ ABaseDir 缺省 /tmp；传 GetTempDir 可让共享 /tmp 满时仍落到 TMPDIR（
  test_agent 的既有约定），命名与登记语义不变。 }
function TestTempHome(const ATag: string; const ABaseDir: string = '/tmp'): string;
{ 登记一条 UDS socket 路径（.sock 后缀在登记**之后**追加，故必须单独登记：
  只登记去掉后缀的 Home 会让 socket 文件逃过清理——实测 14 条 .sock 残留）。 }
function TestTempSocket(const ATag: string): string;
{ 立即删除并注销单条登记路径（用例内提前收尾用；未登记路径为 no-op）。 }
procedure TestTempRelease(const APath: string);
{ 注销全部登记并删除；套件主入口在 Halt 前显式调用，finalization 另兜底。 }
procedure TestTempCleanup;
{ 当前登记条数（门测断言「登记确实发生」用；纯读数）。 }
function TestTempRegistered: Integer;
{ M14-L5-②：显式 host 拨号注记（PoolClientOpen 原体按 host 参数化；空 host
  回环回，与 LanDialHost 通配/空分支同值，本处只做传参）。 }
procedure ServeAcceptTask(AData: Pointer);
{ 有界释放 accept 池（关停挂死修复）：AConverged=True（WaitAll 见证任务
  返回）直接释放，join 即时返回；否则走 core ShutdownTimeout 有界诊断，
  仍在跑则挂入永生表 GAbandonedPools（调用方套件已红），决不无超时 join。
  旧 GKeepAlive 语义（下个用例收尾释放）正是挂死本身：释放时任务若仍在跑，
  core 无超时 join 把套件永久钉死（C9 红 → C10 收尾释放长持 accept worker，
  gdb 取证循环健康 + StopEv 未置位）。 }
procedure PoolReleaseBounded(var APool: IThreadPool; AConverged: Boolean);
{ 永生表收尾（套件末门测调用）：逐个有界回收，返回仍未收束数；绿跑永生表
  为空，返回 0。仍未收束的池移入永生停放（见 TParkedPool：有意泄漏，
  失败路径专用），调用方红 + fail-fast（Halt），进程退出前无悬挂 join——
  Halt 会跑 unit finalization，受管数组里留卡死池会在终局释放里无界 join
  挂死，停放后受管数组为空，退出又红又快。 }
function AbandonedPoolsReap(ABoundNs: Int64): Int64;
{ 永生表深度（门测断言 abandon 入表/收尾清零用；纯读数）。 }
function AbandonedPoolsDepth: Int64;
{ 永生停放计数（reap 时仍卡死的池数；绿跑恒 0，失败路径专用诊断数）。 }
function AbandonedPoolsParked: Int64;
{ 慢任务（abandon→reap 回收路直驱）：睡眠 8s，真 worker 跑真任务。两用例
  相邻注册、紧随执行（reap 距 abandon 约 5s 诊断窗 + ε）：诊断结束时任务
  必仍在跑（8 > 5，睡眠只多不少 → 入表确定）；reap 窗内剩余约 3s 必收束。
  reap 窗取 12s（余量 9s，覆盖高负载调度抖动；7s 任务 + 5s 窗余量仅 3s，
  曾在 load 26+ 下误红；16s 则在相邻 reap 窗内算术上不可能结束）。 }
procedure SlowEightSecondTask(AData: Pointer);
{ 认领确认：池有 worker 启动即任务已被认领（上限 5s，超时返 False）。 }
function PoolTaskClaimed(const APool: IThreadPool): Boolean;

implementation

uses
  nextpas.core.base,
  nextpas.core.errors,
  nextpas.core.fs,
  nextpas.core.text.conv,
  code888.server.rpc,
  code888.server.agent,
  code888.server.daemon;

var
  GTestTempPaths: array of string;
  { 进程内序号：见 interface 注释（同毫秒撞名是真实缺陷，不是理论风险）。 }
  GTestTempSeq: Integer;

function TestTempPath(const APath: string): string;
begin
  SetLength(GTestTempPaths, Length(GTestTempPaths) + 1);
  GTestTempPaths[High(GTestTempPaths)] := APath;
  Result := APath;
end;

function TestTempHome(const ATag: string; const ABaseDir: string): string;
var
  LPrefix, LBase: string;
begin
  Inc(GTestTempSeq);
  if ATag = '' then
    LPrefix := ''
  else
    LPrefix := ATag + '-';
  LBase := ABaseDir;
  if (LBase = '') or (LBase[Length(LBase)] <> '/') then
    LBase := LBase + '/';
  Result := TestTempPath(LBase + 'code888-' + LPrefix +
    IntToStr(GetTickCount64) + '-' + IntToStr(GTestTempSeq));
end;

function TestTempSocket(const ATag: string): string;
begin
  Result := TestTempPath(TestTempHome(ATag) + '.sock');
end;

procedure TestTempRelease(const APath: string);
var
  I, J: Integer;
begin
  try
    RemoveAll(APath);
  except
    { 清理失败不改变门测结论：路径仍在本进程登记表里，可人工复查 }
  end;
  for I := 0 to High(GTestTempPaths) do
    if GTestTempPaths[I] = APath then
    begin
      for J := I to High(GTestTempPaths) - 1 do
        GTestTempPaths[J] := GTestTempPaths[J + 1];
      SetLength(GTestTempPaths, Length(GTestTempPaths) - 1);
      Exit;
    end;
end;

procedure TestTempCleanup;
var
  I: Integer;
begin
  for I := 0 to High(GTestTempPaths) do
  begin
    try
      RemoveAll(GTestTempPaths[I]);
    except
      { 同 TestTempRelease：失败不改门测结论 }
    end;
  end;
  SetLength(GTestTempPaths, 0);
end;

function TestTempRegistered: Integer;
begin
  Result := Length(GTestTempPaths);
end;

procedure ClientOpen(var C: TClient; const AHome: string);
var
  Port: UInt16;
begin
  ClientOpenAt(C, AHome, '127.0.0.1');
end;

{ M14-L5-②：显式 host 拨号实现（ClientOpen 原体搬运，行为零变）。 }
procedure ClientOpenAt(var C: TClient; const AHome, AHost: string);
var
  Port: UInt16;
begin
  GHome := AHome;
  Port := GListener.LocalAddr.Port;
  if Trim(AHost) = '' then
    C.Conn := TcpConnect('127.0.0.1', Port)
  else
    C.Conn := TcpConnect(Trim(AHost), Port);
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

{ M14-L5-②：显式 host 拨号（PoolClientOpen 原体按 host 参数化；空 host
  回环回，与 LanDialHost 通配/空分支同值，本处只做传参）。 }
procedure PoolClientOpenAt(var C: TClient; const L: ITcpListener; const AHost: string);
var
  Port: UInt16;
begin
  Port := L.LocalAddr.Port;
  if Trim(AHost) = '' then
    C.Conn := TcpConnect('127.0.0.1', Port)
  else
    C.Conn := TcpConnect(Trim(AHost), Port);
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

{ 永生停放（reap 时仍卡死的池的归宿）：对象有意永不释放，其接口字段的
  引用计数永不归零，池的 Destroy（含无界 Shutdown join）永不执行，进程
  退出（Halt 照常跑 finalization）时 OS 直接回收，无悬挂 join。只走失败
  路径（worker 在 abandon 诊断窗 + 整个套件时长 + reap 窗后仍不退出，即
  永久卡死）；绿跑永不产生。对象故意 orphan（无头指针），计数只作诊断。 }
type
  TParkedPool = class
    Pool: IThreadPool;
  end;

var
  GParkedPools: Int64 = 0;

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
  LPark: TParkedPool;
begin
  Result := 0;
  for I := 0 to High(GAbandonedPools) do
  begin
    if GAbandonedPools[I] = nil then
      Continue;
    if GAbandonedPools[I].ShutdownTimeout(ABoundNs) then
      GAbandonedPools[I] := nil
    else
    begin
      { 仍卡死：引用先转入永生停放（计数 +1），再清空受管槽位。顺序不可
        反：先清空会把引用计数归零，Destroy 的无界 join 当场挂死。 }
      LPark := TParkedPool.Create;
      LPark.Pool := GAbandonedPools[I];
      GAbandonedPools[I] := nil;
      Inc(GParkedPools);
      { LPark 故意 orphan 永不释放，见 TParkedPool 注释。 }
      Inc(Result);
    end;
  end;
  if Result = 0 then
    SetLength(GAbandonedPools, 0);
end;

function AbandonedPoolsDepth: Int64;
begin
  Result := Length(GAbandonedPools);
end;

function AbandonedPoolsParked: Int64;
begin
  Result := GParkedPools;
end;

procedure SlowEightSecondTask(AData: Pointer);
begin
  TSleep.ForDuration(TDuration.FromMilliseconds(8000));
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

{ 终局兜底（套件末 reap 门测恒跑，此处正常为空）：reap 门测未跑（中途崩溃/
  硬停）而永生表非空时，进程退出照常跑 finalization，受管接口释放会触发
  无界 join 挂死。在此先有界回收 + 卡死停放（永不无界 join）；有动作即记
  FATAL（退出码由崩溃/主入口 Halt 决定，此处只保证不挂死、不篡改退出码）。 }
finalization
  { T-1/T-2 兜底：主入口在 Halt 前已显式 TestTempCleanup，这里覆盖「用例中途
    崩溃/硬停」路径——Halt 会跑 unit finalization，残留临时 Home 同样要删掉。
    已清空的登记表是 no-op，重复调用安全。 }
  TestTempCleanup;
  if Length(GAbandonedPools) > 0 then
  begin
    if AbandonedPoolsReap(kPoolReleaseJoinBudgetNs) <> 0 then
      WriteLn(ErrOutput,
        'FATAL: thread pool(s) still stuck at exit; parked forever ' +
        '(parked=' + IntToStr(GParkedPools) + '), exiting without join');
  end;

end.
