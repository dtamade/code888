program test_lsp_semantics_wiring;

{**
 * T6.4 L1 — 语义/inlay 页控接线门测（零 IO/线程/进程）。
 * 8 腿：默认关 / 能力门 / 语义响应与行覆盖 / legend 降级 / inlay /
 * 迟到错误 / 关闭清态零开销 / RowTokensInto 覆盖不变量。
 *}

{$mode objfpc}{$H+}

uses
  nextpas.core.base,
  nextpas.core.test,
  nextpas.core.os.env,
  nextpas.core.json,
  nextpas.core.json.value,
  nextpas.core.tui.base,
  nextpas.core.tui.buffer,
  nextpas.core.tui.cell,
  code888.tui.app,
  code888.tui.port,
  code888.tui.theme,
  code888.tui.layout,
  code888.tui.syntax,
  code888.tui.editor.lsp,
  code888.tui.editor.lsp.requests,
  code888.tui.editor.lsp.semantics,
  code888.tui.session.editor;

const
  kPath = '/w/a.pas';
  kUri = 'file:///w/a.pas';
  kText = 'var x: Int;'#10'begin'#10'end.'#10;
  kInit = '{"capabilities":{"semanticTokensProvider":{"legend":' +
    '{"tokenTypes":["keyword","type","variable","number"]}},' +
    '"inlayHintProvider":true}}';
  kParams = '{"textDocument":{"uri":"file:///w/a.pas"}}';
  kSemantic = '{"result":{"resultId":"v1","data":[' +
    '0,0,3,0,0, 0,4,1,1,0, 1,0,5,3,0]}}';
  kInlay = '{"result":[' +
    '{"position":{"line":0,"character":3},"label":": Int"},' +
    '{"position":{"line":1,"character":0},"label":"hint"}]}';
  { 像素门测专用：label 在正文 kText 中绝无出现，避免断言撞正文。 }
  kInlayPaint = '{"result":[' +
    '{"position":{"line":0,"character":3},"label":"INLAY7"}]}';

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
    LastParams: string;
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
  Inc(FRefCount); Result := FRefCount;
end;
function TFakePort._Release: LongInt; cdecl;
begin
  Dec(FRefCount); Result := FRefCount;
end;
function TFakePort.QueryInterface(constref IID: TGUID; out Obj): LongInt; cdecl;
begin
  if GetInterface(IID, Obj) then Result := 0 else Result := -1;
end;
constructor TFakePort.Create;
begin
  inherited Create; FRefCount := 0; NextId := 800; NRequest := 0;
  LastMethod := ''; LastParams := '';
end;
procedure TFakePort.DidOpen(const APath, AText, ALangId: string); begin end;
procedure TFakePort.DidChange(const APath: string; AVersion: Int64;
  const AChange: TEditorLspChange); begin end;
procedure TFakePort.DidSave(const APath: string); begin end;
procedure TFakePort.DidClose(const APath: string); begin end;
function TFakePort.Request(const AMethod, AParamsJson: string): Int64;
begin
  Inc(NRequest); LastMethod := AMethod; LastParams := AParamsJson;
  Result := NextId; Inc(NextId);
end;
procedure TFakePort.Cancel(ARequestId: Int64); begin end;
function TFakePort.TryTakeResponse(out ARequestId: Int64;
  out APayloadJson: string): Boolean;
begin
  ARequestId := 0; APayloadJson := ''; Result := False;
end;
function TFakePort.TryTakeNotification(out AMethod,
  APayloadJson: string): Boolean;
begin
  AMethod := ''; APayloadJson := ''; Result := False;
end;
function TFakePort.Capabilities: TEditorLspCapabilities;
begin
  Result := [];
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

function SemResult(const APayload: string;
  AOutcome: TEditorLspOutcome): TEditorLspResult;
begin
  Result.Feature := elfSemanticTokens;
  Result.RequestId := 1; Result.Gen := 0;
  Result.Pos := 0; Result.DocVersion := 0;
  Result.PayloadJson := APayload;
  Result.Outcome := AOutcome;
  Result.ErrorCode := 0; Result.ErrorMessage := '';
end;

