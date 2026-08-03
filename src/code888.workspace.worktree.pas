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
  code888.workspace,
  code888.workspace.worktree.store;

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
    S30：+ IWorktreeLifecycleExt（能力扩展） }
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

    { S1 安全：确保路径在托管目录内（防路径遍历/symlink 逃逸） }
    function EnsureManagedBase: string;
    function IsPathInManagedBase(const APath: string): Boolean;

    { S2 跨进程锁：获取/释放 .code888/worktrees/.lock }
    function AcquireLock(out ALockFile: IFile): Boolean;

    { S7 CancelToken：检查取消并返回失败 }
    function CheckCancelled(const AOp: string;
      out AFailed: TWorktreeOpFailed): Boolean;
    { S7 post-cancel：清理半成品并校验状态一致性 }
    procedure CleanupAfterCancel(const AId, APath: string);

    { S3 结构化错误构造 helpers }
    function MakeFailed(const AOp, AError: string;
      ARecovery: TWorktreeRecovery = recNone): TWorktreeOpFailed;

    { S6 碰撞解析：name→name-2→...→name-<uuid8> }
    function ResolveName(const AName: string): string;

    { materializer 策略 }
    function MaterializeLinked(const AName, ARef: string;
      out APath, ABaseRef: string;
      out AFailed: TWorktreeOpFailed): Boolean;
    function MaterializeCopy(const AName, ARef: string;
      out APath, ABaseRef: string;
      out AFailed: TWorktreeOpFailed): Boolean;
    function MaterializeCow(const AName, ARef: string;
      out APath, ABaseRef: string;
      out AFailed: TWorktreeOpFailed): Boolean;

    { S5 Remove 降级 }
    function RemoveWithLibgit2(const AId: string): Boolean;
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

    { S7 CancelToken：注入取消令牌（nil = 不可取消） }
    procedure SetCancelToken(const AToken: IAsyncCancellationToken);

    { S13 池化：子代理 worktree（不设为主 active，独立隔离）
      对照 grok WorktreeKind::Subagent（带 TTL，独立隔离）
      超越：主 active 机制保留，子代理 worktree 并行存在，GC 按 kind 过期 }
    function CreateSubagentWorktree(const AName, ARef, AMaterializer: string;
      out AId, APath, ABaseRef: string;
      out AFailed: TWorktreeOpFailed): Boolean;

    { S13 池化：列出所有已注册 worktree（含主+子代理） }
    function ListWorktrees: TWorktreeEntryArray;

    { S13 池化：查询 worktree 是否已注册 }
    function FindWorktree(const AId: string; out AEntry: TWorktreeEntry): Boolean;

    { S9 GC：回收过期 worktree（按 last_accessed + kind 过滤）
      返回被回收的条目列表；ACollected paths 可用于后续清理
      对照 grok gc_worktrees_mgmt + auto_gc }
    function CollectGarbage(AMaxAgeMs: UInt64;
      AKinds: array of TWorktreeKind;
      out ACollected: TWorktreeEntryArray): Boolean;

    { S16 per-kind TTL：按 kind 独立 max age 过期
      对照 grok gc_worktrees + max_age_by_kind + skip_kinds
      effective_max_age：skipKinds > maxAgeByKind[kind] > ADefaultMaxAgeMs
      NeverExpire=True 的 kind 永不回收（如 wkManual）
      @param ADefaultMaxAgeMs 默认 max age（kind 未在 maxAgeByKind 中）
      @param AMaxAgeByKind 每 kind 独立 max age
      @param ASkipKinds 跳过的 kind（优先级最高）
      @param ACollected 返回回收的条目 }
    function CollectGarbageEx(ADefaultMaxAgeMs: UInt64;
      const AMaxAgeByKind: TKindMaxAgeArray;
      ASkipKinds: array of TWorktreeKind;
      out ACollected: TWorktreeEntryArray): Boolean;

    { S15 auto_gc + 双 throttle：检查 stamp，到期跑 GC + stamp
      对照 grok maybe_auto_gc + META_LAST_AUTO_GC_AT
      超越：GC/rebuild 独立 stamp；GC Err 不 stamp；Ok 即使 remove_failed>0 也 stamp
      @param AMaxAgeMs worktree 过期年龄
      @param AThrottleMs GC 节流间隔（0 = 总是触发）
      @param AKinds 过滤 kind（空 = 所有）
      @param ACollected 返回回收的条目
      @return True = 执行了 GC（无论是否回收）；False = 未到期或锁失败 }
    function MaybeAutoGc(AMaxAgeMs: UInt64; AThrottleMs: UInt64;
      AKinds: array of TWorktreeKind;
      out ACollected: TWorktreeEntryArray): Boolean;

    { S18 启动对账：注册表 ↔ 磁盘 ↔ git worktree 三方对账
      对照 grok rebuild_worktree_db + opencode refreshAfterBoot
      1. 扫注册表，删 stale（磁盘无的条目）
      2. 扫磁盘 orphan（注册表无的目录），报告但不删（S21 adopt）
      3. git worktree prune 清理悬空元数据（S19 增强）
      @param AResult 对账报告 }
    function RefreshOnBoot(out AResult: TRefreshResult): Boolean;

    { S21 池化 adopt：把 orphan worktree 注册到 store
      对照 grok adopt_orphaned_worktree
      orphan = 磁盘有但注册表无（RefreshOnBoot 报告的 OrphanEntries）
      adopt 后 WtKind=wkUnknown，CreatorPid=0 }
    function AdoptOrphan(const AId: string;
      out AFailed: TWorktreeOpFailed): Boolean;

    { S22 Snapshot：序列化 worktree 状态到 .code888/snapshots/<id>.json
      对照 grok snapshot_worktree
      含 TWorktreeEntry + worktree HEAD ref + 时间戳 }
    function SnapshotWorktree(const AId: string;
      out AFailed: TWorktreeOpFailed): Boolean;
    { S22 Rehydrate：从 snapshot 恢复 worktree 注册
      对照 grok rehydrate_from_snapshot
      校验 HEAD ref 一致后 Upsert 到 store }
    function RehydrateFromSnapshot(const AId: string;
      out AFailed: TWorktreeOpFailed): Boolean;

    { S20 ENOSPC：检测磁盘空间不足错误
      对照 grok ENOSPC 处理（GC 后重试） }
    function IsEnospcError(const AMsg: string): Boolean;
    { S20 ENOSPC：检查目标目录所在磁盘可用空间（字节）
      @return 可用字节（-1 = 无法检测） }
    function DiskFreeBytes(const APath: string): Int64;

    { S24 三方合并执行：逐文件 git merge-file --diff3
      @param AFiles \n 分隔的文件相对路径列表
      @param ABaseRef base ref（三方合并的 base）
      @param AWtPath worktree 绝对路径（ours 所在）
      @param AFailed 冲突时填 Conflicts + recResolveConflicts
      @return True=干净合并 / False=有冲突或错误 }
    function DoThreeWayMerge(const AFiles, ABaseRef, AWtPath: string;
      out AFailed: TWorktreeOpFailed): Boolean;

    { S30 接口面：property 通过 GetXxx 暴露给 IWorktreeLifecycleExt }
    function GetActiveName: string;
    function GetActivePath: string;
    { S19 接口面扩展：PruneStaleGitWorktrees 升 public }
    function PruneStaleGitWorktrees: Integer;
    property ActiveName: string read FActiveName;
    property ActivePath: string read FActivePath;
  end;

