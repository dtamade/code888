unit code888.tui.runtimeport;

{**
 * M13 S23 — TRuntimeBridge：IRuntimePort 真实现（薄编排门面）。
 * 内聚分组下沉 cells（快照/流尾/confirm/折叠/多根/优化/工作区值面）；
 * 桥内仅持锁编排 + 会话装配 + 守卫链，不自建磁盘语义。
 *
 * UI 主循环与池任务线程通过「快照镜像」交换数据（docs/tui/EVENTLOOP.md §3-4）：
 *   - turn 线程热路径：每 delta → AppendStreamDelta（流分段增量 + State 轻跟进 +
 *     SnapshotTouch bump，无锁内 GetState 全量快照；GetState 锁外取只走边界）
 *   - turn 边界/装配：SetMirror（GetState 锁外取 + 锁内引用换出 + 原子发布）
 *   - UI 线程：PollSnapshot（无锁快查无推新即返，有推新 → 持短锁换出）
 *   - Cancel：RequestCancel（原子置态 + 打断 token；磁盘事件 turn 线程落）
 *   - Destroy：RequestCancel + 10s join，超时记因后继续阻塞等收束再释放（不抛，不放弃）
 * 线程安全：session.FMessages 从不原位改写（P8）→ 快照数组引用零拷贝安全；
 *           其余字段全部在互斥锁内整体赋值。
 * 禁止 uses FPC SysUtils。
 *}

{$mode objfpc}{$H+}

interface

uses
  { 接口声明仅需门面 + 端口 + 同步/线程/目录条目/git 句柄；
    fs/path/git 实现、errors/encoding/exception/text.conv 均为体-only，
    已下沉至 implementation（收敛 interface 直连面，IRuntimePort 为唯一消费缝） }
  nextpas.core.base,
  nextpas.core.sync,
  nextpas.core.thread,
  nextpas.core.fs.base, { ListDir 签名公开 TDirEntryArray，接口必需 }
  nextpas.core.fs.dir,
  nextpas.core.fs.watch, { E3-T7-α 观察器句柄字段类型（接口必需） }
  nextpas.core.git.intf,
  code888.protocol,
  code888.session,
  code888.workspace.permission,
  code888.workspace.permission.accepts,
  code888.runtime,
  code888.runtime.workflow,
  code888.runtime.breakpoint,
  code888.runtime.ops,
  code888.tools.mcp.store,
  code888.tui.port,
  code888.tui.editor.gitmark,   { T7.4 L1：git gutter 标记类型 }
  code888.workspace.git,        { T7.4 L2：blame 归属类型 }
  code888.tui.runtimeport.cells;

type
  { M7×D19 刀 3：工作树恢复状态（UI 状态条展示面；bridge 每次装配后更新）
    快照面类型由端口统一导出，桥实现复用端口定义保证 IRuntimePort 一致 }
  TTuiWorkspaceInfo = code888.tui.port.TTuiWorkspaceInfo;
  TStreamPhase = code888.tui.port.TStreamPhase;

  { t14b 桥错误面可观测：TUI 本地分类码（不改 runtime/provider 转圈逻辑；
    仅桥内 turn/optimize 失败分类 + 内存日志；热路径零新增分配。
    P1 显式记因：tbeConfirmTimeout=confirm 120s 硬超时 fail-closed；
    tbeDestroyJoinTimeout=Destroy 10s join 超时记因后继续阻塞等收束（只记因不抛，不放弃）） }
  TTuiBridgeErr = (tbeNone, tbeTurnCore, tbeTurnUnknown, tbeFinishCore,
    tbeOptimizeNoRuntime, tbeOptimizeFailed, tbeOptimizeException,
    tbeConfirmTimeout, tbeDestroyJoinTimeout, tbeLoadFailed);

  { T-14：一次装配产物（会话 + runtime + 只读派生 + 折叠缓存）。
    在 worker 线程完整构建后才发布到桥字段；构建失败时整组释放，
    旧绑定零触碰（同步换绑的失败回落语义由此天然成立）。 }
  TBoundSet = record
    Session: TSession;
    Runtime: TRuntime;
    Work: TWorkspaceView;
    Fold: TFoldCache;
    TreeFold: TFoldCache;
    NavJson: string;                     { T4.6：绑定时从 editor-nav.json 读一次 }
  end;

  { 运行时桥：IRuntimePort 真实现 + UI 侧轮询入口 }
  TRuntimeBridge = class(TInterfacedObject, IRunPort, ISnapshotPort, IFoldPort,
    ITreeFoldPort, IFoldWarnPort, IWorkspacePort, IWorkspaceRead, ILoadPort,
    INavPort,
    IMcpStatusPort, IWorkflowPort, IRewindPort, IRuntimePort)
  private
    FHome: string;
    FRoot: string;
    FSession: TSession;
    FRuntime: TRuntime;
    { 工作区分组 cell（M7×D19 刀 3+4：派生面收敛于 cells.TWorkspaceView） }
    FWork: TWorkspaceView;
    { 装配 config 不透明引用（不 owns；经 runtime 门面消费，零拷贝引用） }
    FConfig: TObject;
    { R-B54：项目层 config 的指纹（size + mtime ns）——用来判断运行期是否
      被改过。0/0 = 尚未登记（首次调用必读）。 }
    FProjCfgSize: Int64;
    FProjCfgMTime: Int64;
    { M7×D19 刀 8: 信任档位确认后的生效档位覆盖（''=不覆盖；
      constructor 传入——workspace/full-access 拒绝确认 → 降级 read-only，
      首帧 NewBound 即按确认结果装配） }
    FProfileOverride: string;
    { T-23：CLI 显式模型/强度（空=沿会话 meta/provider 缺省；NewBound
      在装配前落 meta，装配时由簇统一下发） }
    FInitialModel: string;
    FInitialEffort: string;
    FLock: INativeMutex;
    { 快照镜像 + 流尾分组（cells：锁内换引用 + 版本++；零拷贝） }
    FMirror: TSnapshotMirror;
    FStream: TStreamTail;
    FBusy: Boolean;
    FError: string;
    FErrCode: TTuiBridgeErr;
    FErrLog: array of string;
    FErrCount: Integer;
    { FM-J：最近一次 ListDir 的 IO 失败粘滞（成功清零；loop 即查即用）。 }
    FListDirFailed: Boolean;
    { E3-T7-α 外部变更观察（core fs.watch；懒创建 + 已注册路径表防重复
      Add 双投递；FWatcher=nil 即未启用，Poll 直接 False）。 }
    FWatcher: IFsWatcher;
    FWatchPaths: array of string;
    FQuit: Boolean;
    { T-31 workflow 面：开关/上限在构造时从配置冻结（TUI 生命周期内不变）；
      取消位由 CancelRun 置位、runner 在步边界消费；完成回执单槽供
      OnTick 取走（工作线程只写不读 UI 状态）。 }
    FWorkflowEnabled: Boolean;
    FWorkflowMaxSteps: Integer;
    FWorkflowCancel: Boolean;
    FWorkflowResultNote: string;
    FPool: IThreadPool;
    { 优化通道分组（S33b：独立版本队列，不占 turn 锁；provider 由 runtime 持有） }
    FOpt: TOptCell;
    { 折叠分组（S41：NewBound 读一次 + 写回同步） }
    FFold: TFoldCache;
    { T4.6 导航态：绑定时读一次 editor-nav.json（LoadNavStateJson 取回），
      写回由 INavPort.SaveNavStateJson 按指纹 diff 落盘。 }
    FNavJson: string;
    { 左栏折叠态分组（S45b：工作区桶、跨会话恒定，故读一次即可；
      写回由 efTreeFoldSave 驱动，每次折叠动作一次） }
    FTreeFold: TFoldCache;
    { P2-167：折叠告警展示面状态（三件全在锁内）——
      FSeen = 上次已观察到的累计计数（差分基线；换绑重置），
      FPending = 自上次取走以来新增的计数（IFoldWarnPort 边沿交付），
      两者与 FFold/FTreeFold 的 Warn 累加保持同步。 }
    FFoldWarnSeen: TFoldWarn;
    FFoldWarnPending: TFoldWarn;
    { confirm 值面分组（B3a：事件句柄留桥内，问询值面交 cells） }
    FConfirmEvent: IEvent;
    FConfirm: TConfirmBox;
    { P1 Destroy 显式记因：join 超时降级原因串（destructor 内短锁记录，
      UI/日志经 DestroyNote/LastErrorCode 可读；''=正常 join；不抛） }
    FDestroyNote: string;
    { K93：多根项目注册表（launch 装配一次；构建后只读=无锁安全；
      nil=未装配 → move fail-closed False） }
    FRegistry: TProjectRegistry;
    FGitMgr: IGitManager;   { K99：变更随迁三段式的 git 面（SetProjectRoots 装配） }
    { P3-bptui：本地断点管理表（TUI 单进程面；server 表是 daemon 面，
      两表不共享——TUI 直连本地 runtime，设点即推送 SetBreakpoints；
      忙态/无会话/坏参 fail-closed False + ANote，不抛）。 }
    FBp: TBreakpointRegistry;
    { T-14 加载相位（异步换绑）：相位/注记/世代全在 FLock 内读写；
      世代递增防过期装载回写，FDestroying 让在飞装载在销毁时丢弃产物，
      FBound 区分首装（无旧会话可回落）与换绑。 }
    FPhase: TTuiLoadPhase;
    FPhaseNote: string;
    FLoadGen: Int64;
    FBound: Boolean;
    FDestroying: Boolean;
    { 异步换绑发布后旧会话/运行时延迟到 UI 线程回收：worker 只换字段，
      释放留给 UI（正在读旧对象的 UI 调用不会撞上 UAF）；失败装载的
      新产物在 worker 内直接释放（从未发布）。 }
    FRetired: array of TObject;
    { Seams: NewBound/SetMirror = binding + mirror;
      ResolvePendingConfirm/RunTurnAsync/FinishTurn = turn;
      RunOptimizeOnce/SetOptimizeDone = optimize; heavy logic lives in
      same-unit Bridge* free functions + cells, bridge methods only orchestrate. }
    procedure NewBound(const ASessionId: string);
    { T-14：异步装载任务体（worker 线程）——构建 → 发布或失败；
      世代不匹配/销毁中即丢弃。 }
    procedure PublishBound(var ASet: TBoundSet; AGen: Int64);
    procedure FailBound(AGen: Int64; const AMsg: string);
    function BeginAsyncBound(const ASessionId: string): Boolean;
    procedure ReapRetired;
    { T-23：有效 provider 族与当前模型（选择/清单/状态栏共用读面） }
    function EffectiveProviderFamily: string;
    { P2-167：折叠告警观察（须在 FLock 内调用）——把 FFold/FTreeFold 的累计
      计数与上次基线差分后并入待交付队列；同一笔故障只入队一次。 }
    procedure FoldWarnObserve;
    function EffectiveSelectedModel: string;
    procedure SetMirror;
    procedure ResolvePendingConfirm(AApproved: Boolean;
      const AFeedback: string);
    procedure RunTurnAsync(const AText: string);
    procedure FinishTurn;
    procedure RunOptimizeOnce(const AText: string);
    procedure SetOptimizeDone(const AOut: string; AOk: Boolean);
  public
    { K65 流式文本通道（turn 线程写 / UI tick 读；锁内）。
      仅 text_delta 入通道（thinking/tool 面留既有 UI）；版本++驱动重渲 }
    procedure AppendStreamDelta(const ADelta: TStreamDelta);
    function PollStreamTail(out AThink, AText: string): TStreamPhase;
    procedure ClearStreamText;
    { K71：整轮重试前挂起换装（不清屏）；下一流式 delta 到达时原子清旧 }
    procedure MarkStreamPendingWipe;
    { 刀 8: AProfileOverride 信任档位启动确认结果（''=不覆盖=config 提取值；
      经 constructor 传入 → 首帧 NewBound 即按确认后档位装配，不留窗口）
      T-14：ADeferLoad=True 时不同步装配，投递后台装载（首帧只画
      loading 态）；AInitialSessionId 为 `-r <id> tui` 的恢复目标。 }
    constructor Create(const AHome, ARoot: string; const ACfg: TObject = nil;
      const AProfileOverride: string = ''; const AModel: string = '';
      const AEffort: string = ''; ADefineLoad: Boolean = False;
      const AInitialSessionId: string = '');
    destructor Destroy; override;
    { S33：补全目录条目（只读单层；隐藏剔除；会话根内） }
    function ListDir(const ABase: string): TDirEntryArray;
    { FM-J：最近一次 ListDir 失败粘滞读数（见字段注）。 }
    function ListDirFailed: Boolean;
    { IRuntimePort }
    procedure RunRequest(const AText: string);
    procedure CancelRun;
    procedure ResumeSession(const AId: string);
    procedure NewSession;
    procedure ContinueRun;
    procedure OptimizePrompt(const AText: string);
    procedure RequestStatus;
    { T-23：模型清单/切换（IRunPort 选择面；校验归模型单元，落 meta + 下发） }
    function ModelChoices(out AChoices: TStringArray; out ANote: string): Boolean;
    function SelectModel(const AModel, AEffort: string; AResetModel,
      AEffortGiven: Boolean; out ANote: string): Boolean;
    { T-32：/rewind（IRewindPort；只读计数 + 保留前 n turn 回滚；
      忙/无会话/越界/无可回滚 = False + ANote，不抛） }
    function RewindUserTurns: Integer;
    function RewindToTurn(ATurn: Integer; out ANote: string): Boolean;
    procedure Quit;
    { UI 循环轮询：版本推新 → 换出最新快照（True）并标已读 }
    function PollSnapshot(out Snap: TSessionSnapshot): Boolean;
    { S33b：优化结果轮询（UI 线程；有结果 → 换出并标已读） }
    function PollOptimizeResult(out AText: string; out AOk: Boolean): Boolean;
    { B3a：confirm 问询轮询（UI 线程；True = worker 阻塞待应答） }
    function PollConfirm(out ATool, AReason: string): Boolean; overload;
    { R-B33：确认同时带出待决工具 input（操作台展示命令/路径/scope）。 }
    function PollConfirm(out ATool, AReason, AInputJson: string): Boolean;
      overload;
    { B3a：confirm 应答（UI 线程；唤醒 worker；无待决 no-op）。
      B69：拒绝可附理由经 AFeedback 回传（''=无理由） }
    procedure AnswerConfirm(AApproved: Boolean; const AFeedback: string);
    { F-F：always 批准应答（UI 线程；同批准 + Always 置位；
      拒绝/无待决恒 no-op，always 不沾拒绝路径）。 }
    procedure AnswerConfirmAlways;
    { B3a：confirm 阻塞问询（turn 线程经 BridgeConfirmProc；True = 已应答。
      F-F always 通道：AAlways=True = 用户显式 always（批准有效）。
      门测经本缝直驱问询路径，不得下沉 private） }
    function AskConfirm(const AToolName, AReason: string;
      out AApproved: Boolean; out AFeedback: string;
      out AAlways: Boolean): Boolean;
    { S24 会话 picker 数据：当前根下最近会话（只读磁盘；锁内短操作） }
    function ListRecent: TSessionMetaArray;
    { K62 picker 两段式删除出口：绑定中会话与 busy 拒绝；
      磁盘删除经 code888.session.DeleteSession }
    function DeleteSessionById(const AId: string): Boolean;
    { K84/K85：picker 重命名出口——当前绑定会话经 runtime SetSessionTitle
      （非 busy 前提），其余磁盘 meta 改写；守卫链同 delete }
    function RenameSessionById(const AId, ANewTitle: string): Boolean;
    { K93：多根注册表装配（launch 启动时一次；构建期解析后只读）。
      未装配时 MoveSessionById fail-closed False }
    procedure SetProjectRoots(const AMgr: IGitManager; const ARoots: TStringArray);
    { K93：picker 跨根迁移出口——绑定中会话 v1 拒绝（append 句柄随目录
      迁移断持久化）、busy/空参拒绝、未装配注册表 fail-closed；
      其余走 code888.session.MoveSession 域操作（同项目守卫+原子重键） }
    function MoveSessionById(const ASrcId, ASrcKey, ADstRoot: string;
      AWithChanges: Boolean = False): TSessionMoveOutcome;
    { S41 折叠持久化：当前绑定会话的折叠 Id 集（取回；NewBound 读一次缓存） }
    function TakeFoldIds: TuiFoldIdArray;
    { S41 折叠持久化：差异写回当前绑定会话 ui.json（原子写；失败静默不崩） }
    function SaveUiFoldState(const AIds: array of string): Boolean;
    { T4.6 编辑器导航态：换绑时读回的 JSON / 指纹 diff 后的原子写回。
      读写都 fail-soft（坏文件/超帽/IO 失败不崩、不抛）。 }
    function LoadNavStateJson: string;
    function SaveNavStateJson(const AJson: string): Boolean;
    { S45b 左栏折叠态：工作区桶的折叠项目键集（取回；NewBound 读一次缓存，
      跨会话恒定故不随换绑重读） }
    function TakeTreeFoldKeys: TuiFoldIdArray;
    { S45b 左栏折叠态：规范 JSON 原子写 tree/<wsKey>/fold.json（失败静默） }
    function SaveTreeFoldJson(const AJson: string): Boolean;
    { P2-167：折叠告警边沿交付（自上次取走以来的新增计数 → 行文；
      '' = 无新增。取走即清空，同一笔故障不重复刷屏）。
      观察点在两次换绑后（装载期告警；基线先归零）与两次写回后
      （写盘失败），全在 FLock 内差分，见 FoldWarnObserve。 }
    function TakeFoldWarnNote: string;
    { M7×D19 刀 3：工作树恢复状态（状态条展示；nil 安全——'unavailable' 带 error） }
    function WorkspaceInfo: TTuiWorkspaceInfo;
    { P3-bptui：断点面二法（IRunPort 写一 + ISnapshotPort 读一；
      本地表 + 推送 FRuntime；忙态写拒、读放行；不抛；
      P2-47 加显式 enabled 入口；P2-61 删恒启用旧别名）。 }
    function BreakpointSetEnabled(const ATool, AInput: string;
      AEnabled: Boolean; out ANote: string): Boolean;
    function BreakpointClear(const AId: string;
      out ANote: string): Boolean;
    function BreakpointList(out ANote: string): Boolean;
    { P2-10 jobs slash 只读面（在表快照只读行文；FRuntime=nil 即
      'no background jobs'；忙态可读；不抛）。 }
    function JobsList(out ANote: string): Boolean;
    { P3-panel row5：cap 回执（本地窄口恒 False=不灰；
      daemon IdeCaps 另见 server CONTRACT §9.5；不抛）。 }
    function BreakpointCapped(out ACapped: Boolean): Boolean;
    { P2-6 jobs 宿主节拍泵（TUI OnTick 每拍直驱：无前台 turn 时推进
      心跳 + 终态落轨一次；返回收割到的终态数；FRuntime=nil 即 0；
      FSession=nil 即只推心跳不落轨（Tick 侧语义）；收割>0 即同步
      刷新镜像（下拍 PollSnapshot 即见 job_finished）；不抛）。 }
    function JobsTick: Integer;
    { R-B37：本会话 always 授权驾驶舱（IRunPort/ISnapshotPort 同签名）。
      list：行文（空表明确空态）；clear：0=全清、n=删第 n 条；
      未知索引 False 不静默；不抛。 }
    function PermissionsList(out ANote: string): Boolean;
    function PermissionsClear(AIndex: Integer; out ANote: string): Boolean;
    function MirrorPermissions(const AKeys: array of string): Boolean;
    function ClearPermissions: Boolean;
    function PermissionsAccept(AIndex: Integer; out ANote: string): Boolean;
    function PermissionsRevoke(AIndex: Integer; out ANote: string): Boolean;
    { R-B52：启动提示用——待接受的项目层放宽规则文本（空 = 不提示）。 }
    function PendingProjectRules: TStringArray;
    
