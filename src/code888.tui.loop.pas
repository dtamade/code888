unit code888.tui.loop;

{**
 * M13 S23 — TuiAppLoop：真终端主循环（core TApp 集成）。
 *
 * t13a 薄胶水：tick/dispatch 编排 + EffectToPort；缓存重放 / links overlay /
 * 折叠持久化 / 状态泵下沉 code888.tui.loop.services（可独立测试复用）。
 * t13b 独立仲裁：滚动 16ms 与重试 250ms 经 LoopArbitrateTick 单点仲裁
 * （滚动优先、互不覆盖）；空闲帧经 TryIdleSkip 零拷贝跳过（只清脏）。
 * 事件循环与快照协议见 docs/tui/EVENTLOOP.md。
 *}

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.tui.terminal,
  nextpas.core.tui.event,
  nextpas.core.tui.app,
  code888.tui.app,
  code888.tui.theme,
  code888.tui.session,
  code888.tui.session.state,
  code888.tui.app.status,
  code888.tui.port,
  code888.tui.editor.lsp,        { T6.2 L4：IEditorLspPort / TEditorLspNullPort }
  code888.tui.editor.gitmark,    { T7.4 L1：git gutter 标记类型 }
  code888.tui.editor.blame,      { T7.4 L2：blame 命令字面量/提示格式化 }
  code888.tui.editor.diskdiff,   { T7.4 L3：磁盘 vs 缓冲区 diff 生成 }
  code888.workspace.git,         { T7.4 L2：TGitBlameLineInfo }
  code888.tui.editor.lsp.requests, { T6.3 L1：特性请求编排（单槽 + 有界泵） }
  code888.tui.editor.lsp.complete, { T6.3 L2b：触发字符判定（纯函数单源） }
  nextpas.core.json.builder,     { T6.3 L2b：completion params JSON }
  code888.tui.lsp.bridge,        { T6.2 L4：LspPathToUri（与 DidOpen 同源） }
  code888.tools.lsp.codec,       { T6.2 L4：LspLanguageForFile 语言表单源 }
  code888.tui.loop.services,
  code888.tui.udssnap,
  code888.session,
  code888.version,
  nextpas.core.tui.base,          { T7.1 L2：TRect（overlay FillRect） }
  nextpas.core.tui.buffer,        { T7.1 L2：TBuffer（Render 形参） }
  code888.tui.review,             { T7.1 L2：TReviewKey / rkNone }
  code888.tui.editor.ai.patch,    { T7.1 L2：kEditorCmdAiPatch 单源 }
  code888.tui.editor.ai.review;   { T7.1 L2：TEditorAiReviewCtl（字段类型） }

{ P3-bptui 断点命中判据（实现见 implementation，常量值与
  protocol.types.kBreakpointHitPrefix 同源，parity 门测锁定）。
  P2-88 前缀硬字面收敛（kPrefix 手写 '__breakpoint__:' 与 protocol.types
  叶常量同值双实现，改值须双改；types 直引与 facade 引皆验证抢名回退——
  本单元接口/实现段裸 TEvent 须恒解析到 core 那份（见 tui.session 同名不同源
  注），任何 protocol 系引法皆漂实现段解析（types 直引 41 错 + facade 引
  同形错，证据见本轮 p88-gates2.log）；故判据实现保留、门测侧单源化 +
  parity 腿改直等（同值双实现改同源断言，改值即红；零生产边变更，
  零抢名风险）。 }
{ T7.4 L3b：F5（无修饰）= 安全合并磁盘改动（全局键；仅编辑器在场消费；
  与页头提示 `外部已变更 F5 安全合并` 同源）。 }
function LoopIsDiskMergeKey(const AEv: TKeyEvent): Boolean;

function LoopIsBreakpointHitTool(const ATool: string): Boolean;

type
  TTuiEffect = code888.tui.app.TTuiEffect;
  { T6.2 L4：按文件 lazy 决议/起 LSP server 的装配回调。返回启用后的新端口；
    nil = 未启用/失败，loop 保留原端口（恒空端口，零进程）。回调由装配
    层（launch→TLspEditorCtl）注入，loop 不反向依赖 session.lsp/client。 }
  TEditorLspEnsureFn = function(const APath: string): IEditorLspPort of object;
  { T7.4 L1：git 工作区 diff 取数（装配点注入；nil = git 不可用 → 零标记）。 }
  TEditorGitDiffFn = function(const APath: string): TEditorGitHunkArray;
  { T6.4 L2：initialize 结果原文回调（装配层持 client，loop 不反向依赖）。
    nil = 未提供（门测/纯装配），保持既有降级。 }
  TEditorLspInitJsonFn = function: string of object;
  { T6 UI 可开：运行时切换 LSP 启用态的装配回调。返回切换后的新状态
    （True=启用）。装配层持 TLspEditorCtl，loop 不反向依赖它。
    nil = 未提供（门测/纯装配），切换命令明确回灌「不可用」提示。 }
  TEditorLspToggleFn = function: Boolean of object;

type
  TuiAppLoop = class(TApp)
  private
    FSession: TuiSession;
    { G12 调用点收敛：持有四窄口 + 树折叠窄口，不再持有旧组合别名；
      方法体内 `as` 强转清零，装配期经构造一次 QI（QueryInterface，无 `as`）。 }
    FRun: IRunPort;
    FSnap: ISnapshotPort;
    FFoldPort: IFoldPort;
    FWork: IWorkspacePort;
    FTreeFold: ITreeFoldPort;
    { T-14：异步装载窄口（可选；缺省即旧同步换绑路径，门测 fake 零改）。 }
    FLoad: ILoadPort;
    { T-31：workflow 窄口（可选；缺省即 /workflow 明确不可用）。 }
    FWf: IWorkflowPort;
    { T-32：rewind 窄口（可选；缺省即 /rewind 明确不可用）。 }
    FRw: IRewindPort;
    { P2-167：折叠告警窄口（可选；同一桥 QI。缺省即无提示面，
      旧 Fake/装配零改；有口时每拍取一次新增告警 → 状态行提示）。 }
    FFoldWarnPort: IFoldWarnPort;
    { T6.2 L4：编辑器 LSP 端口（可选；缺省 = TEditorLspNullPort 零开销）。 }
    FLspPort: IEditorLspPort;
    FLspOpenPath: string;          { 当前已 DidOpen 的路径（关面 DidClose 用） }
    { T6.2 L4：开面时 lazy 起 server 的回调（nil = 默认 off，零调用）。 }
    FOnEditorLspEnsure: TEditorLspEnsureFn;
    FOnEditorGitDiff: TEditorGitDiffFn;
    FOnEditorLspInitJson: TEditorLspInitJsonFn;
    FOnEditorLspToggle: TEditorLspToggleFn;
    { T8.2 L2：崩溃恢复运行时态（loop 单点）。
      Dir = <SessionHome>/swap；Dirty 由页控编辑回调置位；LastMs/Hash
      做 2s 节流 + 内容去重；Pending 记录启动扫描到的可恢复项。 }
    FRecoveryDir: string;
    FRecoveryLastMs: QWord;
    FRecoveryLastHash: QWord;
    FRecoveryPending: Boolean;
    FRecoveryPendingPath: string;
    { T7.1 L2：AI 补丁审阅控制器（会话级单点，惰性创建；审完/退出 Free）。
      不进 session.editor（FROZEN 只许减），由 loop 在 Render 之后叠画、
      ApplyEvent 之前拦键。 }
    FAiReview: TEditorAiReviewCtl;
    { T7.1：多文件补丁提案 id 单调序列（同 loop 生命周期唯一）。 }
    FAiPatchSeq: Int64;
    { T6.3 L2b：特性请求协调器（会话级单点；与通知泵并列的响应泵用）。
      页控持有自己的补偿器实例做「弹层态」判断，loop 这一份负责 id→页转发。 }
    { 审查（2026-11-30）：**不再自持协调器**——页控是发请求方，loop 通过
      `FSession.EditorCompLspPoll/IsEnabled` 委派。此前 loop 自建一份并独占
      `Poll`（破坏性取出），页控那份发的请求响应永远落到 loop 实例被当
      「未知 id」丢弃 ⇒ 补全/定义/引用/重命名/格式化/codeAction/语义 inlay
      全部失效。删除字段后双实例问题从根上消失。 }
    FLspInitJson: string;          { 当前连接 initialize 结果（能力/触发字符单源） }
    { T6.3 L3b：hover 驻留计时（光标静止 N 毫秒后请求一次；移动即取消/重置）。
      时钟由 tick 的 ANowMs 注入，本层不 Sleep、不持线程。 }
    FHoverCaretByte: Int64;        { 上一拍光标位置（变化即重置计时） }
    FHoverDwellStart: Double;      { 静止起点（ms）；<0 = 未开始计时 }
    FHoverReqFor: Int64;           { 已为哪个 caret 位置发过请求（防重复发） }
    FHoverDwellMs: Integer;        { 驻留阈值（env 可调，默认 300） }
    FTheme: TTuiTheme;
    FCache: TLoopRenderCache;
    FLinks: TLoopLinkOverlay;
    FFold: TLoopFoldSync;
    FPump: TLoopStatePump;
    { R25 异步保存作业（写盘移出 TUI 线程；单飞 + 单次交付）。
      退出路径先排空（efQuit/Destroy）再放窄口，见 §E1.5。 }
    FSaveJob: TLoopSaveJob;
    { T8.2：异步快照写盘（1MiB 同步写 65~87ms 会卡输入；本作业移出 UI 线程）。 }
    FRecoveryJob: TRecoverySaveJob;
    { T7.4 L2：单行 blame 异步作业（libgit2 全文件归属秒级）+ 单条结果缓存
      （同 path+line 复跑零等待；文档变更/保存/外编即失效）。 }
    FBlameJob: TLoopBlameJob;
    FBlameReqPath: string;
    FBlameReqLine: Integer;
    FBlameCacheValid: Boolean;
    FBlameCachePath: string;
    FBlameCacheLine: Integer;
    FBlameCacheInfo: TGitBlameLineInfo;
    { T7.4 L3b：三方安全合并的 base = 最近一次保存/开面时的缓冲区文本；
      用来判定 incoming hunk 是否与本地未保存编辑重叠。保存快照在入队时
      抓取（异步保存期间用户可继续编辑）。 }
    FEditorBaseText: string;
    FSaveSnapshotText: string;
    { T7.4 L3c：磁盘 diff 的异步计算（Myers 大文件秒级，不能冻 UI）。 }
    FDiskDiffJob: TLoopDiskDiffJob;
    FDiskDiffPath: string;
    FDiskDiffBuffer: string;
    FDiskDiffVersion: Int64;
    FDiskDiffAutoSafe: Boolean;
    FDiskDiffBaseKnown: Boolean;
    { T2 resize 记因：最近一次 UpdateViewport 异常的原因与尺寸
      （自愈语义不变：仍 RequestRedraw，下帧 render 按不等处理自愈）。 }
    FResizeNote: TLoopResizeNote;
    { T12 resize 合并 pending：16ms 窗内只记不渲，窗外先冲旧再渲新；
      慢 tick 下多帧合并天然降级为最新一帧（不补中间帧）。 }
    FResizePending: TLoopResizeNote;
    FHasResizePending: Boolean;
    { E3-T7 文件指纹泵（外部变更检测）：观察路径 + 基线 stat + 1s 节流。
      事件只作「可能变了」信号，判据 = size/mtime 与基线不等；自写保存后
      基线静默重锚（不误报自己）；关页注销。零新线程（tick 驱动）。 }
    FWatchPath: string;
    FWatchAdded: Boolean;                { WatchAdd 成功才需 WatchRemove }
    FWatchSize, FWatchMTime: Int64;
    FWatchBaseValid: Boolean;
    FStatArmed: Boolean;
    FLastStatMs: Double;
    FStatCount: Int64;
    { U3 启动窗锚点（ElapsedMs 时钟；evPaste 噪声剥离仅窗内生效）。 }
    FStartupMs: QWord;
    { U3 首键窗一次闩：首个 evKey 即置位（吞/放均关窗，后续键直通）。 }
    FStartupKeyDone: Boolean;
    { R836 run 请求节拍踢一程（ElapsedMs 时钟；0=未踢）：Enter/续跑后本窗
      内下一 tick 用流节拍 16ms 重跑泵，turn 由运行时落账的那一拍不再空等
      空闲节拍；见 LoopTurnKickActive 与 version 常量注释。 }
    FTurnKickUntilMs: QWord;
    { R-B76：输入后的短快拍窗（见 CODE888_TUI_INPUT_KICK_MS 注）。 }
    FInputKickUntilMs: QWord;
    { D-UDS-L1 UDS 跟随链路（launch 经 SetUdsLink 一次注入；''=--local，
      本地直跑零轮询。FUdsLastPollMs=0 即从未轮询，首 tick 即到点。）
      P2-30 TCP 臂（launch 经 SetFollowTcp 一次注入；FFollowTcp=False
      即无 TCP 端点，四分支/pump 全走 UDS 旧路零变）。 }
    FUdsSock: string;
    FUdsToken: string;
    FUdsLastPollMs: QWord;
    FFollowAddr: string;
    FFollowPort: UInt16;
    FFollowTcp: Boolean;
    { R-B58：项目权限区最近一次**操作结果**（accepted/revoked N 条 / 拒绝原因）。
      常驻到下一次权限状态变化为止——走 CopyHint 只有 2 秒，实测 3 秒后
      整屏已无该回执，用户切走再回来就再也看不到自己授权了什么。 }
    FPermLastResult: string;
    { P2-161 W4 事件流驱动（长连接单帧非阻塞；与短连接组正交：
      短连接管列表/周期快照，本驱动管事件 + cursor 续传 + 去重）。
      生命周期归 loop（析构释放）；门测可经 SetEventStreamForTest 换装。 }
    FStream: TTuiEventStreamDriver;
    { E3-T3 高亮泵观测面（整数计数，无分配；门测/探针断言用）。 }
    FPumpTicks: Integer;
    FPumpLinesAdvanced: Integer;
    FPumpBudgetYields: Integer;
    FPumpCapYields: Integer;
    FPumpLastTickUs: Integer;
    FPumpLastLines: Integer;
    { E3-T3 泵计数归零（两条构造共用）。 }
    procedure ResetPumpStats;
  protected
    { R836：run 请求踢一程（Enter/续跑同口）——置踢窗锚点并调
      SyncTickCadence：踢若只在 OnTick 里应用，事件的下一轮先按旧档位（空闲
      2000ms）算轮询超时，首帧仍要等满一个空闲窗（实测 Enter→框上屏 2.0s，
      中途零字节 = 踢失效形态）；直写让下一轮 NextPollTimeout 立刻落到流
      节拍，OnTick 每拍续踢到窗过期交回仲裁（空闲闸口径不变）。 }
    procedure ArmTurnKick;
    { R-B76：输入快拍窗是否仍在（任何输入事件都会续窗）。 }
    function InputKickActive: Boolean;
    { R836：事件分派点节拍同步（输入→节拍的通用面）。输入事件把滚动流 /
      拖选自滚 / 重试倒计时 / 高亮欠账置活后，主循环下一次 NextPollTimeout
      仍按旧档（双闲 -1 → 空闲 2000ms）算超时，泵要等满一个空闲窗才推进
      动画与状态（PTY 实测 ↑/↓、Alt+↓ 落屏 2.0s = 一个空闲拍）；此处与
      OnTick 同一仲裁单源（LoopArbitrateTick 传 -1 = 只问「当前活跃面要求
      的节拍」），全闲且无踢窗时不写（OnTick 的 -1 回落仍是权威）。 }
    procedure SyncTickCadence;
    { R-B54：见实现处注释。 }
    procedure SyncProjectNote;
    procedure PumpProjectRulesRefresh;
    function EffectToPort(const E: TTuiEffect): Boolean;
    { T4.8：启动锁存终端键位表（env→caps→表， OnInit 调一次） }
    procedure LatchKeyTable;
    { T-14：装载泵（每拍先于快照泵）——取完成回执并回显失败；就绪即求
      重渲（真快照由同拍 PumpSnapshot 消费）。True = 本拍有装载状态变化。 }
    function PumpLoad: Boolean;
    { T-14：装载在飞（异步换绑）。装载中强制流节拍：首帧可见 loading，
      键入回显不等装载。 }
    function LoadingActive: Boolean;
    { R25 保存完成交付缝（单源）：AWait=False 即 OnTick 非阻塞泵（未完成返
      False）；AWait=True 即退出路径排空（轮询到写盘跑完再回）。交付一次：
      取回 core 结果 → 会话 EditorSaveFinished（失败且端口未给 note 时保底
      kEditorSaveFailNote，失败不静默）；返回 True = 本次交付了一笔
      （调用方求重渲）。 }
    function PumpEditorSave(AWait: Boolean = False): Boolean;
    { T7.4 L2：blame 结果交付（异步；完成即经 SetCopyHint 回显并写缓存）。 }
    function PumpBlame: Boolean;
    procedure EditorBlameRequest;
    { T7.4 L3c：磁盘 diff 异步结果交付（补丁 + 本地改动区间 → 审阅面板）。 }
    function PumpDiskDiff: Boolean;
    { T7.4 L3：磁盘 vs 缓冲区 diff → 复用 T7.1 审阅面板逐 hunk 采用。
      AAutoSafe=True（L3b 安全合并）按 base→buffer 本地改动预选：无重叠
      hunk 自动选中，冲突留空。 }
    procedure EditorDiskDiffOpen(AAutoSafe: Boolean);
    { T7.4：磁盘 vs 缓冲区的行级三方合并（冲突保留标准标记）→ 审阅应用。 }
    procedure EditorDiskMerge3Open;
    { 读盘 + 开面同源形状解码；失败给可展示原因。 }
    function EditorDiskReadDecoded(const APath: string;
      out ADecoded, AReason: string): Boolean;
    { E3-T7 指纹面：注册/换绑观察 + 基线采集（同路径只重锚基线，不抖
      watcher）；注册失败按「无观察」继续（节流 stat 是兜底腿）。 }
    procedure WatchArm(const APath: string);
    { 注销观察 + 清基线（关页/换文件/析构；幂等）。 }
    procedure WatchRelease;
    { E3-T7 外部变更泵（OnTick 每拍）：排空观察事件（≤8/拍）+ 1s 节流
      stat；size/mtime 与基线不等即置页面提示（同一变更只报一次）。返回
      True = 本拍有新提示（调用方求重渲）。 }
    function PumpEditorWatch(ANowMs: Double): Boolean;
    { T6.2 L4：每拍排空 publishDiagnostics → 会话页绑定 → 求重渲。 }
    function PumpEditorLsp: Boolean;
    { T7.4 L1：按路径重取 git 工作区 diff 并推入编辑页；失败/无仓库清空。 }
    procedure RefreshEditorGitMarks(const APath: string);
    { T6.3 L2b：每拍有界排空特性响应 → 转发进页控；与通知泵并列各有界。
      未启用/无 pending 时零开销（协调器早退）。 }
    function PumpLspResponses: Boolean;
    { T6.3 L2b：补全请求 params 构造（页控回调进来；UTF-16/uri 单源）。 }
    function CompLspParamsOf(const APrefix: string; AManual: Boolean): string;
    { T6.3 L3b：hover 驻留触发（每拍；光标静止超阈值且未为当前位置发过请求
      → 发一次）。返回 True = 本拍发了请求。 }
    function PumpHoverDwell(ANowMs: Double): Boolean;
    { T6.3 L3b：hover 请求 params（复用 CompLspParamsOf 的位置/uri 单源）。 }
    function HoverParamsOf: string;
    { T6.2 L4：编辑增量/保存/关面三个生命周期回调（页控经会话注入）。 }
    procedure EditorLspEdit(const APath: string; AVersion: Int64;
      const AChange: TEditorLspChange);
    procedure EditorLspSaved(const APath: string);
    procedure EditorLspClosed(const APath: string);
    { T6 UI 可开：LSP 切换后重建端口/协调器并对当前文档重发 DidOpen。
      不重走 efFileOpen（避免重复读盘覆盖未保存编辑）。 }
    procedure ApplyLspToggle(AEnabled: Boolean);
    { T5.3：缓冲恢复读文件（与 efFileOpen 同帽；状态原样回给页控）。 }
    function EditorBufferRead(const APath: string; out AText: string;
      out AStatus: TuiFileReadStatus; out AByteLen: Int64;
      out AHasNul, AValidUtf8: Boolean; out ANote: string): Boolean;
    { T8.2 L2：崩溃恢复运行时闭环。 }
    procedure EditorRecoveryInit(const AHome: string);
    procedure EditorRecoveryTick(const AHome: string);
    { T8.2：快照节流窗（CODE888_EDITOR_SWAP_INTERVAL_MS 覆盖，钳制在 recovery） }
    function RecoveryIntervalMs: Int64;
    procedure EditorRecoverySaved;
    procedure EditorRecoveryApply(AApply: Boolean);
    { T7.2 L1：选区 ask-agent → 打包 → 走既有 turn 通道。 }
    procedure EditorAiAsk(const AName: string);
    { T7.1 L2：从 agent 回复/剪贴板读补丁 → 打开逐 hunk 审阅。 }
    procedure EditorAiPatchOpen;
    { T7.3：问题面板当前诊断 → agent 解释 / 修复（复用 turn 通道）。 }
    procedure EditorAiDiag(AFix: Boolean);
    { T7.1 L2：开态拦键；返回 True 表示本键已被审阅面板消费（不进 session）。 }
    function EditorAiPatchKey(const AEv: TKeyEvent): Boolean;
    { T7.1 多文件：按 patch 目标收集基线（打开缓冲优先，否则读盘解码）。 }
    function EditorAiResolveTarget(const APatchPath: string;
      AIsCreate: Boolean; out AOpenIndex: Integer; out AResolvedPath, AText,
      ARaw: string; out AVersion: Int64; out AStatus: TuiFileReadStatus;
      out AByteLen: Int64; out AHasNul, AValidUtf8: Boolean;
      out ANote, AReason: string): Boolean;
    function EditorAiCollectBases(const APatchText: string;
      out ABases: TEditorAiBaseFileArray; out AReason: string): Boolean;
    { T7.1 多文件：预检通过后逐文件落 buffer（每文件单撤销步）。 }
    procedure EditorAiApplySet;
    { T7.1 L2：审阅 overlay 叠画（FSession.Render 之后）。 }
    procedure EditorAiPatchRender(var ABuf: TBuffer);
    { R998：外观运行时开关（单一写点 ApplyEditorOptions）。 }
    procedure EditorLookToggle(const AName: string);
    { E3-T3 高亮泵（双判据；OnTick 与门测直驱同源，门测经
      PumpHighlightForTest 传入预算）。拍内循环由纯函数 PumpShouldContinue
      裁决：预算内且未到行数上限才推进下一片。返回本拍推进的前沿行数；
      -1 = 本拍未起泵（无编辑面 / 无欠账 / 取件校验失败）。 }
    function PumpEditorHighlight(
      ABudgetUs: Integer = CODE888_TUI_EDIT_HIGHLIGHT_PUMP_BUDGET_US): Integer;
    { S24/K94 换绑同步缝：Resume/NewSession 经桥 NewBound 后镜像已就绪，
      此处经与 OnTick 同一 PumpSnapshot 缝同步换装，下帧 Render 即见，
      不再等双闲 2000ms tick；无推新即无操作。 }
    procedure PullSwitchSnapshot;
    { S24 三处会话列表同源注入（picker / completion / 左树）：一次
      ListRecent 读三处消费；左树与 picker 走同一只读面（SESSION-TREE §3）。 }
    procedure RefreshSessionLists(ARoster: Boolean = False);
    { 左树单独刷新（换绑/启动时用；不打扰 picker 开关态） }
    procedure RefreshSessionTree;
  public
    { P3-bptui：EffectToPort 直驱探针（门测经真 loop 落窄口；与
      QuitEventForTest 同形——真对象直驱，不重实现分派）。 }
    function FireEffectForTest(const E: TTuiEffect): Boolean;
    { T8.2：恢复快照一拍直驱（与 OnTick 同源单点）；AWait=False 时只投递，
      供竞态门测（在飞快照 + 保存删 swap 的顺序）。 }
    procedure FireRecoveryTickForTest(const AHome: string;
      AWait: Boolean = True; AForce: Boolean = False);
    { T8.2 门测探针：快照 worker 是否在飞（竞态窗口判定）。 }
    function RecoveryJobBusyForTest: Boolean;
    { T8.2 门测探针：等在飞快照落地（验证「没排空时 worker 会写回」）。 }
    procedure WaitRecoveryJobForTest;
    { T8.2：保存成功路径直驱（排空在飞快照 + 删 swap），竞态门测用。 }
    procedure FireRecoverySavedForTest;
    { P2-165 热切换唯一 loop 写点：别名 → 构建主题 → 会话换装 → 整屏
      重绘请求。别名非法即无操作（调用方已归一，防御性 fail-closed）。
      预览与提交共用本方法，差别只在提交额外落盘。 }
    procedure SetTheme(const AName: string);
  protected
    procedure OnInit; override;
    procedure Render(var Frame: TFrame); override;
    procedure HandleEvent(const Ev: TEvent); override;
    procedure OnTick; override;
    { t13s：把 Ctrl+C 的**退出判定**让开一次。core 的 IsQuit 把它一律判退出
      （裸 q/Q 与 Esc 被特意排除，Ctrl+C 没有），DispatchInputStep 先问
      IsQuitEvent、真就 RequestQuit ⇒ 会话侧的阶梯收不到这个键。会话阶梯会
      接住（有选区复制 / turn 在飞中断）时不判退出，让事件继续下沉；两者皆
      假时沿 core 原义（退出）——**逃生阀必须留着**，否则用户再也退不出应用。 }
    function IsQuitEvent(const Ev: TEvent): Boolean; override;
    { 空闲关闸：双闲（无滚动流/无重试倒计时）时把 core 轮询超时从 200ms
      放到 CODE888_TUI_TICK_IDLE_MS——事件仍由 PollEvent 阻塞等待即时唤醒，
      输入延迟不变；200ms 量子自唤醒从 5/s 降到 0.5/s，15s 窗 tick 期望从
      ~1 落到 ~0，关闸 0.1%（1.5 tick）下留足余量。活跃态仍走仲裁的
      16/250ms。独立命名 IdlePollTimeoutMs（core 同名函数非 virtual 不可覆盖，
      FPC 会判重复定义）；主循环实际超时走下方 OnTick 内对 IdleTickInterval
      的赋值。 }
    function IdlePollTimeoutMs: Integer;
  public
    { T6.2 L4：LSP 装配窄口（launch 一次注入；nil → 空端口兜底）。 }
    procedure SetEditorLspPort(APort: IEditorLspPort);
    { T6.2 L4：开面 lazy 决议回调（launch 注入 @LspCtl.EnsureAndPort；
      默认 off 时可不注入，零调用）。 }
    procedure SetEditorLspEnsure(AHook: TEditorLspEnsureFn);
    procedure SetEditorGitDiff(AHook: TEditorGitDiffFn);
    procedure SetEditorLspInitJson(AHook: TEditorLspInitJsonFn);
    procedure SetEditorLspToggle(AHook: TEditorLspToggleFn);
    { 空闲关闸决策的公开只读探针（单测直驱用；主循环走 OnTick 内对
      IdleTickInterval 的赋值，本体保持 protected 不扩大可见性）。 }
    function IdleTimeoutForTest: Integer;
    { R-B39：直驱一拍 OnTick 的探针（core T26 把默认 IdleTickMs 改为 0，
      “生产节拍”只在 OnTick 里写；要断言真实值必须直驱一拍）。 }
    procedure FireTickForTest;
    { t13s 同款：IsQuitEvent 决策的公开直驱探针（同 IdleTimeoutForTest 形状）。
      必须打真对象——本刀的门测价值全在「core 问出来的那个答案」上，重实现
      一遍判据等于没测。 }
    function QuitEventForTest(const Ev: TEvent): Boolean;
    { T2 resize 记因只读探针（单测直驱用；空串 = 无异常记账）。 }
    function ResizeNoteForTest: string;
    { E3-T7 指纹泵探针（单测直驱：真 loop + 假窄口；ANowMs 显示喂时钟）：
      观察路径 / stat 次数 / 泵本体。 }
    function EditorWatchPathForTest: string;
    function EditorStatCountForTest: Int64;
    { T7.1 门测：直驱 shipped 多文件开审阅（与命令分派同一实现）。 }
    procedure EditorAiPatchOpenForTest;
    { T7.4 门测：直驱 shipped 审阅叠画（语义高亮样式断言用）。 }
    procedure EditorAiPatchRenderForTest(var ABuf: TBuffer);
    function PumpEditorWatchForTest(ANowMs: Double): Boolean;
    { U3 启动窗只读探针（OnInit 锚定的 ElapsedMs；单测算窗用）。 }
    function StartupMsForTest: QWord;
    { U3 启动粘贴过滤探针（与 evPaste 同一函数；ANowMs 显示喂时钟）。 }
    function StartupPasteForTest(const AText: string; ANowMs: QWord): string;
    { G12 窄口主构造：五窄口显式注入（nil 面 fail-closed 无操作）。 }
    { T-14：ALoad 显式注入异步装载口（测试与自定义装配点）；nil 时从
      ARun 自动 QI（生产桥同体），旧调用点零变。 }
    constructor CreateWithPorts(ASession: TuiSession; ARun: IRunPort;
      ASnap: ISnapshotPort; AFold: IFoldPort; AWork: IWorkspacePort;
      ATreeFold: ITreeFoldPort; const ATheme: TTuiTheme;
      ALoad: ILoadPort = nil; AWf: IWorkflowPort = nil);
    { D-UDS-L1 UDS 跟随链路注入（launch 装配点首帧前调用一次；空串即
      --local，零轮询零噪音。会话 id 每 tick 取现绑快照，不在此快照。）
      P2-30 TCP 臂注入（launch TCP 装配点调用一次；与 SetUdsLink 正交：
      TCP 在场时四分支/pump 走 TCP 臂，UDS 字段保持本地空串）。 }
    procedure SetUdsLink(const ASockPath, AToken: string);
    procedure SetFollowTcp(const AAddr: string; APort: UInt16);
    { P2-161 W4 事件流驱动注入缝（门测直驱真 loop 泵；所有权移交 loop，
      析构释放。不注入即生产传输 `TUdsStreamTransport`）。 }
    procedure SetEventStreamForTest(AStream: TTuiEventStreamDriver);
    { D-UDS-L1 跟随轮询节流泵（OnTick 调用；到点才拨一次短连接组，
      经 FPump.PumpUdsFollow 进 surfaces）。P2-161 W4 起：同一 tick 先驱
      事件流长连接（TUI CONTRACT §58），短连接腿降为列表 + 周期快照刷新；
      事件流在场（已连或硬错闩）时跟随/错行归事件流，短腿只刷快照。 }
    procedure PumpUdsLink;
    { 只读探针（单测直驱用；空串 = 未注入即 --local）。 }
    function UdsSockForTest: string;
    { P2-30 TCP 臂只读探针（单测直驱用；False = 无 TCP 端点走 UDS 旧路）。 }
    function FollowTcpForTest: Boolean;
    { COMPAT 一版：旧组合桥转发到窄口主构造（deprecated；新代码用
      CreateWithPorts；launch 装配点经此直通；T4 去向删除，
      REMOVAL_IN 0.2.0）。 }
    constructor Create(ASession: TuiSession; ABridge: IRuntimePort;
      const ATheme: TTuiTheme);
      deprecated 'use CreateWithPorts with narrow ports (REMOVAL_IN 0.2.0)';
    destructor Destroy; override;
    { E3-T3 泵直驱探针：与 OnTick 同一个 PumpEditorHighlight（真判据、
      真态机；只注入预算，不重实现循环）。 }
    function PumpHighlightForTest(ABudgetUs: Integer): Integer;
    { E3-T3 泵观测面（只读；纯整数计数）。PumpBudgetYields/PumpCapYields
      只在本拍因对应判据让帧且仍有欠账时各计一次；PumpLastLines 为最近
      一拍推进的前沿行数。 }
    property PumpTicks: Integer read FPumpTicks;
    property PumpLinesAdvanced: Integer read FPumpLinesAdvanced;
    property PumpBudgetYields: Integer read FPumpBudgetYields;
    property PumpCapYields: Integer read FPumpCapYields;
    property PumpLastTickUs: Integer read FPumpLastTickUs;
    property PumpLastLines: Integer read FPumpLastLines;
  end;

