unit code888.tui.session.input;

{**
 * t17a 会话输入面 facet（第一刀）。
 *
 * composer/slash/补全触发的纯输入语义单源；TuiSession 仅持 editor 与面板
 * 状态并薄委托，不在此落 IO。const 串零拷贝只读；out 数组由调用方接管
 * （异常路径恒置空数组，fail-closed）。Msg 构造仍经 app.TuiMsg*（本面
 * 只做动作分类与 slash 纯派生，不重复载荷语义）。
 *
 * 对照 codex 强类型 Action 载荷取编译期配对，拒其大联合体直透渲染；
 * 对照 opencode slash 菜单纯过滤取 const 入参风格。
 *}

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.tui.event,
  nextpas.core.text.utf8,   { 追加守卫按字节预算 }
  nextpas.core.tui.widget.input_editor,
  code888.protocol,
  code888.tui.app,
  code888.tui.port,
  code888.tui.review,
  code888.tui.session.confirm.types,
  code888.tui.session.state,
  code888.tui.sessiontree,
  code888.tui.slash;

type
  { confirm 模态键路决策（ApplyEvent 首分支单源；facet 纯决策零副作用，
    持有者据此执行唯一副作用：字符累积/退格/提交/应答/进理由态）。
    ckoPass = 非 confirm 域或 Ctrl 穿透 → 落后续共享键路；
    ckoIgnore = 吞键零 effect；其余为唯一执行动作。 }
  TSessionConfirmKeyOp = (ckoPass, ckoIgnore, ckoAppendChar,
    ckoBackspace, ckoSubmitDeny, ckoAbortDeny, ckoApprove, ckoApproveAlways,
    ckoEnterFeedback, ckoDeny,
    { R-B33：docked 操作台三阶段键路。 }
    ckoSelectPrev, ckoSelectNext, ckoScrollUp, ckoScrollDown,
    ckoActivate, ckoEnterAlways, ckoAlwaysSave, ckoAlwaysCancel,
    ckoRejectSubmit, ckoRejectBack, ckoPageUp, ckoPageDown);

{ confirm 键路决策（const 装配/事件零拷贝只读；cap 字节上限调用方传入，
  与 SubmitConfirmDeny 归一化同 cap；坏参收敛 ckoPass/ckoIgnore）。 }
function SessionConfirmKeyOp(const ABox: TSessionConfirmBox;
  const AEv: TKeyEvent; ACapBytes: Integer): TSessionConfirmKeyOp;
{ COMPAT：旧散参签名薄转装配面（一版过渡，下一 Phase 移除，外部勿新增调用）。 }
function SessionConfirmKeyOpLegacy(AConfirmOpen, AFeedbackMode: Boolean;
  const AEv: TKeyEvent; const AFeedback: string;
  ACapBytes: Integer): TSessionConfirmKeyOp;
{ 复核键路决策（overlay 开时独占；const 事件零拷贝只读；rkNone = 吞键
  零 effect；坏参收敛 rkNone）。 }
function SessionReviewKeyOf(AReviewOpen: Boolean;
  const AEv: TKeyEvent): TReviewKey;
type
  { 对话模态键路决策（ApplyEvent 模态分支单源；facet 纯决策零副作用，
    持有者据此执行唯一副作用：搜索串/选中/命中缓存/对比阶段/动作分发）。
    mkoPass = 非模态域 → 落后续共享键路；mkoIgnore = 吞键零 effect；
    mkoSearch Append/Backspace/Up/Down/Jump/Close 分支；mkoDiff* 两阶段；
    mkoAct* 动作栏四键。 }
  TSessionModalKeyOp = (mkoPass, mkoIgnore,
    mkoSearchAppend, mkoSearchBackspace, mkoSearchUp, mkoSearchDown,
    mkoSearchJump, mkoSearchClose,
    mkoDiffResUp, mkoDiffResDown, mkoDiffJump, mkoDiffBackToPicker,
    mkoDiffUp, mkoDiffDown, mkoDiffBuild, mkoDiffClose,
    { FH-D2-①：fork/X 两阶段独占（与 mkoDiff* 同形；空 picker Enter 上浮由执行侧静默 no-op）。 }
    mkoForkUp, mkoForkDown, mkoForkRun, mkoForkClose,
    mkoXResUp, mkoXResDown, mkoXJump, mkoXBackToPicker,
    mkoXUp, mkoXDown, mkoXBuild, mkoXClose,
    { P3-bptui：断点调用选择器独占（与 mkoFork* 同形；空 picker Enter
      上浮由执行侧静默 no-op；末位追加，既有序号不动；
      P2-50 加 mkoBpRunDisabled（Space 设禁用点，借 codex picker
      space-toggle 形 + review rkToggle 同形；Enter 仍启用点）。 }
    mkoBpUp, mkoBpDown, mkoBpRun, mkoBpClose, mkoBpRunDisabled,
    { R-B66：内容翻页（PageUp/PageDown）。与动作栏 ↑↓ 正交：↑↓ 移选中，
      翻页移内容。此前基础模态没有滚动状态，长子树尾部静默丢弃。 }
    mkoScrollUp, mkoScrollDown,
    mkoActPrev, mkoActNext, mkoActRun, mkoActClose);

{ 对话模态键路决策（const 模态态/事件零拷贝只读；命中/候选/记录长度
  调用方传入做钳制；坏参收敛 mkoPass/mkoIgnore）。
  FH-D2-①：fork/X 候选数经 AForkCandN/AXCandN/AXItemN（默认 0 = 未接调用方收敛 ignore）。
  P3-bptui：断点候选数经 ABpCandN（默认 0 同族）。 }
function SessionModalKeyOp(const AModal: TTuiModalState;
  const AEv: TKeyEvent; ASearchHitN, ADiffCandN,
  ADiffItemN: Integer; AForkCandN: Integer = 0; AXCandN: Integer = 0;
  AXItemN: Integer = 0; ABpCandN: Integer = 0): TSessionModalKeyOp;
type
  { 重命名子模态键路决策（ApplyEvent rename 段单源；facet 纯决策零副作用，
    持有者据此执行唯一副作用：取消/提交/编辑器键）。
    rkoPass = 非重命名域 → 落后续共享键路；rkoIgnore = 吞键零 effect
    （Ctrl 组合防误触 + 未知键，仍独占不穿透）。 }
  TSessionRenameKeyOp = (rkoPass, rkoCancel, rkoSubmit, rkoEdit, rkoIgnore);
  { 迁移子模态键路决策（与重命名同构 + Ctrl+T 随迁开关；模态互斥由键路
    顺序保证，rename 段先行）。mvoPass = 非迁移域 → 落后续共享键路；
    mvoIgnore = 吞键零 effect。 }
  TSessionMoveKeyOp = (mvoPass, mvoCancel, mvoSubmit, mvoToggleChanges,
    mvoEdit, mvoIgnore);

{ 重命名键路决策（const 事件零拷贝只读；坏参收敛 rkoPass/rkoIgnore）。 }
function SessionRenameKeyOp(ARenameMode: Boolean;
  const AEv: TKeyEvent): TSessionRenameKeyOp;
{ 迁移键路决策（const 事件零拷贝只读；坏参收敛 mvoPass/mvoIgnore）。 }
function SessionMoveKeyOp(AMoveMode: Boolean;
  const AEv: TKeyEvent): TSessionMoveKeyOp;
