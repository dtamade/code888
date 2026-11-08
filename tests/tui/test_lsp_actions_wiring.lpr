program test_lsp_l6_wiring;

{**
 * T6.3 L6b — code action / format / 去尾空格 接线门测（页控层，零 IO）。
 *
 * 8 腿：
 *   ① 键表：Alt+A / Alt+Shift+F 判定，普通 a/f 不被夺，既有键不变；
 *   ② codeAction 能力门 + 选单（edit 形/command 形都可见）；
 *   ③ command 形应用 → 只提示不执行（不伪造）；
 *   ④ edit 形应用 → 提案交给 rename 通道（预览开）；
 *   ⑤ format 应用 → 一次 ReplaceContent（单撤销步）+ caret 钳制；
 *   ⑥ format 边界：无改动不产生撤销步、畸形/迟到零副作用；
 *   ⑦ 去尾空格：全文件生效、返回改动行数、无尾空格时返 0（不产生空撤销步）；
 *   ⑧ 关面清态。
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
  kUri = 'file:///w/a.pas';
  kText = 'aaa'#10'bbb   '#10'ccc'#9#10;
  kInit = '{"capabilities":{"codeActionProvider":true,' +
    '"documentFormattingProvider":true}}';
  kParams = '{"textDocument":{"uri":"file:///w/a.pas"},' +
    '"position":{"line":0,"character":0}}';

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
    NRequest: Integer;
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
  NextId := 900;
  NRequest := 0;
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

function AltKey(ACh: Char; AShift: Boolean = False): TKeyEvent;
begin
  Result := Default(TKeyEvent);
  Result.Code := kcChar;
  Result.Ch := LongWord(Ord(ACh));
  Result.Modifiers := [kmAlt];
  if AShift then
    Result.Modifiers := Result.Modifiers + [kmShift];
end;

procedure OpenCtl(var ACtl: TEditorPageCtl; var ATheme: TTuiTheme;
  const AText: string);
var
  LNote: string;
  LStatus: TuiFileReadStatus;
begin
  ATheme := TuiThemeBuild(ttGrokNight);
  ACtl := TEditorPageCtl.Create(ATheme);
  LStatus := tfrOk;
  ACtl.Open(kPath, AText, LStatus, Int64(System.Length(AText)), False, True,
    '', LNote);
end;

function ActionResult(const APayload: string;
  AOutcome: TEditorLspOutcome): TEditorLspResult;
begin
  Result.Feature := elfCodeAction;
  Result.RequestId := 1;
  Result.Gen := 0;
  Result.Pos := 0;
  Result.DocVersion := 0;
  Result.PayloadJson := APayload;
  Result.Outcome := AOutcome;
  Result.ErrorCode := 0;
  Result.ErrorMessage := '';
end;

function FmtResult(const APayload: string;
  AOutcome: TEditorLspOutcome): TEditorLspResult;
begin
  Result := ActionResult(APayload, AOutcome);
  Result.Feature := elfFormat;
end;

procedure Setup(var ACtl: TEditorPageCtl; var APort: TFakePort);
begin
  ACtl.CompLspSetPort(APort as IEditorLspPort);
  ACtl.CompLspSetCapabilities([elcCodeAction, elcFormat], kInit);
end;

{ ── ① 键表 ── }

procedure TestKeyTable;
var
  R: TEditorNavKeyResult;
  E: TKeyEvent;
begin
  R := EditorNavKey(AltKey('a'), npNone);
  CheckEqual(Int64(Ord(naLspCodeAction)), Int64(Ord(R.Action)),
    'Alt+A code action');
  R := EditorNavKey(AltKey('f', True), npNone);
  CheckEqual(Int64(Ord(naLspFormat)), Int64(Ord(R.Action)),
    'Alt+Shift+F format');
  E := Default(TKeyEvent);
  E.Code := kcChar;
  E.Ch := LongWord(Ord('a'));
  R := EditorNavKey(E, npNone);
  CheckEqual(Int64(Ord(naNone)), Int64(Ord(R.Action)), 'plain a not captured');
  { Alt+F 仍是 references（未与 Alt+Shift+F 冲突）。 }
  R := EditorNavKey(AltKey('f'), npNone);
  CheckEqual(Int64(Ord(naLspReferences)), Int64(Ord(R.Action)),
    'Alt+F still references');
  R := EditorNavKey(AltKey('d'), npNone);
  CheckEqual(Int64(Ord(naLspDefinition)), Int64(Ord(R.Action)), 'Alt+D intact');
  R := EditorNavKey(AltKey('o'), npNone);
  CheckEqual(Int64(Ord(naLspOutline)), Int64(Ord(R.Action)), 'Alt+O intact');
end;

{ ── ② 能力门 + 选单 ── }

procedure TestActionList;
var
  Ctl: TEditorPageCtl;
  Th: TTuiTheme;
  Port: TFakePort;
  R: TEditorLspResult;
begin
  OpenCtl(Ctl, Th, kText);
  Port := TFakePort.Create;
  try
    Ctl.CompLspSetPort(Port as IEditorLspPort);
    Ctl.CompLspSetCapabilities([], '');
    Ctl.ActionStart(kParams);
    CheckEqual(0, Port.NRequest, 'no capability: no request');
    Setup(Ctl, Port);
    Ctl.ActionStart(kParams);
    CheckEqual(1, Port.NRequest, 'capability: request sent');
    CheckEqual('textDocument/codeAction', Port.LastMethod, 'codeAction method');

    R := ActionResult('{"result":[' +
      '{"title":"Fix it","kind":"quickfix","edit":{"changes":{}}},' +
      '{"title":"Lint","command":"lint.run"}]}', eloSuccess);
    R.DocVersion := Ctl.DocVersion;
    Ctl.ActionApply(R);
    CheckTrue(Ctl.ActionActive, 'action list shown');
    CheckEqual(2, Ctl.ActionCount, 'two actions');
    CheckTrue(Pos('Fix it', Ctl.ActionText(0)) > 0, 'first row');
    CheckTrue(Pos('暂不支持', Ctl.ActionText(1)) > 0, 'command row shows reason');
  finally
    Port.Free;
    Ctl.Free;
  end;
end;

{ ── ③ command 形应用只提示 ── }

procedure TestCommandNotExecuted;
var
  Ctl: TEditorPageCtl;
  Th: TTuiTheme;
  Port: TFakePort;
  R: TEditorLspResult;
begin
  OpenCtl(Ctl, Th, kText);
  Port := TFakePort.Create;
  try
    Setup(Ctl, Port);
    Ctl.ActionStart(kParams);
    R := ActionResult('{"result":[{"title":"Lint","command":"lint.run"}]}',
      eloSuccess);
    R.DocVersion := Ctl.DocVersion;
    Ctl.ActionApply(R);
    CheckFalse(Ctl.ActionApplySelected, 'command not applied');
    CheckTrue(Ctl.ActionActive, 'panel stays open');
    CheckFalse(Ctl.RenameActive, 'no rename preview for command');
    { 关键区分：command 形必须是**主动拒绝**（计数 +1），不能靠「edit 为空
      导致解析失败」碰巧不应用——否则删掉 CanApply 检查门测看不出（负控已
      指出这层遮蔽）。 }
    CheckEqual(1, Ctl.ActionRefusedCount, 'command explicitly refused');
    CheckEqual(0, Ctl.ActionErrorCount, 'refusal is not an error path');
  finally
    Port.Free;
    Ctl.Free;
  end;
end;

{ ── ④ edit 形应用 → 复用 rename 通道 ── }

procedure TestEditGoesToRenameChannel;
var
  Ctl: TEditorPageCtl;
  Th: TTuiTheme;
  Port: TFakePort;
  R: TEditorLspResult;
  LBefore: string;
begin
  OpenCtl(Ctl, Th, kText);
  Port := TFakePort.Create;
  try
    Setup(Ctl, Port);
    Ctl.ActionStart(kParams);
    { edit 直接给 documentChanges（当前文件、version null 不校验）。 }
    R := ActionResult('{"result":[{"title":"Organize","kind":' +
      '"source.organizeImports","edit":{"documentChanges":[' +
      '{"textDocument":{"uri":"' + kUri + '","version":null},' +
      '"edits":[{"range":{"start":{"line":0,"character":0},' +
      '"end":{"line":0,"character":3}},"newText":"AAA"}]}]}}]}', eloSuccess);
    R.DocVersion := Ctl.DocVersion;
    Ctl.ActionApply(R);
    CheckTrue(Ctl.ActionActive, 'list shown');
    CheckTrue(Ctl.ActionIsOrganizeImports(0), 'organize flagged');
    LBefore := Ctl.ContentProbe;
    CheckTrue(Ctl.ActionApplySelected, 'edit action yields proposal');
    CheckFalse(Ctl.ActionActive, 'action list closed');
    CheckTrue(Ctl.RenameActive, 'rename preview opened (shared channel)');
    CheckEqual(LBefore, Ctl.ContentProbe, 'no content change before confirm');
    { 确认走 rename 通道：单撤销步应用。 }
    CheckTrue(Ctl.RenameConfirm, 'confirm applies');
    CheckTrue(Pos('AAA', Ctl.ContentProbe) > 0, 'edit applied after confirm');
  finally
    Port.Free;
    Ctl.Free;
  end;
end;

{ ── ⑤ format 应用 ── }

procedure TestFormatApply;
var
  Ctl: TEditorPageCtl;
  Th: TTuiTheme;
  Port: TFakePort;
  R: TEditorLspResult;
begin
  OpenCtl(Ctl, Th, kText);
  Port := TFakePort.Create;
  try
    Setup(Ctl, Port);
    Ctl.FormatStart(kParams);
    CheckEqual(1, Port.NRequest, 'format request sent');
    CheckEqual('textDocument/formatting', Port.LastMethod, 'format method');
    { 把第 1 行 'bbb   ' 整行替换为 'bbb'（去尾空格由 server 做）。 }
    R := FmtResult('{"result":[{"range":{"start":{"line":1,"character":0},' +
      '"end":{"line":1,"character":6}},"newText":"bbb"}]}', eloSuccess);
    R.DocVersion := Ctl.DocVersion;
    Ctl.FormatApply(R);
    CheckEqual(1, Ctl.FormatAppliedCount, 'format applied');
    CheckTrue(Pos('bbb'#10, Ctl.ContentProbe) > 0, 'trailing spaces removed');
  finally
    Port.Free;
    Ctl.Free;
  end;
end;

{ ── ⑥ format 边界 ── }

procedure TestFormatBoundaries;
var
  Ctl: TEditorPageCtl;
  Th: TTuiTheme;
  Port: TFakePort;
  R: TEditorLspResult;
  LBefore: string;
begin
  OpenCtl(Ctl, Th, kText);
  Port := TFakePort.Create;
  try
    Setup(Ctl, Port);
    { 无改动（null）→ 不应用、不产生撤销步。 }
    Ctl.FormatStart(kParams);
    R := FmtResult('null', eloSuccess);
    R.DocVersion := Ctl.DocVersion;
    Ctl.FormatApply(R);
    CheckEqual(0, Ctl.FormatAppliedCount, 'null: not applied');
    { 畸形 → 零副作用。 }
    LBefore := Ctl.ContentProbe;
    Ctl.FormatStart(kParams);
    R := FmtResult('{oops', eloSuccess);
    R.DocVersion := Ctl.DocVersion;
    Ctl.FormatApply(R);
    CheckEqual(1, Ctl.FormatErrorCount, 'malformed counted');
    CheckEqual(LBefore, Ctl.ContentProbe, 'malformed: no change');
    { 迟到 → 零副作用。 }
    Ctl.FormatStart(kParams);
    R := FmtResult('{"result":[]}', eloSuccess);
    R.DocVersion := Ctl.DocVersion + 5;
    Ctl.FormatApply(R);
    CheckEqual(1, Ctl.FormatStaleCount, 'stale counted');
    CheckEqual(LBefore, Ctl.ContentProbe, 'stale: no change');
  finally
    Port.Free;
    Ctl.Free;
  end;
end;

{ ── ⑦ 去尾空格 ── }

procedure TestTrimTrailing;
var
  Ctl: TEditorPageCtl;
  Th: TTuiTheme;
  LN: Integer;
begin
  OpenCtl(Ctl, Th, kText);
  try
    CheckTrue(Pos('bbb   ', Ctl.ContentProbe) > 0, 'spaces present before trim');
    LN := Ctl.TrimTrailingWhitespace;
    CheckEqual(2, LN, 'two lines trimmed (spaces + tab)');
    CheckTrue(Pos('bbb   ', Ctl.ContentProbe) = 0, 'trailing spaces removed');
    CheckTrue(Pos('ccc'#9, Ctl.ContentProbe) = 0, 'trailing tab removed');
    CheckTrue(Pos('aaa', Ctl.ContentProbe) > 0, 'other lines intact');
    { 再跑一次：无改动 → 返 0（不产生空撤销步）。 }
    CheckEqual(0, Ctl.TrimTrailingWhitespace, 'idempotent returns 0');
  finally
    Ctl.Free;
  end;
end;

{ ── ⑦b 去尾空格「选区」版（卡片明文要求） ── }

procedure TestTrimTrailingSelection;
var
  Ctl: TEditorPageCtl;
  Th: TTuiTheme;
  LN: Integer;
  LBefore: string;
begin
  { 关键：第 1 行**也有**尾空格。若范围裁剪失效（从文件开头一路扫到
    AEndByte），第 1 行会被误改——负控已指出原 fixture 第 1 行干净会让
    这个错误恰好「看不出来」。 }
  OpenCtl(Ctl, Th, 'aaa   '#10'bbb   '#10'ccc'#9#10);
  try
    LBefore := Ctl.ContentProbe;
    { 第 2 行（0-based 1）字节区间：'aaa   '(6) + LF(1) = 7 起，到 12。 }
    CheckTrue(Ctl.Ed.SelectToByte(7, 12), 'selection on second line');
    LN := Ctl.TrimTrailingWhitespace;
    CheckEqual(1, LN, 'only one line trimmed in selection');
    CheckTrue(Pos('bbb   ', Ctl.ContentProbe) = 0,
      'second line trailing spaces removed');
    CheckTrue(Pos('ccc'#9, Ctl.ContentProbe) > 0,
      'third line OUTSIDE selection unchanged');
    CheckTrue(Pos('aaa   ', Ctl.ContentProbe) > 0,
      'first line OUTSIDE selection keeps its spaces');
    CheckEqual(System.Length(LBefore) - 3,
      System.Length(Ctl.ContentProbe), 'exactly 3 bytes removed');
    { core ReplaceContent 会清选区（既定语义，本层不强行恢复）。重新选同一
      行后再执行一次 → 无改动返 0（不产生空撤销步）。 }
    CheckTrue(Ctl.Ed.SelectToByte(7, 9), 're-arm selection on same line');
    CheckEqual(0, Ctl.TrimTrailingWhitespace, 'idempotent in selection');

    { 选区跨两行：第 2 行已无尾空格、第 3 行仍有 tab → 只应改第 3 行。 }
    CheckTrue(Ctl.Ed.SelectToByte(7, 15), 'selection spanning lines 2-3');
    CheckEqual(1, Ctl.TrimTrailingWhitespace, 'one line trimmed in span');
    CheckTrue(Pos('ccc'#9, Ctl.ContentProbe) = 0, 'third line tab removed');
    CheckTrue(Pos('bbb'#10, Ctl.ContentProbe) > 0, 'second line stays clean');
  finally
    Ctl.Free;
  end;
end;

{ ── ⑧ 关面清态 ── }

procedure TestCloseClears;
var
  Ctl: TEditorPageCtl;
  Th: TTuiTheme;
  Port: TFakePort;
  R: TEditorLspResult;
begin
  OpenCtl(Ctl, Th, kText);
  Port := TFakePort.Create;
  try
    Setup(Ctl, Port);
    Ctl.ActionStart(kParams);
    R := ActionResult('{"result":[{"title":"A","edit":{"changes":{}}}]}',
      eloSuccess);
    R.DocVersion := Ctl.DocVersion;
    Ctl.ActionApply(R);
    CheckTrue(Ctl.ActionActive, 'shown');
    Ctl.ActionClose;
    CheckFalse(Ctl.ActionActive, 'closed');
    CheckEqual(0, Ctl.ActionCount, 'rows cleared');
    CheckEqual('', Ctl.ActionText(0), 'row content cleared');
  finally
    Port.Free;
    Ctl.Free;
  end;
end;

var
  T: TTestSuite;

begin
  T := TTestSuite.Create('tui.editor.lsp.actions.wiring');
  T.Test('l6 key table (T6.3 L6b)', @TestKeyTable);
  T.Test('code action list (T6.3 L6b)', @TestActionList);
  T.Test('command not executed (T6.3 L6b)', @TestCommandNotExecuted);
  T.Test('edit goes to rename channel (T6.3 L6b)',
    @TestEditGoesToRenameChannel);
  T.Test('format applies (T6.3 L6b)', @TestFormatApply);
  T.Test('format boundaries (T6.3 L6b)', @TestFormatBoundaries);
  T.Test('trim trailing whitespace (T6.3 L6b)', @TestTrimTrailing);
  T.Test('trim trailing selection scope (T6.3 B1)',
    @TestTrimTrailingSelection);
  T.Test('l6 close clears (T6.3 L6b)', @TestCloseClears);
  if not T.Run then
    Halt(1);
end.
