unit code888.session.core;
{**
 * session.core — L2 核心会话（消息轨/Budget/绑定/持久/Event重放）。
 * 单职责：纯数据层，零 git 迁移逻辑，零项目聚合。
 * 目标拆分：原 code888.session 单文件三合一 → core / migration / project
 * 本单元承载 §1；migration/project 另单元寄宿。
 * IO 只经 nextpas.core.fs；字符串/环境经 nextpas.core.*。
 * 禁止 uses FPC SysUtils / Classes。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.bytes.ops,
  nextpas.core.checksum.crc32,
  nextpas.core.encoding,
  nextpas.core.exception,
  nextpas.core.fs,
  nextpas.core.id.uuid,
  nextpas.core.id.v7.monotonic,
  nextpas.core.io,
  nextpas.core.io.base,
  nextpas.core.json,
  nextpas.core.json.builder,
  nextpas.core.json.value,
  nextpas.core.json.types,
  nextpas.core.platform.env,
  nextpas.core.sync,
  nextpas.core.text.builder,
  nextpas.core.text.conv,
  nextpas.core.text.utf8,
  nextpas.core.text.view,
  nextpas.core.time,
  code888.protocol,
  code888.protocol.types,
  code888.session.pure,
  code888.session.replayindex,
  code888.version;

type
  { 纯规则下沉 pure 叶（本单元仅别名 + inline 转发；枚举值透传见下 const 节） }
  TSessionLife = code888.session.pure.TSessionLife;
  TAckMode = code888.session.pure.TAckMode;
  ESessionError = code888.session.pure.ESessionError;
  EBudgetExhausted = code888.session.pure.EBudgetExhausted;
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

  TSessionBudget = code888.session.pure.TSessionBudget;

  { 枚举值透传（pure 单源；Pascal 枚举标识符不随类型别名透传） }
const
  slIdle: TSessionLife = code888.session.pure.slIdle;
  slActive: TSessionLife = code888.session.pure.slActive;
  slSuspended: TSessionLife = code888.session.pure.slSuspended;
  slCompacting: TSessionLife = code888.session.pure.slCompacting;
  slTerminated: TSessionLife = code888.session.pure.slTerminated;
  amFireAndForget: TAckMode = code888.session.pure.amFireAndForget;
  amAwaitAck: TAckMode = code888.session.pure.amAwaitAck;

  kSessionHistoryMaxSourceBytes = 64 * 1024 * 1024;
  kSessionHistoryMaxPageMessages = 256;
  kSessionHistoryMaxPageBytes = 4 * 1024 * 1024;

type
  TSessionHistoryMessageList = code888.session.pure.TMessageList;

  { Owns one immutable WAL prefix. Payload views stay valid until Free;
    returned messages own their data and page cursors are reader-local. }
  TSessionHistoryReader = class
  private
    FText: string;
    FToken: string;
    FHistory: TFoldMessageViewArray;
    { Keep raw WAL paths behind OpenSessionHistoryReader's validation. }
    constructor CreateSnapshot(const APath: string);
  public
    function ReadPage(const ACursor: string; AMaxMessages, AMaxPayloadBytes: Integer;
      out AMessages: TSessionHistoryMessageList; out ANextCursor: string;
      out AMore: Boolean; out AErr: string): Boolean;
  end;

  TSessionMeta = record
    Id: string;
    WorkspaceKey: string;
    Root: string;
    Title: string;
    EventCount: Integer;
    MessageCount: Integer;
    UpdatedAt: string;
    Hidden: Boolean;
    BoundWorktreeId: string;
    SandboxProfile: string;
    SandboxMode: string;
    ProviderName: string;
    { T-23 模型选择（'' = 沿 provider 缺省；旧档缺键同义）：
      model 为线上模型名，effort ∈ ''|low|medium|high。 }
    ModelName: string;
    Effort: string;
    ParentSessionId: string;
    ProjectId: string;
    { SESSION-TREE 摘要行只读面（对照 grok-build `SessionPickerEntry`
      lastTurnSummary/numMessages 义：写入侧从消息轨派生并随 meta 落盘，
      列表侧零 IO 取用；不重放 events、不持可写 Session）。
      LastUserText = 末条 user 文本（≤ kMetaLastUserChars 字符，UTF-8 安全
      截断；'' = 该会话无 user 文本）；Rounds = user 轮数（一条 user 消息
      记一轮，grok `turn_count` 同口径；-1 = 旧档未供给，调用方省去该段）。 }
    LastUserText: string;
    Rounds: Integer;
    { LR-44: meta format version. Missing in 0.1.x = 1; future > current is
      refused by TryMetaFromJSON. }
    FormatVersion: Integer;
    { A05d: session budget limits are persisted so `usage` can report the
      configured allowance before any budget_updated event exists. 0 = no
      limit (legacy meta missing both keys reads as 0). }
    BudgetTokensLimit: Int64;
    BudgetToolsLimit: Int64;
    { A05e: consumed budget counters persist with the same meta write so a
      resumed session continues from its real spend (legacy missing keys = 0).
      Reserved counters stay runtime-only (crash leftovers are not usage). }
    BudgetTokensUsed: Int64;
    BudgetToolsUsed: Int64;
  end;

  TSessionMetaArray = array of TSessionMeta;

  { T-11/T-13 装载观测面（单遍装载的可验证形状）：事件文件读次数、信封解析
    行数、append 总数、实际物化（payload 解码）次数、未物化跳过数、marker 数、
    折叠产出轨条数（marker 规则后、2000 消息窗裁剪前；全量装载时 = 历史条数，
    续折时 = 起折轨长 + 本批 append 数）。
    形状不变量：常态 EventFileReads = 1（events.jsonl 全文只读一次；续折保真
    回退路径 +1，即二次读）；MessageAppends = MessagePayloadParses +
    MessagePayloadSkipped（T-13 窗口化后窗内才解码，窗外只留视图）。 }
  TSessionLoadStats = record
    EventFileReads: Integer;
    EventLinesParsed: Integer;
    MessageAppends: Integer;
    MessagePayloadParses: Integer;
    MessagePayloadSkipped: Integer;
    MarkersFolded: Integer;
    FoldedMessages: Integer;
    { T-12 旁车观测：本会话打开/重建计数（健康视图可查）。
      Hits = 命中 events.idx 快速打开；Rebuilds = 全量装载后回写索引；
      Stale = 索引存在但不可用（损坏/缩小/替换/torn 尾巴）。 }
    ReplayIndexHits: Integer;
    ReplayIndexRebuilds: Integer;
    ReplayIndexStale: Integer;
  end;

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
    RetryNote: string;
    RetryRemainMs: Int64;
    { T-23 选择快照（状态栏/续跑继承同一读面） }
    ModelName: string;
    Effort: string;
    { R-B61：本轮失败原因（`[tbeHttp] HTTP 500 …` 形；空 = 无/当轮未失败）。
      由桥在终态快照写入点从 TRuntimeBridge.ErrorText 带入；只在 State=Failed
      时上状态栏（陈旧错误比没有更糟，非失败态一律不显示）。
      加字段而非加端口方法：record 整体赋值，四个 ISnapshotPort 实现方零改。 }
    ErrorText: string;
    { R-B62：失败归属——失败轮里最后一条 user 消息的 Id（'' = 未归属）。
      对话流据此在该轮的折叠块头显示 ✗ 与原因。**不写 message 轨**：
      mrSystem 消息会被转发给 provider（reqmapping），把错误塞进会话会污染
      下一轮请求上下文，故只做展示归属。 }
    ErrorAtMsgId: string;
  end;

  { R-B84：事件追加观察者（服务端镜像缝）。会话每次**新增**事件（载入/回放
    不走 AppendEvent）后回调一次，让 codeServer888 把持久真相镜像进实时通道
    （EventHub 环 + 连接推送）。单源不变：真相仍只有 events.jsonl 一份，
    观察者只读不写、不参与持久化；nil（TUI/CLI 本进程）= 零变化零成本。 }
  TSessionEventObserver = procedure(const ASessionId, AKind, APayload: string) of object;

  TSession = class
  private
    { 身份/展示 }
    FId: string;
    FRoot: string;
    FWorkspaceKey: string;
    FTitle: string;
    { 消息轨 }
    FMessages: array of TMessage;
    { Event 轨 + 重放游标（增量缓存：已消费物理行/字节） }
    FEvents: array of TEvent;
    FLoadedLines: Integer;
    FLoadedSize: Int64;
    { T-11 单遍折叠标记：True = FMessages/FLife/FBoundWorktreeId 已是
      全量事件轨的折叠结果（LoadEventsFromDisk 单遍装载产出）。
      任何改变消息轨/事件轨的动作（AppendMessage/AppendEvent/Compact/
      DropRolledBack）与增量分批装载都置 False → Rebuild/Apply* 回退旧路
      （重读或内存窗口重放），语义与旧「每次重来一遍」一致。 }
    FFoldCurrent: Boolean;
    { T-11 折叠累加器：跨批次续折（增量追尾不再重读全文） }
    FFoldState: TFoldState;
    { T-11 装载观测面（形状可验证；语义见 TSessionLoadStats 注释） }
    FLoadStats: TSessionLoadStats;
    { Budget }
    FBudget: TSessionBudget;
    { 生命周期 }
    FLife: TSessionLife;
    { 工作树绑定/执行上下文/归属 }
    FBoundWorktreeId: string;
    FSandboxProfile: string;
    FSandboxMode: string;
    FProviderName: string;
    FModelName: string;
    FEffort: string;
    FParentSessionId: string;
    FProjectId: string;
    { 持久 }
    FPersistDir: string;
    FPersist: Boolean;
    { R912：只读装载（session verify）。True 时装载路径禁止任何磁盘写：
      不建目录、不截断 torn tail、不删/重建 events.idx。默认 False，
      LoadSession 等既有调用逐字不变。 }
    FReadOnlyLoad: Boolean;
    FEventFile: IFile;
    { LR-26: short critical-section writer lock file (events.jsonl.lock). }
    FEventLock: IFile;
    { P02: 会话活跃租约（.session.lock）。写/会话装载持有共享 flock；
      GC/delete 以独占 TryLock 判定活跃，进程退出内核自动释放，无陈旧标记。 }
    FLease: IFile;
    FSyncPending: Integer;
    { P0 锁外落盘：WAL 行装配队列（锁内入队，锁外批量刷盘，steal 零拷贝） }
    FPendingLines: TStringArray;
    FMetaDirty: Boolean;
    { P0 全量计数：WAL 事件总数（内存窗口截断后仍诚实；meta.EventCount 与
      NextId 序号源，不随窗口缩水，保证 id 唯一与 List/DiskHasMore 诚实） }
    FEventTotal: Int64;
    { R-B84 事件镜像缝：新增事件回调一次（nil = 无人听，零成本） }
    FEventObserver: TSessionEventObserver;
    { 锁外刷盘串行化（与 FMu 永不嵌套，防并发交错；只保护 FEventFile/FSyncPending） }
    FFlushMu: INativeMutex;
    { 杂项 }
    FSeq: Int64;
    FHidden: Boolean;
    FMu: INativeMutex;
    { 消息轨 }
    function CloneMessage(const M: TMessage): TMessage;
    procedure SetTitleValue(const ATitle: string);
    procedure SetHiddenValue(AHidden: Boolean);
    { 持久 }
    function EventsPath: string;
    function MetaPath: string;
    procedure EnsurePersistDir;
    { P0 锁外落盘 helpers（锁内仅序号/入队/行装配；IO 一律锁外） }
    function AssembleWALLine(const Ev: TEvent): string;
    procedure TrimEventsLocked;
    procedure TrimMessagesLocked;
    function SnapshotMetaLocked: TSessionMeta;
    procedure FlushPendingOutside(AForceSync: Boolean);
    { R901：析构前判「是否有未落盘的工作」（待写行 / meta 脏位 / 未 sync 字节） }
    function HasUnsavedPersistence: Boolean;
    procedure WriteMetaOutside(const AMeta: TSessionMeta; const AMetaPath: string);
    procedure RequireWritable(const Op: string);
    function NowTs: string;
    { keep-后缀折叠（compact 路径；规则单源 pure.FoldKeepLastMsgs） }
    procedure FoldKeepLast(AKeep: Integer);
    { keep-前缀折叠（回滚丢尾；规则单源 pure.FoldKeepFirstMsgs） }
    procedure FoldKeepFirst(AKeep: Integer);
    { T-11 单遍折叠入口（规则单源 code888.session.pure.FoldSessionEvents）：
      messages/life/bind 同环产出；失败转 ESessionCorrupt（行号取自 ALineNos）。
      ALineNos 与 AEvents 等长；空 = 内存路径（无行号文面）。 }
    procedure FoldEvents(const AEvents: array of TEvent;
      const ALineNos: array of Integer);
    { T-11 续折：从当前折叠累加器与消息轨继续折 AEvents（增量追尾路径）；
      FFoldCurrent 为假时由调用方改走全量折叠（无第二实现）。 }
    procedure FoldEventsExtend(const AEvents: array of TEvent;
      const ALineNos: array of Integer);
    { T-11 续折保真判定：消息轨被窗上限裁剪（全量条数 > 轨长）后，keep-前缀
      回滚 marker 需要已被裁掉的前缀 → 增量续折不可能与全量折叠同解。 }
    function FoldExtendNeedsFullRead(const AEvents: array of TEvent): Boolean;
    { T-11 保真回退：重读 events.jsonl 全文并全量折叠（= 旧磁盘重读径语义），
      仅在 FoldExtendNeedsFullRead 为真时走；一次额外全文读换同解。 }
    procedure FoldAllFromDiskLocked(const APath: string);
    { 折叠结果收口（life/bind/观测面/新鲜度标记） }
    procedure ApplyFoldOutcome(const AOutcome: TSessionFoldOutcome);
    { 折叠失败 → ESessionCorrupt（行号语义沿旧磁盘重建路径） }
    procedure RaiseFoldCorrupt(const AOutcome: TSessionFoldOutcome);
    { T-12 旁车快速打开：校验 events.idx + 最近快照 ring + 尾折；失败返回
      False（调用方走全量装载并重建索引）。只在全新 TSession 的首次装载调用。 }
    function TryLoadFromReplayIndex(const APath: string; ASize: Int64): Boolean;
    { 工作树绑定 }
    procedure EmitWorkspaceChanged(const AOp, AWorktreeId: string);
  public
    constructor Create(const AId: string; const ARoot: string = '');
    destructor Destroy; override;

    property Id: string read FId;
    { R-B84：事件镜像缝（服务端 BindLocal 装配；TUI/CLI 不设 = nil）。 }
    property EventObserver: TSessionEventObserver
      read FEventObserver write FEventObserver;
    property Root: string read FRoot write FRoot;
    property WorkspaceKey: string read FWorkspaceKey write FWorkspaceKey;
    property Title: string read FTitle write SetTitleValue;
    property ProjectId: string read FProjectId;
    procedure SetProjectId(const AProjectId: string);
    procedure RecordMoved(const AFromKey, ADstRoot: string; AWithChanges: Boolean = False);
    property Hidden: Boolean read FHidden write SetHiddenValue;
    property PersistDir: string read FPersistDir;
    property PersistEnabled: Boolean read FPersist;
    property Life: TSessionLife read FLife;
    { T-11 装载观测（只读；形状不变量见 TSessionLoadStats） }
    property LoadStats: TSessionLoadStats read FLoadStats;
    property BoundWorktreeId: string read FBoundWorktreeId;
    property ParentSessionId: string read FParentSessionId write FParentSessionId;
    property SandboxProfile: string read FSandboxProfile;
    property SandboxMode: string read FSandboxMode;
    property ProviderName: string read FProviderName;
    { T-23：会话生效模型/强度（'' = provider 缺省；RecordModelSelection 单写点） }
    property ModelName: string read FModelName;
    property Effort: string read FEffort;
    property Budget: TSessionBudget read FBudget;

    procedure EnablePersist(const AHome, AWorkspaceKey: string);
    procedure DisablePersist;
    { R102：AForceSync=True 时会调 FEventFile.Sync（真 fsync）。
      析构路径传 False：数据仍写进页缓存，进程退出不丢，只有掉电才丢；
      显式耐久确认（FlushAndAck）仍传 True，语义不变。
      依据：对照 grok-build 的 persist.rs 明确注释「No fsync: a record only
      matters within one kernel boot, and the page cache outlives a process
      restart」；codex/opencode 的会话写入同样不做逐条 fsync。
      动机：R101 实测一次 analyze 只写 3.6KB，却在繁忙磁盘上因强制 fsync
      等待 2.2 秒（同一二进制在 tmpfs 上 9ms）。 }
    procedure FlushPersist(const AForceSync: Boolean = True);
    { K6 耐久确认薄路径（pure 查询 + 既有 FlushPersist 复用；不新增落盘语义） }
    function FlushAndAck(AMode: TAckMode): Boolean;

    { 消息轨 }
    procedure AppendMessage(const Msg: TMessage);
    procedure AppendEvent(const Ev: TEvent);
    procedure RecordMessage(const Msg: TMessage; const ASource: string = 'session');
    function MessageCount: Integer;
    function EventCount: Integer;
    function GetMessage(Index: Integer): TMessage;
    function GetEvent(Index: Integer): TEvent;
    function SnapshotOf(const StateName: string): TSessionSnapshot;
    function NextId(const Prefix: string): string;

    { Budget }
    procedure InitBudget(ATokensLimit, AToolsLimit: Int64);
    { A05e：只改限额、保留已用/已预留计数（resume/限额重配用；新账户仍走
      InitBudget=清零）。 }
    procedure InitBudgetPreserveUsage(ATokensLimit, AToolsLimit: Int64);
    function BudgetRemainingTokens: Int64;
    function BudgetRemainingTools: Int64;
    function BudgetIsExhausted: Boolean;
    procedure BudgetReserve(ATokens, ATools: Int64);
    procedure BudgetCommitReserved;
    procedure BudgetAtomicRelease;
    procedure BudgetDeduct(ATokens, ATools: Int64);

    { 工作树绑定 }
    procedure BindWorktree(const AWorktreeId: string);
    procedure UnbindWorktree;
    procedure RecordExecContext(const AProfile, AMode: string);
    procedure RecordProvider(const AName: string);
    { T-23：模型/强度选择记录（变化才落盘；'' = 清回 provider 缺省） }
    procedure RecordModelSelection(const AModel, AEffort: string);

    { 生命周期/重放/持久 }
    procedure Compact(AKeepLast: Integer);
    { Wave 3 刀 10：回滚截断——丢尾部 ACount 条消息（turn 边界由调用方
      定），追加 EK_CHECKPOINT_ROLLED_BACK marker（Load 经 kept fold，
      不改写 jsonl）；ACount<=0 无操作；返回截断后保留数 }
    function DropRolledBack(ACount: Integer; const ACheckpointId,
      ALabel: string; AFSRestored, AGitRestored: Boolean): Integer;
    procedure Terminate;
    function LoadEventsFromDisk: Integer;
    { T-11 单遍装载后收口：折叠结果已在（FFoldCurrent，由 LoadEventsFromDisk
      单环产出）则只施加消息窗上限；未折叠（无持久/无文件/外部改动后）才从
      内存事件轨折叠（无行号 = 旧内存文面）。磁盘重读分支已删除。 }
    procedure RebuildMessagesFromEvents;
    procedure SaveMeta;
  end;

function Code888Home: string;
function EncodeWorkspaceKey(const LogicalRoot: string): string;
function SessionPersistPath(const AHome, AWorkspaceKey, ASessionId: string): string;
function SessionLifeToStr(L: TSessionLife): string; inline;

function IsValidSessionId(const AId: string): Boolean; inline;
procedure RequireValidSessionId(const AId, ACtx: string);

function LoadSession(const AHome, AWorkspaceKey, ASessionId: string): TSession;
{ R912：只读体检装载。与 LoadSession 同一条生产折叠路径，但禁止任何磁盘写
  （不建目录、不截断 torn tail、不删/重建 events.idx、析构不 flush）。
  用于 session verify；默认 LoadSession 行为逐字不变。 }
function LoadSessionReadOnly(const AHome, AWorkspaceKey,
  ASessionId: string): TSession;
function ForkSession(const AHome, ASourceId, ABeforeMessageId: string): TSession;
{ F-series Wave 4a: 命名 fork（ATitle='' 即默认 Title+' (fork)'；旧三参 ForkSession 薄转发，server/CLI 零改） }
function ForkSessionEx(const AHome, ASourceId, ABeforeMessageId, ATitle: string): TSession;
{ F-series Wave 1a: 事件行扫描单源（Fork/Cursor/Preview 读侧共用；行扫描零写盘，不抛错，由调用方定失败语义） }
type
  TSessionScanOutcome = (ssoOk, ssoBadJson, ssoKindRejected);
  TSessionScanResult = record
    Outcome: TSessionScanOutcome;
    Keep: Integer;    { 分支点 message id 所在物理行 1-based（含空白行计数）；未找到=0 }
    Total: Integer;   { 非空行数 }
    ErrLine: Integer; { 坏行物理行号 1-based；无=0 }
    Err: string;      { ssoBadJson=解析错文；ssoKindRejected=被拒 kind }
  end;
function SessionEventScanLines(const ALines: TStringArray; const ABeforeMessageId: string; AEnforceAdmitted: Boolean): TSessionScanResult;
{ F-series Wave 1a: 前缀字节装配（行原文 + #10；空白行保留，与扫描 Keep 同口径，字节前缀一致） }
function SessionEventPrefixBody(const ALines: TStringArray; AKeep: Integer): string;
{ F-series Wave 1b: 会话元匹配谓词单源（id/title 大小写折叠子串；Needle 须调用方预折叠 LowerCase(Trim)；空 needle 即 True；隐藏不过滤，由调用方按需过滤；调用方：index.SessionIndexFind + 门面 CollectSearchMatches，同谓词互链见 CONTRACT §6.6.2 FH-C） }
function SessionMetaMatchesQuery(const M: TSessionMeta; const Needle: string): Boolean;
{ F-series Wave 1c: 分支直系查询（同桶 parent 链一跳，含隐藏；读侧抽出供归档/分支列表复用） }
function ListForkChildren(const AHome, AWorkspaceKey, AParentId: string): TSessionMetaArray;
{ F-series Wave 1c: 分支后代收集纯面（单快照 fixpoint，与归档 BFS 同序；结果含 Seed 自身） }
procedure CollectForkDescendants(const AMetas: TSessionMetaArray; const ASeedId: string; out AIds: TStringArray);
{ F-series Wave 1d: fork 调用前只读预览（零写盘；与 ForkSession 同错字面，不抛错，以 Boolean+Err 返回） }
type
  TForkPreview = record
    Found: Boolean;   { 分支点找到 }
    Keep: Integer;
    Total: Integer;
    Admitted: Boolean;{ 前缀内 kind 全许可 }
    Bytes: Int64;     { 前缀字节数 }
    Err: string;
  end;
function ForkPreview(const AHome, ASourceId, ABeforeMessageId: string; out P: TForkPreview): Boolean;
function LoadSessionById(const AHome, ASessionId: string): TSession;
{ A05d：只读解析变体（`usage` 等纯读命令用；与可写变体同一路径解析，
  但装载后任何字段变化都不落盘——meta.updated_at 不被读操作刷新）。 }
function LoadSessionByIdReadOnly(const AHome, ASessionId: string): TSession;
{ R168：只读解析会话 root（与 LoadSessionById 同一“最近更新”选择规则），
  不装载事件；用于 daemon RPC 前的跨工作区守卫。未找到/坏 id → False。 }
function TrySessionRootById(const AHome, ASessionId: string;
  out ARoot: string): Boolean;
{ R908：工作区优先解析。当前工作区存在同 id 会话（目录在即算，含损坏档，
  避免损坏时静默漂到别的 workspace）→ 只认本地；本地没有 → 回退既有
  跨 workspace 全枚举（保留 `-r` / 全局快照的便利语义）。
  用于 rewind/recover/replay 等「会作用于本地会话」的命令。 }
function LoadSessionByIdInWorkspace(const AHome, AWorkspaceKey,
  ASessionId: string): TSession;
{ A05d：工作区优先解析的只读变体（`usage` 用）。 }
function LoadSessionByIdInWorkspaceReadOnly(const AHome, AWorkspaceKey,
  ASessionId: string): TSession;
function ListSessions(const AHome, AWorkspaceKey: string; AIncludeHidden: Boolean = False): TSessionMetaArray;
function ListSessionsRecent(const AHome, AWorkspaceKey: string; ALimit: Integer; AIncludeHidden: Boolean = False): TSessionMetaArray;
procedure SortSessionsByUpdatedDesc(var Arr: TSessionMetaArray);
function FindRecentSessionId(const AHome, AWorkspaceKey: string): string;
function CreatePersistedSession(const AHome, ARoot, AId: string): TSession;
function SessionExists(const AHome, AWorkspaceKey, ASessionId: string): Boolean;
function OpenOrCreateSession(const AHome, ARoot, ASessionId: string): TSession;
function NewSessionId: string;
function DeleteSession(const AHome, AWorkspaceKey, ASessionId: string): Boolean;
function EmptySessionBudget: TSessionBudget; inline;
{ SESSION-TREE 摘要行只读面派生（纯函数，门测可直驱）：从消息轨取
  末条 user 首个 pkText 文本（UTF-8 安全截断至 kMetaLastUserBytes）与
  user 轮数。写侧唯一调用点 = SnapshotMetaLocked（锁内、随 meta 落盘），
  读侧（ListRecent/左树）零 IO 取用。对照 grok-build
  `SessionPickerEntry.lastTurnSummary`（写侧派生、随列表载荷下发），
  拒其 `CardDetail.turn_count` 的「展开时读 transcript」路径。 }
procedure SessionSummaryFromMessages(const AMessages: array of TMessage;
  out ALastUserText: string; out ARounds: Integer); inline;
{ Budget 纯规则（B102 起公开以便门测直驱，实现零改动；TSession 方法仅委托） }
function BudgetTokensRemainingOf(const B: TSessionBudget): Int64; inline;
function BudgetToolsRemainingOf(const B: TSessionBudget): Int64; inline;
procedure CheckBudgetFit(const B: TSessionBudget; ATokens, ATools: Int64); inline;
function MetaToJSON(const M: TSessionMeta): string;
function TryMetaFromJSON(const Json: string; out M: TSessionMeta; out Err: string): Boolean;
function TryPeekSessionMeta(const AHome, AWorkspaceKey, ASessionId: string; out M: TSessionMeta; out Err: string): Boolean;
{ P02：活跃租约探测（.session.lock 存在且独占 TryLock 失败即活跃；
  文件缺失=无持有者；无法建立探测=按活跃 fail-closed）。 }
function SessionIsActive(const AHome, AWorkspaceKey, ASessionId: string): Boolean;
function RenameSession(const AHome, AWorkspaceKey, ASessionId, ANewTitle: string): Boolean;
function CountEventLinesOnDisk(const AHome, AWorkspaceKey, ASessionId: string): Integer;
function DiskHasMoreEvents(const AHome, AWorkspaceKey, ASessionId: string; ALoaded: Integer): Boolean;
{ W1 torn-tail 半行判定与配平检查（纯谓词，无 IO；实现见 IsBlankEventLine 附近） }
function IsTornTailLine(const S: string): Boolean;
function BalancedBracesLine(const S: string): Boolean;
{ W1 窗/全量口径：EventCount/GetEvent 为内存窗口（最新 2000），
  SnapshotOf.EventCount/meta.event_count/FEventTotal/NextId 为 WAL 全量。
  DiskHasMoreEvents 的 ALoaded 必须传全量口径（SnapshotOf.EventCount/meta.event_count/
  FEventTotal/WAL 行数），禁传 EventCount 窗口值（截窗会话会误判历史不完整而反复
  reload）。Server 跨连接 reload 判定传 SnapshotOf.EventCount 全量。 }
{ K6 耐久纯规则（无 IO/无锁/无时钟；TSession.FlushAndAck 仅委托） }
function AckNeedsSync(AMode: TAckMode): Boolean; inline;
function BarrierNeedsSync(APendingLines: Integer; AMetaDirty, AForceSync: Boolean): Boolean; inline;
function AckQuery(AMode: TAckMode; APendingLines: Integer; AMetaDirty, AForceSync: Boolean): Boolean; inline;
{ 目录 OwnerOnly 纯检查（mode 位 → bool；执行侧权限仍经既有 MkdirAll/落盘） }
function IsOwnerOnlyMode(AModeBits: LongWord): Boolean; inline;
{ Fork 许可谓词（单源委托 pure→phase 相位映射；未知 kind 不默许；复制路径不动） }
function IsForkAdmittedKind(const AKind: string): Boolean; inline;
{ W2 会话非空谓词单源（picker/左树同口径：空会话无恢复价值；MessageCount 为内存窗口径） }
function SessionMetaHasMessages(const M: TSessionMeta): Boolean; inline;
{ W3 S6 删文件单源（空 path 即 False；缺失亦 True；删败 False；异常 False） }
function DropFileIfExists(const APath: string): Boolean;
{ S-T1 事件真分页（afterSeq 追尾；只读；limit+1 探边；非法即空游标从头） }
function SessionEventListPaged(const AHome, AWorkspaceKey, ASessionId: string;
  AAfterSeq: Int64; ALimit: Integer; out ANextSeq: Int64;
  out AMore: Boolean): TStringArray;

{ Read-only factory; failures return nil + reason, including malformed WAL.
  Call after flushing pending events. No sidecar/meta/lease files are written. }
function OpenSessionHistoryReader(const AHome, AWorkspaceKey, ASessionId: string;
  out AErr: string): TSessionHistoryReader;

implementation

{ R132：**进程内租约表**——同一进程里可以有多个 TSession 指向同一会话目录
  （例如「一个写、一个跟随读」是合法用法，见 test_session 的 T-11 追尾用例）。

  flock 是**按 open file description** 而非按进程判定的：同一进程里对同一
  路径再开一个 fd 做 LOCK_EX|LOCK_NB 同样会失败。所以无法靠 flock 本身
  区分「同进程的另一实例」与「另一个进程」。

  这里自己记一份进程内持有表：第一次拿到独占锁的实例登记路径；
  后续同进程实例发现路径已在表内，就**不再重复加锁**（它受同一把锁保护）。
  真正的跨进程竞争者仍会被 TryLock 挡下并收到 `session is busy`。 }
var
  GLockedPaths: TStringArray;

function HeldInProcess(const APath: string): Boolean;
var
  I: Integer;
begin
  Result := False;
  for I := 0 to High(GLockedPaths) do
    if GLockedPaths[I] = APath then
      Exit(True);
end;

procedure AddHeldInProcess(const APath: string);
begin
  if HeldInProcess(APath) then
    Exit;
  SetLength(GLockedPaths, Length(GLockedPaths) + 1);
  GLockedPaths[High(GLockedPaths)] := APath;
end;

procedure DropHeldInProcess(const APath: string);
var
  I, W: Integer;
begin
  W := 0;
  for I := 0 to High(GLockedPaths) do
    if GLockedPaths[I] <> APath then
    begin
      GLockedPaths[W] := GLockedPaths[I];
      Inc(W);
    end;
  SetLength(GLockedPaths, W);
end;

const
  EventSyncBatch = CODE888_EVENT_SYNC_BATCH;
  { P0 内存上限 2000 事件：内存窗口按快照截断（WAL 全量，导出经 WAL 回放无损） }
  SessionMemCap = 2000;
  { 消息轨同窗上限 2000：防长会话线性泄漏；与事件窗同量级 }
  SessionMsgCap = 2000;
  { 截断滞后 256：摊销搬运，锁内平均 <10 次引用移动 }
  SessionTrimSlack = 256;
  { T-12 快照节律（卡面冻结：每 4096 事件一条；收尾补一条） }
  ReplaySnapshotEvery = 4096;
  { T-12 快速打开尾折上限：快照之后的事件超过此数即全量重建，
    防「索引长期不重开」把快路退化成慢路（63k 夹具全量 15 个快照）。 }
  ReplayMaxTail = 32768;

{ 纯规则薄转发（实现单源 code888.session.pure；本单元零重复实现） }
procedure SessionSummaryFromMessages(const AMessages: array of TMessage;
  out ALastUserText: string; out ARounds: Integer); inline;
begin
  code888.session.pure.SessionSummaryFromMessages(AMessages, ALastUserText, ARounds);
end;

{ Budget 纯规则薄转发（实现单源 pure） }
function BudgetTokensRemainingOf(const B: TSessionBudget): Int64; inline;
begin
  Result := code888.session.pure.BudgetTokensRemainingOf(B);
end;

function BudgetToolsRemainingOf(const B: TSessionBudget): Int64; inline;
begin
  Result := code888.session.pure.BudgetToolsRemainingOf(B);
end;

procedure CheckBudgetFit(const B: TSessionBudget; ATokens, ATools: Int64); inline;
begin
  code888.session.pure.CheckBudgetFit(B, ATokens, ATools);
end;

{ 空行判定零拷贝：view 切片无 Trim 拷贝分配，复用 text.view 单源 }
function IsBlankEventLineView(const S: TStringView): Boolean; inline;
begin
  Result := S.Trim.IsEmpty;
end;

function IsBlankEventLine(const S: string): Boolean; inline;
begin
  Result := IsBlankEventLineView(TStringView.FromStr(S));
end;

{ 花括号配平检查（字符串/转义感知；纯谓词，无 IO） }
function BalancedBracesView(const S: TStringView): Boolean;
var
  I: SizeUInt;
  Depth: Integer;
  InStr, Esc: Boolean;
  C: Byte;
begin
  Depth := 0;
  InStr := False;
  Esc := False;
  I := 0;
  while I < S.Len do
  begin
    C := Byte(S.Data[I]);
    Inc(I);
    if InStr then
    begin
      if Esc then
        Esc := False
      else if C = Ord('\') then
        Esc := True
      else if C = Ord('"') then
        InStr := False;
      Continue;
    end;
    if C = Ord('"') then
      InStr := True
    else if C = Ord('{') then
      Inc(Depth)
    else if C = Ord('}') then
    begin
      Dec(Depth);
      if Depth < 0 then
        Exit(False);
    end;
  end;
  Result := (Depth = 0) and not InStr;
end;

function BalancedBracesLine(const S: string): Boolean;
begin
  Result := BalancedBracesView(TStringView.FromStr(S));
end;

function IsTornTailLineView(const S: TStringView): Boolean;
begin
  Result := (S.Len > 0) and (S.Data[0] = '{') and not IsBlankEventLineView(S) and
    not BalancedBracesView(S);
end;

function IsTornTailLine(const S: string): Boolean;
begin
  Result := IsTornTailLineView(TStringView.FromStr(S));
end;

{ T-11 单遍行迭代器（零拷贝行 view）。
  行语义 ≡ FsReadFileLines（core 单源判据）：
    · '\n' 切分；非空行剥离单个紧邻 '\r'（孤立 '\r' 不切分）；
    · 无尾换行的余部自成一行；空文本 0 行。
  差别只在**不物化 63k 行中间串**：全文一份（FText 持有生命周期），
  每行取切片；行号 = 物理行号（空行计入），与旧 `Lines[I] → I+1` 逐字同。
  行数即迭代计数：装载只扫一遍（不再用 `CountChar` 预扫全文件只为拿 Total，
  10.9 MB 夹具上那是 24~38M Ir 的纯第二遍）；`AtLastLine` 用剩余跨度判尾行，
  不依赖总行数。 }
type
  TEventLineIter = record
    FText: string;
    FCur: TStringView;
    FIdx: Integer;
    FBaseLen: Integer;
    FLineStart: Int64;
    FLineBytes: Integer;
    procedure Init(const AText: string);
    function Next(out ALine: TStringView): Boolean;
    { 已产出行数；迭代结束后即物理总行数 }
    property Total: Integer read FIdx;
    { 当前行号（1 基；仅 Next 返回真后有效） }
    property LineNo: Integer read FIdx;
    { 当前行在全文中的起始字节偏移与原始字节数（含行尾 '\n'/'\r\n'） }
    property LineStart: Int64 read FLineStart;
    property LineBytes: Integer read FLineBytes;
    { 刚返回的行是否为文件最后一行（其后无剩余字节） }
    function AtLastLine: Boolean;
  end;

procedure TEventLineIter.Init(const AText: string);
begin
  FText := AText;
  FCur := TStringView.FromStr(FText);
  FIdx := 0;
  FBaseLen := System.Length(FText);
  FLineStart := 0;
  FLineBytes := 0;
end;

function TEventLineIter.Next(out ALine: TStringView): Boolean;
var
  Before: Integer;
begin
  if FCur.Len = 0 then
  begin
    ALine := TStringView.Empty;
    Exit(False);
  end;
  Before := FCur.Len;
  FLineStart := Int64(FBaseLen - Before);
  ViewSplitLine(FCur, ALine);
  { FCur 已剥掉本行（含 '\n' 与紧邻 '\r'），长度差即原始行字节数 }
  FLineBytes := Before - FCur.Len;
  Inc(FIdx);
  Result := True;
end;

function TEventLineIter.AtLastLine: Boolean;
begin
  Result := FCur.Len = 0;
end;

constructor TSessionHistoryReader.CreateSnapshot(const APath: string);
var
  F, WriterLock: IFile;
  Size: Int64;
  It: TEventLineIter;
  Line: TStringView;
  Env: TEventEnvelopeView;
  Views: array of TFoldEventView;
  Count, Cap: Integer;
  Err: string;
  Outcome: TSessionFoldOutcome;
begin
  inherited Create;
  if APath = '' then
  begin
    FText := '';
    FToken := UuidV7MonotonicRaw.ToStringNoDash;
    FHistory := nil;
    Exit;
  end;
  { Cooperate with the existing WAL writer without creating any lock file.
    The captured initial size excludes later append-only writes. }
  if FileExists(APath + '.lock') then
  begin
    WriterLock := Open(APath + '.lock', [fmRead]);
    if not WriterLock.TryLock(flkShared) then
      raise ESessionOpFailed.Create('session history: WAL writer busy; retry');
  end;
  F := Open(APath, [fmRead]);
  Size := F.Size;
  if (Size < 0) or (Size > kSessionHistoryMaxSourceBytes) then
    raise ESessionOpFailed.Create('session history: WAL exceeds 64 MiB source limit');
  SetLength(FText, SizeInt(Size));
  if Size > 0 then
    ReadFull(F, FText[1], SizeUInt(Size));
  F := nil;
  WriterLock := nil;
  FToken := UuidV7MonotonicRaw.ToStringNoDash;
  It.Init(FText);
  Views := nil;
  Count := 0;
  Cap := 0;
  while It.Next(Line) do
  begin
    if IsBlankEventLineView(Line) then Continue;
    if not TryEventEnvelopeFromView(Line, Env, Err) then
      raise ESessionCorrupt.CreateAtLine('session history: bad event JSON: ' + Err,
        It.LineNo);
    if Count = Cap then
    begin
      if Cap = 0 then Cap := 64 else Cap := Cap * 2;
      SetLength(Views, Cap);
    end;
    Views[Count].Kind := Env.KindId;
    Views[Count].Payload := Env.Payload;
    Views[Count].LineNo := It.LineNo;
    Inc(Count);
  end;
  SetLength(Views, Count);
  if not FoldSessionEventViewsHistory(Views, FHistory, Outcome) then
    raise ESessionCorrupt.CreateAtLine('session history: ' + Outcome.Err,
      Outcome.LineNo);
end;

function OpenSessionHistoryReader(const AHome, AWorkspaceKey, ASessionId: string;
  out AErr: string): TSessionHistoryReader;
var
  EventsPath, MetaText: string;
  Meta: TSessionMeta;
  Doc: IJsonDocument;
  Root, EventsValue, MessagesValue: TJsonValue;
begin
  Result := nil;
  AErr := '';
  if (AHome = '') or (AWorkspaceKey = '') or
    (not IsValidSessionId(ASessionId)) then
  begin
    AErr := 'session history: invalid address';
    Exit;
  end;
  try
    EventsPath := PathJoin2(SessionPersistPath(AHome, AWorkspaceKey,
      ASessionId), 'events.jsonl');
    if Exists(EventsPath) then
      Result := TSessionHistoryReader.CreateSnapshot(EventsPath)
    else
    begin
      MetaText := ReadFileText(PathJoin2(SessionPersistPath(AHome,
        AWorkspaceKey, ASessionId), 'meta.json'));
      if not TryMetaFromJSON(MetaText, Meta, AErr) then Exit;
      Doc := JsonParse(MetaText);
      Root := Doc.Root;
      EventsValue := Root.ObjectGet('event_count');
      MessagesValue := Root.ObjectGet('message_count');
      if (EventsValue.Kind = jnkInt) and (EventsValue.AsInt = 0) and
        (MessagesValue.Kind = jnkInt) and (MessagesValue.AsInt = 0) then
        Result := TSessionHistoryReader.CreateSnapshot('')
      else
        AErr := 'session history: missing WAL for nonempty or unknown session';
    end;
  except
    on E: Exception do AErr := E.Message;
  end;
end;

function TSessionHistoryReader.ReadPage(const ACursor: string;
  AMaxMessages, AMaxPayloadBytes: Integer; out AMessages: TSessionHistoryMessageList;
  out ANextCursor: string; out AMore: Boolean; out AErr: string): Boolean;
var
  Prefix, PosText, DecodeErr: string;
  Position: Int64;
  Start, Stop, I, UsedBytes: Integer;
  Page: TMessageList;
begin
  Result := False;
  AMessages := nil;
  ANextCursor := ACursor;
  AMore := False;
  AErr := '';
  if (AMaxMessages < 1) or (AMaxMessages > kSessionHistoryMaxPageMessages) or
    (AMaxPayloadBytes < 1) or (AMaxPayloadBytes > kSessionHistoryMaxPageBytes) then
  begin
    AErr := 'session history: invalid page budget';
    Exit;
  end;
  Start := 0;
  Prefix := 'h1.' + FToken + '.';
  if ACursor <> '' then
  begin
    if System.Copy(ACursor, 1, Length(Prefix)) <> Prefix then
    begin
      AErr := 'session history: cursor belongs to another reader';
      Exit;
    end;
    PosText := System.Copy(ACursor, Length(Prefix) + 1, Length(ACursor));
    Position := StrToInt64Def(PosText, -1);
    if (Position < 0) or (Position > Length(FHistory)) or
      (IntToStr(Position) <> PosText) then
    begin
      AErr := 'session history: invalid cursor position';
      Exit;
    end;
    Start := Integer(Position);
  end;
  Stop := Start;
  UsedBytes := 0;
  while (Stop < Length(FHistory)) and (Stop - Start < AMaxMessages) do
  begin
    if FHistory[Stop].Payload.Len > SizeUInt(AMaxPayloadBytes - UsedBytes) then
    begin
      if Stop = Start then
      begin
        AErr := 'session history: message exceeds page byte budget (line ' +
          IntToStr(FHistory[Stop].LineNo) + ')';
        Exit;
      end;
      Break;
    end;
    Inc(UsedBytes, Integer(FHistory[Stop].Payload.Len));
    Inc(Stop);
  end;
  SetLength(Page, Stop - Start);
  for I := Start to Stop - 1 do
    if not TryMessageFromView(FHistory[I].Payload, Page[I - Start], DecodeErr) then
    begin
      AErr := 'session history: bad message payload: ' + DecodeErr +
        ' (line ' + IntToStr(FHistory[I].LineNo) + ')';
      Exit;
    end;
  AMessages := Page;
  ANextCursor := Prefix + IntToStr(Stop);
  AMore := Stop < Length(FHistory);
  Result := True;
end;

{ K6 耐久纯规则薄转发（实现单源 pure） }
function AckNeedsSync(AMode: TAckMode): Boolean; inline;
begin
  Result := code888.session.pure.AckNeedsSync(AMode);
end;

function BarrierNeedsSync(APendingLines: Integer; AMetaDirty,
  AForceSync: Boolean): Boolean; inline;
begin
  Result := code888.session.pure.BarrierNeedsSync(APendingLines, AMetaDirty, AForceSync);
end;

function AckQuery(AMode: TAckMode; APendingLines: Integer; AMetaDirty,
  AForceSync: Boolean): Boolean; inline;
begin
  Result := code888.session.pure.AckQuery(AMode, APendingLines, AMetaDirty, AForceSync);
end;

function IsOwnerOnlyMode(AModeBits: LongWord): Boolean; inline;
begin
  Result := code888.session.pure.IsOwnerOnlyMode(AModeBits);
end;

function IsForkAdmittedKind(const AKind: string): Boolean; inline;
begin
  Result := code888.session.pure.IsForkAdmittedKind(AKind);
end;

function SessionMetaHasMessages(const M: TSessionMeta): Boolean; inline;
begin
  Result := M.MessageCount > 0;
end;

function DropFileIfExists(const APath: string): Boolean;
begin
  Result := False;
  if APath = '' then
    Exit;
  try
    if not FileExists(APath) then
      Exit(True);
    if not DeleteFile(APath) then
      Exit(False);
  except
    on E: Exception do
      Exit(False);
  end;
  Result := True;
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

function EmptySessionBudget: TSessionBudget; inline;
begin
  Result := code888.session.pure.EmptySessionBudget;
end;

function SessionLifeToStr(L: TSessionLife): string; inline;
begin
  Result := code888.session.pure.SessionLifeToStr(L);
end;

{ LR-26: session events quota. Default 256 MiB; CODE888_SESSION_MAX_BYTES
  is a test/ops override (positive integer bytes). }
function SessionQuotaBytes: Int64;
var
  S: string;
  V: Int64;
begin
  S := Trim(string(platform_env_get_str('CODE888_SESSION_MAX_BYTES')));
  V := StrToInt64Def(S, 0);
  if V > 0 then
    Result := V
  else
    Result := Int64(256) * 1024 * 1024;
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
    raise ESessionOpFailed.Create('HOME is empty; set HOME or CODE888_HOME');
  Result := PathJoin2(Result, '.code888');
end;

function EncodeWorkspaceKey(const LogicalRoot: string): string;
begin
  if LogicalRoot = '' then
    Result := '_default'
  else
    Result := UrlEncode(LogicalRoot);
end;

function SessionPersistPath(const AHome, AWorkspaceKey, ASessionId: string): string;
begin
  Result := PathJoin([AHome, 'sessions', AWorkspaceKey, ASessionId]);
end;

function TSession.NowTs: string;
begin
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
  { R-B82：取消标记随消息克隆（否则落盘后内存轨丢标记）。 }
  Result.Cancelled := M.Cancelled;
  SetLength(Result.Parts, Length(M.Parts));
  for I := 0 to High(M.Parts) do
    Result.Parts[I] := M.Parts[I];
end;

function IsValidSessionId(const AId: string): Boolean; inline;
begin
  Result := code888.session.pure.IsValidSessionId(AId);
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
  FEventLock := nil;
  FLease := nil;
  FSyncPending := 0;
  FLoadedLines := 0;
  FLoadedSize := 0;
  { T-11：新建会话无折叠结果（装载路径单环折叠产出后才置真）；折叠累加器与
    装载观测面一并归零 }
  FFoldCurrent := False;
  FFoldState := Default(TFoldState);
  FLoadStats := Default(TSessionLoadStats);
  FPendingLines := nil;
  FMetaDirty := False;
  FReadOnlyLoad := False;
  FEventTotal := 0;
  FMu := RecursiveMutex;
  FFlushMu := Mutex;
  SetLength(FMessages, 0);
  SetLength(FEvents, 0);
end;

{ R901：析构只落「已赚到」的写入。
  此前析构无条件 `FlushPersist`（= FlushPendingOutside(True)，强制快照 meta），
  造成两个用户可见缺陷：
    ① **纯读路径也写盘**：任何 `session state`/`export`/`-c` 干跑都会把
       `meta.json.updated_at` 刷成「现在」→ 列表按 updated_at 降序被污染 →
       读一眼老会话就把它顶成「最近」，`-c` 随后续错会话（实测复现）。
    ② **失败路径毁数据**：`LoadSession` 里 `Loaded.Free`（异常分支）在半初始
       化对象上刷盘，把 meta 中**不可从事件重放**的非派生字段（title /
       provider / model / effort / parent_session_id / project_id /
       bound_worktree_id / hidden / sandbox_*）连同计数一起清成空/0
       （实测：读取损坏会话 → meta 的 event_count/message_count/provider/
       last_user_text/rounds 全归零）。
  判据 = 真有未落盘的工作：待写行非空 / meta 脏 / 事件字节未 sync。全无则零 IO。 }
function TSession.HasUnsavedPersistence: Boolean;
begin
  { 构造失败路径 FMu 可能仍为 nil，先按 FPersist 早退（与 FlushPersist 同序） }
  Result := False;
  if not FPersist then
    Exit;
  FMu.Acquire;
  try
    Result := (Length(FPendingLines) > 0) or FMetaDirty or (FSyncPending > 0);
  finally
    FMu.Release;
  end;
end;

destructor TSession.Destroy;
begin
  if (not FReadOnlyLoad) and HasUnsavedPersistence then
  try
    { R102：析构不强制 fsync——见 FlushPersist 的注释。 }
    FlushPersist(False);
  except
    { W7 析构期全吞：FPC 析构抛异常行为未定义；Flush 路径已把已知面
      转 ESessionOpFailed（ECore 系），此处再收异类 foreign 保底。 }
    on E: ECore do
      ;
    on E: ENextPasError do
      ;
    on E: TObject do
      ;
  end;
  FEventFile := nil;
  FEventLock := nil;
  FLease := nil;  { P02：租约随句柄关闭释放（须在 FlushPersist 之后） }
  { R132：真正持锁的那个实例析构时，把它从进程内租约表里摘掉，
    否则同进程之后再打开同一会话会误以为「已有人持锁」。 }
  if FPersistDir <> '' then
    DropHeldInProcess(FPersistDir);
  SetLength(FMessages, 0);
  SetLength(FEvents, 0);
  FPendingLines := nil;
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
  if not IsDir(FPersistDir) then
  begin
    MkdirAll(FPersistDir);
    Chmod(FPersistDir, TFilePermission($1C0)); { 0700 }
  end;
end;

procedure TSession.EnablePersist(const AHome, AWorkspaceKey: string);
begin
  if AWorkspaceKey <> '' then
    FWorkspaceKey := AWorkspaceKey
  else if FWorkspaceKey = '' then
    FWorkspaceKey := EncodeWorkspaceKey(FRoot);
  FPersistDir := SessionPersistPath(AHome, FWorkspaceKey, FId);
  FPersist := True;
  if not FReadOnlyLoad then
    EnsurePersistDir;
  { P02：写/会话装载持有租约；只读体检装载不建任何文件（R912 零写）。

    R132：**写路径改独占锁**。

    实测缺陷：两个进程同时对同一会话跑 `analyze`，两边都返回 0，
    事件文件也完整（72 行、0 损坏），但**会话历史只剩最后一轮**
    （`msgs=2`）——而串行跑 6 次是 `msgs=12`。

    原因：这里原先用 `flkShared`，共享锁**允许多个写者同时持有**，
    于是后写的把前面的状态覆盖了；两边都「成功」，用户却少了历史。

    改用 `flkExclusive` + `TryLock`：第二个写者拿不到锁时**明确报错**
    （`session is busy`），而不是静默覆盖。只读装载仍走共享租约，
    不影响「边跑边看」的用法。 }
  if (not FReadOnlyLoad) and (FLease = nil) and (FPersistDir <> '') then
    try
      if HeldInProcess(FPersistDir) then
        { 同进程已有实例持锁（R132）：不再重复加锁——flock 按打开实例判定，
          同进程再开 fd 也会失败。它受同一把锁保护，不需要第二把。
          注意这里不能用 Exit：会跳过外层 finally。 }
        FLease := nil
      else
      begin
      FLease := Open(PathJoin2(FPersistDir, '.session.lock'),
        [fmRead, fmWrite, fmCreate]);
      Chmod(PathJoin2(FPersistDir, '.session.lock'), TFilePermission($180));
      if not FLease.TryLock(flkExclusive) then
      begin
        FLease := nil;
        raise EInvalidArgument.Create(
          'session is busy: another process is writing to ' + FPersistDir +
          '; wait for it to finish or use a different --session-id');
      end;
      AddHeldInProcess(FPersistDir);
      end;
    except
      on E: EInvalidArgument do
        raise;
      on E: Exception do
      { 租约是旁路保护面：打开失败不阻断会话读写；GC 侧对
        「文件在但探测失败」按活跃 fail-closed（见 SessionDirActive）。 }
        FLease := nil;
    end;
end;

{ P0 锁外落盘：WAL 行装配纯函数（锁外调用，无 IO；EventToJSON+换行）
  耐久二分（锚 grok NotCommitted/Committed）：短写/IO 异常在 Sync 前发生即
  NotCommitted（整批回队可重试，未达盘）；Sync 成功后 meta 写失败即 Committed
  （事件已达盘不回队，仅标脏下次补 meta） }
function TSession.AssembleWALLine(const Ev: TEvent): string;
begin
  Result := EventToJSON(Ev) + #10;
end;

{ P0 内存上限 2000 事件：滞后截断保留最新窗口，摊销搬运；
  赋值复用字符串 refcount 浅拷贝（零字符拷贝），截尾一次终结，无泄漏 }
procedure TSession.TrimEventsLocked;
var
  N, Drop, I: Integer;
begin
  N := Length(FEvents);
  if N <= SessionMemCap + SessionTrimSlack then
    Exit;
  Drop := N - SessionMemCap;
  for I := 0 to SessionMemCap - 1 do
    FEvents[I] := FEvents[I + Drop];
  SetLength(FEvents, SessionMemCap);
end;

{ 消息轨同窗上限 2000：滞后截断防长会话线性泄漏；锁内短临界 }
procedure TSession.TrimMessagesLocked;
var
  N, Drop, I: Integer;
begin
  N := Length(FMessages);
  if N <= SessionMsgCap + SessionTrimSlack then
    Exit;
  Drop := N - SessionMsgCap;
  for I := 0 to SessionMsgCap - 1 do
    FMessages[I] := FMessages[I + Drop];
  SetLength(FMessages, SessionMsgCap);
end;

{ 锁内短快照（无 IO；UpdatedAt 取样在 steal 临界区，保证 List/FindRecent 诚实） }
function TSession.SnapshotMetaLocked: TSessionMeta;
begin
  Result.Id := FId;
  Result.WorkspaceKey := FWorkspaceKey;
  Result.Root := FRoot;
  Result.Title := FTitle;
  { P0 全量诚实：meta 事件计数取 WAL 总数，不随 2000 内存窗口缩水 }
  Result.EventCount := Integer(FEventTotal);
  Result.MessageCount := Length(FMessages);
  Result.UpdatedAt := NowTs;
  Result.Hidden := FHidden;
  Result.BoundWorktreeId := FBoundWorktreeId;
  Result.SandboxProfile := FSandboxProfile;
  Result.SandboxMode := FSandboxMode;
  Result.ProviderName := FProviderName;
  Result.ModelName := FModelName;
  Result.Effort := FEffort;
  Result.ParentSessionId := FParentSessionId;
  Result.ProjectId := FProjectId;
  { A05d/A05e：限额与已用随 meta 落盘（reserved 是运行态，不入 meta）。 }
  Result.BudgetTokensLimit := FBudget.TokensLimit;
  Result.BudgetToolsLimit := FBudget.ToolsLimit;
  Result.BudgetTokensUsed := FBudget.TokensUsed;
  Result.BudgetToolsUsed := FBudget.ToolsUsed;
  { SESSION-TREE 摘要行只读面：写侧唯一派生点（锁内，消息轨在手）；
    读侧 ListRecent/左树零 IO 取用 }
  SessionSummaryFromMessages(FMessages, Result.LastUserText, Result.Rounds);
end;

procedure TSession.WriteMetaOutside(const AMeta: TSessionMeta; const AMetaPath: string);
begin
  try
    { K1 原子化：WriteAtomic 经临时文件 + rename，崩溃不断半写 }
    WriteAtomic(AMetaPath, StringToBytes(MetaToJSON(AMeta)), TFilePermission($180));
  except
    on E: ECore do
      raise ESessionOpFailed.CreateEx(
        'SessionOpFailed: save meta.json: ' + E.Message,
        'Check disk permissions under session directory');
    on E: ENextPasError do
      raise ESessionOpFailed.CreateEx(
        'SessionOpFailed: save meta.json: ' + E.Message,
        'Check disk permissions under session directory');
  end;
end;

{ P0 锁外批量后台刷盘：steal（FMu 短临界区，零拷贝数组引用移动）→
  IO（只持 FFlushMu，与 FMu 永不嵌套）→ 游标推进（FMu 短临界区）。
  批量单次 Write（一次分配 +逐行 Move，复用缓冲，Sync 按 EventSyncBatch 攒批）；
  exactly-once：事件先落盘后写 meta，meta 失败不回队事件仅标脏；
  部分成功截断到写前尺寸后重队；异常一律转 ESessionOpFailed 携带恢复建议 }
procedure TSession.FlushPendingOutside(AForceSync: Boolean);
var
  ALines: TStringArray;
  AMeta: TSessionMeta;
  ANeedMeta, HasMetaSnap: Boolean;
  ADir, AEventsPath, AMetaPath: string;
  APersist: Boolean;
  I, TotalLen, L, Off: Integer;
  Bytes: TBytes;
  LineCount: Integer;
  AEventsOk: Boolean;
  APreSize: Int64;
  AWritten: SizeUInt;

  procedure RequeueFailed(ARequeueEvents: Boolean);
  var
    J, OldN, AddN: Integer;
  begin
    if not ARequeueEvents then
    begin
      if HasMetaSnap then
        FMetaDirty := True;
      Exit;
    end;
    AddN := Length(ALines);
    if AddN = 0 then
    begin
      if HasMetaSnap then
        FMetaDirty := True;
      Exit;
    end;
    OldN := Length(FPendingLines);
    SetLength(FPendingLines, OldN + AddN);
    for J := High(FPendingLines) downto AddN do
      FPendingLines[J] := FPendingLines[J - AddN];
    for J := 0 to AddN - 1 do
      FPendingLines[J] := ALines[J];
    if HasMetaSnap then
      FMetaDirty := True;
  end;

  procedure TruncateToPreSize;
  begin
    if (APreSize < 0) or (FEventFile = nil) then
      Exit;
    try
      FEventFile.Truncate(APreSize);
    except
      on E: ECore do
        ;
      on E: ENextPasError do
        ;
      on E: TObject do
        ;
    end;
  end;

begin
  FMu.Acquire;
  try
    APersist := FPersist;
    ADir := FPersistDir;
    if (not APersist) or (ADir = '') then
    begin
      FPendingLines := nil;
      FMetaDirty := False;
      Exit;
    end;
    if (Length(FPendingLines) = 0) and (not FMetaDirty) and (not AForceSync) then
      Exit;
    ALines := FPendingLines;
    FPendingLines := nil;
    ANeedMeta := FMetaDirty;
    FMetaDirty := False;
    HasMetaSnap := ANeedMeta or AForceSync;
    if HasMetaSnap then
      AMeta := SnapshotMetaLocked;
    AEventsPath := PathJoin2(ADir, 'events.jsonl');
    AMetaPath := PathJoin2(ADir, 'meta.json');
  finally
    FMu.Release;
  end;
  FFlushMu.Acquire;
  try
    try
      if not IsDir(ADir) then
      begin
        MkdirAll(ADir);
        Chmod(ADir, TFilePermission($1C0)); { 0700 }
      end;
      LineCount := Length(ALines);
      TotalLen := 0;
      AEventsOk := False;
      APreSize := -1;
      AWritten := 0;
      if LineCount > 0 then
      begin
        TotalLen := 0;
        for I := 0 to High(ALines) do
          Inc(TotalLen, Length(ALines[I]));
        SetLength(Bytes, TotalLen);
        Off := 0;
        for I := 0 to High(ALines) do
        begin
          L := Length(ALines[I]);
          if L > 0 then
          begin
            Move(ALines[I][1], Bytes[Off], L);
            Inc(Off, L);
          end;
        end;
        if FEventLock = nil then
        begin
          FEventLock := Open(AEventsPath + '.lock', [fmWrite, fmCreate]);
          Chmod(AEventsPath + '.lock', TFilePermission($180)); { 0600 }
        end;
        FEventLock.Lock(flkExclusive);
        try
        if FEventFile = nil then
        begin
          FEventFile := Open(AEventsPath, [fmWrite, fmAppend, fmCreate]);
          Chmod(AEventsPath, TFilePermission($180)); { 0600 }
        end;
        APreSize := FEventFile.Size;
        if APreSize + Int64(TotalLen) > SessionQuotaBytes then
          raise ESessionOpFailed.CreateEx('SessionOpFailed: quota',
            'session events exceed 256 MiB; run session gc or start a new session');

        if TotalLen > 0 then
          AWritten := FEventFile.Write(Bytes[0], SizeUInt(TotalLen))
        else
          AWritten := 0;
        if AWritten <> SizeUInt(TotalLen) then
        begin
          TruncateToPreSize;
          raise ESessionOpFailed.CreateEx(
            'SessionOpFailed: append events.jsonl short write',
            'Check disk space, permissions, and CODE888_HOME path');
        end;
        AEventsOk := True;
        Inc(FSyncPending, LineCount);
        { T-12 旁车追平（best-effort）：事件完整落盘后按头校验追加记录；
          索引缺失/落后/损坏一律跳过，下次打开扩展或全量重建，事件耐久
          与可读性不受影响。 }
        try
          ReplayIndexAppendLines(ReplayIndexPath(ADir), AEventsPath,
            APreSize, ALines);
        except
          ;
        end;
        if (FSyncPending >= EventSyncBatch) or AForceSync then
        begin
          FEventFile.Sync;
          FSyncPending := 0;
        end;
        finally
          FEventLock.Unlock;
        end;
      end
      else if AForceSync then
      begin
        if (FEventFile <> nil) and (FSyncPending > 0) then
        begin
          FEventFile.Sync;
          FSyncPending := 0;
        end;
      end;
      if HasMetaSnap then
        WriteMetaOutside(AMeta, AMetaPath);
    except
      on E: ESessionOpFailed do
      begin
        if not AEventsOk then
          TruncateToPreSize;
        FMu.Acquire;
        try
          if AEventsOk then
          begin
            if Length(ALines) > 0 then
            begin
              Inc(FLoadedLines, Length(ALines));
              Inc(FLoadedSize, TotalLen);
            end;
            RequeueFailed(False);
          end
          else
            RequeueFailed(True);
        finally
          FMu.Release;
        end;
        raise;
      end;
      on E: ECore do
      begin
        if not AEventsOk then
          TruncateToPreSize;
        FMu.Acquire;
        try
          if AEventsOk then
          begin
            if Length(ALines) > 0 then
            begin
              Inc(FLoadedLines, Length(ALines));
              Inc(FLoadedSize, TotalLen);
            end;
            RequeueFailed(False);
          end
          else
            RequeueFailed(True);
        finally
          FMu.Release;
        end;
        raise ESessionOpFailed.CreateEx(
          'SessionOpFailed: append events.jsonl: ' + E.Message,
          'Check disk space, permissions, and CODE888_HOME path');
      end;
      on E: ENextPasError do
      begin
        if not AEventsOk then
          TruncateToPreSize;
        FMu.Acquire;
        try
          if AEventsOk then
          begin
            if Length(ALines) > 0 then
            begin
              Inc(FLoadedLines, Length(ALines));
              Inc(FLoadedSize, TotalLen);
            end;
            RequeueFailed(False);
          end
          else
            RequeueFailed(True);
        finally
          FMu.Release;
        end;
        raise ESessionOpFailed.CreateEx(
          'SessionOpFailed: append events.jsonl: ' + E.Message,
          'Check disk space, permissions, and CODE888_HOME path');
      end;
      on E: TObject do
      begin
        if not AEventsOk then
          TruncateToPreSize;
        FMu.Acquire;
        try
          if AEventsOk then
          begin
            if Length(ALines) > 0 then
            begin
              Inc(FLoadedLines, Length(ALines));
              Inc(FLoadedSize, TotalLen);
            end;
            RequeueFailed(False);
          end
          else
            RequeueFailed(True);
        finally
          FMu.Release;
        end;
        raise ESessionOpFailed.CreateEx(
          'SessionOpFailed: append events.jsonl foreign: ' + CurrentExceptionMessage,
          'Check disk space, permissions, and CODE888_HOME path');
      end;
    end;
  finally
    FFlushMu.Release;
  end;
  { P0 游标推进：复用装配期 TotalLen（零重复求和），短临界区 }
  if Length(ALines) > 0 then
  begin
    FMu.Acquire;
    try
      Inc(FLoadedLines, Length(ALines));
      Inc(FLoadedSize, TotalLen);
    finally
      FMu.Release;
    end;
  end;
end;

procedure TSession.DisablePersist;
var
  NeedFlush: Boolean;
begin
  FMu.Acquire;
  try
    NeedFlush := FPersist;
  finally
    FMu.Release;
  end;
  if NeedFlush then
  begin
    try
      FlushPendingOutside(True);
    except
      on E: ESessionOpFailed do
        raise;
      on E: ECore do
        raise ESessionOpFailed.CreateEx(
          'SessionOpFailed: disable persist sync: ' + E.Message,
          'Check disk space, permissions, and CODE888_HOME path');
      on E: ENextPasError do
        raise ESessionOpFailed.CreateEx(
          'SessionOpFailed: disable persist sync: ' + E.Message,
          'Check disk space, permissions, and CODE888_HOME path');
      on E: TObject do
        raise ESessionOpFailed.CreateEx(
          'SessionOpFailed: disable persist sync foreign: ' + CurrentExceptionMessage,
          'Check disk space, permissions, and CODE888_HOME path');
    end;
  end;
  { P0 锁序全局唯一 FFlushMu→FMu（与 FlushPendingOutside 尾段一致，
    消除 FMu→FFlushMu 逆边，杜绝并发 Disable×Append 死锁） }
  FFlushMu.Acquire;
  try
    FMu.Acquire;
    try
      FPersist := False;
      FEventFile := nil;
  FEventLock := nil;
      FSyncPending := 0;
      FPendingLines := nil;
      FMetaDirty := False;
    finally
      FMu.Release;
    end;
  finally
    FFlushMu.Release;
  end;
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

procedure TSession.FlushPersist(const AForceSync: Boolean);
var
  Need: Boolean;
begin
  { P0 构造失败路径 FMu 仍为 nil，先判 FPersist 早退（与旧实现同序） }
  if not FPersist then
    Exit;
  FMu.Acquire;
  try
    Need := FPersist;
  finally
    FMu.Release;
  end;
  if not Need then
    Exit;
  FlushPendingOutside(AForceSync);
end;

{ K6 确认薄路径：查询真才走既有强制刷盘；查询假即零 IO（掉电语义不变） }
function TSession.FlushAndAck(AMode: TAckMode): Boolean;
var
  LPending: Integer;
  LDirty: Boolean;
begin
  if not FPersist then
    Exit(False);
  FMu.Acquire;
  try
    LPending := Length(FPendingLines);
    LDirty := FMetaDirty;
  finally
    FMu.Release;
  end;
  { AwaitAck + 脏才 Sync；FireAndForget 或干净即零 IO（Barrier 脏谓词） }
  if not AckQuery(AMode, LPending, LDirty, False) then
    Exit(False);
  FlushPersist;
  Result := True;
end;

procedure TSession.AppendMessage(const Msg: TMessage);
var
  N: Integer;
  T: string;
  I, L: Integer;
begin
  RequireWritable('AppendMessage');
  { P0 读侧（GetMessage/SnapshotOf）已持 FMu，写侧同锁保证内存一致 }
  FMu.Acquire;
  try
    N := Length(FMessages);
    SetLength(FMessages, N + 1);
    FMessages[N] := CloneMessage(Msg);
    { T-11：内存轨改写即折叠结果失效（后续 Rebuild/Apply* 回退旧路重放） }
    FFoldCurrent := False;
    TrimMessagesLocked;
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
          T := System.Copy(T, 1, 72);
        FTitle := T;
      end;
    end;
    if FLife = slIdle then
      FLife := slActive;
  finally
    FMu.Release;
  end;
end;

procedure TSession.AppendEvent(const Ev: TEvent);
var
  N: Integer;
  ALine: string;
  NeedFlush: Boolean;
begin
  { P0 锁外序列化：EventToJSON 纯函数零共享，锁内仅内存入队短临界 }
  ALine := AssembleWALLine(Ev);
  FMu.Acquire;
  try
    RequireWritable('AppendEvent');
    N := Length(FEvents);
    SetLength(FEvents, N + 1);
    FEvents[N] := Ev;
    { T-11：新事件入轨即折叠结果失效（未折叠的历史由 Rebuild 回退重放补齐） }
    FFoldCurrent := False;
    { P0 全量计数与内存上限：总数恒增，内存仅留 2000 窗口滞后截断摊销 }
    Inc(FEventTotal);
    TrimEventsLocked;
    if FPersist then
    begin
      N := Length(FPendingLines);
      SetLength(FPendingLines, N + 1);
      FPendingLines[N] := ALine;
      FMetaDirty := True;
      NeedFlush := True;
    end
    else
      NeedFlush := False;
    if FLife = slIdle then
      FLife := slActive;
  finally
    FMu.Release;
  end;
  { PersistEventLine 与 SaveMeta 移锁外批量后台刷盘（本线程同步刷盘，
    临界区不持锁；Sync 按 EventSyncBatch 攒批） }
  if NeedFlush then
    FlushPendingOutside(False);
  { R-B84：持久真相已入轨——把**同一事件**镜像进实时通道（服务端装配了观察者
    才有；锁外调用，不与被观察者共享临界区）。载入/回放不走本过程，故不重发
    历史；观察者只读 payload，不写会话。 }
  if FEventObserver <> nil then
    FEventObserver(FId, Ev.Kind, string(Ev.Payload));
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
  NeedFlush: Boolean;
begin
  NeedFlush := False;
  FMu.Acquire;
  try
    RequireWritable('set title');
    if FTitle = ATitle then
      Exit;
    FTitle := ATitle;
    if FPersist then
    begin
      FMetaDirty := True;
      NeedFlush := True;
    end;
  finally
    FMu.Release;
  end;
  if NeedFlush then
    FlushPendingOutside(True);
end;

procedure TSession.SetProjectId(const AProjectId: string);
var
  NeedFlush: Boolean;
begin
  NeedFlush := False;
  FMu.Acquire;
  try
    if FProjectId = AProjectId then
      Exit;
    FProjectId := AProjectId;
    if FPersist then
    begin
      FMetaDirty := True;
      NeedFlush := True;
    end;
  finally
    FMu.Release;
  end;
  if NeedFlush then
    FlushPendingOutside(True);
end;

procedure TSession.RecordMoved(const AFromKey, ADstRoot: string; AWithChanges: Boolean);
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
  NeedFlush: Boolean;
begin
  NeedFlush := False;
  FMu.Acquire;
  try
    if FHidden = AHidden then
      Exit;
    FHidden := AHidden;
    if FPersist then
    begin
      FMetaDirty := True;
      NeedFlush := True;
    end;
  finally
    FMu.Release;
  end;
  if NeedFlush then
    FlushPendingOutside(True);
end;

procedure TSession.RecordExecContext(const AProfile, AMode: string);
var
  NeedFlush: Boolean;
begin
  NeedFlush := False;
  FMu.Acquire;
  try
    if (FSandboxProfile = AProfile) and (FSandboxMode = AMode) then
      Exit;
    FSandboxProfile := AProfile;
    FSandboxMode := AMode;
    if FPersist then
    begin
      FMetaDirty := True;
      NeedFlush := True;
    end;
  finally
    FMu.Release;
  end;
  if NeedFlush then
    FlushPendingOutside(True);
end;

{ B188: provider 记录（knife-7 RecordExecContext 同形：变化才落盘，
  平时早退；非持久会话静默；旧 meta 缺键读回 ''=未记录） }
procedure TSession.RecordProvider(const AName: string);
var
  NeedFlush: Boolean;
begin
  NeedFlush := False;
  FMu.Acquire;
  try
    if FProviderName = AName then
      Exit;
    FProviderName := AName;
    if FPersist then
    begin
      FMetaDirty := True;
      NeedFlush := True;
    end;
  finally
    FMu.Release;
  end;
  if NeedFlush then
    FlushPendingOutside(True);
end;

{ T-23：模型/强度选择记录（RecordProvider 同形：变化才落盘、非持久静默）。
  模型名按调用方已校验的线上名存储；'' 表示沿 provider 缺省。 }
procedure TSession.RecordModelSelection(const AModel, AEffort: string);
begin
  FMu.Acquire;
  try
    if (FModelName = AModel) and (FEffort = AEffort) then
      Exit;
    FModelName := AModel;
    FEffort := AEffort;
    if FPersist then
      FMetaDirty := True;   { R951：置脏即返回，落盘交既有耐久边界 }
  finally
    FMu.Release;
  end;
  { R951：选择面切换不再同步落盘。旧实现每次 FlushPendingOutside(True)
    强制 FEventFile.Sync + meta 原子 rename，实测本机 18–31ms/次，
    T-23「切换 ≤10ms、不重启」契约在持久会话上物理不可达（21 次取
    最优仍 12–17ms）。FMetaDirty 已由上方置位，落盘交给既有耐久边界：
    析构 HasUnsavedPersistence(R901) / turn 结束 FlushPersist /
    EnableSessionPersist / 显式 SaveMeta。两个 T-23 门测均在 S.Free
    之后读盘，语义不变；TestModelSelectionPersist 同理。
    本进程选择即时可见性由 TRuntimeBridge.SetMirror 的内存镜像保证；
    跨进程 session list 在下一次 Flush 前读到上一值（已登记边界）。
    不做任何 IO；值未变化时在锁内早退（同值连切零开销）。 }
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
  FMu.Acquire;
  try
    Result := Length(FMessages);
  finally
    FMu.Release;
  end;
end;

function TSession.EventCount: Integer;
begin
  FMu.Acquire;
  try
    Result := Length(FEvents);
  finally
    FMu.Release;
  end;
end;

function TSession.GetMessage(Index: Integer): TMessage;
var
  N: Integer;
  M: TMessage;
begin
  FMu.Acquire;
  try
    N := Length(FMessages);
    if (Index < 0) or (Index >= N) then
      raise ESessionOpFailed.CreateEx(
        'SessionOpFailed: GetMessage index ' + IntToStr(Index) +
        ' out of range (0..' + IntToStr(N - 1) + ')',
        'Check MessageCount before GetMessage; valid range 0..MessageCount-1');
    M := CloneMessage(FMessages[Index]);
  finally
    FMu.Release;
  end;
  Result := M;
end;

function TSession.GetEvent(Index: Integer): TEvent;
var
  N: Integer;
  E: TEvent;
begin
  FMu.Acquire;
  try
    N := Length(FEvents);
    if (Index < 0) or (Index >= N) then
      raise ESessionOpFailed.CreateEx(
        'SessionOpFailed: GetEvent index ' + IntToStr(Index) +
        ' out of range (0..' + IntToStr(N - 1) + ')',
        'Check EventCount before GetEvent; valid range 0..EventCount-1');
    E := FEvents[Index];
  finally
    FMu.Release;
  end;
  Result := E;
end;

function TSession.SnapshotOf(const StateName: string): TSessionSnapshot;
begin
  FMu.Acquire;
  try
    Result.Id := FId;
    Result.Root := FRoot;
    Result.State := StateName;
    Result.Life := FLife;
    Result.BoundWorktreeId := FBoundWorktreeId;
    Result.Budget := FBudget;
    Result.MessageCount := Length(FMessages);
    { 快照事件计数取 WAL 全量，与 SnapshotMetaLocked 同口径（进度/导出诚实；
      内存窗口迭代仍用 EventCount/GetEvent） }
    Result.EventCount := Integer(FEventTotal);
    { 零拷贝复用：动态数组引用拷贝（COW），无元素复制；调用方只读 }
    Result.Messages := FMessages;
    Result.RetryNote := '';
    Result.RetryRemainMs := 0;
    Result.ModelName := FModelName;
    Result.Effort := FEffort;
  finally
    FMu.Release;
  end;
end;

{ 事件 id 形如 "<prefix>-<session>-<seq>"，取尾部序号；解析失败返回 -1。
  用途：装载后恢复序号水位——不能用「事件行数」近似它（NextId 每取一次号就
  递增，而并非每次取号都落事件；行数因此恒 ≤ 最大序号，拿行数当水位会让重开
  会话后的新 id 撞上历史 id：实测第二次 analyze 就出现 ev-…-101 重复）。 }
function SeqOfEventId(const AId: string): Int64;
var
  I: Integer;
begin
  Result := -1;
  for I := Length(AId) downto 1 do
  begin
    if AId[I] = '-' then
      Exit(StrToInt64Def(System.Copy(AId, I + 1, Length(AId) - I), -1));
    if (AId[I] < '0') or (AId[I] > '9') then
      Exit;
  end;
end;

function TSession.NextId(const Prefix: string): string;
var
  LSeq: Int64;
  LId: string;
begin
  { P0 序号分配锁内（与 AppendEvent 同一互斥，保证多线程唯一递增） }
  FMu.Acquire;
  try
    { P0 序号恒超 WAL 总数（load 截断后仍不与历史 id 碰撞） }
    if FSeq <= FEventTotal then
      FSeq := FEventTotal + 1
    else
      Inc(FSeq);
    LSeq := FSeq;
    LId := FId;
  finally
    FMu.Release;
  end;
  Result := Prefix + '-' + LId + '-' + IntToStr(LSeq);
end;

procedure TSession.InitBudget(ATokensLimit, AToolsLimit: Int64);
begin
  if (ATokensLimit < 0) or (AToolsLimit < 0) then
    raise EInvalidArgument.Create('InitBudget: negative limits rejected');
  { A05e/A05f：InitBudget 只用于新账户；已有用量时清零必须走
    InitBudgetPreserveUsage，否则 events 真源对账会在 reload 时把旧用量
    复活（或需要额外 reset 事件）。fail-closed 比静默不一致好。 }
  if (FBudget.TokensUsed > 0) or (FBudget.ToolsUsed > 0) then
    raise EInvalidArgument.Create(
      'InitBudget: account already used; use InitBudgetPreserveUsage');
  FBudget := EmptySessionBudget;
  FBudget.TokensLimit := ATokensLimit;
  FBudget.ToolsLimit := AToolsLimit;
  { A05d：限额随 meta.json 原子落盘，`usage` 在无 budget_updated 事件时也能
    回答配置额；只读装载与无持久会话零写。 }
  if FPersist and (not FReadOnlyLoad) then
    SaveMeta;
end;

procedure TSession.InitBudgetPreserveUsage(ATokensLimit, AToolsLimit: Int64);
begin
  if (ATokensLimit < 0) or (AToolsLimit < 0) then
    raise EInvalidArgument.Create('InitBudgetPreserveUsage: negative limits rejected');
  { A05e：resume/限额重配只换上限，已用与在飞预留继续有效；新会话两者本为 0，
    与 InitBudget 等价。 }
  FBudget.TokensLimit := ATokensLimit;
  FBudget.ToolsLimit := AToolsLimit;
  if FPersist and (not FReadOnlyLoad) then
    SaveMeta;
end;

function TSession.BudgetRemainingTokens: Int64;
begin
  Result := BudgetTokensRemainingOf(FBudget);
end;

function TSession.BudgetRemainingTools: Int64;
begin
  Result := BudgetToolsRemainingOf(FBudget);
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
begin
  if (ATokens < 0) or (ATools < 0) then
    raise EInvalidArgument.Create('BudgetReserve: negative');
  CheckBudgetFit(FBudget, ATokens, ATools);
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
begin
  if (ATokens < 0) or (ATools < 0) then
    raise EInvalidArgument.Create('BudgetDeduct: negative');
  CheckBudgetFit(FBudget, ATokens, ATools);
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

{ 消息轨裁剪：规则单源 code888.session.pure.FoldKeepLastMsgs/FoldKeepFirstMsgs
  （整数组替换），随后保留段深拷贝——本单元对外值不与内轨别名（陈旧浅拷贝
  仍安全），与旧 CloneMessage 语义逐字段一致。 }
procedure TSession.FoldKeepLast(AKeep: Integer);
var
  I: Integer;
  KeptMsgs: TMessageList;
begin
  code888.session.pure.FoldKeepLastMsgs(FMessages, AKeep);
  SetLength(KeptMsgs, Length(FMessages));
  for I := 0 to High(FMessages) do
    KeptMsgs[I] := CloneMessage(FMessages[I]);
  FMessages := KeptMsgs;
end;

procedure TSession.FoldKeepFirst(AKeep: Integer);
var
  I: Integer;
  KeptMsgs: TMessageList;
begin
  code888.session.pure.FoldKeepFirstMsgs(FMessages, AKeep);
  SetLength(KeptMsgs, Length(FMessages));
  for I := 0 to High(FMessages) do
    KeptMsgs[I] := CloneMessage(FMessages[I]);
  FMessages := KeptMsgs;
end;

function TSession.DropRolledBack(ACount: Integer; const ACheckpointId,
  ALabel: string; AFSRestored, AGitRestored: Boolean): Integer;
var
  N, Dropped: Integer;
  Ev: TEvent;
  B: IJsonBuilder;
begin
  RequireWritable('DropRolledBack');
  N := Length(FMessages);
  if ACount <= 0 then
    Exit(N);
  Dropped := ACount;
  if Dropped > N then
    Dropped := N;
  FoldKeepFirst(N - Dropped);
  B := JsonBuilder(128);
  B.BeginObject;
  B.Key('checkpoint_id'); B.Str(ACheckpointId);
  B.Key('label'); B.Str(ALabel);
  B.Key('drop_messages'); B.Int(Dropped);
  B.Key('kept'); B.Int(Length(FMessages));
  B.Key('fs_restored'); B.Bool(AFSRestored);
  B.Key('git_restored'); B.Bool(AGitRestored);
  B.EndObject;
  Ev := MakeEvent(NextId('ev'), NowTs, 'session',
    EK_CHECKPOINT_ROLLED_BACK, B.ToString);
  AppendEvent(Ev);
  Result := Length(FMessages);
end;

procedure TSession.Compact(AKeepLast: Integer);
var
  N: Integer;
  Ev: TEvent;
  B: IJsonBuilder;
begin
  RequireWritable('Compact');
  if AKeepLast < 0 then
    raise EInvalidArgument.Create('Compact: negative keep');
  FLife := slCompacting;
  try
    N := Length(FMessages);
    { 内存轨裁剪与折叠同规则同实现（single source：pure.FoldKeepLastMsgs） }
    FoldKeepLast(AKeepLast);
    B := JsonBuilder(64);
    B.BeginObject;
    B.Key('kept'); B.Int(Length(FMessages));
    B.Key('dropped_hint'); B.Int(N - Length(FMessages));
    B.EndObject;
    Ev := MakeEvent(NextId('ev'), NowTs, 'session', EK_META_COMPACTED, B.ToString);
    FLife := slActive;
    AppendEvent(Ev);
  except
    FLife := slActive;
    raise;
  end;
end;

procedure TSession.Terminate;
var
  Ev: TEvent;
  B: IJsonBuilder;
  Already: Boolean;
  NeedMeta: Boolean;
begin
  FMu.Acquire;
  try
    Already := (FLife = slTerminated);
    if not Already then
    begin
      if FLife = slCompacting then
        FLife := slActive;
    end;
  finally
    FMu.Release;
  end;
  if Already then
    Exit;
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
  NeedMeta := False;
  FMu.Acquire;
  try
    FLife := slTerminated;
    if FPersist then
    begin
      FMetaDirty := True;
      NeedMeta := True;
    end;
  finally
    FMu.Release;
  end;
  if NeedMeta then
    FlushPendingOutside(True);
end;

{ --- T-11 单遍折叠（G-06 P0）------------------------------------------- }

{ 折叠结果收口（life/bind/观测面/新鲜度；失败路径不经此处） }
procedure TSession.ApplyFoldOutcome(const AOutcome: TSessionFoldOutcome);
begin
  FLife := AOutcome.Life;
  FBoundWorktreeId := AOutcome.BoundWorktreeId;
  FLoadStats.MessageAppends := AOutcome.Appends;
  FLoadStats.MessagePayloadParses := AOutcome.PayloadParses;
  FLoadStats.MessagePayloadSkipped := AOutcome.PayloadSkips;
  FLoadStats.MarkersFolded := AOutcome.Markers;
  FLoadStats.FoldedMessages := AOutcome.MessageCount;
  FFoldCurrent := True;
end;

{ 折叠失败 → ESessionCorrupt：磁盘路径带物理行号，内存路径沿旧文面（无行号） }
procedure TSession.RaiseFoldCorrupt(const AOutcome: TSessionFoldOutcome);
begin
  if AOutcome.LineNo > 0 then
    raise ESessionCorrupt.CreateAtLine(
      'SessionCorrupt: message payload: ' + AOutcome.Err, AOutcome.LineNo);
  raise ESessionCorrupt.Create('SessionCorrupt: message payload: ' + AOutcome.Err);
end;

procedure TSession.FoldEvents(const AEvents: array of TEvent;
  const ALineNos: array of Integer);
var
  Outcome: TSessionFoldOutcome;
begin
  if not code888.session.pure.FoldSessionEvents(AEvents, ALineNos, FMessages,
    FFoldState, Outcome) then
    RaiseFoldCorrupt(Outcome);
  ApplyFoldOutcome(Outcome);
end;

procedure TSession.FoldEventsExtend(const AEvents: array of TEvent;
  const ALineNos: array of Integer);
var
  Outcome: TSessionFoldOutcome;
begin
  if not code888.session.pure.FoldSessionEventsContinue(AEvents, ALineNos,
    FMessages, FFoldState, Outcome) then
    RaiseFoldCorrupt(Outcome);
  ApplyFoldOutcome(Outcome);
end;

{ 续折保真判定：轨迹被消息窗裁掉过前缀（全量条数 > 当前轨长）时，keep-前缀
  回滚 marker 要重放的是含已裁前缀的全史前缀——轨内无法表达。
  keep-后缀 marker（compact）只对轨尾敏感，裁剪只丢前缀 → 与全量折叠同解。 }
function TSession.FoldExtendNeedsFullRead(const AEvents: array of TEvent): Boolean;
var
  I: Integer;
begin
  Result := False;
  if Length(FMessages) >= FLoadStats.FoldedMessages then
    Exit;
  for I := 0 to System.High(AEvents) do
    if AEvents[I].Kind = EK_CHECKPOINT_ROLLED_BACK then
      Exit(True);
end;

{ 保真回退：全文重折（= 旧磁盘重读径语义）。本批解析刚成功过，故此处只读、
  严格重放：坏行仍 fail-closed 带物理行号；末行 torn 后缀（并发写者半写）跳过。
  折叠成功前不改任何会话状态（本地数组先行），失败即抛且状态保持原样。 }
procedure TSession.FoldAllFromDiskLocked(const APath: string);
var
  It: TEventLineIter;
  Line: TStringView;
  Evs: array of TEvent;
  LineNos: array of Integer;
  Cap, Count: Integer;
  Ev: TEvent;
  Err: string;
begin
  { 逐字节原文读（单次分配 + 单次读入）：装载只做字节级 JSON 解析，
    通用读的 UTF-8 校验/转写是 10 MB 级文件上的整段多余扫描。 }
  It.Init(ReadFileTextVerbatim(APath));
  Inc(FLoadStats.EventFileReads);
  { 总行数由本遍产出（不再预扫计数）；增长按 ×2 摊还，收尾按 Count 收敛 }
  SetLength(Evs, 0);
  SetLength(LineNos, 0);
  Cap := 0;
  Count := 0;
  while It.Next(Line) do
  begin
    if IsBlankEventLineView(Line) then
      Continue;
    if Count = Cap then
    begin
      if Cap = 0 then
        Cap := 64
      else
        Cap := Cap * 2;
      SetLength(Evs, Cap);
      SetLength(LineNos, Cap);
    end;
    if not TryEventFromView(Line, Evs[Count], Err) then
    begin
      if It.AtLastLine and IsTornTailLineView(Line) then
        Break;
      raise ESessionCorrupt.CreateAtLine(
        'SessionCorrupt: bad event JSON: ' + Err, It.LineNo);
    end;
    LineNos[Count] := It.LineNo;
    Inc(Count);
  end;
  SetLength(Evs, Count);
  SetLength(LineNos, Count);
  { 观测面：本批行数已在调用方计入，此处是全文重析 → 计数累加（二次读可观测） }
  Inc(FLoadStats.EventLinesParsed, Count);
  FoldEvents(Evs, LineNos);
end;

function TSession.TryLoadFromReplayIndex(const APath: string; ASize: Int64): Boolean;
var
  IdxPath: string;
  Idx: TReplayIndex;
  LoadRes: TReplayIndexLoad;
  Extended: Boolean;
  Snap: TFoldSnapshot;
  LastSnap, I, RingN, TailN, K, EvN: Integer;
  Base: Int64;
  NewRecs: TReplayEventRecArray;
  NewSeqLines: Int64;
  R: TReplayEventRec;
  ReadStart, ReadLen: Int64;
  Buf: TBytes;
  F: IFile;
  Got: SizeUInt;
  Views: array of TFoldEventView;
  Msgs: TMessageList;
  State: TFoldState;
  Outcome: TSessionFoldOutcome;
  TrueCount, Avail, Keep, Drop: Integer;
  FinLife: TSessionLife;
  Env: TEventEnvelopeView;
  EErr: string;
  SV: TStringView;
  Evs: array of TEvent;

  { 范围索引下标换算：RecordsBase 由 ReplayIndexLoadTailFile 标出。 }
  function RecAt(const AIdx: TReplayIndex; AIndex: Int64;
    out ARec: TReplayEventRec): Boolean;
  var
    Rel: Int64;
  begin
    Rel := AIndex - AIdx.RecordsBase;
    Result := (Rel >= 0) and (Rel < System.Length(AIdx.Records));
    if Result then
      ARec := AIdx.Records[Rel];
  end;

  { 记录 → 行视图：相对本次单次读入的缓冲切片，并做 CRC 校验（读侧防御）。 }
  function RecView(const R: TReplayEventRec; out V: TStringView): Boolean;
  var
    Rel: Int64;
    Rem: TStringView;
  begin
    Result := False;
    Rel := Int64(R.Offset) - ReadStart;
    if (Rel < 0) or (Int64(R.Len) <= 0) or
      (Rel + Int64(R.Len) > ReadLen) then
      Exit;
    if Crc32Of(Buf[Integer(Rel)], SizeUInt(R.Len)) <> R.Crc then
      Exit;
    Rem := TStringView.Create(PAnsiChar(@Buf[Integer(Rel)]), R.Len);
    ViewSplitLine(Rem, V);
    Result := True;
  end;

begin
  Result := False;
  IdxPath := ReplayIndexPath(FPersistDir);
  if (IdxPath = '') or (ASize <= 0) then
    Exit;
  LoadRes := ReplayIndexLoadTailFile(IdxPath, APath, SessionMemCap, Idx,
    Extended);
  if LoadRes <> rilHit then
  begin
    if LoadRes = rilStale then
    begin
      Inc(FLoadStats.ReplayIndexStale);
      { 派生缓存不可用（损坏/尺寸缩小/被替换/尾巴半写）即删：后续打开不再
        重复校验同一坏档；全量路径按需重建。R912：只读装载只报告 stale。 }
      if not FReadOnlyLoad then
        ReplayIndexDrop(IdxPath);
    end;
    Exit;
  end;
  { 索引落后（旁路追加）：只把新增记录原地追平（16B/条 + 64B 头），
    不再整档重写 1 MB 记录表。失败即丢派生缓存，下次全量重建；
    本次已用内存扩展结果，语义不受影响。 }
  Base := Idx.RecordsBase;
  if Extended and (not FReadOnlyLoad) then
  begin
    SetLength(NewRecs, Integer(Idx.Count - Idx.OldCount));
    for I := 0 to System.High(NewRecs) do
      NewRecs[I] := Idx.Records[Idx.OldCount - Base + I];
    NewSeqLines := Idx.SeqTotal - Idx.OldSeqTotal;
    if not ReplayIndexAppendRecs(IdxPath, APath, Idx.OldEventFileSize,
      NewRecs, NewSeqLines) then
      ReplayIndexDrop(IdxPath);
  end;
  if Idx.Count <= 0 then
    Exit;
  LastSnap := -1;
  for I := 0 to System.High(Idx.Snapshots) do
    if Idx.Snapshots[I].Seq <= Idx.Count then
      LastSnap := I;
  if LastSnap < 0 then
    Exit;
  Snap := Idx.Snapshots[LastSnap];
  if Idx.Count - Snap.Seq > ReplayMaxTail then
    Exit;
  RingN := System.Length(Snap.Ring);
  TailN := Integer(Idx.Count - Snap.Seq);
  { 单次读区间：ring 首事件 / 尾部首事件 / 事件窗首事件 三者的最早偏移。
    FEvents 只需末 SessionMemCap 条，通常落在 ring 之后。 }
  ReadStart := ASize;
  if RingN > 0 then
  begin
    if not RecAt(Idx, Snap.Ring[0], R) then
      Exit;
    if Int64(R.Offset) < ReadStart then
      ReadStart := Int64(R.Offset);
  end;
  if TailN > 0 then
  begin
    if not RecAt(Idx, Snap.Seq, R) then
      Exit;
    if Int64(R.Offset) < ReadStart then
      ReadStart := Int64(R.Offset);
  end;
  K := Integer(Idx.Count) - SessionMemCap;
  if K < 0 then
    K := 0;
  if not RecAt(Idx, K, R) then
    Exit;
  if Int64(R.Offset) < ReadStart then
    ReadStart := Int64(R.Offset);
  if (ReadStart < 0) or (ReadStart > ASize) then
    Exit;
  ReadLen := ASize - ReadStart;
  if ReadLen > High(Integer) then
    Exit;
  SetLength(Buf, Integer(ReadLen));
  if ReadLen > 0 then
  begin
    F := Open(APath, [fmRead]);
    try
      F.Seek(ReadStart, soBeginning);
      Got := F.Read(Buf[0], SizeUInt(ReadLen));
    finally
      F := nil;
    end;
    if Got <> SizeUInt(ReadLen) then
      Exit;
  end;
  { ring 物化：快照已把 marker 施加到视图窗，这里只解 payload。 }
  SetLength(Msgs, RingN);
  for I := 0 to RingN - 1 do
  begin
    if not RecAt(Idx, Snap.Ring[I], R) then
      Exit;
    if not RecView(R, SV) then
      Exit;
    if not TryEventEnvelopeFromView(SV, Env, EErr) then
      Exit;
    if Env.KindId <> ekiMessageAppended then
      Exit;
    if not TryMessageFromView(Env.Payload, Msgs[I], EErr) then
      Exit;
  end;
  { 尾部安全预判：keep-first（rollback 且 drop>0）需要窗口外前缀 → 回退全量；
    keep-last 超过当前可用条数 → 无法从后缀重建 → 回退全量。 }
  State := Default(TFoldState);
  State.Terminated := Snap.Terminated;
  State.LastBindOp := Snap.LastBindOp;
  State.BoundWorktreeId := Snap.BoundWorktreeId;
  State.Appends := Snap.Appends;
  State.Markers := Snap.Markers;
  State.PayloadParses := RingN;
  TrueCount := Snap.MsgCount;
  Avail := RingN;
  SetLength(Views, TailN);
  for I := 0 to TailN - 1 do
  begin
    if not RecAt(Idx, Snap.Seq + I, R) then
      Exit;
    if not RecView(R, SV) then
      Exit;
    if not TryEventEnvelopeFromView(SV, Env, EErr) then
      Exit;
    Views[I].Kind := Env.KindId;
    Views[I].Payload := Env.Payload;
    Views[I].LineNo := 0;
    case Env.KindId of
      ekiMessageAppended:
        begin
          Inc(TrueCount);
          Inc(Avail);
        end;
      ekiMetaCompacted:
        begin
          ParseFoldMarker(Env.Payload, Keep, Drop);
          if Keep < 0 then
            Keep := 0;
          if Keep > Avail then
            Exit;
          Avail := Keep;
          if Keep < TrueCount then
            TrueCount := Keep;
        end;
      ekiCheckpointRolledBack:
        begin
          ParseFoldMarker(Env.Payload, Keep, Drop);
          if Drop <> 0 then
            Exit;
        end;
    end;
  end;
  if TailN > 0 then
  begin
    if not FoldSessionEventViews(Views, Msgs, State, Outcome, 0, 0) then
      Exit;
  end
  else
  begin
    Outcome.Err := '';
    Outcome.Life := Snap.Life;
    Outcome.BoundWorktreeId := Snap.BoundWorktreeId;
    Outcome.MessageCount := Snap.MsgCount;
    Outcome.PayloadParses := State.PayloadParses;
    Outcome.Appends := State.Appends;
    Outcome.PayloadSkips := State.Appends - State.PayloadParses;
    Outcome.Markers := State.Markers;
  end;
  FinLife := Outcome.Life;
  { 最终窗与全量折叠对齐：窗裁剪只留末 SessionMsgCap 条；否则必须精确等长
    （ring 被截断且终窗跨到窗口外 = 信息不足，回退全量）。 }
  if TrueCount > SessionMsgCap + SessionTrimSlack then
  begin
    if System.Length(Msgs) < SessionMsgCap then
      Exit;
    code888.session.pure.FoldKeepLastMsgs(Msgs, SessionMsgCap);
  end
  else if System.Length(Msgs) <> TrueCount then
    Exit;
  { 事件窗：末 ≤SessionMemCap 条（与全量装载同口径） }
  K := Integer(Idx.Count) - SessionMemCap;
  if K < 0 then
    K := 0;
  EvN := Integer(Idx.Count) - K;
  SetLength(Evs, EvN);
  for I := 0 to EvN - 1 do
  begin
    if not RecAt(Idx, K + I, R) then
      Exit;
    if not RecView(R, SV) then
      Exit;
    if not TryEventFromView(SV, Evs[I], EErr) then
      Exit;
  end;
  { 全部校验通过后一次性提交（失败路径零污染）。 }
  FMessages := Msgs;
  FFoldState := State;
  FLife := FinLife;
  FBoundWorktreeId := State.BoundWorktreeId;
  FEvents := Evs;
  FLoadedLines := Idx.SeqTotal;
  FLoadedSize := ASize;
  FEventTotal := Idx.Count;
  FLoadStats.MessageAppends := State.Appends;
  FLoadStats.MessagePayloadParses := State.PayloadParses;
  FLoadStats.MessagePayloadSkipped := State.Appends - State.PayloadParses;
  FLoadStats.MarkersFolded := State.Markers;
  FLoadStats.FoldedMessages := TrueCount;
  FFoldCurrent := True;
  { 序号水位：旁车路径按行数取（既有语义保持不变）。旁车只有大会话才建
    （>= ReplaySnapshotEvery），而真正的 id 重复风险来自小会话的重复打开，
    那条路径走 LoadFullFromText，已在那里按最大序号恢复。 }
  if FSeq <= FEventTotal then
    FSeq := FEventTotal;
  Inc(FLoadStats.ReplayIndexHits);
  Result := True;
end;

function TSession.LoadEventsFromDisk: Integer;
var
  { T-11 单遍装载迭代器（全文一份 + 逐行 view；替代 63k 行中间串数组） }
  It: TEventLineIter;
  Line: TStringView;
  N, Cap, StartIdx, EntryN: Integer;
  Ev: TEvent;
  SeqK, LoopMaxSeq: Int64;
  Err: string;
  Sz: Int64;
  RD: IFile;
  P: string;
  WasShrunk: Boolean;
  EndsNewline: Boolean;
  LastB: Byte;
  { T-11 行号旁车（与本批新事件对齐的物理行号；折叠失败要点名） }
  LineNos: array of Integer;
  NewN, K: Integer;
  TornDrop: Integer;
  { T-11 增量追尾切片（FPC open array 参数无「起点」形式，切片需连续体） }
  NewBatch: array of TEvent;
  { 空行号旁车（内存路径：FPC 不接受 open array 形参的 nil 字面量） }
  NoLines: array of Integer;

  { W7 落盘截断：删 torn 后缀（不可解析字节），前缀不动。只读介质上失败
    即退回纯内存愈合——该介质后续 append 同样失败，不形成粘连。 }
  procedure HealTornTail(const APath: string; const ATornLine: TStringView;
    var ASize: Int64);
  var
    LTorn: Int64;
  begin
    LTorn := Int64(ATornLine.Len);
    if (ASize <= 0) or (LTorn <= 0) or (LTorn > ASize) then
      Exit;
    if FReadOnlyLoad then
      Exit;   { R912：只读体检不得截断真源；内存按前缀折叠即可 }
    try
      Truncate(APath, ASize - LTorn);
      ASize := ASize - LTorn;
      FEventFile := nil;
  FEventLock := nil;
    except
      on E: Exception do
        ;
    end;
  end;

  { T-11 流式全量装载：信封只取 kind/payload 视图（零串物化），折叠沿用
    同一 reducer 环；事件窗只回填最后 ≤SessionMemCap 行（二次解析 ≈3%）。
    失败路径不改任何会话状态：折叠结果在 FoldSessionEventViews 返回真后
    才 ApplyFoldOutcome，FEvents 只在全部校验通过后写入。 }
  procedure LoadFullFromText;
  var
    V: array of TFoldEventView;
    Ring: array of TStringView;
    Env: TEventEnvelopeView;
    LV: TStringView;
    EErr: string;
    Outcome: TSessionFoldOutcome;
    VN, RingN, RingPos, Keep, RingStart, J: Integer;
    VSeq, VSeq2: Int64;
    { T-12 旁车重建：全量单遍顺带记录每条事件的原始字节区间与 CRC32，
      折叠环同时产出 4096 间隔快照；两者一次原子发布为 events.idx。 }
    Recs: array of TReplayEventRec;
    Snaps: TFoldSnapshotArray;
    Idx: TReplayIndex;
    IdxPath: string;
    TornDrop: Integer;
    RecCap: Integer;
  begin
    VSeq := 0;
    It.Init(ReadFileTextVerbatim(P));
    Inc(FLoadStats.EventFileReads);
    SetLength(V, 0);
    SetLength(Ring, SessionMemCap);
    SetLength(Recs, 0);
    VN := 0;
    RingN := 0;
    RingPos := 0;
    TornDrop := 0;
    RecCap := 0;
    Result := 0;
    while It.Next(LV) do
    begin
      if IsBlankEventLineView(LV) then
        Continue;
      if not TryEventEnvelopeFromView(LV, Env, EErr) then
      begin
        if It.AtLastLine and (not EndsNewline) and IsTornTailLineView(LV) then
        begin
          HealTornTail(P, LV, Sz);
          TornDrop := 1;
          Break;
        end;
        raise ESessionCorrupt.CreateAtLine(
          'SessionCorrupt: bad event JSON: ' + EErr, It.LineNo);
      end;
      if VN = System.Length(V) then
      begin
        if VN = 0 then
          SetLength(V, 64)
        else
          SetLength(V, VN * 2);
      end;
      V[VN].Kind := Env.KindId;
      V[VN].LineNo := It.LineNo;
      { 序号水位随全量装载累进（envelope 已解出 id，零额外解析成本）。 }
      VSeq2 := SeqOfEventId(Env.Id.ToString);
      if VSeq2 > VSeq then
        VSeq := VSeq2;
      if Env.HasPayload then
        V[VN].Payload := Env.Payload
      else
        V[VN].Payload := TStringView.Empty;
      { 旁车记录：原始行字节区间（含行尾换行）+ CRC32；读侧逐字节复核后
        才信任快照/尾部索引，任何漂移都按 stale 回退全量。容量按倍增，
        避免 63k 次逐条扩容。 }
      if FPersist then
      begin
        if VN = RecCap then
        begin
          if RecCap = 0 then
            RecCap := 1024
          else
            RecCap := RecCap * 2;
          SetLength(Recs, RecCap);
        end;
        Recs[VN].Offset := QWord(It.LineStart);
        Recs[VN].Len := LongWord(It.LineBytes);
        Recs[VN].Crc := Crc32Of(LV.Data[0], SizeUInt(It.LineBytes));
      end;
      Inc(VN);
      Ring[RingPos] := LV;
      RingPos := (RingPos + 1) mod SessionMemCap;
      if RingN < SessionMemCap then
        Inc(RingN);
      Inc(Result);
    end;
    { torn 尾行已被丢弃并落盘截断：行号基数回退一条，否则同对象后续增量
      装载与旁车 seqTotal 都会错位一行（T-12 修复）。 }
    FLoadedLines := It.Total - TornDrop;
    FLoadedSize := Sz;
    if It.Total <= 0 then
      Exit;
    Inc(FEventTotal, Result);
    Inc(FLoadStats.EventLinesParsed, Result);
    SetLength(V, VN);
    if FPersist then
      SetLength(Recs, VN);
    { 视图指向本次全文，调用期内有效；折叠失败带物理行号。
      T-13：只物化最终消息窗（TrimMessagesLocked 的判据在折叠内一次定形）。
      T-12：同一环按 4096 间隔产出快照（与会话状态逐字段同源）。 }
    if not FoldSessionEventViewsSnap(V, FMessages, FFoldState, Outcome,
      SessionMsgCap, SessionTrimSlack, ReplaySnapshotEvery, 0, Snaps) then
      RaiseFoldCorrupt(Outcome);
    ApplyFoldOutcome(Outcome);
    { 事件窗：只物化最后 RingN 行（装载热路不再持有 63k 事件串） }
    Keep := RingN;
    if Keep > VN then
      Keep := VN;
    SetLength(FEvents, Keep);
    RingStart := (RingPos - Keep + SessionMemCap) mod SessionMemCap;
    for J := 0 to Keep - 1 do
    begin
      LV := Ring[(RingStart + J) mod SessionMemCap];
      if not TryEventFromView(LV, FEvents[J], EErr) then
        raise ESessionCorrupt.Create(
          'SessionCorrupt: bad event JSON: ' + EErr);
    end;
    { 序号水位改用装载循环里记录的 VSeq（见上方 envelope 处）：FEventTotal 是
      「事件行数」，而取号次数多于落事件次数（user queued→promoted、tool 计划
      等只在部分路径落行），行数因此恒小于最大序号；拿行数当水位会让重开会话
      后的新 id 撞上历史 id。max() 只升不降。 }
    if VSeq > FSeq then
      FSeq := VSeq;
    if FSeq <= FEventTotal then
      FSeq := FEventTotal;
    { T-12 旁车重建：小会话不落旁车（既有打开口径保持零额外状态）；
      达到一个快照间隔的会话在全量一遍后原子发布 events.idx，下次打开
      即「校验 + 最近快照 + 微尾」。写失败只影响下次打开成本。 }
    if FPersist and (not FReadOnlyLoad) and (FPersistDir <> '') and
      (VN >= ReplaySnapshotEvery) and (System.Length(Snaps) > 0) then
    begin
      IdxPath := ReplayIndexPath(FPersistDir);
      if IdxPath <> '' then
      begin
        Idx := Default(TReplayIndex);
        Idx.EventFileSize := Sz;
        Idx.Count := VN;
        Idx.SeqTotal := FLoadedLines;
        Idx.Records := Recs;
        Idx.Snapshots := Snaps;
        if ReplayIndexStore(IdxPath, P, Idx) then
          Inc(FLoadStats.ReplayIndexRebuilds);
      end;
    end;
  end;

begin
  Result := 0;
  if (not FPersist) or (FPersistDir = '') then
    Exit;
  P := EventsPath;
  if not Exists(P) then
    Exit;
  EndsNewline := True;
  RD := Open(P, [fmRead]);
  try
    Sz := RD.Size;
    if Sz > 0 then
    begin
      LastB := 0;
      try
        if RD.ReadAt(LastB, 1, Sz - 1) = 1 then
          EndsNewline := (LastB = 10);
      except
        EndsNewline := True;
      end;
    end;
  finally
    RD := nil;
  end;
  if Sz = FLoadedSize then
    Exit;
  WasShrunk := Sz < FLoadedSize;
  if WasShrunk then
  begin
    SetLength(FEvents, 0);
    FLoadedLines := 0;
    FLoadedSize := 0;
    { P0 收缩重置：文件被替换，全量计数归零后按本次解析重建 }
    FEventTotal := 0;
  end;
  { T-11 流式全量装载：无已消费行且内存无事件时走零物化路径；内存已有事件
    （未持久会话后来启用持久化）仍走下方增量路径，语义不变。 }
  if (FLoadedLines = 0) and (System.Length(FEvents) = 0) then
  begin
    { T-12：有旁车且有效（头部/CRC/gen/尾部逐条校验全绿）时只读
      快照环 + 微尾；任何不可信都回退下方全量路径（并重建旁车）。 }
    if (Sz > 0) and EndsNewline and TryLoadFromReplayIndex(P, Sz) then
      Exit;
    LoadFullFromText;
    Exit;
  end;
  { 增量装载：全文一次读盘，逐行取 view 切片喂零拷贝解析；总行数由本遍
    产出（不再预扫全文件计数）。全文只读一次不变量保持。 }
  It.Init(ReadFileTextVerbatim(P));
  Inc(FLoadStats.EventFileReads);
  StartIdx := FLoadedLines;
  N := Length(FEvents);
  EntryN := N;
  { 事件槽按 ×2 增长（异常路径仍按 EntryN 回滚） }
  Cap := N;
  SetLength(LineNos, 0);
  NewN := 0;
  TornDrop := 0;
  try
    while It.Next(Line) do
    begin
      if It.LineNo <= StartIdx then
        Continue;
      if IsBlankEventLineView(Line) then
        Continue;
      (* W1 torn-tail 愈合 + W7 落盘截断：尾行截断形且文件不以换行结尾
        （真半写）即丢尾自愈，仅加载前缀；以换行结尾的完整坏行与中段坏行
        仍 Corrupt fail-closed。仅内存 Break 会留 torn 字节在盘上，下次
        append 粘连成中段坏行致 Corrupt，故同步截断落盘（只删不可解析的
        torn 后缀；events.jsonl 全量保留承诺不受影响）。 *)
      if It.AtLastLine and (not EndsNewline) and
        IsTornTailLineView(Line) and not TryEventFromView(Line, Ev, Err) then
      begin
        HealTornTail(P, Line, Sz);
        TornDrop := 1;
        Break;
      end;
      if N = Cap then
      begin
        if Cap = 0 then
          Cap := 64
        else
          Cap := Cap * 2;
        SetLength(FEvents, Cap);
      end;
      if NewN = Length(LineNos) then
        SetLength(LineNos, NewN * 2 + 64);
      { 直接解析进槽位：免一次 TEvent 托管记录拷贝（RTTI init/copy + 5 个
        字符串的 refcount 往返），异常路径由下方 EntryN 回滚收口。 }
      if not TryEventFromView(Line, FEvents[N], Err) then
        raise ESessionCorrupt.CreateAtLine(
          'SessionCorrupt: bad event JSON: ' + Err, It.LineNo);
      LineNos[NewN] := It.LineNo;
      Inc(NewN);
      Inc(N);
      Inc(Result);
      { 序号水位随装载累进：裁剪后内存窗不再含全量，必须在这里记。 }
      SeqK := SeqOfEventId(FEvents[N - 1].Id);
      if SeqK > LoopMaxSeq then
        LoopMaxSeq := SeqK;
    end;
  except
    SetLength(FEvents, EntryN);
    raise;
  end;
  if Cap <> N then
    SetLength(FEvents, N);
  { 同 torn 口径：被丢弃的尾行不计入行号基数。 }
  FLoadedLines := It.Total - TornDrop;
  FLoadedSize := Sz;
  { 文件已增长但物理行数未增（例：末行补上换行）：无新事件，沿旧短路语义 }
  if FLoadedLines <= StartIdx then
  begin
    SetLength(LineNos, NewN);
    Exit;
  end;
  Inc(FEventTotal, Result);
  Inc(FLoadStats.EventLinesParsed, Result);
  { T-11 单环折叠：在事件窗截断前消费本批全量（messages/life/bind 同环产出）。
    - EntryN = 0：全量装载 → 全量折叠（磁盘行号齐备）
    - EntryN > 0 且折叠结果当前：续折本批切片（不重读全文）；被窗裁剪过轨迹
      遇 keep-前缀回滚 marker 时改走全文重折保真回退
    - 其余：内存窗径折叠（无行号，沿旧内存文面） }
  SetLength(LineNos, NewN);
  if EntryN = 0 then
    FoldEvents(FEvents, LineNos)
  else if FFoldCurrent then
  begin
    { 增量追尾：只折本批新事件（连续切片拷贝；规模 = 本批新增事件数，
      与折叠本身同阶，远小于 jsonl 全文重读） }
    SetLength(NewBatch, N - EntryN);
    for K := EntryN to N - 1 do
      NewBatch[K - EntryN] := FEvents[K];
    if FoldExtendNeedsFullRead(NewBatch) then
      FoldAllFromDiskLocked(P)
    else
      FoldEventsExtend(NewBatch, LineNos);
  end
  else
    FoldEvents(FEvents, NoLines);
  { P0 内存上限 2000 事件滞后截断（游标仍记物理行，增量追尾不受影响；
    消息轨窗上限由 RebuildMessagesFromEvents 收口，导出回放复现全历史） }
  TrimEventsLocked;
  { 序号水位：装载循环已对本批每个事件取过 SeqOfEventId（见 LoopMaxSeq），
    弹窗裁剪后内存窗只剩末 2000 条，不能在这里重扫。 }
  if LoopMaxSeq > FSeq then
    FSeq := LoopMaxSeq;
  if FSeq <= FEventTotal then
    FSeq := FEventTotal;
end;

{ T-11 单遍装载后收口：装载路径已在 LoadEventsFromDisk 单环折叠（FFoldCurrent
  = 真），此处只施加消息窗上限；未折叠（无持久/无文件/外部改动后）才从内存
  事件轨折叠（无行号 = 旧内存文面）。磁盘重读分支已删除（全文只读一次）。 }
procedure TSession.RebuildMessagesFromEvents;
var
  { 内存窗径无行号旁车（空数组 = 旧内存文面） }
  NoLines: array of Integer;
begin
  if not FFoldCurrent then
    FoldEvents(FEvents, NoLines);
  TrimMessagesLocked;
end;

procedure TSession.SaveMeta;
var
  AMeta: TSessionMeta;
  AMetaPath: string;
  Need: Boolean;
begin
  FMu.Acquire;
  try
    Need := FPersist;
    if not Need then
      Exit;
    AMeta := SnapshotMetaLocked;
    AMetaPath := PathJoin2(FPersistDir, 'meta.json');
  finally
    FMu.Release;
  end;
  { K1 原子化锁外落盘（与 FlushPendingOutside 同保证；caller 已在 FMu 外） }
  try
    EnsurePersistDir;
    WriteMetaOutside(AMeta, AMetaPath);
  except
    on E: ESessionOpFailed do
      raise;
    on E: ECore do
      raise ESessionOpFailed.CreateEx(
        'SessionOpFailed: save meta.json: ' + E.Message,
        'Check disk permissions under session directory');
    on E: ENextPasError do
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
  B.Key('sandbox_profile'); B.Str(M.SandboxProfile);
  B.Key('sandbox_mode'); B.Str(M.SandboxMode);
  B.Key('provider_name'); B.Str(M.ProviderName);
  { T-23 模型选择（旧档缺键 → ''=沿 provider 缺省） }
  B.Key('model'); B.Str(M.ModelName);
  B.Key('effort'); B.Str(M.Effort);
  B.Key('parent_session_id'); B.Str(M.ParentSessionId);
  B.Key('project_id'); B.Str(M.ProjectId);
  { SESSION-TREE 摘要行只读面（新键；旧档缺键 → 读侧回落 '' / -1） }
  B.Key('last_user_text'); B.Str(M.LastUserText);
  B.Key('rounds'); B.Int(M.Rounds);
  { A05d/A05e：预算限额与已用（0 = 未设/无限；旧档缺键同义）。 }
  B.Key('budget_tokens_limit'); B.Int(M.BudgetTokensLimit);
  B.Key('budget_tools_limit'); B.Int(M.BudgetToolsLimit);
  B.Key('budget_tokens_used'); B.Int(M.BudgetTokensUsed);
  B.Key('budget_tools_used'); B.Int(M.BudgetToolsUsed);
  B.Key('session_format'); B.Int(1);
  B.EndObject;
  Result := B.ToString;
end;

function TryMetaBudgetInt(const ARoot: TJsonValue; const AKey: string;
  out AValue: Int64; out AErr: string): Boolean;
var
  V: TJsonValue;
begin
  AValue := 0;
  AErr := '';
  Result := True;
  if not ARoot.ObjectHas(AKey) then
    Exit;
  V := ARoot.ObjectGet(AKey);
  if (not V.IsValid) or (V.Kind <> jnkInt) then
  begin
    AErr := 'meta ' + AKey + ' not integer';
    Exit(False);
  end;
  AValue := V.AsInt;
  if AValue < 0 then
  begin
    AErr := 'meta ' + AKey + ' negative';
    Exit(False);
  end;
end;

function TryMetaFromJSON(const Json: string; out M: TSessionMeta; out Err: string): Boolean;
var
  Doc: IJsonDocument;
  Root, V: TJsonValue;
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
  M.ModelName := '';
  M.Effort := '';
  M.ParentSessionId := '';
  M.ProjectId := '';
  { SESSION-TREE 摘要行只读面：缺键 = 旧档未供给（rounds -1 → 读侧省去
    该段，不编造；last_user_text '' → 摘要行留白） }
  M.LastUserText := '';
  M.Rounds := -1;
  M.FormatVersion := 1;
  M.BudgetTokensLimit := 0;
  M.BudgetToolsLimit := 0;
  M.BudgetTokensUsed := 0;
  M.BudgetToolsUsed := 0;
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
  if Root.ObjectHas('session_format') then
  begin
    V := Root.ObjectGet('session_format');
    if (V.IsValid) and (V.Kind = jnkInt) then
      M.FormatVersion := V.AsInt;
    if M.FormatVersion > 1 then
    begin
      Err := 'unsupported session format ' + IntToStr(M.FormatVersion) +
        ' (this build supports 1)';
      Exit(False);
    end;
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
  if Root.ObjectHas('sandbox_profile') then
    M.SandboxProfile := ViewToStr(Root.ObjectGet('sandbox_profile').AsStr)
  else
    M.SandboxProfile := '';
  if Root.ObjectHas('sandbox_mode') then
    M.SandboxMode := ViewToStr(Root.ObjectGet('sandbox_mode').AsStr)
  else
    M.SandboxMode := '';
  if Root.ObjectHas('provider_name') then
    M.ProviderName := ViewToStr(Root.ObjectGet('provider_name').AsStr)
  else
    M.ProviderName := '';
  if Root.ObjectHas('model') then
    M.ModelName := ViewToStr(Root.ObjectGet('model').AsStr)
  else
    M.ModelName := '';
  if Root.ObjectHas('effort') then
    M.Effort := ViewToStr(Root.ObjectGet('effort').AsStr)
  else
    M.Effort := '';
  if Root.ObjectHas('parent_session_id') then
    M.ParentSessionId := ViewToStr(Root.ObjectGet('parent_session_id').AsStr)
  else
    M.ParentSessionId := '';
  if Root.ObjectHas('project_id') then
    M.ProjectId := ViewToStr(Root.ObjectGet('project_id').AsStr)
  else
    M.ProjectId := '';
  { SESSION-TREE 摘要行只读面：缺键保持初值（'' / -1 = 未供给） }
  if Root.ObjectHas('last_user_text') then
    M.LastUserText := ViewToStr(Root.ObjectGet('last_user_text').AsStr)
  else
    M.LastUserText := '';
  if Root.ObjectHas('rounds') then
    M.Rounds := Integer(Root.ObjectGet('rounds').AsInt)
  else
    M.Rounds := -1;
  { A05d/A05e：缺键 = 旧档未供给（0 = 无限/未用）；负数/错误类型拒绝，
    避免伪造一个不可能运行的预算账户。 }
  if not TryMetaBudgetInt(Root, 'budget_tokens_limit',
    M.BudgetTokensLimit, Err) then
    Exit(False);
  if not TryMetaBudgetInt(Root, 'budget_tools_limit',
    M.BudgetToolsLimit, Err) then
    Exit(False);
  if not TryMetaBudgetInt(Root, 'budget_tokens_used',
    M.BudgetTokensUsed, Err) then
    Exit(False);
  if not TryMetaBudgetInt(Root, 'budget_tools_used',
    M.BudgetToolsUsed, Err) then
    Exit(False);
  Err := '';
  Result := True;
end;

procedure SortSessionsByUpdatedDesc(var Arr: TSessionMetaArray);
var
  N, I: Integer;
  Idx: array of Integer;
  TmpArr: TSessionMetaArray;
  { 排序键：UpdatedAt 降序（最新在前）；同戳再按 Id 升序。
    时间戳是秒级（NowTs 用 %Y-%m-%dT%H:%M:%S），同秒写入的两条会话在旧实现里
    顺序随输入序抖动（Hoare 划分会把相等键对换，输入序又随目录枚举/索引重建而变），
    列表与发现面因此不可复现。加 Id 兜底后同秒序恒定（K6.10 位置断言、左树会话
    列表、Presence 发现面三处共享此序）。 }
  function MetaBefore(const A, B: TSessionMeta): Boolean;
  begin
    if A.UpdatedAt <> B.UpdatedAt then
      Result := A.UpdatedAt > B.UpdatedAt
    else
      Result := A.Id < B.Id;
  end;
  procedure QuickSortIdx(L, R: Integer);
  var
    Lo, Hi: Integer;
    Pivot: TSessionMeta;
    Swp: Integer;
  begin
    Lo := L;
    Hi := R;
    Pivot := Arr[Idx[(L + R) div 2]];
    repeat
      while MetaBefore(Arr[Idx[Lo]], Pivot) do
        Inc(Lo);
      while MetaBefore(Pivot, Arr[Idx[Hi]]) do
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

function BudgetUsedFromPayload(const APayload: string; out ATokens,
  ATools: Int64): Boolean;
var
  Doc: IJsonDocument;
  Root, V: TJsonValue;
begin
  Result := False;
  ATokens := 0;
  ATools := 0;
  Doc := JsonParse(APayload);
  if Doc.HasError then
    Exit;
  Root := Doc.Root;
  if not Root.IsObject then
    Exit;
  V := Root.ObjectGet('tokens_used');
  if not V.IsValid then
    Exit;
  ATokens := V.AsInt;
  V := Root.ObjectGet('tools_used');
  if not V.IsValid then
    Exit;
  ATools := V.AsInt;
  if (ATokens < 0) or (ATools < 0) then
    Exit;
  Result := True;
end;

function LoadSessionInternal(const AHome, AWorkspaceKey,
  ASessionId: string; AReadOnly: Boolean): TSession;
var
  Dir, MetaP, EventsP, MetaText, Err: string;
  Loaded: TSession;
  Meta: TSessionMeta;
  I: Integer;
  UsedTokens, UsedTools: Int64;
begin
  RequireValidSessionId(ASessionId, 'LoadSession');
  Dir := SessionPersistPath(AHome, AWorkspaceKey, ASessionId);
  MetaP := PathJoin2(Dir, 'meta.json');
  EventsP := PathJoin2(Dir, 'events.jsonl');
  if not Exists(Dir) then
    raise ESessionNotFound.Create('SessionNotFound: ' + ASessionId);
  { 目录在但两个持久文件都没有 = **损坏**，不是「不存在」。
    区分两者的理由：`session not found`（CLI 退出 1）是「你找错了 id」，
    而「id 对、目录在、文件被清空/丢失」是「数据坏了」（退出 2）——后者
    需要用户去恢复/检查，把它报成「不存在」会引导用户以为记错了 id。
    契约 §5：2 = 运行时错误 / 会话文件损坏。 }
  if (not Exists(MetaP)) and (not Exists(EventsP)) then
    raise ESessionCorrupt.Create('SessionCorrupt: no meta/events for ' + ASessionId);
  Loaded := TSession.Create(ASessionId, '');
  Meta := Default(TSessionMeta);
  try
    Loaded.FReadOnlyLoad := AReadOnly;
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
      end
      else if Pos('unsupported session format', Err) > 0 then
        raise ESessionCorrupt.Create('SessionCorrupt: ' + Err);
    end;
    SetLength(Loaded.FEvents, 0);
    Loaded.LoadEventsFromDisk;
    { A05d/A05e/A05f：meta 恢复限额与已用；随后以事件真源对账末条
      budget_updated（FlushPendingOutside 先写 events 后写 meta，崩溃窗口
      会让 meta 落后）。max() 单调：坏/旧事件只可能让对账结果不变。
      直接写 FBudget 而不走 InitBudget，保证只读装载零写盘。 }
    Loaded.FBudget := EmptySessionBudget;
    Loaded.FBudget.TokensLimit := Meta.BudgetTokensLimit;
    Loaded.FBudget.ToolsLimit := Meta.BudgetToolsLimit;
    Loaded.FBudget.TokensUsed := Meta.BudgetTokensUsed;
    Loaded.FBudget.ToolsUsed := Meta.BudgetToolsUsed;
    for I := High(Loaded.FEvents) downto 0 do
      if Loaded.FEvents[I].Kind = EK_BUDGET_UPDATED then
        if BudgetUsedFromPayload(string(Loaded.FEvents[I].Payload),
          UsedTokens, UsedTools) then
        begin
          if UsedTokens > Loaded.FBudget.TokensUsed then
            Loaded.FBudget.TokensUsed := UsedTokens;
          if UsedTools > Loaded.FBudget.ToolsUsed then
            Loaded.FBudget.ToolsUsed := UsedTools;
          Break;
        end;
    { P0 序号水位 = 装载期观测到的历史最大序号（LoadEventsFromDisk 累进记录）。
      不能用 WAL 行数：NextId 每次取号都递增，而并非每次取号都落事件（user
      queued→promoted、tool 计划等只在部分路径落行），行数因此恒小于最大序号。
      旧实现取行数当水位，重开会话后新 id 会撞上历史 id——实测第二次 analyze
      就产生 ev-…-101 / msg-…-105 重复，flightrec 报 durable_mismatch。
      max() 单调，只升不降：老会话（水位缺失）仍按行数兜底。 }
    if Loaded.FEventTotal > Loaded.FSeq then
      Loaded.FSeq := Loaded.FEventTotal;
    { T-11：折叠（messages/life/bind）已由 LoadEventsFromDisk 单环产出，
      此处收口消息窗上限（见 RebuildMessagesFromEvents） }
    Loaded.RebuildMessagesFromEvents;
    if (Loaded.FBoundWorktreeId = '') and (Meta.BoundWorktreeId <> '') then
      Loaded.FBoundWorktreeId := Meta.BoundWorktreeId;
    Loaded.FSandboxProfile := Meta.SandboxProfile;
    Loaded.FSandboxMode := Meta.SandboxMode;
    Loaded.FProviderName := Meta.ProviderName;
    Loaded.FModelName := Meta.ModelName;
    Loaded.FEffort := Meta.Effort;
    Loaded.FParentSessionId := Meta.ParentSessionId;
  except
    Loaded.Free;
    raise;
  end;
  Result := Loaded;
end;

function LoadSession(const AHome, AWorkspaceKey, ASessionId: string): TSession;
begin
  Result := LoadSessionInternal(AHome, AWorkspaceKey, ASessionId, False);
end;

function LoadSessionReadOnly(const AHome, AWorkspaceKey,
  ASessionId: string): TSession;
begin
  Result := LoadSessionInternal(AHome, AWorkspaceKey, ASessionId, True);
end;

function ListSessions(const AHome, AWorkspaceKey: string; AIncludeHidden: Boolean): TSessionMetaArray;
var
  Base: string;
  Entries: TDirEntryArray;
  I, N: Integer;
  Child, MetaP, MetaText, Err: string;
  M: TSessionMeta;
  MetaOk: Boolean;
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
    MetaOk := False;
    if Exists(MetaP) then
    begin
      MetaText := ReadFileText(MetaP);
      MetaOk := TryMetaFromJSON(MetaText, M, Err);
      if MetaOk then
      begin
        if M.Id = '' then
          M.Id := Entries[I].Name;
        if M.WorkspaceKey = '' then
          M.WorkspaceKey := AWorkspaceKey;
      end
      else
        M.Id := Entries[I].Name;
    end;
    { R898：meta 是**可重建缓存**——缺失/损坏时不能把 sessions 列成
      `msgs=0 events=0`（谎报空会话，用户会以为数据没了）。列表面**不做
      全量重放**（10 个会话 × 大 WAL = 秒级；实测 6.7 万事件单会话重放
      149ms，而流式数行仅 8ms），只用**流式行数探针**补齐 events 这一列
      ——它是列表里唯一能从真源廉价得到的计数；msgs 需真重放才能得到，
      列表面宁可留 0（有 EventCount>0 即说明「有历史」）也不编造。 }
    if (not MetaOk) and (M.EventCount = 0) then
      M.EventCount := CountEventLinesOnDisk(AHome, AWorkspaceKey,
        Entries[I].Name);
    if (not AIncludeHidden) and M.Hidden then
      Continue;
    SetLength(Result, N + 1);
    Result[N] := M;
    Inc(N);
  end;
  if N > 1 then
    SortSessionsByUpdatedDesc(Result);
end;

function ListSessionsRecent(const AHome, AWorkspaceKey: string; ALimit: Integer; AIncludeHidden: Boolean): TSessionMetaArray;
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

function FindSessionMetaById(const AHome, ASessionId: string;
  out AWKey, ARoot: string): Boolean;
var
  Root: string;
  Entries: TDirEntryArray;
  I: Integer;
  Candidate, MetaP, MetaText, Err, CandidateRoot: string;
  BestUpdated: string;
  M: TSessionMeta;
  Found: Boolean;
begin
  AWKey := '';
  ARoot := '';
  Result := False;
  if (AHome = '') or (not IsValidSessionId(ASessionId)) then
    Exit;
  Root := PathJoin2(AHome, 'sessions');
  if not IsDir(Root) then
    Exit;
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
    CandidateRoot := '';
    if Exists(MetaP) then
    begin
      MetaText := ReadFileText(MetaP);
      if TryMetaFromJSON(MetaText, M, Err) then
        CandidateRoot := M.Root
      else
        M.UpdatedAt := '';
    end;
    if (AWKey = '') or (M.UpdatedAt > BestUpdated) then
    begin
      AWKey := Entries[I].Name;
      BestUpdated := M.UpdatedAt;
      ARoot := CandidateRoot;
    end;
  end;
  Result := Found;
end;

function TrySessionRootById(const AHome, ASessionId: string;
  out ARoot: string): Boolean;
var
  WKey: string;
begin
  Result := FindSessionMetaById(AHome, ASessionId, WKey, ARoot);
end;

function LoadSessionByIdInternal(const AHome, ASessionId: string;
  AReadOnly: Boolean): TSession;
var
  WKey, ARoot: string;
begin
  RequireValidSessionId(ASessionId, 'LoadSessionById');
  if not FindSessionMetaById(AHome, ASessionId, WKey, ARoot) then
    raise ESessionNotFound.Create('SessionNotFound: ' + ASessionId);
  if AReadOnly then
    Result := LoadSessionReadOnly(AHome, WKey, ASessionId)
  else
    Result := LoadSession(AHome, WKey, ASessionId);
end;

function LoadSessionById(const AHome, ASessionId: string): TSession;
begin
  Result := LoadSessionByIdInternal(AHome, ASessionId, False);
end;

function LoadSessionByIdReadOnly(const AHome, ASessionId: string): TSession;
begin
  Result := LoadSessionByIdInternal(AHome, ASessionId, True);
end;

function LoadSessionByIdInWorkspaceInternal(const AHome, AWorkspaceKey,
  ASessionId: string; AReadOnly: Boolean): TSession;
begin
  { 目录在即视为本地命中：损坏档必须本地报错，不能静默读到别的 workspace。 }
  if (AWorkspaceKey <> '') and
    IsDir(SessionPersistPath(AHome, AWorkspaceKey, ASessionId)) then
  begin
    if AReadOnly then
      Result := LoadSessionReadOnly(AHome, AWorkspaceKey, ASessionId)
    else
      Result := LoadSession(AHome, AWorkspaceKey, ASessionId);
  end
  else if AReadOnly then
    Result := LoadSessionByIdReadOnly(AHome, ASessionId)
  else
    Result := LoadSessionById(AHome, ASessionId);
end;

function LoadSessionByIdInWorkspace(const AHome, AWorkspaceKey,
  ASessionId: string): TSession;
begin
  Result := LoadSessionByIdInWorkspaceInternal(AHome, AWorkspaceKey,
    ASessionId, False);
end;

function LoadSessionByIdInWorkspaceReadOnly(const AHome, AWorkspaceKey,
  ASessionId: string): TSession;
begin
  Result := LoadSessionByIdInWorkspaceInternal(AHome, AWorkspaceKey,
    ASessionId, True);
end;

{ F-series Wave 1a: 事件行扫描单源——Fork/Cursor/Preview 同口径
  （空白行跳过但物理行号含空白计数；分支点取最后一次命中，与旧 Fork 同形；
  白名单全轨检查，AEnforceAdmitted=False 时 cursor 只找分支点）。 }
function SessionEventScanLines(const ALines: TStringArray; const ABeforeMessageId: string; AEnforceAdmitted: Boolean): TSessionScanResult;
var
  I: Integer;
  Ev: TEvent;
  Err: string;
  Doc: IJsonDocument;
begin
  Result.Outcome := ssoOk;
  Result.Keep := 0;
  Result.Total := 0;
  Result.ErrLine := 0;
  Result.Err := '';
  for I := 0 to High(ALines) do
  begin
    if Trim(ALines[I]) = '' then
      Continue;
    Inc(Result.Total);
    if not TryEventFromJSON(ALines[I], Ev, Err) then
    begin
      Result.Outcome := ssoBadJson;
      Result.ErrLine := I + 1;
      Result.Err := Err;
      Exit;
    end;
    { W5 白名单断言：非许可 kind 不默许携带（复制路径不动，行为收紧为显式失败） }
    if AEnforceAdmitted and (not IsForkAdmittedKind(Ev.Kind)) then
    begin
      Result.Outcome := ssoKindRejected;
      Result.ErrLine := I + 1;
      Result.Err := Ev.Kind;
      Exit;
    end;
    if Ev.Kind = EK_MESSAGE_APPENDED then
    begin
      Doc := JsonParse(string(Ev.Payload));
      if (not Doc.HasError) and (Doc.Root.ObjectGet('id').AsStr.ToString = ABeforeMessageId) then
        Result.Keep := I + 1;
    end;
  end;
end;

{ F-series Wave 1a: 前缀字节装配——行原文逐行 + #10（含空白行，与 Keep 同口径；
  旧代码 Trim 重写丢空行，本函数修复字节前缀一致，属 F-B2 修复）。 }
function SessionEventPrefixBody(const ALines: TStringArray; AKeep: Integer): string;
var
  I, N: Integer;
begin
  Result := '';
  if AKeep <= 0 then
    Exit;
  N := AKeep;
  if N > Length(ALines) then
    N := Length(ALines);
  for I := 0 to N - 1 do
    Result := Result + ALines[I] + #10;
end;

{ F-series Wave 1b: 会话元匹配谓词单源（index/find 与门面 hits 同调）。 }
function SessionMetaMatchesQuery(const M: TSessionMeta; const Needle: string): Boolean;
begin
  if Needle = '' then
    Exit(True);
  Result := (Pos(Needle, LowerCase(M.Id)) > 0) or
    (Pos(Needle, LowerCase(M.Title)) > 0);
end;

{ F-series Wave 1c: 分支直系查询（读侧抽出；归档 BFS 与分支列表共用）。 }
function ListForkChildren(const AHome, AWorkspaceKey, AParentId: string): TSessionMetaArray;
var
  All: TSessionMetaArray;
  I, N: Integer;
begin
  Result := nil;
  if AParentId = '' then
    Exit;
  All := ListSessions(AHome, AWorkspaceKey, True);
  N := 0;
  SetLength(Result, Length(All));
  for I := 0 to High(All) do
    if All[I].ParentSessionId = AParentId then
    begin
      Result[N] := All[I];
      Inc(N);
    end;
  SetLength(Result, N);
end;

{ F-series Wave 1c: 分支后代收集纯面（与归档既有 BFS 同序：Seed 首位，
  其后按快照序 fixpoint；调用方传单快照，零 IO）。 }
procedure CollectForkDescendants(const AMetas: TSessionMetaArray; const ASeedId: string; out AIds: TStringArray);
var
  I: Integer;
  Changed: Boolean;

  function InIds(const AId: string): Boolean;
  var
    K: Integer;
  begin
    for K := 0 to High(AIds) do
      if AIds[K] = AId then
        Exit(True);
    Result := False;
  end;

  procedure Collect(const AId: string);
  begin
    if InIds(AId) then
      Exit;
    SetLength(AIds, Length(AIds) + 1);
    AIds[High(AIds)] := AId;
  end;

begin
  SetLength(AIds, 0);
  if ASeedId = '' then
    Exit;
  Collect(ASeedId);
  repeat
    Changed := False;
    for I := 0 to High(AMetas) do
    begin
      if AMetas[I].ParentSessionId = '' then
        Continue;
      if not InIds(AMetas[I].ParentSessionId) then
        Continue;
      if InIds(AMetas[I].Id) then
        Continue;
      Collect(AMetas[I].Id);
      Changed := True;
    end;
  until not Changed;
end;

{ F-series Wave 1d: fork 调用前只读预览（Load 定位源桶 + 读 events + 同口径扫描；
  零写盘；失败以 Boolean+Err 返回，不抛错，供 TUI/server 调用前断言）。 }
function ForkPreview(const AHome, ASourceId, ABeforeMessageId: string; out P: TForkPreview): Boolean;
var
  Src: TSession;
  EventsP: string;
  Lines: TStringArray;
  Scan: TSessionScanResult;
  Body: string;
begin
  Result := False;
  P.Found := False;
  P.Keep := 0;
  P.Total := 0;
  P.Admitted := True;
  P.Bytes := 0;
  P.Err := '';
  try
    Src := LoadSessionById(AHome, ASourceId);
  except
    on E: ESessionNotFound do
    begin
      P.Err := 'SessionOpFailed: fork preview source not found: ' + ASourceId;
      Exit;
    end;
    on E: ESessionError do
    begin
      P.Err := 'SessionOpFailed: fork preview source unreadable: ' + ASourceId;
      Exit;
    end;
  end;
  try
    EventsP := PathJoin2(SessionPersistPath(AHome, Src.WorkspaceKey, ASourceId), 'events.jsonl');
    if not Exists(EventsP) then
    begin
      P.Err := 'SessionOpFailed: fork source ' + ASourceId + ' has no events';
      Exit;
    end;
    try
      Lines := ReadFileLines(EventsP);
    except
      on E: ECore do
      begin
        P.Err := 'SessionOpFailed: fork read: ' + E.Message;
        Exit;
      end;
      on E: ENextPasError do
      begin
        P.Err := 'SessionOpFailed: fork read: ' + E.Message;
        Exit;
      end;
    end;
    Scan := SessionEventScanLines(Lines, ABeforeMessageId, True);
    P.Total := Scan.Total;
    if Scan.Outcome = ssoBadJson then
    begin
      P.Err := 'SessionCorrupt: bad event JSON at line ' + IntToStr(Scan.ErrLine);
      Exit;
    end;
    if Scan.Outcome = ssoKindRejected then
    begin
      P.Admitted := False;
      P.Err := 'SessionOpFailed: fork rejects kind ' + Scan.Err;
      Exit;
    end;
    if Scan.Keep = 0 then
    begin
      P.Err := 'SessionOpFailed: fork point ' + ABeforeMessageId + ' not found in ' + ASourceId;
      Exit;
    end;
    Body := SessionEventPrefixBody(Lines, Scan.Keep);
    P.Found := True;
    P.Keep := Scan.Keep;
    P.Bytes := Length(Body);
    Result := True;
  finally
    Src.Free;
  end;
end;

function ForkSession(const AHome, ASourceId, ABeforeMessageId: string): TSession;
begin
  Result := ForkSessionEx(AHome, ASourceId, ABeforeMessageId, '');
end;

function ForkSessionEx(const AHome, ASourceId, ABeforeMessageId, ATitle: string): TSession;
var
  Src: TSession;
  Lines: TStringArray;
  Scan: TSessionScanResult;
  Body: string;
  EventsP: string;
  NewId: string;
  Forked: TSession;
begin
  Src := LoadSessionById(AHome, ASourceId);
  try
    EventsP := PathJoin2(SessionPersistPath(AHome, Src.WorkspaceKey, ASourceId), 'events.jsonl');
    if not Exists(EventsP) then
      raise ESessionOpFailed.Create('SessionOpFailed: fork source ' + ASourceId + ' has no events');
    try
      Lines := ReadFileLines(EventsP);
    except
      on E: ECore do
        raise ESessionOpFailed.Create('SessionOpFailed: fork read: ' + E.Message);
      on E: ENextPasError do
        raise ESessionOpFailed.Create('SessionOpFailed: fork read: ' + E.Message);
    end;
    { F-series Wave 1a: 同口径扫描单源（白名单全轨检查；Keep 为物理行，含空白行计数） }
    Scan := SessionEventScanLines(Lines, ABeforeMessageId, True);
    if Scan.Outcome = ssoBadJson then
      raise ESessionCorrupt.CreateAtLine('SessionCorrupt: bad event JSON', Scan.ErrLine);
    if Scan.Outcome = ssoKindRejected then
      raise ESessionOpFailed.Create('SessionOpFailed: fork rejects kind ' + Scan.Err);
    if Scan.Keep = 0 then
      raise ESessionOpFailed.Create('SessionOpFailed: fork point ' + ABeforeMessageId + ' not found in ' + ASourceId);
    { F-series Wave 1a: 字节前缀装配（行原文保留，空白行不丢，与 Keep 同口径） }
    Body := SessionEventPrefixBody(Lines, Scan.Keep);
    NewId := NewSessionId;
    Forked := TSession.Create(NewId, Src.Root);
    Forked.EnablePersist(AHome, Src.WorkspaceKey);
    try
      { K1 原子化：fork 全量拷贝同样经 WriteAtomic，半写不污染目标会话 }
      WriteAtomic(PathJoin2(Forked.PersistDir, 'events.jsonl'),
        StringToBytes(Body), PermDefault);
      Forked.SaveMeta;
    finally
      Forked.Free;
    end;
    Result := LoadSessionById(AHome, NewId);
    Result.ParentSessionId := ASourceId;
    if ATitle = '' then
      Result.Title := Src.Title + ' (fork)'
    else
      Result.Title := ATitle;
    Result.SaveMeta;
  finally
    Src.Free;
  end;
  { S-T5 落点注记：本层不调 SessionIndexUpdate（index→core 单向，低层禁反指门面/index）；
    增量 upsert 由门面 ForkSessionEx 成功后补，失败降级读侧重建。 }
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
  Result := Exists(MetaP) or Exists(EventsP);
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
begin
  { RB59：旧实现 = 's-' + 秒级时间戳 + '-' + (GetTickCount64 mod 1000000)。
    两次调用落在**同一毫秒**即产生相同 ID（实测 200 次紧邻调用撞 199 次），
    后果是 ForkSession 连做两次时第二个 fork 静默覆盖第一个——用户永久丢一个
    分支且无报错。改用 core 单调 UUIDv7（同毫秒内靠计数器保证唯一，超出 4096
    个/毫秒才推进逻辑时间戳），去掉横线保持路径友好。
    四家对照：codex `Uuid::new_v4` / grok `Uuid::now_v7()` / opencode
    `Identifier.ascending`（时间戳+计数器+随机尾）/ deepseek-harness `uuid4().hex`——
    四家无一使用「秒级时间戳+毫秒计数器」这种会碰撞的形；单调 v7 同时满足唯一性与
    可排序（opencode 的 ascending 与本仓取同一路）。 }
  Result := 's-' + UuidV7MonotonicRaw.ToStringNoDash;
end;

function TryPeekSessionMeta(const AHome, AWorkspaceKey, ASessionId: string; out M: TSessionMeta; out Err: string): Boolean;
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

function SessionDirActive(const ADir: string): Boolean;
var
  F: IFile;
  P: string;
begin
  { P02 fail-closed 三态：目录不在=不活跃；租约文件缺失=无持有者；
    文件在但独占锁拿不到=活跃；探测异常=按活跃（拒绝破坏性删除）。 }
  Result := True;
  if not IsDir(ADir) then
    Exit(False);
  P := PathJoin2(ADir, '.session.lock');
  if not Exists(P) then
    Exit(False);
  try
    F := Open(P, [fmRead, fmWrite]);
    try
      Result := not F.TryLock(flkExclusive);
      if not Result then
        F.Unlock;
    finally
      F := nil;
    end;
  except
    Result := True;
  end;
end;

function SessionIsActive(const AHome, AWorkspaceKey, ASessionId: string): Boolean;
var
  Dir: string;
begin
  Result := True;
  if not IsValidSessionId(ASessionId) then
    Exit;
  if AWorkspaceKey = '' then
    Exit;
  Dir := SessionPersistPath(AHome, AWorkspaceKey, ASessionId);
  Result := SessionDirActive(Dir);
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
  { P02：活跃租约持有中一律拒绝（进程崩溃由内核释放 flock，无陈旧标记）。 }
  if SessionDirActive(Dir) then
    Exit;
  try
    RemoveAll(Dir);
  except
    on E: ECore do
      Exit(False);
    on E: ENextPasError do
      Exit(False);
  end;
  Result := not IsDir(Dir);
end;

function RenameSession(const AHome, AWorkspaceKey, ASessionId, ANewTitle: string): Boolean;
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
    { K1 原子化：重命名改标题同样经 WriteAtomic，与 SaveMeta 同保证 }
    WriteAtomic(PathJoin2(SessionPersistPath(AHome, AWorkspaceKey, ASessionId), 'meta.json'),
      StringToBytes(MetaToJSON(M)), PermDefault);
  except
    on E: ECore do
      Exit(False);
    on E: ENextPasError do
      Exit(False);
  end;
  Result := True;
  { S-T5 落点注记：本层不调 SessionIndexUpdate（index→core 单向）；增量 upsert 由门面
    RenameSession 成功后补，失败降级读侧重建。 }
end;

function CountEventLinesOnDisk(const AHome, AWorkspaceKey, ASessionId: string): Integer;
var
  Path: string;
  Scanner: IScanner;
begin
  Result := 0;
  if not IsValidSessionId(ASessionId) then
    Exit;
  Path := PathJoin2(SessionPersistPath(AHome, AWorkspaceKey, ASessionId), 'events.jsonl');
  if not Exists(Path) then
    Exit;
  { L3/T5 fail-open：读盘竞态（kill-9/清理并发删档、路径被目录占位）一律 0
    不抛，与 SessionEventCursorFind 同口径；调用方按“行位不存在”重跑，
    永不因此变 -32603 吞请求。
    R898：改**流式逐行扫描**（ScanFileLines，与 SessionEventListPaged 同源
    机制）——旧的 ReadFileLines 把整份 WAL 读成字符串数组，6.7 万事件实测
    102ms；流式扫描同量级只需 ~8ms，而本函数在 `ListSessions` 的
    「meta 缺失」分支里对**每个**会话各调一次，整数组方案的代价会按会话数
    线性放大。语义（非空行计数、异常 fail-open 返 0）逐条不变。 }
  try
    Scanner := ScanFileLines(Path);
  except
    on E: ECore do
      Exit;
    on E: ENextPasError do
      Exit;
  end;
  try
    while Scanner.Scan do
      if Trim(Scanner.Text) <> '' then
        Inc(Result);
  except
    on E: ECore do
      Exit(0);
    on E: ENextPasError do
      Exit(0);
  end;
end;

function DiskHasMoreEvents(const AHome, AWorkspaceKey, ASessionId: string; ALoaded: Integer): Boolean;
var
  MetaP, MetaText, Err: string;
  M: TSessionMeta;
  MetaOk: Boolean;
begin
  Result := False;
  if not IsValidSessionId(ASessionId) then
    Exit;
  MetaP := PathJoin2(SessionPersistPath(AHome, AWorkspaceKey, ASessionId), 'meta.json');
  { L3/T5 fail-open：meta 读错（删档竞态/坏盘）不抛，落回行数判定；
    与 CountEventLinesOnDisk 同口径。 }
  MetaOk := False;
  if Exists(MetaP) then
  try
    MetaText := ReadFileText(MetaP);
    MetaOk := TryMetaFromJSON(MetaText, M, Err);
  except
    on E: ECore do
      MetaOk := False;
    on E: ENextPasError do
      MetaOk := False;
  end;
  if MetaOk then
  begin
    Result := M.EventCount > ALoaded;
    Exit;
  end;
  Result := CountEventLinesOnDisk(AHome, AWorkspaceKey, ASessionId) > ALoaded;
end;

{ S-T1 事件真分页（afterSeq 追尾；行位 1-based；limit+1 探边；
  limit<=0 即全量；读错 fail-open 空页；调用方按行位续传） }
function SessionEventListPaged(const AHome, AWorkspaceKey, ASessionId: string;
  AAfterSeq: Int64; ALimit: Integer; out ANextSeq: Int64;
  out AMore: Boolean): TStringArray;
var
  Path: string;
  Scanner: IScanner;
  Line: string;
  N, Seq, Take: Integer;
begin
  Result := nil;
  ANextSeq := AAfterSeq;
  AMore := False;
  if not IsValidSessionId(ASessionId) then
    Exit;
  Path := PathJoin2(SessionPersistPath(AHome, AWorkspaceKey, ASessionId), 'events.jsonl');
  if not Exists(Path) then
    Exit;
  { Y-T1 流式下推：ScanFileLines 逐行扫描 + limit+1 探边早停；
    limit<=0 即全量（动态增长）；limit>0 最多读到 afterSeq+limit+1 行即停，
    不再 ReadFileLines 整文（借 opencode ReadStop 早停思想，不抄 API）。 }
  if AAfterSeq < 0 then
    AAfterSeq := 0;
  if ALimit <= 0 then
    Take := 0
  else
    Take := ALimit + 1;
  N := 0;
  Seq := 0;
  try
    Scanner := ScanFileLines(Path);
  except
    on E: ECore do
      Exit;
    on E: ENextPasError do
      Exit;
  end;
  try
    while Scanner.Scan do
    begin
      Line := Scanner.Text;
      if Trim(Line) = '' then
        Continue;
      Inc(Seq);
      if Seq <= AAfterSeq then
        Continue;
      if (Take > 0) and (N >= Take) then
        Break;
      SetLength(Result, N + 1);
      Result[N] := Line;
      Inc(N);
      { ReadStop 早停：已取 limit+1 即停，不再消费后续行 }
      if (Take > 0) and (N >= Take) then
        Break;
    end;
  except
    on E: ECore do
    begin
      Result := nil;
      ANextSeq := AAfterSeq;
      AMore := False;
      Exit;
    end;
    on E: ENextPasError do
    begin
      Result := nil;
      ANextSeq := AAfterSeq;
      AMore := False;
      Exit;
    end;
  end;
  if (ALimit > 0) and (N > ALimit) then
  begin
    AMore := True;
    SetLength(Result, ALimit);
    ANextSeq := AAfterSeq + ALimit;
  end
  else
    ANextSeq := AAfterSeq + N;
end;

end.
