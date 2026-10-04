program test_sched;

{**
 * D37 调度策略门测（runtime 模块）+ E1 有状态门与执行接线。
 * 纯决策：run/queue/reject 三路径 + 通道映射矩阵 + 同路径串行门 +
 * 全局门优先 + 拒绝具名 + 50 agent 排队。
 * 有状态门：TryEnter 占位/峰值 + Enter 排队唤醒 + 队列满拒绝 +
 * 取消/超时 + 50 并发峰值 + 双 runtime 共享门。
 *}

{$I nextpas.core.settings.inc}

uses
  nextpas.core.thread.init,
  nextpas.core.base,
  nextpas.core.test,
  nextpas.core.sync,
  nextpas.core.thread,
  nextpas.core.thread.intf,
  code888.protocol,
  code888.runtime.pool,
  code888.runtime.sched;

var
  T: TTestSuite;

procedure TestDefaults;
var
  L: TSchedLimits;
begin
  L := DefaultSchedLimits;
  CheckEqual(Int64(kSchedGlobalMaxRunning), Int64(L.GlobalMaxRunning), 'global running');
  CheckEqual(Int64(kSchedGlobalMaxQueued), Int64(L.GlobalMaxQueued), 'global queued');
  CheckEqual(Int64(kSchedAgentMaxRunning), Int64(L.AgentCaps.MaxRunning), 'agent running');
  CheckEqual(Int64(kSchedAgentMaxQueued), Int64(L.AgentCaps.MaxQueued), 'agent queued');
  CheckEqual(Int64(kSchedFileMaxRunning), Int64(L.FileCaps.MaxRunning), 'file running');
  CheckEqual(Int64(kSchedExecMaxRunning), Int64(L.ExecCaps.MaxRunning), 'exec running');
  CheckEqual(Int64(kSchedNetMaxRunning), Int64(L.NetCaps.MaxRunning), 'net running');
  CheckEqual(Int64(kSchedMediaMaxRunning), Int64(L.MediaCaps.MaxRunning), 'media running');
  CheckEqual(Int64(kSchedMetaMaxRunning), Int64(L.MetaCaps.MaxRunning), 'meta running');
end;

procedure TestChannelMap;
begin
  CheckEqual(Ord(scAgent), Ord(SchedChannelOf('run_agent', pcRead, seProcess)), 'run_agent agent lane');
  CheckEqual(Ord(scAgent), Ord(SchedChannelOf('RUN_AGENT', pcRead, seProcess)), 'name case insensitive');
  CheckEqual(Ord(scFile), Ord(SchedChannelOf('ReadFile', pcRead, seFilesystem)), 'read file');
  CheckEqual(Ord(scFile), Ord(SchedChannelOf('Grep', pcRead, seFilesystem)), 'grep file');
  CheckEqual(Ord(scFile), Ord(SchedChannelOf('Lsp', pcRead, seFilesystem)), 'lsp file');
  CheckEqual(Ord(scFile), Ord(SchedChannelOf('WriteFile', pcWrite, seFilesystem)), 'write file lane');
  CheckEqual(Ord(scFile), Ord(SchedChannelOf('ApplyPatch', pcWrite, seFilesystem)), 'patch file lane');
  CheckEqual(Ord(scFile), Ord(SchedChannelOf('skill', pcRead, seFilesystem)), 'skill file');
  CheckEqual(Ord(scExec), Ord(SchedChannelOf('Exec', pcExec, seProcess)), 'exec');
  CheckEqual(Ord(scNet), Ord(SchedChannelOf('FetchUrl', pcNet, seNetwork)), 'fetch net');
  CheckEqual(Ord(scMedia), Ord(SchedChannelOf('image_generate', pcNet, seNetwork)), 'media exception');
  CheckEqual(Ord(scMeta), Ord(SchedChannelOf('todo', pcPure, seSessionMeta)), 'todo meta');
  CheckEqual(Ord(scMeta), Ord(SchedChannelOf('Question', pcMeta, seSessionMeta)), 'question meta');
end;

