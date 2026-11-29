{ S45c — 左栏会话树控制器（组合面，SESSION-TREE.md §2/§6）。
  归属：从 `code888.tui.session` 搬出的**左树整块**——只读会话镜像、项目
  分组、视口首行、搜索聚焦、hover 命中、树内滚动态，以及键路（搜索域 +
  导航/折叠域）、鼠标域、整列渲染。

  持有什么：上列九件（FTreeSessions/FTreeSource/FTreeProjects/FTreeTop/
    FTreeCurrentId/FTreeSearch/FTreeRect/FTreeHit/FTreeScroll）＋构造注入的
    三样（reducer 状态指针 / 主题 / 滚动控制器）。
  不持有什么：reducer 里的选中与过滤串（在 `FState.Tree`，本单元只读＋
    经消息改写）；补全/抽屉/模态/确认四类浮层的开合态（会话私有交互态，
    由调用方按 `TTreeOverlayState` 传入）；`FMainX`（主列左缘属视口面）。

  纯度：零 I/O——数据由会话注入（SetTreeSessions），改过滤串只从**源**重算。
  决策仍单源在 `code888.tui.session.input`（KeyOp/MouseOp/SearchKeyOp 纯函数）
  与 `code888.tui.sessiontree`（命中/过滤/分组/视口纯函数），本单元只执行。

  T4 三树命名冻结（见 docs/tui/view-ruling.md 三树命名节）：本单元 = 会话内
  树控制器借用（TTreeCtl 借 FScrollCtrl 实例，不新建滚动数学）；不改名不改逻辑；
  REMOVAL_IN：无（keep 冻结）。
}
unit code888.tui.session.tree;

interface

uses
  nextpas.core.time,
  nextpas.core.tui.base,
  nextpas.core.tui.buffer,
  nextpas.core.tui.event,
  nextpas.core.text.utf8,
  nextpas.core.tui.widget.scrollbar,
  code888.session,
  code888.tui.app,
  code888.tui.theme,
  code888.tui.layout,
  code888.tui.scroll,
  code888.tui.sessiontree,
  code888.tui.foldpersist,
  code888.version;

