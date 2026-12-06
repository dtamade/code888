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
  code888.protocol.types,
  code888.tui.theme,
  code888.tui.scrollback.model,
  code888.tui.scrollback.types,
  code888.tui.selection,
  code888.tui.slash,
  { T4.5：命令面板/帮助纯层（活动集/过滤/跟随/帮助行）+ 绘制叶。 }
  code888.tui.session.commands,
  code888.tui.session.confirm.prompt,
  code888.tui.session.confirm.types,
  code888.tui.session.view.commands,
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
  { FM 纯面直引（变更聚合/区间/帮助/命中判据；feature 域内单源）。 }
  code888.tui.filepane,
  { S45c 左栏会话树整块（数据/键鼠/视口/整列渲染）已下沉本单元，
    本类只留一行转发；`code888.tui.sessiontree(.view)` 纯面由它消费。 }
  code888.tui.session.tree,
  { FM-A 右栏文件窗整块（页签/展开/过滤/光标/指纹/世代六件自持态 +
    键鼠视口渲染；`code888.tui.filepane` 纯面由它消费）。 }
  code888.tui.session.filepane,
  { E2-T1 右栏编辑页整块（buffer/脏态机/升级面三件套 + 页顶跟随/键路/
    行渲染；`code888.tui.render.TuiEditorLineTokens` 升级消费单源由它消费）。 }
  code888.tui.session.editor,
  code888.tui.editor.lsp,             { T6.3 L2b：IEditorLspPort / 能力集 }
  code888.tui.editor.lsp.requests,    { T6.3 L2b：TEditorLspResult 转发 }
  { E2-T1 编辑态机类型直引（`TEditorFile` 出现在本类公开签名 EditorFile/
    EditorActive 上；类型单源不重导出，避免第二份别名）。 }
  code888.tui.editor,
  { E4 编辑器可定制层解析终值（launch 经 ApplyEditorOptions 注入）。 }
  code888.tui.editor.options,
  { S45d `/resume` 抽屉整块（条目镜像/过滤/删除/重命名/迁移/预览/整列
    渲染）已下沉本单元；`code888.tui.session.picker` 纯面由它消费。 }
  code888.tui.session.pickerctl,
  { S45e 指针交互整块（选区/连击点选/滚动条/hover/链接 span 五件瞬态态 +
    主列鼠标管线与 hover 高亮编排）已下沉本单元。 }
  code888.tui.session.pointerctl,
  { S45f 节点操作模态整块（S22 动作栏编排 + S43 子树搜索 + S44 对话对比 +
    模态载荷 + 单击根块入口 + 两件模态派生缓存）已下沉本单元。 }
  code888.tui.session.nodemodal,
  { S45g 复核 overlay / 状态条与 /status / 自动补全三块整块下沉。 }
  code888.tui.session.review,
  { M-memo 备忘录 overlay 整块下沉（TMemoCtl；组合不决策，判据调 memo 纯面）。 }
  code888.tui.session.memoctl,
  code888.tui.session.statusbar,
  code888.tui.session.completion,
  { S45h 折叠编排 / 剪贴板编排 / 输入域回写 / S20 子视图渲染四块整块下沉。 }
  code888.tui.session.fold,
  code888.tui.session.clipop,
  code888.tui.session.paste,
  code888.tui.session.escarm,
  code888.tui.session.subviews,
  { S45l 导航环整块（帧内更新 / 刻度格绘制 / 根位跳转）下沉本单元。 }
  code888.tui.session.navring,
  { S45l 帧段绘制面（视口 / 右栏面板栈 / 提示行 / 工作台容器 / 输入区 /
    确认盒六段）下沉本单元；**帧装配决策**（段顺序、浮层谁盖谁、六个
    `Frame*Cb`）仍留在本类——装配留根、段绘制下沉。 }
  code888.tui.session.frame,
  { S45o 流式尾整块（增量快/全路径判定 + 守卫记账）下沉本单元。 }
  code888.tui.session.stream,
  { S45i 键路分域编排整块下沉（ApplyEvent 的优先级路由 + 十段域体）。 }
  code888.tui.session.keyroute,
  code888.tui.session.state,
  code888.tui.session.clipboard,
  code888.tui.cliptext,             { T4.3：系统剪贴板读链单源 }
  code888.tui.session.composer,
  code888.tui.session.export,
  code888.tui.session.picker,
  code888.version,
  code888.tui.session.view.anim,
  code888.tui.session.view.coord,
  code888.tui.session.view.fold,
  code888.tui.session.view.frame,
  { P2-165：主题选择器绘制段（view.modal 同单元，picker 外壳同形）。 }
  code888.tui.session.view.modal,
  { S45m：`view.confirm` 与 `view.panel` 两条已随帧段绘制面下沉
    `code888.tui.session.frame` 而在本类零引用（`tools/dead_uses.py`
    实测 0/7 与 0/17 命中），故摘除——留着的 `uses` 死条目会让下一次
    「这单元到底依赖谁」只能靠人肉读。 }
  code888.tui.session.view.seam,
  code888.tui.editor.diagnostics,  { T7.3：severity 名单源 }
  code888.tui.editor.gitmark,      { T7.4 L1：git gutter 标记转发 }
  code888.tui.editor.problems;     { T7.3：TEditorProblems 读口 }

{ 会话窄口别名（TSession* 经 view facet 转出口；与叶单元直引同 underlying
  类型，兼容；瘦身未走藏 uses 路线，字段改名保留减少 churn）。 }
type
  TSessionModel = code888.tui.scrollback.model.TScrollbackModel;
  TSessionRenderer = code888.tui.render.TScrollbackRenderer;
  TSessionTheme = code888.tui.theme.TTuiTheme;
  TSessionSelection = code888.tui.selection.TTextSelection;
  TSessionScrollHit = code888.tui.scroll.TuiScrollHit;
  TSessionScrollCtrl = code888.tui.scroll.TuiScrollCtrl;
  TSessionScrollRegion = code888.tui.scroll.TuiScrollRegion;
  TSessionScrollState = code888.tui.scroll.TuiScrollState;
  TSessionLayout = code888.tui.layout.TTuiLayout;
  TSessionResponseTree = code888.tui.tree.TResponseTree;
  { S45f：响应树是 SetSnapshot 每帧整体重投影的 record，子单元必须按指针借 }
  PTSessionResponseTree = ^TSessionResponseTree;
  { S45g：status runner 实例仍由本类持有（public 属性直读那个字段），
    状态条控制器只借它的字段地址，不另持一份。 }
  PTSessionStatusRunner = ^TSessionStatusRunner;
  TSessionNavTicks = code888.tui.tree.TNavTickArray;
  TSessionReqState = code888.tui.scrollback.types.TReqSpanState;
  TSessionDiffItem = code888.tui.tree.TuiDiffItem;
  TSessionDiffStats = code888.tui.tree.TuiDiffStats;
  TSessionRootIds = code888.tui.tree.TuiRootIdArray;
  { t13s：core 事件名别名。**同名不同源**——`code888.protocol.types` 也定义了
    一个 `TEvent`（协议消息那条线），而本单元 uses 里带 protocol：于是实现段
    写 `TEvent` 解析到 protocol 那份、接口段解析到 core 那份，两份类型同名不同，
    编译器只报一句「函数头与类里任何方法都不匹配」（不报重名，排查成本很高）。
    本文件凡带事件参数的窄口一律用这个别名，别写裸 `TEvent`。 }
  TTuiCoreEvent = nextpas.core.tui.event.TEvent;
  TSessionKeybinds = code888.tui.keybinds.TKeybindMap;
  TSessionSlashGroup = code888.tui.slash.TuiSlashGroup;
  TSessionSlashGroupArray = code888.tui.slash.TuiSlashGroupArray;
  TSessionCommandMeta = code888.tui.slash.TuiCommandMeta;
  TSessionCommandMetaArray = code888.tui.slash.TuiCommandMetaArray;
  TSessionRenderMermaid = code888.tui.scrollback.types.TRenderMermaid;
  TSessionFoldOptions = code888.tui.scrollback.types.TScrollbackFoldOptions;
  TSessionBlock = code888.tui.scrollback.types.TScrollbackBlock;
  TSessionCompletionArray = code888.tui.complete.TCompletionEntryArray;
  TSessionCompleteDirArray = code888.tui.complete.TDirEntryArray;
  TSessionCompleteEntryArray = code888.tui.complete.TSessionEntryArray;
  TSessionStatusRunner = code888.tui.statusproc.TStatusCmdRunner;
  TSessionMessage = code888.protocol.types.TMessage;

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

  { 刀 62 / K84 / K93：picker 三个桥回调类型随 S45d 搬进
    `code888.tui.session.pickerctl`（抽屉持有者），此处保留别名供
    OnPicker* 属性与外部调用点照旧使用。 }
  TDeleteSessionFn = code888.tui.session.pickerctl.TDeleteSessionFn;
  TPickerRenameFn = code888.tui.session.pickerctl.TPickerRenameFn;
  TPickerMoveFn = code888.tui.session.pickerctl.TPickerMoveFn;

  { t15：复核恢复钩子——''=成功，非空=行内诊断（桥侧落盘实现；
    loop 注入，nil=fail-closed 无恢复能力，与 OnPickerDelete 同风格） }
  TReviewRestoreFn = function(const APatch: string): string of object;

{ 纯函数单源索引（实现皆在 facet，切面即真源；本单元零转发）：
  快照派生 Side/Subagents/Todo/Plan → session.derive；
  复制 Eligible/HintText/BuildClipboard → session.clipboard；
  拒因解析 ConfirmFeedbackOf → session.state(SessionConfirmFeedbackOf)；
  倒计时衰减 RetryDecayS → session.state(SessionRetryDecayS)；
  待办行语义 → session.view(SessionViewTodo*)。 }

