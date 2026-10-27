program bench_session_index;
{**
 * Y-T6 session 十万行 bench（nextpas.core.bench 单源）。
 * 三行：分页首面 50 定位 / 检索 50 帽 / 事件分页。
 * 夹具运行时 TempDir 自建（100k slim index.json + 100k 行 index.jsonl +
 * 100k 行 WAL 各一），复现脚本见 benchmarks/session/gen_100k.sh（同形）。
 * 只进 bench-check 重门，不进轻门。
 *
 * 诚实注记（skeptic 对账 2026-10-14）：
 * - slim 形（id/title/counts/updated_at/hidden）100k 条约 14MB，低于 core
 *   JSON DOM 16MB 上限，故 index.json 兼容路可解析；全形 meta 约 36MB，
 *   恒解析失败（见 CONTRACT §6.2.1），本夹具不用全形写 index.json。
 * - index.jsonl 建时直写（与 index.json 同条目同序，#10 连接无尾换行，
 *   S2 写盘约定），故量测迭代从不触发 backfill/rebuild 彩票。
 * - CheckFixture 兼作 warmup；完整性门（前后 jsonl 行数 + 终态 ranked 非空，
 *   失败即 Halt(2)）确保量测的永远是 100k 真库：读侧重建会以空真源覆写
 *   双文件（本夹具无会话目录），旧 34µs/op 即此种空库读数，不可复现。
 * - list/events 两行量测真流式（首面仅扫 ~51 行）；find 行 = 生产查找路径
 *   （T-15 接活后 TrySessionFindBrief 索引分支同一调用：SessionIndexFindRanked
 *   = 边车单遍 + 行级预筛 + 候选帽 200 + 打分 + 50 帽），旧全解析慢路已退出
 *   生产调用链，仅门测直驱 SessionIndexFind 保留无界语义。
 * - BENCHSTAT 行显式消费 IBenchResults（T-17 标定口径：跨样本中位数 /
 *   P95 / P99，单位 µs/op）；bench-check 仍解析既有 iters 行，格式零改。
 *}

{$mode objfpc}{$H+}
{$modeswitch advancedrecords}

uses
  {$ifdef unix}
  nextpas.core.thread.init,
  {$endif}
  nextpas.core.text.conv,
  nextpas.core.base,
  nextpas.core.exception,
  nextpas.core.bench,
  nextpas.core.bench.base,
  nextpas.core.time.base,
  nextpas.core.os.env,
  nextpas.core.fs,
  nextpas.core.path,
  nextpas.core.bytes.ops,
  nextpas.core.encoding,
  nextpas.core.json.builder,
  code888.session,
  code888.session.core,
  code888.session.index;

const
  kBenchSessions = 100000;
  kBenchWalLines = 100000;
  kBenchPage = 50;

var
  GHome: string;
  GWKey: string;
  GEventSid: string;
  GSuite: IBenchSuite;
  GResults: IBenchResults;

{ 采样窗口（ms）：BENCH_MIN_MS 环境覆盖（与 bench_phase1/bench_tui 同旋钮；
  缺省/非法 → 100ms 旧行为）。 }
function BenchMinDuration: TDuration;
var
  Ms: Int64;
begin
  if TryStrToInt64(GetEnvironmentVariable('BENCH_MIN_MS'), Ms) and (Ms >= 1) then
    Result := TDuration.FromMilliseconds(Ms)
  else
    Result := TDuration.FromMilliseconds(100);
end;

{ 有界门：套件级 filter/timeout/max-iters/min-samples 全部经环境直通。
  TBenchSuite.Create 用 Runner.Create（读 env），但 Run 时以套件 FFilter
  覆盖 Runner 的 env filter，故此处必须显式 SetFilter 回 env 值，
  否则 NEXTPAS_BENCH_FILTER 无效（2026-10-14 实测：不过滤即全量 3 行，
  find 全解析行直接跑飞 3h+）。缺省即全量无界（旧行为）。 }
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
    Result := 10;
