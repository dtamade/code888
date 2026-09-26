{ SESSION-TREE.md §2/§5 左栏 32 列渲染：工具栏/搜索/项目行/会话三行/折叠项目。
  几何对 design5 左栏（y=1/3/5-18，内宽 x=1-31）；样式走 theme builder
  单源（禁止手配 StyleFgBg）；宽截断走 core.text.width；只绘字不布局。
  布局/滚动/焦点沿用 LAYOUT.md（本单元无焦点循环）。 }
unit code888.tui.sessiontree.view;

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.base,
  nextpas.core.tui.base,
  nextpas.core.tui.buffer,
  nextpas.core.tui.style,
  nextpas.core.text.width,
  nextpas.core.text.conv,
  code888.tui.scroll,
  code888.tui.theme,
  code888.tui.sessiontree;

const
  { 左栏几何（SESSION-TREE.md §2：左 32 列，内宽 x=1-31）。 }
  kTreeColInnerL = 1;
  kTreeColInnerR = 31;
  kTreeTitleX = 6;
  kTreeSummaryX = 6;
  { 整列行位（ATree.X=0 时即 design5 的 x）：树线 2、状态点/项目名 4、
    标题与摘要文本 6；chrome 4 行 = 工具栏 + 空行 + 搜索框 + 空行
    （design5 y=1..4），内容首行 = y=5。 }
  kTreeGuideX = 2;
  kTreeBodyX = 4;
  kTreeTextX = 6;
  kTreeChromeRows = 4;
  kTreeSearchRowY = 2;
  { 工具栏标签（design5 y=1 左段 'Agents'）；右段 '[+]' 由渲染分样式落位。 }
  kTreeToolbarLabel = 'Agents';
  { 树线字形：中间会话挂线、末会话收尾、摘要行竖线、末会话摘要无竖线。 }
  kTreeGuideMid = '├─';
  kTreeGuideLast = '└─';
  kTreeGuideLine = '│   ';
  kTreeGuideBlank = '    ';

{ 单行写：宽截断 + 整行底色（调用方给 TStyle 已含底，宽不足补空格保底块不断）。 }
procedure TreePutRow(ABuf: TBuffer; AX, AY, AInnerR: Integer;
  const S: string; const AStyle: TStyle);
{ 行绘制单源：引导符号起于 AX，文本起于 ATextX（宽截断 + 底色到 AInnerR）。
  摘要行文本与标题同列（design5 x=6），故引导 4 格；标题行引导 2 格。 }
procedure TreeLineRow(ABuf: TBuffer; AX, AY, ATextX, AInnerR: Integer;
  const AGuide, AText: string; const ATextStyle, AGuideStyle: TStyle);
{ 引导线行：AX..AX+1 两格符号 + X 起文本（AX+2 到顶按 2 格退回 AX）。
  文本 Style；引导符号走 ThemeStyleLine（树 guide 属弱线 §5）；选中时符号
  随行底（设计 y=6-8 符号带 Selection 底，底由调用方 Style 携带）。 }
procedure TreeGuideRow(ABuf: TBuffer; AX, AY: Integer; const AGuide,
  AText: string; const ATextStyle, AGuideStyle: TStyle);
{ 标题行文：状态点 + 空格 + Title32（宽 26 格；符号起笔 AX；选中全文 Selection）。 }
function TreeTitleRow(AState: TTreeSessionState; const ATitle: string): string;
{ 项目分割行文：箭头 + 空格 + Body（箭头 Primary BOLD/Dim 由调用方分绘）。 }
function TreeProjectRow(ACollapsed: Boolean;
  const ABody: string): string;
{ 状态点字形：工作/失败 ●，其余 ○（失败 Err 色由调用方 Style 区分）。 }
function TreeDot(AState: TTreeSessionState): string;
{ 标题行样式：工作/失败 Selection 底 Text；空闲 Text；未加载 Dim（无底）。 }
function TreeTitleStyle(AState: TTreeSessionState;
  const ATheme: TTuiTheme): TStyle;
{ 摘要行样式：工作 Selection 底 Dim；其余 Dim（无底）。 }
function TreeSummaryStyle(AState: TTreeSessionState;
  const ATheme: TTuiTheme): TStyle;
{ 状态点样式：工作 Ok BOLD；失败 Err BOLD；空闲 Dim；未加载 Border。 }
function TreeDotStyle(AState: TTreeSessionState;
  const ATheme: TTuiTheme): TStyle;
{ 项目箭头样式：展开 Primary BOLD；折叠 Dim。 }
function TreeArrowStyle(ACollapsed: Boolean;
  const ATheme: TTuiTheme): TStyle;
{ 搜索行文：空过滤 = '搜索会话…'；有过滤 = '搜索 ' + 过滤串 + '▏'（光标块）。 }
function TreeSearchRow(const AFilter: string): string;
{ 树线样式（design5 配色：中间会话树线 Dim、末会话树线 Line 更弱；
  光标会话树线 Primary——光标不占底块，工作中会话的 Selection 底由
  状态样式自带，两块底不互抢）。 }
