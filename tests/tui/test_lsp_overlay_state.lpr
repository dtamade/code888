program test_lsp_overlay_state;

{**
 * T3.2 L2 — LSP 浮层共享骨架 + 两个子类的门测（零 IO / 零页控 / 零端口）。
 *
 * 钉住「复用度」：同一套 IsStale / 三计数 / Close / Active 被 hover 与
 * signature 两个子类共用，行为逐项等值；骨架自身也可直驱。
 * 同时验证：构造期不依赖 virtual 派发（初始内容为空）、Hide 清内容、
 * LspText 组装 i/n 尾巴、本地回退留页控（模型不产本地文本）。
 *}

{$mode objfpc}{$H+}

uses
  nextpas.core.base,
  nextpas.core.test,
  code888.tui.editor.lsp,
  code888.tui.editor.lsp.requests,
  code888.tui.editor.lsp.hover,
  code888.tui.editor.lsp.overlay.state,
  code888.tui.editor.lsp.hover.state,
  code888.tui.editor.lsp.signature.state;

const
  kHoverJson = '{"contents":"line one\nline two"}';
  kSigJson = '{"signatures":[{"label":"f(a, b)",' +
    '"parameters":[{"label":"a"},{"label":"b"}]}],' +
    '"activeParameter":1}';

function Res(const APayload: string; AOutcome: TEditorLspOutcome;
  AFeature: TEditorLspFeature; APos: Int64 = 7;
  ADocVersion: Int64 = 3): TEditorLspResult;
begin
  Result.Feature := AFeature;
  Result.RequestId := 1;
  Result.Gen := 0;
  Result.Pos := APos;
  Result.DocVersion := ADocVersion;
  Result.PayloadJson := APayload;
  Result.Outcome := AOutcome;
  Result.ErrorCode := 0;
  Result.ErrorMessage := '';
end;

{ ── ① 骨架直驱：六个标量 + IsStale + 计数 + Close ── }
procedure TestSkeletonDirect;
var
  S: TEditorLspOverlayState;
  R: TEditorLspResult;
begin
  S := TEditorLspOverlayState.Create;
  try
    CheckFalse(S.Active, 'initial inactive');
    CheckEqual(Int64(-1), S.PendingPos, 'initial pos');
    CheckEqual(0, S.StaleCount, 'initial stale');
    S.NoteRequested(7, 3);
    CheckEqual(Int64(7), S.PendingPos, 'pos recorded');
    R := Res('', eloSuccess, elfHover);
    CheckFalse(S.IsStale(R, 7, 3), 'matching result is fresh');
    CheckTrue(S.IsStale(R, 99, 3), 'caret moved is stale');
    CheckEqual(1, S.StaleCount, 'stale counted by skeleton');
    S.NoteError;
    CheckEqual(1, S.ErrorCount, 'error counted');
    S.NoteApplied;
    CheckTrue(S.Active, 'note applied activates');
    CheckEqual(1, S.AppliedCount, 'applied counted');
    S.Close;
    CheckFalse(S.Active, 'close deactivates');
    CheckEqual(Int64(-1), S.PendingPos, 'close resets pos');
    CheckEqual(1, S.AppliedCount, 'close keeps counters');
  finally
    S.Free;
  end;
end;

{ ── ② 两个子类共享同一套陈旧闸（复用度核心证据）── }
procedure TestSharedStaleGate;
var
  H: TEditorHoverState;
  G: TEditorSignatureState;
  R: TEditorLspResult;
begin
  H := TEditorHoverState.Create;
  G := TEditorSignatureState.Create;
  try
    H.NoteRequested(7, 3);
    G.NoteRequested(7, 3);
    R := Res(kHoverJson, eloSuccess, elfHover, 8, 3);
    CheckFalse(H.ApplyResult(R, 7, 3), 'hover: pos mismatch dropped');
    R := Res(kSigJson, eloSuccess, elfSignature, 8, 3);
    CheckFalse(G.ApplyResult(R, 7, 3), 'sig: pos mismatch dropped');
    CheckEqual(H.StaleCount, G.StaleCount, 'both subclasses share stale gate');
    CheckEqual(1, H.StaleCount, 'exactly one stale each');
    CheckFalse(H.Active, 'hover not active after stale');
    CheckFalse(G.Active, 'sig not active after stale');
  finally
    H.Free; G.Free;
  end;
