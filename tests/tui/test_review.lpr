program test_review;

{ Wave 4 刀 13 — 变更复核 overlay 纯逻辑 + Esc 路由门测（零 IO）。
  覆盖：D36 路由优先级、四键状态机、reverse-patch 构造、
  overlay 行渲染（含行帽）、transcript 预览格式化。 }

{$I nextpas.core.settings.inc}

uses
  nextpas.core.test,
  nextpas.core.base,
  code888.protocol,
  code888.tui.escape,
  code888.tui.review;

var
  T: TTestSuite;

function EscOf(AModal, ATask, ADirty: Boolean): TEscapeState;
begin
  Result.ModalOpen := AModal;
  Result.TaskActive := ATask;
  Result.ComposerDirty := ADirty;
end;

{ D36：modal > task > composer > none }

procedure TestEscModalWins;
begin
  CheckTrue(ResolveEscapeTarget(EscOf(True, True, True)) = etModal,
    'modal wins over task+composer');
end;

procedure TestEscTaskWins;
begin
  CheckTrue(ResolveEscapeTarget(EscOf(False, True, True)) = etTask,
    'task wins over composer');
end;

procedure TestEscComposer;
begin
  CheckTrue(ResolveEscapeTarget(EscOf(False, False, True)) = etComposer,
    'composer when only dirty');
end;

procedure TestEscNone;
begin
  CheckTrue(ResolveEscapeTarget(EscOf(False, False, False)) = etNone,
    'none when all clear');
end;

procedure TestEscNames;
begin
  CheckEqual('modal', EscapeTargetToStr(etModal), 'modal name');
  CheckEqual('task', EscapeTargetToStr(etTask), 'task name');
  CheckEqual('composer', EscapeTargetToStr(etComposer), 'composer name');
  CheckEqual('none', EscapeTargetToStr(etNone), 'none name');
end;

function TwoHunks: TReviewHunkArray;
begin
  SetLength(Result, 2);
  Result[0].FileOld := 'a.pas';
  Result[0].FileNew := 'a.pas';
  Result[0].OldStart := 1;
  Result[0].OldCount := 2;
  Result[0].NewStart := 1;
  Result[0].NewCount := 2;
  Result[0].Header := '@@ -1,2 +1,2 @@';
  SetLength(Result[0].Lines, 3);
  Result[0].Lines[0] := ' ctx';
  Result[0].Lines[1] := '-old';
  Result[0].Lines[2] := '+new';
  Result[1].FileOld := 'b.pas';
  Result[1].FileNew := 'b.pas';
  Result[1].OldStart := 5;
  Result[1].OldCount := 1;
  Result[1].NewStart := 5;
  Result[1].NewCount := 1;
  Result[1].Header := '@@ -5,1 +5,1 @@';
  SetLength(Result[1].Lines, 2);
  Result[1].Lines[0] := '-gone';
  Result[1].Lines[1] := '+here';
end;

procedure TestOpenDefaultAccept;
var
  S: TReviewState;
begin
  ReviewOpen(S, TwoHunks, True);
  CheckTrue(S.Open, 'open flag');
  CheckEqual(2, Length(S.Hunks), 'two hunks');
  CheckTrue(S.Accepted[0] and S.Accepted[1], 'default accept all');
  CheckEqual(0, S.Cursor, 'cursor at head');
  ReviewClose(S);
  CheckFalse(S.Open, 'close clears flag');
end;

procedure TestOpenDefaultReject;
var
  S: TReviewState;
begin
  ReviewOpen(S, TwoHunks, False);
  CheckTrue(S.Open, 'open flag');
  CheckFalse(S.Accepted[0] or S.Accepted[1], 'default accept none');
  ReviewClose(S);
end;

procedure TestCursorClamp;
var
  S: TReviewState;
begin
  ReviewOpen(S, TwoHunks, True);
  CheckFalse(ReviewKey(S, rkUp), 'up at head no decision');
  CheckEqual(0, S.Cursor, 'head clamp');
  CheckFalse(ReviewKey(S, rkDown), 'down no decision');
  CheckEqual(1, S.Cursor, 'moved to tail');
  CheckFalse(ReviewKey(S, rkDown), 'down at tail no decision');
  CheckEqual(1, S.Cursor, 'tail clamp');
  ReviewClose(S);
end;

procedure TestToggle;
var
  S: TReviewState;
