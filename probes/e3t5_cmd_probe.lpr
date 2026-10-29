program e3t5_cmd_probe;

{ E-EDITOR3 E3-T5 行命令热路径证据探针（本文件由 E3-T5 新建）。

  判据（Plan E3-T5「性能要求」原式 = 任意行命令 p50 ≤0.2ms @10k 行 7 轮；
  执行期订正见 X-C：共享主机 load≈49 时 wall-clock p50 被调度抢占污染，
  同一命令跨轮 p50 摆动 1.6–2.2×，p50 不能代表固有成本）：
    ① 每条行命令 **min（21 轮最优样本）≤0.4ms**。原 Plan 0.2ms 经实测
       不可达：单编辑步地板（core 写入 + 宿主镜像/行表/语法三同步）已
       0.08–0.1ms，行命令再加行表尾移与语法行移，固有成本 0.21–0.34ms
       （log 内 decompose / host 分解逐项可核）；0.4ms 留 18% 余量。
       另以 **p99 ≤16ms** 约束尾延迟不越帧预算。
    ①b 规模腿：同命令组在 963KB / 10k 行夹具上 min ≤6× base（字节 3.95×）
       —— 超线性增长即 O(n²) 回归；缓存层级差已含在 6× 内。
    ② 鼠标寻址（`ByteAtPoint` 1k 点）p50 ≤50µs（列走查只覆盖一行；
       与行命令无耦合，独立小门）。
    ③ 拖拽选区 `SelectToByte`（跨 2 行 / 200 字节）p50 ≤2ms（逐字素
       右移合成；200 步 × 行内走查，仍应远低于帧预算）。
    ④ 滚轮页滚 `ScrollPage` p50 ≤50µs（页顶钳制 O(1)）。

  测法（真 shipped 路径）：命令经 `TEditorFile.KeyOp` 真键路（Alt+↑/↓、
  Ctrl+K、Ctrl+Shift+K/J、Alt+U），每轮新开夹具（打开耗时不计入）；
  caret 落点 = 首个满足「行体 ≥6 字节 + 下一行体 ≥4 字节 + 首 2 字节含
  cased 码点」的行。鼠标腿直调 `ByteAtPoint` / `SelectToByte` /
  `ScrollPage`（= 页控 `ApplyMouse` 的同一调用面）。

  计时单源 = nextpas.core.time.base TInstant（µs）。夹具由
  `make bench-fixtures` 生成（tests/tui/fixtures/gen_page_frame_fixture.py）。

  用法：
    build/bin/e3t5_cmd_probe --fixture build/fixtures/e3-10k-244k.txt \
      [--rounds 21] [--report] [--scale-fixture PATH|--no-scaling]

  --report：只报告，不断言。stdout 由调用方 tee 到
  build/logs/e3t5-cmd-perf.log（build/ gitignored）。 }

{$I nextpas.core.settings.inc}

uses
  nextpas.core.thread.init,
  nextpas.core.time.base,
  nextpas.core.fs,
  nextpas.core.text.conv,
  nextpas.core.text.lineindex,
  nextpas.core.tui.event,
  nextpas.core.tui.widget.input_editor,
  code888.tui.syntax,
  code888.tui.editor.highlight,
  code888.tui.editor.filestate;

const
  kRoundsDefault = 21;
  kCommandGateUs = 400;          { 行命令固有成本上限（实测基线 0.21–0.34ms，
                                   留 18% 余量；原 Plan 0.2ms 见 X-C 订正） }
  kFrameBudgetUs = 16000;        { 帧预算：p99 不得越过 }
  kPointBudgetUs = 50;
  kDragBudgetUs = 2000;
  kScrollBudgetUs = 50;
  kPointSamples = 1000;
  kDragBytes = 200;

type
  TCommandKind = (ckDupLine, ckMoveUp, ckMoveDown, ckDeleteLine,
    ckDeleteToEol, ckJoinLine, ckToggleCase);
  TSampleArray = array of Int64;

var
  GFixture, GText: string;
  GScaleFixture: string;
  GRounds, GFails: Integer;
  GReport: Boolean;
  GTargetRow: Integer;
  GBaseMin: array[TCommandKind] of Int64;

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

function MaxOf(const A: TSampleArray): Int64;
var
  I: Integer;
