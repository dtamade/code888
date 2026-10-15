program test_editor;

{ E-EDITOR E-T7 — 编辑器门测：plan/undo/file/highlight/paste 纯面 +
  真实文件往返（open real file → plan edit → save → re-read）。
  失败即 Halt(1)。失败形状自证：拒绝类用例断言 False 路径（红触发可复现）。 }

{$I nextpas.core.settings.inc}

uses
  nextpas.core.test,
  nextpas.core.fs,
  nextpas.core.os.env,
  nextpas.core.path,
  nextpas.core.tui.widget.syntax,
  code888.version,
  code888.tui.syntax,
  code888.tui.editor.plan,
  code888.tui.editor.undo,
  code888.tui.editor.doc,
  code888.tui.editor.highlight,
  code888.tui.editor.paste;

var
  T: TTestSuite;

{ ── plan：正常应用 + delta + outcome ── }
procedure TestPlanApply;
var
  LPlan: TEditPlan;
  LNew: string;
  LDelta: TEditDelta;
  LOut: TEditPlanOutcome;
  LErr: TEditPlanError;
begin
  LPlan := EditPlanForReplace(6, 5, 'world', 'Pascal', 11, 7, 3);
  CheckTrue(EditPlanApply(LPlan, 'hello world', 7, 3, 6, LNew, LDelta,
    LOut, LErr), 'plan applies');
  CheckTrue(LErr = epeNone, 'no error');
  CheckTrue(LNew = 'hello Pascal', 'new text');
  CheckEqual(Int64(6), Int64(LDelta.ReplacedFrom), 'delta from');
  CheckEqual(Int64(5), Int64(LDelta.ReplacedLen), 'delta replaced len');
  CheckEqual(Int64(6), Int64(LDelta.InsertedFrom), 'delta inserted from');
  CheckEqual(Int64(6), Int64(LDelta.InsertedLen), 'delta inserted len');
  CheckTrue(LOut = epoTextAndCursor, 'text+cursor outcome');
end;

{ ── plan：四错拒绝（门测自证：错值即红，还原即绿） ── }
procedure TestPlanRejects;
var
  LPlan: TEditPlan;
  LNew: string;
  LDelta: TEditDelta;
  LOut: TEditPlanOutcome;
  LErr: TEditPlanError;
begin
  LPlan := EditPlanForReplace(0, 5, 'hello', 'hi', -1, 7, 3);
  CheckFalse(EditPlanApply(LPlan, 'hello world', 8, 3, 0, LNew, LDelta,
    LOut, LErr), 'stale identity rejected');
  CheckTrue(LErr = epeStalePlan, 'stale error');
  LPlan := EditPlanForReplace(0, 5, 'hello', 'hi', -1, 7, 4);
  CheckFalse(EditPlanApply(LPlan, 'hello world', 7, 3, 0, LNew, LDelta,
    LOut, LErr), 'stale generation rejected');
  LPlan := EditPlanForReplace(0, 50, 'hello', 'hi', -1, 7, 3);
  CheckFalse(EditPlanApply(LPlan, 'hello world', 7, 3, 0, LNew, LDelta,
    LOut, LErr), 'overlong range rejected');
  CheckTrue(LErr = epeInvalidRange, 'range error');
  LPlan := EditPlanForReplace(0, 5, 'HELLO', 'hi', -1, 7, 3);
  CheckFalse(EditPlanApply(LPlan, 'hello world', 7, 3, 0, LNew, LDelta,
    LOut, LErr), 'removed mismatch rejected');
  CheckTrue(LErr = epeRemovedTextMismatch, 'mismatch error');
  LPlan := EditPlanForReplace(0, 5, 'hello', 'hi', 999, 7, 3);
  CheckFalse(EditPlanApply(LPlan, 'hello world', 7, 3, 0, LNew, LDelta,
    LOut, LErr), 'bad cursor rejected');
  CheckTrue(LErr = epeInvalidCursor, 'cursor error');
end;

{ ── plan：outcome 分类（cursor-only / text-only / unchanged） ── }
procedure TestPlanOutcomeKinds;
var
  LPlan: TEditPlan;
  LNew: string;
  LDelta: TEditDelta;
  LOut: TEditPlanOutcome;
  LErr: TEditPlanError;
