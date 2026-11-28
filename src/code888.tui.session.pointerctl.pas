{ S45e —— 指针交互控制器（组合面）：鼠标主列管线 + hover 面 + 选择/滚动/
  链接四件瞬态交互态。
  归属：从 `code888.tui.session` 搬出的**指针整块**——视口坐标↔逻辑位置
  映射、连击点选、拖选、滚动条命中与拖拽、nav tick 命中、hover 命中与
  三处 hover 高亮编排、链接 span 注入与扫描，以及整条主列鼠标分流。

  持有什么：五件**瞬态交互态**（FSelection 选区 / FClick 连击点选 /
    FScroll 滚动条交互 / FHover hover 命中 / FLinkSpans 上一帧链接 span）——
    它们不进 reducer（无命令语义、会随帧自愈）。
  不持有什么：reducer 状态（在 `FState`，只读借用）；只读投影源
    FModel 与渲染器 FRenderer、视口 FViewport、滚动控制器 FScrollCtrl
    （类实例借用）；nav 环 FNav 与主列左缘 FMainX（布局/跟随面产出，
    借用）；左树派发（FTreeCtl 借用，刀 1 的窄口）；以及三处跨关注点调用
    （模态根头点击、复制发射、tick 跃迁）——按 `of object` 回调窄口注入，
    本单元只发调用，不持有对方状态。

  纯度：命中与装配决策单源在 `code888.tui.session.view.hover`
  （SessionViewApplyMouse / HoverHit / HoverHighlight / HoverStrip /
  NodeHover）与 `code888.tui.session.view.coord`（LocatePos）与 `code888.tui.session.state`
  （连击/选区/滚动槽位/hover 行列纯函数）——本单元只执行、只编排。
}
unit code888.tui.session.pointerctl;

interface

uses
  nextpas.core.base,
  nextpas.core.tui.base,
  nextpas.core.tui.buffer,
  nextpas.core.tui.event,
  nextpas.core.tui.widget.scrollbar,
  code888.tui.app,
  code888.tui.port,
  code888.tui.theme,
  code888.tui.layout,
  code888.tui.scroll,
  code888.tui.session.state,
  code888.tui.sessiontree,
  code888.tui.session.tree,
  code888.tui.session.view.coord,
  code888.tui.session.view.frame,
  code888.tui.session.view.hover,
  code888.tui.session.view.image,
  code888.tui.session.view.seam,
  code888.tui.session.view.sel,
  code888.tui.render,
  code888.tui.scrollback.model,
  code888.tui.selection;

type
  THoverTarget = code888.tui.session.view.seam.THoverTarget;
  TSessionModel = code888.tui.scrollback.model.TScrollbackModel;
  TSessionRenderer = code888.tui.render.TScrollbackRenderer;
  TSessionScrollCtrl = code888.tui.scroll.TuiScrollCtrl;
  TSessionScrollRegion = code888.tui.scroll.TuiScrollRegion;
  TSessionScrollState = code888.tui.scroll.TuiScrollState;
  TSessionSelection = code888.tui.selection.TTextSelection;
  PTSessionSelection = ^TSessionSelection;

  { t13m：拖选边缘自滚态。Active 由**指针移动**置/清（离开边缘即撤），方向与
    速度由 `SessionViewSelAutoScroll` 一次算定；tick 侧只读不回写。
    LastX/LastY = 最近一次指针位置——每拍滚完要用它重新命中选区头，
    选区才能跟着视口一起长（锚 grok-build tick_drag_autoscroll 的
    「scroll first, then re-hit-test the head from the stored pointer
    position」，agent_view/selection.rs:296-310）。 }
  TSelAutoScroll = record
    Active: Boolean;
    Dir: Integer;        { -1 上 / +1 下 }
    Speed: Integer;      { 行/拍 }
    LastX, LastY: Integer;
  end;


