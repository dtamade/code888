unit code888.tui.editor.completion.ui;

{**
 * T3.2 — 补全弹层绘制/命中几何（从 `session.editor` 下沉）。
 *
 * 只读候选快照 + 选中项 + caret 锚点，负责：框宽/框高/可见行/滚动偏移、
 * 边框/列表/滚动条绘制、鼠标命中矩形与行号换算。候选列表/索引/LSP 状态
 * 仍是页面状态（后续切片再搬）；本单元不扫描正文、不发请求、不写 buffer。
 *
 * 行缓存失效由调用方回调（页面持 FRowService）；本单元只给出覆盖行区间。
 *}

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.base,
  nextpas.core.tui.base,
  nextpas.core.tui.buffer,
  nextpas.core.tui.style,
  code888.tui.layout,
  code888.tui.theme,
  code888.tui.editor.complete;

const
  kEditorCompVisible = 8;
  kEditorCompMaxW = 60;
  kEditorCompMinW = 20;

type
  TEditorCompletionInvalidateFn = procedure(ARow: Integer) of object;

  TEditorCompletionView = class
  private
    FBoxX, FBoxY, FBoxW, FBoxH, FVis, FTop: Integer;
  public
    constructor Create;
    procedure Close(AInvalidate: TEditorCompletionInvalidateFn);
    { 画弹层；调用方保证候选非空且 ARows>=3。 }
    procedure Render(ABuf: TBuffer; const ALayout: TTuiLayout;
      ARows, LGutW: Integer; const ATheme: TTuiTheme;
      const AItems: TEditorCompletionEntryArray; ASel, ACaretX,
      ACaretY: Integer; AInvalidate: TEditorCompletionInvalidateFn);
    function Contains(AX, AY: Integer): Boolean;
    { 弹层内行下标（0..FVis-1）；越界 -1。 }
    function RowAt(AY: Integer): Integer;
    function BoxX: Integer;
    function BoxY: Integer;
    function BoxWidth: Integer;
    function BoxHeight: Integer;
    function Visible: Integer;
    function Top: Integer;
  end;

implementation

uses
  code888.tui.modal,
  code888.tui.session.view.geom;

constructor TEditorCompletionView.Create;
begin
  inherited Create;
  FBoxX := 0;
  FBoxY := 0;
  FBoxW := 0;
  FBoxH := 0;
  FVis := 0;
  FTop := 0;
end;

procedure TEditorCompletionView.Close(
  AInvalidate: TEditorCompletionInvalidateFn);
var
  LI: Integer;
begin
  if (FBoxW > 0) and (AInvalidate <> nil) then
    for LI := FBoxY to FBoxY + FBoxH - 1 do
      AInvalidate(LI);
  FBoxX := 0;
  FBoxY := 0;
  FBoxW := 0;
  FBoxH := 0;
  FVis := 0;
  FTop := 0;
end;

procedure TEditorCompletionView.Render(ABuf: TBuffer;
  const ALayout: TTuiLayout; ARows, LGutW: Integer; const ATheme: TTuiTheme;
  const AItems: TEditorCompletionEntryArray; ASel, ACaretX, ACaretY: Integer;
  AInvalidate: TEditorCompletionInvalidateFn);
var
  LN, LVis, LTop, LBoxW, LBoxH, LX, LY, LI, LRowY: Integer;
  LBodyTop, LBodyBottom, LMaxW, LContentW, LScrollX: Integer;
  LBaseStyle, LDimStyle, LSelStyle, LBorderStyle, LTitleStyle: TStyle;
  LLabel, LDetail, LTitle: string;
  LCols: Integer;
  LThumbOfs, LThumbH: Integer;
