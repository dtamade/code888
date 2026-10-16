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
  nextpas.core.encoding,
  nextpas.core.exception,
  nextpas.core.fs,
  nextpas.core.json,
  nextpas.core.json.builder,
  nextpas.core.json.value,
  nextpas.core.platform.env,
  nextpas.core.sync,
  nextpas.core.text.builder,
  nextpas.core.text.conv,
  nextpas.core.text.utf8,
  nextpas.core.text.view,
  nextpas.core.time,
  code888.protocol,
  code888.session.pure,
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

type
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
    RetryNote: string;
    RetryRemainMs: Int64;
  end;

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
    { Budget }
    FBudget: TSessionBudget;
    { 生命周期 }
    FLife: TSessionLife;
    { 工作树绑定/执行上下文/归属 }
    FBoundWorktreeId: string;
    FSandboxProfile: string;
    FSandboxMode: string;
    FProviderName: string;
    FParentSessionId: string;
    FProjectId: string;
    { 持久 }
    FPersistDir: string;
    FPersist: Boolean;
    FEventFile: IFile;
    FSyncPending: Integer;
    { P0 锁外落盘：WAL 行装配队列（锁内入队，锁外批量刷盘，steal 零拷贝） }
    FPendingLines: TStringArray;
    FMetaDirty: Boolean;
    { P0 全量计数：WAL 事件总数（内存窗口截断后仍诚实；meta.EventCount 与
      NextId 序号源，不随窗口缩水，保证 id 唯一与 List/DiskHasMore 诚实） }
    FEventTotal: Int64;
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
    procedure WriteMetaOutside(const AMeta: TSessionMeta; const AMetaPath: string);
    procedure RequireWritable(const Op: string);
    function NowTs: string;
    { Wave 3 刀 10：keep-后缀折叠（compact/rollback 共用；Load 重放用） }
    procedure FoldKeepLast(AKeep: Integer);
    { Wave 3 刀 10：keep-前缀折叠（回滚丢尾；marker 按 drop_messages 折） }
    procedure FoldKeepFirst(AKeep: Integer);
    { 工作树绑定 }
    procedure EmitWorkspaceChanged(const AOp, AWorktreeId: string);
  public
    constructor Create(const AId: string; const ARoot: string = '');
    destructor Destroy; override;

    property Id: string read FId;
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
    property BoundWorktreeId: string read FBoundWorktreeId;
    property ParentSessionId: string read FParentSessionId write FParentSessionId;
    property SandboxProfile: string read FSandboxProfile;
    property SandboxMode: string read FSandboxMode;
    property ProviderName: string read FProviderName;
    property Budget: TSessionBudget read FBudget;

    procedure EnablePersist(const AHome, AWorkspaceKey: string);
    procedure DisablePersist;
    procedure FlushPersist;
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

    { 生命周期/重放/持久 }
    procedure Compact(AKeepLast: Integer);
    { Wave 3 刀 10：回滚截断——丢尾部 ACount 条消息（turn 边界由调用方
      定），追加 EK_CHECKPOINT_ROLLED_BACK marker（Load 经 kept fold，
      不改写 jsonl）；ACount<=0 无操作；返回截断后保留数 }
    function DropRolledBack(ACount: Integer; const ACheckpointId,
      ALabel: string; AFSRestored, AGitRestored: Boolean): Integer;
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
function SessionLifeToStr(L: TSessionLife): string; inline;

function IsValidSessionId(const AId: string): Boolean; inline;
procedure RequireValidSessionId(const AId, ACtx: string);

function LoadSession(const AHome, AWorkspaceKey, ASessionId: string): TSession;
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

implementation

const
  EventSyncBatch = CODE888_EVENT_SYNC_BATCH;
  { P0 内存上限 2000 事件：内存窗口按快照截断（WAL 全量，导出经 WAL 回放无损） }
  SessionMemCap = 2000;
  { 消息轨同窗上限 2000：防长会话线性泄漏；与事件窗同量级 }
  SessionMsgCap = 2000;
  { 截断滞后 256：摊销搬运，锁内平均 <10 次引用移动 }
  SessionTrimSlack = 256;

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
function IsBlankEventLine(const S: string): Boolean; inline;
begin
  Result := TStringView.FromStr(S).Trim.IsEmpty;