procedure TestAdmitRun;
var
  L: TSchedLimits;
begin
  L := DefaultSchedLimits;
  CheckEqual(Ord(sdRun),
    Ord(SchedDecide(L, scAgent, 0, 0, 0, 0, False)), 'idle agent run');
  CheckEqual(Ord(sdRun),
    Ord(SchedDecide(L, scFile, 0, 0, 0, 0, False)), 'idle run');
  CheckEqual(Ord(sdRun),
    Ord(SchedDecide(L, scExec, 15, 0, 3, 0, False)), 'exec under cap run');
end;

procedure TestAgentLaneQueues;
var
  L: TSchedLimits;
begin
  L := DefaultSchedLimits;
  CheckEqual(Ord(sdQueue),
    Ord(SchedDecide(L, scAgent, 0, 0, 8, 0, False)), 'agent full queues');
  CheckEqual(Ord(sdQueue),
    Ord(SchedDecide(L, scAgent, 0, 0, 8, 47, False)), 'agent queued still queue');
  CheckEqual(Ord(sdReject),
    Ord(SchedDecide(L, scAgent, 0, 0, 8, 48, False)), 'agent queue full reject');
  CheckTrue(Pos('agent', SchedRejectReason(L, scAgent, 0, 0, 8, 48, False)) > 0,
    'reject names channel');
end;

procedure TestChannelFullQueues;
var
  L: TSchedLimits;
begin
  L := DefaultSchedLimits;
  CheckEqual(Ord(sdQueue),
    Ord(SchedDecide(L, scExec, 0, 0, 4, 0, False)), 'exec full queues');
  CheckEqual(Ord(sdQueue),
    Ord(SchedDecide(L, scNet, 0, 0, 4, 15, False)), 'net queued still queue');
end;

procedure TestChannelQueueFullRejects;
var
  L: TSchedLimits;
begin
  L := DefaultSchedLimits;
  CheckEqual(Ord(sdReject),
    Ord(SchedDecide(L, scExec, 0, 0, 4, 16, False)), 'exec queue full reject');
  CheckEqual(Ord(sdReject),
    Ord(SchedDecide(L, scMedia, 0, 0, 2, 8, False)), 'media queue full reject');
  CheckTrue(Pos('media', SchedRejectReason(L, scMedia, 0, 0, 2, 8, False)) > 0,
    'reject names channel');
end;

procedure TestGlobalDominates;
var
  L: TSchedLimits;
begin
  L := DefaultSchedLimits;
  CheckEqual(Ord(sdQueue),
    Ord(SchedDecide(L, scFile, 16, 0, 0, 0, False)), 'global full queues file');
  CheckEqual(Ord(sdReject),
    Ord(SchedDecide(L, scFile, 16, 144, 0, 0, False)), 'global queued full reject');
  CheckTrue(Pos('global', SchedRejectReason(L, scFile, 16, 144, 0, 0, False)) > 0,
    'reject names global');
end;

procedure TestSamePathSerial;
var
  L: TSchedLimits;
begin
  L := DefaultSchedLimits;
  CheckEqual(Ord(sdQueue),
    Ord(SchedDecide(L, scFile, 0, 0, 0, 0, True)), 'same path queues');
  CheckEqual(Ord(sdReject),
    Ord(SchedDecide(L, scFile, 0, 144, 0, 0, True)), 'same path global full reject');
end;

procedure TestFiftyAgentsQueueNotThreads;
var
  L: TSchedLimits;
  I, Running, Queued: Integer;
  D: TSchedDecision;
begin
  L := DefaultSchedLimits;
  Running := 0;
  Queued := 0;
  for I := 1 to 50 do
  begin
    D := SchedDecide(L, scAgent, Running, Queued, Running, Queued, False);
    if D = sdRun then
      Inc(Running)
    else if D = sdQueue then
      Inc(Queued)
    else
      CheckTrue(False, '50 agents must not reject with default caps');
  end;
  CheckEqual(Int64(8), Int64(Running), 'agent running capped');
  CheckEqual(Int64(42), Int64(Queued), 'rest queue, no new threads');
