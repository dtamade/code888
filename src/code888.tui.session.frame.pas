{ 刀 10（S45m）第二刀 —— 帧渲染面：主列视口 / 右栏面板栈 / 提示行 /
  工作台容器 / 输入区 / B3a 确认盒六个段渲染器。

  归属：从 `TuiSession` 下沉的**帧段绘制面**。五个是 private（无外部调用者），
  搬走不留转发；`RenderConfirmBox` 在 public 面上，只搬方法体、留一行转发，
  public 声明逐字节不动。

  持有什么：**什么都不持**——六个段渲染器都是「取事实 → 调纯面 → 画」三步，
  没有自己的持久态。
  不持有什么：**帧装配决策**。哪一段先画、浮层谁盖谁、六个 `Frame*Cb` 怎么
  回调，全部留在 `TuiSession`——那正是组合根该有的。`Render` 的方法体只是一
  次 `SessionViewFrameRender` 调用，`FrameOverlaysCb` 的方法体是五个控制器
  的优先级链，搬它们要么只得到一层转发、要么让段渲染器反向依赖五个控制器。
  **装配留根、段绘制下沉**，正是 §9.2 三仓对照里 codex `chatwidget.rs` 注释
  写的那句「不要往里加独立方法，保持其只做编排」。

  纯度：每段的判据与几何单源都在 `code888.tui.session.view.*`（视口整块
    `ViewportRender`、右栏四面板 `Side*Render`、提示文本 `HintText`、工作台
    三段 `Workbench*`、确认盒 `Confirm*`）与 `code888.tui.session.composer`
    （输入区）；本单元只调，不复制。

  借用面分两类，逐字段注在 `TFrameParams` 上：
    · **按地址借**——`PState`（reducer 状态每条消息回写）、`PTree`（响应树
      `SetSnapshot` 每帧整体重投影）、`PNav`（环状态每帧重算），以及
      `PFollow` / `PUnseen` / `PHoverState` 三个**出参**：
      `SessionViewViewportRender` 的这三个形参是 `var`，按值借会把回写丢掉
      （刀 3 已踩过一次同型坑）。
    · **按值借**——主题、模型、渲染器、视口矩形、确认盒、时钟、编辑器接口、
      选区、链接 span、子视图控制器实例：都是只读事实。
  形状照 grok-build `AppRenderParams<'a>`（`agent_view/render.rs:38-57`），
  将来帧面加一条事实只改这一个记录，不动六个方法签名。

  三仓对照见方案文档 §9.2：codex 的 `app.rs` 靠「根只做编排、段渲染搬出去」
  从 2600 降到 905；grok-build 把段渲染拆成 36 个子 `impl` 模块、根只留
  `AgentView::draw`。本单元就是这两条的直接落地。
}
unit code888.tui.session.frame;

interface

uses
  code888.protocol.types,
  code888.tui.app,
  code888.tui.app.status,
  code888.tui.layout,
  code888.tui.modal,
  code888.tui.render,
  code888.tui.scrollback.model,
  code888.tui.scrollback.types,
  code888.tui.selection,
  code888.tui.session.composer,
  code888.tui.session.escarm,
  code888.tui.session.state,
  code888.tui.session.subviews,
  code888.tui.session.view.coord,
  code888.tui.session.view.confirm,
  code888.tui.session.view.frame,
  code888.tui.session.confirm.prompt,
  code888.tui.session.confirm.types,
  code888.tui.session.view.geom,
  code888.tui.session.view.panel,
  code888.tui.session.view.anim,
  code888.tui.session.view.slash,
  code888.tui.theme,
  code888.tui.tree,
  nextpas.core.base,
  nextpas.core.text.width,
  nextpas.core.tui.base,
  nextpas.core.tui.buffer,
  { `TStyle` / `StyleFgBg` 显式引：本仓不少单元是从 `code888.tui.theme`
    白拿这两个符号的（它在 theme 的 interface uses 里），但本单元不白拿
    ——把依赖写在明面上，换 theme 改接口时这里第一个炸、而不是整条链
    某个远处单元报 `Identifier not found`。 }
  nextpas.core.tui.style,
  nextpas.core.tui.widget.input_editor;

