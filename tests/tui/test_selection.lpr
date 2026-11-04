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
  { t13l：CJK 不再逐字符，与 ASCII 词**同类**、按连续段选。
    'ab中文cd' 全行无非分隔符 ⇒ 整行就是一个词（tmux 词分隔语义）。
    旧语义（逐字符）：列 2 → 字节[2,5)、列 4 → 字节[5,8)。 }
  SelWord('ab中文cd', 2, AStart, ALen);
  CheckEqual(0, AStart, 'cjk run starts at line start');
  CheckEqual(10, AStart + ALen, 'cjk run spans whole line (was one char)');
  { 点段中任意一列都得到同一段 }
  SelWord('ab中文cd', 4, AStart, ALen);
  CheckEqual(0, AStart, 'same run from a later cell');
  CheckEqual(10, AStart + ALen, 'same run end');
  { 空行 }
  SelWord('', 0, AStart, ALen);
  CheckEqual(0, ALen, 'empty line');
end;

{ t13l：连续宽字符合成一段。逐条对应 grok-build
  `word_boundaries_consecutive_wide_chars`（text_selection.rs:2473-2478）与
  `'a界b'` 连成一个词（:2464-2471）——本仓 SelWord 出字节，grok 出列。 }
procedure TestWordRunGrouping;
var
  AStart, ALen: Integer;
begin
  { 两个 CJK 同类 ⇒ 合成一段；点第一个字与点第二个字结果相同 }
  SelWord('界世', 0, AStart, ALen);
  CheckEqual(0, AStart, 'wide run start');
  CheckEqual(6, ALen, 'two wide chars = 6 bytes');
  SelWord('界世', 2, AStart, ALen);
  CheckEqual(0, AStart, 'second wide char yields the same run');
  CheckEqual(6, ALen, 'same run len');
  { CJK 与相邻 ASCII 连成一个词（无分隔符即同段） }
  SelWord('a界b', 1, AStart, ALen);
  CheckEqual(0, AStart, 'cjk merges with ascii neighbours');
  CheckEqual(5, ALen, 'a+界+b = 5 bytes');
  { 分隔符断段：'中文, 英文' 点第一个字只到 ',' 前 }
  SelWord('中文, 英文', 0, AStart, ALen);
  CheckEqual(0, AStart, 'comma stops the run');
  CheckEqual(6, ALen, 'run ends before the comma');
  { 标点点击 → 空词（沿旧语义）。'中文, 英文' 的列：中文 0..3 ,4 ␣5 英文 6..9
    ——逗号在**列 4**，不是列 6（列 6 是「英」的字首，会选出「英文」）。 }
  SelWord('中文, 英文', 4, AStart, ALen);
  CheckEqual(0, ALen, 'punctuation click yields no word');
  { 空白点击 → 空词（'中文 英文' 的空格在列 4） }
  SelWord('中文 英文', 4, AStart, ALen);
  CheckEqual(0, ALen, 'space click yields no word');
  { 点段后另一个段：'中文, 英文' 列 6 = 「英」字首 ⇒ 选出「英文」6 字节 }
  SelWord('中文, 英文', 6, AStart, ALen);
  CheckEqual(8, AStart, 'second segment start (after ", ")');
  CheckEqual(6, ALen, 'second segment = 2 wide chars');
  { 越界列 → 空词。列 99 的切点字节（= 行字节长 2）落在**最后一个字形起点
    之后**，命中不了任何字形。旧码同样返回空词（CharKind 越界 → 0），grok-build
    的 `grapheme_cells_at` 对越界列也返回 `None`（text_selection.rs:366-372），
    三者一致——真实双击点不到这种列，不做吸附。 }
  SelWord('ab', 99, AStart, ALen);
  CheckEqual(0, ALen, 'out-of-range col yields no word');
  { 行内最后一个字形（列 1 = 'b'）仍能正常取词 }
  SelWord('ab', 1, AStart, ALen);
  CheckEqual(0, AStart, 'last char start');
  CheckEqual(2, ALen, 'last char yields whole word');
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
  { P/Len 面（E3-T6 水平滚动左缘零拷贝）：与字符串面同值单源。 }
  CheckEqual(5, BytePosAfterColP(PAnsiChar('ab中文cd'), 10, 3),
    'P face: cut inside cjk rounds UP');
  CheckEqual(5, BytePosAfterColP(PAnsiChar('ab中文cd'), 10, 4),
    'P face: clean boundary = glyph start');
  CheckEqual(10, BytePosAfterColP(PAnsiChar('ab中文cd'), 10, 99),
    'P face: overflow = tail');
  CheckEqual(0, BytePosAfterColP(nil, 10, 3), 'P face: nil -> 0');
  CheckEqual(0, BytePosAfterColP(PAnsiChar('ab'), 2, 0), 'P face: col0 -> 0');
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

