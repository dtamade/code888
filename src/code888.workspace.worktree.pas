unit code888.workspace.worktree;

{**
 * workspace/worktree — worktree lifecycle 实际 IO（D12/D13/D14/D26）
 *
 * 实现 IWorktreeLifecycle 接口，对接 nextpas.core.git 的 IGitWorktreeExt。
 *
 * 三仓对照强化项（S1-S6）：
 *   S1 安全防护：路径遍历 + symlink 边界检查（托管目录逃逸防护）
 *      — 对照 opencode FSUtil.contains / grok dunce::canonicalize
 *      — 超越：托管目录在仓库内（.code888/），爆炸半径天然受限
 *   S2 跨进程 advisory lock：.code888/worktrees/.lock flock
 *      — 三仓全缺（codex 无 worktree；opencode 仅进程内 KeyedMutex；grok 明确注释 NOT cross-process）
 *      — 超越：用 nextpas.core.fs OpenLocked 实现真正的跨进程安全
 *   S3 结构化错误：TWorktreeOpFailed(op/error/recovery枚举/conflict[])
 *      — 对照 codex 字符串错误 / opencode forceRequired 标志 / grok FileConflict
 *      — 超越：recovery 枚举可直接驱动父编排层交互工作流
 *   S5 Remove 三级降级：libgit2 prune → 强制删目录 → git CLI --force 兜底 + orphan 扫描
 *      — 对照 opencode git worktree remove --force / grok btrfs subvolume delete + fallback
 *   S6 碰撞解析增强：超阈值用 name-<uuid8>（grok auto_label 思路）+ lock 内 double-check
 *      — 对照 opencode max 10 / grok label-N + auto_label fallback
 *
 * 托管目录约定（D14）：<repo_root>/.code888/worktrees/<name>/
 * materializer（D14）：linked（git worktree add）/ copy / cow / auto
 *   - auto = linked 优先；copy/cow 已实现（S12）
 *}
{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.async.cancellation,
  nextpas.core.base,
  nextpas.core.exception,
  nextpas.core.fs,
  nextpas.core.git,
  nextpas.core.time.cpu,
  code888.workspace.core,
  code888.workspace.permission,
  code888.workspace.worktree.guard,
  code888.workspace.worktree.store,
  code888.workspace.worktree.util;

const
  { R831 文面单源：worktree op 标签（TWorktreeOpFailed.Op / MakeFailed / CheckCancelled 共用）
    消费方：本单元 Create/Remove/Apply/Adopt/Snapshot/Rehydrate 失败路径（~80 处字面量收敛）
    测试双保险：tests/workspace/test_worktree.lpr 钉全文 + 真实失败腿 Op 归属 }
  kWorktreeOpCreateWorktree = 'CreateWorktree';
  kWorktreeOpRemoveWorktree = 'RemoveWorktree';
  kWorktreeOpApply = 'Apply';
  kWorktreeOpAdoptOrphan = 'AdoptOrphan';
  kWorktreeOpSnapshotWorktree = 'SnapshotWorktree';
  kWorktreeOpRehydrateFromSnapshot = 'RehydrateFromSnapshot';

type
  { S30 接口面扩展 II：lifecycle 扩展接口（cancel/subagent/adopt/snapshot）
    对照 grok WorktreeLifecycle trait 全方法集
    IWorktreeLifecycle（核心 3 件套）保持精简
    IWorktreeRegistry（GC/查询/refresh）独立管理面
    IWorktreeLifecycleExt（cancel/subagent/adopt/snapshot）能力扩展
    上层按需 Supports() 检测注入 }
  IWorktreeLifecycleExt = interface
    ['{A3C5E7F9-2B4D-4F8A-9C6E-1D2E3A4B5C7E}']
    { S7 注入取消令牌（nil = 不可取消） }
    procedure SetCancelToken(const AToken: IAsyncCancellationToken);
    { S13 池化：子代理 worktree（不抢占主 active） }
    function CreateSubagentWorktree(const AName, ARef, AMaterializer: string;
      out AId, APath, ABaseRef: string;
      out AFailed: TWorktreeOpFailed): Boolean;
    { S21 池化 adopt：orphan → 注册到 store }
    function AdoptOrphan(const AId: string;
      out AFailed: TWorktreeOpFailed): Boolean;
    { S22 快照 }
    function SnapshotWorktree(const AId: string;
      out AFailed: TWorktreeOpFailed): Boolean;
    { S22 复原 }
    function RehydrateFromSnapshot(const AId: string;
      out AFailed: TWorktreeOpFailed): Boolean;
    { S20 ENOSPC 检测 }
    function IsEnospcError(const AMsg: string): Boolean;
    { S20 磁盘空间检查 }
    function DiskFreeBytes(const APath: string): Int64;
    { S19 stale git worktree prune }
    function PruneStaleGitWorktrees: Integer;
    { 状态查询 }
    function GetActiveName: string;
    function GetActivePath: string;
  end;

  { worktree lifecycle 实现：对接 IGitWorktreeExt
    S17：实现 IWorktreeLifecycle（核心三件套）+ IWorktreeRegistry（管理面）
    S30：+ IWorktreeLifecycleExt（能力扩展）
    重构（SRP）：Registry / Ext 逻辑下沉至受托实现，Lifecycle 仅保留核心三件套 + 共享基础设施 }
  TWorktreeLifecycle = class; // forward

  TWorktreeRegistryImpl = class(TInterfacedObject, IWorktreeRegistry)
  private
    FOwner: TWorktreeLifecycle;
  public
    constructor Create(AOwner: TWorktreeLifecycle);
    function ListWorktrees: TWorktreeEntryArray;
    function FindWorktree(const AId: string; out AEntry: TWorktreeEntry): Boolean;
    function CollectGarbage(AMaxAgeMs: UInt64;
      AKinds: array of TWorktreeKind;
      out ACollected: TWorktreeEntryArray): Boolean;
    function CollectGarbageEx(ADefaultMaxAgeMs: UInt64;
      const AMaxAgeByKind: TKindMaxAgeArray;
      ASkipKinds: array of TWorktreeKind;
      out ACollected: TWorktreeEntryArray): Boolean;
    function MaybeAutoGc(AMaxAgeMs: UInt64; AThrottleMs: UInt64;
      AKinds: array of TWorktreeKind;
      out ACollected: TWorktreeEntryArray): Boolean;
    function RefreshOnBoot(out AResult: TRefreshResult): Boolean;
  end;

  TWorktreeExtImpl = class(TInterfacedObject, IWorktreeLifecycleExt)
  private
    FOwner: TWorktreeLifecycle;
  public
    constructor Create(AOwner: TWorktreeLifecycle);
    procedure SetCancelToken(const AToken: IAsyncCancellationToken);
    function CreateSubagentWorktree(const AName, ARef, AMaterializer: string;
      out AId, APath, ABaseRef: string;
      out AFailed: TWorktreeOpFailed): Boolean;
    function AdoptOrphan(const AId: string;
      out AFailed: TWorktreeOpFailed): Boolean;
    function SnapshotWorktree(const AId: string;
      out AFailed: TWorktreeOpFailed): Boolean;
    function RehydrateFromSnapshot(const AId: string;
      out AFailed: TWorktreeOpFailed): Boolean;
    function IsEnospcError(const AMsg: string): Boolean;
    function DiskFreeBytes(const APath: string): Int64;
    function PruneStaleGitWorktrees: Integer;
    function GetActiveName: string;
    function GetActivePath: string;
  end;

  TWorktreeLifecycle = class(TInterfacedObject,
    IWorktreeLifecycle, IWorktreeRegistry, IWorktreeLifecycleExt)
  private
    FRepo: IGitRepository;
    FWtExt: IGitWorktreeExt;
    FRepoRoot: string;
    FManagedBase: string;
    FLockPath: string;
    FActiveName: string;
    FActivePath: string;
    FActiveBaseRef: string;
    FStore: TWorktreeStore;
    FCancelToken: IAsyncCancellationToken;
    FRegImpl: IWorktreeRegistry;
    FExtImpl: IWorktreeLifecycleExt;
    function EnsureManagedBase: string;
    function RepoRootForGuard: string; inline;
    function IsPathInManagedBase(const APath: string): Boolean; inline;
    function AcquireLock(out ALockFile: IFile): Boolean;
    function CheckCancelled(const AOp: string;
      out AFailed: TWorktreeOpFailed): Boolean;
    procedure CleanupAfterCancel(const AId, APath: string);
    function MakeFailed(const AOp, AError: string;
      ARecovery: TWorktreeRecovery = code888.workspace.core.recNone): TWorktreeOpFailed;
    function ResolveName(const AName: string): string;
    function MaterializeLinked(const AName, ARef: string;
      out APath, ABaseRef: string;
      out AFailed: TWorktreeOpFailed): Boolean;
    function MaterializeCopy(const AName, ARef: string;
      out APath, ABaseRef: string;
      out AFailed: TWorktreeOpFailed): Boolean;
    function MaterializeCow(const AName, ARef: string;
      out APath, ABaseRef: string;
      out AFailed: TWorktreeOpFailed): Boolean;
    function RemoveWithLibgit2(const AId: string): Boolean;
    { H9：不取锁的删除体（GC 已持锁，二次 flock 会自死锁）。 }
    function RemoveWorktreeLocked(const AId: string;
      out AFailed: TWorktreeOpFailed): Boolean;
    function RemoveWithForceRm(const APath: string): Boolean;
    function RemoveWithGitForce(const AId: string): Boolean;
  public
    constructor Create(const ARepo: IGitRepository; const ARepoRoot: string);
    destructor Destroy; override;
    function CreateWorktree(const AName, ARef, AMaterializer: string;
      out AId, APath, ABaseRef: string;
      out AFailed: TWorktreeOpFailed): Boolean;
    function RemoveWorktree(const AId: string;
      out AFailed: TWorktreeOpFailed): Boolean;
    function Apply(AMode: TApplyMode;
      out AFailed: TWorktreeOpFailed): Boolean;
    { B172: 跨进程绑定——新鲜实例的 active 为空（create 的进程内副作用带不出
      进程），从注册表恢复指定 id 的 active（CLI `worktree apply <id>` 前置）。
      未知 id → False（调用方 fail-closed，与 remove 的未知幂等不同：绑定
      不存在的东西成功即误报）。 }
    function BindWorktree(const AId: string;
      out AFailed: TWorktreeOpFailed): Boolean;
    procedure SetCancelToken(const AToken: IAsyncCancellationToken);
    function CreateSubagentWorktree(const AName, ARef, AMaterializer: string;
      out AId, APath, ABaseRef: string;
      out AFailed: TWorktreeOpFailed): Boolean;
    function ListWorktrees: TWorktreeEntryArray;
    function FindWorktree(const AId: string; out AEntry: TWorktreeEntry): Boolean;
    function CollectGarbage(AMaxAgeMs: UInt64;
      AKinds: array of TWorktreeKind;
      out ACollected: TWorktreeEntryArray): Boolean;
    function CollectGarbageEx(ADefaultMaxAgeMs: UInt64;
      const AMaxAgeByKind: TKindMaxAgeArray;
      ASkipKinds: array of TWorktreeKind;
      out ACollected: TWorktreeEntryArray): Boolean;
    function MaybeAutoGc(AMaxAgeMs: UInt64; AThrottleMs: UInt64;
      AKinds: array of TWorktreeKind;
      out ACollected: TWorktreeEntryArray): Boolean;
    function RefreshOnBoot(out AResult: TRefreshResult): Boolean;
    function AdoptOrphan(const AId: string;
      out AFailed: TWorktreeOpFailed): Boolean;
    function SnapshotWorktree(const AId: string;
      out AFailed: TWorktreeOpFailed): Boolean;
    function RehydrateFromSnapshot(const AId: string;
      out AFailed: TWorktreeOpFailed): Boolean;
    function IsEnospcError(const AMsg: string): Boolean;
    function DiskFreeBytes(const APath: string): Int64;
    function DoThreeWayMerge(const AFiles, ABaseRef, AWtPath: string;
      out AFailed: TWorktreeOpFailed): Boolean;
    function GetActiveName: string;
    function GetActivePath: string;
    function PruneStaleGitWorktrees: Integer;
    property ActiveName: string read FActiveName;
    property ActivePath: string read FActivePath;
  end;

implementation

uses
  nextpas.core.git.base,
  nextpas.core.git.intf,
  nextpas.core.git.libgit2.backend,
  nextpas.core.json,
  nextpas.core.json.value,
  nextpas.core.json.builder,
  nextpas.core.process,
  nextpas.core.text,
  nextpas.core.text.conv,
  nextpas.core.time.base,
  code888.version;

{ git CLI 统一超时入口（T7：全部兜底经此，15s 熔断；与 copy/cow/remove 同款单点） }
function GitRunIn(const AExe: string; const AArgs: array of string;
  const ADir: string): TProcessOutput;
begin
  Result := RunInTimeout(AExe, AArgs, ADir,
    TDuration.FromMilliseconds(CODE888_GIT_CLI_TIMEOUT_MS));
end;

{ ── TWorktreeLifecycle ─────────────────────────────────────────────────── }

constructor TWorktreeLifecycle.Create(const ARepo: IGitRepository;
  const ARepoRoot: string);
begin
  inherited Create;
  FRepo := ARepo;
  FRepoRoot := ARepoRoot;
  FManagedBase := '';
  FLockPath := '';
  FActiveName := '';
  FActivePath := '';
  FActiveBaseRef := '';
  FStore := TWorktreeStore.Create(ARepoRoot);
  try
    FWtExt := FRepo as IGitWorktreeExt;
  except
    FWtExt := nil;
  end;
  FRegImpl := TWorktreeRegistryImpl.Create(Self);
  FExtImpl := TWorktreeExtImpl.Create(Self);
end;

destructor TWorktreeLifecycle.Destroy;
begin
  FRegImpl := nil;
  FExtImpl := nil;
  FStore.Free;
  inherited Destroy;
end;

{ ── 受托实现 ─────────────────────────────────────────────────────────── }

constructor TWorktreeRegistryImpl.Create(AOwner: TWorktreeLifecycle);
begin
  inherited Create;
  FOwner := AOwner;
end;

constructor TWorktreeExtImpl.Create(AOwner: TWorktreeLifecycle);
begin
  inherited Create;
  FOwner := AOwner;
end;

{ S7 CancelToken：注入取消令牌 }
procedure TWorktreeLifecycle.SetCancelToken(const AToken: IAsyncCancellationToken);
begin
  FCancelToken := AToken;
end;

{ ── TWorktreeRegistryImpl（GC/查询/对账）─────────────────────────────── }

function TWorktreeRegistryImpl.ListWorktrees: TWorktreeEntryArray;
begin
  if (FOwner <> nil) and (FOwner.FStore <> nil) then
    Result := FOwner.FStore.List
  else
    SetLength(Result, 0);
end;

function TWorktreeRegistryImpl.FindWorktree(const AId: string;
  out AEntry: TWorktreeEntry): Boolean;
begin
  if (FOwner <> nil) and (FOwner.FStore <> nil) then
    Result := FOwner.FStore.Find(AId, AEntry)
  else
  begin
    AEntry := Default(TWorktreeEntry);
    Result := False;
  end;
end;

function TWorktreeRegistryImpl.CollectGarbage(AMaxAgeMs: UInt64;
  AKinds: array of TWorktreeKind;
  out ACollected: TWorktreeEntryArray): Boolean;
var
  All, Expired: TWorktreeEntryArray;
  Failed: TWorktreeOpFailed;
  Cwds: TStringArray;
  ScanOk: Boolean;
  I, J, K: Integer;
  LockFile: IFile;
  Now64: UInt64;
  KindMatch: Boolean;
  Guarded: Boolean;
begin
  Result := False;
  SetLength(ACollected, 0);
  if (FOwner = nil) or (FOwner.FStore = nil) then Exit;
  FOwner.FStore.LogEvent('INFO', 'GC_START', '',
    'maxAge=' + nextpas.core.text.IntToStr(Int64(AMaxAgeMs)) +
    ' kinds=' + IntToStr(Length(AKinds)));
  if not FOwner.AcquireLock(LockFile) then
  begin
    FOwner.FStore.LogEvent('ERROR', 'GC_ERROR', '', 'failed to acquire lock');
    Exit;
  end;
  try
    All := FOwner.FStore.List;
    { D1 补刀：与 store 落盘同源 wall-clock（tick Now 会让 wall 戳永不过期） }
    Now64 := code888.workspace.worktree.store.WorktreeNowMs;
    SetLength(Expired, Length(All));
    K := 0;
    for I := 0 to High(All) do
    begin
      KindMatch := Length(AKinds) = 0;
      for J := 0 to High(AKinds) do
        if All[I].WtKind = AKinds[J] then begin KindMatch := True; Break; end;
      { D1 补刀：tick 旧档祖父化（< 10^12 不回收，下次 Touch 换新戳） }
      if KindMatch and (All[I].LastAccessedAt >= code888.workspace.worktree.store.WORKTREE_WALL_CLOCK_CUTOFF_MS)
        and (All[I].LastAccessedAt <= Now64) and ((Now64 - All[I].LastAccessedAt) > AMaxAgeMs) then
      begin Expired[K] := All[I]; Inc(K); end;
    end;
    SetLength(Expired, K);
    ScanOk := ScanProcCwds(Cwds);
    J := 0;
    for I := 0 to High(Expired) do
    begin
      Guarded := False;
      if Expired[I].CreatorPid > 0 then
        if IsProcessAlive(Expired[I].CreatorPid) then Guarded := True;
      if not Guarded then
      begin
        if ScanOk and IsWorktreePathInCwds(Cwds, Expired[I].Path) then Guarded := True;
        if not ScanOk then Guarded := True;
      end;
      if not Guarded then begin Expired[J] := Expired[I]; Inc(J); end;
    end;
    SetLength(Expired, J);
    SetLength(ACollected, Length(Expired));
    J := 0;
    for I := 0 to High(Expired) do
      { H9：GC 已持锁 ⇒ 走不取锁实现体（旧调用二次 flock 自死锁）。 }
      if FOwner.RemoveWorktreeLocked(Expired[I].Id, Failed) then
      begin ACollected[J] := Expired[I]; Inc(J); end;
    SetLength(ACollected, J);
    Result := True;
    FOwner.FStore.LogEvent('INFO', 'GC_OK', '',
      'expired=' + IntToStr(Length(Expired)) +
      ' collected=' + IntToStr(Length(ACollected)));
  finally
    LockFile := nil;
  end;
end;

function TWorktreeRegistryImpl.CollectGarbageEx(ADefaultMaxAgeMs: UInt64;
  const AMaxAgeByKind: TKindMaxAgeArray;
  ASkipKinds: array of TWorktreeKind;
  out ACollected: TWorktreeEntryArray): Boolean;
var
  All, Expired: TWorktreeEntryArray;
  Failed: TWorktreeOpFailed;
  I, J, K: Integer;
  LockFile: IFile;
  Now64: UInt64;
  EffectiveAge: UInt64;
  NeverExpire, Skip, Guarded: Boolean;
  Cwds: TStringArray;
  ScanOk: Boolean;
begin
  Result := False;
  SetLength(ACollected, 0);
  if (FOwner = nil) or (FOwner.FStore = nil) then Exit;
  if not FOwner.AcquireLock(LockFile) then Exit;
  try
    All := FOwner.FStore.List;
    { D1 补刀：与 store 落盘同源 wall-clock（tick Now 会让 wall 戳永不过期） }
    Now64 := code888.workspace.worktree.store.WorktreeNowMs;
    SetLength(Expired, Length(All));
    K := 0;
    for I := 0 to High(All) do
    begin
      Skip := False;
      for J := 0 to High(ASkipKinds) do
        if All[I].WtKind = ASkipKinds[J] then begin Skip := True; Break; end;
      if Skip then Continue;
      NeverExpire := False;
      EffectiveAge := ADefaultMaxAgeMs;
      for J := 0 to High(AMaxAgeByKind) do
        if AMaxAgeByKind[J].Kind = All[I].WtKind then
        begin
          if AMaxAgeByKind[J].NeverExpire then NeverExpire := True
          else EffectiveAge := AMaxAgeByKind[J].MaxAgeMs;
          Break;
        end;
      if NeverExpire then Continue;
      { D1 补刀：tick 旧档祖父化（< 10^12 不回收，下次 Touch 换新戳） }
      if (All[I].LastAccessedAt >= code888.workspace.worktree.store.WORKTREE_WALL_CLOCK_CUTOFF_MS)
        and (All[I].LastAccessedAt <= Now64) and ((Now64 - All[I].LastAccessedAt) > EffectiveAge) then
      begin Expired[K] := All[I]; Inc(K); end;
    end;
    SetLength(Expired, K);
    ScanOk := ScanProcCwds(Cwds);
    J := 0;
    for I := 0 to High(Expired) do
    begin
      Guarded := False;
      if Expired[I].CreatorPid > 0 then
        if IsProcessAlive(Expired[I].CreatorPid) then Guarded := True;
      if not Guarded then
      begin
        if ScanOk and IsWorktreePathInCwds(Cwds, Expired[I].Path) then Guarded := True;
        if not ScanOk then Guarded := True;
      end;
      if not Guarded then begin Expired[J] := Expired[I]; Inc(J); end;
    end;
    SetLength(Expired, J);
    SetLength(ACollected, Length(Expired));
    J := 0;
    for I := 0 to High(Expired) do
      { H9：GC 已持锁 ⇒ 走不取锁实现体（旧调用二次 flock 自死锁）。 }
      if FOwner.RemoveWorktreeLocked(Expired[I].Id, Failed) then
      begin ACollected[J] := Expired[I]; Inc(J); end;
    SetLength(ACollected, J);
    Result := True;
  finally
    LockFile := nil;
  end;
end;

function TWorktreeRegistryImpl.MaybeAutoGc(AMaxAgeMs: UInt64; AThrottleMs: UInt64;
  AKinds: array of TWorktreeKind;
  out ACollected: TWorktreeEntryArray): Boolean;
var
  LastStr: string;
  Last64, Now64: UInt64;
begin
  Result := False;
  SetLength(ACollected, 0);
  if (FOwner = nil) or (FOwner.FStore = nil) then Exit;
  Now64 := GetTickCount64;
  if AThrottleMs > 0 then
  begin
    LastStr := FOwner.FStore.GetMeta('last_auto_gc_at');
    if Length(LastStr) > 0 then
    begin
      Last64 := UInt64(StrToInt64Def(LastStr, -1));
      if (Last64 <> UInt64(-1)) and (Last64 <= Now64) and
         ((Now64 - Last64) < AThrottleMs) then Exit;
    end;
  end;
  if not CollectGarbage(AMaxAgeMs, AKinds, ACollected) then Exit;
  FOwner.FStore.SetMeta('last_auto_gc_at', nextpas.core.text.IntToStr(Int64(Now64)));
  FOwner.FStore.LogEvent('INFO', 'AUTO_GC', '',
    'collected=' + IntToStr(Length(ACollected)) + ' throttle_ms=' + nextpas.core.text.IntToStr(Int64(AThrottleMs)));
  Result := True;
end;

function TWorktreeRegistryImpl.RefreshOnBoot(out AResult: TRefreshResult): Boolean;
var
  Registered, Kept: TWorktreeEntryArray;
  Orphans: TWorktreeEntryArray;
  I, J, K: Integer;
  LockFile: IFile;
  StoreLock: IFile;
  WtPath: string;
begin
  Result := False;
  AResult := Default(TRefreshResult);
  if (FOwner = nil) or (FOwner.FStore = nil) then Exit;
  FOwner.FStore.LogEvent('INFO', 'REFRESH_START', '', '');
  if not FOwner.AcquireLock(LockFile) then
  begin
    FOwner.FStore.LogEvent('ERROR', 'REFRESH_ERROR', '', 'failed to acquire lock');
    Exit;
  end;
  try
    { D1 补刀：List→过滤→Save 持 store 锁（lifecycle 锁内层再取 store 锁，
      锁序 lifecycle→store，与 RemoveWorktree/Delete 路径一致，不反序） }
    if not FOwner.FStore.LockStore(StoreLock) then
    begin
      FOwner.FStore.LogEvent('ERROR', 'REFRESH_ERROR', '', 'failed to acquire store lock');
      Exit;
    end;
    try
      Registered := FOwner.FStore.List;
      AResult.TotalBefore := Length(Registered);
      SetLength(Kept, Length(Registered));
      SetLength(AResult.StaleEntries, Length(Registered));
      J := 0; K := 0;
      for I := 0 to High(Registered) do
      begin
        WtPath := Registered[I].Path;
        if (WtPath <> '') and DirectoryExists(WtPath) then
        begin Kept[J] := Registered[I]; Inc(J); end
        else begin AResult.StaleEntries[K] := Registered[I]; Inc(K); end;
      end;
      SetLength(Kept, J);
      SetLength(AResult.StaleEntries, K);
      FOwner.FStore.Save(Kept);
    finally
      StoreLock := nil;
    end;
    FOwner.FStore.ScanOrphans(Orphans);
    AResult.OrphanEntries := Orphans;
    AResult.PrunedGit := FOwner.PruneStaleGitWorktrees;
    if AResult.PrunedGit < 0 then AResult.PrunedGit := 0;
    AResult.TotalAfter := J;
    FOwner.FStore.LogEvent('INFO', 'REFRESH_OK', '',
      'before=' + IntToStr(AResult.TotalBefore) +
      ' stale=' + IntToStr(Length(AResult.StaleEntries)) +
      ' orphan=' + IntToStr(Length(AResult.OrphanEntries)) +
      ' pruned_git=' + IntToStr(AResult.PrunedGit) +
      ' after=' + IntToStr(AResult.TotalAfter));
    Result := True;
  finally
    LockFile := nil;
  end;
end;

{ ── TWorktreeExtImpl（扩展能力）───────────────────────────────────────── }

procedure TWorktreeExtImpl.SetCancelToken(const AToken: IAsyncCancellationToken);
begin
  if FOwner <> nil then FOwner.FCancelToken := AToken;
end;

function TWorktreeExtImpl.CreateSubagentWorktree(const AName, ARef,
  AMaterializer: string; out AId, APath, ABaseRef: string;
  out AFailed: TWorktreeOpFailed): Boolean;
var
  SavedName, SavedPath, SavedBaseRef: string;
  Entry: TWorktreeEntry;
begin
  Result := False;
  if FOwner = nil then Exit;
  SavedName := FOwner.FActiveName;
  SavedPath := FOwner.FActivePath;
  SavedBaseRef := FOwner.FActiveBaseRef;
  Result := FOwner.CreateWorktree(AName, ARef, AMaterializer, AId, APath, ABaseRef, AFailed);
  if not Result then Exit;
  FOwner.FActiveName := SavedName;
  FOwner.FActivePath := SavedPath;
  FOwner.FActiveBaseRef := SavedBaseRef;
  if FOwner.FStore <> nil then
  begin
    Entry.Id := AId;
    if FOwner.FStore.Find(AId, Entry) then
    begin
      Entry.WtKind := wkSubagent;
      if not FOwner.FStore.Upsert(Entry) then
        FOwner.FStore.LogEvent('WARN', 'STORE_UPSERT_FAILED', AId, 'subagent kind update');
    end;
  end;
end;

function TWorktreeExtImpl.AdoptOrphan(const AId: string;
  out AFailed: TWorktreeOpFailed): Boolean;
var
  WtPath: string;
  Entry: TWorktreeEntry;
  Existing: TWorktreeEntry;
  LockFile: IFile;
  BaseRef: string;
begin
  Result := False;
  AFailed := Default(TWorktreeOpFailed);
  if (FOwner = nil) or (FOwner.FStore = nil) then
  begin
    AFailed := FOwner.MakeFailed(kWorktreeOpAdoptOrphan, 'store not available', recNone);
    Exit;
  end;
  if AId = '' then
  begin
    AFailed := FOwner.MakeFailed(kWorktreeOpAdoptOrphan, 'orphan id required', recNone);
    Exit;
  end;
  FOwner.FStore.LogEvent('INFO', 'ADOPT_START', AId, '');
  WtPath := PathJoin([FOwner.EnsureManagedBase, AId]);
  if not FOwner.IsPathInManagedBase(WtPath) then
  begin
    AFailed := FOwner.MakeFailed(kWorktreeOpAdoptOrphan,
      'orphan path escapes managed directory: ' + WtPath, recCheckPermissions);
    FOwner.FStore.LogEvent('ERROR', 'ADOPT_ERROR', AId, AFailed.Error);
    Exit;
  end;
  if not DirectoryExists(WtPath) then
  begin
    AFailed := FOwner.MakeFailed(kWorktreeOpAdoptOrphan, 'orphan directory not found: ' + WtPath, recNone);
    FOwner.FStore.LogEvent('ERROR', 'ADOPT_ERROR', AId, AFailed.Error);
    Exit;
  end;
  if FOwner.FStore.Find(AId, Existing) then
  begin
    Result := True;
    FOwner.FStore.LogEvent('INFO', 'ADOPT_SKIP', AId, 'already registered');
    Exit;
  end;
  if not FOwner.AcquireLock(LockFile) then
  begin
    AFailed := FOwner.MakeFailed(kWorktreeOpAdoptOrphan, 'failed to acquire lock', recRetryWithForce);
    FOwner.FStore.LogEvent('ERROR', 'ADOPT_ERROR', AId, AFailed.Error);
    Exit;
  end;
  try
    BaseRef := '';
    try BaseRef := FOwner.FRepo.HeadCommit.OIDString; except BaseRef := ''; end;
    Entry.Id := AId;
    Entry.Path := WtPath;
    Entry.BaseRef := BaseRef;
    Entry.Materializer := 'linked';
    Entry.CreatedAt := GetTickCount64;
    Entry.LastAccessedAt := GetTickCount64;
    Entry.WtKind := wkUnknown;
    Entry.CreatorPid := 0;
    if not FOwner.FStore.Upsert(Entry) then
    begin
      AFailed := FOwner.MakeFailed(kWorktreeOpAdoptOrphan, 'store upsert failed for ' + AId, recRetryWithForce);
      FOwner.FStore.LogEvent('ERROR', 'ADOPT_ERROR', AId, AFailed.Error);
      Exit;
    end;
    Result := True;
    FOwner.FStore.LogEvent('INFO', 'ADOPT_OK', AId, '');
  finally
    LockFile := nil;
  end;
end;

function TWorktreeExtImpl.SnapshotWorktree(const AId: string;
  out AFailed: TWorktreeOpFailed): Boolean;
var
  Entry: TWorktreeEntry;
  SnapDir, SnapPath, HeadRef: string;
  B: IJsonBuilder;
  Out: TProcessOutput;
  LockFile: IFile;
begin
  Result := False;
  AFailed := Default(TWorktreeOpFailed);
  if (FOwner = nil) or (FOwner.FStore = nil) then
  begin
    AFailed := FOwner.MakeFailed(kWorktreeOpSnapshotWorktree, 'store not available', recNone);
    Exit;
  end;
  if AId = '' then
  begin
    AFailed := FOwner.MakeFailed(kWorktreeOpSnapshotWorktree, 'worktree id required', recNone);
    Exit;
  end;
  if not FOwner.FStore.Find(AId, Entry) then
  begin
    AFailed := FOwner.MakeFailed(kWorktreeOpSnapshotWorktree, 'worktree not registered: ' + AId, recNone);
    Exit;
  end;
  FOwner.FStore.LogEvent('INFO', 'SNAPSHOT_START', AId, '');
  if not FOwner.AcquireLock(LockFile) then
  begin
    AFailed := FOwner.MakeFailed(kWorktreeOpSnapshotWorktree, 'failed to acquire lock', recRetryWithForce);
    FOwner.FStore.LogEvent('ERROR', 'SNAPSHOT_ERROR', AId, AFailed.Error);
    Exit;
  end;
  try
    HeadRef := '';
    try
      Out := GitRunIn(GitExecutablePath, ['rev-parse', 'HEAD'], Entry.Path);
      if Out.ExitCode = 0 then HeadRef := TextTrim(Out.Stdout);
    except
      on E: Exception do
        FOwner.FStore.LogEvent('WARN', 'SNAPSHOT_HEAD_REV_PARSE_EX', AId, 'git rev-parse raised: ' + E.Message);
    end;
    if HeadRef = '' then
    begin
      AFailed := FOwner.MakeFailed(kWorktreeOpSnapshotWorktree,
        'cannot resolve worktree HEAD (git rev-parse failed; fail-closed)', recVerifyRef);
      FOwner.FStore.LogEvent('ERROR', 'SNAPSHOT_NO_HEAD', AId, AFailed.Error);
      Exit;
    end;
    SnapDir := PathJoin([FOwner.FRepoRoot, '.code888', 'snapshots']);
    if not DirectoryExists(SnapDir) then MkdirAll(SnapDir, PermDirDefault);
    SnapPath := PathJoin([SnapDir, AId + '.json']);
    try
      B := JsonBuilder(256);
      B.BeginObject;
      WorktreeEntryToJson(B, Entry);
      B.Key('head_ref'); B.Str(HeadRef);
      B.Key('snapshot_at'); B.UInt(GetTickCount64);
      B.EndObject;
      WriteFileText(SnapPath, B.ToString, PermDefault);
      Result := True;
      FOwner.FStore.LogEvent('INFO', 'SNAPSHOT_OK', AId, 'head=' + HeadRef + ' path=' + SnapPath);
    except
      on E: Exception do
      begin
        AFailed := FOwner.MakeFailed(kWorktreeOpSnapshotWorktree, 'snapshot write failed: ' + E.Message, recNone);
        FOwner.FStore.LogEvent('ERROR', 'SNAPSHOT_ERROR', AId, AFailed.Error);
      end;
    end;
  finally
    LockFile := nil;
  end;
end;

function TWorktreeExtImpl.RehydrateFromSnapshot(const AId: string;
  out AFailed: TWorktreeOpFailed): Boolean;
var
  SnapPath, Json, HeadRef, CurrentHead: string;
  Doc: IJsonDocument;
  Root: TJsonValue;
  Entry: TWorktreeEntry;
  Out: TProcessOutput;
  LockFile: IFile;
begin
  Result := False;
  AFailed := Default(TWorktreeOpFailed);
  if (FOwner = nil) or (FOwner.FStore = nil) then
  begin
    AFailed := FOwner.MakeFailed(kWorktreeOpRehydrateFromSnapshot, 'store not available', recNone);
    Exit;
  end;
  if AId = '' then
  begin
    AFailed := FOwner.MakeFailed(kWorktreeOpRehydrateFromSnapshot, 'worktree id required', recNone);
    Exit;
  end;
  SnapPath := PathJoin([FOwner.FRepoRoot, '.code888', 'snapshots', AId + '.json']);
  if not Exists(SnapPath) then
  begin
    AFailed := FOwner.MakeFailed(kWorktreeOpRehydrateFromSnapshot, 'snapshot not found: ' + SnapPath, recNone);
    Exit;
  end;
  FOwner.FStore.LogEvent('INFO', 'REHYDRATE_START', AId, '');
  try
    Json := ReadFileText(SnapPath);
    if not TryJsonParse(Json, Doc) then
    begin
      AFailed := FOwner.MakeFailed(kWorktreeOpRehydrateFromSnapshot, 'snapshot parse failed', recNone);
      FOwner.FStore.LogEvent('ERROR', 'REHYDRATE_ERROR', AId, AFailed.Error);
      Exit;
    end;
    Root := Doc.Root;
    if not Root.IsValid then Exit;
    if not WorktreeEntryFromJson(Root, Entry) then
    begin
      AFailed := FOwner.MakeFailed(kWorktreeOpRehydrateFromSnapshot, 'snapshot entry parse failed', recNone);
      FOwner.FStore.LogEvent('ERROR', 'REHYDRATE_ERROR', AId, AFailed.Error);
      Exit;
    end;
    HeadRef := Root.ObjectGet('head_ref').AsStr.ToString;
    if not DirectoryExists(Entry.Path) then
    begin
      AFailed := FOwner.MakeFailed(kWorktreeOpRehydrateFromSnapshot, 'worktree dir not found: ' + Entry.Path, recNone);
      FOwner.FStore.LogEvent('ERROR', 'REHYDRATE_ERROR', AId, AFailed.Error);
      Exit;
    end;
    if HeadRef <> '' then
    begin
      CurrentHead := '';
      try
        Out := GitRunIn(GitExecutablePath, ['rev-parse', 'HEAD'], Entry.Path);
        if Out.ExitCode = 0 then CurrentHead := TextTrim(Out.Stdout);
      except
        on E: Exception do
          FOwner.FStore.LogEvent('WARN', 'REHYDRATE_HEAD_REV_PARSE_EX', AId, 'git rev-parse raised: ' + E.Message);
      end;
      if CurrentHead = '' then
      begin
        AFailed := FOwner.MakeFailed(kWorktreeOpRehydrateFromSnapshot,
          'cannot resolve current HEAD for verification (snapshot head=' + HeadRef + '; fail-closed)', recVerifyRef);
        FOwner.FStore.LogEvent('ERROR', 'REHYDRATE_NO_CURRENT_HEAD', AId, AFailed.Error);
        Exit;
      end;
      if CurrentHead <> HeadRef then
      begin
        AFailed := FOwner.MakeFailed(kWorktreeOpRehydrateFromSnapshot,
          'HEAD mismatch: snapshot=' + HeadRef + ' current=' + CurrentHead, recResolveConflicts);
        FOwner.FStore.LogEvent('WARN', 'REHYDRATE_HEAD_MISMATCH', AId, AFailed.Error);
        Exit;
      end;
    end
    else
    begin
      AFailed := FOwner.MakeFailed(kWorktreeOpRehydrateFromSnapshot,
        'snapshot missing head_ref field (legacy or corrupted; fail-closed)', recNone);
      FOwner.FStore.LogEvent('ERROR', 'REHYDRATE_NO_SNAPSHOT_HEAD', AId, AFailed.Error);
      Exit;
    end;
    if not FOwner.AcquireLock(LockFile) then
    begin
      AFailed := FOwner.MakeFailed(kWorktreeOpRehydrateFromSnapshot, 'failed to acquire lock', recRetryWithForce);
      FOwner.FStore.LogEvent('ERROR', 'REHYDRATE_ERROR', AId, AFailed.Error);
      Exit;
    end;
    try
      if not FOwner.FStore.Upsert(Entry) then
      begin
        AFailed := FOwner.MakeFailed(kWorktreeOpRehydrateFromSnapshot, 'store upsert failed for ' + AId, recRetryWithForce);
        FOwner.FStore.LogEvent('ERROR', 'REHYDRATE_ERROR', AId, AFailed.Error);
        Exit;
      end;
      Result := True;
      FOwner.FStore.LogEvent('INFO', 'REHYDRATE_OK', AId, '');
    finally
      LockFile := nil;
    end;
  except
    on E: Exception do
    begin
      AFailed := FOwner.MakeFailed(kWorktreeOpRehydrateFromSnapshot, 'rehydrate failed: ' + E.Message, recNone);
      FOwner.FStore.LogEvent('ERROR', 'REHYDRATE_ERROR', AId, AFailed.Error);
    end;
  end;
end;

function TWorktreeExtImpl.IsEnospcError(const AMsg: string): Boolean; inline;
begin
  Result := code888.workspace.worktree.guard.IsEnospcError(AMsg);
end;

function TWorktreeExtImpl.DiskFreeBytes(const APath: string): Int64; inline;
begin
  if FOwner <> nil then
    Result := code888.workspace.worktree.guard.DiskFreeBytes(FOwner.RepoRootForGuard, APath)
  else
    Result := -1;
end;

function TWorktreeExtImpl.PruneStaleGitWorktrees: Integer;
var
  DryOut, PruneOut: TProcessOutput;
  S: string;
  I, Count: Integer;
begin
  Result := -1;
  try
    DryOut := GitRunIn(GitExecutablePath, ['worktree', 'prune', '--dry-run', '-v'], FOwner.FRepoRoot);
    if DryOut.ExitCode <> 0 then Exit;
    Count := 0;
    S := DryOut.Stderr;
    for I := 1 to Length(S) do if S[I] = #10 then Inc(Count);
    if (Length(S) > 0) and (S[Length(S)] <> #10) then Inc(Count);
    if Count > 0 then
    begin
      PruneOut := GitRunIn(GitExecutablePath, ['worktree', 'prune'], FOwner.FRepoRoot);
      if PruneOut.ExitCode <> 0 then Exit;
    end;
    Result := Count;
  except
  end;
end;

function TWorktreeExtImpl.GetActiveName: string;
begin
  if FOwner <> nil then Result := FOwner.FActiveName else Result := '';
end;

function TWorktreeExtImpl.GetActivePath: string;
begin
  if FOwner <> nil then Result := FOwner.FActivePath else Result := '';
end;

{ S7 CancelToken：检查取消信号
  对照 grok post-builder cancel 检测：builder 返回 Ok 但 token 已 trip 仍清理 }
function TWorktreeLifecycle.CheckCancelled(const AOp: string;
  out AFailed: TWorktreeOpFailed): Boolean;
begin
  Result := False;
  AFailed := Default(TWorktreeOpFailed);
  if (FCancelToken <> nil) and FCancelToken.IsCancelled then
  begin
    AFailed := MakeFailed(AOp, 'operation cancelled', recNone);
    Result := True;
  end;
end;

{ S7 post-cancel：清理半成品并校验状态一致性
  对照 grok cleanup_cancelled_worktree + post-builder cancel 检测 }
procedure TWorktreeLifecycle.CleanupAfterCancel(const AId, APath: string);
begin
  { 清理半成品目录 }
  if (APath <> '') and DirectoryExists(APath) then
  begin
    try
      RemoveAll(APath);
    except
      { 尽力清理，失败不阻塞 }
    end;
  end;

  { prune git worktree 元数据 }
  if (AId <> '') and (FWtExt <> nil) then
  begin
    try
      FWtExt.PruneWorktree(AId);
    except
      { 静默忽略 }
    end;
  end;

  { S4 持久化：删除注册表条目
    S26 检查返回值：失败记日志（cleanup 路径容忍残留） }
  if (AId <> '') and (FStore <> nil) then
    if not FStore.Delete(AId) then
      FStore.LogEvent('WARN', 'STORE_DELETE_FAILED', AId, 'cleanup after cancel');

  { 清理 active 记录 }
  if FActiveName = AId then
  begin
    FActiveName := '';
    FActivePath := '';
    FActiveBaseRef := '';
  end;
end;

{ 确保托管目录 .code888/worktrees/ 存在 }
function TWorktreeLifecycle.EnsureManagedBase: string;
begin
  if FManagedBase = '' then
    FManagedBase := PathJoin([FRepoRoot, '.code888', 'worktrees']);
  if not DirectoryExists(FManagedBase) then
    MkdirAll(FManagedBase, PermDirDefault);
  Result := FManagedBase;
end;

{ 守卫纯面薄转发（实现单源 worktree.guard；基址经 EnsureManagedBase 组装） }
function ResolveGuardPath(const APath: string): string; inline;
begin
  Result := code888.workspace.worktree.guard.ResolveGuardPath(APath);
end;

function TWorktreeLifecycle.RepoRootForGuard: string; inline;
begin
  Result := FRepoRoot;
end;

function TWorktreeLifecycle.IsPathInManagedBase(const APath: string): Boolean; inline;
begin
  Result := code888.workspace.worktree.guard.IsPathInManagedBase(EnsureManagedBase, APath);
end;

{ S2 跨进程 advisory lock：获取 .code888/worktrees/.lock 独占锁
  三仓全缺的超越点：codex 无 worktree；opencode 仅进程内 KeyedMutex；
  grok 明确注释"NOT a cross-process lock" }
function TWorktreeLifecycle.AcquireLock(out ALockFile: IFile): Boolean;
var
  LockPath: string;
begin
  Result := False;
  ALockFile := nil;
  LockPath := PathJoin([EnsureManagedBase, '.lock']);
  FLockPath := LockPath;
  try
    { OpenLocked 以 flkExclusive 打开，内部调 flock(LOCK_EX)
      文件不存在时自动创建 }
    ALockFile := OpenLocked(LockPath, [fmCreate, fmWrite], flkExclusive);
    Result := ALockFile <> nil;
  except
    on E: Exception do
    begin
      { S35 静默吞异常 → 记 DEBUG（锁竞争正常但需可观测）
        caller 看 Result=False，对失败已有处理路径 }
      FStore.LogEvent('DEBUG', 'ACQUIRE_LOCK_EX',
        '', 'acquire lock failed: ' + E.Message);
      Result := False;
    end;
  end;
end;

{ S3 结构化错误 helper }
function TWorktreeLifecycle.MakeFailed(const AOp, AError: string;
  ARecovery: TWorktreeRecovery): TWorktreeOpFailed;
begin
  Result.Op := AOp;
  Result.Error := AError;
  Result.Recovery := ARecovery;
  SetLength(Result.Conflicts, 0);
end;

{ S6 碰撞解析：name→name-2→...→name-<uuid8>
  对照 grok resolve_label_collision + auto_label fallback
  超越：超阈值用随机后缀（grok 的 auto_label）；三仓无跨进程锁，code888 在锁内 double-check }
function TWorktreeLifecycle.ResolveName(const AName: string): string;
var
  Suffix: Integer;
  Path: string;
  LNames: TStringArray;
  LI: Integer;
  LRegistered: Boolean;
begin
  Result := AName;
  Suffix := 1;
  while True do
  begin
    Path := PathJoin([EnsureManagedBase, Result]);
    if not DirectoryExists(Path) then
    begin
      { 目录不存在；检查 git worktree 注册。
        B5：走 ListWorktrees 名单成员检查，不用 LookupWorktree 异常码——
        native 后端 not-found 码为 0（继承单参构造，FErrorCode 未置），
        唯 libgit2 给 -3（GIT_ENOTFOUND）；按码区分把后端实现细节泄漏进
        产品（gbAuto 默认已切 native，旧检查恒假 → 异常逃逸上抛，
        test_phase1 恢复门测定点红）。两后端 ListWorktrees 皆返回名，
        跨后端一致，无异常契约依赖。名单不可读 → 保守视为未注册
        （目录已确认不存在；真冲突由后继 AddWorktree 诚实失败）。 }
      if FWtExt = nil then
        Exit;
      try
        LNames := FWtExt.ListWorktrees;
      except
        on E: Exception do
          LNames := nil;
      end;
      LRegistered := False;
      for LI := 0 to Length(LNames) - 1 do
        if LNames[LI] = Result then
        begin
          LRegistered := True;
          Break;
        end;
      if not LRegistered then
        Exit;  { 未注册 = 可用 }
    end;
    Inc(Suffix);
    if Suffix > 20 then
    begin
      { 超阈值：用随机后缀（grok auto_label 思路） }
      Result := AName + '-' + RandomHex8;
      Exit;
    end;
    Result := AName + '-' + IntToStr(Suffix);
  end;
end;

{ linked materializer：git worktree add }
function TWorktreeLifecycle.MaterializeLinked(const AName, ARef: string;
  out APath, ABaseRef: string;
  out AFailed: TWorktreeOpFailed): Boolean;
var
  Wt: IGitWorktree;
  FullPath: string;
  Out: TProcessOutput;
begin
  Result := False;
  APath := '';
  ABaseRef := '';
  AFailed := Default(TWorktreeOpFailed);

  if FWtExt = nil then
  begin
    AFailed := MakeFailed(kWorktreeOpCreateWorktree,
      'IGitWorktreeExt not available (libgit2 worktree support missing)',
      recRegisterLifecycle);
    Exit;
  end;

  FullPath := PathJoin([EnsureManagedBase, AName]);

  { S1 安全：路径遍历/symlink 逃逸防护 }
  if not IsPathInManagedBase(FullPath) then
  begin
    AFailed := MakeFailed(kWorktreeOpCreateWorktree,
      'worktree path escapes managed directory: ' + FullPath,
      recCheckPermissions);
    Exit;
  end;

  { B159 ref 预校验：libgit2 后端 AddWorktree 传 nil opts 静默丢 ARef，
    坏 ref 会落 HEAD 成功（copy/cow 经 git checkout 本就 fail-closed）。
    后端间不一致，产品边界统一 fail-closed（recVerifyRef），此时尚无落盘物，
    无需清理。校验经 git CLI（与 copy/cow 同一可执行单点）。 }
  if Trim(ARef) <> '' then
  begin
    try
      Out := GitRunIn(GitExecutablePath,
        ['rev-parse', '--verify', Trim(ARef) + '^{commit}'], FRepoRoot);
      if (Out.ExitCode <> 0) or (TextTrim(Out.Stdout) = '') then
      begin
        AFailed := MakeFailed(kWorktreeOpCreateWorktree,
          'cannot resolve ref "' + ARef + '"', recVerifyRef);
        FStore.LogEvent('ERROR', 'CREATE_BAD_REF', AName, AFailed.Error);
        Exit;
      end;
    except
      AFailed := MakeFailed(kWorktreeOpCreateWorktree,
        'cannot resolve ref "' + ARef + '"', recVerifyRef);
      FStore.LogEvent('ERROR', 'CREATE_BAD_REF', AName, AFailed.Error);
      Exit;
    end;
  end;

  try
    { nil opts = libgit2 defaults（safe checkout, create ref） }
    Wt := FWtExt.AddWorktree(AName, FullPath, ARef, False);
    if Wt = nil then
    begin
      AFailed := MakeFailed(kWorktreeOpCreateWorktree, 'AddWorktree returned nil',
        recVerifyRef);
      Exit;
    end;
    APath := Wt.Path;

    { S1 安全：再次校验 libgit2 返回的路径仍在托管目录内 }
    if not IsPathInManagedBase(APath) then
    begin
      AFailed := MakeFailed(kWorktreeOpCreateWorktree,
        'git worktree path outside managed base: ' + APath,
        recCheckPermissions);
      { 清理逃逸的 worktree }
      if DirectoryExists(APath) then
        RemoveAll(APath);
      Exit;
    end;

    { base ref = current HEAD of repo }
    try
      ABaseRef := FRepo.HeadCommit.OIDString;
    except
      on E: Exception do
      begin
        ABaseRef := '';
        if FStore <> nil then
          FStore.LogEvent('WARN', 'HEADCOMMIT_FAILED', '', E.Message);
      end;
    end;
    Result := True;
  except
    on E: EGitError do
    begin
      { S20 ENOSPC：磁盘空间不足 → recNoSpace（GC 后重试） }
      if IsEnospcError(E.Message) then
        AFailed := MakeFailed(kWorktreeOpCreateWorktree,
          'git worktree add failed (no space): ' + E.Message, recNoSpace)
      else
        AFailed := MakeFailed(kWorktreeOpCreateWorktree,
          'git worktree add failed: ' + E.Message, recVerifyRef);
      { fail-closed：尽力清理半成品（capture-first 原则） }
      if DirectoryExists(FullPath) then
        RemoveAll(FullPath);
    end;
    on E: Exception do
    begin
      if IsEnospcError(E.Message) then
        AFailed := MakeFailed(kWorktreeOpCreateWorktree,
          'unexpected error (no space): ' + E.Message, recNoSpace)
      else
        AFailed := MakeFailed(kWorktreeOpCreateWorktree,
          'unexpected error: ' + E.Message, recNone);
      if DirectoryExists(FullPath) then
        RemoveAll(FullPath);
    end;
  end;
end;

{ copy materializer：git clone --local（独立 .git，hardlink 优化）
  对照 grok CreationMode::Standalone（独立 .git/ 副本，可 rename 提升）
  超越点：用 git 自带 --local hardlink，无需 core.fs CoW syscall }
function TWorktreeLifecycle.MaterializeCopy(const AName, ARef: string;
  out APath, ABaseRef: string;
  out AFailed: TWorktreeOpFailed): Boolean;
var
  FullPath: string;
  Out: TProcessOutput;
begin
  Result := False;
  APath := '';
  ABaseRef := '';
  AFailed := Default(TWorktreeOpFailed);

  FullPath := PathJoin([EnsureManagedBase, AName]);

  { S1 安全：路径遍历/symlink 逃逸防护 }
  if not IsPathInManagedBase(FullPath) then
  begin
    AFailed := MakeFailed(kWorktreeOpCreateWorktree,
      'worktree path escapes managed directory: ' + FullPath,
      recCheckPermissions);
    Exit;
  end;

  { 目标目录不应已存在（git clone 会拒绝） }
  if DirectoryExists(FullPath) then
  begin
    AFailed := MakeFailed(kWorktreeOpCreateWorktree,
      'worktree path already exists: ' + FullPath,
      recRetryWithForce);
    Exit;
  end;

  try
    { git clone --local：同文件系统用 hardlink（零拷贝 loose objects）
      --no-hardlinks 可强制全复制，但默认 hardlink 已是优化
      --shared 会用 alternates（共享 object store），不是独立副本，禁用 }
    Out := GitRunIn(GitExecutablePath,
      ['clone', '--local', FRepoRoot, FullPath], FRepoRoot);
    if Out.ExitCode <> 0 then
    begin
      AFailed := MakeFailed(kWorktreeOpCreateWorktree,
        'git clone --local failed: ' + Out.Stderr, recVerifyRef);
      { fail-closed：清理半成品 }
      if DirectoryExists(FullPath) then
        RemoveAll(FullPath);
      Exit;
    end;

    APath := FullPath;

    { S1 安全：校验路径仍在托管目录内 }
    if not IsPathInManagedBase(APath) then
    begin
      AFailed := MakeFailed(kWorktreeOpCreateWorktree,
        'cloned path outside managed base: ' + APath,
        recCheckPermissions);
      if DirectoryExists(APath) then
        RemoveAll(APath);
      Exit;
    end;

    { checkout 到指定 ref（如果非空）
      --local 默认 checkout HEAD，若 ARef 指定则 reset --hard }
    if (ARef <> '') and (ARef <> 'HEAD') then
    begin
      Out := GitRunIn(GitExecutablePath,
        ['checkout', ARef], APath);
      if Out.ExitCode <> 0 then
      begin
        AFailed := MakeFailed(kWorktreeOpCreateWorktree,
          'git checkout ' + ARef + ' failed: ' + Out.Stderr, recVerifyRef);
        if DirectoryExists(APath) then
          RemoveAll(APath);
        Exit;
      end;
    end;

    { base ref = clone 后的 HEAD（用 git CLI 获取，避免重新打开仓库） }
    try
      Out := GitRunIn(GitExecutablePath, ['rev-parse', 'HEAD'], APath);
      if Out.ExitCode = 0 then
        ABaseRef := TextTrim(Out.Stdout)
      else
      begin
        ABaseRef := '';
        if FStore <> nil then
          FStore.LogEvent('WARN', 'REVPARSE_FAILED', '', 'clone exit=' + IntToStr(Out.ExitCode));
      end;
    except
      on E: Exception do
      begin
        ABaseRef := '';
        if FStore <> nil then
          FStore.LogEvent('WARN', 'REVPARSE_EXC', '', 'clone: ' + E.Message);
      end;
    end;

    Result := True;
  except
    on E: Exception do
    begin
      AFailed := MakeFailed(kWorktreeOpCreateWorktree,
        'unexpected error: ' + E.Message, recNone);
      if DirectoryExists(FullPath) then
        RemoveAll(FullPath);
    end;
  end;
end;

{ cow materializer：CopyTree（CoW 优先，回退普通复制）递归复制主仓库
  对照 grok CreationMode::Standalone + reflink_copy
  超越：用 core.fs CopyTree（CoW 优先回退），btrfs/APFS 时数据块共享，
        不支持时回退普通复制（比 git clone --local 的 hardlink 更优：
        hardlink 共享 inode 但写入全复制；CoW 只复制修改块） }
function TWorktreeLifecycle.MaterializeCow(const AName, ARef: string;
  out APath, ABaseRef: string;
  out AFailed: TWorktreeOpFailed): Boolean;
var
  FullPath: string;
  Out: TProcessOutput;
  Entries: TDirEntryArray;
  I: Integer;
  SrcChild, DstChild: string;
begin
  Result := False;
  APath := '';
  ABaseRef := '';
  AFailed := Default(TWorktreeOpFailed);

  FullPath := PathJoin([EnsureManagedBase, AName]);

  { S1 安全：路径遍历/symlink 逃逸防护 }
  if not IsPathInManagedBase(FullPath) then
  begin
    AFailed := MakeFailed(kWorktreeOpCreateWorktree,
      'worktree path escapes managed directory: ' + FullPath,
      recCheckPermissions);
    Exit;
  end;

  if DirectoryExists(FullPath) then
  begin
    AFailed := MakeFailed(kWorktreeOpCreateWorktree,
      'worktree path already exists: ' + FullPath,
      recRetryWithForce);
    Exit;
  end;

  try
    { 递归复制主仓库（含 .git）到目标目录，排除 .code888 托管目录
      CoW 优先（btrfs reflink / APFS clonefile），回退普通复制 }
    MkdirAll(FullPath, PermDirDefault);
    Entries := ReadDir(FRepoRoot);
    for I := 0 to High(Entries) do
    begin
      { 跳过 .code888（托管目录，避免递归自我复制） }
      if Entries[I].Name = '.code888' then
        Continue;
      SrcChild := PathJoin([FRepoRoot, Entries[I].Name]);
      DstChild := PathJoin([FullPath, Entries[I].Name]);
      if Entries[I].IsDir then
        CopyTree(SrcChild, DstChild, PermDirDefault)
      else
        CloneFile(SrcChild, DstChild);
    end;

    APath := FullPath;

    { S1 安全：校验路径仍在托管目录内 }
    if not IsPathInManagedBase(APath) then
    begin
      AFailed := MakeFailed(kWorktreeOpCreateWorktree,
        'cow path outside managed base: ' + APath,
        recCheckPermissions);
      if DirectoryExists(APath) then
        RemoveAll(APath);
      Exit;
    end;

    { checkout 到指定 ref（CopyTree 复制的是当前 checkout 状态）
      若 ARef 指定且非 HEAD，则 checkout }
    if (ARef <> '') and (ARef <> 'HEAD') then
    begin
      Out := GitRunIn(GitExecutablePath, ['checkout', ARef], APath);
      if Out.ExitCode <> 0 then
      begin
        AFailed := MakeFailed(kWorktreeOpCreateWorktree,
          'git checkout ' + ARef + ' failed: ' + Out.Stderr, recVerifyRef);
        if DirectoryExists(APath) then
          RemoveAll(APath);
        Exit;
      end;
    end;

    { base ref = clone 后的 HEAD }
    try
      Out := GitRunIn(GitExecutablePath, ['rev-parse', 'HEAD'], APath);
      if Out.ExitCode = 0 then
        ABaseRef := TextTrim(Out.Stdout)
      else
      begin
        ABaseRef := '';
        if FStore <> nil then
          FStore.LogEvent('WARN', 'REVPARSE_FAILED', '', 'cow exit=' + IntToStr(Out.ExitCode));
      end;
    except
      on E: Exception do
      begin
        ABaseRef := '';
        if FStore <> nil then
          FStore.LogEvent('WARN', 'REVPARSE_EXC', '', 'cow: ' + E.Message);
      end;
    end;

    Result := True;
  except
    on E: Exception do
    begin
      AFailed := MakeFailed(kWorktreeOpCreateWorktree,
        'cow unexpected error: ' + E.Message, recNone);
      if DirectoryExists(FullPath) then
        RemoveAll(FullPath);
    end;
  end;
end;

function TWorktreeLifecycle.CreateWorktree(const AName, ARef, AMaterializer: string;
  out AId, APath, ABaseRef: string;
  out AFailed: TWorktreeOpFailed): Boolean;
var
  Mat: string;
  ResolvedName: string;
  LockFile: IFile;
  Entry: TWorktreeEntry;
begin
  Result := False;
  AId := '';
  APath := '';
  ABaseRef := '';
  AFailed := Default(TWorktreeOpFailed);

  FStore.LogEvent('INFO', 'CREATE_START', AName,
    'ref=' + ARef + ' mat=' + AMaterializer);

  if AName = '' then
  begin
    AFailed := MakeFailed(kWorktreeOpCreateWorktree, 'worktree name required', recNone);
    Exit;
  end;

  if FRepo = nil then
  begin
    AFailed := MakeFailed(kWorktreeOpCreateWorktree, 'repository not attached',
      recAttachFirst);
    Exit;
  end;

  if FWtExt = nil then
  begin
    try
      FWtExt := FRepo as IGitWorktreeExt;
    except
      AFailed := MakeFailed(kWorktreeOpCreateWorktree,
        'IGitWorktreeExt not available (libgit2 worktree support missing)',
        recRegisterLifecycle);
      Exit;
    end;
  end;

  { materializer 策略（D14）：linked | copy | cow | auto
    auto = linked 优先
    copy = git clone --local（独立 .git，hardlink 优化）S12 已实现
    cow  = CopyTree（CoW 优先回退普通复制）递归复制主仓库 S12 已实现 }
  Mat := AMaterializer;
  if (Mat = '') or (Mat = 'auto') then
    Mat := 'linked';

  { S2 跨进程锁：序列化 CreateWorktree，防并发碰撞 }
  if not AcquireLock(LockFile) then
  begin
    AFailed := MakeFailed(kWorktreeOpCreateWorktree,
      'failed to acquire worktree lock (another process may be creating worktrees)',
      recRetryWithForce);
    Exit;
  end;
  try
    { S7 CancelToken：碰撞解析前检查 }
    if CheckCancelled(kWorktreeOpCreateWorktree, AFailed) then
      Exit;

    { S6 碰撞解析（lock 内 double-check） }
    ResolvedName := ResolveName(AName);

    { S7 CancelToken：materialize 前检查 }
    if CheckCancelled(kWorktreeOpCreateWorktree, AFailed) then
    begin
      CleanupAfterCancel(ResolvedName, '');
      Exit;
    end;

    if Mat = 'linked' then
      Result := MaterializeLinked(ResolvedName, ARef, APath, ABaseRef, AFailed)
    else if Mat = 'copy' then
      Result := MaterializeCopy(ResolvedName, ARef, APath, ABaseRef, AFailed)
    else if Mat = 'cow' then
      Result := MaterializeCow(ResolvedName, ARef, APath, ABaseRef, AFailed)
    else
    begin
      AFailed := MakeFailed(kWorktreeOpCreateWorktree,
        'unknown materializer: ' + Mat + ' (expected: linked|copy|cow|auto)',
        recNone);
      Exit;
    end;

    { S4 持久化进锁：materialize 成功与 Upsert 同一临界区——锁外 Upsert 时
      并发 Remove/GC 可插空删同名再建（A 删名、B 建重名同名、A Upsert 复写
      复活删后条目）。Upsert 读失败 fail-closed（store 侧 False）→ Create
      整体 False + 清理已落盘树（不留无登记 worktree）。 }
    if Result then
    begin
      Entry.Id := ResolvedName;
      Entry.Path := APath;
      Entry.BaseRef := ABaseRef;
      Entry.Materializer := Mat;
      Entry.CreatedAt := GetTickCount64;
      Entry.LastAccessedAt := GetTickCount64;
      Entry.WtKind := wkMain;
      Entry.CreatorPid := CurrentPid;  { S14 liveness guard }
      if (FStore = nil) or (not FStore.Upsert(Entry)) then
      begin
        AFailed := MakeFailed(kWorktreeOpCreateWorktree,
          'registry upsert failed for ' + ResolvedName + ' (fail-closed: no unregistered tree left)',
          recRetryWithForce);
        if FStore <> nil then
          FStore.LogEvent('ERROR', 'CREATE_STORE_UPSERT_FAILED', ResolvedName,
            'post-materialize upsert failed; cleaning up');
        CleanupAfterCancel(ResolvedName, APath);
        Result := False;
        APath := '';
        ABaseRef := '';
      end;
    end;
  finally
    { 释放锁（IFile 析构时 unlock + close） }
    LockFile := nil;
  end;

  if Result then
  begin
    AId := ResolvedName;
    { 注册表已在锁内 Upsert 成功；active 赋值在锁外顺延（进程内字段，
      S7 post-cancel 清理经 CleanupAfterCancel 同步清 active）。 }
    FActiveName := ResolvedName;
    FActivePath := APath;
    FActiveBaseRef := ABaseRef;
    { 注册表已在锁内 Upsert 成功；此处仅记可观测日志，不再二次写盘。 }

    { S7 post-cancel 检测：materialize 成功但 token 已 trip
      对照 grok post-builder cancel 检测：builder 返回 Ok 但 token 已 trip 仍清理 }
    if CheckCancelled(kWorktreeOpCreateWorktree, AFailed) then
    begin
      FStore.LogEvent('WARN', 'CREATE_CANCELLED', ResolvedName,
        'post-materialize cancel; cleaned up');
      CleanupAfterCancel(ResolvedName, APath);
      { post-cancel 清理删注册表条目 + 清 active：调用方看 Result=False，
        AId 置空防误用悬空 id。 }
      AId := '';
      APath := '';
      ABaseRef := '';
      Result := False;
      Exit;
    end;

    FStore.LogEvent('INFO', 'CREATE_OK', ResolvedName,
      'path=' + APath + ' base=' + ABaseRef);
  end
  else
  begin
    AFailed := AFailed;  { 已由 MaterializeLinked 填充 }
    FStore.LogEvent('ERROR', 'CREATE_ERROR', AName,
      AFailed.Op + ': ' + AFailed.Error);
  end;
end;

{ S5 Remove 三级降级：libgit2 prune → 强制删目录 → git CLI --force 兜底
  对照 opencode git worktree remove --force / grok btrfs delete + fallback }

function TWorktreeLifecycle.RemoveWithLibgit2(const AId: string): Boolean;
begin
  Result := False;
  if FWtExt = nil then
    Exit;
  try
    FWtExt.PruneWorktree(AId);
    Result := True;
  except
    on E: Exception do
    begin
      { S29 降级记日志：libgit2 prune 失败，外层走 git CLI }
      if FStore <> nil then
        FStore.LogEvent('DEBUG', 'PRUNE_LIBGIT2_FAILED', AId, E.Message);
    end;
  end;
end;

function TWorktreeLifecycle.RemoveWithForceRm(const APath: string): Boolean;
begin
  Result := False;
  if not DirectoryExists(APath) then
    Exit(True);  { 已不存在 = 成功 }
  try
    RemoveAll(APath);
    Result := not DirectoryExists(APath);
  except
    on E: Exception do
    begin
      { S29 强制删除失败记日志：权限/只读文件，外层走 git CLI --force }
      if FStore <> nil then
        FStore.LogEvent('DEBUG', 'REMOVE_FORCE_RM_FAILED', APath, E.Message);
    end;
  end;
end;

function TWorktreeLifecycle.RemoveWithGitForce(const AId: string): Boolean;
var
  Out: TProcessOutput;
begin
  Result := False;
  try
    { git worktree remove --force 在 repo root 执行 }
    Out := GitRunIn(GitExecutablePath,
      ['worktree', 'remove', '--force', AId], FRepoRoot);
    Result := Out.ExitCode = 0;
    if not Result and (FStore <> nil) then
      FStore.LogEvent('DEBUG', 'REMOVE_GIT_FORCE_FAILED', AId, Out.Stderr);
  except
    on E: Exception do
    begin
      if FStore <> nil then
        FStore.LogEvent('DEBUG', 'REMOVE_GIT_FORCE_EXC', AId, E.Message);
    end;
  end;
end;

function TWorktreeLifecycle.PruneStaleGitWorktrees: Integer;
begin
  if FExtImpl <> nil then Result := FExtImpl.PruneStaleGitWorktrees else Result := -1;
end;

function TWorktreeLifecycle.IsEnospcError(const AMsg: string): Boolean;
begin
  if FExtImpl <> nil then Result := FExtImpl.IsEnospcError(AMsg)
  else Result := False;
end;

function TWorktreeLifecycle.DiskFreeBytes(const APath: string): Int64;
begin
  if FExtImpl <> nil then Result := FExtImpl.DiskFreeBytes(APath) else Result := -1;
end;

function TWorktreeLifecycle.DoThreeWayMerge(const AFiles, ABaseRef, AWtPath: string;
  out AFailed: TWorktreeOpFailed): Boolean;
var
  Lines, FilePath, BaseTmp, TheirsTmp, OursPath: string;
  I, StartP, EndP, LineCount, C: Integer;
  BaseOut, TheirsOut, MergeOut: TProcessOutput;
  Conflict: TFileConflict;
  ConflictCount: Integer;
  TmpDir: string;
begin
  Result := False;
  AFailed := Default(TWorktreeOpFailed);
  ConflictCount := 0;
  { P8: 预分配冲突上限 = 文件行数（每文件至多一个冲突），填后截断。
    LineCount 按 #10 计数——末尾无换行时少计 1，故 +1 保证上限（防越界）。
    I 同时用作临时文件序号（此前未初始化——固定从 0 起）。 }
  I := 0;
  LineCount := 0;
  for C := 1 to Length(AFiles) do
    if AFiles[C] = #10 then
      Inc(LineCount);
  SetLength(AFailed.Conflicts, LineCount + 1);
  { 临时目录用于 base/theirs 文件 }
  TmpDir := PathJoin([FRepoRoot, '.code888', 'tmp', 'merge']);
  if not DirectoryExists(TmpDir) then
    MkdirAll(TmpDir, PermDirDefault);

  { 逐行解析文件列表 }
  Lines := AFiles;
  StartP := 1;
  while StartP <= Length(Lines) do
  begin
    { 取一行 }
    EndP := StartP;
    while (EndP <= Length(Lines)) and (Lines[EndP] <> #10) do
      Inc(EndP);
    FilePath := Copy(Lines, StartP, EndP - StartP);
    StartP := EndP + 1;
    if Length(FilePath) = 0 then
      Continue;

    { ours = worktree 中的文件 }
    OursPath := PathJoin([AWtPath, FilePath]);

    { base = git show <base_ref>:<path> }
    BaseTmp := PathJoin([TmpDir, 'base_' + IntToStr(I) + '.tmp']);
    BaseOut := GitRunIn(GitExecutablePath,
      ['show', ABaseRef + ':' + FilePath], AWtPath);
    if BaseOut.ExitCode <> 0 then
    begin
      { base 文件不存在 = add/add 场景，base 留空 }
      WriteFileText(BaseTmp, '', PermDefault);
    end
    else
      WriteFileText(BaseTmp, BaseOut.Stdout, PermDefault);

    { theirs = git show HEAD:<path> }
    TheirsTmp := PathJoin([TmpDir, 'theirs_' + IntToStr(I) + '.tmp']);
    TheirsOut := GitRunIn(GitExecutablePath,
      ['show', 'HEAD:' + FilePath], AWtPath);
    if TheirsOut.ExitCode <> 0 then
    begin
      { theirs 不存在 = delete/modify }
      WriteFileText(TheirsTmp, '', PermDefault);
    end
    else
      WriteFileText(TheirsTmp, TheirsOut.Stdout, PermDefault);

    { git merge-file --diff3 ours base theirs
      exit 0=干净 1=冲突 >1=错误 }
    MergeOut := GitRunIn(GitExecutablePath,
      ['merge-file', '--diff3', OursPath, BaseTmp, TheirsTmp], AWtPath);

    if MergeOut.ExitCode = 0 then
    begin
      { 干净合并：ours 已原地写入合并结果 }
    end
    else if MergeOut.ExitCode = 1 then
    begin
      { 冲突：收集 TFileConflict }
      Conflict.Path := FilePath;
      Conflict.BaseRef := ABaseRef;
      Conflict.OursRef := 'HEAD';
      Conflict.TheirsRef := 'HEAD';
      if (BaseOut.ExitCode <> 0) and (TheirsOut.ExitCode <> 0) then
        Conflict.ConflictType := 'add/add'
      else if BaseOut.ExitCode <> 0 then
        Conflict.ConflictType := 'add/modify'
      else if TheirsOut.ExitCode <> 0 then
        Conflict.ConflictType := 'delete/modify'
      else
        Conflict.ConflictType := 'modify/modify';
      AFailed.Conflicts[ConflictCount] := Conflict;
      Inc(ConflictCount);
    end
    else
    begin
      { merge-file 错误（>1） }
      AFailed := MakeFailed(kWorktreeOpApply,
        'three-way merge-file failed for ' + FilePath + ': ' + MergeOut.Stderr,
        recNone);
      { 清理临时文件 }
      if Exists(BaseTmp) then RemoveAll(BaseTmp);
      if Exists(TheirsTmp) then RemoveAll(TheirsTmp);
      Exit;
    end;

    { 清理本次临时文件 }
    if Exists(BaseTmp) then RemoveAll(BaseTmp);
    if Exists(TheirsTmp) then RemoveAll(TheirsTmp);
    Inc(I);
  end;

  { 清理临时目录 }
  if DirectoryExists(TmpDir) then
    RemoveAll(TmpDir);

  { P8: 截断到实际冲突数（预分配上限可能偏大） }
  SetLength(AFailed.Conflicts, ConflictCount);

  if ConflictCount > 0 then
  begin
    AFailed.Op := kWorktreeOpApply;
    AFailed.Error := 'three-way merge completed with ' +
      IntToStr(ConflictCount) + ' conflict(s)';
    AFailed.Recovery := recResolveConflicts;
    Result := False;
  end
  else
  begin
    Result := True;
  end;
end;

function TWorktreeLifecycle.RemoveWorktree(const AId: string;
  out AFailed: TWorktreeOpFailed): Boolean;
var
  LockFile: IFile;
begin
  Result := False;
  AFailed := Default(TWorktreeOpFailed);
  if AId = '' then
  begin
    AFailed := MakeFailed(kWorktreeOpRemoveWorktree, 'worktree id required', recNone);
    Exit;
  end;
  { H9：公开入口取锁后转发给**不取锁**的实现体；GC 已持锁，直接调 Locked。 }
  if not AcquireLock(LockFile) then
  begin
    AFailed := MakeFailed(kWorktreeOpRemoveWorktree,
      'failed to acquire worktree lock', recRetryWithForce);
    FStore.LogEvent('ERROR', 'REMOVE_ERROR', AId, AFailed.Error);
    Exit;
  end;
  try
    Result := RemoveWorktreeLocked(AId, AFailed);
  finally
    LockFile := nil;
  end;
end;

function TWorktreeLifecycle.RemoveWorktreeLocked(const AId: string;
  out AFailed: TWorktreeOpFailed): Boolean;
var
  WtPath: string;
begin
  Result := False;
  AFailed := Default(TWorktreeOpFailed);

  if AId = '' then
  begin
    AFailed := MakeFailed(kWorktreeOpRemoveWorktree, 'worktree id required', recNone);
    Exit;
  end;

  FStore.LogEvent('INFO', 'REMOVE_START', AId, '');
  if FWtExt = nil then
  begin
    try
      FWtExt := FRepo as IGitWorktreeExt;
    except
      AFailed := MakeFailed(kWorktreeOpRemoveWorktree,
        'IGitWorktreeExt not available', recRegisterLifecycle);
      FStore.LogEvent('ERROR', 'REMOVE_ERROR', AId, AFailed.Error);
      Exit;
    end;
  end;

  { 锁由调用方持有（公开 Remove 或 GC）。 }
  begin
    { S7 CancelToken：删除前检查 }
    if CheckCancelled(kWorktreeOpRemoveWorktree, AFailed) then
    begin
      FStore.LogEvent('WARN', 'REMOVE_CANCELLED', AId, AFailed.Error);
      Exit;
    end;

    WtPath := PathJoin([EnsureManagedBase, AId]);

    { S1 安全：路径逃逸防护 }
    if not IsPathInManagedBase(WtPath) then
    begin
      AFailed := MakeFailed(kWorktreeOpRemoveWorktree,
        'worktree path escapes managed directory: ' + WtPath,
        recCheckPermissions);
      FStore.LogEvent('ERROR', 'REMOVE_ERROR', AId, AFailed.Error);
      Exit;
    end;

    { S5 三级降级：capture-first（先删文件再 prune 元数据） }

    { Level 1: 先删工作目录文件 }
    if DirectoryExists(WtPath) then
    begin
      if not RemoveWithForceRm(WtPath) then
      begin
        { Level 2: libgit2 prune（可能解锁 git 元数据锁） }
        RemoveWithLibgit2(AId);
        { 重试删除目录 }
        if not RemoveWithForceRm(WtPath) then
        begin
          { Level 3: git CLI --force 兜底 }
          if not RemoveWithGitForce(AId) then
          begin
            AFailed := MakeFailed(kWorktreeOpRemoveWorktree,
              'failed to remove worktree after 3-level fallback: ' + WtPath,
              recRetryWithForce);
            FStore.LogEvent('ERROR', 'REMOVE_ERROR', AId, AFailed.Error);
            Exit;
          end;
        end;
      end;
    end;

    { Level 1: prune git worktree 元数据 }
    RemoveWithLibgit2(AId);
    { prune 失败不致命：目录已删，git 元数据会后续 GC }

    { 清理 active 记录 }
    if FActiveName = AId then
    begin
      FActiveName := '';
      FActivePath := '';
      FActiveBaseRef := '';
    end;

    { S4 持久化：删除注册表条目
      S26 检查返回值：失败记 WARN 不阻塞（文件已删，元数据残留 gc/prune 兜底） }
    if FStore <> nil then
      if not FStore.Delete(AId) then
        FStore.LogEvent('WARN', 'STORE_DELETE_FAILED', AId, 'post remove');

    Result := True;
    FStore.LogEvent('INFO', 'REMOVE_OK', AId, '');
  end;
end;

function TWorktreeLifecycle.BindWorktree(const AId: string;
  out AFailed: TWorktreeOpFailed): Boolean;
var
  Entry: TWorktreeEntry;
begin
  Result := False;
  AFailed := Default(TWorktreeOpFailed);
  if not FindWorktree(AId, Entry) then
  begin
    AFailed := MakeFailed('BindWorktree', 'unknown worktree id: ' + AId);
    FStore.LogEvent('WARN', 'BIND_UNKNOWN', AId, '');
    Exit;
  end;
  FActiveName := Entry.Id;
  FActivePath := Entry.Path;
  FActiveBaseRef := Entry.BaseRef;
  { S26 检查返回值：Touch 失败记 WARN 不阻塞（绑定已落定，GC 时钟容忍旧值） }
  if (FStore <> nil) and not FStore.Touch(AId) then
    FStore.LogEvent('WARN', 'STORE_TOUCH_FAILED', AId, 'post bind');
  FStore.LogEvent('INFO', 'BIND_OK', AId, '');
  Result := True;
end;

function TWorktreeLifecycle.Apply(AMode: TApplyMode;
  out AFailed: TWorktreeOpFailed): Boolean;
var
  Out: TProcessOutput;
  PatchDir, PatchPath: string;
  LockFile: IFile;
  LRepo: nextpas.core.git.IGitRepository;
  LWtExt: IGitWorktreeExt;
  LWtMgr: IGitManager;
begin
  Result := False;
  AFailed := Default(TWorktreeOpFailed);

  FStore.LogEvent('INFO', 'APPLY_START', FActiveName,
    'mode=' + ApplyModeToStr(AMode));

  { S28 进程内线程安全：Apply 与并发 Remove/GC 竞争需加锁 }
  if not AcquireLock(LockFile) then
  begin
    AFailed := MakeFailed(kWorktreeOpApply,
      'failed to acquire worktree lock', recRetryWithForce);
    FStore.LogEvent('ERROR', 'APPLY_ERROR', FActiveName, AFailed.Error);
    Exit;
  end;
  try
    { S7 CancelToken：Apply 前检查 }
    if CheckCancelled(kWorktreeOpApply, AFailed) then
    begin
      FStore.LogEvent('WARN', 'APPLY_CANCELLED', FActiveName, AFailed.Error);
      Exit;
    end;

    case AMode of
    amCommits:
      begin
        { L1 commits：在 worktree 中提交当前 staged 变更 }
        { H10（2026-11-26 全仓审查）：**必须要求活动工作树**。
          根因：本分支用 FWtExt（= FRepo as IGitWorktreeExt，而 FRepo 是
          GitMainRoot 打开的**主仓**）直接 CommitOnHead，且与 amPatch 不同
          **不校验 FActivePath** ⇒ 无活动绑定时把主工作树里所有已 staged 的
          无关改动提交到主仓当前分支（生成 "code888 apply (L1 commits)"），
          工作树零提交、用户主分支被静默污染。
          修法：与 amPatch 同款前置校验 fail-closed（recAttachFirst）。 }
        if FActivePath = '' then
        begin
          AFailed := MakeFailed(kWorktreeOpApply,
            'L1 commits requires active worktree (Bind first)', recAttachFirst);
          FStore.LogEvent('ERROR', 'APPLY_ERROR', FActiveName, AFailed.Error);
          Exit;
        end;
        { H10 核心修法：**必须提交到工作树自己的分支**。
          为什么不用 FWtExt.CommitOnHead：`FRepo` 是 GitMainRoot 打开的主仓；
          实测即便在**工作树路径**另开 core 仓库句柄，其 CommitOnHead 仍会让
          主仓 HEAD 前进（libgit2 侧 worktree index/HEAD 解析问题，属 core 域）。
          git CLI 语义正确（工作树提交不动主仓 HEAD），且本函数其它模式
          （amPatch / remove）已在用 GitRunIn，故此处同源走 CLI。 }
        Out := GitRunIn(GitExecutablePath,
          ['-c', 'user.name=code888', '-c', 'user.email=code888@local',
           'commit', '-m', 'code888 apply (L1 commits)'], FActivePath);
        if Out.ExitCode <> 0 then
        begin
          { S3 结构化：冲突时 recResolveConflicts，父编排层可驱动交互 }
          if Pos('conflict', LowerCase(Out.StdErr + Out.StdOut)) > 0 then
            AFailed := MakeFailed(kWorktreeOpApply,
              'L1 commit failed (conflicts): ' + Trim(Out.StdErr),
              recResolveConflicts)
          else
            AFailed := MakeFailed(kWorktreeOpApply,
              'L1 commit failed: ' + Trim(Out.StdErr), recNone);
          FStore.LogEvent('ERROR', 'APPLY_ERROR', FActiveName, AFailed.Error);
        end
        else
        begin
          Result := True;
          FStore.LogEvent('INFO', 'APPLY_OK', FActiveName, 'mode=commits');
        end;
      end;
    amPatch:
      begin
        { L2 patch：生成 worktree 相对 base_ref 的 diff patch 文件
          对照 codex apply_patch（文本 patch 提取/应用）
          超越：patch 存储在仓库内 .code888/patches/，自包含
          用 git CLI（git diff），与 copy/cow/remove 的 git CLI 路径一致 }
        if FActivePath = '' then
        begin
          AFailed := MakeFailed(kWorktreeOpApply,
            'L2 patch requires active worktree (Bind first)', recAttachFirst);
          FStore.LogEvent('ERROR', 'APPLY_ERROR', FActiveName, AFailed.Error);
          Exit;
        end;
        Out := GitRunIn(GitExecutablePath,
          ['diff', FActiveBaseRef, 'HEAD'], FActivePath);
        if Out.ExitCode <> 0 then
        begin
          AFailed := MakeFailed(kWorktreeOpApply,
            'L2 git diff failed: ' + Out.Stderr, recVerifyRef);
          FStore.LogEvent('ERROR', 'APPLY_ERROR', FActiveName, AFailed.Error);
          Exit;
        end;
        if Out.Stdout = '' then
        begin
          AFailed := MakeFailed(kWorktreeOpApply,
            'L2 patch empty (no changes since base_ref)', recNone);
          FStore.LogEvent('WARN', 'APPLY_EMPTY', FActiveName, '');
          Exit;
        end;
        { 存储 patch 到 .code888/patches/<active_name>.patch }
        PatchDir := PathJoin([FRepoRoot, '.code888', 'patches']);
        if not DirectoryExists(PatchDir) then
          MkdirAll(PatchDir, PermDirDefault);
        PatchPath := PathJoin([PatchDir, FActiveName + '.patch']);
        WriteFileText(PatchPath, Out.Stdout, PermDefault);
        FStore.LogEvent('INFO', 'APPLY_L2_PATCH', FActiveName,
          'patch=' + PatchPath + ' bytes=' + IntToStr(Length(Out.Stdout)));
        Result := True;
        FStore.LogEvent('INFO', 'APPLY_OK', FActiveName, 'mode=patch');
      end;
    amDirty:
      begin
        { L3 dirty 默认关（D26）
          S3 结构化：recEnableDirty 提示用户如何启用 }
        AFailed := MakeFailed(kWorktreeOpApply,
          'L3 dirty mode disabled by default (D26)',
          recEnableDirty);
        FStore.LogEvent('WARN', 'APPLY_DIRTY_DISABLED', FActiveName, '');
      end;
    amThreeWay:
      begin
        { S24 三方合并补完：逐文件 git merge-file --diff3
          对照 grok apply_three_way_merge
          1. git diff --name-only base_ref..HEAD 取变更文件
          2. 逐文件：git show <base>:<path> → temp_base
             worktree file = ours, git show HEAD:<path> = temp_theirs
          3. git merge-file --diff3 ours base theirs
             exit 0=干净 1=冲突 >1=错误
          4. 冲突填 AFailed.Conflicts + recResolveConflicts }
        if FActivePath = '' then
        begin
          AFailed := MakeFailed(kWorktreeOpApply,
            'three-way merge requires active worktree (Bind first)', recAttachFirst);
          FStore.LogEvent('ERROR', 'APPLY_ERROR', FActiveName, AFailed.Error);
          Exit;
        end;
        if FActiveBaseRef = '' then
        begin
          AFailed := MakeFailed(kWorktreeOpApply,
            'three-way merge requires base_ref (CreateWorktree sets it)', recVerifyRef);
          FStore.LogEvent('ERROR', 'APPLY_ERROR', FActiveName, AFailed.Error);
          Exit;
        end;
        Out := GitRunIn(GitExecutablePath,
          ['diff', '--name-only', FActiveBaseRef, 'HEAD'], FActivePath);
        if Out.ExitCode <> 0 then
        begin
          AFailed := MakeFailed(kWorktreeOpApply,
            'three-way: git diff --name-only failed: ' + Out.Stderr, recVerifyRef);
          FStore.LogEvent('ERROR', 'APPLY_ERROR', FActiveName, AFailed.Error);
          Exit;
        end;
        if Out.Stdout = '' then
        begin
          AFailed := MakeFailed(kWorktreeOpApply,
            'three-way: no changes since base_ref', recNone);
          FStore.LogEvent('WARN', 'APPLY_EMPTY', FActiveName, '');
          Exit;
        end;
        { 逐文件三方合并 }
        Result := DoThreeWayMerge(Out.Stdout, FActiveBaseRef, FActivePath,
          AFailed);
        if Result then
          FStore.LogEvent('INFO', 'APPLY_OK', FActiveName, 'mode=three_way')
        else if Length(AFailed.Conflicts) > 0 then
          FStore.LogEvent('WARN', 'APPLY_CONFLICTS', FActiveName,
            'count=' + IntToStr(Length(AFailed.Conflicts)))
        else
          FStore.LogEvent('ERROR', 'APPLY_ERROR', FActiveName, AFailed.Error);
      end;
    end;
  finally
    LockFile := nil;
  end;
end;

function TWorktreeLifecycle.GetActiveName: string;
begin
  if FExtImpl <> nil then Result := FExtImpl.GetActiveName else Result := FActiveName;
end;

function TWorktreeLifecycle.GetActivePath: string;
begin
  if FExtImpl <> nil then Result := FExtImpl.GetActivePath else Result := FActivePath;
end;

function TWorktreeLifecycle.CreateSubagentWorktree(const AName, ARef,
  AMaterializer: string; out AId, APath, ABaseRef: string;
  out AFailed: TWorktreeOpFailed): Boolean;
begin
  if FExtImpl <> nil then Result := FExtImpl.CreateSubagentWorktree(AName, ARef, AMaterializer, AId, APath, ABaseRef, AFailed)
  else begin Result := False; AFailed := MakeFailed('CreateSubagentWorktree', 'ext not available', recNone); end;
end;

function TWorktreeLifecycle.ListWorktrees: TWorktreeEntryArray;
begin
  if FRegImpl <> nil then Result := FRegImpl.ListWorktrees
  else if FStore <> nil then Result := FStore.List else SetLength(Result, 0);
end;

function TWorktreeLifecycle.FindWorktree(const AId: string;
  out AEntry: TWorktreeEntry): Boolean;
begin
  if FRegImpl <> nil then Result := FRegImpl.FindWorktree(AId, AEntry)
  else if FStore <> nil then Result := FStore.Find(AId, AEntry)
  else begin AEntry := Default(TWorktreeEntry); Result := False; end;
end;

function TWorktreeLifecycle.CollectGarbage(AMaxAgeMs: UInt64;
  AKinds: array of TWorktreeKind;
  out ACollected: TWorktreeEntryArray): Boolean;
begin
  if FRegImpl <> nil then Result := FRegImpl.CollectGarbage(AMaxAgeMs, AKinds, ACollected)
  else begin Result := False; SetLength(ACollected, 0); end;
end;

function TWorktreeLifecycle.CollectGarbageEx(ADefaultMaxAgeMs: UInt64;
  const AMaxAgeByKind: TKindMaxAgeArray;
  ASkipKinds: array of TWorktreeKind;
  out ACollected: TWorktreeEntryArray): Boolean;
begin
  if FRegImpl <> nil then Result := FRegImpl.CollectGarbageEx(ADefaultMaxAgeMs, AMaxAgeByKind, ASkipKinds, ACollected)
  else begin Result := False; SetLength(ACollected, 0); end;
end;

function TWorktreeLifecycle.MaybeAutoGc(AMaxAgeMs: UInt64; AThrottleMs: UInt64;
  AKinds: array of TWorktreeKind;
  out ACollected: TWorktreeEntryArray): Boolean;
begin
  if FRegImpl <> nil then Result := FRegImpl.MaybeAutoGc(AMaxAgeMs, AThrottleMs, AKinds, ACollected)
  else begin Result := False; SetLength(ACollected, 0); end;
end;

function TWorktreeLifecycle.RefreshOnBoot(out AResult: TRefreshResult): Boolean;
begin
  if FRegImpl <> nil then Result := FRegImpl.RefreshOnBoot(AResult)
  else begin Result := False; AResult := Default(TRefreshResult); end;
end;

function TWorktreeLifecycle.AdoptOrphan(const AId: string;
  out AFailed: TWorktreeOpFailed): Boolean;
begin
  if FExtImpl <> nil then Result := FExtImpl.AdoptOrphan(AId, AFailed)
  else begin Result := False; AFailed := MakeFailed(kWorktreeOpAdoptOrphan, 'ext not available', recNone); end;
end;

function TWorktreeLifecycle.SnapshotWorktree(const AId: string;
  out AFailed: TWorktreeOpFailed): Boolean;
begin
  if FExtImpl <> nil then Result := FExtImpl.SnapshotWorktree(AId, AFailed)
  else begin Result := False; AFailed := MakeFailed(kWorktreeOpSnapshotWorktree, 'ext not available', recNone); end;
end;

function TWorktreeLifecycle.RehydrateFromSnapshot(const AId: string;
  out AFailed: TWorktreeOpFailed): Boolean;
begin
  if FExtImpl <> nil then Result := FExtImpl.RehydrateFromSnapshot(AId, AFailed)
  else begin Result := False; AFailed := MakeFailed(kWorktreeOpRehydrateFromSnapshot, 'ext not available', recNone); end;
end;

end.