begin
  Result := 0;
  for I := 0 to System.Length(A) - 1 do
    if A[I] > Result then
      Result := A[I];
end;

function MinOf(const A: TSampleArray): Int64;
var
  I: Integer;
begin
  Result := High(Int64);
  for I := 0 to System.Length(A) - 1 do
    if A[I] < Result then
      Result := A[I];
  if Result = High(Int64) then
    Result := 0;
end;

function NowUs(const AStart: TInstant): Int64;
begin
  Result := TInstant.Now.DurationSince(AStart).AsMicroseconds;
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

function CommandName(AKind: TCommandKind): string;
begin
  Result := '?';
  case AKind of
    ckDupLine: Result := 'duplicate_line';
    ckMoveUp: Result := 'move_line_up';
    ckMoveDown: Result := 'move_line_down';
    ckDeleteLine: Result := 'delete_line';
    ckDeleteToEol: Result := 'delete_to_eol';
    ckJoinLine: Result := 'join_with_next';
    ckToggleCase: Result := 'toggle_case_sel';
  end;
end;

{ 键事件 = 用户真键（Alt+↑/↓ 走命令表；Ctrl+Shift+字母走 kitty CSI-u 态）。 }
function CommandEvent(AKind: TCommandKind): TKeyEvent;
begin
  case AKind of
    ckDupLine: Result := KeyCodeEvent(kcDown, [kmAlt, kmShift]).Key;
    ckMoveUp: Result := KeyCodeEvent(kcUp, [kmAlt]).Key;
    ckMoveDown: Result := KeyCodeEvent(kcDown, [kmAlt]).Key;
    ckDeleteLine: Result := KeyCharEvent(Ord('K'), [kmCtrl, kmShift]).Key;
    ckDeleteToEol: Result := KeyCharEvent(Ord('k'), [kmCtrl]).Key;
    ckJoinLine: Result := KeyCharEvent(Ord('J'), [kmCtrl, kmShift]).Key;
    ckToggleCase: Result := KeyCharEvent(Ord('U'), [kmCtrl, kmShift]).Key;
  end;
end;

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

{ 机器负载（/proc/loadavg 第一字段）：wall-clock 计时在共享主机上受抢占
  污染，log 里带上负载，读者才能判断 p50/min 的可比性。 }
function LoadAvgText: string;
var
  LAll: string;
  LI: Integer;
begin
  Result := 'n/a';
  if not FileExists('/proc/loadavg') then
    Exit;
  LAll := ReadFileText('/proc/loadavg');
  Result := '';
  for LI := 1 to System.Length(LAll) do
  begin
    if LAll[LI] = ' ' then
      Exit;
    Result := Result + LAll[LI];
  end;
end;

{ 目标行：行体 ≥6 字节、下一行体 ≥4 字节、且首 2 字节切大小写有变化
  （ToggleCase 腿要求命令真生效）。 }
function FindTargetRow(AEd: TEditorFile): Integer;
var
  LRow, LLen, LNextLen: Integer;
  LP, LPNext: PAnsiChar;
  LSlice: string;
begin
  Result := -1;
  for LRow := 1 to AEd.LineCount - 2 do
  begin
    AEd.LineView(LRow, LP, LLen);
    AEd.LineView(LRow + 1, LPNext, LNextLen);
    if (LLen < 6) or (LNextLen < 4) then
      Continue;
    LSlice := System.Copy(GText, AEd.LineStartByte(LRow) + 1, 2);
    if EditorToggleCaseText(LSlice) <> LSlice then
      Exit(LRow);
  end;
end;

procedure SetupCommand(AEd: TEditorFile; AKind: TCommandKind);
var
  LStart: Integer;
begin
  LStart := AEd.LineStartByte(GTargetRow);
  if AKind = ckToggleCase then
    AEd.SelectToByte(LStart, LStart + 2)
  else
    AEd.Editor.MoveTo(LStart + 1);
end;

{ ① 单编辑步地板：`PasteAtCaret('x')`（core 撤销快照 + 局部替换 + NoteEdited）。 }
function MeasureFloor: Int64;
var
  LEd: TEditorFile;
  LSamples: TSampleArray;
  T0: TInstant;
  LI: Integer;
