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
  code888.tui.scrollback.model,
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
  { SESSION-TREE 左栏（模型 + 整列渲染；与上方 code888.tui.tree 单会话
    响应树不同域，符号前缀 Tree* 一致无冲突） }
  code888.tui.sessiontree,
  code888.tui.sessiontree.view,
  { S45b 折叠态归一单源（落盘协议在 foldpersist，本单元只消费归一） }
  code888.tui.foldpersist,
  code888.tui.complete,
  code888.tui.statusproc,
  code888.tui.session.state,
  code888.tui.session.clipboard,
  code888.tui.session.composer,
  code888.tui.session.export,
  code888.tui.session.picker,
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
  TSessionScrollState = code888.tui.session.view.TSessionScrollState;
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

{ 纯函数单源索引（实现皆在 facet，切面即真源；本单元零转发）：
  快照派生 Side/Subagents/Todo/Plan → session.derive；
  复制 Eligible/HintText/BuildClipboard → session.clipboard；
  拒因解析 ConfirmFeedbackOf → session.state(SessionConfirmFeedbackOf)；
  倒计时衰减 RetryDecayS → session.state(SessionRetryDecayS)；
  待办行语义 → session.view(SessionViewTodo*)。 }

type
  { 刀 44：hover 目标枚举单源见 session.view（THoverTarget；
    此处别名沿用，调用点零改）。 }
  THoverTarget = code888.tui.session.view.THoverTarget;

  TuiSession = class
  private
    { Facet 分区（组合根契约）：本类仅持 Model/Renderer/State owner 引用并做
      事件→dispatch→渲染装配，不新增状态/逻辑；新增一律归 facet 单元。
      分区：渲染(view)/输入·补全/picker/剪贴板/hover·mermaid/树/模态。
      纯逻辑单源委托：picker 分组→session.picker，折叠查询/切换→session.mermaid，
      快照派生→session.derive，导出载荷→session.export，
      复制策略/出口决策/hint 生命周期→session.clipboard，
      几何/截断→session.view，
      快照守卫/衰减/hint/todo/confirm→session.state，
      输入分类/slash→session.input。
      公开面仅暴露装配必需签名，不透出 facet 内部状态。 }
    FModel: TSessionModel;       { 只读投影源；owner }
    { K65/K66/t16 流式快照装配单源见 session.state（TSessionStreamState
      值语义；在飞尾/快照存档/守卫/快慢计数七件同生共灭）。 }
    FStream: TSessionStreamState;
    FRenderer: TSessionRenderer; { owner }
    FState: TTuiState;
    FTheme: TSessionTheme;
    { S19/刀 45 视口几何装配单源见 session.state（TSessionViewport
      值语义；Render 每帧落账，鼠标/滚动消费）。 }
    FViewport: TSessionViewport;
    { S13b 文本选择交互态（不进 reducer：临时鼠标状态，无命令语义） }
    FSelection: TSessionSelection;
    { S13b 鼠标点选装配单源见 session.state（TSessionClick 值语义；
      连击/释放时刻/按下位/拖选会话；选区记录叶单元拥有，不入装配）。 }
    FClick: TSessionClick;
    { S21 滚动条交互装配单源见 scroll 切面（TSessionScrollState
      值语义；拖拽/命中/活动/槽位四件同生共灭；控制器实例仍本类持有）。 }
    FScroll: TSessionScrollState;
    FScrollCtrl: TSessionScrollCtrl;       { S21 统一滚动控制器（数学全委托 core） }
    FTree: TSessionResponseTree;            { S22 消息响应树缓存（SetSnapshot 重建） }
    { S46 跟随锚点装配单源见 session.state（TSessionFollowAnchor
      值语义；边框滞留/收敛余量/世代三件同生共灭；ViewRow0 消费）。 }
    FFollow: TSessionFollowAnchor;
    { D3 导航环装配单源见 session.state（TSessionNavRing 值语义；
      可见/跃迁/环区/tick 表/当前/hover/终态缓存七件同生共灭；
      UpdateNavRing 每帧填充，span 循环同读）。 }
    FNav: TSessionNavRing;
    { S24/S26/K62 picker 数据装配单源见 session.picker（TSessionPickerData
      值语义；元镜像/过滤映射/小写列/滚动顶/now/武装/预览十件同生共灭；
      删除回调钩子仍本类持有，不入装配）。 }
    FPicker: TSessionPickerData;
    { S43/S44 模态缓存装配单源见 session.export（TSessionModalCache
      值语义；查询/候选/结果/统计四件同生共灭）。 }
    FModalCache: TSessionModalCache;
    { SESSION-TREE 左树装配（SESSION-TREE.md §2/§6）：会话镜像（只读 meta
      派生，ListRecent 注入）/ 项目分组（派生）/ 视口首行（行号空间）/
      当前会话 Id（SetSnapshot 落账，供 Loaded 与 no-op 恢复判据）四件同生
      共灭；选中在 reducer（FState.Tree.Sel），视口 Top 会话侧持有
      （与 picker ScrollTop 同分工）。 }
    FTreeSessions: TTreeSessionArray;
    { 过滤串变更时重新过滤的**源**（未过滤全量；只读 meta 派生一次）。
      FTreeSessions 是当前可见子集（= TreeFilter(FTreeSource, Filter)），
      渲染/命中/导航一律用可见子集；改串时从源重算，零 I/O、不重派生。 }
    FTreeSource: TTreeSessionArray;
    FTreeProjects: TTreeProjectArray;
    FTreeTop: Integer;
    FTreeCurrentId: string;
    { 搜索框聚焦（瞬时交互态，与 hover/拖拽同类会话侧持有：点搜索框或
      Ctrl+F 进，Esc 清空退出，Enter 提交退出；键路单源
      SessionTreeSearchKeyOp）。过滤串本身在 FState.Tree.Filter（reducer
      持有，经 taTreeFilterSet 落账）。 }
    FTreeSearch: Boolean;
    FTreeRect: TRect;        { 最近一帧左树 rect（键路/视口判据） }
    { SESSION-TREE 鼠标面：指针命中面（TreeHitTest 产出，渲染与决策共用
      同一份；thkNone = 无 hover）+ 树内滚动条拖拽态（TuiScrollState 值
      语义，与主区 FScroll 同分工：几何全委托 FScrollCtrl）。 }
    FTreeHit: TTreeHit;
    FTreeScroll: TSessionScrollState;
    { SESSION-TREE：最近一帧主列左缘（左树在场 = 32，否则 0）。消息绘制
      起点与鼠标命中都以此为基准——树带内的点击不命中消息文本。 }
    FMainX: Integer;
    { S33 输入框自动补全装配单源见 complete 切面（TSessionCompletionBox
      值语义；session 私有交互态，不入 reducer；目录条目由桥注入）。 }
    FCompletionBox: TSessionCompletionBox;
    { B4 todo 子视图选中装配单源见 session.state（TSessionTodoSel
      值语义；纯交互态，不入 reducer；跨 turn 按原索引保持）。 }
    FTodoSel: TSessionTodoSel;
    { B3a confirm 模态装配单源见 session.state（TSessionConfirmBox
      值语义；问询真源在桥，此处只存展示文本 + 开关；不入 reducer）。 }
    FConfirm: TSessionConfirmBox;
    { 剪贴板通道装配单源见 session.clipboard（TSessionClipboardCfg
      值语义；发布层注入 Detect；默认 cmNone 静默）。 }
    FClipCfg: TSessionClipboardCfg;
    FCopySink: TCopySink;           { 刀 48：复制发射测试钩子（nil = 走 core） }
    { 刀 62 picker 删除回调（nil = 无删除能力，Ctrl+D 忽略；装配外独立持有）。 }
    FOnPickerDelete: TDeleteSessionFn;
    { K84：picker 行内重命名子模态（opencode DialogSessionRename 锚——
      预填当前题 + Enter 提交 / Esc 取消；编辑器复用 core IInputEditor） }
    FRenameMode: Boolean;
    FRenameEditor: IInputEditor;
    FRenameTarget: Integer;   { FPicker.Filtered 下标 }
    FRenameFailHint: Boolean;
    FOnPickerRename: TPickerRenameFn;
    { K93：picker 跨根迁移子模态（opencode dialog-move-session 锚；与
      rename 模态互斥共用单行编辑器——键路先到先消费结构保证不同时活动） }
    FMoveMode: Boolean;
    FMoveWithChanges: Boolean;   { K99：Ctrl+T 切换——随迁未提交变更 }
    FMoveTarget: Integer;     { FPicker.Metas 下标 }
    FMoveFailHint: Boolean;
    FOnPickerMove: TPickerMoveFn;
    { 刀 50：复制结果瞬态 hint 装配单源见 session.clipboard
      （TSessionCopyHint 值语义；状态行前插段；loop AdvanceCopyHint
      过期翻转驱动重渲）。 }
    FCopy: TSessionCopyHint;
    { K83：重试瞬态提示展示态（快照派生——SetSnapshot 随 ASnap.RetryNote
      换装；''=无。无独立时钟，快照即真相） }
    FRetryNote: string;
    { K88：倒计时衰减装配单源见 session.state（TSessionRetryCountdown
      值语义；FRetryNote 为快照派生薄镜，装配内 Note 同源）。 }
    FRetry: TSessionRetryCountdown;
    { 刀 37/47 模态命中装配单源见 session.state（TSessionModalHit
      值语义；单击 latch，上次结果保持）。 }
    FModalHit: TSessionModalHit;
    { 刀 44：鼠标 hover 装配单源见 session.state（TSessionHover
      值语义；mkMoved 更新，渲染高亮消费；目标序与 THoverTarget Ord 1:1）。
      S45 纪律：按钮内移动不重渲——ApplyMouse(mkMoved) 只在目标/行变化
      时返回 True（loop 据此决定下帧重渲）。 }
    FHover: TSessionHover;
    FLinkSpans: TTuiLinkOverlay; { 刀 46：上一帧 scan 的链接 span（loop 注入；
                                  事件时链接命中判定——滞后一帧自校正） }
    { UX §1.1/§1.3 渲染时钟装配单源见 session.state（TSessionClock
      值语义；AppLoop 注入；子代理耗时/动画帧/倒计时/复制 hint 共用）。 }
    FClock: TSessionClock;
    { Wave 4 刀 16：全局键位表（默认=SessionViewDefaultKeybinds；launch 经 SetKeybinds
      注入 config；ApplyEvent 尾 + loop 快道经 TuiMapKeyBinds 查询） }
    FKeybinds: TSessionKeybinds;
    FImagePixels: Boolean;          { 刀 23：终端支持 kitty f=100 → 图片块像素直传 }
    { K102：状态行运行时态迁入 AState（/status reducer 真源；launch 经
      ApplyStatusLine 注入 config 初值） }
    { UX §1.3 新内容指示装配单源见 session.state（TSessionUnseen
      值语义；Render 每帧落账，视口消费）。 }
    FUnseen: TSessionUnseen;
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
    { Wave 4 刀 13 resume 预览缓存已并入 picker 装配（PreviewId/PreviewLines）。 }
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
    { COMPAT：t16 旧守卫别名（T16HistoryStable/T16Remember 薄转 Guard 面；
      一版过渡，下一 Phase 移除，外部勿新增调用）。 }
    function T16HistoryStable(const ASnap: TSessionSnapshot): Boolean;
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
    { 刀 45：剥掉「上次实际加亮的按钮行」的修饰（FHover.BtnRow 渲染记账；
      纵向离开/滚动失效路径用——仍须验证该行还是 affordance 行，防覆写） }
    procedure StripHoverButton(ABuf: TBuffer; const ALayout: TSessionLayout);
    { 刀 47：mermaid 节点 hover 高亮后置——每帧全量重写视口内所有节点
      span（命中节点盒加粗 / 其余剥粗；剥/加对称自愈、无旧行记账，与
      刀 46 链接 scan 同哲学）。hovered 节点按当前几何每帧重推导。 }
    procedure ApplyNodeHoverHighlight(ABuf: TBuffer; const ALayout: TSessionLayout);
    procedure ApplyMouseDown(AX, AY: Integer; ANowMs: Int64);
    procedure ApplyMouseDrag(AX, AY: Integer);
    procedure ApplyMouseUp(ANowMs: Int64);
    { AB7 鼠标分流回调（view ApplyMouse 装配注入；零新语义，纯转发）。 }
    procedure MouseDownCb(AX, AY: Integer; ANowMs: Int64);
    procedure MouseDragCb(AX, AY: Integer);
    procedure MouseUpCb(ANowMs: Int64);
    procedure MouseTickJumpCb(ATickPos: Integer);
    procedure MouseJumpScrollCb(ALines: Integer);
    { D3 全局圈：环状态/overlay 绘制/命中/绝对跳根（终态直调 view） }
    procedure UpdateNavRing(const ALayout: TSessionLayout);
    procedure PaintNavRing(ABuf: TBuffer; const ALayout: TSessionLayout);
    function CircleTickAt(AX, AY: Integer): Integer;
    function JumpToRootPos(APos: Integer;
      out AEffects: array of TTuiEffect): Integer;
    procedure RenderViewport(ABuf: TBuffer; const ALayout: TSessionLayout);
    { SESSION-TREE 左树：视口跟随（选中块出窗即平移；几何全委托纯面） }
    procedure TreeFollowVisible;
    function TreeVisRows: Integer;
    function TreeCursorProject: Integer;
    procedure RenderTree(ABuf: TBuffer; const ALayout: TSessionLayout);
    procedure RenderSide(ABuf: TBuffer; const ALayout: TSessionLayout);
    procedure RenderHint(ABuf: TBuffer; const ALayout: TSessionLayout);
    procedure RenderStatusLine(ABuf: TBuffer; const ALayout: TSessionLayout);
    function WorkbenchActive(const ALayout: TSessionLayout): Boolean;
    procedure RenderWorkbenchFrame(ABuf: TBuffer; const ALayout: TSessionLayout);
    procedure RenderTabbar(ABuf: TBuffer; const ALayout: TSessionLayout);
    procedure RenderSubview(ABuf: TBuffer; const ALayout: TSessionLayout);
    procedure RenderTodoView(ABuf: TBuffer; const ALayout: TSessionLayout);
    procedure RenderPlanView(ABuf: TBuffer; const ALayout: TSessionLayout); { 刀 22 }
    procedure RenderSubagentsView(ABuf: TBuffer; const ALayout: TSessionLayout);
    { 输入框渲染（光标反转 cell；工作台/裸行两态；实现见 session.composer）。 }
    procedure RenderComposer(ABuf: TBuffer; const ALayout: TSessionLayout);
    { S33 自动补全：候选重建/交互/渲染（纯函数筛；目录经桥注入） }
    procedure ComputeCompletion;
    function RefreshCompletion(out AEffects: array of TTuiEffect): Integer;
    { B4 todo 选中：注入后钳制直调 session.state（TodoSelProject） }
    procedure ApplyCompletionSelected;
    procedure RenderCompletion(ABuf: TBuffer; const ALayout: TSessionLayout);
    procedure BuildSlashList(out AMatched: TSessionCommandMetaArray;
      out AGroups: TSessionSlashGroupArray; out ASelIdx: Integer);
    procedure RenderSlashMenu(ABuf: TBuffer; const ALayout: TSessionLayout);
    procedure RenderSlashOverlay(ABuf: TBuffer; const ALayout: TSessionLayout);
    { S26 picker 小写列缓存重建（FPicker.Metas 全量变更后调用；等长同步） }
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
    { 剪贴板装配属性桥（record 字段经方法暴露；FPC 属性不可直写 record 成员）。 }
    function GetClipboardMethod: TClipboardMethod;
    procedure SetClipboardMethod(const AValue: TClipboardMethod);
    function GetClipboardTmux: Boolean;
    function GetCopyHint: string;
    { picker 装配属性桥（record 字段经方法暴露；FPC 属性不可直读 record 成员）。 }
    function GetRecentScrollTop: Integer;
    { 时钟装配属性桥（record 字段经方法暴露；FPC 属性不可直写 record 成员）。 }
    function GetNowSeconds: Double;
    procedure SetNowSeconds(const AValue: Double);
    function GetAnimationsEnabled: Boolean;
    procedure SetAnimationsEnabled(const AValue: Boolean);
    { 流式计数属性桥（record 字段经方法暴露）。 }
    function GetTickFastCount: Integer;
    function GetTickFullCount: Integer;

    { 事件 → action → reducer；返回 effects 数 }
    function ApplyEvent(const AEv: TKeyEvent;
      out AEffects: array of TTuiEffect): Integer;
    { t17a 规范入口（强类型 Msg；零堆零拷 variant 载荷；会话内唯一真路） }
    function ApplyMsg(const AMsg: TTuiMsg;
      out AEffects: array of TTuiEffect): Integer;
    { AC4 dispatch 装配回调（view DispatchMsg 注入；零新语义，纯转发）。 }
    function MsgDispatchCb(const AMsg: TTuiMsg; ANowSec: Double;
      out AEffects: array of TTuiEffect): Integer;
    procedure MsgEditorCb(const AMsg: TTuiMsg;
      out AEffects: array of TTuiEffect; out AHandled: Boolean);
    procedure MsgEnterCb(const AMsg: TTuiMsg);
    procedure MsgSlashCmdCb(const AMsg: TTuiMsg);
    function MsgModalCb(const AMsg: TTuiMsg;
      out AEffects: array of TTuiEffect): Integer;
    procedure MsgSlashTabCb(const AMsg: TTuiMsg);
    { AB8 模态 dispatch 回调（view ModalActionDispatch 装配注入；零新语义）。 }
    function DispatchCb(const AMsg: TTuiMsg;
      out AEffects: array of TTuiEffect): Integer;
    procedure ModalCloseScrollCb(ARoot: Integer);
    procedure ModalDiffCandsCb(ARoot: Integer);
    { 直接执行 action（无事件映射；测试/内部用） }
    function ApplyAction(AAction: TTuiAction; AArg: Int64; const AArgStr: string;
      out AEffects: array of TTuiEffect): Integer; deprecated 'use ApplyMsg with TTuiMsg'; { COMPAT(t17a): 旧弱类型载荷 deprecated，用 ApplyMsg+TTuiMsg；TODO(t18a): 迁移后移除 }

    { 按当前状态绘制到 ABuf（终端画面；内部同步布局/宽度） }
    procedure Render(ABuf: TBuffer);
    { AC5 帧装配回调（view FrameRender 注入；零新语义，纯转发）。 }
    procedure FrameNavCb(const ALayout: TSessionLayout);
    procedure FrameViewportCb(ABuf: TBuffer; const ALayout: TSessionLayout);
    { SESSION-TREE 左树段（layout.Tree 为空时零成本早退） }
    procedure FrameTreeCb(ABuf: TBuffer; const ALayout: TSessionLayout);
    procedure FrameScrollCb(ABuf: TBuffer; const ALayout: TSessionLayout;
      const ATrack: TRect; const ARegion: TSessionScrollRegion);
    procedure FramePanelsCb(ABuf: TBuffer; const ALayout: TSessionLayout);
    procedure FrameOverlaysCb(ABuf: TBuffer; const ALayout: TSessionLayout);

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
    property TickFastCount: Integer read GetTickFastCount;
    property TickFullCount: Integer read GetTickFullCount;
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
      释放时 smWordSelect 模式自动复制 SelText 到剪贴板通道装配）。
      刀 44：返回「画面可能已变 → 需要重渲」；mkMoved（hover）只在目标/行
      变化时返回 True（S45：高频运动事件不触发无谓重渲），其余恒 True。 }
    function ApplyMouse(AKind: TMouseEventKind; AButton: TMouseButton;
      AX, AY: Integer; ANowMs: Int64): Boolean;
    { SESSION-TREE 鼠标面：与 ApplyMouse 同入口，多带一个 effect 出口
      （点会话行发 efResumeSession、点 '[+]' 发 efNewSession，走同一窄口
      与键路）。返回「画面可能已变 → 需要重渲」。}
    function ApplyMouseEffect(AKind: TMouseEventKind; AButton: TMouseButton;
      AX, AY: Integer; ANowMs: Int64;
      out AEffects: array of TTuiEffect): Boolean;
    { 左树带命中（按最近一帧 FTreeRect；无浮层争用才归树）}
    function TreeMouseAt(AX, AY: Integer): Boolean;
    { 最近一帧左树带 rect（鼠标带判据/测试诊断共用同一份）}
    function TreeBandRect: TRect;
    { 左树鼠标事件处理（带内消费：返回需重渲）}
    function ApplyTreeMouse(AKind: TMouseEventKind; AButton: TMouseButton;
      AX, AY: Integer; out AEffects: array of TTuiEffect): Boolean;
    { 树内滚动条槽位（可滚时）}
    function TreeScrollbarTrack: TRect;
    function TreeScrollRegion(out ARegion: TSessionScrollRegion): Boolean;
    { 树 hover 命中面 getter（测试/诊断）}
    function TreeHoverHit: TTreeHit;
    function TreeTopRow: Integer;   { 树视口首行（测试/诊断） }
    { 搜索框聚焦态 getter（测试/诊断）}
    function TreeSearchActive: Boolean;
    { 过滤串变更后重算可见树（可见子集 + 项目分组 + 选中按 Id 保持 + 视口
      钳制；纯几何/纯数据，零 I/O）}
    procedure TreeRefilter;
    { 树导航/恢复执行单源（键路与搜索域共用：搜索态 ↑↓ 走同一份光标移动、
      Enter 走同一份恢复，避免两条路径各写一遍选中+跟随+发射）}
    function TreeNavPrev(out AEffects: array of TTuiEffect): Integer;
    function TreeNavNext(out AEffects: array of TTuiEffect): Integer;
    function TreeEnterResume(out AEffects: array of TTuiEffect): Integer;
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
    procedure RebuildModalSearchHits;   { S43 按查询重建 FModalCache.SearchHits }
    function ModalSearchCount: Integer; { S43 命中总数（测试/渲染） }
    function ModalSearchHits(out V: array of Integer): Integer; { S43 命中下标拷贝 }
    function ModalSearchSelIndex: Integer; { S43 选中索引 getter（测试） }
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
    { AC1 单击根查询回调（view ClickAction 装配注入；零新语义，纯转发）。 }
    function ClickRootCb(ABlock: Integer): Integer;
    function ClickRootIdCb(ARoot: Integer): string;
    function ClickFoldedCb(const AId: string): Boolean;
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
    { SESSION-TREE 左树：注入只读 meta 镜像（loop 经 efListSessions →
      桥.ListRecent，与 picker/completion 同源）；会话侧只派生展示模型与
      视口，不扫目录、不持可写 Session。ANow = 时间基准（'' = 现取 UTC） }
    procedure SetTreeSessions(const AMetas: TSessionMetaArray;
      const ANow: string = '');
    { S45b：首帧前注入左栏折叠态（loop 经 ITreeFoldPort.TakeTreeFoldKeys，
      工作区桶跨会话恒定，故换绑/turn 收尾的 SetTreeSessions 不重复注入） }
    procedure RestoreTreeFold(const AKeys: TuiFoldIdArray);
    { 左树可视判定（布局宽够且未被三列挤压掉；键路与渲染同判据） }
    function TreeVisible: Boolean;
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
    { AC2 复核装配回调（view Discover/Decide 注入；零新语义，纯转发）。 }
    function ReviewQueryCb(const ARoot, ARev: string;
      out AHunks: TWorkspaceDiffHunkArray; out AErr: string): Boolean;
    procedure ReviewCloseCb;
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
    procedure SubmitPickerRename;
    { K93：picker 迁移子模态三段——进入（预填当前物理根）/退出/提交 }
    procedure BeginPickerMove;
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
    property ClipboardMethod: TClipboardMethod read GetClipboardMethod write SetClipboardMethod;
    property ClipboardTmuxPassthrough: Boolean read GetClipboardTmux;   { 刀 53 }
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
    property RecentScrollTop: Integer read GetRecentScrollTop;
    { 刀 50：当前复制反馈 hint（'' = 无；渲染前插状态行，slmOff 除外） }
    property CopyHint: string read GetCopyHint;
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
    { 渲染时钟（秒；子代理耗时/动画；缺省 0；装配属性桥） }
    property NowSeconds: Double read GetNowSeconds write SetNowSeconds;
    { 动画开关（UX §1.1；关闭退化为静态；装配属性桥） }
    property AnimationsEnabled: Boolean read GetAnimationsEnabled write SetAnimationsEnabled;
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
  nextpas.core.time.base,
  nextpas.core.exception,
  nextpas.core.fs,
  code888.protocol,
  code888.tui.modal,
  code888.tui.session.derive,
  code888.tui.session.mermaid,
  code888.tui.session.input;

