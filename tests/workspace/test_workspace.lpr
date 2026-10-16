program test_workspace;

{$I nextpas.core.settings.inc}

uses
  nextpas.core.thread.init,
  nextpas.core.base,
  nextpas.core.fs,
  nextpas.core.path,
  nextpas.core.exception,
  nextpas.core.test,
  code888.protocol,
  code888.hooks,
  code888.workspace.core,
  code888.workspace.restore,
  wstest.attach;

var
  T: TTestSuite;
  GHookKinds: array of string;
  GHookPayloads: array of string;

procedure WsHookClear;
begin
  SetLength(GHookKinds, 0);
  SetLength(GHookPayloads, 0);
end;

procedure WsHookCb(const ACtx: THookContext);
var
  N: Integer;
begin
  N := Length(GHookKinds);
  SetLength(GHookKinds, N + 1);
  GHookKinds[N] := ACtx.Event.Kind;
  SetLength(GHookPayloads, N + 1);
  GHookPayloads[N] := string(ACtx.Event.Payload);
end;

function WsHookHasKind(const K: string): Boolean;
var
  I: Integer;
begin
  Result := False;
  for I := 0 to Length(GHookKinds) - 1 do
    if GHookKinds[I] = K then
      Exit(True);
end;

function LowerAscii(const S: string): string;
var
  I: Integer;
begin
  Result := S;
  for I := 1 to Length(Result) do
    if Result[I] in ['A'..'Z'] then
      Result[I] := Chr(Ord(Result[I]) + 32);
end;

{ ── mock worktree lifecycle ────────────────────────────────────────────── }
type
  TMockLifecycle = class(TInterfacedObject, IWorktreeLifecycle)
  public
    CreateCallCount: Integer;
    RemoveCallCount: Integer;
    ApplyCallCount: Integer;
    CreateResult: Boolean;
    RemoveResult: Boolean;
    ApplyResult: Boolean;
    CreateError: string;
    RemoveError: string;
    ApplyError: string;
    CreateRecovery: TWorktreeRecovery;
    RemoveRecovery: TWorktreeRecovery;
    ApplyRecovery: TWorktreeRecovery;
    LastCreateName: string;
    LastCreateRef: string;
    LastCreateMat: string;
    LastRemoveId: string;
    LastApplyMode: TApplyMode;
    { S37 Dispatch 状态回滚测试：模拟 lifecycle 抛非预期异常 }
    CreateRaises: Boolean;
    ApplyRaises: Boolean;
    RemoveRaises: Boolean;
    constructor Create;
    function CreateWorktree(const AName, ARef, AMaterializer: string;
      out AId, APath, ABaseRef: string;
      out AFailed: TWorktreeOpFailed): Boolean;
    function RemoveWorktree(const AId: string;
      out AFailed: TWorktreeOpFailed): Boolean;
    function Apply(AMode: TApplyMode;
      out AFailed: TWorktreeOpFailed): Boolean;
  end;

constructor TMockLifecycle.Create;
begin
  inherited;
  CreateCallCount := 0;
  RemoveCallCount := 0;
  ApplyCallCount := 0;
  CreateResult := True;
  RemoveResult := True;
  ApplyResult := True;
  CreateError := '';
  RemoveError := '';
  ApplyError := '';
  CreateRecovery := recNone;
  RemoveRecovery := recNone;
  ApplyRecovery := recNone;
  CreateRaises := False;
  ApplyRaises := False;
  RemoveRaises := False;
end;

function TMockLifecycle.CreateWorktree(const AName, ARef, AMaterializer: string;
  out AId, APath, ABaseRef: string;
  out AFailed: TWorktreeOpFailed): Boolean;
begin
  if CreateRaises then
    raise Exception.Create('mock create error');
  Inc(CreateCallCount);
  LastCreateName := AName;
  LastCreateRef := ARef;
  LastCreateMat := AMaterializer;
  AId := 'wt-mock-1';
  APath := PathJoinN([GetTempDir, 'code888', 'worktrees', 'wt-mock-1']);
  ABaseRef := 'abc123';
  AFailed.Op := 'CreateWorktree';
  AFailed.Error := CreateError;
  AFailed.Recovery := CreateRecovery;
  SetLength(AFailed.Conflicts, 0);
  Result := CreateResult;
end;

function TMockLifecycle.RemoveWorktree(const AId: string;
  out AFailed: TWorktreeOpFailed): Boolean;
begin
  Inc(RemoveCallCount);
  LastRemoveId := AId;
  AFailed.Op := 'RemoveWorktree';
  AFailed.Error := RemoveError;
  AFailed.Recovery := RemoveRecovery;
  SetLength(AFailed.Conflicts, 0);
  Result := RemoveResult;
end;

function TMockLifecycle.Apply(AMode: TApplyMode;
  out AFailed: TWorktreeOpFailed): Boolean;
begin
  Inc(ApplyCallCount);
  LastApplyMode := AMode;
  AFailed.Op := 'Apply';
  AFailed.Error := ApplyError;
  AFailed.Recovery := ApplyRecovery;
  SetLength(AFailed.Conflicts, 0);
  Result := ApplyResult;
end;

{ ── 枚举编解码 ────────────────────────────────────────────────────────── }

procedure TestWorktreeStateStrRoundTrip;
var
  S: TWorktreeState;
  Str: string;
  Ok: Boolean;
  I: Integer;
  States: array[0..8] of TWorktreeState;
begin
  States[0] := code888.workspace.core.wsDetached;
  States[1] := code888.workspace.core.wsAttaching;
  States[2] := code888.workspace.core.wsBoundMain;
  States[3] := code888.workspace.core.wsCreatingWT;
  States[4] := code888.workspace.core.wsBoundWorktree;
  States[5] := code888.workspace.core.wsApplying;
  States[6] := code888.workspace.core.wsNeedsResolve;
  States[7] := code888.workspace.core.wsRemoving;
  States[8] := code888.workspace.core.wsGone;
  for I := 0 to 8 do
  begin
    Str := WorktreeStateToStr(States[I]);
    Ok := TryStrToWorktreeState(Str, S);
    CheckTrue(Ok, 'roundtrip ok ' + Str);
    CheckTrue(S = States[I], 'roundtrip equal ' + Str);
  end;
end;

procedure TestWorktreeStateUnknownStr;
var
  S: TWorktreeState;
  Ok: Boolean;
begin
  Ok := TryStrToWorktreeState('bogus', S);
  CheckFalse(Ok, 'unknown state str -> false');
end;

procedure TestWorkspaceOpStrRoundTrip;
var
  O: TWorkspaceOp;
  Str: string;
  Ok: Boolean;
  I: Integer;
  Ops: array[0..8] of TWorkspaceOp;
begin
  Ops[0] := code888.workspace.core.woAttach;
  Ops[1] := code888.workspace.core.woTrust;
  Ops[2] := code888.workspace.core.woCreateWorktree;
  Ops[3] := code888.workspace.core.woBindWorktree;
  Ops[4] := code888.workspace.core.woApply;
  Ops[5] := code888.workspace.core.woSyncDirty;
  Ops[6] := code888.workspace.core.woRemoveWorktree;
  Ops[7] := code888.workspace.core.woRefreshStatus;
  Ops[8] := code888.workspace.core.woCancelOp;
  for I := 0 to 8 do
  begin
    Str := WorkspaceOpToStr(Ops[I]);
    Ok := TryStrToWorkspaceOp(Str, O);
    CheckTrue(Ok, 'roundtrip ok ' + Str);
    CheckTrue(O = Ops[I], 'roundtrip equal ' + Str);
  end;
end;

procedure TestApplyModeStrRoundTrip;
var
  M: TApplyMode;
  Str: string;
  Ok: Boolean;
begin
  Str := ApplyModeToStr(amCommits);
  Ok := TryStrToApplyMode(Str, M);
  CheckTrue(Ok, 'roundtrip commits');
  CheckTrue(M = amCommits, 'equal commits');
  Str := ApplyModeToStr(amPatch);
  Ok := TryStrToApplyMode(Str, M);
  CheckTrue(Ok, 'roundtrip patch');
  CheckTrue(M = amPatch, 'equal patch');
  Str := ApplyModeToStr(amDirty);
  Ok := TryStrToApplyMode(Str, M);
  CheckTrue(Ok, 'roundtrip dirty');
  CheckTrue(M = amDirty, 'equal dirty');
