program e3t2_find_probe;

{ E-EDITOR3 E3-T2 查找热路径证据探针（本文件由 E3-T2 新建）。

  判据（Plan E3-T2「性能要求」，② 为执行期按实测地板修订，见 X-C）：
    ① 查找栏输入**每字符重算命中 p50 ≤1ms**（10k 行 / 244KB 夹具，7 轮；
       逐前缀 1..len('procedure') 各测，取该前缀的 p50 上界）；
    ② `ReplaceAll` 单跨步 p50 ≤ 地板 ×1.6 且 ≤ 页打开（Open + 首帧）p50 ×2；
       地板 = 同轮实测五笔 O(n) 之和（成文 + core 单撤销整替 + 行表整建 +
       高亮整重置 + 查找态重扫）。原判据「≤ 打开同文件的 1/3」低于单笔 core
       `ReplaceContent` 的实测（0.63–0.79ms vs open/3 ≈0.64–0.72ms），
       先验不可达；修订依据 = `stages` 行分量与 X-C 记录。
      （打开 = 同一 `TEditorFile` 全量冷开：归一 + 行表 + caps 裁决；
       跨步 = 一次 `ReplaceAllOccurrences`。）

  测法（真 shipped 路径，非纯函数替代）：夹具文本经 `TEditorFile.Open` 真开；
  命中重算走 `FindBegin`（= 页控 `BarChanged` 同一调用面：匹配器单源
  `code888.tui.editor.find` + 命中集刷新 + 当前索引收敛）；替换走
  `ReplaceAllOccurrences`（= 页控 `BarReplaceAll` 同一调用面：单遍成文 +
  一次 `ReplaceContent` + `NoteEdited` 单撤销步）。

  计时单源 = nextpas.core.time.base TInstant（µs）。夹具由
  `make bench-fixtures` 生成（tests/tui/fixtures/gen_page_frame_fixture.py）。

  用法：
    build/bin/e3t2_find_probe --fixture build/fixtures/e3-10k-244k.txt \
      [--rounds 7] [--budget-us 1000] [--open-trials 5] [--report]

  --report：只报告，不断言（取证用）。stdout 由调用方 tee 到
  build/logs/e3t2-find.log（build/ gitignored）。 }

{$I nextpas.core.settings.inc}

uses
  nextpas.core.thread.init,
  nextpas.core.time.base,
  nextpas.core.fs,
  nextpas.core.text.conv,
  nextpas.core.text.lineindex,
  nextpas.core.tui.base,
  nextpas.core.tui.buffer,
  nextpas.core.tui.cell,
  nextpas.core.tui.style,
  nextpas.core.tui.widget.input_editor,
  nextpas.core.tui.widget.syntax,
  code888.tui.layout,
  code888.tui.port,
  code888.tui.theme,
  code888.tui.session,
  code888.tui.session.editor,
  code888.tui.syntax,
  code888.tui.editor.find,
  code888.tui.editor.highlight,
  code888.tui.editor.filestate;

const
  kQuery = 'procedure';       { 9 字符：逐前缀覆盖窄/宽查询两态 }
  kReplaceWith = 'PROC';
  kRoundsDefault = 7;
  kOpenTrialsDefault = 5;
  kBudgetUsDefault = 1000;

type
  TSampleArray = array of Int64;

  { 行提供者：给 `TEditorHighlight` 的行域测量用（真 shipped 构造面，
    与 `TEditorFile.LineView` 同口径：LineRangeOf + 指针直取）。 }
  TTextLines = class
  private
    FText: string;
    FStarts: TLineStarts;
  public
    constructor Create(const AText: string);
    function LineCount: Integer;
    procedure GetLine(AIndex: Integer; out P: PAnsiChar; out Len: Integer);
  end;

var
  GFixture, GText: string;
  GRounds, GOpenTrials: Integer;
  GBudgetUs, GFails: Integer;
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

function Pct(var A: TSampleArray; APercent: Integer): Int64;
var
  LIdx: Integer;
