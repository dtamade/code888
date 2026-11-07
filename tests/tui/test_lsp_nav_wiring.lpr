program test_lsp_nav_wiring;

{**
 * T6.3 L4b — definition/references 接线门测（页控层，零 IO/线程/进程）。
 *
 * 覆盖：
 *   ① 键路：Alt+D / Alt+F 被判定为 LSP 动作，且不夺普通可打印字符；
 *   ② 能力门：未声明 → 零请求 + 显式提示（不静默）；
 *   ③ definition 同文件：结果换算成字节后 MoveTo 到位（不留旧位置）；
 *   ④ definition 无目标：不跳、计数（用户按键必有反应）；
 *   ⑤ references：结果进列表、行文可读、可移动选择、Enter 跳转并关列表；
 *   ⑥ references 空结果：不弹空列表；关闭撤销 pending。
 *
 * 失败即 Halt(1)。
 *}

{$mode objfpc}{$H+}

uses
  nextpas.core.base,
  nextpas.core.test,
  nextpas.core.tui.event,
  code888.tui.app,
  code888.tui.port,
  code888.tui.theme,
  code888.tui.editor.lsp,
  code888.tui.editor.lsp.requests,
  code888.tui.editor.navkey,
  code888.tui.session.editor;

const
  kPath = '/w/a.pas';

type
  TFakePort = class(TObject, IEditorLspPort)
  private
    FRefCount: Integer;
  protected
    function _AddRef: LongInt; cdecl;
    function _Release: LongInt; cdecl;
    function QueryInterface(constref IID: TGUID; out Obj): LongInt; cdecl;
  public
    NextId: Int64;
    NRequest, NCancel: Integer;
    LastMethod: string;
    constructor Create;
    procedure DidOpen(const APath, AText, ALangId: string);
    procedure DidChange(const APath: string; AVersion: Int64;
      const AChange: TEditorLspChange);
    procedure DidSave(const APath: string);
    procedure DidClose(const APath: string);
    function Request(const AMethod, AParamsJson: string): Int64;
    procedure Cancel(ARequestId: Int64);
    function TryTakeResponse(out ARequestId: Int64;
      out APayloadJson: string): Boolean;
    function TryTakeNotification(out AMethod, APayloadJson: string): Boolean;
    function Capabilities: TEditorLspCapabilities;
  end;

function TFakePort._AddRef: LongInt; cdecl;
begin
  Inc(FRefCount);
  Result := FRefCount;
end;

function TFakePort._Release: LongInt; cdecl;
begin
  Dec(FRefCount);
  Result := FRefCount;
end;

function TFakePort.QueryInterface(constref IID: TGUID; out Obj): LongInt; cdecl;
begin
  if GetInterface(IID, Obj) then
    Result := 0
  else
    Result := -1;
end;

constructor TFakePort.Create;
begin
  inherited Create;
  FRefCount := 0;
  NextId := 400;
  NRequest := 0;
  NCancel := 0;
  LastMethod := '';
end;

procedure TFakePort.DidOpen(const APath, AText, ALangId: string);
begin
end;

procedure TFakePort.DidChange(const APath: string; AVersion: Int64;
  const AChange: TEditorLspChange);
begin
end;

procedure TFakePort.DidSave(const APath: string);
begin
end;

procedure TFakePort.DidClose(const APath: string);
begin
end;

function TFakePort.Request(const AMethod, AParamsJson: string): Int64;
begin
  Inc(NRequest);
  LastMethod := AMethod;
  Result := NextId;
  Inc(NextId);
end;

procedure TFakePort.Cancel(ARequestId: Int64);
begin
  Inc(NCancel);
end;

function TFakePort.TryTakeResponse(out ARequestId: Int64;
  out APayloadJson: string): Boolean;
begin
  ARequestId := 0;
  APayloadJson := '';
  Result := False;
end;

function TFakePort.TryTakeNotification(out AMethod,
  APayloadJson: string): Boolean;
begin
  AMethod := '';
  APayloadJson := '';
  Result := False;
end;

function TFakePort.Capabilities: TEditorLspCapabilities;
begin
  Result := [];
end;

{ ── 辅助 ── }

const
  kParams = '{"textDocument":{"uri":"file:///w/a.pas"},' +
    '"position":{"line":0,"character":0}}';
  kText = 'begin'#10'  Foo'#10'end.'#10;

function AltKey(ACh: Char): TKeyEvent;
begin
  Result := Default(TKeyEvent);
  Result.Code := kcChar;
  Result.Ch := LongWord(Ord(ACh));    { TKeyEvent.Ch 是码点（LongWord） }
  Result.Modifiers := [kmAlt];
end;

procedure OpenCtl(var ACtl: TEditorPageCtl; var ATheme: TTuiTheme);
var
  LNote: string;
  LStatus: TuiFileReadStatus;
