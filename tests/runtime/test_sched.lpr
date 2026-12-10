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
  nextpas.core.json,
  nextpas.core.json.value,
  nextpas.core.json.builder,
  nextpas.core.text.conv,
  nextpas.core.time,
  code888.hooks,
  code888.protocol,
  code888.protocol.types,
  code888.session,
  code888.version,
  code888.tools,
  code888.tools.registry,
  code888.tools.flock,
  code888.runtime.pool,
  code888.runtime.sched,
  code888.runtime.turn,
  code888.server.diag,
  code888.runtime.turn.filelane;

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

{ ── K补刀：七通道 ToStr 全表 + 未知 fail-closed ──
  现行 7 通道逐字 pin（改名即红）；越界序数（Ord(High)+1，今日无此通道）
  经 else 回 'unknown' 非空串，shed 前缀/载荷可定位不传染空值。 }
procedure TestChannelToStrFrozen;
begin
  CheckEqual('agent', SchedChannelToStr(scAgent), 'agent name');
  CheckEqual('file', SchedChannelToStr(scFile), 'file name');
  CheckEqual('exec', SchedChannelToStr(scExec), 'exec name');
  CheckEqual('net', SchedChannelToStr(scNet), 'net name');
  CheckEqual('media', SchedChannelToStr(scMedia), 'media name');
  CheckEqual('meta', SchedChannelToStr(scMeta), 'meta name');
  CheckEqual('turn', SchedChannelToStr(scTurn), 'turn name dup pin');
  CheckEqual('unknown', SchedChannelToStr(TSchedChannel(Ord(High(TSchedChannel)) + 1)),
    'future channel fail-closed unknown');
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

{ E-series T-E1：有效 MB 单源——0 未配≡512 缺省同判定；
  界外原样透传（由 ToolExec pre-spawn 拒，不在此钳制）；
  拒因携 running/queued/ram/budget 快照且前缀稳定。 }
procedure TestExecEffectiveMb;
var
  Ram2G: Int64;
  R: string;
begin
  Ram2G := Int64(2) * 1024 * 1024 * 1024;
  CheckEqual(Int64(512), SchedExecEffectiveMb(0), 'zero maps to default');
  CheckEqual(Int64(512), SchedExecEffectiveMb(512), 'in-range identity');
  CheckEqual(Int64(1), SchedExecEffectiveMb(1), 'oor passthrough');
  { 调用点语义：原值 0 经有效化后≡512 同判定（纯函数自身 0=不限语义不变，
    等价发生在有效化之后——这正是 T-E1 修复的小 RAM 未配多占）。 }
  CheckEqual(Ord(SchedExecAdmit(4, 16, 0, 0, SchedExecEffectiveMb(0), Ram2G)),
    Ord(SchedExecAdmit(4, 16, 0, 0, 512, Ram2G)), 'effective zero equals 512 admit');
  CheckEqual(Ord(SchedExecAdmit(4, 16, 2, 0, SchedExecEffectiveMb(0), Ram2G)),
    Ord(SchedExecAdmit(4, 16, 2, 0, 512, Ram2G)), 'effective zero equals 512 over budget');
  { 纯函数遗留语义钉死：裸 0 仍走计数帽（调用点永不再传裸 0，见上两行）。 }
  CheckEqual(Ord(sdRun),
    Ord(SchedExecAdmit(4, 16, 2, 0, 0, Ram2G)), 'bare zero keeps count caps');
  R := SchedExecAdmitReason(4, 16, 2, 0, 512, Ram2G);
  { D2-T7：统一前缀在前，旧 `sched exec shed:` 文面保留在后。 }
  CheckTrue(Pos('code=-32002', R) > 0, 'unified code first');
  CheckTrue(Pos('sched exec shed:', R) > 0, 'refusal face kept');
  CheckTrue(Pos('running=2', R) > 0, 'refusal carries running');
  CheckTrue(Pos('queued=0', R) > 0, 'refusal carries queued');
  CheckTrue(Pos('ram=2048MB', R) > 0, 'refusal carries ram');
  CheckTrue(Pos('budget=', R) > 0, 'refusal carries budget');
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

{ ── D 章 T1：全通道接线（exec/net/media 各进各 lane，不再静默旁路） ── }

procedure TestToolTableMapsAllSides;
var
  Specs: TToolSpecArray;
  I: Integer;
  Ch, Want: TSchedChannel;
begin
  { D2-T4b 去循环：期望 Want 来自注册表显式 Lane 字段（人工 truth），
    实际 Ch 来自 SchedChannelOfSpec（显式优先 truth 翻译）。任一工具
    未声明即 tlInherit（断言先钉死全量声明，无声明即红），错标即翻译
    分歧红——启发函数不再参与任何一端。未知工具 fail-closed 另见
    TestUnknownToolFailClosed。 }
  ClearTools;
  try
    CheckTrue(RegisterPhase3Tools, 'phase3 registered');
    Specs := RegistryListSpecs;
    CheckTrue(Length(Specs) > 10, 'table non-trivial');
    for I := 0 to High(Specs) do
    begin
      CheckTrue(Specs[I].Lane <> tlInherit, 'lane declared: ' + Specs[I].Name);
      Want := ToolLaneToChannel(Specs[I].Lane);
      Ch := SchedChannelOfSpec(Specs[I]);
      CheckEqual(Ord(Want), Ord(Ch), 'channel of ' + Specs[I].Name);
      CheckTrue(Ch in [scAgent, scFile, scExec, scNet, scMedia, scMeta],
        'never turn lane for tools: ' + Specs[I].Name);
    end;
  finally
    ClearTools;
  end;
end;

procedure TestFileLaneExecUsesExecLane;
var
  G: TSchedGate;
  L: TSchedLimits;
  Lane: TTurnFileLane;
  Call: TToolCall;
  Spec: TToolSpec;
  Doc: IJsonDocument;
  Part: TPart;
  Ch: TSchedChannel;
  Refusal, Reason: string;
  R, Q, P: Integer;
begin
  ClearTools;
  try
    CheckTrue(RegisterPhase3Tools, 'phase3 registered');
    CheckTrue(RegistryFindSpec('Exec', Spec), 'exec spec resolves');
    L := DefaultSchedLimits;
    L.ExecCaps.MaxRunning := 1;
    L.ExecCaps.MaxQueued := 0;
    G := TSchedGate.Create(L);
    try
      { 占满 exec 运行位：Exec 再进即具名拒绝（T1：不再旁路直跑） }
      CheckEqual(Ord(sdRun), Ord(G.TryEnter(scExec, 1, Reason)), 'seat exec');
      Call := MakeToolCall('c-exec-1', 'Exec', '{}', tsPending);
      CheckTrue(TryJsonParse('{}', Doc) and Assigned(Doc), 'input parses');
      CheckFalse(FileLaneAcquire(Lane, Call, Spec, Doc.Root, G, nil,
        nil, nil, nil, Part, Ch, Refusal), 'exec refused at cap');
      CheckEqual(Ord(scExec), Ord(Ch), 'refusal channel exec');
      CheckTrue(Pos('exec', Refusal) > 0, 'refusal names exec lane');
      CheckFalse(Part.ToolResult.Ok, 'error part');
      CheckTrue(Pos('[Executing]', Part.ToolResult.Error) = 1,
        'stage prefix executing');
      G.Leave(scExec, 1);
      { 空闲即放行，占位通道即 exec，归还后门排空零残留 }
      CheckTrue(FileLaneAcquire(Lane, Call, Spec, Doc.Root, G, nil,
        nil, nil, nil, Part, Ch, Refusal), 'exec admitted idle');
      CheckEqual(Ord(scExec), Ord(Ch), 'admit channel exec');
      CheckEqual('', Refusal, 'no refusal idle');
      FileLaneRelease(Lane, G, nil);
      G.SnapshotChannel(scExec, R, Q, P);
      CheckEqual(Int64(0), Int64(R), 'exec drained');
      CheckEqual(Int64(0), Int64(Q), 'exec queue drained');
    finally
      G.Free;
    end;
  finally
    ClearTools;
  end;
end;

procedure TestFileLaneGateFullRefuses;
var
  G: TSchedGate;
  L: TSchedLimits;
  Tbl: TPathLockTable;
  Lane: TTurnFileLane;
  Call: TToolCall;
  Spec: TToolSpec;
  Doc: IJsonDocument;
  Part: TPart;
  Ch: TSchedChannel;
  Refusal, Reason: string;
  R, Q, P: Integer;