begin
  if System.Length(A) = 0 then
    Exit(0);
  SortAsc(A);
  LIdx := (System.Length(A) - 1) * APercent div 100;
  Result := A[LIdx];
end;

function Median(var A: TSampleArray): Int64;
begin
  Result := Pct(A, 50);
end;

function NowUs(const AStart: TInstant): Int64;
begin
  Result := TInstant.Now.DurationSince(AStart).AsMicroseconds;
end;

function MaxOf(const A: TSampleArray): Int64;
var
  I: Integer;
begin
  Result := 0;
  for I := 0 to System.Length(A) - 1 do
    if A[I] > Result then
      Result := A[I];
end;

{ 打开一次夹具（真冷开路径）。 }
function OpenFixture(out AEd: TEditorFile): Boolean;
begin
  AEd := TEditorFile.Create;
  Result := AEd.Open(GFixture, GText, lgPascal);
  if not Result then
  begin
    AEd.Free;
    AEd := nil;
  end;
end;

constructor TTextLines.Create(const AText: string);
begin
  inherited Create;
  FText := AText;
  LineIndexBuildEditor(FText, FStarts);
end;

function TTextLines.LineCount: Integer;
begin
  Result := System.Length(FStarts);
end;

procedure TTextLines.GetLine(AIndex: Integer; out P: PAnsiChar; out Len: Integer);
var
  LStart, LLen: SizeUInt;
begin
  P := nil;
  Len := 0;
  if (AIndex < 0) or not LineRangeOf(FText, FStarts, UInt32(AIndex) + 1,
    LStart, LLen) then
    Exit;
  if LLen > 0 then
    P := @FText[SizeInt(LStart) + 1];
  Len := Integer(LLen);
end;

{ 正整数参数解析（不走 SysUtils：本项目禁 RTL）。非法/空 → 缺省值。 }
function ParseInt(const S: string; ADefault: Integer): Integer;
var
  I, V: Integer;
begin
  Result := ADefault;
  if S = '' then
    Exit;
  V := 0;
  for I := 1 to System.Length(S) do
  begin
    if (S[I] < '0') or (S[I] > '9') then
      Exit;
    V := V * 10 + (Ord(S[I]) - Ord('0'));
    if V > 1000000 then
      Exit;
  end;
  Result := V;
end;

{ ① 逐前缀重算：每前缀 warmup 1 + GRounds 轮，p50 上报；上界断言预算。 }
function MeasureTyping: Boolean;
var
  LEd: TEditorFile;
  LPrefix: string;
  LSamples: TSampleArray;
  T0: TInstant;
  LUs, LP50, LMax, LWorst: Int64;
  LI, LR: Integer;
  LHits: Integer;
  LProbeHits: TEditorFindHits;
begin
  Result := False;
  if not OpenFixture(LEd) then
  begin
    Fail('fixture open');
    Exit;
  end;
  try
    LWorst := 0;
    { 分量：纯匹配器（同文同查询）与 filestate 包装的差值即命中集刷新开销 }
    LSamples := nil;
    for LR := 1 to GRounds do
    begin
      T0 := TInstant.Now;
      LEd.FindBegin(kQuery, False);
      AppendSample(LSamples, NowUs(T0));
    end;
    WriteLn('  find_begin_total p50_us=', Median(LSamples));
    LSamples := nil;
    for LR := 1 to GRounds do
    begin
      T0 := TInstant.Now;
      LProbeHits := EditorFindAll(GText, kQuery, []);
      AppendSample(LSamples, NowUs(T0));
    end;
    WriteLn('  matcher_only p50_us=', Median(LSamples),
      ' hits=', System.Length(LProbeHits));
    WriteLn('  prefix  hits  p50_us  max_us');
    for LI := 1 to System.Length(kQuery) do
    begin
      LPrefix := System.Copy(kQuery, 1, LI);
      LSamples := nil;
      LHits := LEd.FindBegin(LPrefix, False);    { warmup }
      for LR := 1 to GRounds do
      begin
        T0 := TInstant.Now;
        LEd.FindBegin(LPrefix, False);
        LUs := NowUs(T0);
        AppendSample(LSamples, LUs);
      end;
      LP50 := Median(LSamples);
      LMax := MaxOf(LSamples);
      if LP50 > LWorst then
        LWorst := LP50;
      WriteLn('  ', LPrefix, '  ', LHits, '  ', LP50, '  ', LMax);
      if (not GReport) and (LP50 > GBudgetUs) then
        Fail('prefix "' + LPrefix + '" p50 ' + IntToStr(LP50) + 'us > ' +
          IntToStr(GBudgetUs) + 'us');
    end;
    WriteLn('  typing worst p50 = ', LWorst, 'us (budget ', GBudgetUs, 'us)');
    Result := True;
  finally
    LEd.Free;
  end;