function TreeGuideStyle(ALast, ACursor: Boolean;
  const ATheme: TTuiTheme): TStyle;
{ 工具栏动作样式（design5 y=1：方括号 Dim，与正文 Text 分色）。 }
function TreeActionStyle(const ATheme: TTuiTheme): TStyle;
{ 项目名样式（design5 y=5：短名 Soft，计数 ' ·N' 走 Dim）。 }
function TreeProjectNameStyle(const ATheme: TTuiTheme): TStyle;
{ 整列渲染（SESSION-TREE.md §2；design5 左 32 列 y=1-18）：
  chrome 4 行（工具栏/空/搜索框/空）+ 内容视口（项目头 1 行 + 会话 3 行）；
  溢出时内容末列画滚动条（轨 │ + 拇指 █，委托 TuiScrollCtrl/core
  IScrollbar，槽位还给内容）；光标会话的树线走 Primary（不占底块，
  工作中会话的 Selection 底由状态样式自带）。空矩形/视口不足只画 chrome。 }
procedure TreeRenderPanel(ABuf: TBuffer; const ATree: TRect;
  const AProjects: TTreeProjectArray; const ASessions: TTreeSessionArray;
  const AFilter: string; ASel, ATop: Integer; const ATheme: TTuiTheme);

implementation

procedure TreePutRow(ABuf: TBuffer; AX, AY, AInnerR: Integer;
  const S: string; const AStyle: TStyle);
var
  T: string;
  W, I: Integer;
begin
  T := S;
  W := Integer(StringDisplayWidth(T));
  if W > AInnerR - AX + 1 then
    T := TruncateToWidth(T, AInnerR - AX + 1);
  if T <> '' then
    ABuf.SetString(AX, AY, T, AStyle);
  W := Integer(StringDisplayWidth(T));
  for I := AX + W to AInnerR do
    ABuf.SetString(I, AY, ' ', AStyle);
end;

procedure TreeLineRow(ABuf: TBuffer; AX, AY, ATextX, AInnerR: Integer;
  const AGuide, AText: string; const ATextStyle, AGuideStyle: TStyle);
begin
  if AGuide <> '' then
    ABuf.SetString(AX, AY, AGuide, AGuideStyle);
  TreePutRow(ABuf, ATextX, AY, AInnerR, AText, ATextStyle);
end;

procedure TreeGuideRow(ABuf: TBuffer; AX, AY: Integer; const AGuide,
  AText: string; const ATextStyle, AGuideStyle: TStyle);
begin
  TreeLineRow(ABuf, AX, AY, AX + 2, kTreeColInnerR, AGuide, AText,
    ATextStyle, AGuideStyle);
end;

function TreeTitleRow(AState: TTreeSessionState; const ATitle: string): string;
begin
  Result := TreeDot(AState) + ' ' + ATitle;
end;

function TreeProjectRow(ACollapsed: Boolean;
  const ABody: string): string;
begin
  if ACollapsed then
    Result := '▶ ' + ABody
  else
    Result := '▼ ' + ABody;
end;

function TreeDot(AState: TTreeSessionState): string;
begin
  case AState of
    tssWorking, tssFailed: Exit('●');
  else
    Exit('○');
  end;
end;

function TreeTitleStyle(AState: TTreeSessionState;
  const ATheme: TTuiTheme): TStyle;
begin
  case AState of
    tssWorking, tssFailed: Exit(ThemeStyleSelection(ATheme));
    tssIdle: Exit(StyleFgBg(ATheme.Text, ATheme.Bg));
  else
    Exit(StyleFgBg(ATheme.Dim, ATheme.Bg));
  end;
end;