end;

function Pad6(N: Integer): string;
var
  S: string;
  I: Integer;
begin
  S := IntToStr(N);
  for I := System.Length(S) + 1 to 6 do
    S := '0' + S;
  Result := S;
end;

{ 运行时夹具：TempDir 独占目录 + 100k index.json（MetaToJSON 直装，不建 100k 目录）
  + 单会话 100k 行 WAL（EventListPaged 只读 raw 行，不校验 JSON）。 }
{ 运行时夹具：TempDir 独占目录 + 100k index.json + 单会话 100k 行 WAL。
  index.json 条目为 slim 形（id/title/updated_at/event/message/hidden 六键；
  缺键读侧安全回落空值，见 TryMetaFromJSON；ListPaged/FindRanked 仅消费
  Id/Title/UpdatedAt/Hidden，谓词与生产同）。
  slim 原因（诚实注记）：core JSON DOM 解析硬上限 16MB
 （nextpas.core.json.parser.pas）；全形 meta（~360B/条）100k 条约 36MB，
  恒解析失败 → 健康 Stale → 读侧重建，全形 100k 单 index.json 不可用
  （见 CONTRACT §6.2.1 十万行注记）；slim 条（~140B）100k 条约 14MB，
  n=100k 算法行为真实（全量扫/逐条重解析/keyset 切片/200 预排帽），
  常数项小于生产，阈值只挡 O(n2)/分配爆炸，不断言跨机 wall-clock。 }
procedure MakeBenchFixture;
var
  IdxDir, IdxPath, JsonlPath, EvDir, EvPath: string;
  B: IJsonBuilder;
  I: Integer;
  WAL, JL, JLChunk, Entry: string;
  Line: string;
