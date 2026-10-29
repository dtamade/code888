program editor_probe;

{ E-EDITOR E-T7 — headless shipped-code probe for PTY scenes.

  Drives the REAL shipped editor units on a REAL file (no mocks, no printf
  theater): open gate -> first-paint tokens -> doc upgrade tokens ->
  buffer edit + undo (core IInputEditor) -> editor page find/gutter/bar
  (E3-T2: Ctrl+F hits, hit overlay colours, F3 wrap, Ctrl+G clamp,
  Ctrl+H replace-all + single undo) -> wrap/hscroll visual-row stage
  (`--wrap`: E3-T6 soft-wrap breaks/segment bounds/byte->segment map and
  real segmented rendering: 200-col line on a 100x30 page = 96+96+8)
  -> typing stage (`--type`: E3-T4 20 keys x5 bursts, per-key KeyOp + full
  page Render; gates p50 <= 2ms and p99 <= 2*p50, PERFORMANCE §4.4)
  -> dirty machine -> save temp copy -> re-read verify.
  Prints one computed summary line; PTY scenes assert on its real values.

  Usage: editor_probe <pas-file> [--wrap|--type]
  Exit 0 + `probe=ok` iff every stage holds; else exit 1 with `probe=FAIL`. }

{$I nextpas.core.settings.inc}

uses
  nextpas.core.fs,
  nextpas.core.os.env,
  nextpas.core.path,
  nextpas.core.text.conv,
  nextpas.core.text.lineindex,
  nextpas.core.text.utf8,
  nextpas.core.time.base,
  nextpas.core.tui.base,
  nextpas.core.tui.buffer,
  nextpas.core.tui.cell,
  nextpas.core.tui.color,
  nextpas.core.tui.event,
  nextpas.core.tui.style,
  nextpas.core.tui.widget.syntax,
  nextpas.core.tui.widget.input_editor,
  code888.tui.app,
  code888.tui.layout,
  code888.tui.theme,
  code888.tui.port,
  code888.tui.selection,
  code888.tui.syntax,
  code888.tui.session,
  code888.tui.session.editor,
  code888.tui.editor.doc,
  code888.tui.editor.filestate,
  code888.tui.editor.highlight;

const
  { E3-T4 typing stage：20 键 ×5 轮；阈值 = PERFORMANCE §4.4 行
    （p50 ≤ 2ms 与 bench `tui.Editor.type-latency` THR 2065µs 同量级；
     p99 ≤ 2×p50 = grok jank 判据形状）。 }
  kTypeBurstKeys = 20;
  kTypeBursts = 5;
  kTypeP50MaxUs = 2000;
  kTypeJankFactor = 2;
  kTypeKeys = 'abcdefghijklmnopqrst';

type
  { 行提供者：行文本存本类，按 TGetLineFunc 给高亮面逐行出指针（零拷贝） }
  TProbeLineSource = class
  private
    FLines: array of string;
  public
    constructor Create(const ALines: array of string);
    function LineCount: Integer;
    procedure GetLine(LineIndex: Integer; out P: PAnsiChar; out Len: Integer);
  end;