begin
  { file 通道真门满即时拒绝（运行位被占 + 排队帽 0：Enter 走
    SchedDecide 拒绝分支，不进等待、不依赖取消令牌；写锁持有仅为
    上下文，拒绝发生在通道门；拒绝未偷席位，写锁完好）。 }
  ClearTools;
  try
    CheckTrue(RegisterPhase3Tools, 'phase3 registered');
    CheckTrue(RegistryFindSpec('ReadFile', Spec), 'read spec resolves');
    L := DefaultSchedLimits;
    L.FileCaps.MaxRunning := 1;
    L.FileCaps.MaxQueued := 0;
    G := TSchedGate.Create(L);
    Tbl := TPathLockTable.Create;
    try
      CheckTrue(TryJsonParse('{"path":"/tmp/d37-dualgate.txt"}', Doc) and
        Assigned(Doc), 'input parses');
      Call := MakeToolCall('c-read-1', 'ReadFile', '{}', tsPending);
      CheckEqual(Ord(sdRun), Ord(G.TryEnter(scFile, 1, Reason)),
        'seat planted');
      CheckEqual(Ord(pldHold),
        Ord(Tbl.TryAcquire('/tmp/d37-dualgate.txt', plmWrite, Reason)),
        'writer holds path');
      CheckFalse(FileLaneAcquire(Lane, Call, Spec, Doc.Root, G, Tbl,
        nil, nil, nil, Part, Ch, Refusal), 'full file lane refuses');
      CheckEqual(Ord(scFile), Ord(Ch), 'refusal channel file');
      CheckTrue(Pos('file', Refusal) > 0, 'refusal names file lane');
      CheckFalse(Part.ToolResult.Ok, 'error part');
      CheckTrue(Pos('[Executing]', Part.ToolResult.Error) = 1,
        'stage prefix executing');
      G.SnapshotChannel(scFile, R, Q, P);
      CheckEqual(Int64(1), Int64(R), 'only planted seat');
      CheckEqual(Int64(0), Int64(Q), 'no queue residue');
      CheckTrue(Tbl.TryAcquire('/tmp/d37-dualgate.txt', plmRead, Reason) <>
        pldHold, 'writer lock intact');
      { 释放后即放行：双门占齐，归还后零残留 }
      G.Leave(scFile, 1);
      Tbl.Release('/tmp/d37-dualgate.txt', plmWrite);
      CheckTrue(FileLaneAcquire(Lane, Call, Spec, Doc.Root, G, Tbl,
        nil, nil, nil, Part, Ch, Refusal), 'reader admitted after free');
      CheckEqual('/tmp/d37-dualgate.txt', Lane.PathsHeld[0], 'path held');
      FileLaneRelease(Lane, G, Tbl);
      G.SnapshotChannel(scFile, R, Q, P);
      CheckEqual(Int64(0), Int64(R), 'file drained');
      CheckEqual(Int64(0), Int64(Q), 'file queue drained');
    finally
      Tbl.Free;
      G.Free;
    end;
  finally
    ClearTools;
  end;
end;

procedure TestFileLanePathRefusalReturnsSeat;
var
  G: TSchedGate;
  Tbl: TPathLockTable;
  Lane: TTurnFileLane;
  Call: TToolCall;
  Spec: TToolSpec;
  Doc: IJsonDocument;
  Part: TPart;
  Ch: TSchedChannel;
  Refusal, Reason: string;
  R, Q, P: Integer;
  Src: ICancellationSource;
begin
  { 路径拒绝归还已占通道位（门空闲时 Enter 快径先占位——快径不查取消；
    读遇写锁排队，预取消令牌即时打断，走 GateHeld-Leaf 分支归还席位，
    不钉死 worker）。 }
  ClearTools;
  try
    CheckTrue(RegisterPhase3Tools, 'phase3 registered');
    CheckTrue(RegistryFindSpec('ReadFile', Spec), 'read spec resolves');
    G := TSchedGate.Create(DefaultSchedLimits);
    Tbl := TPathLockTable.Create;
    try
      CheckTrue(TryJsonParse('{"path":"/tmp/d37-pathseat.txt"}', Doc) and
        Assigned(Doc), 'input parses');
      Call := MakeToolCall('c-read-2', 'ReadFile', '{}', tsPending);
      CheckEqual(Ord(pldHold),
        Ord(Tbl.TryAcquire('/tmp/d37-pathseat.txt', plmWrite, Reason)),
        'writer holds path');
      Src := CancellationSource();
      Src.Cancel;
      CheckFalse(FileLaneAcquire(Lane, Call, Spec, Doc.Root, G, Tbl,
        Src.Token, nil, nil, Part, Ch, Refusal), 'path-cancelled refused');
      CheckEqual(Ord(scFile), Ord(Ch), 'still file channel');
      CheckTrue(Pos('cancelled', Refusal) > 0, 'cancel named');
      CheckFalse(Part.ToolResult.Ok, 'error part');
      G.SnapshotChannel(scFile, R, Q, P);
      CheckEqual(Int64(0), Int64(R), 'channel seat returned');
      CheckEqual(Int64(0), Int64(Q), 'no queue residue');
      Tbl.Release('/tmp/d37-pathseat.txt', plmWrite);
    finally
      Tbl.Free;
      G.Free;
    end;
  finally
    ClearTools;
  end;
end;

{ ── D 章 T2：池帽单源（version 护栏 = sched TurnCaps = daemon turn 池） ── }

procedure TestTurnPoolCapSingleSource;
var
  L: TSchedLimits;
begin
  CheckEqual(Int64(CODE888_TURN_POOL_CAP), Int64(kSchedTurnMaxRunning),
    'sched turn cap follows version guard');
  CheckEqual(Int64(8), Int64(CODE888_TURN_POOL_CAP), 'guard value 8');
  L := DefaultSchedLimits;
  CheckEqual(Int64(CODE888_TURN_POOL_CAP),
    Int64(L.TurnCaps.MaxRunning), 'default turn cap follows guard');
end;

{ ── D 章 T8：限额钳制 + 计时准入 + 取消 tombstone ── }

procedure TestNormalizeClampsZero;
var
  L: TSchedLimits;
  G: TSchedGate;
begin
  L := DefaultSchedLimits;
  L.GlobalMaxRunning := 0;
  L.AgentCaps.MaxRunning := 0;
  L.AgentCaps.MaxQueued := -5;
  L := NormalizeSchedLimits(L);
  CheckEqual(Int64(1), Int64(L.GlobalMaxRunning), 'global 0 clamps 1');
  CheckEqual(Int64(1), Int64(L.AgentCaps.MaxRunning), 'lane 0 clamps 1');
  CheckEqual(Int64(0), Int64(L.AgentCaps.MaxQueued), 'negative queue clamps 0');
  G := TSchedGate.Create(L);
  try
    CheckEqual(Int64(1), Int64(G.RunningCap(scAgent)), 'gate honors clamp');
  finally
    G.Free;
  end;
end;

procedure TestEnterTimedMeasuresWait;
var
  G: TSchedGate;
  Reason: string;
  D: TSchedDecision;
  WaitMs: Int64;
begin
  G := TSchedGate.Create(DefaultSchedLimits);
  try
    { 免排队快径：等待约 0 }
    D := G.EnterTimed(scAgent, 1, 5000, nil, Reason, WaitMs);
    CheckEqual(Ord(sdRun), Ord(D), 'idle runs');
    CheckTrue(WaitMs < 2000, 'fast path near zero');
    { 占满 16 全局位：排队 200ms 后超时具名拒绝，等待可归因 }
    CheckEqual(Ord(sdRun), Ord(G.TryEnter(scAgent, 7, Reason)), 'fill agent');
    CheckEqual(Ord(sdRun), Ord(G.TryEnter(scFile, 8, Reason)), 'fill global');
    D := G.EnterTimed(scFile, 1, 200, nil, Reason, WaitMs);
    CheckEqual(Ord(sdReject), Ord(D), 'timeout rejects');
    CheckTrue(Pos('timeout', Reason) > 0, 'timeout named');
    CheckTrue(WaitMs >= 100, 'wait measured, not silent');
    G.Leave(scAgent, 8);
    G.Leave(scFile, 8);
  finally
    G.Free;
  end;
end;

procedure TestCancelTombstone;
var
  T: TCancelTombstones;
  I: Integer;
begin
  TombstoneInit(T);
  CheckFalse(TombstoneIsCancelled(T, '3'), 'empty not cancelled');
  CheckFalse(TombstoneIsCancelled(T, ''), 'empty id never cancelled');
  CheckTrue(TombstoneNoteCancel(T, '3'), 'note ok');
  CheckTrue(TombstoneIsCancelled(T, '3'), 'noted is cancelled');
  CheckFalse(TombstoneIsCancelled(T, '4'), 'other not cancelled');
  CheckFalse(TombstoneNoteCancel(T, ''), 'empty note refused');
  TombstoneClose(T);
  CheckTrue(TombstoneIsCancelled(T, '999'), 'closed cancels all future');
  TombstoneInit(T);
  for I := 1 to kSchedCancelTombstoneMax + 10 do
    CheckTrue(TombstoneNoteCancel(T, 'm' + IntToStr(I)), 'bounded note');
  CheckEqual(Int64(kSchedCancelTombstoneMax), Int64(TombstoneCount(T)),
    'never exceeds cap');
  CheckTrue(TombstoneIsCancelled(T, 'm' + IntToStr(kSchedCancelTombstoneMax + 10)),
    'newest kept after eviction');
end;

{ ── Q-series Q-T5：活帽配对读面 + 一屏聚合 + net/media 争用 ── }

procedure TestLiveCapsPair;
var
  L: TSchedLimits;
  G: TSchedGate;