begin
  LPlan := EditPlanForReplace(0, 0, '', '', 4, 7, 3);
  CheckTrue(EditPlanApply(LPlan, 'hello', 7, 3, 0, LNew, LDelta, LOut, LErr),
    'cursor-only applies');
  CheckTrue(LOut = epoCursorOnly, 'cursor-only outcome');
  CheckTrue(LNew = 'hello', 'text kept');
  LPlan := EditPlanForReplace(5, 0, '', '!', -1, 7, 3);
  CheckTrue(EditPlanApply(LPlan, 'hello', 7, 3, 5, LNew, LDelta, LOut, LErr),
    'text-only applies');
  CheckTrue(LOut = epoTextOnly, 'text-only outcome');
  LPlan := EditPlanForReplace(0, 0, '', '', -1, 7, 3);
  CheckTrue(EditPlanApply(LPlan, 'hello', 7, 3, 5, LNew, LDelta, LOut, LErr),
    'noop applies');
  CheckTrue(LOut = epoUnchanged, 'unchanged outcome');
end;

{ ── atomic：相交膨胀 + 不相交不动 + 端点相接不膨胀 ── }
procedure TestAtomicExpand;
var
  LR: array[0..1] of TAtomicRange;
  LF, LL: Integer;
begin
  LR[0].From := 10;
  LR[0].Len := 5;
  LR[1].From := 30;
  LR[1].Len := 4;
  CheckTrue(EditAtomicExpand(LR, 12, 2, LF, LL), 'overlap expands');
  CheckEqual(Int64(10), Int64(LF), 'expand from');
  CheckEqual(Int64(5), Int64(LL), 'expand len');
  CheckFalse(EditAtomicExpand(LR, 0, 5, LF, LL), 'disjoint keeps');
  CheckEqual(Int64(0), Int64(LF), 'kept from');
  CheckFalse(EditAtomicExpand(LR, 15, 3, LF, LL), 'touching edge keeps');
  CheckTrue(EditAtomicExpand(LR, 8, 30, LF, LL), 'span intersects both');
  CheckEqual(Int64(8), Int64(LF), 'span from');
  CheckEqual(Int64(30), Int64(LL), 'span already covers, len kept');
  { 左扩不丢右沿：[12,22) 起于原子 [10,15) 内部 → [10,22)，旧实现右沿内缩成 [10,20) }
  CheckTrue(EditAtomicExpand(LR, 12, 10, LF, LL), 'left-grow keeps right edge');
  CheckEqual(Int64(10), Int64(LF), 'grow from');
  CheckEqual(Int64(12), Int64(LL), 'grow len');
end;

{ ── undo：合并/断批/分组/上限/撤销重做 ── }
procedure TestUndoBatching;
var
  S: TUndoStack;
  LText: string;
  LCur: Integer;
begin
  UndoInit(S);
  UndoPush(S, 'a', 1, emkInsert, False, False);
  UndoPush(S, 'ab', 2, emkInsert, False, False);
  CheckEqual(Int64(1), Int64(UndoDepth(S)), 'same-kind merges');
  UndoPush(S, 'ab ', 3, emkInsert, True, True);
  CheckEqual(Int64(2), Int64(UndoDepth(S)), 'ws break splits');
  UndoPush(S, 'ab c', 4, emkDelete, True, False);
  CheckEqual(Int64(3), Int64(UndoDepth(S)), 'kind change splits');
  UndoBeginGroup(S);
  UndoPush(S, 'x1', 1, emkInsert, False, False);
  UndoPush(S, 'x2', 2, emkDelete, True, True);
  UndoEndGroup(S);
  CheckEqual(Int64(5), Int64(UndoDepth(S)), 'group holds two');
  CheckTrue(UndoPop(S, LText, LCur), 'pop ok');
  CheckTrue(LText = 'x2', 'pop returns top');
  CheckTrue(UndoRedoPop(S, LText, LCur), 'redo ok');
  CheckTrue(LText = 'x2', 'redo returns it');
  UndoPush(S, 'fresh', 5, emkInsert, False, False);
  CheckEqual(Int64(0), Int64(UndoRedoDepth(S)), 'fresh push clears redo');
  CheckFalse(UndoRedoPop(S, LText, LCur), 'redo empty after push');
