{ 真实出站 HTTP 路径的并发 turn 基准（goal: 消除 turn 执行层 OS 线程放大）。

  既有 bench_turn 用 TFakeProvider（内部 TSleep，不经 core HTTP 客户端），
  报出的线程数少算一整层：K65 活流出站对每个在飞请求另起一个 feeder 线程跑
  RoundTrip（TSSEBridge / SSEFeederProc），44 核 / 256 并发真实约
  44 (turn) + 44 (feeder) = 88 线程，而 fake 基准只能看到前一半。

  本基准让 turn 走**真实出站 HTTP 客户端**：
    - 起本地 SSE 端点（core NewHttpServer，bench_mockllm.StartMockLLM），
    - provider 经生产同款 THttpLLMTransport + NewH1ClientTransport 组合
      发起 OpenSSE ⇒ 真实 feeder 线程。
  因此能分别读出三层：
    PoolStarted —— turn 执行侧（turn 池 worker，C8）
    FeederLive  —— 出站 feeder 侧（C8.1）
    ThreadCount  —— 进程真实 OS 线程数（/proc/self/status）

  跨平台：只用 nextpas.core 门面，无平台特定调用（ThreadCount 非 Linux 返回 -1）。

  用法：BENCH_N=<并发> BENCH_DELAY_MS=<帧间延迟> BENCH_POOL=<池上限> bin/bench_turn_real
        缺省 128 / 20 / 0（池 0 = 生产默认自适应） }
program bench_turn_real;

uses
  nextpas.core.thread.init,
  nextpas.core.base,
  nextpas.core.os.env,
  nextpas.core.net,
  nextpas.core.net.intf,
  nextpas.core.net.sync,
  nextpas.core.thread,
  nextpas.core.thread.pool,
  nextpas.core.sync,
  nextpas.core.time,
  nextpas.core.time.base,
  nextpas.core.text,
  nextpas.core.text.conv,
  nextpas.core.json,
  nextpas.core.process,
  nextpas.core.fs.util,
  nextpas.core.bench,
  nextpas.core.bench.base,
  code888.server.rpc,
  code888.server.transport,
  code888.server.agent,
  code888.server.daemon,
  code888.server.conn,
  code888.server.diag,
  code888.server.auth,
  code888.server.gate,
  code888.provider,
  code888.provider.http,
  test_daemon_fixture,
  bench_mockllm;

{ 进程 OS 线程数（/proc/self/status "Threads:"；非 Linux 返回 -1）。手写解析（禁 RTL）。
  有意 duplicate：bench 二进制独立编译，core `procinfo` 无线程数面，到达刀再议。 }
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

{ ── TBench 快体（CI 门测）：出站 feeder + 续跑泵可观测纯路径 ──
  重型 RunReal 走真实 H1+SSE+多连接，秒级波动大，不进 bench-check；
  此处两快体钉住等模型段的纯读数开销，输出 iters 行经 bench-check.sh 双层门：
  turn.Feeder.live-read（C8.1 出站 feeder 在飞数：SSEFeederLiveCount 轮询）；
  turn.AsyncPending.snapshot（K74 续跑/泵池在飞数：TurnStats 锁读一次取齐）。 }
procedure BenchFeederLiveRead(const ACtx: IBenchContext);
var
  I: Integer;
  Acc: Int64;
begin
  Acc := 0;
  for I := 1 to 200 do
    Acc := Acc + SSEFeederLiveCount + TurnStats.FeederLive;
  BenchBlackBoxInt64(Acc);
  ACtx.SetBytes(200 * 8);
end;

procedure BenchAsyncPendingSnapshot(const ACtx: IBenchContext);
var
  I: Integer;
  S: TTurnStats;
  Acc: Int64;
begin
  Acc := 0;
  for I := 1 to 200 do
  begin
    S := TurnStats;
    Acc := Acc + S.AsyncPending + S.AsyncStarted;
  end;
  BenchBlackBoxInt64(Acc);
  ACtx.SetBytes(200 * 16);
end;

function BenchMinDuration: TDuration;
var
  Ms: Int64;
begin
  if TryStrToInt64(GetEnvironmentVariable('BENCH_MIN_MS'), Ms) and (Ms >= 1) then
    Result := TDuration.FromMilliseconds(Ms)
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
  Suite: IBenchSuite;
  Results: IBenchResults;
begin
  Suite := TBenchSuite.Create('turn-real');
  Suite
    .SetMinDuration(BenchMinDuration)
    .SetMinSamples(10)
    .DisableMemoryTracking
    .Add('turn.Feeder.live-read', @BenchFeederLiveRead)
    .Add('turn.AsyncPending.snapshot', @BenchAsyncPendingSnapshot);
  Results := Suite.Run;
  DumpBenchStats(Results);
  Results := nil;
