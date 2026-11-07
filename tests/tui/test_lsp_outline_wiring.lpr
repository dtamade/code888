program test_lsp_outline_wiring;

{**
 * T6.3 L7b — outline / breadcrumb 接线门测（页控层，零 IO/线程/进程）。
 * 8 腿：键表 / 能力门（位图无位→init 原文显式使能）/ 解析层级 / 过滤 /
 * breadcrumb / 跳转 / 空畸形迟到错误 / 关面清态。失败即 Halt(1)。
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
  kText = 'unit UnitA;'#10 +
          'type TFoo = class'#10 +
          '  procedure Bar(x: Integer);'#10 +
          'end;'#10 +
          'begin'#10 +
          'end.'#10;
  kInitNoSymbols = '{"capabilities":{"hoverProvider":true}}';
  kInitWithSymbols = '{"capabilities":{"documentSymbolProvider":true,' +
    '"hoverProvider":true}}';
  kParams = '{"textDocument":{"uri":"file:///w/a.pas"}}';

  kSymbolsJson = '{"result":[' +
    '{"name":"UnitA","kind":2,"range":{' +
      '"start":{"line":0,"character":0},"end":{"line":5,"character":4}},' +
      '"selectionRange":{"start":{"line":0,"character":5},' +
      '"end":{"line":0,"character":10}},' +
      '"children":[' +
        '{"name":"TFoo","kind":5,"range":{' +
          '"start":{"line":1,"character":0},"end":{"line":3,"character":4}},' +
          '"selectionRange":{"start":{"line":1,"character":5},' +
          '"end":{"line":1,"character":9}},' +
          '"children":[' +
            '{"name":"Bar","kind":6,"range":{' +
              '"start":{"line":2,"character":2},' +
              '"end":{"line":2,"character":29}},' +
              '"selectionRange":{"start":{"line":2,"character":11},' +
              '"end":{"line":2,"character":14}}}' +
          ']}' +
      ']}' +
    ']}';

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
  NextId := 500;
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

function SymResult(const APayload: string;
  AOutcome: TEditorLspOutcome): TEditorLspResult;
begin
  Result.Feature := elfDocumentSymbol;
  Result.RequestId := 1;
  Result.Gen := 0;
  Result.Pos := 0;
  Result.DocVersion := 0;
  Result.PayloadJson := APayload;
  Result.Outcome := AOutcome;
  Result.ErrorCode := 0;
  Result.ErrorMessage := '';
end;

procedure Setup(var ACtl: TEditorPageCtl; var APort: TFakePort;
  const AInitJson: string);
begin
  ACtl.CompLspSetPort(APort as IEditorLspPort);
  ACtl.CompLspSetCapabilities([], AInitJson);
end;

{ ── ① 键表 ── }

procedure TestKeyTable;
var
  R: TEditorNavKeyResult;
  E: TKeyEvent;
begin
  R := EditorNavKey(AltKey('o'), npNone);
  CheckEqual(Int64(Ord(naLspOutline)), Int64(Ord(R.Action)), 'Alt+O outline');
  R := EditorNavKey(AltKey('O'), npNone);
  CheckEqual(Int64(Ord(naLspOutline)), Int64(Ord(R.Action)),
    'Alt+Shift+O outline');
  E := Default(TKeyEvent);
  E.Code := kcChar;
  E.Ch := LongWord(Ord('o'));
  R := EditorNavKey(E, npNone);
  CheckEqual(Int64(Ord(naNone)), Int64(Ord(R.Action)), 'plain o not captured');
  R := EditorNavKey(AltKey('d'), npNone);
  CheckEqual(Int64(Ord(naLspDefinition)), Int64(Ord(R.Action)),
    'Alt+D still definition');
  R := EditorNavKey(AltKey('f'), npNone);
  CheckEqual(Int64(Ord(naLspReferences)), Int64(Ord(R.Action)),
    'Alt+F still references');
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
    Setup(Ctl, Port, '');
    Ctl.OutlineStart(kParams);
    CheckEqual(0, Port.NRequest, 'no init: no outline request');
    Setup(Ctl, Port, kInitNoSymbols);
    Ctl.OutlineStart(kParams);
    CheckEqual(0, Port.NRequest, 'no provider: no request');
    Setup(Ctl, Port, kInitWithSymbols);
    Ctl.OutlineStart(kParams);
    CheckEqual(1, Port.NRequest, 'provider declared: request sent');
    CheckEqual('textDocument/documentSymbol', Port.LastMethod,
      'documentSymbol method');
    CheckTrue(EditorLspServerHasDocumentSymbol(kInitWithSymbols),
      'helper true when declared');
    CheckFalse(EditorLspServerHasDocumentSymbol(kInitNoSymbols),
      'helper false when absent');
    CheckFalse(EditorLspServerHasDocumentSymbol(''), 'helper false on empty');
    { 声明为 false 时必须返 False：这条专门抓「helper 恒 True」的退化
      （首轮负控改 helper 恒 True 时本腿仍绿，暴露了这个断言缺口）。 }
    CheckFalse(EditorLspServerHasDocumentSymbol(
      '{"capabilities":{"documentSymbolProvider":false}}'),
      'helper false when provider explicitly false');
  finally
    Port.Free;
    Ctl.Free;
  end;
end;

{ ── ③ 解析 + 层级 ── }

procedure TestParseAndHierarchy;
var
  Ctl: TEditorPageCtl;
  Th: TTuiTheme;
  Port: TFakePort;
  R: TEditorLspResult;
begin
  OpenCtl(Ctl, Th);
  Port := TFakePort.Create;
  try
    Setup(Ctl, Port, kInitWithSymbols);
    Ctl.OutlineStart(kParams);
    R := SymResult(kSymbolsJson, eloSuccess);
    R.DocVersion := Ctl.DocVersion;
    Ctl.OutlineApply(R);
    CheckTrue(Ctl.OutlineActive, 'outline shown');
    CheckEqual(3, Ctl.OutlineCount, 'three symbols');
    CheckTrue(Pos('Bar', Ctl.OutlineText(2)) > 0, 'Bar in third row');
    CheckTrue(System.Copy(Ctl.OutlineText(2), 1, 4) = '    ',
      'nested row indented by depth');
  finally
    Port.Free;
    Ctl.Free;
  end;
end;

{ ── ④ 过滤 ── }

procedure TestFilter;
var
  Ctl: TEditorPageCtl;
  Th: TTuiTheme;
  Port: TFakePort;
  R: TEditorLspResult;
begin
  OpenCtl(Ctl, Th);
  Port := TFakePort.Create;
  try
    Setup(Ctl, Port, kInitWithSymbols);
    Ctl.OutlineStart(kParams);
    R := SymResult(kSymbolsJson, eloSuccess);
    R.DocVersion := Ctl.DocVersion;
    Ctl.OutlineApply(R);
    CheckEqual(3, Ctl.OutlineCount, 'all before filter');
    Ctl.OutlineFilterKey('b');
    Ctl.OutlineFilterKey('a');
    Ctl.OutlineFilterKey('r');
    CheckEqual('bar', Ctl.OutlineFilterText, 'filter text');
    CheckTrue(Ctl.OutlineCount >= 2, 'filter keeps ancestors');
    Ctl.OutlineFilterKey(#8);
    CheckEqual('ba', Ctl.OutlineFilterText, 'backspace');
  finally
    Port.Free;
    Ctl.Free;
  end;
end;

{ ── ⑤ breadcrumb ── }

procedure TestBreadcrumb;
var
  Ctl: TEditorPageCtl;
  Th: TTuiTheme;
  Port: TFakePort;
  R: TEditorLspResult;
  LCrumb: string;
begin
  OpenCtl(Ctl, Th);
  Port := TFakePort.Create;
  try
    Setup(Ctl, Port, kInitWithSymbols);
    Ctl.OutlineStart(kParams);
    R := SymResult(kSymbolsJson, eloSuccess);
    R.DocVersion := Ctl.DocVersion;
    Ctl.OutlineApply(R);
    Ctl.CaretMoveProbe(2, 12);
    LCrumb := Ctl.BreadcrumbText;
    CheckTrue(Pos('UnitA', LCrumb) > 0, 'crumb has root');
    CheckTrue(Pos('TFoo', LCrumb) > 0, 'crumb has parent');
    CheckTrue(Pos('Bar', LCrumb) > 0, 'crumb has leaf');
    Ctl.CaretMoveProbe(5, 0);
    CheckEqual('', Ctl.BreadcrumbText, 'crumb empty outside symbols');
  finally
    Port.Free;
    Ctl.Free;
  end;
end;

{ ── ⑥ 跳转 ── }

procedure TestJump;
var
  Ctl: TEditorPageCtl;
  Th: TTuiTheme;
  Port: TFakePort;
  R: TEditorLspResult;
  E: array[0..0] of TTuiEffect;
begin
  OpenCtl(Ctl, Th);
  Port := TFakePort.Create;
  try
    Setup(Ctl, Port, kInitWithSymbols);
    Ctl.OutlineStart(kParams);
    R := SymResult(kSymbolsJson, eloSuccess);
    R.DocVersion := Ctl.DocVersion;
    Ctl.OutlineApply(R);
    Ctl.CaretMoveProbe(0, 0);
    E[0] := Default(TTuiEffect);
    CheckTrue(Ctl.OutlineJump(1, E), 'jump ok');
    CheckFalse(Ctl.OutlineActive, 'panel closed after jump');
    CheckEqual(Int64(17), Ctl.CaretByteProbe, 'jumped to TFoo selection');
  finally
    Port.Free;
    Ctl.Free;
  end;
end;

{ ── ⑦ 空/畸形/迟到/错误 ── }

procedure TestEmptyMalformedStale;
var
  Ctl: TEditorPageCtl;
  Th: TTuiTheme;
  Port: TFakePort;
  R: TEditorLspResult;
begin
  OpenCtl(Ctl, Th);
  Port := TFakePort.Create;
  try
    Setup(Ctl, Port, kInitWithSymbols);
    Ctl.OutlineStart(kParams);
    R := SymResult('{"result":[]}', eloSuccess);
    R.DocVersion := Ctl.DocVersion;
    Ctl.OutlineApply(R);
    CheckFalse(Ctl.OutlineActive, 'empty: no panel');

    Ctl.OutlineStart(kParams);
    R := SymResult('{oops', eloSuccess);
    R.DocVersion := Ctl.DocVersion;
    Ctl.OutlineApply(R);
    CheckFalse(Ctl.OutlineActive, 'malformed: no panel');

    Ctl.OutlineStart(kParams);
    R := SymResult(kSymbolsJson, eloSuccess);
    R.DocVersion := Ctl.DocVersion + 9;
    Ctl.OutlineApply(R);
    CheckFalse(Ctl.OutlineActive, 'stale: no panel');
    CheckEqual(1, Ctl.OutlineStaleCount, 'stale counted');

    Ctl.OutlineStart(kParams);
    R := SymResult('{"error":{"code":-32001,"message":"t"}}', eloError);
    Ctl.OutlineApply(R);
    CheckEqual(1, Ctl.OutlineErrorCount, 'error counted');
  finally
    Port.Free;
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
  OpenCtl(Ctl, Th);
  Port := TFakePort.Create;
  try
    Setup(Ctl, Port, kInitWithSymbols);
    Ctl.OutlineStart(kParams);
    R := SymResult(kSymbolsJson, eloSuccess);
    R.DocVersion := Ctl.DocVersion;
    Ctl.OutlineApply(R);
    CheckTrue(Ctl.OutlineActive, 'shown');
    Ctl.OutlineFilterKey('x');
    Ctl.OutlineClose;
    CheckFalse(Ctl.OutlineActive, 'closed');
    CheckEqual(0, Ctl.OutlineCount, 'rows cleared');
    CheckEqual('', Ctl.OutlineFilterText, 'filter cleared');
    CheckEqual('', Ctl.BreadcrumbText, 'crumb cleared');
    CheckTrue(Port.NCancel >= 1, 'pending cancelled');
  finally
    Port.Free;
    Ctl.Free;
  end;
end;

var
  T: TTestSuite;

begin
  T := TTestSuite.Create('tui.editor.lsp.outline.wiring');
  T.Test('outline key table (T6.3 L7b)', @TestKeyTable);
  T.Test('outline capability gate (T6.3 L7b)', @TestCapabilityGate);
  T.Test('outline parse/hierarchy (T6.3 L7b)', @TestParseAndHierarchy);
  T.Test('outline filter (T6.3 L7b)', @TestFilter);
  T.Test('outline breadcrumb (T6.3 L7b)', @TestBreadcrumb);
  T.Test('outline jump (T6.3 L7b)', @TestJump);
  T.Test('outline empty/stale/error (T6.3 L7b)', @TestEmptyMalformedStale);
  T.Test('outline close clears (T6.3 L7b)', @TestCloseClears);
  if not T.Run then
    Halt(1);
end.