end;

{ ── E4 turn 提交通道（C10：daemon turn 提交准入，D37 同形） ─────────── }

{ L6 codeServer888 §6b：元操作通道与 agent lane 对齐 8/48（C3 瞬时准入防 turn 洪泛误伤）。 }
procedure TestMetaCapsAligned;
var
  L: TSchedLimits;
begin
  L := DefaultSchedLimits;
  CheckEqual(Int64(8), Int64(L.MetaCaps.MaxRunning), 'meta running 8');
  CheckEqual(Int64(48), Int64(L.MetaCaps.MaxQueued), 'meta queued 48');
end;

procedure TestTurnCapsFrozen;
var
  L: TSchedLimits;
begin
  L := DefaultSchedLimits;
  CheckEqual(Int64(kSchedTurnMaxRunning), Int64(L.TurnCaps.MaxRunning), 'turn running');
  CheckEqual(Int64(kSchedTurnMaxQueued), Int64(L.TurnCaps.MaxQueued), 'turn queued');
  CheckEqual('turn', SchedChannelToStr(scTurn), 'turn name');
end;

{ ── L6 T4（M4）：exec 内存乘法准入纯函数 ──
  预算：(running+1)×memMb ≤ ram×60%（除法形，无溢出）。
  小 RAM 8GiB + 512M 帽：3 台在跑时第 4 台 (3+1)×512=2048 > 8G×60%=4915?
  否——取更紧的数：2GiB RAM + 512M 帽 → 预算 1228MB → (0+1)×512≤1228 放行，
  (2+1)×512=1536>1228 排队。未知 RAM(-1)/未配帽(0) → 守旧计数帽。 }
procedure TestExecAdmitMultipliesRam;
var
  Ram2G: Int64;
begin
  Ram2G := Int64(2) * 1024 * 1024 * 1024;
  { 预算内放行（空载 + 512M 帽 + 2G RAM → 512 ≤ 1228）。 }
  CheckEqual(Ord(sdRun),
    Ord(SchedExecAdmit(4, 16, 0, 0, 512, Ram2G)), 'under budget runs');
  { 超预算排队（2 在跑 + 512M 帽 → 1536 > 1228 → queue，队列有位）。 }
  CheckEqual(Ord(sdQueue),
    Ord(SchedExecAdmit(4, 16, 2, 0, 512, Ram2G)), 'over budget queues');
  { 超预算且队列满 → 拒绝（shed）。 }
  CheckEqual(Ord(sdReject),
    Ord(SchedExecAdmit(4, 16, 2, 16, 512, Ram2G)), 'over budget queue full rejects');
  { 拒因具名 shed（含 60% 预算字样，非静默）。 }
  CheckTrue(Pos('shed', SchedExecAdmitReason(4, 16, 2, 0, 512, Ram2G)) > 0,
    'shed reason named');
  { 放行无拒因（空串）。 }
  CheckTrue(SchedExecAdmitReason(4, 16, 0, 0, 512, Ram2G) = '',
    'run has no reason');
end;

procedure TestExecAdmitFallsBackToCountCaps;
begin
  { 未配帽（0）→ 守旧计数帽：3/4 在跑放行，4/4 满排队。 }
  CheckEqual(Ord(sdRun),
    Ord(SchedExecAdmit(4, 16, 3, 0, 0, Int64(8) * 1024 * 1024 * 1024)),
    'uncapped under count runs');
  CheckEqual(Ord(sdQueue),
    Ord(SchedExecAdmit(4, 16, 4, 0, 0, Int64(8) * 1024 * 1024 * 1024)),
    'uncapped full counts queue');
  { 未知 RAM（-1 哨兵）→ 守旧计数帽（D37 4/16 冻结延续）。 }
  CheckEqual(Ord(sdRun),
    Ord(SchedExecAdmit(4, 16, 0, 0, 512, -1)), 'unknown ram runs');
  CheckEqual(Ord(sdQueue),
    Ord(SchedExecAdmit(4, 16, 4, 0, 512, -1)), 'unknown ram full counts queue');
  { 预算宽松（64G RAM）仍守计数硬顶：4/4 在跑 → 排队，不放飞。 }
  CheckEqual(Ord(sdQueue),
    Ord(SchedExecAdmit(4, 16, 4, 0, 512, Int64(64) * 1024 * 1024 * 1024)),
    'wide budget still capped');
