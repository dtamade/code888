program test_editor;

{ E-EDITOR E-T7 — 编辑器门测：plan/undo/file/highlight/paste 纯面 +
  真实文件往返（open real file → plan edit → save → re-read）。
  E-EDITOR2 E2-T1 — filestate 编辑态机纯面（打开裁决 / 归一 / 行切分 / 页顶
  跟随 / 键路决策 / 保存生命周期 / 升级泵）+ 升级 token 消费
  （TuiEditorLineTokens）+ 真装配链（文件窗 Enter → efFileOpen → loop 窄口
  读回 → 编辑面在场 → 渲染 / 保存 / 外部编辑 / Esc 回树页）经
  TFakeRuntimePort 全真源（CONTRACT §E1.7 验收面）。
  R25 — 异步保存（写盘移出 TUI 线程）：装配腿入队即 saving → 逐拍交付回
  clean；退出排空顺序（写完先于窄口 Quit）；真盘全链（作业线程 → shipped
  写面单源 → 真文件 ≥243KB，覆写腿含存在分支）。
  失败即 Halt(1)。失败形状自证：拒绝类用例断言 False 路径（红触发可复现）。 }

{$I nextpas.core.settings.inc}

uses
  nextpas.core.thread.init,
  nextpas.core.test,
  nextpas.core.fs,
  nextpas.core.os.env,
  nextpas.core.path,
  nextpas.core.time,
  nextpas.core.text.lineindex,
  nextpas.core.tui.base,
  nextpas.core.tui.buffer,
  nextpas.core.tui.cell,
  nextpas.core.tui.event,
  nextpas.core.tui.widget.syntax,
  code888.version,
  code888.tui.syntax,
  code888.tui.port,
  code888.tui.app,
  code888.tui.theme,
  code888.tui.session,
  code888.tui.session.editor,
  code888.tui.render,
  code888.tui.loop,
  code888.tui.editor.plan,
  code888.tui.editor.undo,
  code888.tui.editor.doc,
  code888.tui.editor.highlight,
  code888.tui.editor.filestate,
  code888.tui.editor.paste,
  tuitest.fakeport,
  tuitest.rowasstring;

var
  T: TTestSuite;

type
  { E2-T1 装配腿 cracker：只开 HandleEvent/OnTick 可见性（与 test_loop 同形，
    不重实现分派逻辑——真分派仍走 inherited）。 }
  TEditorLoopCracker = class(TuiAppLoop)
  public
    procedure FireEvent(const Ev: TEvent);
    procedure FireTick;
  end;

procedure TEditorLoopCracker.FireEvent(const Ev: TEvent);
begin
  inherited HandleEvent(Ev);
end;

procedure TEditorLoopCracker.FireTick;
begin
  inherited OnTick;
end;

const
  { R25 保存交付等待预算：tx1ms 让步 × 拍数（写盘作业在测试注入下最多
    数十毫秒；2000 拍是宽裕上界，超时即判红）。 }
  kSaveWaitTicks = 2000;

{ R25 保存交付等待（真 loop 逐拍走 OnTick 交付缝）：编辑页在 saving 即继续
  泵，离开 saving（clean/saveFailed）即 True；面不在场（-1）无保存可等亦
  True。超时 False 由调用方判红。 }
function PumpEditorSaveToClean(ALp: TEditorLoopCracker;
  ASess: TuiSession): Boolean;
var
  I: Integer;
begin
  for I := 0 to kSaveWaitTicks - 1 do
  begin
    if ASess.EditorDirtyKind <> Ord(fdsSaving) then
      Exit(True);
    ALp.FireTick;
    if ASess.EditorDirtyKind <> Ord(fdsSaving) then
      Exit(True);
    MsSleep(1);
  end;
  Result := False;
end;

type
  { 行文本数组（core 行表物化结果；仅测试本地使用） }
  TLineTexts = array of string;

  { 行提供者（升级面 W2a 形：宿主供指针，升级机不持行文本）。测试侧用 core
    行表 + 文本镜像实现——与 filestate `GetLineP` 同形，避免测试自造第二套
    行模型（口径变化自动跟随 core）。 }
  TTestLines = class
  private
    FText: string;
    FStarts: TLineStarts;
  public
    procedure SetText(const AText: string);
    function Text: string;
    function LineCount: Integer;
    procedure GetLine(LineIndex: Integer; out P: PAnsiChar; out Len: Integer);
    function LineOf(AIndex: Integer): string;
  end;