{ R-B54：项目 config 在运行期被改过就重读并重算待接受清单。
      AChanged=True 表示清单确实变了（调用方据此提示用户）。指纹没变则
      零 IO、零重算。读失败 fail-soft：保留旧态，不把规则当「已删除」。 }
    function RefreshProjectRules(out AChanged: Boolean): Boolean;
    { R-B55：按规则原文接受（审阅面板路径；只接受仍在待接受清单里的）。 }
    function PermissionsAcceptRules(const ARules: TStringArray;
      out ANote: string): Boolean;
    { R-B58：本项目的已接受规则原文（供可滚动面板；状态栏单行会截断）。 }
    function PermissionsAcceptedRules: TStringArray;
    { E2-T1 窄口三法（port.pas §E1.2 声明面已冻结，签名逐字对齐；桥只报
      事实，裁决留 TUI 侧 EditorOpenVerdictOf / ExternalEditDecide）：
      读面入 IWorkspacePort，写面/外部编辑面入 IRunPort（§31 写只经窄口）。 }
    function ReadFileText(const APath: string; ACap: Int64; out AText: string;
      out AByteLen: Int64; out AHasNul, AValidUtf8: Boolean;
      out ANote: string): TuiFileReadStatus;
    { E3-T7-α 文件指纹（port.pas 同批加性）：size + mtime(ns)；缺失/目录/异常
      → False；不抛（W5b 外部变更提示的采集面）。 }
    function StatFile(const APath: string; out ASize, AMTime: Int64): Boolean;
    function WatchAdd(const APath: string): Boolean;
    function WatchPoll(out APath: string; out AKind: TTuiWatchKind): Boolean;
    procedure WatchRemove(const APath: string);
    function FileSave(const APath, AText: string; out ANote: string): Boolean;
    function ExternalEditRun(const APath, ASeedText: string; ACap: Int64;
      out ANewText: string; out AExitCode: Integer;
      out AStale, ANewOverCap, ANewBad: Boolean;
      out ANote: string): Boolean;
    { t14a 只读仓储面（IWorkspaceRead；复用 core git 只读，不触 workspace 写路径；不抛） }
    function RepoDiscover(const AStartPath: string): string;
    function DiffQuery(const AWorkRoot, ARef: string;
      out AHunks: TWorkspaceDiffHunkArray; out AError: string): Boolean;
    property IsBusy: Boolean read FBusy;
    property ErrorText: string read FError;
    { t14b：桥本地分类码 + 环形内存日志（UI 诊断可读；锁内读） }
    function LastErrorCode: TTuiBridgeErr;
    function ErrorLogCount: Integer;
    function ErrorLogAt(AIdx: Integer): string;
    { P1 Destroy 降级显式记因读口（''=正常 join，无超时放弃） }
    function DestroyNote: string;
    property QuitRequested: Boolean read FQuit;
    { 刀 21：会话根/home（OSC 8 链接检测的路径基准）}
    property SessionRoot: string read FRoot;
    property SessionHome: string read FHome;
    { IRuntimePort 属性 getter（接口映射） }
    function GetSessionRoot: string;
    function GetSessionHome: string;
    function GetQuitRequested: Boolean;
    { T-14 ILoadPort：装载相位读面 + 异步换绑发起 + 完成回执。
      TakeLoadCompletion 兼作 UI 线程旧对象回收点（每拍调用一次）。 }
    function LoadPhase: TTuiLoadPhase;
    function LoadNote: string;
    function TakeLoadCompletion(out APhase: TTuiLoadPhase;
      out ANote: string): Boolean;
    function BeginResumeSession(const AId: string): Boolean;
    function BeginNewSession: Boolean;
    { T-24 IMcpStatusPort：本进程 store 只读快照（多行 #10 连接；
      不触 wire、不起进程、不阻塞 UI 线程）。 }
    function McpStatusNote: string;
    function McpToolsNote: string;
    { T-31 IWorkflowPort：列表/状态只读；run 与 turn 共用忙态与取消位，
      工作线程顺序执行 phase turn，完成回执留给 OnTick。 }
    function WorkflowListNote: string;
    function WorkflowStatusNote(const AName: string): string;
    function StartWorkflowRun(const AName: string; out ANote: string): Boolean;
    function TakeWorkflowResult(out ANote: string): Boolean;
    function WorkflowCancelled: Boolean;
    procedure RunWorkflowAsync(const AMeta: TWorkflowMeta;
      AMaxSteps: Integer);
    { 非引用计数桥：loop 持有接口 + launch 手动 Free 共存，禁用自动释放 }
    function _AddRef: LongInt; cdecl;
    function _Release: LongInt; cdecl;
  end;

{ Synchronous hosts only; UI keeps polling. Caller owns lifetime and serial admission. }
function TuiBridgeWaitIdle(ABridge: TRuntimeBridge; ATimeoutNs: Int64): Boolean;
{ B80 迁移目标路径规整单点（K93 实现，见 implementation：
  trim → 绝对化 → 去尾分隔符；调用方空参前置守卫）。
  接口暴露仅供门测直驱契约，生产调用仍走 MoveSessionById。 }
function NormalizeMoveDstRoot(const APath: string): string;

{ t14b 桥错误面诊断串（纯函数；门测直驱契约）。 }
function TuiBridgeErrToStr(ACode: TTuiBridgeErr): string;
{ R720 开仓失败文案单源（DiffQuery 开仓抛错/空柄两腿各一处手写，改词须两改；
  此处叶常量唯一文本环 + 纯函数，两腿同词消费，门测同词钉住）。 }
const
  kPortOpenFailedPrefix = 'open failed: ';
function PortOpenFailedText(const ARepoPath: string): string;
const
  kPortEmptyRootText = 'empty work root';
function PortEmptyRootText: string;
const
  kPortDiscoverFailedText = 'discover failed';
function PortDiscoverFailedText: string;
const
  kPortNotGitPrefix = 'not a git repository: ';
function PortNotGitText(const AWorkRoot: string): string;

const
  kPortDiffFailedPrefix = 'diff failed: ';
function PortDiffFailedText(const AErr: string): string;
const
  kBridgeDestroyJoinTimeoutText = 'destroy_join_timeout_10s: turn worker did not exit in 10s, waited until exit';
function BridgeDestroyJoinTimeoutText: string;

{ 词法根内判定经 cells 本地单源（core.path 纯串；门测 parity 面）。 }
function TuiPathWithinRoot(const ARoot, APath: string): Boolean;

{ R25 原子写单源（§31 写只经窄口）：桥 FileSave 体与门测/探针真盘腿
  （tuitest.fakeport 真盘模式）同源直调，禁第二实现；语义见 implementation。
  接口暴露仅供门测/探针直驱，生产写路径仍走 IRunPort.FileSave。 }
function TuiFileSaveAtomic(const APath, AText: string;
  out ANote: string): Boolean;

{ T7.4 L1：编辑器 git gutter 取数（路径 → 工作区 diff 的 hunk 行号）。
  仓库发现/打开/diff 全经 workspace.git 只读包装；非仓库/坏 ref/权限/
  路径不在仓内 → nil（fail-soft，gutter 静默）。 }
function TuiEditorGitDiffHunks(const APath: string): TEditorGitHunkArray;

{ T7.4 L2：单行 blame 窄口（路径 + 1-based 行 → 归属）。非仓库/越界/无历史
  → False（fail-soft）。libgit2 全文件归属较慢，调用方必须放异步 worker。 }
function TuiEditorGitBlameLine(const APath: string; ALine: Integer;
  out AInfo: TGitBlameLineInfo): Boolean;

implementation

uses
  code888.runtime.confirmctx,

  { 体-only 依赖收敛于此（接口仅门面 + 端口）：
    TUI 仅经 runtime 命令/快照面 + session 门面装配（registry）；
    配置/装配/对比/优化一律经 runtime 门面，迁移经 session 门面，
    工作区派生/折叠/路径经 cells，体内不直连 provider/env/permission/foldpersist。 }
  nextpas.core.fs,
  nextpas.core.fs.path,
  nextpas.core.path,
  nextpas.core.git.base,
  nextpas.core.git.factory,
  nextpas.core.errors,
  nextpas.core.encoding,
  nextpas.core.exception,
  nextpas.core.text.conv,
  nextpas.core.time,
  { E2-T1 三法体-only 依赖：写面 string→bytes（bytes.ops 单源）+ 外部编辑
    （process 原语/env 读面）；T4.7 读面事实改由 editor.encoding.FileReadFacts
    单源（原始字节直读 + UTF-16 BOM 感知的 binary 门），接口面零新增。 }
  nextpas.core.bytes.ops,
  nextpas.core.os.env,
  nextpas.core.process,
  nextpas.core.process.base,
  code888.tui.editor.encoding,   { T4.7：FileReadFacts 读侧 binary 门单源 }
  code888.runtime.jobs,
  code888.config,
  code888.runtime.workflow.exec,
  code888.runtime.workflow.run,
  code888.runtime.workflow.spec,
  code888.tools.mcp.runtime,
  code888.tui.img,
  code888.version,
  code888.provider.model;

type
  { T-14 后台装载载荷（与 turn/opt 同池；堆分配存活到任务完成）。 }
  PLoadArgs = ^TLoadArgs;
  TLoadArgs = record
    Bridge: TRuntimeBridge;
    SessionId: string;
    Gen: Int64;
  end;

  { T-31 workflow run 载荷（规格按值随任务走；字符串引用计数随 Dispose 释放）。 }
  PWorkflowArgs = ^TWorkflowArgs;
  TWorkflowArgs = record
    Bridge: TRuntimeBridge;
    Meta: TWorkflowMeta;
    MaxSteps: Integer;
  end;

{ N4：保留 inline 转发（调用面 tests/tui/test_loop TestTuiPathWithinRoot 锁定；
  体内仅一行委托 CellPathWithinRoot，禁展开第二实现；见 check-duplication 规则 7）。 }
function TuiPathWithinRoot(const ARoot, APath: string): Boolean; inline;
begin
  Result := CellPathWithinRoot(ARoot, APath);
end;

{ R720 开仓失败文案单源实现（与 kPortOpenFailedPrefix 同词；改词即两腿同红）。 }
function PortOpenFailedText(const ARepoPath: string): string;
begin
  Result := kPortOpenFailedPrefix + ARepoPath;
end;
function PortEmptyRootText: string;
begin
  Result := kPortEmptyRootText;
end;
function PortDiscoverFailedText: string;
begin
  Result := kPortDiscoverFailedText;
end;
function PortNotGitText(const AWorkRoot: string): string;
begin
  Result := kPortNotGitPrefix + AWorkRoot;
end;
function PortDiffFailedText(const AErr: string): string;
begin
  Result := kPortDiffFailedPrefix + AErr;
end;
function BridgeDestroyJoinTimeoutText: string;
begin
  Result := kBridgeDestroyJoinTimeoutText;
end;

{ t14b 错误面：分类码→稳定诊断串（UI 日志/断言可读；纯函数无异常）。 }
function TuiBridgeErrToStr(ACode: TTuiBridgeErr): string;
begin
  Result := 'unknown';
  case ACode of
    tbeNone: Result := 'none';
    tbeTurnCore: Result := 'turn_core';
    tbeTurnUnknown: Result := 'turn_unknown';
    tbeFinishCore: Result := 'finish_core';
    tbeOptimizeNoRuntime: Result := 'optimize_no_runtime';
    tbeOptimizeFailed: Result := 'optimize_failed';
    tbeOptimizeException: Result := 'optimize_exception';
    tbeConfirmTimeout: Result := 'confirm_timeout';
    tbeDestroyJoinTimeout: Result := 'destroy_join_timeout';
    tbeLoadFailed: Result := 'load_failed';
  end;
end;

{ R25 写面单源（IRunPort.FileSave 窄口体；§31：写只经窄口，TUI 不旁路）：
  core fs.WriteAtomic（同目录临时 + fsync + rename）原子落盘；权限沿原文件
  Stat.Permission（新文件缺省 PermDefault）；失败即 False + ANote（调用方保
  buffer 与 dirty 态，不静默丢字）；全程不抛。R25 起本写入由 loop 的保存
  作业线程调用（nextpas.core.tui.task），无共享态 → 线程内自洽。

  E3-T7 备份：覆盖已有文件前侧写 `<path>.code888.bak`（最近 1 份、原子、帽内
  ——源文件本身已在打开帽内；读失败/超帽/写失败一律不阻断主保存，备份是
  附赠面）。成功备份在 ANote 里回「已备份」供页脚提示（成功本无行文，
  调用方只在非空时显示）。 }
function TuiFileSaveAtomic(const APath, AText: string;
  out ANote: string): Boolean;
var
  LPerm: TFilePermission;
  LInfo: TFileInfo;
  LBak: string;
begin
  ANote := '';
  Result := False;
  if APath = '' then
  begin
    ANote := 'save failed: empty path';
    Exit;
  end;
  try
    LPerm := PermDefault;
    if Exists(APath) then
    begin
      LInfo := Stat(APath);
      LPerm := LInfo.Permission;
      { 备份当前盘上内容（= 上次保存版本）；任何异常都不影响主保存。 }
      try
        if LInfo.Size <= CODE888_TUI_FILE_MAX_BYTES then
        begin
          LBak := APath + CODE888_TUI_FILE_BAK_SUFFIX;
          WriteAtomic(LBak, ReadFile(APath), PermDefault);
          ANote := '已备份 ' + CODE888_TUI_FILE_BAK_SUFFIX;
        end;
      except
        ANote := '';
      end;
    end;
    WriteAtomic(APath, StringToBytes(AText), LPerm);
    Result := True;
  except
    on E: Exception do
    begin
      ANote := 'save failed: ' + E.Message;
      Result := False;
    end;
  end;
end;

{ t14b 错误面 free 缝：异常→本地分类码 + 诊断串（不抛；零新依赖）。
  EAbort/取消类向上归 unknown（调用方按拒绝/中断收尾，不误标失败码）。 }
function BridgeClassifyTurnErr(E: TObject; out ADetail: string): TTuiBridgeErr;
begin
  if E = nil then
  begin
    ADetail := '';
    Exit(tbeTurnUnknown);
  end;
  if E is nextpas.core.base.ECore then
  begin
    ADetail := nextpas.core.base.ECore(E).Message;
    Exit(tbeTurnCore);
  end;
  if E is nextpas.core.exception.Exception then
  begin
    ADetail := nextpas.core.exception.Exception(E).Message;
    Exit(tbeTurnUnknown);
  end;
  ADetail := E.ClassName;
  Result := tbeTurnUnknown;
end;

{ t14b 错误面 free 缝：桥锁内记错（分类码 + 文本 + 有界环形日志 32 条；
  调用方已持 FLock；只复用既有串引用，无逐 delta 分配）。 }
procedure BridgeNoteError(ABridge: TRuntimeBridge; ACode: TTuiBridgeErr;
  const ADetail: string);
const
  kCap = 32;
var
  LLine: string;
  LI: Integer;
begin
  ABridge.FErrCode := ACode;
  if ACode = tbeNone then
    ABridge.FError := ''
  else if ADetail = '' then
    ABridge.FError := '[' + TuiBridgeErrToStr(ACode) + ']'
  else
    ABridge.FError := '[' + TuiBridgeErrToStr(ACode) + '] ' + ADetail;
  if ACode = tbeNone then
    Exit;
  LLine := ABridge.FError;
  if ABridge.FErrCount < kCap then
  begin
    SetLength(ABridge.FErrLog, ABridge.FErrCount + 1);
    ABridge.FErrLog[ABridge.FErrCount] := LLine;
    Inc(ABridge.FErrCount);
  end
  else
  begin
    { 环形满：逐项前移（串托管引用须经赋值守引用计数，不可用 Move） }
    for LI := 0 to kCap - 2 do
      ABridge.FErrLog[LI] := ABridge.FErrLog[LI + 1];
    ABridge.FErrLog[kCap - 1] := LLine;
  end;
end;

{ S33：补全目录基解析经 cells（相对按会话根；绝对/逃逸回落根；零拷贝透传） }
function TuiResolveListDirBase(const ARoot, ABase: string): string;
begin
  Result := CellResolveListDirBase(ARoot, ABase);
end;

{ 池任务载荷：SubmitDirect 要求 AData 存活到任务完成 → 堆分配
  （server.daemon 的 TTurnArgs 同款模式） }
type
  PTurnArgs = ^TTurnArgs;
  TTurnArgs = record
    Bridge: TRuntimeBridge;
    Text: string;
  end;

  POptArgs = ^TOptArgs;
  TOptArgs = record
    Bridge: TRuntimeBridge;
    Text: string;
  end;

{ threadvar 桥引用：turn 任务线程内流回调取本桥（server.agent 同款模式） }
threadvar
  GBridge: TRuntimeBridge;

{ 流观察者回调（TRuntime 要求全局过程，不能是方法） }
procedure BridgeDelta(const ADelta: TStreamDelta);
begin
  { K65：text_delta 累积进桥流式通道（版本++驱动 UI tick 重渲→尾块渐进） }
  if GBridge <> nil then
    GBridge.AppendStreamDelta(ADelta);
end;

{ K71 整轮重试回调（turn 线程内）：不清屏——置挂起换装标志，新流首帧
  到达时原子清旧草稿再入新文（观感连续：冻结→无缝续写；对比「立即消失」
  无闪烁无惊扰）。最终失败仍走 FinishTurn 清尾 + Failed（诚实呈现）。
  半截内容绝不入库（session 只记成功 Fold 的消息），绝不重复上屏 }
procedure BridgeTurnRestart;
begin
  if GBridge <> nil then
    GBridge.MarkStreamPendingWipe;
end;

{ K83 重试瞬态提示推送（turn 线程内）：note 已写入 runtime，镜像整体
  刷新（GetState 投影带出）+ 版本++——重试窗口无 delta，快照版本不会
  自推，借此让 UI 下次 poll 即见（清除推 '' 同通路归零） }
procedure BridgeRetryNote(const ANote: string);
begin
  if GBridge <> nil then
    GBridge.SetMirror;
end;

{ B3a confirm 回调（TRuntime 要求全局过程，不能是方法；threadvar 取桥，
  与 BridgeDelta 同模式）。nil 桥 → fail-closed 未应答（调用方按拒绝收尾） }
function BridgeConfirmProc(const AToolName, AReason: string;
  out AApproved: Boolean; out AFeedback: string;
  out AAlways: Boolean): Boolean;
begin
  AApproved := False;
  AFeedback := '';
  AAlways := False;
  Result := False;
  if GBridge <> nil then
    Result := GBridge.AskConfirm(AToolName, AReason, AApproved, AFeedback,
      AAlways);
end;

procedure TurnTaskProc(AData: Pointer);
var
  Args: PTurnArgs;
  Prev: TRuntimeBridge;
begin
  Args := PTurnArgs(AData);
  { threadvar 模式（同 server.agent GAgentNotifier）：turn 线程内回调取本桥 }
  Prev := GBridge;
  GBridge := Args^.Bridge;
  try
    Args^.Bridge.RunTurnAsync(Args^.Text);
  finally
    GBridge := Prev;
    Dispose(Args);
  end;
end;

{ T-31：workflow run 与 turn 同池同线程语境（provider 回调经 GBridge 取桥）。 }
procedure WorkflowTaskProc(AData: Pointer);
var
  Args: PWorkflowArgs;
  Prev: TRuntimeBridge;
begin
  Args := PWorkflowArgs(AData);
  Prev := GBridge;
  GBridge := Args^.Bridge;
  try
    Args^.Bridge.RunWorkflowAsync(Args^.Meta, Args^.MaxSteps);
  finally
    GBridge := Prev;
    Dispose(Args);
  end;
end;

{ S33b：优化任务（轻量 completion 一回合；不占 turn 状态） }
procedure OptimizeTaskProc(AData: Pointer);
var
  Args: POptArgs;
  Prev: TRuntimeBridge;
begin
  Args := POptArgs(AData);
  Prev := GBridge;
  GBridge := Args^.Bridge;
  try
    Args^.Bridge.RunOptimizeOnce(Args^.Text);
  finally
    GBridge := Prev;
    Dispose(Args);
  end;
end;

{ 并发守卫 seam（巨类瘦身：换绑/删除的 FBusy 锁样板收敛于此；
  与 RunRequest/MoveSessionById 内持锁临界区同语义——短锁只读/置位，
  不在锁内做 IO；零拷贝、无堆分配；异常路径锁必释放） }
function BridgeIsBusy(ABridge: TRuntimeBridge): Boolean;
begin
  ABridge.FLock.Acquire;
  try
    Result := ABridge.FBusy;
  finally
    ABridge.FLock.Release;
  end;
end;

function BridgeTryEnterBusy(ABridge: TRuntimeBridge): Boolean;
begin
  ABridge.FLock.Acquire;
  try
    if ABridge.FBusy then
      Exit(False);
    ABridge.FBusy := True;
    Result := True;
  finally
    ABridge.FLock.Release;
  end;
end;

function TuiBridgeWaitIdle(ABridge: TRuntimeBridge; ATimeoutNs: Int64): Boolean;
begin
  if ABridge = nil then Exit(False);
  if ATimeoutNs < 0 then ABridge.FPool.WaitAll
  else if not ABridge.FPool.WaitAllTimeout(ATimeoutNs) then Exit(False);
  Result := not BridgeIsBusy(ABridge);
end;

procedure BridgeLeaveBusy(ABridge: TRuntimeBridge);
begin
  ABridge.FLock.Acquire;
  try
    ABridge.FBusy := False;
  finally
    ABridge.FLock.Release;
  end;
end;

