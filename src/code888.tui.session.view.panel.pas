{ 刀 8（S45j）—— 工作台容器 + 切换条 + 右侧四面板 + 补全面板。

  持有什么：**什么都不持**。容器几何来自 `TTuiLayout`，面板数据来自 reducer
    的只读投影。
  不持有什么：slash 菜单（`slash`）、抽屉（`picker`）、状态行（`status`）、
    子视图正文（`subview`）——本单元只画**容器与侧栏**。

  纯度：面板是否放得下（`SidePanelFits`）与标题/未读文案是本单元的自有
    决策；通用几何与截断经 `geom` 原语。
}
unit code888.tui.session.view.panel;

interface

uses
  code888.tui.app,
  code888.tui.app.status,
  code888.tui.complete,
  code888.tui.layout,
  code888.tui.modal,
  code888.tui.port,
  code888.tui.scroll,
  code888.tui.session.export,
  code888.tui.session.state,
  code888.tui.session.view.modal,
  code888.tui.session.view.subview,
  code888.tui.theme,
  code888.version,
  nextpas.core.base,
  nextpas.core.tui.base,
  nextpas.core.tui.buffer,
  nextpas.core.tui.color,
  nextpas.core.tui.style;

{ S46 工作台容器判定纯函数（窄断点或矮高类 → 非工作台；const 布局零拷贝）。 }
function SessionViewWorkbenchActive(const ALayout: TTuiLayout): Boolean;

{ 侧栏面板标题纯函数（原文 + 按宽截断；字节语义与旧内联一致）。 }
function SessionViewPanelTitleText(const ATitle: string; AWidth: Integer): string;

{ 新内容指示纯函数（▼ N new 回底提示；N<=0 回空串，调用方判非空写行）。 }
function SessionViewUnseenText(AUnseen: Integer): string;

{ 工作台顶边纯函数（标题 + 优化态 + 提示 + 补 ─ 至宽-1；与旧内联逐字节一致）。 }
function SessionViewWorkbenchTopText(AWidth: Integer; AOptimizing: Boolean;
  const AHint: string): string;

{ 工作台底边纯函数（╰ + 补 ─ + ╯；与旧内联逐字节一致）。 }
function SessionViewWorkbenchBottomText(AWidth: Integer): string;

{ 切换条标签纯函数（[name]；与旧内联逐字节一致）。 }
function SessionViewTabLabel(const AName: string): string;

procedure SessionViewTabbarRender(ABuf: TBuffer; LRow, LWBX, LWBW, LWBRight: Integer;
  AActive: TTuiSubview; const ATheme: TTuiTheme);

{ 工作台竖边整块（容器内各行左右 '│'；与旧内联循环逐字节一致）。 }
procedure SessionViewWorkbenchSidesRender(ABuf: TBuffer; LWBX, LWBRight,
  LTop, LBottom: Integer; const ATheme: TTuiTheme);

function SessionViewSideLineText(const S, AFallback: string; AWidth: Integer): string;

function SessionViewToolRowText(const ATool: string; AWidth: Integer): string;

function SessionViewSidePanelFits(ARow, ABottom: Integer): Boolean;

function SessionViewSideBudgetNextRow(ATop, ASideH: Integer): Integer;

{ 侧栏 Budget 面板整块（标题 + 占位条；高度不够整块隐藏；与旧内联一致）。 }
procedure SessionViewSideBudgetRender(ABuf: TBuffer; LX, LY, AWidth, AHeight: Integer;
  ABudgetPct: Integer; const ATheme: TTuiTheme);

function SessionViewSideContextRender(ABuf: TBuffer; LX, LRow, ABottom, AWidth: Integer;
  const AModel, ASessionId: string; const ATheme: TTuiTheme): Integer;

function SessionViewSideToolsRender(ABuf: TBuffer; LX, LRow, ABottom, AWidth: Integer;
  const ATools: array of string; const ATheme: TTuiTheme): Integer;

function SessionViewSideSubagentsRender(ABuf: TBuffer; LX, LRow, ABottom, AWidth: Integer;
  const ASubs: array of TSubagentInfo; const ATheme: TTuiTheme;
  ANowSec: Double): Integer;

procedure SessionViewCompletionRender(ABuf: TBuffer;
  const ALayout: TTuiLayout; const ABox: TSessionCompletionBox;
  const ATheme: TTuiTheme);

implementation

function SessionViewWorkbenchActive(const ALayout: TTuiLayout): Boolean;
begin
  Result := (ALayout.Breakpoint <> bpNarrow) and
    (ALayout.HeightClass <> hcShort);
end;