const
  { B69：拒绝理由输入 cap（字节；CJK 按 3 字节/字折算约 66 字） }
  kConfirmFeedbackMax = 200;

{ K88：倒计时窗口衰减纯函数单源见 code888.tui.session.state
  （SessionRetryDecayS）。 }

{ 浮层几何/截断单源见 code888.tui.session.view（渲染 facet 剥离）。 }

constructor TuiSession.Create(const ATheme: TSessionTheme);
begin
  inherited Create;
  FTheme := ATheme;
  FModel := TSessionModel.Create;
  FRenderer := TSessionRenderer.Create;
  FState := TuiStateInit;
  { S24/S26/K62 picker 数据装配初值（单源见 session.picker Init）。 }
  SessionPickerDataInit(FPicker);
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
  { 剪贴板通道/hint 装配初值（单源见 session.clipboard Init）。 }
  code888.tui.session.clipboard.SessionClipboardCfgInit(FClipCfg);
  code888.tui.session.clipboard.SessionCopyHintInit(FCopy);
  { UX §1.1/§1.3 时钟装配初值（单源见 session.state Init）。 }
  SessionClockInit(FClock);
  { S19/刀 45 视口装配初值（单源见 session.state Init）。 }
  SessionViewportInit(FViewport);
  { 刀 37/47 命中装配初值（单源见 session.state Init）。 }
  SessionModalHitInit(FModalHit);
  FKeybinds := SessionViewDefaultKeybinds;
  FImagePixels := False;
  { 刀 44 hover 装配初值（单源见 session.state Init）。 }
  SessionHoverInit(FHover);
  { S13b 点选装配初值（单源见 session.state Init）。 }
  SessionClickInit(FClick);
  { S21 滚动装配初值（单源见 scroll 切面 Init）。 }
  SessionScrollStateInit(FScroll);
  { SESSION-TREE 树内滚动条装配初值（同主区语义；命中面初值取
    TreeHitTest 的未命中形态，显式落 -1 不靠零填充）。 }
  SessionScrollStateInit(FTreeScroll);
  FTreeHit := Default(TTreeHit);
  FTreeHit.Project := -1;
  FTreeHit.Session := -1;
  FScrollCtrl := TSessionScrollCtrl.Create;
  { S46 跟随锚点装配初值（单源见 session.state Init）。 }
  SessionFollowInit(FFollow);
  { UX §1.3 未读装配初值（单源见 session.state Init）。 }
  SessionUnseenInit(FUnseen);
  { t16 守卫初值经流式装配 Init 内聚（无基线；首个投影必全量）。 }
  { K88 倒计时装配初值（单源见 session.state Init）。 }
  SessionRetryCountdownInit(FRetry);
  { B4 todo 选中装配初值（单源见 session.state Init）。 }
  SessionTodoSelInit(FTodoSel);
  { B3a confirm 展示装配初值（单源见 session.state Init）。 }
  SessionConfirmBoxInit(FConfirm);
  { S33 补全装配初值（单源见 complete 切面 Init）。 }
  TuiCompletionBoxInit(FCompletionBox);
  { S43/S44 模态缓存初值（单源见 session.export Init）。 }
  SessionModalCacheInit(FModalCache);
  { K65/K66/t16 流式装配初值（单源见 session.state Init）。 }
  SessionStreamInit(FStream);
  { D3 导航环装配初值（单源见 session.state Init）。 }
  SessionNavInit(FNav);
end;

destructor TuiSession.Destroy;
begin
  FStatusRunner.Free;
  FScrollCtrl.Free;
  FRenderer.Free;
  FModel.Free;
  inherited Destroy;
end;

{ t17a 状态核委托（实现见 code888.tui.session.state；流式装配值语义零堆）。 }
procedure TuiSession.GuardRemember(const ASnap: TSessionSnapshot);
begin
  SessionStreamRemember(FStream, ASnap, FModel.Generation);
end;

function TuiSession.GuardStable(const ASnap: TSessionSnapshot): Boolean;
begin
  Result := SessionStreamStable(FStream, ASnap);
end;

{ COMPAT：t16 旧守卫别名薄转 Guard 面（一版过渡，下一 Phase 移除）。 }
function TuiSession.T16HistoryStable(const ASnap: TSessionSnapshot): Boolean;
begin
  Result := GuardStable(ASnap);
end;

procedure TuiSession.T16Remember(const ASnap: TSessionSnapshot);
begin
  GuardRemember(ASnap);
end;

procedure TuiSession.SetSnapshot(const ASnap: TSessionSnapshot);
begin
  { SESSION-TREE 左树：当前会话 Id 落账（Loaded 判据 + Enter 恢复 no-op；
    快照换装即更新，早于快跳早退）。 }
  FTreeCurrentId := ASnap.Id;
  { t16 快跳单源见 session.state（FastPath 纯面：稳定 + 同世代 →
    零重投影，免全串比对/全量重排/树重建/视图复位）。 }
  if SessionStreamFastPath(FStream, ASnap, FModel.Generation) then
  begin
    SessionStreamNoteSnap(FStream, ASnap);
    FRetryNote := ASnap.RetryNote;
    { K88：装配快照换装（窗长/时刻入账 + 预卷 + 哨兵复位；单源见 state）。 }
    SessionRetryCountdownProject(FRetry, ASnap.RetryNote,
      ASnap.RetryRemainMs, FClock.NowSec);
    Inc(FStream.Fast);
    Exit;
  end;
  SessionStreamNoteSnap(FStream, ASnap);
  { K83：重试瞬态提示投影（快照派生态——新快照无 note 即消失） }
  FRetryNote := ASnap.RetryNote;
  { K88：装配快照换装（单源见 state Project）。 }
  SessionRetryCountdownProject(FRetry, ASnap.RetryNote,
    ASnap.RetryRemainMs, FClock.NowSec);
  { K65/K66：任何重投影统一携带在飞流式尾（turn 中 tool 事件等快照不丢尾块） }
  FModel.SetStreamTail(FStream.Think, FStream.Text);
  FModel.ProjectSnapshot(ASnap);
  FTree := SessionViewBuildTree(ASnap);
  SessionViewSetFollow(FState.View);
  FState.View.Offset := 0;
  { S46：树重建 → 请求窗几何作废（跟随余量清零；t04 世代内聚——
    快照重排增模型世代，滞留帧世代守卫自动过期，下帧 Render 刷新） }
  SessionFollowInvalidate(FFollow);   { S46 P1-1：几何变更作废（单源见 state） }
  T16Remember(ASnap);
  Inc(FStream.Full);
end;

{ K65/K66 流式渐进：注入即重投影（model 尾块），不动滚动视图——
  用户 turn 进行中上滚查看历史不被逐字上屏打断；双通道同长即稳态跳过
  t16 tick 增量：O(1)长判变（等长直接返回，无全串比对；流式只增不改，
  同长改写由下次变长或快照带回）+ stable-prefix（史稳）+ 世代守卫；
  快路径经投影内部分支走末块增量（免历史全量重排/树重建/视图复位），
  单测钉增量/全量一致 }
procedure TuiSession.UpdateStreamingTail(const AThink, AText: string);
var
  LFast: Boolean;
begin
  { tick 稳态同长即无增量：直接返回，禁全串比对（大流式每帧 O(total) 比较）。
    同长判定单源见 session.state（SameTail 纯面）。 }
  if SessionStreamSameTail(FStream, AThink, AText) then
    Exit;
  if not FStream.HasSnap then
  begin
    SessionStreamSetTail(FStream, AThink, AText);
    Exit;
  end;
  { 史稳 + 世代同 → 快路径（末块增量）；否则全量回退。
    须在覆盖尾之前判定：守卫存旧尾长，新尾长已变时再判恒假，
    快路径永不可达；旧尾长下史稳才真表史稳（尾变预期内，不判尾）。
    判定单源见 session.state（TailFast 纯面）。 }
  LFast := SessionStreamTailFast(FStream, FModel.Generation);
  SessionStreamSetTail(FStream, AThink, AText);
  FModel.SetStreamTail(AThink, AText);
  FModel.ProjectSnapshot(FStream.LastSnap);
  T16Remember(FStream.LastSnap);
  if LFast then
    Inc(FStream.Fast)
  else
    Inc(FStream.Full);
end;

function TuiSession.StreamTailActive: Boolean;
begin
  Result := SessionStreamTailActive(FStream);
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
begin
  { 单源见 session.view（Row0 纯函数；与旧内联一致）。 }
  Result := SessionViewRow0(FModel.TotalRows, FFollow.ChromeRows,
    FFollow.Slack, AHeight, FState.View);
end;

