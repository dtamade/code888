unit code888.session;
{**
 * session — 门面（facade）：聚合 core / migration / project 三子域。
 * 治理收口：原单文件三合一（2451行）已物理拆分：
 *   - code888.session.core       → TSession 消息轨/Budget/持久/Event重放（L2）
 *   - code888.session.migration  → Capture/Apply/Discard + Move 编排（L3 git）
 *   - code888.session.project    → TProjectRegistry/Resolve（L3 聚合）
 * 本单元仅薄转发，保持调用方零改动；新代码优先直用子域单元。
 * 性能/资源/异常语义由子域单元承载，本门面零拷贝 inline 透传（实现侧 inline，零调用开销）。
 * B113 决议：薄转发全部保留（cli/tui/runtime 经此门面消费，直连子域违背分层）。
 * P2 收敛：本门面纯透传（core/project/migration 单源）；新代码按归属直用子域，
 * 低层编排优先高层 MoveSession/MoveSessionWithChanges，不手组 Capture/Apply/Discard。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.git.intf,
  code888.session.core,
  code888.session.export,
  code888.session.index,
  code888.session.project,
  code888.session.checkpoint,
  code888.session.migration;

// —— 类型透传（core）——
type
  TSessionLife = code888.session.core.TSessionLife;
  TAckMode = code888.session.core.TAckMode;
  ESessionError = code888.session.core.ESessionError;
  EBudgetExhausted = code888.session.core.EBudgetExhausted;
  ESessionOpFailed = code888.session.core.ESessionOpFailed;
  ESessionNotFound = code888.session.core.ESessionNotFound;
  ESessionCorrupt = code888.session.core.ESessionCorrupt;
  TSessionBudget = code888.session.core.TSessionBudget;
  TSessionMeta = code888.session.core.TSessionMeta;
  TSessionMetaArray = code888.session.core.TSessionMetaArray;
  TSessionSnapshot = code888.session.core.TSessionSnapshot;
  { T-11 装载观测面（公开只读；不变量见 docs/session/CONTRACT.md R749） }
  TSessionLoadStats = code888.session.core.TSessionLoadStats;
  TSession = code888.session.core.TSession;
  TSessionHistoryReader = code888.session.core.TSessionHistoryReader;
  TSessionHistoryMessageList = code888.session.core.TSessionHistoryMessageList;

const
  kSessionHistoryMaxPageMessages = code888.session.core.kSessionHistoryMaxPageMessages;
  kSessionHistoryMaxPageBytes = code888.session.core.kSessionHistoryMaxPageBytes;

// —— 三字段投影（P2 presence窄化：server.presence唯一入口，经门面取id/title/updated）——
type
  TSessionBrief = record
    Id: string;
    Title: string;
    UpdatedAt: string;
  end;
  TSessionBriefArray = array of TSessionBrief;
  { W7 全局搜索命中：全量表下标数组（会话→树映射未立前仅展示计数） }
  TGlobalSearchSessionHits = array of Integer;
  { S-T1 真分页 cursor 记录（门面透传 index 单源；调用方不解析） }
  TSessionPageCursor = code888.session.index.TSessionPageCursor;
  { S-T6 索引健康快照（门面透传 index 单源；只读） }
  TSessionIndexHealth = code888.session.index.TSessionIndexHealth;

// —— 类型透传（project）——
type
  TProjectResolution = code888.session.project.TProjectResolution;
  TProjectDirPair = code888.session.project.TProjectDirPair;
  TProjectRegistry = code888.session.project.TProjectRegistry;

// —— 类型透传（migration）——
type
  TChangeSnapshot = code888.session.migration.TChangeSnapshot;
  TSessionMoveOutcome = code888.session.migration.TSessionMoveOutcome;

// —— 类型透传（checkpoint，Wave 3 刀 10）——
type
  ICheckpointHost = code888.session.checkpoint.ICheckpointHost;
  TCheckpointFile = code888.session.checkpoint.TCheckpointFile;
  TCheckpointFileArray = code888.session.checkpoint.TCheckpointFileArray;
  TCheckpoint = code888.session.checkpoint.TCheckpoint;
  TCheckpointArray = code888.session.checkpoint.TCheckpointArray;
  TCheckpointManager = code888.session.checkpoint.TCheckpointManager;

// —— 类型透传（export，Y-T1 分页导出；调用方经门面取用，不直连 export）——
type
  TShareMode = code888.session.export.TShareMode;
  TExportDestination = code888.session.export.TExportDestination;

// —— 枚举值透传（export）：Pascal 枚举标识符不随类型别名透传
const
  smManual: TShareMode = code888.session.export.smManual;
  smAuto: TShareMode = code888.session.export.smAuto;
  smDisabled: TShareMode = code888.session.export.smDisabled;
  edFile: TExportDestination = code888.session.export.edFile;
  edLink: TExportDestination = code888.session.export.edLink;

// —— 枚举值透传（migration）：Pascal 枚举标识符不随类型别名透传，
// TUI 经本门面取 smo*，不直连 migration（B113 薄转发；零拷贝常量单源）
const
  smoMoved: TSessionMoveOutcome = code888.session.migration.smoMoved;
  smoMovedSourceDirty: TSessionMoveOutcome = code888.session.migration.smoMovedSourceDirty;
  smoFailed: TSessionMoveOutcome = code888.session.migration.smoFailed;

// —— core 确认模式透传：调用方经 session facade 使用唯一耐久语义 ——
function SessionAwaitAckMode: TAckMode; inline;

// —— core 门面 ——
function Code888Home: string; inline;
function EncodeWorkspaceKey(const LogicalRoot: string): string; inline;
function SessionPersistPath(const AHome, AWorkspaceKey, ASessionId: string): string; inline;
function SessionLifeToStr(L: TSessionLife): string; inline;
function IsValidSessionId(const AId: string): Boolean; inline;
procedure RequireValidSessionId(const AId, ACtx: string); inline;
function LoadSession(const AHome, AWorkspaceKey, ASessionId: string): TSession; inline;
{ R912：只读体检装载（同一生产折叠路径，禁止任何磁盘写）。 }
function LoadSessionReadOnly(const AHome, AWorkspaceKey,
  ASessionId: string): TSession; inline;
{ S-T5 写路径增量：fork 经 ForkSessionEx 单 upsert 点（失败降级读侧重建，不抛） }
function ForkSession(const AHome, ASourceId, ABeforeMessageId: string): TSession;
{ F-series Wave 4a: 命名 fork 薄转发（ATitle='' 即默认 Title+' (fork)'；实现单源 core） }
function ForkSessionEx(const AHome, ASourceId, ABeforeMessageId, ATitle: string): TSession;
{ F-series Wave 1c/1d: 分支查询与预览薄转发（实现单源 index 快照；TUI 经本门面取用，不直连 core） }
function ListForkChildren(const AHome, AWorkspaceKey, AParentId: string): TSessionMetaArray;
type
  TForkPreview = code888.session.core.TForkPreview;
function ForkPreview(const AHome, ASourceId, ABeforeMessageId: string; out P: TForkPreview): Boolean; inline;
function LoadSessionById(const AHome, ASessionId: string): TSession; inline;
{ A05d：只读解析变体（`usage` 等纯读命令；不刷新 meta.updated_at）。 }
function LoadSessionByIdReadOnly(const AHome, ASessionId: string): TSession; inline;
{ R168：只读解析会话 root（不装载事件；未找到/坏 id → False）。 }
function TrySessionRootById(const AHome, ASessionId: string;
  out ARoot: string): Boolean; inline;
{ R908：工作区优先解析（本地目录在即认本地；否则回退全局）。 }
function LoadSessionByIdInWorkspace(const AHome, AWorkspaceKey,
  ASessionId: string): TSession; inline;
{ A05d：工作区优先解析的只读变体。 }
function LoadSessionByIdInWorkspaceReadOnly(const AHome, AWorkspaceKey,
  ASessionId: string): TSession; inline;
function ListSessions(const AHome, AWorkspaceKey: string; AIncludeHidden: Boolean = False): TSessionMetaArray; inline;
function ListSessionsRecent(const AHome, AWorkspaceKey: string; ALimit: Integer; AIncludeHidden: Boolean = False): TSessionMetaArray; inline;
procedure SortSessionsByUpdatedDesc(var Arr: TSessionMetaArray); inline;
function FindRecentSessionId(const AHome, AWorkspaceKey: string): string; inline;
function CreatePersistedSession(const AHome, ARoot, AId: string): TSession;
function SessionExists(const AHome, AWorkspaceKey, ASessionId: string): Boolean; inline;
function OpenOrCreateSession(const AHome, ARoot, ASessionId: string): TSession; inline;
function NewSessionId: string; inline;
{ P02：AUpdateIndex=False 供批量 GC 使用（执行后按 workspace 一次 SessionIndexDrop）。 }
function DeleteSession(const AHome, AWorkspaceKey, ASessionId: string;
  AUpdateIndex: Boolean = True): Boolean;
{ P02：活跃租约探测（见 session.core）。 }
function SessionIsActive(const AHome, AWorkspaceKey, ASessionId: string): Boolean; inline;
function EmptySessionBudget: TSessionBudget; inline;
function MetaToJSON(const M: TSessionMeta): string; inline;
function TryMetaFromJSON(const Json: string; out M: TSessionMeta; out Err: string): Boolean; inline;
function TryPeekSessionMeta(const AHome, AWorkspaceKey, ASessionId: string; out M: TSessionMeta; out Err: string): Boolean; inline;
function RenameSession(const AHome, AWorkspaceKey, ASessionId, ANewTitle: string): Boolean;
function CountEventLinesOnDisk(const AHome, AWorkspaceKey, ASessionId: string): Integer; inline;
function DiskHasMoreEvents(const AHome, AWorkspaceKey, ASessionId: string; ALoaded: Integer): Boolean; inline;
{ S-T1 真分页薄转发（实现单源 index/core；cursor 非法即从头；limit<=0 即全量） }
function SessionIndexListPaged(const AHome, AWorkspaceKey: string;
  ALimit: Integer; const ACursor: string; out ANextCursor: string;
  out AMore: Boolean; AIncludeHidden: Boolean = False): TSessionMetaArray;
function SessionEventListPaged(const AHome, AWorkspaceKey, ASessionId: string;
  AAfterSeq: Int64; ALimit: Integer; out ANextSeq: Int64;
  out AMore: Boolean): TStringArray;
{ Full post-marker transcript, read-only and reader-local cursors. }
function OpenSessionHistoryReader(const AHome, AWorkspaceKey, ASessionId: string;
  out AErr: string): TSessionHistoryReader;
{ S-T6 健康快照薄转发（实现单源 index；只读） }
function SessionIndexHealth(const AHome, AWorkspaceKey: string): TSessionIndexHealth;
{ Y-T1 导出分页薄转发（实现单源 export；limit<=0 即全量；旧全量入口保留） }
function ExportSessionToJson(const AHome, ASessId: string;
  ASanitize: Boolean; ADestination: TExportDestination;
  AMode: TShareMode; out AJson, AErr: string): Boolean;
function ExportSessionToJsonPaged(const AHome, ASessId: string;
  ASanitize: Boolean; AAfterSeq: Int64; ALimit: Integer;
  out ANextSeq: Int64; out AMore: Boolean; out ATotal: Integer;
  out AJson, AErr: string): Boolean;
{ 三字段窄投影（内部经 session.index 派生缓存，缺失/损坏自动重建；
  字符串赋值引用计数零字符拷贝，单次预分配线性投影） }
function TrySessionFindBrief(const AHome, AWorkspaceKey, AQuery: string;
  AIncludeHidden: Boolean; out Err: string): TSessionBriefArray;
{ 兼容保留一轮：经 TrySessionFindBrief 转发，失败抛 ESessionOpFailed（Err 转异常，
  可重试/告警；空数组且不抛=成功无命中）；新代码优先 TrySessionFindBrief
 （Err<>''=失败，Err=''且空=成功无命中） }
function SessionFindBrief(const AHome, AWorkspaceKey, AQuery: string;
  AIncludeHidden: Boolean = False): TSessionBriefArray;
{ W2 会话非空谓词薄转发（picker/左树同口径；实现单源 core） }
function SessionMetaHasMessages(const M: TSessionMeta): Boolean; inline;
{ W2 FTS 纯阈值薄转发（nodemodal 经门面取用，不直连 index；实现单源 index） }
function FtsCapHits(ATotal: Integer): Integer; inline;
function FtsShouldUseIndex(ASessionCount: Integer): Boolean; inline;
{ W7 全局搜索装配单源（nodemodal 经本门面取 hits；ListSessions 单快照 +
  SessionIndexFind 同谓词内存过滤，不另读 index.json 派生缓存） }
function GlobalSearchSessionHits(const AHome, AWorkspaceKey,
  AQuery: string): TGlobalSearchSessionHits;
{ F-series Wave 3b: 会话命中简表（三字段 id/title/updated；阈值未达/空参即 nil；
  隐藏排除与 SessionIndexList 默认一致；50 帽按匹配数；Err<>''=失败） }
function GlobalSearchSessionBriefs(const AHome, AWorkspaceKey, AQuery: string;
  out Err: string): TSessionBriefArray;

// —— project 门面 ——
function ResolveProjectKeys(const AMgr: IGitManager; const ARoot: string): TProjectResolution; inline;
function IsIndependentGitfileDir(const ARoot: string): Boolean; inline;
function WorktreeIdentityRoot(const AGitFile: string): string; inline;
function GitfileTargetExists(const AGitFile: string): Boolean; inline;
function ParseGitfileTarget(const AGitFile: string; out ATarget: string;
  out AExists: Boolean): Boolean; inline;

// —— checkpoint 门面（Wave 3 刀 10；薄转发，B113）——
function EmptyCheckpoint: TCheckpoint; inline;
function IsValidCheckpointId(const AId: string): Boolean; inline;
{ T-32：崩溃续跑前丢弃 intent 水位之后的残留消息（checkpoint 写侧单源） }
function DropResumePartial(ASession: TSession; AKeepMessages: Integer;
  const ATurn: string): Integer; inline;

// —— migration 门面 ——
function CaptureChangeSnapshot(const AMgr: IGitManager; const ADir: string): TChangeSnapshot; inline;
procedure ApplyChangeSnapshot(const AMgr: IGitManager; const ADir: string; const ASnap: TChangeSnapshot); inline;
procedure DiscardChangeSnapshot(const AMgr: IGitManager; const ADir: string; const ASnap: TChangeSnapshot); inline;
function MoveSession(const AHome: string; const ARegistry: TProjectRegistry;
  const ASrcWorkspaceKey, ASessionId, ADstRoot: string; AWithChanges: Boolean = False): Boolean; inline;
function MoveSessionWithChanges(const AHome: string;
  const ARegistry: TProjectRegistry; const AGit: IGitManager;
  const ASrcWorkspaceKey, ASessionId, ADstRoot, ASrcDir: string): TSessionMoveOutcome; inline;

implementation

uses
  nextpas.core.exception,
  nextpas.core.text.conv;

function Code888Home: string; inline;
begin
  Result := code888.session.core.Code888Home;
end;

function EncodeWorkspaceKey(const LogicalRoot: string): string; inline;
begin
  Result := code888.session.core.EncodeWorkspaceKey(LogicalRoot);
end;

function SessionPersistPath(const AHome, AWorkspaceKey, ASessionId: string): string; inline;
begin
  Result := code888.session.core.SessionPersistPath(AHome, AWorkspaceKey, ASessionId);
end;

function SessionLifeToStr(L: TSessionLife): string; inline;
begin
  Result := code888.session.core.SessionLifeToStr(L);
end;

function SessionAwaitAckMode: TAckMode; inline;
begin
  Result := code888.session.core.amAwaitAck;
end;

function IsValidSessionId(const AId: string): Boolean; inline;
begin
  Result := code888.session.core.IsValidSessionId(AId);
end;

procedure RequireValidSessionId(const AId, ACtx: string); inline;
begin
  code888.session.core.RequireValidSessionId(AId, ACtx);
end;

function LoadSession(const AHome, AWorkspaceKey, ASessionId: string): TSession; inline;
begin
  Result := code888.session.core.LoadSession(AHome, AWorkspaceKey, ASessionId);
end;

function LoadSessionReadOnly(const AHome, AWorkspaceKey,
  ASessionId: string): TSession; inline;
begin
  Result := code888.session.core.LoadSessionReadOnly(AHome, AWorkspaceKey,
    ASessionId);
end;

function ForkSession(const AHome, ASourceId, ABeforeMessageId: string): TSession;
begin
  { S-T5 单 upsert 点：经 ForkSessionEx 收口，upsert 仅一处 }
  Result := ForkSessionEx(AHome, ASourceId, ABeforeMessageId, '');
end;

function ForkSessionEx(const AHome, ASourceId, ABeforeMessageId, ATitle: string): TSession;
var
  WKey: string;
begin
  Result := code888.session.core.ForkSessionEx(AHome, ASourceId, ABeforeMessageId, ATitle);
  { S-T5 写路径增量：fork 成功后单 peek 单 upsert（失败降级读侧重建，不抛；
    批量归档路径不接（逐个 upsert 即 O(n²) 写放大），读侧重建覆盖） }
  try
    WKey := Result.WorkspaceKey;
    if WKey <> '' then
      if not code888.session.index.SessionIndexUpdate(AHome, WKey, Result.Id) then
        ; { upsert 失败降级：读侧 SessionIndexList 缺失/损坏自动重建，语义不变 }
  except
    on E: Exception do
      ;
  end;
end;

function ListForkChildren(const AHome, AWorkspaceKey, AParentId: string): TSessionMetaArray;
var
  All: TSessionMetaArray;
  I, N: Integer;
begin
  Result := nil;
  if AParentId = '' then
    Exit;
  { S-T5 读侧换源：复用索引快照（不再 ListSessions 全扫；缺失/损坏读侧自动重建） }
  try
    All := code888.session.index.SessionIndexList(AHome, AWorkspaceKey, True);
  except
    on E: Exception do
      { 失败回退真源全扫（重建语义不变，不抛新错，由上层定语义） }
      All := code888.session.core.ListSessions(AHome, AWorkspaceKey, True);
  end;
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

function ForkPreview(const AHome, ASourceId, ABeforeMessageId: string; out P: TForkPreview): Boolean; inline;
begin
  Result := code888.session.core.ForkPreview(AHome, ASourceId, ABeforeMessageId, P);
end;

function LoadSessionById(const AHome, ASessionId: string): TSession; inline;
begin
  Result := code888.session.core.LoadSessionById(AHome, ASessionId);
end;

function LoadSessionByIdReadOnly(const AHome, ASessionId: string): TSession; inline;
begin
  Result := code888.session.core.LoadSessionByIdReadOnly(AHome, ASessionId);
end;

function TrySessionRootById(const AHome, ASessionId: string;
  out ARoot: string): Boolean; inline;
begin
  Result := code888.session.core.TrySessionRootById(AHome, ASessionId, ARoot);
end;

function LoadSessionByIdInWorkspace(const AHome, AWorkspaceKey,
  ASessionId: string): TSession; inline;
begin
  Result := code888.session.core.LoadSessionByIdInWorkspace(AHome,
    AWorkspaceKey, ASessionId);
end;

function LoadSessionByIdInWorkspaceReadOnly(const AHome, AWorkspaceKey,
  ASessionId: string): TSession; inline;
begin
  Result := code888.session.core.LoadSessionByIdInWorkspaceReadOnly(AHome,
    AWorkspaceKey, ASessionId);
end;

function ListSessions(const AHome, AWorkspaceKey: string; AIncludeHidden: Boolean): TSessionMetaArray; inline;
begin
  Result := code888.session.core.ListSessions(AHome, AWorkspaceKey, AIncludeHidden);
end;

function ListSessionsRecent(const AHome, AWorkspaceKey: string; ALimit: Integer; AIncludeHidden: Boolean): TSessionMetaArray; inline;
begin
  Result := code888.session.core.ListSessionsRecent(AHome, AWorkspaceKey, ALimit, AIncludeHidden);
end;

procedure SortSessionsByUpdatedDesc(var Arr: TSessionMetaArray); inline;
begin
  code888.session.core.SortSessionsByUpdatedDesc(Arr);
end;

function FindRecentSessionId(const AHome, AWorkspaceKey: string): string; inline;
begin
  Result := code888.session.core.FindRecentSessionId(AHome, AWorkspaceKey);
end;

function CreatePersistedSession(const AHome, ARoot, AId: string): TSession;
var
  WKey: string;
begin
  Result := code888.session.core.CreatePersistedSession(AHome, ARoot, AId);
  { S-T5 写路径增量：新建成功后单 peek 单 upsert（失败降级读侧重建，不抛） }
  try
    WKey := Result.WorkspaceKey;
    if WKey <> '' then
      if not code888.session.index.SessionIndexUpdate(AHome, WKey, Result.Id) then
        ; { upsert 失败降级：读侧自动重建，语义不变 }
  except
    on E: Exception do
      ;
  end;
end;

function SessionExists(const AHome, AWorkspaceKey, ASessionId: string): Boolean; inline;
begin
  Result := code888.session.core.SessionExists(AHome, AWorkspaceKey, ASessionId);
end;

function OpenOrCreateSession(const AHome, ARoot, ASessionId: string): TSession; inline;
begin
  Result := code888.session.core.OpenOrCreateSession(AHome, ARoot, ASessionId);
end;

function NewSessionId: string; inline;
begin
  Result := code888.session.core.NewSessionId;
end;

function DeleteSession(const AHome, AWorkspaceKey, ASessionId: string;
  AUpdateIndex: Boolean): Boolean;
begin
  Result := code888.session.core.DeleteSession(AHome, AWorkspaceKey, ASessionId);
  if Result and AUpdateIndex then
    if not code888.session.index.SessionIndexRemove(AHome, AWorkspaceKey,
      ASessionId) then
      ; { 索引清理失败降级读侧重建；删除真源已成功，语义不回滚。 }
end;

function SessionIsActive(const AHome, AWorkspaceKey, ASessionId: string): Boolean; inline;
begin
  Result := code888.session.core.SessionIsActive(AHome, AWorkspaceKey, ASessionId);
end;

function EmptySessionBudget: TSessionBudget; inline;
begin
  Result := code888.session.core.EmptySessionBudget;
end;

function MetaToJSON(const M: TSessionMeta): string; inline;
begin
  Result := code888.session.core.MetaToJSON(M);
end;

function TryMetaFromJSON(const Json: string; out M: TSessionMeta; out Err: string): Boolean; inline;
begin
  Result := code888.session.core.TryMetaFromJSON(Json, M, Err);
end;

function TryPeekSessionMeta(const AHome, AWorkspaceKey, ASessionId: string; out M: TSessionMeta; out Err: string): Boolean; inline;
begin
  Result := code888.session.core.TryPeekSessionMeta(AHome, AWorkspaceKey, ASessionId, M, Err);
end;

function RenameSession(const AHome, AWorkspaceKey, ASessionId, ANewTitle: string): Boolean;
begin
  Result := code888.session.core.RenameSession(AHome, AWorkspaceKey, ASessionId, ANewTitle);
  { S-T5 写路径增量：rename 成功后单 peek 单 upsert（失败降级读侧重建，不抛） }
  if Result then
  try
    if not code888.session.index.SessionIndexUpdate(AHome, AWorkspaceKey, ASessionId) then
      ; { upsert 失败降级：读侧自动重建，语义不变 }
  except
    on E: Exception do
      ;
  end;
end;

function CountEventLinesOnDisk(const AHome, AWorkspaceKey, ASessionId: string): Integer; inline;
begin
  Result := code888.session.core.CountEventLinesOnDisk(AHome, AWorkspaceKey, ASessionId);
end;

function DiskHasMoreEvents(const AHome, AWorkspaceKey, ASessionId: string; ALoaded: Integer): Boolean; inline;
begin
  Result := code888.session.core.DiskHasMoreEvents(AHome, AWorkspaceKey, ASessionId, ALoaded);
end;

function SessionIndexListPaged(const AHome, AWorkspaceKey: string;
  ALimit: Integer; const ACursor: string; out ANextCursor: string;
  out AMore: Boolean; AIncludeHidden: Boolean): TSessionMetaArray;
begin
  Result := code888.session.index.SessionIndexListPaged(AHome, AWorkspaceKey,
    ALimit, ACursor, ANextCursor, AMore, AIncludeHidden);
end;

function SessionEventListPaged(const AHome, AWorkspaceKey, ASessionId: string;
  AAfterSeq: Int64; ALimit: Integer; out ANextSeq: Int64;
  out AMore: Boolean): TStringArray;
begin
  Result := code888.session.core.SessionEventListPaged(AHome, AWorkspaceKey,
    ASessionId, AAfterSeq, ALimit, ANextSeq, AMore);
end;

function OpenSessionHistoryReader(const AHome, AWorkspaceKey, ASessionId: string;
  out AErr: string): TSessionHistoryReader;
begin
  Result := code888.session.core.OpenSessionHistoryReader(AHome, AWorkspaceKey,
    ASessionId, AErr);
end;

function SessionIndexHealth(const AHome, AWorkspaceKey: string): TSessionIndexHealth;
begin
  Result := code888.session.index.SessionIndexHealth(AHome, AWorkspaceKey);
end;

function ExportSessionToJson(const AHome, ASessId: string;
  ASanitize: Boolean; ADestination: TExportDestination;
  AMode: TShareMode; out AJson, AErr: string): Boolean;
begin
  Result := code888.session.export.ExportSessionToJson(AHome, ASessId,
    ASanitize, TExportDestination(ADestination), TShareMode(AMode), AJson, AErr);
end;

function ExportSessionToJsonPaged(const AHome, ASessId: string;
  ASanitize: Boolean; AAfterSeq: Int64; ALimit: Integer;
  out ANextSeq: Int64; out AMore: Boolean; out ATotal: Integer;
  out AJson, AErr: string): Boolean;
begin
  Result := code888.session.export.ExportSessionToJsonPaged(AHome, ASessId,
    ASanitize, AAfterSeq, ALimit, ANextSeq, AMore, ATotal, AJson, AErr);
end;

function ResolveProjectKeys(const AMgr: IGitManager; const ARoot: string): TProjectResolution; inline;
begin
  Result := code888.session.project.ResolveProjectKeys(AMgr, ARoot);
end;

function IsIndependentGitfileDir(const ARoot: string): Boolean; inline;
begin
  Result := code888.session.project.IsIndependentGitfileDir(ARoot);
end;

function WorktreeIdentityRoot(const AGitFile: string): string; inline;
begin
  Result := code888.session.project.WorktreeIdentityRoot(AGitFile);
end;

function GitfileTargetExists(const AGitFile: string): Boolean; inline;
begin
  Result := code888.session.project.GitfileTargetExists(AGitFile);
end;

function ParseGitfileTarget(const AGitFile: string; out ATarget: string;
  out AExists: Boolean): Boolean; inline;
begin
  Result := code888.session.project.ParseGitfileTarget(AGitFile, ATarget, AExists);
end;

function CaptureChangeSnapshot(const AMgr: IGitManager; const ADir: string): TChangeSnapshot; inline;
begin
  Result := code888.session.migration.CaptureChangeSnapshot(AMgr, ADir);
end;

procedure ApplyChangeSnapshot(const AMgr: IGitManager; const ADir: string; const ASnap: TChangeSnapshot); inline;
begin
  code888.session.migration.ApplyChangeSnapshot(AMgr, ADir, ASnap);
end;

procedure DiscardChangeSnapshot(const AMgr: IGitManager; const ADir: string; const ASnap: TChangeSnapshot); inline;
begin
  code888.session.migration.DiscardChangeSnapshot(AMgr, ADir, ASnap);
end;

function MoveSession(const AHome: string; const ARegistry: TProjectRegistry;
  const ASrcWorkspaceKey, ASessionId, ADstRoot: string; AWithChanges: Boolean): Boolean; inline;
begin
  Result := code888.session.migration.MoveSession(AHome, ARegistry, ASrcWorkspaceKey, ASessionId, ADstRoot, AWithChanges);
end;

function MoveSessionWithChanges(const AHome: string;
  const ARegistry: TProjectRegistry; const AGit: IGitManager;
  const ASrcWorkspaceKey, ASessionId, ADstRoot, ASrcDir: string): TSessionMoveOutcome; inline;
begin
  Result := code888.session.migration.MoveSessionWithChanges(AHome, ARegistry, AGit, ASrcWorkspaceKey, ASessionId, ADstRoot, ASrcDir);
end;

function EmptyCheckpoint: TCheckpoint; inline;
begin
  Result := code888.session.checkpoint.EmptyCheckpoint;
end;

function IsValidCheckpointId(const AId: string): Boolean; inline;
begin
  Result := code888.session.checkpoint.IsValidCheckpointId(AId);
end;

function DropResumePartial(ASession: TSession; AKeepMessages: Integer;
  const ATurn: string): Integer; inline;
begin
  Result := code888.session.checkpoint.DropResumePartial(ASession,
    AKeepMessages, ATurn);
end;

function TrySessionFindBrief(const AHome, AWorkspaceKey, AQuery: string;
  AIncludeHidden: Boolean; out Err: string): TSessionBriefArray;
var
  Found: TSessionMetaArray;
  LAll, LFound: TSessionMetaArray;
  LNeedle, LNext: string;
  I, N, LCap: Integer;
  LMore: Boolean;
begin
  Result := nil;
  Err := '';
  if (AHome = '') or (AWorkspaceKey = '') then
  begin
    Err := 'SessionFindBrief: empty home/workspace';
    Exit;
  end;
  { Y-T2 + Y-T1：空 query 即全量分页首面（SessionIndexListPaged 首面，50 帽内；
    与 SessionIndexFind 空即全量同源，分页形状见 Y-T1）。 }
  if Trim(AQuery) = '' then
  begin
    try
      Found := SessionIndexListPaged(AHome, AWorkspaceKey,
        code888.session.index.kFtsRecallMax, '', LNext, LMore, AIncludeHidden);
    except
      on E: Exception do
      begin
        Err := E.Message;
        if Err = '' then
          Err := 'SessionFindBrief failed';
        Exit;
      end;
    end;
    SetLength(Result, Length(Found));
    for I := 0 to High(Found) do
    begin
      Result[I].Id := Found[I].Id;
      Result[I].Title := Found[I].Title;
      Result[I].UpdatedAt := Found[I].UpdatedAt;
    end;
    if Length(Result) > code888.session.index.FtsCapHits(Length(Result)) then
      SetLength(Result, code888.session.index.FtsCapHits(Length(Result)));
    Exit;
  end;
  { Y-T2 对称选路：单 ListSessions 快照取总数，未达阈即走真源单快照
    （与 CollectSearchMatches 同形：同谓词 SessionMetaMatchesQuery + 同帽
    FtsCapHits，谓词复用不另写；小库 presence 快查直达保持）；达阈走索引缓存路。 }
  try
    LAll := code888.session.core.ListSessions(AHome, AWorkspaceKey, True);
  except
    on E: Exception do
    begin
      Err := E.Message;
      if Err = '' then
        Err := 'SessionFindBrief failed';
      Exit;
    end;
  end;
  if not code888.session.index.FtsShouldUseIndex(Length(LAll)) then
  begin
    { T-15：两通道同实现——候选先帽（≤200）+ 打分排序，与索引通道一致；
      小库会话数 < 阈值 100，候选帽不改变召回。 }
    LNeedle := LowerCase(Trim(AQuery));
    N := 0;
    SetLength(LFound, code888.session.index.kFtsRankPresortCap);
    for I := 0 to High(LAll) do
    begin
      if (AIncludeHidden or (not LAll[I].Hidden)) and
        code888.session.core.SessionMetaMatchesQuery(LAll[I], LNeedle) then
      begin
        LFound[N] := LAll[I];
        Inc(N);
        if N >= code888.session.index.kFtsRankPresortCap then
          Break;
      end;
    end;
    SetLength(LFound, N);
    LFound := code888.session.index.RankSessionMetas(LFound, AQuery);
    LCap := code888.session.index.FtsCapHits(System.Length(LFound));
    SetLength(Result, LCap);
    for I := 0 to LCap - 1 do
    begin
      Result[I].Id := LFound[I].Id;
      Result[I].Title := LFound[I].Title;
      Result[I].UpdatedAt := LFound[I].UpdatedAt;
    end;
    Exit;
  end;
  try
    { T-15 接活：生产查找调用点 = 打分排序实现（候选帽 200 + 50 输出帽在
      FindRanked 内单源；与旧「全扫后截 200 再排」召回集逐条等价）。 }
    Found := code888.session.index.SessionIndexFindRanked(AHome, AWorkspaceKey,
      AQuery, AIncludeHidden, 0);
  except
    on E: Exception do
    begin
      Err := E.Message;
      if Err = '' then
        Err := 'SessionFindBrief failed';
      Exit;
    end;
  end;
  SetLength(Result, Length(Found));
  for I := 0 to High(Found) do
  begin
    Result[I].Id := Found[I].Id;
    Result[I].Title := Found[I].Title;
    Result[I].UpdatedAt := Found[I].UpdatedAt;
  end;
  { Y-T2 对称收敛：补 50 帽（与 CollectSearchMatches 同帽；空 query 全量亦帽内；
    阈值选路见本函数头部分流，帽收敛见此尾；UUID/hex 特路保持于 FindRanked，见 Deviations）。 }
  if Length(Result) > code888.session.index.FtsCapHits(Length(Result)) then
    SetLength(Result, code888.session.index.FtsCapHits(Length(Result)));
end;

function SessionFindBrief(const AHome, AWorkspaceKey, AQuery: string;
  AIncludeHidden: Boolean): TSessionBriefArray;
var
  Err: string;
begin
  Result := TrySessionFindBrief(AHome, AWorkspaceKey, AQuery, AIncludeHidden, Err);
  if Err <> '' then
    raise ESessionOpFailed.CreateEx(Err, 'check home/workspace and retry');
end;

function FtsCapHits(ATotal: Integer): Integer; inline;
begin
  Result := code888.session.index.FtsCapHits(ATotal);
end;

function FtsShouldUseIndex(ASessionCount: Integer): Boolean; inline;
begin
  Result := code888.session.index.FtsShouldUseIndex(ASessionCount);
end;

function SessionMetaHasMessages(const M: TSessionMeta): Boolean; inline;
begin
  Result := code888.session.core.SessionMetaHasMessages(M);
end;

{ F-series Wave 1b/3b: 搜索匹配收集单源（真源单快照计数，未达阈走真源单快照直扫；
  达阈首选索引快照 + 内存过滤；索引零命中复查真源（陈旧兜底）；
  隐藏排除与 SessionIndexList 默认一致；帽按匹配数；
  失败以 Err 返回，不抛错，由调用方定语义；谓词与 SessionIndexFind 同源
  （core.SessionMetaMatchesQuery），互链见 CONTRACT §6.6.2 FH-C；
  S-T5：达阈用 SessionIndexList 快照（读侧缺失/损坏自动重建），未达阈保持真源直扫；
  Y-T2 对称收敛：阈值只选路（索引 vs 直扫）不抑制结果，与 TrySessionFindBrief
  同形同谓词同帽；TUI 回退保留给 Err/零命中） }
procedure CollectSearchMatches(const AHome, AWorkspaceKey, AQuery: string;
  out AMetas: TSessionMetaArray; out AIdx: TGlobalSearchSessionHits;
  out Err: string);
var
  LAll, LMatch: TSessionMetaArray;
  LNeedle: string;
  LI, N, LCap, LPresort: Integer;
  LOrdinals, LOrder: code888.session.index.TSessionIndexOrdinals;
begin
  AMetas := nil;
  AIdx := nil;
  Err := '';
  if (Trim(AHome) = '') or (Trim(AWorkspaceKey) = '') or
    (Trim(AQuery) = '') then
    Exit;
  { Y-T2 对称收敛（skeptic 对账）：阈值只选路（索引 vs 直扫）不再抑制结果——
    未达阈走真源单快照直扫（与 TrySessionFindBrief 同形同谓词同帽，不碰 index.json）；
    达阈首选索引快照（缺失/损坏读侧自动重建）；TUI 回退保留给 Err/零命中。
    T-15 接活：两通道同实现——候选帽 200 + 打分排序 + 50 输出帽；索引通道经
    SessionIndexSearch 单遍（行级预筛 + 早停）并保留行序号，AIdx 仍是全量表下标。 }
  try
    LAll := code888.session.core.ListSessions(AHome, AWorkspaceKey, True);
  except
    on E: Exception do
    begin
      Err := E.Message;
      if Err = '' then
        Err := 'search list failed';
      Exit;
    end;
  end;
  LNeedle := LowerCase(Trim(AQuery));
  LPresort := code888.session.index.kFtsRankPresortCap;
  LMatch := nil;
  LOrdinals := nil;
  if code888.session.index.FtsShouldUseIndex(System.Length(LAll)) then
  begin
    try
      LMatch := code888.session.index.SessionIndexSearch(AHome, AWorkspaceKey,
        AQuery, False, LPresort, LOrdinals);
    except
      on E: Exception do
      begin
        LMatch := nil;
        LOrdinals := nil;
      end;
    end;
    { T-15 序号对账：AIdx 契约 = 全量真源表下标；边车旧于真源时行序号会漂移，
      任一命中处 Id 不符即视为快照分叉，整批弃用走真源兜底（零错跳）。 }
    if System.Length(LMatch) > 0 then
      for LI := 0 to System.Length(LMatch) - 1 do
        if (LOrdinals[LI] < 0) or (LOrdinals[LI] > High(LAll)) or
          (LAll[LOrdinals[LI]].Id <> LMatch[LI].Id) then
        begin
          LMatch := nil;
          LOrdinals := nil;
          Break;
        end;
  end;
  if System.Length(LMatch) = 0 then
  begin
    { 阈值下（真源单快照）或索引零命中（S-T5 陈旧兜底）：同一真源快照收集 }
    N := 0;
    SetLength(LMatch, LPresort);
    SetLength(LOrdinals, LPresort);
    for LI := 0 to System.Length(LAll) - 1 do
    begin
      if (not LAll[LI].Hidden) and
        code888.session.core.SessionMetaMatchesQuery(LAll[LI], LNeedle) then
      begin
        LMatch[N] := LAll[LI];
        LOrdinals[N] := LI;
        Inc(N);
        if N >= LPresort then
          Break;
      end;
    end;
    SetLength(LMatch, N);
    SetLength(LOrdinals, N);
    if N = 0 then
      Exit;
  end;
  LOrder := code888.session.index.RankSessionOrder(LMatch, AQuery);
  LCap := System.Length(LOrder);
  if LCap <= 0 then
    Exit;
  SetLength(AMetas, LCap);
  SetLength(AIdx, LCap);
  for LI := 0 to LCap - 1 do
  begin
    AMetas[LI] := LMatch[LOrder[LI]];
    AIdx[LI] := LOrdinals[LOrder[LI]];
  end;
end;

function GlobalSearchSessionHits(const AHome, AWorkspaceKey,
  AQuery: string): TGlobalSearchSessionHits;
var
  LMetas: TSessionMetaArray;
  LIdx: TGlobalSearchSessionHits;
  LErr: string;
begin
  Result := nil;
  CollectSearchMatches(AHome, AWorkspaceKey, AQuery, LMetas, LIdx, LErr);
  if LErr <> '' then
    raise ESessionOpFailed.CreateEx('SessionOpFailed: search list failed: ' + LErr,
      'check home/workspace and retry');
  Result := LIdx;
end;

{ F-series Wave 3b: 会话命中简表（与 Hits 同快照同谓词同帽同隐藏口径；
  只增投影，不另读快照）。 }
function GlobalSearchSessionBriefs(const AHome, AWorkspaceKey, AQuery: string;
  out Err: string): TSessionBriefArray;
var
  LMetas: TSessionMetaArray;
  LIdx: TGlobalSearchSessionHits;
  I: Integer;
begin
  Result := nil;
  CollectSearchMatches(AHome, AWorkspaceKey, AQuery, LMetas, LIdx, Err);
  if Err <> '' then
    Exit;
  SetLength(Result, Length(LMetas));
  for I := 0 to High(LMetas) do
  begin
    Result[I].Id := LMetas[I].Id;
    Result[I].Title := LMetas[I].Title;
    Result[I].UpdatedAt := LMetas[I].UpdatedAt;
  end;
end;

end.
