unit code888.tui.session.state;

{**
 * t17a 会话状态核 facet（第一刀）。
 *
 * 会话瞬态与快照守卫的纯函数单源；TuiSession 仅持 guard 记录并薄委托，
 * 不新增状态语义。const 串/开放数组零拷贝只读；无资源持有，无异常抛出
 * （坏参收敛默认值，fail-closed）。
 *
 * 对照 grok-build 会话核（状态机 + 派生只读面）取窄口编排，拒其大而全
 * Store；对照 opencode dialog/session 纯派生取const入参风格。
 *}

{$mode objfpc}{$H+}

interface

uses
  code888.tui.session.confirm.types,

  nextpas.core.base,
  nextpas.core.tui.base,
  nextpas.core.tui.buffer,
  nextpas.core.text.builder,
  nextpas.core.text.utf8,   { 退格按码点（UTF8TrimLastChar 单源） }
  code888.session.core,
  code888.protocol,
  code888.runtime.retry,
  code888.tui.app,
  code888.tui.app.status,
  code888.tui.scrollback.types,
  code888.tui.tree.nav,
  code888.tui.session.view.seam;

type
  THoverTarget = code888.tui.session.view.seam.THoverTarget;


type
  { t16 stable-prefix 守卫快照（计数量化 + 首尾 Id + 会话 Id + 尾长 + 世代；
    与 TuiSession.FT16* 同构，值语义拷贝零堆）。 }
  TSessionSnapGuard = record
    MsgCount: Integer;
    SnapId: string;
    FirstId: string;
    LastId: string;
    ThinkLen: Integer;
    TextLen: Integer;
    Gen: Int64;
  end;
  { K83/K88/刀 50 状态行组装输入（值语义快照；串引用零拷贝）。
    Status/Items = 基础段集（slmOff 由调用方先判）；RetryNote 非空即前插；
    RetryRemainS >0 尾缀活倒数；CopyHint 非空且未过期最显著位前插；
    FollowNote 非空即尾缀（D2 双端跟随一致性：排队位/stale/取消归因，
    无信号即 '' 零扰动）。 }
  TSessionStatusPreview = record
    Status: TTuiStatusInfo;
    Items: TStatusLineItemArray;
    RetryNote: string;
    RetryRemainS: Integer;
    CopyHint: string;
    CopyHintUntil: Double;
    FollowNote: string;
    NowSec: Double;
    { R-B7：未解决失败的状态栏常驻 banner（无 TTL、不随视口滚走）。
      由 TuiSession.SetSnapshot 从响应树失败根生成；空 = 无失败、零扰动。
      与 CopyHint（NowSec<Until 过期）正交：本字段不受时间推进清除。 }
    FailureNote: string;
    { R-B52：项目层「待接受放宽规则」的常驻提示（无 TTL）。规则被静默
      剔除时用户完全看不出项目本想放宽 X，会误判成项目没配/工具坏了。
      由 TuiSession.SetProjectPendingNote 按待接受条数写入；接受/撤销后
      条数变化即重算（0 条 → ''，零扰动）。与 FailureNote 并列、同无 TTL。 }
    ProjectNote: string;
  end;
  { 刀 44/45/46/47 鼠标 hover 装配（值语义；mkMoved 更新，渲染高亮消费）。
    X/Y = 视口坐标（-1 = 无 hover）；TargetOrd = 命中目标序数（与会话
    THoverTarget Ord 1:1：0=htNone/1=htMermaidButton/2=htLink/
    3=htMermaidNode；切面只存序数，不命名枚举，消单元循环）；
    BtnRow = 上次实际加亮的按钮视口行（-1 = 无）；LinkIdx/NodeIdx =
    上次命中的链接/nodel下标（-1 = 无）；Nav = hover tick（-1 = 无）。 }
  TSessionHover = record
    X: Integer;
    Y: Integer;
    TargetOrd: Integer;
    BtnRow: Integer;
    LinkIdx: Integer;
    NodeIdx: Integer;
    Nav: Integer;
  end;

{ 守卫初值（无基线；首投影必全量，与会话构造时 FT16* 哨兵一致）。 }
procedure SessionSnapGuardInit(var AGuard: TSessionSnapGuard);
{ 字段桥（会话 FT16* 七字段 ↔ facet guard；值语义拷贝零堆）。 }
function SessionSnapGuardFromFields(AMsgCount: Integer; const ASnapId,
  AFirstId, ALastId: string; AThinkLen, ATextLen: Integer;
  AGen: Int64): TSessionSnapGuard;
{ 稳定前缀判定（计数 + 会话 Id + 首尾 Id；无内容全串比对，O(1)短串）。
  AHasSnap=False 恒假（首投影全量）。const 串零拷贝。 }
function SessionSnapHistoryStable(const AGuard: TSessionSnapGuard;
  AHasSnap: Boolean; ACount: Integer; const ASnapId, AFirstId,
  ALastId: string; AThinkLen, ATextLen: Integer): Boolean;
{ 守卫落账（成功投影后更新锚/尾长/世代；串赋值仅引用零拷贝）。 }
procedure SessionSnapGuardRemember(var AGuard: TSessionSnapGuard;
  ACount: Integer; const ASnapId, AFirstId, ALastId: string;
  AThinkLen, ATextLen: Integer; AGen: Int64);
type
  { K65/K66/t16 流式快照装配（值语义；SetSnapshot/UpdateStreamingTail 同生共灭）。
    Think/Text = 在飞部分思考/文本；HasSnap/LastSnap = 最近快照存档；
    Guard = stable-prefix 守卫；Fast/Full = 快慢路径计数（门测断言面）。 }
  TSessionStreamState = record
    Think: string;
    Text: string;
    HasSnap: Boolean;
    LastSnap: TSessionSnapshot;
    Guard: TSessionSnapGuard;
    Fast: Integer;
    Full: Integer;
  end;

{ 流式装配初值（无尾；无基线；计数归零；守卫哨兵 -1 首投影必全量）。 }
procedure SessionStreamInit(var AStream: TSessionStreamState);
{ 尾同长判定（双通道同长即稳态跳过；流式只增不改，同长改写由下次变长带回）。 }
function SessionStreamSameTail(const AStream: TSessionStreamState;
  const AThink, AText: string): Boolean;
{ 守卫落账（快照消息首尾 + 尾长 + 世代；串引用零拷贝）。 }
procedure SessionStreamRemember(var AStream: TSessionStreamState;
  const ASnap: TSessionSnapshot; AGen: Int64);
{ 稳定判定（计数 + 会话 Id + 首尾 Id + 尾长；无基线恒假）。 }
function SessionStreamStable(const AStream: TSessionStreamState;
  const ASnap: TSessionSnapshot): Boolean;
{ SetSnapshot 快跳（稳定 + 同世代 → 零重投影；免全串比对/重排/树重建）。 }
function SessionStreamFastPath(const AStream: TSessionStreamState;
  const ASnap: TSessionSnapshot; AGen: Int64): Boolean;
{ 流式快路径（同世代 + 史稳；覆盖前判定，旧尾长下史稳才真稳）。 }
function SessionStreamTailFast(const AStream: TSessionStreamState;
  AGen: Int64): Boolean;
{ 快照存档（整体落账 + 有基线；串引用零拷贝）。 }
procedure SessionStreamNoteSnap(var AStream: TSessionStreamState;
  const ASnap: TSessionSnapshot);
{ 尾覆盖（整体写入；串引用零拷贝）。 }
procedure SessionStreamSetTail(var AStream: TSessionStreamState;
  const AThink, AText: string);
{ 尾活跃（任一通道非空）。 }
function SessionStreamTailActive(const AStream: TSessionStreamState): Boolean;
{ K88 倒计时窗口衰减纯函数（快照窗长按 UI 单调钟折算剩余秒；负窗 clamp 0）。 }
function SessionRetryDecayS(ARemainMs0: Int64; const AAppliedSec,
  ANowSec: Double): Integer;