end;

procedure TestTrustLevelStrRoundTrip;
var
  T2: TTrustLevel;
  Str: string;
  Ok: Boolean;
begin
  Str := TrustLevelToStr(tlUntrusted);
  Ok := TryStrToTrustLevel(Str, T2);
  CheckTrue(Ok, 'roundtrip untrusted');
  CheckTrue(T2 = tlUntrusted, 'equal untrusted');
  Str := TrustLevelToStr(tlTrusted);
  Ok := TryStrToTrustLevel(Str, T2);
  CheckTrue(Ok, 'roundtrip trusted');
  CheckTrue(T2 = tlTrusted, 'equal trusted');
end;

{ ── 状态机 CanDispatch ────────────────────────────────────────────────── }

procedure TestCanDispatchAttach;
begin
  CheckTrue(CanDispatch(code888.workspace.core.woAttach, code888.workspace.core.wsDetached), 'attach from detached');
  CheckFalse(CanDispatch(code888.workspace.core.woAttach, code888.workspace.core.wsBoundMain), 'attach from bound_main');
  CheckFalse(CanDispatch(code888.workspace.core.woAttach, code888.workspace.core.wsBoundWorktree), 'attach from bound_wt');
end;

procedure TestCanDispatchTrust;
begin
  CheckTrue(CanDispatch(code888.workspace.core.woTrust, code888.workspace.core.wsBoundMain), 'trust from bound_main');
  CheckTrue(CanDispatch(code888.workspace.core.woTrust, code888.workspace.core.wsBoundWorktree), 'trust from bound_wt');
  CheckFalse(CanDispatch(code888.workspace.core.woTrust, code888.workspace.core.wsDetached), 'trust from detached');
  CheckFalse(CanDispatch(code888.workspace.core.woTrust, code888.workspace.core.wsApplying), 'trust from applying');
end;

procedure TestCanDispatchCreateWorktree;
begin
  CheckTrue(CanDispatch(code888.workspace.core.woCreateWorktree, code888.workspace.core.wsBoundMain), 'create from bound_main');
  CheckFalse(CanDispatch(code888.workspace.core.woCreateWorktree, code888.workspace.core.wsDetached), 'create from detached');
  CheckFalse(CanDispatch(code888.workspace.core.woCreateWorktree, code888.workspace.core.wsBoundWorktree), 'create from bound_wt');
end;

procedure TestCanDispatchBindWorktree;
begin
  CheckTrue(CanDispatch(code888.workspace.core.woBindWorktree, code888.workspace.core.wsBoundMain), 'bind from bound_main');
  CheckTrue(CanDispatch(code888.workspace.core.woBindWorktree, code888.workspace.core.wsBoundWorktree), 'bind from bound_wt');
  CheckTrue(CanDispatch(code888.workspace.core.woBindWorktree, code888.workspace.core.wsCreatingWT), 'bind from creating_wt');
  CheckFalse(CanDispatch(code888.workspace.core.woBindWorktree, code888.workspace.core.wsDetached), 'bind from detached');
end;

procedure TestCanDispatchApply;
begin
  CheckTrue(CanDispatch(code888.workspace.core.woApply, code888.workspace.core.wsBoundMain), 'apply from bound_main');
  CheckTrue(CanDispatch(code888.workspace.core.woApply, code888.workspace.core.wsBoundWorktree), 'apply from bound_wt');
  CheckTrue(CanDispatch(code888.workspace.core.woApply, code888.workspace.core.wsNeedsResolve), 'apply from needs_resolve');
  CheckFalse(CanDispatch(code888.workspace.core.woApply, code888.workspace.core.wsDetached), 'apply from detached');
end;

procedure TestCanDispatchSyncDirty;
begin
  CheckTrue(CanDispatch(code888.workspace.core.woSyncDirty, code888.workspace.core.wsBoundMain), 'syncdirty from bound_main');
  CheckTrue(CanDispatch(code888.workspace.core.woSyncDirty, code888.workspace.core.wsBoundWorktree), 'syncdirty from bound_wt');
  CheckFalse(CanDispatch(code888.workspace.core.woSyncDirty, code888.workspace.core.wsDetached), 'syncdirty from detached');
end;

procedure TestCanDispatchRemoveWorktree;
begin
  CheckTrue(CanDispatch(code888.workspace.core.woRemoveWorktree, code888.workspace.core.wsBoundWorktree), 'remove from bound_wt');
  CheckFalse(CanDispatch(code888.workspace.core.woRemoveWorktree, code888.workspace.core.wsBoundMain), 'remove from bound_main');
  CheckFalse(CanDispatch(code888.workspace.core.woRemoveWorktree, code888.workspace.core.wsDetached), 'remove from detached');
end;

procedure TestCanDispatchRefreshStatus;
begin
  CheckTrue(CanDispatch(code888.workspace.core.woRefreshStatus, code888.workspace.core.wsBoundMain), 'refresh from bound_main');
  CheckTrue(CanDispatch(code888.workspace.core.woRefreshStatus, code888.workspace.core.wsBoundWorktree), 'refresh from bound_wt');
  CheckTrue(CanDispatch(code888.workspace.core.woRefreshStatus, code888.workspace.core.wsGone), 'refresh from gone');
  CheckFalse(CanDispatch(code888.workspace.core.woRefreshStatus, code888.workspace.core.wsDetached), 'refresh from detached');
end;

procedure TestCanDispatchCancelOpAlways;
var
  S: TWorktreeState;
  AllStates: array[0..8] of TWorktreeState;
  I: Integer;
begin
  AllStates[0] := code888.workspace.core.wsDetached;
  AllStates[1] := code888.workspace.core.wsAttaching;
  AllStates[2] := code888.workspace.core.wsBoundMain;
  AllStates[3] := code888.workspace.core.wsCreatingWT;
  AllStates[4] := code888.workspace.core.wsBoundWorktree;
  AllStates[5] := code888.workspace.core.wsApplying;
  AllStates[6] := code888.workspace.core.wsNeedsResolve;
  AllStates[7] := code888.workspace.core.wsRemoving;
  AllStates[8] := code888.workspace.core.wsGone;
  for I := 0 to 8 do
  begin
    S := AllStates[I];
    CheckTrue(CanDispatch(code888.workspace.core.woCancelOp, S),
      'cancel from ' + WorktreeStateToStr(S));
  end;
end;

{ ── Command 构造 ──────────────────────────────────────────────────────── }

procedure TestMakeAttachCommand;
var
  C: TWorkspaceCommand;
begin
  C := MakeAttachCommand('/repo/path');
  CheckTrue(C.Op = code888.workspace.core.woAttach, 'op attach');
  CheckEqual(C.Path, '/repo/path', 'path');
  CheckEqual(C.Materializer, 'auto', 'default materializer');
end;

procedure TestMakeCreateWorktreeCommand;
var
  C: TWorkspaceCommand;
begin
  C := MakeCreateWorktreeCommand('feat', 'main', 'linked');
  CheckTrue(C.Op = code888.workspace.core.woCreateWorktree, 'op create');
  CheckEqual(C.Name, 'feat', 'name');
  CheckEqual(C.Ref, 'main', 'ref');
  CheckEqual(C.Materializer, 'linked', 'materializer');
end;

procedure TestMakeCreateWorktreeDefaultMat;
var
  C: TWorkspaceCommand;
begin
  C := MakeCreateWorktreeCommand('feat', 'main', '');
  CheckEqual(C.Materializer, 'auto', 'empty materializer defaults to auto');
end;

procedure TestMakeBindWorktreeCommand;
var
  C: TWorkspaceCommand;
begin
  C := MakeBindWorktreeCommand('wt-1');
  CheckTrue(C.Op = code888.workspace.core.woBindWorktree, 'op bind');
  CheckEqual(C.TargetId, 'wt-1', 'target id');
end;

procedure TestMakeApplyCommand;
var
  C: TWorkspaceCommand;
begin
  C := MakeApplyCommand(amPatch);
  CheckTrue(C.Op = code888.workspace.core.woApply, 'op apply');
  CheckTrue(C.ApplyMode = amPatch, 'apply mode patch');
end;