end;

procedure TestExecRamBytesLive;
var
  R: Int64;
begin
  { 活读 core os.procinfo 只读查询：Linux 真值（>0 或 max 哨兵 -2 或
    未知 -1），不断言具体数，只钉“调用不抛 + 返回哨兵域内”。 }
  R := SchedExecRamBytes;
  CheckTrue((R > 0) or (R = -1) or (R = -2), 'ram bytes in sentinel domain');
end;

procedure TestTurnLaneQueueReject;
var
  L: TSchedLimits;
  R, Q, I: Integer;
  D: TSchedDecision;
begin
  { 小帽纯决策：2 跑 + 2 排，第 5 个具名拒绝 }
  L := DefaultSchedLimits;
  L.TurnCaps.MaxRunning := 2;
  L.TurnCaps.MaxQueued := 2;
  R := 0;
  Q := 0;
  for I := 1 to 5 do
  begin
    D := SchedDecide(L, scTurn, 0, 0, R, Q, False);
    if D = sdRun then
      Inc(R)
    else if D = sdQueue then
      Inc(Q)
    else
      CheckTrue(I = 5, 'only 5th rejects');
  end;
  CheckEqual(Int64(2), Int64(R), 'turn running capped');
  CheckEqual(Int64(2), Int64(Q), 'turn queued capped');
end;

procedure TestTurnDefaultFitsC9Tiers;
var
  L: TSchedLimits;
  R, Q, I: Integer;
  D: TSchedDecision;
begin
  { 默认帽必须装下 C9 两档：8 跑 + 128 排 = 136 ≥ 128，第 137 个才拒绝。
    否则 daemon 接入门测（64/128 全过）会被门自己卡红。 }
  L := DefaultSchedLimits;
  R := 0;
  Q := 0;
  for I := 1 to 137 do
  begin
    { 全局计数 mirror 通道（C9 现实：只有 turn 在跑，全局=通道）。
      既验通道帽，也验全局帽不先挡 turn（C10 上调 144 的意义）。 }
    D := SchedDecide(L, scTurn, R, Q, R, Q, False);
    if D = sdRun then
      Inc(R)
    else if D = sdQueue then
      Inc(Q)
    else
      CheckTrue(I = 137, 'only 137th rejects');
  end;
  CheckEqual(Int64(8), Int64(R), 'turn running 8');
  CheckEqual(Int64(128), Int64(Q), 'turn queued 128');
end;

procedure TestTurnGateTryEnterLeave;
var
  G: TSchedGate;
  L: TSchedLimits;
  Reason: string;
  R, Q, P: Integer;
begin
  L := DefaultSchedLimits;
  L.TurnCaps.MaxRunning := 2;
  L.TurnCaps.MaxQueued := 0;
  G := TSchedGate.Create(L);
  try
    CheckEqual(Ord(sdRun), Ord(G.TryEnter(scTurn, 1, Reason)), 'run 1');
    CheckEqual(Ord(sdRun), Ord(G.TryEnter(scTurn, 1, Reason)), 'run 2');
    CheckEqual(Ord(sdReject), Ord(G.TryEnter(scTurn, 1, Reason)), '3rd rejects');
    CheckTrue(Pos('turn', Reason) > 0, 'reject names turn lane');
    G.SnapshotChannel(scTurn, R, Q, P);
    CheckEqual(Int64(2), Int64(R), 'running 2');
    G.Leave(scTurn, 2);
    CheckEqual(Ord(sdRun), Ord(G.TryEnter(scTurn, 1, Reason)), 'runs again after leave');
    G.Leave(scTurn, 1);
  finally
    G.Free;
  end;
end;

