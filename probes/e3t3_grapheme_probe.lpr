program e3t3_grapheme_probe;

{ E3-T3 F29 「Unicode 边界断言组」取证探针（先测后判的测量腿）。

  问题：render.row.RenderRow 的列映射把多字节字素的**每个内部字节**都记到
  字素**末列**；若 token 边界落在字素内部（ASCII 基字 + 组合符/ZWJ/VS16 续段，
  或手工构造的半个 CJK 字节切分），字节切点与列切点脱节 → 字素被两次 WriteSeg
  切开、写半个 UTF-8 序列（乱码 cell / 列漂移）。

  本探针只测不判：
    ① 真实 tokenizer（code888.tui.syntax，逐字节扫描）对多字节源行产出哪些
       token 边界、哪些边界**不是**字素边界（RowDisplayStep 字素步进为真值）。
    ② 手工 token 数组 + 真实 RenderRow 写进真实 TBuffer：逐列 dump
       glyph 原始字节 / Width / Skip / Fg —— 这是修复前/后的逐字节证据。
    ③ 选区 run 投影与行尾（宽字 2 列 / 零宽续段）列映射。

  用法：
    export NEXTPAS_CORE=<nextPas>/core
    sh scripts/compile-pas.sh e3t3_grapheme_probe build/bin/e3t3_grapheme_probe \
      probes/e3t3_grapheme_probe.lpr <FPC_FLAGS> -- $(CODE888_SRC_ALL)
    build/bin/e3t3_grapheme_probe

  输出为确定性行文本，可直接 diff 修复前/后两次运行。 }

{$I nextpas.core.settings.inc}

uses
  nextpas.core.tui.base,
  nextpas.core.tui.buffer,
  nextpas.core.tui.cell,
  nextpas.core.tui.color,
  nextpas.core.tui.style,
  code888.tui.render.row,
  code888.tui.selection,
  code888.tui.syntax,
  code888.tui.scrollback.types;

const
  BW = 24;

type
  { SelRuns 是 TScrollbackViewLine 内联匿名数组类型，跨单元不可直接赋值——
    探针侧具名别名 + 逐项拷贝（不复制产品代码语义）。 }
  TRunsArray = array of TScrollbackSelRun;

function IStr(AValue: Integer): string;
begin
  System.Str(AValue, Result);
end;
function BoolToStrShort(AValue: Boolean): string; inline;
begin
  if AValue then
    Result := 'Y'
  else
    Result := 'N';
end;

{ 选择侧三件换算逐列 dump：列 0..endCol（含行尾光标列） }
procedure DumpColFns(const AText: AnsiString);
var
  C, LEndCol: Integer;
begin
  LEndCol := RowDisplayCol(AText, System.Length(AText));
  for C := 0 to LEndCol do
    WriteLn('    col=', IStr(C), ' BytePosForCol=', IStr(BytePosForCol(AText, C)),
      ' BytePosAfterCol=', IStr(BytePosAfterCol(AText, C)));
  WriteLn('    BytePosForCol(99)=', IStr(BytePosForCol(AText, 99)),
    ' BytePosAfterCol(99)=', IStr(BytePosAfterCol(AText, 99)));
  for C := 0 to System.Length(AText) do
    WriteLn('    byte=', IStr(C), ' ColForBytePos=', IStr(ColForBytePos(AText, C)));
end;

{ 字节串 → 空格分隔两位十六进制 }
function HexBytes(const AText: AnsiString): string;
var
  I: Integer;
  LByte: Integer;
const
  kDigits = '0123456789abcdef';
begin
  Result := '';
  for I := 1 to System.Length(AText) do
  begin
    LByte := Ord(AText[I]);
    Result := Result + kDigits[(LByte shr 4) + 1] + kDigits[(LByte and 15) + 1] + ' ';
  end;
end;

{ 可打印形式（>=0x20 且 <0x7F 原样，其余 '.'） }
function VisBytes(const AText: AnsiString): string;
var
  I: Integer;