type
  { 刀 44：hover 目标枚举单源见 session.view（THoverTarget；
    此处别名沿用，调用点零改）。 }
  THoverTarget = code888.tui.session.view.seam.THoverTarget;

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
    { S45e 指针交互整块已下沉 `code888.tui.session.pointerctl`
      （TPointerCtl：选区 FSelection / 连击点选 FClick / 滚动条交互
      FScroll / hover 命中 FHover / 上一帧链接 span FLinkSpans 五件瞬态
      交互态 + 视口坐标映射/连击点选/拖选/滚动条命中与拖拽/nav tick/
      hover 命中与三处高亮编排/链接注入与扫描）。四件只读出口供视口渲染
      与状态条动画门消费；主列鼠标入口经 TreeOverlays 窄口下传浮层语境。 }
    FPointerCtl: TPointerCtl;
    FScrollCtrl: TSessionScrollCtrl;       { S21 统一滚动控制器（数学全委托 core） }
    FTree: TSessionResponseTree;            { S22 消息响应树缓存（SetSnapshot 重建） }
    { P3-bptui：快照消息留存（断点调用选择器候选派生源；引用换出，
      与 FTree 同代；Bp picker 经 derive 纯面扫描，不持 tree 输入）。 }
    FMsgs: array of TSessionMessage;
    { S46 跟随锚点装配单源见 session.state（TSessionFollowAnchor
      值语义；边框滞留/收敛余量/世代三件同生共灭；ViewRow0 消费）。 }
    FFollow: TSessionFollowAnchor;
    { D3 导航环装配单源见 session.state（TSessionNavRing 值语义；
      可见/跃迁/环区/tick 表/当前/hover/终态缓存七件同生共灭；
      UpdateNavRing 每帧填充，span 循环同读）。 }
    FNav: TSessionNavRing;
    { S45d `/resume` 抽屉整块已下沉 `code888.tui.session.pickerctl`
      （TPickerCtl：条目镜像/过滤映射/小写列/滚动顶/now/删除武装/预览缓存
      十件 + rename/move 两个子模态的六件 + 三个桥回调钩子）。开合、过滤串
      与选中仍在 reducer（FState.Recent）；本类只留窄口转发 + public 形状。 }
    FPickerCtl: TPickerCtl;
    { S45f 节点操作模态整块已下沉 `code888.tui.session.nodemodal`
      （TNodeModalCtl：S43 搜索命中 / S44 对比候选+记录+统计四件同生共灭的
      模态缓存 + 上一帧 mermaid/节点命中 latch 两件派生缓存，加上 S22 动作栏
      编排、S43 子树搜索、S44 对话对比、模态载荷、单击根块入口、动作消息
      派发与覆盖层渲染全在本类之外同生共灭）。模态域本体仍在 reducer
      （FState.Modal），本类只留 public 形状与转发。 }
    FNodeModalCtl: TNodeModalCtl;
    { S45h 消息树折叠编排整块已下沉 `code888.tui.session.fold`（TFoldCtl：
      视口首行块折叠切换 / 子树末块 / 首行根 Id / 根折叠切换 / 持久化
      Id 表投影与恢复 + 三处「切完作废滞留手」收口；折叠集合真源仍在
      reducer，本单元零自持态，只借响应树与跟随锚点的字段地址）。 }
    FFoldCtl: TFoldCtl;
    { S45l 导航环整块已下沉 `code888.tui.session.navring`（TNavRingCtl：
      turn 导航刻度的帧内更新 / 刻度格绘制 / 根位跳转三个方法共 80 行，
      三个全是 private、零仓外调用者）。环状态、响应树、reducer 状态
      都按**字段地址**借（每帧被回写的 record，按值拷会静默停在初值）；
      两条跨关注点窄口（首行块下标 / 裸 reducer 派发）经 `TNavRingParams`
      一个记录注入，与 grok-build `AppRenderParams` 同一形状。零自持态。 }
    FNavRingCtl: TNavRingCtl;
    { S45l 帧段绘制面整块已下沉 `code888.tui.session.frame`（TFrameCtl：
      主列视口 / 右栏四面板栈 / 提示行 / 工作台容器 / 输入区 / B3a 确认盒，
      共 147 行；五个 private、搬走不留转发，`RenderConfirmBox` 留一行转发）。
      借用面 `TFrameParams` 按 grok-build `AppRenderParams` 归一个记录：
      每帧被回写的三件状态与三个 var 出参按**地址**借，只读事实按值带。
      零自持态、零跨域回调——本类不把任何控制器交给它，只给只读视图。 }
    FFrameCtl: TFrameCtl;
    { S45o 流式尾整块已下沉 `code888.tui.session.stream`（TStreamCtl：
      增量投影的快/全路径判定 27 行 + 守卫记账 4 行；另删掉两条零调用者的
      t16 旧别名 `GuardStable` / `T16HistoryStable`——它们的注记本来就写着
      「一版过渡，下一 Phase 移除」）。零自持态：流式状态按**地址**借
      （每帧被回写，按值拷会静默停在初值），投影源按值带。 }
    FStreamCtl: TStreamCtl;
    { S45h 输入域回写整块已下沉 `code888.tui.session.paste`（TPasteCtl：
      编辑器→composer 回同步 / 终端粘贴 / 剪贴板位图直粘；零自持态，
      补全面板关闭经窄口注入）。 }
    FPasteCtl: TPasteCtl;
    { t13w：Esc 双击 arm + 草稿 stash 记录（值语义；会话自持瞬态，不进
      reducer——与选区同一条原则：reducer 拿不到它，就在键路里截住。
      判据单源见 `code888.tui.session.escarm` 纯面；键路经指针借，渲染经
      帧参数按值带两布尔；初值单源见 escarm Init）。 }
    FEscArm: TSessionEscArm;
    { S45i 键路分域整块已下沉 `code888.tui.session.keyroute`（TKeyRouteCtl：
      `ApplyEvent` 的十段优先级路由——拒因框 / 复核 / 对话模态 / 抽屉 /
      左树 / slash 菜单 / 补全面板 / todo 子视图 / 编辑器前导航 / 编辑器与
      全局映射——与各段域体一并搬走，本类只留一行转发。域内六处状态按字段
      地址借、六个已拆控制器按实例借，唯一两条窄口是 reducer 派发与根
      位置跳转；零自持态）。 }
    FKeyRouteCtl: TKeyRouteCtl;
    { S45h S20 子视图渲染整块已下沉 `code888.tui.session.subviews`
      （TSubviewCtl：工作台启用判定 + 切换条 + todo/plan/subagents 三个
      子视图正文；零自持态，todo 选区按字段地址借）。 }
    FSubviewCtl: TSubviewCtl;
    { S45c 左栏会话树整块已下沉 `code888.tui.session.tree`（TTreeCtl：
      会话镜像/源/分组/视口首行/当前 Id/搜索聚焦/树带 rect/hover 命中/
      树内滚动态九件 + 键鼠视口渲染全在本类之外同生共灭）。选中与过滤串
      仍在 reducer（FState.Tree），本类只留一行转发 + public 方法。 }
    FTreeCtl: TTreeCtl;
    { FM-A 右栏文件窗整块（FFilePaneCtl：页签/展开/过滤/隐藏开关/光标/
      世代自持态 + 键鼠视口渲染；选中仍在 completion.FileNames 派生，
      本类只留一行转发 + public 方法）。 }
    FFilePaneCtl: TFilePaneCtl;
    { FM：文件窗首帧挂载（FM-A 渲染寄生修复：SetEntries 前挂载（默认 Files），
      RenderSide dispatch 以挂载为准而非条目有无；旧条无 ListDir 回包
      （门测/快照路）默认挂载，Render 有条目才经窗，无条目保底旧栈）。 }
    FFilePaneMounted: Boolean;
    { E2-T1 编辑页整块（FEditorCtl：文件态机 TEditorFile + 页顶跟随/键路/
      行渲染；编辑页在场即顶替树页占右栏整块，只读语义不变）。
      loop 泵经 `EditorFile` 直取态机（HighlightActive/QueuePtr/JobRec/
      AcceptJob/Frontier/AcceptAdvance），本类只留转发 + effect 出口。 }
    FEditorCtl: TEditorPageCtl;
    { T7.1：当前快照会话 id（SourceSessionId 闸的当前值）。 }
    FSessionId: string;
    { R998：外观开关的当前解析终值（launch 注入时写，命令切换时读改写；
      页控冻结基线「只许减」，故状态放会话层，零页控改动）。 }
    FEditorOpts: TTuiEditorOptions;
    { FM-H：变更聚合缓存（DiffQuery→TuiChangeSummaryFromHunks；
      刷新点 = 会话切换泵 + 复核打开；失败收敛失败旗 + 空聚合（与无变更
      区分占位），成功清旗，fail-soft 不抛）。 }
    FChangeSummary: TFilePaneChangeSummary;
    { FM-H：变更查询失败旗（失败与无变更区分占位用；成功/空桥清旗）。 }
    FChangesFailed: Boolean;
    { SESSION-TREE：最近一帧主列左缘（左树在场 = 32，否则 0）。消息绘制
      起点与鼠标命中都以此为基准——树带内的点击不命中消息文本。 }
    FMainX: Integer;
    { L5 宽高分流：上一帧整屏尺寸（TuiSizeClassChanged 判据输入；0 = 首帧，
      首帧按宽高皆变处理；仅变高不重钉锚点、不重排 wrap）。 }
    FLastFrameW, FLastFrameH: Integer;
    { L4 抽屉旧盒（关闭后擦除一次：视口只重绘内容行，从未绘制的行上
      抽屉像素会残留；擦除样式取主题底色，不碰布局）。 }
    FDrawerErase: TRect;
    { S33 输入框自动补全装配单源见 complete 切面（TSessionCompletionBox
      值语义；session 私有交互态，不入 reducer；目录条目由桥注入）。 }
    { S45g 自动补全整块已下沉 `code888.tui.session.completion`
      （TCompletionCtl：补全弹层态 + 候选重建 + 写回编辑器 + 键路域
      + 弹层绘制；编辑器与 composer 回同步经窄口注入，不转移所有权）。 }
    FCompletionCtl: TCompletionCtl;
    { B4 todo 子视图选中装配单源见 session.state（TSessionTodoSel
      值语义；纯交互态，不入 reducer；跨 turn 按原索引保持）。 }
    FTodoSel: TSessionTodoSel;
    { B3a confirm 模态装配单源见 session.state（TSessionConfirmBox
      值语义；问询真源在桥，此处只存展示文本 + 开关；不入 reducer）。 }
    FConfirm: TSessionConfirmBox;
    FCopySink: TCopySink;           { 刀 48：复制发射测试钩子（nil = 走 core） }
    { S45h 剪贴板编排整块已下沉 `code888.tui.session.clipop`（TClipOpCtl：
      通道配置 FClipCfg + 复制结果瞬态 hint 两件自持态，与统一复制出口
      编排同生共灭）。发射钩子 FCopySink 仍由本类持有——public 面
      `CopySink` 属性直读写那个字段，控制器只借它的字段地址。 }
    FClipOpCtl: TClipOpCtl;
    { K83：重试瞬态提示展示态（快照派生——SetSnapshot 随 ASnap.RetryNote
      换装；''=无。无独立时钟，快照即真相） }
    FRetryNote: string;
    { K88：倒计时衰减装配单源见 session.state（TSessionRetryCountdown
      值语义；FRetryNote 为快照派生薄镜，装配内 Note 同源）。 }
    FRetry: TSessionRetryCountdown;
    { D2 双端跟随一致性瞬态（会话自持；排队位/远端 stale/本端取消 latch/
      P2-37 对端取消 latch。 全空即无注记，状态条零扰动。生产者：门测 setters 直驱；
      daemon 事件到达后由 loop 经同 setters 注入，不改签名。） }
    FFollowQueuePos: Integer;
    FFollowQueueWaitMs: Int64;
    FFollowStale: Boolean;
    FCancelLocal: Boolean;
    FCancelPeer: Boolean;
    { D-UDS-L1 UDS 错行瞬态（loop 跟随轮询注入；''=无错行，状态条零扰动。
      置错只经 SetUdsError（硬错），清错只经 ClearUdsError（本地回退/走通），
      与排队/stale latch 正交，不随 ClearFollow 清除。） }
    FUdsError: string;
    { 刀 37/47 模态命中 latch（TSessionModalHit 值语义；单击 latch，上次
      结果保持）已随 S45f 下沉 `code888.tui.session.nodemodal`。 }
    { 刀 44/46：hover 命中与上一帧链接 span 两件已随 S45e 下沉
      `code888.tui.session.pointerctl`（渲染只读出口 `HoverState` /
      `LinkSpans`；mkMoved 更新与事件时链接命中都在本单元内）。 }
    { UX §1.1/§1.3 渲染时钟装配单源见 session.state（TSessionClock
      值语义；AppLoop 注入；子代理耗时/动画帧/倒计时/复制 hint 共用）。 }
    FClock: TSessionClock;
    { Wave 4 刀 16：全局键位表（默认=SessionViewDefaultKeybinds；launch 经 SetKeybinds
      注入 config；view 转接 SessionViewMapKey + KeyOp 尾 KeyEditorGlobal 经 TuiMapKeyBinds 查询） }
    FKeybinds: TSessionKeybinds;
    { T4.5：命令目录快照（内置 + 已注册第三方；注册面只增，构造时取一次，
      面板/帮助/键路共用，避免每帧/每键重建）。 }
    FCommandReg: TSlashRegistry;
    FCommands: TuiCommandMetaArray;
    { T4.5：上一帧面板/帮助盒矩形；开合或换面时先擦旧盒（布局变化会让
      新盒盖不住旧盒，视口按文本缓存跳过重画 → 不擦会留残影）。 }
    FCommandErase: TRect;
    FImagePixels: Boolean;          { 刀 23：终端支持 kitty f=100 → 图片块像素直传 }
    { K102：状态行运行时态迁入 AState（/status reducer 真源；launch 经
      ApplyStatusLine 注入 config 初值） }
    { UX §1.3 新内容指示装配单源见 session.state（TSessionUnseen
      值语义；Render 每帧落账，视口消费）。 }
    FUnseen: TSessionUnseen;
    { Wave 4 刀 13：变更复核 overlay（diff 审批四键 + hunk 选择；
      差异经 IWorkspaceRead 桥接现取；恢复经 OnReviewRestore 钩子
      （桥侧落盘），失败行内消息驻留） }
    { S45g 复核 overlay 整块已下沉 `code888.tui.session.review`
      （TReviewCtl：复核瞬态态 + 差异发现 + 键路 + 决策装配 + overlay
      绘制；差异查询/恢复钩子/动作派发三条口注入，不转移所有权）。 }
    FReviewCtl: TReviewCtl;
    FReviewSessionAccept: Boolean; { 本会话记住免问（session-accept 置位） }
    { M-memo 备忘录 overlay 整块已下沉 `code888.tui.session.memoctl`
      （TMemoCtl：开合/列表/新建/置顶/归档/删除确认/搜索整块；
      home/key 经 SetMemoHome 注入，落盘经 memostore）。 }
    FMemoCtl: TMemoCtl;
    { Wave 4 刀 13：resume transcript 预览（picker 选中驱动；id 缓存） }
    FSessionHome: string;          { loop 注入（''=无预览） }
    FWorkRoot: string;             { loop 注入（复核 diff 的仓发现起点） }
    { M-memo 工作区键（loop 经 SetMemoHome 注入编码后键；FWorkRoot 是物理根，
      memo 桶用编码键——两键分持，memo 不自行编码 UrlEncode） }
    FWorkspaceKeyMemo: string;
    FWorkspaceRead: IWorkspaceRead; { t15：复核差异只读桥（loop 注入桥实现；nil=fail-closed） }
    FOnReviewRestore: TReviewRestoreFn; { t15：复核恢复钩子（loop 注入桥实现；nil=fail-closed） }
    { Wave 4 刀 13 resume 预览缓存已并入 picker 装配（PreviewId/PreviewLines）。 }
    { K103：外进程状态段 runner（单槽持久线程 + 决策核注入式；launch 注入
      Configure，loop 每 tick Pump 活性门 + ConsumeDisplay 变更才 Apply） }
    { S45g 状态条与 /status 已下沉 `code888.tui.session.statusbar`
      （TStatusBarCtl：快照落账 + 设置注入 + 只读出口 + command 段
      runner 接线/泵；runner 实例仍由本类持有，控制器只借字段地址）。 }
    FStatusBarCtl: TStatusBarCtl;
    FStatusRunner: TSessionStatusRunner;
    { S19：composer 多行编辑（core IInputEditor：undo/redo/选区/Shift+Enter 换行）。
      FState.Composer.Input 保留为镜像（dispatch 只读 Text/发送后清空） }
    FEditor: IInputEditor;
    procedure SyncComposerFromEditor;
    { t17a 输入面（tui.session.input 纯分类/slash；editor 持有者仍本类） }
    { t17a 状态核（tui.session.state 守卫/钳制纯面；持有者仍本类） }
        function AnimFrame: QWord;
    function ViewRow0(AHeight: Integer): Int64;
    { 滚动消息时间基准单源（刀 20）：动画开=渲染时钟秒（进流分帧），
      动画关=-1 立即模式（滚动瞬移，对齐历史语义）。本类两处 dispatch
      与指针控制器共用此窄口。 }
    function ScrollNowSec: Double;
    function BlockIndexAtRow0: Integer;
    function MouseToLogical(AX, AY: Integer; out APos: TPosition): Boolean;
    function SelectedText: string;
    { 刀 48：统一复制出口——空载荷/不合格（cmNone、cmOSC52 超 kOsc52MaxBytes）
      早退；测试钩子非空 → 捕获；否则 core TClipboard.Copy（cmOSC52 直写
      fd1 / cmExternal 管道工具）。五个复制路径（选区/模态拷贝/导出/mermaid
      源码/节点标签）全部收敛此处（单一 TClipboard 构造点）。 }
    procedure CopyToClipboard(const AText: string);
    { T4.3：系统剪贴板读注入（编辑页 Ctrl+V / 栏内 Ctrl+V 共用）。
      薄包装 cliptext.ReadClipboardText，与 CopyToClipboard 写出口对称。 }
    function ReadSystemClipboardText: string;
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
    { S45e：连击点选/拖选/滚轮与 tick 跃迁五个内部助手（AB7 装配注入的
      Mouse*Cb、ApplyMouseDown/Drag/Up）已随指针整块下沉
      `code888.tui.session.pointerctl`（TPointerCtl），全仓零外部调用者，
      本类不再声明。 }
    { D3 全局圈：环状态/overlay 绘制/命中/绝对跳根（终态直调 view） }
    procedure UpdateNavRing(const ALayout: TSessionLayout);
    { S45l 导航环借用面装配（grok-build `AppRenderParams` 形状）。 }
    function NavRingParams: TNavRingParams;
    { S45l 帧段借用面装配（同一形状；六段共用一份）。 }
    function FrameParams: TFrameParams;
    { S45o 流式尾借用面装配。 }
    function StreamParams: TStreamParams;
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
    procedure RenderWorkbenchFrame(ABuf: TBuffer; const ALayout: TSessionLayout);
    { 输入框渲染（光标反转 cell；工作台/裸行两态；实现见 session.composer）。 }
    procedure RenderComposer(ABuf: TBuffer; const ALayout: TSessionLayout);
    { S33 自动补全：候选重建/交互/渲染（纯函数筛；目录经桥注入） }
    procedure ComputeCompletion;
    { B4 todo 选中：注入后钳制直调 session.state（TodoSelProject） }
    procedure ApplyCompletionSelected;
    procedure RenderCompletion(ABuf: TBuffer; const ALayout: TSessionLayout);
    procedure BuildSlashList(out AMatched: TSessionCommandMetaArray;
      out AGroups: TSessionSlashGroupArray; out ASelIdx: Integer);
    procedure RenderSlashMenu(ABuf: TBuffer; const ALayout: TSessionLayout);
    procedure RenderSlashOverlay(ABuf: TBuffer; const ALayout: TSessionLayout);
    { L4 窄屏抽屉覆盖层（dim + ModalGeom 左钉盒 + 树内容复用；布局不动） }
    procedure RenderDrawer(ABuf: TBuffer; const ALayout: TSessionLayout);
    { P2-165 主题选择器覆盖层（模态同形；选中行实时预览由 loop 热切换）。 }
    procedure RenderThemePicker(ABuf: TBuffer; const ALayout: TSessionLayout);
    { T4.5：命令面板 / 帮助 overlay（绘制单源在 session.view.commands；
      本处只取态/目录/键位）。 }
    function RenderCommandPalette(ABuf: TBuffer;
      const ALayout: TSessionLayout): TRect;
    function RenderHelpOverlay(ABuf: TBuffer;
      const ALayout: TSessionLayout): TRect;
    { P2-163 终端 doctor 面板覆盖层（预览行由 loop 探测后灌入；只画不写）。 }
    procedure RenderDoctorPanel(ABuf: TBuffer; const ALayout: TSessionLayout);
    { R-B53：项目层放宽规则授权前审阅面板（模态；Esc 即不授权、不写盘）。 }
    procedure RenderPermReviewPanel(ABuf: TBuffer;
      const ALayout: TSessionLayout);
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

    { P2-165 热切换唯一会话写点：换 FTheme、同步 composer 文本/占位样式、
      把新主题转发给十个自持主题的控件，并回写 `State.Theme.Current`
      （规范别名；picker 行首标记与落盘回执都读它）。AName 由调用方保证
      已是 `TuiThemeName` 规范名。 }
    procedure SetTheme(const ATheme: TSessionTheme; const AName: string);

    { K102：瞬态反馈前插段写点提升 public——loop 的 efStatusNote 消费入口
      （/status 切换反馈），与刀 38 ApplyRenderMermaid 同构；复制（刀 50
      写 hint + 过期时刻，新替旧——同 grok show_toast）、迁移部分成功
      （K100）为既有调用方，三消费者共用同一 hint 槽。 }
    procedure SetCopyHint(const AHint: string);
    { P2-163：doctor 面板写点（loop 探测 env/caps 后灌入预览行；只改状态，
      零 IO、零落盘）。DoctorClose 清行并关面板。 }
    procedure DoctorOpen(const ARows: TStringArray);
    procedure DoctorClose;
    function DoctorIsOpen: Boolean;
    { R-B53：项目层放宽规则的授权前审阅。ARows = 完整正文（规则原文 +
      后果说明），APayload = 接受载荷（'' | 'all' | '<n>'，由 loop 原样
      回传 efPermissionsAccept）。面板打开期间键位独占；Esc 关闭 = 不授权、
      不写盘、不重装上下文。 }
    procedure PermReviewOpen(const ATitle: string; const ARows: TStringArray;
      const APayload: string; AReadOnly: Boolean = False);
    procedure PermReviewClose;
    function PermReviewIsOpen: Boolean;
    { R-B55：审阅面板的接受载荷（= 用户看过的规则原文；'' = 无）。 }
    function PermReviewPayload: string;
    { R-B53：审阅正文只读面（门测断言「完整原文可见、不是截断版」）。 }
    function PermReviewRowsText: string;
    function PermReviewTitle: string;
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

    { t13s：Ctrl+C 路由闸——「这次 Ctrl+C 该由会话阶梯接住吗」。判据单源在
      session.input 的 SessionCtrlCNotQuit；事实取数在会话（R882 起三处选区
      —— composer / 编辑页 / scrollback —— 与 turn 在飞合并为一次布尔），
      装配层只问这一句，不自己再摸一遍 editor 与状态（**判据单源在纯面、
      事实取数在会话**——两处各算一次必然漂移）。
      消费点 = code888.tui.loop 的 IsQuitEvent 覆写。 }
    function GrabsCtrlCFromQuit(const AEv: TTuiCoreEvent): Boolean;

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
    { FM-A：页签切换 dispatch 回调（view DispatchMsg 注入；动作
      taFilePaneNext/Prev → 文件窗控制器循环切页，零 effect）。 }
    function MsgFilePaneCb(const AMsg: TTuiMsg): Integer;
    { FM-A：页签读数（测试用；返回 TSideTab 序数，0=tabFiles 默认）。 }
    function FilePaneTab: Integer;
    { FM-I/J：文件窗测试读数（选中/聚焦/条目数/过滤串/右栏 rect；
      经控制器直读，会话零决策）。 }
    function FilePaneSel: Integer;
    function FilePaneFocused: Boolean;
    function FilePaneEntryCount: Integer;
    function FilePaneFilterText: string;
    function FilePaneSideRect: TRect;
    { FM-C：隐藏开关测试入口（默认藏，显式开才重走）。 }
    procedure FilePaneSetShowHidden(AValue: Boolean);
    function FilePaneShowHidden: Boolean;
    { FM-F：装配构建计数读数（指纹命中复用不计数，测试用）。 }
    function FilePaneStateBuildCount: Integer;

    { ── E2-T1 编辑页（装配表见 CONTRACT §E1.5）──
      打开：loop 经 IWorkspacePort.ReadFileText 读回后注入（verdict 门在
      本面；拒绝只写状态行，不建面）。返回是否建面成功。 }
    function EditorOpen(const APath, AText: string; AStatus: TuiFileReadStatus;
      AByteLen: Int64; AHasNul, AValidUtf8: Boolean;
      const ANote: string): Boolean;
    { 保存生命周期：SaveBegin 出路径/文本交 loop 走 IRunPort.FileSave
      （原子写单源在窄口；TUI 不落盘），结果经 SaveFinished 回灌。 }
    function EditorSaveBegin(out APath, AText: string): Boolean;
    procedure EditorSaveFinished(AOk: Boolean; const ANote: string);
    { E3-T7 文件指纹：loop tick 泵检测到盘上变化 → 页面页头提示
      （`外部已变更 F5 安全合并`）；成功开面/保存完成由页面自清。 }
    procedure EditorNoteExternalChange(AChanged: Boolean);
    function EditorExternalChanged: Boolean;
    { 外部编辑：Seed 出路径/种子交 loop 走 IRunPort.ExternalEditRun，
      机械探测位经 ExternalResult 回灌（裁决单源 = ExternalEditDecide）。 }
    procedure EditorExternalSeed(out APath, AText: string);
    function EditorExternalResult(AOk: Boolean; const ANewText: string;
      AExitCode: Integer; AStale, ANewOverCap, ANewBad: Boolean;
      const ANote: string): Boolean;
    { 编辑页在场（渲染分发 / 键鼠抢占 / 泵判据三处同源）。 }
    function EditorActive: Boolean;
    { 高亮欠账（loop OnTick 帧节拍判据；无编辑页恒 False）。 }
    function EditorHighlightActive: Boolean;
    { T6.2 L4 诊断/LSP 薄转发（loop 只经会话窄口，不穿透 FEditorCtl）：
      开面后绑定 URI、tick 轮询 publishDiagnostics、编辑增量钩子注入、
      关闭时取回当前 path 供 DidClose。 }
    procedure EditorSetDiagnosticUri(const AUri: string);
    { T7.4 L1：git 工作区 diff 标记转发（loop 装配点推入；空 = 清标记）。 }
    procedure EditorSetGitMarks(const AHunks: TEditorGitHunkArray);
    function EditorGitMarkedRows: Integer;
    function EditorApplyDiagnosticPublish(const AParamsJson: string): Boolean;
    function EditorDiagActive: Boolean;
    { 门测只读探针：页诊断 store 当前条数（未开面 = 0）。 }
    function EditorDiagCount: Integer;
    { T7.3：问题面板当前选中诊断的扁平读口（loop 打包 agent 请求用；
      不让 loop 依赖 TEditorProblem 类型）。无面板/无选中 → False。 }
    function EditorSelectedProblem(out APath, ASeverity, ASource, ACode,
      AMessage, ALineText: string; out ALine, ACharacter: Integer): Boolean;
    procedure EditorSetLspEditHook(AHook: TEditorLspEditFn);
    function EditorDocVersion: Int64;
    { T7.1 L3：最后一条 assistant 消息的纯文本（倒序取 mrAssistant，
      复用 provider.adaptercommon.MessageTextContent 单源；无则 ''）。
      loop 的补丁审阅优先取它，实现「问 agent → 直接审阅回复」免手工复制。 }
    function LastAssistantText: string;
    { T6.3 L2b：补全 LSP 接线（loop 注入端口/能力/params，响应泵回灌结果）。 }
    procedure EditorCompLspSetPort(const APort: IEditorLspPort);
    { 审查（2026-11-30）：响应轮询委派给页控（发请求方）——同一实例才能
      正确消费破坏性取出。返回结果条数；AE 结果由调用方逐条分派。 }
    function EditorCompLspPoll(ACurrentPos, ACurrentDocVersion: Int64;
      AValidateStale: Boolean;
      out AResults: TEditorLspResultArray): Integer;
    function EditorCompLspIsEnabled(AFeature: TEditorLspFeature): Boolean;
    procedure EditorCompLspSetCapabilities(
      const ACaps: TEditorLspCapabilities; const AInitResultJson: string);
    procedure EditorCompLspSetParamsHook(AHook: TEditorCompLspParamsFn);
    { T6.3 L2b：caret 三元只读口（loop 构造 params；避免 bridge 换算进
      session 层）。ARow 0-based 行号、ALinePrefix 到 caret 的行前缀、
      AByte 全文 0-based 字节偏移。 }
    procedure EditorCompLspCaret(out ARow, ACol: Integer;
      out ALinePrefix: string; out AByte: Int64);
    function EditorApplyLspResult(const AResult: TEditorLspResult): Boolean;
    function EditorCompLspActive: Boolean;
    { T6.3 L3b：hover 浮层薄转发（loop 只经会话窄口）。 }
    procedure EditorHoverStart(const AParamsJson: string);
    procedure EditorHoverApply(const AResult: TEditorLspResult);
    procedure EditorHoverClose;
    function EditorHoverActive: Boolean;
    function EditorHoverLineCount: Integer;
    function EditorHoverLine(AIndex: Integer): string;
    function EditorHoverStaleCount: Integer;
    function EditorHoverAppliedCount: Integer;
    function EditorHoverErrorCount: Integer;
    { 帧渲染钩子：在编辑面之上画 hover 浮层（AHoverRenderFn 由页控提供）。
      返回 True = 画出了浮层（调用方需保证该区域已重渲）。 }
    function EditorHoverRender(ABuf: TBuffer; const AArea: TRect;
      AAnchorX, AAnchorY: Integer; const ATheme: TSessionTheme): Boolean;
    { T6.3 L3c：signature 薄转发（loop 只经会话窄口）。 }
    procedure EditorSignatureLspStart(const AParamsJson: string);
    procedure EditorSignatureLspApply(const AResult: TEditorLspResult);
    procedure EditorSignatureLspClose;
    function EditorSignatureLspActive: Boolean;
    function EditorSignatureLspVisible: Boolean;
    function EditorSignatureText: string;
    function EditorSignatureLspStaleCount: Integer;
    function EditorSignatureLspAppliedCount: Integer;
    function EditorSignatureLspErrorCount: Integer;
    { T6.3 L4b：definition/references 薄转发（跳转走既有 NavGoTo/问题面板）。 }
    procedure EditorDefinitionStart(const AParamsJson: string);
    procedure EditorDefinitionApply(const AResult: TEditorLspResult;
      out AEffects: array of TTuiEffect);
    function EditorDefinitionStaleCount: Integer;
    function EditorDefinitionErrorCount: Integer;
    procedure EditorReferencesStart(const AParamsJson: string);
    procedure EditorReferencesApply(const AResult: TEditorLspResult);
    procedure EditorReferencesClose;
    function EditorReferencesActive: Boolean;
    function EditorReferenceCount: Integer;
    function EditorReferenceText(AIndex: Integer): string;
    function EditorReferenceJump(AIndex: Integer;
      out AEffects: array of TTuiEffect): Boolean;
    procedure EditorReferenceMove(ADelta: Integer);
    function EditorReferenceSelected: Integer;
    function EditorReferencesStaleCount: Integer;
    function EditorReferencesErrorCount: Integer;
    { T6.3 L7b：outline/breadcrumb 薄转发。 }
    procedure EditorEnableDocumentSymbol;
    procedure EditorOutlineStart(const AParamsJson: string);
    procedure EditorOutlineApply(const AResult: TEditorLspResult);
    procedure EditorOutlineClose;
    function EditorOutlineActive: Boolean;
    function EditorOutlineCount: Integer;
    function EditorOutlineText(AIndex: Integer): string;
    function EditorOutlineJump(AIndex: Integer;
      out AEffects: array of TTuiEffect): Boolean;
    procedure EditorOutlineMove(ADelta: Integer);
    function EditorBreadcrumbText: string;
    { T6.3 L5b：rename 预览薄转发。 }
    procedure EditorRenameStart(const AParamsJson, ANewName: string);
    procedure EditorRenameApply(const AResult: TEditorLspResult);
    procedure EditorRenameClose;
    function EditorRenameActive: Boolean;
    function EditorRenameCount: Integer;
    function EditorRenameText(AIndex: Integer): string;
    function EditorRenameTitle: string;
    function EditorRenameConfirm: Boolean;
    function EditorRenameStaleCount: Integer;
    function EditorRenameErrorCount: Integer;
    function EditorRenameAppliedEditCount: Integer;
    { T6.3 L6b：code action 选单 + format + 去尾空格 薄转发。 }
    procedure EditorActionStart(const AParamsJson: string);
    procedure EditorActionApply(const AResult: TEditorLspResult);
    procedure EditorActionClose;
    function EditorActionActive: Boolean;
    function EditorActionCount: Integer;
    function EditorActionText(AIndex: Integer): string;
    function EditorActionApplySelected: Boolean;
    procedure EditorFormatStart(const AParamsJson: string);
    procedure EditorFormatApply(const AResult: TEditorLspResult);
    function EditorFormatAppliedCount: Integer;
    { T6.4 L1：语义/inlay 薄转发。 }
    procedure EditorSemanticSetEnabled(AValue: Boolean);
    function EditorSemanticEnabled: Boolean;
    procedure EditorSemanticStart(const AParamsJson: string);
    procedure EditorSemanticApply(const AResult: TEditorLspResult);
    procedure EditorInlayStart(const AParamsJson: string);
    procedure EditorInlayApply(const AResult: TEditorLspResult);
    function EditorSemanticTokenCount: Integer;
    function EditorInlayCount: Integer;
    function EditorTrimTrailingWhitespace: Integer;
    { T6.3 B2：命令面板派发的编辑器 LSP 命令（Payload = 命令名）。
      返回是否执行；未知名字或能力未就绪时给明确提示，不静默。 }
    function EditorLspCommand(const AName: string): Boolean;
    { loop 泵直取态机（HighlightActive/QueuePtr/JobRec/AcceptJob/
      Frontier/AcceptAdvance/Highlight 全在态机上）。 }
    function EditorFile: TEditorFile;
    { 门测探针（编辑页读数；未开面走安全缺省）。 }
    function EditorPathText: string;
    function EditorContentText: string;
    { 编辑页行服务计数读口（E3-T3 判据③；未开面回 0）。 }
    procedure EditorRowStats(out AHits, AMisses: Int64);
    { T4.8：终端能力键位表（loop.OnInit 注入一次，转发到编辑页 FEd） }
    procedure EditorSetKeyTable(ATable: TEditorKeyTable);
    { T5.3：缓冲恢复读钩子（loop 注入 IWorkspacePort.ReadFileText 包装）。 }
    procedure EditorSetBufferReadHook(AHook: TEditorBufferReadFn);
    { T7.1 多文件补丁：按缓冲读路径/正文/每文件版本 / 切换前台。 }
    function EditorBufferCount: Integer;
    function EditorBufferPathAt(AIndex: Integer): string;
    function EditorBufferContentAt(AIndex: Integer): string;
    function EditorBufferDocVersionAt(AIndex: Integer): Int64;
    function EditorBufferReadOnlyAt(AIndex: Integer): Boolean;
    function EditorFindBuffer(const APath: string): Integer;
    function EditorSwitchBuffer(AIndex: Integer): Boolean;
    function EditorActiveBufferIndex: Integer;
    { 当前快照会话 id（无快照 = ''；T7.1 SourceSessionId 闸的当前值）。 }
    function SessionId: string;
    function EditorKeyTable: TEditorKeyTable;
    function EditorDirtyKind: Integer;
    { T4.6 编辑器导航态会话出口：JSON 快照 / 回灌（纯转存到 FEditorCtl，
      序列化与容错在 code888.tui.editor.navstate 单源）。 }
    function EditorNavJson: string;
    procedure RestoreEditorNav(const AJson: string);
    { FM-D/J：变更聚合刷新（DiffQuery 经 FWorkspaceRead 只读；
      刷新点 = 会话切换泵 + 复核打开；失败收敛失败旗 + 空聚合（与无变更
      区分占位），成功清旗，不抛）。 }
    procedure RefreshChanges;
    { AB8 模态 dispatch 回调（view ModalActionDispatch 装配注入；零新语义）。 }
    function DispatchCb(const AMsg: TTuiMsg;
      out AEffects: array of TTuiEffect): Integer;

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
    { t13m：拖选边缘自滚是否在跑（loop 据此维持 16ms cadence）。判据与推进
      同在 pointerctl，loop 只读 + 每拍调一次推进。 }
    function AutoScrollActive: Boolean;
    { t13m：推进一格自滚并把选区头跟到新露出的行；返回是否需要重绘 }
    function TickAutoScroll: Boolean;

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
    { E4 编辑器可定制层注入（发布层 LaunchTui 消费 config `tui.editor.*`）：
      解析/钳制/颜色校验已在 launch 完成，本口只转交编辑页控制器；须在首个
      编辑页开面之前调用（装配点即完成）。 }
    procedure ApplyEditorOptions(const AOpts: TTuiEditorOptions);
    { R998：运行时外观开关读回当前解析终值（单一真源）。 }
    function EditorOptions: TTuiEditorOptions;
    { 刀 47：整图折叠切换（源 ∈ 折叠集 → 展开，否则折叠；写入
      FState.Mermaid.FoldKeys 并注入 model 重投影）。affordance 行标签区
      单击入口。 }
    procedure ToggleMermaidFold(const ASource: string);
    function ModalNodes: Integer;
    function ModalSel: Integer;
    function TodoSel: Integer;   { B4 todo 选中下标（测试/渲染读） }
    { M-memo 备忘录键回调（keyroute 注入窄口；memo 未开 = 直通） }
    function MemoKeyCb(const AEv: TKeyEvent;
      out AEffects: array of TTuiEffect; out AHandled: Boolean): Integer;

    { 外部注入只读元信息（右栏数据源；dispatch 无关的展示数据） }
    procedure UpdateStatus(const AInfo: TTuiStatusInfo);
    procedure UpdateSide(const AExt: TTuiSideExt);
    { P3-panel row5：断点面板回填（泵缝经 derive 行文解析注入；
      与 UpdateSide 同一快照分支同 tick；只写 Side.Breakpoints/Capped）。 }
    procedure UpdateBreakpoints(const ARows: TBreakpointPanelRowArray;
      ACapped: Boolean);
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
      AX, AY: Integer; ANowMs: Int64;
      const AModifiers: TKeyModifiers = []): Boolean;
    { SESSION-TREE 鼠标面：与 ApplyMouse 同入口，多带一个 effect 出口
      （点会话行发 efResumeSession、点 '[+]' 发 efNewSession，走同一窄口
      与键路）。返回「画面可能已变 → 需要重渲」。}
    function ApplyMouseEffect(AKind: TMouseEventKind; AButton: TMouseButton;
      AX, AY: Integer; ANowMs: Int64;
      out AEffects: array of TTuiEffect;
      const AModifiers: TKeyModifiers = []): Boolean;
    { 左树带命中（按最近一帧 FTreeRect；无浮层争用才归树）}
    function TreeMouseAt(AX, AY: Integer): Boolean;
    { 四类浮层开合（补全/抽屉/模态/确认）——树带命中的语境，随判据下传 }
    function TreeOverlays: TTreeOverlayState;
    { FM-I：文件窗浮层语境（与树带同源四判据，见实现）。 }
    function FilePaneOverlays: TFilePaneOverlayState;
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
    function ModalForkCandidateCountForTest: Integer; { FH-D2-① fork 候选数（测试） }
    function ModalBpCandidateCountForTest: Integer; { P3-bptui 断点候选数（测试） }
    function ModalCrossCandidateCountForTest: Integer; { FH-D2-① cross 候选数（测试） }
    function ModalCrossItemCountForTest: Integer; { FH-D2-① cross 结果行数（测试） }
    function NavigateRoot(ADelta: Integer; out AEffects: array of TTuiEffect): Integer; { S39 Alt+↑/↓ }
    procedure ModalActionAtRow(AX, AY: Integer);   { S22 单击用户根块入口 }
    { AC1 单击根查询回调（view ClickAction 装配注入；零新语义，纯转发）。 }
    function ClickRootCb(ABlock: Integer): Integer;
    function ClickRootIdCb(ARoot: Integer): string;
    function ClickFoldedCb(const AId: string): Boolean;
    procedure RenderModal(ABuf: TBuffer; const ALayout: TSessionLayout);
    { B3a confirm 模态：loop 经桥 PollConfirm 注入待决问询（开模态/换文本） }
    procedure SetConfirmPending(const ATool, AReason: string;
      const AInputJson: string = '');
    function ConfirmOpen: Boolean;
    function ConfirmTool: string;
    function ConfirmReason: string;
    procedure RenderConfirmBox(ABuf: TBuffer; const ALayout: TSessionLayout);
    { S24 会话 picker：注入列表并打开（loop 经 efListSessions → 桥.ListRecent）。
      刀 62：ANow = 分组基准时刻（'' = 实现内现取 core time） }
    procedure SetRecentPicker(const AMetas: TSessionMetaArray;
      const ANow: string = '');
    { P2-166 会话名册（只读）：注入与 /resume 同源快照；空表也打开
      （空态由渲染面给）。fail-soft 入口供 loop 在 ListRecent 缺席/异常时用。 }
    procedure SetRoster(const AMetas: TSessionMetaArray;
      const ANow: string = '');
    procedure SetRosterUnavailable(const AReason: string);
    procedure RenderRecentPicker(ABuf: TBuffer; const ALayout: TSessionLayout);
    procedure RebuildPickerFilter;  { S26 按 RecentFilter 重建 filtered 映射 }
    { S45d 抽屉窄口转发：以下转发到 `code888.tui.session.pickerctl`
      （TPickerCtl）。public 形状全部保留，调用方零改动。 }
    function GetOnPickerDelete: TDeleteSessionFn;
    procedure SetOnPickerDelete(AFn: TDeleteSessionFn);
    function GetOnPickerRename: TPickerRenameFn;
    procedure SetOnPickerRename(AFn: TPickerRenameFn);
    function GetOnPickerMove: TPickerMoveFn;
    procedure SetOnPickerMove(AFn: TPickerMoveFn);
    function GetPickerRenameMode: Boolean;
    function GetPickerMoveMode: Boolean;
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
    { L4 抽屉开关探针（瞬态，不进 reducer；门测断言开/关） }
    function DrawerIsOpen: Boolean;
    { Wave 4 刀 13：变更复核 overlay（/review 开；y/s/n/Esc + j/k/space；
      恢复经 OnReviewRestore 钩子（桥侧 reverse-patch 落盘），失败行内消息驻留） }
    procedure OpenReviewDiff;
    procedure CloseReview;
    function ReviewOpen: Boolean;
    function ReviewRowCount: Integer; { 测试：当前 overlay 行数 }
    function ReviewKeyEvent(AKey: TReviewKey;
      out AEffects: array of TTuiEffect): Integer;
    { M-memo 备忘录 overlay（/memo 开；n/T/p/a/d///s /Esc + y/Enter 确认；
      落盘经 memostore，失败行内提示驻留） }
    procedure OpenMemo;
    procedure CloseMemo;
    function MemoOpen: Boolean;
    function MemoRowCount: Integer; { 测试：当前 overlay 可见行数 }
    function MemoKeyEvent(const AEv: TKeyEvent;
      out AEffects: array of TTuiEffect; out AHandled: Boolean): Integer;
    procedure RenderMemoOverlay(ABuf: TBuffer; const ALayout: TSessionLayout);
    { M-memo 会话关联（弱关联：归属项目桶，会话仅备注+筛判据；
      SetSnapshot 快照换装自动落账；直调仅测试/装配补位） }
    procedure SetMemoSession(const ASessionId: string);
    function MemoSessionId: string;
    function MemoSessionOnly: Boolean;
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
    { R-B52：项目层待接受放宽规则的常驻提示（'' = 无待接受，零扰动）。
      与 CopyHint 的 2 秒 TTL 不同：这条要一直挂到用户处理为止，
      否则用户根本来不及看见（真机实测抓屏连拍才勉强捕到多半帧为空的）。 }
    procedure SetProjectPendingNote(const ANote: string);
    { M-memo：工作区编码键注入（loop 装配编码后键；memo 桶用此键） }
    procedure SetMemoHome(const AHome, AKey: string);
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
    { S33 自动补全数据注入（loop 经桥；只读镜像）；
      FM-D/J：AFailed=True = 桥 ListDir 失败（整页失败占位，不留旧行）。 }
    procedure SetCompletionDirs(const ABase: string;
      const ADirs: TSessionCompleteDirArray; AFailed: Boolean = False);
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
    property OnPickerDelete: TDeleteSessionFn read GetOnPickerDelete
      write SetOnPickerDelete;
    { t15：复核恢复钩子（nil = 无恢复能力，关闭性决策 fail-closed 行内提示） }
    property OnReviewRestore: TReviewRestoreFn read FOnReviewRestore write FOnReviewRestore;
    { K84：picker 重命名回调注入（nil = 无重命名能力，Ctrl+R 忽略） }
    property OnPickerRename: TPickerRenameFn read GetOnPickerRename
      write SetOnPickerRename;
    { K84：重命名子模态探针（门测直测面） }
    property PickerRenameMode: Boolean read GetPickerRenameMode;
    function PickerRenameText: string;
    { K93：picker 迁移回调注入（nil = 无迁移能力，Ctrl+O 忽略） }
    property OnPickerMove: TPickerMoveFn read GetOnPickerMove write SetOnPickerMove;
    { K93：迁移子模态探针（门测直测面） }
    property PickerMoveMode: Boolean read GetPickerMoveMode;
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
    { t13w：arm 有效 + 槽探针（门测直测面；arm 按时钟现算，过期即假）。 }
    function EscArmActive: Boolean;
    function EscHasStash: Boolean;
    { t13w：arm/召回投影（状态条渲染面消费；只读，不推进时钟）。 }
    procedure EscHintProj(out AArmed, AHasStash,
      AComposerEmpty: Boolean);
    { D2 双端跟随一致性写点（状态条渲染面消费；只读投影见下。
      SetFollowQueue：APos<=0 即清排队；NoteLocalCancel 由 loop
      efCancelRun 置位、efRunRequest 清除；P2-37 NotePeerCancel 由跟随泵
      经快照 cancel{cancelled} 置位/清除（daemon 侧取消恒视为对端，
      本端 Esc 只走本地 latch），efRunRequest 同清除；
      对端事件由 daemon 到达后经同 setters 注入。） }
    procedure SetFollowQueue(APos: Integer; AWaitMs: Int64);
    procedure SetFollowStale(AStale: Boolean);
    procedure ClearFollow;
    procedure NoteLocalCancel;
    procedure ClearCancelNote;
    procedure NotePeerCancel;
    procedure ClearPeerCancelNote;
    { D-UDS-L1 UDS 错行写点/只读出口（状态条渲染面消费经下投影的 AUdsError；
      空串即无错行）。 }
    procedure SetUdsError(const AErr: string);
    procedure ClearUdsError;
    function UdsError: string;
    { D2 跟随态只读投影（状态条窄口；与 TCopyHintFn 同形跨域窄口；
      P2-37 起带对端取消位 ACancelPeer，与 ACancelLocal 正交双段）。 }
    procedure FollowStateProj(out AQueuePos: Integer;
      out AQueueWaitMs: Int64; out AStale, ACancelLocal: Boolean;
      out ACancelPeer: Boolean; out AUdsError: string);
    { 动画开关（UX §1.1；关闭退化为静态；装配属性桥） }
    property AnimationsEnabled: Boolean read GetAnimationsEnabled write SetAnimationsEnabled;
    { P2-169 帧门：本帧是否必须再画一帧（turn 在飞 ∨ fade 窗内 ∨
      `▼N new` 闪烁窗内）。ReducedMotion/关闭动效恒 False（退化为静态）。
      loop 的 render/repaint/idle-timeout 三处共用本判据。 }
    function NeedsAnimationFrame: Boolean;
    { T-34：`tui.mouse` / `tui.scroll.step` 装配写点（launch 启动一次）。
      鼠标关 = 两个鼠标入口直接返回 False（零状态变化）；步长钳 1..100。 }
    procedure SetScrollWheelLines(AValue: Integer);
    procedure SetMouseEnabled(AValue: Boolean);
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
    { F-series Wave 3f: 测试探针（工作区编码键只读，仿 QuitEventForTest 探针形） }
    function WorkspaceKeyForTest: string;
    { R-B70：视口几何探针（鼠标/导航环坐标换算的测试基准）。
      Top = 滚动区屏幕首行（= Scrollback.Y）；H = 滚动区高。 }
    function ViewportTopForTest: Integer;
    function ViewportHForTest: Integer;
    { R-B70：导航环快照（值拷贝；只读探针，几何/命中约定测试用）。 }
    function NavRingForTest: TSessionNavRing;
    { t13o：清 composer **编辑器**（efComposerClear 的落地端）。Esc 的
      etComposer 分支在纯 reducer 里只清得到镜像，真编辑器在这里。
      清完立刻回同步，让镜像再次等于编辑器真值——**镜像的每一次写入
      都必须配一次编辑器写入**，否则下一次按键回填会把差异悄悄吃掉，
      用户看不到任何效果（改前就是这个状态：Esc 后 EditorContent
      仍是 'abc'、Mirror 已是 ''）。 }
    procedure ClearComposer;
    { 终端粘贴（core bracketed paste 整包 evPaste）：R27 起本方法是路由单点——
      编辑页在场进编辑页 buffer（文件帽拒绝 + 页脚行文），否则进 composer }
    procedure PasteTerminalText(const AText: string);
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
  code888.tui.session.input,
  code888.provider.adaptercommon;  { T7.1 L3：MessageTextContent 单源 }

