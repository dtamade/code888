{ S45f —— 节点操作模态控制器（组合面）：S22 对话模态的**动作编排面**。
  归属：从 `code888.tui.session` 搬出的**模态整块**——子树根定位与动作数、
  失败工具定位、S43 子树搜索（命中缓存 / 选中 / 跳转）、S44 对话对比
  （候选重建 / 差异计算 / 结果跳转）、模态载荷（块拼接 / Markdown）、
  mermaid 命中 latch、单击根块入口（开模态 / 折叠切换 / 复制 affordance）、
  Alt+↑/↓ 根级导航、模态动作消息派发与覆盖层渲染。

  持有什么：两件**模态派生缓存**（FCache 搜索命中 / 对比候选 / 对比记录 /
    统计四件同生共灭；FHit 上一帧 mermaid/节点命中 latch）——它们不进
    reducer（快照派生、随帧自愈）。
  不持有什么：reducer 状态（在 `FState`，模态域 `Modal` 只读借用）；只读
    投影源 FModel 与渲染器 FRenderer（类实例借用）；响应树 FTree（**record
    按指针借**——SetSnapshot 每帧整体重投影，按值拷会永远停在旧树）；主题
    FTheme（构造期一次性传值，主题不可变）；视口 FViewport（**record 按
    指针借**——SessionViewFrameRender 每帧经 var 形参重写）与主列左缘
    FMainX（布局面产出，按指针借）；以及四条跨关注点调用（视口首行查询 /
    消息派发 / 剪贴板发射 / 折叠切换）——按 `of object` 回调窄口注入，
    本单元只发调用，不持有对方状态。

  纯度：根定位 / 动作数 / 命中构造 / 跳转行 / 差异计算 / 候选构造 / 单击
    命中 / 动作派发 / 覆盖层渲染的决策单源在
    `code888.tui.session.export`、`code888.tui.session.view.modal` / `.hover` /
    `.confirm`、
    `code888.tui.session.state` 与 `code888.tui.tree`——本单元只执行、
    只编排。
}
unit code888.tui.session.nodemodal;

interface

uses
  nextpas.core.base,
  nextpas.core.tui.base,
  nextpas.core.tui.buffer,
  nextpas.core.tui.event,
  code888.tui.app,
  code888.tui.port,
  code888.tui.theme,
  code888.tui.layout,
  code888.tui.tree,
  code888.tui.session.state,
  code888.tui.session.export,
  code888.tui.session.view.fold,
  code888.tui.session.view.hover,
  code888.tui.session.view.modal,
  code888.tui.render,
  code888.tui.scrollback.model;

type
  TSessionModel = code888.tui.scrollback.model.TScrollbackModel;
  TSessionRenderer = code888.tui.render.TScrollbackRenderer;
  TSessionResponseTree = code888.tui.tree.TResponseTree;
  TSessionTheme = code888.tui.theme.TTuiTheme;


type
  TSessionLayout = code888.tui.layout.TTuiLayout;
  PTuiState = ^TTuiState;
  PTSessionResponseTree = ^TSessionResponseTree;
  PTSessionViewport = ^TSessionViewport;
  TSessionDiffStats = code888.tui.tree.TuiDiffStats;
  { 视口首行纯查询（单击根块入口的装配参数；随视口高度取参） }
  TViewRow0Fn = function(AHeight: Integer): Int64 of object;
  { 视口首行所在块索引（跟随/导航面；Alt+↑/↓ 根级导航取当前根用） }
  TBlockIndexAtRow0Fn = function: Integer of object;
  { 消息派发（reducer 面；模态开合与滚动跳转统一走本窄口，时标由会话侧
    的 ScrollNowSec 单源给出，本单元不自行推算） }
  TDispatchMsgFn = function(const AMsg: TTuiMsg;
    out AEffects: array of TTuiEffect): Integer of object;
  { 裸 reducer 派发（动作派发面）。必须与 TDispatchMsgFn 分开注入：
    动作派发把 taModalAction 交回会话的装配派发，而那条路会再经
    @MsgModalCb 回到本单元——两条口混同即成无限递归（实测段错误）。 }
  TDispatchRawFn = function(const AMsg: TTuiMsg;
    out AEffects: array of TTuiEffect): Integer of object;
  { 剪贴板发射（剪贴片面；模态复制动作与 affordance 命中共用） }
  TCopyTextFn = procedure(const AText: string) of object;
  { 折叠切换（折叠面；affordance 未命中时切整图折叠，模态面不持折叠策略） }
  TToggleFoldFn = procedure(const ASource: string) of object;
  { 根块折叠切换（折叠面；单击命中折叠摘要行时展开，返回切换后折叠态） }
  TFoldRootFn = function(AId: string): Boolean of object;

  { T9 全局会话内容搜索（状态机面；触发与展示在 TUI，全量表经门面单快照
    内存过滤，真源不动。渲染/键路不接：接入点由后续装配（PhaseText +
    Visible 纯面），本刀锁定状态机 + 门测；类侧仅持 FGlobalSearch 状态）。 }
  TGlobalSearchPhase = (gsEmpty, gsLoading, gsDone, gsError);
  TGlobalSearchHits = array of Integer;
  TGlobalSearchState = record
    Query: string;
    Hits: TGlobalSearchHits;
    Sel: Integer;
    Phase: TGlobalSearchPhase;
    ErrMsg: string;
  end;

const
  { U1 防抖沿 T5 口径：与 complete.pas TUI_COMPLETE_SUBSTRING_DEBOUNCE_MS=50 同值 }
  kGlobalSearchDebounceMs = 50;

function GlobalSearchInit: TGlobalSearchState;
procedure GlobalSearchSetQuery(var S: TGlobalSearchState; const AQuery: string);
procedure GlobalSearchDone(var S: TGlobalSearchState;
  const AIds: array of Integer);
