{ E2-T1 — 右栏编辑页整块（组合面，CONTRACT §E1.5 装配表）。

  归属：编辑页全场——文件态机（`code888.tui.editor.filestate.TEditorFile`：
  buffer + 脏态机 + 升级面三件套）+ 页装配三件（页顶跟随 / 键路映射 / 渲染）。
  持有什么：FEd（态机 owner）、FTheme（借用）、FRect（最近一帧落账 rect）、
  FColMap（RenderRow 列映射复用池，跨行只扩不缩）。
  不持有什么：桥与窄口（打开文本由 loop 经窄口读回后注入；保存/外部编辑只出
  effect，写入路径单源 = loop → IRunPort，见 CONTRACT §31 / §E1.5）、reducer
  状态（编辑页不进 TTuiState）、高亮泵（loop OnTick 直取 FEd，本单元不推进）。

  纯度：零 I/O、零线程、零 fs——对外只有「文本注入」与「effect 出参」两条边。

  复用说明：头行文案 = `editor.filestate.EditorHeaderText`；行 token = `render.
  TuiEditorLineTokens`（升级面唯一消费点，§E1.4）；行绘制 = `render.row.
  RenderRow`（token 分色 + 字节→列映射单源，本单元不写第二套绘制器）；行文截断
  = `session.view.panel.SessionViewSideLineText`；光标块反色 = `render.row.
  RenderRowInvertStyle`。
}
unit code888.tui.session.editor;

interface

uses
  nextpas.core.tui.base,
  nextpas.core.tui.buffer,
  nextpas.core.tui.style,
  nextpas.core.tui.event,
  nextpas.core.text.grapheme,
  code888.version,
  code888.tui.app,
  code888.tui.theme,
  code888.tui.layout,
  code888.tui.port,
  code888.tui.syntax,
  code888.tui.scrollback.types,
  code888.tui.render,
  code888.tui.render.row,
  code888.tui.session.view.panel,
  code888.tui.editor.doc,
  code888.tui.editor.highlight,
  code888.tui.editor.filestate;

type
  TSessionLayout = code888.tui.layout.TTuiLayout;
  TSessionTheme = code888.tui.theme.TTuiTheme;

const
  { 打开拒绝行文（verdict 四态 + 窄口缺席；§E1.6「失败不静默」）。
    文案进状态行（会话 SetCopyHint），不是编辑页脚——拒绝时无页面可挂脚。 }
  kEditorOverCapNote = '打开失败：超过大小上限';
  kEditorBinaryNote = '打开失败：二进制内容（含 NUL）';
  kEditorBadEncNote = '打开失败：非 UTF-8 编码';
  kEditorIoNote = '打开失败：读取未完成';
  kEditorNoWorkPortNote = '打开失败：无工作区窄口';
  { 页内行文（编辑页脚；保存失败 / 外部编辑保留原稿都不静默，§E1.6） }
  kEditorKeptNote = '外部编辑未采纳 · 原稿保留';
  kEditorNormalizedNote = '行尾已归一为 LF（本版保存写 LF）';
  kEditorSaveNoPortNote = '保存未执行：无运行时窄口';
  kEditorEditNoPortNote = '外部编辑未执行：无运行时窄口';
  kEditorIdleHint = 'Ctrl+S 保存 · Ctrl+E 外部编辑 · Esc 关闭';

{ 裁决 → 行文（纯函数，门测直测面）：verdict 非 ok 按四态取文案，
  桥 note 非空即附「 · 」，ok 返回空串（调用方不写状态行）。 }
function EditorVerdictNote(AVerdict: TEditorOpenVerdict;
  const ANote: string): string;