function InlayResult(const APayload: string;
  AOutcome: TEditorLspOutcome): TEditorLspResult;
begin
  Result := SemResult(APayload, AOutcome);
  Result.Feature := elfInlayHint;
end;

procedure Setup(var ACtl: TEditorPageCtl; var APort: TFakePort;
  ACaps: TEditorLspCapabilities; const AInitJson: string);
begin
  ACtl.CompLspSetPort(APort as IEditorLspPort);
  ACtl.CompLspSetCapabilities(ACaps, AInitJson);
end;

{ ── ① 默认关（env 未设 = off） ── }

procedure TestDefaultOff;
var
  Ctl: TEditorPageCtl;
  Th: TTuiTheme;
  Port: TFakePort;
  R: TEditorLspResult;
begin
  OpenCtl(Ctl, Th);
  Port := TFakePort.Create;
  try
    CheckFalse(Ctl.SemanticEnabled, 'default env: semantics off');
    Setup(Ctl, Port, [elcSemanticTokens, elcInlayHints], kInit);
    Ctl.SemanticStart(kParams);
    CheckEqual(0, Port.NRequest, 'off: no semantic request');
    R := SemResult(kSemantic, eloSuccess);
    R.DocVersion := Ctl.DocVersion;
    Ctl.SemanticApply(R);
    CheckEqual(0, Ctl.SemanticTokenCount, 'off: result ignored');
    CheckEqual(0, Ctl.SemanticAppliedCount, 'off: not applied');
  finally
    Port.Free; Ctl.Free;
  end;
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
    Ctl.SemanticSetEnabled(True);
    Setup(Ctl, Port, [], '');
    Ctl.SemanticStart(kParams);
    Ctl.InlayStart(kParams);
    CheckEqual(0, Port.NRequest, 'no capability: no requests');
    Setup(Ctl, Port, [elcSemanticTokens, elcInlayHints], kInit);
    Ctl.SemanticStart(kParams);
    CheckEqual(1, Port.NRequest, 'semantic request sent');
    CheckEqual('textDocument/semanticTokens/full', Port.LastMethod,
      'semantic method');
    Ctl.InlayStart(kParams);
    CheckEqual(2, Port.NRequest, 'inlay request sent');
    CheckEqual('textDocument/inlayHint', Port.LastMethod, 'inlay method');
  finally
    Port.Free; Ctl.Free;
  end;
end;

{ ── ③ 语义响应 + 行覆盖 ── }

procedure TestSemanticApplyAndLineView;
var
  Ctl: TEditorPageCtl;
  Th: TTuiTheme;
  Port: TFakePort;
  R: TEditorLspResult;
begin
  OpenCtl(Ctl, Th);
  Port := TFakePort.Create;
  try
    Ctl.SemanticSetEnabled(True);
    Setup(Ctl, Port, [elcSemanticTokens], kInit);
    Ctl.SemanticStart(kParams);
    R := SemResult(kSemantic, eloSuccess);
    R.DocVersion := Ctl.DocVersion;
    Ctl.SemanticApply(R);
    CheckEqual(3, Ctl.SemanticTokenCount, 'three semantic tokens');
    CheckEqual(1, Ctl.SemanticAppliedCount, 'applied once');
    CheckEqual(2, Ctl.SemanticLineCount(0), 'two tokens on line 0');
    CheckEqual(1, Ctl.SemanticLineCount(1), 'one token on line 1');
    CheckEqual(0, Ctl.SemanticLineCount(9), 'no tokens on absent line');
  finally
    Port.Free; Ctl.Free;
  end;
end;

{ ── ④ legend 降级（init 原文不可得） ── }

procedure TestLegendDegrade;
var
  Ctl: TEditorPageCtl;
  Th: TTuiTheme;
  Port: TFakePort;
  R: TEditorLspResult;
