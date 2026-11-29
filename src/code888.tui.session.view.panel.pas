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
  code888.shared.textfit,   { 按显示列裁剪（CJK 安全） }
  code888.runtime.breakpoint,
  code888.tui.app,
  code888.tui.app.status,
  code888.tui.complete,
  code888.tui.filepane,
  code888.tui.layout,
  code888.tui.modal,
  code888.tui.port,
  code888.tui.scroll,
  code888.tui.session.export,
  code888.tui.session.state,
  code888.tui.session.view.anim,
  code888.tui.session.view.geom,
  code888.tui.session.view.modal,
  code888.tui.session.view.subview,
  code888.tui.theme,
  code888.version,
  nextpas.core.base,
  nextpas.core.text,
  nextpas.core.text.ascii,
  nextpas.core.tui.base,
  nextpas.core.tui.buffer,
  nextpas.core.tui.color,
  nextpas.core.tui.modifier,
  nextpas.core.tui.style,
  nextpas.core.tui.widget.file_tree;

{ S46 工作台容器判定纯函数（窄断点或矮高类 → 非工作台；const 布局零拷贝）。 }
function SessionViewWorkbenchActive(const ALayout: TTuiLayout): Boolean;

{ 侧栏面板标题纯函数（原文 + 按宽截断；字节语义与旧内联一致）。 }
function SessionViewPanelTitleText(const ATitle: string; AWidth: Integer): string;

{ 新内容指示纯函数（▼ N new 回底提示；N<=0 回空串，调用方判非空写行）。 }
function SessionViewUnseenText(AUnseen: Integer): string;

{ 工作台顶边纯函数（标题 + 优化态 + 提示 + 补 ─ 至宽-1；与旧内联逐字节一致）。 }
function SessionViewWorkbenchTopText(AWidth: Integer; AOptimizing: Boolean;
  const AHint: string): string;

{ 工作台底边纯函数（╰ + 补 ─（按字节预算一次填充）+ ╯；与旧内联逐字节一致）。 }
function SessionViewWorkbenchBottomText(AWidth: Integer): string;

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

{ P3-panel row5：断点面板行文纯函数（'id on|off' + 按宽截断；
  与 runtime.breakpoint.BreakpointListNote 同形逐行版：空表调用方
  以 'no breakpoints' 占位行，行数语义见 Render；cap 灰显走样式门，
  行文不变（灰的是样式不是字）。 }
function SessionViewBreakpointRowText(const AId: string; AEnabled: Boolean;
  AWidth: Integer): string;

{ P3-panel row5：断点面板整块（标题 ' Breakpoints ' + 行/占位；
  高度不够整块隐藏（与 Tools 面板同门）；ABreakpointCapped=True 即
  全块 Dim 灰显（cap=False），行文不变；空表恒显标题 + 'no breakpoints'
  占位（与 Tools 空态 '▸ —' 同形，面板恒显）。 }
function SessionViewSideBreakpointsRender(ABuf: TBuffer; LX, LRow, ABottom,
  AWidth: Integer; const ARows: array of TBreakpointPanelRow;
  ABreakpointCapped: Boolean; const ATheme: TTuiTheme): Integer;

{ FM-A 右栏页签头纯面（默认 tabFiles；活动 Text BOLD + 非活动 Dim；
  计数进头：变更 N / 待办 d/t；Context 页沿用既有标题语义）。
  右栏只读展示，不承载对话语义，不改变消息流（RIGHT-TABS §1）。 }
function SessionViewSideTabHeader(ATab: TSideTab; AFileN, AChangeN,
  ATodoDone, ATodoTotal, AWidth: Integer): string;

{ FM-A 右栏 Context 页（既有四面板原样承载：Budget → Context → Tools →
  Breakpoints → Subagents；与旧内联四段逐分支一致；默认 tab 之外的保底面）。 }
function SessionViewSideContextPage(ABuf: TBuffer; LX, LY, ABottom, AWidth: Integer;
  ABudgetPct: Integer; const AModel, ASessionId: string;
  const ATools: array of string; const ASubs: array of TSubagentInfo;
  const ABpRows: array of TBreakpointPanelRow; ABpCapped: Boolean;
  const ATheme: TTuiTheme; ANowSec: Double): Integer;

{ FM-A 右栏文件页（只读文件树行经 core IFileTree.RenderStateful：
  行几何/折叠 glyph（[+]/[-]）/选中底/滚动裁剪归 core，
  code888 只做模型装配（FilePaneFileTreeState：目录尾 '/' + 当前 ' ●'
  + 空名 ' ?' 整形）；零条目时空/失败占位行；
  数据源经桥 ListDir 只读）。 }
function SessionViewSideFilesPage(ABuf: TBuffer; LX, LY, ABottom, AWidth: Integer;
  var AState: TFileTreeState; const ATheme: TTuiTheme;
  AHasError: Boolean = False): Integer;