{ ── 上帝类瘦身 seam：重逻辑下沉同单元自由函数，桥方法仅编排 + 委托 ── }

function BridgeAcquireBoundSession(const AHome, ARoot, ASessionId: string): TSession;
var
  LForeign: TSession;
begin
  LForeign := nil;
  if (ASessionId <> '') and
    not SessionExists(AHome, EncodeWorkspaceKey(ARoot), ASessionId) then
  begin
    try
      LForeign := LoadSessionById(AHome, ASessionId);
    except
      on E: ECore do
        LForeign := nil;
      on E: Exception do
        LForeign := nil;
    end;
  end;
  if LForeign <> nil then
    Exit(LForeign);
  Result := OpenOrCreateSession(AHome, ARoot, ASessionId);
end;

procedure BridgeRefreshBoundWorkspace(ASession: TSession; ARuntime: TRuntime;
  AConfig: TObject; const ARoot, AProfileStr: string;
  out AWork: TWorkspaceView);
var
  LReqP, LReqM, LRecTxt, LReqTxt, LExecNote: string;
  LEffProv, LProvNote: string;
begin
  AWork := Default(TWorkspaceView);
  WorkspaceRefresh(AWork, ASession.Root, ASession.BoundWorktreeId);
  if ASession.Root <> '' then
    ARuntime.Assembly.SetLogicalRoot(ASession.Root)
  else
    ARuntime.Assembly.SetLogicalRoot(ARoot);
  AWork.ExecNote := '';
  if ARuntime.Assembly.DescribeExecRequest(AConfig, AProfileStr, LReqP, LReqM) then
  begin
    if not ARuntime.Assembly.CompareExecContext(ASession.SandboxProfile,
      ASession.SandboxMode, LReqP, LReqM, LRecTxt, LReqTxt, LExecNote) then
      AWork.ExecNote := LExecNote;
    ASession.RecordExecContext(LReqP, LReqM);
  end;
  ARuntime.Assembly.InstallConfiguredProvider;
  LEffProv := ARuntime.Assembly.ConfiguredProviderName;
  if not ARuntime.Assembly.CompareConfiguredProvider(ASession.ProviderName, LProvNote) then
  begin
    if AWork.ExecNote <> '' then
      AWork.ExecNote := AWork.ExecNote + '; ';
    AWork.ExecNote := AWork.ExecNote + LProvNote;
  end;
  ASession.RecordProvider(LEffProv);
end;

{ T-14：装配产物整组释放（构建失败/过期丢弃/同步换绑旧绑定）。
  先摘回调再释放：worker 侧回调不触已释放 runtime；全程不抛。 }
procedure BridgeDisposeBoundSet(var ASet: TBoundSet);
begin
  if ASet.Runtime <> nil then
  begin
    try
      ASet.Runtime.Assembly.SetAssistantStreamCallback(nil);
    except
      on E: Exception do
        ;
    end;
    try
      ASet.Runtime.Assembly.SetRetryNoteCallback(nil);
    except
      on E: Exception do
        ;
    end;
    ASet.Runtime.Free;
    ASet.Runtime := nil;
  end;
  if ASet.Session <> nil then
  begin
    ASet.Session.Free;
    ASet.Session := nil;
  end;
  ASet := Default(TBoundSet);
end;

{ T-14：完整构建一次装配产物（可跑在 worker）。任何一步失败整组释放后
  上抛，调用方决定失败相位；旧绑定不被触碰。 }
procedure BridgeBuildBoundSet(const AHome, ARoot: string; AConfig: TObject;
  const AProfileOverride, AInitialModel, AInitialEffort, ASessionId: string;
  out ASet: TBoundSet);
var
  LProfileStr: string;
  LModel, LEffort, LFamily, LModelChecked, LErr: string;
  LRecModel, LRecEffort, LResetNote: string;
  LModelFromMeta, LEffortFromMeta, LResetModel, LResetEffort: Boolean;
begin
  ASet := Default(TBoundSet);
  try
    ASet.Session := BridgeAcquireBoundSession(AHome, ARoot, ASessionId);
    ASet.Runtime := TRuntime.Create;
    ASet.Runtime.BindSession(ASet.Session, False);
    ASet.Runtime.Assembly.ConfigureAssembly(AConfig, AProfileOverride,
      LProfileStr);
    { T-23：有效选择（CLI > 会话 meta > 配置）先校验再落 meta（语义同
      同步 NewBound；CLI 坏值 fail-fast，meta 旧族值清回落）。 }
    LFamily := ASet.Runtime.Assembly.ConfiguredProviderName;
    LModelFromMeta := (AInitialModel = '') and (ASet.Session.ModelName <> '');
    LEffortFromMeta := (AInitialEffort = '') and (ASet.Session.Effort <> '');
    LModel := AInitialModel;
    if LModel = '' then
      LModel := ASet.Session.ModelName;
    if LModel = '' then
      LModel := ASet.Runtime.Assembly.EffectiveModelName;
    LEffort := AInitialEffort;
    if LEffort = '' then
      LEffort := ASet.Session.Effort;
    if LEffort = '' then
      LEffort := ASet.Runtime.Assembly.EffectiveEffort;
    LModelChecked := '';
    LResetModel := False;
    LResetEffort := False;
    LResetNote := '';
    if LModel <> '' then
      if not code888.provider.model.ValidateModelForProvider(LFamily,
        LModel, LModelChecked, LErr) then
      begin
        if not LModelFromMeta then
          raise EInvalidArgument.Create('model: ' + LErr);
        LResetModel := True;
        LResetNote := 'model reset (provider=' + LFamily + ')';
        LModel := '';
        LModelChecked := '';
      end;
    if not code888.provider.model.ValidateEffort(LEffort, LErr) then
    begin
      if not LEffortFromMeta then
        raise EInvalidArgument.Create('effort: ' + LErr);
      LResetEffort := True;
      if LResetNote <> '' then
        LResetNote := LResetNote + '; ';
      LResetNote := LResetNote + 'effort reset';
      LEffort := '';
    end;
    if (AInitialModel <> '') or (AInitialEffort <> '') or LResetModel or
      LResetEffort then
    begin
      if AInitialModel <> '' then
        LRecModel := LModelChecked
      else if LResetModel then
        LRecModel := ''
      else
        LRecModel := ASet.Session.ModelName;
      if AInitialEffort <> '' then
        LRecEffort := code888.provider.model.NormalizeEffort(LEffort)
      else if LResetEffort then
        LRecEffort := ''
      else
        LRecEffort := ASet.Session.Effort;
      ASet.Session.RecordModelSelection(LRecModel, LRecEffort);
    end;
    BridgeRefreshBoundWorkspace(ASet.Session, ASet.Runtime, AConfig, ARoot,
      LProfileStr, ASet.Work);
    { 旧族选择被清：与 provider 漂移 note 同一条状态条通路告知（不静默）。 }
    if LResetNote <> '' then
    begin
      if ASet.Work.ExecNote <> '' then
        ASet.Work.ExecNote := ASet.Work.ExecNote + '; ';
      ASet.Work.ExecNote := ASet.Work.ExecNote + LResetNote;
    end;
    ASet.Runtime.Assembly.SetAssistantStreamCallback(@BridgeDelta);
    ASet.Runtime.Assembly.SetTurnRestartCallback(@BridgeTurnRestart);
    ASet.Runtime.Assembly.SetRetryNoteCallback(@BridgeRetryNote);
    ASet.Runtime.Assembly.SetConfirmCallback(@BridgeConfirmProc);
    FoldCacheLoad(ASet.Fold, AHome, EncodeWorkspaceKey(ARoot),
      ASet.Session.Id);
    TreeFoldCacheLoad(ASet.TreeFold, AHome, EncodeWorkspaceKey(ARoot));
    ASet.NavJson := NavCacheLoad(AHome, EncodeWorkspaceKey(ARoot),
      ASet.Session.Id);
  except
    on E: Exception do
    begin
      BridgeDisposeBoundSet(ASet);
      raise;
    end;
  end;
end;

{ T-14：无绑定/首次装载的合成快照——只暴露相位与根，不带会话 id
  （装载完成的判据仍由真快照到达承担）。 }
function BridgeLoadSnapshot(const ARoot, AState: string): TSessionSnapshot;
begin
  Result := Default(TSessionSnapshot);
  Result.State := AState;
  Result.Root := ARoot;
end;

{ T-14：后台装载任务体。构建成功后发布；构建/发布异常统一落 failed 相位
  （不把异常抛回线程池）。 }
procedure BridgeLoadTaskProc(AData: Pointer);
var
  Args: PLoadArgs;
  LSet: TBoundSet;
begin
  Args := PLoadArgs(AData);
  try
    try
      BridgeBuildBoundSet(Args^.Bridge.FHome, Args^.Bridge.FRoot,
        Args^.Bridge.FConfig, Args^.Bridge.FProfileOverride,
        Args^.Bridge.FInitialModel, Args^.Bridge.FInitialEffort,
        Args^.SessionId, LSet);
      Args^.Bridge.PublishBound(LSet, Args^.Gen);
    except
      on E: Exception do
      begin
        LSet := Default(TBoundSet);
        Args^.Bridge.FailBound(Args^.Gen, E.Message);
      end;
    end;
  finally
    Dispose(Args);
  end;
end;

{ G14 第二刀：BridgeLastUserText 已下沉 cells.CellLastUserText；
  本单元无残留实现，ContinueRun 直调 cells 单源（只搬家不改签名）。 }

function BridgeMoveWithChangesOutcome(const AHome: string; AReg: TProjectRegistry;
  AGit: IGitManager; const ASrcKey, ASrcId, ADstRoot, ASrcDir: string): TSessionMoveOutcome;
begin
  Result := smoFailed;
  try
    Result := MoveSessionWithChanges(AHome, AReg, AGit, ASrcKey, ASrcId, ADstRoot, ASrcDir);
  except
    on E: ESessionOpFailed do
      Exit(smoFailed);
    on E: EGitError do
      Exit(smoFailed);
    on E: ECore do
      Exit(smoFailed);
    on E: Exception do
      Exit(smoFailed);
  end;
end;

{ t14a 只读仓储 free 缝（桥方法仅编排委托；per-call 本地 manager 无共享态无锁；
  经 workspace.git 门面 StatusDetailed/DiffWorkingTreeEx 只读面，
  不触 workspace 写路径与 runtime/provider；空参/异常全收敛，不抛；
  零拷贝证据=单次 SetLength + 逐 hunk Copy（O(hunks)，无逐 hunk 重配 O(n²)；
  Lines 引用拷贝 O(total)）） }
function BridgeDiscoverRepo(const AStartPath: string): string;
var
  Mgr: IGitManager;
begin
  Result := '';
  if AStartPath = '' then
    Exit;
  try
    Mgr := NewGitManager;
    if Mgr = nil then
      Exit;
    if not Mgr.Initialize then
      Exit;
    try
      Result := Mgr.DiscoverRepository(AStartPath);
    except
      on E: ECore do
        Result := '';
      on E: ENextPasError do
        Result := '';
      on E: EGitError do
        Result := '';
      on E: Exception do
        Result := '';
    end;
  except
    on E: ECore do
      Result := '';
    on E: ENextPasError do
      Result := '';
    on E: Exception do
      Result := '';
  end;
end;

function TuiEditorGitDiffHunks(const APath: string): TEditorGitHunkArray;
var
  LRoot, LRel: string;
  LRepo: IGitRepository;
  LDiff: code888.workspace.git.TGitDiff;
  I: Integer;
begin
  Result := nil;
  if APath = '' then
    Exit;
  try
    LRoot := GitDiscoverRepository(APath);
    if LRoot = '' then
      Exit;
    if System.Copy(APath, 1, System.Length(LRoot)) <> LRoot then
      Exit;
    LRel := System.Copy(APath, System.Length(LRoot) + 2, MaxInt);
    if LRel = '' then
      Exit;
    LRepo := OpenRepository(LRoot);
    try
      LDiff := LRepo.DiffWorkdir('HEAD', 0, [LRel]);
    finally
      LRepo.Close;
    end;
  except
    Exit;
  end;
  if System.Length(LDiff.Files) <> 1 then
    Exit;
  System.SetLength(Result, System.Length(LDiff.Files[0].Hunks));
  for I := 0 to System.High(LDiff.Files[0].Hunks) do
  begin
    Result[I].OldStart := LDiff.Files[0].Hunks[I].OldStart;
    Result[I].OldCount := LDiff.Files[0].Hunks[I].OldCount;
    Result[I].NewStart := LDiff.Files[0].Hunks[I].NewStart;
    Result[I].NewCount := LDiff.Files[0].Hunks[I].NewCount;
  end;
end;

function TuiEditorGitBlameLine(const APath: string; ALine: Integer;
  out AInfo: TGitBlameLineInfo): Boolean;
var
  LRoot, LRel: string;
  LRepo: IGitRepository;
begin
  AInfo := Default(TGitBlameLineInfo);
  Result := False;
  if (APath = '') or (ALine <= 0) then
    Exit;
  try
    LRoot := GitDiscoverRepository(APath);
    if LRoot = '' then
      Exit;
    if System.Copy(APath, 1, System.Length(LRoot)) <> LRoot then
      Exit;
    LRel := System.Copy(APath, System.Length(LRoot) + 2, MaxInt);
    if LRel = '' then
      Exit;
    LRepo := OpenRepository(LRoot);
    try
      Result := LRepo.BlameLine(LRel, ALine, AInfo);
    finally
      LRepo.Close;
    end;
  except
    AInfo := Default(TGitBlameLineInfo);
    Result := False;
  end;
end;

function BridgeQueryDiff(const AWorkRoot, ARef: string;
  out AHunks: TWorkspaceDiffHunkArray; out AError: string): Boolean;
var
  WRepo: IGitRepository;
  WD: code888.workspace.git.TGitDiff;
  LRef, LRepoPath: string;
  FI, HI, N, Total: Integer;
begin
  AHunks := nil;
  AError := '';
  Result := False;
  if AWorkRoot = '' then
  begin
    AError := PortEmptyRootText;
    Exit;
  end;
  LRef := ARef;
  if LRef = '' then
    LRef := 'HEAD';
  { T5：经 workspace.git 门面（发现 + Diff 只读面）；失败收敛为 AError，不抛 }
  try
    LRepoPath := GitDiscoverRepository(AWorkRoot);
  except
    on E: Exception do
    begin
      AError := PortDiscoverFailedText;
      Exit;
    end;
  end;
  if LRepoPath = '' then
  begin
    AError := PortNotGitText(AWorkRoot);
    Exit;
  end;
  try
    WRepo := OpenRepository(LRepoPath);
  except
    on E: Exception do
    begin
      AError := PortOpenFailedText(LRepoPath);
      Exit;
    end;
  end;
  if (WRepo = nil) or (not WRepo.IsOpen) then
  begin
    AError := PortOpenFailedText(LRepoPath);
    Exit;
  end;
  try
    WD := WRepo.Diff(LRef);
  except
    on E: Exception do
    begin
      AError := PortDiffFailedText(E.Message);
      Exit;
    end;
  end;
  Total := 0;
  for FI := 0 to Length(WD.Files) - 1 do
    for HI := 0 to Length(WD.Files[FI].Hunks) - 1 do
      if Length(WD.Files[FI].Hunks[HI].Lines) > 0 then
        Inc(Total);
  SetLength(AHunks, Total);
  N := 0;
  for FI := 0 to Length(WD.Files) - 1 do
    for HI := 0 to Length(WD.Files[FI].Hunks) - 1 do
    begin
      if Length(WD.Files[FI].Hunks[HI].Lines) = 0 then
        Continue;
      AHunks[N].FileOld := WD.Files[FI].OldPath;
      AHunks[N].FileNew := WD.Files[FI].NewPath;
      AHunks[N].OldStart := WD.Files[FI].Hunks[HI].OldStart;
      AHunks[N].OldCount := WD.Files[FI].Hunks[HI].OldCount;
      AHunks[N].NewStart := WD.Files[FI].Hunks[HI].NewStart;
      AHunks[N].NewCount := WD.Files[FI].Hunks[HI].NewCount;
      AHunks[N].Header := WD.Files[FI].Hunks[HI].Header;
      AHunks[N].Lines := Copy(WD.Files[FI].Hunks[HI].Lines, 0,
        Length(WD.Files[FI].Hunks[HI].Lines));
      Inc(N);
    end;
  AError := '';
  Result := True;
end;

{ P1 热路径/生命周期显式常量（单源；门测直驱语义）：
  kConfirmHardTimeoutMs=confirm 120s 硬超时 fail-closed（BridgeAwaitConfirm 显式记因）；
  kConfirmSliceInitMs/kConfirmSliceMaxMs=等待切片指数退避（10ms 起至 100ms 帽）；
  kDestroyJoinTimeoutNs=Destroy 10s join 上限（超时记因后继续阻塞等收束，不抛不弃 turn 落盘） }
const
  kConfirmHardTimeoutMs = 120000;
  kConfirmSliceInitMs = 10;
  kConfirmSliceMaxMs = 100;
  kDestroyJoinTimeoutNs = 10000000000;

function BridgeAwaitConfirm(ABridge: TRuntimeBridge; out AApproved: Boolean;
  out AFeedback: string; out AAlways: Boolean): Boolean;
var
  LSliceMs, LElapsedMs: Int64;
begin
  AApproved := False;
  AFeedback := '';
  AAlways := False;
  Result := False;
  LSliceMs := kConfirmSliceInitMs;
  LElapsedMs := 0;
  while True do
  begin
    ABridge.FConfirmEvent.WaitTimeout(LSliceMs * 1000000);
    ABridge.FLock.Acquire;
    try
      if ABridge.FConfirm.Answered then
      begin
        ConfirmTakeAnswerAlways(ABridge.FConfirm, AApproved, AFeedback,
          AAlways);
        Result := True;
        Exit;
      end;
      if ABridge.FQuit then
      begin
        ConfirmResolve(ABridge.FConfirm, False, '');
        Exit(False);
      end;
    finally
      ABridge.FLock.Release;
    end;
    Inc(LElapsedMs, LSliceMs);
    if LElapsedMs >= kConfirmHardTimeoutMs then
    begin
      ABridge.ResolvePendingConfirm(False, '');
      ABridge.FLock.Acquire;
      try
        BridgeNoteError(ABridge, tbeConfirmTimeout, 'confirm_timeout_120s');
      finally
        ABridge.FLock.Release;
      end;
      Exit(False);
    end;
    if LSliceMs < kConfirmSliceMaxMs then
    begin
      LSliceMs := LSliceMs * 2;
      if LSliceMs > kConfirmSliceMaxMs then
        LSliceMs := kConfirmSliceMaxMs;
    end;
  end;
end;

constructor TRuntimeBridge.Create(const AHome, ARoot: string;
  const ACfg: TObject; const AProfileOverride: string;
  const AModel: string; const AEffort: string; ADefineLoad: Boolean;
  const AInitialSessionId: string);
begin
  inherited Create;
  FHome := AHome;
  FRoot := ARoot;
  FConfig := ACfg;
  FProfileOverride := AProfileOverride;
  FInitialModel := AModel;
  FInitialEffort := AEffort;
  { T-31：workflow 开关/上限构造时冻结（配置在 TUI 生命周期内不变）。 }
  FWorkflowEnabled := False;
  FWorkflowMaxSteps := 0;
  FWorkflowCancel := False;
  FWorkflowResultNote := '';
  if ACfg <> nil then
  begin
    FWorkflowEnabled := TConfig(ACfg).GetBool(kConfigKeyWorkflowEnabled, False);
    FWorkflowMaxSteps := TConfig(ACfg).GetInt(kConfigKeyWorkflowMaxSteps, 0);
  end;
  FPhase := tlpIdle;
  FLock := Mutex;
  FPool := ThreadPool(1);
  FConfirmEvent := Event(True);   { B3a：manual-reset（首装前备好） }
  if ADefineLoad then
  begin
    { T-14：首帧不等装配——只投递后台装载并发布 loading 合成快照。 }
    if not BeginAsyncBound(AInitialSessionId) then
    begin
      FPhase := tlpFailed;
      FPhaseNote := 'load not started';
    end;
  end
  else
  try
    NewBound('');
  except
    { 构造失败不留半初始化对象（NewBound 已回收新产物，旧绑定零触碰）。 }
    Free;
    raise;
  end;
end;

destructor TRuntimeBridge.Destroy;
var
  LJoined: Boolean;
