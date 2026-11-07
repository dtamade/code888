unit code888.tui.session.view.lspinfo;

{**
 * T6.3 L3 — hover / signatureHelp 浮层纯绘制面（view 家族叶，零 IO、零状态）。
 *
 * 单源复用（不造第二套 chrome）：
 *   · 外框/标题/滚动轨 = `code888.tui.modal`（ModalGeom/ModalRenderBox/
 *     ModalRenderTrack/ModalListTop）；
 *   · 行写/截断/选中底 = `session.view.modal.SessionViewModalPopupRow`
 *     （与命令面板/帮助/问题面板同一行写口径）；
 *   · 内容与归一 = `editor.lsp.hover` 的值类型（解析/帽子/裁剪已在那层完成，
 *     本单元**不再切行、不再归一**，只做定位与上色）。
 *
 * 定位（hover 与 signature 语义不同，不做「同一个弹层」的强行统一）：
 *   · hover：跟随**光标附近**（锚点 = 光标的屏幕坐标），优先放在锚点**上方**
 *     （不遮住正在读的代码行），上方放不下才下移；水平以锚点左对齐并向左
 *     钳制在视口内。
 *   · signature：贴**光标下方**（参数提示通常伴随 `(`/`,`，下方不挡签名行），
 *     下方放不下才上移。
 *   两者都用 `LspInfoPlace` 纯函数求矩形，绘制函数只消费它——几何可独立门测。
 *
 * 不持有：显示/隐藏、锚点、滚动偏移全在页控；本单元每帧按传入快照重画。
 * 不画：markdown 富文本（内容已在解析层剥成纯文本）、语法高亮（诊断/hover
 * 同色 Popup.Text，避免与正文高亮抢注意力）。
 *}

{$mode objfpc}{$H+}

interface

uses
  code888.tui.editor.lsp.hover,
  code888.tui.layout,
  code888.tui.modal,
  code888.tui.theme,
  nextpas.core.base,
  nextpas.core.tui.base,
  nextpas.core.tui.buffer;

const
  { 浮层 chrome：顶框 + 标题 + 上分隔 = 3 行，末行画底框；不画页脚/动作行
    （hover/signature 无 Enter 动作，避免误导读成"可确认"）。 }
  kLspInfoChromeRows = 4;         { 3 行上 chrome + 1 行底框 }
  { 内容区在框内的首行偏移（ModalRenderBox 顶框/标题/上分隔之后）。 }
  kLspInfoContentTop = 3;
  { hover 内容宽上限（终端列）：超宽会盖住整屏，实际再由可用区钳制。 }
  kLspInfoMaxWidth = 72;
  { signature 最多显示几个签名（其余记 `(+N)`）；多签列表在浮层里靠 ↑↓
    翻页属接线刀，本层只画当前窗。 }
  kLspInfoMaxSignatures = 3;

type
  { 摆放方向（纯决策结果，供页控/门测断言）。 }
  TLspInfoPlacement = (lipAbove, lipBelow);

  { 浮层矩形（含 chrome）；W/H 已钳制在可用区内。 }
  TLspInfoRect = record
    X, Y, W, H: Integer;
    Placement: TLspInfoPlacement;
    Placed: Boolean;             { False = 可用区装不下/无内容，不画 }
  end;

{ 纯几何：hover 浮层位置。AAnchorX/AAnchorY = 光标的**屏幕**坐标；
  AContentW/AContentH = 内容区尺寸（不含 chrome）；AArea = 可用区（编辑面）。
  规则：宽 = min(AContentW, kLspInfoMaxWidth, AArea.Width)，高 = AContentH +
  chrome；优先上方（AAnchorY - H >= AArea.Y），否则下方；两侧都放不下时
  取空间大的一侧并钳制（宁可压内容也不越出可用区）。 }
function LspInfoPlaceHover(const AArea: TRect; AAnchorX, AAnchorY,
  AContentW, AContentH: Integer): TLspInfoRect;