procedure GlobalSearchFail(var S: TGlobalSearchState; const AErr: string);
procedure GlobalSearchSelMove(var S: TGlobalSearchState; ADelta: Integer);
function GlobalSearchVisible(const S: TGlobalSearchState;
  AMax: Integer): TGlobalSearchHits;
function GlobalSearchVisibleRows(AAreaH: Integer; ADefault: Integer = 6): Integer;
function GlobalSearchPhaseText(const S: TGlobalSearchState): string;
function GlobalSearchFallback(const AMessages: array of string;
  const AQuery: string): TGlobalSearchHits;
function GlobalSearchFetchIds(const AHome, AWorkspaceKey,
  AQuery: string): TGlobalSearchHits;
{ U1 取数装配：按 S.Query 调 FetchIds，命中>0 则 Done，否则 Fallback 全量扫后
  Done（空亦 Done 由展示面画空态；空查询保持 gsEmpty 不进取数） }
procedure GlobalSearchRun(var S: TGlobalSearchState; const AHome,
  AWorkspaceKey: string; const AMessages: array of string);
{ G17 会话级 hits→树节点映射纯函数：范围过滤 [0,ANodeCount) 保序；
  nil/空/ANodeCount<=0 即空；不扫目录、不碰树/模型，只认计数 }
function GlobalSearchMapToNodes(const AHits: TGlobalSearchHits;
  ANodeCount: Integer): TGlobalSearchHits;
{ G17 跳转目标纯函数：取 Hits[Sel] 原值再做范围复核（所见即所跳；
  高亮项落视图外即 -1 不跳，不钳到其他节点；-1 = 不跳）。
  替换旧钳尾语义（见补刀 B-D1：展示窗切 Hits 原数组，钳尾会跳到非高亮项）。 }
function GlobalSearchJumpNode(const AHits: TGlobalSearchHits; ASel,
  ANodeCount: Integer): Integer;
{ G17 显式无结果态纯面：非 gsDone 委托 PhaseText；Done+空委托（无匹配）；
  Done+非空但映射空即显式视图外文本（非静默，仍零 effect 不滚动）；
  映射非空委托（N 个匹配） }
function GlobalSearchPhaseTextMapped(const S: TGlobalSearchState;
  ANodeCount: Integer): string;

type
  TNodeModalCtl = class
  public
    constructor Create(AState: PTuiState; ATree: PTSessionResponseTree;
      AModel: TSessionModel; ARenderer: TSessionRenderer;
      const ATheme: TSessionTheme; AViewport: PTSessionViewport;
      AMainX: PInteger; AViewRow0: TViewRow0Fn; ABlockIndex0: TBlockIndexAtRow0Fn;
      ADispatch: TDispatchMsgFn; ADispatchRaw: TDispatchRawFn;
      ACopyText: TCopyTextFn;
      AToggleFold: TToggleFoldFn; AFoldRoot: TFoldRootFn);
    destructor Destroy; override;

    { S22 模态开合与根定位 }
    function ModalOpenRoot(const AId: string): Boolean;
    function ModalSel: Integer;
    function ModalNodes: Integer;
    function RootNode: Integer;
    function ActCount: Integer;

    { S39 失败工具定位 / Alt+↑/↓ 根级导航 }
    procedure JumpToFail(out AEffects: array of TTuiEffect);
    function NavigateRoot(ADelta: Integer;
      out AEffects: array of TTuiEffect): Integer;

    { S43 子树搜索 }
    procedure RebuildSearchHits;
    function SearchCount: Integer;
    function SearchHits(out V: array of Integer): Integer;
    function SearchSelIndex: Integer;
    procedure SearchJump(out AEffects: array of TTuiEffect);

    { T9 全局搜索状态机（薄透传；渲染/键路由调用方既有模态通道复用，
      本刀不接；展示接入点见 GlobalSearchPhaseText/GlobalSearchVisible 纯面） }
    procedure GlobalSearchOpen(const AQuery: string);
    procedure GlobalSearchClose;
    procedure GlobalSearchFinish(const AIds: array of Integer);
    procedure GlobalSearchError(const AErr: string);
    procedure GlobalSearchMove(ADelta: Integer);
    function GlobalSearchState: TGlobalSearchState;
    { U1 取数薄包装：按当前 Query 跑 GlobalSearchRun（空查询 no-op） }
    procedure GlobalSearchRunQuery(const AHome, AWorkspaceKey: string;
      const AMessages: array of string);
    { U1 跳转：gsDone 且 Sel 合法时经 FDispatch 滚到命中行；hits 为会话/
      消息位置非节点号，仅落入树节点范围才跳，否则诚实 no-op 不硬跳 }
    procedure GlobalSearchJumpToSel(out AEffects: array of TTuiEffect);

    { 设置展示态（HelpRows 装配：Ctrl+, 开关，Esc 关；与搜索态正交，
      状态放本类不进 session.state） }
    procedure SettingsOpen;
    procedure SettingsClose;
    procedure SettingsToggle;
    function SettingsIsOpen: Boolean;

    { S44 对话对比 }
    procedure RebuildDiffTarget;
    procedure DiffJump(out AEffects: array of TTuiEffect);
    function DiffCandidateCount: Integer;
    function DiffCandidates(out V: array of Integer): Integer;
    function DiffSelIndex: Integer;
    function DiffItemCount: Integer;
    function DiffStatsGetter: TSessionDiffStats;
    function DiffResSelIndex: Integer;

    { 模态载荷（块拼接 / Markdown / 上一帧命中 latch） }
    function CopyPayload: AnsiString;
    function ExportPayload: AnsiString;
    function MermaidPayload: string;
    function NodePayload: string;

    { S22 单击根块入口（开模态 / 折叠切换 / affordance 复制） }
    procedure ActionAtRow(AX, AY: Integer);

    { 模态动作消息派发（ApplyMsg 的 @MsgModalCb 落点） }
    function MsgModalCb(const AMsg: TTuiMsg;
      out AEffects: array of TTuiEffect): Integer;

    { 模态覆盖层渲染（帧装配的 overlay 段） }
    procedure RenderOverlay(ABuf: TBuffer; const ALayout: TSessionLayout);

    { ApplyEvent 键路直读的三件派生计数/清零（不新增 public 面） }
    function CacheSearchCount: Integer;
    function CacheDiffCandsCount: Integer;
    function CacheDiffItemsCount: Integer;
    procedure ClearSearchHits;
    procedure ClearDiffCache;
  private
    FState: PTuiState;
    FTree: PTSessionResponseTree;
    FModel: TSessionModel;
    FRenderer: TSessionRenderer;
    FTheme: TSessionTheme;
    FViewport: PTSessionViewport;
    PMainX: PInteger;
    FViewRow0: TViewRow0Fn;
    FBlockIndex0: TBlockIndexAtRow0Fn;
    FDispatch: TDispatchMsgFn;
    FDispatchRaw: TDispatchRawFn;
    FCopyText: TCopyTextFn;
    FToggleFold: TToggleFoldFn;
    FFoldRoot: TFoldRootFn;
    FCache: TSessionModalCache;
    FHit: TSessionModalHit;
    FGlobalSearch: TGlobalSearchState;
    FSettingsOpen: Boolean;

  public
    { 单击根查询三回调（view ClickAction 装配注入；原为会话的 public 面，
      此处只转调同一纯面，供主类转发保形） }
    function ClickRoot(ABlock: Integer): Integer;
    function ClickRootId(ARoot: Integer): string;
    function ClickFolded(const AId: string): Boolean;
    { 动作派发两条子回调（view ModalActionDispatch 注入） }
    procedure CloseScroll(ARoot: Integer);
    procedure DiffCands(ARoot: Integer);
  end;

