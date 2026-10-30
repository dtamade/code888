program e5t4_completion_perf_probe;

{ E5-T4 补全热路径证据探针（设计预算：docs/plans/tui-editor-intelligence.md §5）。

  判据：
    ① 自动开面（窗口扫描 256 KiB + 评分 + 排序 + 截断 200）p50 ≤ 1500µs；
    ② 过滤（200 条源快照内按新前缀重排）p50 ≤ 300µs；
    ③ 弹层关闭键路（标识符 token 判定，单行前缀）p50 ≤ 10µs。

  门禁取 p50：本机可抢占（后台构建/其他会话共用 CPU），200 样本的 p99 实际
  取到第 2 慢样本，量到的是调度停顿时长而非代码成本（同一二进制 p99 波动
  1415–2488µs、min 稳定 1282–1331µs）。p90/p99 一并输出供人判读。

  测法（直调纯单元 `code888.tui.editor.complete`，与页级 `CompOpen` /
  `CompRefresh` / 键路同一调用面）：
    - 夹具：262144 字节 Pascal 风格正文（确定性生成、零 IO），caret 居中；
      512 个循环标识符 + 64 个 `ProcessN` 词，贴近真实源码分布。
    - ① `EditorCompletionCollect(Text, 'pr', Caret, 200, E)`。
    - ② 源快照 = 200 条 `proN` 合成候选（过滤不缩水的最坏面），
      `EditorCompletionFilter` 原地重排。
    - ③ `EditorCompletionTokenAt(Line, Caret)`：弹层关闭时每键只做这一次
      判定（§5「零新增扫描」口径）。
    - ④ 仅报告：空前缀手动开面（候选更多，不设预算）。
    - 预热 20 轮 → 取样 200 轮；报 min/p50/p90/p99/max；任一项 p50 超预算
      → Halt(1)。

  用法（本仓工作树根目录，`build/lib` / `build/bin` 先建好）：
    sh scripts/compile-pas.sh e5t4_completion_perf_probe \
      build/bin/e5t4_completion_perf_probe probes/e5t4_completion_perf_probe.lpr \
      -MObjFPC -Sh -O1 -gl -Sg -FUbuild/lib -FEbuild/bin \
      -Fusrc -Fu../nextPas/core/src -Fi../nextPas/core/src
    build/bin/e5t4_completion_perf_probe [--report]

  --report：只报告，不断言（阈值校准用）。 }

{$I nextpas.core.settings.inc}

uses
  nextpas.core.thread.init,
  nextpas.core.time.base,
  nextpas.core.text.conv,
  code888.tui.editor.complete;

const
  kFixtureBytes = 262144;
  kRounds = 200;
  kFilterRounds = 1000;
  kTokenRounds = 10000;
  kWarmup = 20;
  kAutoBudgetUs = 1500;
  kFilterBudgetUs = 300;
  kTokenBudgetUs = 10;

type
  TSampleArray = array of Int64;

var
  GFails: Integer;
  GReport: Boolean;

procedure Fail(const AWhy: string);
begin
  WriteLn('  FAIL ' + AWhy);
  Inc(GFails);
end;

procedure AppendSample(var A: TSampleArray; AValue: Int64);
begin
  System.SetLength(A, System.Length(A) + 1);
  A[System.Length(A) - 1] := AValue;
end;

procedure SortAsc(var A: TSampleArray);
var
  I, J: Integer;
  LTmp: Int64;
begin
  for I := 1 to System.Length(A) - 1 do
  begin
    LTmp := A[I];
    J := I - 1;
    while (J >= 0) and (A[J] > LTmp) do
    begin
      A[J + 1] := A[J];
      Dec(J);
    end;
    A[J + 1] := LTmp;
  end;
end;

function Percentile(const A: TSampleArray; APct: Integer): Int64;
var
  LIdx: Integer;
begin
  if System.Length(A) = 0 then
    Exit(0);
  LIdx := (System.Length(A) * APct) div 100;
  if LIdx >= System.Length(A) then
    LIdx := System.Length(A) - 1;
  Result := A[LIdx];
end;

procedure Report(const AName: string; var A: TSampleArray; ABudgetUs: Int64;
  AGated: Boolean);
var
  LP50, LP90, LP99: Int64;
begin
  SortAsc(A);
  LP50 := Percentile(A, 50);
  LP90 := Percentile(A, 90);
  LP99 := Percentile(A, 99);
  WriteLn('  ' + AName + '  n=' + IntToStr(System.Length(A)) +
    '  min=' + IntToStr(A[0]) + '  p50=' + IntToStr(LP50) +
    '  p90=' + IntToStr(LP90) + '  p99=' + IntToStr(LP99) +
    '  max=' + IntToStr(A[System.Length(A) - 1]) +
    '  budget=' + IntToStr(ABudgetUs) + ' us');
  if AGated and (LP50 > ABudgetUs) then
    Fail(AName + ' p50 over budget');
end;

function BuildFixture(ABytes: Integer): string;
var
  LLine: string;
  LI: Integer;
begin
  Result := '';
  LI := 0;
  while System.Length(Result) < ABytes do
  begin
    LLine := '  Process' + IntToStr(LI mod 64) + '.Run(Arg' +
      IntToStr(LI mod 512) + ', Flag' + IntToStr(LI mod 97) + ');'#10;
    Result := Result + LLine;
    Inc(LI);
  end;
end;

function IsIdentByte(B: Byte): Boolean; inline;
begin
  Result := ((B >= Ord('a')) and (B <= Ord('z'))) or
    ((B >= Ord('A')) and (B <= Ord('Z'))) or
    ((B >= Ord('0')) and (B <= Ord('9'))) or (B = Ord('_'));
