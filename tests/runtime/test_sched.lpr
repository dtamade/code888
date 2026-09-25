program test_sched;

{**
 * D37 调度策略门测（runtime 模块，纯函数零线程）。
 * 全局准入 + 分资源通道：run/queue/reject 三路径 + 通道映射矩阵 +
 * 同路径串行门 + 全局门优先 + 拒绝具名 + 50 agent 排队。
 *}

{$I nextpas.core.settings.inc}

uses
  nextpas.core.base,
  nextpas.core.test,
  code888.protocol,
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
    Ord(SchedDecide(L, scFile, 16, 64, 0, 0, False)), 'global queued full reject');
  CheckTrue(Pos('global', SchedRejectReason(L, scFile, 16, 64, 0, 0, False)) > 0,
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
    Ord(SchedDecide(L, scFile, 0, 64, 0, 0, True)), 'same path global full reject');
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
  if not T.Run then
    Halt(1);
end.