function TreeSummaryStyle(AState: TTreeSessionState;
  const ATheme: TTuiTheme): TStyle;
begin
  if (AState = tssWorking) or (AState = tssFailed) then
    Result := StyleFgBg(ATheme.Dim, ATheme.Selection)
  else
    Result := StyleFgBg(ATheme.Dim, ATheme.Bg);
end;

function TreeDotStyle(AState: TTreeSessionState;
  const ATheme: TTuiTheme): TStyle;
begin
  case AState of
    tssWorking: Exit(StyleFgBg(ATheme.Ok, ATheme.Bg).Patch(StyleBold));
    tssFailed: Exit(StyleFgBg(ATheme.Err, ATheme.Bg).Patch(StyleBold));
    tssIdle: Exit(StyleFgBg(ATheme.Dim, ATheme.Bg));
  else
    Exit(StyleFgBg(ATheme.Border, ATheme.Bg));
  end;
end;

function TreeArrowStyle(ACollapsed: Boolean;
  const ATheme: TTuiTheme): TStyle;
begin
  if ACollapsed then
    Exit(StyleFgBg(ATheme.Dim, ATheme.Bg));
  Result := StyleFgBg(ATheme.Primary, ATheme.Bg).Patch(StyleBold);
end;

function TreeSearchRow(const AFilter: string): string;
begin
  if AFilter = '' then
    Exit('搜索会话…');
  Result := '搜索 ' + AFilter + '▏';
end;

function TreeGuideStyle(ALast, ACursor: Boolean;
  const ATheme: TTuiTheme): TStyle;
begin
  if ACursor then
    Exit(StyleFgBg(ATheme.Primary, ATheme.Bg));
  if ALast then
    Exit(StyleFgBg(ATheme.Line, ATheme.Bg));
  Exit(StyleFgBg(ATheme.Dim, ATheme.Bg));
end;

function TreeActionStyle(const ATheme: TTuiTheme): TStyle;
begin
  Result := StyleFgBg(ATheme.Dim, ATheme.Bg);
end;

function TreeProjectNameStyle(const ATheme: TTuiTheme): TStyle;
begin
  Result := StyleFgBg(ATheme.Soft, ATheme.Bg);
end;

procedure TreeRenderPanel(ABuf: TBuffer; const ATree: TRect;
  const AProjects: TTreeProjectArray; const ASessions: TTreeSessionArray;
  const AFilter: string; ASel, ATop: Integer; const ATheme: TTuiTheme);
var
  LX, LY, LCol, LInnerR, LVisH, LTotal, LRow, LSub, LProj, LSess: Integer;
  LNameW: Integer;
  LScroll, LLast: Boolean;
  LKind: TTreeRowKind;
  LText, LGuide, LArrow: string;
  LStyle, LGuideStyle, LDotStyle: TStyle;
  LRegion: TuiScrollRegion;
  LTrack: TRect;
  C: TuiScrollCtrl;

  procedure PutAt(ACol, ARow: Integer; const AText: string;
    const AStyle: TStyle);
  begin
    ABuf.SetString(LX + ACol, LY + ARow, AText, AStyle);
  end;