type
  TSessionScrollCtrl = code888.tui.scroll.TuiScrollCtrl;
  TSessionScrollState = code888.tui.scroll.TuiScrollState;
  TSessionScrollRegion = code888.tui.scroll.TuiScrollRegion;
  TSessionLayout = code888.tui.layout.TTuiLayout;
  { 会话 reducer 状态的借用指针（不转移所有权，生命周期 = TuiSession） }
  PTuiState = ^TTuiState;

  { 四类浮层开合（会话私有交互态，非 reducer）：树带命中判据——任一在场
    时树不夺指针，事件照常走主列消息面。 }
  TTreeOverlayState = record
    CompletionOpen: Boolean;
    RecentOpen: Boolean;
    ModalOpen: Boolean;
    ConfirmOpen: Boolean;
  end;

  TTreeCtl = class
  public
    { AState = 会话 reducer 状态（只读借用，生命周期与 TuiSession 同期）；
      ATheme = 渲染配色；AScrollCtrl = 会话滚动控制器（树内滑道与其共用
      一个实例，数学全委托 core）。三者均不转移所有权。 }
    constructor Create(AState: PTuiState; const ATheme: TTuiTheme;
      AScrollCtrl: TSessionScrollCtrl);
    { P2-165 热切换：树渲染配色换装（搜索域/抽屉内容同源）。 }
    procedure SetTheme(const ATheme: TTuiTheme);
    destructor Destroy; override;

    { ── 数据面（loop 注入 / 首帧恢复）── }
    procedure SetCurrentId(const AId: string);
    procedure SetSessions(const AMetas: TSessionMetaArray; const ANow: string);
    procedure RestoreFold(const AKeys: TuiFoldIdArray);

    { ── 判据面（键路与渲染同判据）── }
    function Visible: Boolean;
    function SearchActive: Boolean;
    function SessionCount: Integer;
    function VisRows: Integer;
    function BandRect: TRect;
    function TopRow: Integer;
    function HoverHit: TTreeHit;
    procedure ClearHover;
    { 指针是否落在树带（浮层在场时树不夺指针） }
    function MouseAt(const AOverlays: TTreeOverlayState;
      AX, AY: Integer): Boolean;
    { 树内滚动槽位 / 滚动区（渲染与命中共用同一算式） }
    function ScrollbarTrack: TRect;
    function ScrollRegion(out ARegion: TSessionScrollRegion): Boolean;
    { 光标所在项目分组下标（无选中 = -1）/ 视口跟随（选中出窗即平移） }
    function CursorProject: Integer;
    procedure FollowVisible;
    { 过滤串变更后重算可见树（可见子集 + 项目分组 + 选中按 Id 保持 +
      视口钳制；纯数据，零 I/O） }
    procedure Refilter;
    { 导航/恢复执行单源（键路与搜索域共用同一份光标移动与恢复） }
    function NavPrev(out AEffects: array of TTuiEffect): Integer;
    function NavNext(out AEffects: array of TTuiEffect): Integer;
    function EnterResume(out AEffects: array of TTuiEffect): Integer;

    { ── 键路：搜索域 + 导航/折叠域，返回值 = effect 条数（0 也要认）；
      AHandled=False = 域外，调用方照常落后续键路。 }
    function KeyOp(ACompletionOpen: Boolean; const AEv: TKeyEvent;
      out AEffects: array of TTuiEffect; out AHandled: Boolean): Integer;

    { ── 鼠标域：带内整体消费（True = 已处理）── }
    function ApplyMouse(AKind: TMouseEventKind; AButton: TMouseButton;
      AX, AY: Integer; out AEffects: array of TTuiEffect): Boolean;

    { ── 渲染面：整列逐帧落账（含退场清理）── }
    procedure Render(ABuf: TBuffer; const ALayout: TSessionLayout);

    { ── 窄屏抽屉（L4）：Tree rect 为空时的 dim 覆盖层。瞬态开关（不进
      reducer，与 FTreeSearch 同原则）；布局 rect 不动（never-squeeze）；
      内容复用 TreeRenderPanel；Esc 关 / Tab 环内吞 / Ctrl+B 开关；
      宽屏回内联即自动关。 }
    function DrawerOpen: Boolean;
    procedure SetDrawerOpen(AValue: Boolean);
    function DrawerRect: TRect;
    function DrawerTotal: Integer;
    procedure RenderDrawerContent(ABuf: TBuffer; const ADrawer: TRect);
  private
    { 会话镜像（只读 meta 派生，loop 注入）——渲染/命中/导航一律用可见子集 }
    FTreeSessions: TTreeSessionArray;
    { 过滤串变更时重算的**源**（未过滤全量；只读 meta 派生一次）。改串时
      从源重算，零 I/O、不重派生。 }
    FTreeSource: TTreeSessionArray;
    { 项目分组（派生；含折叠标记） }
    FTreeProjects: TTreeProjectArray;
    FTreeTop: Integer;              { 视口首行（行号空间） }
    FTreeCurrentId: string;        { 当前会话 Id（Loaded 与 no-op 恢复判据） }
    FTreeSearch: Boolean;          { 搜索框聚焦（瞬时交互态） }
    FTreeRect: TRect;              { 最近一帧左树 rect（键路/视口判据） }
    FDrawerOpen: Boolean;          { 窄屏抽屉开关（瞬态；宽屏回内联自动清零） }
    FDrawerRect: TRect;            { 抽屉内容区（导航/渲染行数判据；布局外） }
    FTreeHit: TTreeHit;            { 指针命中面（渲染与决策共用同一份） }
    FTreeScroll: TSessionScrollState;  { 树内滚动条拖拽态（几何全委托 FScrollCtrl） }
    FState: PTuiState;             { 会话 reducer 状态（只读借用，不转移所有权） }
    FTheme: TTuiTheme;             { 渲染配色（借用） }
    FScrollCtrl: TSessionScrollCtrl;  { 滚动控制器（与主列共用同一实例） }

    function ApplyMsg(const AMsg: TTuiMsg;
      out AEffects: array of TTuiEffect): Integer;
    function SearchKeyOp(ASlashMenu, ACompletionOpen: Boolean;
      const AEv: TKeyEvent; out AEffects: array of TTuiEffect;
      out AHandled: Boolean): Integer;
    function NavKeyOp(ASlashMenu, ACompletionOpen: Boolean;
      const AEv: TKeyEvent; out AEffects: array of TTuiEffect;
      out AHandled: Boolean): Integer;
  end;

implementation

uses
  nextpas.core.text.conv,
  code888.tui.sessiontree.view,
  code888.tui.session.input;

const
  { 树消息不经滚动流：reducer 的 ANowSec 只在 taScrollBy/taScrollToRow 用
    （code888.tui.app §taScrollBy/taScrollToRow），故本单元固定传 0，与
    原 `TuiSession.ApplyMsg(..., FClock.NowSec)` 逐字节等价。 }
  cTreeNowSec = 0.0;

constructor TTreeCtl.Create(AState: PTuiState; const ATheme: TTuiTheme;
  AScrollCtrl: TSessionScrollCtrl);