begin
  ReviewOpen(S, TwoHunks, True);
  CheckFalse(ReviewKey(S, rkToggle), 'toggle no decision');
  CheckFalse(S.Accepted[0], 'head flipped off');
  CheckTrue(S.Accepted[1], 'tail untouched');
  CheckFalse(ReviewKey(S, rkToggle), 'toggle again no decision');
  CheckTrue(S.Accepted[0], 'head flipped back');
  ReviewClose(S);
end;

procedure TestAcceptDecision;
var
  S: TReviewState;
begin
  ReviewOpen(S, TwoHunks, True);
  CheckTrue(ReviewKey(S, rkAccept), 'accept decides');
  CheckTrue(S.Decision = rdAccept, 'decision accept');
  ReviewClose(S);
end;

procedure TestSessionAcceptDecision;
var
  S: TReviewState;
begin
  ReviewOpen(S, TwoHunks, True);
  CheckTrue(ReviewKey(S, rkSessionAccept), 'session-accept decides');
  CheckTrue(S.Decision = rdSessionAccept, 'decision session-accept');
  CheckTrue(S.RememberSession, 'session memory set');
  ReviewClose(S);
end;

procedure TestRejectAbortDecision;
var
  S: TReviewState;
begin
  ReviewOpen(S, TwoHunks, True);
  CheckTrue(ReviewKey(S, rkReject), 'reject decides');
  CheckTrue(S.Decision = rdReject, 'decision reject');
  ReviewClose(S);
  ReviewOpen(S, TwoHunks, True);
  CheckTrue(ReviewKey(S, rkAbort), 'abort decides');
  CheckTrue(S.Decision = rdAbort, 'decision abort');
  ReviewClose(S);
end;

procedure TestClosedIgnoresKeys;
var
  S: TReviewState;
begin
  S := EmptyReviewState;
  CheckFalse(ReviewKey(S, rkAccept), 'closed accept ignored');
  CheckFalse(ReviewKey(S, rkToggle), 'closed toggle ignored');
  CheckFalse(ReviewKey(S, rkAbort), 'closed abort ignored');
  CheckTrue(S.Decision = rdNone, 'no decision recorded');
end;

procedure TestReverseAcceptAllEmpty;
var
  S: TReviewState;
begin
  ReviewOpen(S, TwoHunks, True);
  CheckEqual('', ReviewReversePatch(S), 'accept-all restores nothing');
  ReviewClose(S);
end;

procedure TestReverseRejectAllSwaps;
var
  S: TReviewState;
  P: string;
begin
  ReviewOpen(S, TwoHunks, False);
  P := ReviewReversePatch(S);
  CheckTrue(Pos('--- a/a.pas', P) > 0, 'reverse swaps old/new (a)');
  CheckTrue(Pos('+++ b/a.pas', P) > 0, 'reverse swaps new/old (a)');
  CheckTrue(Pos('+old', P) > 0, 'minus becomes plus');
  CheckTrue(Pos('-new', P) > 0, 'plus becomes minus');
  CheckTrue(Pos(' ctx', P) > 0, 'context kept');
  CheckTrue(Pos('--- a/b.pas', P) > 0, 'second hunk included');
  ReviewClose(S);
end;

procedure TestReversePartial;
var
  S: TReviewState;
  P: string;
begin
  ReviewOpen(S, TwoHunks, True);
  S.Cursor := 1;
  ReviewKey(S, rkToggle);
  P := ReviewReversePatch(S);
  CheckTrue(Pos('b.pas', P) > 0, 'unaccepted hunk restored');
  CheckTrue(Pos('a.pas', P) = 0, 'accepted hunk skipped');
  ReviewClose(S);
end;

procedure TestRenderRows;
var
  S: TReviewState;
  Rows: TStringArray;
begin
  ReviewOpen(S, TwoHunks, True);
  Rows := ReviewRenderRows(S);
  CheckTrue(Length(Rows) = 7, 'two header rows plus five lines');
  CheckTrue(Pos('>[x]', Rows[0]) = 1, 'cursor plus accepted mark');
  CheckTrue(Pos('[x]', Rows[4]) > 0, 'tail accepted mark');
  CheckTrue(Pos('a.pas', Rows[0]) > 0, 'file plus header shown');
  ReviewClose(S);
end;