type
  { K88 倒计时装配态（值语义；串引用零拷贝）。
    Note = 快照派生态（'' = 无）；RemainMs0 = 快照窗长；AppliedSec =
    应用时刻（UI 单调钟）；LastS = 上帧已绘秒（-1 = 待首帧）；
    RemainS = 当前展示秒（预卷 + 推进）。 }
  TSessionRetryCountdown = record
    Note: string;
    RemainMs0: Int64;
    AppliedSec: Double;
    LastS: Integer;
    RemainS: Integer;
  end;

{ 倒计时装配初值（无 note；待首帧哨兵 -1 保证激活后首次推进必翻转）。 }
procedure SessionRetryCountdownInit(var AState: TSessionRetryCountdown);
{ 快照装配（note 换装 + 窗长/应用时刻入账 + 展示秒预卷 + 哨兵复位；
  空 note 清窗长；串引用零拷贝）。 }
procedure SessionRetryCountdownProject(var AState: TSessionRetryCountdown;
  const ANote: string; ARemainMs: Int64; ANowSec: Double);
{ 秒翻转推进（note 空恒假；翻转沿落账并返回 True，loop 置重渲依据）。 }
function SessionRetryCountdownTick(var AState: TSessionRetryCountdown;
  ANowSec: Double): Boolean;
{ 活动窗判定（note 非空且剩余秒 >0；loop cadence 武装判据）。 }
function SessionRetryCountdownActive(const AState: TSessionRetryCountdown): Boolean;
{ 刀 50 hint 过期判定（空 hint 恒假；到期即真，调用方清空一次）。 }
function SessionHintExpired(const AHint: string; ANowSec,
  AUntil: Double): Boolean; inline;
type
  { S13b 鼠标点选装配（值语义；按下连击/拖选会话/释放时间戳）。
  Count = 连击次数（同位 500ms 内递增）；LastMs = 上次释放时刻；
  DownPos/DownViewY = 按下逻辑位与视口行（释放单击判定用）；
  SelActive = 拖选会话中（down 置位，up 清零）。
  选区记录本身叶单元拥有，不入装配。 }
TSessionClick = record
  Count: Integer;
  LastMs: Int64;
  DownPos: TPosition;
  { 审查批次1 medium（2026-11-28）：**按下时的原始 buffer 列**。
    DownPos.X 是块内逻辑列（MouseToLogical 已减去主列偏移），而
    ModalActionAtRow 的 AX 契约是 buffer 列（SessionViewLocatePos 还会再减
    左树宽度）⇒ 复用 DownPos.X 会把列减两次：左树可见时变负、命中失败，
    单击用户根块既不开模态也不展开折叠摘要。此处独立保存原始列。 }
  DownBufX: Integer;
  DownViewY: Integer;
  SelActive: Boolean;
end;
{ S13b 点选装配初值（无连击；拖选关）。 }
procedure SessionClickInit(var AClick: TSessionClick);
{ S13b 按下落账（同位 500ms 内连击递增，否则复位 1；落按下位/行；
  返回连击数供调用方分支双击选词/三击选行/单击起选；拖选置位由调用方
  按分支语义执行——双击空白无词时不置位，与旧内联分支一致）。 }
function SessionClickDown(var AClick: TSessionClick; ANowMs: Int64;
  const APos: TPosition; AViewY: Integer): Integer;
{ S13b 释放落账（拖选清零 + 释放时刻入账；单击判定由调用方读装配）。 }
procedure SessionClickUp(var AClick: TSessionClick; ANowMs: Int64);
{ 刀 44 hover 装配初值（无 hover；记账全 -1，目标序 0=htNone）。 }
procedure SessionHoverInit(var AHover: TSessionHover);
{ 刀 46 hover 位置 → buffer 绝对行/列（-1/-1 = 无 hover；行加视口顶）。 }
function SessionHoverBufferRow(const AHover: TSessionHover;
  AViewTop: Integer): Integer;
function SessionHoverBufferCol(const AHover: TSessionHover): Integer;
{ 刀 44/46/47 hover 重渲判定（目标/行变化，或同行跨链接/节点，或 tick 变；
  与 ApplyMouse mkMoved 旧内联谓词逐分支一致；X 坐标仅落账不参判定）。 }
function SessionHoverNeedRedraw(const AHover: TSessionHover;
  ANewTargetOrd, AY, ALinkIdx, ANodeIdx, ANavTick: Integer): Boolean;
{ hover 落账（目标序/坐标/下标/tick 整体写入）。 }
procedure SessionHoverMove(var AHover: TSessionHover;
  ANewTargetOrd, AX, AY, ALinkIdx, ANodeIdx, ANavTick: Integer);
{ 刀 46 链接 span 命中（行等 + 列半开；-1 未命中；const 零拷贝；
  与 HoverHitAt 旧内联循环逐字节一致）。 }
function SessionHoverLinkAt(const ASpans: TTuiLinkOverlay;
  ARow, AX: Integer): Integer;
type
  { D3 导航环装配（值语义；UpdateNavRing 每帧填充，span 循环同读）。
    Visible = 本帧可见（≥2 根 + 尺寸门）；WasVisible = 上帧可见
    （显隐跃迁清渲染缓存防残影）；Rect = 环区（鼠标同系：X=buffer 列，
    Y=视口行）；Ticks = 本帧 tick 表（桶→根位）；Current = 当前 tick
    （视口首行所在桶；-1 无）；HoverTick = hover tick（-1 无）；
    RootStates = 请求终态缓存（节点下标索引，与 span 循环同读）。
    Ticks/RootStates 与会话旧字段同 underlying 类型，整体赋回兼容。 }
  TSessionNavRing = record
    Visible: Boolean;
    WasVisible: Boolean;
    Rect: TRect;
    Ticks: TNavTickArray;
    TickCount: Integer;
    Current: Integer;
    HoverTick: Integer;
    RootStates: array of TReqSpanState;
  end;

{ 导航环初值（不可见；tick -1；缓存空）。 }
procedure SessionNavInit(var ANav: TSessionNavRing);
{ 帧首复位（不可见 + tick 表清空 + 当前 -1；终态缓存由调用方随后填充）。 }
procedure SessionNavBeginFrame(var ANav: TSessionNavRing);
{ 终态缓存备位（按节点数分配；调用方逐根落账）。 }
procedure SessionNavEnsureRoots(var ANav: TSessionNavRing; ANodeCount: Integer);
{ 隐藏落账（hover tick -1；返回上帧可见——调用方清渲染缓存；WasVisible 清零）。 }
function SessionNavNoteHidden(var ANav: TSessionNavRing): Boolean;
{ 完成落账（环区/可见置位；返回上帧不可见——调用方清渲染缓存）。 }
function SessionNavNoteShown(var ANav: TSessionNavRing;
  const ARect: TRect): Boolean;
{ 导航环帧装配（与 UpdateNavRing 旧内联一致；返回真值=调用方清渲染缓存；
  ATree 零拷贝 const；ARow0Block = 调用方视口首行块（BlockIndexAtRow0 现算）；
  AScrollX/AScrollW/AScrollH = 滚动区几何；ATurnActive 由调用方注入；
  state 不直引 view/tree 全单元，消循环）。

  **坐标约定（R-B70 明确写下，别再误读）**：`ANav.Rect` 的
  **X 是绝对屏幕列**（= AScrollX + …），**Y 是滚动区本地行**
  （= AScrollH - …，**不含** AScrollY）。因此：
    - 绘制：`Scrollback.Y + Rect.Y`（paint 加回一次，不是双重）；
    - 命中：调用方先把屏幕 Y 换成滚动区本地 Y（`AY - Scrollback.Y`），
      再交给 `SessionNavTickAt`。
  原先这里还收一个从未使用的 `AScrollY`，正是它让人以为 Rect.Y 已含
  AScrollY、paint 又加一次——已删（R-B70）。 }
function SessionNavFrame(var ANav: TSessionNavRing;
  ARootCount: Integer;
  const ARootKindIsRoot: array of Boolean; const ARootFailed: array of Boolean;
  const ARootHasFailedTool: array of Boolean;
  const ARootIndex: array of Integer; ARow0Root: Integer;
  AScrollX, AScrollW, AScrollH: Integer;
  ALastRoot: Integer; ATurnActive: Boolean): Boolean;
{ 当前 tick 定位（视口首行所在根位 → 桶；-1 保持；调用方整体落 Current）。 }
function SessionNavLocateCurrent(const ATicks: TNavTickArray;
  ARootPos: Integer): Integer;
{ 根节点 → 根位（RootIndex 线性查找；-1 未命中；NavigateRoot 与
  UpdateNavRing 共用，const 零拷贝）。 }
