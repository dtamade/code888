unit code888.tui.session.view;

{**
 * 浮层几何 + 显示宽截断单源（session 渲染剥离）。
 * 宽钳制 Min(ScrollW,AMaxW[,AMinW]) + X 居中；CenterBox = Y 居中，
 * BottomBox = Y 底锚 Bottom-H-1；均钳制不越上缘。
 * 截断复用 core 原语；窄路零拷贝直返，宽路一次截断一次拷贝。
 *
 * t17b hub 解耦转接面：session 不再直调 motion/syntax/dirty/img/
 * clipimage/link/app.view/input/review 叶单元实现，一律经本面薄转发
 * （const/out 零拷贝透传，无状态、无资源持有、无异常逃逸）。
 * 对照 grok-build 薄 hub + facet 编排取窄口转发，拒其大而全 Store。
 *}

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.base,
  nextpas.core.exception,
  nextpas.core.text,
  nextpas.core.tui.base,
  nextpas.core.tui.buffer,
  nextpas.core.tui.cell,
  nextpas.core.tui.color,
  nextpas.core.tui.event,
  nextpas.core.tui.modifier,
  nextpas.core.tui.style,
  code888.protocol,
  code888.session,
  code888.tui.app,
  code888.tui.layout,
  code888.tui.theme,
  code888.tui.port,
  code888.tui.keybinds,
  code888.tui.review,
  code888.tui.scrollback.types,
  code888.tui.scrollback.model,
  code888.tui.selection,
  code888.tui.slash,
  code888.tui.render,
  code888.tui.scroll,
  code888.tui.tree,
  code888.tui.session.picker,
  code888.tui.session.input,
  code888.tui.session.export,
  code888.tui.session.state,
  code888.tui.complete,
  code888.tui.statusproc,
  code888.tui.app.status,
  code888.tui.img,
  code888.tui.app.view,
  code888.version;

type
  { 会话门面类型转出口（与叶单元同 underlying 类型；session 接口保留
    叶单元直引保绿，此处别名仅供字段改名减少 churn，不作 uses 收敛口）。 }
  TSessionTheme = code888.tui.theme.TTuiTheme;
  TSessionModel = code888.tui.scrollback.model.TScrollbackModel;
  TSessionRenderer = code888.tui.render.TScrollbackRenderer;
  TSessionSelection = code888.tui.selection.TTextSelection;
  TSessionSlashGroup = code888.tui.slash.TuiSlashGroup;
  TSessionSlashGroupArray = code888.tui.slash.TuiSlashGroupArray;
  TSessionCommandMeta = code888.tui.slash.TuiCommandMeta;
  TSessionCommandMetaArray = code888.tui.slash.TuiCommandMetaArray;
  TSessionScrollHit = code888.tui.scroll.TuiScrollHit;
  TSessionScrollCtrl = code888.tui.scroll.TuiScrollCtrl;
  TSessionScrollRegion = code888.tui.scroll.TuiScrollRegion;
  TSessionScrollState = code888.tui.scroll.TuiScrollState;
  TSessionRenderMermaid = code888.tui.scrollback.types.TRenderMermaid;
  TSessionFoldOptions = code888.tui.scrollback.types.TScrollbackFoldOptions;
  TSessionBlock = code888.tui.scrollback.types.TScrollbackBlock;
  TSessionCompletionArray = code888.tui.complete.TCompletionEntryArray;
  TSessionCompleteDirArray = code888.tui.complete.TDirEntryArray;
  TSessionCompleteEntryArray = code888.tui.complete.TSessionEntryArray;
  TSessionStatusRunner = code888.tui.statusproc.TStatusCmdRunner;
  TSessionLayout = code888.tui.layout.TTuiLayout;
  TSessionResponseTree = code888.tui.tree.TResponseTree;
  TSessionNavTicks = code888.tui.tree.TNavTickArray;
  TSessionReqState = code888.tui.scrollback.types.TReqSpanState;
  TSessionTodoArray = code888.tui.app.TTodoItemArray;
  TSessionDiffItem = code888.tui.tree.TuiDiffItem;
  TSessionDiffStats = code888.tui.tree.TuiDiffStats;
  TSessionKeybinds = code888.tui.keybinds.TKeybindMap;
  TSessionRootIds = code888.tui.tree.TuiRootIdArray;
  TSessionTreeSpanArray = array of TTreeFoldSpan;

type
  { hover 目标（mkMoved 命中测试产物；htMermaidButton = affordance
    [Copy Source] 按钮区间；htLink = OSC8 链接 span；htMermaidNode =
    mermaid 节点盒。旧 hub 枚举原样迁入，hub 侧经别名沿用。） }
  THoverTarget = (htNone, htMermaidButton, htLink, htMermaidNode);

procedure BoxWidthX(const ALayout: TTuiLayout; AMaxW, AMinW: Integer;
  out ABoxW, AX: Integer);
function CenterBox(const ALayout: TTuiLayout; AMaxW, ABoxH: Integer;
  AMinW: Integer = 0): TRect;
function BottomBox(const ALayout: TTuiLayout; AMaxW, ABoxH: Integer;
  AMinW: Integer = 0): TRect;
function ClipToWidth(const S: string; AWidth: Integer): string;
function ClipToWidthEllipsis(const S: string; AWidth: Integer): string;

{ t17b：motion 窄口（session 动画帧/ spinner /呼吸/shimmer 唯一入口）。 }
function SessionViewAnimFrame(ANowSec: Double): QWord;
function SessionViewSpinnerChar(AFrame: QWord): string;
function SessionViewBreathing(AFrame: QWord): Single;
function SessionViewShimmer(AFrame: QWord): Single;
{ 渲染时钟门纯函数（动画开关 ∧ 非拖拽 ∧ turn 活跃；三调用点同谓词）。 }
function SessionViewAnimGate(AAnimEnabled, AScrollDrag,
  ATurnActive: Boolean): Boolean;

{ t17b：dirty 窄口（直写 cell 后的行标记唯一入口）。 }
procedure SessionViewMarkDirty(ABuf: TBuffer; AY: Integer);

{ t17b：link 窄口（零拷贝扫描封装；out 入口恒 nil，直设 64，无复用）。 }
function SessionViewScanLinks(var ABuf: TBuffer; const ATheme: TTuiTheme;
  const ARoot, AHome: string; AHoverRow, AHoverCol: Integer;
  out AOverlay: TTuiLinkOverlay): Integer;

{ t17b：img/clipimage 窄口（粘贴路径形状/占位符/mime/上限/剪贴板读图）。 }
function SessionViewLooksLikeImagePath(const APaste: string;
  out APath: string): Boolean;
function SessionViewExtractPlaceholders(const AText: string): TTuiImageRefs;
function SessionViewImagePlaceholder(const APath: string;
  ANumber: Integer): string;
function SessionViewImageMimeOfBytes(const AData: TBytes): string;
function SessionViewMaxImageBytes: Integer;
function SessionViewReadClipboardImage: TBytes;
{ 刀 58：mime → 扩展名纯映射（jpeg→.jpg/gif→.gif/webp→.webp/其余→.png；
  与会话直粘旧内联分支逐字节一致）。 }
function SessionViewImageExtOfMime(const AMime: string): string;

{ t17b：view-mode 窄口（session 不直命名 smFollow/smFixed 枚举值）。 }
function SessionViewIsFollow(const AView: TTuiViewState): Boolean;
procedure SessionViewSetFollow(var AView: TTuiViewState);
procedure SessionViewSetFixed(var AView: TTuiViewState);

{ t17b：key 映射窄口（session 不直命名 TTuiInputMap 类型）。 }
function SessionViewMapKey(const AKey: TKeyEvent; AViewH: Integer;
  const ABinds: TKeybindMap; out AAction: TTuiAction; out AArg: Int64;
  out AArgStr: string): Boolean;
function SessionViewDefaultKeybinds: TKeybindMap;

{ t17b：tree 构造窄口（session 不直引 tree 叶单元实现）。 }
function SessionViewBuildTree(const ASnap: TSessionSnapshot): TResponseTree;

{ t17b：mermaid 设置解析窄口（session 不直引 syntax 叶单元）。 }
function SessionViewParseMermaid(const AValue: string): TRenderMermaid;

{ t17b：selection 纯函数窄口（session 不直引 selection 叶单元）。 }
function SessionViewSelNormalize(const ASel: TTextSelection): TTextSelection;
function SessionViewSelText(const ALines: array of string;
  const ASel: TTextSelection): string;
procedure SessionViewSelBegin(var ASel: TTextSelection; const APos: TPosition);
procedure SessionViewSelExtend(var ASel: TTextSelection; const APos: TPosition);
procedure SessionViewSelClear(var ASel: TTextSelection);
procedure SessionViewSelWord(const ALine: string; ACol: Integer;
  out AStart, ALen: Integer);
procedure SessionViewSelLine(const ALine: string; out AStart, ALen: Integer);
function SessionViewSelPos(AX, AY: Integer): TPosition;

{ t17b：review 窄口（复核状态机/补丁/渲染/预览唯一入口）。 }
procedure SessionViewReviewOpen(var S: TReviewState;
  const AHunks: array of TReviewHunk; ADefaultAccept: Boolean);
procedure SessionViewReviewClose(var S: TReviewState);
function SessionViewReviewKey(var S: TReviewState; AKey: TReviewKey): Boolean;
function SessionViewReviewReversePatch(const S: TReviewState): string;
function SessionViewReviewRenderRows(const S: TReviewState): TStringArray;
function SessionViewReviewTranscript(const AMsgs: array of TMessage;
  AMaxLines: Integer): TStringArray;
{ K4.4 压缩段显示侧 relay（含压缩标记行前置；无压缩与旧入口一致）。 }
function SessionViewReviewTranscriptEx(const AMsgs: array of TMessage;
  AMaxLines, ACompactedTotal: Integer): TStringArray;
{ K4.4 hunk 身份复键 relay（刷新重查后 Accepted 按身份保留）。 }
procedure SessionViewReviewRekey(var S: TReviewState;
  const ANewHunks: array of TReviewHunk; ADefaultAccept: Boolean);
{ t15 桥 hunk → 复核 hunk 纯拷贝（空行 hunk 丢弃；const 零拷贝；
  与 OpenReviewDiff 旧内联循环逐字节一致；字段 1:1 同构）。 }
function SessionViewReviewCopyHunks(
  const AQ: array of TWorkspaceDiffHunk): TReviewHunkArray;
{ 复核差异发现装配（与 OpenReviewDiff 旧内联一致；返回打开消息；
  AReader=nil 或 AAccepted=已接受皆直接开空复核；AQ/QErr 经 DiffQuery
  现取由调用方注入——view 不直引 IWorkspaceRead，消单元循环）。 }
type
  TSessionDiffQueryFn = function(const ARoot, ARev: string;
    out AHunks: TWorkspaceDiffHunkArray; out AErr: string): Boolean of object;
procedure SessionViewReviewDiscover(var AReview: TReviewState;
  var ASessionAccept: Boolean; AReaderAssigned: Boolean;
  AOnQuery: TSessionDiffQueryFn;
  out AMessage: string);
{ 复核决策装配（与 ApplyReviewDecision 旧内联一致；返回 effect 数；
  cancel 直写 AEffects 槽（efCancelRun；与旧 PushCancel 同源）；
  AOnRestore=nil 即 fail-closed；view 不直引 dispatch）。 }
type
  TSessionReviewCloseFn = procedure of object;
  TSessionReviewRestoreFn = function(const APatch: string): string of object;
function SessionViewReviewDecide(var AReview: TReviewState;
  var ASessionAccept: Boolean; AOnClose: TSessionReviewCloseFn;
  AOnRestore: TSessionReviewRestoreFn;
  out AEffects: array of TTuiEffect): Integer;
{ dispatch 消息装配（与 ApplyMsg 旧内联一致；返回 effect 数；
  taEnter/taSlashCommand/taModalAction/taSlashTab 四分支 + 编辑直达 +
  其余直通；editor/补全/载荷/跳转经回调注入——view 不直引
  composer/input/export/dispatch，消单元循环）。 }
type
  TSessionMsgDispatchFn = function(const AMsg: TTuiMsg; ANowSec: Double;
    out AEffects: array of TTuiEffect): Integer of object;
  TSessionMsgEditorFn = procedure(const AMsg: TTuiMsg;
    out AEffects: array of TTuiEffect; out AHandled: Boolean) of object;
  TSessionMsgEnterFn = procedure(const AMsg: TTuiMsg) of object;
  TSessionMsgSlashCmdFn = procedure(const AMsg: TTuiMsg) of object;
  TSessionMsgModalFn = function(const AMsg: TTuiMsg;
    out AEffects: array of TTuiEffect): Integer of object;
  TSessionMsgSlashTabFn = procedure(const AMsg: TTuiMsg) of object;
function SessionViewDispatchMsg(const AMsg: TTuiMsg; AIsEdit: Boolean;
  AOnEditor: TSessionMsgEditorFn; AOnDispatch: TSessionMsgDispatchFn;
  AOnEnter: TSessionMsgEnterFn; AOnSlashCmd: TSessionMsgSlashCmdFn;
  AOnModal: TSessionMsgModalFn; AOnSlashTab: TSessionMsgSlashTabFn;
  ANowSec: Double; out AEffects: array of TTuiEffect): Integer;
{ 帧装配（与 Render 旧内联一致；布局计算 + 视口/滚动/未读落账 +
  导航环 + 视口 + 滚动条 + 面板 + 覆盖层顺序装配；段绘制经回调注入——
  view 不直引段绘制，消单元循环）。 }
type
  TSessionFrameNavFn = procedure(const ALayout: TSessionLayout) of object;
  TSessionFrameViewportFn = procedure(ABuf: TBuffer;
    const ALayout: TSessionLayout) of object;
  TSessionFrameScrollFn = procedure(ABuf: TBuffer;
    const ALayout: TSessionLayout; const ATrack: TRect;
    const ARegion: TSessionScrollRegion) of object;
  TSessionFramePanelsFn = procedure(ABuf: TBuffer;
    const ALayout: TSessionLayout) of object;
  TSessionFrameOverlaysFn = procedure(ABuf: TBuffer;
    const ALayout: TSessionLayout) of object;
procedure SessionViewFrameRender(ABuf: TBuffer; AWidth, AHeight: Integer;
  APanelsVisible: Boolean; AEditorLines: Integer;
  var AViewport: TSessionViewport; var AScroll: TSessionScrollState;
  const AModel: TSessionModel; ARenderer: TSessionRenderer;
  var AUnseen: TSessionUnseen; const AView: TTuiViewState;
  const AFollow: TSessionFollowAnchor;
  AOnNavRing: TSessionFrameNavFn; AOnViewport: TSessionFrameViewportFn;
  AOnScroll: TSessionFrameScrollFn; AOnPanels: TSessionFramePanelsFn;
  AOnOverlays: TSessionFrameOverlaysFn);

{ todo 行语义窄口（状态样式/标记/优先级；门面类型直见，纯映射零拷贝）。 }
function SessionViewTodoStyle(const AStatus: string;
  const ATheme: TSessionTheme): TStyle;
function SessionViewTodoMark(const AStatus: string): string;
function SessionViewTodoPriorityMark(const APriority: string): string;
{ D3 请求终态窄口（根失败/尾根活跃/其余完成；const 树零拷贝）。 }
function SessionViewRootReqState(const ATree: TSessionResponseTree;
  ARootNode, ALastRoot: Integer; ATurnActive: Boolean): TSessionReqState;
{ S22 尾根查找纯函数（Nodes 末个 rkRoot；无 → -1；const 树零拷贝）。 }
function SessionViewLastRoot(const ATree: TSessionResponseTree): Integer;
{ S46 工作台容器判定纯函数（窄断点或矮高类 → 非工作台；const 布局零拷贝）。 }
function SessionViewWorkbenchActive(const ALayout: TSessionLayout): Boolean;
{ B4 待办未完计数纯函数（pending/in_progress 计数；const 零拷贝）。 }
function SessionViewTodoOpenCount(const ATodo: TSessionTodoArray): Integer;
{ S22 折叠成员判定纯函数（id ∈ 折叠集；const 零拷贝）。 }
function SessionViewFoldContains(const AFoldIds: array of string;
  const AId: string): Boolean;
{ 子代理耗时纯函数（running 用当前秒推进；done/failed 用完成时刻；
  负值 clamp 0；与会话行旧内联分支逐字节一致）。 }
function SessionViewSubagentElapsedSec(AIsRunning: Boolean; ANowSec,
  AStartedAt, ADoneAt: Double): Int64;
{ 提示行文本纯函数（常文 + 按宽截断；字节语义与旧内联一致）。 }
function SessionViewHintText(AWidth: Integer): string;
{ 确认框标题纯函数（doom-loop 展示名映射 + 前缀；截断由调用方按盒宽做）。 }
function SessionViewConfirmTitle(const ATool: string): string;
{ 复核脚注纯函数（Message 非空直显；否则按决策映射；空决策回操作提示）。 }
function SessionViewReviewHint(const AMessage: string;
  ADecision: TReviewDecision): string;
{ 确认框理由行纯函数（原文直出；截断口径仍由调用方 ClipToWidth 单点执行）。 }
function SessionViewConfirmReasonText(const AReason: string): string;
{ 确认框理由输入行纯函数（'> ' + 理由 + 光标；截断仍由调用方单点执行）。 }
function SessionViewConfirmInputText(const AFeedback: string): string;
{ 确认框底行动作文本纯函数（反馈态提交行/常规态动作行/拒行；
  与 RenderConfirmBox 旧内联逐字节一致）。 }