begin
  { E3-T7-α：先停观察器（无自有线程，Close 只释放 L0 句柄；异常吞掉，
    收尾路径不得被观察子系统打断）。 }
  if FWatcher <> nil then
  begin
    try
      FWatcher.Close;
    except
      on E: Exception do
        ;
    end;
    FWatcher := nil;
    FWatchPaths := nil;
  end;
  { T-14：再封发布闸——在飞装载任务据此丢弃产物（不向正在销毁的桥换装），
    随后 pool join 保证 worker 不再触任何字段。 }
  if FLock <> nil then
  begin
    FLock.Acquire;
    try
      FDestroying := True;
    finally
      FLock.Release;
    end;
  end;
  ResolvePendingConfirm(False, '');   { B3a：先放行阻塞的 confirm，池任务可收尾 }
  if FRuntime <> nil then
  begin
    FRuntime.RequestCancel;   { 打断在飞 turn，随后等任务收尾 }
    LJoined := False;
    try
      if FPool <> nil then
        LJoined := FPool.WaitAllTimeout(kDestroyJoinTimeoutNs);
    except
      on E: Exception do
        LJoined := False;
    end;
    if not LJoined then
    begin
      { P1 超时记因后继续阻塞等收束再释放：turn worker 仅协作式
        RequestCancel，未证已停前不得 Free FRuntime/FSession（否则
        UAF）亦不得提前清回调；此处 WaitAll 不抛，记因保留可观测 }
      if FLock <> nil then
      begin
        FLock.Acquire;
        try
          FDestroyNote :=
            BridgeDestroyJoinTimeoutText;
          BridgeNoteError(Self, tbeDestroyJoinTimeout, FDestroyNote);
        finally
          FLock.Release;
        end;
      end
      else
      begin
        FDestroyNote :=
          BridgeDestroyJoinTimeoutText;
      end;
      try
        if FPool <> nil then
          FPool.WaitAll;
      except
        on E: Exception do
          ;
      end;
    end;
  end
  else
  begin
    { 首装失败/未绑定：池任务仍须排空（装载任务可能在飞）。 }
    try
      if FPool <> nil then
        FPool.WaitAll;
    except
      on E: Exception do
        ;
    end;
  end;
  ReapRetired;
  if FRuntime <> nil then
  begin
    try
      FRuntime.Assembly.SetAssistantStreamCallback(nil);
    except
      on E: Exception do
        ;
    end;
    try
      FRuntime.Assembly.SetRetryNoteCallback(nil);
    except
      on E: Exception do
        ;
    end;
    FRuntime.Free;
    FRuntime := nil;
  end;
  try
    FSession.Free;
  except
    on E: Exception do
      ;
  end;
  FSession := nil;
  try
    FRegistry.Free;
  except
    on E: Exception do
      ;
  end;
  FRegistry := nil;
  inherited Destroy;
end;

{ ── bridge装配 seam（工作区/折叠经 cells，装配对比经 runtime 门面；不碰会话磁盘操作） ── }

{ 装配会话（新建或恢复） + runtime + 流观察者 + 初始镜像
  分层收敛：config/provider/执行上下文经 runtime 命令面注入，工作区/折叠
  只读派生经 cells，tui 不直连 L2 实现，仅经 session + runtime 完成装配；
  工作树派生交 cells.WorkspaceRefresh，provider 装配/对比交 runtime 门面，
  镜像刷新交 SetMirror（职责分离）；失败路径保留可用性，资源异常完整 }
procedure TRuntimeBridge.NewBound(const ASessionId: string);
var
  LSet: TBoundSet;
  LSnap: TSessionSnapshot;
  LOldSession: TSession;
  LOldRuntime: TRuntime;
begin
  ResolvePendingConfirm(False, '');   { B3a：换绑无在飞 turn，残留待决一律拒绝 }
  { T-14：构建与发布分离——构建失败时旧绑定零触碰（失败回落语义不变），
    成功才换字段；同一 seam 供异步装载复用（BridgeBuildBoundSet）。 }
  BridgeBuildBoundSet(FHome, FRoot, FConfig, FProfileOverride, FInitialModel,
    FInitialEffort, ASessionId, LSet);
  try
    LSnap := LSet.Runtime.GetState;
  except
    on E: Exception do
    begin
      BridgeDisposeBoundSet(LSet);
      raise;
    end;
  end;
  LOldSession := nil;
  LOldRuntime := nil;
  FLock.Acquire;
  try
    Inc(FLoadGen);                    { 作废任何在飞异步装载（防旧代回写） }
    LOldSession := FSession;
    LOldRuntime := FRuntime;
    FSession := LSet.Session;
    FRuntime := LSet.Runtime;
    FWork := LSet.Work;
    FFold := LSet.Fold;
    FTreeFold := LSet.TreeFold;
    FNavJson := LSet.NavJson;
    { P2-167：换绑即换基线——新绑定装载期的坏文件/超帽告警算作「新告警」
      （否则差分被旧会话的高基线吃掉，用户永远看不到）。 }
    FFoldWarnSeen := Default(TFoldWarn);
    FoldWarnObserve;
    LSet.Session := nil;
    LSet.Runtime := nil;
    SnapshotStore(FMirror, LSnap);
    FPhase := tlpIdle;
    FPhaseNote := '';
    FBound := True;
  finally
    FLock.Release;
  end;
  { 同步路径与调用方同线程：旧绑定可立即释放（异步路径改由 FRetired
    延迟到 UI 线程回收，见 PublishBound）。 }
  if LOldRuntime <> nil then
  begin
    try
      LOldRuntime.Assembly.SetAssistantStreamCallback(nil);
      LOldRuntime.Assembly.SetRetryNoteCallback(nil);
    except
      on E: Exception do
        ;
    end;
    LOldRuntime.Free;
  end;
  if LOldSession <> nil then
    LOldSession.Free;
  ReapRetired;
end;

{ T-14：异步装载发布（worker 线程）。快照先在私有 runtime 上取好，锁内只做
  字段换出；旧绑定进回收槽等 UI 线程释放。世代不符/销毁中即整组丢弃。 }
procedure TRuntimeBridge.PublishBound(var ASet: TBoundSet; AGen: Int64);
var
  LSnap: TSessionSnapshot;
  LDiscard: Boolean;
begin
  LSnap := Default(TSessionSnapshot);
  LDiscard := False;
  try
    LSnap := ASet.Runtime.GetState;
  except
    on E: Exception do
    begin
      BridgeDisposeBoundSet(ASet);
      FailBound(AGen, E.Message);
      Exit;
    end;
  end;
  FLock.Acquire;
  try
    if FDestroying or (AGen <> FLoadGen) then
      LDiscard := True
    else
    begin
      if FRuntime <> nil then
      begin
        System.SetLength(FRetired, System.Length(FRetired) + 1);
        FRetired[System.High(FRetired)] := FRuntime;
      end;
      if (FSession <> nil) and (FSession <> ASet.Session) then
      begin
        System.SetLength(FRetired, System.Length(FRetired) + 1);
        FRetired[System.High(FRetired)] := FSession;
      end;
      FSession := ASet.Session;
      FRuntime := ASet.Runtime;
      FWork := ASet.Work;
      FFold := ASet.Fold;
      FTreeFold := ASet.TreeFold;
      FNavJson := ASet.NavJson;
      { P2-167：同 NewBound——换绑后基线归零，装载期告警入队一次。 }
      FFoldWarnSeen := Default(TFoldWarn);
      FoldWarnObserve;
      ASet.Session := nil;
      ASet.Runtime := nil;
      SnapshotStore(FMirror, LSnap);
      FPhase := tlpReady;
      FPhaseNote := '';
      FBusy := False;
      FBound := True;
      BridgeNoteError(Self, tbeNone, '');
    end;
  finally
    FLock.Release;
  end;
  if LDiscard then
    BridgeDisposeBoundSet(ASet);
end;

{ T-14：异步装载失败（worker 线程）。世代不符/销毁中静默丢弃；绑定过则
  触碰镜像让 UI 下一拍重建状态（工作区相位读面回 unavailable + 注记），
  未绑定过则发布 failed 合成快照（首帧仍有可读状态）。 }
procedure TRuntimeBridge.FailBound(AGen: Int64; const AMsg: string);
var
  LNote: string;
  LApply, LBound: Boolean;
begin
  LApply := False;
  LBound := False;
  LNote := AMsg;
  if LNote = '' then
    LNote := 'session load failed';
  FLock.Acquire;
  try
    if (not FDestroying) and (AGen = FLoadGen) then
    begin
      FPhase := tlpFailed;
      FPhaseNote := LNote;
      FBusy := False;
      LBound := FBound;
      if LBound then
        SnapshotTouch(FMirror)
      else
        SnapshotStore(FMirror, BridgeLoadSnapshot(FRoot, 'failed'));
      BridgeNoteError(Self, tbeLoadFailed, LNote);
      LApply := True;
    end;
  finally
    FLock.Release;
  end;
  if not LApply then
    ;
end;

{ T-14：异步换绑发起（UI 线程）。只置相位、发布合成/触碰快照、投递任务；
  会话/runtime 构建全部留给 worker。忙或加载中拒绝（不排队）。 }
function TRuntimeBridge.BeginAsyncBound(const ASessionId: string): Boolean;
var
  LArgs: PLoadArgs;
  LGen: Int64;
  LNote: string;
begin
  Result := False;
  if FLock = nil then
    Exit;
  ResolvePendingConfirm(False, '');
  FLock.Acquire;
  try
    if FDestroying or FBusy then
      Exit;
    if FOpt.Busy then
      Exit;                     { 优化在飞：换绑会释放其 runtime（等回包再切） }
    FBusy := True;
    Inc(FLoadGen);
    LGen := FLoadGen;
    FPhase := tlpLoading;
    if ASessionId <> '' then
      LNote := 'loading session ' + ASessionId + '…'
    else
      LNote := 'loading workspace…';
    FPhaseNote := LNote;
    if FBound then
      SnapshotTouch(FMirror)
    else
      SnapshotStore(FMirror, BridgeLoadSnapshot(FRoot,
        kCellWorkspaceLoadingState));
    Result := True;
  finally
    FLock.Release;
  end;
  if not Result then
    Exit;
  New(LArgs);
  LArgs^.Bridge := Self;
  LArgs^.SessionId := ASessionId;
  LArgs^.Gen := LGen;
  try
    FPool.SubmitDirect(LArgs, @BridgeLoadTaskProc);
  except
    on E: Exception do
    begin
      Dispose(LArgs);
      FailBound(LGen, 'load task submit failed: ' + E.Message);
      Result := False;
    end;
  end;
end;

{ T-14：UI 线程回收异步换绑留下的旧绑定（worker 不释放正在被 UI 读的
  对象；每拍 TakeLoadCompletion 与析构各回收一次）。 }
procedure TRuntimeBridge.ReapRetired;
var
  LList: array of TObject;
  LI: Integer;
begin
  if FLock = nil then
    Exit;
  FLock.Acquire;
  try
    LList := FRetired;
    FRetired := nil;
  finally
    FLock.Release;
  end;
  for LI := 0 to System.Length(LList) - 1 do
  begin
    if LList[LI] = nil then
      Continue;
    if LList[LI] is TRuntime then
      try
        TRuntime(LList[LI]).Assembly.SetAssistantStreamCallback(nil);
        TRuntime(LList[LI]).Assembly.SetRetryNoteCallback(nil);
      except
        on E: Exception do
          ;
      end;
    try
      LList[LI].Free;
    except
      on E: Exception do
        ;
    end;
  end;
end;

{ M7×D19 刀 3+4：工作树恢复状态 + T-14 装载相位——UI 状态条展示面。
  相位读写在桥锁内（worker 装载会改），空闲/失败回落已发布的工作区视图。 }
function TRuntimeBridge.WorkspaceInfo: TTuiWorkspaceInfo;
var
  LPhase: TTuiLoadPhase;
  LNote: string;
begin
  Result := Default(TTuiWorkspaceInfo);
  FLock.Acquire;
  try
    LPhase := FPhase;
    LNote := FPhaseNote;
    if LPhase = tlpLoading then
    begin
      Result.State := kCellWorkspaceLoadingState;
      Result.Note := LNote;
      Exit;
    end;
    if LPhase = tlpFailed then
    begin
      Result.State := kCellWorkspaceUnavailableState;
      Result.Note := LNote;
      Exit;
    end;
    Result := WorkspaceViewToInfo(FWork);
  finally
    FLock.Release;
  end;
end;

{ t14a 只读仓储面（无锁无共享态；重逻辑在 Bridge* free 缝，桥方法仅委托；
  窄口注入可测：会话经 IWorkspaceRead 消费本桥；无 workspace 写路径） }
function TRuntimeBridge.RepoDiscover(const AStartPath: string): string;
begin
  Result := BridgeDiscoverRepo(AStartPath);
end;

function TRuntimeBridge.DiffQuery(const AWorkRoot, ARef: string;
  out AHunks: TWorkspaceDiffHunkArray; out AError: string): Boolean;
begin
  Result := BridgeQueryDiff(AWorkRoot, ARef, AHunks, AError);
end;

{ P1 镜像刷新：全量快照只走 turn 边界/装配/状态兜底（NewBound/FinishTurn/
  RequestStatus/RetryNote）；GetState 锁外取（只持 session 锁，不嵌桥锁），
  锁内仅引用换出 + 原子发布（短临界防撕裂；零拷贝 COW 引用） }
procedure TRuntimeBridge.SetMirror;
var
  LSnap: TSessionSnapshot;
  LRun: TRuntime;
  LI: Integer;
begin
  if FLock = nil then
    Exit;
  { T-14：装载中不写镜像（装载完成由发布路径写）；取快照在锁外，回写前
    复核 runtime 未被换出，防旧绑定的迟到快照覆盖新绑定。 }
  FLock.Acquire;
  try
    if (FRuntime = nil) or (FPhase = tlpLoading) then
      Exit;
    LRun := FRuntime;
  finally
    FLock.Release;
  end;
  LSnap := LRun.GetState;
  FLock.Acquire;
  try
    { R-B61：终态快照带上本轮失败原因。FError 只在 bridge 上（`[tbeHttp]
      HTTP 500 …` 形），UI 侧此前零消费——真人只看到 `[Failed]` 三个字母，
      不知道是网络、鉴权还是模型名错，也不知道该重试还是改配置。
      清点与 SetMirror 同临界：RunRequest 起新 turn 时清 FError，这里读到的
      必然是「当轮」的错，不会把上一轮旧错标到新状态下（陈旧错误比没有更糟）。 }
    if FError <> '' then
    begin
      LSnap.ErrorText := FError;
      { R-B62：失败归属到**最后一条 user 消息**。user 消息在 DoPrepare 阶段
        就已落轨（turn.pas DoPrepare），失败发生在其后的 infer 阶段，故此处
        扫到的末条 user 就是刚失败那一轮的开头。只做展示归属、不写 message
        轨——mrSystem 会被转发给 provider，塞进会话会污染下一轮上下文。 }
      LSnap.ErrorAtMsgId := '';
      for LI := High(LSnap.Messages) downto 0 do
        if LSnap.Messages[LI].Role = mrUser then
        begin
          LSnap.ErrorAtMsgId := LSnap.Messages[LI].Id;
          Break;
        end;
    end;
    if (FRuntime = LRun) and (FPhase <> tlpLoading) then
      SnapshotStore(FMirror, LSnap);
  finally
    FLock.Release;
  end;
end;

{ P1/K65/K66 增量 delta：热路径每 delta 只做流分段追加（存引用零拷贝，
  容量倍增均摊O(1)）+ Snap.State 轻量跟进（GetState.State 快照串，
  与旧 AgentStateToStr 同值；经 Assembly/Queue 收敛后旧 AgentState 别名不再使用）+
  SnapshotTouch bump（无 Messages 全量拷贝、无锁内 GetState）。
  终态/预算/消息折叠仍经 FinishTurn 全量 SetMirror 边界对齐 }
procedure TRuntimeBridge.AppendStreamDelta(const ADelta: TStreamDelta);
var
  LState: string;
begin
  LState := '';
  if FRuntime <> nil then
  begin
    try
      LState := FRuntime.GetState.State;
    except
      on E: Exception do
        LState := '';
    end;
  end;
  if FLock = nil then
    Exit;
  FLock.Acquire;
  try
    StreamTailAppend(FStream, ADelta);
    if LState <> '' then
      FMirror.Snap.State := LState;
    SnapshotTouch(FMirror);
  finally
    FLock.Release;
  end;
end;

function TRuntimeBridge.PollStreamTail(out AThink,
  AText: string): TStreamPhase;
begin
  FLock.Acquire;
  try
    StreamTailRead(FStream, AThink, AText, Result);
  finally
    FLock.Release;
  end;
end;

procedure TRuntimeBridge.ClearStreamText;
begin
  if FLock = nil then
    Exit;
  FLock.Acquire;
  try
    if StreamTailClearDirty(FStream) then
      SnapshotTouch(FMirror);
  finally
    FLock.Release;
  end;
end;

procedure TRuntimeBridge.MarkStreamPendingWipe;
begin
  { K71：只置标志不清屏——旧草稿冻结在屏（观感连续），新流首帧原子换装 }
  if FLock = nil then
    Exit;
  FLock.Acquire;
  try
    if StreamTailMarkWipe(FStream) then
      SnapshotTouch(FMirror);
  finally
    FLock.Release;
  end;
end;

procedure TRuntimeBridge.RunTurnAsync(const AText: string);
var
  Refs: TTuiImageRefs;
  Msg: TMessage;
  LText, LUri, LDetail: string;
  I, LKept: Integer;
begin
  try
    { 刀 57：占位符 → 读文件 → data URI 图文消息（锚 grok
      build_content_blocks——附件成功才带 image block、失败剥占位符；
      wire 文本保留成功占位符 = LLM 可读引用标记） }
    Refs := TuiExtractImagePlaceholders(AText);
    if Length(Refs) > 0 then
    begin
      LText := AText;
      Msg := Default(TMessage);
      Msg.Role := mrUser;
      SetLength(Msg.Parts, 1);
      LKept := 0;
      for I := 0 to Length(Refs) - 1 do
        if TuiLoadImageRefUri(Refs[I].Path, LUri) then
        begin
          Inc(LKept);
          SetLength(Msg.Parts, LKept + 1);
          Msg.Parts[LKept] := MakeImagePart(LUri);
        end
        else
          LText := TuiStripPlaceholder(LText, Refs[I].Placeholder);
      Msg.Parts[0] := MakeTextPart(LText);
      { 全部附件失败且文本空 → 无有效内容不发起 }
      if (LKept = 0) and (Trim(LText) = '') then
      begin
        FinishTurn;
        Exit;
      end;
      FRuntime.RunTurnMessage(Msg);
    end
    else
      FRuntime.RunTurnText(AText);
  except
    on E: Exception do
    begin
      FLock.Acquire;
      try
        BridgeNoteError(Self, BridgeClassifyTurnErr(E, LDetail), LDetail);
      finally
        FLock.Release;
      end;
    end;
  end;
  try
    FinishTurn;
  except
    on E: ECore do
    begin
      FLock.Acquire;
      try
        BridgeNoteError(Self, tbeFinishCore, nextpas.core.base.ECore(E).Message);
      finally
        FLock.Release;
      end;
    end;
    on E: ENextPasError do
    begin
      FLock.Acquire;
      try
        BridgeNoteError(Self, tbeFinishCore, nextpas.core.exception.ENextPasError(E).Message);
      finally
        FLock.Release;
      end;
    end;
  end;
end;

procedure TRuntimeBridge.FinishTurn;
begin
  ClearStreamText;   { K65：流式尾清空与终态快照同点——同 tick 内定稿消息取代尾块 }
  SetMirror;   { 终态快照（Idle / Failed）供 UI 状态条 }
  FLock.Acquire;
  try
    FBusy := False;
  finally
    FLock.Release;
  end;
end;

procedure TRuntimeBridge.RunRequest(const AText: string);
var
  W: PTurnArgs;
begin
  if AText = '' then
    Exit;
  FLock.Acquire;
  try
    if FBusy then
      Exit;                     { turn/装载进行中：忽略重入 }
    if (FSession = nil) or (FRuntime = nil) then
      Exit;                     { 首装失败未绑定：无会话可跑（fail-closed） }
    FBusy := True;
    FWorkflowCancel := False;
    BridgeNoteError(Self, tbeNone, '');   { 新 turn 清诊断面（日志保留） }
    { K65：新 turn 从空通道开始（防上轮残留）；已持锁，内联 helper }
    { 锁内联清双通道（不可调 ClearStreamText——重入锁 EDEADLK，K65 教训） }
    if StreamTailClearDirty(FStream) then
      SnapshotTouch(FMirror);
  finally
    FLock.Release;              { 锁内不做事，先放开再发起 }
  end;
  { 会话已在 Create 装配；turn 直接跑 }
  New(W);
  W^.Bridge := Self;
  W^.Text := AText;
  FPool.SubmitDirect(W, @TurnTaskProc);
end;

procedure TRuntimeBridge.CancelRun;
var
  LRun: TRuntime;
  LLoading: Boolean;