function SessionViewPanelTitleText(const ATitle: string; AWidth: Integer): string;
begin
  Result := ATitle;
  if System.Length(Result) > AWidth then
    Result := System.Copy(Result, 1, AWidth);
end;

function SessionViewUnseenText(AUnseen: Integer): string;
begin
  if AUnseen <= 0 then
    Exit('');
  Result := '▼ ' + IntToStr(AUnseen) + ' new（Ctrl+L 回底）';
end;

function SessionViewWorkbenchTopText(AWidth: Integer; AOptimizing: Boolean;
  const AHint: string): string;
begin
  Result := '╭─ 工作台 · composer';
  if AOptimizing then
    Result := Result + ' ■ 优化中';
  if AHint <> '' then
    Result := Result + ' ⓘ ' + AHint;
  Result := Result + ' ─';
  while System.Length(Result) < AWidth - 1 do
    Result := Result + '─';
end;

function SessionViewWorkbenchBottomText(AWidth: Integer): string;
begin
  Result := '╰';
  while System.Length(Result) < AWidth - 1 do
    Result := Result + '─';
  Result := Result + '╯';
end;

function SessionViewTabLabel(const AName: string): string;
begin
  Result := '[' + AName + ']';
end;

procedure SessionViewTabbarRender(ABuf: TBuffer; LRow, LWBX, LWBW, LWBRight: Integer;
  AActive: TTuiSubview; const ATheme: TTuiTheme);
const
  kTabs: array[TTuiSubview] of string =
    ('composer', 'slash', 'todo', 'plan', 'subagents');
var
  LS: TTuiSubview;
  LX: Integer;
  LText: string;
  LStyle: TStyle;
begin
  ABuf.FillRect(TRect.Make(LWBX, LRow, LWBW, 1), ' ',
    StyleFgBg(ATheme.Text, ATheme.Surface));
  ABuf.SetString(LWBX + 1, LRow, '├─', ThemeStyleBorder(ATheme));
  LX := LWBX + 4;
  for LS := Low(TTuiSubview) to High(TTuiSubview) do
  begin
    LText := SessionViewTabLabel(kTabs[LS]);
    if LS = AActive then
      LStyle := StyleFgBg(ATheme.Primary,
        ColorInterp(ATheme.Surface, ATheme.Primary, 0.2))
    else
      LStyle := StyleFg(ATheme.Soft);
    ABuf.SetString(LX, LRow, LText, LStyle);
    LX := LX + System.Length(LText) + 1;
    if LX > LWBRight - 10 then
      Break;
  end;
end;

procedure SessionViewWorkbenchSidesRender(ABuf: TBuffer; LWBX, LWBRight,
  LTop, LBottom: Integer; const ATheme: TTuiTheme);
var
  LI: Integer;
  LStyle: TStyle;
begin
  LStyle := ThemeStyleBorder(ATheme);
  for LI := LTop to LBottom do
  begin
    ABuf.SetString(LWBX, LI, '│', LStyle);
    ABuf.SetString(LWBRight, LI, '│', LStyle);
  end;
end;

function SessionViewSideLineText(const S, AFallback: string; AWidth: Integer): string;
begin
  Result := S;
  if Result = '' then
    Result := AFallback;
  if System.Length(Result) > AWidth then
    Result := System.Copy(Result, 1, AWidth);
end;

function SessionViewToolRowText(const ATool: string; AWidth: Integer): string;
begin
  Result := '▸ ' + ATool;
  if System.Length(Result) > AWidth then
    Result := System.Copy(Result, 1, AWidth);
end;

function SessionViewSidePanelFits(ARow, ABottom: Integer): Boolean;
begin
  Result := ABottom - ARow >= CODE888_TUI_PANEL_MIN_H;
end;

function SessionViewSideBudgetNextRow(ATop, ASideH: Integer): Integer;
begin
  if ASideH >= CODE888_TUI_PANEL_MIN_H + 1 then
    Result := ATop + 2
  else if ASideH >= CODE888_TUI_PANEL_MIN_H then
    Result := ATop + 1
  else
    Result := ATop;
end;

procedure SessionViewSideBudgetRender(ABuf: TBuffer; LX, LY, AWidth, AHeight: Integer;
  ABudgetPct: Integer; const ATheme: TTuiTheme);
begin
  if AHeight < CODE888_TUI_PANEL_MIN_H then
    Exit;
  ABuf.SetString(LX, LY, SessionViewPanelTitleText(' Budget ', AWidth),
    ThemeStyleFocus(ATheme));
  if AHeight >= CODE888_TUI_PANEL_MIN_H + 1 then
    ABuf.SetString(LX, LY + 1, TuiBudgetBar(ABudgetPct, AWidth),
      ThemeStyleDim(ATheme));