type
  { 会话 picker 键路决策（ApplyEvent picker 段单源；facet 纯决策零副作用，
    持有者据此执行唯一副作用：选中移动/过滤串/删除/子模态/恢复/关闭）。
    pkoPass = 非 picker 域 → 落后续共享键路；pkoIgnore = 吞键零 effect；
    pkoEnterInvalid = 越界 Enter 吞键（先置零，零 effect）；
    pkoFilterClear = 名册 Esc 两段式第一段（清过滤串、保持打开）。 }
  TSessionPickerKeyOp = (pkoPass, pkoIgnore, pkoUp, pkoDown, pkoHome,
    pkoEnd, pkoEnter, pkoEnterInvalid, pkoClose, pkoFilterBackspace,
    pkoFilterAppend, pkoDelete, pkoRename, pkoMove, pkoFilterClear);

{ picker 键路决策（const 事件/过滤串零拷贝只读；选中与列表长度调用方传入
  做钳制；坏参收敛 pkoPass/pkoIgnore）。AReadOnly=True 时跨会话写键
  （Ctrl+D/R/O）一律 pkoIgnore（P2-166 名册）；AEscClearsFilter=True 时
  过滤串非空则 Esc 先清串（pkoFilterClear），再按一次才 pkoClose。 }
function SessionPickerKeyOp(APickerOpen: Boolean; const AEv: TKeyEvent;
  ASel, AFilteredN: Integer; const AFilter: string;
  AReadOnly: Boolean = False;
  AEscClearsFilter: Boolean = False): TSessionPickerKeyOp;
type
  { slash 菜单键路决策（ApplyEvent slash 段单源；facet 纯决策零副作用，
    持有者据此执行唯一副作用：导航/关闭/空 filter 执行选中）。
    skoPass = 非 slash 态 → 落后续共享键路；skoFallthrough = 其余键交
    补全/编辑器键路；skoEnterNoop = 非空 filter 或无选中 Enter 吞键。 }
  TSessionSlashKeyOp = (skoPass, skoPrev, skoNext, skoClose,
    skoRun, skoEnterNoop, skoFallthrough);
  { 补全面板键路决策（开时 ↑↓/Tab/Esc 先落面板；facet 纯决策零副作用）。
    cpoPass = 面板关 → 落后续键路；cpoFallthrough = 其余键交 todo/编辑器。 }
  TSessionCompleteKeyOp = (cpoPass, cpoPrev, cpoNext, cpoApply,
    cpoClose, cpoFallthrough);
  { todo 子视图键路决策（svTodo + 空 composer + 无修饰键四键独占；纯决策）。
    tdoPass = 非独占域 → 落后续共享键路。 }
  TSessionTodoKeyOp = (tdoPass, tdoUp, tdoDown, tdoHome, tdoEnd);

{ slash 键路决策（const 事件/过滤串零拷贝只读；选中名调用方传入做空判；
  坏参收敛 skoPass/skoFallthrough/skoEnterNoop）。 }
function SessionSlashKeyOp(ASlashMenu: Boolean; const AEv: TKeyEvent;
  const AFilter, ASelName: string): TSessionSlashKeyOp;
{ 补全键路决策（const 事件零拷贝只读；坏参收敛 cpoPass/cpoFallthrough）。 }
function SessionCompleteKeyOp(ACompletionOpen: Boolean;
  const AEv: TKeyEvent): TSessionCompleteKeyOp;
{ todo 键路决策（const 事件/文本零拷贝只读；坏参收敛 tdoPass）。 }
function SessionTodoKeyOp(ASubviewTodo, AComposerEmpty: Boolean;
  ANoModifiers: Boolean; const AEv: TKeyEvent): TSessionTodoKeyOp;
type
  { SESSION-TREE 左树键路决策（ApplyEvent 树段单源；facet 纯决策零副作用）。
    troPass = 非树域 → 落后续共享键路（打字/快捷键照常）；
    troIgnore = 树域内无会话可操作（空表）→ 吞键零 effect；
    其余为唯一执行动作：上下切会话（钳制不回绕）、首尾跳转、
    Enter 恢复选中、左右折叠/展开光标所在项目。 }
  TSessionTreeKeyOp = (troPass, troIgnore, troUp, troDown, troHome, troEnd,
    troEnter, troCollapse, troExpand);

{ 左树键路决策（ATreeActive = 树可视且 composer 空且无浮层争用，由调用方
  按 SESSION-TREE §6 域判据算好；AN = 当前树会话数；坏参收敛
  troPass/troIgnore）。 }
function SessionTreeKeyOp(ATreeActive: Boolean; const AEv: TKeyEvent;
  AN: Integer): TSessionTreeKeyOp;
type
  { SESSION-TREE 左树鼠标决策（ApplyMouse 树段单源；facet 纯决策零副作用）。
    ttmNone = 指针带内但无可执行动作（chrome 空行/搜索框占位/内容留白/
    非左键/hover 未变）→ 事件仍被树带消费（不落到消息面），零副作用；
    ttmHover = 命中面变化（含移出带外→清空，调用方落账并重渲；锚 grok
    「hover 变了才重绘」）；
    ttmResume = 点会话块任一行 → 选中该会话并经窄口恢复（单击即切，
      锚 opencode 列表单击即导航；AHitIsCurrent 命中当前会话时零 effect
      空转，与键路 Enter 同一 no-op 规则）；
    ttmToggleProject = 点项目头折叠/展开（锚 opencode 侧栏插件 ▼/▶
      点按、grok 任务组头点按）；
    ttmNewSession = 点工具栏 '[+]' 新建会话；
    ttmScrollUp/Down = 带内滚轮（只滚树，不滚消息——按带分轨；步长
      视口封顶由 TreeWheelLines 给）；
    ttmTrackDown = 点滚动条槽位（拇指/上页/下页由调用方经
      TuiScrollCtrl.Hit 判，本面不重算滑块几何）。 }
  TSessionTreeMouseOp = (ttmNone, ttmHover, ttmResume, ttmToggleProject,
    ttmNewSession, ttmScrollUp, ttmScrollDown, ttmTrackDown,
    ttmSearchFocus);

{ 左树鼠标决策（ATreeActive = 树可视且无浮层争用，由调用方按
  SESSION-TREE §6 域判据算好；const 命中面零拷贝；AHitIsCurrent = 命中
  会话即当前会话（no-op 判据由调用方按 Id 比对）；坏参收敛 ttmNone）。 }
function SessionTreeMouseOp(ATreeActive: Boolean; AKind: TMouseEventKind;
  AButton: TMouseButton; const AHit, APrevHit: TTreeHit;
  AHitIsCurrent: Boolean): TSessionTreeMouseOp;
type
  { SESSION-TREE 左树搜索域键路（ApplyEvent 搜索段单源；facet 纯决策零
    副作用）。tsoPass = 落后续共享键路（聚焦前的全部键：↑↓/Enter 归树
    导航/恢复、其余归 composer；聚焦时的 ↑↓/Enter 透传给树键路，**一个
    光标**，搜索不另立选择器）；tsoFocus = 点搜索框 / Ctrl+F 激活（不吞
    已有过滤串）；tsoAppend = 追加一字符（锚 codex resume_picker 的
    `Char(c)` 无修饰即入串）；tsoBackspace = 删末字符（串空忽略）；
    tsoCommit = Enter：退出聚焦 + 走树 Enter 恢复选中会话（锚 opencode
    dialog-select 的 Enter 跳转）；tsoClear = Esc：清空过滤串并退出聚焦
    （一键回全量树）；tsoUp/tsoDown = 过滤后即时移动树光标；
    tsoIgnore = 聚焦时其余键独占吞掉（打字时不误触全局快捷键，锚 codex
    搜索输入独占）。 }
  TSessionTreeSearchOp = (tsoPass, tsoFocus, tsoAppend, tsoBackspace,
    tsoCommit, tsoClear, tsoUp, tsoDown, tsoIgnore);