function SessionViewConfirmFeedbackRow: string;
function SessionViewConfirmActionRow: string;
function SessionViewConfirmDenyRow: string;
{ 确认框整盒绘制（标题/理由/分隔/输入或动作两行；按盒宽-2 截断；
  与 RenderConfirmBox 旧内联逐字节一致；调用方只算盒几何）。 }
procedure SessionViewConfirmBoxRender(ABuf: TBuffer; LX, LY, LBoxW: Integer;
  const ATool, AReason, AFeedback: string; AFeedbackMode: Boolean;
  const ATheme: TSessionTheme);
{ 复核框高纯函数（行数 + 3，下限 5；与旧内联逐字节一致）。 }
function SessionViewReviewBoxHeight(ARowN: Integer): Integer;
{ 侧栏面板标题纯函数（原文 + 按宽截断；字节语义与旧内联一致）。 }
function SessionViewPanelTitleText(const ATitle: string; AWidth: Integer): string;
{ 新内容指示纯函数（▼ N new 回底提示；N<=0 回空串，调用方判非空写行）。 }
function SessionViewUnseenText(AUnseen: Integer): string;
{ 子代理名称列宽纯函数（宽 − 耗时长 − 2，下限 1；与旧内联逐字节一致）。 }
function SessionViewSubagentNameWidth(AWidth, ADurLen: Integer): Integer;
{ 状态行工作台后缀纯函数（预览 + 双空格 + 快捷键提示；与旧内联逐字节一致）。 }
function SessionViewStatusWBText(const APreview: string): string;
{ 状态行截断纯函数（预留动画 7 列，spinner 永不被砍；与旧内联逐字节一致）。 }
function SessionViewStatusTruncated(const AText: string; AAvail: Integer): string;
{ shimmer 扫描带纯函数（band=5；末端钳制文本长；与旧内联逐字节一致）。 }
procedure SessionViewShimmerBand(AShimmer: Single; ATextLen: Integer;
  out ABandPos, AEnd: Integer);
{ 工作台顶边纯函数（标题 + 优化态 + 提示 + 补 ─ 至宽-1；与旧内联逐字节一致）。 }
function SessionViewWorkbenchTopText(AWidth: Integer; AOptimizing: Boolean;
  const AHint: string): string;
{ 工作台底边纯函数（╰ + 补 ─ + ╯；与旧内联逐字节一致）。 }
function SessionViewWorkbenchBottomText(AWidth: Integer): string;
{ 切换条标签纯函数（[name]；与旧内联逐字节一致）。 }
function SessionViewTabLabel(const AName: string): string;
{ 切换条整行绘制（HSep 底 + '├─' + 五标签，激活 accent 高亮；
  与 RenderTabbar 旧内联逐字节一致；调用方只判 WorkbenchActive）。 }
procedure SessionViewTabbarRender(ABuf: TBuffer; LRow, LWBX, LWBW, LWBRight: Integer;
  AActive: TTuiSubview; const ATheme: TSessionTheme);
{ 工作台竖边整块（容器内各行左右 '│'；与旧内联循环逐字节一致）。 }
procedure SessionViewWorkbenchSidesRender(ABuf: TBuffer; LWBX, LWBRight,
  LTop, LBottom: Integer; const ATheme: TSessionTheme);
{ 折叠选项纯构造（行数/组上限 + 展开集；与 RenderViewport 旧内联逐字节一致）。 }
function SessionViewFoldOptions(const AExpanded: array of Int64): TSessionFoldOptions;
{ 树折叠 spans 纯构造（全根：摘要/折叠/终态；边框计数调用方另取；
  const 树/折叠集/终态缓存零拷贝；ATurnActive 由调用方 TuiTurnActive 注入）。 }
