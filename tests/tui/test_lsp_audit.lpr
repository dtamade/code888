program test_lsp_audit;

{**
 * T6.3 审查回归门测（R969）——把一次完整代码审查发现的缺陷钉成断言。
 *
 * 复审范围：L1 协调器 / L2 补全解析与合并 / L2b-L2c 接线 / L3b-L3c 浮层 /
 * L4b 跳转。以下每条都对应一个**实测确认过**的真实问题：
 *
 *   ① 合并去重性能：原实现在内层循环里对每个已收条目重新 `LowerCase` 整个
 *      label，200+200 实测 **1.88ms/次**（补全弹层每次 LSP 结果都要跑）。
 *      改为 key 缓存 + 一次性预分配后 **0.18ms**（10.4×）。此腿设性能上界，
 *      防止回退成 O(n²) 字符串重算。
 *   ② 关面清态：`Close` 只清了补全，hover/signature/references/待决跳转
 *      全部残留——它们都绑定当前文档位置，跨文档无意义。此腿断言关面后
 *      全部归零。
 *   ③ 打开失败清待决：跨文件跳转记录行列后，若目标文件打开失败（超限/
 *      二进制/不存在），残留的待决行列会让**下一次手动打开任意文件**被
 *      莫名跳走。此腿断言失败路径清干净。
 *
 * 失败即 Halt(1)。
 *}

{$mode objfpc}{$H+}

uses
  nextpas.core.base,
  nextpas.core.test,
  nextpas.core.time,
  code888.tui.port,
  code888.tui.theme,
  code888.tui.editor.lsp,
  code888.tui.editor.lsp.requests,
  code888.tui.editor.complete,
  code888.tui.editor.lsp.complete,
  code888.tui.session.editor;

const
  kPath = '/w/a.pas';
  kText = 'begin'#10'  Foo'#10'end.'#10;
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
    NRequest: Integer;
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
  NextId := 800;
  NRequest := 0;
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

{ ── ① 合并去重性能上界 ── }

function MkEntry(const S: string): TEditorCompletionEntry;
begin
  Result.Text := S;
  Result.Detail := '';
  Result.Kind := eckBuffer;
  Result.Body := '';
  Result.CaretOffset := -1;
end;

procedure TestMergePerformance;
const
  { 200+200 合并的性能上界（µs）。修复前实测 1880µs；修复后 180µs。
    取 800µs 作为门：既留 4× 余量给慢机器，又能在退化成 O(n²) 重算
    （回到 ~1.8ms）时立刻红。 }
  kMaxUsPerMerge = 800;
  kIterations = 50;
var
  LLsp, LLocal, LOut: TEditorCompletionEntryArray;
  LI: Integer;
  LT0, LT1: UInt64;
  LUs: Double;
begin
  SetLength(LLsp, 200);
  SetLength(LLocal, 200);
  for LI := 0 to 199 do
  begin
    LLsp[LI] := MkEntry('Candidate_' + IntToStr(LI));
    LLocal[LI] := MkEntry('LocalName_' + IntToStr(LI));
  end;
  { 预热一次（避免首次分配计入）。 }
  LOut := EditorLspCompletionMerge(LLsp, LLocal, 200);
  LT0 := GetTickCount64;
  for LI := 1 to kIterations do
    LOut := EditorLspCompletionMerge(LLsp, LLocal, 200);
  LT1 := GetTickCount64;
  LUs := (LT1 - LT0) * 1000.0 / kIterations;
  CheckEqual(200, System.Length(LOut), 'merge output capped at 200');
  CheckTrue(LUs < kMaxUsPerMerge,
    'merge 200+200 under ' + IntToStr(kMaxUsPerMerge) + 'us, got ' +
    IntToStr(Round(LUs)) + 'us');
  { 保持语义：LSP 优先 + 稳定序。帽 200 时 LSP 的 200 条占满，本地一条也
    进不来——这正确体现了「LSP 优先」，断言按此写（此前写成 LocalName_199
    是我的预期错，不是实现错）。 }
  CheckEqual('Candidate_0', LOut[0].Text, 'lsp first');
  CheckEqual('Candidate_199', LOut[199].Text, 'cap filled by LSP entries');
  { 帽放大时才轮到本地补充，且顺序稳定。 }
  LOut := EditorLspCompletionMerge(LLsp, LLocal, 300);
  CheckEqual(300, System.Length(LOut), 'merged to 300');
  CheckEqual('LocalName_0', LOut[200].Text, 'local fills after LSP');