end;

function SessionViewSideContextRender(ABuf: TBuffer; LX, LRow, ABottom, AWidth: Integer;
  const AModel, ASessionId: string; const ATheme: TTuiTheme): Integer;
begin
  Result := LRow;
  if not SessionViewSidePanelFits(Result, ABottom) then
    Exit;
  ABuf.SetString(LX, Result,
    SessionViewPanelTitleText(' Context ', AWidth),
    ThemeStyleFocus(ATheme));
  Inc(Result);
  ABuf.SetString(LX, Result,
    SessionViewSideLineText(AModel, 'model —', AWidth),
    ThemeStyleText(ATheme));
  Inc(Result);
  ABuf.SetString(LX, Result,
    SessionViewSideLineText(ASessionId, 'session —', AWidth),
    ThemeStyleDim(ATheme));
  Inc(Result);
end;

function SessionViewSideToolsRender(ABuf: TBuffer; LX, LRow, ABottom, AWidth: Integer;
  const ATools: array of string; const ATheme: TTuiTheme): Integer;
var
  LI: Integer;
begin
  Result := LRow;
  if not SessionViewSidePanelFits(Result, ABottom) then
    Exit;
  ABuf.SetString(LX, Result,
    SessionViewPanelTitleText(' Tools ', AWidth),
    ThemeStyleFocus(ATheme));
  Inc(Result);
  if System.Length(ATools) = 0 then
    ABuf.SetString(LX, Result,
      SessionViewSideLineText('', '▸ —', AWidth),
      ThemeStyleDim(ATheme))
  else
    for LI := 0 to System.Length(ATools) - 1 do
    begin
      if Result >= ABottom then
        Break;
      ABuf.SetString(LX, Result,
        SessionViewToolRowText(ATools[LI], AWidth),
        ThemeStyleText(ATheme));
      Inc(Result);
    end;
end;

function SessionViewSideSubagentsRender(ABuf: TBuffer; LX, LRow, ABottom, AWidth: Integer;
  const ASubs: array of TSubagentInfo; const ATheme: TTuiTheme;
  ANowSec: Double): Integer;
var
  LI: Integer;
begin
  Result := LRow;
  if System.Length(ASubs) = 0 then
    Exit;
  if not SessionViewSidePanelFits(Result, ABottom) then
    Exit;
  ABuf.SetString(LX, Result,
    SessionViewPanelTitleText(' Subagents ', AWidth),
    ThemeStyleFocus(ATheme));
  Inc(Result);
  for LI := 0 to System.Length(ASubs) - 1 do
  begin
    if Result >= ABottom then
      Break;
    SessionViewSubagentRowRender(ABuf, LX, Result, AWidth, ASubs[LI],
      ATheme, ANowSec);
    Inc(Result);
  end;
end;

procedure SessionViewCompletionRender(ABuf: TBuffer;
  const ALayout: TTuiLayout; const ABox: TSessionCompletionBox;
  const ATheme: TTuiTheme);
const
  kMaxRows = CODE888_TUI_PICKER_COMPLETE_MAX;
var
  LRow, LI, LN, LShow, LTop: Integer;
  LG: TModalGeom;
begin
  if not ABox.Open then
    Exit;
  LN := System.Length(ABox.Entries);
  { 外壳走 modal：标题/[x] + 候选 + 动作；无滚动（BoxH 上限 kMaxRows 恒容纳）。 }
  LG := ModalGeom(ALayout.Scrollback.X, ALayout.Scrollback.Width,
    ALayout.Scrollback.Bottom, ALayout.Scrollback.Y, 64, kMaxRows - 6, LN);
  ModalRenderBox(ABuf, LG, ' completion ', ATheme);
  LRow := LG.Y + 3;
  LShow := LN;
  if LShow > LG.ViewH then
    LShow := LG.ViewH;
  { t13f：首项由选中项反推（原来硬编码 0，↓ 移出可视区后高亮跟着消失）。
    Visible 传的就是上面那个 LShow——渲染循环吃多少，ensure 就吃多少。 }
  LTop := ModalListTop(ABox.Sel, LShow, LN);
  for LI := LTop to LTop + LShow - 1 do
  begin
    SessionViewModalPopupRow(ABuf, LG.X + 1, LRow,
      ' ' + TuiCompletionRowText(ABox.Entries[LI]), LG.ContentW,
      LI = ABox.Sel, LI <> ABox.Sel, ATheme);
    Inc(LRow);
  end;
  ModalRenderTrack(ABuf, LG, LN, LTop, ATheme);
  ModalRenderFooter(ABuf, LG, ' Tab=补全  Esc=关闭 ', True, ATheme);
end;

end.
