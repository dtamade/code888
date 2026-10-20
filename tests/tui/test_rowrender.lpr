program test_rowrender;

{ E3-T3 W1b — 单源行渲染服务门测：
  ① `TuiRowWrite(AWidth<=0)` 与旧 `RenderRow` 逐 cell 等价（等价安全网；
     含 token/选区/tab/CJK/emoji/空行/长 token）；
  ② 列映射窗口：`AWidth>0` 只扫/只写可见前缀（窗口外哨兵不动），
     窗口内与整行渲染同字节；
  ③ 行缓存：键全等 + 回读抽检一致 → 命中不触缓冲；`Invalidate` 后重写且
     token 池仍命中（TokHits）；缓冲被外部改写 → 回读失配重写；
  ④ token 池：`RenderLine` 未命中行缓存时按键命中供词（TokHits），内容/
     语言/世代/源标识变化必重取（TokCalls）；
  ⑤ 计数器与 `InvalidateAll` 归零；`TuiSelRunsHash` 与 render.SelRunsHash 同值；
  ⑥ 稳态零堆分配（memtrack 真装；20 次命中轮 allocs == 0）。
  失败即 Halt(1)。 }

{$I nextpas.core.settings.inc}

uses
  nextpas.core.test,
  nextpas.core.bench.memtrack,
  nextpas.core.checksum.fnv64,
  nextpas.core.tui.base,
  nextpas.core.tui.buffer,
  nextpas.core.tui.cell,
  nextpas.core.tui.color,
  nextpas.core.tui.modifier,
  nextpas.core.tui.style,
  code888.version,
  code888.tui.syntax,
  code888.tui.selection,
  code888.tui.scrollback.types,
  code888.tui.theme,
  code888.tui.render,
  code888.tui.render.row,
  code888.tui.rowrender,
  tuitest.rowasstring;

var
  T: TTestSuite;

const
  BW = 120;
  BH = 12;

{ 整数 → 文本（诊断行文用；测试本地单源） }
function IToS(AValue: Integer): string;
begin
  System.Str(AValue, Result);
end;

type
  TTuiSyntaxStyleArray = array of TTuiSyntaxStyle;

  { 供词替身：真源仍是 shipped `TokenizeLineInto`（不重实现分词），只数调用。 }
  TFakeTokens = class
  public
    Calls: Integer;
    procedure Into(AP: PAnsiChar; ALen: Integer; ALang: TLangId; AGen: Int64;
      AOut: PTuiTokenSpan; ACap: Integer; out ANeeded: Integer);
  end;

procedure TFakeTokens.Into(AP: PAnsiChar; ALen: Integer; ALang: TLangId;
  AGen: Int64; AOut: PTuiTokenSpan; ACap: Integer; out ANeeded: Integer);
begin
  Inc(Calls);
  TokenizeLineInto(AP, ALen, ALang, AOut, ACap, ANeeded);
end;

function BaseStyle: TStyle;
begin
  Result := TStyle.Default;
  Result.Fg := RgbColor(200, 200, 200);
  Result.Bg := RgbColor(10, 10, 20);
end;

function Palette: TTuiSyntaxStyleArray;
begin
  Result := nil;
  System.SetLength(Result, 9);
  Result[0].Fg := RgbColor(200, 200, 200);
  Result[1].Fg := RgbColor(255, 120, 120);
  Result[2].Fg := RgbColor(120, 255, 120);
  Result[3].Fg := RgbColor(120, 160, 255);
  Result[4].Fg := RgbColor(255, 200, 80);
  Result[5].Fg := RgbColor(80, 220, 220);
  Result[6].Fg := RgbColor(240, 120, 240);
  Result[7].Fg := RgbColor(120, 240, 120);
  Result[8].Fg := RgbColor(255, 80, 80);
end;

procedure FillSentinel(ABuf: TBuffer; ACh: AnsiChar; const AStyle: TStyle);
var
  I: Integer;
begin
  for I := 0 to ABuf.Height - 1 do
    ABuf.FillH(0, I, ACh, ABuf.Width, AStyle);
end;

function CellsEqualRow(A, B: TBuffer; ARow, AW: Integer): Boolean;
var
  I: Integer;
