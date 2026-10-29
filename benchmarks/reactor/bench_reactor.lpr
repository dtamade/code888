program bench_reactor;
{**
 * reactor 高并发基准 — 1 reactor + 固定 worker 池（epoll 路线）同时承载
 * N 条并发连接，测吞吐 / 峰值线程数 / RSS。作为「打赢 grok-build 912 线程」
 * 的架构答卷与回归锚：连接数放大时线程数保持有界（≈ 1 reactor + 池上限）。
 *
 * 连接生命周期（先握后放，确保真正并发）：
 *   1) 握 N 条连接（全部保持打开，daemon poller 注册 N 个 fd）；
 *   2) 逐条写满每连接 K 个管线化请求（daemon 8 worker 并发处理）；
 *   3) 逐条读齐响应；4) 全部关闭。
 * 负载用未知方法（code888/nope/nothing → -32601）：走完整「读→成帧→drain
 * 分发→handler→响应→出站泵」路径但零磁盘，聚焦连接层吞吐。
 *
 * 运行：bench_reactor [连接数=256] [每连接请求数=4] [池上限=8]
 * 退出码 0=达标（响应收齐 + 线程有界），1=未达标。
 * 后端/基准范围，不涉 TUI。
 *}

{$mode objfpc}{$H+}
{$modeswitch advancedrecords}
{$modeswitch anonymousfunctions}
{$modeswitch functionreferences}

uses
  {$ifdef unix}
  nextpas.core.thread.init,
  {$endif}
  nextpas.core.base,
  nextpas.core.exception,
  nextpas.core.net,
  nextpas.core.net.intf,
  nextpas.core.json,
  nextpas.core.time,
  nextpas.core.time.base,
  nextpas.core.thread,
  nextpas.core.thread.pool,
  nextpas.core.sync,
  nextpas.core.fs.util,
  nextpas.core.os.env,
  nextpas.core.os.procinfo,
  nextpas.core.text.conv,
  nextpas.core.bench,
  nextpas.core.bench.base,
  code888.server.rpc,
  code888.server.transport,
  code888.server.conn,
  code888.server.daemon;

var
  GPort: UInt16 = 0;
  GHome: string;
  GPool: IThreadPool;
  GReqBatch: string;

{ daemon 后台任务：跑 accept 循环（阻塞，至 control/shutdown 退出） }
procedure DaemonTask(AData: Pointer);
begin
  RunAgentDaemon(GHome, '127.0.0.1', GPort, '', nil, False);
end;

{ 线程数（/proc/self/status "Threads:"；非 Linux 返回 -1）。手写解析（禁 RTL）。
  有意 duplicate：bench 二进制独立编译，core `procinfo` 无线程数面（`nextpas.core.os.procinfo.pas` 仅 RSS/cgroup），到达刀再议。 }
function ThreadCount: Integer;
var
  S: string;
  P, I: Integer;
  N: Int64;
begin
  Result := -1;
  S := FsReadFileText('/proc/self/status');
  P := Pos('Threads:', S);
  if P = 0 then
    Exit;
  I := P + Length('Threads:');
  { 跳过 "Threads:" 与数字之间的空白/制表符 }
  while (I <= Length(S)) and (not ((S[I] >= '0') and (S[I] <= '9'))) do
    Inc(I);
  N := 0;
  while (I <= Length(S)) and (S[I] >= '0') and (S[I] <= '9') do
  begin
    N := N * 10 + (Ord(S[I]) - Ord('0'));
    Inc(I);
  end;
  if N > 0 then
    Result := Integer(N);
end;

{ ── TBench 快体（CI 门测）：连接池/三事上限可观测纯路径 ──
  重型波形（256 连接真实 daemon）秒级波动大，不进 bench-check；
  此快体钉住池上界读数的纯开销，输出 iters 行经 bench-check.sh 双层门：
  reactor.Pool.peak-workers（C4/C9 池已启动 worker + 三事快照一次取齐）。 }
procedure BenchReactorPeakWorkers(const ACtx: IBenchContext);
var
  BI: Integer;
  BAcc: Int64;
  BRB: TReactorBench;
begin
  BAcc := 0;
  for BI := 1 to 200 do
  begin
    BAcc := BAcc + ConnPoolStartedWorkers;
    BRB := ReactorBenchStats;
    BAcc := BAcc + BRB.Frames + BRB.DrainActivePeak + BRB.WatchPeak;
  end;
  BenchBlackBoxInt64(BAcc);
  ACtx.SetBytes(200 * 32);
end;

function BenchMinDuration: TDuration;
var
  BMs: Int64;
