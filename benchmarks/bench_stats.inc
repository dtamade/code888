{ T-17 共享标定出口（include 片段，不含被测逻辑）：
  显式消费 IBenchResults 的跨样本统计（median/P95/P99/mean/samples/iters），
  输出 `BENCHSTAT <name> ...` 行供 scripts/bench-check.sh 的回归门/标定表读取。
  控制台默认行只有跨样本均值；中位数/P99 必须经本出口，避免均值标定。
  用法（程序 uses 段含 nextpas.core.bench + bench.base 后）：
    Results := Suite.Run;
    DumpBenchStats(Results);
  负向校验：BENCH_INJECT_DEGRADE=<factor> 仅把输出统计乘以系数（测试专用，
  不触碰被测逻辑）；scripts/bench-check-selftest.sh 用它证明每条阈值有牙。 }
procedure DumpBenchStats(const AResults: IBenchResults);
var
  Arr: TBenchResultArray;
  I: Integer;
  LFactor: Double;
begin
  if AResults = nil then
    Exit;
  LFactor := StrToFloatDef(GetEnvironmentVariable('BENCH_INJECT_DEGRADE'), 1.0);
  if (LFactor <= 0) or (LFactor = 1.0) then
    LFactor := 1.0
  else
    WriteLn('BENCH-INJECT degrade=', LFactor:0:3, ' (test-only; stats scaled)');
  Arr := AResults.GetExecuted;
  for I := 0 to High(Arr) do
    WriteLn('BENCHSTAT ', Arr[I].Name,
      ' median_us=', Arr[I].Median / 1000 * LFactor:0:3,
      ' p95_us=', Arr[I].P95 / 1000 * LFactor:0:3,
      ' p99_us=', Arr[I].P99 / 1000 * LFactor:0:3,
      ' mean_us=', Arr[I].NsPerOp / 1000 * LFactor:0:3,
      ' samples=', Arr[I].SampleCount,
      ' iters=', Arr[I].Iterations);
end;