begin
  { 装配点拿不到 initialize 原文（既有 triggerCharacters 同款降级）：
    legend 空 → 所有 tokenType 回退 tkText，但**区间仍正确**。 }
  OpenCtl(Ctl, Th);
  Port := TFakePort.Create;
  try
    Ctl.SemanticSetEnabled(True);
    Setup(Ctl, Port, [elcSemanticTokens], '');
    Ctl.SemanticStart(kParams);
    R := SemResult(kSemantic, eloSuccess);
    R.DocVersion := Ctl.DocVersion;
    Ctl.SemanticApply(R);
    CheckEqual(3, Ctl.SemanticTokenCount, 'intervals still parsed');
    CheckEqual(2, Ctl.SemanticLineCount(0), 'line view intact without legend');
  finally
    Port.Free; Ctl.Free;
  end;
end;

{ ── ⑤ inlay ── }

procedure TestInlayApply;
var
  Ctl: TEditorPageCtl;
  Th: TTuiTheme;
  Port: TFakePort;
  R: TEditorLspResult;
begin
  OpenCtl(Ctl, Th);
  Port := TFakePort.Create;
  try
    Ctl.SemanticSetEnabled(True);
    Setup(Ctl, Port, [elcInlayHints], kInit);
    Ctl.InlayStart(kParams);
    R := InlayResult(kInlay, eloSuccess);
    R.DocVersion := Ctl.DocVersion;
    Ctl.InlayApply(R);
    CheckEqual(2, Ctl.InlayCount, 'two inlay hints');
    CheckEqual(1, Ctl.InlayAppliedCount, 'applied once');
    { 空结果：合法、不弹（LspParseInlayHints fail-soft）。 }
    Ctl.InlayApply(InlayResult('{"result":[]}', eloSuccess));
    CheckEqual(0, Ctl.InlayCount, 'empty inlay clears');
    { 迟到 inlay（版本不符）→ 必须丢弃；否则删掉版本门门测看不出。 }
    Ctl.InlayStart(kParams);
    R := InlayResult(kInlay, eloSuccess);
    R.DocVersion := Ctl.DocVersion + 7;
    Ctl.InlayApply(R);
    CheckEqual(0, Ctl.InlayCount, 'stale inlay dropped');
    CheckEqual(1, Ctl.SemanticStaleCount, 'inlay stale counted');
  finally
    Port.Free; Ctl.Free;
  end;
end;

{ ── ⑥ 迟到 / 错误 ── }

procedure TestStaleAndError;
var
  Ctl: TEditorPageCtl;
  Th: TTuiTheme;
  Port: TFakePort;
  R: TEditorLspResult;
begin
  OpenCtl(Ctl, Th);
  Port := TFakePort.Create;
  try
    Ctl.SemanticSetEnabled(True);
    Setup(Ctl, Port, [elcSemanticTokens, elcInlayHints], kInit);
    Ctl.SemanticStart(kParams);
    R := SemResult(kSemantic, eloSuccess);
    R.DocVersion := Ctl.DocVersion + 5;
    Ctl.SemanticApply(R);
    CheckEqual(0, Ctl.SemanticTokenCount, 'stale: no frame');
    CheckEqual(1, Ctl.SemanticStaleCount, 'stale counted');
    Ctl.SemanticStart(kParams);
    R := SemResult('{"error":{"code":-32001,"message":"t"}}', eloError);
    Ctl.SemanticApply(R);
    CheckEqual(1, Ctl.SemanticErrorCount, 'error counted');
    { 畸形 payload：fail-soft 不改文不改色。 }
    Ctl.SemanticStart(kParams);
    R := SemResult('{oops', eloSuccess);
    R.DocVersion := Ctl.DocVersion;
    Ctl.SemanticApply(R);
    CheckEqual(2, Ctl.SemanticErrorCount, 'malformed counted');
  finally
    Port.Free; Ctl.Free;
  end;
end;

{ ── ⑦ 关闭清态 + 零开销 ── }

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
    Ctl.SemanticSetEnabled(True);
    Setup(Ctl, Port, [elcSemanticTokens, elcInlayHints], kInit);
    Ctl.SemanticStart(kParams);
    R := SemResult(kSemantic, eloSuccess);
    R.DocVersion := Ctl.DocVersion;
    Ctl.SemanticApply(R);
    Ctl.InlayStart(kParams);
    Ctl.InlayApply(InlayResult(kInlay, eloSuccess));
    CheckTrue(Ctl.SemanticTokenCount > 0, 'frame populated');
    CheckTrue(Ctl.InlayCount > 0, 'hints populated');
    Ctl.SemanticSetEnabled(False);
    CheckFalse(Ctl.SemanticEnabled, 'disabled');
    CheckEqual(0, Ctl.SemanticTokenCount, 'frame cleared (zero overhead)');
    CheckEqual(0, Ctl.InlayCount, 'hints cleared');
    Ctl.SemanticStart(kParams);
    CheckEqual(2, Port.NRequest, 'disabled: no new request');
  finally
    Port.Free; Ctl.Free;
  end;
