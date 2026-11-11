program bench_session_open;
{**
 * T-16a 会话打开基准（nextpas.core.bench 单源）：冷开 + 追加重开。
 *
 * 量测对象（两者都是「本进程从未打开过的会话目录」）：
 *   session.open.cold/<size>            冷全开：LoadSession 一次（无 in-process 缓存可用）
 *   session.open.append-reopen/<size>   追加重开：同名目录先经真实写路径追加 1 条
 *                                       message_appended（RecordMessage + FlushPersist），
 *                                       再整体重开
 * 夹具：benchmarks/session/fixtures/session-<size>.jsonl（gen_session_fixture.lpr 生成；
 * 缺夹具即 fail-closed 提示跑 run_bench_open.sh，本 bench 不自行生成）。
 *
 * 量测口径（与 T-11 验收口径一致，见 docs/remediation.md §T-11）：
 *   - 每次采样 = 一次打开（iters ≡ 1）；样本数由 NEXTPAS_BENCH_MIN_SAMPLES 控制
 *     （框架对校准起点有 `Min(100, MaxIterations)` 与 `LIters<100 → 100` 地板，
 *     故 in-iters 降不到 1 以下，成本只能靠样本数收——本 bench 显式
 *     SetMaxIterations(1) 让校准首轮即 Break 在 1，且样本数下限硬卡 5）。
 *   - 每样本先复制一份夹具到独立会话目录（CopyFile）再计时；复制/追加/释放
 *     都在 IBenchContext.StopTimer/StartTimer 之间完成，不计入被测时间；累计耗时
 *     在 ENV prep_total_ms 行如实上报（非零即知有未计入成本）。
 *   - CPU 口径（T-11 反回归门）：每样本在**与墙钟同界**处读 /proc/self/stat 第 14/15
 *     字段（utime/stime，tick）取差 = 本样本的进程 CPU 毫秒（prep 在两界之外，不计入）。
 *     Linux x86-64 USER_HZ 恒为 100（内核 ABI 固定，与 CONFIG_HZ 无关），故 1 tick = 10 ms；
 *     该假设随 ENV 行 `hz=100` 落盘，改内核口径即需同步改 kUserHz。CPU 时间与同机
 *     44 核负载无关，是反回归门的可比量（墙钟受 loadavg ~20 干扰）。core 无 CPU
 *     时间门面（procinfo 只有 RSS），故直读 procfs 单源。
 *   - 夹具复制自同机已有文件 → 页缓存天然温热；冷开语义 = 「本进程未打开过」，
 *     不是「磁盘冷读」。baseline 与 T-11 用同一 harness、同一口径，可比。
 *   - 框架旋钮全部经环境直通并打印：NEXTPAS_BENCH_MIN_SAMPLES（5..64，缺省 5）、
 *     NEXTPAS_BENCH_TIMEOUT（ms，缺省 600000，恒非零 ⇒ 有界）、BENCH_MIN_MS
 *     （缺省 1）、NEXTPAS_BENCH_FILTER。
 *
 * 输出：框架表格 + 每个用例一行机器可读结果
 *   RESULT <case> <size> median_ms=<v> min_ms=<v> samples=<n> iters=<i> p95_ms=<v>
 *          prep_ms_total=<v> cpu_median_ms=<v> cpu_min_ms=<v>
 * 另加 ENV 行（loadavg / nproc / 夹具字节与行数 / 生效旋钮 / prep 累计 / hz=100 /
 * 每用例 CPU 样本数与框架样本数对账）。
 * 用法：bench_session_open [--fixtures DIR] [--sizes 63k,100k] [--cases cold,reopen]
 *                         [--home DIR] [--keep]
 *}

{$mode objfpc}{$H+}
{$modeswitch advancedrecords}

uses
  {$ifdef unix}
  nextpas.core.thread.init,
  {$endif}
  nextpas.core.base,
  nextpas.core.exception,
  nextpas.core.text.conv,
  nextpas.core.os.env,
  nextpas.core.fs,
  nextpas.core.bench,
  nextpas.core.bench.base,
  nextpas.core.time.base,
  code888.protocol.types,
  code888.protocol.codec,
  code888.session;

