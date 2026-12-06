program test_editor_ai_patch;

{ T7.1 L1 — editor.ai.patch 纯模型门测（零 IO / 零 UI / 零 buffer）。
  覆盖：解析形状 / 全接受 / 全拒绝 / 逐 hunk 混合 / 冲突上下文 /
  BaseVersion 闸 / 空·畸形·多文件·无 hunk / CRLF 保真 / 单撤销步文本 /
  与 tui.review 状态机对接。失败即 Halt(1)。 }

{$mode objfpc}{$H+}

uses
  nextpas.core.base,
  nextpas.core.test,
  nextpas.core.time.base,
  nextpas.core.time,
  code888.tools.patch,
  code888.tui.review,
  code888.tui.editor.ai.context,
  code888.tui.editor.ai.patch;

const
  kBase = 'aaa'#10'bbb'#10'ccc'#10;
  { 两个 hunk：第 1 行 aaa→AAA，第 3 行 ccc→CCC }
  kTwoHunks =
    '--- a/w/a.pas'#10 +
    '+++ b/w/a.pas'#10 +
    '@@ -1,1 +1,1 @@'#10 +
    '-aaa'#10 +
    '+AAA'#10 +
    '@@ -3,1 +3,1 @@'#10 +
    '-ccc'#10 +
    '+CCC'#10;
  kOneHunk =
    '--- a/w/a.pas'#10 +
    '+++ b/w/a.pas'#10 +
    '@@ -1,1 +1,1 @@'#10 +
    '-aaa'#10 +
    '+AAA'#10;
  { 上下文与 kBase 不匹配（应为 bbb，写成 XXX）→ 应用 fail-soft }
  kConflict =
    '--- a/w/a.pas'#10 +
    '+++ b/w/a.pas'#10 +
    '@@ -1,3 +1,3 @@'#10 +
    ' aaa'#10 +
    '-XXX'#10 +
    '+YYY'#10 +
    ' ccc'#10;

procedure TestParseShape;
var
  P: TEditorAiProposal;
  Ok: Boolean;
  R: string;
begin
  Ok := EditorAiProposalParse(kTwoHunks, kBase, 7, P, R);
  CheckTrue(Ok, 'two-hunk patch parsed: ' + R);
  CheckEqual(2, P.Count, 'two hunks');
  CheckEqual(Int64(7), P.BaseVersion, 'base version kept');
  CheckEqual('w/a.pas', P.Path, 'target path from +++ header');
  CheckFalse(P.IsCreate, 'not create');
  CheckFalse(P.IsDelete, 'not delete');
  CheckEqual('aaa', P.BaseText[1] + P.BaseText[2] + P.BaseText[3],
    'base text snapshot');
  CheckEqual(1, P.Hunks[0].OldStart, 'hunk0 old start');
  CheckEqual(3, P.Hunks[1].OldStart, 'hunk1 old start');
  CheckTrue(Pos('@@', P.Hunks[0].Header) > 0, 'hunk0 header rebuilt');
  CheckEqual('-aaa', P.Hunks[0].Lines[0], 'hunk0 removal line');
  CheckEqual('+AAA', P.Hunks[0].Lines[1], 'hunk0 addition line');
end;

procedure TestAcceptAllAndNone;
var
  P: TEditorAiProposal;
  A: TEditorAiAcceptArray;
  S, R: string;
  N: Integer;
  Ch: Boolean;