function SessionNavLocateRoot(const ARootIndex: array of Integer;
  ARootNode: Integer): Integer;
{ 对话模态执行器（ApplyEvent 模态键路持锁执行面；纯状态，零 effect；
  缓存重建/关闭派发留调用方——与旧内联逐字节一致）。
  SearchAppend/Backspace = 查询改字 + 选中回 0（UTF-8 累积/字节删尾）；
  SearchMove/DiffMove/DiffResMove = 选中 ±Delta（钳制由渲染/跳转侧守）；
  SearchClose = 关搜索回动作栏（选中落 search）；
  DiffBackToPicker = 结果区回候选区；DiffClose = 关对比回动作栏
  （选中落 diff；候选/记录缓存清零留调用方）。 }
procedure SessionModalSearchAppend(var AModal: TTuiModalState; const ACh: string);
procedure SessionModalSearchBackspace(var AModal: TTuiModalState);
procedure SessionModalSearchMove(var AModal: TTuiModalState; ADelta: Integer);
procedure SessionModalSearchClose(var AModal: TTuiModalState);
procedure SessionModalDiffMove(var AModal: TTuiModalState; ADelta: Integer);
procedure SessionModalDiffResMove(var AModal: TTuiModalState; ADelta: Integer);
procedure SessionModalDiffBackToPicker(var AModal: TTuiModalState);
procedure SessionModalDiffClose(var AModal: TTuiModalState);
{ 对比结果区进入（差异算出后：进结果区 + 记录选中回 0；
  与 RebuildDiffTarget 旧内联两赋值一致）。 }
procedure SessionModalDiffShowResult(var AModal: TTuiModalState);
{ FH-D2-① fork picker 纯面（关回动作栏选中落 fork；候选缓存清零留调用方，
  与 DiffClose 同形）。 }
procedure SessionModalForkMove(var AModal: TTuiModalState; ADelta: Integer);
procedure SessionModalForkClose(var AModal: TTuiModalState);
{ P3-bptui 断点调用选择器纯面（关回动作栏选中落 breakpoint；候选缓存
  清零留调用方，与 ForkClose 同形）。 }
procedure SessionModalBpMove(var AModal: TTuiModalState; ADelta: Integer);
procedure SessionModalBpClose(var AModal: TTuiModalState);
{ FH-D2-① 跨会话 diff picker→result 纯面（与 Diff* 同形；选中落 xdiff）。 }
procedure SessionModalXMove(var AModal: TTuiModalState; ADelta: Integer);
procedure SessionModalXResMove(var AModal: TTuiModalState; ADelta: Integer);
procedure SessionModalXBackToPicker(var AModal: TTuiModalState);
procedure SessionModalXClose(var AModal: TTuiModalState);
procedure SessionModalXShowResult(var AModal: TTuiModalState);
{ 视口坐标 → tick（不可见 → -1；鼠标同系换算内聚；NavTickAt 纯面）。 }
function SessionNavTickAt(const ANav: TSessionNavRing;
  AX, AY: Integer): Integer;
type
  { S19/刀 45 视口几何装配（值语义；Render 每帧落账，鼠标/滚动消费）。
    H = 滚动区高（PageUp/滚动区/鼠标 bounds 用）；Top = 滚动区屏幕首行
    （鼠标屏幕 Y → 视口 Y 换算基准；tall TopPad=1 否则 0）。 }
  TSessionViewport = record
    H: Integer;
    Top: Integer;
  end;
  { UX §1.1/§1.3 渲染时钟装配（值语义；AppLoop 注入）。
    NowSec = 渲染时钟（子代理耗时/动画帧/倒计时/复制 hint 共用；缺省 0）。
    t13j：AnimEnabled 迁出——开关不是时钟，且动画开关的单源是 reducer 的
    TTuiState.AnimationsEnabled（/animations 直接改它，渲染侧直读）。 }
  TSessionClock = record
    NowSec: Double;
  end;
  { 刀 37/47 模态命中装配（值语义；单击 latch，上次结果保持）。
    MermaidSource = affordance 命中的源码（'' = 未命中）；
    NodeLabel = 节点盒命中的标签（'' = 无）。 }
  TSessionModalHit = record
    MermaidSource: string;
    NodeLabel: string;
  end;

{ 视口装配初值（高/顶归零；首帧 Render 落账）。 }
procedure SessionViewportInit(var AView: TSessionViewport);
{ 视口落账（Render 布局整体写入）。 }
procedure SessionViewportSet(var AView: TSessionViewport; AH, ATop: Integer);
{ 时钟装配初值（0 + 动画开；与会话构造旧初值一致）。 }
procedure SessionClockInit(var AClock: TSessionClock);
{ 命中装配初值（双空 = 未命中）。 }
procedure SessionModalHitInit(var AHit: TSessionModalHit);
{ 命中落账（affordance/节点各写各；未命中清空 latch）。 }
procedure SessionModalHitSetMermaid(var AHit: TSessionModalHit;
  const ASource: string);
procedure SessionModalHitSetNode(var AHit: TSessionModalHit;
  const ALabel: string);
procedure SessionModalHitClear(var AHit: TSessionModalHit);
type
  { S46 跟随锚点装配（值语义；RenderViewport 每帧填充，ViewRow0 消费）。
    ChromeRows = 展开 span 边框行滞留计数；Slack = 跟随收敛余量
    （2E 高估的回扣；逐帧收敛）；Gen = 余量对应模型世代（换代清零）。 }
  TSessionFollowAnchor = record
    ChromeRows: Int64;
    Slack: Int64;
    Gen: Int64;
  end;
  { UX §1.3 新内容指示装配（值语义；Render 每帧落账，视口消费）。
    LastSeen = 上次渲染已见行数；Unseen = follow 后新到达行数
    （smFixed 时显示 ▼N new）。SinceSec = 本轮闪烁起点（<0 = 未闪/无锚）；
    Follow = 上次落账的 follow 态（帧门/锚行只读，不重算）。 }
  TSessionUnseen = record
    LastSeen: Int64;
    Unseen: Int64;
    SinceSec: Double;
    Follow: Boolean;
  end;

{ 跟随锚点初值（无滞留；余量 0；世代 -1 = 首帧必清）。 }
procedure SessionFollowInit(var AAnchor: TSessionFollowAnchor);
{ 几何变更作废（余量清零；滞留 ChromeRows 与世代 Gen 保持——下帧重收敛；
  调用方 Render 只在变宽时调本函数，仅变高保持余量）。 }
procedure SessionFollowInvalidate(var AAnchor: TSessionFollowAnchor);
{ 跟随行上限纯函数（逻辑行 + 边框滞留 − 收敛余量 − 视口高；<0 归零；
  与 ViewRow0 旧内联公式逐字节一致）。 }
function SessionFollowRowMax(ATotalRows, AChromeRows, ASlack: Int64;
  AHeight: Integer): Int64;
{ 世代切换清余量（换代或无边框 → 余量清零；调用方随后落新世代）。 }
procedure SessionFollowNewGen(var AAnchor: TSessionFollowAnchor;
  AGen: Int64; AHasChrome: Boolean);
{ 跟随收敛步纯函数（短缺钳制锚点不越头；与 RenderViewport 旧内联逐字节一致）。 }
function SessionFollowConvergeStep(AShortfall: Integer; ARow0: Int64): Integer;
{ affordance 行标签/空白区决议（0=标签区→折叠切换；1=按钮右侧空白→无操作；
  与 ModalActionAtRow 旧内联 kMermaidButtonCol 分支逐字节一致）。 }