{ 左树搜索域键路决策（AVisible = 树在场，不在场则搜索域不存在；AFilter =
  当前过滤串供退格空串守卫；坏参收敛 tsoPass）。 }
function SessionTreeSearchKeyOp(ASearchActive, AVisible: Boolean;
  const AFilter: string; const AEv: TKeyEvent): TSessionTreeSearchOp;
{ 树 Enter 恢复发射（AId 空 → 零 effect 温和拒；仅装 efResumeSession，
  恢复经 runtime 窄口，TUI 不持可写 Session、不扫目录）。 }
function SessionInputEmitTreeResume(const AId: string;
  out AEffects: array of TTuiEffect): Integer;
{ 树工具栏 '[+]' 新会话发射（与 /new 同一窄口 efNewSession，无载荷）。 }
function SessionInputEmitTreeNew(out AEffects: array of TTuiEffect): Integer;
type
  { ApplyEvent 编辑器前导航决策（尾部分支单源；facet 纯决策零副作用，
    持有者据此执行唯一副作用：根导航/首末跳转/滚动/直粘）。
    peoPass = 落编辑器与后续键路；其余为唯一执行动作。 }
  TSessionPreEditKeyOp = (peoPass, peoNavPrev, peoNavNext,
    peoJumpFirst, peoJumpLast, peoScrollUp, peoScrollDown,
    peoScrollTop, peoScrollBottom,
    { t13q：Ctrl+V 从「只贴图片」扩成「贴系统剪贴板文本，文本为空或形如
      图片路径时再落到图片链」——键位与判据都只有一个，名字跟着语义走。 }
    peoPasteSystem,
    { t13q：Ctrl+C / Ctrl+X —— **仅在编辑器确有选区时**才截胡。三仓对照：
      codex（Ctrl+C = 中断/退出）、grok（Ctrl+C = 有草稿则清草稿、空则交还
      上层）**都没有把 Ctrl+C 绑复制**；只有 opencode 在分发层做「有选区就
      复制并 stopPropagation，否则落回 prompt.clear」
      （`util/selection.ts:53-60`）。本仓取的就是这一条：**不抢按键定义、
      只在有东西可复制时截胡**，没有选区的 Ctrl+C 照旧穿到编辑器（空操作），
      既不改变现状也不吞键。 }
    peoCopySelection, peoCutSelection,
    { t13q：Ctrl+C 阶梯的第二级——无选区但 turn 在飞 ⇒ 中断。改前这条**完全
      不存在**（`efCancelRun` 只有 `/cancel` 与 Esc→etTask 两个来源），而
      `LAYOUT §6` 明写「Ctrl+C 语义不随焦点变化：始终 = 中断当前运行」——
      文档承诺过、实现没做。锚 codex `should_interrupt_running_task`
      （`bottom_pane/mod.rs:1420`）与 grok 的三态阶梯
      （`prompt_widget/mod.rs:1796-1803`：草稿非空→清草稿、空→交还上层交
      给中断）。第三级（无选区且无 turn）落 peoPass，穿到编辑器做空操作。 }
    peoInterrupt,
    { R-B65：Alt+Enter → 打开**视口首行所在根**的对话模态（键盘单键到达
      节点详情的唯一入口）。改前这条缺口是实打实的可访问性缺陷：R-B64 让
      失败根模态显示完整原因，可模态**只有鼠标能开**（`ModalActionAtRow`
      仅由鼠标路径调用），无鼠标用户在真终端里看不到被截断的原因尾部
      （探针实测 `api.example.com` 完全不出现）。四仓对照：codex 把整条
      transcript 当可滚动 overlay（无逐块选中，**拒绝**——本仓已有
      PageUp/PageDown 与 Ctrl+Home/End，缺的是「按块深入」）；
      grok-build `actions/defaults.rs:381-393` 的 `OpenBlockViewer`
      `default_key: key!(Enter)` + `context: When::ScrollbackFocused`
      （**采纳模型**：详情属「选中对象 + 单键」，不是坐标）；deepseek-harness
      详情经命令可达（**采纳判据**）。键选 Alt+Enter：`Alt+↑/↓` 已是根
      导航、`Alt+Home/End` 是首末跳转，Alt+Enter 是同一族的自然延伸，
      且全仓此前零占用（`Ctrl+O` 只在会话名册打开时被占）。 }
    peoOpenRoot);

{ 编辑器前导航决策（const 事件/空态零拷贝只读；Alt/Ctrl 修饰优先于
  空输入滚动，顺序与旧内联分支一致；坏参收敛 peoPass）。AHasSel = 编辑器
  当前是否有选区（Ctrl+C/X 的截胡前提，见枚举处注）；ATurnActive = turn 在飞
  （Ctrl+C 阶梯第二级的前提）。 }
function SessionPreEditKeyOp(const AEv: TKeyEvent;
  AComposerEmpty, AHasSel, ATurnActive: Boolean): TSessionPreEditKeyOp;

{ t13s：Ctrl+C 是否**不该**在框架的退出策略里被判掉（路由闸单源）。
  core `nextpas.core.tui.event.pas:213-225` 的 `IsQuit` 把 Ctrl+C 与 Ctrl+Q
  一律判退出（裸 q/Q 与 Esc 被特意排除，Ctrl+C 没有），而
  `TApp.DispatchInputStep`（`app.pas:470-479`）**先问 IsQuitEvent、真就
  RequestQuit** ⇒ 会话侧的 Ctrl+C 阶梯（有选区复制 / turn 在飞中断）在生产里
  根本收不到这个键。t13q 的门测把按键注入在 session 层，结构上就在这一层
  之下，所以没看见。
  判据 = 阶梯的前两级（与 SessionPreEditKeyOp 同源同形：bare Ctrl+C，修饰键
  必须恰好是 [kmCtrl]，Shift+Ctrl+C 之类不抢）。**两者皆假 ⇒ 不抢占**，沿 core
  原义退出——这一格是逃生阀：全都不接的话用户就再也退不出应用（与 codex 的
  `interrupt_or_quit` 分级同形，t13q 三仓对照已锚）。 }
function SessionCtrlCNotQuit(const AEv: nextpas.core.tui.event.TEvent;
  AHasSel, ATurnActive: Boolean): Boolean;

type
  { t13v：Esc 清选区的两格阶梯（纯决策）。ssePass = 落回 taEscape 阶梯
    （modal > task > 清 composer 全文）；其余 = 本段就地清掉一个选区。 }
  TSessionSelEscOp = (ssePass, sseClearEditor, sseClearScrollback);