{ E3-T3 泵双判据（纯函数；OnTick 泵与门测同源）：预算内（AElapsedUs <
  ABudgetUs）且行数未到上限（ALinesDone < ACap）才继续；恰好到任一界即停
  （到预算让帧优先）；非正预算/上限恒停（fail-closed）。 }
function PumpShouldContinue(AElapsedUs, ALinesDone, ABudgetUs,
  ACap: Integer): Boolean;

{ U3 启动粘贴过滤（纯函数；evPaste 与单测同源）。
  窗内（ANowMs-AStartupMs<=1500ms）且首 3 字节命中 LoopIsNoiseSeq
  （X10/SGR-mouse 前缀）时剥离该 3 字节前缀；其余原样返回。 }
function LoopStartupPasteFiltered(const AText: string;
  AStartupMs, ANowMs: QWord): string;

implementation


uses
  nextpas.core.exception,
  nextpas.core.text.conv,
  nextpas.core.fs,               { T8.2 L2：恢复副本写回 }
  nextpas.core.fs.path,          { T8.2 L2：swap 目录 PathJoin2 }
  nextpas.core.hash,             { T8.2 L2：WyHashStr 内容去重 }
  nextpas.core.time,             { T8.2 L2：GetTickCount64 时钟 }
  code888.tui.editor.recovery,   { T8.2 L2：swap 原子存取 }
  code888.tui.editor.ai.context, { T7.2 L1：选区上下文打包 }
  code888.tools.patch,           { T7.1：多文件 patch 目标枚举 }
  code888.tui.editor.merge3,     { T7.4：行级三方合并 }
  code888.tui.editor.options,    { R998：外观选项 + 开关字面量 }
  code888.tui.syntax,            { T7.2 L1：LangName / DetectLanguageByTool }
  nextpas.core.text.strings,
  { E3-T3 泵拍内预算计时（单调时钟；只读时钟面，无分配）。 }
  nextpas.core.time.base,
  { E2-T1 高亮泵生产/消费边（队列 + 任务记录类型与纯函数单源，
    本单元不复制队列实现；消费侧 token 映射单源在 render.TuiEditorLineTokens）。 }
  code888.tui.editor.highlight,
  { E2-T1 编辑态机类型直引（泵直取 `FSession.EditorFile` 必须是具名类型；
    类型单源在门面 `code888.tui.editor`，不重导出）。 }
  code888.tui.editor,
  { E2-T1 编辑页行文单源（打开/保存/外部编辑三处「无窄口」提示；
    不另写第二份文案）。 }
  code888.tui.session.editor,
  { G-34：帧装配三阶段计时（session-render / links-scan / cache-store）。 }
  code888.diag.profile,
  { P2-165：主题落盘（commit 分支专用；preview 零 IO）。 }
  code888.tui.themeconfig,
  { P2-163/164：终端 doctor 诊断/修复面（判据与命令文本单源在 terminal；
    env→caps 装配在 terminal.runtime；执行面在 terminal.fix）。 }
  nextpas.core.os.env,
  code888.tui.terminal,
  code888.tui.terminal.runtime,
  code888.tui.terminal.fix,
  code888.tui.cliptext,           { T7.1 L2：剪贴板读链（patch 来源） }
  code888.tui.modal,              { T7.1 L2：审阅 overlay 几何 }
  code888.tui.session.commands,   { T7.1 L2：kEditorCmdAiPatch 字面量单源 }
  code888.tui.session.view.modal, { T7.1 L2：Popup 行绘制 }
  nextpas.core.tui.style,         { T7.1 L2：StyleBg 铺底（防 overlay 残影） }
  code888.tui.editor.doc;   { T4.8：键位表枚举（loop.OnInit 装配映射） }

{ P3-bptui 判据实现（值与 protocol.types.kBreakpointHitPrefix 同源；
  全限定调用保单源，见 CONTRACT §42；parity 由 test_loop 钉同值）。
  P2-88 前缀硬字面收敛（kPrefix 手写 '__breakpoint__:' 与 protocol.types
  叶常量同值双实现，改值须双改；types 直引与 facade 引皆验证抢名回退——
  本单元接口/实现段裸 TEvent 须恒解析到 core 那份（见 tui.session 同名不同源
  注），任何 protocol 系引法皆漂实现段解析（types 直引 41 错 + facade 引
  同形错，证据见本轮 p88-gates2.log）；故判据实现保留 kPrefix 手写、
  门测侧单源化 + parity 腿改直等（改值即红；零生产边变更，零抢名风险）。 }
function LoopIsDiskMergeKey(const AEv: TKeyEvent): Boolean;
begin
  Result := (AEv.Code = kcF) and (AEv.F = 5) and (AEv.Modifiers = []);
end;

function LoopIsBreakpointHitTool(const ATool: string): Boolean;
const
  kPrefix = '__breakpoint__:';
begin
  Result := System.Copy(ATool, 1, System.Length(kPrefix)) = kPrefix;
end;

{ T6.3 L3b：驻留阈值（env 单源，构造时读一次；非法/缺省回 300ms，
  下限 50 / 上限 5000 防误配把 UI 变成请求风暴或永不触发）。 }
function HoverDwellMsFromEnv: Integer;
var
  LRaw: string;
  LVal: Integer;
begin
  Result := 300;
  LRaw := nextpas.core.os.env.GetEnv('CODE888_TUI_LSP_HOVER_MS');
  if LRaw = '' then
    Exit;
  LVal := StrToIntDef(LRaw, 300);
  if LVal < 50 then
    LVal := 50;
  if LVal > 5000 then
    LVal := 5000;
  Result := LVal;
end;

procedure TuiAppLoop.ResetPumpStats;
begin
  FPumpTicks := 0;
  FPumpLinesAdvanced := 0;
  FPumpBudgetYields := 0;
  FPumpCapYields := 0;
  FPumpLastTickUs := 0;
  FPumpLastLines := 0;
end;

constructor TuiAppLoop.CreateWithPorts(ASession: TuiSession;
  ARun: IRunPort; ASnap: ISnapshotPort; AFold: IFoldPort;
  AWork: IWorkspacePort; ATreeFold: ITreeFoldPort;
  const ATheme: TTuiTheme; ALoad: ILoadPort; AWf: IWorkflowPort);
var
  LLoad: ILoadPort;
  LWf: IWorkflowPort;
  LRw: IRewindPort;
begin
  inherited Create;
  FSession := ASession;
  FRun := ARun;
  FSnap := ASnap;
  FFoldPort := AFold;
  FWork := AWork;
  FTreeFold := ATreeFold;
  if FSession <> nil then
    FSession.EditorSetBufferReadHook(@EditorBufferRead);
  FLspPort := TEditorLspNullPort.Create as IEditorLspPort;
  FLspOpenPath := '';
  FOnEditorLspEnsure := nil;
  FOnEditorGitDiff := nil;
  FOnEditorLspInitJson := nil;
  FOnEditorLspToggle := nil;
  FRecoveryDir := '';
  FRecoveryLastMs := 0;
  FRecoveryLastHash := 0;
  FRecoveryPending := False;
  FRecoveryPendingPath := '';
  FHoverDwellMs := HoverDwellMsFromEnv;
  FLspInitJson := '';
  { T6.3 L3b：hover 驻留态重置（-1 = 未开始）。 }
  FHoverCaretByte := -1;
  FHoverDwellStart := -1;
  FHoverReqFor := -1;
  { T-14：显式注入优先；否则同一实现可暴露异步装载口（生产桥同体），
    两者皆无即沿同步 Resume/NewSession。 }
  if ALoad <> nil then
    LLoad := ALoad
  else if (ARun <> nil) and
    (ARun.QueryInterface(ILoadPort, LLoad) <> 0) then
    LLoad := nil;
  FLoad := LLoad;
  { T-31：workflow 口显式注入优先；否则从同一桥/快照实现 QI（缺省 = 不可用）。 }
  if AWf <> nil then
    LWf := AWf
  else if (ASnap <> nil) and
    (ASnap.QueryInterface(IWorkflowPort, LWf) <> 0) then
    LWf := nil;
  FWf := LWf;
  { T-32：rewind 口从同一快照实现 QI（缺省 = 不可用）。 }
  LRw := nil;
  if (ASnap <> nil) and (ASnap.QueryInterface(IRewindPort, LRw) <> 0) then
    LRw := nil;
  FRw := LRw;
  { P2-167：折叠告警口从折叠窄口实现 QI（生产桥同体；缺省 = 无提示面）。 }
  FFoldWarnPort := nil;
  if (AFold <> nil) and
    (AFold.QueryInterface(IFoldWarnPort, FFoldWarnPort) <> 0) then
    FFoldWarnPort := nil;
  FTheme := ATheme;
  FCache := TLoopRenderCache.Create;
  FLinks := TLoopLinkOverlay.Create;
  FFold := TLoopFoldSync.Create;
  FPump := TLoopStatePump.Create;
  FSaveJob := TLoopSaveJob.Create;
  FRecoveryJob := TRecoverySaveJob.Create;
  FBlameJob := TLoopBlameJob.Create;
  FDiskDiffJob := TLoopDiskDiffJob.Create;
  FDiskDiffPath := '';
  FDiskDiffBuffer := '';
  FDiskDiffVersion := 0;
  FDiskDiffAutoSafe := False;
  FDiskDiffBaseKnown := False;
  FBlameReqPath := '';
  FBlameReqLine := 0;
  FBlameCacheValid := False;
  FBlameCachePath := '';
  FBlameCacheLine := 0;
  FBlameCacheInfo := Default(TGitBlameLineInfo);
  FStream := TTuiEventStreamDriver.Create(TUdsStreamTransport.Create);
  ResetPumpStats;
  FStartupMs := 0;
  FStartupKeyDone := False;
  FTurnKickUntilMs := 0;
  FWatchPath := '';
  FWatchAdded := False;
  FWatchSize := 0;
  FWatchMTime := 0;
  FWatchBaseValid := False;
  FStatArmed := False;
  FLastStatMs := 0;
  FStatCount := 0;
  FUdsSock := '';
  FUdsToken := '';
  FUdsLastPollMs := 0;
  FFollowAddr := '';
  FFollowPort := 0;
  FFollowTcp := False;
end;

constructor TuiAppLoop.Create(ASession: TuiSession; ABridge: IRuntimePort;
  const ATheme: TTuiTheme);
var
  LRun: IRunPort;
  LSnap: ISnapshotPort;
  LFold: IFoldPort;
  LWork: IWorkspacePort;
  LTree: ITreeFoldPort;
  LLoad: ILoadPort;
  LWf: IWorkflowPort;
  LRw: IRewindPort;
  LFw: IFoldWarnPort;
begin
  inherited Create;
  { 兼容构造一次 QI 拆 narrow（QueryInterface；任一缺席即 nil
    fail-closed；nil 桥全 nil）。 }
  if ABridge <> nil then
  begin
    if ABridge.QueryInterface(IRunPort, LRun) <> 0 then
      LRun := nil;
    if ABridge.QueryInterface(ISnapshotPort, LSnap) <> 0 then
      LSnap := nil;
    if ABridge.QueryInterface(IFoldPort, LFold) <> 0 then
      LFold := nil;
    if ABridge.QueryInterface(IWorkspacePort, LWork) <> 0 then
      LWork := nil;
    if ABridge.QueryInterface(ITreeFoldPort, LTree) <> 0 then
      LTree := nil;
    if ABridge.QueryInterface(ILoadPort, LLoad) <> 0 then
      LLoad := nil;
    if ABridge.QueryInterface(IWorkflowPort, LWf) <> 0 then
      LWf := nil;
    if ABridge.QueryInterface(IRewindPort, LRw) <> 0 then
      LRw := nil;
    if ABridge.QueryInterface(IFoldWarnPort, LFw) <> 0 then
      LFw := nil;
  end;
  FSession := ASession;
  FRun := LRun;
  FSnap := LSnap;
  FFoldPort := LFold;
  FWork := LWork;
  FTreeFold := LTree;
  FLoad := LLoad;
  FWf := LWf;
  FRw := LRw;
  FFoldWarnPort := LFw;
  FLspPort := TEditorLspNullPort.Create as IEditorLspPort;
  FLspOpenPath := '';
  FOnEditorLspEnsure := nil;
  FOnEditorGitDiff := nil;
  FOnEditorLspInitJson := nil;
  FOnEditorLspToggle := nil;
  FRecoveryDir := '';
  FRecoveryLastMs := 0;
  FRecoveryLastHash := 0;
  FRecoveryPending := False;
  FRecoveryPendingPath := '';
  FHoverDwellMs := HoverDwellMsFromEnv;
  FLspInitJson := '';
  { T6.3 L3b：hover 驻留态重置（-1 = 未开始）。 }
  FHoverCaretByte := -1;
  FHoverDwellStart := -1;
  FHoverReqFor := -1;
  FTheme := ATheme;
  FCache := TLoopRenderCache.Create;
  FLinks := TLoopLinkOverlay.Create;
  FFold := TLoopFoldSync.Create;
  FPump := TLoopStatePump.Create;
  FSaveJob := TLoopSaveJob.Create;
  FRecoveryJob := TRecoverySaveJob.Create;
  FBlameJob := TLoopBlameJob.Create;
  FDiskDiffJob := TLoopDiskDiffJob.Create;
  FDiskDiffPath := '';
  FDiskDiffBuffer := '';
  FDiskDiffVersion := 0;
  FDiskDiffAutoSafe := False;
  FDiskDiffBaseKnown := False;
  FBlameReqPath := '';
  FBlameReqLine := 0;
  FBlameCacheValid := False;
  FBlameCachePath := '';
  FBlameCacheLine := 0;
  FBlameCacheInfo := Default(TGitBlameLineInfo);
  FStream := TTuiEventStreamDriver.Create(TUdsStreamTransport.Create);
  ResetPumpStats;
  FStartupMs := 0;
  FStartupKeyDone := False;
  FTurnKickUntilMs := 0;
  FWatchPath := '';
  FWatchAdded := False;
  FWatchSize := 0;
  FWatchMTime := 0;
  FWatchBaseValid := False;
  FStatArmed := False;
  FLastStatMs := 0;
  FStatCount := 0;
  FUdsSock := '';
  FUdsToken := '';
  FUdsLastPollMs := 0;
  FFollowAddr := '';
  FFollowPort := 0;
  FFollowTcp := False;
end;

{ D-UDS-L1 UDS 跟随链路注入 + 节流泵 + 只读探针（见接口注）。 }
procedure TuiAppLoop.SetUdsLink(const ASockPath, AToken: string);
begin
  FUdsSock := ASockPath;
  FUdsToken := AToken;
  FUdsLastPollMs := 0;
  { P2-161 W4：换链路即丢旧链路的 cursor/去重/硬错态（首帧重取快照）。 }
  if FStream <> nil then
    FStream.Reset;
end;

{ P2-161 W4 事件流驱动注入缝（见接口注；所有权移交 loop）。 }
procedure TuiAppLoop.SetEventStreamForTest(AStream: TTuiEventStreamDriver);
begin
  if FStream = AStream then
    Exit;
  FStream.Free;
  FStream := AStream;
end;

{ P2-30 TCP 臂注入实现（见接口注；与 SetUdsLink 正交）。 }
procedure TuiAppLoop.SetFollowTcp(const AAddr: string; APort: UInt16);
begin
  FFollowAddr := AAddr;
  FFollowPort := APort;
  FFollowTcp := (Trim(AAddr) <> '') and (APort <> 0);
end;

function TuiAppLoop.UdsSockForTest: string;
begin
  Result := FUdsSock;
end;

{ P2-30 TCP 臂只读探针（单测直驱用；False = 无 TCP 端点走 UDS 旧路）。 }
function TuiAppLoop.FollowTcpForTest: Boolean;
begin
  Result := FFollowTcp;
end;

procedure TuiAppLoop.PumpUdsLink;
var
  LNowMs: QWord;
  LSessId: string;
  LUpd: TTuiStreamUpdate;
  LNeed: Boolean;
  I: Integer;
begin
  if FSession = nil then
    Exit;
  { P2-30 TCP 臂（端点已配即 TCP 轮询：未配/缺席恒本地零噪音由泵内判；
    UDS 空串恒本地；TCP 与 UDS 正交双泵（launch 已互斥，恒至多一臂在场；
    同 tick 双到点即双泵，节流窗共享）。 }
  if FFollowTcp then
  begin
    LNowMs := ElapsedMs;
    if not TuiUdsPollDue(FUdsLastPollMs, LNowMs) then
      Exit;
    FUdsLastPollMs := LNowMs;
    LSessId := FSession.State.Status.SessionId;
    if FPump.PumpTcpFollow(FSession, FFollowAddr, FFollowPort, FFollowTcp,
      FUdsToken, LSessId) then
      FCache.RequestRedraw;
  end;
  LSessId := FSession.State.Status.SessionId;
  { P2-161 W4 事件流长连接（单帧非阻塞；与短连接组正交——短连接管列表 +
    周期快照，本臂管事件 + cursor 续传）。驱动自带退避/心跳/去重，
    空 sock 即本地零噪音。 }
  if (FStream <> nil) and
     FStream.Poll(ElapsedMs, FUdsSock, FUdsToken, LSessId, LUpd) then
  begin
    LNeed := LUpd.Changed;
    case LUpd.Route of
      urDaemon:
        begin
          if FSession.UdsError <> '' then
            FSession.ClearUdsError;
          { 快照与短连接快照同形：同一投影缝（幂等，双源不打架）。 }
          if LUpd.HasSnapshot and
             LoopFollowQueueApply(FSession, LUpd.SnapshotJson) then
            LNeed := True;
          { 对端取消事件：与快照 `cancel{cancelled}` 同一 latch 写点。 }
          for I := 0 to High(LUpd.Events) do
            if LUpd.Events[I].Kind = 'turn-cancelled' then
              FSession.NotePeerCancel;
        end;
      urHardError:
        { 硬错禁回退：错行常显（不降级本地）。 }
        FSession.SetUdsError(LUpd.Err);
      urLocal:
        begin
          if FSession.UdsError <> '' then
            FSession.ClearUdsError;
          if LoopFollowClear(FSession) then
            LNeed := True;
        end;
    end;
    if LNeed then
      FCache.RequestRedraw;
  end;
  if Trim(FUdsSock) = '' then
    Exit;
  LNowMs := ElapsedMs;
  if not TuiUdsPollDue(FUdsLastPollMs, LNowMs) then
    Exit;
  FUdsLastPollMs := LNowMs;
  { 事件流在场（已连或硬错闩）即跟随/错行单源：短连接腿只做快照刷新，
    防 5s 短拨在断线窗口把长连接刚写的排队/错行冲掉。 }
  if FPump.PumpUdsFollow(FSession, FUdsSock, FUdsToken, LSessId,
    (FStream <> nil) and (FStream.IsOpen or (FStream.HardError <> ''))) then
    FCache.RequestRedraw;