end;

{ ── ⑧ RowTokensInto 覆盖不变量（语义优先/语法回退） ── }

procedure TestRowTokensOverlayInvariant;
var
  Ctl: TEditorPageCtl;
  Th: TTuiTheme;
  Port: TFakePort;
  R: TEditorLspResult;
begin
  { 直接验纯叶 + 页控组合的契约：语义帧有 token 的行，经
    EditorLspSemanticTokensOfLine 产出的 span 可与语法 span 同形追加；
    无语义帧时 ANeeded=0（回退语法）。 }
  OpenCtl(Ctl, Th);
  Port := TFakePort.Create;
  try
    Ctl.SemanticSetEnabled(True);
    Setup(Ctl, Port, [elcSemanticTokens], kInit);
    Ctl.SemanticStart(kParams);
    R := SemResult(kSemantic, eloSuccess);
    R.DocVersion := Ctl.DocVersion;
    Ctl.SemanticApply(R);
    { 页控的 SemanticLineCount 用同一个 AColOfLine 换算，>0 即证明
      RowTokensInto 能拿到可覆盖的语义 span。 }
    CheckTrue(Ctl.SemanticLineCount(0) >= 2, 'line 0 has overlay spans');
    CheckEqual(0, Ctl.SemanticLineCount(99), 'absent line falls back to syntax');
    { 帧清空后所有行回退语法（关闭零开销）。 }
    Ctl.SemanticClose;
    CheckEqual(0, Ctl.SemanticLineCount(0), 'cleared frame: syntax only');
  finally
    Port.Free; Ctl.Free;
  end;
end;

{ ── ⑨ T6.4 L2：delta 编排（同一槽按 resultId 切 full/delta） ── }

procedure TestDeltaOrchestration;
var
  Ctl: TEditorPageCtl;
  Th: TTuiTheme;
  Port: TFakePort;
  R: TEditorLspResult;
begin
  OpenCtl(Ctl, Th);
  Port := TFakePort.Create;
  try
    Ctl.SemanticSetEnabled(True);
    Setup(Ctl, Port, [elcSemanticTokens], kInit);
    Ctl.SemanticStart(kParams);
    CheckEqual('textDocument/semanticTokens/full', Port.LastMethod,
      'first request uses full');
    R := SemResult(kSemantic, eloSuccess);
    R.DocVersion := Ctl.DocVersion;
    Ctl.SemanticApply(R);
    CheckEqual(3, Ctl.SemanticTokenCount, 'first frame 3 tokens');
    Ctl.SemanticStart(kParams);
    CheckEqual('textDocument/semanticTokens/full/delta', Port.LastMethod,
      'second request uses delta');
    CheckTrue(Pos('"previousResultId":"v1"', Port.LastParams) > 0,
      'delta params carry previousResultId');
    { edits 删第二 token（5 uint）插一个（5 uint）→ 仍是 3 token。 }
    R := SemResult('{"result":{"resultId":"v2","edits":[' +
      '{"start":5,"deleteCount":5,"data":[1,0,4,4,0]}]}}', eloSuccess);
    R.DocVersion := Ctl.DocVersion;
    Ctl.SemanticApply(R);
    CheckEqual(3, Ctl.SemanticTokenCount, 'delta frame applied');
    CheckEqual(1, Ctl.SemanticLineCount(1), 'patched token on line 1');
    CheckEqual(2, Ctl.SemanticAppliedCount, 'both frames applied');
    { 越界 delta → 零副作用保留上一帧。 }
    Ctl.SemanticStart(kParams);
    R := SemResult('{"result":{"edits":[{"start":999,"deleteCount":1}]}}',
      eloSuccess);
    R.DocVersion := Ctl.DocVersion;
    Ctl.SemanticApply(R);
    CheckEqual(3, Ctl.SemanticTokenCount, 'malformed delta keeps prior frame');
  finally
    Port.Free; Ctl.Free;
  end;
