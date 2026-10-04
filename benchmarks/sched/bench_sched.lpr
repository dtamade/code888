program bench_sched;
{**
 * 并发调度专项基准 — nextpas.core.bench（快跑，无 git 夹具）。
 * 与 bench_phase1.lpr 同函数体（sched.Decide.50-agents /
 * sched.Gate.fast-path / sched.Gate.burst-50 / sched.Flock.read-write），
 * 供多轮采样快速取数；回归门仍以 bench_phase1 输出为准。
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
  nextpas.core.bench,
  nextpas.core.time.base,
  nextpas.core.bench.base,
  nextpas.core.fs,
  nextpas.core.text.conv,
  nextpas.core.thread,
  nextpas.core.thread.intf,
  nextpas.core.sync,
  code888.runtime.sched,
  code888.runtime.pool,
  code888.server.gate,
  code888.tools.flock;

var
  GSuite: IBenchSuite;
  GResults: IBenchResults;

procedure BenchSchedDecide50(const ACtx: IBenchContext);
var
  L: TSchedLimits;
  I, Running, Queued: Integer;
  D: TSchedDecision;
begin
  L := DefaultSchedLimits;
  Running := 0;
  Queued := 0;
  for I := 1 to 50 do
  begin
    D := SchedDecide(L, scAgent, Running, Queued, Running, Queued, False);
    if D = sdRun then
      Inc(Running)
    else if D = sdQueue then
      Inc(Queued);
  end;
  if (Running <> 8) or (Queued <> 42) then
    raise Exception.Create('sched bench: 50 agents must enter 8 run 42 queue');
  BenchBlackBoxInt64(Running * 1000 + Queued);
  ACtx.SetBytes(50 * 8);
end;

procedure BenchSchedGateFast(const ACtx: IBenchContext);
var
  G: TSchedGate;
  I: Integer;
  Reason: string;
begin
  G := TSchedGate.Create(DefaultSchedLimits);
  try
    for I := 1 to 200 do
    begin
      if G.TryEnter(scFile, 1, Reason) <> sdRun then
        raise Exception.Create('sched bench: file lane must admit');
      G.Leave(scFile, 1);
    end;
    BenchBlackBoxInt64(200);
  finally
    G.Free;
  end;
  ACtx.SetBytes(200 * 8);
end;

type
  PBenchBurstCtx = ^TBenchBurstCtx;
  TBenchBurstCtx = record
    Gate: TSchedGate;
  end;

procedure BenchBurstProc(AData: Pointer);
var
  C: PBenchBurstCtx;
  Reason: string;
begin
  C := PBenchBurstCtx(AData);
  if C^.Gate.Enter(scAgent, 1, 30000, nil, Reason) = sdRun then
    C^.Gate.Leave(scAgent, 1);
end;

procedure BenchSchedGateBurst50(const ACtx: IBenchContext);
var
  G: TSchedGate;
  Pool: IThreadPool;
  Ctx: TBenchBurstCtx;
  I: Integer;
  R, Q, P: Integer;
begin
  G := TSchedGate.Create(DefaultSchedLimits);
  Pool := ThreadPool(50);
  Ctx.Gate := G;
  try
    for I := 1 to 50 do
      Pool.SubmitDirect(@Ctx, @BenchBurstProc);
    Pool.WaitAll;
    Pool.Shutdown;
    Pool := nil;
    G.SnapshotChannel(scAgent, R, Q, P);
    if (R <> 0) or (Q <> 0) then
      raise Exception.Create('sched bench: gate must drain');
    if P > 8 then
      raise Exception.Create('sched bench: peak must stay within agent cap');
    BenchBlackBoxInt64(P);
  finally
    Ctx.Gate := nil;
    G.Free;
  end;
  ACtx.SetBytes(50 * 8);
end;

procedure BenchFlockReadWrite(const ACtx: IBenchContext);
var
  Tbl: TPathLockTable;
  I: Integer;
  Reason: string;
begin
  Tbl := TPathLockTable.Create;
  try
    for I := 1 to 200 do
    begin
      if Tbl.TryAcquire('/bench/same.txt', plmRead, Reason) <> pldHold then
        raise Exception.Create('flock bench: read must hold');
      if Tbl.TryAcquire('/bench/same.txt', plmRead, Reason) <> pldHold then
        raise Exception.Create('flock bench: second read must share');
      Tbl.Release('/bench/same.txt', plmRead);
      Tbl.Release('/bench/same.txt', plmRead);
      if Tbl.TryAcquire('/bench/other.txt', plmWrite, Reason) <> pldHold then
        raise Exception.Create('flock bench: other path must hold');
      Tbl.Release('/bench/other.txt', plmWrite);
    end;
    BenchBlackBoxInt64(200);
  finally
    Tbl.Free;
  end;
  ACtx.SetBytes(200 * 16);
end;

type
  PBenchComboCtx = ^TBenchComboCtx;
  TBenchComboCtx = record
    Gate: TSchedGate;
    Gates: TSessionGateTable;
    SessionId: string;
  end;

procedure BenchComboProc(AData: Pointer);
var
  C: PBenchComboCtx;
  Reason: string;
begin
  C := PBenchComboCtx(AData);
  { 同会话串行（server gate）+ 跨会话全局准入（sched 门 agent lane） }
  C^.Gates.Acquire(C^.SessionId);
  try
    if C^.Gate.Enter(scAgent, 1, 30000, nil, Reason) = sdRun then
      C^.Gate.Leave(scAgent, 1);
  finally
    C^.Gates.Release(C^.SessionId);
  end;
end;

{ ── 端到端组合（E4/C1 门面；4 会话 × 2 turn 真并发，峰值 ≤ agent 帽） ──
  server gate FIFO（同会话串行）× sched 门（跨会话全局峰值收敛）；
  生产侧 turn 线程是调用方池任务，会话本身不起线程。
  功能门：8 作业全完成 + 峰值 ≤8 + 排空零残留，失败即 raise。 }
procedure BenchServerGateSchedCombo(const ACtx: IBenchContext);
var
  G: TSchedGate;
  Gates: TSessionGateTable;
  Pool: IThreadPool;
  Jobs: array[0..7] of TBenchComboCtx;
  I: Integer;
  R, Q, P: Integer;
begin
  G := TSchedGate.Create(DefaultSchedLimits);
  Gates := TSessionGateTable.Create;
  Pool := ThreadPool(8);
  try
    for I := 0 to 7 do
    begin
      Jobs[I].Gate := G;
      Jobs[I].Gates := Gates;
      Jobs[I].SessionId := 'ms-' + IntToStr(I div 2);
      Pool.SubmitDirect(@Jobs[I], @BenchComboProc);
    end;
    Pool.WaitAll;
    Pool.Shutdown;
    Pool := nil;
    G.SnapshotChannel(scAgent, R, Q, P);
    if (R <> 0) or (Q <> 0) then
      raise Exception.Create('combo bench: sched gate must drain');
    if P > 8 then
      raise Exception.Create('combo bench: peak must stay within agent cap');
    BenchBlackBoxInt64(P * 1000 + 8);
  finally
    Gates.Free;
    G.Free;
  end;
  ACtx.SetBytes(8 * 16);
end;

{ ── T6 poolReuse（注册表聚合快照读数开销；快体） ──
  建池 + 2 任务 + 快照一次取齐；功能门：快照名/峰值/命中/排空四断言。
  池任务 nop 需独立 proc，见 PoolReuseNopProc。 }
procedure PoolReuseNopProc(AData: Pointer);
begin
end;

procedure BenchPoolReuseSnap(const ACtx: IBenchContext);
var
  Reg: TPoolRegistry;
  Pool: IThreadPool;
  Snap: TPoolSnap;
begin
  Reg := TPoolRegistry.Create;
  try
    Pool := Reg.RegisterPool('bench:reuse', 2, plcTurn);
    Reg.NoteTask('bench:reuse');
    Reg.NoteTask('bench:reuse');
    Pool.SubmitDirect(nil, @PoolReuseNopProc);
    Pool.WaitAll;
    Reg.Snapshot('bench:reuse', Snap);
    if Snap.Name <> 'bench:reuse' then
      raise Exception.Create('poolReuse bench: snap name');
    if Snap.MaxWorkers <> 2 then
      raise Exception.Create('poolReuse bench: snap cap');
    if (Snap.HitRate < 0) or (Snap.HitRate > 1.0) then
      raise Exception.Create('poolReuse bench: hit rate range');
    if Snap.DrainLeft <> 0 then
      raise Exception.Create('poolReuse bench: drain residue');
    BenchBlackBoxInt64(Trunc(Snap.HitRate * 1000) + Snap.Peak);
  finally
    Reg.Free;
  end;
  ACtx.SetBytes(2 * 16);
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

begin
  GSuite := TBenchSuite.Create('sched');
  GSuite
    .SetMinDuration(BenchMinDuration)
    .SetMinSamples(10)
    .DisableMemoryTracking
    .Add('sched.Decide.50-agents', @BenchSchedDecide50)
    .Add('sched.Gate.fast-path', @BenchSchedGateFast)
    .Add('sched.Gate.burst-50', @BenchSchedGateBurst50)
    .Add('sched.Flock.read-write', @BenchFlockReadWrite)
    .Add('server.MultiSession.gate-combo', @BenchServerGateSchedCombo)
    .Add('sched.Pool.poolReuse', @BenchPoolReuseSnap);
  GResults := GSuite.Run;
  GResults := nil;
end.