begin
  LN := System.Length(AItems);
  if (LN = 0) or (ARows < 3) then
  begin
    Close(AInvalidate);
    Exit;
  end;
  LBodyTop := Integer(ALayout.Side.Y) + 1;
  LBodyBottom := Integer(ALayout.Side.Bottom) - 2;   { 末行 = 页脚上一行 }
  if LBodyBottom < LBodyTop then
    Exit;
  LVis := LN;
  if LVis > kEditorCompVisible then
    LVis := kEditorCompVisible;
  if LVis > LBodyBottom - LBodyTop - 1 then
    LVis := LBodyBottom - LBodyTop - 1;              { 上下边框后至少 1 行 }
  if LVis < 1 then
    Exit;
  LBoxH := LVis + 2;
  LMaxW := Integer(ALayout.Side.Width);
  if LMaxW < 4 then
    Exit;
  LBoxW := kEditorCompMaxW;
  if LBoxW > LMaxW then
    LBoxW := LMaxW;
  if LBoxW < kEditorCompMinW then
    LBoxW := LMaxW;
  if LBoxW < 4 then
    Exit;
  { 水平锚点：caret 列；右侧越界左移，仍越界贴栏左。 }
  LX := ACaretX;
  if LX < Integer(ALayout.Side.X) then
    LX := Integer(ALayout.Side.X);
  if LX + LBoxW > Integer(ALayout.Side.X) + LMaxW then
    LX := Integer(ALayout.Side.X) + LMaxW - LBoxW;
  if LX < Integer(ALayout.Side.X) then
    LX := Integer(ALayout.Side.X);
  { 垂直锚点：caret 下一行；装不下翻上方；再不行贴正文顶。 }
  LY := ACaretY + 1;
  if (ACaretY < LBodyTop) or (LY + LBoxH - 1 > LBodyBottom) then
    LY := ACaretY - LBoxH;
  if LY < LBodyTop then
    LY := LBodyTop;
  if LY + LBoxH - 1 > LBodyBottom then
    LY := LBodyBottom - LBoxH + 1;
  if LY < LBodyTop then
    Exit;
  FBoxX := LX;
  FBoxY := LY;
  FBoxW := LBoxW;
  FBoxH := LBoxH;
  FVis := LVis;
  LContentW := LBoxW - 2;
  if LGutW < 0 then
    LGutW := 0;
  LBaseStyle := StyleFgBg(ATheme.Popup.Text, ATheme.Popup.Background);
  LDimStyle := StyleFgBg(ATheme.Dim, ATheme.Popup.Background);
  LSelStyle := ThemeStyleFocus(ATheme);
  LBorderStyle := StyleFgBg(ATheme.Popup.Border, ATheme.Popup.Background);
  LTitleStyle := StyleFgBg(ATheme.Popup.Title, ATheme.Popup.Background);
  ABuf.FillRect(TRect.Make(LX, LY, LBoxW, LBoxH), ' ', LBaseStyle);
  ABuf.FillH(LX + 1, LY, '─', LBoxW - 2, LBorderStyle);
  ABuf.FillH(LX + 1, LY + LBoxH - 1, '─', LBoxW - 2, LBorderStyle);
  ABuf.SetString(LX, LY, '┌', LBorderStyle);
  ABuf.SetString(LX + LBoxW - 1, LY, '┐', LBorderStyle);
  ABuf.SetString(LX, LY + LBoxH - 1, '└', LBorderStyle);
  ABuf.SetString(LX + LBoxW - 1, LY + LBoxH - 1, '┘', LBorderStyle);
  for LI := 1 to LBoxH - 2 do
  begin
    ABuf.SetString(LX, LY + LI, '│', LBorderStyle);
    ABuf.SetString(LX + LBoxW - 1, LY + LI, '│', LBorderStyle);
  end;
  LTitle := ' completion ';
  if LBoxW >= 18 then
    ABuf.SetString(LX + 2, LY, ClipToWidth(LTitle, LBoxW - 4), LTitleStyle);
  LTop := ModalListTop(ASel, LVis, LN);
  FTop := LTop;
  LScrollX := LX + LBoxW - 2;
  if LN > LVis then
    Dec(LContentW);
  for LI := 0 to LVis - 1 do
  begin
    if LTop + LI >= LN then
      Break;
    LRowY := LY + 1 + LI;
    LLabel := AItems[LTop + LI].Text;
    LDetail := '';
    case AItems[LTop + LI].Kind of
      eckKeyword: LDetail := '关键字';
      eckBuffer: LDetail := '本文件';
      eckSnippet: LDetail := '片段';
    end;
    if LTop + LI = ASel then
    begin
      ABuf.FillRect(TRect.Make(LX + 1, LRowY, LContentW, 1), ' ', LSelStyle);
      LCols := ABuf.SetStringN(LX + 1, LRowY, LLabel, LContentW, LSelStyle);
      if (LDetail <> '') and (LCols + 3 <= LContentW) then
        ABuf.SetStringN(LX + 1 + LCols + 2, LRowY, LDetail,
          LContentW - LCols - 2, LSelStyle);
    end
    else
    begin
      LCols := ABuf.SetStringN(LX + 1, LRowY, LLabel, LContentW, LBaseStyle);
      if (LDetail <> '') and (LCols + 3 <= LContentW) then
        ABuf.SetStringN(LX + 1 + LCols + 2, LRowY, LDetail,
          LContentW - LCols - 2, LDimStyle);
    end;
  end;
  if LN > LVis then
  begin
    LThumbOfs := ModalThumbStart(LN, LVis, LVis, LTop);
    LThumbH := ModalThumbSize(LN, LVis, LVis);
    if LThumbH < 1 then
      LThumbH := 1;
    for LI := 0 to LVis - 1 do
      if (LI >= LThumbOfs) and (LI < LThumbOfs + LThumbH) then
        ABuf.SetString(LScrollX, LY + 1 + LI, '█',
          StyleFgBg(ATheme.Popup.ScrollbarThumb, ATheme.Popup.Background))
      else
        ABuf.SetString(LScrollX, LY + 1 + LI, '│',
          StyleFgBg(ATheme.Popup.Scrollbar, ATheme.Popup.Background));
  end;
  { 弹层覆盖的行：行缓存必须失效（探针格已被弹层像素顶掉；显式失效让下一帧
    一定重绘底层行，弹层移走/关闭不留残影）。 }
  if AInvalidate <> nil then
    for LI := LY to LY + LBoxH - 1 do
      AInvalidate(LI);
end;

function TEditorCompletionView.Contains(AX, AY: Integer): Boolean;
begin
  Result := (FBoxW > 0) and (AX >= FBoxX) and (AX < FBoxX + FBoxW) and
    (AY >= FBoxY) and (AY < FBoxY + FBoxH);
end;

function TEditorCompletionView.RowAt(AY: Integer): Integer;
begin
  Result := AY - (FBoxY + 1);
  if (Result < 0) or (Result >= FVis) then
    Result := -1;
end;

function TEditorCompletionView.BoxX: Integer;
begin
  Result := FBoxX;
end;

function TEditorCompletionView.BoxY: Integer;
begin
  Result := FBoxY;
end;

function TEditorCompletionView.BoxWidth: Integer;
begin
  Result := FBoxW;
end;

function TEditorCompletionView.BoxHeight: Integer;
begin
  Result := FBoxH;
end;

function TEditorCompletionView.Visible: Integer;
begin
  Result := FVis;
end;

function TEditorCompletionView.Top: Integer;
begin
  Result := FTop;
end;

end.
