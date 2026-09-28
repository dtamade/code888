program test_selection;

{**
 * M13 S13 — 选择状态机门测：坐标纯函数 + 跨行文本 + 双击选词/三击选行 +
 * 列→字节逆映射（宽字符）+ 模式字段。
 *}

{$I nextpas.core.settings.inc}

uses
  nextpas.core.test,
  nextpas.core.tui.base,
  code888.tui.selection;

var
  T: TTestSuite;

procedure TestBeginExtendClear;
var
  S: TTextSelection;
begin
  S := Default(TTextSelection);
  CheckFalse(S.Active, 'default inactive');
  SelBegin(S, PositionMake(3, 0));
  CheckTrue(S.Active, 'begin activates');
  CheckTrue(PositionEquals(S.Anchor, PositionMake(3, 0)), 'anchor set');
  SelExtend(S, PositionMake(10, 2));
  CheckTrue(PositionEquals(S.Head, PositionMake(10, 2)), 'head set');
  SelClear(S);
  CheckFalse(S.Active, 'clear deactivates');
  { 反向扩展后归一化 }
  SelBegin(S, PositionMake(10, 2));
  SelExtend(S, PositionMake(3, 0));
  S := SelNormalize(S);
  CheckTrue(PositionEquals(S.Anchor, PositionMake(3, 0)), 'normalize anchor');
  CheckTrue(PositionEquals(S.Head, PositionMake(10, 2)), 'normalize head');
end;

procedure TestSelText;
var
  S: TTextSelection;
  Lines: array of string;
