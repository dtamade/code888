program test_lsp_complete_candidates;

{**
 * T6.3 L2c — 补全候选来源完整性门测（页控层，零 IO/线程/进程）。
 *
 * 这三个腿各自对应一个**实测确认过**的真实缺陷（修前全红）：
 *   ① 本地零候选时 LSP 仍是有效来源：`CompOpen` 曾经在 `LN=0` 时先
 *      `CompClose` 就返回，`CompLspStart` 永不执行 → 新文件 / `str.` 之后
 *      完全拿不到 LSP 补全。
 *   ② server 声明的 `triggerCharacters` 有独立通路：打 `.` 后左侧 token
 *      为空，旧逻辑 `CompTokenFromLine=False` 直接关弹层 → 触发字符形同虚设。
 *   ③ LSP 结果可以**撑起**弹层：本地为空时弹层本来就关着，旧逻辑
 *      `if not FCompOpen then Exit` 会把结果当迟到丢弃 → 永远不显示。
 *
 * 另外守住不回归的两条：
 *   ④ 本地有候选时仍是「合并」而非替换（既有语义）。
 *   ⑤ LSP 缺席（能力未声明）时本地补全行为与接线前完全一致。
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
  code888.tui.session.editor;

const
  kPath = '/w/a.pas';
  { 空文件：本地词索引无任何候选 → 只有 LSP 能提供补全。 }
  kEmptyText = '';
  { 有 `.` 但 `.` 后无 token：触发字符场景。 }
  kDotText = 'var x: Foo;'#10'begin'#10'  x.'#10'end.'#10;
  { 有本地词：合并场景。 }
  kWordText = 'procedure Alpha; begin end;'#10'begin'#10'  Al'#10'end.'#10;

  kInitJson = '{"capabilities":{"completionProvider":' +
    '{"triggerCharacters":["."]}}}';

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
  NextId := 600;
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
  Result := [];
end;

{ params hook 探针：返回固定 params，记录被问次数。 }
type
  TParamsProbe = class
  public
    Calls: Integer;
    Ret: string;
    function Hook(const APrefix: string; AManual: Boolean): string;
  end;

function TParamsProbe.Hook(const APrefix: string; AManual: Boolean): string;
begin
  Inc(Calls);
  Result := Ret;
end;

{ ── 辅助 ── }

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

function OkResult(const APayload: string): TEditorLspResult;
begin
  Result.Feature := elfCompletion;
  Result.RequestId := 1;
  Result.Gen := 0;
  Result.Pos := 0;
  Result.DocVersion := 0;
  Result.PayloadJson := APayload;
  Result.Outcome := eloSuccess;
  Result.ErrorCode := 0;
  Result.ErrorMessage := '';
end;

{ ── ① 本地零候选时 LSP 仍是有效来源 ── }

procedure TestLocalEmptyStillAsksLsp;
var
  Ctl: TEditorPageCtl;
  Th: TTuiTheme;
  Port: TFakePort;
  Probe: TParamsProbe;
begin
  { 空文件：任何前缀都不会有本地候选。修前 CompOpen 会先 CompClose 返回，
    CompLspStart 永不执行 → Port.NRequest 恒 0。 }
  OpenCtl(Ctl, Th, kEmptyText);
  Port := TFakePort.Create;
  Probe := TParamsProbe.Create;
  try
    Probe.Ret := '{"textDocument":{"uri":"file:///w/a.pas"}}';
    Ctl.CompLspSetPort(Port as IEditorLspPort);
    Ctl.CompLspSetCapabilities([elcCompletion], kInitJson);
    Ctl.CompLspSetParamsHook(@Probe.Hook);
    Ctl.CompProbeOpen('zz');
    CheckEqual(1, Port.NRequest,
      'local empty: LSP still asked (defect 1)');
    CheckEqual('textDocument/completion', Port.LastMethod,
      'completion method');
    CheckEqual(0, Ctl.CompItemCount, 'no local candidates');
    CheckFalse(Ctl.CompOpenState, 'popup not open until LSP replies');
  finally
    Probe.Free;
    Port.Free;
    Ctl.Free;
  end;
end;

{ ── ② triggerCharacters 独立通路 ── }

procedure TestTriggerCharPath;
var
  Ctl: TEditorPageCtl;
  Th: TTuiTheme;
  Port: TFakePort;
  Probe: TParamsProbe;
begin
  { 文本末尾是 `x.`：caret 左侧 token 为空。修前 CompAfterEdit 走
    CompTokenFromLine=False → CompClose，triggerCharacter 完全没用。 }
  OpenCtl(Ctl, Th, kDotText);
  Port := TFakePort.Create;
  Probe := TParamsProbe.Create;
  try
    Probe.Ret := '{"textDocument":{"uri":"file:///w/a.pas"}}';
    Ctl.CompLspSetPort(Port as IEditorLspPort);
    Ctl.CompLspSetCapabilities([elcCompletion], kInitJson);
    Ctl.CompLspSetParamsHook(@Probe.Hook);
    { 把 caret 移到 `.` 之后（第 3 行 0-based 2，列 3 = `  x.` 之后）。 }
    Ctl.CaretMoveProbe(2, 4);
    Ctl.CompProbeAfterEdit;
    CheckEqual(1, Port.NRequest,
      'trigger char after dot asks LSP (defect 2)');
  finally
    Probe.Free;
    Port.Free;
    Ctl.Free;
  end;
end;

{ ── ③ LSP 结果能撑起弹层 ── }

procedure TestLspCanOpenPopup;
var
  Ctl: TEditorPageCtl;
  Th: TTuiTheme;
  Port: TFakePort;
  Probe: TParamsProbe;
  R: TEditorLspResult;
begin
  OpenCtl(Ctl, Th, kEmptyText);
  Port := TFakePort.Create;
  Probe := TParamsProbe.Create;
  try
    Probe.Ret := '{"textDocument":{"uri":"file:///w/a.pas"}}';
    Ctl.CompLspSetPort(Port as IEditorLspPort);
    Ctl.CompLspSetCapabilities([elcCompletion], kInitJson);
    Ctl.CompLspSetParamsHook(@Probe.Hook);
    Ctl.CompProbeOpen('zz');
    CheckFalse(Ctl.CompOpenState, 'popup closed before reply');
    { 本地无候选，弹层本就没开；LSP 结果必须能开面（修前被当迟到丢弃）。 }
    R := OkResult('{"items":[{"label":"zulu","kind":3},' +
      '{"label":"zebra","kind":3}]}');
    R.DocVersion := Ctl.DocVersion;
    R.Pos := Ctl.CaretByteProbe;
    Ctl.CompLspApply(R);
    CheckTrue(Ctl.CompOpenState, 'LSP opens popup (defect 3)');
    CheckEqual(2, Ctl.CompItemCount, 'two LSP candidates');
    CheckEqual('zulu', Ctl.CompItemText(0), 'first candidate');
    CheckEqual(1, Ctl.CompLspAppliedCount, 'applied counted');
  finally
    Probe.Free;
    Port.Free;
    Ctl.Free;
  end;
end;

{ ── ④ 本地有候选时是合并，不是替换 ── }

procedure TestMergeNotReplace;
var
  Ctl: TEditorPageCtl;
  Th: TTuiTheme;
  Port: TFakePort;
  Probe: TParamsProbe;
  R: TEditorLspResult;
  LLocal: Integer;
begin
  OpenCtl(Ctl, Th, kWordText);
  Port := TFakePort.Create;
  Probe := TParamsProbe.Create;
  try
    Probe.Ret := '{"textDocument":{"uri":"file:///w/a.pas"}}';
    Ctl.CompLspSetPort(Port as IEditorLspPort);
    Ctl.CompLspSetCapabilities([elcCompletion], kInitJson);
    Ctl.CompLspSetParamsHook(@Probe.Hook);
    Ctl.CaretMoveProbe(2, 2);           { `  Al` 行，token=Al }
    Ctl.CompProbeOpen('Al');
    CheckTrue(Ctl.CompOpenState, 'local popup opened');
    LLocal := Ctl.CompItemCount;
    CheckTrue(LLocal >= 1, 'local candidates exist');

    R := OkResult('{"items":[{"label":"Alpha2","kind":3}]}');
    R.DocVersion := Ctl.DocVersion;
    R.Pos := Ctl.CaretByteProbe;
    Ctl.CompLspApply(R);
    CheckEqual(LLocal + 1, Ctl.CompItemCount,
      'merge keeps local and adds LSP');
    CheckEqual('Alpha2', Ctl.CompItemText(0), 'LSP entry first');
  finally
    Probe.Free;
    Port.Free;
    Ctl.Free;
  end;
end;

{ ── ④b Esc 关闭后迟到结果不得复活弹层 ── }

procedure TestLateAfterCloseDoesNotReopen;
var
  Ctl: TEditorPageCtl;
  Th: TTuiTheme;
  Port: TFakePort;
  Probe: TParamsProbe;
  R: TEditorLspResult;
begin
  { 这是修 defect 3（LSP 可撑起弹层）时引入的新风险：既然结果能开面，
    就必须能区分「本地为空所以还没开」与「用户已经 Esc 关掉」。 }
  OpenCtl(Ctl, Th, kEmptyText);
  Port := TFakePort.Create;
  Probe := TParamsProbe.Create;
  try
    Probe.Ret := '{"textDocument":{"uri":"file:///w/a.pas"}}';
    Ctl.CompLspSetPort(Port as IEditorLspPort);
    Ctl.CompLspSetCapabilities([elcCompletion], kInitJson);
    Ctl.CompLspSetParamsHook(@Probe.Hook);
    Ctl.CompProbeOpen('zz');
    CheckFalse(Ctl.CompOpenState, 'closed before reply (local empty)');
    { 用户按 Esc（显式关闭）——会话号递增，在飞结果作废。 }
    Ctl.CompProbeClose;
    R := OkResult('{"items":[{"label":"zulu"}]}');
    R.DocVersion := Ctl.DocVersion;
    R.Pos := Ctl.CaretByteProbe;
    Ctl.CompLspApply(R);
    CheckFalse(Ctl.CompOpenState, 'late result must not reopen after Esc');
    CheckEqual(1, Ctl.CompLspStaleCount, 'counted as stale');
  finally
    Probe.Free;
    Port.Free;
    Ctl.Free;
  end;
end;

{ ── ⑤ LSP 缺席时本地行为不变 ── }

procedure TestLocalUnchangedWithoutLsp;
var
  Ctl: TEditorPageCtl;
  Th: TTuiTheme;
  Port: TFakePort;
  Probe: TParamsProbe;
begin
  OpenCtl(Ctl, Th, kWordText);
  Port := TFakePort.Create;
  Probe := TParamsProbe.Create;
  try
    Probe.Ret := '{"textDocument":{"uri":"file:///w/a.pas"}}';
    Ctl.CompLspSetPort(Port as IEditorLspPort);
    { 能力未声明：全链路零请求，本地补全照常。 }
    Ctl.CompLspSetCapabilities([], '');
    Ctl.CompLspSetParamsHook(@Probe.Hook);
    Ctl.CaretMoveProbe(2, 2);
    Ctl.CompProbeOpen('Al');
    CheckTrue(Ctl.CompOpenState, 'local popup still opens');
    CheckEqual(0, Port.NRequest, 'no LSP request without capability');
    CheckEqual(0, Probe.Calls, 'params hook not consulted');
    { 空文件时本地无候选、无能力 → 弹层保持关闭（不画空框）。 }
    Ctl.CompProbeClose;
    Ctl.CompProbeOpen('qq');
    CheckEqual(0, Port.NRequest, 'still no request');
  finally
    Probe.Free;
    Port.Free;
    Ctl.Free;
  end;
end;

var
  T: TTestSuite;

begin
  T := TTestSuite.Create('tui.editor.lsp.complete.candidates');
  T.Test('local empty still asks LSP (T6.3 L2c)',
    @TestLocalEmptyStillAsksLsp);
  T.Test('trigger char独立通路 (T6.3 L2c)', @TestTriggerCharPath);
  T.Test('LSP can open popup (T6.3 L2c)', @TestLspCanOpenPopup);
  T.Test('late after Esc no reopen (T6.3 L2c)',
    @TestLateAfterCloseDoesNotReopen);
  T.Test('local+LSP merge not replace (T6.3 L2c)', @TestMergeNotReplace);
  T.Test('local unchanged without LSP (T6.3 L2c)',
    @TestLocalUnchangedWithoutLsp);
  if not T.Run then
    Halt(1);
end.