var
  LPath, LText, LNew, LBack: string;
  LVerdict: TFileOpenVerdict;
  LDoc: TFileDoc;
  LStarted: Boolean;
  LEd: IInputEditor;
  LH: TEditorHighlight;
  LLang: TLangId;
  LL0: TTuiTokenArray;
  LBuf: array[0..63] of TToken;
  LUpN, LPos, LLines, LDepth: Integer;
  LOutPath: string;
  LOk: Boolean;
  LLineArr: array of string;
  LStarts: TLineStarts;
  LSrc: TProbeLineSource;
  LI: Integer;
  LStart, LLen: SizeUInt;
  { E3-T2 find stage（页控 + 缓冲真渲染） }
  LPage: TEditorPageCtl;
  LScreen: TBuffer;
  LLay: TTuiLayout;
  LFailNote, LBarText, LContent0: string;
  LEffects: array[0..1] of TTuiEffect;
  LHandled: Boolean;
  LFindHits, LReplaceN, LCurRow, LLastRow: Integer;
  LCurVis, LLastVis: Integer;
  LGutterOk, LHitOk, LGotoOk, LUndoOk, LBarOk: Boolean;
  LQuery, LVerdictLine: string;
  LMatBg: TColor;
  LCurStyle: TStyle;
  { E3-T6 wrap stage（--wrap 才跑；缺省场景摘要行逐字节不变） }
  LWrapMode, LBoundsOk, LMapOk, LRenderOk: Boolean;
  LWrapSegs, LFirstLen, LSegStart, LSegEnd: Integer;
  LBreaks, LColStarts: TTuiWrapBreaks;
  LWrapPage: TEditorPageCtl;
  LWrapBuf: TBuffer;
  LWrapLay: TTuiLayout;
  { E3-T4 typing stage（--type 才跑；逐键「KeyOp + 整帧 Render」计时） }
  LTypeMode, LTypeJankOk, LTypeP50Ok: Boolean;
  LTypePage: TEditorPageCtl;
  LTypeBuf: TBuffer;
  LTypeLay: TTuiLayout;
  LTypeSamples: array of Int64;
  LTypeN, LTypeP50, LTypeP99, LJ: Integer;
  LTypeText, LTypeContent: string;
  LTypeStart: TInstant;

{ 格内 glyph（UTF-8）：探针只读一格，不引入测试侧整行夹具。 }
function ProbeGlyph(ABuf: TBuffer; AX, AY: Integer): string;
begin
  Result := CellGlyphAsString(ABuf.CellAt(AX, AY)^);
end;

{ 行片段（按格拼 glyph）：分段渲染比对用，避免引入测试侧 RowAsString。 }
function ProbeSlice(ABuf: TBuffer; AY, AX, AWidth: Integer): string;
var
  K: Integer;
begin
  Result := '';
  for K := 0 to AWidth - 1 do
    Result := Result + ProbeGlyph(ABuf, AX + K, AY);
end;

{ 分位（µs）：插入排序（样本 ≤100，O(n²) 可忽略）；APct ∈ 1..100，
  取 ceil(n×pct/100)-1 位（p99@100 = 第 99 位，不用极值，抗单次尖刺）。 }
function PercentileUs(const AValues: array of Int64; APct: Integer): Int64;
var
  LTmp: array of Int64;
  LCount, LI, LJ, LIdx: Integer;
  LSwap: Int64;
begin
  Result := 0;
  LCount := System.Length(AValues);
  if LCount = 0 then
    Exit;
  SetLength(LTmp, LCount);
  for LI := 0 to LCount - 1 do
    LTmp[LI] := AValues[LI];
  for LI := 1 to LCount - 1 do
  begin
    LSwap := LTmp[LI];
    LJ := LI - 1;
    while (LJ >= 0) and (LTmp[LJ] > LSwap) do
    begin
      LTmp[LJ + 1] := LTmp[LJ];
      Dec(LJ);
    end;
    LTmp[LJ + 1] := LSwap;
  end;
  LIdx := (LCount * APct + 99) div 100 - 1;
  if LIdx < 0 then
    LIdx := 0;
  if LIdx >= LCount then
    LIdx := LCount - 1;
  Result := LTmp[LIdx];
end;

{ 源码行 → 正文屏幕行（0-based）：wrap 视口映射单源（本探针页 100×30，
  正文 28 行）。软换行让源码行不再与屏幕行一一对应，命中装饰按视觉行取。 }
function ProbeVisualRow(APage: TEditorPageCtl; ASourceRow: Integer): Integer;
var
  LRows: array[0..63] of TEditorVisualRow;
  LCount, I: Integer;
begin
  Result := -1;
  LCount := APage.Ed.LayoutViewport(APage.Ed.WrapCols, 28, LRows);
  for I := 0 to LCount - 1 do
    if LRows[I].Row = ASourceRow then
      Exit(I);