type
  { 借用面的本地别名（类型跟着消费者走，刀 9 定的规矩）。 }
  TSessionLayout = code888.tui.layout.TTuiLayout;
  TSessionModel = code888.tui.scrollback.model.TScrollbackModel;
  TSessionRenderer = code888.tui.render.TScrollbackRenderer;
  TSessionConfirmBox = code888.tui.session.state.TSessionConfirmBox;
  TSessionHover = code888.tui.session.state.TSessionHover;
  TSessionUnseen = code888.tui.session.state.TSessionUnseen;
  TSessionViewport = code888.tui.session.state.TSessionViewport;
  TSessionFollowAnchor = code888.tui.session.state.TSessionFollowAnchor;
  TSessionClock = code888.tui.session.state.TSessionClock;
  TSessionNavRing = code888.tui.session.state.TSessionNavRing;
  TSessionResponseTree = code888.tui.tree.TResponseTree;
  TTextSelection = code888.tui.selection.TTextSelection;
  PTSessionResponseTree = ^TSessionResponseTree;
  PTSessionNavRing = ^TSessionNavRing;
  PTSessionHover = ^TSessionHover;
  PTSessionUnseen = ^TSessionUnseen;
  PTSessionFollowAnchor = ^TSessionFollowAnchor;
  PTuiState = ^TTuiState;

type
  { 帧段的借用面。一个记录装下「段渲染器可能读到的一切会话事实」——
    照 grok-build `AppRenderParams` 的形状，加一条事实只改这里，
    不动六个方法签名。 }
  TFrameParams = record
    { ── 按地址借（每帧被回写 / 出参，按值拷会丢） ── }
    PState: PTuiState;            { reducer 状态：每条消息回写 }
    PTree: PTSessionResponseTree; { 响应树：SetSnapshot 每帧整体重投影 }
    PNav: PTSessionNavRing;       { 环状态：UpdateNavRing 每帧重算 }
    PFollow: PTSessionFollowAnchor; { 跟随锚点：视口渲染的 var 出参 }
    PUnseen: PTSessionUnseen;     { 未读计数：视口渲染的 var 出参 }
    PHoverState: PTSessionHover;  { hover 态：视口渲染 var 出参（归指针控制器） }
    { ── 按值借（只读事实） ── }
    FModel: TSessionModel;
    FRenderer: TSessionRenderer;
    FTheme: code888.tui.theme.TTuiTheme;
    FViewport: TSessionViewport;
    FConfirm: TSessionConfirmBox; { 确认盒载荷：只读（写面在 session.state） }
    FClock: TSessionClock;        { 面板活数秒：同源时钟，零拷贝 }
    FEditor: IInputEditor;        { 输入区渲染的编辑器接口（借用，不拥有） }
    FSubviewCtl: TSubviewCtl;     { 工作台启用判定 + S20 切换条绘制 }
    FSel: TTextSelection;
    FLinkSpans: TTuiLinkOverlay;
    FImagePixels: Boolean;        { 刀 23：kitty f=100 → 图片块像素直传 }
    { t13w：arm 有效 + 槽非空（按值带；会话每帧按时钟现算，渲染只读）。 }
    FEscArmed: Boolean;
    FEscHasStash: Boolean;
  end;

