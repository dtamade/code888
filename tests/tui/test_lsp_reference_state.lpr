program test_lsp_reference_state;

{**
 * T3.2 L3 — TEditorReferenceState 状态模型门测（零 IO / 零页控 / 零端口）。
 *
 * 专钉 References 与 Hover/Signature 的**差异面**（逐字保持既有行为）：
 *   · 陈旧判据只有 2 项（结果版本 / 当前文档版本），不校验 caret/pos；
 *   · 成功只 Active、不增 applied（既有无 FRefApplied 字段）；
 *   · problem 行映射（Severity=information、Message 为路径:行:列）；
 *   · 选择环绕、Requested 在途标记、Close 清态但保留计数。
 *}

{$mode objfpc}{$H+}

uses
  nextpas.core.base,
  nextpas.core.test,
  code888.tui.editor.lsp,
  code888.tui.editor.lsp.requests,
  code888.tui.editor.diagnostics,     { edsInformation }
  code888.tui.editor.problems,        { TEditorProblemArray }
  code888.tui.editor.lsp.locations,
  code888.tui.editor.lsp.overlay.state,
  code888.tui.editor.lsp.reference.state;

const
  kCurPath = '/w/a.pas';
  kTwoRefs = '[{"uri":"file:///w/a.pas","range":{"start":' +
    '{"line":1,"character":2}}},' +
    '{"uri":"file:///w/b.pas","range":{"start":' +
    '{"line":9,"character":4}}}]';

function Res(const APayload: string; ADocVersion: Int64 = 3;
  APos: Int64 = 7): TEditorLspResult;
begin
  Result.Feature := elfReferences;
  Result.RequestId := 1;
  Result.Gen := 0;
  Result.Pos := APos;
  Result.DocVersion := ADocVersion;
  Result.PayloadJson := APayload;
  Result.Outcome := eloSuccess;
  Result.ErrorCode := 0;
  Result.ErrorMessage := '';
end;

procedure TestInitialEmpty;
var
  S: TEditorReferenceState;
begin
  S := TEditorReferenceState.Create;
  try
    CheckFalse(S.Active, 'initial inactive');
    CheckFalse(S.Requested, 'initial not requested');
    CheckEqual(0, S.Count, 'initial zero count');
    CheckEqual(Int64(-1), S.Selected, 'initial selected = -1');
    CheckEqual(Int64(-1), S.PendingPos, 'initial pending pos');
    CheckEqual(0, S.StaleCount, 'initial stale');
    CheckEqual(0, S.ErrorCount, 'initial error');
  finally
    S.Free;
  end;
end;

procedure TestNoteRequested;
var
  S: TEditorReferenceState;
begin
  S := TEditorReferenceState.Create;
  try
    S.NoteRequested2(7, 3, True);
    CheckTrue(S.Requested, 'requested flag set');
    CheckEqual(Int64(7), S.PendingPos, 'pos recorded');
    CheckEqual(Int64(3), S.PendingVersion, 'version recorded');
    CheckFalse(S.Active, 'request alone does not show list');
  finally
    S.Free;
  end;
end;

procedure TestApplyAndRows;
var
  S: TEditorReferenceState;
  R: TEditorProblemArray;
begin
  S := TEditorReferenceState.Create;
  try
    S.NoteRequested2(7, 3, True);
    CheckTrue(S.ApplyResult(Res(kTwoRefs), 3, kCurPath), 'applies');
    CheckTrue(S.Active, 'active');
    CheckFalse(S.Requested, 'requested cleared on result');
    CheckEqual(2, S.Count, 'two refs');
    R := S.Rows;
    CheckEqual(2, System.Length(R), 'two problem rows');
    CheckEqual(Int64(Ord(edsInformation)), Int64(Ord(R[0].Severity)),
      'row severity = information');
    CheckTrue(R[0].Uri <> '', 'row uri populated');
    CheckTrue(R[0].Message <> '', 'row message populated');
    CheckEqual(0, S.Selected, 'selection reset to 0');
  finally
    S.Free;
  end;
end;

{ 关键差异：2 项版本陈旧，pos/caret 不同也不丢弃 }
procedure TestVersionOnlyStale;
var
  S: TEditorReferenceState;
begin
  S := TEditorReferenceState.Create;
  try
    S.NoteRequested2(7, 3, True);
    { 结果 pos 不同，但版本匹配 → Ref 的既有判据不校验 pos，应成功 }
    CheckTrue(S.ApplyResult(Res(kTwoRefs, 3, 999), 3, kCurPath),
      'pos mismatch is NOT stale for references');
    CheckEqual(0, S.StaleCount, 'no stale counted');
  finally
    S.Free;
  end;
