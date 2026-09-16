unit code888.tui.session;

{**
 * M13 S8 — TuiSession：一个会话的 UI 状态闭环（纯状态 + 合成渲染，无 IO）。
 *
 * 职责唯一：把「事件 → TuiDispatch（纯函数）→ 三区渲染（core buffer）」
 * 串成一个可单测整体。核心持有：
 *   - TSessionModel（虚拟 scrollback，S4）
 *   - TSessionRenderer（增量行渲染，S5）
 *   - TTuiState（reducer 状态，S7）
 * 输出只有 TBuffer（由 core TFrame.Buffer 提供）；不碰终端、不碰 runtime。
 *
 * 可重构性：本单元没有键位表（code888.tui.input）、没有 IO 边界
 * （code888.tui.port）、没有主循环（code888.tui.loop）——各司其职。
 *}

{$mode objfpc}{$H+}
{$modeswitch advancedrecords}

interface

uses
  nextpas.core.base,
  nextpas.core.json,
  nextpas.core.json.value,
  nextpas.core.json.types,
  nextpas.core.time,
  nextpas.core.tui.base,
  nextpas.core.tui.buffer,
  nextpas.core.tui.cell,
  nextpas.core.tui.style,
  nextpas.core.tui.modifier,
  nextpas.core.tui.color,
  nextpas.core.tui.event,
  nextpas.core.tui.clipboard,
  nextpas.core.tui.borders,
  nextpas.core.tui.image_cap,
  nextpas.core.tui.widget.input_editor,
  nextpas.core.tui.widget.scrollbar,
  code888.session,
  code888.tui.theme,
  code888.tui.scrollback,
  code888.tui.scrollback.types,
  code888.tui.selection,
  code888.tui.slash,
  code888.tui.render,
  { 分层：会话类型一律经 session 门面（含 migration 类型/枚举重导出，
    B113 门面唯一入口，实现节亦不直连 migration）；
    TTuiState 经 app，计时/视图经 app.status/app.view，动作/快照别名经 port。
    layout/scroll/tree/complete/statusproc 为叶类型窄导入
    （app/port 未重导出，签名必需）。
    t17b 回退注记：曾试接口 uses 经 session.view 单面收敛（≤8），
    但主题/投影/补全/slash/tree 等数十符号需直见，view 转出口
    逐一重导出反而造大而全面；先回直引保绿，瘦身改走 facet 搬代码，
    不再藏 uses。view 仅留 motion/dirty/link/img/clip/selection/
    tree/mermaid 纯函数窄口转发。 }
  code888.tui.app,
  code888.tui.app.status,
  code888.tui.review,
  code888.tui.keybinds,
  code888.tui.port,
  code888.tui.layout,
  code888.tui.scroll,
  code888.tui.tree,
  code888.tui.complete,
  code888.tui.statusproc,
  code888.tui.session.view,
  code888.version;

{ 会话窄口别名（TSession* 经 view facet 转出口；与叶单元直引同 underlying
  类型，兼容；瘦身未走藏 uses 路线，字段改名保留减少 churn）。 }
type
  TSessionModel = code888.tui.session.view.TSessionModel;
  TSessionRenderer = code888.tui.session.view.TSessionRenderer;
  TSessionTheme = code888.tui.session.view.TSessionTheme;
  TSessionSelection = code888.tui.session.view.TSessionSelection;
  TSessionScrollHit = code888.tui.session.view.TSessionScrollHit;
  TSessionScrollCtrl = code888.tui.session.view.TSessionScrollCtrl;
  TSessionScrollRegion = code888.tui.session.view.TSessionScrollRegion;
  TSessionLayout = code888.tui.session.view.TSessionLayout;
  TSessionResponseTree = code888.tui.session.view.TSessionResponseTree;
  TSessionNavTicks = code888.tui.session.view.TSessionNavTicks;
  TSessionReqState = code888.tui.session.view.TSessionReqState;
  TSessionDiffItem = code888.tui.session.view.TSessionDiffItem;
  TSessionDiffStats = code888.tui.session.view.TSessionDiffStats;
  TSessionRootIds = code888.tui.session.view.TSessionRootIds;
  TSessionKeybinds = code888.tui.session.view.TSessionKeybinds;
  TSessionSlashGroup = code888.tui.session.view.TSessionSlashGroup;
  TSessionSlashGroupArray = code888.tui.session.view.TSessionSlashGroupArray;
  TSessionCommandMeta = code888.tui.session.view.TSessionCommandMeta;
  TSessionCommandMetaArray = code888.tui.session.view.TSessionCommandMetaArray;
  TSessionRenderMermaid = code888.tui.session.view.TSessionRenderMermaid;
  TSessionFoldOptions = code888.tui.session.view.TSessionFoldOptions;
  TSessionBlock = code888.tui.session.view.TSessionBlock;
  TSessionCompletionArray = code888.tui.session.view.TSessionCompletionArray;
  TSessionCompleteDirArray = code888.tui.session.view.TSessionCompleteDirArray;
  TSessionCompleteEntryArray = code888.tui.session.view.TSessionCompleteEntryArray;
  TSessionStatusRunner = code888.tui.session.view.TSessionStatusRunner;

const
  kScrollWheelLines = CODE888_TUI_SCROLL_WHEEL_LINES;              { S21 滚轮一次滚动行数（SCROLL §3；单源 CODE888_TUI_SCROLL_WHEEL_LINES） }
  { 刀 48：OSC52 载荷上限（锚 codex clipboard_copy.rs OSC52_MAX_RAW_BYTES=
    100_000——编码前拒绝防淹没终端；仅 cmOSC52 限，cmExternal 无此限；单源 CODE888_TUI_OSC52_MAX_BYTES） }
  kOsc52MaxBytes = CODE888_TUI_OSC52_MAX_BYTES;
  { 刀 50：复制反馈 hint 瞬态时长（秒；锚 grok show_toast 90 tick@30fps≈3s
    的本地化收紧——状态行前插段为常驻行非 overlay，短驻减少占用；单源 CODE888_TUI_COPY_HINT_SEC） }
  kCopyHintSeconds = CODE888_TUI_COPY_HINT_SEC;

type
  { 刀 48：复制发射测试钩子（nil 默认 = core TClipboard.Copy 真发射；测试注入
    捕获载荷——core 直写 fd1 不可测，钩子为确定性单元断言唯一通道，与
    ClipboardMethod 注入同风格） }
  TCopySink = procedure(const AText: string) of object;

  { 刀 62：picker 两段式删除回调——True=已删（UI 摘除条目），False=失败
    （瞬态提示）。loop 注入桥实现；桥侧守卫绑定中会话与 busy }
  TDeleteSessionFn = function(const AId: string): Boolean of object;

  { t15：复核恢复钩子——''=成功，非空=行内诊断（桥侧落盘实现；
    loop 注入，nil=fail-closed 无恢复能力，与 OnPickerDelete 同风格） }
  TReviewRestoreFn = function(const APatch: string): string of object;

  { K84：picker 重命名提交回调——True=成功（UI 更新条目题），False=失败
    （瞬态提示、保持输入态可重试）。loop 注入桥实现；守卫同 delete }
  TPickerRenameFn = function(const ASessionId, ANewTitle: string): Boolean of object;

  { K93：picker 跨根迁移回调——收 (Id, WorkspaceKey, DstRoot) 三元组；
    True=成功（行移出本桶列表），False=失败（瞬态提示、保持输入态可重试）。
    路径规整归桥层单点。K100 三态化：smoMovedSourceDirty=迁移已成立但源
    清理失败——同样移出行 + 状态行瞬态提示如实告知残留 }
  TPickerMoveFn = function(const ASessionId, AWorkspaceKey,
    ADstRoot: string; AWithChanges: Boolean): TSessionMoveOutcome of object;

{ S26：从镜像快照派生右栏 Context 真实数据（纯函数，可测）。
  RecentTools = 由后往前扫描消息里 tool_use 的工具名，去重 ≤ kMaxRecentTools 个；
  Subagents = run_agent 调用配对 tool_result（S32）。 }
function TuiSideFromSnapshot(const ASnap: TSessionSnapshot): TTuiSideExt;

{ 刀 48：载荷是否可复制（纯函数）——cmNone 恒不可；cmOSC52 受 kOsc52MaxBytes
  上限（锚 codex OSC52_MAX_RAW_BYTES；超限拒绝防淹没终端）；cmExternal 不限。 }
function TuiClipboardEligible(AMethod: TClipboardMethod; const AText: string): Boolean;

{ 刀 53：core record 构造单点（纯函数）——Method + tmux DCS 信封开关
  （TmuxPassthrough：直接终端是 tmux pane 时 OSC52 走 DCS passthrough
  信封穿透到外层终端，锚 grok clipboard.rs osc52_sequence）。 }
function TuiBuildClipboard(AMethod: TClipboardMethod;
  ATmuxPassthrough: Boolean): TClipboard;

{ 刀 50：复制结果反馈文案（纯函数）——grok ClipboardDelivery 三态本地化：
  eligible+delivered+cmOSC52 → '已复制 N 字节 · 请验证粘贴'（OSC52 发射后
  终端支持未知 = Unverified 语义）；eligible+delivered 其余 → '✓ 已复制
  N 字节'；eligible+未 delivered → '复制失败'；不合格且非 cmNone → 超上限
  取消（唯一不合格原因）；空载荷（单击清选区交互噪声）与 cmNone（显式
  off / 探测失败）→ '' 静默。N = Length(AText) 字节数。 }
function TuiCopyHintText(const AMethod: TClipboardMethod; const AText: string;
  const AEligible, ADelivered: Boolean): string;
const
  kMaxRecentTools = CODE888_TUI_MAX_RECENT_TOOLS;

{ S32：从镜像快照派生子代理列表（纯函数，可测）。
  run_agent 工具调用 → 配对同 Id 的 tool_result（同 S27 配对模式）：
  未配对 = running；ok = done；失败 = failed。
  名称取 prompt 首行；时间用消息序号换算相对秒（消息无时间戳字段，展示级近似）。 }
function TuiSubagentsFromSnapshot(const ASnap: TSessionSnapshot): TSubagentInfoArray;
const
  kMaxSubagents = CODE888_TUI_MAX_SUBAGENTS;

{ S27：从镜像快照派生待办（纯函数，可测）。刀 22 起两级：
  1) 最近一次 todo 工具调用（全量替换清单）→ 显式四态清单
     （pending/in_progress/completed/cancelled），历史工具调用忽略；
  2) 从未调用过 todo 工具 → 回退未配对 tool_use 派生（running/done
     映射为 in_progress/completed——旧「进行中工具」视图语义不变）。 }
function TuiTodoFromSnapshot(const ASnap: TSessionSnapshot): TTodoItemArray;
const
  kMaxTodos = CODE888_TUI_MAX_TODOS;

{ 刀 22：从镜像快照派生最近 plan 内容（纯函数，可测）。
  扫描全部 pkToolUse 的 plan 工具调用，取最后一条的 content 字段；
  从未调用过 → ''（视图空态）。 }
