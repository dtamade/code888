{ 并发 turn 压测（C8 决策依据）。

  目的：把「D37 的 kSchedGlobalMaxRunning=16 够不够用」从主观判断变成实测数字。
  手法：起真实 daemon（reactor + dispatch/turn 双池），注册带延迟的 fake
  provider 模拟 LLM 的 IO 等待，然后用 N 个**互不相同的 session** 各发一个
  异步 turn。跨 session 才是真并发（TSessionGateTable 只在同 session 内串行），
  所以每个 turn 一个 session 是并发度的正确放大器。

  读数全部取自 core 的 turn 池自身计数器（C8 埋点）：
    Submitted   — 实际被 D37 准入的 turn 数（被挡住的**不计入**）
    Completed   — 跑完的
    Running     — 正在执行
    PoolPending — 池内瞬时积压（排队+执行中，精确值）
    PoolStarted — 池已启动的 worker 数（= 实际并发上界）
    LatencyMaxMs— 单 turn 最长耗时

  实测结论（本机 44 核，2026-09-27；M14-L4 冻结口径）：现行生效护栏为
  `CODE888_TURN_POOL_CAP=8`（`src/code888.version.pas:271`，daemon 经
  `TurnPoolCapEffective` 注入；`D37_GLOBAL_CAP=16` 仅名义对照值，非生效值）。
  历史注脚：生产默认（ThreadPool(0)）自适应期实测稳定在 64；N>64 开始
  排队，墙钟 ≈ ceil(N/64) × 单 turn 耗时（N=256 → 1332ms ≈ 4×300ms），
  吞吐饱和在约 190 turn/s。44 核归一公式：墙钟 ≈ ceil(N/44) × 单 turn
  耗时（N=64→670ms、128→1005ms、256→1865ms，饱和约 137 turn/s，见
  L4-20261002）。高负载单样本仅记录：N=64 fake 300ms → 墙钟 2417ms、
  PoolStarted 峰值 13、吞吐 26 turn/s（见 L4-20261005，不设新门）。

  计时窗语义：三口径快体均为夹具窗外建一次、窗内只测本体（与 codex
  `with_inputs` 同形）；例外 `turn.Gate.acquire-release` 的
  `TSessionGateTable.Create` 在窗内，200 次往返均摊为有意纯开销本体；
  `bench_turn_real` 两快体为纯读数无夹具。

  判读：看**实测** PoolStarted 峰值（真实并发上界）而非任何预设常量。
        发起数超过它 ⇒ 超出部分排队，异步 turn 能直接省掉这部分墙钟；
        未超过 ⇒ 并发没排队，异步 turn 的收益只在线程占用与栈内存上。

  跨平台：只用 nextpas.core 门面，无任何平台特定调用。

  用法：bin/bench_turn [并发数] [fake 延迟ms] [池上限]
        缺省 64 / 300 / 64 }
program bench_turn;

uses
  nextpas.core.thread.init,
  nextpas.core.base,
  nextpas.core.os.env,
  nextpas.core.net,
  nextpas.core.net.intf,
  nextpas.core.net.sync,
  nextpas.core.test,
  nextpas.core.thread,
  nextpas.core.thread.pool,
  nextpas.core.sync,
  nextpas.core.time,
  nextpas.core.time.base,
  nextpas.core.text,
  nextpas.core.text.conv,
  nextpas.core.json,
  nextpas.core.process,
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
  code888.provider.fake,
  code888.provider.transport,
  code888.provider.openai,
  code888.protocol,
  { 与 test_daemon 共用的夹具（TClient / Client* / PoolClientOpen /
    TAcceptCfg / ServeAcceptTask），不重复造第二套 }
  test_daemon_fixture;

const
  D37_GLOBAL_CAP = 16;   { D37 全局并发上限，与 C8 门测同源 }

{ ── 并发压力跑一轮：N 个 session 各一个 turn，采样池侧峰值 ── }
procedure RunWave(const AN: Int64; const ADelayMs: Int64;
  const APoolCap: Int64);
var
  Cfg: PAcceptCfg;
  Ctl: IThreadPool;
  Cs: array of TClient;
  SlowP: TFakeProvider;
  L: ITcpListener;
  S0, S1, S: TTurnStats;
  I, J: Int64;
  T0, Now, Deadline: Int64;
  PeakPending, PeakStarted, PeakRunning, PeakQueue: Int64;
  Admitted, Completed: Int64;
  Secs, Rps: Double;
  Shut: TClient;
  Home: string;