implementation

uses
  nextpas.core.tui.style,
  nextpas.core.text.conv,
  code888.session,
  code888.tui.filepane,
  code888.tui.settings;

constructor TNodeModalCtl.Create(AState: PTuiState;
  ATree: PTSessionResponseTree; AModel: TSessionModel;
  ARenderer: TSessionRenderer; const ATheme: TSessionTheme;
  AViewport: PTSessionViewport; AMainX: PInteger; AViewRow0: TViewRow0Fn;
  ABlockIndex0: TBlockIndexAtRow0Fn; ADispatch: TDispatchMsgFn;
  ADispatchRaw: TDispatchRawFn; ACopyText: TCopyTextFn;
  AToggleFold: TToggleFoldFn; AFoldRoot: TFoldRootFn);
begin
  inherited Create;
  FState := AState;
  FTree := ATree;
  FModel := AModel;
  FRenderer := ARenderer;
  FTheme := ATheme;
  FViewport := AViewport;
  PMainX := AMainX;
  FViewRow0 := AViewRow0;
  FBlockIndex0 := ABlockIndex0;
  FDispatch := ADispatch;
  FDispatchRaw := ADispatchRaw;
  FCopyText := ACopyText;
  FToggleFold := AToggleFold;
  FFoldRoot := AFoldRoot;
  SessionModalCacheInit(FCache);
  SessionModalHitInit(FHit);
  FGlobalSearch := GlobalSearchInit;
end;

destructor TNodeModalCtl.Destroy;
begin
  inherited Destroy;
end;

function TNodeModalCtl.ModalOpenRoot(const AId: string): Boolean;
var
  LI: Integer;
  Fx: array[0..3] of TTuiEffect;
begin
  Result := False;
  for LI := 0 to System.Length(FTree^.Nodes) - 1 do
    if (FTree^.Nodes[LI].Kind = rkRoot) and
      (FTree^.Nodes[LI].Id = AId) then
    begin
      FDispatch(TuiMsgModalOpen(AId), Fx);
      Exit(True);
    end;
end;

function TNodeModalCtl.ModalSel: Integer;
begin
  Result := FState^.Modal.Sel;
end;

{ 模态子树节点数（测试/渲染用） }
function TNodeModalCtl.ModalNodes: Integer;
var
  LRoot: Integer;
  LEmpty: array of Integer;
begin
  Result := 0;
  LRoot := RootNode;
  if LRoot < 0 then
    Exit;
  LEmpty := nil;
  Result := FTree^.SubtreeOf(LRoot, LEmpty);
end;

{ 子树根定位单源见 code888.tui.session.export；本方法薄转发保门测面。 }
function TNodeModalCtl.RootNode: Integer;
begin
  Result := SessionExportRootNode(FTree^, FState^.Modal.Root);
end;

{ S39/S44 模态动作数：无失败工具 → 尾部连续隐藏「locate ✗」；根数 <2 →
  再隐「diff」（动作栏无空洞；kModalActCount=7 全显）。
  计数单源见 session.export（SessionExportActCount 纯函数）。 }
function TNodeModalCtl.ActCount: Integer;
begin
  Result := SessionExportActCount(FTree^, FState^.Modal.Root,
    RootNode, kModalActCount);
end;

{ S39 定位子树首个失败工具：关模态 + 滚动到失败工具块首行 }
procedure TNodeModalCtl.JumpToFail(out AEffects: array of TTuiEffect);
var
  LNode: Integer;
  LRow: Int64;
begin
  LNode := FirstFailedTool(FTree^, RootNode);
  if LNode < 0 then
    Exit;
  { 跳转行单源见 session.export（ModalJumpRow 纯面；与搜索/对比跳转同源）。 }
  LRow := SessionExportModalJumpRow(FTree^, FModel, LNode);
  FDispatch(TuiMsgSimple(taModalClose), AEffects);
  FDispatch(TuiMsgScrollToRow(LRow), AEffects);
end;

{ S39 Alt+↑/↓ 根级树导航：以视口首行所在根为当前根，跳前一/后一根
  （边界不回绕；无根/越界 → 0） }
function TNodeModalCtl.NavigateRoot(ADelta: Integer;
  out AEffects: array of TTuiEffect): Integer;