{ FM-A 右栏变更页（只读变更行：`M/A/D + 加减计数`，语义色字母；
  空组占位行；失败与空区分（AFailed 走失败占位并清旧行）；
  数据源经桥内 DiffQuery 只读）。 }
function SessionViewSideChangesPage(ABuf: TBuffer; LX, LRow, ABottom, AWidth: Integer;
  const ASummary: TChangeGroupSummary; const ATheme: TTuiTheme;
  AFailed: Boolean = False): Integer;

{ FM-A 右栏待办页（只读待办行：进行中 `●` + 题 Text BOLD，待办 `○` + 题 Text，
  已完成 `✓` + 题 Dim；数据源走 Todo 面）。 }
function SessionViewSideTodosPage(ABuf: TBuffer; LX, LRow, ABottom, AWidth: Integer;
  const ATodos: TTodoItemArray; const ATheme: TTuiTheme): Integer;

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
  { 截断口径单源（L3）：显示列收敛，中文不断半（字节 Copy 已迁走）。 }
  Result := ClipToWidth(ATitle, AWidth);
end;

function SessionViewUnseenText(AUnseen: Integer): string;
begin
  { 文案单源 = anim `TuiUnseenText`（锚行/静态提示同词；禁第二套）。 }
  Result := TuiUnseenText(AUnseen, True);
end;

function SessionViewWorkbenchTopText(AWidth: Integer; AOptimizing: Boolean;
  const AHint: string): string;
var
  LFill: Integer;
begin
  Result := '╭─ 工作台 · composer';
  if AOptimizing then
    Result := Result + ' ■ 优化中';
  if AHint <> '' then
    Result := Result + ' ⓘ ' + AHint;
  Result := Result + ' ';
  { R-B27：按【显示列】补满到 AWidth-1（末列留给右上角 `╮`）。旧实现按
    字节预算 `─`（3 字节/枚），120 列只画出 ~52 列，边线半截。 }
  LFill := AWidth - 1 - Integer(StringDisplayWidth(Result));
  if LFill < 0 then
  begin
    Result := ClipToWidth(Result, AWidth - 1);
    Exit;
  end;
  Result := Result + nextpas.core.text.ascii.RepeatString('─', LFill);
end;

function SessionViewWorkbenchBottomText(AWidth: Integer): string;
var
  LFill: Integer;
begin
  { R-B27：底边必须正好 AWidth 显示列（`╰` + AWidth-2 枚 `─` + `╯`）。 }
  LFill := AWidth - 2;
  if LFill < 1 then
  begin
    Result := '╰';
    Exit;
  end;
  Result := '╰' + nextpas.core.text.ascii.RepeatString('─', LFill) + '╯';
end;

procedure SessionViewTabbarRender(ABuf: TBuffer; LRow, LWBX, LWBW, LWBRight: Integer;
  AActive: TTuiSubview; const ATheme: TTuiTheme);
const
  kTabs: array[TTuiSubview] of string =
    ('composer', 'slash', 'todo', 'plan', 'subagents');
var
  LS: TTuiSubview;
  LX, LNameLen: Integer;
  LStyle: TStyle;
begin
  ABuf.FillRect(TRect.Make(LWBX, LRow, LWBW, 1), ' ',
    StyleFgBg(ATheme.Text, ATheme.Surface));
  { R-B27：分隔线左右接在边框列上（├── ... ┤），不再内缩一列留缺口。 }
  ABuf.SetString(LWBX, LRow, '├──', ThemeStyleBorder(ATheme));
  LX := LWBX + 4;
  for LS := Low(TTuiSubview) to High(TTuiSubview) do
  begin
    { 标签三段直写（`[` + 名 + `]`）：与拼串逐字节一致，稳态零分配。 }
    if LS = AActive then
      LStyle := StyleFgBg(ATheme.Primary,
        ColorInterp(ATheme.Surface, ATheme.Primary, 0.2))
    else
      LStyle := StyleFg(ATheme.Soft);
    LNameLen := System.Length(kTabs[LS]);
    ABuf.SetString(LX, LRow, '[', LStyle);
    ABuf.SetString(LX + 1, LRow, kTabs[LS], LStyle);
    ABuf.SetString(LX + 1 + LNameLen, LRow, ']', LStyle);
    LX := LX + LNameLen + 3;
    if LX > LWBRight - 10 then
      Break;
  end;
  ABuf.SetString(LWBRight, LRow, '┤', ThemeStyleBorder(ATheme));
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
  { 审查批次1 medium（2026-11-28）：**按显示列裁剪，不按字节**。
    旧实现用 System.Length（字节）与 Copy（字节）⇒ CJK 会被切在多字节字符
    中间，向 buffer 写非法 UTF-8 尾字节（乱码/replacement），且 CJK 行显示列
    与预算不一致（提前截短）。统一走 TuiEllipsize（按显示列 + 字素边界）。 }
  Result := TuiEllipsize(Result, AWidth);