begin
  L := DefaultSchedLimits;
  L.ExecCaps.MaxRunning := 2;
  L.ExecCaps.MaxQueued := 5;
  L := NormalizeSchedLimits(L);
  G := TSchedGate.Create(L);
  try
    CheckEqual(Int64(2), Int64(G.RunningCap(scExec)), 'live running cap');
    CheckEqual(Int64(5), Int64(G.QueuedCap(scExec)), 'live queued cap');
    CheckEqual(Int64(8), Int64(G.RunningCap(scAgent)), 'agent running frozen');
    CheckEqual(Int64(48), Int64(G.QueuedCap(scAgent)), 'agent queued frozen');
    CheckEqual(Int64(2), Int64(G.RunningCap(scMedia)), 'media running frozen');
    CheckEqual(Int64(8), Int64(G.QueuedCap(scMedia)), 'media queued frozen');
  finally
    G.Free;
  end;
end;

procedure TestSchedPoolSnapshotAll;
var
  G: TSchedGate;
  Reg: TPoolRegistry;
  V: TSchedPoolView;
  Reason: string;
begin
  G := TSchedGate.Create(DefaultSchedLimits);
  Reg := TPoolRegistry.Create;
  try
    Reg.RegisterPool('snap:team', 2, plcTeam);
    CheckEqual(Ord(sdRun), Ord(G.TryEnter(scAgent, 3, Reason)), 'seat 3 agent');
    V := SchedPoolSnapshotAll(G, scAgent, Reg, 'snap:team');
    CheckEqual(Int64(3), Int64(V.RunningGlobal), 'global running one screen');
    CheckEqual(Int64(3), Int64(V.RunningChannel), 'channel running one screen');
    CheckTrue(V.PeakGlobal >= 3, 'peak one screen');
    CheckTrue(V.PoolValid, 'pool valid');
    CheckEqual(Int64(2), Int64(V.Pool.MaxWorkers), 'pool cap one screen');
    G.Leave(scAgent, 3);
    Reg.ReleasePool('snap:team');
    { nil 任一即零值 + PoolValid=False，无抛。 }
    V := SchedPoolSnapshotAll(nil, scAgent, Reg, 'snap:team');
    CheckEqual(Int64(0), Int64(V.RunningGlobal), 'nil gate zeroes');
    CheckFalse(V.PoolValid, 'released pool invalid');
    V := SchedPoolSnapshotAll(G, scAgent, nil, '');
    CheckFalse(V.PoolValid, 'nil reg invalid');
  finally
    Reg.Free;
    G.Free;
  end;
end;

{ ── X8-T3 槽模板 + OOM 上报单源直测 ── }

procedure TestX8SlotTemplateNilAndLive;
var
  G: TSchedGate;
  MaxR, MaxQ, R, Q: Integer;
begin
  { nil 门守旧冻结常量 + 零计数（等价旧临时门新建即释读零）。 }
  SchedExecSlotCaps(nil, MaxR, MaxQ);
  CheckEqual(Int64(kSchedExecMaxRunning), Int64(MaxR), 'nil gate running frozen');
  CheckEqual(Int64(kSchedExecMaxQueued), Int64(MaxQ), 'nil gate queued frozen');
  SchedExecSlotCounts(nil, R, Q);
  CheckEqual(Int64(0), Int64(R), 'nil gate running zero');
  CheckEqual(Int64(0), Int64(Q), 'nil gate queued zero');
  { 活门取 live 帽 + 快照计数。 }
  G := TSchedGate.Create(DefaultSchedLimits);
  try
    SchedExecSlotCaps(G, MaxR, MaxQ);
    CheckEqual(Int64(G.RunningCap(scExec)), Int64(MaxR), 'live running cap');
    CheckEqual(Int64(G.QueuedCap(scExec)), Int64(MaxQ), 'live queued cap');
    SchedExecSlotCounts(G, R, Q);
    CheckEqual(Int64(0), Int64(R), 'idle running zero');
    CheckEqual(Int64(0), Int64(Q), 'idle queued zero');
  finally
    G.Free;
  end;
end;

procedure TestX8OomMbAndShouldFire;
var
  Mb: Int64;
begin
  { 窄路取快照有效值；旧槽走缺省有效值。 }
  CheckEqual(Int64(512), SchedOomHookMb(True, 512), 'narrow mb passthrough');
  CheckEqual(SchedExecEffectiveMb(0), SchedOomHookMb(False, 0), 'old slot default mb');
  { 判定：仅 OOM 具名失败才 fire；ok 或普通失败永不 fire。 }
  CheckTrue(SchedOomShouldFire(False, 'out of memory (limit 512MB): x', True, 512, Mb), 'oom fires');
  CheckEqual(Int64(512), Mb, 'oom mb snapshot');
  CheckTrue(SchedOomShouldFire(False, 'out of memory (limit 512MB): x', False, 0, Mb), 'oom fires default mb');
  CheckEqual(SchedExecEffectiveMb(0), Mb, 'oom default mb');
  CheckTrue(not SchedOomShouldFire(True, 'out of memory (limit 512MB): x', True, 512, Mb), 'ok never fires');
  CheckTrue(not SchedOomShouldFire(False, 'exec failed: foreign: boom', True, 512, Mb), 'plain failure never fires');
  CheckTrue(not SchedOomShouldFire(False, '', True, 512, Mb), 'empty never fires');
end;

{ ── X8-T5 policy-only 恒假（无布防宿主 OutOfMemory 永假 → hook 永不 fire） ── }
procedure TestX8PolicyOnlyOomFalse;
var
  Mb: Int64;
begin
  { policy-only 等价形：无 OOM 标记的失败永不 fire（core 侧 FMemoryLimitBytes<=0
    或 spawn UNSUPPORTED 时 Out.OutOfMemory 恒假，IsOomToolError 永假）。 }
  CheckTrue(not SchedOomShouldFire(False, 'exec failed: cancelled', True, 512, Mb), 'policy-only cancelled never fires');
  CheckTrue(not SchedOomShouldFire(False, 'exec failed: timed out', False, 0, Mb), 'policy-only timeout never fires');
  CheckEqual(SchedExecEffectiveMb(0), SchedOomHookMb(False, 0), 'policy-only mb default');
end;

procedure TestNetMediaLaneContention;
var
  L: TSchedLimits;
  G: TSchedGate;
  Reason: string;
begin
  { 争用矩阵经 SchedDecide 纯函数断言（TryEnter 永不占排队位，K79 快径；
    门实例段断言运行位占位 + 具名拒绝文面）。 }
  L := DefaultSchedLimits;
  L.NetCaps.MaxRunning := 1;
  L.NetCaps.MaxQueued := 1;
  L.MediaCaps.MaxRunning := 1;
  L.MediaCaps.MaxQueued := 0;
  L := NormalizeSchedLimits(L);
  CheckEqual(Ord(sdRun), Ord(SchedDecide(L, scNet, 0, 0, 0, 0, False)), 'net idle runs');
  CheckEqual(Ord(sdQueue), Ord(SchedDecide(L, scNet, 0, 0, 1, 0, False)), 'net full queues');
  CheckEqual(Ord(sdReject), Ord(SchedDecide(L, scNet, 0, 0, 1, 1, False)), 'net queue full rejects');
  CheckEqual(Ord(sdQueue), Ord(SchedDecide(L, scNet, 16, 0, 0, 0, False)), 'global full queues net');
  CheckEqual(Ord(sdRun), Ord(SchedDecide(L, scMedia, 0, 0, 0, 0, False)), 'media idle runs');
  CheckEqual(Ord(sdReject), Ord(SchedDecide(L, scMedia, 0, 0, 1, 0, False)), 'media queue 0 strict rejects');
  CheckEqual(Ord(sdReject), Ord(SchedDecide(L, scMedia, 0, 0, 1, 0, False)), 'media queue 0 rejects');
  CheckTrue(Pos('net', SchedRejectReason(L, scNet, 0, 0, 1, 1, False)) > 0, 'net refusal named');
  CheckTrue(Pos('media', SchedRejectReason(L, scMedia, 0, 0, 1, 0, False)) > 0, 'media refusal named');
  { 门实例：运行位占位 + 具名文面（小帽门，零真睡）。 }
  G := TSchedGate.Create(L);
  try
    CheckEqual(Ord(sdRun), Ord(G.TryEnter(scNet, 1, Reason)), 'net gate runs');
    CheckEqual(Ord(sdQueue), Ord(G.TryEnter(scNet, 1, Reason)), 'net gate queues');
    CheckEqual(Ord(sdRun), Ord(G.TryEnter(scMedia, 1, Reason)), 'media gate runs');
    CheckEqual(Ord(sdReject), Ord(G.TryEnter(scMedia, 1, Reason)), 'media gate rejects');
    CheckTrue(Pos('media', Reason) > 0, 'media gate refusal named');
    G.Leave(scNet, 1);
    G.Leave(scMedia, 1);
  finally
    G.Free;
  end;
end;

{ ── D2 残留收口：单占位 + 共享预算 + 归因 + 活帽 + 等待 + 拒因 + 缺口 ── }