var
  LCurBlock, LRootNode, LCurPos, LI, LTarget: Integer;
  LRow: Int64;
begin
  Result := 0;
  if FTree^.RootCount = 0 then
    Exit;
  LCurBlock := FBlockIndex0();
  if LCurBlock < 0 then
    Exit;
  LRootNode := FTree^.RootOf(LCurBlock);
  if LRootNode < 0 then
    Exit;
  { 根位查找单源见 session.state（LocateRoot 纯函数；-1 未命中）。 }
  LCurPos := SessionNavLocateRoot(FTree^.RootIndex, LRootNode);
  if LCurPos < 0 then
    Exit;
  LTarget := LCurPos + ADelta;
  if (LTarget < 0) or (LTarget >= FTree^.RootCount) then
    Exit;
  LRow := FModel.BlockStartRow(
    FTree^.Nodes[FTree^.RootIndex[LTarget]].BlockFirst);
  { B3a 附带：如实返回出队数（taScrollToRow 纯状态零 effect；此前硬编码 1
    致 loop 消费未填充 Fx——Alt+↑ 真机 EAccessViolation，门禁侥幸放行） }
  Result := FDispatch(TuiMsgScrollToRow(LRow), AEffects);
end;

{ S43 按当前查询重建命中缓存（查询/根变更后调用；无效根 → 清空）。
  命中构造单源见 session.export（SessionExportSearchHits 纯构造）；
  本方法仅持锁执行（整体赋回）。 }
procedure TNodeModalCtl.RebuildSearchHits;
begin
  FCache.SearchHits := SessionExportSearchHits(FTree^, RootNode,
    FState^.Modal.Search);
end;

{ S43 命中总数（缓存；测试/渲染计数） }
function TNodeModalCtl.SearchCount: Integer;
begin
  Result := System.Length(FCache.SearchHits);
end;

{ S43 命中下标拷贝（测试镜像；返回命中总数） }
function TNodeModalCtl.SearchHits(out V: array of Integer): Integer;
var
  LI: Integer;
begin
  for LI := 0 to System.Length(FCache.SearchHits) - 1 do
    if LI < System.Length(V) then
      V[LI] := FCache.SearchHits[LI];
  Result := System.Length(FCache.SearchHits);
end;

{ S43 选中索引 getter（测试） }
function TNodeModalCtl.SearchSelIndex: Integer;
begin
  Result := FState^.Modal.SearchSel;
end;

{ S43 搜索跳转（单键原子，同构 JumpToFail）：复位搜索态 → 关模态 → 滚动到
  命中节点块首行；零命中/空查询/游标越界 → no-op（零 effect）。
  节点挑选单源见 session.export（SearchJumpNode 纯挑选；-1 = 无）。 }
procedure TNodeModalCtl.SearchJump(out AEffects: array of TTuiEffect);
var
  LNode: Integer;
  LRow: Int64;
begin
  LNode := SessionExportSearchJumpNode(FCache.SearchHits, FState^.Modal.SearchSel);
  if LNode < 0 then
    Exit;
  { 跳转行单源见 session.export（ModalJumpRow 纯面：节点→块→首行）。 }
  LRow := SessionExportModalJumpRow(FTree^, FModel, LNode);
  { 搜索态复位单源见 session.state（SearchClose 纯面；与旧内联四赋值一致）。 }
  SessionModalSearchClose(FState^.Modal);
  FDispatch(TuiMsgSimple(taModalClose), AEffects);
  FDispatch(TuiMsgScrollToRow(LRow), AEffects);
end;

{ T9 全局搜索状态机纯面（数据源装配见 GlobalSearchFetchIds，经门面单快照
  内存过滤，真源不动；渲染/键路不接，接入点由后续装配，本刀锁定状态机）。
  位置有效性由 GlobalSearchJumpNode 原值范围复核保证，偏离即 -1 不跳，
  绝不错跳。 }
function GlobalSearchInit: TGlobalSearchState;
begin
  Result.Query := '';
  Result.Hits := nil;
  Result.Sel := 0;
  Result.Phase := gsEmpty;
  Result.ErrMsg := '';
end;

procedure GlobalSearchSetQuery(var S: TGlobalSearchState; const AQuery: string);
begin
  if Trim(AQuery) = '' then
  begin
    S := GlobalSearchInit;
    Exit;
  end;
  S.Query := AQuery;
  S.Hits := nil;
  S.Sel := 0;
  S.Phase := gsLoading;
  S.ErrMsg := '';
end;

procedure GlobalSearchDone(var S: TGlobalSearchState;
  const AIds: array of Integer);
var
  LI: Integer;
begin
  { 空 hits 仍 gsDone，由展示面画空态（见 GlobalSearchPhaseText）。 }
  System.SetLength(S.Hits, System.Length(AIds));
  for LI := 0 to System.Length(AIds) - 1 do
    S.Hits[LI] := AIds[LI];
  S.Sel := 0;
  S.Phase := gsDone;
  S.ErrMsg := '';
end;

procedure GlobalSearchFail(var S: TGlobalSearchState; const AErr: string);
begin
  S.Hits := nil;
  S.Sel := 0;
  S.Phase := gsError;
  S.ErrMsg := AErr;
end;

procedure GlobalSearchSelMove(var S: TGlobalSearchState; ADelta: Integer);
var
  LNew: Integer;
begin
  if (S.Phase <> gsDone) or (System.Length(S.Hits) = 0) then
    Exit;
  LNew := S.Sel + ADelta;
  if LNew < 0 then
    LNew := 0;
  if LNew > System.Length(S.Hits) - 1 then
    LNew := System.Length(S.Hits) - 1;
  S.Sel := LNew;
end;

function GlobalSearchVisible(const S: TGlobalSearchState;
  AMax: Integer): TGlobalSearchHits;
var
  LCount, LStart, LTake, LI: Integer;