begin
  inherited Create;
  FState := AState;
  FTheme := ATheme;
  FScrollCtrl := AScrollCtrl;
  FTreeHit := Default(TTreeHit);
  FTreeHit.Project := -1;
  FTreeHit.Session := -1;
end;

procedure TTreeCtl.SetTheme(const ATheme: TTuiTheme);
begin
  FTheme := ATheme;
end;

destructor TTreeCtl.Destroy;
begin
  inherited Destroy;
end;

{ 树消息落账单源：全部走 reducer（树动作均非打字刷新动作，编辑面不参与） }
function TTreeCtl.ApplyMsg(const AMsg: TTuiMsg;
  out AEffects: array of TTuiEffect): Integer;
begin
  Result := TuiDispatchMsg(FState^, AMsg, AEffects, cTreeNowSec);
end;

{ ── 数据面 ──────────────────────────────────────────────────────────── }

{ 当前会话 Id 落账（快照换装即更新：Loaded 判据 + Enter 恢复 no-op 的依据） }
procedure TTreeCtl.SetCurrentId(const AId: string);
begin
  FTreeCurrentId := AId;
end;

procedure TTreeCtl.SetSessions(const AMetas: TSessionMetaArray;
  const ANow: string);
var
  LNow: string;
begin
  { 派生单源见 sessiontree（只读 meta → 会话行；零 I/O、不扫目录）。
    先落**未过滤源**，可见子集交 Refilter 按当前过滤串算——搜索改串时
    只需从源重算，不必重派生 meta。 }
  LNow := ANow;
  if LNow = '' then
    LNow := FormatISO8601UTC(UnixNowSec);
  FTreeSource := TreeBuildFromMetas(AMetas, FTreeCurrentId,
    TreeRunStateOf(FState^.Status.State), LNow, FState^.Status.State, '');
  Refilter;
end;

{ 折叠态注回（工作区桶，跨会话恒定 → 首帧前注一次）：整体替换键集后重算
  分组并跟随视口。 }
procedure TTreeCtl.RestoreFold(const AKeys: TuiFoldIdArray);
begin
  FState^.Tree.Collapsed := TuiFoldSetNormalize(AKeys);
  FTreeProjects := TreeBuildProjects(FTreeSessions, FState^.Tree.Collapsed);
  FollowVisible;
end;

{ 过滤串变更 → 重算可见树：可见子集（TreeFilter 纯函数）→ 项目分组 →
  选中按 Id 跨过滤保持（TreeCarrySel，失配归零）→ 视口钳制。零 I/O。 }
procedure TTreeCtl.Refilter;
var
  LPrevId: string;
begin
  LPrevId := '';
  if (FState^.Tree.Sel >= 0) and
    (FState^.Tree.Sel <= System.High(FTreeSessions)) then
    LPrevId := FTreeSessions[FState^.Tree.Sel].Id;
  FTreeSessions := TreeFilter(FTreeSource, FState^.Tree.Filter);
  FTreeProjects := TreeBuildProjects(FTreeSessions, FState^.Tree.Collapsed);
  FState^.Tree.Sel := TreeCarrySel(FTreeSessions, FState^.Tree.Sel, LPrevId);
  FTreeTop := TreeClampTop(FTreeTop, TreeRowsTotal(FTreeProjects,
    FTreeSessions), VisRows);
end;

{ ── 判据面 ──────────────────────────────────────────────────────────── }

function TTreeCtl.Visible: Boolean;
begin
  Result := FTreeRect.Width > 0;
end;

function TTreeCtl.SearchActive: Boolean;
begin
  Result := FTreeSearch;
end;

function TTreeCtl.SessionCount: Integer;
begin
  Result := System.Length(FTreeSessions);
end;

{ 内容视口行数 = 左树 rect 高 - chrome 4 行（工具栏/空/搜索/空）；
  抽屉开时按抽屉内容区行数（布局 rect 为空，导航/跟随不断）。 }
function TTreeCtl.VisRows: Integer;
begin
  if FDrawerOpen then
    Result := FDrawerRect.Height - kTreeChromeRows
  else
    Result := FTreeRect.Height - kTreeChromeRows;
  if Result < 0 then
    Result := 0;
end;

{ L4 抽屉判据/渲染（见接口注记）。内容区由调用方（会话浮层段）按 ModalGeom
  给入；导航（NavPrev/NavNext/FollowVisible）经 VisRows 自动跟抽屉行数。 }
function TTreeCtl.DrawerOpen: Boolean;
begin
  Result := FDrawerOpen;
end;

procedure TTreeCtl.SetDrawerOpen(AValue: Boolean);
begin
  FDrawerOpen := AValue;
  if not AValue then
    FDrawerRect := Default(TRect);
end;