{ 纯几何：signature 浮层位置。优先下方，否则上移。 }
function LspInfoPlaceSignature(const AArea: TRect; AAnchorX, AAnchorY,
  AContentW, AContentH: Integer): TLspInfoRect;

{ 画 hover 浮层。AHover 必须已 `EditorLspHoverVisible`（空内容调用即 no-op
  返回空矩形）。ATitle 一般给符号名或 `hover`。 }
function SessionViewLspHoverRender(ABuf: TBuffer; const AArea: TRect;
  AAnchorX, AAnchorY: Integer; const AHover: TEditorLspHover;
  const ATitle: string; const ATheme: TTuiTheme): TLspInfoRect;

{ 画 signature 浮层。AHelp 必须已 `EditorLspSignatureVisible`。 }
function SessionViewLspSignatureRender(ABuf: TBuffer; const AArea: TRect;
  AAnchorX, AAnchorY: Integer; const AHelp: TEditorLspSignatureHelp;
  const ATheme: TTuiTheme): TLspInfoRect;

{ 内容区宽（显示列）：按最长行估宽 + 左右内边距 2，再按上限/可用区钳制。
  纯函数，供页控预算/门测算术断言。 }
function LspInfoContentWidth(const ALines: TStringArray;
  AAreaWidth: Integer): Integer;

implementation

uses
  code888.tui.session.view.modal,
  nextpas.core.text.width,
  nextpas.core.tui.style;

{ 宽：内容宽 + 2（左右内边距）；钳制到 kLspInfoMaxWidth 与可用区。 }
function ClampWidth(AContentW, AAreaWidth: Integer): Integer;
begin
  Result := AContentW;
  if Result > kLspInfoMaxWidth then
    Result := kLspInfoMaxWidth;
  if Result > AAreaWidth - 2 then
    Result := AAreaWidth - 2;
  if Result < 8 then
    Result := 8;                         { 再窄也留 8 列可读 }
  if Result > AAreaWidth then
    Result := AAreaWidth;                { 可用区本身更窄则从它 }
end;

{ 标题所需最小框宽：`ModalRenderBox` 的 TitleMax = BoxW-7，且 `[x]` 占 4 列。
  不预留会把标题截成 `sign`（真实可用性缺陷，门测 `title has n/N` 钉住）。
  返回 Width >= 目标标题显示宽 + 7 的框宽，再按可用区钳制。 }
function WidthForTitle(const ATitle: string; AAreaWidth: Integer): Integer;
begin
  Result := Integer(StringDisplayWidth(ATitle)) + 7;
  if Result < 8 then
    Result := 8;
  if Result > kLspInfoMaxWidth then
    Result := kLspInfoMaxWidth;
  if Result > AAreaWidth then
    Result := AAreaWidth;
end;

{ 框宽 = max(内容需要, 标题需要)，再按上限/可用区钳制。
  两者都不截断；可用区太窄时先牺牲内容宽（标题最多被截到可用区宽度）。 }
function FitWidth(AContentW: Integer; const ATitle: string;
  AAreaWidth: Integer): Integer;
var
  LTitleW: Integer;
begin
  Result := ClampWidth(AContentW + 2, AAreaWidth);
  LTitleW := WidthForTitle(ATitle, AAreaWidth);
  if Result < LTitleW then
    Result := LTitleW;
  if Result > AAreaWidth then
    Result := AAreaWidth;
end;

{ 水平：锚点左对齐，向右越界则左移，向左越界则贴左边。 }
function ClampX(AAnchorX, AWidth: Integer; const AArea: TRect): Integer;
begin
  Result := AAnchorX;
  if Result + AWidth > AArea.X + AArea.Width then
    Result := AArea.X + AArea.Width - AWidth;
  if Result < AArea.X then
    Result := AArea.X;
end;

function PlaceCommon(const AArea: TRect; AAnchorX, AAnchorY,
  AContentW, AContentH: Integer; APreferAbove: Boolean): TLspInfoRect;
var
  LW, LH, LX: Integer;
  LAboveY, LBelowY: Integer;
  LSpaceAbove, LSpaceBelow: Integer;
