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

function RestoreSessionWorkspace(const Sess: TSession; out Ws: TWorkspace;
  out AError, ANote: string): Boolean;
var
  Store: TWorktreeStore;
  Entry: TWorktreeEntry;
  Cmd: TWorkspaceCommand;
  Ev: TWorkspaceEvent;
begin
  Result := False;
  Ws := nil;
  ANote := '';
  { 决策 A（resume-closure-draft §4）：主仓根来源 = Session.Root（meta.root 已填回，
    刀 0 摸底确认）；root 空（旧 meta 无逻辑根）→ 明确报错，不猜 cwd }
  if Sess.Root = '' then
  begin
    AError := 'session has no logical root (old metadata?)';
    Exit;
  end;
  Ws := TWorkspace.Create(nil, @AttachFuncOpenRepository);
  Cmd := Default(TWorkspaceCommand);
  Cmd.Op := code888.workspace.core.woAttach;
  Cmd.Path := Sess.Root;
  if not Ws.Dispatch(Cmd) then
  begin
    AError := 'attach failed';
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
    Store := TWorktreeStore.Create(Sess.Root);
    try
      if Store.Find(Sess.BoundWorktreeId, Entry) then
      begin
        Cmd := Default(TWorkspaceCommand);
        Cmd.Op := code888.workspace.core.woBindWorktree;
        Cmd.TargetId := Entry.Id;
        Cmd.Path := Entry.Path;
        if not Ws.Dispatch(Cmd) or (Ws.State <> code888.workspace.core.wsBoundWorktree) then
        begin
          AError := 'bind failed for bound worktree ' + Entry.Id;
          Ws.Free;
          Ws := nil;
          Exit;
        end;
      end
      else
        ANote := 'bound worktree ' + Sess.BoundWorktreeId +
          ' no longer registered; restored on main root';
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
    AError := 'empty start path';
    Exit;
  end;
  ARepoRoot := GitMainRoot(AStartPath);
  if ARepoRoot = '' then
  begin
    AError := 'not a git repository: ' + AStartPath;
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