type
  TFrameCtl = class
  public
    { 主列视口：刻度格 → 消息树投影 → 滚动区。与旧内联逐字节一致。 }
    procedure Viewport(ABuf: TBuffer; const ALayout: TSessionLayout;
      const AParams: TFrameParams);
    { 右栏面板栈（LAYOUT §4.1/§4.2）：Budget → Context → Tools → Subagents。 }
    procedure Side(ABuf: TBuffer; const ALayout: TSessionLayout;
      const AParams: TFrameParams);
    { 状态行上方的提示行（工作台激活时让位）。 }
    procedure Hint(ABuf: TBuffer; const ALayout: TSessionLayout;
      const AParams: TFrameParams);
    { 工作台容器：圆角边框 + S20 切换条。 }
    procedure WorkbenchFrame(ABuf: TBuffer;
      const ALayout: TSessionLayout; const AParams: TFrameParams);
    { 输入区：容器底色 + `❯` 提示 + 编辑器正文与光标。 }
    procedure Composer(ABuf: TBuffer; const ALayout: TSessionLayout;
      const AParams: TFrameParams);
    { R-B27：子视图/菜单在帧末绘制，边框最后重压一层（chrome 恒闭合）。 }
    procedure WorkbenchBorder(ABuf: TBuffer;
      const ALayout: TSessionLayout; const AParams: TFrameParams);
    { B3a 确认模态盒（worker 阻塞待应答）。 }
    procedure ConfirmBox(ABuf: TBuffer; const ALayout: TSessionLayout;
      const AParams: TFrameParams);
    { 动画帧号下沉（G14 第一刀：只搬家不改签名；纯面仍在 view.anim）。 }
    function AnimFrame(const AClock: TSessionClock): QWord;
    { slash 覆盖层下沉（G14 第一刀：只搬家不改签名；纯面仍在 view.slash；
      取最小借用面，不取整 TFrameParams，避免 FrameParams 的 SyncSelection
      副作用混入纯覆盖层路径）。 }
    procedure SlashOverlay(ABuf: TBuffer; const ALayout: TSessionLayout;
      const AFilter: string; ASel: Integer;
      const ATheme: code888.tui.theme.TTuiTheme);
    { slash 菜单下沉（G14 第一刀；窄档回退覆盖层内聚其中，同上最小借用）。 }
    procedure SlashMenu(ABuf: TBuffer; const ALayout: TSessionLayout;
      ASlashMode: Boolean; const AFilter: string; ASel: Integer;
      AExpanded: Boolean; const ATheme: code888.tui.theme.TTuiTheme);
  private
    { 工作台边框文本缓存：内容只随（宽, 优化态, 提示）变化，稳态每帧
      不再拼串（W2 零分配硬门）。 }
    FWBTop: string;
    FWBTopW: Integer;
    FWBTopOpt: Boolean;
    FWBTopHint: string;
    FWBTopValid: Boolean;
    FWBBottom: string;
    FWBBottomW: Integer;
    FWBBottomValid: Boolean;
    { 刻度格复用缓冲：容量不变时 SetLength 是同长 no-op（稳态零分配）。 }
    FNavCells: array of TNavTickCellRec;
    { 折叠选项复用：展开集/树 span 跨帧复用（稳态零分配）。 }
    FFoldCache: TScrollbackFoldOptions;
  end;

implementation

procedure TFrameCtl.Viewport(ABuf: TBuffer; const ALayout: TSessionLayout;
  const AParams: TFrameParams);
var
  LI, LDX, LDY: Integer;