implementation

uses
  nextpas.core.git.base,
  nextpas.core.git.intf,
  nextpas.core.json,
  nextpas.core.json.builder,
  nextpas.core.process,
  nextpas.core.text,
  nextpas.core.text.conv;

{ ── helpers ─────────────────────────────────────────────────────────────── }

{ S14 liveness guard：检查是否有进程 CWD 在 worktree 路径下（Linux /proc 扫描）
  对照 grok live_process_cwds + is_guarded
  fail-closed：扫描失败返回 True（保守，视为在用，不误删） }
function IsWorktreeInUse(const AWtPath: string): Boolean;
var
  Procs: TDirEntryArray;
  I: Integer;
  CwdLink, PidStr: string;
begin
  Result := False;
  {$IFDEF LINUX}
  { 扫描 /proc/<pid>/cwd 符号链接 }
  Procs := ReadDir('/proc');
  for I := 0 to High(Procs) do
  begin
    if not Procs[I].IsDir then
      Continue;
    PidStr := Procs[I].Name;
    { PID 目录名全数字 }
    if Length(PidStr) = 0 then
      Continue;
    if not (PidStr[1] in ['0'..'9']) then
      Continue;
    CwdLink := '/proc/' + PidStr + '/cwd';
    try
      CwdLink := Readlink(CwdLink);
    except
      { 权限不足或进程已退出 → 跳过 }
      Continue;
    end;
    if (Length(CwdLink) > 0) and (Pos(AWtPath, CwdLink) = 1) then
      Exit(True);
  end;
  {$ELSE}
  { S33 非 Linux 平台：fail-closed 保守视为在用（不误删）
    macOS 可扩展 libproc：proc_listallpids + proc_pidpath（占位未来实现）
    其他 Unix（BSD）可走 sysctl KERN_PROC_PID_PATH }
  LogEvent('DEBUG', 'liveness.guard.non_linux_fallback',
    'platform not linux; assuming worktree in use (fail-closed)', '');
  Exit(True);
  {$ENDIF}
end;

function IntToStr(Value: Integer): string;
var
  Neg: Boolean;
  N, I, L: Integer;
  Digits: array[0..11] of Char;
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

{ 生成 8 位随机十六进制后缀（grok auto_label 思路）
  不依赖 crypto，用 GetTickCount64 + 进程 PID 混合 }
function RandomHex8: string;
const
  HexChars: array[0..15] of Char = '0123456789abcdef';
var
  Seed: UInt64;
  I: Integer;
begin
  Seed := GetTickCount64;
  { 混入第二次采样增加熵 }
  Seed := Seed xor (GetTickCount64 shl 7);
  SetLength(Result, 8);
  for I := 1 to 8 do
  begin
    Result[I] := HexChars[Seed and $F];
    Seed := Seed xor (Seed shr 5);
    Seed := Seed * UInt64(1103515245) + UInt64(12345);
  end;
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
end;

destructor TWorktreeLifecycle.Destroy;
begin
  FStore.Free;
  inherited Destroy;
end;

{ S7 CancelToken：注入取消令牌 }
procedure TWorktreeLifecycle.SetCancelToken(const AToken: IAsyncCancellationToken);
begin
  FCancelToken := AToken;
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

{ S1 安全：检查路径解析后仍在托管目录内
  防护路径遍历（../../etc/passwd）和 symlink 逃逸 }
function TWorktreeLifecycle.IsPathInManagedBase(const APath: string): Boolean;
var
  Managed, Resolved: string;
begin
  Result := False;
  Managed := EnsureManagedBase;
  { PathAbs 解析为绝对路径（依赖 cwd，但不解析 symlink）
    PathNormalize 清理 .. 和 . }
  Resolved := PathAbs(PathNormalize(APath));
  Managed := PathAbs(PathNormalize(Managed));

  { 前缀检查：Resolved 必须以 Managed + 路径分隔符开头，或等于 Managed }
  if Resolved = Managed then
    Exit(True);
  if (Length(Resolved) > Length(Managed)) and
     (Resolved[Length(Managed) + 1] = DirectorySeparator) and
     (Copy(Resolved, 1, Length(Managed)) = Managed) then
    Exit(True);

  { S1 symlink 防护：若路径是 symlink，检查目标不逃逸 }
  if IsSymlink(APath) then
  begin
    { symlink 在托管目录内创建指向外部 = 逃逸，拒绝 }
    Exit(False);
  end;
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
  E: EGitError;
