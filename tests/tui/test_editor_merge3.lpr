program test_editor_merge3;

{ T7.4 — 行级三方合并纯门测。
  覆盖：单侧改 / 双侧不重叠 / 双侧同改 / 双侧冲突标记 / 同点插入冲突 /
  相邻边界不冲突 / 删除对修改冲突 / CRLF 保真 / 1000 行预算。 }

{$mode objfpc}{$H+}

uses
  nextpas.core.base,
  nextpas.core.test,
  nextpas.core.time,
  code888.tui.editor.merge3;

var
  T: TTestSuite;

procedure CheckMerge(const ABase, ALocal, ARemote, AExpected: string;
  AConflicts: Integer; const AMsg: string);
var
  R: TEditorMerge3Result;
begin
  CheckTrue(EditorMerge3(ABase, ALocal, ARemote, R), AMsg + ': computed');
  CheckTrue(R.Ok, AMsg + ': ok');
  CheckEqual(Int64(AConflicts), Int64(R.Conflicts), AMsg + ': conflicts');
  CheckEqual(AExpected, R.MergedText, AMsg + ': merged text');
end;

procedure TestSingleAndDisjointSides;
begin
  CheckMerge('a'#10'b'#10'c'#10,
    'A'#10'b'#10'c'#10, 'a'#10'b'#10'c'#10,
    'A'#10'b'#10'c'#10, 0, 'local only');
  CheckMerge('a'#10'b'#10'c'#10,
    'a'#10'b'#10'c'#10, 'a'#10'b'#10'C'#10,
    'a'#10'b'#10'C'#10, 0, 'remote only');
  CheckMerge('a'#10'b'#10'c'#10,
    'A'#10'b'#10'c'#10, 'a'#10'b'#10'C'#10,
    'A'#10'b'#10'C'#10, 0, 'disjoint both sides');
end;

procedure TestSameChangeAndConflict;
begin
  CheckMerge('a'#10'b'#10'c'#10,
    'A'#10'b'#10'c'#10, 'A'#10'b'#10'c'#10,
    'A'#10'b'#10'c'#10, 0, 'identical change once');
  CheckMerge('a'#10'b'#10'c'#10,
    'L'#10'b'#10'c'#10, 'R'#10'b'#10'c'#10,
    '<<<<<<< local'#10'L'#10'======='#10'R'#10'>>>>>>> disk'#10'b'#10'c'#10,
    1, 'different same line conflict');
end;

procedure TestSamePointInsertConflict;
begin
  { 两侧在同一行前插入不同内容：必须冲突且不卡住。 }
  CheckMerge('a'#10'b'#10,
    'L'#10'a'#10'b'#10, 'R'#10'a'#10'b'#10,
    '<<<<<<< local'#10'L'#10'======='#10'R'#10'>>>>>>> disk'#10'a'#10'b'#10,
    1, 'same-point insert conflict');
end;

procedure TestAdjacentBoundaryAndDeleteModify;
begin
  { 本地改第 1 行，远端改第 2 行 → 相邻不冲突。 }
  CheckMerge('a'#10'b'#10'c'#10,
    'A'#10'b'#10'c'#10, 'a'#10'B'#10'c'#10,
    'A'#10'B'#10'c'#10, 0, 'adjacent changes');
  { 本地删第 2 行，远端改第 2 行 → 冲突。 }
  CheckMerge('a'#10'b'#10'c'#10,
    'a'#10'c'#10, 'a'#10'B'#10'c'#10,
    'a'#10'<<<<<<< local'#10'======='#10'B'#10'>>>>>>> disk'#10'c'#10,
    1, 'delete vs modify');
end;

procedure TestCrLfAndNoChange;
var
  R: TEditorMerge3Result;
begin
  CheckTrue(EditorMerge3('a'#13#10'b'#13#10, 'A'#13#10'b'#13#10,
    'a'#13#10'b'#13#10, R), 'crlf computed');
  CheckEqual(Int64(0), Int64(R.Conflicts), 'crlf no conflict');
  CheckEqual('A'#13#10'b'#13#10, R.MergedText, 'crlf preserved');
  CheckTrue(EditorMerge3('a'#10, 'a'#10, 'a'#10, R), 'no change computed');
  CheckEqual('a'#10, R.MergedText, 'no change identical');
end;

procedure TestThousandLineBudget;
var
  Base, Local, Remote: string;
  R: TEditorMerge3Result;
  LI, LStart: Int64;
begin
  Base := '';
  for LI := 1 to 1000 do
    Base := Base + 'line ' + IntToStr(LI) + #10;
  Local := Base;
  Remote := '';
  for LI := 1 to 1000 do
    if LI = 1 then
      Remote := Remote + 'LOCAL1'#10
    else
      Remote := Remote + 'line ' + IntToStr(LI) + #10;
  { 本地改第 1000 行，远端改第 1 行 → 无冲突。 }
  Local := '';
  for LI := 1 to 1000 do
    if LI = 1000 then
      Local := Local + 'LOCAL1000'#10
    else
      Local := Local + 'line ' + IntToStr(LI) + #10;
  LStart := Int64(GetTickCount64);
  CheckTrue(EditorMerge3(Base, Local, Remote, R), '1000-line merge computed');
  LStart := Int64(GetTickCount64) - LStart;
  CheckEqual(Int64(0), Int64(R.Conflicts), '1000-line no conflict');
  CheckTrue(Pos('LOCAL1', R.MergedText) > 0, 'remote line kept');
  CheckTrue(Pos('LOCAL1000', R.MergedText) > 0, 'local line kept');
  CheckTrue(LStart <= 50, '1000-line merge <=50ms (ms=' +
    IntToStr(LStart) + ')');
end;

begin
  T := TTestSuite.Create('tui editor merge3 (T7.4)');
  T.Test('single and disjoint sides', @TestSingleAndDisjointSides);
  T.Test('same change / conflict', @TestSameChangeAndConflict);
  T.Test('same-point insert conflict', @TestSamePointInsertConflict);
  T.Test('adjacent boundary + delete/modify', @TestAdjacentBoundaryAndDeleteModify);
  T.Test('crlf + no change', @TestCrLfAndNoChange);
  T.Test('1000-line budget', @TestThousandLineBudget);
  if not T.Run then
    Halt(1);
end.