function SessionViewTreeFoldSpans(const ATree: TSessionResponseTree;
  const AFoldIds: array of string; const ARootStates: array of TSessionReqState;
  ATurnActive: Boolean; ASummaryWidth: Integer): TSessionTreeSpanArray;
{ 边框行配对计数纯函数（未折叠根 ×2；窄屏缺失属近似，与旧内联一致）。 }
function SessionViewChromeRows(const ASpans: array of TTreeFoldSpan): Integer;
{ 导航环字形+样式纯装配（字形恒代表终态：x 失败/* 进行中/o 其余；
  当前/hover 只加粗不换形；与 PaintNavRing 旧内联逐字节一致）。 }
procedure SessionViewNavCell(AState: TSessionReqState; const ATheme: TSessionTheme;
  AHot: Boolean; out AGlyph: string; out AStyle: TStyle);
{ 滚动条显隐/换行宽纯函数（可见 = 总行 > 区高；可见时 wrap 宽 -1 让 1 列槽位；
  与 Render 旧内联逐字节一致）。 }
function SessionViewScrollActive(ATotal: Int64; AHeight: Integer): Boolean;
function SessionViewWrapWidth(ABufWidth: Integer; AActive: Boolean): Integer;
{ 滚动条槽位区纯装配（Total/Visible/Offset 落账 + 滑块槽 rect；
  与 ApplyMouse mkDown 旧内联逐字节一致；调用方随后 Hit 判定）。 }
procedure SessionViewScrollRegion(out ARegion: TSessionScrollRegion;
  ATotal: Int64; AVisible: Integer; AOffset: Int64);
{ 滚轮 follow 物化（滚动条活动且 follow 态 → Offset 落 Total-H；
  与 ApplyMouse 滚轮段旧内联逐字节一致；调用方随后 ScrollBy 消息）。 }
procedure SessionViewWheelAnchor(var AView: TTuiViewState;
  ATotal: Int64; AH: Integer);
{ 滚动条槽位双 rect 纯几何（LTrack = buffer 坐标渲染用；
  AStored = 视口坐标命中测试用，Y=0 为滚动区首行；
  与 Render 旧内联两 Make 逐字节一致）。 }
procedure SessionViewScrollTrack(const AScroll: TRect;
  out ALTrack, AStored: TRect);
{ 状态行整框绘制（清底/主体/shimmer/呼吸光标；与 RenderStatusLine
  旧内联逐字节一致；调用方传预览文本+时钟快照；LSpin=动画帧字形，
  动画关时传 ''）。 }
procedure SessionViewStatusLineRender(ABuf: TBuffer; LX0, LXMax, LStatusY: Integer;
  const AText, ASpin: string; AAvail: Integer; AAnimOn: Boolean;
  AFrame: QWord; const ATheme: TSessionTheme);
{ 悬停按钮格样式合并（CellApplyStyle 合并语义：Modifier + AddMod - SubMod；
  剥修饰必须走 SubMod——AddMod=[] 会保留旧位；与 ApplyHoverHighlight/
  StripHoverButton 旧内联逐字节一致；AHot=True 加粗+下划线 else 剥除）。 }
function SessionViewHoverBtnStyle(const ACell: TCell;
  AHot: Boolean): TStyle;
{ 悬停按钮格绘制（nil 格回 False；否则合并样式直写按钮文本；
  与两处旧内联尾段逐字节一致；BtnRow 记账留调用方）。 }
function SessionViewHoverBtnPaint(ABuf: TBuffer; ALBX, ALRow, ALBtnW: Integer;
  const AText: string; AHot: Boolean): Boolean;
{ 悬停按钮槽几何（LBX=按钮列；LBtnW=可见宽按右界截断；无效回 False；
  与 ApplyHoverHighlight/StripHoverButton 旧内联几何段逐字节一致）。 }
function SessionViewHoverBtnGeom(AScrollX, AScrollW, AScrollY, ARowY: Integer;
  out ALBX, ALBtnW, ALRow: Integer): Boolean;
{ 节点 span 加粗/剥粗（整段直写 Modifier +mbBold；nil 格跳过；
  与 ApplyNodeHoverHighlight 旧内联列循环逐字节一致）。 }
procedure SessionViewNodeSpanBold(ABuf: TBuffer; ALX0, ALX1, ALBufRow: Integer;
  AHot: Boolean);
{ hover 位置所在节点下标（-1=无；TuiMermaidNodeHit 经 NodeHits 取 NodeIdx；
  与 ApplyNodeHoverHighlight 首遍逐字节一致）。 }
function SessionViewHoverNodeIdx(const AModel: TSessionModel;
  ABlock, ALocal, ACol: Integer): Integer;
{ 复核接受记忆（会话接受 → 置记忆位；与 ApplyReviewDecision 旧内联一致；
  调用方随后算逆补丁；const 判定零拷贝）。 }
procedure SessionViewReviewNoteSession(var AAccept: Boolean;
  ADecision: TReviewDecision);
{ 状态行 X 区间纯函数（工作台态走容器内缩 2+Pad；裸行走 Status rect+Pad；
  末端钳制不倒挂；与旧内联逐字节一致）。 }
procedure SessionViewStatusSpan(const ALayout: TSessionLayout; AWorkbench: Boolean;
  APad: Integer; out AX0, AXMax: Integer);
{ 状态行主体+spinner 后缀纯函数（截断预留动画 7 列；动画关则无后缀）。 }
function SessionViewStatusBodyText(const APreview, ASpin: string;
  AAvail: Integer; AAnimOn: Boolean): string;
{ 呼吸光标可见判定纯函数（文本+1 列仍在区间内；与旧内联逐字节一致）。 }
function SessionViewStatusCursorOn(const AText: string; AAvail: Integer): Boolean;
{ slash 行前缀纯函数（选中 '▸ ' 否则两空格；与旧内联逐字节一致）。 }
function SessionViewSlashRowMark(ASelected: Boolean): string;
{ slash 行选中后缀纯函数（'  ▸ '+名+描述；列超宽回空串不写行）。 }
function SessionViewSlashSelSuffix(const AName, ADesc: string;
  ACol, AWidth: Integer): string;
{ slash 命令名 fuzzy 命中绘制（命中字节反色，其余常规；返回写入列数；
  与 TuiSession.WriteSlashName 旧内联逐字节一致；主题调用方注入）。 }
function SessionViewWriteSlashName(ABuf: TBuffer; ARow, ACol: Integer;
  const AName: string; const AHits: array of Integer;
  const ATheme: TSessionTheme): Integer;
{ slash 组+命令行块共享绘制（Overlay/内嵌菜单共用；组头 Dim，行选中
  Text/Primary 反色否则常规，描述右对齐 Soft；返回推进后行号；
  AWidth = 内容宽，ARowBase = 起始行，AHintRow = 排他下界）。 }
function SessionViewSlashGroupRows(ABuf: TBuffer;
  const AMatched: array of TSessionCommandMeta;
  const AGroups: array of TSessionSlashGroup; ASelIdx: Integer;
  const AFilter: string; AWidth, ARowBase, AHintRow: Integer;
  const ATheme: TSessionTheme): Integer;
{ picker 条目行版式纯装配（右侧元文本 cell 宽量一次；左标题按余量截断；
  ABoxW = 盒宽，AX = 盒左；返回裁后左标题 + 元文本列；与旧内联一致）。 }
procedure SessionViewPickerEntryLayout(const ATitle, AMeta: string;
  ABoxW, AX: Integer; out ALeft: string; out AXMeta: Integer);
{ picker 预览块绘制（分隔行 + 缓存行直绘，下缘钳制；返回推进后行号）。 }
function SessionViewPickerPreviewRows(ABuf: TBuffer; AX, ARow, ABottom: Integer;
  const ALines: array of string; const ATheme: TSessionTheme): Integer;
{ picker 列表行块绘制（组头行 + 条目行，只绘 [LTop..LBottom] 窗口；
  空态 '(no matches)' 占位；返回推进后行号；
  与 RenderRecentPicker 旧内联循环逐字节一致；AGroups 与 AFiltered 等长，
  由调用方 PickerGroupOf 逐项预填）。 }
function SessionViewPickerListRows(ABuf: TBuffer; LX, LRow, ABottomEdge, LBoxW,
  LTop, LBottom, ASel: Integer; const AMetas: TSessionMetaArray;
  const AFiltered: array of Integer; const AGroups: array of Integer;
  const ATheme: TSessionTheme): Integer;
{ 模态行块绘制（搜索命中/对比结果/候选/对话节点四段共用；按盒宽-2 截断，
  选中 Focus 否则 Dim/Surface，下缘钳制；返回推进后行号；
  与 RenderModal 旧内联四循环逐字节一致；ASel = -1 表无选中）。 }
function SessionViewModalRows(ABuf: TBuffer; LX, ARow, ABottomLimit, ABoxW,
  ASel: Integer; const ATexts: array of string;
  const ATheme: TSessionTheme): Integer;
{ 模态动作栏样式（可用 Focus，否则 Dim/Surface；[jump]/[select]/[close]
  三段共用；可用判定由 export JumpOn/SelectOn/NoDiff 侧守）。 }
function SessionViewModalActionStyle(AOn: Boolean;
  const ATheme: TSessionTheme): TStyle;
{ 模态对话段盒几何（BoxH = 节点 + 4；Y = 底锚 56 宽；
  与 RenderModal 对话段旧内联逐字节一致）。 }
procedure SessionViewModalDialogGeom(const ALayout: TSessionLayout;
  LSub: Integer; out ABoxH, AY: Integer);
{ 模态对话段整块绘制（标题/节点行块/统计脚注/分隔/动作栏；行文由 export
  批量构造后传入，截断与样式内聚此处；与 RenderModal 对话段旧内联逐字节
  一致；调用方只算节点集与盒几何）。 }
procedure SessionViewModalDialogRender(ABuf: TBuffer; LX, LY, LBoxW, LBoxH: Integer;
  const ATitle: string; const ARowTexts: array of string;
  const AFooter, AAction: string; const ATheme: TSessionTheme);
{ 下一图片占位序号（composer 现有占位符数 + 1；刀 57/刀 58 两路共用；
  与 PasteToComposer/TryPasteClipboardImage 旧内联一致）。 }
function SessionViewNextPlaceholderNo(const AText: string): Integer;
{ slash 覆盖层中段（空态单行 else 组块共享绘制；返回推进后行号；
  与 RenderSlashOverlay 旧内联中段逐字节一致）。 }
function SessionViewSlashOverlayBody(ABuf: TBuffer;
  const AMatched: array of TSessionCommandMeta;
  const AGroups: array of TSessionSlashGroup; ASelIdx: Integer;
  const AFilter: string; AWidth, ARowBase, AHintRow: Integer;
  const ATheme: TSessionTheme): Integer;
{ slash 覆盖层尾段（提示行 + filter 行 + 下方清残；X=0 系；
  与 RenderSlashOverlay 旧内联尾段逐字节一致；ATopRow 整体出参）。 }
procedure SessionViewSlashOverlayTail(ABuf: TBuffer; const AFilter: string;
  ARowBase: Integer; var ATopRow: Integer; AHintRow, AScrollY, AWidth: Integer;
  const ATheme: TSessionTheme);
{ slash 菜单头段（提示行 + 空态行；AMatchedEmpty=无匹配；
  与 RenderSlashMenu 旧内联头段逐字节一致；ARowBase 整体出参）。 }
procedure SessionViewSlashMenuHead(ABuf: TBuffer; var ARowBase: Integer;
  ATopRow, AHintRow, AWidth: Integer; AMatchedEmpty: Boolean;
  const ATheme: TSessionTheme);
{ slash 菜单尾段（filter 行 + 选中后缀 + 列表区清残；X=0 系；
  AShortBar=区高1并入 '  · Esc 关闭'；与旧内联尾段逐字节一致）。 }
procedure SessionViewSlashMenuTail(ABuf: TBuffer; const AFilter, ASuffix: string;
  ATopRow, AHintRow, ARowBase, ASubX, ASubW: Integer; AShortBar: Boolean;
  const ATheme: TSessionTheme);
{ 模态搜索段整块绘制（标题/查询行/命中区/分隔/动作栏；行文批量传入；
  与 RenderModal 搜索段旧内联逐字节一致；0 命中空态占位行内聚此处）。 }
procedure SessionViewModalSearchRender(ABuf: TBuffer; LX, LY, LBoxW, LBoxH: Integer;
  const ATitle, AQuery: string; ASel: Integer;
  const ARowTexts: array of string; AJumpOn: Boolean;
  const ATheme: TSessionTheme);
{ 模态对比结果段整块绘制（标题/统计行/空差或差异行块/分隔/动作栏；
  与 RenderModal 对比结果段旧内联逐字节一致）。 }
procedure SessionViewModalDiffResultRender(ABuf: TBuffer;
  LX, LY, LBoxW, LBoxH: Integer; const ATitle, AStatsLine: string;
  ASel: Integer; const ARowTexts: array of string; ANoDiff: Boolean;
  const ATheme: TSessionTheme);
{ 模态对比候选段整块绘制（标题/空态或计数+候选行块/分隔/动作栏；
  与 RenderModal 对比候选段旧内联逐字节一致）。 }
procedure SessionViewModalDiffPickerRender(ABuf: TBuffer;
  LX, LY, LBoxW, LBoxH: Integer; const ATitle, ACandCount: string;
  ASel: Integer; const ARowTexts: array of string; ASelectOn: Boolean;
  const ATheme: TSessionTheme);
{ todo 空态/全成/溢出文本纯函数（与旧内联逐字节一致；截断仍由调用方单点执行）。 }
function SessionViewTodoEmptyText: string;
function SessionViewTodoDoneText(ATotal: Integer): string;
function SessionViewTodoMoreText(AMore: Integer): string;
function SessionViewTodoRowText(const AStatus, APriority, AContent: string): string;
function SessionViewTodoMoreAt(ARow, ABottom, ARemain: Integer): Boolean;
{ plan 空态纯函数（与旧内联逐字节一致）。 }
function SessionViewPlanEmptyText: string;
{ 子代理视图空态/行文本纯函数（行按宽-2 截断；与旧内联逐字节一致）。 }
function SessionViewSubagentEmptyText: string;
function SessionViewSubagentRowText(const AName: string; AWidth: Integer): string;
{ 侧栏行文本纯函数群（RenderSide 四面板共用；const 零拷贝）。
  LineText = 空值回落 + 按宽截断（model/session/空工具占位共用）；
  ToolRow = '▸ '+工具名按宽截断；
  PanelFits = 面板剩余高整块容纳判定（Bottom-Row>=MinH）；
  BudgetNextRow = Budget 面板后下一行（双行/单行/隐藏三态）；
  SubagentMark = 状态点字形（● 运行/✗ 失败/○ 其余；样式留 hub 主题判定）。 }
function SessionViewSideLineText(const S, AFallback: string; AWidth: Integer): string;
function SessionViewToolRowText(const ATool: string; AWidth: Integer): string;
function SessionViewSidePanelFits(ARow, ABottom: Integer): Boolean;
function SessionViewSideBudgetNextRow(ATop, ASideH: Integer): Integer;
function SessionViewSubagentMark(AStatus: TSubagentStatus): string;
{ 子代理行整行绘制（状态点 + 名称 + 右对齐耗时；与 RenderSubagentRow
  旧内联逐字节一致；ANowSec 由调用方时钟注入）。 }
procedure SessionViewSubagentRowRender(ABuf: TBuffer; AX, ARow, AWidth: Integer;
  const ASub: TSubagentInfo; const ATheme: TSessionTheme; ANowSec: Double);
{ 侧栏 Budget 面板整块（标题 + 占位条；高度不够整块隐藏；与旧内联一致）。 }
procedure SessionViewSideBudgetRender(ABuf: TBuffer; LX, LY, AWidth, AHeight: Integer;
  ABudgetPct: Integer; const ATheme: TSessionTheme);
{ 侧栏 Context 面板整块（标题 + model/session 两行；容纳不够整块隐藏；
  返回推进后行号；与旧内联一致）。 }
function SessionViewSideContextRender(ABuf: TBuffer; LX, LRow, ABottom, AWidth: Integer;
  const AModel, ASessionId: string; const ATheme: TSessionTheme): Integer;
{ 侧栏 Tools 面板整块（标题 + 空占位/工具行；容纳不够整块隐藏；
  返回推进后行号；与旧内联一致）。 }
function SessionViewSideToolsRender(ABuf: TBuffer; LX, LRow, ABottom, AWidth: Integer;
  const ATools: array of string; const ATheme: TSessionTheme): Integer;
{ 侧栏 Subagents 面板整块（空态整块隐藏；容纳不够整块隐藏；
  返回推进后行号；行经 SubagentRowRender 内聚）。 }
function SessionViewSideSubagentsRender(ABuf: TBuffer; LX, LRow, ABottom, AWidth: Integer;
  const ASubs: array of TSubagentInfo; const ATheme: TSessionTheme;
  ANowSec: Double): Integer;
{ todo 列表整块绘制（空态/全成/溢出+行 + 选中❯；与 RenderTodoView
  旧内联逐字节一致；ASel = 选中下标）。 }
procedure SessionViewTodoRowsRender(ABuf: TBuffer; AX, ATop, ABottom, AWidth,
  ASel: Integer; const ATodo: TSessionTodoArray; const ATheme: TSessionTheme);
{ 补全面板整块绘制（标题 + 候选行 + 选中高亮；与 RenderCompletion
  旧内联逐字节一致；关面板直接返回）。 }
procedure SessionViewCompletionRender(ABuf: TBuffer;
  const ALayout: TSessionLayout; const ABox: TSessionCompletionBox;
  const ATheme: TSessionTheme);
{ plan 子视图整块绘制（空态占位 / 按行切分逐行写入；与 RenderPlanView
  旧内联逐字节一致）。 }
procedure SessionViewPlanRender(ABuf: TBuffer; const ALayout: TSessionLayout;
  const APlan: string; const ATheme: TSessionTheme);
{ 子代理子视图整块绘制（空态占位 / 行列表；与 RenderSubagentsView
  旧内联逐字节一致）。 }
procedure SessionViewSubagentsViewRender(ABuf: TBuffer;
  const ALayout: TSessionLayout; const ASubs: array of TSubagentInfo;
  const ATheme: TSessionTheme);
{ 会话 picker 整块绘制（标题 + 分组列表 + transcript 预览；与
  RenderRecentPicker 旧内联逐字节一致；关 picker 直接返回；
  AData var 参回写滚动顶；ANowIso = 分组基准；ARenameText = 行编器内容）。 }
procedure SessionViewRecentPickerRender(ABuf: TBuffer;
  const ALayout: TSessionLayout; var AData: TSessionPickerData;
  const ARecent: TTuiRecentState; const ANowIso, ARenameText: string;
  ARenameMode: Boolean; ARenameTarget: Integer; ARenameFailHint: Boolean;
  AMoveMode: Boolean; AMoveTarget: Integer; AMoveFailHint: Boolean;
  AMoveWithChanges: Boolean; const ATheme: TSessionTheme);
{ slash 覆盖层整块绘制（窄/短档回退：scrollback 底部自顶向下写；
  与 RenderSlashOverlay 旧内联逐字节一致；匹配表经 input 现构造）。 }
procedure SessionViewSlashOverlayRender(ABuf: TBuffer;
  const ALayout: TSessionLayout; const AFilter: string; ASel: Integer;
  const ATheme: TSessionTheme);
{ slash 菜单整块绘制（宽档子视图区内嵌 / 窄档回退覆盖层；
  与 RenderSlashMenu 旧内联逐字节一致；ASlashMode 关直接返回）。 }
procedure SessionViewSlashMenuRender(ABuf: TBuffer;
  const ALayout: TSessionLayout; ASlashMode: Boolean; const AFilter: string;
  ASel: Integer; const ATheme: TSessionTheme);
{ 对话模态整块绘制（搜索 / 对比两阶段 / 对话段三分支；与 RenderModal
  旧内联逐字节一致；空根或无效根直接返回；根下标经 export 现解）。 }
procedure SessionViewModalRender(ABuf: TBuffer; const ALayout: TSessionLayout;
  const AModal: TTuiModalState; const ACache: TSessionModalCache;
  const ATree: TSessionResponseTree; const AModel: TSessionModel;
  const ATheme: TSessionTheme);
{ 视口首行（跟随/钉底按视图行锚定；与 ViewRow0 旧内联一致）。 }
function SessionViewRow0(ATotalRows, AChromeRows, ASlack: Int64;
  AHeight: Integer; const AView: TTuiViewState): Int64;
{ 视口坐标 → 块 + 块内逻辑行 + 列（与 LocateViewPos 旧内联一致；
  ARenderer 仅借用不持有）。 }
function SessionViewLocatePos(ARow0: Int64; AViewH: Integer;
  const AModel: TSessionModel; ARenderer: TSessionRenderer;
  AX, AY: Integer; out ABlock, ALocal, ACol: Integer): Boolean;
{ hover 命中测试（与 HoverHitAt 旧内联一致；AViewTop = 视口屏顶）。 }
function SessionViewHoverHit(const AModel: TSessionModel; ARow0: Int64;
  AViewH, AViewTop: Integer; ARenderer: TSessionRenderer;
  const ASpans: TTuiLinkOverlay; AX, AY: Integer;
  out ALinkIdx, ANodeIdx: Integer): THoverTarget;
{ 渲染后置 affordance 高亮（与 ApplyHoverHighlight 旧内联一致；
  AHover var 参回写 BtnRow 记账）。 }
procedure SessionViewHoverHighlight(ABuf: TBuffer; const AScroll: TRect;
  var AHover: TSessionHover; const AModel: TSessionModel;
  ARenderer: TSessionRenderer; ARow0: Int64; AViewH: Integer);
{ 剥旧加亮行（与 StripHoverButton 旧内联一致）。 }
procedure SessionViewHoverStrip(ABuf: TBuffer; const AScroll: TRect;
  var AHover: TSessionHover; const AModel: TSessionModel;
  ARenderer: TSessionRenderer; ARow0: Int64; AViewH: Integer);
type
  { 导航环 tick 绘制元组（调用方 NavTickCell 现算 LDX/LDY 后传入；
    view 只做字形+样式装配与落格，不碰 tree.nav）。 }
  TNavTickCellRec = record
    State: TSessionReqState;
    Hot: Boolean;
    DX: Integer;
    DY: Integer;
  end;

{ mermaid 节点 hover 全量重写（与 ApplyNodeHoverHighlight 旧内联一致）。 }
procedure SessionViewNodeHover(ABuf: TBuffer; const AScroll: TRect;
  const AHover: TSessionHover; const AModel: TSessionModel;
  ARenderer: TSessionRenderer; ARow0: Int64; AViewH: Integer);
{ 导航环 overlay（与 PaintNavRing 旧内联一致；
  ACells 现算 LDX/LDY 由调用方 NavTickCell 注入——view 不直引 tree.nav）。 }
procedure SessionViewNavRingPaint(ABuf: TBuffer; const ALayout: TSessionLayout;
  const ANav: TSessionNavRing; const ACells: array of TNavTickCellRec;
  const ATheme: TSessionTheme);
{ 复制发射回调（宿主 CopyToClipboard 注入）。 }
type
  TSessionCopyFn = procedure(const AText: string) of object;
{ 模态动作 dispatch 装配（与 ApplyMsg taModalAction 分支旧内联一致；
  返回 effect 数；ACopy/AMarkdown 为调用方现算载荷；
  ARootNode 为调用方 ModalRootNode 现解；ADispatch 为宿主 dispatch 注入；
  ACloseScroll 为关模态+滚动跳转注入；ADiffCands 为候选重建注入——
  view 不直引 export payload/dispatch，消单元循环）。 }
type
  TSessionDispatchFn = function(const AMsg: TTuiMsg;
    out AEffects: array of TTuiEffect): Integer of object;
  TSessionCloseScrollFn = procedure(ARoot: Integer) of object;
  TSessionDiffCandsFn = procedure(ARoot: Integer) of object;
function SessionViewModalActionDispatch(AModalSel, AModalAct: Integer;
  const ACopy, AMarkdown: string; ARootNode: Integer;
  AOnCopy: TSessionCopyFn; ACloseScroll: TSessionCloseScrollFn;
  ADispatch: TSessionDispatchFn; ADiffCands: TSessionDiffCandsFn;
  const AMsg: TTuiMsg; out AEffects: array of TTuiEffect): Integer;
{ 鼠标 tick 跳转元组（调用方 FNav.Ticks 现填 FirstPos 后传入；
  view 不直引 tree.nav tick 记录）。 }
type
  TNavTickCellJump = record
    FirstPos: Integer;
  end;
{ 鼠标事件整块装配（与 ApplyMouse 旧内联一致；返回重渲判定；
  AHover/AView/ANavHover var 参回写 hover 落账/跟随物化/环 tick；
  ARegion 为调用方复用 out 参；AFx 为调用方 effect 槽；
  回调注入宿主装配——view 不直引 dispatch/滚动装配，消单元循环）。 }
type
  TSessionMouseDownFn = procedure(AX, AY: Integer; ANowMs: Int64) of object;
  TSessionMouseDragFn = procedure(AX, AY: Integer) of object;
  TSessionMouseUpFn = procedure(ANowMs: Int64) of object;
  TSessionTickJumpFn = procedure(ATickPos: Integer) of object;
  TSessionJumpScrollFn = procedure(ALines: Integer) of object;
const
  kMouseWheelLines = CODE888_TUI_SCROLL_WHEEL_LINES;

function SessionViewApplyMouse(AKind: TMouseEventKind; AButton: TMouseButton;
  AX, AY: Integer; ANowMs: Int64; AViewTop: Integer;
  var AHover: TSessionHover; const ASpans: TTuiLinkOverlay;
  var ANavHover: Integer; var AView: TTuiViewState; ATotalRows, AViewH: Integer;
  AScrollActive: Boolean; const ATrack: TRect;
  var ARegion: TSessionScrollRegion; var AFx: array of TTuiEffect;
  ARow0: Int64; const AModel: TSessionModel; ARenderer: TSessionRenderer;
  const ATicks: array of TNavTickCellJump; ATickAt, ATickJumpPos: Integer;
  AOnDown: TSessionMouseDownFn; AOnDrag: TSessionMouseDragFn;
  AOnUp: TSessionMouseUpFn; AOnTickJump: TSessionTickJumpFn;
  AOnJumpScroll: TSessionJumpScrollFn): Boolean;
{ 单击定位装配（与 ModalActionAtRow 旧内联一致；返回动作码；
  0=无操作/已内部处理；AMermaid=复制源码载荷；AFoldToggle=折叠切换源；
  ANode=复制节点标签；ARootOpen=开模态根 Id。调用方据码执行唯一副作用——
  view 不直引 clipboard/dispatch，消单元循环）。 }
type
  TSessionClickAction = (scaNone, scaCopyMermaid, scaAffordMiss,
    scaCopyNode, scaAllMiss);
{ 单击根查询回调（宿主 FTree 现解 RootOf/节点 Id/折叠成员注入——
  view 不直引 tree 记录，消单元循环）。 }
type
  TSessionClickRootFn = function(ABlock: Integer): Integer of object;
  TSessionClickRootIdFn = function(ARoot: Integer): string of object;
  TSessionClickFoldedFn = function(const AId: string): Boolean of object;
function SessionViewClickAction(ARow0: Int64; AViewH: Integer;
  const AModel: TSessionModel; ARenderer: TSessionRenderer;
  AX, AY: Integer; AOnRoot: TSessionClickRootFn;
  AOnRootId: TSessionClickRootIdFn; AOnFolded: TSessionClickFoldedFn;
  out AMermaid, AFoldToggle, ANode, ARootOpen: string;
  out ARootFolded: Boolean; out AClear: Boolean): TSessionClickAction;
{ 视口内容整块绘制（折叠 spans + 跟随收敛 + 渲染器 + 未读指示 +
  hover 双后置 + 导航环；与 RenderViewport 旧内联一致；
  AFollow/AUnseen/AHover var 参回写 ChromeRows/Slack/BtnRow 等帧记账；
  ATurnActive 由调用方 TuiTurnActive 注入；ACells 由调用方 NavTickCell
  现算后传入，导航环绘制内聚 NavRingPaint）。 }
procedure SessionViewViewportRender(ABuf: TBuffer; const ALayout: TSessionLayout;
  const AView: TTuiViewState; var AFollow: TSessionFollowAnchor;
  const ATree: TSessionResponseTree; const ANavRoots: array of TSessionReqState;
  ATurnActive: Boolean; const AModel: TSessionModel;
  ARenderer: TSessionRenderer; const AFoldExpanded: array of Int64;
  const AFoldTree: array of string; const ASel: TSessionSelection;
  var AUnseen: TSessionUnseen; var AHover: TSessionHover;
  const ASpans: TTuiLinkOverlay; const ACells: array of TNavTickCellRec;
  const ANav: TSessionNavRing;
  AViewH, AViewTop: Integer;
  AImagePixels: Boolean; const ATheme: TSessionTheme);

implementation

uses
  nextpas.core.text.width,
  code888.tui.input,
  code888.tui.motion,
  code888.tui.dirty,
  code888.tui.link,
  code888.tui.clipimage;

procedure BoxWidthX(const ALayout: TTuiLayout; AMaxW, AMinW: Integer;
  out ABoxW, AX: Integer);
begin
  ABoxW := ALayout.Scrollback.Width;
  if ABoxW > AMaxW then
    ABoxW := AMaxW;
  if ABoxW < AMinW then
    ABoxW := AMinW;
  AX := ALayout.Scrollback.X + (ALayout.Scrollback.Width - ABoxW) div 2;
  if AX < ALayout.Scrollback.X then
    AX := ALayout.Scrollback.X;
end;

function CenterBox(const ALayout: TTuiLayout; AMaxW, ABoxH: Integer;
  AMinW: Integer = 0): TRect;
var
  LBoxW, LX, LY: Integer;
begin
  BoxWidthX(ALayout, AMaxW, AMinW, LBoxW, LX);
  LY := ALayout.Scrollback.Y +
    (ALayout.Scrollback.Height - ABoxH) div 2;
  if LY < ALayout.Scrollback.Y then
    LY := ALayout.Scrollback.Y;
  Result := TRect.Make(LX, LY, LBoxW, ABoxH);
end;

function BottomBox(const ALayout: TTuiLayout; AMaxW, ABoxH: Integer;
  AMinW: Integer = 0): TRect;
var
  LBoxW, LX, LY: Integer;
begin
  BoxWidthX(ALayout, AMaxW, AMinW, LBoxW, LX);
  LY := ALayout.Scrollback.Bottom - ABoxH - 1;
  if LY < ALayout.Scrollback.Y then
    LY := ALayout.Scrollback.Y;
  Result := TRect.Make(LX, LY, LBoxW, ABoxH);
end;

function ClipToWidth(const S: string; AWidth: Integer): string;
begin
  if (S = '') or (AWidth <= 0) then
  begin
    if AWidth <= 0 then
      Exit('');
    Exit(S);
  end;
  if Integer(StringDisplayWidth(S)) > AWidth then
    Result := TruncateToWidth(S, AWidth)
  else
    Result := S;
end;

function ClipToWidthEllipsis(const S: string; AWidth: Integer): string;
begin
  if (S = '') or (AWidth <= 0) then
  begin
    if AWidth <= 0 then
      Exit('');
    Exit(S);
  end;
  if Integer(StringDisplayWidth(S)) > AWidth then
  begin
    { 省略号占一列：先收一列再补 '…'，保证结果显示宽 ≤ AWidth }
    if AWidth <= 1 then
      Exit('…');
    Result := TruncateToWidth(S, AWidth - 1) + '…';
  end
  else
    Result := S;
end;

function SessionViewAnimFrame(ANowSec: Double): QWord;
begin
  Result := Trunc(ANowSec * kMotionFps);
end;

function SessionViewSpinnerChar(AFrame: QWord): string;
begin
  { 每字符 3 字节（kSpinnerFrames UTF-8），按字符取；薄转发零额外状态。 }
  Result := System.Copy(kSpinnerFrames, SpinnerFrame(AFrame) * 3 + 1, 3);
end;

function SessionViewBreathing(AFrame: QWord): Single;
begin
  Result := BreathingT(AFrame);
end;

function SessionViewShimmer(AFrame: QWord): Single;
begin
  Result := ShimmerScan(AFrame);
end;

function SessionViewAnimGate(AAnimEnabled, AScrollDrag,
  ATurnActive: Boolean): Boolean;
begin
  Result := AAnimEnabled and (not AScrollDrag) and ATurnActive;
end;

procedure SessionViewMarkDirty(ABuf: TBuffer; AY: Integer);
begin
  TuiMarkDirty(ABuf, AY);
end;

function SessionViewScanLinks(var ABuf: TBuffer; const ATheme: TTuiTheme;
  const ARoot, AHome: string; AHoverRow, AHoverCol: Integer;
  out AOverlay: TTuiLinkOverlay): Integer;
begin
  SetLength(AOverlay, 64);
  Result := TuiScanLinksHover(ABuf, ATheme, ARoot, AHome,
    AHoverRow, AHoverCol, AOverlay);
  SetLength(AOverlay, Result);
end;

function SessionViewLooksLikeImagePath(const APaste: string;
  out APath: string): Boolean;
begin
  Result := TuiLooksLikeImagePath(APaste, APath);
end;

function SessionViewExtractPlaceholders(const AText: string): TTuiImageRefs;
begin
  Result := TuiExtractImagePlaceholders(AText);
end;

function SessionViewImagePlaceholder(const APath: string;
  ANumber: Integer): string;
begin
  Result := TuiImagePlaceholder(APath, ANumber);
end;

function SessionViewImageMimeOfBytes(const AData: TBytes): string;
begin
  Result := TuiImageMimeOfBytes(AData);
end;

function SessionViewImageExtOfMime(const AMime: string): string;
begin
  if AMime = 'image/jpeg' then
    Result := '.jpg'
  else if AMime = 'image/gif' then
    Result := '.gif'
  else if AMime = 'image/webp' then
    Result := '.webp'
  else
    Result := '.png';
end;

function SessionViewMaxImageBytes: Integer;
begin
  Result := kTuiImageMaxFileBytes;
end;

function SessionViewReadClipboardImage: TBytes;
begin
  Result := ReadClipboardImageBytes;
end;

function SessionViewIsFollow(const AView: TTuiViewState): Boolean;
begin
  Result := AView.Mode = smFollow;
end;

procedure SessionViewSetFollow(var AView: TTuiViewState);
begin
  AView.Mode := smFollow;
end;

procedure SessionViewSetFixed(var AView: TTuiViewState);
begin
  AView.Mode := smFixed;
end;

function SessionViewMapKey(const AKey: TKeyEvent; AViewH: Integer;
  const ABinds: TKeybindMap; out AAction: TTuiAction; out AArg: Int64;
  out AArgStr: string): Boolean;
var
  LMap: TTuiInputMap;
begin
  LMap := TuiMapKeyBinds(AKey, AViewH, ABinds);
  AAction := LMap.Action;
  AArg := LMap.Arg;
  AArgStr := LMap.ArgStr;
  Result := LMap.Handled;
end;

function SessionViewDefaultKeybinds: TKeybindMap;
begin
  Result := DefaultKeybinds;
end;

function SessionViewBuildTree(const ASnap: TSessionSnapshot): TResponseTree;
begin
  Result := TuiBuildTree(ASnap);
end;

function SessionViewParseMermaid(const AValue: string): TRenderMermaid;
begin
  Result := ParseRenderMermaid(AValue);
end;

function SessionViewSelNormalize(const ASel: TTextSelection): TTextSelection;
begin
  Result := SelNormalize(ASel);
end;

function SessionViewSelText(const ALines: array of string;
  const ASel: TTextSelection): string;
begin
  Result := SelText(ALines, ASel);
end;

procedure SessionViewSelBegin(var ASel: TTextSelection; const APos: TPosition);
begin
  SelBegin(ASel, APos);
end;

procedure SessionViewSelExtend(var ASel: TTextSelection; const APos: TPosition);
begin
  SelExtend(ASel, APos);
end;

procedure SessionViewSelClear(var ASel: TTextSelection);
begin
  SelClear(ASel);
end;

procedure SessionViewSelWord(const ALine: string; ACol: Integer;
  out AStart, ALen: Integer);
begin
  SelWord(ALine, ACol, AStart, ALen);
end;

procedure SessionViewSelLine(const ALine: string; out AStart, ALen: Integer);
begin
  SelLine(ALine, AStart, ALen);
end;

function SessionViewSelPos(AX, AY: Integer): TPosition;
begin
  if AX < 0 then
    AX := 0;
  if AY < 0 then
    AY := 0;
  Result := PositionMake(Word(AX), Word(AY));
end;

procedure SessionViewReviewOpen(var S: TReviewState;
  const AHunks: array of TReviewHunk; ADefaultAccept: Boolean);
begin
  ReviewOpen(S, AHunks, ADefaultAccept);
end;

procedure SessionViewReviewClose(var S: TReviewState);
begin
  ReviewClose(S);
end;

function SessionViewReviewKey(var S: TReviewState; AKey: TReviewKey): Boolean;
begin
  Result := ReviewKey(S, AKey);
end;

function SessionViewReviewReversePatch(const S: TReviewState): string;
begin
  Result := ReviewReversePatch(S);
end;

function SessionViewReviewRenderRows(const S: TReviewState): TStringArray;
begin
  Result := ReviewRenderRows(S);
end;

function SessionViewReviewTranscript(const AMsgs: array of TMessage;
  AMaxLines: Integer): TStringArray;
begin
  Result := ReviewTranscriptPreview(AMsgs, AMaxLines);
end;

function SessionViewReviewTranscriptEx(const AMsgs: array of TMessage;
  AMaxLines, ACompactedTotal: Integer): TStringArray;
begin
  Result := ReviewTranscriptPreviewEx(AMsgs, AMaxLines, ACompactedTotal);
end;

procedure SessionViewReviewRekey(var S: TReviewState;
  const ANewHunks: array of TReviewHunk; ADefaultAccept: Boolean);
begin
  ReviewRekeyAccepted(S, ANewHunks, ADefaultAccept);
end;

function SessionViewReviewCopyHunks(
  const AQ: array of TWorkspaceDiffHunk): TReviewHunkArray;
var
  LI, LN: Integer;
begin
  System.SetLength(Result, System.Length(AQ));
  LN := 0;
  for LI := 0 to System.Length(AQ) - 1 do
  begin
    if System.Length(AQ[LI].Lines) = 0 then
      Continue;
    Result[LN].FileOld := AQ[LI].FileOld;
    Result[LN].FileNew := AQ[LI].FileNew;
    Result[LN].OldStart := AQ[LI].OldStart;
    Result[LN].OldCount := AQ[LI].OldCount;
    Result[LN].NewStart := AQ[LI].NewStart;
    Result[LN].NewCount := AQ[LI].NewCount;
    Result[LN].Header := AQ[LI].Header;
    Result[LN].Lines := System.Copy(AQ[LI].Lines, 0,
      System.Length(AQ[LI].Lines));
    Inc(LN);
  end;
  System.SetLength(Result, LN);
end;

function SessionViewTodoStyle(const AStatus: string;
  const ATheme: TSessionTheme): TStyle;
begin
  case AStatus of
    'in_progress': Result := ThemeStyleFocus(ATheme);
    'completed', 'cancelled': Result := ThemeStyleDim(ATheme);
    else Result := ThemeStyleSoft(ATheme);
  end;
end;

function SessionViewTodoMark(const AStatus: string): string;
begin
  case AStatus of
    'in_progress': Result := '▶';
    'completed': Result := '✓';
    'cancelled': Result := '✗';
    else Result := '□';
  end;
end;

function SessionViewTodoPriorityMark(const APriority: string): string;
begin
  case APriority of
    'high': Result := '[高]';
    'low': Result := '[低]';
    else Result := '[中]';
  end;
end;

function SessionViewRootReqState(const ATree: TSessionResponseTree;
  ARootNode, ALastRoot: Integer; ATurnActive: Boolean): TSessionReqState;
begin
  if (ATree.Nodes[ARootNode].Failed) or
    (FirstFailedTool(ATree, ARootNode) >= 0) then
    Exit(rsFailed);
  if (ARootNode = ALastRoot) and ATurnActive then
    Exit(rsActive);
  Result := rsDone;
end;

function SessionViewLastRoot(const ATree: TSessionResponseTree): Integer;
var
  LK: Integer;
begin
  Result := -1;
  for LK := 0 to System.Length(ATree.Nodes) - 1 do
    if ATree.Nodes[LK].Kind = rkRoot then
      Result := LK;
end;

function SessionViewFoldOptions(const AExpanded: array of Int64): TSessionFoldOptions;
var
  LI: Integer;
begin
  Result := Default(TSessionFoldOptions);
  Result.ToolResultRows := kFoldToolResultRows;
  Result.GroupMax := kFoldGroupMax;
  { 开放数组 → 动态数组逐元拷贝（FPC 开放数组不可整体赋值动态数组）。 }
  System.SetLength(Result.Expanded, System.Length(AExpanded));
  for LI := 0 to System.Length(AExpanded) - 1 do
    Result.Expanded[LI] := AExpanded[LI];
end;

function SessionViewTreeFoldSpans(const ATree: TSessionResponseTree;
  const AFoldIds: array of string; const ARootStates: array of TSessionReqState;
  ATurnActive: Boolean; ASummaryWidth: Integer): TSessionTreeSpanArray;
var
  LK, LLastRoot, LEnd: Integer;
begin
  Result := nil;
  LLastRoot := SessionViewLastRoot(ATree);
  for LK := 0 to System.Length(ATree.Nodes) - 1 do
    if ATree.Nodes[LK].Kind = rkRoot then
    begin
      System.SetLength(Result, System.Length(Result) + 1);
      Result[System.Length(Result) - 1].BlockFrom :=
        ATree.Nodes[LK].BlockFirst;
      { 子树尾块：下一根前一节点 BlockLast（与会话 SubtreeLastBlock 同语义；
        零块根倒置区间 → Collapsed 恒真，永不展框）。 }
      LEnd := LK + 1;
      while (LEnd < System.Length(ATree.Nodes)) and
        (ATree.Nodes[LEnd].Kind <> rkRoot) do
        Inc(LEnd);
      Result[System.Length(Result) - 1].BlockTo :=
        ATree.Nodes[LEnd - 1].BlockLast;
      Result[System.Length(Result) - 1].Summary :=
        ATree.Summary(LK, ASummaryWidth);
      Result[System.Length(Result) - 1].Collapsed :=
        SessionViewFoldContains(AFoldIds, ATree.Nodes[LK].Id) or
        (Result[System.Length(Result) - 1].BlockTo <
          Result[System.Length(Result) - 1].BlockFrom);
      if (LK >= 0) and (LK < System.Length(ARootStates)) then
        Result[System.Length(Result) - 1].State := ARootStates[LK]
      else
        Result[System.Length(Result) - 1].State :=
          SessionViewRootReqState(ATree, LK, LLastRoot, ATurnActive);
    end;
end;

function SessionViewChromeRows(const ASpans: array of TTreeFoldSpan): Integer;
var
  LI: Integer;
begin
  Result := 0;
  for LI := 0 to System.Length(ASpans) - 1 do
    if not ASpans[LI].Collapsed then
      Inc(Result, 2);
end;

procedure SessionViewNavCell(AState: TSessionReqState; const ATheme: TSessionTheme;
  AHot: Boolean; out AGlyph: string; out AStyle: TStyle);
begin
  case AState of
    rsFailed:
      begin
        AGlyph := 'x';
        AStyle := StyleFg(ATheme.Err);
      end;
    rsActive:
      begin
        AGlyph := '*';
        AStyle := StyleFg(ATheme.Ok);
      end;
  else
    begin
      AGlyph := 'o';
      AStyle := StyleFg(ATheme.Dim);
    end;
  end;
  if AHot then
    AStyle.AddMod := [mbBold];
end;

function SessionViewScrollActive(ATotal: Int64; AHeight: Integer): Boolean;
begin
  Result := ATotal > AHeight;
end;

function SessionViewWrapWidth(ABufWidth: Integer; AActive: Boolean): Integer;
begin
  Result := ABufWidth;
  if AActive then
    Dec(Result);
end;

procedure SessionViewScrollRegion(out ARegion: TSessionScrollRegion;
  ATotal: Int64; AVisible: Integer; AOffset: Int64);
begin
  ARegion := Default(TSessionScrollRegion);
  ARegion.Total := ATotal;
  ARegion.Visible := AVisible;
  ARegion.Offset := AOffset;
end;

procedure SessionViewWheelAnchor(var AView: TTuiViewState;
  ATotal: Int64; AH: Integer);
begin
  if SessionViewIsFollow(AView) then
    AView.Offset := ATotal - AH;
end;

procedure SessionViewScrollTrack(const AScroll: TRect;
  out ALTrack, AStored: TRect);
begin
  ALTrack := TRect.Make(AScroll.X + AScroll.Width - 1,
    AScroll.Y, 1, AScroll.Height);
  AStored := TRect.Make(ALTrack.X, 0, 1, ALTrack.Height);
end;

procedure SessionViewStatusLineRender(ABuf: TBuffer; LX0, LXMax, LStatusY: Integer;
  const AText, ASpin: string; AAvail: Integer; AAnimOn: Boolean;
  AFrame: QWord; const ATheme: TSessionTheme);
var
  LStyle: TStyle;
  LShimmer: Single;
  LBandPos, LEnd: Integer;
  LBody: string;
begin
  if AAnimOn then
    LStyle := StyleFg(ColorInterp(ATheme.Dim, ATheme.RowFocus,
      SessionViewBreathing(AFrame)))
  else
    { WORKBENCH §3.1：状态行 = 容器内最暗层（Surface 底）。FillRect 只铺到
      LXMax，但主体 SetString 的 fg-only 风格只覆写文本列，后续空格列的
      Surface 底由本处整段重铺保证（否则尾部留 bg0，见 three-band 门测）。 }
    LStyle := StyleFgBg(ATheme.Dim, ATheme.Surface);
  LBody := SessionViewStatusBodyText(AText, ASpin, AAvail, AAnimOn);
  ABuf.SetString(LX0, LStatusY, LBody, LStyle);
  if not AAnimOn then
    Exit;
  LShimmer := SessionViewShimmer(AFrame);
  SessionViewShimmerBand(LShimmer, System.Length(LBody), LBandPos, LEnd);
  if LEnd > LBandPos then
    ABuf.SetString(LX0 + LBandPos, LStatusY,
      System.Copy(LBody, LBandPos + 1, LEnd - LBandPos),
      ThemeStyleFocus(ATheme));
  if SessionViewStatusCursorOn(LBody, AAvail) then
    ABuf.SetString(LX0 + System.Length(LBody), LStatusY, '▍',
      StyleFg(ColorInterp(ATheme.Dim, ATheme.RowFocus,
      SessionViewBreathing(AFrame))));
end;

function SessionViewHoverBtnStyle(const ACell: TCell;
  AHot: Boolean): TStyle;
begin
  Result := Default(TStyle);
  Result.Fg := ACell.Fg;
  Result.Bg := ACell.Bg;
  Result.Ul := ACell.Ul;
  if AHot then
  begin
    Result.AddMod := [mbBold, mbUnderlined];
    Result.SubMod := [];
  end
  else
  begin
    Result.AddMod := [];
    Result.SubMod := [mbBold, mbUnderlined];
  end;
end;

function SessionViewHoverBtnPaint(ABuf: TBuffer; ALBX, ALRow, ALBtnW: Integer;
  const AText: string; AHot: Boolean): Boolean;
var
  LCell: PCell;
begin
  Result := False;
  LCell := ABuf.CellAt(ALBX, ALRow);
  if LCell = nil then
    Exit;
  ABuf.SetStringN(ALBX, ALRow, AText, ALBtnW,
    SessionViewHoverBtnStyle(LCell^, AHot));
  Result := True;
end;

function SessionViewHoverBtnGeom(AScrollX, AScrollW, AScrollY, ARowY: Integer;
  out ALBX, ALBtnW, ALRow: Integer): Boolean;
var
  LRight: Integer;
begin
  Result := False;
  ALRow := ARowY + AScrollY;
  ALBX := AScrollX + kMermaidButtonCol;
  ALBtnW := System.Length(kMermaidButtonText);
  LRight := AScrollX + AScrollW;
  if LRight - ALBX < 1 then
    Exit;
  if ALBX + ALBtnW > LRight then
    ALBtnW := LRight - ALBX;
  Result := True;
end;

procedure SessionViewNodeSpanBold(ABuf: TBuffer; ALX0, ALX1, ALBufRow: Integer;
  AHot: Boolean);
var
  LX: Integer;
  LCell: PCell;
begin
  for LX := ALX0 to ALX1 - 1 do
  begin
    LCell := ABuf.CellAt(LX, ALBufRow);
    if LCell = nil then
      Continue;
    if AHot then
      LCell^.Modifier := LCell^.Modifier + [mbBold]
    else
      LCell^.Modifier := LCell^.Modifier - [mbBold];
  end;
end;

function SessionViewHoverNodeIdx(const AModel: TSessionModel;
  ABlock, ALocal, ACol: Integer): Integer;
var
  LBlk: TSessionBlock;
  LI: Integer;
begin
  Result := -1;
  LBlk := AModel.BlockAt(ABlock);
  LI := TuiMermaidNodeHit(LBlk, ALocal, ACol);
  if LI >= 0 then
    Result := LBlk.MermaidNodeHits[LI].NodeIdx;
end;

procedure SessionViewReviewNoteSession(var AAccept: Boolean;
  ADecision: TReviewDecision);
begin
  if ADecision = rdSessionAccept then
    AAccept := True;
end;

function SessionViewWorkbenchActive(const ALayout: TSessionLayout): Boolean;
begin
  Result := (ALayout.Breakpoint <> bpNarrow) and
    (ALayout.HeightClass <> hcShort);
end;

function SessionViewTodoOpenCount(const ATodo: TSessionTodoArray): Integer;
var
  LI: Integer;
begin
  Result := 0;
  for LI := 0 to System.Length(ATodo) - 1 do
    if (ATodo[LI].Status = 'pending') or
       (ATodo[LI].Status = 'in_progress') then
      Inc(Result);
end;

function SessionViewFoldContains(const AFoldIds: array of string;
  const AId: string): Boolean;
var
  LI: Integer;
begin
  Result := False;
  for LI := 0 to System.Length(AFoldIds) - 1 do
    if AFoldIds[LI] = AId then
      Exit(True);
end;

function SessionViewSubagentElapsedSec(AIsRunning: Boolean; ANowSec,
  AStartedAt, ADoneAt: Double): Int64;
begin
  if AIsRunning then
    Result := Trunc(ANowSec - AStartedAt)
  else
    Result := Trunc(ADoneAt - AStartedAt);
  if Result < 0 then
    Result := 0;
end;

function SessionViewHintText(AWidth: Integer): string;
begin
  Result := 'Enter 发送 · Esc 取消 · Ctrl+L 回底 · / 命令 · Ctrl+C 中断';
  if AWidth <= 0 then
    Exit('');
  if System.Length(Result) > AWidth then
    Result := System.Copy(Result, 1, AWidth);
end;

function SessionViewConfirmTitle(const ATool: string): string;
begin
  if ATool = '__doom_loop__' then
    Result := ' 确认 · doom-loop'
  else
    Result := ' 确认 · ' + ATool;
end;

function SessionViewReviewHint(const AMessage: string;
  ADecision: TReviewDecision): string;
begin
  if AMessage <> '' then
    Exit(AMessage);
  case ADecision of
    rdAccept: Result := 'accepted';
    rdSessionAccept: Result := 'session-accepted';
    rdReject: Result := 'rejected';
    rdAbort: Result := 'aborted';
  else
    Result := 'j/k move · space toggle · y/s/n/esc decide';
  end;
end;

function SessionViewConfirmReasonText(const AReason: string): string;
begin
  Result := AReason;
end;

function SessionViewConfirmInputText(const AFeedback: string): string;
begin
  Result := '> ' + AFeedback + '_';
end;

function SessionViewConfirmFeedbackRow: string;
begin
  Result := ' Enter=提交拒绝  Esc=直接拒绝 ';
end;

function SessionViewConfirmActionRow: string;
begin
  Result := ' [y] 批准   [n] 拒绝(附理由) ';
end;

function SessionViewConfirmDenyRow: string;
begin
  Result := ' Enter=批准  Esc=拒绝 ';
end;

procedure SessionViewConfirmBoxRender(ABuf: TBuffer; LX, LY, LBoxW: Integer;
  const ATool, AReason, AFeedback: string; AFeedbackMode: Boolean;
  const ATheme: TSessionTheme);
var
  LRow: Integer;
begin
  LRow := LY;
  ABuf.SetString(LX + 1, LRow,
    ClipToWidth(SessionViewConfirmTitle(ATool), LBoxW - 2),
    ThemeStyleFocus(ATheme));
  Inc(LRow);
  ABuf.SetString(LX + 1, LRow,
    ClipToWidth(SessionViewConfirmReasonText(AReason), LBoxW - 2),
    StyleFgBg(ATheme.Dim, ATheme.Surface));
  Inc(LRow);
  ABuf.SetString(LX + 1, LRow, '─', ThemeStyleFocus(ATheme));
  Inc(LRow);
  if AFeedbackMode then
  begin
    ABuf.SetString(LX + 1, LRow,
      ClipToWidth(SessionViewConfirmInputText(AFeedback), LBoxW - 2),
      ThemeStyleFocus(ATheme));
    Inc(LRow);
    ABuf.SetString(LX + 1, LRow, SessionViewConfirmFeedbackRow,
      StyleFgBg(ATheme.Dim, ATheme.Surface));
    Exit;
  end;
  ABuf.SetString(LX + 1, LRow, SessionViewConfirmActionRow,
    ThemeStyleFocus(ATheme));
  Inc(LRow);
  ABuf.SetString(LX + 1, LRow, SessionViewConfirmDenyRow,
    StyleFgBg(ATheme.Dim, ATheme.Surface));
end;

function SessionViewReviewBoxHeight(ARowN: Integer): Integer;
begin
  Result := ARowN + 3;
  if Result < 5 then
    Result := 5;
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

function SessionViewSubagentNameWidth(AWidth, ADurLen: Integer): Integer;
begin
  Result := AWidth - ADurLen - 2;
  if Result < 1 then
    Result := 1;
end;

function SessionViewStatusWBText(const APreview: string): string;
begin
  Result := APreview + '  ' +
    'Enter 发送 · Esc 取消 · Ctrl+L 回底 · / 命令 · Ctrl+C 中断';
end;

function SessionViewStatusTruncated(const AText: string; AAvail: Integer): string;
begin
  Result := AText;
  if System.Length(Result) > AAvail - 7 then
    Result := System.Copy(Result, 1, AAvail - 7);
end;

procedure SessionViewShimmerBand(AShimmer: Single; ATextLen: Integer;
  out ABandPos, AEnd: Integer);
begin
  ABandPos := Trunc(AShimmer * ATextLen);
  AEnd := ABandPos + 5;
  if AEnd > ATextLen then
    AEnd := ATextLen;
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
  AActive: TTuiSubview; const ATheme: TSessionTheme);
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
  LTop, LBottom: Integer; const ATheme: TSessionTheme);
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

procedure SessionViewStatusSpan(const ALayout: TSessionLayout; AWorkbench: Boolean;
  APad: Integer; out AX0, AXMax: Integer);
begin
  if AWorkbench then
  begin
    AX0 := ALayout.Workbench.X + 2 + APad;
    AXMax := ALayout.Workbench.X + ALayout.Workbench.Width - 2 - APad;
  end
  else
  begin
    AX0 := ALayout.Status.X + APad;
    AXMax := ALayout.Status.X + ALayout.Status.Width - APad;
  end;
  if AXMax < AX0 then
    AXMax := AX0;
end;

function SessionViewStatusBodyText(const APreview, ASpin: string;
  AAvail: Integer; AAnimOn: Boolean): string;
begin
  Result := SessionViewStatusTruncated(APreview, AAvail);
  if AAnimOn then
    Result := Result + ' ' + ASpin;
end;

function SessionViewStatusCursorOn(const AText: string; AAvail: Integer): Boolean;
begin
  Result := System.Length(AText) + 1 < AAvail;
end;

function SessionViewSlashRowMark(ASelected: Boolean): string;
begin
  if ASelected then
    Result := '▸ '
  else
    Result := '  ';
end;

function SessionViewSlashSelSuffix(const AName, ADesc: string;
  ACol, AWidth: Integer): string;
begin
  Result := '  ▸ ' + AName + '  ' + ADesc;
  if ACol + System.Length(Result) >= AWidth then
    Result := '';
end;

function SessionViewWriteSlashName(ABuf: TBuffer; ARow, ACol: Integer;
  const AName: string; const AHits: array of Integer;
  const ATheme: TSessionTheme): Integer;
var
  LSeg: string;
  LI, LPrev, LByte: Integer;
begin
  Result := 0;
  LPrev := 1;
  for LI := 0 to System.Length(AHits) - 1 do
  begin
    LByte := AHits[LI];
    if LByte < LPrev then
      Continue;
    if LByte > LPrev then
    begin
      LSeg := System.Copy(AName, LPrev, LByte - LPrev);
      ABuf.SetString(ACol, ARow, LSeg, ThemeStyleText(ATheme));
      Inc(ACol, System.Length(LSeg));
      Inc(Result, System.Length(LSeg));
    end;
    LSeg := System.Copy(AName, LByte, 1);
    ABuf.SetString(ACol, ARow, LSeg, StyleInverted(ThemeStyleText(ATheme)));
    Inc(ACol, System.Length(LSeg));
    Inc(Result, System.Length(LSeg));
    LPrev := LByte + 1;
  end;
  if LPrev <= System.Length(AName) then
  begin
    LSeg := System.Copy(AName, LPrev, System.Length(AName) - LPrev + 1);
    ABuf.SetString(ACol, ARow, LSeg, ThemeStyleText(ATheme));
    Inc(Result, System.Length(LSeg));
  end;
end;

function SessionViewSlashGroupRows(ABuf: TBuffer;
  const AMatched: array of TSessionCommandMeta;
  const AGroups: array of TSessionSlashGroup; ASelIdx: Integer;
  const AFilter: string; AWidth, ARowBase, AHintRow: Integer;
  const ATheme: TSessionTheme): Integer;
var
  LHits: array[0..7] of Integer;
  LI, LK, LCol: Integer;
  LText, LName, LDesc: string;
  LStyle: TStyle;
  LGroup: TSessionSlashGroup;
begin
  Result := ARowBase;
  LK := 0;
  for LI := 0 to System.Length(AGroups) - 1 do
  begin
    LGroup := AGroups[LI];
    if Result >= AHintRow then
      Break;
    ABuf.SetString(0, Result,
      TuiSlashGroupTitleText(LGroup, AWidth), ThemeStyleDim(ATheme));
    Inc(Result);
    while (LK < System.Length(AMatched)) and
      (AMatched[LK].Group = LGroup) do
    begin
      if Result >= AHintRow then
        Break;
      LName := AMatched[LK].Name;
      if LK = ASelIdx then
        LStyle := StyleFgBg(ATheme.Text, ATheme.Primary)
      else
        LStyle := ThemeStyleText(ATheme);
      LCol := 0;
      ABuf.SetString(LCol, Result, SessionViewSlashRowMark(LK = ASelIdx),
        LStyle);
      LCol := LCol + 2;
      ABuf.SetString(LCol, Result, AMatched[LK].Icon + ' ', LStyle);
      LCol := LCol + System.Length(AMatched[LK].Icon) + 1;
      if LK = ASelIdx then
        ABuf.SetString(LCol, Result, LName, LStyle)
      else if TuiSlashMatch(AFilter, LName, LHits) then
        LCol := LCol + SessionViewWriteSlashName(ABuf, Result, LCol,
          LName, LHits, ATheme)
      else
        ABuf.SetString(LCol, Result, LName, LStyle);
      LCol := LCol + System.Length(LName);
      if TuiSlashDescFits(LCol, AMatched[LK].Desc, AWidth, LK = ASelIdx) then
      begin
        LDesc := TuiSlashDescClipped(AMatched[LK].Desc, LCol, AWidth);
        ABuf.SetString(AWidth - System.Length(LDesc), Result, LDesc,
          ThemeStyleSoft(ATheme));
      end;
      Inc(LK);
      Inc(Result);
    end;
  end;
end;

procedure SessionViewPickerEntryLayout(const ATitle, AMeta: string;
  ABoxW, AX: Integer; out ALeft: string; out AXMeta: Integer);
var
  LMetaW, LBudget: Integer;
begin
  LMetaW := Integer(StringDisplayWidth(AMeta));
  AXMeta := AX + 2 + (ABoxW - 4) - LMetaW;
  LBudget := ABoxW - 4 - LMetaW - 1;
  ALeft := ClipToWidth(ATitle, LBudget);
end;

function SessionViewPickerPreviewRows(ABuf: TBuffer; AX, ARow, ABottom: Integer;
  const ALines: array of string; const ATheme: TSessionTheme): Integer;
var
  LI: Integer;
begin
  Result := ARow;
  ABuf.SetString(AX + 2, Result, '--- preview ---',
    ThemeStyleDim(ATheme));
  Inc(Result);
  for LI := 0 to System.Length(ALines) - 1 do
  begin
    if Result >= ABottom then
      Break;
    ABuf.SetString(AX + 2, Result, ALines[LI], ThemeStyleDim(ATheme));
    Inc(Result);
  end;
end;

function SessionViewPickerListRows(ABuf: TBuffer; LX, LRow, ABottomEdge, LBoxW,
  LTop, LBottom, ASel: Integer; const AMetas: TSessionMetaArray;
  const AFiltered: array of Integer; const AGroups: array of Integer;
  const ATheme: TSessionTheme): Integer;
var
  LI, LDisp, LPg, LG, LIdx, LXMeta: Integer;
  LLeft, LMeta: string;
begin
  Result := LRow;
  LPg := -1;
  LDisp := 0;
  for LI := 0 to System.Length(AFiltered) - 1 do
  begin
    LG := AGroups[LI];
    if LG <> LPg then
    begin
      if (LDisp >= LTop) and (LDisp <= LBottom) and
        (Result < ABottomEdge) then
      begin
        ABuf.SetString(LX + 2, Result, TuiPickerGroupLabel(LG),
          ThemeStyleDim(ATheme));
        Inc(Result);
      end;
      Inc(LDisp);
      LPg := LG;
    end;
    if LDisp > LBottom then
      Break;
    if (LDisp >= LTop) and (Result < ABottomEdge) then
    begin
      LIdx := AFiltered[LI];
      LMeta := TuiPickerMetaText(AMetas[LIdx].UpdatedAt,
        AMetas[LIdx].MessageCount, LG);
      SessionViewPickerEntryLayout(
        TuiPickerDisplayTitle(AMetas[LIdx].Title, AMetas[LIdx].Id),
        LMeta, LBoxW, LX, LLeft, LXMeta);
      if LI = ASel then
      begin
        ABuf.SetString(LX + 2, Result, LLeft, ThemeStyleFocus(ATheme));
        ABuf.SetString(LXMeta, Result, LMeta, ThemeStyleSoft(ATheme));
      end
      else
      begin
        ABuf.SetString(LX + 2, Result, LLeft, ThemeStyleText(ATheme));
        ABuf.SetString(LXMeta, Result, LMeta, ThemeStyleDim(ATheme));
      end;
      Inc(Result);
    end;
    Inc(LDisp);
  end;
  if System.Length(AFiltered) = 0 then
    ABuf.SetString(LX + 2, Result, '(no matches)', ThemeStyleDim(ATheme));
end;

function SessionViewModalRows(ABuf: TBuffer; LX, ARow, ABottomLimit, ABoxW,
  ASel: Integer; const ATexts: array of string;
  const ATheme: TSessionTheme): Integer;
var
  LK: Integer;
  LText: string;
begin
  Result := ARow;
  for LK := 0 to System.Length(ATexts) - 1 do
  begin
    if Result >= ABottomLimit then
      Break;
    LText := ATexts[LK];
    if System.Length(LText) > ABoxW - 2 then
      LText := ClipToWidth(LText, ABoxW - 2);
    if ASel = LK then
      ABuf.SetString(LX + 1, Result, LText, ThemeStyleFocus(ATheme))
    else
      ABuf.SetString(LX + 1, Result, LText,
        StyleFgBg(ATheme.Dim, ATheme.Surface));
    Inc(Result);
  end;
end;

function SessionViewModalActionStyle(AOn: Boolean;
  const ATheme: TSessionTheme): TStyle;
begin
  if AOn then
    Result := ThemeStyleFocus(ATheme)
  else
    Result := StyleFgBg(ATheme.Dim, ATheme.Surface);
end;

procedure SessionViewModalDialogGeom(const ALayout: TSessionLayout;
  LSub: Integer; out ABoxH, AY: Integer);
begin
  ABoxH := LSub + 4;
  AY := BottomBox(ALayout, 56, ABoxH).Y;
end;

function SessionViewNextPlaceholderNo(const AText: string): Integer;
begin
  Result := System.Length(SessionViewExtractPlaceholders(AText)) + 1;
end;

procedure SessionViewSlashOverlayTail(ABuf: TBuffer; const AFilter: string;
  ARowBase: Integer; var ATopRow: Integer; AHintRow, AScrollY, AWidth: Integer;
  const ATheme: TSessionTheme);
begin
  if ARowBase <= AHintRow then
    ABuf.SetString(0, AHintRow, TuiSlashHintText(AWidth),
      ThemeStyleDim(ATheme));
  if ATopRow > AScrollY then
    Dec(ATopRow);
  ABuf.SetString(0, ATopRow, TuiSlashFilterText(AFilter),
    ThemeStyleText(ATheme));
  if ATopRow > AScrollY then
    ABuf.ClearRect(TRect.Make(0, AScrollY, AWidth, ATopRow - AScrollY));
end;

function SessionViewSlashOverlayBody(ABuf: TBuffer;
  const AMatched: array of TSessionCommandMeta;
  const AGroups: array of TSessionSlashGroup; ASelIdx: Integer;
  const AFilter: string; AWidth, ARowBase, AHintRow: Integer;
  const ATheme: TSessionTheme): Integer;
begin
  Result := ARowBase;
  if System.Length(AMatched) = 0 then
    ABuf.SetString(0, Result, TuiSlashEmptyText(AWidth),
      ThemeStyleDim(ATheme))
  else
    Result := SessionViewSlashGroupRows(ABuf, AMatched, AGroups, ASelIdx,
      AFilter, AWidth, Result, AHintRow, ATheme);
end;

procedure SessionViewSlashMenuHead(ABuf: TBuffer; var ARowBase: Integer;
  ATopRow, AHintRow, AWidth: Integer; AMatchedEmpty: Boolean;
  const ATheme: TSessionTheme);
begin
  if AHintRow > ATopRow then
    ABuf.SetString(0, AHintRow, TuiSlashHintText(AWidth),
      ThemeStyleDim(ATheme));
  if AMatchedEmpty then
  begin
    if ARowBase < AHintRow then
    begin
      ABuf.SetString(0, ARowBase, TuiSlashEmptyText(AWidth),
        ThemeStyleDim(ATheme));
      Inc(ARowBase);
    end;
  end;
end;

procedure SessionViewSlashMenuTail(ABuf: TBuffer; const AFilter, ASuffix: string;
  ATopRow, AHintRow, ARowBase, ASubX, ASubW: Integer; AShortBar: Boolean;
  const ATheme: TSessionTheme);
var
  LText: string;
begin
  LText := TuiSlashFilterText(AFilter);
  if AShortBar then
    LText := LText + '  · Esc 关闭';
  ABuf.SetString(0, ATopRow, LText, ThemeStyleText(ATheme));
  if ASuffix <> '' then
    ABuf.SetString(System.Length(LText), ATopRow, ASuffix,
      ThemeStyleSoft(ATheme));
  if ARowBase < AHintRow then
    ABuf.ClearRect(TRect.Make(ASubX, ARowBase, ASubW, AHintRow - ARowBase));
end;

procedure SessionViewModalDialogRender(ABuf: TBuffer; LX, LY, LBoxW, LBoxH: Integer;
  const ATitle: string; const ARowTexts: array of string;
  const AFooter, AAction: string; const ATheme: TSessionTheme);
var
  LRow: Integer;
  LText: string;
begin
  LRow := LY;
  LText := ATitle;
  if System.Length(LText) > LBoxW - 2 then
    LText := ClipToWidth(LText, LBoxW - 2);
  ABuf.SetString(LX + 1, LRow, LText, ThemeStyleFocus(ATheme));
  Inc(LRow);
  LRow := SessionViewModalRows(ABuf, LX, LRow, LY + LBoxH - 2, LBoxW, -1,
    ARowTexts, ATheme);
  ABuf.SetString(LX + 1, LRow, AFooter,
    StyleFgBg(ATheme.Dim, ATheme.Surface));
  Inc(LRow);
  ABuf.SetString(LX + 1, LRow, '─', ThemeStyleFocus(ATheme));
  Inc(LRow);
  LText := AAction;
  if System.Length(LText) > LBoxW - 2 then
    LText := ClipToWidth(LText, LBoxW - 2);
  ABuf.SetString(LX + 1, LRow, LText, ThemeStyleFocus(ATheme));
end;

procedure SessionViewModalSearchRender(ABuf: TBuffer; LX, LY, LBoxW, LBoxH: Integer;
  const ATitle, AQuery: string; ASel: Integer;
  const ARowTexts: array of string; AJumpOn: Boolean;
  const ATheme: TSessionTheme);
var
  LRow: Integer;
  LText: string;
begin
  LRow := LY;
  LText := ATitle;
  if System.Length(LText) > LBoxW - 2 then
    LText := ClipToWidth(LText, LBoxW - 2);
  ABuf.SetString(LX + 1, LRow, LText, ThemeStyleFocus(ATheme));
  Inc(LRow);
  ABuf.SetString(LX + 1, LRow, AQuery,
    StyleFgBg(ATheme.Dim, ATheme.Surface));
  Inc(LRow);
  if System.Length(ARowTexts) = 0 then
  begin
    ABuf.SetString(LX + 1, LRow, 'no matches',
      StyleFgBg(ATheme.Dim, ATheme.Surface));
    Inc(LRow);
  end
  else
    LRow := SessionViewModalRows(ABuf, LX, LRow, LY + LBoxH - 2, LBoxW,
      ASel, ARowTexts, ATheme);
  ABuf.SetString(LX + 1, LRow, '─', ThemeStyleFocus(ATheme));
  Inc(LRow);
  ABuf.SetString(LX + 1, LRow, ' [jump]  [close] ',
    SessionViewModalActionStyle(AJumpOn, ATheme));
end;

procedure SessionViewModalDiffResultRender(ABuf: TBuffer;
  LX, LY, LBoxW, LBoxH: Integer; const ATitle, AStatsLine: string;
  ASel: Integer; const ARowTexts: array of string; ANoDiff: Boolean;
  const ATheme: TSessionTheme);
var
  LRow: Integer;
  LText: string;
begin
  LRow := LY;
  LText := ATitle;
  if System.Length(LText) > LBoxW - 2 then
    LText := ClipToWidth(LText, LBoxW - 2);
  ABuf.SetString(LX + 1, LRow, LText, ThemeStyleFocus(ATheme));
  Inc(LRow);
  ABuf.SetString(LX + 1, LRow, AStatsLine,
    StyleFgBg(ATheme.Dim, ATheme.Surface));
  Inc(LRow);
  if ANoDiff then
  begin
    ABuf.SetString(LX + 1, LRow, 'no differences',
      StyleFgBg(ATheme.Dim, ATheme.Surface));
    Inc(LRow);
  end
  else
    LRow := SessionViewModalRows(ABuf, LX, LRow, LY + LBoxH - 2, LBoxW,
      ASel, ARowTexts, ATheme);
  ABuf.SetString(LX + 1, LRow, '─', ThemeStyleFocus(ATheme));
  Inc(LRow);
  ABuf.SetString(LX + 1, LRow, ' [jump]  [close] ',
    SessionViewModalActionStyle(not ANoDiff, ATheme));
end;

procedure SessionViewModalDiffPickerRender(ABuf: TBuffer;
  LX, LY, LBoxW, LBoxH: Integer; const ATitle, ACandCount: string;
  ASel: Integer; const ARowTexts: array of string; ASelectOn: Boolean;
  const ATheme: TSessionTheme);
var
  LRow: Integer;
  LText: string;
begin
  LRow := LY;
  LText := ATitle;
  if System.Length(LText) > LBoxW - 2 then
    LText := ClipToWidth(LText, LBoxW - 2);
  ABuf.SetString(LX + 1, LRow, LText, ThemeStyleFocus(ATheme));
  Inc(LRow);
  if System.Length(ARowTexts) = 0 then
  begin
    ABuf.SetString(LX + 1, LRow, 'no targets',
      StyleFgBg(ATheme.Dim, ATheme.Surface));
    Inc(LRow);
  end
  else
  begin
    ABuf.SetString(LX + 1, LRow, ACandCount,
      StyleFgBg(ATheme.Dim, ATheme.Surface));
    Inc(LRow);
    LRow := SessionViewModalRows(ABuf, LX, LRow, LY + LBoxH - 2, LBoxW,
      ASel, ARowTexts, ATheme);
  end;
  ABuf.SetString(LX + 1, LRow, '─', ThemeStyleFocus(ATheme));
  Inc(LRow);
  ABuf.SetString(LX + 1, LRow, ' [select]  [close] ',
    SessionViewModalActionStyle(ASelectOn, ATheme));
end;

function SessionViewTodoEmptyText: string;
begin
  Result := '暂无待办';
end;

function SessionViewTodoDoneText(ATotal: Integer): string;
begin
  Result := '✓ 全部完成（共' + IntToStr(ATotal) + '项）';
end;

function SessionViewTodoMoreText(AMore: Integer): string;
begin
  Result := '… +' + IntToStr(AMore) + ' more';
end;

function SessionViewTodoRowText(const AStatus, APriority, AContent: string): string;
begin
  Result := SessionViewTodoMark(AStatus) +
    SessionViewTodoPriorityMark(APriority) + ' ' + AContent;
end;

function SessionViewTodoMoreAt(ARow, ABottom, ARemain: Integer): Boolean;
begin
  Result := (ARemain > 1) and (ARow = ABottom - 1);
end;

function SessionViewPlanEmptyText: string;
begin
  Result := '暂无计划（agent 调 plan 工具提交）';
end;

function SessionViewSubagentEmptyText: string;
begin
  Result := '无运行子代理';
end;

function SessionViewSubagentRowText(const AName: string; AWidth: Integer): string;
begin
  Result := AName;
  if System.Length(Result) > AWidth - 2 then
    Result := System.Copy(Result, 1, AWidth - 2);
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

function SessionViewSubagentMark(AStatus: TSubagentStatus): string;
begin
  case AStatus of
    ssRunning: Result := '●';
    ssFailed: Result := '✗';
  else
    Result := '○';
  end;
end;

procedure SessionViewSubagentRowRender(ABuf: TBuffer; AX, ARow, AWidth: Integer;
  const ASub: TSubagentInfo; const ATheme: TSessionTheme; ANowSec: Double);
var
  LText, LDur: string;
  LStyle: TStyle;
  LElapsed: Int64;
  LMaxName: Integer;
begin
  LText := SessionViewSubagentMark(ASub.Status);
  case ASub.Status of
    ssRunning:
      LStyle := ThemeStyleFocus(ATheme);
    ssFailed:
      LStyle := StyleFg(ATheme.Err);
    else
      LStyle := ThemeStyleDim(ATheme);
  end;
  ABuf.SetString(AX, ARow, LText, LStyle);
  LElapsed := SessionViewSubagentElapsedSec(ASub.Status = ssRunning,
    ANowSec, ASub.StartedAt, ASub.DoneAt);
  LDur := TuiFormatDuration(LElapsed);
  LMaxName := SessionViewSubagentNameWidth(AWidth, System.Length(LDur));
  LText := System.Copy(ASub.Name, 1, LMaxName);
  ABuf.SetString(AX + 2, ARow, LText, ThemeStyleText(ATheme));
  ABuf.SetString(AX + AWidth - System.Length(LDur), ARow, LDur,
    ThemeStyleDim(ATheme));
end;

procedure SessionViewSideBudgetRender(ABuf: TBuffer; LX, LY, AWidth, AHeight: Integer;
  ABudgetPct: Integer; const ATheme: TSessionTheme);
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
  const AModel, ASessionId: string; const ATheme: TSessionTheme): Integer;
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
  const ATools: array of string; const ATheme: TSessionTheme): Integer;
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
  const ASubs: array of TSubagentInfo; const ATheme: TSessionTheme;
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

procedure SessionViewTodoRowsRender(ABuf: TBuffer; AX, ATop, ABottom, AWidth,
  ASel: Integer; const ATodo: TSessionTodoArray; const ATheme: TSessionTheme);
var
  LI, LRow, LOpen, LMore: Integer;
  LText: string;
  LStyle: TStyle;
begin
  LRow := ATop;
  if System.Length(ATodo) = 0 then
  begin
    ABuf.SetString(AX, LRow,
      ClipToWidth(SessionViewTodoEmptyText, AWidth),
      ThemeStyleDim(ATheme));
    Exit;
  end;
  LOpen := SessionViewTodoOpenCount(ATodo);
  if LOpen = 0 then
  begin
    ABuf.SetString(AX, LRow,
      ClipToWidth(SessionViewTodoDoneText(System.Length(ATodo)), AWidth),
      ThemeStyleDim(ATheme));
    Exit;
  end;
  for LI := 0 to System.Length(ATodo) - 1 do
  begin
    if LRow >= ABottom then
      Break;
    LMore := System.Length(ATodo) - LI;
    if SessionViewTodoMoreAt(LRow, ABottom, LMore) then
    begin
      ABuf.SetString(AX + 1, LRow,
        ClipToWidth(SessionViewTodoMoreText(LMore), AWidth),
        ThemeStyleDim(ATheme));
      Break;
    end;
    LStyle := SessionViewTodoStyle(ATodo[LI].Status, ATheme);
    LText := ClipToWidth(SessionViewTodoRowText(ATodo[LI].Status,
      ATodo[LI].Priority, ATodo[LI].Content), AWidth);
    ABuf.SetString(AX + 1, LRow, LText, LStyle);
    if LI = ASel then
      ABuf.SetString(AX, LRow, '❯', ThemeStyleFocus(ATheme));
    Inc(LRow);
  end;
end;

procedure SessionViewCompletionRender(ABuf: TBuffer;
  const ALayout: TSessionLayout; const ABox: TSessionCompletionBox;
  const ATheme: TSessionTheme);
const
  kMaxRows = CODE888_TUI_PICKER_COMPLETE_MAX;
var
  LBoxW, LBoxH, LX, LY: Integer;
  LRow, LI, LN: Integer;
  LText: string;
  LBox: TRect;
begin
  if not ABox.Open then
    Exit;
  LN := System.Length(ABox.Entries);
  LBoxH := TuiCompletionBoxHeight(LN, kMaxRows);
  LBox := BottomBox(ALayout, 64, LBoxH);
  LBoxW := LBox.Width;
  LX := LBox.X;
  LY := LBox.Y;
  LRow := LY;
  ABuf.SetString(LX + 1, LRow, ' completion ', ThemeStyleFocus(ATheme));
  Inc(LRow);
  for LI := 0 to LN - 1 do
  begin
    if LRow >= ALayout.Scrollback.Bottom then
      Break;
    LText := ClipToWidth(
      TuiCompletionRowText(ABox.Entries[LI]), LBoxW - 4);
    if LI = ABox.Sel then
      ABuf.SetString(LX + 2, LRow, LText, ThemeStyleFocus(ATheme))
    else
      ABuf.SetString(LX + 2, LRow, LText, ThemeStyleSoft(ATheme));
    Inc(LRow);
  end;
end;

procedure SessionViewPlanRender(ABuf: TBuffer; const ALayout: TSessionLayout;
  const APlan: string; const ATheme: TSessionTheme);
var
  LRow, LI, LStart, LEnd: Integer;
  LText: string;
begin
  LRow := ALayout.Subview.Top;
  if APlan = '' then
  begin
    LText := ClipToWidth(SessionViewPlanEmptyText, ALayout.Subview.Width);
    ABuf.SetString(ALayout.Subview.X, LRow, LText, ThemeStyleDim(ATheme));
    Exit;
  end;
  LStart := 1;
  LI := 0;
  while (LStart <= System.Length(APlan)) and
        (LRow < ALayout.Subview.Bottom) do
  begin
    LEnd := LStart;
    while (LEnd <= System.Length(APlan)) and
          (APlan[LEnd] <> #10) and (APlan[LEnd] <> #13) do
      Inc(LEnd);
    LText := System.Copy(APlan, LStart, LEnd - LStart);
    if System.Length(LText) > ALayout.Subview.Width then
      LText := System.Copy(LText, 1, ALayout.Subview.Width);
    ABuf.SetString(ALayout.Subview.X + 1, LRow, LText, ThemeStyleText(ATheme));
    Inc(LRow);
    Inc(LI);
    while (LEnd <= System.Length(APlan)) and
          ((APlan[LEnd] = #10) or (APlan[LEnd] = #13)) do
      Inc(LEnd);
    LStart := LEnd;
  end;
end;

procedure SessionViewSubagentsViewRender(ABuf: TBuffer;
  const ALayout: TSessionLayout; const ASubs: array of TSubagentInfo;
  const ATheme: TSessionTheme);
var
  LI: Integer;
  LRow: Integer;
  LText: string;
begin
  LRow := ALayout.Subview.Top;
  if System.Length(ASubs) = 0 then
  begin
    LText := ClipToWidth(SessionViewSubagentEmptyText, ALayout.Subview.Width);
    ABuf.SetString(ALayout.Subview.X, LRow, LText, ThemeStyleDim(ATheme));
    Exit;
  end;
  for LI := 0 to System.Length(ASubs) - 1 do
  begin
    if LRow >= ALayout.Subview.Bottom then
      Break;
    LText := SessionViewSubagentRowText(ASubs[LI].Name,
      ALayout.Subview.Width);
    ABuf.SetString(ALayout.Subview.X + 1, LRow, LText,
      ThemeStyleText(ATheme));
    Inc(LRow);
  end;
end;

procedure SessionViewRecentPickerRender(ABuf: TBuffer;
  const ALayout: TSessionLayout; var AData: TSessionPickerData;
  const ARecent: TTuiRecentState; const ANowIso, ARenameText: string;
  ARenameMode: Boolean; ARenameTarget: Integer; ARenameFailHint: Boolean;
  AMoveMode: Boolean; AMoveTarget: Integer; AMoveFailHint: Boolean;
  AMoveWithChanges: Boolean; const ATheme: TSessionTheme);
const
  kVisRows = CODE888_TUI_PICKER_RECENT_VIS;
var
  LBoxW, LBoxH, LX, LY: Integer;
  LRow, LI: Integer;
  LTop, LBottom: Integer;
  LTotal, LSelRow: Integer;
  LTitle: string;
  LGroups: array of Integer;
  LBox: TRect;
begin
  if not ARecent.Open then
    Exit;
  System.SetLength(LGroups, System.Length(AData.Filtered));
  for LI := 0 to System.Length(AData.Filtered) - 1 do
    LGroups[LI] := TuiPickerGroupOf(ANowIso,
      AData.Metas[AData.Filtered[LI]].UpdatedAt);
  TuiPickerDisplayModel(LGroups, ARecent.Sel, LTotal, LSelRow);
  LBoxH := SessionPickerBoxH(System.Length(AData.PreviewLines),
    ALayout.Scrollback.Height);
  LBox := BottomBox(ALayout, 64, LBoxH);
  LBoxW := LBox.Width;
  LX := LBox.X;
  LY := LBox.Y;
  LTop := TuiPickerClampTop(AData.ScrollTop, LTotal, kVisRows);
  AData.ScrollTop := LTop;
  LBottom := LTop + kVisRows - 1;
  LTitle := ClipToWidth(SessionPickerTitleRow(AData.Metas,
    AData.Filtered, ARenameMode, ARenameTarget, ARenameFailHint,
    SessionPickerTargetId(AData.Metas, ARenameTarget),
    ARenameText, AMoveMode, AMoveTarget, AMoveFailHint,
    SessionPickerTargetId(AData.Metas, AMoveTarget), AMoveWithChanges,
    AData.DeleteArmSel, AData.DeleteFailHint, ARecent.Filter,
    ARecent.Sel), LBoxW - 2);
  LRow := LY;
  ABuf.SetString(LX + 1, LRow, LTitle, ThemeStyleFocus(ATheme));
  Inc(LRow);
  LRow := SessionViewPickerListRows(ABuf, LX, LRow,
    ALayout.Scrollback.Bottom, LBoxW, LTop, LBottom, ARecent.Sel,
    AData.Metas, AData.Filtered, LGroups, ATheme);
  if System.Length(AData.PreviewLines) > 0 then
    LRow := SessionViewPickerPreviewRows(ABuf, LX, LRow, LY + LBoxH,
      AData.PreviewLines, ATheme);
end;

procedure SessionViewSlashOverlayRender(ABuf: TBuffer;
  const ALayout: TSessionLayout; const AFilter: string; ASel: Integer;
  const ATheme: TSessionTheme);
var
  LMatched: TSessionCommandMetaArray;
  LGroups: TSessionSlashGroupArray;
  LRowBase, LTopRow, LHintRow: Integer;
  LSelIdx: Integer;
begin
  SessionSlashBuild(AFilter, ASel, LMatched, LGroups, LSelIdx);
  LTopRow := ALayout.Scrollback.Bottom - 3;
  if LTopRow < ALayout.Scrollback.Y then
    LTopRow := ALayout.Scrollback.Y;
  LHintRow := ALayout.Scrollback.Bottom - 1;
  LRowBase := LTopRow;
  LRowBase := SessionViewSlashOverlayBody(ABuf, LMatched, LGroups, LSelIdx,
    AFilter, ALayout.Scrollback.Width, LRowBase, LHintRow, ATheme);
  SessionViewSlashOverlayTail(ABuf, AFilter, LRowBase, LTopRow, LHintRow,
    ALayout.Scrollback.Y, ALayout.Scrollback.Width, ATheme);
end;

procedure SessionViewSlashMenuRender(ABuf: TBuffer;
  const ALayout: TSessionLayout; ASlashMode: Boolean; const AFilter: string;
  ASel: Integer; const ATheme: TSessionTheme);
var
  LMatched: TSessionCommandMetaArray;
  LGroups: TSessionSlashGroupArray;
  LRowBase, LTopRow, LHintRow: Integer;
  LText: string;
  LSelIdx: Integer;
begin
  if not ASlashMode then
    Exit;
  if (ALayout.Subview.Height = 0) or (not SessionViewWorkbenchActive(ALayout)) then
  begin
    SessionViewSlashOverlayRender(ABuf, ALayout, AFilter, ASel, ATheme);
    Exit;
  end;
  SessionSlashBuild(AFilter, ASel, LMatched, LGroups, LSelIdx);
  LTopRow := ALayout.Subview.Top;
  LHintRow := ALayout.Subview.Bottom - 1;
  LRowBase := LTopRow + 1;
  SessionViewSlashMenuHead(ABuf, LRowBase, LTopRow, LHintRow,
    ALayout.Subview.Width, System.Length(LMatched) = 0, ATheme);
  if System.Length(LMatched) <> 0 then
  begin
    LRowBase := SessionViewSlashGroupRows(ABuf, LMatched, LGroups, LSelIdx,
      AFilter, ALayout.Subview.Width, LRowBase, LHintRow, ATheme);
  end;
  LText := '';
  if (LSelIdx >= 0) and (LSelIdx < System.Length(LMatched)) then
    LText := SessionViewSlashSelSuffix(LMatched[LSelIdx].Name,
      LMatched[LSelIdx].Desc,
      System.Length(TuiSlashFilterText(AFilter)) +
        Ord(LHintRow <= LTopRow) * System.Length('  · Esc 关闭'),
      ALayout.Subview.Width);
  SessionViewSlashMenuTail(ABuf, AFilter, LText, LTopRow, LHintRow, LRowBase,
    ALayout.Subview.X, ALayout.Subview.Width, LHintRow <= LTopRow, ATheme);
end;

procedure SessionViewModalRender(ABuf: TBuffer; const ALayout: TSessionLayout;
  const AModal: TTuiModalState; const ACache: TSessionModalCache;
  const ATree: TSessionResponseTree; const AModel: TSessionModel;
  const ATheme: TSessionTheme);
var
  LRoot, LSub: Integer;
  LNodes: array of Integer;
  LBoxW, LBoxH, LX, LY: Integer;
  LS: TSubtreeStats;
  LHitN: Integer;
begin
  if AModal.Root = '' then
    Exit;
  LRoot := SessionExportRootNode(ATree, AModal.Root);
  if LRoot < 0 then
    Exit;
  BoxWidthX(ALayout, 56, 0, LBoxW, LX);
  if AModal.SearchOpen then
  begin
    LHitN := System.Length(ACache.SearchHits);
    SessionExportModalGeom(ALayout.Scrollback.Bottom,
      ALayout.Scrollback.Y, LHitN, CODE888_TUI_MODAL_SEARCH_MAX_HITS,
      LBoxH, LY);
    SessionViewModalSearchRender(ABuf, LX, LY, LBoxW, LBoxH,
      SessionExportSearchTitle(AModal.Root, AModal.Search),
      SessionExportSearchQueryLine(AModal.Search, LHitN),
      AModal.SearchSel,
      SessionExportSearchRowTexts(ATree, AModel, ACache.SearchHits),
      SessionExportModalJumpOn(LHitN), ATheme);
    Exit;
  end;
  if AModal.DiffOpen then
  begin
    if AModal.DiffResult then
    begin
      LHitN := System.Length(ACache.DiffItems);
      SessionExportModalGeom(ALayout.Scrollback.Bottom,
        ALayout.Scrollback.Y, LHitN, 8, LBoxH, LY);
      SessionViewModalDiffResultRender(ABuf, LX, LY, LBoxW, LBoxH,
        SessionExportDiffResultTitle,
        SessionExportDiffStatsLine(ACache.DiffStats),
        AModal.DiffResSel,
        SessionExportDiffRowTexts(ATree, ACache.DiffItems),
        SessionExportModalNoDiff(ACache.DiffStats.Dropped,
          ACache.DiffStats.Added), ATheme);
    end
    else
    begin
      LHitN := System.Length(ACache.DiffCands);
      SessionExportModalGeom(ALayout.Scrollback.Bottom,
        ALayout.Scrollback.Y, LHitN, 8, LBoxH, LY);
      SessionViewModalDiffPickerRender(ABuf, LX, LY, LBoxW, LBoxH,
        SessionExportDiffPickerTitle,
        SessionExportDiffCandCountText(LHitN),
        AModal.DiffSel,
        SessionExportDiffCandRowTexts(ATree, AModel, ACache.DiffCands),
        SessionExportModalSelectOn(LHitN), ATheme);
    end;
    Exit;
  end;
  LNodes := SessionExportDialogNodes(ATree, LRoot);
  LSub := System.Length(LNodes);
  SessionViewModalDialogGeom(ALayout, LSub, LBoxH, LY);
  LS := SubtreeStats(ATree, LRoot);
  SessionViewModalDialogRender(ABuf, LX, LY, LBoxW, LBoxH,
    SessionExportDialogTitle(AModal.Root),
    SessionExportDialogRowTexts(ATree, AModel, LNodes, LSub),
    SessionExportSubtreeFooterText(LS),
    SessionExportModalActionText(AModal.Sel,
      SessionExportActCount(ATree, AModal.Root, LRoot, kModalActCount),
      SessionModalActionNames), ATheme);
end;

function SessionViewRow0(ATotalRows, AChromeRows, ASlack: Int64;
  AHeight: Integer; const AView: TTuiViewState): Int64;
var
  LMax: Int64;
begin
  LMax := SessionFollowRowMax(ATotalRows, AChromeRows, ASlack, AHeight);
  if SessionViewIsFollow(AView) then
    Result := LMax
  else
  begin
    Result := AView.Offset;
    if Result > LMax then
      Result := LMax;
  end;
end;

function SessionViewLocatePos(ARow0: Int64; AViewH: Integer;
  const AModel: TSessionModel; ARenderer: TSessionRenderer;
  AX, AY: Integer; out ABlock, ALocal, ACol: Integer): Boolean;
var
  LRow: Integer;
  LI: Integer;
  LAdj, LChrome: Integer;
begin
  Result := False;
  if (AY < 0) or (AY >= AViewH) then
    Exit;
  if ARenderer.MapViewRow(AY, AModel.Generation, ARow0, LAdj, LChrome) then
    if LChrome >= 0 then
    begin
      ABlock := LChrome;
      ALocal := -1;
      ACol := AX;
      Exit(True);
    end
    else
      AY := LAdj;
  if not AModel.ViewRowToLogicalPos(ARow0, AY, AX, LRow, ACol) then
    Exit;
  if LRow < 0 then
    Exit;
  ABlock := AModel.BlockIndexForLogicalRow(LRow);
  if ABlock < 0 then
    Exit;
  ALocal := LRow;
  for LI := 0 to ABlock - 1 do
    Dec(ALocal, System.Length(AModel.BlockAt(LI).Lines));
  Result := True;
end;

function SessionViewHoverHit(const AModel: TSessionModel; ARow0: Int64;
  AViewH, AViewTop: Integer; ARenderer: TSessionRenderer;
  const ASpans: TTuiLinkOverlay; AX, AY: Integer;
  out ALinkIdx, ANodeIdx: Integer): THoverTarget;
var
  LBlock, LLocal, LCol: Integer;
  LBlk: TSessionBlock;
  LRow: Integer;
  LI: Integer;
begin
  ALinkIdx := -1;
  ANodeIdx := -1;
  Result := htNone;
  if not SessionViewLocatePos(ARow0, AViewH, AModel, ARenderer,
    AX, AY, LBlock, LLocal, LCol) then
    Exit;
  LBlk := AModel.BlockAt(LBlock);
  if TuiMermaidAffordHit(LBlk, LLocal, LCol) >= 0 then
    Exit(htMermaidButton);
  LRow := AY + AViewTop;
  LI := SessionHoverLinkAt(ASpans, LRow, AX);
  if LI >= 0 then
  begin
    ALinkIdx := LI;
    Exit(htLink);
  end;
  LI := TuiMermaidNodeHit(LBlk, LLocal, LCol);
  if LI >= 0 then
  begin
    ANodeIdx := LBlk.MermaidNodeHits[LI].NodeIdx;
    Exit(htMermaidNode);
  end;
end;

procedure SessionViewHoverHighlight(ABuf: TBuffer; const AScroll: TRect;
  var AHover: TSessionHover; const AModel: TSessionModel;
  ARenderer: TSessionRenderer; ARow0: Int64; AViewH: Integer);
var
  LBlock, LLocal, LCol: Integer;
  LRow, LBX, LBtnW: Integer;
  LTarget: THoverTarget;
  LBlk: TSessionBlock;
begin
  if (AHover.X < 0) or (AHover.Y < 0) then
    Exit;
  if (AHover.Y < 0) or (AHover.Y >= AScroll.Height) or
    (not SessionViewLocatePos(ARow0, AViewH, AModel, ARenderer,
      AHover.X, AHover.Y, LBlock, LLocal, LCol)) then
  begin
    SessionViewHoverStrip(ABuf, AScroll, AHover, AModel, ARenderer,
      ARow0, AViewH);
    Exit;
  end;
  LBlk := AModel.BlockAt(LBlock);
  if not TuiIsMermaidAffordRow(LBlk, LLocal) then
  begin
    SessionViewHoverStrip(ABuf, AScroll, AHover, AModel, ARenderer,
      ARow0, AViewH);
    Exit;
  end;
  if TuiMermaidAffordHit(LBlk, LLocal, LCol) >= 0 then
    LTarget := htMermaidButton
  else
    LTarget := htNone;
  if (AHover.BtnRow >= 0) and (AHover.BtnRow <> AHover.Y) then
    SessionViewHoverStrip(ABuf, AScroll, AHover, AModel, ARenderer,
      ARow0, AViewH);
  LRow := AHover.Y + AScroll.Y;
  if not SessionViewHoverBtnGeom(AScroll.X, AScroll.Width, AScroll.Y,
    AHover.Y, LBX, LBtnW, LRow) then
  begin
    AHover.BtnRow := -1;
    Exit;
  end;
  if not SessionViewHoverBtnPaint(ABuf, LBX, LRow, LBtnW,
    kMermaidButtonText, LTarget = htMermaidButton) then
  begin
    AHover.BtnRow := -1;
    Exit;
  end;
  if LTarget = htMermaidButton then
    AHover.BtnRow := AHover.Y
  else
    AHover.BtnRow := -1;
end;

procedure SessionViewHoverStrip(ABuf: TBuffer; const AScroll: TRect;
  var AHover: TSessionHover; const AModel: TSessionModel;
  ARenderer: TSessionRenderer; ARow0: Int64; AViewH: Integer);
var
  LBlock, LLocal, LCol: Integer;
  LRow, LBX, LBtnW: Integer;
  LBlk: TSessionBlock;
begin
  if AHover.BtnRow < 0 then
    Exit;
  if AHover.BtnRow >= AScroll.Height then
  begin
    AHover.BtnRow := -1;
    Exit;
  end;
  if not SessionViewLocatePos(ARow0, AViewH, AModel, ARenderer,
    0, AHover.BtnRow, LBlock, LLocal, LCol) then
  begin
    AHover.BtnRow := -1;
    Exit;
  end;
  LBlk := AModel.BlockAt(LBlock);
  if not TuiIsMermaidAffordRow(LBlk, LLocal) then
  begin
    AHover.BtnRow := -1;
    Exit;
  end;
  LRow := AHover.BtnRow + AScroll.Y;
  if not SessionViewHoverBtnGeom(AScroll.X, AScroll.Width, AScroll.Y,
    AHover.BtnRow, LBX, LBtnW, LRow) then
  begin
    AHover.BtnRow := -1;
    Exit;
  end;
  if not SessionViewHoverBtnPaint(ABuf, LBX, LRow, LBtnW,
    kMermaidButtonText, False) then
  begin
    AHover.BtnRow := -1;
    Exit;
  end;
  AHover.BtnRow := -1;
end;

procedure SessionViewNodeHover(ABuf: TBuffer; const AScroll: TRect;
  const AHover: TSessionHover; const AModel: TSessionModel;
  ARenderer: TSessionRenderer; ARow0: Int64; AViewH: Integer);
var
  LBlk: TSessionBlock;
  LBlock, LLocal, LCol: Integer;
  Y, I, LX: Integer;
  LBufRow: Integer;
  LRight: Integer;
  LHoverNode: Integer;
begin
  if (AHover.X < 0) or (AHover.Y < 0) then
    Exit;
  LHoverNode := -1;
  if (AHover.Y >= 0) and (AHover.Y < AScroll.Height) and
    SessionViewLocatePos(ARow0, AViewH, AModel, ARenderer,
      AHover.X, AHover.Y, LBlock, LLocal, LCol) then
    LHoverNode := SessionViewHoverNodeIdx(AModel, LBlock, LLocal, LCol);
  LRight := AScroll.X + AScroll.Width;
  for Y := 0 to AScroll.Height - 1 do
  begin
    if not SessionViewLocatePos(ARow0, AViewH, AModel, ARenderer,
      0, Y, LBlock, LLocal, LCol) then
      Continue;
    LBlk := AModel.BlockAt(LBlock);
    for I := 0 to System.Length(LBlk.MermaidNodeHits) - 1 do
      if LBlk.MermaidNodeHits[I].Row = LLocal then
      begin
        LBufRow := Y + AScroll.Y;
        LX := LBlk.MermaidNodeHits[I].ColTo;
        if LX > LRight then
          LX := LRight;
        SessionViewNodeSpanBold(ABuf, LBlk.MermaidNodeHits[I].ColFrom,
          LX, LBufRow,
          LBlk.MermaidNodeHits[I].NodeIdx = LHoverNode);
      end;
  end;
end;

procedure SessionViewNavRingPaint(ABuf: TBuffer; const ALayout: TSessionLayout;
  const ANav: TSessionNavRing; const ACells: array of TNavTickCellRec;
  const ATheme: TSessionTheme);
var
  I: Integer;
  LGlyph: string;
  LStyle: TStyle;
begin
  if not ANav.Visible then
    Exit;
  for I := 0 to System.Length(ACells) - 1 do
  begin
    SessionViewNavCell(ACells[I].State, ATheme, ACells[I].Hot,
      LGlyph, LStyle);
    ABuf.SetString(ANav.Rect.X + ACells[I].DX,
      ALayout.Scrollback.Y + ANav.Rect.Y + ACells[I].DY, LGlyph, LStyle);
  end;
end;

function SessionViewModalActionDispatch(AModalSel, AModalAct: Integer;
  const ACopy, AMarkdown: string; ARootNode: Integer;
  AOnCopy: TSessionCopyFn; ACloseScroll: TSessionCloseScrollFn;
  ADispatch: TSessionDispatchFn; ADiffCands: TSessionDiffCandsFn;
  const AMsg: TTuiMsg; out AEffects: array of TTuiEffect): Integer;
begin
  case AMsg.Arg of
    kModalActCopy:
      begin
        AOnCopy(ACopy);
        Result := 0;
      end;
    kModalActExport:
      begin
        AOnCopy(AMarkdown);
        Result := 0;
      end;
    kModalActSearch:
      Result := ADispatch(AMsg, AEffects);
    kModalActJumpFail:
      begin
        ACloseScroll(ARootNode);
        Result := 0;
      end;
    kModalActDiff:
      begin
        Result := ADispatch(AMsg, AEffects);
        ADiffCands(ARootNode);
      end;
  else
    Result := ADispatch(AMsg, AEffects);
  end;
end;

function SessionViewApplyMouse(AKind: TMouseEventKind; AButton: TMouseButton;
  AX, AY: Integer; ANowMs: Int64; AViewTop: Integer;
  var AHover: TSessionHover; const ASpans: TTuiLinkOverlay;
  var ANavHover: Integer; var AView: TTuiViewState; ATotalRows, AViewH: Integer;
  AScrollActive: Boolean; const ATrack: TRect;
  var ARegion: TSessionScrollRegion; var AFx: array of TTuiEffect;
  ARow0: Int64; const AModel: TSessionModel; ARenderer: TSessionRenderer;
  const ATicks: array of TNavTickCellJump; ATickAt, ATickJumpPos: Integer;
  AOnDown: TSessionMouseDownFn; AOnDrag: TSessionMouseDragFn;
  AOnUp: TSessionMouseUpFn; AOnTickJump: TSessionTickJumpFn;
  AOnJumpScroll: TSessionJumpScrollFn): Boolean;
var
  LTarget: THoverTarget;
  LLinkIdx: Integer;
  LNodeIdx: Integer;
begin
  Result := True;
  AY := AY - AViewTop;
  if AKind = mkMoved then
  begin
    LTarget := SessionViewHoverHit(AModel, ARow0, AViewH, AViewTop,
      ARenderer, ASpans, AX, AY, LLinkIdx, LNodeIdx);
    Result := SessionHoverNeedRedraw(AHover, Ord(LTarget), AY,
      LLinkIdx, LNodeIdx, ATickAt);
    SessionHoverMove(AHover, Ord(LTarget), AX, AY,
      LLinkIdx, LNodeIdx, ATickAt);
    ANavHover := AHover.Nav;
    Exit;
  end;
  if (AKind in [mkScrollUp, mkScrollDown]) and AScrollActive then
  begin
    SessionViewWheelAnchor(AView, ATotalRows, AViewH);
    if AKind = mkScrollUp then
      AOnJumpScroll(-kMouseWheelLines)
    else
      AOnJumpScroll(kMouseWheelLines);
    Exit;
  end;
  if AButton <> mbLeft then
    Exit;
  case AKind of
    mkDown:
      begin
        if ATickJumpPos >= 0 then
        begin
          AOnTickJump(ATickJumpPos);
          Exit;
        end;
        AOnDown(AX, AY, ANowMs);
      end;
    mkDrag:
      begin
        AOnDrag(AX, AY);
      end;
    mkUp:
      begin
        AOnUp(ANowMs);
      end;
    mkMoved, mkScrollUp, mkScrollDown: ;
  end;
end;

procedure SessionViewViewportRender(ABuf: TBuffer; const ALayout: TSessionLayout;
  const AView: TTuiViewState; var AFollow: TSessionFollowAnchor;
  const ATree: TSessionResponseTree; const ANavRoots: array of TSessionReqState;
  ATurnActive: Boolean; const AModel: TSessionModel;
  ARenderer: TSessionRenderer; const AFoldExpanded: array of Int64;
  const AFoldTree: array of string; const ASel: TSessionSelection;
  var AUnseen: TSessionUnseen; var AHover: TSessionHover;
  const ASpans: TTuiLinkOverlay; const ACells: array of TNavTickCellRec;
  const ANav: TSessionNavRing;
  AViewH, AViewTop: Integer;
  AImagePixels: Boolean; const ATheme: TSessionTheme);
var
  LFold: TSessionFoldOptions;
  LW: Integer;
  LSpans: array of TTreeFoldSpan;
  LRow0: Int64;
  LShort, LStep, LI: Integer;
  LRow0b: Int64;
begin
  LFold := SessionViewFoldOptions(AFoldExpanded);
  if System.Length(ATree.Nodes) > 0 then
  begin
    LW := ALayout.Scrollback.Width - 8;
    if LW < 16 then
      LW := 16;
    LSpans := SessionViewTreeFoldSpans(ATree, AFoldTree,
      ANavRoots, ATurnActive, LW);
    AFollow.ChromeRows := SessionViewChromeRows(LSpans);
    LFold.TreeSpans := LSpans;
  end
  else
    AFollow.ChromeRows := 0;
  SessionFollowNewGen(AFollow, AModel.Generation, AFollow.ChromeRows <> 0);
  LRow0 := SessionViewRow0(AModel.TotalRows, AFollow.ChromeRows,
    AFollow.Slack, ALayout.Scrollback.Height, AView);
  if SessionViewIsFollow(AView) then
    for LI := 1 to 3 do
    begin
      LShort := ARenderer.MeasureViewShortfall(AModel, LRow0, LFold,
        ALayout.Scrollback.Height);
      if (LShort <= 0) or (LRow0 <= 0) then
        Break;
      LStep := SessionFollowConvergeStep(LShort, LRow0);
      LRow0 := LRow0 - LStep;
      AFollow.Slack := AFollow.Slack + LStep;
    end;
  ARenderer.Render(AModel, LRow0, ABuf,
    DefaultRenderTheme(ATheme), LFold, ASel, ALayout.Scrollback.Height,
    ALayout.Scrollback.Y, AImagePixels);
  SessionUnseenNoteRender(AUnseen, SessionViewIsFollow(AView),
    AModel.TotalRows);
  if (not SessionViewIsFollow(AView)) and (AUnseen.Unseen > 0) then
    ABuf.SetString(ALayout.Scrollback.X, ALayout.Scrollback.Y,
      SessionViewUnseenText(AUnseen.Unseen),
      ThemeStyleFocus(ATheme));
  LRow0b := SessionViewRow0(AModel.TotalRows, AFollow.ChromeRows,
    AFollow.Slack, AViewH, AView);
  SessionViewHoverHighlight(ABuf, ALayout.Scrollback, AHover, AModel,
    ARenderer, LRow0b, AViewH);
  SessionViewNodeHover(ABuf, ALayout.Scrollback, AHover, AModel,
    ARenderer, LRow0b, AViewH);
  SessionViewNavRingPaint(ABuf, ALayout, ANav, ACells, ATheme);
end;

function SessionViewClickAction(ARow0: Int64; AViewH: Integer;
  const AModel: TSessionModel; ARenderer: TSessionRenderer;
  AX, AY: Integer; AOnRoot: TSessionClickRootFn;
  AOnRootId: TSessionClickRootIdFn; AOnFolded: TSessionClickFoldedFn;
  out AMermaid, AFoldToggle, ANode, ARootOpen: string;
  out ARootFolded: Boolean; out AClear: Boolean): TSessionClickAction;
var
  LBlock, LRoot: Integer;
  LLocal: Integer;
  LCol: Integer;
  LBlk: TSessionBlock;
  LAff: Integer;
  LNode: Integer;
begin
  AMermaid := '';
  AFoldToggle := '';
  ANode := '';
  ARootOpen := '';
  ARootFolded := False;
  AClear := False;
  Result := scaNone;
  if not SessionViewLocatePos(ARow0, AViewH, AModel, ARenderer,
    AX, AY, LBlock, LLocal, LCol) then
  begin
    Exit;
  end;
  LBlk := AModel.BlockAt(LBlock);
  LAff := TuiMermaidAffordHit(LBlk, LLocal, LCol);
  if LAff >= 0 then
  begin
    AMermaid := LBlk.MermaidAffords[LAff].Source;
    Result := scaCopyMermaid;
    Exit;
  end;
  LAff := TuiMermaidAffordIndexOf(LBlk, LLocal);
  if LAff >= 0 then
  begin
    { affordance 行未中按钮：载荷清空（latch 语义，与旧内联一致——
      标签区/右侧空白皆清；仅标签区附折叠切换）。 }
    if SessionModalAffordZone(LAff, LCol) = 0 then
      AFoldToggle := LBlk.MermaidAffords[LAff].Source;
    Result := scaAffordMiss;
    Exit;
  end;
  LNode := TuiMermaidNodeHit(LBlk, LLocal, LCol);
  if LNode >= 0 then
  begin
    ANode := LBlk.MermaidNodeHits[LNode].Caption;
    Result := scaCopyNode;
    Exit;
  end;
  if (LLocal <> -1) and (LBlk.Kind <> sbUser) then
  begin
    { kind 守卫退出前仍清载荷（与旧内联一致：旧先清后判，kind 退出已清）。 }
    AClear := True;
    Exit;
  end;
  LRoot := AOnRoot(LBlock);
  if LRoot < 0 then
  begin
    Exit;
  end;
  { 空 Id 不提前退出（与旧内联一致：清载荷 + Fold/ModalOpen 空串 no-op；
    隐式根 Id 可能为空，提前退出会漏清 latch）。 }
  ARootOpen := AOnRootId(LRoot);
  { 全 miss 清载荷（latch = 上次单击结果；旧在 kind 守卫后、根查询前清）。 }
  AClear := True;
  ARootFolded := AOnFolded(ARootOpen);
  Result := scaAllMiss;
end;

procedure SessionViewReviewDiscover(var AReview: TReviewState;
  var ASessionAccept: Boolean; AReaderAssigned: Boolean;
  AOnQuery: TSessionDiffQueryFn;
  out AMessage: string);
var
  QHunks: TWorkspaceDiffHunkArray;
  Hunks: TReviewHunkArray;
  QErr: string;
  QOk: Boolean;
begin
  AMessage := '';
  if ASessionAccept then
  begin
    SessionViewReviewOpen(AReview, [], True);
    AMessage := 'session-accepted: review skipped (esc closes)';
    Exit;
  end;
  if not AReaderAssigned then
  begin
    SessionViewReviewOpen(AReview, [], True);
    AMessage := 'not a git repository';
    Exit;
  end;
  QErr := '';
  QHunks := nil;
  QOk := False;
  try
    QOk := AOnQuery('', 'HEAD', QHunks, QErr);
  except
    on E: Exception do
    begin
      QOk := False;
      QErr := 'HOOK-THROW:' + E.Message;
      QHunks := nil;
    end;
  end;
  if Pos('HOOK-THROW:', QErr) = 1 then
  begin
    SessionViewReviewOpen(AReview, [], True);
    AMessage := 'diff failed: ' + QErr;
    Exit;
  end;
  if not QOk then
  begin
    SessionViewReviewOpen(AReview, [], True);
    if (QErr = '') or (Pos('not a git repository', QErr) > 0) or
      (QErr = 'empty work root') then
      AMessage := 'not a git repository'
    else
      AMessage := 'diff failed: ' + QErr;
    Exit;
  end;
  Hunks := SessionViewReviewCopyHunks(QHunks);
  SessionViewReviewOpen(AReview, Hunks, True);
end;

function SessionViewReviewDecide(var AReview: TReviewState;
  var ASessionAccept: Boolean; AOnClose: TSessionReviewCloseFn;
  AOnRestore: TSessionReviewRestoreFn;
  out AEffects: array of TTuiEffect): Integer;
var
  Patch, RErr: string;
begin
  Result := 0;
  case AReview.Decision of
    rdAccept, rdSessionAccept, rdReject:
    begin
      SessionViewReviewNoteSession(ASessionAccept, AReview.Decision);
      Patch := SessionViewReviewReversePatch(AReview);
      if Patch <> '' then
      begin
        if not Assigned(AOnRestore) then
        begin
          AReview.Message := 'restore failed: workspace bridge unavailable';
          AReview.Decision := rdNone;
          Exit(0);
        end;
        RErr := '';
        try
          RErr := AOnRestore(Patch);
        except
          on E: Exception do
            RErr := 'HOOK-THROW:' + E.Message;
        end;
        if RErr <> '' then
        begin
          AReview.Message := 'restore failed: ' + RErr;
          AReview.Decision := rdNone;
          Exit(0);
        end;
      end;
      AOnClose;
    end;
    rdAbort:
    begin
      AOnClose;
      if Result < System.Length(AEffects) then
      begin
        AEffects[Result].Kind := efCancelRun;
        AEffects[Result].Payload := '';
      end;
      Inc(Result);
    end;
  end;
end;

function SessionViewDispatchMsg(const AMsg: TTuiMsg; AIsEdit: Boolean;
  AOnEditor: TSessionMsgEditorFn; AOnDispatch: TSessionMsgDispatchFn;
  AOnEnter: TSessionMsgEnterFn; AOnSlashCmd: TSessionMsgSlashCmdFn;
  AOnModal: TSessionMsgModalFn; AOnSlashTab: TSessionMsgSlashTabFn;
  ANowSec: Double; out AEffects: array of TTuiEffect): Integer;
var
  LHandled: Boolean;
begin
  if AIsEdit then
  begin
    AOnEditor(AMsg, AEffects, LHandled);
    if LHandled then
      Exit(0);
  end;
  case AMsg.Action of
    taEnter:
      begin
        Result := AOnDispatch(AMsg, ANowSec, AEffects);
        AOnEnter(AMsg);
      end;
    taSlashCommand:
      begin
        Result := AOnDispatch(AMsg, ANowSec, AEffects);
        AOnSlashCmd(AMsg);
      end;
    taModalAction:
      Result := AOnModal(AMsg, AEffects);
    taSlashTab:
      begin
        Result := AOnDispatch(AMsg, ANowSec, AEffects);
        AOnSlashTab(AMsg);
      end;
  else
    Result := AOnDispatch(AMsg, ANowSec, AEffects);
  end;
end;

procedure SessionViewFrameRender(ABuf: TBuffer; AWidth, AHeight: Integer;
  APanelsVisible: Boolean; AEditorLines: Integer;
  var AViewport: TSessionViewport; var AScroll: TSessionScrollState;
  const AModel: TSessionModel; ARenderer: TSessionRenderer;
  var AUnseen: TSessionUnseen; const AView: TTuiViewState;
  const AFollow: TSessionFollowAnchor;
  AOnNavRing: TSessionFrameNavFn; AOnViewport: TSessionFrameViewportFn;
  AOnScroll: TSessionFrameScrollFn; AOnPanels: TSessionFramePanelsFn;
  AOnOverlays: TSessionFrameOverlaysFn);
var
  L: TSessionLayout;
  LTotal: Int64;
  LTrack: TRect;
  LRegion: TSessionScrollRegion;
begin
  L := TuiLayout(AWidth, AHeight, APanelsVisible, AEditorLines);
  SessionViewportSet(AViewport, L.Scrollback.Height, L.Scrollback.Y);
  LTotal := AModel.TotalRows;
  AScroll.Active := SessionViewScrollActive(LTotal, L.Scrollback.Height);
  AModel.SetWrapWidth(SessionViewWrapWidth(ABuf.Width, AScroll.Active));
  if AScroll.Active then
    SessionViewScrollTrack(L.Scrollback, LTrack, AScroll.Track)
  else
    LTrack := Default(TRect);
  SessionUnseenNoteRender(AUnseen, SessionViewIsFollow(AView), LTotal);
  AOnNavRing(L);
  AOnViewport(ABuf, L);
  if AScroll.Active then
  begin
    SessionViewScrollRegion(LRegion, LTotal, L.Scrollback.Height,
      SessionViewRow0(AModel.TotalRows, AFollow.ChromeRows,
        AFollow.Slack, L.Scrollback.Height, AView));
    AOnScroll(ABuf, L, LTrack, LRegion);
  end;
  AOnPanels(ABuf, L);
  AOnOverlays(ABuf, L);
end;

end.