{ ── T3 池注册表（建池单源 + 快照三指标；只做建池与快照，不做调度决策） ── }

procedure TestPoolRegistrySingleSource;
var
  Reg: TPoolRegistry;
  P1, P2: IThreadPool;
  Snap: TPoolSnap;
begin
  Reg := TPoolRegistry.Create;
  try
    P1 := Reg.RegisterPool('team:default', 8, plcTeam);
    P2 := Reg.RegisterPool('team:default', 8, plcTeam);
    CheckTrue(P1 = P2, 'same name/cap/class reuses pool');
    CheckEqual(Int64(1), Int64(Reg.PoolCount), 'one entry');
    Reg.Snapshot('team:default', Snap);
    CheckTrue(Snap.Name = 'team:default', 'snap name');
    CheckEqual(Int64(8), Int64(Snap.MaxWorkers), 'snap cap');
    CheckEqual(Int64(0), Int64(Snap.DrainLeft), 'drain empty');
    CheckEqual(Int64(1), Int64(Ord(Reg.FindPool('nope') = nil)), 'missing passthrough nil');
  finally
    Reg.Free;
  end;
end;

procedure TestPoolRegistryMismatchRejects;
var
  Reg: TPoolRegistry;
  P1, P2: IThreadPool;
begin
  Reg := TPoolRegistry.Create;
  try
    { 同名异上限 = 按新配重建（daemon 调用期解引：C1 门测逐段注入不同
      上限，复用旧池即上限注入失效而挂死；旧池在飞由 SHUT 编排先排空）。 }
    P1 := Reg.RegisterPool('turn:main', 8, plcTurn);
    P2 := Reg.RegisterPool('turn:main', 4, plcTurn);
    CheckTrue(P1 <> P2, 'cap change rebuilds pool');
    { 长度类不一致仍拒绝（防跨长度混池，C6）。 }
    try
      Reg.RegisterPool('turn:main', 4, plcDispatch);
      CheckTrue(False, 'class mismatch must raise');
    except
      on E: EInvalidArgument do
        CheckTrue(True, 'class mismatch raises');
    end;
  finally
    Reg.Free;
  end;
end;

procedure TestPoolRegistryLengthClassFrozen;
begin
  { 跨长度必分池：枚举值冻结（dispatch/turn/pump/team/aux 五类；改序增类即红）。 }
  CheckEqual('dispatch', PoolLengthClassToStr(plcDispatch), 'dispatch str');
  CheckEqual('turn', PoolLengthClassToStr(plcTurn), 'turn str');
  CheckEqual('pump', PoolLengthClassToStr(plcPump), 'pump str');
  CheckEqual('team', PoolLengthClassToStr(plcTeam), 'team str');
  CheckEqual('aux', PoolLengthClassToStr(plcAux), 'aux str');
end;

procedure PoolSnapNopProc(AData: Pointer);
begin
end;

procedure TestPoolSnapThreeMetrics;
var
  Reg: TPoolRegistry;
  Pool: IThreadPool;
  Snap: TPoolSnap;
begin
  Reg := TPoolRegistry.Create;
  try
    Pool := Reg.RegisterPool('bench:reuse', 2, plcTurn);
    Reg.NoteTask('bench:reuse');
    Reg.NoteTask('bench:reuse');
    Pool.SubmitDirect(nil, @PoolSnapNopProc);
    Pool.WaitAll;
    Reg.Snapshot('bench:reuse', Snap);
    CheckTrue((Snap.Peak >= 1) and (Snap.Peak <= 2), 'peak within cap');
    CheckTrue((Snap.HitRate > 0) and (Snap.HitRate <= 1.0), 'hit rate range');
    CheckEqual(Int64(0), Int64(Snap.DrainLeft), 'drain empty');
  finally
    Reg.Free;
  end;
end;

procedure TestPoolRegistryEdgeGuards;
var
  Reg: TPoolRegistry;
  Pool: IThreadPool;
  Snap: TPoolSnap;