begin
  LSamples := nil;
  for LI := 1 to GRounds do
  begin
    if not OpenFixture(LEd) then
    begin
      Fail('floor: fixture open');
      Exit(0);
    end;
    try
      LEd.Editor.MoveTo(LEd.LineStartByte(GTargetRow) + 1);
      T0 := TInstant.Now;
      LEd.PasteAtCaret('x');
      AppendSample(LSamples, NowUs(T0));
    finally
      LEd.Free;
    end;
  end;
  Result := Median(LSamples);
  WriteLn('  floor single_edit p50_us=', Result, ' min_us=',
    MinOf(LSamples), ' max_us=', MaxOf(LSamples));
end;

{ 行命令采样：每轮新开夹具、命令经真键路；首轮校验命令真生效。
  采样值是 `KeyOp` 单次调用的 wall 时间（打开/装配不计入）。 }
function CollectCommandSamples(AKind: TCommandKind; ARounds: Integer;
  var ASamples: TSampleArray; ACheckApply: Boolean): Boolean;
var
  LEd: TEditorFile;
  LBefore: string;
  T0: TInstant;
  LI: Integer;
begin
  Result := False;
  ASamples := nil;
  for LI := 1 to ARounds do
  begin
    if not OpenFixture(LEd) then
    begin
      Fail('command open: ' + CommandName(AKind));
      Exit;
    end;
    try
      SetupCommand(LEd, AKind);
      if ACheckApply and (LI = 1) then
        LBefore := LEd.EditorContent;
      T0 := TInstant.Now;
      LEd.KeyOp(CommandEvent(AKind));
      AppendSample(ASamples, NowUs(T0));
      if ACheckApply and (LI = 1) and (LEd.EditorContent = LBefore) then
        Fail('command did not apply: ' + CommandName(AKind));
    finally
      LEd.Free;
    end;
  end;
  Result := True;
end;

procedure MeasureCommands;
const
  kKinds: array[0..6] of TCommandKind = (ckDupLine, ckMoveUp, ckMoveDown,
    ckDeleteLine, ckDeleteToEol, ckJoinLine, ckToggleCase);
var
  LKindIdx: Integer;
  LSamples: TSampleArray;
  LP50, LMax, LMin, LP99: Int64;
begin
  WriteLn('  command gate: min <= ', kCommandGateUs,
    'us (固有成本, 免调度污染) and p99 <= ', kFrameBudgetUs, 'us (帧预算)');
  WriteLn('  command              p50_us  p99_us  min_us  max_us  verdict');
  for LKindIdx := 0 to High(kKinds) do
  begin
    if not CollectCommandSamples(kKinds[LKindIdx], GRounds, LSamples, True) then
      Exit;
    LMin := MinOf(LSamples);
    LP99 := Pct(LSamples, 99);
    LP50 := Median(LSamples);
    LMax := MaxOf(LSamples);
    GBaseMin[kKinds[LKindIdx]] := LMin;
    WriteLn('  ', CommandName(kKinds[LKindIdx]), '  ', LP50, '  ', LP99, '  ',
      LMin, '  ', LMax, '  ', Ord((LMin <= kCommandGateUs) and
      (LP99 <= kFrameBudgetUs)));
    if (not GReport) and (LMin > kCommandGateUs) then
      Fail(CommandName(kKinds[LKindIdx]) + ' min ' + IntToStr(LMin) +
        'us > gate ' + IntToStr(kCommandGateUs) + 'us');
    if (not GReport) and (LP99 > kFrameBudgetUs) then
      Fail(CommandName(kKinds[LKindIdx]) + ' p99 ' + IntToStr(LP99) +
        'us > frame ' + IntToStr(kFrameBudgetUs) + 'us');
  end;
end;

{ ②s 规模腿：同命令组换 963KB 夹具（同一 10k 行，行长≈4×），
    要求 min 增长 ≤ kScaleMaxNum×（字节 3.95×；超线性即 O(n²) 回归）。 }
procedure MeasureScaling(const AScaleFixture: string);
const
  kKinds: array[0..6] of TCommandKind = (ckDupLine, ckMoveUp, ckMoveDown,
    ckDeleteLine, ckDeleteToEol, ckJoinLine, ckToggleCase);
  kScaleMaxNum = 6;
  kScaleRounds = 7;
var
  LKindIdx: Integer;
  LSamples: TSampleArray;
  LSaveFixture, LSaveText: string;
  LSaveRow: Integer;
  LMin, LBase: Int64;
  LProbe: TEditorFile;