function TTreeCtl.DrawerRect: TRect;
begin
  Result := FDrawerRect;
end;

function TTreeCtl.DrawerTotal: Integer;
begin
  Result := TreeRowsTotal(FTreeProjects, FTreeSessions);
end;

procedure TTreeCtl.RenderDrawerContent(ABuf: TBuffer; const ADrawer: TRect);
begin
  FDrawerRect := ADrawer;
  if VisRows < 1 then
    Exit;
  FollowVisible;
  TreeRenderPanel(ABuf, ADrawer, FTreeProjects, FTreeSessions,
    FState^.Tree.Filter, FState^.Tree.Sel, FTreeTop, FTreeHit, FTreeSearch,
    FTheme);
end;

function TTreeCtl.BandRect: TRect;
begin
  Result := FTreeRect;
end;

function TTreeCtl.TopRow: Integer;
begin
  Result := FTreeTop;
end;

function TTreeCtl.HoverHit: TTreeHit;
begin
  Result := FTreeHit;
end;

{ 指针移出树带 → 清 hover（高亮不得留在树上；锚 grok Moved 事件逐 pane
  hit_test 驱动的 hovered_entry 清理） }
procedure TTreeCtl.ClearHover;
begin
  if FTreeHit.Kind = thkNone then
    Exit;
  FTreeHit := Default(TTreeHit);
  FTreeHit.Project := -1;
  FTreeHit.Session := -1;
end;

{ 左树带命中：按最近一帧落账的 FTreeRect（渲染每帧记账，锚 grok
  PaneAreas::hit_test 用上一帧缓存 rect 判指针落哪块）+ 浮层判据
  （模态/picker/补全/confirm 打开时树不夺指针，事件照常走消息面）。
  树带是左缘整列（布局 TuiShiftMain 同把状态条/composer 右移），故只需
  右界与纵向范围两个判据。 }
function TTreeCtl.MouseAt(const AOverlays: TTreeOverlayState;
  AX, AY: Integer): Boolean;
begin
  Result := False;
  if not Visible then
    Exit;
  if (FState^.Mode <> tmNormal) or AOverlays.CompletionOpen or
    AOverlays.RecentOpen or AOverlays.ModalOpen or AOverlays.ConfirmOpen then
    Exit;
  Result := (AX < FTreeRect.X + FTreeRect.Width) and
    (AY >= FTreeRect.Y) and (AY < FTreeRect.Y + FTreeRect.Height);
end;

{ 树滚动条槽位（可滚才有；与渲染同一算式：内容右界让 1 列） }
function TTreeCtl.ScrollbarTrack: TRect;
var
  LVisH, LTotal, LRight: Integer;
begin
  Result := Default(TRect);
  LVisH := VisRows;
  LTotal := TreeRowsTotal(FTreeProjects, FTreeSessions);
  if (LVisH < 1) or (LTotal <= LVisH) then
    Exit;
  LRight := FTreeRect.X + FTreeRect.Width - 2;
  Result := TRect.Make(LRight, FTreeRect.Y + kTreeChromeRows, 1, LVisH);
end;

{ 树滚动区（Total/Visible/Offset；数学全委托 TuiScrollCtrl/core） }
function TTreeCtl.ScrollRegion(out ARegion: TSessionScrollRegion): Boolean;
var
  LVisH, LTotal: Integer;
begin
  ARegion := Default(TSessionScrollRegion);
  LVisH := VisRows;
  LTotal := TreeRowsTotal(FTreeProjects, FTreeSessions);
  Result := (LVisH >= 1) and (LTotal > LVisH);
  if not Result then
    Exit;
  ARegion.Total := LTotal;
  ARegion.Visible := LVisH;
  ARegion.Offset := FTreeTop;
end;

{ 光标所在项目分组下标（无选中 = -1） }
function TTreeCtl.CursorProject: Integer;
var
  LI: Integer;
begin
  Result := -1;
  if (FState^.Tree.Sel < 0) or
    (FState^.Tree.Sel > System.High(FTreeSessions)) then
    Exit;
  for LI := 0 to System.High(FTreeProjects) do
    if FTreeProjects[LI].Key = FTreeSessions[FState^.Tree.Sel].ProjectKey then
      Exit(LI);
end;

{ 视口跟随纯面（选中出窗即平移；几何委托 sessiontree 纯函数） }
procedure TTreeCtl.FollowVisible;
begin
  if VisRows < 1 then
    Exit;
  FTreeTop := TreeFollowTopSession(FTreeTop, FState^.Tree.Sel, FTreeProjects,
    FTreeSessions, VisRows);
end;

{ ── 键路 ────────────────────────────────────────────────────────────── }

