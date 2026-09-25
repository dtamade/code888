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
    .Add('sched.Flock.read-write', @BenchFlockReadWrite);
  GResults := GSuite.Run;
  GResults := nil;
end.