{ ── Event 构造 ────────────────────────────────────────────────────────── }

procedure TestMakeAttachedEvent;
var
  E: TWorkspaceEvent;
begin
  E := MakeAttachedEvent('/repo');
  CheckTrue(E.Kind = wekAttached, 'kind attached');
  CheckEqual(E.NewRoot, '/repo', 'new root');
end;

procedure TestMakeRootChangedEvent;
var
  E: TWorkspaceEvent;
begin
  E := MakeRootChangedEvent('/old', '/new', rkWorktree);
  CheckTrue(E.Kind = wekRootChanged, 'kind root_changed');
  CheckEqual(E.OldRoot, '/old', 'old root');
  CheckEqual(E.NewRoot, '/new', 'new root');
  CheckTrue(E.RootKind = rkWorktree, 'root kind worktree');
end;

procedure TestMakeWorktreeReadyEvent;
var
  E: TWorkspaceEvent;
begin
  E := MakeWorktreeReadyEvent('wt-1', '/path/wt-1', 'abc123');
  CheckTrue(E.Kind = wekWorktreeReady, 'kind ready');
  CheckEqual(E.WorktreeId, 'wt-1', 'wt id');
  CheckEqual(E.WorktreePath, '/path/wt-1', 'wt path');
  CheckEqual(E.BaseRef, 'abc123', 'base ref');
end;

procedure TestMakeWorktreeOpFailedEvent;
var
  E: TWorkspaceEvent;
begin
  E := MakeWorktreeOpFailedEvent('CreateWorktree', 'disk full', 'free space');
  CheckTrue(E.Kind = wekWorktreeOpFailed, 'kind op_failed');
  CheckEqual(E.OpName, 'CreateWorktree', 'op name');
  CheckEqual(E.Error, 'disk full', 'error');
  CheckEqual(E.Recovery, 'free space', 'recovery');
end;

{ ── TWorkspace: stub 路径（无 lifecycle/attach） ──────────────────────── }

procedure TestWorkspaceInitial;
var
  WS: TWorkspace;
  S: TWorkspaceSnapshot;
begin
  WS := TWorkspace.Create;
  try
    S := WS.Snapshot;
    CheckTrue(S.State = code888.workspace.core.wsDetached, 'initial state detached');
    CheckEqual(S.Root, '', 'initial root empty');
    CheckTrue(S.Trust = tlUntrusted, 'initial trust untrusted');
    CheckEqual(S.ActiveWorktree, '', 'initial active wt empty');
    CheckEqual(WS.EventCount, 0, 'no events');
  finally
    WS.Free;
  end;
end;

procedure TestStubAttachFails;
var
  WS: TWorkspace;
  Ok: Boolean;
  E: TWorkspaceEvent;
begin
  WS := TWorkspace.Create;
  try
    Ok := WS.Dispatch(MakeAttachCommand('/repo'));
    CheckFalse(Ok, 'stub attach fails');
    CheckTrue(WS.State = code888.workspace.core.wsDetached, 'stays detached');
    CheckTrue(WS.EventCount = 1, 'one event');
    WS.PopEvent(E);
    CheckTrue(E.Kind = wekWorktreeOpFailed, 'op failed event');
    CheckTrue(Pos('attach', LowerAscii(E.Error)) > 0, 'error mentions attach');
    CheckTrue(Length(E.Recovery) > 0, 'has recovery hint');
  finally
    WS.Free;
  end;
end;

procedure TestStubCreateWorktreeFails;
var
  WS: TWorkspace;
  Ok: Boolean;
  E: TWorkspaceEvent;
begin
  WS := TWorkspace.Create(nil, @MockAttach);
  try
    GAttachResult := True;
    WS.Dispatch(MakeAttachCommand('/repo'));
    { stub lifecycle -> CreateWorktree fails }
    Ok := WS.Dispatch(MakeCreateWorktreeCommand('feat', 'main', 'linked'));
    CheckFalse(Ok, 'stub create fails');
    CheckTrue(WS.State = code888.workspace.core.wsBoundMain, 'back to bound_main');
    WS.PopEvent(E); { attached event }
    WS.PopEvent(E); { op failed event }
    CheckTrue(E.Kind = wekWorktreeOpFailed, 'op failed');
    CheckTrue(Pos('lifecycle', E.Error) > 0, 'error mentions lifecycle');
  finally
    WS.Free;
  end;
end;

{ ── TWorkspace: mock 路径 ─────────────────────────────────────────────── }

procedure TestAttachSuccess;
var
  WS: TWorkspace;
  Ok: Boolean;
  E: TWorkspaceEvent;
  S: TWorkspaceSnapshot;
begin
  GAttachCallCount := 0;
  GAttachResult := True;
  GAttachError := '';
  WS := TWorkspace.Create(nil, @MockAttach);
  try
    Ok := WS.Dispatch(MakeAttachCommand('/my/repo'));
    CheckTrue(Ok, 'attach ok');
    CheckTrue(GAttachCallCount = 1, 'attach called once');
    CheckTrue(WS.State = code888.workspace.core.wsBoundMain, 'state bound_main');
    CheckEqual(WS.Root, '/my/repo', 'root set');
    S := WS.Snapshot;
    CheckEqual(S.GitRoot, '/my/repo', 'git root set');
    WS.PopEvent(E);
    CheckTrue(E.Kind = wekAttached, 'attached event');
    CheckEqual(E.NewRoot, '/my/repo', 'event root');
  finally
    WS.Free;
  end;
end;

procedure TestAttachFailureStaysDetached;
var
  WS: TWorkspace;
  Ok: Boolean;
begin
  GAttachCallCount := 0;
  GAttachResult := False;
  GAttachError := 'not a repo';
  WS := TWorkspace.Create(nil, @MockAttach);
  try
    Ok := WS.Dispatch(MakeAttachCommand('/bad/path'));
    CheckFalse(Ok, 'attach fails');
    CheckTrue(WS.State = code888.workspace.core.wsDetached, 'stays detached');
    CheckEqual(WS.Root, '', 'root stays empty');
  finally
    WS.Free;
  end;
end;

procedure TestTrustCommand;
var
  WS: TWorkspace;
  Ok: Boolean;
  E: TWorkspaceEvent;
begin
  GAttachResult := True;
  WS := TWorkspace.Create(nil, @MockAttach);
  try
    WS.Dispatch(MakeAttachCommand('/repo'));
    WS.ClearEvents;
    Ok := WS.Dispatch(MakeTrustCommand);
    CheckTrue(Ok, 'trust ok');
    CheckTrue(WS.Trust = tlTrusted, 'trust level set');
    WS.PopEvent(E);
    CheckTrue(E.Kind = wekTrustChanged, 'trust changed event');
    CheckEqual(E.Phase, 'trusted', 'phase trusted');
  finally
    WS.Free;
  end;
end;

procedure TestCreateAndBindWorktree;
var
  WS: TWorkspace;
  LC: TMockLifecycle;
  Ok: Boolean;
  E: TWorkspaceEvent;
begin
  GAttachResult := True;
  LC := TMockLifecycle.Create;
  WS := TWorkspace.Create(LC, @MockAttach);
  try
    WS.Dispatch(MakeAttachCommand('/repo'));
    WS.ClearEvents;

    { Create worktree }
    Ok := WS.Dispatch(MakeCreateWorktreeCommand('feat', 'main', 'linked'));
    CheckTrue(Ok, 'create ok');
    CheckTrue(LC.CreateCallCount = 1, 'lifecycle create called');
    CheckEqual(LC.LastCreateName, 'feat', 'name passed');
    CheckEqual(LC.LastCreateRef, 'main', 'ref passed');
    CheckEqual(LC.LastCreateMat, 'linked', 'materializer passed');
    CheckTrue(WS.State = code888.workspace.core.wsCreatingWT, 'state creating_wt');
    WS.PopEvent(E);
    CheckTrue(E.Kind = wekWorktreeProgress, 'progress start');
    CheckEqual(0, E.Percent, 'start 0');
    WS.PopEvent(E);
    CheckTrue(E.Kind = wekWorktreeProgress, 'progress done');
    CheckEqual(100, E.Percent, 'done 100');
    WS.PopEvent(E);
    CheckTrue(E.Kind = wekWorktreeReady, 'ready event');
    CheckEqual(E.WorktreeId, 'wt-mock-1', 'wt id');

    { Bind worktree }
    Ok := WS.Dispatch(MakeBindWorktreeCommand('wt-mock-1'));
    CheckTrue(Ok, 'bind ok');
    CheckTrue(WS.State = code888.workspace.core.wsBoundWorktree, 'state bound_worktree');
    CheckEqual(WS.ActiveWorktree, 'wt-mock-1', 'active wt set');
    CheckEqual(WS.Root, PathJoinN([GetTempDir, 'code888', 'worktrees', 'wt-mock-1']), 'root = wt path');
    WS.PopEvent(E);
    CheckTrue(E.Kind = wekRootChanged, 'root changed event');
    CheckTrue(E.RootKind = rkWorktree, 'root kind worktree');
  finally
    WS.Free;
  end;