function TTreeCtl.NavPrev(out AEffects: array of TTuiEffect): Integer;
begin
  Result := ApplyMsg(TuiMsgTreeSelPrev(System.Length(FTreeSessions)),
    AEffects);
  FollowVisible;
end;

function TTreeCtl.NavNext(out AEffects: array of TTuiEffect): Integer;
begin
  Result := ApplyMsg(TuiMsgTreeSelNext(System.Length(FTreeSessions)),
    AEffects);
  FollowVisible;
end;

function TTreeCtl.EnterResume(out AEffects: array of TTuiEffect): Integer;
begin
  Result := 0;
  if (FState^.Tree.Sel < 0) or
    (FState^.Tree.Sel > System.High(FTreeSessions)) then
    Exit;
  { 当前会话自身恢复 = 空转（无窄口调用）；其余发 efResumeSession }
  if FTreeSessions[FState^.Tree.Sel].Id = FTreeCurrentId then
    Exit;
  Result := SessionInputEmitTreeResume(FTreeSessions[FState^.Tree.Sel].Id,
    AEffects);
end;

{ SESSION-TREE 搜索域（§6 搜索段）：聚焦时独占键盘——可打印字符追加
  过滤串（实时收窄可见树）、退格删末字符、Esc 清空并退出、Enter 提交
  （退出聚焦 + 落下树 Enter 恢复选中会话）、↑↓ 移动树光标（过滤后即时
  导航，**一个光标**：搜索不另立选择器）；其余键吞掉不误触全局快捷键。
  聚焦前只有 Ctrl+F 激活（点搜索框走鼠标域 ttmSearchFocus），其余键域外。
  决策单源见 session.input（SessionTreeSearchKeyOp 纯决策），本方法仅执行。 }
function TTreeCtl.SearchKeyOp(ASlashMenu, ACompletionOpen: Boolean;
  const AEv: TKeyEvent; out AEffects: array of TTuiEffect;
  out AHandled: Boolean): Integer;
begin
  { 审查批次1 medium（2026-11-28）：**Result 必须初始化**。
    `SessionTreeSearchKeyOp` 在树不可见/未聚焦时返回 `tsoPass`，而本 case
    没有该分支 ⇒ 走到函数末尾而 Result 是栈垃圾。本方法返回值是
    **effect 条数**（loop 按 N 逐条发），垃圾值会让 loop 发从未写进 AEffects
    的记录（同函数注释已警告「回 1 会让 loop 去发栈垃圾」）。 }
  Result := 0;
  AHandled := False;
  case SessionTreeSearchKeyOp(FTreeSearch, (Visible or FDrawerOpen) and
    (not ASlashMenu) and (not ACompletionOpen), FState^.Tree.Filter, AEv) of
    { 注意：本方法返回值 = **effect 条数**（loop 按 N 逐条发），不是
      「要重渲」。纯状态分支必须回 0 —— 回 1 会让 loop 去发一条从未写进
      AEffects 的记录（栈垃圾 → EffectToPort 崩，实测踩过）。 }
    tsoFocus:
      begin
        FTreeSearch := True;
        AHandled := True;
        Exit(0);
      end;
    tsoAppend:
      begin
        { Ch 是 **UCS-4 码位**（nextpas.core.tui.event 的 TKeyEvent 契约），
          追加前按 UTF-8 编码——同一约定见 picker 过滤串单源。 }
        ApplyMsg(TuiMsgTreeFilterSet(FState^.Tree.Filter +
          UTF8EncodeToStr(AEv.Ch)), AEffects);
        Refilter;
        AHandled := True;
        Exit(0);
      end;
    tsoBackspace:
      begin
        { D-T4：UTF-8 安全删末字符（与 tsoAppend 的 UTF8EncodeToStr 同源；
          按字节 Copy 会切半 CJK，改走 core text.utf8.UTF8TrimLastChar）。 }
        ApplyMsg(TuiMsgTreeFilterSet(UTF8TrimLastChar(FState^.Tree.Filter)), AEffects);
        Refilter;
        AHandled := True;
        Exit(0);
      end;
    tsoClear:
      begin
        FTreeSearch := False;
        ApplyMsg(TuiMsgTreeFilterSet(''), AEffects);
        Refilter;
        AHandled := True;
        Exit(0);
      end;
    tsoCommit:
      begin
        { Enter = 提交：退出聚焦保留过滤串，再按树 Enter 语义恢复选中会话
          （过滤后第一个命中即被选中，Enter 直达）。 }
        FTreeSearch := False;
        AHandled := True;
        Exit(EnterResume(AEffects));
      end;
    tsoUp:
      begin
        AHandled := True;
        Exit(NavPrev(AEffects));
      end;
    tsoDown:
      begin
        AHandled := True;
        Exit(NavNext(AEffects));
      end;
    tsoIgnore:
      begin
        AHandled := True;
        Exit(0);
      end;
  end;
