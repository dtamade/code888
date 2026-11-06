program test_lsp_client;

{**
 * T6.0 — 编辑器 LSP 窄口契约骨架。
 *
 * 本文件只覆盖 L2 纯契约（§6.3）：变更记录、能力名/集合文本、
 * `IEditorLspPort` 的引用语义与 `TEditorLspNullPort` 的零开销兜底。
 * 真正的 transport/client/超时/取消/重启门测在 T6.1 扩展本骨架
 * （`code888.lsp.*` + `tests/tui/lsp/fake_server.py`）。
 *}

{$mode objfpc}{$H+}

uses
  nextpas.core.test,
  code888.tui.editor.lsp;

procedure TestChangeMake;
var
  C: TEditorLspChange;
begin
  C := EditorLspChangeMake(12, 3, 'abc');
  CheckEqual(Int64(12), C.StartByte, 'change start byte');
  CheckEqual(Int64(3), C.OldLen, 'change old len');
  CheckEqual('abc', C.NewText, 'change new text');
  C := EditorLspChangeMake(0, 0, '');
  CheckEqual(Int64(0), C.StartByte, 'empty change start');
  CheckEqual('', C.NewText, 'empty change text');
end;

procedure TestCapabilityNames;
var
  C: TEditorLspCapability;
  LSeen: Integer;
begin
  LSeen := 0;
  for C := Low(TEditorLspCapability) to High(TEditorLspCapability) do
  begin
    CheckTrue(EditorLspCapabilityName(C) <> '', 'capability name non-empty');
    CheckTrue(EditorLspCapabilityName(C) <> 'unknown',
      'capability name known');
    Inc(LSeen);
  end;
  CheckEqual(Int64(11), Int64(LSeen), 'eleven capabilities (section 6.3)');
  CheckEqual('diagnostics', EditorLspCapabilityName(elcDiagnostics),
    'diagnostics name');
  CheckEqual('codeAction', EditorLspCapabilityName(elcCodeAction),
    'codeAction name');
end;

procedure TestCapabilitySetText;
var
  S: TEditorLspCapabilities;
begin
  S := [];
  CheckEqual('', EditorLspCapabilitySetToText(S), 'empty set text');
  S := [elcHover];
  CheckEqual('hover', EditorLspCapabilitySetToText(S), 'single capability');
  { 集合文本按枚举序（稳定，便于日志/门测），不是插入序。 }
  S := [elcDiagnostics, elcCompletion, elcDefinition];
  CheckEqual('completion|definition|diagnostics',
    EditorLspCapabilitySetToText(S), 'capability set enum order');
end;

procedure TestNullPort;
var
  P: IEditorLspPort;
  LId: Int64;
  LPayload, LMethod: string;
begin
  P := TEditorLspNullPort.Create;
  { 写方法必须零异常、零副作用（LSP 未启用时的默认实现）。 }
  P.DidOpen('a.pas', 'abc', 'pascal');
  P.DidChange('a.pas', 1, EditorLspChangeMake(1, 1, 'x'));
  P.DidSave('a.pas');
  P.DidClose('a.pas');
  CheckEqual(Int64(0), P.Request('textDocument/hover', '{}'),
    'null request id is zero');
  P.Cancel(99);

  { 轮询恒 False，且出参被清空（不把调用方栈上的旧值当数据）。 }
  LId := 42;
  LPayload := 'sentinel';
  CheckFalse(P.TryTakeResponse(LId, LPayload), 'null has no response');
  CheckEqual(Int64(0), LId, 'null response id cleared');
  CheckEqual('', LPayload, 'null response payload cleared');
  LMethod := 'sentinel';
  LPayload := 'sentinel2';
  CheckFalse(P.TryTakeNotification(LMethod, LPayload),
    'null has no notification');
  CheckEqual('', LMethod, 'null notification method cleared');
  CheckEqual('', LPayload, 'null notification payload cleared');
  CheckTrue(P.Capabilities = [], 'null capabilities empty');
  P := nil;
end;

procedure TestNullPortIsInterface;
var
  P: IEditorLspPort;
begin
  { 接口赋值/释放（引用计数）不得泄漏或异常；空端口可安全替换为 nil。 }
  P := TEditorLspNullPort.Create;
  CheckTrue(P <> nil, 'null port assigned to interface');
  P.DidSave('x');
  P := nil;
  CheckTrue(P = nil, 'null port released');
end;

var
  T: TTestSuite;
begin
  T := TTestSuite.Create('tui-editor-lsp-port');
  T.Test('change make (T6.0)', @TestChangeMake);
  T.Test('capability names (T6.0)', @TestCapabilityNames);
  T.Test('capability set text (T6.0)', @TestCapabilitySetText);
  T.Test('null port (T6.0)', @TestNullPort);
  T.Test('null port interface (T6.0)', @TestNullPortIsInterface);
  if not T.Run then
    Halt(1);
end.