begin
  { tick 绘制元组现算（NavTickCell 纯几何；view 不直引 tree.nav）。 }
  if System.Length(FNavCells) <> AParams.PNav^.TickCount then
    System.SetLength(FNavCells, AParams.PNav^.TickCount);
  for LI := 0 to AParams.PNav^.TickCount - 1 do
    if NavTickCell(LI, AParams.PNav^.TickCount, LDX, LDY) then
    begin
      FNavCells[LI].State := AParams.PNav^.Ticks[LI].State;
      FNavCells[LI].Hot := (LI = AParams.PNav^.Current) or (LI = AParams.PNav^.HoverTick);
      FNavCells[LI].DX := LDX;
      FNavCells[LI].DY := LDY;
    end
    else
    begin
      FNavCells[LI].State := AParams.PNav^.Ticks[LI].State;
      FNavCells[LI].Hot := False;
      FNavCells[LI].DX := -1;
      FNavCells[LI].DY := -1;
    end;
  { 整块单源见 session.view（ViewportRender 纯编排；与旧内联一致）。 }
  SessionViewViewportRender(ABuf, ALayout, AParams.PState^.View,
    AParams.PFollow^, AParams.PTree^, AParams.PNav^.RootStates,
    TuiTurnActive(AParams.PState^.Status.State), AParams.FModel,
    AParams.FRenderer, FFoldCache, AParams.PState^.Fold.Expanded,
    AParams.PState^.Fold.Tree, AParams.FSel, AParams.PUnseen^,
    AParams.PHoverState^, AParams.FLinkSpans, FNavCells, AParams.PNav^,
    AParams.FViewport.H, AParams.FViewport.Top, AParams.FClock.NowSec,
    AParams.FImagePixels, AParams.FTheme);
end;

procedure TFrameCtl.Side(ABuf: TBuffer; const ALayout: TSessionLayout;
  const AParams: TFrameParams);
var
  LX, LY: Integer;
  LRow: Integer;
begin
  if ALayout.Side.Width = 0 then
    Exit;
  LX := ALayout.Side.X;
  LY := ALayout.Side.Y;
  { Budget/Context/Tools/Breakpoints/Subagents 五面板整块单源见 session.view
    （BudgetRender/ContextRender/ToolsRender/BreakpointsRender/SubagentsRender
    纯编排；与旧内联四段逐字节一致，断点段插 Tools 与 Subagents 之间）。 }
  SessionViewSideBudgetRender(ABuf, LX, LY, ALayout.Side.Width,
    ALayout.Side.Height, AParams.PState^.Status.BudgetPct, AParams.FTheme);
  LRow := SessionViewSideBudgetNextRow(LY, ALayout.Side.Height);
  LRow := SessionViewSideContextRender(ABuf, LX, LRow,
    ALayout.Side.Bottom, ALayout.Side.Width, AParams.PState^.Side.Model,
    AParams.PState^.Status.SessionId, AParams.FTheme);
  LRow := SessionViewSideToolsRender(ABuf, LX, LRow,
    ALayout.Side.Bottom, ALayout.Side.Width, AParams.PState^.Side.RecentTools,
    AParams.FTheme);
  LRow := SessionViewSideBreakpointsRender(ABuf, LX, LRow,
    ALayout.Side.Bottom, ALayout.Side.Width,
    AParams.PState^.Side.Breakpoints,
    AParams.PState^.Side.BreakpointCapped, AParams.FTheme);
  SessionViewSideSubagentsRender(ABuf, LX, LRow,
    ALayout.Side.Bottom, ALayout.Side.Width, AParams.PState^.Side.Subagents,
    AParams.FTheme, AParams.FClock.NowSec);
end;

procedure TFrameCtl.Hint(ABuf: TBuffer; const ALayout: TSessionLayout;
  const AParams: TFrameParams);
var
  LText: string;
  LBlinkOn: Boolean;