function TuiPlanFromSnapshot(const ASnap: TSessionSnapshot): string;
{ B69：efAnswerConfirm 载荷解析单源（发射见 EmitConfirmAnswer）：
  'approve' → ''；'deny' → ''；'deny'#10'feedback' → feedback }
function ConfirmFeedbackOf(const APayload: string): string;

type
  { 刀 44：hover 目标（mkMoved 命中测试产物）。htMermaidButton =
    鼠标悬停在 mermaid affordance 的 [Copy Source] 按钮区间（渲染高亮）；
    htLink = 悬停在 OSC 8 链接 span（刀 46：scan 单写入者画 hover 样式）。 }
  THoverTarget = (htNone, htMermaidButton, htLink, htMermaidNode);  { 刀 47：+htMermaidNode }

  TuiSession = class
  private
    { Facet 分区（组合根契约）：本类仅持 Model/Renderer/State owner 引用并做
      事件→dispatch→渲染装配，不新增状态/逻辑；新增一律归 facet 单元。
      分区：渲染(view)/输入·补全/picker/剪贴板/hover·mermaid/树/模态。
      纯逻辑单源委托：picker 分组→session.picker，折叠查询→session.mermaid，
      几何/截断→session.view，复制策略→session.clipboard，
      快照守卫/衰减/hint/todo/confirm→session.state，
      输入分类/slash→session.input。
      公开面仅暴露装配必需签名，不透出 facet 内部状态。 }
    FModel: TSessionModel;       { 只读投影源；owner }
    { K65/K66 流式渐进状态：在飞部分 assistant 思考/文本 + 最近快照存档
      （注入即重投影） }
    FStreamingThink: string;
    FStreamingText: string;
    FHasSnap: Boolean;
    FLastSnap: TSessionSnapshot;
    { t16 tick 增量投影守卫（stable-prefix O(1)锚 + 世代守卫；串引用零拷贝） }
    FT16Gen: Int64;
    FT16MsgCount: Integer;
    FT16SnapId: string;
    FT16FirstId: string;
    FT16LastId: string;
    FT16ThinkLen: Integer;
    FT16TextLen: Integer;
    FT16Fast: Integer;
    FT16Full: Integer;
    FRenderer: TSessionRenderer; { owner }
    FState: TTuiState;
    FTheme: TSessionTheme;
    FViewH: Integer;                { 滚动区高（上次 Render 布局；PageUp 用） }
    FViewTop: Integer;              { 刀 45：滚动区屏幕首行（上次 Render 布局；
                                      tall TopPad=1 否则 0）——鼠标屏幕 Y → 视口 Y 换算基准 }
    { S13b 文本选择交互态（不进 reducer：临时鼠标状态，无命令语义） }
    FSelection: TSessionSelection;
    FSelActive: Boolean;
    FScrollDrag: Boolean;             { S21 滚动条拖拽会话中 }
    FScrollDragHit: TSessionScrollHit;    { S21 本次按下命中（mkUp 间保持） }
    FScrollbarActive: Boolean;        { S21 本帧滚动条可滚（visible<total） }
    FScrollbarTrack: TRect;           { S21 本帧槽位 rect（视口坐标：Y=0 = 滚动区首行；Render 记录） }
    FClickCount: Integer;           { 连击次数（双击=2 / 三击=3） }
    FLastClickMs: Int64;
    FLastDownPos: TPosition;
    FScrollCtrl: TSessionScrollCtrl;       { S21 统一滚动控制器（数学全委托 core） }
    FTree: TSessionResponseTree;            { S22 消息响应树缓存（SetSnapshot 重建） }
    FChromeRows: Int64;              { S46 展开 span 边框行滞留计数（跟随锚点） }
    FAnchorSlack: Int64;             { S46 跟随收敛余量（2E 高估的回扣；逐帧收敛） }
    FSlackGen: Int64;                { FAnchorSlack 对应模型世代（换代即清零） }
    FNavVisible: Boolean;            { D3 全局圈本帧可见（overlay；…”2 根 + 尺寸门） }
    FNavWasVisible: Boolean;         { D3 上帧可见（显隐跃迁清渲染缓存防残影） }
    FNavRect: TRect;                 { D3 环区（鼠标同系：X=buffer 列，Y=视口行） }
    FNavTicks: TSessionNavTicks;        { D3 本帧 tick 表（桶→根位；跳转实时解析行号） }
    FNavCurrent: Integer;            { D3 当前 tick（视口首行所在桶；-1 无） }
    FHoverNav: Integer;              { D3 hover tick（-1 无；mkMoved 变化重渲） }
    FRootStates: array of TSessionReqState; { D3 请求窗/环终态缓存（节点下标索引；
      UpdateNavRing 每帧填充，span 循环同读——单源；Render 唯一入口） }
    FLastDownViewY: Integer;         { S22 按下的视口行（单击根块判定） }
    FRecentMetas: TSessionMetaArray; { S24 会话 picker 数据（loop 注入；只读镜像） }
    FRecentFiltered: array of Integer; { S26 picker 过滤后下标映射（指向 FRecentMetas） }
    { S26 picker 小写列缓存（与 FRecentMetas 等长；每行每键击复用，零重复分配） }
    FRecentLowerIds: array of string;
    FRecentLowerTitles: array of string;
    FModalSearchHits: array of Integer; { S43 搜索命中节点下标缓存（查询变更重建） }
    FModalDiffCands: array of Integer;   { S44 对比候选根下标（动作打开时重建） }
    FModalDiffItems: array of TSessionDiffItem; { S44 对比结果记录（选中后一次计算） }
    FModalDiffStats: TSessionDiffStats;       { S44 对比统计（与 items 同步重建） }
    { S33 输入框自动补全（session 私有交互态；不入 reducer）
      —— FCompletionDirs 目录条目由桥注入（TUI 不直接碰 fs） }
    FCompletionOpen: Boolean;
    FCompletionSel: Integer;
    FCompletionEntries: TSessionCompletionArray;
    FCompletionDirs: TSessionCompleteDirArray;
    FCompletionDirBase: string;          { 缓存目录基（'' = 根） }
    FCompletionDirPending: Boolean;      { 目录基已变，待桥注入 }
    FCompletionDirSent: Boolean;         { 已就当前基发过 efNeedDirList }
    FCompletionSessions: TSessionCompleteEntryArray; { 最近会话（picker 同源） }
    { B4 todo 子视图选中（纯交互态，不入 reducer；UpdateTodo 后钳制；
      跨 turn 按原索引保持，锚 grok stable_id） }
    FTodoSel: Integer;
    { B3a confirm 模态（doom-loop/工具确认的展示态；问询真源在桥，
      此处只存展示文本 + 开关；不入 reducer） }
    FConfirmOpen: Boolean;
    FConfirmTool: string;
    FConfirmReason: string;
    { B69：拒绝理由输入态（n 进入；Enter 提交附理由 / Esc 空拒绝；
      纯展示态，不入 reducer） }
    FConfirmFeedbackMode: Boolean;
    FConfirmFeedback: string;
    FClipboard: TClipboardMethod;   { 释放复制通道；默认 cmNone（发布层注入 Detect） }
    FClipboardTmux: Boolean;   { 刀 53：tmux DCS 信封开关——ApplyClipboard 镜像
                              core Detect.TmuxPassthrough（TMUX 环境变量） }
    FCopySink: TCopySink;           { 刀 48：复制发射测试钩子（nil = 走 core） }
    { 刀 62：picker 滚动视口顶（显示行序，含组头）/ 删除武装选中 / 瞬态失败
      提示 / 注入 now（分组基准；'' = 实现内现取 core time）/ 删除回调 }
    FRecentScrollTop: Integer;
    FPickerNow: string;
    FOnPickerDelete: TDeleteSessionFn;
    { K84：picker 行内重命名子模态（opencode DialogSessionRename 锚——
      预填当前题 + Enter 提交 / Esc 取消；编辑器复用 core IInputEditor） }
    FRenameMode: Boolean;
    FRenameEditor: IInputEditor;
    FRenameTarget: Integer;   { FRecentFiltered 下标 }
    FRenameFailHint: Boolean;
    FOnPickerRename: TPickerRenameFn;
    { K93：picker 跨根迁移子模态（opencode dialog-move-session 锚；与
      rename 模态互斥共用单行编辑器——键路先到先消费结构保证不同时活动） }
    FMoveMode: Boolean;
    FMoveWithChanges: Boolean;   { K99：Ctrl+T 切换——随迁未提交变更 }
    FMoveTarget: Integer;     { FRecentMetas 下标 }
    FMoveFailHint: Boolean;
    FOnPickerMove: TPickerMoveFn;
    FDeleteArmSel: Integer;   { 刀 62：武装中的 filtered 下标；-1 = 未武装 }
    FDeleteFailHint: Boolean; { 刀 62：删除失败瞬态提示（下一键清除） }
    { 刀 50：复制结果瞬态 hint（状态行前插段；FCopyHintUntil = NowSeconds
      过期时刻；'' = 无。loop AdvanceCopyHint 过期翻转驱动重渲） }
    FCopyHint: string;
    FCopyHintUntil: Double;
    { K83：重试瞬态提示展示态（快照派生——SetSnapshot 随 ASnap.RetryNote
      换装；''=无。无独立时钟，快照即真相） }
    FRetryNote: string;
    { K88：倒计时衰减态——窗口长度（快照携带的设置时值）+ 应用时刻
      （UI 单调钟 NowSeconds）+ 上帧已绘秒（翻转沿检测；-1 = 待首帧）。
      FRetryRemainS = 当前展示秒（SetSnapshot 预卷 + Update 推进） }
    FRetryRemainMs0: Int64;
    FRetryAppliedSec: Double;
    FLastCountdownS: Integer;
    FRetryRemainS: Integer;
    FModalMermaidSource: string;    { 刀 37：mermaid affordance 单击命中的源码 }
    FModalNodeLabel: string;        { 刀 47：mermaid 节点单击命中的标签（'' = 无） }
    { 刀 44：鼠标 hover 状态（mkMoved 更新；渲染高亮消费）。
      FHoverX/Y = 视口坐标（-1 = 无 hover）；FHoverTarget = 命中目标。
      S45 纪律：按钮内移动不重渲——ApplyMouse(mkMoved) 只在目标/行变化
      时返回 True（loop 据此决定下帧重渲）。 }
    FHoverX: Integer;
    FHoverY: Integer;
    FHoverTarget: THoverTarget;
    FHoverBtnRow: Integer;      { 刀 45：上次渲染实际加亮的按钮视口行（-1 = 无）。
                                  纵向离开/滚动失效时剥旧行用——横向离开同行可
                                  原地剥，纵向离开必须记账才能剥干净 }
    FHoverLinkIdx: Integer;     { 刀 46：上次命中的链接 span 下标（-1 = 无）。
                                  跨链接移动（同行）重渲判定用 }
    FHoverNodeIdx: Integer;     { 刀 47：上次命中的 mermaid 节点下标（-1 = 无）。
                                  同行跨节点移动重渲判定用（与 FHoverLinkIdx
                                  同模式——渲染时按当前几何重推导，不依赖此值） }
    FLinkSpans: TTuiLinkOverlay; { 刀 46：上一帧 scan 的链接 span（loop 注入；
                                  事件时链接命中判定——滞后一帧自校正） }
    FNowSeconds: Double;            { 渲染时钟（子代理耗时/动画帧；AppLoop 注入） }
    FAnimEnabled: Boolean;          { 动画开关（UX §1.1 可关；关闭→静态降级） }
    { Wave 4 刀 16：全局键位表（默认=SessionViewDefaultKeybinds；launch 经 SetKeybinds
      注入 config；ApplyEvent 尾 + loop 快道经 TuiMapKeyBinds 查询） }
    FKeybinds: TSessionKeybinds;
    FImagePixels: Boolean;          { 刀 23：终端支持 kitty f=100 → 图片块像素直传 }
    { K102：状态行运行时态迁入 AState（/status reducer 真源；launch 经
      ApplyStatusLine 注入 config 初值） }
    FLastSeenRows: Int64;           { 上次渲染时已见行数（新内容指示） }
    FUnseenRows: Int64;             { follow 后新到达行数（smFixed 时显示 ▼ N new） }
    { Wave 4 刀 13：变更复核 overlay（diff 审批四键 + hunk 选择；
      差异经 IWorkspaceRead 桥接现取；恢复经 OnReviewRestore 钩子
      （桥侧落盘），失败行内消息驻留） }
    FReview: TReviewState;
    FReviewSessionAccept: Boolean; { 本会话记住免问（session-accept 置位） }
    { Wave 4 刀 13：resume transcript 预览（picker 选中驱动；id 缓存） }
    FSessionHome: string;          { loop 注入（''=无预览） }
    FWorkRoot: string;             { loop 注入（复核 diff 的仓发现起点） }
    FWorkspaceRead: IWorkspaceRead; { t15：复核差异只读桥（loop 注入桥实现；nil=fail-closed） }
    FOnReviewRestore: TReviewRestoreFn; { t15：复核恢复钩子（loop 注入桥实现；nil=fail-closed） }
    FPreviewId: string;
    FPreviewLines: TStringArray;
    { K103：外进程状态段 runner（单槽持久线程 + 决策核注入式；launch 注入
      Configure，loop 每 tick Pump 活性门 + ConsumeDisplay 变更才 Apply） }
    FStatusRunner: TSessionStatusRunner;
    { S19：composer 多行编辑（core IInputEditor：undo/redo/选区/Shift+Enter 换行）。
      FState.Composer.Input 保留为镜像（dispatch 只读 Text/发送后清空） }
    FEditor: IInputEditor;
    procedure SyncComposerFromEditor;
    { t17a 输入面（tui.session.input 纯分类/slash；editor 持有者仍本类） }
    procedure DispatchMsgToEditor(const AMsg: TTuiMsg;
      out AEffects: array of TTuiEffect; out AHandled: Boolean);
    { t17a 状态核（tui.session.state 守卫/钳制纯面；持有者仍本类） }
    procedure GuardRemember(const ASnap: TSessionSnapshot);
    function GuardStable(const ASnap: TSessionSnapshot): Boolean;
    { t16 O(1)稳定前缀判定（计数+首尾Id+会话Id；无内容全串比对） }
    function T16HistoryStable(const ASnap: TSessionSnapshot): Boolean;
    { t16 守卫落账（成功投影后更新世代/锚/尾长；引用零拷贝） }
    procedure T16Remember(const ASnap: TSessionSnapshot);
    function AnimFrame: QWord;
    function ViewRow0(AHeight: Integer): Int64;
    function BlockIndexAtRow0: Integer;
    function MouseToLogical(AX, AY: Integer; out APos: TPosition): Boolean;
    function SelectedText: string;
    { 刀 48：统一复制出口——空载荷/不合格（cmNone、cmOSC52 超 kOsc52MaxBytes）
      早退；测试钩子非空 → 捕获；否则 core TClipboard.Copy（cmOSC52 直写
      fd1 / cmExternal 管道工具）。五个复制路径（选区/模态拷贝/导出/mermaid
      源码/节点标签）全部收敛此处（单一 TClipboard 构造点）。 }
    procedure CopyToClipboard(const AText: string);
    { B3a：confirm 应答 effect 发射（关本地模态 + 填 efAnswerConfirm；
      AEffects 空 = 0 个 effect） }
    function EmitConfirmAnswer(AApproved: Boolean;
      out AEffects: array of TTuiEffect): Integer;
    { B69：拒绝理由提交（Enter：截断 cap + 去首尾空；空理由退化裸拒绝） }
    function SubmitConfirmDeny(
      out AEffects: array of TTuiEffect): Integer;
    { 刀 44：hover 命中测试（视口坐标；与 ModalActionAtRow 同源映射——
      ViewRowToLogicalPos → 块 → 本地行 → TuiMermaidAffordHit；刀 46：
      未中按钮再查链接 span（上一帧 FLinkSpans）→ htLink；刀 47：再查
      节点 span（MermaidNodeHits）→ htMermaidNode）。纯函数。
      ALinkIdx = 命中链接 span 下标；ANodeIdx = 命中节点下标（非命中 =
      -1；重渲判定用）。 }
    function HoverHitAt(AX, AY: Integer; out ALinkIdx, ANodeIdx: Integer): THoverTarget;
    { 刀 44：视口坐标 → 块 + 块内逻辑行 + 列（ModalActionAtRow/hover
      共用单源映射；逐点等价既有单击路径） }
    function LocateViewPos(AX, AY: Integer; out ABlock, ALocal,
      ACol: Integer): Boolean;
    { 刀 44：渲染后置高亮——hover 落在 affordance 按钮 → 按钮段
      BOLD+UNDERLINED（锚 grok paint_diagram_affordances）。 }
    procedure ApplyHoverHighlight(ABuf: TBuffer; const ALayout: TSessionLayout);
    { 刀 45：剥掉「上次实际加亮的按钮行」的修饰（FHoverBtnRow 渲染记账；
      纵向离开/滚动失效路径用——仍须验证该行还是 affordance 行，防覆写） }
    procedure StripHoverButton(ABuf: TBuffer; const ALayout: TSessionLayout);
    { 刀 47：mermaid 节点 hover 高亮后置——每帧全量重写视口内所有节点
      span（命中节点盒加粗 / 其余剥粗；剥/加对称自愈、无旧行记账，与
      刀 46 链接 scan 同哲学）。hovered 节点按当前几何每帧重推导。 }
    procedure ApplyNodeHoverHighlight(ABuf: TBuffer; const ALayout: TSessionLayout);
    procedure ApplyMouseDown(AX, AY: Integer; ANowMs: Int64);
    procedure ApplyMouseDrag(AX, AY: Integer);
    procedure ApplyMouseUp(ANowMs: Int64);
    { D3 全局圈：终态单源/环状态/overlay 绘制/命中/绝对跳根 }
    function RootReqState(ARootNode, ALastRoot: Integer): TSessionReqState;
    procedure UpdateNavRing(const ALayout: TSessionLayout);
    procedure PaintNavRing(ABuf: TBuffer; const ALayout: TSessionLayout);
    function CircleTickAt(AX, AY: Integer): Integer;
    function JumpToRootPos(APos: Integer;
      out AEffects: array of TTuiEffect): Integer;
    procedure RenderViewport(ABuf: TBuffer; const ALayout: TSessionLayout);
    procedure RenderSide(ABuf: TBuffer; const ALayout: TSessionLayout);
    procedure RenderSubagentRow(ABuf: TBuffer; AX, ARow, AWidth: Integer;
      const ASub: TSubagentInfo);
    procedure RenderHint(ABuf: TBuffer; const ALayout: TSessionLayout);
    procedure RenderStatusLine(ABuf: TBuffer; const ALayout: TSessionLayout);
    function WorkbenchActive(const ALayout: TSessionLayout): Boolean;
    procedure RenderWorkbenchFrame(ABuf: TBuffer; const ALayout: TSessionLayout);
    procedure RenderTabbar(ABuf: TBuffer; const ALayout: TSessionLayout);
    procedure RenderSubview(ABuf: TBuffer; const ALayout: TSessionLayout);
    procedure RenderTodoView(ABuf: TBuffer; const ALayout: TSessionLayout);
    procedure RenderPlanView(ABuf: TBuffer; const ALayout: TSessionLayout); { 刀 22 }
    procedure RenderSubagentsView(ABuf: TBuffer; const ALayout: TSessionLayout);
    procedure RenderComposer(ABuf: TBuffer; const ALayout: TSessionLayout);
    { S33 自动补全：候选重建/交互/渲染（纯函数筛；目录经桥注入） }
    procedure ComputeCompletion;
    function RefreshCompletion(out AEffects: array of TTuiEffect): Integer;
    procedure CloseCompletion;
    procedure CompletionSelNext;
    procedure CompletionSelPrev;
    { B4 todo 选中：相对移动（钳制不回绕）/ 绝对定位（越界钳制）/ 注入后钳制 }
    procedure TodoSelMove(ADelta: Integer);
    procedure TodoSelSet(AIdx: Integer);
    procedure ClampTodoSel;
    procedure ApplyCompletionSelected;
    procedure RenderCompletion(ABuf: TBuffer; const ALayout: TSessionLayout);
    procedure BuildSlashList(out AMatched: TSessionCommandMetaArray;
      out AGroups: TSessionSlashGroupArray; out ASelIdx: Integer);
    function SlashSelName: string;
    function SlashMatchCount: Integer;
    procedure RenderSlashMenu(ABuf: TBuffer; const ALayout: TSessionLayout);
    procedure RenderSlashOverlay(ABuf: TBuffer; const ALayout: TSessionLayout);
    function WriteSlashName(ABuf: TBuffer; ARow: Integer; ACol: Integer;
      const AName: string; const AHits: array of Integer): Integer;
    { S26 picker 小写列缓存重建（FRecentMetas 全量变更后调用；等长同步） }
    procedure RebuildPickerLowerCache;
  public
    constructor Create(const ATheme: TSessionTheme);
    destructor Destroy; override;

    { 注入历史快照（会话加载/续跑） }
    procedure SetSnapshot(const ASnap: TSessionSnapshot);

    { 刀 38：render_mermaid 设置落地（reducer 已改 State.RenderMermaid；
      这里触发 scrollback 模型重投影——off 去 affordance 行/auto·on 加回）。
      AValue = canonical 词（'auto'/'on'/'off'；非法回退 auto）。 }
    procedure ApplyRenderMermaid(const AValue: string);
    function RenderMermaidMode: TSessionRenderMermaid;

    { K102：瞬态反馈前插段写点提升 public——loop 的 efStatusNote 消费入口
      （/status 切换反馈），与刀 38 ApplyRenderMermaid 同构；复制（刀 50
      写 hint + 过期时刻，新替旧——同 grok show_toast）、迁移部分成功
      （K100）为既有调用方，三消费者共用同一 hint 槽。 }
    procedure SetCopyHint(const AHint: string);

    { 事件 → action → reducer；返回 effects 数 }
    function ApplyEvent(const AEv: TKeyEvent;
      out AEffects: array of TTuiEffect): Integer;
    { t17a 规范入口（强类型 Msg；零堆零拷 variant 载荷；会话内唯一真路） }
    function ApplyMsg(const AMsg: TTuiMsg;
      out AEffects: array of TTuiEffect): Integer;
    { 直接执行 action（无事件映射；测试/内部用） }
    function ApplyAction(AAction: TTuiAction; AArg: Int64; const AArgStr: string;
      out AEffects: array of TTuiEffect): Integer; deprecated 'use ApplyMsg with TTuiMsg'; { COMPAT(t17a): 旧弱类型载荷 deprecated，用 ApplyMsg+TTuiMsg；TODO(t18a): 迁移后移除 }

    { 按当前状态绘制到 ABuf（终端画面；内部同步布局/宽度） }
    procedure Render(ABuf: TBuffer);

    { 刀 20：滚动输入流推进（loop 每 tick 调；返回 offset 是否变化——
      变了需重渲）。ANowSec = 渲染时钟（秒）。 }
    function AdvanceScrollStream(ANowSec: Double): Boolean;
    { 刀 20：滚动流激活（loop 据此维持 16ms cadence + 持续重渲） }
    function ScrollStreamActive: Boolean;

    property State: TTuiState read FState;
    { 视口首行块折叠开关（滚动焦点 Enter 展开交互，S12） }
    function ToggleFoldAtRow0: Boolean;
    { S22 树级折叠/模态辅助（测试用） }
    function RootIdAtRow0: string;
    function FoldRoot(AId: string): Boolean;
    { S41 折叠持久化投影：当前 FoldTree 根 Id 集（拷贝；改返回值不影响 State） }
    function FoldTreeIds: TSessionRootIds;
    { S41 折叠恢复：替换语义（非合并）——按当前树过滤（陈旧 Id 剔除、
      去重）后整体落回 FoldTree；空输入 = 清空（/new 跨会话残留收口） }
    procedure RestoreFoldIds(const AIds: array of string);
    function ModalOpenRoot(AId: string): Boolean;   { 开模态；根存在才成功 }
    function ModalCopyPayload: string;
    function ModalExportPayload: string;
    { 刀 37：mermaid affordance 单击命中的源码（'' = 未命中/无 mermaid 内容） }
    function MermaidCopyPayload: string;
    { 刀 47：mermaid 节点单击命中的标签（'' = 未命中；测试/复制共用） }
    function NodeCopyPayload: string;
    procedure ModalCopy;                       { S22 拷贝载荷 → TClipboard }
    procedure ModalExport;                     { S22 导出 Markdown → TClipboard }
    procedure ModalCopyMermaid;                { 刀 37：mermaid 源码 → TClipboard }
    procedure ModalCopyNode;                   { 刀 47：节点标签 → TClipboard }
    { 刀 48：剪贴板设置注入（发布层 LaunchTui 消费 config `clipboard`）。
      csAuto → core TClipboard.Detect 探测（TERM/tmux/screen → cmOSC52，
      否则 wl-copy/xclip/xsel/pbcopy → cmExternal；探测失败 → cmNone）；
      csOsc52 / csExternal → 显式强制（探测不可靠环境手动钉死）；
      csOff → cmNone 静默。须在任何复制事件前调用（装配点即完成）。 }
    procedure ApplyClipboard(const ASetting: TClipboardSetting);
    { 刀 47：整图折叠切换（源 ∈ 折叠集 → 展开，否则折叠；写入
      FState.Mermaid.FoldKeys 并注入 model 重投影）。affordance 行标签区
      单击入口。 }
    procedure ToggleMermaidFold(const ASource: string);
    function ModalNodes: Integer;
    function ModalSel: Integer;
    function TodoSel: Integer;   { B4 todo 选中下标（测试/渲染读） }

    { 外部注入只读元信息（右栏数据源；dispatch 无关的展示数据） }
    procedure UpdateStatus(const AInfo: TTuiStatusInfo);
    procedure UpdateSide(const AExt: TTuiSideExt);
    procedure UpdateTodo(const ATodo: TTodoItemArray); { S27 待办投影注入 }
    procedure UpdatePlan(const APlan: string);          { 刀 22: plan 投影注入 }
    { K65/K66 流式渐进：turn 进行中的部分 assistant 思考/文本（双双 ''=清）。
      注入即重投影（model 尾块），不动滚动视图（用户上滚不被打断）；
      SetSnapshot 重投影统一携带，与快照到达时序解耦 }
    procedure UpdateStreamingTail(const AThink, AText: string);
    function StreamTailActive: Boolean;
    { t16 增量/全量路径计数探针（门测断言快路径；只读零分配） }
    property TickFastCount: Integer read FT16Fast;
    property TickFullCount: Integer read FT16Full;
    function ScrollbackBlockCount: Integer;
    { 刀 23：终端图像协议（loop 每帧同步；ipKitty → 图片块像素直传，
      其余 → 元数据文本降级） }
    procedure SetImageProtocol(const AProtocol: TImageProtocol);
    property Model: TSessionModel read FModel;

    { S33b：/optimize 结果回填（桥异步完成 → UI 线程注入；
      成功替换 composer 全文（IInputEditor Undo 可恢复），失败保留原文 + 提示） }
    procedure SetOptimizeResult(const AText: string; AOk: Boolean);

    { S13b 鼠标选择（AX/AY = 屏幕 0-based 坐标——core SGR 1-based 已转 0-based；
      内部按滚动区屏幕首行换算为视口坐标；ANowMs = 毫秒时钟，双击/三击判定；
      释放时 smWordSelect 模式自动复制 SelText 到 FClipboard）。
      刀 44：返回「画面可能已变 → 需要重渲」；mkMoved（hover）只在目标/行
      变化时返回 True（S45：高频运动事件不触发无谓重渲），其余恒 True。 }
    function ApplyMouse(AKind: TMouseEventKind; AButton: TMouseButton;
      AX, AY: Integer; ANowMs: Int64): Boolean;
    { 刀 44：hover 状态 getter（测试/诊断）}
    function HoverTarget: THoverTarget;
    function HoverViewRow: Integer;   { -1 = 无 }
    function HoverViewCol: Integer;   { -1 = 无 }
    { 刀 46：hover 位置 → buffer 绝对坐标（loop 传给 scan 画链接 hover 样式；
      -1/-1 = 无 hover）}
    function HoverBufferRow: Integer;
    function HoverBufferCol: Integer;
    { 刀 46：注入上一帧链接 span（loop 每次 scan 后调用；事件时链接命中用） }
    procedure SetLinkSpans(const ASpans: TTuiLinkOverlay);
    function ScrollbarTrack: TRect;   { S21 主区滚动条槽位（可滚时） }
    function ScrollTrackAt(AX, AY: Integer): Boolean;
    procedure ApplyScrollDrag(AX, AY: Integer);
    function SubtreeLastBlock(ARoot: Integer): Integer;
    function ModalRootNode: Integer;
    function ModalActCount: Integer;               { S39：动作数（失败子树 +1） }
    procedure ModalJumpToFail(out AEffects: array of TTuiEffect); { S39 定位 ✗ }
    procedure ModalSearchJump(out AEffects: array of TTuiEffect); { S43 搜索跳转（先关模态再跳） }
    procedure RebuildModalSearchHits;   { S43 按查询重建 FModalSearchHits }
    function ModalSearchCount: Integer; { S43 命中总数（测试/渲染） }
    function ModalSearchHits(out V: array of Integer): Integer; { S43 命中下标拷贝 }
    function ModalSearchSelIndex: Integer; { S43 选中索引 getter（测试） }
    procedure RebuildDiffCandidates;   { S44 重建对比候选根（ModalDiffSel 唯一真源） }
    procedure RebuildDiffTarget;       { S44 按候选选中重建 items+stats 并进结果区 }
    procedure ModalDiffJump(out AEffects: array of TTuiEffect); { S44 对比跳转（无差异/空 → no-op） }
    function ModalDiffCandidateCount: Integer; { S44 候选数（测试/渲染） }
    function ModalDiffCandidates(out V: array of Integer): Integer; { S44 候选下标拷贝 }
    function ModalDiffSelIndex: Integer; { S44 候选选中 getter（测试） }
    function ModalDiffItemCount: Integer; { S44 记录数（测试/渲染） }
    function ModalDiffStatsGetter: TSessionDiffStats; { S44 统计镜像（测试） }
    function ModalDiffResSelIndex: Integer; { S44 记录选中 getter（测试） }
    function NavigateRoot(ADelta: Integer; out AEffects: array of TTuiEffect): Integer; { S39 Alt+↑/↓ }
    procedure ModalActionAtRow(AX, AY: Integer);   { S22 单击用户根块入口 }
    procedure RenderModal(ABuf: TBuffer; const ALayout: TSessionLayout);
    { B3a confirm 模态：loop 经桥 PollConfirm 注入待决问询（开模态/换文本） }
    procedure SetConfirmPending(const ATool, AReason: string);
    function ConfirmOpen: Boolean;
    function ConfirmTool: string;
    function ConfirmReason: string;
    procedure RenderConfirmBox(ABuf: TBuffer; const ALayout: TSessionLayout);
    { S24 会话 picker：注入列表并打开（loop 经 efListSessions → 桥.ListRecent）。
      刀 62：ANow = 分组基准时刻（'' = 实现内现取 core time） }
    procedure SetRecentPicker(const AMetas: TSessionMetaArray;
      const ANow: string = '');
    procedure RenderRecentPicker(ABuf: TBuffer; const ALayout: TSessionLayout);
    procedure RebuildPickerFilter;  { S26 按 RecentFilter 重建 filtered 映射 }
    { Wave 4 刀 13：变更复核 overlay（/review 开；y/s/n/Esc + j/k/space；
      恢复经 OnReviewRestore 钩子（桥侧 reverse-patch 落盘），失败行内消息驻留） }
    procedure OpenReviewDiff;
    procedure CloseReview;
    function ReviewOpen: Boolean;
    function ReviewRowCount: Integer; { 测试：当前 overlay 行数 }
    function ReviewKeyEvent(AKey: TReviewKey;
      out AEffects: array of TTuiEffect): Integer;
    function ApplyReviewDecision(
      out AEffects: array of TTuiEffect): Integer;
    function SelectedRecentId: string;
    procedure RenderReviewOverlay(ABuf: TBuffer; const ALayout: TSessionLayout);
    { Wave 4 刀 13：transcript 预览（选中驱动加载 + id 缓存；测试直调） }
    procedure SetSessionHome(const AHome: string);
    procedure SetWorkRoot(const ARoot: string);
    { t15：复核只读桥注入（loop 装配桥实现；nil=复核 fail-closed 无仓能力） }
    procedure SetWorkspaceRead(const AReader: IWorkspaceRead);
    { Wave 4 刀 16：全局键位表注入（launch 装配；默认 SessionViewDefaultKeybinds） }
    procedure SetKeybinds(const ABinds: TSessionKeybinds);
    function Keybinds: TSessionKeybinds;
    procedure RefreshTranscriptPreview;
    function RecentPreviewRows: TStringArray;
    { 刀 62 内部：分组/滚动模型/两段式删除 }
    function PickerNowIso: string;
    function PickerDayNum(const ADatePart: string): Int64;
    function PickerGroupOf(const AUpdatedAt: string): Integer;
    procedure PickerDisplayModel(out ATotal, ASelRow: Integer);
    procedure PickerEnsureVisible;
    procedure HandlePickerDelete;
    { K84：picker 重命名子模态三段——进入（预填）/退出/提交 }
    procedure BeginPickerRename;
    procedure EndPickerRename;
    procedure SubmitPickerRename;
    { K93：picker 迁移子模态三段——进入（预填当前物理根）/退出/提交 }
    procedure BeginPickerMove;
    procedure EndPickerMove;
    procedure SubmitPickerMove;
    { picker 子模态参数化单源（rename/move 共用：守卫/映射/预填/提交前检） }
    procedure EnterPickerSubmodal(AMove: Boolean);
    procedure ExitPickerSubmodal(AMove: Boolean);
    function PreparePickerSubmit(AMove: Boolean; out ATarget: Integer;
      out ACur, ANew: string): Boolean;
    function PickerEditTextCommon: string;
    { S33 自动补全数据注入（loop 经桥；只读镜像） }
    procedure SetCompletionDirs(const ABase: string; const ADirs: TSessionCompleteDirArray);
    procedure SetCompletionSessions(const ASessions: TSessionMetaArray);
    function CompletionOpen: Boolean;
    { 当前补全候选（只读；测试/桥层检查面板内容） }
    function CompletionCandidates: TSessionCompletionArray;
    { 当前选区文本（空选区 = ''；测试/复制共用） }
    property SelectionText: string read SelectedText;
    property ClipboardMethod: TClipboardMethod read FClipboard write FClipboard;
    property ClipboardTmuxPassthrough: Boolean read FClipboardTmux;   { 刀 53 }
    { 刀 48：复制发射钩子（测试注入；nil = core TClipboard.Copy 真发射） }
    property CopySink: TCopySink read FCopySink write FCopySink;
    { 刀 62：picker 两段式删除回调（nil = 无删除能力，Ctrl+D 忽略） }
    property OnPickerDelete: TDeleteSessionFn read FOnPickerDelete write FOnPickerDelete;
    { t15：复核恢复钩子（nil = 无恢复能力，关闭性决策 fail-closed 行内提示） }
    property OnReviewRestore: TReviewRestoreFn read FOnReviewRestore write FOnReviewRestore;
    { K84：picker 重命名回调注入（nil = 无重命名能力，Ctrl+R 忽略） }
    property OnPickerRename: TPickerRenameFn read FOnPickerRename write FOnPickerRename;
    { K84：重命名子模态探针（门测直测面） }
    property PickerRenameMode: Boolean read FRenameMode;
    function PickerRenameText: string;
    { K93：picker 迁移回调注入（nil = 无迁移能力，Ctrl+O 忽略） }
    property OnPickerMove: TPickerMoveFn read FOnPickerMove write FOnPickerMove;
    { K93：迁移子模态探针（门测直测面） }
    property PickerMoveMode: Boolean read FMoveMode;
    function PickerMoveText: string;
    { 刀 62：picker 视口滚动顶（显示行序，含组头；门测断言滚动跟随） }
    property RecentScrollTop: Integer read FRecentScrollTop;
    { 刀 50：当前复制反馈 hint（'' = 无；渲染前插状态行，slmOff 除外） }
    property CopyHint: string read FCopyHint;
    { K83：当前重试瞬态提示（快照派生态；'' = 无） }
    property RetryNote: string read FRetryNote;
    { K88：倒计时衰减单点——按 UI 单调钟折算剩余秒；秒翻转/激活沿
      返回 True（loop 借此置重渲，同刀 50 AdvanceCopyHint 范式） }
    function UpdateRetryCountdown(ANowSec: Double): Boolean;
    function GetRetryCountdownActive: Boolean;
    { K88：倒计时活动窗（note 非空且剩余秒 >0）——loop cadence 武装判据 }
    property RetryCountdownActive: Boolean read GetRetryCountdownActive;
    { 刀 50：hint 过期翻转——恰到期清空并返回 True（loop 借此置重渲，
      同刀 20 AdvanceScrollStream 范式）；无 hint 或未到期返回 False }
    function AdvanceCopyHint(ANowSec: Double): Boolean;
    { 渲染时钟（秒；子代理耗时/动画；缺省 0） }
    property NowSeconds: Double read FNowSeconds write FNowSeconds;
    { 动画开关（UX §1.1；关闭退化为静态） }
    property AnimationsEnabled: Boolean read FAnimEnabled write FAnimEnabled;
    { 刀 40：状态行设置（config `status_line`/`status_line_items` 注入；渲染消费）
      K108：+ padding 0..16 钳制 }
    procedure ApplyStatusLine(const AMode: TStatusLineMode;
      const AItems: TStatusLineItemArray; APadding: Integer = 0);
    function StatusLineMode: TStatusLineMode;
    { K83：状态行文本组装单源（渲染消费 + 门测直测面；含 RetryNote/
      CopyHint 前插段与 slmOff 留白契约） }
    function StatusLinePreview: string;
    function StatusLineItems: TStatusLineItemArray;
    { K103：command 段 runner 接线（launch 注入 + loop 泵 + 渲染单点） }
    procedure ConfigureStatusCommand(const ACmd, ARoot: string; AIntervalSec: Integer);
    procedure UpdateViewport(ACols, ARows: Integer);
    procedure ApplyStatusCommandOutput(const AText: string);
    function PumpStatusCommand(ANowSec: Double): Boolean;
    procedure RequestStatusRefresh;
    property StatusRunner: TSessionStatusRunner read FStatusRunner;
    { S19 调试/测试：editor 内容镜像 }
    function EditorContent: string;
    { 终端粘贴（core bracketed paste 整包 evPaste）：文本进 composer 编辑器 }
    procedure PasteToComposer(const AText: string);
    { 刀 58：系统剪贴板位图直粘（Ctrl+V）——读图 → 落临时文件 →
      插入 [Image #N: path] 占位符；无图/非图静默 }
    procedure TryPasteClipboardImage;
    { 刀 21/46：链接扫描封装——tui.link 扫描由 session 封装，loop 仅经
      session 快照面访问，避免 loop 直链扫描域（分层收敛） }
    function ScanLinks(var ABuf: TBuffer; const ATheme: TSessionTheme;
      const ARoot, AHome: string; out AOverlay: TTuiLinkOverlay): Integer;
  end;

implementation

uses
  nextpas.core.text.conv,
  nextpas.core.text.utf8,
  nextpas.core.text.width,
  nextpas.core.exception,
  nextpas.core.fs,
  code888.protocol,
  code888.tui.session.clipboard,
  code888.tui.session.picker,
  code888.tui.session.mermaid,
  code888.tui.session.state,
  code888.tui.session.input,
  code888.tui.syntax;

const
  { B69：拒绝理由输入 cap（字节；CJK 按 3 字节/字折算约 66 字） }
  kConfirmFeedbackMax = 200;

{ K88：倒计时窗口衰减纯函数单源见 code888.tui.session.state
  （SessionRetryDecayS）；本单元薄转发保门测面。 }
function RetryDecayS(ARemainMs0: Int64; const AAppliedSec, ANowSec: Double): Integer;
begin
  Result := SessionRetryDecayS(ARemainMs0, AAppliedSec, ANowSec);
end;

{ 浮层几何/截断单源见 code888.tui.session.view（渲染 facet 剥离）。 }

constructor TuiSession.Create(const ATheme: TSessionTheme);
begin
  inherited Create;
  FTheme := ATheme;
  FModel := TSessionModel.Create;
  FRenderer := TSessionRenderer.Create;
  FState := TuiStateInit;
  FDeleteArmSel := -1;
  FRecentScrollTop := 0;
  FEditor := TInputEditor.NewWithMaxLines(6)
    .WithTextStyle(StyleFgBg(FTheme.Text, FTheme.Surface))
    .WithPlaceholder('输入消息，Enter 发送 · Shift+Enter 换行')
    .WithPlaceholderStyle(StyleFgBg(FTheme.Dim, FTheme.Surface))
    as IInputEditor;
  { K84：重命名单行编辑器（预填经 ReplaceContent；Enter/Esc 由模式键路
    拦截，不进编辑器） }
  FRenameMode := False;
  FRenameTarget := -1;
  FRenameFailHint := False;
  { K93：move 子模态初值（编辑器与 rename 共用实例，模态互斥） }
  FMoveMode := False;
  FMoveTarget := -1;
  FMoveFailHint := False;
  FRenameEditor := TInputEditor.NewWithMaxLines(1)
    .WithTextStyle(StyleFgBg(FTheme.Text, FTheme.Surface))
    as IInputEditor;
  FClipboard := cmNone;
  FAnimEnabled := True;
  FKeybinds := SessionViewDefaultKeybinds;
  FImagePixels := False;
  FHoverX := -1;
  FHoverY := -1;
  FHoverTarget := htNone;
  FHoverBtnRow := -1;
  FHoverLinkIdx := -1;
  FHoverNodeIdx := -1;
  FScrollCtrl := TSessionScrollCtrl.Create;
  FChromeRows := 0;
  FAnchorSlack := 0;
  FSlackGen := -1;
  { t16 守卫初值（无基线；首个投影必全量） }
  FT16Gen := -1;
  FT16MsgCount := -1;
  FT16SnapId := '';
  FT16FirstId := '';
  FT16LastId := '';
  FT16ThinkLen := -1;
  FT16TextLen := -1;
  FT16Fast := 0;
  FT16Full := 0;
  FNavVisible := False;
  FNavWasVisible := False;
  FNavCurrent := -1;
  FHoverNav := -1;
end;

destructor TuiSession.Destroy;
begin
  FStatusRunner.Free;
  FScrollCtrl.Free;
  FRenderer.Free;
  FModel.Free;
  inherited Destroy;
end;

{ t17a 状态核委托（实现见 code888.tui.session.state；字段桥保持零堆）。
  旧 T16* 仍落同字段，对外计数语义不变。 }
procedure TuiSession.GuardRemember(const ASnap: TSessionSnapshot);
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
  FT16MsgCount := LCount;
  FT16SnapId := ASnap.Id;
  FT16FirstId := LFirst;
  FT16LastId := LLast;
  FT16ThinkLen := System.Length(FStreamingThink);
  FT16TextLen := System.Length(FStreamingText);
  FT16Gen := FModel.Generation;
end;

function TuiSession.GuardStable(const ASnap: TSessionSnapshot): Boolean;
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
  Result := SessionSnapHistoryStable(SessionSnapGuardFromFields(
    FT16MsgCount, FT16SnapId, FT16FirstId, FT16LastId,
    FT16ThinkLen, FT16TextLen, FT16Gen),
    FHasSnap, LCount, ASnap.Id, LFirst, LLast,
    System.Length(FStreamingThink), System.Length(FStreamingText));
end;

{ t16 O(1)稳定前缀判定（计数+首尾Id+会话Id；短Id比对，无内容全串比对） }
function TuiSession.T16HistoryStable(const ASnap: TSessionSnapshot): Boolean;
begin
  Result := GuardStable(ASnap);
end;

{ t16 守卫落账（成功投影后更新世代/锚/尾长；串赋值仅引用零拷贝） }
procedure TuiSession.T16Remember(const ASnap: TSessionSnapshot);
begin
  GuardRemember(ASnap);
end;

procedure TuiSession.SetSnapshot(const ASnap: TSessionSnapshot);
var
  LCount: Integer;
  LFirst, LLast: string;
  LThinkLen, LTextLen: Integer;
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
  LThinkLen := System.Length(FStreamingThink);
  LTextLen := System.Length(FStreamingText);
  { t16 快跳：同史+同尾+同世代 → 零重投影（免全串比对/全量重排/树重建/视图复位） }
  if FHasSnap and (LCount = FT16MsgCount) and (ASnap.Id = FT16SnapId) and
    (LFirst = FT16FirstId) and (LLast = FT16LastId) and
    (LThinkLen = FT16ThinkLen) and (LTextLen = FT16TextLen) and
    (FModel.Generation = FT16Gen) then
  begin
    FLastSnap := ASnap;
    FRetryNote := ASnap.RetryNote;
    FRetryRemainMs0 := ASnap.RetryRemainMs;
    FRetryAppliedSec := FNowSeconds;
    FRetryRemainS := RetryDecayS(FRetryRemainMs0, FRetryAppliedSec, FNowSeconds);
    FLastCountdownS := -1;
    if ASnap.RetryNote = '' then
      FRetryRemainMs0 := 0;
    Inc(FT16Fast);
    Exit;
  end;
  FLastSnap := ASnap;
  FHasSnap := True;
  { K83：重试瞬态提示投影（快照派生态——新快照无 note 即消失） }
  FRetryNote := ASnap.RetryNote;
  { K88：窗口长度 + 应用时刻入账；展示秒预卷；待首帧哨兵复位（激活沿必翻转） }
  FRetryRemainMs0 := ASnap.RetryRemainMs;
  FRetryAppliedSec := FNowSeconds;
  FRetryRemainS := RetryDecayS(FRetryRemainMs0, FRetryAppliedSec, FNowSeconds);
  FLastCountdownS := -1;
  if ASnap.RetryNote = '' then
    FRetryRemainMs0 := 0;
  { K65/K66：任何重投影统一携带在飞流式尾（turn 中 tool 事件等快照不丢尾块） }
  FModel.SetStreamTail(FStreamingThink, FStreamingText);
  FModel.ProjectSnapshot(ASnap);
  FTree := SessionViewBuildTree(ASnap);
  SessionViewSetFollow(FState.View);
  FState.View.Offset := 0;
  { S46：树重建 → 请求窗几何作废（跟随余量清零；t04 世代内聚——
    快照重排增模型世代，滞留帧世代守卫自动过期，下帧 Render 刷新） }
  FAnchorSlack := 0;
  T16Remember(ASnap);
  Inc(FT16Full);
end;

{ K65/K66 流式渐进：注入即重投影（model 尾块），不动滚动视图——
  用户 turn 进行中上滚查看历史不被逐字上屏打断；双通道同长即稳态跳过
  t16 tick 增量：O(1)长判变（等长直接返回，无全串比对；流式只增不改，
  同长改写由下次变长或快照带回）+ stable-prefix（史稳）+ 世代守卫；
  快路径经投影内部分支走末块增量（免历史全量重排/树重建/视图复位），
  单测钉增量/全量一致 }
procedure TuiSession.UpdateStreamingTail(const AThink, AText: string);
var
  LOldThinkLen, LOldTextLen, LNewThinkLen, LNewTextLen: Integer;
  LFast: Boolean;
begin
  LOldThinkLen := System.Length(FStreamingThink);
  LOldTextLen := System.Length(FStreamingText);
  LNewThinkLen := System.Length(AThink);
  LNewTextLen := System.Length(AText);
  { tick 稳态同长即无增量：直接返回，禁全串比对（大流式每帧 O(total) 比较） }
  if (LNewThinkLen = LOldThinkLen) and (LNewTextLen = LOldTextLen) then
    Exit;
  if not FHasSnap then
  begin
    FStreamingThink := AThink;
    FStreamingText := AText;
    Exit;
  end;
  { 史稳 + 世代同 → 快路径（末块增量）；否则全量回退。
    须在覆盖 FStreaming 之前判定：守卫存旧尾长，新尾长已变时再判恒假，
    快路径永不可达；旧尾长下史稳才真表史稳（尾变预期内，不判尾）。 }
  LFast := (FModel.Generation = FT16Gen) and T16HistoryStable(FLastSnap);
  FStreamingThink := AThink;
  FStreamingText := AText;
  FModel.SetStreamTail(AThink, AText);
  FModel.ProjectSnapshot(FLastSnap);
  T16Remember(FLastSnap);
  if LFast then
    Inc(FT16Fast)
  else
    Inc(FT16Full);
end;

function TuiSession.StreamTailActive: Boolean;
begin
  Result := (FStreamingText <> '') or (FStreamingThink <> '');
end;

function TuiSession.ScrollbackBlockCount: Integer;
begin
  Result := FModel.BlockCount;
end;

procedure TuiSession.ApplyRenderMermaid(const AValue: string);
begin
  FModel.SetRenderMermaid(SessionViewParseMermaid(AValue));
end;

function TuiSession.RenderMermaidMode: TSessionRenderMermaid;
begin
  Result := FState.Mermaid.Render;
end;

function TuiSession.AdvanceScrollStream(ANowSec: Double): Boolean;
begin
  Result := TuiAdvanceScroll(FState, ANowSec);
end;

function TuiSession.ScrollStreamActive: Boolean;
begin
  Result := FState.View.ScrollStream.Active;
end;

function TuiSession.ViewRow0(AHeight: Integer): Int64;
var
  LMax: Int64;
begin
  { S46：跟随/钉底按视图行锚定 = 逻辑行 + 展开 span 边框行（滞留帧计数；
    折叠摘要洞沿既有近似）− 收敛余量（2E 高估的回扣；RenderViewport 逐帧
    收敛，见跟随锚点）。无 span 时 FChromeRows = 0，恒等旧式。 }
  LMax := FModel.TotalRows + FChromeRows - FAnchorSlack - AHeight;
  if LMax < 0 then
    LMax := 0;
  if SessionViewIsFollow(FState.View) then
    Result := LMax
  else
  begin
    Result := FState.View.Offset;
    if Result > LMax then
      Result := LMax;      { 滚过头 → 钉末尾（等价 follow） }
  end;
end;

{ 视口首行所在块索引（滚动焦点 Enter 展开/收起用；-1 = 无） }
function TuiSession.BlockIndexAtRow0: Integer;
begin
  Result := FModel.RowBlockIndex(ViewRow0(FViewH));
end;

{ 视口坐标 → 全局逻辑位置（AX/AY 为滚动区视口内 0-based）。
  刀 49：返回 Boolean——TPosition 字段为 Word，旧 -1 哨兵回绕 65535 使
  调用方 `LP.Y < 0` 恒假（死检查）；下游行界守卫虽 containment，但
  不变量先行（编译 range-check 警告随之消失）。与 LocateViewPos 同风格。 }
function TuiSession.MouseToLogical(AX, AY: Integer; out APos: TPosition): Boolean;
var
  LRow, LCol: Integer;
  LAdj, LChrome: Integer;
begin
  Result := False;
  if (AY < 0) or (AY >= FViewH) then
    Exit;
  { S46：边框行不起选；其余扣减边框行数（无滞留走旧路径）。 }
  if FRenderer.MapViewRow(AY, FModel.Generation, ViewRow0(FViewH),
    LAdj, LChrome) then
    if LChrome >= 0 then
      Exit
    else
      AY := LAdj;
  if not FModel.ViewRowToLogicalPos(ViewRow0(FViewH), AY, AX, LRow, LCol) then
    Exit;
  APos := SessionViewSelPos(LCol, LRow);
  Result := True;
end;

{ 当前选区复制文本（逻辑行范围逐行取；行间 #10；空选区 ''） }
function TuiSession.SelectedText: string;
var
  LSel: TSessionSelection;
  LLines: array of string;
  LCount, I, LFrom, LTo: Integer;
begin
  Result := '';
  if not FSelection.Active then
    Exit;
  LSel := SessionViewSelNormalize(FSelection);
  LFrom := LSel.Anchor.Y;
  LTo := LSel.Head.Y;
  if (LFrom < 0) or (LTo >= FModel.LogicalLineCount) then
    Exit;
  LCount := LTo - LFrom + 1;
  SetLength(LLines, LCount);
  for I := 0 to LCount - 1 do
    LLines[I] := FModel.LogicalLineText(LFrom + I);
  Result := SessionViewSelText(LLines, FSelection);
end;

{ 按下：连击判定（<500ms 同位）→ 双击选词 / 三击选行 / 单击起选 }
procedure TuiSession.ApplyMouseDown(AX, AY: Integer; ANowMs: Int64);
var
  LP: TPosition;
  LStart, LLen: Integer;
  LAdj, LChrome: Integer;
begin
  { S46：边框行按下 = 根头语义（开模态/折叠切换），不起选 }
  if FRenderer.MapViewRow(AY, FModel.Generation, ViewRow0(FViewH),
    LAdj, LChrome) and (LChrome >= 0) then
  begin
    ModalActionAtRow(AX, AY);
    Exit;
  end;
  if not MouseToLogical(AX, AY, LP) then
    Exit;
  if (ANowMs - FLastClickMs < 500) and (LP.X = FLastDownPos.X) and
    (LP.Y = FLastDownPos.Y) then
    Inc(FClickCount)
  else
    FClickCount := 1;
  FLastDownPos := LP;
  FLastDownViewY := AY;
  case FClickCount of
    2:
      begin
        SessionViewSelWord(FModel.LogicalLineText(LP.Y), LP.X, LStart, LLen);
        if LLen > 0 then
        begin
          SessionViewSelBegin(FSelection, SessionViewSelPos(LStart, LP.Y));
          SessionViewSelExtend(FSelection, SessionViewSelPos(LStart + LLen - 1, LP.Y));
          FSelActive := True;
        end;
      end;
    3:
      begin
        SessionViewSelLine(FModel.LogicalLineText(LP.Y), LStart, LLen);
        SessionViewSelBegin(FSelection, SessionViewSelPos(0, LP.Y));
        SessionViewSelExtend(FSelection,
          SessionViewSelPos(System.Length(FModel.LogicalLineText(LP.Y)) - 1, LP.Y));
        FSelActive := True;
      end;
    else
      SessionViewSelBegin(FSelection, LP);
      FSelActive := True;
  end;
end;

{ 拖动扩展（无按下会话则忽略） }
procedure TuiSession.ApplyMouseDrag(AX, AY: Integer);
var
  LP: TPosition;
begin
  if not FSelActive then
    Exit;
  if not MouseToLogical(AX, AY, LP) then
    Exit;
  SessionViewSelExtend(FSelection, LP);
end;

{ 释放：记录单击时间戳（连击窗口）；smWordSelect 语义下自动复制 }
procedure TuiSession.ApplyMouseUp(ANowMs: Int64);
begin
  FSelActive := False;
  FLastClickMs := ANowMs;
  { 单击未拖动（Anchor=Head）→ 清空选区（终端惯例：单击仅定位）；
    S22 对话入口：单击用户根块 → 折叠摘要行展开 / 其余打开模态 }
  if (FClickCount = 1) and (FSelection.Active) and
    (FSelection.Anchor.X = FSelection.Head.X) and
    (FSelection.Anchor.Y = FSelection.Head.Y) then
  begin
    SessionViewSelClear(FSelection);
    ModalActionAtRow(FLastDownPos.X, FLastDownViewY);
  end;
  if FSelection.Active then
    CopyToClipboard(SelectedText);
end;

function TuiSession.ApplyMouse(AKind: TMouseEventKind; AButton: TMouseButton;
  AX, AY: Integer; ANowMs: Int64): Boolean;
var
  Fx: array[0..3] of TTuiEffect;
  LRegion: TSessionScrollRegion;
  LTarget: THoverTarget;
  LLinkIdx: Integer;
  LNodeIdx: Integer;
  LNavTick: Integer;
begin
  { S45 基调：外部输入默认「画面可能已变」→ 返回重渲；mkMoved 例外收紧。 }
  Result := True;
  { 刀 45：终端鼠标坐标 = 屏幕绝对（core SGR 1-based → 0-based；滚动区
    可能不从屏幕行 0 开始——tall TopPad=1）。鼠标管线（选区/拖选/连击/
    hover/模态单击/滚动条）统一「视口相对 Y」（0 = 滚动区首行）——入口
    一次性换算，下游零改动。normal 模式 TopPad=0 两者相等（行为不变）。
    锚 grok app/mouse.rs：事件保持屏幕坐标、命中处按区域 rect 换算
    （mouse.row - area.y）；code888 单鼠标区域 → 入口单点换算等价更集中。 }
  AY := AY - FViewTop;
  { 刀 44：mkMoved（纯运动，mbNone）——hover 状态机。
    命中目标/行变化才返回 True（按钮内移动/空白区移动零重绘，防
    1003 全运动跟踪的事件风暴）。与 ModalActionAtRow 同源命中测试。
    刀 46：htLink 增第三条件——同行跨链接移动（目标同、行同、span 变）
    必须重渲（scan 按 hover 坐标画样式，不重渲则旧链接 bold 滞留）。
    刀 47：htMermaidNode 增第四条件——同行跨节点移动（目标同、行同、
    节点变）必须重渲（同 htLink 理由）。 }
  if AKind = mkMoved then
  begin
    LTarget := HoverHitAt(AX, AY, LLinkIdx, LNodeIdx);
    LNavTick := CircleTickAt(AX, AY);
    Result := (LTarget <> FHoverTarget) or
      ((LTarget <> htNone) and (AY <> FHoverY)) or
      ((LTarget = htLink) and (LLinkIdx <> FHoverLinkIdx)) or
      ((LTarget = htMermaidNode) and (LNodeIdx <> FHoverNodeIdx)) or
      (LNavTick <> FHoverNav);
    FHoverTarget := LTarget;
    FHoverLinkIdx := LLinkIdx;
    FHoverNodeIdx := LNodeIdx;
    FHoverX := AX;
    FHoverY := AY;
    FHoverNav := LNavTick;
    Exit;
  end;
  { S21 滚轮：仅滚动条活动（可滚）时生效——内容不足一屏保持 follow；
    follow 先物化 Offset；回底仍走 Ctrl+L }
  if (AKind in [mkScrollUp, mkScrollDown]) and FScrollbarActive then
  begin
    if SessionViewIsFollow(FState.View) then
      FState.View.Offset := FModel.TotalRows - FViewH;
    if AKind = mkScrollUp then
      ApplyMsg(TuiMsgScrollBy(-kScrollWheelLines), Fx)
    else
      ApplyMsg(TuiMsgScrollBy(kScrollWheelLines), Fx);
    Exit;
  end;
  if AButton <> mbLeft then
    Exit;
  case AKind of
    mkDown:
      begin
        { D3：环 tick 单击直达（滚动条/选区/模态之前；单击跳，拖拽仍归
          选区/滑块——down 只跳不置选，drag 无 FSelActive 自然忽略） }
        LNavTick := CircleTickAt(AX, AY);
        if LNavTick >= 0 then
        begin
          JumpToRootPos(FNavTicks[LNavTick].FirstPos, Fx);
          Exit;
        end;
        { S21 优先级（§3）：滚动条槽位命中 → 滚动语义；消息区 → 选区语义。
          拖拽手柄开始会话（拖定即滚动，随 OffsetFromDragY 映射） }
        if ScrollTrackAt(AX, AY) then
        begin
          LRegion := Default(TSessionScrollRegion);
          LRegion.Total := FModel.TotalRows;
          LRegion.Visible := FViewH;
          LRegion.Offset := ViewRow0(FViewH);
          FScrollDragHit := FScrollCtrl.Hit(LRegion, ScrollbarTrack, AY);
          if FScrollDragHit = shThumb then
            FScrollDrag := True
          else if FScrollDragHit = shAbove then
            ApplyMsg(TuiMsgScrollBy(-FViewH), Fx)
          else if FScrollDragHit = shBelow then
            ApplyMsg(TuiMsgScrollBy(FViewH), Fx);
          Exit;
        end;
        ApplyMouseDown(AX, AY, ANowMs);
      end;
    mkDrag:
      begin
        if FScrollDrag then
        begin
          ApplyScrollDrag(AX, AY);
          Exit;
        end;
        ApplyMouseDrag(AX, AY);
      end;
    mkUp:
      begin
        FScrollDrag := False;
        if FScrollDragHit <> shNone then
          Exit;
        ApplyMouseUp(ANowMs);
      end;
    mkMoved, mkScrollUp, mkScrollDown: ;
      { 移动由 hover 路径处理；滚轮在上方 scrollbar/active 分流已处理 }
  end;
end;

{ 刀 44：hover 命中测试（视口坐标 → 块内 affordance；与 ModalActionAtRow
  同源映射）。刀 46：未中按钮再查链接 span（上一帧 FLinkSpans，buffer
  绝对行 = 视口行 + FViewTop）→ htLink。刀 47：再查节点 span
  （MermaidNodeHits，块内行 = 本地行）→ htMermaidNode（链接优先——
  URL 标签内 hover 走链接语义）。纯函数；事件时与渲染时共用同一判定
  （滚动后鼠标位置不再命中 → 高亮自然消失）。ALinkIdx = 命中链接 span
  下标；ANodeIdx = 命中节点下标（非命中 = -1；ApplyMouse 重渲判定用）。 }
function TuiSession.HoverHitAt(AX, AY: Integer; out ALinkIdx,
  ANodeIdx: Integer): THoverTarget;
var
  LBlock, LLocal, LCol: Integer;
  LBlk: TSessionBlock;
  LRow: Integer;
  LI: Integer;
begin
  ALinkIdx := -1;
  ANodeIdx := -1;
  Result := htNone;
  { 滚动区外（工作台/composer）无 hover 语义（与选区/按钮一致） }
  if not LocateViewPos(AX, AY, LBlock, LLocal, LCol) then
    Exit;
  LBlk := FModel.BlockAt(LBlock);
  if TuiMermaidAffordHit(LBlk, LLocal, LCol) >= 0 then
    Exit(htMermaidButton);
  LRow := AY + FViewTop;
  for LI := 0 to System.Length(FLinkSpans) - 1 do
    if (FLinkSpans[LI].Y = LRow) and
      (AX >= Integer(FLinkSpans[LI].ColStart)) and
      (AX < Integer(FLinkSpans[LI].ColEnd)) then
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

{ 刀 44：渲染后置高亮——hover 落在 affordance 按钮区间 → 按钮段
  BOLD+UNDERLINED（锚 grok paint_diagram_affordances button_hover：
  fg text_primary + BOLD|UNDERLINED vs idle gray）。
  幂等设计：每次渲染都重写按钮段——hover 命中 = 加修饰；未命中 = 剥
  修饰。renderer 行缓存以「文本」为键（刀 39 起），样式变化不失效缓存，
  若只在命中时写，离开按钮后旧 bold 会滞留（Render 判定行未变不重画）；
  剥/加对称后任意状态自愈，diff 按 cell 比对只在真实变化时出补丁。
  只允许作用在 affordance 行（列无关先行判定）——防把按钮文本覆写到
  任意行。
  刀 45 深化：hover 离开按钮行（纵向移出/滚动失效/按钮间跳移）→ 先经
  StripHoverButton 剥「上次实际加亮的按钮行」（FHoverBtnRow 渲染记账——
  横向离开同行可原地剥，纵向离开旧行必须记账才能剥干净；tall 门测 ②
  首轮断言红暴露）。 }
procedure TuiSession.ApplyHoverHighlight(ABuf: TBuffer;
  const ALayout: TSessionLayout);
var
  LBlock, LLocal, LCol: Integer;
  LRow, LBX, LBtnW, LRight: Integer;
  LStyle: TStyle;
  LCell: PCell;
  LTarget: THoverTarget;
  LBlk: TSessionBlock;
begin
  { 从未有过鼠标事件 → 无高亮可维护（base 样式已在 Render 画好） }
  if (FHoverX < 0) or (FHoverY < 0) then
    Exit;
  { 当前位置无法定位（滚动后不再命中/滚动区外）→ 剥旧加亮行 }
  if (FHoverY < 0) or (FHoverY >= ALayout.Scrollback.Height) or
    (not LocateViewPos(FHoverX, FHoverY, LBlock, LLocal, LCol)) then
  begin
    StripHoverButton(ABuf, ALayout);
    Exit;
  end;
  LBlk := FModel.BlockAt(LBlock);
  if not TuiIsMermaidAffordRow(LBlk, LLocal) then
  begin
    { 当前位置不是 affordance 行（纵向离开/普通行）→ 剥旧加亮行 }
    StripHoverButton(ABuf, ALayout);
    Exit;
  end;
  if TuiMermaidAffordHit(LBlk, LLocal, LCol) >= 0 then
    LTarget := htMermaidButton
  else
    LTarget := htNone;
  { 旧加亮行 ≠ 当前行（按钮间跳移/纵向移回其他 affordance 行）→ 先剥旧 }
  if (FHoverBtnRow >= 0) and (FHoverBtnRow <> FHoverY) then
    StripHoverButton(ABuf, ALayout);
  LRow := FHoverY + ALayout.Scrollback.Y;
  LBX := ALayout.Scrollback.X + kMermaidButtonCol;
  LBtnW := System.Length(kMermaidButtonText);   { ASCII：字节数 = 显示宽 }
  LRight := ALayout.Scrollback.X + ALayout.Scrollback.Width;
  if LRight - LBX < 1 then
  begin
    FHoverBtnRow := -1;
    Exit;
  end;
  if LBX + LBtnW > LRight then
    LBtnW := LRight - LBX;   { 视口截断：只高亮可见前缀（不溢写右栏） }
  LCell := ABuf.CellAt(LBX, LRow);
  if LCell = nil then
  begin
    FHoverBtnRow := -1;
    Exit;
  end;
  LStyle := Default(TStyle);
  LStyle.Fg := LCell^.Fg;
  LStyle.Bg := LCell^.Bg;
  LStyle.Ul := LCell^.Ul;
  { CellApplyStyle 是合并语义：Modifier + AddMod - SubMod。剥修饰必须走
    SubMod（AddMod=[] 会保留旧位）——剥/加对称才能自愈滞留高亮。 }
  if LTarget = htMermaidButton then
  begin
    LStyle.AddMod := [mbBold, mbUnderlined];
    LStyle.SubMod := [];
  end
  else
  begin
    LStyle.AddMod := [];
    LStyle.SubMod := [mbBold, mbUnderlined];
  end;
  ABuf.SetStringN(LBX, LRow, kMermaidButtonText, LBtnW, LStyle);
  if LTarget = htMermaidButton then
    FHoverBtnRow := FHoverY
  else
    FHoverBtnRow := -1;
end;

{ 刀 45：剥掉「上次实际加亮的按钮行」的 BOLD+UNDERLINED（FHoverBtnRow
  记账）。行可能已滚动/内容变化：仅当该视口行仍定位到 affordance 行才剥
  （防把按钮文本覆写到任意行——内容已变的行由文本键行缓存失效自然重绘，
  无需剥）。剥后清记账（-1）。 }
procedure TuiSession.StripHoverButton(ABuf: TBuffer;
  const ALayout: TSessionLayout);
var
  LBlock, LLocal, LCol: Integer;
  LRow, LBX, LBtnW, LRight: Integer;
  LStyle: TStyle;
  LCell: PCell;
  LBlk: TSessionBlock;
begin
  if FHoverBtnRow < 0 then
    Exit;
  if FHoverBtnRow >= ALayout.Scrollback.Height then
  begin
    FHoverBtnRow := -1;
    Exit;
  end;
  if not LocateViewPos(0, FHoverBtnRow, LBlock, LLocal, LCol) then
  begin
    FHoverBtnRow := -1;
    Exit;
  end;
  LBlk := FModel.BlockAt(LBlock);
  if not TuiIsMermaidAffordRow(LBlk, LLocal) then
  begin
    FHoverBtnRow := -1;   { 行不再是 affordance 行 → 放弃（重绘自愈） }
    Exit;
  end;
  LRow := FHoverBtnRow + ALayout.Scrollback.Y;
  LBX := ALayout.Scrollback.X + kMermaidButtonCol;
  LBtnW := System.Length(kMermaidButtonText);
  LRight := ALayout.Scrollback.X + ALayout.Scrollback.Width;
  if (LRight - LBX < 1) or (LBX + LBtnW > LRight) then
    LBtnW := LRight - LBX;
  if LBtnW < 1 then
  begin
    FHoverBtnRow := -1;
    Exit;
  end;
  LCell := ABuf.CellAt(LBX, LRow);
  if LCell = nil then
  begin
    FHoverBtnRow := -1;
    Exit;
  end;
  LStyle := Default(TStyle);
  LStyle.Fg := LCell^.Fg;
  LStyle.Bg := LCell^.Bg;
  LStyle.Ul := LCell^.Ul;
  LStyle.AddMod := [];
  LStyle.SubMod := [mbBold, mbUnderlined];
  ABuf.SetStringN(LBX, LRow, kMermaidButtonText, LBtnW, LStyle);
  FHoverBtnRow := -1;
end;

{ 刀 47：mermaid 节点 hover 高亮——每帧全量重写视口内所有节点 span：
  当前 hover 位置命中的节点盒 → 加粗、其余 → 剥粗。剥/加对称 + 全量
  重写 = 自愈无滞留、无旧行记账（与刀 46 链接 scan 同哲学——比刀 44
  按钮的 FHoverBtnRow 记账更省：节点多行，记账会复杂化）。
  hovered 节点按「当前几何」每帧重推导（hover 视口位置所在 span 的
  NodeIdx）——内容滚动/变化后下一帧自动纠正，不依赖事件时记忆。
  只改样式不改文本；节点 span 行 = 块内行（art 1:1 投影，blhNoWrap 不
  折行）；只动 mbBold（节点 hover 语言 = 加粗，与链接 hover 一致）。
  链接 cell 例外：链接 scan（loop 后置）晚于本 pass，链接语义胜出。 }
procedure TuiSession.ApplyNodeHoverHighlight(ABuf: TBuffer;
  const ALayout: TSessionLayout);
var
  LBlk: TSessionBlock;
  LBlock, LLocal, LCol: Integer;
  Y, I, LX: Integer;
  LBufRow: Integer;
  LRight: Integer;
  LHoverNode: Integer;
  LCell: PCell;
begin
  { 从未 hover 过 → 无高亮可维护（base 样式已在 Render 画好） }
  if (FHoverX < 0) or (FHoverY < 0) then
    Exit;
  { 第一遍：按当前几何重推导 hovered 节点（hover 位置所在 span 的节点） }
  LHoverNode := -1;
  if (FHoverY >= 0) and (FHoverY < ALayout.Scrollback.Height) and
    LocateViewPos(FHoverX, FHoverY, LBlock, LLocal, LCol) then
  begin
    LBlk := FModel.BlockAt(LBlock);
    I := TuiMermaidNodeHit(LBlk, LLocal, LCol);
    if I >= 0 then
      LHoverNode := LBlk.MermaidNodeHits[I].NodeIdx;
  end;
  { 第二遍：全量重写视口内所有节点 span——命中节点加粗、其余剥粗 }
  LRight := ALayout.Scrollback.X + ALayout.Scrollback.Width;
  for Y := 0 to ALayout.Scrollback.Height - 1 do
  begin
    if not LocateViewPos(0, Y, LBlock, LLocal, LCol) then
      Continue;
    LBlk := FModel.BlockAt(LBlock);
    for I := 0 to System.Length(LBlk.MermaidNodeHits) - 1 do
      if LBlk.MermaidNodeHits[I].Row = LLocal then
      begin
        LBufRow := Y + ALayout.Scrollback.Y;
        for LX := LBlk.MermaidNodeHits[I].ColFrom to
          LBlk.MermaidNodeHits[I].ColTo - 1 do
        begin
          if LX >= LRight then
            Break;   { 视口右界：不溢写（列升序，break 即可） }
          LCell := ABuf.CellAt(LX, LBufRow);
          if LCell = nil then
            Continue;
          { 剥/加对称（CellApplyStyle 合并语义，剥必须走 SubMod——
            与刀 44/46 同律）；只动 mbBold（保留下划线/前景不动） }
          if LBlk.MermaidNodeHits[I].NodeIdx = LHoverNode then
            LCell^.Modifier := LCell^.Modifier + [mbBold]
          else
            LCell^.Modifier := LCell^.Modifier - [mbBold];
        end;
      end;
  end;
end;

{ 刀 44：视口坐标 → 块 + 块内逻辑行 + 列（ModalActionAtRow/hover 共用
  单源映射）。AX/AY = 视口相对坐标（0 = 滚动区首行）——入口换算见
  ApplyMouse（刀 45 收口 tall 模式 TopPad 偏移，全管线统一视口系）。 }
function TuiSession.LocateViewPos(AX, AY: Integer; out ABlock, ALocal,
  ACol: Integer): Boolean;
var
  LRow: Integer;
  LI: Integer;
  LAdj, LChrome: Integer;
begin
  Result := False;
  { 刀 45：视口界（与 MouseToLogical 同界）——滚动区外（工作台/状态行区）
    不映射到屏幕外内容行（防 hover/单击误中视口外行） }
  if (AY < 0) or (AY >= FViewH) then
    Exit;
  { S46：滞留末帧扣减边框行；命中边框行 → 边界块 + ALocal = -1（根头语义）；
    无滞留走旧路径（逐点一致）。 }
  if FRenderer.MapViewRow(AY, FModel.Generation, ViewRow0(FViewH),
    LAdj, LChrome) then
    if LChrome >= 0 then
    begin
      ABlock := LChrome;
      ALocal := -1;
      ACol := AX;
      Exit(True);
    end
    else
      AY := LAdj;
  if not FModel.ViewRowToLogicalPos(ViewRow0(FViewH), AY, AX, LRow, ACol) then
    Exit;
  if LRow < 0 then
    Exit;
  ABlock := FModel.BlockIndexForLogicalRow(LRow);
  if ABlock < 0 then
    Exit;
  ALocal := LRow;
  for LI := 0 to ABlock - 1 do
    Dec(ALocal, System.Length(FModel.BlockAt(LI).Lines));
  Result := True;
end;

function TuiSession.HoverTarget: THoverTarget;
begin
  Result := FHoverTarget;
end;

function TuiSession.HoverViewRow: Integer;
begin
  Result := FHoverY;
end;

function TuiSession.HoverViewCol: Integer;
begin
  Result := FHoverX;
end;

{ 刀 46：hover 位置 → buffer 绝对行/列（loop 传给 scan 画链接 hover 样式）。
  无 hover（从未 mkMoved）→ -1/-1；FHoverY 为视口坐标，加 FViewTop 得
  buffer 行；列无横向偏移。 }
function TuiSession.HoverBufferRow: Integer;
begin
  if (FHoverX < 0) or (FHoverY < 0) then
    Result := -1
  else
    Result := FHoverY + FViewTop;
end;

function TuiSession.HoverBufferCol: Integer;
begin
  if (FHoverX < 0) or (FHoverY < 0) then
    Result := -1
  else
    Result := FHoverX;
end;

{ 刀 46：注入上一帧链接 span（loop 每次 scan 后调用；事件时链接命中判定）。
  数组赋值 = 引用共享（loop 下次 SetLength 会 copy-on-write，无并发写）。 }
procedure TuiSession.SetLinkSpans(const ASpans: TTuiLinkOverlay);
begin
  FLinkSpans := ASpans;
end;

{ S21 主区滚动条槽位 rect（可滚时才有意义；Render 每帧记录） }
function TuiSession.ScrollbarTrack: TRect;
begin
  Result := FScrollbarTrack;
end;

{ S21 槽位命中判定：滚动条活动且点击在槽位列内（AX/AY = 视口坐标，
  与鼠标管线同系——刀 45） }
function TuiSession.ScrollTrackAt(AX, AY: Integer): Boolean;
var
  L: TRect;
begin
  Result := False;
  if not FScrollbarActive then
    Exit;
  L := FScrollbarTrack;
  Result := (AX = L.X) and (AY >= L.Y) and (AY < L.Y + L.Height);
end;

{ S21 拖拽映射：OffsetFromDragY → smFixed }
procedure TuiSession.ApplyScrollDrag(AX, AY: Integer);
var
  LRegion: TSessionScrollRegion;
  LTrack: TRect;
begin
  LTrack := ScrollbarTrack;
  if LTrack.Height <= 0 then
    Exit;
  LRegion := Default(TSessionScrollRegion);
  LRegion.Total := FModel.TotalRows;
  LRegion.Visible := FViewH;
  LRegion.Offset := ViewRow0(FViewH);
  { 拖拽直接改 offset（立即语义）：断流，避免旧流后续 tick 覆盖拖拽结果；t17b 经 view 转接面 }
  FState.View.ScrollStream.Active := False;
  SessionViewSetFixed(FState.View);
  { OffsetFromDragY 内部已钳制到 [0, Total-Visible]，无需再 clamp }
  FState.View.Offset := FScrollCtrl.OffsetFromDragY(LRegion, LTrack, AY);
end;

{ 切换视口首行块的折叠状态（S12 展开交互入口） }
function TuiSession.ToggleFoldAtRow0: Boolean;
var
  LIdx: Integer;
  Fx: array[0..3] of TTuiEffect;
begin
  LIdx := BlockIndexAtRow0;
  Result := LIdx >= 0;
  if Result then
    ApplyMsg(TuiMsgToggleFold(LIdx), Fx);
  { S46 P1-1：fold 改请求窗几何 → 滞留手动作废，未重渲前走旧路径回落内容；
    下帧 Render 刷新滞留；锚点重收敛 }
  if FRenderer <> nil then
    FRenderer.InvalidateLastView;
  FAnchorSlack := 0;
end;

function TuiSession.SubtreeLastBlock(ARoot: Integer): Integer;
var
  LEnd: Integer;
begin
  Result := -1;
  if (ARoot < 0) or (ARoot >= System.Length(FTree.Nodes)) then
    Exit;
  LEnd := ARoot + 1;
  while (LEnd < System.Length(FTree.Nodes)) and
    (FTree.Nodes[LEnd].Kind <> rkRoot) do
    Inc(LEnd);
  Result := FTree.Nodes[LEnd - 1].BlockLast;
end;

function TuiSession.RootIdAtRow0: string;
var
  LIdx, LRoot: Integer;
begin
  Result := '';
  LIdx := BlockIndexAtRow0;
  if LIdx < 0 then
    Exit;
  LRoot := FTree.RootOf(LIdx);
  if (LRoot >= 0) and (LRoot < System.Length(FTree.Nodes)) then
    Result := FTree.Nodes[LRoot].Id;
end;

function TuiSession.FoldRoot(AId: string): Boolean;
var
  LI: Integer;
  Fx: array[0..3] of TTuiEffect;
begin
  { 返回切换后的折叠态：先查当前 → 动作 → 反相 }
  Result := False;
  for LI := 0 to System.Length(FState.Fold.Tree) - 1 do
    if FState.Fold.Tree[LI] = AId then
      Result := True;
  ApplyMsg(TuiMsgToggleTreeFold(AId), Fx);
  Result := not Result;
  { S46 P1-1：树折叠改请求窗几何 → 滞留手动作废，未重渲前走旧路径回落内容；
    下帧 Render 刷新；锚点重收敛 }
  if FRenderer <> nil then
    FRenderer.InvalidateLastView;
  FAnchorSlack := 0;
end;

{ S41 折叠持久化投影：拷贝 FoldTree（返回新数组；调用方修改不影响 State） }
function TuiSession.FoldTreeIds: TSessionRootIds;
var
  LI: Integer;
begin
  Result := nil;
  System.SetLength(Result, System.Length(FState.Fold.Tree));
  for LI := 0 to System.Length(FState.Fold.Tree) - 1 do
    Result[LI] := FState.Fold.Tree[LI];
end;

{ S41 折叠恢复：替换语义（非合并）——按当前树过滤陈旧 Id 后整体落回；
  空输入/全陈旧 → 清空（/new 换绑后旧会话折叠不再残留） }
procedure TuiSession.RestoreFoldIds(const AIds: array of string);
begin
  FState.Fold.Tree := FilterExistingRootIds(FTree, AIds);
  { S46 P1-1：同上，恢复改几何 → 滞留手动作废 }
  if FRenderer <> nil then
    FRenderer.InvalidateLastView;
  FAnchorSlack := 0;
end;

function TuiSession.ModalOpenRoot(AId: string): Boolean;
var
  LI: Integer;
  Fx: array[0..3] of TTuiEffect;
begin
  Result := False;
  for LI := 0 to System.Length(FTree.Nodes) - 1 do
    if (FTree.Nodes[LI].Kind = rkRoot) and
      (FTree.Nodes[LI].Id = AId) then
    begin
      ApplyMsg(TuiMsgModalOpen(AId), Fx);
      Exit(True);
    end;
end;

function TuiSession.ModalSel: Integer;
begin
  Result := FState.Modal.Sel;
end;

{ 模态子树节点数（测试/渲染用） }
function TuiSession.ModalNodes: Integer;
var
  LRoot: Integer;
  LEmpty: array of Integer;
begin
  Result := 0;
  LRoot := ModalRootNode;
  if LRoot < 0 then
    Exit;
  LEmpty := nil;
  Result := FTree.SubtreeOf(LRoot, LEmpty);
end;

{ 单击定位（AX/AY = 视口坐标）：mermaid affordance [Copy Source] →
  复制该图源码；根块 → 折叠摘要行展开 / 其余打开模态 }
procedure TuiSession.ModalActionAtRow(AX, AY: Integer);
var
  LBlock, LRoot: Integer;
  LI: Integer;
  LIsFolded: Boolean;
  LLocal: Integer;
  LAff: Integer;
  LCol: Integer;
  LBlk: TSessionBlock;
  LNode: Integer;
begin
  { 刀 44：行/列映射抽 LocateViewPos 单源（与 hover 同判定，逐点等价） }
  if not LocateViewPos(AX, AY, LBlock, LLocal, LCol) then
    Exit;
  { 刀 37：mermaid affordance 行单击 [Copy Source] 区间 → 复制该图源码 }
  LBlk := FModel.BlockAt(LBlock);
  LAff := TuiMermaidAffordHit(LBlk, LLocal, LCol);
  if LAff >= 0 then
  begin
    FModalMermaidSource := LBlk.MermaidAffords[LAff].Source;
    ModalCopyMermaid;
    Exit;
  end;
  { 刀 47：affordance 行其余区——标签区（[0, 按钮列)）→ 整图折叠切换；
    按钮右侧空白 → 无操作（防误触）。折叠态保留 affordance 行（按钮恒
    可复制源码），标签区再点展开。未中按钮：载荷清空（latch 语义）。 }
  LAff := TuiMermaidAffordIndexOf(LBlk, LLocal);
  if LAff >= 0 then
  begin
    FModalMermaidSource := '';
    FModalNodeLabel := '';
    if LCol < kMermaidButtonCol then
      ToggleMermaidFold(LBlk.MermaidAffords[LAff].Source);
    Exit;
  end;
  { 刀 47：节点盒单击 → 复制节点标签（clipboard 通道同 ModalCopyMermaid；
    命中区 = 整盒，折叠/off 时 MermaidNodeHits 清空 → 恒 miss） }
  LNode := TuiMermaidNodeHit(LBlk, LLocal, LCol);
  if LNode >= 0 then
  begin
    FModalNodeLabel := LBlk.MermaidNodeHits[LNode].Caption;
    ModalCopyNode;
    Exit;
  end;
  FModalMermaidSource := '';   { 未命中：载荷清空（latch = 上次单击结果） }
  FModalNodeLabel := '';       { 刀 47：节点载荷同律 }
  { S46：边框行（LLocal = -1）= 根头语义：折叠切换 / 开模态（不判块 kind，
    上下边框同效；mermaid 命中已在 -1 守卫下 miss）。 }
  if (LLocal <> -1) and (LBlk.Kind <> sbUser) then
    Exit;
  LRoot := FTree.RootOf(LBlock);
  if (LRoot < 0) or (LRoot >= System.Length(FTree.Nodes)) then
    Exit;
  LIsFolded := False;
  for LI := 0 to System.Length(FState.Fold.Tree) - 1 do
    if FState.Fold.Tree[LI] = FTree.Nodes[LRoot].Id then
      LIsFolded := True;
  if LIsFolded then
    FoldRoot(FTree.Nodes[LRoot].Id)
  else
    ModalOpenRoot(FTree.Nodes[LRoot].Id);
end;

procedure TuiSession.UpdateStatus(const AInfo: TTuiStatusInfo);
var
  LKeep: string;
begin
  { K103：CommandSeg 为 runner 异步面（非快照驱动），UpdateStatus 来自
    loop 快照分支的 St 重建（不含 CommandSeg）→ 保留既有异步段，避免
    每快照 tick 清空已得外进程文本。 }
  LKeep := FState.Status.CommandSeg;
  FState.Status := AInfo;
  FState.Status.CommandSeg := LKeep;
end;

{ 刀 40：状态行设置注入（launch 于 config 读键后调用；渲染消费）。
  K102：落 AState（reducer /status 直改同源）
  K108：+ padding 0..16 钳制（锚 grok MAX_PADDING_PER_SIDE） }
procedure TuiSession.ApplyStatusLine(const AMode: TStatusLineMode;
  const AItems: TStatusLineItemArray; APadding: Integer);
begin
  FState.StatusLine.Mode := AMode;
  FState.StatusLine.Items := AItems;
  FState.StatusLine.Padding := ClampStatusPadding(APadding);
end;

function TuiSession.StatusLineMode: TStatusLineMode;
begin
  Result := FState.StatusLine.Mode;
end;

function TuiSession.StatusLineItems: TStatusLineItemArray;
begin
  Result := FState.StatusLine.Items;
end;

{ K103：外进程 command 段 runner 接线 — launch 注入 Configure，loop 泵，
  ConsumeDisplay 变更才 Apply（空跳过渲染单点已在 TuiStatusLineItems case 分支；
  slmOff / 无 slCommand 隐藏≠继续烧进程由活性门保证）。 }

procedure TuiSession.ConfigureStatusCommand(const ACmd, ARoot: string;
  AIntervalSec: Integer);
begin
  if FStatusRunner = nil then
    FStatusRunner := TSessionStatusRunner.Create;
  FStatusRunner.Configure(ACmd, ARoot, AIntervalSec);
end;

procedure TuiSession.UpdateViewport(ACols, ARows: Integer);
begin
  if FStatusRunner <> nil then
    FStatusRunner.UpdateViewport(ACols, ARows);
end;

procedure TuiSession.ApplyStatusCommandOutput(const AText: string);
begin
  FState.Status.CommandSeg := AText;
end;

function TuiSession.PumpStatusCommand(ANowSec: Double): Boolean;
var
  LActive: Boolean;
  LDisp: string;
begin
  Result := False;
  if FStatusRunner = nil then
    Exit;
  LActive := (FState.StatusLine.Mode = slmBuiltin) and
    HasStatusItem(FState.StatusLine.Items, slCommand);
  FStatusRunner.Pump(ANowSec, LActive);
  if FStatusRunner.ConsumeDisplay(LDisp) then
  begin
    ApplyStatusCommandOutput(LDisp);
    Result := True;
  end;
end;

procedure TuiSession.RequestStatusRefresh;
begin
  if FStatusRunner <> nil then
    FStatusRunner.RequestRefresh;
end;

procedure TuiSession.UpdateSide(const AExt: TTuiSideExt);
begin
  FState.Side := AExt;
end;

{ S27：待办投影注入（镜像权威；与 UpdateStatus 分离避免全量覆盖冲突） }
procedure TuiSession.UpdateTodo(const ATodo: TTodoItemArray);
begin
  FState.Todo := ATodo;
  ClampTodoSel;   { B4：换新清单选中钳制（跨 turn 原索引保持） }
end;

{ B4 todo 选中钳制（空清单 → 0；越界 → 首/尾；单源见 session.state） }
procedure TuiSession.ClampTodoSel;
begin
  FTodoSel := SessionTodoClamp(FTodoSel, System.Length(FState.Todo));
end;

procedure TuiSession.TodoSelMove(ADelta: Integer);
begin
  TodoSelSet(FTodoSel + ADelta);
end;

procedure TuiSession.TodoSelSet(AIdx: Integer);
begin
  FTodoSel := AIdx;
  ClampTodoSel;
end;

function TuiSession.TodoSel: Integer;
begin
  Result := FTodoSel;
end;

{ 刀 22: plan 投影注入（镜像权威；'' = 无计划） }
procedure TuiSession.UpdatePlan(const APlan: string);
begin
  FState.Plan := APlan;
end;

{ 刀 23: 终端图像协议（loop 每帧同步）；kitty f=100 → 图片块像素直传 }
procedure TuiSession.SetImageProtocol(const AProtocol: TImageProtocol);
begin
  FImagePixels := AProtocol = ipKitty;
end;

{ S33b：优化结果回填——成功：SelectAll + Cut（单步 undo 快照=原文）+
  逐码点插入新文本（增量 undo 步）；失败：保留原文 + hint。 }
procedure TuiSession.SetOptimizeResult(const AText: string; AOk: Boolean);
begin
  FState.Composer.Optimizing := False;
  if not AOk or (AText = '') then
  begin
    FState.Composer.OptimizeHint := '优化失败，保留原文';
    Exit;
  end;
  { 整文替换：一次 Undo 恢复原文（core ReplaceContent 单快照） }
  FEditor.ReplaceContent(AText, UTF8Length(AText));
  FState.Composer.OptimizeHint := '';
  SyncComposerFromEditor;
  CloseCompletion;
end;

procedure TuiSession.RenderRecentPicker(ABuf: TBuffer;
  const ALayout: TSessionLayout);
const
  kMaxRows = CODE888_TUI_PICKER_RECENT_MAX;
  kVisRows = CODE888_TUI_PICKER_RECENT_VIS;   { 列表可见显示行（标题行之外；K62 滚动视口容量；单源 CODE888_TUI_PICKER_RECENT_VIS）}
var
  LBoxW, LBoxH, LX, LY: Integer;
  LRow, LI: Integer;
  LTop, LBottom, LDisp, LPg, LG: Integer;
  LTotal, LSelRow: Integer;
  LIdx, LXMeta: Integer;
  LTitle, LLeft, LMeta: string;
  LBox: TRect;
  LMetaW, LBudget: Integer;
begin
  if not FState.Recent.Open then
    Exit;
  PickerDisplayModel(LTotal, LSelRow);
  { Wave 4 刀 13：预览行预留（缓存行 + 分隔行，上限 7） }
  LBoxH := 1 + kVisRows;
  if System.Length(FPreviewLines) > 0 then
  begin
    LBoxH := LBoxH + System.Length(FPreviewLines) + 1;
    if LBoxH > ALayout.Scrollback.Height - 2 then
      LBoxH := ALayout.Scrollback.Height - 2;
  end;
  LBox := BottomBox(ALayout, 64, LBoxH);
  LBoxW := LBox.Width;
  LX := LBox.X;
  LY := LBox.Y;
  LTop := FRecentScrollTop;
  if LTop > LTotal - kVisRows then
    LTop := LTotal - kVisRows;
  if LTop < 0 then
    LTop := 0;
  FRecentScrollTop := LTop;
  LBottom := LTop + kVisRows - 1;
  { 标题行态：重命名输入 / 迁移输入 / 武装确认 / 失败瞬态 / 常规（过滤 +
    计数 i/n）——锚 opencode 两段式删除「press again to confirm」+
    DialogSessionRename + dialog-move-session；失败瞬态并显输入行尾
    （保持模式可改后重试） }
  if FRenameMode and (FRenameTarget >= 0) and
    (FRenameTarget < System.Length(FRecentMetas)) then
  begin
    if FRenameFailHint then
      LTitle := ' rename failed '
    else
      LTitle := ' rename ';
    LTitle := LTitle + FRecentMetas[FRenameTarget].Id + ': ' +
      string(FRenameEditor.Content) + '_';
  end
  else if FMoveMode and (FMoveTarget >= 0) and
    (FMoveTarget < System.Length(FRecentMetas)) then
  begin
    if FMoveFailHint then
      LTitle := ' move failed '
    else
      LTitle := ' move to dir ';
    LTitle := LTitle + FRecentMetas[FMoveTarget].Id + ': ' +
      string(FRenameEditor.Content) + '_';
    if FMoveWithChanges then
      LTitle := LTitle + ' [x]changes(ctrl+t)';
    { K99：关态不占标题（默认行为零提示零回归）；开态明示可再切回 }
  end
  else if (FDeleteArmSel >= 0) and
    (FDeleteArmSel < System.Length(FRecentFiltered)) then
    LTitle := ' delete ' +
      FRecentMetas[FRecentFiltered[FDeleteArmSel]].Id +
      '? ctrl+d again '
  else if FDeleteFailHint then
    LTitle := ' delete failed '
  else if System.Length(FRecentFiltered) > 0 then
    LTitle := ' sessions [filter=' + FState.Recent.Filter + '] ' +
      IntToStr(FState.Recent.Sel + 1) + '/' +
      IntToStr(System.Length(FRecentFiltered)) + ' '
  else
    LTitle := ' sessions [filter=' + FState.Recent.Filter + '] no match ';
  LTitle := ClipToWidth(LTitle, LBoxW - 2);
  LRow := LY;
  ABuf.SetString(LX + 1, LRow, LTitle, ThemeStyleFocus(FTheme));
  Inc(LRow);
  { 显示行模型：组头行 + 条目行；只绘 [LTop..LBottom] 窗口 }
  LPg := -1;
  LDisp := 0;
  for LI := 0 to System.Length(FRecentFiltered) - 1 do
  begin
    LG := PickerGroupOf(FRecentMetas[FRecentFiltered[LI]].UpdatedAt);
    if LG <> LPg then
    begin
      if (LDisp >= LTop) and (LDisp <= LBottom) and
        (LRow < ALayout.Scrollback.Bottom) then
      begin
        case LG of
          0: LLeft := ' today';
          1: LLeft := ' yesterday';
          2: LLeft := ' this week';
        else
          LLeft := ' older';
        end;
        ABuf.SetString(LX + 2, LRow, LLeft, ThemeStyleDim(FTheme));
        Inc(LRow);
      end;
      Inc(LDisp);
      LPg := LG;
    end;
    if LDisp > LBottom then
      Break;
    if (LDisp >= LTop) and (LRow < ALayout.Scrollback.Bottom) then
    begin
      LIdx := FRecentFiltered[LI];
      LMeta := IntToStr(FRecentMetas[LIdx].MessageCount) + '·';
      if LG = 0 then
        LMeta := LMeta + System.Copy(FRecentMetas[LIdx].UpdatedAt, 12, 5)
      else
        LMeta := LMeta + System.Copy(FRecentMetas[LIdx].UpdatedAt, 6, 5);
      LLeft := FRecentMetas[LIdx].Title;
      if LLeft = '' then
        LLeft := FRecentMetas[LIdx].Id;
      { 单次显示宽截断：Meta 宽缓存一次，零重复测量，复用单源 ClipToWidth }
      LMetaW := Integer(StringDisplayWidth(LMeta));
      LXMeta := LX + 2 + (LBoxW - 4) - LMetaW;
      LBudget := LBoxW - 4 - LMetaW - 1;
      LLeft := ClipToWidth(LLeft, LBudget);
      if LI = FState.Recent.Sel then
      begin
        ABuf.SetString(LX + 2, LRow, LLeft, ThemeStyleFocus(FTheme));
        ABuf.SetString(LXMeta, LRow, LMeta, ThemeStyleSoft(FTheme));
      end
      else
      begin
        ABuf.SetString(LX + 2, LRow, LLeft, ThemeStyleText(FTheme));
        ABuf.SetString(LXMeta, LRow, LMeta, ThemeStyleDim(FTheme));
      end;
      Inc(LRow);
    end;
    Inc(LDisp);
  end;
  { K62 空态：过滤无匹配提示行 }
  if System.Length(FRecentFiltered) = 0 then
    ABuf.SetString(LX + 2, LRow, '(no matches)', ThemeStyleDim(FTheme));
  { Wave 4 刀 13：transcript 预览（选中会话尾部行；缓存行直绘） }
  if System.Length(FPreviewLines) > 0 then
  begin
    ABuf.SetString(LX + 2, LRow, '--- preview ---', ThemeStyleDim(FTheme));
    Inc(LRow);
    for LDisp := 0 to High(FPreviewLines) do
    begin
      if LRow >= LY + LBoxH then
        Break;
      ABuf.SetString(LX + 2, LRow, FPreviewLines[LDisp], ThemeStyleDim(FTheme));
      Inc(LRow);
    end;
  end;
end;

{ Wave 4 刀 13：变更复核 overlay + transcript 预览装配 }

procedure TuiSession.SetSessionHome(const AHome: string);
begin
  FSessionHome := AHome;
  FPreviewId := '';
  SetLength(FPreviewLines, 0);
end;

procedure TuiSession.SetWorkRoot(const ARoot: string);
begin
  FWorkRoot := ARoot;
end;

{ t15：复核只读桥注入（单纯引用持有，零拷贝；nil 切回 fail-closed） }
procedure TuiSession.SetWorkspaceRead(const AReader: IWorkspaceRead);
begin
  FWorkspaceRead := AReader;
end;

procedure TuiSession.SetKeybinds(const ABinds: TSessionKeybinds);
begin
  FKeybinds := ABinds;
end;

function TuiSession.Keybinds: TSessionKeybinds;
begin
  Result := FKeybinds;
end;

function TuiSession.SelectedRecentId: string;
begin
  Result := '';
  if not FState.Recent.Open then
    Exit;
  if (FState.Recent.Sel < 0) or
    (FState.Recent.Sel >= System.Length(FRecentFiltered)) then
    Exit;
  Result := FRecentMetas[FRecentFiltered[FState.Recent.Sel]].Id;
end;

procedure TuiSession.RefreshTranscriptPreview;
var
  Id: string;
  S: TSession;
  Snap: TSessionSnapshot;
begin
  Id := SelectedRecentId;
  if Id = FPreviewId then
    Exit;
  FPreviewId := Id;
  SetLength(FPreviewLines, 0);
  if (Id = '') or (FSessionHome = '') then
    Exit;
  try
    S := code888.session.LoadSessionById(FSessionHome, Id);
  except
    Exit;
  end;
  try
    try
      Snap := S.SnapshotOf('preview');
      FPreviewLines := SessionViewReviewTranscript(Snap.Messages, 6);
    except
      SetLength(FPreviewLines, 0);
    end;
  finally
    S.Free;
  end;
end;

function TuiSession.RecentPreviewRows: TStringArray;
begin
  Result := Copy(FPreviewLines, 0, System.Length(FPreviewLines));
end;

function TuiSession.ReviewOpen: Boolean;
begin
  Result := FReview.Open;
end;

function TuiSession.ReviewRowCount: Integer;
var
  Rows: TStringArray;
begin
  if not FReview.Open then
    Exit(0);
  Rows := SessionViewReviewRenderRows(FReview);
  Result := System.Length(Rows);
end;

procedure TuiSession.OpenReviewDiff;
{ t15：差异发现全经 IWorkspaceRead 桥接（会话零仓直引；
  单次 SetLength + 下标填充 O(hunks)，无逐 hunk 重配；Lines 引用拷贝；
  异常路径全收敛行内诊断，不抛） }
var
  QHunks: TWorkspaceDiffHunkArray;
  Hunks: TReviewHunkArray;
  QErr: string;
  QOk: Boolean;
  I, N: Integer;
begin
  if FReviewSessionAccept then
  begin
    SessionViewReviewOpen(FReview, [], True);
    FReview.Message := 'session-accepted: review skipped (esc closes)';
    Exit;
  end;
  if FWorkspaceRead = nil then
  begin
    SessionViewReviewOpen(FReview, [], True);
    FReview.Message := 'not a git repository';
    Exit;
  end;
  QErr := '';
  QHunks := nil;
  QOk := False;
  if FWorkspaceRead <> nil then
  try
    QOk := FWorkspaceRead.DiffQuery(FWorkRoot, 'HEAD', QHunks, QErr);
  except
    on E: Exception do
    begin
      QOk := False;
      QErr := 'HOOK-THROW:' + E.Message;
      QHunks := nil;
    end;
  end;
  { 钩子抛异常按诊断收敛（桥契约不抛；Fake/桥外实现防御；前缀保留可诊断） }
  if Pos('HOOK-THROW:', QErr) = 1 then
  begin
    SessionViewReviewOpen(FReview, [], True);
    FReview.Message := 'diff failed: ' + QErr;
    Exit;
  end;
  if not QOk then
  begin
    SessionViewReviewOpen(FReview, [], True);
    if (QErr = '') or (Pos('not a git repository', QErr) > 0) or
      (QErr = 'empty work root') then
      FReview.Message := 'not a git repository'
    else
      FReview.Message := 'diff failed: ' + QErr;
    Exit;
  end;
  System.SetLength(Hunks, System.Length(QHunks));
  N := 0;
  for I := 0 to System.Length(QHunks) - 1 do
  begin
    if System.Length(QHunks[I].Lines) = 0 then
      Continue;
    Hunks[N].FileOld := QHunks[I].FileOld;
    Hunks[N].FileNew := QHunks[I].FileNew;
    Hunks[N].OldStart := QHunks[I].OldStart;
    Hunks[N].OldCount := QHunks[I].OldCount;
    Hunks[N].NewStart := QHunks[I].NewStart;
    Hunks[N].NewCount := QHunks[I].NewCount;
    Hunks[N].Header := QHunks[I].Header;
    Hunks[N].Lines := Copy(QHunks[I].Lines, 0,
      System.Length(QHunks[I].Lines));
    Inc(N);
  end;
  System.SetLength(Hunks, N);
  SessionViewReviewOpen(FReview, Hunks, True);
end;

procedure TuiSession.CloseReview;
begin
  SessionViewReviewClose(FReview);
end;

function TuiSession.ApplyReviewDecision(out AEffects: array of TTuiEffect): Integer;
{ t15：恢复经 OnReviewRestore 钩子（桥侧落盘；会话零 git 直引；
  钩子异常/返回诊断一律收敛行内消息 + Decision:=rdNone + Exit(0)，不抛） }
var
  Patch, RErr: string;

  procedure PushCancel;
  begin
    if Result < System.Length(AEffects) then
    begin
      AEffects[Result].Kind := efCancelRun;
      AEffects[Result].Payload := '';
    end;
    Inc(Result);
  end;

begin
  Result := 0;
  case FReview.Decision of
    rdAccept, rdSessionAccept, rdReject:
    begin
      { Wave 4 刀 13：会话接受记忆——本会话后续 /review 直开空态提示，
        不再拉 diff（OpenReviewDiff 首行守卫消费） }
      if FReview.Decision = rdSessionAccept then
        FReviewSessionAccept := True;
      Patch := SessionViewReviewReversePatch(FReview);
      if Patch <> '' then
      begin
        if FOnReviewRestore = nil then
        begin
          FReview.Message := 'restore failed: workspace bridge unavailable';
          FReview.Decision := rdNone;
          Exit(0);
        end;
        RErr := '';
        if FOnReviewRestore <> nil then
        try
          RErr := FOnReviewRestore(Patch);
        except
          on E: Exception do
            RErr := 'HOOK-THROW:' + E.Message;
        end;
        { 钩子抛异常按诊断收敛（桥契约不抛；外部实现防御；前缀保留可诊断） }
        if RErr <> '' then
        begin
          FReview.Message := 'restore failed: ' + RErr;
          FReview.Decision := rdNone;
          Exit(0);
        end;
      end;
      SessionViewReviewClose(FReview);
    end;
    rdAbort:
    begin
      SessionViewReviewClose(FReview);
      PushCancel;
    end;
  end;
end;

function TuiSession.ReviewKeyEvent(AKey: TReviewKey;
  out AEffects: array of TTuiEffect): Integer;
begin
  Result := 0;
  if not FReview.Open then
    Exit;
  if SessionViewReviewKey(FReview, AKey) then
    Result := ApplyReviewDecision(AEffects);
end;

procedure TuiSession.RenderReviewOverlay(ABuf: TBuffer;
  const ALayout: TSessionLayout);
var
  Rows: TStringArray;
  LBoxH, LX, LY, LRow, I: Integer;
  LBox: TRect;
  LHint: string;
begin
  if not FReview.Open then
    Exit;
  Rows := SessionViewReviewRenderRows(FReview);
  LBoxH := System.Length(Rows) + 3;
  if LBoxH < 5 then
    LBoxH := 5;
  LBox := BottomBox(ALayout, 76, LBoxH);
  LX := LBox.X;
  LY := LBox.Y;
  ABuf.SetString(LX + 2, LY, ' review (y accept / s session / n reject / esc abort; j/k move, space toggle) ',
    ThemeStyleFocus(FTheme));
  LRow := LY + 1;
  for I := 0 to High(Rows) do
  begin
    if LRow >= LY + LBoxH - 2 then
      Break;
    ABuf.SetString(LX + 2, LRow, Rows[I], ThemeStyleText(FTheme));
    Inc(LRow);
  end;
  if FReview.Message <> '' then
    LHint := FReview.Message
  else
    case FReview.Decision of
      rdAccept: LHint := 'accepted';
      rdSessionAccept: LHint := 'session-accepted';
      rdReject: LHint := 'rejected';
      rdAbort: LHint := 'aborted';
    else
      LHint := 'j/k move · space toggle · y/s/n/esc decide';
    end;
  ABuf.SetString(LX + 2, LY + LBoxH - 1, LHint, ThemeStyleDim(FTheme));
end;

{ S33：自动补全面板（composer 上方；样式同 picker；候选行 = 文本+Detail；单源 CODE888_TUI_PICKER_COMPLETE_MAX） }
procedure TuiSession.RenderCompletion(ABuf: TBuffer;
  const ALayout: TSessionLayout);
const
  kMaxRows = CODE888_TUI_PICKER_COMPLETE_MAX;
var
  LBoxW, LBoxH, LX, LY: Integer;
  LRow, LI, LN: Integer;
  LText: string;
  LBox: TRect;
begin
  if not FCompletionOpen then
    Exit;
  LN := System.Length(FCompletionEntries);
  LBoxH := 3 + LN;
  if LBoxH > kMaxRows then
    LBoxH := kMaxRows;
  LBox := BottomBox(ALayout, 64, LBoxH);
  LBoxW := LBox.Width;
  LX := LBox.X;
  LY := LBox.Y;
  LRow := LY;
  ABuf.SetString(LX + 1, LRow, ' completion ', ThemeStyleFocus(FTheme));
  Inc(LRow);
  for LI := 0 to LN - 1 do
  begin
    if LRow >= ALayout.Scrollback.Bottom then
      Break;
    LText := FCompletionEntries[LI].Text;
    if FCompletionEntries[LI].Detail <> '' then
      LText := LText + '  ' + FCompletionEntries[LI].Detail;
    LText := ClipToWidth(LText, LBoxW - 4);
    if LI = FCompletionSel then
      ABuf.SetString(LX + 2, LRow, LText, ThemeStyleFocus(FTheme))
    else
      ABuf.SetString(LX + 2, LRow, LText, ThemeStyleSoft(FTheme));
    Inc(LRow);
  end;
end;

procedure TuiSession.RebuildPickerLowerCache;
var
  LI: Integer;
begin
  System.SetLength(FRecentLowerIds, System.Length(FRecentMetas));
  System.SetLength(FRecentLowerTitles, System.Length(FRecentMetas));
  for LI := 0 to System.Length(FRecentMetas) - 1 do
  begin
    FRecentLowerIds[LI] := LowerCase(FRecentMetas[LI].Id);
    FRecentLowerTitles[LI] := LowerCase(FRecentMetas[LI].Title);
  end;
end;

procedure TuiSession.SetRecentPicker(const AMetas: TSessionMetaArray;
  const ANow: string);
var
  LI: Integer;
begin
  FRecentMetas := AMetas;
  RebuildPickerLowerCache;
  FState.Recent.Filter := '';
  FPickerNow := ANow;
  FRecentScrollTop := 0;
  FDeleteArmSel := -1;
  { S31：默认选中第一个非空会话（新开的空会话排首但无恢复价值，
     Enter 直接跳过它到最近有历史的会话） }
  FState.Recent.Sel := 0;
  for LI := 0 to System.Length(FRecentMetas) - 1 do
    if FRecentMetas[LI].MessageCount > 0 then
    begin
      FState.Recent.Sel := LI;
      Break;
    end;
  FState.Recent.Open := System.Length(AMetas) > 0;
  RebuildPickerFilter;
  FPreviewId := '';
  RefreshTranscriptPreview;
end;

{ S26：按过滤串重建 filtered 下标映射；无匹配时 clamp 选中到 0 }
procedure TuiSession.RebuildPickerFilter;
var
  LI, LN, LCap: Integer;
  F: string;
begin
  { K62：任意重过滤解除武装（两段式删除的取消路径之一） }
  FDeleteArmSel := -1;
  FDeleteFailHint := False;
  { 小写列失步自愈（等长不变量；异常路径重建后继续） }
  if System.Length(FRecentLowerIds) <> System.Length(FRecentMetas) then
    RebuildPickerLowerCache;
  F := LowerCase(FState.Recent.Filter);
  LN := 0;
  LCap := System.Length(FRecentFiltered);
  if F = '' then
  begin
    { 空过滤全量直填（单次分配） }
    System.SetLength(FRecentFiltered, System.Length(FRecentMetas));
    for LI := 0 to System.Length(FRecentMetas) - 1 do
    begin
      FRecentFiltered[LN] := LI;
      Inc(LN);
    end;
  end
  else
  begin
    { 非空按小写列命中；容量指数扩容 + 存量复用（命中数<存量零分配） }
    for LI := 0 to System.Length(FRecentMetas) - 1 do
      if code888.tui.session.picker.TuiPickerRowMatches(
        FRecentLowerIds[LI], FRecentLowerTitles[LI], F) then
      begin
        if LN >= LCap then
        begin
          if LCap < 4 then
            LCap := 4
          else
            LCap := LCap * 2;
          System.SetLength(FRecentFiltered, LCap);
        end;
        FRecentFiltered[LN] := LI;
        Inc(LN);
      end;
    System.SetLength(FRecentFiltered, LN);
  end;
  if FState.Recent.Sel >= LN then
    FState.Recent.Sel := 0;
end;

{ ── 刀 62：picker 层次/滚动/删除 内部 ─────────────────────────────── }

function TuiSession.PickerNowIso: string;
begin
  if FPickerNow <> '' then
    Result := FPickerNow
  else
    Result := FormatDateTime('%Y-%m-%dT%H:%M:%S', DateTimeNow);
end;

function TuiSession.PickerDayNum(const ADatePart: string): Int64;
{ 实现见 code888.tui.session.picker（纯整数换算 facet）。 }
begin
  Result := code888.tui.session.picker.TuiPickerDayNum(ADatePart);
end;

function TuiSession.PickerGroupOf(const AUpdatedAt: string): Integer;
{ 实现见 code888.tui.session.picker（相对分组 facet）。 }
begin
  Result := code888.tui.session.picker.TuiPickerGroupOf(PickerNowIso, AUpdatedAt);
end;

procedure TuiSession.PickerDisplayModel(out ATotal, ASelRow: Integer);
{ 显示行模型：每组先占一行组头，条目随后；ASelRow = 当前选中条目的
  显示行号（滚动跟随基准） }
var
  LI, LG, LPg: Integer;
begin
  ATotal := 0;
  ASelRow := 0;
  LPg := -1;
  for LI := 0 to System.Length(FRecentFiltered) - 1 do
  begin
    LG := PickerGroupOf(FRecentMetas[FRecentFiltered[LI]].UpdatedAt);
    if LG <> LPg then
    begin
      Inc(ATotal);   { 组头行 }
      LPg := LG;
    end;
    if LI = FState.Recent.Sel then
      ASelRow := ATotal;
    Inc(ATotal);
  end;
end;

procedure TuiSession.PickerEnsureVisible;
{ 视口滚动跟随：选中显示行出窗即平移；越界收敛 }
var
  LTotal, LSelRow: Integer;
begin
  PickerDisplayModel(LTotal, LSelRow);
  if LSelRow < FRecentScrollTop then
    FRecentScrollTop := LSelRow;
  if LSelRow >= FRecentScrollTop + 10 then
    FRecentScrollTop := LSelRow - 9;
  if FRecentScrollTop > LTotal - 10 then
    FRecentScrollTop := LTotal - 10;
  if FRecentScrollTop < 0 then
    FRecentScrollTop := 0;
end;

procedure TuiSession.HandlePickerDelete;
{ 两段式删除：首按武装（标题行提示），再按执行回调——锚 opencode
  「press again to confirm」；成功本地摘除重过滤，失败瞬态提示 }
var
  LMIdx, LI: Integer;
  LId: string;
begin
  if (FState.Recent.Sel < 0) or
    (FState.Recent.Sel >= System.Length(FRecentFiltered)) then
    Exit;
  if FDeleteArmSel <> FState.Recent.Sel then
  begin
    FDeleteArmSel := FState.Recent.Sel;
    FDeleteFailHint := False;
    Exit;
  end;
  FDeleteArmSel := -1;
  if FOnPickerDelete = nil then
    Exit;
  LMIdx := FRecentFiltered[FState.Recent.Sel];
  LId := FRecentMetas[LMIdx].Id;
  if not FOnPickerDelete(LId) then
  begin
    FDeleteFailHint := True;
    Exit;
  end;
  for LI := LMIdx to System.Length(FRecentMetas) - 2 do
  begin
    FRecentMetas[LI] := FRecentMetas[LI + 1];
    if (LI >= 0) and (LI + 1 < System.Length(FRecentLowerIds)) then
    begin
      FRecentLowerIds[LI] := FRecentLowerIds[LI + 1];
      FRecentLowerTitles[LI] := FRecentLowerTitles[LI + 1];
    end;
  end;
  System.SetLength(FRecentMetas, System.Length(FRecentMetas) - 1);
  if System.Length(FRecentLowerIds) = System.Length(FRecentMetas) + 1 then
  begin
    System.SetLength(FRecentLowerIds, System.Length(FRecentMetas));
    System.SetLength(FRecentLowerTitles, System.Length(FRecentMetas));
  end
  else
    RebuildPickerLowerCache;
  RebuildPickerFilter;
  PickerEnsureVisible;
end;

{ picker 子模态参数化单源（rename/move 守卫/映射/预填/提交前检共用） }
procedure TuiSession.EnterPickerSubmodal(AMove: Boolean);
var
  LTarget: Integer;
  LSeed: string;
begin
  if (FState.Recent.Sel < 0) or
    (FState.Recent.Sel >= System.Length(FRecentFiltered)) then
    Exit;
  if AMove then
  begin
    if FOnPickerMove = nil then
      Exit;
  end
  else if FOnPickerRename = nil then
    Exit;
  LTarget := FRecentFiltered[FState.Recent.Sel];
  if AMove then
  begin
    FMoveTarget := LTarget;
    FMoveMode := True;
    FMoveFailHint := False;
    FMoveWithChanges := False;
    LSeed := FRecentMetas[LTarget].Root;
  end
  else
  begin
    FRenameTarget := LTarget;
    FRenameMode := True;
    FRenameFailHint := False;
    LSeed := FRecentMetas[LTarget].Title;
  end;
  FRenameEditor.ReplaceContent(LSeed, System.Length(LSeed));
end;

procedure TuiSession.ExitPickerSubmodal(AMove: Boolean);
begin
  if AMove then
  begin
    FMoveMode := False;
    FMoveTarget := -1;
    FMoveFailHint := False;
  end
  else
  begin
    FRenameMode := False;
    FRenameTarget := -1;
    FRenameFailHint := False;
  end;
end;

function TuiSession.PickerEditTextCommon: string;
begin
  Result := string(FRenameEditor.Content);
end;

{ 提交前检单源：越界守卫/空值温和拒/同值幂等退出；True=可调回调 }
function TuiSession.PreparePickerSubmit(AMove: Boolean; out ATarget: Integer;
  out ACur, ANew: string): Boolean;
begin
  Result := False;
  ATarget := -1;
  ACur := '';
  ANew := '';
  if AMove then
  begin
    if (not FMoveMode) or (FMoveTarget < 0) or
      (FMoveTarget >= System.Length(FRecentMetas)) then
      Exit;
    ATarget := FMoveTarget;
    ACur := FRecentMetas[ATarget].Root;
  end
  else
  begin
    if (not FRenameMode) or (FRenameTarget < 0) or
      (FRenameTarget >= System.Length(FRecentMetas)) then
      Exit;
    ATarget := FRenameTarget;
    ACur := FRecentMetas[ATarget].Title;
  end;
  ANew := string(FRenameEditor.Content);
  if AMove then
  begin
    if ANew = ACur then
    begin
      ExitPickerSubmodal(True);
      Exit;
    end;
    if ANew = '' then
      Exit;
  end
  else
  begin
    if ANew = '' then
      Exit;
    if ANew = ACur then
    begin
      ExitPickerSubmodal(False);
      Exit;
    end;
  end;
  Result := True;
end;

{ K84：进入重命名子模态——编辑器预填选中项当前题（opencode DialogPrompt
  value=session()?.title 锚）；无回调能力或无效选中忽略 }
procedure TuiSession.BeginPickerRename;
begin
  EnterPickerSubmodal(False);
end;

procedure TuiSession.EndPickerRename;
begin
  ExitPickerSubmodal(False);
end;

{ K84：提交——空题温和拒（保持输入态不闪退）；回调 True 更新列表镜像
  即时可见 + 退出；False 瞬态提示保持模式可改后重试 }
procedure TuiSession.SubmitPickerRename;
var
  LNew, LCur: string;
  LTarget: Integer;
begin
  if not PreparePickerSubmit(False, LTarget, LCur, LNew) then
    Exit;
  if not FOnPickerRename(FRecentMetas[LTarget].Id, LNew) then
  begin
    FRenameFailHint := True;
    Exit;
  end;
  FRecentMetas[LTarget].Title := LNew;
  if (LTarget >= 0) and (LTarget < System.Length(FRecentLowerTitles)) then
    FRecentLowerTitles[LTarget] := LowerCase(LNew)
  else
    RebuildPickerLowerCache;
  ExitPickerSubmodal(False);
  RebuildPickerFilter;
  PickerEnsureVisible;
end;

{ K93：进入迁移子模态——预填选中项当前物理根（改尾即得目标域；
  opencode dialog-move-session 预填语义对应）；无能力或无效选中忽略 }
procedure TuiSession.BeginPickerMove;
begin
  EnterPickerSubmodal(True);
end;

procedure TuiSession.EndPickerMove;
begin
  ExitPickerSubmodal(True);
end;

{ K93：提交——dst 与当前 Root 相同 → 幂等温和退出零回调（域层同键幂等
  的 UI 镜像，防误删行）；空 dst 温和拒保持输入态；回调 True 行移出本桶
  镜像即时可见 + 退出；False 瞬态提示保持模式可改后重试 }
procedure TuiSession.SubmitPickerMove;
var
  LDst, LCur: string;
  LOutc: TSessionMoveOutcome;
  LI, LTarget: Integer;
begin
  if not PreparePickerSubmit(True, LTarget, LCur, LDst) then
    Exit;
  LOutc := FOnPickerMove(FRecentMetas[LTarget].Id,
    FRecentMetas[LTarget].WorkspaceKey, LDst, FMoveWithChanges);
  { B113：经 session 门面取迁移结果（实现节不直连 migration；等值比较，
    无拷贝，异常路径不变） }
  if LOutc = code888.session.smoFailed then
  begin
    FMoveFailHint := True;
    Exit;
  end
  else if LOutc = code888.session.smoMovedSourceDirty then
    SetCopyHint('moved · source cleanup failed');
  { smoMoved → 下方成功路径（镜像移除重过滤） }
  { 成功（含部分成功）：条目已迁出本桶——从镜像移除并重过滤（选择越界回落由
    RebuildPickerFilter 收敛） }
  for LI := LTarget to System.Length(FRecentMetas) - 2 do
  begin
    FRecentMetas[LI] := FRecentMetas[LI + 1];
    if (LI >= 0) and (LI + 1 < System.Length(FRecentLowerIds)) then
    begin
      FRecentLowerIds[LI] := FRecentLowerIds[LI + 1];
      FRecentLowerTitles[LI] := FRecentLowerTitles[LI + 1];
    end;
  end;
  System.SetLength(FRecentMetas, System.Length(FRecentMetas) - 1);
  if System.Length(FRecentLowerIds) = System.Length(FRecentMetas) + 1 then
  begin
    System.SetLength(FRecentLowerIds, System.Length(FRecentMetas));
    System.SetLength(FRecentLowerTitles, System.Length(FRecentMetas));
  end
  else
    RebuildPickerLowerCache;
  ExitPickerSubmodal(True);
  RebuildPickerFilter;
  PickerEnsureVisible;
end;

function TuiSession.PickerRenameText: string;
begin
  Result := PickerEditTextCommon;
end;

function TuiSession.PickerMoveText: string;
begin
  Result := PickerEditTextCommon;
end;

{ S33：重建候选（无效果；供 SetCompletionDirs/Sessions 注入后重算） }
procedure TuiSession.ComputeCompletion;
var
  LText, LFilter, LBase: string;
  LKind: TCompletionKind;
  LS, LL, LI, LSlash: Integer;
begin
  FCompletionOpen := False;
  FCompletionSel := 0;
  LText := FEditor.Content;
  if (LText = '') or FState.Composer.SlashMode then
    Exit;
  TuiCompletionToken(LText, System.Length(LText), LKind, LS, LL);
  if LL = 0 then
    Exit;
  case LKind of
    ckNone: ; { 空 token → 保持旧候选（下方 FCompletionOpen 照旧） }
    ckCommand:
      begin
        LFilter := System.Copy(LText, LS + 1, LL - 1);
        FCompletionEntries := TuiCompletionBuild(ckCommand, LFilter,
          TuiSlashCommands, Default(TSessionCompleteDirArray), FCompletionSessions);
      end;
    ckPath:
      begin
        { 目录基 = token 内最后一个 '/' 之前（含分隔符）；与缓存对比 }
        LSlash := 0;
        for LI := LS + LL - 1 downto LS do
          if LText[LI] = '/' then
          begin
            LSlash := LI;
            Break;
          end;
        LFilter := System.Copy(LText, LSlash + 1, LL - (LSlash - LS + 1));
        LBase := System.Copy(LText, LS, LSlash - LS + 1);
        { 基变化 → 重记 + 清空候选；等注入期间保持 pending（sent 不重置，
          避免每键重发 efNeedDirList） }
        if LBase <> FCompletionDirBase then
        begin
          FCompletionDirBase := LBase;
          FCompletionDirPending := True;
          FCompletionDirSent := False;
          FCompletionEntries := Default(TSessionCompletionArray);
        end
        else if FCompletionDirPending then
          FCompletionEntries := Default(TSessionCompletionArray)
        else
          FCompletionEntries := TuiCompletionBuild(ckPath, LFilter,
            Default(TSessionCommandMetaArray), FCompletionDirs, FCompletionSessions);
      end;
    ckSession:
      begin
        { 会话：阈值 ≥3 字符避免打字噪音；提示词（S34）：1 字意图词即可，
          命中才有候选（空态零噪音） }
        if LL < 3 then
        begin
          FCompletionEntries := TuiCompletionBuild(ckSession,
            System.Copy(LText, LS, LL), Default(TSessionCommandMetaArray),
            Default(TSessionCompleteDirArray), Default(TSessionCompleteEntryArray));
        end
        else
          FCompletionEntries := TuiCompletionBuild(ckSession,
            System.Copy(LText, LS, LL), Default(TSessionCommandMetaArray),
            Default(TSessionCompleteDirArray), FCompletionSessions);
      end;
  end;
  FCompletionOpen := System.Length(FCompletionEntries) > 0;
end;

{ S33：RefreshCompletion + 目录基待拉取且未发时发 efNeedDirList }
function TuiSession.RefreshCompletion(
  out AEffects: array of TTuiEffect): Integer;
begin
  Result := 0;
  ComputeCompletion;
  if FCompletionDirPending and (not FCompletionDirSent) then
  begin
    FCompletionDirSent := True;
    AEffects[0].Kind := efNeedDirList;
    AEffects[0].Payload := FCompletionDirBase;
    Result := 1;
  end;
end;

procedure TuiSession.CloseCompletion;
begin
  FCompletionOpen := False;
  FCompletionSel := 0;
end;

procedure TuiSession.CompletionSelNext;
begin
  if FCompletionOpen and (FCompletionSel < System.Length(FCompletionEntries) - 1) then
    Inc(FCompletionSel);
end;

procedure TuiSession.CompletionSelPrev;
begin
  if FCompletionOpen and (FCompletionSel > 0) then
    Dec(FCompletionSel);
end;

{ S33：补全选中项写回 editor（覆盖尾部 token；目录基保留） }
procedure TuiSession.ApplyCompletionSelected;
var
  LText, LNew: string;
  LKind: TCompletionKind;
  LS, LL: Integer;
  LNewCaret: Integer;
begin
  if not FCompletionOpen or
    (FCompletionSel >= System.Length(FCompletionEntries)) then
    Exit;
  LText := FEditor.Content;
  TuiCompletionToken(LText, System.Length(LText), LKind, LS, LL);
  if LL = 0 then
    Exit;
  TuiCompletionApply(LText, LS, LL, FCompletionEntries[FCompletionSel],
    LNew, LNewCaret);
  { 整文替换（单 undo：一次撤销回补全前；caret 在补全尾 = 文本尾） }
  FEditor.ReplaceContent(LNew, UTF8Length(LNew));
  SyncComposerFromEditor;
  CloseCompletion;
end;

{ S33：目录条目注入（桥 ListDir 回调）→ 重建候选 }
procedure TuiSession.SetCompletionDirs(const ABase: string;
  const ADirs: TSessionCompleteDirArray);
begin
  FCompletionDirBase := ABase;
  FCompletionDirPending := False;
  FCompletionDirSent := False;
  FCompletionDirs := ADirs;
  ComputeCompletion;
end;

{ S33：最近会话注入（桥 ListRecent 同源）→ 参与会话候选 }
procedure TuiSession.SetCompletionSessions(const ASessions: TSessionMetaArray);
var
  LI: Integer;
begin
  System.SetLength(FCompletionSessions, System.Length(ASessions));
  for LI := 0 to System.Length(ASessions) - 1 do
  begin
    FCompletionSessions[LI].Id := ASessions[LI].Id;
    FCompletionSessions[LI].Title := ASessions[LI].Title;
    FCompletionSessions[LI].MsgCount := ASessions[LI].MessageCount;
    FCompletionSessions[LI].UpdatedAt := ASessions[LI].UpdatedAt;
  end;
  ComputeCompletion;
end;

function TuiSession.CompletionOpen: Boolean;
begin
  Result := FCompletionOpen;
end;

function TuiSession.CompletionCandidates: TSessionCompletionArray;
begin
  Result := FCompletionEntries;
end;

{ 子树根定位（Nodes 下标；ModalRoot 匹配；-1 = 无） }
function TuiSession.ModalRootNode: Integer;
var
  LI: Integer;
begin
  Result := -1;
  for LI := 0 to System.Length(FTree.Nodes) - 1 do
    if (FTree.Nodes[LI].Kind = rkRoot) and
      (FTree.Nodes[LI].Id = FState.Modal.Root) then
      Exit(LI);
end;

{ S39/S44 模态动作数：无失败工具 → 尾部连续隐藏「locate ✗」；根数 <2 →
  再隐「diff」（动作栏无空洞；kModalActCount=7 全显） }
function TuiSession.ModalActCount: Integer;
begin
  Result := kModalActCount;
  if (FState.Modal.Root = '') or
    (FirstFailedTool(FTree, ModalRootNode) < 0) then
    Dec(Result);
  if FTree.RootCount < 2 then
    Dec(Result);
end;

{ S39 定位子树首个失败工具：关模态 + 滚动到失败工具块首行 }
procedure TuiSession.ModalJumpToFail(out AEffects: array of TTuiEffect);
var
  LNode: Integer;
  LRow: Int64;
begin
  LNode := FirstFailedTool(FTree, ModalRootNode);
  if LNode < 0 then
    Exit;
  LRow := FModel.BlockStartRow(FTree.Nodes[LNode].BlockFirst);
  ApplyMsg(TuiMsgSimple(taModalClose), AEffects);
  ApplyMsg(TuiMsgScrollToRow(LRow), AEffects);
end;

{ S43 按当前查询重建命中缓存（查询/根变更后调用；无效根 → 清空） }
procedure TuiSession.RebuildModalSearchHits;
var
  LRoot: Integer;
begin
  LRoot := ModalRootNode;
  if LRoot < 0 then
  begin
    System.SetLength(FModalSearchHits, 0);
    Exit;
  end;
  System.SetLength(FModalSearchHits, FTree.NodeCount);
  System.SetLength(FModalSearchHits,
    TuiSearchTree(FTree, LRoot, FState.Modal.Search, FModalSearchHits));
end;

{ S43 命中总数（缓存；测试/渲染计数） }
function TuiSession.ModalSearchCount: Integer;
begin
  Result := System.Length(FModalSearchHits);
end;

{ S43 命中下标拷贝（测试镜像；返回命中总数） }
function TuiSession.ModalSearchHits(out V: array of Integer): Integer;
var
  LI: Integer;
begin
  for LI := 0 to System.Length(FModalSearchHits) - 1 do
    if LI < System.Length(V) then
      V[LI] := FModalSearchHits[LI];
  Result := System.Length(FModalSearchHits);
end;

{ S43 选中索引 getter（测试） }
function TuiSession.ModalSearchSelIndex: Integer;
begin
  Result := FState.Modal.SearchSel;
end;

{ S43 搜索跳转（单键原子，同构 ModalJumpToFail）：复位搜索态 → 关模态 → 滚动到
  命中节点块首行；零命中/空查询/游标越界 → no-op（零 effect） }
procedure TuiSession.ModalSearchJump(out AEffects: array of TTuiEffect);
var
  LHitN, LSel, LNode: Integer;
  LRow: Int64;
begin
  LHitN := System.Length(FModalSearchHits);
  if LHitN = 0 then
    Exit;
  LSel := FState.Modal.SearchSel;
  if LSel < 0 then
    LSel := 0
  else if LSel >= LHitN then
    LSel := LHitN - 1;
  LNode := FModalSearchHits[LSel];
  LRow := FModel.BlockStartRow(FTree.Nodes[LNode].BlockFirst);
  FState.Modal.Search := '';
  FState.Modal.SearchSel := 0;
  FState.Modal.SearchOpen := False;
  FState.Modal.Sel := kModalActSearch;
  ApplyMsg(TuiMsgSimple(taModalClose), AEffects);
  ApplyMsg(TuiMsgScrollToRow(LRow), AEffects);
end;

{ S44 重建对比候选根 = RootIndex 剔除当前根（块序）；无有效根/至多 1 根 → 清空。
  初始选中 = 当前根在 RootIndex 中的前一根（无 → 首候选 0），并 clamp 到候选尾；
  ModalDiffSel 唯一真源是本过程（reducer 只设兜底 0） }
procedure TuiSession.RebuildDiffCandidates;
var
  LRoot, LI, LT: Integer;
begin
  LRoot := ModalRootNode;
  if LRoot < 0 then
  begin
    System.SetLength(FModalDiffCands, 0);
    FState.Modal.DiffSel := 0;
    Exit;
  end;
  System.SetLength(FModalDiffCands, FTree.RootCount - 1);
  LT := 0;
  for LI := 0 to System.Length(FTree.RootIndex) - 1 do
    if FTree.RootIndex[LI] <> LRoot then
    begin
      FModalDiffCands[LT] := FTree.RootIndex[LI];
      Inc(LT);
    end;
  FState.Modal.DiffSel := 0;
  for LI := 0 to System.Length(FTree.RootIndex) - 1 do
    if FTree.RootIndex[LI] = LRoot then
    begin
      if LI > 0 then
        FState.Modal.DiffSel := LI - 1;
      Break;
    end;
  if FState.Modal.DiffSel >= LT then
    FState.Modal.DiffSel := 0;
end;

{ S44 按候选选中算一次差异并进结果区：空候选/游标越界 → no-op 留在 picker；
  结果区记录选中回 0 }
procedure TuiSession.RebuildDiffTarget;
var
  LTarget: Integer;
begin
  if System.Length(FModalDiffCands) = 0 then
    Exit;
  LTarget := FState.Modal.DiffSel;
  if (LTarget < 0) or (LTarget >= System.Length(FModalDiffCands)) then
    Exit;
  System.SetLength(FModalDiffItems, FTree.NodeCount);
  FModalDiffStats := TuiDiffSubtree(FTree, ModalRootNode,
    FModalDiffCands[LTarget], FModalDiffItems);
  System.SetLength(FModalDiffItems, FModalDiffStats.Total);
  FState.Modal.DiffResult := True;
  FState.Modal.DiffResSel := 0;
end;

{ S44 对比跳转（同构 ModalSearchJump）：结果区选中差异步对应节点 → 复位对比态 →
  关模态 → 滚动到该节点块首行；无记录或无差异（全同）→ no-op（零 effect） }
procedure TuiSession.ModalDiffJump(out AEffects: array of TTuiEffect);
var
  LItemN, LSel, LNode: Integer;
  LRow: Int64;
begin
  LItemN := System.Length(FModalDiffItems);
  if LItemN = 0 then
    Exit;
  if (FModalDiffStats.Dropped = 0) and (FModalDiffStats.Added = 0) then
    Exit;
  LSel := FState.Modal.DiffResSel;
  if LSel < 0 then
    LSel := 0
  else if LSel >= LItemN then
    LSel := LItemN - 1;
  LNode := FModalDiffItems[LSel].Node;
  LRow := FModel.BlockStartRow(FTree.Nodes[LNode].BlockFirst);
  FState.Modal.DiffOpen := False;
  FState.Modal.DiffResult := False;
  FState.Modal.DiffSel := 0;
  FState.Modal.DiffResSel := 0;
  FState.Modal.Sel := kModalActDiff;
  System.SetLength(FModalDiffCands, 0);
  System.SetLength(FModalDiffItems, 0);
  ApplyMsg(TuiMsgSimple(taModalClose), AEffects);
  ApplyMsg(TuiMsgScrollToRow(LRow), AEffects);
end;

{ S44 候选数/候选拷贝/选中 getters（测试镜像；候选个数即长度） }
function TuiSession.ModalDiffCandidateCount: Integer;
begin
  Result := System.Length(FModalDiffCands);
end;

function TuiSession.ModalDiffCandidates(out V: array of Integer): Integer;
var
  LI: Integer;
begin
  for LI := 0 to System.Length(FModalDiffCands) - 1 do
    if LI < System.Length(V) then
      V[LI] := FModalDiffCands[LI];
  Result := System.Length(FModalDiffCands);
end;

function TuiSession.ModalDiffSelIndex: Integer;
begin
  Result := FState.Modal.DiffSel;
end;

function TuiSession.ModalDiffItemCount: Integer;
begin
  Result := System.Length(FModalDiffItems);
end;

function TuiSession.ModalDiffStatsGetter: TSessionDiffStats;
begin
  Result := FModalDiffStats;
end;

function TuiSession.ModalDiffResSelIndex: Integer;
begin
  Result := FState.Modal.DiffResSel;
end;

{ S39 Alt+↑/↓ 根级树导航：以视口首行所在根为当前根，跳前一/后一根
  （边界不回绕；无根/越界 → 0） }
function TuiSession.NavigateRoot(ADelta: Integer;
  out AEffects: array of TTuiEffect): Integer;
var
  LCurBlock, LRootNode, LCurPos, LI, LTarget: Integer;
  LRow: Int64;
begin
  Result := 0;
  if FTree.RootCount = 0 then
    Exit;
  LCurBlock := BlockIndexAtRow0;
  if LCurBlock < 0 then
    Exit;
  LRootNode := FTree.RootOf(LCurBlock);
  if LRootNode < 0 then
    Exit;
  LCurPos := -1;
  for LI := 0 to FTree.RootCount - 1 do
    if FTree.RootIndex[LI] = LRootNode then
    begin
      LCurPos := LI;
      Break;
    end;
  if LCurPos < 0 then
    Exit;
  LTarget := LCurPos + ADelta;
  if (LTarget < 0) or (LTarget >= FTree.RootCount) then
    Exit;
  LRow := FModel.BlockStartRow(
    FTree.Nodes[FTree.RootIndex[LTarget]].BlockFirst);
  { B3a 附带：如实返回出队数（taScrollToRow 纯状态零 effect；此前硬编码 1
    致 loop 消费未填充 Fx——Alt+↑ 真机 EAccessViolation，门禁侥幸放行） }
  Result := ApplyMsg(TuiMsgScrollToRow(LRow), AEffects);
end;

{ 块 → 拼接其所有逻辑行（行间 #10） }
procedure LAppendBlockLines(var AText: AnsiString; const ABlock: TSessionBlock);
var
  LI: Integer;
begin
  for LI := 0 to System.Length(ABlock.Lines) - 1 do
  begin
    if AText <> '' then
      AText := AText + #10;
    AText := AText + ABlock.Lines[LI].Chars;
  end;
end;

function TuiSession.ModalCopyPayload: AnsiString;
var
  LRoot, LSub: Integer;
  LNodes: array of Integer;
  LI, LK: Integer;
begin
  Result := '';
  LRoot := ModalRootNode;
  if LRoot < 0 then
    Exit;
  SetLength(LNodes, FTree.NodeCount);
  LSub := FTree.SubtreeOf(LRoot, LNodes);
  for LI := 0 to LSub - 1 do
    for LK := FTree.Nodes[LNodes[LI]].BlockFirst to
      FTree.Nodes[LNodes[LI]].BlockLast do
      LAppendBlockLines(Result, FModel.BlockAt(LK));
end;

function TuiSession.ModalExportPayload: AnsiString;
var
  LNodes: array of Integer;
  LSub, LI, LK: Integer;
  LBlock: TSessionBlock;
  LOpen: Boolean;
  LRoot: Integer;
  LTool: string;
begin
  Result := '';
  LRoot := ModalRootNode;
  if LRoot < 0 then
    Exit;
  SetLength(LNodes, FTree.NodeCount);
  LSub := FTree.SubtreeOf(LRoot, LNodes);
  LOpen := False;
  for LI := 0 to LSub - 1 do
    for LK := FTree.Nodes[LNodes[LI]].BlockFirst to
      FTree.Nodes[LNodes[LI]].BlockLast do
    begin
      LBlock := FModel.BlockAt(LK);
      case LBlock.Kind of
        sbUser:
          begin
            if Result <> '' then
              Result := Result + #10#10;
            Result := Result + '# 对话';
            LAppendBlockLines(Result, LBlock);
          end;
        sbToolCall:
          begin
            { TREE§8.1：围栏语言标记复用语法引擎检测（UX §2.2）——调用块名
              在 Title、结果块配对名在 ToolName（D5）；未知工具落空围栏，
              不写假标记。输出标记恒可被 DetectFenceLanguage 回认
              （shell/diff/json/yaml/pascal/python）。 }
            if Result <> '' then
              Result := Result + #10#10;
            LTool := LBlock.ToolName;
            if LTool = '' then
              LTool := LBlock.Title;
            Result := Result + '```' + LangName(DetectLanguageByTool(LTool, ''));
            LOpen := True;
          end;
        sbToolResult:
          begin
            LAppendBlockLines(Result, LBlock);
            if LOpen then
            begin
              Result := Result + #10 + '```';
              LOpen := False;
            end;
          end;
        else
          begin
            if LBlock.IsThink or (LBlock.Title = 'thinking') then
            begin
              if Result <> '' then
                Result := Result + #10#10;
              Result := Result + '### 思考';
            end
            else if Result <> '' then
              Result := Result + #10;
            LAppendBlockLines(Result, LBlock);
          end;
      end;
    end;
  if LOpen then
    Result := Result + #10 + '```';
end;

{ 刀 48：单源转发（实现见 code888.tui.session.clipboard）。 }
function TuiClipboardEligible(AMethod: TClipboardMethod; const AText: string): Boolean;
begin
  Result := code888.tui.session.clipboard.TuiClipboardEligible(AMethod, AText);
end;

{ 刀 50：单源转发（实现见 code888.tui.session.clipboard）。 }
function TuiCopyHintText(const AMethod: TClipboardMethod; const AText: string;
  const AEligible, ADelivered: Boolean): string;
begin
  Result := code888.tui.session.clipboard.TuiCopyHintText(AMethod, AText, AEligible, ADelivered);
end;

{ 刀 50：hint 写入——新替旧（同 grok show_toast），过期时刻 = NowSeconds
  时钟 + kCopyHintSeconds。 }
procedure TuiSession.SetCopyHint(const AHint: string);
begin
  FCopyHint := AHint;
  FCopyHintUntil := FNowSeconds + kCopyHintSeconds;
end;

{ 刀 50：hint 过期翻转——恰到期清空并返回 True 一次（loop 置重渲）。
  判定单源见 session.state（SessionHintExpired）。 }
function TuiSession.AdvanceCopyHint(ANowSec: Double): Boolean;
begin
  Result := SessionHintExpired(FCopyHint, ANowSec, FCopyHintUntil);
  if Result then
    FCopyHint := '';
end;

{ 刀 53：单源转发（实现见 code888.tui.session.clipboard）。 }
function TuiBuildClipboard(AMethod: TClipboardMethod;
  ATmuxPassthrough: Boolean): TClipboard;
begin
  Result := code888.tui.session.clipboard.TuiBuildClipboard(AMethod, ATmuxPassthrough);
end;

{ 统一复制出口：载荷不合格（空 / cmNone / cmOSC52 超 kOsc52MaxBytes）→
  早退（刀 50：非静默面出取消/上限 hint）；测试钩子 → 捕获；否则 core
  TClipboard——返回值映射三态反馈（grok ClipboardDelivery 语义） }
procedure TuiSession.CopyToClipboard(const AText: string);
var
  LCB: TClipboard;
  LOk: Boolean;
begin
  if not TuiClipboardEligible(FClipboard, AText) then
  begin
    SetCopyHint(TuiCopyHintText(FClipboard, AText, False, False));
    Exit;
  end;
  if FCopySink <> nil then
  begin
    FCopySink(AText);
    SetCopyHint(TuiCopyHintText(FClipboard, AText, True, True));
    Exit;
  end;
  LCB := TuiBuildClipboard(FClipboard, FClipboardTmux);
  LOk := LCB.Copy(AText);
  SetCopyHint(TuiCopyHintText(FClipboard, AText, True, LOk));
end;

{ 刀 48：剪贴板设置注入（发布层 config 消费；csAuto 探测——core Detect：
  TERM_PROGRAM/TERM 判 OSC52 支持（iTerm/kitty/alacritty/WezTerm/tmux/screen），
  否则 wl-copy/xclip/xsel/pbcopy 管道；探测失败 → cmNone 静默） }
procedure TuiSession.ApplyClipboard(const ASetting: TClipboardSetting);
begin
  { 单源委托（实现见 code888.tui.session.clipboard）：一次 Detect，
    零拷贝 out 参数，无资源持有。 }
  code888.tui.session.clipboard.TuiResolveClipboardSetting(ASetting,
    FClipboard, FClipboardTmux);
end;

{ 拷贝动作：载荷 → TClipboard（cmNone 忽略） }
procedure TuiSession.ModalCopy;
begin
  CopyToClipboard(ModalCopyPayload);
end;

{ 导出动作：Markdown → TClipboard（文件写待 D27/core.io） }
procedure TuiSession.ModalExport;
begin
  CopyToClipboard(ModalExportPayload);
end;

{ 刀 37：mermaid 源码拷贝——affordance 单击命中 → 统一复制出口 }
procedure TuiSession.ModalCopyMermaid;
begin
  CopyToClipboard(FModalMermaidSource);
end;

{ 刀 37：mermaid affordance 命中源码（'' = 未命中；测试/复制共用） }
function TuiSession.MermaidCopyPayload: string;
begin
  Result := FModalMermaidSource;
end;

{ 刀 47：mermaid 节点标签拷贝——节点盒单击命中 → 统一复制出口 }
procedure TuiSession.ModalCopyNode;
begin
  CopyToClipboard(FModalNodeLabel);
end;

{ 刀 47：mermaid 节点单击命中的标签（'' = 未命中；测试/复制共用） }
function TuiSession.NodeCopyPayload: string;
begin
  Result := FModalNodeLabel;
end;

{ 刀 47：整图折叠切换——源 ∈ 折叠 key 集 → 展开（移除），否则折叠（加入）。
  key = 内容指纹（fence 体源码）：重投影/追加/压缩后同图同态，不随块索引
  漂移；同内容多图联动折叠（可接受）。变更注入 model 重投影（折叠 → art
  换摘要行 + NodeHits 清空，展开恢复）。 }
procedure TuiSession.ToggleMermaidFold(const ASource: string);
var
  L: array of string;
  I: Integer;
  LFound: Boolean;
begin
  if ASource = '' then
    Exit;
  { 命中查询委托 mermaid facet（const 开放数组零拷贝）；变更仍由持有者执行。 }
  LFound := code888.tui.session.mermaid.TuiMermaidFoldContains(
    FState.Mermaid.FoldKeys, ASource);
  if LFound then
  begin
    for I := 0 to System.Length(FState.Mermaid.FoldKeys) - 1 do
      if FState.Mermaid.FoldKeys[I] = ASource then
      begin
        L := FState.Mermaid.FoldKeys;
        System.Delete(L, I, 1);
        FState.Mermaid.FoldKeys := L;
        Break;
      end;
  end
  else
  begin
    System.SetLength(FState.Mermaid.FoldKeys,
      System.Length(FState.Mermaid.FoldKeys) + 1);
    FState.Mermaid.FoldKeys[System.Length(FState.Mermaid.FoldKeys) - 1] :=
      ASource;
  end;
  FModel.SetMermaidFoldKeys(FState.Mermaid.FoldKeys);
end;

function TuiSession.ApplyEvent(const AEv: TKeyEvent;
  out AEffects: array of TTuiEffect): Integer;
var
  LAction: TTuiAction;
  LArg: Int64;
  LArgStr: string;
  LHandled: Boolean;
  LSel: string;
begin
  { B3a confirm 模态：worker 阻塞待应答。y/Y/Enter 批准，n/N/Esc 拒绝；
    其余键忽略；Ctrl 组合穿透下方原有键路（Ctrl+C → taCancel → 桥
    deny 待决 + 中断 turn，不在此吞键） }
  if FConfirmOpen and not (kmCtrl in AEv.Modifiers) then
  begin
    { B69：拒绝理由输入态（n 进入；字符累积/退格删/Enter 提交/Esc 空拒绝） }
    if FConfirmFeedbackMode then
    begin
      case AEv.Code of
        kcChar:
          begin
            { S43 搜索框同构：可显示字符 UTF-8 累积，200 字节 cap }
            if AEv.Ch >= 32 then
            begin
              if System.Length(FConfirmFeedback) < kConfirmFeedbackMax then
                FConfirmFeedback := FConfirmFeedback +
                  UTF8EncodeToStr(AEv.Ch);
            end;
            Exit(0);
          end;
        kcBackspace:
          begin
            if System.Length(FConfirmFeedback) > 0 then
              FConfirmFeedback := System.Copy(FConfirmFeedback, 1,
                System.Length(FConfirmFeedback) - 1);
            Exit(0);
          end;
        kcEnter:
          Exit(SubmitConfirmDeny(AEffects));
        kcEsc:
          begin
            FConfirmFeedback := '';
            Exit(EmitConfirmAnswer(False, AEffects));
          end;
      else
        Exit(0);
      end;
    end;
    case AEv.Code of
      kcChar:
        if (AEv.Ch = Ord('y')) or (AEv.Ch = Ord('Y')) then
          Exit(EmitConfirmAnswer(True, AEffects))
        else if (AEv.Ch = Ord('n')) or (AEv.Ch = Ord('N')) then
        begin
          FConfirmFeedbackMode := True;
          FConfirmFeedback := '';
          Exit(0);
        end
        else
          Exit(0);
      kcEnter:
        Exit(EmitConfirmAnswer(True, AEffects));
      kcEsc:
        Exit(EmitConfirmAnswer(False, AEffects));
    else
      Exit(0);
    end;
  end;
  { Wave 4 刀 13：复核 overlay 开时独占键路（y/s/n/Esc + j/k/space；
    其余忽略；Esc=abort 经 ReviewKey 产决策 effect） }
  if FReview.Open then
  begin
    Result := 0;
    case AEv.Code of
      kcUp:
        Exit(ReviewKeyEvent(rkUp, AEffects));
      kcDown:
        Exit(ReviewKeyEvent(rkDown, AEffects));
      kcTab:
        Exit(ReviewKeyEvent(rkToggle, AEffects));
      kcEsc:
        Exit(ReviewKeyEvent(rkAbort, AEffects));
      kcChar:
        if (AEv.Ch = Ord('j')) or (AEv.Ch = Ord('J')) then
          Exit(ReviewKeyEvent(rkDown, AEffects))
        else if (AEv.Ch = Ord('k')) or (AEv.Ch = Ord('K')) then
          Exit(ReviewKeyEvent(rkUp, AEffects))
        else if AEv.Ch = 32 then
          Exit(ReviewKeyEvent(rkToggle, AEffects))
        else if (AEv.Ch = Ord('y')) or (AEv.Ch = Ord('Y')) then
          Exit(ReviewKeyEvent(rkAccept, AEffects))
        else if (AEv.Ch = Ord('s')) or (AEv.Ch = Ord('S')) then
          Exit(ReviewKeyEvent(rkSessionAccept, AEffects))
        else if (AEv.Ch = Ord('n')) or (AEv.Ch = Ord('N')) then
          Exit(ReviewKeyEvent(rkReject, AEffects))
        else
          Exit(0);
    else
      Exit(0);
    end;
  end;
  { S22 对话模态：↑↓ 选动作 / Enter 执行选中 / Esc 关闭（其余键忽略） }
  if FState.Modal.Root <> '' then
  begin
    { S43 搜索子模态：字符/退格/↑↓/Enter/Esc 全在子分支消费（对齐 S26 picker
      独占输入范式；不经 TuiMapKey、不新增全局键路径） }
    if FState.Modal.SearchOpen then
    begin
      case AEv.Code of
        kcChar:
          if AEv.Ch >= 32 then
          begin
            FState.Modal.Search := FState.Modal.Search +
              UTF8EncodeToStr(AEv.Ch);
            FState.Modal.SearchSel := 0;
            RebuildModalSearchHits;
          end
          else
            Exit(0);
        kcBackspace:
          if FState.Modal.Search <> '' then
          begin
            FState.Modal.Search := System.Copy(FState.Modal.Search, 1,
              System.Length(FState.Modal.Search) - 1);
            FState.Modal.SearchSel := 0;
            RebuildModalSearchHits;
          end
          else
            Exit(0);
        kcUp:
          if FState.Modal.SearchSel > 0 then
            Dec(FState.Modal.SearchSel)
          else
            Exit(0);
        kcDown:
          if FState.Modal.SearchSel < System.Length(FModalSearchHits) - 1 then
            Inc(FState.Modal.SearchSel)
          else
            Exit(0);
        kcEnter:
          ModalSearchJump(AEffects);
        kcEsc:
          begin
            { Esc 两段式第一段：关搜索回动作栏（选中落 search） }
            FState.Modal.Search := '';
            FState.Modal.SearchSel := 0;
            FState.Modal.SearchOpen := False;
            FState.Modal.Sel := kModalActSearch;
            System.SetLength(FModalSearchHits, 0);
          end;
      else
        Exit(0);
      end;
      Exit(0);
    end;
    { S44 对比子模态：两阶段——picker（↑↓ 选对比根 / Enter 算差异 / Esc 回动作栏）
      与 result（↑↓ 选差异步 / Enter 原子跳转 / Esc 回 picker；无差异 Enter no-op） }
    if FState.Modal.DiffOpen then
    begin
      if FState.Modal.DiffResult then
      begin
        case AEv.Code of
          kcUp:
            if FState.Modal.DiffResSel > 0 then
              Dec(FState.Modal.DiffResSel)
            else
              Exit(0);
          kcDown:
            if FState.Modal.DiffResSel < System.Length(FModalDiffItems) - 1 then
              Inc(FState.Modal.DiffResSel)
            else
              Exit(0);
          kcEnter:
            ModalDiffJump(AEffects);
          kcEsc:
            begin
              { Esc 两段式第二段：回 picker（可重选对比根） }
              FState.Modal.DiffResult := False;
              FState.Modal.DiffResSel := 0;
            end;
        else
          Exit(0);
        end;
      end
      else
      begin
        case AEv.Code of
          kcUp:
            if FState.Modal.DiffSel > 0 then
              Dec(FState.Modal.DiffSel)
            else
              Exit(0);
          kcDown:
            if FState.Modal.DiffSel < System.Length(FModalDiffCands) - 1 then
              Inc(FState.Modal.DiffSel)
            else
              Exit(0);
          kcEnter:
            RebuildDiffTarget;
          kcEsc:
            begin
              { Esc 两段式第一段：关对比回动作栏（选中落 diff） }
              FState.Modal.DiffOpen := False;
              FState.Modal.DiffResult := False;
              FState.Modal.DiffSel := 0;
              FState.Modal.DiffResSel := 0;
              FState.Modal.Sel := kModalActDiff;
              System.SetLength(FModalDiffCands, 0);
              System.SetLength(FModalDiffItems, 0);
            end;
        else
          Exit(0);
        end;
      end;
      Exit(0);
    end;
    case AEv.Code of
      kcUp: ApplyMsg(TuiMsgModalSelPrev(ModalActCount), AEffects);
      kcDown: ApplyMsg(TuiMsgModalSelNext(ModalActCount), AEffects);
      kcEnter: ApplyMsg(TuiMsgModalAction(FState.Modal.Sel), AEffects);
      kcEsc: ApplyMsg(TuiMsgSimple(taModalClose), AEffects);
    else
      Exit(0);
    end;
    Exit(0);
  end;
  { K84：重命名子模态键路——Esc 取消 / Enter 提交 / 其余全交编辑器
    （单行 Home/End/退格/undo 自理；Ctrl 组合忽略防误触全局语义） }
  if FRenameMode then
  begin
    case AEv.Code of
      kcEsc: EndPickerRename;
      kcEnter:
        begin
          FDeleteArmSel := -1;
          SubmitPickerRename;
        end;
      kcChar:
        if not (kmCtrl in AEv.Modifiers) then
          FRenameEditor.HandleKey(AEv);
      kcBackspace, kcHome, kcEnd, kcDelete, kcLeft, kcRight:
        FRenameEditor.HandleKey(AEv);
    else
      ; { 其余键交后续共享键路 }
    end;
    Exit(0);   { B3a 附带：纯编辑器/子模态状态，零 effect（此前谎报 1） }
  end;
  { K93：迁移子模态键路——与重命名同构（Esc 取消 / Enter 提交 / 其余全交
    编辑器）；模态互斥由键路顺序保证（rename 块先行吞键） }
  if FMoveMode then
  begin
    case AEv.Code of
      kcEsc: EndPickerMove;
      kcEnter:
        begin
          FDeleteArmSel := -1;
          SubmitPickerMove;
        end;
      kcChar:
        if (kmCtrl in AEv.Modifiers) and (AEv.Ch = Ord('t')) then
        begin
          FMoveWithChanges := not FMoveWithChanges;   { K99：随迁开关 }
        end
        else if not (kmCtrl in AEv.Modifiers) then
          FRenameEditor.HandleKey(AEv);
      kcBackspace, kcHome, kcEnd, kcDelete, kcLeft, kcRight:
        FRenameEditor.HandleKey(AEv);
    else
      ; { 其余键交后续共享键路 }
    end;
    Exit(0);   { B3a 附带：同上，零 effect }
  end;
  { S24 会话 picker：↑↓ 选会话 / Home/End 跳首尾（K62）/ Ctrl+D 两段式删除
    （K62，锚 opencode press-again-to-confirm）/ Enter 恢复选中 / Esc 关闭 }
  if FState.Recent.Open then
  begin
    { B3a 附带：先置零——backspace/过滤字符/无效 Enter/ Home/End 只改纯状态，
      零 effect；此前这些路径不置 Result（Home/End 谎报 1），loop 按未定义
      计数消费 Fx（与 S39 NavigateRoot 同类崩溃机制） }
    Result := 0;
    case AEv.Code of
      kcUp:
        begin
          FDeleteArmSel := -1;   { K62：移动解除武装 + 清瞬态提示 }
          FDeleteFailHint := False;
          Result := ApplyMsg(TuiMsgRecentSelPrev(
            System.Length(FRecentFiltered)), AEffects);
          PickerEnsureVisible;
          RefreshTranscriptPreview;
        end;
      kcDown:
        begin
          FDeleteArmSel := -1;
          FDeleteFailHint := False;
          Result := ApplyMsg(TuiMsgRecentSelNext(
            System.Length(FRecentFiltered)), AEffects);
          PickerEnsureVisible;
          RefreshTranscriptPreview;
        end;
      kcHome:
        begin
          FDeleteArmSel := -1;
          FState.Recent.Sel := 0;
          FRecentScrollTop := 0;   { Home 绝对回顶；纯状态，零 effect }
          RefreshTranscriptPreview;
        end;
      kcEnd:
        begin
          FDeleteArmSel := -1;
          FState.Recent.Sel := System.Length(FRecentFiltered) - 1;
          PickerEnsureVisible;   { 纯状态，零 effect }
          RefreshTranscriptPreview;
        end;
      kcEnter:
        if (FState.Recent.Sel >= 0) and
          (FState.Recent.Sel < System.Length(FRecentFiltered)) then
          Result := ApplyMsg(TuiMsgRecentAction(
            FRecentMetas[FRecentFiltered[FState.Recent.Sel]].Id), AEffects);
      kcEsc: Result := ApplyMsg(TuiMsgSimple(taRecentClose), AEffects);
      kcBackspace:
        begin
          { S26：删过滤尾字符；空串直接关闭 picker }
          if FState.Recent.Filter <> '' then
            FState.Recent.Filter := System.Copy(FState.Recent.Filter, 1,
              System.Length(FState.Recent.Filter) - 1);
          RebuildPickerFilter;
          RefreshTranscriptPreview;
        end;
      kcChar:
        begin
          if kmCtrl in AEv.Modifiers then
          begin
            { K62：Ctrl+D 两段式删除；K84：Ctrl+R 重命名子模态；
              K93：Ctrl+O 跨根迁移子模态（Ctrl+M 字节 13 与 Enter 同源
              物理不可达——core ParseSingleByte 10/13→kcEnter）；其余
              Ctrl 组合忽略（不进过滤串） }
            if AEv.Ch = Ord('d') then
              HandlePickerDelete
            else if AEv.Ch = Ord('r') then
              BeginPickerRename
            else if AEv.Ch = Ord('o') then
              BeginPickerMove;
          end
          else if AEv.Ch >= 32 then
          begin
            { S26：可打印字符 → 追加过滤串（空格保留；控制符忽略） }
            FState.Recent.Filter := FState.Recent.Filter +
              UTF8EncodeToStr(AEv.Ch);
            RebuildPickerFilter;
            RefreshTranscriptPreview;
          end;
        end;
    else
      Exit(0);
    end;
    Exit;
  end;
  { S38：slash 菜单态 ↑↓ 导航 / Enter 空 filter 执行选中（↑↓ 不抢滚动；
    有 filter 的 Enter 走 dispatch 整行语义；补全与菜单互斥故放前面） }
  if FState.Mode = tmSlashMenu then
  begin
    case AEv.Code of
      kcUp: Exit(ApplyMsg(TuiMsgSlashPrev(SlashMatchCount), AEffects));
      kcDown: Exit(ApplyMsg(TuiMsgSlashNext(SlashMatchCount), AEffects));
      { D36：slash 菜单为可消解模态，Esc 关闭（此前直落吞键） }
      kcEsc:
        begin
          FState.Composer.SlashMode := False;
          FState.Mode := tmNormal;
          Exit(0);
        end;
      kcEnter:
        if FState.Slash.Filter = '' then
        begin
          LSel := SlashSelName;
          if LSel <> '' then
            Exit(ApplyMsg(TuiMsgSlashCommand(LSel), AEffects));
        end;
    else
      ; { 其余键交补全/编辑器键路 }
    end;
  end;
  { S33：自动补全面板开时 ↑↓/Tab/Esc 先落面板（普通模式；须在 FEditor
    之前拦截——core IInputEditor 会吃掉方向键做行内移动） }
  if FCompletionOpen then
  begin
    case AEv.Code of
      kcUp:
        begin
          CompletionSelPrev;
          Exit(0);
        end;
      kcDown:
        begin
          CompletionSelNext;
          Exit(0);
        end;
      kcTab:
        begin
          ApplyCompletionSelected;
          Exit(0);
        end;
      kcEsc:
        begin
          CloseCompletion;
          Exit(0);
        end;
    else
      ; { 其余键交 todo/编辑器键路 }
    end;
  end;
  { B4 todo 子视图导航（S33 补全面板先例：特定面板上下文优先消费方向键）。
    svTodo + 空 composer + 无修饰键：↑↓ 移动选中，Home/End 选首尾；
    其余一律穿透（保打字/编辑器/全局滚动零回归）。纯状态，零 effect。 }
  if (FState.Subview = svTodo) and (FState.Composer.Input.Text = '') and
     (AEv.Modifiers = []) and
     (AEv.Code in [kcUp, kcDown, kcHome, kcEnd]) then
  begin
    case AEv.Code of
      kcUp: TodoSelMove(-1);
      kcDown: TodoSelMove(1);
      kcHome: TodoSelSet(0);
      kcEnd: TodoSelSet(MaxInt);
    else
      ; { 上方 in 谓词已限四键；其余不可达 }
    end;
    Exit(0);
  end;
  { S39：Alt+↑/↓ 根级树导航（用户消息根之间跳转；放补全面板之后——
    面板开时 ↑↓ 家族留给面板；editor/滚动分支之前——Alt 直达根导航，
    不落 core IInputEditor） }
  if (AEv.Code in [kcUp, kcDown]) and (kmAlt in AEv.Modifiers) then
  begin
    if AEv.Code = kcUp then
      Exit(NavigateRoot(-1, AEffects))
    else
      Exit(NavigateRoot(1, AEffects));
  end;
  { D3：Alt+Home/End → 首/末请求（S39 同带；绝对跳转经 JumpToRootPos，
    无根/单根 → 0 effect；不落 core 按键映射） }
  if (AEv.Code in [kcHome, kcEnd]) and (kmAlt in AEv.Modifiers) then
  begin
    if AEv.Code = kcHome then
      Exit(JumpToRootPos(0, AEffects))
    else
      Exit(JumpToRootPos(FTree.RootCount - 1, AEffects));
  end;
  { S38：composer 空时 ↑↓ 让位消息滚动（有内容 = 多行编辑光标优先，
    core IInputEditor 恒吃 ↑↓；此处先于 editor 拦截空输入态） }
  if (AEv.Code in [kcUp, kcDown]) and (FState.Composer.Input.Text = '') then
  begin
    if AEv.Code = kcUp then
      Exit(ApplyMsg(TuiMsgScrollBy(-1), AEffects))
    else
      Exit(ApplyMsg(TuiMsgScrollBy(1), AEffects));
  end;
  { S38+3：Ctrl+Home/Ctrl+End → 全局滚顶/滚底（消息阅读保留）；
    无修饰 Home/End 让位 core editor 行首/行尾（bash 惯例） }
  if (AEv.Code in [kcHome, kcEnd]) and (kmCtrl in AEv.Modifiers) then
  begin
    if AEv.Code = kcHome then
      Exit(ApplyMsg(TuiMsgSimple(taScrollTop), AEffects))
    else
      Exit(ApplyMsg(TuiMsgSimple(taScrollBottom), AEffects));
  end;
  { 刀 58：Ctrl+V 系统剪贴板位图直粘（终端不经 bracketed paste 传位图，
    由外部工具回退链读取）。无论有无图都吞键——无图时放行会让 'v'
    漏进 composer（锚 codex 对 ctrl+v 的拦截语义） }
  if (AEv.Code = kcChar) and (kmCtrl in AEv.Modifiers) and
     (AEv.Ch = Ord('v')) then
  begin
    TryPasteClipboardImage;
    Exit(0);
  end;
  { S19：composer 编辑键先交 core IInputEditor（字符/退格/移动/undo/redo/
    选区/Shift+Enter 换行）；仅无修饰 Enter 返回 False → 交给 dispatch 发送。
    S38+3: Home/End 亦在此让位（行首/行尾）；Ctrl 组合已在上方拦截 }
  if FEditor.HandleKey(AEv) then
  begin
    SyncComposerFromEditor;
    Exit(RefreshCompletion(AEffects));
  end;
  { S20：slash 模式 Tab = 补全选中命令名（全局 Tab 是切换子视图） }
  if (AEv.Code = kcTab) and FState.Composer.SlashMode then
  begin
    LSel := SlashSelName;
    if LSel <> '' then
      Exit(ApplyMsg(TuiMsgSlashTab(LSel), AEffects));
    Exit(0);
  end;
  { t17b 经 view 转接面映射（不直命名 TTuiInputMap 类型，不直调 input 叶单元）。 }
  LHandled := SessionViewMapKey(AEv, FViewH, FKeybinds, LAction, LArg, LArgStr);
  if not LHandled then
    Exit(0);
  Result := ApplyMsg(TuiMsgFromLegacy(LAction, LArg, LArgStr), AEffects);
end;

{ S19：editor 内容 → reducer 状态镜像（dispatch 只读 Text；slash 判定重建）。
  输入面见 code888.tui.session.input（SessionInputParseSlash 单源）。 }
procedure TuiSession.SyncComposerFromEditor;
var
  LText, LFilter: string;
begin
  LText := FEditor.Content;
  FState.Composer.Input.Text := LText;
  FState.Composer.Input.Cursor := System.Length(LText);
  if SessionInputParseSlash(LText, LFilter) then
  begin
    FState.Composer.SlashMode := True;
    CloseCompletion;             { S33：slash 菜单与补全面板互斥 }
    FState.Slash.Filter := LFilter;
    FState.Slash.Sel := 0;
    FState.Mode := tmSlashMenu;
    FState.Subview := svSlash;
  end
  else
  begin
    FState.Composer.SlashMode := False;
    FState.Slash.Filter := '';
    if FState.Mode = tmSlashMenu then
      FState.Mode := tmNormal;
    if FState.Subview = svSlash then
      FState.Subview := svComposer;
  end;
end;

function TuiSession.EditorContent: string;
begin
  Result := FEditor.Content;
end;

procedure TuiSession.PasteToComposer(const AText: string);
var
  LPath: string;
  LNext: Integer;
begin
  { core PasteText：单 undo 操作 + 行数裁剪；外源粘贴非打字，
    补全面板无刷新意义——静默关闭（同 S33 提交语义） }
  { 刀 57：整段粘贴为本地图片路径 → `[Image #N: path]` 占位符插入
    （锚 grok try_read_image_from_path）；存在性/大小校验 fail-soft，
    非图/不存在/超限按普通文本粘贴。序号 = composer 现有占位符数 + 1 }
  if SessionViewLooksLikeImagePath(AText, LPath)
     and FileExists(LPath)
     and (FileSize(LPath) <= SessionViewMaxImageBytes) then
  begin
    LNext := System.Length(SessionViewExtractPlaceholders(EditorContent)) + 1;
    FEditor.PasteText(SessionViewImagePlaceholder(LPath, LNext));
  end
  else
    FEditor.PasteText(AText);
  SyncComposerFromEditor;
  CloseCompletion;
end;

{ 刀 58：Ctrl+V 系统剪贴板位图 → 临时文件 → `[Image #N: path]` 占位符。
  链路：ReadClipboardImageBytes（外部工具回退链/门测注入）→ 魔数判定 mime
  → GetTempDir/code888-paste/paste-N.ext（首空槽，不覆盖）→ 占位符插入。
  无图/非图/超限/落盘失败一律静默（锚 codex clipboard_paste.rs——
  剪贴板无图空失败，不抛不重试；超限提前拒，避免占位符发送时才被剥） }
procedure TuiSession.TryPasteClipboardImage;
const
  kPasteDir = 'code888-paste';
var
  LBytes: TBytes;
  LMime, LExt, LDir, LPath: string;
  LN, LNext: Integer;
begin
  LBytes := SessionViewReadClipboardImage;
  if System.Length(LBytes) = 0 then
    Exit;
  if Int64(System.Length(LBytes)) > SessionViewMaxImageBytes then
    Exit;
  LMime := SessionViewImageMimeOfBytes(LBytes);
  if LMime = '' then
    Exit;
  if LMime = 'image/jpeg' then
    LExt := '.jpg'
  else if LMime = 'image/gif' then
    LExt := '.gif'
  else if LMime = 'image/webp' then
    LExt := '.webp'
  else
    LExt := '.png';
  try
    LDir := PathJoin2(GetTempDir, kPasteDir);
    if not Exists(LDir) then
      MkdirAll(LDir);
    LN := 1;
    while Exists(PathJoin2(LDir, 'paste-' + IntToStr(LN) + LExt)) do
      Inc(LN);
    LPath := PathJoin2(LDir, 'paste-' + IntToStr(LN) + LExt);
    WriteFile(LPath, LBytes);
  except
    on E: ECore do
      Exit;   { 目录/落盘故障 fail-soft：无占位符、无异常上抛 }
  end;
  { 序号 = composer 现有占位符数 + 1（同刀 57 路径粘贴语义；t17b 经 view 转接面） }
  LNext := System.Length(SessionViewExtractPlaceholders(EditorContent)) + 1;
  FEditor.PasteText(SessionViewImagePlaceholder(LPath, LNext));
  SyncComposerFromEditor;
  CloseCompletion;
end;

function TuiSession.ScanLinks(var ABuf: TBuffer; const ATheme: TSessionTheme;
  const ARoot, AHome: string; out AOverlay: TTuiLinkOverlay): Integer;
begin
  { t17b 经 view 转接面（零拷贝扫描封装内聚于 facet；loop 零额外拷贝）。 }
  Result := SessionViewScanLinks(ABuf, ATheme, ARoot, AHome,
    HoverBufferRow, HoverBufferCol, AOverlay);
  SetLinkSpans(AOverlay);
end;

function TuiSession.ApplyAction(AAction: TTuiAction; AArg: Int64;
  const AArgStr: string; out AEffects: array of TTuiEffect): Integer; deprecated 'use ApplyMsg with TTuiMsg';
begin
  { COMPAT(t17a)：旧弱类型入口一版转发（deprecated；经 Msg 规范路）。
    会话内真路为 ApplyMsg；外部存量调用（loop/测试）逐批迁移，见 t18a。 }
  Result := ApplyMsg(TuiMsgFromLegacy(AAction, AArg, AArgStr), AEffects);
end;

{ t17a 输入面委托（编辑三件套直达 core editor；True=已消费）。
  AText 为 Msg.Text 引用零拷；逐码点插入（多串直达同旧路）。 }
procedure TuiSession.DispatchMsgToEditor(const AMsg: TTuiMsg;
  out AEffects: array of TTuiEffect; out AHandled: Boolean);
var
  LI: Integer;
begin
  AHandled := False;
  case AMsg.Action of
    taTypeChar:
      begin
        LI := 0;
        while LI < UTF8Length(AMsg.Text) do
        begin
          FEditor.InsertChar(UTF8CodePointAt(AMsg.Text, LI));
          Inc(LI);
        end;
        SyncComposerFromEditor;
        RefreshCompletion(AEffects);
        AHandled := True;
      end;
    taBackspace:
      begin
        FEditor.DeleteBackward;
        SyncComposerFromEditor;
        RefreshCompletion(AEffects);
        AHandled := True;
      end;
    taComposerMove:
      begin
        if AMsg.Arg < 0 then
          FEditor.MoveLeft
        else
          FEditor.MoveRight;
        SyncComposerFromEditor;
        RefreshCompletion(AEffects);
        AHandled := True;
      end;
  end;
end;

function TuiSession.ApplyMsg(const AMsg: TTuiMsg;
  out AEffects: array of TTuiEffect): Integer;
var
  LI: Integer;
  LNowSec: Double;
  LHandled: Boolean;
begin
  { 刀 20：滚动输入流时间注入——动画开启传渲染时钟（进流分帧）；
    关闭 → -1 立即模式（滚动瞬移，对齐历史语义） }
  LNowSec := -1;
  if FAnimEnabled then
    LNowSec := FNowSeconds;
  { t17a 输入面：编辑三件套经 session.input 分类直达 core editor（零回归） }
  if SessionInputIsEditAction(AMsg.Action) then
  begin
    DispatchMsgToEditor(AMsg, AEffects, LHandled);
    if LHandled then
      Exit(0);
  end;
  { S19：slash 状态由 SyncComposerFromEditor 统一重建；dispatch 类不 sync
    （dispatch 内部管理 slash 状态，sync 会把退出/清空还原） }
  case AMsg.Action of
    taEnter:
      begin
        Result := TuiDispatchMsg(FState, AMsg, AEffects, LNowSec);
        { 发送后 dispatch 清空镜像 → 同步清空 editor }
        if FState.Composer.Input.Text = '' then
          FEditor.Clear;
        CloseCompletion;          { S33：提交即静默清面板 }
      end;
    taSlashCommand:
      begin
        { S38：slash 命令执行 → dispatch 清空镜像，editor 必须同步清空
          （否则残留 '/' 使下次菜单输入成 '//quit' 无法解析——S38 实测）；
          optimize 除外——S33b 契约：参数 = 被优化原文，回填前保留
          （失败保留原文 / 成功 undo 恢复原文） }
        Result := TuiDispatchMsg(FState, AMsg, AEffects, LNowSec);
        if (FState.Composer.Input.Text = '') and
          (TuiCommandParse(AMsg.Text) <> tcOptimize) then
          FEditor.Clear;
      end;
    taModalAction:
      begin
        { S22 模态动作：拷贝/导出 = IO 载荷；S39 定位失败 = 关模态+跳转；
          折叠/关闭交 dispatch 纯状态。
          B3a 附带：全分支出队计数如实（此前 Copy/Export/Search/Diff/
          JumpFail 不置 Result，调用方面对未定义计数值；dispatch 层对
          Copy/Export 早有 Exit(0) 约定，此处对齐） }
        case AMsg.Arg of
          kModalActCopy:
            begin
              ModalCopy;
              Result := 0;
            end;
          kModalActExport:
            begin
              ModalExport;
              Result := 0;
            end;
          kModalActSearch:
            Result := TuiDispatchMsg(FState, AMsg, AEffects, LNowSec);
          kModalActJumpFail:
            begin
              ModalJumpToFail(AEffects);
              Result := 0;
            end;
          kModalActDiff:
            begin
              { S44：开对比子模态并重建候选（dispatch 清搜索态；候选重建是
                 ModalDiffSel 唯一真源——reducer 只设兜底 0） }
              Result := TuiDispatchMsg(FState, AMsg, AEffects, LNowSec);
              RebuildDiffCandidates;
            end;
        else
          Result := TuiDispatchMsg(FState, AMsg, AEffects, LNowSec);
        end;
      end;
    taSlashTab:
      begin
        { 补全 filter 后回写 editor（dispatch 只管状态镜像；editor 是唯一
          输入真源，ApplyEvent 的 slash Tab 分支传选中名进来） }
        Result := TuiDispatchMsg(FState, AMsg, AEffects, LNowSec);
        FEditor.Clear;
        LI := 0;
        while LI < UTF8Length('/' + FState.Slash.Filter) do
        begin
          FEditor.InsertChar(UTF8CodePointAt('/' + FState.Slash.Filter, LI));
          Inc(LI);
        end;
        SyncComposerFromEditor;
      end;
    else
      Result := TuiDispatchMsg(FState, AMsg, AEffects, LNowSec);
  end;
end;

{ D3：根终态单源（请求窗 span 与导航环共用；子树失败 > 节点失败 >
  尾根进行中 > Done——根节点 Failed 永假（树只标 rkTool），子树扫描为准，
  与 Summary 的 FailedTools 同源；每帧 O(节点)，Summary 同量级） }
function TuiSession.RootReqState(ARootNode, ALastRoot: Integer): TSessionReqState;
begin
  if (FTree.Nodes[ARootNode].Failed) or
    (FirstFailedTool(FTree, ARootNode) >= 0) then
    Exit(rsFailed);
  if (ARootNode = ALastRoot) and TuiTurnActive(FState.Status.State) then
    Exit(rsActive);
  Result := rsDone;
end;

{ D3：本帧导航环状态（Render 中滚动区尺寸落定后、RenderViewport 前调用；
  行号跳转时实时解析，不滞留行号——流式尾重投影只增不移，根序稳定） }
procedure TuiSession.UpdateNavRing(const ALayout: TSessionLayout);
var
  LStates: array of TSessionReqState;
  LK, LLastRoot, LCurBlock, LRootNode, LCurPos, LI: Integer;
begin
  FNavVisible := False;
  FNavTicks := nil;
  FNavCurrent := -1;
  { 终态缓存先行（span 循环同读，与环显隐无关） }
  LLastRoot := -1;
  for LK := 0 to System.Length(FTree.Nodes) - 1 do
    if FTree.Nodes[LK].Kind = rkRoot then
      LLastRoot := LK;
  System.SetLength(FRootStates, System.Length(FTree.Nodes));
  for LK := 0 to System.Length(FTree.Nodes) - 1 do
    if FTree.Nodes[LK].Kind = rkRoot then
      FRootStates[LK] := RootReqState(LK, LLastRoot)
    else
      FRootStates[LK] := rsDone;
  if (FTree.RootCount < 2) or (ALayout.Scrollback.Width < 16) or
    (ALayout.Scrollback.Height < 8) then
  begin
    FHoverNav := -1;
    if FNavWasVisible then
      FRenderer.ClearCache;
    FNavWasVisible := False;
    Exit;
  end;
  System.SetLength(LStates, FTree.RootCount);
  for LI := 0 to FTree.RootCount - 1 do
    LStates[LI] := FRootStates[FTree.RootIndex[LI]];
  FNavTicks := BuildNavTicks(FTree.RootCount, LStates);
  LCurBlock := BlockIndexAtRow0;
  if LCurBlock >= 0 then
  begin
    LRootNode := FTree.RootOf(LCurBlock);
    LCurPos := -1;
    for LI := 0 to FTree.RootCount - 1 do
      if FTree.RootIndex[LI] = LRootNode then
      begin
        LCurPos := LI;
        Break;
      end;
    for LI := 0 to System.Length(FNavTicks) - 1 do
      if (LCurPos >= FNavTicks[LI].FirstPos) and
        (LCurPos <= FNavTicks[LI].LastPos) then
      begin
        FNavCurrent := LI;
        Break;
      end;
  end;
  FNavRect := TRect.Make(
    ALayout.Scrollback.X + ALayout.Scrollback.Width - kNavWidth - 1,
    ALayout.Scrollback.Height - kNavHeight - 1, kNavWidth, kNavHeight);
  FNavVisible := True;
  if not FNavWasVisible then
    FRenderer.ClearCache;
  FNavWasVisible := True;
end;

{ D3：环 overlay（Render + hover 高亮之后；12 tick 各 1 格，当前加粗） }
procedure TuiSession.PaintNavRing(ABuf: TBuffer; const ALayout: TSessionLayout);
var
  I, LDX, LDY: Integer;
  LGlyph: string;
  LStyle: TStyle;
begin
  if not FNavVisible then
    Exit;
  for I := 0 to System.Length(FNavTicks) - 1 do
  begin
    if not NavTickCell(I, System.Length(FNavTicks), LDX, LDY) then
      Continue;
    case FNavTicks[I].State of
      rsFailed:
        begin
          LGlyph := 'x';
          LStyle := StyleFg(FTheme.Err);
        end;
      rsActive:
        begin
          LGlyph := '*';
          LStyle := StyleFg(FTheme.Ok);
        end;
    else
      begin
        LGlyph := 'o';
        LStyle := StyleFg(FTheme.Dim);
      end;
    end;
    { D3 当前/hover 只加粗——字形永远代表终态（失败不被当前覆盖） }
    if (I = FNavCurrent) or (I = FHoverNav) then
      LStyle.AddMod := [mbBold];
    ABuf.SetString(FNavRect.X + LDX,
      ALayout.Scrollback.Y + FNavRect.Y + LDY, LGlyph, LStyle);
  end;
end;

{ D3：视口坐标 → tick（鼠标同系：X=buffer 列，Y=视口行；-1 未命中） }
function TuiSession.CircleTickAt(AX, AY: Integer): Integer;
begin
  Result := -1;
  if not FNavVisible then
    Exit;
  Result := NavTickAt(AX - FNavRect.X, AY - FNavRect.Y,
    System.Length(FNavTicks));
end;

{ D3：绝对跳根（NavigateRoot 同形：钳制 + BlockStartRow + 如实 effect 数；
  零块根（倒置区间）落其后内容行——与 Alt 导航一致） }
function TuiSession.JumpToRootPos(APos: Integer;
  out AEffects: array of TTuiEffect): Integer;
var
  LNode: Integer;
  LRow: Int64;
begin
  Result := 0;
  if FTree.RootCount = 0 then
    Exit;
  if APos < 0 then
    APos := 0;
  if APos >= FTree.RootCount then
    APos := FTree.RootCount - 1;
  LNode := FTree.RootIndex[APos];
  if (LNode < 0) or (LNode >= System.Length(FTree.Nodes)) then
    Exit;
  LRow := FModel.BlockStartRow(FTree.Nodes[LNode].BlockFirst);
  Result := ApplyMsg(TuiMsgScrollToRow(LRow), AEffects);
end;

procedure TuiSession.RenderViewport(ABuf: TBuffer; const ALayout: TSessionLayout);
var
  LFold: TSessionFoldOptions;
  LK: Integer;
  LLastRoot, LW: Integer;
  LSpans: array of TTreeFoldSpan;
  LRow0: Int64;
  LShort, LStep, LI: Integer;

  function LocFoldedRoot(const AId: string): Boolean;
  var
    FI: Integer;
  begin
    Result := False;
    for FI := 0 to System.Length(FState.Fold.Tree) - 1 do
      if FState.Fold.Tree[FI] = AId then
        Exit(True);
  end;

begin
  LFold := Default(TSessionFoldOptions);
  LFold.ToolResultRows := kFoldToolResultRows;
  LFold.GroupMax := kFoldGroupMax;
  LFold.Expanded := FState.Fold.Expanded;
  { S22 树级折叠 + S46 请求窗：全根 spans（折叠根走摘要行，既有路径；
    展开根走边框；零块根永不展框）。纯派生，不动模型。 }
  if System.Length(FTree.Nodes) > 0 then
  begin
    LSpans := nil;
    FChromeRows := 0;
    LLastRoot := -1;
    for LK := 0 to System.Length(FTree.Nodes) - 1 do
      if FTree.Nodes[LK].Kind = rkRoot then
        LLastRoot := LK;
    LW := ALayout.Scrollback.Width - 8;
    if LW < 16 then
      LW := 16;
    for LK := 0 to System.Length(FTree.Nodes) - 1 do
      if FTree.Nodes[LK].Kind = rkRoot then
      begin
        System.SetLength(LSpans, System.Length(LSpans) + 1);
        LSpans[System.Length(LSpans) - 1].BlockFrom :=
          FTree.Nodes[LK].BlockFirst;
        LSpans[System.Length(LSpans) - 1].BlockTo :=
          SubtreeLastBlock(LK);
        LSpans[System.Length(LSpans) - 1].Summary :=
          FTree.Summary(LK, LW);
        LSpans[System.Length(LSpans) - 1].Collapsed :=
          LocFoldedRoot(FTree.Nodes[LK].Id) or
          (LSpans[System.Length(LSpans) - 1].BlockTo <
            LSpans[System.Length(LSpans) - 1].BlockFrom);
        { D3 单源：请求窗与导航环终态同推导（本帧缓存，Render 先填） }
        if (LK >= 0) and (LK < System.Length(FRootStates)) then
          LSpans[System.Length(LSpans) - 1].State := FRootStates[LK]
        else
          LSpans[System.Length(LSpans) - 1].State :=
            RootReqState(LK, LLastRoot);
        { 边框行配对计数（顶+底；窄屏/裁剪的个别缺失属近似，折叠洞同类） }
        if not LSpans[System.Length(LSpans) - 1].Collapsed then
          Inc(FChromeRows, 2);
      end;
    LFold.TreeSpans := LSpans;
  end
  else
    FChromeRows := 0;
  { S46 P0-1 跟随收敛：2E 是高估（R1 舍顶/窄屏裁剪致实际边框少），锚点
    过头 → 尾部悬空白行。短缺 = 走到模型尾的信号：回扣锚点，至多 3 轮
    （多窗连跳一次收敛），最后只画一次（同 buffer 多次重绘留残边）。
    世代切换/无边框 → 余量清零。 }
  if (FModel.Generation <> FSlackGen) or (FChromeRows = 0) then
    FAnchorSlack := 0;
  FSlackGen := FModel.Generation;
  LRow0 := ViewRow0(ALayout.Scrollback.Height);
  if SessionViewIsFollow(FState.View) then
    for LI := 1 to 3 do
    begin
      LShort := FRenderer.MeasureViewShortfall(FModel, LRow0, LFold,
        ALayout.Scrollback.Height);
      if (LShort <= 0) or (LRow0 <= 0) then
        Break;
      LStep := LShort;
      if Int64(LStep) > LRow0 then
        LStep := Integer(LRow0);
      LRow0 := LRow0 - LStep;
      FAnchorSlack := FAnchorSlack + LStep;
    end;
  FRenderer.Render(FModel, LRow0, ABuf,
    DefaultRenderTheme(FTheme), LFold, FSelection, ALayout.Scrollback.Height,
    ALayout.Scrollback.Y, FImagePixels);
  { 新内容指示（UX §1.3）：非跟随且有未读行 → 视口顶行 ▼ N new；t17b 经 view 转接面 }
  if FAnimEnabled and (not SessionViewIsFollow(FState.View)) and (FUnseenRows > 0) then
    ABuf.SetString(ALayout.Scrollback.X, ALayout.Scrollback.Y,
      '▼ ' + IntToStr(FUnseenRows) + ' new（Ctrl+L 回底）',
      ThemeStyleFocus(FTheme));
  { 刀 44：hover 高亮后置（Render 之后——不改文本只改样式，
    diff 按 cell 比对自然出补丁；滚动后位置不再命中 → 高亮消失） }
  ApplyHoverHighlight(ABuf, ALayout);
  { 刀 47：mermaid 节点 hover 后置（同律；全量重写节点 span，
    剥/加对称自愈） }
  ApplyNodeHoverHighlight(ABuf, ALayout);
  { D3：全局圈 overlay 最上（滚动区内；盖内容格，显隐跃迁已清缓存） }
  PaintNavRing(ABuf, ALayout);
end;

{ 右栏面板栈（LAYOUT §4.1/§4.2）：Budget → Context → Tools 垂直栈；
  每面板最小高（标题+1 行），放不下整块隐藏；数据 = TTuiStatusInfo + TTuiSideExt；单源 CODE888_TUI_PANEL_MIN_H }
procedure TuiSession.RenderSide(ABuf: TBuffer; const ALayout: TSessionLayout);
const
  kPanelMinH = CODE888_TUI_PANEL_MIN_H;
var
  LX, LY: Integer;
  LText: string;
  LRow: Integer;
  LTool: string;
  LSub: TSubagentInfo;
begin
  if ALayout.Side.Width = 0 then
    Exit;
  LX := ALayout.Side.X;
  LY := ALayout.Side.Y;
  { Budget：占位条（▓░░ 按 BudgetPct） }
  if ALayout.Side.Height >= kPanelMinH then
  begin
    LText := ' Budget ';
    if System.Length(LText) > ALayout.Side.Width then
      LText := System.Copy(LText, 1, ALayout.Side.Width);
    ABuf.SetString(LX, LY, LText, ThemeStyleFocus(FTheme));
    if ALayout.Side.Height >= kPanelMinH + 1 then
    begin
      LText := '';
      while System.Length(LText) <
        (FState.Status.BudgetPct * ALayout.Side.Width) div 100 do
        LText := LText + '▓';
      while System.Length(LText) < ALayout.Side.Width do
        LText := LText + '░';
      ABuf.SetString(LX, LY + 1, LText, ThemeStyleDim(FTheme));
      LRow := LY + 2;
    end
    else
      LRow := LY + 1;
  end
  else
    LRow := LY;
  { Context：model / session / root }
  if ALayout.Side.Bottom - LRow >= kPanelMinH then
  begin
    LText := ' Context ';
    if System.Length(LText) > ALayout.Side.Width then
      LText := System.Copy(LText, 1, ALayout.Side.Width);
    ABuf.SetString(LX, LRow, LText, ThemeStyleFocus(FTheme));
    LRow := LRow + 1;
    LText := FState.Side.Model;
    if LText = '' then
      LText := 'model —';
    if System.Length(LText) > ALayout.Side.Width then
      LText := System.Copy(LText, 1, ALayout.Side.Width);
    ABuf.SetString(LX, LRow, LText, ThemeStyleText(FTheme));
    LRow := LRow + 1;
    LText := FState.Status.SessionId;
    if LText = '' then
      LText := 'session —';
    if System.Length(LText) > ALayout.Side.Width then
      LText := System.Copy(LText, 1, ALayout.Side.Width);
    ABuf.SetString(LX, LRow, LText, ThemeStyleDim(FTheme));
    LRow := LRow + 1;
  end;
  { Tools：RecentTools 列表（面板高不够则整块隐藏） }
  if ALayout.Side.Bottom - LRow >= kPanelMinH then
  begin
    LText := ' Tools ';
    if System.Length(LText) > ALayout.Side.Width then
      LText := System.Copy(LText, 1, ALayout.Side.Width);
    ABuf.SetString(LX, LRow, LText, ThemeStyleFocus(FTheme));
    LRow := LRow + 1;
    if System.Length(FState.Side.RecentTools) = 0 then
    begin
      LText := '▸ —';
      if System.Length(LText) > ALayout.Side.Width then
        LText := System.Copy(LText, 1, ALayout.Side.Width);
      ABuf.SetString(LX, LRow, LText, ThemeStyleDim(FTheme));
    end
    else
      for LTool in FState.Side.RecentTools do
      begin
        if LRow >= ALayout.Side.Bottom then
          Break;
        LText := '▸ ' + LTool;
        if System.Length(LText) > ALayout.Side.Width then
          LText := System.Copy(LText, 1, ALayout.Side.Width);
        ABuf.SetString(LX, LRow, LText, ThemeStyleText(FTheme));
        LRow := LRow + 1;
      end;
  end;
  { Subagents：第 4 面板（VIEWS.md §3.2；空态整块隐藏） }
  if System.Length(FState.Side.Subagents) > 0 then
    if ALayout.Side.Bottom - LRow >= kPanelMinH then
    begin
      LText := ' Subagents ';
      if System.Length(LText) > ALayout.Side.Width then
        LText := System.Copy(LText, 1, ALayout.Side.Width);
      ABuf.SetString(LX, LRow, LText, ThemeStyleFocus(FTheme));
      LRow := LRow + 1;
      for LSub in FState.Side.Subagents do
      begin
        if LRow >= ALayout.Side.Bottom then
          Break;
        RenderSubagentRow(ABuf, LX, LRow, ALayout.Side.Width, LSub);
        LRow := LRow + 1;
      end;
    end;
end;

{ 子代理行：状态点 + 名称（截断）+ 耗时（右对齐） }
procedure TuiSession.RenderSubagentRow(ABuf: TBuffer; AX, ARow, AWidth: Integer;
  const ASub: TSubagentInfo);
var
  LText: string;
  LStyle: TStyle;
  LElapsed: Int64;
  LDur: string;
  LMaxName: Integer;
begin
  case ASub.Status of
    ssRunning: begin
      LText := '●';
      LStyle := ThemeStyleFocus(FTheme);
    end;
    ssFailed: begin
      LText := '✗';
      LStyle := StyleFg(FTheme.Err);
    end;
    else begin
      LText := '○';
      LStyle := ThemeStyleDim(FTheme);
    end;
  end;
  ABuf.SetString(AX, ARow, LText, LStyle);
  { 耗时：running 用当前秒推进；done/failed 用完成时刻（缺省回退 StartedAt） }
  if ASub.Status = ssRunning then
    LElapsed := Trunc(FNowSeconds - ASub.StartedAt)
  else
    LElapsed := Trunc(ASub.DoneAt - ASub.StartedAt);
  if LElapsed < 0 then
    LElapsed := 0;
  LDur := TuiFormatDuration(LElapsed);
  { 名称截断留出状态点 + 耗时（≥6 列） }
  LMaxName := AWidth - System.Length(LDur) - 2;
  if LMaxName < 1 then
    LMaxName := 1;
  LText := System.Copy(ASub.Name, 1, LMaxName);
  ABuf.SetString(AX + 2, ARow, LText, ThemeStyleText(FTheme));
  ABuf.SetString(AX + AWidth - System.Length(LDur), ARow, LDur,
    ThemeStyleDim(FTheme));
end;

{ 动画帧号：秒 × 帧率（AppLoop OnTick 以秒注入时钟；t17b 经 view 转接面，不直调 motion） }
function TuiSession.AnimFrame: QWord;
begin
  Result := SessionViewAnimFrame(FNowSeconds);
end;

{ 时长直调 app 级 TuiFormatDuration（timer 同源，零拷贝值语义） }

procedure TuiSession.RenderHint(ABuf: TBuffer; const ALayout: TSessionLayout);
var
  LText: string;
begin
  if WorkbenchActive(ALayout) then
    Exit;
  if ALayout.Hint.Height < 1 then
    Exit;
  ABuf.ClearRect(ALayout.Hint);
  LText := 'Enter 发送 · Esc 取消 · Ctrl+L 回底 · / 命令 · Ctrl+C 中断';
  if System.Length(LText) > ALayout.Hint.Width then
    LText := System.Copy(LText, 1, ALayout.Hint.Width);
  ABuf.SetString(ALayout.Hint.X, ALayout.Hint.Y, LText, ThemeStyleDim(FTheme));
end;

{ K88：倒计时衰减单点——秒翻转/激活沿返回 True（loop 置重渲依据）；
  首帧哨兵 -1 保证激活后首次调用必翻转 }
function TuiSession.UpdateRetryCountdown(ANowSec: Double): Boolean;
var
  NewS: Integer;
begin
  if FRetryNote = '' then
    Exit(False);
  NewS := RetryDecayS(FRetryRemainMs0, FRetryAppliedSec, ANowSec);
  Result := NewS <> FLastCountdownS;
  if Result then
  begin
    FLastCountdownS := NewS;
    FRetryRemainS := NewS;
  end;
end;

function TuiSession.GetRetryCountdownActive: Boolean;
begin
  Result := (FRetryNote <> '') and (FRetryRemainS > 0);
end;

{ K83：状态行文本组装单源（RenderStatusLine 消费 + 门测直测面）。
  刀 40：off → 空（整行留白契约，布局 rect 恒在）；builtin → 段集拼装。
  K83：RetryNote 次前插段——快照派生态（非空即显示，无独立时钟）；
  刀 50：CopyHint 保持最显著位（双守卫：非空 + 未过期）。
  K88：note 尾缀活倒数「· 等 Ns」（FRetryRemainS 由 SetSnapshot 预卷 +
  UpdateRetryCountdown 推进；≤0 无尾——过渡瞬态不臆造数字） }
function TuiSession.StatusLinePreview: string;
var
  LRetry: string;
begin
  if FState.StatusLine.Mode = slmOff then
    Exit('');
  Result := TuiStatusLineItems(FState.Status, FState.StatusLine.Items, FNowSeconds);
  if FRetryNote <> '' then
  begin
    LRetry := FRetryNote;
    if FRetryRemainS > 0 then
      LRetry := LRetry + ' · 等 ' + IntToStr(FRetryRemainS) + 's';
    Result := LRetry + '  ' + Result;
  end;
  if (FCopyHint <> '') and (FNowSeconds < FCopyHintUntil) then
    Result := FCopyHint + '  ' + Result;
end;

procedure TuiSession.RenderStatusLine(ABuf: TBuffer; const ALayout: TSessionLayout);
var
  LText: string;
  LFrame: QWord;
  LStyle: TStyle;
  LSpin: string;
  LShimmer: Single;
  LBandPos, LEnd: Integer;
  LX0, LXMax: Integer;
  LWB: Boolean;
  LPad: Integer;
begin
  LPad := ClampStatusPadding(FState.StatusLine.Padding);
  LWB := WorkbenchActive(ALayout);
  LText := StatusLinePreview;
  if LWB then
  begin
    LX0 := ALayout.Workbench.X + 2 + LPad;
    LXMax := ALayout.Workbench.X + ALayout.Workbench.Width - 2 - LPad;
    { 状态行 = 容器内最暗层（fg1/Dim；WORKBENCH §3.1 Surface 底）：
      S20 后位于 Status rect（切换条/子视图区上方），非底边上 1 行 }
    ABuf.FillRect(TRect.Make(LX0, ALayout.Status.Y,
      LXMax - LX0, 1), ' ', StyleFgBg(FTheme.Soft, FTheme.Surface));
    LText := LText + '  ' +
      'Enter 发送 · Esc 取消 · Ctrl+L 回底 · / 命令 · Ctrl+C 中断';
  end
  else
  begin
    LX0 := ALayout.Status.X + LPad;
    LXMax := ALayout.Status.X + ALayout.Status.Width - LPad;
    ABuf.ClearRect(ALayout.Status);
  end;
  if LXMax < LX0 then
    LXMax := LX0;
  { 动画（UX §1.3）：running → spinner 帧 + 状态文本 shimmer 扫描 + 呼吸光标。
    S21：拖拽滚动条时暂停（§3 交互优先——用户手势中不闪屏） }
  LFrame := AnimFrame;
  if FAnimEnabled and (not FScrollDrag) and
     TuiTurnActive(FState.Status.State) then
  begin
    { spinner 经 view 转接面（t17b，不直调 motion） }
    LSpin := SessionViewSpinnerChar(LFrame);
    LStyle := StyleFg(ColorInterp(FTheme.Dim, FTheme.RowFocus,
      SessionViewBreathing(LFrame)));
  end
  else
    LStyle := ThemeStyleDim(FTheme);
  { 主体截断预留动画余量（spinner 4 + 呼吸 3 列），spinner 永不被砍 }
  if System.Length(LText) > LXMax - LX0 - 7 then
    LText := System.Copy(LText, 1, LXMax - LX0 - 7);
  if FAnimEnabled and (not FScrollDrag) and
     TuiTurnActive(FState.Status.State) then
    LText := LText + ' ' + LSpin;
  ABuf.SetString(LX0, ALayout.Status.Y, LText, LStyle);
  { shimmer band=5 扫描（整行之后覆盖写，避免被基样式压掉） }
  if FAnimEnabled and (not FScrollDrag) and
     TuiTurnActive(FState.Status.State) then
  begin
    LShimmer := SessionViewShimmer(LFrame);
    LBandPos := Trunc(LShimmer * System.Length(LText));
    LEnd := LBandPos + 5;
    if LEnd > System.Length(LText) then
      LEnd := System.Length(LText);
    if LEnd > LBandPos then
      ABuf.SetString(LX0 + LBandPos, ALayout.Status.Y,
        System.Copy(LText, LBandPos + 1, LEnd - LBandPos),
        ThemeStyleFocus(FTheme));
    { 呼吸光标后缀（预算 1 行；最后写） }
    if System.Length(LText) + 1 < LXMax - LX0 then
      ABuf.SetString(LX0 + System.Length(LText),
        ALayout.Status.Y, '▍',
        StyleFg(ColorInterp(FTheme.Dim, FTheme.RowFocus,
        SessionViewBreathing(AnimFrame))));
  end;
end;

{ 工作台容器（WORKBENCH §1-2）：圆角边框包输入行（normal/wide）；
  narrow 去边框。边框静态（Border 色），内容行 Surface 底。 }
procedure TuiSession.RenderWorkbenchFrame(ABuf: TBuffer;
  const ALayout: TSessionLayout);
var
  LBorder: string;
  LStyle: TStyle;
  LI: Integer;
begin
  if not WorkbenchActive(ALayout) then
    Exit;
  LStyle := ThemeStyleBorder(FTheme);
  { 顶边 + 标题（工作台 · composer，嵌入顶边，标题后补 ─ 至右角；
    S33b：优化中 / 提示词接在标题后；慢查/失败转瞬态展示，不污染状态条） }
  LBorder := '╭─ 工作台 · composer';
  if FState.Composer.Optimizing then
    LBorder := LBorder + ' ■ 优化中';
  if FState.Composer.OptimizeHint <> '' then
    LBorder := LBorder + ' ⓘ ' + FState.Composer.OptimizeHint;
  LBorder := LBorder + ' ─';
  while System.Length(LBorder) < ALayout.Workbench.Width - 1 do
    LBorder := LBorder + '─';
  ABuf.SetString(ALayout.Workbench.X, ALayout.Workbench.Y, LBorder, LStyle);
  ABuf.SetString(ALayout.Workbench.Right, ALayout.Workbench.Y, '╮', LStyle);
  { 左右竖边（容器内各行）}
  for LI := ALayout.Workbench.Y + 1 to ALayout.Workbench.Bottom - 1 do
  begin
    ABuf.SetString(ALayout.Workbench.X, LI, '│', LStyle);
    ABuf.SetString(ALayout.Workbench.Right, LI, '│', LStyle);
  end;
  { 底边 }
  LBorder := '╰';
  while System.Length(LBorder) < ALayout.Workbench.Width - 1 do
    LBorder := LBorder + '─';
  LBorder := LBorder + '╯';
  ABuf.SetString(ALayout.Workbench.X, ALayout.Workbench.Bottom - 1, LBorder,
    LStyle);
  { S20 切换条（HSep + 标签行）：状态行下方；激活子视图 accent 高亮
    （WORKBENCH §3.3：accent 底 20% 混入 surface + accent 文字） }
  RenderTabbar(ABuf, ALayout);
end;

{ S20 子视图切换条：'├─ [composer] [slash] [todo] [plan] [subagents] ─' }
procedure TuiSession.RenderTabbar(ABuf: TBuffer; const ALayout: TSessionLayout);
const
  kTabs: array[TTuiSubview] of string =
    ('composer', 'slash', 'todo', 'plan', 'subagents');
var
  LRow, LX: Integer;
  LS: TTuiSubview;
  LStyle: TStyle;
  LText: string;
begin
  if not WorkbenchActive(ALayout) then
    Exit;
  LRow := ALayout.Subview.Top - 1;
  ABuf.FillRect(TRect.Make(ALayout.Workbench.X, LRow,
    ALayout.Workbench.Width, 1), ' ',
    StyleFgBg(FTheme.Text, FTheme.Surface));
  ABuf.SetString(ALayout.Workbench.X + 1, LRow, '├─',
    ThemeStyleBorder(FTheme));
  LX := ALayout.Workbench.X + 4;
  for LS := Low(TTuiSubview) to High(TTuiSubview) do
  begin
    LText := '[' + kTabs[LS] + ']';
    if LS = FState.Subview then
      LStyle := StyleFgBg(FTheme.Primary,
        ColorInterp(FTheme.Surface, FTheme.Primary, 0.2))
    else
      LStyle := StyleFg(FTheme.Soft);
    ABuf.SetString(LX, LRow, LText, LStyle);
    LX := LX + System.Length(LText) + 1;
    if LX > ALayout.Workbench.Right - 10 then
      Break;
  end;
end;

{ 工作台启用（非 narrow/short） }
function TuiSession.WorkbenchActive(const ALayout: TSessionLayout): Boolean;
begin
  Result := (ALayout.Breakpoint <> bpNarrow) and
    (ALayout.HeightClass <> hcShort);
end;

procedure TuiSession.RenderComposer(ABuf: TBuffer; const ALayout: TSessionLayout);
var
  LCur: TPosition;
  LCell: TCell;
  LEditorArea: TRect;
begin
  RenderWorkbenchFrame(ABuf, ALayout);
  if WorkbenchActive(ALayout) then
  begin
    { 输入区 = 容器内（左侧 '❯' 提示 + editor 内容）；多行由 editor 绘制 }
    LEditorArea := TRect.Make(ALayout.Composer.X + 3, ALayout.Composer.Y,
      ALayout.Composer.Width - 3, ALayout.Composer.Height);
    { 输入区 = 容器内最亮层（fg0；WORKBENCH §3.1 Surface 底） }
    ABuf.FillRect(ALayout.Composer, ' ',
      StyleFgBg(FTheme.Text, FTheme.Surface));
    ABuf.SetString(ALayout.Composer.X + 1, ALayout.Composer.Y, '❯',
      StyleFgBg(FTheme.Soft, FTheme.Surface));
    FEditor.Render(LEditorArea, ABuf);
    { 光标（editor 不画）：反转 cell；越界则省略 }
    LCur := FEditor.CursorScreenPos(LEditorArea);
    if (LCur.X < LEditorArea.Right) and (LCur.Y < LEditorArea.Bottom) then
    begin
      if LCur.X < ABuf.Width then
      begin
        LCell := ABuf.CellAt(LCur.X, LCur.Y)^;
        LCell.Fg := FTheme.Text;
        LCell.Bg := FTheme.Primary;
        ABuf.CellAt(LCur.X, LCur.Y)^ := LCell;
        SessionViewMarkDirty(ABuf, LCur.Y);
      end;
    end;
  end
  else
  begin
    LEditorArea := TRect.Make(ALayout.Composer.X + 3, ALayout.Composer.Y,
      ALayout.Composer.Width - 3, 1);
    ABuf.ClearRect(TRect.Make(ALayout.Composer.X, ALayout.Composer.Y,
      ALayout.Composer.Width, 1));
    ABuf.SetString(ALayout.Composer.X, ALayout.Composer.Y, '❯',
      ThemeStyleText(FTheme));
    FEditor.Render(LEditorArea, ABuf);
    LCur := FEditor.CursorScreenPos(LEditorArea);
    if (LCur.X < ALayout.Composer.X + ALayout.Composer.Width) and
      (LCur.Y = ALayout.Composer.Y) then
    begin
      if LCur.X < ABuf.Width then
      begin
        LCell := ABuf.CellAt(LCur.X, LCur.Y)^;
        LCell.Fg := FTheme.Text;
        LCell.Bg := FTheme.Primary;
        ABuf.CellAt(LCur.X, LCur.Y)^ := LCell;
        SessionViewMarkDirty(ABuf, LCur.Y);
      end;
    end;
  end;
end;

{ slash 弹出层（LAYOUT §5.2）：覆盖 scrollback 底部 1-2 行，不占布局 rect；
  独立于 Hint 行 → narrow/short 档均可用。composer 输入保留（Esc 恢复）。 }
{ slash 弹出层（UX §4.2）：filter 行 + 分组列表（组头 Dim 小字、选中行 Accent
  底 + ▸、fuzzy 命中反色）+ 空态 + 提示行；自底向上叠，超高截断 }
{ 构建 slash 匹配列表（顺序 = 命令表序 = 组内序）；ASelIdx 越界收敛。
  输入面见 code888.tui.session.input（SessionSlashBuild 单源）。 }
procedure TuiSession.BuildSlashList(out AMatched: TSessionCommandMetaArray;
  out AGroups: TSessionSlashGroupArray; out ASelIdx: Integer);
begin
  SessionSlashBuild(FState.Slash.Filter, FState.Slash.Sel,
    AMatched, AGroups, ASelIdx);
end;

{ S20：slash 模式下 Tab 补全的选中命令名（无选中返回空） }
function TuiSession.SlashSelName: string;
begin
  Result := SessionSlashSelected(FState.Slash.Filter, FState.Slash.Sel);
end;

{ S38：slash 菜单匹配命令数（↑↓ 导航 AArg；无匹配返回 0） }
function TuiSession.SlashMatchCount: Integer;
begin
  Result := SessionSlashCount(FState.Slash.Filter);
end;

{ 窄/短档 slash 覆盖层：scrollback 底部自顶向下写
  （filter 行 → 组头/命令 → 提示行），超高截断 }
{ B3a confirm 模态盒（worker 阻塞待应答；y/Y/Enter 批准，n/N/Esc 拒绝）。
  居中覆盖层，画在最顶（Render 末尾）；标题 Focus 样式，正文 Dim；
  '__doom_loop__' 展示为 'doom-loop'（协议值不变）。 }
procedure TuiSession.RenderConfirmBox(ABuf: TBuffer; const ALayout: TSessionLayout);
const
  kMaxW = 56;
var
  LBoxW, LBoxH, LX, LY, LRow: Integer;
  LTitle, LReason, LTool: string;
  LBox: TRect;
begin
  if not FConfirmOpen then
    Exit;
  LBoxH := 5;
  LBox := CenterBox(ALayout, kMaxW, LBoxH, 20);
  LBoxW := LBox.Width;
  LX := LBox.X;
  LY := LBox.Y;
  LTool := FConfirmTool;
  if LTool = '__doom_loop__' then
    LTool := 'doom-loop';
  LTitle := ' 确认 · ' + LTool;
  LTitle := ClipToWidth(LTitle, LBoxW - 2);
  LReason := FConfirmReason;
  LReason := ClipToWidth(LReason, LBoxW - 2);
  LRow := LY;
  ABuf.SetString(LX + 1, LRow, LTitle, ThemeStyleFocus(FTheme));
  Inc(LRow);
  ABuf.SetString(LX + 1, LRow, LReason,
    StyleFgBg(FTheme.Dim, FTheme.Surface));
  Inc(LRow);
  ABuf.SetString(LX + 1, LRow, '─', ThemeStyleFocus(FTheme));
  Inc(LRow);
  if FConfirmFeedbackMode then
  begin
    ABuf.SetString(LX + 1, LRow,
      ClipToWidth('> ' + FConfirmFeedback + '_', LBoxW - 2),
      ThemeStyleFocus(FTheme));
    Inc(LRow);
    ABuf.SetString(LX + 1, LRow, ' Enter=提交拒绝  Esc=直接拒绝 ',
      StyleFgBg(FTheme.Dim, FTheme.Surface));
    Exit;
  end;
  ABuf.SetString(LX + 1, LRow, ' [y] 批准   [n] 拒绝(附理由) ',
    ThemeStyleFocus(FTheme));
  Inc(LRow);
  ABuf.SetString(LX + 1, LRow, ' Enter=批准  Esc=拒绝 ',
    StyleFgBg(FTheme.Dim, FTheme.Surface));
end;

procedure TuiSession.SetConfirmPending(const ATool, AReason: string);
begin
  FConfirmOpen := True;
  FConfirmTool := ATool;
  FConfirmReason := AReason;
  FConfirmFeedbackMode := False;
  FConfirmFeedback := '';
end;

function TuiSession.ConfirmOpen: Boolean;
begin
  Result := FConfirmOpen;
end;

function TuiSession.ConfirmTool: string;
begin
  Result := FConfirmTool;
end;

function TuiSession.ConfirmReason: string;
begin
  Result := FConfirmReason;
end;

function ConfirmFeedbackOf(const APayload: string): string;
{ 解析单源见 code888.tui.session.state（SessionConfirmFeedbackOf）。 }
begin
  Result := SessionConfirmFeedbackOf(APayload);
end;

function TuiSession.EmitConfirmAnswer(AApproved: Boolean;
  out AEffects: array of TTuiEffect): Integer;
begin
  FConfirmOpen := False;
  FConfirmFeedbackMode := False;
  Result := 0;
  if System.Length(AEffects) = 0 then
    Exit;
  AEffects[0].Kind := efAnswerConfirm;
  if AApproved then
    AEffects[0].Payload := 'approve'
  else if FConfirmFeedback <> '' then
    AEffects[0].Payload := 'deny' + #10 + FConfirmFeedback
  else
    AEffects[0].Payload := 'deny';
  Result := 1;
end;

{ B69：拒绝理由提交（Enter）：截断 200 列 cap + 去首尾空；空理由退化裸拒绝 }
function TuiSession.SubmitConfirmDeny(
  out AEffects: array of TTuiEffect): Integer;
begin
  FConfirmFeedback := Trim(Copy(FConfirmFeedback, 1, kConfirmFeedbackMax));
  Result := EmitConfirmAnswer(False, AEffects);
end;

{ S22 对话模态（TREE.md §3.2）：子树节点摘要 + 动作栏；覆盖层绘制，
  输入在 ApplyEvent 拦截（↑↓/Enter/Esc）。数据全部来自 FTree（零计算）。 }
procedure TuiSession.RenderModal(ABuf: TBuffer; const ALayout: TSessionLayout);
const
  { 动作名（S39 增「locate ✗」、S43 增「search」、S44 增「diff」；无失败/单根
  尾部连续隐藏——循环用 ModalActCount） }
  kActionNames: array[0..kModalActCount - 1] of string =
    ('copy', 'export', 'search', 'fold', 'close', 'locate ✗', 'diff');
  kModalSearchMaxHits = CODE888_TUI_MODAL_SEARCH_MAX_HITS;   { S43 搜索命中渲染上限（对齐 S24 picker kMaxRows 封顶范式；单源 CODE888_TUI_MODAL_SEARCH_MAX_HITS） }
var
  LRoot, LSub: Integer;
  LNodes: array of Integer;
  LI, LK: Integer;
  LBoxW, LBoxH, LX, LY: Integer;
  LRow: Integer;
  LText, LTitle: string;
  LS: TSubtreeStats;
  LHitN, LH: Integer;
begin
  if FState.Modal.Root = '' then
    Exit;
  LRoot := ModalRootNode;
  if LRoot < 0 then
    Exit;
  BoxWidthX(ALayout, 56, 0, LBoxW, LX);

  { S43 搜索模式：标题/查询行/命中区/分隔/动作栏；框高与节点数解耦 }
  if FState.Modal.SearchOpen then
  begin
    LHitN := System.Length(FModalSearchHits);
    LH := LHitN;
    if LH > kModalSearchMaxHits then
      LH := kModalSearchMaxHits;
    if LH < 1 then
      LH := 1;   { 0 命中 → 'no matches' 空态占位行 }
    LBoxH := 4 + LH;
    LY := BottomBox(ALayout, 56, LBoxH).Y;
    LRow := LY;
    LTitle := ' search ' + FState.Modal.Root;
    if FState.Modal.Search <> '' then
      LTitle := LTitle + ' · ' + FState.Modal.Search;
    if System.Length(LTitle) > LBoxW - 2 then
      LTitle := ClipToWidth(LTitle, LBoxW - 2);
    ABuf.SetString(LX + 1, LRow, LTitle, ThemeStyleFocus(FTheme));
    Inc(LRow);
    LText := '> ' + FState.Modal.Search;
    if FState.Modal.Search <> '' then
      LText := LText + ' · ' + IntToStr(LHitN) + ' 命中';
    ABuf.SetString(LX + 1, LRow, LText,
      StyleFgBg(FTheme.Dim, FTheme.Surface));
    Inc(LRow);
    if LHitN = 0 then
    begin
      ABuf.SetString(LX + 1, LRow, 'no matches',
        StyleFgBg(FTheme.Dim, FTheme.Surface));
      Inc(LRow);
    end
    else
    begin
      { 命中区（新写循环，不复用普通节点循环；镜像断行守卫：末行留分隔/动作栏） }
      LK := 0;
      while (LK < LHitN) and (LRow < LY + LBoxH - 2) do
      begin
        case FTree.Nodes[FModalSearchHits[LK]].Kind of
          rkRoot:
            begin
              LText := '❯ ' + FModel.BlockAt(
                FTree.Nodes[FModalSearchHits[LK]].BlockFirst).Lines[0].Chars;
              if System.Length(LText) > LBoxW - 2 then
                LText := ClipToWidth(LText, LBoxW - 2);
            end;
          rkTool:
            begin
              LText := '  ▸ ' + FTree.Nodes[FModalSearchHits[LK]].ToolName;
              if FTree.Nodes[FModalSearchHits[LK]].Failed then
                LText := LText + ' · ✗';
            end;
          rkFinal:
            LText := '  ✔ reply';
          else
            LText := '  · thinking'
        end;
        if FTree.Nodes[FModalSearchHits[LK]].TokensUsed > 0 then
          LText := LText + ' · ' +
            FormatTokensCompact(FTree.Nodes[FModalSearchHits[LK]].TokensUsed) +
            ' tok';
        if System.Length(LText) > LBoxW - 2 then
          LText := ClipToWidth(LText, LBoxW - 2);
        if FState.Modal.SearchSel = LK then
          ABuf.SetString(LX + 1, LRow, LText, ThemeStyleFocus(FTheme))
        else
          ABuf.SetString(LX + 1, LRow, LText,
            StyleFgBg(FTheme.Dim, FTheme.Surface));
        Inc(LRow);
        Inc(LK);
      end;
    end;
    ABuf.SetString(LX + 1, LRow, '─', ThemeStyleFocus(FTheme));
    Inc(LRow);
    { 动作栏：0 命中时 [jump] dim（不可跳），[close] 恒可 }
    LText := ' [jump]  [close] ';
    if LHitN = 0 then
      ABuf.SetString(LX + 1, LRow, LText,
        StyleFgBg(FTheme.Dim, FTheme.Surface))
    else
      ABuf.SetString(LX + 1, LRow, LText, ThemeStyleFocus(FTheme));
    Exit;
  end;

  { S44 对比子模态：两阶段（picker 选对比根 → result 差异步）；框高与候选/记录
    数解耦，8 行封顶（对齐 kModalSearchMaxHits 范式）；空态占位行 'no targets'
    /'no differences' }
  if FState.Modal.DiffOpen then
  begin
    if FState.Modal.DiffResult then
    begin
      LHitN := System.Length(FModalDiffItems);
      LH := LHitN;
      if LH > 8 then
        LH := 8;
      if LH < 1 then
        LH := 1;
      LBoxH := 4 + LH;
      LY := ALayout.Scrollback.Bottom - LBoxH - 1;
      if LY < ALayout.Scrollback.Y then
        LY := ALayout.Scrollback.Y;
      LRow := LY;
      LTitle := ' diff 左 ⇄ 右';
      if System.Length(LTitle) > LBoxW - 2 then
        LTitle := ClipToWidth(LTitle, LBoxW - 2);
      ABuf.SetString(LX + 1, LRow, LTitle, ThemeStyleFocus(FTheme));
      Inc(LRow);
      LText := IntToStr(FModalDiffStats.Total) + ' 步';
      if FModalDiffStats.Kept > 0 then
        LText := LText + ' · ' + IntToStr(FModalDiffStats.Kept) + ' 同';
      if FModalDiffStats.Dropped > 0 then
        LText := LText + ' · ' + IntToStr(FModalDiffStats.Dropped) + ' 删';
      if FModalDiffStats.Added > 0 then
        LText := LText + ' · ' + IntToStr(FModalDiffStats.Added) + ' 增';
      ABuf.SetString(LX + 1, LRow, LText,
        StyleFgBg(FTheme.Dim, FTheme.Surface));
      Inc(LRow);
      if (FModalDiffStats.Dropped = 0) and (FModalDiffStats.Added = 0) then
      begin
        ABuf.SetString(LX + 1, LRow, 'no differences',
          StyleFgBg(FTheme.Dim, FTheme.Surface));
        Inc(LRow);
      end
      else
      begin
        LK := 0;
        while (LK < LHitN) and (LRow < LY + LBoxH - 2) do
        begin
          case FModalDiffItems[LK].Op of
            doKeep: LText := '= ▸ ';
            doDrop: LText := '- ▸ ';
            doAdd:  LText := '+ ▸ ';
          end;
          LText := LText + FModalDiffItems[LK].ToolName;
          if not FModalDiffItems[LK].Ok then
            LText := LText + ' · ✗';
          if FTree.Nodes[FModalDiffItems[LK].Node].TokensUsed > 0 then
            LText := LText + ' · ' +
              FormatTokensCompact(FTree.Nodes[FModalDiffItems[LK].Node].TokensUsed) +
              ' tok';
          if System.Length(LText) > LBoxW - 2 then
            LText := ClipToWidth(LText, LBoxW - 2);
          if FState.Modal.DiffResSel = LK then
            ABuf.SetString(LX + 1, LRow, LText, ThemeStyleFocus(FTheme))
          else
            ABuf.SetString(LX + 1, LRow, LText,
              StyleFgBg(FTheme.Dim, FTheme.Surface));
          Inc(LRow);
          Inc(LK);
        end;
      end;
      ABuf.SetString(LX + 1, LRow, '─', ThemeStyleFocus(FTheme));
      Inc(LRow);
      LText := ' [jump]  [close] ';
      if (FModalDiffStats.Dropped = 0) and (FModalDiffStats.Added = 0) then
        ABuf.SetString(LX + 1, LRow, LText,
          StyleFgBg(FTheme.Dim, FTheme.Surface))
      else
        ABuf.SetString(LX + 1, LRow, LText, ThemeStyleFocus(FTheme));
    end
    else
    begin
      LHitN := System.Length(FModalDiffCands);
      LH := LHitN;
      if LH > 8 then
        LH := 8;
      if LH < 1 then
        LH := 1;
      LBoxH := 4 + LH;
      LY := ALayout.Scrollback.Bottom - LBoxH - 1;
      if LY < ALayout.Scrollback.Y then
        LY := ALayout.Scrollback.Y;
      LRow := LY;
      LTitle := ' diff · 选择对比根';
      if System.Length(LTitle) > LBoxW - 2 then
        LTitle := ClipToWidth(LTitle, LBoxW - 2);
      ABuf.SetString(LX + 1, LRow, LTitle, ThemeStyleFocus(FTheme));
      Inc(LRow);
      if LHitN = 0 then
      begin
        ABuf.SetString(LX + 1, LRow, 'no targets',
          StyleFgBg(FTheme.Dim, FTheme.Surface));
        Inc(LRow);
      end
      else
      begin
        ABuf.SetString(LX + 1, LRow, '> ' + IntToStr(LHitN) + ' 候选',
          StyleFgBg(FTheme.Dim, FTheme.Surface));
        Inc(LRow);
        LK := 0;
        while (LK < LHitN) and (LRow < LY + LBoxH - 2) do
        begin
          LS := SubtreeStats(FTree, FModalDiffCands[LK]);
          LText := '❯ ' + FModel.BlockAt(
            FTree.Nodes[FModalDiffCands[LK]].BlockFirst).Lines[0].Chars;
          if LS.Tools > 0 then
            LText := LText + ' · ' + IntToStr(LS.Tools) + ' 工具';
          if LS.FailedTools > 0 then
            LText := LText + ' · ✗';
          if System.Length(LText) > LBoxW - 2 then
            LText := ClipToWidth(LText, LBoxW - 2);
          if FState.Modal.DiffSel = LK then
            ABuf.SetString(LX + 1, LRow, LText, ThemeStyleFocus(FTheme))
          else
            ABuf.SetString(LX + 1, LRow, LText,
              StyleFgBg(FTheme.Dim, FTheme.Surface));
          Inc(LRow);
          Inc(LK);
        end;
      end;
      ABuf.SetString(LX + 1, LRow, '─', ThemeStyleFocus(FTheme));
      Inc(LRow);
      LText := ' [select]  [close] ';
      if LHitN = 0 then
        ABuf.SetString(LX + 1, LRow, LText,
          StyleFgBg(FTheme.Dim, FTheme.Surface))
      else
        ABuf.SetString(LX + 1, LRow, LText, ThemeStyleFocus(FTheme));
    end;
    Exit;
  end;

  SetLength(LNodes, FTree.NodeCount);
  LSub := FTree.SubtreeOf(LRoot, LNodes);
  LBoxH := LSub + 4;                        { 标题 + 节点 + 统计脚注 + 分隔 + 动作 }
  LY := BottomBox(ALayout, 56, LBoxH).Y;
  LRow := LY;
  LTitle := ' dialog ' + FState.Modal.Root;
  if System.Length(LTitle) > LBoxW - 2 then
    LTitle := ClipToWidth(LTitle, LBoxW - 2);
  ABuf.SetString(LX + 1, LRow, LTitle, ThemeStyleFocus(FTheme));
  Inc(LRow);
  for LI := 0 to LSub - 1 do
  begin
    if LRow >= LY + LBoxH - 2 then
      Break;
    case FTree.Nodes[LNodes[LI]].Kind of
      rkRoot:
        begin
          LText := '❯ ' + FModel.BlockAt(
            FTree.Nodes[LNodes[LI]].BlockFirst).Lines[0].Chars;
          if System.Length(LText) > LBoxW - 2 then
            LText := ClipToWidth(LText, LBoxW - 2);
        end;
      rkTool:
        begin
          LText := '  ▸ ' + FTree.Nodes[LNodes[LI]].ToolName;
          if FTree.Nodes[LNodes[LI]].Failed then
            LText := LText + ' · ✗';
        end;
      rkFinal:
        LText := '  ✔ reply';
      else
        LText := '  · thinking'
    end;
    if FTree.Nodes[LNodes[LI]].TokensUsed > 0 then
      LText := LText + ' · ' +
        FormatTokensCompact(FTree.Nodes[LNodes[LI]].TokensUsed) + ' tok';
    if System.Length(LText) > LBoxW - 2 then
      LText := ClipToWidth(LText, LBoxW - 2);
    ABuf.SetString(LX + 1, LRow, LText,
      StyleFgBg(FTheme.Dim, FTheme.Surface));
    Inc(LRow);
  end;
  { S42 统计脚注：『N 响应 · K 工具（F 失败）· M tok · B 块』；N=Nodes−1 与
    B 块恒显、工具/失败/tok 零值省略（裁决 R2）；口径与 Summary 一致 }
  LS := SubtreeStats(FTree, LRoot);
  LText := IntToStr(LS.Nodes - 1) + ' 响应';
  if LS.Tools > 0 then
    LText := LText + ' · ' + IntToStr(LS.Tools) + ' 工具';
  if LS.FailedTools > 0 then
    LText := LText + '（' + IntToStr(LS.FailedTools) + ' 失败）';
  if LS.TokensUsed > 0 then
    LText := LText + ' · ' + FormatTokensCompact(LS.TokensUsed) + ' tok';
  LText := LText + ' · ' + IntToStr(LS.BlockCount) + ' 块';
  { 不按字节预裁（CJK 字节>cell，Copy 会切碎末位码点）；脚注 cell 宽 ≤ 框宽，
    超出交 SetString 按缓冲宽右截断兜底——与类内其它行一致 }
  ABuf.SetString(LX + 1, LRow, LText, StyleFgBg(FTheme.Dim, FTheme.Surface));
  Inc(LRow);
  ABuf.SetString(LX + 1, LRow, '─', ThemeStyleFocus(FTheme));
  Inc(LRow);
  { 动作栏（选中高亮；Enter 执行；失败子树多「locate ✗」项） }
  LText := '';
  for LK := 0 to ModalActCount - 1 do
  begin
    if FState.Modal.Sel = LK then
      LText := LText + '[' + kActionNames[LK] + '] '
    else
      LText := LText + ' ' + kActionNames[LK] + ' ';
  end;
  if System.Length(LText) > LBoxW - 2 then
    LText := ClipToWidth(LText, LBoxW - 2);
  ABuf.SetString(LX + 1, LRow, LText, ThemeStyleFocus(FTheme));
end;

procedure TuiSession.RenderSlashOverlay(ABuf: TBuffer;
  const ALayout: TSessionLayout);
var
  LFilter: string;
  LHits: array[0..7] of Integer;
  LMatched: array of TSessionCommandMeta;
  LGroups: array of TSessionSlashGroup;
  LI, LK: Integer;
  LRowBase, LTopRow, LHintRow: Integer;
  LText: string;
  LStyle: TStyle;
  LGroup: TSessionSlashGroup;
  LSelIdx: Integer;
  LName: string;
  LCol: Integer;
  LDesc: string;
begin
  BuildSlashList(LMatched, LGroups, LSelIdx);
  LFilter := FState.Slash.Filter;
  LTopRow := ALayout.Scrollback.Bottom - 3;
  if LTopRow < ALayout.Scrollback.Y then
    LTopRow := ALayout.Scrollback.Y;
  LHintRow := ALayout.Scrollback.Bottom - 1;
  LRowBase := LTopRow;
  { 列表（空态单行） }
  if System.Length(LMatched) = 0 then
  begin
    LText := 'no matching commands';
    if System.Length(LText) > ALayout.Scrollback.Width then
      LText := System.Copy(LText, 1, ALayout.Scrollback.Width);
    ABuf.SetString(0, LRowBase, LText, ThemeStyleDim(FTheme));
  end
  else
  begin
    LK := 0;
    for LI := 0 to System.Length(LGroups) - 1 do
    begin
      LGroup := LGroups[LI];
      if LRowBase >= LHintRow then
        Break;
      LText := '  ' + TuiSlashGroupName(LGroup);
      if System.Length(LText) > ALayout.Scrollback.Width then
        LText := System.Copy(LText, 1, ALayout.Scrollback.Width);
      ABuf.SetString(0, LRowBase, LText, ThemeStyleDim(FTheme));
      Inc(LRowBase);
      while (LK < System.Length(LMatched)) and
        (LMatched[LK].Group = LGroup) do
      begin
        if LRowBase >= LHintRow then
          Break;
        LName := LMatched[LK].Name;
        if LK = LSelIdx then
          LStyle := StyleFgBg(FTheme.Text, FTheme.Primary)
        else
          LStyle := ThemeStyleText(FTheme);
        LCol := 0;
        if LK = LSelIdx then
        begin
          ABuf.SetString(LCol, LRowBase, '▸ ', LStyle);
          LCol := LCol + 2;
        end
        else
        begin
          ABuf.SetString(LCol, LRowBase, '  ', LStyle);
          LCol := LCol + 2;
        end;
        ABuf.SetString(LCol, LRowBase, LMatched[LK].Icon + ' ', LStyle);
        LCol := LCol + System.Length(LMatched[LK].Icon) + 1;
        if LK = LSelIdx then
          ABuf.SetString(LCol, LRowBase, LName, LStyle)
        else if TuiSlashMatch(LFilter, LName, LHits) then
        begin
          LCol := LCol + WriteSlashName(ABuf, LRowBase, LCol, LName, LHits);
          LCol := LCol + 0;
        end
        else
          ABuf.SetString(LCol, LRowBase, LName, LStyle);
        LCol := LCol + System.Length(LName);
        if (LCol + 3 + System.Length(LMatched[LK].Desc) <
          ALayout.Scrollback.Width) and (LK <> LSelIdx) then
        begin
          LDesc := System.Copy(LMatched[LK].Desc, 1,
            ALayout.Scrollback.Width - LCol - 2);
          ABuf.SetString(ALayout.Scrollback.Width - System.Length(LDesc),
            LRowBase, LDesc, ThemeStyleSoft(FTheme));
        end;
        Inc(LK);
        Inc(LRowBase);
      end;
    end;
  end;
  { 提示行 }
  if LRowBase <= LHintRow then
  begin
    LText := '↑↓ 选择 · Tab 补全 · Enter 执行 · Esc 关闭';
    if System.Length(LText) > ALayout.Scrollback.Width then
      LText := System.Copy(LText, 1, ALayout.Scrollback.Width);
    ABuf.SetString(0, LHintRow, LText, ThemeStyleDim(FTheme));
  end;
  { filter 行（列表上方） }
  if LTopRow > ALayout.Scrollback.Y then
    Dec(LTopRow);
  LText := '/ ' + LFilter;
  ABuf.SetString(0, LTopRow, LText, ThemeStyleText(FTheme));
  { 覆盖区下方清残 }
  if LTopRow > ALayout.Scrollback.Y then
    ABuf.ClearRect(TRect.Make(0, ALayout.Scrollback.Y,
      ALayout.Scrollback.Width, LTopRow - ALayout.Scrollback.Y));
end;

procedure TuiSession.RenderSlashMenu(ABuf: TBuffer; const ALayout: TSessionLayout);
var
  LFilter: string;
  LHits: array[0..7] of Integer;
  LMatched: array of TSessionCommandMeta;
  LGroups: array of TSessionSlashGroup;
  LI, LK: Integer;
  LRowBase, LTopRow, LHintRow: Integer;
  LText: string;
  LStyle: TStyle;
  LGroup: TSessionSlashGroup;
  LSelIdx: Integer;
  LName: string;
  LCol: Integer;
  LDesc: string;
begin
  if not FState.Composer.SlashMode then
    Exit;
  if (ALayout.Subview.Height = 0) or (not WorkbenchActive(ALayout)) then
  begin
    { 窄/短档无子视图区：回退 scrollback 底部覆盖（WORKBENCH §5.2 修正后
      覆盖层仅窄档保留；宽档内嵌不遮消息） }
    RenderSlashOverlay(ABuf, ALayout);
    Exit;
  end;
  BuildSlashList(LMatched, LGroups, LSelIdx);
  LFilter := FState.Slash.Filter;
  { S20 内嵌：自顶向下写（filter 行 → 组头/命令 → 提示行固定最底）；
    内容超区高 → 列表顶部截断（不遮切换条/状态/消息区，WORKBENCH §5） }
  LTopRow := ALayout.Subview.Top;
  LHintRow := ALayout.Subview.Bottom - 1;
  LRowBase := LTopRow + 1;
  { 提示行（区高 1 时并入 filter 行尾部，见下方 filter 绘制） }
  if LHintRow > LTopRow then
  begin
    LText := '↑↓ 选择 · Tab 补全 · Enter 执行 · Esc 关闭';
    if System.Length(LText) > ALayout.Subview.Width then
      LText := System.Copy(LText, 1, ALayout.Subview.Width);
    ABuf.SetString(0, LHintRow, LText, ThemeStyleDim(FTheme));
  end;
  { 列表（空态单行） }
  if System.Length(LMatched) = 0 then
  begin
    if LRowBase < LHintRow then
    begin
      LText := 'no matching commands';
      if System.Length(LText) > ALayout.Subview.Width then
        LText := System.Copy(LText, 1, ALayout.Subview.Width);
      ABuf.SetString(0, LRowBase, LText, ThemeStyleDim(FTheme));
      Inc(LRowBase);
    end;
  end
  else
  begin
    LK := 0;
    for LI := 0 to System.Length(LGroups) - 1 do
    begin
      LGroup := LGroups[LI];
      { 组头（区高不足则停，余项不显示） }
      if LRowBase >= LHintRow then
        Break;
      LText := '  ' + TuiSlashGroupName(LGroup);
      if System.Length(LText) > ALayout.Subview.Width then
        LText := System.Copy(LText, 1, ALayout.Subview.Width);
      ABuf.SetString(0, LRowBase, LText, ThemeStyleDim(FTheme));
      Inc(LRowBase);
      { 组内命令 }
      while (LK < System.Length(LMatched)) and (LMatched[LK].Group = LGroup) do
      begin
        if LRowBase >= LHintRow then
          Break;
        LName := LMatched[LK].Name;
        if LK = LSelIdx then
          LStyle := StyleFgBg(FTheme.Text, FTheme.Primary)
        else
          LStyle := ThemeStyleText(FTheme);
        LCol := 0;
        { ▸ 或缩进 + 图标 }
        if LK = LSelIdx then
        begin
          ABuf.SetString(LCol, LRowBase, '▸ ', LStyle);
          LCol := LCol + 2;
        end
        else
        begin
          ABuf.SetString(LCol, LRowBase, '  ', LStyle);
          LCol := LCol + 2;
        end;
        ABuf.SetString(LCol, LRowBase, LMatched[LK].Icon + ' ', LStyle);
        LCol := LCol + System.Length(LMatched[LK].Icon) + 1;
        { 命令名 + fuzzy 命中反色 }
        if LK = LSelIdx then
          ABuf.SetString(LCol, LRowBase, LName, LStyle)
        else if TuiSlashMatch(LFilter, LName, LHits) then
        begin
          LCol := LCol + WriteSlashName(ABuf, LRowBase, LCol, LName, LHits);
          LCol := LCol + 0;
        end
        else
          ABuf.SetString(LCol, LRowBase, LName, LStyle);
        LCol := LCol + System.Length(LName);
        { 描述（宽裕时右对齐；选中行不显描述，省宽度给 ▸） }
        if (LCol + 3 + System.Length(LMatched[LK].Desc) <
          ALayout.Subview.Width) and (LK <> LSelIdx) then
        begin
          LDesc := System.Copy(LMatched[LK].Desc, 1,
            ALayout.Subview.Width - LCol - 2);
          ABuf.SetString(ALayout.Subview.Width - System.Length(LDesc),
            LRowBase, LDesc, ThemeStyleSoft(FTheme));
        end;
        Inc(LK);
        Inc(LRowBase);
      end;
    end;
  end;
  { filter 行（子视图区顶行，固定可见） }
  LText := '/ ' + LFilter;
  if LHintRow <= LTopRow then
    LText := LText + '  · Esc 关闭';
  ABuf.SetString(0, ALayout.Subview.Top, LText, ThemeStyleText(FTheme));
  LCol := System.Length(LText);
  if (LSelIdx >= 0) and (LSelIdx < System.Length(LMatched)) then
  begin
    LText := '  ▸ ' + LMatched[LSelIdx].Name + '  ' +
      LMatched[LSelIdx].Desc;
    if LCol + System.Length(LText) < ALayout.Subview.Width then
      ABuf.SetString(LCol, ALayout.Subview.Top, LText,
        ThemeStyleSoft(FTheme));
  end;
  { 列表区顶部清残（filter 行之下、列表未及处） }
  if LRowBase < LHintRow then
    ABuf.ClearRect(TRect.Make(ALayout.Subview.X, LRowBase,
      ALayout.Subview.Width, LHintRow - LRowBase));
end;


{ S20 子视图内容：todo / plan / subagents（slash 由 RenderSlashMenu 负责）。
  空态显示占位文本；数据列表从子视图区顶行起写 }
procedure TuiSession.RenderSubview(ABuf: TBuffer; const ALayout: TSessionLayout);
begin
  if (ALayout.Subview.Height = 0) or (not WorkbenchActive(ALayout)) then
    Exit;
  case FState.Subview of
    svComposer:
      ABuf.ClearRect(ALayout.Subview);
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

{ todo 行样式（刀 22 四态，锚 grok minimal todo.rs：
  pending 灰 · in_progress 强调 · completed/cancelled 弱化） }
function TodoLineStyle(const S: string; const T: TSessionTheme): TStyle;
begin
  case S of
    'in_progress': Result := ThemeStyleFocus(T);
    'completed', 'cancelled': Result := ThemeStyleDim(T);
    else Result := ThemeStyleSoft(T);
  end;
end;

{ todo 状态 glyph（锚 grok：□ 待办 · ▶ 进行中 · ✓ 完成 · ✗ 取消） }
function TodoMark(const S: string): string;
begin
  case S of
    'in_progress': Result := '▶';
    'completed': Result := '✓';
    'cancelled': Result := '✗';
    else Result := '□';
  end;
end;

{ todo 优先级标记（B2：模型锚 grok TodoPriority 三档；展示自定统一前后缀） }
function TodoPriorityMark(const S: string): string;
begin
  case S of
    'high': Result := '[高]';
    'low': Result := '[低]';
    else Result := '[中]';
  end;
end;

procedure TuiSession.RenderTodoView(ABuf: TBuffer; const ALayout: TSessionLayout);
var
  LI: Integer;
  LRow: Integer;
  LText: string;
  LStyle: TStyle;
  LOpen, LMore: Integer;
begin
  LRow := ALayout.Subview.Top;
  if System.Length(FState.Todo) = 0 then
  begin
    LText := '暂无待办';
    if System.Length(LText) > ALayout.Subview.Width then
      LText := System.Copy(LText, 1, ALayout.Subview.Width);
    ABuf.SetString(ALayout.Subview.X, LRow, LText, ThemeStyleDim(FTheme));
    Exit;
  end;
  { B4：全完成紧凑（一行审计位；锚 grok minimal 全完成隐藏，code888 留一行） }
  LOpen := 0;
  for LI := 0 to System.Length(FState.Todo) - 1 do
    if (FState.Todo[LI].Status = 'pending') or
       (FState.Todo[LI].Status = 'in_progress') then
      Inc(LOpen);
  if LOpen = 0 then
  begin
    LText := '✓ 全部完成（共' + IntToStr(System.Length(FState.Todo)) + '项）';
    if System.Length(LText) > ALayout.Subview.Width then
      LText := System.Copy(LText, 1, ALayout.Subview.Width);
    ABuf.SetString(ALayout.Subview.X, LRow, LText, ThemeStyleDim(FTheme));
    Exit;
  end;
  { 溢出：末行让位 +N more（锚 grok minimal MAX_TODO_ROWS 溢出提示） }
  for LI := 0 to System.Length(FState.Todo) - 1 do
  begin
    if LRow >= ALayout.Subview.Bottom then
      Break;
    LMore := System.Length(FState.Todo) - LI;
    if (LMore > 1) and (LRow = ALayout.Subview.Bottom - 1) then
    begin
      { 末行让位溢出提示 }
      LText := '… +' + IntToStr(LMore) + ' more';
      if System.Length(LText) > ALayout.Subview.Width then
        LText := System.Copy(LText, 1, ALayout.Subview.Width);
      ABuf.SetString(ALayout.Subview.X + 1, LRow, LText,
        ThemeStyleDim(FTheme));
      Break;
    end;
    LStyle := TodoLineStyle(FState.Todo[LI].Status, FTheme);
    LText := TodoMark(FState.Todo[LI].Status) +
      TodoPriorityMark(FState.Todo[LI].Priority) + ' ' +
      FState.Todo[LI].Content;
    if System.Length(LText) > ALayout.Subview.Width then
      LText := System.Copy(LText, 1, ALayout.Subview.Width);
    ABuf.SetString(ALayout.Subview.X + 1, LRow, LText, LStyle);
    { B4：选中行 X 列画 ❯（该列本为空，内容零位移） }
    if LI = FTodoSel then
      ABuf.SetString(ALayout.Subview.X, LRow, '❯', ThemeStyleFocus(FTheme));
    Inc(LRow);
  end;
end;

{ 刀 22: plan 视图——最近 plan 工具内容多行展示（子视图区内逐行截断；
  空态占位提示 agent 可调 plan 工具） }
procedure TuiSession.RenderPlanView(ABuf: TBuffer; const ALayout: TSessionLayout);
var
  LRow, LI, LStart, LEnd: Integer;
  LText: string;
begin
  LRow := ALayout.Subview.Top;
  if FState.Plan = '' then
  begin
    LText := '暂无计划（agent 调 plan 工具提交）';
    if System.Length(LText) > ALayout.Subview.Width then
      LText := System.Copy(LText, 1, ALayout.Subview.Width);
    ABuf.SetString(ALayout.Subview.X, LRow, LText, ThemeStyleDim(FTheme));
    Exit;
  end;
  { 按行切分（#10/#13 兼容）；逐行写入，超区截断 }
  LStart := 1;
  LI := 0;
  while (LStart <= System.Length(FState.Plan)) and
        (LRow < ALayout.Subview.Bottom) do
  begin
    LEnd := LStart;
    while (LEnd <= System.Length(FState.Plan)) and
          (FState.Plan[LEnd] <> #10) and (FState.Plan[LEnd] <> #13) do
      Inc(LEnd);
    LText := System.Copy(FState.Plan, LStart, LEnd - LStart);
    if System.Length(LText) > ALayout.Subview.Width then
      LText := System.Copy(LText, 1, ALayout.Subview.Width);
    ABuf.SetString(ALayout.Subview.X + 1, LRow, LText, ThemeStyleText(FTheme));
    Inc(LRow);
    Inc(LI);
    { 跳过换行符（含 CRLF 双字符） }
    while (LEnd <= System.Length(FState.Plan)) and
          ((FState.Plan[LEnd] = #10) or (FState.Plan[LEnd] = #13)) do
      Inc(LEnd);
    LStart := LEnd;
  end;
end;

procedure TuiSession.RenderSubagentsView(ABuf: TBuffer;
  const ALayout: TSessionLayout);
var
  LI: Integer;
  LRow: Integer;
  LText: string;
begin
  LRow := ALayout.Subview.Top;
  if System.Length(FState.Side.Subagents) = 0 then
  begin
    LText := '无运行子代理';
    if System.Length(LText) > ALayout.Subview.Width then
      LText := System.Copy(LText, 1, ALayout.Subview.Width);
    ABuf.SetString(ALayout.Subview.X, LRow, LText, ThemeStyleDim(FTheme));
    Exit;
  end;
  for LI := 0 to System.Length(FState.Side.Subagents) - 1 do
  begin
    if LRow >= ALayout.Subview.Bottom then
      Break;
    LText := FState.Side.Subagents[LI].Name;
    if System.Length(LText) > ALayout.Subview.Width - 2 then
      LText := System.Copy(LText, 1, ALayout.Subview.Width - 2);
    ABuf.SetString(ALayout.Subview.X + 1, LRow, LText,
      ThemeStyleText(FTheme));
    Inc(LRow);
  end;
end;

{ fuzzy 命中子串反色（write 分段；返回写过的列数） }
function TuiSession.WriteSlashName(ABuf: TBuffer; ARow: Integer; ACol: Integer;
  const AName: string; const AHits: array of Integer): Integer;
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
      ABuf.SetString(ACol, ARow, LSeg, ThemeStyleText(FTheme));
      Inc(ACol, System.Length(LSeg));
      Inc(Result, System.Length(LSeg));
    end;
    LSeg := System.Copy(AName, LByte, 1);
    ABuf.SetString(ACol, ARow, LSeg, StyleInverted(ThemeStyleText(FTheme)));
    Inc(ACol, System.Length(LSeg));
    Inc(Result, System.Length(LSeg));
    LPrev := LByte + 1;
  end;
  if LPrev <= System.Length(AName) then
  begin
    LSeg := System.Copy(AName, LPrev, System.Length(AName) - LPrev + 1);
    ABuf.SetString(ACol, ARow, LSeg, ThemeStyleText(FTheme));
    Inc(Result, System.Length(LSeg));
  end;
end;

procedure TuiSession.Render(ABuf: TBuffer);
var
  L: TSessionLayout;
  LTotal: Int64;
  LTrack: TRect;
  LRegion: TSessionScrollRegion;
begin
  { S19：输入行数（多行编辑器行数）→ Workbench 动态高 }
  L := TuiLayout(ABuf.Width, ABuf.Height, FState.PanelsVisible,
    FEditor.LineCount);
  FViewH := L.Scrollback.Height;
  FViewTop := L.Scrollback.Y;   { 刀 45：滚动区屏幕首行（鼠标换算基准） }
  { S21：自动隐藏（§4）——可见 >= 总行 → 滚动条不渲染，槽位回收给内容
    （内容全宽）；否则右侧 1 列给滚动条，wrap 宽 -1 }
  LTotal := FModel.TotalRows;
  FScrollbarActive := LTotal > L.Scrollback.Height;
  if FScrollbarActive then
  begin
    FModel.SetWrapWidth(ABuf.Width - 1);
    LTrack := TRect.Make(L.Scrollback.X + L.Scrollback.Width - 1,
      L.Scrollback.Y, 1, L.Scrollback.Height);
    { 刀 45：槽位 rect 与鼠标同系——命中测试存视口坐标（Y=0 = 滚动区首行）；
      渲染（FScrollCtrl.Render）仍用 buffer 坐标 LTrack }
    FScrollbarTrack := TRect.Make(LTrack.X, 0, 1, LTrack.Height);
  end
  else
  begin
    FModel.SetWrapWidth(ABuf.Width);
    LTrack := Default(TRect);
  end;
  { 未读行追踪：follow 消费增量；fixed 累计；t17b 经 view 转接面 }
  if SessionViewIsFollow(FState.View) then
  begin
    FUnseenRows := 0;
    FLastSeenRows := LTotal;
  end
  else if LTotal > FLastSeenRows then
    FUnseenRows := LTotal - FLastSeenRows;
  { D3：滚动区尺寸落定 → 本帧导航环状态（RenderViewport 前） }
  UpdateNavRing(L);
  RenderViewport(ABuf, L);
  if FScrollbarActive then
  begin
    LRegion := Default(TSessionScrollRegion);
    LRegion.Total := LTotal;
    LRegion.Visible := L.Scrollback.Height;
    LRegion.Offset := ViewRow0(L.Scrollback.Height);
    FScrollCtrl.Render(ABuf, LTrack, LRegion, FTheme);
  end;
  RenderSide(ABuf, L);
  RenderHint(ABuf, L);
  RenderStatusLine(ABuf, L);
  RenderComposer(ABuf, L);
  if FState.Modal.Root <> '' then
    RenderModal(ABuf, L)
  else if FState.Recent.Open then
    RenderRecentPicker(ABuf, L)
  else if FCompletionOpen then
    RenderCompletion(ABuf, L)
  else
    RenderSlashMenu(ABuf, L);
  RenderSubview(ABuf, L);
  if FConfirmOpen then
    RenderConfirmBox(ABuf, L);
  { Wave 4 刀 13：复核 overlay 最顶（模态/确认之上；决策键独占） }
  if FReview.Open then
    RenderReviewOverlay(ABuf, L);
end;

function TuiSideFromSnapshot(const ASnap: TSessionSnapshot): TTuiSideExt;
var
  LM, LP: Integer;
  LName: string;
  LSeen: Integer;
  LFound: Boolean;
  LI: Integer;
begin
  Result := Default(TTuiSideExt);
  for LM := System.Length(ASnap.Messages) - 1 downto 0 do
  begin
    for LP := System.Length(ASnap.Messages[LM].Parts) - 1 downto 0 do
      if ASnap.Messages[LM].Parts[LP].Kind = pkToolUse then
      begin
        LName := ASnap.Messages[LM].Parts[LP].ToolUse.Name;
        if LName = '' then
          Continue;
        LFound := False;
        for LI := 0 to System.Length(Result.RecentTools) - 1 do
          if Result.RecentTools[LI] = LName then
          begin
            LFound := True;
            Break;
          end;
        if not LFound then
        begin
          LSeen := System.Length(Result.RecentTools);
          System.SetLength(Result.RecentTools, LSeen + 1);
          Result.RecentTools[LSeen] := LName;
          if System.Length(Result.RecentTools) >= kMaxRecentTools then
            Exit;
        end;
      end;
  end;
  { S32: 子代理面板数据源——run_agent 调用配对 tool_result }
  Result.Subagents := TuiSubagentsFromSnapshot(ASnap);
end;

{ ── S32: subagents 派生 ─────────────────────────────────────────────────── }

{ 从 tool_use 输入 JSON 提取 prompt 首行（仅字符串扫描，展示级） }
function SubagentPromptFirstLine(const AInput: string): string;
const
  KMark = '"prompt"';
var
  LPos, LEnd: Integer;
begin
  Result := '';
  LPos := System.Pos(KMark, AInput);
  if LPos = 0 then
    Exit;
  LPos := System.Pos('"', AInput, LPos + System.Length(KMark));
  if LPos = 0 then
    Exit;
  LPos := LPos + 1;
  { 到下一个未转义引号 }
  LEnd := LPos;
  while LEnd <= System.Length(AInput) do
  begin
    if (AInput[LEnd] = '"') and ((LEnd = LPos) or (AInput[LEnd - 1] <> '\')) then
      Break;
    Inc(LEnd);
  end;
  Result := System.Copy(AInput, LPos, LEnd - LPos);
  { 首行截断 }
  LPos := System.Pos(#10, Result);
  if LPos > 0 then
    Result := System.Copy(Result, 1, LPos - 1);
end;

{ S32: run_agent 调用 → 子代理条目（S27 配对模式）。
  单遍收集 + Id 索引配对 + 预分配：先计数预分配 Run/Res 数组，一遍填入，
  再对 Run 查 Res 小表（R×Res，免 N+1 全消息重扫）；Result 一次预分配按序填。 }
function TuiSubagentsFromSnapshot(const ASnap: TSessionSnapshot): TSubagentInfoArray;
var
  LM, LP, LI, LN, LRunN, LResN, LCap, LFill: Integer;
  LRunMsg: array of Integer;
  LRunInput: array of string;
  LRunId: array of string;
  LResId: array of string;
  LResOk: array of Boolean;
  LResMsg: array of Integer;
  LFound: Boolean;
  LOk: Boolean;
  LFoundMsg: Integer;
  LOwner: TSubagentInfo;
begin
  Result := nil;
  LRunN := 0;
  LResN := 0;
  for LM := 0 to System.Length(ASnap.Messages) - 1 do
    for LP := 0 to System.Length(ASnap.Messages[LM].Parts) - 1 do
    begin
      if (ASnap.Messages[LM].Parts[LP].Kind = pkToolUse) and
        (ASnap.Messages[LM].Parts[LP].ToolUse.Name = 'run_agent') then
        Inc(LRunN);
      if ASnap.Messages[LM].Parts[LP].Kind = pkToolResult then
        Inc(LResN);
    end;
  if LRunN = 0 then
    Exit;
  System.SetLength(LRunMsg, LRunN);
  System.SetLength(LRunInput, LRunN);
  System.SetLength(LRunId, LRunN);
  System.SetLength(LResId, LResN);
  System.SetLength(LResOk, LResN);
  System.SetLength(LResMsg, LResN);
  LRunN := 0;
  LResN := 0;
  for LM := 0 to System.Length(ASnap.Messages) - 1 do
    for LP := 0 to System.Length(ASnap.Messages[LM].Parts) - 1 do
    begin
      if (ASnap.Messages[LM].Parts[LP].Kind = pkToolUse) and
        (ASnap.Messages[LM].Parts[LP].ToolUse.Name = 'run_agent') then
      begin
        LRunMsg[LRunN] := LM;
        LRunInput[LRunN] := string(ASnap.Messages[LM].Parts[LP].ToolUse.Input);
        LRunId[LRunN] := ASnap.Messages[LM].Parts[LP].ToolUse.Id;
        Inc(LRunN);
      end;
      if ASnap.Messages[LM].Parts[LP].Kind = pkToolResult then
      begin
        LResId[LResN] := ASnap.Messages[LM].Parts[LP].ToolResult.Id;
        LResOk[LResN] := ASnap.Messages[LM].Parts[LP].ToolResult.Ok;
        LResMsg[LResN] := LM;
        Inc(LResN);
      end;
    end;
  LCap := LRunN;
  if LCap > kMaxSubagents then
    LCap := kMaxSubagents;
  System.SetLength(Result, LCap);
  LFill := 0;
  for LN := 0 to LRunN - 1 do
  begin
    if LFill >= kMaxSubagents then
      Break;
    LFound := False;
    LOk := True;
    LFoundMsg := LRunMsg[LN];
    for LI := 0 to LResN - 1 do
      if LResId[LI] = LRunId[LN] then
      begin
        if not LFound then
          LFoundMsg := LResMsg[LI];
        LFound := True;
        if not LResOk[LI] then
          LOk := False;
      end;
    if not LFound then
      LOwner.Status := ssRunning
    else if LOk then
      LOwner.Status := ssDone
    else
      LOwner.Status := ssFailed;
    LOwner.Id := 'subagent-' + IntToStr(LN + 1);
    LOwner.Name := SubagentPromptFirstLine(LRunInput[LN]);
    if LOwner.Name = '' then
      LOwner.Name := '(task)';
    LOwner.StartedAt := LRunMsg[LN] * 0.5;
    if LOwner.Status = ssRunning then
      LOwner.DoneAt := 0
    else
      LOwner.DoneAt := LFoundMsg * 0.5;
    LOwner.TokensUsed := 0;
    Result[LFill] := LOwner;
    Inc(LFill);
  end;
  if LFill < LCap then
    System.SetLength(Result, LFill);
end;

function TuiTodoFromSnapshot(const ASnap: TSessionSnapshot): TTodoItemArray;
var
  LM, LP, LI, LXA, LXB: Integer;
  LId: string;
  LInFlight: array of Boolean;
  LIdx: Integer;
  LFoundTodo: Boolean;
  LExplicit: TTodoItemArray;
  LDoc: IJsonDocument;
  LItems, LItem, LCV, LSV, LPV: TJsonValue;
  LN, LI2: Integer;
  LStatus, LPriority: string;
begin
  Result := nil;

  { 第一级：最近一次 todo 工具调用（全量替换清单）→ 显式四态。
    历史调用忽略（清单以最新为准）；从未调用过 → 回退派生。 }
  LFoundTodo := False;
  LInFlight := nil;
  for LM := 0 to System.Length(ASnap.Messages) - 1 do
    for LP := 0 to System.Length(ASnap.Messages[LM].Parts) - 1 do
      if (ASnap.Messages[LM].Parts[LP].Kind = pkToolUse) and
         (ASnap.Messages[LM].Parts[LP].ToolUse.Name = 'todo') then
      begin
        LFoundTodo := True;
        LExplicit := nil;
        if ASnap.Messages[LM].Parts[LP].ToolUse.Input <> '' then
        begin
          TryJsonParse(ASnap.Messages[LM].Parts[LP].ToolUse.Input, LDoc);
          if Assigned(LDoc) and LDoc.Root.IsObject then
          begin
            LItems := LDoc.Root.ObjectGet('items');
            if LItems.IsValid and (LItems.Kind = jnkArray) then
            begin
              LN := Integer(LItems.ArrayLen);
              if LN > kMaxTodos then
                LN := kMaxTodos;
              System.SetLength(LExplicit, 0);
              for LI2 := 0 to LN - 1 do
              begin
                LItem := LItems.ArrayGet(LI2);
                if (not LItem.IsValid) or (not LItem.IsObject) then
                  Continue;
                LCV := LItem.ObjectGet('content');
                if (not LCV.IsValid) or (LCV.Kind <> jnkString) or
                   (LCV.AsStr.ToString = '') then
                  Continue;
                System.SetLength(LExplicit, System.Length(LExplicit) + 1);
                LExplicit[System.Length(LExplicit) - 1].Content :=
                  LCV.AsStr.ToString;
                LSV := LItem.ObjectGet('status');
                LStatus := 'pending';
                if LSV.IsValid and (LSV.Kind = jnkString) then
                  case LSV.AsStr.ToString of
                    'in_progress', 'completed', 'cancelled':
                      LStatus := LSV.AsStr.ToString;
                  end;
                LExplicit[System.Length(LExplicit) - 1].Status := LStatus;
                LPV := LItem.ObjectGet('priority');
                LPriority := 'medium';
                if LPV.IsValid and (LPV.Kind = jnkString) then
                  case LPV.AsStr.ToString of
                    'high', 'low':
                      LPriority := LPV.AsStr.ToString;
                  end;
                LExplicit[System.Length(LExplicit) - 1].Priority := LPriority;
              end;
            end;
          end;
        end;
        Result := LExplicit;   { 覆盖：最后解析的 = 最近调用 }
      end;
  if LFoundTodo then
    Exit;

  { 第二级（回退）：未配对 tool_use 派生——「进行中工具」视图。
    映射四态：running→in_progress、done→completed、pending→pending。 }
  LIdx := 0;
  { 第一遍：按序登记每个 tool_use 的配对标记 }
  for LM := 0 to System.Length(ASnap.Messages) - 1 do
    for LP := 0 to System.Length(ASnap.Messages[LM].Parts) - 1 do
      if ASnap.Messages[LM].Parts[LP].Kind = pkToolUse then
      begin
        LId := ASnap.Messages[LM].Parts[LP].ToolUse.Id;
        System.SetLength(LInFlight, System.Length(LInFlight) + 1);
        LInFlight[System.Length(LInFlight) - 1] := True;
        { 配对：同消息内 tool_use 之后的 part；不同消息整条扫描 }
        for LI := LM to System.Length(ASnap.Messages) - 1 do
          if LI = LM then
            for LXA := 0 to System.Length(ASnap.Messages[LI].Parts) - 1 do
              if (ASnap.Messages[LI].Parts[LXA].Kind = pkToolResult) and
                (ASnap.Messages[LI].Parts[LXA].ToolResult.Id = LId) then
                LInFlight[System.Length(LInFlight) - 1] := False
          else
            for LXB := 0 to System.Length(ASnap.Messages[LI].Parts) - 1 do
              if (ASnap.Messages[LI].Parts[LXB].Kind = pkToolResult) and
                (ASnap.Messages[LI].Parts[LXB].ToolResult.Id = LId) then
                LInFlight[System.Length(LInFlight) - 1] := False;
      end;
  { 第二遍：重新扫描，未配对 → todo（in_progress）；配对者不显示 }
  LIdx := 0;
  for LM := 0 to System.Length(ASnap.Messages) - 1 do
    for LP := 0 to System.Length(ASnap.Messages[LM].Parts) - 1 do
      if ASnap.Messages[LM].Parts[LP].Kind = pkToolUse then
      begin
        if (System.Length(LInFlight) > LIdx) and LInFlight[LIdx] then
        begin
          if System.Length(Result) >= kMaxTodos then
            Exit;
          System.SetLength(Result, System.Length(Result) + 1);
          Result[System.Length(Result) - 1].Status := 'in_progress';
          Result[System.Length(Result) - 1].Priority := 'medium';
          Result[System.Length(Result) - 1].Content :=
            ASnap.Messages[LM].Parts[LP].ToolUse.Name;
        end;
        Inc(LIdx);
      end;
end;

{ 刀 22：最近 plan 工具调用 content（宽容解析；最后一次覆盖）。
  B3b：配对失败结果（拒绝/执行错）的提案不展示——回退到最近成功/在飞版本；
  无配对（在飞待批）照常展示（用户要看全文才能批）。denied 记录留事件流。 }
function TuiPlanFromSnapshot(const ASnap: TSessionSnapshot): string;
var
  LM, LP, LQ, LR: Integer;
  LDoc: IJsonDocument;
  LCV: TJsonValue;
  LId: string;
  LDenied, LFound: Boolean;
begin
  Result := '';
  for LM := 0 to System.Length(ASnap.Messages) - 1 do
    for LP := 0 to System.Length(ASnap.Messages[LM].Parts) - 1 do
      if (ASnap.Messages[LM].Parts[LP].Kind = pkToolUse) and
         (ASnap.Messages[LM].Parts[LP].ToolUse.Name = 'plan') then
      begin
        { 配对同 Id 的 tool_result（同消息后部 + 后续消息；S27 同构扫描） }
        LId := ASnap.Messages[LM].Parts[LP].ToolUse.Id;
        LDenied := False;
        LFound := False;
        for LQ := LM to System.Length(ASnap.Messages) - 1 do
        begin
          if LFound then
            Break;
          for LR := 0 to System.Length(ASnap.Messages[LQ].Parts) - 1 do
          begin
            if (LQ = LM) and (LR <= LP) then
              Continue;
            if (ASnap.Messages[LQ].Parts[LR].Kind = pkToolResult) and
               (ASnap.Messages[LQ].Parts[LR].ToolResult.Id = LId) then
            begin
              LDenied := not ASnap.Messages[LQ].Parts[LR].ToolResult.Ok;
              LFound := True;
              Break;
            end;
          end;
        end;
        if LDenied then
          Continue;
        if ASnap.Messages[LM].Parts[LP].ToolUse.Input = '' then
          Continue;
        TryJsonParse(ASnap.Messages[LM].Parts[LP].ToolUse.Input, LDoc);
        if not Assigned(LDoc) then
          Continue;
        if not LDoc.Root.IsObject then
          Continue;
        LCV := LDoc.Root.ObjectGet('content');
        if LCV.IsValid and (LCV.Kind = jnkString) then
          Result := LCV.AsStr.ToString;
      end;
end;

end.
