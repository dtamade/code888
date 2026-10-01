{ 刀 10（S45l）—— 导航环：turn 导航刻度的帧内更新、绘制与根位跳转。

  归属：从 `TuiSession` 下沉的**导航环**单元。三个方法全是 private（无外部
  调用者），搬走不留转发、public 段逐字节不动。本刀先用它验证「参数记录
  注入 + 每帧回写状态按地址借」这套手法，跑通再上帧渲染面（§9.3）。

  持有什么：**什么都不持**——环状态、响应树、模型、渲染器、主题都靠形参
    传入。导航环是纯投影：树 → 刻度格 → 像素，没有自己的持久态。
  不持有什么：帧段顺序、视口、滚动、面板、浮层——那些在 `session.frame`
    与各既有控制器里。

  纯度：刻度格计算单源在 `session.state.NavFrame` 与
    `session.view.frame.NavRingPaint`，格子几何在 `code888.tui.tree.nav`；
    本单元只做「取状态 → 调纯面 → 落缓存
    失效 / 派发消息」三步编排，不复制任何判据。`JumpToRootPos` 是唯一的
    副作用出口，且经注入的派发窄口走，与刀 7 的键路同一形状。

  借用的三件状态都是**每帧被回写**的 record（响应树 `SetSnapshot` 整体重投影、
  环状态每帧重算、reducer 状态每条消息回写），故一律**按地址借**：按值拷会
  永远停在初值，整条刻度环静默空转（刀 3 已踩过一次，注记随代码走）。

  三仓对照：grok-build 把 AgentView 拆成 36 个子 `impl` 模块
    （`app/agent_view/mod.rs:143-190`），根只做编排；渲染所需的「AgentView
    看不见的 App 级事实」归到一个结构体注入（`AppRenderParams`，
    `agent_view/render.rs:38-57`），注释自述「Grouped …so the next app-level
    render fact extends this struct instead of every draw call site」。本单元的
    `TNavRingParams` 就是这个形状——将来加一条事实只改这一个记录，不动每个
    方法签名。
}
unit code888.tui.session.navring;

interface

uses
  code888.tui.app,
  code888.tui.app.status,
  code888.tui.layout,
  code888.tui.render,
  code888.tui.scrollback.model,
  code888.tui.session.state,
  code888.tui.session.view.coord,
  code888.tui.theme,
  code888.tui.tree,
  nextpas.core.base,
  nextpas.core.tui.base,
  nextpas.core.tui.buffer;

type
  { 借用面的本地别名（类型跟着消费者走，刀 9 定的规矩）：别的控制器单元
    也是各自声明一份，本单元不引它们的门面。 }
  TSessionLayout = code888.tui.layout.TTuiLayout;
  TSessionModel = code888.tui.scrollback.model.TScrollbackModel;
  TSessionRenderer = code888.tui.render.TScrollbackRenderer;
  TSessionResponseTree = code888.tui.tree.TResponseTree;
  PTSessionResponseTree = ^TSessionResponseTree;
  PTSessionNavRing = ^TSessionNavRing;
  PTuiState = ^TTuiState;

type
  { 导航环的借用面。指针 = 每帧被回写的 record（见单元头注记）；值 = 只读
    借用。两个函数窄口把 `TuiSession` 私有的 `BlockIndexAtRow0` / `ApplyMsg`
    接进来——本单元不持有会话，不该反向依赖它。 }
  TNavRingParams = record
    PState: PTuiState;      { reducer 状态：Status.State 每条消息回写 }
    PTree: PTSessionResponseTree;        { 响应树：SetSnapshot 每帧整体重投影 }
    PNav: PTSessionNavRing;         { 环状态：UpdateNavRing 每帧重算 }
    FModel: TSessionModel;    { 只读投影源：块起始行 }
    FRenderer: TSessionRenderer;
    FTheme: TTuiTheme;
    { 首行块下标（视口命中反查，决策单源在 `session.view.coord`） }
    FRow0Block: function: Integer of object;
    { 裸 reducer 派发：JumpToRootPos 唯一的副作用出口 }
    FDispatch: function(const AMsg: TTuiMsg;
      out AEffects: array of TTuiEffect): Integer of object;
  end;

type
  TNavRingCtl = class
  public
    { 更新环：按纯面算出的真值清渲染缓存。与旧内联逐字节一致。 }
    procedure Update(const AParams: TNavRingParams;
      const ALayout: TSessionLayout);
    { 绘制环：刻度格 → 像素，整块单源在 `session.view.frame.NavRingPaint`。 }
    procedure Paint(ABuf: TBuffer; const ALayout: TSessionLayout;
      const AParams: TNavRingParams);
    { 跳到第 APos 个根的正文首行；返回派发的 effect 条数。 }
    function JumpToRoot(const AParams: TNavRingParams; APos: Integer;
      out AEffects: array of TTuiEffect): Integer;
    { D3 单 tick 命中：视口坐标 → tick（-1 未命中；纯面见 session.state）。 }
    function TickAt(const ANav: TSessionNavRing; AX, AY: Integer): Integer;
  end;