begin
  if ALayout.Hint.Height < 1 then
    Exit;
  ABuf.ClearRect(ALayout.Hint);
  if AParams.FSubviewCtl.WorkbenchActive(ALayout) then
  begin
    { P2-169 锚行：normal/wide 的 Hint 行原本恒空（旧代码在此提前退出），
      现由 follow 锚占用——`▼N new` 闪 2 次后静态；follow 中/无未读即空行。
      文案与静态回底提示同源（TuiUnseenText），禁第二套。 }
    if (not AParams.PUnseen^.Follow) and (AParams.PUnseen^.Unseen > 0) then
    begin
      LBlinkOn := TuiUnseenBlinkOn(AParams.PUnseen^.SinceSec,
        AParams.FClock.NowSec, AParams.PState^.AnimationsEnabled);
      LText := TuiUnseenText(AParams.PUnseen^.Unseen, LBlinkOn);
      LText := ClipToWidth(LText, ALayout.Hint.Width);
      if LText <> '' then
        ABuf.SetString(ALayout.Hint.X, ALayout.Hint.Y, LText,
          ThemeStyleFocus(AParams.FTheme));
    end;
    Exit;
  end;
  { 提示文本单源见 session.view（HintText 纯函数：常文 + 按宽截断）。
    t13x：与合并行同判据——arm 优先，其次空文有槽召回（grok
    shortcuts_bar 全替换同形）。整宽先取串（`kHintNoClip` = 不截断），
    再按显示列 ClipToWidth 收敛（`ALayout.Hint.Width` 是**整行**宽，
    不是提示可用宽；HintText 同字节截断口径）。 }
  if AParams.FEscArmed then
    LText := SessionEscArmHintText(kHintNoClip)
  else if (AParams.PState^.Composer.Input.Text = '') and
    AParams.FEscHasStash then
    LText := SessionStashRecallHintText(kHintNoClip)
  else
    LText := SessionViewHintText(ALayout.Hint.Width);
  LText := ClipToWidth(LText, ALayout.Hint.Width);
  ABuf.SetString(ALayout.Hint.X, ALayout.Hint.Y, LText, ThemeStyleDim(AParams.FTheme));
end;

procedure TFrameCtl.WorkbenchFrame(ABuf: TBuffer;
  const ALayout: TSessionLayout;
  const AParams: TFrameParams);
var
  LStyle: TStyle;
begin
  if not AParams.FSubviewCtl.WorkbenchActive(ALayout) then
    Exit;
  LStyle := ThemeStyleBorder(AParams.FTheme);
  { 顶边 + 标题单源见 session.view（WorkbenchTopText 纯函数）；文本按
    （宽, 优化态, 提示）缓存，稳态每帧零分配。 }
  if (not FWBTopValid) or (FWBTopW <> ALayout.Workbench.Width) or
    (FWBTopOpt <> AParams.PState^.Composer.Optimizing) or
    (FWBTopHint <> AParams.PState^.Composer.OptimizeHint) then
  begin
    FWBTop := SessionViewWorkbenchTopText(ALayout.Workbench.Width,
      AParams.PState^.Composer.Optimizing,
      AParams.PState^.Composer.OptimizeHint);
    FWBTopW := ALayout.Workbench.Width;
    FWBTopOpt := AParams.PState^.Composer.Optimizing;
    FWBTopHint := AParams.PState^.Composer.OptimizeHint;
    FWBTopValid := True;
  end;
  ABuf.SetString(ALayout.Workbench.X, ALayout.Workbench.Y, FWBTop, LStyle);
  { TRect.Right 是【不含】右边界（X + Width）：右上角/右竖边必须落在
    Right - 1，旧代码写 Right 被 buffer 裁掉 → 整条右边框从未画出。 }
  ABuf.SetString(ALayout.Workbench.Right - 1, ALayout.Workbench.Y, '╮', LStyle);
  { 左右竖边单源见 session.view（WorkbenchSidesRender 纯编排）。 }
  SessionViewWorkbenchSidesRender(ABuf, ALayout.Workbench.X,
    ALayout.Workbench.Right - 1, ALayout.Workbench.Y + 1,
    ALayout.Workbench.Bottom - 2, AParams.FTheme);
  { 底边单源见 session.view（WorkbenchBottomText 纯函数）；按宽缓存。 }
  if (not FWBBottomValid) or (FWBBottomW <> ALayout.Workbench.Width) then
  begin
    FWBBottom := SessionViewWorkbenchBottomText(ALayout.Workbench.Width);
    FWBBottomW := ALayout.Workbench.Width;
    FWBBottomValid := True;
  end;
  ABuf.SetString(ALayout.Workbench.X, ALayout.Workbench.Bottom - 1, FWBBottom,
    LStyle);
  { S20 切换条（HSep + 标签行）：状态行下方；激活子视图 accent 高亮
    （WORKBENCH §3.3：accent 底 20% 混入 surface + accent 文字） }
  AParams.FSubviewCtl.RenderTabbar(ABuf, ALayout);