end;

{ 裸扫描地板：与 collect 同窗口、同字符类，不含评分/拷贝/排序。 }
function TimeBareScan(const AText: string; ACaret: Integer): Int64;
var
  LStart: TInstant;
  LFrom, LTo, LX, LWordLen, LWords: Integer;
  P0, PC, PStop, PW: PAnsiChar;
begin
  LX := System.Length(AText);
  LFrom := ACaret - 131072;
  if LFrom < 1 then
    LFrom := 1;
  LTo := LFrom + 262143;
  if LTo > LX then
    LTo := LX;
  LWords := 0;
  P0 := PAnsiChar(AText);
  PC := P0 + LFrom - 1;
  PStop := P0 + LTo - 1;
  LStart := TInstant.Now;
  while PC <= PStop do
  begin
    while (PC <= PStop) and (not IsIdentByte(Byte(PC^))) do
      Inc(PC);
    PW := PC;
    while (PC <= PStop) and IsIdentByte(Byte(PC^)) do
      Inc(PC);
    LWordLen := PC - PW;
    if LWordLen >= 2 then
      Inc(LWords);
  end;
  Result := TInstant.Now.DurationSince(LStart).AsMicroseconds;
  if LWords < 0 then
    WriteLn('unreachable');
end;

function TimeCollect(const AText, APrefix: string; ACaret: Integer): Int64;
var
  LStart: TInstant;
  LE: TEditorCompletionEntryArray;
begin
  LStart := TInstant.Now;
  EditorCompletionCollect(AText, APrefix, ACaret, 0, LE);
  Result := TInstant.Now.DurationSince(LStart).AsMicroseconds;
end;

var
  GText, LLine: string;
  GCaret: Integer;
  GRun, LI: Integer;
  LAuto, LFilter, LToken, LManual: TSampleArray;
  LSource, LOut, LProbe: TEditorCompletionEntryArray;
  LStart: TInstant;
  LTok: TEditorCompletionToken;

begin
  GReport := False;
  for LI := 1 to ParamCount do
    if ParamStr(LI) = '--report' then
      GReport := True;
  GFails := 0;

  GText := BuildFixture(kFixtureBytes);
  GCaret := System.Length(GText) div 2;
  WriteLn('E5 completion perf: fixture=' + IntToStr(System.Length(GText)) +
    ' bytes caret=' + IntToStr(GCaret) + ' rounds=' + IntToStr(kRounds));

  { ① 自动开面：256 KiB 扫描 + 排序 }
  for GRun := 1 to kWarmup do
    TimeCollect(GText, 'pr', GCaret);
  LAuto := nil;
  for GRun := 1 to kRounds do
    AppendSample(LAuto, TimeCollect(GText, 'pr', GCaret));
  Report('auto-open(256k,pr)', LAuto, kAutoBudgetUs, not GReport);
  EditorCompletionCollect(GText, 'pr', GCaret, 0, LProbe);
  WriteLn('    auto candidates=' + IntToStr(System.Length(LProbe)));

  { ② 过滤：200 条源快照，前缀不缩水（每次仍排 200 条） }
  System.SetLength(LSource, 200);
  for LI := 0 to 199 do
  begin
    LSource[LI].Text := 'pro' + IntToStr(LI);
    LSource[LI].Detail := 'kw';
    LSource[LI].Kind := eckKeyword;
  end;
  for GRun := 1 to kWarmup do
    EditorCompletionFilter(LSource, 'pro', 0, LOut);
  LFilter := nil;
  for GRun := 1 to kFilterRounds do
  begin
    LStart := TInstant.Now;
    EditorCompletionFilter(LSource, 'pro', 0, LOut);
    AppendSample(LFilter, TInstant.Now.DurationSince(LStart).AsMicroseconds);
  end;
  Report('filter(200,pro)', LFilter, kFilterBudgetUs, not GReport);

  { ③ 关层键路：单行 token 判定 }
  LLine := '  Process123 := SomeIdentifier;';
  LTok := EditorCompletionTokenAt(LLine, System.Length(LLine) - 1);
  if not LTok.Active then
    Fail('token probe lost identifier');
  for GRun := 1 to kWarmup do
    EditorCompletionTokenAt(LLine, System.Length(LLine) - 1);
  LToken := nil;
  for GRun := 1 to kTokenRounds do
  begin
    LStart := TInstant.Now;
    EditorCompletionTokenAt(LLine, System.Length(LLine) - 1);
    AppendSample(LToken, TInstant.Now.DurationSince(LStart).AsMicroseconds);
  end;
  Report('closed-key-token', LToken, kTokenBudgetUs, not GReport);

  { ④ 仅报告：空前缀手动开面（候选更多，不设预算） }
  LManual := nil;
  for GRun := 1 to kRounds do
    AppendSample(LManual, TimeCollect(GText, '', GCaret));
  Report('manual-open(256k,empty)', LManual, 0, False);

  { ④b 仅报告：无命中前缀（评分全走一遍、零拷贝零排序） }
  LManual := nil;
  for GRun := 1 to kRounds do
    AppendSample(LManual, TimeCollect(GText, 'zz', GCaret));
  Report('auto-open(256k,zz)', LManual, 0, False);

  { ⑤ 仅报告：裸扫描地板（隔离 collect 其余阶段） }
  LManual := nil;
  for GRun := 1 to kRounds do
    AppendSample(LManual, TimeBareScan(GText, GCaret));
  Report('bare-scan(256k)', LManual, 0, False);

  if GFails > 0 then
  begin
    WriteLn('VERDICT: FAIL (' + IntToStr(GFails) + ')');
    Halt(1);
  end;
  WriteLn('VERDICT: PASS');
end.