{ R27/T2.7：显示宽度步进单源（tab 到下一停位，默认 4 列）。
  'a'#9'b' 布局：a=字节0/列0；tab=字节1/列1..4（宽 3）；b=字节2/列4。 }
procedure TestRowDisplayStepTab;
var
  B, W: Integer;
begin
  CheckTrue(RowDisplayStep(PAnsiChar('a'#9'b'), 3, 0, 0, B, W), 'step a ok');
  CheckEqual(1, B, 'a = 1 byte');
  CheckEqual(1, W, 'a = 1 col');
  CheckTrue(RowDisplayStep(PAnsiChar('a'#9'b'), 3, 1, 1, B, W), 'step tab ok');
  CheckEqual(1, B, 'tab = 1 byte');
  CheckEqual(3, W, 'tab at col 1 -> next stop 4');
  CheckTrue(RowDisplayStep(PAnsiChar('a'#9'b'), 3, 2, 4, B, W), 'step b ok');
  CheckEqual(1, B, 'b = 1 byte');
  CheckEqual(1, W, 'b = 1 col');
  CheckFalse(RowDisplayStep(PAnsiChar('a'#9'b'), 3, 3, 5, B, W),
    'past end -> False');
  CheckFalse(RowDisplayStep(PAnsiChar('a'#9'b'), 3, -1, 0, B, W),
    'negative -> False');
  { tab 停位：0→4、1→3、3→1、4→4、5→3（默认宽 4）。 }
  CheckTrue(RowDisplayStep(PAnsiChar(#9), 1, 0, 0, B, W), 'stop at 0 step');
  CheckEqual(4, W, 'tab col 0 -> 4');
  CheckTrue(RowDisplayStep(PAnsiChar(#9), 1, 0, 1, B, W), 'stop at 1 step');
  CheckEqual(3, W, 'tab col 1 -> 3');
  CheckTrue(RowDisplayStep(PAnsiChar(#9), 1, 0, 3, B, W), 'stop at 3 step');
  CheckEqual(1, W, 'tab col 3 -> 1');
  CheckTrue(RowDisplayStep(PAnsiChar(#9), 1, 0, 4, B, W), 'stop at 4 step');
  CheckEqual(4, W, 'tab col 4 -> 4');
  CheckTrue(RowDisplayStep(PAnsiChar(#9), 1, 0, 5, B, W), 'stop at 5 step');
  CheckEqual(3, W, 'tab col 5 -> 3');
  { 非 tab 仍走 core 字素宽度模型：'中' = 3 字节 2 列 }
  CheckTrue(RowDisplayStep(PAnsiChar('中'), 3, 0, 0, B, W), 'wide step ok');
  CheckEqual(3, B, 'wide = 3 bytes');
  CheckEqual(2, W, 'wide = 2 cols');
  { RowDisplayCol 按步进累加（= render.row 列映射同口径） }
  CheckEqual(0, RowDisplayCol('a'#9'b', 0), 'col @byte0');
  CheckEqual(1, RowDisplayCol('a'#9'b', 1), 'col @tab start');
  CheckEqual(4, RowDisplayCol('a'#9'b', 2), 'col @b = 4');
  CheckEqual(5, RowDisplayCol('a'#9'b', 3), 'col @end = 5');
  CheckEqual(5, RowDisplayCol('a'#9'b', 99), 'overflow clamps to end');
end;

{ T2.7：窗口化宽度探测与段内列投影（长行装饰不再从行首重扫）。 }
procedure TestRowDisplayWindow;
var
  LWidth: Integer;
  LText: AnsiString;
begin
  LText := StringOfChar('a', 100);
  CheckFalse(RowDisplayWidthBounded(PAnsiChar(LText), 100, 0, 5, LWidth),
    'bounded stops at limit');
  CheckEqual(5, LWidth, 'bounded width at stop');
  CheckTrue(RowDisplayWidthBounded(PAnsiChar(LText), 100, 0, 200, LWidth),
    'bounded scans to end below limit');
  CheckEqual(100, LWidth, 'bounded end width');
  CheckTrue(RowDisplayWidthBounded(nil, 0, 7, 1, LWidth),
    'nil line complete');
  CheckEqual(7, LWidth, 'nil line keeps start col');

  { 段 [10, 40) 起点列 10；段内字节 15/40/溢出均按段夹紧。 }
  CheckEqual(15, RowDisplayColInSpanP(PAnsiChar(LText), 100, 10, 40, 10, 15),
    'span col inside');
  CheckEqual(40, RowDisplayColInSpanP(PAnsiChar(LText), 100, 10, 40, 10, 99),
    'span col clamps to end');
  CheckEqual(10, RowDisplayColInSpanP(PAnsiChar(LText), 100, 10, 40, 10, 0),
    'span col clamps to start');
  { tab 停位仍按绝对列传播：段起点列 1，tab 占 1..3 到停位 4。 }
  LText := 'a'#9'b';
  CheckEqual(4, RowDisplayColInSpanP(PAnsiChar(LText), 3, 1, 3, 1, 2),
    'span tab uses absolute stop');
  CheckEqual(5, RowDisplayColInSpanP(PAnsiChar(LText), 3, 1, 3, 1, 3),
    'span tab end col');
end;

{ R27：tab 行字节↔列三件换算与渲染同口径。
  'a'#9'bcd'：a=字节0/列0；tab=字节1/列1..3 → 停位4；bcd=字节2..4/列4..6。 }
procedure TestTabByteColMapping;
var
  S: TTextSelection;
  Lines: array of string;
  LTab: AnsiString;
begin
  { T2.7 tab 停位：'a'(col0) + tab(col1，宽 3 → 停在 col4) + 'b'(col4)。
    起点：列落 tab 内部 → 向下取整到 tab 首字节（半单位不当起点）。 }
  CheckEqual(1, BytePosForCol('a'#9'bcd', 2), 'col2 inside tab -> tab byte');
  CheckEqual(1, BytePosForCol('a'#9'bcd', 3), 'col3 inside tab -> tab byte');
  CheckEqual(2, BytePosForCol('a'#9'bcd', 4), 'col4 clean stop -> b');
  CheckEqual(3, BytePosForCol('a'#9'bcd', 5), 'col5 -> c');
  CheckEqual(5, BytePosForCol('a'#9'bcd', 9), 'overflow -> tail');
  { 逆映射 }
  CheckEqual(1, ColForBytePos('a'#9'b', 1), 'tab start col = 1');
  CheckEqual(4, ColForBytePos('a'#9'b', 2), 'b col = 4');
  CheckEqual(5, ColForBytePos('a'#9'b', 3), 'end col = 5');
  { 尾端：列落 tab 内部 → 向上取整到 tab 之后（整单位入选） }
  CheckEqual(2, BytePosAfterCol('a'#9'b', 2), 'inside tab rounds up past tab');
  CheckEqual(2, BytePosAfterCol('a'#9'b', 3), 'inside tab late rounds up');
  CheckEqual(2, BytePosAfterCol('a'#9'b', 4), 'clean boundary at b');
  CheckEqual(3, BytePosAfterCol('a'#9'b', 5), 'after b');
  { 整 tab 选区导出原文 #9（选区按列算，剪贴板保原始字节） }
  SetLength(Lines, 1);
  Lines[0] := 'a'#9'bcd';
  S := Default(TTextSelection);
  S.Mode := smWordSelect;
  SelBegin(S, PositionMake(1, 0));
  SelExtend(S, PositionMake(3, 0));       { 列 1..3 = tab 的 3 格 }

  LTab := #9;
  CheckEqual(LTab, SelText(Lines, S), 'tab selection exports raw #9');
end;

{ E3-T3 F29（先测后判）：CJK/组合符/ZWJ 的列映射走真实 RowDisplayStep /
  RowDisplayCol 单源——宽字 2 列、宽 0 续段（组合符/VS16/ZWJ）不占列、
  字素内部字节一律取该字素**末**列（与 render.row 列映射同口径），
  游标停字节内部时不前移。 }
procedure TestGraphemeColMapE3;
var
  B, W: Integer;
  LAccent, LKeycap, LZwj: AnsiString;
begin
  { '中'：3 字节 2 列；字节 1/2 落字素内部 → 末列 2 }
  CheckTrue(RowDisplayStep(PAnsiChar('中'), 3, 0, 0, B, W), 'cjk step ok');
  CheckEqual(3, B, 'cjk = 3 bytes');
  CheckEqual(2, W, 'cjk = 2 cols');
  CheckEqual(0, RowDisplayCol('中', 0), 'cjk col @byte0');
  CheckEqual(2, RowDisplayCol('中', 1), 'cjk col @byte1 (inside -> end col)');
  CheckEqual(2, RowDisplayCol('中', 2), 'cjk col @byte2 (inside -> end col)');
  CheckEqual(2, RowDisplayCol('中', 3), 'cjk col @end');
  CheckEqual(2, RowDisplayCol('中', 99), 'cjk overflow clamps to end col');
  { 'ab中文cd'：a0 b1 中2..4 文5..7 c8 d9 —— 列 2/4/6/8 }
  CheckEqual(2, RowDisplayCol('ab中文cd', 2), 'mix col @中');
  CheckEqual(4, RowDisplayCol('ab中文cd', 5), 'mix col @文');
  CheckEqual(6, RowDisplayCol('ab中文cd', 8), 'mix col @c');
  CheckEqual(8, RowDisplayCol('ab中文cd', 10), 'mix col @end');

  { 组合符续段（宽 0）：'e'+U+0301 成一簇 [3 字节 1 列]，续段不另占列 }
  LAccent := 'e' + #$CC#$81;
  CheckTrue(RowDisplayStep(PAnsiChar(LAccent), 3, 0, 0, B, W), 'accent step ok');
  CheckEqual(3, B, 'accent cluster = 3 bytes');
  CheckEqual(1, W, 'accent cluster = 1 col (combining width 0)');
  CheckEqual(1, RowDisplayCol(LAccent, 1), 'accent col @byte1 (inside)');
  CheckEqual(1, RowDisplayCol(LAccent, 3), 'accent col @end');

  { keycap：'1'+VS16+U+20E3 = 7 字节 2 列 }
  LKeycap := '1' + #$EF#$B8#$8F + #$E2#$83#$A3;
  CheckTrue(RowDisplayStep(PAnsiChar(LKeycap), 7, 0, 0, B, W), 'keycap step ok');
  CheckEqual(7, B, 'keycap = 7 bytes');
  CheckEqual(2, W, 'keycap = 2 cols (base width)');
  CheckEqual(2, RowDisplayCol(LKeycap, 1), 'keycap col @byte1 (inside)');

  { ZWJ：'a'+ZWJ 簇 1 列、emoji 簇 2 列，两段各自成字素 }
  LZwj := 'a' + #$E2#$80#$8D + #$F0#$9F#$91#$A8;
  CheckTrue(RowDisplayStep(PAnsiChar(LZwj), 8, 0, 0, B, W), 'zwj step @0 ok');
  CheckEqual(4, B, 'a+ZWJ cluster = 4 bytes');
  CheckEqual(1, W, 'a+ZWJ cluster = 1 col');
  CheckTrue(RowDisplayStep(PAnsiChar(LZwj), 8, 4, 0, B, W), 'zwj step @4 ok');
  CheckEqual(4, B, 'emoji = 4 bytes');
  CheckEqual(2, W, 'emoji = 2 cols');
  CheckEqual(1, RowDisplayCol(LZwj, 1), 'zwj col @byte1 (inside a+ZWJ)');
  CheckEqual(1, RowDisplayCol(LZwj, 4), 'zwj col @emoji start');
  CheckEqual(3, RowDisplayCol(LZwj, 8), 'zwj col @end');
end;

{ E3-T3 F29：字素三件换算（列→字节、字节→列、尾列向上取整）+ 选区
  导出——半个字素不许当边界：起点向下取整到字素首、尾端向上取整到
  字素末，剪贴板永不含半个 UTF-8 序列。 }
procedure TestGraphemeSelSpanE3;
var
  S: TTextSelection;
  Lines: array of string;
  LAccent, LKeycap, LZwj: AnsiString;
begin
  { '中'：列 1 落宽字内部 → 起点取字素首（字节 0）、尾端取字素末（字节 3） }
  CheckEqual(0, BytePosForCol('中', 1), 'cjk start floors to grapheme head');
  CheckEqual(3, BytePosAfterCol('中', 1), 'cjk tail rounds up to grapheme end');
  CheckEqual(0, ColForBytePos('中', 1), 'cjk byte1 -> head col (floor)');
  CheckEqual(2, ColForBytePos('中', 3), 'cjk byte3 -> end col');

  { 组合符：宽 1 簇只占列 0——列 1 已是簇后；整簇选中导出原文
    'e'+U+0301（选区列区间 [0,1) 覆盖该簇） }
  LAccent := 'e' + #$CC#$81;
  CheckEqual(3, BytePosForCol(LAccent, 1),
    'accent col1 -> after cluster (combining occupies no column)');
  CheckEqual(3, BytePosAfterCol(LAccent, 1), 'accent tail = cluster end');
  SetLength(Lines, 1);
  Lines[0] := LAccent;
  S := Default(TTextSelection);
  S.Mode := smWordSelect;
  SelBegin(S, PositionMake(0, 0));
  SelExtend(S, PositionMake(0, 0));
  CheckEqual(LAccent, SelText(Lines, S), 'accent selection exports whole cluster');

  { keycap：列 1 落宽 2 簇内部 → 起点字节 0、尾列 2 → 字节 7 }
  LKeycap := '1' + #$EF#$B8#$8F + #$E2#$83#$A3;
  CheckEqual(0, BytePosForCol(LKeycap, 1), 'keycap start floors to byte0');
  CheckEqual(7, BytePosAfterCol(LKeycap, 2), 'keycap tail = byte7');
  Lines[0] := LKeycap;
  SelBegin(S, PositionMake(0, 0));
  SelExtend(S, PositionMake(1, 0));
  CheckEqual(LKeycap, SelText(Lines, S), 'keycap selection exports whole keycap');

  { ZWJ：a+ZWJ 簇与 emoji 簇各自成选区单位，边界字素对齐 }
  LZwj := 'a' + #$E2#$80#$8D + #$F0#$9F#$91#$A8;
  CheckEqual(4, BytePosForCol(LZwj, 1), 'zwj col1 -> emoji grapheme head');
  CheckEqual(8, BytePosAfterCol(LZwj, 3), 'zwj col3 -> line end');
  Lines[0] := LZwj;
  SelBegin(S, PositionMake(0, 0));
  SelExtend(S, PositionMake(0, 0));
  CheckEqual('a' + #$E2#$80#$8D, SelText(Lines, S), 'a+ZWJ selection whole');
  SelBegin(S, PositionMake(1, 0));
  SelExtend(S, PositionMake(2, 0));
  CheckEqual(#$F0#$9F#$91#$A8, SelText(Lines, S), 'emoji selection whole');
end;

{ E4：运行时 tab 宽单源（默认 4；1..16 钳制；步进/列换算同读）。 }
procedure TestTabWidthRuntime;
var
  B, W: Integer;
begin
  try
    CheckEqual(4, TuiTabWidthGet, 'default tab width 4');
    TuiTabWidthSet(8);
    CheckEqual(8, TuiTabWidthGet, 'set tab width 8');
    CheckTrue(RowDisplayStep(PAnsiChar('a'#9'b'), 3, 1, 1, B, W),
      'runtime tab step ok');
    CheckEqual(1, B, 'runtime tab 1 byte');
    CheckEqual(7, W, 'runtime tab at col 1 -> stop 8');
    CheckEqual(8, RowDisplayCol('a'#9'b', 2), 'runtime tab col after tab');
    CheckEqual(2, BytePosAfterCol('a'#9'b', 2), 'runtime tab cut inside rounds to byte 2');
    TuiTabWidthSet(0);
    CheckEqual(1, TuiTabWidthGet, 'runtime tab clamp low');
    TuiTabWidthSet(99);
    CheckEqual(16, TuiTabWidthGet, 'runtime tab clamp high');
  finally
    TuiTabWidthSet(4);
  end;
end;

begin
  T := TTestSuite.Create('code888 tui selection (M13 S13)');
  T.Test('begin/extend/clear (M13 S13)', @TestBeginExtendClear);
  T.Test('sel text cross line (M13 S13)', @TestSelText);
  T.Test('word boundary (M13 S13)', @TestWordBoundary);
  T.Test('word run grouping (t13l)', @TestWordRunGrouping);
  T.Test('sel line (M13 S13)', @TestSelLine);
  T.Test('byte pos for col (M13 S13)', @TestBytePosForCol);
  T.Test('sel contains (M13 S13)', @TestContains);
  T.Test('byte/col round trip (t13k)', @TestByteColRoundTrip);
  T.Test('byte pos after col (t13k)', @TestBytePosAfterCol);
  T.Test('sel text wide end (t13k)', @TestSelTextWideEnd);
  T.Test('row display step tab (R27)', @TestRowDisplayStepTab);
  T.Test('row display window (T2.7)', @TestRowDisplayWindow);
  T.Test('runtime tab width (E4)', @TestTabWidthRuntime);
  T.Test('tab byte/col mapping (R27)', @TestTabByteColMapping);
  { E3-T3 F29：unicode 字素边界断言组（列映射 / 选区换算，先测后判） }
  T.Test('unicode 字素列映射 (E3-T3 F29)', @TestGraphemeColMapE3);
  T.Test('unicode 字素选取换算 (E3-T3 F29)', @TestGraphemeSelSpanE3);

  if not T.Run then
    Halt(1);
end.
