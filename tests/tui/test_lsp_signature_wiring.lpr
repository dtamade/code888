program test_lsp_signature_wiring;

{**
 * T6.3 L3c — signature 接线门测（页控层，零 IO/线程/进程）。
 *
 * 覆盖：
 *   ① 能力门：未声明 elcSignature → 零请求；
 *   ② 上下文闸：不在未闭合 '(' 内 → 零请求（这是 signature 与 hover 的
 *      关键差别，必须单独钉死）；
 *   ③ 显示：成功结果 → LSP 签名可见，且 `SignatureText` 优先返回 LSP 文本；
 *   ④ 陈旧丢弃：位置/版本/caret 任一不符 → 不显示、计入 stale；
 *   ⑤ 错误/空/畸形：不弹、不覆盖本地回退；
 *   ⑥ 关闭：撤 pending + 清态；关后在 '(' 外不会复活。
 *
 * 失败即 Halt(1)。
 *}

{$mode objfpc}{$H+}

uses
  nextpas.core.base,
  nextpas.core.test,
  code888.tui.port,
  code888.tui.theme,
  code888.tui.editor.lsp,
  code888.tui.editor.lsp.requests,
  code888.tui.session.editor;

const
  kPath = '/w/a.pas';
  { 有未闭合 '('：'Foo(' 后 caret 在括号内 → signature 上下文成立。 }
  kTextInCall = 'begin'#10'  Foo('#10'end.';
  { 无 '('：上下文不成立。 }
  kTextNoCall = 'begin'#10'  Foo'#10'end.';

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
  NextId := 900;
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
    '"position":{"line":1,"character":6}}';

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

function SigResult(APos, AVersion: Int64; const APayload: string;
  AOutcome: TEditorLspOutcome): TEditorLspResult;
begin
  Result.Feature := elfSignature;
  Result.RequestId := 1;
  Result.Gen := 0;
  Result.Pos := APos;
  Result.DocVersion := AVersion;
  Result.PayloadJson := APayload;
  Result.Outcome := AOutcome;
  Result.ErrorCode := 0;
  Result.ErrorMessage := '';
end;

{ ── ① 能力门 + ② 上下文闸 ── }

procedure TestGateAndContext;
var
  Ctl: TEditorPageCtl;
  Th: TTuiTheme;
  Port: TFakePort;
begin
  { 用「有 caret 窗口但不在未闭合括号内」的文本：若用文首（窗口为空串），
    会先被 `LWin = ''` 早退拦掉，根本测不到 EditorSignatureContext 这道闸。 }
  OpenCtl(Ctl, Th, kTextNoCall);
  Port := TFakePort.Create;
  try
    Ctl.CompLspSetPort(Port as IEditorLspPort);
    { 能力门：未声明 → 零请求（即使上下文成立）。 }
    Ctl.CompLspSetCapabilities([], '');
    Ctl.CaretMoveProbe(1, 5);   { '  Foo' 行尾：窗口非空、但不在括号内 }
    Ctl.SignatureLspStart(kParams);
    CheckEqual(0, Port.NRequest, 'gated: no signature request');

    { 上下文闸：能力有，窗口非空，但光标不在未闭合 '(' 内 → 零请求。 }
    Ctl.CompLspSetCapabilities([elcSignature], '');
    Ctl.SignatureLspStart(kParams);
    CheckEqual(0, Port.NRequest, 'no paren context: no request');
    CheckFalse(Ctl.SignatureLspActive, 'no context: not active');
  finally
    Port.Free;
    Ctl.Free;
  end;
end;

{ 光标移进 '(' 后应能发请求（上下文闸放行）。 }
procedure TestContextOpensRequest;
var
  Ctl: TEditorPageCtl;
  Th: TTuiTheme;
  Port: TFakePort;