begin
  Result := '';
  for I := 1 to System.Length(AText) do
    if (Ord(AText[I]) >= 32) and (Ord(AText[I]) < 127) then
      Result := Result + AText[I]
    else
      Result := Result + '.';
end;

function ColorStr(const C: TColor): string;
begin
  Result := 'kind' + IStr(Ord(C.Kind));
  case C.Kind of
    ckUnset: Result := 'unset';
    ckReset: Result := 'reset';
    ckIndexed: Result := 'idx' + IStr(C.Index);
    ckRgb: Result := 'rgb(' + IStr(C.R) + ',' + IStr(C.G) + ',' + IStr(C.B) + ')';
  end;
end;

{ 字节偏移是否为字素边界（0 / 逐字素步进落点）：判据走 shipped RowDisplayStep }
function IsGraphemeBoundary(const AText: AnsiString; AByte: Integer): Boolean;
var
  P, B, W: Integer;
begin
  if AByte <= 0 then
    Exit(True);
  if AByte > System.Length(AText) then
    Exit(False);
  P := 0;
  while P < AByte do
  begin
    if not RowDisplayStep(PAnsiChar(AText), System.Length(AText), P, 0, B, W) then
      Exit(False);
    Inc(P, B);
  end;
  Result := P = AByte;
end;

procedure DumpGraphemes(const AText: AnsiString);
var
  P, B, W: Integer;
begin
  WriteLn('  graphemes len=', IStr(System.Length(AText)));
  P := 0;
  while P < System.Length(AText) do
  begin
    if not RowDisplayStep(PAnsiChar(AText), System.Length(AText), P, 0, B, W) then
      Break;
    WriteLn('    [', IStr(P), '..', IStr(P + B), ') w=', IStr(W),
      ' bytes="', VisBytes(System.Copy(AText, P + 1, B)), '" hex=',
      HexBytes(System.Copy(AText, P + 1, B)));
    Inc(P, B);
  end;
end;

procedure DumpTokens(const AText: AnsiString; ALang: TLangId);
var
  Tk: TTuiTokenArray;
  I, LTo: Integer;
begin
  Tk := TokenizeLine(AText, ALang);
  WriteLn('  tokens lang=', IStr(Ord(ALang)), ' count=', IStr(System.Length(Tk)));
  for I := 0 to High(Tk) do
  begin
    LTo := Tk[I].ByteFrom + Tk[I].ByteLen;
    WriteLn('    tok', IStr(I), ' [', IStr(Tk[I].ByteFrom), '..', IStr(LTo),
      ') kind=', IStr(Ord(Tk[I].Kind)), ' fromAligned=',
      BoolToStrShort(IsGraphemeBoundary(AText, Tk[I].ByteFrom)),
      ' toAligned=', BoolToStrShort(IsGraphemeBoundary(AText, LTo)));
  end;
end;

function Tok(const AFrom, ALen: Integer; AKind: TTuiTokenKind): TTuiToken;
begin
  Result.ByteFrom := AFrom;
  Result.ByteLen := ALen;
  Result.Kind := AKind;
end;

procedure RenderScene(const ALabel, AText: AnsiString; AToks: TTuiTokenArray;
  ARuns: TRunsArray);
var
  B: TBuffer;
  V: TScrollbackViewLine;
  Cols: TColMapArray;
  ABase: TStyle;
  Syn: array of TColor;
  X, LEnd: Integer;
  LCell: PCell;
  I: Integer;