implementation

uses
  { 门面 `code888.tui.session.view` 已在刀 9 删除；这两个纯函数按归属直连
    叶单元（LastRoot 属折叠投影、NavRingPaint 属帧装配）。 }
  code888.tui.session.view.fold,
  code888.tui.session.view.frame;

procedure TNavRingCtl.Update(const AParams: TNavRingParams;
  const ALayout: TSessionLayout);
var
  LKindIsRoot, LFailed, LHasFailed: array of Boolean;
  LK, LCurBlock, LRow0Root: Integer;
  LTree: PTSessionResponseTree;
begin
  LTree := AParams.PTree;
  { 帧装配单源见 session.state（NavFrame 纯面；树投影经三布尔列注入，
    与旧内联一致；真值清渲染缓存）。 }
  System.SetLength(LKindIsRoot, System.Length(LTree^.Nodes));
  System.SetLength(LFailed, System.Length(LTree^.Nodes));
  System.SetLength(LHasFailed, System.Length(LTree^.Nodes));
  for LK := 0 to System.Length(LTree^.Nodes) - 1 do
  begin
    LKindIsRoot[LK] := LTree^.Nodes[LK].Kind = rkRoot;
    LFailed[LK] := LTree^.Nodes[LK].Failed;
    if LKindIsRoot[LK] then
      LHasFailed[LK] := FirstFailedTool(LTree^, LK) >= 0
    else
      LHasFailed[LK] := False;
  end;
  LCurBlock := AParams.FRow0Block();
  if LCurBlock >= 0 then
    LRow0Root := LTree^.RootOf(LCurBlock)
  else
    LRow0Root := -1;
  if SessionNavFrame(AParams.PNav^, LTree^.RootCount, LKindIsRoot, LFailed,
    LHasFailed, LTree^.RootIndex, LRow0Root, ALayout.Scrollback.X,
    ALayout.Scrollback.Y, ALayout.Scrollback.Width,
    ALayout.Scrollback.Height, SessionViewLastRoot(LTree^),
    TuiTurnActive(AParams.PState^.Status.State)) then
    AParams.FRenderer.ClearCache;
end;

procedure TNavRingCtl.Paint(ABuf: TBuffer; const ALayout: TSessionLayout;
  const AParams: TNavRingParams);
var
  LCells: array of TNavTickCellRec;
  LI, LDX, LDY: Integer;
begin
  { 整块单源见 session.view.frame（NavRingPaint 纯编排；与旧内联一致）。 }
  System.SetLength(LCells, System.Length(AParams.PNav^.Ticks));
  for LI := 0 to System.Length(AParams.PNav^.Ticks) - 1 do
    if NavTickCell(LI, System.Length(AParams.PNav^.Ticks), LDX, LDY) then
    begin
      LCells[LI].State := AParams.PNav^.Ticks[LI].State;
      LCells[LI].Hot := (LI = AParams.PNav^.Current)
        or (LI = AParams.PNav^.HoverTick);
      LCells[LI].DX := LDX;
      LCells[LI].DY := LDY;
    end
    else
    begin
      LCells[LI].State := AParams.PNav^.Ticks[LI].State;
      LCells[LI].Hot := False;
      LCells[LI].DX := -1;
      LCells[LI].DY := -1;
    end;
  SessionViewNavRingPaint(ABuf, ALayout, AParams.PNav^, LCells, AParams.FTheme);
end;

function TNavRingCtl.JumpToRoot(const AParams: TNavRingParams; APos: Integer;
  out AEffects: array of TTuiEffect): Integer;
var
  LNode: Integer;
  LRow: Int64;
  LTree: PTSessionResponseTree;
begin
  Result := 0;
  LTree := AParams.PTree;
  if LTree^.RootCount = 0 then
    Exit;
  if APos < 0 then
    APos := 0;
  if APos >= LTree^.RootCount then
    APos := LTree^.RootCount - 1;
  LNode := LTree^.RootIndex[APos];
  if (LNode < 0) or (LNode >= System.Length(LTree^.Nodes)) then
    Exit;
  LRow := AParams.FModel.BlockStartRow(LTree^.Nodes[LNode].BlockFirst);
  Result := AParams.FDispatch(TuiMsgScrollToRow(LRow), AEffects);
end;

function TNavRingCtl.TickAt(const ANav: TSessionNavRing; AX, AY: Integer): Integer;
begin
  { D3 单 tick 命中下沉（G14 第一刀：只搬家不改签名；纯面仍在 session.state）。 }
  Result := SessionNavTickAt(ANav, AX, AY);
end;

end.