{ t13v：Esc 该清哪个选区。**composer 排第一**，判据是「按下去有没有看得见
  的变化」：composer 持焦点，它的选区是用户此刻看得见的高亮；而 scrollback
  选区多半是早先鼠标拖出来的残留（鼠标拖完直接敲键盘就会两者并存），先清它
  会给出一记**看不见任何反馈**的空按——正是 t13n 立这段时明令避免的「暗改」。
  两者都无 ⇒ ssePass，Esc 继续走 taEscape 阶梯（t13o 的清全文等）。
  修饰键不设限：core 的 `code888.tui.input.pas:91` 把 kcEsc 映射成 taEscape 时
  根本不看修饰键，段里若只认裸 Esc，Shift+Esc 就会绕过选区直落「清全文」——
  比现在更危险。grok-build 那边要求 `modifiers.is_empty()`
  （`prompt_widget/mod.rs:1757`）是因为它的 modified-Esc 另有消费者兜底，
  我们这条键路上没有。 }
function SessionSelEscOp(const AEv: TKeyEvent; AHasScrollSel,
  AHasEditorSel: Boolean): TSessionSelEscOp;

{ 编辑直达动作（taTypeChar/taBackspace/taComposerMove 走 core editor，
  不经 dispatch 文本双写；其余 False）。 }
function SessionInputIsEditAction(AAction: TTuiAction): Boolean;
{ 打字刷新动作（编辑三件套需 RefreshCompletion；其余 False）。 }
function SessionInputNeedsCompletionRefresh(AAction: TTuiAction): Boolean;
{ composer 文本 → slash 派生（'/'+filter 判 slash 态；空格后截断；const 零拷）。
  True=slash 态（AFilter 有效，裸 '/' → ''），False=普通态（AFilter=''）。 }
function SessionInputParseSlash(const AText: string;
  out AFilter: string): Boolean;
{ slash 匹配列表纯构造（序 = 命令表序；ASelIdx 越界收敛；空 filter 全匹配）。 }
procedure SessionSlashBuild(const AFilter: string; ASel: Integer;
  out AMatched: TuiCommandMetaArray; out AGroups: TuiSlashGroupArray;
  out ASelIdx: Integer);
{ slash 选中命令名（无选中 → ''；单次构造无复用，调用方缓存复用见会话）。 }
function SessionSlashSelected(const AFilter: string; ASel: Integer): string;
{ slash 匹配命令数（0 = 空态）。 }
function SessionSlashCount(const AFilter: string): Integer;
{ editor → 镜像同步（S19 单源；slash 判定重建；ASlashOn=本次进入 slash 态，
  调用方据此关互斥补全面板；与 SyncComposerFromEditor 旧内联逐字节一致）。 }
procedure SessionInputSyncComposer(AEditor: IInputEditor;
  var AState: TTuiState; out ASlashOn: Boolean);
{ slash 菜单关闭（Esc 可消解；仅复位 SlashMode+Mode，filter/子视图留原值，
  与 ApplyEvent skoClose 旧内联两赋值一致）。 }
procedure SessionInputSlashMenuClose(var AState: TTuiState);
{ slash-tab 待执行名（空 filter 全匹配首项；'' = 无选中不执行；
  与 ApplyEvent slash-Tab 旧内联 LSelName 分支一致）。 }
function SessionInputSlashTabName(const AFilter: string; ASel: Integer;
  out AName: string): Boolean;
{ 确认应答发射（落答复已读 + 空 effect 早退 + efAnswerConfirm 装配；
  与 EmitConfirmAnswer 旧内联逐字节一致；调用方随后 Exit）。
  F-F：AAlways 经载荷 'approve-always' 透出（解析单源见 state 侧）。 }
function SessionInputEmitConfirmAnswer(var AConfirm: TSessionConfirmBox;
  AApproved: Boolean; out AEffects: array of TTuiEffect): Integer;
function SessionInputEmitConfirmAnswerAlways(var AConfirm: TSessionConfirmBox;
  out AEffects: array of TTuiEffect): Integer;
{ 拒绝理由提交（归一化 + 裸拒绝发射；AMaxLen=理由 cap；
  与 SubmitConfirmDeny 旧内联逐字节一致）。 }
function SessionInputSubmitConfirmDeny(var AConfirm: TSessionConfirmBox;
  AMaxLen: Integer; out AEffects: array of TTuiEffect): Integer;

implementation

uses
  code888.protocol.types;

function SessionInputIsEditAction(AAction: TTuiAction): Boolean;
begin
  case AAction of
    taTypeChar, taBackspace, taComposerMove:
      Result := True;
    else
      Result := False;
  end;
end;

function SessionInputNeedsCompletionRefresh(AAction: TTuiAction): Boolean;
begin
  Result := SessionInputIsEditAction(AAction);
end;

function SessionInputParseSlash(const AText: string;
  out AFilter: string): Boolean;
var
  LFilter: string;
  LSpace: Integer;
begin
  AFilter := '';
  if (AText = '') or (AText[1] <> '/') then
    Exit(False);
  LFilter := System.Copy(AText, 2, System.Length(AText) - 1);
  LSpace := Pos(' ', LFilter);
  if LSpace > 0 then
    LFilter := System.Copy(LFilter, 1, LSpace - 1);
  AFilter := LFilter;
  Result := True;
end;

procedure SessionSlashBuild(const AFilter: string; ASel: Integer;
  out AMatched: TuiCommandMetaArray; out AGroups: TuiSlashGroupArray;
  out ASelIdx: Integer);
var
  LCmds: TuiCommandMetaArray;
  LHits: array[0..7] of Integer;
  LI: Integer;
begin
  AMatched := nil;
  AGroups := nil;
  ASelIdx := 0;
  LCmds := TuiSlashCommands;
  for LI := 0 to System.Length(LCmds) - 1 do
    if TuiSlashMatch(AFilter, LCmds[LI].Name, LHits) then
    begin
      System.SetLength(AMatched, System.Length(AMatched) + 1);
      AMatched[System.Length(AMatched) - 1] := LCmds[LI];
      if (System.Length(AGroups) = 0) or
        (AGroups[System.Length(AGroups) - 1] <> LCmds[LI].Group) then
      begin
        System.SetLength(AGroups, System.Length(AGroups) + 1);
        AGroups[System.Length(AGroups) - 1] := LCmds[LI].Group;
      end;
    end;
  ASelIdx := ASel;
  if (ASelIdx >= System.Length(AMatched)) and (System.Length(AMatched) > 0) then
    ASelIdx := System.Length(AMatched) - 1;
end;

function SessionSlashSelected(const AFilter: string; ASel: Integer): string;
var
  LMatched: TuiCommandMetaArray;
  LGroups: TuiSlashGroupArray;
  LSel: Integer;
begin
  Result := '';
  SessionSlashBuild(AFilter, ASel, LMatched, LGroups, LSel);
  if (LSel >= 0) and (LSel < System.Length(LMatched)) then
    Result := LMatched[LSel].Name;
end;

function SessionSlashCount(const AFilter: string): Integer;
var
  LMatched: TuiCommandMetaArray;
  LGroups: TuiSlashGroupArray;
  LSel: Integer;
begin
  SessionSlashBuild(AFilter, 0, LMatched, LGroups, LSel);
  Result := System.Length(LMatched);
end;

procedure SessionInputSyncComposer(AEditor: IInputEditor;
  var AState: TTuiState; out ASlashOn: Boolean);
var
  LText, LFilter: string;