begin
  ResolvePendingConfirm(False, '');   { B3a：先放行阻塞的 confirm（按拒绝收尾） }
  { T-14：装载中无在飞 turn；旧 runtime 由 worker 换出后延迟到 UI 线程
    回收（FRetired），此处读到的对象在本函数返回前不会被释放。 }
  FLock.Acquire;
  try
    LLoading := FPhase = tlpLoading;
    LRun := FRuntime;
    { T-31：Esc/取消同时置 workflow 取消位；runner 在步边界消费，末 phase
      内取消也不落 run_finished。普通 turn 不受影响（下一次 RunRequest/
      StartWorkflowRun 都会清零）。 }
    FWorkflowCancel := True;
  finally
    FLock.Release;
  end;
  if LLoading then
    Exit;
  if LRun <> nil then
    LRun.RequestCancel;
end;

procedure TRuntimeBridge.ResumeSession(const AId: string);
begin
  if AId = '' then
    Exit;
  { 换绑期间视作忙，防 RunRequest 抢占旧 FRuntime（与 NewSession 同 seam） }
  if not BridgeTryEnterBusy(Self) then
    Exit;
  try
    NewBound(AId);
  finally
    BridgeLeaveBusy(Self);
  end;
end;

{ S36：/new——新建会话（空 id = 全新会话；语义同 ResumeSession：
  turn 中不换；换绑后镜像刷新 → UI 空会话 + 新 id） }
procedure TRuntimeBridge.NewSession;
begin
  if not BridgeTryEnterBusy(Self) then
    Exit;
  try
    NewBound('');
  finally
    BridgeLeaveBusy(Self);
  end;
end;

{ S37：/continue——重发最后一条用户文本（新 turn）；无消息静默 }
procedure TRuntimeBridge.ContinueRun;
var
  LText: string;
  LSess: TSession;
begin
  FLock.Acquire;
  try
    LSess := FSession;
  finally
    FLock.Release;
  end;
  if LSess = nil then
    Exit;
  LText := CellLastUserText(LSess);
  if LText <> '' then
    RunRequest(LText);
end;

{ T-32：/rewind 只读计数——绑定会话 user 消息数；无会话 = 0。 }
function TRuntimeBridge.RewindUserTurns: Integer;
var
  LSess: TSession;
  I: Integer;
begin
  Result := 0;
  FLock.Acquire;
  try
    LSess := FSession;
  finally
    FLock.Release;
  end;
  if LSess = nil then
    Exit;
  for I := 0 to LSess.MessageCount - 1 do
    if LSess.GetMessage(I).Role = mrUser then
      Inc(Result);
end;

{ T-32：/rewind <n>——保留前 ATurn 个 user turn（内部换算「丢末尾 N」）。
  守卫：忙（在飞 turn）/无会话/越界/无可回滚 → False + ANote；回滚走
  TCheckpointManager.RollbackTurns（先落 pre-rollback 点 + drop_messages
  事件 + 内存截断），生产桥无 checkpoint host → FS/git 不恢复（轨迹回滚）。
  完成后 SetMirror 刷新 UI 快照，树/滚动引用由渲染侧钳制。 }
function TRuntimeBridge.RewindToTurn(ATurn: Integer; out ANote: string): Boolean;
var
  LSess: TSession;
  LMgr: TCheckpointManager;
  LCpId, LErr: string;
  LTotal, I, LDrop: Integer;
begin
  Result := False;
  ANote := '';
  if ATurn < 0 then
  begin
    ANote := 'rewind: turn must be >= 0';
    Exit;
  end;
  if not BridgeTryEnterBusy(Self) then
  begin
    ANote := 'rewind: busy (wait for the running turn)';
    Exit;
  end;
  try
    FLock.Acquire;
    try
      LSess := FSession;
    finally
      FLock.Release;
    end;
    if LSess = nil then
    begin
      ANote := 'rewind: no session';
      Exit;
    end;
    LTotal := 0;
    for I := 0 to LSess.MessageCount - 1 do
      if LSess.GetMessage(I).Role = mrUser then
        Inc(LTotal);
    if ATurn > LTotal then
    begin
      ANote := 'rewind: turn ' + IntToStr(ATurn) + ' exceeds user turns (' +
        IntToStr(LTotal) + ')';
      Exit;
    end;
    if ATurn = LTotal then
    begin
      ANote := 'rewind: nothing to drop at turn ' + IntToStr(ATurn);
      Exit;
    end;
    LDrop := LTotal - ATurn;
    LMgr := TCheckpointManager.Create(LSess.PersistDir, LSess.Id, nil);
    try
      if not LMgr.RollbackTurns(LSess, LDrop, LCpId, LErr) then
      begin
        ANote := 'rewind: ' + LErr;
        Exit;
      end;
    finally
      LMgr.Free;
    end;
    ANote := 'rewound to turn ' + IntToStr(ATurn) + ': dropped=' +
      IntToStr(LDrop) + ' kept=' + IntToStr(LSess.MessageCount) +
      ' checkpoint=' + LCpId;
    Result := True;
  finally
    BridgeLeaveBusy(Self);
  end;
  SetMirror;
end;

{ S33b：/optimize——提交流程：锁内检查空闲 → 池任务 → 线程内单回合
  completion → SetOptimizeDone 回注（版本队列）。不占 FBusy（turn 锁），
  与 turn 并行（fake 立即返回；真实 provider 各走各的连接）。 }
procedure TRuntimeBridge.OptimizePrompt(const AText: string);
var
  P: POptArgs;
begin
  if AText = '' then
    Exit;
  FLock.Acquire;
  try
    if not OptBegin(FOpt) then
      Exit;                     { 上次优化未回：忽略重入 }
    if (FRuntime = nil) or (FPhase = tlpLoading) then
    begin
      { 无 runtime / 换绑在飞：不留忙位（否则后续优化被永久拒）。 }
      FOpt.Busy := False;
      Exit;
    end;
  finally
    FLock.Release;
  end;
  New(P);
  P^.Bridge := Self;
  P^.Text := AText;
  FPool.SubmitDirect(P, @OptimizeTaskProc);
end;

procedure TRuntimeBridge.RunOptimizeOnce(const AText: string);
var
  LOk: Boolean;
  LTrace, LDetail: string;
  LCode: TTuiBridgeErr;
begin
  { t14b 优化失败可诊断：分类码 + 诊断串落内存日志（UI 经 LastErrorCode/
    ErrorLog* 读），不再吞异常；桥不抛（fail-soft 收口仍在桥内）。 }
  LOk := False;
  LTrace := '';
  LDetail := '';
  LCode := tbeNone;
  if FRuntime = nil then
  begin
    SetOptimizeDone('', False);
    FLock.Acquire;
    try
      BridgeNoteError(Self, tbeOptimizeNoRuntime, 'no runtime bound');
    finally
      FLock.Release;
    end;
    Exit;
  end;
  try
    LOk := FRuntime.Assembly.OptimizePromptOnce(AText, LTrace);
    if not LOk then
    begin
      LTrace := '';
      LCode := tbeOptimizeFailed;
      LDetail := 'provider completion empty';
    end;
  except
    on E: ECore do
    begin
      LTrace := '';
      LOk := False;
      LCode := tbeOptimizeException;
      LDetail := nextpas.core.base.ECore(E).Message;
    end;
    on E: Exception do
    begin
      LTrace := '';
      LOk := False;
      LCode := tbeOptimizeException;
      LDetail := E.ClassName + ': ' + nextpas.core.exception.Exception(E).Message;
    end;
  end;
  if LCode <> tbeNone then
  begin
    FLock.Acquire;
    try
      BridgeNoteError(Self, LCode, LDetail);
    finally
      FLock.Release;
    end;
  end;
  SetOptimizeDone(LTrace, LOk);
end;

procedure TRuntimeBridge.SetOptimizeDone(const AOut: string; AOk: Boolean);
begin
  FLock.Acquire;
  try
    OptDone(FOpt, AOut, AOk);
  finally
    FLock.Release;
  end;
end;

function TRuntimeBridge.PollOptimizeResult(out AText: string;
  out AOk: Boolean): Boolean;
begin
  Result := False;
  FLock.Acquire;
  try
    Result := OptPoll(FOpt, AText, AOk);
  finally
    FLock.Release;
  end;
end;

{ t14b 错误面读口（UI 诊断；锁内短拷贝，无 IO 不抛）。 }
function TRuntimeBridge.LastErrorCode: TTuiBridgeErr;
begin
  FLock.Acquire;
  try
    Result := FErrCode;
  finally
    FLock.Release;
  end;
end;

function TRuntimeBridge.ErrorLogCount: Integer;
begin
  FLock.Acquire;
  try
    Result := FErrCount;
  finally
    FLock.Release;
  end;
end;

function TRuntimeBridge.ErrorLogAt(AIdx: Integer): string;
begin
  Result := '';
  FLock.Acquire;
  try
    if (AIdx >= 0) and (AIdx < FErrCount) and
      (AIdx < Length(FErrLog)) then
      Result := FErrLog[AIdx];
  finally
    FLock.Release;
  end;
end;
{ P1 Destroy 降级显式记因读口（锁内短拷贝，无 IO 不抛；''=正常 join） }
function TRuntimeBridge.DestroyNote: string;
begin
  Result := '';
  if FLock = nil then
  begin
    Result := FDestroyNote;
    Exit;
  end;
  FLock.Acquire;
  try
    Result := FDestroyNote;
  finally
    FLock.Release;
  end;
end;
{ B3a：解决待决 confirm（应答/取消/退出/销毁/换绑共用；无待决 no-op） }
procedure TRuntimeBridge.ResolvePendingConfirm(AApproved: Boolean;
  const AFeedback: string);
var
  Had: Boolean;
begin
  if FLock = nil then
    Exit;
  FLock.Acquire;
  try
    Had := ConfirmResolve(FConfirm, AApproved, AFeedback);
    if Had and (FConfirmEvent <> nil) then
      FConfirmEvent.SetEvent;
  finally
    FLock.Release;
  end;
end;

{ B3a：confirm 阻塞问询（turn 线程）。True = 主循环已应答；
  False = fail-closed 未应答（重入/未装配/退出/超时；调用方按拒绝收尾）。
  等待时不持 FLock（主循环应答需拿锁）；manual-reset 事件只由解决路径置位。
  有界等待显式化：WaitTimeout 切片（kConfirmSliceInitMs 起指数退避至
  kConfirmSliceMaxMs 帽）+ kConfirmHardTimeoutMs 120s 硬超时 fail-closed
  并记因 tbeConfirmTimeout（BridgeAwaitConfirm）；每片复查 Answered/Quit
  （防 Reset/解决竞态丢唤醒，Quit 先行即使事件未置位亦放行）；无堆分配、
  零拷贝（栈上标量 + 锁守卫复用）。
  二元取舍：codex 三档 approve/edit/deny、grok 全键盘三键超出既有
  TConfirmCallback 二元契约，取 y/n 二元（opencode 二元同构）；
  F-F always 由模态键经 AnswerConfirmAlways（见下）置位，不动二元主路。 }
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

function TRuntimeBridge.AskConfirm(const AToolName, AReason: string;
  out AApproved: Boolean; out AFeedback: string;
  out AAlways: Boolean): Boolean;
var
  LInput: string;
begin
  AApproved := False;
  AFeedback := '';
  AAlways := False;
  Result := False;
  { 优先取 turn 在同一 worker 线程写入的 input（快照可能尚未含待决调用）；
    没有时回落 runtime session 快照。 }
  LInput := TakeConfirmInput;
  if (LInput = '') and (FSession <> nil) and (AToolName <> '') then
  begin
    try
      LInput := PendingToolInputOf(FSession.SnapshotOf('').Messages, AToolName);
    except
      LInput := '';
    end;
  end;
  FLock.Acquire;
  try
    if (FConfirmEvent = nil) or
      not ConfirmBegin(FConfirm, AToolName, AReason, LInput) then
      Exit;
    FConfirmEvent.Reset;
    if FQuit then
    begin
      ConfirmResolve(FConfirm, False, '');
      if FConfirmEvent <> nil then
        FConfirmEvent.SetEvent;
      Exit(False);
    end;
  finally
    FLock.Release;
  end;
  Result := BridgeAwaitConfirm(Self, AApproved, AFeedback, AAlways);
end;

function TRuntimeBridge.PollConfirm(out ATool, AReason: string): Boolean;
var
  LInput: string;
begin
  Result := PollConfirm(ATool, AReason, LInput);
end;

function TRuntimeBridge.PollConfirm(out ATool, AReason,
  AInputJson: string): Boolean;
begin
  FLock.Acquire;
  try
    ConfirmPollCopy(FConfirm, ATool, AReason, AInputJson, Result);
  finally
    FLock.Release;
  end;
end;

procedure TRuntimeBridge.AnswerConfirm(AApproved: Boolean;
  const AFeedback: string);
begin
  { B69：feedback 仅拒绝有语义——批准恒清空，调用方误传不穿透 }
  if AApproved then
    ResolvePendingConfirm(True, '')
  else
    ResolvePendingConfirm(False, AFeedback);
end;

procedure TRuntimeBridge.AnswerConfirmAlways;
var
  Had: Boolean;
begin
  { F-F：批准 + always 置位（B69 批准清空 feedback 规则保持；
    无待决 no-op）。 }
  if FLock = nil then
    Exit;
  FLock.Acquire;
  try
    Had := ConfirmResolve(FConfirm, True, '', True);
    if Had and (FConfirmEvent <> nil) then
      FConfirmEvent.SetEvent;
  finally
    FLock.Release;
  end;
end;

procedure TRuntimeBridge.RequestStatus;
begin
  SetMirror;                  { 兜底刷新；turn 中镜像已持续更新 }
end;

function TRuntimeBridge.EffectiveProviderFamily: string;
begin
  { 族 = 实际装配的 provider（配置/env）；会话记录只作旧档兜底，
    两者在正常绑定时一致（BridgeRefreshBoundWorkspace 记录生效族）。 }
  Result := '';
  if FRuntime <> nil then
    Result := FRuntime.Assembly.ConfiguredProviderName;
  if (Result = '') and (FSession <> nil) then
    Result := FSession.ProviderName;
end;

function TRuntimeBridge.EffectiveSelectedModel: string;
begin
  if FRuntime <> nil then
    Result := FRuntime.Assembly.EffectiveModelName
  else if FSession <> nil then
    Result := FSession.ModelName
  else
    Result := '';
end;

function TRuntimeBridge.ModelChoices(out AChoices: TStringArray;
  out ANote: string): Boolean;
begin
  AChoices := nil;
  ANote := '';
  if FSession = nil then
  begin
    ANote := 'no session';
    Exit(False);
  end;
  AChoices := code888.provider.model.ModelChoices(EffectiveProviderFamily,
    EffectiveSelectedModel);
  if FRuntime <> nil then
    ANote := code888.provider.model.ModelSelectionText(EffectiveProviderFamily,
      EffectiveSelectedModel, FRuntime.Assembly.EffectiveEffort)
  else
    ANote := code888.provider.model.ModelSelectionText(EffectiveProviderFamily,
      EffectiveSelectedModel, FSession.Effort);
  Result := True;
end;

function TRuntimeBridge.SelectModel(const AModel, AEffort: string;
  AResetModel, AEffortGiven: Boolean; out ANote: string): Boolean;
var
  LModel, LEffort, LErr: string;
  LKeepModel, LKeepEffort: Boolean;
begin
  Result := False;
  ANote := '';
  if FSession = nil then
  begin
    ANote := 'no session';
    Exit;
  end;
  { T-14：装载在飞时选择会落到即将被换出的旧 runtime/会话，拒并回执；
    加载完成后的选择走新绑定。 }
  FLock.Acquire;
  try
    if FPhase = tlpLoading then
    begin
      ANote := 'session loading';
      Exit;
    end;
  finally
    FLock.Release;
  end;
  LKeepModel := (not AResetModel) and (AModel = '');
  LKeepEffort := not AEffortGiven;
  if AResetModel then
    LModel := ''
  else if AModel <> '' then
  begin
    if not code888.provider.model.ValidateModelForProvider(
      EffectiveProviderFamily, AModel, LModel, LErr) then
    begin
      ANote := LErr;
      Exit;
    end;
  end
  else
    { 只改 effort：模型选择面保持现状。 }
    LModel := '';
  LEffort := code888.provider.model.NormalizeEffort(AEffort);
  if not LKeepEffort then
    if not code888.provider.model.ValidateEffort(LEffort, LErr) then
    begin
      ANote := LErr;
      Exit;
    end;
  if LKeepEffort then
    LEffort := '';
  if FRuntime <> nil then
    FRuntime.Assembly.SelectModel(LModel, LEffort, LKeepModel, LKeepEffort);
  if LKeepEffort then
  begin
    if FRuntime <> nil then
      LEffort := FRuntime.Assembly.EffectiveEffort
    else
      LEffort := FSession.Effort;
    ANote := code888.provider.model.ModelSelectionText(EffectiveProviderFamily,
      EffectiveSelectedModel, LEffort);
  end
  else
    ANote := code888.provider.model.ModelSelectionText(EffectiveProviderFamily,
      EffectiveSelectedModel, LEffort);
  { 状态栏/镜像即刻可见（选择不是下一轮才生效的隐藏状态）。 }
  SetMirror;
  Result := True;
end;

procedure TRuntimeBridge.Quit;
begin
  ResolvePendingConfirm(False, '');   { B3a：退出先放行阻塞的 confirm }
  FLock.Acquire;
  try
    FQuit := True;
  finally
    FLock.Release;
  end;
end;

function TRuntimeBridge.GetSessionRoot: string;
begin
  Result := FRoot;
end;

function TRuntimeBridge.GetSessionHome: string;
begin
  Result := FHome;
end;

function TRuntimeBridge.GetQuitRequested: Boolean;
begin
  FLock.Acquire;
  try
    Result := FQuit;
  finally
    FLock.Release;
  end;
end;

{ T-14 ILoadPort 读面：相位/注记锁内短拷贝（UI 每拍读；不阻塞 worker 换装）。 }
function TRuntimeBridge.LoadPhase: TTuiLoadPhase;
begin
  FLock.Acquire;
  try
    Result := FPhase;
  finally
    FLock.Release;
  end;
end;

function TRuntimeBridge.LoadNote: string;
begin
  FLock.Acquire;
  try
    Result := FPhaseNote;
  finally
    FLock.Release;
  end;
end;

{ T-14 完成回执：ready/failed 各交付一次，交付后回落 idle（失败注记已经
  回执/回显，不留在工作区相位里持续报不可用）。兼作旧绑定回收点。 }
function TRuntimeBridge.TakeLoadCompletion(out APhase: TTuiLoadPhase;
  out ANote: string): Boolean;
begin
  ReapRetired;
  APhase := tlpIdle;
  ANote := '';
  FLock.Acquire;
  try
    Result := (FPhase = tlpReady) or (FPhase = tlpFailed);
    if not Result then
      Exit;
    APhase := FPhase;
    ANote := FPhaseNote;
    FPhase := tlpIdle;
    FPhaseNote := '';
  finally
    FLock.Release;
  end;
end;

function TRuntimeBridge.BeginResumeSession(const AId: string): Boolean;
begin
  if AId = '' then
    Exit(False);
  Result := BeginAsyncBound(AId);
end;

function TRuntimeBridge.BeginNewSession: Boolean;
begin
  Result := BeginAsyncBound('');
end;

function JoinTextLines(const ALines: TStringArray): string;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to High(ALines) do
  begin
    if I > 0 then
      Result := Result + #10;
    Result := Result + ALines[I];
  end;
end;

function TRuntimeBridge.McpStatusNote: string;
begin
  Result := JoinTextLines(McpStatusLines(GetMcpStore));
end;

function TRuntimeBridge.McpToolsNote: string;
begin
  Result := JoinTextLines(McpToolLines(GetMcpStore));
end;

{ ── T-31 workflow 面（读面同步、run 异步；与 turn 共用忙态/取消位） ── }

function TRuntimeBridge.WorkflowListNote: string;
var
  LInfos: TWorkflowSpecInfoArray;
  LLines: TStringArray;
  I: Integer;
begin
  if Trim(FRoot) = '' then
    Exit(kWorkflowNoSpecsText);
  LInfos := DiscoverWorkflowSpecs(FRoot);
  if Length(LInfos) = 0 then
    Exit(kWorkflowNoSpecsText);
  SetLength(LLines, Length(LInfos));
  for I := 0 to High(LInfos) do
    LLines[I] := WorkflowSpecListLine(LInfos[I]);
  Result := JoinTextLines(LLines);
end;

function TRuntimeBridge.WorkflowStatusNote(const AName: string): string;
var
  LSt: TWorkflowStatus;