type
  TSessionLayout = code888.tui.layout.TTuiLayout;
  PTuiState = ^TTuiState;
  PSessionNavRing = ^TSessionNavRing;
  PTSessionHover = ^TSessionHover;
  PTSessionScrollState = ^TSessionScrollState;
  PTSessionViewport = ^TSessionViewport;
  { 视口首行纯查询（视口首行所在块索引/坐标映射共用；随视口高度取参） }
  TViewRow0Fn = function(AHeight: Integer): Int64 of object;
  { 根头点击（模态面；边框行按下=开模态/折叠切换） }
  TModalRowFn = procedure(AX, AY: Integer) of object;
  { 复制发射（剪贴片面；单击/拖选完成时把选中文本送出去） }
  TCopyTextFn = procedure(const AText: string) of object;
  { nav tick 跃迁（跟随/导航面；tick 命中落账时把首块位置交出去，
    返回 effect 条数——本单元按原语义不解释、不再发） }
  TJumpToRootFn = function(APos: Integer;
    out AEffects: array of TTuiEffect): Integer of object;
  { 滚动消息时间基准（时钟面；动画开=渲染时钟秒，动画关=-1 立即模式。
    reducer 的 ANowSec 只在 taScrollBy/taScrollToRow 消费，判定归 reducer，
    取值归时钟面，故按窄口注入而非本单元自行推算） }
  TDispatchNowSecFn = function: Double of object;

  TPointerCtl = class
  public
    constructor Create(AState: PTuiState; AModel: TSessionModel;
      ARenderer: TSessionRenderer; AViewport: PTSessionViewport;
      AScrollCtrl: TSessionScrollCtrl; ATree: TTreeCtl;
      ANav: PSessionNavRing; AMainX: PInteger; AViewRow0: TViewRow0Fn;
      AModalRow: TModalRowFn; ACopyText: TCopyTextFn; AJumpToRoot: TJumpToRootFn;
      ANowSec: TDispatchNowSecFn);
    destructor Destroy; override;

    { ── 瞬态态读面（渲染编排与门测直测）── }
    { 四件只读出口：视口渲染要选区/hover/链接 span 落样式，状态条动画门要
      滚动拖拽态——都只读，不回写（回写只有指针/键路两条入口）。 }
    function Selection: TSessionSelection;
    function HoverState: TSessionHover;
    function LinkSpans: TTuiLinkOverlay;
    function ScrollDragging: Boolean;
    { t13m：拖选边缘自滚是否在跑。loop 的 tick 仲裁读它（自滚要按 16ms 滚动
      节拍持续出帧，否则主循环回落 2000ms 空闲节拍、拖到边缘就不动了）——
      锚 grok-build `view_tick_demand` 把 `has_drag_autoscroll()` 列为
      TickDemand::Fast 的一个析取项（app_view.rs:5696）。 }
    function AutoScrollActive: Boolean;
    { t13m：每拍推进自滚一格并把选区头跟到新露出的行。返回是否滚动了
      （= 是否需要重绘）。**不回写方向/速度**，只读已算定值。 }
    function TickAutoScroll: Boolean;
    { 滚动条交互态整体（composer 渲染要滚动条活动位/槽位落样式） }
    function ScrollState: TSessionScrollState;
    { 两处「渲染会回写」件的借用指针：视口渲染要记 hover 按钮行
      （FHover.BtnRow）、帧装配要记滚动条槽位（FScroll.Track）——var 形参
      需要可寻址目标，故给指针出口（写回落本单元，仍是单源）。 }
    function HoverStateP: PTSessionHover;
    function ScrollStateP: PTSessionScrollState;
    { t13n：选区借用指针（键路选区段要清它；清动作经 view 接缝回落本单元，
      仍是单源）。只借不转移所有权。 }
    function SelectionP: PTSessionSelection;
    function HoverHit(AX, AY: Integer; out ALinkIdx,
      ANodeIdx: Integer): THoverTarget;
    function HoverTargetOrd: Integer;
    function HoverY: Integer;
    function HoverX: Integer;
    function HoverBufferRow: Integer;
    function HoverBufferCol: Integer;
    procedure SetLinkSpans(const ASpans: TTuiLinkOverlay);
    function Track: TRect;
    function TrackHit(AX, AY: Integer): Boolean;
    { 连点清零（换内容时不让旧连击跨内容误判） }
    procedure ResetClick;
    { hover 高亮三处（渲染后置；每帧幂等自愈，注记见实现） }
    procedure ApplyHoverHighlight(ABuf: TBuffer; const ALayout: TSessionLayout);
    procedure StripHoverButton(ABuf: TBuffer; const ALayout: TSessionLayout);
    procedure ApplyNodeHoverHighlight(ABuf: TBuffer;
      const ALayout: TSessionLayout);

    { ── 主列鼠标管线 ── }
    function MouseToLogical(AX, AY: Integer; out APos: TPosition): Boolean;
    { t13p：**选区的一切写入都必须过这两个**（起选/扩选），它们顺带把
      块身份记下来。直写 `FSelection` 的路径会漏记身份 → 重锚时按旧身份
      解算 → 选区被悄悄挪走或误清。 }
    procedure SelBeginAt(const APos: TPosition);
    procedure SelExtendTo(const APos: TPosition);
    procedure CaptureSelIdentity;
    function SelectedText: string;
    { t13p：按块身份把选区重锚到**当前**内容。世代没变 → O(1) 直接返回
      （流式追加不增世代，绝大多数帧走这条，零成本）；变了才解算：两端块都
      还在 → 落到新行、**选区跟着文字走**；任一端块没了（换了文档 / 所在块
      被折叠掉）→ 整条清掉。

      调用点是**读面**（`FrameParams` 取选区前、`SelectedText` 内），不是
      「模型每次变更时」——后者会漏：新增一条投影路径就忘了调，而漏掉的
      后果是「高亮画在无关内容上」这种用户看得见又说不清的坏状态。放在读
      面上则**结构上不可能漏**。锚 grok-build ListPane 的惰性重解析
      （`list_pane/state/methods.rs:725-736`）。 }
    procedure SyncSelection;
    function ApplyEffect(AKind: TMouseEventKind; AButton: TMouseButton;
      AX, AY: Integer; ANowMs: Int64; const AOverlays: TTreeOverlayState;
      out AEffects: array of TTuiEffect): Boolean;
    { 滑块拖拽（拖拽直接改 offset：断流，避免旧流后续 tick 覆盖拖拽结果；
      落账产生的 effect 沿旧语义就地丢弃——滚动位由偏移量表达） }
    procedure ApplyScrollDrag(AX, AY: Integer);
    function LocatePos(AX, AY: Integer; out ABlock, ALocal,
      ACol: Integer): Boolean;
    { 视口首行所在块索引（滚动焦点 Enter 展开/收起用；-1 = 无） }
    function BlockIndexAtRow0: Integer;
    { 上一帧链接 span 扫描（loop 每次渲染后调用；扫描结果自动回注
      FLinkSpans——事件时链接命中用滞后一帧的 span，自校正） }
    function ScanLinks(var ABuf: TBuffer; const ATheme: TTuiTheme;
      const ARoot, AHome: string; out AOverlay: TTuiLinkOverlay): Integer;
  private
    { ── 瞬态交互态（本单元自持，不进 reducer）── }
    FSelection: TSessionSelection;   { 选区（锚/头/激活） }
    { t13p：选区的**块身份**。FSelection 的 Anchor/Head.Y 是**全局逻辑行**，
      内容重排后会指向别的内容——实测换会话后同一坐标从 'ELTA'(D1-DELTA) 变成
      'A8'(OMEGA8)，高亮照画，用户看到的是一段完全无关的文字。这四个字段
      记「块号 + 块内行」，内容重排后据此重锚：块还在 → 落到新行（**选区跟
      着文字走**）；块没了（换了文档）→ 整条清掉，绝不留悬空高亮。
      FSelGen = 记这组身份时的模型世代；世代不变就不做任何换算（O(1)）。

      锚 grok-build `SelectionEndpoint{block_line_idx, col_within_range}`
      （scrollback/text_selection.rs:227-231）与其 `RangeHit:201-204` 注释
      「与可见数组下标不同，滚动/重排时不变」——但**外层它仍用位置索引
      `entry_idx`**，仓里明明有 `EntryId(u64)`（`entry.rs:26-30` 注明
      「stable across mutations」）却没用在选区上，那是它残留的同一个缺陷。
      本仓直接按块身份记，不引入位置索引这一层。 }
    FSelAnchorBlk, FSelAnchorSub: Integer;
    FSelHeadBlk, FSelHeadSub: Integer;
    FSelGen: Int64;
    { 上面四项只答「同一块里的同一行**位置**」，不答「**还是不是同一段话**」：
      块被折叠后 art 塌成摘要行，块还在、块内行也还在本块内，解算照样成功
      ⇒ 选区被悄悄挪到摘要那一行（门测当场抓到：期望 ''、实际 ' merma'）。
      所以再加一层**行文本指纹**：记下起锚时那一行的整行文本，重锚时比一遍。
      代价只在**世代变化那一次**付（O(行长)），稳态零成本——而世代按定义
      只在全量重排时增。块还在、只是整体上移的那一支，行的**内容**没变，
      指纹照样相等 ⇒ 选区跟着文字走；内容变了就整条清掉。

      这是本仓能做到的最强锚：没有稳定 id 时「内容指纹」是唯一可靠的同一性
      判据。三仓对照见 ROADMAP t13p——grok-build 的文本选区在这块**零覆盖**、
      连重映射都没有，它能抄的只有 ListPane 那套「按稳定 id 惰性重解析」的
      骨架（`list_pane/state/methods.rs:725-736`）。 }
    FSelAnchorLine: string;
    FSelHeadLine: string;
    { t13m：拖选边缘自滚态。**只由指针移动事件写**，tick 只读——
      方向若被 tick 回写会在边界上自激来回抖（锚 grok-build 的不变式
      「direction is only ever written by motion handlers」及其 PTY 回归
      drag_autoscroll_no_bounce_pty.rs）。 }
    FSelAuto: TSelAutoScroll;
    FClick: TSessionClick;           { 连击点选（连击数/按下位/拖选会话） }
    FScroll: TSessionScrollState;    { 滚动条交互（拖拽/命中/活动/槽位） }
    FHover: TSessionHover;           { hover 命中（目标序/视口位/按钮行记账） }
    FLinkSpans: TTuiLinkOverlay;     { 上一帧链接 span（loop 每次 scan 后注入） }

    { ── 借用（均不转移所有权）── }
    FState: PTuiState;
    FModel: TSessionModel;
    FRenderer: TSessionRenderer;
    FViewport: PTSessionViewport;
    FScrollCtrl: TSessionScrollCtrl;
    FTree: TTreeCtl;
    FNav: PSessionNavRing;
    PMainX: PInteger;
    FViewRow0: TViewRow0Fn;
    FModalRow: TModalRowFn;
    FCopyText: TCopyTextFn;
    FJumpToRoot: TJumpToRootFn;
    FNowSec: TDispatchNowSecFn;

    { ── 私有执行面 ── }
    function ViewRow0(AHeight: Integer): Int64; inline;
    procedure ModalActionAtRow(AX, AY: Integer);
    procedure CopyToClipboard(const AText: string);
    procedure JumpToRootPos(ATickPos: Integer);
    function ApplyScrollBarHit(AKind: TMouseEventKind; AButton: TMouseButton;
      AX, AY: Integer; out AHit: TScrollbarHit): Boolean;
    procedure MouseDown(AX, AY: Integer; ANowMs: Int64);
    procedure MouseDrag(AX, AY: Integer);
    procedure MouseUp(ANowMs: Int64);
    procedure MouseDownCb(AX, AY: Integer; ANowMs: Int64);
    procedure MouseDragCb(AX, AY: Integer);
    procedure MouseUpCb(ANowMs: Int64);
    procedure MouseTickJumpCb(ATickPos: Integer);
    procedure MouseJumpScrollCb(ALines: Integer);
    function ApplyMsg(const AMsg: TTuiMsg;
      out AEffects: array of TTuiEffect): Integer;
  end;