begin
  ATheme := TuiThemeBuild(ttGrokNight);
  ACtl := TEditorPageCtl.Create(ATheme);
  LStatus := tfrOk;
  ACtl.Open(kPath, kText, LStatus, Int64(System.Length(kText)), False, True,
    '', LNote);
end;

function DefResult(const APayload: string;
  AOutcome: TEditorLspOutcome): TEditorLspResult;
begin
  Result.Feature := elfDefinition;
  Result.RequestId := 1;
  Result.Gen := 0;
  Result.Pos := 0;
  Result.DocVersion := 0;
  Result.PayloadJson := APayload;
  Result.Outcome := AOutcome;
  Result.ErrorCode := 0;
  Result.ErrorMessage := '';
end;

function RefResult(const APayload: string;
  AOutcome: TEditorLspOutcome): TEditorLspResult;
begin
  Result := DefResult(APayload, AOutcome);
  Result.Feature := elfReferences;
end;

{ ── ① 键路 ── }

procedure TestKeyTable;
var
  R: TEditorNavKeyResult;
  LEv: TKeyEvent;
begin
  R := EditorNavKey(AltKey('d'), npNone);
  CheckEqual(Int64(Ord(naLspDefinition)), Int64(Ord(R.Action)),
    'Alt+D is definition');
  R := EditorNavKey(AltKey('D'), npNone);
  CheckEqual(Int64(Ord(naLspDefinition)), Int64(Ord(R.Action)),
    'Alt+Shift+D also definition');
  R := EditorNavKey(AltKey('f'), npNone);
  CheckEqual(Int64(Ord(naLspReferences)), Int64(Ord(R.Action)),
    'Alt+F is references');
  { 普通可打印字符不被夺。 }
  LEv := Default(TKeyEvent);
  LEv.Code := kcChar;
  LEv.Ch := LongWord(Ord('d'));
  R := EditorNavKey(LEv, npNone);
  CheckEqual(Int64(Ord(naNone)), Int64(Ord(R.Action)),
    'plain d not captured');
  { 既有 Alt+G/R/M 不变。 }
  R := EditorNavKey(AltKey('g'), npNone);
  CheckEqual(Int64(Ord(naArmMarkJump)), Int64(Ord(R.Action)),
    'Alt+G still mark jump');
  R := EditorNavKey(AltKey('r'), npNone);
  CheckEqual(Int64(Ord(naArmRegister)), Int64(Ord(R.Action)),
    'Alt+R still register');
end;

{ ── ② 能力门 ── }

procedure TestCapGate;
var
  Ctl: TEditorPageCtl;
  Th: TTuiTheme;
  Port: TFakePort;
begin
  OpenCtl(Ctl, Th);
  Port := TFakePort.Create;
  try
    Ctl.CompLspSetPort(Port as IEditorLspPort);
    Ctl.CompLspSetCapabilities([], '');
    Ctl.DefinitionStart(kParams);
    CheckEqual(0, Port.NRequest, 'no capability: no definition request');
    Ctl.ReferencesStart(kParams);
    CheckEqual(0, Port.NRequest, 'no capability: no references request');

    Ctl.CompLspSetCapabilities([elcDefinition, elcReferences], '');
    Ctl.DefinitionStart(kParams);
    CheckEqual(1, Port.NRequest, 'definition request sent');
    CheckEqual('textDocument/definition', Port.LastMethod, 'definition method');
    Ctl.ReferencesStart(kParams);
    CheckEqual(2, Port.NRequest, 'references request sent');
    CheckEqual('textDocument/references', Port.LastMethod, 'references method');
  finally
    Port.Free;
    Ctl.Free;
  end;
end;

{ ── ③ definition 同文件跳转 ── }

procedure TestDefinitionSameFile;
var
  Ctl: TEditorPageCtl;
  Th: TTuiTheme;
  Port: TFakePort;
  R: TEditorLspResult;
  LEffects: array[0..0] of TTuiEffect;
begin
  OpenCtl(Ctl, Th);
  Port := TFakePort.Create;
  try
    Ctl.CompLspSetPort(Port as IEditorLspPort);
    Ctl.CompLspSetCapabilities([elcDefinition], '');
    LEffects[0] := Default(TTuiEffect);
    { 同文件：第 2 行（0-based 1）第 2 列 → 期望跳到 'begin\n  Foo' 的字节。 }
    R := DefResult('{"uri":"file:///w/a.pas","range":{"start":' +
      '{"line":1,"character":2},"end":{"line":1,"character":5}}}', eloSuccess);
    Ctl.CaretMoveProbe(0, 0);
    Ctl.DefinitionApply(R, LEffects);
    CheckEqual(Int64(8), Ctl.CaretByteProbe, 'jumped to line 1 col 2');
    CheckEqual(Int64(Ord(efNone)), Int64(Ord(LEffects[0].Kind)),
      'same file: no file-open effect');
  finally
    Port.Free;
    Ctl.Free;
  end;