begin
  Result := Default(TLspInfoRect);
  Result.Placed := False;
  Result.Placement := lipBelow;
  if (AArea.Width <= 0) or (AArea.Height <= 0) or (AContentH <= 0) then
    Exit;

  LW := ClampWidth(AContentW + 2, AArea.Width);
  LH := AContentH + kLspInfoChromeRows;
  if LH > AArea.Height then
  begin
    { 内容比可用区还高：裁内容行，保证 chrome 可画。 }
    LH := AArea.Height;
  end;
  if (LH <= kLspInfoChromeRows) or (LW <= 0) then
    Exit;

  LX := ClampX(AAnchorX, LW, AArea);

  LAboveY := AAnchorY - LH;              { 弹层底贴锚点上方 }
  LBelowY := AAnchorY + 1;               { 弹层顶贴锚点下一行 }

  LSpaceAbove := AAnchorY - AArea.Y;
  LSpaceBelow := (AArea.Y + AArea.Height) - (AAnchorY + 1);

  if APreferAbove then
  begin
    if LAboveY >= AArea.Y then
    begin
      Result.Placement := lipAbove;
      Result.Y := LAboveY;
    end
    else if LBelowY + LH <= AArea.Y + AArea.Height then
    begin
      Result.Placement := lipBelow;
      Result.Y := LBelowY;
    end
    else
    begin
      { 两侧都放不下：取空间大的一侧并钳制进可用区。 }
      if LSpaceAbove >= LSpaceBelow then
      begin
        Result.Placement := lipAbove;
        Result.Y := AArea.Y;
      end
      else
      begin
        Result.Placement := lipBelow;
        Result.Y := AArea.Y + AArea.Height - LH;
      end;
    end;
  end
  else
  begin
    if LBelowY + LH <= AArea.Y + AArea.Height then
    begin
      Result.Placement := lipBelow;
      Result.Y := LBelowY;
    end
    else if LAboveY >= AArea.Y then
    begin
      Result.Placement := lipAbove;
      Result.Y := LAboveY;
    end
    else
    begin
      if LSpaceBelow >= LSpaceAbove then
      begin
        Result.Placement := lipBelow;
        Result.Y := AArea.Y + AArea.Height - LH;
      end
      else
      begin
        Result.Placement := lipAbove;
        Result.Y := AArea.Y;
      end;
    end;
  end;

  { 最终钳制（防御：任何分支都不越出可用区）。 }
  if Result.Y < AArea.Y then
    Result.Y := AArea.Y;
  if Result.Y + LH > AArea.Y + AArea.Height then
    Result.Y := AArea.Y + AArea.Height - LH;

  Result.X := LX;
  Result.W := LW;
  Result.H := LH;
  Result.Placed := True;
end;

function LspInfoPlaceHover(const AArea: TRect; AAnchorX, AAnchorY,
  AContentW, AContentH: Integer): TLspInfoRect;
begin
  Result := PlaceCommon(AArea, AAnchorX, AAnchorY, AContentW, AContentH, True);
end;

function LspInfoPlaceSignature(const AArea: TRect; AAnchorX, AAnchorY,
  AContentW, AContentH: Integer): TLspInfoRect;
begin
  Result := PlaceCommon(AArea, AAnchorX, AAnchorY, AContentW, AContentH, False);
end;

function LspInfoContentWidth(const ALines: TStringArray;
  AAreaWidth: Integer): Integer;
var
  LI, LW, LMax: Integer;
begin
  LMax := 0;
  for LI := 0 to System.High(ALines) do
  begin
    LW := Integer(StringDisplayWidth(ALines[LI]));
    if LW > LMax then
      LMax := LW;
  end;
  if LMax <= 0 then
    LMax := 1;
  Result := ClampWidth(LMax + 2, AAreaWidth);
end;

{ 内容区左上角（chrome 之后的第一个可写行）。 }
function ContentOrigin(const R: TLspInfoRect): Integer;
begin
  Result := R.Y + kLspInfoContentTop;
end;