implementation

uses
  code888.tui.session.input;

{ ── 构造 ────────────────────────────────────────────────────────────── }

constructor TPointerCtl.Create(AState: PTuiState; AModel: TSessionModel;
  ARenderer: TSessionRenderer; AViewport: PTSessionViewport;
  AScrollCtrl: TSessionScrollCtrl; ATree: TTreeCtl;
  ANav: PSessionNavRing; AMainX: PInteger; AViewRow0: TViewRow0Fn;
  AModalRow: TModalRowFn; ACopyText: TCopyTextFn; AJumpToRoot: TJumpToRootFn;
  ANowSec: TDispatchNowSecFn);
begin
  inherited Create;
  FState := AState;
  FModel := AModel;
  FRenderer := ARenderer;
  FViewport := AViewport;
  FScrollCtrl := AScrollCtrl;
  FTree := ATree;
  FNav := ANav;
  PMainX := AMainX;
  FViewRow0 := AViewRow0;
  FModalRow := AModalRow;
  FCopyText := ACopyText;
  FJumpToRoot := AJumpToRoot;
  FNowSec := ANowSec;
  { 选区/hover/连击/滚动四件初值走各自装配单源（与旧内联同一组 Init，
    不靠零填充推断语义）。链接 span 初值 nil（无 scan 即无链接）。 }
  SessionHoverInit(FHover);
  SessionClickInit(FClick);
  SessionScrollStateInit(FScroll);
  FSelection := Default(TSessionSelection);
  FLinkSpans := nil;