begin
  Result := nil;
  { 可视上限与补全 picker 同口径：grok 三套补全下拉 MAX_VISIBLE_ROWS=6，
    本面默认亦按 6 行（调用方传 AMax；此处只切片不定值）。 }
  if (S.Phase <> gsDone) or (AMax <= 0) then
    Exit;
  LCount := System.Length(S.Hits);
  if LCount = 0 then
    Exit;
  LStart := S.Sel - AMax + 1;
  if LStart > LCount - AMax then
    LStart := LCount - AMax;
  if LStart < 0 then
    LStart := 0;
  LTake := LCount - LStart;
  if LTake > AMax then
    LTake := AMax;
  System.SetLength(Result, LTake);
  for LI := 0 to LTake - 1 do
    Result[LI] := S.Hits[LStart + LI];
end;

{ L4 视口驱动行数：缺省 ADefault 行（=6，grok MAX_VISIBLE_ROWS 同口径），
  高屏按可视区放大、矮屏收缩；行数/可视/滚动同一 (len,sel,area) 推导，
  此处只给行数，窗口切片仍走 GlobalSearchVisible。 }
function GlobalSearchVisibleRows(AAreaH: Integer; ADefault: Integer = 6): Integer;
begin
  if ADefault < 1 then
    ADefault := 1;
  if AAreaH <= 0 then
    Exit(ADefault);
  Result := AAreaH - 2;
  if Result < 1 then
    Result := 1;
  if Result > ADefault + 4 then
    Result := ADefault + 4;
  if Result > ADefault then
  begin
    if AAreaH >= 20 then
      { 高屏才放大，矮屏保持缺省 }
    else
      Result := ADefault;
  end;
end;

function GlobalSearchPhaseText(const S: TGlobalSearchState): string;
begin
  case S.Phase of
    gsEmpty:
      Result := '搜索会话内容 · 输入关键字';
    gsLoading:
      Result := '搜索中…';
    gsError:
      Result := '搜索失败：' + S.ErrMsg;
    gsDone:
      if System.Length(S.Hits) = 0 then
        Result := '无匹配 · 换个关键字'
      else
        Result := IntToStr(System.Length(S.Hits)) + ' 个匹配';
  end;
end;

function GlobalSearchFallback(const AMessages: array of string;
  const AQuery: string): TGlobalSearchHits;
var
  LNeedle: string;
  LCap, LI, N: Integer;
begin
  Result := nil;
  LNeedle := LowerCase(Trim(AQuery));
  if LNeedle = '' then
    Exit;
  LCap := FtsCapHits(System.Length(AMessages));
  N := 0;
  System.SetLength(Result, System.Length(AMessages));
  for LI := 0 to System.Length(AMessages) - 1 do
    if Pos(LNeedle, LowerCase(AMessages[LI])) > 0 then
    begin
      Result[N] := LI;
      N := N + 1;
      if N >= LCap then
        Break;
    end;
  System.SetLength(Result, N);
end;

{ 数据源装配（W2 单入口 + W7 单快照 + G17 跳转守卫：经门面 GlobalSearchSessionHits
  取全量表下标（门面内 ListSessions 单快照 + SessionIndexFind 同谓词内存过滤，
  不另读 index.json 派生缓存）；阈值未达即返回空数组由调用方回退
  GlobalSearchFallback 全量扫。hits 为全量表下标，会话→树映射未立前
  仅展示计数。位置有效性由 GlobalSearchJumpNode 原值范围复核保证，
  偏离即 -1 不跳，绝不错跳）。 }
function GlobalSearchFetchIds(const AHome, AWorkspaceKey,
  AQuery: string): TGlobalSearchHits;
var
  LFacade: TGlobalSearchSessionHits;
  LI: Integer;
begin
  Result := nil;
  LFacade := GlobalSearchSessionHits(AHome, AWorkspaceKey, AQuery);
  System.SetLength(Result, System.Length(LFacade));
  for LI := 0 to System.Length(LFacade) - 1 do
    Result[LI] := LFacade[LI];
end;

{ U1 取数装配（FetchIds 首个调用点）：索引命中>0 直接 Done，否则回退
  Fallback 全量扫后 Done；空查询保持 gsEmpty（与 SetQuery 空语义一致）。 }
procedure GlobalSearchRun(var S: TGlobalSearchState; const AHome,
  AWorkspaceKey: string; const AMessages: array of string);
var
  LIds, LBack: TGlobalSearchHits;
begin
  if Trim(S.Query) = '' then
  begin
    S := GlobalSearchInit;
    Exit;
  end;
  LIds := GlobalSearchFetchIds(AHome, AWorkspaceKey, S.Query);
  if System.Length(LIds) > 0 then
    GlobalSearchDone(S, LIds)
  else
  begin
    LBack := GlobalSearchFallback(AMessages, S.Query);
    GlobalSearchDone(S, LBack);
  end;
end;

procedure TNodeModalCtl.GlobalSearchRunQuery(const AHome, AWorkspaceKey: string;
  const AMessages: array of string);
begin
  GlobalSearchRun(FGlobalSearch, AHome, AWorkspaceKey, AMessages);
end;

{ G17 hits→树节点映射纯函数（保序范围过滤；只认计数，不持树/模型）。 }
function GlobalSearchMapToNodes(const AHits: TGlobalSearchHits;
  ANodeCount: Integer): TGlobalSearchHits;
var
  LI, N: Integer;
begin
  Result := nil;
  if ANodeCount <= 0 then
    Exit;
  N := 0;
  System.SetLength(Result, System.Length(AHits));
  for LI := 0 to System.Length(AHits) - 1 do
    if (AHits[LI] >= 0) and (AHits[LI] < ANodeCount) then
    begin
      Result[N] := AHits[LI];
      N := N + 1;
    end;
  System.SetLength(Result, N);
end;

{ G17 显式无结果态（非静默：Done+非空但全落视图外即诚实文本，仍零 effect）。 }
function GlobalSearchPhaseTextMapped(const S: TGlobalSearchState;
  ANodeCount: Integer): string;