end;

procedure TestUndoCap;
var
  S: TUndoStack;
  I: Integer;
  LText: string;
  LCur: Integer;
begin
  UndoInit(S);
  for I := 1 to CODE888_TUI_UNDO_MAX_DEPTH + 10 do
    { 交替 ws 类强制不断批，110 次 push 必触发上限丢弃 }
    UndoPush(S, 'v' + Chr(Ord('0') + (I mod 10)), I, emkReplace,
      (I mod 2) = 0, (I mod 2) = 0);
  CheckEqual(Int64(CODE888_TUI_UNDO_MAX_DEPTH), Int64(UndoDepth(S)),
    'depth capped at max');
  CheckFalse(UndoPop(S, LText, LCur) = False, 'pop after cap');
end;

{ ── file：打开门四 verdict ── }
procedure TestFileOpenGate;
begin
  CheckTrue(FileOpenCheck(10, False, True) = fovOk, 'small utf8 ok');
  CheckTrue(FileOpenCheck(CODE888_TUI_FILE_MAX_BYTES + 1, False, True) =
    fovOverCap, 'over cap');
  CheckTrue(FileOpenCheck(CODE888_TUI_FILE_MAX_BYTES, False, True) = fovOk,
    'cap edge ok');
  CheckTrue(FileOpenCheck(10, True, True) = fovBinary, 'nul binary');
  CheckTrue(FileOpenCheck(10, False, False) = fovBadEncoding, 'bad encoding');
  CheckTrue(FileHasNul('ab' + #0 + 'cd'), 'nul found');
  CheckFalse(FileHasNul('plain text'), 'no nul');
end;

procedure TestFileBom;
var
  LOut: string;
begin
  CheckTrue(FileStripBom(#$EF#$BB#$BF'hi', LOut), 'bom stripped');
  CheckTrue(LOut = 'hi', 'bom content');
  CheckFalse(FileStripBom('hi', LOut), 'no bom kept');
  CheckTrue(LOut = 'hi', 'plain kept');
end;

{ ── file：脏态机全转移（含存中编辑 pending） ── }
procedure TestFileDirtyMachine;
var
  D: TFileDoc;
  LStarted: Boolean;
begin
  D := FileDocClean;
  D := FileDirtyMark(D);
  CheckTrue(D.Dirty = fdsDirty, 'mark dirty');
  D := FileSaveBegin(D, LStarted);
  CheckTrue(LStarted, 'save starts');
  CheckTrue(D.Dirty = fdsSaving, 'saving');
  D := FileDirtyMark(D);
  CheckTrue(D.PendingEdit, 'edit-while-saving pends');
  D := FileSaveFinished(D, True);
  CheckTrue(D.Dirty = fdsDirty, 'pending lands dirty');
  CheckFalse(D.PendingEdit, 'pending cleared');
  D := FileSaveBegin(D, LStarted);
  D := FileSaveFinished(D, True);
  CheckTrue(D.Dirty = fdsClean, 'clean after save');
  D := FileSaveBegin(D, LStarted);
  CheckFalse(LStarted, 'clean save no-op');
  D := FileDirtyMark(D);
  D := FileSaveBegin(D, LStarted);
  D := FileSaveFinished(D, False);
  CheckTrue(D.Dirty = fdsSaveFailed, 'fail keeps buffer flag');
  D := FileDirtyMark(D);
  CheckTrue(D.Dirty = fdsDirty, 'failed can re-dirty');
  D := FileDocClean;
  D := FileSaveFinished(D, True);
  CheckTrue(D.Dirty = fdsClean, 'stray finish ignored');
end;

{ ── file：外部回退矩阵（任一失败即保留原稿） ── }
procedure TestExternalFallback;
begin
  CheckTrue(ExternalEditDecide(0, False, False, False) = eeoApplied, 'clean applied');
  CheckTrue(ExternalEditDecide(1, False, False, False) = eeoKeptOriginal,
    'nonzero exit keeps');
  CheckTrue(ExternalEditDecide(0, True, False, False) = eeoKeptOriginal,
    'stale keeps');
  CheckTrue(ExternalEditDecide(0, False, True, False) = eeoKeptOriginal,
    'overcap keeps');
  CheckTrue(ExternalEditDecide(0, False, False, True) = eeoKeptOriginal,
    'bad encoding keeps');
end;

{ ── highlight：双帽 + 三校验 + 队列合流 ── }
procedure TestHighlightCapsAndJobs;
var
  J, Cur: THighlightJob;
  Q: THighlightQueue;
  LTaken: THighlightJob;
  I: Integer;
begin
  CheckTrue(HighlightCapsOk(100, 50), 'small ok');
  CheckTrue(HighlightCapsOk(CODE888_TUI_EDIT_HIGHLIGHT_MAX_BYTES,
    CODE888_TUI_EDIT_HIGHLIGHT_MAX_LINES), 'cap edges ok');
  CheckFalse(HighlightCapsOk(CODE888_TUI_EDIT_HIGHLIGHT_MAX_BYTES + 1, 10),
    'bytes over');
  CheckFalse(HighlightCapsOk(100, CODE888_TUI_EDIT_HIGHLIGHT_MAX_LINES + 1),
    'lines over');
  CheckTrue(HighlightLineCapsOk(100), 'short line ok');
  CheckTrue(HighlightLineCapsOk(CODE888_TUI_EDIT_HIGHLIGHT_MAX_LINE_BYTES),
    'line cap edge ok');
  CheckFalse(HighlightLineCapsOk(
    CODE888_TUI_EDIT_HIGHLIGHT_MAX_LINE_BYTES + 1), 'long line capped');
  J.JobId := 1;
  J.Path := '/a.pas';
  J.ThemeId := 2;
  J.Gen := 9;
  J.Lang := lgPascal;
  Cur := J;
  CheckTrue(HighlightJobAccept(J, Cur), 'same job accepted');
  Cur.ThemeId := 3;
  CheckFalse(HighlightJobAccept(J, Cur), 'theme change drops stale');
  Cur := J;
  Cur.Gen := 10;
  CheckFalse(HighlightJobAccept(J, Cur), 'gen change drops stale');
  Cur := J;
  Cur.Path := '/b.pas';
  CheckFalse(HighlightJobAccept(J, Cur), 'path change drops stale');
  Cur := J;
  Cur.JobId := 2;
  CheckFalse(HighlightJobAccept(J, Cur), 'job id change drops stale');
  Cur := J;
  Cur.Lang := lgToml;
  CheckFalse(HighlightJobAccept(J, Cur), 'lang change drops stale');
  FillChar(J, SizeOf(J), 0);
  FillChar(Cur, SizeOf(Cur), 0);
  CheckFalse(HighlightJobAccept(J, Cur), 'zero jobs never accept');
  J.JobId := 1;
  J.Path := '/a.pas';
  J.ThemeId := 2;
  J.Gen := 9;
  J.Lang := lgPascal;
  HighlightQueueInit(Q);
  CheckEqual(Int64(0), Int64(Q.Count), 'queue init zeroes');
  HighlightQueueSubmit(Q, J);
  J.JobId := 2;
  HighlightQueueSubmit(Q, J);
  CheckEqual(Int64(1), Int64(Q.Count), 'same path latest-wins');
  CheckTrue(HighlightQueueTake(Q, LTaken), 'take ok');
  CheckEqual(Int64(2), Int64(LTaken.JobId), 'latest wins');
  CheckFalse(HighlightQueueTake(Q, LTaken), 'empty take false');
  HighlightQueueInit(Q);
  for I := 1 to 12 do
  begin
    J.JobId := I;
    J.Path := '/f' + Chr(Ord('a') + (I mod 12)) + '.pas';
    HighlightQueueSubmit(Q, J);
  end;
  CheckEqual(Int64(8), Int64(Q.Count), 'queue bounded');
end;

{ ── highlight：文档升级真分词（pascal 有升级；shell 留首屏） ── }
procedure TestHighlightDocUpgrade;
var
  H: TEditorHighlight;
  LLines: array[0..1] of string;
  LBuf: array[0..15] of TToken;
  LN: Integer;
  LToks: TTuiTokenArray;
begin
  LLines[0] := 'procedure Run;';
  LLines[1] := 'begin end;';
  H := TEditorHighlight.Create(lgPascal);
  try
    CheckTrue(H.HasDocUpgrade, 'pascal has doc upgrade');
    H.SetLines(LLines);
    CheckTrue(H.UpgradeToLine(1) >= 2, 'upgrade cleans lines');
    LN := H.UpgradeTokens(0, @LBuf[0], 16);
    CheckTrue(LN > 0, 'doc tokens non-empty');
    CheckTrue(LBuf[0].Kind = nextpas.core.tui.widget.syntax.tkKeyword, 'procedure keyword via doc');
  finally
    H.Free;
  end;
  H := TEditorHighlight.Create(lgShell);
  try
    CheckFalse(H.HasDocUpgrade, 'shell keeps first paint');
    H.SetLines(LLines);
    LToks := H.FirstPaintTokens(0);
    CheckTrue(System.Length(LToks) > 0, 'first paint non-empty');
  finally
    H.Free;
  end;
end;

{ ── highlight：语言裁决（toml 对位 TToml；yaml 出局留首屏，反哺 DQ6） ── }
procedure TestHighlightLangAdjudication;
var
  LH: IHighlighter;
  H: TEditorHighlight;
  LLines: array[0..1] of string;
  LBuf: array[0..15] of TToken;
  LToks: TTuiTokenArray;
begin
  LH := EditorHighlighterFor(lgToml);
  CheckTrue(LH <> nil, 'toml highlighter wired');
  CheckTrue(LH.LangId = 'toml', 'toml lang id');
  CheckTrue(EditorHighlighterFor(lgYaml) = nil,
    'yaml adjudicated: first paint only');
  CheckTrue(EditorHighlighterFor(lgShell) = nil, 'shell stays first paint');
  LLines[0] := 'name = "code888"';
  LLines[1] := 'port = 8080';
  H := TEditorHighlight.Create(lgToml);
  try
    CheckTrue(H.HasDocUpgrade, 'toml has doc upgrade');
    H.SetLines(LLines);
    CheckTrue(H.UpgradeToLine(1) >= 2, 'toml upgrades lines');
    CheckTrue(H.UpgradeTokens(0, @LBuf[0], 16) > 0, 'toml doc tokens non-empty');
    CheckTrue(LBuf[0].Kind = nextpas.core.tui.widget.syntax.tkKeyword,
      'toml key via doc');
  finally
    H.Free;
  end;
  H := TEditorHighlight.Create(lgYaml);
  try
    CheckFalse(H.HasDocUpgrade, 'yaml keeps first paint (no upgrade)');
    H.SetLines(LLines);
    LToks := H.FirstPaintTokens(0);
    CheckTrue(System.Length(LToks) > 0, 'yaml first paint non-empty');
  finally
    H.Free;
  end;
end;

{ ── highlight：跨行块内保（clean 区间内 TLineState 跨行携带；首屏侧
   逐行无状态见 test_syntax 无状态腿） ── }
procedure TestHighlightCrossLineBlock;
var
  H: TEditorHighlight;
  LLines: array[0..2] of string;
  LBuf: array[0..15] of TToken;
begin
  LLines[0] := '{ block';
  LLines[1] := 'still comment';
  LLines[2] := '} end;';
  H := TEditorHighlight.Create(lgPascal);
  try
    H.SetLines(LLines);
    CheckTrue(H.UpgradeToLine(2) >= 3, 'upgrade cleans block lines');
    CheckTrue(H.UpgradeTokens(1, @LBuf[0], 16) > 0, 'mid block tokens');
    CheckTrue(LBuf[0].Kind = nextpas.core.tui.widget.syntax.tkComment,
      'block comment state carried within clean run');
  finally
    H.Free;
  end;
end;

{ 空行升级：GetLine 对空行回 nil/0，core 分词不得崩溃，空行零 token }
procedure TestHighlightEmptyLine;
var
  H: TEditorHighlight;
  LLines: array[0..2] of string;
  LBuf: array[0..15] of TToken;
begin
  LLines[0] := 'procedure Run;';
  LLines[1] := '';
  LLines[2] := 'end;';
  H := TEditorHighlight.Create(lgPascal);
  try
    H.SetLines(LLines);
    CheckTrue(H.UpgradeToLine(2) >= 3, 'upgrade crosses empty line');
    CheckEqual(Int64(0), Int64(H.UpgradeTokens(1, @LBuf[0], 16)),
      'empty line zero tokens');
  finally
    H.Free;
  end;
end;

{ ── paste：阈值 + 占位形状 + 展开 + 缺席 ── }
procedure TestPastePlaceholder;
var
  LNew: string;
begin
  CheckFalse(PasteNeedsPlaceholder(100), 'small direct');
  CheckTrue(PasteNeedsPlaceholder(CODE888_TUI_PASTE_PLACEHOLDER_MIN_BYTES),
    'threshold placeholders');
  CheckTrue(PastePlaceholderText(5000, 3) = '[Pasted 5000 chars](#3)',
    'placeholder shape');
  CheckTrue(PasteExpand('ab[Pasted 5 chars](#1)cd', '[Pasted 5 chars](#1)',
    'HELLO', LNew), 'expand ok');
  CheckTrue(LNew = 'abHELLOcd', 'expand splices');
  CheckFalse(PasteExpand('abc', '[Pasted 5 chars](#1)', 'HELLO', LNew),
    'absent placeholder false');
end;

{ ── 真实文件往返：open real file → plan edit → save → re-read ── }
procedure TestRealFileRoundtrip;
var
  LDir, LPath, LText, LNew: string;
  LPlan: TEditPlan;
  LDelta: TEditDelta;
  LOut: TEditPlanOutcome;
  LErr: TEditPlanError;
begin
  LDir := PathJoin2(GetTempDir, 'code888-test-editor');
  LPath := PathJoin2(LDir, 'roundtrip.pas');
  ForceDirectories(LDir);
  WriteFileText(LPath, 'procedure Run;' + #10 + 'begin end;' + #10);
  try
    LText := ReadFileText(LPath);
    CheckTrue(FileOpenCheck(System.Length(LText), FileHasNul(LText), True) =
      fovOk, 'roundtrip opens');
    LPlan := EditPlanForReplace(0, 9, 'procedure', 'function', -1, 11, 1);
    CheckTrue(EditPlanApply(LPlan, LText, 11, 1, 0, LNew, LDelta, LOut,
      LErr), 'roundtrip edits');
    WriteFileText(LPath, LNew);
    LText := ReadFileText(LPath);
    CheckTrue(System.Pos('function Run;', LText) = 1, 'roundtrip saved');
  finally
    try
      DeleteFile(LPath);
    except
    end;
  end;
end;

begin
  T := TTestSuite.Create('tui editor (E-EDITOR)');
  T.Test('plan apply + delta + outcome', @TestPlanApply);
  T.Test('plan rejects stale/range/mismatch/cursor', @TestPlanRejects);
  T.Test('plan outcome kinds', @TestPlanOutcomeKinds);
  T.Test('atomic expand', @TestAtomicExpand);
  T.Test('undo batching/group/redo', @TestUndoBatching);
  T.Test('undo depth cap', @TestUndoCap);
  T.Test('file open gate', @TestFileOpenGate);
  T.Test('file bom strip', @TestFileBom);
  T.Test('file dirty machine', @TestFileDirtyMachine);
  T.Test('external fallback matrix', @TestExternalFallback);
  T.Test('highlight caps/jobs/queue', @TestHighlightCapsAndJobs);
  T.Test('highlight doc upgrade', @TestHighlightDocUpgrade);
  T.Test('highlight empty line nil path', @TestHighlightEmptyLine);
  T.Test('highlight lang adjudication (toml in / yaml out)',
    @TestHighlightLangAdjudication);
  T.Test('highlight cross-line block state', @TestHighlightCrossLineBlock);
  T.Test('paste placeholder + expand', @TestPastePlaceholder);
  T.Test('real file roundtrip', @TestRealFileRoundtrip);

  if not T.Run then
    Halt(1);
end.