begin
  if FSession = nil then
  begin
    Result := WorkflowStatusNoteText(AName, Default(TWorkflowStatus));
    Exit;
  end;
  LSt := WorkflowStatusForSessionNamed(FSession, AName);
  Result := WorkflowStatusNoteText(AName, LSt);
end;

function TRuntimeBridge.WorkflowCancelled: Boolean;
begin
  Result := False;
  if FLock = nil then
    Exit;
  FLock.Acquire;
  try
    Result := FWorkflowCancel;
  finally
    FLock.Release;
  end;
end;

function TRuntimeBridge.StartWorkflowRun(const AName: string;
  out ANote: string): Boolean;
var
  LMeta: TWorkflowMeta;
  LPath, LErr: string;
  LRunner: TWorkflowRunner;
  W: PWorkflowArgs;
begin
  Result := False;
  ANote := '';
  if not FWorkflowEnabled then
  begin
    ANote := 'workflow disabled (set workflow.enabled=true)';
    Exit;
  end;
  if Trim(AName) = '' then
  begin
    ANote := 'workflow: name required';
    Exit;
  end;
  if not LoadWorkflowSpecByName(FRoot, AName, LMeta, LPath, LErr) then
  begin
    ANote := 'workflow: ' + LErr;
    Exit;
  end;
  { fail-fast：规格/上限在占忙态、碰 provider 之前校验。 }
  LRunner := TWorkflowRunner.Create(LMeta, FWorkflowMaxSteps);
  try
    if not LRunner.Validate(LErr) then
    begin
      ANote := 'workflow: ' + LErr;
      Exit;
    end;
  finally
    LRunner.Free;
  end;

  if not BridgeTryEnterBusy(Self) then
  begin
    ANote := 'busy: workflow ignored';
    Exit;
  end;
  FLock.Acquire;
  try
    if (FSession = nil) or (FRuntime = nil) then
    begin
      FBusy := False;
      ANote := 'workflow unavailable';
      Exit;
    end;
    FWorkflowCancel := False;
    FWorkflowResultNote := '';
    BridgeNoteError(Self, tbeNone, '');
    if StreamTailClearDirty(FStream) then
      SnapshotTouch(FMirror);
  finally
    FLock.Release;
  end;

  New(W);
  W^.Bridge := Self;
  W^.Meta := LMeta;
  W^.MaxSteps := FWorkflowMaxSteps;
  try
    FPool.SubmitDirect(W, @WorkflowTaskProc);
  except
    on E: Exception do
    begin
      Dispose(W);
      BridgeLeaveBusy(Self);
      ANote := 'workflow unavailable';
      Exit;
    end;
  end;
  ANote := 'workflow ' + LMeta.Name + ' started (' +
    IntToStr(Length(LMeta.Phases)) + ' phases)';
  Result := True;
end;

procedure TRuntimeBridge.RunWorkflowAsync(const AMeta: TWorkflowMeta;
  AMaxSteps: Integer);
var
  LRun: TRuntime;
  LSess: TSession;
  LResult: TWorkflowRunResult;
  LNote: string;
begin
  FLock.Acquire;
  try
    LRun := FRuntime;
    LSess := FSession;
  finally
    FLock.Release;
  end;
  LNote := '';
  try
    WorkflowExecOnRuntime(LRun, LSess, AMeta, AMaxSteps,
      @Self.WorkflowCancelled, LResult);
    LNote := WorkflowStatusNoteText(AMeta.Name,
      WorkflowStatusOfRun(AMeta, LResult));
  except
    on E: Exception do
      LNote := 'workflow ' + AMeta.Name + ' failed: ' + E.Message;
  end;
  FLock.Acquire;
  try
    FWorkflowResultNote := LNote;
  finally
    FLock.Release;
  end;
  try
    FinishTurn;
  except
    on E: ECore do
    begin
      FLock.Acquire;
      try
        BridgeNoteError(Self, tbeFinishCore, nextpas.core.base.ECore(E).Message);
      finally
        FLock.Release;
      end;
    end;
    on E: Exception do
    begin
      FLock.Acquire;
      try
        BridgeNoteError(Self, tbeFinishCore, E.Message);
      finally
        FLock.Release;
      end;
    end;
  end;
end;

function TRuntimeBridge.TakeWorkflowResult(out ANote: string): Boolean;
begin
  ANote := '';
  Result := False;
  if FLock = nil then
    Exit;
  FLock.Acquire;
  try
    if FWorkflowResultNote <> '' then
    begin
      ANote := FWorkflowResultNote;
      FWorkflowResultNote := '';
      Result := True;
    end;
  finally
    FLock.Release;
  end;
end;

function TRuntimeBridge._AddRef: LongInt; cdecl;
begin
  Result := -1;
end;

function TRuntimeBridge._Release: LongInt; cdecl;
begin
  Result := -1;
end;

function TRuntimeBridge.PollSnapshot(out Snap: TSessionSnapshot): Boolean;
begin
  Result := False;
  if FLock = nil then
    Exit;
  { P1 读写分离：无推新时无锁快返（原子 Version vs Seen），不持锁不阻塞 turn；
    有推新才持短锁换出并标已读 }
  if not SnapshotHasUpdate(FMirror) then
    Exit(False);
  FLock.Acquire;
  try
    Result := SnapshotPoll(FMirror, Snap);
  finally
    FLock.Release;
  end;
end;

{ ── 会话操作 seam（只经 session 门面：最近/删除/改名/迁移/折叠/目录；
  磁盘语义由 code888.session 定义，桥内仅守卫链 + 委托，不自建持久化） ── }
function TRuntimeBridge.ListRecent: TSessionMetaArray;
begin
  { picker 数据 = 只读磁盘快照；多根聚合投影交 cells（注册表只读借用）。 }
  Result := CollectRecentMetas(FHome, EncodeWorkspaceKey(FRoot), FRegistry);
end;

function TRuntimeBridge.DeleteSessionById(const AId: string): Boolean;
begin
  { K62：守卫链——空 Id / 绑定中会话 / turn 中一律拒绝；
    其余走磁盘删除（meta+events+ui 清理语义由 code888.session 定义） }
  Result := False;
  if AId = '' then
    Exit;
  if (FRuntime <> nil) and (AId = FRuntime.Assembly.SessionId) then
    Exit;
  if BridgeIsBusy(Self) then
    Exit;
  Result := DeleteSession(FHome, EncodeWorkspaceKey(FRoot), AId);
end;

function TRuntimeBridge.RenameSessionById(const AId, ANewTitle: string): Boolean;
var
  LRun: TRuntime;
  LLoading: Boolean;
begin
  { K84/K85/K87：守卫链（空 Id/空题）+ 双路分流——当前绑定会话经
    runtime SetSessionTitle 出口；K87 起 busy 中放行（TSession 内锁
    串行化 meta 变更面，turn 线程每事件 SaveMeta 与改名互斥，末写者
    全量快照不回退新题），其余走磁盘 meta 改写（刀 84） }
  Result := False;
  if (AId = '') or (ANewTitle = '') then
    Exit;
  { T-14：装载在飞时磁盘 meta 可能正被 worker 读/写，改名一律拒（加载
    结束后可重试）；旧绑定读面已退役但未被 UI 回收，可安全读指针。 }
  FLock.Acquire;
  try
    LLoading := FPhase = tlpLoading;
    LRun := FRuntime;
  finally
    FLock.Release;
  end;
  if LLoading then
    Exit;
  if (LRun <> nil) and (AId = LRun.Assembly.SessionId) then
  begin
    LRun.Assembly.SetSessionTitle(ANewTitle);
    Exit(True);
  end;
  Result := RenameSession(FHome, EncodeWorkspaceKey(FRoot), AId, ANewTitle);
end;

{ K93：迁移目标路径规整经 cells 单点（trim→绝对化→去尾分隔符；门测直驱契约）。 }
function NormalizeMoveDstRoot(const APath: string): string;
begin
  Result := CellNormalizeMoveDstRoot(APath);
end;

{ K93：多根注册表装配——launch 启动时一次；TProjectRegistry 构建期完成
  解析+去重、构建后只读，替换语义允许测试重装 }
procedure TRuntimeBridge.SetProjectRoots(const AMgr: IGitManager;
  const ARoots: TStringArray);
begin
  FGitMgr := AMgr;   { K99：随迁编排复用同一管理器 }
  FRegistry.Free;
  FRegistry := nil;
  FRegistry := TProjectRegistry.Create(AMgr, ARoots);
end;

function TRuntimeBridge.MoveSessionById(const ASrcId, ASrcKey,
  ADstRoot: string; AWithChanges: Boolean): TSessionMoveOutcome;
var
  S: TSession;
  LSrcDir: string;
begin
  { 守卫链：空参 / 未装配注册表 fail-closed / 绑定中 v1 拒绝（append 句柄
    随目录迁移断持久化）/ turn 中拒绝（非绑定会话无在飞 turn，此守卫为
    纵深防御，与 DeleteSessionById 同构）；其余走域操作 }
  Result := smoFailed;
  if (ASrcId = '') or (ASrcKey = '') or (ADstRoot = '') then
    Exit;
  if FRegistry = nil then
    Exit;
  if (FRuntime <> nil) and (ASrcId = FRuntime.Assembly.SessionId) then
    Exit;
  FLock.Acquire;
  try
    if FBusy then
      Exit;
    if AWithChanges then
    begin
      if FGitMgr = nil then
        Exit(smoFailed); { 显式随迁要求 Git 面，缺失则 fail-closed，不静默降级 }
      try
        S := LoadSessionById(FHome, ASrcId);
      except
        on E: ECore do
          Exit(smoFailed);
        on E: Exception do
          Exit(smoFailed);
      end;
      if S = nil then
        Exit(smoFailed);
      try
        LSrcDir := S.Root;
      finally
        S.Free;
      end;
      if LSrcDir = '' then
        Exit(smoFailed);
      Result := BridgeMoveWithChangesOutcome(FHome, FRegistry, FGitMgr,
        ASrcKey, ASrcId, NormalizeMoveDstRoot(ADstRoot), LSrcDir);
      Exit;
    end;
    if MoveSession(FHome, FRegistry, ASrcKey, ASrcId,
      NormalizeMoveDstRoot(ADstRoot)) then
      Result := smoMoved
    else
      Result := smoFailed;
  finally
    FLock.Release;
  end;
end;

{ S41 折叠持久化取回：当前绑定会话的折叠 Id 集（NewBound 读一次缓存；
  UI 线程直读，无需锁；返回拷贝防外部改写缓存） }
function TRuntimeBridge.TakeFoldIds: TuiFoldIdArray;
begin
  FLock.Acquire;
  try
    Result := FoldTakeCopy(FFold);
  finally
    FLock.Release;
  end;
end;

{ S41 折叠持久化写回经 cells（原子写；失败静默不崩；幂等重试；
  补刀 M1：返回落盘成败，调用方失败不推进指纹。
  T-14：装载中拒写；写盘在锁外，完成后按世代复核再回填缓存，
  防把旧会话的折叠集写进新会话缓存）。 }
function TRuntimeBridge.SaveUiFoldState(const AIds: array of string): Boolean;
var
  LCache: TFoldCache;
  LSessId: string;
  LGen: Int64;
begin
  Result := True;
  FLock.Acquire;
  try
    if (FPhase = tlpLoading) or (FSession = nil) then
      Exit;
    LSessId := FSession.Id;
    LGen := FLoadGen;
    LCache := FFold;
  finally
    FLock.Release;
  end;
  Result := FoldCacheSave(LCache, FHome, EncodeWorkspaceKey(FRoot), LSessId, AIds);
  FLock.Acquire;
  try
    if FLoadGen = LGen then
    begin
      FFold := LCache;
      FoldWarnObserve;
    end;
  finally
    FLock.Release;
  end;
end;

{ T4.6 导航态取回：绑定时从 editor-nav.json 读一次（锁内取拷贝；坏文件
  已在 BridgeBuildBoundSet 处 fail-soft 归 ''，此处零 IO）。 }
function TRuntimeBridge.LoadNavStateJson: string;
begin
  FLock.Acquire;
  try
    Result := FNavJson;
  finally
    FLock.Release;
  end;
end;

{ T4.6 导航态写回：与 SaveUiFoldState 同形（装载中拒写；写盘锁外；
  成功后按世代复核再回填 FNavJson，防旧会话写进新会话缓存）。
  内容是纯 JSON 字符串，语义由 editor.navstate 单源；本面只做原子写。 }
function TRuntimeBridge.SaveNavStateJson(const AJson: string): Boolean;
var
  LSessId: string;
  LGen: Int64;
begin
  Result := True;
  FLock.Acquire;
  try
    if (FPhase = tlpLoading) or (FSession = nil) then
      Exit;
    LSessId := FSession.Id;
    LGen := FLoadGen;
  finally
    FLock.Release;
  end;
  Result := NavCacheSave(FHome, EncodeWorkspaceKey(FRoot), LSessId, AJson);
  if not Result then
    Exit;                               { 失败不推进指纹（loop.services 重试） }
  FLock.Acquire;
  try
    if FLoadGen = LGen then
      FNavJson := AJson;
  finally
    FLock.Release;
  end;
end;

{ S45b 左栏折叠态取回：工作区桶的折叠项目键集（NewBound 读一次缓存；
  返回拷贝防外部改写缓存；T-14 起 worker 会整体换缓存，故锁内取）。 }
function TRuntimeBridge.TakeTreeFoldKeys: TuiFoldIdArray;
begin
  FLock.Acquire;
  try
    Result := FoldTakeCopy(FTreeFold);
  finally
    FLock.Release;
  end;
end;

{ S45b 左栏折叠态写回经 cells（原子写；失败静默不崩；幂等重试；
  补刀 M1：返回落盘成败。T-14：写盘在锁外，完成后按世代复核回填）。 }
function TRuntimeBridge.SaveTreeFoldJson(const AJson: string): Boolean;
var
  LCache: TFoldCache;
  LGen: Int64;
begin
  Result := True;
  FLock.Acquire;
  try
    if FPhase = tlpLoading then
      Exit;
    LGen := FLoadGen;
    LCache := FTreeFold;
  finally
    FLock.Release;
  end;
  Result := TreeFoldCacheSave(LCache, FHome, EncodeWorkspaceKey(FRoot), AJson);
  FLock.Acquire;
  try
    if FLoadGen = LGen then
    begin
      FTreeFold := LCache;
      FoldWarnObserve;
    end;
  finally
    FLock.Release;
  end;
end;

{ P2-167：折叠告警边沿交付。计数只在桥内累加（fail-soft 不弹不崩），
  此处把「自上次取走以来的新增」交出去一次，取走即清空——同一笔故障
  不会每拍刷屏，用户也不会永远看不到「折叠态没恢复」。 }
function TRuntimeBridge.TakeFoldWarnNote: string;
begin
  FLock.Acquire;
  try
    Result := FoldWarnText(FFoldWarnPending);
    FFoldWarnPending := Default(TFoldWarn);
  finally
    FLock.Release;
  end;
end;

{ P2-167：把两条折叠缓存的累计计数与基线差分，并入待交付队列。
  调用方须已持 FLock（与 FFold/FTreeFold 的读写同临界）。 }
procedure TRuntimeBridge.FoldWarnObserve;
var
  LNow: TFoldWarn;
begin
  LNow := FFold.Warn;
  FoldWarnAdd(LNow, FTreeFold.Warn);
  FoldWarnAdd(FFoldWarnPending, FoldWarnDelta(LNow, FFoldWarnSeen));
  FFoldWarnSeen := LNow;
end;

{ S33：补全目录条目（只读单层；隐藏剔除；≤500；基 = 会话根内；单源 CODE888_TUI_RUNTIMEPORT_MAX_ENTRIES） }
function TRuntimeBridge.ListDir(const ABase: string): TDirEntryArray;
const
  kMaxEntries = CODE888_TUI_RUNTIMEPORT_MAX_ENTRIES;
var
  LAll: TDirEntryArray;
  LI, LN: Integer;
  LPath: string;
begin
  Result := Default(TDirEntryArray);
  FListDirFailed := False;
  LPath := TuiResolveListDirBase(FRoot, ABase);
  { S39+：目录不存在/无权限 → 空候选（fail-soft）——此前 ENotFoundError
    从补全路径穿透到主循环直接崩 TUI（真机：composer 文本后按 '/' 形成
    "cx/" 路径 token → opendir cx/ 抛未捕获异常）；
    FM-J：失败同时置 ListDirFailed 粘滞（文件窗整页失败占位用；
    补全侧仍视空，与旧行为一致）。 }
  try
    LAll := FsReadDir(LPath);
  except
    on E: ECore do
    begin
      FListDirFailed := True;
      Exit;  { S39 fail-soft：任何 FsReadDir 异常均为空候选，不穿透主循环 }
    end;
    on E: ENextPasError do
    begin
      FListDirFailed := True;
      Exit;  { 同上（新 core 异常根；c/ 不存在即此分支） }
    end;
  end;
  LN := 0;
  for LI := 0 to Length(LAll) - 1 do
  begin
    { FM-J：空名损坏行透传（补全两侧跳过，文件窗失败行展示——
      此处不丢，判据下沉消费侧）。 }
    if LAll[LI].Name = '' then
    begin
      if LN >= kMaxEntries then
        Break;
      SetLength(Result, LN + 1);
      Result[LN].Name := '';
      Result[LN].IsDir := False;
      Inc(LN);
      Continue;
    end;
    if LAll[LI].Name[1] = '.' then
      Continue;                 { 隐藏文件/目录剔除 }
    if LN >= kMaxEntries then
      Break;
    SetLength(Result, LN + 1);
    Result[LN].Name := LAll[LI].Name;
    Result[LN].IsDir := LAll[LI].IsDir;
    Inc(LN);
  end;
end;

function TRuntimeBridge.ListDirFailed: Boolean;
begin
  Result := FListDirFailed;
end;

{ P3-bptui：本地断点管理三法（server HandleBreakpoint* 同语义本地版：
  key 本地组装（P2-20：input 非空即 `tool:input` exact，空即
  `BreakpointNameKeyOf` 名键，与 server P2-18 `BreakpointServerKeyOf`
  同形；TUI→server 跨层直引禁，语义由 runtime 叶单源保证）；同 Id
  覆盖不增行；新 Id 64 封顶 shed；忙态写拒（turn 在飞，
  server BreakpointBusy 同形）；清幂等；列表只读放行。写成功即快照
  推送 FRuntime（server 快照重装同形）；
  无 FRuntime（未装配）仍写表成功但不推送——NewBound 后快照带表重装。
  不抛；ANote 即用户可见回执行文）。
  P2-61 删恒启用旧别名（旧语义由 BreakpointSetEnabled(...,True) 承载）。 }
{ P2-47 显式 enabled 入口实现（与 CLI `--disabled`/daemon 同语义：
  本地表 Enabled 直写 + 快照推送；同 Id 覆盖不增行；封顶/忙态/空参
  fail-closed）。 }
function TRuntimeBridge.BreakpointSetEnabled(const ATool, AInput: string;
  AEnabled: Boolean; out ANote: string): Boolean;
var
  LKey, LId: string;
begin
  ANote := '';
  Result := False;
  { P2-20：空 input 即名键（server P2-18 同形）；空 tool 仍用法错。 }
  if (ATool = '') or (FSession = nil) then
  begin
    ANote := code888.tui.port.TuiBpNoteUsageToolRequired;
    Exit;
  end;
  if BridgeIsBusy(Self) then
  begin
    ANote := code888.tui.port.TuiBpNoteTableBusy;
    Exit;
  end;
  LKey := code888.protocol.MakeApprovalKey(ATool, AInput);
  if AInput = '' then
    LKey := code888.runtime.breakpoint.BreakpointNameKeyOf(ATool);
  { 本地 Id：tool 即 Id（picker 候选 tool 唯一面；同 tool 覆盖不增行，
    server 以显式 id 键，TUI 以 tool 键——两表面互不共享）。 }
  LId := ATool;
  if not code888.runtime.breakpoint.BreakpointSet(FBp, LId, LKey, AEnabled) then
  begin
    ANote := code888.tui.port.TuiBpNoteUsageToolRequired;
    Exit;
  end;
  if Length(FBp.Entries) > 64 then
  begin
    code888.runtime.breakpoint.BreakpointClear(FBp, LId);
    ANote := code888.tui.port.TuiBpNoteTableShed;
    Exit;
  end;
  if FRuntime <> nil then
    FRuntime.SetBreakpoints(
      code888.runtime.breakpoint.BreakpointSnapshot(FBp));
  ANote := code888.tui.port.TuiBpNoteSetPrefix + LId;
  Result := True;
end;

function TRuntimeBridge.BreakpointClear(const AId: string;
  out ANote: string): Boolean;
var
  LHad: Boolean;