procedure TTestLines.SetText(const AText: string);
begin
  FText := AText;
  LineIndexBuildEditor(FText, FStarts);   { caret 模型：行数 = 1 + #10 数 }
end;

function TTestLines.Text: string;
begin
  Result := FText;
end;

function TTestLines.LineCount: Integer;
begin
  Result := System.Length(FStarts);
end;

procedure TTestLines.GetLine(LineIndex: Integer; out P: PAnsiChar;
  out Len: Integer);
var
  LStart, LLen: SizeUInt;
begin
  P := nil;
  Len := 0;
  if not LineRangeOf(FText, FStarts, UInt32(LineIndex) + 1, LStart, LLen) then
    Exit;
  if LLen > 0 then
    P := @FText[SizeInt(LStart) + 1];
  Len := Integer(LLen);
end;

function TTestLines.LineOf(AIndex: Integer): string;
var
  LStart, LLen: SizeUInt;
begin
  Result := '';
  if not LineRangeOf(FText, FStarts, UInt32(AIndex) + 1, LStart, LLen) then
    Exit;
  if LLen > 0 then
    Result := System.Copy(FText, SizeInt(LStart) + 1, SizeInt(LLen));
end;

{ 整数 → 文本（诊断行文用；本仓无共享 IToS，测试本地单源） }
function IToS(AValue: Integer): string;
begin
  System.Str(AValue, Result);
end;

{ 文本 → 行文本（core 行表物化；测试侧对 facade 的薄封装，不写第二套切分器） }
function TextToLines(const AText: string): TLineTexts;
var
  LStarts: TLineStarts;
  I: Integer;
  LStart, LLen: SizeUInt;
begin
  Result := nil;
  LineIndexBuildEditor(AText, LStarts);
  System.SetLength(Result, System.Length(LStarts));
  for I := 0 to System.Length(LStarts) - 1 do
    if LineRangeOf(AText, LStarts, UInt32(I) + 1, LStart, LLen) and (LLen > 0)
    then
      Result[I] := System.Copy(AText, SizeInt(LStart) + 1, SizeInt(LLen));
end;

{ 生效页行表差分（W2a 红→绿判据）：app 行表必须逐行等于 core 行表对
  **当前 buffer 文本**的重建——唯一权威是运行中的 buffer，不是测试预期值。 }
function RowTableMatchesBuffer(LEd: TEditorFile; out AWhy: string): Boolean;
var
  LText: string;
  LStarts: TLineStarts;
  LRow: Integer;
  LStart, LLen: SizeUInt;
  LWant: string;
begin
  AWhy := '';
  LText := LEd.EditorContent;
  LineIndexBuildEditor(LText, LStarts);
  if System.Length(LStarts) <> LEd.LineCount then
  begin
    AWhy := 'row count ' + IToS(LEd.LineCount) + ' vs core ' +
      IToS(System.Length(LStarts));
    Exit(False);
  end;
  for LRow := 0 to System.Length(LStarts) - 1 do
  begin
    LWant := '';
    if LineRangeOf(LText, LStarts, UInt32(LRow) + 1, LStart, LLen) and
      (LLen > 0) then
      LWant := System.Copy(LText, SizeInt(LStart) + 1, SizeInt(LLen));
    if LEd.LineText(LRow) <> LWant then
    begin
      AWhy := 'row ' + IToS(LRow) + ' differs';
      Exit(False);
    end;
  end;
  Result := True;
end;

{ 本帧光标行（与渲染面同源走法：buffer `CursorRowCol` 一次取行）。测试不手填
  行号——手填会把「页顶跟随」测成常量比对，测不到真光标。 }
function CaretRowOf(LEd: TEditorFile): Integer;
var
  LCol: Integer;
begin
  Result := -1;
  LEd.Editor.CursorRowCol(Result, LCol);
end;

{ 整帧渲染取文本（装配腿断言渲染消费面：编辑页头/正文/脚真落格）。 }
function RenderJoined(ASess: TuiSession; AWidth, AHeight: Integer): string;
var
  LB: TBuffer;
  I: Integer;
begin
  Result := '';
  LB := TBuffer.CreateFilled(TRect.Make(0, 0, AWidth, AHeight),
    TCell(CELL_EMPTY));
  try
    ASess.Render(LB);
    for I := 0 to AHeight - 1 do
      Result := Result + RowAsString(LB, I);
  finally
    LB.Free;
  end;
end;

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
  LProv: TTestLines;
  LBuf: array[0..15] of TToken;
  LN: Integer;
  LShell: TTuiTokenArray;
begin
  LProv := TTestLines.Create;
  try
    LProv.SetText('procedure Run;'#10'begin end;');
    H := TEditorHighlight.Create(lgPascal, @LProv.GetLine, LProv.LineCount);
    try
      CheckTrue(H.HasDocUpgrade, 'pascal has doc upgrade');
      CheckEqual(Int64(2), Int64(H.LineCount), 'doc mirrors provider rows');
      CheckTrue(H.UpgradeToLine(1) >= 2, 'upgrade cleans lines');
      LN := H.UpgradeTokens(0, @LBuf[0], 16);
      CheckTrue(LN > 0, 'doc tokens non-empty');
      CheckTrue(LBuf[0].Kind = nextpas.core.tui.widget.syntax.tkKeyword, 'procedure keyword via doc');
    finally
      H.Free;
    end;
    { 无核心现货语言（shell）：不建文档域 —— 升级面三径全零，首屏行级走
      TokenizeLine（渲染面回落路由见 TestRenderEditorTokens） }
    H := TEditorHighlight.Create(lgShell, @LProv.GetLine, LProv.LineCount);
    try
      CheckFalse(H.HasDocUpgrade, 'shell keeps first paint');
      CheckEqual(Int64(0), Int64(H.LineCount), 'shell has no doc rows');
      CheckEqual(Int64(0), Int64(H.UpgradeToLine(1)), 'shell upgrade no-op');
      CheckEqual(Int64(0), Int64(H.UpgradeTokens(0, @LBuf[0], 16)),
        'shell doc tokens empty');
    finally
      H.Free;
    end;
    LShell := TokenizeLine('echo hi', lgShell);
    CheckTrue(System.Length(LShell) > 0, 'shell first paint non-empty');
  finally
    LProv.Free;
  end;
end;

{ ── highlight：语言裁决（toml 对位 TToml；yaml 出局留首屏，反哺 DQ6） ── }
procedure TestHighlightLangAdjudication;
var
  LH: IHighlighter;
  H: TEditorHighlight;
  LProv: TTestLines;
  LBuf: array[0..15] of TToken;
  LYaml: TTuiTokenArray;
begin
  LH := EditorHighlighterFor(lgToml);
  CheckTrue(LH <> nil, 'toml highlighter wired');
  CheckTrue(LH.LangId = 'toml', 'toml lang id');
  CheckTrue(EditorHighlighterFor(lgYaml) = nil,
    'yaml adjudicated: first paint only');
  CheckTrue(EditorHighlighterFor(lgShell) = nil, 'shell stays first paint');
  LProv := TTestLines.Create;
  try
    LProv.SetText('name = "code888"'#10'port = 8080');
    H := TEditorHighlight.Create(lgToml, @LProv.GetLine, LProv.LineCount);
    try
      CheckTrue(H.HasDocUpgrade, 'toml has doc upgrade');
      CheckTrue(H.UpgradeToLine(1) >= 2, 'toml upgrades lines');
      CheckTrue(H.UpgradeTokens(0, @LBuf[0], 16) > 0, 'toml doc tokens non-empty');
      CheckTrue(LBuf[0].Kind = nextpas.core.tui.widget.syntax.tkKeyword,
        'toml key via doc');
    finally
      H.Free;
    end;
    H := TEditorHighlight.Create(lgYaml, @LProv.GetLine, LProv.LineCount);
    try
      CheckFalse(H.HasDocUpgrade, 'yaml keeps first paint (no upgrade)');
      CheckEqual(Int64(0), Int64(H.UpgradeToLine(0)), 'yaml upgrade no-op');
    finally
      H.Free;
    end;
    LYaml := TokenizeLine('name = "code888"', lgYaml);
    CheckTrue(System.Length(LYaml) > 0, 'yaml first paint non-empty');
  finally
    LProv.Free;
  end;
end;

{ ── highlight：跨行块内保（clean 区间内 TLineState 跨行携带；首屏侧
   逐行无状态见 test_syntax 无状态腿） ── }
procedure TestHighlightCrossLineBlock;
var
  H: TEditorHighlight;
  LProv: TTestLines;
  LBuf: array[0..15] of TToken;
begin
  LProv := TTestLines.Create;
  try
    LProv.SetText('{ block'#10'still comment'#10'} end;');
    H := TEditorHighlight.Create(lgPascal, @LProv.GetLine, LProv.LineCount);
    try
      CheckTrue(H.UpgradeToLine(2) >= 3, 'upgrade cleans block lines');
      CheckTrue(H.UpgradeTokens(1, @LBuf[0], 16) > 0, 'mid block tokens');
      CheckTrue(LBuf[0].Kind = nextpas.core.tui.widget.syntax.tkComment,
        'block comment state carried within clean run');
    finally
      H.Free;
    end;
  finally
    LProv.Free;
  end;
end;

{ 空行升级：GetLine 对空行回 nil/0，core 分词不得崩溃，空行零 token }
procedure TestHighlightEmptyLine;
var
  H: TEditorHighlight;
  LProv: TTestLines;
  LBuf: array[0..15] of TToken;
begin
  LProv := TTestLines.Create;
  try
    LProv.SetText('procedure Run;'#10#10'end;');
    CheckEqual(Int64(3), Int64(LProv.LineCount), 'provider rows (empty tail kept)');
    H := TEditorHighlight.Create(lgPascal, @LProv.GetLine, LProv.LineCount);
    try
      CheckTrue(H.UpgradeToLine(2) >= 3, 'upgrade crosses empty line');
      CheckEqual(Int64(0), Int64(H.UpgradeTokens(1, @LBuf[0], 16)),
        'empty line zero tokens');
    finally
      H.Free;
    end;
  finally
    LProv.Free;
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

{ ══════ E-EDITOR2 E2-T1（CONTRACT §E1.3 / §E1.4 / §E1.5 验收面） ══════ }

{ ── 打开裁决四态（桥只报事实；verdict 与 editor.doc.FileOpenCheck 单源） ── }
procedure TestFilestateVerdict;
const
  kBig = Int64(CODE888_TUI_FILE_MAX_BYTES) + 1;
begin
  CheckTrue(EditorOpenVerdictOf(tfrOk, 5, 5, False, True) = eovOk,
    'verdict ok at cap edge');
  CheckTrue(EditorOpenVerdictOf(tfrOk, 10, 5, False, True) = eovOverCap,
    'verdict byte len over cap');
  CheckTrue(EditorOpenVerdictOf(tfrTooLarge, 10, 999999, False, True) =
    eovOverCap, 'verdict too-large status precedence');
  CheckTrue(EditorOpenVerdictOf(tfrNotFound, 0, 0, False, True) = eovIoError,
    'verdict not-found -> io');
  CheckTrue(EditorOpenVerdictOf(tfrIoError, 0, 0, False, True) = eovIoError,
    'verdict io error -> io');
  CheckTrue(EditorOpenVerdictOf(tfrOk, 3, 8, True, True) = eovBinary,
    'verdict nul -> binary');
  CheckTrue(EditorOpenVerdictOf(tfrOk, 3, 8, False, False) = eovBadEncoding,
    'verdict non-utf8 -> bad encoding');
  CheckTrue(EditorOpenVerdictOf(tfrOk, kBig, kBig + 100, False, True) =
    eovOverCap, 'verdict version cap still holds');
end;

{ ── 归一：BOM 剥离 + CRLF/CR → LF（保存写 LF；保真不在 T1） ── }
procedure TestFilestateNormalize;
var
  LOut: string;
begin
  CheckFalse(EditorTextNormalize('a'#10'b', LOut), 'lf only not normalized');
  CheckTrue(LOut = 'a'#10'b', 'lf kept');
  CheckTrue(EditorTextNormalize('a'#13#10'b', LOut), 'crlf normalized');
  CheckTrue(LOut = 'a'#10'b', 'crlf -> lf');
  CheckTrue(EditorTextNormalize('a'#13'b', LOut), 'cr normalized');
  CheckTrue(LOut = 'a'#10'b', 'cr -> lf');
  CheckTrue(EditorTextNormalize('a'#13#13'b', LOut), 'crcr normalized');
  CheckTrue(LOut = 'a'#10#10'b', 'crcr -> lflf');
  CheckTrue(EditorTextNormalize(#$EF#$BB#$BF'abc', LOut), 'bom normalized');
  CheckTrue(LOut = 'abc', 'bom stripped');
  CheckTrue(EditorTextNormalize(#$EF#$BB#$BF'a'#13#10'b', LOut),
    'bom+crlf normalized');
  CheckTrue(LOut = 'a'#10'b', 'bom+crlf out');
  CheckFalse(EditorTextNormalize('', LOut), 'empty not normalized');
  CheckTrue(LOut = '', 'empty kept');
end;

{ ── 行表（core 行表 facade 物化；**caret 模型**：行数 = 1 + #10 数，末换行
   产空尾行，与 buffer `LineCount`/`CursorRow` 同形）+ 头行（截断单源） ── }
procedure TestFilestateRowTableHeader;
var
  LLines: TLineTexts;
begin
  LLines := TextToLines('');
  CheckEqual(Int64(1), Int64(System.Length(LLines)), 'empty -> one line');
  CheckTrue(LLines[0] = '', 'empty line text');
  LLines := TextToLines('a'#10);
  CheckEqual(Int64(2), Int64(System.Length(LLines)),
    'trailing lf keeps empty tail row (caret model)');
  CheckTrue(LLines[0] = 'a', 'trailing lf line');
  CheckTrue(LLines[1] = '', 'trailing lf tail empty');
  LLines := TextToLines('a'#10#10);
  CheckEqual(Int64(3), Int64(System.Length(LLines)), 'double lf count');
  CheckTrue(LLines[1] = '', 'double lf blank line');
  LLines := TextToLines('x'#10'y'#10'z');
  CheckEqual(Int64(3), Int64(System.Length(LLines)), 'three lines');
  CheckTrue(LLines[0] + #10 + LLines[1] + #10 + LLines[2] = 'x'#10'y'#10'z',
    'join roundtrip');
  CheckTrue(EditorHeaderText('f.txt', ' ●', 0, 10, 80) = 'f.txt ● 1/10',
    'header 1-based');
  CheckTrue(EditorHeaderText('f.txt', ' ●', 2, 10, 80) = 'f.txt ● 3/10',
    'header cursor row 1-based');
  CheckTrue(EditorHeaderText('f.txt', ' ●', 0, 10, 5) = 'f.txt',
    'header head truncation');
  CheckTrue(EditorHeaderText('f.txt', ' ●', 0, 10, 0) = '',
    'header width 0 empty');
  CheckTrue(EditorHeaderText('f.txt', '', 0, 10, 80) = 'f.txt 1/10',
    'header clean mark');
end;

{ ── 页顶跟随：纯函数单源 + 态机唯一写点（§E1.3 补注） ── }
procedure TestFilestatePageTop;
var
  LEd: TEditorFile;
  LText: string;
  I: Integer;
begin
  CheckEqual(Int64(3), Int64(EditorPageTop(5, 3, 5)), 'inside window keeps top');
  CheckEqual(Int64(5), Int64(EditorPageTop(5, 8, 5)), 'above window follows up');
  CheckEqual(Int64(2), Int64(EditorPageTop(6, 0, 5)),
    'below window follows down');
  CheckEqual(Int64(0), Int64(EditorPageTop(9, 0, 0)), 'zero rows keeps top');
  CheckEqual(Int64(0), Int64(EditorPageTop(0, -4, 5)), 'negative top clamps');
  CheckEqual(Int64(6), Int64(EditorPageTop(6, 0, 1)), 'single row window');
  LText := '';
  for I := 1 to 20 do
    LText := LText + 'x'#10;
  if LText <> '' then
    System.Delete(LText, System.Length(LText), 1);
  LEd := TEditorFile.Create;
  try
    LEd.Open('page.pas', LText, lgPascal);
    CheckEqual(Int64(20), Int64(LEd.LineCount), 'twenty lines');
    CheckEqual(Int64(0), Int64(LEd.TopRow), 'top starts 0');
    LEd.FollowCursor(5, CaretRowOf(LEd));
    CheckEqual(Int64(0), Int64(LEd.TopRow), 'cursor at 0 keeps top');
    for I := 1 to 7 do
      LEd.KeyOp(KeyCodeEvent(kcDown, []).Key);
    CheckEqual(Int64(7), Int64(CaretRowOf(LEd)), 'caret walked to row 7');
    LEd.FollowCursor(5, CaretRowOf(LEd));
    CheckEqual(Int64(3), Int64(LEd.TopRow), 'cursor 7 -> top 3');
    for I := 1 to 6 do
      LEd.KeyOp(KeyCodeEvent(kcDown, []).Key);
    CheckEqual(Int64(13), Int64(CaretRowOf(LEd)), 'caret walked to row 13');
    LEd.FollowCursor(5, CaretRowOf(LEd));
    CheckEqual(Int64(9), Int64(LEd.TopRow), 'cursor 13 -> top 9');
    for I := 1 to 12 do
      LEd.KeyOp(KeyCodeEvent(kcUp, []).Key);
    CheckEqual(Int64(1), Int64(CaretRowOf(LEd)), 'caret walked back to row 1');
    LEd.FollowCursor(5, CaretRowOf(LEd));
    CheckEqual(Int64(1), Int64(LEd.TopRow), 'cursor 1 -> top back in window');
    for I := 1 to 40 do
      LEd.KeyOp(KeyCodeEvent(kcDown, []).Key);
    CheckEqual(Int64(19), Int64(CaretRowOf(LEd)), 'caret clamped to last row');
    LEd.FollowCursor(5, CaretRowOf(LEd));
    CheckEqual(Int64(15), Int64(LEd.TopRow), 'last line clamps to max top');
    LEd.ClampTop(25);
    CheckEqual(Int64(0), Int64(LEd.TopRow), 'taller window clamps top to 0');
  finally
    LEd.Free;
  end;
end;

{ ── 打开/关闭 + 行表 + 升级面在场 ── }
procedure TestFilestateOpenClose;
var
  LEd: TEditorFile;
begin
  LEd := TEditorFile.Create;
  try
    CheckFalse(LEd.Open('', 'x', lgPascal), 'empty path refused');
    CheckFalse(LEd.IsOpen, 'refused open stays closed');
    CheckTrue(LEd.KeyOp(KeyCharEvent(Ord('x'), []).Key) = ekoPass,
      'closed page passes keys');
    CheckTrue(LEd.Open('p.pas', 'a'#10'b'#10, lgPascal), 'open ok');
    CheckTrue(LEd.IsOpen, 'is open');
    CheckTrue(LEd.PathText = 'p.pas', 'path text');
    CheckTrue(LEd.Lang = lgPascal, 'lang');
    CheckEqual(Int64(3), Int64(LEd.LineCount),
      'line count: caret model keeps empty tail row');
    CheckTrue(LEd.LineText(0) = 'a', 'line 0');
    CheckTrue(LEd.LineText(2) = '', 'tail row empty');
    CheckTrue(LEd.LineText(3) = '', 'out of range line empty');
    CheckTrue(LEd.EditorContent = 'a'#10'b'#10, 'buffer holds text');
    CheckTrue(LEd.Editor <> nil, 'buffer present');
    CheckTrue(LEd.DirtyFlag = fdsClean, 'clean after open');
    CheckTrue(LEd.DirtyMark = '', 'clean mark empty');
    CheckTrue(LEd.HasUpgrade, 'upgrade plane present (pascal + caps ok)');
    CheckTrue(LEd.Highlight <> nil, 'highlight object present');
    CheckTrue(LEd.Highlight.Lang = lgPascal, 'highlight lang');
    CheckEqual(Int64(3), Int64(LEd.Highlight.LineCount),
      'doc row mirror = row table at open');
    CheckEqual(Int64(-1), Int64(LEd.Frontier), 'frontier -1 after open');
    CheckTrue(LEd.HighlightActive, 'highlight active after open');
    CheckEqual(Int64(0), Int64(LEd.QueuePtr^.Count), 'queue empty after open');
    LEd.Close;
    CheckFalse(LEd.IsOpen, 'closed');
    CheckFalse(LEd.HasUpgrade, 'upgrade plane gone after close');
    CheckTrue(LEd.Highlight = nil, 'highlight nil after close');
    CheckTrue(LEd.DirtyMark = '', 'mark empty after close');
    CheckEqual(Int64(0), Int64(LEd.LineCount), 'line count 0 after close');
    CheckTrue(LEd.EditorContent = '', 'buffer gone after close');
  finally
    LEd.Free;
  end;
end;

{ ── 键路决策（§E1.5 表 + §E1.6 委派边界）与编辑落账 ── }
procedure TestFilestateKeys;
var
  LEd: TEditorFile;
  LWhy: string;
begin
  LEd := TEditorFile.Create;
  try
    LEd.Open('k.txt', 'ab'#10'cd', lgPascal);
    CheckTrue(LEd.KeyOp(KeyCharEvent(Ord('a'), [kmCtrl]).Key) = ekoConsumed,
      'ctrl+a consumed');
    CheckTrue(LEd.Editor.HasSelection, 'ctrl+a selects all');
    CheckTrue(LEd.KeyOp(KeyCharEvent(Ord('C'), [kmCtrl]).Key) = ekoConsumed,
      'ctrl+C consumed (upper case)');
    CheckTrue(LEd.DirtyFlag = fdsClean, 'ctrl+a/c stay clean');
    CheckTrue(LEd.KeyOp(KeyCodeEvent(kcLeft, []).Key) = ekoConsumed,
      'left consumed');
    CheckTrue(LEd.DirtyFlag = fdsClean, 'movement stays clean');
    { 未认领 Ctrl+字母不委派（core 未认领者会 InsertChar 进 buffer，§E1.6） }
    CheckTrue(LEd.KeyOp(KeyCharEvent(Ord('p'), [kmCtrl]).Key) = ekoConsumed,
      'ctrl+p consumed without delegation');
    CheckTrue(LEd.EditorContent = 'ab'#10'cd', 'ctrl+p leaves text');
    CheckTrue(LEd.DirtyFlag = fdsClean, 'ctrl+p stays clean');
    CheckTrue(LEd.KeyOp(KeyCharEvent(Ord('x'), [kmAlt]).Key) = ekoConsumed,
      'alt+char consumed without delegation');
    CheckTrue(LEd.EditorContent = 'ab'#10'cd', 'alt+char leaves text');
    { Ctrl+S / Ctrl+E 先于 buffer 拦截（§E1.5 两 effect） }
    CheckTrue(LEd.KeyOp(KeyCharEvent(Ord('s'), [kmCtrl]).Key) = ekoNeedSave,
      'ctrl+s -> need save');
    CheckTrue(LEd.EditorContent = 'ab'#10'cd', 'ctrl+s not inserted');
    CheckTrue(LEd.KeyOp(KeyCharEvent(Ord('E'), [kmCtrl]).Key) = ekoNeedExternal,
      'ctrl+E -> need external');
    CheckTrue(LEd.EditorContent = 'ab'#10'cd', 'ctrl+e not inserted');
    { Tab 现状 no-op（core 无 kcTab 支且 InsertChar 拒 <32） }
    CheckTrue(LEd.KeyOp(KeyCodeEvent(kcTab, []).Key) = ekoConsumed,
      'tab consumed');
    CheckTrue(LEd.EditorContent = 'ab'#10'cd', 'tab no-op');
    CheckTrue(LEd.DirtyFlag = fdsClean, 'tab stays clean');
    { 其余键（含 Alt+PgUp/Dn 切页）编辑页一律吞，不留半可见态 }
    CheckTrue(LEd.KeyOp(KeyCodeEvent(kcPageUp, [kmAlt]).Key) = ekoConsumed,
      'alt+pgup swallowed by editor page');
    CheckTrue(LEd.KeyOp(KeyCodeEvent(kcEsc, []).Key) = ekoClose,
      'esc clean closes at once');
  finally
    LEd.Free;
  end;
  LEd := TEditorFile.Create;
  try
    LEd.Open('k2.txt', 'a'#10'b'#10'c', lgPascal);
    CheckTrue(LEd.KeyOp(KeyCharEvent(Ord('q'), []).Key) = ekoConsumed,
      'char consumed');
    CheckTrue(LEd.EditorContent = 'qa'#10'b'#10'c', 'char inserted at caret');
    CheckTrue(LEd.DirtyFlag = fdsDirty, 'char -> dirty');
    CheckTrue(LEd.DirtyMark = ' ●', 'dirty mark');
    CheckEqual(Int64(3), Int64(LEd.LineCount),
      'line table tracks edit (incremental splice, not rebuild)');
    CheckTrue(LEd.LineText(0) = 'qa', 'line table sees edit');
    CheckEqual(Int64(3), Int64(LEd.Highlight.LineCount),
      'doc row mirror tracks edit');
    CheckTrue(RowTableMatchesBuffer(LEd, LWhy),
      'row table == core rebuild after typing (' + LWhy + ')');
    CheckEqual(Int64(-1), Int64(LEd.Frontier),
      'typing pulls frontier back to edited row');
    CheckTrue(LEd.HighlightActive, 'typing keeps pump debt');
    CheckTrue(LEd.KeyOp(KeyCodeEvent(kcEnter, []).Key) = ekoConsumed,
      'enter consumed');
    CheckEqual(Int64(4), Int64(LEd.LineCount), 'enter adds line');
    CheckEqual(Int64(4), Int64(LEd.Highlight.LineCount),
      'doc mirror tracks enter');
    CheckTrue(RowTableMatchesBuffer(LEd, LWhy),
      'row table == core rebuild after enter (' + LWhy + ')');
    CheckTrue(LEd.KeyOp(KeyCodeEvent(kcEsc, []).Key) = ekoConsumed,
      'esc dirty first press arms');
    CheckTrue(LEd.NoteText <> '', 'discard hint noted');
    CheckTrue(LEd.KeyOp(KeyCharEvent(Ord('m'), []).Key) = ekoConsumed,
      'typing disarms');
    CheckTrue(LEd.KeyOp(KeyCodeEvent(kcEsc, []).Key) = ekoConsumed,
      'esc re-arms after typing');
    CheckTrue(LEd.KeyOp(KeyCodeEvent(kcEsc, []).Key) = ekoClose,
      'second esc closes');
  finally
    LEd.Free;
  end;
end;

{ ── 保存生命周期（存中编辑 pending / 失败保留）+ 外部编辑写回单源 ── }
procedure TestFilestateSave;
var
  LEd: TEditorFile;
  LPath, LText: string;
begin
  LEd := TEditorFile.Create;
  try
    LEd.Open('s.txt', 'hello', lgPascal);
    CheckFalse(LEd.SaveBegin(LPath, LText), 'save clean -> False');
    CheckTrue(LPath = '', 'clean save path empty');
    CheckTrue(LText = '', 'clean save text empty');
    LEd.SaveFinished(True, 'ignored');
    CheckTrue(LEd.DirtyFlag = fdsClean, 'stray finish ignored while clean');
    LEd.KeyOp(KeyCharEvent(Ord('x'), []).Key);
    CheckTrue(LEd.SaveBegin(LPath, LText), 'save dirty -> True');
    CheckTrue(LPath = 's.txt', 'save path');
    CheckTrue(LText = LEd.EditorContent, 'save text = buffer');
    CheckTrue(LEd.DirtyFlag = fdsSaving, 'saving state');
    CheckTrue(LEd.DirtyMark = ' …', 'saving mark');
    CheckFalse(LEd.SaveBegin(LPath, LText), 'no re-entry while saving');
    LEd.KeyOp(KeyCharEvent(Ord('y'), []).Key);
    CheckTrue(LEd.DirtyFlag = fdsSaving, 'edit during save keeps saving');
    LEd.SaveFinished(True, '');
    CheckTrue(LEd.DirtyFlag = fdsDirty, 'pending edit lands dirty');
    CheckTrue(LEd.DirtyMark = ' ●', 'dirty mark after pending save');
    CheckTrue(LEd.SaveBegin(LPath, LText), 'save again -> True');
    LEd.SaveFinished(False, 'save failed: disk');
    CheckTrue(LEd.DirtyFlag = fdsSaveFailed, 'failed state kept');
    CheckTrue(LEd.DirtyMark = ' !', 'failed mark');
    CheckTrue(LEd.NoteText = 'save failed: disk', 'failed note kept');
    CheckFalse(LEd.SaveBegin(LPath, LText), 'no re-entry while failed');
    { 外部编辑：只写回 buffer + 置脏（落盘仍走保存单源，§E1.6） }
    LEd.SetNote('');
    LEd.ExternalSeed(LPath, LText);
    CheckTrue(LPath = 's.txt', 'seed path');
    CheckTrue(LText = LEd.EditorContent, 'seed text = buffer');
    LEd.ApplyExternal('external'#10'text');
    CheckTrue(LEd.EditorContent = 'external'#10'text', 'external applied');
    CheckTrue(LEd.DirtyFlag = fdsDirty, 'external apply dirties');
    CheckEqual(Int64(2), Int64(LEd.LineCount), 'external line table');
  finally
    LEd.Free;
  end;
  { 面已关：保存 / 种子 / 写回三径零操作 }
  LEd := TEditorFile.Create;
  try
    LEd.Open('c.txt', 'x', lgPascal);
    LEd.Close;
    CheckFalse(LEd.SaveBegin(LPath, LText), 'closed save -> False');
    LEd.ExternalSeed(LPath, LText);
    CheckTrue(LPath = '', 'closed seed path empty');
    LEd.ApplyExternal('y');
    CheckTrue(LEd.EditorContent = '', 'closed apply no-op');
    LEd.SaveFinished(True, '');
    CheckTrue(LEd.DirtyFlag = fdsClean, 'closed finish no-op');
  finally
    LEd.Free;
  end;
end;

{ ── 升级泵：任务世代（W2a：只在 Open 递增）/ 取件五校验 / 前沿单调钳制 +
   改动行锚定的回拉 / 真实干净前缀排空 ── }
procedure TestFilestatePump;
var
  LEd: TEditorFile;
  LOld, LCand, LZero: THighlightJob;
begin
  LEd := TEditorFile.Create;
  try
    LEd.Open('pump.txt', 'a'#10'b'#10'c', lgPascal);
    CheckEqual(Int64(1), Int64(LEd.JobRec.JobId), 'job id 1 at open');
    CheckEqual(Int64(1), Int64(LEd.JobRec.Gen), 'gen 1 at open');
    CheckTrue(LEd.JobRec.Path = 'pump.txt', 'job path');
    CheckTrue(LEd.JobRec.Lang = lgPascal, 'job lang');
    LOld := LEd.JobRec;
    LZero := LOld;
    LZero.JobId := 0;
    CheckFalse(LEd.AcceptJob(LZero), 'zero job id never accepted');
    LCand := LOld;
    LCand.Gen := LCand.Gen + 1;
    CheckFalse(LEd.AcceptJob(LCand), 'stale gen dropped');
    LCand := LOld;
    LCand.Path := 'other.txt';
    CheckFalse(LEd.AcceptJob(LCand), 'other path dropped');
    CheckTrue(LEd.AcceptJob(LOld), 'current job accepted');
    LEd.AcceptAdvance(0);
    CheckEqual(Int64(0), Int64(LEd.Frontier), 'advance 0');
    LEd.AcceptAdvance(-3);
    CheckEqual(Int64(0), Int64(LEd.Frontier), 'advance monotone (no retreat)');
    LEd.AcceptAdvance(99);
    CheckEqual(Int64(2), Int64(LEd.Frontier), 'advance clamps to last line');
    CheckFalse(LEd.HighlightActive, 'no debt at last line');
    { 改动行 0 编辑：世代**不动**（W2a 任务记录只在 Open 递增），前沿按
      「改动行之前必然仍干净」回拉到 -1，欠账由前沿单独表达 }
    LEd.KeyOp(KeyCharEvent(Ord('q'), []).Key);
    CheckEqual(Int64(1), Int64(LEd.JobRec.Gen), 'edit keeps job generation');
    CheckTrue(LEd.AcceptJob(LOld), 'edit keeps current job valid');
    CheckEqual(Int64(-1), Int64(LEd.Frontier), 'edit row 0 pulls frontier to -1');
    CheckTrue(LEd.HighlightActive, 'debt after edit');
    { 泵一拍：UpgradeToLine 返**真实干净前缀行数**（不按目标行数估值） }
    CheckEqual(Int64(3), Int64(LEd.Highlight.UpgradeToLine(LEd.LineCount - 1)),
      'drain returns real clean prefix');
    LEd.AcceptAdvance(2);
    CheckFalse(LEd.HighlightActive, 'drained: no debt');
    { 改动行 k>0：回拉只到 k-1（改动行之前仍干净，不必整篇重清） }
    LEd.KeyOp(KeyCodeEvent(kcDown, []).Key);
    CheckEqual(Int64(1), Int64(CaretRowOf(LEd)), 'caret moved to row 1');
    LEd.KeyOp(KeyCharEvent(Ord('z'), []).Key);
    CheckEqual(Int64(0), Int64(LEd.Frontier), 'edit row 1 pulls frontier to 0');
    CheckTrue(LEd.HighlightActive, 'debt after row 1 edit');
    CheckEqual(Int64(3), Int64(LEd.Highlight.UpgradeToLine(LEd.LineCount - 1)),
      'second drain returns clean prefix');
    LEd.AcceptAdvance(2);
    CheckFalse(LEd.HighlightActive, 'drained again: no debt');
  finally
    LEd.Free;
  end;
end;

{ ── 增量落账（W2a 红→绿腿）：内容改动走 core `EditSpan` 单入口 → 镜像/行表增量
   拼接 + 文档域增量失效 + 前沿按改动行回拉。判据①= app 行表逐行等于 core 对
   **当前 buffer 文本**的重建（差分，非手写期望）；判据②= 升级 token 来自当前
   文本（提供者接线，陈旧副本会给出旧行的词法） ── }
procedure TestFilestateIncrementalRealign;
var
  LEd: TEditorFile;
  LWhy: string;
  LBuf: array[0..15] of TToken;
  LPrev: Integer;
  I: Integer;
begin
  LEd := TEditorFile.Create;
  try
    LEd.Open('inc.pas', 'procedure A;'#10'begin'#10'  B;'#10'end;', lgPascal);
    CheckEqual(Int64(4), Int64(LEd.LineCount), 'four rows at open');
    CheckTrue(RowTableMatchesBuffer(LEd, LWhy),
      'open row table == core rebuild (' + LWhy + ')');
    CheckEqual(Int64(4), Int64(LEd.Highlight.UpgradeToLine(3)),
      'cold drain returns all rows clean');
    LEd.AcceptAdvance(3);
    CheckFalse(LEd.HighlightActive, 'cold open drained');
    { 纯移动：跨度 Gen 未变 → 不置脏、不动表、不回拉前沿（判据 Gen 早退） }
    LPrev := LEd.Frontier;
    for I := 1 to 3 do
      LEd.KeyOp(KeyCodeEvent(kcRight, []).Key);
    CheckEqual(Int64(LPrev), Int64(LEd.Frontier), 'cursor move keeps frontier');
    CheckTrue(LEd.DirtyFlag = fdsClean, 'cursor move keeps clean');
    CheckTrue(LEd.EditorContent = 'procedure A;'#10'begin'#10'  B;'#10'end;',
      'cursor move keeps text');
    { ① 行内插入（行 0 行首）：行数不变 + 尾行身份保持 + 前沿回拉到 0 行之前 }
    LEd.KeyOp(KeyCodeEvent(kcHome, []).Key);
    CheckEqual(Int64(0), Int64(CaretRowOf(LEd)), 'caret parked at row 0 head');
    LEd.KeyOp(KeyCharEvent(Ord('x'), []).Key);
    CheckEqual(Int64(4), Int64(LEd.LineCount), 'inline insert keeps row count');
    CheckTrue(LEd.LineText(0) = 'xprocedure A;', 'edited row text');
    CheckTrue(LEd.LineText(3) = 'end;', 'tail row identity kept');
    CheckTrue(RowTableMatchesBuffer(LEd, LWhy),
      'row table == core rebuild after inline insert (' + LWhy + ')');
    CheckEqual(Int64(4), Int64(LEd.Highlight.LineCount), 'doc rows mirror after insert');
    CheckEqual(Int64(-1), Int64(LEd.Frontier), 'frontier pulled to row 0');
    CheckTrue(LEd.HighlightActive, 'debt after insert');
    { 排空后 token 来自当前文本：行 1 = 'begin' 仍是关键字（提供者接线判据） }
    CheckEqual(Int64(4), Int64(LEd.Highlight.UpgradeToLine(3)), 'drain after insert');
    CheckTrue(LEd.Highlight.UpgradeTokens(1, @LBuf[0], 16) > 0, 'row 1 tokens');
    CheckTrue(LBuf[0].Kind = nextpas.core.tui.widget.syntax.tkKeyword,
      'keyword from live provider text');
    LEd.AcceptAdvance(3);
    { ② 行尾换行（Enter）→ 行表插入一行；③ 退格再接回 → 行表删一行 }
    LEd.KeyOp(KeyCodeEvent(kcEnd, []).Key);
    CheckEqual(Int64(0), Int64(CaretRowOf(LEd)), 'caret at end of row 0');
    LEd.KeyOp(KeyCodeEvent(kcEnter, []).Key);
    CheckEqual(Int64(5), Int64(LEd.LineCount), 'enter splits a row');
    CheckTrue(LEd.LineText(1) = '', 'new row empty');
    CheckTrue(RowTableMatchesBuffer(LEd, LWhy),
      'row table == core rebuild after enter (' + LWhy + ')');
    CheckEqual(Int64(5), Int64(LEd.Highlight.LineCount), 'doc rows mirror after enter');
    LEd.KeyOp(KeyCodeEvent(kcBackspace, []).Key);
    CheckEqual(Int64(4), Int64(LEd.LineCount), 'backspace joins the row back');
    CheckTrue(RowTableMatchesBuffer(LEd, LWhy),
      'row table == core rebuild after backspace (' + LWhy + ')');
    CheckEqual(Int64(4), Int64(LEd.Highlight.LineCount), 'doc rows mirror after join');
    { ④ 前沿回拉按改动行锚定：排空后在行 1 编辑 → 前沿只回到 0 }
    CheckEqual(Int64(4), Int64(LEd.Highlight.UpgradeToLine(3)), 'drain before row-1 edit');
    LEd.AcceptAdvance(3);
    CheckEqual(Int64(3), Int64(LEd.Frontier), 'drained to last row');
    LEd.KeyOp(KeyCodeEvent(kcDown, []).Key);
    CheckEqual(Int64(1), Int64(CaretRowOf(LEd)), 'caret on row 1');
    LEd.KeyOp(KeyCharEvent(Ord('z'), []).Key);
    CheckEqual(Int64(0), Int64(LEd.Frontier), 'frontier pulled to edited row - 1');
    { ⑤ 撤销 = 一次整文替换跨度：行表整篇重建 + 前沿归 -1，仍与 core 全等 }
    LEd.KeyOp(KeyCharEvent(Ord('z'), [kmCtrl]).Key);
    CheckTrue(LEd.EditorContent = 'xprocedure A;'#10'begin'#10'  B;'#10'end;',
      'undo restores pre-edit text');
    CheckEqual(Int64(4), Int64(LEd.LineCount), 'undo keeps four rows');
    CheckTrue(RowTableMatchesBuffer(LEd, LWhy),
      'row table == core rebuild after undo (' + LWhy + ')');
    CheckEqual(Int64(-1), Int64(LEd.Frontier), 'whole-text span pulls frontier to -1');
    { ⑥ 外部写回（整文替换）：token 必须来自**新**文本 —— 旧文本行 1 是
      'begin'，新文本行 1 是 'procedure Two;'；陈旧副本会把旧词法留在行 1 }
    LEd.ApplyExternal('one'#10'procedure Two;'#10'three');
    CheckEqual(Int64(3), Int64(LEd.LineCount), 'external text rows');
    CheckTrue(RowTableMatchesBuffer(LEd, LWhy),
      'row table == core rebuild after external apply (' + LWhy + ')');
    CheckEqual(Int64(3), Int64(LEd.Highlight.LineCount), 'doc rows mirror external');
    CheckEqual(Int64(3), Int64(LEd.Highlight.UpgradeToLine(2)), 'drain external text');
    CheckTrue(LEd.Highlight.UpgradeTokens(1, @LBuf[0], 16) > 0,
      'external row 1 tokens');
    CheckTrue(LBuf[0].Kind = nextpas.core.tui.widget.syntax.tkKeyword,
      'tokens come from the new text, not a stale copy');
  finally
    LEd.Free;
  end;
end;

{ ── 无升级面三径（字节超帽 / 行数超帽 / 语言无现货）+ 视口钳制。W2a 后 caps
   在 `Open` 内部裁（调用方不再预扫），故三条腿都用**真超帽文本**触发 ── }
procedure TestFilestateNoUpgrade;
var
  LEd: TEditorFile;
  LText: string;
  I: Integer;
  LWhy: string;
begin
  LEd := TEditorFile.Create;
  try
    System.SetLength(LText, CODE888_TUI_EDIT_HIGHLIGHT_MAX_BYTES + 1);
    FillChar(LText[1], System.Length(LText), Ord('x'));
    CheckTrue(LEd.Open('caps.txt', LText, lgPascal), 'open over byte cap');
    CheckEqual(Int64(1), Int64(LEd.LineCount), 'single row');
    CheckFalse(LEd.HasUpgrade, 'byte cap off -> no plane');
    CheckFalse(LEd.HighlightActive, 'byte cap off -> not active');
    CheckTrue(RowTableMatchesBuffer(LEd, LWhy),
      'over-cap row table == core rebuild (' + LWhy + ')');
    LEd.Close;
    LText := '';
    CheckTrue(LEd.Open('shell.sh', 'echo hi'#10, lgShell), 'open shell');
    CheckFalse(LEd.HasUpgrade, 'shell has no core highlighter');
    CheckEqual(Int64(-1), Int64(LEd.Frontier), 'shell frontier -1');
    CheckFalse(LEd.HighlightActive, 'shell not active');
    LEd.Close;
    LText := '';
    for I := 1 to CODE888_TUI_EDIT_HIGHLIGHT_MAX_LINES do
      LText := LText + 'x'#10;
    LText := LText + 'x';
    CheckTrue(LEd.Open('big.txt', LText, lgPascal), 'open big');
    CheckEqual(Int64(CODE888_TUI_EDIT_HIGHLIGHT_MAX_LINES + 1),
      Int64(LEd.LineCount), 'big line count');
    CheckFalse(LEd.HasUpgrade, 'over line cap -> no plane');
    { 无面仍在场编辑：行表增量维护照走，只是没有升级面（零后果，不静默） }
    LEd.KeyOp(KeyCharEvent(Ord('w'), []).Key);
    CheckFalse(LEd.HighlightActive, 'no plane -> no debt');
    CheckEqual(Int64(0), Int64(LEd.JobRec.Gen), 'no plane gen untouched');
    CheckTrue(LEd.LineText(0) = 'wx', 'no plane line table fresh');
    CheckTrue(RowTableMatchesBuffer(LEd, LWhy),
      'no-plane row table == core rebuild (' + LWhy + ')');
    CheckEqual(Int64(0), Int64(LEd.TopRow), 'top row 0');
    LEd.ClampTop(-5);
    CheckEqual(Int64(0), Int64(LEd.TopRow), 'clamp negative rows');
    LEd.ClampTop(0);
    CheckEqual(Int64(0), Int64(LEd.TopRow), 'clamp zero rows');
    LEd.ClampTop(CODE888_TUI_EDIT_HIGHLIGHT_MAX_LINES + 1);
    CheckEqual(Int64(0), Int64(LEd.TopRow), 'clamp taller window');
  finally
    LEd.Free;
  end;
end;

{ ── 升级 token 消费单源（§E1.4）：前沿内走升级面，前沿外/无面走首屏 ── }
function SameTokens(const A, B: TTuiTokenArray): Boolean;
var
  I: Integer;
begin
  Result := System.Length(A) = System.Length(B);
  if not Result then
    Exit;
  for I := 0 to System.Length(A) - 1 do
    if (A[I].ByteFrom <> B[I].ByteFrom) or (A[I].ByteLen <> B[I].ByteLen) or
      (A[I].Kind <> B[I].Kind) then
      Exit(False);
end;

procedure TestRenderEditorTokens;
var
  H: TEditorHighlight;
  LProv: TTestLines;
  LBase, LGot: TTuiTokenArray;
begin
  LProv := TTestLines.Create;
  try
    LProv.SetText('procedure Run;'#10'begin end;');
    LBase := TokenizeLine('procedure Run;', lgPascal);
    CheckTrue(System.Length(LBase) > 0, 'first paint tokens present');
    { 无升级面（AH=nil）→ 首屏行级（与直调逐字节同源） }
    LGot := TuiEditorLineTokens(nil, 0, -1, 'procedure Run;', lgPascal);
    CheckTrue(SameTokens(LBase, LGot), 'nil plane falls back to first paint');
    { 负行号同样回落（不触发升级面） }
    LGot := TuiEditorLineTokens(nil, -1, 5, 'procedure Run;', lgPascal);
    CheckTrue(SameTokens(LBase, LGot), 'negative line falls back');
    H := TEditorHighlight.Create(lgPascal, @LProv.GetLine, LProv.LineCount);
    try
      CheckTrue(H.UpgradeToLine(1) >= 2, 'doc upgrade cleans both lines');
      LGot := TuiEditorLineTokens(H, 0, 1, 'procedure Run;', lgPascal);
      CheckTrue(System.Length(LGot) > 0, 'inside frontier tokens');
      CheckTrue(LGot[0].Kind = tkKeyword, 'upgrade plane maps keyword');
      LGot := TuiEditorLineTokens(H, 0, -1, 'procedure Run;', lgPascal);
      CheckTrue(SameTokens(LBase, LGot), 'outside frontier falls back');
    finally
      H.Free;
    end;
  finally
    LProv.Free;
  end;
end;

{ ── caps 行数口径：caret 行数 → 逻辑行数（W2a 收口回归腿） ──
  W2a 前升级面行帽对「文件行数」成立；换 caret 模型后行表多出空尾行，若
  caps 直接吃行表行数，则以 LF 收尾的 10000 行常规文件会整篇不升级。本腿
  在真装配路径上钉住「行帽按逻辑行数判」= 上界内建面、上界外不建面。 }
procedure TestFilestateCapsLogicalLines;
var
  LEd: TEditorFile;
  LText, LLine, LWhy: string;
  I, LClean, LIters: Integer;
begin
  { 纯函数口径：空尾行 = 「空文 ∨ 尾字节 = #10」（空文 1 行表行 → 逻辑 0 行，
    与 codex `"".lines().count() = 0` / grok-build `is_empty() → 0` 同判） }
  CheckTrue(EditorSourceTailEmpty(''), 'empty text row is the empty row');
  CheckFalse(EditorSourceTailEmpty('a'), 'no tail lf -> content row');
  CheckTrue(EditorSourceTailEmpty('a'#10), 'tail lf -> empty row');
  CheckEqual(Int64(1), Int64(EditorLogicalLineCount(1, False)), 'single row');
  CheckEqual(Int64(1), Int64(EditorLogicalLineCount(2, True)), 'shed phantom');
  CheckEqual(Int64(0), Int64(EditorLogicalLineCount(1, True)), 'floor on empty');
  CheckEqual(Int64(0), Int64(EditorLogicalLineCount(0, False)), 'floor on zero');

  LEd := TEditorFile.Create;
  try
    { O(n) 构造 10000 行、每行以 LF 收尾（= 常规文件）⇒ 行表 10001 行、
      逻辑行数 10000 = 行帽上界 }
    LLine := 'procedure P'#10;
    System.SetLength(LText,
      CODE888_TUI_EDIT_HIGHLIGHT_MAX_LINES * System.Length(LLine));
    for I := 0 to CODE888_TUI_EDIT_HIGHLIGHT_MAX_LINES - 1 do
      Move(LLine[1], LText[I * System.Length(LLine) + 1],
        System.Length(LLine));
    CheckTrue(LEd.Open('cap-edge.pas', LText, lgPascal), 'open cap edge');
    CheckEqual(Int64(CODE888_TUI_EDIT_HIGHLIGHT_MAX_LINES + 1),
      Int64(LEd.LineCount), 'rows = logical + 1 (trailing lf row)');
    CheckTrue(LEd.HasUpgrade, 'cap-edge file keeps the plane');
    CheckTrue(LEd.HighlightActive, 'cap-edge starts with debt');
    CheckTrue(RowTableMatchesBuffer(LEd, LWhy),
      'cap-edge row table == core rebuild (' + LWhy + ')');
    { 泵收敛：loop 同式推进（真实干净前缀 → AcceptAdvance），迭代有界 }
    LIters := 0;
    while LEd.HighlightActive and (LIters < 4096) do
    begin
      LClean := LEd.Highlight.UpgradeToLine(LEd.LineCount - 1);
      LEd.AcceptAdvance(LClean - 1);
      Inc(LIters);
    end;
    CheckFalse(LEd.HighlightActive,
      'cap-edge plane drains to the last row (' + IToS(LIters) + ' ticks)');
    CheckEqual(Int64(LEd.LineCount - 1), Int64(LEd.Frontier),
      'drained frontier = last row');
    LEd.Close;

    { 上界外一行（逻辑行数 = 行帽 + 1）→ 不建面，E1.6 仍守 }
    LText := LText + 'procedure Q'#10;
    CheckTrue(LEd.Open('cap-over.pas', LText, lgPascal), 'open over cap');
    CheckEqual(Int64(CODE888_TUI_EDIT_HIGHLIGHT_MAX_LINES + 2),
      Int64(LEd.LineCount), 'over-cap rows');
    CheckFalse(LEd.HasUpgrade, 'logical rows over cap -> no plane');
    CheckFalse(LEd.HighlightActive, 'over cap -> no debt');
    CheckTrue(RowTableMatchesBuffer(LEd, LWhy),
      'over-cap row table == core rebuild (' + LWhy + ')');
  finally
    LEd.Free;
  end;
end;

{ ── 装配链（真 loop + TFakeRuntimePort 全真源）：文件窗 Enter → efFileOpen
  → 窄口读回 → 编辑面在场 → 渲染 / 编辑 / 保存 / 外部编辑 / Esc 回树页 ── }
procedure TestLoopEditorAssembly;
var
  Sess: TuiSession;
  Th: TTuiTheme;
  Fake: TFakeRuntimePort;
  RunIf: IRunPort;
  SnapIf: ISnapshotPort;
  FoldIf: IFoldPort;
  WorkIf: IWorkspacePort;
  TreeIf: ITreeFoldPort;
  Lp: TEditorLoopCracker;
  Dirs: TSessionCompleteDirArray;
  Fx: array of TTuiEffect;
  LPath, LJoined: string;
  LSaveText: string;
begin
  Fx := nil;
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Th := TuiThemeBuild(ttGrokNight);
  Fake := TFakeRuntimePort.Create;
  Fake.FakeReadText := 'procedure Run;'#10'begin'#10'end;'#10;
  CheckTrue(Fake.GetInterface(IRunPort, RunIf), 'run narrow QI');
  CheckTrue(Fake.GetInterface(ISnapshotPort, SnapIf), 'snap narrow QI');
  CheckTrue(Fake.GetInterface(IFoldPort, FoldIf), 'fold narrow QI');
  CheckTrue(Fake.GetInterface(IWorkspacePort, WorkIf), 'work narrow QI');
  CheckTrue(Fake.GetInterface(ITreeFoldPort, TreeIf), 'treefold narrow QI');
  Lp := TEditorLoopCracker.CreateWithPorts(Sess, RunIf, SnapIf, FoldIf,
    WorkIf, TreeIf, Th);
  RunIf := nil;
  SnapIf := nil;
  FoldIf := nil;
  WorkIf := nil;
  TreeIf := nil;
  try
    { 挂档 + 聚焦（真路：桥 ListDir 回包同源注入；只放一个文件条目，
      选中必然落在它） }
    System.SetLength(Dirs, 1);
    Dirs[0].Name := 'a.pas';
    Dirs[0].IsDir := False;
    Sess.SetCompletionDirs('./', Dirs);
    CheckEqual(Int64(1), Int64(Sess.FilePaneEntryCount), 'pane mounted');
    LJoined := RenderJoined(Sess, 200, 60);
    CheckTrue(Sess.FilePaneSideRect.Width > 0, 'side rect landed');
    Sess.ApplyMouseEffect(mkDown, mbLeft, Sess.FilePaneSideRect.X + 1,
      Sess.FilePaneSideRect.Y + 1, 0, Fx);
    CheckTrue(Sess.FilePaneFocused, 'pane focused by click');
    CheckEqual(Int64(0), Int64(Sess.FilePaneSel), 'only row selected');
    LPath := PathJoin2('./', 'a.pas');
    { Enter → 会话出 efFileOpen → loop 窄口读回 → EditorOpen 建面 }
    Lp.FireEvent(KeyCodeEvent(kcEnter, []));
    CheckEqual(Int64(1), Int64(System.Length(Fake.ReadFileTextCalls)),
      'narrow read called once');
    CheckEqual(LPath, Fake.ReadFileTextCalls[0], 'read path = pane base + row');
    CheckTrue(Sess.EditorActive, 'editor page active after enter');
    CheckEqual(LPath, Sess.EditorPathText, 'editor path');
    CheckEqual(Fake.FakeReadText, Sess.EditorContentText, 'content = readback');
    CheckEqual(Int64(0), Int64(Sess.EditorDirtyKind), 'clean after open');
    CheckTrue(Sess.EditorHighlightActive, 'highlight debt after open');
    { 渲染消费：右栏换编辑页（头行路径/行数 + 正文 + 脚提示） }
    LJoined := RenderJoined(Sess, 200, 60);
    CheckTrue(Pos('a.pas', LJoined) > 0, 'editor header path rendered');
    CheckTrue(Pos('1/4', LJoined) > 0, 'editor header cursor/lines rendered');
    CheckTrue(Pos('procedure Run;', LJoined) > 0, 'editor body rendered');
    CheckTrue(Pos('Ctrl+S', LJoined) > 0, 'editor footer hint rendered');
    { 编辑键：编辑页吞键并落 buffer（脏标 + 泵欠账） }
    Lp.FireEvent(KeyCharEvent(Ord('x'), []));
    CheckEqual(Int64(1), Int64(Sess.EditorDirtyKind), 'typed -> dirty');
    CheckTrue(Pos('xprocedure Run;', Sess.EditorContentText) = 1,
      'char inserted at caret 0');
    { Ctrl+S → efFileSave → 异步保存作业入队（R25：写盘在作业线程，
      TUI 侧只入队）；完成经 OnTick 交付回灌 → clean。 }
    Lp.FireEvent(KeyCharEvent(Ord('s'), [kmCtrl]));
    CheckEqual(Int64(2), Int64(Sess.EditorDirtyKind),
      'ctrl+s enters saving (async, no fold yet)');
    LSaveText := Sess.EditorContentText;
    CheckTrue(PumpEditorSaveToClean(Lp, Sess), 'save delivered within budget');
    CheckEqual(Int64(1), Int64(System.Length(Fake.FileSaveCalls)),
      'save called once');
    CheckEqual(LPath, Fake.FileSaveCalls[0], 'save path');
    CheckEqual(LSaveText, Fake.FileSaveTexts[0],
      'save carries buffer text (snapshot at ctrl+s)');
    CheckEqual(Int64(0), Int64(Sess.EditorDirtyKind), 'clean after save ok');
    { Ctrl+E → efFileExternalEdit → 机械探测位裁决（eeoApplied 即写回置脏） }
    Fake.FakeExternalNewText := 'external'#10'text';
    Lp.FireEvent(KeyCharEvent(Ord('e'), [kmCtrl]));
    CheckEqual(Int64(1), Int64(System.Length(Fake.ExternalEditCalls)),
      'external called once');
    CheckEqual(LPath, Fake.ExternalEditCalls[0], 'external path');
    CheckEqual('xprocedure Run;'#10'begin'#10'end;'#10,
      Fake.ExternalEditSeeds[0], 'seed = current buffer');
    CheckEqual('external'#10'text', Sess.EditorContentText,
      'external text applied');
    CheckEqual(Int64(1), Int64(Sess.EditorDirtyKind), 'external apply dirties');
    { 高亮泵（loop OnTick 直驱，欠账即泵）：一拍内按真实干净前缀推进到末行 }
    CheckTrue(Sess.EditorFile <> nil, 'state machine reachable from loop');
    Lp.FireTick;
    CheckEqual(Int64(1), Int64(Sess.EditorFile.Frontier),
      'one slice reaches last line');
    CheckFalse(Sess.EditorHighlightActive, 'debt cleared after slice');
    Lp.FireTick;
    CheckEqual(Int64(1), Int64(Sess.EditorFile.Frontier),
      'second tick no retreat');
    { Esc 两段：脏面首按只 arm（留在编辑页），二按回树页 }
    Lp.FireEvent(KeyCodeEvent(kcEsc, []));
    CheckTrue(Sess.EditorActive, 'first esc arms (stays editing)');
    Lp.FireEvent(KeyCodeEvent(kcEsc, []));
    CheckFalse(Sess.EditorActive, 'second esc closes to tree');
    CheckEqual('', Sess.EditorPathText, 'probe empty when closed');
    CheckEqual(Int64(-1), Int64(Sess.EditorDirtyKind),
      'dirty probe -1 when closed');
    { 只读回归：关闭后文件窗仍挂档、保持聚焦、可再次打开 }
    CheckEqual(Int64(1), Int64(Sess.FilePaneEntryCount), 'pane still mounted');
    CheckTrue(Sess.FilePaneFocused, 'pane keeps focus');
    CheckEqual(Int64(0), Int64(Sess.FilePaneSel), 'selection kept');
    LJoined := RenderJoined(Sess, 200, 60);
    CheckTrue(Pos('a.pas', LJoined) > 0, 'pane row rendered again');
    Lp.FireEvent(KeyCodeEvent(kcEnter, []));
    CheckEqual(Int64(2), Int64(System.Length(Fake.ReadFileTextCalls)),
      'reopen reads again');
    CheckTrue(Sess.EditorActive, 'reopened');
    { 干净面单次 Esc 直接关 }
    Lp.FireEvent(KeyCodeEvent(kcEsc, []));
    CheckFalse(Sess.EditorActive, 'clean esc closes at once');
    { 目录行 Enter：只折叠/展开，零窄口调用（只读语义不变） }
    System.SetLength(Dirs, 1);
    Dirs[0].Name := 'sub';
    Dirs[0].IsDir := True;
    Sess.SetCompletionDirs('./', Dirs);
    CheckTrue(Sess.FilePaneFocused, 'pane still focused for dir leg');
    Lp.FireEvent(KeyCodeEvent(kcEnter, []));
    CheckEqual(Int64(2), Int64(System.Length(Fake.ReadFileTextCalls)),
      'directory row issues no read');
    CheckFalse(Sess.EditorActive, 'directory row does not open editor');
  finally
    Lp.Free;
    Sess.Free;
    RunIf := nil;
    SnapIf := nil;
    FoldIf := nil;
    WorkIf := nil;
    TreeIf := nil;
    Fake := nil;
  end;
end;

{ ── R25 退出排空：在飞保存先落盘再退（退出不丢刚敲的保存） ── }
procedure TestLoopEditorQuitDrainsSave;
var
  Sess: TuiSession;
  Th: TTuiTheme;
  Fake: TFakeRuntimePort;
  RunIf: IRunPort;
  SnapIf: ISnapshotPort;
  FoldIf: IFoldPort;
  WorkIf: IWorkspacePort;
  TreeIf: ITreeFoldPort;
  Lp: TEditorLoopCracker;
  E: TTuiEffect;
begin
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Th := TuiThemeBuild(ttGrokNight);
  Fake := TFakeRuntimePort.Create;
  Fake.FakeReadText := 'a'#10;
  { 写面刻意慢（30ms）：Ctrl+S 后保存必然在飞，退出径必须等到它落完。 }
  Fake.FakeFileSaveDelayMs := 30;
  CheckTrue(Fake.GetInterface(IRunPort, RunIf), 'run narrow QI');
  CheckTrue(Fake.GetInterface(ISnapshotPort, SnapIf), 'snap narrow QI');
  CheckTrue(Fake.GetInterface(IFoldPort, FoldIf), 'fold narrow QI');
  CheckTrue(Fake.GetInterface(IWorkspacePort, WorkIf), 'work narrow QI');
  CheckTrue(Fake.GetInterface(ITreeFoldPort, TreeIf), 'treefold narrow QI');
  Lp := TEditorLoopCracker.CreateWithPorts(Sess, RunIf, SnapIf, FoldIf,
    WorkIf, TreeIf, Th);
  RunIf := nil;
  SnapIf := nil;
  FoldIf := nil;
  WorkIf := nil;
  TreeIf := nil;
  try
    { 开面（效果直驱；读面经窄口） }
    E.Kind := efFileOpen;
    E.Payload := './a.pas';
    CheckTrue(Lp.FireEffectForTest(E), 'open dispatches');
    CheckTrue(Sess.EditorActive, 'page active');
    { 敲字置脏（真键路：编辑页在场一律吞键） }
    Lp.FireEvent(KeyCharEvent(Ord('x'), []));
    CheckEqual(Int64(1), Int64(Sess.EditorDirtyKind), 'typed -> dirty');
    { Ctrl+S：入队即回（TUI 线程不写盘）；交付只可能经 OnTick/WaitDone，
      此刻状态必为 saving——与作业快慢无关（单次交付在 TUI 侧）。 }
    Lp.FireEvent(KeyCharEvent(Ord('s'), [kmCtrl]));
    CheckEqual(Int64(2), Int64(Sess.EditorDirtyKind),
      'ctrl+s enters saving while write in flight');
    { 退出：先排空在飞保存（写完 + 交付一次），再放窄口 Quit。 }
    E.Kind := efQuit;
    E.Payload := '';
    CheckTrue(Lp.FireEffectForTest(E), 'quit dispatches');
    CheckEqual(Int64(1), Int64(Fake.QuitCalls), 'quit issued once');
    CheckEqual(Int64(1), Int64(System.Length(Fake.FileSaveCalls)),
      'write accepted exactly once (single flight)');
    CheckEqual(Int64(1), Int64(Fake.FileSaveFinishes),
      'in-flight write finished before quit returned');
    CheckTrue(Fake.FileSaveFinishSeq < Fake.QuitSeq,
      'write completion precedes Quit (drain ordering)');
    CheckEqual(Int64(0), Int64(Sess.EditorDirtyKind),
      'drained save delivered clean');
    CheckEqual('./a.pas', Fake.FileSaveCalls[0], 'drained save path');
    CheckEqual('x' + 'a'#10, Fake.FileSaveTexts[0],
      'drained save carries buffer text');
  finally
    Lp.Free;
    Sess.Free;
    RunIf := nil;
    SnapIf := nil;
    FoldIf := nil;
    WorkIf := nil;
    TreeIf := nil;
    Fake := nil;
  end;
end;

{ ── R25 真盘保存全链：Ctrl+S → 作业线程 → shipped 原子写 → 交付 clean ── }
{ 大文本夹具：指数倍增到恰好 ATargetBytes 字节（≥243KB = R23 基线样本大小；
  内容无意义，只求真实大小；倍增拼接避免 O(n²) 拷贝）。 }
function BuildDiskSaveText(ATargetBytes: Integer): string;
begin
  Result := 'procedure Save;'#10'begin'#10'  LOk := True;'#10'end;'#10;
  while System.Length(Result) < ATargetBytes do
    Result := Result + Result;
  Result := System.Copy(Result, 1, ATargetBytes);
end;

procedure TestLoopEditorRealDiskSave;
var
  Sess: TuiSession;
  Th: TTuiTheme;
  Fake: TFakeRuntimePort;
  RunIf: IRunPort;
  SnapIf: ISnapshotPort;
  FoldIf: IFoldPort;
  WorkIf: IWorkspacePort;
  TreeIf: ITreeFoldPort;
  Lp: TEditorLoopCracker;
  E: TTuiEffect;
  LDir, LPath, LText, LExpect, LOnDisk: string;
begin
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Th := TuiThemeBuild(ttGrokNight);
  Fake := TFakeRuntimePort.Create;
  LText := BuildDiskSaveText(250000);
  CheckTrue(System.Length(LText) >= 243000, 'fixture >= 243KB');
  LDir := PathJoin2(GetTempDir, 'code888-test-editor-r25');
  LPath := PathJoin2(LDir, 'real-save.pas');
  ForceDirectories(LDir);
  Fake.FakeReadText := LText;
  { 真盘模式：写面逐字走 shipped 写面单源（TuiFileSaveAtomic）在作业线程
    真落盘——「TUI 线程不写盘」与「写盘真完成」两条同时见到。 }
  Fake.FakeFileSaveToDisk := True;
  CheckTrue(Fake.GetInterface(IRunPort, RunIf), 'run narrow QI');
  CheckTrue(Fake.GetInterface(ISnapshotPort, SnapIf), 'snap narrow QI');
  CheckTrue(Fake.GetInterface(IFoldPort, FoldIf), 'fold narrow QI');
  CheckTrue(Fake.GetInterface(IWorkspacePort, WorkIf), 'work narrow QI');
  CheckTrue(Fake.GetInterface(ITreeFoldPort, TreeIf), 'treefold narrow QI');
  Lp := TEditorLoopCracker.CreateWithPorts(Sess, RunIf, SnapIf, FoldIf,
    WorkIf, TreeIf, Th);
  RunIf := nil;
  SnapIf := nil;
  FoldIf := nil;
  WorkIf := nil;
  TreeIf := nil;
  try
    E.Kind := efFileOpen;
    E.Payload := LPath;
    CheckTrue(Lp.FireEffectForTest(E), 'open dispatches');
    CheckTrue(Sess.EditorActive, 'page active on real path');
    Lp.FireEvent(KeyCharEvent(Ord('x'), []));
    CheckEqual(Int64(1), Int64(Sess.EditorDirtyKind), 'typed -> dirty');
    LExpect := Sess.EditorContentText;
    Lp.FireEvent(KeyCharEvent(Ord('s'), [kmCtrl]));
    CheckEqual(Int64(2), Int64(Sess.EditorDirtyKind), 'saving (async)');
    CheckTrue(PumpEditorSaveToClean(Lp, Sess), 'real-disk save delivered');
    CheckEqual(Int64(0), Int64(Sess.EditorDirtyKind), 'clean after real save');
    CheckTrue(Exists(LPath), 'real file on disk');
    LOnDisk := ReadFileText(LPath);
    CheckEqual(LExpect, LOnDisk,
      'disk bytes = buffer text (shipped atomic write, 250KB)');
    CheckEqual(Int64(1), Int64(Fake.FileSaveFinishes), 'one real write done');
    { 二轮：覆写已存在文件（Exists 分支：权限沿原文件；temp+rename 落定） }
    Lp.FireEvent(KeyCharEvent(Ord('y'), []));
    CheckEqual(Int64(1), Int64(Sess.EditorDirtyKind), 'dirty again');
    LExpect := Sess.EditorContentText;
    Lp.FireEvent(KeyCharEvent(Ord('s'), [kmCtrl]));
    CheckTrue(PumpEditorSaveToClean(Lp, Sess), 'overwrite delivered');
    CheckEqual(Int64(0), Int64(Sess.EditorDirtyKind), 'clean after overwrite');
    LOnDisk := ReadFileText(LPath);
    CheckEqual(LExpect, LOnDisk, 'overwrite keeps exact bytes');
    CheckEqual(Int64(2), Int64(Fake.FileSaveFinishes), 'two real writes done');
  finally
    Lp.Free;
    Sess.Free;
    RunIf := nil;
    SnapIf := nil;
    FoldIf := nil;
    WorkIf := nil;
    TreeIf := nil;
    Fake := nil;
    try
      DeleteFile(LPath);
    except
    end;
  end;
end;

{ ── 窄口缺席 fail-closed（不静默、不留悬置态；§E1.5 三分支） ── }
procedure TestLoopEditorNoPort;
var
  Sess: TuiSession;
  Th: TTuiTheme;
  Fake: TFakeRuntimePort;
  WorkIf: IWorkspacePort;
  Lp: TEditorLoopCracker;
  E: TTuiEffect;
begin
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Th := TuiThemeBuild(ttGrokNight);
  { 只留工作区窄口：G12「全窄口 nil 即整效果无操作」守卫放行，运行时窄口
    缺席两径可测（fail-closed 逐分支；打开面只需读窄口）。 }
  Fake := TFakeRuntimePort.Create;
  Fake.FakeReadText := 'x'#10;
  CheckTrue(Fake.GetInterface(IWorkspacePort, WorkIf), 'work narrow QI');
  Lp := TEditorLoopCracker.CreateWithPorts(Sess, nil, nil, nil, WorkIf, nil,
    Th);
  WorkIf := nil;
  try
    CheckFalse(Sess.EditorActive, 'no page before open');
    E.Kind := efFileOpen;
    E.Payload := './a.pas';
    CheckTrue(Lp.FireEffectForTest(E), 'open without run port dispatches');
    CheckEqual(Int64(1), Int64(System.Length(Fake.ReadFileTextCalls)),
      'open reads via work port');
    CheckTrue(Sess.EditorActive, 'page active after open');
    { 保存径：运行时窄口缺席 → 会话置状态行 + 页脚行文（不静默） }
    E.Kind := efFileSave;
    E.Payload := '';
    CheckTrue(Lp.FireEffectForTest(E), 'save without run port dispatches');
    CheckEqual(kEditorSaveNoPortNote, Sess.CopyHint,
      'missing run port surfaces save note');
    CheckEqual(kEditorSaveNoPortNote, Sess.EditorFile.NoteText,
      'save note lands on page footer');
    { 外部编辑径：行文挂页脚（页在场才有脚；会话不写状态行） }
    E.Kind := efFileExternalEdit;
    E.Payload := '';
    CheckTrue(Lp.FireEffectForTest(E), 'external without run port dispatches');
    CheckEqual(kEditorEditNoPortNote, Sess.EditorFile.NoteText,
      'external note lands on page footer');
    CheckTrue(Sess.EditorActive, 'page kept after failed effects');
  finally
    Lp.Free;
    Sess.Free;
    Fake := nil;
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
  T.Test('filestate open verdict', @TestFilestateVerdict);
  T.Test('filestate normalize bom/crlf', @TestFilestateNormalize);
  T.Test('filestate row table + header', @TestFilestateRowTableHeader);
  T.Test('filestate page top follow', @TestFilestatePageTop);
  T.Test('filestate open/close + plane', @TestFilestateOpenClose);
  T.Test('filestate key decisions', @TestFilestateKeys);
  T.Test('filestate save lifecycle', @TestFilestateSave);
  T.Test('filestate highlight pump', @TestFilestatePump);
  T.Test('filestate no-plane paths', @TestFilestateNoUpgrade);
  T.Test('filestate caps logical lines (W2a)', @TestFilestateCapsLogicalLines);
  T.Test('filestate incremental realign (W2a)', @TestFilestateIncrementalRealign);
  T.Test('render editor token consumption', @TestRenderEditorTokens);
  T.Test('loop editor assembly (fake port)', @TestLoopEditorAssembly);
  T.Test('loop editor quit drains save (R25)', @TestLoopEditorQuitDrainsSave);
  T.Test('loop editor real-disk save (R25)', @TestLoopEditorRealDiskSave);
  T.Test('loop editor no-port fail-closed', @TestLoopEditorNoPort);

  if not T.Run then
    Halt(1);
end.
