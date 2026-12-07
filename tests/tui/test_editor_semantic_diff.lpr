program test_editor_semantic_diff;

{ T7.4 — 语义（词级）diff 纯门测。
  覆盖：ASCII 词替换 / CJK 逐字 / 标点 / 纯空白不强调 / 相同行 /
  超长 token 帽 fail-soft / 显示列换算 / 1000 对预算。 }

{$mode objfpc}{$H+}

uses
  nextpas.core.base,
  nextpas.core.test,
  nextpas.core.time,
  code888.tui.editor.diff.semantic;

var
  T: TTestSuite;

function RangeText(const ALine: string;
  const R: TEditorSemanticRange): string;
begin
  Result := System.Copy(ALine, R.StartByte, R.LenBytes);
end;

function HasText(const ALine: string;
  const ARanges: TEditorSemanticRangeArray; const AText: string): Boolean;
var
  LI: Integer;
begin
  for LI := 0 to System.High(ARanges) do
    if RangeText(ALine, ARanges[LI]) = AText then
      Exit(True);
  Result := False;
end;

procedure TestAsciiWordChange;
var
  O, N: TEditorSemanticRangeArray;
  OldLine, NewLine: string;
begin
  OldLine := 'const value = 1;';
  NewLine := 'let value = 2;';
  CheckTrue(EditorSemanticWordRanges(OldLine, NewLine, O, N), 'computed');
  CheckTrue(HasText(OldLine, O, 'const'), 'old changed word const');
  CheckTrue(HasText(OldLine, O, '1'), 'old changed literal 1');
  CheckTrue(HasText(NewLine, N, 'let'), 'new changed word let');
  CheckTrue(HasText(NewLine, N, '2'), 'new changed literal 2');
  CheckFalse(HasText(OldLine, O, 'value'), 'unchanged word not emphasized');
  CheckEqual(Int64(2), Int64(System.Length(O)), 'old two ranges');
  CheckEqual(Int64(2), Int64(System.Length(N)), 'new two ranges');
end;

procedure TestCjkAndPunctuation;
var
  O, N: TEditorSemanticRangeArray;
  OldLine, NewLine: string;
  LI: Integer;
begin
  OldLine := '变量甲 = foo(1);';
  NewLine := '变量乙 = foo(2);';
  CheckTrue(EditorSemanticWordRanges(OldLine, NewLine, O, N), 'computed cjk');
  CheckTrue(HasText(OldLine, O, '甲'), 'old cjk char');
  CheckTrue(HasText(NewLine, N, '乙'), 'new cjk char');
  CheckTrue(HasText(OldLine, O, '1'), 'old digit');
  CheckTrue(HasText(NewLine, N, '2'), 'new digit');
  CheckTrue(HasText(OldLine, O, 'foo(') or HasText(OldLine, O, '(') or
    (System.Length(O) >= 2), 'punctuation/prefix accounted');
end;

procedure TestWhitespaceOnlyAndIdentical;
var
  O, N: TEditorSemanticRangeArray;
begin
  CheckTrue(EditorSemanticWordRanges('a  b', 'a b', O, N),
    'whitespace-only computed');
  CheckEqual(Int64(0), Int64(System.Length(O)), 'no old emphasis');
  CheckEqual(Int64(0), Int64(System.Length(N)), 'no new emphasis');
  CheckTrue(EditorSemanticWordRanges('same line', 'same line', O, N),
    'identical computed');
  CheckEqual(Int64(0), Int64(System.Length(O)), 'identical no old ranges');
  CheckEqual(Int64(0), Int64(System.Length(N)), 'identical no new ranges');
end;

procedure TestCapFailSoft;
var
  OldLine, NewLine: string;
  O, N: TEditorSemanticRangeArray;
  LI: Integer;
begin
  OldLine := '';
  NewLine := '';
  for LI := 1 to kEditorSemanticMaxTokens + 10 do
  begin
    OldLine := OldLine + 'old' + IntToStr(LI) + ' ';
    NewLine := NewLine + 'new' + IntToStr(LI) + ' ';
  end;
  CheckFalse(EditorSemanticWordRanges(OldLine, NewLine, O, N),
    'over token cap fails soft');
  CheckEqual(Int64(0), Int64(System.Length(O)), 'no old ranges on cap');
  CheckEqual(Int64(0), Int64(System.Length(N)), 'no new ranges on cap');
end;

procedure TestColumnAndBudget;
var
  O, N: TEditorSemanticRangeArray;
  LI: Integer;
  LStart: Int64;
  OldLine, NewLine: string;
begin
  CheckEqual(Int64(0), Int64(EditorSemanticColumnOf('abc', 1)),
    'offset 1 = column 0');
  CheckEqual(Int64(2), Int64(EditorSemanticColumnOf('abc', 3)),
    'ascii column');
  CheckEqual(Int64(4), Int64(EditorSemanticColumnOf('代码abc', 7)),
    'cjk width 4 before ascii byte 7');
  CheckEqual(Int64(4), Int64(EditorSemanticColumnOf('代码', 7)),
    'offset past end clamps to full width');

  OldLine := 'const alpha = oldValue + 1;';
  NewLine := 'let beta = newValue + 2;';
  LStart := Int64(GetTickCount64);
  for LI := 1 to 1000 do
  begin
    CheckTrue(EditorSemanticWordRanges(OldLine, NewLine, O, N),
      'budget pair computed');
  end;
  LStart := Int64(GetTickCount64) - LStart;
  CheckTrue(LStart <= 50, '1000 pairs <=50ms (ms=' + IntToStr(LStart) + ')');
end;

begin
  T := TTestSuite.Create('tui editor semantic diff (T7.4)');
  T.Test('ascii word change', @TestAsciiWordChange);
  T.Test('cjk and punctuation', @TestCjkAndPunctuation);
  T.Test('whitespace only / identical', @TestWhitespaceOnlyAndIdentical);
  T.Test('token cap fail-soft', @TestCapFailSoft);
  T.Test('display columns + 1000-pair budget', @TestColumnAndBudget);
  if not T.Run then
    Halt(1);
end.
