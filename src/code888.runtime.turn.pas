unit code888.runtime.turn;
{**
 * runtime turn 编排簇（God-object 拆分第七片）。
 * 将 TRuntime.RunOneTurn 444 行主循环拆为独立协作件，零拷贝薄组合。
 * 对照 codex rollout loop + opencode tool_loop + grok-build turn_orchestrator
 * 三家择优：codex 重试/状态机显式、opencode 事件溯源可观测、grok-build 并行
 * 执行与 UX 分层（见 docs/reference-codebases.md §0.3）。
 * 资源/异常路径完整（线程池 WaitAll/Shutdown、取消感知、预算扣减）。
 * 复用证据：ADeltas const 引用直传 budget.WeightedTokens，无拷贝展开。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.json,
  nextpas.core.json.value,
  nextpas.core.json.types,
  nextpas.core.thread.intf,
  nextpas.core.sync.intf,
  code888.protocol,
  code888.protocol.types,
  code888.protocol.codec,
  code888.provider,
  code888.session,
  code888.session.flightrec,
  code888.tools.base,
  code888.tools.errors,
  code888.tools.flock,
  code888.workspace.permission,
  code888.hooks,
  code888.runtime.budget,
  code888.runtime.confirmctx,
  code888.runtime.breakpoint,
  code888.runtime.state,
  code888.runtime.activity,
  code888.runtime.sched,
  code888.runtime.pool,
  code888.runtime.subagent,
  code888.runtime.jobs,
  code888.runtime.request,
  code888.runtime.journal,
  code888.runtime.tooljournal,
  code888.runtime.turn.filelane;

type
  { K2 能力正交拆分：TTurnRunner 只依赖小接口，TRuntime 侧聚合实现。
    新代码优先依赖小接口；ITurnHost 保留为聚合别名（兼容冻结）。
    注：FPC 接口只允许单继承，此处链式仅为承载形式，无语义分层含义；
    方法归属仍按能力正交划分（runner 各字段只调本级方法）。
    另注：ISubagentHost（推理/重试/取消，runtime.subagent）不在本链——turn
    宿主不实现推理入口，runner 经 ITeamHost.SubHost 方法取得，不直连。 }
  IBudgetHost = interface
    ['{28AC07C7-0D04-459A-81C1-19F85A3C6F65}']
    function BudgetMgr: TRuntimeBudget;
    procedure DeductBudget(ATokens, ATools: Int64);
    function WeightedTokens(const ADeltas: specialize TArray<TStreamDelta>): Int64;
  end;

  IApprovalHost = interface(IBudgetHost)
    ['{2D29AA07-6EB5-4454-8607-527B579AE6DE}']
    function ApprovalHas(const AKey: string; out AApproved: Boolean): Boolean;
    procedure ApprovalPut(const AKey: string; AApproved: Boolean);
    { F-F：always 前缀键沉淀（批准 + 回调 AAlways 时由确认路径调用；
      满表 False，调用方 fail-closed）。 }
    function ApprovalPutAlways(const AKey: string;
      AApproved: Boolean): Boolean;
    function HasConfirmCallback: Boolean;
    function ConfirmAsk(const AName, AReason: string; out AApproved: Boolean;
      out AFeedback: string; out AAlways: Boolean): Boolean;
  end;

  IToolCtxHost = interface(IApprovalHost)
    ['{7C48B3DD-6F10-4595-86B9-2A73BCE66A80}']
    procedure InjectToolContext;
    function AcquireToolCtx: TToolContext;
    { L6 T2：生产窄片快照（投影 + env 执行上限覆盖；B1 收口；旧胖快照保留兼容） }
    function AcquireExecCtx: TExecCtx;
    function PrepareDecisionContext(const ASpec: TToolSpec;
      const AInput: string): TPermissionContext;
    function AllTools: TToolSpecArray;
  end;

  IHookHost = interface(IToolCtxHost)
    ['{98FC4DC0-1FB9-4B15-9AAC-5A130CC53E5D}']
    function FireHook(AType: THookType; const AKind: string;
      const APayload: string): THookFireResult;
  end;

  IDrainHost = interface(IHookHost)
    ['{5B143904-4503-4947-9B28-2A2CC416907E}']
    { Wave 2 刀 7：后台完成项取用并落会话消息；无新完成=False }
    function DrainJobs(out AMsg: TMessage): Boolean;
    { Wave 2 刀 8：插话取用并落会话消息；空=False }
    function DrainInterject(out AMsg: TMessage): Boolean;
    { Wave 2 刀 5: 取用 steer 盒队首并落会话消息；空=False }
    function DrainSteer(out AMsg: TMessage): Boolean;
  end;

  IContextHost = interface(IDrainHost)
    ['{4A484FCA-0A7A-4EA5-9F4E-ED774334A9D7}']
    function Session: TSession;
    function StateMgr: TRuntimeState;
    function NowTs: string;
    procedure SetStateByEnum(AState: Integer);
    function CancelPending: Boolean;
  end;

  IRequestHost = interface(IContextHost)
    ['{CDDCDAF0-54D8-4B9B-BFBD-CF653797205D}']
    function RequestAndFoldResilient(const AMsgs: array of TMessage;
      const ATools: array of TToolSpec;
      out AAsst: TMessage; out ADeltas: specialize TArray<TStreamDelta>;
      out AThinkMs: TInt64Array): Boolean;
  end;

  IFinishHost = interface(IRequestHost)
    ['{BA5D0519-E513-4167-B000-9175BE17D1B5}']
    procedure AppendTurnFinished(const AReason: string);
    function FinishWithText(const AReason: string): Boolean;
    function AskIfDoomLoop(const ACalls: TToolCallArray): Boolean;
  end;

  ITeamHost = interface(IFinishHost)
    ['{D3703F99-A7FF-405E-A605-A656F78152CE}']
    function SubHost: ISubagentHost;
    function RegisterSubagentStart(const ACall: TToolCall;
      const ATs: string): Integer;
    procedure RegisterSubagentEnd(AIndex: Integer; const AOutput: string;
      AOk, ACancelled: Boolean);
    { Wave 2 刀 6：team 并行扇出读登记簿（值语义句柄保持） }
    function SubagentRegistry: TSubagentRegistry;
    { Wave 2 刀 7：后台任务注册表（前台转后台装配） }
    function JobRegistry: TJobRegistry;
    { E1：agent lane 准入门（调用期解引；nil=不门控；默认宿主返回进程
      共享门；排队者建池前等待，不占执行线程） }
    function SchedGate: TSchedGate;
    { E3：文件 lane 路径锁表（调用期解引；nil=不锁；默认宿主返回进程
      共享表；跨会话同路径互斥） }
    function PathLocks: TPathLockTable;
  end;

  ITurnHost = interface(ITeamHost)
    ['{D4A9F3E1-8C3A-4B2D-9E11-88888888A101}']
    { 聚合别名：零自有方法，能力经链式继承全量（链式只为别名聚合免重声明，
      无语义分层）。实现者必须在类声明中显式列出全部小接口：FPC
      QueryInterface 只应答显式列出的 IID，不应答继承祖先，仅实现本别名
      会使 TTurnRunner.Create 构造期拒收。 }
  end;

  TPartArray = array of TPart;

  { 前置声明：TTurnRunner.RunMachine 要返回机器，而机器要经 runner 的
    私有能力面驱动——两者互相引用，故先声明后展开。 }
  TTurnMachine = class;

  { 续跑段包裹回调：上层用它把「本段该有的线程侧路由」装上，再驱动机器。
    为什么需要：hook 事件经进程级 GAgentNotifier 回到具体连接，而续跑段跑在
    **另一个池线程**上——不装的话，续跑段里的 tool hook 会路由到错误的连接
    （或 nil，事件直接丢）。方法而非普通过程，宿主自解、无需下转转换。 }
  TProcSegment = procedure(AOwner, AData: Pointer);
  { MC1.0：宿主返回一个引用计数 guard；段执行结束后在同一线程释放。
    guard 可持有 owner/operation，避免完成回调释放 turn data 后再取 leave。 }
  TProcSegmentScope = function(AOwner, AData: Pointer): IInterface;

  { K74 异步 turn 编排的相与推理站点。 }
  TTurnPhase = (tmPrepare, tmInfer, tmAfterInfer, tmTools, tmDone);
  TInferSite = (isFirst, isSteer, isJobs, isRound);

  { H-E 反哺候选落位：关停期泵提交许可谓词。server 的 `PumpSubmitAllowed`
    经此注入 turn（阈值与 server 同源：未进 psAsyncDone）。nil = 永许
    （默认关，行为与现状逐字一致）；非 nil 且返 False 即调用方不提交。
    普通过程而非方法：宿主自解、无需下转。这是从 §3.37「拒动
    runtime.turn.pas:1142-1145 直调点」派生的正式落位——runtime 仍零
    `uses server`，判定只向内注入。 }
  TTurnAllowedFn = function: Boolean;

  { 可选能力面：turn 编排要能拿到 request 簇那台「请求→折叠」状态机。
    刻意**不加**进 IRequestHost 继承链——那会让所有既有实现者（含测试替身）
    被迫改一行；改成独立可选面后，实现者零改动，缺席时 turn 编排退回全同步
    路径（挂起面缺席、语义不变）。加法式能力，故 QueryInterface 返 0 才用。 }
  IRequestMachineFactory = interface
    ['{9C7A1E44-5B2D-4F03-9A61-7E2D5C88B301}']
    function NewRequestMachine(const AMsgs: array of TMessage;
      const ATools: array of TToolSpec): TRequestMachine;
  end;

  { 文件 lane 持有三元下沉 filelane 叶（本单元仅别名；实现单源 filelane） }
  TTurnFileLane = code888.runtime.turn.filelane.TTurnFileLane;

  TTurnRunner = class;

  { T-22：并行 wave 单槽。worker 只写本槽字段（无共享写）；结果/审计由
    turn 线程按批内序统一提交（hook/事件/parts 确定性）。 }
  PToolWaveSlot = ^TToolWaveSlot;
  TToolWaveSlot = record
    Runner: TTurnRunner;
    Call: TToolCall;
    Spec: TToolSpec;
    Invoke: TToolInvoke;
    Lane: TTurnFileLane;
    Part: TPart;
    ToolRes: TToolResult;
    Channel: TSchedChannel;
    Refusal: string;
    WaitMs: Int64;
    ExecEffMb: Int64;
    { turn 线程装入的取消令牌（每槽独立引用）；worker 只读，避免并发
      读取 FSub 可变字段。 }
    CancelTok: ICancellationToken;
    Prepared: Boolean;
    Done: Boolean;
    UseNarrow: Boolean;
    Refused: Boolean;
  end;

  TToolWaveSlotArray = array of TToolWaveSlot;

  TTurnRunner = class
  private
    { K2：runner 只持有小能力接口；构造期经 QueryInterface 解析，缺失即 fail-fast }
    FBudget: IBudgetHost;
    FApproval: IApprovalHost;
    FToolCtx: IToolCtxHost;
    FHook: IHookHost;
    FDrain: IDrainHost;
    FCtx: IContextHost;
    FReq: IRequestHost;
    FFin: IFinishHost;
    FTeam: ITeamHost;
    FSub: ISubagentHost;
    { K74：续跑段包裹（宿主装线程侧路由，见 TProcSegment）。runner 长于任一
      turn，机器从 runner 读，故只需装配一次。nil = 不包裹（宿主无此需求）。}
    FSegment: TProcSegment;
    FSegmentScope: TProcSegmentScope;
    FSegmentOwner: Pointer;
    FSegmentData: Pointer;
    { H-E 反哺候选落位：关停期泵提交许可谓词（见 TTurnAllowedFn）。
      runner 长于任一 turn，机器经 FRunner 读，故只需装配一次。
      nil = 永许（默认关，行为与现状逐字一致）。 }
    FAllowed: TTurnAllowedFn;
    { E3：文件 lane 双门持有下沉 filelane 叶（本单元仅持聚合态；占位/归还经 filelane 单源） }
    FFileLane: TTurnFileLane;
    { T-22：并行 wave 有界池（惰性建；worker 数=全局运行帽，惰性起线程）。
      runner 长于任一 turn，池随 runner 生命周期；析构 Shutdown 兜底。
      T3 单源：经 TeamPoolRegistry 具名建池（plcTurn），名字带 runner 地址
      保证隔离——IThreadPool.WaitAll 是池级语义，跨 runner 共享会让一个
      turn 等另一个 turn 的任务。 }
    FToolPool: IThreadPool;
    FToolPoolName: string;
    { P3-bp-wire：断点 registry（值语义随 runner；SetBreakpoints 全量替换；
      命中走 ConfirmAsk 人工门，不写 ApprovalStore、不记 deny 审计）。 }
    FBreakpoints: TBreakpointRegistry;
    { D 章 T4：各通道已见峰值（runner 生命周期内单调记忆；峰值刷新即落
      EK_SCHED_PEAK 审计事件，只审计不恢复）。FPC 类实例零初始化，无需构造。 }
    FPeakSeen: array[TSchedChannel] of Integer;
    { T-32：运行意图日志（非 own，簇持有）。nil = 无 journal（测试桩/未持久会话）。 }
    FJournal: TRunJournal;
    function BeginJournal(const AUserMessage: TMessage): string;
    procedure FinishJournal(const ATurnId, AErr: string);
    function BuildVisibleTools(out ATools: TToolSpecArray): Integer;
    function RunOneToolCall(const ACall: TToolCall; out APart: TPart;
      var AHookStop: Boolean): Boolean;
    procedure ExecuteBatch(const ACalls: TToolCallArray;
      out AParts: TPartArray; var AHookStop: Boolean);
    { Wave 2 刀 6：执行前置单源（串行/team 共用，见实现注释） }
    function PrepareToolCall(const ACall: TToolCall; out ASpec: TToolSpec;
      out AInvoke: TToolInvoke; out APart: TPart;
      var AHookStop: Boolean): Boolean;
    function AllRunAgentCalls(const ACalls: TToolCallArray): Boolean;
    procedure ExecuteAgentTeam(const ACalls: TToolCallArray;
      out AParts: TPartArray; var AHookStop: Boolean);
    { T-22：批内拓扑分层 + 并行 wave 执行（仅多调用 wave 走此路；
      单调用 wave 仍走 RunOneToolCall，串行语义逐字不变）。 }
    function BuildToolWaves(const ACalls: TToolCallArray): TToolWaveSpanArray;
    function RunParallelWave(const ACalls: TToolCallArray;
      const AWave: TToolWaveSpan; var AParts: TPartArray;
      var AHookStop: Boolean): Boolean;
    function EnsureToolPool: IThreadPool;
    { 池 worker 入口：只做单槽执行（无 hook/事件提交）。 }
    procedure ExecuteWaveSlot(AData: Pointer);
    procedure SnapshotParentMsgs(out AParent: TMessageArray);
    { E3：文件 lane 双门（True=两席位已占，调用方须 ReleaseFileLane；
      False=已落具名错 part + sched_shed 审计，调用方直接返回 True）。
      通道门经 SchedGate.Enter（各进各 lane，turn 取消可打断）；
      file 通道叠路径锁（同路径串行，写独占）；
      任一拒绝归还已占位，不进 Invoke。实现单源 filelane，本方法仅 inline 薄转发。 }
    function AcquireFileLane(const ACall: TToolCall; const ASpec: TToolSpec;
      const AInput: TJsonValue; const ALogicalRoot: string; out APart: TPart): Boolean; inline;
    procedure ReleaseFileLane; inline;
    { D 章 T4：调度审计落轨（只审计不恢复；载荷见 protocol.types EK_* 注记）。
      拒绝即 EK_SCHED_SHED；占位成功且通道峰值刷新即 EK_SCHED_PEAK。
      会话缺席即无操作（测试桩路径）。 }
    procedure AppendSchedShed(AChannel: TSchedChannel; const AReason: string;
      AWaitMs: Int64);
    procedure AppendSchedPeakIfAdvanced(AChannel: TSchedChannel);
  public
    constructor Create(AHost: ITurnHost);
    destructor Destroy; override;
    { 同步驱动（K74 之前的行为面，语义逐字不变）：内部起一台 TTurnMachine
      并**不带泵面**驱动到底——rqStream 因此永不挂起，turn 编排只有这一份
      实现，不存在「同步一份、异步一份」的漂移面。 }
    procedure Run(const AUserMessage: TMessage);
    { 异步驱动：带泵面起机器、挂好收尾钩子、再跑首段即返回。返回的机器由
      调用方持有 owner 票（终态时由收尾钩子归还）；返回 nil 表示宿主未提供
      泵面（同步路），调用方应改走 Run。 }
    function RunMachine(const AUserMessage: TMessage;
      const APump: ILLMPumpSubmit; const ATurnPool: IThreadPool;
      AOnDone: TProcDone; AOnDoneCtx: Pointer): TTurnMachine;
    { K74：装续跑段包裹（续跑跑在别的池线程上，宿主用它装线程侧路由） }
    procedure SetSegment(AProc: TProcSegment; AOwner, AData: Pointer);
    procedure SetSegmentScope(AFactory: TProcSegmentScope; AOwner, AData: Pointer);
    { H-E 反哺候选落位：装关停期许可谓词（nil = 永许，默认；见
      TTurnAllowedFn）。装配一次，机器从 runner 读。 }
    procedure SetAllowed(AFn: TTurnAllowedFn);
    { P3-bp-wire：装断点 registry（全量替换；空即清零，默认无断点）。 }
    procedure SetBreakpoints(const R: TBreakpointRegistry);
    { T-32：装运行意图日志（nil = 关闭；journal 失败永不挡 turn）。 }
    procedure SetJournal(AJournal: TRunJournal);
  end;

  { K74 异步 turn：一次 turn 编排在**栈帧之外**可恢复。
    为什么必须是堆上的状态机而不是闭包/嵌套过程：`Run` 一返回其栈帧即失效，
    而 turn 的 6 层同步帧（TurnTaskProc→RunTurnAsync→Handle→
    TRuntimeTurnHost→TTurnRunner.Run→RequestAndFoldResilient）要全部可恢复，
    否则 resume 无处可回。原 `Run` 的 14 个局部量逐个上堆（见 TTurnMachine
    字段注释），机器自带 FSite 记 4 个推理调用点——它们的**后续行为不同**
    （steer/jobs 分支会回轮首且不 Inc(Round)；round 分支会 Inc(Round) 并可能
    触发 step limit），不能靠调用栈隐式表达。
    状态集：tmPrepare（纯 CPU/文件，不挂起）→ tmInfer（**唯一挂起点**，
    委托 TRequestMachine 在流上挂起）→ tmAfterInfer（折叠后记账，纯 CPU）
    → tmTools（steer/jobs/预算/ doom loop 决策 + ExecuteBatch + 落工具消息；
    工具执行**该**占 worker，天然阻塞，不挂起）→ tmDone（收尾状态迁移 +
    释放在飞占位）。
    每个推理轮只在 tmInfer 挂起**一次**（turn 是流结束后一次性 fold）。 }
  TTurnMachine = class
  private
    FRunner: TTurnRunner;          { 非 own：runner 生命周期长于任一 turn }
    { 每台机器快照宿主接缝。完成回调可撤销 runner 装配/释放 turn data，
      因此退出段只释放栈上的 guard，绝不再向 runner 取 leave。 }
    FSegment: TProcSegment;
    FSegmentScope: TProcSegmentScope;
    FSegmentOwner, FSegmentData: Pointer;
    FUserMsg: TMessage;
    FTurnPool: IThreadPool;        { 续跑与工具执行回此池（续跑段短，工具段长） }
    FPump: ILLMPumpSubmit;         { nil = 同步驱动（Run）；非 nil = 可挂起 }
    FPhase: TTurnPhase;
    FSite: TInferSite;
    FInfer: TRequestMachine;       { 本推理轮的那台请求机器；nil = 本轮未建 }
    FEarlyStop: Boolean;           { 提前收尾（跳过 flush/收尾态迁移，对应原 Exit） }
    FTools: TToolSpecArray;
    FMsgArr: TMessageArray;        { 堆上的 open array 替代（挂起后栈帧不可读） }
    FAsst: TMessage;
    FDeltas: specialize TArray<TStreamDelta>;
    FThinkMsList: TInt64Array;
    FToolCalls: TToolCallArray;
    FRound: Integer;
    FParts: TPartArray;
    FToolMsg: TMessage;
    FHookStop: Boolean;
    FSteerDrained: Boolean;
    FSteerMsg: TMessage;
    FJobsDrained: Boolean;
    FJobMsg: TMessage;
    FFinished: Boolean;
    FErr: string;        { 异常收场原因（K74 活性：钩子必响，故留痕） }
    FOnDone: TProcDone;
    FOnDoneCtx: Pointer;
    FRefs: Integer;
    FRefMut: INativeMutex;
    { T-32：本 turn 的 journal intent id（'' = 未入账）。 }
    FJournalTurn: string;
    { R914：与 journal 同源的台账 turn id + 会话内单调递增 seq。
      FJournalTurn 为空（journal 未启用/落盘失败）时台账同样 no-op。 }
    FLedgerTurn: string;
    FLedgerSeq: Int64;
    { R914：本批工具调用的 id 快照（intent 与 commit 按同一批次配对；
      ExecuteBatch 可能内部改写 FToolCalls，故先存一份）。 }
    FLedgerCalls: TToolCallArray;
    FLedgerBatchActive: Boolean;
    procedure StepBody;
    procedure DoPrepare;
    { MC3：可选 IActivityHost 探测（缺席零开销）。 }
    procedure ActivityBeginObserved(const ATurnId: string);
    procedure ActivityEndObserved(ACancelled: Boolean);
    { R914：工具批的 intent / commit 台账接线。返回 False 表示 intent
      fsync 失败——调用方必须**不 dispatch**（fail-closed）。 }
    function LedgerIntentBatch(const ACalls: TToolCallArray): Boolean;
    procedure LedgerCommitBatch(const AParts: TPartArray);
    { 相内一律用 AFlow 回话（同 TRequestMachine 的纪律，见那边的注释）：
      本相在流上挂起时**必须**回 sfSuspend，理由见实现处。 }
    procedure DoInfer(var AFlow: TStepFlow);
    { R-B82：取消时把请求机器折出的半截公开前缀落会话（Cancelled=True）。
      无公开前缀即不落（不补造空回答）。 }
    procedure RecordCancelledPartial;
    procedure DoAfterInfer;
    procedure DoTools;
    procedure DoFinish;
    procedure SnapshotMsgs;
    { 终态：置完成 + 触发收尾钩子 + 归还 owner 票。调用链上层此刻仍在栈上，
      故自毁只发生在**驱动方归还执行票**之后；引用两票配平（owner 票在
      StopNow 归还，执行票在 Run / RunMachine / TurnMachineTask 归还）。
      AErr 非空即「异常收场」：相里 raise 出来时由驱动方捕获后传进来，
      收尾钩子**照常触发**——钩子是「gate 归还 + 在飞占位释放 + 响应」的
      唯一出口，漏一次就是连接永不释放（实测 Server.Destroy 无限等）。 }
    procedure StopNow(const AErr: string = '');
    { 新 scope 包住所有执行段；旧 enter-only 仅在续跑段调用，保持兼容。 }
    function EnterSegment(AResume: Boolean): IInterface;
  public
    constructor Create(ARunner: TTurnRunner; const AUserMsg: TMessage;
      const APump: ILLMPumpSubmit; const ATurnPool: IThreadPool);
    destructor Destroy; override;
    { 驱动到「完成」或「挂起」。True=已完成；False=挂在流上。 }
    function Drive: Boolean;
    function IsFinished: Boolean;
    procedure SetDone(AProc: TProcDone; ACtx: Pointer);
    { T-32：挂本 turn 的 journal intent id（Drive 前由 runner 装入）。 }
    procedure SetJournalTurn(const ATurnId: string);
    { 异常收场的原因（空=正常完成）。诊断与上层问责用。 }
    property LastError: string read FErr;
    procedure Retain; inline;
    procedure ReleaseOne; inline;
  end;

{ G0-4b shed 载荷构造已下沉至 runtime.sched（BuildSchedShedPayload），
  本单元与 jobs 共源直调（冻结注记见 sched 侧）。 }

{ P2-84 暂停前缀单源（P2-65/66 空表词叶单源先例：`breakpoint paused`
  在双分支手写，改词须多改；此处叶常量唯一文本环，turn 双分支同词消费，
  门测同词钉住；`user denied` 侧 turn 双分支改 `ConfirmDenyMessage`
  单源消费——与 B69/B81 文面镜像同源，零新依赖边）。
  P2-85 无通道后缀单源（`no confirm channel` 在暂停分支与门测各手写一处，
  与暂停前缀同环同消费形，改词须双改；此处叶常量唯一文本环）。 }
const
  kTurnBreakpointPausedPrefix = 'breakpoint paused';
  kTurnNoConfirmChannelSuffix = 'no confirm channel';
  { P2-102 前置钩拦截前缀单源（`blocked by pre-tool hook` 在 pre-hook
    拦截分支手写，改词须多改；此处叶常量唯一文本环，turn 拦截分支同词消费，
    门测同词钉住）。 }
  kTurnPreToolBlockedPrefix = 'blocked by pre-tool hook';
  { P2-103 步限前缀单源（`step limit reached: ` 在步限回填分支手写，
    改词须多改；此处叶常量唯一文本环，turn 步限分支同词消费，
    门测同词钉住）。 }
  kTurnStepLimitPrefix = 'step limit reached: ';
  { P2-104 宿主缺席前缀单源（`TTurnRunner: host lacks X` 在构造九路
    QueryInterface 守卫手写，改词须九改；此处叶常量唯一文本环 + 纯函数，
    九腿同词消费，门测同词钉住）。 }
  kTurnHostLacksPrefix = 'TTurnRunner: host lacks ';
  { P2-106 成员缺席文面单源（`team member missing` 在 ExecuteAgentTeam
    MemberResult 失败分支手写，改词须多改；此处叶常量唯一文本环 + 纯函数，
    单腿同词消费，门测同词钉住）。 }
  kTurnMemberMissingText = 'team member missing';
  { P2-107 断点命中理由单源（`breakpoint hit: <tool>` 在 PrepareToolCall
    断点 ConfirmAsk 理由手写，改词须多改；此处叶常量唯一文本环 + 纯函数，
    单腿同词消费，门测同词钉住）。 }
  kTurnBreakpointHitReasonPrefix = 'breakpoint hit: ';
  { P2-108 推理宿主缺席文面单源（`TTurnRunner: host SubHost is nil` 在构造
    SubHost 空守卫手写，改词须多改；此处叶常量唯一文本环 + 纯函数，
    单腿同词消费，门测同词钉住）。 }
  kTurnSubHostNilText = 'TTurnRunner: host SubHost is nil';
  { T-22：并行 wave worker 异常与结果缺席文面单源（worker 内兜底，异常
    不逃逸池线程；turn 线程只读 Done/ToolRes，不猜 worker 状态）。 }
  kTurnWaveExceptionPrefix = 'tool wave exception: ';
  kTurnWaveMissingText = 'tool wave result missing';

{ 推理宿主缺席文面纯函数（叶常量唯一文本环；构造 SubHost 空守卫同词消费）。 }
function TurnSubHostNilText: string; inline;

{ 断点命中理由纯函数（叶常量唯一文本环；PrepareToolCall 断点确认腿同词消费）。 }
function TurnBreakpointHitReasonText(const AToolName: string): string; inline;

{ 成员缺席文面纯函数（叶常量唯一文本环；ExecuteAgentTeam 缺席腿同词消费）。 }
function TurnMemberMissingText: string; inline;

{ 宿主缺席文面纯函数（叶常量唯一文本环；构造九路守卫同词消费）。 }
function TurnHostLacksText(const AIntfName: string): string; inline;

implementation

uses
  nextpas.core.time,
  nextpas.core.thread,
  nextpas.core.sync,
  nextpas.core.exception,
  nextpas.core.json.builder,
  code888.permission.policy,
  code888.tools.pipeline,
  code888.tools.registry,
  code888.tools.validate,
  code888.tools.truncate,
  { 体-only：插话抢占文面叶常量（中断盒归属；接口段未用盒类型故不前置，
    P2-89 单源收敛）。 }
  code888.runtime.steer;

{ P2-104 宿主缺席文面纯函数（叶常量唯一文本环） }
function TurnHostLacksText(const AIntfName: string): string; inline;
begin
  Result := kTurnHostLacksPrefix + AIntfName;
end;

{ P2-106 成员缺席文面纯函数（叶常量唯一文本环） }
function TurnMemberMissingText: string; inline;
begin
  Result := kTurnMemberMissingText;
end;

{ P2-107 断点命中理由纯函数（叶常量唯一文本环） }
function TurnBreakpointHitReasonText(const AToolName: string): string; inline;
begin
  Result := kTurnBreakpointHitReasonPrefix + AToolName;
end;

{ P2-108 推理宿主缺席文面纯函数（叶常量唯一文本环） }
function TurnSubHostNilText: string; inline;
begin
  Result := kTurnSubHostNilText;
end;

constructor TTurnRunner.Create(AHost: ITurnHost);
begin
  inherited Create;
  { K2：小接口逐一解析（QueryInterface 能力探测，沿 provider/agentbridge 惯例）；
    任一缺失说明宿主未实现聚合别名，直接拒收 }
  if AHost.QueryInterface(IBudgetHost, FBudget) <> 0 then
    raise ECore.Create(TurnHostLacksText('IBudgetHost'));
  if AHost.QueryInterface(IApprovalHost, FApproval) <> 0 then
    raise ECore.Create(TurnHostLacksText('IApprovalHost'));
  if AHost.QueryInterface(IToolCtxHost, FToolCtx) <> 0 then
    raise ECore.Create(TurnHostLacksText('IToolCtxHost'));
  if AHost.QueryInterface(IHookHost, FHook) <> 0 then
    raise ECore.Create(TurnHostLacksText('IHookHost'));
  if AHost.QueryInterface(IDrainHost, FDrain) <> 0 then
    raise ECore.Create(TurnHostLacksText('IDrainHost'));
  if AHost.QueryInterface(IContextHost, FCtx) <> 0 then
    raise ECore.Create(TurnHostLacksText('IContextHost'));
  if AHost.QueryInterface(IRequestHost, FReq) <> 0 then
    raise ECore.Create(TurnHostLacksText('IRequestHost'));
  if AHost.QueryInterface(IFinishHost, FFin) <> 0 then
    raise ECore.Create(TurnHostLacksText('IFinishHost'));
  if AHost.QueryInterface(ITeamHost, FTeam) <> 0 then
    raise ECore.Create(TurnHostLacksText('ITeamHost'));
  { 推理宿主不在 turn 宿主链上：经 ITeamHost.SubHost 方法取得（原 FHost.SubHost） }
  FSub := FTeam.SubHost;
  if FSub = nil then
    raise ECore.Create(TurnSubHostNilText);
end;

destructor TTurnRunner.Destroy;
begin
  { T-22：wave 池随 runner 生命周期。ExecuteBatch 同步 WaitAll 后才返回，
    此处 Shutdown 只兜底异常路径，不阻塞正常关停；Shutdown 后释注册表
    条目（保留条目会拿到已关池，见 TPoolRegistry.ReleasePool 注记）。 }
  if FToolPool <> nil then
  begin
    FToolPool.Shutdown;
    if FToolPoolName <> '' then
      TeamPoolRegistry.ReleasePool(FToolPoolName);
    FToolPool := nil;
    FToolPoolName := '';
  end;
  inherited Destroy;
end;

function TTurnRunner.BuildVisibleTools(out ATools: TToolSpecArray): Integer;
var
  AllTs: TToolSpecArray;
  I, Cnt, W: Integer;
begin
  AllTs := FToolCtx.AllTools;
  Cnt := 0;
  for I := 0 to High(AllTs) do
    if AllTs[I].Exposure <> teHidden then
      Inc(Cnt);
  SetLength(ATools, Cnt);
  W := 0;
  for I := 0 to High(AllTs) do
    if AllTs[I].Exposure <> teHidden then
    begin
      ATools[W] := AllTs[I];
      Inc(W);
    end;
  Result := Cnt;
end;

{ 刀 6：执行前置单源（串行 RunOneToolCall / team ExecuteAgentTeam 共用）：
  Decide → 确认 → Invoke 存在性 → pre-hook → schema 校验。
  Result=True=可执行（ASpec/AInvoke 有效）；False=已决断（APart 已填；
  AHookStop=True 时调用方按停止处理）。自 RunOneToolCall 逐行迁入，
  判定序与文面逐字一致，串行路径仅换调用不换语义。 }
procedure AppendToolReceipt(ASession: TSession; const ANowTs: string;
  const AInv: TToolInvocation; const ADec: TToolDecision; const AReviewer: string);
var
  B: IJsonBuilder;
begin
  if ASession = nil then
    Exit;
  B := JsonBuilder(256);
  B.BeginObject;
  B.Key('call'); B.Str(AInv.CallId);
  B.Key('tool'); B.Str(AInv.Tool);
  B.Key('allow'); B.Bool(ADec.Allow);
  B.Key('ask'); B.Bool(ADec.Ask);
  B.Key('denial'); B.Str(DenialKindToStr(ADec.Denial));
  B.Key('source'); B.Str(PermRuleSourceToStr(ADec.Source));
  B.Key('rule'); B.Str(ADec.Rule);
  B.Key('reason'); B.Str(ADec.Reason);
  B.Key('reviewer'); B.Str(AReviewer);
  B.EndObject;
  ASession.AppendEvent(MakeEvent(ASession.NextId('ev'), ANowTs, 'runtime',
    EK_TOOL_RECEIPT, TOwnedJson(B.ToString)));
end;

function TTurnRunner.PrepareToolCall(const ACall: TToolCall;
  out ASpec: TToolSpec; out AInvoke: TToolInvoke; out APart: TPart;
  var AHookStop: Boolean): Boolean;
var
  FoundSpec: Boolean;
  PermCtx: TPermissionContext;
  Decision: TPermissionDecision;
  Doc: IJsonDocument;
  InputVal: TJsonValue;
  CheckErr: string;
  ApproveKey: string;
  ApproveOk: Boolean;
  BreakHit: TBreakpoint;
  BreakOk: Boolean;
  BreakFeedback: string;
  BreakAlways: Boolean;
  BreakpointPassed: Boolean;
  AlwaysHit: Boolean;
  AlwaysKey: string;
  ConfirmReason: string;
  ConfirmFeedback: string;
  ConfirmAlways: Boolean;
  NarrowReg: TToolRegistry;
  NarrowInv: TExecToolInvoke;
  NarrowErr, NarrowRegErr: string;
  Ev: TEvent;
  ToolRes: TToolResult;
  LInv: TToolInvocation;
  LDec: TToolDecision;
begin
  Result := False;
  { R924：fold 已判定参数原文不是合法 JSON 时，直接回工具错误——不进
    权限/审批门（不执行、不浪费人工确认），模型可重发。 }
  if ACall.InputError <> '' then
  begin
    { 与 S11 schema 拦截腿同形：tool 错误 part + post-tool 观测 hook（不执行）。 }
    ToolRes := MakeToolResultError(ACall.Id, esExecuting,
      code888.tools.validate.ToolInputErrorText(ACall.Name, ACall.InputError));
    APart := MakeToolResultPart(ToolRes);
    FHook.FireHook(htPostToolUse, kHookKindToolResult,
      HookPayloadToolResult(ACall.Name, ToolRes));
    Exit(False);
  end;
  FoundSpec := RegistryFindSpec(ACall.Name, ASpec);
  if FoundSpec then
  begin
    PermCtx := FToolCtx.PrepareDecisionContext(ASpec, string(ACall.Input));
    Decision := Decide(ASpec, PermCtx);
  end
  else
  begin
    Decision.Allowed := False;
    { P2-101 未知工具前缀单源（与 subagent 缺席腿同值同形；
      接口段既有 subagent 边，零新依赖边）。 }
    Decision.Reason := code888.runtime.subagent.SubagentUnknownToolText(ACall.Name);
    Decision.NeedConfirm := False;
  end;
  { F02：统一授权收据（所有已知工具同入口；未知工具不冒充已注册工具）。 }
  if FoundSpec then
  begin
    LInv := MakeInvocation(ACall.Id, ACall.Name, ASpec.Class_,
      string(ACall.Input));
    LDec := PipelineAuthorize(ASpec, Decision, LInv);
    AppendToolReceipt(FCtx.Session, FCtx.NowTs, LInv, LDec, '');
  end;
  if not Decision.Allowed then
  begin
    APart := MakeToolResultPart(
      MakeToolResultError(ACall.Id, esAuthorizing, Decision.Reason));
    Exit(False);
  end;
  { P3-bp-wire：断点命中走人工门（Decision.Allowed 之后、ApprovalHas 之前；
    命中≠审批：不写 ApprovalStore、不记 user denied 审计。
    批准即本次一次性放行（BreakpointPassed 跳过下方常规确认，不二次问）；
    拒绝即暂停（'breakpoint paused' 具名，与 'user denied' 区分）。 }
  ApproveKey := MakeApprovalKey(ACall.Name, string(ACall.Input));
  BreakpointPassed := False;
  if BreakpointHitCheck(FBreakpoints, ApproveKey, BreakHit) then
  begin
    if not FApproval.HasConfirmCallback then
    begin
      APart := MakeToolResultPart(
        MakeToolResultError(ACall.Id, esAuthorizing,
          kTurnBreakpointPausedPrefix + ': ' + ACall.Name + ' (' + kTurnNoConfirmChannelSuffix + ')'));
      Exit(False);
    end;
    BreakFeedback := '';
    BreakAlways := False;
    SetConfirmInput(string(ACall.Input));
    if not FApproval.ConfirmAsk(kBreakpointHitPrefix + BreakHit.Id,
      TurnBreakpointHitReasonText(ACall.Name), BreakOk, BreakFeedback, BreakAlways) then
    begin
      APart := MakeToolResultPart(
        MakeToolResultError(ACall.Id, esAuthorizing, ConfirmCallbackFailedText));
      Exit(False);
    end;
    if not BreakOk then
    begin
      APart := MakeToolResultPart(
        MakeToolResultError(ACall.Id, esAuthorizing,
          kTurnBreakpointPausedPrefix + ': ' + ACall.Name));
      Exit(False);
    end;
    BreakpointPassed := True;
  end;
  if PermissionNeedsConfirm(Decision.NeedConfirm,
    ASpec.Capabilities.NeedsConfirm, Decision.Trusted) then
  begin
    { P2-100 确认理由单源（与 seeds.SubagentConfirmReason 同值同形；
      接口段既有 subagent 边，零新依赖边）。 }
    ConfirmReason := code888.runtime.subagent.SubagentConfirmReason(
      Decision.NeedConfirm);
    ApproveKey := MakeApprovalKey(ACall.Name, string(ACall.Input));
    { P3-bp-wire：断点一次性放行跳过常规确认（本次已人工点头，不二次问；
      不写 store，下次同 key 仍命中）。F-F 精确键优先注释见下（拒接恒胜，
      fail-closed；always 前缀其次；缺省行为不变）。 }
    if BreakpointPassed then
    begin
      { 直行下方执行（跳过 ApprovalHas/ConfirmAsk/ApprovalPut 全段）。 }
    end
    else
    if FApproval.ApprovalHas(ApproveKey, ApproveOk) then
    begin
      if not ApproveOk then
      begin
        APart := MakeToolResultPart(
          MakeToolResultError(ACall.Id, esAuthorizing, ConfirmDenyMessage(ACall.Name, '')));
        Exit(False);
      end;
      { 精确键：仅外部预置（headless/server 审批表）生效；交互确认不写精确键，
        “允许一次/拒绝”都只作用于本次调用，下一次同调用重新进确认卡。 }
    end
    else
    begin
      AlwaysHit := False;
      { R-B36：所有工具共用 always 键（Exec 前缀 / 路径 / host / 工具名）；
        ToolAlwaysKey 对危险 Exec、plan/question/断点等返回 ''，自然不进免问；
        R-B34 的危险否决因此保持在键派生单源里。 }
      { R-B39：always 键与会话逻辑根绑定，路径归一后相对/绝对同键
        （与 R-B38 规则主体同一归一函数）。 }
      AlwaysKey := ToolAlwaysKeyRoot(ACall.Name, string(ACall.Input),
        PermCtx.LogicalRoot);
      if (AlwaysKey <> '') and FApproval.ApprovalHas(AlwaysKey, ApproveOk) then
        AlwaysHit := True;
      if AlwaysHit then
      begin
        if not ApproveOk then
        begin
          APart := MakeToolResultPart(
            MakeToolResultError(ACall.Id, esAuthorizing, ConfirmDenyMessage(ACall.Name, '')));
          Exit(False);
        end;
        { 前缀批准 → 免问直行（下方执行，不经确认回调）。 }
      end
      else if FApproval.HasConfirmCallback then
      begin
      ConfirmFeedback := '';
      ConfirmAlways := False;
      SetConfirmInput(string(ACall.Input));
      if not FApproval.ConfirmAsk(ACall.Name, ConfirmReason, ApproveOk,
        ConfirmFeedback, ConfirmAlways) then
      begin
        APart := MakeToolResultPart(
          MakeToolResultError(ACall.Id, esAuthorizing, ConfirmCallbackFailedText));
        Exit(False);
      end;
      { R-B35：不写精确键——按钮语义是“允许一次/拒绝”，只作用于本次；
        只有显式 always 才沉淀前缀键（见下）。旧行为把 once/deny 记成
        会话级精确缓存，真机表现为第二次同调用不再弹卡 / 直接自动拒绝，
        与按钮文案和“重跑再批准”提示冲突。 }
      { R-B36：always 沉淀对所有支持工具生效（键单源 ToolAlwaysKey）；
        不支持/危险 Exec 返回 ''，不落键。 }
      if ApproveOk and ConfirmAlways then
      begin
        AlwaysKey := ToolAlwaysKeyRoot(ACall.Name, string(ACall.Input),
          PermCtx.LogicalRoot);
        if AlwaysKey <> '' then
          FApproval.ApprovalPutAlways(AlwaysKey, True);
      end;
      if not ApproveOk then
      begin
        APart := MakeToolResultPart(
          MakeToolResultError(ACall.Id, esAuthorizing,
            ConfirmDenyMessage(ACall.Name, ConfirmFeedback)));
        { B69：plan 交互式拒绝审计（含拒因，与 B68 批准轨对称；
          B86 起载荷单源 PlanAuditPayload，文面不变） }
        if ((ACall.Name = TOOL_PLAN) or (ACall.Name = TOOL_PLAN_EXIT)) then
        begin
          Ev := MakeEvent(FCtx.Session.NextId('ev'), FCtx.NowTs, 'runtime',
            EK_PLAN_DENIED, PlanAuditPayload(ACall.Id, ACall.Name,
            ConfirmFeedback, False));
          FCtx.Session.AppendEvent(Ev);
        end;
        Exit(False);
      end;
      { B68：plan 交互式批准审计——用户经确认通道批准才落盘（store 重放/
        headless 自动批准不记）；拒绝/无回调分支不记，审计恒等于人工批准轨；
        B86 起载荷单源 PlanAuditPayload，文面不变） }
      if ((ACall.Name = TOOL_PLAN) or (ACall.Name = TOOL_PLAN_EXIT)) then
      begin
        Ev := MakeEvent(FCtx.Session.NextId('ev'), FCtx.NowTs, 'runtime',
          EK_PLAN_APPROVED, PlanAuditPayload(ACall.Id, ACall.Name, '', True));
        FCtx.Session.AppendEvent(Ev);
      end;
      end
    else
    begin
      APart := MakeToolResultPart(
        MakeToolResultError(ACall.Id, esAuthorizing, NeedsConfirmText(ACall.Name)));
      Exit(False);
    end;
    end;
  end;
  AInvoke := RegistryFindInvoke(ACall.Name);
  if not Assigned(AInvoke) then
  begin
    { L6 窄槽为主路：胖桥缺席但窄槽在位时放行（窄路不消费 AInvoke；
      胖桥 REMOVAL_IN t18b 删除后窄槽独立发货，E-series 窄槽门测钉住）。
      P2-92：缺席文面单源 subagent 包装（与 subagent 窄槽缺席腿同值同形，
      手写多写收敛；零新依赖边——turn 接口段已有 subagent 边）。 }
    NarrowReg := RequireRegistry(NarrowRegErr);
    if (NarrowReg = nil) or
      not RequireToolExecInvoke(NarrowReg, ACall.Name, NarrowInv, NarrowErr) then
    begin
      APart := code888.runtime.subagent.SubagentInvokeNotFoundPart(ACall);
      Exit(False);
    end;
  end;
  case FHook.FireHook(htPreToolUse, kHookKindToolUse,
    HookPayloadToolUse(ACall.Name, string(ACall.Input))) of
    hfrContinue: ; { 门放行 → 下方正常调用 }
    hfrBlocked:
      begin
        ToolRes := MakeToolResultError(ACall.Id, esExecuting,
          kTurnPreToolBlockedPrefix + ': ' + ACall.Name);
        APart := MakeToolResultPart(ToolRes);
        FHook.FireHook(htPostToolUse, kHookKindToolResult,
          HookPayloadToolResult(ACall.Name, ToolRes));
        Exit(False);
      end;
    hfrStop:
      begin
        AHookStop := True;
        FFin.AppendTurnFinished(kTurnFinishedHookStop);
        Exit(False);
      end;
  end;
  if FoundSpec then
  begin
    { R924：解析+校验单源；空=无参数，坏 JSON/坏 schema 均 fail-closed。 }
    CheckErr := PrepareToolInput(ASpec, string(ACall.Input), ACall.InputError,
      Doc, InputVal);
    if CheckErr <> '' then
    begin
      ToolRes := MakeToolResultError(ACall.Id, esExecuting, CheckErr);
      APart := MakeToolResultPart(ToolRes);
      FHook.FireHook(htPostToolUse, kHookKindToolResult,
        HookPayloadToolResult(ACall.Name, ToolRes));
      Exit(False);
    end;
  end;
  Result := True;
end;

procedure NormalizeInvokedToolResult(const ACallId: string; AInvokeOk: Boolean;
  var AResult: TToolResult);
var
  FileChanges: TOwnedJson;
  ErrorText: string;
begin
  if AInvokeOk and AResult.Ok then
  begin
    AResult.Id := ACallId;
    Exit;
  end;
  FileChanges := AResult.FileChanges;
  if AInvokeOk or (AResult.Error <> '') then
    ErrorText := AResult.Error
  else
    ErrorText := code888.runtime.subagent.SubagentToolReturnedFalseText;
  AResult := MakeToolResultError(ACallId, esExecuting, ErrorText);
  AResult.FileChanges := FileChanges;
end;

function TTurnRunner.RunOneToolCall(const ACall: TToolCall;
  out APart: TPart; var AHookStop: Boolean): Boolean;
var
  Spec: TToolSpec;
  Invoke: TToolInvoke;
  ExecInv: TExecToolInvoke;
  ExecErr, RegErr: string;
  LReg: TToolRegistry;
  ExecSnap: TExecCtx;
  ToolSnap: TToolContext;
  LockRoot: string;
  UseNarrow: Boolean;
  LOomMb: Int64;
  LExecEffMb: Int64;
  LExecGate: TSchedGate;
  LExecAdmit: TSchedDecision;
  LExecMaxR, LExecMaxQ, LExecR, LExecQ: Integer;
  LExecSlotHeld: Boolean;
  InvokeOk: Boolean;
  ToolRes: TToolResult;
  Doc: IJsonDocument;
  InputVal: TJsonValue;
  SubIdx: Integer;
  SubOut: string;
  SubOk: Boolean;
  ParentMsgs: TMessageArray;
  SubOpts: TSubagentRunOpts;
  JobId: string;
  JobErr: string;
  Gate: TSchedGate;
  GateReason: string;
  GateHeld: Boolean;
  CancelSrc: ICancellationSource;
  CancelTok: ICancellationToken;
begin
  if not PrepareToolCall(ACall, Spec, Invoke, APart, AHookStop) then
    Exit(not AHookStop);
  FToolCtx.InjectToolContext;
  if ACall.Name = TOOL_RUN_AGENT then
  begin
    { 刀 7：background:true → 前台转后台（注册表单成员 team 即跑；
      登记由 jobs 侧 team Spawn 承担，此处不再重复登记） }
    if InputWantsBackground(string(ACall.Input)) then
    begin
      SnapshotParentMsgs(ParentMsgs);
      if FTeam.JobRegistry.StartJob(string(ACall.Input), ParentMsgs,
        FCtx.Session, FCtx.NowTs, JobId, JobErr) then
        ToolRes := MakeToolResultOkText(ACall.Id, JobStartedText(JobId))
      else
        ToolRes := MakeToolResultError(ACall.Id, esExecuting, JobErr);
      TruncateToolResult(ToolRes);
      APart := MakeToolResultPart(ToolRes);
      FHook.FireHook(htPostToolUse, kHookKindToolResult,
        HookPayloadToolResult(ACall.Name, ToolRes));
      Exit(True);
    end;
    { E1：单 agent 占 1 个 agent lane 运行位（turn 线程同步跑成员，
      不另起池，但计入全局；拒绝具名 fail-closed，不静默丢）。
      T3：有界等待（与 turn 提交通道同源 30s，取消可打断；超时具名
      拒绝，不钉死 turn 线程）。 }
    Gate := FTeam.SchedGate;
    GateHeld := False;
    if Gate <> nil then
    begin
      CancelTok := nil;
      CancelSrc := FSub.TurnCancel;
      if CancelSrc <> nil then
        CancelTok := CancelSrc.Token;
      if Gate.Enter(scAgent, 1, kSchedTurnEnterTimeoutMs, CancelTok,
        GateReason) <> sdRun then
      begin
        AppendSchedShed(scAgent, GateReason, 0);
        ToolRes := MakeToolResultError(ACall.Id, esExecuting, GateReason);
        TruncateToolResult(ToolRes);
        APart := MakeToolResultPart(ToolRes);
        FHook.FireHook(htPostToolUse, kHookKindToolResult,
          HookPayloadToolResult(ACall.Name, ToolRes));
        Exit(True);
      end;
      GateHeld := True;
      AppendSchedPeakIfAdvanced(scAgent);
    end;
    try
      SubIdx := FTeam.RegisterSubagentStart(ACall, FCtx.NowTs);
      { 刀 6：fork 源快照（引用拷贝；sfNone 时忽略，成本可忽略） }
      SnapshotParentMsgs(ParentMsgs);
      SubOpts := DefaultSubagentRunOpts;
      SubOpts.Parent := ParentMsgs;
      if code888.runtime.subagent.RunSubagentOpts(FSub,
        string(ACall.Input), SubOpts, SubOut, SubOk) then
      begin
        if SubOk then
          ToolRes := MakeToolResultOkText(ACall.Id, SubOut)
        else
          ToolRes := MakeToolResultError(ACall.Id, esExecuting, SubOut);
        FTeam.RegisterSubagentEnd(SubIdx, SubOut, SubOk, False);
      end
      else
      begin
        FTeam.RegisterSubagentEnd(SubIdx, SubOut, False, SubOut = code888.runtime.subagent.SubagentCancelledText);
        ToolRes := MakeToolResultError(ACall.Id, esExecuting, SubOut);
      end;
    finally
      if GateHeld then
        Gate.Leave(scAgent, 1);
    end;
    TruncateToolResult(ToolRes);
    APart := MakeToolResultPart(ToolRes);
    FHook.FireHook(htPostToolUse, kHookKindToolResult,
      HookPayloadToolResult(ACall.Name, ToolRes));
    Exit(True);
  end;
  if TryJsonParse(string(ACall.Input), Doc) and Assigned(Doc) then
    InputVal := Doc.Root
  else
  begin
    TryJsonParse('{}', Doc);
    InputVal := Doc.Root;
  end;
  { E3：文件 lane 双门（通道槽 + 同路径锁；串行 turn 内为快径，
    跨会话/后台并发时真正排队；拒绝具名 fail-closed，不静默丢）。
    路径提取失败（无路径工具）只走通道门；通道拒绝不进路径锁；
    路径拒绝归还通道位；Invoke 在 finally 释放两席位。 }
  LReg := RequireRegistry(RegErr);
  UseNarrow := (LReg <> nil) and
    RequireToolExecInvoke(LReg, ACall.Name, ExecInv, ExecErr);
  if UseNarrow then
  begin
    ExecSnap := FToolCtx.AcquireExecCtx();
    LockRoot := ExecSnap.LogicalRoot;
  end
  else
  begin
    ToolSnap := FToolCtx.AcquireToolCtx();
    LockRoot := ToolSnap.LogicalRoot;
  end;
  if not AcquireFileLane(ACall, Spec, InputVal, LockRoot, APart) then
    Exit(True);
  try
    ToolRes := Default(TToolResult);
    { L6 T2：窄槽优先（env 执行上限经 AcquireExecCtx 覆盖；旧槽回落兼容；
      Prepare 已做权限/确认/hook/校验，此处只选调用槽）。 }
    { X8 补刀：非窄路时 LExecEffMb 保持确定初值，SchedOomShouldFire(False分支不读该值，传值仍确定）。 }
    LExecEffMb := 0;
    LOomMb := 0;
    if UseNarrow then
    begin
      { T-24：逐工具分发（MCP server__tool）经上下文读被调名；非 MCP 零消费。 }
      ExecSnap.ToolName := ACall.Name;
      { L6 T4 + D2-T1/T6/E-T6：RAM 乘法纯判定 + exec 槽非阻塞占位。
        D2-T1 单占位：filelane 已持 scExec 时窄槽只做预算纯检，跳过二次
        TryEnter（一调用一席位，席位归属 filelane，finally 经 ReleaseFileLane
        归还）；E-T6 nil 门冻结常量纯检直通：stub 宿主门=nil 时预算纯检用
        kSchedExec* 冻结常量 + 零快照（不建临时门），通过直调 Invoke；
        活门取门 live RunningCap/QueuedCap + SnapshotChannel 诊断，
        最终以 TryEnter/预算为准；深度 1 纪律保持。
        E-series T-E1：准入统一用有效 MB（0 未配→512），与 ToolExec
        Resolve 同值，小 RAM 未配不再多放行。 }
      LExecGate := FTeam.SchedGate;
      { X8-T3：活帽/计数走 sched 单源模板（行为零变；nil 门守旧常量 + 零计数，
        等价旧临时门新建即释读零，不留实例）。 }
      SchedExecSlotCaps(LExecGate, LExecMaxR, LExecMaxQ);
      SchedExecSlotCounts(LExecGate, LExecR, LExecQ);
      LExecEffMb := SchedExecEffectiveMb(ExecSnap.ExecMemLimitMb);
      LExecAdmit := SchedExecAdmit(LExecMaxR, LExecMaxQ, LExecR, LExecQ,
        LExecEffMb, SchedExecRamBytes);
      if LExecAdmit <> sdRun then
      begin
        GateReason := SchedExecAdmitReason(LExecMaxR, LExecMaxQ, LExecR,
          LExecQ, LExecEffMb, SchedExecRamBytes);
        ToolRes.Error := GateReason;
        InvokeOk := False;
      end
      else if ExecLaneAlreadyHeld(FFileLane) then
      begin
        { D2-T1：席位已由 filelane 持有，预算已过即直行，不二次占位。 }
        LExecSlotHeld := False;
        InvokeOk := ExecInv(ExecSnap, InputVal, ToolRes);
      end
      else if (FTeam.SchedGate <> nil) and
        (FTeam.SchedGate.TryEnter(scExec, 1, GateReason) <> sdRun) then
      begin
        ToolRes.Error := GateReason;
        InvokeOk := False;
      end
      else
      begin
        LExecSlotHeld := FTeam.SchedGate <> nil;
        try
          InvokeOk := ExecInv(ExecSnap, InputVal, ToolRes);
        finally
          if LExecSlotHeld then
            FTeam.SchedGate.Leave(scExec, 1);
        end;
      end;
    end
    else
      InvokeOk := Invoke(ToolSnap, InputVal, ToolRes);
    NormalizeInvokedToolResult(ACall.Id, InvokeOk, ToolRes);
  finally
    ReleaseFileLane;
  end;
  { E-series T-E2 + X8-T3：OOM 上报走 sched 单源 SchedOomShouldFire
    （判定→hook→截断同一序；Mb 快照有效值经 SchedOomHookMb，缺快照回落缺省
    有效值 SchedExecEffectiveMb(0)=512 与 ToolExec 具名前缀一致；
    trbError 本就不截断，故判定不受 marker 污染——门测 TestTruncateErrorNotTruncated 钉住）。 }
  if SchedOomShouldFire(ToolRes.Ok, ToolRes.Error, UseNarrow, LExecEffMb, LOomMb) then
    FHook.FireHook(htPostToolUse, kHookKindOomKilled,
      HookPayloadOomKilled(ACall.Name, LOomMb, ToolRes.Error));
  TruncateToolResult(ToolRes);
  APart := MakeToolResultPart(ToolRes);
  FHook.FireHook(htPostToolUse, kHookKindToolResult,
    HookPayloadToolResult(ACall.Name, ToolRes));
  Result := True;
end;

{ E3 文件 lane 双门薄转发（实现单源 filelane；判定序与文面逐字一致。
  注意 PrepareToolCall 已做权限/确认/pre-hook/校验，此处只做并发准入；
  run_agent 早退（上方分支已 Exit），此处 ACall 必为非 agent 工具）。 }
procedure TurnFileLaneHookFire(AHookCtx: Pointer; AType: THookType;
  const AKind, APayload: string);
var
  R: TTurnRunner;
begin
  R := TTurnRunner(AHookCtx);
  if R <> nil then
    R.FHook.FireHook(AType, AKind, APayload);
end;

{ D 章 T4 + D2-T6：调度审计落轨实现（载荷形状见 protocol.types EK_SCHED_* 注记；
  只审计不恢复；会话缺席即无操作；D2-T6 加 waitMs 加法键，旧回放忽略未知键）。 }
procedure TTurnRunner.AppendSchedShed(AChannel: TSchedChannel;
  const AReason: string; AWaitMs: Int64);
var
  Gate: TSchedGate;
  R, Q, P: Integer;
  Ev: TEvent;
begin
  if (FCtx.Session = nil) then
    Exit;
  Gate := FTeam.SchedGate;
  R := 0;
  Q := 0;
  P := 0;
  if Gate <> nil then
    Gate.SnapshotChannel(AChannel, R, Q, P);
  Ev := MakeEvent(FCtx.Session.NextId('ev'), FCtx.NowTs, 'runtime',
    EK_SCHED_SHED,
    TOwnedJson(BuildSchedShedPayload(AChannel, AReason, R, Q, P,
      AWaitMs)));
  FCtx.Session.AppendEvent(Ev);
end;

procedure TTurnRunner.AppendSchedPeakIfAdvanced(AChannel: TSchedChannel);
var
  Gate: TSchedGate;
  R, Q, P: Integer;
  Ev: TEvent;
begin
  if (FCtx.Session = nil) then
    Exit;
  Gate := FTeam.SchedGate;
  if Gate = nil then
    Exit;
  Gate.SnapshotChannel(AChannel, R, Q, P);
  if P <= FPeakSeen[AChannel] then
    Exit;
  FPeakSeen[AChannel] := P;
  Ev := MakeEvent(FCtx.Session.NextId('ev'), FCtx.NowTs, 'runtime',
    EK_SCHED_PEAK, TOwnedJson(BuildSchedPeakPayload(AChannel, P, R)));
  FCtx.Session.AppendEvent(Ev);
end;

function TTurnRunner.AcquireFileLane(const ACall: TToolCall;
  const ASpec: TToolSpec; const AInput: TJsonValue; const ALogicalRoot: string; out APart: TPart): Boolean; inline;
var
  Gate: TSchedGate;
  Tbl: TPathLockTable;
  CancelSrc: ICancellationSource;
  CancelTok: ICancellationToken;
  LaneCh: TSchedChannel;
  LaneRefusal: string;
begin
  Gate := FTeam.SchedGate;
  Tbl := FTeam.PathLocks;
  CancelTok := nil;
  CancelSrc := FSub.TurnCancel;
  if CancelSrc <> nil then
    CancelTok := CancelSrc.Token;
  Result := FileLaneAcquire(FFileLane, ACall, ASpec, AInput, Gate, Tbl, CancelTok,
    @TurnFileLaneHookFire, Self, APart, LaneCh, LaneRefusal, ALogicalRoot);
  if not Result then
    AppendSchedShed(LaneCh, LaneRefusal, FFileLane.GateWaitMs)
  else
    AppendSchedPeakIfAdvanced(LaneCh);
end;

procedure TTurnRunner.ReleaseFileLane; inline;
begin
  FileLaneRelease(FFileLane, FTeam.SchedGate, FTeam.PathLocks);
end;

procedure TTurnRunner.SnapshotParentMsgs(out AParent: TMessageArray);
var
  S: TSession;
  I: Integer;
begin
  AParent := nil;
  S := FCtx.Session;
  if S = nil then
    Exit;
  SetLength(AParent, S.MessageCount);
  for I := 0 to S.MessageCount - 1 do
    AParent[I] := S.GetMessage(I);
end;

function TTurnRunner.AllRunAgentCalls(const ACalls: TToolCallArray): Boolean;
var
  I: Integer;
begin
  Result := Length(ACalls) > 1;
  if not Result then
    Exit;
  for I := 0 to High(ACalls) do
    if ACalls[I].Name <> TOOL_RUN_AGENT then
      Exit(False);
end;

{ 刀 6：纯 run_agent 批并行扇出。前置（Decide/确认/pre-hook/校验）逐条
  走 PrepareToolCall 单源（turn 线程，确认通道安全）；存活者进 team 并行，
  结果按装配序回填（与完成序无关，确定性）；超帽装配失败逐条串行回落。
  混合批保持串行（正确性优先）。成员内确认 fail-closed（team 决断拒绝），
  与串行单 run_agent 的可确认语义差异见 runtime CONTRACT §3.2。 }
procedure TTurnRunner.ExecuteAgentTeam(const ACalls: TToolCallArray;
  out AParts: TPartArray; var AHookStop: Boolean);
var
  Team: TSubagentTeam;
  Inputs: array of string;
  Parent: TMessageArray;
  Surv: array of Integer;
  Fg: array of Integer;
  I, N, FgN: Integer;
  StopHit: Boolean;
  Spec: TToolSpec;
  Invoke: TToolInvoke;
  OutTxt: string;
  Ok: Boolean;
  St: TSubagentTeamState;
  JobId: string;
  JobErr: string;
  IjMsg: TMessage;
  ToolRes: TToolResult;
  Gate: TSchedGate;
  GateReason: string;
  GateHeld: Boolean;
  TeamCancelSrc: ICancellationSource;
  TeamCancelTok: ICancellationToken;
begin
  AHookStop := False;
  SetLength(AParts, Length(ACalls));
  SetLength(Surv, Length(ACalls));
  N := 0;
  StopHit := False;
  for I := 0 to High(ACalls) do
  begin
    if not PrepareToolCall(ACalls[I], Spec, Invoke, AParts[I], AHookStop) then
    begin
      if AHookStop then
      begin
        StopHit := True;
        Break;
      end;
      Continue;
    end;
    Surv[N] := I;
    Inc(N);
  end;
  if StopHit then
    Exit;
  if N = 0 then
    Exit;
  SnapshotParentMsgs(Parent);
  FToolCtx.InjectToolContext;
  { 刀 7：批内 background 项分流 jobs（回执即 part，结果走回注）；
    前景项压缩后进 team }
  SetLength(Fg, N);
  FgN := 0;
  for I := 0 to N - 1 do
  begin
    if InputWantsBackground(string(ACalls[Surv[I]].Input)) then
    begin
      if FTeam.JobRegistry.StartJob(string(ACalls[Surv[I]].Input), Parent,
        FCtx.Session, FCtx.NowTs, JobId, JobErr) then
        ToolRes := MakeToolResultOkText(ACalls[Surv[I]].Id,
          JobStartedText(JobId))
      else
        ToolRes := MakeToolResultError(ACalls[Surv[I]].Id, esExecuting,
          JobErr);
      TruncateToolResult(ToolRes);
      AParts[Surv[I]] := MakeToolResultPart(ToolRes);
      FHook.FireHook(htPostToolUse, kHookKindToolResult,
        HookPayloadToolResult(ACalls[Surv[I]].Name, ToolRes));
    end
    else
    begin
      Fg[FgN] := Surv[I];
      Inc(FgN);
    end;
  end;
  if FgN = 0 then
    Exit;
  { 刀 8：起跑前插话检查——在途 team 跑满全程不抢占，边界处拦截并标记 }
  if FDrain.DrainInterject(IjMsg) then
  begin
    FCtx.Session.RecordMessage(IjMsg, 'runtime');
    for I := 0 to FgN - 1 do
    begin
      ToolRes := MakeToolResultError(ACalls[Fg[I]].Id, esExecuting,
        kSteerInterjectInterrupted);
      TruncateToolResult(ToolRes);
      AParts[Fg[I]] := MakeToolResultPart(ToolRes);
      FHook.FireHook(htPostToolUse, kHookKindToolResult,
        HookPayloadToolResult(ACalls[Fg[I]].Name, ToolRes));
    end;
    Exit;
  end;
  SetLength(Inputs, FgN);
  for I := 0 to FgN - 1 do
    Inputs[I] := string(ACalls[Fg[I]].Input);
  { E1：整批占 FgN 个 agent lane 运行位（建池前准入；排队者不占执行线程）。
    拒绝具名 fail-closed（逐条落错 + hook，不静默丢）；拒绝不走串行回落
    （回落会绕过保护）。超静态帽（FgN > 通道运行帽）不进门，走既有
    串行回落（逐条经单路径门，顺序执行天然有界）。
    T3：有界等待（同源 30s，取消可打断）。 }
  Gate := FTeam.SchedGate;
  GateHeld := False;
  if (Gate <> nil) and (FgN <= Gate.RunningCap(scAgent)) then
  begin
    TeamCancelTok := nil;
    TeamCancelSrc := FSub.TurnCancel;
    if TeamCancelSrc <> nil then
      TeamCancelTok := TeamCancelSrc.Token;
    if Gate.Enter(scAgent, FgN, kSchedTurnEnterTimeoutMs, TeamCancelTok,
      GateReason) <> sdRun then
    begin
      AppendSchedShed(scAgent, GateReason, 0);
      for I := 0 to FgN - 1 do
      begin
        ToolRes := MakeToolResultError(ACalls[Fg[I]].Id, esExecuting,
          GateReason);
        TruncateToolResult(ToolRes);
        AParts[Fg[I]] := MakeToolResultPart(ToolRes);
        FHook.FireHook(htPostToolUse, kHookKindToolResult,
          HookPayloadToolResult(ACalls[Fg[I]].Name, ToolRes));
      end;
      Exit;
    end;
    GateHeld := True;
    AppendSchedPeakIfAdvanced(scAgent);
  end;
  Team := nil;
  try
    Team := TSubagentTeam.Create(FTeam.SubHost, FTeam.SubagentRegistry, FgN);
    if not Team.Spawn(Inputs, Parent, FCtx.NowTs) then
    begin
      { 超帽回落：逐条串行（前置跑过第二遍；确认经 store 幂等，hook 为通知） }
      if GateHeld then
      begin
        Gate.Leave(scAgent, FgN);
        GateHeld := False;
      end;
      for I := 0 to FgN - 1 do
      begin
        if not RunOneToolCall(ACalls[Fg[I]], AParts[Fg[I]], AHookStop) then
          Break;
        if AHookStop then
          Break;
      end;
      Exit;
    end;
    Team.WaitAll(-1);
    for I := 0 to FgN - 1 do
    begin
      if Team.MemberResult(I, OutTxt, Ok, St) then
      begin
        if Ok then
          ToolRes := MakeToolResultOkText(ACalls[Fg[I]].Id, OutTxt)
        else
          ToolRes := MakeToolResultError(ACalls[Fg[I]].Id, esExecuting,
            OutTxt);
      end
      else
        ToolRes := MakeToolResultError(ACalls[Fg[I]].Id, esExecuting,
          TurnMemberMissingText);
      TruncateToolResult(ToolRes);
      AParts[Fg[I]] := MakeToolResultPart(ToolRes);
      FHook.FireHook(htPostToolUse, kHookKindToolResult,
        HookPayloadToolResult(ACalls[Fg[I]].Name, ToolRes));
    end;
  finally
    if GateHeld then
      Gate.Leave(scAgent, FgN);
    Team.Free;
  end;
end;

procedure ToolWaveWorkerProc(AData: Pointer);
begin
  PToolWaveSlot(AData)^.Runner.ExecuteWaveSlot(AData);
end;

function TTurnRunner.EnsureToolPool: IThreadPool;
var
  LReg: TPoolRegistry;
begin
  { 惰性建池：无并行 wave 的会话零线程成本；核心池按需起 worker。
    T3 建池单源：具名注册表（plcTurn），runner 地址作名后缀。
    注册表异常即返回 nil，RunParallelWave 退化为按批内序串行（fail-closed，
    不另开直建旁路）。 }
  if FToolPool = nil then
  begin
    LReg := TeamPoolRegistry;
    FToolPoolName := 'turn:wave:' + IntToStr(UInt64(PtrUInt(Self)));
    try
      FToolPool := LReg.RegisterPool(FToolPoolName, kSchedGlobalMaxRunning,
        plcTurn);
    except
      FToolPool := nil;
      FToolPoolName := '';
    end;
  end;
  Result := FToolPool;
end;

function TTurnRunner.BuildToolWaves(
  const ACalls: TToolCallArray): TToolWaveSpanArray;
var
  Ctx: TExecCtx;
  Items: array of TToolWaveItem;
  I: Integer;
  Spec: TToolSpec;
  Doc: IJsonDocument;
  InputVal: TJsonValue;
  LReg: TToolRegistry;
  RegErr: string;
begin
  Ctx := FToolCtx.AcquireExecCtx();
  SetLength(Items, Length(ACalls));
  LReg := RequireRegistry(RegErr);
  for I := 0 to High(ACalls) do
  begin
    { 未知工具/坏 spec 按不可并行处理：Prepare 会落具名错，分层只需保守。 }
    Items[I] := Default(TToolWaveItem);
    if (LReg <> nil) and LReg.RequireSpec(ACalls[I].Name, Spec, RegErr) then
    begin
      if TryJsonParse(string(ACalls[I].Input), Doc) and Assigned(Doc) then
        InputVal := Doc.Root
      else
      begin
        TryJsonParse('{}', Doc);
        InputVal := Doc.Root;
      end;
      Items[I] := ToolWaveItemOf(ACalls[I], Spec, InputVal, Ctx.LogicalRoot);
    end;
  end;
  Result := ToolWavePlan(Items, FTeam.SchedGate);
end;

{ T-22：单槽执行（worker 只写本槽；无 hook/事件/parts 提交）。
  通道/路径准入沿用 FileLaneAcquire 单源；并行 wave 已按通道配额分层，
  故窄槽直调 ExecInv——exec 进程预算只归 exec 通道，只读 file/net/meta
  不占进程槽（防止 8 路只读被 exec 4 帽误伤）。 }
procedure TTurnRunner.ExecuteWaveSlot(AData: Pointer);
var
  S: PToolWaveSlot;
  ExecInv: TExecToolInvoke;
  ExecSnap: TExecCtx;
  ToolSnap: TToolContext;
  LockRoot: string;
  ExecErr, RegErr: string;
  LReg: TToolRegistry;
  Doc: IJsonDocument;
  InputVal: TJsonValue;
  ToolRes: TToolResult;
  InvokeOk: Boolean;
  CancelTok: ICancellationToken;
begin
  S := PToolWaveSlot(AData);
  S^.Done := False;
  S^.Refused := False;
  S^.UseNarrow := False;
  S^.ExecEffMb := 0;
  CancelTok := S^.CancelTok;
  try
    if TryJsonParse(string(S^.Call.Input), Doc) and Assigned(Doc) then
      InputVal := Doc.Root
    else
    begin
      TryJsonParse('{}', Doc);
      InputVal := Doc.Root;
    end;
    LReg := RequireRegistry(RegErr);
    S^.UseNarrow := (LReg <> nil) and
      RequireToolExecInvoke(LReg, S^.Call.Name, ExecInv, ExecErr);
    if S^.UseNarrow then
    begin
      ExecSnap := FToolCtx.AcquireExecCtx();
      LockRoot := ExecSnap.LogicalRoot;
    end
    else
    begin
      ToolSnap := FToolCtx.AcquireToolCtx();
      LockRoot := ToolSnap.LogicalRoot;
    end;
    if not FileLaneAcquire(S^.Lane, S^.Call, S^.Spec, InputVal,
      FTeam.SchedGate, FTeam.PathLocks, CancelTok, nil, nil,
      S^.Part, S^.Channel, S^.Refusal, LockRoot) then
    begin
      S^.Refused := True;
      S^.WaitMs := S^.Lane.GateWaitMs;
      S^.Done := True;
      Exit;
    end;
    S^.WaitMs := S^.Lane.GateWaitMs;
    try
      ToolRes := Default(TToolResult);
      if S^.UseNarrow then
      begin
        ExecSnap.ToolName := S^.Call.Name;
        S^.ExecEffMb := SchedExecEffectiveMb(ExecSnap.ExecMemLimitMb);
        InvokeOk := ExecInv(ExecSnap, InputVal, ToolRes);
      end
      else
        InvokeOk := S^.Invoke(ToolSnap, InputVal, ToolRes);
      NormalizeInvokedToolResult(S^.Call.Id, InvokeOk, ToolRes);
      S^.ToolRes := ToolRes;
    finally
      FileLaneRelease(S^.Lane, FTeam.SchedGate, FTeam.PathLocks);
    end;
    S^.Done := True;
  except
    on E: Exception do
    begin
      { worker 异常不逃逸池线程：释放可能仍持有的 lane，落具名错槽。 }
      FileLaneRelease(S^.Lane, FTeam.SchedGate, FTeam.PathLocks);
      S^.ToolRes := MakeToolResultError(S^.Call.Id, esExecuting,
        kTurnWaveExceptionPrefix + E.Message);
      S^.Done := True;
    end;
  end;
end;

function TTurnRunner.RunParallelWave(const ACalls: TToolCallArray;
  const AWave: TToolWaveSpan; var AParts: TPartArray;
  var AHookStop: Boolean): Boolean;
var
  Slots: TToolWaveSlotArray;
  N, I, PreparedN: Integer;
  LOomMb: Int64;
  Spec: TToolSpec;
  Invoke: TToolInvoke;
  ToolRes: TToolResult;
  Pool: IThreadPool;
begin
  Result := True;
  N := AWave.Last - AWave.First + 1;
  if N <= 0 then
    Exit;
  SetLength(Slots, N);
  PreparedN := 0;
  for I := 0 to N - 1 do
  begin
    Slots[I].Runner := Self;
    Slots[I].Call := ACalls[AWave.First + I];
    if FSub.TurnCancel <> nil then
      Slots[I].CancelTok := FSub.TurnCancel.Token;
    if not PrepareToolCall(Slots[I].Call, Spec, Invoke,
      AParts[AWave.First + I], AHookStop) then
    begin
      if AHookStop then
      begin
        { 预钩整体停止：本 wave 尚未执行，整波取消（无执行副作用）；
          已准备槽的前置钩已按批内序发出。 }
        Result := False;
        Exit;
      end;
      Continue;
    end;
    Slots[I].Spec := Spec;
    Slots[I].Invoke := Invoke;
    Slots[I].Prepared := True;
    Inc(PreparedN);
  end;
  if PreparedN = 0 then
    Exit;
  FToolCtx.InjectToolContext;
  if PreparedN = 1 then
  begin
    for I := 0 to N - 1 do
      if Slots[I].Prepared then
      begin
        ExecuteWaveSlot(@Slots[I]);
        Break;
      end;
  end
  else
  begin
    Pool := EnsureToolPool;
    if Pool = nil then
    begin
      for I := 0 to N - 1 do
        if Slots[I].Prepared then
          ExecuteWaveSlot(@Slots[I]);
    end
    else
    begin
      for I := 0 to N - 1 do
        if Slots[I].Prepared then
          Pool.SubmitDirect(@Slots[I], @ToolWaveWorkerProc);
      Pool.WaitAll;
    end;
  end;
  { 结果/审计/hook 按批内序提交：worker 完成序不改变 events.jsonl 顺序。 }
  for I := 0 to N - 1 do
  begin
    if not Slots[I].Prepared then
      Continue;
    if Slots[I].Refused then
    begin
      { 拒绝态 part 由 FileLaneAcquire 落在槽内（与串行路径同源文面）；
        必须回填 AParts，否则 tool 消息缺该调用的结果。 }
      AParts[AWave.First + I] := Slots[I].Part;
      ToolRes := Slots[I].Part.ToolResult;
      FHook.FireHook(htPostToolUse, kHookKindToolResult,
        HookPayloadToolResult(Slots[I].Call.Name, ToolRes));
      AppendSchedShed(Slots[I].Channel, Slots[I].Refusal, Slots[I].WaitMs);
      Continue;
    end;
    if Slots[I].Done then
      ToolRes := Slots[I].ToolRes
    else
      ToolRes := MakeToolResultError(Slots[I].Call.Id, esExecuting,
        kTurnWaveMissingText);
    AppendSchedPeakIfAdvanced(Slots[I].Channel);
    if SchedOomShouldFire(ToolRes.Ok, ToolRes.Error, Slots[I].UseNarrow,
      Slots[I].ExecEffMb, LOomMb) then
      FHook.FireHook(htPostToolUse, kHookKindOomKilled,
        HookPayloadOomKilled(Slots[I].Call.Name, LOomMb, ToolRes.Error));
    TruncateToolResult(ToolRes);
    AParts[AWave.First + I] := MakeToolResultPart(ToolRes);
    FHook.FireHook(htPostToolUse, kHookKindToolResult,
      HookPayloadToolResult(Slots[I].Call.Name, ToolRes));
  end;
end;

procedure TTurnRunner.ExecuteBatch(const ACalls: TToolCallArray;
  out AParts: TPartArray; var AHookStop: Boolean);
var
  Waves: TToolWaveSpanArray;
  W, J: Integer;
  IjMsg: TMessage;
  ToolRes: TToolResult;
begin
  { 刀 6：纯 run_agent 批（>1）并行扇出；混合批保持串行（正确性优先）。
    前置判定逐条单源复用，混合批 blocked/schema 校验完整性不变。 }
  if AllRunAgentCalls(ACalls) then
  begin
    ExecuteAgentTeam(ACalls, AParts, AHookStop);
    Exit;
  end;
  SetLength(AParts, Length(ACalls));
  if Length(ACalls) = 0 then
    Exit;
  { T-22：能力驱动的批内拓扑分层。不可并行调用各自独占 wave，故默认
    （Parallel=False）批的 wave 逐条等价旧串行路径，语义逐字不变；
    只有只读且声明 Parallel 的调用才共享 wave 并行。 }
  Waves := BuildToolWaves(ACalls);
  for W := 0 to High(Waves) do
  begin
    { 刀 8：插话抢占——wave 边界取用并落盘；当前及剩余调用标记中断不再
      执行（调用方照常组 tool 消息 + 重推理，插话已在上下文中）。 }
    if FDrain.DrainInterject(IjMsg) then
    begin
      FCtx.Session.RecordMessage(IjMsg, 'runtime');
      for J := Waves[W].First to High(ACalls) do
      begin
        ToolRes := MakeToolResultError(ACalls[J].Id, esExecuting,
          kSteerInterjectInterrupted);
        TruncateToolResult(ToolRes);
        AParts[J] := MakeToolResultPart(ToolRes);
        FHook.FireHook(htPostToolUse, kHookKindToolResult,
          HookPayloadToolResult(ACalls[J].Name, ToolRes));
      end;
      Exit;
    end;
    if Waves[W].First = Waves[W].Last then
    begin
      if not RunOneToolCall(ACalls[Waves[W].First],
        AParts[Waves[W].First], AHookStop) then
        Break;
    end
    else if not RunParallelWave(ACalls, Waves[W], AParts, AHookStop) then
      Break;
    if AHookStop then
      Break;
  end;
end;

{ ═══ TTurnMachine：turn 编排的可挂起状态机 ═══════════════════════════════ }

{ 续跑任务：请求机器恢复完成 → 把 turn 机器交回 **turn 池**续跑。
  为什么回 turn 池而不是就地续跑：折叠后的「记账 + 工具执行」是长 CPU 段
  （工具可能跑外部命令数秒），必须待在那个**真实承载并发上限**的池里。若把它
  挪到别的池，C9 门量的 turn 池读数会「变好」而真实并发上限没变——那是拿指标
  当政绩。续跑面只做「折叠已就绪」这一小段交接。 }
procedure TurnMachineTask(AData: Pointer);
var
  M: TTurnMachine;
  Scope: IInterface;
begin
  M := TTurnMachine(AData);
  try
    { 续跑跑在**别的池线程**上，宿主侧的线程路由（hook 事件回连）必须重装，
      否则续跑段里的 tool hook 会路由到别的连接或直接丢。}
    { K74 活性契约也覆盖 scope factory/旧 enter 回调抛错，不能漏终态。
      guard 是本段局部变量，不能存机器字段（段可能在不同线程上续跑）。 }
    try
      Scope := M.EnterSegment(True);
      M.Drive;
    except
      on E: TObject do
        M.StopNow(CurrentExceptionMessage);
    end;
  finally
    try
      M.ReleaseOne;   { 先归还执行票，guard 仍可强持有宿主/runner }
    finally
      Scope := nil;  { 原线程恢复上下文，不再解引 M/runner/turn data }
    end;
  end;
end;

constructor TTurnMachine.Create(ARunner: TTurnRunner;
  const AUserMsg: TMessage; const APump: ILLMPumpSubmit;
  const ATurnPool: IThreadPool);
begin
  inherited Create;
  FRunner := ARunner;
  FSegment := ARunner.FSegment;
  FSegmentScope := ARunner.FSegmentScope;
  FSegmentOwner := ARunner.FSegmentOwner;
  FSegmentData := ARunner.FSegmentData;
  FUserMsg := AUserMsg;
  FTurnPool := ATurnPool;
  FPump := APump;
  FPhase := tmPrepare;
  FSite := isFirst;
  FFinished := False;
  FEarlyStop := False;
  FRefs := 1;              { owner 票：终态时由收尾钩子归还 }
  FRefMut := Mutex;
  FInfer := nil;
end;

destructor TTurnMachine.Destroy;
begin
  { 请求机器是引用计数的：这里归还**创建者**那一票。挂在流上的那些票由泵的
    续跑归还，与本析构无关——所以 turn 机器先没也不会连累在途的请求。}
  if FInfer <> nil then
    FInfer.ReleaseOne;
  FInfer := nil;
  inherited Destroy;
end;

procedure TTurnMachine.Retain;
begin
  FRefMut.Acquire;
  try
    Inc(FRefs);
  finally
    FRefMut.Release;
  end;
end;

procedure TTurnMachine.ReleaseOne;
var
  Last: Boolean;
begin
  FRefMut.Acquire;
  try
    Dec(FRefs);
    Last := FRefs <= 0;
  finally
    FRefMut.Release;
  end;
  if Last then
    Free;
end;

procedure TTurnMachine.SetDone(AProc: TProcDone; ACtx: Pointer);
begin
  FOnDone := AProc;
  FOnDoneCtx := ACtx;
end;

procedure TTurnMachine.SetJournalTurn(const ATurnId: string);
begin
  FJournalTurn := ATurnId;
  { R914：台账与 journal 同一 turn 标识；journal 缺席即台账 no-op。 }
  FLedgerTurn := ATurnId;
end;

{ H-E 反哺候选落位：关停期许可谓词装配面（默认 nil = 永许，行为零变；
  server 由 agent 侧 `StartTurnMachine` 入口装 `PumpSubmitAllowed` 回调）。 }
procedure TTurnRunner.SetAllowed(AFn: TTurnAllowedFn);
begin
  FAllowed := AFn;
end;

procedure TTurnRunner.SetBreakpoints(const R: TBreakpointRegistry);
begin
  FBreakpoints := R;
end;

procedure TTurnRunner.SetJournal(AJournal: TRunJournal);
begin
  FJournal := AJournal;
end;

{ T-32：turn 准入前落 intent。prompt 取纯文本 parts；会话消息数作为
  「崩溃后续跑前应丢弃的尾部消息」基线。任何 journal 异常都吞掉——
  journal 是恢复提示，永不挡 turn。 }
function TTurnRunner.BeginJournal(const AUserMessage: TMessage): string;
var
  Prompt: string;
  I: Integer;
begin
  Result := '';
  if FJournal = nil then
    Exit;
  Prompt := '';
  for I := 0 to High(AUserMessage.Parts) do
    if AUserMessage.Parts[I].Kind = pkText then
      Prompt := Prompt + AUserMessage.Parts[I].Text;
  try
    FJournal.BeginTurn(Prompt, FCtx.Session.MessageCount, Result);
  except
    Result := '';
  end;
end;

procedure TTurnRunner.FinishJournal(const ATurnId, AErr: string);
begin
  if (FJournal = nil) or (ATurnId = '') then
    Exit;
  try
    FJournal.FinishTurn(ATurnId, AErr);
  except
    { 终态落盘失败不改变 turn 结果；未收尾 intent 会在下次扫描出现。 }
  end;
end;

function TTurnMachine.EnterSegment(AResume: Boolean): IInterface;
begin
  Result := nil;
  if FSegmentScope <> nil then
    Result := FSegmentScope(FSegmentOwner, FSegmentData)
  else if AResume and (FSegment <> nil) then
    FSegment(FSegmentOwner, FSegmentData);
end;

function TTurnMachine.IsFinished: Boolean;
begin
  Result := FFinished;
end;

{ 终态收口，**整体幂等**：钩子恰一次、owner 票恰一次。
  幂等范围必须覆盖 owner 票而不只是钩子——驱动方的 except 兜底会在
  Drive 抛错后再调一次本过程，而 Drive 内部完全可能已经走到 DoFinish 收过
  尾（钩子抛错、续跑段后段出错都会这样）。只把 FOnDone 置 nil 的话，
  第二次进来照样 ReleaseOne，票数穿到 -1 → Free 两次 → TMutex.Destroy
  撞 BUSY（实测 C6 门测里必现的一条池任务异常）。 }
procedure TTurnMachine.StopNow(const AErr: string);
var
  P: TProcDone;
  C: Pointer;
  First: Boolean;
begin
  FRefMut.Acquire;
  try
    First := not FFinished;
    FFinished := True;
  finally
    FRefMut.Release;
  end;
  if not First then
    Exit;                        { 已终态：钩子与 owner 票都已发过 }
  { MC3：活动视图终态单点（含异常路径）；迟到 delta 由 Closed 拒绝。 }
  ActivityEndObserved(FRunner.FCtx.CancelPending);
  if AErr <> '' then
    FErr := AErr;
  { T-32：终态先入 journal（幂等；StopNow 的 First 守卫保证只落一次）。
    异常文本只决定 done/failed，不落全文。 }
  FRunner.FinishJournal(FJournalTurn, FErr);
  P := FOnDone;
  C := FOnDoneCtx;
  FOnDone := nil;
  if P <> nil then
    P(C);
  { 归还 owner 票（**在钩子之后**）：钩子是上层「读快照→入队→归还 gate→
    释放在飞」那一串，可能与本机器同线程同栈，机器此刻必须还活着。
    此刻仍有驱动方的执行票撑着，Drive 之后的那一票归还才会真正自毁。}
  ReleaseOne;
end;

{ 恢复完成跳板：请求机器折叠就绪 → 把 turn 机器交回 turn 池续跑。
  必须是**普通过程**（TProcDone 非 of object），故不挂在类里；同单元故可
  触其私有字段。 }
procedure TurnInferDoneTramp(AData: Pointer);
var
  M: TTurnMachine;
begin
  M := TTurnMachine(AData);
  { 同步路（FPump/FTurnPool 皆 nil）根本不会走到这里——无泵面即不挂起，
    也就没有「恢复完成」。留一道显式护栏：真出现无池可投时宁可这轮停在这里，
    也不要在线程池 worker 上空指针。 }
  if M.FTurnPool = nil then
    Exit;
  M.Retain;   { 交给 turn 池续跑任务的那一票 }
  M.FTurnPool.SubmitDirect(M, @TurnMachineTask);
end;

procedure TTurnMachine.SnapshotMsgs;
var
  S: TSession;
  I: Integer;
begin
  { 每个推理站点前重读会话消息（原 ReInfer 语义：steer/jobs 注入后重读） }
  S := FRunner.FCtx.Session;
  SetLength(FMsgArr, S.MessageCount);
  for I := 0 to S.MessageCount - 1 do
    FMsgArr[I] := S.GetMessage(I);
end;

procedure TTurnMachine.StepBody;
var
  Flow: TStepFlow;
begin
  repeat
    Flow := sfContinue;
    case FPhase of
      tmPrepare:    DoPrepare;
      tmInfer:      DoInfer(Flow);
      tmAfterInfer: DoAfterInfer;
      tmTools:      DoTools;
      tmDone:       DoFinish;
    end;
    { 终态由 FFinished 统一收口（StopNow 置位），不靠 case 的 else——
      else 只该兜「相号越界」，真终态仍要跑 DoFinish 的收尾三行。}
    if FFinished then
      Flow := sfHalt;
  until Flow <> sfContinue;
end;

procedure TTurnMachine.ActivityBeginObserved(const ATurnId: string);
var
  H: IActivityHost;
begin
  if (FRunner.FCtx <> nil) and
    (FRunner.FCtx.QueryInterface(IActivityHost, H) = 0) then
    H.ActivityBegin(ATurnId);
end;

procedure TTurnMachine.ActivityEndObserved(ACancelled: Boolean);
var
  H: IActivityHost;
begin
  if (FRunner.FCtx <> nil) and
    (FRunner.FCtx.QueryInterface(IActivityHost, H) = 0) then
    H.ActivityEnd(ACancelled);
end;

procedure TTurnMachine.DoPrepare;
begin
  FRunner.FCtx.StateMgr.NewTurnCancel;
  ActivityBeginObserved(FRunner.FCtx.Session.NextId('turn'));
  FRunner.FCtx.SetStateByEnum(1); // asPreparing
  FRunner.FBudget.BudgetMgr.ResetTurn;
  FRunner.FCtx.Session.RecordMessage(FUserMsg, 'runtime');
  { R911：确定性崩溃注入点（env 未设即零开销）。 }
  RunJournalCrashProbe('after_user');
  { 刀 7：上轮遗留的后台完成项先并入上下文（首轮推理即见） }
  if FRunner.FDrain.DrainJobs(FJobMsg) then
    FRunner.FCtx.Session.RecordMessage(FJobMsg, 'runtime');
  FRunner.FCtx.SetStateByEnum(2); // asInferring
  FRunner.BuildVisibleTools(FTools);
  FSite := isFirst;
  FPhase := tmInfer;
end;

procedure TTurnMachine.RecordCancelledPartial;
begin
  { R-B82：取消保留**已完成的文本** partial；但带 tool_use 的半截帧不落盘——
    工具调用没有对应结果，写进历史会让下一轮请求出现悬空调用。 }
  if (not FAsst.Cancelled) or (Length(FAsst.Parts) = 0) then
    Exit;
  if Length(CollectToolUses(FAsst)) > 0 then
    Exit;
  FRunner.FCtx.Session.RecordMessage(FAsst, 'runtime');
end;

procedure TTurnMachine.DoInfer(var AFlow: TStepFlow);
var
  Factory: IRequestMachineFactory;
begin
  AFlow := sfContinue;
  if FInfer = nil then
  begin
    SnapshotMsgs;
    { 可选能力面缺席 ⇒ 退回**同步**请求（判定同一份，只是本轮不挂起） }
    Factory := nil;
    if FRunner.FReq.QueryInterface(IRequestMachineFactory, Factory) <> 0 then
      Factory := nil;
    if Factory = nil then
    begin
      if not FRunner.FReq.RequestAndFoldResilient(FMsgArr, FTools, FAsst,
        FDeltas, FThinkMsList) then
      begin
        if FRunner.FCtx.CancelPending then
        begin
          RecordCancelledPartial;
          FRunner.FCtx.SetStateByEnum(8) // asCancelled
        end
        else
          FRunner.FCtx.SetStateByEnum(9); // asFailed
        FEarlyStop := True;
        FPhase := tmDone;
        Exit;
      end;
      FPhase := tmAfterInfer;
      Exit;
    end;
    FInfer := Factory.NewRequestMachine(FMsgArr, FTools);
    Factory := nil;
    FInfer.SetDoneHook(@TurnInferDoneTramp, Self);
    { 驱动：completion 有推送面且有泵面 ⇒ 在流上挂起（roSuspend），调用方可
      立刻归还执行线程；OnStreamEnd 回投 TurnInferDoneTramp 再续。
      **挂起必须回话 sfSuspend**，不能只 Exit：StepBody 的循环会立刻再转一圈
      回到本相，而那时 FInfer 非 nil、流还没折叠完，下面的 TakeResult 会把
      「还没跑完」当成「这轮推理失败」——turn 当场以 asFailed 收尾。实测症状
      很有迷惑性：turn 1ms 就完成、泵任务还在睡 400ms、工具调用全丢。 }
    if FInfer.Drive(FPump) = roSuspend then
    begin
      AFlow := sfSuspend;
      Exit;
    end;
  end;
  { 到这里只有两种来法：本轮同步跑完，或从挂起恢复后被重新驱动进来。
    FInfer 非 nil 即「本轮请求机器已折叠完毕」，直接取结果——**不重建**，
    否则会把已折好的结果丢掉。 }
  if not FInfer.TakeResult(FAsst, FDeltas, FThinkMsList) then
  begin
    if FRunner.FCtx.CancelPending then
    begin
      RecordCancelledPartial;
      FRunner.FCtx.SetStateByEnum(8);
    end
    else
      FRunner.FCtx.SetStateByEnum(9);
    FEarlyStop := True;
    FPhase := tmDone;
    Exit;
  end;
  FInfer.ReleaseOne;   { 本轮用毕：归还创建者票；下一个推理站点重建一台 }
  FInfer := nil;
  FPhase := tmAfterInfer;
end;

function InferSiteName(const ASite: TInferSite): string;
begin
  case ASite of
    isFirst: Result := 'first';
    isSteer: Result := 'steer';
    isJobs: Result := 'jobs';
    isRound: Result := 'round';
  else
    Result := 'unknown';
  end;
end;

procedure TTurnMachine.DoAfterInfer;
var
  S: TSession;
  I: Integer;
  LTruncated: Boolean;
begin
  S := FRunner.FCtx.Session;
  { R927：provider 内容过滤是终态失败，不是正常完成。必须在记录/执行前
    拦下——被过滤正文不得进入会话，也不得继续执行该响应里的工具调用。
    取消优先：已取消的轮次走既有 Cancelled 路径，不谎报内容过滤。 }
  if StreamDeltasContentFiltered(FDeltas) and
    (not FRunner.FCtx.CancelPending) then
  begin
    FRunner.FCtx.SetStateByEnum(9); // asFailed
    FEarlyStop := True;
    FPhase := tmDone;
    raise ERuntimeError.Create(TURN_CONTENT_FILTER_TEXT);
  end;
  { R929：长度截断且没有工具调用 = 文本答案被截断，不能静默当完成。
    codex 对 incomplete/max_output_tokens 发 stream error；grok 的
    LengthPolicy 默认对 text-only Length 判 Fail；opencode 续写两次后
    以 output-limit 失败。code888 选择立即具名失败；部分正文保留入会话
    （opencode 同形），空响应不留空 assistant。带完整工具调用的 Length
    仍按 grok CompleteToolCalls 语义继续执行；不完整工具调用由 R925
    合成为可重试工具错误。取消优先，不把已取消轮次谎报成截断。 }
  LTruncated := StreamDeltasTruncated(FDeltas) and
    (Length(CollectToolUses(FAsst)) = 0) and
    (not FRunner.FCtx.CancelPending);
  if (not LTruncated) or (Length(FAsst.Parts) > 0) then
  begin
    S.RecordMessage(FAsst, 'runtime');
    { R906 飞行记录器：本轮模型流随消息落盘（环形 16 条 / 单条 2 MiB）。
      观测面：任何失败都不得影响 turn；缺席时 replay 如实报 absent。
      PersistDir 空（stdio/无落盘会话）自动 no-op。 }
    try
      FlightRecRecord(S.PersistDir, FAsst.Id, InferSiteName(FSite),
        MessageToJSON(FAsst), FDeltas, FThinkMsList);
    except
      on E: TObject do
        ;
    end;
  end;
  RunJournalCrashProbe('after_assistant');
  if LTruncated then
  begin
    FRunner.FCtx.SetStateByEnum(9); // asFailed
    FEarlyStop := True;
    FPhase := tmDone;
    raise ERuntimeError.Create(TURN_TRUNCATED_TEXT);
  end;
  case FSite of
    isFirst:
      begin
        FRunner.FBudget.DeductBudget(FRunner.FBudget.WeightedTokens(FDeltas), 0);
        if FRunner.FCtx.CancelPending then
        begin
          FRunner.FCtx.SetStateByEnum(0); // asIdle
          FEarlyStop := True;
          FPhase := tmDone;
          Exit;
        end;
        FToolCalls := CollectToolUses(FAsst);
        FRound := 0;
      end;
    isSteer, isJobs:
      begin
        FToolCalls := CollectToolUses(FAsst);
        FRunner.FBudget.DeductBudget(FRunner.FBudget.WeightedTokens(FDeltas), 0);
        { BudgetHit ⇒ tmTools 的轮次条件判 false ⇒ 自然落到 tmDone，
          与原 `Break` 同构（原 Break 后仍会走末尾 flush 段） }
      end;
    isRound:
      begin
        FToolCalls := CollectToolUses(FAsst);
        FRunner.FBudget.DeductBudget(FRunner.FBudget.WeightedTokens(FDeltas), 0);
        if (FRound >= FRunner.FBudget.BudgetMgr.MaxToolRounds) and
          (Length(FToolCalls) > 0) then
        begin
          SetLength(FParts, Length(FToolCalls));
          for I := 0 to High(FToolCalls) do
            FParts[I] := MakeToolResultPart(
              MakeToolResultError(FToolCalls[I].Id, esExecuting,
                kTurnStepLimitPrefix +
                IntToStr(FRunner.FBudget.BudgetMgr.MaxToolRounds) + ' rounds'));
          FToolMsg := Default(TMessage);
          FToolMsg.Id := S.NextId('msg');
          FToolMsg.Role := mrTool;
          FToolMsg.Parts := FParts;
          S.RecordMessage(FToolMsg, 'runtime');
          SetLength(FToolCalls, 0);
          if not FRunner.FFin.FinishWithText(kTurnFinishedMaxSteps) then
          begin
            FEarlyStop := True;   { 原 `Exit`：不 flush、不走收尾态迁移 }
            FPhase := tmDone;
            Exit;
          end;
        end;
      end;
  end;
  FPhase := tmTools;
end;

{ R914：执行前逐条落 intent（fsync 硬门）。任一条失败即整批不执行——
  拒 codex「persist 失败仅 error! 不阻断」的 best-effort 纪律。 }
function TTurnMachine.LedgerIntentBatch(const ACalls: TToolCallArray): Boolean;
var
  I: Integer;
  S: TSession;
begin
  Result := True;
  FLedgerBatchActive := False;
  FLedgerCalls := nil;
  if (FLedgerTurn = '') or (Length(ACalls) = 0) then
    Exit;
  S := FRunner.FCtx.Session;
  if (S = nil) or (S.PersistDir = '') then
    Exit;   { stdio / 无落盘会话：台账 no-op，零行为变化 }
  { R915：seq 是台账文件级（会话级）连续值，不是 turn 局部。新
    TTurnMachine 实例必须从文件当前最大 seq 续写；否则跨 turn 会把整个
    新 turn 判成 BadSeq，健康会话假红（真机复现：两 turn 各 1..20 →
    damage=20）。 }
  FLedgerSeq := ToolLedgerMaxSeq(S.Id, S.PersistDir);
  SetLength(FLedgerCalls, Length(ACalls));
  for I := 0 to High(ACalls) do
    FLedgerCalls[I] := ACalls[I];
  for I := 0 to High(FLedgerCalls) do
  begin
    Inc(FLedgerSeq);
    if not ToolLedgerIntent(S.PersistDir, S.Id, FLedgerTurn,
      FLedgerCalls[I].Id, FLedgerCalls[I].Name,
      string(FLedgerCalls[I].Input), FLedgerSeq) then
    begin
      Result := False;
      FLedgerCalls := nil;
      Exit;
    end;
  end;
  FLedgerBatchActive := True;
  { R914：确定性崩溃注入——intent 已 fsync、工具尚未 dispatch 的最窄窗口。
    env 未设即零开销（RunJournalCrashProbe 单次 GetEnv + 比较）。 }
  RunJournalCrashProbe('tool_inflight');
end;

{ R914：工具结果已进事件轨后，按同批次 id 逐条落 commit。
  落盘失败不影响 turn（结果已在真源），但会留下 in-flight 项由体检报出。 }
procedure TTurnMachine.LedgerCommitBatch(const AParts: TPartArray);
var
  I: Integer;
  S: TSession;
  State: string;
begin
  if (not FLedgerBatchActive) or (FLedgerTurn = '') then
    Exit;
  FLedgerBatchActive := False;
  S := FRunner.FCtx.Session;
  if (S = nil) or (S.PersistDir = '') then
    Exit;
  for I := 0 to High(FLedgerCalls) do
  begin
    Inc(FLedgerSeq);
    if (I <= High(AParts)) and (AParts[I].Kind = pkToolResult) and
      AParts[I].ToolResult.Ok then
      State := 'ok'
    else
      State := 'failed';
    ToolLedgerCommit(S.PersistDir, S.Id, FLedgerTurn,
      FLedgerCalls[I].Id, State, FLedgerSeq);
  end;
  FLedgerCalls := nil;
end;

procedure TTurnMachine.DoTools;
var
  LedgerOk: Boolean;
  LedgerRes: TToolResult;
  J: Integer;
begin
  { 轮次条件（tmTools 兼作循环头）：ToolCalls 非空 ∧ 未超轮数 ∧ 预算未命中 }
  if (Length(FToolCalls) = 0) or
    (FRound >= FRunner.FBudget.BudgetMgr.MaxToolRounds) or
    FRunner.FBudget.BudgetMgr.BudgetHit then
  begin
    FPhase := tmDone;
    Exit;
  end;
  if FRunner.FCtx.CancelPending then
  begin
    FRunner.FCtx.SetStateByEnum(0); // asIdle
    FEarlyStop := True;
    FPhase := tmDone;
    Exit;
  end;
  { Wave 2 刀 5: steer 取用——到轮次边界即并入上下文并重推理（回轮首） }
  FSteerDrained := FRunner.FDrain.DrainSteer(FSteerMsg);
  if FSteerDrained then
  begin
    FRunner.FCtx.SetStateByEnum(2); // asInferring
    FSite := isSteer;
    FPhase := tmInfer;
    Exit;
  end;
  { 刀 7：后台完成项取用——并入上下文并重推理（与 steer 同语义） }
  FJobsDrained := FRunner.FDrain.DrainJobs(FJobMsg);
  if FJobsDrained then
  begin
    FRunner.FCtx.SetStateByEnum(2); // asInferring
    FSite := isJobs;
    FPhase := tmInfer;
    Exit;
  end;
  if FRunner.FBudget.BudgetMgr.IsExhausted then
  begin
    FPhase := tmDone;
    Exit;
  end;
  if (FRunner.FBudget.BudgetMgr.DoomThreshold > 0) and
    (not FRunner.FFin.AskIfDoomLoop(FToolCalls)) then
  begin
    FPhase := tmDone;
    Exit;
  end;
  FRunner.FCtx.SetStateByEnum(3); // asToolPending
  { R914：intent 先 fsync 落盘，失败即**整批不 dispatch**（fail-closed）。
    拒 codex「persist 失败不阻断」与 opencode「running→aborted 让模型续跑」。 }
  LedgerOk := LedgerIntentBatch(FToolCalls);
  if not LedgerOk then
  begin
    SetLength(FParts, Length(FToolCalls));
    for J := 0 to High(FToolCalls) do
    begin
      LedgerRes := MakeToolResultError(FToolCalls[J].Id, esExecuting,
        'tool ledger intent fsync failed; batch refused (R914)');
      FParts[J] := MakeToolResultPart(LedgerRes);
    end;
    FToolMsg := Default(TMessage);
    FToolMsg.Id := FRunner.FCtx.Session.NextId('msg');
    FToolMsg.Role := mrTool;
    FToolMsg.Parts := FParts;
    FRunner.FCtx.Session.RecordMessage(FToolMsg, 'runtime');
    FPhase := tmDone;
    Exit;
  end;
  FHookStop := False;
  FRunner.ExecuteBatch(FToolCalls, FParts, FHookStop);
  if FHookStop then
  begin
    { hook 中止：工具结果未进事件轨，但本批 intent 已落盘——保持
      in-flight 未决（不谎报已提交），由体检显式报出待人工对账。 }
    FPhase := tmDone;
    Exit;
  end;
  FRunner.FCtx.SetStateByEnum(6); // asObserving
  FToolMsg := Default(TMessage);
  FToolMsg.Id := FRunner.FCtx.Session.NextId('msg');
  FToolMsg.Role := mrTool;
  FToolMsg.Parts := FParts;
  FRunner.FCtx.Session.RecordMessage(FToolMsg, 'runtime');
  { R914：结果进事件轨后才落 commit（此时副作用已发生、结果可判定）。 }
  LedgerCommitBatch(FParts);
  { R148：commit 已 fsync、turn 尚未收尾——证明台账能区分「已提交」与
    「未决」，而不只是能报 in-flight。 }
  RunJournalCrashProbe('tool_committed');
  FRunner.FBudget.DeductBudget(0, Length(FToolCalls));
  if FRunner.FBudget.BudgetMgr.IsExhausted then
  begin
    FPhase := tmDone;
    Exit;
  end;
  Inc(FRound);
  FRunner.FCtx.SetStateByEnum(2); // asInferring
  FSite := isRound;
  FPhase := tmInfer;
end;

procedure TTurnMachine.DoFinish;
begin
  { 只有「走出循环的正常收尾」才 flush + 收尾态迁移；各处提前 Exit
    （取消/失败/step limit 早退）置 FEarlyStop，与原 Run 的 Exit 同语义。 }
  if not FEarlyStop then
  begin
    if FRunner.FCtx.Session.PersistEnabled then
      FRunner.FCtx.Session.FlushPersist;
    FRunner.FCtx.SetStateByEnum(7); // asCompleting
    FRunner.FCtx.SetStateByEnum(0); // asIdle
  end;
  { R911：事件已 FlushPersist、journal 终态尚未写——最窄的「数据齐但
    恢复提示未收尾」窗口。 }
  RunJournalCrashProbe('before_done');
  StopNow;
end;

function TTurnMachine.Drive: Boolean;
begin
  StepBody;
  Result := FFinished;
end;

{ ═══ TTurnRunner ════════════════════════════════════════════════════════ }

{ 同步驱动：起机器（无泵面 ⇒ rqStream 永不挂起）跑到终态。
  语义与 K74 之前逐字一致；turn 编排只有这一份实现。 }
procedure TTurnRunner.Run(const AUserMessage: TMessage);
var
  M: TTurnMachine;
  Scope: IInterface;
begin
  M := TTurnMachine.Create(Self, AUserMessage, nil, nil);
  M.SetJournalTurn(BeginJournal(AUserMessage));
  try
    M.Retain;      { 执行票：保证 Drive 期间机器不被收尾钩子带走 }
    { 异常照样往上抛（同步路的错误语义：调用方负责把它变成错误响应），
      但**先**触发一次终态收尾——不然后面那条异常会把 owner 票永久悬着，
      机器泄漏。 }
    try
      Scope := M.EnterSegment(False);
      M.Drive;
    except
      on E: TObject do
      begin
        M.StopNow(CurrentExceptionMessage);
        raise;
      end;
    end;
  finally
    try
      M.ReleaseOne;  { 归还执行票（owner 票已由收尾钩子归还） }
    finally
      Scope := nil;
    end;
  end;
end;

{ 异步驱动：带泵面起机器，**先挂收尾钩子再跑首段**。次序要紧——机器可能
  在首段就跑完（无推送面或同步完成），钩子若晚一步挂上，终态就没人接了。}
function TTurnRunner.RunMachine(const AUserMessage: TMessage;
  const APump: ILLMPumpSubmit; const ATurnPool: IThreadPool;
  AOnDone: TProcDone; AOnDoneCtx: Pointer): TTurnMachine;
var
  Scope: IInterface;
begin
  if APump = nil then
    Exit(nil);
  { H-E 反哺候选落位：关停期许可谓词在此问（与 server 的
    `StartTurnMachine` 入口同阈值，见 §3.37 的拒动注记）。nil = 永许，
    不过即 nil（调用方走既有同步回落，机器不建、无票据可泄）。
    注意：此处故意**不用** `FAllowed()` 的 `not` 反转之外的任何语义——
    恒 False 谓词必须返 nil（门测 `turn allowed gate surface` 钉住；
    若改成恒 True 即放行，该用例首断言转红）。 }
  if (FAllowed <> nil) and not FAllowed() then
    Exit(nil);
  Result := TTurnMachine.Create(Self, AUserMessage, APump, ATurnPool);
  Result.SetJournalTurn(BeginJournal(AUserMessage));
  Result.SetDone(AOnDone, AOnDoneCtx);
  Result.Retain;   { 执行票：首段跑完归还（挂起）或转交续跑任务 }
  { 首段异常**不**上抛：钩子已挂上，上抛会让调用方（agent）再自兜一条错误
    响应，与钩子那条撞成双响应。改为就地收场——钩子照常触发，机器照常终态。
    错误文本留在 LastError。}
  try
    try
      Scope := Result.EnterSegment(False);
      Result.Drive;
    except
      on E: TObject do
        Result.StopNow(CurrentExceptionMessage);
    end;
  finally
    try
      Result.ReleaseOne;
    finally
      Scope := nil;
    end;
  end;
end;

procedure TTurnRunner.SetSegment(AProc: TProcSegment; AOwner, AData: Pointer);
begin
  FSegment := AProc;
  FSegmentScope := nil;
  FSegmentOwner := AOwner;
  FSegmentData := AData;
end;

procedure TTurnRunner.SetSegmentScope(AFactory: TProcSegmentScope;
  AOwner, AData: Pointer);
begin
  FSegmentScope := AFactory;
  FSegment := nil;
  FSegmentOwner := AOwner;
  FSegmentData := AData;
end;
end.