begin
  if (ATree.Width < 8) or (ATree.Height = 0) then
    Exit;
  LX := Integer(ATree.X);
  LY := Integer(ATree.Y);
  LInnerR := LX + Integer(ATree.Width) - 1;
  LVisH := Integer(ATree.Height) - kTreeChromeRows;
  LTotal := TreeRowsTotal(AProjects, ASessions);
  LScroll := (LVisH >= 1) and (LTotal > LVisH);
  if LScroll then
    Dec(LInnerR);   { 末列让给滚动条槽（不可滚时槽位还给内容） }
  { chrome：工具栏 y=0（'Agents' Text + 右对齐 '[+]'：括号 Dim / 加号
    Primary，末列留 1 列右边距，design5 y=1）；搜索框 y=2（无图标纯文案，
    列位对齐项目名列 x=4） }
  TreePutRow(ABuf, LX + kTreeGuideX, LY, LInnerR, kTreeToolbarLabel,
    ThemeStyleText(ATheme));
  PutAt(LInnerR - LX - 3, 0, '[', TreeActionStyle(ATheme));
  PutAt(LInnerR - LX - 2, 0, '+', StyleFgBg(ATheme.Primary, ATheme.Bg));
  PutAt(LInnerR - LX - 1, 0, ']', TreeActionStyle(ATheme));
  TreePutRow(ABuf, LX + kTreeBodyX, LY + kTreeSearchRowY, LInnerR,
    TreeSearchRow(AFilter), ThemeStyleDim(ATheme));
  if LVisH < 1 then
    Exit;
  C := TuiScrollCtrl.Create;
  try
    for LRow := 0 to LVisH - 1 do
    begin
      LKind := TreeRowAt(AProjects, ASessions, ATop + LRow, LProj, LSess,
        LSub);
      if (LProj < 0) or (LProj > System.High(AProjects)) then
        Continue;
      if LKind = trkProject then
      begin
        LArrow := '▼';
        if AProjects[LProj].Collapsed then
          LArrow := '▶';
        { 短名 Soft、计数 ' ·N' Dim（design5 y=5） }
        LNameW := Integer(StringDisplayWidth(AProjects[LProj].ShortName));
        TreePutRow(ABuf, LX + kTreeBodyX, LY + kTreeChromeRows + LRow,
          LInnerR, AProjects[LProj].ShortName, TreeProjectNameStyle(ATheme));
        ABuf.SetString(LX + kTreeBodyX + LNameW, LY + kTreeChromeRows + LRow,
          ' ·' + IntToStr(AProjects[LProj].Count), ThemeStyleDim(ATheme));
        PutAt(kTreeGuideX, kTreeChromeRows + LRow, LArrow,
          TreeArrowStyle(AProjects[LProj].Collapsed, ATheme));
        PutAt(kTreeGuideX + 1, kTreeChromeRows + LRow, ' ',
          ThemeStyleText(ATheme));
        for LCol := LX + kTreeColInnerL to LX + kTreeGuideX - 1 do
          ABuf.SetString(LCol, LY + kTreeChromeRows + LRow, ' ',
            ThemeStyleText(ATheme));
        continue;
      end;
      if (LSess < 0) or (LSess > System.High(ASessions)) then
        Continue;
      LLast := TreeProjectIndex(ASessions, AProjects[LProj].Key,
        TreeProjectPos(ASessions, LSess) + 1) < 0;
      LStyle := TreeTitleStyle(ASessions[LSess].State, ATheme);
      if LSub <> 0 then
        LStyle := TreeSummaryStyle(ASessions[LSess].State, ATheme);
      LGuideStyle := TreeGuideStyle(LLast, ASel = LSess, ATheme)
        .WithBg(LStyle.Bg);
      if LSub = 0 then
      begin
        LGuide := kTreeGuideMid;
        if LLast then
          LGuide := kTreeGuideLast;
        LText := ASessions[LSess].Title;
      end
      else
      begin
        LGuide := kTreeGuideLine;
        if LLast then
          LGuide := kTreeGuideBlank;
        if LSub = 1 then
          LText := ASessions[LSess].Summary1
        else
          LText := ASessions[LSess].Summary2;
      end;
      TreeLineRow(ABuf, LX + kTreeGuideX, LY + kTreeChromeRows + LRow,
        LX + kTreeTextX, LInnerR, LGuide, LText, LStyle, LGuideStyle);
      { 内宽最左列补底（工作中 Selection 块从 x=1 起不断） }
      for LCol := LX + kTreeColInnerL to LX + kTreeGuideX - 1 do
        ABuf.SetString(LCol, LY + kTreeChromeRows + LRow, ' ', LStyle);
      if LSub = 0 then
      begin
        { 状态点：工作 Ok BOLD / 失败 Err BOLD / 空闲 Dim / 未加载 Border；
          底随行样式（工作中铺 Selection） }
        LDotStyle := TreeDotStyle(ASessions[LSess].State, ATheme)
          .WithBg(LStyle.Bg);
        PutAt(kTreeBodyX, kTreeChromeRows + LRow,
          TreeDot(ASessions[LSess].State), LDotStyle);
        PutAt(kTreeBodyX + 1, kTreeChromeRows + LRow, ' ', LStyle);
      end;
    end;
    if LScroll then
    begin
      LRegion.Total := LTotal;
      LRegion.Visible := LVisH;
      LRegion.Offset := ATop;
      LTrack := TRect.Make(LInnerR, LY + kTreeChromeRows, 1, LVisH);
      C.Render(ABuf, LTrack, LRegion, ATheme);
    end;
  finally
    C.Free;
  end;
end;

end.