{ 视口首行所在块索引（滚动焦点 Enter 展开/收起用；-1 = 无） }
function TuiSession.BlockIndexAtRow0: Integer;
begin
  Result := FModel.RowBlockIndex(ViewRow0(FViewport.H));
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
  if (AY < 0) or (AY >= FViewport.H) then
    Exit;
  { SESSION-TREE：AX 是 buffer 列，左树带内不落选（主列左缘之外无消息） }
  AX := AX - FMainX;
  if AX < 0 then
    Exit;
  { S46：边框行不起选；其余扣减边框行数（无滞留走旧路径）。 }
  if FRenderer.MapViewRow(AY, FModel.Generation, ViewRow0(FViewport.H),
    LAdj, LChrome) then
    if LChrome >= 0 then
      Exit
    else
      AY := LAdj;
  if not FModel.ViewRowToLogicalPos(ViewRow0(FViewport.H), AY, AX, LRow, LCol) then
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
  if FRenderer.MapViewRow(AY, FModel.Generation, ViewRow0(FViewport.H),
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
      begin
        SessionViewSelWord(FModel.LogicalLineText(LP.Y), LP.X, LStart, LLen);
        if LLen > 0 then
        begin
          SessionViewSelBegin(FSelection, SessionViewSelPos(LStart, LP.Y));
          SessionViewSelExtend(FSelection, SessionViewSelPos(LStart + LLen - 1, LP.Y));
          FClick.SelActive := True;
        end;
      end;
    3:
      begin
        SessionViewSelLine(FModel.LogicalLineText(LP.Y), LStart, LLen);
        SessionViewSelBegin(FSelection, SessionViewSelPos(0, LP.Y));
        SessionViewSelExtend(FSelection,
          SessionViewSelPos(System.Length(FModel.LogicalLineText(LP.Y)) - 1, LP.Y));
        FClick.SelActive := True;
      end;
    else
      SessionViewSelBegin(FSelection, LP);
      FClick.SelActive := True;
  end;
end;

{ 拖动扩展（无按下会话则忽略） }
procedure TuiSession.ApplyMouseDrag(AX, AY: Integer);
var
  LP: TPosition;
begin
  if not FClick.SelActive then
    Exit;
  if not MouseToLogical(AX, AY, LP) then
    Exit;
  SessionViewSelExtend(FSelection, LP);
end;

{ 释放：记录单击时间戳（连击窗口）；smWordSelect 语义下自动复制 }
procedure TuiSession.ApplyMouseUp(ANowMs: Int64);
begin
  SessionClickUp(FClick, ANowMs);
  { 单击未拖动（Anchor=Head）→ 清空选区（终端惯例：单击仅定位）；
    S22 对话入口：单击用户根块 → 折叠摘要行展开 / 其余打开模态 }
  if (FClick.Count = 1) and (FSelection.Active) and
    (FSelection.Anchor.X = FSelection.Head.X) and
    (FSelection.Anchor.Y = FSelection.Head.Y) then
  begin
    SessionViewSelClear(FSelection);
    ModalActionAtRow(FClick.DownPos.X, FClick.DownViewY);
  end;
  if FSelection.Active then
    CopyToClipboard(SelectedText);
end;

procedure TuiSession.MouseDownCb(AX, AY: Integer; ANowMs: Int64);
begin
  ApplyMouseDown(AX, AY, ANowMs);
end;

procedure TuiSession.MouseDragCb(AX, AY: Integer);
begin
  { 拖拽三分支（滑块拖动中 / 选区扩展）旧内联语义内聚此处。 }
  if FScroll.Drag then
  begin
    ApplyScrollDrag(AX, AY);
    Exit;
  end;
  ApplyMouseDrag(AX, AY);
end;

procedure TuiSession.MouseUpCb(ANowMs: Int64);
begin
  FScroll.Drag := False;
  if FScroll.DragHit <> shNone then
    Exit;
  ApplyMouseUp(ANowMs);
end;

procedure TuiSession.MouseTickJumpCb(ATickPos: Integer);
var
  Fx: array[0..3] of TTuiEffect;
begin
  JumpToRootPos(ATickPos, Fx);
end;

procedure TuiSession.MouseJumpScrollCb(ALines: Integer);
var
  Fx: array[0..3] of TTuiEffect;
begin
  ApplyMsg(TuiMsgScrollBy(ALines), Fx);
end;

function TuiSession.ApplyMouse(AKind: TMouseEventKind; AButton: TMouseButton;
  AX, AY: Integer; ANowMs: Int64): Boolean;
var
  Fx: array[0..3] of TTuiEffect;
begin
  Result := ApplyMouseEffect(AKind, AButton, AX, AY, ANowMs, Fx);
end;

{ 鼠标入口（effect 版）：先按最近一帧左树 rect 判带——带内事件整体归树
  （滚轮不再滚消息、点击不落消息面，锚 grok PaneAreas::hit_test 的按带
  分轨）；带外照旧走消息面装配（nav tick / 滚动条 / 选区 / 模态五回调）。 }
function TuiSession.ApplyMouseEffect(AKind: TMouseEventKind;
  AButton: TMouseButton; AX, AY: Integer; ANowMs: Int64;
  out AEffects: array of TTuiEffect): Boolean;
var
  Fx: array[0..3] of TTuiEffect;
  LRegion: TSessionScrollRegion;
  LTickAt, LTickJump: Integer;
  LTicks: array of TNavTickCellJump;
  LI: Integer;
  LMsgRedraw, LHoverCleared: Boolean;
begin
  if TreeMouseAt(AX, AY) then
    Exit(ApplyTreeMouse(AKind, AButton, AX, AY, AEffects));
  { 指针落到带外 → 清树 hover（高亮不得留在树上；锚 grok Moved 事件
    逐 pane hit_test 驱动的 hovered_entry 清理）}
  LHoverCleared := FTreeHit.Kind <> thkNone;
  if LHoverCleared then
  begin
    FTreeHit := Default(TTreeHit);
    FTreeHit.Project := -1;
    FTreeHit.Session := -1;
  end;
  { mkMoved 命中与重渲判定单源见 session.view（ApplyMouse 纯装配）；
    滚动条/选区/模态分流经回调注入（down/drag/up/tick/scroll 五回调）。 }
  LTickAt := SessionNavTickAt(FNav, AX, AY - FViewport.Top);
  if (AKind = mkDown) and (AButton = mbLeft) then
  begin
    LTickJump := -1;
    if LTickAt >= 0 then
      LTickJump := FNav.Ticks[LTickAt].FirstPos;
  end
  else
    LTickJump := -1;
  System.SetLength(LTicks, 0);
  if (AKind = mkDown) and (AButton = mbLeft) and ScrollTrackAt(AX, AY - FViewport.Top) then
  begin
    SessionViewScrollRegion(LRegion, FModel.TotalRows, FViewport.H,
      ViewRow0(FViewport.H));
    FScroll.DragHit := FScrollCtrl.Hit(LRegion, ScrollbarTrack, AY - FViewport.Top);
    if FScroll.DragHit = shThumb then
      FScroll.Drag := True
    else if FScroll.DragHit = shAbove then
      ApplyMsg(TuiMsgScrollBy(-FViewport.H), Fx)
    else if FScroll.DragHit = shBelow then
      ApplyMsg(TuiMsgScrollBy(FViewport.H), Fx);
    if FScroll.DragHit <> shNone then
    begin
      Result := True;
      Exit;
    end;
  end;
  for LI := 0 to System.Length(FNav.Ticks) - 1 do
  begin
    System.SetLength(LTicks, LI + 1);
    LTicks[LI].FirstPos := FNav.Ticks[LI].FirstPos;
  end;
  LMsgRedraw := SessionViewApplyMouse(AKind, AButton, AX, AY, ANowMs,
    FViewport.Top, FHover, FLinkSpans, FNav.HoverTick, FState.View,
    FModel.TotalRows, FViewport.H, FScroll.Active, ScrollbarTrack,
    LRegion, Fx, ViewRow0(FViewport.H), FModel, FRenderer, LTicks,
    LTickAt, LTickJump, @MouseDownCb, @MouseDragCb, @MouseUpCb,
    @MouseTickJumpCb, @MouseJumpScrollCb, FMainX);
  Result := LMsgRedraw or LHoverCleared;
end;

{ 左树带命中：按最近一帧落账的 FTreeRect（渲染每帧记账，锚 grok
  PaneAreas::hit_test 用上一帧缓存 rect 判指针落哪块）+ 浮层判据
  （模态/picker/补全/confirm 打开时树不夺指针，事件照常走消息面）。
  树带是左缘整列（布局 TuiShiftMain 同把状态条/composer 右移），故只需
  右界与纵向范围两个判据。 }
function TuiSession.TreeMouseAt(AX, AY: Integer): Boolean;
begin
  Result := False;
  if not TreeVisible then
    Exit;
  if (FState.Mode <> tmNormal) or FCompletionBox.Open or
    FState.Recent.Open or (FState.Modal.Root <> '') or FConfirm.Open then
    Exit;
  Result := (AX < FTreeRect.X + FTreeRect.Width) and
    (AY >= FTreeRect.Y) and (AY < FTreeRect.Y + FTreeRect.Height);
end;

{ 左树滚动条槽位（可滚才有；与渲染同一算式：内容右界让 1 列） }
function TuiSession.TreeScrollbarTrack: TRect;
var
  LVisH, LTotal, LRight: Integer;
begin
  Result := Default(TRect);
  LVisH := TreeVisRows;
  LTotal := TreeRowsTotal(FTreeProjects, FTreeSessions);
  if (LVisH < 1) or (LTotal <= LVisH) then
    Exit;
  LRight := FTreeRect.X + FTreeRect.Width - 2;
  Result := TRect.Make(LRight, FTreeRect.Y + kTreeChromeRows, 1, LVisH);
end;

{ 树滚动区（Total/Visible/Offset；数学全委托 TuiScrollCtrl/core） }
function TuiSession.TreeScrollRegion(out ARegion: TSessionScrollRegion): Boolean;
var
  LVisH, LTotal: Integer;
begin
  ARegion := Default(TSessionScrollRegion);
  LVisH := TreeVisRows;
  LTotal := TreeRowsTotal(FTreeProjects, FTreeSessions);
  Result := (LVisH >= 1) and (LTotal > LVisH);
  if not Result then
    Exit;
  ARegion.Total := LTotal;
  ARegion.Visible := LVisH;
  ARegion.Offset := FTreeTop;
end;

function TuiSession.TreeHoverHit: TTreeHit;
begin
  Result := FTreeHit;
end;

function TuiSession.TreeBandRect: TRect;
begin
  Result := FTreeRect;
end;

function TuiSession.TreeTopRow: Integer;
begin
  Result := FTreeTop;
end;

function TuiSession.TreeSearchActive: Boolean;
begin
  Result := FTreeSearch;
end;

{ 左树鼠标处理（带内整体消费）：决策单源 SessionTreeMouseOp（纯），执行
  面只做四件事——落 hover、按窄口发 effect、动视口 Top、标记重渲。 }
function TuiSession.ApplyTreeMouse(AKind: TMouseEventKind; AButton: TMouseButton;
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
  LVisH := TreeVisRows;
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
    if TreeScrollRegion(LRegion) then
    begin
      LTrack := TreeScrollbarTrack;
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
        TreeFollowVisible;
        Result := True;
        SessionInputEmitTreeResume(FTreeSessions[LHit.Session].Id, AEffects);
      end;
    ttmToggleProject:
      begin
        if (LHit.Project < 0) or
          (LHit.Project > System.High(FTreeProjects)) then
          Exit;
        { 效果出到调用方的 AEffects（本地 Fx 会被丢弃）：S45b 的
          efTreeFoldSave 要经此回主循环落盘，鼠标折叠才留得下。 }
        ApplyMsg(TuiMsgTreeToggleProject(FTreeProjects[LHit.Project].Key),
          AEffects);
        FTreeProjects := TreeBuildProjects(FTreeSessions,
          FState.Tree.Collapsed);
        TreeFollowVisible;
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
        LLines := TreeWheelLines(kMouseWheelLines, LVisH);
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
        if not TreeScrollRegion(LRegion) then
          Exit;
        LTrack := TreeScrollbarTrack;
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

{ 刀 44：hover 命中测试（视口坐标 → 块内 affordance；与 ModalActionAtRow
  同源映射）。刀 46：未中按钮再查链接 span（上一帧 FLinkSpans，buffer
  绝对行 = 视口行 + FViewport.Top）→ htLink。刀 47：再查节点 span
  （MermaidNodeHits，块内行 = 本地行）→ htMermaidNode（链接优先——
  URL 标签内 hover 走链接语义）。纯函数；事件时与渲染时共用同一判定
  （滚动后鼠标位置不再命中 → 高亮自然消失）。ALinkIdx = 命中链接 span
  下标；ANodeIdx = 命中节点下标（非命中 = -1；ApplyMouse 重渲判定用）。 }
function TuiSession.HoverHitAt(AX, AY: Integer; out ALinkIdx,
  ANodeIdx: Integer): THoverTarget;
begin
  { 单源见 session.view（HoverHit 纯函数；与旧内联一致）。 }
  Result := SessionViewHoverHit(FModel, ViewRow0(FViewport.H),
    FViewport.H, FViewport.Top, FRenderer, FLinkSpans, AX, AY,
    ALinkIdx, ANodeIdx, FMainX);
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
  StripHoverButton 剥「上次实际加亮的按钮行」（FHover.BtnRow 渲染记账——
  横向离开同行可原地剥，纵向离开旧行必须记账才能剥干净；tall 门测 ②
  首轮断言红暴露）。 }
procedure TuiSession.ApplyHoverHighlight(ABuf: TBuffer;
  const ALayout: TSessionLayout);
begin
  { 单源见 session.view（HoverHighlight 纯编排；与旧内联一致）。 }
  SessionViewHoverHighlight(ABuf, ALayout.Scrollback, FHover, FModel,
    FRenderer, ViewRow0(FViewport.H), FViewport.H);
end;

{ 刀 45：剥掉「上次实际加亮的按钮行」的 BOLD+UNDERLINED（FHover.BtnRow
  记账）。行可能已滚动/内容变化：仅当该视口行仍定位到 affordance 行才剥
  （防把按钮文本覆写到任意行——内容已变的行由文本键行缓存失效自然重绘，
  无需剥）。剥后清记账（-1）。 }
procedure TuiSession.StripHoverButton(ABuf: TBuffer;
  const ALayout: TSessionLayout);
begin
  { 单源见 session.view（HoverStrip 纯编排；与旧内联一致）。 }
  SessionViewHoverStrip(ABuf, ALayout.Scrollback, FHover, FModel,
    FRenderer, ViewRow0(FViewport.H), FViewport.H);
end;

{ 刀 47：mermaid 节点 hover 高亮——每帧全量重写视口内所有节点 span：
  当前 hover 位置命中的节点盒 → 加粗、其余 → 剥粗。剥/加对称 + 全量
  重写 = 自愈无滞留、无旧行记账（与刀 46 链接 scan 同哲学——比刀 44
  按钮的 FHover.BtnRow 记账更省：节点多行，记账会复杂化）。
  hovered 节点按「当前几何」每帧重推导（hover 视口位置所在 span 的
  NodeIdx）——内容滚动/变化后下一帧自动纠正，不依赖事件时记忆。
  只改样式不改文本；节点 span 行 = 块内行（art 1:1 投影，blhNoWrap 不
  折行）；只动 mbBold（节点 hover 语言 = 加粗，与链接 hover 一致）。
  链接 cell 例外：链接 scan（loop 后置）晚于本 pass，链接语义胜出。 }
procedure TuiSession.ApplyNodeHoverHighlight(ABuf: TBuffer;
  const ALayout: TSessionLayout);
begin
  { 单源见 session.view（NodeHover 纯编排；与旧内联一致）。 }
  SessionViewNodeHover(ABuf, ALayout.Scrollback, FHover, FModel,
    FRenderer, ViewRow0(FViewport.H), FViewport.H);
end;

{ 刀 44：视口坐标 → 块 + 块内逻辑行 + 列（ModalActionAtRow/hover 共用
  单源映射）。AX/AY = 视口相对坐标（0 = 滚动区首行）——入口换算见
  ApplyMouse（刀 45 收口 tall 模式 TopPad 偏移，全管线统一视口系）。 }
function TuiSession.LocateViewPos(AX, AY: Integer; out ABlock, ALocal,
  ACol: Integer): Boolean;
begin
  { 单源见 session.view（LocatePos 纯函数；与旧内联一致）。 }
  Result := SessionViewLocatePos(ViewRow0(FViewport.H), FViewport.H,
    FModel, FRenderer, AX, AY, ABlock, ALocal, ACol);
end;

function TuiSession.HoverTarget: THoverTarget;
begin
  Result := THoverTarget(FHover.TargetOrd);
end;

function TuiSession.HoverViewRow: Integer;
begin
  Result := FHover.Y;
end;

function TuiSession.HoverViewCol: Integer;
begin
  Result := FHover.X;
end;

{ 刀 46：hover 位置 → buffer 绝对行/列（loop 传给 scan 画链接 hover 样式）。
  无 hover（从未 mkMoved）→ -1/-1；FHover.Y 为视口坐标，加 FViewport.Top 得
  buffer 行；列无横向偏移。 }
function TuiSession.HoverBufferRow: Integer;
begin
  { 行列映射单源见 session.state（HoverBufferRow/Col 纯函数）。 }
  Result := SessionHoverBufferRow(FHover, FViewport.Top);
end;

function TuiSession.HoverBufferCol: Integer;
begin
  Result := SessionHoverBufferCol(FHover);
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
  Result := FScroll.Track;
end;

{ S21 槽位命中判定：滚动条活动且点击在槽位列内（AX/AY = 视口坐标，
  与鼠标管线同系——刀 45）。谓词单源见 scroll 切面（TrackHit 纯函数）。 }
function TuiSession.ScrollTrackAt(AX, AY: Integer): Boolean;
begin
  Result := SessionScrollTrackHit(FScroll, AX, AY);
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
  LRegion.Visible := FViewport.H;
  LRegion.Offset := ViewRow0(FViewport.H);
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
  SessionFollowInvalidate(FFollow);   { S46 P1-1：几何变更作废（单源见 state） }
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
  SessionFollowInvalidate(FFollow);   { S46 P1-1：几何变更作废（单源见 state） }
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
  SessionFollowInvalidate(FFollow);   { S46 P1-1：几何变更作废（单源见 state） }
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
function TuiSession.ClickRootCb(ABlock: Integer): Integer;
begin
  Result := FTree.RootOf(ABlock);
end;

function TuiSession.ClickRootIdCb(ARoot: Integer): string;
begin
  Result := '';
  if (ARoot < 0) or (ARoot >= System.Length(FTree.Nodes)) then
    Exit;
  Result := FTree.Nodes[ARoot].Id;
end;

function TuiSession.ClickFoldedCb(const AId: string): Boolean;
begin
  Result := SessionViewFoldContains(FState.Fold.Tree, AId);
end;

procedure TuiSession.ModalActionAtRow(AX, AY: Integer);
var
  LMermaid, LFoldToggle, LNode, LRootOpen: string;
  LRootFolded, LClear: Boolean;
begin
  { 单击定位装配单源见 session.view（ClickAction 纯装配；根查询经三回调
    注入，与旧内联一致；AClear = 全 miss/kind 守卫退出亦清 latch）。 }
  case SessionViewClickAction(ViewRow0(FViewport.H), FViewport.H,
    FModel, FRenderer, AX, AY, @ClickRootCb, @ClickRootIdCb,
    @ClickFoldedCb, LMermaid, LFoldToggle, LNode, LRootOpen,
    LRootFolded, LClear, FMainX) of
    scaCopyMermaid:
      begin
        SessionModalHitSetMermaid(FModalHit, LMermaid);
        CopyToClipboard(FModalHit.MermaidSource);
      end;
    scaAffordMiss:
      begin
        SessionModalHitClear(FModalHit);
        if LFoldToggle <> '' then
          ToggleMermaidFold(LFoldToggle);
      end;
    scaCopyNode:
      begin
        SessionModalHitSetNode(FModalHit, LNode);
        CopyToClipboard(FModalHit.NodeLabel);
      end;
    scaAllMiss:
      begin
        SessionModalHitClear(FModalHit);
        if LRootFolded then
          FoldRoot(LRootOpen)
        else
          ModalOpenRoot(LRootOpen);
      end;
    scaNone:
      begin
        { kind 守卫退出亦清载荷（旧先清后判）；纯定位失败无操作。 }
        if LClear then
          SessionModalHitClear(FModalHit);
      end;
  end;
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
  { B4：换新清单选中钳制单源见 session.state（TodoSelProject 纯面；
    跨 turn 原索引保持）。 }
  SessionTodoSelProject(FTodoSel, System.Length(FState.Todo));
end;

{ B4 todo 选中钳制（装配单源见 session.state Project）。 }
function TuiSession.TodoSel: Integer;
begin
  Result := FTodoSel.Sel;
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
  { 整文替换单源见 session.composer（ReplaceAll 纯编排：单 undo 快照原文）。 }
  SessionComposerReplaceAll(FEditor, AText);
  FState.Composer.OptimizeHint := '';
  SyncComposerFromEditor;
  SessionCompleteClose(FCompletionBox);
end;

procedure TuiSession.RenderRecentPicker(ABuf: TBuffer;
  const ALayout: TSessionLayout);
begin
  { 整块单源见 session.view（RecentPickerRender 纯编排；与旧内联逐字节一致；
    分组基准经 PickerNowIso 注入，与旧 PickerGroupOf 同源）。 }
  SessionViewRecentPickerRender(ABuf, ALayout, FPicker, FState.Recent,
    PickerNowIso, string(FRenameEditor.Content),
    FRenameMode, FRenameTarget, FRenameFailHint,
    FMoveMode, FMoveTarget, FMoveFailHint, FMoveWithChanges, FTheme);
end;

{ Wave 4 刀 13：变更复核 overlay + transcript 预览装配 }

procedure TuiSession.SetSessionHome(const AHome: string);
begin
  FSessionHome := AHome;
  FPicker.PreviewId := '';
  SetLength(FPicker.PreviewLines, 0);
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
    (FState.Recent.Sel >= System.Length(FPicker.Filtered)) then
    Exit;
  Result := FPicker.Metas[FPicker.Filtered[FState.Recent.Sel]].Id;
end;

{ K4.4 压缩段显示侧推导（调用方薄装配）：复用 EK_META_COMPACTED 决策事件——
  无压缩决策即 0（不打扰）；有则数 = 日志追加消息 − 快照现存（钳零）。
  tui 不解析 payload JSON（分层：JSON 归 session/protocol）；回滚混入时轻微
  高估，见 Plan K4.4 事实修正。O(事件数)，预览已全量加载会话，零新增 IO。 }
function TuiPreviewCompactedTotal(S: TSession;
  const Snap: TSessionSnapshot): Integer;
var
  I, LAppended: Integer;
  LHasCompact: Boolean;
begin
  Result := 0;
  if S = nil then
    Exit;
  LAppended := 0;
  LHasCompact := False;
  for I := 0 to S.EventCount - 1 do
  begin
    if S.GetEvent(I).Kind = EK_MESSAGE_APPENDED then
      Inc(LAppended)
    else if S.GetEvent(I).Kind = EK_META_COMPACTED then
      LHasCompact := True;
  end;
  if not LHasCompact then
    Exit;
  Result := LAppended - Snap.MessageCount;
  if Result < 0 then
    Result := 0;
end;

procedure TuiSession.RefreshTranscriptPreview;
var
  Id: string;
  S: TSession;
  Snap: TSessionSnapshot;
begin
  Id := SelectedRecentId;
  if Id = FPicker.PreviewId then
    Exit;
  FPicker.PreviewId := Id;
  SetLength(FPicker.PreviewLines, 0);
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
      FPicker.PreviewLines := SessionViewReviewTranscriptEx(Snap.Messages, 6,
        TuiPreviewCompactedTotal(S, Snap));
    except
      SetLength(FPicker.PreviewLines, 0);
    end;
  finally
    S.Free;
  end;
end;

function TuiSession.RecentPreviewRows: TStringArray;
begin
  Result := Copy(FPicker.PreviewLines, 0, System.Length(FPicker.PreviewLines));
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
var
  LMsg: string;
begin
  { 差异发现装配单源见 session.view（ReviewDiscover 纯装配；与旧内联一致；
    查询经 ReviewQueryCb 注入，空根/HEAD 由 facet 侧固定）。 }
  SessionViewReviewDiscover(FReview, FReviewSessionAccept,
    FWorkspaceRead <> nil, @ReviewQueryCb, LMsg);
  if LMsg <> '' then
    FReview.Message := LMsg;
end;

procedure TuiSession.CloseReview;
begin
  SessionViewReviewClose(FReview);
end;

function TuiSession.ReviewQueryCb(const ARoot, ARev: string;
  out AHunks: TWorkspaceDiffHunkArray; out AErr: string): Boolean;
begin
  Result := False;
  if FWorkspaceRead = nil then
    Exit;
  Result := FWorkspaceRead.DiffQuery(FWorkRoot, ARev, AHunks, AErr);
end;

procedure TuiSession.ReviewCloseCb;
begin
  SessionViewReviewClose(FReview);
end;

function TuiSession.ApplyReviewDecision(out AEffects: array of TTuiEffect): Integer;
begin
  { 决策装配单源见 session.view（ReviewDecide 纯装配；与旧内联一致）。 }
  Result := SessionViewReviewDecide(FReview, FReviewSessionAccept,
    @ReviewCloseCb, TSessionReviewRestoreFn(FOnReviewRestore), AEffects);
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
  LRow, I, LShow, LMaxVis, LAvail: Integer;
  LG: TModalGeom;
  LHint: string;
begin
  if not FReview.Open then
    Exit;
  Rows := SessionViewReviewRenderRows(FReview);
  { 外壳走 modal：标题/[x] + hunk 行 + 动作；行帽 400 由 review 侧守，
    可见窗按 scrollback 高钳制，滚动数学走 modal Track。 }
  LAvail := Integer(ALayout.Scrollback.Height) - 6;
  if LAvail < 1 then
    LAvail := 1;
  if System.Length(Rows) < LAvail then
    LMaxVis := System.Length(Rows)
  else
    LMaxVis := LAvail;
  LG := ModalGeom(ALayout.Scrollback.X, ALayout.Scrollback.Width,
    ALayout.Scrollback.Bottom, ALayout.Scrollback.Y, 76, LMaxVis,
    System.Length(Rows));
  ModalRenderBox(ABuf, LG,
    ' review (y accept / s session / n reject / esc abort; j/k move, space toggle) ',
    FTheme);
  LRow := LG.Y + 3;
  LShow := System.Length(Rows);
  if LShow > LG.ViewH then
    LShow := LG.ViewH;
  for I := 0 to LShow - 1 do
  begin
    SessionViewModalPopupRow(ABuf, LG.X + 1, LRow, Rows[I], LG.ContentW,
      I = FReview.Cursor, False, FTheme);
    Inc(LRow);
  end;
  ModalRenderTrack(ABuf, LG, System.Length(Rows), 0, FTheme);
  { 脚注单源见 session.view（ReviewHint 纯函数：消息直显/决策映射）。 }
  LHint := SessionViewReviewHint(FReview.Message, FReview.Decision);
  ModalRenderFooter(ABuf, LG, LHint, False, FTheme);
end;

{ S33：自动补全面板（composer 上方；样式同 picker；候选行 = 文本+Detail；单源 CODE888_TUI_PICKER_COMPLETE_MAX） }
procedure TuiSession.RenderCompletion(ABuf: TBuffer;
  const ALayout: TSessionLayout);
begin
  { 整块单源见 session.view（CompletionRender 纯编排；与旧内联逐字节一致）。 }
  SessionViewCompletionRender(ABuf, ALayout, FCompletionBox, FTheme);
end;

procedure TuiSession.RebuildPickerLowerCache;
begin
  { 小写列缓存重建单源见 session.picker（纯构造整体赋回）。 }
  code888.tui.session.picker.TuiPickerBuildLower(FPicker.Metas,
    FPicker.LowerIds, FPicker.LowerTitles);
end;

procedure TuiSession.SetRecentPicker(const AMetas: TSessionMetaArray;
  const ANow: string);
var
  LI: Integer;
begin
  FPicker.Metas := AMetas;
  RebuildPickerLowerCache;
  FState.Recent.Filter := '';
  FPicker.NowIso := ANow;
  FPicker.ScrollTop := 0;
  { 武装解除由尾部分支 RebuildPickerFilter 经 Disarm 覆盖（同值幂等，
    此处不重复落账）。 }
  { S31：默认选中第一个非空会话（新开的空会话排首但无恢复价值，
     Enter 直接跳过它到最近有历史的会话） }
  FState.Recent.Sel := 0;
  for LI := 0 to System.Length(FPicker.Metas) - 1 do
    if FPicker.Metas[LI].MessageCount > 0 then
    begin
      FState.Recent.Sel := LI;
      Break;
    end;
  FState.Recent.Open := System.Length(AMetas) > 0;
  RebuildPickerFilter;
  FPicker.PreviewId := '';
  RefreshTranscriptPreview;
end;

{ S26：按过滤串重建 filtered 下标映射；无匹配时 clamp 选中到 0。
  映射构造单源见 session.picker（TuiPickerFilteredIndices 纯构造）；
  本方法仅持锁执行（武装解除 + 小写列失步自愈 + 整体赋回 + 选中钳制）。 }
procedure TuiSession.RebuildPickerFilter;
var
  LN: Integer;
begin
  { K62 武装解除单源见 session.picker（Disarm 纯面：清武装+清瞬态提示）。 }
  SessionPickerDisarm(FPicker);
  { 小写列失步自愈（等长不变量；异常路径重建后继续） }
  if System.Length(FPicker.LowerIds) <> System.Length(FPicker.Metas) then
    RebuildPickerLowerCache;
  FPicker.Filtered :=
    code888.tui.session.picker.TuiPickerFilteredIndices(
      FPicker.LowerIds, FPicker.LowerTitles,
      LowerCase(FState.Recent.Filter));
  LN := System.Length(FPicker.Filtered);
  if FState.Recent.Sel >= LN then
    FState.Recent.Sel := 0;
end;

{ ── SESSION-TREE 左树：注入/派生/视口/渲染（只读 meta 镜像） ── }

{ S45b：左栏折叠态恢复（工作区桶，跨会话恒定 → loop 只在首帧前注一次）。
  整体替换 Collapsed 键集（归一单源）后重算项目分组 + 视口；键集里当前
  树没有的项目键自然不匹配任何项目行，留着无害，等它哪天回来即可。 }
procedure TuiSession.RestoreTreeFold(const AKeys: TuiFoldIdArray);
begin
  FState.Tree.Collapsed := TuiFoldSetNormalize(AKeys);
  FTreeProjects := TreeBuildProjects(FTreeSessions, FState.Tree.Collapsed);
  TreeFollowVisible;
end;

procedure TuiSession.SetTreeSessions(const AMetas: TSessionMetaArray;
  const ANow: string);
var
  LNow: string;
begin
  { 派生单源见 sessiontree（只读 meta → 会话行；零 I/O、不扫目录）。
    先落**未过滤源**，可见子集交 TreeRefilter 按当前过滤串算——搜索
    改串时只需从源重算，不必重派生 meta。 }
  LNow := ANow;
  if LNow = '' then
    LNow := FormatISO8601UTC(UnixNowSec);
  FTreeSource := TreeBuildFromMetas(AMetas, FTreeCurrentId,
    TreeRunStateOf(FState.Status.State), LNow, FState.Status.State, '');
  TreeRefilter;
end;

{ 过滤串变更 → 重算可见树：可见子集（TreeFilter 纯函数）→ 项目分组 →
  选中按 Id 跨过滤保持（TreeCarrySel，失配归零）→ 视口钳制。零 I/O。 }
procedure TuiSession.TreeRefilter;
var
  LPrevId: string;
begin
  LPrevId := '';
  if (FState.Tree.Sel >= 0) and
    (FState.Tree.Sel <= System.High(FTreeSessions)) then
    LPrevId := FTreeSessions[FState.Tree.Sel].Id;
  FTreeSessions := TreeFilter(FTreeSource, FState.Tree.Filter);
  FTreeProjects := TreeBuildProjects(FTreeSessions, FState.Tree.Collapsed);
  FState.Tree.Sel := TreeCarrySel(FTreeSessions, FState.Tree.Sel, LPrevId);
  FTreeTop := TreeClampTop(FTreeTop, TreeRowsTotal(FTreeProjects,
    FTreeSessions), TreeVisRows);
end;

function TuiSession.TreeNavPrev(out AEffects: array of TTuiEffect): Integer;
begin
  Result := ApplyMsg(TuiMsgTreeSelPrev(System.Length(FTreeSessions)),
    AEffects);
  TreeFollowVisible;
end;

function TuiSession.TreeNavNext(out AEffects: array of TTuiEffect): Integer;
begin
  Result := ApplyMsg(TuiMsgTreeSelNext(System.Length(FTreeSessions)),
    AEffects);
  TreeFollowVisible;
end;

function TuiSession.TreeEnterResume(out AEffects: array of TTuiEffect): Integer;
begin
  Result := 0;
  if (FState.Tree.Sel < 0) or
    (FState.Tree.Sel > System.High(FTreeSessions)) then
    Exit;
  { 当前会话自身恢复 = 空转（无窄口调用）；其余发 efResumeSession }
  if FTreeSessions[FState.Tree.Sel].Id = FTreeCurrentId then
    Exit;
  Result := SessionInputEmitTreeResume(FTreeSessions[FState.Tree.Sel].Id,
    AEffects);
end;

function TuiSession.TreeVisRows: Integer;
begin
  { 内容视口行数 = 左树 rect 高 - chrome 4 行（工具栏/空/搜索/空） }
  Result := FTreeRect.Height - kTreeChromeRows;
  if Result < 0 then
    Result := 0;
end;

function TuiSession.TreeVisible: Boolean;
begin
  Result := FTreeRect.Width > 0;
end;

function TuiSession.TreeCursorProject: Integer;
var
  LI: Integer;
begin
  Result := -1;
  if (FState.Tree.Sel < 0) or (FState.Tree.Sel > System.High(FTreeSessions)) then
    Exit;
  for LI := 0 to System.High(FTreeProjects) do
    if FTreeProjects[LI].Key = FTreeSessions[FState.Tree.Sel].ProjectKey then
      Exit(LI);
end;

procedure TuiSession.TreeFollowVisible;
begin
  if TreeVisRows < 1 then
    Exit;
  FTreeTop := TreeFollowTopSession(FTreeTop, FState.Tree.Sel, FTreeProjects,
    FTreeSessions, TreeVisRows);
end;

procedure TuiSession.RenderTree(ABuf: TBuffer;
  const ALayout: TSessionLayout);
begin
  { 逐帧落账（含隐藏分支）：缩窄终端后键路/视口判据立即回到无树语义，
    不留上一帧宽屏的 rect。 }
  FTreeRect := ALayout.Tree;
  if ALayout.Tree.Width = 0 then
  begin
    { 树退场（缩窄终端）清 hover + 退搜索焦点，避免下一帧宽屏时残留高亮、
      或树不在场却仍吞键盘。 }
    FTreeHit := Default(TTreeHit);
    FTreeSearch := False;
    Exit;
  end;
  if TreeVisRows < 1 then
    Exit;
  { 视口跟随纯面（选中出窗即平移；几何委托 sessiontree 纯函数） }
  TreeFollowVisible;
  { hover 命中面与渲染共用一份 FTreeHit（事件时算、此处画） }
  TreeRenderPanel(ABuf, ALayout.Tree, FTreeProjects, FTreeSessions,
    FState.Tree.Filter, FState.Tree.Sel, FTreeTop, FTreeHit, FTreeSearch,
    FTheme);
end;

{ ── 刀 62：picker 层次/滚动/删除 内部 ─────────────────────────────── }

function TuiSession.PickerNowIso: string;
begin
  if FPicker.NowIso <> '' then
    Result := FPicker.NowIso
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
  显示行号（滚动跟随基准）。分组序列备好后累加单源见 session.picker。 }
