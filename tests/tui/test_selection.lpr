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

  if not T.Run then
    Halt(1);
end.