const
  kWorkspaceKey = 'benchws';
  kDefaultFixtures = 'benchmarks/session/fixtures';
  kDefaultHome = 'build/bench-session-open-home';
  kDefaultSizes = '63k';
  kMinSamplesFloor = 5;
  kMinSamplesCeil = 64;
  kDefaultTimeoutMs = 600000;
  { Linux x86-64 USER_HZ（sysconf(_SC_CLK_TCK) 口径）：/proc/self/stat 的 utime/stime
    以该值为单位，内核 ABI 固定 100，与 CONFIG_HZ 无关 → 1 tick = 1000/kUserHz ms }
  kUserHz = 100;
  { /proc/self/stat 字段号（proc(5)，1 基）：14=utime、15=stime，单位 tick }
  kStatFieldUtime = 14;
  kStatFieldStime = 15;

type
  TCaseKind = (ckCold, ckAppendReopen);
  TCaseDesc = record
    Entry: string;      { 框架条目名 }
    CaseName: string;   { RESULT 行首个字段 }
    Size: string;
    Fixture: string;
    FixtureBytes: Int64;
    FixtureLines: Int64;
    Kind: TCaseKind;
    LastDir: string;    { --keep 时报告/清理用 }
    SidecarBytes: Int64; { events.idx 实测体积（0 = 未生成） }
    EventBytes: Int64;   { 同时刻 events.jsonl 体积（比率分母） }
    CpuSamples: TDoubleArray;  { 本用例逐样本 CPU 毫秒（含校准调用；统计只取末尾样本数个） }
  end;

var
  GCases: array of TCaseDesc;
  GFixturesDir: string;
  GCasesFilter: string;
  GSizesCSV: string;
  GHome: string;
  GSeq: Integer;
  GPrepNs: Int64;
  GKeep: Boolean;
  GMinSamples: Integer;
  GTimeoutMs: Int64;
  GMinMs: Int64;
  GResults: IBenchResults;

{$I ../bench_stats.inc}

function Pad(const S: string; AWidth: Integer): string;
begin
  Result := S;
  while System.Length(Result) < AWidth do
    Result := '0' + Result;
end;

function Fmt3(V: Double): string;
begin
  Result := FloatToStrF(V, 3);
end;

{ ── 环境旋钮（非法即回落缺省；样本数硬卡 [5,64] 使成本有界） ── }

procedure ReadKnobs;
var
  N: Int64;
begin
  GMinMs := StrToInt64Def(GetEnvironmentVariable('BENCH_MIN_MS'), 0);
  if GMinMs < 1 then
    GMinMs := 1;
  GTimeoutMs := StrToInt64Def(GetEnvironmentVariable('NEXTPAS_BENCH_TIMEOUT'), 0);
  if GTimeoutMs <= 0 then
    GTimeoutMs := kDefaultTimeoutMs;
  N := StrToInt64Def(GetEnvironmentVariable('NEXTPAS_BENCH_MIN_SAMPLES'), 0);
  if N < kMinSamplesFloor then
    N := kMinSamplesFloor;
  if N > kMinSamplesCeil then
    N := kMinSamplesCeil;
  GMinSamples := Integer(N);
end;

function BenchFilter: string;
begin
  Result := GetEnvironmentVariable('NEXTPAS_BENCH_FILTER');
end;

{ 只读 /proc（缺文件即回落 '?'，不因环境探查失败中断量测） }
function LoadAvgText: string;
begin
  try
    Result := Trim(ReadFileText('/proc/loadavg'));
  except
    Result := '?';
  end;
  if Result = '' then
    Result := '?';
end;

function CpuCount: Integer;
var
  Lines: TStringArray;
  I, N: Integer;
begin
  Result := 0;
  try
    Lines := ReadFileLines('/proc/cpuinfo');
  except
    Exit;
  end;
  N := 0;
  for I := 0 to High(Lines) do
    if Copy(Lines[I], 1, 9) = 'processor' then
      Inc(N);
  Result := N;
end;

{ 进程累计 CPU 毫秒（用户态 + 内核态），**微秒分辨率**：
  POSIX clock_gettime(CLOCK_PROCESS_CPUTIME_ID) 返回纳秒级进程 CPU 时间，
  避免 /proc/self/stat 的 utime/stime tick（HZ=100 ⇒ 10ms 粒度）在
  「被测操作约 17ms、S3 阈值恰 20ms」时随机跳成 30/40ms 的假红
  （FINAL-release / CLOSE2-release 两次干净门实证）。core 已有同 FFI
  （platform.posix.ffi），本 harness 独立程序直接声明、零新依赖。
  返回值单位仍为 ms（Double，带 µs 小数），下游 cpu_median_ms/阈值零改。
  FFI 不可用（非 Linux/返回错）时回退原 procfs tick 解析，行为不倒退。 }
{$ifdef unix}
function clock_gettime(clk_id: Int32; tp: Pointer): Int32; cdecl;
  external 'c' name 'clock_gettime';
{$endif}