{ 直接构造 TModalGeom 字段（**不调 ModalGeom**：那是"居中/底锚大面板"的
  几何单源，会把 X 居中、高按 kModalChromeH=6 重算、最窄 20 列——都不适用
  于跟随光标的轻量浮层）。ModalRenderBox 只消费 X/Y/BoxW/ViewH，
  这里如实给出，内容区 = 框内 X+1..X+BoxW-2。 }
function GeomOf(const R: TLspInfoRect; AContentN: Integer): TModalGeom;
begin
  FillChar(Result, SizeOf(Result), 0);
  Result.X := R.X;
  Result.Y := R.Y;
  Result.BoxW := R.W;
  Result.BoxH := R.H;
  Result.ViewH := AContentN;
  Result.ContentW := R.W - 2;
  if Result.ContentW < 0 then
    Result.ContentW := 0;
  Result.NeedScroll := False;
end;

{ hover 绘制：单段纯文本，超行按视口窗从顶开始（hover 无选中，不需要
  ModalListTop 的跟随选中语义）。 }
function SessionViewLspHoverRender(ABuf: TBuffer; const AArea: TRect;
  AAnchorX, AAnchorY: Integer; const AHover: TEditorLspHover;
  const ATitle: string; const ATheme: TTuiTheme): TLspInfoRect;
var
  LContentW, LContentH, LI, LRow, LViewH: Integer;
  LG: TModalGeom;
  LTitle: string;
begin
  Result := Default(TLspInfoRect);
  Result.Placed := False;
  if (not EditorLspHoverVisible(AHover)) or (AArea.Width < 8) or
    (AArea.Height < kLspInfoChromeRows + 1) then
    Exit;
  LTitle := 'hover';
  if ATitle <> '' then
    LTitle := ATitle;
  if AHover.Truncated then
    LTitle := LTitle + ' (截断)';
  LContentW := FitWidth(LspInfoContentWidth(AHover.Lines, AArea.Width),
    LTitle, AArea.Width);
  LContentH := AHover.LineCount;
  { 可用高不够时裁到能放下的行（多出的由 Truncated 语义承载，不静默：
    解析层已按 40 行帽置位，这里只按视口再裁）。 }
  if LContentH > AArea.Height - kLspInfoChromeRows then
    LContentH := AArea.Height - kLspInfoChromeRows;
  if LContentH < 1 then
    Exit;

  Result := LspInfoPlaceHover(AArea, AAnchorX, AAnchorY, LContentW, LContentH);
  if not Result.Placed then
    Exit;

  LG := GeomOf(Result, LContentH);
  ModalRenderBox(ABuf, LG, LTitle, ATheme);
  LViewH := LContentH;
  if (LViewH > 0) and (LG.ContentW > 0) then
    ABuf.FillRect(TRect.Make(LG.X + 1, ContentOrigin(Result), LG.ContentW,
      LViewH), ' ', StyleBg(ATheme.Popup.Background));
  LRow := ContentOrigin(Result);
  for LI := 0 to LViewH - 1 do
  begin
    if LI > System.High(AHover.Lines) then
      Break;
    SessionViewModalPopupRow(ABuf, LG.X + 1, LRow, AHover.Lines[LI],
      LG.ContentW, False, False, ATheme);
    Inc(LRow);
  end;
  Result.X := LG.X;
  Result.Y := LG.Y;
  Result.W := LG.BoxW;
  Result.H := LG.BoxH;
end;

{ signature 绘制：多签时每签一行 label（当前签高亮），下一行为参数列表
  （当前参数高亮）；超窗记 `(+N)`。 }
function SessionViewLspSignatureRender(ABuf: TBuffer; const AArea: TRect;
  AAnchorX, AAnchorY: Integer; const AHelp: TEditorLspSignatureHelp;
  const ATheme: TTuiTheme): TLspInfoRect;
var
  LContentW, LContentH, LNeed, LI, LSig, LRow, LViewH, LShown, LHidden: Integer;
  LG: TModalGeom;
  LTitle: string;
  LText: string;
  LSelected: Boolean;