begin
  if TryStrToInt64(GetEnvironmentVariable('BENCH_MIN_MS'), BMs) and (BMs >= 1) then
    Result := TDuration.FromMilliseconds(BMs)
  else
    Result := TDuration.FromMilliseconds(100);
end;

function BenchFastOnly: Boolean;
begin
  Result := GetEnvironmentVariable('BENCH_FAST') = '1';
end;

{$I ../bench_stats.inc}

procedure RunBenchSuite;
var
  BSuite: IBenchSuite;
  BResults: IBenchResults;
begin
  BSuite := TBenchSuite.Create('reactor');
  BSuite
    .SetMinDuration(BenchMinDuration)
    .SetMinSamples(10)
    .DisableMemoryTracking
    .Add('reactor.Pool.peak-workers', @BenchReactorPeakWorkers);
  BResults := BSuite.Run;
  DumpBenchStats(BResults);
  BResults := nil;
end;

var
  Conns: array of ITcpStream;
  Rts: array of ITcpStreamRuntime;
  RBuf: array[0..4095] of Byte;
  BufS: array of string;
  PosI: array of Integer;
  CntI: array of Integer;

  NConn, NReq, MaxWorkers, I, Got, Total: Integer;
  OK: Boolean;
  T0, T1, Elapsed, Peak, Rss: Int64;
  N: SizeUInt;
  Frame: string;
  Fatal: Boolean;
  IORes: TTcpStreamIOResult;
  Deadline: Int64;
  { F2：首尾各采一次 ReactorBenchStats，差值即本轮三事上限读数。 }
  RB0, RB1: TReactorBench;
  Shut: ITcpStream;
  ShutdownFrame: string;