end;

{ 花括号配平检查（字符串/转义感知；纯谓词，无 IO） }
function BalancedBracesLine(const S: string): Boolean;
var
  I: Integer;
  Depth: Integer;
  InStr, Esc: Boolean;
  C: Char;
begin
  Depth := 0;
  InStr := False;
  Esc := False;
  for I := 1 to Length(S) do
  begin
    C := S[I];
    if InStr then
    begin
      if Esc then
        Esc := False
      else if C = '\' then
        Esc := True
      else if C = '"' then
        InStr := False;
      Continue;
    end;
    if C = '"' then
      InStr := True
    else if C = '{' then
      Inc(Depth)
    else if C = '}' then
    begin
      Dec(Depth);
      if Depth < 0 then
        Exit(False);
    end;
  end;
  Result := (Depth = 0) and not InStr;
end;

function IsTornTailLine(const S: string): Boolean;
begin
  Result := (Length(S) > 0) and (S[1] = '{') and not IsBlankEventLine(S) and
    not BalancedBracesLine(S);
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
  FSyncPending := 0;
  FLoadedLines := 0;
  FLoadedSize := 0;
  FPendingLines := nil;
  FMetaDirty := False;
  FEventTotal := 0;
  FMu := RecursiveMutex;
  FFlushMu := Mutex;
  SetLength(FMessages, 0);
  SetLength(FEvents, 0);
end;

destructor TSession.Destroy;
begin
  try
    FlushPersist;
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
  MkdirAll(FPersistDir);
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
  Result.ParentSessionId := FParentSessionId;
  Result.ProjectId := FProjectId;
  { SESSION-TREE 摘要行只读面：写侧唯一派生点（锁内，消息轨在手）；
    读侧 ListRecent/左树零 IO 取用 }
  SessionSummaryFromMessages(FMessages, Result.LastUserText, Result.Rounds);
end;

procedure TSession.WriteMetaOutside(const AMeta: TSessionMeta; const AMetaPath: string);
begin
  try
    { K1 原子化：WriteAtomic 经临时文件 + rename，崩溃不断半写 }
    WriteAtomic(AMetaPath, StringToBytes(MetaToJSON(AMeta)), PermDefault);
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
      MkdirAll(ADir);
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
        if FEventFile = nil then
          FEventFile := Open(AEventsPath, [fmWrite, fmAppend, fmCreate]);
        APreSize := FEventFile.Size;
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
        if (FSyncPending >= EventSyncBatch) or AForceSync then
        begin
          FEventFile.Sync;
          FSyncPending := 0;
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

procedure TSession.FlushPersist;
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
  FlushPendingOutside(True);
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
          T := Copy(T, 1, 72);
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
  finally
    FMu.Release;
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
  FBudget := EmptySessionBudget;
  FBudget.TokensLimit := ATokensLimit;
  FBudget.ToolsLimit := AToolsLimit;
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

procedure TSession.FoldKeepLast(AKeep: Integer);
var
  N, Start, J, K: Integer;
  KeptMsgs: array of TMessage;
begin
  N := Length(FMessages);
  if AKeep < 0 then
    AKeep := 0;
  if AKeep >= N then
    Exit;
  if AKeep = 0 then
  begin
    SetLength(FMessages, 0);
    Exit;
  end;
  Start := N - AKeep;
  SetLength(KeptMsgs, AKeep);
  K := 0;
  for J := Start to N - 1 do
  begin
    KeptMsgs[K] := CloneMessage(FMessages[J]);
    Inc(K);
  end;
  SetLength(FMessages, 0);
  FMessages := KeptMsgs;
end;

procedure TSession.FoldKeepFirst(AKeep: Integer);
var
  N: Integer;
  KeptMsgs: array of TMessage;
  I: Integer;