end;

procedure TFrameCtl.WorkbenchBorder(ABuf: TBuffer;
  const ALayout: TSessionLayout; const AParams: TFrameParams);
var
  LI, LTabRow: Integer;
  LStyle: TStyle;
begin
  if not AParams.FSubviewCtl.WorkbenchActive(ALayout) then
    Exit;
  LStyle := ThemeStyleBorder(AParams.FTheme);
  LTabRow := ALayout.Subview.Top - 1;
  { 容器内每一行都重压左右 chrome：子视图/菜单/输入区各自清屏或写内容后，
    边框仍在（chrome 是最上层；内容单源内缩到 X+1..Right-2）。 }
  for LI := ALayout.Workbench.Y + 1 to ALayout.Workbench.Bottom - 2 do
  begin
    if LI = LTabRow then
    begin
      ABuf.SetString(ALayout.Workbench.X, LI, '├', LStyle);
      ABuf.SetString(ALayout.Workbench.Right - 1, LI, '┤', LStyle);
    end
    else
    begin
      ABuf.SetString(ALayout.Workbench.X, LI, '│', LStyle);
      ABuf.SetString(ALayout.Workbench.Right - 1, LI, '│', LStyle);
    end;
  end;
end;

procedure TFrameCtl.Composer(ABuf: TBuffer; const ALayout: TSessionLayout;
  const AParams: TFrameParams);
var
  LEditorArea, LCursorArea: TRect;
  LHint: string;
  LHintW, LAvail, LEditW: Integer;
const
  { t13x 合并行输入保底列：提示再重要也不能把输入挤没（LAYOUT §2.4
    ❯-only 精神——行过窄时无提示，只剩 `❯`）。 }
  kMergedMinEdit = 8;