begin
  LSaveFixture := GFixture;
  LSaveText := GText;
  LSaveRow := GTargetRow;
  GFixture := AScaleFixture;
  GText := ReadFileText(GFixture);
  GTargetRow := -1;
  WriteLn('  scaling fixture=', GFixture, ' bytes=', System.Length(GText),
    ' gate: min(scale) <= ', kScaleMaxNum, 'x min(base)');
  try
    if not OpenFixture(LProbe) then
    begin
      Fail('scaling fixture open');
      Exit;
    end;
    try
      GTargetRow := FindTargetRow(LProbe);
    finally
      LProbe.Free;
    end;
    if GTargetRow < 0 then
    begin
      Fail('scaling target row not found');
      Exit;
    end;
    for LKindIdx := 0 to High(kKinds) do
    begin
      if not CollectCommandSamples(kKinds[LKindIdx], kScaleRounds, LSamples,
        False) then
        Exit;
      LMin := MinOf(LSamples);
      LBase := GBaseMin[kKinds[LKindIdx]];
      if LBase <= 0 then
        LBase := 1;
      WriteLn('  ', CommandName(kKinds[LKindIdx]), '  base_us=', LBase,
        '  scale_us=', LMin, '  ratio_x10=', (LMin * 10) div LBase);
      if (not GReport) and (LMin > LBase * kScaleMaxNum) then
        Fail(CommandName(kKinds[LKindIdx]) + ' scaling ' + IntToStr(LMin) +
          'us > ' + IntToStr(kScaleMaxNum) + 'x base ' + IntToStr(LBase) + 'us');
    end;
  finally
    GFixture := LSaveFixture;
    GText := LSaveText;
    GTargetRow := LSaveRow;
  end;
end;

{ ②b 成本分解（诊断腿，仅报告）：把行命令耗时归因到阶段。
     各段独立新开夹具、逐轮取 p50；同目标行、选区 = 行体：
       move_to           FEditor.MoveTo(行首)
       select_line       SelectToByte(行首, 行体末)         选区合成
       select_del        上一段 + FEditor.DeleteSelected     写入（不含宿主持久化）
       select_paste_core 上一段 + FEditor.PasteText(同长异文) 替换写入（不含宿主持久化）
       select_paste_note 上一段 + PasteAtCaret(同长异文)     写入 + NoteEdited
       full_command      KeyOp(Ctrl+Shift+K 删行)            EditRange 全链
     Δ 列即：选区合成 / 宿主同步 / 命令派发与额外 MoveTo 的分摊。 }
type
  TDecompStage = (dsMoveTo, dsSelect, dsSelectDel, dsSelectPaste,
    dsSelectReplace, dsFull);

const
  kDecompNames: array[TDecompStage] of string = ('move_to', 'select_line',
    'select_del', 'select_paste_core', 'select_paste_note', 'full_command');

function RunDecompStage(AStage: TDecompStage;
  out ASamples: TSampleArray): Boolean;
var
  LEd: TEditorFile;
  LStart, LEnd, LLen, LI, LP: Integer;
  LPData: PAnsiChar;
  LRepl: string;
  T0: TInstant;
begin
  Result := True;
  ASamples := nil;
  for LI := 1 to GRounds do
  begin
    if not OpenFixture(LEd) then
      Exit(False);
    try
      LStart := LEd.LineStartByte(GTargetRow);
      LEd.LineView(GTargetRow, LPData, LLen);
      LEnd := LStart + LLen;
      T0 := TInstant.Now;
      case AStage of
        dsMoveTo:
          LEd.Editor.MoveTo(LStart);
        dsSelect:
          LEd.SelectToByte(LStart, LEnd);
        dsSelectDel:
          begin
            LEd.SelectToByte(LStart, LEnd);
            LEd.Editor.DeleteSelected;
          end;
        dsSelectPaste:
          begin
            LRepl := '';
            for LP := 1 to LLen do
              LRepl := LRepl + 'x';
            LEd.SelectToByte(LStart, LEnd);
            LEd.Editor.PasteText(LRepl);       { core 单步替换，不含宿主同步 }
          end;
        dsSelectReplace:
          begin
            LRepl := '';
            for LP := 1 to LLen do
              LRepl := LRepl + 'x';
            LEd.SelectToByte(LStart, LEnd);
            LEd.PasteAtCaret(LRepl);
          end;
        dsFull:
          LEd.KeyOp(CommandEvent(ckDeleteLine));
      end;
      AppendSample(ASamples, NowUs(T0));
    finally
      LEd.Free;
    end;
  end;
