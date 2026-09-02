unit code888.workspace;

{**
 * workspace 父模块 - Command/Event 总线 · 逻辑根 · cwd 所有者（D7/D12/D15/D16）
 *
 * 职责（ARCHITECTURE §2）：
 *   - Command 总线：校验 op×state，拒非法，分派到子模块
 *   - Event 总线：FIFO，可回放，失败含 op+error+recovery
 *   - 逻辑根：Attach/Bind 后更新；Agent 不 chdir
 *   - 子模块编排：worktree lifecycle（注入）、git（子模块）、permission（Decide）
 *   - CancelOp：只停 workspace 在途操作，不杀 Agent
 *
 * 纯逻辑编排层：worktree IO 通过 IWorktreeLifecycle 注入（nil=stub OpFailed）。
 * Attach IO 通过 TAttachFunc 回调注入（nil=stub OpFailed）。
 * 三仓对照：codex/grok/opencode 均无显式状态机+事件总线+CancelOp 双向分离。
 *}
{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.exception,
  nextpas.core.path,
  nextpas.core.time,
  nextpas.core.text.conv,
  code888.protocol,
  code888.hooks;

type
  { ── 状态机（ARCHITECTURE §6；父投影 worktree 的 WorktreeState） ──────── }
  TWorktreeState = (wsDetached, wsAttaching, wsBoundMain, wsCreatingWT,
    wsBoundWorktree, wsApplying, wsNeedsResolve, wsRemoving, wsGone);

  { ── Command op（CONTRACT §2） ────────────────────────────────────────── }
  TWorkspaceOp = (woAttach, woTrust, woCreateWorktree, woBindWorktree,
    woApply, woSyncDirty, woRemoveWorktree, woRefreshStatus, woCancelOp);

  { ── Apply 模式（D26：L1 commits 主，L2 patch 次，L3 dirty 默认关） ────── }
  TApplyMode = (amCommits, amPatch, amDirty, amThreeWay);

  { ── 结构化错误恢复建议（S3：三仓对照超越点）
       codex/opencode 仅字符串错误；grok 用 forceRequired 标志 + 日志。
       code888 用枚举 + conflict[]，父编排层可直接驱动交互工作流。 ──────── }
  TWorktreeRecovery = (
    recNone,                { 无恢复建议 }
    recRetryWithForce,      { 重试并加 force（Remove 失败时） }
    recResolveConflicts,    { 解决冲突后重试 Apply }
    recEnableDirty,         { L3 dirty 关闭时，提示启用 }
    recCheckPermissions,    { 检查 .code888 目录权限 }
    recAttachFirst,         { 未 Attach 就 worktree op }
    recRegisterLifecycle,   { IWorktreeLifecycle 未注入 }
    recVerifyRef,           { 检查 ref 是否存在 }
    recNoSpace              { S20 磁盘空间不足：GC 后重试 }
  );

  { ── 文件冲突（L2 patch / 三方合并；对标 grok FileConflict） ────────────── }
  TFileConflict = record
    Path: string;           { 冲突文件相对路径 }
    BaseRef: string;        { base 版本 OID（'' = 文件不存在） }
    OursRef: string;        { ours 版本 OID }
    TheirsRef: string;      { theirs 版本 OID }
    ConflictType: string;   { modify/modify, delete/modify, add/add 等 }
  end;
  TFileConflictArray = array of TFileConflict;

  { ── 结构化 worktree op 失败（CONTRACT §5；S3 强化） ────────────────────── }
  TWorktreeOpFailed = record
    Op: string;             { 操作名：CreateWorktree/RemoveWorktree/Apply }
    Error: string;          { 人话错误描述 }
    Recovery: TWorktreeRecovery;  { 恢复建议枚举 }
    Conflicts: TFileConflictArray; { 冲突文件列表（Apply 冲突时填充） }
    function Format: string;      { 格式化为用户可见字符串 }
  end;

  { ── 信任等级 ─────────────────────────────────────────────────────────── }
  TTrustLevel = (tlUntrusted, tlTrusted);

  { ── 逻辑根种类 ───────────────────────────────────────────────────────── }
  TRootKind = (rkMain, rkWorktree);

  { ── WorkspaceCommand（CONTRACT §2 / ARCHITECTURE §3） ────────────────── }
  TWorkspaceCommand = record
    Op: TWorkspaceOp;
    Name: string;
    Ref: string;
    Materializer: string;     { linked|copy|cow|auto（D14） }
    ApplyMode: TApplyMode;
    TargetId: string;         { BindWorktree id；'' = unbind }
    Path: string;             { Attach 路径 }
  end;

  { ── WorkspaceEvent（CONTRACT §2 / ARCHITECTURE §3） ──────────────────── }
  TWorkspaceEventKind = (wekAttached, wekTrustChanged, wekStatusChanged,
    wekRootChanged, wekWorktreeProgress, wekWorktreeReady,
    wekWorktreeOpFailed, wekApplyPreview, wekApplyCompleted,
    wekApplyNeedsResolve);

  TWorkspaceEvent = record
    Kind: TWorkspaceEventKind;
    OldRoot: string;
    NewRoot: string;
    RootKind: TRootKind;
    Phase: string;
    Percent: Integer;
    HasPercent: Boolean;
    WorktreeId: string;
    WorktreePath: string;
    BaseRef: string;
    OpName: string;
    Error: string;
    Recovery: string;
  end;
  TWorkspaceEventArray = array of TWorkspaceEvent;

  { ── WorkspaceSnapshot（辅路径 D7） ────────────────────────────────────── }
  TWorkspaceSnapshot = record
    Root: string;
    GitRoot: string;
    State: TWorktreeState;
    Trust: TTrustLevel;
    ActiveWorktree: string;
    { S38 创建中 worktree 可见性：FState=wsCreatingWT 时以下字段非空 }
    PendingWtId: string;
    PendingWtPath: string;
    PendingWtBaseRef: string;
  end;

  { ── worktree lifecycle 适配器（D12/D13/D14/D26）
       nil = stub（所有 worktree op 返回 OpFailed "lifecycle not available"）
       实现由 worktree 子模块提供（core.git 写能力反哺后填充） ─────────────── }
  IWorktreeLifecycle = interface
    ['{E7A1F3B2-9C4D-4E8A-B5F6-1D2E3A4B5C6D}']
    function CreateWorktree(const AName, ARef, AMaterializer: string;
      out AId, APath, ABaseRef: string;
      out AFailed: TWorktreeOpFailed): Boolean;
    function RemoveWorktree(const AId: string;
      out AFailed: TWorktreeOpFailed): Boolean;
    function Apply(AMode: TApplyMode;
      out AFailed: TWorktreeOpFailed): Boolean;
  end;

  { ── Attach 回调：上层注入实际 git 打开逻辑（code888.workspace.git.OpenRepository）
       nil = stub（Attach -> OpFailed "attach handler not registered"） ────── }
  TAttachFunc = function(const APath: string; out ARoot: string;
    out AError: string): Boolean;

{ ── 枚举编解码 ─────────────────────────────────────────────────────────── }
function WorktreeStateToStr(S: TWorktreeState): string;
function TryStrToWorktreeState(const S: string; out S2: TWorktreeState): Boolean;
function WorkspaceOpToStr(O: TWorkspaceOp): string;
function TryStrToWorkspaceOp(const S: string; out O: TWorkspaceOp): Boolean;
function ApplyModeToStr(M: TApplyMode): string;
function TryStrToApplyMode(const S: string; out M: TApplyMode): Boolean;
function TrustLevelToStr(T: TTrustLevel): string;
function TryStrToTrustLevel(const S: string; out T: TTrustLevel): Boolean;
function WorktreeRecoveryToStr(R: TWorktreeRecovery): string;
function TryStrToWorktreeRecovery(const S: string; out R: TWorktreeRecovery): Boolean;
function WorkspaceEventKindToStr(K: TWorkspaceEventKind): string;
function TryStrToWorkspaceEventKind(const S: string; out K: TWorkspaceEventKind): Boolean;
function RootKindToStr(R: TRootKind): string;
function TryStrToRootKind(const S: string; out R: TRootKind): Boolean;

{ ── S8 事件流序列化（崩溃恢复回放）
     对照 grok WorktreeStatus serde + opencode WorktreeEvent
     超越：JSONL 逐行序列化，崩溃后 LoadEvents 回放重建状态 ────────────── }
function SerializeEvent(const AEvent: TWorkspaceEvent): string;
function DeserializeEvent(const ALine: string; out AEvent: TWorkspaceEvent): Boolean;

{ ── 状态机（ARCHITECTURE §6） ──────────────────────────────────────────── }
{ op×state 合法性校验。非法 -> Dispatch 产生 OpFailed。
  CancelOp 任何状态合法（幂等 no-op 或中止在途）。 }
function CanDispatch(Op: TWorkspaceOp; State: TWorktreeState): Boolean;

{ ── Command 构造 ───────────────────────────────────────────────────────── }
function MakeCommand(Op: TWorkspaceOp): TWorkspaceCommand;
function MakeAttachCommand(const APath: string): TWorkspaceCommand;
function MakeTrustCommand: TWorkspaceCommand;
function MakeCreateWorktreeCommand(const AName, ARef,
  AMaterializer: string): TWorkspaceCommand;
function MakeBindWorktreeCommand(const AId: string): TWorkspaceCommand;
function MakeApplyCommand(AMode: TApplyMode): TWorkspaceCommand;
function MakeRemoveWorktreeCommand: TWorkspaceCommand;
function MakeRefreshStatusCommand: TWorkspaceCommand;
function MakeCancelOpCommand: TWorkspaceCommand;

{ ── Event 构造 ─────────────────────────────────────────────────────────── }
function MakeAttachedEvent(const ARoot: string): TWorkspaceEvent;
function MakeTrustChangedEvent(ATrust: TTrustLevel): TWorkspaceEvent;
function MakeStatusChangedEvent: TWorkspaceEvent;
function MakeRootChangedEvent(const AOld, ANew: string;
  AKind: TRootKind): TWorkspaceEvent;
function MakeWorktreeProgressEvent(const APhase: string;
  APercent: Integer): TWorkspaceEvent;
function MakeWorktreeReadyEvent(const AId, APath,
  ABaseRef: string): TWorkspaceEvent;
function MakeWorktreeOpFailedEvent(const AOp, AError,
  ARecovery: string): TWorkspaceEvent;
function MakeApplyCompletedEvent: TWorkspaceEvent;
function MakeApplyNeedsResolveEvent: TWorkspaceEvent;

{ ── Snapshot ───────────────────────────────────────────────────────────── }
function EmptySnapshot: TWorkspaceSnapshot;

{ ── TWorkspace: workspace 父模块编排器 ─────────────────────────────────── }
type
  TWorkspace = class(TObject)
  private
    FState: TWorktreeState;
    FRoot: string;
    FGitRoot: string;
    FTrust: TTrustLevel;
    FActiveWorktree: string;
    FPendingWtId: string;
    FPendingWtPath: string;
    FPendingWtBaseRef: string;
    FLifecycle: IWorktreeLifecycle;
    FAttachFunc: TAttachFunc;
    FEvents: TWorkspaceEventArray;
    FEventRead: Integer;
    { M10 S3: hooks 注册表；nil=不触发（默认） }
    FHookRegistry: THookRegistry;
    FHookSeq: Integer;
    procedure Emit(const AEvent: TWorkspaceEvent);
    procedure Fail(const AOp, AError, ARecovery: string); overload;
    procedure Fail(const AFailed: TWorktreeOpFailed); overload;
    function RootKind: TRootKind;
  public
    constructor Create(ALifecycle: IWorktreeLifecycle = nil;
      AAttachFunc: TAttachFunc = nil);
    { Dispatch: 接收 Command，校验 op×state，分派，产生 Event。
      非法 op×state -> OpFailed + return False。
      IO 失败 -> OpFailed + return False。
      成功 -> return True。 }
    function Dispatch(const ACmd: TWorkspaceCommand): Boolean; reintroduce;
    { M10 S3: 注入 hooks 注册表（不 owns；nil=关闭全部事件触发） }
    procedure SetHookRegistry(AHooks: THookRegistry);
    function Snapshot: TWorkspaceSnapshot;
    function EventCount: Integer;
    function PopEvent(out AEvent: TWorkspaceEvent): Boolean;
    procedure ClearEvents;
    property State: TWorktreeState read FState;
    property Root: string read FRoot;
    property Trust: TTrustLevel read FTrust;
    property ActiveWorktree: string read FActiveWorktree;
  end;

implementation

uses
  nextpas.core.json,
  nextpas.core.json.value,
  nextpas.core.json.builder;

{ ── helpers ────────────────────────────────────────────────────────────── }

function ContainsNoCase(const S, Sub: string): Boolean;
begin
  Result := Pos(Sub, LowerCase(S)) > 0;
end;

{ ── 枚举编解码 ─────────────────────────────────────────────────────────── }

function WorktreeStateToStr(S: TWorktreeState): string;
begin
  case S of
    wsDetached: Result := 'detached';
    wsAttaching: Result := 'attaching';
    wsBoundMain: Result := 'bound_main';
    wsCreatingWT: Result := 'creating_wt';
    wsBoundWorktree: Result := 'bound_worktree';
    wsApplying: Result := 'applying';
    wsNeedsResolve: Result := 'needs_resolve';
    wsRemoving: Result := 'removing';
    wsGone: Result := 'gone';
  end;
end;

function TryStrToWorktreeState(const S: string; out S2: TWorktreeState): Boolean;
begin
  Result := True;
  if S = 'detached' then S2 := wsDetached
  else if S = 'attaching' then S2 := wsAttaching
  else if S = 'bound_main' then S2 := wsBoundMain
  else if S = 'creating_wt' then S2 := wsCreatingWT
  else if S = 'bound_worktree' then S2 := wsBoundWorktree
  else if S = 'applying' then S2 := wsApplying
  else if S = 'needs_resolve' then S2 := wsNeedsResolve
  else if S = 'removing' then S2 := wsRemoving
  else if S = 'gone' then S2 := wsGone
  else
  begin
    S2 := wsDetached;
    Result := False;
  end;
end;

function WorkspaceOpToStr(O: TWorkspaceOp): string;
begin
  case O of
    woAttach: Result := 'Attach';
    woTrust: Result := 'Trust';
    woCreateWorktree: Result := 'CreateWorktree';
    woBindWorktree: Result := 'BindWorktree';
    woApply: Result := 'Apply';
    woSyncDirty: Result := 'SyncDirty';
    woRemoveWorktree: Result := 'RemoveWorktree';
    woRefreshStatus: Result := 'RefreshStatus';
    woCancelOp: Result := 'CancelOp';
  end;
end;

function TryStrToWorkspaceOp(const S: string; out O: TWorkspaceOp): Boolean;
begin
  Result := True;
  if S = 'Attach' then O := woAttach
  else if S = 'Trust' then O := woTrust
  else if S = 'CreateWorktree' then O := woCreateWorktree
  else if S = 'BindWorktree' then O := woBindWorktree
  else if S = 'Apply' then O := woApply
  else if S = 'SyncDirty' then O := woSyncDirty
  else if S = 'RemoveWorktree' then O := woRemoveWorktree
  else if S = 'RefreshStatus' then O := woRefreshStatus
  else if S = 'CancelOp' then O := woCancelOp
  else
  begin
    O := woAttach;
    Result := False;
  end;
end;

function ApplyModeToStr(M: TApplyMode): string;
begin
  case M of
    amCommits: Result := 'commits';
    amPatch: Result := 'patch';
    amDirty: Result := 'dirty';
    amThreeWay: Result := 'three_way';
  end;
end;

function TryStrToApplyMode(const S: string; out M: TApplyMode): Boolean;
begin
  Result := True;
  if S = 'commits' then M := amCommits
  else if S = 'patch' then M := amPatch
  else if S = 'dirty' then M := amDirty
  else if S = 'three_way' then M := amThreeWay
  else
  begin
    M := amCommits;
    Result := False;
  end;
end;

function TrustLevelToStr(T: TTrustLevel): string;
begin
  case T of
    tlUntrusted: Result := 'untrusted';
    tlTrusted: Result := 'trusted';
  end;
end;

function TryStrToTrustLevel(const S: string; out T: TTrustLevel): Boolean;
begin
  Result := True;
  if S = 'untrusted' then T := tlUntrusted
  else if S = 'trusted' then T := tlTrusted
  else
  begin
    T := tlUntrusted;
    Result := False;
  end;
end;

function WorktreeRecoveryToStr(R: TWorktreeRecovery): string;
begin
  case R of
    recNone: Result := 'none';
    recRetryWithForce: Result := 'retry_with_force';
    recResolveConflicts: Result := 'resolve_conflicts';
    recEnableDirty: Result := 'enable_dirty';
    recCheckPermissions: Result := 'check_permissions';
    recAttachFirst: Result := 'attach_first';
    recRegisterLifecycle: Result := 'register_lifecycle';
    recVerifyRef: Result := 'verify_ref';
    recNoSpace: Result := 'no_space';
  end;
end;

function TryStrToWorktreeRecovery(const S: string; out R: TWorktreeRecovery): Boolean;
begin
  Result := True;
  if S = 'none' then R := recNone
  else if S = 'retry_with_force' then R := recRetryWithForce
  else if S = 'resolve_conflicts' then R := recResolveConflicts
  else if S = 'enable_dirty' then R := recEnableDirty
  else if S = 'check_permissions' then R := recCheckPermissions
  else if S = 'attach_first' then R := recAttachFirst
  else if S = 'register_lifecycle' then R := recRegisterLifecycle
  else if S = 'verify_ref' then R := recVerifyRef
  else if S = 'no_space' then R := recNoSpace
  else
  begin
    R := recNone;
    Result := False;
  end;
end;

function WorkspaceEventKindToStr(K: TWorkspaceEventKind): string;
begin
  case K of
    wekAttached: Result := 'attached';
    wekTrustChanged: Result := 'trust_changed';
    wekStatusChanged: Result := 'status_changed';
    wekRootChanged: Result := 'root_changed';
    wekWorktreeProgress: Result := 'worktree_progress';
    wekWorktreeReady: Result := 'worktree_ready';
    wekWorktreeOpFailed: Result := 'worktree_op_failed';
    wekApplyPreview: Result := 'apply_preview';
    wekApplyCompleted: Result := 'apply_completed';
    wekApplyNeedsResolve: Result := 'apply_needs_resolve';
  end;
end;

function TryStrToWorkspaceEventKind(const S: string;
  out K: TWorkspaceEventKind): Boolean;
begin
  Result := True;
  if S = 'attached' then K := wekAttached
  else if S = 'trust_changed' then K := wekTrustChanged
  else if S = 'status_changed' then K := wekStatusChanged
  else if S = 'root_changed' then K := wekRootChanged
  else if S = 'worktree_progress' then K := wekWorktreeProgress
  else if S = 'worktree_ready' then K := wekWorktreeReady
  else if S = 'worktree_op_failed' then K := wekWorktreeOpFailed
  else if S = 'apply_preview' then K := wekApplyPreview
  else if S = 'apply_completed' then K := wekApplyCompleted
  else if S = 'apply_needs_resolve' then K := wekApplyNeedsResolve
  else
  begin
    K := wekAttached;
    Result := False;
  end;
end;

function RootKindToStr(R: TRootKind): string;
begin
  case R of
    rkMain: Result := 'main';
    rkWorktree: Result := 'worktree';
  end;
end;

function TryStrToRootKind(const S: string; out R: TRootKind): Boolean;
begin
  Result := True;
  if S = 'main' then R := rkMain
  else if S = 'worktree' then R := rkWorktree
  else
  begin
    R := rkMain;
    Result := False;
  end;
end;

{ ── S8 事件流序列化（崩溃恢复回放）
     对照 grok WorktreeStatus serde + opencode WorktreeEvent
     超越：JSONL 逐行序列化，崩溃后 LoadEvents 回放重建状态 ────────────── }

function SerializeEvent(const AEvent: TWorkspaceEvent): string;
var
  B: IJsonBuilder;
begin
  B := JsonBuilder(256);
  B.BeginObject;
  B.Key('kind'); B.Str(WorkspaceEventKindToStr(AEvent.Kind));
  B.Key('old_root'); B.Str(AEvent.OldRoot);
  B.Key('new_root'); B.Str(AEvent.NewRoot);
  B.Key('root_kind'); B.Str(RootKindToStr(AEvent.RootKind));
  B.Key('phase'); B.Str(AEvent.Phase);
  B.Key('percent'); B.Int(AEvent.Percent);
  B.Key('has_percent'); B.Bool(AEvent.HasPercent);
  B.Key('wt_id'); B.Str(AEvent.WorktreeId);
  B.Key('wt_path'); B.Str(AEvent.WorktreePath);
  B.Key('base_ref'); B.Str(AEvent.BaseRef);
  B.Key('op_name'); B.Str(AEvent.OpName);
  B.Key('error'); B.Str(AEvent.Error);
  B.Key('recovery'); B.Str(AEvent.Recovery);
  B.EndObject;
  Result := B.ToString;
end;

function ExtractField(const ALine, AKey: string; out AValue: string): Boolean;
var
  Prefix, Rest: string;
  P, EndP: Integer;
begin
  Result := False;
  AValue := '';
  Prefix := AKey + '=';
  P := Pos(Prefix, ALine);
  if P = 0 then
    Exit;
  P := P + Length(Prefix);
  Rest := Copy(ALine, P, MaxInt);
  { 值到下一个分号或行尾 }
  EndP := Pos(';', Rest);
  if EndP = 0 then
    AValue := Rest
  else
    AValue := Copy(Rest, 1, EndP - 1);
  Result := True;
end;

function DeserializeEvent(const ALine: string; out AEvent: TWorkspaceEvent): Boolean;
var
  S: string;
  Kind: TWorkspaceEventKind;
  RK: TRootKind;
  Doc: IJsonDocument;
  Root: TJsonValue;
begin
  Result := False;
  AEvent := Default(TWorkspaceEvent);
  // new JSON format first
  if (Length(ALine) > 0) and (ALine[1] = '{') then
  begin
    Doc := JsonParse(ALine);
    if not Doc.HasError then
    begin
      Root := Doc.Root;
      if Root.IsObject then
      begin
        if not Root.ObjectHas('kind') then Exit;
        S := string(Root.ObjectGet('kind').AsStr.ToString);
        if not TryStrToWorkspaceEventKind(S, Kind) then Exit;
        AEvent.Kind := Kind;
        if Root.ObjectHas('old_root') then AEvent.OldRoot := string(Root.ObjectGet('old_root').AsStr.ToString);
        if Root.ObjectHas('new_root') then AEvent.NewRoot := string(Root.ObjectGet('new_root').AsStr.ToString);
        if Root.ObjectHas('root_kind') then
        begin
          S := string(Root.ObjectGet('root_kind').AsStr.ToString);
          if TryStrToRootKind(S, RK) then AEvent.RootKind := RK;
        end;
        if Root.ObjectHas('phase') then AEvent.Phase := string(Root.ObjectGet('phase').AsStr.ToString);
        if Root.ObjectHas('percent') then AEvent.Percent := Integer(Root.ObjectGet('percent').AsInt);
        if Root.ObjectHas('has_percent') then AEvent.HasPercent := Root.ObjectGet('has_percent').AsBool;
        if Root.ObjectHas('wt_id') then AEvent.WorktreeId := string(Root.ObjectGet('wt_id').AsStr.ToString);
        if Root.ObjectHas('wt_path') then AEvent.WorktreePath := string(Root.ObjectGet('wt_path').AsStr.ToString);
        if Root.ObjectHas('base_ref') then AEvent.BaseRef := string(Root.ObjectGet('base_ref').AsStr.ToString);
        if Root.ObjectHas('op_name') then AEvent.OpName := string(Root.ObjectGet('op_name').AsStr.ToString);
        if Root.ObjectHas('error') then AEvent.Error := string(Root.ObjectGet('error').AsStr.ToString);
        if Root.ObjectHas('recovery') then AEvent.Recovery := string(Root.ObjectGet('recovery').AsStr.ToString);
        Exit(True);
      end;
    end;
  end;
  // legacy ';' format fallback
  if not ExtractField(ALine, 'kind', S) then
    Exit;
  if not TryStrToWorkspaceEventKind(S, Kind) then
    Exit;
  AEvent.Kind := Kind;

  ExtractField(ALine, 'old_root', AEvent.OldRoot);
  ExtractField(ALine, 'new_root', AEvent.NewRoot);

  if ExtractField(ALine, 'root_kind', S) then
    if TryStrToRootKind(S, RK) then
      AEvent.RootKind := RK;

  ExtractField(ALine, 'phase', AEvent.Phase);

  if ExtractField(ALine, 'percent', S) then
    AEvent.Percent := StrToIntDef(S, 0);

  if ExtractField(ALine, 'has_percent', S) then
    AEvent.HasPercent := (S = 'True') or (S = 'true');

  ExtractField(ALine, 'wt_id', AEvent.WorktreeId);
  ExtractField(ALine, 'wt_path', AEvent.WorktreePath);
  ExtractField(ALine, 'base_ref', AEvent.BaseRef);
  ExtractField(ALine, 'op_name', AEvent.OpName);
  ExtractField(ALine, 'error', AEvent.Error);
  ExtractField(ALine, 'recovery', AEvent.Recovery);

  Result := True;
end;
{ 三仓对照超越点：codex/grok/opencode 均无显式 op×state 转换表。
  非法 op×state fail-closed -> OpFailed，而非静默执行或崩溃。 }
function CanDispatch(Op: TWorkspaceOp; State: TWorktreeState): Boolean;
begin
  Result := False;
  case Op of
    woAttach:
      { Detached -> Attaching }
      Result := State = wsDetached;
    woTrust:
      { BoundMain/BoundWorktree -> 同状态 }
      Result := State in [wsBoundMain, wsBoundWorktree];
    woCreateWorktree:
      { BoundMain -> CreatingWT }
      Result := State = wsBoundMain;
    woBindWorktree:
      { BoundMain+id -> BoundWorktree
        BoundWorktree+'' -> BoundMain
        CreatingWT+id -> BoundWorktree
        CreatingWT+'' -> BoundMain }
      Result := State in [wsBoundMain, wsBoundWorktree, wsCreatingWT];
    woApply:
      { BoundMain/BoundWorktree/NeedsResolve -> Applying }
      Result := State in [wsBoundMain, wsBoundWorktree, wsNeedsResolve];
    woSyncDirty:
      { L3 dirty 默认关（D26）-> OpFailed；但状态校验通过 }
      Result := State in [wsBoundMain, wsBoundWorktree];
    woRemoveWorktree:
      { BoundWorktree -> Removing }
      Result := State = wsBoundWorktree;
    woRefreshStatus:
      { BoundMain/BoundWorktree/Gone -> 同状态 }
      Result := State in [wsBoundMain, wsBoundWorktree, wsGone];
    woCancelOp:
      { 任何状态合法（幂等 no-op 或中止在途，D16） }
      Result := True;
  end;
end;

{ ── Command 构造 ───────────────────────────────────────────────────────── }

function MakeCommand(Op: TWorkspaceOp): TWorkspaceCommand;
begin
  Result.Op := Op;
  Result.Name := '';
  Result.Ref := '';
  Result.Materializer := 'auto';
  Result.ApplyMode := amCommits;
  Result.TargetId := '';
  Result.Path := '';
end;

function MakeAttachCommand(const APath: string): TWorkspaceCommand;
begin
  Result := MakeCommand(woAttach);
  Result.Path := APath;
end;

function MakeTrustCommand: TWorkspaceCommand;
begin
  Result := MakeCommand(woTrust);
end;

function MakeCreateWorktreeCommand(const AName, ARef,
  AMaterializer: string): TWorkspaceCommand;
begin
  Result := MakeCommand(woCreateWorktree);
  Result.Name := AName;
  Result.Ref := ARef;
  Result.Materializer := AMaterializer;
  if Result.Materializer = '' then
    Result.Materializer := 'auto';
end;

function MakeBindWorktreeCommand(const AId: string): TWorkspaceCommand;
begin
  Result := MakeCommand(woBindWorktree);
  Result.TargetId := AId;
end;

function MakeApplyCommand(AMode: TApplyMode): TWorkspaceCommand;
begin
  Result := MakeCommand(woApply);
  Result.ApplyMode := AMode;
end;

function MakeRemoveWorktreeCommand: TWorkspaceCommand;
begin
  Result := MakeCommand(woRemoveWorktree);
end;

function MakeRefreshStatusCommand: TWorkspaceCommand;
begin
  Result := MakeCommand(woRefreshStatus);
end;

function MakeCancelOpCommand: TWorkspaceCommand;
begin
  Result := MakeCommand(woCancelOp);
end;

{ ── Event 构造 ─────────────────────────────────────────────────────────── }

function InitEvent(AKind: TWorkspaceEventKind): TWorkspaceEvent;
begin
  Result.Kind := AKind;
  Result.OldRoot := '';
  Result.NewRoot := '';
  Result.RootKind := rkMain;
  Result.Phase := '';
  Result.Percent := 0;
  Result.HasPercent := False;
  Result.WorktreeId := '';
  Result.WorktreePath := '';
  Result.BaseRef := '';
  Result.OpName := '';
  Result.Error := '';
  Result.Recovery := '';
end;

function MakeAttachedEvent(const ARoot: string): TWorkspaceEvent;
begin
  Result := InitEvent(wekAttached);
  Result.NewRoot := ARoot;
end;

function MakeTrustChangedEvent(ATrust: TTrustLevel): TWorkspaceEvent;
begin
  Result := InitEvent(wekTrustChanged);
  Result.Phase := TrustLevelToStr(ATrust);
end;

function MakeStatusChangedEvent: TWorkspaceEvent;
begin
  Result := InitEvent(wekStatusChanged);
end;

function MakeRootChangedEvent(const AOld, ANew: string;
  AKind: TRootKind): TWorkspaceEvent;
begin
  Result := InitEvent(wekRootChanged);
  Result.OldRoot := AOld;
  Result.NewRoot := ANew;
  Result.RootKind := AKind;
end;

function MakeWorktreeProgressEvent(const APhase: string;
  APercent: Integer): TWorkspaceEvent;
begin
  Result := InitEvent(wekWorktreeProgress);
  Result.Phase := APhase;
  Result.Percent := APercent;
  Result.HasPercent := True;
end;

function MakeWorktreeReadyEvent(const AId, APath,
  ABaseRef: string): TWorkspaceEvent;
begin
  Result := InitEvent(wekWorktreeReady);
  Result.WorktreeId := AId;
  Result.WorktreePath := APath;
  Result.BaseRef := ABaseRef;
end;

function MakeWorktreeOpFailedEvent(const AOp, AError,
  ARecovery: string): TWorkspaceEvent;
begin
  Result := InitEvent(wekWorktreeOpFailed);
  Result.OpName := AOp;
  Result.Error := AError;
  Result.Recovery := ARecovery;
end;

function MakeApplyCompletedEvent: TWorkspaceEvent;
begin
  Result := InitEvent(wekApplyCompleted);
end;

function MakeApplyNeedsResolveEvent: TWorkspaceEvent;
begin
  Result := InitEvent(wekApplyNeedsResolve);
end;

{ ── Snapshot ───────────────────────────────────────────────────────────── }

function EmptySnapshot: TWorkspaceSnapshot;
begin
  Result.Root := '';
  Result.GitRoot := '';
  Result.State := wsDetached;
  Result.Trust := tlUntrusted;
  Result.ActiveWorktree := '';
  Result.PendingWtId := '';
  Result.PendingWtPath := '';
  Result.PendingWtBaseRef := '';
end;

{ ── TWorkspace ─────────────────────────────────────────────────────────── }

constructor TWorkspace.Create(ALifecycle: IWorktreeLifecycle;
  AAttachFunc: TAttachFunc);
begin
  inherited Create;
  FState := wsDetached;
  FRoot := '';
  FGitRoot := '';
  FTrust := tlUntrusted;
  FActiveWorktree := '';
  FPendingWtId := '';
  FPendingWtPath := '';
  FPendingWtBaseRef := '';
  FLifecycle := ALifecycle;
  FAttachFunc := AAttachFunc;
  SetLength(FEvents, 0);
  FEventRead := 0;
  FHookRegistry := nil;
  FHookSeq := 0;
end;

procedure TWorkspace.SetHookRegistry(AHooks: THookRegistry);
begin
  FHookRegistry := AHooks;
end;

procedure TWorkspace.Emit(const AEvent: TWorkspaceEvent);
var
  N: Integer;
begin
  N := Length(FEvents);
  SetLength(FEvents, N + 1);
  FEvents[N] := AEvent;

  { M10 S3: 全部 workspace 事件经 Emit 单点触发 hooks（kind=事件名，payload=序列化事件） }
  if FHookRegistry <> nil then
  begin
    Inc(FHookSeq);
    FHookRegistry.Fire(htWorkspaceEvent,
      MakeEvent('w' + IntToStr(FHookSeq),
        FormatDateTime('%Y-%m-%dT%H:%M:%S', DateTimeNow),
        'workspace',
        WorkspaceEventKindToStr(AEvent.Kind),
        SerializeEvent(AEvent)),
      nil);
  end;
end;

{ TWorktreeOpFailed }

function TWorktreeOpFailed.Format: string;
var
  I: Integer;
begin
  Result := Op + ' failed: ' + Error;
  if Recovery <> recNone then
    Result := Result + ' (recovery: ' + WorktreeRecoveryToStr(Recovery) + ')';
  if Length(Conflicts) > 0 then
  begin
    Result := Result + ' [conflicts:';
    for I := 0 to High(Conflicts) do
      Result := Result + ' ' + Conflicts[I].Path + '(' + Conflicts[I].ConflictType + ')';
    Result := Result + ']';
  end;
end;

procedure TWorkspace.Fail(const AOp, AError, ARecovery: string);
begin
  Emit(MakeWorktreeOpFailedEvent(AOp, AError, ARecovery));
end;

procedure TWorkspace.Fail(const AFailed: TWorktreeOpFailed);
var
  RecStr: string;
begin
  RecStr := '';
  if AFailed.Recovery <> recNone then
    RecStr := WorktreeRecoveryToStr(AFailed.Recovery);
  Emit(MakeWorktreeOpFailedEvent(AFailed.Op, AFailed.Error, RecStr));
end;

function TWorkspace.RootKind: TRootKind;
begin
  if FActiveWorktree <> '' then
    Result := rkWorktree
  else
    Result := rkMain;
end;

function TWorkspace.Dispatch(const ACmd: TWorkspaceCommand): Boolean;
var
  Ok: Boolean;
  Id, WtPath, BaseRef, Err, OldRoot: string;
  Failed: TWorktreeOpFailed;
  OldState: TWorktreeState;
  OpName: string;
begin
  Result := False;

  { 1. 校验 op×state（fail-closed） }
  if not CanDispatch(ACmd.Op, FState) then
  begin
    Fail(WorkspaceOpToStr(ACmd.Op),
      'illegal op in state ' + WorktreeStateToStr(FState),
      'check current workspace state before dispatch');
    Exit;
  end;

  { S37 状态机回滚防护：dispatch 中 lifecycle 调用若抛非预期异常
    （EOutOfMemory/EAbort/未来未覆盖的 IO 异常等），状态机停留在
    wsCreatingWT/wsApplying/wsRemoving 等 transient 状态，
    下次 CanDispatch 几乎全部拒绝，状态机被卡死。
    修复：保存 OldState，try-except 回滚 + Fail 记录（不 re-raise），
    让 caller 看 Result=False 而非异常穿透 }
  OldState := FState;
  OpName := WorkspaceOpToStr(ACmd.Op);
  try
  { 2. 分派 }
  case ACmd.Op of
    woAttach:
      begin
        FState := wsAttaching;
        if Assigned(FAttachFunc) then
        begin
          Ok := FAttachFunc(ACmd.Path, WtPath, Err);
          if Ok then
          begin
            FGitRoot := WtPath;
            FRoot := WtPath;
            FState := wsBoundMain;
            Emit(MakeAttachedEvent(WtPath));
            Result := True;
          end
          else
          begin
            FState := wsDetached;
            Fail('Attach', Err, 'verify path is a git repository');
            Exit;
          end;
        end
        else
        begin
          FState := wsDetached;
          Fail('Attach', 'attach handler not registered',
            'register attach handler before dispatching Attach');
          Exit;
        end;
      end;

    woTrust:
      begin
        FTrust := tlTrusted;
        Emit(MakeTrustChangedEvent(FTrust));
        Result := True;
      end;

    woCreateWorktree:
      begin
        FState := wsCreatingWT;
        if FLifecycle <> nil then
        begin
          Ok := FLifecycle.CreateWorktree(ACmd.Name, ACmd.Ref,
            ACmd.Materializer, Id, WtPath, BaseRef, Failed);
          if Ok then
          begin
            FPendingWtId := Id;
            FPendingWtPath := WtPath;
            FPendingWtBaseRef := BaseRef;
            { CreatingWT 保持，等待 BindWorktree }
            Emit(MakeWorktreeReadyEvent(Id, WtPath, BaseRef));
            Result := True;
          end
          else
          begin
            FState := wsBoundMain;
            Fail(Failed);
            Exit;
          end;
        end
        else
        begin
          FState := wsBoundMain;
          Fail('CreateWorktree', 'lifecycle not available',
            'register IWorktreeLifecycle');
          Exit;
        end;
      end;

    woBindWorktree:
      begin
        OldRoot := FRoot;
        if ACmd.TargetId = '' then
        begin
          { unbind -> back to main }
          FState := wsBoundMain;
          FActiveWorktree := '';
          FRoot := FGitRoot;
          FPendingWtId := '';
          FPendingWtPath := '';
          FPendingWtBaseRef := '';
          Emit(MakeRootChangedEvent(OldRoot, FRoot, rkMain));
        end
        else
        begin
          { bind to worktree }
          FState := wsBoundWorktree;
          FActiveWorktree := ACmd.TargetId;
          { 逻辑根优先级：显式 Path 注入（恢复已有托管树，M7×D19 刀 2）>
            创建流程 pending 路径 > 保持主仓根。
            恢复场景不 CreateWorktree，pending 为空，Path=托管树路径直接落地；
            创建流程 Path=''，走 pending（现有语义不变）。 }
          if ACmd.Path <> '' then
            FRoot := ACmd.Path
          else if FPendingWtPath <> '' then
            FRoot := FPendingWtPath;
          { S38 创建中 worktree 已绑定，清空 pending 字段 }
          FPendingWtId := '';
          FPendingWtPath := '';
          FPendingWtBaseRef := '';
          Emit(MakeRootChangedEvent(OldRoot, FRoot, rkWorktree));
        end;
        Result := True;
      end;

    woApply:
      begin
        FState := wsApplying;
        if FLifecycle <> nil then
        begin
          Ok := FLifecycle.Apply(ACmd.ApplyMode, Failed);
          if Ok then
          begin
            { apply completed -> back to bound state }
            if FActiveWorktree <> '' then
              FState := wsBoundWorktree
            else
              FState := wsBoundMain;
            Emit(MakeApplyCompletedEvent);
            Result := True;
          end
          else if Failed.Recovery = recResolveConflicts then
          begin
            { 冲突 -> NeedsResolve }
            FState := wsNeedsResolve;
            Emit(MakeApplyNeedsResolveEvent);
            Fail(Failed);
            Exit;
          end
          else
          begin
            if FActiveWorktree <> '' then
              FState := wsBoundWorktree
            else
              FState := wsBoundMain;
            Fail(Failed);
            Exit;
          end;
        end
        else
        begin
          if FActiveWorktree <> '' then
            FState := wsBoundWorktree
          else
            FState := wsBoundMain;
          Fail('Apply', 'lifecycle not available',
            'register IWorktreeLifecycle');
          Exit;
        end;
      end;

    woSyncDirty:
      begin
        { L3 dirty 默认关（D26） }
        Fail('SyncDirty', 'L3 dirty mode disabled by default',
          'enable dirty mode explicitly if needed');
        Exit;
      end;

    woRemoveWorktree:
      begin
        FState := wsRemoving;
        if FLifecycle <> nil then
        begin
          Ok := FLifecycle.RemoveWorktree(FActiveWorktree, Failed);
          if Ok then
          begin
            FState := wsGone;
            FActiveWorktree := '';
            FRoot := FGitRoot;
            { Gone -> BoundMain（回主，ARCHITECTURE §6） }
            Emit(MakeRootChangedEvent('', FRoot, rkMain));
            FState := wsBoundMain;
            Result := True;
          end
          else
          begin
            FState := wsBoundWorktree;
            Fail(Failed);
            Exit;
          end;
        end
        else
        begin
          FState := wsBoundWorktree;
          Fail('RemoveWorktree', 'lifecycle not available',
            'register IWorktreeLifecycle');
          Exit;
        end;
      end;

    woRefreshStatus:
      begin
        Emit(MakeStatusChangedEvent);
        Result := True;
      end;

    woCancelOp:
      begin
        case FState of
          wsCreatingWT:
            begin
              { 中止 + 清理半成品（D16：不杀 Agent） }
              if (FLifecycle <> nil) and (FPendingWtId <> '') then
                FLifecycle.RemoveWorktree(FPendingWtId, Failed);
              FPendingWtId := '';
              FPendingWtPath := '';
              FPendingWtBaseRef := '';
              FState := wsBoundMain;
              Result := True;
            end;
          wsApplying:
            begin
              { 中止；留 NeedsResolve 或回 bound（D16：不自动 Remove） }
              if FActiveWorktree <> '' then
                FState := wsBoundWorktree
              else
                FState := wsBoundMain;
              Result := True;
            end;
          wsRemoving:
            begin
              { 中止；树可能仍在（D16：不推进 Agent） }
              FState := wsBoundWorktree;
              Result := True;
            end;
         else
           begin
             { 无在途 -> 幂等 no-op }
             Result := True;
           end;
         end;
       end;
  end;
  except
    on E: Exception do
    begin
      { S37 异常穿透：回滚 FState 防 dispatch 后状态机卡死
        说明：Result 自动为 False（未设 True）；Fail 记事件给 caller 看 }
      FState := OldState;
      Fail(OpName,
        'dispatch raised exception: ' + E.Message,
        'check lifecycle implementation for unhandled exceptions');
    end;
  end;
end;

function TWorkspace.Snapshot: TWorkspaceSnapshot;
begin
  Result.Root := FRoot;
  Result.GitRoot := FGitRoot;
  Result.State := FState;
  Result.Trust := FTrust;
  Result.ActiveWorktree := FActiveWorktree;
  { S38 创建中 worktree 可见性 }
  Result.PendingWtId := FPendingWtId;
  Result.PendingWtPath := FPendingWtPath;
  Result.PendingWtBaseRef := FPendingWtBaseRef;
end;

function TWorkspace.EventCount: Integer;
begin
  Result := Length(FEvents) - FEventRead;
end;

function TWorkspace.PopEvent(out AEvent: TWorkspaceEvent): Boolean;
begin
  if FEventRead >= Length(FEvents) then
  begin
    Result := False;
    Exit;
  end;
  AEvent := FEvents[FEventRead];
  Inc(FEventRead);
  Result := True;
end;

procedure TWorkspace.ClearEvents;
begin
  SetLength(FEvents, 0);
  FEventRead := 0;
  FHookRegistry := nil;
  FHookSeq := 0;
end;

end.