begin
  { 工作台边框（容器几何）；输入区编排单源见 session.composer。 }
  WorkbenchFrame(ABuf, ALayout, AParams);
  if AParams.FSubviewCtl.WorkbenchActive(ALayout) then
  begin
    { 输入区 = 容器内（WORKBENCH §1：`│ ❯ 正文`）：边框 1 列 + 空格 +
      ❯ + 空格，正文自 X+4 起，右端到 Right-2（不压右边框）。 }
    LEditorArea := TRect.Make(ALayout.Composer.X + 4, ALayout.Composer.Y,
      ALayout.Composer.Width - 5, ALayout.Composer.Height);
    { 输入区 = 容器内最亮层（fg0；WORKBENCH §3.1 Surface 底）：只清内区，
      左右边框列保留（旧 FillRect 从 X 起铺满，边框被抹掉）。 }
    ABuf.FillRect(TRect.Make(ALayout.Composer.X + 1, ALayout.Composer.Y,
      ALayout.Composer.Width - 2, ALayout.Composer.Height), ' ',
      StyleFgBg(AParams.FTheme.Text, AParams.FTheme.Surface));
    ABuf.SetString(ALayout.Composer.X + 2, ALayout.Composer.Y, '❯',
      StyleFgBg(AParams.FTheme.Soft, AParams.FTheme.Surface));
    LCursorArea := TRect.Make(ALayout.Composer.X + 1, ALayout.Composer.Y,
      ALayout.Composer.Width - 2, ALayout.Composer.Height);
  end
  else
  begin
    { t13x 合并行 arm 面：本分支 ⟺ narrow/short 合并行（WorkbenchActive 为
      False ⟺ Breakpoint=narrow 或 HeightClass=short，见 view.panel 谓词；
      此时 Hint/Status 双空，t13w 的确认/召回提示无处落）。LAYOUT §2.4
      一行两用：`❯` + 输入优先，右侧留 arm 后缀（与 Hint 分支同判据顺序：
      arm 优先，其次空文有槽召回）。编辑器区从右让出提示列（右对齐暗色；
      串单源在 escarm，整宽取串 + ClipToWidth 显示列收敛，与 HintText
      同字节截断口径）。 }
    LHint := '';
    if AParams.FEscArmed then
      LHint := SessionEscArmHintText(kHintNoClip)
    else if (AParams.PState^.Composer.Input.Text = '') and
      AParams.FEscHasStash then
      LHint := SessionStashRecallHintText(kHintNoClip);
    LHintW := 0;
    if LHint <> '' then
    begin
      LAvail := ALayout.Composer.Width - 3 - kMergedMinEdit - 1;
      LHint := ClipToWidth(LHint, LAvail);
      if LHint <> '' then
        LHintW := Integer(StringDisplayWidth(LHint)) + 1;
    end;
    LEditW := ALayout.Composer.Width - 3 - LHintW;
    if LEditW < 0 then
      LEditW := 0;
    LEditorArea := TRect.Make(ALayout.Composer.X + 3, ALayout.Composer.Y,
      LEditW, 1);
    ABuf.ClearRect(TRect.Make(ALayout.Composer.X, ALayout.Composer.Y,
      ALayout.Composer.Width, 1));
    ABuf.SetString(ALayout.Composer.X, ALayout.Composer.Y, '❯',
      ThemeStyleText(AParams.FTheme));
    if LHintW > 0 then
      ABuf.SetString(ALayout.Composer.X + ALayout.Composer.Width - (LHintW - 1),
        ALayout.Composer.Y, LHint, ThemeStyleDim(AParams.FTheme));
    LCursorArea := TRect.Make(ALayout.Composer.X, ALayout.Composer.Y,
      ALayout.Composer.Width, 1);
  end;
  code888.tui.session.composer.SessionComposerRender(AParams.FEditor, ABuf,
    LEditorArea, LCursorArea, AParams.FTheme, AParams.FRenderer.DirtySet^);
end;

procedure TFrameCtl.ConfirmBox(ABuf: TBuffer; const ALayout: TSessionLayout;
  const AParams: TFrameParams);
var
  LG: TModalGeom;
  LActions: TConfirmActionArray;
  LLabels: array of string;
  LScope, LText, LTitle, LRight: string;
  LScopeRow, LBodyH, LTotal, I, LIdx, LBodyY: Integer;
  LStyle: TStyle;