end;

{ SESSION-TREE 左树键路（SESSION-TREE.md §6）：树可视 + composer 空 +
  无浮层争用（slash 菜单 / 补全面板）时，↑↓/Home/End 切会话（钳制不
  回绕）、←/→ 折叠/展开光标所在项目、Enter 经 runtime 窄口恢复选中；
  决策单源见 session.input（SessionTreeKeyOp 纯决策），本方法仅执行。
  域外键交还调用方——树只夺导航键，composer 有文本时光标键不受影响。
  左树对比入口：复用模态 xdiff picker 只读通道（kModalActXDiff），不新增键/焦点环
  （树↑↓/Enter已有导航/恢复语义，加键冲突，故只注记不加键）。 }
function TTreeCtl.NavKeyOp(ASlashMenu, ACompletionOpen: Boolean;
  const AEv: TKeyEvent; out AEffects: array of TTuiEffect;
  out AHandled: Boolean): Integer;
var
  LProj: Integer;
begin
  { 同上：`SessionTreeKeyOp` 在非树域返回 `troPass`，本 case 无该分支。 }
  Result := 0;
  AHandled := False;
  case SessionTreeKeyOp((Visible or FDrawerOpen) and (FState^.Composer.Input.Text = '') and
    (not ASlashMenu) and (not ACompletionOpen), AEv,
    System.Length(FTreeSessions)) of
    troUp:
      begin
        AHandled := True;
        Exit(NavPrev(AEffects));
      end;
    troDown:
      begin
        AHandled := True;
        Exit(NavNext(AEffects));
      end;
    troHome:
      begin
        AHandled := True;
        Result := ApplyMsg(TuiMsgTreeHome(System.Length(FTreeSessions)),
          AEffects);
        FollowVisible;
        Exit;
      end;
    troEnd:
      begin
        AHandled := True;
        Result := ApplyMsg(TuiMsgTreeEnd(System.Length(FTreeSessions)),
          AEffects);
        FollowVisible;
        Exit;
      end;
    troEnter:
      begin
        AHandled := True;
        Exit(EnterResume(AEffects));
      end;
    troCollapse, troExpand:
      begin
        LProj := CursorProject;
        if LProj < 0 then
          Exit(0);   { 无项目：不吞键、零 effect }
        if FTreeProjects[LProj].Collapsed then
        begin
          { 折叠态：← 无操作、→ 展开（翻转即展开） }
          if AEv.Code = kcLeft then
          begin
            AHandled := True;
            Exit(0);
          end;
        end
        else
        begin
          { 展开态：← 折叠、→ 无操作 }
          if AEv.Code = kcRight then
          begin
            AHandled := True;
            Exit(0);
          end;
        end;
        AHandled := True;
        Result := ApplyMsg(TuiMsgTreeToggleProject(FTreeProjects[LProj].Key),
          AEffects);
        { 重算与效果数无关：折叠动作自此会带一条 efTreeFoldSave（S45b），
          拿「零效果」当「状态没变」的判据会让树不刷新。 }
        FTreeProjects := TreeBuildProjects(FTreeSessions,
          FState^.Tree.Collapsed);
        FollowVisible;
        Exit;
      end;
    troIgnore:
      Exit(0);
  end;
end;

function TTreeCtl.KeyOp(ACompletionOpen: Boolean; const AEv: TKeyEvent;
  out AEffects: array of TTuiEffect; out AHandled: Boolean): Integer;
var
  LSlash: Boolean;

  function IsDrawerToggle: Boolean;
  begin
    Result := (AEv.Code = kcChar) and (AEv.Modifiers = [kmCtrl]) and
      ((AEv.Ch = Ord('b')) or (AEv.Ch = Ord('B')));
  end;