end;

function SessionViewToolRowText(const ATool: string; AWidth: Integer): string;
begin
  Result := TuiEllipsize('▸ ' + ATool, AWidth);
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

function SessionViewSideTabHeader(ATab: TSideTab; AFileN, AChangeN,
  ATodoDone, ATodoTotal, AWidth: Integer): string;
begin
  Result := SideTabHeader(ATab, AFileN, AChangeN, ATodoDone, ATodoTotal, AWidth);
end;

function SessionViewSideContextPage(ABuf: TBuffer; LX, LY, ABottom, AWidth: Integer;
  ABudgetPct: Integer; const AModel, ASessionId: string;
  const ATools: array of string; const ASubs: array of TSubagentInfo;
  const ABpRows: array of TBreakpointPanelRow; ABpCapped: Boolean;
  const ATheme: TTuiTheme; ANowSec: Double): Integer;
var
  LRow: Integer;
  LH: Integer;
begin
  LH := ABottom - LY;
  if LH < 0 then
    LH := 0;
  SessionViewSideBudgetRender(ABuf, LX, LY, AWidth, LH, ABudgetPct, ATheme);
  LRow := SessionViewSideBudgetNextRow(LY, LH);
  LRow := SessionViewSideContextRender(ABuf, LX, LRow, ABottom, AWidth,
    AModel, ASessionId, ATheme);
  LRow := SessionViewSideToolsRender(ABuf, LX, LRow, ABottom, AWidth,
    ATools, ATheme);
  { P3-panel row5：Tools 与 Subagents 之间（面板栈位固定；高度不够整块
    隐藏由 BreakpointsRender 内部门控，与 Tools 同门）。 }
  LRow := SessionViewSideBreakpointsRender(ABuf, LX, LRow, ABottom, AWidth,
    ABpRows, ABpCapped, ATheme);
  Result := SessionViewSideSubagentsRender(ABuf, LX, LRow, ABottom, AWidth,
    ASubs, ATheme, ANowSec);
end;

{ P3-panel row5：断点面板实现（行文/占位/灰显三件；判据见接口注）。
  P2-57 显示词单源（经 runtime.breakpoint.BreakpointEnabledStateText，
  与 ListNote 同词，不手写 on|off 分支）。 }
function SessionViewBreakpointRowText(const AId: string; AEnabled: Boolean;
  AWidth: Integer): string;
begin
  Result := AId + ' ' + BreakpointEnabledStateText(AEnabled);
  Result := TuiEllipsize(Result, AWidth);
end;

function SessionViewSideBreakpointsRender(ABuf: TBuffer; LX, LRow, ABottom,
  AWidth: Integer; const ARows: array of TBreakpointPanelRow;
  ABreakpointCapped: Boolean; const ATheme: TTuiTheme): Integer;
var
  LI: Integer;
  LStyle: TStyle;
begin
  Result := LRow;
  if not SessionViewSidePanelFits(Result, ABottom) then
    Exit;
  if ABreakpointCapped then
    LStyle := ThemeStyleDim(ATheme)
  else
    LStyle := ThemeStyleFocus(ATheme);
  ABuf.SetString(LX, Result,
    SessionViewPanelTitleText(' Breakpoints ', AWidth), LStyle);
  Inc(Result);
  if System.Length(ARows) = 0 then
  begin
    if Result < ABottom then
      ABuf.SetString(LX, Result,
        SessionViewSideLineText('', BreakpointEmptyNoteText, AWidth),
        ThemeStyleDim(ATheme));
    Inc(Result);
    Exit;
  end;
  for LI := 0 to System.Length(ARows) - 1 do
  begin
    if Result >= ABottom then
      Break;
    if ABreakpointCapped then
      ABuf.SetString(LX, Result,
        SessionViewBreakpointRowText(ARows[LI].Id, ARows[LI].Enabled, AWidth),
        ThemeStyleDim(ATheme))
    else
      ABuf.SetString(LX, Result,
        SessionViewBreakpointRowText(ARows[LI].Id, ARows[LI].Enabled, AWidth),
        ThemeStyleText(ATheme));
    Inc(Result);
  end;
end;

function SessionViewSideFilesPage(ABuf: TBuffer; LX, LY, ABottom, AWidth: Integer;
  var AState: TFileTreeState; const ATheme: TTuiTheme;
  AHasError: Boolean = False): Integer;
var
  LWidget: IFileTree;
  LAvail, LDone: Integer;