{ 流式尾借用面装配：流式状态按**地址**（每帧被回写），投影源按值。
  本簇只碰这两样——记录只有两个字段，是因为它真的只需要两条事实。 }
function TuiSession.StreamParams: TStreamParams;
begin
  Result.PStream := @FStream;
  Result.FModel := FModel;
end;



{ 帧段借用面装配：六个段渲染器共用一份，按 grok-build `AppRenderParams` 的
  形状归口——将来帧面加一条事实只改这个记录，不动六个方法签名。
  三个 var 出参（跟随锚点 / 未读 / hover）**必须给地址**：
  `SessionViewViewportRender` 的对应形参是 `var`，按值拷会把回写丢掉。 }
function TuiSession.FrameParams: TFrameParams;
begin
  Result.PState := @FState;
  Result.PTree := @FTree;
  Result.PNav := @FNav;
  Result.PFollow := @FFollow;
  Result.PUnseen := @FUnseen;
  Result.PHoverState := FPointerCtl.HoverStateP;
  { t13p：取选区**之前**先按块身份重锚。帧参数是选区的渲染读面，重锚挂在
    这里就**结构上不可能漏**——挂在「模型每次变更时」会漏：新增一条投影
    路径忘了调，症状是「高亮画在无关内容上」，用户看得见又说不清。 }
  FPointerCtl.SyncSelection;
  Result.FModel := FModel;
  Result.FRenderer := FRenderer;
  Result.FTheme := FTheme;
  Result.FViewport := FViewport;
  Result.FConfirm := FConfirm;
  Result.FClock := FClock;
  Result.FEditor := FEditor;
  Result.FSubviewCtl := FSubviewCtl;
  Result.FSel := FPointerCtl.Selection;
  Result.FLinkSpans := FPointerCtl.LinkSpans;
  Result.FImagePixels := FImagePixels;
  { t13w：arm 按时钟现算（过期即视为无效，提示自动消失）；槽读记录。 }
  Result.FEscArmed := SessionEscArmActive(FEscArm, FClock.NowSec);
  Result.FEscHasStash := FEscArm.HasStash;
end;



{ 导航环的借用面装配：三处转发共用一份，按 grok-build `AppRenderParams` 的
  形状归口——将来帧面加一条事实只改这里，不动每个方法签名。 }
function TuiSession.NavRingParams: TNavRingParams;
begin
  Result.PState := @FState;
  Result.PTree := @FTree;
  Result.PNav := @FNav;
  Result.FModel := FModel;
  Result.FRenderer := FRenderer;
  Result.FTheme := FTheme;
  Result.FRow0Block := @BlockIndexAtRow0;
  Result.FDispatch := @ApplyMsg;
end;


{ K88：倒计时窗口衰减纯函数单源见 code888.tui.session.state
  （SessionRetryDecayS）。 }

{ 浮层几何/截断单源见 `code888.tui.session.view.geom`（渲染 facet 剥离）。 }

constructor TuiSession.Create(const ATheme: TSessionTheme);
begin
  inherited Create;
  FTheme := ATheme;
  FModel := TSessionModel.Create;
  FRenderer := TSessionRenderer.Create;
  FState := TuiStateInit;
  FModel.SetFadeEnabled(FState.AnimationsEnabled);
  FEditor := TInputEditor.NewWithMaxLines(6)
    .WithTextStyle(StyleFgBg(FTheme.Text, FTheme.Surface))
    .WithPlaceholder('输入消息，Enter 发送 · Shift+Enter 换行')
    .WithPlaceholderStyle(StyleFgBg(FTheme.Dim, FTheme.Surface))
    as IInputEditor;
  { S45d 抽屉控制器：注入 reducer 状态指针 / 主题 / 复制提示窄口（三者均
    不转移所有权）；条目镜像、两个子模态、预览缓存与重命名单行编辑器的
    装配初值都在它自己的构造里。 }
  FPickerCtl := TPickerCtl.Create(@FState, FTheme, @SetCopyHint);
  { UX §1.1/§1.3 时钟装配初值（单源见 session.state Init）。 }
  SessionClockInit(FClock);
  { t13w：arm + stash 记录初值（单源见 escarm Init；会话自持瞬态）。 }
  SessionEscArmInit(FEscArm);
  { S19/刀 45 视口装配初值（单源见 session.state Init）。 }
  SessionViewportInit(FViewport);
  FKeybinds := SessionViewDefaultKeybinds;
  { T4.5：命令目录单源 = 既有 slash 注册表（不造第二套命令表）。 }
  FCommandReg := SlashRegistryInit;
  { T6.3 B2：把 3 个编辑器 LSP 命令注册进**既有** TSlashRegistry（单源，
    不造第二套目录）。名字为 /editor.* 前缀，keyroute 会据此绕开 SlashPush，
    直接派发 efEditorLspCommand——编辑器动作与 agent slash 命令解耦。 }
  { T6.3 B2：装配级纯函数（与门测共用），把 3 个编辑器 LSP 命令注册进
    **既有** TSlashRegistry 并返回活动目录。零第二套注册表。 }
  FCommands := TuiCommandCatalogueWithEditor(FCommandReg);
  FImagePixels := False;
  FScrollCtrl := TSessionScrollCtrl.Create;
  { S45c 左树控制器：注入 reducer 状态指针 / 主题 / 滚动控制器（三者均
    不转移所有权）；树内滚动条初值与命中面初值（显式落 -1，不靠零填充）
    在它自己的构造里。 }
  FTreeCtl := TTreeCtl.Create(@FState, FTheme, FScrollCtrl);
  { FM-A 右栏文件窗控制器：注入主题（三者均不转移所有权）；
    数据由 SetFilePaneEntries 注入，改过滤串只从源重算。 }
  FFilePaneCtl := TFilePaneCtl.Create(FTheme);
  { E2-T1 编辑页控制器：注入主题（不转移所有权）；态机随控制器同生共灭，
    文本由 loop 经窄口读回后经 EditorOpen 注入。E3-T5 注入唯一系统复制
    出口（会话自身方法，绑定本实例）——编辑页 Ctrl+C/X 只经此发射。 }
  FEditorCtl := TEditorPageCtl.Create(FTheme);
  FEditorOpts := EditorOptionsDefault;   { R998：与页控构造默认逐字段一致 }
  FEditorCtl.SetCopyHook(@CopyToClipboard);
  { T4.3：注入唯一系统剪贴板读出口（与写出口对称）；nil = 门测裸面 /
    回退 core 内建 FClipboard。 }
  FEditorCtl.SetPasteReadHook(@ReadSystemClipboardText);
  { S45e 指针控制器：注入 reducer 状态指针 / 只读投影源 / 渲染器 / 视口 /
    滚动控制器 / 左树派发口 / nav 环与主列左缘两个借用指针，以及五条跨
    关注点窄口（视口首行查询 / 根头点击 / 复制发射 / tick 跃迁 / 滚动
    时间基准）——全部不转移所有权，本类只留 public 形状与转发。 }
  FPointerCtl := TPointerCtl.Create(@FState, FModel, FRenderer, @FViewport,
    FScrollCtrl, FTreeCtl, @FNav, @FMainX, @ViewRow0, @ModalActionAtRow,
    @CopyToClipboard, @JumpToRootPos, @ScrollNowSec);
  { S45f 节点模态控制器：注入 reducer 状态指针 / 响应树指针（SetSnapshot
    每帧整体重投影，按指针借）/ 只读投影源 / 渲染器 / 主题 / 视口指针 /
    主列左缘指针，以及八条跨关注点窄口（视口首行查询 / 首行块索引 / 装配
    派发 / 裸 reducer 派发 / 复制发射 / 整图折叠 / 根块折叠）——全部不转移
    所有权。两条派发口必须分开：动作派发交回的那条若接装配派发，会经
    @MsgModalCb 回到本单元成无限递归。模态缓存与命中 latch 两件派生态
    在它自己的构造里初始化。 }
  FNodeModalCtl := TNodeModalCtl.Create(@FState, @FTree, FModel, FRenderer,
    FTheme, @FViewport, @FMainX, @ViewRow0, @BlockIndexAtRow0, @ApplyMsg,
    @DispatchCb, @CopyToClipboard, @ToggleMermaidFold, @FoldRoot);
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
  { S45g 三个控制器构造（各自的自持态初值在它自己的构造里）。 }
  FCompletionCtl := TCompletionCtl.Create(@FState, FEditor, FTheme,
    @SyncComposerFromEditor);
  FReviewCtl := TReviewCtl.Create(@FState, FTheme, @ReviewQueryCb,
    @ApplyMsg, @FReviewSessionAccept, @FOnReviewRestore);
  { M-memo 备忘录控制器：只取主题值；home/key 后注入，开合自持不借状态。 }
  FMemoCtl := TMemoCtl.Create(FTheme);
  { S45h 四个控制器构造（各自的自持态初值在它自己的构造里；注入面全是
    借用——状态/响应树/跟随锚点/时钟/倒计时/note 五处字段地址，四条跨
    关注点窄口：视口首行块索引 / reducer 派发 / 补全面板关闭 / 复制 hint
    投影，外加两个谓词窄口：滚动条拖拽中 / 工作台启用）。**顺序有约束**：
    状态条控制器要拿 @FSubviewCtl.WorkbenchActive 与 @FClipOpCtl.HintProj
    两个方法指针，故这两个控制器必须先于它构造。 }
  FClipOpCtl := TClipOpCtl.Create(@FCopySink, @GetNowSeconds);
  FSubviewCtl := TSubviewCtl.Create(@FState, FTheme, @FTodoSel);
  FFoldCtl := TFoldCtl.Create(@FState, @FTree, FRenderer, @FFollow,
    @BlockIndexAtRow0, @ApplyMsg);
  { t13q：新增剪贴板写出口与瞬态提示窄口。两者都是 **TuiSession 自身**的方法
    指针（不是控制器之间的互注入），故不存在「构造顺序被方法指针绑架」那条
    坑（FPC 的 @Obj.Method 在求值那刻绑死 Self，只对**别的对象**成立）。 }
  FPasteCtl := TPasteCtl.Create(@FState, FEditor, @FCompletionCtl.ClosePanel,
    @CopyToClipboard, @SetCopyHint);
  FStatusBarCtl := TStatusBarCtl.Create(@FState, @FStatusRunner, FTheme,
    @FClock, @FRetry, @FRetryNote, @FPointerCtl.ScrollDragging,
    @FSubviewCtl.WorkbenchActive, @FClipOpCtl.HintProj, @EscHintProj,
    @FollowStateProj);
  { S45i 键路编排控制器：注入面全是借用——六处字段地址（状态 / 拒因框 /
    todo 选区 / 响应树 / 视口 / 键位表）+ 编辑器接口 + 六个已拆控制器实例
    + 两条窄口（reducer 派发 / 根位置跳转）。**顺序有约束**：它引用 S45c–S45h
    的六个控制器，故必须排在它们之后。 }
  { S45l 导航环控制器：零自持态，构造不注入（借用面每次调用时按记录
    传入），故排在依赖 @JumpToRootPos 的两个控制器之后。 }
  FNavRingCtl := TNavRingCtl.Create;
  { S45l 帧段控制器：零自持态，构造不注入（借用面每次调用时按记录传入），
    排在依赖 @JumpToRootPos 的两个控制器之后只是因为同批新增。 }
  FFrameCtl := TFrameCtl.Create;
  { S45o 流式尾控制器：零自持态、构造不注入（借用面每次调用时按记录传入）。 }
  FStreamCtl := TStreamCtl.Create;
  FKeyRouteCtl := TKeyRouteCtl.Create(@FState, @FConfirm, @FTodoSel, @FTree,
    @FViewport, @FKeybinds, FCommands, FEditor, FCompletionCtl, FNodeModalCtl,
    FReviewCtl, @MemoKeyCb, FPickerCtl, FTreeCtl, FPasteCtl,
    FPointerCtl.SelectionP, @FEscArm, @ApplyMsg,
    @JumpToRootPos, @GetNowSeconds);
  { K65/K66/t16 流式装配初值（单源见 session.state Init）。 }
  SessionStreamInit(FStream);
  { D3 导航环装配初值（单源见 session.state Init）。 }
  SessionNavInit(FNav);