begin
  ASlashOn := False;
  LText := AEditor.Content;
  AState.Composer.Input.Text := LText;
  AState.Composer.Input.Cursor := System.Length(LText);
  if SessionInputParseSlash(LText, LFilter) then
  begin
    AState.Composer.SlashMode := True;
    ASlashOn := True;
    AState.Slash.Filter := LFilter;
    AState.Slash.Sel := 0;
    AState.Mode := tmSlashMenu;
    AState.Subview := svSlash;
  end
  else
  begin
    AState.Composer.SlashMode := False;
    AState.Slash.Filter := '';
    if AState.Mode = tmSlashMenu then
      AState.Mode := tmNormal;
    if AState.Subview = svSlash then
      AState.Subview := svComposer;
  end;
end;

procedure SessionInputSlashMenuClose(var AState: TTuiState);
begin
  AState.Composer.SlashMode := False;
  AState.Mode := tmNormal;
end;

function SessionInputSlashTabName(const AFilter: string; ASel: Integer;
  out AName: string): Boolean;
begin
  AName := SessionSlashSelected(AFilter, ASel);
  Result := AName <> '';
end;

function SessionInputEmitConfirmAnswer(var AConfirm: TSessionConfirmBox;
  AApproved: Boolean; out AEffects: array of TTuiEffect): Integer;
begin
  SessionConfirmBoxAnswer(AConfirm);
  Result := 0;
  if System.Length(AEffects) = 0 then
    Exit;
  AEffects[0].Kind := efAnswerConfirm;
  AEffects[0].Payload := SessionConfirmAnswerPayload(AApproved,
    AConfirm.Feedback);
  Result := 1;
end;

function SessionInputEmitConfirmAnswerAlways(var AConfirm: TSessionConfirmBox;
  out AEffects: array of TTuiEffect): Integer;
begin
  SessionConfirmBoxAnswer(AConfirm);
  Result := 0;
  if System.Length(AEffects) = 0 then
    Exit;
  AEffects[0].Kind := efAnswerConfirm;
  AEffects[0].Payload := SessionConfirmAnswerPayloadAlways;
  Result := 1;
end;

function SessionInputSubmitConfirmDeny(var AConfirm: TSessionConfirmBox;
  AMaxLen: Integer; out AEffects: array of TTuiEffect): Integer;
begin
  SessionConfirmBoxNormalize(AConfirm, AMaxLen);
  Result := SessionInputEmitConfirmAnswer(AConfirm, False, AEffects);
end;

function SessionConfirmKeyOp(const ABox: TSessionConfirmBox;
  const AEv: TKeyEvent; ACapBytes: Integer): TSessionConfirmKeyOp;
begin
  { 非 confirm 域或 Ctrl 穿透 → 落后续共享键路。 }
  if (not ABox.Open) or (kmCtrl in AEv.Modifiers) then
    Exit(ckoPass);
  if ABox.Stage = csReject then
  begin
    case AEv.Code of
      kcChar:
        { 审查批次1 medium：按「现有字节 + 本字符字节 ≤ 帽」判定（旧实现只比
          「追加前长度 < 帽」，199 字节 + 3 字节汉字 = 202 超帽，随后截断劈开
          码点）。UTF8EncodeToStr 给出实际字节数。 }
        if (AEv.Ch >= 32) and
          (System.Length(ABox.Feedback) +
           System.Length(UTF8EncodeToStr(AEv.Ch)) <= ACapBytes) then
          Exit(ckoAppendChar)
        else
          Exit(ckoIgnore);
      kcBackspace:
        if ABox.Feedback <> '' then
          Exit(ckoBackspace)
        else
          Exit(ckoIgnore);
      kcEnter:
        Exit(ckoRejectSubmit);
      kcEsc:
        Exit(ckoRejectBack);
    else
      Exit(ckoIgnore);
    end;
  end;
  if ABox.Stage = csAlways then
  begin
    case AEv.Code of
      kcEnter: Exit(ckoAlwaysSave);
      kcEsc: Exit(ckoAlwaysCancel);
    else
      Exit(ckoIgnore);
    end;
  end;
  { permission 阶段：左右选择、上下滚动、Enter 激活选中、Esc 直接拒绝。 }
  if AEv.Code = kcLeft then
    Exit(ckoSelectPrev);
  if AEv.Code = kcRight then
    Exit(ckoSelectNext);
  if AEv.Code = kcUp then
    Exit(ckoScrollUp);
  if AEv.Code = kcDown then
    Exit(ckoScrollDown);
  if AEv.Code = kcPageUp then
    Exit(ckoPageUp);
  if AEv.Code = kcPageDown then
    Exit(ckoPageDown);
  if AEv.Code = kcTab then
  begin
    if kmShift in AEv.Modifiers then
      Exit(ckoSelectPrev)
    else
      Exit(ckoSelectNext);
  end;
  case AEv.Code of
    kcEnter: Exit(ckoActivate);
    kcEsc: Exit(ckoDeny);
    kcChar:
      if (AEv.Ch = Ord('y')) or (AEv.Ch = Ord('Y')) then
        Exit(ckoApprove)
      else if (AEv.Ch = Ord('h')) or (AEv.Ch = Ord('H')) then
        Exit(ckoSelectPrev)
      else if (AEv.Ch = Ord('l')) or (AEv.Ch = Ord('L')) then
        Exit(ckoSelectNext)
      else if (AEv.Ch = Ord('a')) or (AEv.Ch = Ord('A')) then
        if ABox.Prompt.AllowAlways then
          Exit(ckoEnterAlways)
        else
          Exit(ckoIgnore)
      else if (AEv.Ch = Ord('n')) or (AEv.Ch = Ord('N')) then
        Exit(ckoEnterFeedback)
      else
        Exit(ckoIgnore);
  else
    Exit(ckoIgnore);
  end;
end;

function SessionConfirmKeyOpLegacy(AConfirmOpen, AFeedbackMode: Boolean;
  const AEv: TKeyEvent; const AFeedback: string;
  ACapBytes: Integer): TSessionConfirmKeyOp;
var
  LBox: TSessionConfirmBox;
begin
  LBox := Default(TSessionConfirmBox);
  LBox.Open := AConfirmOpen;
  LBox.FeedbackMode := AFeedbackMode;
  LBox.Feedback := AFeedback;
  LBox.Prompt.AllowAlways := True;
  if AFeedbackMode then
    LBox.Stage := csReject
  else
    LBox.Stage := csPermission;
  Result := SessionConfirmKeyOp(LBox, AEv, ACapBytes);
end;

function SessionReviewKeyOf(AReviewOpen: Boolean;
  const AEv: TKeyEvent): TReviewKey;
begin
  if not AReviewOpen then
    Exit(rkNone);
  case AEv.Code of
    kcUp:
      Exit(rkUp);
    kcDown:
      Exit(rkDown);
    kcTab:
      Exit(rkToggle);
    kcEsc:
      Exit(rkAbort);
    kcChar:
      if (AEv.Ch = Ord('j')) or (AEv.Ch = Ord('J')) then
        Exit(rkDown)
      else if (AEv.Ch = Ord('k')) or (AEv.Ch = Ord('K')) then
        Exit(rkUp)
      else if AEv.Ch = 32 then
        Exit(rkToggle)
      else if (AEv.Ch = Ord('y')) or (AEv.Ch = Ord('Y')) then
        Exit(rkAccept)
      else if (AEv.Ch = Ord('s')) or (AEv.Ch = Ord('S')) then
        Exit(rkSessionAccept)
      else if (AEv.Ch = Ord('n')) or (AEv.Ch = Ord('N')) then
        Exit(rkReject)
      else
        Exit(rkNone);
  else
    Exit(rkNone);
  end;