begin
  Reg := TPoolRegistry.Create;
  try
    { 空名抛错 }
    try
      Reg.RegisterPool('', 2, plcAux);
      CheckTrue(False, 'empty name must raise');
    except
      on E: EInvalidArgument do
        CheckTrue(True, 'empty name raises');
    end;
    { 负上限钳零建池不抛 }
    Pool := Reg.RegisterPool('edge:neg', -1, plcAux);
    CheckTrue(Pool <> nil, 'negative clamped pool built');
    CheckTrue(Reg.FindPool('edge:neg') <> nil, 'negative entry found');
    { Missing 读/释/记 no-op，早退默认快照 }
    CheckTrue(Reg.FindPool('edge:missing') = nil, 'missing find nil');
    Reg.ReleasePool('edge:missing');
    CheckEqual(Int64(1), Int64(Reg.PoolCount), 'missing release no-op');
    Reg.NoteTask('edge:missing');
    Reg.Snapshot('edge:missing', Snap);
    CheckEqual(Int64(0), Int64(Snap.DrainLeft), 'missing snap drains zero');
    { 零任务命中率恒 1.0 }
    Reg.Snapshot('edge:neg', Snap);
    CheckTrue(Snap.HitRate = 1.0, 'zero tasks hitrate 1.0');
    Reg.ReleasePool('edge:neg');
    CheckTrue(Reg.FindPool('edge:neg') = nil, 'released gone');
    CheckEqual(Int64(0), Int64(Reg.PoolCount), 'empty again');
  finally
    Reg.Free;
  end;
end;

{ ── E1 有状态门 ─────────────────────────────────────────────────────────── }

procedure TestGateTryEnter;
var
  G: TSchedGate;
  R, Q, P: Integer;
  Reason: string;
begin
  G := TSchedGate.Create(DefaultSchedLimits);
  try
    CheckEqual(Ord(sdRun), Ord(G.TryEnter(scAgent, 1, Reason)), 'first run');
    CheckEqual('', Reason, 'run no reason');
    G.Snapshot(R, Q, P);
    CheckEqual(Int64(1), Int64(R), 'running 1');
    G.SnapshotChannel(scAgent, R, Q, P);
    CheckEqual(Int64(1), Int64(R), 'agent running 1');
    CheckEqual(Int64(1), Int64(P), 'agent peak 1');
    G.Leave(scAgent, 1);
    G.Snapshot(R, Q, P);
    CheckEqual(Int64(0), Int64(R), 'running back 0');
  finally
    G.Free;
  end;
end;

procedure TestGateQueueWakes;
var
  G: TSchedGate;
  Reason: string;
  D: TSchedDecision;
begin
  G := TSchedGate.Create(DefaultSchedLimits);
  try
    { 占满 agent 运行位 }
    CheckEqual(Ord(sdRun), Ord(G.TryEnter(scAgent, 8, Reason)), 'fill 8');
    { 第 9 个非阻塞只能排队 }
    CheckEqual(Ord(sdQueue), Ord(G.TryEnter(scAgent, 1, Reason)), 'ninth queues');
    { 阻塞 Enter 在 Leave 广播后拿到运行位 }
    G.Leave(scAgent, 8);
    D := G.Enter(scAgent, 1, 5000, nil, Reason);
    CheckEqual(Ord(sdRun), Ord(D), 'queued woken to run');
    CheckEqual('', Reason, 'woken no reason');
    G.Leave(scAgent, 1);
  finally
    G.Free;
  end;
end;

procedure TestGateQueueFullRejectsNamed;
var
  G: TSchedGate;
  Reason: string;
  L: TSchedLimits;
begin
  L := DefaultSchedLimits;
  L.AgentCaps.MaxQueued := 0;
  G := TSchedGate.Create(L);
  try
    CheckEqual(Ord(sdRun), Ord(G.TryEnter(scAgent, 8, Reason)), 'fill 8');
    CheckEqual(Ord(sdReject), Ord(G.TryEnter(scAgent, 1, Reason)), 'queue 0 reject');
    CheckTrue(Pos('agent', Reason) > 0, 'reject names agent lane');
  finally
    G.Free;
  end;
end;