begin
  { 幂等：空参/缺席仍 True（server BreakpointScopeClearPure 同形）。 }
  if AId = '' then
  begin
    ANote := code888.tui.port.TuiBpNoteAbsent;
    Exit(True);
  end;
  if FSession = nil then
  begin
    ANote := code888.tui.port.TuiBpNoteAbsent;
    Exit(True);
  end;
  if BridgeIsBusy(Self) then
  begin
    ANote := code888.tui.port.TuiBpNoteTableBusy;
    Exit(False);
  end;
  { P2-69 单扫描：在席判据即叶 Clear 返回（空参前置已拒，见上；
    预扫循环与叶内扫描同值，删预扫——行为零变，见真桥 clear 腿）。 }
  LHad := code888.runtime.breakpoint.BreakpointClear(FBp, AId);
  if FRuntime <> nil then
    FRuntime.SetBreakpoints(
      code888.runtime.breakpoint.BreakpointSnapshot(FBp));
  if LHad then
    ANote := code888.tui.port.TuiBpNoteClearedPrefix + AId
  else
    ANote := code888.tui.port.TuiBpNoteAbsent;
  Result := True;
end;

function TRuntimeBridge.BreakpointList(out ANote: string): Boolean;
begin
  { 只读放行（忙态可查；server HandleBreakpointList 同形）。 }
  ANote := code888.runtime.breakpoint.BreakpointListNote(FBp);
  Result := True;
end;

{ P2-10 jobs slash 只读面实现（见类注）：FRuntime.Jobs.Snapshots
  单锁值拷贝 → 行数组 → 行文单源 `TuiJobsRowsNote`
  （`id state beat` 逗点拼接，recorded 不上行文——回执是人读摘要，
  脚本走 CLI 四列；与 daemon 跟随读同文）；
  FRuntime=nil 即空表同文；全程不抛。
  P2-14 收敛：先前手工拼串已并入单源（P2-13 `TuiJobsNoteOf`
  同一单源），同文由 `test_loop jobs bridge single source` 钉住。 }
function TRuntimeBridge.JobsList(out ANote: string): Boolean;
var
  JL: TJobSnapshotArray;
  J: Integer;
  LRows: code888.tui.port.TUiJobRowArray;
begin
  Result := True;
  try
    if FRuntime <> nil then
      JL := FRuntime.Jobs.Snapshots
    else
      JL := nil;
    SetLength(LRows, Length(JL));
    for J := 0 to High(JL) do
    begin
      LRows[J].Id := JL[J].Id;
      LRows[J].State := JobStateToStr(JL[J].State);
      LRows[J].Beat := JL[J].Beat;
    end;
    ANote := code888.tui.port.TuiJobsRowsNote(LRows);
  except
    on E: Exception do
      ANote := code888.runtime.jobs.JobsEmptyNoteText;
  end;
end;

{ R-B37：本会话 always 授权驾驶舱（只读列举/按键撤销/全清）。
  审批表归 runtime 共享面（turn 线程亦读写），故与 turn 同一把锁语义：
  列举只读放行；撤销在桥锁内做完读-删-写回，避免与 turn 的
  ApprovalPutAlways 交叠撕裂。坏索引 fail-closed（不静默）。 }
function TRuntimeBridge.PermissionsList(out ANote: string): Boolean;
var
  LStore: TApprovalStore;
  LKeys: TApprovalKeyArray;
begin
  Result := True;
  LKeys := nil;
  try
    if FRuntime <> nil then
      { R-B44：原子键集读取（不再 Get 整表值拷贝）。 }
      LKeys := FRuntime.Assembly.ApprovalAlwaysKeys;
    ANote := code888.tui.port.TuiPermissionsNote(LKeys);
  except
    on E: Exception do
    begin
      ANote := 'permissions: unavailable';
      Result := False;
    end;
  end;
end;

function TRuntimeBridge.PermissionsClear(AIndex: Integer;
  out ANote: string): Boolean;
var
  LRemoved: Integer;
  LKey: string;
  LOk: Boolean;
begin
  Result := False;
  if FRuntime = nil then
  begin
    ANote := 'permissions: no session';
    Exit;
  end;
  { R-B44：读键表（只为回执文案）与删除分离，删除走原子面——
    此前 Get→改→Set 三步跨锁会覆盖并发 turn 的 ApprovalPutAlways。
    R-B46：用 Ex 版拿「越界」与「删了 0 条」的判别位，回执不再含糊。 }
  { R-B49（真实缺陷）：键名与删除必须同一次原子调用取得。此前「先读键表
    取 LKey，再单独调删除」是两次锁获取；中间若 turn 的 ApprovalPutAlways
    或远端镜像改变了 always 集，LKey 会指向**已不在该下标**的键——回执
    文案与实际被删的键不符（用户看到「removed A」而实际删掉的是 B）。
    裁决结果不受影响，但这是可复现的错报，故改为原子 Named 版。 }
  LKey := '';
  LRemoved := FRuntime.Assembly.ClearApprovalAlwaysAtNamed(AIndex, LOk,
    LKey);
  if not LOk then
  begin
    ANote := 'permissions: no grant #' + IntToStr(AIndex);
    Exit;
  end;
  if (AIndex <> 0) and (LRemoved = 0) then
  begin
    ANote := 'permissions: no grant #' + IntToStr(AIndex);
    Exit;
  end;
  if AIndex = 0 then
    ANote := 'permissions: cleared ' + IntToStr(LRemoved) + ' grant(s)'
  else
  begin
    { R-B40：回执用人类可读条目（与列表同源），不吐原始键。 }
    ANote := 'permissions: removed ' +
      code888.tui.port.TuiPermissionEntryText(LKey);
  end;
  Result := True;
end;

{ R-B42：远端结果镜像进本地表。跟随态远端权威，但断链切回本地态时本地
  表不能留旧授权（否则撤销过的键复活）。语义 = 用远端键集整体替换本地
  always 键；精确键（R-B35 外部预置）保留不动。持 FLock 与 turn 的
  ApprovalPutAlways 同锁。 }
function TRuntimeBridge.MirrorPermissions(
  const AKeys: array of string): Boolean;
begin
  Result := False;
  if FRuntime = nil then
    Exit;
  { R-B43：读-改-写在 runtime 共享面同一把锁内完成（此前 Get→改→Set
    三段跨锁，会覆盖并发 turn 的 ApprovalPutAlways）。镜像语义单源仍在
    protocol.types.ApprovalStoreMirrorAlways。 }
  Result := FRuntime.Assembly.MirrorApprovalAlways(AKeys);
end;

{ R-B52：待接受的项目层放宽规则（展示层只要文本，规则域名不出权限层）。 }
function TRuntimeBridge.PendingProjectRules: TStringArray;
var
  R: TPermRuleArray;
  I: Integer;
begin
  Result := nil;
  if FRuntime = nil then
    Exit;
  { 端口面（tui.port）不依赖 workspace.permission，故在此把规则域转成
    展示文本；转换单源仍是 ProjectRuleAcceptText（与 /permissions 回执同词）。 }
  R := FRuntime.Assembly.PendingProjectRules;
  for I := 0 to High(R) do
  begin
    System.SetLength(Result, I + 1);
    Result[I] := code888.workspace.permission.ProjectRuleAcceptText(R[I]);
  end;
end;

{ R-B54：项目 config 在运行期被改过就重读并重算待接受清单。
  修的是这条路：R-B52 的重算走启动时的 ACfg 快照（层实例不重读盘），所以
  TUI 跑起来之后项目新增的 allow 规则永远进不来——实测项目从 1 条改到 2 条，
  界面仍只显示 1 条、新那条从头到尾不可见（等于又回到「静默剔除」）。

  为什么不做全量 config 热重载：那要换掉主运行时的配置对象，波及 provider /
  MCP / workflow 等全部装配面，风险远大于收益。这里只解决项目层**权限规则**
  这一件事，且只在用户主动执行 /permissions 时按需检查，不新增后台 IO。

  fail-soft 方向明确：读盘/解析失败一律**保留旧态**，不把规则当「已删除」——
  否则一次坏写入就会让待接受清单突然清空，用户会误以为项目撤了规则。 }
{ R-B55：按规则原文接受（面板审阅路径专用）。
  为什么不能用索引：面板开着时项目配置可能又变（R-B54 让 accept 前会同步
  磁盘）。只凭索引/'all' 提交的话，新增规则会被顺带授权——实测面板显示
  2 条、期间新增 `rm -rf /`，按 Enter 落盘 3 条，把 R-B53 的审阅作废。
  这里只接受「原文仍在当前待接受清单里」的那些；已消失的（项目删了/已接受）
  跳过并如实计数，不静默当成功。 }
{ R-B58：已接受规则原文（面板数据源）。读盘失败按空表——这是只读展示，
不应因坏文件报错；写路径另有 palCorrupt 门（R-B57）。 }
function TRuntimeBridge.PermissionsAcceptedRules: TStringArray;
var
  LProjectPath: string;
  LAccepts: TProjectRuleAcceptArray;
begin
  Result := nil;
  LProjectPath := code888.workspace.permission.ProjectConfigPath;
  if LProjectPath = '' then
    Exit;
  LAccepts := nil;
  code888.workspace.permission.accepts.ProjectAcceptsLoad(
    code888.session.Code888Home, LAccepts);
  Result := code888.workspace.permission.accepts.ProjectAcceptsListFor(
    LAccepts, LProjectPath);
end;

function TRuntimeBridge.PermissionsAcceptRules(const ARules: TStringArray;
  out ANote: string): Boolean;
var
  LProjectPath, LHome: string;
  LAccepts, LNext: TProjectRuleAcceptArray;
  LNeed, LAccepted: TPermRuleArray;
  I, K, LHit, LMiss, LCapped: Integer;
  LText: string;
begin
  Result := False;
  ANote := '';
  LCapped := 0;
  LProjectPath := code888.workspace.permission.ProjectConfigPath;
  if LProjectPath = '' then
  begin
    ANote := 'permissions: no project config layer';
    Exit;
  end;
  if System.Length(ARules) = 0 then
  begin
    ANote := 'permissions: no pending project rules';
    Result := True;
    Exit;
  end;
  LHome := code888.session.Code888Home;
  LAccepts := nil;
  { R-B57：必须用三态读盘。文件存在但坏了（一处坏字节即可）时，二态版
    返回 False + 空表，而写盘路径会拿这个空表去 Save——把用户全部授权
    **静默抹掉**。实测：文件有效内容后跟一段垃圾 → revoke all 回执
    `revoked 0 project rule(s)`，磁盘变成 accept:[]，2 条有效授权消失。
    这里直接拒绝写，并如实回执。 }
  if code888.workspace.permission.accepts.ProjectAcceptsLoadOutcomeOf(
    LHome, LAccepts) = code888.workspace.permission.accepts.palCorrupt then
  begin
    ANote := 'permissions: project-accepts.json is unreadable; ' +
      'refusing to modify (fix or delete the file)';
    Exit;
  end;
  LNeed := FRuntime.Assembly.PendingProjectRules;
  LNext := Copy(LAccepts, 0, System.Length(LAccepts));
  LAccepted := nil;
  LMiss := 0;
  for I := 0 to High(ARules) do
  begin
    LHit := -1;
    for K := 0 to High(LNeed) do
      if code888.workspace.permission.ProjectRuleAcceptText(LNeed[K]) =
        ARules[I] then
      begin
        LHit := K;
        Break;
      end;
    if LHit < 0 then
    begin
      { 用户看过的那条已不在待接受清单里（项目删了 / 已被接受）：跳过并计数。 }
      Inc(LMiss);
      Continue;
    end;
    { R-B56：必须看 Add 的返回值。上限已满时它返回 False，原先无条件计入
      「已接受」会让回执虚高、落盘却少几条（用户以为授权成功实际没生效）。 }
    if code888.workspace.permission.accepts.ProjectAcceptsAdd(LNext,
      LProjectPath, ARules[I]) then
    begin
      System.SetLength(LAccepted, System.Length(LAccepted) + 1);
      LAccepted[System.Length(LAccepted) - 1] := LNeed[LHit];
    end
    else
    begin
      { 两种 False：重复（已接受过，不算失败）与越限（真的没写）。
        用 Has 区分——重复不该报成错误，越限必须报。 }
      if code888.workspace.permission.accepts.ProjectAcceptsHas(LNext,
        LProjectPath, ARules[I]) then
        Inc(LMiss)
      else
        Inc(LCapped);
    end;
  end;
  if System.Length(LAccepted) = 0 then
  begin
    if LMiss > 0 then
      ANote := 'permissions: those rules are no longer pending'
    else
      ANote := 'permissions: no pending project rules';
    Result := True;
    Exit;
  end;
  if not code888.workspace.permission.accepts.ProjectAcceptsSave(LHome, LNext)
  then
  begin
    ANote := 'permissions: accept save failed';
    Exit;
  end;
  LText := 'permissions: accepted ' + IntToStr(System.Length(LAccepted)) +
    ' project rule(s)';
  if LMiss > 0 then
    LText := LText + ' (' + IntToStr(LMiss) + ' no longer pending, skipped)';
  if LCapped > 0 then
    LText := LText + ' (' + IntToStr(LCapped) +
      ' rejected: accept list is full)';
  ANote := LText;
  { 规则生效：重算待接受清单并重装上下文（与索引路径同源）。 }
  FRuntime.Assembly.RefreshPendingProjectRules(FConfig);
  Result := True;
end;

function TRuntimeBridge.RefreshProjectRules(out AChanged: Boolean): Boolean;
var
  LPath: string;
  LSize, LMTime: Int64;
  LText, LErrText: string;
  LRules: TStringArray;
  LCfg: code888.config.CoreTConfig;
  LBadLine: Integer;
begin
  AChanged := False;
  Result := False;
  if FRuntime = nil then
    Exit;
  LPath := code888.workspace.permission.ProjectConfigPath;
  if LPath = '' then
    Exit;
  { 指纹没变 = 零 IO 零重算（稳态下 /permissions 不产生额外读盘）。 }
  if not StatFile(LPath, LSize, LMTime) then
    Exit;
  if (LSize = FProjCfgSize) and (LMTime = FProjCfgMTime) and
    (FProjCfgMTime <> 0) then
  begin
    Result := True;   { 「已确认无需变更」不是失败 }
    Exit;
  end;
  { 只读项目层这一层的 permission.rules：用单层 TConfig 解析，避免把用户层
    也重读一遍（用户层变更不在本刀范围）。 }
  LRules := nil;
  try
    LText := nextpas.core.fs.ReadFileText(LPath);
    { 用 core 的 TOML 前端解析（与启动装配同一份语义，不另写一套）。
      坏 TOML → 保留旧态，不把规则当「已删除」。 }
    LCfg := code888.config.CoreTConfig.Create;
    try
      if not LCfg.TryLoadFromToml(LText, LErrText) then
        Exit;
      LRules := LCfg.GetStringArray('permission.rules');
    finally
      LCfg.Free;
    end;
    LBadLine := 0;
  except
    on E: Exception do
      Exit;   { fail-soft：保留旧态 }
  end;
  FProjCfgSize := LSize;
  FProjCfgMTime := LMTime;
  AChanged := FRuntime.Assembly.ApplyProjectRuleLines(LRules, FConfig);
  Result := True;
end;

{ R-B51：项目层放宽规则的接受（AIndex=0 列出 / -1 全接受 / n 第 n 条）。
  接受后写盘（<home>/project-accepts.json）并重装权限上下文，规则立即生效。 }
function TRuntimeBridge.PermissionsAccept(AIndex: Integer;
  out ANote: string): Boolean;
var
  LProjectPath, LHome: string;
  LAccepts, LNext: TProjectRuleAcceptArray;
  LProjRules, LEff, LNeed: TPermRuleArray;
  LWant: TStringArray;
  LBadLine, I, LAddedN, LFailedN: Integer;
  LOk: Boolean;
begin
  Result := False;
  ANote := '';
  LProjectPath := code888.workspace.permission.ProjectConfigPath;
  if LProjectPath = '' then
  begin
    ANote := 'permissions: no project config layer';
    Exit;
  end;
  LHome := code888.session.Code888Home;
  LAccepts := nil;
  { R-B57：必须用三态读盘。文件存在但坏了（一处坏字节即可）时，二态版
    返回 False + 空表，而写盘路径会拿这个空表去 Save——把用户全部授权
    **静默抹掉**。实测：文件有效内容后跟一段垃圾 → revoke all 回执
    `revoked 0 project rule(s)`，磁盘变成 accept:[]，2 条有效授权消失。
    这里直接拒绝写，并如实回执。 }
  if code888.workspace.permission.accepts.ProjectAcceptsLoadOutcomeOf(
    LHome, LAccepts) = code888.workspace.permission.accepts.palCorrupt then
  begin
    ANote := 'permissions: project-accepts.json is unreadable; ' +
      'refusing to modify (fix or delete the file)';
    Exit;
  end;
  { 待接受清单 = 项目层规则里尚未接受的 allow。项目层原文从 config 层读；
    TUI 侧没有 config 句柄，故由 cluster 的最近一次快照提供。 }
  LNeed := FRuntime.Assembly.PendingProjectRules;
  if System.Length(LNeed) = 0 then
  begin
    ANote := 'permissions: no pending project rules';
    Result := True;
    Exit;
  end;
  if AIndex = 0 then
  begin
    ANote := 'project wants to widen:';
    for I := 0 to High(LNeed) do
      ANote := ANote + ' [' + IntToStr(I + 1) + '] ' +
        code888.workspace.permission.ProjectRuleAcceptText(LNeed[I]);
    ANote := ANote + ' | /permissions accept <n|all>';
    Result := True;
    Exit;
  end;
  LNext := Copy(LAccepts, 0, System.Length(LAccepts));
  if AIndex = -1 then
  begin
    { R-B56：按**实际新增**条数回执。原先无脑报 Length(LNeed)，上限已满时
      回执照说全部接受、落盘却一条没加。 }
    LWant := nil;
    for I := 0 to High(LNeed) do
    begin
      System.SetLength(LWant, System.Length(LWant) + 1);
      LWant[System.Length(LWant) - 1] :=
        code888.workspace.permission.ProjectRuleAcceptText(LNeed[I]);
    end;
    LAddedN := code888.workspace.permission.accepts.ProjectAcceptsAddMany(
      LNext, LProjectPath, LWant, LFailedN);
    if not code888.workspace.permission.accepts.ProjectAcceptsSave(LHome,
      LNext) then
    begin
      ANote := 'permissions: accept save failed';
      Exit;
    end;
    { R-B57：一条都没接受时不能写「accepted 0 条」——那读起来像成功。
      必须让用户一眼看出「什么都没生效」。 }
    if LAddedN = 0 then
      ANote := 'permissions: nothing accepted (' + IntToStr(LFailedN) +
        ' rejected: accept list is full)'
    else
    begin
      ANote := 'permissions: accepted ' + IntToStr(LAddedN) +
        ' project rule(s)';
      if LFailedN > 0 then
        ANote := ANote + ' (' + IntToStr(LFailedN) +
          ' rejected: accept list is full)';
    end;
    { R-B52：接受后重算待接受（否则常驻提示仍报旧条数）。 }
    FRuntime.Assembly.RefreshPendingProjectRules(FConfig);
    Result := True;
    Exit;
  end;
  if (AIndex < 1) or (AIndex > System.Length(LNeed)) then
  begin
    ANote := 'permissions: no pending rule #' + IntToStr(AIndex);
    Exit;
  end;
  { R-B56：单条也要看返回值——上限已满时原先照样报「accepted X」。 }
  if not code888.workspace.permission.accepts.ProjectAcceptsAdd(LNext,
    LProjectPath,
    code888.workspace.permission.ProjectRuleAcceptText(LNeed[AIndex - 1]))
  then
  begin
    { 重复（已接受过）= 无变化，不是错误；越限才是真的没写。 }
    if code888.workspace.permission.accepts.ProjectAcceptsHas(LNext,
      LProjectPath,
      code888.workspace.permission.ProjectRuleAcceptText(LNeed[AIndex - 1]))
    then
      ANote := 'permissions: already accepted'
    else
      ANote := 'permissions: accept list is full';
    Result := True;
    Exit;
  end;
  if not code888.workspace.permission.accepts.ProjectAcceptsSave(LHome, LNext)
  then
  begin
    ANote := 'permissions: accept save failed';
    Exit;
  end;
  ANote := 'permissions: accepted ' +
    code888.workspace.permission.ProjectRuleAcceptText(LNeed[AIndex - 1]);
  { R-B52：接受后重算待接受（否则常驻提示仍报旧条数）。 }
  FRuntime.Assembly.RefreshPendingProjectRules(FConfig);
  Result := True;
end;

