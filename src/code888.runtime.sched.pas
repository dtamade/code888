unit code888.runtime.sched;

{**
 * runtime 调度策略簇（D37 冻结，纯函数零 IO 零线程）。
 * 全局准入 + 分资源通道：agent 数量只决定队列深度，不决定线程数。
 * 拒绝模型是每个 agent 配一个 OS 线程（50 agent 即 50 线程起步，
 * 栈内存/上下文切换/调度竞争随并发线性增长）。
 * 本单元只做决策（run/queue/reject），不持有线程池，不做 IO；
 * 执行接线（共享池、team/jobs 迁移）为后继刀，另行修订。
 * 对照 grok-build admission（借排队/拒绝双模，拒无界队列）
 * + opencode 调用点配额（借分通道上限）+ codex 阻塞池隔离思想。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  code888.protocol;

type
  { 资源通道：agent 旗舰 lane 在首位；文件读/写互斥面、进程执行、
    网络、媒体生成、会话元操作随后 }
  TSchedChannel = (scAgent, scFile, scExec, scNet, scMedia, scMeta);

  { 准入裁决：运行 / 排队 / 拒绝（fail-closed 具名错误，无静默丢弃） }
  TSchedDecision = (sdRun, sdQueue, sdReject);

  { 单通道上限：运行中帽 + 排队帽 }
  TSchedChannelCaps = record
    MaxRunning: Integer;
    MaxQueued: Integer;
  end;

  { 全局 + 六通道上限（值语义；DefaultSchedLimits 为冻结默认） }
  TSchedLimits = record
    GlobalMaxRunning: Integer;
    GlobalMaxQueued: Integer;
    AgentCaps: TSchedChannelCaps;
    FileCaps: TSchedChannelCaps;
    ExecCaps: TSchedChannelCaps;
    NetCaps: TSchedChannelCaps;
    MediaCaps: TSchedChannelCaps;
    MetaCaps: TSchedChannelCaps;
  end;

const
  { D37 冻结默认：全局 16 运行 / 64 排队（2x 典型 8 核，IO 密集超配；
    前景 team 批 8 成员 + 后台 jobs 8 最坏和收敛；队列有界，拒无界队列） }
  kSchedGlobalMaxRunning = 16;
  kSchedGlobalMaxQueued = 64;
  { agent 通道 8/48（旗舰 lane：单批 8 全跑，与 kTeamMaxMembers 同值；
    50 agents 进 8 跑 + 42 排；后台 jobs 同 lane，前景饱和时排队） }
  kSchedAgentMaxRunning = 8;
  kSchedAgentMaxQueued = 48;
  { 文件通道 8/32（opencode 文件指令 8 前例；既有只读并行延续） }
  kSchedFileMaxRunning = 8;
  kSchedFileMaxQueued = 32;
  { 执行通道 4/16（重进程从严；直接 Exec 本就 turn 内串行，cap 为跨会话背stop） }
  kSchedExecMaxRunning = 4;
  kSchedExecMaxQueued = 16;
  { 网络通道 4/16（opencode 远端拉取 4 前例） }
  kSchedNetMaxRunning = 4;
  kSchedNetMaxQueued = 16;
  { 媒体通道 2/8（生成网关稀缺，单提供方） }
  kSchedMediaMaxRunning = 2;
  kSchedMediaMaxQueued = 8;
  { 元操作通道 8/32（内存快路径，宽松） }
  kSchedMetaMaxRunning = 8;
  kSchedMetaMaxQueued = 32;

{ 冻结默认（值拷贝返回，调用方按需覆盖单字段调优） }
function DefaultSchedLimits: TSchedLimits;

{ 通道上限取用（纯函数，无分支遗漏） }
function SchedChannelCapsOf(const ALimits: TSchedLimits;
  AChannel: TSchedChannel): TSchedChannelCaps;

{ 工具归通道：名例外优先（run_agent 进 agent 旗舰 lane，
  image_generate 进媒体）+ SideEffect 主判 + class 回落
 （seFilesystem=文件，seProcess=执行，seNetwork=网络，
  seSessionMeta/seNone=元操作），永不抛 }
function SchedChannelOf(const AToolName: string; AClass: TPermissionClass;
  ASide: TSideEffect): TSchedChannel;

{ 准入决策（纯函数）：
  running/queued 为调用方传入的实时计数；ASamePathBusy=True 时同路径
  串行（写互斥面，排队不等运行槽）。
  判定序：同路径忙 → 排队/拒绝；全局满 → 排队/拒绝；
  通道满 → 排队/拒绝；否则运行。队列满即拒绝（fail-closed）。 }
function SchedDecide(const ALimits: TSchedLimits; AChannel: TSchedChannel;
  ARunningGlobal, AQueuedGlobal, ARunningChannel, AQueuedChannel: Integer;
  ASamePathBusy: Boolean): TSchedDecision;

{ 拒绝原因具名（调用方落 tool_result/error，不静默丢） }
function SchedRejectReason(const ALimits: TSchedLimits;
  AChannel: TSchedChannel; ARunningGlobal, AQueuedGlobal,
  ARunningChannel, AQueuedChannel: Integer;
  ASamePathBusy: Boolean): string;

function SchedChannelToStr(AChannel: TSchedChannel): string;
function SchedDecisionToStr(ADecision: TSchedDecision): string;

implementation

uses
  nextpas.core.text.conv;

function DefaultSchedLimits: TSchedLimits;
begin
  Result.GlobalMaxRunning := kSchedGlobalMaxRunning;
  Result.GlobalMaxQueued := kSchedGlobalMaxQueued;
  Result.AgentCaps.MaxRunning := kSchedAgentMaxRunning;
  Result.AgentCaps.MaxQueued := kSchedAgentMaxQueued;
  Result.FileCaps.MaxRunning := kSchedFileMaxRunning;
  Result.FileCaps.MaxQueued := kSchedFileMaxQueued;
  Result.ExecCaps.MaxRunning := kSchedExecMaxRunning;
  Result.ExecCaps.MaxQueued := kSchedExecMaxQueued;
  Result.NetCaps.MaxRunning := kSchedNetMaxRunning;
  Result.NetCaps.MaxQueued := kSchedNetMaxQueued;
  Result.MediaCaps.MaxRunning := kSchedMediaMaxRunning;
  Result.MediaCaps.MaxQueued := kSchedMediaMaxQueued;
  Result.MetaCaps.MaxRunning := kSchedMetaMaxRunning;
  Result.MetaCaps.MaxQueued := kSchedMetaMaxQueued;
end;

function SchedChannelCapsOf(const ALimits: TSchedLimits;
  AChannel: TSchedChannel): TSchedChannelCaps;
begin
  case AChannel of
    scAgent: Result := ALimits.AgentCaps;
    scFile: Result := ALimits.FileCaps;
    scExec: Result := ALimits.ExecCaps;
    scNet: Result := ALimits.NetCaps;
    scMedia: Result := ALimits.MediaCaps;
  else
    Result := ALimits.MetaCaps;
  end;
end;

function SchedChannelOf(const AToolName: string; AClass: TPermissionClass;
  ASide: TSideEffect): TSchedChannel;
var
  LName: string;
begin
  LName := LowerCase(Trim(AToolName));
  { 名例外：agent 旗舰 lane 与媒体网关（名稳于 schema，见 tools.media） }
  if LName = 'run_agent' then
    Exit(scAgent);
  if LName = 'image_generate' then
    Exit(scMedia);
  case ASide of
    seFilesystem: ; { 文件通道：落到底部 class 回落，走 scFile }
    seProcess: Exit(scExec);
    seNetwork: Exit(scNet);
    seSessionMeta, seNone: Exit(scMeta);
  end;
  { seFilesystem：读写同文件通道互斥面（同路径串行由 SchedDecide 门控），
    class 只做回落，裁决仍只认 permission（D6） }
  if AClass = pcExec then
    Exit(scExec);
  if AClass = pcNet then
    Exit(scNet);
  if (AClass = pcPure) or (AClass = pcMeta) then
    Exit(scMeta);
  Result := scFile;
end;

function SchedQueueOrReject(AQueued, AMaxQueued: Integer): TSchedDecision;
begin
  if AQueued < AMaxQueued then
    Exit(sdQueue);
  Result := sdReject;
end;

function SchedDecide(const ALimits: TSchedLimits; AChannel: TSchedChannel;
  ARunningGlobal, AQueuedGlobal, ARunningChannel, AQueuedChannel: Integer;
  ASamePathBusy: Boolean): TSchedDecision;
var
  Caps: TSchedChannelCaps;
begin
  { 同路径忙：不等运行槽，只争排队位（全局队列位，防单路径饿死全局） }
  if ASamePathBusy then
    Exit(SchedQueueOrReject(AQueuedGlobal, ALimits.GlobalMaxQueued));
  if ARunningGlobal >= ALimits.GlobalMaxRunning then
    Exit(SchedQueueOrReject(AQueuedGlobal, ALimits.GlobalMaxQueued));
  Caps := SchedChannelCapsOf(ALimits, AChannel);
  if ARunningChannel >= Caps.MaxRunning then
    Exit(SchedQueueOrReject(AQueuedChannel, Caps.MaxQueued));
  Result := sdRun;
end;

function SchedRejectReason(const ALimits: TSchedLimits;
  AChannel: TSchedChannel; ARunningGlobal, AQueuedGlobal,
  ARunningChannel, AQueuedChannel: Integer;
  ASamePathBusy: Boolean): string;
var
  Caps: TSchedChannelCaps;
begin
  if ASamePathBusy then
    Exit('sched queue full: same-path busy and global queue full');
  if (ARunningGlobal >= ALimits.GlobalMaxRunning) and
    (AQueuedGlobal >= ALimits.GlobalMaxQueued) then
    Exit('sched queue full: global running and queued at cap');
  Caps := SchedChannelCapsOf(ALimits, AChannel);
  if (ARunningChannel >= Caps.MaxRunning) and
    (AQueuedChannel >= Caps.MaxQueued) then
    Exit('sched queue full: channel ' + SchedChannelToStr(AChannel) +
      ' running and queued at cap');
  Result := 'sched limit reached';
end;

function SchedChannelToStr(AChannel: TSchedChannel): string;
begin
  case AChannel of
    scAgent: Result := 'agent';
    scFile: Result := 'file';
    scExec: Result := 'exec';
    scNet: Result := 'net';
    scMedia: Result := 'media';
  else
    Result := 'meta';
  end;
end;

function SchedDecisionToStr(ADecision: TSchedDecision): string;
begin
  case ADecision of
    sdRun: Result := 'run';
    sdQueue: Result := 'queue';
  else
    Result := 'reject';
  end;
end;

end.