begin
  Result := False;
  for I := 0 to AW - 1 do
    if not CellEquals(A.CellAt(I, ARow)^, B.CellAt(I, ARow)^) then
      Exit(False);
  Result := True;
end;

{ 等价腿：同一行体分别走旧 RenderRow 与新 TuiRowWrite，逐 cell 比对。
  AWidth<=0 = 整行；AWidth>0 = 窗口内前缀比对（窗口外由窗口腿单测）。 }
procedure CheckEquivalence(const AText: AnsiString; ALang: TLangId;
  const ASel: array of TScrollbackSelRun; AFill: Boolean; AWidth: Integer;
  const ATag: string);
var
  LOld, LNew: TBuffer;
  LView: TScrollbackViewLine;
  LRow: TTuiRowView;
  LToks: TTuiTokenArray;
  LSels: array of TTuiSelRun;
  LMapOld, LMapNew: TColMapArray;
  LBase: TStyle;
  LPal: TTuiSyntaxStyleArray;
  I, LCompareW: Integer;
begin
  LBase := BaseStyle;
  LPal := Palette;
  LOld := TBuffer.CreateFilled(TRect.Make(0, 0, BW, BH), CELL_EMPTY);
  LNew := TBuffer.CreateFilled(TRect.Make(0, 0, BW, BH), CELL_EMPTY);
  try
    LToks := TokenizeLine(AText, ALang);
    LView := Default(TScrollbackViewLine);
    LView.Text := AText;
    LView.Tokens := LToks;
    System.SetLength(LView.SelRuns, System.Length(ASel));
    for I := 0 to System.Length(ASel) - 1 do
      LView.SelRuns[I] := ASel[I];
    RenderRow(LOld, 0, LView, LBase, LPal, LMapOld, 0);
    SetLength(LSels, System.Length(ASel));
    for I := 0 to System.Length(ASel) - 1 do
    begin
      LSels[I].ColFrom := ASel[I].ColFrom;
      LSels[I].ColTo := ASel[I].ColTo;
    end;
    LRow := Default(TTuiRowView);
    LRow.P := PAnsiChar(AText);
    LRow.Len := System.Length(AText);
    if System.Length(LToks) > 0 then
    begin
      LRow.Tokens := @LToks[0];
      LRow.TokCount := System.Length(LToks);
    end;
    if System.Length(LSels) > 0 then
    begin
      LRow.SelRuns := @LSels[0];
      LRow.SelCount := System.Length(LSels);
      LRow.SelHash := TuiSelRunsHash(@LSels[0], System.Length(LSels));
    end
    else
      LRow.SelHash := TuiSelRunsHash(nil, 0);
    LRow.Source := rsScrollback;
    LRow.SourceTag := 1;
    LRow.Lang := ALang;
    LRow.TokGen := 1;
    LRow.CaretByte := -1;
    TuiRowWrite(LNew, 0, 0, AWidth, LRow, LBase, LPal, LMapNew, AFill);
    if AWidth > 0 then
      LCompareW := AWidth
    else
      LCompareW := BW;
    CheckTrue(CellsEqualRow(LOld, LNew, 0, LCompareW),
      ATag + ' cells equal');
    CheckTrue(RowAsString(LOld, 0) = RowAsString(LNew, 0),
      ATag + ' glyph row equal');
  finally
    LNew.Free;
    LOld.Free;
  end;
end;

procedure TestEquivalenceWholeLine;
var
  LSel1: array[0..0] of TScrollbackSelRun;
  LSel2: array[0..1] of TScrollbackSelRun;