var
  LI: Integer;
  LGroups: array of Integer;
begin
  System.SetLength(LGroups, System.Length(FPicker.Filtered));
  for LI := 0 to System.Length(FPicker.Filtered) - 1 do
    LGroups[LI] := PickerGroupOf(FPicker.Metas[FPicker.Filtered[LI]].UpdatedAt);
  code888.tui.session.picker.TuiPickerDisplayModel(LGroups,
    FState.Recent.Sel, ATotal, ASelRow);
end;

procedure TuiSession.PickerEnsureVisible;
{ 视口滚动跟随：选中显示行出窗即平移；越界收敛。跟随单源见 session.picker。 }
var
  LTotal, LSelRow: Integer;
begin
  PickerDisplayModel(LTotal, LSelRow);
  FPicker.ScrollTop :=
    code888.tui.session.picker.TuiPickerFollowTop(
      FPicker.ScrollTop, LTotal, LSelRow);
end;

procedure TuiSession.HandlePickerDelete;
{ 两段式删除：首按武装（标题行提示），再按执行回调——锚 opencode
  「press again to confirm」；成功本地摘除重过滤，失败瞬态提示。
  镜像摘除单源见 session.picker（DeleteShift 整体落账 + 失步自愈）。 }
var
  LMIdx: Integer;
  LId: string;
  LRebuild: Boolean;
begin
  if (FState.Recent.Sel < 0) or
    (FState.Recent.Sel >= System.Length(FPicker.Filtered)) then
    Exit;
  if FPicker.DeleteArmSel <> FState.Recent.Sel then
  begin
    FPicker.DeleteArmSel := FState.Recent.Sel;
    FPicker.DeleteFailHint := False;
    Exit;
  end;
  { 二按确认：武装解除单源见 session.picker（Disarm 纯面；
    此处 FailHint 恒 False（武装时已清、失败赋值在其后），与旧内联一致）。 }
  SessionPickerDisarm(FPicker);
  if FOnPickerDelete = nil then
    Exit;
  LMIdx := FPicker.Filtered[FState.Recent.Sel];
  LId := FPicker.Metas[LMIdx].Id;
  if not FOnPickerDelete(LId) then
  begin
    FPicker.DeleteFailHint := True;
    Exit;
  end;
  code888.tui.session.picker.TuiPickerDeleteShift(FPicker.Metas,
    FPicker.LowerIds, FPicker.LowerTitles, LMIdx, LRebuild);
  if LRebuild then
    RebuildPickerLowerCache;
  RebuildPickerFilter;
  PickerEnsureVisible;
end;

{ picker 子模态参数化单源（rename/move 守卫/映射/预填/提交前检共用）。
  目标挑选单源见 session.picker（SubmodalTarget 纯挑选；-1 = 拒）；
  本方法仅持锁执行（模式落账 + 编辑器预填）。 }