end;

{ ── ② 关面清态 ── }

procedure TestCloseClearsAllLspState;
var
  Ctl: TEditorPageCtl;
  Th: TTuiTheme;
  Port: TFakePort;
  R: TEditorLspResult;
  LNote: string;
  LStatus: TuiFileReadStatus;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Ctl := TEditorPageCtl.Create(Th);
  Port := TFakePort.Create;
  LStatus := tfrOk;
  Ctl.Open(kPath, kText, LStatus, Int64(System.Length(kText)), False, True,
    '', LNote);
  try
    Ctl.CompLspSetPort(Port as IEditorLspPort);
    Ctl.CompLspSetCapabilities([elcHover, elcSignature, elcReferences], '');
    { 造出三种 LSP 面板态都「有内容」的状态。 }
    Ctl.HoverStart('{"textDocument":{"uri":"file:///w/a.pas"}}');
    R.Feature := elfHover;
    R.RequestId := 1; R.Gen := 0;
    R.Pos := Ctl.CaretByteProbe; R.DocVersion := Ctl.DocVersion;
    R.PayloadJson := '{"contents":"hover text"}';
    R.Outcome := eloSuccess; R.ErrorCode := 0; R.ErrorMessage := '';
    Ctl.HoverApply(R);
    CheckTrue(Ctl.HoverActive, 'hover shown before close');

    R.Feature := elfReferences;
    R.PayloadJson := '[{"uri":"file:///w/a.pas","range":{"start":' +
      '{"line":0,"character":0},"end":{"line":0,"character":1}}}]';
    R.Pos := Ctl.CaretByteProbe; R.DocVersion := Ctl.DocVersion;
    Ctl.ReferencesStart('{"textDocument":{"uri":"file:///w/a.pas"}}');
    Ctl.ReferencesApply(R);
    CheckTrue(Ctl.ReferencesActive, 'references shown before close');

    { 待决跨文件跳转（模拟 DefinitionApply 的跨文件分支）。 }
    Ctl.SetPendingNavProbe(3, 4);

    Ctl.Close;
    CheckFalse(Ctl.HoverActive, 'close clears hover');
    CheckFalse(Ctl.SignatureLspActive, 'close clears signature');
    CheckFalse(Ctl.ReferencesActive, 'close clears references');
    CheckEqual(0, Ctl.ReferenceCount, 'close clears reference rows');
    CheckEqual(-1, Ctl.PendingNavLine, 'close clears pending nav line');
  finally
    Port.Free;
    Ctl.Free;
  end;
end;

{ ── ③ 打开失败清待决 ── }

procedure TestOpenFailureClearsPendingNav;
var
  Ctl: TEditorPageCtl;
  Th: TTuiTheme;
  LNote: string;
  LStatus: TuiFileReadStatus;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Ctl := TEditorPageCtl.Create(Th);
  try
    LStatus := tfrOk;
    Ctl.Open(kPath, kText, LStatus, Int64(System.Length(kText)), False, True,
      '', LNote);
    { 设一个待决跳转，然后用「超限」状态打开失败。 }
    Ctl.SetPendingNavProbe(7, 2);
    CheckEqual(7, Ctl.PendingNavLine, 'pending set');
    LStatus := tfrTooLarge;
    Ctl.Open('/w/huge.pas', '', LStatus, 0, False, False, '打开失败：超过大小上限',
      LNote);
    CheckEqual(-1, Ctl.PendingNavLine,
      'open failure clears pending line (defect J)');
    { 关键后果：之后正常打开文件不应被残留目标跳走。 }
    LStatus := tfrOk;
    Ctl.Open(kPath, kText, LStatus, Int64(System.Length(kText)), False, True,
      '', LNote);
    CheckEqual(Int64(0), Ctl.CaretByteProbe,
      'subsequent open starts at offset 0, not the stale target');
  finally
    Ctl.Free;
  end;
end;

var
  T: TTestSuite;

begin
  T := TTestSuite.Create('tui.editor.lsp.audit');
  T.Test('merge 200+200 performance bound (audit)', @TestMergePerformance);
  T.Test('close clears all LSP state (audit)',
    @TestCloseClearsAllLspState);
  T.Test('open failure clears pending nav (audit)',
    @TestOpenFailureClearsPendingNav);
  if not T.Run then
    Halt(1);
end.