{ t13g：光标 hunk → 展平行下标的换算。`S.Cursor` 是 hunk 下标，overlay 画的
  是展平行下标（一个 hunk = 1 行头 + N 行差异正文）——两者只在「光标 hunk 之前
  每个 hunk 都没有正文」时碰巧相等。TwoHunks 的形状正好：hunk0 带 3 行正文，
  所以 hunk1 的头在**第 4 行**，而旧代码按 `I = S.Cursor` 比较高亮到了**第 1 行**
  （hunk0 的一条差异正文上）。断言换算值，也断言「换算出来的那行真的带 '>'」。 }
procedure TestCursorRowMapping;
var
  S: TReviewState;
  Rows: TStringArray;
begin
  ReviewOpen(S, TwoHunks, True);
  { hunk0：行 0 = 头，行 1..3 = 3 行正文；hunk1：行 4 = 头，行 5..6 = 2 行。
    '>' 标记是 ReviewRenderRows **按当时的 Cursor 烤进行文本**的，所以每换一次
    光标都要重算 Rows——第一版漏了这一步，Rows 还停在 Cursor=0。 }
  S.Cursor := 0;
  Rows := ReviewRenderRows(S);
  CheckEqual(7, Length(Rows), 'two hunks expand to seven rows');
  CheckEqual(0, ReviewCursorRow(S), 'cursor at first hunk header');
  CheckTrue(Pos('>', Rows[0]) = 1, 'first hunk row carries the cursor mark');
  S.Cursor := 1;
  Rows := ReviewRenderRows(S);
  CheckEqual(4, ReviewCursorRow(S), 'cursor at second hunk = row 4, not row 1');
  CheckTrue(Pos('>', Rows[4]) = 1, 'row 4 carries the cursor mark');
  CheckTrue(Pos('>', Rows[1]) = 0, 'row 1 (a diff line) does not');
  { 越界光标 → -1（渲染侧按 0 处理并不高亮） }
  S.Cursor := 99;
  CheckEqual(-1, ReviewCursorRow(S), 'cursor past last hunk -> -1');
  S.Cursor := -1;
  CheckEqual(-1, ReviewCursorRow(S), 'negative cursor -> -1');
  { 无 hunk → -1（展平行只有 '(no changes)' 一行，不是光标行） }
  ReviewClose(S);
  ReviewOpen(S, [], True);
  CheckEqual(-1, ReviewCursorRow(S), 'no hunks -> -1');
  ReviewClose(S);
end;

procedure TestRenderRowsEmpty;
var
  S: TReviewState;
  Rows: TStringArray;
begin
  ReviewOpen(S, [], True);
  Rows := ReviewRenderRows(S);
  CheckEqual(1, Length(Rows), 'single empty row');
  CheckEqual('(no changes)', Rows[0], 'honest empty text');
  ReviewClose(S);
end;

procedure TestRenderRowsCap;
var
  S: TReviewState;
  H: TReviewHunk;
  I: Integer;
  Rows: TStringArray;
begin
  SetLength(H.Lines, 500);
  for I := 0 to 499 do
    H.Lines[I] := ' ctx line';
  H.FileOld := 'big.pas';
  H.FileNew := 'big.pas';
  H.Header := '@@ -1 +1 @@';
  H.OldStart := 1;
  H.OldCount := 500;
  H.NewStart := 1;
  H.NewCount := 500;
  ReviewOpen(S, [H], True);
  Rows := ReviewRenderRows(S);
  CheckTrue(Length(Rows) = kReviewMaxRows + 1, 'capped plus marker');
  CheckTrue(Pos('truncated', Rows[High(Rows)]) > 0, 'truncation marker');
  ReviewClose(S);
end;

function MsgOf(ARole: TMessageRole; const AText: string): TMessage;
begin
  Result := Default(TMessage);
  Result.Id := 'm';
  Result.Role := ARole;
  SetLength(Result.Parts, 1);
  Result.Parts[0] := MakeTextPart(AText);
end;

procedure TestPreviewRoles;
var
  Ms: array of TMessage;
  Rows: TStringArray;
begin
  SetLength(Ms, 4);
  Ms[0] := MsgOf(mrUser, 'hello');
  Ms[1] := MsgOf(mrAssistant, 'world');
  Ms[2] := MsgOf(mrSystem, 'note');
  Ms[3] := MsgOf(mrTool, 'out');
  Rows := ReviewTranscriptPreview(Ms, 12);
  CheckEqual(4, Length(Rows), 'four preview rows');
  CheckEqual('you: hello', Rows[0], 'user prefix');
  CheckEqual('agent: world', Rows[1], 'assistant prefix');
  CheckEqual('sys: note', Rows[2], 'system prefix');
  CheckEqual('tool: out', Rows[3], 'tool prefix');