procedure TuiSession.EnterPickerSubmodal(AMove: Boolean);
var
  LTarget: Integer;
  LSeed: string;
begin
  if AMove then
    LTarget := code888.tui.session.picker.TuiPickerSubmodalTarget(
      FState.Recent.Sel, FPicker.Filtered, FOnPickerMove <> nil)
  else
    LTarget := code888.tui.session.picker.TuiPickerSubmodalTarget(
      FState.Recent.Sel, FPicker.Filtered, FOnPickerRename <> nil);
  if (LTarget < 0) or (LTarget >= System.Length(FPicker.Metas)) then
    Exit;
  if AMove then
  begin
    FMoveTarget := LTarget;
    FMoveMode := True;
    FMoveFailHint := False;
    FMoveWithChanges := False;
    LSeed := FPicker.Metas[LTarget].Root;
  end
  else
  begin
    FRenameTarget := LTarget;
    FRenameMode := True;
    FRenameFailHint := False;
    LSeed := FPicker.Metas[LTarget].Title;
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

{ 提交前检单源：越界守卫/空值温和拒/同值幂等退出；True=可调回调。
  决策单源见 session.picker（SubmitOp 纯决策；idempotent 由本方法关子模态）。 }
function TuiSession.PreparePickerSubmit(AMove: Boolean; out ATarget: Integer;
  out ACur, ANew: string): Boolean;
var
  LOp: code888.tui.session.picker.TSessionPickerSubmitOp;
  LMode: Boolean;
begin
  Result := False;
  ATarget := -1;
  ACur := '';
  ANew := string(FRenameEditor.Content);
  if AMove then
  begin
    LMode := FMoveMode;
    ATarget := FMoveTarget;
    if (ATarget >= 0) and (ATarget < System.Length(FPicker.Metas)) then
      ACur := FPicker.Metas[ATarget].Root;
    LOp := code888.tui.session.picker.TuiPickerSubmitOp(True, LMode,
      ATarget, System.Length(FPicker.Metas), ACur, ANew);
  end
  else
  begin
    LMode := FRenameMode;
    ATarget := FRenameTarget;
    if (ATarget >= 0) and (ATarget < System.Length(FPicker.Metas)) then
      ACur := FPicker.Metas[ATarget].Title;
    LOp := code888.tui.session.picker.TuiPickerSubmitOp(False, LMode,
      ATarget, System.Length(FPicker.Metas), ACur, ANew);
  end;
  case LOp of
    psoIdempotent:
      begin
        ExitPickerSubmodal(AMove);
        Exit;
      end;
    psoOk:
      Exit(True);
  else
    Exit;
  end;
end;

{ K84：进入重命名子模态——编辑器预填选中项当前题（opencode DialogPrompt
  value=session()?.title 锚）；无回调能力或无效选中忽略 }
procedure TuiSession.BeginPickerRename;
begin
  EnterPickerSubmodal(False);
end;

{ K84：提交——空题温和拒（保持输入态不闪退）；回调 True 更新列表镜像
  即时可见 + 退出；False 瞬态提示保持模式可改后重试 }
procedure TuiSession.SubmitPickerRename;
var
  LNew, LCur: string;
  LTarget: Integer;
  LRebuild: Boolean;
begin
  if not PreparePickerSubmit(False, LTarget, LCur, LNew) then
    Exit;
  if not FOnPickerRename(FPicker.Metas[LTarget].Id, LNew) then
  begin
    FRenameFailHint := True;
    Exit;
  end;
  { 标题落账单源见 session.picker（整体落账 + 失步自愈）。 }
  code888.tui.session.picker.TuiPickerRenameTitle(FPicker.Metas,
    FPicker.LowerTitles, LTarget, LNew, LRebuild);
  if LRebuild then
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

{ K93：提交——dst 与当前 Root 相同 → 幂等温和退出零回调（域层同键幂等
  的 UI 镜像，防误删行）；空 dst 温和拒保持输入态；回调 True 行移出本桶
  镜像即时可见 + 退出；False 瞬态提示保持模式可改后重试 }
procedure TuiSession.SubmitPickerMove;
var
  LDst, LCur: string;
  LOutc: TSessionMoveOutcome;
  LTarget: Integer;
  LRebuild: Boolean;
begin
  if not PreparePickerSubmit(True, LTarget, LCur, LDst) then
    Exit;
  LOutc := FOnPickerMove(FPicker.Metas[LTarget].Id,
    FPicker.Metas[LTarget].WorkspaceKey, LDst, FMoveWithChanges);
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
    RebuildPickerFilter 收敛）。摘除单源见 session.picker。 }
  code888.tui.session.picker.TuiPickerDeleteShift(FPicker.Metas,
    FPicker.LowerIds, FPicker.LowerTitles, LTarget, LRebuild);
  if LRebuild then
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
begin
  { S33 候选重建单源见 complete 切面（BoxRebuild 整体下沉）；
    本方法仅持锁执行（编辑器文本 + slash 态打包）。 }
  TuiCompletionBoxRebuild(FCompletionBox, string(FEditor.Content),
    FState.Composer.SlashMode);
end;

{ S33：RefreshCompletion + 目录基待拉取且未发时发 efNeedDirList }
function TuiSession.RefreshCompletion(
  out AEffects: array of TTuiEffect): Integer;
begin
  Result := 0;
  ComputeCompletion;
  if FCompletionBox.DirPending and (not FCompletionBox.DirSent) then
  begin
    FCompletionBox.DirSent := True;
    AEffects[0].Kind := efNeedDirList;
    AEffects[0].Payload := FCompletionBox.DirBase;
    Result := 1;
  end;
end;

{ S33：补全选中项写回 editor（覆盖尾部 token；目录基保留） }
procedure TuiSession.ApplyCompletionSelected;
var
  LText, LNew: string;
  LKind: TCompletionKind;
  LS, LL: Integer;
  LNewCaret: Integer;
begin
  if not FCompletionBox.Open or
    (FCompletionBox.Sel >= System.Length(FCompletionBox.Entries)) then
    Exit;
  LText := FEditor.Content;
  TuiCompletionToken(LText, System.Length(LText), LKind, LS, LL);
  if LL = 0 then
    Exit;
  TuiCompletionApply(LText, LS, LL, FCompletionBox.Entries[FCompletionBox.Sel],
    LNew, LNewCaret);
  { 整文替换单源见 session.composer（ReplaceAll 纯编排：单 undo + 尾 caret）。 }
  SessionComposerReplaceAll(FEditor, LNew);
  SyncComposerFromEditor;
  SessionCompleteClose(FCompletionBox);
end;

{ S33：目录条目注入（桥 ListDir 回调）→ 重建候选 }
procedure TuiSession.SetCompletionDirs(const ABase: string;
  const ADirs: TSessionCompleteDirArray);
begin
  FCompletionBox.DirBase := ABase;
  FCompletionBox.DirPending := False;
  FCompletionBox.DirSent := False;
  FCompletionBox.Dirs := ADirs;
  ComputeCompletion;
end;

{ S33：最近会话注入（桥 ListRecent 同源）→ 参与会话候选。
  映射单源见 complete 切面（TuiCompletionSessionEntries 纯构造）；
  本方法仅持锁执行（整体赋回 + 重算）。 }
procedure TuiSession.SetCompletionSessions(const ASessions: TSessionMetaArray);
begin
  FCompletionBox.Sessions := TuiCompletionSessionEntries(ASessions);
  ComputeCompletion;
end;

function TuiSession.CompletionOpen: Boolean;
begin
  Result := FCompletionBox.Open;
end;

function TuiSession.CompletionCandidates: TSessionCompletionArray;
begin
  Result := FCompletionBox.Entries;
end;

{ 子树根定位单源见 code888.tui.session.export；本方法薄转发保门测面。 }
function TuiSession.ModalRootNode: Integer;
begin
  Result := SessionExportRootNode(FTree, FState.Modal.Root);
end;

{ S39/S44 模态动作数：无失败工具 → 尾部连续隐藏「locate ✗」；根数 <2 →
  再隐「diff」（动作栏无空洞；kModalActCount=7 全显）。
  计数单源见 session.export（SessionExportActCount 纯函数）。 }
function TuiSession.ModalActCount: Integer;
begin
  Result := SessionExportActCount(FTree, FState.Modal.Root,
    ModalRootNode, kModalActCount);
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
  { 跳转行单源见 session.export（ModalJumpRow 纯面；与搜索/对比跳转同源）。 }
  LRow := SessionExportModalJumpRow(FTree, FModel, LNode);
  ApplyMsg(TuiMsgSimple(taModalClose), AEffects);
  ApplyMsg(TuiMsgScrollToRow(LRow), AEffects);
end;

{ S43 按当前查询重建命中缓存（查询/根变更后调用；无效根 → 清空）。
  命中构造单源见 session.export（SessionExportSearchHits 纯构造）；
  本方法仅持锁执行（整体赋回）。 }
procedure TuiSession.RebuildModalSearchHits;
begin
  FModalCache.SearchHits := SessionExportSearchHits(FTree, ModalRootNode,
    FState.Modal.Search);
end;

{ S43 命中总数（缓存；测试/渲染计数） }
function TuiSession.ModalSearchCount: Integer;
begin
  Result := System.Length(FModalCache.SearchHits);
end;

{ S43 命中下标拷贝（测试镜像；返回命中总数） }
function TuiSession.ModalSearchHits(out V: array of Integer): Integer;
var
  LI: Integer;
begin
  for LI := 0 to System.Length(FModalCache.SearchHits) - 1 do
    if LI < System.Length(V) then
      V[LI] := FModalCache.SearchHits[LI];
  Result := System.Length(FModalCache.SearchHits);
end;

{ S43 选中索引 getter（测试） }
function TuiSession.ModalSearchSelIndex: Integer;
begin
  Result := FState.Modal.SearchSel;
end;

{ S43 搜索跳转（单键原子，同构 ModalJumpToFail）：复位搜索态 → 关模态 → 滚动到
  命中节点块首行；零命中/空查询/游标越界 → no-op（零 effect）。
  节点挑选单源见 session.export（SearchJumpNode 纯挑选；-1 = 无）。 }
procedure TuiSession.ModalSearchJump(out AEffects: array of TTuiEffect);
var
  LNode: Integer;
  LRow: Int64;
begin
  LNode := SessionExportSearchJumpNode(FModalCache.SearchHits, FState.Modal.SearchSel);
  if LNode < 0 then
    Exit;
  { 跳转行单源见 session.export（ModalJumpRow 纯面：节点→块→首行）。 }
  LRow := SessionExportModalJumpRow(FTree, FModel, LNode);
  { 搜索态复位单源见 session.state（SearchClose 纯面；与旧内联四赋值一致）。 }
  SessionModalSearchClose(FState.Modal);
  ApplyMsg(TuiMsgSimple(taModalClose), AEffects);
  ApplyMsg(TuiMsgScrollToRow(LRow), AEffects);
end;

{ S44 重建对比候选根 = RootIndex 剔除当前根（块序）；无有效根/至多 1 根 → 清空。
  初始选中 = 当前根在 RootIndex 中的前一根（无 → 首候选 0），并 clamp 到候选尾；
  ModalDiffSel 唯一真源是本过程（reducer 只设兜底 0）。
  纯构造单源见 session.export（SessionExportDiffCands；ApplyMsg 分支直调切面）。 }

{ S44 按候选选中算一次差异并进结果区：空候选/游标越界 → no-op 留在 picker；
  结果区记录选中回 0。差异计算单源见 session.export（整体赋回+统计落账）。 }
procedure TuiSession.RebuildDiffTarget;
var
  LTarget: Integer;
begin
  if System.Length(FModalCache.DiffCands) = 0 then
    Exit;
  LTarget := FState.Modal.DiffSel;
  if (LTarget < 0) or (LTarget >= System.Length(FModalCache.DiffCands)) then
    Exit;
  FModalCache.DiffItems := SessionExportDiffItems(FTree, ModalRootNode,
    FModalCache.DiffCands[LTarget], FModalCache.DiffStats);
  { 进结果区单源见 session.state（DiffShowResult 纯面）。 }
  SessionModalDiffShowResult(FState.Modal);
end;

{ S44 对比跳转（同构 ModalSearchJump）：结果区选中差异步对应节点 → 复位对比态 →
  关模态 → 滚动到该节点块首行；无记录或无差异（全同）→ no-op（零 effect）。
  节点挑选单源见 session.export（DiffJumpNode 纯挑选；-1 = 无）。 }
procedure TuiSession.ModalDiffJump(out AEffects: array of TTuiEffect);
var
  LNode: Integer;
  LRow: Int64;
begin
  LNode := SessionExportDiffJumpNode(FModalCache.DiffItems, FState.Modal.DiffResSel,
    FModalCache.DiffStats.Dropped, FModalCache.DiffStats.Added);
  if LNode < 0 then
    Exit;
  { 跳转行单源见 session.export（ModalJumpRow 纯面）。 }
  LRow := SessionExportModalJumpRow(FTree, FModel, LNode);
  { 对比态复位单源见 session.state（DiffClose 纯面；与旧内联五赋值一致；
    候选/记录缓存清零留此）。 }
  SessionModalDiffClose(FState.Modal);
  System.SetLength(FModalCache.DiffCands, 0);
  System.SetLength(FModalCache.DiffItems, 0);
  ApplyMsg(TuiMsgSimple(taModalClose), AEffects);
  ApplyMsg(TuiMsgScrollToRow(LRow), AEffects);
end;

{ S44 候选数/候选拷贝/选中 getters（测试镜像；候选个数即长度） }
function TuiSession.ModalDiffCandidateCount: Integer;
begin
  Result := System.Length(FModalCache.DiffCands);
end;

function TuiSession.ModalDiffCandidates(out V: array of Integer): Integer;
var
  LI: Integer;
begin
  for LI := 0 to System.Length(FModalCache.DiffCands) - 1 do
    if LI < System.Length(V) then
      V[LI] := FModalCache.DiffCands[LI];
  Result := System.Length(FModalCache.DiffCands);
end;

function TuiSession.ModalDiffSelIndex: Integer;
begin
  Result := FState.Modal.DiffSel;
end;

function TuiSession.ModalDiffItemCount: Integer;
begin
  Result := System.Length(FModalCache.DiffItems);
end;

function TuiSession.ModalDiffStatsGetter: TSessionDiffStats;
begin
  Result := FModalCache.DiffStats;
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
  { 根位查找单源见 session.state（LocateRoot 纯函数；-1 未命中）。 }
  LCurPos := SessionNavLocateRoot(FTree.RootIndex, LRootNode);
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

{ 块拼接/拷贝载荷单源见 code888.tui.session.export；本方法薄转发保门测面。 }
function TuiSession.ModalCopyPayload: AnsiString;
begin
  Result := SessionExportCopyPayload(FTree, FModel, ModalRootNode);
end;

{ Markdown 导出载荷单源见 code888.tui.session.export；本方法薄转发保门测面。 }
function TuiSession.ModalExportPayload: AnsiString;
begin
  Result := SessionExportMarkdownPayload(FTree, FModel, ModalRootNode);
end;

{ 刀 48/50/53 纯函数真源见 code888.tui.session.clipboard（外部直调切面）。 }

{ 刀 50：hint 写入——新替旧（同 grok show_toast），过期时刻单源见
  session.clipboard（装配 Write = 文本 + 时钟 + 时长单源）。 }
procedure TuiSession.SetCopyHint(const AHint: string);
begin
  code888.tui.session.clipboard.SessionCopyHintWrite(FCopy, AHint, FClock.NowSec);
end;

function TuiSession.GetClipboardMethod: TClipboardMethod;
begin
  Result := FClipCfg.Method;
end;

procedure TuiSession.SetClipboardMethod(const AValue: TClipboardMethod);
begin
  FClipCfg.Method := AValue;
end;

function TuiSession.GetClipboardTmux: Boolean;
begin
  Result := FClipCfg.TmuxPassthrough;
end;

function TuiSession.GetCopyHint: string;
begin
  Result := FCopy.Hint;
end;

function TuiSession.GetRecentScrollTop: Integer;
begin
  Result := FPicker.ScrollTop;
end;

function TuiSession.GetTickFastCount: Integer;
begin
  Result := FStream.Fast;
end;

function TuiSession.GetTickFullCount: Integer;
begin
  Result := FStream.Full;
end;

function TuiSession.GetNowSeconds: Double;
begin
  Result := FClock.NowSec;
end;

procedure TuiSession.SetNowSeconds(const AValue: Double);
begin
  FClock.NowSec := AValue;
end;

function TuiSession.GetAnimationsEnabled: Boolean;
begin
  Result := FClock.AnimEnabled;
end;

procedure TuiSession.SetAnimationsEnabled(const AValue: Boolean);
begin
  FClock.AnimEnabled := AValue;
end;

{ 刀 50：hint 过期翻转——恰到期清空并返回 True 一次（loop 置重渲）。
  语义单源见 session.clipboard（装配 Advance 复用 state 判定）。 }
function TuiSession.AdvanceCopyHint(ANowSec: Double): Boolean;
begin
  Result := code888.tui.session.clipboard.SessionCopyHintAdvance(
    FCopy, ANowSec);
end;

{ 刀 53 纯函数真源见 code888.tui.session.clipboard（外部直调切面）。 }

{ 统一复制出口：决策单源见 session.clipboard（TuiCopyDecide 三分支；
  grok ClipboardDelivery 语义）。持有者仅执行唯一副作用：
  reject → 落账取消 hint；sink → 钩子捕获 + 落账送达 hint；
  core → TClipboard 真发射 + 结果回填 hint。 }
procedure TuiSession.CopyToClipboard(const AText: string);
var
  LCB: TClipboard;
  LHint: string;
begin
  case code888.tui.session.clipboard.TuiCopyDecide(
    FClipCfg.Method, AText, FCopySink <> nil, LHint) of
    ckeReject:
      begin
        SetCopyHint(LHint);
        Exit;
      end;
    ckeSink:
      begin
        FCopySink(AText);
        SetCopyHint(LHint);
        Exit;
      end;
  end;
  LCB := code888.tui.session.clipboard.TuiBuildClipboard(
    FClipCfg.Method, FClipCfg.TmuxPassthrough);
  SetCopyHint(code888.tui.session.clipboard.TuiCopyHintDelivered(
    FClipCfg.Method, AText, LCB.Copy(AText)));