begin
  PeakPending := 0; PeakStarted := 0; PeakRunning := 0; PeakQueue := 0;

  SetConnMaxWorkers(APoolCap);
  SetConnMaxTurnWorkers(APoolCap);
  SlowP := nil;
  try
    Home := '/tmp/code888-bench-turn-' + IntToStr(GetTickCount64);
    GHome := Home;
    SlowP := TFakeProvider.Create('bench-turn');
    SlowP.SetDelayMs(ADelayMs);
    RegisterProvider('fake', SlowP);

    L := TcpListen('127.0.0.1', 0);
    New(Cfg);
    Cfg^.Listener := L;
    Cfg^.Home := Home;
    Ctl := CreateThreadPool(1);
    Ctl.SubmitDirect(Cfg, @ServeAcceptTask);
    TSleep.ForDuration(TDuration.FromMilliseconds(300));

    S0 := TurnStats;
    T0 := GetTickCount64;
    Deadline := T0 + 120000;

    { N 个连接，每个：建自己的 session + 异步发一个 turn（不等响应） }
    SetLength(Cs, AN);
    for I := 0 to AN - 1 do
    begin
      PoolClientOpen(Cs[I], L);
      ClientSend(Cs[I], '{"jsonrpc":"2.0","id":1,"method":"code888/session/create",' +
        '"params":{"id":"bs' + IntToStr(I) + '","root":"/tmp"}}');
      SendAsync(Cs[I], '{"jsonrpc":"2.0","id":2,"method":"code888/turn/run",' +
        '"params":{"sessionId":"bs' + IntToStr(I) + '","text":"hi"}}');
    end;

    { 采样：每 25ms 读一次 turn 池侧计数，取峰值 }
    while True do
    begin
      S := TurnStats;
      if S.PoolPending > PeakPending then PeakPending := S.PoolPending;
      if S.PoolStarted > PeakStarted then PeakStarted := S.PoolStarted;
      if S.Running > PeakRunning then PeakRunning := S.Running;
      if S.QueueDepth > PeakQueue then PeakQueue := S.QueueDepth;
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
    WriteLn('════════ 并发 turn 压测：N=' + IntToStr(AN) +
      '  fake 延迟=' + IntToStr(ADelayMs) + 'ms  注入池上限=' + IntToStr(APoolCap) +
      '（0=生产默认自适应）  D37 名义上限=' + IntToStr(D37_GLOBAL_CAP) + ' ════════');
    WriteLn('  发起 turn          : ' + IntToStr(AN));
    WriteLn('  实际准入(Submitted): ' + IntToStr(Admitted) +
      '   ← D37 挡住的 = ' + IntToStr(AN - Admitted));
    WriteLn('  完成(Completed)    : ' + IntToStr(Completed));
    WriteLn('  ── 池侧峰值 ──');
    WriteLn('  PoolPending 峰值   : ' + IntToStr(PeakPending) + '  (排队+执行中)');
    WriteLn('  PoolStarted 峰值   : ' + IntToStr(PeakStarted) + '  (实际并发上界)');
    WriteLn('  Running 峰值       : ' + IntToStr(PeakRunning));
    WriteLn('  QueueDepth 峰值    : ' + IntToStr(PeakQueue));
    WriteLn('  ── 吞吐与延迟 ──');
    WriteLn('  单 turn 最长耗时   : ' + IntToStr(S1.LatencyMaxMs) + 'ms');
    WriteLn('  墙钟               : ' + IntToStr(Round(Secs * 1000)) + 'ms');
    WriteLn('  吞吐               : ' + IntToStr(Round(Rps)) + ' turn/s');
    WriteLn;
    { 判读基于**实测**的池上界（PoolStarted 峰值），不预设任何常量。
      实测已证：D37 的 kSchedGlobalMaxRunning=16 在本路径上不生效（0 个被挡），
      真正的并发上界是 turn 池 worker 数。 }
    if Admitted < AN then
      WriteLn('  ⟂ ' + IntToStr(AN - Admitted) + ' 个 turn 被 D37 挡在准入之外 ⇒ ' +
        'D37 调度门成了硬瓶颈，异步 turn 该做')
    else if (PeakStarted > 0) and (AN > PeakStarted) then
      WriteLn('  ⟂ 实测池上界 ' + IntToStr(PeakStarted) + ' < 发起数 ' + IntToStr(AN) +
        ' ⇒ 超出部分排队，理论批次 ' + IntToStr((AN + PeakStarted - 1) div PeakStarted) +
        '，墙钟被并发上界而非 D37 限住 ⇒ 异步 turn（免线程）能直接吃掉这部分排队')
    else
      WriteLn('  ⟂ 发起数 ' + IntToStr(AN) + ' 未超实测池上界 ' + IntToStr(PeakStarted) +
        ' ⇒ 并发未排队，异步 turn 的收益只体现在线程占用上');

    for J := 0 to High(Cs) do if Cs[J].Conn <> nil then ClientClose(Cs[J]);
    TSleep.ForDuration(TDuration.FromMilliseconds(400));
    PoolClientOpen(Shut, L);
    ClientSend(Shut, '{"jsonrpc":"2.0","id":99,"method":"code888/control/shutdown"}');
    ClientClose(Shut);
    Ctl.WaitAllTimeout(20000000000);
  finally
    { provider 注册表没有注销 API（core 侧只提供 RegisterProvider）；bench 是
      一次性进程，跑完即退出，无需清理。 }
    SlowP := nil;
  end;