procedure TestExecSingleSeat;
var
  G: TSchedGate;
  Lane: TTurnFileLane;
  Call: TToolCall;
  Spec: TToolSpec;
  Doc: IJsonDocument;
  Part: TPart;
  Ch: TSchedChannel;
  Refusal, Reason: string;
  R, Q, P: Integer;
  EmptyLane: TTurnFileLane;
begin
  { 一调用一席位：Exec 经 filelane 占 scExec 后窄槽跳过二次占位。
    判定单源 ExecLaneAlreadyHeld，turn 主路与本门测同调它。 }
  ClearTools;
  try
    CheckTrue(RegisterPhase3Tools, 'phase3 registered');
    CheckTrue(RegistryFindSpec('Exec', Spec), 'exec spec resolves');
    G := TSchedGate.Create(DefaultSchedLimits);
    try
      CheckTrue(TryJsonParse('{}', Doc) and Assigned(Doc), 'input parses');
      Call := MakeToolCall('c-exec-single', 'Exec', '{}', tsPending);
      CheckTrue(FileLaneAcquire(Lane, Call, Spec, Doc.Root, G, nil,
        nil, nil, nil, Part, Ch, Refusal), 'exec admitted idle');
      CheckEqual(Ord(scExec), Ord(Ch), 'exec lane');
      CheckTrue(ExecLaneAlreadyHeld(Lane), 'filelane already holds exec');
      G.SnapshotChannel(scExec, R, Q, P);
      CheckEqual(Int64(1), Int64(R), 'exactly one exec seat, not two');
      CheckEqual(Int64(0), Int64(Q), 'no queue residue');
      FileLaneRelease(Lane, G, nil);
      G.SnapshotChannel(scExec, R, Q, P);
      CheckEqual(Int64(0), Int64(R), 'exec drained');
      CheckEqual(Int64(0), Int64(G.UnbalancedCount), 'no imbalance');
      { 非 exec 通道不触发跳过：ReadFile lane 非 exec。 }
      CheckTrue(RegistryFindSpec('ReadFile', Spec), 'read spec resolves');
      CheckTrue(TryJsonParse('{"path":"/tmp/d2-single-nopath.txt"}', Doc) and
        Assigned(Doc), 'read input parses');
      Call := MakeToolCall('c-read-single', 'ReadFile', '{}', tsPending);
      CheckTrue(FileLaneAcquire(Lane, Call, Spec, Doc.Root, G, nil,
        nil, nil, nil, Part, Ch, Refusal), 'read admitted idle');
      CheckEqual(Ord(scFile), Ord(Ch), 'read lane file');
      CheckFalse(ExecLaneAlreadyHeld(Lane), 'file lane is not exec-held');
      FileLaneRelease(Lane, G, nil);
      { 空 lane 永不触发。 }
      EmptyLane := Default(TTurnFileLane);
      CheckFalse(ExecLaneAlreadyHeld(EmptyLane), 'empty lane not held');
      CheckEqual(Ord(sdRun), Ord(G.TryEnter(scExec, 1, Reason)), 'sanity seat');
      G.Leave(scExec, 1);
    finally
      G.Free;
    end;
  finally
    ClearTools;
  end;
end;

procedure TestNilGatePassthrough;
var
  Lane: TTurnFileLane;
  Call: TToolCall;
  Spec: TToolSpec;
  Doc: IJsonDocument;
  Part: TPart;
  Ch: TSchedChannel;
  Refusal: string;
begin
  { stub 宿主门=nil：纯判定守旧 + 跳过占位，直通成功，不持席位。 }
  ClearTools;
  try
    CheckTrue(RegisterPhase3Tools, 'phase3 registered');
    CheckTrue(RegistryFindSpec('Exec', Spec), 'exec spec resolves');
    CheckTrue(TryJsonParse('{}', Doc) and Assigned(Doc), 'input parses');
    Call := MakeToolCall('c-exec-nil', 'Exec', '{}', tsPending);
    CheckTrue(FileLaneAcquire(Lane, Call, Spec, Doc.Root, nil, nil,
      nil, nil, nil, Part, Ch, Refusal), 'nil gate passes through');
    CheckEqual(Ord(scExec), Ord(Ch), 'channel still resolved');
    CheckEqual('', Refusal, 'no refusal');
    CheckFalse(Lane.GateHeld, 'no seat held without gate');
    CheckFalse(ExecLaneAlreadyHeld(Lane), 'nil lane not exec-held');
  finally
    ClearTools;
  end;
end;

procedure TestFileLaneBudgetLeft;
begin
  { 剩余预算纯函数：总额扣减已耗，负值钳零。 }
  CheckEqual(Int64(5000), FileLaneBudgetLeft(30000, 25000), 'remain subtracts');
  CheckEqual(Int64(0), FileLaneBudgetLeft(30000, 30000), 'exact zero');
  CheckEqual(Int64(0), FileLaneBudgetLeft(30000, 45000), 'overrun clamps zero');
  CheckEqual(Int64(0), FileLaneBudgetLeft(0, 0), 'zero budget zero');
end;

procedure TestFileLaneBudgetExpiry;
var
  G: TSchedGate;
  L: TSchedLimits;
  Lane: TTurnFileLane;
  Call: TToolCall;
  Spec: TToolSpec;
  Doc: IJsonDocument;
  Part: TPart;
  Ch: TSchedChannel;
  Refusal, Reason: string;
begin
  { 小预算可注入口：占满门 + 150ms 预算即超时具名拒绝，总耗时有界，
    等待毫秒回填 lane（供 sched_shed 审计），无 worker 钉死。 }
  ClearTools;
  try
    CheckTrue(RegisterPhase3Tools, 'phase3 registered');
    CheckTrue(RegistryFindSpec('Exec', Spec), 'exec spec resolves');
    L := DefaultSchedLimits;
    G := TSchedGate.Create(L);
    try
      CheckTrue(TryJsonParse('{}', Doc) and Assigned(Doc), 'input parses');
      Call := MakeToolCall('c-exec-budget', 'Exec', '{}', tsPending);
      CheckEqual(Ord(sdRun), Ord(G.TryEnter(scExec, 4, Reason)), 'fill exec');
      CheckFalse(FileLaneAcquireBudget(Lane, Call, Spec, Doc.Root, G, nil,
        nil, nil, nil, 150, Part, Ch, Refusal), 'budget expiry refuses');
      CheckEqual(Ord(scExec), Ord(Ch), 'channel still exec');
      CheckTrue(Pos('timeout', Refusal) > 0, 'timeout named');
      CheckTrue(Lane.GateWaitMs >= 100, 'lane wait measured');
      CheckTrue(Lane.GateWaitMs < 5000, 'lane wait bounded by budget');
      CheckFalse(Part.ToolResult.Ok, 'error part');
      G.Leave(scExec, 4);
      { 空闲 + 零预算即放行（快径不等待）。 }
      CheckTrue(FileLaneAcquireBudget(Lane, Call, Spec, Doc.Root, G, nil,
        nil, nil, nil, 0, Part, Ch, Refusal), 'idle zero budget runs');
      CheckEqual(Int64(0), Lane.GateWaitMs, 'fast path zero wait');
      FileLaneRelease(Lane, G, nil);
    finally
      G.Free;
    end;
  finally
    ClearTools;
  end;
end;

function ShedWaitOf(const ASess: TSession; out AFound: Boolean): Int64;
var
  I: Integer;
  Ev: TEvent;
  P: string;
  J: Int64;
begin
  Result := -1;
  AFound := False;
  for I := 0 to ASess.EventCount - 1 do
  begin
    Ev := ASess.GetEvent(I);
    if Ev.Kind <> EK_SCHED_SHED then
      Continue;
    AFound := True;
    P := string(Ev.Payload);
    J := Pos('"waitMs":', P);
    if J <= 0 then
      Exit(-1);
    Delete(P, 1, J + 8);
    J := 1;
    while (J <= Length(P)) and (P[J] in ['0'..'9']) do
      Inc(J);
    Result := StrToInt64Def(Copy(P, 1, J - 1), -1);
    Exit;
  end;
end;

{ G0-4b：EK_SCHED 载荷 wait 双面（payload 零/正 + diag 零/正）。
  真路径：FileLaneAcquire(Budget) 真拒绝（真门真计时）→ 门真快照 →
  共源 BuildSchedShedPayload（生产 AppendSchedShed 同调）→ 会话真事件 →
  断言 EK_SCHED 载荷 waitMs + diag 同值。平行拷贝已删（EmitSchedShedForTest
  不存在）；快径段 builder 直断 `"waitMs":0`。 }
procedure TestSchedShedWaitFaces;
var
  G: TSchedGate;
  L: TSchedLimits;
  Lane: TTurnFileLane;
  Call: TToolCall;
  Spec: TToolSpec;
  Doc: IJsonDocument;
  Part: TPart;
  Ch: TSchedChannel;
  Refusal, Reason: string;
  Sess: TSession;
  Ev: TEvent;
  Payload: string;
  Found: Boolean;
  R, Q, P: Integer;
  W: Int64;