end;

{ 刀 48：剪贴板设置注入（发布层 config 消费；csAuto 探测——core Detect：
  TERM_PROGRAM/TERM 判 OSC52 支持（iTerm/kitty/alacritty/WezTerm/tmux/screen），
  否则 wl-copy/xclip/xsel/pbcopy 管道；探测失败 → cmNone 静默） }
procedure TuiSession.ApplyClipboard(const ASetting: TClipboardSetting);
begin
  { 装配注入单源见 session.clipboard（Apply 内聚 Detect + 落账）。 }
  code888.tui.session.clipboard.SessionClipboardCfgApply(FClipCfg, ASetting);
end;

{ 拷贝动作内联直调 CopyToClipboard（ModalActionAtRow 两分支）；
  载荷取值器（MermaidCopyPayload/NodeCopyPayload）测试共用保留。 }

{ 刀 37：mermaid affordance 命中源码（'' = 未命中；测试/复制共用） }
function TuiSession.MermaidCopyPayload: string;
begin
  Result := FModalHit.MermaidSource;
end;

{ 刀 47：mermaid 节点单击命中的标签（'' = 未命中；测试/复制共用） }
function TuiSession.NodeCopyPayload: string;
begin
  Result := FModalHit.NodeLabel;
end;

{ 刀 47：整图折叠切换单源见 code888.tui.session.mermaid
  （TuiMermaidFoldToggled 纯函数）；本方法仅持锁执行
  （空源守卫 + 状态写入 + model 重投影注入）。
  key = 内容指纹（fence 体源码）：重投影/追加/压缩后同图同态，不随块索引
  漂移；同内容多图联动折叠（可接受）。变更注入 model 重投影（折叠 → art
  换摘要行 + NodeHits 清空，展开恢复）。 }
procedure TuiSession.ToggleMermaidFold(const ASource: string);
begin
  if ASource = '' then
    Exit;
  FState.Mermaid.FoldKeys :=
    code888.tui.session.mermaid.TuiMermaidFoldToggled(
      FState.Mermaid.FoldKeys, ASource);
  FModel.SetMermaidFoldKeys(FState.Mermaid.FoldKeys);
end;

function TuiSession.ApplyEvent(const AEv: TKeyEvent;
  out AEffects: array of TTuiEffect): Integer;
var
  LAction: TTuiAction;
  LArg: Int64;
  LArgStr: string;
  LHandled: Boolean;
  LSelName: string;
  LTreeProj: Integer;
begin
  { B3a confirm 模态键路：决策单源见 session.input（SessionConfirmKeyOp
    纯决策）；本方法仅持锁执行（字符累积/退格/提交/应答/进理由态）。
    worker 阻塞待应答：y/Y/Enter 批准，n/N/Esc 拒绝；其余键忽略；
    Ctrl 组合穿透下方原有键路（Ctrl+C → taCancel → 桥 deny 待决 +
    中断 turn，不在此吞键）。 }
  case SessionConfirmKeyOp(FConfirm, AEv, kConfirmFeedbackMax) of
    ckoAppendChar:
      begin
        { S43 搜索框同构：可显示字符 UTF-8 累积，200 字节 cap（决策已守卫）。 }
        SessionConfirmBoxAppend(FConfirm, UTF8EncodeToStr(AEv.Ch));
        Exit(0);
      end;
    ckoBackspace:
      begin
        SessionConfirmBoxBackspace(FConfirm);
        Exit(0);
      end;
    ckoSubmitDeny:
      Exit(SessionInputSubmitConfirmDeny(FConfirm, kConfirmFeedbackMax,
        AEffects));
    ckoAbortDeny:
      begin
        SessionConfirmBoxClearFeedback(FConfirm);
        Exit(SessionInputEmitConfirmAnswer(FConfirm, False, AEffects));
      end;
    ckoApprove:
      Exit(SessionInputEmitConfirmAnswer(FConfirm, True, AEffects));
    ckoEnterFeedback:
      begin
        SessionConfirmBoxEnterFeedback(FConfirm);
        Exit(0);
      end;
    ckoDeny:
      Exit(SessionInputEmitConfirmAnswer(FConfirm, False, AEffects));
    ckoIgnore:
      Exit(0);
  end;
  { Wave 4 刀 13：复核 overlay 开时独占键路（决策单源见 session.input；
    y/s/n/Esc + j/k/space，其余忽略；rkNone 吞键零 effect；
    Esc=abort 经 ReviewKey 产决策 effect）。 }
  if FReview.Open then
  begin
    Result := 0;
    if SessionReviewKeyOf(True, AEv) = rkNone then
      Exit(0);
    Exit(ReviewKeyEvent(SessionReviewKeyOf(True, AEv), AEffects));
  end;
  { S22 对话模态键路：决策单源见 session.input（SessionModalKeyOp 纯决策）；
    本方法仅持锁执行（↑↓ 选动作 / Enter 执行选中 / Esc 关闭；
    搜索/对比子模态独占输入，不经 TuiMapKey、不新增全局键路径）。 }
  case SessionModalKeyOp(FState.Modal, AEv,
    System.Length(FModalCache.SearchHits),
    System.Length(FModalCache.DiffCands),
    System.Length(FModalCache.DiffItems)) of
    mkoPass:
      ; { 非模态域 → 落后续共享键路 }
    mkoSearchAppend:
      begin
        { 查询改字单源见 session.state（SearchAppend 纯面：累积+选中回 0）。 }
        SessionModalSearchAppend(FState.Modal, UTF8EncodeToStr(AEv.Ch));
        RebuildModalSearchHits;
        Exit(0);
      end;
    mkoSearchBackspace:
      begin
        { 删尾单源见 session.state（SearchBackspace 纯面）。 }
        SessionModalSearchBackspace(FState.Modal);
        RebuildModalSearchHits;
        Exit(0);
      end;
    mkoSearchUp:
      begin
        SessionModalSearchMove(FState.Modal, -1);
        Exit(0);
      end;
    mkoSearchDown:
      begin
        SessionModalSearchMove(FState.Modal, 1);
        Exit(0);
      end;
    mkoSearchJump:
      begin
        ModalSearchJump(AEffects);
        Exit(0);
      end;
    mkoSearchClose:
      begin
        { Esc 两段式第一段：关搜索回动作栏单源见 session.state（SearchClose）。 }
        SessionModalSearchClose(FState.Modal);
        System.SetLength(FModalCache.SearchHits, 0);
        Exit(0);
      end;
    mkoDiffResUp:
      begin
        SessionModalDiffResMove(FState.Modal, -1);
        Exit(0);
      end;
    mkoDiffResDown:
      begin
        SessionModalDiffResMove(FState.Modal, 1);
        Exit(0);
      end;
    mkoDiffJump:
      begin
        ModalDiffJump(AEffects);
        Exit(0);
      end;
    mkoDiffBackToPicker:
      begin
        { Esc 两段式第二段：回 picker 单源见 session.state（DiffBackToPicker）。 }
        SessionModalDiffBackToPicker(FState.Modal);
        Exit(0);
      end;
    mkoDiffUp:
      begin
        SessionModalDiffMove(FState.Modal, -1);
        Exit(0);
      end;
    mkoDiffDown:
      begin
        SessionModalDiffMove(FState.Modal, 1);
        Exit(0);
      end;
    mkoDiffBuild:
      begin
        RebuildDiffTarget;
        Exit(0);
      end;
    mkoDiffClose:
      begin
        { Esc 两段式第一段：关对比回动作栏单源见 session.state（DiffClose；
          候选/记录缓存清零留此）。 }
        SessionModalDiffClose(FState.Modal);
        System.SetLength(FModalCache.DiffCands, 0);
        System.SetLength(FModalCache.DiffItems, 0);
        Exit(0);
      end;
    mkoActPrev:
      begin
        ApplyMsg(TuiMsgModalSelPrev(ModalActCount), AEffects);
        Exit(0);
      end;
    mkoActNext:
      begin
        ApplyMsg(TuiMsgModalSelNext(ModalActCount), AEffects);
        Exit(0);
      end;
    mkoActRun:
      begin
        ApplyMsg(TuiMsgModalAction(FState.Modal.Sel), AEffects);
        Exit(0);
      end;
    mkoActClose:
      begin
        ApplyMsg(TuiMsgSimple(taModalClose), AEffects);
        Exit(0);
      end;
    mkoIgnore:
      Exit(0);
  end;
  { K84：重命名子模态键路——决策单源见 session.input（SessionRenameKeyOp
    纯决策）；本方法仅持锁执行（Esc 取消 / Enter 提交 / 其余全交编辑器；
    单行 Home/End/退格/undo 自理；Ctrl 组合忽略防误触全局语义）。
    B3a 附带：纯编辑器/子模态状态，零 effect（此前谎报 1）。 }
  case SessionRenameKeyOp(FRenameMode, AEv) of
    rkoPass:
      ; { 非重命名域 → 落后续共享键路 }
    rkoCancel:
      begin
        ExitPickerSubmodal(False);
        Exit(0);
      end;
    rkoSubmit:
      begin
        { 解武装单源见 session.picker（Disarm 纯面；与 pkoUp/pkoDown 同源）。 }
        SessionPickerDisarm(FPicker);
        SubmitPickerRename;
        Exit(0);
      end;
    rkoEdit:
      begin
        FRenameEditor.HandleKey(AEv);
        Exit(0);
      end;
    rkoIgnore:
      Exit(0);
  end;
  { K93：迁移子模态键路——决策单源见 session.input（SessionMoveKeyOp
    纯决策，与重命名同构 + Ctrl+T 随迁开关）；模态互斥由键路顺序保证
    （rename 段先行吞键）。B3a 附带：同上，零 effect。 }
  case SessionMoveKeyOp(FMoveMode, AEv) of
    mvoPass:
      ; { 非迁移域 → 落后续共享键路 }
    mvoCancel:
      begin
        ExitPickerSubmodal(True);
        Exit(0);
      end;
    mvoSubmit:
      begin
        { 解武装单源见 session.picker（Disarm 纯面）。 }
        SessionPickerDisarm(FPicker);
        SubmitPickerMove;
        Exit(0);
      end;
    mvoToggleChanges:
      begin
        FMoveWithChanges := not FMoveWithChanges;   { K99：随迁开关 }
        Exit(0);
      end;
    mvoEdit:
      begin
        FRenameEditor.HandleKey(AEv);
        Exit(0);
      end;
    mvoIgnore:
      Exit(0);
  end;
  { S24 会话 picker 键路：决策单源见 session.input（SessionPickerKeyOp
    纯决策）；本方法仅持锁执行（↑↓ 选会话 / Home/End 跳首尾 /
    Ctrl+D 两段式删除 / Enter 恢复选中 / Esc 关闭）。
    B3a 附带：先置零——backspace/过滤字符/无效 Enter/Home/End 只改纯状态，
    零 effect；此前这些路径不置 Result（Home/End 谎报 1），loop 按未定义
    计数消费 Fx（与 S39 NavigateRoot 同类崩溃机制）。 }
  case SessionPickerKeyOp(FState.Recent.Open, AEv, FState.Recent.Sel,
    System.Length(FPicker.Filtered), FState.Recent.Filter) of
    pkoPass:
      ; { 非 picker 域 → 落后续共享键路 }
    pkoUp:
      begin
        Result := 0;
        { 武装解除单源见 session.picker（Disarm 纯面：清武装+清瞬态提示）。 }
        SessionPickerDisarm(FPicker);
        Result := ApplyMsg(TuiMsgRecentSelPrev(
          System.Length(FPicker.Filtered)), AEffects);
        PickerEnsureVisible;
        RefreshTranscriptPreview;
        Exit;
      end;
    pkoDown:
      begin
        Result := 0;
        { 武装解除单源见 session.picker（Disarm 纯面）。 }
        SessionPickerDisarm(FPicker);
        Result := ApplyMsg(TuiMsgRecentSelNext(
          System.Length(FPicker.Filtered)), AEffects);
        PickerEnsureVisible;
        RefreshTranscriptPreview;
        Exit;
      end;
    pkoHome:
      begin
        Result := 0;
        { 回顶单源见 session.picker（Home 纯面：选中首+回顶+解武装）。 }
        SessionPickerHome(FState.Recent, FPicker);
        RefreshTranscriptPreview;
        Exit;
      end;
    pkoEnd:
      begin
        Result := 0;
        { 选尾单源见 session.picker（End 纯面：选中尾+解武装）。 }
        SessionPickerEnd(FState.Recent, FPicker);
        PickerEnsureVisible;   { 纯状态，零 effect }
        RefreshTranscriptPreview;
        Exit;
      end;
    pkoEnter:
      begin
        Result := ApplyMsg(TuiMsgRecentAction(
          FPicker.Metas[FPicker.Filtered[FState.Recent.Sel]].Id), AEffects);
        Exit;
      end;
    pkoEnterInvalid:
      begin
        Result := 0;
        Exit;
      end;
    pkoClose:
      begin
        Result := ApplyMsg(TuiMsgSimple(taRecentClose), AEffects);
        Exit;
      end;
    pkoFilterBackspace:
      begin
        Result := 0;
        { S26：删过滤尾字符单源见 session.picker（FilterBackspace 纯面；
          空串删尾 no-op，关闭判定不在此）。 }
        SessionPickerFilterBackspace(FState.Recent.Filter);
        RebuildPickerFilter;
        RefreshTranscriptPreview;
        Exit;
      end;
    pkoFilterAppend:
      begin
        Result := 0;
        { S26：可打印字符追加过滤串单源见 session.picker（FilterAppend 纯面；
          空格保留；控制符忽略由决策侧守）。 }
        SessionPickerFilterAppend(FState.Recent.Filter,
          UTF8EncodeToStr(AEv.Ch));
        RebuildPickerFilter;
        RefreshTranscriptPreview;
        Exit;
      end;
    pkoDelete:
      begin
        Result := 0;
        HandlePickerDelete;
        Exit;
      end;
    pkoRename:
      begin
        Result := 0;
        BeginPickerRename;
        Exit;
      end;
    pkoMove:
      begin
        Result := 0;
        BeginPickerMove;
        Exit;
      end;
    pkoIgnore:
      Exit(0);
  end;
  { SESSION-TREE 搜索域（§6 搜索段）：聚焦时独占键盘——可打印字符追加
    过滤串（实时收窄可见树）、退格删末字符、Esc 清空并退出、Enter 提交
    （退出聚焦 + 落下树 Enter 恢复选中会话）、↑↓ 移动树光标（过滤后即时
    导航，**一个光标**：搜索不另立选择器）；其余键吞掉不误触全局快捷键。
    聚焦前只有 Ctrl+F 激活（点搜索框走鼠标域 ttmSearchFocus），其余键照
    常落后续键路（树无 Tab 焦点态，见 §6 焦点取舍）。决策单源见
    session.input（SessionTreeSearchKeyOp 纯决策），本方法仅执行。 }
  case SessionTreeSearchKeyOp(FTreeSearch, TreeVisible and
    (FState.Mode <> tmSlashMenu) and (not FCompletionBox.Open),
    FState.Tree.Filter, AEv) of
    { 注意：ApplyEvent 的返回值 = **effect 条数**（loop 按 N 逐条发），不是
      「要重渲」。纯状态分支必须回 0 —— 回 1 会让 loop 去发一条从未写进
      AEffects 的记录（栈垃圾 → EffectToPort 崩，实测踩过）。 }
    tsoFocus:
      begin
        FTreeSearch := True;
        Exit(0);
      end;
    tsoAppend:
      begin
        { Ch 是 **UCS-4 码位**（nextpas.core.tui.event 的 TKeyEvent 契约），
          追加前按 UTF-8 编码——同一约定见 picker 过滤串单源。 }
        ApplyMsg(TuiMsgTreeFilterSet(FState.Tree.Filter +
          UTF8EncodeToStr(AEv.Ch)), AEffects);
        TreeRefilter;
        Exit(0);
      end;
    tsoBackspace:
      begin
        ApplyMsg(TuiMsgTreeFilterSet(Copy(FState.Tree.Filter, 1,
          System.Length(FState.Tree.Filter) - 1)), AEffects);
        TreeRefilter;
        Exit(0);
      end;
    tsoClear:
      begin
        FTreeSearch := False;
        ApplyMsg(TuiMsgTreeFilterSet(''), AEffects);
        TreeRefilter;
        Exit(0);
      end;
    tsoCommit:
      begin
        { Enter = 提交：退出聚焦保留过滤串，再按树 Enter 语义恢复选中会话
          （过滤后第一个命中即被选中，Enter 直达）。 }
        FTreeSearch := False;
        Exit(TreeEnterResume(AEffects));
      end;
    tsoUp:
      Exit(TreeNavPrev(AEffects));
    tsoDown:
      Exit(TreeNavNext(AEffects));
    tsoIgnore:
      Exit(0);
  end;
  { SESSION-TREE 左树键路（SESSION-TREE.md §6）：树可视 + composer 空 +
    无浮层争用（slash 菜单 / 补全面板）时，↑↓/Home/End 切会话（钳制不
    回绕）、←/→ 折叠/展开光标所在项目、Enter 经 runtime 窄口恢复选中；
    决策单源见 session.input（SessionTreeKeyOp 纯决策），本方法仅持锁
    执行（选中经 dispatch 落账 + 视口跟随 + 投影重建）。域外键照常落后
    续键路——树只夺导航键，composer 有文本时光标键不受影响。 }
  case SessionTreeKeyOp(TreeVisible and (FState.Composer.Input.Text = '') and
    (FState.Mode <> tmSlashMenu) and (not FCompletionBox.Open), AEv,
    System.Length(FTreeSessions)) of
    troUp:
      Exit(TreeNavPrev(AEffects));
    troDown:
      Exit(TreeNavNext(AEffects));
    troHome:
      begin
        Result := ApplyMsg(TuiMsgTreeHome(
          System.Length(FTreeSessions)), AEffects);
        TreeFollowVisible;
        Exit;
      end;
    troEnd:
      begin
        Result := ApplyMsg(TuiMsgTreeEnd(
          System.Length(FTreeSessions)), AEffects);
        TreeFollowVisible;
        Exit;
      end;
    troEnter:
      Exit(TreeEnterResume(AEffects));
    troCollapse, troExpand:
      begin
        LTreeProj := TreeCursorProject;
        if LTreeProj < 0 then
          Exit(0);
        if FTreeProjects[LTreeProj].Collapsed then
        begin
          { 折叠态：← 无操作、→ 展开（翻转即展开） }
          if AEv.Code = kcLeft then
            Exit(0);
        end
        else
        begin
          { 展开态：← 折叠、→ 无操作 }
          if AEv.Code = kcRight then
            Exit(0);
        end;
        Result := ApplyMsg(TuiMsgTreeToggleProject(
          FTreeProjects[LTreeProj].Key), AEffects);
        { 重算与效果数无关：折叠动作自此会带一条 efTreeFoldSave（S45b），
          拿「零效果」当「状态没变」的判据会让树不刷新。 }
        FTreeProjects := TreeBuildProjects(FTreeSessions,
          FState.Tree.Collapsed);
        TreeFollowVisible;
        Exit;
      end;
    troIgnore:
      Exit(0);
  end;
  { S38：slash 菜单键路——决策单源见 session.input（SessionSlashKeyOp
    纯决策）；↑↓ 导航 / Enter 空 filter 执行选中（↑↓ 不抢滚动；
    有 filter 的 Enter 走 dispatch 整行语义；补全与菜单互斥故放前面）；
    D36：slash 菜单为可消解模态，Esc 关闭（此前直落吞键）。 }
  case SessionSlashKeyOp(FState.Mode = tmSlashMenu, AEv,
    FState.Slash.Filter,
    SessionSlashSelected(FState.Slash.Filter, FState.Slash.Sel)) of
    skoPass:
      ; { 非 slash 态 → 落后续共享键路 }
    skoPrev:
      Exit(ApplyMsg(TuiMsgSlashPrev(
        SessionSlashCount(FState.Slash.Filter)), AEffects));
    skoNext:
      Exit(ApplyMsg(TuiMsgSlashNext(
        SessionSlashCount(FState.Slash.Filter)), AEffects));
    skoClose:
      begin
        { Esc 关菜单单源见 session.input（SlashMenuClose 纯面）。 }
        SessionInputSlashMenuClose(FState);
        Exit(0);
      end;
    skoRun:
      Exit(ApplyMsg(TuiMsgSlashCommand(
        SessionSlashSelected(FState.Slash.Filter, FState.Slash.Sel)),
        AEffects));
    skoEnterNoop:
      ; { 非空 filter 或无选中 Enter → 交后续键路（dispatch 整行语义） }
    skoFallthrough:
      ; { 其余键交补全/编辑器键路 }
  end;
  { S33：补全面板键路——决策单源见 session.input（SessionCompleteKeyOp
    纯决策）；开时 ↑↓/Tab/Esc 先落面板（普通模式；须在 FEditor
    之前拦截——core IInputEditor 会吃掉方向键做行内移动）。 }
  case SessionCompleteKeyOp(FCompletionBox.Open, AEv) of
    cpoPass:
      ; { 面板关 → 落后续键路 }
    cpoPrev:
      begin
        SessionCompleteSelMove(FCompletionBox, -1);
        Exit(0);
      end;
    cpoNext:
      begin
        SessionCompleteSelMove(FCompletionBox, 1);
        Exit(0);
      end;
    cpoApply:
      begin
        ApplyCompletionSelected;
        Exit(0);
      end;
    cpoClose:
      begin
        SessionCompleteClose(FCompletionBox);
        Exit(0);
      end;
    cpoFallthrough:
      ; { 其余键交 todo/编辑器键路 }
  end;
  { B4 todo 子视图键路——决策单源见 session.input（SessionTodoKeyOp
    纯决策；S33 补全面板先例：特定面板上下文优先消费方向键）。
    svTodo + 空 composer + 无修饰键：↑↓ 移动选中，Home/End 选首尾；
    其余一律穿透（保打字/编辑器/全局滚动零回归）。纯状态，零 effect。 }
  case SessionTodoKeyOp(FState.Subview = svTodo,
    FState.Composer.Input.Text = '', AEv.Modifiers = [], AEv) of
    tdoPass:
      ; { 非独占域 → 落后续共享键路 }
    tdoUp:
      begin
        SessionTodoSelMove(FTodoSel, -1, System.Length(FState.Todo));
        Exit(0);
      end;
    tdoDown:
      begin
        SessionTodoSelMove(FTodoSel, 1, System.Length(FState.Todo));
        Exit(0);
      end;
    tdoHome:
      begin
        SessionTodoSelSet(FTodoSel, 0, System.Length(FState.Todo));
        Exit(0);
      end;
    tdoEnd:
      begin
        SessionTodoSelSet(FTodoSel, MaxInt, System.Length(FState.Todo));
        Exit(0);
      end;
  end;
  { S39/D3/S38/刀58：编辑器前导航决策单源见 session.input
    （SessionPreEditKeyOp 纯决策）；本方法仅持锁执行（根导航/首末跳转/
    滚动/直粘）。顺序与旧内联分支一致：Alt 优先于空滚动，Ctrl 组合已在
    上方 confirm/复核/模态各段穿透之后。 }
  case SessionPreEditKeyOp(AEv, FState.Composer.Input.Text = '') of
    peoNavPrev:
      Exit(NavigateRoot(-1, AEffects));
    peoNavNext:
      Exit(NavigateRoot(1, AEffects));
    peoJumpFirst:
      Exit(JumpToRootPos(0, AEffects));
    peoJumpLast:
      Exit(JumpToRootPos(FTree.RootCount - 1, AEffects));
    peoScrollUp:
      Exit(ApplyMsg(TuiMsgScrollBy(-1), AEffects));
    peoScrollDown:
      Exit(ApplyMsg(TuiMsgScrollBy(1), AEffects));
    peoScrollTop:
      Exit(ApplyMsg(TuiMsgSimple(taScrollTop), AEffects));
    peoScrollBottom:
      Exit(ApplyMsg(TuiMsgSimple(taScrollBottom), AEffects));
    peoPasteImage:
      begin
        TryPasteClipboardImage;
        Exit(0);
      end;
  end;
  { S19：composer 编辑键先交 core IInputEditor（字符/退格/移动/undo/redo/
    选区/Shift+Enter 换行）；仅无修饰 Enter 返回 False → 交给 dispatch 发送。
    S38+3: Home/End 亦在此让位（行首/行尾）；Ctrl 组合已在上方拦截 }
  if FEditor.HandleKey(AEv) then
  begin
    SyncComposerFromEditor;
    Exit(RefreshCompletion(AEffects));
  end;
  { S20：slash 模式 Tab = 补全选中命令名（全局 Tab 是切换子视图）；
    待执行名单源见 session.input（SlashTabName 纯面：空=不执行）。 }
  if (AEv.Code = kcTab) and FState.Composer.SlashMode then
  begin
    if SessionInputSlashTabName(FState.Slash.Filter, FState.Slash.Sel,
      LSelName) then
      Exit(ApplyMsg(TuiMsgSlashTab(LSelName), AEffects));
    Exit(0);
  end;
  { t17b 经 view 转接面映射（不直命名 TTuiInputMap 类型，不直调 input 叶单元）。 }
  LHandled := SessionViewMapKey(AEv, FViewport.H, FKeybinds, LAction, LArg, LArgStr);
  if not LHandled then
    Exit(0);
  Result := ApplyMsg(TuiMsgFromLegacy(LAction, LArg, LArgStr), AEffects);
