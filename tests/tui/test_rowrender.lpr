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
  ⑦ 软换行断点纯算法（E3-T6 α）：段数/偏移/字素边界/越界夹紧/稳态零分配。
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

function CellFgIs(const ACell: TCell; AColor: TColor): Boolean;
begin
  Result := ColorEquals(ACell.Fg, AColor);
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

procedure TestLineVersionHashCache;
var
  Buf: TBuffer;
  Svc: TRowRenderService;
  Fake: TFakeTokens;
  LTexts: array[0..9] of AnsiString;
  LRows: array[0..9] of TTuiRowView;
  LBase: TStyle;
  LPal: TTuiSyntaxStyleArray;
  LC: TTuiRowCounters;
  I: Integer;
begin
  Buf := TBuffer.CreateFilled(TRect.Make(0, 0, BW, BH), CELL_EMPTY);
  Fake := TFakeTokens.Create;
  Svc := TRowRenderService.Create(@Fake.Into);
  LBase := BaseStyle;
  LPal := Palette;
  try
    for I := 0 to 9 do
    begin
      LTexts[I] := 'line ' + IToS(I);
      LRows[I] := Default(TTuiRowView);
      LRows[I].P := PAnsiChar(LTexts[I]);
      LRows[I].Len := System.Length(LTexts[I]);
      LRows[I].Source := rsEditor;
      LRows[I].SourceTag := 77;
      LRows[I].Lang := lgNone;
      LRows[I].TokGen := 1;
      LRows[I].CaretByte := -1;
      LRows[I].LineVersion := 1;
      LRows[I].LineId := QWord(PtrUInt(LRows[I].P));
      LRows[I].LineVersioned := True;
    end;
    for I := 0 to 9 do
      CheckFalse(Svc.RenderLine(Buf, I, 0, 0, LRows[I], LBase, LPal, False),
        'first pass misses');
    LC := Svc.Counters;
    CheckEqual(Int64(10), LC.RowMiss, 'ten rows miss once');
    CheckEqual(Int64(10), LC.HashMiss, 'ten hashes computed once');
    CheckEqual(Int64(0), LC.HashHits, 'no hash hit yet');
    CheckEqual(Int64(0), LC.HashBytes,
      'versioned identity reads no line bytes');

    for I := 0 to 9 do
      CheckTrue(Svc.RenderLine(Buf, I, 0, 0, LRows[I], LBase, LPal, False),
        'steady pass hits');
    LC := Svc.Counters;
    CheckEqual(Int64(10), LC.RowHits, 'ten row hits');
    CheckEqual(Int64(10), LC.HashHits, 'ten hash hits');
    CheckEqual(Int64(10), LC.HashMiss, 'hash misses unchanged');

    { 单行编辑：只有该行键变化；未编辑行（含位移）零 miss。 }
    LTexts[5] := 'line 5 changed';
    LRows[5].P := PAnsiChar(LTexts[5]);
    LRows[5].Len := System.Length(LTexts[5]);
    LRows[5].LineVersion := 2;
    LRows[5].LineId := QWord(PtrUInt(LRows[5].P));
    for I := 0 to 9 do
      Svc.RenderLine(Buf, I, 0, 0, LRows[I], LBase, LPal, False);
    LC := Svc.Counters;
    CheckEqual(Int64(11), LC.RowMiss, 'edit one row = one row miss');
    CheckEqual(Int64(19), LC.RowHits, 'other rows still hit');
    CheckEqual(Int64(11), LC.HashMiss, 'edit one row = one hash miss');
    CheckEqual(Int64(19), LC.HashHits, 'other hashes still hit');
    CheckTrue(Pos('changed', RowAsString(Buf, 5)) > 0, 'edited row redrawn');

    { 非版本化行（scrollback）保持原语义：每帧现算 FNV。 }
    LRows[5].LineVersioned := False;
    Svc.RenderLine(Buf, 5, 0, 0, LRows[5], LBase, LPal, False);
    Svc.RenderLine(Buf, 5, 0, 0, LRows[5], LBase, LPal, False);
    LC := Svc.Counters;
    CheckEqual(Int64(13), LC.HashMiss, 'unversioned hashes every render');
    CheckEqual(Int64(System.Length(LTexts[5]) * 2), LC.HashBytes,
      'unversioned path reads content every render');
  finally
    Svc.Free;
    Fake.Free;
    Buf.Free;
  end;
end;

procedure TestScrollTokenHitRate;
const
  kLines = 1000;
  kView = 40;
var
  Buf: TBuffer;
  Svc: TRowRenderService;
  Fake: TFakeTokens;
  LTexts: array[0..kLines - 1] of AnsiString;
  LRow: TTuiRowView;
  LBase: TStyle;
  LPal: TTuiSyntaxStyleArray;
  LC: TTuiRowCounters;
  LTop, LScr, I: Integer;
  LTotal: Int64;
begin
  Buf := TBuffer.CreateFilled(TRect.Make(0, 0, BW, kView), CELL_EMPTY);
  Fake := TFakeTokens.Create;
  Svc := TRowRenderService.Create(@Fake.Into);
  LBase := BaseStyle;
  LPal := Palette;
  try
    for I := 0 to kLines - 1 do
      LTexts[I] := 'line ' + IToS(I) + ' value' + IToS(I * 7);
    { 滚动 1000 行：每帧 40 屏行，39 行 token 复用上一帧，1 行新供词。 }
    for LTop := 0 to kLines - kView do
      for LScr := 0 to kView - 1 do
      begin
        I := LTop + LScr;
        LRow := Default(TTuiRowView);
        LRow.P := PAnsiChar(LTexts[I]);
        LRow.Len := System.Length(LTexts[I]);
        LRow.Source := rsEditor;
        LRow.SourceTag := 11;
        LRow.Lang := lgPascal;
        LRow.TokGen := 1;
        LRow.TokId := Int64(I) + 1;      { 文档行身份：跨屏稳定 }
        LRow.CaretByte := -1;
        LRow.LineVersion := 1;
        LRow.LineId := QWord(PtrUInt(LRow.P));
        LRow.LineVersioned := True;
        Svc.RenderLine(Buf, LScr, 0, BW, LRow, LBase, LPal, False);
      end;
    LC := Svc.Counters;
    LTotal := LC.TokHits + LC.TokCalls;
    CheckEqual(Int64(kLines), LC.TokCalls, 'one token call per document line');
    CheckEqual(Int64((kLines - kView) * (kView - 1)), LC.TokHits,
      'scroll reuses previous frame tokens');
    CheckTrue((LTotal > 0) and (LC.TokHits * 100 >= LTotal * 95),
      'scroll token hit rate >= 95%');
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

{ E3-T6 α：软换行断点纯算法腿（不触缓冲、不改会话）。

  字节偏移是否落在字素边界：走 RowDisplayStep（与 wrap 断点同一步进单源）。 }
function IsGraphemeBoundary(const AText: AnsiString; AByte: Integer): Boolean;
var
  LPos, LLen, LStepB, LStepW: Integer;
begin
  LLen := System.Length(AText);
  if (AByte < 0) or (AByte > LLen) then
    Exit(False);
  LPos := 0;
  while LPos < LLen do
  begin
    if LPos = AByte then
      Exit(True);
    if not RowDisplayStep(PAnsiChar(AText), LLen, LPos, 0, LStepB, LStepW) then
      Break;
    Inc(LPos, LStepB);
  end;
  Result := AByte = LLen;
end;

{ 段 [AStartB, AEndB) 的显示宽（tab = CODE888_TUI_TAB_WIDTH 列） }
function SegWidth(const AText: AnsiString; AStartB, AEndB: Integer): Integer;
var
  LPos, LStepB, LStepW: Integer;
begin
  Result := 0;
  LPos := AStartB;
  while LPos < AEndB do
  begin
    if not RowDisplayStep(PAnsiChar(AText), System.Length(AText), LPos, Result,
      LStepB, LStepW) then
      Break;
    Inc(Result, LStepW);
    Inc(LPos, LStepB);
  end;
end;

{ 断点表全量校验：段数 / 逐段精确起点 / 字素边界 / 段宽不超列 / 升序 /
  段区间连续覆盖整行。AExpect 为手算断点表（不读实现结果反推）。 }
procedure CheckWrapBreaks(const AText: AnsiString; ACols: Integer;
  const AExpect: array of Integer; const ATag: string);