begin
  CheckTrue(EditorAiProposalParse(kTwoHunks, kBase, 0, P, R), 'parse ok');
  A := EditorAiAcceptAll(P);
  CheckEqual(2, System.Length(A), 'accept-all length');
  CheckTrue(A[0] and A[1], 'accept-all all true');
  CheckTrue(EditorAiProposalApply(P, A, 0, S, N, Ch, R), 'apply all: ' + R);
  CheckEqual(2, N, 'two hunks applied');
  CheckTrue(Ch, 'changed');
  CheckEqual('AAA'#10'bbb'#10'CCC'#10, S, 'both hunks applied to text');

  A := EditorAiAcceptNone(P);
  CheckEqual(2, System.Length(A), 'accept-none length');
  CheckFalse(A[0] or A[1], 'accept-none all false');
  CheckTrue(EditorAiProposalApply(P, A, 0, S, N, Ch, R), 'apply none: ' + R);
  CheckEqual(0, N, 'zero applied');
  CheckFalse(Ch, 'no change on full reject');
  CheckEqual(kBase, S, 'full reject keeps original text');
end;

procedure TestMixedAndReviewIntegration;
var
  P: TEditorAiProposal;
  A: TEditorAiAcceptArray;
  S, R: string;
  N: Integer;
  Ch: Boolean;
  RS: TReviewState;
  Rows: TStringArray;
begin
  CheckTrue(EditorAiProposalParse(kTwoHunks, kBase, 5, P, R), 'parse ok');
  { 直接用 tui.review 状态机：默认全选 → toggle 第 2 个 hunk 拒掉 → 取 Accepted }
  RS := EmptyReviewState;
  ReviewOpen(RS, P.Hunks, True);
  CheckTrue(RS.Open, 'review state opened');
  CheckEqual(2, System.Length(RS.Accepted), 'review accepted flags length');
  ReviewKey(RS, rkDown);          { 光标到 hunk1 }
  ReviewKey(RS, rkToggle);        { 拒掉 hunk1 }
  CheckTrue(RS.Accepted[0] and (not RS.Accepted[1]),
    'review toggle leaves only hunk0 accepted');
  SetLength(A, 2);
  A[0] := RS.Accepted[0];
  A[1] := RS.Accepted[1];
  CheckTrue(EditorAiProposalApply(P, A, 5, S, N, Ch, R), 'apply mixed: ' + R);
  CheckEqual(1, N, 'one hunk applied');
  CheckEqual('AAA'#10'bbb'#10'ccc'#10, S, 'only first hunk changed');
  Rows := ReviewRenderRows(RS);
  CheckTrue(System.Length(Rows) > 0, 'review renders rows from our hunks');
end;

procedure TestVersionGate;
var
  P: TEditorAiProposal;
  A: TEditorAiAcceptArray;
  S, R: string;
  N: Integer;
  Ch: Boolean;
begin
  CheckTrue(EditorAiProposalParse(kOneHunk, kBase, 3, P, R), 'parse ok');
  A := EditorAiAcceptAll(P);
  CheckFalse(EditorAiProposalApply(P, A, 4, S, N, Ch, R),
    'stale version refused');
  CheckTrue(Pos('文档已变更', R) > 0, 'version reason given: ' + R);
  CheckEqual(kBase, S, 'stale version leaves original text');
  CheckEqual(0, N, 'stale version applies nothing');
end;

procedure TestFailSoft;
var
  P: TEditorAiProposal;
  A: TEditorAiAcceptArray;
  S, R, LMulti: string;
  N: Integer;
  Ch, LOk: Boolean;
begin
  { 空 patch }
  LOk := EditorAiProposalParse('', kBase, 0, P, R);
  CheckFalse(LOk, 'empty patch rejected');
  CheckTrue(R <> '', 'empty reason');
  { 畸形 patch }
  LOk := EditorAiProposalParse('not a patch', kBase, 0, P, R);
  CheckFalse(LOk, 'malformed rejected');
  CheckTrue(R <> '', 'malformed reason');
  { 无 hunk（只有文件头） }
  LOk := EditorAiProposalParse(
    '--- a/x'#10'+++ b/x'#10, kBase, 0, P, R);
  CheckFalse(LOk, 'header-only rejected');
  { 多文件：明确拒绝，不静默丢文件 }
  LMulti :=
    '--- a/x'#10'+++ b/x'#10'@@ -1,1 +1,1 @@'#10'-a'#10'+b'#10 +
    '--- a/y'#10'+++ b/y'#10'@@ -1,1 +1,1 @@'#10'-c'#10'+d'#10;
  LOk := EditorAiProposalParse(LMulti, kBase, 0, P, R);
  CheckFalse(LOk, 'multi-file refused');
  CheckTrue(Pos('多文件', R) > 0, 'multi-file reason: ' + R);
  { 上下文冲突：应用 fail-soft 且原文不动 }
  CheckTrue(EditorAiProposalParse(kConflict, kBase, 0, P, R),
    'conflict patch parses: ' + R);
  A := EditorAiAcceptAll(P);
  CheckFalse(EditorAiProposalApply(P, A, 0, S, N, Ch, R),
    'context mismatch refused');
  CheckTrue(R <> '', 'conflict reason given');
  CheckEqual(kBase, S, 'conflict leaves original text');
  CheckEqual(0, N, 'conflict applies nothing');
  { empty proposal apply }
  P.Count := 0;
  CheckFalse(EditorAiProposalApply(P, A, 0, S, N, Ch, R),
    'empty proposal refused');
end;

procedure TestCrLfFidelity;
const
  kCrLf = 'aaa'#13#10'bbb'#13#10;
  kCrLfPatch =
    '--- a/x'#10'+++ b/x'#10 +
    '@@ -1,1 +1,1 @@'#10'-aaa'#10'+AAA'#10;
var
  P: TEditorAiProposal;
  A: TEditorAiAcceptArray;
  S, R: string;
  N: Integer;
  Ch: Boolean;
begin
  { tools.patch.SplitPatchText/JoinPatchLines 带 AEOL：CRLF 文件写回仍 CRLF }
  CheckTrue(EditorAiProposalParse(kCrLfPatch, kCrLf, 0, P, R),
    'crlf patch parsed: ' + R);
  A := EditorAiAcceptAll(P);
  CheckTrue(EditorAiProposalApply(P, A, 0, S, N, Ch, R),
    'crlf apply: ' + R);
  CheckEqual('AAA'#13#10'bbb'#13#10, S, 'CRLF preserved on write-back');
end;

procedure TestAgentReplyEndToEnd;
const
  kAgent =
    '理由：统一命名。'#10#10 +
    '```diff'#10 +
    '--- a/w/a.pas'#10'+++ b/w/a.pas'#10 +
    '@@ -1,1 +1,1 @@'#10'-aaa'#10'+AAA'#10 +
    '@@ -3,1 +3,1 @@'#10'-ccc'#10'+CCC'#10 +
    '```'#10#10'以上。';
var
  LPatch, S, R: string;
  P: TEditorAiProposal;
  A: TEditorAiAcceptArray;
  N: Integer;
  Ch: Boolean;
begin
  { T7.1 闭环（纯模型层）：agent 回复 → fenced patch → 提案 → 逐 hunk
    审阅 → 新文本。UI 层把 NewText 交给 TEditorFile.ApplyText（单撤销步）。 }
  CheckTrue(EditorAiExtractPatch(kAgent, LPatch), 'agent reply has patch');
  CheckTrue(EditorAiProposalParse(LPatch, kBase, 2, P, R),
    'reply patch parsed: ' + R);
  CheckEqual(2, P.Count, 'two hunks from reply');
  { 只接受第一个 hunk（模拟审阅 toggle） }
  A := EditorAiAcceptNone(P);
  A[0] := True;
  CheckTrue(EditorAiProposalApply(P, A, 2, S, N, Ch, R),
    'apply from reply: ' + R);
  CheckEqual('AAA'#10'bbb'#10'ccc'#10, S, 'accepted hunk reaches buffer text');
  { 同一串接链上版本闸仍生效 }
  CheckFalse(EditorAiProposalApply(P, A, 3, S, N, Ch, R),
    'version gate holds on the full chain');
  { 全拒绝 = 原文，零改动 }
  A := EditorAiAcceptNone(P);
  CheckTrue(EditorAiProposalApply(P, A, 2, S, N, Ch, R), 'reject all ok');
  CheckEqual(kBase, S, 'reject all keeps original');
  CheckFalse(Ch, 'reject all no change');
end;

procedure TestMultiFileSetParseAndApply;
const
  kMulti =
    '--- a/x'#10'+++ b/x'#10'@@ -1,1 +1,1 @@'#10'-a'#10'+A'#10 +
    '--- a/y'#10'+++ b/y'#10'@@ -1,1 +1,1 @@'#10'-c'#10'+C'#10;
var
  Bases: TEditorAiBaseFileArray;
  S: TEditorAiProposalSet;
  A: TEditorAiAcceptArray;
  R: TEditorAiFileApplyArray;
  Reason: string;
  Ok: Boolean;
  I: Integer;
  LTexts: array[0..1] of string;
  LVers: array[0..1] of Int64;
begin
  SetLength(Bases, 2);
  Bases[0].Path := 'x';
  Bases[0].ResolvedPath := 'w/x.pas';
  Bases[0].Text := 'a'#10;
  Bases[0].Version := 3;
  Bases[1].Path := 'y';
  Bases[1].ResolvedPath := 'w/y.pas';
  Bases[1].Text := 'c'#10;
  Bases[1].Version := 4;
  Ok := EditorAiProposalSetParse(kMulti, Bases, 42, 'sess-a', S, Reason);
  CheckTrue(Ok, 'multi-file parsed: ' + Reason);
  CheckEqual(Int64(2), Int64(EditorAiSetFileCount(S)), 'two files');
  CheckEqual(Int64(2), Int64(EditorAiSetHunkCount(S)), 'two hunks');
  CheckEqual(Int64(42), S.ProposalId, 'set proposal id');
  CheckEqual('sess-a', S.SourceSessionId, 'set source session');
  CheckEqual('x', S.Files[0].Path, 'file0 patch path');
  CheckEqual('w/x.pas', S.Files[0].ResolvedPath, 'file0 resolved path');
  CheckEqual(Int64(3), S.Files[0].BaseVersion, 'file0 base version');
  CheckEqual('sess-a', S.Files[0].SourceSessionId, 'file0 session id');

  A := EditorAiSetAcceptAll(S);
  CheckEqual(Int64(2), Int64(Length(A)), 'accept-all length');
  LTexts[0] := 'a'#10; LTexts[1] := 'c'#10;
  LVers[0] := 3; LVers[1] := 4;
  Ok := EditorAiProposalSetApply(S, A, LTexts, LVers, R, Reason);
  CheckTrue(Ok, 'multi-file apply all: ' + Reason);
  CheckEqual(Int64(2), Int64(Length(R)), 'one result per file');
  CheckTrue(R[0].Ok and R[1].Ok, 'both files ok');
  CheckEqual('A'#10, R[0].NewText, 'file0 new text');
  CheckEqual('C'#10, R[1].NewText, 'file1 new text');
  CheckEqual(Int64(1), Int64(R[0].Applied), 'file0 hunk applied');
  CheckEqual(Int64(1), Int64(R[1].Applied), 'file1 hunk applied');

  { 混合：只接受 file0；file1 零 accepted = 原文且 Ok。 }
  SetLength(A, 2);
  A[0] := True;
  A[1] := False;
  Ok := EditorAiProposalSetApply(S, A, LTexts, LVers, R, Reason);
  CheckTrue(Ok, 'mixed set apply: ' + Reason);
  CheckTrue(R[0].Changed, 'file0 changed');
  CheckFalse(R[1].Changed, 'file1 untouched');
  CheckEqual('c'#10, R[1].NewText, 'file1 keeps current text');
  for I := 0 to 1 do
    CheckTrue(R[I].Path <> '', 'result path populated');
end;

procedure TestMultiFileRebaseAndIndependence;
const
  kMulti =
    '--- a/x'#10'+++ b/x'#10'@@ -1,1 +1,1 @@'#10'-a'#10'+A'#10 +
    '--- a/y'#10'+++ b/y'#10'@@ -1,1 +1,1 @@'#10'-c'#10'+C'#10;
var
  Bases: TEditorAiBaseFileArray;
  S: TEditorAiProposalSet;
  A: TEditorAiAcceptArray;
  R: TEditorAiFileApplyArray;
  Reason: string;
  LTexts: array[0..1] of string;
  LVers: array[0..1] of Int64;
begin
  SetLength(Bases, 2);
  Bases[0].Path := 'x'; Bases[0].ResolvedPath := 'w/x.pas';
  Bases[0].Text := 'a'#10; Bases[0].Version := 3;
  Bases[1].Path := 'y'; Bases[1].ResolvedPath := 'w/y.pas';
  Bases[1].Text := 'c'#10; Bases[1].Version := 4;
  CheckTrue(EditorAiProposalSetParse(kMulti, Bases, 1, 's', S, Reason),
    'parse: ' + Reason);
  A := EditorAiSetAcceptAll(S);

  { 异文件独立：file1 版本已变，file0 仍可预检成功。 }
  LTexts[0] := 'a'#10; LTexts[1] := 'c'#10;
  LVers[0] := 3; LVers[1] := 5;
  CheckFalse(EditorAiProposalSetApply(S, A, LTexts, LVers, R, Reason),
    'stale file fails set');
  CheckTrue(R[0].Ok, 'independent file still applies');
  CheckFalse(R[1].Ok, 'stale file refused');
  CheckTrue(Pos('版本已变更', R[1].Reason) > 0, 'version reason');
  CheckTrue(Pos('rebase', R[1].Reason) > 0, 'rebase hint: ' + R[1].Reason);

  { 内容变化同样拒绝并提示 rebase。 }
  LTexts[0] := 'a'#10; LTexts[1] := 'X'#10;
  LVers[0] := 3; LVers[1] := 4;
  CheckFalse(EditorAiProposalSetApply(S, A, LTexts, LVers, R, Reason),
    'content drift fails set');
  CheckTrue(R[0].Ok, 'file0 independent');
  CheckFalse(R[1].Ok, 'file1 content drift refused');
  CheckTrue(Pos('内容已变更', R[1].Reason) > 0, 'content reason');
  CheckTrue(Pos('rebase', R[1].Reason) > 0, 'rebase hint');
end;

procedure TestMultiFileQueueSerialAndCaps;
const
  kDup =
    '--- a/x'#10'+++ b/x'#10'@@ -1,1 +1,1 @@'#10'-a'#10'+A'#10 +
    '--- a/x'#10'+++ b/x'#10'@@ -1,1 +1,1 @@'#10'-a'#10'+B'#10;
  kMulti =
    '--- a/x'#10'+++ b/x'#10'@@ -1,1 +1,1 @@'#10'-a'#10'+A'#10 +
    '--- a/y'#10'+++ b/y'#10'@@ -1,1 +1,1 @@'#10'-c'#10'+C'#10;
var
  Bases: TEditorAiBaseFileArray;
  S: TEditorAiProposalSet;
  A: TEditorAiAcceptArray;
  R: TEditorAiFileApplyArray;
  Reason: string;
  LTexts: array[0..1] of string;
  LVers: array[0..1] of Int64;
begin
  SetLength(Bases, 1);
  Bases[0].Path := 'x'; Bases[0].ResolvedPath := 'w/x.pas';
  Bases[0].Text := 'a'#10; Bases[0].Version := 0;
  CheckTrue(EditorAiProposalSetParse(kDup, Bases, 7, 's', S, Reason),
    'duplicate path parses: ' + Reason);
  A := EditorAiSetAcceptAll(S);
  LTexts[0] := 'a'#10; LTexts[1] := 'a'#10;
  LVers[0] := 0; LVers[1] := 0;
  CheckFalse(EditorAiProposalSetApply(S, A, LTexts, LVers, R, Reason),
    'same-path second proposal serialized then refused');
  CheckTrue(R[0].Ok and R[0].Changed, 'first same-path applies');
  CheckFalse(R[1].Ok, 'second same-path sees post-apply text');
  CheckTrue(Pos('内容已变更', R[1].Reason) > 0, 'second reason');

  { 缺基线：多文件解析必须点名路径，不静默丢文件。 }
  SetLength(Bases, 1);
  Bases[0].Path := 'x'; Bases[0].ResolvedPath := 'w/x.pas';
  Bases[0].Text := 'a'#10; Bases[0].Version := 0;
  CheckFalse(EditorAiProposalSetParse(kMulti, Bases, 8, 's', S, Reason),
    'missing base refused');
  CheckTrue(Pos('缺少基线', Reason) > 0, 'missing base reason: ' + Reason);
  CheckTrue(Pos('y', Reason) > 0, 'reason names the target');
end;

procedure TestMultiFileAcceptNoneKeepsText;
const
  kMulti =
    '--- a/x'#10'+++ b/x'#10'@@ -1,1 +1,1 @@'#10'-a'#10'+A'#10 +
    '--- a/y'#10'+++ b/y'#10'@@ -1,1 +1,1 @@'#10'-c'#10'+C'#10;
var
  Bases: TEditorAiBaseFileArray;
  S: TEditorAiProposalSet;
  A: TEditorAiAcceptArray;
  R: TEditorAiFileApplyArray;
  Reason: string;
  LTexts: array[0..1] of string;
  LVers: array[0..1] of Int64;
begin
  SetLength(Bases, 2);
  Bases[0].Path := 'x'; Bases[0].ResolvedPath := 'w/x.pas';
  Bases[0].Text := 'a'#10; Bases[0].Version := 0;
  Bases[1].Path := 'y'; Bases[1].ResolvedPath := 'w/y.pas';
  Bases[1].Text := 'c'#10; Bases[1].Version := 0;
  CheckTrue(EditorAiProposalSetParse(kMulti, Bases, 9, 's', S, Reason),
    'parse: ' + Reason);
  SetLength(A, 2);
  A[0] := False;
  A[1] := False;
  LTexts[0] := 'a'#10; LTexts[1] := 'c'#10;
  LVers[0] := 0; LVers[1] := 0;
  CheckTrue(EditorAiProposalSetApply(S, A, LTexts, LVers, R, Reason),
    'all rejected is a successful no-op');
  CheckFalse(R[0].Changed or R[1].Changed, 'no file changed');
  CheckEqual('a'#10, R[0].NewText, 'file0 original');
  CheckEqual('c'#10, R[1].NewText, 'file1 original');
end;

procedure TestMultiFileThousandLinePerf;
const
  N = 500;
var
  Bases: TEditorAiBaseFileArray;
  S: TEditorAiProposalSet;
  A: TEditorAiAcceptArray;
  R: TEditorAiFileApplyArray;
  Patch, BaseA, BaseB, Reason: string;
  LTexts: array[0..1] of string;
  LVers: array[0..1] of Int64;
  I, LStart: Int64;
  Ok: Boolean;
begin
  BaseA := '';
  BaseB := '';
  Patch := '';
  for I := 1 to N do
  begin
    BaseA := BaseA + 'line ' + IntToStr(I) + #10;
    BaseB := BaseB + 'other ' + IntToStr(I) + #10;
  end;
  Patch := '--- a/x'#10'+++ b/x'#10'@@ -1,' + IntToStr(N) + ' +1,' +
    IntToStr(N) + ' @@'#10;
  for I := 1 to N do
    Patch := Patch + '-line ' + IntToStr(I) + #10 +
      '+LINE ' + IntToStr(I) + #10;
  Patch := Patch + '--- a/y'#10'+++ b/y'#10'@@ -1,' + IntToStr(N) +
    ' +1,' + IntToStr(N) + ' @@'#10;
  for I := 1 to N do
    Patch := Patch + '-other ' + IntToStr(I) + #10 +
      '+OTHER ' + IntToStr(I) + #10;
  SetLength(Bases, 2);
  Bases[0].Path := 'x'; Bases[0].ResolvedPath := 'w/x.pas';
  Bases[0].Text := BaseA; Bases[0].Version := 0;
  Bases[1].Path := 'y'; Bases[1].ResolvedPath := 'w/y.pas';
  Bases[1].Text := BaseB; Bases[1].Version := 0;
  CheckTrue(EditorAiProposalSetParse(Patch, Bases, 1, 's', S, Reason),
    '1000-line two-file parse: ' + Reason);
  A := EditorAiSetAcceptAll(S);
  LTexts[0] := BaseA; LTexts[1] := BaseB;
  LVers[0] := 0; LVers[1] := 0;
  LStart := Int64(GetTickCount64);
  Ok := EditorAiProposalSetApply(S, A, LTexts, LVers, R, Reason);
  LStart := Int64(GetTickCount64) - LStart;
  CheckTrue(Ok, '1000-line two-file apply: ' + Reason);
  CheckTrue(LStart <= 50, '1000-line apply <=50ms (ms=' +
    IntToStr(LStart) + ')');
  CheckTrue(Pos('LINE 500', R[0].NewText) > 0, 'file x last line');
  CheckTrue(Pos('OTHER 500', R[1].NewText) > 0, 'file y last line');
end;

var
  T: TTestSuite;
begin
  T := TTestSuite.Create('editor.ai.patch');
  T.Test('parse shape (T7.1 L1)', @TestParseShape);
  T.Test('accept all / none (T7.1 L1)', @TestAcceptAllAndNone);
  T.Test('mixed + review state integration (T7.1 L1)', @TestMixedAndReviewIntegration);
  T.Test('base version gate (T7.1 L1)', @TestVersionGate);
  T.Test('fail-soft matrix (T7.1 L1)', @TestFailSoft);
  T.Test('CRLF fidelity (T7.1 L1)', @TestCrLfFidelity);
  T.Test('agent reply end-to-end (T7.1 L1)', @TestAgentReplyEndToEnd);
  T.Test('multi-file set parse/apply (T7.1)', @TestMultiFileSetParseAndApply);
  T.Test('multi-file rebase/independence (T7.1)', @TestMultiFileRebaseAndIndependence);
  T.Test('multi-file queue serial/caps (T7.1)', @TestMultiFileQueueSerialAndCaps);
  T.Test('multi-file accept-none (T7.1)', @TestMultiFileAcceptNoneKeepsText);
  T.Test('multi-file 1000-line perf (T7.1)', @TestMultiFileThousandLinePerf);
  if not T.Run then
    Halt(1);
end.