begin
  { 审查批次1 medium（2026-11-28）：**Result 必须初始化**（同 SearchKeyOp/
    NavKeyOp 的理由：本方法是公开接口，声称返回 effect 条数，而
    pass-through 路径会走到末尾不写 Result）。 }
  Result := 0;
  { L4 抽屉键路（Tree rect 为空时才有意义；宽屏 Ctrl+B 落后续键路，
    不吞编辑器 readline 键）。开时：搜索段先行（聚焦中 Esc 先退聚焦），
    随后 Esc 关 / Tab 环内吞 / Ctrl+B 关，其余走树搜索/导航（强制 active，
    光标即 reducer 同一个 Tree.Sel）；Enter 成功恢复即顺手关。 }
  if FDrawerOpen then
  begin
    LSlash := FState^.Mode = tmSlashMenu;
    Result := SearchKeyOp(LSlash, ACompletionOpen, AEv, AEffects, AHandled);
    if AHandled then
      Exit;
    if (AEv.Code = kcEsc) and (AEv.Modifiers = []) then
    begin
      FDrawerOpen := False;
      FDrawerRect := Default(TRect);
      AHandled := True;
      Exit(0);
    end;
    if AEv.Code in [kcTab, kcBackTab] then
    begin
      AHandled := True;
      Exit(0);
    end;
    if IsDrawerToggle then
    begin
      FDrawerOpen := False;
      FDrawerRect := Default(TRect);
      AHandled := True;
      Exit(0);
    end;
    Result := NavKeyOp(LSlash, ACompletionOpen, AEv, AEffects, AHandled);
    if AHandled and (AEv.Code = kcEnter) and (AEv.Modifiers = []) and
      (Result > 0) then
    begin
      FDrawerOpen := False;
      FDrawerRect := Default(TRect);
    end;
    Exit;
  end;
  if IsDrawerToggle and (FTreeRect.Width = 0) then
  begin
    FDrawerOpen := True;
    AHandled := True;
    Exit(0);
  end;
  LSlash := FState^.Mode = tmSlashMenu;
  Result := SearchKeyOp(LSlash, ACompletionOpen, AEv, AEffects, AHandled);
  if AHandled then
    Exit;
  Result := NavKeyOp(LSlash, ACompletionOpen, AEv, AEffects, AHandled);
end;

{ ── 鼠标域 ──────────────────────────────────────────────────────────── }

{ 左树鼠标处理（带内整体消费）：决策单源 SessionTreeMouseOp（纯），执行
  面只做四件事——落 hover、按窄口发 effect、动视口 Top、标记重渲。 }
function TTreeCtl.ApplyMouse(AKind: TMouseEventKind; AButton: TMouseButton;
  AX, AY: Integer; out AEffects: array of TTuiEffect): Boolean;
var
  LHit: TTreeHit;
  LIsCurrent: Boolean;
  LRegion: TSessionScrollRegion;
  LTrack: TRect;
  LOp: TSessionTreeMouseOp;
  LVisH, LTotal, LTop0, LLines: Integer;

  function HitAt: TTreeHit;
  begin
    Result := TreeHitTest(FTreeProjects, FTreeSessions, FTreeTop, LVisH,
      AX - FTreeRect.X, AY - FTreeRect.Y, FTreeRect.Width,
      (LVisH >= 1) and (LTotal > LVisH));
  end;