type
  { 编辑页控制器（会话持有；Free 释放 FEd） }
  TEditorPageCtl = class
  private
    FTheme: TSessionTheme;
    FEd: TEditorFile;
    FRect: TRect;
    FColMap: TColMapArray;
    { 单行绘制：底色铺满 + token 分色 + 光标行反色块（见 §E1.4）。 }
    procedure PaintLine(ABuf: TBuffer; ARow, AX, AWidth, ALine: Integer;
      AIsCursorRow: Boolean; ACursorCol: Integer);
  public
    constructor Create(const ATheme: TSessionTheme);
    destructor Destroy; override;

    { 打开：verdict 门 + 归一 + 建面（超帽/二进制/坏编码/IO 四拒不建面，
      AFailNote 出拒绝行文）。成功返回 True（AFailNote 为空）。
      文本由 loop 经窄口读回注入——本单元不读盘（§31）。 }
    function Open(const APath, AText: string; AStatus: TuiFileReadStatus;
      AByteLen: Int64; AHasNul, AValidUtf8: Boolean; const ANote: string;
      out AFailNote: string): Boolean;
    procedure Close;
    function Active: Boolean;
    function HighlightActive: Boolean;
    function Ed: TEditorFile;

    { 键路（§E1.5 键路表）：编辑页在场一律吞键（含 Alt+PgUp/Dn 切页）；
      AHandled=False 只在编辑页不在场时回（调用方照走后续键路）。 }
    function KeyOp(const AEv: TKeyEvent;
      out AEffects: array of TTuiEffect; out AHandled: Boolean): Integer;

    { 保存生命周期（loop 经会话出口透传） }
    function SaveBegin(out APath, AText: string): Boolean;
    procedure SaveFinished(AOk: Boolean; const ANote: string);
    procedure ExternalSeed(out APath, AText: string);
    { 外部编辑回灌：桥只回机械探测位，裁决单源 = editor.doc.ExternalEditDecide；
      eeoApplied 才写回 buffer 并置脏（落盘仍走 Ctrl+S）。返回是否求重渲。 }
    function ExternalResult(AOk: Boolean; const ANewText: string;
      AExitCode: Integer; AStale, ANewOverCap, ANewBad: Boolean;
      const ANote: string): Boolean;

    { 渲染面：编辑页在场即占右栏整块（头行 + 视口行 + 页脚）。 }
    procedure Render(ABuf: TBuffer; const ALayout: TSessionLayout);
    function Rect: TRect;
  end;

implementation

function EditorVerdictNote(AVerdict: TEditorOpenVerdict;
  const ANote: string): string;
var
  LBase: string;
begin
  case AVerdict of
    eovOverCap: LBase := kEditorOverCapNote;
    eovBinary: LBase := kEditorBinaryNote;
    eovBadEncoding: LBase := kEditorBadEncNote;
    eovIoError: LBase := kEditorIoNote;
  else
    Exit('');                            { eovOk：无拒绝行文 }
  end;
  if ANote = '' then
    Result := LBase
  else
    Result := LBase + ' · ' + ANote;
end;

{ TEditorPageCtl }

constructor TEditorPageCtl.Create(const ATheme: TSessionTheme);
begin
  inherited Create;
  FTheme := ATheme;
  FEd := TEditorFile.Create;
  FRect := TRect.Make(0, 0, 0, 0);
  FColMap := nil;
end;

destructor TEditorPageCtl.Destroy;
begin
  FEd.Free;
  inherited Destroy;
end;

function TEditorPageCtl.Open(const APath, AText: string; AStatus: TuiFileReadStatus;
  AByteLen: Int64; AHasNul, AValidUtf8: Boolean; const ANote: string;
  out AFailNote: string): Boolean;
var
  LVerdict: TEditorOpenVerdict;
  LText: string;
  LNormalized: Boolean;
  LLines: TEditorLineArray;
  LLang: TLangId;
begin
  AFailNote := '';
  Result := False;
  if APath = '' then
  begin
    AFailNote := kEditorIoNote;
    Exit;
  end;
  LVerdict := EditorOpenVerdictOf(AStatus, AByteLen,
    CODE888_TUI_FILE_MAX_BYTES, AHasNul, AValidUtf8);
  if LVerdict <> eovOk then
  begin
    AFailNote := EditorVerdictNote(LVerdict, ANote);
    Exit;
  end;
  { BOM 剥离 + CRLF/CR → LF（§E1.6；保真不在 T1，归一即行文告知不静默） }
  LNormalized := EditorTextNormalize(AText, LText);
  LLines := EditorSplitLines(LText);
  { 语言：复用 syntax 的扩展名单源（AToolName='read' = 按文件名判据支，
    不另写第二套扩展名表）。lgNone 即留首屏行级。 }
  LLang := code888.tui.syntax.DetectLanguageByTool('read', APath);
  Result := FEd.Open(APath, LText, LLang,
    HighlightCapsOk(System.Length(LText), System.Length(LLines)));
  if not Result then
  begin
    AFailNote := kEditorIoNote;
    Exit;
  end;
  if LNormalized then
    FEd.SetNote(kEditorNormalizedNote);