end;

{ S19：editor 内容 → reducer 状态镜像（dispatch 只读 Text；slash 判定重建）。
  输入面见 code888.tui.session.input（SessionInputSyncComposer 单源；
  slash 互斥关面板留此）。 }
procedure TuiSession.SyncComposerFromEditor;
var
  LSlash: Boolean;
begin
  SessionInputSyncComposer(FEditor, FState, LSlash);
  if LSlash then
    SessionCompleteClose(FCompletionBox);   { S33：slash 菜单与补全面板互斥 }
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
    { 序号单源见 session.view（NextPlaceholderNo 纯面：现有占位+1）。 }
    LNext := SessionViewNextPlaceholderNo(EditorContent);
    FEditor.PasteText(SessionViewImagePlaceholder(LPath, LNext));
  end
  else
    FEditor.PasteText(AText);
  SyncComposerFromEditor;
  SessionCompleteClose(FCompletionBox);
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
  { 扩展名映射单源见 session.view（ImageExtOfMime 纯映射）。 }
  LExt := SessionViewImageExtOfMime(LMime);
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
  { 序号单源见 session.view（NextPlaceholderNo 纯面；同刀 57 路径语义）。 }
  LNext := SessionViewNextPlaceholderNo(EditorContent);
  FEditor.PasteText(SessionViewImagePlaceholder(LPath, LNext));
  SyncComposerFromEditor;
  SessionCompleteClose(FCompletionBox);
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
begin
  AHandled := False;
  case AMsg.Action of
    taTypeChar:
      begin
        { 逐码点插入单源见 session.composer（InsertText 纯编排）。 }
        SessionComposerInsertText(FEditor, AMsg.Text);
        SyncComposerFromEditor;
        RefreshCompletion(AEffects);
        AHandled := True;
      end;
    taBackspace:
      begin
        { 退格单源见 session.composer（DeleteBackward 纯编排）。 }
        SessionComposerDeleteBackward(FEditor);
        SyncComposerFromEditor;
        RefreshCompletion(AEffects);
        AHandled := True;
      end;
    taComposerMove:
      begin
        { 光标移动单源见 session.composer（Move 纯编排：负左非负右）。 }
        SessionComposerMove(FEditor, AMsg.Arg);
        SyncComposerFromEditor;
        RefreshCompletion(AEffects);
        AHandled := True;
      end;
  end;
end;

function TuiSession.DispatchCb(const AMsg: TTuiMsg;
  out AEffects: array of TTuiEffect): Integer;
var
  LNowSec: Double;
begin
  LNowSec := -1;
  if FClock.AnimEnabled then
    LNowSec := FClock.NowSec;
  Result := TuiDispatchMsg(FState, AMsg, AEffects, LNowSec);
end;

procedure TuiSession.ModalCloseScrollCb(ARoot: Integer);
var
  Fx: array[0..3] of TTuiEffect;
  LNode: Integer;
  LRow: Int64;
begin
  LNode := FirstFailedTool(FTree, ARoot);
  if LNode < 0 then
    Exit;
  LRow := SessionExportModalJumpRow(FTree, FModel, LNode);
  ApplyMsg(TuiMsgSimple(taModalClose), Fx);
  ApplyMsg(TuiMsgScrollToRow(LRow), Fx);
end;

procedure TuiSession.ModalDiffCandsCb(ARoot: Integer);
begin
  SessionExportDiffCands(FTree, ARoot,
    FModalCache.DiffCands, FState.Modal.DiffSel);
end;

function TuiSession.MsgDispatchCb(const AMsg: TTuiMsg; ANowSec: Double;
  out AEffects: array of TTuiEffect): Integer;
begin
  Result := TuiDispatchMsg(FState, AMsg, AEffects, ANowSec);
end;

procedure TuiSession.MsgEditorCb(const AMsg: TTuiMsg;
  out AEffects: array of TTuiEffect; out AHandled: Boolean);
begin
  DispatchMsgToEditor(AMsg, AEffects, AHandled);
end;

procedure TuiSession.MsgEnterCb(const AMsg: TTuiMsg);
begin
  SessionComposerClearIfEmpty(FEditor, FState.Composer.Input.Text);
  SessionCompleteClose(FCompletionBox);
end;

procedure TuiSession.MsgSlashCmdCb(const AMsg: TTuiMsg);
begin
  if TuiCommandParse(AMsg.Text) <> tcOptimize then
    SessionComposerClearIfEmpty(FEditor, FState.Composer.Input.Text);
end;

function TuiSession.MsgModalCb(const AMsg: TTuiMsg;
  out AEffects: array of TTuiEffect): Integer;
begin
  Result := SessionViewModalActionDispatch(FState.Modal.Sel, ModalActCount,
    ModalCopyPayload, ModalExportPayload, ModalRootNode,
    @CopyToClipboard, @ModalCloseScrollCb, @DispatchCb,
    @ModalDiffCandsCb, AMsg, AEffects);
end;

procedure TuiSession.MsgSlashTabCb(const AMsg: TTuiMsg);
begin
  SessionComposerRefillSlash(FEditor, FState.Slash.Filter);
  SyncComposerFromEditor;
end;

function TuiSession.ApplyMsg(const AMsg: TTuiMsg;
  out AEffects: array of TTuiEffect): Integer;
var
  LNowSec: Double;
begin
  { 刀 20：滚动输入流时间注入——动画开启传渲染时钟（进流分帧）；
    关闭 → -1 立即模式（滚动瞬移，对齐历史语义）。 }
  LNowSec := -1;
  if FClock.AnimEnabled then
    LNowSec := FClock.NowSec;
  { dispatch 装配单源见 session.view（DispatchMsg 纯装配；四分支+编辑直达
    经回调注入，与旧内联一致）。 }
  Result := SessionViewDispatchMsg(AMsg,
    SessionInputIsEditAction(AMsg.Action), @MsgEditorCb, @MsgDispatchCb,
    @MsgEnterCb, @MsgSlashCmdCb, @MsgModalCb, @MsgSlashTabCb,
    LNowSec, AEffects);
end;

{ D3：本帧导航环状态（Render 中滚动区尺寸落定后、RenderViewport 前调用；
  行号跳转时实时解析，不滞留行号——流式尾重投影只增不移，根序稳定） }
procedure TuiSession.UpdateNavRing(const ALayout: TSessionLayout);
var
  LKindIsRoot, LFailed, LHasFailed: array of Boolean;
  LK, LCurBlock, LRow0Root: Integer;
begin
  { 帧装配单源见 session.state（NavFrame 纯面；树投影经三布尔列注入，
    与旧内联一致；真值清渲染缓存）。 }
  System.SetLength(LKindIsRoot, System.Length(FTree.Nodes));
  System.SetLength(LFailed, System.Length(FTree.Nodes));
  System.SetLength(LHasFailed, System.Length(FTree.Nodes));
  for LK := 0 to System.Length(FTree.Nodes) - 1 do
  begin
    LKindIsRoot[LK] := FTree.Nodes[LK].Kind = rkRoot;
    LFailed[LK] := FTree.Nodes[LK].Failed;
    if LKindIsRoot[LK] then
      LHasFailed[LK] := FirstFailedTool(FTree, LK) >= 0
    else
      LHasFailed[LK] := False;
  end;
  LCurBlock := BlockIndexAtRow0;
  if LCurBlock >= 0 then
    LRow0Root := FTree.RootOf(LCurBlock)
  else
    LRow0Root := -1;
  if SessionNavFrame(FNav, FTree.RootCount, LKindIsRoot, LFailed,
    LHasFailed, FTree.RootIndex, LRow0Root, ALayout.Scrollback.X,
    ALayout.Scrollback.Y, ALayout.Scrollback.Width,
    ALayout.Scrollback.Height, SessionViewLastRoot(FTree),
    TuiTurnActive(FState.Status.State)) then
    FRenderer.ClearCache;
end;

{ D3：环 overlay（Render + hover 高亮之后；12 tick 各 1 格，当前加粗） }
procedure TuiSession.PaintNavRing(ABuf: TBuffer; const ALayout: TSessionLayout);
var
  LCells: array of TNavTickCellRec;
  LI, LDX, LDY: Integer;
begin
  { 整块单源见 session.view（NavRingPaint 纯编排；与旧内联一致）。 }
  System.SetLength(LCells, System.Length(FNav.Ticks));
  for LI := 0 to System.Length(FNav.Ticks) - 1 do
    if NavTickCell(LI, System.Length(FNav.Ticks), LDX, LDY) then
    begin
      LCells[LI].State := FNav.Ticks[LI].State;
      LCells[LI].Hot := (LI = FNav.Current) or (LI = FNav.HoverTick);
      LCells[LI].DX := LDX;
      LCells[LI].DY := LDY;
    end
    else
    begin
      LCells[LI].State := FNav.Ticks[LI].State;
      LCells[LI].Hot := False;
      LCells[LI].DX := -1;
      LCells[LI].DY := -1;
    end;
  SessionViewNavRingPaint(ABuf, ALayout, FNav, LCells, FTheme);
end;

{ D3：视口坐标 → tick（鼠标同系：X=buffer 列，Y=视口行；-1 未命中）。
  判定单源见 session.state（TickAt 纯面，内聚可见门 + 换算）。 }
function TuiSession.CircleTickAt(AX, AY: Integer): Integer;
begin
  Result := SessionNavTickAt(FNav, AX, AY);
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
  LCells: array of TNavTickCellRec;
  LI, LDX, LDY: Integer;
begin
  { tick 绘制元组现算（NavTickCell 纯几何；view 不直引 tree.nav）。 }
  System.SetLength(LCells, System.Length(FNav.Ticks));
  for LI := 0 to System.Length(FNav.Ticks) - 1 do
    if NavTickCell(LI, System.Length(FNav.Ticks), LDX, LDY) then
    begin
      LCells[LI].State := FNav.Ticks[LI].State;
      LCells[LI].Hot := (LI = FNav.Current) or (LI = FNav.HoverTick);
      LCells[LI].DX := LDX;
      LCells[LI].DY := LDY;
    end
    else
    begin
      LCells[LI].State := FNav.Ticks[LI].State;
      LCells[LI].Hot := False;
      LCells[LI].DX := -1;
      LCells[LI].DY := -1;
    end;
  { 整块单源见 session.view（ViewportRender 纯编排；与旧内联一致）。 }
  SessionViewViewportRender(ABuf, ALayout, FState.View, FFollow, FTree,
    FNav.RootStates, TuiTurnActive(FState.Status.State), FModel, FRenderer,
    FState.Fold.Expanded, FState.Fold.Tree, FSelection, FUnseen, FHover,
    FLinkSpans, LCells, FNav, FViewport.H, FViewport.Top, FImagePixels,
    FTheme);