end;

function ArgInt(const AName: string; ADefault: Int64): Int64;
var
  S: string;
  V: Int64;
begin
  Result := ADefault;
  S := GetEnvironmentVariable(AName);
  if (S <> '') and TryStrToInt64(S, V) then
    Result := Abs(V);
end;

procedure RunReal(const AN: Int64; const ADelayMs: Int64; const APoolCap: Int64);
var
  Cfg: PAcceptCfg;
  Ctl: IThreadPool;
  Cs: array of TClient;
  L: ITcpListener;
  S0, S1, S: TTurnStats;
  MockP: TLLMProvider;
  SsePort: UInt16;
  I, J: Int64;
  T0, Now, Deadline: Int64;
  PeakPending, PeakStarted, PeakRunning, PeakQueue: Int64;
  PeakFeeder, PeakOsThreads, BaseOsThreads: Int64;
  PeakAsyncPend, PeakAsyncStart: Int64;
  Admitted, Completed: Int64;
  Secs, Rps: Double;
  Shut: TClient;
  Home: string;
begin
  PeakPending := 0; PeakStarted := 0; PeakRunning := 0; PeakQueue := 0;
  PeakFeeder := 0; PeakOsThreads := 0;
  PeakAsyncPend := 0; PeakAsyncStart := 0;

  SetConnMaxWorkers(APoolCap);
  SetConnMaxTurnWorkers(APoolCap);

  { 起本地 SSE 端点（真实 HTTP 服务端），拿实际端口。 }
  SsePort := StartMockLLM(ADelayMs);
  if SsePort = 0 then
  begin
    WriteLn('  ✗ 本地 SSE 端点启动失败');
    Exit;
  end;

  { 用走真实 H1 客户端的 provider 覆盖默认 'fake'（EnsureFakeRegistered 幂等，
    ResolveProvider 取注册表 ⇒ 这里的 mock 生效）。 }
  MockP := TMockLLMProvider.Create('http://127.0.0.1:' + IntToStr(SsePort));
  RegisterProvider('fake', MockP);

  try
    Home := '/tmp/code888-bench-turn-real-' + IntToStr(GetTickCount64);
    GHome := Home;

    L := TcpListen('127.0.0.1', 0);
    New(Cfg);
    Cfg^.Listener := L;
    Cfg^.Home := Home;
    Ctl := CreateThreadPool(1);
    Ctl.SubmitDirect(Cfg, @ServeAcceptTask);
    TSleep.ForDuration(TDuration.FromMilliseconds(300));

    S0 := TurnStats;
    BaseOsThreads := ThreadCount;
    T0 := GetTickCount64;
    Deadline := T0 + 180000;

    SetLength(Cs, AN);
    for I := 0 to AN - 1 do
    begin
      PoolClientOpen(Cs[I], L);
      ClientSend(Cs[I], '{"jsonrpc":"2.0","id":1,"method":"code888/session/create",' +
        '"params":{"id":"br' + IntToStr(I) + '","root":"/tmp"}}');
      SendAsync(Cs[I], '{"jsonrpc":"2.0","id":2,"method":"code888/turn/run",' +
        '"params":{"sessionId":"br' + IntToStr(I) + '","text":"hi"}}');
    end;

    { 采样：turn 池 + feeder + 进程 OS 线程三层峰值 }
    while True do
    begin
      S := TurnStats;
      if S.PoolPending > PeakPending then PeakPending := S.PoolPending;
      if S.PoolStarted > PeakStarted then PeakStarted := S.PoolStarted;
      if S.Running > PeakRunning then PeakRunning := S.Running;
      if S.QueueDepth > PeakQueue then PeakQueue := S.QueueDepth;
      if S.FeederLive > PeakFeeder then PeakFeeder := S.FeederLive;
      { K74：续跑/泵池是等模型的第三层（推送面任务 + 折叠交接）。turn 池侧
        PoolPending 归零后，等模型的真实成本就落在这里 + feeder，两个数要
        一起看——只盯 turn 池等于拿指标当政绩。 }
      if S.AsyncPending > PeakAsyncPend then PeakAsyncPend := S.AsyncPending;
      if S.AsyncStarted > PeakAsyncStart then PeakAsyncStart := S.AsyncStarted;
      if ThreadCount > PeakOsThreads then PeakOsThreads := ThreadCount;
      if (S.Completed - S0.Completed) >= AN then Break;
      Now := GetTickCount64;
      if Now > Deadline then Break;
      TSleep.ForDuration(TDuration.FromMilliseconds(25));
    end;

    S1 := TurnStats;
    Admitted := S1.Submitted - S0.Submitted;
    Completed := S1.Completed - S0.Completed;
    Secs := (GetTickCount64 - T0) / 1000.0;
    if Secs > 0 then Rps := AN / Secs else Rps := 0;

    WriteLn;
    WriteLn('════════ 真实 HTTP 路径并发 turn：N=' + IntToStr(AN) +
      '  SSE 帧间延迟=' + IntToStr(ADelayMs) + 'ms  注入池上限=' + IntToStr(APoolCap) +
      '（0=生产默认）  SSE 端口=' + IntToStr(SsePort) + ' ════════');
    WriteLn('  发起 turn          : ' + IntToStr(AN));
    WriteLn('  实际准入(Submitted): ' + IntToStr(Admitted) +
      '   ← D37 挡住的 = ' + IntToStr(AN - Admitted));
    WriteLn('  完成(Completed)    : ' + IntToStr(Completed));
    WriteLn('  ── turn 执行侧（C8）──');
    WriteLn('  PoolStarted 峰值   : ' + IntToStr(PeakStarted) + '  (turn 池 worker)');
    WriteLn('  PoolPending 峰值   : ' + IntToStr(PeakPending) + '  (排队+执行中)');
    WriteLn('  Running 峰值       : ' + IntToStr(PeakRunning));
    WriteLn('  ── 出站 feeder 侧（C8.1）──');
    WriteLn('  FeederLive 峰值    : ' + IntToStr(PeakFeeder) + '  (在飞 HTTP feeder 线程)');
    WriteLn('  ── 续跑/泵池（K74：等模型搬到的地方）──');
    WriteLn('  AsyncPending 峰值  : ' + IntToStr(PeakAsyncPend) + '  (推送面任务 + 折叠交接在飞数)');
    WriteLn('  AsyncStarted 峰值  : ' + IntToStr(PeakAsyncStart) + '  (续跑/泵池 worker)');
    WriteLn('  ── 进程真实 OS 线程 ──');
    WriteLn('  基线 OS 线程       : ' + IntToStr(BaseOsThreads));
    WriteLn('  峰值 OS 线程       : ' + IntToStr(PeakOsThreads) +
      '   (≈ turn ' + IntToStr(PeakStarted) + ' + feeder ' + IntToStr(PeakFeeder) + ')');
    WriteLn('  ── 吞吐与延迟 ──');
    WriteLn('  单 turn 最长耗时   : ' + IntToStr(S1.LatencyMaxMs) + 'ms');
    WriteLn('  墙钟               : ' + IntToStr(Round(Secs * 1000)) + 'ms');
    WriteLn('  吞吐               : ' + IntToStr(Round(Rps)) + ' turn/s');
    WriteLn;
    WriteLn('  两层分解校验：turn 执行侧 ' + IntToStr(PeakStarted) +
      ' 与 feeder 侧 ' + IntToStr(PeakFeeder) + ' 均为独立读数，未合并。');
    if PeakStarted < AN then
      WriteLn('  ⟂ turn 执行侧线程 ' + IntToStr(PeakStarted) + ' < N=' + IntToStr(AN) +
        ' ⇒ 未随并发线性增长（异步解耦目标达成）')
    else
      WriteLn('  ⟂ turn 执行侧线程 ' + IntToStr(PeakStarted) + ' ≥ N=' + IntToStr(AN) +
        ' ⇒ 仍随并发线性增长，异步解耦未达成');

    for J := 0 to High(Cs) do if Cs[J].Conn <> nil then ClientClose(Cs[J]);
    TSleep.ForDuration(TDuration.FromMilliseconds(400));
    PoolClientOpen(Shut, L);
    ClientSend(Shut, '{"jsonrpc":"2.0","id":99,"method":"code888/control/shutdown"}');
    ClientClose(Shut);
    Ctl.WaitAllTimeout(20000000000);
  finally
    StopMockLLM;
    MockP := nil;
  end;
end;

var
  N, DelayMs, PoolCap: Int64;
begin
  { BENCH_FAST=1（bench-check）：跳过秒级重型真实波形，只跑 TBench 快体；
    手动跑（无此变量）：重型波形 + 快体全量。本地 SSE 端点，不触公网。 }
  if BenchFastOnly then
  begin
    WriteLn('bench_turn_real fast mode: heavy wave skipped, TBench suite only');
    RunBenchSuite;
    WriteLn;
  end
  else
  begin
    N := ArgInt('BENCH_N', 128);
    DelayMs := ArgInt('BENCH_DELAY_MS', 20);
    PoolCap := ArgInt('BENCH_POOL', 0);
    RunReal(N, DelayMs, PoolCap);
    RunBenchSuite;
    WriteLn;
  end;
end.