begin
  LVisH := VisRows;
  LTotal := TreeRowsTotal(FTreeProjects, FTreeSessions);
  LHit := HitAt;
  LIsCurrent := False;
  if (LHit.Kind = thkSession) and (LHit.Session >= 0) and
    (LHit.Session <= System.High(FTreeSessions)) then
    LIsCurrent := FTreeSessions[LHit.Session].Id = FTreeCurrentId;
  LOp := SessionTreeMouseOp(True, AKind, AButton, LHit, FTreeHit, LIsCurrent);
  { 拖拽/释放：树滚动条拖拽态在本侧持有（锚 grok 拖拽标志在 pane 侧）；
    另：带内别处按下即终止僵死拖拽（终端合并/SSH 丢 Up 的自愈）。 }
  if AKind = mkUp then
  begin
    FTreeScroll.Drag := False;
    FTreeScroll.DragHit := shNone;
  end
  else if (AKind = mkDown) and (LHit.Kind <> thkScrollTrack) then
  begin
    FTreeScroll.Drag := False;
    FTreeScroll.DragHit := shNone;
  end;
  { 带内按内容面（会话行/项目头/[+]）= 在树上动手，不是改过滤串 → 退出
    搜索焦点（键盘交回树/composer）。点搜索框本身不退出（ttmSearchFocus
    幂等）。 }
  if (AKind = mkDown) and (LHit.Kind <> thkSearch) then
    FTreeSearch := False;
  if (AKind = mkDrag) and FTreeScroll.Drag then
  begin
    if ScrollRegion(LRegion) then
    begin
      LTrack := ScrollbarTrack;
      FTreeTop := TreeClampTop(Integer(FScrollCtrl.OffsetFromDragY(LRegion,
        LTrack, AY)), LTotal, LVisH);
      FTreeHit := HitAt;   { 拖动后 hover 跟到指针下的新行 }
      Exit(True);
    end;
  end;
  FTreeHit := LHit;   { hover 落账（含移出带外 → thkNone 清空） }
  Result := False;
  case LOp of
    ttmHover:
      Result := True;
    ttmResume:
      begin
        ApplyMsg(TuiMsgTreeSelAt(LHit.Session), AEffects);
        FollowVisible;
        Result := True;
        SessionInputEmitTreeResume(FTreeSessions[LHit.Session].Id, AEffects);
      end;
    ttmToggleProject:
      begin
        if (LHit.Project < 0) or
          (LHit.Project > System.High(FTreeProjects)) then
          Exit;
        { 效果出到调用方的 AEffects：S45b 的 efTreeFoldSave 要经此回主
          循环落盘，鼠标折叠才留得下。 }
        ApplyMsg(TuiMsgTreeToggleProject(FTreeProjects[LHit.Project].Key),
          AEffects);
        FTreeProjects := TreeBuildProjects(FTreeSessions,
          FState^.Tree.Collapsed);
        FollowVisible;
        Result := True;
      end;
    ttmNewSession:
      Result := SessionInputEmitTreeNew(AEffects) > 0;
    ttmSearchFocus:
      begin
        { 点搜索框 = 激活输入（键盘此后归搜索域；焦点不进 Tab 循环，
          Esc/Enter 退出，见 SessionTreeSearchKeyOp）}
        FTreeSearch := True;
        Result := True;
      end;
    ttmScrollUp, ttmScrollDown:
      begin
        LTop0 := FTreeTop;
        LLines := TreeWheelLines(FState^.ScrollWheelLines, LVisH);
        if LOp = ttmScrollDown then
          FTreeTop := TreeClampTop(FTreeTop + LLines, LTotal, LVisH)
        else
          FTreeTop := TreeClampTop(FTreeTop - LLines, LTotal, LVisH);
        { 行在静止指针下移动 → hover 必须按指针重解（grok
          queue_pane::update_row_hover 明确要求，否则高亮留在旧行） }
        FTreeHit := HitAt;
        Result := (FTreeTop <> LTop0) or not TreeHitEq(FTreeHit, LHit);
      end;
    ttmTrackDown:
      begin
        if not ScrollRegion(LRegion) then
          Exit;
        LTrack := ScrollbarTrack;
        FTreeScroll.DragHit := FScrollCtrl.Hit(LRegion, LTrack, AY);
        if FTreeScroll.DragHit = shThumb then
          FTreeScroll.Drag := True
        else if FTreeScroll.DragHit = shAbove then
          FTreeTop := TreeClampTop(FTreeTop - LVisH, LTotal, LVisH)
        else if FTreeScroll.DragHit = shBelow then
          FTreeTop := TreeClampTop(FTreeTop + LVisH, LTotal, LVisH);
        Result := FTreeScroll.DragHit <> shNone;
      end;
  else
    Result := False;
  end;
end;

{ ── 渲染面 ──────────────────────────────────────────────────────────── }

procedure TTreeCtl.Render(ABuf: TBuffer; const ALayout: TSessionLayout);
begin
  { 逐帧落账（含隐藏分支）：缩窄终端后键路/视口判据立即回到无树语义，
    不留上一帧宽屏的 rect。 }
  FTreeRect := ALayout.Tree;
  if ALayout.Tree.Width = 0 then
  begin
    { 树退场（缩窄终端）清 hover + 退搜索焦点，避免下一帧宽屏时残留高亮、
      或树不在场却仍吞键盘。
      审查批次1 medium（2026-11-28）：**抽屉开时不得退搜索焦点**——注释本就
      这么写，但旧代码无条件 `FTreeSearch := False`。而抽屉打开时树宽必然为 0
      ⇒ Ctrl+F 设的 FTreeSearch=True 在**下一帧 Render 就被清掉**，抽屉里的
      搜索框永远进不了聚焦态、键入继续落 composer，用户在窄屏抽屉里**无法
      过滤会话**。现仅在非抽屉时清搜索态（hover 仍无条件清）。 }
    FTreeHit := Default(TTreeHit);
    if not FDrawerOpen then
      FTreeSearch := False;
    Exit;
  end;
  { 宽屏回内联：抽屉自动关（覆盖层只在窄屏有意义；状态不进 reducer，
    与视口同帧自愈）。 }
  if FDrawerOpen then
  begin
    FDrawerOpen := False;
    FDrawerRect := Default(TRect);
  end;
  if VisRows < 1 then
    Exit;
  { 视口跟随纯面（选中出窗即平移；几何委托 sessiontree 纯函数） }
  FollowVisible;
  { hover 命中面与渲染共用同一份 FTreeHit（事件时算、此处画） }
  TreeRenderPanel(ABuf, ALayout.Tree, FTreeProjects, FTreeSessions,
    FState^.Tree.Filter, FState^.Tree.Sel, FTreeTop, FTreeHit, FTreeSearch,
    FTheme);
end;

end.