end;

destructor TuiSession.Destroy;
begin
  FStatusRunner.Free;
  FStatusBarCtl.Free;
  FNavRingCtl.Free;
  FFrameCtl.Free;
  FStreamCtl.Free;
  FKeyRouteCtl.Free;
  FPasteCtl.Free;
  FFoldCtl.Free;
  FSubviewCtl.Free;
  FClipOpCtl.Free;
  FMemoCtl.Free;
  FReviewCtl.Free;
  FCompletionCtl.Free;
  FNodeModalCtl.Free;
  FPointerCtl.Free;
  FPickerCtl.Free;
  FTreeCtl.Free;
  FFilePaneCtl.Free;
  FEditorCtl.Free;
  FScrollCtrl.Free;
  FRenderer.Free;
  FModel.Free;
  inherited Destroy;
end;

{ t17a 状态核委托（实现见 code888.tui.session.state；流式装配值语义零堆）。 }




{ COMPAT：t16 旧守卫别名薄转 Guard 面（一版过渡，REMOVAL_IN t18b 移除）。 }




procedure TuiSession.SetSnapshot(const ASnap: TSessionSnapshot);
begin
  FSessionId := ASnap.Id;
  { P3-bptui：快照消息留存（断点调用选择器候选派生源；引用换出整代；
    快跳路径亦换装——候选须与屏上同代，否则 picker 指旧调用）。 }
  FMsgs := Copy(ASnap.Messages, 0, Length(ASnap.Messages));
  { R-B7：失败 banner 随每次快照重算（早于快跳早退，保证不滞后）。
    状态栏直读、无 TTL、不随视口滚动——真人跨 turn 仍看得到。 }
  FState.FailureNote := TuiFailureBannerText(ASnap);
  { SESSION-TREE 左树：当前会话 Id 落账（Loaded 判据 + Enter 恢复 no-op；
    快照换装即更新，早于快跳早退）。 }
  FTreeCtl.SetCurrentId(ASnap.Id);
  { F-series Wave 3c: 全局搜索跨会话跳转：当前会话 Id 落账（选中自身空转）。 }
  FNodeModalCtl.SetCurrentSessionId(ASnap.Id);
  { M-memo 会话备注来源：快照换装即更新（归属仍是项目桶，仅备注+筛判据；
    快跳即同会话，重复落账无害，早于快跳早退双路径覆盖）。 }
  if FMemoCtl <> nil then
    FMemoCtl.SetMemoSession(ASnap.Id);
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
  FStreamCtl.Remember(StreamParams, ASnap);
  Inc(FStream.Full);
end;

{ K65/K66 流式渐进：注入即重投影（model 尾块），不动滚动视图——
  用户 turn 进行中上滚查看历史不被逐字上屏打断；双通道同长即稳态跳过
  t16 tick 增量：O(1)长判变（等长直接返回，无全串比对；流式只增不改，
  同长改写由下次变长或快照带回）+ stable-prefix（史稳）+ 世代守卫；
  快路径经投影内部分支走末块增量（免历史全量重排/树重建/视图复位），
  单测钉增量/全量一致 }
procedure TuiSession.UpdateStreamingTail(const AThink, AText: string);
begin
  FStreamCtl.Tail(StreamParams, AThink, AText);
end;

function TuiSession.StreamTailActive: Boolean;
begin
  Result := FStreamCtl.IsActive(FStream);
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

function TuiSession.AutoScrollActive: Boolean;
begin
  { T4.2：编辑页与消息/scrollback 选区自滚各自装订、由鼠标落点互斥；
    两路任一活跃都必须进 16ms 档，否则边缘拖动会掉到空闲节拍。 }
  Result := FEditorCtl.AutoScrollActive or FPointerCtl.AutoScrollActive;
end;

function TuiSession.TickAutoScroll: Boolean;
begin
  { 同一 tick 单源：先推进编辑页（若装订），再推进消息面；两者互斥，
    合并结果供 loop 求重渲。方向/速度只读不回写在各自 owner 内。 }
  Result := FEditorCtl.TickAutoScroll;
  if FPointerCtl.TickAutoScroll then
    Result := True;
end;

function TuiSession.ViewRow0(AHeight: Integer): Int64;
begin
  { 单源见 session.view（Row0 纯函数；与旧内联一致）。 }
  Result := SessionViewRow0(FModel.TotalRows, FFollow.ChromeRows,
    FFollow.Slack, AHeight, FState.View);
end;

function TuiSession.ScrollNowSec: Double;
begin
  { 刀 20：滚动输入流时间注入——动画开启传渲染时钟（进流分帧）；
    关闭 → -1 立即模式（滚动瞬移，对齐历史语义）。 }
  Result := -1;
  if FState.AnimationsEnabled then
    Result := FClock.NowSec;
end;

{ 视口首行所在块索引（滚动焦点 Enter 展开/收起用；-1 = 无） }
function TuiSession.BlockIndexAtRow0: Integer;
begin
  Result := FPointerCtl.BlockIndexAtRow0;
end;

{ 视口坐标 → 全局逻辑位置（AX/AY 为滚动区视口内 0-based）。
  刀 49：返回 Boolean——TPosition 字段为 Word，旧 -1 哨兵回绕 65535 使
  调用方 `LP.Y < 0` 恒假（死检查）；下游行界守卫虽 containment，但
  不变量先行（编译 range-check 警告随之消失）。与 LocateViewPos 同风格。 }
function TuiSession.MouseToLogical(AX, AY: Integer;
  out APos: TPosition): Boolean;
begin
  Result := FPointerCtl.MouseToLogical(AX, AY, APos);
end;