end;

{ ── ④ definition 无目标 ── }

procedure TestDefinitionNoTarget;
var
  Ctl: TEditorPageCtl;
  Th: TTuiTheme;
  Port: TFakePort;
  R: TEditorLspResult;
  LEffects: array[0..0] of TTuiEffect;
begin
  OpenCtl(Ctl, Th);
  Port := TFakePort.Create;
  try
    Ctl.CompLspSetPort(Port as IEditorLspPort);
    Ctl.CompLspSetCapabilities([elcDefinition], '');
    Ctl.CaretMoveProbe(0, 0);
    LEffects[0] := Default(TTuiEffect);
    R := DefResult('null', eloSuccess);
    Ctl.DefinitionApply(R, LEffects);
    CheckEqual(Int64(0), Ctl.CaretByteProbe, 'no target: caret not moved');
    CheckEqual(1, Ctl.DefinitionStaleCount, 'no target counted');

    { 错误响应：计数、不跳。 }
    R := DefResult('{"error":{"code":-32001,"message":"t"}}', eloError);
    Ctl.DefinitionApply(R, LEffects);
    CheckEqual(1, Ctl.DefinitionErrorCount, 'error counted');
    CheckEqual(Int64(0), Ctl.CaretByteProbe, 'error: caret not moved');
  finally
    Port.Free;
    Ctl.Free;
  end;
end;

{ ── ④b 跨文件：行列待决（不是字节 0） ── }

procedure TestDefinitionCrossFilePendingLine;
var
  Ctl: TEditorPageCtl;
  Th: TTuiTheme;
  Port: TFakePort;
  R: TEditorLspResult;
  LEffects: array[0..0] of TTuiEffect;
begin
  OpenCtl(Ctl, Th);
  Port := TFakePort.Create;
  try
    Ctl.CompLspSetPort(Port as IEditorLspPort);
    Ctl.CompLspSetCapabilities([elcDefinition], '');
    Ctl.CaretMoveProbe(0, 0);
    LEffects[0] := Default(TTuiEffect);
    { 跨文件目标：第 3 行第 4 列。必须留下 efFileOpen 且**记录行列**
      （不是字节 0，否则打开后停在文首而不是定义处）。 }
    R := DefResult('{"uri":"file:///w/other.pas","range":{"start":' +
      '{"line":3,"character":4},"end":{"line":3,"character":8}}}', eloSuccess);
    Ctl.DefinitionApply(R, LEffects);
    CheckEqual(Int64(Ord(efFileOpen)), Int64(Ord(LEffects[0].Kind)),
      'cross-file: file-open effect');
    CheckTrue(Pos('other.pas', LEffects[0].Payload) > 0,
      'cross-file: effect carries target path');
    CheckEqual(3, Ctl.PendingNavLine, 'cross-file: line stashed (not byte 0)');
    CheckEqual(0, Ctl.CaretByteProbe, 'cross-file: caret untouched for now');
  finally
    Port.Free;
    Ctl.Free;
  end;
end;

{ ── ⑤ references 列表 + 跳转 ── }

procedure TestReferencesList;
var
  Ctl: TEditorPageCtl;
  Th: TTuiTheme;
  Port: TFakePort;
  R: TEditorLspResult;
  LEffects: array[0..0] of TTuiEffect;
begin
  OpenCtl(Ctl, Th);
  Port := TFakePort.Create;
  try
    Ctl.CompLspSetPort(Port as IEditorLspPort);
    Ctl.CompLspSetCapabilities([elcReferences], '');
    Ctl.ReferencesStart(kParams);        { 建立发起位置/版本（迟到校验用） }
    R := RefResult('[{"uri":"file:///w/a.pas","range":{"start":' +
      '{"line":1,"character":2},"end":{"line":1,"character":5}}},' +
      '{"uri":"file:///w/b.pas","range":{"start":' +
      '{"line":3,"character":1},"end":{"line":3,"character":4}}}]', eloSuccess);
    Ctl.ReferencesApply(R);
    CheckTrue(Ctl.ReferencesActive, 'list shown');
    CheckEqual(2, Ctl.ReferenceCount, 'two references');
    CheckTrue(Pos('b.pas', Ctl.ReferenceText(1)) > 0, 'row shows basename');
    CheckEqual(0, Ctl.ReferenceSelected, 'initial selection');

    Ctl.ReferenceMove(1);
    CheckEqual(1, Ctl.ReferenceSelected, 'selection moved');
    Ctl.ReferenceMove(1);
    CheckEqual(0, Ctl.ReferenceSelected, 'selection wrapped');

    { Enter 跳转同文件项：列表关闭 + caret 到位。 }
    LEffects[0] := Default(TTuiEffect);
    Ctl.CaretMoveProbe(0, 0);
    CheckTrue(Ctl.ReferenceJump(0, LEffects), 'jump ok');
    CheckFalse(Ctl.ReferencesActive, 'list closed after jump');
    CheckEqual(Int64(8), Ctl.CaretByteProbe, 'jumped to first ref');
  finally
    Port.Free;
    Ctl.Free;
  end;