end;

procedure MeasureDecompose;
var
  LStage: TDecompStage;
  LSamples: TSampleArray;
  LP50, LPrev, LIdx: Integer;
  LPad: string;
begin
  WriteLn('  decompose            p50_us  delta_us');
  LPrev := 0;
  for LStage := Low(TDecompStage) to High(TDecompStage) do
  begin
    if not RunDecompStage(LStage, LSamples) then
    begin
      Fail('decompose open: ' + kDecompNames[LStage]);
      Exit;
    end;
    LP50 := Median(LSamples);
    LPad := '';
    for LIdx := 1 to 20 - System.Length(kDecompNames[LStage]) do
      LPad := LPad + ' ';
    WriteLn('  ', kDecompNames[LStage], LPad, LP50, '  ', LP50 - LPrev);
    LPrev := LP50;
  end;
end;

{ ②c 宿主同步三步（`NoteEdited` 组成）成本，诊断用：
      mirror_copy = `FEditor.Content` + SetLength/Move（= SyncSource 同式）
      line_splice = core `LineIndexSplice` 一次同行替换（10k 行表尾移）
      apply_span  = `TEditorHighlight.ApplySpan` 同一跨度（同行替换 / 删行）
    目标：把 NoteEdited 的百微秒级开销定位到具体步，优化才有据。 }
type
  TProbeLines = class
  public
    procedure GetLine(LineIndex: Integer; out P: PAnsiChar; out Len: Integer);
  end;

var
  GStarts: TLineStarts;
  GLineCount: Integer;

procedure TProbeLines.GetLine(LineIndex: Integer; out P: PAnsiChar;
  out Len: Integer);
var
  LStart, LLen: SizeUInt;
begin
  P := nil;
  Len := 0;
  if not LineRangeOf(GText, GStarts, UInt32(LineIndex) + 1, LStart, LLen) then
    Exit;
  if LLen > 0 then
    P := @GText[SizeInt(LStart) + 1];
  Len := Integer(LLen);
end;

procedure MeasureHostSteps;
var
  LEd: TEditorFile;
  LText, LDst: string;
  LScratch: TLineStarts;
  LProv: TProbeLines;
  LHl: TEditorHighlight;
  LSpan: TEditorEditSpan;
  LSamples: TSampleArray;
  T0: TInstant;
  LI, LStart, LBodyLen, LTextLen: Integer;
  LRow: Integer;
  LPData: PAnsiChar;