const
  { Linux CLOCK_PROCESS_CPUTIME_ID = 2（time.h）；与平台 ABI 绑定，unix 内有效。 }
  kClockProcessCpuTimeId = 2;

type
  TPosixTimespec = record
    tv_sec: Int64;
    tv_nsec: Int64;
  end;

{ 回退：旧 procfs tick 解析（逐字保留），仅 FFI 失败/非 unix 时到达。 }
function ProcessCpuMsFallback: Double;
var
  Text: string;
  I, RP, Beg, Tok: Integer;
  Utime, Stime: Int64;
begin
  Result := -1;
  try
    Text := ReadFileText('/proc/self/stat');
  except
    Exit;
  end;
  RP := 0;
  for I := 1 to System.Length(Text) do
    if Text[I] = ')' then
      RP := I;
  if RP <= 0 then
    Exit;
  Tok := 2;   { ')' 后首 token 是字段 3；Inc(Tok) 先于取值 ⇒ 初值 2 }
  Utime := -1;
  Stime := -1;
  I := RP + 1;
  while I <= System.Length(Text) do
  begin
    while (I <= System.Length(Text)) and (Text[I] = ' ') do
      Inc(I);
    if I > System.Length(Text) then
      Break;
    Beg := I;
    while (I <= System.Length(Text)) and (Text[I] <> ' ') do
      Inc(I);
    Inc(Tok);
    if Tok = kStatFieldUtime then
      Utime := StrToInt64Def(Copy(Text, Beg, I - Beg), -1)
    else if Tok = kStatFieldStime then
    begin
      Stime := StrToInt64Def(Copy(Text, Beg, I - Beg), -1);
      Break;
    end;
  end;
  if (Utime < 0) or (Stime < 0) then
    Exit;
  Result := Double(Utime + Stime) * (1000.0 / kUserHz);
end;

function ProcessCpuMs: Double;
{$ifdef unix}
var
  TS: TPosixTimespec;
begin
  if clock_gettime(kClockProcessCpuTimeId, @TS) = 0 then
  begin
    Result := Double(TS.tv_sec) * 1000.0 + Double(TS.tv_nsec) / 1000000.0;
    Exit;
  end;
  Result := ProcessCpuMsFallback;
end;
{$else}
begin
  Result := ProcessCpuMsFallback;
end;
{$endif}

function LineCountOf(const APath: string): Int64;
var
  Scanner: IScanner;
begin
  Result := 0;
  try
    Scanner := ScanFileLines(APath);
    while Scanner.Scan do
      Inc(Result);
  except
    Result := -1;
  end;
end;

function MetaLine(const ADesc: TCaseDesc): string;
begin
  Result := '{"id":"s-bench-' + ADesc.Size + '","workspace_key":"' + kWorkspaceKey +
    '","root":"' + GetCwd + '","title":"bench session open ' + ADesc.Size + '"' +
    ',"event_count":' + IntToStr(ADesc.FixtureLines) +
    ',"message_count":0,"updated_at":"2026-10-19T00:00:00","hidden":false' +
    ',"bound_worktree_id":"","sandbox_profile":"","sandbox_mode":""' +
    ',"provider_name":"fake","parent_session_id":"","project_id":""' +
    ',"last_user_text":"","rounds":-1}';
end;

function CaseIndexOf(const AEntryName: string): Integer;
var
  I: Integer;
begin
  for I := 0 to High(GCases) do
    if GCases[I].Entry = AEntryName then
      Exit(I);
  Result := -1;
end;

{ 每样本独立目录：本进程从未打开过 = 冷开语义；复制/追加均在计时窗口之外 }
procedure PrepareSampleDir(const ADesc: TCaseDesc; out ASid, ADir: string);
var
  S: TSession;
  EventsPath: string;