var
  LMapped: TGlobalSearchHits;
begin
  if S.Phase <> gsDone then
    Exit(GlobalSearchPhaseText(S));
  if System.Length(S.Hits) = 0 then
    Exit(GlobalSearchPhaseText(S));
  LMapped := GlobalSearchMapToNodes(S.Hits, ANodeCount);
  if System.Length(LMapped) = 0 then
    Exit(IntToStr(System.Length(S.Hits)) + ' 个匹配 · 视图外无结果 · 换个关键字');
  Result := GlobalSearchPhaseText(S);
end;

{ G17 跳转目标：Hits[Sel] 原值 + 范围复核（所见即所跳；
  高亮项落视图外即 -1，绝不跳到非高亮项）。 }
function GlobalSearchJumpNode(const AHits: TGlobalSearchHits; ASel,
  ANodeCount: Integer): Integer;
begin
  Result := -1;
  if (ASel < 0) or (ASel >= System.Length(AHits)) then
    Exit;
  if ANodeCount <= 0 then
    Exit;
  if (AHits[ASel] < 0) or (AHits[ASel] >= ANodeCount) then
    Exit;
  Result := AHits[ASel];
end;

{ G17 跳转闭环：经 GlobalSearchJumpNode 取原值目标（映射空/坏块/树空/
  模型空/高亮落视图外一律显式无结果态（展示面 PhaseTextMapped 诚实文本），
  本跳转零 effect 不滚动；命中经 ModalJumpRow 同源行号滚动；
  绝不硬编码假跳转，绝不跳到非高亮项）。 }
procedure TNodeModalCtl.GlobalSearchJumpToSel(out AEffects: array of TTuiEffect);
var
  LNode: Integer;
  LRow: Int64;
  LMapped: TGlobalSearchHits;
begin
  if FGlobalSearch.Phase <> gsDone then
    Exit;
  if System.Length(FGlobalSearch.Hits) = 0 then
    Exit;
  if (FGlobalSearch.Sel < 0) or
    (FGlobalSearch.Sel >= System.Length(FGlobalSearch.Hits)) then
    Exit;
  if FTree = nil then
    Exit;
  LMapped := GlobalSearchMapToNodes(FGlobalSearch.Hits,
    System.Length(FTree^.Nodes));
  if System.Length(LMapped) = 0 then
    Exit;
  LNode := GlobalSearchJumpNode(FGlobalSearch.Hits, FGlobalSearch.Sel,
    System.Length(FTree^.Nodes));
  if LNode < 0 then
    Exit;
  if FTree^.Nodes[LNode].BlockFirst < 0 then
    Exit;
  if FModel = nil then
    Exit;
  LRow := SessionExportModalJumpRow(FTree^, FModel, LNode);
  if not Assigned(FDispatch) then
    Exit;
  FDispatch(TuiMsgScrollToRow(LRow), AEffects);
end;

procedure TNodeModalCtl.GlobalSearchOpen(const AQuery: string);
begin
  GlobalSearchSetQuery(FGlobalSearch, AQuery);
end;

procedure TNodeModalCtl.GlobalSearchClose;
begin
  FGlobalSearch := GlobalSearchInit;
end;

procedure TNodeModalCtl.GlobalSearchFinish(const AIds: array of Integer);
begin
  GlobalSearchDone(FGlobalSearch, AIds);
end;

procedure TNodeModalCtl.GlobalSearchError(const AErr: string);
begin
  GlobalSearchFail(FGlobalSearch, AErr);
end;

procedure TNodeModalCtl.GlobalSearchMove(ADelta: Integer);
begin
  GlobalSearchSelMove(FGlobalSearch, ADelta);
end;

function TNodeModalCtl.GlobalSearchState: TGlobalSearchState;
begin
  Result := FGlobalSearch;
end;

{ 设置展示态三薄方法 + 只读查询（仿 GlobalSearchOpen/Close 形状；
  类字段零初值即 False，构造期免显式复位） }
procedure TNodeModalCtl.SettingsOpen;
begin
  FSettingsOpen := True;
end;

procedure TNodeModalCtl.SettingsClose;
begin
  FSettingsOpen := False;
end;

procedure TNodeModalCtl.SettingsToggle;
begin
  FSettingsOpen := not FSettingsOpen;
end;

function TNodeModalCtl.SettingsIsOpen: Boolean;
begin
  Result := FSettingsOpen;
end;

{ S44 按候选选中算一次差异并进结果区：空候选/游标越界 → no-op 留在 picker；
  结果区记录选中回 0。差异计算单源见 session.export（整体赋回+统计落账）。 }
procedure TNodeModalCtl.RebuildDiffTarget;
var
  LTarget: Integer;
begin
  if System.Length(FCache.DiffCands) = 0 then
    Exit;
  LTarget := FState^.Modal.DiffSel;
  if (LTarget < 0) or (LTarget >= System.Length(FCache.DiffCands)) then
    Exit;
  FCache.DiffItems := SessionExportDiffItems(FTree^, RootNode,
    FCache.DiffCands[LTarget], FCache.DiffStats);
  { 进结果区单源见 session.state（DiffShowResult 纯面）。 }
  SessionModalDiffShowResult(FState^.Modal);
end;

{ S44 对比跳转（同构 SearchJump）：结果区选中差异步对应节点 → 复位对比态 →
  关模态 → 滚动到该节点块首行；无记录或无差异（全同）→ no-op（零 effect）。
  节点挑选单源见 session.export（DiffJumpNode 纯挑选；-1 = 无）。 }
procedure TNodeModalCtl.DiffJump(out AEffects: array of TTuiEffect);
var
  LNode: Integer;
  LRow: Int64;
