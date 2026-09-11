unit code888.workspace;
{**
 * workspace — 门面（facade）：聚合 core 子域。
 * 治理收口：原单文件大而全（1182行）已拆分：
 *   - code888.workspace.core      → 状态机/Command/Event总线/编排（TWorkspace）
 *   - code888.workspace.git       → 只读结构化语义（IGitRepository）
 *   - code888.workspace.worktree  → lifecycle 实际 IO（TWorktreeLifecycle）
 *   - code888.workspace.permission→ 权限裁决（Decide）
 * 本单元仅薄转发，保持调用方零改动；新代码优先直用子域单元。
 * 性能/资源/异常语义由 core 单元承载，本门面零拷贝透传。
 * B113 决议类推：薄转发全部保留（cli/restore/worktree 经此门面消费，直连 core 违背分层）。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  code888.workspace.core;

// —— 类型透传（core）——
type
  TWorktreeState = code888.workspace.core.TWorktreeState;
  TWorkspaceOp = code888.workspace.core.TWorkspaceOp;
  TApplyMode = code888.workspace.core.TApplyMode;
  TWorktreeRecovery = code888.workspace.core.TWorktreeRecovery;
  TFileConflict = code888.workspace.core.TFileConflict;
  TFileConflictArray = code888.workspace.core.TFileConflictArray;
  TWorktreeOpFailed = code888.workspace.core.TWorktreeOpFailed;
  TTrustLevel = code888.workspace.core.TTrustLevel;
  TRootKind = code888.workspace.core.TRootKind;
  TWorkspaceCommand = code888.workspace.core.TWorkspaceCommand;
  TWorkspaceEventKind = code888.workspace.core.TWorkspaceEventKind;
  TWorkspaceEvent = code888.workspace.core.TWorkspaceEvent;
  TWorkspaceEventArray = code888.workspace.core.TWorkspaceEventArray;
  TWorkspaceSnapshot = code888.workspace.core.TWorkspaceSnapshot;
  IWorktreeLifecycle = code888.workspace.core.IWorktreeLifecycle;
  TAttachFunc = code888.workspace.core.TAttachFunc;
  TWorkspace = code888.workspace.core.TWorkspace;

// —— 枚举值透传（core）：Pascal 枚举标识符不随类型别名透传，
// 调用方经本门面取 ws*/wo*/am*/rec*/wek* 等，不直连 core（薄转发；零拷贝常量单源）
const
  wsDetached: TWorktreeState = code888.workspace.core.wsDetached;
  wsAttaching: TWorktreeState = code888.workspace.core.wsAttaching;
  wsBoundMain: TWorktreeState = code888.workspace.core.wsBoundMain;
  wsCreatingWT: TWorktreeState = code888.workspace.core.wsCreatingWT;
  wsBoundWorktree: TWorktreeState = code888.workspace.core.wsBoundWorktree;
  wsApplying: TWorktreeState = code888.workspace.core.wsApplying;
  wsNeedsResolve: TWorktreeState = code888.workspace.core.wsNeedsResolve;
  wsRemoving: TWorktreeState = code888.workspace.core.wsRemoving;
  wsGone: TWorktreeState = code888.workspace.core.wsGone;

  woAttach: TWorkspaceOp = code888.workspace.core.woAttach;
  woTrust: TWorkspaceOp = code888.workspace.core.woTrust;
  woCreateWorktree: TWorkspaceOp = code888.workspace.core.woCreateWorktree;
  woBindWorktree: TWorkspaceOp = code888.workspace.core.woBindWorktree;
  woApply: TWorkspaceOp = code888.workspace.core.woApply;
  woSyncDirty: TWorkspaceOp = code888.workspace.core.woSyncDirty;
  woRemoveWorktree: TWorkspaceOp = code888.workspace.core.woRemoveWorktree;
  woRefreshStatus: TWorkspaceOp = code888.workspace.core.woRefreshStatus;
  woCancelOp: TWorkspaceOp = code888.workspace.core.woCancelOp;

  amCommits: TApplyMode = code888.workspace.core.amCommits;
  amPatch: TApplyMode = code888.workspace.core.amPatch;
  amDirty: TApplyMode = code888.workspace.core.amDirty;
  amThreeWay: TApplyMode = code888.workspace.core.amThreeWay;

  recNone: TWorktreeRecovery = code888.workspace.core.recNone;
  recRetryWithForce: TWorktreeRecovery = code888.workspace.core.recRetryWithForce;
  recResolveConflicts: TWorktreeRecovery = code888.workspace.core.recResolveConflicts;
  recEnableDirty: TWorktreeRecovery = code888.workspace.core.recEnableDirty;
  recCheckPermissions: TWorktreeRecovery = code888.workspace.core.recCheckPermissions;
  recAttachFirst: TWorktreeRecovery = code888.workspace.core.recAttachFirst;
  recRegisterLifecycle: TWorktreeRecovery = code888.workspace.core.recRegisterLifecycle;
  recVerifyRef: TWorktreeRecovery = code888.workspace.core.recVerifyRef;
  recNoSpace: TWorktreeRecovery = code888.workspace.core.recNoSpace;

  tlUntrusted: TTrustLevel = code888.workspace.core.tlUntrusted;
  tlTrusted: TTrustLevel = code888.workspace.core.tlTrusted;

  rkMain: TRootKind = code888.workspace.core.rkMain;
  rkWorktree: TRootKind = code888.workspace.core.rkWorktree;

  wekAttached: TWorkspaceEventKind = code888.workspace.core.wekAttached;
  wekTrustChanged: TWorkspaceEventKind = code888.workspace.core.wekTrustChanged;
  wekStatusChanged: TWorkspaceEventKind = code888.workspace.core.wekStatusChanged;
  wekRootChanged: TWorkspaceEventKind = code888.workspace.core.wekRootChanged;
  wekWorktreeProgress: TWorkspaceEventKind = code888.workspace.core.wekWorktreeProgress;
  wekWorktreeReady: TWorkspaceEventKind = code888.workspace.core.wekWorktreeReady;
  wekWorktreeOpFailed: TWorkspaceEventKind = code888.workspace.core.wekWorktreeOpFailed;
  wekApplyPreview: TWorkspaceEventKind = code888.workspace.core.wekApplyPreview;
  wekApplyCompleted: TWorkspaceEventKind = code888.workspace.core.wekApplyCompleted;
  wekApplyNeedsResolve: TWorkspaceEventKind = code888.workspace.core.wekApplyNeedsResolve;

// —— core 门面（零拷贝 inline 透传）——
function WorktreeStateToStr(S: TWorktreeState): string; inline;
function TryStrToWorktreeState(const S: string; out S2: TWorktreeState): Boolean; inline;
function WorkspaceOpToStr(O: TWorkspaceOp): string; inline;
function TryStrToWorkspaceOp(const S: string; out O: TWorkspaceOp): Boolean; inline;
function ApplyModeToStr(M: TApplyMode): string; inline;
function TryStrToApplyMode(const S: string; out M: TApplyMode): Boolean; inline;
function TrustLevelToStr(T: TTrustLevel): string; inline;
function TryStrToTrustLevel(const S: string; out T: TTrustLevel): Boolean; inline;
function WorktreeRecoveryToStr(R: TWorktreeRecovery): string; inline;
function TryStrToWorktreeRecovery(const S: string; out R: TWorktreeRecovery): Boolean; inline;
function WorkspaceEventKindToStr(K: TWorkspaceEventKind): string; inline;
function TryStrToWorkspaceEventKind(const S: string; out K: TWorkspaceEventKind): Boolean; inline;
function RootKindToStr(R: TRootKind): string; inline;
function TryStrToRootKind(const S: string; out R: TRootKind): Boolean; inline;
function SerializeEvent(const AEvent: TWorkspaceEvent): string; inline;
function DeserializeEvent(const ALine: string; out AEvent: TWorkspaceEvent): Boolean; inline;
function CanDispatch(Op: TWorkspaceOp; State: TWorktreeState): Boolean; inline;
function MakeCommand(Op: TWorkspaceOp): TWorkspaceCommand; inline;
function MakeAttachCommand(const APath: string): TWorkspaceCommand; inline;
function MakeTrustCommand: TWorkspaceCommand; inline;
function MakeCreateWorktreeCommand(const AName, ARef,
  AMaterializer: string): TWorkspaceCommand; inline;
function MakeBindWorktreeCommand(const AId: string): TWorkspaceCommand; inline;
function MakeApplyCommand(AMode: TApplyMode): TWorkspaceCommand; inline;
function MakeRemoveWorktreeCommand: TWorkspaceCommand; inline;
function MakeRefreshStatusCommand: TWorkspaceCommand; inline;
function MakeCancelOpCommand: TWorkspaceCommand; inline;
function MakeAttachedEvent(const ARoot: string): TWorkspaceEvent; inline;
function MakeTrustChangedEvent(ATrust: TTrustLevel): TWorkspaceEvent; inline;
function MakeStatusChangedEvent: TWorkspaceEvent; inline;
function MakeRootChangedEvent(const AOld, ANew: string;
  AKind: TRootKind): TWorkspaceEvent; inline;
function MakeWorktreeProgressEvent(const APhase: string;
  APercent: Integer): TWorkspaceEvent; inline;
function MakeWorktreeReadyEvent(const AId, APath,
  ABaseRef: string): TWorkspaceEvent; inline;
function MakeWorktreeOpFailedEvent(const AOp, AError,
  ARecovery: string): TWorkspaceEvent; inline;
function MakeApplyCompletedEvent: TWorkspaceEvent; inline;
function MakeApplyNeedsResolveEvent: TWorkspaceEvent; inline;

implementation

function WorktreeStateToStr(S: TWorktreeState): string;
begin
  Result := code888.workspace.core.WorktreeStateToStr(S);
end;

function TryStrToWorktreeState(const S: string; out S2: TWorktreeState): Boolean;
begin
  Result := code888.workspace.core.TryStrToWorktreeState(S, S2);
end;

function WorkspaceOpToStr(O: TWorkspaceOp): string;
begin
  Result := code888.workspace.core.WorkspaceOpToStr(O);
end;

function TryStrToWorkspaceOp(const S: string; out O: TWorkspaceOp): Boolean;
begin
  Result := code888.workspace.core.TryStrToWorkspaceOp(S, O);
end;

function ApplyModeToStr(M: TApplyMode): string;
begin
  Result := code888.workspace.core.ApplyModeToStr(M);
end;

function TryStrToApplyMode(const S: string; out M: TApplyMode): Boolean;
begin
  Result := code888.workspace.core.TryStrToApplyMode(S, M);
end;

function TrustLevelToStr(T: TTrustLevel): string;
begin
  Result := code888.workspace.core.TrustLevelToStr(T);
end;

function TryStrToTrustLevel(const S: string; out T: TTrustLevel): Boolean;
begin
  Result := code888.workspace.core.TryStrToTrustLevel(S, T);
end;

function WorktreeRecoveryToStr(R: TWorktreeRecovery): string;
begin
  Result := code888.workspace.core.WorktreeRecoveryToStr(R);
end;

function TryStrToWorktreeRecovery(const S: string; out R: TWorktreeRecovery): Boolean;
begin
  Result := code888.workspace.core.TryStrToWorktreeRecovery(S, R);
end;

function WorkspaceEventKindToStr(K: TWorkspaceEventKind): string;
begin
  Result := code888.workspace.core.WorkspaceEventKindToStr(K);
end;

function TryStrToWorkspaceEventKind(const S: string; out K: TWorkspaceEventKind): Boolean;
begin
  Result := code888.workspace.core.TryStrToWorkspaceEventKind(S, K);
end;

function RootKindToStr(R: TRootKind): string;
begin
  Result := code888.workspace.core.RootKindToStr(R);
end;

function TryStrToRootKind(const S: string; out R: TRootKind): Boolean;
begin
  Result := code888.workspace.core.TryStrToRootKind(S, R);
end;

function SerializeEvent(const AEvent: TWorkspaceEvent): string;
begin
  Result := code888.workspace.core.SerializeEvent(AEvent);
end;

function DeserializeEvent(const ALine: string; out AEvent: TWorkspaceEvent): Boolean;
begin
  Result := code888.workspace.core.DeserializeEvent(ALine, AEvent);
end;

function CanDispatch(Op: TWorkspaceOp; State: TWorktreeState): Boolean;
begin
  Result := code888.workspace.core.CanDispatch(Op, State);
end;

function MakeCommand(Op: TWorkspaceOp): TWorkspaceCommand;
begin
  Result := code888.workspace.core.MakeCommand(Op);
end;

function MakeAttachCommand(const APath: string): TWorkspaceCommand;
begin
  Result := code888.workspace.core.MakeAttachCommand(APath);
end;

function MakeTrustCommand: TWorkspaceCommand;
begin
  Result := code888.workspace.core.MakeTrustCommand;
end;

function MakeCreateWorktreeCommand(const AName, ARef,
  AMaterializer: string): TWorkspaceCommand;
begin
  Result := code888.workspace.core.MakeCreateWorktreeCommand(AName, ARef, AMaterializer);
end;

function MakeBindWorktreeCommand(const AId: string): TWorkspaceCommand;
begin
  Result := code888.workspace.core.MakeBindWorktreeCommand(AId);
end;

function MakeApplyCommand(AMode: TApplyMode): TWorkspaceCommand;
begin
  Result := code888.workspace.core.MakeApplyCommand(AMode);
end;

function MakeRemoveWorktreeCommand: TWorkspaceCommand;
begin
  Result := code888.workspace.core.MakeRemoveWorktreeCommand;
end;

function MakeRefreshStatusCommand: TWorkspaceCommand;
begin
  Result := code888.workspace.core.MakeRefreshStatusCommand;
end;

function MakeCancelOpCommand: TWorkspaceCommand;
begin
  Result := code888.workspace.core.MakeCancelOpCommand;
end;

function MakeAttachedEvent(const ARoot: string): TWorkspaceEvent;
begin
  Result := code888.workspace.core.MakeAttachedEvent(ARoot);
end;

function MakeTrustChangedEvent(ATrust: TTrustLevel): TWorkspaceEvent;
begin
  Result := code888.workspace.core.MakeTrustChangedEvent(ATrust);
end;

function MakeStatusChangedEvent: TWorkspaceEvent;
begin
  Result := code888.workspace.core.MakeStatusChangedEvent;
end;

function MakeRootChangedEvent(const AOld, ANew: string;
  AKind: TRootKind): TWorkspaceEvent;
begin
  Result := code888.workspace.core.MakeRootChangedEvent(AOld, ANew, AKind);
end;

function MakeWorktreeProgressEvent(const APhase: string;
  APercent: Integer): TWorkspaceEvent;
begin
  Result := code888.workspace.core.MakeWorktreeProgressEvent(APhase, APercent);
end;

function MakeWorktreeReadyEvent(const AId, APath,
  ABaseRef: string): TWorkspaceEvent;
begin
  Result := code888.workspace.core.MakeWorktreeReadyEvent(AId, APath, ABaseRef);
end;

function MakeWorktreeOpFailedEvent(const AOp, AError,
  ARecovery: string): TWorkspaceEvent;
begin
  Result := code888.workspace.core.MakeWorktreeOpFailedEvent(AOp, AError, ARecovery);
end;

function MakeApplyCompletedEvent: TWorkspaceEvent;
begin
  Result := code888.workspace.core.MakeApplyCompletedEvent;
end;

function MakeApplyNeedsResolveEvent: TWorkspaceEvent;
begin
  Result := code888.workspace.core.MakeApplyNeedsResolveEvent;
end;

end.