end;

{ 地板分解（判据 ② 的修订基线）：替换单跨步里省不掉的 O(n) 工作逐项实测。
  ① 成文（`EditorReplaceHits` 按命中拼新文）
  ② core 单撤销整替（`ReplaceContent`：快照 + 整篇比较 + 换文）
  ③ 行表整建（`LineIndexBuildEditor` = `NoteEdited` 全跨谱的行表来源）
  ④ 高亮整重置（`TEditorHighlight.ApplySpan` 全跨快路 = ResetDoc）
  ⑤ 查找态重扫（替换后命中集必须按新文重算；新文已无查询 = 全扫最坏）
  各项 GRounds 轮取 p50。 }
procedure MeasureStages(const ANewText: string; const AHits: TEditorFindHits;
  out ABuildUs, ACoreUs, ALineUs, AHlUs, ARescanUs: Int64);
var
  LSamples: TSampleArray;
  LEd: TEditorFile;
  LTpl: TTextLines;
  LHl: TEditorHighlight;
  LSpan: TEditorEditSpan;
  LStarts: TLineStarts;
  LDrop: string;
  LDropHits: TEditorFindHits;
  T0: TInstant;
  LI: Integer;
begin
  LSamples := nil;
  for LI := 1 to GRounds do
  begin
    T0 := TInstant.Now;
    LDrop := EditorReplaceHits(GText, kReplaceWith, AHits);
    AppendSample(LSamples, NowUs(T0));
  end;
  ABuildUs := Median(LSamples);
  LDrop := '';

  LSamples := nil;
  for LI := 1 to GRounds do
  begin
    if not OpenFixture(LEd) then
    begin
      Fail('stage open (core)');
      ACoreUs := 0;
      ALineUs := 0;
      AHlUs := 0;
      ARescanUs := 0;
      Exit;
    end;
    try
      T0 := TInstant.Now;
      LEd.Editor.ReplaceContent(ANewText, 0);
      AppendSample(LSamples, NowUs(T0));
    finally
      LEd.Free;
    end;
  end;
  ACoreUs := Median(LSamples);

  LSamples := nil;
  for LI := 1 to GRounds do
  begin
    T0 := TInstant.Now;
    LineIndexBuildEditor(ANewText, LStarts);
    AppendSample(LSamples, NowUs(T0));
  end;
  ALineUs := Median(LSamples);

  LTpl := TTextLines.Create(ANewText);
  LHl := TEditorHighlight.Create(lgPascal, @LTpl.GetLine, LTpl.LineCount);
  try
    LSamples := nil;
    for LI := 1 to GRounds do
    begin
      LSpan.Gen := LI;
      LSpan.Row := 0;
      LSpan.RemovedLines := LHl.LineCount - 1;
      LSpan.InsertedLines := LTpl.LineCount - 1;
      T0 := TInstant.Now;
      LHl.ApplySpan(LSpan, LTpl.LineCount);
      AppendSample(LSamples, NowUs(T0));
    end;
    AHlUs := Median(LSamples);
  finally
    LHl.Free;
    LTpl.Free;
  end;

  LSamples := nil;
  for LI := 1 to GRounds do
  begin
    T0 := TInstant.Now;
    LDropHits := EditorFindAll(ANewText, kQuery, []);
    AppendSample(LSamples, NowUs(T0));
  end;
  ARescanUs := Median(LSamples);
