program test_editor_ai_patch;

{ T7.1 L1 — editor.ai.patch 纯模型门测（零 IO / 零 UI / 零 buffer）。
  覆盖：解析形状 / 全接受 / 全拒绝 / 逐 hunk 混合 / 冲突上下文 /
  BaseVersion 闸 / 空·畸形·多文件·无 hunk / CRLF 保真 / 单撤销步文本 /
  与 tui.review 状态机对接。失败即 Halt(1)。 }

{$mode objfpc}{$H+}

uses
  nextpas.core.base,
  nextpas.core.test,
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
  if not T.Run then
    Halt(1);
end.