procedure TestGateCancelAndTimeout;
var
  G: TSchedGate;
  Reason: string;
  D: TSchedDecision;
  Src: ICancellationSource;
begin
  G := TSchedGate.Create(DefaultSchedLimits);
  try
    CheckEqual(Ord(sdRun), Ord(G.TryEnter(scAgent, 8, Reason)), 'fill 8');
    Src := CancellationSource();
    Src.Cancel;
    D := G.Enter(scAgent, 1, -1, Src.Token, Reason);
    CheckEqual(Ord(sdReject), Ord(D), 'cancelled rejects');
    CheckTrue(Pos('cancelled', Reason) > 0, 'cancel named');
    D := G.Enter(scAgent, 1, 60, nil, Reason);
    CheckEqual(Ord(sdReject), Ord(D), 'timeout rejects');
    CheckTrue(Pos('timeout', Reason) > 0, 'timeout named');
    G.Leave(scAgent, 8);
  finally
    G.Free;
  end;
end;

type
  PGateBurstCtx = ^TGateBurstCtx;
  TGateBurstCtx = record
    Gate: TSchedGate;
    Peak: Integer;
    Mu: INativeMutex;
  end;

procedure GateBurstProc(AData: Pointer);
var
  C: PGateBurstCtx;
  Reason: string;
  R, Q, P: Integer;
begin
  C := PGateBurstCtx(AData);
  if C^.Gate.Enter(scAgent, 1, 30000, nil, Reason) = sdRun then
  begin
    try
      C^.Gate.Snapshot(R, Q, P);
      C^.Mu.Acquire;
      try
        if P > C^.Peak then
          C^.Peak := P;
      finally
        C^.Mu.Release;
      end;
    finally
      C^.Gate.Leave(scAgent, 1);
    end;
  end;
end;

procedure TestGateFiftyConcurrentPeak;
var
  G: TSchedGate;
  Pool: IThreadPool;
  Ctx: TGateBurstCtx;
  I: Integer;
  R, Q, P: Integer;
begin
  { 50 线程抢 agent lane：门把同时运行压到 8，排队者不占执行位。
    线程只是测试驱动，生产侧排队者建池前等待，线程数不随 agent 涨。 }
  G := TSchedGate.Create(DefaultSchedLimits);
  Pool := ThreadPool(50);
  Ctx.Gate := G;
  Ctx.Peak := 0;
  Ctx.Mu := Mutex;
  try
    for I := 1 to 50 do
      Pool.SubmitDirect(@Ctx, @GateBurstProc);
    Pool.WaitAll;
    Pool.Shutdown;
    Pool := nil;
    G.SnapshotChannel(scAgent, R, Q, P);
    CheckEqual(Int64(0), Int64(R), 'drained running');
    CheckEqual(Int64(0), Int64(Q), 'drained queued');
    CheckTrue(P <= 8, 'peak within agent cap');
    CheckTrue(Ctx.Peak <= 8, 'observed peak within cap');
  finally
    Ctx.Mu := nil;
    G.Free;
  end;
end;

procedure TestGateSharedAcrossRuntimes;
var
  G: TSchedGate;
  R, Q, P: Integer;
  Reason: string;
begin
  { 两 runtime 共用一门：前台各占 8 即 agent 通道满（8/8），第 17 个排队。
    全局 16 留给跨通道组合；进程共享默认门拦跨会话并发，
    per-runtime 门拦不住。 }
  G := TSchedGate.Create(DefaultSchedLimits);
  try
    CheckEqual(Ord(sdRun), Ord(G.TryEnter(scAgent, 8, Reason)), 'rt1 eight');
    CheckEqual(Ord(sdQueue), Ord(G.TryEnter(scAgent, 8, Reason)), 'rt2 queues on lane');
    G.Snapshot(R, Q, P);
    CheckEqual(Int64(8), Int64(R), 'global 8 across runtimes');
    G.SnapshotChannel(scAgent, R, Q, P);
    CheckEqual(Int64(8), Int64(R), 'agent lane full');
    CheckEqual(Ord(sdRun), Ord(G.TryEnter(scFile, 1, Reason)), 'file still runs');
    G.Leave(scAgent, 8);
  finally
    G.Free;
  end;