begin
  OpenCtl(Ctl, Th, kTextInCall);
  Port := TFakePort.Create;
  try
    Ctl.CompLspSetPort(Port as IEditorLspPort);
    Ctl.CompLspSetCapabilities([elcSignature], '');
    { 把 caret 移到 'Foo(' 之后：第 2 行（0-based 1）行首 + 6 字节。 }
    Ctl.CaretMoveProbe(1, 6);
    Ctl.SignatureLspStart(kParams);
    CheckEqual(1, Port.NRequest, 'in context: request sent');
    CheckEqual('textDocument/signatureHelp', Port.LastMethod,
      'signature method single source');
  finally
    Port.Free;
    Ctl.Free;
  end;
end;

{ ── ③ 显示 + SignatureText 优先 ── }

procedure TestShowsAndPrefers;
var
  Ctl: TEditorPageCtl;
  Th: TTuiTheme;
  Port: TFakePort;
  R: TEditorLspResult;
begin
  OpenCtl(Ctl, Th, kTextInCall);
  Port := TFakePort.Create;
  try
    Ctl.CompLspSetPort(Port as IEditorLspPort);
    Ctl.CompLspSetCapabilities([elcSignature], '');
    Ctl.CaretMoveProbe(1, 6);
    Ctl.SignatureLspStart(kParams);
    R := SigResult(Ctl.CaretByteProbe, Ctl.DocVersion,
      '{"signatures":[{"label":"Foo(x: Integer; y: String)",' +
      '"documentation":"does foo","parameters":[' +
      '{"label":"x: Integer"},{"label":"y: String"}]}],' +
      '"activeSignature":0,"activeParameter":1}', eloSuccess);
    Ctl.SignatureLspApply(R);
    CheckTrue(Ctl.SignatureLspVisible, 'signature visible');
    CheckTrue(Pos('Foo(x: Integer', Ctl.SignatureText) > 0,
      'SignatureText returns LSP label');
    { 页脚单行保留「第几个参数」：activeParameter=1 且有 2 个参数 → ' · 2/2'。 }
    CheckTrue(Pos(' · 2/2', Ctl.SignatureText) > 0,
      'SignatureText carries parameter position');
    CheckEqual(1, Ctl.SignatureLspAppliedCount, 'applied counted');
  finally
    Port.Free;
    Ctl.Free;
  end;
end;

{ ── ④ 陈旧丢弃 ── }

procedure TestStale;
var
  Ctl: TEditorPageCtl;
  Th: TTuiTheme;
  Port: TFakePort;
  R: TEditorLspResult;
begin
  OpenCtl(Ctl, Th, kTextInCall);
  Port := TFakePort.Create;
  try
    Ctl.CompLspSetPort(Port as IEditorLspPort);
    Ctl.CompLspSetCapabilities([elcSignature], '');
    Ctl.CaretMoveProbe(1, 6);
    Ctl.SignatureLspStart(kParams);

    { 版本不匹配。 }
    R := SigResult(Ctl.CaretByteProbe, Ctl.DocVersion + 3,
      '{"signatures":[{"label":"stale"}]}', eloSuccess);
    Ctl.SignatureLspApply(R);
    CheckFalse(Ctl.SignatureLspVisible, 'version mismatch: hidden');
    CheckEqual(1, Ctl.SignatureLspStaleCount, 'stale counted');

    { 位置不匹配。 }
    Ctl.SignatureLspStart(kParams);
    R := SigResult(Ctl.CaretByteProbe + 4, Ctl.DocVersion,
      '{"signatures":[{"label":"stale"}]}', eloSuccess);
    Ctl.SignatureLspApply(R);
    CheckFalse(Ctl.SignatureLspVisible, 'pos mismatch: hidden');
    CheckEqual(2, Ctl.SignatureLspStaleCount, 'stale counted twice');
  finally
    Port.Free;
    Ctl.Free;
  end;
end;

{ ── ⑤ 错误 / 空 / 畸形 ── }

procedure TestErrorEmptyMalformed;
var
  Ctl: TEditorPageCtl;
  Th: TTuiTheme;
  Port: TFakePort;
  R: TEditorLspResult;