begin
  LNode := SessionExportDiffJumpNode(FCache.DiffItems, FState^.Modal.DiffResSel,
    FCache.DiffStats.Dropped, FCache.DiffStats.Added);
  if LNode < 0 then
    Exit;
  { 跳转行单源见 session.export（ModalJumpRow 纯面）。 }
  LRow := SessionExportModalJumpRow(FTree^, FModel, LNode);
  { 对比态复位单源见 session.state（DiffClose 纯面；与旧内联五赋值一致；
    候选/记录缓存清零留此）。 }
  SessionModalDiffClose(FState^.Modal);
  System.SetLength(FCache.DiffCands, 0);
  System.SetLength(FCache.DiffItems, 0);
  FDispatch(TuiMsgSimple(taModalClose), AEffects);
  FDispatch(TuiMsgScrollToRow(LRow), AEffects);
end;

{ S44 候选数/候选拷贝/选中 getters（测试镜像；候选个数即长度） }
function TNodeModalCtl.DiffCandidateCount: Integer;
begin
  Result := System.Length(FCache.DiffCands);
end;

function TNodeModalCtl.DiffCandidates(out V: array of Integer): Integer;
var
  LI: Integer;
begin
  for LI := 0 to System.Length(FCache.DiffCands) - 1 do
    if LI < System.Length(V) then
      V[LI] := FCache.DiffCands[LI];
  Result := System.Length(FCache.DiffCands);
end;

function TNodeModalCtl.DiffSelIndex: Integer;
begin
  Result := FState^.Modal.DiffSel;
end;

function TNodeModalCtl.DiffItemCount: Integer;
begin
  Result := System.Length(FCache.DiffItems);
end;

function TNodeModalCtl.DiffStatsGetter: TSessionDiffStats;
begin
  Result := FCache.DiffStats;
end;

function TNodeModalCtl.DiffResSelIndex: Integer;
begin
  Result := FState^.Modal.DiffResSel;
end;

{ 块拼接/拷贝载荷单源见 code888.tui.session.export；本方法薄转发保门测面。 }
function TNodeModalCtl.CopyPayload: AnsiString;
begin
  Result := SessionExportCopyPayload(FTree^, FModel, RootNode);
end;

{ Markdown 导出载荷单源见 code888.tui.session.export；本方法薄转发保门测面。 }
function TNodeModalCtl.ExportPayload: AnsiString;
begin
  Result := SessionExportMarkdownPayload(FTree^, FModel, RootNode);
end;

{ 刀 37：mermaid affordance 命中源码（'' = 未命中；测试/复制共用） }
function TNodeModalCtl.MermaidPayload: string;
begin
  Result := FHit.MermaidSource;
end;

{ 刀 47：mermaid 节点单击命中的标签（'' = 未命中；测试/复制共用） }
function TNodeModalCtl.NodePayload: string;
begin
  Result := FHit.NodeLabel;
end;

function TNodeModalCtl.ClickRoot(ABlock: Integer): Integer;
begin
  Result := FTree^.RootOf(ABlock);
end;

function TNodeModalCtl.ClickRootId(ARoot: Integer): string;
begin
  Result := '';
  if (ARoot < 0) or (ARoot >= System.Length(FTree^.Nodes)) then
    Exit;
  Result := FTree^.Nodes[ARoot].Id;
end;

function TNodeModalCtl.ClickFolded(const AId: string): Boolean;
begin
  Result := SessionViewFoldContains(FState^.Fold.Tree, AId);
end;

{ 单击定位（AX/AY = 视口坐标）：mermaid affordance [Copy Source] →
  复制该图源码；根块 → 折叠摘要行展开 / 其余打开模态 }
procedure TNodeModalCtl.ActionAtRow(AX, AY: Integer);
var
  LMermaid, LFoldToggle, LNode, LRootOpen: string;
  LRootFolded, LClear: Boolean;
begin
  { 单击定位装配单源见 session.view（ClickAction 纯装配；根查询经三回调
    注入，与旧内联一致；AClear = 全 miss/kind 守卫退出亦清 latch）。 }
  case SessionViewClickAction(FViewRow0(FViewport^.H), FViewport^.H,
    FModel, FRenderer, AX, AY, @ClickRoot, @ClickRootId,
    @ClickFolded, LMermaid, LFoldToggle, LNode, LRootOpen,
    LRootFolded, LClear, PMainX^) of
    scaCopyMermaid:
      begin
        SessionModalHitSetMermaid(FHit, LMermaid);
        FCopyText(FHit.MermaidSource);
      end;
    scaAffordMiss:
      begin
        SessionModalHitClear(FHit);
        if LFoldToggle <> '' then
          FToggleFold(LFoldToggle);
      end;
    scaCopyNode:
      begin
        SessionModalHitSetNode(FHit, LNode);
        FCopyText(FHit.NodeLabel);
      end;
    scaAllMiss:
      begin
        SessionModalHitClear(FHit);
        if LRootFolded then
          FFoldRoot(LRootOpen)
        else
          ModalOpenRoot(LRootOpen);
      end;
    scaNone:
      begin
        { kind 守卫退出亦清载荷（旧先清后判）；纯定位失败无操作。 }
        if LClear then
          SessionModalHitClear(FHit);
      end;
  end;
end;

procedure TNodeModalCtl.CloseScroll(ARoot: Integer);
var
  Fx: array[0..3] of TTuiEffect;
  LNode: Integer;
  LRow: Int64;
begin
  LNode := FirstFailedTool(FTree^, ARoot);
  if LNode < 0 then
    Exit;
  LRow := SessionExportModalJumpRow(FTree^, FModel, LNode);
  FDispatch(TuiMsgSimple(taModalClose), Fx);
  FDispatch(TuiMsgScrollToRow(LRow), Fx);
end;

procedure TNodeModalCtl.DiffCands(ARoot: Integer);
begin
  SessionExportDiffCands(FTree^, ARoot, FCache.DiffCands, FState^.Modal.DiffSel);
end;

function TNodeModalCtl.MsgModalCb(const AMsg: TTuiMsg;
  out AEffects: array of TTuiEffect): Integer;