{ 当前选区复制文本（逻辑行范围逐行取；行间 #10；空选区 ''） }
function TuiSession.SelectedText: string;
begin
  Result := FPointerCtl.SelectedText;
end;









function TuiSession.ApplyMouse(AKind: TMouseEventKind;
  AButton: TMouseButton; AX, AY: Integer; ANowMs: Int64;
  const AModifiers: TKeyModifiers): Boolean;
var
  Fx: array[0..3] of TTuiEffect;
begin
  { T-34：`tui.mouse=false` 时鼠标事件整体失活（含解 arm——配置关即
    「这个入口不存在」，不是「处理一半」）。 }
  if not FState.MouseEnabled then
    Exit(False);
  { t13w：任何鼠标交互解 arm（与他键清同形；过期不清自有判据兜）。 }
  SessionEscArmDisarm(FEscArm);
  { R-B67：模态在场时滚轮归模态——不得穿透去滚背后滚动区。
    真机取证：模态开着滚轮向上，背后从 step-23 滚到 step-20、模态纹丝不动。
    四仓对照：codex `owned_transcript.rs:328-333`（has_modal 时
    ScrollUp/Down 仍算 modal_transcript_mouse）、grok `viewer.rs:1179`
    （viewer.handle_scroll(-3)）、opencode/dsh 的 overscroll containment。
    代价：模态开着时左树滚轮也让位——模态是独占层，键路本就如此。 }
  if (FState.Modal.Root <> '') and (AKind in [mkScrollUp, mkScrollDown]) then
  begin
    if AKind = mkScrollUp then
      FNodeModalCtl.ScrollWheel(-1)
    else
      FNodeModalCtl.ScrollWheel(1);
    Exit(True);
  end;
  { R-B68：同上（非 effect 入口；派发结果丢弃，与既有 Fx 局部量同形）。 }
  if FNodeModalCtl.BoxClick(AKind, FSessionHome, FWorkspaceKeyMemo, AX, AY, Fx) then
    Exit(True);
  { E2-T1/E3-T5：编辑页在场即占右栏整块——带内鼠标归编辑页（点击落
    caret / 拖拽选区 / 滚轮页滚，E3-T5 接线）；编辑页带外但文件窗带内
    只吞不动作（焦点保留、Esc 回树页后键盘仍在）。带外照旧（主列选区/
    滚动与编辑页正交）。 }
  if FEditorCtl.Active then
  begin
    if FEditorCtl.ApplyMouse(AKind, AButton, AX, AY, ANowMs, AModifiers) then
      Exit(True);
    if (FFilePaneCtl <> nil) and FFilePaneCtl.MouseAt(FilePaneOverlays, AX, AY) then
      Exit(False);
  end
  else
  begin
    { FM-I：右栏带优先（栏内整体归文件窗；栏外单击失焦，其余穿透）。 }
    if (FFilePaneCtl <> nil) and FFilePaneCtl.MouseAt(FilePaneOverlays, AX, AY) then
      Exit(FFilePaneCtl.ApplyMouse(AKind, AButton, AX, AY));
    if (AKind = mkDown) and (FFilePaneCtl <> nil) then
      FFilePaneCtl.Blur;
  end;
  Result := FPointerCtl.ApplyEffect(AKind, AButton, AX, AY, ANowMs,
    TreeOverlays, Fx);
end;

{ 鼠标入口（effect 版）：先按最近一帧左树 rect 判带——带内事件整体归树
  （滚轮不再滚消息、点击不落消息面，锚 grok PaneAreas::hit_test 的按带
  分轨）；带外照旧走消息面装配（nav tick / 滚动条 / 选区 / 模态五回调）。 }
function TuiSession.ApplyMouseEffect(AKind: TMouseEventKind;
  AButton: TMouseButton; AX, AY: Integer; ANowMs: Int64;
  out AEffects: array of TTuiEffect;
  const AModifiers: TKeyModifiers): Boolean;
begin
  { T-34：同 ApplyMouse——配置关即整入口失活。 }
  if not FState.MouseEnabled then
    Exit(False);
  { t13w：同上，effect 版入口同样解 arm。 }
  SessionEscArmDisarm(FEscArm);
  { R-B67：模态在场时滚轮归模态——不得穿透去滚背后滚动区。
    真机取证：模态开着滚轮向上，背后从 step-23 滚到 step-20、模态纹丝不动。
    四仓对照：codex `owned_transcript.rs:328-333`（has_modal 时
    ScrollUp/Down 仍算 modal_transcript_mouse）、grok `viewer.rs:1179`
    （viewer.handle_scroll(-3)）、opencode/dsh 的 overscroll containment。
    代价：模态开着时左树滚轮也让位——模态是独占层，键路本就如此。 }
  if (FState.Modal.Root <> '') and (AKind in [mkScrollUp, mkScrollDown]) then
  begin
    if AKind = mkScrollUp then
      FNodeModalCtl.ScrollWheel(-1)
    else
      FNodeModalCtl.ScrollWheel(1);
    Exit(True);
  end;
  { R-B68：模态盒内点击归模态——`ActionAtRow` 只映射滚动区内容，不认模态盒；
    不拦就会点动作栏无反应、点正文选中/折叠/切换背后的块。 }
  if FNodeModalCtl.BoxClick(AKind, FSessionHome, FWorkspaceKeyMemo, AX, AY, AEffects) then
    Exit(True);
  { E2-T1/E3-T5：编辑页在场同 ApplyMouse（带内归编辑页：落点/拖拽/滚轮
    直接改文件态机，effect 面零新 effect）。 }
  if FEditorCtl.Active then
  begin
    if FEditorCtl.ApplyMouse(AKind, AButton, AX, AY, ANowMs, AModifiers) then
      Exit(True);
    if (FFilePaneCtl <> nil) and FFilePaneCtl.MouseAt(FilePaneOverlays, AX, AY) then
      Exit(False);
  end
  else
  begin
    { FM-I：右栏带优先（同 ApplyMouse；effect 版经同一控制器只读零 effect）。 }
    if (FFilePaneCtl <> nil) and FFilePaneCtl.MouseAt(FilePaneOverlays, AX, AY) then
      Exit(FFilePaneCtl.ApplyMouse(AKind, AButton, AX, AY));
    if (AKind = mkDown) and (FFilePaneCtl <> nil) then
      FFilePaneCtl.Blur;
  end;
  Result := FPointerCtl.ApplyEffect(AKind, AButton, AX, AY, ANowMs,
    TreeOverlays, AEffects);
end;

{ S45c 左树窄口转发：命中/滚动/hover/带 rect 全在 TTreeCtl；本类只保
  public 形状（loop、launch 与门测在用），实现一行转发。 }
function TuiSession.TreeHoverHit: TTreeHit;
begin
  Result := FTreeCtl.HoverHit;
end;

function TuiSession.TreeBandRect: TRect;
begin
  Result := FTreeCtl.BandRect;
end;

function TuiSession.TreeTopRow: Integer;
begin
  Result := FTreeCtl.TopRow;
end;

function TuiSession.TreeSearchActive: Boolean;
begin
  Result := FTreeCtl.SearchActive;
end;

function TuiSession.TreeScrollbarTrack: TRect;
begin
  Result := FTreeCtl.ScrollbarTrack;
end;

function TuiSession.TreeScrollRegion(out ARegion: TSessionScrollRegion): Boolean;
begin
  Result := FTreeCtl.ScrollRegion(ARegion);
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
  Result := FPointerCtl.HoverHit(AX, AY, ALinkIdx, ANodeIdx);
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
  FPointerCtl.ApplyHoverHighlight(ABuf, ALayout);
end;

{ 刀 45：剥掉「上次实际加亮的按钮行」的 BOLD+UNDERLINED（FHover.BtnRow
  记账）。行可能已滚动/内容变化：仅当该视口行仍定位到 affordance 行才剥
  （防把按钮文本覆写到任意行——内容已变的行由文本键行缓存失效自然重绘，
  无需剥）。剥后清记账（-1）。 }
procedure TuiSession.StripHoverButton(ABuf: TBuffer;
  const ALayout: TSessionLayout);
begin
  FPointerCtl.StripHoverButton(ABuf, ALayout);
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
  FPointerCtl.ApplyNodeHoverHighlight(ABuf, ALayout);
end;

{ 刀 44：视口坐标 → 块 + 块内逻辑行 + 列（ModalActionAtRow/hover 共用
  单源映射）。AX/AY = 视口相对坐标（0 = 滚动区首行）——入口换算见
  ApplyMouse（刀 45 收口 tall 模式 TopPad 偏移，全管线统一视口系）。 }
function TuiSession.LocateViewPos(AX, AY: Integer; out ABlock,
  ALocal, ACol: Integer): Boolean;
begin
  Result := FPointerCtl.LocatePos(AX, AY, ABlock, ALocal, ACol);
end;

function TuiSession.HoverTarget: THoverTarget;
begin
  Result := THoverTarget(FPointerCtl.HoverTargetOrd);
end;

function TuiSession.HoverViewRow: Integer;
begin
  Result := FPointerCtl.HoverY;
end;

function TuiSession.HoverViewCol: Integer;
begin
  Result := FPointerCtl.HoverX;
end;

{ 刀 46：hover 位置 → buffer 绝对行/列（loop 传给 scan 画链接 hover 样式）。
  无 hover（从未 mkMoved）→ -1/-1；FHover.Y 为视口坐标，加 FViewport.Top 得
  buffer 行；列无横向偏移。 }
function TuiSession.HoverBufferRow: Integer;
begin
  Result := FPointerCtl.HoverBufferRow;
end;

function TuiSession.HoverBufferCol: Integer;
begin
  Result := FPointerCtl.HoverBufferCol;
end;

{ 刀 46：注入上一帧链接 span（loop 每次 scan 后调用；事件时链接命中判定）。
  数组赋值 = 引用共享（loop 下次 SetLength 会 copy-on-write，无并发写）。 }
procedure TuiSession.SetLinkSpans(const ASpans: TTuiLinkOverlay);
begin
  FPointerCtl.SetLinkSpans(ASpans);
end;

{ S21 主区滚动条槽位 rect（可滚时才有意义；Render 每帧记录） }
function TuiSession.ScrollbarTrack: TRect;
begin
  Result := FPointerCtl.Track;
end;

{ S21 槽位命中判定：滚动条活动且点击在槽位列内（AX/AY = 视口坐标，
  与鼠标管线同系——刀 45）。谓词单源见 scroll 切面（TrackHit 纯函数）。 }
function TuiSession.ScrollTrackAt(AX, AY: Integer): Boolean;
begin
  Result := FPointerCtl.TrackHit(AX, AY);
end;

{ S21 拖拽映射：OffsetFromDragY → smFixed }
procedure TuiSession.ApplyScrollDrag(AX, AY: Integer);
begin
  FPointerCtl.ApplyScrollDrag(AX, AY);
end;

{ 切换视口首行块的折叠状态（S12 展开交互入口） }
function TuiSession.ToggleFoldAtRow0: Boolean;
begin
  Result := FFoldCtl.ToggleFoldAtRow0;
end;

function TuiSession.SubtreeLastBlock(ARoot: Integer): Integer;
begin
  Result := FFoldCtl.SubtreeLastBlock(ARoot);
end;

function TuiSession.RootIdAtRow0: string;
begin
  Result := FFoldCtl.RootIdAtRow0;
end;

function TuiSession.FoldRoot(AId: string): Boolean;
begin
  Result := FFoldCtl.FoldRoot(AId);
end;

{ S41 折叠持久化投影：拷贝 FoldTree（返回新数组；调用方修改不影响 State） }
function TuiSession.FoldTreeIds: TSessionRootIds;
begin
  Result := FFoldCtl.FoldTreeIds;
end;

{ S41 折叠恢复：替换语义（非合并）——按当前树过滤陈旧 Id 后整体落回；
  空输入/全陈旧 → 清空（/new 换绑后旧会话折叠不再残留） }
procedure TuiSession.RestoreFoldIds(const AIds: array of string);
begin
  FFoldCtl.RestoreFoldIds(AIds);
end;

function TuiSession.ModalOpenRoot(AId: string): Boolean;
begin
  Result := FNodeModalCtl.ModalOpenRoot(AId);
end;

function TuiSession.ModalSel: Integer;
begin
  Result := FNodeModalCtl.ModalSel;
end;

{ 模态子树节点数（测试/渲染用） }
function TuiSession.ModalNodes: Integer;
begin
  Result := FNodeModalCtl.ModalNodes;
end;

{ 单击定位（AX/AY = 视口坐标）：mermaid affordance [Copy Source] →
  复制该图源码；根块 → 折叠摘要行展开 / 其余打开模态 }
function TuiSession.ClickRootCb(ABlock: Integer): Integer;
begin
  Result := FNodeModalCtl.ClickRoot(ABlock);
end;

function TuiSession.ClickRootIdCb(ARoot: Integer): string;
begin
  Result := FNodeModalCtl.ClickRootId(ARoot);
end;

function TuiSession.ClickFoldedCb(const AId: string): Boolean;
begin
  Result := FNodeModalCtl.ClickFolded(AId);
end;

procedure TuiSession.ModalActionAtRow(AX, AY: Integer);
begin
  FNodeModalCtl.ActionAtRow(AX, AY);
end;

procedure TuiSession.UpdateStatus(const AInfo: TTuiStatusInfo);
begin
  FStatusBarCtl.UpdateStatus(AInfo);
end;

{ 刀 40：状态行设置注入（launch 于 config 读键后调用；渲染消费）。
  K102：落 AState（reducer /status 直改同源）
  K108：+ padding 0..16 钳制（锚 grok MAX_PADDING_PER_SIDE） }
procedure TuiSession.ApplyStatusLine(const AMode: TStatusLineMode;
  const AItems: TStatusLineItemArray; APadding: Integer);
begin
  FStatusBarCtl.ApplyStatusLine(AMode, AItems, APadding);
end;

function TuiSession.StatusLineMode: TStatusLineMode;
begin
  Result := FStatusBarCtl.StatusLineMode;
end;

function TuiSession.StatusLineItems: TStatusLineItemArray;
begin
  Result := FStatusBarCtl.StatusLineItems;
end;

{ K103：外进程 command 段 runner 接线 — launch 注入 Configure，loop 泵，
  ConsumeDisplay 变更才 Apply（空跳过渲染单点已在 TuiStatusLineItems case 分支；
  slmOff / 无 slCommand 隐藏≠继续烧进程由活性门保证）。 }

procedure TuiSession.ConfigureStatusCommand(const ACmd, ARoot: string;
  AIntervalSec: Integer);
begin
  FStatusBarCtl.ConfigureStatusCommand(ACmd, ARoot, AIntervalSec);
end;

procedure TuiSession.UpdateViewport(ACols, ARows: Integer);
begin
  FStatusBarCtl.UpdateViewport(ACols, ARows);
end;

procedure TuiSession.ApplyStatusCommandOutput(const AText: string);
begin
  FStatusBarCtl.ApplyStatusCommandOutput(AText);
end;

function TuiSession.PumpStatusCommand(ANowSec: Double): Boolean;
begin
  Result := FStatusBarCtl.PumpStatusCommand(ANowSec);
end;

procedure TuiSession.RequestStatusRefresh;
begin
  FStatusBarCtl.RequestStatusRefresh;
end;

procedure TuiSession.UpdateSide(const AExt: TTuiSideExt);
begin
  FState.Side := AExt;
end;

{ P3-panel row5：断点面板回填实现（只写 Side.Breakpoints/Capped；
  与 UpdateSide 同一快照分支同 tick，不同字段正交不覆盖）。 }
procedure TuiSession.UpdateBreakpoints(const ARows: TBreakpointPanelRowArray;
  ACapped: Boolean);
begin
  FState.Side.Breakpoints := ARows;
  FState.Side.BreakpointCapped := ACapped;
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
  FCompletionCtl.ClosePanel;
end;

procedure TuiSession.RenderRecentPicker(ABuf: TBuffer;
  const ALayout: TSessionLayout);
begin
  FPickerCtl.Render(ABuf, ALayout);
end;

{ Wave 4 刀 13：变更复核 overlay + transcript 预览装配 }

procedure TuiSession.SetSessionHome(const AHome: string);
begin
  FSessionHome := AHome;
  FPickerCtl.InvalidatePreview;
  if FMemoCtl <> nil then
    FMemoCtl.SetMemoHome(FSessionHome, FWorkspaceKeyMemo);
end;

procedure TuiSession.SetProjectPendingNote(const ANote: string);
begin
  FState.ProjectNote := ANote;
end;

procedure TuiSession.SetWorkRoot(const ARoot: string);
begin
  FWorkRoot := ARoot;
  { F-series Wave 3f: 工作区键编码与 memo 同源（EncodeWorkspaceKey；
    空根即空键，保持回退全量扫语义）。 }
  if FKeyRouteCtl <> nil then
    if ARoot = '' then
      FKeyRouteCtl.SetWorkspaceKey('')
    else
      FKeyRouteCtl.SetWorkspaceKey(code888.session.EncodeWorkspaceKey(ARoot));
end;

{ M-memo：工作区编码键注入（loop 经 EncodeWorkspaceKey 换算后注入；
  memo 桶用此键，不自行编码） }
procedure TuiSession.SetMemoHome(const AHome, AKey: string);
begin
  FWorkspaceKeyMemo := AKey;
  if FMemoCtl <> nil then
    FMemoCtl.SetMemoHome(AHome, AKey);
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
  Result := FPickerCtl.SelectedId;
end;

procedure TuiSession.RefreshTranscriptPreview;
begin
  FPickerCtl.RefreshPreview(FSessionHome);
end;

function TuiSession.RecentPreviewRows: TStringArray;
begin
  Result := FPickerCtl.PreviewRows;
end;

function TuiSession.ReviewOpen: Boolean;
begin
  Result := FReviewCtl.IsOpen;
end;

function TuiSession.ReviewRowCount: Integer;
begin
  Result := FReviewCtl.RowCount;
end;

procedure TuiSession.OpenReviewDiff;
begin
  FReviewCtl.OpenDiff;
  { FM-H：复核打开附带刷新变更页（同一次差异查询语义，调用方各取所需）。 }
  RefreshChanges;
end;

procedure TuiSession.CloseReview;
begin
  FReviewCtl.Close;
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
  FReviewCtl.Close;
end;

function TuiSession.ApplyReviewDecision(out AEffects: array of TTuiEffect): Integer;
begin
  Result := FReviewCtl.ApplyDecision(AEffects);
end;

function TuiSession.ReviewKeyEvent(AKey: TReviewKey;
  out AEffects: array of TTuiEffect): Integer;
begin
  Result := FReviewCtl.KeyEvent(AKey, AEffects);
end;

procedure TuiSession.RenderReviewOverlay(ABuf: TBuffer;
  const ALayout: TSessionLayout);
begin
  FReviewCtl.RenderOverlay(ABuf, ALayout);
end;

function TuiSession.MemoOpen: Boolean;
begin
  Result := (FMemoCtl <> nil) and FMemoCtl.IsOpen;
end;

function TuiSession.MemoRowCount: Integer;
begin
  if FMemoCtl = nil then
    Exit(0);
  Result := FMemoCtl.RowCount;
end;

procedure TuiSession.OpenMemo;
begin
  if FMemoCtl = nil then
    Exit;
  FMemoCtl.SetMemoHome(FSessionHome, FWorkspaceKeyMemo);
  FMemoCtl.OpenMemo;
end;

procedure TuiSession.CloseMemo;
begin
  if FMemoCtl = nil then
    Exit;
  FMemoCtl.Close;
end;

function TuiSession.MemoKeyEvent(const AEv: TKeyEvent;
  out AEffects: array of TTuiEffect; out AHandled: Boolean): Integer;
begin
  Result := 0;
  AHandled := False;
  if FMemoCtl = nil then
    Exit;
  Result := FMemoCtl.KeyEvent(AEv, AEffects, AHandled);
end;

procedure TuiSession.RenderMemoOverlay(ABuf: TBuffer;
  const ALayout: TSessionLayout);
begin
  if FMemoCtl = nil then
    Exit;
  FMemoCtl.RenderOverlay(ABuf, ALayout);
end;

procedure TuiSession.SetMemoSession(const ASessionId: string);
begin
  if FMemoCtl = nil then
    Exit;
  FMemoCtl.SetMemoSession(ASessionId);
end;

function TuiSession.MemoSessionId: string;
begin
  if FMemoCtl = nil then
    Exit('');
  Result := FMemoCtl.MemoSessionId;
end;

function TuiSession.MemoSessionOnly: Boolean;
begin
  if FMemoCtl = nil then
    Exit(False);
  Result := FMemoCtl.MemoSessionOnly;
end;

{ S33：自动补全面板（composer 上方；样式同 picker；候选行 = 文本+Detail；单源 CODE888_TUI_PICKER_COMPLETE_MAX） }
procedure TuiSession.RenderCompletion(ABuf: TBuffer;
  const ALayout: TSessionLayout);
begin
  FCompletionCtl.RenderPanel(ABuf, ALayout);
end;

procedure TuiSession.RebuildPickerLowerCache;
begin
  FPickerCtl.RebuildLowerCache;
end;

procedure TuiSession.SetRecentPicker(const AMetas: TSessionMetaArray;
  const ANow: string);
begin
  FPickerCtl.SetMetas(AMetas, ANow, FSessionHome);
end;

procedure TuiSession.SetRoster(const AMetas: TSessionMetaArray;
  const ANow: string);
begin
  FPickerCtl.SetRoster(AMetas, ANow, FSessionHome);
end;

procedure TuiSession.SetRosterUnavailable(const AReason: string);
begin
  FPickerCtl.SetRosterUnavailable(AReason);
end;

{ S26：按过滤串重建 filtered 下标映射；无匹配时 clamp 选中到 0。
  映射构造单源见 session.picker（TuiPickerFilteredIndices 纯构造）；
  本方法仅持锁执行（武装解除 + 小写列失步自愈 + 整体赋回 + 选中钳制）。 }
procedure TuiSession.RebuildPickerFilter;
begin
  FPickerCtl.RebuildFilter;
end;

{ ── SESSION-TREE 左树：注入/派生/视口/渲染（S45c 实现已下沉
   `code888.tui.session.tree`，此处只留窄口转发，public 形状不变） ── }

procedure TuiSession.RestoreTreeFold(const AKeys: TuiFoldIdArray);
begin
  FTreeCtl.RestoreFold(AKeys);
end;

procedure TuiSession.SetTreeSessions(const AMetas: TSessionMetaArray;
  const ANow: string);
begin
  FTreeCtl.SetSessions(AMetas, ANow);
end;

procedure TuiSession.RenderTree(ABuf: TBuffer;
  const ALayout: TSessionLayout);
begin
  FTreeCtl.Render(ABuf, ALayout);
end;

procedure TuiSession.TreeFollowVisible;
begin
  FTreeCtl.FollowVisible;
end;

function TuiSession.TreeVisRows: Integer;
begin
  Result := FTreeCtl.VisRows;
end;

function TuiSession.TreeVisible: Boolean;
begin
  Result := FTreeCtl.Visible;
end;

function TuiSession.DrawerIsOpen: Boolean;
begin
  Result := FTreeCtl.DrawerOpen;
end;

function TuiSession.TreeCursorProject: Integer;
begin
  Result := FTreeCtl.CursorProject;
end;

procedure TuiSession.TreeRefilter;
begin
  FTreeCtl.Refilter;
end;

function TuiSession.TreeNavPrev(out AEffects: array of TTuiEffect): Integer;
begin
  Result := FTreeCtl.NavPrev(AEffects);
end;

function TuiSession.TreeNavNext(out AEffects: array of TTuiEffect): Integer;
begin
  Result := FTreeCtl.NavNext(AEffects);
end;

function TuiSession.TreeEnterResume(out AEffects: array of TTuiEffect): Integer;
begin
  Result := FTreeCtl.EnterResume(AEffects);
end;

{ 四类浮层开合随树带命中判据下传（判据与语境分离：语境在会话私有交互态，
  判据在 TTreeCtl.MouseAt） }
function TuiSession.TreeOverlays: TTreeOverlayState;
begin
  Result.CompletionOpen := FCompletionCtl.IsOpen;
  Result.RecentOpen := FState.Recent.Open;
  Result.ModalOpen := FState.Modal.Root <> '';
  Result.ConfirmOpen := FConfirm.Open;
end;

{ 左树带命中（按最近一帧落账的树带 rect；无浮层争用才归树） }
function TuiSession.TreeMouseAt(AX, AY: Integer): Boolean;
begin
  Result := FTreeCtl.MouseAt(TreeOverlays, AX, AY);
end;

{ FM-I：文件窗浮层语境（与树带同源四判据，类型随 filepane 控制器走）。 }
function TuiSession.FilePaneOverlays: TFilePaneOverlayState;
var
  LTree: TTreeOverlayState;
begin
  LTree := TreeOverlays;
  Result.CompletionOpen := LTree.CompletionOpen;
  Result.RecentOpen := LTree.RecentOpen;
  Result.ModalOpen := LTree.ModalOpen;
  Result.ConfirmOpen := LTree.ConfirmOpen;
end;

{ 左树鼠标事件处理（带内消费：返回需重渲） }
function TuiSession.ApplyTreeMouse(AKind: TMouseEventKind; AButton: TMouseButton;
  AX, AY: Integer; out AEffects: array of TTuiEffect): Boolean;
begin
  Result := FTreeCtl.ApplyMouse(AKind, AButton, AX, AY, AEffects);
end;

{ ── 刀 62：picker 层次/滚动/删除 内部 ─────────────────────────────── }

function TuiSession.PickerNowIso: string;
begin
  Result := FPickerCtl.NowIso;
end;

function TuiSession.PickerDayNum(const ADatePart: string): Int64;
begin
  Result := FPickerCtl.DayNum(ADatePart);
end;

function TuiSession.PickerGroupOf(const AUpdatedAt: string): Integer;
begin
  Result := FPickerCtl.GroupOf(AUpdatedAt);
end;

procedure TuiSession.PickerDisplayModel(out ATotal, ASelRow: Integer);
begin
  FPickerCtl.DisplayModel(ATotal, ASelRow);
end;

procedure TuiSession.PickerEnsureVisible;
begin
  FPickerCtl.EnsureVisible;
end;

procedure TuiSession.HandlePickerDelete;
begin
  FPickerCtl.Delete;
end;

{ picker 子模态参数化单源（rename/move 守卫/映射/预填/提交前检共用）。
  目标挑选单源见 session.picker（SubmodalTarget 纯挑选；-1 = 拒）；
  本方法仅持锁执行（模式落账 + 编辑器预填）。 }
procedure TuiSession.EnterPickerSubmodal(AMove: Boolean);
begin
  FPickerCtl.EnterSubmodal(AMove);
end;

procedure TuiSession.ExitPickerSubmodal(AMove: Boolean);
begin
  FPickerCtl.ExitSubmodal(AMove);
end;

function TuiSession.PickerEditTextCommon: string;
begin
  Result := FPickerCtl.EditText;
end;

{ 提交前检单源：越界守卫/空值温和拒/同值幂等退出；True=可调回调。
  决策单源见 session.picker（SubmitOp 纯决策；idempotent 由本方法关子模态）。 }
function TuiSession.PreparePickerSubmit(AMove: Boolean;
  out ATarget: Integer; out ACur, ANew: string): Boolean;
begin
  Result := FPickerCtl.PrepareSubmit(AMove, ATarget, ACur, ANew);
end;

{ K84：进入重命名子模态——编辑器预填选中项当前题（opencode DialogPrompt
  value=session()?.title 锚）；无回调能力或无效选中忽略 }
procedure TuiSession.BeginPickerRename;
begin
  FPickerCtl.BeginRename;
end;

{ K84：提交——空题温和拒（保持输入态不闪退）；回调 True 更新列表镜像
  即时可见 + 退出；False 瞬态提示保持模式可改后重试 }
procedure TuiSession.SubmitPickerRename;
begin
  FPickerCtl.SubmitRename;
end;

{ K93：进入迁移子模态——预填选中项当前物理根（改尾即得目标域；
  opencode dialog-move-session 预填语义对应）；无能力或无效选中忽略 }
procedure TuiSession.BeginPickerMove;
begin
  FPickerCtl.BeginMove;
end;

{ K93：提交——dst 与当前 Root 相同 → 幂等温和退出零回调（域层同键幂等
  的 UI 镜像，防误删行）；空 dst 温和拒保持输入态；回调 True 行移出本桶
  镜像即时可见 + 退出；False 瞬态提示保持模式可改后重试 }
procedure TuiSession.SubmitPickerMove;
begin
  FPickerCtl.SubmitMove;
end;

{ ── S45d 抽屉桥回调与子模态探针窄口（属性读写转发） ── }
function TuiSession.GetOnPickerDelete: TDeleteSessionFn;
begin
  Result := FPickerCtl.DeleteFn;
end;

procedure TuiSession.SetOnPickerDelete(AFn: TDeleteSessionFn);
begin
  FPickerCtl.SetDeleteFn(AFn);
end;

function TuiSession.GetOnPickerRename: TPickerRenameFn;
begin
  Result := FPickerCtl.RenameFn;
end;

procedure TuiSession.SetOnPickerRename(AFn: TPickerRenameFn);
begin
  FPickerCtl.SetRenameFn(AFn);
end;

function TuiSession.GetOnPickerMove: TPickerMoveFn;
begin
  Result := FPickerCtl.MoveFn;
end;

procedure TuiSession.SetOnPickerMove(AFn: TPickerMoveFn);
begin
  FPickerCtl.SetMoveFn(AFn);
end;

function TuiSession.GetPickerRenameMode: Boolean;
begin
  Result := FPickerCtl.RenameModeActive;
end;

function TuiSession.GetPickerMoveMode: Boolean;
begin
  Result := FPickerCtl.MoveModeActive;
end;

function TuiSession.PickerRenameText: string;
begin
  Result := FPickerCtl.RenameText;
end;

function TuiSession.PickerMoveText: string;
begin
  Result := FPickerCtl.MoveText;
end;

{ S33：重建候选（无效果；供 SetCompletionDirs/Sessions 注入后重算） }
procedure TuiSession.ComputeCompletion;
begin
  FCompletionCtl.Compute;
end;

{ S33：补全选中项写回 editor（覆盖尾部 token；目录基保留） }
procedure TuiSession.ApplyCompletionSelected;
begin
  FCompletionCtl.ApplySelected;
end;

{ S33：目录条目注入（桥 ListDir 回调）→ 重建候选 }
procedure TuiSession.SetCompletionDirs(const ABase: string;
  const ADirs: TSessionCompleteDirArray; AFailed: Boolean = False);
var
  LI: Integer;
  LNames: array of string;
  LDirs: array of Boolean;
begin
  FCompletionCtl.SetDirs(ABase, ADirs);
  { FM-A/FM-D 文件窗同源注入：同一桥 ListDir 回包驱动文件窗条目
    （世代 = completion FileGeneration + 1 单调推进；判据单源栅栏；
    失败置整页失败旗，成功清旗——见 TFilePaneCtl.SetListError）。 }
  if FFilePaneCtl = nil then
    Exit;
  { E2-T1：列举基同源注入（与条目同一 efNeedDirList 回包；激活行组
    窄口路径用，桥侧按同一基解析）。 }
  FFilePaneCtl.SetBase(ABase);
  if AFailed then
  begin
    FFilePaneMounted := True;
    FFilePaneCtl.SetListError(True);
    Exit;
  end;
  System.SetLength(LNames, System.Length(ADirs));
  System.SetLength(LDirs, System.Length(ADirs));
  for LI := 0 to System.Length(ADirs) - 1 do
  begin
    LNames[LI] := ADirs[LI].Name;
    LDirs[LI] := ADirs[LI].IsDir;
  end;
  FFilePaneCtl.SetEntries(LNames, LDirs,
    FCompletionCtl.Generation + 1);
  FFilePaneMounted := True;
end;

{ S33：最近会话注入（桥 ListRecent 同源）→ 参与会话候选。
  映射单源见 complete 切面（TuiCompletionSessionEntries 纯构造）；
  本方法仅持锁执行（整体赋回 + 重算）。 }
procedure TuiSession.SetCompletionSessions(const ASessions: TSessionMetaArray);
begin
  FCompletionCtl.SetSessions(ASessions);
end;

function TuiSession.CompletionOpen: Boolean;
begin
  Result := FCompletionCtl.IsOpen;
end;

function TuiSession.CompletionCandidates: TSessionCompletionArray;
begin
  Result := FCompletionCtl.Candidates;
end;

{ 子树根定位单源见 code888.tui.session.export；本方法薄转发保门测面。 }
function TuiSession.ModalRootNode: Integer;
begin
  Result := FNodeModalCtl.RootNode;
end;

{ S39/S44 模态动作数：无失败工具 → 尾部连续隐藏「locate ✗」；根数 <2 →
  再隐「diff」（FH-D2-①：fork/xdiff 恒显；P3-bptui：breakpoint@4 恒显；
  kModalActCount=10 全显）。
  计数单源见 session.export（SessionExportActCount 纯函数）。 }
function TuiSession.ModalActCount: Integer;
begin
  Result := FNodeModalCtl.ActCount;
end;

{ S39 定位子树首个失败工具：关模态 + 滚动到失败工具块首行 }
procedure TuiSession.ModalJumpToFail(out AEffects: array of TTuiEffect);
begin
  FNodeModalCtl.JumpToFail(AEffects);
end;

{ S43 按当前查询重建命中缓存（查询/根变更后调用；无效根 → 清空）。
  命中构造单源见 session.export（SessionExportSearchHits 纯构造）；
  本方法仅持锁执行（整体赋回）。 }
procedure TuiSession.RebuildModalSearchHits;
begin
  FNodeModalCtl.RebuildSearchHits;
end;

{ S43 命中总数（缓存；测试/渲染计数） }
function TuiSession.ModalSearchCount: Integer;
begin
  Result := FNodeModalCtl.SearchCount;
end;

{ S43 命中下标拷贝（测试镜像；返回命中总数） }
function TuiSession.ModalSearchHits(out V: array of Integer): Integer;
begin
  Result := FNodeModalCtl.SearchHits(V);
end;

{ S43 选中索引 getter（测试） }
function TuiSession.ModalSearchSelIndex: Integer;
begin
  Result := FNodeModalCtl.SearchSelIndex;
end;

{ S43 搜索跳转（单键原子，同构 ModalJumpToFail）：复位搜索态 → 关模态 → 滚动到
  命中节点块首行；零命中/空查询/游标越界 → no-op（零 effect）。
  节点挑选单源见 session.export（SearchJumpNode 纯挑选；-1 = 无）。 }
procedure TuiSession.ModalSearchJump(out AEffects: array of TTuiEffect);
begin
  FNodeModalCtl.SearchJump(AEffects);
end;

{ S44 重建对比候选根 = RootIndex 剔除当前根（块序）；无有效根/至多 1 根 → 清空。
  初始选中 = 当前根在 RootIndex 中的前一根（无 → 首候选 0），并 clamp 到候选尾；
  ModalDiffSel 唯一真源是本过程（reducer 只设兜底 0）。
  纯构造单源见 session.export（SessionExportDiffCands；ApplyMsg 分支直调切面）。 }

{ S44 按候选选中算一次差异并进结果区：空候选/游标越界 → no-op 留在 picker；
  结果区记录选中回 0。差异计算单源见 session.export（整体赋回+统计落账）。 }
procedure TuiSession.RebuildDiffTarget;
begin
  FNodeModalCtl.RebuildDiffTarget;
end;

{ S44 对比跳转（同构 ModalSearchJump）：结果区选中差异步对应节点 → 复位对比态 →
  关模态 → 滚动到该节点块首行；无记录或无差异（全同）→ no-op（零 effect）。
  节点挑选单源见 session.export（DiffJumpNode 纯挑选；-1 = 无）。 }
procedure TuiSession.ModalDiffJump(out AEffects: array of TTuiEffect);
begin
  FNodeModalCtl.DiffJump(AEffects);
end;

{ S44 候选数/候选拷贝/选中 getters（测试镜像；候选个数即长度） }
function TuiSession.ModalDiffCandidateCount: Integer;
begin
  Result := FNodeModalCtl.DiffCandidateCount;
end;

function TuiSession.ModalDiffCandidates(out V: array of Integer): Integer;
begin
  Result := FNodeModalCtl.DiffCandidates(V);
end;

function TuiSession.ModalDiffSelIndex: Integer;
begin
  Result := FNodeModalCtl.DiffSelIndex;
end;

function TuiSession.ModalDiffItemCount: Integer;
begin
  Result := FNodeModalCtl.DiffItemCount;
end;

function TuiSession.ModalDiffStatsGetter: TSessionDiffStats;
begin
  Result := FNodeModalCtl.DiffStatsGetter;
end;

function TuiSession.ModalDiffResSelIndex: Integer;
begin
  Result := FNodeModalCtl.DiffResSelIndex;
end;

{ FH-D2-① fork/cross 测试镜像（键路门测断言；个数即长度）。 }
function TuiSession.ModalForkCandidateCountForTest: Integer;
begin
  Result := FNodeModalCtl.CacheForkCandCount;
end;

{ P3-bptui 断点候选测试镜像（个数即长度）。 }
function TuiSession.ModalBpCandidateCountForTest: Integer;
begin
  Result := FNodeModalCtl.CacheBpCandCount;
end;

function TuiSession.ModalCrossCandidateCountForTest: Integer;
begin
  Result := FNodeModalCtl.CacheCrossCandCount;
end;

function TuiSession.ModalCrossItemCountForTest: Integer;
begin
  Result := FNodeModalCtl.CacheCrossItemCount;
end;

{ S39 Alt+↑/↓ 根级树导航：以视口首行所在根为当前根，跳前一/后一根
  （边界不回绕；无根/越界 → 0） }
function TuiSession.NavigateRoot(ADelta: Integer;
  out AEffects: array of TTuiEffect): Integer;
begin
  Result := FNodeModalCtl.NavigateRoot(ADelta, AEffects);
end;

{ 块拼接/拷贝载荷单源见 code888.tui.session.export；本方法薄转发保门测面。 }
function TuiSession.ModalCopyPayload: AnsiString;
begin
  Result := FNodeModalCtl.CopyPayload;
end;

{ Markdown 导出载荷单源见 code888.tui.session.export；本方法薄转发保门测面。 }
function TuiSession.ModalExportPayload: AnsiString;
begin
  Result := FNodeModalCtl.ExportPayload;
end;

{ 刀 48/50/53 纯函数真源见 code888.tui.session.clipboard（外部直调切面）。 }

{ 刀 50：hint 写入——新替旧（同 grok show_toast），过期时刻单源见
  session.clipboard（装配 Write = 文本 + 时钟 + 时长单源）。 }
procedure TuiSession.SetCopyHint(const AHint: string);
begin
  FClipOpCtl.SetHint(AHint);
end;

procedure TuiSession.DoctorOpen(const ARows: TStringArray);
begin
  FState.Doctor.Rows := ARows;
  FState.Doctor.Open := True;
end;

procedure TuiSession.DoctorClose;
begin
  FState.Doctor.Open := False;
  FState.Doctor.Rows := nil;
end;

procedure TuiSession.PermReviewOpen(const ATitle: string;
  const ARows: TStringArray; const APayload: string;
  AReadOnly: Boolean = False);
begin
  FState.PermReview.Open := True;
  FState.PermReview.Title := ATitle;
  FState.PermReview.Rows := ARows;
  { R-B55：载荷就是用户看到的那批规则原文；接受时按它提交，不信索引。 }
  FState.PermReview.Payload := APayload;
  { R-B58：每次打开都从顶部开始、按用途设只读。 }
  FState.PermReview.Top := 0;
  FState.PermReview.ReadOnly := AReadOnly;
end;

procedure TuiSession.PermReviewClose;
begin
  FState.PermReview.Open := False;
  FState.PermReview.Rows := nil;
  FState.PermReview.Payload := '';
  FState.PermReview.Title := '';
  FState.PermReview.Top := 0;
  FState.PermReview.ReadOnly := False;
end;

function TuiSession.PermReviewIsOpen: Boolean;
begin
  Result := FState.PermReview.Open;
end;

function TuiSession.PermReviewPayload: string;
begin
  Result := FState.PermReview.Payload;
end;

function TuiSession.PermReviewRowsText: string;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to High(FState.PermReview.Rows) do
  begin
    if I > 0 then
      Result := Result + #10;
    Result := Result + FState.PermReview.Rows[I];
  end;
end;

function TuiSession.PermReviewTitle: string;
begin
  Result := FState.PermReview.Title;
end;

function TuiSession.DoctorIsOpen: Boolean;
begin
  Result := FState.Doctor.Open;
end;

{ P2-165：热切换唯一会话写点（loop 经 `TTuiLoop.SetTheme` 转调）。
  控件自持的 FTheme 是构造期值拷贝，必须逐个换装；渲染缓存（loop）由
  调用方 RequestRedraw 作废。composer 的文本/占位样式也随主题重算，
  否则输入区是整屏唯一还停在旧主题的表面。 }
procedure TuiSession.SetTheme(const ATheme: TSessionTheme; const AName: string);
begin
  FTheme := ATheme;
  FState.Theme.Current := AName;
  FEditor.WithTextStyle(StyleFgBg(FTheme.Text, FTheme.Surface));
  FEditor.WithPlaceholderStyle(StyleFgBg(FTheme.Dim, FTheme.Surface));
  FPickerCtl.SetTheme(FTheme);
  FTreeCtl.SetTheme(FTheme);
  FEditorCtl.SetTheme(FTheme);
  FFilePaneCtl.SetTheme(FTheme);
  FNodeModalCtl.SetTheme(FTheme);
  FCompletionCtl.SetTheme(FTheme);
  FReviewCtl.SetTheme(FTheme);
  if FMemoCtl <> nil then
    FMemoCtl.SetTheme(FTheme);
  FSubviewCtl.SetTheme(FTheme);
  FStatusBarCtl.SetTheme(FTheme);
end;

function TuiSession.GetClipboardMethod: TClipboardMethod;
begin
  Result := FClipOpCtl.Method;
end;

procedure TuiSession.SetClipboardMethod(const AValue: TClipboardMethod);
begin
  FClipOpCtl.SetMethod(AValue);
end;

function TuiSession.GetClipboardTmux: Boolean;
begin
  Result := FClipOpCtl.TmuxPassthrough;
end;

function TuiSession.GetCopyHint: string;
begin
  Result := FClipOpCtl.Hint;
end;

function TuiSession.GetRecentScrollTop: Integer;
begin
  Result := FPickerCtl.ScrollTop;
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
  { P2-169：块出生毫秒与 fade 年龄同源时钟；未接线时模型保持 -1 不淡入。 }
  FModel.SetNowMs(Round(AValue * 1000));
end;

{ t13w：arm/槽门测探针（按时钟现算；纯转发 escarm 纯面）。 }
function TuiSession.EscArmActive: Boolean;
begin
  Result := SessionEscArmActive(FEscArm, FClock.NowSec);
end;

function TuiSession.EscHasStash: Boolean;
begin
  Result := FEscArm.HasStash;
end;

{ t13w：状态条窄口投影（只读三事实；时钟现算，过期即视为未标记）。 }
procedure TuiSession.EscHintProj(out AArmed, AHasStash,
  AComposerEmpty: Boolean);
begin
  AArmed := SessionEscArmActive(FEscArm, FClock.NowSec);
  AHasStash := FEscArm.HasStash;
  AComposerEmpty := FState.Composer.Input.Text = '';
end;

{ D2 双端跟随一致性写点/投影（排队位钳零；取消 latch 由 loop 置清）。 }
procedure TuiSession.SetFollowQueue(APos: Integer; AWaitMs: Int64);
begin
  if APos <= 0 then
  begin
    FFollowQueuePos := 0;
    FFollowQueueWaitMs := 0;
  end
  else
  begin
    FFollowQueuePos := APos;
    FFollowQueueWaitMs := AWaitMs;
  end;
end;

procedure TuiSession.SetFollowStale(AStale: Boolean);
begin
  FFollowStale := AStale;
end;

procedure TuiSession.ClearFollow;
begin
  FFollowQueuePos := 0;
  FFollowQueueWaitMs := 0;
  FFollowStale := False;
end;

procedure TuiSession.NoteLocalCancel;
begin
  FCancelLocal := True;
end;

procedure TuiSession.ClearCancelNote;
begin
  FCancelLocal := False;
end;

{ P2-37 对端取消 latch 写点（跟随泵经快照 cancel{cancelled} 注入；
  与本端 latch/排队/stale/ClearFollow 全正交：ClearFollow 不清除，
  新 turn（efRunRequest）清除。） }
procedure TuiSession.NotePeerCancel;
begin
  FCancelPeer := True;
end;

procedure TuiSession.ClearPeerCancelNote;
begin
  FCancelPeer := False;
end;

procedure TuiSession.FollowStateProj(out AQueuePos: Integer;
  out AQueueWaitMs: Int64; out AStale, ACancelLocal: Boolean;
  out ACancelPeer: Boolean; out AUdsError: string);
begin
  AQueuePos := FFollowQueuePos;
  AQueueWaitMs := FFollowQueueWaitMs;
  AStale := FFollowStale;
  ACancelLocal := FCancelLocal;
  ACancelPeer := FCancelPeer;
  AUdsError := FUdsError;
end;

{ D-UDS-L1 UDS 错行写点（空串即清错，与 ClearUdsError 同效）。 }
procedure TuiSession.SetUdsError(const AErr: string);
begin
  FUdsError := AErr;
end;

procedure TuiSession.ClearUdsError;
begin
  FUdsError := '';
end;

function TuiSession.UdsError: string;
begin
  Result := FUdsError;
end;

function TuiSession.GetAnimationsEnabled: Boolean;
begin
  { t13j：单源 = reducer 的 TTuiState.AnimationsEnabled（/animations 改它，
    渲染侧直读，无镜像故无回灌 effect）。 }
  Result := FState.AnimationsEnabled;
end;

procedure TuiSession.SetAnimationsEnabled(const AValue: Boolean);
begin
  FState.AnimationsEnabled := AValue;
  { P2-169：关闭动效即不淡入（模型侧同门；帧门亦读同一开关）。 }
  FModel.SetFadeEnabled(AValue);
end;

function TuiSession.NeedsAnimationFrame: Boolean;
begin
  Result := False;
  if not FState.AnimationsEnabled then
    Exit;
  if TuiTurnActive(FState.Status.State) then
    Exit(True);
  if FModel.HasFadingBlocks then
    Exit(True);
  Result := TuiUnseenBlinkActive(FUnseen.Unseen, FUnseen.Follow,
    FUnseen.SinceSec, FClock.NowSec, FState.AnimationsEnabled);
end;

{ T-34：滚轮步长装配写点。schema 已限 1..100，这里再钳一次兜住非 CLI
  调用方（与 status_line padding 同一条「装配侧自足」纪律）。 }
procedure TuiSession.SetScrollWheelLines(AValue: Integer);
begin
  if AValue < CODE888_TUI_SCROLL_WHEEL_MIN then
    AValue := CODE888_TUI_SCROLL_WHEEL_MIN
  else if AValue > CODE888_TUI_SCROLL_WHEEL_MAX then
    AValue := CODE888_TUI_SCROLL_WHEEL_MAX;
  FState.ScrollWheelLines := AValue;
end;

{ T-34：鼠标接管开关。关时两个鼠标入口在解 arm 之前直接返回 False——
  终端侧同时不请求鼠标跟踪（launch 设 tmMouseNone），此处是第二道闸：
  终端已被外部（tmux 等）开着鼠标时也不会改动会话状态。 }
procedure TuiSession.SetMouseEnabled(AValue: Boolean);
begin
  FState.MouseEnabled := AValue;
end;

{ 刀 50：hint 过期翻转——恰到期清空并返回 True 一次（loop 置重渲）。
  语义单源见 session.clipboard（装配 Advance 复用 state 判定）。 }
function TuiSession.AdvanceCopyHint(ANowSec: Double): Boolean;
begin
  Result := FClipOpCtl.AdvanceHint(ANowSec);
end;

{ 刀 53 纯函数真源见 code888.tui.session.clipboard（外部直调切面）。 }

{ 统一复制出口：决策单源见 session.clipboard（TuiCopyDecide 三分支；
  grok ClipboardDelivery 语义）。持有者仅执行唯一副作用：
  reject → 落账取消 hint；sink → 钩子捕获 + 落账送达 hint；
  core → TClipboard 真发射 + 结果回填 hint。 }
procedure TuiSession.CopyToClipboard(const AText: string);
begin
  FClipOpCtl.Copy(AText);
end;

function TuiSession.ReadSystemClipboardText: string;
begin
  Result := ReadClipboardText;
end;

{ t13s 路由闸实现：判据单源在 session.input，事实（选区 / turn 在飞）会话
  自持——装配层只问这一句。 }
function TuiSession.GrabsCtrlCFromQuit(const AEv: TTuiCoreEvent): Boolean;
var
  LHasSel: Boolean;
begin
  { 选区事实三处取数一次合并（这三处都是本会话自持的瞬态态）：composer、
    编辑页、scrollback。任一处有选区即把 Ctrl+C 交给键阶梯（复制），不得
    在分发前被 core 的 IsQuit 提前判退出。 }
  LHasSel := FEditor.HasSelection;
  if (FEditorCtl <> nil) and FEditorCtl.HasSelection then
    LHasSel := True;
  if FPointerCtl.Selection.Active then
    LHasSel := True;
  Result := SessionCtrlCNotQuit(AEv, LHasSel,
    TuiTurnActive(FState.Status.State));
end;

{ 刀 48：剪贴板设置注入（发布层 config 消费；csAuto 探测——core Detect：
  TERM_PROGRAM/TERM 判 OSC52 支持（iTerm/kitty/alacritty/WezTerm/tmux/screen），
  否则 wl-copy/xclip/xsel/pbcopy 管道；探测失败 → cmNone 静默） }
procedure TuiSession.ApplyClipboard(const ASetting: TClipboardSetting);
begin
  FClipOpCtl.ApplyCfg(ASetting);
end;

procedure TuiSession.ApplyEditorOptions(const AOpts: TTuiEditorOptions);
begin
  FEditorOpts := AOpts;
  EditorOptionsNormalize(FEditorOpts);
  if FEditorCtl <> nil then
    FEditorCtl.SetOptions(FEditorOpts);
end;

function TuiSession.EditorOptions: TTuiEditorOptions;
begin
  Result := FEditorOpts;
end;

{ 拷贝动作内联直调 CopyToClipboard（ModalActionAtRow 两分支）；
  载荷取值器（MermaidCopyPayload/NodeCopyPayload）测试共用保留。 }

{ 刀 37：mermaid affordance 命中源码（'' = 未命中；测试/复制共用） }
function TuiSession.MermaidCopyPayload: string;
begin
  Result := FNodeModalCtl.MermaidPayload;
end;

{ 刀 47：mermaid 节点单击命中的标签（'' = 未命中；测试/复制共用） }
function TuiSession.NodeCopyPayload: string;
begin
  Result := FNodeModalCtl.NodePayload;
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
  LHandled, LOverlayFirst: Boolean;
begin
  { R882 T0.2 单一优先级：遮挡层 → 编辑页 → 文件窗 → 全局尾段。
    遮挡层（confirm/review/memo/modals/theme/picker/tree drawer/slash/
    settings/global search）在场时先吃键；未命中的键回落编辑页，再由
    全局尾段收 composer 输入。无遮挡层时编辑页仍最优先（§E1.5 键路表：
    在场即吞全部键，含 Alt+PgUp/Dn 切页、Ctrl+S/Esc 两段），行为零回归。 }
  LOverlayFirst := FKeyRouteCtl.OverlayActive(
    (FMemoCtl <> nil) and FMemoCtl.IsOpen);
  if LOverlayFirst then
  begin
    Result := FKeyRouteCtl.KeyOp(FSessionHome, AEv, AEffects, LHandled);
    if LHandled then
      Exit;
  end;
  { T4.5：chrome 键（命令面板/帮助）先于编辑页与全局映射。两处都会吞：
    ① 编辑页 fallback 表把 Ctrl+K 绑成 kill-line；② 无遮挡层时
    KeyEditorGlobal 也先问 composer 的 IInputEditor.HandleKey，Ctrl+Shift+P
    这类带修饰字符同样可能被吃（负控 B 实测：去掉本前置后首条
    「ctrl+shift+p opens palette」即红）。只前置这两个动作，
    Tab/Ctrl+C 等其余全局键仍先给编辑器。 }
  Result := FKeyRouteCtl.KeyGlobalChrome(AEv, AEffects, LHandled);
  if LHandled then
    Exit(Result);
  if FEditorCtl <> nil then
  begin
    Result := FEditorCtl.KeyOp(AEv, AEffects, LHandled);
    if LHandled then
      Exit;
  end;
  { FM-I：文件窗优先（聚焦时导航/过滤/切页/Esc；失焦穿透零回归；
    Ctrl 修饰穿透左树——判据单源见 filepane 纯面）。 }
  if FFilePaneCtl <> nil then
  begin
    Result := FFilePaneCtl.KeyOp(FilePaneOverlays, AEv, AEffects, LHandled);
    if LHandled then
      Exit;
  end;
  if LOverlayFirst then
    Result := FKeyRouteCtl.KeyGlobalTail(AEv, AEffects, LHandled)
  else
    Result := FKeyRouteCtl.KeyOp(FSessionHome, AEv, AEffects, LHandled);
end;

{ M-memo 备忘录键回调（keyroute 注入；memo 未开 = 直通） }
function TuiSession.MemoKeyCb(const AEv: TKeyEvent;
  out AEffects: array of TTuiEffect; out AHandled: Boolean): Integer;
begin
  Result := 0;
  AHandled := False;
  if FMemoCtl = nil then
    Exit;
  if not FMemoCtl.IsOpen then
    Exit;
  Result := FMemoCtl.KeyEvent(AEv, AEffects, AHandled);
end;

{ S19：editor 内容 → reducer 状态镜像（dispatch 只读 Text；slash 判定重建）。
  输入面见 code888.tui.session.input（SessionInputSyncComposer 单源；
  slash 互斥关面板留此）。 }
procedure TuiSession.SyncComposerFromEditor;
begin
  FPasteCtl.SyncComposer;
end;

function TuiSession.EditorContent: string;
begin
  Result := FPasteCtl.EditorContent;
end;

{ F-series Wave 3f: 测试探针（只读）。 }
function TuiSession.NavRingForTest: TSessionNavRing;
begin
  Result := FNav;
end;

function TuiSession.ViewportTopForTest: Integer;
begin
  Result := FViewport.Top;
end;

function TuiSession.ViewportHForTest: Integer;
begin
  Result := FViewport.H;
end;

function TuiSession.WorkspaceKeyForTest: string;
begin
  if FKeyRouteCtl = nil then
    Exit('');
  Result := FKeyRouteCtl.WorkspaceKeyForTest;
end;

procedure TuiSession.ClearComposer;
begin
  FPasteCtl.Clear;
end;

procedure TuiSession.PasteTerminalText(const AText: string);
begin
  { R27 路由单点（loop 只发「终端粘贴」事实，不判去处）：编辑页在场 → 编辑页
    （文件域帽拒绝不截断）；否则 composer 原路（cap 64K 拒绝不截断）。 }
  if FEditorCtl.Active then
    FEditorCtl.PasteText(AText)
  else
    FPasteCtl.PasteTerminalText(AText);
end;

{ 刀 58：Ctrl+V 系统剪贴板位图 → 临时文件 → `[Image #N: path]` 占位符。
  链路：ReadClipboardImageBytes（外部工具回退链/门测注入）→ 魔数判定 mime
  → GetTempDir/code888-paste/paste-N.ext（首空槽，不覆盖）→ 占位符插入。
  无图/非图/超限/落盘失败一律静默（锚 codex clipboard_paste.rs——
  剪贴板无图空失败，不抛不重试；超限提前拒，避免占位符发送时才被剥） }
procedure TuiSession.TryPasteClipboardImage;
begin
  FPasteCtl.TryPasteClipboardImage;
end;

function TuiSession.ScanLinks(var ABuf: TBuffer;
  const ATheme: TSessionTheme; const ARoot, AHome: string;
  out AOverlay: TTuiLinkOverlay): Integer;
begin
  Result := FPointerCtl.ScanLinks(ABuf, ATheme, ARoot, AHome, AOverlay);
end;

{ t17a 输入面委托（编辑三件套直达 core editor；True=已消费）。
  AText 为 Msg.Text 引用零拷；逐码点插入（多串直达同旧路）。 }

function TuiSession.DispatchCb(const AMsg: TTuiMsg;
  out AEffects: array of TTuiEffect): Integer;
begin
  Result := TuiDispatchMsg(FState, AMsg, AEffects, ScrollNowSec);
end;

function TuiSession.MsgDispatchCb(const AMsg: TTuiMsg; ANowSec: Double;
  out AEffects: array of TTuiEffect): Integer;
begin
  Result := TuiDispatchMsg(FState, AMsg, AEffects, ANowSec);
end;

procedure TuiSession.MsgEditorCb(const AMsg: TTuiMsg;
  out AEffects: array of TTuiEffect; out AHandled: Boolean);
begin
  FKeyRouteCtl.EditorDispatch(AMsg, AEffects, AHandled);
end;

procedure TuiSession.MsgEnterCb(const AMsg: TTuiMsg);
begin
  SessionComposerClearIfEmpty(FEditor, FState.Composer.Input.Text);
  FCompletionCtl.ClosePanel;
end;

procedure TuiSession.MsgSlashCmdCb(const AMsg: TTuiMsg);
begin
  if TuiCommandParse(AMsg.Text) <> tcOptimize then
    SessionComposerClearIfEmpty(FEditor, FState.Composer.Input.Text);
  { P3-bptui：`/breakpoint set` 开 picker 后候选注入（reducer 已置 BpOpen；
    slash 路不经 taModalAction，故此处补一次与 MsgModalCb 同源注入）。 }
  if (TuiCommandParse(AMsg.Text) = tcBreakpoint) and (FState.Modal.BpOpen) then
    FNodeModalCtl.SetBpCands(
      code888.tui.session.derive.TuiBreakpointCands(FMsgs,
        FState.Modal.Root, CODE888_TUI_BREAKPOINT_CAND_CAP));
end;

function TuiSession.MsgModalCb(const AMsg: TTuiMsg;
  out AEffects: array of TTuiEffect): Integer;
begin
  Result := FNodeModalCtl.MsgModalCb(AMsg, AEffects);
  { FH-D2-①：fork/xdiff 分发后装配（S44 的 DiffCands 经 ActionDispatch 内回调；
    fork/cross 走此后装配：候选+镜像一次建成，渲染直读）。
    P3-bptui：breakpoint 候选走快照派生（FMsgs 同代；derive 纯面扫描；
    经 SetBpCands 注入 nodemodal 缓存，渲染直读）。 }
  if (AMsg.Action = taModalAction) and (Result >= 0) then
  begin
    FNodeModalCtl.AfterModalAction(FSessionHome, WorkspaceKeyForTest, AMsg.Arg);
    if (AMsg.Arg = kModalActBreakpoint) and (FState.Modal.BpOpen) then
      FNodeModalCtl.SetBpCands(
        code888.tui.session.derive.TuiBreakpointCands(FMsgs,
          FState.Modal.Root, CODE888_TUI_BREAKPOINT_CAND_CAP));
  end;
end;

procedure TuiSession.MsgSlashTabCb(const AMsg: TTuiMsg);
begin
  SessionComposerRefillSlash(FEditor, FState.Slash.Filter);
  SyncComposerFromEditor;
end;

{ FM-A：页签循环切换（Files → Changes → Todos → Context → Files；
  会话私有交互态，不入 reducer；零 effect）。 }
function TuiSession.MsgFilePaneCb(const AMsg: TTuiMsg): Integer;
begin
  Result := 0;
  if FFilePaneCtl = nil then
    Exit;
  case AMsg.Action of
    taFilePaneNext: FFilePaneCtl.NextTab;
    taFilePanePrev: FFilePaneCtl.PrevTab;
  end;
end;

function TuiSession.FilePaneTab: Integer;
begin
  if FFilePaneCtl = nil then
    Exit(0);
  Result := FFilePaneCtl.TabOrd;
end;

function TuiSession.FilePaneSel: Integer;
begin
  if FFilePaneCtl = nil then
    Exit(0);
  Result := FFilePaneCtl.Sel;
end;

function TuiSession.FilePaneFocused: Boolean;
begin
  if FFilePaneCtl = nil then
    Exit(False);
  Result := FFilePaneCtl.IsFocused;
end;

function TuiSession.FilePaneEntryCount: Integer;
begin
  if FFilePaneCtl = nil then
    Exit(0);
  Result := FFilePaneCtl.EntryCount;
end;

function TuiSession.FilePaneFilterText: string;
begin
  if FFilePaneCtl = nil then
    Exit('');
  Result := FFilePaneCtl.FilterText;
end;

function TuiSession.FilePaneSideRect: TRect;
begin
  if FFilePaneCtl = nil then
    Exit(Default(TRect));
  Result := FFilePaneCtl.SideRect;
end;

procedure TuiSession.FilePaneSetShowHidden(AValue: Boolean);
begin
  if FFilePaneCtl = nil then
    Exit;
  FFilePaneCtl.SetShowHidden(AValue);
end;

function TuiSession.FilePaneShowHidden: Boolean;
begin
  if FFilePaneCtl = nil then
    Exit(False);
  Result := FFilePaneCtl.ShowHidden;
end;

function TuiSession.FilePaneStateBuildCount: Integer;
begin
  if FFilePaneCtl = nil then
    Exit(0);
  Result := FFilePaneCtl.StateBuildCount;
end;

{ ── E2-T1 编辑页转发（态机与页装配全在 TEditorPageCtl；本类只留形状与
  状态行出口——verdict 拒绝与保存失败都经 SetCopyHint 行文不静默，§E1.6）。 }

function TuiSession.EditorOpen(const APath, AText: string; AStatus: TuiFileReadStatus;
  AByteLen: Int64; AHasNul, AValidUtf8: Boolean; const ANote: string): Boolean;
var
  LFail: string;
begin
  Result := False;
  if FEditorCtl = nil then
    Exit;
  Result := FEditorCtl.Open(APath, AText, AStatus, AByteLen, AHasNul,
    AValidUtf8, ANote, LFail);
  if LFail <> '' then
  begin
    SetCopyHint(LFail);                   { 拒绝行文（无页面可挂脚） }
    if not Result then
      Exit;                              { 拒绝后不得留半开面 }
  end;
end;

function TuiSession.EditorSaveBegin(out APath, AText: string): Boolean;
begin
  APath := '';
  AText := '';
  if FEditorCtl = nil then
    Exit(False);
  Result := FEditorCtl.SaveBegin(APath, AText);
end;

procedure TuiSession.EditorSaveFinished(AOk: Boolean; const ANote: string);
begin
  if FEditorCtl = nil then
    Exit;
  FEditorCtl.SaveFinished(AOk, ANote);
  if not AOk then
    SetCopyHint(ANote);                   { 保存失败：页脚 + 状态行双落（不静默） }
end;

procedure TuiSession.EditorNoteExternalChange(AChanged: Boolean);
begin
  if FEditorCtl <> nil then
    FEditorCtl.NoteExternalChange(AChanged);
end;

function TuiSession.EditorExternalChanged: Boolean;
begin
  Result := (FEditorCtl <> nil) and FEditorCtl.ExternalChanged;
end;

procedure TuiSession.EditorExternalSeed(out APath, AText: string);
begin
  APath := '';
  AText := '';
  if FEditorCtl = nil then
    Exit;
  FEditorCtl.ExternalSeed(APath, AText);
end;

function TuiSession.EditorExternalResult(AOk: Boolean; const ANewText: string;
  AExitCode: Integer; AStale, ANewOverCap, ANewBad: Boolean;
  const ANote: string): Boolean;
begin
  if FEditorCtl = nil then
    Exit(False);
  Result := FEditorCtl.ExternalResult(AOk, ANewText, AExitCode, AStale,
    ANewOverCap, ANewBad, ANote);
end;

function TuiSession.EditorActive: Boolean;
begin
  Result := (FEditorCtl <> nil) and FEditorCtl.Active;
end;

function TuiSession.EditorHighlightActive: Boolean;
begin
  Result := (FEditorCtl <> nil) and FEditorCtl.HighlightActive;
end;

procedure TuiSession.EditorSetDiagnosticUri(const AUri: string);
begin
  if FEditorCtl <> nil then
    FEditorCtl.SetDiagnosticUri(AUri);
end;

function TuiSession.EditorApplyDiagnosticPublish(
  const AParamsJson: string): Boolean;
begin
  Result := False;
  if FEditorCtl <> nil then
    Result := FEditorCtl.ApplyDiagnosticPublish(AParamsJson);
end;


procedure TuiSession.EditorSetGitMarks(const AHunks: TEditorGitHunkArray);
begin
  FEditorCtl.SetGitMarks(AHunks);
end;

function TuiSession.EditorGitMarkedRows: Integer;
begin
  Result := FEditorCtl.GitMarkedRows;
end;
procedure TuiSession.EditorCompLspSetPort(const APort: IEditorLspPort);
begin
  if FEditorCtl <> nil then
    FEditorCtl.CompLspSetPort(APort);
end;

function TuiSession.EditorCompLspPoll(ACurrentPos, ACurrentDocVersion: Int64;
  AValidateStale: Boolean; out AResults: TEditorLspResultArray): Integer;
begin
  AResults := nil;
  if FEditorCtl = nil then
    Exit(0);
  Result := FEditorCtl.CompLspPoll(ACurrentPos, ACurrentDocVersion,
    AValidateStale, AResults);
end;

function TuiSession.EditorCompLspIsEnabled(AFeature: TEditorLspFeature): Boolean;
begin
  Result := (FEditorCtl <> nil) and FEditorCtl.CompLspIsEnabled(AFeature);
end;

procedure TuiSession.EditorCompLspSetCapabilities(
  const ACaps: TEditorLspCapabilities; const AInitResultJson: string);
begin
  if FEditorCtl <> nil then
    FEditorCtl.CompLspSetCapabilities(ACaps, AInitResultJson);
end;

procedure TuiSession.EditorCompLspSetParamsHook(
  AHook: TEditorCompLspParamsFn);
begin
  if FEditorCtl <> nil then
    FEditorCtl.CompLspSetParamsHook(AHook);
end;

procedure TuiSession.EditorCompLspCaret(out ARow, ACol: Integer;
  out ALinePrefix: string; out AByte: Int64);
begin
  ARow := 0;
  ACol := 0;
  ALinePrefix := '';
  AByte := 0;
  if FEditorCtl <> nil then
    FEditorCtl.CompLspCaret(ARow, ACol, ALinePrefix, AByte);
end;

function TuiSession.EditorApplyLspResult(
  const AResult: TEditorLspResult): Boolean;
begin
  Result := False;
  if (FEditorCtl = nil) or (not FEditorCtl.Active) then
    Exit;
  { 只转发与当前弹层相关的结果；页控自己判陈旧/错误并计数（可观测）。 }
  FEditorCtl.CompLspApply(AResult);
  Result := AResult.Outcome = eloSuccess;
end;

function TuiSession.EditorCompLspActive: Boolean;
begin
  Result := (FEditorCtl <> nil) and FEditorCtl.CompLspActive;
end;

procedure TuiSession.EditorHoverStart(const AParamsJson: string);
begin
  if FEditorCtl <> nil then
    FEditorCtl.HoverStart(AParamsJson);
end;

procedure TuiSession.EditorHoverApply(const AResult: TEditorLspResult);
begin
  if FEditorCtl <> nil then
    FEditorCtl.HoverApply(AResult);
end;

procedure TuiSession.EditorHoverClose;
begin
  if FEditorCtl <> nil then
    FEditorCtl.HoverClose;
end;

function TuiSession.EditorHoverActive: Boolean;
begin
  Result := (FEditorCtl <> nil) and FEditorCtl.HoverActive;
end;

function TuiSession.EditorHoverLineCount: Integer;
begin
  Result := 0;
  if FEditorCtl <> nil then
    Result := FEditorCtl.HoverLineCount;
end;

function TuiSession.EditorHoverLine(AIndex: Integer): string;
begin
  Result := '';
  if FEditorCtl <> nil then
    Result := FEditorCtl.HoverLine(AIndex);
end;

function TuiSession.EditorHoverStaleCount: Integer;
begin
  Result := 0;
  if FEditorCtl <> nil then
    Result := FEditorCtl.HoverStaleCount;
end;

function TuiSession.EditorHoverAppliedCount: Integer;
begin
  Result := 0;
  if FEditorCtl <> nil then
    Result := FEditorCtl.HoverAppliedCount;
end;

function TuiSession.EditorHoverErrorCount: Integer;
begin
  Result := 0;
  if FEditorCtl <> nil then
    Result := FEditorCtl.HoverErrorCount;
end;

function TuiSession.EditorHoverRender(ABuf: TBuffer; const AArea: TRect;
  AAnchorX, AAnchorY: Integer; const ATheme: TSessionTheme): Boolean;
begin
  Result := False;
  if FEditorCtl <> nil then
    Result := FEditorCtl.HoverRender(ABuf, AArea, AAnchorX, AAnchorY, ATheme);
end;

procedure TuiSession.EditorSignatureLspStart(const AParamsJson: string);
begin
  if FEditorCtl <> nil then
    FEditorCtl.SignatureLspStart(AParamsJson);
end;

procedure TuiSession.EditorSignatureLspApply(
  const AResult: TEditorLspResult);
begin
  if FEditorCtl <> nil then
    FEditorCtl.SignatureLspApply(AResult);
end;

procedure TuiSession.EditorSignatureLspClose;
begin
  if FEditorCtl <> nil then
    FEditorCtl.SignatureLspClose;
end;

function TuiSession.EditorSignatureLspActive: Boolean;
begin
  Result := (FEditorCtl <> nil) and FEditorCtl.SignatureLspActive;
end;

function TuiSession.EditorSignatureLspVisible: Boolean;
begin
  Result := (FEditorCtl <> nil) and FEditorCtl.SignatureLspVisible;
end;

function TuiSession.EditorSignatureText: string;
begin
  Result := '';
  if FEditorCtl <> nil then
    Result := FEditorCtl.SignatureText;
end;

function TuiSession.EditorSignatureLspStaleCount: Integer;
begin
  Result := 0;
  if FEditorCtl <> nil then
    Result := FEditorCtl.SignatureLspStaleCount;
end;

function TuiSession.EditorSignatureLspAppliedCount: Integer;
begin
  Result := 0;
  if FEditorCtl <> nil then
    Result := FEditorCtl.SignatureLspAppliedCount;
end;

function TuiSession.EditorSignatureLspErrorCount: Integer;
begin
  Result := 0;
  if FEditorCtl <> nil then
    Result := FEditorCtl.SignatureLspErrorCount;
end;

procedure TuiSession.EditorDefinitionStart(const AParamsJson: string);
begin
  if FEditorCtl <> nil then
    FEditorCtl.DefinitionStart(AParamsJson);
end;

procedure TuiSession.EditorDefinitionApply(const AResult: TEditorLspResult;
  out AEffects: array of TTuiEffect);
begin
  if FEditorCtl <> nil then
    FEditorCtl.DefinitionApply(AResult, AEffects);
end;

function TuiSession.EditorDefinitionStaleCount: Integer;
begin
  Result := 0;
  if FEditorCtl <> nil then
    Result := FEditorCtl.DefinitionStaleCount;
end;

function TuiSession.EditorDefinitionErrorCount: Integer;
begin
  Result := 0;
  if FEditorCtl <> nil then
    Result := FEditorCtl.DefinitionErrorCount;
end;

procedure TuiSession.EditorReferencesStart(const AParamsJson: string);
begin
  if FEditorCtl <> nil then
    FEditorCtl.ReferencesStart(AParamsJson);
end;

procedure TuiSession.EditorReferencesApply(const AResult: TEditorLspResult);
begin
  if FEditorCtl <> nil then
    FEditorCtl.ReferencesApply(AResult);
end;

procedure TuiSession.EditorReferencesClose;
begin
  if FEditorCtl <> nil then
    FEditorCtl.ReferencesClose;
end;

function TuiSession.EditorReferencesActive: Boolean;
begin
  Result := (FEditorCtl <> nil) and FEditorCtl.ReferencesActive;
end;

function TuiSession.EditorReferenceCount: Integer;
begin
  Result := 0;
  if FEditorCtl <> nil then
    Result := FEditorCtl.ReferenceCount;
end;

function TuiSession.EditorReferenceText(AIndex: Integer): string;
begin
  Result := '';
  if FEditorCtl <> nil then
    Result := FEditorCtl.ReferenceText(AIndex);
end;

function TuiSession.EditorReferenceJump(AIndex: Integer;
  out AEffects: array of TTuiEffect): Boolean;
begin
  Result := False;
  if FEditorCtl <> nil then
    Result := FEditorCtl.ReferenceJump(AIndex, AEffects);
end;

procedure TuiSession.EditorReferenceMove(ADelta: Integer);
begin
  if FEditorCtl <> nil then
    FEditorCtl.ReferenceMove(ADelta);
end;

function TuiSession.EditorReferenceSelected: Integer;
begin
  Result := -1;
  if FEditorCtl <> nil then
    Result := FEditorCtl.ReferenceSelected;
end;

function TuiSession.EditorReferencesStaleCount: Integer;
begin
  Result := 0;
  if FEditorCtl <> nil then
    Result := FEditorCtl.ReferencesStaleCount;
end;

function TuiSession.EditorReferencesErrorCount: Integer;
begin
  Result := 0;
  if FEditorCtl <> nil then
    Result := FEditorCtl.ReferencesErrorCount;
end;

procedure TuiSession.EditorEnableDocumentSymbol;
begin
  if FEditorCtl <> nil then
    FEditorCtl.EnableDocumentSymbol;
end;

procedure TuiSession.EditorOutlineStart(const AParamsJson: string);
begin
  if FEditorCtl <> nil then
    FEditorCtl.OutlineStart(AParamsJson);
end;

procedure TuiSession.EditorOutlineApply(const AResult: TEditorLspResult);
begin
  if FEditorCtl <> nil then
    FEditorCtl.OutlineApply(AResult);
end;

procedure TuiSession.EditorOutlineClose;
begin
  if FEditorCtl <> nil then
    FEditorCtl.OutlineClose;
end;

function TuiSession.EditorOutlineActive: Boolean;
begin
  Result := (FEditorCtl <> nil) and FEditorCtl.OutlineActive;
end;

function TuiSession.EditorOutlineCount: Integer;
begin
  Result := 0;
  if FEditorCtl <> nil then
    Result := FEditorCtl.OutlineCount;
end;

function TuiSession.EditorOutlineText(AIndex: Integer): string;
begin
  Result := '';
  if FEditorCtl <> nil then
    Result := FEditorCtl.OutlineText(AIndex);
end;

function TuiSession.EditorOutlineJump(AIndex: Integer;
  out AEffects: array of TTuiEffect): Boolean;
begin
  Result := False;
  if FEditorCtl <> nil then
    Result := FEditorCtl.OutlineJump(AIndex, AEffects);
end;

procedure TuiSession.EditorOutlineMove(ADelta: Integer);
begin
  if FEditorCtl <> nil then
    FEditorCtl.OutlineMove(ADelta);
end;

function TuiSession.EditorBreadcrumbText: string;
begin
  Result := '';
  if FEditorCtl <> nil then
    Result := FEditorCtl.BreadcrumbText;
end;

procedure TuiSession.EditorRenameStart(const AParamsJson, ANewName: string);
begin
  if FEditorCtl <> nil then
    FEditorCtl.RenameStart(AParamsJson, ANewName);
end;

procedure TuiSession.EditorRenameApply(const AResult: TEditorLspResult);
begin
  if FEditorCtl <> nil then
    FEditorCtl.RenameApply(AResult);
end;

procedure TuiSession.EditorRenameClose;
begin
  if FEditorCtl <> nil then
    FEditorCtl.RenameClose;
end;

function TuiSession.EditorRenameActive: Boolean;
begin
  Result := (FEditorCtl <> nil) and FEditorCtl.RenameActive;
end;

function TuiSession.EditorRenameCount: Integer;
begin
  Result := 0;
  if FEditorCtl <> nil then
    Result := FEditorCtl.RenameCount;
end;

function TuiSession.EditorRenameText(AIndex: Integer): string;
begin
  Result := '';
  if FEditorCtl <> nil then
    Result := FEditorCtl.RenameText(AIndex);
end;

function TuiSession.EditorRenameTitle: string;
begin
  Result := '';
  if FEditorCtl <> nil then
    Result := FEditorCtl.RenameTitle;
end;

function TuiSession.EditorRenameConfirm: Boolean;
begin
  Result := False;
  if FEditorCtl <> nil then
    Result := FEditorCtl.RenameConfirm;
end;

function TuiSession.EditorRenameStaleCount: Integer;
begin
  Result := 0;
  if FEditorCtl <> nil then
    Result := FEditorCtl.RenameStaleCount;
end;

function TuiSession.EditorRenameErrorCount: Integer;
begin
  Result := 0;
  if FEditorCtl <> nil then
    Result := FEditorCtl.RenameErrorCount;
end;

function TuiSession.EditorRenameAppliedEditCount: Integer;
begin
  Result := 0;
  if FEditorCtl <> nil then
    Result := FEditorCtl.RenameAppliedEditCount;
end;

procedure TuiSession.EditorActionStart(const AParamsJson: string);
begin
  if FEditorCtl <> nil then
    FEditorCtl.ActionStart(AParamsJson);
end;

procedure TuiSession.EditorActionApply(const AResult: TEditorLspResult);
begin
  if FEditorCtl <> nil then
    FEditorCtl.ActionApply(AResult);
end;

procedure TuiSession.EditorActionClose;
begin
  if FEditorCtl <> nil then
    FEditorCtl.ActionClose;
end;

function TuiSession.EditorActionActive: Boolean;
begin
  Result := (FEditorCtl <> nil) and FEditorCtl.ActionActive;
end;

function TuiSession.EditorActionCount: Integer;
begin
  Result := 0;
  if FEditorCtl <> nil then
    Result := FEditorCtl.ActionCount;
end;

function TuiSession.EditorActionText(AIndex: Integer): string;
begin
  Result := '';
  if FEditorCtl <> nil then
    Result := FEditorCtl.ActionText(AIndex);
end;

function TuiSession.EditorActionApplySelected: Boolean;
begin
  Result := False;
  if FEditorCtl <> nil then
    Result := FEditorCtl.ActionApplySelected;
end;

procedure TuiSession.EditorFormatStart(const AParamsJson: string);
begin
  if FEditorCtl <> nil then
    FEditorCtl.FormatStart(AParamsJson);
end;

procedure TuiSession.EditorFormatApply(const AResult: TEditorLspResult);
begin
  if FEditorCtl <> nil then
    FEditorCtl.FormatApply(AResult);
end;

function TuiSession.EditorFormatAppliedCount: Integer;
begin
  Result := 0;
  if FEditorCtl <> nil then
    Result := FEditorCtl.FormatAppliedCount;
end;

procedure TuiSession.EditorSemanticSetEnabled(AValue: Boolean);
begin
  if FEditorCtl <> nil then
    FEditorCtl.SemanticSetEnabled(AValue);
end;

function TuiSession.EditorSemanticEnabled: Boolean;
begin
  Result := (FEditorCtl <> nil) and FEditorCtl.SemanticEnabled;
end;

procedure TuiSession.EditorSemanticStart(const AParamsJson: string);
begin
  if FEditorCtl <> nil then
    FEditorCtl.SemanticStart(AParamsJson);
end;

procedure TuiSession.EditorSemanticApply(const AResult: TEditorLspResult);
begin
  if FEditorCtl <> nil then
    FEditorCtl.SemanticApply(AResult);
end;

procedure TuiSession.EditorInlayStart(const AParamsJson: string);
begin
  if FEditorCtl <> nil then
    FEditorCtl.InlayStart(AParamsJson);
end;

procedure TuiSession.EditorInlayApply(const AResult: TEditorLspResult);
begin
  if FEditorCtl <> nil then
    FEditorCtl.InlayApply(AResult);
end;

function TuiSession.EditorSemanticTokenCount: Integer;
begin
  Result := 0;
  if FEditorCtl <> nil then
    Result := FEditorCtl.SemanticTokenCount;
end;

function TuiSession.EditorInlayCount: Integer;
begin
  Result := 0;
  if FEditorCtl <> nil then
    Result := FEditorCtl.InlayCount;
end;

function TuiSession.EditorTrimTrailingWhitespace: Integer;
begin
  Result := 0;
  if FEditorCtl <> nil then
    Result := FEditorCtl.TrimTrailingWhitespace;
end;

function TuiSession.EditorLspCommand(const AName: string): Boolean;
var
  LParams: string;
begin
  Result := False;
  if FEditorCtl = nil then
    Exit;
  { params 由页控的注入口构造（uri/position 单源在 loop 层）。这里复用
    CompLspParamsFn——它已由 SetEditorLspPort 注入。 }
  if AName = '/editor.trimTrailing' then
  begin
    FEditorCtl.TrimTrailingWhitespace;
    Exit(True);
  end;
  if (AName = '/editor.codeAction') or (AName = '/editor.format') then
  begin
    if not FEditorCtl.CompParamsAvailable then
      Exit;                            { 装配未注入：明确不执行 }
    LParams := FEditorCtl.CompParamsFor('', True);
    if LParams = '' then
      Exit;
    if AName = '/editor.codeAction' then
      FEditorCtl.ActionStart(LParams)
    else
      FEditorCtl.FormatStart(LParams);
    Exit(True);
  end;
end;

function TuiSession.EditorDiagActive: Boolean;
begin
  Result := (FEditorCtl <> nil) and FEditorCtl.Active and
    (FEditorCtl.DiagnosticUri <> '');
end;

function TuiSession.EditorDiagCount: Integer;
begin
  Result := 0;
  if FEditorCtl <> nil then
    Result := FEditorCtl.Diagnostics.Count;
end;

function TuiSession.EditorSelectedProblem(out APath, ASeverity, ASource,
  ACode, AMessage, ALineText: string; out ALine, ACharacter: Integer): Boolean;
var
  LProbs: TEditorProblems;
  LP: TEditorProblem;
  LSel, LN: Integer;
  LEd: TEditorFile;
begin
  APath := '';
  ASeverity := '';
  ASource := '';
  ACode := '';
  AMessage := '';
  ALineText := '';
  ALine := 0;
  ACharacter := 0;
  Result := False;
  if FEditorCtl = nil then
    Exit;
  LProbs := FEditorCtl.Problems;
  LSel := FEditorCtl.ProblemSelected;
  LN := LProbs.Count;
  if (LSel < 0) or (LSel >= LN) then
    Exit;
  LP := LProbs.Get(LSel);
  APath := LP.Path;
  if APath = '' then
    APath := LP.Uri;
  ASeverity := EditorDiagnosticSeverityName(LP.Severity);
  ASource := LP.Source;
  ACode := LP.Code;
  AMessage := LP.Message;
  ALine := LP.Line;
  ACharacter := LP.Character;
  { 相关源码行：直接读真编辑器行表（越界返回 ''），零全文复制。 }
  LEd := EditorFile;
  if (LEd <> nil) and (ALine >= 0) and (ALine < LEd.LineCount) then
    ALineText := LEd.LineText(ALine);
  Result := True;
end;

procedure TuiSession.EditorSetLspEditHook(AHook: TEditorLspEditFn);
begin
  if FEditorCtl <> nil then
    FEditorCtl.SetLspEditHook(AHook);
end;

function TuiSession.EditorDocVersion: Int64;
begin
  Result := 0;
  if FEditorCtl <> nil then
    Result := FEditorCtl.DocVersion;
end;

function TuiSession.LastAssistantText: string;
var
  LI: Integer;
begin
  Result := '';
  for LI := System.High(FMsgs) downto 0 do
    if FMsgs[LI].Role = mrAssistant then
    begin
      Result := MessageTextContent(FMsgs[LI]);
      if Result <> '' then
        Exit;
    end;
end;

procedure TuiSession.EditorRowStats(out AHits, AMisses: Int64);
begin
  AHits := 0;
  AMisses := 0;
  if FEditorCtl <> nil then
    FEditorCtl.RowStats(AHits, AMisses);
end;


procedure TuiSession.EditorSetKeyTable(ATable: TEditorKeyTable);
begin
  if FEditorCtl <> nil then
    FEditorCtl.SetKeyTable(ATable);
end;

procedure TuiSession.EditorSetBufferReadHook(AHook: TEditorBufferReadFn);
begin
  if FEditorCtl <> nil then
    FEditorCtl.SetBufferReadHook(AHook);
end;

function TuiSession.EditorBufferCount: Integer;
begin
  if FEditorCtl = nil then
    Exit(0);
  Result := FEditorCtl.BufferCount;
end;

function TuiSession.EditorBufferPathAt(AIndex: Integer): string;
begin
  if FEditorCtl = nil then
    Exit('');
  Result := FEditorCtl.BufferPathAt(AIndex);
end;

function TuiSession.EditorBufferContentAt(AIndex: Integer): string;
begin
  if FEditorCtl = nil then
    Exit('');
  Result := FEditorCtl.BufferContentAt(AIndex);
end;

function TuiSession.EditorBufferDocVersionAt(AIndex: Integer): Int64;
begin
  if FEditorCtl = nil then
    Exit(0);
  Result := FEditorCtl.BufferDocVersionAt(AIndex);
end;

function TuiSession.EditorBufferReadOnlyAt(AIndex: Integer): Boolean;
begin
  if FEditorCtl = nil then
    Exit(True);
  Result := FEditorCtl.BufferReadOnlyAt(AIndex);
end;

function TuiSession.EditorFindBuffer(const APath: string): Integer;
begin
  if FEditorCtl = nil then
    Exit(-1);
  Result := FEditorCtl.FindBuffer(APath);
end;

function TuiSession.EditorSwitchBuffer(AIndex: Integer): Boolean;
begin
  if FEditorCtl = nil then
    Exit(False);
  Result := FEditorCtl.SwitchBuffer(AIndex);
end;

function TuiSession.EditorActiveBufferIndex: Integer;
begin
  if FEditorCtl = nil then
    Exit(-1);
  Result := FEditorCtl.ActiveBufferIndex;
end;

function TuiSession.SessionId: string;
begin
  Result := FSessionId;
end;

function TuiSession.EditorKeyTable: TEditorKeyTable;
var
  LDefault: TEditorKeyTable;
begin
  if FEditorCtl = nil then
  begin
    LDefault := Default(TEditorKeyTable);  { 零值 = ektFallback }
    Exit(LDefault);
  end;
  Result := FEditorCtl.KeyTable;
end;

function TuiSession.EditorFile: TEditorFile;
begin
  if FEditorCtl = nil then
    Exit(nil);
  Result := FEditorCtl.Ed;
end;

function TuiSession.EditorPathText: string;
begin
  if (FEditorCtl = nil) or (not FEditorCtl.Active) then
    Exit('');
  Result := FEditorCtl.Ed.PathText;
end;

function TuiSession.EditorContentText: string;
begin
  if (FEditorCtl = nil) or (not FEditorCtl.Active) then
    Exit('');
  Result := FEditorCtl.Ed.EditorContent;
end;

function TuiSession.EditorDirtyKind: Integer;
begin
  if (FEditorCtl = nil) or (not FEditorCtl.Active) then
    Exit(-1);                            { 未开面：-1（与 fdsClean=0 区分） }
  Result := Ord(FEditorCtl.Ed.DirtyFlag);
end;

function TuiSession.EditorNavJson: string;
begin
  if FEditorCtl = nil then
    Exit('');
  Result := FEditorCtl.NavStateJson;
end;

procedure TuiSession.RestoreEditorNav(const AJson: string);
begin
  if FEditorCtl <> nil then
    FEditorCtl.NavStateRestore(AJson);
end;

{ FM-H：变更聚合刷新实现（判据见字段注；聚合纯面见 filepane；
  抛错fail-soft：复核侧弹 HOOK-THROW 语义，TUI 不抛）。 }
procedure TuiSession.RefreshChanges;
var
  LHunks: TWorkspaceDiffHunkArray;
  LErr: string;
begin
  FChangeSummary := Default(TFilePaneChangeSummary);
  FChangesFailed := False;
  if FWorkspaceRead = nil then
  begin
    { 空桥：聚合空但不置失败旗（与查询失败区分；旧面板语义延续）。 }
    Exit;
  end;
  try
    if not FWorkspaceRead.DiffQuery(FWorkRoot, 'HEAD', LHunks, LErr) then
    begin
      FChangesFailed := True;
      Exit;
    end;
  except
    on E: Exception do
    begin
      FChangesFailed := True;
      Exit;
    end;
  end;
  FChangeSummary := TuiChangeSummaryFromHunks(LHunks);
end;

function TuiSession.ApplyMsg(const AMsg: TTuiMsg;
  out AEffects: array of TTuiEffect): Integer;
begin
  { FM-A：页签切换短路（会话私有交互态，不入 reducer 纯面；零 effect）。
    置于编辑直达之前：页签键与打字键正交，短路不吞编辑键。 }
  if AMsg.Action in [taFilePaneNext, taFilePanePrev] then
    Exit(MsgFilePaneCb(AMsg));
  { dispatch 装配单源见 session.view（DispatchMsg 纯装配；四分支+编辑直达
    经回调注入，与旧内联一致）。滚动时间基准取 ScrollNowSec 单源。 }
  Result := SessionViewDispatchMsg(AMsg,
    SessionInputIsEditAction(AMsg.Action), @MsgEditorCb, @MsgDispatchCb,
    @MsgEnterCb, @MsgSlashCmdCb, @MsgModalCb, @MsgSlashTabCb,
    ScrollNowSec, AEffects);
end;

{ D3：本帧导航环状态（Render 中滚动区尺寸落定后、RenderViewport 前调用；
  行号跳转时实时解析，不滞留行号——流式尾重投影只增不移，根序稳定） }
procedure TuiSession.UpdateNavRing(const ALayout: TSessionLayout);
begin
  FNavRingCtl.Update(NavRingParams, ALayout);
end;

{ D3：环 overlay（Render + hover 高亮之后；12 tick 各 1 格，当前加粗） }
procedure TuiSession.PaintNavRing(ABuf: TBuffer;
  const ALayout: TSessionLayout);
begin
  FNavRingCtl.Paint(ABuf, ALayout, NavRingParams);
end;

{ D3：视口坐标 → tick（鼠标同系：X=buffer 列，Y=视口行；-1 未命中）。
  判定单源见 session.state（TickAt 纯面，内聚可见门 + 换算）。 }
function TuiSession.CircleTickAt(AX, AY: Integer): Integer;
begin
  Result := FNavRingCtl.TickAt(FNav, AX, AY);
end;

{ D3：绝对跳根（NavigateRoot 同形：钳制 + BlockStartRow + 如实 effect 数；
  零块根（倒置区间）落其后内容行——与 Alt 导航一致） }
function TuiSession.JumpToRootPos(APos: Integer;
  out AEffects: array of TTuiEffect): Integer;
begin
  Result := FNavRingCtl.JumpToRoot(NavRingParams, APos, AEffects);
end;

procedure TuiSession.RenderViewport(ABuf: TBuffer; const ALayout: TSessionLayout);
begin
  FFrameCtl.Viewport(ABuf, ALayout, FrameParams);
end;

{ 右栏面板栈（LAYOUT §4.1/§4.2）：Budget → Context → Tools 垂直栈；
  每面板最小高（标题+1 行），放不下整块隐藏；数据 = TTuiStatusInfo + TTuiSideExt；单源 CODE888_TUI_PANEL_MIN_H }
procedure TuiSession.RenderSide(ABuf: TBuffer; const ALayout: TSessionLayout);
var
  LTodo: TTodoItemArray;
begin
  { E2-T1 编辑页优先：在场即顶替右栏整块（树页四页与预览封顶原样不变，
    只在编辑页关闭后回窗）。窄屏右栏为空矩形时编辑页同判据不画
    （`TEditorPageCtl.Render` 内建 Width/Height 门）。 }
  if (FEditorCtl <> nil) and FEditorCtl.Active then
  begin
    FEditorCtl.Render(ABuf, ALayout);
    Exit;
  end;
  { FM-A 右栏页签分发：文件窗挂载 + 右栏可见时经其渲染
    （页签头 + 四页；Context 页 = 既有四面板原样；变更页 = RefreshChanges
    缓存聚合；无条目 + 未失败经窗走空占位，旧面板零回归由 Context 页兜）；
    未挂载（旧条无回包）→ 既有四面板原样；窄屏右栏为空矩形，
    控制器早退 + 帧 Side 同判据（ALayout.Side.Width = 0）双保险，
    消息流零改动。 }
  if (FFilePaneCtl <> nil) and FFilePaneMounted and
    FFilePaneCtl.Visible(ALayout) and (not FFilePaneCtl.IsContextTab) then
  begin
    LTodo := FState.Todo;
    FFilePaneCtl.Render(ABuf, ALayout, LTodo, FChangeSummary, FChangesFailed,
      FState.Status.BudgetPct, FState.Side.Model, FState.Status.SessionId,
      FState.Side.RecentTools, FState.Side.Subagents,
      FState.Side.Breakpoints, FState.Side.BreakpointCapped, FClock.NowSec);
    Exit;
  end;
  FFrameCtl.Side(ABuf, ALayout, FrameParams);
end;

{ 动画帧号：秒 × 帧率（AppLoop OnTick 以秒注入时钟；t17b 经 view 转接面，不直调 motion） }
function TuiSession.AnimFrame: QWord;
begin
  Result := FFrameCtl.AnimFrame(FClock);
end;

{ 时长直调 app 级 TuiFormatDuration（timer 同源，零拷贝值语义） }

procedure TuiSession.RenderHint(ABuf: TBuffer; const ALayout: TSessionLayout);
begin
  FFrameCtl.Hint(ABuf, ALayout, FrameParams);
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
begin
  Result := FStatusBarCtl.StatusLinePreview;
end;

{ 工作台容器（WORKBENCH §1-2）：圆角边框包输入行（normal/wide）；
  narrow 去边框。边框静态（Border 色），内容行 Surface 底。 }
procedure TuiSession.RenderWorkbenchFrame(ABuf: TBuffer;
  const ALayout: TSessionLayout);
begin
  FFrameCtl.WorkbenchFrame(ABuf, ALayout, FrameParams);
end;

procedure TuiSession.RenderComposer(ABuf: TBuffer; const ALayout: TSessionLayout);
begin
  FFrameCtl.Composer(ABuf, ALayout, FrameParams);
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
begin
  FFrameCtl.ConfirmBox(ABuf, ALayout, FrameParams);
end;

{ R-B33：从最近一条工具调用取待决 input（同代快照；找不到 ''）。 }
function PendingToolInputOf(const AMsgs: array of TMessage;
  const ATool: string): string;
var
  LM, LP: Integer;
begin
  Result := '';
  if ATool = '' then
    Exit;
  for LM := System.High(AMsgs) downto 0 do
    for LP := System.High(AMsgs[LM].Parts) downto 0 do
      if (AMsgs[LM].Parts[LP].Kind = pkToolUse) and
         (AMsgs[LM].Parts[LP].ToolUse.Name = ATool) then
        Exit(string(AMsgs[LM].Parts[LP].ToolUse.Input));
end;

procedure TuiSession.SetConfirmPending(const ATool, AReason: string;
  const AInputJson: string);
var
  LPrompt: TConfirmPrompt;
  LInput: string;
begin
  SessionConfirmBoxPend(FConfirm, ATool, AReason);
  LInput := AInputJson;
  if LInput = '' then
    LInput := PendingToolInputOf(FMsgs, ATool);
  { R-B39：scope 归一用会话工作根，与 runtime always 键同源。 }
  LPrompt := BuildConfirmPromptRoot(ATool, AReason, LInput, FWorkRoot);
  FConfirm.Prompt := LPrompt;
  FConfirm.Selected := ConfirmDefaultSelected(LPrompt, csPermission);
  FConfirm.WrappedBody := nil;
  FConfirm.BodyW := 0;
  FConfirm.ScrollMax := 0;
  FConfirm.Scroll := 0;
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
  FNodeModalCtl.RenderOverlay(ABuf, ALayout);
end;

procedure TuiSession.RenderSlashOverlay(ABuf: TBuffer;
  const ALayout: TSessionLayout);
begin
  { 整块单源仍在 view.slash（经 frame.SlashOverlay 转发；与旧内联逐字节一致）。 }
  FFrameCtl.SlashOverlay(ABuf, ALayout, FState.Slash.Filter,
    FState.Slash.Sel, FTheme);
end;

procedure TuiSession.RenderSlashMenu(ABuf: TBuffer; const ALayout: TSessionLayout);
begin
  { 整块单源仍在 view.slash（经 frame.SlashMenu 转发；窄档回退覆盖层内聚其中）。 }
  FFrameCtl.SlashMenu(ABuf, ALayout, FState.Composer.SlashMode,
    FState.Slash.Filter, FState.Slash.Sel, FState.Slash.Expanded, FTheme);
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
  FStatusBarCtl.RenderLine(ABuf, ALayout);
  RenderComposer(ABuf, ALayout);
end;

procedure TuiSession.RenderDrawer(ABuf: TBuffer; const ALayout: TSessionLayout);
var
  LG: TModalGeom;
  LInner: TRect;
begin
  { L4 窄屏抽屉：dim 覆盖 + ModalGeom 左钉盒 + 树内容复用。TTuiLayout 是
    record 值语义，本方法只写 cell、不动布局（never-squeeze 的结构保证，
    门测断言前后 Scrollback 等值）；宽屏走内联树，本分支不可达（Render
    已自动关抽屉）。盒几何与 Recent/补全浮层同形（ModalGeom 单源）。
    dim 先盖整块主列（盒区随后由盒边框/树内容/底栏全画覆盖，盒绘制恒新鲜）；
    关闭擦除：旧盒区回底色一次（视口只重绘内容行，盒区超出内容行的像素
    不会被视口/工作台/导航环重绘），不碰布局，像素级自愈。 }
  LG := ModalGeom(ALayout.Scrollback.X, ALayout.Scrollback.Width,
    ALayout.Scrollback.Bottom, ALayout.Scrollback.Y,
    kTreeW + 2, ALayout.Scrollback.Height, FTreeCtl.DrawerTotal);
  LG.X := ALayout.Scrollback.X;
  { dim 先盖整块主列（盒区随后由盒边框/树内容/底栏全画覆盖；盒绘制无
    RowTextEquals 跳过，恒新鲜，无需先清）。 }
  ABuf.FillRect(ALayout.Scrollback, ' ', StyleFgBg(FTheme.Dim, FTheme.Bg));
  ModalRenderBox(ABuf, LG, ' 会话 ', FTheme);
  LInner := TRect.Make(LG.X + 1, LG.Y + 3, LG.ContentW, LG.ViewH);
  FTreeCtl.RenderDrawerContent(ABuf, LInner);
  ModalRenderFooter(ABuf, LG, ' Enter=恢复 Esc=关闭 ', True, FTheme);
  FDrawerErase := TRect.Make(LG.X, LG.Y, LG.BoxW, LG.BoxH);
end;

{ P2-165：主题选择器覆盖层（绘制单源 view.modal；本方法只取态）。 }
procedure TuiSession.RenderThemePicker(ABuf: TBuffer;
  const ALayout: TSessionLayout);
begin
  SessionViewThemePickerRender(ABuf, ALayout, FState.Theme.PickerSel,
    FState.Theme.Current, FTheme);
end;

{ T4.5：命令面板（过滤列表每帧按当前查询重算，与键路同一纯面）。 }
function TuiSession.RenderCommandPalette(ABuf: TBuffer;
  const ALayout: TSessionLayout): TRect;
begin
  Result := SessionViewCommandPaletteRender(ABuf, ALayout, FCommands,
    FState.Command.Filter, FState.Command.Sel, FTheme);
end;

{ T4.5：帮助 overlay（行文 = 同一命令目录 + 当前键位表机械生成）。 }
function TuiSession.RenderHelpOverlay(ABuf: TBuffer;
  const ALayout: TSessionLayout): TRect;
begin
  Result := SessionViewHelpRender(ABuf, ALayout,
    TuiHelpRows(FCommands, FKeybinds), FState.Command.HelpTop, FTheme);
end;

{ P2-163：doctor 面板覆盖层（绘制单源 view.modal；本方法只取态）。 }
procedure TuiSession.RenderDoctorPanel(ABuf: TBuffer;
  const ALayout: TSessionLayout);
begin
  SessionViewDoctorRender(ABuf, ALayout, FState.Doctor.Rows, FTheme);
end;

{ R-B53：授权前审阅面板（绘制单源同 view.modal；本方法只取态）。 }
procedure TuiSession.RenderPermReviewPanel(ABuf: TBuffer;
  const ALayout: TSessionLayout);
begin
  SessionViewPermReviewRender(ABuf, ALayout, FState.PermReview.Title,
    FState.PermReview.Rows, FTheme, FState.PermReview.Top,
    FState.PermReview.ReadOnly);
end;

procedure TuiSession.FrameOverlaysCb(ABuf: TBuffer;
  const ALayout: TSessionLayout);
begin
  { T4.5：上一帧面板/帮助盒先擦（drawer 同形）。布局变化或换面时新盒可能
    盖不住旧盒，而视口按文本缓存跳过重画 → 不擦会留残影；稳定开启时擦完
    立即由本次绘制覆盖，无可见空帧。至多一帧收敛。 }
  if (FCommandErase.Width > 0) and (FCommandErase.Height > 0) then
  begin
    ABuf.FillRect(FCommandErase, ' ', StyleBg(FTheme.Bg));
    FCommandErase := Default(TRect);
  end;
  { 命令面板 / 帮助 overlay 是最上层 chrome 面（二者互斥由 reducer 守）。 }
  if FState.Command.Open then
    FCommandErase := RenderCommandPalette(ABuf, ALayout)
  else if FState.Command.HelpOpen then
    FCommandErase := RenderHelpOverlay(ABuf, ALayout)
  { P2-163：doctor 面板是最近一次打开的模态（键路同序置顶）。 }
  else if FState.Doctor.Open then
    RenderDoctorPanel(ABuf, ALayout)
  { R-B53：授权前审阅面板——必须在 modal/recent 之前（它是阻断性的：
    没点接受就什么都不会写盘）。 }
  else if FState.PermReview.Open then
    RenderPermReviewPanel(ABuf, ALayout)
  else if FState.Theme.PickerOpen then
    RenderThemePicker(ABuf, ALayout)
  else if FState.Modal.Root <> '' then
    RenderModal(ABuf, ALayout)
  else if FState.Recent.Open then
    RenderRecentPicker(ABuf, ALayout)
  else if FTreeCtl.DrawerOpen then
    RenderDrawer(ABuf, ALayout)
  else
  begin
    { 抽屉关闭擦除（两步，先擦后画）：盒区先回底色，再画 slash/补全浮层。
      视口内容行由视口重绘；视口段按 FCacheText 缓存跳过“文本未变”的行——
      但盒内旧字不是视口文本（dim 底/旧盒），缓存键仍是消息文本故会正常重画。
      先擦除保证盒区干净（盒区超出内容行的像素视口段不画），浮层随后正常画。
      收敛说明：关后首帧视口段可能按文本缓存跳过重画（抽屉帧的缓存行号键
      未推进），生产 loop 逐帧 Render 下至多一帧即收敛；门测显式 Render 两次。 }
    if (FDrawerErase.Width > 0) and (FDrawerErase.Height > 0) then
    begin
      ABuf.FillRect(FDrawerErase, ' ', StyleBg(FTheme.Bg));
      FDrawerErase := Default(TRect);
    end;
    if FCompletionCtl.IsOpen then
      RenderCompletion(ABuf, ALayout)
    else
      RenderSlashMenu(ABuf, ALayout);
    { F-series Wave 3d: 独立搜索行（模态关时仍可见；gsEmpty 不画；
      模态开时 RenderModal 内 RenderOverlay 已画，此处不重画）。 }
    if (FState.Modal.Root = '') then
      FNodeModalCtl.RenderSearchRow(ABuf, ALayout);
  end;
  FSubviewCtl.RenderSubview(ABuf, ALayout);
  { R-B27：子视图是帧末最后绘制的内容，边框在它之后再压一层——任何
    子视图/菜单清屏或写宽都不再能把工作台边框咬出缺口。 }
  FFrameCtl.WorkbenchBorder(ABuf, ALayout, FrameParams);
  if FConfirm.Open then
    RenderConfirmBox(ABuf, ALayout);
  if FReviewCtl.IsOpen then
    RenderReviewOverlay(ABuf, ALayout);
  { M-memo：备忘录 overlay 盖在复核之上（后开优先；Esc 恒关 D36 同形） }
  if (FMemoCtl <> nil) and FMemoCtl.IsOpen then
    RenderMemoOverlay(ABuf, ALayout);
end;

procedure TuiSession.Render(ABuf: TBuffer);
var
  LWChanged, LHChanged: Boolean;
  Lay0, Lay: TTuiLayout;
  LBodyTotal, LBodyH, LScopeRow, LInnerW, LConfirmH: Integer;

  { R-B33：操作台高度 = 6 chrome + 可见正文 + （选中“始终允许”时）1 行
    scope。正文按主列内宽换行；最多 8 行；布局再按屏幕钳制。 }
  function ConfirmLines: Integer;
  var
    LInput: string;
    LPrompt: TConfirmPrompt;
    LActs: Integer;
  begin
    Result := 0;
    if not FConfirm.Open then
      Exit;
    { 确认先于快照到达：首帧 Prompt 可能只有通用 reason；快照追上来后
      重建一次（保留 stage/selected，仅补 detail/scope/allowAlways）。 }
    if FConfirm.Prompt.Detail = '' then
    begin
      LInput := PendingToolInputOf(FMsgs, FConfirm.Tool);
      if LInput <> '' then
      begin
        LPrompt := BuildConfirmPromptRoot(FConfirm.Tool, FConfirm.Reason,
          LInput, FWorkRoot);
        FConfirm.Prompt := LPrompt;
        LActs := System.Length(ConfirmStageActions(LPrompt, FConfirm.Stage));
        if FConfirm.Selected >= LActs then
          FConfirm.Selected := ConfirmDefaultSelected(LPrompt, FConfirm.Stage);
        FConfirm.BodyW := 0;
      end;
    end;
    Lay0 := TuiLayoutTree(ABuf.Width, ABuf.Height, FState.PanelsVisible,
      True, FEditor.LineCount, FState.Subview <> svComposer, 0);
    LInnerW := Lay0.Scrollback.Width - 3;
    if LInnerW < 1 then
      LInnerW := 1;
    if FConfirm.BodyW <> LInnerW then
    begin
      FConfirm.WrappedBody := WrapPromptBody(FConfirm.Prompt.Body, LInnerW);
      FConfirm.BodyW := LInnerW;
    end;
    LBodyTotal := System.Length(FConfirm.WrappedBody);
    if FConfirm.Stage = csPermission then
      LBodyH := LBodyTotal
    else
      LBodyH := 1;
    if LBodyH > 8 then
      LBodyH := 8;
    if LBodyH < 1 then
      LBodyH := 1;
    LScopeRow := 0;
    if (FConfirm.Stage = csPermission) and
       (ConfirmActionAt(FConfirm.Prompt, csPermission,
         FConfirm.Selected) = caAllowAlways) then
      LScopeRow := 1;
    Result := 6 + LBodyH + LScopeRow;
    Lay := TuiLayoutTree(ABuf.Width, ABuf.Height, FState.PanelsVisible,
      True, FEditor.LineCount, FState.Subview <> svComposer, Result);
    if Lay.Confirm.Height <= 0 then
    begin
      Result := 0;
      Exit;
    end;
    Result := Lay.Confirm.Height;
    LBodyH := Result - 6 - LScopeRow;
    if LBodyH < 1 then
      LBodyH := 1;
    SessionConfirmBoxSetScrollMax(FConfirm, LBodyTotal - LBodyH);
    SessionConfirmBoxSetPageLines(FConfirm, LBodyH);
  end;

begin
  { 帧装配单源见 session.view（FrameRender 纯装配；布局+落账+段顺序，
    段绘制经六回调注入：nav/viewport/tree/scroll/panels/overlays）。
    L5 宽高分流判据（TuiSizeClassChanged，布局层纯函数）：变宽作废跟随余量
    即 repin（SessionFollowInvalidate 只清 Slack，滞留/世代保持，下帧重收敛）；
    wrap 重算不由本分支触发——每帧无条件调 SetWrapWidth，其内部同宽早退
    （scrollback.model 幂等），变宽才 RecomputeTotal + 世代递增，仅变高保持
    偏移不重排。 }
  TuiSizeClassChanged(FLastFrameW, ABuf.Width, FLastFrameH, ABuf.Height,
    LWChanged, LHChanged);
  if LWChanged then
    SessionFollowInvalidate(FFollow);
  { R-B80：**尺寸变化后必须先整屏清一次**。`TBuffer.Resize` 的语义是
    「重叠区 cell 保留」，而本 Render 只画自己的区域（scrollback 只画有内容
    的行、composer 盒位置又随高度变）——旧帧会留在新区域的空白里。
    真机取证：80x20 → 100x30 后屏幕堆了多个 composer 盒（小内容会话，
    失败轮 1 块 3 行）。同时作废 scrollback 行缓存，避免它按旧尺寸跳过重绘。
    只在尺寸变化的帧付一次整屏填充，稳态零成本。 }
  if LWChanged or LHChanged then
  begin
    ABuf.FillRect(TRect.Make(0, 0, ABuf.Width, ABuf.Height), ' ',
      StyleBg(FTheme.Bg));
    FRenderer.ClearCache;
  end;
  FLastFrameW := ABuf.Width;
  FLastFrameH := ABuf.Height;
  LConfirmH := ConfirmLines;
  SessionViewFrameRender(ABuf, ABuf.Width, ABuf.Height, FState.PanelsVisible,
    True, FEditor.LineCount, FState.Subview <> svComposer, LConfirmH,
    FViewport, FPointerCtl.ScrollStateP^, FModel,
    FRenderer, FUnseen,
    FState.View, FFollow, @FrameNavCb, @FrameViewportCb, @FrameTreeCb,
    @FrameScrollCb, @FramePanelsCb, @FrameOverlaysCb);
end;

{ ── 快照派生纯函数单源见 code888.tui.session.derive ── }

end.