begin
  Result := Default(TLspInfoRect);
  Result.Placed := False;
  if (not EditorLspSignatureVisible(AHelp)) or (AArea.Width < 8) or
    (AArea.Height < kLspInfoChromeRows + 1) then
    Exit;

  { 内容高：当前签名 label + 参数行（有参数时）+ 其余签名 label。
    这里取最坏情况估算宽度用当前签名的字符宽；精确宽由逐行测量补足。 }
  LShown := AHelp.Count;
  if LShown > kLspInfoMaxSignatures then
    LShown := kLspInfoMaxSignatures;
  LNeed := LShown;
  if AHelp.ActiveParameter >= 0 then
    Inc(LNeed);                          { 参数行 }
  if AHelp.Count > LShown then
    Inc(LNeed);                          { (+N) 行 }
  LContentH := LNeed;
  if LContentH > AArea.Height - kLspInfoChromeRows then
    LContentH := AArea.Height - kLspInfoChromeRows;
  if LContentH < 1 then
    Exit;

  LTitle := 'signature';
  if AHelp.Count > 1 then
    LTitle := LTitle + ' ' + IntToStr(AHelp.ActiveSignature + 1) + '/' +
      IntToStr(AHelp.Count);

  LContentW := 1;
  for LI := 0 to AHelp.Count - 1 do
    if Integer(StringDisplayWidth(AHelp.Signatures[LI].LabelText)) + 2 > LContentW then
      LContentW := Integer(StringDisplayWidth(AHelp.Signatures[LI].LabelText)) + 2;
  LContentW := FitWidth(LContentW, LTitle, AArea.Width);

  Result := LspInfoPlaceSignature(AArea, AAnchorX, AAnchorY, LContentW, LContentH);
  if not Result.Placed then
    Exit;

  LG := GeomOf(Result, LContentH);
  ModalRenderBox(ABuf, LG, LTitle, ATheme);
  LViewH := LContentH;
  if (LViewH > 0) and (LG.ContentW > 0) then
    ABuf.FillRect(TRect.Make(LG.X + 1, ContentOrigin(Result), LG.ContentW,
      LViewH), ' ', StyleBg(ATheme.Popup.Background));

  LRow := ContentOrigin(Result);
  LShown := 0;
  for LI := 0 to AHelp.Count - 1 do
  begin
    if LShown >= LViewH then
      Break;
    if LShown >= kLspInfoMaxSignatures then
      Break;
    LSig := LI;
    LSelected := LSig = AHelp.ActiveSignature;
    SessionViewModalPopupRow(ABuf, LG.X + 1, LRow,
      AHelp.Signatures[LSig].LabelText, LG.ContentW, LSelected, False, ATheme);
    Inc(LRow);
    Inc(LShown);
    { 参数行只跟在当前签名后（不重复列出所有签名的参数）。 }
    if (LSig = AHelp.ActiveSignature) and (AHelp.ActiveParameter >= 0) and
      (LShown < LViewH) then
    begin
      LText := '';
      if AHelp.ActiveParameter <
        System.Length(AHelp.Signatures[LSig].Parameters) then
        LText := AHelp.Signatures[LSig].Parameters[AHelp.ActiveParameter].LabelText;
      if LText <> '' then
        LText := '> ' + LText;
      if LText <> '' then
      begin
        SessionViewModalPopupRow(ABuf, LG.X + 1, LRow, LText, LG.ContentW,
          False, False, ATheme);
        Inc(LRow);
        Inc(LShown);
      end;
    end;
  end;
  { 剩余签名提示（不静默丢）：有空间才画。 }
  LHidden := AHelp.Count - LShown;
  if (LHidden > 0) and (LShown < LViewH) then
    SessionViewModalPopupRow(ABuf, LG.X + 1, LRow,
      '(+' + IntToStr(LHidden) + ')', LG.ContentW, False, True, ATheme);
  ModalRenderTrack(ABuf, LG, AHelp.Count, 0, ATheme);
  Result.X := LG.X;
  Result.Y := LG.Y;
  Result.W := LG.BoxW;
  Result.H := LG.BoxH;
end;

end.