end;

procedure TestUnbindWorktreeBackToMain;
var
  WS: TWorkspace;
  LC: TMockLifecycle;
  Ok: Boolean;
  E: TWorkspaceEvent;
begin
  GAttachResult := True;
  LC := TMockLifecycle.Create;
  WS := TWorkspace.Create(LC, @MockAttach);
  try
    WS.Dispatch(MakeAttachCommand('/repo'));
    WS.Dispatch(MakeCreateWorktreeCommand('feat', 'main', 'linked'));
    WS.Dispatch(MakeBindWorktreeCommand('wt-mock-1'));
    WS.ClearEvents;

    { Unbind -> back to main }
    Ok := WS.Dispatch(MakeBindWorktreeCommand(''));
    CheckTrue(Ok, 'unbind ok');
    CheckTrue(WS.State = code888.workspace.core.wsBoundMain, 'state bound_main');
    CheckEqual(WS.ActiveWorktree, '', 'active wt cleared');
    CheckEqual(WS.Root, '/repo', 'root back to git root');
    WS.PopEvent(E);
    CheckTrue(E.Kind = wekRootChanged, 'root changed event');
    CheckTrue(E.RootKind = rkMain, 'root kind main');
  finally
    WS.Free;
  end;
end;

{ M7×D19 刀 2：woBindWorktree 显式 Path 注入（恢复已有托管树，不经过
  CreateWorktree）。① Path 注入 → 逻辑根=托管树 path；② 无 Path 且无
  pending → 逻辑根保持主仓根（契约退路）；两者均 code888.workspace.core.wsBoundWorktree。 }
procedure TestBindWorktreeRestorePath;
var
  WS: TWorkspace;
  LC: TMockLifecycle;
  C: TWorkspaceCommand;
  Ok: Boolean;
begin
  GAttachResult := True;
  LC := TMockLifecycle.Create;
  WS := TWorkspace.Create(LC, @MockAttach);
  try
    WS.Dispatch(MakeAttachCommand('/repo'));

    { ① 显式 Path 注入：恢复场景不 CreateWorktree，pending 为空，Path 直接落地
      （D2 咽喉：注入路径须落附着根内，托管树即 <root>/.code888/worktrees/<id>） }
    C := Default(TWorkspaceCommand);
    C.Op := code888.workspace.core.woBindWorktree;
    C.TargetId := 'wt-restore';
    C.Path := '/repo/.code888/worktrees/wt-restore';
    Ok := WS.Dispatch(C);
    CheckTrue(Ok, 'restore bind ok');
    CheckTrue(WS.State = code888.workspace.core.wsBoundWorktree, 'state bound_worktree');
    CheckEqual(WS.ActiveWorktree, 'wt-restore', 'active wt set');
    CheckEqual(WS.Root, '/repo/.code888/worktrees/wt-restore', 'root = injected path');

    { ② 无 Path 且无 pending：保持主仓根（绑定信息在，逻辑根仍主仓） }
    Ok := WS.Dispatch(MakeBindWorktreeCommand(''));
    CheckTrue(Ok, 'unbind ok');
    C := Default(TWorkspaceCommand);
    C.Op := code888.workspace.core.woBindWorktree;
    C.TargetId := 'wt-lazy';
    Ok := WS.Dispatch(C);
    CheckTrue(Ok, 'lazy bind ok');
    CheckTrue(WS.State = code888.workspace.core.wsBoundWorktree, 'state bound_worktree 2');
    CheckEqual(WS.Root, '/repo', 'root stays main (no path, no pending)');
  finally
    WS.Free;
  end;
end;

{ D2 咽喉校验：相对路径 / 仓外逃逸 / 点点逃逸一律 fail-closed（返 False，
  状态保持 bound-main，逻辑根不变），合法根内路径放行。 }
procedure TestBindWorktreePathGuard;
var
  WS: TWorkspace;
  LC: TMockLifecycle;
  C: TWorkspaceCommand;
  Ok: Boolean;
begin
  GAttachResult := True;
  LC := TMockLifecycle.Create;
  WS := TWorkspace.Create(LC, @MockAttach);
  try
    WS.Dispatch(MakeAttachCommand('/repo'));
    C := Default(TWorkspaceCommand);
    C.Op := code888.workspace.core.woBindWorktree;
    C.TargetId := 'wt-evil';
    C.Path := 'relative/path';
    Ok := WS.Dispatch(C);
    CheckTrue(not Ok, 'relative bind rejected');
    CheckTrue(WS.State = code888.workspace.core.wsBoundMain, 'state unchanged');
    CheckEqual(WS.Root, '/repo', 'root unchanged');
    C.Path := '/other/wt';
    Ok := WS.Dispatch(C);
    CheckTrue(not Ok, 'outside-root bind rejected');
    CheckTrue(WS.State = code888.workspace.core.wsBoundMain, 'state unchanged 2');
    CheckEqual(WS.Root, '/repo', 'root unchanged 2');
    C.Path := '/repo/../other/wt';
    Ok := WS.Dispatch(C);
    CheckTrue(not Ok, 'dotdot escape rejected');
    CheckTrue(WS.State = code888.workspace.core.wsBoundMain, 'state unchanged 3');
    C.Path := '/repo/.code888/worktrees/ok';
    Ok := WS.Dispatch(C);
    CheckTrue(Ok, 'in-root bind accepted');
    CheckTrue(WS.State = code888.workspace.core.wsBoundWorktree, 'state bound');
    CheckEqual(WS.Root, '/repo/.code888/worktrees/ok', 'root = guarded path');
  finally
    WS.Free;
  end;
end;

procedure TestApplySuccess;
var
  WS: TWorkspace;
  LC: TMockLifecycle;
  Ok: Boolean;
  E: TWorkspaceEvent;
begin
  GAttachResult := True;
  LC := TMockLifecycle.Create;
  LC.ApplyResult := True;
  WS := TWorkspace.Create(LC, @MockAttach);
  try
    WS.Dispatch(MakeAttachCommand('/repo'));
    WS.Dispatch(MakeCreateWorktreeCommand('feat', 'main', 'linked'));
    WS.Dispatch(MakeBindWorktreeCommand('wt-mock-1'));
    WS.ClearEvents;

    Ok := WS.Dispatch(MakeApplyCommand(amCommits));
    CheckTrue(Ok, 'apply ok');
    CheckTrue(LC.ApplyCallCount = 1, 'lifecycle apply called');
    CheckTrue(LC.LastApplyMode = amCommits, 'apply mode passed');
    CheckTrue(WS.State = code888.workspace.core.wsBoundWorktree, 'back to bound_worktree');
    WS.PopEvent(E);
    CheckTrue(E.Kind = wekWorktreeProgress, 'progress start');
    CheckEqual(0, E.Percent, 'start 0');
    WS.PopEvent(E);
    CheckTrue(E.Kind = wekWorktreeProgress, 'progress done');
    CheckEqual(100, E.Percent, 'done 100');
    WS.PopEvent(E);
    CheckTrue(E.Kind = wekApplyCompleted, 'apply completed event');
  finally
    WS.Free;
  end;
end;

procedure TestApplyConflict;
var
  WS: TWorkspace;
  LC: TMockLifecycle;
  Ok: Boolean;
  E: TWorkspaceEvent;