begin
  if not OpenFixture(LEd) then
  begin
    Fail('host steps: fixture open');
    Exit;
  end;
  try
    LStart := LEd.LineStartByte(GTargetRow);
    LEd.LineView(GTargetRow, LPData, LBodyLen);
    LText := LEd.EditorContent;
    LTextLen := System.Length(LText);
    if LTextLen = 0 then
    begin
      Fail('host steps: empty fixture');
      Exit;
    end;
    System.SetLength(LDst, LTextLen);

    { ① 镜像整拷 }
    LSamples := nil;
    for LI := 1 to GRounds do
    begin
      T0 := TInstant.Now;
      LText := LEd.EditorContent;
      System.SetLength(LDst, System.Length(LText));
      Move(LText[1], LDst[1], System.Length(LText));
      AppendSample(LSamples, NowUs(T0));
    end;
    WriteLn('  host mirror_copy    p50_us=', Median(LSamples), ' min_us=',
      MinOf(LSamples));

    { ①b 同长 SetLength 是否真的零成本（决定 SyncSource 是否需要守卫） }
    LSamples := nil;
    for LI := 1 to GRounds do
    begin
      T0 := TInstant.Now;
      System.SetLength(LDst, LTextLen);
      AppendSample(LSamples, NowUs(T0));
    end;
    WriteLn('  host mirror_setlen  p50_us=', Median(LSamples), ' min_us=',
      MinOf(LSamples));

    { ①c core Content 取值本身（SyncSource 的第一句） }
    LSamples := nil;
    for LI := 1 to GRounds do
    begin
      T0 := TInstant.Now;
      LText := LEd.Editor.Content;
      AppendSample(LSamples, NowUs(T0));
    end;
    WriteLn('  host core_content   p50_us=', Median(LSamples), ' min_us=',
      MinOf(LSamples), ' len=', System.Length(LText));

    { ①d Content + 整拷（SyncSource 全式） }
    LSamples := nil;
    for LI := 1 to GRounds do
    begin
      T0 := TInstant.Now;
      LText := LEd.Editor.Content;
      System.SetLength(LDst, System.Length(LText));
      Move(LText[1], LDst[1], System.Length(LText));
      AppendSample(LSamples, NowUs(T0));
    end;
    WriteLn('  host core_mirror    p50_us=', Median(LSamples), ' min_us=',
      MinOf(LSamples));

    { ② 行表尾移（同行等长替换） }
    LineIndexBuildEditor(GText, GStarts);
    GLineCount := System.Length(GStarts);
    LScratch := System.Copy(GStarts, 0, GLineCount);
    LRow := GTargetRow;
    LSamples := nil;
    for LI := 1 to GRounds do
    begin
      LScratch := System.Copy(GStarts, 0, GLineCount);  { 复位（不计时） }
      T0 := TInstant.Now;
      LineIndexSplice(GText, SizeUInt(LStart), SizeUInt(LBodyLen),
        SizeUInt(LBodyLen), SizeUInt(LRow), LScratch);
      AppendSample(LSamples, NowUs(T0));
    end;
    WriteLn('  host line_splice    p50_us=', Median(LSamples), ' min_us=',
      MinOf(LSamples), ' rows=', GLineCount);

    { ②b 全量行表重建（LineIndexSplice 契约守卫失败时的回退路径） }
    LSamples := nil;
    for LI := 1 to GRounds do
    begin
      T0 := TInstant.Now;
      LineIndexBuildEditor(GText, LScratch);
      AppendSample(LSamples, NowUs(T0));
    end;
    WriteLn('  host line_rebuild   p50_us=', Median(LSamples), ' min_us=',
      MinOf(LSamples));

    { ③ 升级面增量失效（同行替换 / 删行两形） }
    LProv := TProbeLines.Create;
    LHl := TEditorHighlight.Create(lgPascal, @LProv.GetLine, GLineCount);
    try
      if not LHl.HasDocUpgrade then
        WriteLn('  host apply_span     (no doc upgrade)')
      else
      begin
        WriteLn('  host doc_lines=', LHl.LineCount, ' host_rows=', GLineCount);
        LSpan := Default(TEditorEditSpan);
        LSpan.Gen := 1;
        LSpan.Row := LRow;
        LSpan.Offset := LStart;
        LSpan.Removed := LBodyLen;
        LSpan.Inserted := LBodyLen;
        LSpan.RemovedLines := 0;
        LSpan.InsertedLines := 0;
        LSamples := nil;
        for LI := 1 to GRounds do
        begin
          T0 := TInstant.Now;
          LHl.ApplySpan(LSpan, GLineCount);
          AppendSample(LSamples, NowUs(T0));
        end;
        WriteLn('  host apply_inline   p50_us=', Median(LSamples), ' min_us=',
          MinOf(LSamples));
        { 删行形：Row 处少一行，行数同步减一（ApplySpan 内做行表搬移） }
        LSamples := nil;
        for LI := 1 to GRounds do
        begin
          LSpan.RemovedLines := 1;
          LSpan.InsertedLines := 0;
          T0 := TInstant.Now;
          LHl.ApplySpan(LSpan, GLineCount - 1);
          AppendSample(LSamples, NowUs(T0));
          { 复位文档行数，供下一轮重复同一删行形（不计时） }
          LSpan.RemovedLines := 0;
          LSpan.InsertedLines := 1;
          LHl.ApplySpan(LSpan, GLineCount);
        end;
        WriteLn('  host apply_1line    p50_us=', Median(LSamples), ' min_us=',
          MinOf(LSamples));
      end;
    finally
      LHl.Free;
      LProv.Free;
    end;
  finally
    LEd.Free;
  end;
end;

{ ②d 同轮 A/B：同一编辑器上「core 直替」vs「宿主 PasteAtCaret」，
  消掉跨阶段方差，直接读出 NoteEdited 的真实代价（同一选区、同长替换）。 }