begin
  B := TBuffer.CreateFilled(TRect.Make(0, 0, BW, 2), CELL_EMPTY);
  ABase := Default(TStyle);
  ABase.Fg := RgbColor(1, 1, 1);
  ABase.Bg := RgbColor(2, 2, 2);
  SetLength(Syn, 9);
  Syn[Ord(tkText)] := RgbColor(10, 10, 10);
  Syn[Ord(tkKeyword)] := RgbColor(20, 20, 20);
  Syn[Ord(tkString)] := RgbColor(30, 30, 30);
  Syn[Ord(tkComment)] := RgbColor(40, 40, 40);
  Syn[Ord(tkNumber)] := RgbColor(50, 50, 50);
  Syn[Ord(tkType)] := RgbColor(60, 60, 60);
  Syn[Ord(tkOperator)] := RgbColor(70, 70, 70);
  Syn[Ord(tkAdded)] := RgbColor(80, 80, 80);
  Syn[Ord(tkRemoved)] := RgbColor(90, 90, 90);
  V := Default(TScrollbackViewLine);
  V.Text := AText;
  V.Tokens := AToks;
  SetLength(V.SelRuns, System.Length(ARuns));
  for I := 0 to High(ARuns) do
    V.SelRuns[I] := ARuns[I];
  Cols := nil;
  RenderRow(B, 0, V, ABase, Syn, Cols);
  LEnd := Cols[System.Length(AText)];
  WriteLn('scene: ', ALabel);
  WriteLn('  text="', VisBytes(AText), '" hex=', HexBytes(AText),
    ' len=', IStr(System.Length(AText)), ' endCol=', IStr(LEnd));
  WriteLn('  colmap per byte:');
  for I := 0 to System.Length(AText) do
    WriteLn('    col[', IStr(I), ']=', IStr(Cols[I]));
  WriteLn('  RowDisplayCol per byte:');
  for I := 0 to System.Length(AText) do
    WriteLn('    disp[', IStr(I), ']=', IStr(RowDisplayCol(AText, I)));
  WriteLn('  cells:');
  for X := 0 to BW - 1 do
  begin
    LCell := B.CellAt(X, 0);
    if LCell = nil then
      Continue;
    WriteLn('    x=', IStr(X), ' glyph="', VisBytes(CellGlyphAsString(LCell^)),
      '" hex=', HexBytes(CellGlyphAsString(LCell^)),
      ' w=', IStr(LCell^.Width), ' skip=', BoolToStrShort(LCell^.Skip),
      ' fg=', ColorStr(LCell^.Fg), ' bg=', ColorStr(LCell^.Bg));
  end;
  B.Free;
end;

procedure TokenizerEvidence;
var
  LKeycap, LZwj, LAcute: AnsiString;
begin
  WriteLn('=== A. 真实 tokenizer 边界 vs 字素边界 ===');
  LKeycap := '1' + #$EF#$B8#$8F + #$E2#$83#$A3;      { 1 + VS16 + U+20E3 }
  LZwj := 'a' + #$E2#$80#$8D + #$F0#$9F#$91#$A8;     { a + ZWJ + U+1F468 }
  LAcute := 'e' + #$CC#$81;                          { e + U+0301 }

  WriteLn('-- CJK 源行（lgShell）');
  DumpGraphemes('echo 中文');
  DumpTokens('echo 中文', lgShell);
  WriteLn('-- 组合符（e + U+0301）');
  DumpGraphemes(LAcute);
  DumpTokens(LAcute, lgShell);
  DumpTokens('echo ' + LAcute, lgShell);
  WriteLn('-- keycap（1 + VS16 + U+20E3）');
  DumpGraphemes(LKeycap);
  DumpTokens(LKeycap, lgShell);
  DumpTokens('echo ' + LKeycap, lgShell);
  WriteLn('-- ZWJ（a + ZWJ + 男人 emoji）');
  DumpGraphemes(LZwj);
  DumpTokens(LZwj, lgShell);
  DumpTokens('echo ' + LZwj, lgShell);
  WriteLn('-- CJK 字符串字面量（lgPascal）');
  DumpTokens('''中''', lgPascal);
end;

procedure RenderEvidence;
var
  LKeycap, LZwj, LAcute, LAcuteY: AnsiString;
  Tk: TTuiTokenArray;
  Runs: array of TScrollbackSelRun;