end;

procedure TestVersionStaleTwoWays;
var
  S: TEditorReferenceState;
begin
  S := TEditorReferenceState.Create;
  try
    S.NoteRequested2(7, 3, True);
    CheckFalse(S.ApplyResult(Res(kTwoRefs, 9, 7), 3, kCurPath),
      'result version mismatch dropped');
    S.NoteRequested2(7, 3, True);
    CheckFalse(S.ApplyResult(Res(kTwoRefs, 3, 7), 4, kCurPath),
      'current doc version mismatch dropped');
    CheckEqual(2, S.StaleCount, 'both stale counted');
    CheckFalse(S.Active, 'never active');
  finally
    S.Free;
  end;
end;

{ 关键差异：成功不增 applied（既有无该计数） }
procedure TestNoAppliedCount;
var
  S: TEditorReferenceState;
begin
  S := TEditorReferenceState.Create;
  try
    S.NoteRequested2(7, 3, True);
    S.ApplyResult(Res(kTwoRefs), 3, kCurPath);
    CheckEqual(0, S.AppliedCount, 'references keeps applied at zero');
    CheckTrue(S.Active, 'but still active');
  finally
    S.Free;
  end;
end;

procedure TestEmptyAndMalformed;
var
  S: TEditorReferenceState;
begin
  S := TEditorReferenceState.Create;
  try
    S.NoteRequested2(7, 3, True);
    CheckFalse(S.ApplyResult(Res('{bad'), 3, kCurPath),
      'malformed: no list');
    S.NoteRequested2(7, 3, True);
    CheckFalse(S.ApplyResult(Res('[]'), 3, kCurPath),
      'empty array: no list');
    S.NoteRequested2(7, 3, True);
    CheckFalse(S.ApplyResult(Res('{"result":[]}'), 3, kCurPath),
      'wrapped empty: no list');
    CheckEqual(0, S.StaleCount, 'shape failures are not stale');
    CheckFalse(S.Active, 'never active');
  finally
    S.Free;
  end;
end;

procedure TestMoveWrapAndClose;
var
  S: TEditorReferenceState;
begin
  S := TEditorReferenceState.Create;
  try
    S.NoteRequested2(7, 3, True);
    S.ApplyResult(Res(kTwoRefs), 3, kCurPath);
    S.MoveSelection(1);
    CheckEqual(1, S.Selected, 'move forward');
    S.MoveSelection(1);
    CheckEqual(0, S.Selected, 'wrap forward to 0');
    S.MoveSelection(-1);
    CheckEqual(1, S.Selected, 'wrap backward to last');
    { 审计 L3#28：公共读口 Item/TextOf 应自身 fail-soft，不依赖调用方
      先查边界（与 Line/Count/Selected 同口径）。 }
    CheckEqual('', S.Item(-1).Uri, 'item negative index safe');
    CheckEqual('', S.Item(999).Uri, 'item oob index safe');
    CheckEqual('', S.TextOf(-1, kCurPath), 'text negative index safe');
    CheckEqual('', S.TextOf(999, kCurPath), 'text oob index safe');
    CheckEqual('file:///w/a.pas', S.Item(0).Uri, 'valid item kept');
    S.NoteError2;
    CheckEqual(1, S.ErrorCount, 'error counted');
    S.Close2;
    CheckFalse(S.Active, 'close hides');
    CheckFalse(S.Requested, 'close clears requested');
    CheckEqual(0, S.Count, 'close clears content');
    CheckEqual(Int64(-1), S.Selected, 'close selected = -1');
    CheckEqual(Int64(-1), S.PendingPos, 'close resets pos');
    CheckEqual(1, S.ErrorCount, 'close keeps counters');
  finally
    S.Free;
  end;
end;

var
  T: TTestSuite;
begin
  T := TTestSuite.Create('tui.editor.lsp.reference.state');
  T.Test('initial empty (T3.2 L3)', @TestInitialEmpty);
  T.Test('note requested (T3.2 L3)', @TestNoteRequested);
  T.Test('apply and problem rows (T3.2 L3)', @TestApplyAndRows);
  T.Test('version-only stale: pos mismatch OK (T3.2 L3)',
    @TestVersionOnlyStale);
  T.Test('version stale two ways (T3.2 L3)', @TestVersionStaleTwoWays);
  T.Test('no applied count (T3.2 L3)', @TestNoAppliedCount);
  T.Test('empty and malformed (T3.2 L3)', @TestEmptyAndMalformed);
  T.Test('move wrap and close (T3.2 L3)', @TestMoveWrapAndClose);
  if not T.Run then
    Halt(1);
end.