end;

destructor TPointerCtl.Destroy;
begin
  inherited Destroy;
end;

{ 指针侧消息落账单源：走 reducer。滚动动作消费 reducer 的 ANowSec（进流
  分帧 vs -1 立即），时标由注入的时钟窄口给出——与旧内联同一取值路径。 }
function TPointerCtl.ApplyMsg(const AMsg: TTuiMsg;
  out AEffects: array of TTuiEffect): Integer;
begin
  Result := TuiDispatchMsg(FState^, AMsg, AEffects, FNowSec());
end;

function TPointerCtl.ViewRow0(AHeight: Integer): Int64; inline;
begin
  { 单源在会话（视口首行含 S46 边框行扣减，属跟随/布局面） }
  Result := FViewRow0(AHeight);
end;

{ ── 瞬态态读面 ──────────────────────────────────────────────────────── }

function TPointerCtl.Selection: TSessionSelection;
begin
  Result := FSelection;
end;

function TPointerCtl.HoverState: TSessionHover;
begin
  Result := FHover;
end;

function TPointerCtl.LinkSpans: TTuiLinkOverlay;
begin
  Result := FLinkSpans;
end;

function TPointerCtl.ScrollDragging: Boolean;
begin
  Result := FScroll.Drag;
end;

function TPointerCtl.AutoScrollActive: Boolean;
begin
  Result := FSelAuto.Active and (FSelAuto.Dir <> 0) and
    (FSelAuto.Speed > 0);
end;

{ t13m：每拍推进自滚。锚 grok-build `tick_drag_autoscroll`
  （agent_view/selection.rs:279-310）：**先滚、再用存下的指针位置重新命中
  选区头**——视口动了，同一个 buffer 行现在指着另一条逻辑行，不重命中就
  「滚了但选区不动」。方向/速度只读不回写（边界自激，见 FSelAuto 注）。

  **直接改 offset，不走 taScrollBy**（与本单元滑块拖拽 `ApplyScrollDrag`
  同一做法，其注已写死「拖拽必须断流，否则旧流后续 tick 会覆盖拖拽结果」）。
  走 reducer 的动画滚动流会得到「每拍推进 N 行」的**目标**被 16ms 分帧摊开，
  偏移当场不动——**动画默认开**，于是下面「视口有没有真动」的判定恒为假、
  自滚直接卡死（门测 `tick 1 scrolled` 当场抓到）。自滚要的是「指针到哪、
  选区就到哪」，逐拍即时落位。

  上下钳制都走**同一个单源**：fixed 态下 `ViewRow0` 返回 `min(Offset, LMax)`
  （session.view.coord `SessionViewRow0`），写完目标再读回一次即得钳制后的真
  偏移；下界（负）由 reducer 那侧不钳，在本地显式钳到 0。 }
function TPointerCtl.TickAutoScroll: Boolean;
var
  LPos: TPosition;
  LRows: Integer;
  LBefore, LTarget: Int64;
begin
  Result := False;
  if not AutoScrollActive then
    Exit;
  LRows := FViewport^.H;
  if SessionViewIsFollow(FState^.View) then
    { follow 态 View.Offset 恒 0（taScrollBottom 置 0），真实位置在 row0。
      先按单源 row0 接管；follow 态的 row0 恰是上界，接管后即上界。 }
    FState^.View.Offset := ViewRow0(LRows);
  LBefore := FState^.View.Offset;
  LTarget := LBefore + FSelAuto.Dir * FSelAuto.Speed;
  if LTarget < 0 then
    LTarget := 0;
  FState^.View.ScrollStream.Active := False;   { 断流：旧流目标不得覆盖拖拽结果 }
  SessionViewSetFixed(FState^.View);
  FState^.View.Offset := LTarget;
  LTarget := ViewRow0(LRows);      { 单源读回 = 钳制后的真偏移 }
  FState^.View.Offset := LTarget;
  { 撞到内容尽头：钳住不动。此时**不报重绘**——grok-build 恒返回 true
    （“harmless”），我们据实际位移决定，同语义、少一轮空转重绘。 }
  if LTarget = LBefore then
    Exit;
  if MouseToLogical(FSelAuto.LastX, FSelAuto.LastY, LPos) then
    SelExtendTo(LPos);
  Result := True;
end;

function TPointerCtl.ScrollState: TSessionScrollState;
begin
  Result := FScroll;
end;

function TPointerCtl.HoverStateP: PTSessionHover;
begin
  Result := @FHover;
end;

function TPointerCtl.ScrollStateP: PTSessionScrollState;
begin
  Result := @FScroll;
end;

function TPointerCtl.SelectionP: PTSessionSelection;
begin
  Result := @FSelection;
end;

function TPointerCtl.HoverHit(AX, AY: Integer; out ALinkIdx,
  ANodeIdx: Integer): THoverTarget;
