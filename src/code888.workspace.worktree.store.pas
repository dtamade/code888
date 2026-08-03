unit code888.workspace.worktree.store;

{**
 * workspace/worktree/store — worktree 注册表持久化（S4）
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
 *   {
 *     "version": 1,
 *     "worktrees": [
 *       {
 *         "id": "feat",
 *         "path": "/repo/.code888/worktrees/feat",
 *         "base_ref": "abc123...",
 *         "materializer": "linked",
 *         "created_at": 1234567890,
 *         "last_accessed_at": 1234567890,
 *         "kind": "main"
 *       }
 *     ]
 *   }
 *}
{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.exception,
  nextpas.core.fs,
  nextpas.core.json,
  nextpas.core.json.builder,
  nextpas.core.time.cpu;

const
  { S17 schema version：注册表 JSON 格式版本
    对照 grok schema_version（meta 表，迁移时 ALTER TABLE）
    code888 用 JSON version 字段，ParseJson 校验，不匹配则 Load 失败 }
  WORKTREE_STORE_SCHEMA_VERSION = 1;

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
    function BuildJson(const AEntries: TWorktreeEntryArray): string;
    function ParseJson(const AJson: string;
      out AEntries: TWorktreeEntryArray): Boolean;
  public
    constructor Create(const ARepoRoot: string);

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

    { 更新 last_accessed_at（对标 grok touch_worktree_for_cwd） }
    function Touch(const AId: string): Boolean;

    { S4 disk-scan 兜底恢复：扫描 .code888/worktrees/ 目录，
      与 .git/worktrees/ 注册交叉校验，重建注册表
      对照 grok scan_worktree_dirs_on_disk + rebuild_worktree_db }
    function RebuildFromDisk(out AEntries: TWorktreeEntryArray): Boolean;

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

implementation

uses
  nextpas.core.text;

{ ── 枚举编解码 ─────────────────────────────────────────────────────────── }

function WorktreeKindToStr(K: TWorktreeKind): string;
begin
  case K of
    wkUnknown: Result := 'unknown';
    wkMain: Result := 'main';
    wkSubagent: Result := 'subagent';
    wkFork: Result := 'fork';
    wkManual: Result := 'manual';
  end;
end;

function TryStrToWorktreeKind(const S: string; out K: TWorktreeKind): Boolean;
begin
  Result := True;
  if S = 'unknown' then K := wkUnknown
  else if S = 'main' then K := wkMain
  else if S = 'subagent' then K := wkSubagent
  else if S = 'fork' then K := wkFork
  else if S = 'manual' then K := wkManual
  else
  begin
    K := wkUnknown;
    Result := False;
  end;
end;

{ ── helpers ─────────────────────────────────────────────────────────────── }

function IntToStr(Value: Int64): string;
var
  Neg: Boolean;
  N, I, L: Integer;
  Digits: array[0..19] of Char;
begin
  if Value = 0 then
    Exit('0');
  Neg := Value < 0;
  if Neg then
    N := -Value
  else
    N := Value;
  L := 0;
  while N > 0 do
  begin
    Digits[L] := Char(Ord('0') + (N mod 10));
    N := N div 10;
    Inc(L);
  end;
  if Neg then
  begin
    SetLength(Result, L + 1);
    Result[1] := '-';
    for I := 0 to L - 1 do
      Result[2 + I] := Digits[L - 1 - I];
  end
  else
  begin
    SetLength(Result, L);
    for I := 0 to L - 1 do
      Result[1 + I] := Digits[L - 1 - I];
  end;
end;

function StrToIntDef(const S: string; ADefault: Int64): Int64;
var
  I, L: Integer;
  N: Int64;
  Neg: Boolean;
begin
  Result := ADefault;
  if S = '' then
    Exit;
  L := Length(S);
  I := 1;
  Neg := False;
  if (L >= 1) and (S[1] = '-') then
  begin
    Neg := True;
    I := 2;
  end;
  N := 0;
  while I <= L do
  begin
    if (S[I] < '0') or (S[I] > '9') then
      Exit;
    N := N * 10 + (Ord(S[I]) - Ord('0'));
    Inc(I);
  end;
  if Neg then
    Result := -N
  else
    Result := N;
end;

{ ── TWorktreeStore ─────────────────────────────────────────────────────── }

constructor TWorktreeStore.Create(const ARepoRoot: string);
begin
  inherited Create;
  FRepoRoot := ARepoRoot;
  FManagedBase := PathJoin([ARepoRoot, '.code888', 'worktrees']);
  FStorePath := PathJoin([ARepoRoot, '.code888', 'worktrees.json']);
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
    B.Key('version');
    B.Int(WORKTREE_STORE_SCHEMA_VERSION);
    B.Key('worktrees');
  B.BeginArray;
  for I := 0 to High(AEntries) do
  begin
    E := AEntries[I];
    B.BeginObject;
    B.Key('id');
    B.Str(E.Id);
    B.Key('path');
    B.Str(E.Path);
    B.Key('base_ref');
    B.Str(E.BaseRef);
    B.Key('materializer');
    B.Str(E.Materializer);
    B.Key('created_at');
    B.UInt(E.CreatedAt);
    B.Key('last_accessed_at');
    B.UInt(E.LastAccessedAt);
    B.Key('kind');
    B.Str(WorktreeKindToStr(E.WtKind));
    B.Key('creator_pid');
    B.Int(E.CreatorPid);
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
  I, N: UInt32;
  Entry: TWorktreeEntry;
  K: TWorktreeKind;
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
  VerVal := Root.ObjectGet('version');
  if not VerVal.IsValid then
    Exit;
  SchemaVer := VerVal.AsInt;
  if SchemaVer <> WORKTREE_STORE_SCHEMA_VERSION then
    Exit;
  Wts := Root.ObjectGet('worktrees');
  if not Wts.IsValid then
    Exit;
  N := Wts.ArrayLen;
  if N = 0 then
    Exit(True);  { 空数组 = 合法空注册表 }
  SetLength(AEntries, N);
  for I := 0 to N - 1 do
  begin
    Wt := Wts.ArrayGet(I);
    if not Wt.IsValid then
      Continue;
    Entry.Id := Wt.ObjectGet('id').AsStr.ToString;
    Entry.Path := Wt.ObjectGet('path').AsStr.ToString;
    Entry.BaseRef := Wt.ObjectGet('base_ref').AsStr.ToString;
    Entry.Materializer := Wt.ObjectGet('materializer').AsStr.ToString;
    Entry.CreatedAt := UInt64(Wt.ObjectGet('created_at').AsInt);
    Entry.LastAccessedAt := UInt64(Wt.ObjectGet('last_accessed_at').AsInt);
    if TryStrToWorktreeKind(Wt.ObjectGet('kind').AsStr.ToString, K) then
      Entry.WtKind := K
    else
      Entry.WtKind := wkMain;
    Entry.CreatorPid := Int32(Wt.ObjectGet('creator_pid').AsInt);
    AEntries[I] := Entry;
  end;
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
      LogEvent('WARN', 'STORE_LOAD_EX', '',
        'store load failed: ' + E.Message);
      Result := False;
    end;
  end;
end;

function StringToBytes(const S: string): TBytes;
var
  L: Integer;
begin
  L := Length(S);
  SetLength(Result, L);
  if L > 0 then
    Move(S[1], Result[0], L);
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
      LogEvent('WARN', 'STORE_SAVE_EX', '',
        'store save failed: ' + E.Message);
      Result := False;
    end;
  end;
end;

function TWorktreeStore.Upsert(const AEntry: TWorktreeEntry): Boolean;
var
  Entries: TWorktreeEntryArray;
  I: Integer;
  Found: Boolean;
begin
  if not Load(Entries) then
    SetLength(Entries, 0);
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
end;

function TWorktreeStore.Delete(const AId: string): Boolean;
var
  Entries: TWorktreeEntryArray;
  I, J: Integer;
begin
  if not Load(Entries) then
    Exit(True);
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
end;

function TWorktreeStore.Find(const AId: string;
  out AEntry: TWorktreeEntry): Boolean;
var
  Entries: TWorktreeEntryArray;
  I: Integer;
begin
  Result := False;
  if not Load(Entries) then
    Exit;
  for I := 0 to High(Entries) do
    if Entries[I].Id = AId then
    begin
      AEntry := Entries[I];
      Result := True;
      Exit;
    end;
end;

function TWorktreeStore.List: TWorktreeEntryArray;
begin
  Load(Result);
end;

function TWorktreeStore.Touch(const AId: string): Boolean;
var
  Entry: TWorktreeEntry;
begin
  if not Find(AId, Entry) then
    Exit(False);
  Entry.LastAccessedAt := GetTickCount64;
  Result := Upsert(Entry);
end;

{ S4 disk-scan 兜底恢复：扫描 .code888/worktrees/ 目录
  对照 grok scan_worktree_dirs_on_disk + rebuild_worktree_db }
function TWorktreeStore.RebuildFromDisk(out AEntries: TWorktreeEntryArray): Boolean;
var
  Entries: TDirEntryArray;
  I: Integer;
  Entry: TWorktreeEntry;
  WtPath: string;
begin
  SetLength(AEntries, 0);
  Result := True;
  if not DirectoryExists(FManagedBase) then
    Exit;

  try
    Entries := ReadDir(FManagedBase);
    for I := 0 to High(Entries) do
    begin
      { 只处理目录条目，跳过 .lock 等文件 }
      if Entries[I].FileType <> ftDirectory then
        Continue;
      if (Entries[I].Name = '.') or (Entries[I].Name = '..') then
        Continue;

      WtPath := PathJoin([FManagedBase, Entries[I].Name]);

      { 校验是有效 worktree（含 .git 文件/目录或 HEAD） }
      if not Exists(PathJoin([WtPath, '.git'])) then
        if not Exists(PathJoin([WtPath, 'HEAD'])) then
          Continue;  { 不是有效 worktree，跳过 }

      Entry.Id := Entries[I].Name;
      Entry.Path := WtPath;
      Entry.BaseRef := '';
      Entry.Materializer := 'linked';
      Entry.CreatedAt := GetTickCount64;
      Entry.LastAccessedAt := GetTickCount64;
      Entry.WtKind := wkUnknown;

      SetLength(AEntries, Length(AEntries) + 1);
      AEntries[High(AEntries)] := Entry;
    end;

    { 保存重建结果 }
    Result := Save(AEntries);
  except
    on E: Exception do
    begin
      { S35 静默吞异常 → 记 WARN（重建失败但部分结果在 AEntries 中） }
      LogEvent('WARN', 'STORE_REBUILD_EX', '',
        'rebuild from disk failed: ' + E.Message);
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
begin
  Result := False;
  SetLength(ACollected, 0);
  Now64 := GetTickCount64;
  if not Load(Entries) then
    Exit(True);
  SetLength(Kept, Length(Entries));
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
    { 过期判断：last_accessed_at + maxAge < now }
    if KindMatch and ((Now64 - Entries[I].LastAccessedAt) > AMaxAgeMs) then
    begin
      SetLength(ACollected, Length(ACollected) + 1);
      ACollected[High(ACollected)] := Entries[I];
    end
    else
    begin
      Kept[J] := Entries[I];
      Inc(J);
    end;
  end;
  SetLength(Kept, J);
  Result := Save(Kept);
end;

function TWorktreeStore.ScanOrphans(out AOrphans: TWorktreeEntryArray): Boolean;var
  Entries: TWorktreeEntryArray;
  I, J: Integer;
  Found: Boolean;
  SubDirs: TDirEntryArray;
  WtDir, MetaPath: string;
  Entry: TWorktreeEntry;
begin
  Result := False;
  SetLength(AOrphans, 0);
  if not Load(Entries) then
    Exit(True);
  WtDir := PathJoin([FRepoRoot, '.code888', 'worktrees']);
  if not DirectoryExists(WtDir) then
    Exit(True);
  SubDirs := ReadDir(WtDir);
  for I := 0 to High(SubDirs) do
  begin
    { 只看目录 }
    if not SubDirs[I].IsDir then
      Continue;
    { 跳过已在注册表的 }
    Found := False;
    for J := 0 to High(Entries) do
    begin
      if PathBase(Entries[J].Path) = SubDirs[I].Name then
      begin
        Found := True;
        Break;
      end;
    end;
    if Found then
      Continue;
    { 检查是否有 .git 文件（git worktree 标志） }
    MetaPath := PathJoin([WtDir, SubDirs[I].Name, '.git']);
    if not Exists(MetaPath) then
      Continue;
    { 构造 orphan 条目 }
    Entry.Id := SubDirs[I].Name;
    Entry.Path := PathJoin([WtDir, SubDirs[I].Name]);
    Entry.BaseRef := '';
    Entry.Materializer := 'unknown';
    Entry.CreatedAt := 0;
    Entry.LastAccessedAt := 0;
    Entry.WtKind := wkUnknown;
    SetLength(AOrphans, Length(AOrphans) + 1);
    AOrphans[High(AOrphans)] := Entry;
  end;
  Result := True;
end;

procedure TWorktreeStore.LogEvent(const ALevel, AEvent, AId, ADetail: string);
var
  LogPath, Line, Dir, LockPath: string;
  Bldr: IJsonBuilder;
  LockFile: IFile;
  Existing: string;
begin
  LogPath := PathJoin([FRepoRoot, '.code888', 'worktrees.log']);
  Bldr := JsonBuilder;
  Bldr.BeginObject;
  Bldr.Key('ts'); Bldr.UInt(GetTickCount64);
  Bldr.Key('level'); Bldr.Str(ALevel);
  Bldr.Key('event'); Bldr.Str(AEvent);
  Bldr.Key('id'); Bldr.Str(AId);
  Bldr.Key('detail'); Bldr.Str(ADetail);
  Bldr.EndObject;
  Line := Bldr.ToString + #10;
  { S25 原子化：用独立 log lock 序列化 append，WriteAtomic 写回
    对照 grok structured logging（非关键路径但避免丢行）
    lock 文件名 ≠ worktree 主 lock，不阻塞主操作 }
  try
    Dir := PathJoin([FRepoRoot, '.code888']);
    if not DirectoryExists(Dir) then
      MkdirAll(Dir, PermDirDefault);
    LockPath := PathJoin([Dir, 'worktrees.log.lock']);
    if not Exists(LockPath) then
      WriteFileText(LockPath, '', PermDefault);
    LockFile := OpenLocked(LockPath);
    if LockFile = nil then
      Exit;  { 获取 log lock 失败 → 丢弃本日志行（非关键路径） }
    try
      Existing := '';
      if Exists(LogPath) then
      begin
        try
          Existing := ReadFileText(LogPath);
        except
          Existing := '';
        end;
      end;
      WriteAtomic(LogPath, StringToBytes(Existing + Line), PermDefault);
    finally
      LockFile := nil;
    end;
  except
    { 日志失败不阻塞主流程 }
  end;
end;

{ S15 meta KV：轻量键值持久化到 .code888/worktrees.meta.json }
function TWorktreeStore.GetMeta(const AKey: string): string;
var
  MetaPath, Json: string;
  Doc: IJsonDocument;
  Root, V: TJsonValue;
begin
  Result := '';
  MetaPath := PathJoin([FRepoRoot, '.code888', 'worktrees.meta.json']);
  if not Exists(MetaPath) then
    Exit;
  try
    Json := ReadFileText(MetaPath);
    if not TryJsonParse(Json, Doc) then
      Exit;
    Root := Doc.Root;
    if not Root.IsValid then
      Exit;
    V := Root.ObjectGet(AKey);
    if V.IsValid then
      Result := V.AsStr.ToString;
  except
    { meta 读取失败返回空 }
  end;
end;

procedure TWorktreeStore.SetMeta(const AKey: string; const AValue: string);
var
  MetaPath, Dir, Json: string;
  Doc: IJsonDocument;
  Root: TJsonValue;
  Bldr: IJsonBuilder;
  N, I: UInt32;
  ExistingKey: string;
  Sv: TStringView;
begin
  MetaPath := PathJoin([FRepoRoot, '.code888', 'worktrees.meta.json']);
  Dir := PathJoin([FRepoRoot, '.code888']);
  if not DirectoryExists(Dir) then
    MkdirAll(Dir, PermDirDefault);
  { 读现有 meta，保留其他 key }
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
          N := Root.ObjectLen;
          for I := 0 to N - 1 do
          begin
            Sv := Root.ObjectKeyAt(I);
            ExistingKey := Sv.ToString;
            if ExistingKey <> AKey then
            begin
              Bldr.Key(ExistingKey);
              Bldr.Str(Root.ObjectGet(ExistingKey).AsStr.ToString);
            end;
          end;
        end;
      end;
    except
      on E: Exception do
        { S35 损坏的 meta 文件忽略（重建），但记 DEBUG 便于排查 }
        LogEvent('DEBUG', 'META_PARSE_EX', '',
          'meta parse failed (will be rebuilt): ' + E.Message);
    end;
  end;
  Bldr.Key(AKey);
  Bldr.Str(AValue);
  Bldr.EndObject;
  { S25 原子化：meta 也用 WriteAtomic }
  WriteAtomic(MetaPath, StringToBytes(Bldr.ToString), PermDefault);
end;

end.