end;

function SessionModalKeyOp(const AModal: TTuiModalState;
  const AEv: TKeyEvent; ASearchHitN, ADiffCandN,
  ADiffItemN: Integer; AForkCandN: Integer = 0; AXCandN: Integer = 0;
  AXItemN: Integer = 0; ABpCandN: Integer = 0): TSessionModalKeyOp;
begin
  { 非模态域 → 落后续共享键路。 }
  if AModal.Root = '' then
    Exit(mkoPass);
  { S43 搜索子模态独占。 }
  if AModal.SearchOpen then
  begin
    case AEv.Code of
      kcChar:
        if AEv.Ch >= 32 then
          Exit(mkoSearchAppend)
        else
          Exit(mkoIgnore);
      kcBackspace:
        if AModal.Search <> '' then
          Exit(mkoSearchBackspace)
        else
          Exit(mkoIgnore);
      kcUp:
        if AModal.SearchSel > 0 then
          Exit(mkoSearchUp)
        else
          Exit(mkoIgnore);
      kcDown:
        if AModal.SearchSel < ASearchHitN - 1 then
          Exit(mkoSearchDown)
        else
          Exit(mkoIgnore);
      kcEnter:
        Exit(mkoSearchJump);
      kcEsc:
        Exit(mkoSearchClose);
    else
      Exit(mkoIgnore);
    end;
  end;
  { S44 对比子模态两阶段独占。 }
  if AModal.DiffOpen then
  begin
    if AModal.DiffResult then
    begin
      case AEv.Code of
        kcUp:
          if AModal.DiffResSel > 0 then
            Exit(mkoDiffResUp)
          else
            Exit(mkoIgnore);
        kcDown:
          if AModal.DiffResSel < ADiffItemN - 1 then
            Exit(mkoDiffResDown)
          else
            Exit(mkoIgnore);
        kcEnter:
          Exit(mkoDiffJump);
        kcEsc:
          Exit(mkoDiffBackToPicker);
      else
        Exit(mkoIgnore);
      end;
    end;
    case AEv.Code of
      kcUp:
        if AModal.DiffSel > 0 then
          Exit(mkoDiffUp)
        else
          Exit(mkoIgnore);
      kcDown:
        if AModal.DiffSel < ADiffCandN - 1 then
          Exit(mkoDiffDown)
        else
          Exit(mkoIgnore);
      kcEnter:
        Exit(mkoDiffBuild);
      kcEsc:
        Exit(mkoDiffClose);
    else
      Exit(mkoIgnore);
    end;
  end;
  { FH-D2-① fork picker 独占（S44 同形；空候选 Enter 照发 Run，由执行侧静默 no-op）。 }
  if AModal.ForkOpen then
  begin
    case AEv.Code of
      kcUp:
        if AModal.ForkSel > 0 then
          Exit(mkoForkUp)
        else
          Exit(mkoIgnore);
      kcDown:
        if AModal.ForkSel < AForkCandN - 1 then
          Exit(mkoForkDown)
        else
          Exit(mkoIgnore);
      kcEnter:
        Exit(mkoForkRun);
      kcEsc:
        Exit(mkoForkClose);
    else
      Exit(mkoIgnore);
    end;
  end;
  { P3-bptui 断点调用选择器独占（fork 同形；空候选 Enter 照发 Run，
    由执行侧静默 no-op；互斥序：fork 段在前，Bp 独立 open 位；
    P2-50：Space 设禁用点（codex space-toggle 形；裸空格无修饰，
    修饰键穿透落后续键路）。 }
  if AModal.BpOpen then
  begin
    case AEv.Code of
      kcUp:
        if AModal.BpSel > 0 then
          Exit(mkoBpUp)
        else
          Exit(mkoIgnore);
      kcDown:
        if AModal.BpSel < ABpCandN - 1 then
          Exit(mkoBpDown)
        else
          Exit(mkoIgnore);
      kcEnter:
        Exit(mkoBpRun);
      kcEsc:
        Exit(mkoBpClose);
      kcChar:
        if (AEv.Ch = 32) and (AEv.Modifiers = []) then
          Exit(mkoBpRunDisabled)
        else
          Exit(mkoIgnore);
    else
      Exit(mkoIgnore);
    end;
  end;
  { FH-D2-① 跨会话 picker→result 两阶段独占（S44 同形）。 }
  if AModal.XOpen then
  begin
    if AModal.XResult then
    begin
      case AEv.Code of
        kcUp:
          if AModal.XResSel > 0 then
            Exit(mkoXResUp)
          else
            Exit(mkoIgnore);
        kcDown:
          if AModal.XResSel < AXItemN - 1 then
            Exit(mkoXResDown)
          else
            Exit(mkoIgnore);
        kcEnter:
          Exit(mkoXJump);
        kcEsc:
          Exit(mkoXBackToPicker);
      else
        Exit(mkoIgnore);
      end;
    end;
    case AEv.Code of
      kcUp:
        if AModal.XSel > 0 then
          Exit(mkoXUp)
        else
          Exit(mkoIgnore);
      kcDown:
        if AModal.XSel < AXCandN - 1 then
          Exit(mkoXDown)
        else
          Exit(mkoIgnore);
      kcEnter:
        Exit(mkoXBuild);
      kcEsc:
        Exit(mkoXClose);
    else
      Exit(mkoIgnore);
    end;
  end;
  { 动作栏四键。PageUp/PageDown 是**内容**翻页（R-B66），不碰动作选中。 }
  case AEv.Code of
    kcUp:
      Exit(mkoActPrev);
    kcDown:
      Exit(mkoActNext);
    kcPageUp:
      Exit(mkoScrollUp);
    kcPageDown:
      Exit(mkoScrollDown);
    kcEnter:
      Exit(mkoActRun);
    kcEsc:
      Exit(mkoActClose);
  else
    Exit(mkoIgnore);
  end;
end;

function SessionRenameKeyOp(ARenameMode: Boolean;
  const AEv: TKeyEvent): TSessionRenameKeyOp;
begin
  if not ARenameMode then
    Exit(rkoPass);
  case AEv.Code of
    kcEsc:
      Exit(rkoCancel);
    kcEnter:
      Exit(rkoSubmit);
    kcChar:
      if not (kmCtrl in AEv.Modifiers) then
        Exit(rkoEdit)
      else
        Exit(rkoIgnore);
    kcBackspace, kcHome, kcEnd, kcDelete, kcLeft, kcRight:
      Exit(rkoEdit);
  else
    Exit(rkoIgnore);
  end;
end;

function SessionMoveKeyOp(AMoveMode: Boolean;
  const AEv: TKeyEvent): TSessionMoveKeyOp;
begin
  if not AMoveMode then
    Exit(mvoPass);
  case AEv.Code of
    kcEsc:
      Exit(mvoCancel);
    kcEnter:
      Exit(mvoSubmit);
    kcChar:
      if (kmCtrl in AEv.Modifiers) and (AEv.Ch = Ord('t')) then
        Exit(mvoToggleChanges)
      else if not (kmCtrl in AEv.Modifiers) then
        Exit(mvoEdit)
      else
        Exit(mvoIgnore);
    kcBackspace, kcHome, kcEnd, kcDelete, kcLeft, kcRight:
      Exit(mvoEdit);
  else
    Exit(mvoIgnore);
  end;
