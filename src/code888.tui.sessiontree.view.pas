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
  nextpas.core.tui.modifier,
  nextpas.core.tui.style,
  nextpas.core.tui.widget.scrollbar,
  nextpas.core.text.width,
  nextpas.core.text.conv,
  code888.tui.scroll,
  code888.tui.theme,
  code888.tui.sessiontree;

const
  { 左栏几何（列位/行位/chrome 行数/工具栏文案）单源于 code888.tui.sessiontree
    （命中面与渲染同源，杜绝两处几何漂移）；此处只留本单元私有的右界与
    行文字形。 }
  kTreeColInnerR = 31;
  kTreeTitleX = 6;
  kTreeSummaryX = 6;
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
{ 搜索行文：空过滤 = 占位 '搜索会话…'（不假装可输入）；有过滤 =
  '搜索 ' + 过滤串（光标块与 esc 提示由 TreeSearchPaint 分段加，
  未聚焦不画）。 }
function TreeSearchRow(const AFilter: string): string;
{ 搜索行整行绘制（chrome 第 3 行，AX..ARight）：占位 Dim / 标签 Dim +
  过滤串 Soft / 聚焦时光标块 Primary / 右端 esc 提示 Dim。**光标块与
  esc 提示只在聚焦时画**（未聚焦不假装可输入；esc 提示教会键盘用户怎么
  退出，锚 opencode dialog-select 的 focusedTextColor 分态 + esc 提示 +
  codex resume_picker 的搜索串形态）。过滤串按可用宽截断（光标块落在
  可见右缘）。AHot = 指针悬停该行（沿用与其他可点面同一 hover 语汇）。 }
procedure TreeSearchPaint(ABuf: TBuffer; AX, AY, ARight: Integer;
  const AFilter: string; AActive, AHot: Boolean; const ATheme: TTuiTheme);
{ 树线样式（design5 配色：中间会话树线 Dim、末会话树线 Line 更弱；
  光标会话树线 Primary——光标不占底块，工作中会话的 Selection 底由
  状态样式自带，两块底不互抢）。 }
function TreeGuideStyle(ALast, ACursor: Boolean;
  const ATheme: TTuiTheme): TStyle;
{ 工具栏动作样式（design5 y=1：方括号 Dim，与正文 Text 分色）。 }
function TreeActionStyle(const ATheme: TTuiTheme): TStyle;
{ 项目名样式（design5 y=5：短名 Soft，计数 ' ·N' 走 Dim）。 }
function TreeProjectNameStyle(const ATheme: TTuiTheme): TStyle;
{ hover 叠加：指针命中的可点面加下划线（沿用会话区 hover 按钮的
  BOLD|UNDERLINED 语汇，锚 grok「行级 hover 变化才重绘」+ opencode 侧栏
  插件点按态）。只改修饰不加底——工作中会话的 Selection 底是状态语义，
  hover 不与它抢底块。 }
function TreeHotStyle(const AStyle: TStyle): TStyle;
{ 整列渲染（SESSION-TREE.md §2；design5 左 32 列 y=1-18）：
  chrome 4 行（工具栏/空/搜索框/空）+ 内容视口（项目头 1 行 + 会话 3 行）；
  溢出时内容末列画滚动条（轨 │ + 拇指 █，委托 TuiScrollCtrl/core
  IScrollbar，槽位还给内容）；光标会话的树线走 Primary（不占底块，
  工作中会话的 Selection 底由状态样式自带）。空矩形/视口不足只画 chrome。
  AHot = 当前指针命中面（TreeHitTest 产出，thkNone = 无 hover）；
  ASearchActive = 搜索框聚焦（画光标块 + esc 提示；键路见
  SessionTreeSearchKeyOp）。 }
procedure TreeRenderPanel(ABuf: TBuffer; const ATree: TRect;
  const AProjects: TTreeProjectArray; const ASessions: TTreeSessionArray;
  const AFilter: string; ASel, ATop: Integer; const AHot: TTreeHit;
  ASearchActive: Boolean; const ATheme: TTuiTheme);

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
  Result := '搜索 ' + AFilter;
end;

{ 搜索行分段绘制：占位/标签 Dim + 过滤串 Soft + 聚焦时光标块 Primary +
  右端 'esc' 提示 Dim。光标块与 esc 只在聚焦时画（未聚焦不假装可输入）。
  聚焦时右端让 4 格（'esc' 3 + 间距 1）并为光标块留 1 格；过滤串按剩余
  可见宽截断，光标块落在可见右缘。 }
procedure TreeSearchPaint(ABuf: TBuffer; AX, AY, ARight: Integer;
  const AFilter: string; AActive, AHot: Boolean; const ATheme: TTuiTheme);
const
  kSearchEscHint = 'esc';
  kSearchEscCells = 4;   { 'esc' 3 格 + 1 格间距 }
var
  LLabel, LText: string;
  LDimStyle, LTextStyle, LCurStyle: TStyle;
  LAvail, LLabelW, LX: Integer;
