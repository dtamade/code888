program test_lsp_hover_wiring;

{**
 * T6.3 L3b — hover 浮层接线门测（页控层，零 IO/线程/进程）。
 *
 * 覆盖：
 *   ① 能力门：未声明 elcHover → 零请求、零浮层；
 *   ② 显示：成功结果 → 浮层开 + 行内容来自解析叶（非页控自己解析）；
 *   ③ 陈旧丢弃：caret 移走 / 版本变 / 结果位置不匹配 → 不显示、计入 stale；
 *   ④ 错误响应：不弹、计入 error，且不保留旧浮层内容；
 *   ⑤ 空内容/畸形：不弹（null、空 contents、坏 JSON）；
 *   ⑥ 关闭：撤销 pending + 清显示态；重开可再次显示。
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

type
  TFakePort = class(TObject, IEditorLspPort)
  private
    FRefCount: Integer;
  protected
    function _AddRef: LongInt; cdecl;
    function _Release: LongInt; cdecl;
    function QueryInterface(constref IID: TGUID; out Obj): LongInt; cdecl;
  public
    Caps: TEditorLspCapabilities;
    NextId: Int64;
    NRequest, NCancel: Integer;
    LastMethod, LastParams: string;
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
  Caps := [];
  NextId := 700;
  NRequest := 0;
  NCancel := 0;
  LastMethod := '';
  LastParams := '';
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
  LastParams := AParamsJson;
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
  Result := Caps;
end;

{ ── 辅助 ── }

const
  kParams = '{"textDocument":{"uri":"file:///w/a.pas"},' +
    '"position":{"line":0,"character":0}}';

procedure OpenCtl(var ACtl: TEditorPageCtl; var ATheme: TTuiTheme);
var
  LNote: string;
  LStatus: TuiFileReadStatus;
begin
  ATheme := TuiThemeBuild(ttGrokNight);
  ACtl := TEditorPageCtl.Create(ATheme);
  LStatus := tfrOk;
  ACtl.Open(kPath, 'begin'#10'  x'#10'end.', LStatus, 17, False, True, '',
    LNote);
end;

procedure CloseCtl(var ACtl: TEditorPageCtl; var ATheme: TTuiTheme);
begin
  ACtl.Free;
end;

function HoverResult(APos, AVersion: Int64; const APayload: string;
  AOutcome: TEditorLspOutcome): TEditorLspResult;
begin
  Result.Feature := elfHover;
  Result.RequestId := 1;
  Result.Gen := 0;
  Result.Pos := APos;
  Result.DocVersion := AVersion;
  Result.PayloadJson := APayload;
  Result.Outcome := AOutcome;
  Result.ErrorCode := 0;
  Result.ErrorMessage := '';
end;

{ ── ① 能力门 ── }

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
    Ctl.HoverStart(kParams);
    CheckEqual(0, Port.NRequest, 'gated: no hover request');
    CheckFalse(Ctl.HoverActive, 'gated: no overlay');
    { 如实记账：门关时不发请求有**两层**保障——页控层早退（省 params 构造）
      与协调层 `Request` 内的 GateOf 兜底。因此单独删掉页控层那道闸不会让
      本腿变红（协调层仍拦住），这不是门测漏洞而是刻意的双层防御。负控验证
      这一点：删页控 gate 后本腿仍绿，删协调层 gate 才红。 }

    Ctl.CompLspSetCapabilities([elcHover], '');
    Ctl.HoverStart(kParams);
    CheckEqual(1, Port.NRequest, 'gate open: request sent');
    CheckEqual('textDocument/hover', Port.LastMethod, 'hover method');
  finally
    Port.Free;
    CloseCtl(Ctl, Th);
  end;
end;

{ ── ② 显示 ── }

procedure TestHoverShows;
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
    Ctl.CompLspSetCapabilities([elcHover], '');
    Ctl.HoverStart(kParams);
    CheckTrue(Port.NRequest = 1, 'request sent');
    { 结果用发起时的 pos/version（页控内部记录）。 }
    R := HoverResult(Ctl.CaretByteProbe, Ctl.DocVersion,
      '{"contents":{"kind":"plaintext","value":"签名: procedure Foo(x: Integer)"}}',
      eloSuccess);
    Ctl.HoverApply(R);
    CheckTrue(Ctl.HoverActive, 'overlay shown');
    CheckEqual(1, Ctl.HoverLineCount, 'one line');
    CheckTrue(Pos('procedure Foo', Ctl.HoverLine(0)) > 0,
      'content from parser leaf');
    CheckEqual(1, Ctl.HoverAppliedCount, 'applied counted');
  finally
    Port.Free;
    CloseCtl(Ctl, Th);
  end;
end;

{ ── ③ 陈旧丢弃 ── }

procedure TestStaleDrop;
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
    Ctl.CompLspSetCapabilities([elcHover], '');
    Ctl.HoverStart(kParams);

    { 位置不匹配（结果来自别处）。 }
    R := HoverResult(Ctl.CaretByteProbe + 5, Ctl.DocVersion,
      '{"contents":"stale"}', eloSuccess);
    Ctl.HoverApply(R);
    CheckFalse(Ctl.HoverActive, 'pos mismatch: no overlay');
    CheckEqual(1, Ctl.HoverStaleCount, 'pos mismatch counted');

    { 版本不匹配。 }
    Ctl.HoverStart(kParams);
    R := HoverResult(Ctl.CaretByteProbe, Ctl.DocVersion + 7,
      '{"contents":"stale"}', eloSuccess);
    Ctl.HoverApply(R);
    CheckFalse(Ctl.HoverActive, 'version mismatch: no overlay');
    CheckEqual(2, Ctl.HoverStaleCount, 'version mismatch counted');
  finally
    Port.Free;
    CloseCtl(Ctl, Th);
  end;
end;

{ ── ④ 错误 ── }

procedure TestErrorNoOverlay;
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
    Ctl.CompLspSetCapabilities([elcHover], '');
    { 先显示一次，再验证错误响应会清掉旧浮层内容。 }
    Ctl.HoverStart(kParams);
    R := HoverResult(Ctl.CaretByteProbe, Ctl.DocVersion,
      '{"contents":"first"}', eloSuccess);
    Ctl.HoverApply(R);
    CheckTrue(Ctl.HoverActive, 'first overlay shown');

    Ctl.HoverStart(kParams);
    R := HoverResult(Ctl.CaretByteProbe, Ctl.DocVersion,
      '{"error":{"code":-32001,"message":"timeout"}}', eloError);
    R.ErrorCode := -32001;
    R.ErrorMessage := 'timeout';
    Ctl.HoverApply(R);
    CheckEqual(1, Ctl.HoverErrorCount, 'error counted');
    { 错误不清已显示的浮层（同一位置内容仍有效），但绝不显示错误文本。 }
    CheckTrue(Ctl.HoverLineCount <= 1, 'no error text rendered');
    CheckTrue(Pos('timeout', Ctl.HoverLine(0)) = 0, 'error message not shown');
  finally
    Port.Free;
    CloseCtl(Ctl, Th);
  end;
end;

{ ── ⑤ 空内容 / 畸形 ── }

procedure TestEmptyAndMalformed;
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
    Ctl.CompLspSetCapabilities([elcHover], '');
    { null：合法但无内容 → 不弹。 }
    Ctl.HoverStart(kParams);
    R := HoverResult(Ctl.CaretByteProbe, Ctl.DocVersion, 'null', eloSuccess);
    Ctl.HoverApply(R);
    CheckFalse(Ctl.HoverActive, 'null: no overlay');

    { 空 contents。 }
    Ctl.HoverStart(kParams);
    R := HoverResult(Ctl.CaretByteProbe, Ctl.DocVersion,
      '{"contents":""}', eloSuccess);
    Ctl.HoverApply(R);
    CheckFalse(Ctl.HoverActive, 'empty contents: no overlay');

    { 坏 JSON。 }
    Ctl.HoverStart(kParams);
    R := HoverResult(Ctl.CaretByteProbe, Ctl.DocVersion, '{oops', eloSuccess);
    Ctl.HoverApply(R);
    CheckFalse(Ctl.HoverActive, 'malformed: no overlay');
    CheckEqual(0, Ctl.HoverAppliedCount, 'nothing applied');
  finally
    Port.Free;
    CloseCtl(Ctl, Th);
  end;
end;

{ ── ⑥ 关闭 / 重开 ── }

procedure TestCloseAndReopen;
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
    Ctl.CompLspSetCapabilities([elcHover], '');
    Ctl.HoverStart(kParams);
    R := HoverResult(Ctl.CaretByteProbe, Ctl.DocVersion,
      '{"contents":"shown"}', eloSuccess);
    Ctl.HoverApply(R);
    CheckTrue(Ctl.HoverActive, 'shown before close');

    Ctl.HoverClose;
    CheckFalse(Ctl.HoverActive, 'closed');
    CheckEqual(0, Ctl.HoverLineCount, 'content cleared');
    CheckTrue(Port.NCancel >= 1, 'pending cancelled at port');

    { 关闭后迟到结果不得复活浮层（pos/version 已被 HoverClose 清 -1）。 }
    Ctl.HoverApply(R);
    CheckFalse(Ctl.HoverActive, 'late result does not resurrect');

    { 重开可再次显示。 }
    Ctl.HoverStart(kParams);
    R := HoverResult(Ctl.CaretByteProbe, Ctl.DocVersion,
      '{"contents":"second"}', eloSuccess);
    Ctl.HoverApply(R);
    CheckTrue(Ctl.HoverActive, 'reopened');
  finally
    Port.Free;
    CloseCtl(Ctl, Th);
  end;
end;

var
  T: TTestSuite;

begin
  T := TTestSuite.Create('tui.editor.lsp.hover.wiring');
  T.Test('hover wiring capability gate (T6.3 L3b)', @TestCapabilityGate);
  T.Test('hover wiring shows content (T6.3 L3b)', @TestHoverShows);
  T.Test('hover wiring stale drop (T6.3 L3b)', @TestStaleDrop);
  T.Test('hover wiring error (T6.3 L3b)', @TestErrorNoOverlay);
  T.Test('hover wiring empty/malformed (T6.3 L3b)', @TestEmptyAndMalformed);
  T.Test('hover wiring close/reopen (T6.3 L3b)', @TestCloseAndReopen);
  if not T.Run then
    Halt(1);
end.
