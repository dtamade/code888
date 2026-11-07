program test_lsp_rename_wiring;

{**
 * T6.3 L5b — rename 预览接线门测（页控层，零 IO/线程/进程）。
 *
 * 覆盖：
 *   ① 键表：Alt+E 判为 naLspRename，普通 e 不夺，既有 Alt+D/F/O 不变；
 *   ② 能力门：未声明 elfRename → 零请求；声明后发请求且 method 单源；
 *   ③ 预览：单文件提案 → 面板开 + 行文可读 + 标题含文件/修改数；
 *   ④ 确认：当前文件 edits 逆序应用成**一次** ReplaceContent（单撤销步），
 *      面板关闭、应用条数正确；
 *   ⑤ 版本门：提案 version 与当前不符 → 拒绝 + 零副作用 + 计入 stale；
 *   ⑥ 冲突：叶报 elcVersion 等冲突 → 不弹预览 + 计入 error；
 *   ⑦ 纯跨文件提案：当前文件无 edits → 不应用、不写盘、面板关闭；
 *   ⑧ 迟到/错误/关面：docVersion 变化 → stale；错误 → error；Close 清态。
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
  { 3 行文本：'aaa'#10'bbb'#10'ccc'#10 —— 行 1 起点字节 4。 }
  kText = 'aaa'#10'bbb'#10'ccc'#10;
  kInit = '{"capabilities":{"renameProvider":true}}';
  kParams = '{"textDocument":{"uri":"file:///w/a.pas"},' +
    '"position":{"line":1,"character":1},"newName":"zzz"}';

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
  NextId := 700;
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

function AltKey(ACh: Char): TKeyEvent;
begin
  Result := Default(TKeyEvent);
  Result.Code := kcChar;
  Result.Ch := LongWord(Ord(ACh));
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

function RenameResult(const APayload: string;
  AOutcome: TEditorLspOutcome): TEditorLspResult;
begin
  Result.Feature := elfRename;
  Result.RequestId := 1;
  Result.Gen := 0;
  Result.Pos := 0;
  Result.DocVersion := 0;
  Result.PayloadJson := APayload;
  Result.Outcome := AOutcome;
  Result.ErrorCode := 0;
  Result.ErrorMessage := '';
end;

{ 单文件 documentChanges fixture。AVersion<0 → null（不校验）。 }
function DocEdits(const AUri: string; AVersion: Int64;
  const AEditsJson: string): string;
var
  LVer: string;
begin
  if AVersion < 0 then
    LVer := 'null'
  else
    LVer := IntToStr(AVersion);
  Result := '{"documentChanges":[{"textDocument":{"uri":"' + AUri +
    '","version":' + LVer + '},"edits":' + AEditsJson + '}]}';
end;

procedure Setup(var ACtl: TEditorPageCtl; var APort: TFakePort;
  const AInitJson: string);
begin
  ACtl.CompLspSetPort(APort as IEditorLspPort);
  ACtl.CompLspSetCapabilities([elcRename], AInitJson);
end;

{ ── ① 键表 ── }

procedure TestKeyTable;
var
  R: TEditorNavKeyResult;
  E: TKeyEvent;
begin
  R := EditorNavKey(AltKey('e'), npNone);
  CheckEqual(Int64(Ord(naLspRename)), Int64(Ord(R.Action)), 'Alt+E rename');
  E := Default(TKeyEvent);
  E.Code := kcChar;
  E.Ch := LongWord(Ord('e'));
  R := EditorNavKey(E, npNone);
  CheckEqual(Int64(Ord(naNone)), Int64(Ord(R.Action)), 'plain e not captured');
  R := EditorNavKey(AltKey('d'), npNone);
  CheckEqual(Int64(Ord(naLspDefinition)), Int64(Ord(R.Action)), 'Alt+D intact');
  R := EditorNavKey(AltKey('f'), npNone);
  CheckEqual(Int64(Ord(naLspReferences)), Int64(Ord(R.Action)), 'Alt+F intact');
  R := EditorNavKey(AltKey('o'), npNone);
  CheckEqual(Int64(Ord(naLspOutline)), Int64(Ord(R.Action)), 'Alt+O intact');
end;

{ ── ② 能力门 ── }

procedure TestCapabilityGate;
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
    Ctl.RenameStart(kParams, 'zzz');
    CheckEqual(0, Port.NRequest, 'no capability: no request');
    Setup(Ctl, Port, kInit);
    Ctl.RenameStart(kParams, 'zzz');
    CheckEqual(1, Port.NRequest, 'capability: request sent');
    CheckEqual('textDocument/rename', Port.LastMethod, 'rename method');
    { newName 为空 → 不发（避免无效请求）。 }
    Ctl.RenameStart(kParams, '');
    CheckEqual(1, Port.NRequest, 'empty newName: no request');
  finally
    Port.Free;
    Ctl.Free;
  end;
end;

{ ── ③ 预览 ── }

procedure TestPreview;
var
  Ctl: TEditorPageCtl;
  Th: TTuiTheme;
  Port: TFakePort;
  R: TEditorLspResult;
  LJson: string;
begin
  OpenCtl(Ctl, Th);
  Port := TFakePort.Create;
  try
    Setup(Ctl, Port, kInit);
    Ctl.RenameStart(kParams, 'zzz');
    { 行 1 的 'bbb' 整段 → newText 'zzz'。 }
    LJson := DocEdits(kUri, Ctl.DocVersion,
      '[{"range":{"start":{"line":1,"character":0},' +
      '"end":{"line":1,"character":3}},"newText":"zzz"}]');
    R := RenameResult(LJson, eloSuccess);
    R.DocVersion := Ctl.DocVersion;
    Ctl.RenameApply(R);
    CheckTrue(Ctl.RenameActive, 'preview shown');
    CheckEqual(1, Ctl.RenameCount, 'one file row');
    CheckTrue(Pos('a.pas', Ctl.RenameText(0)) > 0, 'row shows file');
    CheckTrue(Pos('1', Ctl.RenameTitle) > 0, 'title mentions count');
  finally
    Port.Free;
    Ctl.Free;
  end;
end;

{ ── ④ 确认应用（单撤销步） ── }

procedure TestConfirmApplies;
var
  Ctl: TEditorPageCtl;
  Th: TTuiTheme;
  Port: TFakePort;
  R: TEditorLspResult;
  LJson: string;
begin
  OpenCtl(Ctl, Th);
  Port := TFakePort.Create;
  try
    Setup(Ctl, Port, kInit);
    Ctl.RenameStart(kParams, 'zzz');
    { 两处编辑：行 0 'aaa'→'xxx' 与行 1 'bbb'→'zzz'。 }
    LJson := DocEdits(kUri, Ctl.DocVersion,
      '[{"range":{"start":{"line":0,"character":0},' +
      '"end":{"line":0,"character":3}},"newText":"xxx"},' +
      '{"range":{"start":{"line":1,"character":0},' +
      '"end":{"line":1,"character":3}},"newText":"zzz"}]');
    R := RenameResult(LJson, eloSuccess);
    R.DocVersion := Ctl.DocVersion;
    Ctl.RenameApply(R);
    CheckTrue(Ctl.RenameActive, 'preview before confirm');
    CheckTrue(Ctl.RenameConfirm, 'confirm ok');
    CheckFalse(Ctl.RenameActive, 'panel closed after confirm');
    CheckEqual(2, Ctl.RenameAppliedEditCount, 'two edits applied');
    CheckTrue(Pos('xxx', Ctl.ContentProbe) > 0, 'first edit applied');
    CheckTrue(Pos('zzz', Ctl.ContentProbe) > 0, 'second edit applied');
    CheckTrue(Pos('ccc', Ctl.ContentProbe) > 0, 'untouched line kept');
  finally
    Port.Free;
    Ctl.Free;
  end;
end;

{ ── ⑤ 版本门 ── }

procedure TestVersionGate;
var
  Ctl: TEditorPageCtl;
  Th: TTuiTheme;
  Port: TFakePort;
  R: TEditorLspResult;
  LJson: string;
  LBefore: string;
begin
  OpenCtl(Ctl, Th);
  Port := TFakePort.Create;
  try
    Setup(Ctl, Port, kInit);
    Ctl.RenameStart(kParams, 'zzz');
    { 提案 version 与当前不符（声明的版本已过期）→ 叶报 elcVersion。 }
    LJson := DocEdits(kUri, Ctl.DocVersion + 5,
      '[{"range":{"start":{"line":0,"character":0},' +
      '"end":{"line":0,"character":3}},"newText":"xxx"}]');
    R := RenameResult(LJson, eloSuccess);
    R.DocVersion := Ctl.DocVersion;
    Ctl.RenameApply(R);
    CheckFalse(Ctl.RenameActive, 'version conflict: no preview');
    CheckEqual(1, Ctl.RenameErrorCount, 'conflict counted as error');
    LBefore := Ctl.ContentProbe;
    CheckTrue(Pos('aaa', LBefore) > 0, 'content untouched on conflict');
  finally
    Port.Free;
    Ctl.Free;
  end;
end;

{ ── ⑤b 解析后编辑再确认：二次版本门必须拒绝 ── }

procedure TestConfirmAfterEditRejects;
var
  Ctl: TEditorPageCtl;
  Th: TTuiTheme;
  Port: TFakePort;
  R: TEditorLspResult;
  LBefore: string;
begin
  OpenCtl(Ctl, Th);
  Port := TFakePort.Create;
  try
    Setup(Ctl, Port, kInit);
    Ctl.RenameStart(kParams, 'zzz');
    { 叶用 `version:null` → 解析阶段不校验版本（允许），此时提案能开预览。 }
    R := RenameResult(DocEdits(kUri, -1,
      '[{"range":{"start":{"line":0,"character":0},' +
      '"end":{"line":0,"character":3}},"newText":"xxx"}]'), eloSuccess);
    R.DocVersion := Ctl.DocVersion;
    Ctl.RenameApply(R);
    CheckTrue(Ctl.RenameActive, 'preview opened with null version');
    { 解析后、确认前用户编辑了文档：字节偏移已失效，确认必须拒绝。 }
    Ctl.BumpDocVersionProbe;
    LBefore := Ctl.ContentProbe;
    CheckFalse(Ctl.RenameConfirm, 'confirm rejects after edit');
    CheckEqual(LBefore, Ctl.ContentProbe, 'no side effect on rejection');
  finally
    Port.Free;
    Ctl.Free;
  end;
end;

{ ── ⑥ 冲突/畸形 ── }

procedure TestConflictAndMalformed;
var
  Ctl: TEditorPageCtl;
  Th: TTuiTheme;
  Port: TFakePort;
  R: TEditorLspResult;
begin
  OpenCtl(Ctl, Th);
  Port := TFakePort.Create;
  try
    Setup(Ctl, Port, kInit);
    Ctl.RenameStart(kParams, 'zzz');
    { 空 changes + 无 documentChanges → 叶报 elcEmpty/elcMalformed。 }
    R := RenameResult('{}', eloSuccess);
    R.DocVersion := Ctl.DocVersion;
    Ctl.RenameApply(R);
    CheckFalse(Ctl.RenameActive, 'malformed: no preview');
    CheckTrue(Ctl.RenameErrorCount >= 1, 'malformed counted');

    { 未知文件（叶要求 ATextLookup 命中，否则整单拒绝）。 }
    Ctl.RenameStart(kParams, 'zzz');
    R := RenameResult(DocEdits('file:///w/other.pas', -1,
      '[{"range":{"start":{"line":0,"character":0},' +
      '"end":{"line":0,"character":1}},"newText":"Q"}]'), eloSuccess);
    R.DocVersion := Ctl.DocVersion;
    Ctl.RenameApply(R);
    CheckFalse(Ctl.RenameActive, 'unknown file: no preview');
  finally
    Port.Free;
    Ctl.Free;
  end;
end;

{ ── ⑦ 纯跨文件提案（不写盘） ── }

procedure TestCrossFileOnlyNoWrite;
var
  Ctl: TEditorPageCtl;
  Th: TTuiTheme;
  Port: TFakePort;
  R: TEditorLspResult;
  LBefore: string;
begin
  OpenCtl(Ctl, Th);
  Port := TFakePort.Create;
  try
    Setup(Ctl, Port, kInit);
    Ctl.RenameStart(kParams, 'zzz');
    { 提案只含另一个文件：当前文件没有 edits。 }
    R := RenameResult(DocEdits('file:///w/other.pas', -1,
      '[{"range":{"start":{"line":0,"character":0},' +
      '"end":{"line":0,"character":1}},"newText":"Q"}]'), eloSuccess);
    R.DocVersion := Ctl.DocVersion;
    Ctl.RenameApply(R);
    { 叶会因为 other.pas 取不到全文而整单拒绝（elcMalformed）——这正是
      「不猜字节、不写盘」的契约；无论预览是否开，确认都不能改当前内容。 }
    LBefore := Ctl.ContentProbe;
    if Ctl.RenameActive then
      CheckFalse(Ctl.RenameConfirm, 'cross-file only: confirm refuses');
    CheckEqual(LBefore, Ctl.ContentProbe, 'content unchanged (no disk write)');
  finally
    Port.Free;
    Ctl.Free;
  end;
end;

{ ── ⑧ 迟到/错误/关面 ── }

procedure TestStaleErrorClose;
var
  Ctl: TEditorPageCtl;
  Th: TTuiTheme;
  Port: TFakePort;
  R: TEditorLspResult;
begin
  OpenCtl(Ctl, Th);
  Port := TFakePort.Create;
  try
    Setup(Ctl, Port, kInit);
    Ctl.RenameStart(kParams, 'zzz');
    R := RenameResult(DocEdits(kUri, Ctl.DocVersion,
      '[{"range":{"start":{"line":0,"character":0},' +
      '"end":{"line":0,"character":1}},"newText":"Q"}]'), eloSuccess);
    R.DocVersion := Ctl.DocVersion + 3;   { 发起后文档变了 }
    Ctl.RenameApply(R);
    CheckFalse(Ctl.RenameActive, 'stale: no preview');
    CheckEqual(1, Ctl.RenameStaleCount, 'stale counted');

    Ctl.RenameStart(kParams, 'zzz');
    R := RenameResult('{"error":{"code":-32001,"message":"t"}}', eloError);
    Ctl.RenameApply(R);
    CheckEqual(1, Ctl.RenameErrorCount, 'error counted');

    { 先让预览真正有内容（否则「关面清 rows」这条断言会被「本来就是空」
      掩盖——负控曾两次指出这层遮蔽）。 }
    Ctl.RenameStart(kParams, 'zzz');
    R := RenameResult(DocEdits(kUri, Ctl.DocVersion,
      '[{"range":{"start":{"line":0,"character":0},' +
      '"end":{"line":0,"character":3}},"newText":"xxx"}]'), eloSuccess);
    R.DocVersion := Ctl.DocVersion;
    Ctl.RenameApply(R);
    CheckTrue(Ctl.RenameActive, 'preview populated before close');
    CheckTrue(Ctl.RenameCount >= 1, 'has rows before close');
    Ctl.RenameStart(kParams, 'zzz');
    Ctl.RenameClose;
    CheckFalse(Ctl.RenameActive, 'closed');
    CheckEqual(0, Ctl.RenameCount, 'rows cleared');
    { RenameText 只看 FRenameOn 短路会被「本就为 False」掩盖，这里直接读第 0
      行——若 FRenameRows 未清，即使面板关着也可能残留可读内容（负控已抓到
      这层遮蔽）。 }
    CheckEqual('', Ctl.RenameText(0), 'row content cleared');
    CheckEqual('', Ctl.RenameTitle, 'title cleared');
    CheckTrue(Port.NCancel >= 1, 'pending cancelled');
  finally
    Port.Free;
    Ctl.Free;
  end;
end;

var
  T: TTestSuite;

begin
  T := TTestSuite.Create('tui.editor.lsp.rename.wiring');
  T.Test('rename key table (T6.3 L5b)', @TestKeyTable);
  T.Test('rename capability gate (T6.3 L5b)', @TestCapabilityGate);
  T.Test('rename preview (T6.3 L5b)', @TestPreview);
  T.Test('rename confirm applies (T6.3 L5b)', @TestConfirmApplies);
  T.Test('rename version gate (T6.3 L5b)', @TestVersionGate);
  T.Test('rename confirm after edit rejects (T6.3 L5b)',
    @TestConfirmAfterEditRejects);
  T.Test('rename conflict/malformed (T6.3 L5b)', @TestConflictAndMalformed);
  T.Test('rename cross-file no write (T6.3 L5b)', @TestCrossFileOnlyNoWrite);
  T.Test('rename stale/error/close (T6.3 L5b)', @TestStaleErrorClose);
  if not T.Run then
    Halt(1);
end.