end;

destructor TuiAppLoop.Destroy;
begin
  { D-T1 退出双保险：析构前同步刷盘（正常退出必不丢；fail-soft 静默，异常不抛；
    Guard.Leave 纯终端语义不动，数据刷盘归 loop）。 }
  try
    if (FFold <> nil) and (FSession <> nil) and (FFoldPort <> nil) then
      FFold.Sync(FSession, FFoldPort);
    { 补刀 M2：析构兜底补 S45b（quit 时树脏未落盘不再丢）。 }
    if (FFold <> nil) and (FSession <> nil) and (FTreeFold <> nil) then
      FFold.SyncTree(FSession, FTreeFold);
  except
  end;
  { R25：在飞保存先排空（写盘跑完 + 交付一次），再停线放窄口。 }
  if FSaveJob <> nil then
    PumpEditorSave(True);
  EditorLspClosed(FLspOpenPath);         { T6.2 L4：析构发 didClose }
  WatchRelease;                          { E3-T7：注销观察（幂等；窄口仍在） }
  FPump.Free;
  FFold.Free;
  FLinks.Free;
  FCache.Free;
  if FRecoveryJob <> nil then
    FRecoveryJob.Free;                 { T8.2：Shutdown 内 ShutdownAndWait 排空在飞写盘 }
  if FBlameJob <> nil then
    FBlameJob.Free;                    { T7.4 L2：ShutdownAndWait 排空在飞 blame }
  if FDiskDiffJob <> nil then
    FDiskDiffJob.Free;                 { T7.4 L3c：排空在飞 diff }
  FSaveJob.Free;
  FStream.Free;
  FAiReview.Free;                      { T7.1 L2：审阅控制器（nil-safe） }
  inherited Destroy;
end;

function TuiAppLoop.QuitEventForTest(const Ev: TEvent): Boolean;
begin
  Result := IsQuitEvent(Ev);
end;

function TuiAppLoop.FireEffectForTest(const E: TTuiEffect): Boolean;
begin
  Result := EffectToPort(E);
end;

procedure TuiAppLoop.FireRecoveryTickForTest(const AHome: string;
  AWait: Boolean; AForce: Boolean);
var
  LOk: Boolean;
  LNote: string;
begin
  if AForce then
  begin
    FRecoveryLastMs := 0;              { 门测连续投递：绕过节流窗 }
    FRecoveryLastHash := 0;
  end;
  EditorRecoveryTick(AHome);
  { 默认等交付（门测确定性）；AWait=False 保留在飞，供竞态门测。 }
  if AWait and (FRecoveryJob <> nil) then
    FRecoveryJob.WaitDone(LOk, LNote);
end;

procedure TuiAppLoop.FireRecoverySavedForTest;
begin
  EditorRecoverySaved;
end;

function TuiAppLoop.RecoveryJobBusyForTest: Boolean;
begin
  Result := (FRecoveryJob <> nil) and FRecoveryJob.Busy;
end;

procedure TuiAppLoop.WaitRecoveryJobForTest;
var
  LOk: Boolean;
  LNote: string;
begin
  if FRecoveryJob <> nil then
    FRecoveryJob.WaitDone(LOk, LNote);
end;

procedure TuiAppLoop.SetTheme(const AName: string);
var
  LId: TTuiThemeId;
begin
  if not TuiThemeIdOfAlias(AName, LId) then
    Exit;
  FTheme := TuiThemeBuild(LId);
  FSession.SetTheme(FTheme, TuiThemeName(LId));
  { 渲染缓存按「文本/行号」重放；主题换装只改样式不改文本，必须显式作废
    整屏，否则首帧仍是旧配色的缓存副本。 }
  FCache.RequestRedraw;
end;

function TuiAppLoop.ResizeNoteForTest: string;
begin
  Result := LoopResizeNoteText(FResizeNote);
end;

function TuiAppLoop.EditorWatchPathForTest: string;
begin
  Result := FWatchPath;
end;

function TuiAppLoop.EditorStatCountForTest: Int64;
begin
  Result := FStatCount;
end;

function TuiAppLoop.PumpEditorWatchForTest(ANowMs: Double): Boolean;
begin
  Result := PumpEditorWatch(ANowMs);
end;

function TuiAppLoop.StartupMsForTest: QWord;
begin
  Result := FStartupMs;
end;

function TuiAppLoop.StartupPasteForTest(const AText: string;
  ANowMs: QWord): string;
begin
  Result := LoopStartupPasteFiltered(AText, FStartupMs, ANowMs);
end;

{ U3 启动窗内噪声粘贴剥离（首 3 字节 X10/SGR-mouse 前缀；余部照粘）。 }
function LoopStartupPasteFiltered(const AText: string;
  AStartupMs, ANowMs: QWord): string;
var
  Head: array[0..2] of Byte;
begin
  Result := AText;
  if (ANowMs - AStartupMs) > QWord(1500) then
    Exit;
  if Length(AText) < 3 then
    Exit;
  Head[0] := Byte(AText[1]);
  Head[1] := Byte(AText[2]);
  Head[2] := Byte(AText[3]);
  if not LoopIsNoiseSeq(Head) then
    Exit;
  Result := Copy(AText, 4, Length(AText) - 3);
end;

{ E3-T3 泵双判据（严格小于才继续；到界即让帧；非正界 fail-closed）。 }
function PumpShouldContinue(AElapsedUs, ALinesDone, ABudgetUs,
  ACap: Integer): Boolean;
begin
  Result := (ABudgetUs > 0) and (ACap > 0) and
    (AElapsedUs < ABudgetUs) and (ALinesDone < ACap);
end;

function TuiAppLoop.IsQuitEvent(const Ev: TEvent): Boolean;
begin
  { 会话尚未装配时（构造早于 OnInit 的窗口）不抢占，纯 core 语义。 }
  if (FSession <> nil) and FSession.GrabsCtrlCFromQuit(Ev) then
    Exit(False);
  Result := inherited IsQuitEvent(Ev);
end;

function TuiAppLoop.IdlePollTimeoutMs: Integer;
begin
  { T-14：装载在飞必须保持流节拍（首帧 loading 态可见 + 键入回显不等
    装载）；否则双闲才放长。 }
  if LoadingActive then
    Exit(CODE888_TUI_TICK_LOAD_MS);
  { 双闲才放长：任一活跃（滚动流/重试倒计时）即回落 core 默认仲裁，
    16/250ms 节律不受影响；FSession=nil（启动瞬态）同样回落。
    独立命名（不叫 NextPollTimeout）：core 同名非 virtual，子类同名会被
    FPC 判重复定义；本函数供单测直驱与 OnTick 内决策，主循环实际超时走
    下方对 IdleTickInterval 的赋值。 }
  if (FSession <> nil) and (not FSession.ScrollStreamActive) and
     (not FSession.RetryCountdownActive) and
     (not FSession.NeedsAnimationFrame) and
     (not FSession.Model.HasPendingMermaid) then
    Exit(CODE888_TUI_TICK_IDLE_MS);
  Result := inherited NextPollTimeout;
end;

function TuiAppLoop.IdleTimeoutForTest: Integer;
begin
  Result := IdlePollTimeoutMs;
end;

procedure TuiAppLoop.FireTickForTest;
begin
  OnTick;
end;

procedure TuiAppLoop.OnInit;
var
  LHome, LRoot: string;
begin
  inherited OnInit;
  { T-14：装载在构造期已发起（bridge BeginAsyncBound），首帧前就把轮询窗
    压到装载节拍；否则 core 主循环在输入批次后仍按默认空闲窗等待，键入
    要等装载完成才回显。 }
  if LoadingActive then
  begin
    TickInterval := CODE888_TUI_TICK_LOAD_MS;
    IdleTickInterval := CODE888_TUI_TICK_LOAD_MS;
  end;
  { t13d 动画节拍：core AnimTickInterval 默认 33ms（≈30fps），与本仓动画
    标称 15fps 不匹配。单一取 1000 div CODE888_MOTION_FPS（66ms）——节拍
    ≥ 标称 fps 的不变式，且不多画（grok AnimationConfig::tick_interval
    同式 1000/fps）。只在动画门开时经 RequestAnimationFrame 生效。 }
  AnimTickInterval := CODE888_TUI_TICK_ANIM_MS;
  { U3 启动窗锚点：首帧前记 ElapsedMs，evPaste 噪声剥离以此算窗。 }
  FStartupMs := ElapsedMs;
  FStartupKeyDone := False;
  { T4.8：终端能力 → 键位表，启动锁存一次（env→caps 单源在
    terminal.runtime；判据单源在 tui.terminal.TuiTermKeyTableOf）。
    扩展探针默认关（G19 纪律：无 DA2/XTVERSION 查询应答时按 env hint），
    tmux 下强制回退，故 xterm/screen/tmux 场景全走 Alt 回退键。
    逐键只读 FEd 上的布尔枚举，不进 typing 热路径、不每拍重算。 }
  LatchKeyTable;
  if FWork <> nil then
  begin
    LHome := FWork.SessionHome;
    LRoot := FWork.SessionRoot;
  end
  else
  begin
    LHome := '';
    LRoot := '';
  end;
  { T-14：首帧也走与 OnTick 同一快照泵（含状态条/折叠/侧栏投影）——
    异步装载下首帧即见 `[loading] ws=loading`，不再等第一次 tick。 }
  if FSnap <> nil then
    FPump.PumpSnapshot(FSession, FSnap, FWork, ElapsedMs / 1000.0, FFold,
      FFoldPort, LHome, LRoot, FUdsSock, FUdsToken, FFollowAddr, FFollowPort,
      FFollowTcp);
  { R-B52：启动时若有「待接受的项目层放宽规则」，状态行常驻提示——
    此前规则被静默剔除，用户看不出项目本想放宽什么。用常驻槽位（无 TTL）
    而非 CopyHint：后者 2 秒即过期，等于没提示。放在快照泵之后设置，
    因为泵内 AdvanceCopyHint 会消耗当拍 hint。 }
  if FSnap <> nil then
    SyncProjectNote;
  if FWork <> nil then
  begin
    FSession.SetSessionHome(FWork.SessionHome);
    FSession.SetWorkRoot(FWork.SessionRoot);
    { T8.2 L2：启动扫描 swap，有未保存编辑则给可发现的恢复提示。 }
    EditorRecoveryInit(FWork.SessionHome);
    { S45b 左栏折叠态：工作区桶、跨会话恒定 → 首帧前注一次。换绑与
      turn 收尾的 RefreshSessionTree 不重复注入，否则会把用户刚折的行
      冲回展开态。 }
    if FTreeFold <> nil then
      FSession.RestoreTreeFold(FTreeFold.TakeTreeFoldKeys);
    { SESSION-TREE 左树：首帧前注入只读 meta 镜像（否则首帧左栏空白，
      直到 /resume 或换绑才出内容）。只读面同 picker（§3）。 }
    RefreshSessionTree;
  end;
end;

procedure TuiAppLoop.Render(var Frame: TFrame);
var
  { G-34：帧装配分阶段计时（关闭态只多一次缓存布尔读）。 }
  LProf: Boolean;
  LT0: Int64;
begin
  { t13d 动画续帧：三仓同构动作（codex status_indicator_widget 在自己
    render 末尾 schedule_frame_in(32ms)；opencode spinner 定时器戳
    requestRender；grok-build schedule_tick 自续 animation_tick 臂）——
    core 已备好公开的 RequestAnimationFrame/AHasWork 钩子，code888 此前
    一次没调，节拍遂塌到空闲轮询 2000ms。
    放在 Render 而非 OnTick：DispatchNoneStep 的次序是 DispatchTick →
    ConsumeAnimationRequest，tick 内布的请求会被同一轮立刻消费掉，下一次
    NextPollTimeout 读到的仍是 AHasWork=False。
    门关（动画开关关 / turn 结束）即不再布请求 → AHasWork=False → core
    回落 CODE888_TUI_TICK_IDLE_MS，空闲 0.5/s 不变（grok TickDemand::None
    不续期、opencode dropLive 停表，同一语义）。 }
  { P2-169：帧门扩为 turn 在飞 ∨ 块 fade ∨ `▼N new` 闪烁；关闭动效/
    ReducedMotion 恒 False（模型与 anim 纯面同门）。 }
  if (FSession <> nil) and
    (FSession.NeedsAnimationFrame or FSession.Model.HasPendingMermaid) then
    RequestAnimationFrame;
  { S45 空闲帧跳过：画面未变则零拷贝清脏（core DiffInto 未脏行跳过 →
    零补丁零输出）；overlay 每帧重设。 }
  if not FCache.ShouldRepaint(FSession,
    Frame.Buffer.Width, Frame.Buffer.Height) then
  begin
    if FCache.TryIdleSkip(Frame.Buffer) then
    begin
      FLinks.ApplyToTerminal(Terminal);
      Exit;
    end;
  end;
  if FSession <> nil then
  begin
    LProf := ProfileActive;
    if LProf then
      LT0 := ProfileNowNs;
    FSession.UpdateViewport(Frame.Buffer.Width, Frame.Buffer.Height);
    { T12 尾帧冲刷：全量帧已按 Buffer 地面真值同步视口，悬空 pending
      至此收敛，直接清位（evResize 常带 RequestRedraw，故吞掉的 pending
      至多滞留一帧；空闲跳过帧尺寸与缓存一致，无 pending 可滞）。 }
    FHasResizePending := False;
    FSession.SetImageProtocol(Terminal.ImageProtocol);
    FSession.Render(Frame.Buffer);
    { T7.1 L2：补丁审阅 overlay 最后叠画（正文/补全/问题面板之后，页脚行
      之下的盒由 ModalGeom 底锚让出）。session.editor 零改动（FROZEN）。 }
    EditorAiPatchRender(Frame.Buffer);
    if LProf then
    begin
      ProfileRecord('tui.frame.session-render', ProfileNowNs - LT0);
      LT0 := ProfileNowNs;
    end;
    if FWork <> nil then
      FLinks.Scan(FSession, Frame.Buffer, FTheme,
        FWork.SessionRoot, FWork.SessionHome)
    else
      FLinks.Scan(FSession, Frame.Buffer, FTheme, '', '');
    if LProf then
    begin
      ProfileRecord('tui.frame.links-scan', ProfileNowNs - LT0);
      LT0 := ProfileNowNs;
    end;
  end
  else
    FLinks.Clear;
  FLinks.ApplyToTerminal(Terminal);
  FCache.Store(Frame.Buffer);
  if (FSession <> nil) and LProf then
    ProfileRecord('tui.frame.cache-store', ProfileNowNs - LT0);
end;

function TuiAppLoop.InputKickActive: Boolean;
begin
  Result := LoopTurnKickActive(FInputKickUntilMs, ElapsedMs);
end;

procedure TuiAppLoop.ArmTurnKick;
begin
  FTurnKickUntilMs := ElapsedMs + QWord(CODE888_TUI_TURN_KICK_MS);
  SyncTickCadence;
end;

procedure TuiAppLoop.SyncTickCadence;
var
  LNext: Integer;
begin
  if FSession = nil then
    Exit;
  { T-14：装载在飞固定装载节拍（覆盖输入后的旧档结局）。 }
  if LoadingActive then
  begin
    TickInterval := CODE888_TUI_TICK_LOAD_MS;
    Exit;
  end;
  LNext := LoopArbitrateTick(FSession.ScrollStreamActive or
    FSession.AutoScrollActive, FSession.RetryCountdownActive, -1,
    FSession.EditorHighlightActive, FSaveJob.Busy);
  { R836 踢窗优先：请求后窗内即便活跃面尚未被泵看见也用流节拍。 }
  { R-B76：输入后短窗同样快拍（批次尾部还在读缓冲）。 }
  if LoopTurnKickActive(FTurnKickUntilMs, ElapsedMs) or InputKickActive then
    LNext := CODE888_TUI_TICK_STREAM_MS;
  if LNext < 0 then
    Exit;
  TickInterval := LNext;
end;

{ T-14：装载相位读面（FLoad 缺席即 False，旧同步换绑路径零变）。 }
function TuiAppLoop.LoadingActive: Boolean;
begin
  Result := (FLoad <> nil) and (FLoad.LoadPhase = tlpLoading);
end;

{ T-14：装载完成回执泵（每拍一次；兼作桥的旧绑定回收点）。就绪小幅
  求重渲即可——真快照由同拍 PumpSnapshot 消费；失败回显到提示行。 }
function TuiAppLoop.PumpLoad: Boolean;
var
  LPhase: TTuiLoadPhase;
  LNote: string;
begin
  Result := False;
  if FLoad = nil then
    Exit;
  if not FLoad.TakeLoadCompletion(LPhase, LNote) then
    Exit;
  case LPhase of
    tlpReady:
      begin
        FCache.RequestRedraw;
        Result := True;
      end;
    tlpFailed:
      begin
        if FSession <> nil then
          FSession.SetCopyHint('session load failed: ' + LNote);
        FCache.RequestRedraw;
        Result := True;
      end;
  end;
  SyncTickCadence;
end;

{ R25：保存完成交付缝（OnTick 非阻塞泵 / 退出排空同源）。 }
function TuiAppLoop.PumpEditorSave(AWait: Boolean): Boolean;
var
  LOk: Boolean;
  LNote: string;
begin
  LOk := False;
  LNote := '';
  if AWait then
    Result := FSaveJob.WaitDone(LOk, LNote)
  else
    Result := FSaveJob.Pump(LOk, LNote);
  if not Result then
    Exit;
  if (not LOk) and (LNote = '') then
    LNote := kEditorSaveFailNote;
  if FSession <> nil then
  begin
    FSession.EditorSaveFinished(LOk, LNote);
    { T8.2 L2：保存成功即删 swap（未保存编辑已落盘，恢复记录不该残留）。 }
    if LOk then
    begin
      FEditorBaseText := FSaveSnapshotText;   { T7.4 L3b：已落盘 = 新 base }
      FSaveSnapshotText := '';
      EditorRecoverySaved;
    end;
    if LOk then
    begin
      FWatchBaseValid := False;          { 自写落盘：下个 stat 拍静默重锚 }
      EditorLspSaved(FLspOpenPath);      { T6.2 L4：保存成功发 didSave }
      RefreshEditorGitMarks(FLspOpenPath);   { T7.4 L1：落盘后标记随 HEAD 更新 }
    end;
  end;
end;

function TuiAppLoop.PumpBlame: Boolean;
var
  LOk: Boolean;
  LInfo: TGitBlameLineInfo;
begin
  Result := False;
  if (FBlameJob = nil) or (FSession = nil) then
    Exit;
  if not FBlameJob.Pump(LOk, LInfo) then
    Exit;
  Result := True;
  if LOk then
  begin
    FBlameCacheValid := True;
    FBlameCachePath := FBlameReqPath;
    FBlameCacheLine := FBlameReqLine;
    FBlameCacheInfo := LInfo;
    FSession.SetCopyHint(EditorBlameHint(FBlameReqLine, LInfo.CommitId,
      LInfo.Author, LInfo.Summary));
  end
  else
    FSession.SetCopyHint('blame: 无归属（未提交 / 非 git 仓库 / 文件不在仓内）');
end;

procedure TuiAppLoop.EditorBlameRequest;
var
  LEd: TEditorFile;
  LPath: string;
  LLine: Integer;
begin
  if FSession = nil then
    Exit;
  if FBlameJob.Busy then
  begin
    FSession.SetCopyHint('blame: 计算中…');
    Exit;
  end;
  if not FSession.EditorActive then
  begin
    FSession.SetCopyHint('blame: 未打开文件');
    Exit;
  end;
  LEd := FSession.EditorFile;
  LPath := FSession.EditorPathText;
  if (LEd = nil) or (LEd.Editor = nil) or (LPath = '') then
  begin
    FSession.SetCopyHint('blame: 未打开文件');
    Exit;
  end;
  LLine := LEd.Editor.LineOfByte(LEd.Editor.CaretByte) + 1;
  if FBlameCacheValid and (FBlameCachePath = LPath) and
    (FBlameCacheLine = LLine) then
  begin
    FSession.SetCopyHint(EditorBlameHint(LLine, FBlameCacheInfo.CommitId,
      FBlameCacheInfo.Author, FBlameCacheInfo.Summary));
    Exit;
  end;
  if not FBlameJob.Start(LPath, LLine) then
  begin
    FSession.SetCopyHint('blame: 无法启动计算');
    Exit;
  end;
  FBlameReqPath := LPath;
  FBlameReqLine := LLine;
  FSession.SetCopyHint('blame: 计算中…');
end;

function TuiAppLoop.EditorDiskReadDecoded(const APath: string;
  out ADecoded, AReason: string): Boolean;
var
  LRaw, LNote: string;
  LStatus: TuiFileReadStatus;
  LByteLen: Int64;
  LHasNul, LValidUtf8, LDecodeOk: Boolean;
  LShape: TFileShape;
begin
  ADecoded := '';
  AReason := '';
  Result := False;
  if FWork = nil then
  begin
    AReason := '不可用（无工作区窄口）';
    Exit;
  end;
  LRaw := '';
  LNote := '';
  LStatus := FWork.ReadFileText(APath, CODE888_TUI_FILE_READONLY_MAX_BYTES,
    LRaw, LByteLen, LHasNul, LValidUtf8, LNote);
  if LStatus <> tfrOk then
  begin
    if LNote = '' then
      LNote := '读取失败';
    AReason := '读取磁盘失败（' + LNote + '）';
    Exit;
  end;
  { 磁盘原文按开面同源形状（编码/EOL/BOM）解码到 UTF-8/LF，再与缓冲区比；
    否则 GBK/CRLF 会被误判为整篇变更。 }
  LShape := Default(TFileShape);
  FileShapeDecode(LRaw, LShape, ADecoded, LDecodeOk);
  if not LDecodeOk then
  begin
    ADecoded := '';
    AReason := '不可用（磁盘文本解码失败）';
    Exit;
  end;
  Result := True;
end;

procedure TuiAppLoop.EditorDiskDiffOpen(AAutoSafe: Boolean);
var
  LEd: TEditorFile;
  LPath, LDecoded, LReason: string;
begin
  if FSession = nil then
    Exit;
  if (FAiReview <> nil) and FAiReview.IsOpen then
  begin
    FSession.SetCopyHint('审阅面板已打开（空格切换 / y 应用 / n 拒绝 / Esc 中止）');
    Exit;
  end;
  LEd := FSession.EditorFile;
  if (LEd = nil) or (not LEd.IsOpen) or LEd.ReadOnly then
  begin
    FSession.SetCopyHint('请先打开一个可编辑的文件');
    Exit;
  end;
  if FWork = nil then
  begin
    FSession.SetCopyHint('冲突 diff 不可用（无工作区窄口）');
    Exit;
  end;
  if FDiskDiffJob.Busy then
  begin
    FSession.SetCopyHint('冲突 diff 计算中…');
    Exit;
  end;
  LPath := FSession.EditorPathText;
  if LPath = '' then
  begin
    FSession.SetCopyHint('冲突 diff 不可用（未打开文件）');
    Exit;
  end;
  if not EditorDiskReadDecoded(LPath, LDecoded, LReason) then
  begin
    FSession.SetCopyHint('冲突 diff ' + LReason);
    Exit;
  end;
  { T7.4 L3c：Myers 计算移出 UI 线程（实测 50k 行/1000 处改动 1.3s）。
    快照 = 路径/缓冲区全文/base/版本；期间用户编辑由版本闸取消。 }
  FDiskDiffPath := LPath;
  FDiskDiffBuffer := LEd.EditorContent;
  FDiskDiffVersion := FSession.EditorDocVersion;
  FDiskDiffAutoSafe := AAutoSafe;
  FDiskDiffBaseKnown := FEditorBaseText <> '';
  if not FDiskDiffJob.Start(LPath, FDiskDiffBuffer, LDecoded,
    FEditorBaseText, AAutoSafe) then
  begin
    FSession.SetCopyHint('冲突 diff 无法启动计算');
    Exit;
  end;
  FSession.SetCopyHint('冲突 diff 计算中…');
end;

procedure TuiAppLoop.EditorDiskMerge3Open;
var
  LEd: TEditorFile;
  LPath, LDecoded, LReason, LPatch: string;
  R: TEditorMerge3Result;