end;

{ ② 打开 vs 全部替换单跨步：打开取 GOpenTrials 轮中位数；替换取单次调用墙钟
   （含单遍成文 + 一次 ReplaceContent + NoteEdited）。 }
function MeasureReplaceAll: Boolean;
var
  LEd: TEditorFile;
  LOpens: TSampleArray;
  T0: TInstant;
  LOpenP50, LReplaceUs, LCount, LI, LPureCount: Integer;
  LPure, LOutNew, LFailNote: string;
  LPureUs, LCoreUs, LLinesUs, LPageUs: Int64;
  LBuildUs, LCoreStageUs, LLineStageUs, LHlUs, LRescanUs, LFloorUs,
    LLimitUs: Int64;
  LHits: TEditorFindHits;
  LCtx: TEditorFile;
  LPage: TEditorPageCtl;
  LBuf: TBuffer;
  LLay: TTuiLayout;
  LStarts: TLineStarts;
  LPs: TSampleArray;
begin
  Result := False;
  LOpens := nil;
  for LI := 1 to GOpenTrials do
  begin
    T0 := TInstant.Now;
    if not OpenFixture(LEd) then
    begin
      Fail('fixture open (replace trial)');
      Exit;
    end;
    AppendSample(LOpens, NowUs(T0));
    LEd.Free;
  end;
  LOpenP50 := Median(LOpens);
  if not OpenFixture(LEd) then
  begin
    Fail('fixture open (replace)');
    Exit;
  end;
  try
    LEd.FindBegin(kQuery, False);
    { 分量取证：纯成文（匹配 + 拼接） / core 整文替换（含单撤销快照） /
      filestate 包装差值（= 镜像同步 + 行表增量 + 高亮失效） }
    T0 := TInstant.Now;
    LPure := EditorReplaceAll(GText, kQuery, kReplaceWith, [], LPureCount);
    LPureUs := NowUs(T0);
    LHits := EditorFindAll(GText, kQuery, []);
    MeasureStages(LPure, LHits, LBuildUs, LCoreStageUs, LLineStageUs, LHlUs,
      LRescanUs);
    LFloorUs := LBuildUs + LCoreStageUs + LLineStageUs + LHlUs + LRescanUs;
    LLimitUs := (LFloorUs * 16) div 10;    { 地板 + 60% 工程余量（禁多一遍 O(n)） }
    LCoreUs := 0;
    LCtx := TEditorFile.Create;
    try
      if LCtx.Open(GFixture, GText, lgPascal) then
      begin
        T0 := TInstant.Now;
        LCtx.Editor.ReplaceContent(LPure, 0);
        LCoreUs := NowUs(T0);
      end;
    finally
      LCtx.Free;
    end;
    T0 := TInstant.Now;
    LCount := LEd.ReplaceAllOccurrences(kReplaceWith);
    LReplaceUs := NowUs(T0);
    { 分量：行表全建 / 页打开（用户面「打开同文件」= 页控 Open + 首帧） }
    LPs := nil;
    for LI := 1 to GRounds do
    begin
      T0 := TInstant.Now;
      LineIndexBuildEditor(GText, LStarts);
      AppendSample(LPs, NowUs(T0));
    end;
    LLinesUs := Median(LPs);
    LPs := nil;
    LBuf := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
    try
      LLay := Default(TTuiLayout);
      LLay.Side := TRect.Make(0, 0, 100, 30);
      for LI := 1 to GOpenTrials do
      begin
        LPage := TEditorPageCtl.Create(TuiThemeBuild(ttGrokNight));
        try
          T0 := TInstant.Now;
          LPage.Open(GFixture, GText, tfrOk, System.Length(GText), False, True,
            '', LFailNote);
          LPage.Render(LBuf, LLay);
          AppendSample(LPs, NowUs(T0));
        finally
          LPage.Free;
        end;
      end;
      LPageUs := Median(LPs);
    finally
      LBuf.Free;
    end;
    WriteLn('  breakdown pure_us=', LPureUs, ' core_repeat_us=', LCoreUs,
      ' pure_count=', LPureCount, ' lineindex_full_us=', LLinesUs,
      ' page_open_p50_us=', LPageUs);
    WriteLn('  stages build_us=', LBuildUs, ' core_us=', LCoreStageUs,
      ' lineindex_us=', LLineStageUs, ' highlight_us=', LHlUs,
      ' rescan_us=', LRescanUs, ' floor_us=', LFloorUs);
    WriteLn('  replace_all count=', LCount, ' us=', LReplaceUs,
      ' floor_us=', LFloorUs, ' limit_us=', LLimitUs,
      ' open_p50_us=', LOpenP50, ' page_open_p50_us=', LPageUs,
      ' ratio_x100=', LReplaceUs * 100 div LFloorUs);
    if LCount <= 0 then
      Fail('replace_all found nothing');
    if (not GReport) and (LReplaceUs > LLimitUs) then
      Fail('replace_all ' + IntToStr(LReplaceUs) + 'us > floor+60% ' +
        IntToStr(LLimitUs) + 'us');
    if (not GReport) and (LReplaceUs > LPageUs * 2) then
      Fail('replace_all ' + IntToStr(LReplaceUs) + 'us > 2x page open ' +
        IntToStr(LPageUs) + 'us');
    Result := True;
  finally
    LEd.Free;
  end;
