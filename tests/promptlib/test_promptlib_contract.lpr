{ promptlib 模块门测（契约结构面）：词库规格符合 prompt-library.md §3–§4、
  截断/隔离/阈值语义、中性候选无 TUI 类型。消费侧行为由 tests/tui/test_promptlib 覆盖。 }
program test_promptlib_contract;
{$mode objfpc}{$H+}
uses
  nextpas.core.test,
  code888.promptlib;

const
  EXPECT_GROUPS: array[0..7] of string = (
    'code', 'explain', 'refactor', 'debug',
    'test', 'doc', 'review', 'summarize');

{ 词库：24 条 = 8 意图 × 3 语言，且声明序即组序 }
procedure TestLibraryShape;
var
  L: TTuiPromptEntryArray;
  I, G: Integer;
begin
  L := TuiPromptLibrary;
  CheckEqual(Int64(24), Int64(System.Length(L)), 'library 24 entries');
  G := 0;
  for I := 0 to High(L) do
  begin
    if (I mod 3) = 0 then
    begin
      CheckEqual(EXPECT_GROUPS[G], L[I].Group, 'group order');
      Inc(G);
    end;
    CheckEqual(EXPECT_GROUPS[I div 3], L[I].Group, 'group stable in triple');
  end;
end;

{ 每组 en/zh 必配；每条 keywords 3–6 个；Text/Hint 非空 }
procedure TestEntrySpec;
var
  L: TTuiPromptEntryArray;
  I, G: Integer;
  LHasEn, LHasZh: Boolean;
begin
  L := TuiPromptLibrary;
  for G := 0 to 7 do
  begin
    LHasEn := False;
    LHasZh := False;
    for I := 0 to High(L) do
      if L[I].Group = EXPECT_GROUPS[G] then
      begin
        case L[I].Lang of
          plEn: LHasEn := True;
          plZh: LHasZh := True;
        end;
        CheckTrue((System.Length(L[I].Keywords) >= 3) and
          (System.Length(L[I].Keywords) <= 6), 'keywords 3-6 per entry');
        CheckTrue(L[I].Text <> '', 'text non-empty');
        CheckTrue(L[I].Hint <> '', 'hint non-empty');
      end;
    CheckTrue(LHasEn, 'en paired per group');
    CheckTrue(LHasZh, 'zh paired per group');
  end;
end;

{ 惰性缓存：两次调用同值（击键热路径不重建） }
procedure TestLibraryCached;
var
  A, B: TTuiPromptEntryArray;
begin
  A := TuiPromptLibrary;
  B := TuiPromptLibrary;
  CheckEqual(Int64(System.Length(A)), Int64(System.Length(B)), 'cache same size');
  CheckTrue((System.Length(A) > 0) and (A[0].Text = B[0].Text), 'cache same content');
end;

{ AMax 截断生效 }
procedure TestTruncation;
var
  R: TPromptCandidateArray;
begin
  R := TuiPromptCandidates('e', plEn, 1);
  CheckTrue(System.Length(R) = 0, 'en single char still gated');
  R := TuiPromptCandidates('co', plEn, 1);
  CheckTrue(System.Length(R) <= 1, 'AMax=1 truncates');
  R := TuiPromptCandidates('co', plEn, 8);
  CheckTrue(System.Length(R) >= 1, 'broad filter hits');
end;

{ 语言隔离：zh 结果只含 zh 条目文本 }
procedure TestLangIsolation;
var
  L: TTuiPromptEntryArray;
  R: TPromptCandidateArray;
  I, J: Integer;
  LFound: Boolean;
begin
  L := TuiPromptLibrary;
  R := TuiPromptCandidates('重', plZh, 8);
  CheckTrue(System.Length(R) >= 1, 'zh hits');
  for I := 0 to High(R) do
  begin
    LFound := False;
    for J := 0 to High(L) do
      if (L[J].Lang = plZh) and (L[J].Text = R[I].Text) then
        LFound := True;
    CheckTrue(LFound, 'hit text from zh entries only');
    CheckTrue(R[I].Detail <> '', 'candidate detail non-empty');
  end;
end;

{ 空过滤与畸形输入：早退 + 不崩 }
procedure TestRobust;
var
  R: TPromptCandidateArray;
begin
  R := TuiPromptCandidates('', plEn, 8);
  CheckTrue(System.Length(R) = 0, 'empty filter -> empty');
  CheckTrue(TuiPromptLangOf(#$FF + 'abc') = plEn, 'malformed tail -> en, no crash');
  CheckTrue(TuiPromptLangOf('123') = plEn, 'digits -> en');
end;

var
  T: TTestSuite;
begin
  T := TTestSuite.Create('code888 promptlib contract');
  T.Test('library shape', @TestLibraryShape);
  T.Test('library spec', @TestEntrySpec);
  T.Test('library cached', @TestLibraryCached);
  T.Test('truncation', @TestTruncation);
  T.Test('lang isolation', @TestLangIsolation);
  T.Test('robustness', @TestRobust);
  if not T.Run then Halt(1);
end.