end;

procedure TEditorPageCtl.Close;
begin
  FEd.Close;
  FRect := TRect.Make(0, 0, 0, 0);
end;

function TEditorPageCtl.Active: Boolean;
begin
  Result := FEd.IsOpen;
end;

function TEditorPageCtl.HighlightActive: Boolean;
begin
  Result := FEd.IsOpen and FEd.HighlightActive;
end;

function TEditorPageCtl.Ed: TEditorFile;
begin
  Result := FEd;
end;

function TEditorPageCtl.KeyOp(const AEv: TKeyEvent;
  out AEffects: array of TTuiEffect; out AHandled: Boolean): Integer;
var
  LOp: TEditorKeyOp;
begin
  Result := 0;
  AHandled := False;
  if not FEd.IsOpen then
    Exit;                                { 无编辑面：会话自决，不吞键 }
  AHandled := True;                      { 编辑页在场：一律吞键（§E1.5 末行） }
  LOp := FEd.KeyOp(AEv);
  case LOp of
    ekoNeedSave:
      if System.Length(AEffects) > 0 then
      begin
        AEffects[0].Kind := efFileSave;
        AEffects[0].Payload := '';
        Result := 1;
      end;
    ekoNeedExternal:
      if System.Length(AEffects) > 0 then
      begin
        AEffects[0].Kind := efFileExternalEdit;
        AEffects[0].Payload := '';
        Result := 1;
      end;
    ekoClose:
      Close;                             { 干净 ∨ 已 arm：回树页 }
  else
    begin end;                           { ekoConsumed：零 effect（键已落 buffer） }
  end;
end;

function TEditorPageCtl.SaveBegin(out APath, AText: string): Boolean;
begin
  Result := FEd.SaveBegin(APath, AText);
end;

procedure TEditorPageCtl.SaveFinished(AOk: Boolean; const ANote: string);
begin
  FEd.SaveFinished(AOk, ANote);
end;

procedure TEditorPageCtl.ExternalSeed(out APath, AText: string);
begin
  FEd.ExternalSeed(APath, AText);
end;

function TEditorPageCtl.ExternalResult(AOk: Boolean; const ANewText: string;
  AExitCode: Integer; AStale, ANewOverCap, ANewBad: Boolean;
  const ANote: string): Boolean;
begin
  Result := False;
  if not FEd.IsOpen then
    Exit;
  Result := True;
  if not AOk then
  begin
    FEd.SetNote(ANote);                  { 窄口/进程未见结果：只落行文不动稿 }
    Exit;
  end;
  if ExternalEditDecide(AExitCode, AStale, ANewOverCap, ANewBad) = eeoApplied then
  begin
    FEd.ApplyExternal(ANewText);         { 写回 buffer + 置脏（落盘仍走 Ctrl+S） }
    FEd.SetNote(ANote);
  end
  else
    FEd.SetNote(kEditorKeptNote);        { 任一探测命中：原稿保留（不静默） }
end;

function TEditorPageCtl.Rect: TRect;
begin
  Result := FRect;
end;

procedure TEditorPageCtl.PaintLine(ABuf: TBuffer; ARow, AX, AWidth, ALine: Integer;
  AIsCursorRow: Boolean; ACursorCol: Integer);
var
  LText: string;
  LView: TScrollbackViewLine;
  LBase: TStyle;
  LLen, LByte, LI: Integer;
  LGR: TGraphemeResult;
  LCh: string;