function SessionModalAffordZone(ALAffIdx, ACol: Integer): Integer;
{ 未读装配初值（双零）。 }
procedure SessionUnseenInit(var AUnseen: TSessionUnseen);
{ 未读落账（follow 消费增量；fixed 累计；调用方整体落账）。 }
procedure SessionUnseenNoteRender(var AUnseen: TSessionUnseen;
  AIsFollow: Boolean; ATotalRows: Int64; ANowSec: Double);
{ B4 todo 选中钳制纯函数（空清单 → 0；越界 → 首/尾；与 ClampTodoSel 同语义）。 }
function SessionTodoClamp(ASel, ACount: Integer): Integer;
type
  { B4 todo 子视图选中装配（值语义；纯交互态，不入 reducer）。
    Sel = 当前选中下标（跨 turn 按原索引保持）；清单长度调用方传入。 }
  TSessionTodoSel = record
    Sel: Integer;
  end;

{ 选中装配初值（首项 0；与门测 initial selection first 一致）。 }
procedure SessionTodoSelInit(var AState: TSessionTodoSel);
{ 换新清单钳制（跨 turn 原索引保持；空清单 → 0；越界 → 首/尾）。 }
procedure SessionTodoSelProject(var AState: TSessionTodoSel; ACount: Integer);
{ 相对移动（钳制不回绕）。 }
procedure SessionTodoSelMove(var AState: TSessionTodoSel; ADelta,
  ACount: Integer);
{ 绝对定位（越界钳制；MaxInt 落尾——End 键语义）。 }
procedure SessionTodoSelSet(var AState: TSessionTodoSel; AIdx,
  ACount: Integer);
{ B69 efAnswerConfirm 载荷解析单源（'deny'#10'feedback' → feedback，其余 '')。 }
function SessionConfirmFeedbackOf(const APayload: string): string;
type
  { B3a/B69 confirm 模态展示装配（值语义；问询真源在桥，此处只存展示
    文本 + 开关；纯展示态，不入 reducer）。
    Open = 模态开关；Tool/Reason = 展示文本；FeedbackMode = 理由输入态；
    Feedback = 理由串（cap 上限调用方传入）。 }
  TSessionConfirmBox = record
    Open: Boolean;
    Tool: string;
    Reason: string;
    FeedbackMode: Boolean;
    Feedback: string;
    { R-B33：docked 操作台展示态。Prompt/正文由会话在 SetConfirmPending
      时构建；Stage/Selected/Scroll 是纯 UI 态。 }
    Prompt: TConfirmPrompt;
    Stage: TConfirmStage;
    Selected: Integer;
    Scroll: Integer;
    ScrollMax: Integer;
    PageLines: Integer;
    BodyW: Integer;
    WrappedBody: TStringArray;
  end;

{ 展示装配初值（关；串空）。 }
procedure SessionConfirmBoxInit(var ABox: TSessionConfirmBox);
{ 待决装配（开 + 展示文本换装 + 理由态清零；串引用零拷贝）。 }
procedure SessionConfirmBoxPend(var ABox: TSessionConfirmBox;
  const ATool, AReason: string);
{ 应答关闭（关 + 理由态清零；展示文本保留供诊断）。 }
procedure SessionConfirmBoxAnswer(var ABox: TSessionConfirmBox);
{ 进理由态（开理由输入 + 理由串清零）。 }
procedure SessionConfirmBoxEnterFeedback(var ABox: TSessionConfirmBox);
{ R-B33：进入 always 二次确认阶段（默认选中“保存”）。 }
procedure SessionConfirmBoxEnterAlways(var ABox: TSessionConfirmBox);
{ 回到权限阶段（取消/返回；默认选中项按风险重算）。 }
procedure SessionConfirmBoxBackToPermission(var ABox: TSessionConfirmBox);
{ 当前阶段按钮移动（钳制不回绕？操作台用不回绕，Keep 简单）。 }
procedure SessionConfirmBoxMove(var ABox: TSessionConfirmBox;
  ADelta: Integer);
{ 正文滚动（clamp 0..ScrollMax）。 }
procedure SessionConfirmBoxScroll(var ABox: TSessionConfirmBox;
  ADelta: Integer);
{ 分页行数（PgUp/PgDn 步长；渲染可见正文行）。 }
procedure SessionConfirmBoxSetPageLines(var ABox: TSessionConfirmBox;
  APage: Integer);
procedure SessionConfirmBoxSetScrollMax(var ABox: TSessionConfirmBox;
  AMax: Integer);
{ 理由字符累积（调用方已守卫 cap；串拼接）。 }
procedure SessionConfirmBoxAppend(var ABox: TSessionConfirmBox;
  const AChar: string);
{ 理由退格（空串 no-op）。 }
procedure SessionConfirmBoxBackspace(var ABox: TSessionConfirmBox);
{ 理由清空（Esc 空拒绝语义）。 }
procedure SessionConfirmBoxClearFeedback(var ABox: TSessionConfirmBox);
{ 理由归一化落账（截断 cap + 去首尾空；调用方整体赋回语义内聚此处）。 }
procedure SessionConfirmBoxNormalize(var ABox: TSessionConfirmBox;
  ACapBytes: Integer);
{ B69 拒因提交归一化（截断 cap 字节 + 去首尾空；纯空退化裸拒绝）。
  ACap 字节上限（CJK 按 3 字节/字折算约 66 字）；调用方整体赋回。 }
function SessionConfirmDenyNormalize(const AFeedback: string;
  ACapBytes: Integer): string;
{ B3a confirm 应答载荷装配（approve → 'approve'；有理由 → 'deny'#10'理由'；
  空理由 → 'deny'）。
  F-F：always 批准载荷（'approve-always'；loop 侧译为批准 + Always 置位）。 }
function SessionConfirmAnswerPayload(AApproved: Boolean;
  const AFeedback: string): string;
function SessionConfirmAnswerPayloadAlways: string;
{ K83 状态行文本组装（RenderStatusLine 消费 + 门测直测面；值语义输入）。
  刀 40：slmOff 由调用方先判（本函数只拼 builtin 段集）；K83：RetryNote
  次前插段（非空即显示，无独立时钟）；刀 50：CopyHint 最显著位
  （双守卫：非空 + 未过期）；K88：note 尾缀活倒数「· 等 Ns」
  （≤0 无尾——过渡瞬态不臆造数字）。 }
function SessionStatusPreviewText(const AMode: TStatusLineMode;
  const AView: TSessionStatusPreview): string;
{ 追加版单源（W2 零分配硬门）：稳态复用 builder 容量，不再产生前插/尾缀
  临时串；SessionStatusPreviewText 是其一次性包装（逐字节同序）。 }
procedure SessionStatusPreviewTextInto(const AMode: TStatusLineMode;
  const AView: TSessionStatusPreview; var ABuilder: TBufStringBuilder);
{ R-B7：从会话快照统计未解决失败工具 → 状态栏常驻 banner（无 TTL）。
  纯函数、零 IO；空 = 无失败、零扰动。真 tmux 判据见
  docs/plans/PLAN-realuse-longterm.md §2.4 刀 B。 }
function TuiFailureBannerText(const ASnap: TSessionSnapshot): string;

implementation

uses
  nextpas.core.text.conv;

procedure SessionSnapGuardInit(var AGuard: TSessionSnapGuard);
begin
  AGuard.MsgCount := -1;
  AGuard.SnapId := '';
  AGuard.FirstId := '';
  AGuard.LastId := '';
  AGuard.ThinkLen := -1;
  AGuard.TextLen := -1;
  AGuard.Gen := -1;
end;

function SessionSnapGuardFromFields(AMsgCount: Integer; const ASnapId,
  AFirstId, ALastId: string; AThinkLen, ATextLen: Integer;
  AGen: Int64): TSessionSnapGuard;
begin
  Result.MsgCount := AMsgCount;
  Result.SnapId := ASnapId;
  Result.FirstId := AFirstId;
  Result.LastId := ALastId;
  Result.ThinkLen := AThinkLen;
  Result.TextLen := ATextLen;
  Result.Gen := AGen;
end;

function SessionSnapHistoryStable(const AGuard: TSessionSnapGuard;
  AHasSnap: Boolean; ACount: Integer; const ASnapId, AFirstId,
  ALastId: string; AThinkLen, ATextLen: Integer): Boolean;
begin
  Result := False;
  if not AHasSnap then
    Exit;
  if ACount <> AGuard.MsgCount then
    Exit;
  if ASnapId <> AGuard.SnapId then
    Exit;
  if ACount = 0 then
    Exit(True);
  if AFirstId <> AGuard.FirstId then
    Exit;
  if ALastId <> AGuard.LastId then
    Exit;
  if AThinkLen <> AGuard.ThinkLen then
    Exit;
  if ATextLen <> AGuard.TextLen then
    Exit;
  Result := True;
end;

procedure SessionSnapGuardRemember(var AGuard: TSessionSnapGuard;
  ACount: Integer; const ASnapId, AFirstId, ALastId: string;
  AThinkLen, ATextLen: Integer; AGen: Int64);
begin
  AGuard.MsgCount := ACount;
  AGuard.SnapId := ASnapId;
  AGuard.FirstId := AFirstId;
  AGuard.LastId := ALastId;
  AGuard.ThinkLen := AThinkLen;
  AGuard.TextLen := ATextLen;
  AGuard.Gen := AGen;
end;

procedure SessionStreamInit(var AStream: TSessionStreamState);
begin
  AStream.Think := '';
  AStream.Text := '';
  AStream.HasSnap := False;
  AStream.LastSnap := Default(TSessionSnapshot);
  SessionSnapGuardInit(AStream.Guard);
  AStream.Fast := 0;
  AStream.Full := 0;
end;

function SessionStreamSameTail(const AStream: TSessionStreamState;
  const AThink, AText: string): Boolean;
begin
  Result := (System.Length(AThink) = System.Length(AStream.Think)) and
    (System.Length(AText) = System.Length(AStream.Text));
end;

procedure SessionStreamRemember(var AStream: TSessionStreamState;
  const ASnap: TSessionSnapshot; AGen: Int64);
var
  LCount: Integer;
  LFirst, LLast: string;
begin
  LCount := System.Length(ASnap.Messages);
  if LCount > 0 then
  begin
    LFirst := ASnap.Messages[0].Id;
    LLast := ASnap.Messages[LCount - 1].Id;
  end
  else
  begin
    LFirst := '';
    LLast := '';
  end;
  SessionSnapGuardRemember(AStream.Guard, LCount, ASnap.Id, LFirst, LLast,
    System.Length(AStream.Think), System.Length(AStream.Text), AGen);
end;

function SessionStreamStable(const AStream: TSessionStreamState;
  const ASnap: TSessionSnapshot): Boolean;
var
  LCount: Integer;
  LFirst, LLast: string;
begin
  LCount := System.Length(ASnap.Messages);
  if LCount > 0 then
  begin
    LFirst := ASnap.Messages[0].Id;
    LLast := ASnap.Messages[LCount - 1].Id;
  end
  else
  begin
    LFirst := '';
    LLast := '';
  end;
  Result := SessionSnapHistoryStable(AStream.Guard, AStream.HasSnap,
    LCount, ASnap.Id, LFirst, LLast,
    System.Length(AStream.Think), System.Length(AStream.Text));
end;

function SessionStreamFastPath(const AStream: TSessionStreamState;
  const ASnap: TSessionSnapshot; AGen: Int64): Boolean;
begin
  Result := SessionStreamStable(AStream, ASnap) and
    (AGen = AStream.Guard.Gen);
end;

function SessionStreamTailFast(const AStream: TSessionStreamState;
  AGen: Int64): Boolean;
begin
  Result := (AGen = AStream.Guard.Gen) and
    SessionStreamStable(AStream, AStream.LastSnap);
end;

procedure SessionStreamNoteSnap(var AStream: TSessionStreamState;
  const ASnap: TSessionSnapshot);
begin
  AStream.LastSnap := ASnap;
  AStream.HasSnap := True;
end;

procedure SessionStreamSetTail(var AStream: TSessionStreamState;
  const AThink, AText: string);
begin
  AStream.Think := AThink;
  AStream.Text := AText;
end;

function SessionStreamTailActive(const AStream: TSessionStreamState): Boolean;
begin
  Result := (AStream.Text <> '') or (AStream.Think <> '');
end;

function SessionRetryDecayS(ARemainMs0: Int64; const AAppliedSec,
  ANowSec: Double): Integer;
var
  ElapsedMs: Int64;
  Rem: Int64;
begin
  { K2.4b 单源：秒域投影为 tick 域 ms 经 runtime.retry.RetryRemainNow 折算；
    时钟回归守卫由单源承担（返回原窗），负窗 clamp 0 保留。 }
  ElapsedMs := Round((ANowSec - AAppliedSec) * 1000);
  if ElapsedMs < 0 then
    Rem := RetryRemainNow(ARemainMs0, 1, 0)
  else
    Rem := RetryRemainNow(ARemainMs0, 0, UInt64(ElapsedMs));
  if Rem < 0 then
    Rem := 0;
  Result := Integer(Rem div 1000);
end;

procedure SessionRetryCountdownInit(var AState: TSessionRetryCountdown);
begin
  AState.Note := '';
  AState.RemainMs0 := 0;
  AState.AppliedSec := 0;
  AState.LastS := -1;
  AState.RemainS := 0;
end;

procedure SessionRetryCountdownProject(var AState: TSessionRetryCountdown;
  const ANote: string; ARemainMs: Int64; ANowSec: Double);
begin
  AState.Note := ANote;
  AState.RemainMs0 := ARemainMs;
  AState.AppliedSec := ANowSec;
  AState.RemainS := SessionRetryDecayS(AState.RemainMs0,
    AState.AppliedSec, ANowSec);
  AState.LastS := -1;
  if ANote = '' then
    AState.RemainMs0 := 0;
end;

function SessionRetryCountdownTick(var AState: TSessionRetryCountdown;
  ANowSec: Double): Boolean;
var
  LNew: Integer;
begin
  if AState.Note = '' then
    Exit(False);
  LNew := SessionRetryDecayS(AState.RemainMs0, AState.AppliedSec, ANowSec);
  Result := LNew <> AState.LastS;
  if Result then
  begin
    AState.LastS := LNew;
    AState.RemainS := LNew;
  end;
end;

function SessionRetryCountdownActive(
  const AState: TSessionRetryCountdown): Boolean;
begin
  Result := (AState.Note <> '') and (AState.RemainS > 0);
end;

function SessionHintExpired(const AHint: string; ANowSec,
  AUntil: Double): Boolean; inline;
begin
  Result := (AHint <> '') and (ANowSec >= AUntil);
end;

function SessionTodoClamp(ASel, ACount: Integer): Integer;
begin
  if ACount <= 0 then
    Exit(0);
  if ASel < 0 then
    Exit(0);
  if ASel > ACount - 1 then
    Exit(ACount - 1);
  Result := ASel;
end;

procedure SessionTodoSelInit(var AState: TSessionTodoSel);
begin
  AState.Sel := 0;
end;

procedure SessionTodoSelProject(var AState: TSessionTodoSel; ACount: Integer);
begin
  AState.Sel := SessionTodoClamp(AState.Sel, ACount);
end;

procedure SessionTodoSelMove(var AState: TSessionTodoSel; ADelta,
  ACount: Integer);
begin
  AState.Sel := SessionTodoClamp(AState.Sel + ADelta, ACount);
end;

procedure SessionTodoSelSet(var AState: TSessionTodoSel; AIdx,
  ACount: Integer);
begin
  AState.Sel := SessionTodoClamp(AIdx, ACount);
end;

procedure SessionClickInit(var AClick: TSessionClick);
begin
  AClick.Count := 0;
  AClick.LastMs := 0;
  AClick.DownPos := Default(TPosition);
  AClick.DownViewY := -1;
  AClick.SelActive := False;
end;

function SessionClickDown(var AClick: TSessionClick; ANowMs: Int64;
  const APos: TPosition; AViewY: Integer): Integer;
begin
  if (ANowMs - AClick.LastMs < 500) and (APos.X = AClick.DownPos.X) and
    (APos.Y = AClick.DownPos.Y) then
    Inc(AClick.Count)
  else
    AClick.Count := 1;
  AClick.DownPos := APos;
  AClick.DownViewY := AViewY;
  Result := AClick.Count;
end;

procedure SessionClickUp(var AClick: TSessionClick; ANowMs: Int64);
begin
  AClick.SelActive := False;
  AClick.LastMs := ANowMs;
end;

procedure SessionNavInit(var ANav: TSessionNavRing);
begin
  ANav.Visible := False;
  ANav.WasVisible := False;
  ANav.Rect := Default(TRect);
  ANav.Ticks := nil;
  ANav.TickCount := 0;
  ANav.Current := -1;
  ANav.HoverTick := -1;
  ANav.RootStates := nil;
end;

procedure SessionNavBeginFrame(var ANav: TSessionNavRing);
begin
  ANav.Visible := False;
  { 保留 Ticks 容量（稳态每帧零分配）；有效数由 TickCount 记账。 }
  ANav.TickCount := 0;
  ANav.Current := -1;
end;

procedure SessionNavEnsureRoots(var ANav: TSessionNavRing; ANodeCount: Integer);
begin
  System.SetLength(ANav.RootStates, ANodeCount);
end;

function SessionNavNoteHidden(var ANav: TSessionNavRing): Boolean;
begin
  ANav.HoverTick := -1;
  Result := ANav.WasVisible;
  ANav.WasVisible := False;
end;

function SessionNavNoteShown(var ANav: TSessionNavRing;
  const ARect: TRect): Boolean;
begin
  ANav.Rect := ARect;
  ANav.Visible := True;
  Result := not ANav.WasVisible;
  ANav.WasVisible := True;
end;

function SessionNavFrame(var ANav: TSessionNavRing;
  ARootCount: Integer;
  const ARootKindIsRoot: array of Boolean; const ARootFailed: array of Boolean;
  const ARootHasFailedTool: array of Boolean;
  const ARootIndex: array of Integer; ARow0Root: Integer;
  AScrollX, AScrollW, AScrollH: Integer;
  ALastRoot: Integer; ATurnActive: Boolean): Boolean;
var
  LK, LCurPos: Integer;
begin
  Result := False;
  SessionNavBeginFrame(ANav);
  SessionNavEnsureRoots(ANav, System.Length(ARootKindIsRoot));
  for LK := 0 to System.Length(ARootKindIsRoot) - 1 do
    if ARootKindIsRoot[LK] then
    begin
      if ARootFailed[LK] or ARootHasFailedTool[LK] then
        ANav.RootStates[LK] := rsFailed
      else if (LK = ALastRoot) and ATurnActive then
        ANav.RootStates[LK] := rsActive
      else
        ANav.RootStates[LK] := rsDone;
    end
    else
      ANav.RootStates[LK] := rsDone;
  if (ARootCount < 2) or (AScrollW < 16) or (AScrollH < 8) then
  begin
    if SessionNavNoteHidden(ANav) then
      Result := True;
    Exit;
  end;
  ANav.TickCount := BuildNavTicksMappedInto(ARootCount, ANav.RootStates,
    ARootIndex, ANav.Ticks);
  if ARow0Root >= 0 then
  begin
    LCurPos := SessionNavLocateRoot(ARootIndex, ARow0Root);
    ANav.Current := SessionNavLocateCurrent(ANav.Ticks, LCurPos);
  end;
  if SessionNavNoteShown(ANav, TRect.Make(
    AScrollX + AScrollW - kNavWidth - 1,
    AScrollH - kNavHeight - 1, kNavWidth, kNavHeight)) then
    Result := True;
end;

function SessionNavLocateCurrent(const ATicks: TNavTickArray;
  ARootPos: Integer): Integer;
var
  LI: Integer;
begin
  Result := -1;
  if ARootPos < 0 then
    Exit;
  for LI := 0 to System.Length(ATicks) - 1 do
    if (ARootPos >= ATicks[LI].FirstPos) and
      (ARootPos <= ATicks[LI].LastPos) then
      Exit(LI);
end;

function SessionNavLocateRoot(const ARootIndex: array of Integer;
  ARootNode: Integer): Integer;
var
  LI: Integer;
begin
  Result := -1;
  for LI := 0 to System.Length(ARootIndex) - 1 do
    if ARootIndex[LI] = ARootNode then
      Exit(LI);
end;

procedure SessionModalSearchAppend(var AModal: TTuiModalState; const ACh: string);
begin
  AModal.Search := AModal.Search + ACh;
  AModal.SearchSel := 0;
end;

procedure SessionModalSearchBackspace(var AModal: TTuiModalState);
begin
  { 审查批次1 medium（2026-11-28）：**按码点退格**。
    旧实现 `Copy(..., Length-1)` 按字节删尾，而追加侧用 `UTF8EncodeToStr(AEv.Ch)`
    ⇒ 输入中文/emoji 后一次退格只剩半个码点：过滤行画出非法 UTF-8（乱码/宽度
    算错），`SessionExportSearchHits` 的 Pos 匹配永久失配（0 命中且用户无法理解）。
    改用 core `UTF8TrimLastChar`（与 tui.memo 同一单源）。 }
  AModal.Search := UTF8TrimLastChar(AModal.Search);
  AModal.SearchSel := 0;
end;

procedure SessionModalSearchMove(var AModal: TTuiModalState; ADelta: Integer);
begin
  Inc(AModal.SearchSel, ADelta);
end;

procedure SessionModalSearchClose(var AModal: TTuiModalState);
begin
  AModal.Search := '';
  AModal.SearchSel := 0;
  AModal.SearchOpen := False;
  AModal.Sel := kModalActSearch;
end;

procedure SessionModalDiffMove(var AModal: TTuiModalState; ADelta: Integer);
begin
  Inc(AModal.DiffSel, ADelta);
end;

procedure SessionModalDiffResMove(var AModal: TTuiModalState; ADelta: Integer);
begin
  Inc(AModal.DiffResSel, ADelta);
end;

procedure SessionModalDiffBackToPicker(var AModal: TTuiModalState);
begin
  AModal.DiffResult := False;
  AModal.DiffResSel := 0;
end;

procedure SessionModalDiffClose(var AModal: TTuiModalState);
begin
  AModal.DiffOpen := False;
  AModal.DiffResult := False;
  AModal.DiffSel := 0;
  AModal.DiffResSel := 0;
  AModal.Sel := kModalActDiff;
end;

procedure SessionModalDiffShowResult(var AModal: TTuiModalState);
begin
  AModal.DiffResult := True;
  AModal.DiffResSel := 0;
end;

{ FH-D2-①：fork picker 游标/关闭（关回动作栏选中落 fork，reducer 打开分支置位）。 }
procedure SessionModalForkMove(var AModal: TTuiModalState; ADelta: Integer);
begin
  Inc(AModal.ForkSel, ADelta);
end;

procedure SessionModalForkClose(var AModal: TTuiModalState);
begin
  AModal.ForkOpen := False;
  AModal.ForkSel := 0;
  AModal.Sel := kModalActFork;
end;

{ P3-bptui：断点选择器游标/关闭纯面（与 Fork 同形）。 }
procedure SessionModalBpMove(var AModal: TTuiModalState; ADelta: Integer);
begin
  Inc(AModal.BpSel, ADelta);
end;

procedure SessionModalBpClose(var AModal: TTuiModalState);
begin
  AModal.BpOpen := False;
  AModal.BpSel := 0;
  AModal.Sel := kModalActBreakpoint;
end;

{ FH-D2-①：跨会话 diff picker→result 两阶段（与 Diff* 同形）。 }
procedure SessionModalXMove(var AModal: TTuiModalState; ADelta: Integer);
begin
  Inc(AModal.XSel, ADelta);
end;

procedure SessionModalXResMove(var AModal: TTuiModalState; ADelta: Integer);
begin
  Inc(AModal.XResSel, ADelta);
end;

procedure SessionModalXBackToPicker(var AModal: TTuiModalState);
begin
  AModal.XResult := False;
  AModal.XResSel := 0;
end;

procedure SessionModalXClose(var AModal: TTuiModalState);
begin
  AModal.XOpen := False;
  AModal.XResult := False;
  AModal.XSel := 0;
  AModal.XResSel := 0;
  AModal.Sel := kModalActXDiff;
end;

procedure SessionModalXShowResult(var AModal: TTuiModalState);
begin
  AModal.XResult := True;
  AModal.XResSel := 0;
end;

function SessionNavTickAt(const ANav: TSessionNavRing;
  AX, AY: Integer): Integer;
begin
  Result := -1;
  if not ANav.Visible then
    Exit;
  Result := NavTickAt(AX - ANav.Rect.X, AY - ANav.Rect.Y,
    ANav.TickCount);
end;

procedure SessionViewportInit(var AView: TSessionViewport);
begin
  AView.H := 0;
  AView.Top := 0;
end;

procedure SessionViewportSet(var AView: TSessionViewport; AH, ATop: Integer);
begin
  AView.H := AH;
  AView.Top := ATop;
end;

procedure SessionClockInit(var AClock: TSessionClock);
begin
  AClock.NowSec := 0;
end;

procedure SessionModalHitInit(var AHit: TSessionModalHit);
begin
  AHit.MermaidSource := '';
  AHit.NodeLabel := '';
end;

procedure SessionModalHitSetMermaid(var AHit: TSessionModalHit;
  const ASource: string);
begin
  AHit.MermaidSource := ASource;
end;

procedure SessionModalHitSetNode(var AHit: TSessionModalHit;
  const ALabel: string);
begin
  AHit.NodeLabel := ALabel;
end;

procedure SessionModalHitClear(var AHit: TSessionModalHit);
begin
  AHit.MermaidSource := '';
  AHit.NodeLabel := '';
end;

procedure SessionFollowInit(var AAnchor: TSessionFollowAnchor);
begin
  AAnchor.ChromeRows := 0;
  AAnchor.Slack := 0;
  AAnchor.Gen := -1;
end;

procedure SessionFollowInvalidate(var AAnchor: TSessionFollowAnchor);
begin
  AAnchor.Slack := 0;
end;

function SessionFollowRowMax(ATotalRows, AChromeRows, ASlack: Int64;
  AHeight: Integer): Int64;
begin
  Result := ATotalRows + AChromeRows - ASlack - AHeight;
  if Result < 0 then
    Result := 0;
end;

procedure SessionFollowNewGen(var AAnchor: TSessionFollowAnchor;
  AGen: Int64; AHasChrome: Boolean);
begin
  if (AGen <> AAnchor.Gen) or (not AHasChrome) then
    AAnchor.Slack := 0;
  AAnchor.Gen := AGen;
end;

function SessionFollowConvergeStep(AShortfall: Integer; ARow0: Int64): Integer;
begin
  Result := AShortfall;
  if Int64(Result) > ARow0 then
    Result := Integer(ARow0);
end;

function SessionModalAffordZone(ALAffIdx, ACol: Integer): Integer;
begin
  Result := 1;
  if (ALAffIdx >= 0) and (ACol < kMermaidButtonCol) then
    Result := 0;
end;

procedure SessionUnseenInit(var AUnseen: TSessionUnseen);
begin
  AUnseen.LastSeen := 0;
  AUnseen.Unseen := 0;
  AUnseen.SinceSec := -1;
  AUnseen.Follow := False;
end;

procedure SessionUnseenNoteRender(var AUnseen: TSessionUnseen;
  AIsFollow: Boolean; ATotalRows: Int64; ANowSec: Double);
var
  LPrev: Int64;
begin
  AUnseen.Follow := AIsFollow;
  if AIsFollow then
  begin
    AUnseen.Unseen := 0;
    AUnseen.LastSeen := ATotalRows;
    AUnseen.SinceSec := -1;
  end
  else if ATotalRows > AUnseen.LastSeen then
  begin
    LPrev := AUnseen.Unseen;
    AUnseen.Unseen := ATotalRows - AUnseen.LastSeen;
    { 计数首次出现或继续增长 → 重起闪烁窗；计数不变不重起（闪 2 次后静态）。 }
    if AUnseen.Unseen > LPrev then
      AUnseen.SinceSec := ANowSec;
  end;
end;

procedure SessionHoverInit(var AHover: TSessionHover);
begin
  AHover.X := -1;
  AHover.Y := -1;
  AHover.TargetOrd := 0;
  AHover.BtnRow := -1;
  AHover.LinkIdx := -1;
  AHover.NodeIdx := -1;
  AHover.Nav := -1;
end;

function SessionHoverBufferRow(const AHover: TSessionHover;
  AViewTop: Integer): Integer;
begin
  if (AHover.X < 0) or (AHover.Y < 0) then
    Result := -1
  else
    Result := AHover.Y + AViewTop;
end;

function SessionHoverBufferCol(const AHover: TSessionHover): Integer;
begin
  if (AHover.X < 0) or (AHover.Y < 0) then
    Result := -1
  else
    Result := AHover.X;
end;

function SessionHoverNeedRedraw(const AHover: TSessionHover;
  ANewTargetOrd, AY, ALinkIdx, ANodeIdx, ANavTick: Integer): Boolean;
begin
  Result := (ANewTargetOrd <> AHover.TargetOrd) or
    ((ANewTargetOrd <> 0) and (AY <> AHover.Y)) or
    ((ANewTargetOrd = 2) and (ALinkIdx <> AHover.LinkIdx)) or
    ((ANewTargetOrd = 3) and (ANodeIdx <> AHover.NodeIdx)) or
    (ANavTick <> AHover.Nav);
end;

procedure SessionHoverMove(var AHover: TSessionHover;
  ANewTargetOrd, AX, AY, ALinkIdx, ANodeIdx, ANavTick: Integer);
begin
  AHover.TargetOrd := ANewTargetOrd;
  AHover.LinkIdx := ALinkIdx;
  AHover.NodeIdx := ANodeIdx;
  AHover.X := AX;
  AHover.Y := AY;
  AHover.Nav := ANavTick;
end;

function SessionHoverLinkAt(const ASpans: TTuiLinkOverlay;
  ARow, AX: Integer): Integer;
var
  LI: Integer;
begin
  Result := -1;
  for LI := 0 to System.Length(ASpans) - 1 do
    if (ASpans[LI].Y = ARow) and
      (AX >= Integer(ASpans[LI].ColStart)) and
      (AX < Integer(ASpans[LI].ColEnd)) then
      Exit(LI);
end;

function SessionConfirmFeedbackOf(const APayload: string): string;
const
  DenyHead = 'deny' + #10;
begin
  if Pos(DenyHead, APayload) = 1 then
    Result := Copy(APayload, System.Length(DenyHead) + 1, MaxInt)
  else
    Result := '';
end;

function SessionConfirmDenyNormalize(const AFeedback: string;
  ACapBytes: Integer): string;
var
  LCut: Integer;
begin
  { 审查批次1 medium（2026-11-28）：**按码点边界截断**。
    旧实现 `Copy(AFeedback, 1, ACapBytes)` 按字节切，而追加守卫只比「追加前
    长度 < 200」⇒ 199 字节时再追加 3 字节汉字得 202，Copy(…,200) 正好切在
    汉字中间：拒因以非法 UTF-8 进 deny payload（`'deny'#10+Feedback` 原样
    下行），下游日志/JSON/回显出现替换符或被编码器拒绝。
    修法：截到 ACapBytes 后回退到最近的码点边界（最多回退 3 字节）。 }
  LCut := ACapBytes;
  if (LCut <= 0) or (LCut > System.Length(AFeedback)) then
    LCut := System.Length(AFeedback)
  else if (Byte(AFeedback[LCut]) and $C0) = $80 then
  begin
    { **只在切点落在多字节序列中间时回退**（纯 ASCII 时不动，保持既有
      「截到帽值」语义）。从 LCut 向前跳过续字节，再跳过一个起始字节。
      例：198 ASCII + 3 字节汉字（总 201），帽 200 ⇒ 第 200 字节是汉字第 2
      字节（续字节）→ 回退到 199（起始字节）→ 再回退到 198（汉字之前）。 }
    while (LCut > 0) and ((Byte(AFeedback[LCut]) and $C0) = $80) do
      Dec(LCut);
    if LCut > 0 then
      Dec(LCut);
  end;
  Result := nextpas.core.text.conv.Trim(Copy(AFeedback, 1, LCut));
end;

procedure SessionConfirmBoxInit(var ABox: TSessionConfirmBox);
begin
  ABox.Open := False;
  ABox.Tool := '';
  ABox.Reason := '';
  ABox.FeedbackMode := False;
  ABox.Feedback := '';
  ABox.Prompt := Default(TConfirmPrompt);
  ABox.Stage := csPermission;
  ABox.Selected := 0;
  ABox.Scroll := 0;
  ABox.ScrollMax := 0;
  ABox.PageLines := 1;
  ABox.BodyW := 0;
  ABox.WrappedBody := nil;
end;

procedure SessionConfirmBoxPend(var ABox: TSessionConfirmBox;
  const ATool, AReason: string);
begin
  SessionConfirmBoxInit(ABox);
  ABox.Open := True;
  ABox.Tool := ATool;
  ABox.Reason := AReason;
end;

procedure SessionConfirmBoxAnswer(var ABox: TSessionConfirmBox);
begin
  ABox.Open := False;
  ABox.FeedbackMode := False;
  ABox.Stage := csPermission;
  ABox.Scroll := 0;
end;

procedure SessionConfirmBoxEnterFeedback(var ABox: TSessionConfirmBox);
begin
  ABox.Stage := csReject;
  ABox.Selected := ConfirmDefaultSelected(ABox.Prompt, csReject);
  ABox.FeedbackMode := True;
  ABox.Feedback := '';
  ABox.Scroll := 0;
end;

procedure SessionConfirmBoxEnterAlways(var ABox: TSessionConfirmBox);
begin
  ABox.Stage := csAlways;
  ABox.Selected := ConfirmDefaultSelected(ABox.Prompt, csAlways);
  ABox.FeedbackMode := False;
  ABox.Scroll := 0;
end;

procedure SessionConfirmBoxBackToPermission(var ABox: TSessionConfirmBox);
begin
  ABox.Stage := csPermission;
  ABox.Selected := ConfirmDefaultSelected(ABox.Prompt, csPermission);
  ABox.FeedbackMode := False;
  ABox.Feedback := '';
  ABox.Scroll := 0;
end;

procedure SessionConfirmBoxMove(var ABox: TSessionConfirmBox;
  ADelta: Integer);
var
  A: TConfirmActionArray;
  N: Integer;
begin
  A := ConfirmStageActions(ABox.Prompt, ABox.Stage);
  N := System.Length(A);
  if N <= 0 then
  begin
    ABox.Selected := 0;
    Exit;
  end;
  Inc(ABox.Selected, ADelta);
  if ABox.Selected < 0 then
    ABox.Selected := 0
  else if ABox.Selected >= N then
    ABox.Selected := N - 1;
end;

procedure SessionConfirmBoxScroll(var ABox: TSessionConfirmBox;
  ADelta: Integer);
begin
  Inc(ABox.Scroll, ADelta);
  if ABox.Scroll < 0 then
    ABox.Scroll := 0
  else if ABox.Scroll > ABox.ScrollMax then
    ABox.Scroll := ABox.ScrollMax;
end;

procedure SessionConfirmBoxSetScrollMax(var ABox: TSessionConfirmBox;
  AMax: Integer);
begin
  if AMax < 0 then
    AMax := 0;
  ABox.ScrollMax := AMax;
  if ABox.Scroll > AMax then
    ABox.Scroll := AMax;
end;

procedure SessionConfirmBoxSetPageLines(var ABox: TSessionConfirmBox;
  APage: Integer);
begin
  if APage < 1 then
    APage := 1;
  ABox.PageLines := APage;
end;

procedure SessionConfirmBoxAppend(var ABox: TSessionConfirmBox;
  const AChar: string);
begin
  ABox.Feedback := ABox.Feedback + AChar;
end;

procedure SessionConfirmBoxBackspace(var ABox: TSessionConfirmBox);
begin
  { 同上：按码点退格，避免拒因串被撕成非法 UTF-8 后进 deny payload。 }
  ABox.Feedback := UTF8TrimLastChar(ABox.Feedback);
end;

procedure SessionConfirmBoxClearFeedback(var ABox: TSessionConfirmBox);
begin
  ABox.Feedback := '';
end;

procedure SessionConfirmBoxNormalize(var ABox: TSessionConfirmBox;
  ACapBytes: Integer);
begin
  ABox.Feedback := SessionConfirmDenyNormalize(ABox.Feedback, ACapBytes);
end;

function SessionConfirmAnswerPayload(AApproved: Boolean;
  const AFeedback: string): string;
begin
  if AApproved then
    Exit('approve');
  if AFeedback <> '' then
    Exit('deny' + #10 + AFeedback);
  Result := 'deny';
end;

function SessionConfirmAnswerPayloadAlways: string;
begin
  Result := 'approve-always';
end;

procedure SessionStatusPreviewTextInto(const AMode: TStatusLineMode;
  const AView: TSessionStatusPreview; var ABuilder: TBufStringBuilder);
begin
  if AMode = slmOff then
    Exit;
  { R-B7：失败 banner 最显著位、无 TTL（不受 NowSec 推进清除、不随视口
    滚走）。先于 CopyHint/RetryNote，任何时间都常驻。空串零扰动。 }
  if AView.FailureNote <> '' then
  begin
    ABuilder.AppendStr(AView.FailureNote);
    ABuilder.AppendStr('  ');
  end;
  { R-B52：待接受的项目层放宽规则提示——同无 TTL。放在失败 banner 之后
    （真失败比「等项目授权」更紧急），CopyHint/RetryNote 之前。空串零扰动。 }
  if AView.ProjectNote <> '' then
  begin
    ABuilder.AppendStr(AView.ProjectNote);
    ABuilder.AppendStr('  ');
  end;
  { 前插段序与旧串接表达式同序（CopyHint 最显著，其次 RetryNote）；
    每段后随双空格分隔，base 为空时也保留该分隔——逐字节等价。 }
  if (AView.CopyHint <> '') and (AView.NowSec < AView.CopyHintUntil) then
  begin
    ABuilder.AppendStr(AView.CopyHint);
    ABuilder.AppendStr('  ');
  end;
  if AView.RetryNote <> '' then
  begin
    ABuilder.AppendStr(AView.RetryNote);
    if AView.RetryRemainS > 0 then
    begin
      ABuilder.AppendStr(' · 等 ');
      ABuilder.AppendInt(AView.RetryRemainS);
      ABuilder.AppendChar('s');
    end;
    ABuilder.AppendStr('  ');
  end;
  TuiStatusLineItemsInto(AView.Status, AView.Items, AView.NowSec, ABuilder);
  if AView.FollowNote <> '' then
  begin
    ABuilder.AppendStr('  ');
    ABuilder.AppendStr(AView.FollowNote);
  end;
end;

function SessionStatusPreviewText(const AMode: TStatusLineMode;
  const AView: TSessionStatusPreview): string;
var
  LBuilder: TBufStringBuilder;
begin
  if AMode = slmOff then
    Exit('');
  LBuilder.Init(256);
  try
    SessionStatusPreviewTextInto(AMode, AView, LBuilder);
    Result := LBuilder.ToString;
  finally
    LBuilder.Done;
  end;
end;

function TuiFailureBannerText(const ASnap: TSessionSnapshot): string;
var
  I, K, N: Integer;
  LastErr: string;
begin
  N := 0;
  LastErr := '';
  for I := 0 to High(ASnap.Messages) do
    for K := 0 to High(ASnap.Messages[I].Parts) do
      if (ASnap.Messages[I].Parts[K].Kind = pkToolResult) and
         (not ASnap.Messages[I].Parts[K].ToolResult.Ok) then
      begin
        Inc(N);
        { 取最后一条失败原因驱动动作（最新失败才是真人要处理的）。 }
        LastErr := string(ASnap.Messages[I].Parts[K].ToolResult.Error);
      end;
  if N = 0 then
    Exit('');
  Result := '✖ ' + IntToStr(N) + ' 工具失败 · ' +
    TuiToolFailureActionOf(LastErr);
end;

end.