var
  LBreaks: TTuiWrapBreaks;
  LCnt, I, LStartB, LEndB: Integer;
begin
  LBreaks := nil;
  LCnt := TuiWrapBreaks(PAnsiChar(AText), System.Length(AText), ACols, LBreaks);
  CheckEqual(Int64(System.Length(AExpect)), Int64(LCnt), ATag + ' segment count');
  CheckTrue(System.Length(LBreaks) >= LCnt, ATag + ' capacity >= count');
  for I := 0 to LCnt - 1 do
  begin
    CheckEqual(Int64(AExpect[I]), Int64(LBreaks[I]),
      ATag + ' break offset @' + IToS(I));
    CheckTrue(IsGraphemeBoundary(AText, LBreaks[I]),
      ATag + ' break on grapheme boundary @' + IToS(I));
    if I > 0 then
      CheckTrue(LBreaks[I] > LBreaks[I - 1], ATag + ' breaks ascending @' + IToS(I));
    TuiWrapSegment(LBreaks, LCnt, System.Length(AText), I, LStartB, LEndB);
    CheckEqual(Int64(LBreaks[I]), Int64(LStartB),
      ATag + ' segment start @' + IToS(I));
    if I + 1 < LCnt then
      CheckEqual(Int64(LBreaks[I + 1]), Int64(LEndB),
        ATag + ' segment end @' + IToS(I))
    else
      CheckEqual(Int64(System.Length(AText)), Int64(LEndB),
        ATag + ' last segment end');
    CheckTrue(SegWidth(AText, LStartB, LEndB) <= ACols,
      ATag + ' segment width <= cols @' + IToS(I));
    CheckEqual(Int64(I), Int64(TuiWrapSegOf(LBreaks, LCnt, LStartB)),
      ATag + ' seg of start @' + IToS(I));
    if LEndB > LStartB then
      CheckEqual(Int64(I), Int64(TuiWrapSegOf(LBreaks, LCnt, LEndB - 1)),
        ATag + ' seg of last byte @' + IToS(I));
  end;
end;

procedure TestWrapBreaksPure;
var
  LFamily: AnsiString;
  LBreaks: TTuiWrapBreaks;
  LAscii, LText: AnsiString;
  LCnt, LStartB, LEndB, LCap0, I: Integer;
  S0, S1: TMemoryStats;