begin
  N := Length(FMessages);
  if AKeep < 0 then
    AKeep := 0;
  if AKeep >= N then
    Exit;
  SetLength(KeptMsgs, AKeep);
  for I := 0 to AKeep - 1 do
    KeptMsgs[I] := CloneMessage(FMessages[I]);
  SetLength(FMessages, 0);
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

procedure TSession.ApplyLifeFromEvents;
var
  I: Integer;
  Ev: TEvent;
  Pay: string;
begin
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
      if FLife <> slTerminated then
        FLife := slSuspended;
    end;
  end;
end;

function TSession.LoadEventsFromDisk: Integer;
var
  Lines: TStringArray;
  I, N, LineNo, Cap, StartIdx, EntryN: Integer;
  Ev: TEvent;
  Err: string;
  Sz: Int64;
  RD: IFile;
  P: string;
  WasShrunk: Boolean;
  EndsNewline: Boolean;
  LastB: Byte;

  { W7 落盘截断：删 torn 后缀（不可解析字节），前缀不动。只读介质上失败
    即退回纯内存愈合——该介质后续 append 同样失败，不形成粘连。 }
  procedure HealTornTail(const APath, ATornLine: string; var ASize: Int64);
  var
    LTorn: Int64;
  begin
    LTorn := Length(ATornLine);
    if (ASize <= 0) or (LTorn <= 0) or (LTorn > ASize) then
      Exit;
    try
      Truncate(APath, ASize - LTorn);
      ASize := ASize - LTorn;
      FEventFile := nil;
    except
      on E: Exception do
        ;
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
  Lines := ReadFileLines(P);
  if WasShrunk or (FLoadedLines > Length(Lines)) then
  begin
    SetLength(FEvents, 0);
    FLoadedLines := 0;
    FLoadedSize := 0;
    { P0 收缩重置：文件被替换，全量计数归零后按本次解析重建 }
    FEventTotal := 0;
  end;
  StartIdx := FLoadedLines;
  if StartIdx > High(Lines) then
  begin
    FLoadedLines := Length(Lines);
    FLoadedSize := Sz;
    Exit;
  end;
  N := Length(FEvents);
  EntryN := N;
  Cap := N;
  try
    for I := StartIdx to High(Lines) do
    begin
      LineNo := I + 1;
      if IsBlankEventLine(Lines[I]) then
        Continue;
      (* W1 torn-tail 愈合 + W7 落盘截断：尾行截断形且文件不以换行结尾
        （真半写）即丢尾自愈，仅加载前缀；以换行结尾的完整坏行与中段坏行
        仍 Corrupt fail-closed。仅内存 Break 会留 torn 字节在盘上，下次
        append 粘连成中段坏行致 Corrupt，故同步截断落盘（只删不可解析的
        torn 后缀；events.jsonl 全量保留承诺不受影响）。 *)
      if (I = High(Lines)) and (not EndsNewline) and IsTornTailLine(Lines[I]) and
        not TryEventFromJSON(Lines[I], Ev, Err) then
      begin
        HealTornTail(P, Lines[I], Sz);
        Break;
      end;
      if not TryEventFromJSON(Lines[I], Ev, Err) then
        raise ESessionCorrupt.CreateAtLine(
          'SessionCorrupt: bad event JSON: ' + Err, LineNo);
      if N = Cap then
      begin
        if Cap = 0 then
          Cap := 8
        else
          Cap := Cap * 2;
        SetLength(FEvents, Cap);
      end;
      FEvents[N] := Ev;
      Inc(N);
      Inc(Result);
    end;
  except
    SetLength(FEvents, EntryN);
    raise;
  end;
  if Cap <> N then
    SetLength(FEvents, N);
  FLoadedLines := Length(Lines);
  FLoadedSize := Sz;
  Inc(FEventTotal, Result);
  { P0 内存上限 2000 事件滞后截断（游标仍记物理行，增量追尾不受影响；
    消息轨经 WAL 全量重建，导出回放复现全历史） }
  TrimEventsLocked;
  if FSeq <= FEventTotal then
    FSeq := FEventTotal;
end;