begin
  { BENCH_FAST=1（bench-check）：跳过秒级重型波形，只跑 TBench 快体；
    手动跑（无此变量）：重型波形 + 快体全量。 }
  if BenchFastOnly then
  begin
    WriteLn('bench_reactor fast mode: heavy wave skipped, TBench suite only');
    RunBenchSuite;
    WriteLn;
    Halt(0);
  end;
  NConn := 256;
  NReq := 4;
  MaxWorkers := 8;
  if ParamCount >= 1 then
    NConn := Integer(StrToIntDef(ParamStr(1), NConn));
  if ParamCount >= 2 then
    NReq := Integer(StrToIntDef(ParamStr(2), NReq));
  if ParamCount >= 3 then
    MaxWorkers := Integer(StrToIntDef(ParamStr(3), MaxWorkers));
  if NConn < 1 then
    NConn := 1;
  if NReq < 1 then
    NReq := 1;

  { 每连接请求批（K 个管线化未知方法） }
  GReqBatch := '';
  for I := 1 to NReq do
    GReqBatch := GReqBatch + FramePayload('{"jsonrpc":"2.0","id":' + IntToStr(I) +
      ',"method":"code888/nope/nothing","params":{}}');
  ShutdownFrame := FramePayload('{"jsonrpc":"2.0","id":1,"method":"code888/control/shutdown"}');

  GPort := 30000 + (GetTickCount64 mod 20000);
  GHome := '/tmp/bench-reactor-' + IntToStr(GetTickCount64);
  SetConnMaxWorkers(MaxWorkers);   { 固定池上限：连接数放大时线程有界 }
  SetConnMaxConns(0);

  GPool := CreateThreadPool(1);
  GPool.SubmitDirect(nil, @DaemonTask);
  TSleep.ForDuration(TDuration.FromMilliseconds(400));

  WriteLn('reactor bench: conns=', NConn, ' reqs/conn=', NReq,
    ' pool_max=', MaxWorkers);
  RB0 := ReactorBenchStats;

  { 1) 握 N 条连接（全部保持） }
  SetLength(Conns, NConn);
  SetLength(Rts, NConn);
  for I := 1 to NConn do
  begin
    Conns[I] := TcpConnect('127.0.0.1', GPort);
    Rts[I] := nil;
    if Conns[I] <> nil then
    begin
      Conns[I].QueryInterface(ITcpStreamRuntime, Rts[I]);
      if Rts[I] <> nil then
        Rts[I].SetBlocking(False);
    end;
  end;

  T0 := GetTickCount64;

  { 2) 逐条写满请求（daemon 池并发处理） }
  for I := 1 to NConn do
    if (Conns[I] <> nil) and (Rts[I] <> nil) then
      try
        Rts[I].TryWrite(GReqBatch[1], SizeUInt(Length(GReqBatch)), N);
      except
        on E: TObject do
          ;
      end;

  { 3) 逐条读齐响应（非阻塞轮询，整体期限 30s） }
  SetLength(BufS, NConn);
  SetLength(PosI, NConn);
  SetLength(CntI, NConn);
  for I := 1 to NConn do
  begin
    BufS[I] := '';
    PosI[I] := 1;
    CntI[I] := 0;
  end;
  Total := 0;
  Got := 0;
  Deadline := GetTickCount64 + 30000;
  while (Got < NConn * NReq) and (GetTickCount64 < Deadline) do
  begin
    for I := 1 to NConn do
      if (Conns[I] <> nil) and (Rts[I] <> nil) then
      begin
        N := 0;
        try
          IORes := Rts[I].TryRead(RBuf[0], SizeOf(RBuf), N);
        except
          on E: TObject do
            IORes := tsiorClosed;
        end;
        if N > 0 then
          BufS[I] := BufS[I] + Copy(PAnsiChar(@RBuf[0]), 1, N)
        else if (IORes = tsiorClosed) and (N = 0) then
          Conns[I] := nil;
      end;
    { 3b) 逐连接成帧计数（TryReadFrame 抽帧，推进 Pos；只统计不消费语义） }
    Got := 0;
    for I := 1 to NConn do
    begin
      while TryReadFrame(BufS[I], PosI[I], Frame, Fatal) do
        Inc(CntI[I]);
      Got := Got + CntI[I];
    end;
    TSleep.ForDuration(TDuration.FromMilliseconds(1));
  end;
  Peak := ThreadCount;
  T1 := GetTickCount64;
  Elapsed := T1 - T0;

  { 4) 关闭全部连接 }
  for I := 1 to NConn do
    if Conns[I] <> nil then
      try
        Conns[I].Close;
      except
        on E: TObject do
          ;
      end;
  Rss := ProcessRssBytes;

  { 停机：control/shutdown }
  try
    Shut := TcpConnect('127.0.0.1', GPort);
    if Shut <> nil then
    begin
      try
        Shut.Write(ShutdownFrame[1], Length(ShutdownFrame));
      except
        on E: TObject do
          ;
      end;
      Shut.Close;
    end;
  except
    on E: TObject do
      ;
  end;
  GPool.WaitAllTimeout(5000000000);
  SetConnMaxWorkers(0);
  SetConnMaxConns(0);

  Total := Got;
  if Elapsed <= 0 then
    Elapsed := 1;
  WriteLn('  responses=', Total, '/', NConn * NReq,
    '  elapsed_ms=', Elapsed,
    '  throughput_rps=', (Total * 1000) div Elapsed);
  WriteLn('  peak_threads=', Peak, '  rss_mb=', Rss div (1024 * 1024));
  { F2：三事上限读数（差值口径；5 轮采样落盘见 docs/server/CONTRACT.md F2 行）。
    frames=读总帧；readKB=实读字节；perWake=每唤醒摊帧（读效率）；
    drainSub/drainPeak=分发提交/在飞峰（分发上限）；pumpCalls/pumpPartial=
    泵进入/余量数（泵上限）；watchPeak=挂可写高水位；sweepN/sweepAvg=
    sweep 进入数/均摊连接数（sweep 成本，随连接数线性放大即拆的证据）。 }
  RB1 := ReactorBenchStats;
  WriteLn('  f2_frames=', RB1.Frames - RB0.Frames,
    ' readKB=', (RB1.ReadBytes - RB0.ReadBytes) div 1024,
    ' perWake=', (RB1.Frames - RB0.Frames) div
      ((RB1.Wakeups - RB0.Wakeups) + 1),
    ' drainSub=', RB1.DrainSubmitted - RB0.DrainSubmitted,
    ' drainPeak=', RB1.DrainActivePeak,
    ' pumpCalls=', RB1.PumpCalls - RB0.PumpCalls,
    ' pumpPartial=', RB1.PumpPartial - RB0.PumpPartial,
    ' watchPeak=', RB1.WatchPeak,
    ' sweepN=', RB1.SweepCount - RB0.SweepCount,
    ' sweepAvg=', (RB1.SweepConns - RB0.SweepConns) div
      ((RB1.SweepCount - RB0.SweepCount) + 1));
  RunBenchSuite;
  OK := (Total >= NConn * NReq) and (Peak > 0) and
    (Peak <= MaxWorkers + 24);   { 1 reactor + 池上限 + client/杂项余量 }
  if OK then
    WriteLn('BENCH-REACTOR: PASS (threads bounded at high concurrency)')
  else
    WriteLn('BENCH-REACTOR: FAIL (thread bound or completion)');
  if not OK then
    Halt(1);
end.