begin
  Result := LY;
  if System.Length(AState.Nodes) = 0 then
  begin
    if SessionViewSidePanelFits(Result, ABottom) then
    begin
      if AHasError then
        ABuf.SetString(LX, Result,
          SessionViewSideLineText('', FileErrorPlaceholder, AWidth),
          ThemeStyleDim(ATheme))
      else
        ABuf.SetString(LX, Result,
          SessionViewSideLineText('', FileEmptyPlaceholder, AWidth),
          ThemeStyleDim(ATheme));
      Inc(Result);
    end;
    Exit;
  end;
  { 行渲染经 core（未选中 Dim，还原旧手动面观感；选中 Text 反色 + ' ●'
    文本标记，双通道可读，见 FM-K）。 }
  LWidget := TFileTree.New.WithStyle(ThemeStyleDim(ATheme)).WithDirStyle(
    ThemeStyleDim(ATheme)).WithFileStyle(ThemeStyleDim(ATheme)
    ).WithSelectedStyle(ThemeStyleText(ATheme).WithModifier([mbReversed]));
  LWidget.RenderStateful(TRect.Make(LX, LY, AWidth, ABottom - LY), ABuf, AState);
  LAvail := ABottom - LY;
  if LAvail < 0 then
    LAvail := 0;
  LDone := System.Length(AState.Nodes);
  if LDone > LAvail then
    LDone := LAvail;
  Result := LY + LDone;
end;

function SessionViewSideChangesPage(ABuf: TBuffer; LX, LRow, ABottom, AWidth: Integer;
  const ASummary: TChangeGroupSummary; const ATheme: TTuiTheme;
  AFailed: Boolean = False): Integer;
var
  LI: Integer;
  LC: string;
begin
  Result := LRow;
  { FM-H 失败与空区分：查询失败（桥缺失/假阴/抛错）走失败占位并清旧行，
    不再复用“空目录”文案，避免失败与无变更同形误导。 }
  if AFailed then
  begin
    if SessionViewSidePanelFits(Result, ABottom) then
    begin
      ABuf.SetString(LX, Result,
        SessionViewSideLineText('', FileErrorPlaceholder, AWidth),
        ThemeStyleErr(ATheme));
      Inc(Result);
    end;
    Exit;
  end;
  if System.Length(ASummary.Lines) = 0 then
  begin
    if SessionViewSidePanelFits(Result, ABottom) then
    begin
      ABuf.SetString(LX, Result,
        SessionViewSideLineText('', FileEmptyPlaceholder, AWidth),
        ThemeStyleDim(ATheme));
      Inc(Result);
    end;
    Exit;
  end;
  for LI := 0 to System.Length(ASummary.Lines) - 1 do
  begin
    if Result >= ABottom then
      Break;
    LC := ASummary.Lines[LI];
    if (LC <> '') and (LC[1] = 'A') then
      ABuf.SetString(LX, Result,
        SessionViewSideLineText(LC, '—', AWidth), ThemeStyleOk(ATheme))
    else if (LC <> '') and (LC[1] = 'D') then
      ABuf.SetString(LX, Result,
        SessionViewSideLineText(LC, '—', AWidth), ThemeStyleErr(ATheme))
    else
      ABuf.SetString(LX, Result,
        SessionViewSideLineText(LC, '—', AWidth), ThemeStyleWarn(ATheme));
    Inc(Result);
  end;
end;

function SessionViewSideTodosPage(ABuf: TBuffer; LX, LRow, ABottom, AWidth: Integer;
  const ATodos: TTodoItemArray; const ATheme: TTuiTheme): Integer;
var
  LI: Integer;
  LText: string;
begin
  Result := LRow;
  if System.Length(ATodos) = 0 then
  begin
    if SessionViewSidePanelFits(Result, ABottom) then
    begin
      ABuf.SetString(LX, Result,
        SessionViewSideLineText('', FileEmptyPlaceholder, AWidth),
        ThemeStyleDim(ATheme));
      Inc(Result);
    end;
    Exit;
  end;
  for LI := 0 to System.Length(ATodos) - 1 do
  begin
    if Result >= ABottom then
      Break;
    if ATodos[LI].Status = 'in_progress' then
    begin
      LText := '● ' + ATodos[LI].Content;
      ABuf.SetString(LX, Result,
        SessionViewSideLineText(LText, '—', AWidth), ThemeStyleText(ATheme));
    end
    else if ATodos[LI].Status = 'completed' then
    begin
      LText := '✓ ' + ATodos[LI].Content;
      ABuf.SetString(LX, Result,
        SessionViewSideLineText(LText, '—', AWidth), ThemeStyleDim(ATheme));
    end
    else
    begin
      LText := '○ ' + ATodos[LI].Content;
      ABuf.SetString(LX, Result,
        SessionViewSideLineText(LText, '—', AWidth), ThemeStyleSoft(ATheme));
    end;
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