end;

{ ── ⑩ legend 分级（init 原文闭环后颜色不再全回退） ── }

procedure TestLegendGrading;
var
  Ctl: TEditorPageCtl;
  Th: TTuiTheme;
  Port: TFakePort;
  R: TEditorLspResult;
begin
  OpenCtl(Ctl, Th);
  Port := TFakePort.Create;
  try
    Ctl.SemanticSetEnabled(True);
    Setup(Ctl, Port, [elcSemanticTokens], kInit);
    Ctl.SemanticStart(kParams);
    R := SemResult(kSemantic, eloSuccess);
    R.DocVersion := Ctl.DocVersion;
    Ctl.SemanticApply(R);
    CheckTrue(Ctl.SemanticFirstKind = Int64(Ord(tkKeyword)),
      'first token graded keyword (not tkText fallback)');
  finally
    Port.Free; Ctl.Free;
  end;
end;

{ ── ⑪ inlay 虚拟文本：数据面 + 绘制挂接不变量 ── }

procedure TestInlayPaintData;
var
  Ctl: TEditorPageCtl;
  Th: TTuiTheme;
  Port: TFakePort;
  R: TEditorLspResult;
begin
  OpenCtl(Ctl, Th);
  Port := TFakePort.Create;
  try
    Ctl.SemanticSetEnabled(True);
    Setup(Ctl, Port, [elcInlayHints], kInit);
    Ctl.InlayStart(kParams);
    R := InlayResult(kInlay, eloSuccess);
    R.DocVersion := Ctl.DocVersion;
    Ctl.InlayApply(R);
    CheckEqual(2, Ctl.InlayCount, 'hints present for paint overlay');
    { 关闭清态 → 虚拟文本零残影（绘制入口按 FSemanticsOn 早退）。 }
    Ctl.SemanticSetEnabled(False);
    CheckEqual(0, Ctl.InlayCount, 'disabled: no virtual text data');
  finally
    Port.Free; Ctl.Free;
  end;
end;

{ ── ⑫ 判形单一真源：resultId 内容不参与 shape 判定 + opaque 转义 ── }

procedure TestDeltaShapeAndOpaqueId;
var
  Ctl: TEditorPageCtl;
  Th: TTuiTheme;
  Port: TFakePort;
  R: TEditorLspResult;
  LDoc: IJsonDocument;
begin
  OpenCtl(Ctl, Th);
  Port := TFakePort.Create;
  try
    Ctl.SemanticSetEnabled(True);
    Setup(Ctl, Port, [elcSemanticTokens], kInit);
    Ctl.SemanticStart(kParams);
    { 首帧 full 响应故意带一个无关的 "edits":null 字段：旧实现的
      Pos('"edits"') 文本嗅探会把首帧误判为 delta，从而用空 ABase.legend
      解码 → 颜色全回退 tkText；新实现按「帧有 resultId 与否」判形，
      首帧走 full 用 init 真 legend → tkKeyword。resultId 含引号/反斜杠
      同时验 opaque 转义（旧裸拼会造非法 JSON）。 }
    R := SemResult('{"result":{"resultId":"say\"edits\"\\v",' +
      '"edits":null,"data":[0,0,3,0,0, 0,4,1,1,0, 1,0,5,3,0]}}',
      eloSuccess);
    R.DocVersion := Ctl.DocVersion;
    Ctl.SemanticApply(R);
    CheckEqual(3, Ctl.SemanticTokenCount, 'full decoded by frame-id gate');
    CheckEqual(Int64(Ord(tkKeyword)), Ctl.SemanticFirstKind,
      'first frame keeps real legend (not delta empty-base fallback)');
    { 第二帧：delta params 必须是合法 JSON，且 id 原样回读无损。 }
    Ctl.SemanticStart(kParams);
    CheckEqual('textDocument/semanticTokens/full/delta', Port.LastMethod,
      'still delta after opaque id');
    LDoc := JsonParse(Port.LastParams);
    CheckFalse(LDoc.HasError, 'delta params valid JSON with opaque id');
    CheckEqual('say"edits"\v',
      JsonStrField(LDoc.Root, 'previousResultId'), 'opaque id round-trips');
    CheckTrue(LDoc.Root.ObjectHas('textDocument'), 'original params kept');
    { server 回全量 data 当 delta 应答（LSP 允许）→ 纯叶两形通吃，帧更新。 }
    R := SemResult('{"result":{"resultId":"v9","data":[' +
      '0,0,3,0,0, 0,4,1,1,0, 1,0,5,3,0]}}', eloSuccess);
    R.DocVersion := Ctl.DocVersion;
    Ctl.SemanticApply(R);
    CheckEqual(2, Ctl.SemanticAppliedCount, 'full-data delta reply applied');
    CheckEqual(3, Ctl.SemanticTokenCount, 'delta full-data frame intact');
  finally
    Port.Free; Ctl.Free;
  end;
