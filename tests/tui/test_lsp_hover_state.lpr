program test_lsp_hover_state;

{**
 * T3.2 L1 — TEditorHoverState 状态模型门测（零 IO / 零页控 / 零端口）。
 *
 * 这是「把 hover 状态从 6397 行巨石搬出」的专属证据：直接钉住状态所有权，
 * 不依赖页控转发是否接对（页控转发由既有 test_lsp_hover_wiring 覆盖）。
 *
 * 8 腿：初始空 / 请求记账 / 成功显示与行内容 / 陈旧四类丢弃 / 错误计数 /
 * 畸形与空内容不弹 / Close 复位但保留计数 / 重开可再次显示。
 *}

{$mode objfpc}{$H+}

uses
  nextpas.core.base,
  nextpas.core.test,
  code888.tui.editor.lsp,
  code888.tui.editor.lsp.requests,
  code888.tui.editor.lsp.hover,
  code888.tui.editor.lsp.hover.state;

const
  { LSP hover result：MarkedString 串形（与 test_lsp_hover_wiring 生产用例同形）。
    注意 JSON 字符串内换行必须写成 \n 转义（Pascal 字面 '\n' = 反斜杠+n），
    不能用裸 #10 —— 裸控制字符是非法 JSON，JsonParse 会判畸形。 }
  kHoverJson = '{"contents":"line one\nline two"}';

function Res(const APayload: string; AOutcome: TEditorLspOutcome;
  APos: Int64 = 7; ADocVersion: Int64 = 3): TEditorLspResult;
begin
  Result.Feature := elfHover;
  Result.RequestId := 1;
  Result.Gen := 0;
  Result.Pos := APos;
  Result.DocVersion := ADocVersion;
  Result.PayloadJson := APayload;
  Result.Outcome := AOutcome;
  Result.ErrorCode := 0;
  Result.ErrorMessage := '';
end;

procedure TestInitialEmpty;
var
  S: TEditorHoverState;
begin
  S := TEditorHoverState.Create;
  try
    CheckFalse(S.Active, 'initial: not visible');
    CheckEqual(Int64(0), S.LineCount, 'initial: no lines');
    CheckEqual('', S.Line(0), 'initial: line out of range is empty');
    CheckEqual(Int64(-1), S.PendingPos, 'initial: pending pos = -1');
    CheckEqual(Int64(-1), S.PendingVersion, 'initial: pending version = -1');
    CheckEqual(0, S.StaleCount, 'initial: zero stale');
    CheckEqual(0, S.AppliedCount, 'initial: zero applied');
    CheckEqual(0, S.ErrorCount, 'initial: zero error');
  finally
    S.Free;
  end;
end;

procedure TestNoteRequested;
var
  S: TEditorHoverState;
begin
  S := TEditorHoverState.Create;
  try
    S.NoteRequested(7, 3);
    CheckEqual(Int64(7), S.PendingPos, 'pos recorded');
    CheckEqual(Int64(3), S.PendingVersion, 'version recorded');
    CheckFalse(S.Active, 'request alone does not show overlay');
  finally
    S.Free;
  end;
end;

procedure TestApplySuccess;
var
  S: TEditorHoverState;
begin
  S := TEditorHoverState.Create;
  try
    S.NoteRequested(7, 3);
    CheckTrue(S.ApplyResult(Res(kHoverJson, eloSuccess), 7, 3),
      'valid hover becomes visible');
    CheckTrue(S.Active, 'active after success');
    CheckEqual(2, S.LineCount, 'two normalized lines');
    CheckEqual('line one', S.Line(0), 'line 0 content');
    CheckEqual('line two', S.Line(1), 'line 1 content');
    CheckEqual('', S.Line(2), 'out of range is empty');
    CheckEqual('hover', S.Title, 'title set');
    CheckEqual(1, S.AppliedCount, 'applied counted once');
    CheckEqual(0, S.StaleCount, 'no stale on success');
  finally
    S.Free;
  end;
end;

procedure TestStaleFourWays;
var
  S: TEditorHoverState;
  R: TEditorLspResult;
begin
  S := TEditorHoverState.Create;
  try
    S.NoteRequested(7, 3);
    { ① caret 移走 }
    CheckFalse(S.ApplyResult(Res(kHoverJson, eloSuccess), 99, 3),
      'caret moved: dropped');
    { ② 文档版本变 }
    CheckFalse(S.ApplyResult(Res(kHoverJson, eloSuccess), 7, 4),
      'doc version changed: dropped');
    { ③ 结果 pos 不匹配 }
    R := Res(kHoverJson, eloSuccess);
    R.Pos := 8;
    CheckFalse(S.ApplyResult(R, 7, 3), 'result pos mismatch: dropped');
    { ④ 结果 docVersion 不匹配 }
    R := Res(kHoverJson, eloSuccess);
    R.DocVersion := 9;
    CheckFalse(S.ApplyResult(R, 7, 3), 'result version mismatch: dropped');
    CheckEqual(4, S.StaleCount, 'all four counted as stale');
    CheckFalse(S.Active, 'never visible after stale');
    CheckEqual(0, S.AppliedCount, 'stale not counted as applied');
  finally
    S.Free;
  end;
end;

procedure TestErrorOutcome;
var
  S: TEditorHoverState;
begin
  S := TEditorHoverState.Create;
  try
    S.NoteError;
    S.NoteError;
    CheckEqual(2, S.ErrorCount, 'error counted');
    CheckFalse(S.Active, 'error never shows overlay');
    CheckEqual(0, S.AppliedCount, 'error not applied');
  finally
    S.Free;
  end;
end;

procedure TestMalformedAndEmpty;
var
  S: TEditorHoverState;
begin
  S := TEditorHoverState.Create;
  try
    S.NoteRequested(7, 3);
    CheckFalse(S.ApplyResult(Res('{bad', eloSuccess), 7, 3),
      'malformed JSON: not visible');
    S.NoteRequested(7, 3);
    CheckFalse(S.ApplyResult(Res('{"contents":null}', eloSuccess), 7, 3),
      'null contents: not visible');
    S.NoteRequested(7, 3);
    CheckFalse(S.ApplyResult(Res('{"contents":""}', eloSuccess), 7, 3),
      'empty contents: not visible');
    CheckEqual(0, S.AppliedCount, 'none applied');
    CheckEqual(0, S.StaleCount, 'shape failures are not stale');
  finally
    S.Free;
  end;
end;

procedure TestCloseResetsButKeepsCounters;
var
  S: TEditorHoverState;
begin
  S := TEditorHoverState.Create;
  try
    S.NoteRequested(7, 3);
    S.ApplyResult(Res(kHoverJson, eloSuccess), 7, 3);
    S.NoteError;
    S.Close;
    CheckFalse(S.Active, 'close hides overlay');
    CheckEqual(Int64(0), S.LineCount, 'close clears content');
    CheckEqual(Int64(-1), S.PendingPos, 'close resets pos');
    CheckEqual(Int64(-1), S.PendingVersion, 'close resets version');
    CheckEqual(1, S.AppliedCount, 'close keeps applied counter');
    CheckEqual(1, S.ErrorCount, 'close keeps error counter');
  finally
    S.Free;
  end;
end;

procedure TestReopenAfterClose;
var
  S: TEditorHoverState;
begin
  S := TEditorHoverState.Create;
  try
    S.NoteRequested(7, 3);
    S.ApplyResult(Res(kHoverJson, eloSuccess), 7, 3);
    S.Close;
    S.NoteRequested(11, 4);
    CheckTrue(S.ApplyResult(Res(kHoverJson, eloSuccess, 11, 4), 11, 4),
      'reopen after close works');
    CheckTrue(S.Active, 'visible again');
    CheckEqual(2, S.AppliedCount, 'second apply counted');
    CheckEqual(Int64(11), S.PendingPos, 'new pos recorded');
  finally
    S.Free;
  end;
end;

var
  T: TTestSuite;
begin
  T := TTestSuite.Create('tui.editor.lsp.hover.state');
  T.Test('initial empty state (T3.2 L1)', @TestInitialEmpty);
  T.Test('note requested (T3.2 L1)', @TestNoteRequested);
  T.Test('apply success and content (T3.2 L1)', @TestApplySuccess);
  T.Test('four-way stale drop (T3.2 L1)', @TestStaleFourWays);
  T.Test('error outcome (T3.2 L1)', @TestErrorOutcome);
  T.Test('malformed and empty (T3.2 L1)', @TestMalformedAndEmpty);
  T.Test('close resets but keeps counters (T3.2 L1)',
    @TestCloseResetsButKeepsCounters);
  T.Test('reopen after close (T3.2 L1)', @TestReopenAfterClose);
  if not T.Run then
    Halt(1);
end.