begin  ClearTools;
  try
    CheckTrue(RegisterPhase3Tools, 'phase3 registered');
    CheckTrue(RegistryFindSpec('Exec', Spec), 'exec spec resolves');
    CheckTrue(TryJsonParse('{}', Doc) and Assigned(Doc), 'input parses');
    Sess := TSession.Create('sched-wait-faces');
    try
      L := DefaultSchedLimits;
      G := TSchedGate.Create(L);
      try
        Call := MakeToolCall('c-wait-zero', 'Exec', '{}', tsPending);
        CheckTrue(FileLaneAcquire(Lane, Call, Spec, Doc.Root, G, nil,
          nil, nil, nil, Part, Ch, Refusal), 'idle runs');
        CheckEqual(Int64(0), Lane.GateWaitMs, 'lane zero fast');
        { 快径：共源 builder 零面 + diag 零面（无 shed 事件可落，快径不审计）。 }
        Payload := BuildSchedShedPayload(Ch, '', 0, 0, 0, Lane.GateWaitMs);
        CheckTrue(Pos('"waitMs":0', Payload) > 0, 'builder zero face');
        CheckFalse(ShedWaitOf(Sess, Found) >= 0, 'no shed on fast path');
        CheckTrue(Pos('wait=0',
          DiagSchedLineWithWait(0, 0, 4, 16, 0, Lane.GateWaitMs)) > 0,
          'diag zero face');
        FileLaneRelease(Lane, G, nil);
        { 排队段：占满 exec 后预算超时真拒绝 → 门真快照 → 共源 builder →
          会话真事件 → 断言 payload waitMs>0 且等于 Lane 实测 + diag 同值。 }
        CheckEqual(Ord(sdRun), Ord(G.TryEnter(scExec, 4, Reason)), 'fill exec');
        Call := MakeToolCall('c-wait-queued', 'Exec', '{}', tsPending);
        CheckFalse(FileLaneAcquireBudget(Lane, Call, Spec, Doc.Root, G,
          nil, nil, nil, nil, 150, Part, Ch, Refusal), 'queued refuses');
        CheckTrue(Lane.GateWaitMs >= 100, 'lane wait positive');
        G.SnapshotChannel(Ch, R, Q, P);
        Payload := BuildSchedShedPayload(Ch, Refusal, R, Q, P, Lane.GateWaitMs);
        Ev := MakeEvent(Sess.NextId('ev'), 't-shed', 'runtime',
          EK_SCHED_SHED, TOwnedJson(Payload));
        Sess.AppendEvent(Ev);
        W := ShedWaitOf(Sess, Found);
        CheckTrue(Found, 'shed audited');
        CheckTrue(W > 0, 'payload wait positive');
        CheckEqual(Lane.GateWaitMs, W, 'payload mirrors lane');
        CheckTrue(Pos('"running":4', Payload) > 0, 'payload carries live snapshot');
        CheckTrue(Pos('wait=' + IntToStr(W),
          DiagSchedLineWithWait(R, Q, 4, 16, 0, Lane.GateWaitMs)) > 0,
          'diag positive face');
        G.Leave(scExec, 4);
      finally
        G.Free;
      end;
    finally
      Sess.Free;
    end;
  finally
    ClearTools;
  end;
end;

procedure TestTurnShedAttributedToGlobal;
var
  L: TSchedLimits;
  R: string;
begin
  { 工具洪泛占满全局时 turn 提交 shed 归因全局而非 turn 通道：
    判定序全局优先，拒因含 global，统一前缀带码。 }
  L := DefaultSchedLimits;
  CheckEqual(Ord(sdQueue),
    Ord(SchedDecide(L, scTurn, 16, 0, 0, 0, False)), 'global full queues turn');
  CheckEqual(Ord(sdReject),
    Ord(SchedDecide(L, scTurn, 16, 144, 0, 0, False)), 'global queued full rejects turn');
  R := SchedRejectReason(L, scTurn, 16, 144, 0, 0, False);
  CheckTrue(Pos('global', R) > 0, 'attributed to global, not turn lane');
  CheckTrue(Pos('code=-32002', R) > 0, 'unified code');
  CheckTrue(Pos('channel=turn', R) > 0, 'channel still turn');
end;

procedure TestUnknownToolFailClosed;
var
  Spec: TToolSpec;
begin
  { 未知工具 fail-closed 落 file 桶，不抛不旁路。真身路径
    SchedChannelOfSpec 同值（tlInherit 回落启发，落 file 不变）。 }
  CheckEqual(Ord(scFile),
    Ord(SchedChannelOf('NoSuchToolXYZ', pcRead, seFilesystem)), 'unknown falls to file');
  CheckEqual(Ord(scFile),
    Ord(SchedChannelOf('', pcRead, seFilesystem)), 'empty falls to file');
  FillChar(Spec, SizeOf(Spec), 0);
  Spec.Name := 'NoSuchToolXYZ';
  Spec.Class_ := pcRead;
  Spec.SideEffect := seFilesystem;
  Spec.Lane := tlInherit;
  CheckEqual(Ord(scFile), Ord(SchedChannelOfSpec(Spec)), 'spec path falls to file');
  CheckEqual(Ord(scFile), Ord(SchedUnknownChannelFallback), 'unknown fallback single source lands file');
end;

procedure TestLiveCapsFollowGate;
var
  L: TSchedLimits;
  G: TSchedGate;
begin
  { 活帽跟随 SetLimits，无需重建门（D2-T6 消费前提）。 }
  L := DefaultSchedLimits;
  G := TSchedGate.Create(L);
  try
    CheckEqual(Int64(4), Int64(G.RunningCap(scExec)), 'exec default 4');
    L.ExecCaps.MaxRunning := 2;
    L.ExecCaps.MaxQueued := 5;
    G.SetLimits(L);
    CheckEqual(Int64(2), Int64(G.RunningCap(scExec)), 'live running follows');
    CheckEqual(Int64(5), Int64(G.QueuedCap(scExec)), 'live queued follows');
  finally
    G.Free;
  end;
end;

procedure TestLastWaitMirrorsEnter;
var
  G: TSchedGate;
  Reason: string;
  D: TSchedDecision;
  WaitMs: Int64;
begin
  { LastWaitMs 与 EnterTimed 实测镜像：快径 0，排队超时正值。 }
  G := TSchedGate.Create(DefaultSchedLimits);
  try
    CheckEqual(Int64(0), G.LastWaitMs, 'initial zero');
    D := G.EnterTimed(scAgent, 1, 5000, nil, Reason, WaitMs);
    CheckEqual(Ord(sdRun), Ord(D), 'idle runs');
    CheckTrue(WaitMs < 2000, 'fast wait near zero');
    CheckEqual(Int64(0), G.LastWaitMs, 'fast last wait zero');
    CheckEqual(Ord(sdRun), Ord(G.TryEnter(scAgent, 7, Reason)), 'fill agent');
    CheckEqual(Ord(sdRun), Ord(G.TryEnter(scFile, 8, Reason)), 'fill global');
    D := G.EnterTimed(scFile, 1, 200, nil, Reason, WaitMs);
    CheckEqual(Ord(sdReject), Ord(D), 'timeout rejects');
    CheckTrue(WaitMs >= 100, 'timed wait positive');
    CheckTrue(G.LastWaitMs >= 100, 'gate last wait positive');
    G.Leave(scAgent, 8);
    G.Leave(scFile, 8);
  finally
    G.Free;
  end;
end;

procedure TestRefusalPrefixStable;
var
  L: TSchedLimits;
  R: string;
begin
  { 统一拒因前缀：四通道 + 全局 + exec 预算超限，全带码与源，旧文面保留。 }
  L := DefaultSchedLimits;
  R := SchedRejectReason(L, scAgent, 0, 0, 8, 48, False);
  CheckTrue(Pos('code=-32002', R) > 0, 'agent code');
  CheckTrue(Pos('retryable=true', R) > 0, 'agent retryable');
  CheckTrue(Pos('source=local-d37', R) > 0, 'agent source');
  CheckTrue(Pos('channel=agent', R) > 0, 'agent channel');
  R := SchedRejectReason(L, scFile, 16, 144, 0, 0, False);
  CheckTrue(Pos('channel=file', R) > 0, 'file channel');
  CheckTrue(Pos('global', R) > 0, 'global reason kept');
  R := SchedRejectReason(L, scMedia, 0, 0, 2, 8, False);
  CheckTrue(Pos('channel=media', R) > 0, 'media channel');
  CheckTrue(Pos('media', R) > 0, 'media named');
  R := SchedExecAdmitReason(4, 16, 3, 0, 512,
    Int64(8192) * 1048576);
  CheckTrue(R = '', 'budget fit no refusal');
  R := SchedExecAdmitReason(4, 16, 64, 0, 512,
    Int64(1024) * 1048576);
  CheckTrue(Pos('code=-32002', R) > 0, 'exec over-budget code');
  CheckTrue(Pos('channel=exec', R) > 0, 'exec channel');
  CheckTrue(Pos('sched exec shed:', R) > 0, 'exec legacy face kept');
end;