begin
  GAttachResult := True;
  LC := TMockLifecycle.Create;
  LC.ApplyResult := False;
  LC.ApplyError := 'merge conflict in src/main.pas';
  LC.ApplyRecovery := recResolveConflicts;
  WS := TWorkspace.Create(LC, @MockAttach);
  try
    WS.Dispatch(MakeAttachCommand('/repo'));
    WS.Dispatch(MakeCreateWorktreeCommand('feat', 'main', 'linked'));
    WS.Dispatch(MakeBindWorktreeCommand('wt-mock-1'));
    WS.ClearEvents;

    Ok := WS.Dispatch(MakeApplyCommand(amCommits));
    CheckFalse(Ok, 'apply fails');
    CheckTrue(WS.State = code888.workspace.core.wsNeedsResolve, 'state needs_resolve');
    WS.PopEvent(E);
    CheckTrue(E.Kind = wekWorktreeProgress, 'progress start');
    CheckEqual(0, E.Percent, 'start 0');
    WS.PopEvent(E);
    CheckTrue(E.Kind = wekApplyNeedsResolve, 'apply needs resolve event');
  finally
    WS.Free;
  end;
end;

procedure TestApplyError;
var
  WS: TWorkspace;
  LC: TMockLifecycle;
  Ok: Boolean;
  E: TWorkspaceEvent;
begin
  GAttachResult := True;
  LC := TMockLifecycle.Create;
  LC.ApplyResult := False;
  LC.ApplyError := 'disk full';
  WS := TWorkspace.Create(LC, @MockAttach);
  try
    WS.Dispatch(MakeAttachCommand('/repo'));
    WS.Dispatch(MakeCreateWorktreeCommand('feat', 'main', 'linked'));
    WS.Dispatch(MakeBindWorktreeCommand('wt-mock-1'));
    WS.ClearEvents;

    Ok := WS.Dispatch(MakeApplyCommand(amCommits));
    CheckFalse(Ok, 'apply fails');
    CheckTrue(WS.State = code888.workspace.core.wsBoundWorktree, 'back to bound_worktree');
    WS.PopEvent(E);
    CheckTrue(E.Kind = wekWorktreeProgress, 'progress start');
    CheckEqual(0, E.Percent, 'start 0');
    WS.PopEvent(E);
    CheckTrue(E.Kind = wekWorktreeOpFailed, 'op failed event');
    CheckTrue(Pos('disk full', E.Error) > 0, 'error has detail');
  finally
    WS.Free;
  end;
end;

procedure TestRemoveWorktree;
var
  WS: TWorkspace;
  LC: TMockLifecycle;
  Ok: Boolean;
begin
  GAttachResult := True;
  LC := TMockLifecycle.Create;
  WS := TWorkspace.Create(LC, @MockAttach);
  try
    WS.Dispatch(MakeAttachCommand('/repo'));
    WS.Dispatch(MakeCreateWorktreeCommand('feat', 'main', 'linked'));
    WS.Dispatch(MakeBindWorktreeCommand('wt-mock-1'));
    WS.ClearEvents;

    Ok := WS.Dispatch(MakeRemoveWorktreeCommand);
    CheckTrue(Ok, 'remove ok');
    CheckTrue(LC.RemoveCallCount = 1, 'lifecycle remove called');
    CheckEqual(LC.LastRemoveId, 'wt-mock-1', 'removed correct id');
    CheckTrue(WS.State = code888.workspace.core.wsBoundMain, 'back to bound_main');
    CheckEqual(WS.ActiveWorktree, '', 'active wt cleared');
    CheckEqual(WS.Root, '/repo', 'root back to git root');
  finally
    WS.Free;
  end;
end;

{ S31 进度事件：lifecycle 驱动三分支（create/apply/remove）起止发射
  起止相位（0%）与完成相位（100%）；失败走 OpFailed 终结、无 DONE }
procedure TestWorktreeProgressCreate;
var
  WS: TWorkspace;
  LC: TMockLifecycle;
  Ok: Boolean;
  E: TWorkspaceEvent;
begin
  GAttachResult := True;
  LC := TMockLifecycle.Create;
  WS := TWorkspace.Create(LC, @MockAttach);
  try
    WS.Dispatch(MakeAttachCommand('/repo'));
    WS.ClearEvents;
    Ok := WS.Dispatch(MakeCreateWorktreeCommand('feat', 'main', 'linked'));
    CheckTrue(Ok, 'create ok');
    CheckEqual(3, WS.EventCount, 'progress start + done + ready');
    WS.PopEvent(E);
    CheckTrue(E.Kind = wekWorktreeProgress, '1st: progress start');
    CheckEqual('CreateWorktree', E.Phase, 'start phase');
    CheckEqual(0, E.Percent, 'start percent');
    CheckTrue(E.HasPercent, 'start has percent');
    WS.PopEvent(E);
    CheckTrue(E.Kind = wekWorktreeProgress, '2nd: progress done');
    CheckEqual('CreateWorktree', E.Phase, 'done phase');
    CheckEqual(100, E.Percent, 'done percent');
    WS.PopEvent(E);
    CheckTrue(E.Kind = wekWorktreeReady, '3rd: ready');
  finally
    WS.Free;
  end;
end;

procedure TestWorktreeProgressApply;
var
  WS: TWorkspace;
  LC: TMockLifecycle;
  Ok: Boolean;
  E: TWorkspaceEvent;
begin
  GAttachResult := True;
  LC := TMockLifecycle.Create;
  WS := TWorkspace.Create(LC, @MockAttach);
  try
    WS.Dispatch(MakeAttachCommand('/repo'));
    WS.Dispatch(MakeCreateWorktreeCommand('feat', 'main', 'linked'));
    WS.Dispatch(MakeBindWorktreeCommand('wt-mock-1'));
    WS.ClearEvents;
    Ok := WS.Dispatch(MakeApplyCommand(amCommits));
    CheckTrue(Ok, 'apply ok');
    CheckEqual(3, WS.EventCount, 'progress start + done + completed');
    WS.PopEvent(E);
    CheckTrue(E.Kind = wekWorktreeProgress, '1st: progress start');
    CheckEqual('Apply', E.Phase, 'start phase');
    CheckEqual(0, E.Percent, 'start percent');
    WS.PopEvent(E);
    CheckTrue(E.Kind = wekWorktreeProgress, '2nd: progress done');
    CheckEqual(100, E.Percent, 'done percent');
    WS.PopEvent(E);
    CheckTrue(E.Kind = wekApplyCompleted, '3rd: completed');
  finally
    WS.Free;
  end;
end;

procedure TestWorktreeProgressRemove;
var
  WS: TWorkspace;
  LC: TMockLifecycle;
  Ok: Boolean;
  E: TWorkspaceEvent;
begin
  GAttachResult := True;
  LC := TMockLifecycle.Create;
  WS := TWorkspace.Create(LC, @MockAttach);
  try
    WS.Dispatch(MakeAttachCommand('/repo'));
    WS.Dispatch(MakeCreateWorktreeCommand('feat', 'main', 'linked'));
    WS.Dispatch(MakeBindWorktreeCommand('wt-mock-1'));
    WS.ClearEvents;
    Ok := WS.Dispatch(MakeRemoveWorktreeCommand);
    CheckTrue(Ok, 'remove ok');
    CheckEqual(3, WS.EventCount, 'progress start + done + root changed');
    WS.PopEvent(E);
    CheckTrue(E.Kind = wekWorktreeProgress, '1st: progress start');
    CheckEqual('RemoveWorktree', E.Phase, 'start phase');
    CheckEqual(0, E.Percent, 'start percent');
    WS.PopEvent(E);
    CheckTrue(E.Kind = wekWorktreeProgress, '2nd: progress done');
    CheckEqual(100, E.Percent, 'done percent');
    WS.PopEvent(E);
    CheckTrue(E.Kind = wekRootChanged, '3rd: root changed');
  finally
    WS.Free;
  end;
end;

procedure TestWorktreeProgressFailure;
var
  WS: TWorkspace;
  LC: TMockLifecycle;
  Ok: Boolean;
  E: TWorkspaceEvent;