procedure TSession.RebuildMessagesFromEvents;
var
  I, N, Keep, Dropped, LineNo: Integer;
  Ev: TEvent;
  M: TMessage;
  Err: string;
  Doc: IJsonDocument;
  PayRoot: TJsonValue;
  Lines: TStringArray;
  UseDisk: Boolean;
  P: string;
  EndsNewline: Boolean;
  RF: IFile;
  RSz: Int64;
  RLast: Byte;

  procedure ApplyEv(const AEv: TEvent; ALineNo: Integer);
  begin
    if AEv.Kind = EK_MESSAGE_APPENDED then
    begin
      if not TryMessageFromJSON(string(AEv.Payload), M, Err) then
      begin
        { W7 行号：磁盘重放带行号（ALineNo>0），内存轨无行号沿旧文面 }
        if ALineNo > 0 then
          raise ESessionCorrupt.CreateAtLine(
            'SessionCorrupt: message payload: ' + Err, ALineNo)
        else
          raise ESessionCorrupt.Create(
            'SessionCorrupt: message payload: ' + Err);
      end;
      SetLength(FMessages, N + 1);
      FMessages[N] := CloneMessage(M);
      Inc(N);
    end
    else if (AEv.Kind = EK_META_COMPACTED) or
      (AEv.Kind = EK_CHECKPOINT_ROLLED_BACK) then
    begin
      { compact 按 kept 留后缀；回滚按 drop_messages 丢尾部（留前缀）。
        双键并存：旧 marker 仅 kept 仍可读（回滚恒双写）。 }
      Keep := 0;
      Dropped := 0;
      Doc := JsonParse(string(AEv.Payload));
      if not Doc.HasError then
      begin
        PayRoot := Doc.Root;
        if PayRoot.IsObject then
        begin
          if PayRoot.ObjectHas('kept') then
            Keep := Integer(PayRoot.ObjectGet('kept').AsInt);
          if PayRoot.ObjectHas('drop_messages') then
            Dropped := Integer(PayRoot.ObjectGet('drop_messages').AsInt);
        end;
      end;
      if AEv.Kind = EK_CHECKPOINT_ROLLED_BACK then
      begin
        if Dropped < 0 then
          Dropped := 0;
        if Dropped > N then
          Dropped := N;
        FoldKeepFirst(N - Dropped);
      end
      else
        FoldKeepLast(Keep);
      N := Length(FMessages);
    end;
  end;

begin
  SetLength(FMessages, 0);
  N := 0;
  { WAL 全量回放：持久会话经 events.jsonl 全量重建，不受 2000 内存窗口截断；
    非持久或无文件回退内存窗口 }
  UseDisk := False;
  Lines := nil;
  EndsNewline := True;
  if FPersist and (FPersistDir <> '') then
  begin
    P := PathJoin2(FPersistDir, 'events.jsonl');
    try
      if Exists(P) then
      begin
        Lines := ReadFileLines(P);
        UseDisk := True;
        try
          RF := Open(P, [fmRead]);
          try
            RSz := RF.Size;
            if RSz > 0 then
            begin
              RLast := 0;
              if RF.ReadAt(RLast, 1, RSz - 1) = 1 then
                EndsNewline := (RLast = 10);
            end;
          finally
            RF := nil;
          end;
        except
          EndsNewline := True;
        end;
      end;
    except
      on E: ESessionOpFailed do
        raise;
      on E: ECore do
        raise ESessionOpFailed.CreateEx(
          'SessionOpFailed: rebuild read events.jsonl: ' + E.Message,
          'Check disk permissions under session directory');
      on E: ENextPasError do
        raise ESessionOpFailed.CreateEx(
          'SessionOpFailed: rebuild read events.jsonl: ' + E.Message,
          'Check disk permissions under session directory');
      on E: TObject do
        raise ESessionOpFailed.CreateEx(
          'SessionOpFailed: rebuild read events.jsonl foreign: ' + CurrentExceptionMessage,
          'Check disk permissions under session directory');
    end;
  end;
  if UseDisk then
  begin
    for I := 0 to High(Lines) do
    begin
      (* W1 torn-tail 愈合（锚 grok）：尾行截断形且文件不以换行结尾（真半写）
        即丢尾自愈，仅加载前缀；以换行结尾的完整坏行与中段坏行仍 Corrupt fail-closed。
        TryEventFromJSON 无副作用（out 参数先清零，失败不留残值），预检安全。 *)
      if (I = High(Lines)) and (not EndsNewline) and IsTornTailLine(Lines[I]) and
        not TryEventFromJSON(Lines[I], Ev, Err) then
        Break;
      if IsBlankEventLine(Lines[I]) then
        Continue;
      LineNo := I + 1;
      if not TryEventFromJSON(Lines[I], Ev, Err) then
        raise ESessionCorrupt.CreateAtLine(
          'SessionCorrupt: bad event JSON: ' + Err, LineNo);
      ApplyEv(Ev, LineNo);
    end;
  end
  else
  begin
    for I := 0 to High(FEvents) do
      ApplyEv(FEvents[I], 0);
  end;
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
  B.Key('parent_session_id'); B.Str(M.ParentSessionId);
  B.Key('project_id'); B.Str(M.ProjectId);
  { SESSION-TREE 摘要行只读面（新键；旧档缺键 → 读侧回落 '' / -1） }
  B.Key('last_user_text'); B.Str(M.LastUserText);
  B.Key('rounds'); B.Int(M.Rounds);
  B.EndObject;
  Result := B.ToString;