end;

procedure TestPreviewTailFirstLine;
var
  Ms: array of TMessage;
  Rows: TStringArray;
  Long: string;
begin
  SetLength(Ms, 3);
  Ms[0] := MsgOf(mrUser, 'drop me');
  Ms[1] := MsgOf(mrUser, 'keep' + #10 + 'second line');
  Long := 'abcdefghijklmnopqrstuvwxyz0123456789' +
    'abcdefghijklmnopqrstuvwxyz0123456789' + 'extra tail that must be cut';
  Ms[2] := MsgOf(mrAssistant, Long);
  Rows := ReviewTranscriptPreview(Ms, 2);
  CheckEqual(2, Length(Rows), 'tail two only');
  CheckEqual('you: keep', Rows[0], 'first line only');
  CheckTrue(Pos('…', Rows[1]) > 0, 'long line truncated');
end;

{ K4.4 hunk 身份独立：同身份不同正文仍为同一 hunk }
procedure TestHunkIdSameBodyDiff;
var
  A, B: TReviewHunk;
begin
  A := TwoHunks[0];
  B := TwoHunks[0];
  B.Lines[1] := '-changed-body';
  CheckTrue(ReviewHunkSameId(ReviewHunkIdOf(A), ReviewHunkIdOf(B)),
    'same range different body is same hunk');
end;

{ K4.4 hunk 身份独立：范围或文件不同即不同 hunk }
procedure TestHunkIdDiffRange;
var
  A, B: TReviewHunk;
begin
  A := TwoHunks[0];
  B := TwoHunks[0];
  B.OldStart := 99;
  CheckFalse(ReviewHunkSameId(ReviewHunkIdOf(A), ReviewHunkIdOf(B)),
    'different start is different hunk');
  B := TwoHunks[0];
  B.FileNew := 'other.pas';
  CheckFalse(ReviewHunkSameId(ReviewHunkIdOf(A), ReviewHunkIdOf(B)),
    'different file is different hunk');
end;

{ K4.4 按身份复键：乱序重查后 toggle 跟身份走，不跟下标走 }
procedure TestRekeyPreservesAcrossReorder;
var
  S: TReviewState;
  Old, NewOrder: TReviewHunkArray;
begin
  Old := TwoHunks;
  ReviewOpen(S, Old, True);
  CheckFalse(ReviewKey(S, rkToggle), 'toggle head off no decision');
  CheckFalse(S.Accepted[0], 'head toggled off');
  SetLength(NewOrder, 2);
  NewOrder[0] := Old[1];
  NewOrder[1] := Old[0];
  ReviewRekeyAccepted(S, NewOrder, True);
  CheckEqual(2, Length(S.Hunks), 'two hunks after rekey');
  CheckTrue(S.Accepted[0], 'tail identity kept accept');
  CheckFalse(S.Accepted[1], 'head identity kept toggle-off');
  CheckEqual('b.pas', S.Hunks[0].FileNew, 'order updated to new query');
  ReviewClose(S);
end;

{ K4.4 按身份复键：消失丢弃，新增按默认接受 }
procedure TestRekeyDropsGoneAddsDefault;
var
  S: TReviewState;
  Fresh: TReviewHunkArray;
begin
  ReviewOpen(S, TwoHunks, False);
  SetLength(Fresh, 2);
  Fresh[0] := TwoHunks[1];
  Fresh[1] := TwoHunks[0];
  Fresh[1].FileNew := 'c.pas';
  Fresh[1].FileOld := 'c.pas';
  ReviewRekeyAccepted(S, Fresh, True);
  CheckFalse(S.Accepted[0], 'survivor keeps reject');
  CheckTrue(S.Accepted[1], 'newcomer takes default accept');
  ReviewClose(S);
end;

{ K4.4 按身份复键：关闭态无操作 }
procedure TestRekeyClosedNoop;
var
  S: TReviewState;
begin
  S := EmptyReviewState;
  ReviewRekeyAccepted(S, TwoHunks, True);
  CheckFalse(S.Open, 'still closed');
  CheckEqual(0, Length(S.Hunks), 'no hunks installed while closed');
end;

{ K4.4 压缩标记：无压缩即空串 }
procedure TestCompactedMarkerEmpty;
begin
  CheckEqual('', ReviewCompactedMarker(0, 6), 'zero compacted is silent');
  CheckEqual('', ReviewCompactedMarker(-3, 6), 'negative compacted is silent');
end;

{ K4.4 压缩标记：有压缩即一行计数 }
procedure TestCompactedMarkerText;
var
  M: string;
begin
  M := ReviewCompactedMarker(100, 6);
  CheckTrue(Pos('100', M) > 0, 'compacted total shown');
  CheckTrue(Pos('6', M) > 0, 'shown total shown');
end;

{ K4.4 预览 Ex：压缩标记行前置，消息行不变 }
procedure TestPreviewExMarker;
var
  Ms: array of TMessage;
  Rows: TStringArray;
begin
  SetLength(Ms, 2);
  Ms[0] := MsgOf(mrUser, 'hello');
  Ms[1] := MsgOf(mrAssistant, 'world');
  Rows := ReviewTranscriptPreviewEx(Ms, 12, 5);
  CheckEqual(3, Length(Rows), 'marker plus two rows');
  CheckTrue(Pos('5', Rows[0]) > 0, 'marker carries compacted total');
  CheckEqual('you: hello', Rows[1], 'message rows shift down intact');
  CheckEqual('agent: world', Rows[2], 'second message intact');
end;

{ K4.4 预览 Ex：零压缩与旧入口一致 }
procedure TestPreviewExNoCompactSameAsBase;
var
  Ms: array of TMessage;
  A, B: TStringArray;
begin
  SetLength(Ms, 2);
  Ms[0] := MsgOf(mrUser, 'hello');
  Ms[1] := MsgOf(mrAssistant, 'world');
  A := ReviewTranscriptPreview(Ms, 12);
  B := ReviewTranscriptPreviewEx(Ms, 12, 0);
  CheckEqual(Length(A), Length(B), 'same row count without compaction');
  CheckEqual(A[0], B[0], 'same first row');
  CheckEqual(A[1], B[1], 'same second row');
end;

begin
  T := TTestSuite.Create('tui review (wave4 knife13)');
  T.Test('esc modal wins', @TestEscModalWins);
  T.Test('esc task wins', @TestEscTaskWins);
  T.Test('esc composer', @TestEscComposer);
  T.Test('esc none', @TestEscNone);
  T.Test('esc names', @TestEscNames);
  T.Test('review open default accept', @TestOpenDefaultAccept);
  T.Test('review open default reject', @TestOpenDefaultReject);
  T.Test('review cursor clamp', @TestCursorClamp);
  T.Test('review toggle', @TestToggle);
  T.Test('review accept decision', @TestAcceptDecision);
  T.Test('review session-accept decision', @TestSessionAcceptDecision);
  T.Test('review reject/abort decision', @TestRejectAbortDecision);
  T.Test('review closed ignores keys', @TestClosedIgnoresKeys);
  T.Test('review reverse accept-all empty', @TestReverseAcceptAllEmpty);
  T.Test('review reverse reject-all swaps', @TestReverseRejectAllSwaps);
  T.Test('review reverse partial', @TestReversePartial);
  T.Test('review render rows', @TestRenderRows);
  T.Test('cursor hunk -> row mapping (t13g)', @TestCursorRowMapping);
  T.Test('review render rows empty', @TestRenderRowsEmpty);
  T.Test('review render rows cap', @TestRenderRowsCap);
  T.Test('review preview roles', @TestPreviewRoles);
  T.Test('review preview tail first-line', @TestPreviewTailFirstLine);
  T.Test('review hunk id same body diff', @TestHunkIdSameBodyDiff);
  T.Test('review hunk id diff range', @TestHunkIdDiffRange);
  T.Test('review rekey preserves across reorder', @TestRekeyPreservesAcrossReorder);
  T.Test('review rekey drops gone adds default', @TestRekeyDropsGoneAddsDefault);
  T.Test('review rekey closed noop', @TestRekeyClosedNoop);
  T.Test('review compacted marker empty', @TestCompactedMarkerEmpty);
  T.Test('review compacted marker text', @TestCompactedMarkerText);
  T.Test('review preview ex marker', @TestPreviewExMarker);
  T.Test('review preview ex no-compact same', @TestPreviewExNoCompactSameAsBase);

  if not T.Run then
    Halt(1);
end.
