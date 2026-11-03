unit code888.workspace.worktree.store;

{**
 * workspace/worktree/store — worktree 注册表持久化（S4）
 *
 * 契约见 docs/workspace/worktree.store 下 README/CONTRACT/ARCHITECTURE/tests 四件套，
 * 门测 tests/workspace/worktree.store（make test-worktree-store），集成见 tests/workspace/test_worktree。
 *
 * 三仓对照：
 *   codex：无 worktree 持久化
 *   opencode：SQLite（~/.project-directories）+ refreshAfterBoot 扫描
 *   grok-build：SQLite（~/.grok/worktrees.db）+ rebuild_worktree_db + scan_worktree_dirs_on_disk
 *
 * code888 超越点：
 *   - 托管目录在仓库内（.code888/），持久化也放 .code888/worktrees.json
 *     → 仓库自包含，不依赖家目录（grok 的 ~/.grok 在多用户/容器场景有缺陷）
 *   - disk-scan 兜底恢复（扫描 .code888/worktrees/ + 校验 .git/worktrees/ 一致性）
 *     → 对照 grok scan_worktree_dirs_on_disk
 *   - WriteAtomic 原子写入（core.fs），崩溃不损坏
 *
 * JSON schema（version 1）：
 *   (
 *     "version": 1,
 *     "worktrees": [
 *       (
 *         "id": "feat",
 *         "path": "/repo/.code888/worktrees/feat",
 *         "base_ref": "abc123...",
 *         "materializer": "linked",
 *         "created_at": 1234567890,
 *         "last_accessed_at": 1234567890,
 *         "kind": "main"
 *       )
 *     ]
 *   )
 *}
{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.atomic,
  nextpas.core.base,
  nextpas.core.bytes.ops,
  nextpas.core.exception,
  nextpas.core.fs,
  nextpas.core.json,
  nextpas.core.json.value,
  nextpas.core.json.builder,
  nextpas.core.time.sleep,
  nextpas.core.time.cpu,
  nextpas.core.time.offsetdatetime;

const
  { S17 schema version：注册表 JSON 格式版本
    对照 grok schema_version（meta 表，迁移时 ALTER TABLE）
    code888 用 JSON version 字段，ParseJson 校验，不匹配则 Load 失败 }
  WORKTREE_STORE_SCHEMA_VERSION = 1;

  { P2-5 日志锁重试上限：OpenLocked 失败后的额外重试次数（总尝试=1+上限）。
    指数退避 sleep（MsSleep 2/4/8ms）：Line 一次构造复用，避免紧循环空转烧 CPU；
    失败计入 LogRetryCount/LogDroppedCount，不再静默丢行。 }
  WORKTREE_LOG_LOCK_MAX_RETRIES = 3;
  { P2-5 日志锁重试退避基数（ms）：第 Attempt 次失败后休眠 BaseMs shl Attempt }
  WORKTREE_LOG_LOCK_RETRY_BASE_MS = 2;

  { P0-G5 meta 跨进程锁 + 版本 CAS：SetMeta 内核 flock 阻塞等待 + 预算内退避重试
    覆盖瞬时失败，锁内仅读-改-写（WriteAtomic），日志延迟到释锁后；LogEvent 仍走
    独立 log 锁 + 有限重试。
    meta_version 旧文件缺省 0 兼容读，每次 SetMeta +1 并记 DEBUG（META_CAS）；
    损坏重建记 DEBUG（META_PARSE_EX）。保留字，SetMeta 直写该键会被 guard 拒绝。 }
  WORKTREE_META_VERSION_KEY = 'meta_version';
  WORKTREE_META_LOCK_NAME = 'worktrees.meta.lock';
  { P0-G5 meta 锁阻塞总预算（ms）：内核 flock(LOCK_EX) 本身阻塞排队，用户态循环
    仅覆盖 EINTR 等瞬时失败；预算耗尽才记 WARN（META_LOCK_EX）返回，不抛异常 }
  WORKTREE_META_LOCK_MAX_WAIT_MS = 30000;
  { P0-G5 meta 锁退避封顶（ms）：指数退避 Delay=Base*2^n，封顶此值，免长尾饥饿 }
  WORKTREE_META_LOCK_RETRY_CAP_MS = 100;

  { D1 主表跨进程锁：Upsert/Delete/Touch/GC/Rebuild 落盘段互斥序列化。
    锁文件与 lifecycle 的 managed-base 内 .lock 不同名，避免耦合 EnsureManagedBase；
    预算/退避与 meta 锁同口径。 }
  WORKTREE_STORE_LOCK_NAME = 'worktrees.store.lock';
  WORKTREE_STORE_LOCK_MAX_WAIT_MS = 30000;
  WORKTREE_STORE_LOCK_RETRY_CAP_MS = 100;
  kWorktreeRegistryUnreadableText = 'registry unreadable';
  kWorktreeStoreSaveFailedText = 'store save failed';
  kWorktreeStoreLockUnavailableText = 'store lock unavailable';
  kWorktreeStoreAbortedInfixText = ' aborted: ';
  kWorktreeStoreNoPartialOverwriteSuffixText = ' (no partial overwrite)';
  kWorktreeKindUnknownText = 'unknown';
  kWorktreeKindMainText = 'main';
  kWorktreeKindSubagentText = 'subagent';
  kWorktreeKindForkText = 'fork';
  kWorktreeKindManualText = 'manual';
  kWorktreeMaterializerLinkedText = 'linked';
  kWorktreeMaterializerUnknownText = 'unknown';
  kWorktreeKeyId = 'id';
  kWorktreeKeyPath = 'path';
  kWorktreeKeyBaseRef = 'base_ref';
  kWorktreeKeyMaterializer = 'materializer';
  kWorktreeKeyCreatedAt = 'created_at';
  kWorktreeKeyLastAccessedAt = 'last_accessed_at';
  kWorktreeKeyKind = 'kind';
  kWorktreeKeyCreatorPid = 'creator_pid';
  kWorktreeStoreKeyVersion = 'version';
  kWorktreeStoreKeyWorktrees = 'worktrees';
  kWorktreeOpUpsertText = 'upsert';
  kWorktreeOpDeleteText = 'delete';
  kWorktreeOpTouchText = 'touch';
  kWorktreeOpRebuildText = 'rebuild';
  kWorktreeOpGcText = 'gc';
  kWorktreeEventStoreLoadEx = 'STORE_LOAD_EX';
  kWorktreeEventStoreSaveEx = 'STORE_SAVE_EX';
  kWorktreeEventStoreLockEx = 'STORE_LOCK_EX';
  kWorktreeEventStoreUpsertLoadEx = 'STORE_UPSERT_LOAD_EX';
  kWorktreeEventStoreDeleteLoadEx = 'STORE_DELETE_LOAD_EX';
  kWorktreeEventStoreTouchLoadEx = 'STORE_TOUCH_LOAD_EX';
  kWorktreeEventStoreRebuildEx = 'STORE_REBUILD_EX';
  kWorktreeEventStoreGcLoadEx = 'STORE_GC_LOAD_EX';
  kWorktreeEventMetaVersionGuard = 'META_VERSION_GUARD';
  kWorktreeEventMetaSaveEx = 'META_SAVE_EX';
  kWorktreeEventMetaLockEx = 'META_LOCK_EX';
  kWorktreeEventMetaParseEx = 'META_PARSE_EX';
  kWorktreeEventMetaCas = 'META_CAS';
  kWorktreeDotDirName = '.code888';
  kWorktreeManagedDirName = 'worktrees';
  kWorktreeStoreFileName = 'worktrees.json';
  kWorktreeLogFileName = 'worktrees.log';
  kWorktreeLogLockFileName = 'worktrees.log.lock';
  kWorktreeMetaFileName = 'worktrees.meta.json';
  kWorktreeLogKeyTs = 'ts';
  kWorktreeLogKeyLevel = 'level';
  kWorktreeLogKeyEvent = 'event';
  kWorktreeLogKeyId = 'id';
  kWorktreeLogKeyDetail = 'detail';
  kWorktreeStoreLoadFailedPrefix = 'store load failed: ';
  kWorktreeRebuildFailedPrefix = 'rebuild from disk failed: ';
  kWorktreeReservedKeyIgnoredText = 'reserved key write ignored';
  kWorktreeMetaMkdirFailedPrefix = 'meta mkdir failed: ';
  kWorktreeMetaSaveFailedPrefix = 'meta save failed: ';
  kWorktreeMetaLockNotLockablePrefix = 'meta lock not lockable, drop key=';
  kWorktreeMetaLockBusyPrefix = 'meta lock busy, drop key=';
  kWorktreeMetaWaitedMsInfix = ' waited_ms=';
  kWorktreeGitFileName = '.git';
  kWorktreeHeadFileName = 'HEAD';
  kWorktreeDetailKeyPrefix = 'key=';
  kWorktreeDetailOldVerInfix = ' old_ver=';
  kWorktreeDetailNewVerInfix = ' new_ver=';
  kWorktreeDetailRebuiltSuffix = ' rebuilt=1';
  kWorktreeLogWarnText = 'WARN';
  kWorktreeLogDebugText = 'DEBUG';

  { D1 补刀：tick 旧档祖父线（Unix 毫秒 10^12 = 2001-09-09；真 wall 戳恒在其上）。
    升级前 tick 戳（小数量级）GC 永不按过期回收，下次 Touch 换新戳。 }
  WORKTREE_WALL_CLOCK_CUTOFF_MS = UInt64(1000000000000);

function WorktreeRegistryUnreadableText: string;
function WorktreeStoreSaveFailedText: string;
function WorktreeStoreLockUnavailableText: string;
function WorktreeStoreSaveFailedDetailText(const AErr: string): string;
function WorktreeStoreAbortedText(const AOp, AReason: string): string;
function WorktreeStoreAbortedNoOverwriteText(const AOp, AReason: string): string;
function WorktreeLogWarnText: string;
function WorktreeLogDebugText: string;

type
  { worktree 种类（对标 grok WorktreeKind） }
  TWorktreeKind = (wkUnknown, wkMain, wkSubagent, wkFork, wkManual);

  { worktree 注册表条目 }
  TWorktreeEntry = record
    Id: string;
    Path: string;
    BaseRef: string;
    Materializer: string;
    CreatedAt: UInt64;
    LastAccessedAt: UInt64;
    WtKind: TWorktreeKind;
    CreatorPid: Int32;  { S14 liveness guard：创建进程 PID（0=未知） }
  end;
  TWorktreeEntryArray = array of TWorktreeEntry;

  { S16 per-kind TTL：每个 kind 独立 max age
    对照 grok max_age_by_kind: BTreeMap<WorktreeKind, Option<i64>>
    NeverExpire=True 对应 grok None（永不过期，如 Manual） }
  TKindMaxAge = record
    Kind: TWorktreeKind;
    MaxAgeMs: UInt64;
    NeverExpire: Boolean;
  end;
  TKindMaxAgeArray = array of TKindMaxAge;

  { S18 启动对账：注册表 ↔ 磁盘 ↔ git worktree 三方对账结果
    对照 grok rebuild_worktree_db + opencode refreshAfterBoot
    三类不一致：
      StaleEntries   — 注册表有但磁盘无（删除注册表条目）
      OrphanEntries  — 磁盘有但注册表无（adopt 或删除，S21 处理）
      PrunedGit      — git worktree list 有但磁盘无（prune 元数据，S19 处理）
    超越：结构化报告，调用方可据此决定 adopt/cleanup/notify }
  TRefreshResult = record
    StaleEntries: TWorktreeEntryArray;   { 注册表有磁盘无 }
    OrphanEntries: TWorktreeEntryArray;  { 磁盘有注册表无 }
    PrunedGit: Integer;                  { git prune 清理的元数据数 }
    TotalBefore: Integer;                { 对账前注册表条目数 }
    TotalAfter: Integer;                 { 对账后注册表条目数 }
  end;

  { S22 Snapshot/Rehydrate：worktree 状态快照
    对照 grok snapshot_worktree / rehydrate_from_snapshot
    序列化 TWorktreeEntry + worktree HEAD ref 到 .code888/snapshots/<id>.json
    崩溃后 rehydrate 恢复注册（含 HEAD ref 校验） }
  TWorktreeSnapshot = record
    Entry: TWorktreeEntry;   { 注册表条目 }
    HeadRef: string;         { worktree 当前 HEAD ref（rehydrate 校验用） }
    SnapshotAt: UInt64;      { 快照时间戳 }
  end;

  { worktree 注册表持久化（S4）
    对照 grok worktrees.db / opencode project-directories }
  TWorktreeStore = class
  private
    FStorePath: string;
    FManagedBase: string;
    FRepoRoot: string;
    { P2-5 日志锁可观测计数（原子累计，多线程可信；读经 AtomicLoad32） }
    FLogLockRetries: Int32;
    FLogDropped: Int32;
    { D1 主表读失败显错面：Find/List 读失败置此串，空表保持空串 }
    FLastError: string;
    function AcquireStoreLock(out ALockFile: IFile): Boolean;
    function GetLogRetryCount: Integer;
    function GetLogDroppedCount: Integer;
    function BuildJson(const AEntries: TWorktreeEntryArray): string;
    function ParseJson(const AJson: string;
      out AEntries: TWorktreeEntryArray): Boolean;
  public
    constructor Create(const ARepoRoot: string);

    { D1 补刀：跨进程主表锁公开面（供 RefreshOnBoot 等整表编排持锁；
      锁序恒为 lifecycle→store，store 锁内永不取 lifecycle 锁）。 }
    function LockStore(out ALockFile: IFile): Boolean;

    { 加载注册表（文件不存在返回空数组） }
    function Load(out AEntries: TWorktreeEntryArray): Boolean;

    { 保存注册表（WriteAtomic 原子写入） }
    function Save(const AEntries: TWorktreeEntryArray): Boolean;

    { upsert：插入或更新条目 }
    function Upsert(const AEntry: TWorktreeEntry): Boolean;

    { 删除条目 }
    function Delete(const AId: string): Boolean;

    { 查找条目 }
    function Find(const AId: string; out AEntry: TWorktreeEntry): Boolean;

    { 列举所有条目 }
    function List: TWorktreeEntryArray;

    { D1 显错面：区分空表与读失败（out AError 空=空表/命中，非空=读失败） }
    function TryFind(const AId: string; out AEntry: TWorktreeEntry;
      out AError: string): Boolean;
    function TryList(out AError: string): TWorktreeEntryArray;
    property LastError: string read FLastError;

    { 更新 last_accessed_at（对标 grok touch_worktree_for_cwd） }
    function Touch(const AId: string): Boolean;

    { S4 disk-scan 兜底恢复：扫描 .code888/worktrees/ 目录，
      与 .git/worktrees/ 注册交叉校验，重建注册表
      对照 grok scan_worktree_dirs_on_disk + rebuild_worktree_db }
    function RebuildFromDisk(out AEntries: TWorktreeEntryArray): Boolean;

    { R900 自愈缝：Load 失败（注册表损坏）时按契约第 14 条「损坏恢复手册」
      走 RebuildFromDisk 重建 + 坏文件保留备查；重建也失败才回 False。
      **未持锁语境**专用（会 AcquireStoreLock）；持锁语境走 LoadOrRebuildLocked。 }
    function LoadOrRebuild(out AEntries: TWorktreeEntryArray): Boolean;
    { R900：LoadOrRebuild 的持锁变体（不拿锁，供 Upsert/Delete/Touch/GC 锁内用）。 }
    function LoadOrRebuildLocked(out AEntries: TWorktreeEntryArray): Boolean;

    { S9 GC：按 last_accessed_at + kind 过期清理
      对照 grok gc_worktrees_mgmt + auto_gc + default_max_age_by_kind
      超越：返回被回收的条目列表，调用方可做额外清理 }
    function CollectGarbage(AMaxAgeMs: UInt64;
      AKinds: array of TWorktreeKind;
      out ACollected: TWorktreeEntryArray): Boolean;

    { S9 orphan 扫描：找出磁盘有但注册表无的 worktree
      对照 grok cleanup_orphaned_overlay_snapshots }
    function ScanOrphans(out AOrphans: TWorktreeEntryArray): Boolean;

    { S10 结构化日志：JSONL 追加到 .code888/worktrees.log
      对照 grok structured logging (level/event/payload)
      超越：文件在仓库内，自包含 }
    procedure LogEvent(const ALevel, AEvent, AId, ADetail: string);

    { S15 meta KV：轻量键值持久化（.code888/worktrees.meta.json）
      用于 auto_gc throttle stamp 等
      对照 grok WorktreeDb meta 表（schema_version/last_auto_gc_at/last_auto_rebuild_at） }
    function GetMeta(const AKey: string): string;
    procedure SetMeta(const AKey: string; const AValue: string);

    property StorePath: string read FStorePath;
    { P2-5 可观测：日志锁失败重试次数累计（每次“失败且还会再试”+1） }
    property LogRetryCount: Integer read GetLogRetryCount;
    { P2-5 可观测：重试耗尽后丢行数累计（含异常路径） }
    property LogDroppedCount: Integer read GetLogDroppedCount;
  end;

  { S17 接口面扩展：worktree 管理面接口（GC + 查询 + 池化）
    对照 grok WorktreeRegistry trait（gc/list/find/touch）
    对照 opencode v2 Strategy（list/remove/cleanup）
    IWorktreeLifecycle（核心三件套：create/remove/apply）保持精简，
    IWorktreeRegistry（管理面）独立——上层调度 GC/查询时按需注入 }
  IWorktreeRegistry = interface
    ['{F8B2C4D6-1E5F-4A9B-8C7D-2E3F4A5B6C7D}']
    { 查询：列出所有已注册 worktree }
    function ListWorktrees: TWorktreeEntryArray;
    { 查询：按 Id 查找 }
    function FindWorktree(const AId: string; out AEntry: TWorktreeEntry): Boolean;
    { GC：按 max_age + kind 过滤回收 }
    function CollectGarbage(AMaxAgeMs: UInt64;
      AKinds: array of TWorktreeKind;
      out ACollected: TWorktreeEntryArray): Boolean;
    { GC：per-kind TTL 回收 }
    function CollectGarbageEx(ADefaultMaxAgeMs: UInt64;
      const AMaxAgeByKind: TKindMaxAgeArray;
      ASkipKinds: array of TWorktreeKind;
      out ACollected: TWorktreeEntryArray): Boolean;
    { auto_gc：throttle + stamp 控制 }
    function MaybeAutoGc(AMaxAgeMs: UInt64; AThrottleMs: UInt64;
      AKinds: array of TWorktreeKind;
      out ACollected: TWorktreeEntryArray): Boolean;
    { S18 启动对账：注册表 ↔ 磁盘 ↔ git worktree 三方对账
      对照 grok rebuild_worktree_db + opencode refreshAfterBoot
      清理 stale（注册表有磁盘无→删条目），报告 orphan（磁盘有注册表无）
      @param AResult 对账报告 }
    function RefreshOnBoot(out AResult: TRefreshResult): Boolean;
  end;

  { 枚举编解码 }
  function WorktreeKindToStr(K: TWorktreeKind): string;
  function TryStrToWorktreeKind(const S: string; out K: TWorktreeKind): Boolean;

  { D1 时间单源：wall-clock Unix 毫秒（落盘 CreatedAt/LastAccessedAt/GC 比较统一面） }
  function WorktreeNowMs: UInt64;

  { 单条 worktree 条目编解码：注册表数组（BuildJson/ParseJson）与快照
    （SnapshotWorktree/Rehydrate）共用同一份字段映射，避免三处实现漂移。
    调用方负责 BeginObject/EndObject 与快照扩展字段。 }
  procedure WorktreeEntryToJson(const B: IJsonBuilder; const E: TWorktreeEntry);
  function WorktreeEntryFromJson(const V: TJsonValue; out E: TWorktreeEntry): Boolean;

implementation

uses
  nextpas.core.text,
  nextpas.core.text.conv;

{ ── 枚举编解码 ─────────────────────────────────────────────────────────── }

function WorktreeRegistryUnreadableText: string;
begin
  Result := kWorktreeRegistryUnreadableText;
end;
function WorktreeStoreSaveFailedText: string;
begin
  Result := kWorktreeStoreSaveFailedText;
end;
function WorktreeStoreLockUnavailableText: string;
begin
  Result := kWorktreeStoreLockUnavailableText;
end;
function WorktreeStoreSaveFailedDetailText(const AErr: string): string;
begin
  Result := kWorktreeStoreSaveFailedText + ': ' + AErr;
end;
function WorktreeStoreAbortedText(const AOp, AReason: string): string;
begin
  Result := AOp + kWorktreeStoreAbortedInfixText + AReason;
end;
function WorktreeStoreAbortedNoOverwriteText(const AOp, AReason: string): string;
begin
  Result := WorktreeStoreAbortedText(AOp, AReason) + kWorktreeStoreNoPartialOverwriteSuffixText;
end;
function WorktreeLogWarnText: string;
begin
  Result := kWorktreeLogWarnText;
end;
function WorktreeLogDebugText: string;
begin
  Result := kWorktreeLogDebugText;
end;

function WorktreeKindToStr(K: TWorktreeKind): string;
begin
  case K of
    wkUnknown: Result := kWorktreeKindUnknownText;
    wkMain: Result := kWorktreeKindMainText;
    wkSubagent: Result := kWorktreeKindSubagentText;
    wkFork: Result := kWorktreeKindForkText;
    wkManual: Result := kWorktreeKindManualText;
  end;
end;

function TryStrToWorktreeKind(const S: string; out K: TWorktreeKind): Boolean;
begin
  Result := True;
  if S = kWorktreeKindUnknownText then K := wkUnknown
  else if S = kWorktreeKindMainText then K := wkMain
  else if S = kWorktreeKindSubagentText then K := wkSubagent
  else if S = kWorktreeKindForkText then K := wkFork
  else if S = kWorktreeKindManualText then K := wkManual
  else
  begin
    K := wkUnknown;
    Result := False;
  end;
end;

{ ── helpers ─────────────────────────────────────────────────────────────── }

{ ── 枚举编解码 ─────────────────────────────────────────────────────────── }

{ 单条 worktree 条目的 JSON 字段映射（注册表 + 快照共用）。
  调用方负责 BeginObject/EndObject；仅写 8 个核心字段。 }
procedure WorktreeEntryToJson(const B: IJsonBuilder; const E: TWorktreeEntry);
begin
  B.Key(kWorktreeKeyId); B.Str(E.Id);
  B.Key(kWorktreeKeyPath); B.Str(E.Path);
  B.Key(kWorktreeKeyBaseRef); B.Str(E.BaseRef);
  B.Key(kWorktreeKeyMaterializer); B.Str(E.Materializer);
  B.Key(kWorktreeKeyCreatedAt); B.UInt(E.CreatedAt);
  B.Key(kWorktreeKeyLastAccessedAt); B.UInt(E.LastAccessedAt);
  B.Key(kWorktreeKeyKind); B.Str(WorktreeKindToStr(E.WtKind));
  B.Key(kWorktreeKeyCreatorPid); B.Int(E.CreatorPid);
end;

{ 解析单条 entry：与 WorktreeEntryToJson 字段一一对应。
  身份字段 id/path 皆空时返回 False（fail-closed，压实掉幽灵条目）；
  其余缺失字段走缺省（kind 未知→wkMain，数字→0），保证旧文件可读；
  kind 未知时默认 wkMain（与旧 BuildJson/ParseJson 行为一致）。 }
function WorktreeEntryFromJson(const V: TJsonValue; out E: TWorktreeEntry): Boolean;
var
  K: TWorktreeKind;
begin
  Result := False;
  if not V.IsValid then
    Exit;
  E.Id := V.ObjectGet(kWorktreeKeyId).AsStr.ToString;
  E.Path := V.ObjectGet(kWorktreeKeyPath).AsStr.ToString;
  E.BaseRef := V.ObjectGet(kWorktreeKeyBaseRef).AsStr.ToString;
  E.Materializer := V.ObjectGet(kWorktreeKeyMaterializer).AsStr.ToString;
  E.CreatedAt := UInt64(V.ObjectGet(kWorktreeKeyCreatedAt).AsInt);
  E.LastAccessedAt := UInt64(V.ObjectGet(kWorktreeKeyLastAccessedAt).AsInt);
  if TryStrToWorktreeKind(V.ObjectGet(kWorktreeKeyKind).AsStr.ToString, K) then
    E.WtKind := K
  else
    E.WtKind := wkMain;
  E.CreatorPid := Int32(V.ObjectGet(kWorktreeKeyCreatorPid).AsInt);
  Result := (E.Id <> '') or (E.Path <> '');
end;

{ ── TWorktreeStore ─────────────────────────────────────────────────────── }

constructor TWorktreeStore.Create(const ARepoRoot: string);
begin
  inherited Create;
  FRepoRoot := ARepoRoot;
  FManagedBase := PathJoin([ARepoRoot, kWorktreeDotDirName, kWorktreeManagedDirName]);
  FStorePath := PathJoin([ARepoRoot, kWorktreeDotDirName, kWorktreeStoreFileName]);
  FLogLockRetries := 0;
  FLogDropped := 0;
  FLastError := '';
end;

function TWorktreeStore.GetLogRetryCount: Integer;
begin
  Result := AtomicLoad32(FLogLockRetries);
end;

function TWorktreeStore.GetLogDroppedCount: Integer;
begin
  Result := AtomicLoad32(FLogDropped);
end;

{ D1 时间单源：wall-clock Unix 毫秒；负值钳 0 }
function WorktreeNowMs: UInt64;
var
  Ms: Int64;
begin
  Ms := TOffsetDateTime.NowUtc.ToUnixMillis;
  if Ms < 0 then
    Ms := 0;
  Result := UInt64(Ms);
end;

{ D1 主表锁：与 meta 锁同口径（flock 阻塞排队 + 瞬时失败退避，预算耗尽 fail-closed） }
function TWorktreeStore.AcquireStoreLock(out ALockFile: IFile): Boolean;
var
  LockPath, Dir: string;
  StartMs, WaitedMs, DelayMs: UInt64;
begin
  Result := False;
  ALockFile := nil;
  Dir := PathJoin([FRepoRoot, kWorktreeDotDirName]);
  try
    if not DirectoryExists(Dir) then
      MkdirAll(Dir, PermDirDefault);
    LockPath := PathJoin([Dir, WORKTREE_STORE_LOCK_NAME]);
  except
    Exit(False);
  end;
  StartMs := GetTickCount64;
  DelayMs := 2;
  while True do
  begin
    try
      ALockFile := OpenLocked(LockPath, [fmRead, fmWrite, fmCreate], flkExclusive);
      if ALockFile <> nil then
        Exit(True);
    except
      ALockFile := nil;
    end;
    WaitedMs := GetTickCount64 - StartMs;
    if WaitedMs >= WORKTREE_STORE_LOCK_MAX_WAIT_MS then
      Exit(False);
    MsSleep(DelayMs);
    if DelayMs < WORKTREE_STORE_LOCK_RETRY_CAP_MS then
      DelayMs := DelayMs * 2;
  end;
end;

  { 构造 JSON（使用 core.json JsonBuilder） }
  function TWorktreeStore.BuildJson(const AEntries: TWorktreeEntryArray): string;
  var
    B: IJsonBuilder;
    I: Integer;
    E: TWorktreeEntry;
  begin
    B := JsonBuilder(256);
    B.BeginObject;
    B.Key(kWorktreeStoreKeyVersion);
    B.Int(WORKTREE_STORE_SCHEMA_VERSION);
    B.Key(kWorktreeStoreKeyWorktrees);
  B.BeginArray;
  for I := 0 to High(AEntries) do
  begin
    E := AEntries[I];
    B.BeginObject;
    WorktreeEntryToJson(B, E);
    B.EndObject;
  end;
  B.EndArray;
  B.EndObject;
  Result := B.ToString;
end;

{ 解析 JSON（使用 core.json JsonParse + TJsonValue）
  S17 version 校验：version 字段必须 == WORKTREE_STORE_SCHEMA_VERSION }
function TWorktreeStore.ParseJson(const AJson: string;
  out AEntries: TWorktreeEntryArray): Boolean;
var
  Doc: IJsonDocument;
  Root, Wts, Wt, VerVal: TJsonValue;
  I, N, J: UInt32;
  Entry: TWorktreeEntry;
  SchemaVer: Int64;
begin
  Result := False;
  SetLength(AEntries, 0);
  if not TryJsonParse(AJson, Doc) then
    Exit;
  Root := Doc.Root;
  if not Root.IsValid then
    Exit;
  { S17 version 校验：version 必须存在且 == 当前 schema version
    缺失或不匹配 → 拒绝加载（防止旧/未来格式损坏注册表） }
  VerVal := Root.ObjectGet(kWorktreeStoreKeyVersion);
  if not VerVal.IsValid then
    Exit;
  SchemaVer := VerVal.AsInt;
  if SchemaVer <> WORKTREE_STORE_SCHEMA_VERSION then
    Exit;
  Wts := Root.ObjectGet(kWorktreeStoreKeyWorktrees);
  if not Wts.IsValid then
    Exit;
  N := Wts.ArrayLen;
  if N = 0 then
    Exit(True);  { 空数组 = 合法空注册表 }
  { 坏条目压实：解析失败的槽位直接丢弃（fail-closed 落地），不留默认空条目 }
  SetLength(AEntries, N);
  J := 0;
  for I := 0 to N - 1 do
  begin
    Wt := Wts.ArrayGet(I);
    if not Wt.IsValid then
      Continue;
    if WorktreeEntryFromJson(Wt, Entry) then
    begin
      AEntries[J] := Entry;
      Inc(J);
    end;
  end;
  SetLength(AEntries, J);
  Result := True;
end;

function TWorktreeStore.Load(out AEntries: TWorktreeEntryArray): Boolean;
var
  Json: string;
begin
  SetLength(AEntries, 0);
  if not Exists(FStorePath) then
    Exit(True);  { 文件不存在 = 空注册表 }
  try
    Json := ReadFileText(FStorePath);
    Result := ParseJson(Json, AEntries);
  except
    on E: Exception do
    begin
      { S35 静默吞异常 → 记 WARN 不阻塞（caller 看 Result=False）
        区分"文件不存在"和"JSON 损坏"，便于调试 }
      LogEvent(WorktreeLogWarnText, kWorktreeEventStoreLoadEx, '',
        kWorktreeStoreLoadFailedPrefix + E.Message);
      Result := False;
    end;
  end;
end;

function TWorktreeStore.Save(const AEntries: TWorktreeEntryArray): Boolean;
var
  Json: string;
  Dir: string;
  Data: TBytes;
begin
  try
    { 确保父目录 .code888/ 存在 }
    Dir := PathDir(FStorePath);
    if not DirectoryExists(Dir) then
      MkdirAll(Dir, PermDirDefault);
    Json := BuildJson(AEntries);
    { S25 原子化：WriteAtomic 写临时文件 + rename，防半写 }
    Data := StringToBytes(Json);
    WriteAtomic(FStorePath, Data, PermDefault);
    Result := True;
  except
    on E: Exception do
    begin
      { S35 静默吞异常 → 记 WARN，caller 看 Result=False }
      LogEvent(WorktreeLogWarnText, kWorktreeEventStoreSaveEx, '',
        WorktreeStoreSaveFailedDetailText(E.Message));
      Result := False;
    end;
  end;
end;

function TWorktreeStore.Upsert(const AEntry: TWorktreeEntry): Boolean;
var
  Entries: TWorktreeEntryArray;
  I: Integer;
  Found: Boolean;
  LoadOk: Boolean;
  LockFile: IFile;
begin
  { D1：锁内读-改-写，读失败/拿锁失败一律 fail-closed }
  if not AcquireStoreLock(LockFile) then
  begin
    LogEvent(WorktreeLogWarnText, kWorktreeEventStoreLockEx, AEntry.Id,
      WorktreeStoreAbortedText(kWorktreeOpUpsertText, WorktreeStoreLockUnavailableText));
    FLastError := WorktreeStoreLockUnavailableText;
    Exit(False);
  end;
  try
    { R900：读失败先走重建自愈（契约第 14 条）；重建也失败才 fail-closed。 }
    LoadOk := LoadOrRebuildLocked(Entries);
    if not LoadOk then
    begin
      LogEvent(WorktreeLogWarnText, kWorktreeEventStoreUpsertLoadEx, AEntry.Id,
        WorktreeStoreAbortedNoOverwriteText(kWorktreeOpUpsertText, WorktreeRegistryUnreadableText));
      FLastError := WorktreeRegistryUnreadableText;
      Exit(False);
    end;
    Found := False;
    for I := 0 to High(Entries) do
      if Entries[I].Id = AEntry.Id then
      begin
        Entries[I] := AEntry;
        Found := True;
        Break;
      end;
    if not Found then
    begin
      SetLength(Entries, Length(Entries) + 1);
      Entries[High(Entries)] := AEntry;
    end;
    Result := Save(Entries);
    if Result then
      FLastError := ''
    else
      FLastError := WorktreeStoreSaveFailedText;
  finally
    LockFile := nil;
  end;
end;

function TWorktreeStore.Delete(const AId: string): Boolean;
var
  Entries: TWorktreeEntryArray;
  I, J: Integer;
  LockFile: IFile;
begin
  { D1：与 Upsert 对称 fail-closed；读失败不再报成功 }
  if not AcquireStoreLock(LockFile) then
  begin
    LogEvent(WorktreeLogWarnText, kWorktreeEventStoreLockEx, AId,
      WorktreeStoreAbortedText(kWorktreeOpDeleteText, WorktreeStoreLockUnavailableText));
    FLastError := WorktreeStoreLockUnavailableText;
    Exit(False);
  end;
  try
    { R900：读失败先走重建自愈（契约第 14 条）；重建也失败才 fail-closed。 }
    if not LoadOrRebuildLocked(Entries) then
    begin
      LogEvent(WorktreeLogWarnText, kWorktreeEventStoreDeleteLoadEx, AId,
        WorktreeStoreAbortedText(kWorktreeOpDeleteText, WorktreeRegistryUnreadableText));
      FLastError := WorktreeRegistryUnreadableText;
      Exit(False);
    end;
    J := 0;
    for I := 0 to High(Entries) do
      if Entries[I].Id <> AId then
      begin
        if I <> J then
          Entries[J] := Entries[I];
        Inc(J);
      end;
    if J < Length(Entries) then
    begin
      SetLength(Entries, J);
      Result := Save(Entries);
    end
    else
      Result := True;
    if Result then
      FLastError := ''
    else
      FLastError := WorktreeStoreSaveFailedText;
  finally
    LockFile := nil;
  end;
end;

function TWorktreeStore.Find(const AId: string;
  out AEntry: TWorktreeEntry): Boolean;
var
  Err: string;
begin
  Result := TryFind(AId, AEntry, Err);
end;

function TWorktreeStore.TryFind(const AId: string; out AEntry: TWorktreeEntry;
  out AError: string): Boolean;
var
  Entries: TWorktreeEntryArray;
  I: Integer;
begin
  Result := False;
  AError := '';
  { R900：读失败先走重建自愈（契约第 14 条）；重建也失败才显错。 }
  if not LoadOrRebuild(Entries) then
  begin
    AError := WorktreeRegistryUnreadableText;
    FLastError := AError;
    Exit;
  end;
  FLastError := '';
  for I := 0 to High(Entries) do
    if Entries[I].Id = AId then
    begin
      AEntry := Entries[I];
      Result := True;
      Exit;
    end;
end;

function TWorktreeStore.List: TWorktreeEntryArray;
var
  Err: string;
begin
  Result := TryList(Err);
end;

function TWorktreeStore.TryList(out AError: string): TWorktreeEntryArray;
begin
  AError := '';
  { R900：读失败先走重建自愈（契约第 14 条；CLI `worktree list` 即此路径）；
    重建也失败才回空表 + 显错。 }
  if not LoadOrRebuild(Result) then
  begin
    AError := WorktreeRegistryUnreadableText;
    FLastError := AError;
    SetLength(Result, 0);
    Exit;
  end;
  FLastError := '';
end;

function TWorktreeStore.Touch(const AId: string): Boolean;
var
  Entries: TWorktreeEntryArray;
  I: Integer;
  Found: Boolean;
  LockFile: IFile;
begin
  { D1 补刀：锁内读-改-写原子 Touch（Find+Upsert 两步 TOCTOU 可复活已删条目）。
    miss → False（不创建）。 }
  if not AcquireStoreLock(LockFile) then
  begin
    LogEvent(WorktreeLogWarnText, kWorktreeEventStoreLockEx, AId,
      WorktreeStoreAbortedText(kWorktreeOpTouchText, WorktreeStoreLockUnavailableText));
    FLastError := WorktreeStoreLockUnavailableText;
    Exit(False);
  end;
  try
    { R900：读失败先走重建自愈（契约第 14 条）；重建也失败才 fail-closed。 }
    if not LoadOrRebuildLocked(Entries) then
    begin
      LogEvent(WorktreeLogWarnText, kWorktreeEventStoreTouchLoadEx, AId,
        WorktreeStoreAbortedText(kWorktreeOpTouchText, WorktreeRegistryUnreadableText));
      FLastError := WorktreeRegistryUnreadableText;
      Exit(False);
    end;
    Found := False;
    for I := 0 to High(Entries) do
      if Entries[I].Id = AId then
      begin
        Entries[I].LastAccessedAt := WorktreeNowMs;
        Found := True;
        Break;
      end;
    if not Found then
      Exit(False);
    Result := Save(Entries);
    if Result then
      FLastError := ''
    else
      FLastError := WorktreeStoreSaveFailedText;
  finally
    LockFile := nil;
  end;
end;

{ R900 自愈缝：读失败 → 重建（契约第 14 条损坏恢复手册的接线）。
  重建成功即视为恢复（坏文件已由 RebuildFromDisk→Save 覆写为好表；
  重建路径在 Save 前先读旧内容到内存，坏文件内容不进新表——损坏行
  不会「复活」任何条目）。重建失败才回 False（调用方维持 fail-closed）。
  **重入警示（R900 首版实测死锁）**：RebuildFromDisk 内部会 AcquireStoreLock
  （flock EXCLUSIVE 对同进程重入不重入计数，直接阻塞），故本函数**禁止**在
  已持主锁的语境调用——Upsert/Delete/Touch/GC 的锁内路径必须走
  `LoadOrRebuildLocked`（只扫描不拿锁）。 }
function TWorktreeStore.LoadOrRebuild(out AEntries: TWorktreeEntryArray): Boolean;
begin
  if Load(AEntries) then
    Exit(True);
  LogEvent(WorktreeLogWarnText, kWorktreeEventStoreRebuildEx, '',
    kWorktreeEventStoreLoadEx + ' -> rebuild from disk (registry unreadable)');
  Result := RebuildFromDisk(AEntries);
end;

{ R900：锁内自愈变体——调用方已持主锁，这里**不拿锁**：Load 失败 →
  复用 RebuildFromDisk 的扫描逻辑（目录事实 → Save 落盘）。
  与 RebuildFromDisk 的差异仅是「不 AcquireStoreLock」。 }
function TWorktreeStore.LoadOrRebuildLocked(out AEntries: TWorktreeEntryArray): Boolean;
var
  DirEntries: TDirEntryArray;
  I, N: Integer;
  Entry: TWorktreeEntry;
  WtPath: string;
begin
  if Load(AEntries) then
    Exit(True);
  LogEvent(WorktreeLogWarnText, kWorktreeEventStoreRebuildEx, '',
    kWorktreeEventStoreLoadEx + ' -> rebuild from disk (locked path)');
  SetLength(AEntries, 0);
  Result := True;
  if not DirectoryExists(FManagedBase) then
  begin
    { managed base 不存在 = 磁盘无 worktree = 空表；落盘好表（覆盖坏文件）。 }
    if Save(AEntries) then
      FLastError := ''
    else
      FLastError := WorktreeStoreSaveFailedText;
    Exit(FLastError = '');
  end;
  DirEntries := ReadDir(FManagedBase);
  SetLength(AEntries, System.Length(DirEntries));
  N := 0;
  for I := 0 to High(DirEntries) do
  begin
    if DirEntries[I].FileType <> ftDirectory then
      Continue;
    if (DirEntries[I].Name = '.') or (DirEntries[I].Name = '..') then
      Continue;
    WtPath := PathJoin([FManagedBase, DirEntries[I].Name]);
    if not Exists(PathJoin([WtPath, kWorktreeGitFileName])) then
      if not Exists(PathJoin([WtPath, kWorktreeHeadFileName])) then
        Continue;
    Entry.Id := DirEntries[I].Name;
    Entry.Path := WtPath;
    Entry.BaseRef := '';
    Entry.Materializer := kWorktreeMaterializerLinkedText;
    Entry.CreatedAt := WorktreeNowMs;
    Entry.LastAccessedAt := Entry.CreatedAt;
    Entry.WtKind := wkUnknown;
    AEntries[N] := Entry;
    Inc(N);
  end;
  SetLength(AEntries, N);
  if Save(AEntries) then
    FLastError := ''
  else
    FLastError := WorktreeStoreSaveFailedText;
  Result := FLastError = '';
end;

function TWorktreeStore.LockStore(out ALockFile: IFile): Boolean;
begin
  Result := AcquireStoreLock(ALockFile);
end;

{ S4 disk-scan 兜底恢复：扫描 .code888/worktrees/ 目录
  对照 grok scan_worktree_dirs_on_disk + rebuild_worktree_db }
function TWorktreeStore.RebuildFromDisk(out AEntries: TWorktreeEntryArray): Boolean;
var
  Entries: TDirEntryArray;
  I, N: Integer;
  Entry: TWorktreeEntry;
  WtPath: string;
  LockFile: IFile;
begin
  SetLength(AEntries, 0);
  Result := True;
  if not DirectoryExists(FManagedBase) then
    Exit;

  { D1 补刀：扫描+落盘全程持主锁（扫描窗口的并发 Upsert 不被整表覆写吞掉；
    重建为低频运维路径，持锁做本地磁盘扫描可接受）。 }
  if not AcquireStoreLock(LockFile) then
  begin
    LogEvent(WorktreeLogWarnText, kWorktreeEventStoreLockEx, '',
      WorktreeStoreAbortedText(kWorktreeOpRebuildText, WorktreeStoreLockUnavailableText));
    FLastError := WorktreeStoreLockUnavailableText;
    Exit(False);
  end;
  try
    try
      Entries := ReadDir(FManagedBase);
      { P8: 预分配上限 = 目录条目数，填 N 指针，尾部截断 }
      SetLength(AEntries, Length(Entries));
      N := 0;
      for I := 0 to High(Entries) do
      begin
        { 只处理目录条目，跳过 .lock 等文件 }
        if Entries[I].FileType <> ftDirectory then
          Continue;
        if (Entries[I].Name = '.') or (Entries[I].Name = '..') then
          Continue;

        WtPath := PathJoin([FManagedBase, Entries[I].Name]);

        { 校验是有效 worktree（含 .git 文件/目录或 HEAD） }
        if not Exists(PathJoin([WtPath, kWorktreeGitFileName])) then
          if not Exists(PathJoin([WtPath, kWorktreeHeadFileName])) then
            Continue;  { 不是有效 worktree，跳过 }

        Entry.Id := Entries[I].Name;
        Entry.Path := WtPath;
        Entry.BaseRef := '';
        Entry.Materializer := kWorktreeMaterializerLinkedText;
        Entry.CreatedAt := WorktreeNowMs;
        Entry.LastAccessedAt := Entry.CreatedAt;
        Entry.WtKind := wkUnknown;

        AEntries[N] := Entry;
        Inc(N);
      end;
      SetLength(AEntries, N);

      { 落盘（外层已持主锁，Save 本身不重复加锁） }
      Result := Save(AEntries);
      if Result then
        FLastError := ''
      else
        FLastError := WorktreeStoreSaveFailedText;
    finally
      LockFile := nil;
    end;
  except
    on E: Exception do
    begin
      { S35 静默吞异常 → 记 WARN（重建失败但部分结果在 AEntries 中） }
      LogEvent(WorktreeLogWarnText, kWorktreeEventStoreRebuildEx, '',
        kWorktreeRebuildFailedPrefix + E.Message);
      Result := False;
    end;
  end;
end;

function TWorktreeStore.CollectGarbage(AMaxAgeMs: UInt64;
  AKinds: array of TWorktreeKind;
  out ACollected: TWorktreeEntryArray): Boolean;
var
  Entries: TWorktreeEntryArray;
  Kept: TWorktreeEntryArray;
  I, J, K: Integer;
  Now64: UInt64;
  KindMatch: Boolean;
  LockFile: IFile;
begin
  Result := False;
  SetLength(ACollected, 0);
  Now64 := WorktreeNowMs;
  if not AcquireStoreLock(LockFile) then
  begin
    LogEvent(WorktreeLogWarnText, kWorktreeEventStoreLockEx, '',
      WorktreeStoreAbortedText(kWorktreeOpGcText, WorktreeStoreLockUnavailableText));
    FLastError := WorktreeStoreLockUnavailableText;
    Exit(False);
  end;
  try
    { R900：读失败先走重建自愈（契约第 14 条）；重建也失败才 fail-closed。
      GC 是「按表删条目」的破坏性操作，重建后的表来自磁盘事实，删错风险
      不高于损坏表本身。 }
    if not LoadOrRebuildLocked(Entries) then
    begin
      LogEvent(WorktreeLogWarnText, kWorktreeEventStoreGcLoadEx, '',
        WorktreeStoreAbortedText(kWorktreeOpGcText, WorktreeRegistryUnreadableText));
      FLastError := WorktreeRegistryUnreadableText;
      Exit(False);
    end;
  SetLength(Kept, Length(Entries));
  { P8: ACollected 预分配上限 = Entries 数，填 J 指针，尾部截断 }
  SetLength(ACollected, Length(Entries));
  J := 0;
  for I := 0 to High(Entries) do
  begin
    { kind 过滤：空数组 = 所有 kind }
    KindMatch := Length(AKinds) = 0;
    for K := 0 to High(AKinds) do
      if Entries[I].WtKind = AKinds[K] then
      begin
        KindMatch := True;
        Break;
      end;
    { 过期判断：last_accessed_at + maxAge < now；未来时间戳视为未过期（防 UInt64 绕回）；
      tick 旧档祖父化：< 10^12 的戳为升级前单调 tick，下次 Touch 换新，本轮不回收 }
    if KindMatch and (Entries[I].LastAccessedAt >= WORKTREE_WALL_CLOCK_CUTOFF_MS)
      and (Entries[I].LastAccessedAt <= Now64)
      and ((Now64 - Entries[I].LastAccessedAt) > AMaxAgeMs) then
    begin
      ACollected[J] := Entries[I];
      Inc(J);
    end
    else
    begin
      Kept[I - J] := Entries[I];
    end;
  end;
  SetLength(Kept, Length(Entries) - J);
  SetLength(ACollected, J);
    Result := Save(Kept);
    if Result then
      FLastError := ''
    else
      FLastError := WorktreeStoreSaveFailedText;
  finally
    LockFile := nil;
  end;
end;

function TWorktreeStore.ScanOrphans(out AOrphans: TWorktreeEntryArray): Boolean;var
  Entries: TWorktreeEntryArray;
  I, J, K: Integer;
  Found: Boolean;
  SubDirs: TDirEntryArray;
  WtDir, MetaPath: string;
  Entry: TWorktreeEntry;
begin
  Result := False;
  SetLength(AOrphans, 0);
  { R900：读失败先走重建自愈（不落盘——本函数只读语义不变）。 }
  if not LoadOrRebuild(Entries) then
  begin
    FLastError := WorktreeRegistryUnreadableText;
    Exit(True);
  end;
  FLastError := '';
  WtDir := PathJoin([FRepoRoot, kWorktreeDotDirName, kWorktreeManagedDirName]);
  if not DirectoryExists(WtDir) then
    Exit(True);
  SubDirs := ReadDir(WtDir);
  { P8: AOrphans 预分配上限 = 目录条目数，填 J 指针，尾部截断 }
  SetLength(AOrphans, Length(SubDirs));
  J := 0;
  for I := 0 to High(SubDirs) do
  begin
    { 只看目录 }
    if not SubDirs[I].IsDir then
      Continue;
    { 跳过已在注册表的 }
    Found := False;
    for K := 0 to High(Entries) do
    begin
      if PathBase(Entries[K].Path) = SubDirs[I].Name then
      begin
        Found := True;
        Break;
      end;
    end;
    if Found then
      Continue;
    { 检查是否有 .git 文件（git worktree 标志） }
    MetaPath := PathJoin([WtDir, SubDirs[I].Name, kWorktreeGitFileName]);
    if not Exists(MetaPath) then
      Continue;
    { 构造 orphan 条目 }
    Entry.Id := SubDirs[I].Name;
    Entry.Path := PathJoin([WtDir, SubDirs[I].Name]);
    Entry.BaseRef := '';
    Entry.Materializer := kWorktreeMaterializerUnknownText;
    Entry.CreatedAt := 0;
    Entry.LastAccessedAt := 0;
    Entry.WtKind := wkUnknown;
    AOrphans[J] := Entry;
    Inc(J);
  end;
  SetLength(AOrphans, J);
  Result := True;
end;

procedure TWorktreeStore.LogEvent(const ALevel, AEvent, AId, ADetail: string);
var
  LogPath, Line, Dir, LockPath: string;
  Bldr: IJsonBuilder;
  LockFile: IFile;
  Attempt: Integer;
begin
  LogPath := PathJoin([FRepoRoot, kWorktreeDotDirName, kWorktreeLogFileName]);
  Bldr := JsonBuilder;
  Bldr.BeginObject;
  Bldr.Key(kWorktreeLogKeyTs); Bldr.UInt(WorktreeNowMs);
  Bldr.Key(kWorktreeLogKeyLevel); Bldr.Str(ALevel);
  Bldr.Key(kWorktreeLogKeyEvent); Bldr.Str(AEvent);
  Bldr.Key(kWorktreeLogKeyId); Bldr.Str(AId);
  Bldr.Key(kWorktreeLogKeyDetail); Bldr.Str(ADetail);
  Bldr.EndObject;
  Line := Bldr.ToString + #10;
  { S25 原子化：用独立 log lock 序列化 append
    真 append（core FsAppendFileText：Open+Append+Close 单次落盘），
    不再整文件 ReadFileText+WriteAtomic 读改写（随日志增长 O(n²)）
    lock 文件名 ≠ worktree 主 lock，不阻塞主操作
    P2-5 可观测重试：Line 一次构造复用（零拷贝），锁失败指数退避重试上限次，
    每次“失败且还会再试”原子计 LogRetryCount，耗尽原子计 LogDroppedCount，不再静默丢行 }
  try
    Dir := PathJoin([FRepoRoot, kWorktreeDotDirName]);
    if not DirectoryExists(Dir) then
      MkdirAll(Dir, PermDirDefault);
    LockPath := PathJoin([Dir, kWorktreeLogLockFileName]);
    LockFile := nil;
    for Attempt := 0 to WORKTREE_LOG_LOCK_MAX_RETRIES do
    begin
      try
        { fmCreate 原子建锁文件，免 Exists+Write TOCTOU }
        LockFile := OpenLocked(LockPath, [fmRead, fmWrite, fmCreate], flkExclusive);
      except
        LockFile := nil;
      end;
      if LockFile <> nil then
        Break;
      if Attempt < WORKTREE_LOG_LOCK_MAX_RETRIES then
      begin
        AtomicFetchAdd32(FLogLockRetries, 1);
        { 指数退避，免紧循环空转烧 CPU/耗 syscall }
        MsSleep(UInt64(WORKTREE_LOG_LOCK_RETRY_BASE_MS) shl Attempt);
      end;
    end;
    if LockFile = nil then
    begin
      AtomicFetchAdd32(FLogDropped, 1);
      Exit;
    end;
    try
      AppendFileText(LogPath, Line);
    finally
      LockFile := nil;
    end;
  except
    { 日志失败不阻塞主流程，但计丢行（可观测，不静默） }
    AtomicFetchAdd32(FLogDropped, 1);
  end;
end;

{ S15 meta KV：轻量键值持久化到 .code888/worktrees.meta.json
  P0-G5：meta_version 保留字段，旧文件缺省 0 兼容读（GetMeta('meta_version') → '0'）。 }
function TWorktreeStore.GetMeta(const AKey: string): string;
var
  MetaPath, Json: string;
  Doc: IJsonDocument;
  Root, V: TJsonValue;
  Ver: Int64;
begin
  Result := '';
  MetaPath := PathJoin([FRepoRoot, kWorktreeDotDirName, kWorktreeMetaFileName]);
  if not Exists(MetaPath) then
  begin
    if AKey = WORKTREE_META_VERSION_KEY then
      Result := '0';
    Exit;
  end;
  try
    Json := ReadFileText(MetaPath);
    if not TryJsonParse(Json, Doc) then
      Exit;
    Root := Doc.Root;
    if not Root.IsValid then
      Exit;
    if AKey = WORKTREE_META_VERSION_KEY then
    begin
      if not Root.IsObject then
        Exit;
      V := Root.ObjectGet(WORKTREE_META_VERSION_KEY);
      if not V.IsValid then
        Result := '0'
      else
      begin
        Ver := V.AsInt;
        if Ver < 0 then
          Ver := 0;
        Result := nextpas.core.text.conv.IntToStr(Ver);
      end;
      Exit;
    end;
    if not Root.IsObject then
      Exit;
    V := Root.ObjectGet(AKey);
    if V.IsValid then
      Result := V.AsStr.ToString;
  except
    { meta 读取失败返回空 }
  end;
end;

{ P0-G5 SetMeta 跨进程锁 + 版本 CAS（阻塞等待 + 临界区最小化）：
  获取语义：OpenLocked 即 flock(LOCK_EX)，内核阻塞排队；用户态循环仅对 EINTR 等
    瞬时失败做指数退避重试（总预算 WORKTREE_META_LOCK_MAX_WAIT_MS），不再 3 次
    重试后丢更新。锁路径被目录占用属永久失败，直接 fast-fail，免空耗预算。
  临界区最小：锁内仅 ReadFileText + 内存构建新 JSON + WriteAtomic（读-改-写原子性
    所必需）；LogEvent（自带 log 锁 + 文件 append）一律延迟到释锁后补记，免嵌套
    锁放大临界区、加剧多进程排队。 }
procedure TWorktreeStore.SetMeta(const AKey: string; const AValue: string);
var
  MetaPath, Dir, LockPath, Json, Detail: string;
  Doc: IJsonDocument;
  Root, V: TJsonValue;
  Bldr: IJsonBuilder;
  LockFile: IFile;
  N, I: UInt32;
  ExistingKey: string;
  Sv: TStringView;
  OldVer, NewVer: Int64;
  Corrupt: Boolean;
  Wrote: Boolean;
  ParseNote, SaveErr: string;
  StartMs, WaitedMs, DelayMs: UInt64;
begin
  { 保留字段守卫：版本由 CAS 递增维护，不接受外部直写 }
  if AKey = WORKTREE_META_VERSION_KEY then
  begin
    LogEvent(WorktreeLogDebugText, kWorktreeEventMetaVersionGuard, '', kWorktreeReservedKeyIgnoredText);
    Exit;
  end;
  MetaPath := PathJoin([FRepoRoot, kWorktreeDotDirName, kWorktreeMetaFileName]);
  Dir := PathJoin([FRepoRoot, kWorktreeDotDirName]);
  try
    if not DirectoryExists(Dir) then
      MkdirAll(Dir, PermDirDefault);
  except
    on E: Exception do
    begin
      LogEvent(WorktreeLogWarnText, kWorktreeEventMetaSaveEx, '', kWorktreeMetaMkdirFailedPrefix + E.Message);
      Exit;
    end;
  end;
  { 阻塞等待获取跨进程排他锁；复用日志退避基数做指数退避起点 }
  LockPath := PathJoin([Dir, WORKTREE_META_LOCK_NAME]);
  LockFile := nil;
  StartMs := GetTickCount64;
  DelayMs := UInt64(WORKTREE_LOG_LOCK_RETRY_BASE_MS);
  while LockFile = nil do
  begin
    try
      LockFile := OpenLocked(LockPath, [fmRead, fmWrite, fmCreate], flkExclusive);
    except
      LockFile := nil;
    end;
    if LockFile <> nil then
      Break;
    { 永久失败 fast-fail：目录永远无法 flock，等待无意义 }
    if DirectoryExists(LockPath) then
    begin
      LogEvent(WorktreeLogWarnText, kWorktreeEventMetaLockEx, '', kWorktreeMetaLockNotLockablePrefix + AKey);
      Exit;
    end;
    WaitedMs := GetTickCount64 - StartMs;
    if WaitedMs >= UInt64(WORKTREE_META_LOCK_MAX_WAIT_MS) then
    begin
      LogEvent(WorktreeLogWarnText, kWorktreeEventMetaLockEx, '', kWorktreeMetaLockBusyPrefix + AKey +
        kWorktreeMetaWaitedMsInfix + nextpas.core.text.conv.IntToStr(Int64(WaitedMs)));
      Exit;
    end;
    MsSleep(DelayMs);
    if DelayMs < UInt64(WORKTREE_META_LOCK_RETRY_CAP_MS) then
      DelayMs := DelayMs * 2;
  end;
  try
    try
      OldVer := 0;
      Corrupt := False;
      Wrote := False;
      ParseNote := '';
      SaveErr := '';
      Bldr := JsonBuilder(256);
      Bldr.BeginObject;
      if Exists(MetaPath) then
      begin
        try
          Json := ReadFileText(MetaPath);
          if TryJsonParse(Json, Doc) then
          begin
            Root := Doc.Root;
            if Root.IsValid and Root.IsObject then
            begin
              V := Root.ObjectGet(WORKTREE_META_VERSION_KEY);
              if V.IsValid then
                OldVer := V.AsInt;
              if OldVer < 0 then
                OldVer := 0;
              { 单遍索引拷贝（ObjectValueAt），免每键 ObjectGet 二次查找 O(n²)；
                零拷贝：Sv 视图单次 ToString，值单次 AsStr 拷贝 }
              N := Root.ObjectLen;
              for I := 0 to N - 1 do
              begin
                Sv := Root.ObjectKeyAt(I);
                ExistingKey := Sv.ToString;
                if (ExistingKey <> AKey) and (ExistingKey <> WORKTREE_META_VERSION_KEY) then
                begin
                  Bldr.Key(ExistingKey);
                  Bldr.Str(Root.ObjectValueAt(I).AsStr.ToString);
                end;
              end;
            end
            else
            begin
              { 损坏重建只记笔记，释锁后补记，不在临界区做 log 文件 IO }
              Corrupt := True;
              ParseNote := 'meta parse failed (will be rebuilt): bad root';
            end;
          end
          else
          begin
            Corrupt := True;
            ParseNote := 'meta parse failed (will be rebuilt)';
          end;
        except
          on E: Exception do
          begin
            { 损坏重建记 DEBUG：丢弃半构造 builder，版本归 0 重建 }
            Corrupt := True;
            OldVer := 0;
            Bldr := JsonBuilder(256);
            Bldr.BeginObject;
            ParseNote := 'meta parse failed (will be rebuilt): ' + E.Message;
          end;
        end;
      end;
      if Corrupt then
        OldVer := 0;
      if OldVer >= High(Int64) then
        NewVer := OldVer
      else
        NewVer := OldVer + 1;
      Bldr.Key(AKey);
      Bldr.Str(AValue);
      Bldr.Key(WORKTREE_META_VERSION_KEY);
      Bldr.Int(NewVer);
      Bldr.EndObject;
      { 临界区内仅此一次落盘：读-改-写原子性所必需（半写不可见 + 跨进程互斥） }
      WriteAtomic(MetaPath, StringToBytes(Bldr.ToString), PermDefault);
      Wrote := True;
      Detail := kWorktreeDetailKeyPrefix + AKey + kWorktreeDetailOldVerInfix +
        nextpas.core.text.conv.IntToStr(OldVer) + kWorktreeDetailNewVerInfix +
        nextpas.core.text.conv.IntToStr(NewVer);
      if Corrupt then
        Detail := Detail + kWorktreeDetailRebuiltSuffix;
    except
      on E: Exception do
      begin
        Wrote := False;
        SaveErr := E.Message;
      end;
    end;
  finally
    { 先释放跨进程锁，再做可观测 IO：临界区不再含嵌套 log 锁 + 文件 append }
    LockFile := nil;
  end;
  { 临界区外补记：META_PARSE_EX / META_CAS / META_SAVE_EX }
  if ParseNote <> '' then
    LogEvent(WorktreeLogDebugText, kWorktreeEventMetaParseEx, '', ParseNote);
  if Wrote then
    LogEvent(WorktreeLogDebugText, kWorktreeEventMetaCas, '', Detail)
  else
    LogEvent(WorktreeLogWarnText, kWorktreeEventMetaSaveEx, '', kWorktreeMetaSaveFailedPrefix + SaveErr);
end;

end.