end;

function SessionPickerKeyOp(APickerOpen: Boolean; const AEv: TKeyEvent;
  ASel, AFilteredN: Integer; const AFilter: string;
  AReadOnly: Boolean; AEscClearsFilter: Boolean): TSessionPickerKeyOp;
begin
  if not APickerOpen then
    Exit(pkoPass);
  case AEv.Code of
    kcUp:
      Exit(pkoUp);
    kcDown:
      Exit(pkoDown);
    kcHome:
      Exit(pkoHome);
    kcEnd:
      Exit(pkoEnd);
    kcEnter:
      if (ASel >= 0) and (ASel < AFilteredN) then
        Exit(pkoEnter)
      else
        Exit(pkoEnterInvalid);
    kcEsc:
      if AEscClearsFilter and (AFilter <> '') then
        Exit(pkoFilterClear)
      else
        Exit(pkoClose);
    kcBackspace:
      Exit(pkoFilterBackspace);
    kcChar:
      if kmCtrl in AEv.Modifiers then
      begin
        { K62：Ctrl+D 两段式删除；K84：Ctrl+R 重命名；K93：Ctrl+O 迁移；
          其余 Ctrl 组合忽略（不进过滤串）。P2-166：只读名册一律忽略，
          不夺键也不产生跨会话写。 }
        if AReadOnly then
          Exit(pkoIgnore)
        else if AEv.Ch = Ord('d') then
          Exit(pkoDelete)
        else if AEv.Ch = Ord('r') then
          Exit(pkoRename)
        else if AEv.Ch = Ord('o') then
          Exit(pkoMove)
        else
          Exit(pkoIgnore);
      end
      else if AEv.Ch >= 32 then
        Exit(pkoFilterAppend)
      else
        Exit(pkoIgnore);
  else
    Exit(pkoIgnore);
  end;
end;

function SessionSlashKeyOp(ASlashMenu: Boolean; const AEv: TKeyEvent;
  const AFilter, ASelName: string): TSessionSlashKeyOp;
begin
  if not ASlashMenu then
    Exit(skoPass);
  case AEv.Code of
    kcUp:
      Exit(skoPrev);
    kcDown:
      Exit(skoNext);
    kcEsc:
      Exit(skoClose);
    kcEnter:
      if (AFilter = '') and (ASelName <> '') then
        Exit(skoRun)
      else
        Exit(skoEnterNoop);
  else
    Exit(skoFallthrough);
  end;
end;

function SessionCompleteKeyOp(ACompletionOpen: Boolean;
  const AEv: TKeyEvent): TSessionCompleteKeyOp;
begin
  if not ACompletionOpen then
    Exit(cpoPass);
  case AEv.Code of
    kcUp:
      Exit(cpoPrev);
    kcDown:
      Exit(cpoNext);
    kcTab:
      Exit(cpoApply);
    kcEsc:
      Exit(cpoClose);
  else
    Exit(cpoFallthrough);
  end;
end;

function SessionTodoKeyOp(ASubviewTodo, AComposerEmpty: Boolean;
  ANoModifiers: Boolean; const AEv: TKeyEvent): TSessionTodoKeyOp;
begin
  if not (ASubviewTodo and AComposerEmpty and ANoModifiers) then
    Exit(tdoPass);
  case AEv.Code of
    kcUp:
      Exit(tdoUp);
    kcDown:
      Exit(tdoDown);
    kcHome:
      Exit(tdoHome);
    kcEnd:
      Exit(tdoEnd);
  else
    Exit(tdoPass);
  end;
end;

function SessionPreEditKeyOp(const AEv: TKeyEvent;
  AComposerEmpty, AHasSel, ATurnActive: Boolean): TSessionPreEditKeyOp;
begin
  { S39：Alt+↑/↓ 根级树导航（面板开时 ↑↓ 留面板，故本分支在面板之后）。 }
  if (AEv.Code in [kcUp, kcDown]) and (kmAlt in AEv.Modifiers) then
  begin
    if AEv.Code = kcUp then
      Exit(peoNavPrev)
    else
      Exit(peoNavNext);
  end;
  { D3：Alt+Home/End → 首/末请求。 }
  if (AEv.Code in [kcHome, kcEnd]) and (kmAlt in AEv.Modifiers) then
  begin
    if AEv.Code = kcHome then
      Exit(peoJumpFirst)
    else
      Exit(peoJumpLast);
  end;
  { R-B65：Alt+Enter → 开视口首行所在根的对话模态（键盘到达详情的唯一入口）。
    与上面两条同属 Alt 族：Alt+↑/↓ 换根、Alt+Home/End 首末跳、Alt+Enter
    深入当前根。放在这里是为了让 Alt 组合在「composer 空 → ↑↓ 滚动」之前
    吃完——键盘用户先选根、再深入，语义链完整。 }
  if (AEv.Code = kcEnter) and (kmAlt in AEv.Modifiers) then
    Exit(peoOpenRoot);
  { S38：composer 空时 ↑↓ 让位消息滚动（有内容多行编辑光标优先）。 }
  if (AEv.Code in [kcUp, kcDown]) and AComposerEmpty then
  begin
    if AEv.Code = kcUp then
      Exit(peoScrollUp)
    else
      Exit(peoScrollDown);
  end;
  { S38+3：Ctrl+Home/Ctrl+End → 全局滚顶/滚底。 }
  if (AEv.Code in [kcHome, kcEnd]) and (kmCtrl in AEv.Modifiers) then
  begin
    if AEv.Code = kcHome then
      Exit(peoScrollTop)
    else
      Exit(peoScrollBottom);
  end;
  { t13q：Ctrl+C / Ctrl+X。**三级阶梯**，逐级更不可逆的排在后面：

      ① 有选区  → 复制（选区是最近、最局部、后果最小的对象，与 t13n 的
         Esc 选区段同一条原则；锚 opencode `util/selection.ts:53-60`
         的「有选区就复制并 stopPropagation」）
      ② 无选区 + turn 在飞 → 中断（`LAYOUT §6` 承诺过、此前**完全没有**
         实现的那条；锚 codex `should_interrupt_running_task` + grok
         三态阶梯）
      ③ 无选区 + 无 turn → peoPass，穿到编辑器做空操作（**不抢按键定义**：
         三仓都没有把 Ctrl+C 单纯绑成复制，我们也不改键位表的语义）

    修饰键必须**恰好**是 Ctrl：Shift+Ctrl+C 之类不截，免得吃掉用户的其他
    组合（core 的 HandleKey 只看 kmCtrl in Modifiers，但那是编辑器内部的
    既有语义，本段要与它区分开）。 }
  if (AEv.Code = kcChar) and (kmCtrl in AEv.Modifiers) and
     (AEv.Modifiers = [kmCtrl]) and
     ((AEv.Ch = Ord('c')) or (AEv.Ch = Ord('C'))) then
  begin
    if AHasSel then
      Exit(peoCopySelection);
    if ATurnActive then
      Exit(peoInterrupt);
  end;
  { t13q：Ctrl+X —— 有选区才剪切，其余落编辑器（core CutSelection 自带
    无选区空操作）。 }
  if AHasSel and (AEv.Code = kcChar) and (kmCtrl in AEv.Modifiers) and
     (AEv.Modifiers = [kmCtrl]) then
    case AEv.Ch of
      Ord('x'), Ord('X'):
        Exit(peoCutSelection);
    end;
  { t13q：Ctrl+V 系统剪贴板直粘——先文本、文本不可用时落图片链（无论有
    没有都吞键，保持刀 58 的旧语义：键位归本仓，不透给终端）。 }
  if (AEv.Code = kcChar) and (kmCtrl in AEv.Modifiers) and
     (AEv.Ch = Ord('v')) then
    Exit(peoPasteSystem);
  Result := peoPass;