begin
  SetLength(Lines, 3);
  Lines[0] := 'hello world';
  Lines[1] := 'second line';
  Lines[2] := 'third';
  S := Default(TTextSelection);
  S.Mode := smWordSelect;
  { 单行内选 hello }
  SelBegin(S, PositionMake(0, 0));
  SelExtend(S, PositionMake(4, 0));
  CheckEqual('hello', SelText(Lines, S), 'single line slice');
  { 跨行：行间换行（Head 列含端点 → 'secon'+'d'） }
  SelBegin(S, PositionMake(6, 0));
  SelExtend(S, PositionMake(5, 1));
  CheckEqual('world'#10'second', SelText(Lines, S), 'cross line with newline');
  { 反向选区（归一化） }
  SelBegin(S, PositionMake(5, 1));
  SelExtend(S, PositionMake(6, 0));
  CheckEqual('world'#10'second', SelText(Lines, S), 'reverse selection');
  { 空选区 }
  S.Active := False;
  CheckEqual('', SelText(Lines, S), 'inactive -> empty');
  { 刀 49：相对行数组契约——ALines[0] 对应 Anchor.Y 行（非 0 基选区）。
    回归门：实现曾以绝对逻辑行号索引相对数组，选区首行 ≠ 0 时导出空。 }
  SetLength(Lines, 1);
  Lines[0] := 'fake-reply';
  SelBegin(S, PositionMake(0, 2));
  SelExtend(S, PositionMake(9, 2));
  CheckEqual('fake-reply', SelText(Lines, S), 'non-zero base single line');
  SetLength(Lines, 2);
  Lines[0] := 'row A';
  Lines[1] := 'row B';
  SelBegin(S, PositionMake(1, 7));
  SelExtend(S, PositionMake(2, 8));
  CheckEqual('ow A'#10'row', SelText(Lines, S), 'non-zero base cross line');
  { 非 0 基反向（归一化后仍按 Anchor 基准） }
  SelBegin(S, PositionMake(2, 8));
  SelExtend(S, PositionMake(1, 7));
  CheckEqual('ow A'#10'row', SelText(Lines, S), 'non-zero base reverse');
end;

procedure TestWordBoundary;
var
  AStart, ALen: Integer;
begin
  { ASCII 词：中列取词扩展全词 }
  SelWord('foo bar baz', 4, AStart, ALen);
  CheckEqual(4, AStart, 'bar start');
  CheckEqual(3, ALen, 'bar len');
  { 词首/词尾点击取同词 }
  SelWord('foo bar baz', 0, AStart, ALen);
  CheckEqual(0, AStart, 'foo start 0');
  CheckEqual(3, ALen, 'foo len');
  { 空格点击 → 空词 }
  SelWord('foo bar', 3, AStart, ALen);
  CheckEqual(0, ALen, 'space no word');
  { CJK 逐字符：列 2 = '中'，与 ASCII 词不同类，只选中 '中' }
  SelWord('ab中文cd', 2, AStart, ALen);
  CheckEqual(2, AStart, 'cjk start');
  CheckEqual(3, ALen, 'cjk single char (3 utf8 bytes)');
  { 列 4 = '文' → 独立选中 }
  SelWord('ab中文cd', 4, AStart, ALen);
  CheckEqual(5, AStart, 'second cjk start');
  CheckEqual(3, ALen, 'second cjk len');
  { 空行 }
  SelWord('', 0, AStart, ALen);
  CheckEqual(0, ALen, 'empty line');
end;

procedure TestSelLine;
var
  AStart, ALen: Integer;
begin
  SelLine('whole line', AStart, ALen);
  CheckEqual(0, AStart, 'line start 0');
  CheckEqual(10, ALen, 'line len');
end;

procedure TestBytePosForCol;
begin
  { ASCII：列 = 字节 }
  CheckEqual(3, BytePosForCol('hello', 3), 'ascii col3');
  { 宽字符：'ab中文cd' 列 2 → 字节 2（中占 2 列） }
  CheckEqual(2, BytePosForCol('ab中文cd', 2), 'col2 = byte2 (cjk 2 cols)');
  { 列 4 = '中' 结束 → 字节 5 }
  CheckEqual(5, BytePosForCol('ab中文cd', 4), 'col4 = byte5');
  { 列 6 = 'c' 位置 → 字节 8（'中''文' 各占 2 列 3 字节） }
  CheckEqual(8, BytePosForCol('ab中文cd', 6), 'col6 = byte8 (c after cjk)');
  { 超界 → 行尾 }
  CheckEqual(10, BytePosForCol('ab中文cd', 99), 'overflow -> tail');
  { 空串 }
  CheckEqual(0, BytePosForCol('', 3), 'empty');
end;

{ t13k：字节↔列双向换算。基准串 'ab中文cd'——
  字节：a0 b1 中2,3,4 文5,6,7 c8 d9（长 10）
  列：  a0 b1 中2,3   文4,5   c6 d7（宽 8） }
procedure TestByteColRoundTrip;
begin
  { ASCII：字节 = 列，两向同值 }
  CheckEqual(3, ColForBytePos('hello', 3), 'ascii byte3 = col3');
  CheckEqual(5, ColForBytePos('hello', 5), 'ascii byte5 = col5 (end)');
  CheckEqual(0, ColForBytePos('hello', 0), 'ascii byte0 = col0');
  { 宽字符：字节 2/3/4 都落在 '中'（列 2..3）上 —— 字节 2 是它的**首**列，
    字节 3/4 在字符内部 → 一律向下取整到首列 2（半个字符没有列号可言） }
  CheckEqual(2, ColForBytePos('ab中文cd', 2), 'cjk char start = its first col');
  CheckEqual(2, ColForBytePos('ab中文cd', 3), 'mid-cjk floors (no half column)');
  CheckEqual(2, ColForBytePos('ab中文cd', 4), 'mid-cjk floors again');
  { '文' 占列 4..5、字节 5..7 }
  CheckEqual(4, ColForBytePos('ab中文cd', 5), 'second cjk first col = 4');
  CheckEqual(4, ColForBytePos('ab中文cd', 7), 'mid second cjk floors');
  { 'c' 占列 6、字节 8 }
  CheckEqual(6, ColForBytePos('ab中文cd', 8), 'ascii after cjk = 6');
  { 行尾 / 越界 → 整行显示宽 8（不是字节长 10） }
  CheckEqual(8, ColForBytePos('ab中文cd', 10), 'end = display width 8');
  CheckEqual(8, ColForBytePos('ab中文cd', 99), 'overflow = display width');
  CheckEqual(0, ColForBytePos('ab中文cd', -1), 'negative -> 0');
  CheckEqual(0, ColForBytePos('', 5), 'empty -> 0');
  { 两向一致：每列的起始字节换算回来是该字形的首列（宽字形首列 ≤ 原列） }
  CheckEqual(2, ColForBytePos('ab中文cd', BytePosForCol('ab中文cd', 3)),
    'col3 round-trips to the owning char first col');
  CheckEqual(4, ColForBytePos('ab中文cd', BytePosForCol('ab中文cd', 4)),
    'col4 round-trips exact');end;

{ t13k：选区**尾端**切点——切点落在宽字符内部时向上取整到字符末尾。
  选区含它就要含全：半个 UTF-8 序列进剪贴板是坏数据。
  与 BytePosForCol 相反（那是起点，向下取整）。 }
procedure TestBytePosAfterCol;
begin
  CheckEqual(0, BytePosAfterCol('ab中文cd', 0), 'col0 -> 0');
  CheckEqual(1, BytePosAfterCol('ab中文cd', 1), 'after a');
  CheckEqual(2, BytePosAfterCol('ab中文cd', 2), 'after b (clean boundary)');
  { 列 3 落在 '中'（列 2..3）内部 → 向上取整到字节 5（'中' 之后） }
  CheckEqual(5, BytePosAfterCol('ab中文cd', 3), 'cut inside cjk rounds UP');
  { 列 4 = '中' 结束 = '文' 起点，干净边界 → 5，不多吞 }
  CheckEqual(5, BytePosAfterCol('ab中文cd', 4), 'clean boundary not over-consumed');
  CheckEqual(8, BytePosAfterCol('ab中文cd', 6), 'after cjk2 = 8');
  CheckEqual(9, BytePosAfterCol('ab中文cd', 7), 'after c');
  CheckEqual(10, BytePosAfterCol('ab中文cd', 8), 'after d = full length');
  CheckEqual(10, BytePosAfterCol('ab中文cd', 99), 'overflow = tail');
  { ASCII 侧与 BytePosForCol 同值（无宽字符可跨） }
  CheckEqual(3, BytePosAfterCol('hello', 3), 'ascii col3 = byte3');
  CheckEqual(5, BytePosAfterCol('hello', 99), 'ascii overflow = tail');
  CheckEqual(0, BytePosAfterCol('hello', 0), 'ascii col0 = 0');
  CheckEqual(0, BytePosAfterCol('', 3), 'empty -> 0');
end;

{ t13k：SelText 尾端。旧算法 `BytePosForCol(Head.X) - LStart + 1` 是
  「尾字节 +1 **字节**」——尾列落在一个 3 字节 CJK 上时只切到首字节，
  剪贴板里半个 UTF-8 序列。新的尾切点走 BytePosAfterCol(Head.X + 1)。 }
procedure TestSelTextWideEnd;
var
  S: TTextSelection;
  Lines: array of string;
begin
  SetLength(Lines, 1);
  Lines[0] := 'ab中文cd';
  S := Default(TTextSelection);
  S.Mode := smWordSelect;
  { 单选 '中'（列 2..3）——旧算法只切 1 字节（半个字符） }
  SelBegin(S, PositionMake(2, 0));
  SelExtend(S, PositionMake(3, 0));
  CheckEqual('中', SelText(Lines, S), 'single wide char, whole utf8');
  { 单选 '文'（列 4..5） }
  SelBegin(S, PositionMake(4, 0));
  SelExtend(S, PositionMake(5, 0));
  CheckEqual('文', SelText(Lines, S), 'second wide char');
  { 连选 '中文'（列 2..5） }
  SelBegin(S, PositionMake(2, 0));
  SelExtend(S, PositionMake(5, 0));
  CheckEqual('中文', SelText(Lines, S), 'two wide chars');
  { 尾部 ASCII 'cd'（列 6..7）——无宽字符，与旧算法同值 }
  SelBegin(S, PositionMake(6, 0));
  SelExtend(S, PositionMake(7, 0));
  CheckEqual('cd', SelText(Lines, S), 'ascii tail after cjk');
  { 整行（列 0..7）：旧算法 Length-1=9 是字节列，超出行尾 2 列 }
  SelBegin(S, PositionMake(0, 0));
  SelExtend(S, PositionMake(7, 0));
  CheckEqual('ab中文cd', SelText(Lines, S), 'whole wide line');
  { 跨宽字符边界的反选（归一化后同结果） }
  SelBegin(S, PositionMake(5, 0));
  SelExtend(S, PositionMake(4, 0));
  CheckEqual('文', SelText(Lines, S), 'reverse single wide char');
end;

procedure TestContains;
var
  S: TTextSelection;
begin
  S := Default(TTextSelection);
  SelBegin(S, PositionMake(2, 0));
  SelExtend(S, PositionMake(5, 2));
  CheckTrue(SelContains(S, PositionMake(3, 1)), 'inside');
  CheckTrue(SelContains(S, PositionMake(2, 0)), 'anchor edge');
  CheckTrue(SelContains(S, PositionMake(5, 2)), 'head edge');
  CheckFalse(SelContains(S, PositionMake(1, 0)), 'before anchor');
  CheckFalse(SelContains(S, PositionMake(6, 2)), 'after head');
  CheckFalse(SelContains(S, PositionMake(3, 3)), 'below');
end;

begin
  T := TTestSuite.Create('code888 tui selection (M13 S13)');
  T.Test('begin/extend/clear (M13 S13)', @TestBeginExtendClear);
  T.Test('sel text cross line (M13 S13)', @TestSelText);
  T.Test('word boundary (M13 S13)', @TestWordBoundary);
  T.Test('sel line (M13 S13)', @TestSelLine);
  T.Test('byte pos for col (M13 S13)', @TestBytePosForCol);
  T.Test('sel contains (M13 S13)', @TestContains);
  T.Test('byte/col round trip (t13k)', @TestByteColRoundTrip);
  T.Test('byte pos after col (t13k)', @TestBytePosAfterCol);
  T.Test('sel text wide end (t13k)', @TestSelTextWideEnd);

  if not T.Run then
    Halt(1);
end.