begin
  LDimStyle := StyleFgBg(ATheme.Dim, ATheme.Bg);
  LTextStyle := StyleFgBg(ATheme.Soft, ATheme.Bg);
  if AFilter = '' then
  begin
    { 占位（未聚焦）/ 空串（聚焦）：Dim 占位符，光标块落在其后指示可输入 }
    LLabel := '';
    LText := TreeSearchRow('');
  end
  else
  begin
    LLabel := '搜索 ';
    LText := AFilter;
  end;
  if AHot then
  begin
    LDimStyle := TreeHotStyle(LDimStyle);
    LTextStyle := TreeHotStyle(LTextStyle);
  end;
  { 可用宽 = 行宽 -（聚焦时的 esc 提示 4 格 + 光标块 1 格）}
  LAvail := ARight - AX + 1;
  if AActive then
    Dec(LAvail, kSearchEscCells + 1);
  LLabelW := Integer(StringDisplayWidth(LLabel));
  { 标签整块画（定长短串，必放得下），只对过滤串按**显示宽**截断——
    按字节 Copy 会切半个 CJK rune。 }
  Dec(LAvail, LLabelW);
  if LAvail < 1 then
    LAvail := 1;
  if Integer(StringDisplayWidth(LText)) > LAvail then
    LText := TruncateToWidth(LText, LAvail);
  if LLabel <> '' then
    ABuf.SetString(AX, AY, LLabel, LDimStyle);
  if LText <> '' then
    ABuf.SetString(AX + LLabelW, AY, LText, LTextStyle);
  if not AActive then
    Exit;
  LX := AX + LLabelW + Integer(StringDisplayWidth(LText));
  if LX > ARight - kSearchEscCells then
    LX := ARight - kSearchEscCells;
  LCurStyle := StyleFgBg(ATheme.Primary, ATheme.Bg);
  ABuf.SetString(LX, AY, '▏', LCurStyle);
  ABuf.SetString(ARight - Integer(StringDisplayWidth(kSearchEscHint)) + 1,
    AY, kSearchEscHint, LDimStyle);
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

function TreeHotStyle(const AStyle: TStyle): TStyle;
begin
  Result := AStyle.WithModifier([mbBold, mbUnderlined]);
end;

procedure TreeRenderPanel(ABuf: TBuffer; const ATree: TRect;
  const AProjects: TTreeProjectArray; const ASessions: TTreeSessionArray;
  const AFilter: string; ASel, ATop: Integer; const AHot: TTreeHit;
  ASearchActive: Boolean; const ATheme: TTuiTheme);
var
  LX, LY, LCol, LInnerR, LVisH, LTotal, LRow, LSub, LProj, LSess: Integer;
  LNameW: Integer;
  LScroll, LLast: Boolean;
  LKind: TTreeRowKind;
  LText, LGuide, LArrow: string;
  LStyle, LGuideStyle, LDotStyle, LNewStyle: TStyle;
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
  { 整列先铺底：单 buffer 绘制没有「重画即覆盖」的隐式保证——过滤收窄 /
    内容变少时，未被画到的行会留着上一帧的残留（实测：过滤到 0 条后
    旧会话行仍挂在屏上）。面板边框由 panels 段在其后画，铺底不与之抢。 }
  ABuf.FillRect(ATree, ' ', StyleFgBg(ATheme.Dim, ATheme.Bg));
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
  LNewStyle := StyleFgBg(ATheme.Primary, ATheme.Bg);
  if (AHot.Kind = thkNew) then
    LNewStyle := TreeHotStyle(LNewStyle);
  PutAt(LInnerR - LX - 3, 0, '[', TreeActionStyle(ATheme));
  PutAt(LInnerR - LX - 2, 0, '+', LNewStyle);
  PutAt(LInnerR - LX - 1, 0, ']', TreeActionStyle(ATheme));
  { 搜索行：占位/标签/过滤串/光标块/esc 提示分段分样式（聚焦态见
    TreeSearchPaint）}
  TreeSearchPaint(ABuf, LX + kTreeBodyX, LY + kTreeSearchRowY, LInnerR,
    AFilter, ASearchActive, AHot.Kind = thkSearch, ATheme);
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
        { 短名 Soft、计数 ' ·N' Dim（design5 y=5）；指针悬停加下划线 }
        LNameW := Integer(StringDisplayWidth(AProjects[LProj].ShortName));
        LStyle := TreeProjectNameStyle(ATheme);
        if (AHot.Kind = thkProject) and (AHot.Project = LProj) then
          LStyle := TreeHotStyle(LStyle);
        TreePutRow(ABuf, LX + kTreeBodyX, LY + kTreeChromeRows + LRow,
          LInnerR, AProjects[LProj].ShortName, LStyle);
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
      { hover：命中该会话块任一行 → 整块文字下划线（三行同属一块，
        悬停哪行都指向同一条会话，锚 grok 行级命中 + opencode hover≡选） }
      if (AHot.Kind = thkSession) and (AHot.Session = LSess) then
        LStyle := TreeHotStyle(LStyle);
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
      { hover 落在拇指段 → 拇指加下划线修饰（可点可拖的 affordance；
        几何仍走 TuiScrollCtrl，视图不重算滑块） }
      if (AHot.Kind = thkScrollTrack) and
        (C.Hit(LRegion, LTrack, AHot.Y - kTreeChromeRows) = shThumb) then
        ABuf.SetString(LTrack.X, LTrack.Y + C.ThumbStart(LRegion,
          LTrack.Height), '█', TreeHotStyle(
          StyleFgBg(ATheme.Primary, ATheme.Bg)));
    end;
  finally
    C.Free;
  end;
end;

end.