begin
  if FSession = nil then
    Exit;
  if (FAiReview <> nil) and FAiReview.IsOpen then
  begin
    FSession.SetCopyHint('审阅面板已打开（空格切换 / y 应用 / n 拒绝 / Esc 中止）');
    Exit;
  end;
  LEd := FSession.EditorFile;
  if (LEd = nil) or (not LEd.IsOpen) or LEd.ReadOnly then
  begin
    FSession.SetCopyHint('请先打开一个可编辑的文件');
    Exit;
  end;
  LPath := FSession.EditorPathText;
  if LPath = '' then
  begin
    FSession.SetCopyHint('三方合并不可用（未打开文件）');
    Exit;
  end;
  if FEditorBaseText = '' then
  begin
    FSession.SetCopyHint('三方合并不可用（缺少基线；请先保存或重开文件）');
    Exit;
  end;
  if not EditorDiskReadDecoded(LPath, LDecoded, LReason) then
  begin
    FSession.SetCopyHint('三方合并 ' + LReason);
    Exit;
  end;
  if not EditorMerge3(FEditorBaseText, LEd.EditorContent, LDecoded, R) then
  begin
    FSession.SetCopyHint('三方合并不可用（计算失败）');
    Exit;
  end;
  if not R.Ok then
  begin
    FSession.SetCopyHint('三方合并不可用 · ' + R.Reason);
    Exit;
  end;
  LPatch := EditorDiskDiffPatch(LPath, LEd.EditorContent, R.MergedText, 3);
  if LPatch = '' then
  begin
    FSession.SetCopyHint('三方合并：无变化（本地已包含磁盘改动）');
    Exit;
  end;
  if FAiReview = nil then
    FAiReview := TEditorAiReviewCtl.Create;
  if not FAiReview.Open(EditorDiskDiffFenced(LPatch), LEd.EditorContent,
    FSession.EditorDocVersion, LPath) then
  begin
    FSession.SetCopyHint('三方合并未打开 · ' + FAiReview.Reason);
    Exit;
  end;
  if R.Conflicts > 0 then
    FSession.SetCopyHint('三方合并已打开 · ' + IntToStr(R.Conflicts) +
      ' 冲突（冲突段含 <<<<<<< local / ======= / >>>>>>> disk；y 应用后手工解决）')
  else
    FSession.SetCopyHint('三方合并已打开 · 无冲突（y 应用）');
  FCache.RequestRedraw;
end;

function TuiAppLoop.PumpDiskDiff: Boolean;
var
  LOk: Boolean;
  LPatch: string;
  LRanges: TEditorLineRangeArray;
  LHunk, LSafe: Integer;
begin
  Result := False;
  if (FDiskDiffJob = nil) or (FSession = nil) then
    Exit;
  if not FDiskDiffJob.Pump(LOk, LPatch, LRanges) then
    Exit;
  Result := True;
  if not LOk then
  begin
    FSession.SetCopyHint('冲突 diff 计算失败（磁盘或内存不足）');
    Exit;
  end;
  if LPatch = '' then
  begin
    FSession.SetCopyHint('磁盘与缓冲区一致（无差异）');
    Exit;
  end;
  if FSession.EditorDocVersion <> FDiskDiffVersion then
  begin
    FSession.SetCopyHint('文档已变更，冲突 diff 已取消（请重试）');
    Exit;
  end;
  if FAiReview = nil then
    FAiReview := TEditorAiReviewCtl.Create;
  if not FAiReview.Open(EditorDiskDiffFenced(LPatch), FDiskDiffBuffer,
    FDiskDiffVersion, FSession.EditorPathText) then
  begin
    FSession.SetCopyHint('冲突 diff 未打开 · ' + FAiReview.Reason);
    Exit;
  end;
  if FDiskDiffAutoSafe then
  begin
    LHunk := 0;
    LSafe := 0;
    for LHunk := 0 to FAiReview.HunkCount - 1 do
    begin
      if FDiskDiffBaseKnown and
        (not EditorRangesTouch(LRanges, FAiReview.HunkOldStart(LHunk),
          FAiReview.HunkOldCount(LHunk))) then
      begin
        FAiReview.SetAccepted(LHunk, True);
        Inc(LSafe);
      end
      else
        FAiReview.SetAccepted(LHunk, False);
    end;
    FSession.SetCopyHint('安全合并已打开 · ' + IntToStr(LSafe) + ' 安全 / ' +
      IntToStr(FAiReview.HunkCount - LSafe) +
      ' 冲突（空格切换 / y 应用安全项 / n 拒绝 / Esc 中止）');
    FCache.RequestRedraw;
    Exit;
  end;
  FSession.SetCopyHint('冲突 diff 已打开 · ' + IntToStr(FAiReview.HunkCount) +
    ' hunk（空格切换 / y 采用磁盘 / n 拒绝 / Esc 中止）');
  FCache.RequestRedraw;
end;

{ E3-T7：注册/换绑观察 + 基线采集（同一路径只重锚基线，不抖 watcher）。
  注册失败（文件缺失/watcher 不可用）按「无观察」继续——路径记为已观察但
  不产生注销（FWatchAdded=False），1s 节流 stat 是兜底腿，观察失败不升级
  为编辑页故障（CONTRACT §E1.6）。 }
procedure TuiAppLoop.WatchArm(const APath: string);
begin
  FWatchBaseValid := False;
  FStatArmed := False;                   { 下一拍重新锚定节流时钟 }
  if (FWork = nil) or (APath = '') then
    Exit;
  if FWatchPath <> APath then
  begin
    WatchRelease;
    { 注册失败仍记路径：观察腿降级为空，节流 stat 继续兜底；否则每拍都会
      重试 WatchAdd + 重采基线（文件系统调用按帧率放大）。 }
    FWatchPath := APath;
    FWatchAdded := FWork.WatchAdd(APath);
  end;
  FWatchBaseValid := FWork.StatFile(APath, FWatchSize, FWatchMTime);
end;

procedure TuiAppLoop.WatchRelease;
begin
  if FWatchAdded and (FWatchPath <> '') and (FWork <> nil) then
    FWork.WatchRemove(FWatchPath);
  FWatchAdded := False;
  FWatchPath := '';
  FWatchSize := 0;
  FWatchMTime := 0;
  FWatchBaseValid := False;
  FStatArmed := False;
end;

function TuiAppLoop.PumpEditorWatch(ANowMs: Double): Boolean;
var
  LPath, LEvPath: string;
  LKind: TTuiWatchKind;
  LSize, LMTime: Int64;
  LDrain: Integer;
begin
  Result := False;
  if FSession = nil then
    Exit;
  if not FSession.EditorActive then
  begin
    if FWatchPath <> '' then
      WatchRelease;                      { 关页：注销（幂等），零 IO 早退 }
    FEditorBaseText := '';               { T7.4 L3b：关面清合并 base }
    Exit;
  end;
  LPath := FSession.EditorPathText;
  if LPath = '' then
    Exit;
  if FWatchPath <> LPath then
    WatchArm(LPath);                     { 首开/换文件：注册 + 基线 }
  if FWork = nil then
    Exit;
  { 排空观察事件（≤8/拍；积压由后续拍取完）。事件只作「可能变了」信号，
    判据仍是下面的 stat 对比——事件合并/丢失时 stat 兜底不漏报。 }
  LDrain := 0;
  while LDrain < 8 do
  begin
    if not FWork.WatchPoll(LEvPath, LKind) then
      Break;
    Inc(LDrain);
  end;
  if not FStatArmed then
  begin
    FLastStatMs := ANowMs;               { 首拍只锚时钟，不额外 stat }
    FStatArmed := True;
    Exit;
  end;
  if ANowMs - FLastStatMs < CODE888_TUI_EDITOR_STAT_INTERVAL_MS then
    Exit;                                { 节流：≥1s 才 stat 一次 }
  FLastStatMs := ANowMs;
  Inc(FStatCount);
  if FWork.StatFile(FWatchPath, LSize, LMTime) then
  begin
    if not FWatchBaseValid then
    begin
      FWatchSize := LSize;               { 基线补齐（首开缺失/删除后重现） }
      FWatchMTime := LMTime;
      FWatchBaseValid := True;
    end
    else if (LSize <> FWatchSize) or (LMTime <> FWatchMTime) then
    begin
      FWatchSize := LSize;               { 基线前移：同一变更只报一次 }
      FWatchMTime := LMTime;
      FSession.EditorNoteExternalChange(True);
      Result := True;
    end;
  end
  else if FWatchBaseValid then
  begin
    FWatchBaseValid := False;            { 文件被删：报一次「外部已变更」 }
    FSession.EditorNoteExternalChange(True);
    Result := True;
  end;
end;

{ T6.2 L4：LSP 端口装配。恒非 nil（未启用/失败回落 TEditorLspNullPort），
  逐 tick 轮询零开销。 }
procedure TuiAppLoop.SetEditorLspPort(APort: IEditorLspPort);
begin
  if APort <> nil then
    FLspPort := APort
  else
    FLspPort := TEditorLspNullPort.Create as IEditorLspPort;
  { T6.3 L2b：协调器跟随端口重建（旧 pending 全部取消），页控同步换端口。
    能力门要等 initialize 结果到达才开（未就绪 = 全关 = 零请求）。 }
  FLspInitJson := '';
  { T6.3 L3b：hover 驻留态重置（-1 = 未开始）。 }
  FHoverCaretByte := -1;
  FHoverDwellStart := -1;
  FHoverReqFor := -1;
  if FSession <> nil then
  begin
    FSession.EditorSetLspEditHook(@EditorLspEdit);
    FSession.EditorCompLspSetPort(FLspPort);
    { 能力门用端口快照（bridge 已 RefreshReady，O(1)）。此处 AInitResultJson
      传空是**初始态**（server 尚未握手）；efFileOpen 的 ensure 成功后会经
      FOnEditorLspInitJson 回调取到真 initialize 原文，再调本门完成
      legend / triggerCharacters / documentSymbolProvider 的精确使能。 }
    FSession.EditorCompLspSetCapabilities(FLspPort.Capabilities, '');

    FSession.EditorCompLspSetParamsHook(@CompLspParamsOf);
  end;
end;

function TuiAppLoop.EditorBufferRead(const APath: string; out AText: string;
  out AStatus: TuiFileReadStatus; out AByteLen: Int64;
  out AHasNul, AValidUtf8: Boolean; out ANote: string): Boolean;
begin
  AText := '';
  AByteLen := 0;
  AHasNul := False;
  AValidUtf8 := False;
  ANote := '';
  AStatus := tfrIoError;
  if (FWork = nil) or (APath = '') then
    Exit(False);
  AStatus := FWork.ReadFileText(APath, CODE888_TUI_FILE_READONLY_MAX_BYTES,
    AText, AByteLen, AHasNul, AValidUtf8, ANote);
  Result := True;
end;

procedure TuiAppLoop.SetEditorLspEnsure(AHook: TEditorLspEnsureFn);
begin
  FOnEditorLspEnsure := AHook;
end;

procedure TuiAppLoop.SetEditorGitDiff(AHook: TEditorGitDiffFn);
begin
  FOnEditorGitDiff := AHook;
end;

procedure TuiAppLoop.RefreshEditorGitMarks(const APath: string);
var
  LHunks: TEditorGitHunkArray;
begin
  if FSession = nil then
    Exit;
  LHunks := nil;
  if Assigned(FOnEditorGitDiff) and (APath <> '') then
    LHunks := FOnEditorGitDiff(APath);
  FSession.EditorSetGitMarks(LHunks);
  { T7.4 L2：文档基线变了（开面/保存/外编），上一次 blame 结果不可复用。 }
  FBlameCacheValid := False;
  FBlameCachePath := '';
  FBlameCacheLine := 0;
end;

procedure TuiAppLoop.SetEditorLspInitJson(AHook: TEditorLspInitJsonFn);
begin
  FOnEditorLspInitJson := AHook;
end;

procedure TuiAppLoop.SetEditorLspToggle(AHook: TEditorLspToggleFn);
begin
  FOnEditorLspToggle := AHook;
end;

{ T6.3 L2b：补全请求 params 构造（页控回调进来）。UTF-16 position 用
  bridge 的 LspUtf16ColOfByte（与 didChange/诊断同一换算口径），uri 用
  当前打开面的 LspPathToUri（与 DidOpen 同源，避免相对/绝对两形不一致）。 }
function TuiAppLoop.CompLspParamsOf(const APrefix: string;
  AManual: Boolean): string;
var
  LB: IJsonBuilder;
  LRow, LCol: Integer;
  LLinePrefix: string;
  LCaretByte: Int64;
  LUri: string;
  LIsTrigger: Boolean;
begin
  Result := '';
  if (FSession = nil) or (not FSession.EditorActive) then
    Exit;
  if FLspOpenPath = '' then
    Exit;
  LUri := LspPathToUri(FLspOpenPath);
  if LUri = '' then
    Exit;
  FSession.EditorCompLspCaret(LRow, LCol, LLinePrefix, LCaretByte);
  LIsTrigger := (APrefix <> '') and
    EditorLspCompletionIsTriggerChar(FLspInitJson,
      APrefix[System.Length(APrefix)]);
  LB := JsonBuilder(320);
  LB.BeginObject;
  LB.Key('textDocument');
  LB.BeginObject;
  LB.Key('uri'); LB.Str(LUri);
  LB.EndObject;
  LB.Key('position');
  LB.BeginObject;
  LB.Key('line'); LB.Int(LRow);
  LB.Key('character');
  LB.Int(EditorLspUtf16ColOfByte(LLinePrefix, System.Length(LLinePrefix)));
  LB.EndObject;
  LB.Key('context');
  LB.BeginObject;
  if LIsTrigger then
  begin
    LB.Key('triggerKind'); LB.Int(2);
    LB.Key('triggerCharacter'); LB.Str(APrefix[System.Length(APrefix)]);
  end
  else
    LB.Key('triggerKind'); LB.Int(1);
  LB.EndObject;
  LB.EndObject;
  Result := LB.ToString;
end;

{ T6.3 L3b：hover 请求 params。与补全共用 uri/位置单源（LspPathToUri +
  EditorLspUtf16ColOfByte），只是没有 context（hover 无触发字符语义）。 }
function TuiAppLoop.HoverParamsOf: string;
var
  LB: IJsonBuilder;
  LRow, LCol: Integer;
  LLinePrefix: string;
  LCaretByte: Int64;
  LUri: string;
begin
  Result := '';
  if (FSession = nil) or (not FSession.EditorActive) then
    Exit;
  if FLspOpenPath = '' then
    Exit;
  LUri := LspPathToUri(FLspOpenPath);
  if LUri = '' then
    Exit;
  FSession.EditorCompLspCaret(LRow, LCol, LLinePrefix, LCaretByte);
  LB := JsonBuilder(256);
  LB.BeginObject;
  LB.Key('textDocument');
  LB.BeginObject;
  LB.Key('uri'); LB.Str(LUri);
  LB.EndObject;
  LB.Key('position');
  LB.BeginObject;
  LB.Key('line'); LB.Int(LRow);
  LB.Key('character');
  LB.Int(EditorLspUtf16ColOfByte(LLinePrefix, System.Length(LLinePrefix)));
  LB.EndObject;
  LB.EndObject;
  Result := LB.ToString;
end;

{ T6.3 L3b：hover 驻留触发。三条闸（缺一不发）：
  ① 能力门（页面 HoverStart 内部再判一次，这里先早退省参数构造）；
  ② 光标必须静止 ≥ FHoverDwellMs；
  ③ 同一 caret 位置只发一次（防每拍重发；移动后重新计时）。
  光标一变即关闭已有浮层（旧位置的 hover 内容留着是错的）。 }
function TuiAppLoop.PumpHoverDwell(ANowMs: Double): Boolean;
var
  LCaret: Int64;
  LRow, LCol: Integer;
  LPrefix, LParams: string;
  LWantHover, LWantSig: Boolean;
begin
  Result := False;
  if (FSession = nil) or (not FSession.EditorActive) then
  begin
    FHoverCaretByte := -1;
    FHoverDwellStart := -1;
    FHoverReqFor := -1;
    Exit;
  end;
  FSession.EditorCompLspCaret(LRow, LCol, LPrefix, LCaret);
  if LCaret <> FHoverCaretByte then
  begin
    { 光标移动：关浮层、重置计时、允许为新位置再发一次。 }
    if FSession.EditorHoverActive then
      FSession.EditorHoverClose;
    { signature 同样按 caret 移动失效：参数上下文已变，旧签名必错。 }
    if FSession.EditorSignatureLspActive then
      FSession.EditorSignatureLspClose;
    FHoverCaretByte := LCaret;
    FHoverDwellStart := ANowMs;
    FHoverReqFor := -1;
    Exit;
  end;
  if FHoverDwellStart < 0 then
  begin
    FHoverDwellStart := ANowMs;
    Exit;
  end;
  if FHoverReqFor = LCaret then
    Exit;                              { 该位置已发过，不重复 }
  if (ANowMs - FHoverDwellStart) < FHoverDwellMs then
    Exit;                              { 还没驻留够 }
  if FSession = nil then
    Exit;
  { hover 与 signature 共用同一次驻留：同一 caret、同一参数构造单源，
    但各自独立的能力门与协调层槽（signature 另有「在 '(' 内」的上下文闸，
    由页控在 SignatureLspStart 内部判——只有它拿得到 caret 窗口）。 }
  LWantHover := FSession.EditorCompLspIsEnabled(elfHover);
  LWantSig := FSession.EditorCompLspIsEnabled(elfSignature);
  if not (LWantHover or LWantSig) then
    Exit;
  { 两者的 params 完全相同（同 uri / 同 position / 都无 context），只构造一次。
    原实现对每个特性各调一次 HoverParamsOf，等于每次驻留多跑一遍
    LspPathToUri + JSON 构造。 }
  LParams := HoverParamsOf;
  if LParams = '' then
    Exit;
  if LWantHover then
  begin
    FSession.EditorHoverStart(LParams);
    Result := True;
  end;
  if LWantSig then
  begin
    FSession.EditorSignatureLspStart(LParams);
    Result := True;
  end;
  { T6.4 L1：语义 token / inlay hints 是**文档级**结果，与 hover 共用同一次
    驻留触发（不在逐键热路径）。两者各自有独立能力门与协调器槽；页控内部
    再按 env 默认关开关早退。参数只需 textDocument.uri，复用同一份 LParams。 }
  if FSession.EditorCompLspIsEnabled(elfSemanticTokens) then
  begin
    FSession.EditorSemanticStart(LParams);
    Result := True;
  end;
  if FSession.EditorCompLspIsEnabled(elfInlayHint) then
  begin
    FSession.EditorInlayStart(LParams);
    Result := True;
  end;
  FHoverReqFor := LCaret;
end;

{ T6.2 L4：每拍排空业务通知。bridge 已吞掉 code888/serverRestarted 与
  code888/serverRequest，这里只会看到 publishDiagnostics 等 LSP 通知；
  页内 ApplyDiagnosticPublish 按绑定 URI 过滤（异文件零副作用）。 }
function TuiAppLoop.PumpEditorLsp: Boolean;
var
  LMethod, LParams: string;
begin
  Result := False;
  if (FLspPort = nil) or (FSession = nil) then
    Exit;
  while FLspPort.TryTakeNotification(LMethod, LParams) do
    if LMethod = 'textDocument/publishDiagnostics' then
      if FSession.EditorApplyDiagnosticPublish(LParams) then
        Result := True;
end;

{ T6.3 L2b：每拍有界排空特性响应。协调器单槽 + gen 已做三重丢弃
  （unknown/stale/畸形），这里只做「按 feature 转发进页」。有界 64/拍与
  通知泵同口径；剩余留下拍，绝不阻塞 UI 帧。 }
function TuiAppLoop.PumpLspResponses: Boolean;
var
  LResults: TEditorLspResultArray;
  LDefEffects: array[0..0] of TTuiEffect;
  LI: Integer;
begin
  Result := False;
  if FSession = nil then
    Exit;
  { AValidateStale=False：pos/version 二次校验由页控按自己的弹层态做
    （协调器不知道弹层开关），这里只按 id/gen 丢弃。 }
  if FSession.EditorCompLspPoll(0, 0, False, LResults) = 0 then
    Exit;
  LDefEffects[0] := Default(TTuiEffect);
  for LI := 0 to System.Length(LResults) - 1 do
  begin
    if LResults[LI].Feature = elfCompletion then
    begin
      if FSession.EditorApplyLspResult(LResults[LI]) then
        Result := True;
    end
    else if LResults[LI].Feature = elfHover then
    begin
      { hover 结果：页控自己按 (pos, version) 判陈旧并决定是否显示；
        任何成功/失败都算「本拍有 LSP 活动」，求重渲。 }
      FSession.EditorHoverApply(LResults[LI]);
      Result := True;
    end
    else if LResults[LI].Feature = elfSignature then
    begin
      FSession.EditorSignatureLspApply(LResults[LI]);
      Result := True;
    end
    else if LResults[LI].Feature = elfDefinition then
    begin
      { definition：跳转由页控执行（同文件 MoveTo / 跨文件 efFileOpen），
        effect 数组交给既有 effect 出口，不在这里直接开文件。 }
      FSession.EditorDefinitionApply(LResults[LI], LDefEffects);
      Result := True;
    end
    else if LResults[LI].Feature = elfReferences then
    begin
      FSession.EditorReferencesApply(LResults[LI]);
      Result := True;
    end
    else if LResults[LI].Feature = elfDocumentSymbol then
    begin
      FSession.EditorOutlineApply(LResults[LI]);
      Result := True;
    end
    else if LResults[LI].Feature = elfRename then
    begin
      FSession.EditorRenameApply(LResults[LI]);
      Result := True;
    end
    else if LResults[LI].Feature = elfCodeAction then
    begin
      FSession.EditorActionApply(LResults[LI]);
      Result := True;
    end
    else if LResults[LI].Feature = elfFormat then
    begin
      FSession.EditorFormatApply(LResults[LI]);
      Result := True;
    end
    else if LResults[LI].Feature = elfSemanticTokens then
    begin
      FSession.EditorSemanticApply(LResults[LI]);
      Result := True;
    end
    else if LResults[LI].Feature = elfInlayHint then
    begin
      FSession.EditorInlayApply(LResults[LI]);
      Result := True;
    end;
  end;
end;

{ T6.2 L4：编辑增量（页控 AfterEdit 单写点经会话转发过来）。 }
procedure TuiAppLoop.EditorLspEdit(const APath: string; AVersion: Int64;
  const AChange: TEditorLspChange);
begin
  if (FLspPort <> nil) and (APath <> '') then
    FLspPort.DidChange(APath, AVersion, AChange);
end;

{ T6.2 L4：保存成功交付后发 didSave（失败不报）。 }
procedure TuiAppLoop.EditorLspSaved(const APath: string);
begin
  if (FLspPort <> nil) and (APath <> '') then
    FLspPort.DidSave(APath);
end;

procedure TuiAppLoop.ApplyLspToggle(AEnabled: Boolean);
var
  LPath: string;
  LNewPort: IEditorLspPort;
begin
  { 先对旧文档发 didClose（只发实际 DidOpen 过的路径），再换端口。 }
  LPath := FLspOpenPath;
  EditorLspClosed(LPath);
  LNewPort := nil;
  if AEnabled and Assigned(FOnEditorLspEnsure) and (LPath <> '') then
    LNewPort := FOnEditorLspEnsure(LPath);
  if LNewPort = nil then
    LNewPort := TEditorLspNullPort.Create as IEditorLspPort;
  { 复用既有装配点：重建协调器 + 页控换端口 + 能力门（空原文=未握手全关）。 }
  SetEditorLspPort(LNewPort);
  if not AEnabled then
  begin
    FLspInitJson := '';
    if FSession <> nil then
      FSession.SetCopyHint('LSP 已关闭（编辑器继续可用，零进程）');
    Exit;
  end;
  if Assigned(FOnEditorLspInitJson) then
    FLspInitJson := FOnEditorLspInitJson();
  if FSession <> nil then
    FSession.EditorCompLspSetCapabilities(LNewPort.Capabilities, FLspInitJson);
  if (LPath <> '') and (FSession <> nil) then
  begin
    LNewPort.DidOpen(LPath, FSession.EditorContentText,
      code888.tools.lsp.codec.LspLanguageForFile(LPath));
    FLspOpenPath := LPath;
  end;
  if FSession <> nil then
  begin
    if FLspInitJson <> '' then
      FSession.SetCopyHint('LSP 已开启 · server 就绪')
    else
      FSession.SetCopyHint('LSP 已开启 · 未检测到对应语言的 server（编辑器照常可用）');
  end;
end;

function TuiAppLoop.RecoveryIntervalMs: Int64;
var
  LRaw: string;
  LVal: Int64;
begin
  Result := kEditorRecoveryIntervalMs;
  LRaw := nextpas.core.os.env.GetEnv('CODE888_EDITOR_SWAP_INTERVAL_MS');
  if LRaw = '' then
    Exit;
  LVal := StrToInt64Def(LRaw, Result);
  Result := EditorRecoveryClampInterval(LVal);
end;

procedure TuiAppLoop.EditorRecoveryInit(const AHome: string);
var
  LArr: TEditorRecoveryArray;
  LNow: Int64;
begin
  if AHome = '' then
    Exit;
  FRecoveryDir := PathJoin2(AHome, 'swap');
  LNow := Int64(GetTickCount64);
  LArr := EditorRecoveryScan(FRecoveryDir, LNow);
  if System.Length(LArr) > 0 then
  begin
    FRecoveryPending := True;
    FRecoveryPendingPath := LArr[0].Path;
    if FSession <> nil then
      FSession.SetCopyHint('检测到上次未保存的编辑 · 命令面板输「恢复」可还原');
  end;
end;