begin
  GHome := nextpas.core.fs.TempDir('', 'code888_bench_sess100k');
  GWKey := 'benchwkey';
  GEventSid := 's-bench-events-001';
  IdxDir := nextpas.core.fs.PathJoin([GHome, 'sessions', GWKey]);
  nextpas.core.fs.MkdirAll(IdxDir);
  EvDir := SessionPersistPath(GHome, GWKey, GEventSid);
  nextpas.core.fs.MkdirAll(EvDir);
  B := JsonBuilder(1024);
  B.BeginObject;
  B.Key('version');
  B.Int(1);
  B.Key('entries');
  B.BeginArray;
  JL := '';
  JLChunk := '';
  for I := 0 to kBenchSessions - 1 do
  begin
    { 标题仅 [a-z0-9 ]，手拼 JSON 无需转义；每 100 条一条 alpha 命中。 }
    if (I mod 100) = 0 then
      Line := 'benchmark alpha target ' + IntToStr(I)
    else
      Line := 'bench note ' + IntToStr(I);
    { UpdatedAt 字符串降序可比：前缀同形 + 6 位零填充倒序。 }
    Entry := '{"id":"s-bench-' + Pad6(I) + '","title":"' + Line +
      '","event_count":1,"message_count":1,"updated_at":"2026-10-14T00:00:00.' +
      Pad6(kBenchSessions - I) + '","hidden":false}';
    B.RawJson(Entry);
    { jsonl 与 json 同条目同序（#10 连接、无尾换行，S2 写盘约定），建时直写。 }
    JLChunk := JLChunk + Entry + #10;
    if (I mod 1000) = 999 then
    begin
      JL := JL + JLChunk;
      JLChunk := '';
    end;
  end;
  JL := JL + JLChunk;
  if (System.Length(JL) > 0) and (JL[System.Length(JL)] = #10) then
    System.SetLength(JL, System.Length(JL) - 1);
  B.EndArray;
  B.EndObject;
  IdxPath := nextpas.core.fs.PathJoin([IdxDir, 'index.json']);
  nextpas.core.fs.WriteAtomic(IdxPath, StringToBytes(B.ToString));
  B := nil;
  JsonlPath := nextpas.core.fs.PathJoin([IdxDir, 'index.jsonl']);
  nextpas.core.fs.WriteAtomic(JsonlPath, StringToBytes(JL));
  JL := '';
  JLChunk := '';
  { WAL 分块装配（1000 行一块，防逐行拼接 O(n2)；行内仅 [a-z0-9 ] 安全字符）。 }
  WAL := '';
  Line := '';
  for I := 1 to kBenchWalLines do
  begin
    Line := Line + '{"seq":' + IntToStr(I) +
      ',"kind":"user","text":"bench event line ' + IntToStr(I) +
      ' payload padding abcdefghijklmnopqrstuvwxyz"}' + #10;
    if (I mod 1000) = 0 then
    begin
      WAL := WAL + Line;
      Line := '';
    end;
  end;
  WAL := WAL + Line;
  EvPath := nextpas.core.fs.PathJoin([EvDir, 'events.jsonl']);
  nextpas.core.fs.WriteFileText(EvPath, WAL);
end;

{ 完整性门：jsonl 原始行数（不解析，快扫）。读侧重建会以空真源覆写双文件，
  行数偏离即夹具已毁，量测数不可信，立即 Halt(2)。 }
function JsonlLineCount: Integer;
var
  Scanner: IScanner;
begin
  Result := 0;
  try
    Scanner := ScanFileLines(nextpas.core.fs.PathJoin(
      [GHome, 'sessions', GWKey, 'index.jsonl']));
  except
    on E: Exception do
      Exit;
  end;
  try
    while Scanner.Scan do
      Inc(Result);
  except
    on E: Exception do
      { 保持已计数值，交由调用方判等 };
  end;
end;

procedure CheckFixture;
var
  Next: string;
  More: Boolean;
  List: TSessionMetaArray;
  Ranked: TSessionMetaArray;
  Lines: TStringArray;
  NextSeq: Int64;
begin
  List := SessionIndexListPaged(GHome, GWKey, kBenchPage, '', Next, More, False);
  if System.Length(List) <> kBenchPage then
  begin
    WriteLn('bench-session fixture FAIL: list len=', System.Length(List), ' want ', kBenchPage);
    Halt(2);
  end;
  if not More then
  begin
    WriteLn('bench-session fixture FAIL: list more=false want true');
    Halt(2);
  end;
  Ranked := SessionIndexFindRanked(GHome, GWKey, 'alpha', False);
  if System.Length(Ranked) = 0 then
  begin
    WriteLn('bench-session fixture FAIL: ranked empty');
    Halt(2);
  end;
  Lines := SessionEventListPaged(GHome, GWKey, GEventSid, 0, kBenchPage, NextSeq, More);
  if System.Length(Lines) <> kBenchPage then
  begin
    WriteLn('bench-session fixture FAIL: events len=', System.Length(Lines), ' want ', kBenchPage);
    Halt(2);
  end;
  if not More then
  begin
    WriteLn('bench-session fixture FAIL: events more=false want true');
    Halt(2);
  end;
  { warmup 兼门：首面调用已走 jsonl 首选路；建后行数必须恰 100k，
    否则后继量测无意义。 }
  if JsonlLineCount <> kBenchSessions then
  begin
    WriteLn('bench-session fixture FAIL: jsonl lines=', JsonlLineCount,
      ' want ', kBenchSessions);
    Halt(2);
  end;
end;

{ 分页首面 50 条定位：keyset 首面，limit+1 探边。 }
procedure BenchListPaged50(const ACtx: IBenchContext);
var
  Next: string;
  More: Boolean;
  List: TSessionMetaArray;
begin
  List := SessionIndexListPaged(GHome, GWKey, kBenchPage, '', Next, More, False);
  BenchBlackBoxInt64(System.Length(List) + Ord(More) + System.Length(Next));
  ACtx.SetBytes(kBenchPage * 256);
end;

{ 检索 50 帽：同召回集 + 打分降序 + 50 帽，query 命中约 1% 文档。 }
procedure BenchFindRanked(const ACtx: IBenchContext);
var
  Ranked: TSessionMetaArray;
begin
  Ranked := SessionIndexFindRanked(GHome, GWKey, 'alpha', False);
  BenchBlackBoxInt64(System.Length(Ranked));
  ACtx.SetBytes(kBenchPage * 256);
end;

{ 事件分页：afterSeq 追尾 + limit+1 早停，不整文读。 }
procedure BenchEventsScanPaged(const ACtx: IBenchContext);
var
  Lines: TStringArray;
  NextSeq: Int64;
  More: Boolean;
begin
  Lines := SessionEventListPaged(GHome, GWKey, GEventSid, 0, kBenchPage, NextSeq, More);
  BenchBlackBoxInt64(System.Length(Lines) + NextSeq + Ord(More));
  ACtx.SetBytes(kBenchPage * 128);
end;

{ 标定/门禁共用统计出口（T-17 口径）：IBenchResults 的跨样本中位数 /
  P95 / P99 显式打印，单位 µs/op；控制台既有 iters 行格式零改
 （bench-check.sh 仍按 `<name> N iters X <unit>/op …` 解析）。 }
procedure DumpBenchStats(const AResults: IBenchResults);
var
  Arr: TBenchResultArray;
  I: Integer;
begin
  if AResults = nil then
    Exit;
  Arr := AResults.GetExecuted;
  for I := 0 to High(Arr) do
    WriteLn('BENCHSTAT ', Arr[I].Name,
      ' median_us=', FloatToStrF(Arr[I].Median / 1000, 3),
      ' p95_us=', FloatToStrF(Arr[I].P95 / 1000, 3),
      ' p99_us=', FloatToStrF(Arr[I].P99 / 1000, 3),
      ' mean_us=', FloatToStrF(Arr[I].NsPerOp / 1000, 3),
      ' samples=', Arr[I].SampleCount,
      ' iters=', Arr[I].Iterations);
end;

var
  Ranked: TSessionMetaArray;

begin
  MakeBenchFixture;
  try
    CheckFixture;
    GSuite := TBenchSuite.Create('session-index');
    GSuite
      .SetMinDuration(BenchMinDuration)
      .SetMinSamples(BenchMinSamples)
      .SetMaxIterations(BenchMaxIters)
      .SetWarmupIters(0)
      .SetFilter(BenchFilter)
      .SetTimeout(BenchTimeout)
      .DisableMemoryTracking
      .Add('session.Index.list-100k-paged-50', @BenchListPaged50)
      .Add('session.Index.find-100k-ranked', @BenchFindRanked)
      .Add('session.Events.scan-100k-paged', @BenchEventsScanPaged);
    GResults := GSuite.Run;
    DumpBenchStats(GResults);
    GResults := nil;
    { 终态完整性门：量测期间任何一次读侧重建都会以空真源覆写双文件；
      jsonl 行数偏离即本次输出作废。终态 ranked 非空兼证 index.json 未毁
      （find 行走 json 兼容路）。 }
    if JsonlLineCount <> kBenchSessions then
    begin
      WriteLn('bench-session FAIL: fixture clobbered, jsonl lines=',
        JsonlLineCount, ' want ', kBenchSessions);
      Halt(2);
    end;
    Ranked := SessionIndexFindRanked(GHome, GWKey, 'alpha', False);
    if System.Length(Ranked) = 0 then
    begin
      WriteLn('bench-session FAIL: post-run ranked empty (index.json clobbered)');
      Halt(2);
    end;
    WriteLn('bench-session fixture intact: jsonl lines=', kBenchSessions,
      ' post-run ranked=', System.Length(Ranked));
  finally
    if GHome <> '' then
      nextpas.core.fs.RemoveAll(GHome);
  end;
end.