procedure TestCapStateExhaustive;
var
  L: TSchedLimits;
  Ram2G: Int64;

  procedure CheckState(AChannel: TSchedChannel;
    ARunningGlobal, AQueuedGlobal, ARunningChannel, AQueuedChannel: Integer;
    ASamePathBusy: Boolean; AWant: TSchedCapState; AWantDecide: TSchedDecision;
    const AName: string);
  var
    St: TSchedCapState;
  begin
    St := SchedCapState(L, AChannel, ARunningGlobal, AQueuedGlobal,
      ARunningChannel, AQueuedChannel, ASamePathBusy);
    CheckEqual(Ord(AWant), Ord(St), AName + ' state');
    CheckEqual(Ord(AWantDecide), Ord(SchedDecide(L, AChannel, ARunningGlobal,
      AQueuedGlobal, ARunningChannel, AQueuedChannel, ASamePathBusy)),
      AName + ' decide');
    { 拒因 = 前缀单源 + 帽态尾（派生接线不断）。 }
    CheckTrue(SchedRejectReason(L, AChannel, ARunningGlobal, AQueuedGlobal,
      ARunningChannel, AQueuedChannel, ASamePathBusy) =
      SchedShedPrefix(AChannel) + ' ' + SchedCapStateTail(St, AChannel),
      AName + ' reason derives');
  end;

  procedure CheckExec(AMaxRunning, AMaxQueued, ARunningExec,
    AQueuedExec: Integer; AMemMb, ARamBytes: Int64;
    AWant: TSchedExecCapState; AWantDecide: TSchedDecision;
    const AName: string);
  var
    St: TSchedExecCapState;
  begin
    St := SchedExecCapState(AMaxRunning, AMaxQueued, ARunningExec,
      AQueuedExec, AMemMb, ARamBytes);
    CheckEqual(Ord(AWant), Ord(St), AName + ' estate');
    CheckEqual(Ord(AWantDecide), Ord(SchedExecAdmit(AMaxRunning, AMaxQueued,
      ARunningExec, AQueuedExec, AMemMb, ARamBytes)), AName + ' admit');
  end;
begin
  { 计数钉死：增态必红（补映射 + 补断言）。 }
  CheckEqual(8, Ord(High(TSchedCapState)) + 1, 'cap states are 8');
  CheckEqual(5, Ord(High(TSchedExecCapState)) + 1, 'exec states are 5');
  { 每态尾逐字（旧文面字节同；通道态带通道名）。 }
  CheckTrue(SchedCapStateTail(scsRun, scFile) = 'sched limit reached', 'run tail');
  CheckTrue(SchedCapStateTail(scsSamePathQueue, scFile) =
    'sched queue full: same-path busy and global queue full', 'samepath queue tail');
  CheckTrue(SchedCapStateTail(scsSamePathFull, scFile) =
    'sched queue full: same-path busy and global queue full', 'samepath full tail');
  CheckTrue(SchedCapStateTail(scsGlobalQueue, scFile) = 'sched limit reached', 'global queue tail');
  CheckTrue(SchedCapStateTail(scsGlobalFull, scFile) =
    'sched queue full: global running and queued at cap', 'global full tail');
  CheckTrue(SchedCapStateTail(scsGlobalQueueChannelFull, scFile) =
    'sched queue full: channel file running and queued at cap', 'corner tail');
  CheckTrue(SchedCapStateTail(scsChannelQueue, scFile) = 'sched limit reached', 'channel queue tail');
  CheckTrue(SchedCapStateTail(scsChannelFull, scFile) =
    'sched queue full: channel file running and queued at cap', 'channel full tail');
  { 八态全覆盖（默认帽：全局 16/144，文件 8/32）+ 裁决 + 派生接线。 }
  L := DefaultSchedLimits;
  CheckState(scFile, 0, 0, 0, 0, False, scsRun, sdRun, 'idle');
  CheckState(scFile, 0, 0, 0, 0, True, scsSamePathQueue, sdQueue, 'samepath');
  CheckState(scFile, 0, 144, 0, 0, True, scsSamePathFull, sdReject, 'samepath full');
  CheckState(scFile, 16, 0, 0, 0, False, scsGlobalQueue, sdQueue, 'global queue');
  CheckState(scFile, 16, 144, 0, 0, False, scsGlobalFull, sdReject, 'global full');
  CheckState(scFile, 16, 0, 8, 32, False, scsGlobalQueueChannelFull, sdQueue, 'corner');
  CheckState(scFile, 0, 0, 8, 0, False, scsChannelQueue, sdQueue, 'channel queue');
  CheckState(scFile, 0, 0, 8, 32, False, scsChannelFull, sdReject, 'channel full');
  { 回落角旧文面字节同（全局排队有位 + 通道双满 → 通道尾，非 limit）。 }
  CheckTrue(Pos('sched queue full: channel file running and queued at cap',
    SchedRejectReason(L, scFile, 16, 0, 8, 32, False)) > 0, 'corner face kept');
  { exec 五态（2G RAM 预算 1228MB，512M 帽：空载放行 / 2 在跑超预算）。 }
  Ram2G := Int64(2) * 1024 * 1024 * 1024;
  CheckExec(4, 16, 0, 0, 512, Ram2G, secsRun, sdRun, 'exec run');
  CheckExec(4, 16, 2, 0, 512, Ram2G, secsOverBudgetQueue, sdQueue, 'exec over queue');
  CheckExec(4, 16, 2, 16, 512, Ram2G, secsOverBudgetReject, sdReject, 'exec over full');
  CheckExec(4, 16, 4, 0, 0, Ram2G, secsCountQueue, sdQueue, 'exec count queue');
  CheckExec(4, 16, 4, 16, 0, Ram2G, secsCountReject, sdReject, 'exec count full');
  { exec 拒因面逐字（放行空串 / 快照面 / 满尾 / 到帽尾）。 }
  CheckTrue(SchedExecAdmitReason(4, 16, 0, 0, 512, Ram2G) = '', 'exec run silent');
  CheckTrue(Pos('sched exec shed:', SchedExecAdmitReason(4, 16, 2, 0, 512, Ram2G)) > 0,
    'exec over face');
  CheckTrue(Pos('sched queue full: channel exec running and queued at cap',
    SchedExecAdmitReason(4, 16, 4, 16, 0, Ram2G)) > 0, 'exec count full face');
  CheckTrue(Pos('sched limit reached: channel exec at cap',
    SchedExecAdmitReason(4, 16, 4, 0, 0, Ram2G)) > 0, 'exec count queue face');
end;

{ R825：sched 尾文面单源（SchedCapStateTail 与 SchedExecAdmitReason 两函数
  共八腿手写：'sched limit reached' 裸二腿 + 前缀形二腿；'sched queue full: '
  前缀四腿；改词须多改；两叶常量唯一文本环，门测同词钉住）。 }
procedure TestSchedTailTextSingleSource;
var
  Ram2G: Int64;
begin
  CheckEqual('sched limit reached', kSchedLimitReachedText, 'limit text pinned');
  CheckEqual('sched queue full: ', kSchedQueueFullPrefix, 'queue prefix pinned');
  { 裸腿真路：SchedCapStateTail 三态逐字（run/global queue/channel queue） }
  CheckEqual(kSchedLimitReachedText, SchedCapStateTail(scsRun, scFile),
    'run tail');
  CheckEqual(kSchedLimitReachedText, SchedCapStateTail(scsGlobalQueue, scFile),
    'global queue tail');
  CheckEqual(kSchedLimitReachedText, SchedCapStateTail(scsChannelQueue, scFile),
    'channel queue tail');
  { 前缀腿真路：三处 queue full 逐字 }
  CheckEqual(kSchedQueueFullPrefix + 'same-path busy and global queue full',
    SchedCapStateTail(scsSamePathQueue, scFile), 'samepath queue tail');
  CheckEqual(kSchedQueueFullPrefix + 'global running and queued at cap',
    SchedCapStateTail(scsGlobalFull, scFile), 'global full tail');
  CheckEqual(kSchedQueueFullPrefix + 'channel file running and queued at cap',
    SchedCapStateTail(scsChannelFull, scFile), 'channel full tail');
  { exec 拒因两腿（前缀形同词；放行空串腿不涉） }
  Ram2G := Int64(2) * 1024 * 1024 * 1024;
  CheckEqual(SchedShedPrefix(scExec) + ' ' + kSchedLimitReachedText +
    ': channel exec at cap',
    SchedExecAdmitReason(4, 16, 4, 0, 0, Ram2G), 'exec count queue face');
  CheckEqual(SchedShedPrefix(scExec) + ' ' + kSchedQueueFullPrefix +
    'channel exec running and queued at cap',
    SchedExecAdmitReason(4, 16, 4, 16, 0, Ram2G), 'exec count full face');
end;

procedure TestGateSwitchIsolation;
var
  G1, G2: TSchedGate;
  Reason: string;
  R1, Q1, P1, R2, Q2, P2: Integer;