end;

{ ── ③ 两个子类成功路径：内容各自解析、计数共享 ── }
procedure TestBothApplySuccess;
var
  H: TEditorHoverState;
  G: TEditorSignatureState;
begin
  H := TEditorHoverState.Create;
  G := TEditorSignatureState.Create;
  try
    H.NoteRequested(7, 3);
    G.NoteRequested(7, 3);
    CheckTrue(H.ApplyResult(Res(kHoverJson, eloSuccess, elfHover), 7, 3),
      'hover applies');
    CheckTrue(G.ApplyResult(Res(kSigJson, eloSuccess, elfSignature), 7, 3),
      'sig applies');
    CheckEqual(2, H.LineCount, 'hover parsed two lines');
    CheckEqual('line one', H.Line(0), 'hover line content');
    CheckTrue(Pos('f(a, b)', G.LspText) > 0, 'sig text has label');
    CheckTrue(Pos('2/2', G.LspText) > 0, 'sig text has i/n tail');
    CheckEqual(H.AppliedCount, G.AppliedCount, 'shared applied counter');
  finally
    H.Free; G.Free;
  end;
end;

{ ── ④ 构造不依赖 virtual：初始内容确为空，Close/Hide 真清内容 ── }
procedure TestConstructAndHide;
var
  H: TEditorHoverState;
  G: TEditorSignatureState;
begin
  H := TEditorHoverState.Create;
  G := TEditorSignatureState.Create;
  try
    CheckEqual(Int64(0), H.LineCount, 'hover initial empty content');
    CheckEqual('', G.LspText, 'sig initial empty content');
    H.NoteRequested(7, 3);
    H.ApplyResult(Res(kHoverJson, eloSuccess, elfHover), 7, 3);
    CheckEqual(2, H.LineCount, 'hover populated');
    H.Close;
    CheckEqual(Int64(0), H.LineCount, 'hover close clears content');
    CheckEqual('', G.LspText, 'sig never populated');
  finally
    H.Free; G.Free;
  end;
end;

{ ── ⑤ 错误/畸形各自 fail-soft，不污染另一子系统 ── }
procedure TestIndependentFailSoft;
var
  H: TEditorHoverState;
  G: TEditorSignatureState;
begin
  H := TEditorHoverState.Create;
  G := TEditorSignatureState.Create;
  try
    H.NoteRequested(7, 3);
    CheckFalse(H.ApplyResult(Res('{bad', eloSuccess, elfHover), 7, 3),
      'hover malformed: no overlay');
    H.NoteError;
    CheckEqual(1, H.ErrorCount, 'hover error counted');
    CheckEqual(0, G.ErrorCount, 'sig error independent');
    G.NoteRequested(7, 3);
    CheckTrue(G.ApplyResult(Res(kSigJson, eloSuccess, elfSignature), 7, 3),
      'sig still applies after hover failure');
    CheckTrue(G.Active, 'sig active');
  finally
    H.Free; G.Free;
  end;
end;

var
  T: TTestSuite;
begin
  T := TTestSuite.Create('tui.editor.lsp.overlay.state');
  T.Test('skeleton direct (T3.2 L2)', @TestSkeletonDirect);
  T.Test('shared stale gate across subclasses (T3.2 L2)',
    @TestSharedStaleGate);
  T.Test('both subclasses apply success (T3.2 L2)', @TestBothApplySuccess);
  T.Test('construct and hide clear content (T3.2 L2)',
    @TestConstructAndHide);
  T.Test('independent fail-soft (T3.2 L2)', @TestIndependentFailSoft);
  if not T.Run then
    Halt(1);
end.