begin
  WriteLn;
  WriteLn('=== B. 手工 token 数组 + 真实 RenderRow（逐列逐字节） ===');
  WriteLn;

  { B1: 半个 CJK 字（边界落在 3 字节字内部） }
  SetLength(Tk, 2);
  Tk[0] := Tok(0, 1, tkKeyword);
  Tk[1] := Tok(1, 2, tkString);
  RenderScene('B1 半个 CJK（''中'' tokens [0,1)kw [1,3)str）', '中', Tk, nil);

  { B2: 基字 + 组合符（宽度 0 续段） }
  LAcute := 'e' + #$CC#$81;
  SetLength(Tk, 2);
  Tk[0] := Tok(0, 1, tkKeyword);
  Tk[1] := Tok(1, 2, tkText);
  RenderScene('B2 组合符（''e''+U+0301 tokens [0,1)kw [1,3)txt）', LAcute, Tk, nil);

  { B3: keycap 序列（真实 tokenizer 产出：number 1 字节 + text 续段） }
  LKeycap := '1' + #$EF#$B8#$8F + #$E2#$83#$A3;
  Tk := TokenizeLine(LKeycap, lgShell);
  RenderScene('B3 keycap（真实 tokenizer 输出直驱）', LKeycap, Tk, nil);

  { B4: ZWJ 序列（真实 tokenizer 产出：word a + text 续段） }
  LZwj := 'a' + #$E2#$80#$8D + #$F0#$9F#$91#$A8;
  Tk := TokenizeLine(LZwj, lgShell);
  RenderScene('B4 ZWJ（真实 tokenizer 输出直驱）', LZwj, Tk, nil);

  { B5: CJK 选区 run 投影（列 2..6 = 中文，字素对齐） }
  SetLength(Runs, 1);
  Runs[0].ColFrom := 2;
  Runs[0].ColTo := 6;
  RenderScene('B5 选区 run [2,6) over ''ab中文cd''', 'ab中文cd', nil, Runs);

  { B6: 行尾宽字（2 列）：无 token 基线 + 光标列 }
  RenderScene('B6 行尾宽字 ''中''（无 token）', '中', nil, nil);

  { B7: 行尾零宽续段（组合符） }
  RenderScene('B7 行尾组合符 ''x''+U+0301（无 token）', 'x' + #$CC#$81, nil, nil);

  { B8: 组合符接后续 ASCII（token 切点 + 吸附后归属） }
  LAcuteY := 'x' + #$CC#$81 + 'y';
  SetLength(Tk, 3);
  Tk[0] := Tok(0, 1, tkKeyword);
  Tk[1] := Tok(1, 2, tkString);
  Tk[2] := Tok(3, 1, tkNumber);
  RenderScene('B8 ''x''+U+0301+''y'' tokens [0,1)kw [1,3)str [3,4)num',
    LAcuteY, Tk, nil);
end;

procedure SelectionEvidence;
var
  LKeycap, LZwj, LAcute: AnsiString;
begin
  WriteLn;
  WriteLn('=== C. 选择侧列换算（shipped byte/col 三件） ===');
  LAcute := 'e' + #$CC#$81;
  LKeycap := '1' + #$EF#$B8#$8F + #$E2#$83#$A3;
  LZwj := 'a' + #$E2#$80#$8D + #$F0#$9F#$91#$A8;
  WriteLn('-- ''中'': BytePosForCol/ColForBytePos/BytePosAfterCol');
  DumpColFns('中');
  WriteLn('-- ''e''+U+0301');
  DumpColFns(LAcute);
  WriteLn('-- keycap');
  DumpColFns(LKeycap);
  WriteLn('-- ZWJ');
  DumpColFns(LZwj);
end;

begin
  WriteLn('=== E3-T3 F29 Unicode 边界取证探针 ===');
  TokenizerEvidence;
  RenderEvidence;
  SelectionEvidence;
  WriteLn;
  WriteLn('DONE');
end.