begin
  Inc(GSeq);
  ASid := 's-bench-' + ADesc.Size + '-' + Pad(IntToStr(GSeq), 4);
  ADir := SessionPersistPath(GHome, kWorkspaceKey, ASid);
  MkdirAll(ADir);
  EventsPath := PathJoin([ADir, 'events.jsonl']);
  CopyFile(ADesc.Fixture, EventsPath);
  WriteFileText(PathJoin([ADir, 'meta.json']), MetaLine(ADesc));
  if ADesc.Kind <> ckAppendReopen then
    Exit;
  { 追加重开：走真实写路径追加 1 条 message_appended（RecordMessage 内含
    AppendMessage + AppendEvent + 刷盘），随后整体重开 }
  S := LoadSession(GHome, kWorkspaceKey, ASid);
  try
    S.RecordMessage(MakeTextMessage(S.NextId('msg'), mrUser,
      'bench append-reopen probe'), 'bench');
    S.FlushPersist;
  finally
    S.Free;
  end;
end;

procedure BenchSessionOpen(const ACtx: IBenchContext);
var
  Idx, N: Integer;
  D: TCaseDesc;
  Sid, Dir: string;
  S: TSession;
  T0: TInstant;
  Cpu0Ms, Cpu1Ms: Double;
begin
  Idx := CaseIndexOf(ACtx.GetName);
  if Idx < 0 then
    raise Exception.Create('bench_session_open: unknown entry: ' + ACtx.GetName);
  D := GCases[Idx];
  ACtx.StopTimer;
  T0 := TInstant.Now;
  { Cpu0Ms 在 StartTimer 同界取值：prep（复制夹具/追加重开）的 CPU 不计入被测窗口 }
  Cpu0Ms := -1;
  try
    PrepareSampleDir(D, Sid, Dir);
    GCases[Idx].LastDir := Dir;
  finally
    Inc(GPrepNs, TInstant.Now.DurationSince(T0).AsNanoseconds);
    Cpu0Ms := ProcessCpuMs;
    ACtx.StartTimer;
  end;

  S := nil;
  Cpu1Ms := -1;
  try
    { 被测区：一次 LoadSession（= 一次打开） }
    S := LoadSession(GHome, kWorkspaceKey, Sid);
    ACtx.SetBytes(D.FixtureBytes);
  finally
    ACtx.StopTimer;
    Cpu1Ms := ProcessCpuMs;   { 与 StopTimer 同界收尾：含两次 /proc 读的常数级别 CPU }
    if S <> nil then
      S.Free;
    { 旁车体积（派生缓存预算证据）：冷开在本窗口内生成，重开在 prep 内
      由首开生成；此处统一在 StopTimer 之后取，避免污染计时。 }
    if (Dir <> '') then
    begin
      GCases[Idx].EventBytes := FileSize(PathJoin([Dir, 'events.jsonl']));
      if Exists(PathJoin([Dir, 'events.idx'])) then
        GCases[Idx].SidecarBytes := FileSize(PathJoin([Dir, 'events.idx']))
      else
        GCases[Idx].SidecarBytes := 0;
    end;
    if (not GKeep) and (Dir <> '') then
      RemoveAll(Dir);
    ACtx.StartTimer;
  end;

  { 每用例累积本样本 CPU；框架校准/预热也在本回调内执行（先于记录样本），
    故统计时只取末尾「记录样本数」个（见 EmitResults）。读失败即丢样本，不猜值。 }
  if (Cpu0Ms >= 0) and (Cpu1Ms >= Cpu0Ms) then
  begin
    N := System.Length(GCases[Idx].CpuSamples);
    SetLength(GCases[Idx].CpuSamples, N + 1);
    GCases[Idx].CpuSamples[N] := Cpu1Ms - Cpu0Ms;
  end;
end;

procedure PrintEnvLine(const ATag: string);
begin
  WriteLn('ENV ', ATag, ' loadavg=', LoadAvgText, ' nproc=', CpuCount,
    ' samples=', GMinSamples, ' timeout_ms=', GTimeoutMs, ' min_ms=', GMinMs,
    ' iters=1 home=', GHome, ' keep=', GKeep, ' hz=', kUserHz);
end;

procedure PrintFixtureLines;
var
  I: Integer;
begin
  for I := 0 to High(GCases) do
    WriteLn('ENV fixture case=', GCases[I].Entry, ' path=', GCases[I].Fixture,
      ' bytes=', GCases[I].FixtureBytes, ' lines=', GCases[I].FixtureLines);
end;