begin
  GAttachResult := True;
  LC := TMockLifecycle.Create;
  LC.CreateResult := False;
  LC.CreateError := 'boom';
  WS := TWorkspace.Create(LC, @MockAttach);
  try
    WS.Dispatch(MakeAttachCommand('/repo'));
    WS.ClearEvents;
    Ok := WS.Dispatch(MakeCreateWorktreeCommand('feat', 'main', 'linked'));
    CheckFalse(Ok, 'create fails');
    CheckEqual(2, WS.EventCount, 'progress start + op failed, no done');
    WS.PopEvent(E);
    CheckTrue(E.Kind = wekWorktreeProgress, '1st: progress start');
    CheckEqual(0, E.Percent, 'start percent');
    WS.PopEvent(E);
    CheckTrue(E.Kind = wekWorktreeOpFailed, '2nd: op failed closes arc');
    CheckTrue(Pos('boom', E.Error) > 0, 'error detail kept');
  finally
    WS.Free;
  end;
end;

procedure TestSyncDirtyDisabled;
var
  WS: TWorkspace;
  LC: TMockLifecycle;
  Ok: Boolean;
  E: TWorkspaceEvent;
begin
  GAttachResult := True;
  LC := TMockLifecycle.Create;
  WS := TWorkspace.Create(LC, @MockAttach);
  try
    WS.Dispatch(MakeAttachCommand('/repo'));
    WS.ClearEvents;

    Ok := WS.Dispatch(MakeCommand(code888.workspace.core.woSyncDirty));
    CheckFalse(Ok, 'syncdirty fails (L3 disabled)');
    WS.PopEvent(E);
    CheckTrue(E.Kind = wekWorktreeOpFailed, 'op failed');
    CheckTrue(Pos('dirty', LowerAscii(E.Error)) > 0, 'error mentions dirty');
    CheckTrue(Length(E.Recovery) > 0, 'has recovery');
  finally
    WS.Free;
  end;
end;

procedure TestRefreshStatus;
var
  WS: TWorkspace;
  Ok: Boolean;
  E: TWorkspaceEvent;
begin
  GAttachResult := True;
  WS := TWorkspace.Create(nil, @MockAttach);
  try
    WS.Dispatch(MakeAttachCommand('/repo'));
    WS.ClearEvents;

    Ok := WS.Dispatch(MakeRefreshStatusCommand);
    CheckTrue(Ok, 'refresh ok');
    WS.PopEvent(E);
    CheckTrue(E.Kind = wekStatusChanged, 'status changed event');
  finally
    WS.Free;
  end;
end;

{ ── CancelOp 语义（D16） ──────────────────────────────────────────────── }

procedure TestCancelOpNoOp;
var
  WS: TWorkspace;
  Ok: Boolean;
begin
  GAttachResult := True;
  WS := TWorkspace.Create(nil, @MockAttach);
  try
    { 无在途 -> 幂等 no-op }
    Ok := WS.Dispatch(MakeCancelOpCommand);
    CheckTrue(Ok, 'cancel no-op ok');
    CheckTrue(WS.State = code888.workspace.core.wsDetached, 'stays detached');

    WS.Dispatch(MakeAttachCommand('/repo'));
    Ok := WS.Dispatch(MakeCancelOpCommand);
    CheckTrue(Ok, 'cancel from bound_main no-op');
    CheckTrue(WS.State = code888.workspace.core.wsBoundMain, 'stays bound_main');
  finally
    WS.Free;
  end;
end;

procedure TestCancelCreatingWT;
var
  WS: TWorkspace;
  LC: TMockLifecycle;
  Ok: Boolean;
begin
  GAttachResult := True;
  LC := TMockLifecycle.Create;
  WS := TWorkspace.Create(LC, @MockAttach);
  try
    WS.Dispatch(MakeAttachCommand('/repo'));
    WS.Dispatch(MakeCreateWorktreeCommand('feat', 'main', 'linked'));
    CheckTrue(WS.State = code888.workspace.core.wsCreatingWT, 'in creating_wt');

    { Cancel -> 中止 + 清理半成品 }
    Ok := WS.Dispatch(MakeCancelOpCommand);
    CheckTrue(Ok, 'cancel ok');
    CheckTrue(WS.State = code888.workspace.core.wsBoundMain, 'back to bound_main');
    CheckTrue(LC.RemoveCallCount >= 1, 'cleanup called on pending wt');
  finally
    WS.Free;
  end;
end;

procedure TestCancelApplying;
var
  WS: TWorkspace;
  LC: TMockLifecycle;
  Ok: Boolean;