begin
  if not AParams.FConfirm.Open then
    Exit;
  if ALayout.Confirm.Height < 6 then
    Exit;
  { R-B33：docked 操作台复用模态解剖（标题/分隔/可滚正文/分隔/按钮），
    但锚点是 workbench 上方，不是屏幕中心。 }
  LScopeRow := 0;
  if (AParams.FConfirm.Stage = csPermission) and
     (ConfirmActionAt(AParams.FConfirm.Prompt, csPermission,
       AParams.FConfirm.Selected) = caAllowAlways) then
    LScopeRow := 1;
  LG.X := ALayout.Confirm.X;
  LG.Y := ALayout.Confirm.Y;
  LG.BoxW := ALayout.Confirm.Width;
  LG.BoxH := ALayout.Confirm.Height;
  LG.ViewH := LG.BoxH - 6 - LScopeRow;
  if LG.ViewH < 0 then
    LG.ViewH := 0;
  LTotal := 0;
  if AParams.FConfirm.Stage = csPermission then
    LTotal := System.Length(AParams.FConfirm.WrappedBody)
  else
    LTotal := 1;
  LG.NeedScroll := LTotal > LG.ViewH;
  LG.ContentW := LG.BoxW - 2;
  if LG.NeedScroll then
    Dec(LG.ContentW);
  if LG.ContentW < 0 then
    LG.ContentW := 0;
  if AParams.FConfirm.Stage = csAlways then
    LTitle := ' 始终允许 · 本会话'
  else if AParams.FConfirm.Stage = csReject then
    LTitle := ' 拒绝 · ' + AParams.FConfirm.Tool
  else
    LTitle := SessionViewConfirmTitle(AParams.FConfirm.Tool);
  LRight := ConfirmRiskText(AParams.FConfirm.Prompt.Risk);
  ModalRenderBox(ABuf, LG, LTitle, AParams.FTheme, False, LRight);
  { 正文：固定 chrome 之外全部可滚；每次填底再写，滚动无残影。 }
  LBodyY := LG.Y + 3;
  LStyle := StyleFgBg(AParams.FTheme.Popup.Title,
    AParams.FTheme.Popup.Background);
  for I := 0 to LG.ViewH - 1 do
  begin
    ABuf.FillRect(TRect.Make(LG.X + 1, LBodyY + I, LG.BoxW - 2, 1), ' ',
      StyleBg(AParams.FTheme.Popup.Background));
    LText := '';
    if AParams.FConfirm.Stage = csPermission then
    begin
      LIdx := AParams.FConfirm.Scroll + I;
      if (LIdx >= 0) and (LIdx < System.Length(AParams.FConfirm.WrappedBody)) then
        LText := AParams.FConfirm.WrappedBody[LIdx];
    end
    else if AParams.FConfirm.Stage = csAlways then
    begin
      if I = 0 then
        LText := '本会话 · ' + AParams.FConfirm.Prompt.Scope;
    end
    else if I = 0 then
      LText := SessionViewConfirmInputText(AParams.FConfirm.Feedback);
    if LText <> '' then
      ABuf.SetString(LG.X + 1, LBodyY + I,
        ClipToWidth(LText, LG.ContentW), LStyle);
  end;
  if LG.NeedScroll then
    ModalRenderTrack(ABuf, LG, LTotal, AParams.FConfirm.Scroll,
      AParams.FTheme);
  LActions := ConfirmStageActions(AParams.FConfirm.Prompt,
    AParams.FConfirm.Stage);
  SetLength(LLabels, System.Length(LActions));
  for I := 0 to System.Length(LActions) - 1 do
    LLabels[I] := ConfirmActionLabel(LActions[I]);
  LScope := '';
  if LScopeRow = 1 then
    LScope := '本会话 · ' + AParams.FConfirm.Prompt.Scope;
  ModalRenderButtons(ABuf, LG, LLabels, AParams.FConfirm.Selected, LScope,
    AParams.FTheme);
end;

function TFrameCtl.AnimFrame(const AClock: TSessionClock): QWord;
begin
  { G14 第一刀：只搬家不改签名；纯面仍在 view.anim。 }
  Result := SessionViewAnimFrame(AClock.NowSec);
end;

procedure TFrameCtl.SlashOverlay(ABuf: TBuffer; const ALayout: TSessionLayout;
  const AFilter: string; ASel: Integer;
  const ATheme: code888.tui.theme.TTuiTheme);
begin
  { G14 第一刀：只搬家不改签名；整块单源仍在 view.slash。 }
  SessionViewSlashOverlayRender(ABuf, ALayout, AFilter, ASel, False, ATheme);
end;

procedure TFrameCtl.SlashMenu(ABuf: TBuffer; const ALayout: TSessionLayout;
  ASlashMode: Boolean; const AFilter: string; ASel: Integer;
  AExpanded: Boolean; const ATheme: code888.tui.theme.TTuiTheme);
begin
  { G14 第一刀：只搬家不改签名；窄档回退覆盖层内聚其中，同 view.slash。 }
  SessionViewSlashMenuRender(ABuf, ALayout, ASlashMode, AFilter, ASel,
    AExpanded, ATheme);
end;
end.
