unit code888.runtime.cluster;
{**
 * runtime 内部聚合簇（门面瘦身：runtime.pas 不再直连子单元）。
 * TRuntimeCluster 原置 runtime.pas 实现部，现迁此单源；
 * 对外仅暴露公开类型（protocol/session/provider/tools/hooks/config/
 * workspace.permission + core facade），内部子单元（env/budget/state/
 * ops/turn/hosts/inbox/queue/retry/request/subagent/config/assemble）
 * 收敛于本单元实现部，守分层与封装。
 * 引用零拷贝：协作件对象引用共享，无逐元复制；open array 直传。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.exception,
  nextpas.core.process.sandbox,
  nextpas.core.time,
  nextpas.core.thread.intf,
  nextpas.core.agent.base,
  nextpas.core.agent.resilience,
  nextpas.core.agent.retry,
  code888.protocol,
  code888.session,
  code888.provider,
  code888.context.prompt,
  code888.provider.gateway, { GW-T6 本地网关计数类型（runtime→provider 依赖朝内） }
  code888.tools,
  code888.tools.assemble,
  code888.tools.mcp.store,
  code888.tools.mcp.runtime,
  code888.hooks,
  code888.config,
  code888.workspace.permission,
  code888.workspace.permission.accepts,
  code888.runtime.env,
  code888.runtime.budget,
  code888.runtime.state,
  code888.runtime.activity,
  code888.runtime.ops,
  code888.runtime.turn,
  code888.runtime.journal,
  code888.runtime.hosts,
  code888.runtime.inbox,
  code888.runtime.compact,
  code888.runtime.config,
  code888.runtime.queue,
  code888.runtime.retry,
  code888.runtime.request,
  code888.runtime.sched,
  code888.tools.flock,
  code888.runtime.steer,
  code888.runtime.jobs,
  code888.runtime.breakpoint,
  code888.runtime.subagent,
  code888.runtime.workflow;

type
  { 簇回调本地形（与公开门面同签名，兼容赋值无拷贝） }
  TClusterIdFn = function(const APrefix: string): string of object;
  TClusterNowFn = function: string of object;
  TClusterRetryNoteCb = procedure(const ANote: string);
  TClusterRestartCb = procedure;
  TClusterStreamCb = procedure(const ADelta: TStreamDelta);

  { 内部请求失败转义（request.ERuntimeError → 本类型，门面再转公开 ERuntimeError） }
  EClusterRuntimeError = class(ECore);

  { 簇持有人（实现部聚合；引用共享无拷贝） }
  TRuntimeCluster = class
  private
    FCEnv: TRuntimeEnv;
    FCQueue: TInputQueue;
    FCSteer: TSteerBox;
    FCInterject: TSteerBox;
    FCJobReg: TJobRegistry;
    FCancelPref: TTurnCancelPreference;
    FCSubReg: TSubagentRegistry;
    FCSubHost: ISubagentHost;
    FCBudget: TRuntimeBudget;
    FCRetry: TRuntimeRetry;
    FCState: TRuntimeState;
    FCOpsSub: ISubagentOps;
    FCOpsTurn: ITurnOps;
    FCOpsReq: IRequestOps;
    { K5.1：垫片删除后簇直持可变组合单源 + 三窄桥（单跳，无二次委托） }
    FCShared: TOpsShared;
    FCTurnHost: ITurnHost;
    FCTurnRunner: TTurnRunner;
    FCRequestHost: IRequestHost;
    FCRequestRunner: TRequestRunner;
    { Wave 3 刀 10：每 prompt 检查点（默认关；开 + 已持久会话才落点） }
    FCSession: TSession;
    FCCheckpointPerPrompt: Boolean;
    FCCheckpointHost: ICheckpointHost;
    { R-series T-PR4b：韧性供给快照（ApplyConfig 经 ApplyResilienceConfig 写入；
      CreateConfiguredProvider 经 ResilienceCacheTuning + BuildProductionChain
      组活链；缺省 = 现状直通零变化）。 }
    FCResilience: TResilienceCache;
    { GW-T6 provider 本地网关计数（verdict×4 + switch/wait/hedge + estimate 偏差；
      内存有界、无 IO/无 OTel/无外发；经既有 FCRetry 事件落轨，不新增通道）。 }
    FGatewayStats: TGatewayStats;
    { T-23 会话内模型选择（'' = 沿 provider 缺省；装配/切换后统一经
      ILLMSelection 下发；持久化归 TSession.RecordModelSelection）。 }
    FSelectedModel: string;
    FSelectedEffort: string;
    { T-23 配置层（provider.model/effort；空=沿 provider 缺省） }
    FConfigModel: string;
    FConfigEffort: string;
    { T-31 workflow 配置层（workflow.enabled 走 runtime.workflow 全局开关；
      max_steps=0 表示不额外限步，>0 为绝对 phase 上限） }
    FCWorkflowMaxSteps: Integer;
    { R-B51：待接受的项目层放宽规则快照（EnableWithProfile 时填）。 }
    FPendingProjectRules: TPermRuleArray;
    { R-B52：最近一次装配的权限档位（撤销后重装上下文要用同一档位，
      否则会把用户的档位选择悄悄改回默认）。 }
    FLastProfileStr: string;
    { T-32 运行意图日志（随会话绑定重建；非持久会话为 nil） }
    FCRunJournal: TRunJournal;
    procedure MaybeCheckpointPrompt;
  public
    constructor Create(AIdFn: TClusterIdFn; ANowFn: TClusterNowFn);
    destructor Destroy; override;
    procedure BindSession(ASession: TSession);
    function GetToolLogicalRoot: string;
    function GetPermissionCanonicalRoot: string;
    function GetPermissionGitConfigStatus: TGitConfigStatus;
    procedure SetStateOrd(ANewStateOrd: Integer);
    function GetStateOrd: Integer;
    function GetStateStr: string;
    procedure CancelTurnToken;
    procedure CancelSync;
    procedure RequestCancel;
    function CancelPending: Boolean;
    procedure SetRetryCallback(ACb: TClusterRetryNoteCb);
    procedure SetObserver(ACb: TClusterStreamCb);
    { MC3：活动视图（快照/观察者；ops 共享状态单源）。 }
    function ActivitySnapshot: TActivitySnapshot;
    procedure SetActivityObserver(ACb: TActivityObserver);
    function AddActivitySink(const ASink: IActivitySink): Int64;
    procedure RemoveActivitySink(AId: Int64);
    procedure SetRestart(ACb: TClusterRestartCb);
    function RetryNote: string;
    function RetryRemain0: Int64;
    procedure ClearRetryNote;
    procedure SetRetryNote(const ANote: string; ARemainMs: Int64);
    function RetryDelayMs(const E: ELLMError; AAttempt: Integer): Int64;
    procedure SetRetryPolicy(AMaxRetries: Integer; AInitMs, AMaxMs: Int64);
    function BuildRetryPolicy: TRetryPolicy;
    procedure SetMaxToolRounds(AMax: Integer);
    procedure SetBudgetLimits(ATokensLimit, AToolsLimit: Int64);
    procedure SetBudgetWarnThreshold(AThreshold: Int64);
    procedure SetDoomLoopThreshold(AThreshold: Integer);
    procedure SetCompactionBudget(AMax: Integer);
    { P1 合并记录：四散压缩 setter 的值语义单源（旧单项保留，经本记录转发） }
    procedure SetCompactionOptions(const AOptions: TCompactionOptions);
    function GetCompactionOptions: TCompactionOptions;
    { Wave 3 刀 9：压缩旋钮/预算/总开关/摘要提供方 }
    procedure SetCompactionKnobs(ATailTurns, APreserveRecent: Integer;
      APrune: Boolean);
    procedure SetCompactionTokenBudget(ALimit: Int64);
    procedure SetCompactionAuto(AOn: Boolean);
    procedure SetCompactionProvider(const AProvider: TLLMProvider);
    { Wave 3 刀 10：每 prompt 检查点开关 + 宿主（nil=轨迹模式） }
    procedure SetCheckpointPerPrompt(AOn: Boolean);
    procedure SetCheckpointHost(const AHost: ICheckpointHost);
    procedure SetProvider(const AProvider: TLLMProvider);
    { T-23：模型/强度选择（显式切换；记录进会话 meta，provider 有
      ILLMSelection 面即下发。AKeepModel/AKeepEffort=True 表示该维保持
      现状；模型为空且不保持 = 清除选择并回落到配置/provider 基线） }
    procedure SetModelSelection(const AModel, AEffort: string;
      AKeepModel: Boolean = False; AKeepEffort: Boolean = False);
    function EffectiveModelName: string;
    function EffectiveEffort: string;
    procedure SetTools(const ATools: array of TToolSpec);
    { E1：agent lane 准入门注入（nil=进程共享默认门；测试隔离用） }
    procedure SetSchedGate(AGate: TSchedGate);
    { E3：文件 lane 路径锁表注入（nil=进程共享默认表；测试隔离用） }
    procedure SetPathLocks(ATbl: TPathLockTable);
    procedure SetPermissionContext(const ACtx: TPermissionContext);
    procedure SetToolContext(const ACtx: TToolContext);
    function PrepareDecisionContext(const ASpec: TToolSpec;
      const AInput: string): TPermissionContext;
    procedure SetLogicalRoot(const ARoot: string);
    procedure SetSandboxBwrap(AUse: Boolean);
    procedure SetSandboxProfile(AProfile: TSandboxProfile);
    procedure SetHookRegistry(AHooks: THookRegistry);
    function FireHook(AType: THookType; const AKind, APayload: string): THookFireResult;
    procedure SetApproval(const AStore: TApprovalStore);
    function GetApproval: TApprovalStore;
    function ApprovalAlwaysKeys: TApprovalKeyArray;
    { R-B43：原子镜像（读-改-写同锁；TUI 远端驾驶舱用）。 }
    function MirrorApprovalAlways(const AKeys: array of string): Boolean;
    function ApprovalClearAlwaysAt(AIndex: Integer): Integer;
    function ApprovalClearAlwaysAtEx(AIndex: Integer;
      out AOk: Boolean): Integer;
    function ApprovalClearAlwaysAtNamed(AIndex: Integer; out AOk: Boolean;
      out AKey: string): Integer;
    function ApprovalPutAlways(const AKey: string;
      AApproved: Boolean): Boolean;
    function ApprovalHas(const AKey: string;
      out AApproved: Boolean): Boolean;
    procedure SetConfirm(ACallback: TConfirmCallback);
    function QueueCount: Integer;
    function AdmitText(ASession: TSession; const AUserText, ANowTs: string): string;
    function AdmitMessage(ASession: TSession; const AUserMessage: TMessage;
      const ANowTs: string): string;
    { Wave 2 刀 5: steer 提交（D31）——stCurrent 进盒 + 审计事件；
      stNext 等价 AdmitText；空文本拒收 }
    function SteerText(ASession: TSession; const AUserText, ANowTs: string;
      ATarget: TSteerTarget): string;
    function SteerBox: TSteerBox;
    { Wave 2 刀 8：插话提交（进中断盒 + 审计事件；空文本拒收） }
    function InterjectText(ASession: TSession; const AUserText,
      ANowTs: string): string;
    { Wave 2 刀 8：取消三态（默认 cpAlwaysStop；ask 经确认通道） }
    procedure SetCancelPreference(APref: TTurnCancelPreference);
    function CancelPreference: TTurnCancelPreference;
    function CancelAllowedByPreference: Boolean;
    { Wave 2 刀 7：后台任务面（TUI/观测 + 测试；启动只经 run_agent 分发） }
    function BackgroundJobCount: Integer;
    function BackgroundJobAt(AIndex: Integer; out AId: string;
      out AStateOrd: Integer): Boolean;
    function WaitBackgroundJob(const AId: string; ASession: TSession;
      const ANowTs: string; ATimeoutMs: Int64; out AOut: string;
      out AOk: Boolean): Boolean;
    function CancelBackgroundJob(const AId: string): Boolean;
    function PromoteBackgroundJob(const AId: string; ASession: TSession;
      const ANowTs: string; out AOut: string; out AOk: Boolean): Boolean;
    { P2-4 宿主节拍收割面（无前台 turn 时推进心跳 + 终态落轨；簇薄转发）。 }
    function TickBackgroundJobs(ASession: TSession;
      const ANowTs: string): Integer;
    function BackgroundJobBeat(const AId: string;
      out ABeat: Int64): Boolean;
    { P2-5 状态快照面（单锁整表值拷贝，只读不收割；簇薄转发）。 }
    function BackgroundJobSnapshots: TJobSnapshotArray;
    function TryTakeHead(ASession: TSession; const ANowTs: string;
      out AMsg: TMessage; out AQueueId: string): Boolean;
    procedure RestoreQueue(ASession: TSession);
    function SubagentCount: Integer;
    procedure SubagentAt(AIndex: Integer; out AId, APrompt, ACreatedTs,
      ADoneTs, AOutput: string; out AStateOrd: Integer; out AOk: Boolean);
    procedure ResetSubagents;
    procedure ApplyConfig(const ACfg: TConfig);
    { T-31：workflow.max_steps 配置层快照（0 = 不额外限步） }
    function WorkflowMaxSteps: Integer;
    procedure EnableWithProfile(const AProfileStr: string; const ACfg: TConfig);
    { R-B51：项目层里「待用户接受」的放宽规则（最近一次 EnableWithProfile
      时的快照；空 = 无待接受项）。TUI 启动后据此提示，避免静默剔除。 }
    function PendingProjectRules: TPermRuleArray;
    { R-B52：接受/撤销后重算待接受清单（不重算 → UI 常驻提示按旧条数
      显示，用户会以为操作没生效）。ACfg = 装配用的 config（cluster 不 own
      config，故由调用方传；nil = 无从取规则原文，清单清空）。 }
    procedure RefreshPendingProjectRules(const ACfg: TConfig);
    { R-B54：用**显式给出的**项目层规则原文重算待接受清单并重装上下文。
      存在理由：R-B52 的重算走的是启动时的 ACfg 快照（层实例不重读盘），
      所以 TUI 运行期间项目 config 新增的 allow 规则永远进不来——用户看到
      的待接受条数是旧的，新规则被静默剔除（实测：项目从 1 条改到 2 条，
      界面仍只显示 1 条、新那条从头到尾不可见）。
      ARuleLines = 调用方从磁盘重读的项目层 permission.rules；ACfg 仍用于
      其余层的合并语义（可为 nil）。返回 True = 待接受清单确实变了。 }
    function ApplyProjectRuleLines(const ARuleLines: TStringArray;
      const ACfg: TConfig): Boolean;
    { Stage1 窄装配单源（零拷贝引用，无堆分配） }
    procedure ConfigureAssembly(const ACfgObj: TObject;
      const AProfileOverride: string; out AEffectiveProfile: string);
    function DescribeExecRequest(const ACfgObj: TObject;
      const AEffectiveProfile: string; out AReqProfile, AReqMode: string): Boolean;
    function CreateConfiguredProvider: TLLMProvider;
    function ConfiguredProviderName: string;
    function CompareConfiguredProvider(const ARec: string; out ANote: string): Boolean;
    function CompareExecContext(const ARecProfile, ARecMode, AReqProfile,
      AReqMode: string; out ARecText, AReqText, ANote: string): Boolean;
    function OptimizeWithProvider(const AProvider: TLLMProvider;
      const AText: string; out AOut: string): Boolean;
    procedure DrainObserved(const Comp: ILLMCompletion;
      out ADeltas: specialize TArray<TStreamDelta>;
      out AThinkMs: TInt64Array; AAbortOnCancel: Boolean = False);
    procedure RunTurn(const AUserMessage: TMessage);
    { K74 异步 turn：起机器并跑首段即返回（挂起时返回机器供上层持有）。
      与 RunTurn 同一台机器、同一份判定；差异只在**带泵面**于是能在流上挂起。}
    function RunTurnMachine(const AUserMessage: TMessage;
      const APump: ILLMPumpSubmit; const APool: IThreadPool;
      AOnDone: TProcDone; AOnDoneCtx: Pointer): TTurnMachine;
    { K74：装续跑段包裹（宿主用它把线程侧路由装回续跑段） }
    procedure SetTurnSegment(AProc: TProcSegment; AOwner, AData: Pointer);
    procedure SetTurnSegmentScope(AFactory: TProcSegmentScope; AOwner, AData: Pointer);
    { H-E 反哺候选落位：装关停期许可谓词（nil = 永许，默认；见
      TTurnAllowedFn，定义在 code888.runtime.turn）。server 由 TRuntime
      主面装回调（阈值与泵门同源），runtime 仍零 `uses server`。 }
    procedure SetTurnAllowed(AFn: TTurnAllowedFn);
    { P3-bp-wire：装断点 registry（全量替换；默认空；经 runner 直达
      PrepareToolCall 命中门）。 }
    procedure SetBreakpoints(const R: TBreakpointRegistry);
  end;

implementation

uses
  nextpas.core.text.conv,
  code888.provider.assemble,
  code888.provider.model;

const
  { R117：摘要提示词要**点名照抄不可推断的字面值**，并给硬格式。

    原句只说「保留事实」，模型于是把「记住令牌 QX7741DELTA」概括成
    「用户让我记住一个令牌」。不是它不听话，是没要求它照抄。

    同时说明「这不是在回答问题」——否则它会把最后一条对话续写下去。 }
  CClusterCompactionPrompt =
    'You are not continuing the conversation. Do not answer the last message, ' +
    'do not greet, do not offer next steps. Write a briefing for your future ' +
    'self, who will see ONLY this text and nothing else.' + #10 +
    'Copy verbatim every value that cannot be recomputed from context: ' +
    'identifiers, tokens, keys, version numbers, file paths, and any string ' +
    'the user explicitly asked you to remember.' + #10 +
    'Use exactly these headings: GOAL / DECISIONS / FACTS (verbatim values) / ' +
    'PENDING. Under FACTS, quote each literal value exactly once.';

constructor TRuntimeCluster.Create(AIdFn: TClusterIdFn; ANowFn: TClusterNowFn);
var
  LShared: THostShared;
  LId: TSubagentIdFn;
  LNow: TSubagentNowFn;
begin
  inherited Create;
  { 同签名 of object 类型直接复用（引用拷贝，无包装） }
  LId := TSubagentIdFn(AIdFn);
  LNow := TSubagentNowFn(ANowFn);
  FCEnv := TRuntimeEnv.Create;
  try
    FCSubReg := TSubagentRegistry.Create(LId, LNow);
    FCQueue := TInputQueue.Create;
    FCSteer := TSteerBox.Create;
    FCInterject := TSteerBox.Create;
    FCBudget := TRuntimeBudget.Create;
    FCRetry := TRuntimeRetry.Create;
    FCState := TRuntimeState.Create;
    LShared.Retry := FCRetry;
    LShared.State := FCState;
    LShared.Budget := FCBudget;
    LShared.Env := FCEnv;
    LShared.SubReg := FCSubReg;
    LShared.Steer := FCSteer;
    { K5.1：簇直持共享体 + 三窄桥（单跳；垫片已删除） }
    FCShared := TOpsShared.Create(FCEnv, FCState, FCBudget, FCRetry, nil,
      CClusterCompactionPrompt);
    FCOpsSub := TSubagentOpsPart.Create(FCShared);
    FCOpsTurn := TTurnOpsPart.Create(FCShared);
    FCOpsReq := TRequestOpsPart.Create(FCShared);
    FCSubHost := TRuntimeSubagentHost.Create(LShared, FCOpsSub);
    { Wave 2 刀 7：jobs 注册表（持子代理宿主 + 登记簿；turn 宿主快照前装配） }
    FCJobReg := TJobRegistry.Create(FCSubHost, FCSubReg);
    LShared.JobReg := FCJobReg;
    LShared.Interject := FCInterject;
    FCTurnHost := TRuntimeTurnHost.Create(LShared, FCSubHost, FCOpsTurn);
    FCTurnRunner := TTurnRunner.Create(FCTurnHost);
    FCRequestHost := TRuntimeRequestHost.Create(LShared, FCOpsReq);
    FCRequestRunner := TRequestRunner.Create(FCRequestHost);
    FCShared.BindRequest(FCRequestRunner);
    { R-series T-PR4b：韧性快照缺省 = 直通（与 DefaultResilienceCache 同源） }
    FCResilience := DefaultResilienceCache;
    FCWorkflowMaxSteps := 0;
  except
    FCRequestRunner.Free;
    FCRequestRunner := nil;
    FCRequestHost := nil;
    FCTurnRunner.Free;
    FCTurnRunner := nil;
    FCTurnHost := nil;
    FCSubHost := nil;
    FCOpsSub := nil;
    FCOpsTurn := nil;
    FCOpsReq := nil;
    FCShared.Free;
    FCShared := nil;
    FCState.Free;
    FCState := nil;
    FCRetry.Free;
    FCRetry := nil;
    FCBudget.Free;
    FCBudget := nil;
    FCQueue.Free;
    FCQueue := nil;
    FCSteer.Free;
    FCSteer := nil;
    FCInterject.Free;
    FCInterject := nil;
    FCJobReg.Free;
    FCJobReg := nil;
    FCSubReg.Free;
    FCSubReg := nil;
    FCEnv.Free;
    FCEnv := nil;
    raise;
  end;
end;

destructor TRuntimeCluster.Destroy;
begin
  if (FCState <> nil) and (FCState.TurnCancel <> nil) then
    FCState.TurnCancel.Cancel;
  FCRequestRunner.Free;
  FCRequestRunner := nil;
  FCRequestHost := nil;
  FCTurnRunner.Free;
  FCTurnRunner := nil;
  FCTurnHost := nil;
  FCSubHost := nil;
  FCOpsSub := nil;
  FCOpsTurn := nil;
  FCOpsReq := nil;
  FCShared.Free;
  FCShared := nil;
  FCState.Free;
  FCState := nil;
  { T-32：journal 先解绑 runner 再释放（runner 生命周期由簇持有）。 }
  if FCTurnRunner <> nil then
    FCTurnRunner.SetJournal(nil);
  FCRunJournal.Free;
  FCRunJournal := nil;
  FCRetry.Free;
  FCRetry := nil;
  FCBudget.Free;
  FCBudget := nil;
  FCQueue.Free;
  FCQueue := nil;
  FCSteer.Free;
  FCSteer := nil;
  { Wave 2 刀 7：先停 jobs（中断成员）再释登记簿/协作件 }
  FCJobReg.Free;
  FCJobReg := nil;
  FCInterject.Free;
  FCInterject := nil;
  FCSubReg.Free;
  FCSubReg := nil;
  FCEnv.Free;
  FCEnv := nil;
  inherited Destroy;
end;

procedure TRuntimeCluster.BindSession(ASession: TSession);
begin
  FCSession := ASession;
  { T-32：journal 随会话绑定重建；未持久会话/无目录 = nil（零行为）。 }
  if FCTurnRunner <> nil then
    FCTurnRunner.SetJournal(nil);
  FCRunJournal.Free;
  FCRunJournal := nil;
  if (ASession <> nil) and ASession.PersistEnabled and
    (ASession.PersistDir <> '') then
  begin
    try
      FCRunJournal := TRunJournal.Create(ASession.Id, ASession.PersistDir);
    except
      { journal 是恢复提示：构造失败退化为无日志，不挡会话绑定。 }
      FCRunJournal := nil;
    end;
    if FCTurnRunner <> nil then
      FCTurnRunner.SetJournal(FCRunJournal);
  end;
  if FCEnv <> nil then
    FCEnv.BindSession(ASession);
  if FCBudget <> nil then
    FCBudget.BindSession(ASession);
  if FCRetry <> nil then
    FCRetry.BindSession(ASession);
  if FCState <> nil then
    FCState.BindSession(ASession);
  if FCShared <> nil then
    FCShared.BindSession(ASession);
end;

function TRuntimeCluster.GetToolLogicalRoot: string;
begin
  if FCEnv <> nil then
    Result := FCEnv.ToolLogicalRoot
  else
    Result := '';
end;

function TRuntimeCluster.GetPermissionCanonicalRoot: string;
begin
  if FCEnv <> nil then
    Result := FCEnv.PermissionCanonicalRoot
  else
    Result := '';
end;

function TRuntimeCluster.GetPermissionGitConfigStatus: TGitConfigStatus;
begin
  if FCEnv <> nil then
    Result := FCEnv.PermissionGitConfigStatus
  else
    Result := gcsUnknown;
end;

procedure TRuntimeCluster.SetStateOrd(ANewStateOrd: Integer);
var
  E: TStateEnum;
begin
  { 终态清瞬态提示（与原 SetState 同语义，序值域守卫） }
  if (FCRetry <> nil) and (FCRetry.Note <> '') and
     ((ANewStateOrd = Ord(seIdle)) or (ANewStateOrd = Ord(seCancelled)) or
      (ANewStateOrd = Ord(seFailed))) then
    FCRetry.ClearNote;
  if FCState = nil then
    Exit;
  if (ANewStateOrd < Ord(Low(TStateEnum))) or (ANewStateOrd > Ord(High(TStateEnum))) then
    Exit;
  E := TStateEnum(ANewStateOrd);
  FCState.SetState(E);
end;

function TRuntimeCluster.GetStateOrd: Integer;
begin
  if FCState <> nil then
    Result := Ord(FCState.AgentState)
  else
    Result := Ord(seIdle);
end;

function TRuntimeCluster.GetStateStr: string;
begin
  if FCState <> nil then
    Result := FCState.StateStr
  else
    Result := 'Idle';
end;

procedure TRuntimeCluster.CancelTurnToken;
begin
  if (FCState <> nil) and (FCState.TurnCancel <> nil) then
    FCState.TurnCancel.Cancel;
end;

procedure TRuntimeCluster.CancelSync;
begin
  if FCState <> nil then
    FCState.CancelSync;
end;

procedure TRuntimeCluster.RequestCancel;
begin
  if FCState <> nil then
    FCState.RequestCancel;
end;

function TRuntimeCluster.CancelPending: Boolean;
begin
  if FCState <> nil then
    Result := FCState.CancelPending
  else
    Result := False;
end;

procedure TRuntimeCluster.SetRetryCallback(ACb: TClusterRetryNoteCb);
begin
  if FCRetry = nil then
    Exit;
  FCRetry.SetCallback(TRetryNoteCb(ACb));
end;

procedure TRuntimeCluster.SetObserver(ACb: TClusterStreamCb);
begin
  if FCShared = nil then
    Exit;
  FCShared.SetObserver(TOpsStreamCallback(ACb));
end;

function TRuntimeCluster.ActivitySnapshot: TActivitySnapshot;
begin
  if FCShared = nil then
    Exit(Default(TActivitySnapshot));
  Result := FCShared.ActivitySnapshot;
end;

procedure TRuntimeCluster.SetActivityObserver(ACb: TActivityObserver);
begin
  if FCShared = nil then
    Exit;
  FCShared.SetActivityObserver(ACb);
end;

function TRuntimeCluster.AddActivitySink(const ASink: IActivitySink): Int64;
begin
  if FCShared = nil then
    Exit(0);
  Result := FCShared.AddActivitySink(ASink);
end;

procedure TRuntimeCluster.RemoveActivitySink(AId: Int64);
begin
  if FCShared <> nil then
    FCShared.RemoveActivitySink(AId);
end;

procedure TRuntimeCluster.SetRestart(ACb: TClusterRestartCb);
begin
  if FCShared = nil then
    Exit;
  FCShared.SetRestart(TRuntimeRestartCallback(ACb));
end;

function TRuntimeCluster.RetryNote: string;
begin
  if FCRetry <> nil then
    Result := FCRetry.Note
  else
    Result := '';
end;

function TRuntimeCluster.RetryRemain0: Int64;
begin
  if FCRetry <> nil then
    Result := FCRetry.RemainMs0
  else
    Result := 0;
end;

procedure TRuntimeCluster.ClearRetryNote;
begin
  if FCRetry <> nil then
    FCRetry.ClearNote;
end;

procedure TRuntimeCluster.SetRetryNote(const ANote: string; ARemainMs: Int64);
begin
  if FCRetry <> nil then
    FCRetry.SetNote(ANote, ARemainMs);
end;

function TRuntimeCluster.RetryDelayMs(const E: ELLMError; AAttempt: Integer): Int64;
begin
  if FCRetry = nil then
    Exit(0);
  Result := FCRetry.RetryDelayMs(E, AAttempt);
end;

procedure TRuntimeCluster.SetRetryPolicy(AMaxRetries: Integer; AInitMs, AMaxMs: Int64);
begin
  if FCRetry <> nil then
    FCRetry.SetPolicy(AMaxRetries, AInitMs, AMaxMs);
end;

function TRuntimeCluster.BuildRetryPolicy: TRetryPolicy;
begin
  if FCRetry = nil then
    Exit(TRetryPolicy.Default);
  Result := FCRetry.BuildPolicy;
end;

procedure TRuntimeCluster.SetMaxToolRounds(AMax: Integer);
begin
  if FCBudget <> nil then
    FCBudget.SetMaxToolRounds(AMax);
end;

procedure TRuntimeCluster.SetBudgetLimits(ATokensLimit, AToolsLimit: Int64);
begin
  if FCBudget <> nil then
    FCBudget.SetBudgetLimits(ATokensLimit, AToolsLimit);
end;

procedure TRuntimeCluster.SetBudgetWarnThreshold(AThreshold: Int64);
begin
  if FCBudget <> nil then
    FCBudget.SetBudgetWarnThreshold(AThreshold);
end;

procedure TRuntimeCluster.SetDoomLoopThreshold(AThreshold: Integer);
begin
  if FCBudget <> nil then
    FCBudget.SetDoomLoopThreshold(AThreshold);
end;

procedure TRuntimeCluster.SetCompactionBudget(AMax: Integer);
var
  O: TCompactionOptions;
begin
  O := GetCompactionOptions;
  O.Budget := AMax;
  SetCompactionOptions(O);
end;

procedure TRuntimeCluster.SetCompactionOptions(const AOptions: TCompactionOptions);
begin
  if FCBudget = nil then
    Exit;
  FCBudget.SetCompactionBudget(AOptions.Budget);
  FCBudget.SetCompactionKnobs(AOptions.Knobs.TailTurns,
    AOptions.Knobs.PreserveRecent, AOptions.Knobs.PruneToolResults);
  FCBudget.SetCompactionTokenBudget(AOptions.Knobs.TokenBudget);
  FCBudget.SetCompactionAuto(AOptions.Knobs.AutoCompact);
end;

function TRuntimeCluster.GetCompactionOptions: TCompactionOptions;
begin
  Result := DefaultCompactionOptions;
  if FCBudget = nil then
    Exit;
  Result.Budget := FCBudget.CompactionBudget;
  Result.Knobs := FCBudget.CompactionKnobs;
end;

procedure TRuntimeCluster.SetCompactionKnobs(ATailTurns,
  APreserveRecent: Integer; APrune: Boolean);
var
  O: TCompactionOptions;
begin
  O := GetCompactionOptions;
  O.Knobs.TailTurns := ATailTurns;
  O.Knobs.PreserveRecent := APreserveRecent;
  O.Knobs.PruneToolResults := APrune;
  SetCompactionOptions(O);
end;

procedure TRuntimeCluster.SetCompactionTokenBudget(ALimit: Int64);
var
  O: TCompactionOptions;
begin
  O := GetCompactionOptions;
  O.Knobs.TokenBudget := ALimit;
  SetCompactionOptions(O);
end;

procedure TRuntimeCluster.SetCompactionAuto(AOn: Boolean);
var
  O: TCompactionOptions;
begin
  O := GetCompactionOptions;
  O.Knobs.AutoCompact := AOn;
  SetCompactionOptions(O);
end;

procedure TRuntimeCluster.SetCompactionProvider(
  const AProvider: TLLMProvider);
begin
  if FCShared <> nil then
    FCShared.SetCompactionProvider(AProvider);
end;

procedure TRuntimeCluster.SetProvider(const AProvider: TLLMProvider);
var
  Reviewer: TProviderCommandReviewer;
begin
  if FCShared <> nil then
    FCShared.SetProvider(AProvider);
  { T-23：安装面保持会话选择（切换 provider/重建链后不丢模型选择） }
  ApplyProviderSelection(AProvider, EffectiveModelName, EffectiveEffort);
  { Wave 4 刀 14 (D35)：provider 落定即绑第二模型复核通道（env keeper 保活；
    无 provider（nil/装配前）不断旧通道，缺通道高风险 fail-closed）。 }
  if (FCEnv <> nil) and (AProvider <> nil) then
  begin
    Reviewer := TProviderCommandReviewer.Create(AProvider);
    FCEnv.SetCommandReviewer(Reviewer, @Reviewer.ReviewCommand);
  end;
end;

procedure TRuntimeCluster.SetModelSelection(const AModel, AEffort: string;
  AKeepModel, AKeepEffort: Boolean);
var
  LApplyModel, LApplyEffort, LRecModel, LRecEffort: string;
begin
  LRecModel := AModel;
  LRecEffort := AEffort;
  if AKeepModel then
  begin
    if FCSession <> nil then
      LRecModel := FCSession.ModelName
    else
      LRecModel := FSelectedModel;
  end
  else
    FSelectedModel := AModel;
  if AKeepEffort then
  begin
    if FCSession <> nil then
      LRecEffort := FCSession.Effort
    else
      LRecEffort := FSelectedEffort;
  end
  else
    FSelectedEffort := AEffort;
  if FCSession <> nil then
    FCSession.RecordModelSelection(LRecModel, LRecEffort);
  { 下发值只取选择链（不取 provider 当前值——清除时 provider 现值正是
    要被丢掉的那层）。空模型由 adapter 的 SetModel('') 回落装配基线。 }
  if FCSession <> nil then
  begin
    LApplyModel := PickSelectionValue(FSelectedModel, FCSession.ModelName,
      FConfigModel);
    LApplyEffort := PickSelectionValue(FSelectedEffort, FCSession.Effort,
      FConfigEffort);
  end
  else
  begin
    LApplyModel := PickSelectionValue(FSelectedModel, '', FConfigModel);
    LApplyEffort := PickSelectionValue(FSelectedEffort, '', FConfigEffort);
  end;
  if FCShared <> nil then
    ApplyProviderSelection(FCShared.Provider, LApplyModel, LApplyEffort);
end;

function TRuntimeCluster.EffectiveModelName: string;
var
  M, E: string;
begin
  M := '';
  if FCSession <> nil then
    M := FCSession.ModelName;
  Result := PickSelectionValue(FSelectedModel, M, FConfigModel);
  if Result <> '' then
    Exit;
  { 都未显式选择 → 读装配实例的真实模型（env 模型缺省也可见） }
  if (FCShared <> nil) and TryGetProviderSelection(FCShared.Provider, M, E) then
    Exit(M);
  Result := '';
end;

function TRuntimeCluster.EffectiveEffort: string;
var
  M, E: string;
begin
  E := '';
  if FCSession <> nil then
    E := FCSession.Effort;
  Result := PickSelectionValue(FSelectedEffort, E, FConfigEffort);
  if Result <> '' then
    Exit;
  if (FCShared <> nil) and TryGetProviderSelection(FCShared.Provider, M, E) then
    Exit(E);
  Result := '';
end;

procedure TRuntimeCluster.SetTools(const ATools: array of TToolSpec);
begin
  if FCShared <> nil then
    FCShared.SetTools(ATools);
end;

{ E1：agent lane 准入门注入（FCTurnHost 为 TRuntimeTurnHost 实例，as 直转；
  E2：jobs 注册表同步换门——在表任务换门不串扰，新任务走新门） }
procedure TRuntimeCluster.SetSchedGate(AGate: TSchedGate);
begin
  if FCTurnHost <> nil then
    (FCTurnHost as TRuntimeTurnHost).SetSchedGate(AGate);
  if FCJobReg <> nil then
    FCJobReg.SetSchedGate(AGate);
end;

{ E3：文件 lane 路径锁表注入（直达 turn 宿主） }
procedure TRuntimeCluster.SetPathLocks(ATbl: TPathLockTable);
begin
  if FCTurnHost <> nil then
    (FCTurnHost as TRuntimeTurnHost).SetPathLocks(ATbl);
end;

procedure TRuntimeCluster.SetPermissionContext(const ACtx: TPermissionContext);
begin
  if FCEnv <> nil then
    FCEnv.SetPermissionContext(ACtx);
end;

procedure TRuntimeCluster.SetToolContext(const ACtx: TToolContext);
begin
  if FCEnv <> nil then
    FCEnv.SetToolContext(ACtx);
end;

function TRuntimeCluster.PrepareDecisionContext(const ASpec: TToolSpec;
  const AInput: string): TPermissionContext;
begin
  Result := FCEnv.PrepareDecisionContext(ASpec, AInput);
end;

procedure TRuntimeCluster.SetLogicalRoot(const ARoot: string);
begin
  if FCEnv <> nil then
    FCEnv.SetLogicalRoot(ARoot);
end;

procedure TRuntimeCluster.SetSandboxBwrap(AUse: Boolean);
begin
  if FCEnv <> nil then
    FCEnv.SetSandboxBwrap(AUse);
end;

{ K4-2：profile 直设（config 装配位经 ApplyRuntimeConfig 间接调用） }
procedure TRuntimeCluster.SetSandboxProfile(AProfile: TSandboxProfile);
begin
  if FCEnv <> nil then
    FCEnv.SetSandboxProfile(AProfile);
end;

procedure TRuntimeCluster.SetHookRegistry(AHooks: THookRegistry);
begin
  if FCEnv <> nil then
    FCEnv.SetHookRegistry(AHooks);
end;

function TRuntimeCluster.FireHook(AType: THookType; const AKind,
  APayload: string): THookFireResult;
begin
  Result := hfrContinue;
  if FCEnv = nil then
    Exit;
  Result := FCEnv.FireHook(AType, AKind, APayload);
end;

procedure TRuntimeCluster.SetApproval(const AStore: TApprovalStore);
begin
  if FCShared <> nil then
    FCShared.SetApproval(AStore);
end;

function TRuntimeCluster.MirrorApprovalAlways(
  const AKeys: array of string): Boolean;
begin
  if FCShared <> nil then
    Result := FCShared.ApprovalMirrorAlways(AKeys)
  else
    Result := False;
end;

function TRuntimeCluster.ApprovalAlwaysKeys: TApprovalKeyArray;
begin
  if FCShared <> nil then
    Result := FCShared.ApprovalAlwaysKeys
  else
    Result := nil;
end;

function TRuntimeCluster.ApprovalClearAlwaysAt(AIndex: Integer): Integer;
begin
  if FCShared <> nil then
    Result := FCShared.ApprovalClearAlwaysAt(AIndex)
  else
    Result := 0;
end;

function TRuntimeCluster.ApprovalClearAlwaysAtEx(AIndex: Integer;
  out AOk: Boolean): Integer;
begin
  AOk := False;
  if FCShared <> nil then
    Result := FCShared.ApprovalClearAlwaysAtEx(AIndex, AOk)
  else
    Result := 0;
end;

function TRuntimeCluster.ApprovalClearAlwaysAtNamed(AIndex: Integer;
  out AOk: Boolean; out AKey: string): Integer;
begin
  AOk := False;
  AKey := '';
  if FCShared <> nil then
    Result := FCShared.ApprovalClearAlwaysAtNamed(AIndex, AOk, AKey)
  else
    Result := 0;
end;

function TRuntimeCluster.ApprovalPutAlways(const AKey: string;
  AApproved: Boolean): Boolean;
begin
  if FCShared <> nil then
    Result := FCShared.ApprovalPutAlways(AKey, AApproved)
  else
    Result := False;
end;

function TRuntimeCluster.ApprovalHas(const AKey: string;
  out AApproved: Boolean): Boolean;
begin
  AApproved := False;
  if FCShared <> nil then
    Result := FCShared.ApprovalHas(AKey, AApproved)
  else
    Result := False;
end;

function TRuntimeCluster.GetApproval: TApprovalStore;
begin
  if FCShared <> nil then
    Result := FCShared.GetApproval
  else
    Result := EmptyApprovalStore;
end;

procedure TRuntimeCluster.SetConfirm(ACallback: TConfirmCallback);
begin
  if FCShared <> nil then
    FCShared.SetConfirm(ACallback);
end;

function TRuntimeCluster.QueueCount: Integer;
begin
  if FCQueue <> nil then
    Result := FCQueue.Count
  else
    Result := 0;
end;

function TRuntimeCluster.AdmitText(ASession: TSession; const AUserText,
  ANowTs: string): string;
begin
  Result := InboxAdmitText(FCQueue, ASession, AUserText, ANowTs);
end;

function TRuntimeCluster.AdmitMessage(ASession: TSession;
  const AUserMessage: TMessage; const ANowTs: string): string;
begin
  Result := InboxAdmitMessage(FCQueue, ASession, AUserMessage, ANowTs);
end;

function TRuntimeCluster.SteerText(ASession: TSession; const AUserText,
  ANowTs: string; ATarget: TSteerTarget): string;
var
  Item: TSteerItem;
begin
  if Trim(AUserText) = '' then
    raise EClusterRuntimeError.Create('steer text must not be blank');
  if ATarget = stNext then
    Exit(AdmitText(ASession, AUserText, ANowTs));
  Result := ASession.NextId('st');
  Item := MakeSteerItem(Result, AUserText, ATarget);
  FCSteer.Submit(Item);
  AppendSteeredEvent(ASession, Item, ANowTs);
end;

function TRuntimeCluster.SteerBox: TSteerBox;
begin
  Result := FCSteer;
end;

function TRuntimeCluster.InterjectText(ASession: TSession;
  const AUserText, ANowTs: string): string;
var
  Item: TSteerItem;
begin
  if Trim(AUserText) = '' then
    raise EClusterRuntimeError.Create('interject text must not be blank');
  Result := ASession.NextId('ij');
  Item := MakeSteerItem(Result, AUserText, stCurrent);
  FCInterject.Submit(Item);
  AppendInterjectedEvent(ASession, Item, ANowTs);
end;

procedure TRuntimeCluster.SetCancelPreference(APref: TTurnCancelPreference);
begin
  FCancelPref := APref;
end;

function TRuntimeCluster.CancelPreference: TTurnCancelPreference;
begin
  Result := FCancelPref;
end;

function TRuntimeCluster.CancelAllowedByPreference: Boolean;
var
  Approved: Boolean;
  Feedback: string;
  AlwaysSink: Boolean;
begin
  case FCancelPref of
    cpAlwaysContinue:
      Exit(False);
    cpAsk:
      begin
        { 无确认通道 fail-closed=停（取消默认生效）；有通道则问用户 }
        if (FCOpsSub = nil) or (not FCOpsSub.HasConfirm) then
          Exit(True);
        { F-F always 通道：取消问询永不沉淀，sink 接住丢弃。 }
        AlwaysSink := False;
        if not FCOpsSub.AskConfirm('__cancel__', 'cancel current turn',
          Approved, Feedback, AlwaysSink) then
          Exit(True);
        Result := Approved;
      end;
  else
    Result := True;
  end;
end;

function TRuntimeCluster.BackgroundJobCount: Integer;
begin
  if FCJobReg <> nil then
    Result := FCJobReg.JobCount
  else
    Result := 0;
end;

function TRuntimeCluster.BackgroundJobAt(AIndex: Integer; out AId: string;
  out AStateOrd: Integer): Boolean;
var
  St: TJobState;
begin
  Result := False;
  AId := '';
  AStateOrd := 0;
  if FCJobReg = nil then
    Exit;
  Result := FCJobReg.JobAt(AIndex, AId, St);
  if Result then
    AStateOrd := Ord(St);
end;

function TRuntimeCluster.WaitBackgroundJob(const AId: string;
  ASession: TSession; const ANowTs: string; ATimeoutMs: Int64;
  out AOut: string; out AOk: Boolean): Boolean;
begin
  if FCJobReg <> nil then
    Result := FCJobReg.WaitJob(AId, ASession, ANowTs, ATimeoutMs, AOut, AOk)
  else
  begin
    AOut := '';
    AOk := False;
    Result := False;
  end;
end;

function TRuntimeCluster.CancelBackgroundJob(const AId: string): Boolean;
begin
  Result := (FCJobReg <> nil) and FCJobReg.CancelJob(AId);
end;

function TRuntimeCluster.PromoteBackgroundJob(const AId: string;
  ASession: TSession; const ANowTs: string; out AOut: string;
  out AOk: Boolean): Boolean;
begin
  if FCJobReg <> nil then
    Result := FCJobReg.PromoteJob(AId, ASession, ANowTs, AOut, AOk)
  else
  begin
    AOut := '';
    AOk := False;
    Result := False;
  end;
end;

function TRuntimeCluster.TickBackgroundJobs(ASession: TSession;
  const ANowTs: string): Integer;
begin
  if FCJobReg <> nil then
    Result := FCJobReg.Tick(ASession, ANowTs)
  else
    Result := 0;
end;

function TRuntimeCluster.BackgroundJobBeat(const AId: string;
  out ABeat: Int64): Boolean;
begin
  if FCJobReg <> nil then
    Result := FCJobReg.BeatById(AId, ABeat)
  else
  begin
    ABeat := 0;
    Result := False;
  end;
end;

function TRuntimeCluster.BackgroundJobSnapshots: TJobSnapshotArray;
begin
  if FCJobReg <> nil then
    Result := FCJobReg.Snapshot
  else
    Result := nil;
end;

function TRuntimeCluster.TryTakeHead(ASession: TSession; const ANowTs: string;
  out AMsg: TMessage; out AQueueId: string): Boolean;
begin
  Result := InboxTryTakeHead(FCQueue, ASession, ANowTs, AMsg, AQueueId);
end;

procedure TRuntimeCluster.RestoreQueue(ASession: TSession);
begin
  InboxRestore(FCQueue, ASession);
end;

function TRuntimeCluster.SubagentCount: Integer;
begin
  if FCSubReg <> nil then
    Result := FCSubReg.Count
  else
    Result := 0;
end;

procedure TRuntimeCluster.SubagentAt(AIndex: Integer; out AId, APrompt,
  ACreatedTs, ADoneTs, AOutput: string; out AStateOrd: Integer; out AOk: Boolean);
var
  H: TSubagentHandle;
begin
  AId := '';
  APrompt := '';
  ACreatedTs := '';
  ADoneTs := '';
  AOutput := '';
  AStateOrd := 0;
  AOk := False;
  if FCSubReg = nil then
    Exit;
  H := FCSubReg.HandleAt(AIndex);
  AId := H.Id;
  APrompt := H.Prompt;
  ACreatedTs := H.CreatedTs;
  ADoneTs := H.DoneTs;
  AOutput := H.Output;
  AStateOrd := Ord(H.State);
  AOk := H.Ok;
end;

procedure TRuntimeCluster.ResetSubagents;
begin
  if FCSubReg <> nil then
    FCSubReg.Reset;
end;

procedure TRuntimeCluster.ApplyConfig(const ACfg: TConfig);
var
  LMcpJson, LMcpErr: string;
  LMcpReports: TMcpRuntimeReportArray;
begin
  ApplyRuntimeConfig(FCBudget, FCRetry, FCEnv, ACfg);
  ApplyCompactionModelThreshold(FCBudget, ACfg, ConfiguredProviderName,
    EffectiveModelName);
  FCBudget.SetUsageProviderName(ConfiguredProviderName);
  { T-23：配置层模型/强度（schema 已校验值域；空=沿 provider 缺省） }
  if ACfg <> nil then
  begin
    FConfigModel := Trim(ACfg.GetStr('provider.model'));
    FConfigEffort := LowerCase(Trim(ACfg.GetStr('provider.effort')));
    { T-21：上下文装配键消费（T-25 键单源；默认开 + 64KiB，关 = 零注入） }
    if FCShared <> nil then
      FCShared.SetContextPrompt(
        ACfg.GetBool(kConfigKeyContextProjectInstructions, True),
        ACfg.GetInt(kConfigKeyContextMaxBytes, kContextMaxBytesDefault));
    { T-24：mcp.servers 启动装配（空串零成本；非法配置 fail-fast 上抛，
      单 server 启动失败只进 reports/退避，不拖垮整次装配）。 }
    LMcpJson := ACfg.GetStr(kConfigKeyMcpServers);
    LMcpErr := '';
    LMcpReports := nil;
    if not McpApplyConfig(GetMcpStore, LMcpJson, kMcpStartupTimeoutMs, nil,
      LMcpErr, LMcpReports) then
      raise EInvalidArgument.Create(LMcpErr);
    { T-31：workflow 开关与步数上限（默认关；关 = 零行为差异）。 }
    SetWorkflowEnabled(ACfg.GetBool(kConfigKeyWorkflowEnabled, False));
    FCWorkflowMaxSteps := ACfg.GetInt(kConfigKeyWorkflowMaxSteps, 0);
    { T-32：每 prompt 检查点开关（默认关；开 = 每轮先落 checkpoint，
      rewind 的落点来源）。 }
    SetCheckpointPerPrompt(
      ACfg.GetBool(kConfigKeySessionCheckpointPerPrompt, False));
  end
  else
  begin
    { 无配置层 = 缺省态（关 + 不限步），不继承上一次装配的残留。 }
    SetWorkflowEnabled(False);
    FCWorkflowMaxSteps := 0;
    SetCheckpointPerPrompt(False);
  end;
  { R-series T-PR4b：韧性供给快照同周期写入（nil no-op；缺失维哨兵保持，
    见 ApplyResilienceConfig）。 }
  ApplyResilienceConfig(ACfg, FCResilience);
end;

function TRuntimeCluster.WorkflowMaxSteps: Integer;
begin
  Result := FCWorkflowMaxSteps;
end;

function TRuntimeCluster.PendingProjectRules: TPermRuleArray;
begin
  Result := Copy(FPendingProjectRules, 0, System.Length(FPendingProjectRules));
end;

procedure TRuntimeCluster.RefreshPendingProjectRules(const ACfg: TConfig);
var
  LAccepts: code888.workspace.permission.accepts.TProjectRuleAcceptArray;
  LAcepted, LProjRules, LEff: TPermRuleArray;
  LProjectPath: string;
  LProjIdx, LBadLine: Integer;
begin
  { R-B52：接受/撤销后必须重算待接受清单——否则 UI 的常驻提示按旧条数
    显示（撤销了仍说「有 2 条待接受」，用户会以为撤销没生效）。规则原文
    仍从 config 层取；配置层没加载（-1）即无待接受项。
    ACfg 由调用方给：cluster 不持有 config（它只消费，不 own）。 }
  FPendingProjectRules := nil;
  LProjectPath := code888.workspace.permission.ProjectConfigPath;
  if (LProjectPath = '') or (ACfg = nil) then
    Exit;
  LAccepts := nil;
  LAcepted := nil;
  if code888.workspace.permission.accepts.ProjectAcceptsLoad(
    code888.session.Code888Home, LAccepts) then
    LAcepted := code888.workspace.permission.accepts.ProjectAcceptsRulesFor(
      LAccepts, LProjectPath);
  LProjIdx := ACfg.LayerIndexOf(LProjectPath);
  if LProjIdx < 0 then
    Exit;
  if TryParsePermRuleLines(ACfg.GetStrArrayAt(LProjIdx, 'permission.rules'),
    LProjRules, LBadLine) then
    ClassifyProjectRules(LProjRules, LAcepted, LEff, FPendingProjectRules);
  { R-B52：撤销/接受后规则必须真的生效或失效，不能只改接受表。用同一
    档位重装上下文（档位从最近一次 EnableWithProfile 取，不回默认）。 }
  SetPermissionContext(BuildDefaultPermissionContext(
    ParsePermissionProfile(FLastProfileStr), ACfg, LAcepted));
end;

function TRuntimeCluster.ApplyProjectRuleLines(const ARuleLines: TStringArray;
  const ACfg: TConfig): Boolean;
var
  LAccepts: code888.workspace.permission.accepts.TProjectRuleAcceptArray;
  LAcepted, LProjRules, LEff, LPrev: TPermRuleArray;
  LProjectPath: string;
  LBadLine, I: Integer;
  LSame: Boolean;
begin
  { R-B54：用调用方从磁盘重读的规则原文重算。ACfg 只用于其余层的合并
    语义（项目层已被 ARuleLines 取代），可为 nil。 }
  Result := False;
  LProjectPath := code888.workspace.permission.ProjectConfigPath;
  if LProjectPath = '' then
    Exit;
  LPrev := FPendingProjectRules;
  LAccepts := nil;
  LAcepted := nil;
  if code888.workspace.permission.accepts.ProjectAcceptsLoad(
    code888.session.Code888Home, LAccepts) then
    LAcepted := code888.workspace.permission.accepts.ProjectAcceptsRulesFor(
      LAccepts, LProjectPath);
  FPendingProjectRules := nil;
  if TryParsePermRuleLines(ARuleLines, LProjRules, LBadLine) then
    ClassifyProjectRules(LProjRules, LAcepted, LEff, FPendingProjectRules);
  { 待接受清单没变就完全不重装上下文——避免每次 /permissions 都白重算一遍
    权限上下文（那会打断正在进行的 turn 的权限判定面）。
    比较走 PermRuleToStr（规则文本的**单源**序列化），不自建第二套等价判断。 }
  LSame := System.Length(LPrev) = System.Length(FPendingProjectRules);
  if LSame then
    for I := 0 to High(LPrev) do
      if PermRuleToStr(LPrev[I]) <> PermRuleToStr(FPendingProjectRules[I]) then
      begin
        LSame := False;
        Break;
      end;
  if LSame then
    Exit;
  SetPermissionContext(BuildDefaultPermissionContext(
    ParsePermissionProfile(FLastProfileStr), ACfg, LAcepted));
  Result := True;
end;

procedure TRuntimeCluster.EnableWithProfile(const AProfileStr: string;
  const ACfg: TConfig);
var
  P: TPermissionProfile;
  LReg: TToolRegistry;
  LErr: string;
  LAcepted, LProjRules, LEff: TPermRuleArray;
  LAccepts: code888.workspace.permission.accepts.TProjectRuleAcceptArray;
  LProjectPath: string;
  LProjIdx, LBadLine: Integer;
begin
  P := ParsePermissionProfile(AProfileStr);
  FLastProfileStr := AProfileStr;
  RegisterPhase3Tools;
  { T-24：MCP gateway + 逐工具注册（store 已由 ApplyConfig 启动装配）。
    先注册再 SetTools，TUI/analyze 的工具快照才含 MCP。 }
  LReg := RequireDefaultRegistry(LErr);
  if LReg <> nil then
    RegisterMcpToolsTo(LReg, GetMcpStore);
  SetTools(ListToolSpecs);
  { R-B51：项目层放宽规则的用户接受清单从盘上读（缺文件 = 空表）。
    读失败 fail-soft：按「尚未接受」处理（更严，不会静默放宽）。 }
  LAcepted := nil;
  FPendingProjectRules := nil;
  LProjectPath := code888.workspace.permission.ProjectConfigPath;
  if LProjectPath <> '' then
  begin
    LAccepts := nil;
    if code888.workspace.permission.accepts.ProjectAcceptsLoad(
      code888.session.Code888Home, LAccepts) then
      LAcepted := code888.workspace.permission.accepts.ProjectAcceptsRulesFor(
        LAccepts, LProjectPath);
    { R-B51：算出「待接受」清单——UI 据此提示，不静默剔除。
      ACfg 可能没加载项目层（-1），此时无待接受项。 }
    LProjIdx := ACfg.LayerIndexOf(LProjectPath);
    if LProjIdx >= 0 then
      if TryParsePermRuleLines(
        ACfg.GetStrArrayAt(LProjIdx, 'permission.rules'), LProjRules, LBadLine)
      then
        ClassifyProjectRules(LProjRules, LAcepted, LEff, FPendingProjectRules);
  end;
  SetPermissionContext(BuildDefaultPermissionContext(P, ACfg, LAcepted));
end;

procedure TRuntimeCluster.ConfigureAssembly(const ACfgObj: TObject;
  const AProfileOverride: string; out AEffectiveProfile: string);
var
  LCfg: TConfig;
begin
  LCfg := TConfig(ACfgObj);
  if LCfg <> nil then
    ApplyConfig(LCfg);
  if AProfileOverride <> '' then
    AEffectiveProfile := AProfileOverride
  else if LCfg <> nil then
    AEffectiveProfile := LCfg.GetStr('permission.profile')
  else
    AEffectiveProfile := '';
  EnableWithProfile(AEffectiveProfile, LCfg);
end;

function TRuntimeCluster.DescribeExecRequest(const ACfgObj: TObject;
  const AEffectiveProfile: string; out AReqProfile, AReqMode: string): Boolean;
var
  LCfg: TConfig;
  LSandbox: string;
  LProfile: TSandboxProfile;
begin
  LCfg := TConfig(ACfgObj);
  if LCfg = nil then
  begin
    AReqProfile := '';
    AReqMode := '';
    Exit(False);
  end;
  AReqProfile := AEffectiveProfile;
  if AReqProfile = '' then
    AReqProfile := 'unspecified';
  { C13旧分支对齐 + E-series T-E6 展示统一：旧二值 bwrap/none 改五档解析，
    与 ApplyRuntimeConfig 同源；bwrap 为旧档位别名=workspace；
    none/off 同显 'none'（五档 off 的旧名，与运行时语义一致）；
    未知值→off 显示。 }
  LSandbox := LCfg.GetStr('tools.sandbox', 'none');
  if LSandbox = 'bwrap' then
    AReqMode := 'workspace'
  else if LowerCase(Trim(LSandbox)) = 'off' then
    AReqMode := 'none'
  else if LowerCase(Trim(LSandbox)) = 'none' then
    AReqMode := 'none'
  else if not TryParseSandboxProfile(LSandbox, LProfile) then
    AReqMode := 'off'
  else
    AReqMode := SandboxProfileToStr(LProfile);
  Result := True;
end;

function TRuntimeCluster.CreateConfiguredProvider: TLLMProvider;
var
  LMain: TLLMProvider;
  LTuning: IResilienceTuning;
  LHooks: TAssemblyResilienceHooks;
  LModel, LEffort, LFamily, LChecked, LErr: string;
  LMetaModel, LMetaEffort: Boolean;
begin
  { T-23：装配前解析三级来源并校验（配置层坏值同样 fail-fast，
    不把跨族模型静默下发到线上）。空 = provider 缺省，保持现状。
    族以本次装配的 provider 为准；会话 meta 属旧族时不成立即清（自愈，
    不阻绑——B193 漂移语义），CLI/配置层显式值仍 fail-fast。 }
  LModel := '';
  LEffort := '';
  LMetaModel := False;
  LMetaEffort := False;
  if FCSession <> nil then
  begin
    LModel := FCSession.ModelName;
    LEffort := FCSession.Effort;
  end;
  if FSelectedModel <> '' then
    LModel := FSelectedModel
  else if LModel <> '' then
    LMetaModel := True
  else
    LModel := FConfigModel;
  if FSelectedEffort <> '' then
    LEffort := FSelectedEffort
  else if LEffort <> '' then
    LMetaEffort := True
  else
    LEffort := FConfigEffort;
  LFamily := ConfiguredProviderName;
  LChecked := '';
  if LModel <> '' then
    if not ValidateModelForProvider(LFamily, LModel, LChecked, LErr) then
    begin
      if not LMetaModel then
        raise EInvalidArgument.Create('model: ' + LErr);
      { 旧族记录：清该层选择，本次回落 provider 缺省。 }
      LChecked := '';
      if FCSession <> nil then
        FCSession.RecordModelSelection('', FCSession.Effort);
    end;
  if not ValidateEffort(LEffort, LErr) then
  begin
    if not LMetaEffort then
      raise EInvalidArgument.Create('effort: ' + LErr);
    LEffort := '';
    if FCSession <> nil then
      FCSession.RecordModelSelection(FCSession.ModelName, '');
  end;
  LModel := LChecked;
  LEffort := NormalizeEffort(LEffort);
  { R-series T-PR4b 生产接线点：默认装配主路 + 快照名单/调参经
    BuildProductionChain 组活链；零配置恒返主路本体（直通谓词保持）。
    切换/等待/对冲/跳过事件经 FCRetry 进事件轨迹（nil 会话期 no-op，
    见 TRuntimeRetry.AppendStreamRetryEvent 守卫）。 }
  LMain := code888.provider.assemble.ResolveConfiguredProvider;
  LTuning := ResilienceCacheTuning(FCResilience);
  LHooks.OnSwitch :=
    procedure(AIndex: Integer; const AProviderName: string;
      AErrCode: nextpas.core.agent.base.TAgentErrorCode; const AErrMsg: string)
    begin
      Inc(FGatewayStats.Switches); { GW-T6 记数 1/4：fallback 切换 }
      FCRetry.AppendStreamRetryEvent(
        'fallback switch to ' + AProviderName + ' idx=' +
        nextpas.core.text.conv.IntToStr(AIndex) + ': ' + AErrMsg,
        AIndex + 1, AIndex + 1, 0);
    end;
  LHooks.OnWait :=
    procedure(AWaitNo: Integer; ANextRetryAfterMs: Int64)
    begin
      Inc(FGatewayStats.Waits); { GW-T6 记数 2/4：throttle 等待 }
      FCRetry.AppendStreamRetryEvent(
        'throttle wait #' + nextpas.core.text.conv.IntToStr(AWaitNo),
        AWaitNo, AWaitNo, ANextRetryAfterMs);
    end;
  LHooks.OnHedged :=
    procedure(ADelayMs: Int64)
    begin
      Inc(FGatewayStats.Hedges); { GW-T6 记数 3/4：hedge 发射 }
      FCRetry.AppendStreamRetryEvent(
        'hedge fired delay_ms=' + nextpas.core.text.conv.IntToStr(ADelayMs),
        1, 1, ADelayMs);
    end;
  Result := code888.provider.assemble.BuildProductionChain(LMain,
    FCResilience.FallbackNames, LTuning, LHooks,
    procedure(const AName, AReason: string)
    begin
      { GW-T6 记数 4/4：坏名/缺 key 跳过——fail-open 继续走余链，记透传口径。 }
      GatewayStatsRecord(FGatewayStats, gvPassthrough);
      FCRetry.AppendStreamRetryEvent(
        'skip fallback ' + AName + ': ' + AReason, 1, 1, 0);
    end);
  { T-23：装配结果即落选择（CLI/会话内切换显式优先；续跑无显式时沿
    会话 meta 记录的模型/强度，provider 缺省在两者皆空时保持）。
    配置层只作缺省，不回写 meta——否则一次运行会把最低优先级值提升为
    会话选择，后续配置变更失效。 }
  if (LModel <> '') or (LEffort <> '') then
    ApplyProviderSelection(Result, LModel, LEffort);
end;

function TRuntimeCluster.ConfiguredProviderName: string;
begin
  Result := code888.provider.assemble.ConfiguredProviderName;
end;

function TRuntimeCluster.CompareConfiguredProvider(const ARec: string;
  out ANote: string): Boolean;
begin
  Result := code888.provider.assemble.CompareResumeProvider(ARec,
    code888.provider.assemble.ConfiguredProviderName, ANote);
end;

function TRuntimeCluster.CompareExecContext(const ARecProfile, ARecMode,
  AReqProfile, AReqMode: string; out ARecText, AReqText, ANote: string): Boolean;
begin
  Result := CompareResumeExecContext(ARecProfile, ARecMode, AReqProfile,
    AReqMode, ARecText, AReqText, ANote);
end;

function TRuntimeCluster.OptimizeWithProvider(const AProvider: TLLMProvider;
  const AText: string; out AOut: string): Boolean;
var
  C: ILLMCompletion;
  D: specialize TArray<TStreamDelta>;
  LI: Integer;
  LTrace: string;
begin
  AOut := '';
  Result := False;
  if AProvider = nil then
    Exit;
  try
    C := AProvider.ChatCompletion(
      [MakeTextMessage('opt', mrSystem,
         '你是提示词优化器。把用户输入改写为更清晰、具体、可执行的提示词，只输出优化后的文本本身，不要解释。'),
       MakeTextMessage('opt', mrUser, AText)], []);
    D := DrainCompletion(C);
    LTrace := '';
    for LI := 0 to System.Length(D) - 1 do
      if D[LI].Kind = sdkTextDelta then
        LTrace := LTrace + D[LI].Text;
    if LTrace <> '' then
    begin
      AOut := LTrace;
      Result := True;
    end;
  except
    on E: Exception do
    begin
      AOut := '';
      Result := False;
    end;
  end;
end;

procedure TRuntimeCluster.DrainObserved(const Comp: ILLMCompletion;
  out ADeltas: specialize TArray<TStreamDelta>;
  out AThinkMs: TInt64Array; AAbortOnCancel: Boolean);
begin
  FCRequestRunner.DrainCompletionObserved(Comp, ADeltas, AThinkMs, AAbortOnCancel);
end;

procedure TRuntimeCluster.SetCheckpointPerPrompt(AOn: Boolean);
begin
  FCCheckpointPerPrompt := AOn;
end;

procedure TRuntimeCluster.SetCheckpointHost(const AHost: ICheckpointHost);
begin
  FCCheckpointHost := AHost;
end;

procedure TRuntimeCluster.MaybeCheckpointPrompt;
var
  Mgr: TCheckpointManager;
  CP: TCheckpoint;
  Err: string;
begin
  if not FCCheckpointPerPrompt then
    Exit;
  if (FCSession = nil) or (not FCSession.PersistEnabled) then
    Exit;
  Mgr := TCheckpointManager.Create(FCSession.PersistDir, FCSession.Id,
    FCCheckpointHost);
  try
    { 失败吞错（检查点永不挡 turn；轨迹照常） }
    try
      Mgr.CreateCheckpoint(FCSession, 'prompt', CP, Err);
    except
      on E: Exception do
        ;
    end;
  finally
    Mgr.Free;
  end;
end;

procedure TRuntimeCluster.RunTurn(const AUserMessage: TMessage);
begin
  if FCTurnRunner = nil then
    raise EClusterRuntimeError.Create('Turn runner not initialized');
  MaybeCheckpointPrompt;
  try
    FCTurnRunner.Run(AUserMessage);
  except
    on E: ERuntimeError do
      raise EClusterRuntimeError.Create(E.Message);
  end;
end;

function TRuntimeCluster.RunTurnMachine(const AUserMessage: TMessage;
  const APump: ILLMPumpSubmit; const APool: IThreadPool;
  AOnDone: TProcDone; AOnDoneCtx: Pointer): TTurnMachine;
begin
  Result := nil;
  if FCTurnRunner = nil then
    raise EClusterRuntimeError.Create('Turn runner not initialized');
  MaybeCheckpointPrompt;
  try
    Result := FCTurnRunner.RunMachine(AUserMessage, APump, APool, AOnDone,
      AOnDoneCtx);
  except
    on E: ERuntimeError do
      raise EClusterRuntimeError.Create(E.Message);
  end;
end;

procedure TRuntimeCluster.SetTurnSegment(AProc: TProcSegment; AOwner,
  AData: Pointer);
begin
  if FCTurnRunner <> nil then
    FCTurnRunner.SetSegment(AProc, AOwner, AData);
end;

procedure TRuntimeCluster.SetTurnAllowed(AFn: TTurnAllowedFn);
begin
  if FCTurnRunner <> nil then
    FCTurnRunner.SetAllowed(AFn);
end;

procedure TRuntimeCluster.SetTurnSegmentScope(AFactory: TProcSegmentScope;
  AOwner, AData: Pointer);
begin
  if FCTurnRunner <> nil then
    FCTurnRunner.SetSegmentScope(AFactory, AOwner, AData);
end;

procedure TRuntimeCluster.SetBreakpoints(const R: TBreakpointRegistry);
begin
  if FCTurnRunner <> nil then
    FCTurnRunner.SetBreakpoints(R);
end;

end.