end;

{ ── ⑤b references 迟到丢弃 ── }

procedure TestReferencesStale;
var
  Ctl: TEditorPageCtl;
  Th: TTuiTheme;
  Port: TFakePort;
  R: TEditorLspResult;
begin
  OpenCtl(Ctl, Th);
  Port := TFakePort.Create;
  try
    Ctl.CompLspSetPort(Port as IEditorLspPort);
    Ctl.CompLspSetCapabilities([elcReferences], '');
    Ctl.ReferencesStart(kParams);
    { 结果带着**别的**文档版本回来（用户已编辑/换文件）→ 必须丢弃，
      否则旧位置的引用列表会挂在新内容上。 }
    R := RefResult('[{"uri":"file:///w/a.pas","range":{"start":' +
      '{"line":0,"character":0},"end":{"line":0,"character":1}}}]', eloSuccess);
    R.DocVersion := Ctl.DocVersion + 5;
    Ctl.ReferencesApply(R);
    CheckFalse(Ctl.ReferencesActive, 'stale references: no list');
    CheckEqual(1, Ctl.ReferencesStaleCount, 'stale counted');
  finally
    Port.Free;
    Ctl.Free;
  end;
end;

{ ── ⑥ 空结果 / 关闭 ── }

procedure TestEmptyAndClose;
var
  Ctl: TEditorPageCtl;
  Th: TTuiTheme;
  Port: TFakePort;
  R: TEditorLspResult;
begin
  OpenCtl(Ctl, Th);
  Port := TFakePort.Create;
  try
    Ctl.CompLspSetPort(Port as IEditorLspPort);
    Ctl.CompLspSetCapabilities([elcReferences], '');

    { 空数组：不弹空列表。 }
    Ctl.ReferencesStart(kParams);
    R := RefResult('[]', eloSuccess);
    Ctl.ReferencesApply(R);
    CheckFalse(Ctl.ReferencesActive, 'empty: no empty panel');
    CheckEqual(0, Ctl.ReferenceCount, 'empty: zero rows');

    { 有结果后关闭：先发一次请求建立 pending，再关闭 → 必须撤 pending + 清态。
      （若直接 Apply 而不 Start，本就没有 pending，Cancel 不会到端口——
      那样断言 'pending cancelled' 是不严谨的。） }
    R := RefResult('[{"uri":"file:///w/a.pas","range":{"start":' +
      '{"line":0,"character":0},"end":{"line":0,"character":1}}}]', eloSuccess);
    Ctl.ReferencesStart(kParams);
    { 本腿此前已 Start 过一次（空数组那段），故这里累计到 2。 }
    CheckEqual(2, Port.NRequest, 'references request sent before close');
    Ctl.ReferencesApply(R);
    CheckTrue(Ctl.ReferencesActive, 'shown');
    { 再次 Start 造一个真正在飞的 pending，然后关闭。 }
    Ctl.ReferencesStart(kParams);
    Ctl.ReferencesClose;
    CheckFalse(Ctl.ReferencesActive, 'closed');
    CheckEqual(0, Ctl.ReferenceCount, 'rows cleared');
    CheckTrue(Port.NCancel >= 1, 'pending cancelled');
  finally
    Port.Free;
    Ctl.Free;
  end;
end;

var
  T: TTestSuite;

begin
  T := TTestSuite.Create('tui.editor.lsp.nav.wiring');
  T.Test('lsp nav key table (T6.3 L4b)', @TestKeyTable);
  T.Test('lsp nav capability gate (T6.3 L4b)', @TestCapGate);
  T.Test('lsp definition same-file jump (T6.3 L4b)',
    @TestDefinitionSameFile);
  T.Test('lsp definition no target (T6.3 L4b)', @TestDefinitionNoTarget);
  T.Test('lsp definition cross-file pending (T6.3 L4b)',
    @TestDefinitionCrossFilePendingLine);
  T.Test('lsp references list (T6.3 L4b)', @TestReferencesList);
  T.Test('lsp references stale drop (T6.3 L4b)', @TestReferencesStale);
  T.Test('lsp references empty/close (T6.3 L4b)', @TestEmptyAndClose);
  if not T.Run then
    Halt(1);
end.