begin
  Result := SessionViewHoverHit(FModel, ViewRow0(FViewport^.H),
    FViewport^.H, FViewport^.Top, FRenderer, FLinkSpans, AX, AY,
    ALinkIdx, ANodeIdx, PMainX^);
end;

function TPointerCtl.HoverTargetOrd: Integer;
begin
  Result := FHover.TargetOrd;
end;

function TPointerCtl.HoverY: Integer;
begin
  Result := FHover.Y;
end;

function TPointerCtl.HoverX: Integer;
begin
  Result := FHover.X;
end;

function TPointerCtl.HoverBufferRow: Integer;
begin
  { 行列映射单源见 session.state（HoverBufferRow/Col 纯函数）。 }
  Result := SessionHoverBufferRow(FHover, FViewport^.Top);
end;

function TPointerCtl.HoverBufferCol: Integer;
begin
  Result := SessionHoverBufferCol(FHover);
end;

procedure TPointerCtl.SetLinkSpans(const ASpans: TTuiLinkOverlay);
begin
  { 刀 46：注入上一帧链接 span（loop 每次 scan 后调用；事件时链接命中判定）。
    数组赋值 = 引用共享（loop 下次 SetLength 会 copy-on-write，无并发写）。 }
  FLinkSpans := ASpans;
end;

function TPointerCtl.Track: TRect;
begin
  Result := FScroll.Track;
end;

function TPointerCtl.TrackHit(AX, AY: Integer): Boolean;
begin
  Result := SessionScrollTrackHit(FScroll, AX, AY);
end;

procedure TPointerCtl.ResetClick;
begin
  FClick := Default(TSessionClick);
end;

{ ── hover 高亮编排（三处，纯函数在 session.view）── }

procedure TPointerCtl.ApplyHoverHighlight(ABuf: TBuffer;
  const ALayout: TSessionLayout);
begin
  SessionViewHoverHighlight(ABuf, ALayout.Scrollback, FHover, FModel,
    FRenderer, ViewRow0(FViewport^.H), FViewport^.H);
end;

procedure TPointerCtl.StripHoverButton(ABuf: TBuffer;
  const ALayout: TSessionLayout);
begin
  SessionViewHoverStrip(ABuf, ALayout.Scrollback, FHover, FModel,
    FRenderer, ViewRow0(FViewport^.H), FViewport^.H);
end;

procedure TPointerCtl.ApplyNodeHoverHighlight(ABuf: TBuffer;
  const ALayout: TSessionLayout);
begin
  SessionViewNodeHover(ABuf, ALayout.Scrollback, FHover, FModel,
    FRenderer, ViewRow0(FViewport^.H), FViewport^.H);
end;

{ ── 主列鼠标管线 ────────────────────────────────────────────────────── }

{ 视口坐标 → 全局逻辑位置（AX/AY 为滚动区视口内 0-based）。
  刀 49：返回 Boolean——TPosition 字段为 Word，旧 -1 哨兵回绕 65535 使
  调用方 `LP.Y < 0` 恒假（死检查）；下游行界守卫虽 containment，但
  不变量先行（编译 range-check 警告随之消失）。与 LocatePos 同风格。 }
function TPointerCtl.MouseToLogical(AX, AY: Integer;
  out APos: TPosition): Boolean;
var
  LRow, LCol: Integer;
  LAdj, LChrome: Integer;
begin
  Result := False;
  if (AY < 0) or (AY >= FViewport^.H) then
    Exit;
  { S45c：AX 是 buffer 列，左树带内不落选（主列左缘之外无消息） }
  AX := AX - PMainX^;
  if AX < 0 then
    Exit;
  { S46：边框行不起选；其余扣减边框行数（无滞留走旧路径）。 }
  if FRenderer.MapViewRow(AY, FModel.Generation, ViewRow0(FViewport^.H),
    LAdj, LChrome) then
    if LChrome >= 0 then
      Exit
    else
      AY := LAdj;
  if not FModel.ViewRowToLogicalPos(ViewRow0(FViewport^.H), AY, AX, LRow, LCol) then
    Exit;
  APos := SessionViewSelPos(LCol, LRow);
  Result := True;
end;