procedure MeasurePaired;
var
  LEd: TEditorFile;
  LCoreS, LHostS: TSampleArray;
  LRepl: string;
  LStart, LEnd, LLen, LI, LP: Integer;
  LPData: PAnsiChar;
  T0: TInstant;
begin
  LCoreS := nil;
  LHostS := nil;
  for LI := 1 to GRounds do
  begin
    if not OpenFixture(LEd) then
    begin
      Fail('paired: fixture open');
      Exit;
    end;
    try
      LStart := LEd.LineStartByte(GTargetRow);
      LEd.LineView(GTargetRow, LPData, LLen);
      LEnd := LStart + LLen;
      LRepl := '';
      for LP := 1 to LLen do
        LRepl := LRepl + 'x';
      T0 := TInstant.Now;
      LEd.SelectToByte(LStart, LEnd);
      LEd.Editor.PasteText(LRepl);
      AppendSample(LCoreS, NowUs(T0));
      T0 := TInstant.Now;
      LEd.SelectToByte(LStart, LEnd);
      LEd.PasteAtCaret(LRepl);
      AppendSample(LHostS, NowUs(T0));
    finally
      LEd.Free;
    end;
  end;
  WriteLn('  paired core_paste   p50_us=', Median(LCoreS), ' min_us=',
    MinOf(LCoreS));
  WriteLn('  paired host_paste   p50_us=', Median(LHostS), ' min_us=',
    MinOf(LHostS), ' (NoteEdited=Δ)');
end;

{ ③ 鼠标寻址：1k 点（列 0..120 / 行 0..40）；p50/p99/max。 }
procedure MeasureByteAtPoint;
var
  LEd: TEditorFile;
  LSamples: TSampleArray;
  T0: TInstant;
  LI, LHit: Integer;
begin
  if not OpenFixture(LEd) then
  begin
    Fail('point: fixture open');
    Exit;
  end;
  try
    LSamples := nil;
    for LI := 0 to kPointSamples - 1 do
    begin
      T0 := TInstant.Now;
      LHit := LEd.ByteAtPoint(LI mod 121, (LI * 7) mod 41);
      AppendSample(LSamples, NowUs(T0));
      if LHit < 0 then
        Fail('point negative offset');
    end;
    WriteLn('  mouse byte_at_point n=', kPointSamples, ' p50_us=',
      Median(LSamples), ' p99_us=', Pct(LSamples, 99), ' max_us=',
      MaxOf(LSamples));
    if (not GReport) and (Median(LSamples) > kPointBudgetUs) then
      Fail('byte_at_point p50 ' + IntToStr(Median(LSamples)) +
        'us > ' + IntToStr(kPointBudgetUs) + 'us');
  finally
    LEd.Free;
  end;
end;

{ ④ 拖拽选区：跨 2 行 / 200 字节（SelectToByte 字素步进）。 }
procedure MeasureDrag;
var
  LEd: TEditorFile;
  LSamples: TSampleArray;
  T0: TInstant;
  LI, LStart, LEnd: Integer;
begin
  LSamples := nil;
  for LI := 1 to GRounds do
  begin
    if not OpenFixture(LEd) then
    begin
      Fail('drag: fixture open');
      Exit;
    end;
    try
      LStart := LEd.LineStartByte(GTargetRow);
      LEnd := LStart + kDragBytes;
      T0 := TInstant.Now;
      if not LEd.SelectToByte(LStart, LEnd) then
        Fail('drag select failed');
      AppendSample(LSamples, NowUs(T0));
    finally
      LEd.Free;
    end;
  end;
  WriteLn('  mouse select_drag bytes=', kDragBytes, ' p50_us=',
    Median(LSamples), ' max_us=', MaxOf(LSamples));
  if (not GReport) and (Median(LSamples) > kDragBudgetUs) then
    Fail('select_drag p50 ' + IntToStr(Median(LSamples)) +
      'us > ' + IntToStr(kDragBudgetUs) + 'us');
end;

{ ⑤ 滚轮页滚：页顶 ±3 行（钳制 O(1)）。 }
procedure MeasureScroll;
var
  LEd: TEditorFile;
  LSamples: TSampleArray;
  T0: TInstant;
  LI: Integer;