begin
  { 换门不串扰：旧门席位仍在旧门，新门零位；归还旧门即空。 }
  G1 := TSchedGate.Create(DefaultSchedLimits);
  G2 := TSchedGate.Create(DefaultSchedLimits);
  try
    CheckEqual(Ord(sdRun), Ord(G1.TryEnter(scAgent, 1, Reason)), 'seat on old gate');
    G1.SnapshotChannel(scAgent, R1, Q1, P1);
    G2.SnapshotChannel(scAgent, R2, Q2, P2);
    CheckEqual(Int64(1), Int64(R1), 'old gate holds');
    CheckEqual(Int64(0), Int64(R2), 'new gate untouched');
    G1.Leave(scAgent, 1);
    G1.SnapshotChannel(scAgent, R1, Q1, P1);
    CheckEqual(Int64(0), Int64(R1), 'old gate drained');
    CheckEqual(Int64(0), Int64(Q1), 'no queue residue');
  finally
    G1.Free;
    G2.Free;
  end;
end;

procedure TestDoubleLeaveCounted;
var
  G: TSchedGate;
  Reason: string;
  R, Q, P: Integer;
begin
  { 双释不抛但计数：生产钳制保持，失衡可见，drain 后旧行为零残留。 }
  G := TSchedGate.Create(DefaultSchedLimits);
  try
    CheckEqual(Int64(0), Int64(G.UnbalancedCount), 'initial balanced');
    G.Leave(scFile, 1);
    CheckEqual(Int64(1), Int64(G.UnbalancedCount), 'idle leave counted');
    G.SnapshotChannel(scFile, R, Q, P);
    CheckEqual(Int64(0), Int64(R), 'still clamped zero');
    CheckEqual(Ord(sdRun), Ord(G.TryEnter(scFile, 1, Reason)), 'seat');
    G.Leave(scFile, 1);
    G.Leave(scFile, 1);
    CheckEqual(Int64(2), Int64(G.UnbalancedCount), 'second double counted');
    G.SnapshotChannel(scFile, R, Q, P);
    CheckEqual(Int64(0), Int64(R), 'drained');
    CheckEqual(Int64(0), Int64(Q), 'no queue');
  finally
    G.Free;
  end;
end;

procedure TestNoPathZeroLock;
var
  G: TSchedGate;
  Tbl: TPathLockTable;
  Lane: TTurnFileLane;
  Call: TToolCall;
  Spec: TToolSpec;
  Doc: IJsonDocument;
  Part: TPart;
  Ch: TSchedChannel;
  Refusal: string;
  E, W: Integer;
begin
  { 無路径工具只走通道位：Exec 无 path 提取，路径表零条目。 }
  ClearTools;
  try
    CheckTrue(RegisterPhase3Tools, 'phase3 registered');
    CheckTrue(RegistryFindSpec('Exec', Spec), 'exec spec resolves');
    G := TSchedGate.Create(DefaultSchedLimits);
    Tbl := TPathLockTable.Create;
    try
      CheckTrue(TryJsonParse('{}', Doc) and Assigned(Doc), 'input parses');
      Call := MakeToolCall('c-exec-nopath', 'Exec', '{}', tsPending);
      CheckTrue(FileLaneAcquire(Lane, Call, Spec, Doc.Root, G, Tbl,
        nil, nil, nil, Part, Ch, Refusal), 'exec admitted');
      CheckEqual(0, Length(Lane.PathsHeld), 'no path held');
      Tbl.Snapshot(E, W);
      CheckEqual(Int64(0), Int64(E), 'zero path entries');
      CheckEqual(Int64(0), Int64(W), 'zero path waiters');
      FileLaneRelease(Lane, G, Tbl);
    finally
      Tbl.Free;
      G.Free;
    end;
  finally
    ClearTools;
  end;
end;

procedure TestBudgetConstantFrozen;
begin
  { 30s 总预算常量钉死：改值即红，filelane/turn/agent 三路同源。 }
  CheckEqual(Int64(30000), Int64(kSchedTurnEnterTimeoutMs), 'shared budget 30s');
end;

{ R-G16: waitMs 钳零单源 (SchedElapsedMs + payload clamp 同语义; fresh 近零,
  未来 tick 回拨钳零, payload 负值钳零; 无 RTL, 纯 core time). }
procedure TestSchedElapsedMsClamp;
var
  T0: QWord;
  E: Int64;
begin
  T0 := GetTickCount64;
  E := SchedElapsedMs(T0);
  CheckTrue((E >= 0) and (E < 2000), 'fresh elapsed near zero');
  E := SchedElapsedMs(T0 + 100000);
  CheckEqual(Int64(0), E, 'future start clamps zero');
  CheckEqual(Int64(0), SchedClampWaitMs(-5), 'negative wait clamps zero');
  CheckEqual(Int64(0), SchedClampWaitMs(0), 'zero stays zero');
  CheckEqual(Int64(7), SchedClampWaitMs(7), 'positive passes through');
  CheckTrue(Pos('"waitMs":0', BuildSchedShedPayload(scAgent, 'x', 0, 0, 0, -5)) > 0,
    'payload negative clamps zero');
end;

{ E-T2: peak 并列单源 (与 shed 同函数族并列, 键仍为 channel/peak/running
  零新增, 不复用 shed 函数; 改词即红; 不断言新键). }
procedure TestSchedPeakSingleSource;
var
  P: string;
begin
  P := BuildSchedPeakPayload(scAgent, 8, 3);
  CheckTrue(P = '{"channel":"agent","peak":8,"running":3}',
    'peak payload bytes single source');
  CheckTrue(Pos('"channel":"agent"', P) > 0, 'peak carries channel');
  CheckTrue(Pos('"peak":8', P) > 0, 'peak carries peak');
  CheckTrue(Pos('"running":3', P) > 0, 'peak carries running');
  CheckTrue(Pos('reason', P) <= 0, 'peak adds no shed reason key');
  CheckTrue(Pos('waitMs', P) <= 0, 'peak adds no shed waitMs key');
  CheckTrue(Pos('queued', P) <= 0, 'peak adds no shed queued key');
end;

procedure TestNilGateBudgetEnforced;
var
  Ram2G: Int64;
begin
  { E-T6 nil 门冻结常量纯检：与 turn 窄槽 nil 分支同参（冻结帽 + 零快照），
    不建临时门；预算内放行无拒因，超预算具名 shed 不直通。 }
  Ram2G := Int64(2) * 1024 * 1024 * 1024;
  CheckEqual(Ord(sdRun),
    Ord(SchedExecAdmit(kSchedExecMaxRunning, kSchedExecMaxQueued, 0, 0, 512, Ram2G)),
    'nil frozen caps under budget runs');
  CheckTrue(SchedExecAdmitReason(kSchedExecMaxRunning, kSchedExecMaxQueued,
    0, 0, 512, Ram2G) = '', 'nil run has no reason');
  CheckEqual(Ord(sdQueue),
    Ord(SchedExecAdmit(kSchedExecMaxRunning, kSchedExecMaxQueued, 0, 0, 4096, Ram2G)),
    'nil frozen caps over budget queues');
  CheckTrue(Pos('shed', SchedExecAdmitReason(kSchedExecMaxRunning,
    kSchedExecMaxQueued, 0, 0, 4096, Ram2G)) > 0, 'nil shed reason named');
end;

function MultiLockPatchInput(const APatch: string): IJsonDocument;
var B: IJsonBuilder;
begin
  B := JsonBuilder;
  B.BeginObject; B.Key('patch'); B.Str(APatch); B.EndObject;
  CheckTrue(TryJsonParse(B.ToString, Result), 'multi-lock input parses');
end;

procedure TestFullLaneIdentity;
var
  Call: TToolCall;
  Spec: TToolSpec;
  Doc: IJsonDocument;
  Paths: TStringArray;
  Err: string;
  Item, Other: TToolWaveItem;
