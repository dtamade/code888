program e3t8_decor_probe;

{ E3-T8 行装饰层证据探针（判据探针；替换旧 24×6 临时调试面）。

  判据（Plan E3-T8 ④）：行缓存键含装饰位后，装饰变化不得导致全屏 miss——
  光标上下移动 1 行（内容无变化）时行服务 miss ≤3 行（旧光标行失 tint +
  新光标行得 tint，括号匹配另计）。

  测法（真 shipped 代码路径）：`TEditorPageCtl.Open/Render/RowStats` + 真
  `TRowRenderService`。页面 100×30（头 1 行 + 脚 1 行 → 可见 28 行），打开
  200 行 Pascal 风格内存文本；第 10/11 行（1-based，光标两落点）不含括号
  字符，避免括号匹配装饰额外失效行把判据顶穿。

  腿：
    ① 预热：同一状态连续 Render 3 次，RowStats 差值 miss 必须为 0；
    ② 下移 1 行（第 10 → 11 行行首）Render 一次，差值 miss ≤3；
    ③ 上移 1 行（回第 10 行行首）Render 一次，差值 miss ≤3。
  全满足打印一行机读摘要 `e3t8_decor_probe=PASS ...`；否则打印细节与
  `probe=FAIL` 并 Halt(1)。

  用法：
    build/bin/e3t8_decor_probe [--dump]

  --dump：额外打印光标行/装饰格样式快照（调试用，不参与判据）。stdout 由
  调用方 tee 到 build/logs/e3t8-decor-miss.log（build/ gitignored）。 }

{$I nextpas.core.settings.inc}

uses
  nextpas.core.thread.init,
  nextpas.core.tui.base,
  nextpas.core.tui.buffer,
  nextpas.core.tui.cell,
  nextpas.core.tui.color,
  nextpas.core.text.conv,
  code888.tui.port,
  code888.tui.layout,
  code888.tui.theme,
  code888.tui.session.editor,
  code888.tui.editor.doc;

const
  kRows = 200;
  kViewW = 100;
  kViewH = 30;
  kVisibleRows = kViewH - 2;   { 头 1 行 + 脚 1 行 }
  kCursorLine = 10;            { 1-based：上下移动的两落点行 }
  kCursorLineNext = 11;
  kMissLimit = 3;              { 判据上界 }

var
  GDump: Boolean = False;

{ 200 行 Pascal 风格夹具（周期 8）。行 10 = 'begin'，行 11 =
  '  if x then begin'：两落点行均无括号字符。 }
function BuildText: string;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to kRows - 1 do
  begin
    case I mod 8 of
      0: Result := Result + 'procedure demo' + IntToStr(I) + ';';
      1: Result := Result + 'begin';
      2: Result := Result + '  if x then begin';
      3: Result := Result + '    y := 42; // note';
      4: Result := Result + '    z := y + 1;';
      5: Result := Result + '  end;';
      6: Result := Result + '  x := x + 1;';
    else
      Result := Result + 'end;';
    end;
    if I < kRows - 1 then
      Result := Result + #10;
  end;
end;

procedure DumpCell(AB: TBuffer; AX, AY: Integer; const ALabel: string);
var
  LC: PCell;
begin
  LC := AB.CellAt(AX, AY);
  if LC = nil then
  begin
    WriteLn(ALabel, '=nil');
    Exit;
  end;
  WriteLn(ALabel, ' glyph=', CellGlyphAsString(LC^), ' fg=',
    ColorToHex(LC^.Fg), ' bg=', ColorToHex(LC^.Bg));
end;

{ 光标行（0 基）+ 其上下邻行的 gutter/正文格样式；仅调试，不参与判据。 }
procedure DumpDecor(AB: TBuffer; ARow, AGutW: Integer);
var
  X, Y: Integer;
begin
  WriteLn('--dump cursor_row=', IntToStr(ARow), ' gut_w=', IntToStr(AGutW),
    '（0 基；无滚动时 screen_y = row + 1）');
  for Y := ARow - 1 to ARow + 1 do
    for X := 0 to 12 do
      DumpCell(AB, X, 1 + Y,
        '  cell[' + IntToStr(X) + ',' + IntToStr(1 + Y) + ']');
end;

procedure Fail(const AWhy: string);
begin
  WriteLn('probe=FAIL ', AWhy);
  Halt(1);
end;

procedure ParseArgs;
var
  I: Integer;
begin
  I := 1;
  while I <= ParamCount do
  begin
    if ParamStr(I) = '--dump' then
      GDump := True;                     { 未知参数忽略（调试面不设门） }
    Inc(I);
  end;
end;

var
  Th: TTuiTheme;
  Ctl: TEditorPageCtl;
  L: TTuiLayout;
  B: TBuffer;
  LText, LFail: string;
  LStarts: array[0..1] of Integer;
  LH0, LM0, LH1, LM1: Int64;
  LWarmMiss, LWarmHits, LDownMiss, LDownRows, LUpMiss, LUpRows: Integer;
  LRow, LCol, LStart10, LStart11, LGutW, I: Integer;
