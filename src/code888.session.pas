unit code888.session;
{**
 * session — 消息轨 / Budget / 快照 / Event 落盘（D19 / D21）。
 * IO 只经 nextpas.core.fs；字符串/环境经 nextpas.core.*。
 * 禁止 uses FPC SysUtils / Classes。
 *
 * 治理备注（过渡态，ROADMAP 多根弧线收口后物理拆分）：
 *   当前单文件承载三职责分节（仅注释分节，零耦合）：
 *   §1 TSession 消息轨/Budget/绑定/持久/Event 重放 —— L2 核心会话（纯数据层）
 *   §2 Capture/Apply/Discard 变更随迁 —— L3 git 域纯函数（无状态，仅 IGitManager，零持有 TSession）
 *   §3 TProjectRegistry 目录登记 —— L3 项目身份聚合（构建后只读，独立 SwissTable 去重）
 *   节间隔离：§1 经 FMu 独立锁/事件轨隔离；§2/§3 不触 FMessages/FEvents/FBudget，
 *   仅共享 EncodeWorkspaceKey/Path* 纯函数。四件套契约已对齐分节边界，
 *   预留拆分：code888.session.core / .migration / .project（interface/type/const/impl）。
 *   硬约束“只改 target 内相关文件”期内以分节+锁隔离过渡，下一 Phase 物理拆分。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.encoding,
  nextpas.core.fs,
  nextpas.core.git,
  nextpas.core.git.base,
  nextpas.core.git.intf,
  nextpas.core.json,
  nextpas.core.json.builder,
  nextpas.core.json.value,
  nextpas.core.platform.env,
  nextpas.core.sync,
  nextpas.core.text.builder,
  nextpas.core.text.conv,
  nextpas.core.text.view,
  nextpas.core.time,
  code888.protocol,
  code888.version;

type
  { 会话生命周期（session 视角；runtime AgentState 另算） }
  TSessionLife = (
    slIdle,
    slActive,
    slSuspended,
    slCompacting,
    slTerminated
  );

  ESessionError = class(ECore);
  EBudgetExhausted = class(ESessionError)
  private
    FRemainingTokens: Int64;
    FRemainingTools: Int64;
  public
    constructor CreateEx(const AMsg: string; ATokens, ATools: Int64);
    property RemainingTokens: Int64 read FRemainingTokens;
    property RemainingTools: Int64 read FRemainingTools;
  end;
  ESessionOpFailed = class(ESessionError)
  private
    FRecovery: string;
  public
    constructor CreateEx(const AMsg, ARecovery: string);
    property RecoveryHint: string read FRecovery;
  end;
  ESessionNotFound = class(ESessionError);
  ESessionCorrupt = class(ESessionError)
  private
    FLineNo: Integer;
  public
    constructor CreateAtLine(const AMsg: string; ALineNo: Integer);
    property LineNo: Integer read FLineNo;
  end;

  { session 内 Budget（与 protocol.TBudget 字段对齐，加预留） }
  TSessionBudget = record
    TokensLimit: Int64;
    ToolsLimit: Int64;
    TokensUsed: Int64;
    ToolsUsed: Int64;
    TokensReserved: Int64;
    ToolsReserved: Int64;
  end;

  TSessionMeta = record
    Id: string;
    WorkspaceKey: string;
    Root: string;
    Title: string;
    EventCount: Integer;
    MessageCount: Integer;
    UpdatedAt: string;
    Hidden: Boolean; { 对标 grok is_hidden：列表默认过滤 }
    { D19 绑定缓存：最新 worktree 绑定（events 重放为 truth，此字段仅
      列表/FindRecent 快速带出；LoadSession 以 events 为准、meta 兜底） }
    BoundWorktreeId: string;
    { M7×D19 刀 4：执行上下文固化——上次装配的权限档位 + 沙箱档位
      （meta 键；events 无此事件流，Load 直接读回；旧 meta 无键 → 空=无记录，
      恢复时不校验、不打扰。对照 grok resume.rs 身份固化语义） }
    SandboxProfile: string;
    SandboxMode: string;
    { M12 §4.2 刀 18（fork 定案落定）：fork 父会话 id（meta 键；§6.2 候选
      字段落定；非 fork 会话缺键 → 空。events 复制保留原 id/ts 可审计，
      parent 键溯源 fork 关系） }
    ParentSessionId: string;
    { K91：项目身份懒回填（多根模型 docs/plans/multi-root-migration.md）——
      解析方（桥/装配层持 IGitManager）在触碰时回填；旧档无键 → 空 }
    ProjectId: string;
  end;

  TSessionMetaArray = array of TSessionMeta;

  TSessionSnapshot = record
    Id: string;
    Messages: array of TMessage;
    Budget: TSessionBudget;
    State: string;
    Root: string;
    MessageCount: Integer;
    EventCount: Integer;
    Life: TSessionLife;
    BoundWorktreeId: string;
    { K83：重试瞬态提示（runtime 投影填充；''=无——快照派生态，
      UI 状态行前插呈现；opencode retry-status 锚） }
    RetryNote: string;
    { K88：倒计时窗口长度 ms（设置时值；UI 侧单调钟自持衰减——
      重试窗口无快照推送，快照仅携带初始窗长，免跨钟基对齐） }
    RetryRemainMs: Int64;
  end;

  TSession = class
  private
    FId: string;
    FRoot: string;
    FWorkspaceKey: string;
    FTitle: string;
    FPersistDir: string;
    FPersist: Boolean;
    FMessages: array of TMessage;
    FEvents: array of TEvent;
    FBudget: TSessionBudget;
    FLife: TSessionLife;
    FBoundWorktreeId: string;
    FSandboxProfile: string;
    FSandboxMode: string;
    FParentSessionId: string;
    { K91：项目身份（懒回填——解析方触碰时写入；未解析恒空） }
    FProjectId: string;
    FSeq: Integer;
    FHidden: Boolean;
    { P4: 持久 append 句柄 + 攒批 fsync——消除每个事件 Open/Sync/Close 与每事件 fsync }
    FEventFile: IFile;
    FSyncPending: Integer;
    { K87：meta 变更面串行锁（RecursiveMutex——AppendEvent→SaveMeta 嵌套）。
      turn 线程每事件 SaveMeta 与 UI 线程改名 SetTitleValue 同文件竞态的
      清偿；锁内 SaveMeta 读全字段 → 末写者全量快照语义。读者侧维持既有
      容忍纪律（快照读不持锁，与刀 87 前一致） }
    FMu: INativeMutex;
    function EventsPath: string;
    function MetaPath: string;
    procedure EnsurePersistDir;
    procedure EnsureEventFile;
    procedure PersistEventLine(const Ev: TEvent);
    procedure RequireWritable(const Op: string);
    function NowTs: string;
    function CloneMessage(const M: TMessage): TMessage;
    procedure SetTitleValue(const ATitle: string);
    procedure SetHiddenValue(AHidden: Boolean);
    procedure EmitWorkspaceChanged(const AOp, AWorktreeId: string);
  public
    constructor Create(const AId: string; const ARoot: string = '');
    destructor Destroy; override;

    property Id: string read FId;
    property Root: string read FRoot write FRoot;
    property WorkspaceKey: string read FWorkspaceKey write FWorkspaceKey;
    property Title: string read FTitle write SetTitleValue;
    { K91：项目归属（''=未回填/全局桶） }
    property ProjectId: string read FProjectId;
    { K91：项目身份懒回填出口——解析方（持 IGitManager 的装配层）触碰时
      写入并落盘；幂等同值零写；K87 锁内变更+SaveMeta（meta 变更面第八入口） }
    procedure SetProjectId(const AProjectId: string);
    { K92：Moved 审计事件（事件轨完整性纪律同 workspace_changed）——
      MoveSession 重键后调用；RequireWritable 拒 terminated/compact。
      AWithChanges：变更随迁事实入审计（K100 Q2——可选字段仅真时写，
      旧档缺省即 false，读侧宽容） }
    procedure RecordMoved(const AFromKey, ADstRoot: string;
      AWithChanges: Boolean = False);
    property Hidden: Boolean read FHidden write SetHiddenValue;
    property PersistDir: string read FPersistDir;
    property PersistEnabled: Boolean read FPersist;
    property Life: TSessionLife read FLife;
    property BoundWorktreeId: string read FBoundWorktreeId;
    property ParentSessionId: string read FParentSessionId write FParentSessionId;
    { M7×D19 刀 4：执行上下文记录（上次装配的权限/沙箱档位；Load 从 meta 读回，
      装配点 RecordExecContext 刷新）。记录为字符串档位名（'' = 从未记录） }
    property SandboxProfile: string read FSandboxProfile;
    property SandboxMode: string read FSandboxMode;
    property Budget: TSessionBudget read FBudget;

    procedure EnablePersist(const AHome, AWorkspaceKey: string);
    procedure DisablePersist;
    { P4: 显式落盘点——flush 攒批事件 + 同步 meta（turn 结束 / Cancel / Destroy 前） }
    procedure FlushPersist;

    procedure AppendMessage(const Msg: TMessage);
    procedure AppendEvent(const Ev: TEvent);
    { 原子：消息轨 + message_appended Event（防只写一侧） }
    procedure RecordMessage(const Msg: TMessage; const ASource: string = 'session');
    function MessageCount: Integer;
    function EventCount: Integer;
    function GetMessage(Index: Integer): TMessage;
    function GetEvent(Index: Integer): TEvent;
    function SnapshotOf(const StateName: string): TSessionSnapshot;
    function NextId(const Prefix: string): string;

    { Budget }
    procedure InitBudget(ATokensLimit, AToolsLimit: Int64);
    function BudgetRemainingTokens: Int64;
    function BudgetRemainingTools: Int64;
    function BudgetIsExhausted: Boolean;
    procedure BudgetReserve(ATokens, ATools: Int64);
    procedure BudgetCommitReserved;
    procedure BudgetAtomicRelease;
    procedure BudgetDeduct(ATokens, ATools: Int64);

    { 绑定（逻辑 id；不持有物理树） }
    procedure BindWorktree(const AWorktreeId: string);
    procedure UnbindWorktree;

    { M7×D19 刀 4：记录执行上下文（权限/沙箱档位名；装配点每次装配后刷新 →
      meta 固化；Load 读回供恢复对比。值变才写盘，非持久会话静默） }
    procedure RecordExecContext(const AProfile, AMode: string);

    { 显式 Meta 压缩：截断消息轨并写 meta_compacted Event }
    procedure Compact(AKeepLast: Integer);

    procedure Terminate;
    function LoadEventsFromDisk: Integer;
    procedure RebuildMessagesFromEvents;
    procedure ApplyLifeFromEvents;
    procedure ApplyBindFromEvents;
    procedure SaveMeta;
  end;

function Code888Home: string;
function EncodeWorkspaceKey(const LogicalRoot: string): string;
function SessionPersistPath(const AHome, AWorkspaceKey, ASessionId: string): string;
function SessionLifeToStr(L: TSessionLife): string;

{ ── K90：项目身份两级解析（L3 git 域寄宿，零耦合 TSession；多根模型地基 docs/plans/multi-root-migration.md）──
   目标归属 code888.session.project（过渡期寄宿本单元，便于单文件治理约束下保持调用方零改动） ── }

type
  { ProjectKey=git 仓身份键（''=全局桶——非 git 目录，现状单根行为兼容）；
    DirectoryKey=物理根键（现 WorkspaceKey 语义，恒有值）；
    IdentityRoot=项目身份根物理路径（主仓根；非 git=''）。K95 起 linked
    worktree 的 ProjectKey/IdentityRoot 经 common dir 归一到主仓 }
  TProjectResolution = record
    ProjectKey: string;
    DirectoryKey: string;
    IdentityRoot: string;
  end;

{ ARoot 起 git 发现命中仓根 → ProjectKey=Encode(身份根)（opencode「项目=
  git 仓」锚）；linked worktree（'.git' 为文件指向 <主仓>/.git/worktrees/
  <name>）经 common dir 归一到主仓根（K95/R3 清偿）；submodule 等其他
  gitfile 布局不归一（诚实语义不猜测）；未命中/空根/AMgr=nil → 全局桶。
  AMgr 注入式——门测以真实临时仓直测 }
function ResolveProjectKeys(const AMgr: IGitManager;
  const ARoot: string): TProjectResolution;

{ ── K98：变更随迁三段式（L3 git 域纯函数寄宿，零持有 TSession；capture→apply→discard，
    docs/plans/git-change-migration.md；opencode Git.change 同构；目标 code888.session.migration）── }

type
  { capture 快照：patch 文本 + 路径清单。discard 按清单而非重扫——只清
    capture 时点已知文件（迁移窗口期新出现的 untracked 不误删） }
  TChangeSnapshot = record
    Patch: string;                 { '' = 无未提交变更（纯位置迁移） }
    TrackedPaths: TStringArray;    { 仓相对路径（CheckoutPaths 恢复用） }
    UntrackedPaths: TStringArray;  { 仓相对路径（fs 删除用） }
  end;

{ capture：ADir 未提交变更为 unified patch。非 git 目录 / untracked 含 NUL
  → ESessionOpFailed（Recovery=capture/capture-binary 分型）；空变更 →
  Patch='' 零异常。scope=ADir 相对仓根路径（仓根本身='.'→全仓不过滤）。
  k101：tracked patch 文本单源 libgit2 打印机（WorkdirPatchText，
  SHOW_BINARY）——二进制 delta 以 "GIT binary patch" literal 段表达可回写，
  K98 的 hunks-空即拒面随手工拼装一并退役；untracked 二进制仍拒 }
function CaptureChangeSnapshot(const AMgr: IGitManager;
  const ADir: string): TChangeSnapshot;

{ apply：d 守卫——snapshot 触及路径在目标侧有任何未提交状态即拒
  (destination dirty，消「覆盖目标未提交修改」冲突域)；patch 应用失败
  → ESessionOpFailed(apply)。空快照零操作 }
procedure ApplyChangeSnapshot(const AMgr: IGitManager;
  const ADir: string; const ASnap: TChangeSnapshot);

{ discard：tracked 经 CheckoutPaths('HEAD') 强制恢复；untracked 按 fs 直删。
  checkout 失败 → ESessionOpFailed(discard)——调用方语义：move 已成、
  事后警告不回滚（opencode ResetSourceChangesError 同构）。空清单零操作 }
procedure DiscardChangeSnapshot(const AMgr: IGitManager;
  const ADir: string; const ASnap: TChangeSnapshot);

{ ── §3 ProjectRegistry：目录登记表（L3 聚合面，独立职责，见文件头分节） ──
  K91：目录登记表——K90 解析的聚合面（opencode ProjectDirectories 锚：
  list/contains 挂项目身份下）。构建期解析+去重；构建后只读=天然线程
  安全。config 装配接线在消费刀（K92 move / K93 picker）落，本类只收
  候选根数组；目标 code888.session.project，与 TSession 零字段共享 }
type
  { 单元级：登记条目（项目键 × 目录键） }
  TProjectDirPair = record
    ProjectKey: string;
    DirectoryKey: string;
  end;

  TProjectRegistry = class
  private
    FPairs: array of TProjectDirPair;
    function IndexOfPair(const AProjectKey, ADirectoryKey: string): Integer;
  public
    constructor Create(const AMgr: IGitManager; const ARoots: TStringArray);
    { 同项目跨目录成员判定（move 守卫的目标域合法性依据） }
    function Contains(const AProjectKey, ADirectoryKey: string): Boolean;
    { 项目内目录键集（首见序；picker 跨根呈现数据源） }
    function ListDirectories(const AProjectKey: string): TStringArray;
    { 登记表中全部项目键（首见序；''=全局桶） }
    function ProjectKeys: TStringArray;
    function EntryCount: Integer;
  end;

{ K100：随迁编排结果三态。smoMoved=全成；smoMovedSourceDirty=会话已迁+
  变更已落目标但源清理失败（残留如实保留，UI 必须提示——opencode
  ResetSourceChangesError 事后警告同构）；smoFailed=move 守卫拒（零扰动）。
  capture/apply 失败仍走异常（ESessionOpFailed 分型），不入枚举 }
type
  TSessionMoveOutcome = (smoMoved, smoMovedSourceDirty, smoFailed);

{ K92：move 域操作门面（过渡期寄宿 session 单元，目标 code888.workspace.move；opencode MoveSession 锚：
  DestinationProjectMismatch 拒跨项目 + Moved 审计事件）。门面收敛点：本单元仅导出
  MoveSession/MoveSessionWithChanges 二入口，余为 L3 纯函数寄宿；后续迁至 workspace.move 后
  本单元保留转发薄封装以保兼容。守卫链：空参 False / 同键幂等 True / 注册表同项目判定 /
  源桶缺失 False / 目标碰撞 False。重键=目录 Rename 原子改写（同文件系统）+ meta Root/
  WorkspaceKey 换新（经 Load→字段赋值→RecordMoved→SaveMeta 单咽喉）。
  绑定中拒绝在桥层接线（K93）——域操作保持无绑定概念 }
function MoveSession(const AHome: string; const ARegistry: TProjectRegistry;
  const ASrcWorkspaceKey, ASessionId, ADstRoot: string;
  AWithChanges: Boolean = False): Boolean;

{ K99：move + 变更随迁编排门面（过渡期寄宿，目标 workspace.move 编排层；opencode move-session.ts 五步同构）：
  capture(源)→apply(目标)→MoveSession(守卫+重键+Moved)→discard(源)。
  同根幂等（src/dst 同物理路径）→ 跳过三段直走纯 move；capture/apply 失败
  → 中止且源零扰动；move 守卫拒 → 目标侧精确回滚（d 守卫下目标 clean=
  discard 即还原）。discard 源失败不回滚已成 move，但 K100 起以第二次
  capture 复检残留 → smoMovedSourceDirty 如实投影（对 git 面 raise 与
  fs 面 DeleteFile 静默 False 同等诚实），不再吞成假成功。
  AGit=nil 或非 git → ESessionOpFailed 分型 }
function MoveSessionWithChanges(const AHome: string;
  const ARegistry: TProjectRegistry; const AGit: IGitManager;
  const ASrcWorkspaceKey, ASessionId, ADstRoot, ASrcDir: string): TSessionMoveOutcome;

{ id 路径安全：拒空、/ \ .. 与控制字符 }
function IsValidSessionId(const AId: string): Boolean;
procedure RequireValidSessionId(const AId, ACtx: string);

{ 工厂 / 列表（D19） }
function LoadSession(const AHome, AWorkspaceKey, ASessionId: string): TSession;
{ M12 §4.2 刀 18: fork——复制父 events.jsonl 到 beforeMessageId（含）为新会话。
  语义：新会话 = 父历史到分支点为止的独立副本（D19 单一 Event 真源 + 物理复制，
  会话完全独立，父继续演进不影响子）；meta.parent_session_id 记父 id；
  分支点不存在 → ESessionOpFailed（server 层映射 -32602）。 }
function ForkSession(const AHome, ASourceId, ABeforeMessageId: string): TSession;
{ 跨 workspace-key 扫描；同 id 多桶时取 updated_at 最新 }
function LoadSessionById(const AHome, ASessionId: string): TSession;
{ AIncludeHidden=False 时过滤 meta.hidden（对标 grok list 跳过 hidden） }
function ListSessions(const AHome, AWorkspaceKey: string;
  AIncludeHidden: Boolean = False): TSessionMetaArray;
{ 对标 grok list_sessions_recent：排序后截断前 ALimit 条；ALimit<=0 等同全量 }
function ListSessionsRecent(const AHome, AWorkspaceKey: string;
  ALimit: Integer; AIncludeHidden: Boolean = False): TSessionMetaArray;
{ UpdatedAt（ISO 串）降序原位排序——K94 桥跨桶聚合合并后复用单源 }
procedure SortSessionsByUpdatedDesc(var Arr: TSessionMetaArray);
function FindRecentSessionId(const AHome, AWorkspaceKey: string): string;
function CreatePersistedSession(const AHome, ARoot, AId: string): TSession;
{ D23 -s：workspace-key 下有则 Load，无则 Create（不跨桶瞎扫） }
function SessionExists(const AHome, AWorkspaceKey, ASessionId: string): Boolean;
function OpenOrCreateSession(const AHome, ARoot, ASessionId: string): TSession;
{ 可排序新 id：s- + ISO 紧凑时 + tick 后缀（非 UUIDv7，够 Phase 唯一） }
function NewSessionId: string;
{ 硬删会话目录（不删 worktree 物理树）；不存在 → False }
function DeleteSession(const AHome, AWorkspaceKey, ASessionId: string): Boolean;
function EmptySessionBudget: TSessionBudget;
function MetaToJSON(const M: TSessionMeta): string;
function TryMetaFromJSON(const Json: string; out M: TSessionMeta; out Err: string): Boolean;
{ 只读 meta，不重放 events（列表/探针） }
function TryPeekSessionMeta(const AHome, AWorkspaceKey, ASessionId: string;
  out M: TSessionMeta; out Err: string): Boolean;
{ K84：会话重命名磁盘路径（非绑定会话；当前绑定会话经桥分流走
  runtime 出口）——meta title 原子改写。空 title 拒（不产生空题会话）；
  同名幂等成功；不动 UpdatedAt（修改标题≠新活动，时间分组不跳动） }
function RenameSession(const AHome, AWorkspaceKey, ASessionId,
  ANewTitle: string): Boolean;
{ 磁盘 events.jsonl 非空行数（不解析；探针） }
function CountEventLinesOnDisk(const AHome, AWorkspaceKey, ASessionId: string): Integer;
{ P4: 磁盘事件是否多于已加载（meta event_count 判定，小文件；meta 缺失回退行数） }
function DiskHasMoreEvents(const AHome, AWorkspaceKey, ASessionId: string;
  ALoaded: Integer): Boolean;

implementation

uses
  nextpas.core.collections.hashmap.swiss.str;

const
  { P4: 事件攒批 fsync 阈值——每 EventSyncBatch 条才落盘一次（Reduce fsync 频次） }
  EventSyncBatch = CODE888_EVENT_SYNC_BATCH;

constructor EBudgetExhausted.CreateEx(const AMsg: string; ATokens, ATools: Int64);
begin
  inherited Create(AMsg);
  FRemainingTokens := ATokens;
  FRemainingTools := ATools;
end;

constructor ESessionOpFailed.CreateEx(const AMsg, ARecovery: string);
begin
  inherited Create(AMsg);
  FRecovery := ARecovery;
end;

constructor ESessionCorrupt.CreateAtLine(const AMsg: string; ALineNo: Integer);
begin
  inherited Create(AMsg + ' (line ' + IntToStr(ALineNo) + ')');
  FLineNo := ALineNo;
end;

function EmptySessionBudget: TSessionBudget;
begin
  Result.TokensLimit := 0;
  Result.ToolsLimit := 0;
  Result.TokensUsed := 0;
  Result.ToolsUsed := 0;
  Result.TokensReserved := 0;
  Result.ToolsReserved := 0;
end;

function SessionLifeToStr(L: TSessionLife): string;
begin
  case L of
    slIdle: Result := 'Idle';
    slActive: Result := 'Active';
    slSuspended: Result := 'Suspended';
    slCompacting: Result := 'Compacting';
    slTerminated: Result := 'Terminated';
  end;
end;

function Code888Home: string;
var
  Env: string;
begin
  Env := string(platform_env_get_str('CODE888_HOME'));
  if Env <> '' then
    Exit(Env);
  Result := string(platform_env_get_str('HOME'));
  if Result = '' then
    Result := '/tmp';
  Result := PathJoin2(Result, '.code888');
end;

{ P9 反哺：手写 22 行 percent 编码 → core UrlEncode（RFC 3986 unreserved，
  与旧实现字节级一致——旧实现多编码 `~`→%7E，但真实输入（GetCwd/绝对
  路径）不含 `~`，行为零变化；`_default` 为空输入业务兜底）。 }
function EncodeWorkspaceKey(const LogicalRoot: string): string;
begin
  if LogicalRoot = '' then
    Result := '_default'
  else
    Result := UrlEncode(LogicalRoot);
end;

{ K95：linked worktree gitfile 归一（R3 清偿，opencode common-dir 锚）。
  '.git' 为文件时读 'gitdir: <path>'；path（相对则按 gitfile 所在目录合成）
  剥 '/worktrees/<name>' 尾 = common git dir——以 '.git' 结尾取其父为主仓
  根、否则自身（bare）。非 gitfile / 非 worktree 布局（submodule modules
  等）/解析失败 → ''（调用方保持 DiscoverRepository 结果） }
function WorktreeIdentityRoot(const AGitFile: string): string;
var
  S, GD: string;
  P: Integer;

  { 子串最后出现位（0=无）；core 无 RPos 直用，倒扫单点实现 }
  function LastPos(const ANeedle, AHaystack: string): Integer;
  var
    J: Integer;
  begin
    Result := 0;
    for J := System.Length(AHaystack) - System.Length(ANeedle) + 1 downto 1 do
      if Copy(AHaystack, J, System.Length(ANeedle)) = ANeedle then
        Exit(J);
  end;

begin
  Result := '';
  if not IsFile(AGitFile) then
    Exit;
  S := Trim(ReadFileText(AGitFile));
  if Copy(S, 1, 7) <> 'gitdir:' then
    Exit;
  GD := Trim(Copy(S, 8));
  if GD = '' then
    Exit;
  if not PathIsAbs(GD) then
    GD := PathJoin2(PathDir(AGitFile), GD);
  GD := PathTrimSep(GD);
  P := LastPos('/worktrees/', GD);
  if (P <= 1) or (P = System.Length(GD) - System.Length('/worktrees/')) then
    Exit;   { 无布局段 / 段后无名 }
  GD := Copy(GD, 1, P - 1);
  if PathBase(GD) = '.git' then
    Result := PathDir(GD)
  else
    Result := GD;   { bare 主仓：common dir 即仓本身 }
end;

function ResolveProjectKeys(const AMgr: IGitManager;
  const ARoot: string): TProjectResolution;
var
  RepoRoot, IdentRoot: string;
begin
  Result.DirectoryKey := EncodeWorkspaceKey(ARoot);
  Result.ProjectKey := '';
  Result.IdentityRoot := '';
  if (AMgr = nil) or (ARoot = '') then
    Exit;
  RepoRoot := AMgr.DiscoverRepository(ARoot);
  if RepoRoot <> '' then
  begin
    { K95：worktree gitfile 归一到主仓根；主仓/其他形态保持发现根 }
    IdentRoot := WorktreeIdentityRoot(PathJoin2(RepoRoot, '.git'));
    if IdentRoot = '' then
      IdentRoot := RepoRoot;
    Result.IdentityRoot := IdentRoot;
    Result.ProjectKey := EncodeWorkspaceKey(IdentRoot);
  end;
end;

{ ── K98：变更随迁三段式 ── }

{ delta hunks 连缀为 unified patch 文本块（Lines 已含换行与 EOF 标记） }
{ 字节流含 NUL = 二进制预筛（untracked 无 delta 面，直读判定） }
function BytesContainNul(const ABytes: TBytes): Boolean;
var
  I: Integer;
begin
  for I := 0 to System.Length(ABytes) - 1 do
    if ABytes[I] = 0 then
      Exit(True);
  Result := False;
end;

function CaptureChangeSnapshot(const AMgr: IGitManager;
  const ADir: string): TChangeSnapshot;
var
  RepoRoot, Scope, Rel: string;
  Repo: IGitRepository;
  Ext: IGitRepositoryExt;
  Opt: TGitDiffOptions;
  StsFilter: TGitStatusFilter;
  D: TGitDiff;
  Sts: TGitStatusEntryArray;
  AbsP: string;
  Bytes: TBytes;
  LStart: Integer;
  I, J, N: Integer;
  TrackCap, TrackN: Integer;
  UntrackCap, UntrackN: Integer;
  Builder: IStringBuilder;
  TrackPatch: string;
  SliceLen: Integer;
  LenB: Integer;
begin
  Result.Patch := '';
  Result.TrackedPaths := nil;
  Result.UntrackedPaths := nil;
  if AMgr = nil then
    raise ESessionOpFailed.CreateEx('capture: no git manager', 'capture');
  RepoRoot := AMgr.DiscoverRepository(ADir);
  if RepoRoot = '' then
    raise ESessionOpFailed.CreateEx('capture: not a git repository', 'capture');
  Scope := PathRelative(RepoRoot, PathTrimSep(ADir));
  Repo := AMgr.OpenRepository(RepoRoot);
  Ext := Repo as IGitRepositoryExt;

  { tracked：HEAD→工作区+index（含 staged）。路径枚举与文本双取同参——
    路径供 d 守卫/discard 清单，patch 文本经 libgit2 打印机（k101：
    SHOW_BINARY 下二进制 delta 出 literal 段；无 RENAMES 旗 rename 自然
    降格 delete+add，与 v1 语义一致） }
  Opt := DefaultGitDiffOptions;
  if (Scope <> '') and (Scope <> '.') then
  begin
    SetLength(Opt.Paths, 1);
    Opt.Paths[0] := Scope;
  end;
  D := Ext.DiffWorkingTreeEx('HEAD', Opt);
  TrackN := 0;
  TrackCap := 0;
  for I := 0 to System.Length(D.Files) - 1 do
  begin
    Rel := D.Files[I].NewPath;
    if Rel = '' then
      Rel := D.Files[I].OldPath;
    if TrackN >= TrackCap then
    begin
      if TrackCap = 0 then
        TrackCap := 8
      else
        TrackCap := TrackCap * 2;
      SetLength(Result.TrackedPaths, TrackCap);
    end;
    Result.TrackedPaths[TrackN] := Rel;
    Inc(TrackN);
  end;
  if TrackN <> TrackCap then
    SetLength(Result.TrackedPaths, TrackN);
  TrackPatch := Ext.WorkdirPatchText('HEAD', Opt.Paths, True);
  if System.Length(TrackPatch) > CODE888_SESSION_PATCH_MAX_BYTES then
    raise ESessionOpFailed.CreateEx(
      'capture: tracked patch too large (>10MB)', 'capture-too-large');
  { IStringBuilder 摊还 O(1) 追加，消 LPatch 字符串拼接 O(n²)；单次分配复用，
    二进制/长文件零拷贝切片追加（AppendView 按字节视图直拷） }
  Builder := MakeStringBuilder(SizeUInt(System.Length(TrackPatch) + 8192));
  if TrackPatch <> '' then
    Builder.AppendStr(TrackPatch);

  { untracked：StatusEntries 列举（ignored 不入 filter），scope 手动过滤；
    逐文件字节直读构造 /dev/null 新增 hunk }
  FillChar(StsFilter, SizeOf(StsFilter), 0);
  StsFilter.IncludeUntracked := True;
  Sts := Repo.StatusEntries(StsFilter);
  UntrackN := System.Length(Result.UntrackedPaths);
  UntrackCap := UntrackN;
  if UntrackCap = 0 then
    UntrackCap := 0
  else
    UntrackCap := UntrackN;
  for I := 0 to System.Length(Sts) - 1 do
  begin
    if not (gsWtNew in Sts[I].Flags) then
      Continue;
    if gsIgnored in Sts[I].Flags then
      Continue;
    Rel := Sts[I].Path;
    if (Scope <> '.') and (Scope <> '') and
       (Copy(Rel, 1, System.Length(Scope) + 1) <> Scope + '/') then
      Continue;
    AbsP := PathJoin2(RepoRoot, Rel);
    if IsFile(AbsP) then
    begin
      Bytes := ReadFile(AbsP);
      if System.Length(Bytes) > CODE888_SESSION_PATCH_MAX_BYTES then
        raise ESessionOpFailed.CreateEx(
          'capture: untracked file too large (>10MB): ' + Rel, 'capture-too-large');
      if BytesContainNul(Bytes) then
        raise ESessionOpFailed.CreateEx(
          'capture: binary untracked file: ' + Rel, 'capture-binary');
      Builder.AppendStr('diff --git a/' + Rel + ' b/' + Rel + #10 +
        'new file mode 100644' + #10 +
        '--- /dev/null' + #10 + '+++ b/' + Rel + #10);
      LenB := System.Length(Bytes);
      if LenB > 0 then
      begin
        { 按 LF 拆行逐行 '+' 前缀；Builder 零拷贝切片追加，CRLF 去尾 \r }
        N := 0;
        for J := 0 to LenB - 1 do
          if Bytes[J] = 10 then
            Inc(N);
        if Bytes[LenB - 1] <> 10 then
          Inc(N);
        Builder.AppendStr('@@ -0,0 +1,' + IntToStr(N) + ' @@' + #10);
        LStart := Low(Bytes);
        for J := 0 to LenB do
          if (J = LenB) or (Bytes[J] = 10) then
          begin
            Builder.AppendChar('+');
            SliceLen := J - LStart;
            if (SliceLen > 0) and (Bytes[LStart + SliceLen - 1] = 13) then
              Dec(SliceLen); // CRLF -> strip \r
            if SliceLen > 0 then
              Builder.AppendView(TStringView.Create(PAnsiChar(@Bytes[LStart]), SizeUInt(SliceLen)));
            Builder.AppendChar(#10);
            LStart := J + 1;
          end;
        if Bytes[LenB - 1] <> 10 then
          Builder.AppendStr('\ No newline at end of file' + #10);
      end;
      if UntrackN >= UntrackCap then
      begin
        if UntrackCap = 0 then
          UntrackCap := 8
        else
          UntrackCap := UntrackCap * 2;
        SetLength(Result.UntrackedPaths, UntrackCap);
      end;
      Result.UntrackedPaths[UntrackN] := Rel;
      Inc(UntrackN);
    end;
  end;
  if UntrackN <> UntrackCap then
    SetLength(Result.UntrackedPaths, UntrackN);
  Result.Patch := Builder.ToString;
  if System.Length(Result.Patch) > CODE888_SESSION_PATCH_MAX_BYTES then
    raise ESessionOpFailed.CreateEx(
      'capture: patch too large (>10MB)', 'capture-too-large');
end;

procedure ApplyChangeSnapshot(const AMgr: IGitManager;
  const ADir: string; const ASnap: TChangeSnapshot);
var
  RepoRoot: string;
  Repo: IGitRepository;
  Ext: IGitRepositoryExt;
  Opt: TGitStatusFilter;
  Sts: TGitStatusEntryArray;
  I: Integer;
  LSet: specialize TSwissTableStr<Boolean>;
  LIsTracked: Boolean;
begin
  if ASnap.Patch = '' then
    Exit;
  if AMgr = nil then
    raise ESessionOpFailed.CreateEx('apply: no git manager', 'apply');
  RepoRoot := AMgr.DiscoverRepository(ADir);
  if RepoRoot = '' then
    raise ESessionOpFailed.CreateEx('apply: not a git repository', 'apply');
  Repo := AMgr.OpenRepository(RepoRoot);
  Ext := Repo as IGitRepositoryExt;
  { d 守卫：触及路径在目标侧有任何未提交/未跟踪状态即拒——干净目标上
    patch 冲突域消失，覆盖他人修改不可能发生；同时覆盖 UntrackedPaths 落位冲突
    索引化：快照路径入 SwissTable O(M) 哈希，目标侧 Sts 逐条 O(1) 查，消 O(N·M) 双重循环 }
  FillChar(Opt, SizeOf(Opt), 0);
  Opt.IncludeUntracked := True;
  Sts := Repo.StatusEntries(Opt);
  LSet := specialize TSwissTableStr<Boolean>.Create(
    System.Length(ASnap.TrackedPaths) + System.Length(ASnap.UntrackedPaths) + 16);
  try
    for I := 0 to System.Length(ASnap.TrackedPaths) - 1 do
      LSet.Put(ASnap.TrackedPaths[I], True);
    for I := 0 to System.Length(ASnap.UntrackedPaths) - 1 do
      LSet.Put(ASnap.UntrackedPaths[I], False);
    for I := 0 to System.Length(Sts) - 1 do
      if LSet.TryGetValue(Sts[I].Path, LIsTracked) then
      begin
        if LIsTracked then
          raise ESessionOpFailed.CreateEx(
            'apply: destination dirty: ' + Sts[I].Path, 'apply-dirty')
        else
          raise ESessionOpFailed.CreateEx(
            'apply: destination dirty (untracked): ' + Sts[I].Path, 'apply-dirty');
      end;
  finally
    LSet.Free;
  end;
  try
    Ext.ApplyPatch(ASnap.Patch);
  except
    on E: EGitError do
      raise ESessionOpFailed.CreateEx('apply: ' + E.Message, 'apply-conflict');
  end;
end;

procedure DiscardChangeSnapshot(const AMgr: IGitManager;
  const ADir: string; const ASnap: TChangeSnapshot);
var
  RepoRoot: string;
  Repo: IGitRepository;
  Ext: IGitRepositoryExt;
  AbsP: string;
  I: Integer;
begin
  if (System.Length(ASnap.TrackedPaths) = 0) and
     (System.Length(ASnap.UntrackedPaths) = 0) then
    Exit;
  if AMgr = nil then
    raise ESessionOpFailed.CreateEx('discard: no git manager', 'discard');
  RepoRoot := AMgr.DiscoverRepository(ADir);
  if RepoRoot = '' then
    raise ESessionOpFailed.CreateEx('discard: not a git repository', 'discard');
  Repo := AMgr.OpenRepository(RepoRoot);
  Ext := Repo as IGitRepositoryExt;
  if System.Length(ASnap.TrackedPaths) > 0 then
    Ext.CheckoutPaths('HEAD', ASnap.TrackedPaths);
  for I := 0 to High(ASnap.UntrackedPaths) do
  begin
    AbsP := PathJoin2(RepoRoot, ASnap.UntrackedPaths[I]);
    if IsFile(AbsP) then
      DeleteFile(AbsP);
  end;
end;

function MoveSessionWithChanges(const AHome: string;
  const ARegistry: TProjectRegistry; const AGit: IGitManager;
  const ASrcWorkspaceKey, ASessionId, ADstRoot, ASrcDir: string): TSessionMoveOutcome;
var
  Snap: TChangeSnapshot;
  SameTarget, WithChanges: Boolean;

  { discard 后复检：源是否已净。复检 capture 失败按残留裁决——诚实保守
    （对 git 面 raise 与 fs 面 DeleteFile 静默 False 同等不放过） }
  function SourceDirty: Boolean;
  var
    Chk: TChangeSnapshot;
  begin
    try
      Chk := CaptureChangeSnapshot(AGit, ASrcDir);
      Result := (Chk.Patch <> '') or
        (System.Length(Chk.TrackedPaths) > 0) or
        (System.Length(Chk.UntrackedPaths) > 0);
    except
      on E: ECore do
        Result := True;
    end;
  end;

begin
  Result := smoFailed;
  SameTarget := PathTrimSep(PathAbs(ASrcDir)) =
    PathTrimSep(PathAbs(ADstRoot));
  Snap.Patch := '';
  Snap.TrackedPaths := nil;
  Snap.UntrackedPaths := nil;
  if (AGit <> nil) and not SameTarget then
    Snap := CaptureChangeSnapshot(AGit, ASrcDir);
  WithChanges := Snap.Patch <> '';
  { apply 失败：中止——源零扰动（discard 未执行），异常即拒上抛 }
  if WithChanges then
    ApplyChangeSnapshot(AGit, ADstRoot, Snap);
  if not MoveSession(AHome, ARegistry, ASrcWorkspaceKey, ASessionId,
    ADstRoot, WithChanges) then
  begin
    if WithChanges then
      DiscardChangeSnapshot(AGit, ADstRoot, Snap);   { 目标侧精确回滚 }
    Exit;   { smoFailed：零扰动 }
  end;
  { 最后清源：move 已成绝不回滚用户操作；discard 任何失败交 SourceDirty
    复检裁决 → smoMovedSourceDirty 如实投影（opencode ResetSourceChangesError
    事后警告同构），残留保留在源目录不静默丢失 }
  if WithChanges then
  begin
    try
      DiscardChangeSnapshot(AGit, ASrcDir, Snap);
    except
      on E: ECore do
        ;   { 残留由复检如实上报，此处吞异常只为走完投影路径 }
    end;
    if SourceDirty then
      Exit(smoMovedSourceDirty);
  end;
  Result := smoMoved;
end;

function TProjectRegistry.IndexOfPair(const AProjectKey,
  ADirectoryKey: string): Integer;
var
  I: Integer;
begin
  for I := 0 to High(FPairs) do
    if (FPairs[I].ProjectKey = AProjectKey) and
       (FPairs[I].DirectoryKey = ADirectoryKey) then
      Exit(I);
  Result := -1;
end;

constructor TProjectRegistry.Create(const AMgr: IGitManager;
  const ARoots: TStringArray);
var
  I: Integer;
  R: TProjectResolution;
  LSet: specialize TSwissTableStr<Boolean>;
  LKey: string;
  N, Cap: Integer;
begin
  inherited Create;
  { 去重哈希 + 翻倍扩容，消双重线性扫描与逐个 SetLength 的 O(n²) }
  LSet := specialize TSwissTableStr<Boolean>.Create(System.Length(ARoots) + 8);
  try
    N := 0;
    Cap := 0;
    if System.Length(ARoots) > 0 then
    begin
      Cap := System.Length(ARoots);
      if Cap < 8 then
        Cap := 8;
      SetLength(FPairs, Cap);
    end;
    for I := 0 to High(ARoots) do
    begin
      R := ResolveProjectKeys(AMgr, ARoots[I]);
      LKey := R.ProjectKey + #31 + R.DirectoryKey;
      if LSet.ContainsKey(LKey) then
        Continue;
      LSet.Put(LKey, True);
      if N >= Cap then
      begin
        if Cap = 0 then
          Cap := 8
        else
          Cap := Cap * 2;
        SetLength(FPairs, Cap);
      end;
      FPairs[N].ProjectKey := R.ProjectKey;
      FPairs[N].DirectoryKey := R.DirectoryKey;
      Inc(N);
    end;
    if N <> Cap then
      SetLength(FPairs, N);
  finally
    LSet.Free;
  end;
end;

function TProjectRegistry.Contains(const AProjectKey,
  ADirectoryKey: string): Boolean;
begin
  Result := IndexOfPair(AProjectKey, ADirectoryKey) >= 0;
end;

function TProjectRegistry.ListDirectories(
  const AProjectKey: string): TStringArray;
var
  I, N, Cap: Integer;
begin
  { 翻倍扩容消逐个 SetLength 的 O(n²)；单遍线性过滤 O(n) }
  SetLength(Result, 0);
  N := 0;
  Cap := 0;
  for I := 0 to High(FPairs) do
    if FPairs[I].ProjectKey = AProjectKey then
    begin
      if N >= Cap then
      begin
        if Cap = 0 then
          Cap := 8
        else
          Cap := Cap * 2;
        SetLength(Result, Cap);
      end;
      Result[N] := FPairs[I].DirectoryKey;
      Inc(N);
    end;
  if N <> Cap then
    SetLength(Result, N);
end;

function TProjectRegistry.ProjectKeys: TStringArray;
var
  I, N, Cap: Integer;
  Seen: specialize TSwissTableStr<Boolean>;
begin
  { 哈希去重 O(n) + 翻倍扩容，消双重循环线性扫描与逐个扩容的 O(n²) }
  SetLength(Result, 0);
  Seen := specialize TSwissTableStr<Boolean>.Create(System.Length(FPairs) + 8);
  try
    N := 0;
    Cap := 0;
    for I := 0 to High(FPairs) do
      if not Seen.ContainsKey(FPairs[I].ProjectKey) then
      begin
        Seen.Put(FPairs[I].ProjectKey, True);
        if N >= Cap then
        begin
          if Cap = 0 then
            Cap := 8
          else
            Cap := Cap * 2;
          SetLength(Result, Cap);
        end;
        Result[N] := FPairs[I].ProjectKey;
        Inc(N);
      end;
    if N <> Cap then
      SetLength(Result, N);
  finally
    Seen.Free;
  end;
end;

function TProjectRegistry.EntryCount: Integer;
begin
  Result := System.Length(FPairs);
end;

{ K92：同项目判定——存在项目键 P（含全局桶''）同时登记源与目标目录键。
  注册表未登记的目录键一律拒（诚实语义：未声明即不可达） }
function SameProjectPair(const ARegistry: TProjectRegistry;
  const ASrcKey, ADstKey: string): Boolean;
var
  Keys: TStringArray;
  I: Integer;
begin
  Result := False;
  if ARegistry = nil then
    Exit;
  Keys := ARegistry.ProjectKeys;
  for I := 0 to High(Keys) do
    if ARegistry.Contains(Keys[I], ASrcKey) and
       ARegistry.Contains(Keys[I], ADstKey) then
      Exit(True);
end;

function MoveSession(const AHome: string; const ARegistry: TProjectRegistry;
  const ASrcWorkspaceKey, ASessionId, ADstRoot: string;
  AWithChanges: Boolean): Boolean;
var
  SrcPath, DstPath, DstKey: string;
  S: TSession;
begin
  Result := False;
  if (AHome = '') or (ASrcWorkspaceKey = '') or (ASessionId = '') or
     (ADstRoot = '') then
    Exit;
  DstKey := EncodeWorkspaceKey(ADstRoot);
  if ASrcWorkspaceKey = DstKey then
    Exit(True);   { 同键幂等：零扰动成功 }
  if not SameProjectPair(ARegistry, ASrcWorkspaceKey, DstKey) then
    Exit;         { 跨项目/未登记：opencode DestinationProjectMismatch 同义 }
  SrcPath := SessionPersistPath(AHome, ASrcWorkspaceKey, ASessionId);
  DstPath := SessionPersistPath(AHome, DstKey, ASessionId);
  if not IsDir(SrcPath) then
    Exit;         { 源桶缺失 }
  if IsDir(DstPath) or Exists(DstPath) then
    Exit;         { 目标碰撞——不覆盖不合并 }
  { 新键首迁时父桶尚不存在：先建 sessions/<DstKey> 再 rename（否则 ENOENT） }
  if not IsDir(PathJoin([AHome, 'sessions', DstKey])) then
    MkdirAll(PathJoin([AHome, 'sessions', DstKey]));
  Rename(SrcPath, DstPath);   { 原子重键（同文件系统 rename） }
  { meta 重写 + Moved 审计事件：Load 新位→字段赋值→RecordMoved→
    AppendEvent 内 SaveMeta 以新身份快照（单咽喉，零裸写） }
  try
    S := LoadSession(AHome, DstKey, ASessionId);
    try
      S.Root := ADstRoot;
      S.WorkspaceKey := DstKey;
      try
        S.RecordMoved(ASrcWorkspaceKey, ADstRoot, AWithChanges);
      except
        on E: ESessionOpFailed do
          ;   { 审计事件 best-effort（重键已成立；同 EmitWorkspaceChanged 纪律） }
      end;
    finally
      S.Free;
    end;
  except
    on E: ESessionOpFailed do
      ;   { Load/fixup 失败不回滚 rename——磁盘真态已迁移，meta 兜底可重建 }
  end;
  Result := True;
end;

function SessionPersistPath(const AHome, AWorkspaceKey, ASessionId: string): string;
begin
  Result := PathJoin([AHome, 'sessions', AWorkspaceKey, ASessionId]);
end;

function TSession.NowTs: string;
begin
  { nextpas.core.time uses strftime-like % tokens, NOT SysUtils yyyy-mm-dd }
  Result := FormatDateTime('%Y-%m-%dT%H:%M:%S', DateTimeNow);
end;

function TSession.CloneMessage(const M: TMessage): TMessage;
var
  I: Integer;
begin
  Result.Id := M.Id;
  Result.Role := M.Role;
  Result.Phase := M.Phase;
  Result.Budget := M.Budget;
  SetLength(Result.Parts, Length(M.Parts));
  for I := 0 to High(M.Parts) do
    Result.Parts[I] := M.Parts[I];
end;

function IsValidSessionId(const AId: string): Boolean;
var
  I: Integer;
  C: Char;
begin
  if AId = '' then
    Exit(False);
  if (AId = '.') or (AId = '..') then
    Exit(False);
  { 路径穿越：任意 ".." 片段 }
  if Pos('..', AId) > 0 then
    Exit(False);
  for I := 1 to Length(AId) do
  begin
    C := AId[I];
    if C in ['/', '\', #0..#31] then
      Exit(False);
  end;
  Result := True;
end;

procedure RequireValidSessionId(const AId, ACtx: string);
begin
  if not IsValidSessionId(AId) then
    raise EInvalidArgument.Create(ACtx + ': invalid session id');
end;

constructor TSession.Create(const AId: string; const ARoot: string);
begin
  inherited Create;
  RequireValidSessionId(AId, 'Session.Create');
  FId := AId;
  FRoot := ARoot;
  FWorkspaceKey := EncodeWorkspaceKey(ARoot);
  FTitle := '';
  FPersistDir := '';
  FPersist := False;
  FBudget := EmptySessionBudget;
  FLife := slIdle;
  FBoundWorktreeId := '';
  FSeq := 0;
  FHidden := False;
  FEventFile := nil;
  FSyncPending := 0;
  { K87：递归锁先于任何可触发 SaveMeta 的初始化 }
  FMu := RecursiveMutex;
  SetLength(FMessages, 0);
  SetLength(FEvents, 0);
end;

destructor TSession.Destroy;
begin
  { P4: 关闭前落盘攒批事件；句柄释放由接口引用计数完成。
    析构器不抛：失败静默（已尽力 flush，进程退出场景不值得冒析构异常风险） }
  try
    FlushPersist;
  except
    on E: ECore do
      ; // intentional swallow: destructor must not raise; best-effort flush
  end;
  FEventFile := nil;
  SetLength(FMessages, 0);
  SetLength(FEvents, 0);
  inherited Destroy;
end;

function TSession.EventsPath: string;
begin
  Result := PathJoin2(FPersistDir, 'events.jsonl');
end;

function TSession.MetaPath: string;
begin
  Result := PathJoin2(FPersistDir, 'meta.json');
end;

procedure TSession.EnsurePersistDir;
begin
  if FPersistDir = '' then
    Exit;
  MkdirAll(FPersistDir);
end;

procedure TSession.EnsureEventFile;
begin
  { 惰性打开持久 append 句柄：不随每次写 Open/Sync/Close }
  if (not FPersist) or (FPersistDir = '') then
    Exit;
  if FEventFile = nil then
    FEventFile := Open(EventsPath, [fmWrite, fmAppend, fmCreate]);
end;

procedure TSession.EnablePersist(const AHome, AWorkspaceKey: string);
begin
  if AWorkspaceKey <> '' then
    FWorkspaceKey := AWorkspaceKey
  else if FWorkspaceKey = '' then
    FWorkspaceKey := EncodeWorkspaceKey(FRoot);
  FPersistDir := SessionPersistPath(AHome, FWorkspaceKey, FId);
  FPersist := True;
  EnsurePersistDir;
  { 惰性：句柄在首次 PersistEventLine 时打开，避免 Load 路径凭空建 events.jsonl }
end;

procedure TSession.DisablePersist;
begin
  FPersist := False;
  { 显式关闭句柄，避免 Disable 后句柄残留在旧路径 }
  FEventFile := nil;
end;

procedure TSession.RequireWritable(const Op: string);
begin
  if FLife = slTerminated then
    raise ESessionOpFailed.CreateEx(
      'SessionOpFailed: ' + Op + ' on terminated session',
      'Create a new session or LoadSession resume; do not write terminated id');
  if FLife = slCompacting then
    raise ESessionOpFailed.CreateEx(
      'SessionOpFailed: ' + Op + ' during compact',
      'Wait for Compact to finish');
end;

procedure TSession.PersistEventLine(const Ev: TEvent);
var
  Bytes: TBytes;
  L: Integer;
  S: string;
begin
  if not FPersist then
    Exit;
  S := EventToJSON(Ev) + #10;
  try
    { P4: 惰性打开持久句柄（Open 失败也包装为 ESessionOpFailed）+ 攒批 fsync }
    EnsureEventFile;
    if FEventFile = nil then
      Exit;
    L := Length(S);
    SetLength(Bytes, L);
    if L > 0 then
      Move(S[1], Bytes[0], L);
    if L > 0 then
      FEventFile.Write(Bytes[0], SizeUInt(L));
    Inc(FSyncPending);
    if FSyncPending >= EventSyncBatch then
    begin
      FEventFile.Sync;
      FSyncPending := 0;
    end;
  except
    on E: ECore do
      raise ESessionOpFailed.CreateEx(
        'SessionOpFailed: append events.jsonl: ' + E.Message,
        'Check disk space, permissions, and CODE888_HOME path');
  end;
end;

procedure TSession.FlushPersist;
var
  G: ILockGuard;
begin
  { P4: 显式落盘点——flush 残余事件 + 同步 meta，保证 events 先于 meta 落盘 }
  if not FPersist then
    Exit;
  G := FMu.Lock;   { K87：析构/显式 flush 与并发追加、改名互斥 }
  if FEventFile <> nil then
  begin
    if FSyncPending > 0 then
    begin
      FEventFile.Sync;
      FSyncPending := 0;
    end;
  end;
  SaveMeta;
end;

procedure TSession.AppendMessage(const Msg: TMessage);
var
  N: Integer;
  T: string;
  I, L: Integer;
begin
  RequireWritable('AppendMessage');
  N := Length(FMessages);
  SetLength(FMessages, N + 1);
  FMessages[N] := CloneMessage(Msg);
  { 对标 grok generated_title_if_absent：首条 user 文本 seed title（不覆盖人工） }
  if (FTitle = '') and (Msg.Role = mrUser) and (Length(Msg.Parts) > 0) then
  begin
    T := '';
    for I := 0 to High(Msg.Parts) do
      if Msg.Parts[I].Kind = pkText then
      begin
        T := Msg.Parts[I].Text;
        Break;
      end;
    if T <> '' then
    begin
      L := Length(T);
      if L > 72 then
        T := Copy(T, 1, 72);
      FTitle := T;
    end;
  end;
  if FLife = slIdle then
    FLife := slActive;
end;

procedure TSession.AppendEvent(const Ev: TEvent);
var
  G: ILockGuard;
  N: Integer;
begin
  G := FMu.Lock;   { K87：先锁后查——FLife 转变同受保护；SaveMeta 嵌套重入安全 }
  RequireWritable('AppendEvent');
  N := Length(FEvents);
  SetLength(FEvents, N + 1);
  FEvents[N] := Ev;
  PersistEventLine(Ev);
  { durable append 后刷 meta：List/FindRecent/-c 依赖 updated_at + counts }
  if FPersist then
    SaveMeta;
  if FLife = slIdle then
    FLife := slActive;
end;

procedure TSession.RecordMessage(const Msg: TMessage; const ASource: string);
var
  Src: string;
  Ev: TEvent;
begin
  RequireWritable('RecordMessage');
  if ASource = '' then
    Src := 'session'
  else
    Src := ASource;
  AppendMessage(Msg);
  Ev := MakeMessageAppendedEvent(NextId('ev'), NowTs, Src, Msg);
  AppendEvent(Ev);
end;

procedure TSession.SetTitleValue(const ATitle: string);
var
  G: ILockGuard;
begin
  { K87：锁内改题+落盘（busy rename 清偿）；RequireWritable 收紧——
    terminated/compact 改名显式拒绝，与 AppendEvent 同契约
    （Load/OpenOrCreate 走 FTitle 字段直赋不受影响） }
  G := FMu.Lock;
  RequireWritable('set title');
  if FTitle = ATitle then
    Exit;
  FTitle := ATitle;
  if FPersist then
    SaveMeta;
end;

procedure TSession.SetProjectId(const AProjectId: string);
var
  G: ILockGuard;
begin
  { K91：懒回填——幂等同值零写（未解析方重复触碰不扰动 UpdatedAt）；
    与 Title 同为 meta 变更面，K87 锁内改+落盘 }
  G := FMu.Lock;
  if FProjectId = AProjectId then
    Exit;
  FProjectId := AProjectId;
  if FPersist then
    SaveMeta;
end;

procedure TSession.RecordMoved(const AFromKey, ADstRoot: string;
  AWithChanges: Boolean);
var
  Ev: TEvent;
  B: IJsonBuilder;
begin
  RequireWritable('RecordMoved');
  B := JsonBuilder(160);
  B.BeginObject;
  B.Key('from_key'); B.Str(AFromKey);
  B.Key('to_key'); B.Str(FWorkspaceKey);
  B.Key('root'); B.Str(ADstRoot);
  { K100：随迁事实仅真时入 wire——缺省即 false，旧档读侧宽容（Q2 裁决） }
  if AWithChanges then
  begin
    B.Key('changes');
    B.Bool(True);
  end;
  B.EndObject;
  Ev := MakeEvent(NextId('ev'), NowTs, 'session', EK_SESSION_MOVED, B.ToString);
  AppendEvent(Ev);
end;

procedure TSession.SetHiddenValue(AHidden: Boolean);
var
  G: ILockGuard;
begin
  G := FMu.Lock;   { K87 }
  if FHidden = AHidden then
    Exit;
  FHidden := AHidden;
  if FPersist then
    SaveMeta;
end;

procedure TSession.RecordExecContext(const AProfile, AMode: string);
var
  G: ILockGuard;
begin
  G := FMu.Lock;   { K87 }
  if (FSandboxProfile = AProfile) and (FSandboxMode = AMode) then
    Exit;
  FSandboxProfile := AProfile;
  FSandboxMode := AMode;
  if FPersist then
    SaveMeta;
end;

procedure TSession.EmitWorkspaceChanged(const AOp, AWorktreeId: string);
var
  Ev: TEvent;
  B: IJsonBuilder;
begin
  B := JsonBuilder(64);
  B.BeginObject;
  B.Key('op'); B.Str(AOp);
  B.Key('worktree_id'); B.Str(AWorktreeId);
  B.EndObject;
  Ev := MakeEvent(NextId('ev'), NowTs, 'session', EK_WORKSPACE_CHANGED, B.ToString);
  try
    AppendEvent(Ev);
  except
    on E: ESessionOpFailed do
      ;
  end;
end;

function TSession.MessageCount: Integer;
begin
  Result := Length(FMessages);
end;

function TSession.EventCount: Integer;
begin
  Result := Length(FEvents);
end;

function TSession.GetMessage(Index: Integer): TMessage;
begin
  Result := CloneMessage(FMessages[Index]);
end;

function TSession.GetEvent(Index: Integer): TEvent;
begin
  Result := FEvents[Index];
end;

function TSession.SnapshotOf(const StateName: string): TSessionSnapshot;
begin
  Result.Id := FId;
  Result.Root := FRoot;
  Result.State := StateName;
  Result.Life := FLife;
  Result.BoundWorktreeId := FBoundWorktreeId;
  Result.Budget := FBudget;
  Result.MessageCount := Length(FMessages);
  Result.EventCount := Length(FEvents);
  { P8: 轻量视图——直接共享消息数组，不做逐条深拷贝。
    安全依据：FMessages 只整体 SetLength 追加 / Compact 换新数组，
    元素从不在位改写 → 快照持有的旧数组引用永远只读旧内容；
    省去每消息 CloneMessage 的 parts 反复拷贝（大消息 O(n·m) → O(1)）。 }
  Result.Messages := FMessages;
end;

function TSession.NextId(const Prefix: string): string;
begin
  Inc(FSeq);
  Result := Prefix + '-' + FId + '-' + IntToStr(FSeq);
end;

procedure TSession.InitBudget(ATokensLimit, AToolsLimit: Int64);
begin
  if (ATokensLimit < 0) or (AToolsLimit < 0) then
    raise EInvalidArgument.Create('InitBudget: negative limits rejected');
  FBudget := EmptySessionBudget;
  FBudget.TokensLimit := ATokensLimit;
  FBudget.ToolsLimit := AToolsLimit;
end;

function TSession.BudgetRemainingTokens: Int64;
begin
  if FBudget.TokensLimit <= 0 then
    Exit(High(Int64) div 4); { 0 limit = unlimited for remaining view }
  Result := FBudget.TokensLimit - FBudget.TokensUsed - FBudget.TokensReserved;
  if Result < 0 then
    Result := 0;
end;

function TSession.BudgetRemainingTools: Int64;
begin
  if FBudget.ToolsLimit <= 0 then
    Exit(High(Int64) div 4);
  Result := FBudget.ToolsLimit - FBudget.ToolsUsed - FBudget.ToolsReserved;
  if Result < 0 then
    Result := 0;
end;

function TSession.BudgetIsExhausted: Boolean;
begin
  if (FBudget.TokensLimit > 0) and (BudgetRemainingTokens <= 0) then
    Exit(True);
  if (FBudget.ToolsLimit > 0) and (BudgetRemainingTools <= 0) then
    Exit(True);
  Result := False;
end;

procedure TSession.BudgetReserve(ATokens, ATools: Int64);
var
  RT, RL: Int64;
begin
  if (ATokens < 0) or (ATools < 0) then
    raise EInvalidArgument.Create('BudgetReserve: negative');
  RT := BudgetRemainingTokens;
  RL := BudgetRemainingTools;
  if (FBudget.TokensLimit > 0) and (ATokens > RT) then
    raise EBudgetExhausted.CreateEx('BudgetExhausted: tokens', RT, RL);
  if (FBudget.ToolsLimit > 0) and (ATools > RL) then
    raise EBudgetExhausted.CreateEx('BudgetExhausted: tools', RT, RL);
  Inc(FBudget.TokensReserved, ATokens);
  Inc(FBudget.ToolsReserved, ATools);
end;

procedure TSession.BudgetCommitReserved;
var
  Ev: TEvent;
  B: IJsonBuilder;
  Had: Boolean;
begin
  Had := (FBudget.TokensReserved > 0) or (FBudget.ToolsReserved > 0);
  Inc(FBudget.TokensUsed, FBudget.TokensReserved);
  Inc(FBudget.ToolsUsed, FBudget.ToolsReserved);
  FBudget.TokensReserved := 0;
  FBudget.ToolsReserved := 0;
  { 提交边界写 budget_updated（对标用量可观测；非每次 Deduct 刷屏） }
  if Had and (FLife <> slTerminated) and (FLife <> slCompacting) then
  begin
    B := JsonBuilder(96);
    B.BeginObject;
    B.Key('tokens_used'); B.Int(FBudget.TokensUsed);
    B.Key('tools_used'); B.Int(FBudget.ToolsUsed);
    B.Key('tokens_remaining'); B.Int(BudgetRemainingTokens);
    B.Key('tools_remaining'); B.Int(BudgetRemainingTools);
    B.EndObject;
    Ev := MakeEvent(NextId('ev'), NowTs, 'session', EK_BUDGET_UPDATED, B.ToString);
    try
      AppendEvent(Ev);
    except
      on E: ESessionOpFailed do
        ;
    end;
  end;
end;

procedure TSession.BudgetAtomicRelease;
begin
  FBudget.TokensReserved := 0;
  FBudget.ToolsReserved := 0;
end;

procedure TSession.BudgetDeduct(ATokens, ATools: Int64);
var
  RT, RL: Int64;
begin
  if (ATokens < 0) or (ATools < 0) then
    raise EInvalidArgument.Create('BudgetDeduct: negative');
  RT := BudgetRemainingTokens;
  RL := BudgetRemainingTools;
  if (FBudget.TokensLimit > 0) and (ATokens > RT) then
    raise EBudgetExhausted.CreateEx('BudgetExhausted: tokens', RT, RL);
  if (FBudget.ToolsLimit > 0) and (ATools > RL) then
    raise EBudgetExhausted.CreateEx('BudgetExhausted: tools', RT, RL);
  Inc(FBudget.TokensUsed, ATokens);
  Inc(FBudget.ToolsUsed, ATools);
end;

procedure TSession.BindWorktree(const AWorktreeId: string);
begin
  RequireWritable('BindWorktree');
  if AWorktreeId = '' then
    raise EInvalidArgument.Create('BindWorktree: empty id');
  if Pos('"', AWorktreeId) > 0 then
    raise EInvalidArgument.Create('BindWorktree: id must not contain quote');
  if (FBoundWorktreeId <> '') and (FBoundWorktreeId <> AWorktreeId) then
    raise ESessionOpFailed.CreateEx(
      'SessionOpFailed: already bound to ' + FBoundWorktreeId,
      'UnbindWorktree first, then BindWorktree');
  FBoundWorktreeId := AWorktreeId;
  if FLife = slSuspended then
    FLife := slActive
  else if FLife = slIdle then
    FLife := slActive;
  EmitWorkspaceChanged('bind', AWorktreeId);
end;

procedure TSession.UnbindWorktree;
begin
  if FBoundWorktreeId = '' then
    Exit;
  if FLife = slTerminated then
    Exit;
  FBoundWorktreeId := '';
  if FLife = slActive then
    FLife := slSuspended;
  if FLife <> slCompacting then
    EmitWorkspaceChanged('unbind', '');
end;

procedure TSession.Compact(AKeepLast: Integer);
var
  N, Start, I, K: Integer;
  Ev: TEvent;
  B: IJsonBuilder;
  NewMsgs: array of TMessage;
begin
  RequireWritable('Compact');
  if AKeepLast < 0 then
    raise EInvalidArgument.Create('Compact: negative keep');
  FLife := slCompacting;
  try
    N := Length(FMessages);
    if (AKeepLast = 0) or (N = 0) then
      SetLength(NewMsgs, 0)
    else
    begin
      if AKeepLast >= N then
        Start := 0
      else
        Start := N - AKeepLast;
      SetLength(NewMsgs, N - Start);
      K := 0;
      for I := Start to N - 1 do
      begin
        NewMsgs[K] := CloneMessage(FMessages[I]);
        Inc(K);
      end;
    end;
    SetLength(FMessages, 0);
    FMessages := NewMsgs;
    B := JsonBuilder(64);
    B.BeginObject;
    B.Key('kept'); B.Int(Length(FMessages));
    B.Key('dropped_hint'); B.Int(N - Length(FMessages));
    B.EndObject;
    Ev := MakeEvent(NextId('ev'), NowTs, 'session', EK_META_COMPACTED, B.ToString);
    { AppendEvent would RequireWritable — temporarily Active after compact body }
    FLife := slActive;
    AppendEvent(Ev);
  except
    FLife := slActive;
    raise;
  end;
end;

procedure TSession.Terminate;
var
  G: ILockGuard;
  Ev: TEvent;
  B: IJsonBuilder;
  Prev: TSessionLife;
begin
  G := FMu.Lock;   { K87：终止审计写 + 终态 meta 与并发改名互斥（AppendEvent/SaveMeta 重入安全） }
  if FLife = slTerminated then
    Exit;
  { 先写审计 Event（仍可写），再锁 Terminated }
  Prev := FLife;
  if Prev = slCompacting then
    FLife := slActive;
  B := JsonBuilder(64);
  B.BeginObject;
  B.Key('state'); B.Str('Terminated');
  B.Key('reason'); B.Str('session_terminate');
  B.EndObject;
  Ev := MakeSessionStateEvent(NextId('ev'), NowTs, 'session', B.ToString);
  try
    AppendEvent(Ev);
  except
    on E: ESessionOpFailed do
      ;
  end;
  FLife := slTerminated;
  if FPersist then
    SaveMeta;
end;

procedure TSession.ApplyLifeFromEvents;
var
  I: Integer;
  Ev: TEvent;
  Pay: string;
begin
  { 默认：有消息 Active，无 Idle；被 Terminated 标记覆盖 }
  if Length(FMessages) = 0 then
    FLife := slIdle
  else
    FLife := slActive;
  for I := 0 to High(FEvents) do
  begin
    Ev := FEvents[I];
    if Ev.Kind <> EK_SESSION_STATE then
      Continue;
    Pay := string(Ev.Payload);
    if Pos('Terminated', Pay) > 0 then
      FLife := slTerminated;
  end;
end;

procedure TSession.ApplyBindFromEvents;
var
  I: Integer;
  Ev: TEvent;
  Doc: IJsonDocument;
  PayRoot: TJsonValue;
  Op, Wid: string;
begin
  FBoundWorktreeId := '';
  for I := 0 to High(FEvents) do
  begin
    Ev := FEvents[I];
    if Ev.Kind <> EK_WORKSPACE_CHANGED then
      Continue;
    Doc := JsonParse(string(Ev.Payload));
    if Doc.HasError then
      Continue;
    PayRoot := Doc.Root;
    if not PayRoot.IsObject then
      Continue;
    Op := string(PayRoot.ObjectGet('op').AsStr.ToString);
    Wid := string(PayRoot.ObjectGet('worktree_id').AsStr.ToString);
    if Op = 'bind' then
    begin
      FBoundWorktreeId := Wid;
      if (FLife <> slTerminated) and (FLife <> slCompacting) then
        FLife := slActive;
    end
    else if Op = 'unbind' then
    begin
      FBoundWorktreeId := '';
      { Unbind → Suspended（即使无消息；Terminated 不动） }
      if FLife <> slTerminated then
        FLife := slSuspended;
    end;
  end;
end;

function TSession.LoadEventsFromDisk: Integer;
var
  Lines: TStringArray;
  I, N, LineNo, Capacity: Integer;
  Ev: TEvent;
  Err: string;
begin
  Result := 0;
  if (not FPersist) or (FPersistDir = '') then
    Exit;
  if not Exists(EventsPath) then
    Exit;
  Lines := ReadFileLines(EventsPath);
  { P4: 两遍法——先数非空行预分配，避免逐条 SetLength 的 O(n²) 重分配 }
  Capacity := 0;
  for I := 0 to High(Lines) do
    if Trim(Lines[I]) <> '' then
      Inc(Capacity);
  N := Length(FEvents);
  if Capacity > 0 then
    SetLength(FEvents, N + Capacity);
  for I := 0 to High(Lines) do
  begin
    LineNo := I + 1; { 1-based }
    if Trim(Lines[I]) = '' then
      Continue;
    if not TryEventFromJSON(Lines[I], Ev, Err) then
      raise ESessionCorrupt.CreateAtLine(
        'SessionCorrupt: bad event JSON: ' + Err, LineNo);
    FEvents[N] := Ev;
    Inc(N);
    Inc(Result);
  end;
end;

procedure TSession.RebuildMessagesFromEvents;
var
  I, N, Keep, Start, J, K: Integer;
  Ev: TEvent;
  M: TMessage;
  Err: string;
  Doc: IJsonDocument;
  PayRoot: TJsonValue;
  KeptMsgs: array of TMessage;
begin
  { append-only 重放：message_appended 入轨；meta_compacted 按 kept 截断后缀 }
  SetLength(FMessages, 0);
  N := 0;
  for I := 0 to High(FEvents) do
  begin
    Ev := FEvents[I];
    if Ev.Kind = EK_MESSAGE_APPENDED then
    begin
      if not TryMessageFromJSON(string(Ev.Payload), M, Err) then
        raise ESessionCorrupt.Create('SessionCorrupt: message payload: ' + Err);
      SetLength(FMessages, N + 1);
      FMessages[N] := CloneMessage(M);
      Inc(N);
    end
    else if Ev.Kind = EK_META_COMPACTED then
    begin
      { payload kept/dropped_hint — Compact 写入的 keep 后缀长度 }
      Keep := 0;
      Doc := JsonParse(string(Ev.Payload));
      if not Doc.HasError then
      begin
        PayRoot := Doc.Root;
        if PayRoot.IsObject and PayRoot.ObjectHas('kept') then
          Keep := Integer(PayRoot.ObjectGet('kept').AsInt);
      end;
      if Keep < 0 then
        Keep := 0;
      if Keep >= N then
        Continue; { kept 覆盖全部，无需截断 }
      if Keep = 0 then
      begin
        SetLength(FMessages, 0);
        N := 0;
      end
      else
      begin
        Start := N - Keep;
        SetLength(KeptMsgs, Keep);
        K := 0;
        for J := Start to N - 1 do
        begin
          KeptMsgs[K] := CloneMessage(FMessages[J]);
          Inc(K);
        end;
        SetLength(FMessages, 0);
        FMessages := KeptMsgs;
        N := Keep;
      end;
    end;
  end;
end;

procedure TSession.SaveMeta;
var
  G: ILockGuard;
  M: TSessionMeta;
begin
  if not FPersist then
    Exit;
  G := FMu.Lock;   { K87：锁内读全字段+整文件写——末写者全量快照语义 }
  EnsurePersistDir;
  M.Id := FId;
  M.WorkspaceKey := FWorkspaceKey;
  M.Root := FRoot;
  M.Title := FTitle;
  M.EventCount := Length(FEvents);
  M.MessageCount := Length(FMessages);
  M.UpdatedAt := NowTs;
  M.Hidden := FHidden;
  M.BoundWorktreeId := FBoundWorktreeId;
  M.SandboxProfile := FSandboxProfile;
  M.SandboxMode := FSandboxMode;
  M.ParentSessionId := FParentSessionId;
  M.ProjectId := FProjectId;   { K91：懒回填面随 SaveMeta 落盘 }
  try
    WriteFileText(MetaPath, MetaToJSON(M));
  except
    on E: ECore do
      raise ESessionOpFailed.CreateEx(
        'SessionOpFailed: save meta.json: ' + E.Message,
        'Check disk permissions under session directory');
  end;
end;

function ViewToStr(const V: TStringView): string;
begin
  Result := V.ToString;
end;

function MetaToJSON(const M: TSessionMeta): string;
var
  B: IJsonBuilder;
begin
  B := JsonBuilder(256);
  B.BeginObject;
  B.Key('id'); B.Str(M.Id);
  B.Key('workspace_key'); B.Str(M.WorkspaceKey);
  B.Key('root'); B.Str(M.Root);
  B.Key('title'); B.Str(M.Title);
  B.Key('event_count'); B.Int(M.EventCount);
  B.Key('message_count'); B.Int(M.MessageCount);
  B.Key('updated_at'); B.Str(M.UpdatedAt);
  B.Key('hidden'); B.Bool(M.Hidden);
  B.Key('bound_worktree_id'); B.Str(M.BoundWorktreeId);
  { M7×D19 刀 4：执行上下文固化键（可重建缓存；旧会话无键 → Load 空） }
  B.Key('sandbox_profile'); B.Str(M.SandboxProfile);
  B.Key('sandbox_mode'); B.Str(M.SandboxMode);
  B.Key('parent_session_id'); B.Str(M.ParentSessionId);
  { K91：项目身份（恒写——显式 wire；读侧宽容旧档无键） }
  B.Key('project_id'); B.Str(M.ProjectId);
  B.EndObject;
  Result := B.ToString;
end;

function TryMetaFromJSON(const Json: string; out M: TSessionMeta;
  out Err: string): Boolean;
var
  Doc: IJsonDocument;
  Root: TJsonValue;
begin
  M.Id := '';
  M.WorkspaceKey := '';
  M.Root := '';
  M.Title := '';
  M.EventCount := 0;
  M.MessageCount := 0;
  M.UpdatedAt := '';
  M.Hidden := False;
  M.BoundWorktreeId := '';
  M.ParentSessionId := '';
  M.ProjectId := '';
  Doc := JsonParse(Json);
  if Doc.HasError then
  begin
    Err := 'meta json parse error';
    Exit(False);
  end;
  Root := Doc.Root;
  if not Root.IsObject then
  begin
    Err := 'meta root not object';
    Exit(False);
  end;
  M.Id := ViewToStr(Root.ObjectGet('id').AsStr);
  M.WorkspaceKey := ViewToStr(Root.ObjectGet('workspace_key').AsStr);
  M.Root := ViewToStr(Root.ObjectGet('root').AsStr);
  M.Title := ViewToStr(Root.ObjectGet('title').AsStr);
  M.EventCount := Integer(Root.ObjectGet('event_count').AsInt);
  M.MessageCount := Integer(Root.ObjectGet('message_count').AsInt);
  M.UpdatedAt := ViewToStr(Root.ObjectGet('updated_at').AsStr);
  if Root.ObjectHas('hidden') then
    M.Hidden := Root.ObjectGet('hidden').AsBool
  else
    M.Hidden := False;
  if Root.ObjectHas('bound_worktree_id') then
    M.BoundWorktreeId := ViewToStr(Root.ObjectGet('bound_worktree_id').AsStr)
  else
    M.BoundWorktreeId := '';
  { M7×D19 刀 4：执行上下文键宽容读（旧 meta 无键 → 空=无记录） }
  if Root.ObjectHas('sandbox_profile') then
    M.SandboxProfile := ViewToStr(Root.ObjectGet('sandbox_profile').AsStr)
  else
    M.SandboxProfile := '';
  if Root.ObjectHas('sandbox_mode') then
    M.SandboxMode := ViewToStr(Root.ObjectGet('sandbox_mode').AsStr)
  else
    M.SandboxMode := '';
  { M12 §4.2 刀 18: parent 键宽容读（旧 meta/非 fork 无键 → 空） }
  if Root.ObjectHas('parent_session_id') then
    M.ParentSessionId := ViewToStr(Root.ObjectGet('parent_session_id').AsStr)
  else
    M.ParentSessionId := '';
  { K91：project_id 宽容读（旧档无键 → 空=未回填） }
  if Root.ObjectHas('project_id') then
    M.ProjectId := ViewToStr(Root.ObjectGet('project_id').AsStr)
  else
    M.ProjectId := '';
  Err := '';
  Result := True;
end;

procedure SortSessionsByUpdatedDesc(var Arr: TSessionMetaArray);
var
  N, I: Integer;
  Idx: array of Integer;
  TmpArr: TSessionMetaArray;

  { 索引快排：比较期零拷贝（只读 UpdatedAt 串比较 + 整数交换），
    记录拷贝仅最终一遍 O(n) 重排；消插入排序 O(n²) 逐元素记录拷贝 }
  procedure QuickSortIdx(L, R: Integer);
  var
    Lo, Hi: Integer;
    Pivot: string;
    Swp: Integer;
  begin
    Lo := L;
    Hi := R;
    Pivot := Arr[Idx[(L + R) div 2]].UpdatedAt;
    repeat
      while Arr[Idx[Lo]].UpdatedAt > Pivot do
        Inc(Lo);
      while Arr[Idx[Hi]].UpdatedAt < Pivot do
        Dec(Hi);
      if Lo <= Hi then
      begin
        Swp := Idx[Lo];
        Idx[Lo] := Idx[Hi];
        Idx[Hi] := Swp;
        Inc(Lo);
        Dec(Hi);
      end;
    until Lo > Hi;
    if L < Hi then
      QuickSortIdx(L, Hi);
    if Lo < R then
      QuickSortIdx(Lo, R);
  end;

begin
  N := System.Length(Arr);
  if N < 2 then
    Exit;
  SetLength(Idx, N);
  for I := 0 to N - 1 do
    Idx[I] := I;
  QuickSortIdx(0, N - 1);
  SetLength(TmpArr, N);
  for I := 0 to N - 1 do
    TmpArr[I] := Arr[Idx[I]];
  Arr := TmpArr;
end;

function LoadSession(const AHome, AWorkspaceKey, ASessionId: string): TSession;
var
  Dir, MetaP, EventsP, MetaText, Err: string;
  Loaded: TSession;
  Meta: TSessionMeta;
begin
  RequireValidSessionId(ASessionId, 'LoadSession');
  Dir := SessionPersistPath(AHome, AWorkspaceKey, ASessionId);
  MetaP := PathJoin2(Dir, 'meta.json');
  EventsP := PathJoin2(Dir, 'events.jsonl');
  if not Exists(Dir) then
    raise ESessionNotFound.Create('SessionNotFound: ' + ASessionId);
  if (not Exists(MetaP)) and (not Exists(EventsP)) then
    raise ESessionNotFound.Create('SessionNotFound: no meta/events for ' + ASessionId);

  Loaded := TSession.Create(ASessionId, '');
  Meta := Default(TSessionMeta);
  try
    Loaded.FWorkspaceKey := AWorkspaceKey;
    Loaded.EnablePersist(AHome, AWorkspaceKey);
    if Exists(MetaP) then
    begin
      MetaText := ReadFileText(MetaP);
      if TryMetaFromJSON(MetaText, Meta, Err) then
      begin
        Loaded.FRoot := Meta.Root;
        Loaded.FTitle := Meta.Title;
        Loaded.FProjectId := Meta.ProjectId;
        Loaded.FHidden := Meta.Hidden;
        if Meta.WorkspaceKey <> '' then
          Loaded.FWorkspaceKey := Meta.WorkspaceKey;
      end;
    end;
    SetLength(Loaded.FEvents, 0);
    Loaded.LoadEventsFromDisk;
    { 避免 Load 后 NextId 与历史 id 冲突 }
    Loaded.FSeq := Length(Loaded.FEvents);
    Loaded.RebuildMessagesFromEvents;
    Loaded.ApplyLifeFromEvents;
    Loaded.ApplyBindFromEvents;
    { D19 绑定缓存兜底：events 无 bind 信息（旧会话/空事件）时以 meta 为准；
      events 已重放 bind/unbind 则覆盖（truth 优先） }
    if (Loaded.FBoundWorktreeId = '') and (Meta.BoundWorktreeId <> '') then
      Loaded.FBoundWorktreeId := Meta.BoundWorktreeId;
    { M7×D19 刀 4：执行上下文从 meta 读回（events 无此事件流；
      旧 meta 无键 → 空=无记录，恢复不校验） }
    Loaded.FSandboxProfile := Meta.SandboxProfile;
    Loaded.FSandboxMode := Meta.SandboxMode;
    Loaded.FParentSessionId := Meta.ParentSessionId;
  except
    Loaded.Free;
    raise;
  end;
  Result := Loaded;
end;

function ListSessions(const AHome, AWorkspaceKey: string;
  AIncludeHidden: Boolean): TSessionMetaArray;
var
  Base: string;
  Entries: TDirEntryArray;
  I, N: Integer;
  Child, MetaP, MetaText, Err: string;
  M: TSessionMeta;
begin
  Result := nil;
  Base := PathJoin([AHome, 'sessions', AWorkspaceKey]);
  if not IsDir(Base) then
    Exit;
  Entries := ReadDir(Base);
  N := 0;
  for I := 0 to High(Entries) do
  begin
    if not Entries[I].IsDir then
      Continue;
    if (Entries[I].Name = '.') or (Entries[I].Name = '..') then
      Continue;
    Child := PathJoin2(Base, Entries[I].Name);
    MetaP := PathJoin2(Child, 'meta.json');
    M.Id := Entries[I].Name;
    M.WorkspaceKey := AWorkspaceKey;
    M.Root := '';
    M.Title := '';
    M.EventCount := 0;
    M.MessageCount := 0;
    M.UpdatedAt := '';
    M.Hidden := False;
    if Exists(MetaP) then
    begin
      MetaText := ReadFileText(MetaP);
      if TryMetaFromJSON(MetaText, M, Err) then
      begin
        if M.Id = '' then
          M.Id := Entries[I].Name;
        if M.WorkspaceKey = '' then
          M.WorkspaceKey := AWorkspaceKey;
      end
      else
        M.Id := Entries[I].Name;
    end;
    if (not AIncludeHidden) and M.Hidden then
      Continue;
    SetLength(Result, N + 1);
    Result[N] := M;
    Inc(N);
  end;
  if N > 1 then
    SortSessionsByUpdatedDesc(Result);
end;

function ListSessionsRecent(const AHome, AWorkspaceKey: string;
  ALimit: Integer; AIncludeHidden: Boolean): TSessionMetaArray;
var
  All: TSessionMetaArray;
  N, I: Integer;
begin
  All := ListSessions(AHome, AWorkspaceKey, AIncludeHidden);
  if (ALimit <= 0) or (ALimit >= Length(All)) then
    Exit(All);
  N := ALimit;
  SetLength(Result, N);
  for I := 0 to N - 1 do
    Result[I] := All[I];
end;

function FindRecentSessionId(const AHome, AWorkspaceKey: string): string;
var
  List: TSessionMetaArray;
begin
  List := ListSessionsRecent(AHome, AWorkspaceKey, 1);
  if Length(List) = 0 then
    Result := ''
  else
    Result := List[0].Id;
end;

function LoadSessionById(const AHome, ASessionId: string): TSession;
var
  Root: string;
  Entries: TDirEntryArray;
  I: Integer;
  Candidate, MetaP, MetaText, Err: string;
  BestWKey, BestUpdated: string;
  M: TSessionMeta;
  Found: Boolean;
begin
  RequireValidSessionId(ASessionId, 'LoadSessionById');
  Root := PathJoin2(AHome, 'sessions');
  if not IsDir(Root) then
    raise ESessionNotFound.Create('SessionNotFound: ' + ASessionId);
  BestWKey := '';
  BestUpdated := '';
  Found := False;
  Entries := ReadDir(Root);
  for I := 0 to High(Entries) do
  begin
    if not Entries[I].IsDir then
      Continue;
    if (Entries[I].Name = '.') or (Entries[I].Name = '..') then
      Continue;
    Candidate := PathJoin([AHome, 'sessions', Entries[I].Name, ASessionId]);
    if not IsDir(Candidate) then
      Continue;
    Found := True;
    MetaP := PathJoin2(Candidate, 'meta.json');
    M.UpdatedAt := '';
    if Exists(MetaP) then
    begin
      MetaText := ReadFileText(MetaP);
      if not TryMetaFromJSON(MetaText, M, Err) then
        M.UpdatedAt := '';
    end;
    { 同 id 多桶：取 updated_at 最大 }
    if (BestWKey = '') or (M.UpdatedAt >= BestUpdated) then
    begin
      BestWKey := Entries[I].Name;
      BestUpdated := M.UpdatedAt;
    end;
  end;
  if not Found then
    raise ESessionNotFound.Create('SessionNotFound: ' + ASessionId);
  Result := LoadSession(AHome, BestWKey, ASessionId);
end;

function ForkSession(const AHome, ASourceId, ABeforeMessageId: string): TSession;
var
  Src: TSession;
  Lines: TStringArray;
  I, Keep: Integer;
  Ev: TEvent;
  Err: string;
  Doc: IJsonDocument;
  Body: string;
  EventsP: string;
  NewId: string;
  Forked: TSession;
begin
  { 父不存在 → ESessionNotFound 上抛（server -32602 unknown session）}
  Src := LoadSessionById(AHome, ASourceId);
  try
    EventsP := PathJoin2(SessionPersistPath(AHome, Src.WorkspaceKey, ASourceId),
      'events.jsonl');
    if not Exists(EventsP) then
      raise ESessionOpFailed.Create(
        'SessionOpFailed: fork source ' + ASourceId + ' has no events');
    try
      Lines := ReadFileLines(EventsP);
    except
      { 读失败统一 ESessionError 家族——server 层按 -32602 处理，
        不把 ENotFoundError 等 ECore 冒泡到消息循环 }
      on E: ECore do
        raise ESessionOpFailed.Create(
          'SessionOpFailed: fork read: ' + E.Message);
    end;
    { 分支点定位：message_appended 事件且 payload.message.id == 分支点；
      Keep 取最后匹配行的 1-based 行号（含该行——新会话历史到该消息为止）}
    Keep := 0;
    for I := 0 to High(Lines) do
    begin
      if Trim(Lines[I]) = '' then
        Continue;
      if not TryEventFromJSON(Lines[I], Ev, Err) then
        raise ESessionCorrupt.CreateAtLine(
          'SessionCorrupt: bad event JSON: ' + Err, I + 1);
      if Ev.Kind = EK_MESSAGE_APPENDED then
      begin
        Doc := JsonParse(string(Ev.Payload));
        if (not Doc.HasError) and
          (Doc.Root.ObjectGet('id').AsStr.ToString = ABeforeMessageId) then
          Keep := I + 1;
      end;
    end;
    if Keep = 0 then
      raise ESessionOpFailed.Create(
        'SessionOpFailed: fork point ' + ABeforeMessageId +
        ' not found in ' + ASourceId);
    Body := '';
    for I := 0 to Keep - 1 do
      Body := Body + Trim(Lines[I]) + #10;
    { 新会话：物理复制截断历史到分支点 + parent 标记（事件保留原 id/ts 可审计）。
      同 WKey 桶（父的实际 workspace key，异于 root 重编码时 ListSessions 才可见）；
      先落 meta(root/workspacekey)，再写截断 events，最后 LoadSessionById 重载——
      内存状态由 events 单一真源重建（与 Load 路径一致，不手工同步 FEvents）}
    NewId := NewSessionId;
    Forked := TSession.Create(NewId, Src.Root);
    Forked.EnablePersist(AHome, Src.WorkspaceKey);
    try
      WriteFileText(PathJoin2(Forked.PersistDir, 'events.jsonl'), Body);
      Forked.SaveMeta;
    finally
      Forked.Free;
    end;
    Result := LoadSessionById(AHome, NewId);
    Result.ParentSessionId := ASourceId;
    Result.Title := Src.Title + ' (fork)';
    Result.SaveMeta;
  finally
    Src.Free;
  end;
end;

function CreatePersistedSession(const AHome, ARoot, AId: string): TSession;
begin
  RequireValidSessionId(AId, 'CreatePersistedSession');
  Result := TSession.Create(AId, ARoot);
  Result.EnablePersist(AHome, EncodeWorkspaceKey(ARoot));
  Result.SaveMeta;
end;

function SessionExists(const AHome, AWorkspaceKey, ASessionId: string): Boolean;
var
  Dir, MetaP, EventsP: string;
begin
  if (ASessionId = '') or (AWorkspaceKey = '') then
    Exit(False);
  Dir := SessionPersistPath(AHome, AWorkspaceKey, ASessionId);
  if not IsDir(Dir) then
    Exit(False);
  MetaP := PathJoin2(Dir, 'meta.json');
  EventsP := PathJoin2(Dir, 'events.jsonl');
  Result := Exists(MetaP) or Exists(EventsP) or IsDir(Dir);
end;

function OpenOrCreateSession(const AHome, ARoot, ASessionId: string): TSession;
var
  WKey: string;
  Id: string;
begin
  Id := ASessionId;
  if Id = '' then
    Id := NewSessionId
  else
    RequireValidSessionId(Id, 'OpenOrCreateSession');
  WKey := EncodeWorkspaceKey(ARoot);
  if SessionExists(AHome, WKey, Id) then
    Result := LoadSession(AHome, WKey, Id)
  else
    Result := CreatePersistedSession(AHome, ARoot, Id);
end;

function NewSessionId: string;
var
  Ts: string;
  Tick: UInt64;
begin
  { 可排序前缀：时间紧凑 + tick，避免依赖 SysUtils GUID }
  Ts := FormatDateTime('%Y%m%dT%H%M%S', DateTimeNow);
  Tick := GetTickCount64 mod 1000000;
  Result := 's-' + Ts + '-' + IntToStr(Tick);
end;

function TryPeekSessionMeta(const AHome, AWorkspaceKey, ASessionId: string;
  out M: TSessionMeta; out Err: string): Boolean;
var
  MetaP, MetaText: string;
begin
  M.Id := '';
  M.WorkspaceKey := '';
  M.Root := '';
  M.Title := '';
  M.EventCount := 0;
  M.MessageCount := 0;
  M.UpdatedAt := '';
  M.Hidden := False;
  Err := '';
  if not IsValidSessionId(ASessionId) then
  begin
    Err := 'invalid session id';
    Exit(False);
  end;
  MetaP := PathJoin2(SessionPersistPath(AHome, AWorkspaceKey, ASessionId), 'meta.json');
  if not Exists(MetaP) then
  begin
    Err := 'meta.json missing';
    Exit(False);
  end;
  MetaText := ReadFileText(MetaP);
  if not TryMetaFromJSON(MetaText, M, Err) then
    Exit(False);
  if M.Id = '' then
    M.Id := ASessionId;
  if M.WorkspaceKey = '' then
    M.WorkspaceKey := AWorkspaceKey;
  Result := True;
end;

function DeleteSession(const AHome, AWorkspaceKey, ASessionId: string): Boolean;
var
  Dir: string;
begin
  Result := False;
  if not IsValidSessionId(ASessionId) then
    Exit;
  if AWorkspaceKey = '' then
    Exit;
  Dir := SessionPersistPath(AHome, AWorkspaceKey, ASessionId);
  if not IsDir(Dir) then
    Exit;
  try
    RemoveAll(Dir);
  except
    on E: ECore do
      Exit(False);
  end;
  Result := not IsDir(Dir);
end;

function RenameSession(const AHome, AWorkspaceKey, ASessionId,
  ANewTitle: string): Boolean;
var
  M: TSessionMeta;
  Err: string;
begin
  Result := False;
  if (ANewTitle = '') or (AWorkspaceKey = '') then
    Exit;
  if not IsValidSessionId(ASessionId) then
    Exit;
  if not TryPeekSessionMeta(AHome, AWorkspaceKey, ASessionId, M, Err) then
    Exit;
  if M.Title = ANewTitle then
    Exit(True);
  M.Title := ANewTitle;
  try
    WriteFileText(PathJoin2(SessionPersistPath(AHome, AWorkspaceKey,
      ASessionId), 'meta.json'), MetaToJSON(M));
  except
    on E: ECore do
      Exit(False);
  end;
  Result := True;
end;

function CountEventLinesOnDisk(const AHome, AWorkspaceKey, ASessionId: string): Integer;
var
  Path: string;
  Lines: TStringArray;
  I: Integer;
begin
  Result := 0;
  if not IsValidSessionId(ASessionId) then
    Exit;
  Path := PathJoin2(SessionPersistPath(AHome, AWorkspaceKey, ASessionId), 'events.jsonl');
  if not Exists(Path) then
    Exit;
  Lines := ReadFileLines(Path);
  for I := 0 to High(Lines) do
    if Trim(Lines[I]) <> '' then
      Inc(Result);
end;

function DiskHasMoreEvents(const AHome, AWorkspaceKey, ASessionId: string;
  ALoaded: Integer): Boolean;
var
  MetaP, MetaText, Err: string;
  M: TSessionMeta;
begin
  Result := False;
  if not IsValidSessionId(ASessionId) then
    Exit;
  { 优先读 meta.json 的 event_count（小文件）；meta 缺失/损坏时回退行数统计 }
  MetaP := PathJoin2(SessionPersistPath(AHome, AWorkspaceKey, ASessionId), 'meta.json');
  if Exists(MetaP) then
  begin
    MetaText := ReadFileText(MetaP);
    if TryMetaFromJSON(MetaText, M, Err) then
    begin
      Result := M.EventCount > ALoaded;
      Exit;
    end;
  end;
  Result := CountEventLinesOnDisk(AHome, AWorkspaceKey, ASessionId) > ALoaded;
end;

end.