begin
  LText := FEd.LineText(ALine);
  LLen := System.Length(LText);
  LBase := ThemeStyleText(FTheme);
  if AIsCursorRow then
    LBase := ThemeStyleSelection(FTheme);   { 当前行底：选区色（光标行可见） }
  ABuf.FillH(AX, ARow, ' ', AWidth, LBase);
  { 行 token：前沿内 = 升级面真分词，前沿外 = 首屏行级（§E1.4 单源；
    渲染永不触发同步分词） }
  LView := Default(TScrollbackViewLine);
  LView.Text := LText;
  LView.Tokens := TuiEditorLineTokens(FEd.Highlight, ALine, FEd.Frontier,
    LText, FEd.Lang);
  RenderRow(ABuf, ARow, LView, LBase, FTheme.SyntaxPalette, FColMap, AX);
  if not AIsCursorRow then
    Exit;
  { 光标块：列 → 字节（RenderRow 落账的字节→列映射反查）→ 该字素整块反色。
    行尾（列 == 行宽）无字素即画空格块。 }
  LByte := -1;
  for LI := 1 to LLen do
    if FColMap[LI - 1] >= ACursorCol then
    begin
      LByte := LI - 1;
      Break;
    end;
  if LByte < 0 then
  begin
    ABuf.SetStringN(AX + ACursorCol, ARow, ' ', 1,
      RenderRowInvertStyle(LBase));
    Exit;
  end;
  LGR := GraphemeNext(PByte(PAnsiChar(LText)) + LByte, SizeUInt(LLen - LByte));
  LCh := System.Copy(LText, LByte + 1, LGR.ByteLen);
  ABuf.SetStringN(AX + ACursorCol, ARow, LCh, 1,
    RenderRowInvertStyle(LBase));
end;

procedure TEditorPageCtl.Render(ABuf: TBuffer; const ALayout: TSessionLayout);
var
  LWidth, LHeight, LRows, LTop, LLineCount, LCursorRow, LCursorCol: Integer;
  LI: Integer;
  LPos: TPosition;
  LHead, LNote: string;
begin
  if not FEd.IsOpen then
    Exit;
  FRect := ALayout.Side;
  LWidth := Integer(ALayout.Side.Width);
  LHeight := Integer(ALayout.Side.Height);
  if (LWidth <= 0) or (LHeight < 3) then
    Exit;                                { 窄屏右栏空矩形：不画（与文件窗同判据） }
  LLineCount := FEd.LineCount;
  LCursorRow := 0;
  LCursorCol := 0;
  if FEd.Editor <> nil then
  begin
    LCursorRow := FEd.Editor.CursorRow;
    LPos := FEd.Editor.CursorScreenPos(TRect.Make(0, 0, 0, 0));
    LCursorCol := Integer(LPos.X);       { X = 列（行号 gutter 关 = 零偏移） }
  end;
  LRows := LHeight - 2;                  { 头 1 行 + 脚 1 行 }
  if LRows < 1 then
    LRows := 1;
  FEd.FollowCursor(LRows);               { 页顶跟随光标（纯函数单源） }
  LTop := FEd.TopRow;
  { 头行：路径 + 脏标 + 光标行/行数（1-based 显示，§E1.3 单源） }
  LHead := EditorHeaderText(FEd.PathText, FEd.DirtyMark, LCursorRow,
    LLineCount, LWidth);
  case FEd.DirtyFlag of
    fdsSaveFailed: ABuf.SetString(ALayout.Side.X, ALayout.Side.Y, LHead,
      ThemeStyleErr(FTheme));
    fdsDirty, fdsSaving: ABuf.SetString(ALayout.Side.X, ALayout.Side.Y, LHead,
      ThemeStyleWarn(FTheme));
  else
    ABuf.SetString(ALayout.Side.X, ALayout.Side.Y, LHead,
      ThemeStyleFocus(FTheme));
  end;
  for LI := 0 to LRows - 1 do
    if LTop + LI < LLineCount then
      PaintLine(ABuf, Integer(ALayout.Side.Y) + 1 + LI, Integer(ALayout.Side.X),
        LWidth, LTop + LI, (LTop + LI) = LCursorRow, LCursorCol);
  { 脚行：有行文先行文（保存失败 / 归一 / 外部编辑），否则静态键提示 }
  LNote := FEd.NoteText;
  if LNote = '' then
    LNote := kEditorIdleHint;
  ABuf.SetString(ALayout.Side.X, Integer(ALayout.Side.Bottom) - 1,
    SessionViewSideLineText(LNote, '', LWidth), ThemeStyleDim(FTheme));
end;

end.