begin
  { 👨‍👩‍👧：3 个 emoji + 2 个 ZWJ = 18 字节，GB11 合成单字素 2 列 }
  LFamily := #$F0#$9F#$91#$A8#$E2#$80#$8D#$F0#$9F#$91#$A9#$E2#$80#$8D +
    #$F0#$9F#$91#$A7;

  { 空行 = 1 段 [0,0)；nil 指针按空行处理 }
  LBreaks := nil;
  LCnt := TuiWrapBreaks(nil, 0, 10, LBreaks);
  CheckEqual(Int64(1), Int64(LCnt), 'empty line one segment');
  CheckEqual(Int64(0), Int64(LBreaks[0]), 'empty line starts at 0');
  TuiWrapSegment(LBreaks, LCnt, 0, 0, LStartB, LEndB);
  CheckEqual(Int64(0), Int64(LStartB), 'empty seg start');
  CheckEqual(Int64(0), Int64(LEndB), 'empty seg end');
  CheckEqual(Int64(0), Int64(TuiWrapSegOf(LBreaks, LCnt, 0)),
    'empty seg of 0');

  { ACols <= 0 = 单段（不产生零宽断点） }
  LText := 'abcdef';
  LCnt := TuiWrapBreaks(PAnsiChar(LText), 6, 0, LBreaks);
  CheckEqual(Int64(1), Int64(LCnt), 'zero cols one segment');
  LCnt := TuiWrapBreaks(PAnsiChar(LText), 6, -5, LBreaks);
  CheckEqual(Int64(1), Int64(LCnt), 'negative cols one segment');
  TuiWrapSegment(LBreaks, LCnt, 6, 0, LStartB, LEndB);
  CheckEqual(Int64(0), Int64(LStartB), 'zero cols seg start');
  CheckEqual(Int64(6), Int64(LEndB), 'zero cols seg end');

  { ASCII 25 字节 / 10 列 → 3 段，断点 0/10/20 }
  LAscii := 'abcdefghijklmnopqrstuvwxy';
  CheckWrapBreaks(LAscii, 10, [0, 10, 20], 'ascii 25/10');

  { 段号查询：边界字节归后一段，前驱归前一段，越界夹紧 }
  LCnt := TuiWrapBreaks(PAnsiChar(LAscii), System.Length(LAscii), 10, LBreaks);
  CheckEqual(Int64(3), Int64(LCnt), 'ascii seg count');
  CheckEqual(Int64(0), Int64(TuiWrapSegOf(LBreaks, LCnt, 9)), 'seg of 9');
  CheckEqual(Int64(1), Int64(TuiWrapSegOf(LBreaks, LCnt, 10)),
    'seg of boundary 10');
  CheckEqual(Int64(1), Int64(TuiWrapSegOf(LBreaks, LCnt, 19)), 'seg of 19');
  CheckEqual(Int64(2), Int64(TuiWrapSegOf(LBreaks, LCnt, 20)),
    'seg of boundary 20');
  CheckEqual(Int64(2), Int64(TuiWrapSegOf(LBreaks, LCnt, 24)), 'seg of 24');
  CheckEqual(Int64(2), Int64(TuiWrapSegOf(LBreaks, LCnt, 25)), 'seg of end');
  CheckEqual(Int64(0), Int64(TuiWrapSegOf(LBreaks, LCnt, -1)),
    'seg of negative');
  CheckEqual(Int64(2), Int64(TuiWrapSegOf(LBreaks, LCnt, 9999)),
    'seg of overflow');

  { 容量增长：30 字节 / 宽 1 → 30 段（容量从 8 翻倍到 ≥30），断点逐字节 }
  LText := 'abcdefghijklmnopqrstuvwxyz0123';
  LCnt := TuiWrapBreaks(PAnsiChar(LText), System.Length(LText), 1, LBreaks);
  CheckEqual(Int64(30), Int64(LCnt), 'growth segment count');
  CheckTrue(System.Length(LBreaks) >= 30, 'growth capacity expanded');
  CheckEqual(Int64(29), Int64(LBreaks[29]), 'growth last break');

  { 越界段 → [ALen, ALen) 空段（不读断点数组） }
  LBreaks := nil;
  LCnt := TuiWrapBreaks(PAnsiChar(LAscii), System.Length(LAscii), 10, LBreaks);
  TuiWrapSegment(LBreaks, LCnt, 25, -1, LStartB, LEndB);
  CheckEqual(Int64(25), Int64(LStartB), 'neg seg start at len');
  CheckEqual(Int64(25), Int64(LEndB), 'neg seg end at len');
  TuiWrapSegment(LBreaks, LCnt, 25, 3, LStartB, LEndB);
  CheckEqual(Int64(25), Int64(LStartB), 'seg == count start at len');
  CheckEqual(Int64(25), Int64(LEndB), 'seg == count end at len');
  TuiWrapSegment(LBreaks, LCnt, 25, 99, LStartB, LEndB);
  CheckEqual(Int64(25), Int64(LStartB), 'seg overflow start at len');
  TuiWrapSegment(LBreaks, 0, 25, 0, LStartB, LEndB);
  CheckEqual(Int64(25), Int64(LStartB), 'zero count start at len');
  CheckEqual(Int64(0), Int64(TuiWrapSegOf(nil, 0, 5)), 'seg of zero count');

  { CJK：3 字节 2 列，断点只在字素边界 }
  LText := '汉字测试';                    { 12 字节 }
  CheckWrapBreaks(LText, 2, [0, 3, 6, 9], 'cjk 12/2');
  CheckWrapBreaks(LText, 5, [0, 6], 'cjk 12/5');

  { tab 记 CODE888_TUI_TAB_WIDTH = 4 列：#9abc / 6 列 → "\tab" + "c" }
  LText := #9'abc';
  CheckWrapBreaks(LText, 6, [0, 3], 'tab 4 cols');
  { 单字素宽于列宽：tab 独占一段（4 > 3），不产空段 }
  LCnt := TuiWrapBreaks(PAnsiChar(LText), 4, 3, LBreaks);
  CheckEqual(Int64(2), Int64(LCnt), 'oversize grapheme count');
  CheckEqual(Int64(0), Int64(LBreaks[0]), 'oversize first break');
  CheckEqual(Int64(1), Int64(LBreaks[1]), 'oversize break after tab');
  TuiWrapSegment(LBreaks, LCnt, 4, 0, LStartB, LEndB);
  CheckEqual(Int64(0), Int64(LStartB), 'oversize seg start');
  CheckEqual(Int64(1), Int64(LEndB), 'oversize seg end');

  { 组合符：'b'+U+0301 成一簇（3 字节 1 列），断点不落簇内 }
  LText := 'ab'#$CC#$81'cd';
  CheckWrapBreaks(LText, 2, [0, 4], 'combining cluster');

  { ZWJ 家族 emoji（18 字节 2 列）：断点只能落在簇外 }
  LText := 'x' + LFamily + 'y';
  CheckWrapBreaks(LText, 3, [0, 19], 'zwj family');

  { 稳态：预热后复用调用方容量，20 轮零堆分配 }
  LBreaks := nil;
  LCnt := TuiWrapBreaks(PAnsiChar(LAscii), System.Length(LAscii), 10, LBreaks);
  LCap0 := System.Length(LBreaks);
  CheckTrue(LCap0 >= 3, 'wrap warm capacity');
  CheckTrue(TryEnableGlobalMemoryTracking, 'wrap memtrack installed');
  ResetGlobalMemoryTracker;
  S0 := GetGlobalMemoryStats;
  for I := 1 to 20 do
    LCnt := TuiWrapBreaks(PAnsiChar(LAscii), System.Length(LAscii), 10, LBreaks);
  S1 := GetGlobalMemoryStats;
  CheckEqual(Int64(0), S1.AllocCount - S0.AllocCount,
    'wrap steady state zero heap allocations');
  CheckEqual(Int64(3), Int64(LCnt), 'wrap steady segment count');
  CheckEqual(Int64(LCap0), Int64(System.Length(LBreaks)),
    'wrap reuses caller capacity');
end;

{ 列感知断点面（E3-T6 视觉行映射的列坐标单源）：段起点列与宽度步进一致、
  早停帽只扫前段、两组数组容量复用。 }
procedure TestWrapBreaksCols;
var
  LBreaks, LCols: TTuiWrapBreaks;
  LAscii, LText: AnsiString;
  LCnt, LCapB, LCapC, I: Integer;
  S0, S1: TMemoryStats;
begin
  { ASCII 10 字节 / 4 列 → 断点 0/4/8；段起点列 0/4/8 }
  LAscii := 'abcdefghij';
  LBreaks := nil;
  LCols := nil;
  LCnt := TuiWrapBreaksCols(PAnsiChar(LAscii), System.Length(LAscii), 4,
    LBreaks, LCols);
  CheckEqual(Int64(3), Int64(LCnt), 'cols ascii count');
  CheckEqual(Int64(0), Int64(LBreaks[0]), 'cols ascii break 0');
  CheckEqual(Int64(4), Int64(LBreaks[1]), 'cols ascii break 1');
  CheckEqual(Int64(8), Int64(LBreaks[2]), 'cols ascii break 2');
  CheckEqual(Int64(0), Int64(LCols[0]), 'cols ascii col 0');
  CheckEqual(Int64(4), Int64(LCols[1]), 'cols ascii col 1');
  CheckEqual(Int64(8), Int64(LCols[2]), 'cols ascii col 2');

  { CJK '中文abc' / 4 列：中(2)+文(2)=4，断在 'a' 前（字节 6，列 4） }
  LText := '中文abc';
  LCnt := TuiWrapBreaksCols(PAnsiChar(LText), System.Length(LText), 4,
    LBreaks, LCols);
  CheckEqual(Int64(2), Int64(LCnt), 'cols cjk count');
  CheckEqual(Int64(6), Int64(LBreaks[1]), 'cols cjk break');
  CheckEqual(Int64(4), Int64(LCols[1]), 'cols cjk start col');

  { T2.7 tab 停位：'a'(col0) + tab(col1 宽 3 → col4) + 'b'(col4) / 4 列
    → tab 正好填满首段，'b' 另起一段：段起点列 0/4。 }
  LText := 'a'#9'b';
  LCnt := TuiWrapBreaksCols(PAnsiChar(LText), System.Length(LText), 4,
    LBreaks, LCols);
  CheckEqual(Int64(2), Int64(LCnt), 'cols tab count');
  CheckEqual(Int64(2), Int64(LBreaks[1]), 'cols tab break 1');
  CheckEqual(Int64(4), Int64(LCols[1]), 'cols tab col 1');

  { 早停：10 字节 / 2 列，AMaxSegs = 2 → 3 个起点（0/2/4）即停；
    前 2 段区间完全可信（[0,2) [2,4)） }
  LCnt := TuiWrapBreaksCols(PAnsiChar(LAscii), System.Length(LAscii), 2,
    LBreaks, LCols, 2);
  CheckEqual(Int64(3), Int64(LCnt), 'cap early stop count');
  CheckEqual(Int64(0), Int64(LBreaks[0]), 'cap break 0');
  CheckEqual(Int64(2), Int64(LBreaks[1]), 'cap break 1');
  CheckEqual(Int64(4), Int64(LBreaks[2]), 'cap break 2');
  CheckEqual(Int64(4), Int64(LCols[2]), 'cap col 2');
  { 帽大于实际段数不截断 }
  LCnt := TuiWrapBreaksCols(PAnsiChar(LAscii), System.Length(LAscii), 2,
    LBreaks, LCols, 99);
  CheckEqual(Int64(5), Int64(LCnt), 'cap above count no truncation');

  { 空行 / 非正列宽：恒 1 段，起点列 0 }
  LCnt := TuiWrapBreaksCols(nil, 0, 10, LBreaks, LCols);
  CheckEqual(Int64(1), Int64(LCnt), 'cols empty count');
  CheckEqual(Int64(0), Int64(LBreaks[0]), 'cols empty break');
  CheckEqual(Int64(0), Int64(LCols[0]), 'cols empty col');
  LText := 'abc';
  LCnt := TuiWrapBreaksCols(PAnsiChar(LText), 3, 0, LBreaks, LCols);
  CheckEqual(Int64(1), Int64(LCnt), 'cols zero width count');
  CheckEqual(Int64(0), Int64(LCols[0]), 'cols zero width col');

  { 列坐标与宽度步进单源一致：每个断点列 == RowDisplayColP(断点) }
  LText := '中a'#9'b汉c';
  LCnt := TuiWrapBreaksCols(PAnsiChar(LText), System.Length(LText), 3,
    LBreaks, LCols);
  for I := 0 to LCnt - 1 do
    CheckEqual(Int64(RowDisplayColP(PAnsiChar(LText), System.Length(LText),
      LBreaks[I])), Int64(LCols[I]), 'cols col single source @' + IToS(I));

  { 稳态零分配：两组数组预热后 20 轮不扩不分配 }
  LCnt := TuiWrapBreaksCols(PAnsiChar(LAscii), System.Length(LAscii), 2,
    LBreaks, LCols);
  LCapB := System.Length(LBreaks);
  LCapC := System.Length(LCols);
  CheckTrue(TryEnableGlobalMemoryTracking, 'wrap cols memtrack installed');
  ResetGlobalMemoryTracker;
  S0 := GetGlobalMemoryStats;
  for I := 1 to 20 do
    LCnt := TuiWrapBreaksCols(PAnsiChar(LAscii), System.Length(LAscii), 2,
      LBreaks, LCols);
  S1 := GetGlobalMemoryStats;
  CheckEqual(Int64(0), S1.AllocCount - S0.AllocCount,
    'wrap cols steady zero heap allocations');
  CheckEqual(Int64(LCapB), Int64(System.Length(LBreaks)),
    'wrap cols reuses breaks capacity');
  CheckEqual(Int64(LCapC), Int64(System.Length(LCols)),
    'wrap cols reuses col capacity');
end;

{ T2.7 纯 ASCII 前缀快路径：与 TuiWrapBreaksCols 逐项等价（长度 × 列宽 ×
  截断帽），非 ASCII/tab/控制符/DEL 返回 0 让调用方回退。 }
procedure TestWrapAsciiFastPath;
var
  LBreaks, LCols, LRefB, LRefC: TTuiWrapBreaks;
  LAscii: AnsiString;
  LCnt, LRefCnt, I, LW, LL: Integer;
begin
  LBreaks := nil;
  LCols := nil;
  LRefB := nil;
  LRefC := nil;

  { 空行恒 1 段、起点 0 }
  LCnt := TuiWrapBreaksAscii(nil, 0, 10, LBreaks, LCols);
  CheckEqual(Int64(1), Int64(LCnt), 'ascii empty count');
  CheckEqual(Int64(0), Int64(LBreaks[0]), 'ascii empty break');
  CheckEqual(Int64(0), Int64(LCols[0]), 'ascii empty col');

  { 全长度 × 列宽组合与通用路径逐项等价（含整除/余数边界） }
  LAscii := 'abcdefghijklmnopqrstuvwxyz0123456789';
  for LW := 1 to 9 do
    for LL := 0 to System.Length(LAscii) do
    begin
      LCnt := TuiWrapBreaksAscii(PAnsiChar(LAscii), LL, LW, LBreaks, LCols);
      LRefCnt := TuiWrapBreaksCols(PAnsiChar(LAscii), LL, LW, LRefB, LRefC);
      CheckEqual(Int64(LRefCnt), Int64(LCnt),
        'ascii eq count w' + IToS(LW) + ' l' + IToS(LL));
      for I := 0 to LCnt - 1 do
      begin
        CheckEqual(Int64(LRefB[I]), Int64(LBreaks[I]),
          'ascii eq break w' + IToS(LW) + ' l' + IToS(LL) + ' i' + IToS(I));
        CheckEqual(Int64(LRefC[I]), Int64(LCols[I]),
          'ascii eq col w' + IToS(LW) + ' l' + IToS(LL) + ' i' + IToS(I));
      end;
    end;

  { 截断帽语义与通用路径一致：返回 AMaxSegs+1，末项只是下一段边界 }
  for LW := 1 to 5 do
  begin
    LCnt := TuiWrapBreaksAscii(PAnsiChar(LAscii), 36, LW, LBreaks, LCols, 3);
    LRefCnt := TuiWrapBreaksCols(PAnsiChar(LAscii), 36, LW, LRefB, LRefC, 3);
    CheckEqual(Int64(LRefCnt), Int64(LCnt),
      'ascii cap eq count w' + IToS(LW));
    for I := 0 to LCnt - 1 do
    begin
      CheckEqual(Int64(LRefB[I]), Int64(LBreaks[I]),
        'ascii cap eq break w' + IToS(LW) + ' i' + IToS(I));
      CheckEqual(Int64(LRefC[I]), Int64(LCols[I]),
        'ascii cap eq col w' + IToS(LW) + ' i' + IToS(I));
    end;
  end;

  { 非可打印 ASCII 一律回退（0）：tab / DEL / 控制符 / CJK / 组合符 }
  LAscii := 'ab'#9'cd';
  CheckEqual(Int64(0), Int64(TuiWrapBreaksAscii(PAnsiChar(LAscii),
    System.Length(LAscii), 4, LBreaks, LCols)), 'ascii rejects tab');
  LAscii := 'ab'#127'cd';
  CheckEqual(Int64(0), Int64(TuiWrapBreaksAscii(PAnsiChar(LAscii),
    System.Length(LAscii), 4, LBreaks, LCols)), 'ascii rejects del');
  LAscii := 'ab'#1'cd';
  CheckEqual(Int64(0), Int64(TuiWrapBreaksAscii(PAnsiChar(LAscii),
    System.Length(LAscii), 4, LBreaks, LCols)), 'ascii rejects control');
  LAscii := 'ab'#$E4#$B8#$AD'cd';
  CheckEqual(Int64(0), Int64(TuiWrapBreaksAscii(PAnsiChar(LAscii),
    System.Length(LAscii), 4, LBreaks, LCols)), 'ascii rejects cjk');
  LAscii := 'aaaa'#$CC#$81'bbbb';
  CheckEqual(Int64(0), Int64(TuiWrapBreaksAscii(PAnsiChar(LAscii),
    System.Length(LAscii), 4, LBreaks, LCols)), 'ascii rejects combining');

  { 截断检查窗只覆盖所需前缀：窗内非 ASCII 回退，窗外非 ASCII 不影响 }
  LAscii := 'aaaaa'#$E4#$B8#$AD + StringOfChar('a', 35);
  CheckEqual(Int64(0), Int64(TuiWrapBreaksAscii(PAnsiChar(LAscii),
    System.Length(LAscii), 4, LBreaks, LCols, 2)),
    'ascii rejects cjk inside cap window');
  LAscii := StringOfChar('a', 40) + #$E4#$B8#$AD;
  LCnt := TuiWrapBreaksAscii(PAnsiChar(LAscii), System.Length(LAscii), 4,
    LBreaks, LCols, 9);
  CheckEqual(Int64(10), Int64(LCnt), 'ascii cap window count');
  CheckEqual(Int64(36), Int64(LBreaks[9]), 'ascii cap window boundary');
  CheckEqual(Int64(36), Int64(LCols[9]), 'ascii cap window boundary col');
end;

{ T2.7 ASCII 列映射快路径：窗口内每字节 1 列、窗口边界停扫；非 ASCII
  仍走字素步进（CJK 宽度 2 / 映射进末列）。 }
procedure TestRowMapAsciiFastPath;
var
  LMap: TColMapArray;
  LAscii, LText: AnsiString;
  LW, LScanned, I: Integer;
begin
  LAscii := 'abcdefghij';
  LMap := nil;

  { 段首窗口 4 列：从字节 3 起 4 个字节，列 = 绝对列 3..6 }
  LW := TuiRowMapSpan(PAnsiChar(LAscii), 10, 3, 3, 4, LMap, LScanned);
  CheckEqual(Int64(4), Int64(LW), 'ascii map width');
  CheckEqual(Int64(7), Int64(LScanned), 'ascii map scanned');
  for I := 0 to 4 do
    CheckEqual(Int64(3 + I), Int64(LMap[3 + I]),
      'ascii map col ' + IToS(3 + I));

  { 窗口越过行尾：扫到 ALen，宽度 = 剩余字节，行尾映射值 = 累计列 }
  LW := TuiRowMapSpan(PAnsiChar(LAscii), 10, 8, 0, 10, LMap, LScanned);
  CheckEqual(Int64(2), Int64(LW), 'ascii map tail width');
  CheckEqual(Int64(10), Int64(LScanned), 'ascii map tail scanned');
  CheckEqual(Int64(2), Int64(LMap[10]), 'ascii map tail boundary col');

  { 整行映射（AWidth <= 0）与逐字节列一一对应 }
  LW := TuiRowMapSpan(PAnsiChar(LAscii), 10, 0, 0, 0, LMap, LScanned);
  CheckEqual(Int64(10), Int64(LW), 'ascii map whole width');
  CheckEqual(Int64(10), Int64(LScanned), 'ascii map whole scanned');
  for I := 0 to 10 do
    CheckEqual(Int64(I), Int64(LMap[I]), 'ascii map whole col ' + IToS(I));

  { 非 ASCII 回退：'中a' → 中宽 2（字节 0..2 进末列 2）、a 起 3 列 2 }
  LText := '中a';
  LW := TuiRowMapSpan(PAnsiChar(LText), System.Length(LText), 0, 0, 6, LMap,
    LScanned);
  CheckEqual(Int64(3), Int64(LW), 'cjk map width');
  CheckEqual(Int64(4), Int64(LScanned), 'cjk map scanned');
  CheckEqual(Int64(0), Int64(LMap[0]), 'cjk map col 0');
  CheckEqual(Int64(2), Int64(LMap[1]), 'cjk map col 1');
  CheckEqual(Int64(2), Int64(LMap[2]), 'cjk map col 2');
  CheckEqual(Int64(2), Int64(LMap[3]), 'cjk map col 3');
  CheckEqual(Int64(3), Int64(LMap[4]), 'cjk map col 4');
end;

{ E3-T6 视觉段渲染：段外字符不写、段首映射为 0 列、token/选区按段裁剪、
  tab 与宽字在段内按整字素落格。 }
procedure TestRowSpan;
var
  LBuf: TBuffer;
  LRow: TTuiRowView;
  LMap: TColMapArray;
  LPal: TTuiSyntaxStyleArray;
  LBase: TStyle;
  LText: AnsiString;
  LSels: array[0..0] of TTuiSelRun;
  LToks: TTuiTokenArray;
  LScanned, LWidth: Integer;
begin
  LBase := BaseStyle;
  LPal := Palette;
  LBuf := TBuffer.CreateFilled(TRect.Make(0, 0, BW, BH), CELL_EMPTY);
  try
    { ASCII 中段：'abcdefghij'[4..9) → 'efghi' 起于 AX，段外不写 }
    LText := 'abcdefghij';
    LRow := Default(TTuiRowView);
    LRow.P := PAnsiChar(LText);
    LRow.Len := System.Length(LText);
    LRow.Source := rsScrollback;
    LRow.SourceTag := 1;
    LRow.Lang := lgNone;
    LRow.TokGen := 1;
    LRow.CaretByte := -1;
    LRow.ByteFrom := 4;
    LRow.ByteTo := 9;
    LRow.ColFrom := 4;
    TuiRowWrite(LBuf, 0, 2, 6, LRow, LBase, LPal, LMap, True);
    CheckTrue(System.Copy(RowAsString(LBuf, 0), 1, 8) = '  efghi ',
      'span ascii prefix, got [' + System.Copy(RowAsString(LBuf, 0), 1, 8) + ']');

    { 列映射段面：从段首起算 0 列，映射值 = 行内绝对列 }
    LText := 'a'#9'bc';
    LWidth := TuiRowMapSpan(PAnsiChar(LText), System.Length(LText), 1, 1, 4,
      LMap, LScanned);
    CheckEqual(Int64(4), Int64(LWidth), 'span map scanned width');
    CheckEqual(Int64(3), Int64(LScanned), 'span map scanned bytes');
    CheckEqual(Int64(1), Int64(LMap[1]), 'span map start col');
    CheckEqual(Int64(4), Int64(LMap[2]), 'span map tab end col');
    CheckEqual(Int64(5), Int64(LMap[3]), 'span map b end col');

    { 宽字段：'汉字测试'[3..6) = '字'，屏幕列 0 起写一格宽字 }
    LText := '汉字测试';
    FillSentinel(LBuf, ' ', LBase);
    LRow.P := PAnsiChar(LText);
    LRow.Len := System.Length(LText);
    LRow.ByteFrom := 3;
    LRow.ByteTo := 6;
    LRow.ColFrom := 2;
    TuiRowWrite(LBuf, 0, 0, 4, LRow, LBase, LPal, LMap, True);
    CheckTrue(CellGlyphAsString(LBuf.CellAt(0, 0)^) = '字',
      'span wide glyph starts at col 0');
    CheckEqual(Int64(2), Int64(LBuf.CellAt(0, 0)^.Width), 'span wide width');

    { token 裁剪：关键字段跨段首，可见部分仍着 token 色 }
    LText := 'procedure Run;';
    FillSentinel(LBuf, ' ', LBase);
    LToks := TokenizeLine(LText, lgPascal);
    LRow.P := PAnsiChar(LText);
    LRow.Len := System.Length(LText);
    LRow.ByteFrom := 4;
    LRow.ByteTo := 10;
    LRow.ColFrom := 4;
    if System.Length(LToks) > 0 then
    begin
      LRow.Tokens := @LToks[0];
      LRow.TokCount := System.Length(LToks);
    end;
    TuiRowWrite(LBuf, 0, 0, 8, LRow, LBase, LPal, LMap, True);
    CheckTrue(System.Copy(RowAsString(LBuf, 0), 1, 6) = 'edure ',
      'span token glyphs, got [' + System.Copy(RowAsString(LBuf, 0), 1, 6) + ']');
    CheckTrue(CellFgIs(LBuf.CellAt(0, 0)^, LPal[Ord(tkKeyword)].Fg),
      'span token color clipped at span start');

    { 选区裁剪：绝对列 [0..8) 在段 [4..12) 内 = 屏幕列 0..4 反色 }
    LText := 'abcdefghijklmnop';
    FillSentinel(LBuf, ' ', LBase);
    LRow.P := PAnsiChar(LText);
    LRow.Len := System.Length(LText);
    LRow.ByteFrom := 4;
    LRow.ByteTo := 12;
    LRow.ColFrom := 4;
    LRow.Tokens := nil;
    LRow.TokCount := 0;
    LSels[0].ColFrom := 0;
    LSels[0].ColTo := 8;
    LRow.SelRuns := @LSels[0];
    LRow.SelCount := 1;
    LRow.SelHash := TuiSelRunsHash(@LSels[0], 1);
    TuiRowWrite(LBuf, 0, 0, 8, LRow, LBase, LPal, LMap, True);
    CheckTrue(CellFgIs(LBuf.CellAt(0, 0)^, LBase.Bg),
      'span selection inverted at 0');
    CheckTrue(CellFgIs(LBuf.CellAt(3, 0)^, LBase.Bg),
      'span selection inverted at 3');
    CheckTrue(CellFgIs(LBuf.CellAt(4, 0)^, LBase.Fg),
      'span selection ends at 4');
  finally
    LBuf.Free;
  end;
end;

procedure TestRowSpanSegmentEdges;
var
  LBuf: TBuffer;
  LRow: TTuiRowView;
  LMap: TColMapArray;
  LPal: TTuiSyntaxStyleArray;
  LBase: TStyle;
  LText: AnsiString;
  LSels: array[0..0] of TTuiSelRun;
  LToks: TTuiTokenArray;
begin
  LBase := BaseStyle;
  LPal := Palette;
  LBuf := TBuffer.CreateFilled(TRect.Make(0, 0, BW, BH), CELL_EMPTY);
  try
    { ① 非末段内容宽 < 窗宽（宽字素提前断行）：右侧必须回填空白。
       'ab字cd' 段 [0,2) 宽 2、窗宽 3 → col 2 = 空格（宽字素整体进下一段）。 }
    LText := 'ab'#$E5#$AD#$97'cd';
    FillSentinel(LBuf, '.', LBase);
    LRow := Default(TTuiRowView);
    LRow.P := PAnsiChar(LText);
    LRow.Len := System.Length(LText);
    LRow.Source := rsEditor;
    LRow.SourceTag := 1;
    LRow.Lang := lgNone;
    LRow.TokGen := 1;
    LRow.CaretByte := -1;
    LRow.ByteFrom := 0;
    LRow.ByteTo := 2;
    LRow.ColFrom := 0;
    TuiRowWrite(LBuf, 0, 0, 3, LRow, LBase, LPal, LMap, True);
    CheckTrue(System.Copy(RowAsString(LBuf, 0), 1, 3) = 'ab ',
      'segment tail blank on wide glyph break, got [' +
      System.Copy(RowAsString(LBuf, 0), 1, 3) + ']');

    { ② 段止硬界：token 跨段止时只写本段字节（不能把下一段字符提前露出）。 }
    LText := 'aa procedure bb';
    FillSentinel(LBuf, '.', LBase);
    LToks := TokenizeLine(LText, lgPascal);
    LRow.P := PAnsiChar(LText);
    LRow.Len := System.Length(LText);
    LRow.ByteFrom := 0;
    LRow.ByteTo := 4;
    LRow.ColFrom := 0;
    LRow.Tokens := nil;
    LRow.TokCount := 0;
    if System.Length(LToks) > 0 then
    begin
      LRow.Tokens := @LToks[0];
      LRow.TokCount := System.Length(LToks);
    end;
    TuiRowWrite(LBuf, 0, 0, 8, LRow, LBase, LPal, LMap, True);
    CheckTrue(System.Copy(RowAsString(LBuf, 0), 1, 8) = 'aa p    ',
      'token clipped at segment end, got [' +
      System.Copy(RowAsString(LBuf, 0), 1, 8) + ']');

    { ③ 选区跨段止：绝对列 [8..14) ∩ 段 [4..12) = 屏幕列 4..7 反色。 }
    LText := 'abcdefghijklmnop';
    FillSentinel(LBuf, ' ', LBase);
    LRow.P := PAnsiChar(LText);
    LRow.Len := System.Length(LText);
    LRow.ByteFrom := 4;
    LRow.ByteTo := 12;
    LRow.ColFrom := 4;
    LRow.Tokens := nil;
    LRow.TokCount := 0;
    LSels[0].ColFrom := 8;
    LSels[0].ColTo := 14;
    LRow.SelRuns := @LSels[0];
    LRow.SelCount := 1;
    LRow.SelHash := TuiSelRunsHash(@LSels[0], 1);
    TuiRowWrite(LBuf, 0, 0, 8, LRow, LBase, LPal, LMap, True);
    CheckTrue(CellFgIs(LBuf.CellAt(3, 0)^, LBase.Fg),
      'span selection: before run keeps base');
    CheckTrue(CellFgIs(LBuf.CellAt(4, 0)^, LBase.Bg),
      'span selection: run starts inverted at 4');
    CheckTrue(CellFgIs(LBuf.CellAt(7, 0)^, LBase.Bg),
      'span selection: run ends inverted at 7');

    { ④ 水平滚动左缘（E3-T6）：切点落宽字素内部 → 上取整到字素边界，
      MapCol = 该字素真实列（屏幕列 = MapCol − ColFrom）；左余列留空。 }
    LText := 'a'#$E4#$B8#$AD'b'#$E4#$B8#$AD'c';   { a中b中c = 7 列 }
    FillSentinel(LBuf, '.', LBase);
    { 页契约：整块先以正文底铺满（左余列由此得空白）。 }
    LBuf.FillRect(TRect.Make(0, 0, BW, 1), ' ', LBase);
    LRow.P := PAnsiChar(LText);
    LRow.Len := System.Length(LText);
    LRow.ByteFrom := BytePosAfterColP(PAnsiChar(LText), System.Length(LText), 2);
    LRow.ByteTo := System.Length(LText);
    LRow.ColFrom := 2;
    LRow.MapCol := RowDisplayColP(PAnsiChar(LText), System.Length(LText),
      LRow.ByteFrom);
    LRow.Tokens := nil;
    LRow.TokCount := 0;
    LRow.SelRuns := nil;
    LRow.SelCount := 0;
    LRow.SelHash := 0;
    CheckEqual(Int64(4), Int64(LRow.ByteFrom),
      'hscroll: left edge snaps past straddling wide glyph');
    CheckEqual(Int64(3), Int64(LRow.MapCol),
      'hscroll: map origin = glyph true column');
    TuiRowWrite(LBuf, 0, 0, 5, LRow, LBase, LPal, LMap, True);
    CheckTrue(CellGlyphAsString(LBuf.CellAt(0, 0)^) = ' ',
      'hscroll: partial glyph column left blank');
    CheckTrue(CellGlyphAsString(LBuf.CellAt(1, 0)^) = 'b',
      'hscroll: first full glyph at offset column');
    CheckTrue(CellGlyphAsString(LBuf.CellAt(2, 0)^) = '中',
      'hscroll: wide glyph follows at true column');
    CheckTrue(CellGlyphAsString(LBuf.CellAt(4, 0)^) = 'c',
      'hscroll: tail glyph at true column');
    { MapCol 缺省（0）的旧段视图回落 ColFrom：屏幕列 0 起写。 }
    LRow.MapCol := 0;
    LRow.ByteFrom := 4;
    LRow.ColFrom := 4;
    FillSentinel(LBuf, '.', LBase);
    TuiRowWrite(LBuf, 0, 0, 5, LRow, LBase, LPal, LMap, True);
    CheckTrue(CellGlyphAsString(LBuf.CellAt(0, 0)^) = 'b',
      'legacy segment view falls back to ColFrom origin');
  finally
    LBuf.Free;
  end;
end;

{ ── E3-T8 装饰层：参考线/空白点/当前行 tint/围栏 tint 的 glyph 与配色；
   真 `TRowRenderService.RenderLine`（装饰面重载）驱动 shipped 路径。 ── }
procedure TestDecorGlyphs;
var
  Buf: TBuffer;
  Svc: TRowRenderService;
  Fake: TFakeTokens;
  Th: TTuiTheme;
  DS: TTuiRowDecorStyle;
  LRow: TTuiRowView;
  LText: AnsiString;
  LToks: TTuiTokenArray;
  LBase: TStyle;
  LPal: TTuiSyntaxStyleArray;
  I: Integer;
begin
  LBase := BaseStyle;
  LPal := nil;
  Th := TuiThemeBuild(ttGrokNight);
  DS := TuiRowDecorStyleFor(Th);
  Buf := TBuffer.CreateFilled(TRect.Make(0, 0, 24, 4), TCell(CELL_EMPTY));
  Fake := TFakeTokens.Create;
  Svc := TRowRenderService.Create(@Fake.Into);
  try
    LText := '    x  y';
    LToks := TokenizeLine(LText, lgNone);
    LRow := MakeRow(LText, lgNone, 7, 1, LToks);
    LRow.Decor := [rdCurrentRow, rdGuide, rdWhitespace];
    CheckFalse(Svc.RenderLine(Buf, 0, 0, 20, LRow, LBase, LPal, DS, True),
      'decor row first render misses');
    CheckTrue(CellGlyphAsString(Buf.CellAt(3, 0)^) = '│',
      'guide glyph on tab stop');
    CheckTrue(ColorEquals(Buf.CellAt(3, 0)^.Fg, DS.Guide.Fg),
      'guide uses rail color');
    for I := 0 to 2 do
      CheckTrue(CellGlyphAsString(Buf.CellAt(I, 0)^) = '·',
        'leading space dot @' + IToS(I));
    CheckTrue(CellGlyphAsString(Buf.CellAt(5, 0)^) = '·',
      'inner space dot after text');
    CheckTrue(CellGlyphAsString(Buf.CellAt(6, 0)^) = '·',
      'second inner space dot');
    CheckTrue(ColorEquals(Buf.CellAt(5, 0)^.Fg, DS.Whitespace.Fg),
      'dot uses dim whitespace color');
    CheckTrue(CellGlyphAsString(Buf.CellAt(4, 0)^) = 'x',
      'text glyph preserved under tint');
    CheckTrue(ColorEquals(Buf.CellAt(4, 0)^.Bg, DS.CurrentRow.Bg),
      'current-row tint under text');
    CheckTrue(ColorEquals(Buf.CellAt(12, 0)^.Bg, DS.CurrentRow.Bg),
      'current-row tint reaches blank tail');
    CheckTrue(Svc.RenderLine(Buf, 0, 0, 20, LRow, LBase, LPal, DS, True),
      'decor row caches on repeat');

    { tab：空白箭头 + tab 停参考线（无当前行 tint 干扰） }
    LText := #9'x';
    LToks := TokenizeLine(LText, lgNone);
    LRow := MakeRow(LText, lgNone, 7, 1, LToks);
    LRow.Decor := [rdGuide, rdWhitespace];
    CheckFalse(Svc.RenderLine(Buf, 1, 0, 10, LRow, LBase, LPal, DS, True),
      'tab decor first render misses');
    CheckTrue(CellGlyphAsString(Buf.CellAt(0, 1)^) = '→',
      'tab arrow glyph');
    CheckTrue(ColorEquals(Buf.CellAt(0, 1)^.Fg, DS.Whitespace.Fg),
      'tab arrow uses whitespace color');
    CheckTrue(CellGlyphAsString(Buf.CellAt(3, 1)^) = '│',
      'tab stop guide at width boundary');
    CheckTrue(ColorEquals(Buf.CellAt(3, 1)^.Fg, DS.Guide.Fg),
      'tab stop guide uses rail color');

    { 围栏 tint：只换底，不换前景/属性 }
    LText := '```pascal';
    LToks := TokenizeLine(LText, lgNone);
    LRow := MakeRow(LText, lgNone, 7, 1, LToks);
    LRow.Decor := [rdFence];
    CheckFalse(Svc.RenderLine(Buf, 2, 0, 20, LRow, LBase, LPal, DS, True),
      'fence row first render misses');
    CheckTrue(ColorEquals(Buf.CellAt(0, 2)^.Bg, DS.Fence.Bg),
      'fence tint applied');
    CheckTrue(ColorEquals(Buf.CellAt(0, 2)^.Fg, LBase.Fg),
      'fence tint keeps foreground');
    CheckTrue(ColorEquals(Buf.CellAt(15, 2)^.Bg, DS.Fence.Bg),
      'fence tint reaches blank tail');

    { 无装饰位：底色回基底（判据不受装饰路径污染） }
    LRow := MakeRow(LText, lgNone, 7, 1, LToks);
    LRow.Decor := [];
    CheckFalse(Svc.RenderLine(Buf, 3, 0, 20, LRow, LBase, LPal, DS, True),
      'plain row first render misses');
    CheckTrue(ColorEquals(Buf.CellAt(15, 3)^.Bg, LBase.Bg),
      'plain row keeps base background');
  finally
    Svc.Free;
    Fake.Free;
    Buf.Free;
  end;
end;

{ ── E3-T8 装饰优先级：命中 > 选区 > 括号匹配 > 参考线/空白 > 当前行 tint
   > 基底（行服务内单点落地；选区/命中列跳过参考线与匹配）。 ── }
procedure TestDecorPriority;
var
  Buf: TBuffer;
  Svc: TRowRenderService;
  Fake: TFakeTokens;
  Th: TTuiTheme;
  DS: TTuiRowDecorStyle;
  LRow: TTuiRowView;
  LText: AnsiString;
  LToks: TTuiTokenArray;
  LBase: TStyle;
  LPal: TTuiSyntaxStyleArray;
  LSels: array[0..0] of TTuiSelRun;
  LMatches: array[0..1] of TTuiSelRun;
  LHits: array[0..1] of TTuiSelRun;
begin
  LBase := BaseStyle;
  LPal := nil;
  Th := TuiThemeBuild(ttGrokNight);
  DS := TuiRowDecorStyleFor(Th);
  Buf := TBuffer.CreateFilled(TRect.Make(0, 0, 24, 2), TCell(CELL_EMPTY));
  Fake := TFakeTokens.Create;
  Svc := TRowRenderService.Create(@Fake.Into);
  try
    LText := 'abcdefghij';
    LToks := TokenizeLine(LText, lgNone);
    LRow := MakeRow(LText, lgNone, 9, 1, LToks);
    LSels[0].ColFrom := 2;
    LSels[0].ColTo := 4;
    LRow.SelRuns := @LSels[0];
    LRow.SelCount := 1;
    LRow.SelHash := TuiSelRunsHash(@LSels[0], 1);
    LMatches[0].ColFrom := 3;             { 与选区重叠 → 必须被选区压住 }
    LMatches[0].ColTo := 4;
    LMatches[1].ColFrom := 5;
    LMatches[1].ColTo := 6;
    LRow.MatchRuns := @LMatches[0];
    LRow.MatchCount := 2;
    LHits[0].ColFrom := 6;
    LHits[0].ColTo := 8;
    LHits[1].ColFrom := 8;
    LHits[1].ColTo := 9;
    LRow.HitRuns := @LHits[0];
    LRow.HitCount := 2;
    LRow.HitCur := -1;                    { 两个都是非当前命中 }
    LRow.Decor := [rdCurrentRow, rdMatch, rdHit];
    CheckFalse(Svc.RenderLine(Buf, 0, 0, 20, LRow, LBase, LPal, DS, True),
      'priority row first render misses');
    { 选区反色：底色取当前行 tint，前景取基底前景（TuiRowInvertStyle） }
    CheckTrue(ColorEquals(Buf.CellAt(2, 0)^.Bg, LBase.Fg),
      'selection inverts over current-row tint');
    CheckTrue(ColorEquals(Buf.CellAt(2, 0)^.Fg, DS.CurrentRow.Bg),
      'selection foreground = tint bg');
    { 重叠列：选区压住括号匹配 }
    CheckTrue(ColorEquals(Buf.CellAt(3, 0)^.Bg, LBase.Fg),
      'selection beats overlapping bracket match');
    { 非重叠列：括号匹配 Warn 底 }
    CheckTrue(ColorEquals(Buf.CellAt(5, 0)^.Bg, DS.Match.Bg),
      'bracket match bg on free column');
    CheckTrue(ColorEquals(Buf.CellAt(5, 0)^.Fg, DS.Match.Fg),
      'bracket match fg on free column');
    { 命中轻 tint：只换底，token/基底前景保留 }
    CheckTrue(ColorEquals(Buf.CellAt(6, 0)^.Bg, DS.Hit.Bg),
      'hit range tints background');
    CheckTrue(ColorEquals(Buf.CellAt(6, 0)^.Fg, LBase.Fg),
      'hit tint keeps foreground');
    CheckTrue(ColorEquals(Buf.CellAt(0, 0)^.Bg, DS.CurrentRow.Bg),
      'untouched column keeps current-row tint');
    { 当前命中：整格反色（与查找/选区语义同形） }
    LRow.HitCur := 0;
    CheckFalse(Svc.RenderLine(Buf, 0, 0, 20, LRow, LBase, LPal, DS, True),
      'current hit change invalidates row');
    CheckTrue(ColorEquals(Buf.CellAt(6, 0)^.Bg, DS.HitCurrent.Bg),
      'current hit bg inverts');
    CheckTrue(ColorEquals(Buf.CellAt(6, 0)^.Fg, DS.HitCurrent.Fg),
      'current hit fg inverts');
    CheckTrue(ColorEquals(Buf.CellAt(7, 0)^.Bg, DS.HitCurrent.Bg),
      'current hit covers whole run');
    { 命中优先于括号匹配：同一列既命中又匹配时必须命中赢 }
    LMatches[1].ColFrom := 7;
    LMatches[1].ColTo := 8;
    LRow.HitCur := -1;
    CheckFalse(Svc.RenderLine(Buf, 0, 0, 20, LRow, LBase, LPal, DS, True),
      'match/hit overlap change invalidates row');
    CheckTrue(ColorEquals(Buf.CellAt(7, 0)^.Bg, DS.Hit.Bg),
      'hit beats bracket match on overlap');
  finally
    Svc.Free;
    Fake.Free;
    Buf.Free;
  end;
end;

{ ── E3-T8 装饰位进缓存键：位切换/装饰配色变化必须 miss；同键必须命中
   （ASkipReadback=True 让判据只剩键本身）。 ── }
procedure TestDecorCacheKey;
var
  Buf: TBuffer;
  Svc: TRowRenderService;
  Fake: TFakeTokens;
  Th: TTuiTheme;
  DS, DS2: TTuiRowDecorStyle;
  LRow: TTuiRowView;
  LText: AnsiString;
  LToks: TTuiTokenArray;
  LBase: TStyle;
  LPal: TTuiSyntaxStyleArray;
begin
  LBase := BaseStyle;
  LPal := nil;
  Th := TuiThemeBuild(ttGrokNight);
  DS := TuiRowDecorStyleFor(Th);
  LText := 'abcdef';
  LToks := TokenizeLine(LText, lgNone);
  LRow := MakeRow(LText, lgNone, 11, 1, LToks);
  Buf := TBuffer.CreateFilled(TRect.Make(0, 0, 16, 1), TCell(CELL_EMPTY));
  Fake := TFakeTokens.Create;
  Svc := TRowRenderService.Create(@Fake.Into);
  try
    LRow.Decor := [];
    CheckFalse(Svc.RenderLine(Buf, 0, 0, 12, LRow, LBase, LPal, DS, True),
      'plain baseline miss');
    CheckTrue(Svc.RenderLine(Buf, 0, 0, 12, LRow, LBase, LPal, DS, True),
      'plain baseline hit');

    LRow.Decor := [rdCurrentRow];
    CheckFalse(Svc.RenderLine(Buf, 0, 0, 12, LRow, LBase, LPal, DS, True),
      'decor bit change must miss');
    CheckTrue(ColorEquals(Buf.CellAt(11, 0)^.Bg, DS.CurrentRow.Bg),
      'tint painted on decor repaint');
    CheckTrue(Svc.RenderLine(Buf, 0, 0, 12, LRow, LBase, LPal, DS, True),
      'decor state hit on repeat');

    DS2 := DS;
    DS2.CurrentRow.Bg := RgbColor(44, 55, 66);
    CheckFalse(Svc.RenderLine(Buf, 0, 0, 12, LRow, LBase, LPal, DS2, True),
      'decor style change must miss');
    CheckTrue(ColorEquals(Buf.CellAt(11, 0)^.Bg, DS2.CurrentRow.Bg),
      'new tint painted on style repaint');

    LRow.Decor := [rdGutter];
    CheckFalse(Svc.RenderLine(Buf, 0, 0, 12, LRow, LBase, LPal, DS2, True),
      'gutter bit participates in key');
    CheckTrue(ColorEquals(Buf.CellAt(11, 0)^.Bg, LBase.Bg),
      'dropping tint restores base background');

    LRow.Decor := [];
    CheckFalse(Svc.RenderLine(Buf, 0, 0, 12, LRow, LBase, LPal, DS, True),
      'decor clear must miss');
    CheckTrue(Svc.RenderLine(Buf, 0, 0, 12, LRow, LBase, LPal, DS, True),
      'decor clear hit on repeat');
  finally
    Svc.Free;
    Fake.Free;
    Buf.Free;
  end;
end;

{ P2-169：块 fade 在写前预混样式（cell 级验证 + 缓存键参与） }
procedure TestBlockFadeRow;
var
  Buf: TBuffer;
  Svc: TRowRenderService;
  Fake: TFakeTokens;
  LRow: TTuiRowView;
  LText: AnsiString;
  LToks: TTuiTokenArray;
  LBase: TStyle;
  LPal: TTuiSyntaxStyleArray;
begin
  LBase := BaseStyle;
  LPal := Palette;
  LText := 'abc';
  LToks := TokenizeLine(LText, lgNone);
  LRow := MakeRow(LText, lgNone, 7, 1, LToks);
  Buf := TBuffer.CreateFilled(TRect.Make(0, 0, 16, 1), TCell(CELL_EMPTY));
  Fake := TFakeTokens.Create;
  Svc := TRowRenderService.Create(@Fake.Into);
  try
    LRow.Fade := 0;
    CheckFalse(Svc.RenderLine(Buf, 0, 0, 16, LRow, LBase, LPal, False, True),
      'no fade baseline miss');
    CheckTrue(CellFgIs(Buf.CellAt(0, 0)^, LBase.Fg), 'no fade full fg');

    LRow.Fade := 128;
    LRow.FadeBg := LBase.Bg;
    CheckFalse(Svc.RenderLine(Buf, 0, 0, 16, LRow, LBase, LPal, False, True),
      'fade change must miss');
    { (255-128)/255 线性混向底色：200→10 得 105，B 200→20 得 110。 }
    CheckTrue(CellFgIs(Buf.CellAt(0, 0)^, RgbColor(105, 105, 110)),
      'fade 128 blends halfway');
    CheckTrue(Svc.RenderLine(Buf, 0, 0, 16, LRow, LBase, LPal, False, True),
      'same fade hits');

    LRow.Fade := 64;
    CheckFalse(Svc.RenderLine(Buf, 0, 0, 16, LRow, LBase, LPal, False, True),
      'fade value in cache key');
    CheckTrue(Buf.CellAt(0, 0)^.Fg.R < 105, 'lower fade closer to bg');

    LRow.Fade := 0;
    CheckFalse(Svc.RenderLine(Buf, 0, 0, 16, LRow, LBase, LPal, False, True),
      'clear fade must miss');
    CheckTrue(CellFgIs(Buf.CellAt(0, 0)^, LBase.Fg), 'fade clear restores fg');
  finally
    Svc.Free;
    Fake.Free;
    Buf.Free;
  end;
end;

{ T6.2 L2：诊断下划线 run 只设 Ul（token 前景/底色保留），按 severity
  取色；run 变化/清除必须换缓存键并重绘。 }
procedure TestDiagUnderline;
var
  Buf: TBuffer;
  Svc: TRowRenderService;
  Fake: TFakeTokens;
  Th: TTuiTheme;
  DS: TTuiRowDecorStyle;
  LRow: TTuiRowView;
  LText: AnsiString;
  LToks: TTuiTokenArray;
  LBase: TStyle;
  LPal: TTuiSyntaxStyleArray;
  Runs: array[0..1] of TTuiDiagRun;
begin
  LBase := BaseStyle;
  LPal := nil;
  Th := TuiThemeBuild(ttGrokNight);
  DS := TuiRowDecorStyleFor(Th);
  Buf := TBuffer.CreateFilled(TRect.Make(0, 0, 24, 2), TCell(CELL_EMPTY));
  Fake := TFakeTokens.Create;
  Svc := TRowRenderService.Create(@Fake.Into);
  try
    LText := 'abcdef';
    LToks := TokenizeLine(LText, lgNone);
    LRow := MakeRow(LText, lgNone, 7, 1, LToks);
    Runs[0].ColFrom := 1;
    Runs[0].ColTo := 3;
    Runs[0].Severity := 0;
    Runs[1].ColFrom := 4;
    Runs[1].ColTo := 6;
    Runs[1].Severity := 2;
    LRow.Decor := [rdDiag];
    LRow.DiagRuns := @Runs[0];
    LRow.DiagCount := 2;
    CheckFalse(Svc.RenderLine(Buf, 0, 0, 12, LRow, LBase, LPal, DS, True),
      'diag first render misses');
    CheckTrue(ColorEquals(Buf.CellAt(1, 0)^.Ul, DS.Diag[0].Ul),
      'error underline at run start');
    CheckTrue(ColorEquals(Buf.CellAt(2, 0)^.Ul, DS.Diag[0].Ul),
      'error underline at run end');
    CheckFalse(ColorEquals(Buf.CellAt(0, 0)^.Ul, DS.Diag[0].Ul),
      'outside run keeps no error underline');
    CheckTrue(ColorEquals(Buf.CellAt(4, 0)^.Ul, DS.Diag[2].Ul),
      'info underline uses info color');
    CheckTrue(ColorEquals(Buf.CellAt(1, 0)^.Fg, Buf.CellAt(0, 0)^.Fg),
      'diagnostic keeps foreground');
    CheckTrue(ColorEquals(Buf.CellAt(1, 0)^.Bg, LBase.Bg),
      'diagnostic keeps background');
    CheckTrue(Svc.RenderLine(Buf, 0, 0, 12, LRow, LBase, LPal, DS, True),
      'diag row caches on repeat');

    Runs[1].Severity := 1;
    CheckFalse(Svc.RenderLine(Buf, 0, 0, 12, LRow, LBase, LPal, DS, True),
      'severity change must miss');
    CheckTrue(ColorEquals(Buf.CellAt(4, 0)^.Ul, DS.Diag[1].Ul),
      'warning underline repainted');

    LRow.DiagCount := 0;
    LRow.Decor := [];
    CheckFalse(Svc.RenderLine(Buf, 0, 0, 12, LRow, LBase, LPal, DS, True),
      'diag clear must miss');
    CheckFalse(ColorEquals(Buf.CellAt(4, 0)^.Ul, DS.Diag[1].Ul),
      'diag clear removes underline');
  finally
    Svc.Free;
    Fake.Free;
    Buf.Free;
  end;
end;

begin
  T := TTestSuite.Create('tui rowrender (E3-T3 W1b)');
  T.Test('equivalence whole line (E3-T3)', @TestEquivalenceWholeLine);
  T.Test('column window (E3-T3)', @TestColumnWindow);
  T.Test('service hit invalidate (E3-T3)', @TestServiceHitInvalidate);
  T.Test('line version hash cache (T2.6)', @TestLineVersionHashCache);
  T.Test('scroll token hit rate (T2.6)', @TestScrollTokenHitRate);
  T.Test('service zero alloc (E3-T3)', @TestServiceZeroAlloc);
  T.Test('tail fill right segment (E3-T3 W2a)', @TestTailFill);
  T.Test('syntax attributes render (E3-T8)', @TestSyntaxAttributesRender);
  T.Test('syntax attributes cache key (E3-T8)', @TestSyntaxAttributesCacheKey);
  T.Test('selection invert keeps attributes (E3-T8)', @TestSelectionInvertKeepsAttributes);
  T.Test('row decor glyphs (E3-T8)', @TestDecorGlyphs);
  T.Test('row decor priority (E3-T8)', @TestDecorPriority);
  T.Test('row decor cache key (E3-T8)', @TestDecorCacheKey);
  T.Test('row diag underline (T6.2)', @TestDiagUnderline);
  T.Test('hashes and pins (E3-T3)', @TestHashes);
  T.Test('wrap breaks pure algorithm (E3-T6)', @TestWrapBreaksPure);
  T.Test('wrap breaks column-aware (E3-T6)', @TestWrapBreaksCols);
  T.Test('wrap breaks ascii fast path (T2.7)', @TestWrapAsciiFastPath);
  T.Test('row map ascii fast path (T2.7)', @TestRowMapAsciiFastPath);
  T.Test('row span render (E3-T6)', @TestRowSpan);
  T.Test('row span segment edges (E3-T6)', @TestRowSpanSegmentEdges);
  T.Test('block fade row (P2-169)', @TestBlockFadeRow);
  if not T.Run then
    Halt(1);
end.