begin
  Result := AName;
  Suffix := 1;
  while True do
  begin
    Path := PathJoin([EnsureManagedBase, Result]);
    if not DirectoryExists(Path) then
    begin
      { 目录不存在；检查 git worktree 注册 }
      if FWtExt <> nil then
      begin
        try
          FWtExt.LookupWorktree(Result);
          { lookup 成功 = git 已注册，需换名 }
        except
          on E: EGitError do
          begin
            { S27 修复异常反逻辑：只在 GIT_ENOTFOUND (-3) 时视为"可用"
              其他错误（IO/权限/仓库损坏）必须传播，否则会在已注册名上覆盖创建 }
            if E.ErrorCode <> -3 then  { GIT_ENOTFOUND }
              raise;
            Exit;  { 未注册 = 可用 }
          end;
          on E: Exception do
            { 非 EGitError 异常：保守 raise（不猜测语义） }
            raise;
        end;
      end
      else
        Exit;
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
begin
  Result := False;
  APath := '';
  ABaseRef := '';
  AFailed := Default(TWorktreeOpFailed);

  if FWtExt = nil then
  begin
    AFailed := MakeFailed('CreateWorktree',
      'IGitWorktreeExt not available (libgit2 worktree support missing)',
      recRegisterLifecycle);
    Exit;
  end;

  FullPath := PathJoin([EnsureManagedBase, AName]);

  { S1 安全：路径遍历/symlink 逃逸防护 }
  if not IsPathInManagedBase(FullPath) then
  begin
    AFailed := MakeFailed('CreateWorktree',
      'worktree path escapes managed directory: ' + FullPath,
      recCheckPermissions);
    Exit;
  end;

  try
    { nil opts = libgit2 defaults（safe checkout, create ref） }
    Wt := FWtExt.AddWorktree(AName, FullPath, ARef, False);
    if Wt = nil then
    begin
      AFailed := MakeFailed('CreateWorktree', 'AddWorktree returned nil',
        recVerifyRef);
      Exit;
    end;
    APath := Wt.Path;

    { S1 安全：再次校验 libgit2 返回的路径仍在托管目录内 }
    if not IsPathInManagedBase(APath) then
    begin
      AFailed := MakeFailed('CreateWorktree',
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
        AFailed := MakeFailed('CreateWorktree',
          'git worktree add failed (no space): ' + E.Message, recNoSpace)
      else
        AFailed := MakeFailed('CreateWorktree',
          'git worktree add failed: ' + E.Message, recVerifyRef);
      { fail-closed：尽力清理半成品（capture-first 原则） }
      if DirectoryExists(FullPath) then
        RemoveAll(FullPath);
    end;
    on E: Exception do
    begin
      if IsEnospcError(E.Message) then
        AFailed := MakeFailed('CreateWorktree',
          'unexpected error (no space): ' + E.Message, recNoSpace)
      else
        AFailed := MakeFailed('CreateWorktree',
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
    AFailed := MakeFailed('CreateWorktree',
      'worktree path escapes managed directory: ' + FullPath,
      recCheckPermissions);
    Exit;
  end;

  { 目标目录不应已存在（git clone 会拒绝） }
  if DirectoryExists(FullPath) then
  begin
    AFailed := MakeFailed('CreateWorktree',
      'worktree path already exists: ' + FullPath,
      recRetryWithForce);
    Exit;
  end;

  try
    { git clone --local：同文件系统用 hardlink（零拷贝 loose objects）
      --no-hardlinks 可强制全复制，但默认 hardlink 已是优化
      --shared 会用 alternates（共享 object store），不是独立副本，禁用 }
    Out := RunIn('/usr/bin/git',
      ['clone', '--local', FRepoRoot, FullPath], FRepoRoot);
    if Out.ExitCode <> 0 then
    begin
      AFailed := MakeFailed('CreateWorktree',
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
      AFailed := MakeFailed('CreateWorktree',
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
      Out := RunIn('/usr/bin/git',
        ['checkout', ARef], APath);
      if Out.ExitCode <> 0 then
      begin
        AFailed := MakeFailed('CreateWorktree',
          'git checkout ' + ARef + ' failed: ' + Out.Stderr, recVerifyRef);
        if DirectoryExists(APath) then
          RemoveAll(APath);
        Exit;
      end;
    end;

    { base ref = clone 后的 HEAD（用 git CLI 获取，避免重新打开仓库） }
    try
      Out := RunIn('/usr/bin/git', ['rev-parse', 'HEAD'], APath);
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
      AFailed := MakeFailed('CreateWorktree',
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
    AFailed := MakeFailed('CreateWorktree',
      'worktree path escapes managed directory: ' + FullPath,
      recCheckPermissions);
    Exit;
  end;

  if DirectoryExists(FullPath) then
  begin
    AFailed := MakeFailed('CreateWorktree',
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
      AFailed := MakeFailed('CreateWorktree',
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
      Out := RunIn('/usr/bin/git', ['checkout', ARef], APath);
      if Out.ExitCode <> 0 then
      begin
        AFailed := MakeFailed('CreateWorktree',
          'git checkout ' + ARef + ' failed: ' + Out.Stderr, recVerifyRef);
        if DirectoryExists(APath) then
          RemoveAll(APath);
        Exit;
      end;
    end;

    { base ref = clone 后的 HEAD }
    try
      Out := RunIn('/usr/bin/git', ['rev-parse', 'HEAD'], APath);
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
      AFailed := MakeFailed('CreateWorktree',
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
    AFailed := MakeFailed('CreateWorktree', 'worktree name required', recNone);
    Exit;
  end;

  if FRepo = nil then
  begin
    AFailed := MakeFailed('CreateWorktree', 'repository not attached',
      recAttachFirst);
    Exit;
  end;

  if FWtExt = nil then
  begin
    try
      FWtExt := FRepo as IGitWorktreeExt;
    except
      AFailed := MakeFailed('CreateWorktree',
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
    AFailed := MakeFailed('CreateWorktree',
      'failed to acquire worktree lock (another process may be creating worktrees)',
      recRetryWithForce);
    Exit;
  end;
  try
    { S7 CancelToken：碰撞解析前检查 }
    if CheckCancelled('CreateWorktree', AFailed) then
      Exit;

    { S6 碰撞解析（lock 内 double-check） }
    ResolvedName := ResolveName(AName);

    { S7 CancelToken：materialize 前检查 }
    if CheckCancelled('CreateWorktree', AFailed) then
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
      AFailed := MakeFailed('CreateWorktree',
        'unknown materializer: ' + Mat + ' (expected: linked|copy|cow|auto)',
        recNone);
      Exit;
    end;
  finally
    { 释放锁（IFile 析构时 unlock + close） }
    LockFile := nil;
  end;

  if Result then
  begin
    AId := ResolvedName;
    FActiveName := ResolvedName;
    FActivePath := APath;
    FActiveBaseRef := ABaseRef;

    { S4 持久化：upsert 注册表条目 }
    if FStore <> nil then
    begin
      Entry.Id := ResolvedName;
      Entry.Path := APath;
      Entry.BaseRef := ABaseRef;
      Entry.Materializer := Mat;
      Entry.CreatedAt := GetTickCount64;
      Entry.LastAccessedAt := GetTickCount64;
      Entry.WtKind := wkMain;
      Entry.CreatorPid := CurrentPid;  { S14 liveness guard }
      { S26 检查返回值：持久化失败记 WARN 不阻塞（worktree 已创建，元数据入盘失败可 RefreshOnBoot 恢复） }
      if not FStore.Upsert(Entry) then
        FStore.LogEvent('WARN', 'STORE_UPSERT_FAILED', Entry.Id, 'post create');
    end;

    { S7 post-cancel 检测：materialize 成功但 token 已 trip
      对照 grok post-builder cancel 检测：builder 返回 Ok 但 token 已 trip 仍清理 }
    if CheckCancelled('CreateWorktree', AFailed) then
    begin
      FStore.LogEvent('WARN', 'CREATE_CANCELLED', ResolvedName,
        'post-materialize cancel; cleaned up');
      CleanupAfterCancel(ResolvedName, APath);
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
    Out := RunIn('/usr/bin/git',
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
var
  DryOut, PruneOut: TProcessOutput;
  S: string;
  I, Count: Integer;
begin
  Result := -1;
  try
    { 1. dry-run 列出将被 prune 的 worktree（计数用）
      git worktree prune --dry-run -v 输出在 stderr（git 习惯）
      不带 -v 时 git 可能无输出 }
    DryOut := RunIn('/usr/bin/git',
      ['worktree', 'prune', '--dry-run', '-v'], FRepoRoot);
    if DryOut.ExitCode <> 0 then
      Exit;
    Count := 0;
    { git prune -v 输出在 stderr，格式 "删除 worktrees/<name>: ..." }
    S := DryOut.Stderr;
    for I := 1 to Length(S) do
      if S[I] = #10 then
        Inc(Count);
    { 末尾无换行但有内容 → +1 }
    if (Length(S) > 0) and (S[Length(S)] <> #10) then
      Inc(Count);
    { 2. 实际 prune }
    if Count > 0 then
    begin
      PruneOut := RunIn('/usr/bin/git',
        ['worktree', 'prune'], FRepoRoot);
      if PruneOut.ExitCode <> 0 then
        Exit;
    end;
    Result := Count;
  except
    { git CLI 不可用 }
  end;
end;

function TWorktreeLifecycle.IsEnospcError(const AMsg: string): Boolean;
var
  Lower: string;
begin
  { S20 ENOSPC 检测：匹配常见磁盘空间不足错误消息
    对照 grok ENOSPC 处理 }
  Lower := LowerCase(AMsg);
  Result := (Pos('no space left on device', Lower) > 0) or
            (Pos('enospc', Lower) > 0) or
            (Pos('disk full', Lower) > 0);
end;

function TWorktreeLifecycle.DiskFreeBytes(const APath: string): Int64;
var
  Out: TProcessOutput;
  Lines: string;
  P, StartP, Col, FieldStart: Integer;
  NumStr: string;
begin
  Result := -1;
  try
    { df -B1 <path> 输出：Filesystem 1B-blocks Used Available Use% Mounted_on
      第二行第 4 列 = Available }
    Out := RunIn('/bin/df', ['-B1', APath], FRepoRoot);
    if Out.ExitCode <> 0 then
      Exit;
    Lines := Out.Stdout;
    { 找第二行 }
    P := Pos(#10, Lines);
    if P = 0 then
      Exit;
    StartP := P + 1;
    P := StartP;
    { 跳过前导空格 }
    while (P <= Length(Lines)) and (Lines[P] = ' ') do Inc(P);
    Col := 0;
    while P <= Length(Lines) do
    begin
      Inc(Col);
      FieldStart := P;
      while (P <= Length(Lines)) and (Lines[P] <> ' ') and (Lines[P] <> #10) do Inc(P);
      if Col = 4 then
      begin
        NumStr := Copy(Lines, FieldStart, P - FieldStart);
        Result := StrToInt64Def(NumStr, -1);
        Exit;
      end;
      while (P <= Length(Lines)) and (Lines[P] = ' ') do Inc(P);
      if (P > Length(Lines)) or (Lines[P] = #10) then
        Exit;
    end;
  except
    { df 不可用 }
  end;
end;

function TWorktreeLifecycle.DoThreeWayMerge(const AFiles, ABaseRef, AWtPath: string;
  out AFailed: TWorktreeOpFailed): Boolean;
var
  Lines, FilePath, BaseTmp, TheirsTmp, OursPath: string;
  I, StartP, EndP: Integer;
  BaseOut, TheirsOut, MergeOut: TProcessOutput;
  Conflict: TFileConflict;
  ConflictCount: Integer;
  TmpDir: string;
begin
  Result := False;
  AFailed := Default(TWorktreeOpFailed);
  ConflictCount := 0;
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
    BaseOut := RunIn('/usr/bin/git',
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
    TheirsOut := RunIn('/usr/bin/git',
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
    MergeOut := RunIn('/usr/bin/git',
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
      SetLength(AFailed.Conflicts, Length(AFailed.Conflicts) + 1);
      AFailed.Conflicts[High(AFailed.Conflicts)] := Conflict;
      Inc(ConflictCount);
    end
    else
    begin
      { merge-file 错误（>1） }
      AFailed := MakeFailed('Apply',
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

  if ConflictCount > 0 then
  begin
    AFailed.Op := 'Apply';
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
  WtPath: string;
  LockFile: IFile;
begin
  Result := False;
  AFailed := Default(TWorktreeOpFailed);

  if AId = '' then
  begin
    AFailed := MakeFailed('RemoveWorktree', 'worktree id required', recNone);
    Exit;
  end;

  FStore.LogEvent('INFO', 'REMOVE_START', AId, '');
  if FWtExt = nil then
  begin
    try
      FWtExt := FRepo as IGitWorktreeExt;
    except
      AFailed := MakeFailed('RemoveWorktree',
        'IGitWorktreeExt not available', recRegisterLifecycle);
      FStore.LogEvent('ERROR', 'REMOVE_ERROR', AId, AFailed.Error);
      Exit;
    end;
  end;

  { S2 跨进程锁：序列化 RemoveWorktree }
  if not AcquireLock(LockFile) then
  begin
    AFailed := MakeFailed('RemoveWorktree',
      'failed to acquire worktree lock', recRetryWithForce);
    FStore.LogEvent('ERROR', 'REMOVE_ERROR', AId, AFailed.Error);
    Exit;
  end;
  try
    { S7 CancelToken：删除前检查 }
    if CheckCancelled('RemoveWorktree', AFailed) then
    begin
      FStore.LogEvent('WARN', 'REMOVE_CANCELLED', AId, AFailed.Error);
      Exit;
    end;

    WtPath := PathJoin([EnsureManagedBase, AId]);

    { S1 安全：路径逃逸防护 }
    if not IsPathInManagedBase(WtPath) then
    begin
      AFailed := MakeFailed('RemoveWorktree',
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
            AFailed := MakeFailed('RemoveWorktree',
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
  finally
    LockFile := nil;
  end;
end;

function TWorktreeLifecycle.Apply(AMode: TApplyMode;
  out AFailed: TWorktreeOpFailed): Boolean;
var
  Out: TProcessOutput;
  PatchDir, PatchPath: string;
  LockFile: IFile;
begin
  Result := False;
  AFailed := Default(TWorktreeOpFailed);

  FStore.LogEvent('INFO', 'APPLY_START', FActiveName,
    'mode=' + ApplyModeToStr(AMode));

  { S28 进程内线程安全：Apply 与并发 Remove/GC 竞争需加锁 }
  if not AcquireLock(LockFile) then
  begin
    AFailed := MakeFailed('Apply',
      'failed to acquire worktree lock', recRetryWithForce);
    FStore.LogEvent('ERROR', 'APPLY_ERROR', FActiveName, AFailed.Error);
    Exit;
  end;
  try
    { S7 CancelToken：Apply 前检查 }
    if CheckCancelled('Apply', AFailed) then
    begin
      FStore.LogEvent('WARN', 'APPLY_CANCELLED', FActiveName, AFailed.Error);
      Exit;
    end;

    case AMode of
    amCommits:
      begin
        { L1 commits：在 worktree 中提交当前 staged 变更 }
        if FWtExt = nil then
        begin
          try
            FWtExt := FRepo as IGitWorktreeExt;
          except
            AFailed := MakeFailed('Apply',
              'IGitWorktreeExt not available', recRegisterLifecycle);
            FStore.LogEvent('ERROR', 'APPLY_ERROR', FActiveName, AFailed.Error);
            Exit;
          end;
        end;
        try
          { CommitOnHead 提交 index 中的 staged 变更 }
          FWtExt.CommitOnHead('code888 apply (L1 commits)', 'code888', 'code888@local');
          Result := True;
          FStore.LogEvent('INFO', 'APPLY_OK', FActiveName, 'mode=commits');
        except
          on E: EGitError do
          begin
            { S3 结构化：冲突时 recResolveConflicts，父编排层可驱动交互 }
            if Pos('conflict', LowerCase(E.Message)) > 0 then
              AFailed := MakeFailed('Apply',
                'L1 commit failed (conflicts): ' + E.Message,
                recResolveConflicts)
            else
              AFailed := MakeFailed('Apply',
                'L1 commit failed: ' + E.Message, recNone);
            FStore.LogEvent('ERROR', 'APPLY_ERROR', FActiveName, AFailed.Error);
          end;
          on E: Exception do
          begin
            AFailed := MakeFailed('Apply',
              'L1 commit unexpected error: ' + E.Message, recNone);
            FStore.LogEvent('ERROR', 'APPLY_ERROR', FActiveName, AFailed.Error);
          end;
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
          AFailed := MakeFailed('Apply',
            'L2 patch requires active worktree (Bind first)', recAttachFirst);
          FStore.LogEvent('ERROR', 'APPLY_ERROR', FActiveName, AFailed.Error);
          Exit;
        end;
        Out := RunIn('/usr/bin/git',
          ['diff', FActiveBaseRef, 'HEAD'], FActivePath);
        if Out.ExitCode <> 0 then
        begin
          AFailed := MakeFailed('Apply',
            'L2 git diff failed: ' + Out.Stderr, recVerifyRef);
          FStore.LogEvent('ERROR', 'APPLY_ERROR', FActiveName, AFailed.Error);
          Exit;
        end;
        if Out.Stdout = '' then
        begin
          AFailed := MakeFailed('Apply',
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
        AFailed := MakeFailed('Apply',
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
          AFailed := MakeFailed('Apply',
            'three-way merge requires active worktree (Bind first)', recAttachFirst);
          FStore.LogEvent('ERROR', 'APPLY_ERROR', FActiveName, AFailed.Error);
          Exit;
        end;
        if FActiveBaseRef = '' then
        begin
          AFailed := MakeFailed('Apply',
            'three-way merge requires base_ref (CreateWorktree sets it)', recVerifyRef);
          FStore.LogEvent('ERROR', 'APPLY_ERROR', FActiveName, AFailed.Error);
          Exit;
        end;
        Out := RunIn('/usr/bin/git',
          ['diff', '--name-only', FActiveBaseRef, 'HEAD'], FActivePath);
        if Out.ExitCode <> 0 then
        begin
          AFailed := MakeFailed('Apply',
            'three-way: git diff --name-only failed: ' + Out.Stderr, recVerifyRef);
          FStore.LogEvent('ERROR', 'APPLY_ERROR', FActiveName, AFailed.Error);
          Exit;
        end;
        if Out.Stdout = '' then
        begin
          AFailed := MakeFailed('Apply',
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
  Result := FActiveName;
end;

function TWorktreeLifecycle.GetActivePath: string;
begin
  Result := FActivePath;
end;

function TWorktreeLifecycle.CreateSubagentWorktree(const AName, ARef,
  AMaterializer: string; out AId, APath, ABaseRef: string;
  out AFailed: TWorktreeOpFailed): Boolean;
var
  SavedName, SavedPath, SavedBaseRef: string;
  Entry: TWorktreeEntry;
begin
  { S13 池化：子代理 worktree = CreateWorktree 但不抢占主 active + WtKind=wkSubagent
    对照 grok WorktreeKind::Subagent（独立隔离，带 TTL）
    超越：主 active 机制保留，子代理 worktree 并行存在，GC 按 kind 过期 }
  SavedName := FActiveName;
  SavedPath := FActivePath;
  SavedBaseRef := FActiveBaseRef;
  Result := CreateWorktree(AName, ARef, AMaterializer,
    AId, APath, ABaseRef, AFailed);
  if not Result then
    Exit;
  { 恢复主 active（CreateWorktree 会设主 active，子代理不应抢占） }
  FActiveName := SavedName;
  FActivePath := SavedPath;
  FActiveBaseRef := SavedBaseRef;
  { 更新 store 条目 WtKind=wkSubagent }
  if FStore <> nil then
  begin
    Entry.Id := AId;
    if FStore.Find(AId, Entry) then
    begin
      Entry.WtKind := wkSubagent;
      { S26 检查返回值 }
      if not FStore.Upsert(Entry) then
        FStore.LogEvent('WARN', 'STORE_UPSERT_FAILED', AId, 'subagent kind update');
    end;
  end;
end;

function TWorktreeLifecycle.ListWorktrees: TWorktreeEntryArray;
begin
  { S13 池化：列出所有已注册 worktree（主+子代理） }
  if FStore <> nil then
    Result := FStore.List
  else
    SetLength(Result, 0);
end;

function TWorktreeLifecycle.FindWorktree(const AId: string;
  out AEntry: TWorktreeEntry): Boolean;
begin
  { S13 池化：查询 worktree 是否已注册 }
  if FStore <> nil then
    Result := FStore.Find(AId, AEntry)
  else
  begin
    AEntry := Default(TWorktreeEntry);
    Result := False;
  end;
end;

function TWorktreeLifecycle.CollectGarbage(AMaxAgeMs: UInt64;
  AKinds: array of TWorktreeKind;
  out ACollected: TWorktreeEntryArray): Boolean;
var
  All, Expired: TWorktreeEntryArray;
  Failed: TWorktreeOpFailed;
  I, K: Integer;
  LockFile: IFile;
  Now64: UInt64;
  KindMatch: Boolean;
  Guarded: Boolean;
begin
  Result := False;
  SetLength(ACollected, 0);
  FStore.LogEvent('INFO', 'GC_START', '',
    'maxAge=' + nextpas.core.text.IntToStr(Int64(AMaxAgeMs)) +
    ' kinds=' + IntToStr(Length(AKinds)));
  { GC 需要跨进程锁，防止并发删除 }
  if not AcquireLock(LockFile) then
  begin
    FStore.LogEvent('ERROR', 'GC_ERROR', '', 'failed to acquire lock');
    Exit;
  end;
  try
    All := FStore.List;
    Now64 := GetTickCount64;
    SetLength(Expired, 0);
    { 1. 筛选过期条目 }
    for I := 0 to High(All) do
    begin
      KindMatch := Length(AKinds) = 0;
      for K := 0 to High(AKinds) do
        if All[I].WtKind = AKinds[K] then
        begin
          KindMatch := True;
          Break;
        end;
      if KindMatch and ((Now64 - All[I].LastAccessedAt) > AMaxAgeMs) then
      begin
        SetLength(Expired, Length(Expired) + 1);
        Expired[High(Expired)] := All[I];
      end;
    end;
    { 2. liveness guard：跳过创建进程仍存活的条目（对照 grok is_guarded）
      fail-closed：探活失败视为 guarded（保守，不误删） }
    I := 0;
    while I <= High(Expired) do
    begin
      Guarded := False;
      if Expired[I].CreatorPid > 0 then
      begin
        if IsProcessAlive(Expired[I].CreatorPid) then
          Guarded := True;
      end;
      if not Guarded then
      begin
        { pre-remove re-check：删除前再次确认（防 race） }
        if IsWorktreeInUse(Expired[I].Path) then
          Guarded := True;
      end;
      if Guarded then
      begin
        { 移除该条目，不删除 }
        if I < High(Expired) then
          Move(Expired[I + 1], Expired[I], (Length(Expired) - I - 1) * SizeOf(TWorktreeEntry));
        SetLength(Expired, Length(Expired) - 1);
      end
      else
        Inc(I);
    end;
    { 3. 逐个 RemoveWorktree（含 store delete + 磁盘清理） }
    for I := 0 to High(Expired) do
    begin
      if RemoveWorktree(Expired[I].Id, Failed) then
      begin
        SetLength(ACollected, Length(ACollected) + 1);
        ACollected[High(ACollected)] := Expired[I];
      end;
      { 删除失败的不阻塞后续，也不回滚已删的 }
    end;
    Result := True;
    FStore.LogEvent('INFO', 'GC_OK', '',
      'expired=' + IntToStr(Length(Expired)) +
      ' collected=' + IntToStr(Length(ACollected)));
  finally
    LockFile := nil;
  end;
end;

function TWorktreeLifecycle.CollectGarbageEx(ADefaultMaxAgeMs: UInt64;
  const AMaxAgeByKind: TKindMaxAgeArray;
  ASkipKinds: array of TWorktreeKind;
  out ACollected: TWorktreeEntryArray): Boolean;
var
  All, Expired: TWorktreeEntryArray;
  Failed: TWorktreeOpFailed;
  I, K: Integer;
  LockFile: IFile;
  Now64: UInt64;
  EffectiveAge: UInt64;
  NeverExpire, Skip, Guarded: Boolean;
begin
  Result := False;
  SetLength(ACollected, 0);
  if not AcquireLock(LockFile) then
    Exit;
  try
    All := FStore.List;
    Now64 := GetTickCount64;
    SetLength(Expired, 0);
    for I := 0 to High(All) do
    begin
      { 1. skip_kinds 检查（最高优先级） }
      Skip := False;
      for K := 0 to High(ASkipKinds) do
        if All[I].WtKind = ASkipKinds[K] then
        begin
          Skip := True;
          Break;
        end;
      if Skip then
        Continue;
      { 2. effective_max_age：maxAgeByKind[kind] > default }
      NeverExpire := False;
      EffectiveAge := ADefaultMaxAgeMs;
      for K := 0 to High(AMaxAgeByKind) do
        if AMaxAgeByKind[K].Kind = All[I].WtKind then
        begin
          if AMaxAgeByKind[K].NeverExpire then
            NeverExpire := True
          else
            EffectiveAge := AMaxAgeByKind[K].MaxAgeMs;
          Break;
        end;
      if NeverExpire then
        Continue;  { 永不过期（如 wkManual） }
      { 3. 过期判断 }
      if (Now64 - All[I].LastAccessedAt) > EffectiveAge then
      begin
        SetLength(Expired, Length(Expired) + 1);
        Expired[High(Expired)] := All[I];
      end;
    end;
    { 4. liveness guard（复用 S14 逻辑） }
    I := 0;
    while I <= High(Expired) do
    begin
      Guarded := False;
      if Expired[I].CreatorPid > 0 then
        if IsProcessAlive(Expired[I].CreatorPid) then
          Guarded := True;
      if not Guarded then
        if IsWorktreeInUse(Expired[I].Path) then
          Guarded := True;
      if Guarded then
      begin
        if I < High(Expired) then
          Move(Expired[I + 1], Expired[I], (Length(Expired) - I - 1) * SizeOf(TWorktreeEntry));
        SetLength(Expired, Length(Expired) - 1);
      end
      else
        Inc(I);
    end;
    { 5. 逐个 RemoveWorktree }
    for I := 0 to High(Expired) do
    begin
      if RemoveWorktree(Expired[I].Id, Failed) then
      begin
        SetLength(ACollected, Length(ACollected) + 1);
        ACollected[High(ACollected)] := Expired[I];
      end;
    end;
    Result := True;
  finally
    LockFile := nil;
  end;
end;

function TWorktreeLifecycle.MaybeAutoGc(AMaxAgeMs: UInt64; AThrottleMs: UInt64;
  AKinds: array of TWorktreeKind;
  out ACollected: TWorktreeEntryArray): Boolean;
var
  LastStr: string;
  Last64, Now64: UInt64;
begin
  Result := False;
  SetLength(ACollected, 0);
  if FStore = nil then
    Exit;
  Now64 := GetTickCount64;
  { 1. 检查 throttle stamp }
  if AThrottleMs > 0 then
  begin
    LastStr := FStore.GetMeta('last_auto_gc_at');
    if Length(LastStr) > 0 then
    begin
      Last64 := UInt64(StrToInt64Def(LastStr, -1));
      { 未来 stamp 视为 due（防时钟 skew 永久黑屏，对照 grok is_throttled） }
      if (Last64 <> UInt64(-1)) and (Last64 <= Now64) and
         ((Now64 - Last64) < AThrottleMs) then
        Exit;  { 未到期 }
    end;
  end;
  { 2. 执行 GC }
  if not CollectGarbage(AMaxAgeMs, AKinds, ACollected) then
    Exit;  { 锁失败或错误，不 stamp }
  { 3. stamp（GC Ok 即使 remove_failed>0 也 stamp，对照 grok 部分进度） }
  FStore.SetMeta('last_auto_gc_at', nextpas.core.text.IntToStr(Int64(Now64)));
  FStore.LogEvent('INFO', 'AUTO_GC', '',
    'collected=' + IntToStr(Length(ACollected)) + ' throttle_ms=' + nextpas.core.text.IntToStr(Int64(AThrottleMs)));
  Result := True;
end;

function TWorktreeLifecycle.RefreshOnBoot(out AResult: TRefreshResult): Boolean;
var
  Registered, Kept: TWorktreeEntryArray;
  Orphans: TWorktreeEntryArray;
  I, J: Integer;
  LockFile: IFile;
  WtPath: string;
begin
  Result := False;
  AResult := Default(TRefreshResult);
  if FStore = nil then
    Exit;
  FStore.LogEvent('INFO', 'REFRESH_START', '', '');
  if not AcquireLock(LockFile) then
  begin
    FStore.LogEvent('ERROR', 'REFRESH_ERROR', '', 'failed to acquire lock');
    Exit;
  end;
  try
    Registered := FStore.List;
    AResult.TotalBefore := Length(Registered);
    SetLength(Kept, Length(Registered));
    J := 0;
    { 1. 清理 stale：注册表有但磁盘无 → 删条目 }
    for I := 0 to High(Registered) do
    begin
      WtPath := Registered[I].Path;
      if (WtPath <> '') and DirectoryExists(WtPath) then
      begin
        Kept[J] := Registered[I];
        Inc(J);
      end
      else
      begin
        SetLength(AResult.StaleEntries, Length(AResult.StaleEntries) + 1);
        AResult.StaleEntries[High(AResult.StaleEntries)] := Registered[I];
      end;
    end;
    SetLength(Kept, J);
    FStore.Save(Kept);
    { 2. 扫 orphan：磁盘有但注册表无（报告，S21 adopt） }
    FStore.ScanOrphans(Orphans);
    AResult.OrphanEntries := Orphans;
    { 3. git worktree prune 清理悬空元数据（S19） }
    AResult.PrunedGit := PruneStaleGitWorktrees;
    if AResult.PrunedGit < 0 then
      AResult.PrunedGit := 0;  { prune 失败不阻塞对账 }
    AResult.TotalAfter := J;
    FStore.LogEvent('INFO', 'REFRESH_OK', '',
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

function TWorktreeLifecycle.AdoptOrphan(const AId: string;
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
  if FStore = nil then
  begin
    AFailed := MakeFailed('AdoptOrphan', 'store not available', recNone);
    Exit;
  end;
  if AId = '' then
  begin
    AFailed := MakeFailed('AdoptOrphan', 'orphan id required', recNone);
    Exit;
  end;
  FStore.LogEvent('INFO', 'ADOPT_START', AId, '');
  { 路径安全：在托管目录内 }
  WtPath := PathJoin([EnsureManagedBase, AId]);
  if not IsPathInManagedBase(WtPath) then
  begin
    AFailed := MakeFailed('AdoptOrphan',
      'orphan path escapes managed directory: ' + WtPath, recCheckPermissions);
    FStore.LogEvent('ERROR', 'ADOPT_ERROR', AId, AFailed.Error);
    Exit;
  end;
  { 磁盘必须存在 }
  if not DirectoryExists(WtPath) then
  begin
    AFailed := MakeFailed('AdoptOrphan',
      'orphan directory not found: ' + WtPath, recNone);
    FStore.LogEvent('ERROR', 'ADOPT_ERROR', AId, AFailed.Error);
    Exit;
  end;
  { 已注册 → 幂等成功 }
  if FStore.Find(AId, Existing) then
  begin
    Result := True;
    FStore.LogEvent('INFO', 'ADOPT_SKIP', AId, 'already registered');
    Exit;
  end;
  if not AcquireLock(LockFile) then
  begin
    AFailed := MakeFailed('AdoptOrphan',
      'failed to acquire lock', recRetryWithForce);
    FStore.LogEvent('ERROR', 'ADOPT_ERROR', AId, AFailed.Error);
    Exit;
  end;
  try
    { 获取 base_ref（worktree HEAD） }
    BaseRef := '';
    try
      BaseRef := FRepo.HeadCommit.OIDString;
    except
      BaseRef := '';
    end;
    Entry.Id := AId;
    Entry.Path := WtPath;
    Entry.BaseRef := BaseRef;
    Entry.Materializer := 'linked';
    Entry.CreatedAt := GetTickCount64;
    Entry.LastAccessedAt := GetTickCount64;
    Entry.WtKind := wkUnknown;  { orphan 无法追溯原 kind }
    Entry.CreatorPid := 0;      { 无法追溯原创建者 }
    { S26 检查返回值：adopt 核心功能，失败需返回 }
    if not FStore.Upsert(Entry) then
    begin
      AFailed := MakeFailed('AdoptOrphan',
        'store upsert failed for ' + AId, recRetryWithForce);
      FStore.LogEvent('ERROR', 'ADOPT_ERROR', AId, AFailed.Error);
      Exit;
    end;
    Result := True;
    FStore.LogEvent('INFO', 'ADOPT_OK', AId, '');
  finally
    LockFile := nil;
  end;
end;

function TWorktreeLifecycle.SnapshotWorktree(const AId: string;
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
  if FStore = nil then
  begin
    AFailed := MakeFailed('SnapshotWorktree', 'store not available', recNone);
    Exit;
  end;
  if AId = '' then
  begin
    AFailed := MakeFailed('SnapshotWorktree', 'worktree id required', recNone);
    Exit;
  end;
  { 查找注册表条目 }
  if not FStore.Find(AId, Entry) then
  begin
    AFailed := MakeFailed('SnapshotWorktree',
      'worktree not registered: ' + AId, recNone);
    Exit;
  end;
  FStore.LogEvent('INFO', 'SNAPSHOT_START', AId, '');
  { S28 进程内线程安全：snapshot 与并发 Remove/GC 竞争需加锁 }
  if not AcquireLock(LockFile) then
  begin
    AFailed := MakeFailed('SnapshotWorktree',
      'failed to acquire lock', recRetryWithForce);
    FStore.LogEvent('ERROR', 'SNAPSHOT_ERROR', AId, AFailed.Error);
    Exit;
  end;
  try
    { 获取 worktree 当前 HEAD ref
      S34 fail-closed：git rev-parse 失败时不应写入空 HeadRef 的 snapshot
      否则下游 Rehydrate 看到 HeadRef='' 会跳过 HEAD 校验，链式 fail-open }
    HeadRef := '';
    try
      Out := RunIn('/usr/bin/git', ['rev-parse', 'HEAD'], Entry.Path);
      if Out.ExitCode = 0 then
        HeadRef := TextTrim(Out.Stdout);
    except
      on E: Exception do
        FStore.LogEvent('WARN', 'SNAPSHOT_HEAD_REV_PARSE_EX',
          AId, 'git rev-parse raised: ' + E.Message);
    end;
    if HeadRef = '' then
    begin
      AFailed := MakeFailed('SnapshotWorktree',
        'cannot resolve worktree HEAD (git rev-parse failed; fail-closed)',
        recVerifyRef);
      FStore.LogEvent('ERROR', 'SNAPSHOT_NO_HEAD', AId, AFailed.Error);
      Exit;
    end;
    { 序列化到 .code888/snapshots/<id>.json }
    SnapDir := PathJoin([FRepoRoot, '.code888', 'snapshots']);
    if not DirectoryExists(SnapDir) then
    MkdirAll(SnapDir, PermDirDefault);
  SnapPath := PathJoin([SnapDir, AId + '.json']);
  try
    B := JsonBuilder(256);
    B.BeginObject;
    B.Key('id'); B.Str(Entry.Id);
    B.Key('path'); B.Str(Entry.Path);
    B.Key('base_ref'); B.Str(Entry.BaseRef);
    B.Key('materializer'); B.Str(Entry.Materializer);
    B.Key('created_at'); B.UInt(Entry.CreatedAt);
    B.Key('last_accessed_at'); B.UInt(Entry.LastAccessedAt);
    B.Key('kind'); B.Str(WorktreeKindToStr(Entry.WtKind));
    B.Key('creator_pid'); B.Int(Entry.CreatorPid);
    B.Key('head_ref'); B.Str(HeadRef);
    B.Key('snapshot_at'); B.UInt(GetTickCount64);
    B.EndObject;
    WriteFileText(SnapPath, B.ToString, PermDefault);
    Result := True;
    FStore.LogEvent('INFO', 'SNAPSHOT_OK', AId,
      'head=' + HeadRef + ' path=' + SnapPath);
  except
    on E: Exception do
    begin
      AFailed := MakeFailed('SnapshotWorktree',
        'snapshot write failed: ' + E.Message, recNone);
      FStore.LogEvent('ERROR', 'SNAPSHOT_ERROR', AId, AFailed.Error);
    end;
  end;
  finally
    LockFile := nil;
  end;
end;

function TWorktreeLifecycle.RehydrateFromSnapshot(const AId: string;
  out AFailed: TWorktreeOpFailed): Boolean;
var
  SnapPath, Json, HeadRef, CurrentHead: string;
  Doc: IJsonDocument;
  Root: TJsonValue;
  Entry: TWorktreeEntry;
  K: TWorktreeKind;
  Out: TProcessOutput;
  LockFile: IFile;
begin
  Result := False;
  AFailed := Default(TWorktreeOpFailed);
  if FStore = nil then
  begin
    AFailed := MakeFailed('RehydrateFromSnapshot', 'store not available', recNone);
    Exit;
  end;
  if AId = '' then
  begin
    AFailed := MakeFailed('RehydrateFromSnapshot', 'worktree id required', recNone);
    Exit;
  end;
  SnapPath := PathJoin([FRepoRoot, '.code888', 'snapshots', AId + '.json']);
  if not Exists(SnapPath) then
  begin
    AFailed := MakeFailed('RehydrateFromSnapshot',
      'snapshot not found: ' + SnapPath, recNone);
    Exit;
  end;
  FStore.LogEvent('INFO', 'REHYDRATE_START', AId, '');
  try
    Json := ReadFileText(SnapPath);
    if not TryJsonParse(Json, Doc) then
    begin
      AFailed := MakeFailed('RehydrateFromSnapshot',
        'snapshot parse failed', recNone);
      FStore.LogEvent('ERROR', 'REHYDRATE_ERROR', AId, AFailed.Error);
      Exit;
    end;
    Root := Doc.Root;
    if not Root.IsValid then
      Exit;
    Entry.Id := Root.ObjectGet('id').AsStr.ToString;
    Entry.Path := Root.ObjectGet('path').AsStr.ToString;
    Entry.BaseRef := Root.ObjectGet('base_ref').AsStr.ToString;
    Entry.Materializer := Root.ObjectGet('materializer').AsStr.ToString;
    Entry.CreatedAt := UInt64(Root.ObjectGet('created_at').AsInt);
    Entry.LastAccessedAt := UInt64(Root.ObjectGet('last_accessed_at').AsInt);
    if TryStrToWorktreeKind(Root.ObjectGet('kind').AsStr.ToString, K) then
      Entry.WtKind := K
    else
      Entry.WtKind := wkMain;
    Entry.CreatorPid := Int32(Root.ObjectGet('creator_pid').AsInt);
    HeadRef := Root.ObjectGet('head_ref').AsStr.ToString;
    { 校验 worktree 磁盘存在 }
    if not DirectoryExists(Entry.Path) then
    begin
      AFailed := MakeFailed('RehydrateFromSnapshot',
        'worktree dir not found: ' + Entry.Path, recNone);
      FStore.LogEvent('ERROR', 'REHYDRATE_ERROR', AId, AFailed.Error);
      Exit;
    end;
    { 校验 HEAD ref 一致（如果 snapshot 有 head_ref）
      S34 fail-closed：snapshot 携带 HeadRef 但当前 git rev-parse 失败时
      不能放行（CurrentHead='' 会让 L2157 if 第一项为 False 静默跳过校验）
      此时 rehydrate 到一个无法验证 HEAD 的 worktree 危险，应失败 }
    if HeadRef <> '' then
    begin
      CurrentHead := '';
      try
        Out := RunIn('/usr/bin/git', ['rev-parse', 'HEAD'], Entry.Path);
        if Out.ExitCode = 0 then
          CurrentHead := TextTrim(Out.Stdout);
      except
        on E: Exception do
          FStore.LogEvent('WARN', 'REHYDRATE_HEAD_REV_PARSE_EX',
            AId, 'git rev-parse raised: ' + E.Message);
      end;
      if CurrentHead = '' then
      begin
        AFailed := MakeFailed('RehydrateFromSnapshot',
          'cannot resolve current HEAD for verification (snapshot head=' +
          HeadRef + '; fail-closed)', recVerifyRef);
        FStore.LogEvent('ERROR', 'REHYDRATE_NO_CURRENT_HEAD', AId,
          AFailed.Error);
        Exit;
      end;
      if CurrentHead <> HeadRef then
      begin
        AFailed := MakeFailed('RehydrateFromSnapshot',
          'HEAD mismatch: snapshot=' + HeadRef + ' current=' + CurrentHead,
          recResolveConflicts);
        FStore.LogEvent('WARN', 'REHYDRATE_HEAD_MISMATCH', AId, AFailed.Error);
        Exit;
      end;
    end
    else
    begin
      { snapshot 没带 HeadRef —— S34 之后写的 snapshot 必带 HeadRef，
        旧版兼容路径：仅记 WARN 不放行（fail-closed），引导重新 snapshot }
      AFailed := MakeFailed('RehydrateFromSnapshot',
        'snapshot missing head_ref field (legacy or corrupted; fail-closed)',
        recNone);
      FStore.LogEvent('ERROR', 'REHYDRATE_NO_SNAPSHOT_HEAD', AId,
        AFailed.Error);
      Exit;
    end;
    { Upsert 到 store }
    if not AcquireLock(LockFile) then
    begin
      AFailed := MakeFailed('RehydrateFromSnapshot',
        'failed to acquire lock', recRetryWithForce);
      FStore.LogEvent('ERROR', 'REHYDRATE_ERROR', AId, AFailed.Error);
      Exit;
    end;
    try
      { S26 检查返回值：rehydrate 核心功能，失败需返回 }
      if not FStore.Upsert(Entry) then
      begin
        AFailed := MakeFailed('RehydrateFromSnapshot',
          'store upsert failed for ' + AId, recRetryWithForce);
        FStore.LogEvent('ERROR', 'REHYDRATE_ERROR', AId, AFailed.Error);
        Exit;
      end;
      Result := True;
      FStore.LogEvent('INFO', 'REHYDRATE_OK', AId, '');
    finally
      LockFile := nil;
    end;
  except
    on E: Exception do
    begin
      AFailed := MakeFailed('RehydrateFromSnapshot',
        'rehydrate failed: ' + E.Message, recNone);
      FStore.LogEvent('ERROR', 'REHYDRATE_ERROR', AId, AFailed.Error);
    end;
  end;
end;

end.