function SplitCaseName(const AEntry: string; out ACase: string): string;
var
  P: Integer;
begin
  P := Pos('/', AEntry);
  if P <= 0 then
  begin
    ACase := AEntry;
    Exit('');
  end;
  ACase := Copy(AEntry, 1, P - 1);
  Result := Copy(AEntry, P + 1, System.Length(AEntry) - P);
end;

{ 中位数（偶数样本取中间两值均值，与 core TBenchStats.Median 同口径；选择排序，
  样本数 ≤ 64 时成本可忽略） }
function MedianOf(const AValues: TDoubleArray; ACount: Integer): Double;
var
  Sorted: TDoubleArray;
  I, J: Integer;
  T: Double;
begin
  if ACount <= 0 then
    Exit(0);
  Sorted := Copy(AValues, 0, ACount);
  for I := 0 to ACount - 2 do
    for J := 0 to ACount - 2 - I do
      if Sorted[J] > Sorted[J + 1] then
      begin
        T := Sorted[J];
        Sorted[J] := Sorted[J + 1];
        Sorted[J + 1] := T;
      end;
  if (ACount mod 2) = 1 then
    Result := Sorted[ACount div 2]
  else
    Result := (Sorted[ACount div 2 - 1] + Sorted[ACount div 2]) / 2;
end;

{ 取该用例的 CPU 样本统计。框架校准/预热调用先于记录样本，且记录样本是回调序列的
  末尾 ASampleCount 个（探针样本即第 1 个记录样本，core bench runner
  CollectEntrySamples），故样本多于记录数时只取末尾窗口；返回 False 表示无 CPU 样本。 }
function CpuStatsFor(const AEntry: string; ASampleCount: Integer;
  out AMedianMs, AMinMs: Double; out AUsedCount, ARawCount: Integer): Boolean;
var
  Idx, N, K: Integer;
  Samples: TDoubleArray;
begin
  Result := False;
  AMedianMs := 0;
  AMinMs := 0;
  AUsedCount := 0;
  ARawCount := 0;
  Idx := CaseIndexOf(AEntry);
  if Idx < 0 then
    Exit;
  Samples := GCases[Idx].CpuSamples;
  ARawCount := System.Length(Samples);
  if ARawCount = 0 then
    Exit;
  if (ASampleCount > 0) and (ARawCount > ASampleCount) then
  begin
    Samples := Copy(Samples, ARawCount - ASampleCount, ASampleCount);
    N := ASampleCount;
  end
  else
    N := ARawCount;
  AMinMs := Samples[0];
  for K := 1 to N - 1 do
    if Samples[K] < AMinMs then
      AMinMs := Samples[K];
  AMedianMs := MedianOf(Samples, N);
  AUsedCount := N;
  Result := True;
end;

procedure EmitResults(const ARes: IBenchResults);
var
  All: TBenchResultArray;
  I, J: Integer;
  R: TBenchResult;
  CaseName, Size: string;
  MinNs, CpuMedMs, CpuMinMs: Double;
  CpuUsed, CpuRaw: Integer;
  Emitted: Integer;

  { 每用例一行 CPU 对账：hz=USER_HZ 假设、CPU 样本数 vs 框架样本数
    （不等即说明校准调用数≠预期，统计窗口取末尾样本数个） }
  procedure EmitCpuEnv(const AEntry: string; AFwSamples: Integer;
    AHasCpu: Boolean; AUsed, ARaw: Integer);
  begin
    if AHasCpu then
      WriteLn('ENV cpu case=', AEntry, ' hz=', kUserHz,
        ' cpu_samples=', ARaw, ' used=', AUsed, ' fw_samples=', AFwSamples)
    else
      WriteLn('ENV cpu case=', AEntry, ' hz=', kUserHz,
        ' cpu_samples=0 used=0 fw_samples=', AFwSamples,
        ' note=/proc/self/stat unreadable; CPU 统计不可用');
  end;