end;

{ 右栏面板栈（LAYOUT §4.1/§4.2）：Budget → Context → Tools 垂直栈；
  每面板最小高（标题+1 行），放不下整块隐藏；数据 = TTuiStatusInfo + TTuiSideExt；单源 CODE888_TUI_PANEL_MIN_H }
procedure TuiSession.RenderSide(ABuf: TBuffer; const ALayout: TSessionLayout);
var
  LX, LY: Integer;
  LRow: Integer;
begin
  if ALayout.Side.Width = 0 then
    Exit;
  LX := ALayout.Side.X;
  LY := ALayout.Side.Y;
  { Budget/Context/Tools/Subagents 四面板整块单源见 session.view
    （BudgetRender/ContextRender/ToolsRender/SubagentsRender 纯编排；
    与旧内联四段逐字节一致）。 }
  SessionViewSideBudgetRender(ABuf, LX, LY, ALayout.Side.Width,
    ALayout.Side.Height, FState.Status.BudgetPct, FTheme);
  LRow := SessionViewSideBudgetNextRow(LY, ALayout.Side.Height);
  LRow := SessionViewSideContextRender(ABuf, LX, LRow,
    ALayout.Side.Bottom, ALayout.Side.Width, FState.Side.Model,
    FState.Status.SessionId, FTheme);
  LRow := SessionViewSideToolsRender(ABuf, LX, LRow,
    ALayout.Side.Bottom, ALayout.Side.Width, FState.Side.RecentTools,
    FTheme);
  SessionViewSideSubagentsRender(ABuf, LX, LRow,
    ALayout.Side.Bottom, ALayout.Side.Width, FState.Side.Subagents,
    FTheme, FClock.NowSec);
end;

{ 动画帧号：秒 × 帧率（AppLoop OnTick 以秒注入时钟；t17b 经 view 转接面，不直调 motion） }
function TuiSession.AnimFrame: QWord;
begin
  Result := SessionViewAnimFrame(FClock.NowSec);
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
  { 提示文本单源见 session.view（HintText 纯函数：常文 + 按宽截断）。 }
  LText := SessionViewHintText(ALayout.Hint.Width);
  ABuf.SetString(ALayout.Hint.X, ALayout.Hint.Y, LText, ThemeStyleDim(FTheme));
end;

{ K88：倒计时衰减单点——装配推进（单源见 session.state Tick）；
  秒翻转/激活沿返回 True（loop 置重渲依据）；
  首帧哨兵 -1 保证激活后首次调用必翻转 }
function TuiSession.UpdateRetryCountdown(ANowSec: Double): Boolean;
begin
  Result := SessionRetryCountdownTick(FRetry, ANowSec);
end;

function TuiSession.GetRetryCountdownActive: Boolean;
begin
  Result := (FRetryNote <> '') and SessionRetryCountdownActive(FRetry);
end;

{ K83：状态行文本组装单源见 session.state（SessionStatusPreviewText
  值语义组装；RenderStatusLine 消费 + 门测直测面）；本方法仅打包实例态。
  刀 40：off → 空（整行留白契约，布局 rect 恒在）；builtin → 段集拼装。
  K83：RetryNote 次前插段——快照派生态（非空即显示，无独立时钟）；
  刀 50：CopyHint 保持最显著位（双守卫：非空 + 未过期）。
  K88：note 尾缀活倒数「· 等 Ns」（装配展示秒由 SetSnapshot 预卷 +
  UpdateRetryCountdown 推进；≤0 无尾——过渡瞬态不臆造数字） }
function TuiSession.StatusLinePreview: string;
var
  LView: TSessionStatusPreview;
begin
  LView.Status := FState.Status;
  LView.Items := FState.StatusLine.Items;
  LView.RetryNote := FRetryNote;
  LView.RetryRemainS := FRetry.RemainS;
  LView.CopyHint := FCopy.Hint;
  LView.CopyHintUntil := FCopy.UntilSec;
  LView.NowSec := FClock.NowSec;
  Result := SessionStatusPreviewText(FState.StatusLine.Mode, LView);
end;

procedure TuiSession.RenderStatusLine(ABuf: TBuffer; const ALayout: TSessionLayout);
var
  LText: string;
  LFrame: QWord;
  LSpin: string;
  LX0, LXMax: Integer;
  LWB: Boolean;
  LPad: Integer;
  LAnimOn: Boolean;
begin
  LPad := ClampStatusPadding(FState.StatusLine.Padding);
  LWB := WorkbenchActive(ALayout);
  { 预览 + 工作台后缀单源见 session.view（StatusWBText 纯函数）。 }
  LText := StatusLinePreview;
  if LWB then
    LText := SessionViewStatusWBText(LText);
  { X 区间单源见 session.view（StatusSpan 纯函数：两态几何 + 末端钳制）。 }
  SessionViewStatusSpan(ALayout, LWB, LPad, LX0, LXMax);
  if LWB then
  begin
    { 状态行 = 容器内最暗层（fg1/Dim；WORKBENCH §3.1 Surface 底）：
      S20 后位于 Status rect（切换条/子视图区上方），非底边上 1 行。
      底色按文本 span 铺（StatusSpan 区间；span 外为容器底 Border 色——
      span 只管文本区间与 spinner，不定整行底；three band 门测取 span 内列）。 }
    ABuf.FillRect(TRect.Make(LX0, ALayout.Status.Y,
      LXMax - LX0, 1), ' ', StyleFgBg(FTheme.Soft, FTheme.Surface));
  end
  else
    ABuf.ClearRect(ALayout.Status);
  { 动画门谓词单源见 session.view（AnimGate 纯函数；三调用点同谓词语义）；
    主体/shimmer/呼吸光标整框单源见 session.view（StatusLineRender 纯编排）。 }
  LFrame := AnimFrame;
  LAnimOn := SessionViewAnimGate(FClock.AnimEnabled, FScroll.Drag,
    TuiTurnActive(FState.Status.State));
  if LAnimOn then
    LSpin := SessionViewSpinnerChar(LFrame)
  else
    LSpin := '';
  SessionViewStatusLineRender(ABuf, LX0, LXMax, ALayout.Status.Y, LText,
    LSpin, LXMax - LX0, LAnimOn, LFrame, FTheme);
end;

{ 工作台容器（WORKBENCH §1-2）：圆角边框包输入行（normal/wide）；
  narrow 去边框。边框静态（Border 色），内容行 Surface 底。 }
procedure TuiSession.RenderWorkbenchFrame(ABuf: TBuffer;
  const ALayout: TSessionLayout);
var
  LBorder: string;
  LStyle: TStyle;
begin
  if not WorkbenchActive(ALayout) then
    Exit;
  LStyle := ThemeStyleBorder(FTheme);
  { 顶边 + 标题单源见 session.view（WorkbenchTopText 纯函数）。 }
  LBorder := SessionViewWorkbenchTopText(ALayout.Workbench.Width,
    FState.Composer.Optimizing, FState.Composer.OptimizeHint);
  ABuf.SetString(ALayout.Workbench.X, ALayout.Workbench.Y, LBorder, LStyle);
  ABuf.SetString(ALayout.Workbench.Right, ALayout.Workbench.Y, '╮', LStyle);
  { 左右竖边单源见 session.view（WorkbenchSidesRender 纯编排）。 }
  SessionViewWorkbenchSidesRender(ABuf, ALayout.Workbench.X,
    ALayout.Workbench.Right, ALayout.Workbench.Y + 1,
    ALayout.Workbench.Bottom - 1, FTheme);
  { 底边单源见 session.view（WorkbenchBottomText 纯函数）。 }
  LBorder := SessionViewWorkbenchBottomText(ALayout.Workbench.Width);
  ABuf.SetString(ALayout.Workbench.X, ALayout.Workbench.Bottom - 1, LBorder,
    LStyle);
  { S20 切换条（HSep + 标签行）：状态行下方；激活子视图 accent 高亮
    （WORKBENCH §3.3：accent 底 20% 混入 surface + accent 文字） }
  RenderTabbar(ABuf, ALayout);
end;

{ S20 子视图切换条：'├─ [composer] [slash] [todo] [plan] [subagents] ─' }
procedure TuiSession.RenderTabbar(ABuf: TBuffer; const ALayout: TSessionLayout);
begin
  if not WorkbenchActive(ALayout) then
    Exit;
  { 整行单源见 session.view（TabbarRender 纯编排：HSep+标签行；
    标签名表 kTabs 内聚 facet）。 }
  SessionViewTabbarRender(ABuf, ALayout.Subview.Top - 1,
    ALayout.Workbench.X, ALayout.Workbench.Width, ALayout.Workbench.Right,
    FState.Subview, FTheme);
end;

{ 工作台启用（非 narrow/short） }
function TuiSession.WorkbenchActive(const ALayout: TSessionLayout): Boolean;
begin
  { S46 容器判定单源见 session.view（WorkbenchActive 纯函数）。 }
  Result := SessionViewWorkbenchActive(ALayout);
end;

procedure TuiSession.RenderComposer(ABuf: TBuffer; const ALayout: TSessionLayout);
var
  LEditorArea, LCursorArea: TRect;
begin
  { 工作台边框（容器几何）；输入区编排单源见 session.composer。 }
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
    LCursorArea := ALayout.Composer;
  end
  else
  begin
    LEditorArea := TRect.Make(ALayout.Composer.X + 3, ALayout.Composer.Y,
      ALayout.Composer.Width - 3, 1);
    ABuf.ClearRect(TRect.Make(ALayout.Composer.X, ALayout.Composer.Y,
      ALayout.Composer.Width, 1));
    ABuf.SetString(ALayout.Composer.X, ALayout.Composer.Y, '❯',
      ThemeStyleText(FTheme));
    LCursorArea := TRect.Make(ALayout.Composer.X, ALayout.Composer.Y,
      ALayout.Composer.Width, 1);
  end;
  code888.tui.session.composer.SessionComposerRender(FEditor, ABuf,
    LEditorArea, LCursorArea, FTheme);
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

{ 窄/短档 slash 覆盖层：scrollback 底部自顶向下写
  （filter 行 → 组头/命令 → 提示行），超高截断 }
{ B3a confirm 模态盒（worker 阻塞待应答；y/Y/Enter 批准，n/N/Esc 拒绝）。
  居中覆盖层，画在最顶（Render 末尾）；标题 Focus 样式，正文 Dim；
  '__doom_loop__' 展示为 'doom-loop'（协议值不变）。 }
procedure TuiSession.RenderConfirmBox(ABuf: TBuffer; const ALayout: TSessionLayout);
const
  kMaxW = 56;
var
  LG: TModalGeom;
begin
  if not FConfirm.Open then
    Exit;
  { 外壳走 code888.tui.modal（标题 + [x] + 内容 + 动作；内容 3 行固定，
    滚动恒隐藏）。 }
  LG := ModalGeom(ALayout.Scrollback.X, ALayout.Scrollback.Width,
    ALayout.Scrollback.Bottom, ALayout.Scrollback.Y, kMaxW, 3, 3);
  ModalRenderBox(ABuf, LG, SessionViewConfirmTitle(FConfirm.Tool), FTheme);
  SessionViewConfirmRows(ABuf, LG.X + 1, LG.Y + 3, LG.ContentW,
    FConfirm.Tool, FConfirm.Reason, FConfirm.Feedback,
    FConfirm.FeedbackMode, FTheme);
  ModalRenderTrack(ABuf, LG, 3, 0, FTheme);
  if FConfirm.FeedbackMode then
    ModalRenderFooter(ABuf, LG, ' Enter=提交拒绝  Esc=直接拒绝 ', True, FTheme)
  else
    ModalRenderFooter(ABuf, LG, ' Enter=批准  Esc=拒绝 ', True, FTheme);
end;

procedure TuiSession.SetConfirmPending(const ATool, AReason: string);
begin
  SessionConfirmBoxPend(FConfirm, ATool, AReason);
end;

function TuiSession.ConfirmOpen: Boolean;
begin
  Result := FConfirm.Open;
end;

function TuiSession.ConfirmTool: string;
begin
  Result := FConfirm.Tool;
end;

function TuiSession.ConfirmReason: string;
begin
  Result := FConfirm.Reason;
end;

{ B69 纯函数真源见 code888.tui.session.state（SessionConfirmFeedbackOf；
  loop/门测直调切面，门测零改动）。
  应答发射/拒绝提交执行面见 session.input（EmitConfirmAnswer/
  SubmitConfirmDeny；ApplyEvent 四分支直调切面）。 }

{ S22 对话模态（TREE.md §3.2）：子树节点摘要 + 动作栏；覆盖层绘制，
  输入在 ApplyEvent 拦截（↑↓/Enter/Esc）。数据全部来自 FTree（零计算）。 }
procedure TuiSession.RenderModal(ABuf: TBuffer; const ALayout: TSessionLayout);
begin
  { 整块单源见 session.view（ModalRender 纯编排；与旧内联逐字节一致；
    根下标与动作数经 export 现解，与旧 ModalRootNode/ModalActCount 同源）。 }
  SessionViewModalRender(ABuf, ALayout, FState.Modal, FModalCache,
    FTree, FModel, FTheme);
end;

procedure TuiSession.RenderSlashOverlay(ABuf: TBuffer;
  const ALayout: TSessionLayout);
begin
  { 整块单源见 session.view（SlashOverlayRender 纯编排；与旧内联逐字节一致）。 }
  SessionViewSlashOverlayRender(ABuf, ALayout, FState.Slash.Filter,
    FState.Slash.Sel, FTheme);
end;

procedure TuiSession.RenderSlashMenu(ABuf: TBuffer; const ALayout: TSessionLayout);
begin
  { 整块单源见 session.view（SlashMenuRender 纯编排；与旧内联逐字节一致；
    窄档回退覆盖层内聚其中）。 }
  SessionViewSlashMenuRender(ABuf, ALayout, FState.Composer.SlashMode,
    FState.Slash.Filter, FState.Slash.Sel, FTheme);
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

procedure TuiSession.RenderTodoView(ABuf: TBuffer; const ALayout: TSessionLayout);
begin
  { 列表整块单源见 session.view（TodoRowsRender 纯编排：空态/全成/
    溢出+行+选中❯；与旧内联逐字节一致）。 }
  SessionViewTodoRowsRender(ABuf, ALayout.Subview.X, ALayout.Subview.Top,
    ALayout.Subview.Bottom, ALayout.Subview.Width, FTodoSel.Sel,
    FState.Todo, FTheme);
end;

{ 刀 22: plan 视图——最近 plan 工具内容多行展示（子视图区内逐行截断；
  空态占位提示 agent 可调 plan 工具） }
procedure TuiSession.RenderPlanView(ABuf: TBuffer; const ALayout: TSessionLayout);
begin
  { 整块单源见 session.view（PlanRender 纯编排；与旧内联逐字节一致）。 }
  SessionViewPlanRender(ABuf, ALayout, FState.Plan, FTheme);
end;

procedure TuiSession.RenderSubagentsView(ABuf: TBuffer;
  const ALayout: TSessionLayout);
begin
  { 整块单源见 session.view（SubagentsViewRender 纯编排；与旧内联逐字节一致）。 }
  SessionViewSubagentsViewRender(ABuf, ALayout, FState.Side.Subagents, FTheme);
end;

procedure TuiSession.FrameNavCb(const ALayout: TSessionLayout);
begin
  UpdateNavRing(ALayout);
end;

procedure TuiSession.FrameViewportCb(ABuf: TBuffer;
  const ALayout: TSessionLayout);
begin
  { 主列左缘随帧落账（消息绘制/鼠标命中的文本列基准；无左树时恒 0） }
  FMainX := ALayout.Scrollback.X;
  RenderViewport(ABuf, ALayout);
end;

procedure TuiSession.FrameTreeCb(ABuf: TBuffer;
  const ALayout: TSessionLayout);
begin
  RenderTree(ABuf, ALayout);
end;

procedure TuiSession.FrameScrollCb(ABuf: TBuffer;
  const ALayout: TSessionLayout; const ATrack: TRect;
  const ARegion: TSessionScrollRegion);
begin
  FScrollCtrl.Render(ABuf, ATrack, ARegion, FTheme);
end;

procedure TuiSession.FramePanelsCb(ABuf: TBuffer;
  const ALayout: TSessionLayout);
begin
  RenderSide(ABuf, ALayout);
  RenderHint(ABuf, ALayout);
  RenderStatusLine(ABuf, ALayout);
  RenderComposer(ABuf, ALayout);
end;

procedure TuiSession.FrameOverlaysCb(ABuf: TBuffer;
  const ALayout: TSessionLayout);
begin
  if FState.Modal.Root <> '' then
    RenderModal(ABuf, ALayout)
  else if FState.Recent.Open then
    RenderRecentPicker(ABuf, ALayout)
  else if FCompletionBox.Open then
    RenderCompletion(ABuf, ALayout)
  else
    RenderSlashMenu(ABuf, ALayout);
  RenderSubview(ABuf, ALayout);
  if FConfirm.Open then
    RenderConfirmBox(ABuf, ALayout);
  if FReview.Open then
    RenderReviewOverlay(ABuf, ALayout);
end;

procedure TuiSession.Render(ABuf: TBuffer);
begin
  { 帧装配单源见 session.view（FrameRender 纯装配；布局+落账+段顺序，
    段绘制经六回调注入：nav/viewport/tree/scroll/panels/overlays）。 }
  SessionViewFrameRender(ABuf, ABuf.Width, ABuf.Height, FState.PanelsVisible,
    True, FEditor.LineCount, FViewport, FScroll, FModel, FRenderer, FUnseen,
    FState.View, FFollow, @FrameNavCb, @FrameViewportCb, @FrameTreeCb,
    @FrameScrollCb, @FramePanelsCb, @FrameOverlaysCb);
end;

{ ── 快照派生纯函数单源见 code888.tui.session.derive ── }

end.
