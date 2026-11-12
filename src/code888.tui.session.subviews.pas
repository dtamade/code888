{ S45h —— S20 子视图渲染面（组合面）：工作台启用判定 + 切换条 +
  todo/plan/subagents 三个子视图正文。

  归属：从 `code888.tui.session` 搬出的**子视图渲染**面（原拆分方案表
    刀 6 的 J 簇；刀 5 判定它属帧段绘制面，随视图装配刀走）。

  持有什么：**什么都不持**。子视图选择（`FState.Subview`）与三份数据
    （`FState.Todo` / `FState.Plan` / `FState.Side.Subagents`）都在 reducer，
    按字段地址借；todo 选区是会话侧的值语义 record，同样借地址（每帧可能被
    ↑↓/Home/End 改）。
  不持有什么：布局几何（`TTuiLayout`/`TSessionLayout` 每帧重算，值语义传入）、
    主题（值语义传入）、缓冲区（绘制目标，值语义传入）。slash 菜单的绘制
    不在本单元（它属 slash 域，overlay 段单独排）。

  纯度：四个渲染块整块单源在 `code888.tui.session.view.panel`——TabbarRender /
    WorkbenchActive / TodoRowsRender / WorkbenchActive）与 `code888.tui.session.view.subview`（TodoRowsRender /
    PlanRender / SubagentsViewRender）；
    标签名表也内聚在 panel 的 kTabs。本单元只做「哪一块要画」的分派与
    前置守卫，不复制任何绘制决策。
}
unit code888.tui.session.subviews;

interface

uses
  nextpas.core.base,
  nextpas.core.tui.base,
  nextpas.core.tui.buffer,
  code888.tui.app,
  code888.tui.layout,
  code888.tui.session.state,
  code888.tui.theme,
  code888.tui.session.view.panel,
  code888.tui.session.view.subview;

type
  PTuiState = ^TTuiState;
  TSessionLayout = code888.tui.layout.TTuiLayout;
  TSessionTheme = code888.tui.theme.TTuiTheme;
  TSessionTodoSel = code888.tui.session.state.TSessionTodoSel;
  { todo 选区按字段地址借（值语义 record，每帧可能被键路改写）。 }
  PTSessionTodoSel = ^TSessionTodoSel;

  TSubviewCtl = class
  public
    constructor Create(AState: PTuiState; const ATheme: TSessionTheme;
      ATodoSel: PTSessionTodoSel);
    { P2-165 热切换：子视图/tabbar 渲染配色换装。 }
    procedure SetTheme(const ATheme: TSessionTheme);
    destructor Destroy; override;

    { 工作台启用（非 narrow/short） }
    function WorkbenchActive(const ALayout: TSessionLayout): Boolean;
    { S20 子视图切换条：'├─ [composer] [slash] [todo] [plan] [subagents] ─' }
    procedure RenderTabbar(ABuf: TBuffer; const ALayout: TSessionLayout);
    { S20 子视图内容：todo / plan / subagents（slash 由 slash 域负责）。
      空态显示占位文本；数据列表从子视图区顶行起写 }
    procedure RenderSubview(ABuf: TBuffer; const ALayout: TSessionLayout);

  private
    FState: PTuiState;
    FTheme: TSessionTheme;
    PTodoSel: PTSessionTodoSel;

    procedure RenderTodoView(ABuf: TBuffer; const ALayout: TSessionLayout);
    { 刀 22: plan 视图——最近 plan 工具内容多行展示（子视图区内逐行截断；
      空态占位提示 agent 可调 plan 工具） }
    procedure RenderPlanView(ABuf: TBuffer; const ALayout: TSessionLayout);
    procedure RenderSubagentsView(ABuf: TBuffer;
      const ALayout: TSessionLayout);
  end;

implementation

constructor TSubviewCtl.Create(AState: PTuiState; const ATheme: TSessionTheme;
  ATodoSel: PTSessionTodoSel);
begin
  inherited Create;
  FState := AState;
  FTheme := ATheme;
  PTodoSel := ATodoSel;
end;

procedure TSubviewCtl.SetTheme(const ATheme: TSessionTheme);
begin
  FTheme := ATheme;
end;

destructor TSubviewCtl.Destroy;
begin
  inherited Destroy;
end;

function TSubviewCtl.WorkbenchActive(const ALayout: TSessionLayout): Boolean;
begin
  { S46 容器判定单源见 session.view（WorkbenchActive 纯函数）。 }
  Result := SessionViewWorkbenchActive(ALayout);
end;

procedure TSubviewCtl.RenderTabbar(ABuf: TBuffer;
  const ALayout: TSessionLayout);
begin
  if not WorkbenchActive(ALayout) then
    Exit;
  { 整行单源见 session.view（TabbarRender 纯编排：HSep+标签行；
    标签名表 kTabs 内聚 facet）。 }
  { R-B27：切换条右端接在右边框列（Right-1 为含右列）。 }
  SessionViewTabbarRender(ABuf, ALayout.Subview.Top - 1,
    ALayout.Workbench.X, ALayout.Workbench.Width,
    ALayout.Workbench.Right - 1, FState^.Subview, FTheme);
end;

procedure TSubviewCtl.RenderSubview(ABuf: TBuffer;
  const ALayout: TSessionLayout);
begin
  if (ALayout.Subview.Height = 0) or (not WorkbenchActive(ALayout)) then
    Exit;
  case FState^.Subview of
    svComposer:
      { R-B27：只清内容内区（X+1/宽-2），保留工作台左右边框——旧
        ClearRect(SubView) 含边框列，BOOT 屏 4 行变成纯空白、边框断开。 }
      ABuf.ClearRect(TRect.Make(ALayout.Subview.X + 1, ALayout.Subview.Y,
        ALayout.Subview.Width - 2, ALayout.Subview.Height));
    svSlash:
      begin
        { slash 菜单已由 RenderSlashMenu 内嵌绘制；顶部残迹交它清 }
      end;
    svTodo:
      RenderTodoView(ABuf, ALayout);
    svPlan:
      RenderPlanView(ABuf, ALayout);
    svSubagents:
      RenderSubagentsView(ABuf, ALayout);
  end;
end;

procedure TSubviewCtl.RenderTodoView(ABuf: TBuffer;
  const ALayout: TSessionLayout);
begin
  { 列表整块单源见 session.view（TodoRowsRender 纯编排：空态/全成/
    溢出+行+选中❯；与旧内联逐字节一致）。 }
  { R-B27：内容内缩 1 列（X+1，宽-2），左右边框列不被 todo 行覆盖。 }
  SessionViewTodoRowsRender(ABuf, ALayout.Subview.X + 1, ALayout.Subview.Top,
    ALayout.Subview.Bottom, ALayout.Subview.Width - 2, PTodoSel^.Sel,
    FState^.Todo, FTheme);
end;

procedure TSubviewCtl.RenderPlanView(ABuf: TBuffer;
  const ALayout: TSessionLayout);
begin
  { 整块单源见 session.view（PlanRender 纯编排；与旧内联逐字节一致）。 }
  SessionViewPlanRender(ABuf, ALayout, FState^.Plan, FTheme);
end;

procedure TSubviewCtl.RenderSubagentsView(ABuf: TBuffer;
  const ALayout: TSessionLayout);
begin
  { 整块单源见 session.view（SubagentsViewRender 纯编排；与旧内联逐字节一致）。 }
  SessionViewSubagentsViewRender(ABuf, ALayout, FState^.Side.Subagents, FTheme);
end;

end.