begin
  Emitted := 0;
  All := ARes.GetAll;
  for I := 0 to High(All) do
  begin
    R := All[I];
    if not R.Executed then
      Continue;
    Size := SplitCaseName(R.Name, CaseName);
    if R.Skipped then
    begin
      WriteLn('RESULT ', CaseName, ' ', Size, ' SKIPPED samples=', R.SampleCount,
        ' reason=', R.SkipReason);
      if CpuStatsFor(R.Name, R.SampleCount, CpuMedMs, CpuMinMs, CpuUsed, CpuRaw) then
        EmitCpuEnv(R.Name, R.SampleCount, True, CpuUsed, CpuRaw)
      else
        EmitCpuEnv(R.Name, R.SampleCount, False, 0, 0);
      Inc(Emitted);
      Continue;
    end;
    MinNs := 0;
    for J := 0 to High(R.RawSamples) do
      if (J = 0) or (R.RawSamples[J] < MinNs) then
        MinNs := R.RawSamples[J];
    if System.Length(R.RawSamples) = 0 then
      MinNs := R.Median;
    { CPU 字段恒定存在（无样本写 -1.000，宁可由门禁判红，不静默缺字段） }
    if not CpuStatsFor(R.Name, R.SampleCount, CpuMedMs, CpuMinMs, CpuUsed, CpuRaw) then
    begin
      CpuMedMs := -1;
      CpuMinMs := -1;
    end;
    WriteLn('RESULT ', CaseName, ' ', Size, ' median_ms=', Fmt3(R.Median / 1e6),
      ' min_ms=', Fmt3(MinNs / 1e6), ' samples=', R.SampleCount,
      ' iters=', R.Iterations, ' p95_ms=', Fmt3(R.P95 / 1e6),
      ' prep_ms_total=', Fmt3(Double(GPrepNs) / 1e6),
      ' cpu_median_ms=', Fmt3(CpuMedMs), ' cpu_min_ms=', Fmt3(CpuMinMs));
    EmitCpuEnv(R.Name, R.SampleCount, CpuUsed > 0, CpuUsed, CpuRaw);
    Inc(Emitted);
  end;
  if Emitted = 0 then
    WriteLn('RESULT none filter=', BenchFilter,
      ' (no entry matched; check NEXTPAS_BENCH_FILTER / --sizes / --cases)');
  { 旁车体积证据（T-12 硬门：≤ 事件文件 10%）：每用例一行，分母同刻。 }
  for I := 0 to High(GCases) do
    if GCases[I].EventBytes > 0 then
      WriteLn('ENV sidecar case=', GCases[I].Entry,
        ' event_bytes=', GCases[I].EventBytes,
        ' sidecar_bytes=', GCases[I].SidecarBytes,
        ' ratio_pct=', Fmt3(100.0 * Double(GCases[I].SidecarBytes) /
          Double(GCases[I].EventBytes)));
end;

{ 逗号分隔 → 去空白、去空项（本仓无字符串 Split 门面，手写保持通配） }
function SplitCSV(const ACSV: string): TStringArray;
var
  Rest, Item: string;
  P: Integer;
begin
  Result := nil;
  Rest := ACSV;
  while Rest <> '' do
  begin
    P := Pos(',', Rest);
    if P > 0 then
    begin
      Item := Trim(Copy(Rest, 1, P - 1));
      Rest := Copy(Rest, P + 1, System.Length(Rest) - P);
    end
    else
    begin
      Item := Trim(Rest);
      Rest := '';
    end;
    if Item <> '' then
    begin
      SetLength(Result, System.Length(Result) + 1);
      Result[High(Result)] := Item;
    end;
  end;
end;

procedure ParseSizes(const ACSV: string);
var
  I, J: Integer;
  D: TCaseDesc;
  Sizes, Cases: TStringArray;
begin
  Sizes := SplitCSV(ACSV);
  { 用例面：缺省两个都跑 }
  Cases := SplitCSV('cold,reopen');
  if GCasesFilter <> '' then
    Cases := SplitCSV(GCasesFilter);
  for I := 0 to High(Sizes) do
    for J := 0 to High(Cases) do
    begin
      D.Size := Sizes[I];
      D.Fixture := PathJoin([GFixturesDir, 'session-' + Sizes[I] + '.jsonl']);
      if Cases[J] = 'cold' then
      begin
        D.Kind := ckCold;
        D.CaseName := 'session.open.cold';
      end
      else if Cases[J] = 'reopen' then
      begin
        D.Kind := ckAppendReopen;
        D.CaseName := 'session.open.append-reopen';
      end
      else
      begin
        WriteLn('bench_session_open: unknown case: ', Cases[J]);
        Halt(2);
      end;
      D.Entry := D.CaseName + '/' + D.Size;
      { 夹具元数据（bytes/lines）在存在性校验通过后再取：FileSize 对缺失路径
        抛 core FsError（非 Exception 派生），提前调用会绕开 fail-closed 提示 }
      D.FixtureBytes := 0;
      D.FixtureLines := 0;
      D.LastDir := '';
      SetLength(GCases, System.Length(GCases) + 1);
      GCases[High(GCases)] := D;
    end;