procedure TuiAppLoop.EditorRecoveryTick(const AHome: string);
var
  LNowMs, LNow: Int64;
  LPath, LContent: string;
  LHash: QWord;
  LRec: TEditorRecoveryRecord;
begin
  if FRecoveryDir = '' then
    EditorRecoveryInit(AHome);
  if (FRecoveryDir = '') or (FSession = nil) then
    Exit;
  LNowMs := Int64(GetTickCount64);
  { 性能红线（R997）：前置闸门只含时间 + 脏态；返回 False 时连
    EditorContentText / WyHashStr 都不调用（1MiB 拷贝+哈希 ≈615µs，
    不得每拍执行）。判据单源在 editor.recovery，门测直测。 }
  if not EditorRecoveryGateOpen(FSession.EditorDirtyKind,
    LNowMs, Int64(FRecoveryLastMs), RecoveryIntervalMs) then
    Exit;
  LPath := FSession.EditorPathText;
  if LPath = '' then
    Exit;
  LContent := FSession.EditorContentText;
  LHash := WyHashStr(LContent, 0);
  { 节流/脏态/内容去重的判据单源在 editor.recovery（门测直测）。 }
  if not EditorRecoveryShouldSnapshot(FSession.EditorDirtyKind,
    LNowMs, Int64(FRecoveryLastMs), LHash, FRecoveryLastHash,
    RecoveryIntervalMs) then
  begin
    { 内容未变但已过节流窗：只推进时间，不写盘、不重置 hash。 }
    if (FRecoveryLastMs <> 0) and
      (LNowMs - Int64(FRecoveryLastMs) >= RecoveryIntervalMs) and
      (LHash = FRecoveryLastHash) then
      FRecoveryLastMs := LNowMs;
    Exit;
  end;
  LNow := LNowMs;
  LRec.Path := LPath;
  LRec.Content := LContent;
  { T8.2 补齐：快照记录真实光标与文档版本（原写死 0 → 恢复后光标总在
    文件头、版本闸失准）。读口经页控公开面，未开面/无 buffer 时 fail-soft 回 0。 }
  LRec.CaretByte := 0;
  LRec.DocVersion := 0;
  if FSession <> nil then
  begin
    LRec.DocVersion := FSession.EditorDocVersion;
    if (FSession.EditorFile <> nil) and (FSession.EditorFile.Editor <> nil) then
      LRec.CaretByte := FSession.EditorFile.Editor.CaretByte;
  end;
  LRec.TimestampMs := LNow;
  { T8.2：投递异步 worker（1MiB 写 65~87ms 移出 UI 线程）；乐观推进
    「上次时间/哈希」避免每拍重复投递，Pump 失败时清哈希令下拍重试。 }
  if FRecoveryJob.Start(FRecoveryDir, LRec) then
  begin
    FRecoveryLastMs := LNowMs;
    FRecoveryLastHash := LHash;
  end;
  { 投递失败（在飞/线程不可起）fail-soft：下一节流窗重试，不打断输入。 }
end;

procedure TuiAppLoop.EditorRecoverySaved;
var
  LOk: Boolean;
  LNote: string;
begin
  FRecoveryLastHash := 0;
  { T8.2：先排空在飞快照再删——否则删后 worker 完成会把脏 swap 写回。 }
  if FRecoveryJob <> nil then
    FRecoveryJob.WaitDone(LOk, LNote);
  if (FRecoveryDir <> '') and (FSession <> nil) then
    EditorRecoveryDelete(FRecoveryDir, FSession.EditorPathText);
end;

procedure TuiAppLoop.EditorRecoveryApply(AApply: Boolean);
var
  LRec: TEditorRecoveryRecord;
  LNow: Int64;
  LRestored: string;
  LShape: TFileShape;
  LOk: Boolean;
  LNote: string;
begin
  if (FRecoveryDir = '') or (not FRecoveryPending) then
  begin
    if FSession <> nil then
      FSession.SetCopyHint('没有可恢复的未保存编辑');
    Exit;
  end;
  LNow := Int64(GetTickCount64);
  if not EditorRecoveryLoad(FRecoveryDir, FRecoveryPendingPath, LNow,
    LRec) then
  begin
    FRecoveryPending := False;
    if FSession <> nil then
      FSession.SetCopyHint('恢复记录已失效（损坏或超期），已忽略');
    Exit;
  end;
  if AApply then
  begin
    { 恢复 = 把快照内容写到 **.recovered 副本**，绝不覆盖磁盘原件
      （原件可能已被用户/外部编辑器改过；覆盖会造成二次数据丢失）。
      T8.2 补齐文件形状：副本按**原件当前形状**（编码/EOL/BOM）写回，
      否则 GBK/CRLF 文件的恢复副本会变成 UTF-8/LF，用户替换后形状被改。
      原件不存在/不可读 → 默认 UTF-8/LF/无 BOM（fail-soft，仍写出内容）。 }
    LRestored := LRec.Path + '.recovered';
    try
      LShape := FileShapeOf(feLf, False);
      if Exists(LRec.Path) then
        try
          LShape := FileShapeCapture(ReadFileTextVerbatim(LRec.Path));
        except
          { 读原件失败：保持默认形状，不阻断恢复 }
        end;
      WriteFileText(LRestored, FileShapeEncode(LRec.Content, LShape));
      if FSession <> nil then
        FSession.SetCopyHint('已恢复到副本 ' + LRestored + '（原件未改动）');
    except
      if FSession <> nil then
        FSession.SetCopyHint('恢复写副本失败（原 swap 保留）');
      Exit;
    end;
  end
  else if FSession <> nil then
    FSession.SetCopyHint('已丢弃未保存编辑的恢复记录');
  { T8.2：先排空在飞快照再删（异步化后 worker 可能仍持有同一路径）。 }
  if FRecoveryJob <> nil then
    FRecoveryJob.WaitDone(LOk, LNote);
  EditorRecoveryDelete(FRecoveryDir, FRecoveryPendingPath);
  FRecoveryPending := False;
  FRecoveryPendingPath := '';
end;

procedure TuiAppLoop.EditorAiAsk(const AName: string);
var
  LEd: TEditorFile;
  LCtx: TEditorAiContext;
  LPrompt: string;
  LSelStart, LSelEnd: Integer;
  LAction: TEditorAiAction;
begin
  if FSession = nil then
    Exit;
  LAction := EditorAiActionOf(AName);
  if LAction = eaaNone then
    Exit;
  if FRun = nil then
  begin
    FSession.SetCopyHint('问 agent 不可用（会话未装配）');
    Exit;
  end;
  LEd := FSession.EditorFile;
  if (LEd = nil) or (LEd.Editor = nil) or (not LEd.IsOpen) then
  begin
    FSession.SetCopyHint('请先打开一个文件');
    Exit;
  end;
  { 空选区明确拒绝，不把整篇文档偷偷塞进 turn。 }
  LCtx.SelectedText := LEd.SelectedText;
  if LCtx.SelectedText = '' then
  begin
    FSession.SetCopyHint('请先在编辑器里选中一段代码');
    Exit;
  end;
  LEd.Editor.SelectionSpan(LSelStart, LSelEnd);
  LCtx.Path := FSession.EditorPathText;
  LCtx.Lang := LangName(DetectLanguageByTool('', LCtx.Path));
  LCtx.StartLine := LEd.Editor.LineOfByte(LSelStart);
  LCtx.EndLine := LEd.Editor.LineOfByte(LSelEnd);
  LCtx.Action := LAction;
  if not EditorAiBuildContext(LCtx, LPrompt) then
  begin
    FSession.SetCopyHint('选区过大或上下文无效，已取消（上限 256 KiB）');
    Exit;
  end;
  { 复用既有 turn 通道：编辑器与 agent 同会话，无需新 port / effect。 }
  FSession.ClearCancelNote;
  FSession.ClearPeerCancelNote;
  ArmTurnKick;
  FRun.RunRequest(LPrompt);
  FSession.SetCopyHint('已把选区上下文交给 agent · ' +
    EditorAiActionTitle(LAction));
end;

function LoopAiPathStrip(const APath: string): string;
begin
  Result := APath;
  while (System.Length(Result) > 2) and (Result[1] = '.') and
    (Result[2] = '/') do
    Delete(Result, 1, 2);
end;

{ patch 路径与页内缓冲路径的匹配：精确优先，其次唯一后缀（相对/绝对差异）。
  两侧都去前导 './'；不做大小写折叠（POSIX）。 }
function LoopAiPathMatches(const ABufferPath, APatchPath: string): Boolean;
var
  LB, LP: string;
begin
  Result := False;
  LB := LoopAiPathStrip(ABufferPath);
  LP := LoopAiPathStrip(APatchPath);
  if (LB = '') or (LP = '') then
    Exit;
  if LB = LP then
    Exit(True);
  if (System.Length(LB) > System.Length(LP)) and
    (System.Copy(LB, System.Length(LB) - System.Length(LP),
      System.Length(LP) + 1) = '/' + LP) then
    Exit(True);
  if (System.Length(LP) > System.Length(LB)) and
    (System.Copy(LP, System.Length(LP) - System.Length(LB),
      System.Length(LB) + 1) = '/' + LB) then
    Exit(True);
end;

{ 一个补丁目标当前正文/版本与打开源：已开缓冲优先（含未保存正文），否则
  经工作区窄口语义同源读盘（形状解码到 UTF-8/LF）。新建文件缺失 = 空基线。 }
function TuiAppLoop.EditorAiResolveTarget(const APatchPath: string;
  AIsCreate: Boolean; out AOpenIndex: Integer; out AResolvedPath, AText,
  ARaw: string; out AVersion: Int64; out AStatus: TuiFileReadStatus;
  out AByteLen: Int64; out AHasNul, AValidUtf8: Boolean;
  out ANote, AReason: string): Boolean;
var
  LI, LCount: Integer;
  LDecodeOk: Boolean;
  LShape: TFileShape;
begin
  Result := False;
  AOpenIndex := -1;
  AResolvedPath := APatchPath;
  AText := '';
  ARaw := '';
  AVersion := 0;
  AStatus := tfrIoError;
  AByteLen := 0;
  AHasNul := False;
  AValidUtf8 := False;
  ANote := '';
  AReason := '';
  if FSession <> nil then
  begin
    AOpenIndex := FSession.EditorFindBuffer(APatchPath);
    if AOpenIndex < 0 then
    begin
      LCount := FSession.EditorBufferCount;
      for LI := 0 to LCount - 1 do
        if LoopAiPathMatches(FSession.EditorBufferPathAt(LI), APatchPath) then
        begin
          AOpenIndex := LI;
          Break;
        end;
    end;
  end;
  if AOpenIndex >= 0 then
  begin
    if FSession.EditorBufferReadOnlyAt(AOpenIndex) then
    begin
      AReason := '只读文件不能应用补丁（' + APatchPath + '）';
      Exit;
    end;
    AResolvedPath := FSession.EditorBufferPathAt(AOpenIndex);
    AText := FSession.EditorBufferContentAt(AOpenIndex);
    AVersion := FSession.EditorBufferDocVersionAt(AOpenIndex);
    AStatus := tfrOk;
    AValidUtf8 := True;
    Result := True;
    Exit;
  end;
  if FWork = nil then
  begin
    AReason := '补丁审阅不可用（无工作区窄口）';
    Exit;
  end;
  AStatus := FWork.ReadFileText(APatchPath,
    CODE888_TUI_FILE_READONLY_MAX_BYTES, ARaw, AByteLen, AHasNul,
    AValidUtf8, ANote);
  if AStatus = tfrOk then
  begin
    LShape := Default(TFileShape);
    FileShapeDecode(ARaw, LShape, AText, LDecodeOk);
    if not LDecodeOk then
    begin
      AReason := '读取文本解码失败（' + APatchPath + '）';
      Exit;
    end;
    Result := True;
    Exit;
  end;
  if AIsCreate and (AStatus = tfrNotFound) then
  begin
    AText := '';
    ARaw := '';
    AByteLen := 0;
    AStatus := tfrOk;
    AValidUtf8 := True;
    Result := True;
    Exit;
  end;
  if ANote = '' then
    ANote := '读取失败';
  AReason := '读取 ' + APatchPath + ' 失败（' + ANote + '）';
end;

function TuiAppLoop.EditorAiCollectBases(const APatchText: string;
  out ABases: TEditorAiBaseFileArray; out AReason: string): Boolean;
var
  LFiles: TPatchFileArray;
  LErr, LPath, LText, LRaw, LNote, LReason: string;
  LI, LOpen: Integer;
  LVersion: Int64;
  LStatus: TuiFileReadStatus;
  LByteLen: Int64;
  LHasNul, LValidUtf8: Boolean;
begin
  ABases := nil;
  AReason := '';
  Result := False;
  if FSession = nil then
  begin
    AReason := '会话未装配';
    Exit;
  end;
  if not ParseUnifiedPatch(APatchText, LFiles, LErr) then
  begin
    AReason := LErr;
    Exit;
  end;
  if System.Length(LFiles) = 0 then
  begin
    AReason := '补丁无文件头';
    Exit;
  end;
  System.SetLength(ABases, System.Length(LFiles));
  for LI := 0 to System.High(LFiles) do
  begin
    if LFiles[LI].IsDelete then
      LPath := LFiles[LI].OldPath
    else
      LPath := LFiles[LI].NewPath;
    if LPath = '' then
    begin
      AReason := '补丁缺少目标路径';
      ABases := nil;
      Exit;
    end;
    if not EditorAiResolveTarget(LPath, LFiles[LI].IsCreate, LOpen,
      ABases[LI].ResolvedPath, ABases[LI].Text, LRaw, LVersion, LStatus,
      LByteLen, LHasNul, LValidUtf8, LNote, LReason) then
    begin
      AReason := LReason;
      ABases := nil;
      Exit;
    end;
    ABases[LI].Path := LPath;
    ABases[LI].Version := LVersion;
  end;
  Result := True;
end;

procedure TuiAppLoop.EditorAiApplySet;
var
  LSet: TEditorAiProposalSet;
  LTexts: TStringArray;
  LVers: array of Int64;
  LRaws, LNotes: TStringArray;
  LStatuses: array of TuiFileReadStatus;
  LByteLens: array of Int64;
  LHazNul, LValids: array of Boolean;
  LAccepted, LFileAcc: TEditorAiAcceptArray;
  LResults: TEditorAiFileApplyArray;
  LReason, LFirstFail, LDummy, LText, LRaw, LNote: string;
  LN, LI, LJ, LOffset, LIdx, LOrig, LFilesApplied, LHunksApplied, LCaret:
    Integer;
  LVersion: Int64;
  LStatus: TuiFileReadStatus;
  LByteLen: Int64;
  LHasNul, LValidUtf8: Boolean;
  LEd: TEditorFile;
begin
  if (FAiReview = nil) or (not FAiReview.IsSetMode()) or (FSession = nil) then
    Exit;
  LSet := FAiReview.ProposalSet();
  LN := LSet.Count;
  if LN <= 0 then
    Exit;
  System.SetLength(LTexts, LN);
  System.SetLength(LVers, LN);
  System.SetLength(LRaws, LN);
  System.SetLength(LNotes, LN);
  System.SetLength(LStatuses, LN);
  System.SetLength(LByteLens, LN);
  System.SetLength(LHazNul, LN);
  System.SetLength(LValids, LN);
  for LI := 0 to LN - 1 do
  begin
    if not EditorAiResolveTarget(LSet.Files[LI].Path, LSet.Files[LI].IsCreate,
      LIdx, LDummy, LText, LRaw, LVersion, LStatus, LByteLen, LHasNul,
      LValidUtf8, LNote, LReason) then
    begin
      FSession.SetCopyHint('补丁未应用 · ' + LReason);
      Exit;
    end;
    LTexts[LI] := LText;
    LVers[LI] := LVersion;
    LRaws[LI] := LRaw;
    LNotes[LI] := LNote;
    LStatuses[LI] := LStatus;
    LByteLens[LI] := LByteLen;
    LHazNul[LI] := LHasNul;
    LValids[LI] := LValidUtf8;
  end;
  System.SetLength(LAccepted, FAiReview.HunkCount());
  LOffset := 0;
  for LI := 0 to LN - 1 do
  begin
    LFileAcc := FAiReview.AcceptedForFile(LI);
    for LJ := 0 to System.High(LFileAcc) do
      LAccepted[LOffset + LJ] := LFileAcc[LJ];
    Inc(LOffset, System.Length(LFileAcc));
  end;
  if not EditorAiProposalSetApply(LSet, LAccepted, LTexts, LVers, LResults,
    LReason) then
  begin
    FSession.SetCopyHint('补丁未应用 · ' + LReason);
    Exit;
  end;
  LOrig := FSession.EditorActiveBufferIndex();
  LFilesApplied := 0;
  LHunksApplied := 0;
  LFirstFail := '';
  for LI := 0 to System.High(LResults) do
  begin
    if not LResults[LI].Ok then
    begin
      if LFirstFail = '' then
        LFirstFail := LResults[LI].Reason;
      Continue;
    end;
    if not LResults[LI].Changed then
      Continue;
    LIdx := FSession.EditorFindBuffer(LResults[LI].ResolvedPath);
    if LIdx < 0 then
    begin
      if not FSession.EditorOpen(LResults[LI].ResolvedPath, LRaws[LI],
        LStatuses[LI], LByteLens[LI], LHazNul[LI], LValids[LI],
        LNotes[LI]) then
      begin
        if LFirstFail = '' then
          LFirstFail := '打开 ' + LResults[LI].ResolvedPath + ' 失败';
        Continue;
      end;
      LIdx := FSession.EditorActiveBufferIndex();
    end;
    if (LIdx < 0) or (not FSession.EditorSwitchBuffer(LIdx)) then
    begin
      if LFirstFail = '' then
        LFirstFail := '切换到 ' + LResults[LI].ResolvedPath + ' 失败';
      Continue;
    end;
    LEd := FSession.EditorFile;
    if (LEd = nil) or (not LEd.IsOpen) then
    begin
      if LFirstFail = '' then
        LFirstFail := '目标缓冲不可用（' + LResults[LI].ResolvedPath + '）';
      Continue;
    end;
    LCaret := LEd.CaretByte;
    if LCaret > System.Length(LResults[LI].NewText) then
      LCaret := System.Length(LResults[LI].NewText);
    if LCaret < 0 then
      LCaret := 0;
    if not LEd.ApplyText(LResults[LI].NewText, LCaret) then
    begin
      if LFirstFail = '' then
        LFirstFail := '写入缓冲被拒绝（' + LResults[LI].ResolvedPath + '）';
      Continue;
    end;
    Inc(LFilesApplied);
    Inc(LHunksApplied, LResults[LI].Applied);
  end;
  if LOrig >= 0 then
    FSession.EditorSwitchBuffer(LOrig);
  if LFirstFail <> '' then
    FSession.SetCopyHint('部分应用失败 · ' + LFirstFail)
  else if LHunksApplied = 0 then
    FSession.SetCopyHint('已拒绝补丁，原文保持不变')
  else
    FSession.SetCopyHint('已应用 ' + IntToStr(LFilesApplied) + ' 文件 / ' +
      IntToStr(LHunksApplied) + ' hunk（每文件单撤销步，Ctrl+Z 可回退）');
end;

procedure TuiAppLoop.EditorAiPatchOpen;
var
  LText, LPatch, LReason: string;
  LBases: TEditorAiBaseFileArray;
begin
  if FSession = nil then
    Exit;
  if (FAiReview <> nil) and FAiReview.IsOpen then
  begin
    FSession.SetCopyHint('补丁审阅已打开（y 应用 / 空格切换 / n 拒绝 / Esc 中止）');
    Exit;
  end;
  if not FSession.EditorActive then
  begin
    FSession.SetCopyHint('请先打开一个文件');
    Exit;
  end;
  { patch 来源优先级：① 本会话最后一条 assistant 消息（agent 刚回的补丁，
    免手工复制）② 系统剪贴板（复制 fallback，与主流编辑器同形）。
    两者都空 → 明确提示，不静默吞命令。复用 cliptext 单源读链。 }
  LText := FSession.LastAssistantText;
  if LText = '' then
    LText := ReadClipboardText;
  if LText = '' then
  begin
    FSession.SetCopyHint('没有可审阅的补丁：先问 agent 生成 diff，或复制补丁到剪贴板');
    Exit;
  end;
  if not EditorAiExtractPatch(LText, LPatch) then
  begin
    FSession.SetCopyHint('补丁审阅未打开 · agent 回复里没有可审阅的补丁代码块');
    Exit;
  end;
  if not EditorAiCollectBases(LPatch, LBases, LReason) then
  begin
    FSession.SetCopyHint('补丁审阅未打开 · ' + LReason);
    Exit;
  end;
  if FAiReview = nil then
    FAiReview := TEditorAiReviewCtl.Create;
  Inc(FAiPatchSeq);
  if not FAiReview.OpenMulti(LPatch, LBases, FAiPatchSeq,
    FSession.SessionId()) then
  begin
    FSession.SetCopyHint('补丁审阅未打开 · ' + FAiReview.Reason());
    Exit;
  end;
  FSession.SetCopyHint('补丁审阅已打开 · ' + IntToStr(FAiReview.FileCount()) +
    ' 文件 / ' + IntToStr(FAiReview.HunkCount()) +
    ' hunk（空格切换 / y 应用 / n 拒绝 / Esc 中止）');
end;

procedure TuiAppLoop.EditorAiPatchOpenForTest;
begin
  EditorAiPatchOpen;
end;

procedure TuiAppLoop.EditorAiPatchRenderForTest(var ABuf: TBuffer);
begin
  EditorAiPatchRender(ABuf);
end;

procedure TuiAppLoop.EditorAiDiag(AFix: Boolean);
var
  LCtx: TEditorAiDiagContext;
  LPrompt, LPath, LSeverity, LSource, LCode, LMessage, LLineText: string;
  LLine, LChar: Integer;
