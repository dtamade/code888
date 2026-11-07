program test_lsp_wiring;

{**
 * T6.3 L2b — 补全 LSP 接线门测（页控层，零 IO/线程/进程）。
 *
 * 覆盖（把 L1 编排 + L2 纯层真正接进弹层的那些判断）：
 *   ① 能力门：未声明 completion → 零请求（CompLspStart 早退）；
 *   ② 触发闸：自动模式 prefix<2 且非触发字符 → 零请求；手动无条件发；
 *   ③ params 注入：无 hook → 零请求（纯装配/门测安全）；
 *   ④ 结果合并：成功结果与本地候选合并去重进弹层（LSP 优先）；
 *   ⑤ 陈旧丢弃：弹层已关 / caret 变 / 版本变 → 不合并、计入 stale；
 *   ⑥ 错误响应：不弹、不重试、计入 error；
 *   ⑦ 空/畸形结果：保持本地候选不动；
 *   ⑧ 关弹层撤销 pending（Cancel 到端口）；换端口清 pending。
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
  code888.tui.editor.lsp.complete,
  code888.tui.editor.complete,
  code888.tui.session.editor;

const
  kPath = '/w/a.pas';
  kUri = 'file:///w/a.pas';
  kInitJson = '{"capabilities":{"completionProvider":' +
    '{"triggerCharacters":["."]}}}';

type
  { 假端口：记录 Request/Cancel，可注入响应；手工引用计数（测试自己 Free）。 }
  TFakePort = class(TObject, IEditorLspPort)
  private
    FRefCount: Integer;
    FResps: array of record
      Id: Int64;
      Payload: string;
    end;
    FHead: Integer;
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
    procedure Enqueue(AId: Int64; const APayload: string);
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
  FHead := 0;
  Caps := [];
  NextId := 500;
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
  if FHead >= System.Length(FResps) then
    Exit(False);
  ARequestId := FResps[FHead].Id;
  APayloadJson := FResps[FHead].Payload;
  Inc(FHead);
  Result := True;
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

procedure TFakePort.Enqueue(AId: Int64; const APayload: string);
var
  LN: Integer;
begin
  LN := System.Length(FResps);
  SetLength(FResps, LN + 1);
  FResps[LN].Id := AId;
  FResps[LN].Payload := APayload;
end;

{ params hook 探针 }
type
  TParamsProbe = class
  public
    Calls: Integer;
    LastPrefix: string;
    LastManual: Boolean;
    Ret: string;
    function Hook(const APrefix: string; AManual: Boolean): string;
  end;

function TParamsProbe.Hook(const APrefix: string; AManual: Boolean): string;
begin
  Inc(Calls);
  LastPrefix := APrefix;
  LastManual := AManual;
  Result := Ret;
end;

{ ── 辅助 ── }

procedure OpenCtl(var ACtl: TEditorPageCtl; var ATheme: TTuiTheme);
var
  LNote: string;
  LStatus: TuiFileReadStatus;
begin
  ATheme := TuiThemeBuild(ttGrokNight);   { 值语义 record；无需 Free }
  ACtl := TEditorPageCtl.Create(ATheme);
  LStatus := tfrOk;
  ACtl.Open(kPath, 'begin'#10'  x'#10'end.', LStatus, 17, False, True, '',
    LNote);
end;

procedure CloseCtl(var ACtl: TEditorPageCtl; var ATheme: TTuiTheme);
begin
  ACtl.Free;
  { TTuiTheme 是 record（值语义），无析构 }
end;

{ ── ① 能力门 ── }

procedure TestCapabilityGate;
var
  Ctl: TEditorPageCtl;
  Th: TTuiTheme;
  Port: TFakePort;
  Probe: TParamsProbe;
begin
  OpenCtl(Ctl, Th);
  Port := TFakePort.Create;
  Probe := TParamsProbe.Create;
  try
    Probe.Ret := '{"textDocument":{"uri":"' + kUri + '"}}';
    Ctl.CompLspSetPort(Port as IEditorLspPort);
    Ctl.CompLspSetCapabilities([], '');     { 能力全关 }
    Ctl.CompLspSetParamsHook(@Probe.Hook);
    Ctl.CompLspStart('ab', True);
    CheckEqual(0, Port.NRequest, 'gated: no request');
    CheckEqual(0, Probe.Calls, 'gated: hook not consulted');
    CheckFalse(Ctl.CompLspActive, 'gated: not active');

    { 打开能力门（含 documentSymbol 之外的真实位）。 }
    Ctl.CompLspSetCapabilities([elcCompletion], kInitJson);
    Ctl.CompLspStart('ab', True);
    CheckEqual(1, Port.NRequest, 'gate open: request sent');
    CheckEqual(1, Probe.Calls, 'gate open: hook consulted once');
    CheckEqual('textDocument/completion', Port.LastMethod, 'method单源');
    CheckTrue(Ctl.CompLspActive, 'gate open: active');
  finally
    Probe.Free;
    Port.Free;
    CloseCtl(Ctl, Th);
  end;
end;

{ ── ② 触发闸 / ③ 无 hook ── }

procedure TestTriggerGate;
var
  Ctl: TEditorPageCtl;
  Th: TTuiTheme;
  Port: TFakePort;
  Probe: TParamsProbe;
begin
  OpenCtl(Ctl, Th);
  Port := TFakePort.Create;
  Probe := TParamsProbe.Create;
  try
    Probe.Ret := '{"textDocument":{"uri":"' + kUri + '"}}';
    Ctl.CompLspSetPort(Port as IEditorLspPort);
    Ctl.CompLspSetCapabilities([elcCompletion], kInitJson);

    { 无 hook：零请求（纯装配/门测安全）。 }
    Ctl.CompLspStart('ab', True);
    CheckEqual(0, Port.NRequest, 'no hook: no request');

    Ctl.CompLspSetParamsHook(@Probe.Hook);
    { 自动 + 单字符 + 非触发字符 → 零请求。 }
    Ctl.CompLspStart('x', False);
    CheckEqual(0, Port.NRequest, 'auto single char: no request');
    { 自动 + 单字符 + 触发字符 '.' → 发（触发字符免 prefix 门槛）。 }
    Ctl.CompLspStart('.', False);
    CheckEqual(1, Port.NRequest, 'auto trigger char: request sent');
    { 自动 + prefix>=2 → 发。 }
    Ctl.CompLspStart('ab', False);
    CheckEqual(2, Port.NRequest, 'auto prefix>=2: request sent');
    { 手动 + 单字符 → 发（无条件）。 }
    Ctl.CompLspStart('x', True);
    CheckEqual(3, Port.NRequest, 'manual single char: request sent');
    CheckTrue(Probe.LastManual, 'manual flag passed to hook');

    { hook 返回空串（uri/端口未就绪）→ 不发。 }
    Probe.Ret := '';
    Ctl.CompLspStart('abc', True);
    CheckEqual(3, Port.NRequest, 'empty params: no request');
  finally
    Probe.Free;
    Port.Free;
    CloseCtl(Ctl, Th);
  end;
end;

{ ── ④ 合并 ── }

procedure TestResultMerge;
var
  Ctl: TEditorPageCtl;
  Th: TTuiTheme;
  Port: TFakePort;
  Probe: TParamsProbe;
  R: TEditorLspResult;
  LId: Int64;
  LLN: Integer;
begin
  OpenCtl(Ctl, Th);
  Port := TFakePort.Create;
  Probe := TParamsProbe.Create;
  try
    Probe.Ret := '{"textDocument":{"uri":"' + kUri + '"}}';
    Ctl.CompLspSetPort(Port as IEditorLspPort);
    Ctl.CompLspSetCapabilities([elcCompletion], kInitJson);
    Ctl.CompLspSetParamsHook(@Probe.Hook);
    { 打开弹层（本地候选来自 buffer 词）。手动保证一定有候选。 }
    Ctl.CompProbeOpen('x');
    CheckTrue(Ctl.CompOpenState, 'popup opened locally');
    Ctl.CompLspStart('x', True);
    CheckTrue(Ctl.CompLspActive, 'lsp request in flight');
    LId := Ctl.CompLspPendingId;
    CheckTrue(LId > 0, 'pending id recorded');

    { 成功结果：LSP 项与本地合并（LSP 优先）。 }
    R.Feature := elfCompletion;
    R.RequestId := LId;
    R.Gen := 0;
    R.Pos := Ctl.CaretByteProbe;
    R.DocVersion := Ctl.DocVersion;
    R.PayloadJson := '{"items":[{"label":"zuluLsp","kind":14},' +
      '{"label":"x","kind":3}]}';
    R.Outcome := eloSuccess;
    R.ErrorCode := 0;
    R.ErrorMessage := '';
    { 先记下本地候选数（弹层打开时来自 buffer 词索引）。 }
    LLN := Ctl.CompItemCount;
    CheckTrue(LLN >= 1, 'local candidates exist before apply');
    Ctl.CompLspApply(R);
    CheckFalse(Ctl.CompLspActive, 'apply clears in-flight');
    { 合并 = LSP 项 + 本地候选，不是替换：LSP 只有 2 项，合并后必须多于 2。
      这条断言专门抓「把 merge 换成 LParse.Items」的退化。 }
    CheckTrue(Ctl.CompItemCount > 2, 'merge keeps local candidates');
    CheckEqual('zuluLsp', Ctl.CompItemText(0), 'lsp item first');
  finally
    Probe.Free;
    Port.Free;
    CloseCtl(Ctl, Th);
  end;
end;

{ ── ⑤ 陈旧丢弃 ── }

procedure TestStaleDrop;
var
  Ctl: TEditorPageCtl;
  Th: TTuiTheme;
  Port: TFakePort;
  Probe: TParamsProbe;
  R: TEditorLspResult;
begin
  OpenCtl(Ctl, Th);
  Port := TFakePort.Create;
  Probe := TParamsProbe.Create;
  try
    Probe.Ret := '{"textDocument":{"uri":"' + kUri + '"}}';
    Ctl.CompLspSetPort(Port as IEditorLspPort);
    Ctl.CompLspSetCapabilities([elcCompletion], kInitJson);
    Ctl.CompLspSetParamsHook(@Probe.Hook);
    Ctl.CompProbeOpen('x');
    Ctl.CompLspStart('x', True);

    { 版本不匹配 → 丢弃。 }
    R.Feature := elfCompletion;
    R.RequestId := 1;
    R.Gen := 0;
    R.Pos := Ctl.CaretByteProbe;
    R.DocVersion := Ctl.DocVersion + 99;
    R.PayloadJson := '{"items":[{"label":"stale"}]}';
    R.Outcome := eloSuccess;
    R.ErrorCode := 0;
    R.ErrorMessage := '';
    Ctl.CompLspApply(R);
    CheckEqual(1, Ctl.CompLspStaleCount, 'version mismatch counted as stale');

    { 弹层关闭后迟到 → 计入 stale，不强行开弹层。 }
    Ctl.CompProbeClose;
    Ctl.CompLspApply(R);
    CheckFalse(Ctl.CompOpenState, 'closed popup not resurrected');
  finally
    Probe.Free;
    Port.Free;
    CloseCtl(Ctl, Th);
  end;
end;

{ ── ⑥ 错误 / ⑦ 空畸形 ── }

procedure TestErrorAndEmpty;
var
  Ctl: TEditorPageCtl;
  Th: TTuiTheme;
  Port: TFakePort;
  Probe: TParamsProbe;
  R: TEditorLspResult;
begin
  OpenCtl(Ctl, Th);
  Port := TFakePort.Create;
  Probe := TParamsProbe.Create;
  try
    Probe.Ret := '{"textDocument":{"uri":"' + kUri + '"}}';
    Ctl.CompLspSetPort(Port as IEditorLspPort);
    Ctl.CompLspSetCapabilities([elcCompletion], kInitJson);
    Ctl.CompLspSetParamsHook(@Probe.Hook);
    Ctl.CompProbeOpen('x');
    Ctl.CompLspStart('x', True);
    CheckTrue(Ctl.CompLspActive, 'in flight before error');

    { 错误响应：不弹、计入 error。 }
    R.Feature := elfCompletion;
    R.RequestId := 1;
    R.Gen := 0;
    R.Pos := Ctl.CaretByteProbe;
    R.DocVersion := Ctl.DocVersion;
    R.PayloadJson := '{"error":{"code":-32001,"message":"timeout"}}';
    R.Outcome := eloError;
    R.ErrorCode := -32001;
    R.ErrorMessage := 'timeout';
    Ctl.CompLspApply(R);
    CheckEqual(1, Ctl.CompLspErrorCount, 'error counted');
    CheckTrue(Ctl.CompOpenState, 'error keeps local popup');

    { 空结果：保持本地候选不动。 }
    Ctl.CompLspStart('x', True);
    R.Outcome := eloSuccess;
    R.PayloadJson := '{"items":[]}';
    R.ErrorCode := 0;
    R.ErrorMessage := '';
    R.Pos := Ctl.CaretByteProbe;
    R.DocVersion := Ctl.DocVersion;
    Ctl.CompLspApply(R);
    CheckEqual(0, Ctl.CompLspAppliedCount, 'empty result not applied');

    { 畸形结果：同样不应用。 }
    Ctl.CompLspStart('x', True);
    R.PayloadJson := '{oops';
    R.Pos := Ctl.CaretByteProbe;
    R.DocVersion := Ctl.DocVersion;
    Ctl.CompLspApply(R);
    CheckEqual(0, Ctl.CompLspAppliedCount, 'malformed not applied');
  finally
    Probe.Free;
    Port.Free;
    CloseCtl(Ctl, Th);
  end;
end;

{ ── ⑧ 关弹层撤销 / 换端口 ── }

procedure TestCancelAndPortSwap;
var
  Ctl: TEditorPageCtl;
  Th: TTuiTheme;
  Port, Port2: TFakePort;
  Probe: TParamsProbe;
begin
  OpenCtl(Ctl, Th);
  Port := TFakePort.Create;
  Port2 := TFakePort.Create;
  Probe := TParamsProbe.Create;
  try
    Probe.Ret := '{"textDocument":{"uri":"' + kUri + '"}}';
    Ctl.CompLspSetPort(Port as IEditorLspPort);
    Ctl.CompLspSetCapabilities([elcCompletion], kInitJson);
    Ctl.CompLspSetParamsHook(@Probe.Hook);
    Ctl.CompProbeOpen('x');
    Ctl.CompLspStart('x', True);
    CheckTrue(Ctl.CompLspActive, 'in flight before close');
    Ctl.CompProbeClose;
    CheckFalse(Ctl.CompLspActive, 'close cancels in-flight');
    { 一次来自同 kind 覆盖（CompLspStart 二次发起取消首个），一次来自关闭。 }
    CheckEqual(2, Port.NCancel, 'close cancels at port');

    { 换端口：旧 pending 取消 + 新协调器（能力门重置为关）。 }
    Ctl.CompProbeOpen('x');
    Ctl.CompLspStart('x', True);
    CheckTrue(Ctl.CompLspActive, 'in flight before port swap');
    Ctl.CompLspSetPort(Port2 as IEditorLspPort);
    CheckFalse(Ctl.CompLspActive, 'port swap clears in-flight');
    Ctl.CompLspStart('x', True);
    CheckEqual(0, Port2.NRequest, 'port swap resets capability gate');
  finally
    Probe.Free;
    Port2.Free;
    Port.Free;
    CloseCtl(Ctl, Th);
  end;
end;

var
  T: TTestSuite;

begin
  T := TTestSuite.Create('tui.editor.lsp.wiring');
  T.Test('comp lsp capability gate (T6.3 L2b)', @TestCapabilityGate);
  T.Test('comp lsp trigger gate (T6.3 L2b)', @TestTriggerGate);
  T.Test('comp lsp result merge (T6.3 L2b)', @TestResultMerge);
  T.Test('comp lsp stale drop (T6.3 L2b)', @TestStaleDrop);
  T.Test('comp lsp error/empty (T6.3 L2b)', @TestErrorAndEmpty);
  T.Test('comp lsp cancel/port swap (T6.3 L2b)', @TestCancelAndPortSwap);
  if not T.Run then
    Halt(1);
end.
