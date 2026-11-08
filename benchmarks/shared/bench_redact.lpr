program bench_redact;
{**
 * R937 外发脱敏扫描基准（nextpas.core.bench 单源；禁手写计时器）。
 *
 * 用途：量测 `shared.redact.SanitizeText` 在「干净文本」（最坏路径——
 * 每个未跳过字符都进 vendor 前缀判定、每个词都进 secret-key 查表）与
 * 「含密钥文本」上的吞吐，作为 R937 三处词首快门的回归证据。
 *
 * 语料确定性：与活会话 events.jsonl 同形的 JSON 行拼接，固定 8192 行；
 * 无时钟/随机数，逐次运行逐字节相同。clean 语料不含任何密钥，
 * SanitizeText 必须返回同一引用（ACount=0）——终态完整性门钉住，
 * 防止基准退化成「脱敏路径的偶发快返」而虚高。
 *
 * 输出：core.bench 表格 + `BENCHSTAT <name> ...`（benchmarks/bench_stats.inc
 * 单源）；scripts/bench-check.sh 可读。
 * 用法：make bench-redact BENCH_MIN_MS=200
 *}

{$I nextpas.core.settings.inc}

uses
  {$ifdef unix}
  nextpas.core.thread.init,
  {$endif}
  nextpas.core.base,
  nextpas.core.text.conv,
  nextpas.core.bench,
  nextpas.core.bench.base,
  nextpas.core.time.base,
  nextpas.core.os.env,
  code888.shared.redact;

const
  kLines = 8192;

var
  GClean: string;
  GMixed: string;
  GSuite: IBenchSuite;
  GResults: IBenchResults;
  GOut: string;
  GN: Integer;

{$I ../bench_stats.inc}

function BenchMinDuration: TDuration;
var
  Ms: Int64;
begin
  if TryStrToInt64(GetEnvironmentVariable('BENCH_MIN_MS'), Ms) and (Ms >= 1) then
    Result := TDuration.FromMilliseconds(Ms)
  else
    Result := TDuration.FromMilliseconds(100);
end;

function BenchFilter: string;
begin
  Result := GetEnvironmentVariable('NEXTPAS_BENCH_FILTER');
end;

function BenchTimeout: TDuration;
var
  Ms: Int64;
begin
  if TryStrToInt64(GetEnvironmentVariable('NEXTPAS_BENCH_TIMEOUT'), Ms) and (Ms > 0) then
    Result := TDuration.FromMilliseconds(Ms)
  else
    Result := TDuration.FromMilliseconds(0);
end;

function BenchMaxIters: Int64;
var
  N: Int64;
begin
  if TryStrToInt64(GetEnvironmentVariable('NEXTPAS_BENCH_MAX_ITERS'), N) and (N >= 100) then
    Result := N
  else
    Result := 100;
end;

function BenchMinSamples: Integer;
var
  N: Int64;
begin
  if TryStrToInt64(GetEnvironmentVariable('NEXTPAS_BENCH_MIN_SAMPLES'), N) and (N >= 1) then
    Result := Integer(N)
  else
    Result := 5;
end;

procedure MakeFixture;
var
  I: Integer;
  Line: string;
begin
  GClean := '';
  GMixed := '';
  for I := 1 to kLines do
  begin
    Line := '{"id":"ev-' + IntToStr(I) +
      '","kind":"message_appended","payload":{"role":"user","text":"' +
      'the quick brown fox jumps over the lazy dog 0123456789 abcdefghijklmnopqrstuvwxyz' +
      '"}}' + #10;
    GClean := GClean + Line;
    if (I mod 512) = 0 then
      GMixed := GMixed + '{"api_key":"sk-proj-abcdefghijklmnopqrstuvwx",' +
        '"url":"https://user:pw@example.com/x?access_token=tok&user=bob"}' + #10
    else
      GMixed := GMixed + Line;
  end;
end;

procedure BenchClean(const ACtx: IBenchContext);
begin
  GOut := SanitizeText(GClean, GN);
  BenchBlackBoxInt64(System.Length(GOut) + GN);
  ACtx.SetBytes(System.Length(GClean));
end;

procedure BenchMixed(const ACtx: IBenchContext);
begin
  GOut := SanitizeText(GMixed, GN);
  BenchBlackBoxInt64(System.Length(GOut) + GN);
  ACtx.SetBytes(System.Length(GMixed));
end;

begin
  MakeFixture;
  { 终态完整性门：干净语料零脱敏且逐字节相同（引用计数快返）。 }
  GOut := SanitizeText(GClean, GN);
  if (GN <> 0) or (GOut <> GClean) then
  begin
    WriteLn('bench-redact FAIL: clean fixture unexpectedly redacted n=', GN);
    Halt(2);
  end;
  GOut := SanitizeText(GMixed, GN);
  if GN = 0 then
  begin
    WriteLn('bench-redact FAIL: mixed fixture not redacted');
    Halt(2);
  end;
  GSuite := TBenchSuite.Create('shared-redact');
  GSuite
    .SetMinDuration(BenchMinDuration)
    .SetMinSamples(BenchMinSamples)
    .SetMaxIterations(BenchMaxIters)
    .SetWarmupIters(0)
    .SetFilter(BenchFilter)
    .SetTimeout(BenchTimeout)
    .DisableMemoryTracking
    .Add('shared.redact.clean-1m3b', @BenchClean)
    .Add('shared.redact.mixed-1m3b', @BenchMixed);
  GResults := GSuite.Run;
  DumpBenchStats(GResults);
  GResults := nil;
  WriteLn('bench-redact fixture intact: clean bytes=', System.Length(GClean),
    ' mixed bytes=', System.Length(GMixed), ' mixed redactions>=1');
end.