{ R-B52：撤销项目层已接受规则（AIndex=0 列出 / -1 全部 / n 第 n 条）。 }
function TRuntimeBridge.PermissionsRevoke(AIndex: Integer;
  out ANote: string): Boolean;
var
  LProjectPath, LHome: string;
  LAccepts, LNext: TProjectRuleAcceptArray;
  LList: TStringArray;
  I, LRemovedN: Integer;
begin
  Result := False;
  ANote := '';
  LProjectPath := code888.workspace.permission.ProjectConfigPath;
  if LProjectPath = '' then
  begin
    ANote := 'permissions: no project config layer';
    Exit;
  end;
  LHome := code888.session.Code888Home;
  LAccepts := nil;
  { R-B57：必须用三态读盘。文件存在但坏了（一处坏字节即可）时，二态版
    返回 False + 空表，而写盘路径会拿这个空表去 Save——把用户全部授权
    **静默抹掉**。实测：文件有效内容后跟一段垃圾 → revoke all 回执
    `revoked 0 project rule(s)`，磁盘变成 accept:[]，2 条有效授权消失。
    这里直接拒绝写，并如实回执。 }
  if code888.workspace.permission.accepts.ProjectAcceptsLoadOutcomeOf(
    LHome, LAccepts) = code888.workspace.permission.accepts.palCorrupt then
  begin
    ANote := 'permissions: project-accepts.json is unreadable; ' +
      'refusing to modify (fix or delete the file)';
    Exit;
  end;
  LList := code888.workspace.permission.accepts.ProjectAcceptsListFor(LAccepts,
    LProjectPath);
  if AIndex = 0 then
  begin
    if System.Length(LList) = 0 then
    begin
      ANote := 'permissions: no accepted project rules';
      Result := True;
      Exit;
    end;
    ANote := 'accepted project rules:';
    for I := 0 to High(LList) do
      ANote := ANote + ' [' + IntToStr(I + 1) + '] ' + LList[I];
    ANote := ANote + ' | /permissions revoke <n|all>';
    Result := True;
    Exit;
  end;
  LNext := Copy(LAccepts, 0, System.Length(LAccepts));
  if AIndex = -1 then
  begin
    { R-B57：按**实际删到**的条数回执。原先报 Length(LList)，不看 Remove
      的返回值——ListFor 不去重（手改文件可造出重复条目），重复项第二次
      起删不到，报的条数就会大于实际。这里的回执必须与磁盘一致。 }
    LRemovedN := 0;
    for I := 0 to High(LList) do
      if code888.workspace.permission.accepts.ProjectAcceptsRemove(LNext,
        LProjectPath, LList[I]) then
        Inc(LRemovedN);
    if not code888.workspace.permission.accepts.ProjectAcceptsSave(LHome,
      LNext) then
    begin
      ANote := 'permissions: revoke save failed';
      Exit;
    end;
    ANote := 'permissions: revoked ' + IntToStr(LRemovedN) +
      ' project rule(s)';
    { R-B52：撤销后重算待接受（撤销就该让规则回到「待接受」或消失）。 }
    FRuntime.Assembly.RefreshPendingProjectRules(FConfig);
    Result := True;
    Exit;
  end;
  if (AIndex < 1) or (AIndex > System.Length(LList)) then
  begin
    ANote := 'permissions: no accepted rule #' + IntToStr(AIndex);
    Exit;
  end;
  if not code888.workspace.permission.accepts.ProjectAcceptsRemove(LNext,
    LProjectPath, LList[AIndex - 1]) then
  begin
    { 删不到 = 这条已不在表里（并发或文件被改）。如实回执，不假报成功。 }
    ANote := 'permissions: rule already gone';
    Result := True;
    Exit;
  end;
  if not code888.workspace.permission.accepts.ProjectAcceptsSave(LHome, LNext)
  then
  begin
    ANote := 'permissions: revoke save failed';
    Exit;
  end;
  ANote := 'permissions: revoked ' + LList[AIndex - 1];
  FRuntime.Assembly.RefreshPendingProjectRules(FConfig);
  Result := True;
end;

{ R-B42：远端全清后的本地镜像（清 always、留精确键）。
  R-B57：把失败如实交给调用方——远端已清而本地镜像失败时，本地仍留着
  已撤销的 always 授权（正是 R-B42 要防的「复活」），回执不能假装成功。 }
function TRuntimeBridge.ClearPermissions: Boolean;
begin
  Result := MirrorPermissions([]);
end;

function TRuntimeBridge.BreakpointCapped(out ACapped: Boolean): Boolean;
begin
  { 本地窄口恒不灰（桥直连本地 runtime；daemon cap 回执面另见
    server CONTRACT §9.5，TUI 本地泵不直取引擎面）。 }
  ACapped := False;
  Result := True;
end;

{ P2-6 jobs 宿主节拍泵实现（见类注）：FRuntime.Jobs.Tick 薄转发；
  时间戳与 runtime.NowTs 同源（nextpas.core.time 门面）；
  收割>0 即 SetMirror（镜像刷新与落轨同 tick，下拍即见）；
  全程不抛（UI tick 永不因后台泵崩）。 }
function TRuntimeBridge.JobsTick: Integer;
var
  LNow: string;
  LRun: TRuntime;
  LSess: TSession;
begin
  Result := 0;
  { T-24：MCP 生命周期每拍推进（无会话也跑；异常不拖垮 UI tick）。 }
  try
    OpsMcpTick(GetMcpStore, Int64(GetTickCount64));
  except
  end;
  FLock.Acquire;
  try
    LRun := FRuntime;
    LSess := FSession;
  finally
    FLock.Release;
  end;
  if (LRun = nil) or (LSess = nil) then
    Exit;
  try
    LNow := FormatDateTime('%Y-%m-%dT%H:%M:%S', DateTimeNow);
    Result := LRun.Jobs.Tick(LSess, LNow);
    if Result > 0 then
      SetMirror;
  except
    on E: Exception do
      Result := 0;
  end;
end;

{ E2-T1 读面（IWorkspacePort 窄口追加，签名照 port.pas §E1.2）：桥只报事实
  （状态 + 探测位 + 诊断 note），裁决在 feature 域 EditorOpenVerdictOf。
  顺序 = 缺失/目录 → size → 读入：超帽只回实测 size、不进内存；读段经
  core fs.TryReadFileText（内含尺寸复检）；任何异常形状收敛 tfrIoError；
  全程不抛。 }
function TRuntimeBridge.ReadFileText(const APath: string; ACap: Int64;
  out AText: string; out AByteLen: Int64; out AHasNul, AValidUtf8: Boolean;
  out ANote: string): TuiFileReadStatus;
var
  LInfo: TFileInfo;
  LBytes: TBytes;
begin
  { 五 out 先取安全缺省（空文本视作无 NUL 的合法 UTF-8）：任何早退分支都留
    可判读的回包形状。 }
  AText := '';
  AByteLen := 0;
  AHasNul := False;
  AValidUtf8 := True;
  ANote := '';
  Result := tfrIoError;
  try
    if (APath = '') or (not Exists(APath)) or (not IsFile(APath)) then
    begin
      { 目录与缺失同拒（不读盘）；符号链接经 Stat 跟随由 IsFile 归类。 }
      ANote := 'not found: ' + APath;
      Exit(tfrNotFound);
    end;
    LInfo := Stat(APath);
    AByteLen := LInfo.Size;
    if LInfo.Size > ACap then
    begin
      { 超帽不读入内存（AByteLen 回实测 size；负帽走同臂）。 }
      ANote := 'size ' + IntToStr(LInfo.Size) + ' over cap ' + IntToStr(ACap);
      Exit(tfrTooLarge);
    end;
    { T4.7：读**原始盘上字节**（逐字节直读，不预转码）。core
      TryReadFileText/FsReadFileTextVerbatim 会剥 UTF-8 BOM、把 UTF-16 BOM
      转成 UTF-8、把非 UTF-8 按 Latin-1 恒等回退——那样下游
      `editor.doc.FileShapeDecode` 就拿不到真字节，无法按原编码回写。
      编码检测/转码/形状统一收敛到打开侧单源（session.editor.Open →
      FileShapeDecode），本窄口只负责把盘上字节原样交付 + 报读侧事实。 }
    LBytes := ReadFile(APath);
    AText := BytesToString(LBytes);
    AByteLen := System.Length(AText);
    if AByteLen > ACap then          { stat→read 之间增长：fail-closed 拒 }
    begin
      AText := '';
      ANote := 'size grown over cap ' + IntToStr(ACap);
      Exit(tfrTooLarge);
    end;
    FileReadFacts(AText, AHasNul, AValidUtf8);
    Result := tfrOk;
  except
    on E: Exception do
    begin
      AText := '';
      ANote := 'read error: ' + E.Message;
      Result := tfrIoError;
    end;
  end;
end;

{ E3-T7-α 文件指纹（IWorkspacePort 窄口追加）：单次 stat 回 size + mtime(ns)；
  缺失/目录/异常一律 False（不抛）。节流与「外部已变更」裁决在 loop/页面侧，
  本函数只报事实。 }
function TRuntimeBridge.StatFile(const APath: string;
  out ASize, AMTime: Int64): Boolean;
var
  LInfo: TFileInfo;
begin
  ASize := 0;
  AMTime := 0;
  Result := False;
  try
    if (APath = '') or (not Exists(APath)) then
      Exit;
    LInfo := Stat(APath);
    if LInfo.IsDir then
      Exit;
    ASize := LInfo.Size;
    AMTime := LInfo.ModTime;
    Result := True;
  except
    on E: Exception do
    begin
      ASize := 0;
      AMTime := 0;
      Result := False;
    end;
  end;
end;

{ E3-T7-α 观察适配（IWorkspacePort 窄口追加；裁决=采纳 core fs.watch，
  见 docs/tui/CONTRACT.md §E1.6）：懒建观察器 + 幂等注册；异常一律
  False/静默（不把 inotify 故障升级成编辑页故障）。 }
function TRuntimeBridge.WatchAdd(const APath: string): Boolean;
var
  I: Integer;
begin
  Result := False;
  if (APath = '') or (not Exists(APath)) then
    Exit;
  try
    for I := 0 to High(FWatchPaths) do
      if FWatchPaths[I] = APath then
        Exit(True);   { 幂等：重复 Add 会双投递（同 wd 复用），直接复用 }
    if FWatcher = nil then
      FWatcher := NewFsWatcher;
    FWatcher.Add(APath);
    SetLength(FWatchPaths, System.Length(FWatchPaths) + 1);
    FWatchPaths[System.Length(FWatchPaths) - 1] := APath;
    Result := True;
  except
    on E: Exception do
      Result := False;
  end;
end;

{ 非阻塞轮询（超时 0）：tick 每次取一条，积压由后续 tick 逐条取完；
  主类型映射保持 core 语义（Overflow > Created > Deleted > Modified）。
  空名 Other（Linux IN_IGNORED，Remove 后内核补投）不是文件变更，
  丢弃并继续取下一条，避免注销后误报。 }
function TRuntimeBridge.WatchPoll(out APath: string;
  out AKind: TTuiWatchKind): Boolean;
var
  LEv: TFsWatchEvent;
begin
  APath := '';
  AKind := twkNone;
  Result := False;
  if FWatcher = nil then
    Exit;
  try
    repeat
      Result := FWatcher.Poll(LEv, TDuration.FromMilliseconds(0));
      if not Result then
        Exit;
    until (LEv.Name <> '') or (LEv.Kind <> fwkOther);
    APath := LEv.Name;
    case LEv.Kind of
      fwkCreated: AKind := twkCreated;
      fwkDeleted: AKind := twkDeleted;
      fwkModified: AKind := twkModified;
      fwkOverflow: AKind := twkOverflow;
      fwkOther: AKind := twkOther;
    else
      AKind := twkNone;
    end;
  except
    on E: Exception do
    begin
      APath := '';
      AKind := twkNone;
      Result := False;
    end;
  end;
end;

procedure TRuntimeBridge.WatchRemove(const APath: string);
var
  I, J: Integer;
begin
  if FWatcher <> nil then
  try
    FWatcher.Remove(APath);
  except
    on E: Exception do
      ;   { 注销失败不抛：关页路径不得被子系统错误打断 }
  end;
  for I := 0 to High(FWatchPaths) do
    if FWatchPaths[I] = APath then
    begin
      for J := I to High(FWatchPaths) - 1 do
        FWatchPaths[J] := FWatchPaths[J + 1];
      SetLength(FWatchPaths, System.Length(FWatchPaths) - 1);
      Exit;
    end;
end;

{ E2-T1 写面（IRunPort 窄口追加；§31：写只经窄口）：体 = TuiFileSaveAtomic
  单源（R25：由 loop 保存作业线程调用，见该函数注释）。 }
function TRuntimeBridge.FileSave(const APath, AText: string;
  out ANote: string): Boolean;
begin
  Result := TuiFileSaveAtomic(APath, AText, ANote);
end;

{ E2-T1：编辑器命令分词（空白/制表分隔 + 双引号分组，引号不进 argv，
  逐字节对齐 core process.SplitCommandLine 语义）。core 该函数只存在于
  process.pas 实现段（未导出），桥内留最小同形实现；待 core 导出后回退
  单源（反哺队列 E2-T1-1，见报告）。 }
function BridgeSplitCommandLine(const S: string): TStringArray;
var
  I, J, Start, N: Integer;
  LInQ: Boolean;
begin
  Result := nil;
  SetLength(Result, 0);
  N := 0;
  I := 1;
  while I <= Length(S) do
  begin
    while (I <= Length(S)) and (S[I] in [' ', #9]) do
      Inc(I);
    if I > Length(S) then
      Break;
    Start := I;
    LInQ := False;
    while I <= Length(S) do
    begin
      if S[I] = '"' then
        LInQ := not LInQ
      else if (not LInQ) and (S[I] in [' ', #9]) then
        Break;
      Inc(I);
    end;
    Inc(N);
    SetLength(Result, N);
    Result[N - 1] := '';
    for J := Start to I - 1 do
      if S[J] <> '"' then
        Result[N - 1] := Result[N - 1] + S[J];
  end;
end;

{ E2-T1 外部编辑器回退（IRunPort 窄口追加；机械面，裁决在 TUI 侧
  ExternalEditDecide）：编辑器命令 $VISUAL > $EDITOR > 'vi'
  （BridgeSplitCommandLine 解析 argv，TryLookPath 解析可执行）；临时副本 0600
  （内容 = ASeedText，原文件不动，与目标同目录便于编辑器就地解析）；
  运行经 core process Command(...).Status（stdio 三流继承 = 交互式编辑器
  直连终端 + 真实退出码）；结束后只做机械探测（退出码 / 原文件 stale
  (size+mtime) / 新文超帽 / 新文含 NUL 或非 UTF-8），不做裁决；无论成败
  都删临时件；只有「无编辑器 / 种子建不出」才 False，编辑器跑了（哪怕
  非零退出）即 True；全程不抛。 }
function TRuntimeBridge.ExternalEditRun(const APath, ASeedText: string;
  ACap: Int64; out ANewText: string; out AExitCode: Integer;
  out AStale, ANewOverCap, ANewBad: Boolean; out ANote: string): Boolean;
const
  { 临时副本权限 0600：core fs 权限位是八进制字面量的十六进制书写
    （PermDefault = $1A4 = 0644），故 0600 = $180（= 6 shl 6 = 384）。 }
  kSeedPerm = TFilePermission($180);
var
  LEditor, LExe, LDir, LPattern, LTempPath: string;
  LArgv, LArgs: TStringArray;
  LBefore, LAfter: TFileInfo;
  LSeed, LTempBytes: TBytes;
  LNewNul, LNewValid: Boolean;
  LTempFile: IFile;
  LOut: TProcessOutput;
  LHad, LNow: Boolean;
  LSize, LWritten: Int64;
  LChunk: SizeUInt;
  LI: Integer;
begin
  { 安全缺省（AExitCode = -1 = 未跑）：早退分支也留可判读回包。 }
  ANewText := '';
  AExitCode := -1;
  AStale := False;
  ANewOverCap := False;
  ANewBad := False;
  ANote := '';
  Result := False;
  LTempPath := '';
  LHad := False;
  LBefore := Default(TFileInfo);
  try
    try
      { (1) 编辑器命令：空值视同未设（$VISUAL="" 不吞 $EDITOR）。 }
      if (not TryGetEnv('VISUAL', LEditor)) or (LEditor = '') then
        if (not TryGetEnv('EDITOR', LEditor)) or (LEditor = '') then
          LEditor := 'vi';
      LArgv := BridgeSplitCommandLine(LEditor);
      if Length(LArgv) = 0 then
      begin
        ANote := 'external edit: no editor';
        Exit;
      end;
      if not TryLookPath(LArgv[0], LExe) then
      begin
        ANote := 'external edit: editor not found: ' + LArgv[0];
        Exit;
      end;

      { (2) 原文件前像（stale 判据 = 在席性 + size + mtime；缺席即缺席态）。 }
      LHad := Exists(APath);
      if LHad then
        LBefore := Stat(APath);

      { (3) 临时副本 0600：TempFile 同目录 O_EXCL 取唯一名（它按 PermDefault
          建，故先 chmod 收紧再写内容——种子落盘前已是 0600）；原文件零触碰。 }
      LDir := FsPathDir(APath);
      if LDir = '' then
        LDir := GetTempDir;
      LPattern := '.code888-edit-' + FsPathBase(APath) + '.';
      LTempFile := TempFile(LDir, LPattern);
      LTempPath := LTempFile.Name;
      Chmod(LTempPath, kSeedPerm);
      LSeed := StringToBytes(ASeedText);
      LWritten := 0;
      while LWritten < Int64(Length(LSeed)) do
      begin
        LChunk := LTempFile.Write(LSeed[Integer(LWritten)],
          SizeUInt(Length(LSeed)) - SizeUInt(LWritten));
        if LChunk = 0 then
        begin
          ANote := 'external edit: seed write failed';
          Exit;
        end;
        Inc(LWritten, Int64(LChunk));
      end;
      LTempFile.Sync;
      LTempFile.Close;
      LTempFile := nil;

      { (4) 运行：argv = 编辑器自带参数 + 临时件路径。stdio 三流显式 stInherit
          （core 默认即继承）：交互式编辑器直连终端，挂起/恢复归调用方；
          Status 只等退出不抓输出 → 拿真实退出码（psExited=退出码 /
          psSignaled=信号号，均为可判事实）。 }
      SetLength(LArgs, Length(LArgv));
      for LI := 1 to Length(LArgv) - 1 do
        LArgs[LI - 1] := LArgv[LI];
      LArgs[Length(LArgv) - 1] := LTempPath;
      LOut := Command(LExe).Args(LArgs).Stdin(stInherit).Stdout(stInherit)
        .Stderr(stInherit).Status;
      AExitCode := LOut.ExitCode;
      ANote := 'external edit: editor exit ' + IntToStr(AExitCode);
      { 编辑器跑了即「可执行」（非零退出属裁决素材，不是执行失败）。 }
      Result := True;

      { (5) 机械探测（不做裁决）。 }
      LNow := Exists(APath);
      if LHad <> LNow then
        AStale := True
      else if LNow then
      begin
        LAfter := Stat(APath);
        AStale := (LAfter.Size <> LBefore.Size) or
          (LAfter.ModTime <> LBefore.ModTime);
      end;
      if not Exists(LTempPath) then
        ANote := ANote + '; temp copy gone'
      else
      begin
        LSize := FileSize(LTempPath);
        if LSize > ACap then
        begin
          { 超帽不读入内存：ANewText 置空 + 旗标置位（裁决侧只认旗标）。 }
          ANewOverCap := True;
          ANote := ANote + '; new text over cap';
        end
        else
        begin
          { T4.7：与打开读面同口径——原始字节直读 + FileReadFacts（UTF-16
            BOM 感知）。ANewBad 只认 binary；编码检测/转码交 ApplyExternal →
            FileShapeDecode 单源，避免在这里用 UTF-8 校验误拒 GBK/Latin-1。 }
          LTempBytes := ReadFile(LTempPath);
          ANewText := BytesToString(LTempBytes);
          LNewNul := False;
          if System.Length(ANewText) > ACap then
            ANewOverCap := True
          else
            FileReadFacts(ANewText, LNewNul, LNewValid);
          ANewBad := LNewNul;
        end
      end;
    except
      on E: Exception do
      begin
        { 失败形状收敛（不抛）：编辑器已跑则保 True（探测缺口只入 note）。 }
        if Result then
          ANote := ANote + '; probe: ' + E.Message
        else
          ANote := 'external edit: ' + E.Message;
      end;
    end;
  finally
    { 无论成败都删临时件（原文件从未改名/删除）。 }
    if LTempPath <> '' then
      DeleteFile(LTempPath);
  end;
end;

end.