begin
  GAttachResult := True;
  LC := TMockLifecycle.Create;
  WS := TWorkspace.Create(LC, @MockAttach);
  try
    WS.Dispatch(MakeAttachCommand('/repo'));
    WS.Dispatch(MakeCreateWorktreeCommand('feat', 'main', 'linked'));
    WS.Dispatch(MakeBindWorktreeCommand('wt-mock-1'));

    { Simulate applying by setting state directly }
    Ok := WS.Dispatch(MakeApplyCommand(amCommits));
    { mock apply succeeds, so we're back to bound_worktree }
    { Cancel from bound_worktree is no-op }
    Ok := WS.Dispatch(MakeCancelOpCommand);
    CheckTrue(Ok, 'cancel ok');
    CheckTrue(WS.State = code888.workspace.core.wsBoundWorktree, 'stays bound_worktree');
  finally
    WS.Free;
  end;
end;

{ ── 非法 op×state -> OpFailed ─────────────────────────────────────────── }

procedure TestIllegalOpInDetached;
var
  WS: TWorkspace;
  Ok: Boolean;
  E: TWorkspaceEvent;
begin
  WS := TWorkspace.Create;
  try
    { Trust from Detached is illegal }
    Ok := WS.Dispatch(MakeTrustCommand);
    CheckFalse(Ok, 'trust from detached fails');
    WS.PopEvent(E);
    CheckTrue(E.Kind = wekWorktreeOpFailed, 'op failed');
    CheckTrue(Pos('illegal', LowerAscii(E.Error)) > 0, 'error mentions illegal');
  finally
    WS.Free;
  end;
end;

procedure TestIllegalCreateFromBoundWorktree;
var
  WS: TWorkspace;
  LC: TMockLifecycle;
  Ok: Boolean;
  E: TWorkspaceEvent;
begin
  GAttachResult := True;
  LC := TMockLifecycle.Create;
  WS := TWorkspace.Create(LC, @MockAttach);
  try
    WS.Dispatch(MakeAttachCommand('/repo'));
    WS.Dispatch(MakeCreateWorktreeCommand('feat', 'main', 'linked'));
    WS.Dispatch(MakeBindWorktreeCommand('wt-mock-1'));
    WS.ClearEvents;

    { CreateWorktree from BoundWorktree is illegal }
    Ok := WS.Dispatch(MakeCreateWorktreeCommand('feat2', 'main', 'linked'));
    CheckFalse(Ok, 'create from bound_wt fails');
    WS.PopEvent(E);
    CheckTrue(E.Kind = wekWorktreeOpFailed, 'op failed');
    CheckTrue(Pos('illegal', LowerAscii(E.Error)) > 0, 'error mentions illegal');
  finally
    WS.Free;
  end;
end;

{ ── 事件队列 FIFO ─────────────────────────────────────────────────────── }

procedure TestEventFIFO;
var
  WS: TWorkspace;
  LC: TMockLifecycle;
  E: TWorkspaceEvent;
begin
  GAttachResult := True;
  LC := TMockLifecycle.Create;
  WS := TWorkspace.Create(LC, @MockAttach);
  try
    WS.Dispatch(MakeAttachCommand('/repo'));
    WS.Dispatch(MakeTrustCommand);
    WS.Dispatch(MakeRefreshStatusCommand);
    CheckTrue(WS.EventCount = 3, '3 events queued');

    { FIFO: attached, trust_changed, status_changed }
    WS.PopEvent(E);
    CheckTrue(E.Kind = wekAttached, '1st: attached');
    WS.PopEvent(E);
    CheckTrue(E.Kind = wekTrustChanged, '2nd: trust_changed');
    WS.PopEvent(E);
    CheckTrue(E.Kind = wekStatusChanged, '3rd: status_changed');
    CheckTrue(WS.EventCount = 0, 'queue empty');
    CheckFalse(WS.PopEvent(E), 'pop from empty -> false');
  finally
    WS.Free;
  end;
end;

procedure TestClearEvents;
var
  WS: TWorkspace;
  E: TWorkspaceEvent;
begin
  GAttachResult := True;
  WS := TWorkspace.Create(nil, @MockAttach);
  try
    WS.Dispatch(MakeAttachCommand('/repo'));
    CheckTrue(WS.EventCount = 1, '1 event');
    WS.ClearEvents;
    CheckTrue(WS.EventCount = 0, 'cleared');
    CheckFalse(WS.PopEvent(E), 'pop after clear -> false');
  finally
    WS.Free;
  end;
end;

{ ── S8 事件流序列化 ───────────────────────────────────────────────────── }

procedure TestEventSerializeDeserialize;
var
  E1, E2: TWorkspaceEvent;
  S: string;
begin
  E1 := Default(TWorkspaceEvent);
  E1.Kind := wekWorktreeReady;
  E1.WorktreeId := 'feat';
  E1.WorktreePath := '/repo/.code888/worktrees/feat';
  E1.BaseRef := 'abc123';
  E1.NewRoot := '/repo/.code888/worktrees/feat';
  E1.RootKind := rkWorktree;

  S := SerializeEvent(E1);
  CheckTrue(Length(S) > 0, 'serialized non-empty');
  CheckTrue(Pos('worktree_ready', S) > 0, 'has kind');

  CheckTrue(DeserializeEvent(S, E2), 'deserialized');
  CheckTrue(E2.Kind = wekWorktreeReady, 'kind roundtrip');
  CheckEqual('feat', E2.WorktreeId, 'wt_id roundtrip');
  CheckEqual('abc123', E2.BaseRef, 'base_ref roundtrip');
  CheckTrue(E2.RootKind = rkWorktree, 'root_kind roundtrip');
end;

procedure TestEventSerializeOpFailed;
var
  E1, E2: TWorkspaceEvent;
  S: string;
begin
  E1 := Default(TWorkspaceEvent);
  E1.Kind := wekWorktreeOpFailed;
  E1.OpName := 'CreateWorktree';
  E1.Error := 'git worktree add failed';
  E1.Recovery := 'retry_with_force';

  S := SerializeEvent(E1);
  CheckTrue(DeserializeEvent(S, E2), 'deserialized');
  CheckTrue(E2.Kind = wekWorktreeOpFailed, 'kind');
  CheckEqual('CreateWorktree', E2.OpName, 'op_name roundtrip');
  CheckEqual('retry_with_force', E2.Recovery, 'recovery roundtrip');
end;

{ ── 完整生命周期 ──────────────────────────────────────────────────────── }

{ M10 S3: WorkspaceEvent 经 Emit 触发 hooks }
procedure TestHooksWorkspaceEvent;
var
  WS: TWorkspace;
  LC: TMockLifecycle;
  H: THookRegistry;
  Ok: Boolean;
  { 长期持有 LC：WS1 生命周期结束即释放其唯一接口引用（refcount 归零销毁），
    后续 WS2 复用同一 LC 会悬垂 → 由 LCRef 持有到测试结束 }
  LCRef: IWorktreeLifecycle;
begin
  WsHookClear;
  LC := TMockLifecycle.Create;
  LCRef := LC;
  WS := TWorkspace.Create(LC, @MockAttach);
  H := THookRegistry.Create;
  try
    WS.SetHookRegistry(H);
    H.RegisterHook(htWorkspaceEvent, @WsHookCb, 'ws');

    GAttachResult := True;
    Ok := WS.Dispatch(MakeAttachCommand('/repo'));
    CheckTrue(Ok, 'attach ok');
    CheckTrue(WsHookHasKind('attached'), 'attached fired');
    CheckTrue(Pos('/repo', GHookPayloads[Length(GHookPayloads) - 1]) > 0,
      'payload has root');

    Ok := WS.Dispatch(MakeTrustCommand);
    CheckTrue(Ok, 'trust ok');
    CheckTrue(WsHookHasKind('trust_changed'), 'trust_changed fired');
    Ok := WS.Dispatch(MakeTrustCommand);
    CheckTrue(Ok, 'trust ok');
    CheckTrue(WsHookHasKind('trust_changed'), 'trust_changed fired');
    WS.Free;

    { 未注入注册表（默认 nil）：不触发 }
    WsHookClear;
    WS := TWorkspace.Create(LC, @MockAttach);
    try
      GAttachResult := True;
      Ok := WS.Dispatch(MakeAttachCommand('/repo2'));
      CheckTrue(Ok, 'attach ok 2');
      CheckEqual(0, Length(GHookKinds), 'no fire without registry');
    finally
      WS.Free;
    end;
    CheckTrue(LCRef <> nil, 'lifecycle held across workspaces');
  finally
    H.Free;
  end;
end;

procedure TestFullLifecycle;
var
  WS: TWorkspace;
  LC: TMockLifecycle;
  Ok: Boolean;
begin
  GAttachResult := True;
  LC := TMockLifecycle.Create;
  WS := TWorkspace.Create(LC, @MockAttach);
  try
    { Attach }
    Ok := WS.Dispatch(MakeAttachCommand('/repo'));
    CheckTrue(Ok, 'attach');
    CheckTrue(WS.State = code888.workspace.core.wsBoundMain, 'bound_main');

    { Create + Bind worktree }
    Ok := WS.Dispatch(MakeCreateWorktreeCommand('feat', 'main', 'linked'));
    CheckTrue(Ok, 'create');
    Ok := WS.Dispatch(MakeBindWorktreeCommand('wt-mock-1'));
    CheckTrue(Ok, 'bind');
    CheckTrue(WS.State = code888.workspace.core.wsBoundWorktree, 'bound_worktree');

    { Apply commits }
    Ok := WS.Dispatch(MakeApplyCommand(amCommits));
    CheckTrue(Ok, 'apply');
    CheckTrue(WS.State = code888.workspace.core.wsBoundWorktree, 'bound_worktree');

    { Remove worktree }
    Ok := WS.Dispatch(MakeRemoveWorktreeCommand);
    CheckTrue(Ok, 'remove');
    CheckTrue(WS.State = code888.workspace.core.wsBoundMain, 'back to bound_main');

    { Unbind is illegal from BoundMain (no active worktree) }
    { Remove is illegal from BoundMain }
    Ok := WS.Dispatch(MakeRemoveWorktreeCommand);
    CheckFalse(Ok, 'remove from bound_main illegal');
  finally
    WS.Free;
  end;
end;

{ S37 Dispatch 状态回滚：lifecycle 抛异常 → 状态回滚到 OldState + Fail }
procedure TestDispatchStateRollback;
var
  LC: TMockLifecycle;
  WS: TWorkspace;
  Ok: Boolean;
  E: TWorkspaceEvent;
begin
  LC := TMockLifecycle.Create;
  LC.CreateRaises := True;
  WS := TWorkspace.Create(LC, @MockAttach);
  try
    GAttachResult := True;
    WS.Dispatch(MakeAttachCommand('/repo'));
    Ok := WS.Dispatch(MakeCreateWorktreeCommand('feat', 'main', 'linked'));
    CheckFalse(Ok, 'create raises->dispatch fails');
    CheckTrue(WS.State = code888.workspace.core.wsBoundMain, 'state rolled back to bound_main');
    CheckEqual(3, WS.EventCount, 'attached + progress start + op failed');
    WS.PopEvent(E);
    CheckTrue(E.Kind = wekAttached, 'attached event');
    WS.PopEvent(E);
    CheckTrue(E.Kind = wekWorktreeProgress, 'progress start before raise');
    CheckEqual(0, E.Percent, 'start 0');
    WS.PopEvent(E);
    CheckTrue(E.Kind = wekWorktreeOpFailed, 'op failed event');
    CheckTrue(Pos('CreateWorktree', E.OpName) > 0,
      'opname mentions op: ' + E.OpName);
    CheckTrue(Pos('mock create error', E.Error) > 0,
      'error mentions exception: ' + E.Error);
    LC.CreateRaises := False;
    Ok := WS.Dispatch(MakeCreateWorktreeCommand('feat2', 'main', 'linked'));
    CheckTrue(Ok, 'create works after rollback');
  finally
    WS.Free;
  end;
end;

{ S38 Snapshot 含 pending 字段：创建后 snapshot 可见 pendingWt，bind 后清空 }
procedure TestSnapshotPendingWt;
var
  WS: TWorkspace;
  LC: TMockLifecycle;
  Ok: Boolean;
  Snap: TWorkspaceSnapshot;
begin
  GAttachResult := True;
  LC := TMockLifecycle.Create;
  WS := TWorkspace.Create(LC, @MockAttach);
  try
    WS.Dispatch(MakeAttachCommand('/repo'));

    { 创建前 snapshot pending 为空 }
    Snap := WS.Snapshot;
    CheckEqual('', Snap.PendingWtId, 'no pending before create');
    CheckEqual('', Snap.PendingWtPath, 'no pending path');
    CheckEqual('', Snap.PendingWtBaseRef, 'no pending base_ref');

    { 创建后 snapshot 含 pending 字段 }
    Ok := WS.Dispatch(MakeCreateWorktreeCommand('feat', 'main', 'linked'));
    CheckTrue(Ok, 'create');
    Snap := WS.Snapshot;
    CheckEqual('wt-mock-1', Snap.PendingWtId, 'pending id after create');
    CheckTrue(Snap.PendingWtPath <> '', 'pending path non-empty');
    CheckTrue(Snap.PendingWtBaseRef <> '', 'pending base_ref non-empty');

    { bind 后 pending 清空 }
    Ok := WS.Dispatch(MakeBindWorktreeCommand('wt-mock-1'));
    CheckTrue(Ok, 'bind');
    Snap := WS.Snapshot;
    CheckEqual('', Snap.PendingWtId, 'pending cleared after bind');
    CheckEqual('', Snap.PendingWtPath, 'pending path cleared');
    CheckEqual('', Snap.PendingWtBaseRef, 'pending base_ref cleared');
  finally
    WS.Free;
  end;
end;

{ ── 主程序 ────────────────────────────────────────────────────────────── }

procedure TestRestoreTextsSingleSource;
begin
  CheckEqual('session has no logical root (old metadata?)', RestoreNoRootText, 'pure single-source');
  CheckEqual('attach failed', RestoreAttachFailedText, 'pure single-source');
  CheckEqual('bind failed for bound worktree wt-1', RestoreBindFailedText('wt-1'), 'pure single-source');
  CheckEqual('empty start path', RestoreEmptyStartText, 'pure single-source');
  CheckEqual('not a git repository: /s', RestoreNotGitText('/s'), 'pure single-source');
end;

procedure TestGhostKindsSingleSource;
begin
  CheckEqual('ok', GhostOkText, 'pure single-source');
  CheckEqual('dir-missing', GhostDirMissingText, 'pure single-source');
  CheckEqual('worktree-mismatch', GhostMismatchText, 'pure single-source');
end;

procedure TestGhostNotesSingleSource;
begin
  CheckEqual('ghost: ', kGhostPrefix, 'prefix single-source');
  CheckEqual('; bound worktree ', kGhostBoundInfix, 'infix single-source');
  CheckEqual('ghost: dir-missing; bound worktree wt-1 unavailable; restored on main root', GhostNoteText('dir-missing', 'wt-1'), 'pure single-source');
  CheckEqual('ghost: not-registered; bound worktree wt-1 no longer registered; restored on main root', GhostNotRegisteredText('wt-1'), 'pure single-source');
end;

procedure TestRestoreValidateNamesSingleSource;
begin
  CheckEqual('.git', kRestoreGitFileName, 'const single-source');
  CheckEqual('HEAD', kRestoreHeadFileName, 'const single-source');
end;

begin
  T := TTestSuite.Create('code888.workspace');
  T.Test('state str roundtrip', @TestWorktreeStateStrRoundTrip);
  T.Test('state unknown str', @TestWorktreeStateUnknownStr);
  T.Test('op str roundtrip', @TestWorkspaceOpStrRoundTrip);
  T.Test('apply mode str roundtrip', @TestApplyModeStrRoundTrip);
  T.Test('trust level str roundtrip', @TestTrustLevelStrRoundTrip);

  T.Test('CanDispatch Attach', @TestCanDispatchAttach);
  T.Test('CanDispatch Trust', @TestCanDispatchTrust);
  T.Test('CanDispatch CreateWorktree', @TestCanDispatchCreateWorktree);
  T.Test('CanDispatch BindWorktree', @TestCanDispatchBindWorktree);
  T.Test('CanDispatch Apply', @TestCanDispatchApply);
  T.Test('CanDispatch SyncDirty', @TestCanDispatchSyncDirty);
  T.Test('CanDispatch RemoveWorktree', @TestCanDispatchRemoveWorktree);
  T.Test('CanDispatch RefreshStatus', @TestCanDispatchRefreshStatus);
  T.Test('CanDispatch CancelOp always', @TestCanDispatchCancelOpAlways);

  T.Test('MakeAttachCommand', @TestMakeAttachCommand);
  T.Test('MakeCreateWorktreeCommand', @TestMakeCreateWorktreeCommand);
  T.Test('default materializer', @TestMakeCreateWorktreeDefaultMat);
  T.Test('MakeBindWorktreeCommand', @TestMakeBindWorktreeCommand);
  T.Test('MakeApplyCommand', @TestMakeApplyCommand);

  T.Test('MakeAttachedEvent', @TestMakeAttachedEvent);
  T.Test('MakeRootChangedEvent', @TestMakeRootChangedEvent);
  T.Test('MakeWorktreeReadyEvent', @TestMakeWorktreeReadyEvent);
  T.Test('MakeWorktreeOpFailedEvent', @TestMakeWorktreeOpFailedEvent);

  T.Test('initial state', @TestWorkspaceInitial);
  T.Test('stub attach fails', @TestStubAttachFails);
  T.Test('stub create fails', @TestStubCreateWorktreeFails);

  T.Test('attach success', @TestAttachSuccess);
  T.Test('attach failure stays detached', @TestAttachFailureStaysDetached);
  T.Test('trust command', @TestTrustCommand);
  T.Test('create + bind worktree', @TestCreateAndBindWorktree);
  T.Test('unbind back to main', @TestUnbindWorktreeBackToMain);
  T.Test('bind restore path injection (M7xD19 knife-2)', @TestBindWorktreeRestorePath);
  T.Test('bind path guard rejects escape (D2)', @TestBindWorktreePathGuard);
  T.Test('apply success', @TestApplySuccess);
  T.Test('apply conflict -> needs_resolve', @TestApplyConflict);
  T.Test('apply error -> op_failed', @TestApplyError);
  T.Test('remove worktree', @TestRemoveWorktree);
  T.Test('progress create start/done (S31)', @TestWorktreeProgressCreate);
  T.Test('progress apply start/done (S31)', @TestWorktreeProgressApply);
  T.Test('progress remove start/done (S31)', @TestWorktreeProgressRemove);
  T.Test('progress failure no done (S31)', @TestWorktreeProgressFailure);
  T.Test('syncdirty disabled (D26)', @TestSyncDirtyDisabled);
  T.Test('refresh status', @TestRefreshStatus);

  T.Test('cancel no-op', @TestCancelOpNoOp);
  T.Test('cancel creating_wt', @TestCancelCreatingWT);
  T.Test('cancel applying/bound', @TestCancelApplying);

  T.Test('illegal op in detached', @TestIllegalOpInDetached);
  T.Test('illegal create from bound_wt', @TestIllegalCreateFromBoundWorktree);

  T.Test('event FIFO', @TestEventFIFO);
  T.Test('clear events', @TestClearEvents);

  T.Test('event serialize/deserialize (S8)', @TestEventSerializeDeserialize);
  T.Test('event serialize op_failed (S8)', @TestEventSerializeOpFailed);

  T.Test('hooks workspace event (M10 S3)', @TestHooksWorkspaceEvent);
  T.Test('full lifecycle', @TestFullLifecycle);

  T.Test('dispatch state rollback on raise (S37)', @TestDispatchStateRollback);

  T.Test('snapshot pending wt (S38)', @TestSnapshotPendingWt);
  T.Test('R751 restore-texts single-source', @TestRestoreTextsSingleSource);
  T.Test('R754 ghost-kinds single-source', @TestGhostKindsSingleSource);
  T.Test('R755 ghost-notes single-source', @TestGhostNotesSingleSource);
  T.Test('R771 restore-validate-names single-source', @TestRestoreValidateNamesSingleSource);

  if not T.Run then
    Halt(1);
end.