end;

{ ── ⑬ inlay 虚拟文本：Render 像素级证据（删挂接即红） ── }

procedure TestInlayRenderPixels;
var
  Ctl: TEditorPageCtl;
  Th: TTuiTheme;
  Port: TFakePort;
  R: TEditorLspResult;
  L: TTuiLayout;
  LB: TBuffer;
begin
  OpenCtl(Ctl, Th);
  Port := TFakePort.Create;
  L := Default(TTuiLayout);
  L.Side := TRect.Make(0, 0, 60, 8);
  LB := TBuffer.CreateFilled(TRect.Make(0, 0, 60, 8), TCell(CELL_EMPTY));
  try
    Ctl.SemanticSetEnabled(True);
    Setup(Ctl, Port, [elcInlayHints], kInit);
    Ctl.InlayStart(kParams);
    R := InlayResult(kInlayPaint, eloSuccess);
    R.DocVersion := Ctl.DocVersion;
    Ctl.InlayApply(R);
    Ctl.Render(LB, L);
    { 逻辑行 0 的虚拟文本画在屏幕 Y=1 的行尾提示列；INLAY7 在正文里
      绝无出现，故断言不受正文歧义干扰。 }
    CheckTrue(Pos('INLAY7', string(LB.RowAsString(1))) > 0,
      'inlay virtual text painted on line 0');
    { 关闭清态后再渲染：虚拟文本零残影。 }
    Ctl.SemanticSetEnabled(False);
    Ctl.Render(LB, L);
    CheckTrue(Pos('INLAY7', string(LB.RowAsString(1))) = 0,
      'disabled: no virtual text residue');
  finally
    LB.Free; Port.Free; Ctl.Free;
  end;
end;

var
  T: TTestSuite;

begin
  T := TTestSuite.Create('tui.editor.lsp.semantics.wiring');
  T.Test('semantics default off (T6.4 L1)', @TestDefaultOff);
  T.Test('semantics capability gate (T6.4 L1)', @TestCapabilityGate);
  T.Test('semantic apply/line view (T6.4 L1)', @TestSemanticApplyAndLineView);
  T.Test('semantic legend degrade (T6.4 L1)', @TestLegendDegrade);
  T.Test('inlay apply (T6.4 L1)', @TestInlayApply);
  T.Test('semantic stale/error (T6.4 L1)', @TestStaleAndError);
  T.Test('semantics close clears (T6.4 L1)', @TestCloseClears);
  T.Test('row tokens overlay invariant (T6.4 L1)',
    @TestRowTokensOverlayInvariant);
  T.Test('semantic delta orchestration (T6.4 L2)', @TestDeltaOrchestration);
  T.Test('semantic legend grading (T6.4 L2)', @TestLegendGrading);
  T.Test('inlay paint data invariant (T6.4 L2)', @TestInlayPaintData);
  T.Test('semantic delta shape/opaque id (T6.4 L2)',
    @TestDeltaShapeAndOpaqueId);
  T.Test('inlay render pixels (T6.4 L2)', @TestInlayRenderPixels);
  if not T.Run then
    Halt(1);
end.