end;

var
  I: Integer;
  Arg: string;
  Suite: IBenchSuite;

begin
  GFixturesDir := kDefaultFixtures;
  GCasesFilter := '';
  GHome := kDefaultHome;
  GKeep := False;
  GSizesCSV := kDefaultSizes;
  I := 1;
  while I <= ParamCount do
  begin
    Arg := ParamStr(I);
    if Arg = '--fixtures' then
    begin
      if I = ParamCount then
        Halt(2);
      GFixturesDir := ParamStr(I + 1);
      Inc(I, 2);
    end
    else if Arg = '--sizes' then
    begin
      if I = ParamCount then
        Halt(2);
      GSizesCSV := ParamStr(I + 1);
      Inc(I, 2);
    end
    else if Arg = '--cases' then
    begin
      if I = ParamCount then
        Halt(2);
      GCasesFilter := ParamStr(I + 1);
      Inc(I, 2);
    end
    else if Arg = '--home' then
    begin
      if I = ParamCount then
        Halt(2);
      GHome := ParamStr(I + 1);
      Inc(I, 2);
    end
    else if Arg = '--keep' then
    begin
      GKeep := True;
      Inc(I);
    end
    else
    begin
      GSizesCSV := Arg;
      Inc(I);
    end;
  end;

  ReadKnobs;
  ParseSizes(GSizesCSV);
  if System.Length(GCases) = 0 then
  begin
    WriteLn('bench_session_open: no cases (empty --sizes?)');
    Halt(2);
  end;
  for I := 0 to High(GCases) do
  begin
    if not Exists(GCases[I].Fixture) then
    begin
      WriteLn('bench_session_open: fixture missing: ', GCases[I].Fixture);
      WriteLn('  generate it with: sh benchmarks/session/run_bench_open.sh ',
        GCases[I].Size);
      Halt(2);
    end;
    GCases[I].FixtureBytes := FileSize(GCases[I].Fixture);
    GCases[I].FixtureLines := LineCountOf(GCases[I].Fixture);
    if GCases[I].FixtureLines <= 0 then
    begin
      WriteLn('bench_session_open: fixture unreadable/empty: ', GCases[I].Fixture);
      Halt(2);
    end;
  end;

  PrintEnvLine('start');
  PrintFixtureLines;
  RemoveAll(GHome);
  MkdirAll(GHome);
  GSeq := 0;
  GPrepNs := 0;

  try
    Suite := TBenchSuite.Create('session-open');
    Suite.SetMinDuration(TDuration.FromMilliseconds(GMinMs))
      .SetMinSamples(GMinSamples)
      .SetMaxIterations(1)
      .SetWarmupIters(0)
      .SetFilter(BenchFilter)
      .SetTimeout(TDuration.FromMilliseconds(GTimeoutMs))
      .DisableMemoryTracking
      .CollectRawSamples;
    for I := 0 to High(GCases) do
      Suite.Add(GCases[I].Entry, @BenchSessionOpen);
    GResults := Suite.Run;
    EmitResults(GResults);
    DumpBenchStats(GResults);
    GResults := nil;
  except
    on E: Exception do
    begin
      WriteLn('BENCH-FAIL ', E.ClassName, ': ', E.Message);
      PrintEnvLine('fail');
      if not GKeep then
        RemoveAll(GHome);
      Halt(3);
    end;
    on E: TObject do
    begin
      { core FsError 等非 Exception 派生类：同样 fail-closed 报错退出，不裸崩 }
      WriteLn('BENCH-FAIL ', E.ClassName, ' (non-Exception)');
      PrintEnvLine('fail');
      if not GKeep then
        RemoveAll(GHome);
      Halt(3);
    end;
  end;

  PrintEnvLine('end');
  { 终态自检：所有采样目录应已清空（--keep 例外）；报告实测路径便于人工核对 }
  if GKeep then
    for I := 0 to High(GCases) do
      WriteLn('ENV kept case=', GCases[I].Entry, ' dir=', GCases[I].LastDir)
  else
    RemoveAll(GHome);
end.