begin
  Result := SessionViewModalActionDispatch(FState^.Modal.Sel, ActCount,
    CopyPayload, ExportPayload, RootNode,
    FCopyText, @CloseScroll, FDispatchRaw,
    @DiffCands, AMsg, AEffects);
end;

{ S22 对话模态（TREE.md §3.2）：子树节点摘要 + 动作栏；覆盖层绘制，
  输入在 ApplyEvent 拦截（↑↓/Enter/Esc）。数据全部来自 FTree（零计算）。
  U1 追加：Phase<>gsEmpty 时在模态覆盖层后追加一行 PhaseText（首命中可选），
  行位取 Scrollback 底上一行（模态盒底与 Bottom 间 1 行空隙，不重叠）。 }
procedure TNodeModalCtl.RenderOverlay(ABuf: TBuffer;
  const ALayout: TSessionLayout);
var
  LText: string;
  LVis: TGlobalSearchHits;
  LX, LY, LContentW: Integer;
  LRows: TSettingsHelpRows;
  LFileRows: TStringArray;
  LShow, LI, LRowY: Integer;
begin
  { 整块单源见 session.view（ModalRender 纯编排；与旧内联逐字节一致；
    根下标与动作数经 export 现解，与旧 RootNode/ActCount 同源）。 }
  if (FState <> nil) and (FTree <> nil) then
    SessionViewModalRender(ABuf, ALayout, FState^.Modal, FCache,
      FTree^, FModel, FTheme);
  if (FGlobalSearch.Phase = gsEmpty) and (not FSettingsOpen) then
    Exit;
  LX := Integer(ALayout.Scrollback.X) + 1;
  LY := Integer(ALayout.Scrollback.Bottom) - 1;
  if LY < Integer(ALayout.Scrollback.Y) then
    Exit;
  if (LX < 0) or (LY < 0) or (LX >= ABuf.Width) or (LY >= ABuf.Height) then
    Exit;
  LContentW := Integer(ALayout.Scrollback.Width) - 2;
  if LX + LContentW > ABuf.Width then
    LContentW := ABuf.Width - LX;
  if LContentW < 1 then
    Exit;
  if FGlobalSearch.Phase <> gsEmpty then
  begin
    if (FTree <> nil) then
      LText := GlobalSearchPhaseTextMapped(FGlobalSearch,
        System.Length(FTree^.Nodes))
    else
      LText := GlobalSearchPhaseText(FGlobalSearch);
    if FGlobalSearch.Phase = gsDone then
    begin
      { L4 视口驱动行数：可视上限随 Scrollback 高度走（缺省 6），与
        GlobalSearchVisibleRows 单源；硬编码 6 已收敛。 }
      LVis := GlobalSearchVisible(FGlobalSearch,
        GlobalSearchVisibleRows(Integer(ALayout.Scrollback.Height)));
      if System.Length(LVis) > 0 then
        LText := LText + ' · #' + IntToStr(LVis[0]);
    end;
    SessionViewModalPopupRow(ABuf, LX, LY, LText, LContentW, False, False,
      FTheme);
  end;
  if not FSettingsOpen then
    Exit;
  { 设置行：搜索行之上向上叠（底行让给搜索态；gsEmpty 时占底行），
    上限 8 + 超量一行省略号，上越界即停保 modal 盒。 }
  LRows := SettingsHelpRows(DefaultSettings);
  LShow := System.Length(LRows);
  if LShow > 8 then
    LShow := 8;
  for LI := 0 to LShow - 1 do
  begin
    if FGlobalSearch.Phase <> gsEmpty then
      LRowY := LY - 1 - LI
    else
      LRowY := LY - LI;
    if LRowY < Integer(ALayout.Scrollback.Y) then
      Break;
    if (LRowY < 0) or (LRowY >= ABuf.Height) then
      Continue;
    SessionViewModalPopupRow(ABuf, LX, LRowY, LRows[LI], LContentW,
      False, False, FTheme);
  end;
  if System.Length(LRows) > 8 then
  begin
    if FGlobalSearch.Phase <> gsEmpty then
      LRowY := LY - 1 - LShow
    else
      LRowY := LY - LShow;
    if (LRowY >= Integer(ALayout.Scrollback.Y)) and (LRowY >= 0) and
      (LRowY < ABuf.Height) then
      SessionViewModalPopupRow(ABuf, LX, LRowY, '…', LContentW,
        False, False, FTheme);
  end;
  { FM-I：文件窗帮助行接在设置行之上（同向上叠；上越界即停保 modal 盒）。 }
  LFileRows := FilePaneHelpRows;
  for LI := 0 to System.Length(LFileRows) - 1 do
  begin
    if FGlobalSearch.Phase <> gsEmpty then
      LRowY := LY - 1 - LShow - 1 - LI
    else
      LRowY := LY - LShow - 1 - LI;
    if LRowY < Integer(ALayout.Scrollback.Y) then
      Break;
    if (LRowY < 0) or (LRowY >= ABuf.Height) then
      Continue;
    SessionViewModalPopupRow(ABuf, LX, LRowY, LFileRows[LI], LContentW,
      False, False, FTheme);
  end;
end;

function TNodeModalCtl.CacheSearchCount: Integer;
begin
  Result := System.Length(FCache.SearchHits);
end;

function TNodeModalCtl.CacheDiffCandsCount: Integer;
begin
  Result := System.Length(FCache.DiffCands);
end;

function TNodeModalCtl.CacheDiffItemsCount: Integer;
begin
  Result := System.Length(FCache.DiffItems);
end;

procedure TNodeModalCtl.ClearSearchHits;
begin
  System.SetLength(FCache.SearchHits, 0);
end;

procedure TNodeModalCtl.ClearDiffCache;
begin
  System.SetLength(FCache.DiffCands, 0);
  System.SetLength(FCache.DiffItems, 0);
end;

end.