begin
  OpenCtl(Ctl, Th, kTextInCall);
  Port := TFakePort.Create;
  try
    Ctl.CompLspSetPort(Port as IEditorLspPort);
    Ctl.CompLspSetCapabilities([elcSignature], '');
    Ctl.CaretMoveProbe(1, 6);

    Ctl.SignatureLspStart(kParams);
    R := SigResult(Ctl.CaretByteProbe, Ctl.DocVersion, '{}', eloError);
    R.ErrorCode := -32001;
    Ctl.SignatureLspApply(R);
    CheckEqual(1, Ctl.SignatureLspErrorCount, 'error counted');
    CheckFalse(Ctl.SignatureLspVisible, 'error: not visible');

    Ctl.SignatureLspStart(kParams);
    R := SigResult(Ctl.CaretByteProbe, Ctl.DocVersion, 'null', eloSuccess);
    Ctl.SignatureLspApply(R);
    CheckFalse(Ctl.SignatureLspVisible, 'null: not visible');

    Ctl.SignatureLspStart(kParams);
    R := SigResult(Ctl.CaretByteProbe, Ctl.DocVersion,
      '{"signatures":[]}', eloSuccess);
    Ctl.SignatureLspApply(R);
    CheckFalse(Ctl.SignatureLspVisible, 'empty signatures: not visible');

    Ctl.SignatureLspStart(kParams);
    R := SigResult(Ctl.CaretByteProbe, Ctl.DocVersion, '{oops', eloSuccess);
    Ctl.SignatureLspApply(R);
    CheckFalse(Ctl.SignatureLspVisible, 'malformed: not visible');
    CheckEqual(0, Ctl.SignatureLspAppliedCount, 'nothing applied');
  finally
    Port.Free;
    Ctl.Free;
  end;
end;

{ ── ⑥ 关闭 ── }

procedure TestClose;
var
  Ctl: TEditorPageCtl;
  Th: TTuiTheme;
  Port: TFakePort;
  R: TEditorLspResult;
begin
  OpenCtl(Ctl, Th, kTextInCall);
  Port := TFakePort.Create;
  try
    Ctl.CompLspSetPort(Port as IEditorLspPort);
    Ctl.CompLspSetCapabilities([elcSignature], '');
    Ctl.CaretMoveProbe(1, 6);
    Ctl.SignatureLspStart(kParams);
    R := SigResult(Ctl.CaretByteProbe, Ctl.DocVersion,
      '{"signatures":[{"label":"Foo(x)"}]}', eloSuccess);
    Ctl.SignatureLspApply(R);
    CheckTrue(Ctl.SignatureLspVisible, 'visible before close');

    Ctl.SignatureLspClose;
    CheckFalse(Ctl.SignatureLspVisible, 'closed');
    CheckTrue(Port.NCancel >= 1, 'pending cancelled');
    { 迟到结果不得复活（pos/version 已清 -1）。 }
    Ctl.SignatureLspApply(R);
    CheckFalse(Ctl.SignatureLspVisible, 'late result does not resurrect');
  finally
    Port.Free;
    Ctl.Free;
  end;
end;

var
  T: TTestSuite;

begin
  T := TTestSuite.Create('tui.editor.lsp.signature.wiring');
  T.Test('signature wiring gate+context (T6.3 L3c)', @TestGateAndContext);
  T.Test('signature wiring context opens (T6.3 L3c)',
    @TestContextOpensRequest);
  T.Test('signature wiring shows/prefers (T6.3 L3c)', @TestShowsAndPrefers);
  T.Test('signature wiring stale drop (T6.3 L3c)', @TestStale);
  T.Test('signature wiring error/empty (T6.3 L3c)',
    @TestErrorEmptyMalformed);
  T.Test('signature wiring close (T6.3 L3c)', @TestClose);
  if not T.Run then
    Halt(1);
end.