end;

{ ── TBench 快体（CI 门测）：turn 准入/可观测纯路径 ──
  重型 RunWave 走真实 daemon + 多连接，秒级波动大，不进 bench-check；
  此处三快体钉住 turn 路径的纯开销，输出 iters 行经 bench-check.sh 双层门：
  turn.Stats.snapshot（C7/C8 可观测快照：TurnStats 锁读一次取齐）；
  turn.Gate.acquire-release（同会话串行门：Acquire+Release 往返）；
  turn.Retry.always-fail（R-series T-PR7 恒败基线：非流整包恒 500 单次出站，
  尝试数 + 总耗时双钉，防悬挂/静默重试回归）。 }
procedure BenchTurnRetryAlwaysFail(const ACtx: IBenchContext); forward;
procedure BenchTurnStatsSnapshot(const ACtx: IBenchContext);
var
  I: Integer;
  S: TTurnStats;
  Acc: Int64;
begin
  Acc := 0;
  for I := 1 to 200 do
  begin
    S := TurnStats;
    Acc := Acc + S.Submitted + S.Completed + S.PoolPending + S.PoolStarted;
  end;
  BenchBlackBoxInt64(Acc);
  ACtx.SetBytes(200 * 64);
end;

procedure BenchTurnGateAcquireRelease(const ACtx: IBenchContext);
var
  G: TSessionGateTable;
  I: Integer;
begin
  G := TSessionGateTable.Create;
  try
    for I := 1 to 200 do
    begin
      G.Acquire('bench-turn-gate');
      G.Release('bench-turn-gate');
    end;
    BenchBlackBoxInt64(200);
  finally
    G.Free;
  end;
  ACtx.SetBytes(200 * 16);
end;

procedure BenchTurnRetryAlwaysFail(const ACtx: IBenchContext);
var
  P: TOpenAICompatProvider;
  Mock: TMockLLMTransport;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  I, Hops: Integer;
begin
  { 非流整包恒 500：适配器整包路径单次 RoundTrip（无头前泵——泵只在流式
    OpenSSE 路径；T-PR3 契约），每 iter 恰 1 出站。50 次恒败总耗时 ≈ 50×
    RoundTrip 纯开销；hop 数偏离 50 即静默重试/吞错回归。 }
  P := TOpenAICompatProvider.Create('bench-always-fail');
  try
    P.SetAPIKey('sk-bench');
    P.SetStream(False);
    Mock := TMockLLMTransport.Create;
    P.SetTransport(Mock);
    SetLength(Msgs, 1);
    Msgs[0] := MakeTextMessage('b', mrUser, 'hi');
    SetLength(Tools, 0);
    Hops := 0;
    for I := 1 to 50 do
    begin
      Mock.Clear;
      Mock.EnqueueResponse(500, 'boom', 'text/plain');
      try
        P.ChatCompletion(Msgs, Tools);
      except
        on E: ELLMError do
          ;
      end;
      Hops := Hops + Mock.RequestCount;
    end;
    BenchBlackBoxInt64(Hops);
    ACtx.SetBytes(50 * 1);
    if Hops <> 50 then
      raise Exception.Create('always-fail hops=' + IntToStr(Hops) + ' want 50');
  finally
    P.Free;
  end;
  { Mock 随 P 接口释放（test_provider 同纪律，此处禁 Mock.Free）。 }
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
  Suite := TBenchSuite.Create('turn');
  Suite
    .SetMinDuration(BenchMinDuration)
    .SetMinSamples(10)
    .DisableMemoryTracking
    .Add('turn.Stats.snapshot', @BenchTurnStatsSnapshot)
    .Add('turn.Gate.acquire-release', @BenchTurnGateAcquireRelease)
    .Add('turn.Retry.always-fail', @BenchTurnRetryAlwaysFail);
  Results := Suite.Run;
  DumpBenchStats(Results);
  Results := nil;
end;

{ RunWave 的绑定参数化内点（N=16 小波形：只记均时/吞吐，不断言阈值；
  与 RunWave 同判定口径，监听地址可配，拨号仍回环/LanDialHost 同源）。 }
procedure RunWaveLan(const ABind: string; const AN: Int64;
  const ADelayMs: Int64; const APoolCap: Int64); forward;

