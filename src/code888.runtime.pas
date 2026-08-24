unit code888.runtime;
{**
 * runtime FSM + BindSession + RunTurn（D21）。
 * 主路径：Provider → StreamDelta → protocol.FoldStreamDeltas → Session。
 * 禁止 uses FPC SysUtils。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.time,
  nextpas.core.thread,
  nextpas.core.process.sandbox,
  nextpas.core.fs,
  nextpas.core.git,
  nextpas.core.text.conv,
  code888.protocol,
  code888.session,
  code888.provider,
  code888.tools,
  code888.hooks,
  code888.config,
  code888.workspace.permission;

type
  TAgentState = (
    asIdle,
    asPreparing,
    asInferring,
    asToolPending,
    asAuthorizing,
    asExecuting,
    asObserving,
    asCompleting,
    asCancelled,
    asFailed,
    asPausedWorkspace
  );

  { D29: Exec OS 沙箱档位（config 键 tools.sandbox；缺省 none=不包装） }
  TSandboxMode = (
    sbmNone,
    sbmBwrap
  );

  ERuntimeError = class(ECore);

  TMessages = array of TMessage;

  { M8 S16: assistant 流式观察者——每个 delta 按到达顺序回调 }
  TAssistantStreamCallback = procedure(const ADelta: TStreamDelta);
  { K71：整轮重试前通知（呈现层清直播尾） }
  TRuntimeRestartCallback = procedure;
  { K72：子代理弹性封装三态——soOk=AAsst 有效；soAbort=取消或瞬态
    （transport 异常/流中断）预算尽（AErr 带因，工具失败出口）；
    soFoldError=确定性 Fold 失败不重试（AErr 带因，tool_result 错误出口，
    主 turn 继续——S32 既有语义保持） }
  TSubagentOutcome = (soOk, soAbort, soFoldError);

  { M8 ①: 输入队列项——admit 只入队落轨，promote 才对模型可见 }
  TQueuedInput = record
    QueueId: string;
    Text: string;
    Msg: TMessage;
    IsMessage: Boolean;
  end;

  { M8 ④: 子代理句柄——值语义（不持 session/provider 引用 = 弱注册表） }
  TSubagentState = (ssRunning, ssDone, ssFailed, ssCancelled);
  TSubagentHandle = record
    Id: string;
    Prompt: string;
    State: TSubagentState;
    CreatedTs: string;
    DoneTs: string;
    Output: string;
    Ok: Boolean;
  end;

const
  { M8 S15: 压缩摘要指令（固定内联，非外部 prompt 文件） }
  CCompactionPrompt =
    'Summarize the conversation so far. Keep the user goal, decisions, ' +
    'discovered facts, and pending work. Omit verbose tool output unless ' +
    'still needed for the current task.';
  { D-Deep8（刀 43）: -C 目标仓库状态 memo 缓存上限（有界内存；满淘汰最旧） }
  kGitCfgCacheCap = 16;

type

  TRuntime = class
  private
    FSession: TSession;
    FProvider: TLLMProvider;
    FState: TAgentState;
    FOwnsSession: Boolean;
    FTools: array of TToolSpec;
    FPermCtx: TPermissionContext;
    FToolCtx: TToolContext;
    { D-Deep8（刀 43）: -C 目标仓库配置状态 memo 缓存（词法 CTarget → 状态；
      上限 kGitCfgCacheCap，满则淘汰最旧——按命令填充决策上下文前查/补） }
    FGitCfgCache: TGitTargetStatusArray;
    { S12: Exec 工具单次超时（ms；0=core 默认；ApplyConfig 读 tools.exec_timeout_ms） }
    FExecTimeoutMs: Int64;
    { D29: Exec 沙箱档位 + 可写挂载（ApplyConfig 读 tools.sandbox / tools.sandbox_writable；
      档位 bwrap 时注入 FToolCtx.Sandbox；不可用由 cli 层 fail-closed 前置拦截） }
    FSandboxMode: TSandboxMode;
    FSandboxWritable: TStringArray;
    FMaxToolRounds: Integer;
    FApprovalStore: TApprovalStore;
    FConfirmCallback: TConfirmCallback;
    FBudgetHit: Boolean;
    { M8 ②: 预算低余量警告阈值（0=关）；剩余 ≤ 阈值发 budget_warning（每 turn 一次） }
    FBudgetWarnThreshold: Int64;
    FBudgetWarned: Boolean;
    { M8 S14: Provider 有界重试策略 }
    FProviderMaxRetries: Integer;
    { M8 ③: doom-loop 检测——同 tool+input 连续重复达阈值 → S10 问询（0=关） }
    FDoomLoopThreshold: Integer;
    FDoomLastKey: string;
    FDoomCount: Integer;
    FProviderRetryInitialDelayMs: Int64;
    FProviderRetryMaxDelayMs: Int64;
    { M8 S14: 本 turn 取消源——重试退避等待可被 Cancel 打断 }
    FTurnCancel: ICancellationSource;
    { M8 S14: cancelled 事件是否已落盘（每 turn 重置；turn 任务自身线程落盘一次） }
    FCancelEventRecorded: Boolean;
    { M8 S15: 本 turn 上下文压缩预算（0=禁用） }
    FCompactionBudget: Integer;
    { M8 S16: assistant 流观察者；nil=不观察 }
    FStreamObserver: TAssistantStreamCallback;
    { K71：整轮重试前通知呈现层清直播尾（半截草稿绝不静默定稿、
      也绝不重复上屏）；nil=不通知 }
    FTurnRestartCallback: TRuntimeRestartCallback;
    { M8 ①: 输入队列（FIFO）——admit→promote 双阶段；Cancel 保留队列 }
    FInputQueue: array of TQueuedInput;
    { M8 ④: 子代理控制面注册表（会话生命周期累计；值语义无引用） }
    FSubagents: array of TSubagentHandle;
    { M10 S2: hooks 注册表；nil=不触发（默认） }
    FHookRegistry: THookRegistry;
    FHookSeq: Integer;
    { per-tool 上下文注入单点：Exec 超时 + 沙箱档位（未来 per-tool 配置只改此处） }
    procedure InjectToolContextPerTool;
    { M10 S2/S4: 触发点统一入口；nil 注册表时 no-op；返回门档聚合裁决 }
    function FireHook(AType: THookType; const AKind, APayload: string): THookFireResult;
    function MakeToolUseHookPayload(const AName, AInput: string): string;
    function MakeToolResultHookPayload(const AName: string;
      const ARes: TToolResult): string;
    { M8 S15: 从 session 组装消息；主路径与压缩重试共用 }
    function BuildMessages: TMessages;
    { M8 S15: 摘要调用 + 记录 mrSystem + 截断历史；失败返回 False }
    function CompactionSucceed: Boolean;
    procedure SetState(const NewState: TAgentState);
    procedure RequireBound;
    procedure AppendStateEvent;
    { M8 S11: 扣减预算；EBudgetExhausted 视为预算耗尽不抛（由 BudgetIsExhausted 检） }
    procedure DeductBudget(ATokens, ATools: Int64);
    { M8 ②: 从本推理 deltas 提取加权 token 数（output×4 + input×1；无 usage 则 0） }
    function WeightedTokens(const ADeltas: specialize TArray<TStreamDelta>): Int64;
    { M8 ③: 落 turn_finished 事件（reason=max_steps|doom_loop） }
    procedure AppendTurnFinishedEvent(const AReason: string);
    { M8 ③: max-steps 纯文本收尾——追加收尾指令 + 最后一次无工具推理；False=取消 }
    function FinishWithText(const AReason: string): Boolean;
    { M8 ③: doom-loop 检测/问询——True=继续；False=已落 turn_finished 终止 }
    function AskIfDoomLoop(const ToolCalls: TToolCallArray): Boolean;
    { M8 ④: 子代理句柄登记（开始追加 ssRunning 条目并返回索引） }
    function RegisterSubagentStart(const ACall: TToolCall; const ATs: string): Integer;
    { M8 ④: 子代理句柄终态更新（cancelled/done/failed + 输出/耗时） }
    procedure RegisterSubagentEnd(AIndex: Integer; const AOutput: string;
      AOk, ACancelled: Boolean);
    { M8 S12: 写一条带 reason 的 session_state Failed Event }
    procedure AppendFailEvent(const AReason: string);
    { D-Deep8（刀 43）: -C 目标仓库配置状态（memo 缓存查/补；有 IO） }
    function GitTargetStatusFor(const ALexical: string): TGitConfigStatus;
    { M8 S14: cancelled 事件落盘一次（turn 任务自身线程调用——规避跨线程磁盘写）。
      True = 本 turn 已被取消（FState=asCancelled），调用方应 Exit。 }
    function CancelPending: Boolean;
    { M8 S14: 只重试瞬态错误（rate_limited / transport） }
    function ProviderErrorRetryable(const E: ELLMError): Boolean;
    { K71：指数退避段（无 Retry-After 时）；ProviderRetryDelayMs 与
      流中断重试共用单源 }
    function BackoffMsForAttempt(AAttempt: Integer): Int64;
    { M8 S14: 写一条带重试元数据的 session_state Inferring Event（JsonBuilder，不拼串） }
    procedure AppendRetryEvent(const E: ELLMError; AAttempt, AMax: Integer;
      ADelayMs: Int64);
    { K71：流中断整轮重试事件（与 AppendRetryEvent 同格式；无 ELLMError 可挂） }
    procedure AppendStreamRetryEvent(const AReason: string;
      AAttempt, AMax: Integer; ADelayMs: Int64);
    { M8 S14: 统一推理请求：有界重试 + 失败转 Failed；False=取消停止。
      K73：AThinkMsList = 逐思考窗口墙钟 ms（无窗口 = nil） }
    function RequestCompletion(const AMessages: array of TMessage;
      const ATools: array of TToolSpec;
      out ADeltas: specialize TArray<TStreamDelta>;
      out AThinkMsList: TInt64Array): Boolean;
    { K71：Request → Fold 弹性封装——头后传输中断（transport_error 流指纹）
      清直播尾草稿后有界整轮重发（codex 整轮重试锚），确定性错误/预算尽
      照旧 Failed+raise。True=Asst 有效；False=取消（调用方收尾退出）；
      异常=最终失败。K70 是 provider 层头前静默恢复，本方法是 runtime 层
      头后可见重启——两层防线互补，语义边界见各注释 }
    function RequestAndFoldResilient(const AMessages: array of TMessage;
      const ATools: array of TToolSpec;
      out AAsst: TMessage;
      out ADeltas: specialize TArray<TStreamDelta>;
      out AThinkMsList: TInt64Array): Boolean;
    { K72：子代理版弹性封装（SubagentCompletion → Fold）——流中断
      （transport_error 指纹）预算内整轮重发，事件/退避/重启回调与主路径
      同源；出口三态见 TSubagentOutcome。soAbort 对应既有 SubagentCompletion
      False 语义（取消/瞬态耗尽），soFoldError 保持 S32「确定性 Fold 失败
      转 tool_result 错误串、主 turn 继续」语义 }
    function SubagentResilient(const AMessages: array of TMessage;
      const ATools: array of TToolSpec;
      out AAsst: TMessage;
      out ADeltas: specialize TArray<TStreamDelta>;
      out AThinkMsList: TInt64Array; out AErr: string): TSubagentOutcome;
    { S32: subagent 专用 completion——无压缩、失败不落 session 状态；
      错误转字符串由 run_agent tool_result 承载；False=取消 }
    function SubagentCompletion(const AMessages: array of TMessage;
      const ATools: array of TToolSpec;
      out ADeltas: specialize TArray<TStreamDelta>;
      out AErr: string; out AThinkMsList: TInt64Array): Boolean;
    { S32: 执行子代理（独立消息上下文 + 工具循环）；
      AOut=结果文本/错误信息；AOk=任务结果；函数值 False=取消 }
    function RunSubagentText(const AInput: string;
      out AOut: string; out AOk: Boolean): Boolean;
    { M8 ①: 对给定 user message 跑一轮（promote 后的执行核心） }
    procedure RunOneTurn(const UserMessage: TMessage);
    function StateName(const S: TAgentState): string;
    function NowTs: string;
  public
    constructor Create;
    destructor Destroy; override;

    procedure BindSession(ASession: TSession; AOwnsSession: Boolean = False);
    function CurrentSessionId: string;
    procedure SetProvider(const AProvider: TLLMProvider);
    { S tools 注入：M7 tools Phase 3 注册表注入 runtime }
    procedure SetTools(const ATools: array of TToolSpec);
    { K73：拉取+回调+收集（public 供门测直测；主路径内部消费）。
      AThinkMsList = 逐思考窗口墙钟 ms }
    procedure DrainCompletionObserved(const Comp: ILLMCompletion;
      out ADeltas: specialize TArray<TStreamDelta>;
      out AThinkMsList: TInt64Array);
    { S3 工具执行闭环：权限裁决上下文 + 工具执行上下文 }
    procedure SetPermissionContext(const ACtx: TPermissionContext);
    procedure SetToolContext(const ACtx: TToolContext);
    { D-Deep8（刀 43）: 逐命令权限裁决上下文——FPermCtx 基线 + CallInput；
      git 命令带 -C 目标时用目标仓库配置状态填充 GitTargetStatuses（memo 缓存，
      有 IO；permission 保持纯）。主循环与子代理循环共用单点。 }
    function PrepareDecisionContext(const ASpec: TToolSpec;
      const AInput: string): TPermissionContext;
    { M7×D19 刀 5：逻辑根装配——统一设权限/工具上下文根（exec cwd + 根内
      路径校验）。恢复语义 = TWorkspace.Root（托管树绑定→托管树）；
      analyze/新建 = 会话根。EnablePhase3Tools 后调用覆盖默认空根。 }
    procedure SetLogicalRoot(const ARoot: string);
    { M7×D19 刀 5：当前工具逻辑根（可观测/测试/诊断） }
    property ToolLogicalRoot: string read FToolCtx.LogicalRoot;
    { M7×D19 刀 6：逻辑根 canonical 基准（realpath 填充；空=纯 lexical
      退化。符号链接双拼写防护的可观测/测试/诊断） }
    property PermissionCanonicalRoot: string read FPermCtx.CanonicalRoot;
    { 刀 42：环境仓库配置扫描结果（可观测/测试/诊断；SetPermissionContext 未显式
      指定时由 hook 对会话根扫描填充 gcsClean/gcsRisky）}
    property PermissionGitConfigStatus: TGitConfigStatus read FPermCtx.GitConfigStatus;
    { M7×D19 刀 7：显式 Exec 沙箱档位注入（显式身份旗标 --sandbox 覆写
      ApplyConfig 的 config 值；InjectToolContextPerTool 消费，保证「显式
      声明 = 真实装配」） }
    procedure SetSandboxMode(const AMode: TSandboxMode);
    procedure SetMaxToolRounds(AMax: Integer);
    { M8 S11: Turn 预算限额（转发 session；0=无限） }
    procedure SetBudgetLimits(ATokensLimit, AToolsLimit: Int64);
    { M8 ②: 低余量警告阈值（加权后 remaining ≤ 阈值 → budget_warning 事件，每 turn 一次；0=关） }
    procedure SetBudgetWarnThreshold(AThreshold: Int64);
    { M8 ③: doom-loop 阈值（同一 tool+input 连续重复次数；0=关）。达阈值复用 S10 问询（继续/终止） }
    procedure SetDoomLoopThreshold(AThreshold: Integer);
    { M8 S14: Provider 有界重试策略；0=不重试（默认 2 次 / 2s 起 / 30s 顶） }
    procedure SetProviderRetryPolicy(AMaxRetries: Integer;
      AInitialDelayMs: Int64 = 2000; AMaxDelayMs: Int64 = 30000);
    { M8 S14: 延迟 = RetryAfterMs（≥0 时）或 initial*2^(attempt-1)，cap max。
      K75：提示统一经 LLMClampRetryHintMs 钳到共享帽（>10s 钳到 10s——防
      服务端长窗静默冻结）；提升 public 供门测直测（K73 先例） }
    function ProviderRetryDelayMs(const E: ELLMError; AAttempt: Integer): Int64;
    { M8 S15: 每 turn 上下文压缩预算；0=禁用（默认 1） }
    procedure SetCompactionBudget(AMax: Integer);
    { M8 S16: 设置 assistant 流观察者（nil=关闭） }
    procedure SetAssistantStreamCallback(ACallback: TAssistantStreamCallback);
    { K71：整轮重试前回调（呈现层清直播尾草稿）；nil=不通知。
      与 SetAssistantStreamCallback 同线程语义（turn 线程内全局过程） }
    procedure SetTurnRestartCallback(ACallback: TRuntimeRestartCallback);
    { M10 S2: 注入 hooks 注册表（不 owns；nil=关闭全部触发点） }
    procedure SetHookRegistry(AHooks: THookRegistry);
    { M8/M9: 从 TOML 配置应用编排 setter；缺失键不改（保持 setter 默认） }
    procedure ApplyConfig(const ACfg: TConfig);
    { M13 装配一致性：工具装配合成——RegisterPhase3Tools + SetTools(ListToolSpecs)
      + SetPermissionContext(ACtx) 单点；cli/TUI 装配入口共用（TUI 此前漏接） }
    procedure EnablePhase3Tools(const ACtx: TPermissionContext);
    { S10: 审批存储 + 确认回调 }
    procedure SetApprovalStore(const AStore: TApprovalStore);
    procedure SetConfirmCallback(ACallback: TConfirmCallback);
    function GetApprovalStore: TApprovalStore;
    { D19：Turn 中 AppendEvent 真写盘；Home 临时目录可测 }
    procedure EnableSessionPersist(const AHome, AWorkspaceKey: string);

    procedure RunTurnText(const UserText: string);
    procedure RunTurnMessage(const UserMessage: TMessage);
    { M8 ①: 输入队列（admit→promote 双阶段） }
    function PendingQueueCount: Integer;
    function AdmitTurnText(const UserText: string): string;
    function AdmitTurnMessage(const UserMessage: TMessage): string;
    function RunNextQueued: Boolean;
    procedure RestoreQueuedInputs;
    { M8 ④: 子代理控制面——句柄查询（TUI 面板/观测用；值拷贝） }
    function SubagentCount: Integer;
    function GetSubagent(AIndex: Integer): TSubagentHandle;
    procedure ResetSubagents;
    procedure Cancel;
    { M8 S14: 线程安全取消请求（server 异步 cancel 用）；见私有 RequestCancel }
    procedure RequestCancel;
    function GetState: TSessionSnapshot;
    function AgentState: TAgentState;
  end;

function AgentStateToStr(const S: TAgentState): string;

{ M13 装配一致性：默认权限上下文工厂——默认基线 + profile 档位 + config 白名单键
  （tools.exec_allowlist / tools.net_allowed_domains）；纯数据无 IO，cli/TUI 装配共用。
  --allow/--deny 覆写是 cli 旗标概念，由 cli BuildAnalyzePermissionContext 叠加。 }
function BuildDefaultPermissionContext(const AProfile: TPermissionProfile;
  const ACfg: TConfig): TPermissionContext;
{ M13/D-Deep7: config `permission.profile` 键 → 档位（nil → ppUnspecified；
  坏值 → ppReadOnly fail-closed，兜底在 permission.ParsePermissionProfile）。
  cli/TUI 装配共用同一提取点；cli 先行 schema 校验（坏值退出码 3）。 }
function PermissionProfileFromConfig(const ACfg: TConfig): TPermissionProfile;

{ D29: config 值 → 档位（'bwrap'→sbmBwrap；空/未知 → sbmNone fail-closed 到最保守）。
  字符串字面量唯一入口——cli schema enum 与 ApplyConfig 均经此/反向函数，
  新增档位只改此处。 }
function ParseSandboxMode(const AValue: string): TSandboxMode;
{ D29: 档位 → config 值（ParseSandboxMode 反向；cli schema enum 构建用） }
function SandboxModeToStr(const AMode: TSandboxMode): string;

{ D-Deep8（刀 42，2026-08-20）：环境仓库配置执行风险扫描——锚 grok
  local_repo_config_has_exec_risk（libgit2 发现 + repo config include 解析合并视图
  + 条目风险谓词）+ codex #39524。有 IO（permission 保持纯函数）：
  - 非 git 目录（发现未命中）→ gcsClean（grok：无仓无风险）
  - 发现/打开/读取失败 → gcsRisky（fail-closed）
  - 任一条目命中 GitConfigEntryIsExecRisk → gcsRisky；否则 gcsClean
  ARoot 空 → gcsUnknown（未扫描）。 }
function ScanGitRepoConfigStatus(const ARoot: string): TGitConfigStatus;

{ M7×D19 刀 4：执行上下文恢复对比——会话记录（Rec）vs 装配请求（Req）。
  返回是否一致；ARecText/AReqText = 展示/报错双值（grok resume.rs
  requested/source 风格，供未来显式请求拒绝面构造错误）；
  不一致 → ANote = 漂移告知文案（含双值，不静默）。
  记录空（两值均 ''）= 无记录 → 恒一致（不校验、不打扰）。 }
function CompareResumeExecContext(const ARecProfile, ARecMode, AReqProfile,
  AReqMode: string; out ARecText, AReqText, ANote: string): Boolean;

implementation

uses
  nextpas.core.json,
  nextpas.core.json.builder,
  nextpas.core.json.types;

type
  { S5: 并行工具执行 task 数据 }
  PToolExecTask = ^TToolExecTask;
  TToolExecTask = record
    Invoke: TToolInvoke;
    Ctx: TToolContext;
    InputJson: string;
    Result: TToolResult;
    Ok: Boolean;
    CallIndex: Integer;
    CallId: string;
  end;

{ S5: 线程池 task 过程——只做 Invoke（纯执行），不做裁决/状态切换 }
procedure ToolExecTaskProc(AData: Pointer);
var
  Task: PToolExecTask;
  Doc: IJsonDocument;
  InputVal: TJsonValue;
begin
  Task := PToolExecTask(AData);
  if TryJsonParse(Task^.InputJson, Doc) and Assigned(Doc) then
    InputVal := Doc.Root
  else
  begin
    TryJsonParse('{}', Doc);
    InputVal := Doc.Root;
  end;
  Task^.Ok := Task^.Invoke(Task^.Ctx, InputVal, Task^.Result);
end;

function AgentStateToStr(const S: TAgentState): string;
begin
  case S of
    asIdle: Result := 'Idle';
    asPreparing: Result := 'Preparing';
    asInferring: Result := 'Inferring';
    asToolPending: Result := 'ToolPending';
    asAuthorizing: Result := 'Authorizing';
    asExecuting: Result := 'Executing';
    asObserving: Result := 'Observing';
    asCompleting: Result := 'Completing';
    asCancelled: Result := 'Cancelled';
    asFailed: Result := 'Failed';
    asPausedWorkspace: Result := 'PausedWorkspace';
  end;
end;

function BuildDefaultPermissionContext(const AProfile: TPermissionProfile;
  const ACfg: TConfig): TPermissionContext;
begin
  Result := DefaultPermissionContext;
  Result.Profile := AProfile;
  { 白名单键通道——Exec 命令主名 / Net 域名（空=全 deny 不变）；config 缺省不改 }
  if ACfg <> nil then
  begin
    Result.ExecAllowlist := ACfg.GetStrArray('tools.exec_allowlist');
    Result.NetAllowlist := ACfg.GetStrArray('tools.net_allowed_domains');
  end;
end;

function PermissionProfileFromConfig(const ACfg: TConfig): TPermissionProfile;
begin
  if ACfg = nil then
    Result := ppUnspecified
  else
    Result := ParsePermissionProfile(ACfg.GetStr('permission.profile'));
end;

function ParseSandboxMode(const AValue: string): TSandboxMode;
begin
  if AValue = 'bwrap' then
    Result := sbmBwrap
  else
    Result := sbmNone;  { 空/未知/其它 → 最保守（不包装） }
end;

function SandboxModeToStr(const AMode: TSandboxMode): string;
begin
  case AMode of
    sbmBwrap: Result := 'bwrap';
  else
    Result := 'none';
  end;
end;

function ScanGitRepoConfigStatus(const ARoot: string): TGitConfigStatus;
var
  Mgr: IGitManager;
  Repo: IGitRepository;
  Ext: IGitRepositoryExt;
  Entries: TGitConfigEntryArray;
  LRepoPath: string;
  I: Integer;
begin
  if Trim(ARoot) = '' then
    Exit(gcsUnknown);
  try
    Mgr := NewGitManager;
    if not Mgr.Initialize then
      Exit(gcsRisky);
    LRepoPath := Mgr.DiscoverRepository(ARoot);
    if LRepoPath = '' then
      Exit(gcsClean);   { 非 git 目录 → 无仓库 → 无风险（锚 grok discover 未命中 = false）}
    Repo := Mgr.OpenRepository(LRepoPath);
    if Repo = nil then
      Exit(gcsRisky);   { 发现命中但打开失败 → 其他错误 fail-closed }
    Ext := Repo as IGitRepositoryExt;
    Entries := Ext.ConfigEntries;
    for I := 0 to High(Entries) do
      if GitConfigEntryIsExecRisk(Entries[I].Name, Entries[I].Value) then
        Exit(gcsRisky);
    Result := gcsClean;
  except
    { 任何异常（EGitError 等）→ fail-closed 按有风险 }
    Result := gcsRisky;
  end;
end;

{ M7×D19 刀 4：执行上下文展示文本（对比/报错双值共用） }
function ExecContextText(const AProfile, AMode: string): string;
begin
  Result := 'sandbox_profile=' + AProfile + ' sandbox_mode=' + AMode;
end;

function CompareResumeExecContext(const ARecProfile, ARecMode, AReqProfile,
  AReqMode: string; out ARecText, AReqText, ANote: string): Boolean;
begin
  ARecText := ExecContextText(ARecProfile, ARecMode);
  AReqText := ExecContextText(AReqProfile, AReqMode);
  { 无记录（旧会话/从未装配）→ 不校验、不打扰 }
  if (ARecProfile = '') and (ARecMode = '') then
  begin
    ANote := '';
    Result := True;
    Exit;
  end;
  Result := (ARecProfile = AReqProfile) and (ARecMode = AReqMode);
  if Result then
    ANote := ''
  else
    ANote := 'session ' + ARecText + '; current config ' + AReqText +
      '; using current (exec context migrated)';
end;

constructor TRuntime.Create;
begin
  inherited Create;
  FSession := nil;
  FProvider := nil;
  FState := asIdle;
  FOwnsSession := False;
  FPermCtx := DefaultPermissionContext;
  FToolCtx.LogicalRoot := '';
  FToolCtx.GitRepo := nil;
  FToolCtx.OnProgress := nil;
  FToolCtx.OnStream := nil;
  FToolCtx.ExecTimeoutMs := 0;  { S12: tools.exec_timeout_ms 经 ApplyConfig 注入 }
  FToolCtx.Sandbox := Default(TSandboxSpec);  { D29: 零规格=不包装 }
  FExecTimeoutMs := 0;
  FSandboxMode := sbmNone;  { D29: tools.sandbox 经 ApplyConfig 注入 }
  FSandboxWritable := nil;
  FMaxToolRounds := 10;
  FApprovalStore := EmptyApprovalStore;
  FConfirmCallback := nil;
  FProviderMaxRetries := 2;
  FProviderRetryInitialDelayMs := 2000;
  FProviderRetryMaxDelayMs := 30000;
  FDoomLoopThreshold := 0;
  FDoomCount := 0;
  FDoomLastKey := '';
  FTurnCancel := nil;
  FCompactionBudget := 1;
  FStreamObserver := nil;
  FTurnRestartCallback := nil;
end;

destructor TRuntime.Destroy;
var
  B: IJsonBuilder;
begin
  if FTurnCancel <> nil then
    FTurnCancel.Cancel;
  if FSession <> nil then
  begin
    B := JsonBuilder(64);
    B.BeginObject;
    B.Key('session_id'); B.Str(FSession.Id);
    B.EndObject;
    FireHook(htSessionEnd, 'session_end', B.ToString);
  end;
  if FOwnsSession and (FSession <> nil) then
    FSession.Free;
  FSession := nil;
  FProvider := nil;
  inherited Destroy;
end;

function TRuntime.StateName(const S: TAgentState): string;
begin
  Result := AgentStateToStr(S);
end;

function TRuntime.NowTs: string;
begin
  { nextpas.core.time uses %Y/%m/%d/%H/%M/%S — not SysUtils patterns }
  Result := FormatDateTime('%Y-%m-%dT%H:%M:%S', DateTimeNow);
end;

procedure TRuntime.SetState(const NewState: TAgentState);
begin
  FState := NewState;
  if FSession <> nil then
    AppendStateEvent;
end;

procedure TRuntime.RequireBound;
begin
  if FSession = nil then
    raise ERuntimeError.Create('RunTurn*/GetState requires BindSession first');
end;

procedure TRuntime.AppendStateEvent;
var
  Ev: TEvent;
  B: IJsonBuilder;
begin
  if FSession = nil then
    Exit;
  B := JsonBuilder(64);
  B.BeginObject;
  B.Key('state'); B.Str(StateName(FState));
  B.EndObject;
  Ev := MakeSessionStateEvent(
    FSession.NextId('ev'),
    NowTs,
    'runtime',
    B.ToString
  );
  FSession.AppendEvent(Ev);
end;

procedure TRuntime.DeductBudget(ATokens, ATools: Int64);
var
  B: IJsonBuilder;
  Remaining: Int64;
begin
  if FSession = nil then
    Exit;
  try
    FSession.BudgetDeduct(ATokens, ATools);
  except
    on E: EBudgetExhausted do
    begin
      FBudgetHit := True;
      B := JsonBuilder(64);
      B.BeginObject;
      B.Key('reason'); B.Str(E.Message);
      B.EndObject;
      FireHook(htBudgetExhausted, 'budget_exhausted', B.ToString);
      Exit;
    end;
  end;
  { M8 ②: 扣减成功后低余量前置警告（每 turn 至多一次） }
  if (FBudgetWarnThreshold > 0) and (not FBudgetWarned) then
  begin
    Remaining := FSession.BudgetRemainingTokens;
    if Remaining <= FBudgetWarnThreshold then
    begin
      FBudgetWarned := True;
      B := JsonBuilder(64);
      B.BeginObject;
      B.Key('remaining'); B.Int(Remaining);
      B.Key('threshold'); B.Int(FBudgetWarnThreshold);
      B.EndObject;
      FSession.AppendEvent(MakeEvent(FSession.NextId('ev'), NowTs, 'runtime',
        EK_BUDGET_WARNING, TOwnedJson(B.ToString)));
    end;
  end;
end;

function TRuntime.WeightedTokens(const ADeltas: specialize TArray<TStreamDelta>): Int64;
var
  I: Integer;
  D: TStreamDelta;
begin
  Result := 0;
  { 取末个带 usage 的 message_end delta（与 Fold 的 Budget.TokensUsed 同源） }
  for I := 0 to High(ADeltas) do
  begin
    D := ADeltas[I];
    if (D.Kind = sdkMessageEnd) and D.HasUsage then
      Result := D.Usage.OutputTokens * 4 + D.Usage.InputTokens;
  end;
end;

procedure TRuntime.AppendTurnFinishedEvent(const AReason: string);
var
  B: IJsonBuilder;
begin
  if FSession = nil then
    Exit;
  B := JsonBuilder(64);
  B.BeginObject;
  B.Key('reason'); B.Str(AReason);
  B.EndObject;
  FSession.AppendEvent(MakeEvent(FSession.NextId('ev'), NowTs, 'runtime',
    EK_TURN_FINISHED, TOwnedJson(B.ToString)));
end;

function TRuntime.FinishWithText(const AReason: string): Boolean;
var
  Msgs: array of TMessage;
  NoTools: array of TToolSpec;
  Deltas: specialize TArray<TStreamDelta>;
  Asst: TMessage;
  I: Integer;
  ThinkMsList: TInt64Array;
begin
  Result := False;
  { 收尾指令：system 级纯文本，要求总结并停止（后续无工具执行通道） }
  FSession.RecordMessage(MakeTextMessage(FSession.NextId('msg'), mrSystem,
    'Step limit reached (' + IntToStr(FMaxToolRounds) +
    ' tool rounds). Stop now: summarize progress in plain text; do not request tools.'),
    'runtime');
  SetLength(Msgs, FSession.MessageCount);
  for I := 0 to FSession.MessageCount - 1 do
    Msgs[I] := FSession.GetMessage(I);
  { K71：弹性封装（流中断整轮重试）；False=取消 }
  if not RequestAndFoldResilient(Msgs, NoTools, Asst, Deltas, ThinkMsList) then
  begin
    CancelPending;
    Exit;
  end;
  FSession.RecordMessage(Asst, 'runtime');
  { M8 S11: 收尾推理也扣预算（HasUsage 才有） }
  DeductBudget(WeightedTokens(Deltas), 0);
  AppendTurnFinishedEvent(AReason);
  Result := True;
end;

function TRuntime.AskIfDoomLoop(const ToolCalls: TToolCallArray): Boolean;
var
  Key: string;
  ApproveOk: Boolean;
begin
  Result := True;
  if Length(ToolCalls) = 0 then
    Exit;
  Key := MakeApprovalKey(ToolCalls[0].Name, string(ToolCalls[0].Input));
  if Key = FDoomLastKey then
    Inc(FDoomCount)
  else
  begin
    FDoomCount := 1;
    FDoomLastKey := Key;
  end;
  if FDoomCount < FDoomLoopThreshold then
    Exit;
  { 达阈值：复用 S10 审批问询（继续=True / 终止=False；无回调 fail-closed 终止） }
  if (not Assigned(FConfirmCallback)) or
     (not FConfirmCallback('__doom_loop__',
       'doom loop detected: repeated tool ' + ToolCalls[0].Name, ApproveOk)) then
  begin
    AppendTurnFinishedEvent('doom_loop');
    Result := False;
    Exit;
  end;
  if ApproveOk then
  begin
    FDoomCount := 0; { 批准继续：重新计数（每 threshold 次问询一次） }
    Result := True;
  end
  else
  begin
    AppendTurnFinishedEvent('doom_loop');
    Result := False;
  end;
end;

function TRuntime.RegisterSubagentStart(const ACall: TToolCall;
  const ATs: string): Integer;
var
  Doc: IJsonDocument;
  N: Integer;
begin
  N := Length(FSubagents);
  SetLength(FSubagents, N + 1);
  FSubagents[N].Id := FSession.NextId('sa');
  FSubagents[N].State := ssRunning;
  FSubagents[N].CreatedTs := ATs;
  FSubagents[N].Prompt := '';
  if TryJsonParse(string(ACall.Input), Doc) and Assigned(Doc) then
  begin
    if Doc.Root.IsObject and Doc.Root.ObjectGet('prompt').IsValid then
      FSubagents[N].Prompt := Doc.Root.ObjectGet('prompt').AsStr.ToString;
  end;
  Result := N;
end;

procedure TRuntime.RegisterSubagentEnd(AIndex: Integer; const AOutput: string;
  AOk, ACancelled: Boolean);
begin
  if (AIndex < 0) or (AIndex > High(FSubagents)) then
    Exit;
  FSubagents[AIndex].Output := AOutput;
  FSubagents[AIndex].Ok := AOk;
  FSubagents[AIndex].DoneTs := NowTs;
  if ACancelled then
    FSubagents[AIndex].State := ssCancelled
  else if AOk then
    FSubagents[AIndex].State := ssDone
  else
    FSubagents[AIndex].State := ssFailed;
end;

function TRuntime.SubagentCount: Integer;
begin
  Result := Length(FSubagents);
end;

function TRuntime.GetSubagent(AIndex: Integer): TSubagentHandle;
begin
  Result := Default(TSubagentHandle);
  if (AIndex >= 0) and (AIndex < Length(FSubagents)) then
    Result := FSubagents[AIndex];
end;

procedure TRuntime.ResetSubagents;
begin
  SetLength(FSubagents, 0);
end;

procedure TRuntime.AppendFailEvent(const AReason: string);
var
  Ev: TEvent;
  B: IJsonBuilder;
begin
  if FSession = nil then
    Exit;
  B := JsonBuilder(64);
  B.BeginObject;
  B.Key('state'); B.Str('Failed');
  B.Key('reason'); B.Str(AReason);
  B.EndObject;
  Ev := MakeSessionStateEvent(
    FSession.NextId('ev'),
    NowTs,
    'runtime',
    B.ToString
  );
  FSession.AppendEvent(Ev);
end;

procedure TRuntime.BindSession(ASession: TSession; AOwnsSession: Boolean);
var
  B: IJsonBuilder;
begin
  if FOwnsSession and (FSession <> nil) and (FSession <> ASession) then
    FSession.Free;
  FSession := ASession;
  FOwnsSession := AOwnsSession;
  FState := asIdle;
  if ASession <> nil then
  begin
    B := JsonBuilder(64);
    B.BeginObject;
    B.Key('session_id'); B.Str(ASession.Id);
    B.EndObject;
    FireHook(htSessionStart, 'session_start', B.ToString);
  end;
end;

function TRuntime.CurrentSessionId: string;
begin
  if FSession = nil then
    Result := ''
  else
    Result := FSession.Id;
end;

procedure TRuntime.SetProvider(const AProvider: TLLMProvider);
begin
  FProvider := AProvider;
end;

procedure TRuntime.SetTools(const ATools: array of TToolSpec);
var
  I: Integer;
begin
  SetLength(FTools, Length(ATools));
  for I := 0 to High(ATools) do
    FTools[I] := ATools[I];
end;

procedure TRuntime.SetPermissionContext(const ACtx: TPermissionContext);
begin
  FPermCtx := ACtx;
  { D-Deep8（刀 42）：环境仓库配置风险单点补扫描——三入口（cli/TUI/server）
    都经此注入；session 根即扫描目标；调用方已显式填 gcsClean/gcsRisky 则尊重
    （gcsUnknown = 未扫描/未显式 → 由本钩子补）。有 IO 的上下文，permission 纯。 }
  if (FPermCtx.GitConfigStatus = gcsUnknown) and (FSession <> nil) and
    (Trim(FSession.Root) <> '') then
    FPermCtx.GitConfigStatus := ScanGitRepoConfigStatus(FSession.Root);
end;

procedure TRuntime.SetToolContext(const ACtx: TToolContext);
begin
  FToolCtx := ACtx;
end;

{ D-Deep8（刀 43）: -C 目标仓库配置状态（memo）——词法 CTarget 为键；
  绝对目标原样、相对目标按逻辑根解析（无逻辑根回退会话根）；
  缓存命中即返，miss 扫描一次后入缓存（上限 kGitCfgCacheCap 淘汰最旧）。 }
function TRuntime.GitTargetStatusFor(const ALexical: string): TGitConfigStatus;
var
  I: Integer;
  Base, Root: string;
begin
  for I := 0 to High(FGitCfgCache) do
    if FGitCfgCache[I].Target = ALexical then
      Exit(FGitCfgCache[I].Status);
  Base := FToolCtx.LogicalRoot;
  if Trim(Base) = '' then
    Base := FSession.Root;
  if (Length(ALexical) > 0) and (ALexical[1] = '/') then
    Root := ALexical
  else if Trim(Base) <> '' then
    Root := Base + '/' + ALexical
  else
    Root := ALexical;
  Result := ScanGitRepoConfigStatus(Root);
  if Length(FGitCfgCache) >= kGitCfgCacheCap then
  begin
    { 满：左移淘汰最旧（有界内存，勿用无限增长） }
    for I := 1 to High(FGitCfgCache) do
      FGitCfgCache[I - 1] := FGitCfgCache[I];
    SetLength(FGitCfgCache, kGitCfgCacheCap);
  end
  else
    SetLength(FGitCfgCache, Length(FGitCfgCache) + 1);
  FGitCfgCache[High(FGitCfgCache)].Target := ALexical;
  FGitCfgCache[High(FGitCfgCache)].Status := Result;
end;

{ D-Deep8（刀 43）: 逐命令裁决上下文单点——主循环/子代理循环共用。
  CallInput 注入后，git 命令的 -C 目标仓库状态经 memo 扫描确保入缓存，
  再把整表共享给裁决（GitTargetStatus 纯查表只读；缓存只经 SetLength 变更，
  不原地改写共享数组——规避动态数组元素写 COW 语义歧义）。 }
function TRuntime.PrepareDecisionContext(const ASpec: TToolSpec;
  const AInput: string): TPermissionContext;
var
  Info: TGitCommandInfo;
  Source: string;
begin
  Result := FPermCtx;
  Result.CallInput := AInput;
  Source := ExecInputCandidate(ASpec, Result);
  Info := GitCommandInfo(Source);
  if Info.CTarget <> '' then
  begin
    { 确保目标状态已入缓存（查/补；有 IO），整表共享给裁决 }
    GitTargetStatusFor(Info.CTarget);
    Result.GitTargetStatuses := FGitCfgCache;
  end;
end;

procedure TRuntime.SetLogicalRoot(const ARoot: string);
begin
  FPermCtx.LogicalRoot := ARoot;
  FToolCtx.LogicalRoot := ARoot;
  { CanonicalRoot = realpath(逻辑根)：符号链接双拼写防护基准（D-Deep6），
    由 permission.CheckPath 消费；解析失败（根不存在/环）或空根 → 空值，
    退化为纯 lexical 校验，与历史行为一致 }
  FPermCtx.CanonicalRoot := '';
  try
    FPermCtx.CanonicalRoot := PathRealPath(ARoot);
  except
    on E: ECore do
      FPermCtx.CanonicalRoot := '';
  end;
end;

procedure TRuntime.SetMaxToolRounds(AMax: Integer);
begin
  if AMax < 0 then
    AMax := 0;
  FMaxToolRounds := AMax;
end;

procedure TRuntime.SetSandboxMode(const AMode: TSandboxMode);
begin
  FSandboxMode := AMode;
end;

procedure TRuntime.SetBudgetLimits(ATokensLimit, AToolsLimit: Int64);
begin
  RequireBound;
  FSession.InitBudget(ATokensLimit, AToolsLimit);
end;

procedure TRuntime.SetBudgetWarnThreshold(AThreshold: Int64);
begin
  if AThreshold < 0 then
    AThreshold := 0;
  FBudgetWarnThreshold := AThreshold;
  FBudgetWarned := False;
end;

procedure TRuntime.SetDoomLoopThreshold(AThreshold: Integer);
begin
  if AThreshold < 0 then
    AThreshold := 0;
  FDoomLoopThreshold := AThreshold;
  FDoomCount := 0;
  FDoomLastKey := '';
end;

procedure TRuntime.SetApprovalStore(const AStore: TApprovalStore);
begin
  FApprovalStore := AStore;
end;

procedure TRuntime.SetConfirmCallback(ACallback: TConfirmCallback);
begin
  FConfirmCallback := ACallback;
end;

function TRuntime.GetApprovalStore: TApprovalStore;
begin
  Result := FApprovalStore;
end;

procedure TRuntime.EnableSessionPersist(const AHome, AWorkspaceKey: string);
begin
  RequireBound;
  FSession.EnablePersist(AHome, AWorkspaceKey);
  FSession.FlushPersist;
end;

procedure TRuntime.RunTurnText(const UserText: string);
begin
  RequireBound;
  { M8 ①: admit + promote 队首——队列为空时等价原「立即跑」语义 }
  AdmitTurnText(UserText);
  RunNextQueued;
end;

function TRuntime.PendingQueueCount: Integer;
begin
  Result := Length(FInputQueue);
end;

function TRuntime.AdmitTurnText(const UserText: string): string;
var
  B: IJsonBuilder;
  N: Integer;
begin
  RequireBound;
  Result := FSession.NextId('q');
  N := Length(FInputQueue);
  SetLength(FInputQueue, N + 1);
  FInputQueue[N].QueueId := Result;
  FInputQueue[N].Text := UserText;
  FInputQueue[N].IsMessage := False;
  { 事件轨：admit 即持久（进程重启可恢复）；对本 turn 不可见 }
  B := JsonBuilder(128);
  B.BeginObject;
  B.Key('id'); B.Str(Result);
  B.Key('text'); B.Str(UserText);
  B.EndObject;
  FSession.AppendEvent(MakeEvent(FSession.NextId('e'), NowTs, 'runtime',
    EK_USER_MESSAGE_QUEUED, TOwnedJson(B.ToString)));
end;

function TRuntime.AdmitTurnMessage(const UserMessage: TMessage): string;
var
  B: IJsonBuilder;
  N: Integer;
begin
  RequireBound;
  Result := FSession.NextId('q');
  N := Length(FInputQueue);
  SetLength(FInputQueue, N + 1);
  FInputQueue[N].QueueId := Result;
  FInputQueue[N].Msg := UserMessage;
  FInputQueue[N].IsMessage := True;
  { 事件轨：message 通道落完整 Message JSON（恢复时重建） }
  B := JsonBuilder(256);
  B.BeginObject;
  B.Key('id'); B.Str(Result);
  B.Key('msg'); B.Str(MessageToJSON(UserMessage));
  B.EndObject;
  FSession.AppendEvent(MakeEvent(FSession.NextId('e'), NowTs, 'runtime',
    EK_USER_MESSAGE_QUEUED, TOwnedJson(B.ToString)));
end;

function TRuntime.RunNextQueued: Boolean;
var
  N, I: Integer;
  M: TMessage;
  B: IJsonBuilder;
  Item: TQueuedInput;
begin
  Result := False;
  N := Length(FInputQueue);
  if N = 0 then
    Exit;
  Item := FInputQueue[0];
  { 队首 shift（赋值式——托管字段引用计数安全）；grok-build：completion 才 pop }
  for I := 0 to N - 2 do
    FInputQueue[I] := FInputQueue[I + 1];
  SetLength(FInputQueue, N - 1);

  if Item.IsMessage then
    M := Item.Msg
  else
    M := MakeTextMessage(FSession.NextId('msg'), mrUser, Item.Text);

  { 事件轨：promote 关联 queue_id → msg_id（恢复去重） }
  B := JsonBuilder(128);
  B.BeginObject;
  B.Key('id'); B.Str(Item.QueueId);
  B.Key('msg_id'); B.Str(M.Id);
  B.EndObject;
  FSession.AppendEvent(MakeEvent(FSession.NextId('e'), NowTs, 'runtime',
    EK_USER_MESSAGE_PROMOTED, TOwnedJson(B.ToString)));

  RunOneTurn(M);
  Result := True;
end;

procedure TRuntime.RestoreQueuedInputs;
var
  I, P: Integer;
  E: TEvent;
  Doc: IJsonDocument;
  Root: TJsonValue;
  Id: string;
  Err: string;
  Promoted: array of string;
  Found: Boolean;
  Item: TQueuedInput;
begin
  RequireBound;
  { 幂等：重建前清空当前队列（重复 restore 不叠加） }
  SetLength(FInputQueue, 0);
  SetLength(Promoted, 0);
  { 第一遍：收集已 promote 的 queue_id（恢复去重） }
  for I := 0 to FSession.EventCount - 1 do
  begin
    E := FSession.GetEvent(I);
    if E.Kind <> EK_USER_MESSAGE_PROMOTED then
      Continue;
    if TryJsonParse(string(E.Payload), Doc) and Assigned(Doc) then
    begin
      Root := Doc.Root;
      if Root.ObjectHas('id') then
      begin
        P := Length(Promoted);
        SetLength(Promoted, P + 1);
        Promoted[P] := Root.ObjectGet('id').AsStr.ToString;
      end;
    end;
  end;
  { 第二遍：queued 中未被 promote 的按事件序重建 }
  for I := 0 to FSession.EventCount - 1 do
  begin
    E := FSession.GetEvent(I);
    if E.Kind <> EK_USER_MESSAGE_QUEUED then
      Continue;
    if not (TryJsonParse(string(E.Payload), Doc) and Assigned(Doc)) then
      Continue;
    Root := Doc.Root;
    Id := Root.ObjectGet('id').AsStr.ToString;
    Found := False;
    for P := 0 to High(Promoted) do
      if Promoted[P] = Id then
      begin
        Found := True;
        Break;
      end;
    if Found then
      Continue;
    Item := default(TQueuedInput);
    Item.QueueId := Id;
    if Root.ObjectHas('msg') then
    begin
      { message 通道：从事件 payload 重建完整 Message }
      if TryMessageFromJSON(Root.ObjectGet('msg').AsStr.ToString, Item.Msg, Err) then
        Item.IsMessage := True
      else
        Continue;
    end
    else
      Item.Text := Root.ObjectGet('text').AsStr.ToString;
    P := Length(FInputQueue);
    SetLength(FInputQueue, P + 1);
    FInputQueue[P] := Item;
  end;
end;

procedure TRuntime.SetAssistantStreamCallback(ACallback: TAssistantStreamCallback);
begin
  FStreamObserver := ACallback;
end;

procedure TRuntime.SetTurnRestartCallback(ACallback: TRuntimeRestartCallback);
begin
  FTurnRestartCallback := ACallback;
end;

procedure TRuntime.DrainCompletionObserved(const Comp: ILLMCompletion;
  out ADeltas: specialize TArray<TStreamDelta>; out AThinkMsList: TInt64Array);
var
  D: TStreamDelta;
  N: Integer;
  ThinkClock: TStopwatch;
  InWindow: Boolean;

  procedure CloseWindow;
  begin
    ThinkClock.Stop;
    SetLength(AThinkMsList, Length(AThinkMsList) + 1);
    AThinkMsList[High(AThinkMsList)] := ThinkClock.ElapsedMilliseconds;
    InWindow := False;
  end;

begin
  ADeltas := nil;
  AThinkMsList := nil;
  if Comp = nil then
    Exit;
  ThinkClock := TStopwatch.Create;
  InWindow := False;
  N := 0;
  while Comp.NextDelta(D) do
  begin
    { K73：多段思考窗口墙钟——每段独立计时段（thinking delta 开窗，
      首个其它种类 delta 关窗取值；K68 单窗口的推广，旧首段语义不变） }
    if D.Kind = sdkThinkingDelta then
    begin
      if not InWindow then
      begin
        ThinkClock.Reset;
        ThinkClock.Start;
        InWindow := True;
      end;
    end
    else if InWindow then
      CloseWindow;
    if Assigned(FStreamObserver) then
      FStreamObserver(D);
    SetLength(ADeltas, N + 1);
    ADeltas[N] := D;
    Inc(N);
  end;
  { 流尾仍在思考 → 关窗取值 }
  if InWindow then
    CloseWindow;
end;

function TRuntime.MakeToolUseHookPayload(const AName, AInput: string): string;
var
  B: IJsonBuilder;
begin
  B := JsonBuilder(256);
  B.BeginObject;
  B.Key('tool'); B.Str(AName);
  B.Key('input'); B.Str(AInput);
  B.EndObject;
  Result := B.ToString;
end;

function TRuntime.MakeToolResultHookPayload(const AName: string;
  const ARes: TToolResult): string;
var
  B: IJsonBuilder;
begin
  B := JsonBuilder(256);
  B.BeginObject;
  B.Key('tool'); B.Str(AName);
  B.Key('ok'); B.Bool(ARes.Ok);
  B.Key('error'); B.Str(ARes.Error);
  B.EndObject;
  Result := B.ToString;
end;

procedure TRuntime.ApplyConfig(const ACfg: TConfig);
var
  MaxRounds: Int64;
  TokBudget, ToolBudget: Int64;
  WarnTok: Int64;
  DoomT: Int64;
  CompMax: Int64;
  RetryMax: Int64;
  RetryInit, RetryMaxD: Int64;
  RetrySet: Boolean;
begin
  if ACfg = nil then
    Exit;
  { agent.max_rounds → SetMaxToolRounds }
  MaxRounds := ACfg.GetInt('agent.max_rounds', -1);
  if MaxRounds >= 0 then
    SetMaxToolRounds(Integer(MaxRounds));

  { agent.token_budget / tool_budget → SetBudgetLimits（0=未配置不改） }
  TokBudget := ACfg.GetInt('agent.token_budget', 0);
  ToolBudget := ACfg.GetInt('agent.tool_budget', 0);
  if (TokBudget > 0) or (ToolBudget > 0) then
    SetBudgetLimits(TokBudget, ToolBudget);

  { agent.budget_warn_threshold → SetBudgetWarnThreshold（-1=未配置不改） }
  WarnTok := ACfg.GetInt('agent.budget_warn_threshold', -1);
  if WarnTok >= 0 then
    SetBudgetWarnThreshold(WarnTok);

  { runtime.doom_loop_threshold → SetDoomLoopThreshold（-1=未配置不改；0=关） }
  DoomT := ACfg.GetInt('runtime.doom_loop_threshold', -1);
  if DoomT >= 0 then
    SetDoomLoopThreshold(Integer(DoomT));

  { agent.compaction_budget → SetCompactionBudget }
  CompMax := ACfg.GetInt('agent.compaction_budget', -1);
  if CompMax >= 0 then
    SetCompactionBudget(Integer(CompMax));

  { provider.retry_* → SetProviderRetryPolicy（整组存在才应用） }
  RetryMax := ACfg.GetInt('provider.retry_max', -1);
  RetryInit := ACfg.GetInt('provider.retry_initial_delay_ms', -1);
  RetryMaxD := ACfg.GetInt('provider.retry_max_delay_ms', -1);
  RetrySet := (RetryMax >= 0) or (RetryInit >= 0) or (RetryMaxD >= 0);
  if RetrySet then
  begin
    if RetryMax < 0 then
      RetryMax := 0;
    if RetryInit < 0 then
      RetryInit := 0;
    if RetryMaxD < 0 then
      RetryMaxD := 0;
    SetProviderRetryPolicy(Integer(RetryMax), RetryInit, RetryMaxD);
  end;

  { hooks.tool_gate / hooks.trusted_sources → 门档配置（M10 S4/S5；
    tool_gate 未启用则不触碰注册表；nil 注册表跳过） }
  if FHookRegistry <> nil then
    if ACfg.GetBool('hooks.tool_gate', False) then
    begin
      FHookRegistry.SetToolGateEnabled(True);
      FHookRegistry.SetTrustedSources(ACfg.GetStrArray('hooks.trusted_sources'));
    end;

  { S12: tools.exec_timeout_ms → Exec 工具超时（0/未配置=core 默认） }
  FExecTimeoutMs := ACfg.GetInt('tools.exec_timeout_ms', 0);

  { D29: tools.sandbox → Exec 沙箱档位（none 缺省；bwrap 档位由 cli 层
    前置校验 BwrapAvailable，fail-closed）；tools.sandbox_writable → 可写挂载 }
  FSandboxMode := ParseSandboxMode(ACfg.GetStr('tools.sandbox', 'none'));
  FSandboxWritable := ACfg.GetStrArray('tools.sandbox_writable');
end;

procedure TRuntime.EnablePhase3Tools(const ACtx: TPermissionContext);
begin
  RegisterPhase3Tools;
  SetTools(ListToolSpecs);
  SetPermissionContext(ACtx);
end;

procedure TRuntime.InjectToolContextPerTool;
begin
  { S12: per-tool 超时注入（ApplyConfig tools.exec_timeout_ms；0=core 默认） }
  FToolCtx.ExecTimeoutMs := FExecTimeoutMs;

  { D29: tools.sandbox → 沙箱规格注入（bwrap 档位）；缺省 none → 零规格
    （ToolExec 跳过包装，默认行为不变，零冲击）。
    逻辑根非空且未显式配 tools.sandbox_writable → 仅挂逻辑根（可写工作区）；
    沙箱外路径不可写由只读根 + 显式挂载清单保证。 }
  if FSandboxMode = sbmBwrap then
  begin
    FToolCtx.Sandbox := DefaultSandboxSpec;
    if Length(FSandboxWritable) > 0 then
      FToolCtx.Sandbox.Writable := FSandboxWritable
    else if FToolCtx.LogicalRoot <> '' then
    begin
      SetLength(FToolCtx.Sandbox.Writable, 1);
      FToolCtx.Sandbox.Writable[0] := FToolCtx.LogicalRoot;
    end;
  end
  else
    FToolCtx.Sandbox := Default(TSandboxSpec);
end;

procedure TRuntime.SetHookRegistry(AHooks: THookRegistry);
begin
  FHookRegistry := AHooks;
end;

function TRuntime.FireHook(AType: THookType; const AKind, APayload: string): THookFireResult;
var
  Ev: TEvent;
begin
  Result := hfrContinue;
  if FHookRegistry = nil then
    Exit;
  Inc(FHookSeq);
  Ev := MakeEvent('h' + IntToStr(FHookSeq), NowTs, 'runtime', AKind, APayload);
  Result := FHookRegistry.Fire(AType, Ev, FSession);
end;

function TRuntime.CompactionSucceed: Boolean;
var
  Msgs: TMessages;
  Comp: ILLMCompletion;
  Deltas: specialize TArray<TStreamDelta>;
  Asst: TMessage;
  Err: string;
  Summary: string;
  I: Integer;
  SysMsg: TMessage;
  ThinkMsList: TInt64Array;
begin
  Result := False;
  try
    Msgs := BuildMessages;
    SetLength(Msgs, Length(Msgs) + 1);
    for I := Length(Msgs) - 1 downto 1 do
      Msgs[I] := Msgs[I - 1];
    Msgs[0] := MakeTextMessage(FSession.NextId('msg'), mrSystem, CCompactionPrompt);

    Comp := FProvider.ChatCompletion(Msgs, []);
    DrainCompletionObserved(Comp, Deltas, ThinkMsList);
    if not FoldStreamDeltas(Deltas, FSession.NextId('msg'), Asst, Err) then
      Exit(False);
    Summary := '';
    for I := 0 to High(Asst.Parts) do
      if Asst.Parts[I].Kind = pkText then
        Summary := Summary + Asst.Parts[I].Text;
    if Summary = '' then
      Exit(False);

    SysMsg := MakeTextMessage(FSession.NextId('msg'), mrSystem, Summary);
    FSession.RecordMessage(SysMsg, 'runtime');
    { 尾部窗口保留最近 tool_use/tool_result 配对 }
    FSession.Compact(12);
    Result := True;
  except
    on E: ECore do
      Result := False;
  end;
end;

procedure TRuntime.SetCompactionBudget(AMax: Integer);
begin
  if AMax < 0 then
    AMax := 0;
  FCompactionBudget := AMax;
end;

function TRuntime.BuildMessages: TMessages;
var
  I: Integer;
begin
  SetLength(Result, FSession.MessageCount);
  for I := 0 to FSession.MessageCount - 1 do
    Result[I] := FSession.GetMessage(I);
end;

procedure TRuntime.SetProviderRetryPolicy(AMaxRetries: Integer;
  AInitialDelayMs: Int64; AMaxDelayMs: Int64);
begin
  if AMaxRetries < 0 then
    AMaxRetries := 0;
  if AInitialDelayMs < 0 then
    AInitialDelayMs := 0;
  if AMaxDelayMs < 0 then
    AMaxDelayMs := 0;
  if AMaxDelayMs < AInitialDelayMs then
    AMaxDelayMs := AInitialDelayMs;
  FProviderMaxRetries := AMaxRetries;
  FProviderRetryInitialDelayMs := AInitialDelayMs;
  FProviderRetryMaxDelayMs := AMaxDelayMs;
end;

function TRuntime.ProviderErrorRetryable(const E: ELLMError): Boolean;
begin
  Result := (E.Code = lecRateLimited) or (E.Code = lecTransport);
end;

function TRuntime.ProviderRetryDelayMs(const E: ELLMError; AAttempt: Integer): Int64;
begin
  { K75：提示经共享钳帽（>10s 钳到 10s，防服务端长窗静默冻结）；无提示
    回退既有配置退避（M8 语义保持：initial·2^(n-1) cap max） }
  if E.RetryAfterMs >= 0 then
    Exit(LLMClampRetryHintMs(E.RetryAfterMs));
  Result := BackoffMsForAttempt(AAttempt);
end;

function TRuntime.BackoffMsForAttempt(AAttempt: Integer): Int64;
var
  Delay: Int64;
  I: Integer;
begin
  Delay := FProviderRetryInitialDelayMs;
  for I := 1 to AAttempt - 1 do
  begin
    if Delay > FProviderRetryMaxDelayMs div 2 then
    begin
      Delay := FProviderRetryMaxDelayMs;
      Break;
    end;
    Delay := Delay * 2;
    if Delay > FProviderRetryMaxDelayMs then
      Delay := FProviderRetryMaxDelayMs;
  end;
  Result := Delay;
end;

procedure TRuntime.AppendRetryEvent(const E: ELLMError; AAttempt, AMax: Integer;
  ADelayMs: Int64);
var
  B: IJsonBuilder;
  Ev: TEvent;
begin
  if FSession = nil then
    Exit;
  B := JsonBuilder(256);
  B.BeginObject;
  B.Key('state'); B.Str('Inferring');
  B.Key('retry_attempt'); B.Int(AAttempt);
  B.Key('retry_max'); B.Int(AMax);
  B.Key('error_code'); B.Str(LLMErrorCodeToStr(E.Code));
  B.Key('delay_ms'); B.Int(ADelayMs);
  B.Key('reason'); B.Str(E.Message);
  B.EndObject;
  Ev := MakeSessionStateEvent(
    FSession.NextId('ev'),
    NowTs,
    'runtime',
    B.ToString
  );
  FSession.AppendEvent(Ev);
end;

procedure TRuntime.AppendStreamRetryEvent(const AReason: string;
  AAttempt, AMax: Integer; ADelayMs: Int64);
var
  B: IJsonBuilder;
  Ev: TEvent;
begin
  if FSession = nil then
    Exit;
  { K71：与 AppendRetryEvent 同格式——消费方无差别 }
  B := JsonBuilder(256);
  B.BeginObject;
  B.Key('state'); B.Str('Inferring');
  B.Key('retry_attempt'); B.Int(AAttempt);
  B.Key('retry_max'); B.Int(AMax);
  B.Key('error_code'); B.Str('transport');
  B.Key('delay_ms'); B.Int(ADelayMs);
  B.Key('reason'); B.Str(AReason);
  B.EndObject;
  Ev := MakeSessionStateEvent(
    FSession.NextId('ev'),
    NowTs,
    'runtime',
    B.ToString
  );
  FSession.AppendEvent(Ev);
end;

{ K71：Request → Fold 弹性封装。头后传输中断（K69 双泵 SynthError 指纹）
  时通知呈现层（FTurnRestartCallback → 桥挂起换装）后整轮重发：
  半截内容绝不静默定稿（K69 原则保持），也绝不重复上屏。
  预算/退避/事件与 M8 S14 异常重试同源；取消感知退避可即时打断。
  确定性错误（protocol_malformed 等）不进重试，照旧 Failed+raise }
function TRuntime.RequestAndFoldResilient(const AMessages: array of TMessage;
  const ATools: array of TToolSpec;
  out AAsst: TMessage;
  out ADeltas: specialize TArray<TStreamDelta>;
  out AThinkMsList: TInt64Array): Boolean;
var
  Attempt: Integer;
  Err: string;
  DelayMs: Int64;
begin
  Result := False;
  Attempt := 0;
  while True do
  begin
    if not RequestCompletion(AMessages, ATools, ADeltas, AThinkMsList) then
      Exit;   { False = 取消停止（RequestCompletion 内已落 cancelled） }
    if CancelPending then
      Exit;
    if FoldStreamDeltas(ADeltas, FSession.NextId('msg'), AAsst, Err, AThinkMsList) then
      Exit(True);
    if (Attempt >= FProviderMaxRetries) or
       (not StreamDeltasTransportBroken(ADeltas)) then
    begin
      SetState(asFailed);
      raise ERuntimeError.Create('FoldStreamDeltas failed: ' + Err);
    end;
    Inc(Attempt);
    DelayMs := BackoffMsForAttempt(Attempt);
    AppendStreamRetryEvent(Err, Attempt, FProviderMaxRetries, DelayMs);
    if Assigned(FTurnRestartCallback) then
      FTurnRestartCallback();
    { M8 S14 同款：取消优先 + 取消感知退避等待 }
    if (FTurnCancel <> nil) and FTurnCancel.Token.IsCancelled then
      Exit;
    if (FTurnCancel <> nil) and (DelayMs > 0) then
    begin
      if DelayMs > High(Int64) div 1000000 then
        Exit;
      if FTurnCancel.Token.WaitCancellation(DelayMs * 1000000) then
        Exit;
    end;
  end;
end;

{ K72：子代理版弹性封装。与 RequestAndFoldResilient 同构——流中断重试
  共用事件/退避/重启回调；差异仅在出口语义（S32：错误转字符串由
  run_agent tool_result 承载，不落主 session 失败状态） }
function TRuntime.SubagentResilient(const AMessages: array of TMessage;
  const ATools: array of TToolSpec;
  out AAsst: TMessage;
  out ADeltas: specialize TArray<TStreamDelta>;
  out AThinkMsList: TInt64Array; out AErr: string): TSubagentOutcome;
var
  Attempt: Integer;
  DelayMs: Int64;
begin
  AErr := '';
  Result := soAbort;
  Attempt := 0;
  while True do
  begin
    if not SubagentCompletion(AMessages, ATools, ADeltas, AErr, AThinkMsList) then
      Exit(soAbort);   { 取消 / 瞬态异常预算尽（AErr 已带因） }
    if CancelPending then
      Exit(soAbort);
    if FoldStreamDeltas(ADeltas, FSession.NextId('msg'), AAsst, AErr, AThinkMsList) then
      Exit(soOk);
    { 确定性 Fold 失败（malformed 等）不重试——S32 语义保持（tool_result
      错误串、主 turn 继续） }
    if not StreamDeltasTransportBroken(ADeltas) then
      Exit(soFoldError);
    { 流中断重试耗尽 = 瞬态传输失败 → 工具失败出口（与 M8 transport
      异常耗尽同族；AErr 补前缀对齐 SubagentCompletion 格式） }
    if Attempt >= FProviderMaxRetries then
    begin
      AErr := 'run_agent: ' + AErr;
      Exit(soAbort);
    end;
    Inc(Attempt);
    DelayMs := BackoffMsForAttempt(Attempt);
    AppendStreamRetryEvent(AErr, Attempt, FProviderMaxRetries, DelayMs);
    if Assigned(FTurnRestartCallback) then
      FTurnRestartCallback();
    if (FTurnCancel <> nil) and FTurnCancel.Token.IsCancelled then
      Exit(soAbort);
    if (FTurnCancel <> nil) and (DelayMs > 0) then
    begin
      if DelayMs > High(Int64) div 1000000 then
        Exit(soAbort);
      if FTurnCancel.Token.WaitCancellation(DelayMs * 1000000) then
        Exit(soAbort);
    end;
  end;
end;

function TRuntime.RequestCompletion(const AMessages: array of TMessage;
  const ATools: array of TToolSpec;
  out ADeltas: specialize TArray<TStreamDelta>;
  out AThinkMsList: TInt64Array): Boolean;
var
  Comp: ILLMCompletion;
  Attempt: Integer;
  E2: ELLMError;
  DelayMs: Int64;
  Cur: TMessages;
  Rebuilt: Boolean;
  I: Integer;
begin
  Attempt := 0;
  AThinkMsList := nil;
  Rebuilt := False;
  while True do
  begin
    try
      if Rebuilt then
        Cur := BuildMessages
      else
      begin
        SetLength(Cur, Length(AMessages));
        for I := 0 to High(AMessages) do
          Cur[I] := AMessages[I];
      end;
      Comp := FProvider.ChatCompletion(Cur, ATools);
      DrainCompletionObserved(Comp, ADeltas, AThinkMsList);
      Exit(True);
    except
      on E: EBudgetExhausted do
        raise;
      on E: ELLMError do
      begin
        { M8 S15: 上下文溢出 → 摘要压缩后重建消息重试（预算内） }
        if (E.Code = lecContextOverflow) and (FCompactionBudget > 0) then
        begin
          Dec(FCompactionBudget);
          if not CompactionSucceed then
          begin
            SetState(asFailed);
            AppendFailEvent(E.Message);
            raise;
          end;
          Rebuilt := True;
          Continue;
        end;
        if (not ProviderErrorRetryable(E)) or (Attempt >= FProviderMaxRetries) then
        begin
          SetState(asFailed);
          AppendFailEvent(E.Message);
          raise;
        end;
        E2 := E;
        AppendRetryEvent(E, Attempt + 1, FProviderMaxRetries,
          ProviderRetryDelayMs(E, Attempt + 1));
      end;
      on E: ECore do
      begin
        SetState(asFailed);
        AppendFailEvent(E.Message);
        raise;
      end;
    end;
    Inc(Attempt);
    { M8 S14: 取消优先——已取消则不再调用 provider }
    if (FTurnCancel <> nil) and FTurnCancel.Token.IsCancelled then
      Exit(False);
    { 等待退避（ms → ns，防溢出）；等待中被取消 → 返回 False 停止 }
    if FTurnCancel <> nil then
    begin
      DelayMs := ProviderRetryDelayMs(E2, Attempt);
      if DelayMs > 0 then
      begin
        if DelayMs > High(Int64) div 1000000 then
          Exit(False);
        if FTurnCancel.Token.WaitCancellation(DelayMs * 1000000) then
          Exit(False);
      end;
    end;
  end;
end;

function TRuntime.SubagentCompletion(const AMessages: array of TMessage;
  const ATools: array of TToolSpec;
  out ADeltas: specialize TArray<TStreamDelta>;
  out AErr: string; out AThinkMsList: TInt64Array): Boolean;
var
  Comp: ILLMCompletion;
  Attempt: Integer;
  E2: ELLMError;
  DelayMs: Int64;
  Cur: TMessages;
  I: Integer;
begin
  AErr := '';
  AThinkMsList := nil;
  Attempt := 0;
  while True do
  begin
    try
      { 子代理上下文由调用方持有（不会像 RequestCompletion 那样
        在压缩重试时重建为主 session 消息） }
      SetLength(Cur, Length(AMessages));
      for I := 0 to High(AMessages) do
        Cur[I] := AMessages[I];
      Comp := FProvider.ChatCompletion(Cur, ATools);
      DrainCompletionObserved(Comp, ADeltas, AThinkMsList);
      Exit(True);
    except
      on E: EBudgetExhausted do
      begin
        AErr := 'run_agent: budget exhausted: ' + E.Message;
        Exit(False);
      end;
      on E: ELLMError do
      begin
        { S32: 子代理不做上下文压缩（嵌套上下文由调用方控制）；
          错误转字符串返回，不落 session 失败状态（主 turn 继续） }
        if E.Code = lecContextOverflow then
        begin
          AErr := 'run_agent: context overflow: ' + E.Message;
          Exit(False);
        end;
        if (not ProviderErrorRetryable(E)) or (Attempt >= FProviderMaxRetries) then
        begin
          AErr := 'run_agent: ' + E.Message;
          Exit(False);
        end;
        E2 := E;
      end;
      { ECore 的其他子类：传播（视为内部错误） }
      on E: ECore do
      begin
        AErr := 'run_agent: internal: ' + E.Message;
        Exit(False);
      end;
    end;
    Inc(Attempt);
    { 与主循环一致的退避重试（共享取消源） }
    if (FTurnCancel <> nil) and FTurnCancel.Token.IsCancelled then
      Exit(False);
    if FTurnCancel <> nil then
    begin
      DelayMs := ProviderRetryDelayMs(E2, Attempt);
      if DelayMs > 0 then
      begin
        if DelayMs > High(Int64) div 1000000 then
          Exit(False);
        if FTurnCancel.Token.WaitCancellation(DelayMs * 1000000) then
          Exit(False);
      end;
    end;
  end;
end;

{ ── S32: subagent（run_agent 工具后端） ────────────────────────────────── }

function TRuntime.RunSubagentText(const AInput: string;
  out AOut: string; out AOk: Boolean): Boolean;
var
  Doc, Doc2: IJsonDocument;
  Prompt: string;
  SubMsgs: TMessages;
  SubTools: array of TToolSpec;
  SubDeltas: specialize TArray<TStreamDelta>;
  SubAsst: TMessage;
  SubErr: string;
  SubThinkMsList: TInt64Array;
  SubCalls: TToolCallArray;
  SubParts: array of TPart;
  SubRound: Integer;
  I, Cnt: Integer;
  Spec: TToolSpec;
  FoundSpec: Boolean;
  PermCtx: TPermissionContext;
  Decision: TPermissionDecision;
  Invoke: TToolInvoke;
  InputVal: TJsonValue;
  { S11: 调用侧 schema 校验错误描述 }
  CheckErr: string;
  ApproveKey: string;
  ApproveOk: Boolean;
  ConfirmReason: string;
  ToolRes: TToolResult;
  PromptVal: TJsonValue;
  MsgIdx: Integer;
  Idx: Integer;
begin
  Result := True;
  AOk := False;
  AOut := '';

  { 解析 prompt；语义错误 → ok:false（函数值 True=完成但失败） }
  if not (TryJsonParse(AInput, Doc) and Assigned(Doc)) then
  begin
    AOut := 'run_agent: invalid input json';
    Exit(True);
  end;
  Prompt := '';
  if Doc.Root.IsObject then
  begin
    PromptVal := Doc.Root.ObjectGet('prompt');
    if PromptVal.IsValid and (PromptVal.Kind = jnkString) then
      Prompt := PromptVal.AsStr.ToString;
  end;
  if Prompt = '' then
  begin
    AOut := 'run_agent: missing prompt';
    Exit(True);
  end;

  if FSession.BudgetIsExhausted or FBudgetHit then
  begin
    AOut := 'run_agent: budget exhausted';
    Exit(True);
  end;

  { 子代理上下文：单条 user(prompt)；独立于主 session }
  SetLength(SubMsgs, 1);
  SubMsgs[0] := MakeTextMessage('sa0', mrUser, Prompt);

  { 子代理可见工具 = 主可见工具剔除 run_agent（深度 1，禁止孙代嵌套） }
  SetLength(SubTools, 0);
  Cnt := 0;
  for I := 0 to High(FTools) do
    if (FTools[I].Exposure <> teHidden) and (FTools[I].Name <> TOOL_RUN_AGENT) then
      Inc(Cnt);
  SetLength(SubTools, Cnt);
  Cnt := 0;
  for I := 0 to High(FTools) do
    if (FTools[I].Exposure <> teHidden) and (FTools[I].Name <> TOOL_RUN_AGENT) then
    begin
      SubTools[Cnt] := FTools[I];
      Inc(Cnt);
    end;

  { 子代理首轮推理（流经共享观察者 → 主会话可见）。K72：流中断预算内重启 }
  case SubagentResilient(SubMsgs, SubTools, SubAsst, SubDeltas, SubThinkMsList,
    SubErr) of
    soAbort:
      begin
        AOut := SubErr;
        if AOut = '' then
          AOut := 'run_agent: cancelled';
        Exit(False);
      end;
    soFoldError:
      begin
        AOut := 'run_agent: ' + SubErr;
        Exit(True);
      end;
  end;

  { 子代理工具循环（串行；预算/轮次上限与主 turn 一致防失控） }
  SubCalls := CollectToolUses(SubAsst);
  SubRound := 0;
  while (Length(SubCalls) > 0) and (SubRound < FMaxToolRounds) do
  begin
    if CancelPending then
      Exit(False);
    if FSession.BudgetIsExhausted or FBudgetHit then
      Break;

    SetLength(SubParts, Length(SubCalls));
    for I := 0 to High(SubCalls) do
    begin
      { 裁决（与主循环同语义；CallInput=子代理工具输入） }
      FoundSpec := FindToolSpec(SubCalls[I].Name, Spec);
      if FoundSpec then
      begin
        PermCtx := PrepareDecisionContext(Spec, string(SubCalls[I].Input));
        Decision := Decide(Spec, PermCtx);
      end
      else
      begin
        Decision.Allowed := False;
        Decision.Reason := 'unknown tool: ' + SubCalls[I].Name;
        Decision.NeedConfirm := False;
      end;
      if not Decision.Allowed then
      begin
        SubParts[I] := MakeToolResultPart(
          MakeToolResultError(SubCalls[I].Id, esAuthorizing, Decision.Reason));
        Continue;
      end;

      { 审批：共享 approval store + confirm callback }
      if Decision.NeedConfirm or Spec.Capabilities.NeedsConfirm then
      begin
        if Decision.NeedConfirm then
          ConfirmReason := 'permission policy requires confirmation'
        else
          ConfirmReason := 'tool capability requires confirmation';
        ApproveKey := MakeApprovalKey(SubCalls[I].Name, string(SubCalls[I].Input));
        if ApprovalStoreHas(FApprovalStore, ApproveKey, ApproveOk) then
        begin
          if not ApproveOk then
          begin
            SubParts[I] := MakeToolResultPart(
              MakeToolResultError(SubCalls[I].Id, esAuthorizing,
                'user denied: ' + SubCalls[I].Name));
            Continue;
          end;
        end
        else if Assigned(FConfirmCallback) then
        begin
          if not FConfirmCallback(SubCalls[I].Name, ConfirmReason, ApproveOk) then
          begin
            SubParts[I] := MakeToolResultPart(
              MakeToolResultError(SubCalls[I].Id, esAuthorizing,
                'confirm callback failed'));
            Continue;
          end;
          ApprovalStorePut(FApprovalStore, ApproveKey, ApproveOk);
          if not ApproveOk then
          begin
            SubParts[I] := MakeToolResultPart(
              MakeToolResultError(SubCalls[I].Id, esAuthorizing,
                'user denied: ' + SubCalls[I].Name));
            Continue;
          end;
        end
        else
        begin
          SubParts[I] := MakeToolResultPart(
            MakeToolResultError(SubCalls[I].Id, esAuthorizing,
              'needs confirm: ' + SubCalls[I].Name));
          Continue;
        end;
      end;

      { 执行（串行；run_agent 已剔除，无嵌套） }
      Invoke := FindTool(SubCalls[I].Name);
      if not Assigned(Invoke) then
      begin
        SubParts[I] := MakeToolResultPart(
          MakeToolResultError(SubCalls[I].Id, esExecuting, 'tool invoke not found'));
        Continue;
      end;
      if TryJsonParse(string(SubCalls[I].Input), Doc2) and Assigned(Doc2) then
        InputVal := Doc2.Root
      else
      begin
        TryJsonParse('{}', Doc2);
        InputVal := Doc2.Root;
      end;

      { S11: 调用侧 schema 校验——非法 → ToolFailure 不入 Invoke（对照 opencode Tool.make decode） }
      if FoundSpec then
      begin
        CheckErr := ValidateToolInput(Spec, InputVal);
        if CheckErr <> '' then
        begin
          SubParts[I] := MakeToolResultPart(
            MakeToolResultError(SubCalls[I].Id, esExecuting, CheckErr));
          Continue;
        end;
      end;
      { per-tool 上下文注入（超时 + 沙箱；ApplyConfig 消费，单点扩展） }
      InjectToolContextPerTool;

      ToolRes := Default(TToolResult);
      if Invoke(FToolCtx, InputVal, ToolRes) then
      begin
        ToolRes.Id := SubCalls[I].Id;
        if not ToolRes.Ok then
          ToolRes := MakeToolResultError(SubCalls[I].Id, esExecuting, ToolRes.Error);
      end
      else
      begin
        if ToolRes.Error <> '' then
          ToolRes := MakeToolResultError(SubCalls[I].Id, esExecuting, ToolRes.Error)
        else
          ToolRes := MakeToolResultError(SubCalls[I].Id, esExecuting, 'tool returned false');
      end;
      TruncateToolResult(ToolRes);
      SubParts[I] := MakeToolResultPart(ToolRes);
    end;

    { 子代理 tool 消息回填到子上下文 }
    MsgIdx := Length(SubMsgs);
    SetLength(SubMsgs, MsgIdx + 1);
    SubMsgs[MsgIdx].Id := 'sa' + IntToStr(SubRound + 2);
    SubMsgs[MsgIdx].Role := mrTool;
    SubMsgs[MsgIdx].Parts := SubParts;

    { 与主 turn 一致的预算扣减（子代理消耗计入全局） }
    DeductBudget(0, Length(SubCalls));
    if FBudgetHit or FSession.BudgetIsExhausted then
      Break;

    Inc(SubRound);
    { K72：流中断预算内重启 }
    case SubagentResilient(SubMsgs, SubTools, SubAsst, SubDeltas, SubThinkMsList,
      SubErr) of
      soAbort:
        begin
          AOut := SubErr;
          if AOut = '' then
            AOut := 'run_agent: cancelled';
          Exit(False);
        end;
      soFoldError:
        begin
          AOut := 'run_agent: ' + SubErr;
          Exit(True);
        end;
    end;
    SubCalls := CollectToolUses(SubAsst);
  end;

  { 结果 = 子代理最终 assistant 文本（无文本则给占位） }
  AOut := '';
  for Idx := 0 to High(SubAsst.Parts) do
    if SubAsst.Parts[Idx].Kind = pkText then
      AOut := AOut + SubAsst.Parts[Idx].Text;
  if AOut = '' then
    AOut := '(subagent completed)';
  AOk := True;
  Result := True;
end;

procedure TRuntime.RunTurnMessage(const UserMessage: TMessage);
begin
  RequireBound;
  { M8 ①: admit + promote 队首——队列为空时等价原「立即跑」语义 }
  AdmitTurnMessage(UserMessage);
  RunNextQueued;
end;

procedure TRuntime.RunOneTurn(const UserMessage: TMessage);
var
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Deltas: specialize TArray<TStreamDelta>;
  Asst: TMessage;
  I: Integer;
  Err: string;
  ToolCalls: TToolCallArray;
  Round: Integer;
  ToolMsg: TMessage;
  Parts: array of TPart;
  Spec: TToolSpec;
  Invoke: TToolInvoke;
  PermCtx: TPermissionContext;
  Decision: TPermissionDecision;
  ToolRes: TToolResult;
  ThinkMsList: TInt64Array;
  Doc: IJsonDocument;
  InputVal: TJsonValue;
  FoundSpec: Boolean;
  { S11: 调用侧 schema 校验错误描述 }
  CheckErr: string;
  { P8: 可见工具计数（两遍法过滤用） }
  VisibleTools: Integer;
  { S5: 并行执行 }
  CanParallel: Boolean;
  HookStop: Boolean;
  ExecTasks: array of TToolExecTask;
  Pool: IThreadPool;
  TaskIdx: Integer;
  { S10: 审批流程 }
  ApproveKey: string;
  ApproveOk: Boolean;
  ConfirmReason: string;
  { S32: subagent 特判结果 }
  SubAgentOut: string;
  SubAgentOk: Boolean;
  { M8 ④: 子代理句柄登记索引 }
  SubIdx: Integer;
begin
  RequireBound;
  if FProvider = nil then
    raise ERuntimeError.Create('RunTurn requires SetProvider');

  if not (FState in [asIdle, asCancelled, asFailed, asCompleting]) then
    raise ERuntimeError.Create('illegal turn from state ' + StateName(FState));

  if FState = asCompleting then
    SetState(asIdle);

  { M8 S14: 每 turn 新建取消源；Cancel 可打断退避等待 }
  FTurnCancel := CancellationSource;
  FCancelEventRecorded := False;

  SetState(asPreparing);

  FBudgetHit := False;
  FBudgetWarned := False;

  FSession.RecordMessage(UserMessage, 'runtime');

  SetState(asInferring);

  Msgs := BuildMessages;
  { S6: 过滤 teHidden 工具——不对 LLM 暴露隐藏工具。
    P8: 两遍法——先数可见数一次分配，避免逐条 SetLength 扩容 }
  SetLength(Tools, 0);
  { P8: 计数前必须清零——FPC 局部变量不初始化，垃圾值会导致 SetLength 异常 }
  VisibleTools := 0;
  for I := 0 to High(FTools) do
    if FTools[I].Exposure <> teHidden then
      Inc(VisibleTools);
  SetLength(Tools, VisibleTools);
  VisibleTools := 0;
  for I := 0 to High(FTools) do
    if FTools[I].Exposure <> teHidden then
    begin
      Tools[VisibleTools] := FTools[I];
      Inc(VisibleTools);
    end;

  { M8 S12/S14: provider 异常 → Failed + Event 或有界重试；取消返回 False。
    K71：流中断（Fold 失败 transport 类）在封装内清草稿整轮重试 }
  if not RequestAndFoldResilient(Msgs, Tools, Asst, Deltas, ThinkMsList) then
  begin
    { M8 S14: 取消路径——turn 自身线程落 cancelled 事件后退出 }
    CancelPending;
    Exit;
  end;

  FSession.RecordMessage(Asst, 'runtime');

  { M8 S11: 扣减本轮推理 token（HasUsage 才有；Asst.Budget 由 Fold 填充） }
  DeductBudget(WeightedTokens(Deltas), 0);
  if CancelPending then
    Exit;

  { S3: tool 执行闭环——assistant 有 tool_use 则执行并回填 tool_result }
  ToolCalls := CollectToolUses(Asst);
  Round := 0;
  while (Length(ToolCalls) > 0) and (Round < FMaxToolRounds) and (not FBudgetHit) do
  begin
    if CancelPending then
      Exit;
    if FSession.BudgetIsExhausted or FBudgetHit then
      Break;
    { M8 ③: doom-loop 检测——同 tool+input 连续重复达阈值 → S10 问询；终止则收尾 }
    if (FDoomLoopThreshold > 0) and (not AskIfDoomLoop(ToolCalls)) then
      Break;

    SetState(asToolPending);

    { M10 S4: 本轮 Stop 裁决标志（每轮重置） }
    HookStop := False;

    { S5: 检测可并行性——所有 tool_calls 都声明 Parallel 能力 }
    CanParallel := Length(ToolCalls) > 1;
    if CanParallel then
    begin
      for I := 0 to High(ToolCalls) do
      begin
        if FindToolSpec(ToolCalls[I].Name, Spec) then
        begin
          if not Spec.Capabilities.Parallel then
          begin
            CanParallel := False;
            Break;
          end;
        end
        else
        begin
          CanParallel := False;
          Break;
        end;
      end;
    end;

    SetLength(Parts, Length(ToolCalls));
    { P8: 预分配上限（=tool_calls 数），避免逐条扩容 }
    SetLength(ExecTasks, Length(ToolCalls));
    TaskIdx := 0;

    for I := 0 to High(ToolCalls) do
    begin
      { 裁决 }
      SetState(asAuthorizing);
      FoundSpec := FindToolSpec(ToolCalls[I].Name, Spec);
      if FoundSpec then
      begin
        PermCtx := PrepareDecisionContext(Spec, string(ToolCalls[I].Input));
        Decision := Decide(Spec, PermCtx);
      end
      else
      begin
        Decision.Allowed := False;
        Decision.Reason := 'unknown tool: ' + ToolCalls[I].Name;
        Decision.NeedConfirm := False;
      end;

      if not Decision.Allowed then
      begin
        Parts[I] := MakeToolResultPart(
          MakeToolResultError(ToolCalls[I].Id, esAuthorizing, Decision.Reason));
        Continue;
      end;

      { S10: 审批流程——NeedConfirm 检查 + 缓存 + 回调 }
      if Decision.NeedConfirm or Spec.Capabilities.NeedsConfirm then
      begin
        if Decision.NeedConfirm then
          ConfirmReason := 'permission policy requires confirmation'
        else
          ConfirmReason := 'tool capability requires confirmation';
        ApproveKey := MakeApprovalKey(ToolCalls[I].Name, string(ToolCalls[I].Input));
        if ApprovalStoreHas(FApprovalStore, ApproveKey, ApproveOk) then
        begin
          if not ApproveOk then
          begin
            Parts[I] := MakeToolResultPart(
              MakeToolResultError(ToolCalls[I].Id, esAuthorizing,
                'user denied: ' + ToolCalls[I].Name));
            Continue;
          end;
        end
        else if Assigned(FConfirmCallback) then
        begin
          if not FConfirmCallback(ToolCalls[I].Name, ConfirmReason, ApproveOk) then
          begin
            Parts[I] := MakeToolResultPart(
              MakeToolResultError(ToolCalls[I].Id, esAuthorizing,
                'confirm callback failed'));
            Continue;
          end;
          ApprovalStorePut(FApprovalStore, ApproveKey, ApproveOk);
          if not ApproveOk then
          begin
            Parts[I] := MakeToolResultPart(
              MakeToolResultError(ToolCalls[I].Id, esAuthorizing,
                'user denied: ' + ToolCalls[I].Name));
            Continue;
          end;
        end
        else
        begin
          Parts[I] := MakeToolResultPart(
            MakeToolResultError(ToolCalls[I].Id, esAuthorizing,
              'needs confirm: ' + ToolCalls[I].Name));
          Continue;
        end;
      end;

      { 执行 }
      SetState(asExecuting);
      Invoke := FindTool(ToolCalls[I].Name);
      if not Assigned(Invoke) then
      begin
        Parts[I] := MakeToolResultPart(
          MakeToolResultError(ToolCalls[I].Id, esExecuting, 'tool invoke not found'));
        Continue;
      end;

      { M10 S2/S4: PreToolUse 早于执行体（CONTRACT #1）——每轮 tool call 一次；
        门档裁决：Block → 注入错误 tool_result；Stop → 回合终止（hook_stop） }
      case FireHook(htPreToolUse, 'tool_use', MakeToolUseHookPayload(
        ToolCalls[I].Name, string(ToolCalls[I].Input))) of
        hfrBlocked:
          begin
            ToolRes := MakeToolResultError(ToolCalls[I].Id, esExecuting,
              'blocked by pre-tool hook: ' + ToolCalls[I].Name);
            Parts[I] := MakeToolResultPart(ToolRes);
            FireHook(htPostToolUse, 'tool_result',
              MakeToolResultHookPayload(ToolCalls[I].Name, ToolRes));
            Continue;
          end;
        hfrStop:
          begin
            HookStop := True;
            AppendTurnFinishedEvent('hook_stop');
            Break;
          end;
      end;

      { S11: 调用侧 schema 校验——非法 → ToolFailure 不入 Invoke（对照 opencode Tool.make decode）。
        两路（并行/串行）共用：并行收集前统一校验，hook 观测原始输入不变 }
      if FoundSpec then
      begin
        if TryJsonParse(string(ToolCalls[I].Input), Doc) and Assigned(Doc) then
          InputVal := Doc.Root
        else
        begin
          TryJsonParse('{}', Doc);
          InputVal := Doc.Root;
        end;
        CheckErr := ValidateToolInput(Spec, InputVal);
        if CheckErr <> '' then
        begin
          ToolRes := MakeToolResultError(ToolCalls[I].Id, esExecuting, CheckErr);
          Parts[I] := MakeToolResultPart(ToolRes);
          FireHook(htPostToolUse, 'tool_result',
            MakeToolResultHookPayload(ToolCalls[I].Name, ToolRes));
          Continue;
        end;
      end;
      { per-tool 上下文注入（超时 + 沙箱；ApplyConfig 消费，单点扩展） }
      InjectToolContextPerTool;

      if CanParallel then
      begin
        { S5: 收集到并行 task 列表（P8 预分配 + TaskIdx 顺序写入） }
        ExecTasks[TaskIdx].Invoke := Invoke;
        ExecTasks[TaskIdx].Ctx := FToolCtx;
        ExecTasks[TaskIdx].InputJson := string(ToolCalls[I].Input);
        ExecTasks[TaskIdx].Result := Default(TToolResult);
        ExecTasks[TaskIdx].Ok := False;
        ExecTasks[TaskIdx].CallIndex := I;
        ExecTasks[TaskIdx].CallId := ToolCalls[I].Id;
        Inc(TaskIdx);
      end
      else
      begin
        { S32 + M8 ④: run_agent 特判——子代理嵌套 turn（独立上下文；结果回传 tool_result） }
        if ToolCalls[I].Name = TOOL_RUN_AGENT then
        begin
          SubAgentOut := '';
          SubAgentOk := False;
          { M8 ④: 控制面登记——薄句柄（弱注册表，值语义） }
          SubIdx := RegisterSubagentStart(ToolCalls[I], NowTs);
          if RunSubagentText(string(ToolCalls[I].Input), SubAgentOut, SubAgentOk) then
          begin
            if SubAgentOk then
              ToolRes := MakeToolResultOkText(ToolCalls[I].Id, SubAgentOut)
            else
              ToolRes := MakeToolResultError(ToolCalls[I].Id, esExecuting, SubAgentOut);
            RegisterSubagentEnd(SubIdx, SubAgentOut, SubAgentOk, False);
          end
          else
          begin
            { S32: False = 取消或错误——SubAgentOut 承载区分（'run_agent: cancelled'=取消，否则错误文本） }
            RegisterSubagentEnd(SubIdx, SubAgentOut, False,
              SubAgentOut = 'run_agent: cancelled');
            ToolRes := MakeToolResultError(ToolCalls[I].Id, esExecuting, SubAgentOut);
          end;
          TruncateToolResult(ToolRes);
          Parts[I] := MakeToolResultPart(ToolRes);
          FireHook(htPostToolUse, 'tool_result',
            MakeToolResultHookPayload(ToolCalls[I].Name, ToolRes));
          Continue;
        end;

        { 串行执行 }
        if TryJsonParse(string(ToolCalls[I].Input), Doc) and Assigned(Doc) then
          InputVal := Doc.Root
        else
        begin
          TryJsonParse('{}', Doc);
          InputVal := Doc.Root;
        end;

        ToolRes := Default(TToolResult);
        if Invoke(FToolCtx, InputVal, ToolRes) then
        begin
          ToolRes.Id := ToolCalls[I].Id;
          if not ToolRes.Ok then
            ToolRes := MakeToolResultError(ToolCalls[I].Id, esExecuting, ToolRes.Error);
        end
        else
        begin
          if ToolRes.Error <> '' then
            ToolRes := MakeToolResultError(ToolCalls[I].Id, esExecuting, ToolRes.Error)
          else
            ToolRes := MakeToolResultError(ToolCalls[I].Id, esExecuting, 'tool returned false');
        end;
        TruncateToolResult(ToolRes);
        Parts[I] := MakeToolResultPart(ToolRes);
        { M10 S2: PostToolUse 晚于完成（串行路径） }
        FireHook(htPostToolUse, 'tool_result',
          MakeToolResultHookPayload(ToolCalls[I].Name, ToolRes));
      end;
    end;

    { M10 S4: Stop 裁决 → 本回合终止（已落 turn_finished(hook_stop)） }
    if HookStop then
      Break;

    { S5: 并行执行收集的 tasks }
    if CanParallel and (TaskIdx > 0) then
    begin
      Pool := ThreadPool(TaskIdx);
      try
        for I := 0 to TaskIdx - 1 do
          Pool.SubmitDirect(@ExecTasks[I], @ToolExecTaskProc);
        Pool.WaitAll;
      finally
        Pool.Shutdown;
      end;

      { 收集并行结果 }
      for I := 0 to TaskIdx - 1 do
      begin
        ToolRes := ExecTasks[I].Result;
        if ExecTasks[I].Ok then
        begin
          ToolRes.Id := ExecTasks[I].CallId;
          if not ToolRes.Ok then
            ToolRes := MakeToolResultError(ExecTasks[I].CallId, esExecuting, ToolRes.Error);
        end
        else
        begin
          if ToolRes.Error <> '' then
            ToolRes := MakeToolResultError(ExecTasks[I].CallId, esExecuting, ToolRes.Error)
          else
            ToolRes := MakeToolResultError(ExecTasks[I].CallId, esExecuting, 'tool returned false');
        end;
        TruncateToolResult(ToolRes);
        Parts[ExecTasks[I].CallIndex] := MakeToolResultPart(ToolRes);
        { M10 S2: PostToolUse 晚于完成（并行路径） }
        FireHook(htPostToolUse, 'tool_result',
          MakeToolResultHookPayload(ExecTasks[I].CallId, ToolRes));
      end;
    end;

    { 构建 tool_result 消息回填 session }
    SetState(asObserving);
    ToolMsg := Default(TMessage);
    ToolMsg.Id := FSession.NextId('msg');
    ToolMsg.Role := mrTool;
    ToolMsg.Parts := Parts;
    FSession.RecordMessage(ToolMsg, 'runtime');

    { M8 S11: 扣减本轮工具调用数 }
    DeductBudget(0, Length(ToolCalls));
    if FBudgetHit or FSession.BudgetIsExhausted then
      Break;

    { 重新推理 }
    Inc(Round);
    SetState(asInferring);

    SetLength(Msgs, FSession.MessageCount);
    for I := 0 to FSession.MessageCount - 1 do
      Msgs[I] := FSession.GetMessage(I);

    { M8 S12/S14: provider 异常 → Failed + Event 或有界重试；取消返回 False。
      K71：流中断在封装内清草稿整轮重试 }
    if not RequestAndFoldResilient(Msgs, Tools, Asst, Deltas, ThinkMsList) then
    begin
      CancelPending;
      Exit;
    end;

    FSession.RecordMessage(Asst, 'runtime');
    ToolCalls := CollectToolUses(Asst);

    { M8 S11: 扣减本轮推理 token（与主 infer 一致） }
    DeductBudget(WeightedTokens(Deltas), 0);
    if FBudgetHit then
      Break;

    { M8 S13 + M8 ③: 达到步数上限——回填错误 + 强制纯文本收尾推理 }
    if (Round >= FMaxToolRounds) and (Length(ToolCalls) > 0) then
    begin
      SetLength(Parts, Length(ToolCalls));
      for I := 0 to High(ToolCalls) do
        Parts[I] := MakeToolResultPart(
          MakeToolResultError(ToolCalls[I].Id, esExecuting,
            'step limit reached: ' + IntToStr(FMaxToolRounds) + ' rounds'));
      ToolMsg := Default(TMessage);
      ToolMsg.Id := FSession.NextId('msg');
      ToolMsg.Role := mrTool;
      ToolMsg.Parts := Parts;
      FSession.RecordMessage(ToolMsg, 'runtime');
      SetLength(ToolCalls, 0);
      { M8 ③: 纯文本收尾（模型输出总结，不再发起工具调用；取消则退出 turn） }
      if not FinishWithText('max_steps') then
        Exit;
    end;
  end;

  { Turn 成功后刷 meta（RecordMessage 已刷；FlushPersist 落盘攒批事件 + counts 对齐） }
  if FSession.PersistEnabled then
    FSession.FlushPersist;

  SetState(asCompleting);
  SetState(asIdle);
end;

procedure TRuntime.Cancel;
begin
  { M8 S14: 同步路径（单线程，无并发）——打断 + 置态 + 立即落盘 }
  if FSession = nil then
  begin
    FState := asCancelled;
    Exit;
  end;
  if FTurnCancel <> nil then
    FTurnCancel.Cancel;
  FState := asCancelled;
  FCancelEventRecorded := False;
  CancelPending;  { 本线程安全落盘 cancelled 事件 }
  if FSession.PersistEnabled then
    FSession.FlushPersist;
end;

procedure TRuntime.RequestCancel;
begin
  { M8 S14: 线程安全取消——仅打断 token + 原子置 asCancelled，不写 FSession。
    磁盘 cancelled 事件由正在跑的 turn 任务自身线程（CancelPending）落盘，
    规避跨线程 FSession 写竞争。FState 为单枚举字段，原子读写无撕裂。 }
  if FTurnCancel <> nil then
    FTurnCancel.Cancel;
  FState := asCancelled;
end;

function TRuntime.CancelPending: Boolean;
var
  Ev: TEvent;
  B: IJsonBuilder;
begin
  Result := FState = asCancelled;
  if not Result then
    Exit;
  if FCancelEventRecorded then
    Exit;
  FCancelEventRecorded := True;
  if FSession = nil then
    Exit;
  B := JsonBuilder(64);
  B.BeginObject;
  B.Key('state'); B.Str('Cancelled');
  B.Key('reason'); B.Str('user_cancel');
  B.EndObject;
  Ev := MakeSessionStateEvent(
    FSession.NextId('ev'),
    NowTs,
    'runtime',
    B.ToString
  );
  try
    FSession.AppendEvent(Ev);
  except
    on E: ESessionOpFailed do
      { 落盘失败不吞状态；目录仍保留（D21） }
      ;
  end;
end;

function TRuntime.GetState: TSessionSnapshot;
begin
  RequireBound;
  Result := FSession.SnapshotOf(StateName(FState));
end;

function TRuntime.AgentState: TAgentState;
begin
  Result := FState;
end;

end.