begin
  Call := MakeToolCall('p', 'ApplyPatch', '{}', tsPending);
  Doc := MultiLockPatchInput('--- /dev/null'#10'+++ b/z'#10 +
    '--- /dev/null'#10'+++ b/./a'#10 +
    '--- a/z'#10'+++ /lane/z'#10);
  CheckTrue(FileLanePaths(Call, Doc.Root, '/lane', Paths, Err), 'full identity');
  CheckEqual(2, Length(Paths), 'root/absolute/duplicate unified');
  CheckEqual('/lane/a', Paths[0], 'byte-sorted first key');
  CheckEqual('/lane/z', Paths[1], 'byte-sorted second key');
  Spec := Default(TToolSpec); Spec.Class_ := pcWrite;
  Spec.SideEffect := seFilesystem;
  Spec.Capabilities := DefaultToolCapabilities;
  Spec.Capabilities.Parallel := True;
  Spec.Capabilities.IsReadOnly := True;
  Item := ToolWaveItemOf(Call, Spec, Doc.Root, '/lane');
  CheckEqual(Paths[1], Item.Paths[1], 'planner uses same full identity');
  Item.Exclusive := True;
  Call := MakeToolCall('r', 'ReadFile', '{}', tsPending);
  CheckTrue(TryJsonParse('{"path":"z"}', Doc), 'read input');
  Other := ToolWaveItemOf(Call, Spec, Doc.Root, '/lane');
  CheckTrue(ToolWaveItemsConflict(Item, Other), 'later key conflict seen by planner');
  Other := ToolWaveItemOf(Call, Spec, Doc.Root, '/other');
  CheckFalse(ToolWaveItemsConflict(Item, Other), 'separate roots do not conflict');
  CheckFalse(FileLanePaths(Call, Doc.Root, '', Paths, Err), 'relative key requires actual root');
  CheckEqual(0, Length(Paths), 'no root no keys');
  CheckTrue(TryJsonParse('{"path":" leading.txt"}', Doc), 'space name input');
  CheckTrue(FileLanePaths(Call, Doc.Root, '/lane', Paths, Err), 'real raw path identity');
  CheckEqual('/lane/ leading.txt', Paths[0], 'leading space is part of executed filename');
end;

procedure FullLaneRefusalRaises(AData: Pointer; AType: THookType;
  const AKind, APayload: string);
begin
  raise ECore.Create('refusal hook failure');
end;

procedure RunFullLaneUnwind(ARaisingHook: Boolean);
var
  G: TSchedGate;
  Tbl: TPathLockTable;
  Lane: TTurnFileLane;
  Call: TToolCall;
  Spec: TToolSpec;
  Doc: IJsonDocument;
  Part: TPart;
  Ch: TSchedChannel;
  Reason, Refusal: string;
  ErrRaised: Boolean;
  E, W, R, Q, P: Integer;
begin
  G := TSchedGate.Create(DefaultSchedLimits);
  Tbl := TPathLockTable.Create;
  Lane := Default(TTurnFileLane);
  try
    Spec := Default(TToolSpec);
    Spec.Class_ := pcWrite; Spec.SideEffect := seFilesystem;
    Spec.Capabilities := DefaultToolCapabilities;
    Call := MakeToolCall('p', 'ApplyPatch', '{}', tsPending);
    Doc := MultiLockPatchInput('--- /dev/null'#10'+++ b/a'#10 +
      '--- /dev/null'#10'+++ b/z'#10);
    CheckEqual(Ord(pldHold), Ord(Tbl.TryAcquire('/lane/z', plmWrite, Reason)), 'later lock planted');
    if ARaisingHook then
    begin
      ErrRaised := False;
      try
        FileLaneAcquireBudget(Lane, Call, Spec, Doc.Root, G, Tbl,
          nil, @FullLaneRefusalRaises, nil, 20, Part, Ch, Refusal, '/lane');
      except
        on Ex: ECore do ErrRaised := Pos('refusal hook failure', Ex.Message) > 0;
      end;
      CheckTrue(ErrRaised, 'real refusal hook raised');
    end
    else
    begin
      CheckFalse(FileLaneAcquireBudget(Lane, Call, Spec, Doc.Root, G, Tbl,
        nil, nil, nil, 20, Part, Ch, Refusal, '/lane'), 'last lock times out');
      CheckTrue(Pos('timeout', Refusal) > 0, 'real lock timeout reported');
    end;
    G.SnapshotChannel(scFile, R, Q, P);
    CheckEqual(0, R, 'failure returns channel seat');
    CheckEqual(0, Lane.PathCount, 'no partially held paths');
    CheckEqual(0, Length(Lane.PathsHeld), 'failure clears ownership array');
    CheckEqual(Ord(pldHold), Ord(Tbl.TryAcquire('/lane/a', plmWrite, Reason)), 'earlier lock was released');
    Tbl.Release('/lane/a', plmWrite);
    Tbl.Release('/lane/z', plmWrite);
    CheckTrue(FileLaneAcquireBudget(Lane, Call, Spec, Doc.Root, G, Tbl,
      nil, nil, nil, 20, Part, Ch, Refusal, '/lane'), 'same call can proceed after failure');
    CheckEqual(2, Lane.PathCount, 'both locks held on success');
    FileLaneRelease(Lane, G, Tbl);
    FileLaneRelease(Lane, G, Tbl);
    Tbl.Snapshot(E, W); G.SnapshotChannel(scFile, R, Q, P);
    CheckEqual(0, E, 'all path slots free');
    CheckEqual(0, W, 'all path waiters free');
    CheckEqual(0, R, 'all channel seats free');
    Doc := MultiLockPatchInput('--- a/no-target'#10);
    CheckFalse(FileLaneAcquireBudget(Lane, Call, Spec, Doc.Root, G, Tbl,
      nil, nil, nil, 20, Part, Ch, Refusal, '/lane'), 'bad patch rejected at lane');
    G.SnapshotChannel(scFile, R, Q, P);
    CheckEqual(0, R, 'parse failure returns channel');
  finally
    FileLaneRelease(Lane, G, Tbl);
    Tbl.Free; G.Free;
  end;
end;

procedure TestFullLaneTimeout;
begin RunFullLaneUnwind(False); end;
procedure TestFullLaneHookException;
begin RunFullLaneUnwind(True); end;

begin
  T := TTestSuite.Create('sched');
  T.Test('R23 full lane identity', @TestFullLaneIdentity);
  T.Test('R23 full lane timeout unwind', @TestFullLaneTimeout);
  T.Test('R23 full lane hook exception unwind', @TestFullLaneHookException);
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
  T.Test('channel tostr frozen seven plus unknown (K补刀)', @TestChannelToStrFrozen);
  T.Test('L6 exec admit multiplies RAM', @TestExecAdmitMultipliesRam);
  T.Test('L6 exec admit falls back to count caps', @TestExecAdmitFallsBackToCountCaps);
  T.Test('L6 exec ram bytes live', @TestExecRamBytesLive);
  T.Test('E effective mem admission plus snapshot refusal', @TestExecEffectiveMb);
  T.Test('turn lane queue reject', @TestTurnLaneQueueReject);
  T.Test('turn default fits C9 tiers', @TestTurnDefaultFitsC9Tiers);
  T.Test('turn gate tryenter leave', @TestTurnGateTryEnterLeave);
  T.Test('pool registry single source', @TestPoolRegistrySingleSource);
  T.Test('pool registry same-name recap rebuilds', @TestPoolRegistryMismatchRejects);
  T.Test('pool registry length class frozen', @TestPoolRegistryLengthClassFrozen);
  T.Test('pool snap three metrics', @TestPoolSnapThreeMetrics);
  T.Test('pool registry edge guards', @TestPoolRegistryEdgeGuards);
  T.Test('tool table maps all sides (D-T1/D2-T4b)', @TestToolTableMapsAllSides);
  T.Test('filelane exec uses exec lane (D-T1)', @TestFileLaneExecUsesExecLane);
  T.Test('filelane gate full refuses (D-T1)', @TestFileLaneGateFullRefuses);
  T.Test('filelane path refusal returns seat (D-T1)', @TestFileLanePathRefusalReturnsSeat);
  T.Test('turn pool cap single source (D-T2)', @TestTurnPoolCapSingleSource);
  T.Test('normalize clamps zero (D-T8)', @TestNormalizeClampsZero);
  T.Test('enter timed measures wait (D-T8)', @TestEnterTimedMeasuresWait);
  T.Test('cancel tombstone (D-T8)', @TestCancelTombstone);
  T.Test('live caps pair (Q-T5)', @TestLiveCapsPair);
  T.Test('sched pool snapshot all (Q-T5)', @TestSchedPoolSnapshotAll);
  T.Test('X8 slot template nil and live', @TestX8SlotTemplateNilAndLive);
  T.Test('X8 oom mb and should-fire', @TestX8OomMbAndShouldFire);
  T.Test('X8 policy-only oom false', @TestX8PolicyOnlyOomFalse);
  T.Test('net media lane contention (Q-T5)', @TestNetMediaLaneContention);
  T.Test('exec single seat (D2-T1)', @TestExecSingleSeat);
  T.Test('nil gate passthrough (D2-T1)', @TestNilGatePassthrough);
  T.Test('filelane budget left pure (D2-T2)', @TestFileLaneBudgetLeft);
  T.Test('filelane budget expiry bounded (D2-T2)', @TestFileLaneBudgetExpiry);
  T.Test('sched shed wait faces (G0-4)', @TestSchedShedWaitFaces);
  T.Test('turn shed attributed to global (D2-T3)', @TestTurnShedAttributedToGlobal);
  T.Test('unknown tool fail-closed (D2-T4)', @TestUnknownToolFailClosed);
  T.Test('live caps follow gate (D2-T6)', @TestLiveCapsFollowGate);
  T.Test('last wait mirrors enter (D2-T6)', @TestLastWaitMirrorsEnter);
  T.Test('refusal prefix stable (D2-T7)', @TestRefusalPrefixStable);
  T.Test('cap state exhaustive (R-G19/R-G20)', @TestCapStateExhaustive);
  T.Test('R825 sched tail text single-source', @TestSchedTailTextSingleSource);
  T.Test('gate switch isolation (D2-T8)', @TestGateSwitchIsolation);
  T.Test('double leave counted (D2-T8)', @TestDoubleLeaveCounted);
  T.Test('no path zero lock (D2-T8)', @TestNoPathZeroLock);
  T.Test('budget constant frozen (D2-T8)', @TestBudgetConstantFrozen);
  T.Test('sched elapsed clamp (R-G16)', @TestSchedElapsedMsClamp);
  T.Test('sched peak single source (E-T2)', @TestSchedPeakSingleSource);
  T.Test('nil gate budget enforced (E-T6)', @TestNilGateBudgetEnforced);
  if not T.Run then
    Halt(1);
end.