{ M14-L5-② T-X7：LAN 批次（回环基线 + CODE888_TEST_LAN_IP 在场加跑；
  缺席单回环轮零加时，与 C10 同形；只记均时/吞吐，不设硬阈值，结果落盘
  verify，不改 L4 阈值）。 }
procedure RunLanBatch;
var
  LanEnv: string;
  Batches, B: Integer;
  BindAddr: string;
begin
  LanEnv := Trim(GetEnvironmentVariable('CODE888_TEST_LAN_IP'));
  if LanEnv = '' then
    Batches := 1
  else
    Batches := 2;
  for B := 0 to Batches - 1 do
  begin
    if B = 0 then
      BindAddr := '127.0.0.1'
    else if LanEnv = '0.0.0.0' then
      BindAddr := '0.0.0.0'
    else
      BindAddr := LanEnv;
    WriteLn('lan batch ', B, ': bind=', BindAddr);
    RunWaveLan(BindAddr, 16, 300, 64);
  end;
end;

{ RunWave 的绑定参数化体（见上 forward 声明）。 }
procedure RunWaveLan(const ABind: string; const AN: Int64;
  const ADelayMs: Int64; const APoolCap: Int64);
var
  Cfg: PAcceptCfg;
  Ctl: IThreadPool;
  Cs: array of TClient;
  SlowP: TFakeProvider;
  L: ITcpListener;
  DialHost: string;
  I, J: Int64;
  T0: Int64;
  Secs, Rps: Double;
  Shut: TClient;
  Home: string;
begin
  Home := '/tmp/code888-bench-lan-' + IntToStr(GetTickCount64);
  SlowP := TFakeProvider.Create('bench-lan');
  try
    SlowP.SetDelayMs(ADelayMs);
    RegisterProvider('fake', SlowP);
    L := TcpListen(ABind, 0);
    New(Cfg);
    Cfg^.Listener := L;
    Cfg^.Home := Home;
    Ctl := CreateThreadPool(1);
    Ctl.SubmitDirect(Cfg, @ServeAcceptTask);
    TSleep.ForDuration(TDuration.FromMilliseconds(300));
    DialHost := ABind;
    if (ABind = '0.0.0.0') or (ABind = '') then
      DialHost := '127.0.0.1';
    SetLength(Cs, AN);
    T0 := GetTickCount64;
    for I := 0 to AN - 1 do
    begin
      PoolClientOpenAt(Cs[I], L, DialHost);
      ClientSend(Cs[I], '{"jsonrpc":"2.0","id":1,"method":"code888/session/create",' +
        '"params":{"id":"bl' + IntToStr(I) + '","root":"/tmp"}}');
      SendAsync(Cs[I], '{"jsonrpc":"2.0","id":2,"method":"code888/turn/run",' +
        '"params":{"sessionId":"bl' + IntToStr(I) + '","text":"hi"}}');
    end;
    for I := 0 to AN - 1 do
      ClientRecv(Cs[I]);
    Secs := (GetTickCount64 - T0) / 1000.0;
    if Secs > 0 then Rps := AN / Secs else Rps := 0;
    WriteLn('  lan bind=', ABind, ' dial=', DialHost,
      ' N=', AN, ' wall=', Round(Secs * 1000), 'ms rps=', Round(Rps));
    for J := 0 to High(Cs) do if Cs[J].Conn <> nil then ClientClose(Cs[J]);
    TSleep.ForDuration(TDuration.FromMilliseconds(200));
    PoolClientOpen(Shut, L);
    ClientSend(Shut, '{"jsonrpc":"2.0","id":99,"method":"code888/control/shutdown"}');
    ClientClose(Shut);
    Ctl.WaitAllTimeout(20000000000);
  finally
    SlowP := nil;
  end;
end;

{ 注意：0 是**有效取值**（池上限 0 = 生产默认自适应），不能当成「未设置」。
  早先的写法把 '0' 排除在外，导致 BENCH_TURN_POOL=0 静默回退到默认 64，
  测出来的「生产默认」其实是注入了 64 的结果。 }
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

var
  N, DelayMs, PoolCap: Int64;
begin
  { BENCH_FAST=1（bench-check）：跳过秒级重型波形，只跑 TBench 快体；
    手动跑（无此变量）：重型波形 + 快体全量。 }
  if BenchFastOnly then
  begin
    WriteLn('bench_turn fast mode: heavy wave skipped, TBench suite only');
    RunBenchSuite;
    WriteLn;
  end
  else
  begin
    N := ArgInt('BENCH_TURN_N', 64);
    DelayMs := ArgInt('BENCH_TURN_DELAY_MS', 300);
    PoolCap := ArgInt('BENCH_TURN_POOL', 64);

    RunWave(N, DelayMs, PoolCap);
    RunLanBatch;
    RunBenchSuite;
    WriteLn;
  end;
end.