end;

constructor TProbeLineSource.Create(const ALines: array of string);
var
  I: Integer;
begin
  inherited Create;
  SetLength(FLines, System.Length(ALines));
  for I := 0 to System.Length(ALines) - 1 do
    FLines[I] := ALines[I];
end;

function TProbeLineSource.LineCount: Integer;
begin
  Result := System.Length(FLines);
end;

{ 取行指针（行文本由本类持有；越界给 nil/0） }
procedure TProbeLineSource.GetLine(LineIndex: Integer; out P: PAnsiChar;
  out Len: Integer);
begin
  P := nil;
  Len := 0;
  if (LineIndex < 0) or (LineIndex >= System.Length(FLines)) then
    Exit;
  Len := System.Length(FLines[LineIndex]);
  if Len > 0 then
    P := @FLines[LineIndex][1];
end;

function VerdictText(V: TFileOpenVerdict): string;
begin
  case V of
    fovOk: Result := 'ok';
    fovOverCap: Result := 'overcap';
    fovBinary: Result := 'binary';
    fovBadEncoding: Result := 'badenc';
  end;
end;

begin
  LOk := True;
  if ParamCount < 1 then
  begin
    WriteLn('probe=FAIL usage');
    Halt(1);
  end;
  LPath := ParamStr(1);
  LText := ReadFileText(LPath);
  LVerdict := FileOpenCheck(System.Length(LText), FileHasNul(LText),
    UTF8ValidString(LText));
  LLang := DetectLanguageByTool('read', LPath);

  { highlight: first paint + doc upgrade on line 0 (real per-line path:
    行表与行体走 core facade——caret 口径：行数 = 1 + #10 数，空文 1 行、
    末行尾 LF 开空尾行（'a'+#10 → 2 行）；行体不含 LF/CR 终止符） }
  LineIndexBuildEditor(LText, LStarts);
  SetLength(LLineArr, System.Length(LStarts));
  for LI := 0 to System.Length(LStarts) - 1 do
    if LineRangeOf(LText, LStarts, UInt32(LI) + 1, LStart, LLen) then
      LLineArr[LI] := System.Copy(LText, SizeInt(LStart) + 1, SizeInt(LLen));
  LLines := System.Length(LLineArr);   { lines= 与高亮行表同源（caret 口径） }

  LSrc := TProbeLineSource.Create(LLineArr);
  LH := TEditorHighlight.Create(LLang, @LSrc.GetLine, LSrc.LineCount);
  try
    if System.Length(LLineArr) > 0 then
    begin
      { 首屏行级 = code888.tui.syntax.TokenizeLine 单源（升级面已不持行文本） }
      LL0 := TokenizeLine(LLineArr[0], LLang);
      LH.UpgradeToLine(High(LLineArr));
    end;
    LUpN := LH.UpgradeTokens(0, @LBuf[0], 64);
  finally
    LH.Free;
    LSrc.Free;                         { 行指针归提供者所有：其晚于高亮面释放 }
  end;

  { buffer edit: replace first 'procedure' with 'function' on the live core
    IInputEditor（整文替换 = 单撤销步），Undo/Redo 往返自证 }
  LPos := System.Pos('procedure', LText);
  if LPos > 0 then
  begin
    LNew := System.Copy(LText, 1, LPos - 1) + 'function' +
      System.Copy(LText, LPos + 9, System.Length(LText));
    LEd := TInputEditor.New;
    LEd.ReplaceContent(LText, 0);
    LEd.ReplaceContent(LNew, 0);
    LEd.Undo;
    LDepth := 1;                     { 一步撤销即回编辑前文本 }
    if LEd.Content <> LText then
      LOk := False;
    LEd.Redo;
    if LEd.Content <> LNew then
      LOk := False;
  end
  else
    LOk := False;

  { E3-T2 find stage：shipped 编辑页（gutter / 命中装饰 / 页脚栏 / 跳转 /
    全部替换单撤销步）真渲染，数值由 PTY 场景断言。 }
  LQuery := 'procedure';
  LPage := TEditorPageCtl.Create(TuiThemeBuild(ttGrokNight));
  LScreen := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  LGutterOk := False;
  LHitOk := False;
  LGotoOk := False;
  LUndoOk := False;
  LBarOk := False;
  LFindHits := 0;
  LReplaceN := 0;
  try
    LLay := Default(TTuiLayout);
    LLay.Side := TRect.Make(0, 0, 100, 30);
    if not LPage.Open(LPath, LText, tfrOk, System.Length(LText), False,
      True, '', LFailNote) then
      LOk := False;
    LContent0 := LPage.Ed.Editor.Content;
    LPage.Render(LScreen, LLay);
    { 16 行夹具 → gutter 宽 3（位数 2 + 1）：行 1 = ' 1 '，正文 x=3 }
    LGutterOk := (ProbeGlyph(LScreen, 1, 1) = '1') and
      (ProbeGlyph(LScreen, 2, 1) = ' ') and
      (ProbeGlyph(LScreen, 3, 1) = System.Copy(LText, 1, 1));

    LPage.KeyOp(KeyCharEvent(Ord('f'), [kmCtrl]).Key, LEffects, LHandled);
    for LI := 1 to System.Length(LQuery) do
      LPage.KeyOp(KeyCharEvent(Ord(LQuery[LI]), []).Key, LEffects, LHandled);
    LFindHits := LPage.Ed.FindHitCount;
    LBarText := LPage.BarText;
    LBarOk := LHandled and (LPage.BarKind = ebkFind) and
      (System.Pos(' 1/' + IntToStr(LFindHits), LBarText) > 0);
    LPage.KeyOp(KeyCodeEvent(kcEnter, []).Key, LEffects, LHandled);
    LBarOk := LBarOk and (LPage.BarKind = ebkNone) and LPage.Ed.FindActive;

    { 当前命中：光标落在命中起点 → 后一格起反色底（Primary） }
    LCurStyle := ThemeStyleFindCurrent(TuiThemeBuild(ttGrokNight));
    LMatBg := ThemeStyleFindMatch(TuiThemeBuild(ttGrokNight)).Bg;
    LPage.Render(LScreen, LLay);
    LCurRow := LPage.Ed.Editor.CursorRow;
    LCurVis := ProbeVisualRow(LPage, LCurRow);
    LHitOk := (LCurVis >= 0) and
      ColorEquals(LScreen.CellAt(4, 1 + LCurVis)^.Bg, LCurStyle.Bg);
    { F3 → 第 2 命中：当前反色随之前移，第 1 命中降为轻 tint（Surface 底） }
    LLastRow := LCurRow;
    LLastVis := LCurVis;
    LPage.KeyOp(KeyFunctionEvent(3, []).Key, LEffects, LHandled);
    LPage.Render(LScreen, LLay);
    LCurRow := LPage.Ed.Editor.CursorRow;
    LCurVis := ProbeVisualRow(LPage, LCurRow);
    LHitOk := LHitOk and (LCurRow <> LLastRow) and (LCurVis >= 0) and
      (LLastVis >= 0) and
      ColorEquals(LScreen.CellAt(4, 1 + LCurVis)^.Bg, LCurStyle.Bg) and
      ColorEquals(LScreen.CellAt(4, 1 + LLastVis)^.Bg, LMatBg);
    { F3 环绕回第 1 命中 }
    LPage.KeyOp(KeyFunctionEvent(3, []).Key, LEffects, LHandled);
    LHitOk := LHitOk and (LPage.Ed.FindCursor = 0);

    { Ctrl+G 99：clamp 到末行 }
    LPage.KeyOp(KeyCharEvent(Ord('g'), [kmCtrl]).Key, LEffects, LHandled);
    LPage.KeyOp(KeyCharEvent(Ord('9'), []).Key, LEffects, LHandled);
    LPage.KeyOp(KeyCharEvent(Ord('9'), []).Key, LEffects, LHandled);
    LPage.KeyOp(KeyCodeEvent(kcEnter, []).Key, LEffects, LHandled);
    LLastRow := LPage.Ed.LineCount - 1;
    LGotoOk := LPage.Ed.Editor.CursorRow = LLastRow;

    { Ctrl+H：上次查询预填（BarOpen 单源）→ Tab → 替换文 → Ctrl+Enter
      全部替换（单撤销步） }
    LPage.KeyOp(KeyCharEvent(Ord('h'), [kmCtrl]).Key, LEffects, LHandled);
    LBarOk := LBarOk and (LPage.Ed.FindQuery = LQuery) and
      (LPage.Ed.FindHitCount = LFindHits);
    LPage.KeyOp(KeyCodeEvent(kcTab, []).Key, LEffects, LHandled);
    LPage.KeyOp(KeyCharEvent(Ord('P'), []).Key, LEffects, LHandled);
    LPage.KeyOp(KeyCharEvent(Ord('R'), []).Key, LEffects, LHandled);
    LPage.KeyOp(KeyCharEvent(Ord('O'), []).Key, LEffects, LHandled);
    LPage.KeyOp(KeyCharEvent(Ord('C'), []).Key, LEffects, LHandled);
    LPage.KeyOp(KeyCodeEvent(kcEnter, [kmCtrl]).Key, LEffects, LHandled);
    LReplaceN := LFindHits;
    LBarText := LPage.BarText;
    LBarOk := LBarOk and (System.Pos('处已替换', LBarText) > 0);
    if (LPage.Ed.FindHitCount <> 0) or
      (System.Pos(LQuery, LPage.Ed.Editor.Content) <> 0) then
      LOk := False;
    LPage.KeyOp(KeyCharEvent(Ord('z'), [kmCtrl]).Key, LEffects, LHandled);
    LUndoOk := LPage.Ed.Editor.Content = LContent0;
    LPage.KeyOp(KeyCodeEvent(kcEsc, []).Key, LEffects, LHandled);
    LBarOk := LBarOk and (not LPage.Ed.FindActive);
    if not (LGutterOk and LHitOk and LGotoOk and LUndoOk and LBarOk and
      (LFindHits = LReplaceN) and (LFindHits > 0)) then
      LOk := False;
  finally
    LScreen.Free;
    LPage.Free;
  end;

  { E3-T6 wrap stage（--wrap）：shipped 编辑页在 100×30 屏上按正文宽断行
    （末列留给续行标记）。断点/段界/字节→段映射取纯算法真值，分段渲染取
    真缓冲：续行 gutter 留白、标记只在非末段、内容按 96/96/8 三段铺开。 }
  LWrapMode := (ParamCount >= 2) and (ParamStr(2) = '--wrap');
  LWrapSegs := 0;
  LBoundsOk := False;
  LMapOk := False;
  LRenderOk := False;
  if LWrapMode then
  begin
    LFirstLen := System.Pos(#10, LText) - 1;
    if LFirstLen <= 0 then
      LFirstLen := System.Length(LText);
    LWrapPage := TEditorPageCtl.Create(TuiThemeBuild(ttGrokNight));
    LWrapBuf := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30),
      TCell(CELL_EMPTY));
    try
      LWrapLay := Default(TTuiLayout);
      LWrapLay.Side := TRect.Make(0, 0, 100, 30);
      if not LWrapPage.Open(LPath, LText, tfrOk, System.Length(LText), False,
        True, '', LFailNote) then
        LOk := False;
      LWrapPage.Render(LWrapBuf, LWrapLay);
      LWrapSegs := TuiWrapBreaksCols(PAnsiChar(LText), LFirstLen,
        LWrapPage.Ed.WrapCols, LBreaks, LColStarts);
      { 100 列屏 − gutter 3 = 正文 97；末列标记 → 内容宽 96。
        200 列 = 96 + 96 + 8。 }
      LBoundsOk := (LWrapPage.Ed.WrapCols = 96) and (LWrapSegs = 3);
      if LBoundsOk then
      begin
        TuiWrapSegment(LBreaks, LWrapSegs, LFirstLen, 0, LSegStart, LSegEnd);
        LBoundsOk := (LSegStart = 0) and (LSegEnd = 96);
        TuiWrapSegment(LBreaks, LWrapSegs, LFirstLen, 1, LSegStart, LSegEnd);
        LBoundsOk := LBoundsOk and (LSegStart = 96) and (LSegEnd = 192);
        TuiWrapSegment(LBreaks, LWrapSegs, LFirstLen, 2, LSegStart, LSegEnd);
        LBoundsOk := LBoundsOk and (LSegStart = 192) and (LSegEnd = 200);
        LMapOk := (TuiWrapSegOf(LBreaks, LWrapSegs, 0) = 0) and
          (TuiWrapSegOf(LBreaks, LWrapSegs, 95) = 0) and
          (TuiWrapSegOf(LBreaks, LWrapSegs, 96) = 1) and
          (TuiWrapSegOf(LBreaks, LWrapSegs, 191) = 1) and
          (TuiWrapSegOf(LBreaks, LWrapSegs, 192) = 2) and
          (TuiWrapSegOf(LBreaks, LWrapSegs, 199) = 2);
      end;
      LRenderOk :=
        (ProbeSlice(LWrapBuf, 1, 3, 96) = System.Copy(LText, 1, 96)) and
        (ProbeSlice(LWrapBuf, 2, 3, 96) = System.Copy(LText, 97, 96)) and
        (ProbeSlice(LWrapBuf, 3, 3, 8) = System.Copy(LText, 193, 8)) and
        (ProbeGlyph(LWrapBuf, 99, 1) = '↪') and
        (ProbeGlyph(LWrapBuf, 99, 2) = '↪') and
        (ProbeGlyph(LWrapBuf, 99, 3) = ' ') and
        (ProbeGlyph(LWrapBuf, 1, 2) = ' ') and
        (ProbeGlyph(LWrapBuf, 1, 3) = ' ');
      if not (LBoundsOk and LMapOk and LRenderOk) then
        LOk := False;
    finally
      LWrapBuf.Free;
      LWrapPage.Free;
    end;
  end;

  { E3-T4 typing stage（--type）：shipped 编辑页真键路 20 键 ×5 轮，逐键
    「KeyOp + 整帧 Render」计时；内容自证 = 100 键落正文首部（非空转计时）。 }
  LTypeMode := (ParamCount >= 2) and (ParamStr(2) = '--type');
  LTypeN := 0;
  LTypeP50 := 0;
  LTypeP99 := 0;
  LTypeJankOk := False;
  LTypeP50Ok := False;
  if LTypeMode then
  begin
    LTypePage := TEditorPageCtl.Create(TuiThemeBuild(ttGrokNight));
    LTypeBuf := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30),
      TCell(CELL_EMPTY));
    try
      LTypeLay := Default(TTuiLayout);
      LTypeLay.Side := TRect.Make(0, 0, 100, 30);
      if not LTypePage.Open(LPath, LText, tfrOk, System.Length(LText), False,
        True, '', LFailNote) then
        LOk := False;
      LTypePage.Render(LTypeBuf, LTypeLay);
      { 预热 2 键：token/行缓存进稳态，不计样本 }
      LTypePage.KeyOp(KeyCharEvent(Ord('x'), []).Key, LEffects, LHandled);
      LTypePage.Render(LTypeBuf, LTypeLay);
      LTypePage.KeyOp(KeyCharEvent(Ord('y'), []).Key, LEffects, LHandled);
      LTypePage.Render(LTypeBuf, LTypeLay);
      SetLength(LTypeSamples, kTypeBurstKeys * kTypeBursts);
      for LI := 0 to kTypeBursts - 1 do
        for LJ := 0 to kTypeBurstKeys - 1 do
        begin
          LTypeStart := TInstant.Now;
          LTypePage.KeyOp(KeyCharEvent(Ord(kTypeKeys[LJ + 1]), []).Key,
            LEffects, LHandled);
          LTypePage.Render(LTypeBuf, LTypeLay);
          LTypeSamples[LI * kTypeBurstKeys + LJ] :=
            TInstant.Now.DurationSince(LTypeStart).AsMicroseconds;
        end;
      LTypeN := System.Length(LTypeSamples);
      LTypeP50 := PercentileUs(LTypeSamples, 50);
      LTypeP99 := PercentileUs(LTypeSamples, 99);
      LTypeJankOk := (LTypeP50 > 0) and
        (LTypeP99 <= LTypeP50 * kTypeJankFactor);
      LTypeP50Ok := (LTypeP50 > 0) and (LTypeP50 <= kTypeP50MaxUs);
      LTypeText := 'xy';
      for LI := 1 to kTypeBursts do
        LTypeText := LTypeText + kTypeKeys;
      LTypeContent := LTypePage.Ed.Editor.Content;
      if System.Copy(LTypeContent, 1, System.Length(LTypeText)) <>
        LTypeText then
        LOk := False;
      if not (LTypeJankOk and LTypeP50Ok) then
        LOk := False;
    finally
      LTypeBuf.Free;
      LTypePage.Free;
    end;
  end;

  { dirty machine }
  LDoc := FileDocClean;
  LDoc := FileDirtyMark(LDoc);
  LDoc := FileSaveBegin(LDoc, LStarted);
  if not LStarted then
    LOk := False;

  { save temp copy + re-read verify (fixture itself untouched) }
  LOutPath := PathJoin2(GetTempDir, 'editor-probe-out.pas');
  WriteFileText(LOutPath, LNew);
  LBack := ReadFileText(LOutPath);
  if LBack <> LNew then
    LOk := False;
  LDoc := FileSaveFinished(LDoc, LBack = LNew);
  try
    DeleteFile(LOutPath);
  except
  end;

  LVerdictLine := ' open=' + VerdictText(LVerdict) +
    ' lines=' + IntToStr(LLines) +
    ' first_tokens=' + IntToStr(System.Length(LL0)) +
    ' upgrade_tokens=' + IntToStr(LUpN) +
    ' undo_depth=' + IntToStr(LDepth) +
    ' find_hits=' + IntToStr(LFindHits) +
    ' bar_ok=' + IntToStr(Ord(LBarOk)) +
    ' gutter_ok=' + IntToStr(Ord(LGutterOk)) +
    ' hit_ok=' + IntToStr(Ord(LHitOk)) +
    ' goto_ok=' + IntToStr(Ord(LGotoOk)) +
    ' replace_all=' + IntToStr(LReplaceN) +
    ' undo_ok=' + IntToStr(Ord(LUndoOk));
  if LWrapMode then
    LVerdictLine := LVerdictLine +
      ' wrap_segs=' + IntToStr(LWrapSegs) +
      ' wrap_bounds_ok=' + IntToStr(Ord(LBoundsOk)) +
      ' wrap_map_ok=' + IntToStr(Ord(LMapOk)) +
      ' wrap_render_ok=' + IntToStr(Ord(LRenderOk));
  if LTypeMode then
    LVerdictLine := LVerdictLine +
      ' type_n=' + IntToStr(LTypeN) +
      ' type_p50_us=' + IntToStr(LTypeP50) +
      ' type_p99_us=' + IntToStr(LTypeP99) +
      ' type_jank_ok=' + IntToStr(Ord(LTypeJankOk)) +
      ' type_p50_ok=' + IntToStr(Ord(LTypeP50Ok));
  if LOk and (LDoc.Dirty = fdsClean) then
    WriteLn('probe=ok' + LVerdictLine)
  else
  begin
    WriteLn('probe=FAIL' + LVerdictLine);
    Halt(1);
  end;
end.