end;

function TryMetaFromJSON(const Json: string; out M: TSessionMeta; out Err: string): Boolean;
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
  { SESSION-TREE 摘要行只读面：缺键 = 旧档未供给（rounds -1 → 读侧省去
    该段，不编造；last_user_text '' → 摘要行留白） }
  M.LastUserText := '';
  M.Rounds := -1;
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
    { P0 序号源取 WAL 总数（截断窗口不缩水，新 id 不与历史碰撞） }
    Loaded.FSeq := Loaded.FEventTotal;
    Loaded.RebuildMessagesFromEvents;
    Loaded.ApplyLifeFromEvents;
    Loaded.ApplyBindFromEvents;
    if (Loaded.FBoundWorktreeId = '') and (Meta.BoundWorktreeId <> '') then
      Loaded.FBoundWorktreeId := Meta.BoundWorktreeId;
    Loaded.FSandboxProfile := Meta.SandboxProfile;
    Loaded.FSandboxMode := Meta.SandboxMode;
    Loaded.FProviderName := Meta.ProviderName;
    Loaded.FParentSessionId := Meta.ParentSessionId;
  except
    Loaded.Free;
    raise;
  end;
  Result := Loaded;
end;

function ListSessions(const AHome, AWorkspaceKey: string; AIncludeHidden: Boolean): TSessionMetaArray;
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
    if (BestWKey = '') or (M.UpdatedAt > BestUpdated) then
    begin
      BestWKey := Entries[I].Name;
      BestUpdated := M.UpdatedAt;
    end;
  end;
  if not Found then
    raise ESessionNotFound.Create('SessionNotFound: ' + ASessionId);
  Result := LoadSession(AHome, BestWKey, ASessionId);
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
var
  Ts: string;
  Tick: UInt64;
begin
  Ts := FormatDateTime('%Y%m%dT%H%M%S', DateTimeNow);
  Tick := GetTickCount64 mod 1000000;
  Result := 's-' + Ts + '-' + IntToStr(Tick);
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
  Lines: TStringArray;
  I: Integer;
begin
  Result := 0;
  if not IsValidSessionId(ASessionId) then
    Exit;
  Path := PathJoin2(SessionPersistPath(AHome, AWorkspaceKey, ASessionId), 'events.jsonl');
  if not Exists(Path) then
    Exit;
  { L3/T5 fail-open：读盘竞态（kill-9/清理并发删档、路径被目录占位）一律 0
    不抛，与 SessionEventCursorFind 同口径；调用方按“行位不存在”重跑，
    永不因此变 -32603 吞请求。 }
  try
    Lines := ReadFileLines(Path);
  except
    on E: ECore do
      Exit;
    on E: ENextPasError do
      Exit;
  end;
  for I := 0 to High(Lines) do
    if Trim(Lines[I]) <> '' then
      Inc(Result);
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