end;

{ K79：跨通道排队不挡运行位（排队深度≠运行占用）。agent 通道排满（第 17 个
  在排队）时 file 通道运行位空闲，新到者直接占运行位，不被 agent 的排队者
  拖成 sdQueue。旧粗 FIFO 条件把跨通道排队计入，新到 file 会被误判排队，
  实测 C9 下 accept 侧 scMeta 被 turn 排队误伤成 shed 风暴。 }
procedure TestQueuedOtherChannelDoesNotBlockRun;
var
  G: TSchedGate;
  Reason: string;
begin
  G := TSchedGate.Create(DefaultSchedLimits);
  try
    CheckEqual(Ord(sdRun), Ord(G.TryEnter(scAgent, 8, Reason)), 'agent full');
    CheckEqual(Ord(sdQueue), Ord(G.TryEnter(scAgent, 1, Reason)), 'agent queues');
    { file 运行位空闲、全局运行 8/16 未满：直接 run，不排队 }
    CheckEqual(Ord(sdRun), Ord(G.TryEnter(scFile, 1, Reason)), 'file runs despite agent queued');
    { Enter 快径同理：运行槽位够即占位，不入队 }
    CheckEqual(Ord(sdRun), Ord(G.Enter(scFile, 1, 0, nil, Reason)), 'enter fast path runs');
    G.Leave(scAgent, 8);
    G.Leave(scFile, 2);
  finally
    G.Free;
  end;
end;

begin
  T := TTestSuite.Create('sched');
  T.Test('defaults frozen', @TestDefaults);
  T.Test('channel map', @TestChannelMap);
  T.Test('admit run', @TestAdmitRun);
  T.Test('agent lane queues', @TestAgentLaneQueues);
  T.Test('channel full queues', @TestChannelFullQueues);
  T.Test('channel queue full rejects', @TestChannelQueueFullRejects);
  T.Test('global dominates', @TestGlobalDominates);
  T.Test('same path serial', @TestSamePathSerial);
  T.Test('fifty agents queue', @TestFiftyAgentsQueueNotThreads);
  T.Test('gate tryenter peak', @TestGateTryEnter);
  T.Test('gate queue wakes', @TestGateQueueWakes);
  T.Test('gate queue full rejects', @TestGateQueueFullRejectsNamed);
  T.Test('queued other channel does not block run (K79)', @TestQueuedOtherChannelDoesNotBlockRun);
  T.Test('gate cancel timeout', @TestGateCancelAndTimeout);
  T.Test('gate fifty peak', @TestGateFiftyConcurrentPeak);
  T.Test('gate shared runtimes', @TestGateSharedAcrossRuntimes);
  T.Test('meta caps aligned 8/48 (L6)', @TestMetaCapsAligned);
  T.Test('turn caps frozen', @TestTurnCapsFrozen);
  T.Test('L6 exec admit multiplies RAM', @TestExecAdmitMultipliesRam);
  T.Test('L6 exec admit falls back to count caps', @TestExecAdmitFallsBackToCountCaps);
  T.Test('L6 exec ram bytes live', @TestExecRamBytesLive);
  T.Test('turn lane queue reject', @TestTurnLaneQueueReject);
  T.Test('turn default fits C9 tiers', @TestTurnDefaultFitsC9Tiers);
  T.Test('turn gate tryenter leave', @TestTurnGateTryEnterLeave);
  T.Test('pool registry single source', @TestPoolRegistrySingleSource);
  T.Test('pool registry same-name recap rebuilds', @TestPoolRegistryMismatchRejects);
  T.Test('pool registry length class frozen', @TestPoolRegistryLengthClassFrozen);
  T.Test('pool snap three metrics', @TestPoolSnapThreeMetrics);
  T.Test('pool registry edge guards', @TestPoolRegistryEdgeGuards);
  if not T.Run then
    Halt(1);
end.
