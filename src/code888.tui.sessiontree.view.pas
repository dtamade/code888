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
  code888.tui.theme,
  code888.tui.sessiontree;

const
  { 左栏几何（SESSION-TREE.md §2：左 32 列，内宽 x=1-31）。 }
  kTreeColInnerL = 1;
  kTreeColInnerR = 31;
  kTreeTitleX = 6;
  kTreeSummaryX = 6;

{ 单行写：宽截断 + 整行底色（调用方给 TStyle 已含底，宽不足补空格保底块不断）。 }
procedure TreePutRow(ABuf: TBuffer; AX, AY, AInnerR: Integer;
  const S: string; const AStyle: TStyle);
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

procedure TreeGuideRow(ABuf: TBuffer; AX, AY: Integer; const AGuide,
  AText: string; const ATextStyle, AGuideStyle: TStyle);
begin
  ABuf.SetString(AX, AY, AGuide, AGuideStyle);
  TreePutRow(ABuf, AX + 2, AY, kTreeColInnerR, AText, ATextStyle);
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

end.