begin
  CheckEquivalence('', lgNone, [], False, 0, 'equiv empty');
  CheckEquivalence('', lgNone, [], True, 0, 'equiv empty fill');
  CheckEquivalence('plain ascii text', lgNone, [], False, 0, 'equiv ascii');
  CheckEquivalence('plain ascii text', lgNone, [], True, 0, 'equiv ascii fill');
  CheckEquivalence('procedure Run;'#10, lgPascal, [], False, 0,
    'equiv tokens');
  CheckEquivalence('if x then y := 42; // note', lgPascal, [], True, 0,
    'equiv tokens fill');
  CheckEquivalence(#9'x := 1;'#9'y := 2;', lgPascal, [], False, 0,
    'equiv tabs');
  CheckEquivalence('汉字 emoji 🚀 tail', lgNone, [], True, 0,
    'equiv wide grapheme');
  CheckEquivalence('a'#9'b', lgNone, [], False, 0, 'equiv tab mid');
  LSel1[0].ColFrom := 2;
  LSel1[0].ColTo := 6;
  CheckEquivalence('abcdefghijklmnop', lgNone, LSel1, False, 0,
    'equiv selection');
  CheckEquivalence('abcdefghijklmnop', lgNone, LSel1, True, 0,
    'equiv selection fill');
  LSel2[0].ColFrom := 0;
  LSel2[0].ColTo := 3;
  LSel2[1].ColFrom := 8;
  LSel2[1].ColTo := 14;
  CheckEquivalence('abcdefghijklmnop', lgNone, LSel2, False, 0,
    'equiv multi selection');
  CheckEquivalence('汉字 emoji 🚀 tail', lgNone, LSel2, True, 0,
    'equiv wide selection');
  CheckEquivalence('tab'#9'select'#9'end', lgNone, LSel2, False, 0,
    'equiv tab selection');
  CheckEquivalence('x', lgNone, LSel2, False, 0, 'equiv selection past end');
end;

procedure TestColumnWindow;
var
  LFull, LWin: TBuffer;
  LView: TTuiRowView;
  LMapFull, LMapWin: TColMapArray;
  LToks: TTuiTokenArray;
  LBase: TStyle;
  LPal: TTuiSyntaxStyleArray;
  LText: AnsiString;
  LScanned, LWidth: Integer;
  I, LX, LBaseCol: Integer;
begin
  LBase := BaseStyle;
  LPal := Palette;
  LText := 'abcdefghijklmnopqrstuvwxyz0123456789';
  LToks := TokenizeLine(LText, lgNone);
  LView := Default(TTuiRowView);
  LView.P := PAnsiChar(LText);
  LView.Len := System.Length(LText);
  if System.Length(LToks) > 0 then
  begin
    LView.Tokens := @LToks[0];
    LView.TokCount := System.Length(LToks);
  end;
  LView.Source := rsEditor;
  LView.SourceTag := 7;
  LView.Lang := lgNone;
  LView.TokGen := 2;
  LView.CaretByte := -1;
  LFull := TBuffer.CreateFilled(TRect.Make(0, 0, BW, BH), CELL_EMPTY);
  LWin := TBuffer.CreateFilled(TRect.Make(0, 0, BW, BH), CELL_EMPTY);
  try
    FillSentinel(LWin, 'Z', LBase);
    { 映射窗口：扫到覆盖 10 列即停 }
    LWidth := TuiRowMap(PAnsiChar(LText), System.Length(LText), 10,
      LMapWin, LScanned);
    CheckTrue(LWidth >= 10, 'window map covers request');
    CheckTrue(LScanned < System.Length(LText), 'window map stops early');
    CheckEqual(Int64(10), Int64(LScanned), 'window map scanned 10 bytes');
    TuiRowWrite(LFull, 0, 0, 0, LView, LBase, LPal, LMapFull, False);
    TuiRowWrite(LWin, 0, 0, 10, LView, LBase, LPal, LMapWin, False);
    for LX := 0 to 9 do
      CheckTrue(CellEquals(LFull.CellAt(LX, 0)^, LWin.CellAt(LX, 0)^),
        'window cell equal @' + IToS(LX));
    LBaseCol := 0;
    for I := 10 to BW - 1 do
      if not CellEquals(LWin.CellAt(I, 0)^, LFull.CellAt(I, 0)^) then
        Inc(LBaseCol);
    CheckEqual(Int64(BW - 10), Int64(LBaseCol),
      'window writes nothing past visible prefix');
  finally
    LWin.Free;
    LFull.Free;
  end;
end;

function MakeRow(const AText: AnsiString; ALang: TLangId; ATag: Int64;
  AGen: Int64; const AToks: TTuiTokenArray): TTuiRowView;
begin
  Result := Default(TTuiRowView);
  Result.P := PAnsiChar(AText);
  Result.Len := System.Length(AText);
  if System.Length(AToks) > 0 then
  begin
    Result.Tokens := @AToks[0];
    Result.TokCount := System.Length(AToks);
  end;
  Result.Source := rsEditor;
  Result.SourceTag := ATag;
  Result.Lang := ALang;
  Result.TokGen := AGen;
  Result.CaretByte := -1;
end;

procedure TestServiceHitInvalidate;
var
  Buf: TBuffer;
  Svc: TRowRenderService;
  Fake: TFakeTokens;
  LText: AnsiString;
  LToks: TTuiTokenArray;
  LRow: TTuiRowView;
  LBase: TStyle;
  LPal: TTuiSyntaxStyleArray;
  LBefore: string;
  LC: TTuiRowCounters;
begin
  LText := 'procedure Run;';
  LToks := TokenizeLine(LText, lgPascal);
  LRow := MakeRow(LText, lgPascal, 11, 5, LToks);
  LBase := BaseStyle;
  LPal := Palette;
  Buf := TBuffer.CreateFilled(TRect.Make(0, 0, BW, BH), CELL_EMPTY);
  Fake := TFakeTokens.Create;
  Svc := TRowRenderService.Create(@Fake.Into);
  try
    CheckFalse(Svc.RenderLine(Buf, 3, 0, 0, LRow, LBase, LPal, False),
      'first render misses');
    LC := Svc.Counters;
    CheckEqual(Int64(1), LC.RowMiss, 'one row miss');
    CheckEqual(Int64(0), LC.RowHits, 'no row hit yet');
    CheckEqual(Int64(1), LC.TokCalls, 'one token call');
    LBefore := RowAsString(Buf, 3);
    CheckTrue(LBefore <> '', 'row rendered');
    CheckTrue(Svc.RenderLine(Buf, 3, 0, 0, LRow, LBase, LPal, False),
      'second render hits');
    LC := Svc.Counters;
    CheckEqual(Int64(1), LC.RowHits, 'one row hit');
    CheckEqual(Int64(1), LC.RowMiss, 'miss count unchanged');
    CheckTrue(RowAsString(Buf, 3) = LBefore, 'hit leaves buffer intact');
    { Invalidate 后重写，但 token 池仍命中（同内容同世代） }
    Svc.Invalidate(3);
    CheckFalse(Svc.RenderLine(Buf, 3, 0, 0, LRow, LBase, LPal, False),
      'invalidated row rewrites');
    LC := Svc.Counters;
    CheckEqual(Int64(2), LC.RowMiss, 'rewrite counted');
    CheckEqual(Int64(1), LC.TokCalls, 'token pool still warm');
    CheckEqual(Int64(1), LC.TokHits, 'token hit on rewrite');
    { 外部改写缓冲：回读抽检失配 → 重写（不是假命中） }
    Buf.CellAt(0, 3)^ := CELL_EMPTY;
    CheckFalse(Svc.RenderLine(Buf, 3, 0, 0, LRow, LBase, LPal, False),
      'corrupted row misses');
    CheckTrue(RowAsString(Buf, 3) = LBefore, 'corruption repaired');
    { ASkipReadback=True：显式信任键（调用方自证缓冲未变） }
    Buf.CellAt(0, 3)^ := CELL_EMPTY;
    CheckTrue(Svc.RenderLine(Buf, 3, 0, 0, LRow, LBase, LPal, False, True),
      'skip-readback trusts key');
    Buf.CellAt(0, 3)^ := CELL_EMPTY;
    Svc.Invalidate(3);
    { 内容变化 → token 重取；世代变化 → 重取 }
    LText := 'procedure Run2;';
    LToks := TokenizeLine(LText, lgPascal);
    LRow := MakeRow(LText, lgPascal, 11, 5, LToks);
    CheckFalse(Svc.RenderLine(Buf, 3, 0, 0, LRow, LBase, LPal, False),
      'content change misses');
    LC := Svc.Counters;
    CheckEqual(Int64(2), LC.TokCalls, 'content change retokenizes');
    LText := 'procedure Run;';
    LToks := TokenizeLine(LText, lgPascal);
    LRow := MakeRow(LText, lgPascal, 11, 6, LToks);
    Svc.Invalidate(3);
    CheckFalse(Svc.RenderLine(Buf, 3, 0, 0, LRow, LBase, LPal, False),
      'gen change rewrites');
    LC := Svc.Counters;
    CheckEqual(Int64(3), LC.TokCalls, 'gen change retokenizes');
    { InvalidateAll：计数与缓存全清（缓冲重置后仍可正确重画） }
    Svc.InvalidateAll;
    LC := Svc.Counters;
    CheckEqual(Int64(0), LC.RowHits, 'invalidate all zeroes row hits');
    CheckEqual(Int64(0), LC.TokHits, 'invalidate all zeroes token hits');
    CheckEqual(Int64(0), LC.TokCalls, 'invalidate all zeroes token calls');
    CheckFalse(Svc.RenderLine(Buf, 3, 0, 0, LRow, LBase, LPal, False),
      'invalidate all forces miss');
    CheckEqual(Int64(1), Svc.Counters.TokCalls, 'invalidate all drops tokens');
  finally
    Svc.Free;
    Fake.Free;
    Buf.Free;
  end;
end;

procedure TestServiceZeroAlloc;
var
  Buf: TBuffer;
  Svc: TRowRenderService;
  Fake: TFakeTokens;
  LText: AnsiString;
  LToks: TTuiTokenArray;
  LRow: TTuiRowView;
  LBase: TStyle;
  LPal: TTuiSyntaxStyleArray;
  S0, S1: TMemoryStats;
  I: Integer;
begin
  LText := 'if x then y := 42; // note';
  LToks := TokenizeLine(LText, lgPascal);
  LRow := MakeRow(LText, lgPascal, 21, 9, LToks);
  LBase := BaseStyle;
  LPal := Palette;
  Buf := TBuffer.CreateFilled(TRect.Make(0, 0, BW, BH), CELL_EMPTY);
  Fake := TFakeTokens.Create;
  Svc := TRowRenderService.Create(@Fake.Into);
  try
    for I := 1 to 20 do
      Svc.RenderLine(Buf, 2, 0, 40, LRow, LBase, LPal, True);
    CheckTrue(TryEnableGlobalMemoryTracking, 'memtrack installed');
    ResetGlobalMemoryTracker;
    S0 := GetGlobalMemoryStats;
    for I := 1 to 20 do
      Svc.RenderLine(Buf, 2, 0, 40, LRow, LBase, LPal, True);
    S1 := GetGlobalMemoryStats;
    CheckEqual(Int64(0), S1.AllocCount - S0.AllocCount,
      'steady row hits zero heap allocations');
    CheckTrue(Svc.Counters.RowHits >= 19, 'steady renders hit');
  finally
    Svc.Free;
    Fake.Free;
    Buf.Free;
  end;
end;

{ ── 尾段清底（W2a）：AFill 只清行体右侧 [AMapWidth, AWidth)，行体列由写段
  负责；宽字残留由 TextSpanWriteRow 的 Prepare 清。判据：窗口外哨兵不动、
  右侧空格、宽字缩短后无残影。 ── }
procedure TestTailFill;
var
  Buf: TBuffer;
  Svc: TRowRenderService;
  Fake: TFakeTokens;
  LText: AnsiString;
  LToks: TTuiTokenArray;
  LRow: TTuiRowView;
  LBase: TStyle;
  LPal: TTuiSyntaxStyleArray;
begin
  LBase := BaseStyle;
  LPal := Palette;
  Buf := TBuffer.CreateFilled(TRect.Make(0, 0, 20, 4), CELL_EMPTY);
  Fake := TFakeTokens.Create;
  Svc := TRowRenderService.Create(@Fake.Into);
  try
    FillSentinel(Buf, 'Z', LBase);
    LText := 'abc';
    LToks := TokenizeLine(LText, lgNone);
    LRow := MakeRow(LText, lgNone, 31, 1, LToks);
    CheckFalse(Svc.RenderLine(Buf, 2, 0, 10, LRow, LBase, LPal, True),
      'tail fill first render misses');
    CheckTrue(RowAsString(Buf, 2) = 'abc       ZZZZZZZZZZ',
      'tail fill only right segment, got [' + RowAsString(Buf, 2) + ']');
    { 宽字 → 短文本：残留半格必须被清（Prepare + 尾段清底） }
    LText := '汉字';
    LToks := TokenizeLine(LText, lgNone);
    LRow := MakeRow(LText, lgNone, 31, 1, LToks);
    CheckFalse(Svc.RenderLine(Buf, 2, 0, 10, LRow, LBase, LPal, True),
      'wide render misses');
    CheckTrue(RowAsString(Buf, 2) = '汉 字       ZZZZZZZZZZ',
      'wide row padded, got [' + RowAsString(Buf, 2) + ']');
    LText := 'a';
    LToks := TokenizeLine(LText, lgNone);
    LRow := MakeRow(LText, lgNone, 31, 2, LToks);
    CheckFalse(Svc.RenderLine(Buf, 2, 0, 10, LRow, LBase, LPal, True),
      'shrink render misses');
    CheckTrue(RowAsString(Buf, 2) = 'a         ZZZZZZZZZZ',
      'wide residue cleared, got [' + RowAsString(Buf, 2) + ']');
  finally
    Svc.Free;
    Fake.Free;
    Buf.Free;
  end;
end;

{ E3-T8 F13：属性落 cell（真 `TRowRenderService.RenderLine` + 真 tokenizer +
  真主题表）。keyword Bold / comment Italic / number 常规；string Underline
  由本腿临时打开（shipped 表全表 Underline=False，渲染层必须支持该位）。 }
procedure TestSyntaxAttributesRender;
var
  Buf: TBuffer;
  Svc: TRowRenderService;
  Fake: TFakeTokens;
  Th: TTuiTheme;
  LRow: TTuiRowView;
  LText: AnsiString;
  LToks: TTuiTokenArray;
  LBase: TStyle;
begin
  LBase := BaseStyle;
  Th := TuiThemeBuild(ttGrokNight);
  Th.SyntaxPalette[tkString].Underline := True;
  Buf := TBuffer.CreateFilled(TRect.Make(0, 0, BW, BH), CELL_EMPTY);
  Fake := TFakeTokens.Create;
  Svc := TRowRenderService.Create(@Fake.Into);
  try
    LText := 'if x := 42; // note';
    LToks := TokenizeLine(LText, lgPascal);
    LRow := MakeRow(LText, lgPascal, 41, 1, LToks);
    CheckFalse(Svc.RenderLine(Buf, 0, 0, 0, LRow, LBase,
      Th.SyntaxPalette, False), 'attr row first render misses');
    CheckTrue(mbBold in Buf.CellAt(0, 0)^.Modifier, 'keyword bold bit');
    CheckFalse(mbItalic in Buf.CellAt(0, 0)^.Modifier,
      'keyword not italic');
    CheckFalse(mbUnderlined in Buf.CellAt(0, 0)^.Modifier,
      'keyword not underlined');
    CheckTrue(ColorEquals(Buf.CellAt(0, 0)^.Fg,
      Th.SyntaxPalette[tkKeyword].Fg), 'keyword fg from palette');
    CheckFalse(mbBold in Buf.CellAt(8, 0)^.Modifier, 'number not bold');
    CheckFalse(mbItalic in Buf.CellAt(8, 0)^.Modifier, 'number not italic');
    CheckTrue(mbItalic in Buf.CellAt(12, 0)^.Modifier, 'comment italic bit');
    CheckFalse(mbBold in Buf.CellAt(12, 0)^.Modifier, 'comment not bold');
    CheckFalse(mbUnderlined in Buf.CellAt(12, 0)^.Modifier,
      'comment not underlined');

    LText := 'x := "s"';
    LToks := TokenizeLine(LText, lgPascal);
    LRow := MakeRow(LText, lgPascal, 41, 1, LToks);
    CheckFalse(Svc.RenderLine(Buf, 1, 0, 0, LRow, LBase,
      Th.SyntaxPalette, False), 'string row first render misses');
    CheckTrue(mbUnderlined in Buf.CellAt(5, 1)^.Modifier,
      'string underline bit applied');
    CheckFalse(mbBold in Buf.CellAt(5, 1)^.Modifier, 'string not bold');
    CheckFalse(mbItalic in Buf.CellAt(5, 1)^.Modifier, 'string not italic');
    { 常规 token 全位清零：不得被上一条样式串味 }
    CheckFalse(mbBold in Buf.CellAt(0, 1)^.Modifier, 'text not bold');
    CheckFalse(mbItalic in Buf.CellAt(0, 1)^.Modifier, 'text not italic');
    CheckFalse(mbUnderlined in Buf.CellAt(0, 1)^.Modifier,
      'text not underlined');
  finally
    Svc.Free;
    Fake.Free;
    Buf.Free;
  end;
end;

{ E3-T8：行缓存键必须含属性——逐位改 Bold/Italic/Underline 均不得假命中
  （ASkipReadback=True 让判据只剩键本身），且重绘后 cell 位随之切换。 }
procedure TestSyntaxAttributesCacheKey;
var
  Buf: TBuffer;
  Svc: TRowRenderService;
  Fake: TFakeTokens;
  Th, Th2: TTuiTheme;
  LRow: TTuiRowView;
  LText: AnsiString;
  LToks: TTuiTokenArray;
  LBase: TStyle;
begin
  LBase := BaseStyle;
  LText := 'if x then y';
  LToks := TokenizeLine(LText, lgPascal);
  LRow := MakeRow(LText, lgPascal, 42, 1, LToks);
  Th := TuiThemeBuild(ttGrokNight);
  Buf := TBuffer.CreateFilled(TRect.Make(0, 0, BW, BH), CELL_EMPTY);
  Fake := TFakeTokens.Create;
  Svc := TRowRenderService.Create(@Fake.Into);
  try
    CheckFalse(Svc.RenderLine(Buf, 2, 0, 0, LRow, LBase, Th.SyntaxPalette,
      False, True), 'baseline miss');
    CheckTrue(Svc.RenderLine(Buf, 2, 0, 0, LRow, LBase, Th.SyntaxPalette,
      False, True), 'same attributes hit');

    Th2 := Th;
    Th2.SyntaxPalette[tkKeyword].Bold := False;
    CheckFalse(Svc.RenderLine(Buf, 2, 0, 0, LRow, LBase, Th2.SyntaxPalette,
      False, True), 'bold change must miss');
    CheckFalse(mbBold in Buf.CellAt(0, 2)^.Modifier, 'bold cleared on redraw');
    CheckTrue(Svc.RenderLine(Buf, 2, 0, 0, LRow, LBase, Th2.SyntaxPalette,
      False, True), 'cleared bold hits on repeat');

    Th2 := Th;
    Th2.SyntaxPalette[tkKeyword].Italic := True;
    CheckFalse(Svc.RenderLine(Buf, 2, 0, 0, LRow, LBase, Th2.SyntaxPalette,
      False, True), 'italic change must miss');
    CheckTrue(mbItalic in Buf.CellAt(0, 2)^.Modifier,
      'italic applied on redraw');

    Th2 := Th;
    Th2.SyntaxPalette[tkKeyword].Underline := True;
    CheckFalse(Svc.RenderLine(Buf, 2, 0, 0, LRow, LBase, Th2.SyntaxPalette,
      False, True), 'underline change must miss');
    CheckTrue(mbUnderlined in Buf.CellAt(0, 2)^.Modifier,
      'underline applied on redraw');

    CheckFalse(Svc.RenderLine(Buf, 2, 0, 0, LRow, LBase, Th.SyntaxPalette,
      False, True), 'restore baseline attrs must miss');
    CheckTrue(mbBold in Buf.CellAt(0, 2)^.Modifier, 'baseline bold restored');
    CheckFalse(mbItalic in Buf.CellAt(0, 2)^.Modifier, 'baseline italic off');
    CheckFalse(mbUnderlined in Buf.CellAt(0, 2)^.Modifier,
      'baseline underline off');
  finally
    Svc.Free;
    Fake.Free;
    Buf.Free;
  end;
end;

{ E3-T8：选区反色只交换 Fg/Bg，属性位原样保留（TuiRowInvertStyle 单源；
  真 TuiRowWrite + 真 TBuffer 的选区路径）。 }
procedure TestSelectionInvertKeepsAttributes;
var
  Buf: TBuffer;
  LRow: TTuiRowView;
  LBase: TStyle;
  LMap: TColMapArray;
  LSels: array[0..0] of TTuiSelRun;
  LNoPal: TTuiSyntaxStyleArray;
  LText: AnsiString;
  I: Integer;
begin
  LText := 'abcdef';
  LBase := BaseStyle;
  LBase := LBase.WithModifier([mbBold, mbItalic, mbUnderlined]);
  LSels[0].ColFrom := 0;
  LSels[0].ColTo := 3;
  LRow := Default(TTuiRowView);
  LRow.P := PAnsiChar(LText);
  LRow.Len := System.Length(LText);
  LRow.SelRuns := @LSels[0];
  LRow.SelCount := 1;
  LRow.SelHash := TuiSelRunsHash(@LSels[0], 1);
  LRow.Source := rsEditor;
  LRow.SourceTag := 1;
  LRow.Lang := lgNone;
  LRow.TokGen := 0;
  LRow.CaretByte := -1;
  Buf := TBuffer.CreateFilled(TRect.Make(0, 0, BW, 1), CELL_EMPTY);
  try
    TuiRowWrite(Buf, 0, 0, 0, LRow, LBase, LNoPal, LMap, False);
    for I := 0 to 2 do
    begin
      CheckTrue(ColorEquals(Buf.CellAt(I, 0)^.Fg, LBase.Bg),
        'selected cell fg = base bg @' + IToS(I));
      CheckTrue(ColorEquals(Buf.CellAt(I, 0)^.Bg, LBase.Fg),
        'selected cell bg = base fg @' + IToS(I));
      CheckTrue(mbBold in Buf.CellAt(I, 0)^.Modifier,
        'selected cell keeps bold @' + IToS(I));
      CheckTrue(mbItalic in Buf.CellAt(I, 0)^.Modifier,
        'selected cell keeps italic @' + IToS(I));
      CheckTrue(mbUnderlined in Buf.CellAt(I, 0)^.Modifier,
        'selected cell keeps underline @' + IToS(I));
    end;
    CheckTrue(mbBold in Buf.CellAt(3, 0)^.Modifier,
      'unselected cell keeps base bold');
    CheckTrue(ColorEquals(Buf.CellAt(3, 0)^.Fg, LBase.Fg),
      'unselected cell keeps base fg');
  finally
    Buf.Free;
  end;
end;

procedure TestHashes;
var
  LRuns: array[0..2] of TScrollbackSelRun;
  LNew: array[0..2] of TTuiSelRun;
  I: Integer;
begin
  CheckEqual(Int64(CODE888_TUI_ROWTOKEN_CACHE_CAP),
    Int64(256), 'row token cache cap pinned');
  CheckEqual(Int64(FNV1A64_OFFSET), Int64(TuiSelRunsHash(nil, 0)),
    'empty sel hash is offset');
  for I := 0 to 2 do
  begin
    LRuns[I].ColFrom := I * 3;
    LRuns[I].ColTo := I * 3 + 2;
    LNew[I].ColFrom := LRuns[I].ColFrom;
    LNew[I].ColTo := LRuns[I].ColTo;
  end;
  CheckEqual(Int64(SelRunsHash(LRuns)), Int64(TuiSelRunsHash(@LNew[0], 3)),
    'sel hash single source value');
end;

begin
  T := TTestSuite.Create('tui rowrender (E3-T3 W1b)');
  T.Test('equivalence whole line (E3-T3)', @TestEquivalenceWholeLine);
  T.Test('column window (E3-T3)', @TestColumnWindow);
  T.Test('service hit invalidate (E3-T3)', @TestServiceHitInvalidate);
  T.Test('service zero alloc (E3-T3)', @TestServiceZeroAlloc);
  T.Test('tail fill right segment (E3-T3 W2a)', @TestTailFill);
  T.Test('syntax attributes render (E3-T8)', @TestSyntaxAttributesRender);
  T.Test('syntax attributes cache key (E3-T8)', @TestSyntaxAttributesCacheKey);
  T.Test('selection invert keeps attributes (E3-T8)', @TestSelectionInvertKeepsAttributes);
  T.Test('hashes and pins (E3-T3)', @TestHashes);
  if not T.Run then
    Halt(1);
end.