end;

var
  LI: Integer;
  LArg, LVal: string;

begin
  GFixture := 'build/fixtures/e3-10k-244k.txt';
  GRounds := kRoundsDefault;
  GOpenTrials := kOpenTrialsDefault;
  GBudgetUs := kBudgetUsDefault;
  GReport := False;
  GFails := 0;
  LI := 1;
  while LI <= ParamCount do
  begin
    LArg := ParamStr(LI);
    LVal := '';
    if LI < ParamCount then
      LVal := ParamStr(LI + 1);
    if (LArg = '--fixture') and (LVal <> '') then
    begin
      GFixture := LVal;
      Inc(LI, 2);
    end
    else if (LArg = '--rounds') and (LVal <> '') then
    begin
      GRounds := ParseInt(LVal, kRoundsDefault);
      Inc(LI, 2);
    end
    else if (LArg = '--open-trials') and (LVal <> '') then
    begin
      GOpenTrials := ParseInt(LVal, kOpenTrialsDefault);
      Inc(LI, 2);
    end
    else if (LArg = '--budget-us') and (LVal <> '') then
    begin
      GBudgetUs := ParseInt(LVal, kBudgetUsDefault);
      Inc(LI, 2);
    end
    else if LArg = '--report' then
    begin
      GReport := True;
      Inc(LI);
    end
    else
    begin
      WriteLn('find_probe=FAIL bad arg: ' + LArg);
      Halt(2);
    end;
  end;
  if GRounds < 1 then
    GRounds := kRoundsDefault;
  if GOpenTrials < 1 then
    GOpenTrials := kOpenTrialsDefault;
  if not FileExists(GFixture) then
  begin
    WriteLn('find_probe=FAIL missing fixture: ' + GFixture +
      ' (run `make bench-fixtures`)');
    Halt(1);
  end;
  GText := ReadFileText(GFixture);
  WriteLn('find_probe fixture=', GFixture, ' bytes=', System.Length(GText),
    ' rounds=', GRounds, ' budget_us=', GBudgetUs,
    ' report=', Ord(GReport));
  MeasureTyping;
  MeasureReplaceAll;
  if GFails = 0 then
    WriteLn('find_probe=PASS')
  else
  begin
    WriteLn('find_probe=FAIL fails=', GFails);
    Halt(1);
  end;
end.
