unit code888.workspace.restore;

{**
 * M7×D19 恢复语义闭环 — 会话 → 工作树恢复装配服务（cli / TUI 装配共用）。
 *
 * 职责：LoadSession 之后的编排——实例化 TWorkspace（注入真实 TAttachFunc）、
 * Attach 主仓根（Session.Root，meta.root 已填回）、按会话绑定（BoundWorktreeId）
 * 经注册表只读查询恢复托管树绑定（code888.workspace.core.woBindWorktree 显式 Path 注入）。
 *
 * 边界：
 *   - 绑定失效 → 保持主仓根 + ANote 显式告知（不静默）；不改退出码语义
 *   - 恢复失败（root 空 / 非 git / git 打开失败）→ False + AError，不改变会话本身
 *   - 不执行 worktree op：只需 TWorktreeStore 只读查询，不注入完整 lifecycle
 *   - B154：OpenWorktreeLifecycle 为 worktree CLI 提供 cwd 所在仓库的
 *     lifecycle（同层装配；manager 生命周期由 workspace.git 单例持有）
 *
 * 依赖方向：workspace 域 L3（layer 2）；uses session(L1)/workspace 等 ≤2 层，合规。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  code888.session,
  code888.workspace.core,
  code888.workspace.worktree;

{ 会话 → 工作树恢复装配。
  成功 → Ws 就绪（code888.workspace.core.wsBoundMain；绑定存活 → code888.workspace.core.wsBoundWorktree + 逻辑根=托管树路径），
  调用方负责 Free；ANote = 成功路径附注（绑定失效降级等，可为空）；
  失败 → False + AError（root 空 / 非 git / git 打开失败）。 }
function RestoreSessionWorkspace(const Sess: TSession; out Ws: TWorkspace;
  out AError, ANote: string): Boolean;

{ D2 ghost 分类纯面（可单测）：'ok' / 'dir-missing' / 'worktree-mismatch'。
  目录存在但缺 .git/HEAD 即 mismatch（非 worktree 树占位）。 }
function ClassifyGhostEntry(const AEntryPath: string): string;
const
  kGhostOkText = 'ok';
  kGhostDirMissingText = 'dir-missing';
  kGhostMismatchText = 'worktree-mismatch';
function GhostOkText: string;
function GhostDirMissingText: string;
function GhostMismatchText: string;
const
  kGhostPrefix = 'ghost: ';
  kGhostBoundInfix = '; bound worktree ';
  kRestoreGitFileName = '.git';
  kRestoreHeadFileName = 'HEAD';
function GhostNoteText(const AKind, AId: string): string;
function GhostNotRegisteredText(const AId: string): string;
const
  kRestoreNoRootText = 'session has no logical root (old metadata?)';
function RestoreNoRootText: string;
const
  kRestoreAttachFailedText = 'attach failed';
function RestoreAttachFailedText: string;
const
  kRestoreBindFailedPrefix = 'bind failed for bound worktree ';
function RestoreBindFailedText(const AId: string): string;
const
  kRestoreEmptyStartText = 'empty start path';
function RestoreEmptyStartText: string;
const
  kRestoreNotGitPrefix = 'not a git repository: ';
function RestoreNotGitText(const APath: string): string;

{ B154: worktree CLI 装配——cwd 所在仓库的 lifecycle（cli/TUI 共用装配点）。
  成功 → ALifecycle 就绪（调用方负责 Free），ARepoRoot=主仓根
  （B158：树内启动经 `GitMainRoot` common-dir 归一，注册表只在主仓一份）；
  失败 → False + AError（空路径 / 非 git 目录 / 打开失败）。
  cli 不直连 core.git（check-modules 门禁），manager 由 workspace.git 单例持有。 }
function OpenWorktreeLifecycle(const AStartPath: string;
  out ALifecycle: TWorktreeLifecycle; out ARepoRoot, AError: string): Boolean;

implementation

uses
  nextpas.core.exception,
  nextpas.core.fs,
  nextpas.core.git,
  code888.workspace.git,
  code888.workspace.worktree.store;

{ OpenRepository 适配为 TAttachFunc 形状——TAttachFunc 无异常通道；
  成功 → Root=打开路径，EGitError → Error 串。
  适配留本层（workspace 域）：git 子模块不反向 uses workspace 父层。 }
function AttachFuncOpenRepository(const APath: string; out ARoot: string;
  out AError: string): Boolean;
begin
  try
    OpenRepository(APath);
    ARoot := APath;
    Result := True;
  except
    on E: EGitError do
    begin
      AError := E.Message;
      Result := False;
    end;
  end;
end;

function ClassifyGhostEntry(const AEntryPath: string): string;
begin
  if (AEntryPath = '') or not DirectoryExists(AEntryPath) then
  begin
    { 文件占位（非常规）按 mismatch 归类，缺失/空按 dir-missing }
    if (AEntryPath <> '') and IsFile(AEntryPath) then
      Exit(GhostMismatchText);
    Exit(GhostDirMissingText);
  end;
  if not Exists(PathJoin([AEntryPath, kRestoreGitFileName])) and
    not Exists(PathJoin([AEntryPath, kRestoreHeadFileName])) then
    Exit(GhostMismatchText);
  Result := GhostOkText;
end;
function GhostOkText: string;
begin
  Result := kGhostOkText;
end;
function GhostDirMissingText: string;
begin
  Result := kGhostDirMissingText;
end;
function GhostMismatchText: string;
begin
  Result := kGhostMismatchText;
end;
function GhostNoteText(const AKind, AId: string): string;
begin
  Result := kGhostPrefix + AKind + kGhostBoundInfix + AId + ' unavailable; restored on main root';
end;
function GhostNotRegisteredText(const AId: string): string;
begin
  Result := kGhostPrefix + 'not-registered' + kGhostBoundInfix + AId + ' no longer registered; restored on main root';
end;
function RestoreNoRootText: string;
begin
  Result := kRestoreNoRootText;
end;
function RestoreAttachFailedText: string;
begin
  Result := kRestoreAttachFailedText;
end;
function RestoreBindFailedText(const AId: string): string;
begin
  Result := kRestoreBindFailedPrefix + AId;
end;
function RestoreEmptyStartText: string;
begin
  Result := kRestoreEmptyStartText;
end;
function RestoreNotGitText(const APath: string): string;
begin
  Result := kRestoreNotGitPrefix + APath;
end;

function RestoreSessionWorkspace(const Sess: TSession; out Ws: TWorkspace;
  out AError, ANote: string): Boolean;
var
  MainRoot: string;
  Store: TWorktreeStore;
  Entry: TWorktreeEntry;
  Cmd: TWorkspaceCommand;
  Ev: TWorkspaceEvent;
  GhostKind: string;
begin
  Result := False;
  Ws := nil;
  ANote := '';
  { 决策 A（resume-closure-draft §4）：主仓根来源 = Session.Root（meta.root 已填回，
    刀 0 摸底确认）；root 空（旧 meta 无逻辑根）→ 明确报错，不猜 cwd }
  if Sess.Root = '' then
  begin
    AError := RestoreNoRootText;
    Exit;
  end;
  { B158 归一：Store 查询用主仓根（linked 树内 Sess.Root 指向托管树时注册表仍只在
    主仓一份，此前托管树内恢复读错注册表位置致 ghost 误报）；Attach 仍用 Sess.Root
    原样（worktree 内 isolation=none 会话的逻辑根即树内路径，归一 Attach 会篡改根语义）。
    归一失败（非 gitfile/悬空）回 Sess.Root，Store 与 Attach 同址，行为退化为归一前。 }
  MainRoot := GitMainRoot(Sess.Root);
  if MainRoot = '' then
    MainRoot := Sess.Root;
  Ws := TWorkspace.Create(nil, @AttachFuncOpenRepository);
  Cmd := Default(TWorkspaceCommand);
  Cmd.Op := code888.workspace.core.woAttach;
  Cmd.Path := Sess.Root;
  if not Ws.Dispatch(Cmd) then
  begin
    AError := RestoreAttachFailedText;
    while Ws.PopEvent(Ev) do
      if Ev.Kind = wekWorktreeOpFailed then
        AError := Ev.OpName + ': ' + Ev.Error;
    Ws.Free;
    Ws := nil;
    Exit;
  end;
  { 决策 B（刀 2）：绑定恢复——注册表（<root>/.code888/worktrees.json）只读查询：
    恢复场景不执行 worktree op，不需要完整 lifecycle，Store.Find 即足（对齐 YAGNI）；
    绑定存活 → BindWorktree 注入托管树路径（code888.workspace.core.woBindWorktree 显式 Path 优先，
    M7×D19 刀 2 契约微扩）；失效（已删除/GC）→ 不 bind、保持主仓根，
    note 显式告知不静默 }
  if Sess.BoundWorktreeId <> '' then
  begin
    Store := TWorktreeStore.Create(MainRoot);
    try
      if Store.Find(Sess.BoundWorktreeId, Entry) then
      begin
        { 注册表命中仍需验托管树存活（D2 经 ClassifyGhostEntry 单源分类）：
          非 ok 一律降级主仓根 + ANote（调用方可观测），不抛错，不悬空逻辑根。 }
        GhostKind := ClassifyGhostEntry(Entry.Path);
        if GhostKind <> GhostOkText then
          ANote := GhostNoteText(GhostKind, Sess.BoundWorktreeId)
        else
        begin
          Cmd := Default(TWorkspaceCommand);
          Cmd.Op := code888.workspace.core.woBindWorktree;
          Cmd.TargetId := Entry.Id;
          Cmd.Path := Entry.Path;
          if not Ws.Dispatch(Cmd) or (Ws.State <> code888.workspace.core.wsBoundWorktree) then
          begin
            AError := RestoreBindFailedText(Entry.Id);
            Ws.Free;
            Ws := nil;
            Exit;
          end;
        end;
      end
      else
        ANote := GhostNotRegisteredText(Sess.BoundWorktreeId);
    finally
      Store.Free;
    end;
  end;
  Result := True;
end;

function OpenWorktreeLifecycle(const AStartPath: string;
  out ALifecycle: TWorktreeLifecycle; out ARepoRoot, AError: string): Boolean;
var
  CoreRepo: nextpas.core.git.IGitRepository;
begin
  Result := False;
  ALifecycle := nil;
  ARepoRoot := '';
  AError := '';
  if AStartPath = '' then
  begin
    AError := RestoreEmptyStartText;
    Exit;
  end;
  ARepoRoot := GitMainRoot(AStartPath);
  if ARepoRoot = '' then
  begin
    AError := RestoreNotGitText(AStartPath);
    Exit;
  end;
  try
    CoreRepo := OpenCoreRepository(ARepoRoot);
  except
    on E: EGitError do
    begin
      AError := E.Message;
      Exit;
    end;
  end;
  { 仓库句柄由 lifecycle 接口引用持有；单例 manager 进程期有效 }
  ALifecycle := TWorktreeLifecycle.Create(CoreRepo, ARepoRoot);
  Result := True;
end;

end.