{ 当前选区复制文本（逻辑行范围逐行取；行间 #10；空选区 ''） }
function TPointerCtl.SelectedText: string;
var
  LSel: TSessionSelection;
  LLines: array of string;
  LCount, I, LFrom, LTo: Integer;
begin
  Result := '';
  { t13p：复制是读面 ⇒ 先重锚。内容已经变了却还按旧行号去取，复制出来的
    是一段用户没选过的文字——比高亮错位更难察觉（用户不看屏幕就复制了）。 }
  SyncSelection;
  if not FSelection.Active then
    Exit;
  LSel := SessionViewSelNormalize(FSelection);
  LFrom := LSel.Anchor.Y;
  LTo := LSel.Head.Y;
  if (LFrom < 0) or (LTo >= FModel.LogicalLineCount) then
    Exit;
  LCount := LTo - LFrom + 1;
  System.SetLength(LLines, LCount);
  for I := 0 to LCount - 1 do
    LLines[I] := FModel.LogicalLineText(LFrom + I);
  Result := SessionViewSelText(LLines, FSelection);
end;

{ ── t13p 选区块身份 ──────────────────────────────────────────────────── }

{ 起选/扩选的**唯一**写入口：写完顺手记块身份。直写 FSelection 的路径会
  漏记 → 重锚时按陈旧身份解算 → 选区被悄悄挪走或误清。 }
procedure TPointerCtl.SelBeginAt(const APos: TPosition);
begin
  SessionViewSelBegin(FSelection, APos);
  CaptureSelIdentity;
end;

procedure TPointerCtl.SelExtendTo(const APos: TPosition);
begin
  SessionViewSelExtend(FSelection, APos);
  CaptureSelIdentity;
end;

{ 由当前两端行号记「块号 + 块内行 + 该行整行文本」，并把 FSelGen 钉在当前
  世代上。三样缺一不可：位置（块内行）只答「同一块同一行的位置」，指纹才答
  「还是不是同一段话」。 }
procedure TPointerCtl.CaptureSelIdentity;
begin
  FSelGen := FModel.Generation;
  FSelAnchorBlk := -1;
  FSelHeadBlk := -1;
  FSelAnchorSub := 0;
  FSelHeadSub := 0;
  FSelAnchorLine := '';
  FSelHeadLine := '';
  if not FSelection.Active then
    Exit;
  if FModel.BlockIdentityOfLogicalRow(FSelection.Anchor.Y,
       FSelAnchorBlk, FSelAnchorSub) then
    FSelAnchorLine := FModel.LogicalLineText(FSelection.Anchor.Y);
  if FModel.BlockIdentityOfLogicalRow(FSelection.Head.Y,
       FSelHeadBlk, FSelHeadSub) then
    FSelHeadLine := FModel.LogicalLineText(FSelection.Head.Y);
end;

procedure TPointerCtl.SyncSelection;
var
  LAnchorRow, LHeadRow: Int64;
begin
  if not FSelection.Active then
    Exit;
  { 绝大多数帧走这条：O(1)。模型世代只在**全量重排**时增（快照/换宽/
    mermaid 重投影/折叠键），流式追加不增——因为流式只动尾块、上方映射不变，
    选区锚在上面那些行时本就无需重锚。 }
  if FModel.Generation = FSelGen then
    Exit;
  if FModel.ResolveBlockRow(FSelAnchorBlk, FSelAnchorSub, LAnchorRow) and
     FModel.ResolveBlockRow(FSelHeadBlk, FSelHeadSub, LHeadRow) and
     (FModel.LogicalLineText(LAnchorRow) = FSelAnchorLine) and
     (FModel.LogicalLineText(LHeadRow) = FSelHeadLine) then
  begin
    FSelection.Anchor.Y := LAnchorRow;
    FSelection.Head.Y := LHeadRow;
    FSelGen := FModel.Generation;
    Exit;
  end;
  { 块没了（换文档）、块被折叠到容不下这一行、或者那一行的**内容**变了
    ——三种情况下锚点指向的都不是用户当时选中的那段话：整条清掉，绝不留
    「高亮画在无关内容上」的悬空态。 }
  SessionViewSelClear(FSelection);
  FSelGen := FModel.Generation;
end;

function TPointerCtl.BlockIndexAtRow0: Integer;
begin
  Result := FModel.RowBlockIndex(ViewRow0(FViewport^.H));
end;

{ t17b 经 view 转接面（零拷贝扫描封装内聚于 facet；loop 零额外拷贝）。
  扫描结果自动回注 FLinkSpans——事件时链接命中用的是滞后一帧的 span，
  内容变动下一帧自校正。 }
function TPointerCtl.ScanLinks(var ABuf: TBuffer; const ATheme: TTuiTheme;
  const ARoot, AHome: string; out AOverlay: TTuiLinkOverlay): Integer;
begin
  AOverlay := nil;
  Result := SessionViewScanLinks(ABuf, ATheme, ARoot, AHome,
    HoverBufferRow, HoverBufferCol, AOverlay);
  FLinkSpans := AOverlay;
end;

procedure TPointerCtl.ModalActionAtRow(AX, AY: Integer);
begin
  if FModalRow <> nil then
    FModalRow(AX, AY);
end;

procedure TPointerCtl.CopyToClipboard(const AText: string);
begin
  if FCopyText <> nil then
    FCopyText(AText);
end;

procedure TPointerCtl.JumpToRootPos(ATickPos: Integer);
var
  Fx: array[0..3] of TTuiEffect;
begin
  if FJumpToRoot <> nil then
    FJumpToRoot(ATickPos, Fx);
end;

{ 按下：连击判定（<500ms 同位）→ 双击选词 / 三击选行 / 单击起选 }
procedure TPointerCtl.MouseDown(AX, AY: Integer; ANowMs: Int64);
var
  LP: TPosition;
  LFromCol, LToCol: Integer;
  LAdj, LChrome: Integer;
begin
  { S46：边框行按下 = 根头语义（开模态/折叠切换），不起选 }
  if FRenderer.MapViewRow(AY, FModel.Generation, ViewRow0(FViewport^.H),
    LAdj, LChrome) and (LChrome >= 0) then
  begin
    ModalActionAtRow(AX, AY);
    Exit;
  end;
  if not MouseToLogical(AX, AY, LP) then
    Exit;
  { 连击落账单源见 session.state（Down 纯面；返回连击数分支选词/选行/起选；
    拖选置位沿旧分支语义——双击空白无词不置位）。 }
  case SessionClickDown(FClick, ANowMs, LP, AY) of
    2:
      { t13k：取**列**范围。旧码把 SelWord 的**字节**偏移直接当列用，纯 ASCII
        行看不出来（字节==列），任何含 CJK/emoji 的行都错位。 }
      begin
        SessionViewSelWordCols(FModel.LogicalLineText(LP.Y), LP.X,
          LFromCol, LToCol);
        if LToCol >= LFromCol then
        begin
          SelBeginAt(SessionViewSelPos(LFromCol, LP.Y));
          SelExtendTo(SessionViewSelPos(LToCol, LP.Y));
          FClick.SelActive := True;
        end;
      end;
    3:
      { t13k：整行 = 0 .. 整行显示宽-1。旧的 `System.Length(行) - 1` 是字节长
        - 1（'中文' 得 5，最后一列是 3），且算出来的 SelLine 字节范围是死值
        ——取了不用。 }
      begin
        SessionViewSelLineCols(FModel.LogicalLineText(LP.Y),
          LFromCol, LToCol);
        SelBeginAt(SessionViewSelPos(LFromCol, LP.Y));
        SelExtendTo(SessionViewSelPos(LToCol, LP.Y));
        FClick.SelActive := True;
      end;
    else
      SelBeginAt(LP);
      FClick.SelActive := True;
  end;
end;

{ 拖动扩展（无按下会话则忽略） }
procedure TPointerCtl.MouseDrag(AX, AY: Integer);
var
  LP: TPosition;
  LDir, LSpeed: Integer;
begin
  if not FClick.SelActive then
    Exit;
  { t13m：边缘自滚**只在这里装订**。AY 已是视口内 buffer 行（MouseToLogical
    同样口径，0..FViewport^.H-1），故内容行带就是 [0, H)——本仓的边框行也
    在带内（1 行），与 grok-build「粘性头行惰性」的差别只在这一行。
    离开边缘带即撤（Active=False），指针回到带内自滚自然停。 }
  FSelAuto.LastX := AX;
  FSelAuto.LastY := AY;
  FSelAuto.Active := SessionViewSelAutoScroll(AY, 0, FViewport^.H,
    LDir, LSpeed);
  if FSelAuto.Active then
  begin
    FSelAuto.Dir := LDir;
    FSelAuto.Speed := LSpeed;
  end;
  if not MouseToLogical(AX, AY, LP) then
    Exit;
  SelExtendTo(LP);
end;

{ 释放：记录单击时间戳（连击窗口）；smWordSelect 语义下自动复制 }
procedure TPointerCtl.MouseUp(ANowMs: Int64);
begin
  SessionClickUp(FClick, ANowMs);
  { 单击未拖动（Anchor=Head）→ 清空选区（终端惯例：单击仅定位）；
    S22 对话入口：单击用户根块 → 折叠摘要行展开 / 其余打开模态 }
  if (FClick.Count = 1) and (FSelection.Active) and
    (FSelection.Anchor.X = FSelection.Head.X) and
    (FSelection.Anchor.Y = FSelection.Head.Y) then
  begin
    SessionViewSelClear(FSelection);
    { 用按下时的原始 buffer 列（DownPos.X 是块内逻辑列，SessionViewLocatePos
      还会再减左树宽度 ⇒ 减两次：左树可见时变负、命中失败）。 }
    ModalActionAtRow(FClick.DownBufX, FClick.DownViewY);
  end;
  if FSelection.Active then
    CopyToClipboard(SelectedText);
end;

procedure TPointerCtl.MouseDownCb(AX, AY: Integer; ANowMs: Int64);
begin
  { 审查批次1 medium（2026-11-28）：记下按下时的**原始 buffer 列**，
    供 MouseUpCb 的单击根块路径使用（DownPos.X 是逻辑列，不能复用）。 }
  MouseDown(AX, AY, ANowMs);
  FClick.DownBufX := AX;
end;

procedure TPointerCtl.MouseDragCb(AX, AY: Integer);
begin
  { 拖拽三分支（滑块拖动中 / 选区扩展）旧内联语义内聚此处。 }
  if FScroll.Drag then
  begin
    ApplyScrollDrag(AX, AY);
    Exit;
  end;
  MouseDrag(AX, AY);
end;

procedure TPointerCtl.MouseUpCb(ANowMs: Int64);
begin
  { t13m：释放**无条件**撤销自滚，且必须在下面的 Exit 之前——滚轮/滑块那条
    早退路径同样算「松手」。锚 grok-build 三条 finish 路径都无条件撤销
    （agent_view/selection.rs:875/1003/427），且**无惯性/滑行**。 }
  FSelAuto.Active := False;
  FSelAuto.Dir := 0;
  FSelAuto.Speed := 0;
  FScroll.Drag := False;
  { 审查批次2 high-1（2026-11-28）：**DragHit 必须在消费后复位**。
    旧实现只在 `ApplyScrollBarHit` 的 mkDown 分支赋值（:821），全单元再无
    `:= shNone` ⇒ 点一次滚动条后 DragHit 永远非 shNone，此后**每次鼠标释放**
    都在这里早退，`MouseUp` 永不执行：双击/三击选词、拖选自动复制、单击用户
    根块开模态全部**永久失效**，直到重建会话。
    对照左树同类实现（session.tree.pas:692/697）——它在 mkUp 与带内非轨道
    mkDown 都复位；主列漏了。 }
  if FScroll.DragHit <> shNone then
  begin
    FScroll.DragHit := shNone;
    Exit;
  end;
  MouseUp(ANowMs);
end;

procedure TPointerCtl.MouseTickJumpCb(ATickPos: Integer);
begin
  JumpToRootPos(ATickPos);
end;

procedure TPointerCtl.MouseJumpScrollCb(ALines: Integer);
var
  Fx: array[0..3] of TTuiEffect;
begin
  ApplyMsg(TuiMsgScrollBy(ALines), Fx);
end;

{ S21 拖拽映射：OffsetFromDragY → smFixed。返回 effect 条数（滚动动作
  可能带效果），本单元只转发不解释。 }
procedure TPointerCtl.ApplyScrollDrag(AX, AY: Integer);
var
  LRegion: TSessionScrollRegion;
  LTrack: TRect;
begin
  LTrack := Track;
  if LTrack.Height <= 0 then
    Exit;
  LRegion := Default(TSessionScrollRegion);
  LRegion.Total := FModel.TotalRows;
  LRegion.Visible := FViewport^.H;
  LRegion.Offset := ViewRow0(FViewport^.H);
  { 拖拽直接改 offset（立即语义）：断流，避免旧流后续 tick 覆盖拖拽结果；t17b 经 view 转接面 }
  FState^.View.ScrollStream.Active := False;
  SessionViewSetFixed(FState^.View);
  { OffsetFromDragY 内部已钳制到 [0, Total-Visible]，无需再 clamp }
  FState^.View.Offset := FScrollCtrl.OffsetFromDragY(LRegion, LTrack, AY);
end;

{ 主区滚动条槽位命中（mkDown + 左键）：命中落 DragHit，滑块上起拖拽、
  槽位上下翻页；命中即整体消费（不回消息面）。返回是否消费。 }
function TPointerCtl.ApplyScrollBarHit(AKind: TMouseEventKind;
  AButton: TMouseButton; AX, AY: Integer; out AHit: TScrollbarHit): Boolean;
var
  LRegion: TSessionScrollRegion;
  Fx: array[0..3] of TTuiEffect;
begin
  AHit := shNone;
  Result := False;
  if (AKind <> mkDown) or (AButton <> mbLeft) then
    Exit;
  if not TrackHit(AX, AY) then
    Exit;
  SessionViewScrollRegion(LRegion, FModel.TotalRows, FViewport^.H,
    ViewRow0(FViewport^.H));
  FScroll.DragHit := FScrollCtrl.Hit(LRegion, Track, AY);
  AHit := FScroll.DragHit;
  if FScroll.DragHit = shThumb then
    FScroll.Drag := True
  else if FScroll.DragHit = shAbove then
    ApplyMsg(TuiMsgScrollBy(-FViewport^.H), Fx)
  else if FScroll.DragHit = shBelow then
    ApplyMsg(TuiMsgScrollBy(FViewport^.H), Fx);
  Result := FScroll.DragHit <> shNone;
end;

{ 视口坐标 → 块 + 块内逻辑行 + 列（模态/hover 共用单源映射；左缘必传主列基线）。 }
function TPointerCtl.LocatePos(AX, AY: Integer; out ABlock, ALocal,
  ACol: Integer): Boolean;
begin
  Result := SessionViewLocatePos(ViewRow0(FViewport^.H), FViewport^.H,
    FModel, FRenderer, AX, AY, ABlock, ALocal, ACol, PMainX^);
end;

{ 鼠标入口（effect 版）：先按最近一帧左树 rect 判带——带内事件整体归树
  （滚轮不再滚消息、点击不落消息面，锚 grok PaneAreas::hit_test 的按带
  分轨）；带外照旧走消息面装配（nav tick / 滚动条 / 选区 / 模态五回调）。 }
function TPointerCtl.ApplyEffect(AKind: TMouseEventKind;
  AButton: TMouseButton; AX, AY: Integer; ANowMs: Int64;
  const AOverlays: TTreeOverlayState;
  out AEffects: array of TTuiEffect): Boolean;
var
  Fx: array[0..3] of TTuiEffect;
  LRegion: TSessionScrollRegion;
  LTickAt, LTickJump: Integer;
  LHit: TScrollbarHit;
  LTicks: array of TNavTickCellJump;
  LI: Integer;
  LMsgRedraw, LHoverCleared: Boolean;
begin
  if FTree.MouseAt(AOverlays, AX, AY) then
    Exit(FTree.ApplyMouse(AKind, AButton, AX, AY, AEffects));
  { 指针落到带外 → 清树 hover（高亮不得留在树上；锚 grok Moved 事件
    逐 pane hit_test 驱动的 hovered_entry 清理）}
  LHoverCleared := FTree.HoverHit.Kind <> thkNone;
  if LHoverCleared then
    FTree.ClearHover;
  { mkMoved 命中与重渲判定单源见 session.view（ApplyMouse 纯装配）；
    滚动条/选区/模态分流经回调注入（down/drag/up/tick/scroll 五回调）。 }
  LTickAt := SessionNavTickAt(FNav^, AX, AY - FViewport^.Top);
  if (AKind = mkDown) and (AButton = mbLeft) then
  begin
    LTickJump := -1;
    if LTickAt >= 0 then
      LTickJump := FNav^.Ticks[LTickAt].FirstPos;
  end
  else
    LTickJump := -1;
  System.SetLength(LTicks, 0);
  if ApplyScrollBarHit(AKind, AButton, AX, AY - FViewport^.Top, LHit) then
    Exit(True);
  for LI := 0 to FNav^.TickCount - 1 do
  begin
    System.SetLength(LTicks, LI + 1);
    LTicks[LI].FirstPos := FNav^.Ticks[LI].FirstPos;
  end;
  LMsgRedraw := SessionViewApplyMouse(AKind, AButton, AX, AY, ANowMs,
    FViewport^.Top, FHover, FLinkSpans, FNav^.HoverTick, FState^.View,
    FModel.TotalRows, FViewport^.H, FScroll.Active, Track,
    LRegion, Fx, ViewRow0(FViewport^.H), FModel, FRenderer, LTicks,
    LTickAt, LTickJump, @MouseDownCb, @MouseDragCb, @MouseUpCb,
    @MouseTickJumpCb, @MouseJumpScrollCb, PMainX^, FState^.ScrollWheelLines);
  Result := LMsgRedraw or LHoverCleared;
end;

end.