begin
  if (FSession = nil) or (FRun = nil) then
  begin
    if FSession <> nil then
      FSession.SetCopyHint('诊断提问不可用（会话未装配）');
    Exit;
  end;
  if not FSession.EditorSelectedProblem(LPath, LSeverity, LSource, LCode,
    LMessage, LLineText, LLine, LChar) then
  begin
    FSession.SetCopyHint('请先在问题面板选中一条诊断（Alt+P 打开）');
    Exit;
  end;
  LCtx.Path := LPath;
  LCtx.Lang := LangName(DetectLanguageByTool('', LPath));
  LCtx.Line := LLine;
  LCtx.Character := LChar;
  LCtx.Severity := LSeverity;
  LCtx.Source := LSource;
  LCtx.Code := LCode;
  LCtx.Message := LMessage;
  LCtx.LineText := LLineText;
  LCtx.Fix := AFix;
  if not EditorAiBuildDiagContext(LCtx, LPrompt) then
  begin
    FSession.SetCopyHint('诊断上下文无效或过大，已取消');
    Exit;
  end;
  { 复用既有 turn 通道（与 T7.2 同一条 efRunRequest）；修复回复若含
    ```diff 代码块，L3 的 EditorAiPatchOpen 会自动从会话取到并进审阅。 }
  FSession.ClearCancelNote;
  FSession.ClearPeerCancelNote;
  ArmTurnKick;
  FRun.RunRequest(LPrompt);
  if AFix then
    FSession.SetCopyHint('已请 agent 修复诊断 · 回复含补丁时输「补丁」即可逐 hunk 审阅')
  else
    FSession.SetCopyHint('已请 agent 解释诊断 · ' + LSeverity + ' @ 第 ' +
      IntToStr(LLine + 1) + ' 行');
end;

function TuiAppLoop.EditorAiPatchKey(const AEv: TKeyEvent): Boolean;
var
  LKey: TReviewKey;
  LDecided: Boolean;
  LEd: TEditorFile;
  LCaret: Integer;
begin
  Result := False;
  if (FAiReview = nil) or (not FAiReview.IsOpen) or (FSession = nil) then
    Exit;
  LKey := EditorAiReviewKeyOf(AEv);
  if LKey = rkNone then
    Exit;                              { 面板不认的键交回正常键路 }
  { 开态：识别即吞键（含空格/方向），绝不落进正文。 }
  Result := True;
  FAiReview.Key(LKey, FSession.EditorDocVersion, LDecided,
    FSession.EditorPathText, FSession.SessionId());
  if not LDecided then
    Exit;
  case FAiReview.Outcome of
    earApplySet:
      EditorAiApplySet;
    earApplied:
      begin
        LEd := FSession.EditorFile;
        if (LEd <> nil) and (LEd.Editor <> nil) then
        begin
          LCaret := LEd.CaretByte;
          if LCaret > System.Length(FAiReview.NewText) then
            LCaret := System.Length(FAiReview.NewText);
          if LCaret < 0 then
            LCaret := 0;
          if LEd.ApplyText(FAiReview.NewText, LCaret) then
            FSession.SetCopyHint('已应用 ' +
              IntToStr(FAiReview.AppliedCount) + ' 个 hunk（单撤销步，Ctrl+Z 可回退）')
          else
            FSession.SetCopyHint('补丁应用被拒绝（只读或超帽），原文保持不变');
        end;
      end;
    earStale:
      FSession.SetCopyHint('补丁未应用 · ' + FAiReview.Reason);
    earRejected:
      FSession.SetCopyHint(FAiReview.Reason);
    earAborted:
      FSession.SetCopyHint(FAiReview.Reason);
  end;
end;

procedure TuiAppLoop.EditorAiPatchRender(var ABuf: TBuffer);
var
  LRows: TStringArray;
  LG: TModalGeom;
  LN, LShow, LTop, LRow, LI, LSel, LK, LSpanStart, LSpanW: Integer;
  LText: string;
begin
  if (FAiReview = nil) or (not FAiReview.IsOpen) then
    Exit;
  LRows := FAiReview.Rows;
  LN := System.Length(LRows);
  if LN < 1 then
    LN := 1;
  { 与命令面板同款几何：56×12、底锚让出页脚。审阅行已是带 [x]/[ ] 的
    展平文本（ReviewRenderRows），不做第二套 diff 渲染。 }
  LG := ModalGeom(0, ABuf.Width, ABuf.Height, 0, 56, 12, LN);
  ModalRenderBox(ABuf, LG, FAiReview.Title, FTheme);
  if (LG.ViewH > 0) and (LG.ContentW > 0) then
    ABuf.FillRect(TRect.Make(LG.X + 1, LG.Y + 3, LG.ContentW, LG.ViewH),
      ' ', StyleBg(FTheme.Popup.Background));
  LSel := FAiReview.CursorRow;         { 展平行下标（ReviewCursorRow 单源） }
  if LSel >= LN then
    LSel := LN - 1;
  if LSel < 0 then
    LSel := 0;
  LRow := LG.Y + 3;
  LTop := 0;   { R3：Track/Footer 需要可见首项；无 ViewH 时保持 0（同命令面板） }
  if LG.ViewH > 0 then
  begin
    LShow := LN;
    if LShow > LG.ViewH then
      LShow := LG.ViewH;
    LTop := ModalListTop(LSel, LShow, LN);
    for LI := LTop to LTop + LShow - 1 do
    begin
      if LI < System.Length(LRows) then
        LText := LRows[LI]
      else
        LText := '  (无差异)';
      SessionViewModalPopupRow(ABuf, LG.X + 1, LRow, LText, LG.ContentW,
        LI = LSel, False, FTheme);
      { T7.4 语义 diff：非选中行把词级改动片段用强调色覆盖（选中行保持
        反色可读性）。span 列已含审阅行 6 列前缀。 }
      if LI <> LSel then
        for LK := 0 to FAiReview.SemanticSpanCount(LI) - 1 do
          if FAiReview.SemanticSpan(LI, LK, LSpanStart, LSpanW) and
            (LSpanW > 0) then
            ABuf.SetStyle(TRect.Make(LG.X + 1 + LSpanStart, LRow, LSpanW, 1),
              StyleFgBg(FTheme.Accent, FTheme.Popup.Background));
      Inc(LRow);
    end;
  end;
  { R3：与命令面板同一套 chrome 单源。审阅行帽 400（kReviewMaxRows），
    长补丁必须显示滚动位置；键位提示由页脚（BoxH chrome 已预留）承载，
    不再塞进会裁字的 56 列标题。NeedScroll=False 时 Track 自身 no-op。 }
  ModalRenderTrack(ABuf, LG, LN, LTop, FTheme);
  ModalRenderFooter(ABuf, LG, kEditorAiReviewFooter, True, FTheme);
end;

procedure TuiAppLoop.EditorLookToggle(const AName: string);
var
  O: TTuiEditorOptions;
  LHint: string;
begin
  if FSession = nil then
    Exit;
  O := FSession.EditorOptions;       { 解析终值单一真源，不另缓存 }
  if AName = kEditorCmdToggleEol then
  begin
    O.EolMarks := not O.EolMarks;
    if O.EolMarks then LHint := '行尾标记 ↵：开' else LHint := '行尾标记 ↵：关';
  end
  else if AName = kEditorCmdToggleCursorLine then
  begin
    O.CursorLine := not O.CursorLine;
    if O.CursorLine then LHint := '当前行高亮：开' else LHint := '当前行高亮：关';
  end
  else if AName = kEditorCmdToggleLineNumbers then
  begin
    O.LineNumbers := not O.LineNumbers;
    if O.LineNumbers then LHint := '行号：开' else LHint := '行号：关';
  end
  else if AName = kEditorCmdCycleColorColumn then
  begin
    case O.ColorColumn of
      0: O.ColorColumn := 80;
      80: O.ColorColumn := 100;
      100: O.ColorColumn := 120;
    else
      O.ColorColumn := 0;
    end;
    LHint := '列参考线：' + IntToStr(O.ColorColumn);
  end
  else
    Exit;
  FSession.ApplyEditorOptions(O);    { 唯一写点：重派样式 + 行缓存失效 }
  FSession.SetCopyHint(LHint);
end;

{ T6.2 L4：关面/换文件前对旧路径发 didClose；只发实际 DidOpen 过的路径。 }
procedure TuiAppLoop.EditorLspClosed(const APath: string);
begin
  if (FLspPort <> nil) and (APath <> '') and (APath = FLspOpenPath) then
    FLspPort.DidClose(APath);
  FLspOpenPath := '';
end;

{ E3-T3 泵双判据（OnTick 与门测同源）：提交/取件/五校验每拍一次；入拍后
  按「预算 ∧ 行数上限」连推进多片，任一界到即停，让出本帧渲染。前沿推进按
  UpgradeToLine 返回的真实干净前缀（冷启无缓存时 = 请求量子；状态稳定短路
  可一次跳满整篇，属既有语义）。 }
function TuiAppLoop.PumpEditorHighlight(ABudgetUs: Integer): Integer;
var
  LEd: TEditorFile;
  LJob: THighlightJob;
  LStart: TInstant;
  LBefore, LMaxLine, LTarget, LStep, LClean: Integer;
  LLinesDone, LElapsedUs: Integer;
  LProceed: Boolean;
begin
  Result := -1;
  if FSession = nil then
    Exit;
  LEd := FSession.EditorFile;
  if (LEd = nil) or (not LEd.HighlightActive) then
    Exit;
  HighlightQueueSubmit(LEd.QueuePtr^, LEd.JobRec);
  if not HighlightQueueTake(LEd.QueuePtr^, LJob) then
    Exit;
  if not LEd.AcceptJob(LJob) then
    Exit;
  LStart := TInstant.Now;
  LLinesDone := 0;
  LMaxLine := LEd.LineCount - 1;
  while LEd.Frontier < LMaxLine do
  begin
    LElapsedUs := Integer(TInstant.Now.DurationSince(LStart).AsMicroseconds);
    LProceed := PumpShouldContinue(LElapsedUs, LLinesDone, ABudgetUs,
      CODE888_TUI_EDIT_HIGHLIGHT_MAX_LINES);
    { 正预算首片保证：微秒级预算在负载下首检即可能到界，若首片也停则高亮
      永久饥饿（无任何 tick 前进）；非正预算/零上限仍 fail-closed。 }
    if (LLinesDone = 0) and (ABudgetUs > 0) and
       (CODE888_TUI_EDIT_HIGHLIGHT_MAX_LINES > 0) then
      LProceed := True;
    if not LProceed then
    begin
      if (ABudgetUs > 0) and (LElapsedUs >= ABudgetUs) then
        Inc(FPumpBudgetYields)
      else
        Inc(FPumpCapYields);
      Break;
    end;
    { 请求量子：冷开（本次打开后尚无内容改动）按 SLICE 整块扫——整块都真
      分词，世代可整块递增；一旦发生编辑改按 1 行步进，让 core 的状态稳定
      短路在收敛行生效，逐行世代只动真正分词的行（打字 1 行 1 miss）。 }
    LStep := CODE888_TUI_EDIT_HIGHLIGHT_SLICE;
    if LEd.TokenRevision > 0 then
      LStep := 1;
    if LStep > CODE888_TUI_EDIT_HIGHLIGHT_MAX_LINES - LLinesDone then
      LStep := CODE888_TUI_EDIT_HIGHLIGHT_MAX_LINES - LLinesDone;
    LTarget := LEd.Frontier + LStep;
    if LTarget > LMaxLine then
      LTarget := LMaxLine;
    LBefore := LEd.Frontier;
    LClean := 0;
    if LEd.Highlight <> nil then
      LClean := LEd.Highlight.UpgradeToLine(LTarget);
    if LClean > 0 then
      LEd.AcceptAdvance(LClean - 1, LTarget);
    if LEd.Frontier <= LBefore then
      Break;                           { 无前进：防原地打转（fail-closed） }
    Inc(LLinesDone, LEd.Frontier - LBefore);
  end;
  Inc(FPumpTicks);
  Inc(FPumpLinesAdvanced, LLinesDone);
  FPumpLastLines := LLinesDone;
  FPumpLastTickUs := Integer(TInstant.Now.DurationSince(LStart).AsMicroseconds);
  Result := LLinesDone;
end;

function TuiAppLoop.PumpHighlightForTest(ABudgetUs: Integer): Integer;
begin
  Result := PumpEditorHighlight(ABudgetUs);
end;

{ P2-163/164：doctor 探测（env→caps 单源在 terminal.runtime）+ 路径解析。
  loop 只补 HOME/XDG（写入面参数），判据/命令/分级全在 terminal 单源。 }
function LoopDoctorScan(out APath: string): TuiTermDoctorIssueSet;
var
  LCaps: TTermCaps;
  LTmux, LSsh: Boolean;
begin
  Result := TuiDoctorScanEnv(LCaps, LTmux, LSsh);
  APath := TuiDoctorResolveConfigPath(nextpas.core.os.env.GetEnv('HOME'),
    nextpas.core.os.env.GetEnv('XDG_CONFIG_HOME'));
end;

procedure TuiAppLoop.LatchKeyTable;
var
  LCaps: TTermCaps;
  LTmux, LSsh: Boolean;
  LExt: TTermExtProbe;
  LTable: TTermKeyTable;
  LEditorTable: TEditorKeyTable;
begin
  TuiDoctorScanEnv(LCaps, LTmux, LSsh);
  { G19：无完整 DA2/XTVERSION 状态机时扩展探针保持默认关；caps 由 env
    hint 决定（与 core TryNegotiateKittyKeyboard 的 Detected 门控同源）。 }
  LExt := TuiTermExtProbeInit;
  LTable := TuiTermKeyTableOf(LCaps, LExt);
  if LTable = ktExtended then
    LEditorTable := code888.tui.editor.doc.ektExtended
  else
    LEditorTable := code888.tui.editor.doc.ektFallback;
  if FSession <> nil then
    FSession.EditorSetKeyTable(LEditorTable);
end;

{ R-B54：项目 config 若被改过，重读并重算待接受清单，同时把常驻提示刷新。
  只在用户主动碰 /permissions 时调用（不新增后台 IO）；指纹没变时零开销。

  为什么必须做：R-B52 的重算走启动时的 ACfg 快照，层实例不重读盘，所以跑起来
  之后项目新增的 allow 规则永远进不来——规则被静默剔除且提示条数还是旧的，
  用户会以为项目没配。实测：项目从 1 条改到 2 条，界面仍显示 1 条，新那条
  在整屏上从头到尾不可见。 }
{ R-B58：把「最近操作结果」与「待接受条数」合成后写常驻槽位（单源在
  tui.port.TuiProjectNoteCompose）。所有权限路径统一走这里，避免各写一遍。 }
procedure TuiAppLoop.SyncProjectNote;
var
  LN: Integer;
begin
  if FSession = nil then
    Exit;
  LN := 0;
  if FSnap <> nil then
    LN := System.Length(FSnap.PendingProjectRules);
  FSession.SetProjectPendingNote(
    code888.tui.port.TuiProjectNoteCompose(FPermLastResult, LN));
end;

procedure TuiAppLoop.PumpProjectRulesRefresh;
var
  LChanged: Boolean;
begin
  if FSnap = nil then
    Exit;
  try
    if not FSnap.RefreshProjectRules(LChanged) then
      Exit;
    if not LChanged then
      Exit;
  except
    on E: Exception do
      Exit;   { fail-soft：刷新失败不该让 /permissions 整条命令炸掉 }
  end;
  SyncProjectNote;
end;

function TuiAppLoop.EffectToPort(const E: TTuiEffect): Boolean;
var
  LTool2, LReason2, LNote2: string;
  { R-B37：/permissions clear 索引暂存（'0'=全清）。 }
  LPermIdx: Integer;
  { R-B41：远端驾驶舱暂存。 }
  LPermJson: string;
  { R-B51：/permissions accept 索引暂存（0=列出，-1=全部）。 }
  LAcceptIdx: Integer;
  { R-B53：接受前审阅暂存（待接受清单原文 + 面板正文行 + 目标索引）。 }
  LNeedList, LReviewRows, LReviewSingle, LAcceptRules, LAcceptedList: TStringArray;
  LReviewIdx: Integer;
  LGrantKeys: TStringArray;
  LRemoved: Integer;
  { P2-165 提交载荷校验暂存：别名归一后落盘，非法载荷不写配置。 }
  LId2: TTuiThemeId;
  { P2-49 载荷显式位暂存（ParseEx 直出，缺省 True；跟随双臂 + 本地
    收敛全走本位，旧二段恒 on 兼容）。 }
  LOn2: Boolean;
  { P2-13 daemon 跟随读暂存（jobs 分支专用；与 PumpUdsFollow 同源）。 }
  LSessId2, LJobsJson, LErr2: string;
  { P2-24 断点跟随读暂存（breakpoint 分支专用；与上同源）。 }
  LBpJson: string;
  { T-23 模型选择面暂存（choices/select 分支专用）。 }
  LModel2, LEffort2: string;
  LReset2, LEffortGiven2: Boolean;
  LChoices2: TStringArray;
  { T-32 rewind 暂存（info/apply 分支专用）。 }
  LRwTurn2, LRwE2: Integer;
  { T-24 MCP 只读面暂存（QI 自快照窄口；本进程 store 快照）。 }
  LMcp2: IMcpStatusPort;
  { E2-T1 文件编辑装配暂存（open/save/external 三分支专用：读回文本 +
    字节数 + 两探测位 + 状态 + 路径 + 新文 + 退出码 + 三探测位 + 行文）。 }
  LEditText, LEditPath, LEditNew, LEditNote: string;
  LEditByteLen: Int64;
  LEditStatus: TuiFileReadStatus;
  LEditNul, LEditUtf8, LEditStale, LEditOver, LEditBad, LEditOk: Boolean;
  LEditExit: Integer;
  { T6.2 L4：开面 lazy ensure 返回的新端口（nil = 保留原端口）。 }
  LEnsurePort: IEditorLspPort;
  { P2-163 doctor 暂存（diag/apply 两分支专用）。 }
  LDocIssues2: TuiTermDoctorIssueSet;
  LDocPath2: string;
begin
  { G12：全窄口 nil 即整效果无操作（兼容旧 `FBridge=nil` 早退语义）；
    部分窄口缺席只禁对应分支，其余照走（fail-closed 逐分支）。 }
  Result := False;
  { P2-165 主题面不依赖任何窄口，必须放在 nil 早退之前：预览只热切换
    （零 IO），提交热切换后落盘；落盘失败 fail-soft——内存已生效，回执
    走 SetCopyHint 同一条状态行通路，不阻断 UI。 }
  case E.Kind of
    efThemePreview:
      begin
        SetTheme(E.Payload);
        Exit(True);
      end;
    efListSessions:
      begin
        { P2-166：载荷 'roster' = /sessions 只读名册；其余 = /resume 抽屉。
          名册是显式命令，必须先于窄口早退消化：快照缺席也要有可见反馈。 }
        RefreshSessionLists(E.Payload = 'roster');
        Exit(True);
      end;
    efThemeCommit:
      begin
        { 载荷先归一：非法名只回执、不切换也不写配置，避免脏值落盘。 }
        if not TuiThemeIdOfAlias(E.Payload, LId2) then
        begin
          FSession.SetCopyHint('theme: 未知主题（' + E.Payload + '）');
          Exit(True);
        end;
        SetTheme(E.Payload);
        if TuiThemePersist(TuiThemeName(LId2), LNote2) then
          FSession.SetCopyHint('theme: ' + TuiThemeName(LId2) + ' 已保存')
        else
          FSession.SetCopyHint('theme: 内存已切换，保存失败（' + LNote2 + '）');
        Exit(True);
      end;
    { P2-163：/doctor 诊断（只读；ok 走状态行，有问题开面板预览）。 }
    efDoctorDiag:
      begin
        LDocIssues2 := LoopDoctorScan(LDocPath2);
        FSession.DoctorClose;
        if LDocIssues2 = [] then
          FSession.SetCopyHint('doctor: ok — terminal full caps')
        else
          FSession.DoctorOpen(TuiDoctorRows(LDocIssues2, LDocPath2));
        Exit(True);
      end;
    { P2-163：面板确认后写入；AConfirm=True 只在此路径出现（默认 dry-run）。 }
    efDoctorApply:
      begin
        LDocIssues2 := LoopDoctorScan(LDocPath2);
        FSession.DoctorClose;
        FSession.SetCopyHint(TuiDoctorApplyNote(
          TuiDoctorApply(LDocPath2, LDocIssues2, True)));
        Exit(True);
      end;
  end;
  if (FRun = nil) and (FSnap = nil) and (FFoldPort = nil) and
     (FWork = nil) and (FTreeFold = nil) and (FWf = nil) then
    Exit;
  case E.Kind of
    efRunRequest:
      begin
        if FRun = nil then Exit;
        FSession.ClearCancelNote;
        { P2-37：新 turn 超越旧取消归因（本端/对端双 latch 同清；
          对端 latch 由跟随泵经快照置位，此处只清）。 }
        FSession.ClearPeerCancelNote;
        { R836：请求落账要等一拍运行时，先踢一程快节拍让泵尽快看见新 turn
          （窗过期自然交回仲裁，见 ArmTurnKick/OnTick 应用点）。 }
        ArmTurnKick;
        FRun.RunRequest(E.Payload);
      end;
    efCancelRun:
      begin
        if FRun = nil then Exit;
        FSession.NoteLocalCancel;
        { P2-38 跟随取消写穿（与断点写穿同路由决策：跟随在场即先送
          daemon turn/cancel（预载连接组幂等 null），随后恒走本地窄口
          （在飞打断 + 排队挂起语义只归本地 Rt，daemon 侧只管对端实例
          广播与归因留痕）；硬错抄 copy-hint 行文禁吞没（P2-25 同形，
          UDS/TCP 双臂正交）；缺席即纯本地。 }
        if FFollowTcp then
        begin
          LSessId2 := '';
          if FSession <> nil then
            LSessId2 := FSession.State.Status.SessionId;
          case TuiTcpCancelTurn(FFollowAddr, FFollowPort, FFollowTcp,
            FUdsToken, LSessId2, LErr2) of
            urDaemon: ;
            urHardError:
              begin
                FSession.SetCopyHint(LErr2);
              end;
          end;
        end
        else if Trim(FUdsSock) <> '' then
        begin
          LSessId2 := '';
          if FSession <> nil then
            LSessId2 := FSession.State.Status.SessionId;
          case TuiUdsCancelTurn(FUdsSock, FUdsToken, LSessId2, LErr2) of
            urDaemon: ;
            urHardError:
              begin
                FSession.SetCopyHint(LErr2);
              end;
          end;
        end;
        FRun.CancelRun;
      end;
    efResumeSession:
      begin
        { T-14：有异步装载口即后台换绑（立即返回；快照/状态在完成回执后
          由 OnTick 换装），否则沿旧同步路径。 }
        if FLoad <> nil then
        begin
          if not FLoad.BeginResumeSession(E.Payload) then
            FSession.SetCopyHint('busy: session switch ignored')
          else
          begin
            ArmTurnKick;
            FCache.RequestRedraw;
            SyncTickCadence;
          end;
          Exit;
        end;
        if FRun = nil then Exit;
        FRun.ResumeSession(E.Payload);
        PullSwitchSnapshot;
      end;
    efNewSession:
      begin
        if FLoad <> nil then
        begin
          if not FLoad.BeginNewSession then
            FSession.SetCopyHint('busy: session switch ignored')
          else
          begin
            ArmTurnKick;
            FCache.RequestRedraw;
            SyncTickCadence;
          end;
          Exit;
        end;
        if FRun = nil then Exit;
        FRun.NewSession;
        PullSwitchSnapshot;
      end;
    efContinueRun:
      begin
        if FRun = nil then Exit;
        { R836：续跑同请求路径——先踢一程，同 efRunRequest。 }
        ArmTurnKick;
        FRun.ContinueRun;
      end;
    efNeedDirList:
      begin
        { FM-J：失败粘滞即查即用（成功清零；补全侧仍视空，行为不变）。 }
        if FWork = nil then Exit;
        FSession.SetCompletionDirs(E.Payload,
          FWork.ListDir(E.Payload), FWork.ListDirFailed);
      end;
    efOptimizePrompt:
      if FRun <> nil then FRun.OptimizePrompt(E.Payload) else Exit;
    efMermaidSetting: FSession.ApplyRenderMermaid(E.Payload);
    efStatusNote: FSession.SetCopyHint(E.Payload);
    { S45b：折叠是用户动作，事件驱动落盘（每次切换一次写；tick 泵零开销） }
    efTreeFoldSave:
      if FTreeFold <> nil then FTreeFold.SaveTreeFoldJson(E.Payload) else Exit;
    { T6.3 B2：命令面板的编辑器 LSP 命令（Payload = /editor.* 名字）。
      T6 UI 可开：开关类命令在 loop 处理（要重建端口/协调器），
      其余编辑器动作仍交会话门面。 }
    efEditorLspCommand:
      begin
        if E.Payload = '/editor.lspToggle' then
        begin
          if Assigned(FOnEditorLspToggle) then
            ApplyLspToggle(FOnEditorLspToggle())
          else if FSession <> nil then
            FSession.SetCopyHint('LSP 开关不可用（装配未注入）');
        end
        else if E.Payload = '/editor.semanticsToggle' then
        begin
          if FSession <> nil then
          begin
            FSession.EditorSemanticSetEnabled(
              not FSession.EditorSemanticEnabled);
            if FSession.EditorSemanticEnabled then
              FSession.SetCopyHint('语义高亮 / inlay 虚拟文本：开')
            else
              FSession.SetCopyHint('语义高亮 / inlay 虚拟文本：关');
          end;
        end
        else if E.Payload = '/editor.recoverApply' then
          EditorRecoveryApply(True)
        else if E.Payload = '/editor.recoverDiscard' then
          EditorRecoveryApply(False)
        else if (E.Payload = kEditorAiExplain) or
          (E.Payload = kEditorAiTest) or
          (E.Payload = kEditorAiRewrite) then
          EditorAiAsk(E.Payload)
        else if E.Payload = kEditorCmdAiPatch then
          EditorAiPatchOpen
        else if E.Payload = kEditorCmdBlame then
          EditorBlameRequest
        else if E.Payload = kEditorCmdDiskDiff then
          EditorDiskDiffOpen(False)
        else if E.Payload = kEditorCmdMergeDisk then
          EditorDiskMerge3Open
        else if E.Payload = kEditorAiDiagExplain then
          EditorAiDiag(False)
        else if E.Payload = kEditorAiDiagFix then
          EditorAiDiag(True)
        else if (E.Payload = kEditorCmdToggleEol) or
          (E.Payload = kEditorCmdToggleCursorLine) or
          (E.Payload = kEditorCmdToggleLineNumbers) or
          (E.Payload = kEditorCmdCycleColorColumn) then
          EditorLookToggle(E.Payload)
        else if FSession <> nil then
          FSession.EditorLspCommand(E.Payload);
      end;
    efReviewOpen: FSession.OpenReviewDiff;
    { M-memo：/memo 开备忘录 overlay（home/key 经工作窄口注入，G12 无 FBridge）。 }
    efMemoOpen:
      begin
        if FWork = nil then Exit;
        FSession.SetMemoHome(FWork.SessionHome,
          code888.session.EncodeWorkspaceKey(FWork.SessionRoot));
        FSession.OpenMemo;
      end;
    { t13o：reducer 清不到 core 的 IInputEditor（编辑器在 session 侧），
      真清由这里落地。 }
    efComposerClear: FSession.ClearComposer;
    efAnswerConfirm:
      if FSnap <> nil then
        { F-F：'approve-always' = 批准 + Always 置位（同形免问沉淀）；
          其余沿旧二元形（'approve' 批准，否则拒绝）。
          P3-bptui：断点命中无 Always——payload 恒非 'approve-always'
          （键路已吞 a；此处防御性拒收：断点会话下 'approve-always'
          按普通批准收敛，不置位，不静默沉淀）。 }
        if E.Payload = 'approve-always' then
        begin
          if FSession.ConfirmOpen and
            LoopIsBreakpointHitTool(FSession.ConfirmTool) then
            FSnap.AnswerConfirm(True, '')
          else
            FSnap.AnswerConfirmAlways;
        end
        else
          FSnap.AnswerConfirm(E.Payload = 'approve',
            code888.tui.session.state.SessionConfirmFeedbackOf(E.Payload))
      else
        Exit;
    { P3-bptui：断点面三效果（末位追加；失败回执经 efStatusNote 同通道；
      成功亦回 ANote（set/clear/list 同形），失败不抛）。 }
    efBreakpointSet:
      begin
        if FRun = nil then Exit;
        if not TuiBreakpointSetPayloadParseEx(E.Payload, LTool2, LReason2, LOn2) then
          FSession.SetCopyHint('usage: /breakpoint [list|clear <id>]')
        else
        begin
          { P2-25 daemon 写穿（跟随在场即先写 daemon 在表：daemon 成功
            亦写本地窄口收敛（同 Id 覆盖，任一成功即成功）；硬错即错行
            禁回退；缺席即走本地窄口。写穿与写本地同属单轮单写，
            不双记行；转交 daemon 的 Id 与本地同键 LTool2（TUI 以 tool
            键面，见桥注）。
            P2-30 TCP 臂（FFollowTcp 即 TuiTcpStoreBreakpoint 同语义；
            UDS/TCP 正交（launch 已互斥）：TCP 在场即 TCP 臂，余下 UDS
            旧路，缺席双双走本地）。
            P2-48 显式化（跟随双臂改显式 True 透传 + 本地收敛改
            BreakpointSetEnabled(True)；wire 形与旧缺省逐字节同形，
            见 test_rpc 缺省无键腿）。
            P2-49 载荷位（ParseEx 直出 LOn2：跟随双臂 + 本地收敛全走
            本位；旧二段恒 on 兼容）。
            P2-52 双键路全显式（Enter=BuildEx(True)/Space=BuildEx(False)；
            P2-53 旧形构造器已删，线上旧二段只读兼容）。 }
          if FFollowTcp then
          begin
            LSessId2 := '';
            if FSession <> nil then
              LSessId2 := FSession.State.Status.SessionId;
            case TuiTcpStoreBreakpoint(FFollowAddr, FFollowPort, FFollowTcp,
              FUdsToken, LSessId2, LTool2, LTool2, LReason2, LErr2,
              True, LOn2) of
              urDaemon:
                begin
                  FRun.BreakpointSetEnabled(LTool2, LReason2, LOn2, LNote2);
                  FSession.SetCopyHint(LNote2);
                  Exit(True);
                end;
              urHardError:
                begin
                  FSession.SetCopyHint(LErr2);
                  Exit(True);
                end;
            end;
          end
          else if Trim(FUdsSock) <> '' then
          begin
            LSessId2 := '';
            if FSession <> nil then
              LSessId2 := FSession.State.Status.SessionId;
            case TuiUdsStoreBreakpoint(FUdsSock, FUdsToken, LSessId2,
              LTool2, LTool2, LReason2, LErr2, True, LOn2) of
              urDaemon:
                begin
                  FRun.BreakpointSetEnabled(LTool2, LReason2, LOn2, LNote2);
                  FSession.SetCopyHint(LNote2);
                  Exit(True);
                end;
              urHardError:
                begin
                  FSession.SetCopyHint(LErr2);
                  Exit(True);
                end;
            end;
          end;
          FRun.BreakpointSetEnabled(LTool2, LReason2, LOn2, LNote2);
          FSession.SetCopyHint(LNote2);
        end;
      end;
    efBreakpointClear:
      begin
        if FRun = nil then Exit;
        { P2-25 daemon 写穿（与 set 同路由决策：daemon 成功亦清本地
          窄口（幂等）；硬错即错行禁回退；缺席即走本地窄口）。
          P2-30 TCP 臂（同 set 臂决策）。 }
        if FFollowTcp then
        begin
          LSessId2 := '';
          if FSession <> nil then
            LSessId2 := FSession.State.Status.SessionId;
          case TuiTcpDropBreakpoint(FFollowAddr, FFollowPort, FFollowTcp,
            FUdsToken, LSessId2, E.Payload, LErr2) of
            urDaemon:
              begin
                FRun.BreakpointClear(E.Payload, LNote2);
                FSession.SetCopyHint(LNote2);
                Exit(True);
              end;
            urHardError:
              begin
                FSession.SetCopyHint(LErr2);
                Exit(True);
              end;
          end;
        end
        else if Trim(FUdsSock) <> '' then
        begin
          LSessId2 := '';
          if FSession <> nil then
            LSessId2 := FSession.State.Status.SessionId;
          case TuiUdsDropBreakpoint(FUdsSock, FUdsToken, LSessId2,
            E.Payload, LErr2) of
            urDaemon:
              begin
                FRun.BreakpointClear(E.Payload, LNote2);
                FSession.SetCopyHint(LNote2);
                Exit(True);
              end;
            urHardError:
              begin
                FSession.SetCopyHint(LErr2);
                Exit(True);
              end;
          end;
        end;
        FRun.BreakpointClear(E.Payload, LNote2);
        FSession.SetCopyHint(LNote2);
      end;
    efBreakpointList:
      begin
        { P2-24 daemon 跟随读（与 efJobsList P2-13 同路由决策：
          UDS 跟随链路在场即读 daemon 在表，缺席/取数失败即回退本地
          窄口；硬错即错行回显禁回退，与 udssnap 同语义）。
          P2-30 TCP 臂（FFollowTcp 即 TuiTcpFetchBreakpoints 同语义；
          UDS/TCP 正交）。 }
        if FFollowTcp then
        begin
          LSessId2 := '';
          if FSession <> nil then
            LSessId2 := FSession.State.Status.SessionId;
          case TuiTcpFetchBreakpoints(FFollowAddr, FFollowPort, FFollowTcp,
            FUdsToken, LSessId2, LBpJson, LErr2) of
            urDaemon:
              begin
                if TuiBreakpointListNoteOf(LBpJson, LNote2) then
                  FSession.SetCopyHint(LNote2)
                else
                  FSession.SetCopyHint('tcp: daemon: bad breakpoint shape');
                Exit(True);
              end;
            urHardError:
              begin
                FSession.SetCopyHint(LErr2);
                Exit(True);
              end;
          end;
        end
        else if Trim(FUdsSock) <> '' then
        begin
          LSessId2 := '';
          if FSession <> nil then
            LSessId2 := FSession.State.Status.SessionId;
          case TuiUdsFetchBreakpoints(FUdsSock, FUdsToken, LSessId2,
            LBpJson, LErr2) of
            urDaemon:
              begin
                if TuiBreakpointListNoteOf(LBpJson, LNote2) then
                  FSession.SetCopyHint(LNote2)
                else
                  FSession.SetCopyHint('uds: daemon: bad breakpoint shape');
                Exit(True);
              end;
            urHardError:
              begin
                FSession.SetCopyHint(LErr2);
                Exit(True);
              end;
          end;
        end;
        if FSnap = nil then Exit;
        FSnap.BreakpointList(LNote2);
        FSession.SetCopyHint(LNote2);
      end;
    { P2-10 jobs slash 只读面（末位追加；失败回执经 SetCopyHint 同通道；
      成功亦回 ANote，失败不抛）。 }
    { R-B37：/permissions 驾驶舱（与 jobs list 同一条反馈通路；
      clear 载荷为索引串，'0'=全清；坏载荷给用法行不抛）。 }
    efPermissionsList:
      begin
        if FSnap <> nil then
          PumpProjectRulesRefresh;
        if FSnap = nil then Exit;
        { R-B41：daemon 跟随链路在场即读远端会话审批表；缺席回退本地桥
          （与 jobs/breakpoint 同路由决策）。远端硬错禁回退，错行直出。 }
        { R-B42：TCP 臂补齐（与 UDS 腿一一对称；远端成功即镜像本地表，
          保证切回本地态时不读旧表）。 }
        if FFollowTcp then
        begin
          LSessId2 := '';
          if FSession <> nil then
            LSessId2 := FSession.State.Status.SessionId;
          case TuiTcpFetchPermissionAlways(FFollowAddr, FFollowPort,
            FFollowTcp, FUdsToken, LSessId2, LPermJson, LErr2) of
            urDaemon:
              begin
                if code888.tui.port.TuiPermissionsGrantsOf(LPermJson, LGrantKeys) then
                begin
                  if not FSnap.MirrorPermissions(LGrantKeys) then
                    FSession.SetCopyHint(
                      'tcp: daemon: grants listed but local mirror full')
                  else
                    FSession.SetCopyHint(
                      code888.tui.port.TuiPermissionsNoteFrom(LGrantKeys,
                        'daemon ·'))
                end
                else
                  FSession.SetCopyHint('tcp: daemon: bad grants shape');
                Exit(True);
              end;
            urHardError:
              begin
                FSession.SetCopyHint(LErr2);
                Exit(True);
              end;
          end;
        end
        else if Trim(FUdsSock) <> '' then
        begin
          LSessId2 := '';
          if FSession <> nil then
            LSessId2 := FSession.State.Status.SessionId;
          case TuiUdsFetchPermissionAlways(FUdsSock, FUdsToken, LSessId2,
            LPermJson, LErr2) of
            urDaemon:
              begin
                { R-B41：来源前缀让“走了远端”可判别（本地空表文案相同，
                  无标记时远端腿的证据恒真）。 }
                if code888.tui.port.TuiPermissionsGrantsOf(LPermJson, LGrantKeys) then
                begin
                  { R-B45：镜像满表全回滚时不能假装成功——远端已授权但本地
                    没记住，必须显式报告（否则断链后本地态与远端不一致）。 }
                  if not FSnap.MirrorPermissions(LGrantKeys) then
                    FSession.SetCopyHint(
                      'uds: daemon: grants listed but local mirror full')
                  else
                    FSession.SetCopyHint(
                      code888.tui.port.TuiPermissionsNoteFrom(LGrantKeys,
                        'daemon ·'))
                end
                else
                  FSession.SetCopyHint('uds: daemon: bad grants shape');
                Exit(True);
              end;
            urHardError:
              begin
                FSession.SetCopyHint(LErr2);
                Exit(True);
              end;
          end;
        end;
        if not FSnap.PermissionsList(LNote2) then
          FSession.SetCopyHint(LNote2)
        else
          FSession.SetCopyHint(LNote2);
      end;
    { R-B53：接受前审阅——把待接受规则展开成完整正文再开面板。
      面板没点 Enter 之前**什么都不写**：不落盘、不重装上下文。 }
    efPermissionsReview:
      begin
        if FSnap = nil then Exit;
        { R-B54：先把项目 config 的改动读进来，否则审阅的是旧清单。 }
        PumpProjectRulesRefresh;
        LNeedList := FSnap.PendingProjectRules;
        if System.Length(LNeedList) = 0 then
        begin
          FSession.SetCopyHint('permissions: no pending project rules');
          Exit(True);
        end;
        LReviewRows := nil;
        if E.Payload = 'all' then
        begin
          LReviewRows := TuiPermReviewRows(LNeedList);
          { R-B55：把「用户看到的那批原文」随面板一起记下；接受时按它提交，
            这样期间新增的规则不会被顺带授权。 }
          FSession.PermReviewOpen(
            ' 项目请求放宽 ' + IntToStr(System.Length(LNeedList)) + ' 条规则',
            LReviewRows,
            code888.tui.port.TuiPermReviewPayloadBuild(LNeedList));
        end
        else
        begin
          if not TryStrToInt(E.Payload, LReviewIdx) then
            LReviewIdx := 0;
          if (LReviewIdx < 1) or (LReviewIdx > System.Length(LNeedList)) then
          begin
            FSession.SetCopyHint('permissions: no pending rule #' +
              E.Payload);
            Exit(True);
          end;
          LReviewSingle := Copy(LNeedList, LReviewIdx - 1, 1);
          LReviewRows := TuiPermReviewRows(LReviewSingle);
          FSession.PermReviewOpen(
            ' 项目请求放宽第 ' + IntToStr(LReviewIdx) + ' 条',
            LReviewRows,
            code888.tui.port.TuiPermReviewPayloadBuild(LReviewSingle));
        end;
      end;
    { R-B51：接受项目层放宽规则（''=列出待接受；'all'=全接受；n=第 n 条）。 }
    efPermissionsAccept:
      begin
        if FSnap = nil then Exit;
        { R-B54：接受前先同步磁盘改动，避免按旧清单的索引接受错条目。 }
        PumpProjectRulesRefresh;
        { R-B55：审阅面板路径送来的是**规则原文**（#10 连接），按原文提交，
          这样期间新增的规则不会被顺带授权。索引/'all' 形态保留给面板外的
          直接调用（如旧测试与 future CLI 面）。 }
        if code888.tui.port.TuiPermReviewPayloadIsList(E.Payload) then
          LAcceptRules := code888.tui.port.TuiPermReviewPayloadParse(E.Payload)
        else
          LAcceptRules := nil;
        if LAcceptRules <> nil then
          FSnap.PermissionsAcceptRules(LAcceptRules, LNote2)
        else
        begin
          if E.Payload = '' then
            LAcceptIdx := 0
          else if E.Payload = 'all' then
            LAcceptIdx := -1
          else if not TryStrToInt(E.Payload, LAcceptIdx) then
            LAcceptIdx := 0;
          FSnap.PermissionsAccept(LAcceptIdx, LNote2);
        end;
        FSession.SetCopyHint(LNote2);
        { R-B58：结果进**常驻**槽位。原先只有 CopyHint（2 秒），实测 3 秒后
          整屏无该回执——用户切走再回来就看不到自己授权了什么。 }
        FPermLastResult := LNote2;
        SyncProjectNote;
      end;
    { R-B58：列出已接受规则（可滚动面板）。与审阅面板共用同一套解剖，
      但按钮栏只说明如何操作——这里不写盘、不改状态，纯查看。 }
    efPermissionsRevokeList:
      begin
        if FSnap = nil then Exit;
        { 先同步磁盘改动，列表才是当前真实状态。 }
        PumpProjectRulesRefresh;
        LAcceptedList := FSnap.PermissionsAcceptedRules;
        if System.Length(LAcceptedList) = 0 then
        begin
          FSession.SetCopyHint('permissions: no accepted project rules');
          Exit(True);
        end;
        FSession.PermReviewOpen(
          ' 已接受的项目规则 ' + IntToStr(System.Length(LAcceptedList)) + ' 条',
          TuiAcceptedReviewRows(LAcceptedList),
          { 载荷留空 + 只读标记：这块面板只查看，Enter 只关闭、绝不写盘。 }
          '', True);
      end;
    { R-B52：撤销项目层已接受规则（''=列出；'all'=全撤；n=第 n 条）。 }
    efPermissionsRevoke:
      begin
        if FSnap = nil then Exit;
        PumpProjectRulesRefresh;
        if E.Payload = '' then
          LAcceptIdx := 0
        else if E.Payload = 'all' then
          LAcceptIdx := -1
        else if not TryStrToInt(E.Payload, LAcceptIdx) then
          LAcceptIdx := 0;
        FSnap.PermissionsRevoke(LAcceptIdx, LNote2);
        FSession.SetCopyHint(LNote2);
        { R-B58：撤销结果同样常驻——撤销是收紧方向，用户更需要确认。 }
        FPermLastResult := LNote2;
        SyncProjectNote;
      end;
    efPermissionsClear:
      begin
        if FSnap = nil then Exit;
        if not TryStrToInt(E.Payload, LPermIdx) then
          LPermIdx := -1;
        if LPermIdx < 0 then
        begin
          FSession.SetCopyHint('usage: /permissions [list|clear <n|all>]');
          Exit(True);
        end;
        { R-B41：写穿远端（与 list 同路由；daemon 成功后仍收敛本地行文
          以保持回执形状一致——本地表由 daemon 侧独立维护，TUI 本地桥
          只在非跟随态才是权威）。 }
        if FFollowTcp then
        begin
          LSessId2 := '';
          if FSession <> nil then
            LSessId2 := FSession.State.Status.SessionId;
          case TuiTcpClearPermissionAlways(FFollowAddr, FFollowPort,
            FFollowTcp, FUdsToken, LSessId2, LPermIdx, LPermJson, LErr2) of
            urDaemon:
              begin
                if code888.tui.port.TuiPermissionsRemovedOf(LPermJson, LRemoved) then
                begin
                  { R-B57：本地镜像失败必须说出来——远端已清、本地还留着旧
                    always 授权（切回本地态就「复活」），假装成功会害人。 }
                  if FSnap.ClearPermissions then
                    FSession.SetCopyHint('daemon · permissions: cleared ' +
                      IntToStr(LRemoved) + ' grant(s)')
                  else
                    FSession.SetCopyHint('daemon · permissions: cleared ' +
                      IntToStr(LRemoved) + ' grant(s) but local mirror failed; ' +
                      'local grants may still apply')
                end
                else
                  FSession.SetCopyHint('tcp: daemon: bad clear ack');
                Exit(True);
              end;
            urHardError:
              begin
                FSession.SetCopyHint(LErr2);
                Exit(True);
              end;
          end;
        end
        else if Trim(FUdsSock) <> '' then
        begin
          LSessId2 := '';
          if FSession <> nil then
            LSessId2 := FSession.State.Status.SessionId;
          case TuiUdsClearPermissionAlways(FUdsSock, FUdsToken, LSessId2,
            LPermIdx, LPermJson, LErr2) of
            urDaemon:
              begin
                if code888.tui.port.TuiPermissionsRemovedOf(LPermJson, LRemoved) then
                begin
                  { R-B57：本地镜像失败必须说出来——远端已清、本地还留着旧
                    always 授权（切回本地态就「复活」），假装成功会害人。 }
                  if FSnap.ClearPermissions then
                    FSession.SetCopyHint('daemon · permissions: cleared ' +
                      IntToStr(LRemoved) + ' grant(s)')
                  else
                    FSession.SetCopyHint('daemon · permissions: cleared ' +
                      IntToStr(LRemoved) + ' grant(s) but local mirror failed; ' +
                      'local grants may still apply')
                end
                else
                  FSession.SetCopyHint('uds: daemon: bad clear ack');
                Exit(True);
              end;
            urHardError:
              begin
                FSession.SetCopyHint(LErr2);
                Exit(True);
              end;
          end;
        end;
        FSnap.PermissionsClear(LPermIdx, LNote2);
        FSession.SetCopyHint(LNote2);
      end;
    efJobsList:
      begin
        { P2-13 daemon 跟随读（与 breakpoint list 同路由决策：
          UDS 跟随链路在场即读 daemon 在表，缺席/取数失败即回退本地
          窄口；硬错即错行回显禁回退，与 udssnap 同语义）。
          P2-30 TCP 臂（FFollowTcp 即 TuiTcpFetchJobs 同语义；
          UDS/TCP 正交）。 }
        if FFollowTcp then
        begin
          LSessId2 := '';
          if FSession <> nil then
            LSessId2 := FSession.State.Status.SessionId;
          case TuiTcpFetchJobs(FFollowAddr, FFollowPort, FFollowTcp,
            FUdsToken, LSessId2, LJobsJson, LErr2) of
            urDaemon:
              begin
                if TuiJobsNoteOf(LJobsJson, LNote2) then
                  FSession.SetCopyHint(LNote2)
                else
                  FSession.SetCopyHint('tcp: daemon: bad jobs shape');
                Exit(True);
              end;
            urHardError:
              begin
                FSession.SetCopyHint(LErr2);
                Exit(True);
              end;
          end;
        end
        else if Trim(FUdsSock) <> '' then
        begin
          LSessId2 := '';
          if FSession <> nil then
            LSessId2 := FSession.State.Status.SessionId;
          case TuiUdsFetchJobs(FUdsSock, FUdsToken, LSessId2, LJobsJson, LErr2) of
            urDaemon:
              begin
                if TuiJobsNoteOf(LJobsJson, LNote2) then
                  FSession.SetCopyHint(LNote2)
                else
                  FSession.SetCopyHint('uds: daemon: bad jobs shape');
                Exit(True);
              end;
            urHardError:
              begin
                FSession.SetCopyHint(LErr2);
                Exit(True);
              end;
          end;
        end;
        if FSnap = nil then Exit;
        FSnap.JobsList(LNote2);
        FSession.SetCopyHint(LNote2);
      end;
    { T-23 模型面（列清单/切换；校验、meta 落账、provider 下发单源在
      IRunPort 实现侧；本层只做回执与清单拼接）。 }
    efModelChoices:
      begin
        if FRun = nil then Exit;
        if FRun.ModelChoices(LChoices2, LNote2) then
        begin
          if System.Length(LChoices2) > 0 then
            LNote2 := LNote2 + ' | available: ' +
              StringsJoin(LChoices2, ', ');
          FSession.SetCopyHint(LNote2);
        end
        else
          FSession.SetCopyHint(LNote2);
      end;
    efModelSelect:
      begin
        if FRun = nil then Exit;
        TuiModelSelectPayloadParse(E.Payload, LModel2, LEffort2, LReset2,
          LEffortGiven2);
        if not FRun.SelectModel(LModel2, LEffort2, LReset2, LEffortGiven2,
          LNote2) then
          FSession.SetCopyHint(LNote2)
        else
          FSession.SetCopyHint(LNote2);
      end;
    { T-24 MCP 只读面：本进程 store 快照经窄口回显；可选窄口缺席即
      明确不可用（不静默）。 }
    efMcpsList:
      begin
        if FSnap = nil then Exit;
        if FSnap.QueryInterface(IMcpStatusPort, LMcp2) = 0 then
        begin
          if E.Payload = 'list' then
            FSession.SetCopyHint(LMcp2.McpToolsNote)
          else
            FSession.SetCopyHint(LMcp2.McpStatusNote);
          Exit(True);
        end;
        FSession.SetCopyHint('mcp status unavailable');
        Exit(True);
      end;
    { T-31 workflow 面：列表/状态同步只读，run 异步提交（与 turn 共用忙态；
      完成回执由 OnTick 的 TakeWorkflowResult 取走）。窄口缺席明确不可用。 }
    efWorkflowList:
      begin
        if FWf = nil then
        begin
          FSession.SetCopyHint('workflow unavailable');
          Exit(True);
        end;
        FSession.SetCopyHint(FWf.WorkflowListNote);
        Exit(True);
      end;
    efWorkflowStatus:
      begin
        if FWf = nil then
        begin
          FSession.SetCopyHint('workflow unavailable');
          Exit(True);
        end;
        FSession.SetCopyHint(FWf.WorkflowStatusNote(E.Payload));
        Exit(True);
      end;
    efWorkflowRun:
      begin
        if FWf = nil then
        begin
          FSession.SetCopyHint('workflow unavailable');
          Exit(True);
        end;
        if not FWf.StartWorkflowRun(E.Payload, LNote2) and (LNote2 = '') then
          LNote2 := 'workflow unavailable';
        FSession.SetCopyHint(LNote2);
        ArmTurnKick;
        Exit(True);
      end;
    { T-32 rewind 面：info 只读计数；apply 同步回滚（端口侧忙/越界/无可回滚
      守卫 + 回执）。窄口缺席明确不可用。 }
    efRewindInfo:
      begin
        if FRw = nil then
        begin
          FSession.SetCopyHint('rewind unavailable');
          Exit(True);
        end;
        FSession.SetCopyHint('rewind: ' + IntToStr(FRw.RewindUserTurns) +
          ' user turns (use /rewind <n> to keep first n)');
        Exit(True);
      end;
    efRewindApply:
      begin
        if FRw = nil then
        begin
          FSession.SetCopyHint('rewind unavailable');
          Exit(True);
        end;
        LRwTurn2 := 0;
        Val(E.Payload, LRwTurn2, LRwE2);
        if (LRwE2 <> 0) or (LRwTurn2 < 0) then
          FSession.SetCopyHint('usage: /rewind <n>')
        else if not FRw.RewindToTurn(LRwTurn2, LNote2) and (LNote2 = '') then
          FSession.SetCopyHint('rewind unavailable')
        else
          FSession.SetCopyHint(LNote2);
        Exit(True);
      end;
    efQuit:
      begin
        if FRun = nil then Exit;
        { 补刀 M2：刷盘 fail-soft（与 Destroy 同形），S41+S45b 双刷。 }
        try
          FFold.Sync(FSession, FFoldPort);
          FFold.SyncTree(FSession, FTreeFold);
        except
        end;
        { R25：在飞保存先排空（写盘落地 + 交付一次）再退，退出不丢刚敲的保存。 }
        PumpEditorSave(True);
        EditorLspClosed(FLspOpenPath);       { T6.2 L4：退出发 didClose }
        FRun.Quit;
        Quit;
      end;
    { E2-T1 文件编辑装配三效果（CONTRACT §E1.5 装配表，末位追加）。
      读写全在窄口：TUI 不自读不自写（§31），桥只报事实，verdict 门与
      裁决留会话侧（EditorOpen / FileSave / ExternalEditDecide）。
      无对应窄口时不静默——按「执行未发生」回灌，态机不留悬置态。 }
    efFileOpen:
      begin
        if FWork = nil then
        begin
          FSession.SetCopyHint(kEditorNoWorkPortNote);
          Exit(True);
        end;
        { T6.2 L4：换文件前先对旧文档发 didClose（只发 DidOpen 过的路径）。 }
        EditorLspClosed(FLspOpenPath);
        LEditText := '';
        LEditByteLen := 0;
        LEditNul := False;
        LEditUtf8 := False;
        LEditNote := '';
        LEditStatus := FWork.ReadFileText(E.Payload,
          CODE888_TUI_FILE_READONLY_MAX_BYTES,
          LEditText, LEditByteLen, LEditNul, LEditUtf8, LEditNote);
        if FSession.EditorOpen(E.Payload, LEditText, LEditStatus, LEditByteLen,
          LEditNul, LEditUtf8, LEditNote) then
        begin
          WatchArm(E.Payload);           { E3-T7：开面成功即注册观察 + 基线 }
          { T6.2 L4：URI 绑定 + 端口 DidOpen。必须用**归一后**的
            EditorContentText（Open 做 EOL/BOM 归一），否则影子与 buffer
            分叉；LspPathToUri 与 bridge didOpen 同源。语言 id 复用 codec
            单源（未知语言 → ''，LSP 仍按 URI 工作）。 }
          FSession.EditorSetDiagnosticUri(LspPathToUri(E.Payload));
          RefreshEditorGitMarks(E.Payload);   { T7.4 L1：开面即取 HEAD 差异 }
          FEditorBaseText := FSession.EditorContentText;   { T7.4 L3b：合并 base }
          { T6.2 L4：按扩展名 lazy 决议/起 server。构造期注入的是静态空端口
            快照；EnsureAndPort 成功后把**新 bridge 端口**换进来，否则
            DidOpen 会打到空端口、进程永不启动（§93 拒绝的「runtime 桩」）。
            未启用/失败返回 nil → 保留空端口，编辑器照常可用、零进程。 }
          if Assigned(FOnEditorLspEnsure) then
          begin
            LEnsurePort := FOnEditorLspEnsure(E.Payload);
            if LEnsurePort <> nil then
            begin
              { 审查（2026-11-30，批次2 high-1 的**一半**）：旧实现只赋
                FLspPort，而 `SetEditorLspPort` 是唯一会同步页控协调器端口
                的地方（全仓仅 toggle 路径调用）⇒ 正常开文件流程中页控协调器
                始终绑构造期 **null 端口**，`Request` 恒返回 0，补全/定义/
                引用/重命名/格式化/codeAction/语义 inlay **全部不发起**。
                此处补上调用（协调器共享是另一半，需单独重构）。 }
              SetEditorLspPort(LEnsurePort);
            end;
          end;
          { T6.4 L2：端口就绪后取 initialize 原文，喂给页控能力门（legend /
            triggerCharacters / documentSymbolProvider 都由它解析）。此前恒传 ''
            导致这三项降级；现在单一真源闭环。 }
          if Assigned(FOnEditorLspInitJson) then
            FLspInitJson := FOnEditorLspInitJson();
          if (FSession <> nil) and (FLspPort <> nil) then
            FSession.EditorCompLspSetCapabilities(FLspPort.Capabilities,
              FLspInitJson);
          if FLspPort <> nil then
          begin
            FLspPort.DidOpen(E.Payload, FSession.EditorContentText,
              code888.tools.lsp.codec.LspLanguageForFile(E.Payload));
            FLspOpenPath := E.Payload;
          end;
        end;
      end;
    efFileSave:
      begin
        if FRun = nil then
        begin
          FSession.EditorSaveFinished(False, kEditorSaveNoPortNote);
          Exit(True);
        end;
        if not FSession.EditorSaveBegin(LEditPath, LEditText) then
          Exit;                           { 无面/无脏/存中：零操作（不重入） }
        { R25：写盘移出 TUI 线程——本帧只入队（快照 Path/Text），完成结果由
          OnTick 的 PumpEditorSave 交付；起存失败按「执行未发生」回灌（不静默，
          §E1.5 装配表）。 }
        LEditNote := '';
        FSaveSnapshotText := LEditText;   { T7.4 L3b：保存成功后的合并 base }
        if not FSaveJob.Start(LEditPath, LEditText, FRun, LEditNote) then
          FSession.EditorSaveFinished(False, LEditNote);
      end;
    efFileExternalEdit:
      begin
        if FRun = nil then
        begin
          FSession.EditorExternalResult(False, '', 0, False, False, False,
            kEditorEditNoPortNote);
          Exit(True);
        end;
        FSession.EditorExternalSeed(LEditPath, LEditText);
        if LEditPath = '' then
          Exit;                           { 无编辑面：零操作 }
        LEditNew := '';
        LEditExit := 0;
        LEditStale := False;
        LEditOver := False;
        LEditBad := False;
        LEditNote := '';
        LEditOk := FRun.ExternalEditRun(LEditPath, LEditText,
          CODE888_TUI_FILE_MAX_BYTES, LEditNew, LEditExit, LEditStale,
          LEditOver, LEditBad, LEditNote);
        FSession.EditorExternalResult(LEditOk, LEditNew, LEditExit,
          LEditStale, LEditOver, LEditBad, LEditNote);
        if LEditOk then
        begin
          RefreshEditorGitMarks(LEditPath);   { T7.4 L1：外编后重取差异 }
          FEditorBaseText := FSession.EditorContentText;   { L3b：新 base }
        end;
      end;
    else Exit;
  end;
  Result := True;
end;

procedure TuiAppLoop.PullSwitchSnapshot;
var
  LHome, LRoot: string;
begin
  if FSnap = nil then
    Exit;
  if FWork <> nil then
  begin
    LHome := FWork.SessionHome;
    LRoot := FWork.SessionRoot;
  end
  else
  begin
    LHome := '';
    LRoot := '';
  end;
  FPump.PumpSnapshot(FSession, FSnap, FWork, ElapsedMs / 1000.0,
    FFold, FFoldPort, LHome, LRoot, FUdsSock, FUdsToken,
    FFollowAddr, FFollowPort, FFollowTcp);
  { 换绑后当前会话 Id 变了（SetSnapshot 落账）→ 左树重算 Loaded/未加载。 }
  RefreshSessionTree;
  { FM-H：换绑附带刷新变更页（DiffQuery 只读，失败收敛空）。 }
  FSession.RefreshChanges;
end;

procedure TuiAppLoop.RefreshSessionLists(ARoster: Boolean);
var
  LMetas: TSessionMetaArray;
begin
  if (FSnap = nil) or (FSession = nil) then
  begin
    { P2-166 fail-soft：名册是显式命令，缺席也要有可见反馈；/resume 保持
      既有静默（无快照时没有可恢复列表，弹面板只会误导）。 }
    if (FSession <> nil) and ARoster then
      FSession.SetRosterUnavailable('sessions: list unavailable');
    Exit;
  end;
  try
    LMetas := FSnap.ListRecent;
  except
    on E: Exception do
    begin
      if ARoster then
        FSession.SetRosterUnavailable('sessions: read failed')
      else
        FSession.SetCopyHint('sessions: read failed');
      Exit;
    end;
  end;
  if ARoster then
    FSession.SetRoster(LMetas)
  else
    FSession.SetRecentPicker(LMetas);
  FSession.SetCompletionSessions(LMetas);
  FSession.SetTreeSessions(LMetas);
end;

procedure TuiAppLoop.RefreshSessionTree;
begin
  if (FSnap = nil) or (FSession = nil) then
    Exit;
  FSession.SetTreeSessions(FSnap.ListRecent);
end;

procedure TuiAppLoop.HandleEvent(const Ev: TEvent);
var
  Fx: array[0..3] of TTuiEffect;
  N, I: Integer;
  { T12 resize 合并局量（evResize 分支专用；其余分支不动）。 }
  LResizeNew, LOldPending: TLoopResizeNote;
  LResizeNow: QWord;
  LOldHadPending: Boolean;
  { U3 首键窗丢弃量（0=放行，>0=吞键；LoopFilterStartupTypeahead 纯面返回值）。 }
  LDrop: Integer;
  { T6.2 L4：编辑页「在场 → 离场」边沿哨兵（任一关面路径统一发 didClose）。 }
  LEditorWasActive: Boolean;
begin
  { S45：一切外部输入都可能改变画面 → 下帧重渲；mkMoved 以会话判定为准。 }
  if (Ev.Kind = evMouse) and (Ev.Mouse.Kind = mkMoved) then
    FCache.SetNeedRedraw(False)
  else
  begin
    FCache.RequestRedraw;
    { R-B76：**产文本的键**（字符/退格）续短快拍窗——一次读批次的尾字符
      可能在读缓冲里，空闲闸会让后续字符等满一窗。只罩这两类：方向/控制键
      不产文本，别把 R836 的「快拍不常驻」释放腿拉成 100ms 快拍。 }
    if (Ev.Kind = evKey) and
      (Ev.Key.Code in [kcChar, kcBackspace]) then
      FInputKickUntilMs := ElapsedMs + QWord(CODE888_TUI_INPUT_KICK_MS);
  end;
  case Ev.Kind of
    evKey:
      begin
        { U3 首键窗：窗内首个裸 Esc 即启动幽灵（鼠标/XT 幽灵到不了 evKey，
          core 已解析为 evMouse/能力应答；gsEmpty 首键前恒成立，只查可观测
          覆层）。字节按 core 解析重构 [27] 调纯面，记因走 resize 同道。 }
        LDrop := 0;
        if not FStartupKeyDone then
        begin
          FStartupKeyDone := True;
          if (FSession <> nil) and ((ElapsedMs - FStartupMs) <= QWord(1500)) and
            (Ev.Key.Code = kcEsc) and (Ev.Key.Modifiers = []) and
            (not FSession.State.Recent.Open) and
            (FSession.State.Modal.Root = '') and
            (not FSession.ConfirmOpen) and (not FSession.CompletionOpen) and
            (not FSession.ReviewOpen) and
            (not FSession.PickerRenameMode) and (not FSession.PickerMoveMode) then
            LDrop := LoopFilterStartupTypeahead([27]);
        end;
        if LDrop > 0 then
          LoopRecordResizeError(FResizeNote, 0, 0, 'startup ghost Esc swallowed')
        else
        begin
          { T7.1 L2：补丁审阅开态独占键路（在 ApplyEvent 之前拦截；
            面板不认的键 EditorAiPatchKey 返回 False，交回正常键路）。 }
          if EditorAiPatchKey(Ev.Key) then
            N := 0                          { 审阅面板吞键：零 effect 下发 }
          else if LoopIsDiskMergeKey(Ev.Key) and (FSession <> nil) and
            FSession.EditorActive and (FSession.EditorDirtyKind = 1) and
            (not FSession.ReviewOpen) and
            (not FSession.State.Command.Open) then
          begin
            { T7.4 L3b：F5 在**脏面**改走安全合并（无重叠自动采用磁盘，
              冲突留空）——旧行为是「有未保存改动：先保存」的死路；**干净面**
              仍交回页面既有 F5 重载（efFileOpen）。命令面板/审阅面板开态
              不抢键。 }
            N := 0;
            EditorDiskDiffOpen(True);
            FCache.RequestRedraw;
          end
          else
          begin
            LEditorWasActive := (FSession <> nil) and FSession.EditorActive;
            N := FSession.ApplyEvent(Ev.Key, Fx);
            for I := 0 to N - 1 do
              EffectToPort(Fx[I]);
            { T6.2 L4：Esc 等路径在页控内部直接 Close，没有 effect；派发后
              检测离场边沿，对旧路径发 didClose（efFileOpen 换文件同走此闸）。 }
            if LEditorWasActive and (FSession <> nil) and
              (not FSession.EditorActive) then
              EditorLspClosed(FLspOpenPath);
          end;
        end;
      end;
    evPaste:
      begin
        { U3 启动消毒：窗内噪声前缀剥离后粘余部；窗外/非噪声原样。
          R27：去处路由单点在会话（编辑页在场进编辑页，否则 composer）。 }
        FSession.PasteTerminalText(
          LoopStartupPasteFiltered(Terminal.PasteText, FStartupMs, ElapsedMs));
      end;
    evResize:
      begin
        { T12 16ms 合并 + T2 记因保持：窗内只记 pending 不 UpdateViewport；
          窗外先冲旧 pending 再处理新事件（各带 T2 记因）；慢 tick 下多帧
          合并天然降级为最新一帧，不补中间帧。尾帧保障：Render 侧每全量帧
          按 Frame.Buffer 实际尺寸 UpdateViewport 并清 pending（地面真值），
          故悬空 pending 永不滞留旧尺寸。自愈语义不变（窄宽下帧 render
          按不等处理自愈），异常落账不静默。 }
        if FSession <> nil then
        begin
          LResizeNew := Default(TLoopResizeNote);
          LResizeNew.Width := Ev.Resize.Width;
          LResizeNew.Height := Ev.Resize.Height;
          LResizeNow := ElapsedMs;
          LOldHadPending := FHasResizePending;
          LOldPending := FResizePending;
          if LoopResizeCoalesce(FResizePending, FHasResizePending,
            LResizeNew, LResizeNow) then
          begin
            { 窗内吞掉：pending 已取最新，只等下次窗外事件/后续帧冲刷。 }
          end
          else
          begin
            if LOldHadPending then
            try
              FSession.UpdateViewport(LOldPending.Width, LOldPending.Height);
            except
              on E: Exception do
                LoopRecordResizeError(FResizeNote, LOldPending.Width,
                  LOldPending.Height, E.Message);
            end;
            try
              FSession.UpdateViewport(Ev.Resize.Width, Ev.Resize.Height);
            except
              on E: Exception do
                LoopRecordResizeError(FResizeNote, Ev.Resize.Width,
                  Ev.Resize.Height, E.Message);
            end;
            FResizePending := LResizeNew;
            FResizePending.AtMs := LResizeNow;
            FHasResizePending := True;
          end;
        end;
        FCache.RequestRedraw;
      end;
    evMouse:
      begin
        { SESSION-TREE 鼠标面：effect 入口（左树点会话行/点 [+] 经窄口发
          efResumeSession/efNewSession，与键路同一出口）。**整槽清零**：
          Fx 是栈上静态数组，槽 1-3 留着上一帧/栈垃圾，若只清槽 0，
          下面的「非 efNone 才发」会把垃圾当真 effect 调 EffectToPort
          （实测 Access violation）。键路分支靠 ApplyEvent 返回的 N 界定
          有效槽，鼠标分支无 N，故必须整体清零。 }
        for I := 0 to 3 do
          Fx[I] := Default(TTuiEffect);
        if FSession.ApplyMouseEffect(Ev.Mouse.Kind, Ev.Mouse.Button,
          Integer(Ev.Mouse.X), Integer(Ev.Mouse.Y), Int64(ElapsedMs),
          Fx, Ev.Mouse.Modifiers) then
          FCache.RequestRedraw;
        for I := 0 to 3 do
          if Fx[I].Kind <> efNone then
            EffectToPort(Fx[I]);
      end;
    evNone, evFocus: ;
  end;
  { R836：分派后同步节拍——输入把活跃面置活（滚动流/自滚/重试/高亮欠账）
    即写档，下一轮 NextPollTimeout 不再按旧空闲档算（见 SyncTickCadence）。 }
  SyncTickCadence;
end;

procedure TuiAppLoop.OnTick;
var
  LHome, LRoot: string;
  LNote: string;
  LNow: Double;
  LNeed: Boolean;
  LOk: Boolean;
  LCachedW, LCachedH: Integer;
begin
  inherited OnTick;
  if FSession = nil then
  begin
    PumpLoad;                 { T-14：首装失败也要回收/回执 }
    if (FRun <> nil) and FRun.QuitRequested then
      Quit;
    Exit;
  end;
  { T-14：先取装载回执（就绪那拍立刻让同拍快照泵换装；失败回显提示）。 }
  LNeed := PumpLoad;
  { T-14：装载在飞只做装载回执；其余泵（含 UDS 跟随/恢复扫描/快照投影）
    全部让位，主线程尽快回到输入/渲染，键入回显不等装载。装载完成那拍
    LoadingActive=False，下面的完整泵链在同拍换装真快照。 }
  if LoadingActive then
  begin
    TickInterval := CODE888_TUI_TICK_LOAD_MS;
    IdleTickInterval := CODE888_TUI_TICK_LOAD_MS;
    Exit;
  end;
  { P2-162：后台 mermaid 渲染轮询（非阻塞 TryWait；完成即重投影并重排）。 }
  FSession.Model.PumpMermaid(Int64(ElapsedMs));
  if FWork <> nil then
  begin
    LHome := FWork.SessionHome;
    LRoot := FWork.SessionRoot;
  end
  else
  begin
    LHome := '';
    LRoot := '';
  end;
  LNow := ElapsedMs / 1000.0;
  { T8.2 L2：崩溃恢复节流快照（2s + 内容去重；零脏面零 IO）。 }
  EditorRecoveryTick(LHome);
  { T8.2：取回异步快照结果；失败清哈希令下拍重试（不静默丢）。 }
  if (FRecoveryJob <> nil) and FRecoveryJob.Pump(LOk, LNote) and (not LOk) then
    FRecoveryLastHash := 0;
  if FPump.PumpHead(FSession, FSnap, FWork, LNow,
    FFold, FFoldPort, LHome, LRoot, FUdsSock, FUdsToken,
    FFollowAddr, FFollowPort, FFollowTcp) then
    LNeed := True;
  FCache.CachedSize(LCachedW, LCachedH);
  if (LCachedW > 0) and (LCachedH > 0) then
    FSession.UpdateViewport(LCachedW, LCachedH)
  else
    FSession.UpdateViewport(FSession.State.View.Width,
      FSession.State.View.Height);
  if FPump.PumpTail(FSession, FSnap, FFoldPort, LNow, FFold) then
    LNeed := True;
  { D-UDS-L1 UDS 跟随轮询（节流短连接组；空路径即 --local 零操作；
    路由终态经 PumpUdsFollow 进跟随/状态面，渲染仍走本地桥）。 }
  PumpUdsLink;
  { 左树增量面：turn 结束下降沿重读只读 ListRecent（当前会话元数据此刻
    才落盘）→ 当轮即见自己这行；其余节拍零 IO，空闲 CPU 不受影响。 }
  if FPump.ConsumeTurnEnded then
  begin
    RefreshSessionTree;
    { S45b turn边界对账：事件丢失一次补齐；常态指纹命中零写 }
    FFold.SyncTree(FSession, FTreeFold);
    LNeed := True;
  end;
  { P2-11 jobs 完成回显：收割下降沿（收割>0 那拍）经 SetCopyHint 回显
    完成行（与断点/jobs-list 同一条反馈通路；行文经窄口 JobsList 现读，
    空表竞态即 'no background jobs'，不抛）。 }
  if FPump.ConsumeJobsDone then
  begin
    if (FSnap <> nil) and FSnap.JobsList(LNote) then
      FSession.SetCopyHint('done: ' + LNote)
    else
      FSession.SetCopyHint('done: background jobs finished');
    LNeed := True;
  end;
  { T-31 workflow 完成回执：工作线程只落单槽，UI 线程在此取走（不在 worker
    触会话 UI 态）；完成行与 /workflow status 同词。 }
  if (FWf <> nil) and FWf.TakeWorkflowResult(LNote) then
  begin
    FSession.SetCopyHint(LNote);
    LNeed := True;
  end;
  { P2-167 折叠告警边沿：折叠缓存是 fail-soft 的（坏文件/超帽/IO 失败都
    不崩不弹），但完全静默等于用户看不到「折叠态没恢复」。桥侧按边沿把
    新增计数交一次（取走即清空），此处落同一条 hint 通路（2s TTL）；
    零新增即 ''，不覆盖既有提示。 }
  if FFoldWarnPort <> nil then
  begin
    LNote := FFoldWarnPort.TakeFoldWarnNote;
    if LNote <> '' then
    begin
      FSession.SetCopyHint(LNote);
      LNeed := True;
    end;
  end;
  { t13m 拖选边缘自滚：每拍推进一格（滚完把选区头跟到新露出的行）。
    放在仲裁**之前**——仲裁要用到下面刚读到的 AutoScrollActive 语义。 }
  if FSession.TickAutoScroll then
    LNeed := True;
  { R25 异步保存交付（每拍；无在飞即零操作——非阻塞，写盘在作业线程）。
    交付一次即 EditorSaveFinished 回灌（成功回 clean/失败保脏 + note），
    状态行/页脚下一帧即见；在飞期间的快拍由下方仲裁第 5 参保证。 }
  if PumpEditorSave then
    LNeed := True;
  { E3-T7 文件指纹泵：编辑面在场才注册观察 + 1s 节流 stat；命中即页面页头
    提示（`外部已变更 F5 安全合并`），本拍求重渲。关页即注销，空闲零 IO。 }
  if PumpEditorWatch(LNow) then
    LNeed := True;
  { T6.2 L4：排空 LSP 通知（publishDiagnostics → 页诊断 store）；命中即
    求重渲。空端口轮询恒 False，未启用零开销。 }
  if PumpEditorLsp then
    LNeed := True;
  { T7.4 L2：blame 异步结果交付（完成即 hint 回显；无在飞零开销）。 }
  if PumpBlame then
    LNeed := True;
  { T7.4 L3c：磁盘 diff 异步结果交付（完成才开审阅面板）。 }
  if PumpDiskDiff then
    LNeed := True;
  { T6.3 L2b：排空特性响应（补全等）→ 页面弹层。与通知泵并列、各自有界；
    无 pending 时协调器早退，未启用零开销。 }
  if PumpLspResponses then
    LNeed := True;
  { T6.3 L3b：hover 驻留触发（光标静止超阈值 → 发一次 hover 请求；
    移动即关浮层并重置计时）。无能力/无端口时零请求。 }
  if PumpHoverDwell(LNow) then
    LNeed := True;
  { E3-T3 高亮泵（每拍；CONTRACT §E1.5）。编辑页不在场即零操作
    （EditorFile=nil 早退）；**无欠账（前沿已到末行）同样早退**——欠账即泵，
    清完即停，否则每拍提交/取件会把「平面在场」变成永久 60fps 重渲。
    双判据：拍内循环由纯函数 PumpShouldContinue 裁决——
    ① 时间预算 CODE888_TUI_EDIT_HIGHLIGHT_PUMP_BUDGET_US（1/4 帧 = 4ms），
       预算内尽量连推进多片，到预算即让帧；
    ② 行数上限 CODE888_TUI_EDIT_HIGHLIGHT_MAX_LINES（整篇行帽），防单拍
       无限推进。
    每拍：生产提交现行任务记录（同 path latest-wins 幂等）→ 取件 → 五校验
    （stale 丢弃）；随后拍内按双判据连推多片，每片目标行 = 前沿 + SLICE →
    `UpgradeToLine` 返**真实干净前缀**（core `CleanLineCount`；状态稳定短路
    可一次跳满整篇）→ 前沿按返回值推进（不再按目标行数估值）。有推进即求重渲。
    内容改动已不再走整篇重建/重灌：改动落账按 core 改动跨度增量失效并回拉前沿
    （`editor.NoteEdited`），本拍只推进前沿，故这里没有「内容脏」分支。
    节拍由下方仲裁第 4 参保证（欠账即 16ms 快拍，欠账清完回空闲闸）。 }
  { 只有真实推进才求重渲：取件成功但本拍零前进（无新干净行）画面不变，
    不触发整帧重渲（避免前沿停滞时被泵拖成 60fps 空转）。 }
  if PumpEditorHighlight > 0 then
    LNeed := True;
  { t13b 单点仲裁：滚动 16ms 优先于重试 250ms，互不覆盖；双闲回 -1
    （core 主循环即回落 IdleTickInterval；此处每 tick 按双闲/活跃同步该值，
    空闲关闸 0.1% 的真正生效点——IdlePollTimeoutMs 供单测直驱决策逻辑）。
    t13m 把「拖选边缘自滚」并进 16ms 那一档：自滚不按滚动节拍出帧，主循环
    就回落 2000ms 空闲节拍，拖到边缘会一卡一卡。锚 grok-build 把
    `has_drag_autoscroll()` 列为 TickDemand::Fast 的析取项（app_view.rs:5696）。
    E2-T1 高亮欠账同并 16ms 档（§E1.5 第 4 参；欠账 = 升级面在场 ∧ 前沿未
    到末行，清完自然回落，故空闲闸只需同看这一位）。
    R25 保存在飞同并 16ms 档（第 5 参）：保存本身短（243KB 真盘 p50 7.1ms），
    但结果要下一拍才交付——空闲闸下会拖到秒级才见「保存中→已保存」；
    在飞即快拍，交付后自然回落，故空闲闸同看这一位。 }
  if LoadingActive then
    TickInterval := CODE888_TUI_TICK_STREAM_MS
  else
    TickInterval := LoopArbitrateTick(FSession.ScrollStreamActive or
      FSession.AutoScrollActive, FSession.RetryCountdownActive, TickInterval,
      FSession.EditorHighlightActive, FSaveJob.Busy or FBlameJob.Busy or FDiskDiffJob.Busy);
  { R836：请求踢一程——窗内强制流节拍（覆盖仲裁档位），窗过期即时清零
    交回仲裁（空闲闸口径不变：只在请求后短窗内替换本 tick 档位）。 }
  if LoopTurnKickActive(FTurnKickUntilMs, ElapsedMs) or InputKickActive then
    TickInterval := CODE888_TUI_TICK_STREAM_MS
  else
    FTurnKickUntilMs := 0;
  { T-14：装载在飞即流节拍（空闲闸同样不落 2000ms）。 }
  if LoadingActive then
    IdleTickInterval := CODE888_TUI_TICK_STREAM_MS
  else if (not FSession.ScrollStreamActive) and
     (not FSession.AutoScrollActive) and
     (not FSession.RetryCountdownActive) and
     (not FSession.EditorHighlightActive) and
     (not FSession.NeedsAnimationFrame) and
     (not FSession.Model.HasPendingMermaid) and
     (not FSaveJob.Busy) and (not FBlameJob.Busy) and (not FDiskDiffJob.Busy) then
    IdleTickInterval := CODE888_TUI_TICK_IDLE_MS;
  if LNeed then
    FCache.RequestRedraw;
  if (FRun <> nil) and FRun.QuitRequested then
    Quit;
end;

end.