begin
  ParseArgs;
  Th := TuiThemeBuild(ttGrokNight);
  LText := BuildText;
  Ctl := TEditorPageCtl.Create(Th);
  B := TBuffer.CreateFilled(TRect.Make(0, 0, kViewW, kViewH),
    TCell(CELL_EMPTY));
  try
    if not Ctl.Open('probe.pas', LText, tfrOk, System.Length(LText), False,
      True, '', LFail) then
      Fail('open: ' + LFail);
    if Ctl.Ed.LineCount <> kRows then
      Fail('lines=' + IntToStr(Ctl.Ed.LineCount) + ' expected=' +
        IntToStr(kRows));
    if Ctl.Ed.LineWindow(kCursorLine - 1, 2, LStarts) <> 2 then
      Fail('line window 10..11 unavailable');
    LStart10 := LStarts[0];
    LStart11 := LStarts[1];
    if (LStart10 <= 0) or (LStart11 <= LStart10) then
      Fail('line starts not increasing');

    L := Default(TTuiLayout);
    L.Side := TRect.Make(0, 0, kViewW, kViewH);

    { 首帧铺底（不计入预热窗），光标停在第 10 行行首。 }
    Ctl.Ed.Editor.MoveTo(LStart10);
    Ctl.Ed.Editor.CursorRowCol(LRow, LCol);
    if LRow <> kCursorLine - 1 then
      Fail('caret row=' + IntToStr(LRow) + ' expected=' +
        IntToStr(kCursorLine - 1));
    Ctl.Render(B, L);

    { ① 预热：同状态连续 3 帧，装饰位/内容位键全等 → 零 miss。 }
    Ctl.RowStats(LH0, LM0);
    for I := 1 to 3 do
      Ctl.Render(B, L);
    Ctl.RowStats(LH1, LM1);
    LWarmHits := Integer(LH1 - LH0);
    LWarmMiss := Integer(LM1 - LM0);

    { ② 下移 1 行：第 11 行行首。 }
    Ctl.Ed.Editor.MoveTo(LStart11);
    Ctl.Ed.Editor.CursorRowCol(LRow, LCol);
    if LRow <> kCursorLineNext - 1 then
      Fail('down caret row=' + IntToStr(LRow) + ' expected=' +
        IntToStr(kCursorLineNext - 1));
    Ctl.RowStats(LH0, LM0);
    Ctl.Render(B, L);
    Ctl.RowStats(LH1, LM1);
    LDownRows := Integer((LH1 - LH0) + (LM1 - LM0));
    LDownMiss := Integer(LM1 - LM0);
    if GDump then
    begin
      LGutW := EditorGutterWidth(kViewW, kRows);
      DumpDecor(B, LRow, LGutW);
    end;

    { ③ 上移 1 行：回第 10 行行首。 }
    Ctl.Ed.Editor.MoveTo(LStart10);
    Ctl.Ed.Editor.CursorRowCol(LRow, LCol);
    if LRow <> kCursorLine - 1 then
      Fail('up caret row=' + IntToStr(LRow) + ' expected=' +
        IntToStr(kCursorLine - 1));
    Ctl.RowStats(LH0, LM0);
    Ctl.Render(B, L);
    Ctl.RowStats(LH1, LM1);
    LUpRows := Integer((LH1 - LH0) + (LM1 - LM0));
    LUpMiss := Integer(LM1 - LM0);

    if (LWarmMiss = 0) and (LWarmHits = 3 * kVisibleRows) and
      (LDownRows = kVisibleRows) and (LUpRows = kVisibleRows) and
      (LDownMiss <= kMissLimit) and (LUpMiss <= kMissLimit) then
    begin
      WriteLn('e3t8_decor_probe=PASS rows=', IntToStr(Ctl.Ed.LineCount),
        ' visible=', IntToStr(LDownRows), ' warm_miss=', IntToStr(LWarmMiss),
        ' down_miss=', IntToStr(LDownMiss), ' up_miss=', IntToStr(LUpMiss));
      Exit;
    end;

    WriteLn('warm: frames=3 hits=', IntToStr(LWarmHits), ' miss=',
      IntToStr(LWarmMiss), ' (expect hits=', IntToStr(3 * kVisibleRows),
      ' miss=0)');
    WriteLn('down: line ', IntToStr(kCursorLine), '->',
      IntToStr(kCursorLineNext), ' hits=', IntToStr(LDownRows - LDownMiss),
      ' miss=', IntToStr(LDownMiss), ' rows=', IntToStr(LDownRows),
      ' (expect rows=', IntToStr(kVisibleRows), ' miss<=',
      IntToStr(kMissLimit), ')');
    WriteLn('up: line ', IntToStr(kCursorLineNext), '->',
      IntToStr(kCursorLine), ' hits=', IntToStr(LUpRows - LUpMiss),
      ' miss=', IntToStr(LUpMiss), ' rows=', IntToStr(LUpRows),
      ' (expect rows=', IntToStr(kVisibleRows), ' miss<=',
      IntToStr(kMissLimit), ')');
    WriteLn('probe=FAIL rows=', IntToStr(Ctl.Ed.LineCount), ' visible=',
      IntToStr(LDownRows), ' warm_miss=', IntToStr(LWarmMiss), ' down_miss=',
      IntToStr(LDownMiss), ' up_miss=', IntToStr(LUpMiss));
    Halt(1);
  finally
    B.Free;
    Ctl.Free;
  end;
end.