end;

function SessionCtrlCNotQuit(const AEv: nextpas.core.tui.event.TEvent; AHasSel,
  ATurnActive: Boolean): Boolean;
begin
  if AEv.Kind <> evKey then
    Exit(False);
  { 修饰键必须恰好是 Ctrl——与上面阶梯第 ① 级逐字同一条判据；两处若漂移就会
    出现「阶梯不接、路由却抢下来吞掉」的键（事件被让开却没人处理）。 }
  Result := (AEv.Key.Code = kcChar) and (kmCtrl in AEv.Key.Modifiers) and
    (AEv.Key.Modifiers = [kmCtrl]) and
    ((AEv.Key.Ch = Ord('c')) or (AEv.Key.Ch = Ord('C'))) and
    (AHasSel or ATurnActive);
end;

function SessionSelEscOp(const AEv: TKeyEvent; AHasScrollSel,
  AHasEditorSel: Boolean): TSessionSelEscOp;
begin
  if AEv.Code <> kcEsc then
    Exit(ssePass);
  if AHasEditorSel then
    Exit(sseClearEditor);
  if AHasScrollSel then
    Exit(sseClearScrollback);
  Result := ssePass;
end;

function SessionTreeKeyOp(ATreeActive: Boolean; const AEv: TKeyEvent;
  AN: Integer): TSessionTreeKeyOp;
begin
  if not ATreeActive then
    Exit(troPass);
  case AEv.Code of
    kcUp: Exit(troUp);
    kcDown: Exit(troDown);
    kcHome: Exit(troHome);
    kcEnd: Exit(troEnd);
    kcLeft: Exit(troCollapse);
    kcRight: Exit(troExpand);
    kcEnter:
      if AN > 0 then
        Exit(troEnter)
      else
        Exit(troIgnore);
  end;
  { 其余键不吞：打字/快捷键照常落后续键路（树只夺导航键）。 }
  Result := troPass;
end;

{ 左树鼠标决策（纯决策：命中面已由调用方按上一帧 Tree rect + TreeHitTest
  算好；本函数只回答「这个事件在树上该做什么」）。顺序：滚轮（不看按钮，
  终端把滚轮报成 mkScrollUp/Down + mbLeft）→ 移动（仅变化才回报）→
  左键按下按命中面分派；拖拽/抬起由调用方按自身拖拽态处理（grok 同分工：
  拖拽标志在 pane 侧，决策面不持状态）。 }
function SessionTreeMouseOp(ATreeActive: Boolean; AKind: TMouseEventKind;
  AButton: TMouseButton; const AHit, APrevHit: TTreeHit;
  AHitIsCurrent: Boolean): TSessionTreeMouseOp;
begin
  Result := ttmNone;
  if not ATreeActive then
    Exit;
  case AKind of
    mkScrollUp: Exit(ttmScrollUp);
    mkScrollDown: Exit(ttmScrollDown);
    mkMoved:
      begin
        if not TreeHitEq(AHit, APrevHit) then
          Result := ttmHover;
        Exit;
      end;
    mkDown:
      begin
        if AButton <> mbLeft then
          Exit;
        case AHit.Kind of
          thkNew: Result := ttmNewSession;
          thkSearch: Result := ttmSearchFocus;
          thkProject: Result := ttmToggleProject;
          thkSession:
            { 点当前会话 = 空转（零窄口调用，与键路 Enter 同一 no-op 规则） }
            if not AHitIsCurrent then
              Result := ttmResume;
          thkScrollTrack: Result := ttmTrackDown;
        else
          Result := ttmNone;
        end;
        Exit;
      end;
  else
    { mkDrag / mkUp：拖拽与释放由调用方拖拽态处理（grok 同分工） }
    Exit;
  end;
end;

{ 左树搜索域键路决策（ApplyEvent 搜索段单源；facet 纯决策零副作用）。
  AVisible = 树在场（不在场则搜索域不存在）；AFilter = 当前过滤串（退格
  空串守卫）。**聚焦前**：除 Ctrl+F 激活外全部落后续共享键路（↑↓ 归树
  导航、Enter 归树恢复、其余归 composer，树无焦点态——见
  SESSION-TREE.md §6 焦点取舍）。**聚焦后**：可打印字符追加（不带修饰，
  锚 codex resume_picker 的 `Char(c)` + Backspace 弹栈）、退格删末字符、
  Esc 清空并退出（一键回全量树）、Enter 提交（退出聚焦 + 走树 Enter 恢复
  选中会话，锚 opencode dialog-select 的 Enter 跳转）、↑↓ 移动**树光标**
  （过滤后即时导航；搜索不另立选择器，一个光标）、其余键独占吞掉
  （打字时不误触全局快捷键，锚 codex 搜索输入独占）。 }
function SessionTreeSearchKeyOp(ASearchActive, AVisible: Boolean;
  const AFilter: string; const AEv: TKeyEvent): TSessionTreeSearchOp;
begin
  if not AVisible then
    Exit(tsoPass);
  if not ASearchActive then
  begin
    { 聚焦入口：Ctrl+F（点按搜索框走鼠标域 ttmSearchFocus）。树无 Tab
      焦点循环，Ctrl+F 是键盘用户唯一的进入方式，故占一个全局键。 }
    if (AEv.Code = kcChar) and (kmCtrl in AEv.Modifiers) and
      (AEv.Ch = Ord('f')) then
      Exit(tsoFocus);
    Exit(tsoPass);
  end;
  case AEv.Code of
    kcChar:
      if (AEv.Ch >= 32) and (AEv.Modifiers = []) then
        Exit(tsoAppend)
      else
        Result := tsoIgnore;  { Ctrl/Alt+字符 = 快捷键语义，聚焦时不误触 }
    kcBackspace:
      if AFilter <> '' then
        Exit(tsoBackspace)
      else
        Result := tsoIgnore;  { 串空退格无事可做，吞键零副作用 }
    kcUp: Result := tsoUp;
    kcDown: Result := tsoDown;
    kcEnter: Result := tsoCommit;
    kcEsc: Result := tsoClear;
  else
    Result := tsoIgnore;
  end;
end;

function SessionInputEmitTreeResume(const AId: string;
  out AEffects: array of TTuiEffect): Integer;
begin
  Result := 0;
  if AId = '' then
    Exit;
  if System.Length(AEffects) < 1 then
    Exit;
  AEffects[0].Kind := efResumeSession;
  AEffects[0].Payload := AId;
  Result := 1;
end;

function SessionInputEmitTreeNew(out AEffects: array of TTuiEffect): Integer;
begin
  Result := 0;
  if System.Length(AEffects) < 1 then
    Exit;
  AEffects[0].Kind := efNewSession;
  AEffects[0].Payload := '';
  Result := 1;
end;

end.