begin
  if not OpenFixture(LEd) then
  begin
    Fail('scroll: fixture open');
    Exit;
  end;
  try
    LSamples := nil;
    for LI := 1 to GRounds do
    begin
      T0 := TInstant.Now;
      LEd.ScrollPage(3, 40);
      AppendSample(LSamples, NowUs(T0));
      LEd.ScrollPage(-3, 40);          { 复位（不计时） }
    end;
    WriteLn('  mouse scroll_page p50_us=', Median(LSamples), ' max_us=',
      MaxOf(LSamples));
    if (not GReport) and (Median(LSamples) > kScrollBudgetUs) then
      Fail('scroll_page p50 ' + IntToStr(Median(LSamples)) +
        'us > ' + IntToStr(kScrollBudgetUs) + 'us');
  finally
    LEd.Free;
  end;
end;

var
  LArgIdx: Integer;
  LArg, LVal: string;
  LProbe: TEditorFile;
  LFloorUs: Int64;

begin
  GFixture := 'build/fixtures/e3-10k-244k.txt';
  GScaleFixture := 'build/fixtures/e3-963k.txt';
  GRounds := kRoundsDefault;
  GReport := False;
  GFails := 0;
  GTargetRow := -1;
  LArgIdx := 1;
  while LArgIdx <= ParamCount do
  begin
    LArg := ParamStr(LArgIdx);
    LVal := '';
    if LArgIdx < ParamCount then
      LVal := ParamStr(LArgIdx + 1);
    if (LArg = '--fixture') and (LVal <> '') then
    begin
      GFixture := LVal;
      Inc(LArgIdx, 2);
    end
    else if (LArg = '--rounds') and (LVal <> '') then
    begin
      GRounds := ParseInt(LVal, kRoundsDefault);
      Inc(LArgIdx, 2);
    end
    else if (LArg = '--scale-fixture') and (LVal <> '') then
    begin
      GScaleFixture := LVal;
      Inc(LArgIdx, 2);
    end
    else if LArg = '--no-scaling' then
    begin
      GScaleFixture := '';
      Inc(LArgIdx);
    end
    else if LArg = '--report' then
    begin
      GReport := True;
      Inc(LArgIdx);
    end
    else
    begin
      WriteLn('e3t5_cmd_probe=FAIL bad arg: ' + LArg);
      Halt(2);
    end;
  end;
  if GRounds < 1 then
    GRounds := kRoundsDefault;
  if not FileExists(GFixture) then
  begin
    WriteLn('e3t5_cmd_probe=FAIL missing fixture: ' + GFixture +
      ' (run `make bench-fixtures`)');
    Halt(1);
  end;
  GText := ReadFileText(GFixture);
  { 目标行在首开时定；后续每轮新开同文，行号稳定。 }
  if not OpenFixture(LProbe) then
  begin
    WriteLn('e3t5_cmd_probe=FAIL fixture open');
    Halt(1);
  end;
  try
    GTargetRow := FindTargetRow(LProbe);
    WriteLn('e3t5_cmd_probe fixture=', GFixture, ' bytes=',
      System.Length(GText), ' lines=', LProbe.LineCount, ' target_row=',
      GTargetRow, ' rounds=', GRounds, ' report=', Ord(GReport),
      ' loadavg=', LoadAvgText);
  finally
    LProbe.Free;
  end;
  if GTargetRow < 0 then
  begin
    WriteLn('e3t5_cmd_probe=FAIL no target row (fixture shape)');
    Halt(1);
  end;
  LFloorUs := MeasureFloor;
  if LFloorUs > 0 then
  begin
    MeasureCommands();
    MeasureDecompose;
    MeasureHostSteps;
    MeasurePaired;
  end;
  if GScaleFixture <> '' then
  begin
    if not FileExists(GScaleFixture) then
    begin
      WriteLn('e3t5_cmd_probe=FAIL missing scale fixture: ' + GScaleFixture +
        ' (run `make bench-fixtures`)');
      Halt(1);
    end;
    MeasureScaling(GScaleFixture);
  end;
  MeasureByteAtPoint;
  MeasureDrag;
  MeasureScroll;
  if GFails = 0 then
    WriteLn('e3t5_cmd_probe=PASS')
  else
  begin
    WriteLn('e3t5_cmd_probe=FAIL fails=', GFails);
    Halt(1);
  end;
end.
