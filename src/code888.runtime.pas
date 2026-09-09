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
  nextpas.core.exception,
  nextpas.core.time,
  nextpas.core.thread,
  nextpas.core.thread.intf,
  nextpas.core.thread.cancel,
  nextpas.core.agent.base,
  nextpas.core.agent.resilience,
  nextpas.core.agent.retry,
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
  code888.workspace.permission,
  code888.runtime.env,
  code888.runtime.subagent,
  code888.runtime.queue,
  code888.runtime.budget,
  code888.runtime.retry,
  code888.runtime.state,
  code888.runtime.turn,
  code888.version;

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

  { 排空中取消打断（quit/Ctrl+C 落在单次长 completion 内时）：drain 循环内
    抛、RequestCompletion 唯一捕获点收敛为既有取消停止（Exit(False)）。
    挂 EAbort 门下（而非 ECore/ENextPasError），沿途既有处理器零误捕。 }
  ECancelAbort = class(EAbort);

  TMessages = array of TMessage;

  { M8 S16: assistant 流式观察者——每个 delta 按到达顺序回调 }
  TAssistantStreamCallback = procedure(const ADelta: TStreamDelta);
  { K83：重试瞬态提示推送——note 变化即推（''=清除）；呈现层借此驱动
    镜像刷新让 UI 轮询可见（重试窗口无 delta，快照版本不会自推） }
  TRetryNoteCallback = code888.runtime.retry.TRetryNoteCb;
  { 刀 78/刀 83：子代理编排单源 code888.runtime.subagent——三方法实现已迁出，
    本单元仅保留重启通知回调别名（转交端口用）；K71 语义详见该单元 }
  TRuntimeRestartCallback = code888.runtime.subagent.TRuntimeRestartCallback;
  { 刀 80：类型迁至 code888.runtime.queue（队列簇随迁）——别名保持公开名。
    M8 ①: 输入队列项——admit 只入队落轨，promote 才对模型可见 }
  TQueuedInput = code888.runtime.queue.TQueuedInput;

const
  { M8 S15: 压缩摘要指令（固定内联，非外部 prompt 文件） }
  CCompactionPrompt =
    'Summarize the conversation so far. Keep the user goal, decisions, ' +
    'discovered facts, and pending work. Omit verbose tool output unless ' +
    'still needed for the current task.';
  { D-Deep8（刀 43）: -C 目标仓库状态 memo 缓存上限（有界内存；满淘汰最旧） }
  kGitCfgCacheCap = CODE888_GIT_CFG_CACHE_CAP;

type

  TRuntime = class
  private
    // ── 门面核心绑定（会话/提供方/工具一览；零拷贝引用）────────
    FSession: TSession;
    FProvider: TLLMProvider;
    FOwnsSession: Boolean;
    FTools: array of TToolSpec;
    // ── 执行环境（权限/工具上下文 + Git memo + 沙箱 + 钩子；单源 env 簇）─
    FEnv: TRuntimeEnv;
    // ── 韧性/限流（C2-C4，轻量值语义）──────────────────────────
    FThrottleRatePerSecond: Double;
    FThrottleBurst: Integer;
    FThrottleMaxWaitMs: Int64;
    FFallbackProviders: TStringArray;
    FHedgeDelayMs: Int64;
    // ── 审批/钩子/观测（轻量）────────────────────────────────
    FApprovalStore: TApprovalStore;
    FConfirmCallback: TConfirmCallback;
    { M8 S15: 本 turn 上下文压缩预算（0=禁用） }
    FCompactionBudget: Integer;
    { M8 S16: assistant 流观察者；nil=不观察 }
    FStreamObserver: TAssistantStreamCallback;
    { K71：整轮重试前通知呈现层清直播尾（半截草稿绝不静默定稿、
      也绝不重复上屏）；nil=不通知 }
    FTurnRestartCallback: TRuntimeRestartCallback;
    // ── 簇委托（零拷贝薄组合，单源防漂移；预算/重试/状态已收口）─
    { 刀 80: 输入队列容器（单源 code888.runtime.queue；值语义 FIFO 簿记；
      Cancel 保留队列语义由不清空容器承载） }
    FQueue: TInputQueue;
    { M8 ④/刀 77: 子代理控制面登记簿（单源 code888.runtime.subagent；
      值语义条目；Id 源与时钟构造注入） }
    FSubagentReg: TSubagentRegistry;
    { 刀 78: 编排簇宿主端口（ISubagentHost）适配器——Create 装配一次；
      编排函数单源 code888.runtime.subagent，宿主能力经此显式注入 }
    FSubHost: ISubagentHost;
    { 刀 81: God-object 拆分协作件（预算/重试/状态机薄组合；零拷贝委托） }
    FBudgetMgr: TRuntimeBudget;
    FRetryMgr: TRuntimeRetry;
    FStateMgr: TRuntimeState;
    { 刀 82: Turn 编排协作件（444 行主循环拆分；零拷贝 ITurnHost 薄组合） }
    FTurnHost: ITurnHost;
    FTurnRunner: TTurnRunner;
    { per-tool 上下文注入单点：Exec 超时 + 沙箱档位（未来 per-tool 配置只改此处） }
    procedure InjectToolContextPerTool;
    function GetToolLogicalRoot: string;
    function GetPermissionCanonicalRoot: string;
    function GetPermissionGitConfigStatus: TGitConfigStatus;
    { M10 S2/S4: 触发点统一入口；nil 注册表时 no-op；返回门档聚合裁决 }
    function FireHook(AType: THookType; const AKind, APayload: string): THookFireResult;
    { 刀 79: hook payload 构造单源迁至 code888.hooks（HookPayload* 纯函数族）——
      wire 契约字段名防漂移；本类只组装触发 }
    { M8 S15: 从 session 组装消息；主路径与压缩重试共用 }
    function BuildMessages: TMessages;
    { 单次分配头插：AHead 置 [0]，其余直填会话消息（无逐元后移） }
    function BuildMessagesWithHead(const AHead: TMessage): TMessages;
    { 文本段单次分配拼接（一次 SetLength + 单遍填充，无累加重分配） }
    function ConcatTextParts(const AParts: array of TPart): string;
    { M8 S15: 摘要调用 + 记录 mrSystem + 截断历史；失败返回 False }
    function CompactionSucceed: Boolean;
    procedure SetState(const NewState: TAgentState);
    procedure RequireBound;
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
    { 刀 77: 登记簿 Id 源——经 Self 运行期解引用（BindSession 前后皆安全） }
    function SubagentIdSource(const APrefix: string): string;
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
    { M8 ①: 对给定 user message 跑一轮（promote 后的执行核心） }
    procedure RunOneTurn(const UserMessage: TMessage);
    function NowTs: string;
  public
    constructor Create;
    destructor Destroy; override;

    procedure BindSession(ASession: TSession; AOwnsSession: Boolean = False);
    function CurrentSessionId: string;
    { K85：绑定会话标题出口（picker rename 当前会话；RequireBound） }
    procedure SetSessionTitle(const ATitle: string);
    procedure SetProvider(const AProvider: TLLMProvider);
    { S tools 注入：M7 tools Phase 3 注册表注入 runtime }
    procedure SetTools(const ATools: array of TToolSpec);
    { K73：拉取+回调+收集（public 供门测直测；主路径内部消费）。
      AThinkMsList = 逐思考窗口墙钟 ms；
      AAbortOnCancel = True 时每 delta 查取消令牌并抛 ECancelAbort（仅主轮询
      RequestCompletion 置位；子代理/压缩排空保持旧语义，见注释） }
    procedure DrainCompletionObserved(const Comp: ILLMCompletion;
      out ADeltas: specialize TArray<TStreamDelta>;
      out AThinkMsList: TInt64Array; AAbortOnCancel: Boolean = False);
    { S3 工具执行闭环：权限裁决上下文 + 工具执行上下文 }
    procedure SetPermissionContext(const ACtx: TPermissionContext);
    procedure SetToolContext(const ACtx: TToolContext);
    { D-Deep8（刀 43）: 逐命令权限裁决上下文——env 基线 + CallInput；
      git 命令带 -C 目标时用目标仓库配置状态填充 GitTargetStatuses（memo 缓存，
      有 IO；permission 保持纯）。主循环与子代理循环共用单点。 }
    function PrepareDecisionContext(const ASpec: TToolSpec;
      const AInput: string): TPermissionContext;
    { M7×D19 刀 5：逻辑根装配——统一设权限/工具上下文根（exec cwd + 根内
      路径校验）。恢复语义 = TWorkspace.Root（托管树绑定→托管树）；
      analyze/新建 = 会话根。EnablePhase3Tools 后调用覆盖默认空根。 }
    procedure SetLogicalRoot(const ARoot: string);
    { M7×D19 刀 5：当前工具逻辑根（可观测/测试/诊断） }
    property ToolLogicalRoot: string read GetToolLogicalRoot;
    { M7×D19 刀 6：逻辑根 canonical 基准（realpath 填充；空=纯 lexical
      退化。符号链接双拼写防护的可观测/测试/诊断） }
    property PermissionCanonicalRoot: string read GetPermissionCanonicalRoot;
    { 刀 42：环境仓库配置扫描结果（可观测/测试/诊断；SetPermissionContext 未显式
      指定时由 hook 对会话根扫描填充 gcsClean/gcsRisky）}
    property PermissionGitConfigStatus: TGitConfigStatus read GetPermissionGitConfigStatus;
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
    { C1: 映射 provider.retry_* 到 nextpas.core.agent TRetryPolicy (jitter=0.1, MaxTotal=120k, RetryOn 含 timeout/server) }
    function BuildRetryPolicy: TRetryPolicy;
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
    { K83：重试瞬态提示推送回调；nil=不推。同 turn 线程序 }
    procedure SetRetryNoteCallback(ACallback: TRetryNoteCallback);
    { K88：note 单点写入（存 note+窗口长度、推回调；幂等无害）。
      K83 私有→公开提升（K73/K75 门测直测先例）；ARemainMs=倒计时
      窗口长度 ms（设置时值，UI 侧自持衰减） }
    procedure SetRetryNote(const ANote: string; ARemainMs: Int64);
    { M10 S2: 注入 hooks 注册表（不 owns；nil=关闭全部触发点） }
    procedure SetHookRegistry(AHooks: THookRegistry);
    { M8/M9: 从 TOML 配置应用编排 setter；缺失键不改（保持 setter 默认） }
    procedure ApplyConfig(const ACfg: TConfig);
    { M13 装配一致性：工具装配合成——RegisterPhase3Tools + SetTools(ListToolSpecs)
      + SetPermissionContext(ACtx) 单点；cli/TUI 装配入口共用（TUI 此前漏接） }
    procedure EnablePhase3Tools(const ACtx: TPermissionContext);
    { S10: 审批存储 + 确认回调 }
    procedure SetApprovalStore(const AStore: TApprovalStore);
    procedure SetConfirmCallback(ACallback: TConfirmCallback);    function GetApprovalStore: TApprovalStore;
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
    { M13 TUI 分层收敛：profile 字符串 + config 经 runtime 构建权限上下文（TUI 不直连 workspace.permission） }
    procedure EnablePhase3ToolsWithProfile(const AProfileStr: string; const ACfg: TConfig);
  end;

function AgentStateToStr(const S: TAgentState): string;

{ K83：重试瞬态提示文案单源（呈现 wire 契约——UI 状态行前插段）。
  格式 `重试 (attempt)/(max) · (code)`；K88 起 delay 不再内嵌文案——
  转结构化 RetryRemainMs 随快照投影，呈现职责迁移 UI 活组装；
  reason 不入——宽度纪律，完整 reason 在会话事件轨 }
function RetryNoteText(AAttempt, AMax: Integer;
  const AErrorCode: string): string;

{ K88：倒计时窗口衰减纯函数（门测直测面，K75 先例）——
  max(0, ARemainMs0 - (ANowTick - ASetTick))；时钟回绕（now<set）
  视为未流逝；负窗/零窗恒 0 }
function RetryRemainNow(ARemainMs0: Int64; ASetTick, ANowTick: UInt64): Int64;

{ M13 装配一致性：默认权限上下文工厂——默认基线 + profile 档位 + config 白名单键
  （tools.exec_allowlist / tools.net_allowed_domains）；纯数据无 IO，cli/TUI 装配共用。
  --allow/--deny 覆写是 cli 旗标概念，由 cli BuildAnalyzePermissionContext 叠加。 }
function BuildDefaultPermissionContext(const AProfile: TPermissionProfile;
  const ACfg: TConfig): TPermissionContext;
{ M13/D-Deep7: config `permission.profile` 键 → 档位（nil → ppUnspecified；
  坏值 → ppReadOnly fail-closed，兜底在 permission.ParsePermissionProfile）。
  cli/TUI 装配共用同一提取点；cli 先行 schema 校验（坏值退出码 3）。 }
function PermissionProfileFromConfig(const ACfg: TConfig): TPermissionProfile;
{ B3b：headless plan 自动批准（提案无外部副作用；CLI -C / server 非交互路径
  保持直接执行语义；其余工具 fail-closed False。供 cli/server 装配，
  对照 grok 无客户端放行） }
function AutoApprovePlanCallback(const AToolName, AReason: string;
  out AApproved: Boolean; out AFeedback: string): Boolean;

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
  nextpas.core.git.libgit2, { initialization 向 factory 注册 libgit2，否则 gbAuto 拒 }
  nextpas.core.json,
  nextpas.core.json.builder,
  nextpas.core.json.types;

type
  { ── 刀 78: ISubagentHost 宿主端适配器 ──────────────────────────────────
    持 TRuntime 反向指针（非拥有；同单元 private 可见）。全部纯转发零逻辑；
    per-turn/per-config 成员实时读宿主字段，绝不快照 }
  TRuntimeSubagentHost = class(TInterfacedObject, ISubagentHost)
  private
    FRt: TRuntime;
  public
    constructor Create(ARt: TRuntime);
    function ChatComplete(const AMessages: TMessageArray;
      const ATools: TToolSpecArray): ILLMCompletion;
    procedure DrainObserved(const AComp: ILLMCompletion;
      out ADeltas: specialize TArray<TStreamDelta>;
      out AThinkMsList: TInt64Array);
    function ProviderMaxRetries: Integer;
    function ErrorRetryable(const E: ELLMError): Boolean;
    function RetryDelayMs(const E: ELLMError; AAttempt: Integer): Int64;
    function BackoffMs(AAttempt: Integer): Int64;
    function TurnCancel: ICancellationSource;
    function CancelPendingNow: Boolean;
    procedure StreamRetryEvent(const AReason: string;
      AAttempt, AMax: Integer; ADelayMs: Int64);
    procedure StreamResumed;
    function RestartCallback: TRuntimeRestartCallback;
    function NextMessageId: string;
    function BudgetExhausted: Boolean;
    function AllTools: TToolSpecArray;
    function DecisionContext(const ASpec: TToolSpec;
      const AInput: string): TPermissionContext;
    function AcquireToolCtx: TToolContext;
    function HasConfirmCallback: Boolean;
    function ConfirmAsk(const AName, AReason: string;
      out AApproved: Boolean; out AFeedback: string): Boolean;
    function ApprovalCheck(const AKey: string;
      out AApproved: Boolean): Boolean;
    procedure ApprovePut(const AKey: string; AApproved: Boolean);
    procedure AuditPlanDecision(const ACallId, AToolName: string;
      AApproved: Boolean; const AFeedback: string);
    function MaxToolRounds: Integer;
    procedure BudgetDeduct(ATokens, ATools: Int64);
  end;

constructor TRuntimeSubagentHost.Create(ARt: TRuntime);
begin
  inherited Create;
  FRt := ARt;
end;

function TRuntimeSubagentHost.ChatComplete(const AMessages: TMessageArray;
  const ATools: TToolSpecArray): ILLMCompletion;
begin
  Result := FRt.FProvider.ChatCompletion(AMessages, ATools);
end;

procedure TRuntimeSubagentHost.DrainObserved(const AComp: ILLMCompletion;
  out ADeltas: specialize TArray<TStreamDelta>;
  out AThinkMsList: TInt64Array);
begin
  { B62：子排空与主排空同令牌（主 turn 取消打断子流； ECancelAbort 由
    SubagentCompletion 首捕获收敛 soAbort） }
  FRt.DrainCompletionObserved(AComp, ADeltas, AThinkMsList, True);
end;

function TRuntimeSubagentHost.ProviderMaxRetries: Integer;
begin
  Result := FRt.FRetryMgr.MaxRetries;
end;

function TRuntimeSubagentHost.ErrorRetryable(const E: ELLMError): Boolean;
begin
  Result := FRt.FRetryMgr.ErrorRetryable(E);
end;

function TRuntimeSubagentHost.RetryDelayMs(const E: ELLMError;
  AAttempt: Integer): Int64;
begin
  Result := FRt.FRetryMgr.RetryDelayMs(E, AAttempt);
end;

function TRuntimeSubagentHost.BackoffMs(AAttempt: Integer): Int64;
begin
  Result := FRt.FRetryMgr.BackoffMs(AAttempt);
end;

function TRuntimeSubagentHost.TurnCancel: ICancellationSource;
begin
  Result := FRt.FStateMgr.TurnCancel;
end;

function TRuntimeSubagentHost.CancelPendingNow: Boolean;
begin
  Result := FRt.FStateMgr.CancelPending;
end;

procedure TRuntimeSubagentHost.StreamRetryEvent(const AReason: string;
  AAttempt, AMax: Integer; ADelayMs: Int64);
begin
  FRt.FRetryMgr.AppendStreamRetryEvent(AReason, AAttempt, AMax, ADelayMs);
end;

procedure TRuntimeSubagentHost.StreamResumed;
begin
  FRt.FRetryMgr.ClearNote;
end;

function TRuntimeSubagentHost.RestartCallback: TRuntimeRestartCallback;
begin
  Result := FRt.FTurnRestartCallback;
end;

function TRuntimeSubagentHost.NextMessageId: string;
begin
  Result := FRt.FSession.NextId('msg');
end;

function TRuntimeSubagentHost.BudgetExhausted: Boolean;
begin
  Result := FRt.FBudgetMgr.IsExhausted;
end;

function TRuntimeSubagentHost.AllTools: TToolSpecArray;
var
  I: Integer;
begin
  Result := nil;
  SetLength(Result, Length(FRt.FTools));
  for I := 0 to High(FRt.FTools) do
    Result[I] := FRt.FTools[I];
end;

function TRuntimeSubagentHost.DecisionContext(const ASpec: TToolSpec;
  const AInput: string): TPermissionContext;
begin
  Result := FRt.PrepareDecisionContext(ASpec, AInput);
end;

function TRuntimeSubagentHost.AcquireToolCtx: TToolContext;
begin
  FRt.InjectToolContextPerTool;
  Result := FRt.FEnv.GetToolCtx;
end;

function TRuntimeSubagentHost.HasConfirmCallback: Boolean;
begin
  Result := Assigned(FRt.FConfirmCallback);
end;

function TRuntimeSubagentHost.ConfirmAsk(const AName, AReason: string;
  out AApproved: Boolean; out AFeedback: string): Boolean;
begin
  Result := FRt.FConfirmCallback(AName, AReason, AApproved, AFeedback);
end;

function TRuntimeSubagentHost.ApprovalCheck(const AKey: string;
  out AApproved: Boolean): Boolean;
begin
  Result := ApprovalStoreHas(FRt.FApprovalStore, AKey, AApproved);
end;

procedure TRuntimeSubagentHost.ApprovePut(const AKey: string; AApproved: Boolean);
begin
  ApprovalStorePut(FRt.FApprovalStore, AKey, AApproved);
end;

procedure TRuntimeSubagentHost.AuditPlanDecision(const ACallId, AToolName: string;
  AApproved: Boolean; const AFeedback: string);
var
  LKind: string;
begin
  { B86: 子内 plan 审批审计直通（载荷单源 PlanAuditPayload，与主 turn
    B68/B69 落盘形状一致；事件 Id/时钟取主会话，与主 turn 同源） }
  if AApproved then
    LKind := EK_PLAN_APPROVED
  else
    LKind := EK_PLAN_DENIED;
  FRt.FSession.AppendEvent(MakeEvent(FRt.FSession.NextId('ev'), FRt.NowTs,
    'runtime', LKind, PlanAuditPayload(ACallId, AToolName, AFeedback,
    AApproved)));
end;

function TRuntimeSubagentHost.MaxToolRounds: Integer;
begin
  Result := FRt.FBudgetMgr.MaxToolRounds;
end;

procedure TRuntimeSubagentHost.BudgetDeduct(ATokens, ATools: Int64);
begin
  FRt.FBudgetMgr.Deduct(ATokens, ATools);
end;

{ ── 刀 82: ITurnHost 宿主端适配器 ──────────────────────────────────────
  持 TRuntime 反向指针（非拥有；同单元 private 可见）。全部纯转发零逻辑；
  per-turn/per-config 成员实时读宿主字段，绝不快照 }
type
  TRuntimeTurnHost = class(TInterfacedObject, ITurnHost)
  private
    FRt: TRuntime;
  public
    constructor Create(ARt: TRuntime);
    function Session: TSession;
    function BudgetMgr: TRuntimeBudget;
    function StateMgr: TRuntimeState;
    function SubHost: ISubagentHost;
    function ApprovalHas(const AKey: string; out AApproved: Boolean): Boolean;
    procedure ApprovalPut(const AKey: string; AApproved: Boolean);
    function HasConfirmCallback: Boolean;
    function ConfirmAsk(const AName, AReason: string; out AApproved: Boolean;
      out AFeedback: string): Boolean;
    procedure InjectToolContext;
    function AcquireToolCtx: TToolContext;
    function PrepareDecisionContext(const ASpec: TToolSpec;
      const AInput: string): TPermissionContext;
    function FireHook(AType: THookType; const AKind: string;
      const APayload: string): THookFireResult;
    procedure DeductBudget(ATokens, ATools: Int64);
    function WeightedTokens(const ADeltas: specialize TArray<TStreamDelta>): Int64;
    procedure AppendTurnFinished(const AReason: string);
    function FinishWithText(const AReason: string): Boolean;
    function AskIfDoomLoop(const ACalls: TToolCallArray): Boolean;
    function RegisterSubagentStart(const ACall: TToolCall;
      const ATs: string): Integer;
    procedure RegisterSubagentEnd(AIndex: Integer; const AOutput: string;
      AOk, ACancelled: Boolean);
    function NowTs: string;
    function RequestAndFoldResilient(const AMsgs: array of TMessage;
      const ATools: array of TToolSpec;
      out AAsst: TMessage; out ADeltas: specialize TArray<TStreamDelta>;
      out AThinkMs: TInt64Array): Boolean;
    function AllTools: TToolSpecArray;
    procedure SetStateByEnum(AState: Integer);
    function CancelPending: Boolean;
  end;

constructor TRuntimeTurnHost.Create(ARt: TRuntime);
begin
  inherited Create;
  FRt := ARt;
end;

function TRuntimeTurnHost.Session: TSession;
begin
  Result := FRt.FSession;
end;

function TRuntimeTurnHost.BudgetMgr: TRuntimeBudget;
begin
  Result := FRt.FBudgetMgr;
end;

function TRuntimeTurnHost.StateMgr: TRuntimeState;
begin
  Result := FRt.FStateMgr;
end;

function TRuntimeTurnHost.SubHost: ISubagentHost;
begin
  Result := FRt.FSubHost;
end;

function TRuntimeTurnHost.ApprovalHas(const AKey: string; out AApproved: Boolean): Boolean;
begin
  Result := ApprovalStoreHas(FRt.FApprovalStore, AKey, AApproved);
end;

procedure TRuntimeTurnHost.ApprovalPut(const AKey: string; AApproved: Boolean);
begin
  ApprovalStorePut(FRt.FApprovalStore, AKey, AApproved);
end;

function TRuntimeTurnHost.HasConfirmCallback: Boolean;
begin
  Result := Assigned(FRt.FConfirmCallback);
end;

function TRuntimeTurnHost.ConfirmAsk(const AName, AReason: string; out AApproved: Boolean; out AFeedback: string): Boolean;
begin
  Result := FRt.FConfirmCallback(AName, AReason, AApproved, AFeedback);
end;

procedure TRuntimeTurnHost.InjectToolContext;
begin
  FRt.InjectToolContextPerTool;
end;

function TRuntimeTurnHost.AcquireToolCtx: TToolContext;
begin
  Result := FRt.FEnv.GetToolCtx;
end;

function TRuntimeTurnHost.PrepareDecisionContext(const ASpec: TToolSpec;
  const AInput: string): TPermissionContext;
begin
  Result := FRt.PrepareDecisionContext(ASpec, AInput);
end;

function TRuntimeTurnHost.FireHook(AType: THookType; const AKind: string;
  const APayload: string): THookFireResult;
begin
  Result := FRt.FireHook(AType, AKind, APayload);
end;

procedure TRuntimeTurnHost.DeductBudget(ATokens, ATools: Int64);
begin
  { 直达预算单源 + 环境 hook（零拷贝；与门面协调同源，不经门面二次转发） }
  if FRt.FBudgetMgr.Deduct(ATokens, ATools) then
    FRt.FireHook(htBudgetExhausted, 'budget_exhausted',
      HookPayloadBudgetExhausted('budget exhausted'));
end;

function TRuntimeTurnHost.WeightedTokens(const ADeltas: specialize TArray<TStreamDelta>): Int64;
begin
  { 直达预算单源（const 引用零拷贝，不经门面二次转发） }
  Result := FRt.FBudgetMgr.WeightedTokens(ADeltas);
end;

procedure TRuntimeTurnHost.AppendTurnFinished(const AReason: string);
begin
  { 直达状态事件单源（不经门面二次转发） }
  FRt.FStateMgr.AppendTurnFinished(AReason);
end;

function TRuntimeTurnHost.FinishWithText(const AReason: string): Boolean;
begin
  Result := FRt.FinishWithText(AReason);
end;

function TRuntimeTurnHost.AskIfDoomLoop(const ACalls: TToolCallArray): Boolean;
begin
  Result := FRt.AskIfDoomLoop(ACalls);
end;

function TRuntimeTurnHost.RegisterSubagentStart(const ACall: TToolCall;
  const ATs: string): Integer;
begin
  { 直达登记簿单源（值语义条目；不经门面二次转发） }
  Result := FRt.FSubagentReg.RegisterStart(string(ACall.Input), ATs);
end;

procedure TRuntimeTurnHost.RegisterSubagentEnd(AIndex: Integer;
  const AOutput: string; AOk, ACancelled: Boolean);
begin
  FRt.FSubagentReg.RegisterEnd(AIndex, AOutput, AOk, ACancelled);
end;

function TRuntimeTurnHost.NowTs: string;
begin
  Result := FRt.NowTs;
end;

function TRuntimeTurnHost.RequestAndFoldResilient(const AMsgs: array of TMessage;
  const ATools: array of TToolSpec;
  out AAsst: TMessage; out ADeltas: specialize TArray<TStreamDelta>;
  out AThinkMs: TInt64Array): Boolean;
begin
  Result := FRt.RequestAndFoldResilient(AMsgs, ATools, AAsst, ADeltas, AThinkMs);
end;

function TRuntimeTurnHost.AllTools: TToolSpecArray;
begin
  { 单次分配整拷（Copy 承载托管类型 AddRef，无逐元循环） }
  Result := Copy(FRt.FTools, 0, Length(FRt.FTools));
end;

procedure TRuntimeTurnHost.SetStateByEnum(AState: Integer);
begin
  FRt.SetState(TAgentState(AState));
end;

function TRuntimeTurnHost.CancelPending: Boolean;
begin
  Result := FRt.CancelPending;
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

function RetryNoteText(AAttempt, AMax: Integer;
  const AErrorCode: string): string;
begin
  { K88：delay 尾移除——转结构化 RetryRemainMs（见 interface 注释） }
  Result := '重试 ' + IntToStr(AAttempt) + '/' + IntToStr(AMax) +
    ' · ' + AErrorCode;
end;

function RetryRemainNow(ARemainMs0: Int64; ASetTick, ANowTick: UInt64): Int64;
var
  Elapsed: UInt64;
begin
  if (ARemainMs0 <= 0) or (ANowTick <= ASetTick) then
    Exit(ARemainMs0);
  Elapsed := ANowTick - ASetTick;
  if Int64(Elapsed) >= ARemainMs0 then
    Exit(0);
  Result := ARemainMs0 - Int64(Elapsed);
end;

function BuildDefaultPermissionContext(const AProfile: TPermissionProfile;
  const ACfg: TConfig): TPermissionContext;
begin
  { M13 装配一致性：工厂单源 env 簇（零拷贝记录共享） }
  Result := code888.runtime.env.BuildDefaultPermissionContext(AProfile, ACfg);
end;

function PermissionProfileFromConfig(const ACfg: TConfig): TPermissionProfile;
begin
  Result := code888.runtime.env.PermissionProfileFromConfig(ACfg);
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
begin
  { D-Deep8（刀 42）：扫描单源 env 簇（有 IO，fail-closed） }
  Result := code888.runtime.env.ScanGitRepoConfigStatus(ARoot);
end;

function CompareResumeExecContext(const ARecProfile, ARecMode, AReqProfile,
  AReqMode: string; out ARecText, AReqText, ANote: string): Boolean;
begin
  Result := code888.runtime.env.CompareResumeExecContext(ARecProfile, ARecMode,
    AReqProfile, AReqMode, ARecText, AReqText, ANote);
end;

constructor TRuntime.Create;
var
  IdFn: TSubagentIdFn;
  NowFn: TSubagentNowFn;
begin
  inherited Create;
  FSession := nil;
  FProvider := nil;
  FOwnsSession := False;
  FEnv := TRuntimeEnv.Create;
  FApprovalStore := EmptyApprovalStore;
  FConfirmCallback := nil;
  FThrottleRatePerSecond := 0; { C2: 0=禁用 }
  FThrottleBurst := 0;
  FThrottleMaxWaitMs := 30000;
  FFallbackProviders := nil; { C3: 空=单家 }
  FHedgeDelayMs := 0; { C4: 0=off }
  FCompactionBudget := 1;
  FStreamObserver := nil;
  FTurnRestartCallback := nil;
  IdFn := @SubagentIdSource;
  NowFn := @NowTs;
  FSubagentReg := TSubagentRegistry.Create(IdFn, NowFn);
  { 刀 78: 编排簇宿主端口适配器——一次装配，编排函数经端口访问宿主 }
  FSubHost := TRuntimeSubagentHost.Create(Self);
  { 刀 80: 输入队列容器（簿记单源 code888.runtime.queue） }
  FQueue := TInputQueue.Create;
  { 刀 81: God-object 协作件（预算/重试/状态；零拷贝委托，单源防漂移） }
  FBudgetMgr := TRuntimeBudget.Create;
  FRetryMgr := TRuntimeRetry.Create;
  FStateMgr := TRuntimeState.Create;
  { 刀 82: Turn 编排协作件（444 行主循环拆分；ITurnHost 薄组合） }
  FTurnHost := TRuntimeTurnHost.Create(Self);
  FTurnRunner := TTurnRunner.Create(FTurnHost);
end;

destructor TRuntime.Destroy;
begin
  if (FStateMgr <> nil) and (FStateMgr.TurnCancel <> nil) then
    FStateMgr.TurnCancel.Cancel;
  if FSession <> nil then
    FireHook(htSessionEnd, 'session_end', HookPayloadSessionId(FSession.Id));
  if FOwnsSession and (FSession <> nil) then
    FSession.Free;
  FSession := nil;
  FProvider := nil;
  FEnv.Free;
  FEnv := nil;
  FSubagentReg.Free;
  FSubagentReg := nil;
  FQueue.Free;
  FQueue := nil;
  FBudgetMgr.Free;
  FRetryMgr.Free;
  FStateMgr.Free;
  FTurnRunner.Free;
  FTurnRunner := nil;
  FTurnHost := nil;
  inherited Destroy;
end;

function TRuntime.NowTs: string;
begin
  { nextpas.core.time uses %Y/%m/%d/%H/%M/%S — not SysUtils patterns }
  Result := FormatDateTime('%Y-%m-%dT%H:%M:%S', DateTimeNow);
end;

procedure TRuntime.SetState(const NewState: TAgentState);
begin
  { K83：仅 turn 终态迁移清除重试提示（asInferring 等过程态迁移不清） }
  if (NewState in [asIdle, asCancelled, asFailed]) and (FRetryMgr.Note <> '') then
    FRetryMgr.ClearNote;
  FStateMgr.SetState(TStateEnum(Ord(NewState)));
end;

procedure TRuntime.SetRetryNote(const ANote: string; ARemainMs: Int64);
begin
  FRetryMgr.SetNote(ANote, ARemainMs);
end;

procedure TRuntime.SetRetryNoteCallback(ACallback: TRetryNoteCallback);
begin
  FRetryMgr.SetCallback(ACallback);
end;

procedure TRuntime.RequireBound;
begin
  if FSession = nil then
    raise ERuntimeError.Create('RunTurn*/GetState requires BindSession first');
end;

procedure TRuntime.DeductBudget(ATokens, ATools: Int64);
var
  Hit: Boolean;
begin
  if FSession = nil then
    Exit;
  // 薄协调：预算扣减单源 FBudgetMgr，hook 经环境单源补发（零拷贝，无业务逻辑）
  Hit := FBudgetMgr.Deduct(ATokens, ATools);
  if Hit then
    FireHook(htBudgetExhausted, 'budget_exhausted',
      HookPayloadBudgetExhausted('budget exhausted'));
end;

function TRuntime.WeightedTokens(const ADeltas: specialize TArray<TStreamDelta>): Int64;
begin
  { 薄委托：const 数组引用直传 budget 单源，无拷贝展开 }
  Result := FBudgetMgr.WeightedTokens(ADeltas);
end;

procedure TRuntime.AppendTurnFinishedEvent(const AReason: string);
begin
  { 薄委托：turn_finished 事件单源 FStateMgr（JSON 组装已下沉） }
  if FStateMgr = nil then
    Exit;
  FStateMgr.AppendTurnFinished(AReason);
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
  NoTools := nil; { 纯文本收尾：零工具通道（显式空，非未初始化） }
  { 收尾指令：system 级纯文本，要求总结并停止（后续无工具执行通道） }
  FSession.RecordMessage(MakeTextMessage(FSession.NextId('msg'), mrSystem,
    'Step limit reached (' + IntToStr(FBudgetMgr.MaxToolRounds) +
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
  DoomFeedback: string;
begin
  Result := True;
  if Length(ToolCalls) = 0 then
    Exit;
  Key := MakeApprovalKey(ToolCalls[0].Name, string(ToolCalls[0].Input));
  if Key = FBudgetMgr.DoomLastKey then
    FBudgetMgr.DoomCount := FBudgetMgr.DoomCount + 1
  else
  begin
    FBudgetMgr.DoomCount := 1;
    FBudgetMgr.DoomLastKey := Key;
  end;
  if FBudgetMgr.DoomCount < FBudgetMgr.DoomThreshold then
    Exit;
  { 达阈值：复用 S10 审批问询（继续=True / 终止=False；无回调 fail-closed 终止） }
  DoomFeedback := '';
  if (not Assigned(FConfirmCallback)) or
     (not FConfirmCallback('__doom_loop__',
       'doom loop detected: repeated tool ' + ToolCalls[0].Name, ApproveOk,
       DoomFeedback)) then
  begin
    AppendTurnFinishedEvent('doom_loop');
    Result := False;
    Exit;
  end;
  if ApproveOk then
  begin
    FBudgetMgr.DoomCount := 0; { 批准继续：重新计数（每 threshold 次问询一次） }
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
begin
  Result := FSubagentReg.RegisterStart(string(ACall.Input), ATs);
end;

procedure TRuntime.RegisterSubagentEnd(AIndex: Integer; const AOutput: string;
  AOk, ACancelled: Boolean);
begin
  FSubagentReg.RegisterEnd(AIndex, AOutput, AOk, ACancelled);
end;

function TRuntime.SubagentIdSource(const APrefix: string): string;
begin
  Result := FSession.NextId(APrefix);
end;

function TRuntime.SubagentCount: Integer;
begin
  Result := FSubagentReg.Count;
end;

function TRuntime.GetSubagent(AIndex: Integer): TSubagentHandle;
begin
  Result := FSubagentReg.HandleAt(AIndex);
end;

procedure TRuntime.ResetSubagents;
begin
  FSubagentReg.Reset;
end;

procedure TRuntime.AppendFailEvent(const AReason: string);
begin
  { 薄委托：Failed 事件单源 FStateMgr（JSON 组装已下沉） }
  if FStateMgr = nil then
    Exit;
  FStateMgr.AppendFail(AReason);
end;

procedure TRuntime.BindSession(ASession: TSession; AOwnsSession: Boolean);
begin
  if FOwnsSession and (FSession <> nil) and (FSession <> ASession) then
    FSession.Free;
  FSession := ASession;
  FOwnsSession := AOwnsSession;
  // 簇单源绑定（零拷贝引用，资源/异常路径完整）
  if FEnv <> nil then
    FEnv.BindSession(ASession);
  if FBudgetMgr <> nil then
    FBudgetMgr.BindSession(ASession);
  if FRetryMgr <> nil then
    FRetryMgr.BindSession(ASession);
  if FStateMgr <> nil then
    FStateMgr.BindSession(ASession);
  if ASession <> nil then
    FireHook(htSessionStart, 'session_start',
      HookPayloadSessionId(ASession.Id));
end;

function TRuntime.CurrentSessionId: string;
begin
  if FSession = nil then
    Result := ''
  else
    Result := FSession.Id;
end;

{ K85：绑定会话标题出口（picker rename 当前会话路径）——RequireBound
  纪律同 RunTurn*/GetState；持久化由 TSession.SetTitleValue 承载
  （SaveMeta 落盘），非持久 session 同样工作（跳过落盘）。
  调用方并发前提：任意时刻安全——TSession 内锁串行化 meta 变更面
  （K87），busy 中 turn 线程每事件刷 meta 与本出口互斥 }
procedure TRuntime.SetSessionTitle(const ATitle: string);
begin
  RequireBound;
  FSession.Title := ATitle;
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
  { D-Deep8（刀 42）：补扫描单源 env 簇；permission 保持纯 }
  FEnv.SetPermissionContext(ACtx);
end;

procedure TRuntime.SetToolContext(const ACtx: TToolContext);
begin
  FEnv.SetToolContext(ACtx);
end;

function TRuntime.GitTargetStatusFor(const ALexical: string): TGitConfigStatus;
begin
  { D-Deep8（刀 43）: memo 查/补单源 env 簇（有 IO） }
  Result := FEnv.GitTargetStatusFor(ALexical);
end;

function TRuntime.PrepareDecisionContext(const ASpec: TToolSpec;
  const AInput: string): TPermissionContext;
begin
  { D-Deep8（刀 43）: 逐命令裁决上下文单源 env 簇；主/子代理循环共用 }
  Result := FEnv.PrepareDecisionContext(ASpec, AInput);
end;

procedure TRuntime.SetLogicalRoot(const ARoot: string);
begin
  FEnv.SetLogicalRoot(ARoot);
end;

procedure TRuntime.SetMaxToolRounds(AMax: Integer);
begin
  FBudgetMgr.SetMaxToolRounds(AMax);
end;

procedure TRuntime.SetSandboxMode(const AMode: TSandboxMode);
begin
  FEnv.SetSandboxBwrap(AMode = sbmBwrap);
end;

procedure TRuntime.SetBudgetLimits(ATokensLimit, AToolsLimit: Int64);
begin
  RequireBound;
  FBudgetMgr.SetBudgetLimits(ATokensLimit, AToolsLimit);
end;

procedure TRuntime.SetBudgetWarnThreshold(AThreshold: Int64);
begin
  FBudgetMgr.SetBudgetWarnThreshold(AThreshold);
end;

procedure TRuntime.SetDoomLoopThreshold(AThreshold: Integer);
begin
  FBudgetMgr.SetDoomLoopThreshold(AThreshold);
end;

procedure TRuntime.SetApprovalStore(const AStore: TApprovalStore);
begin
  FApprovalStore := AStore;
end;

procedure TRuntime.SetConfirmCallback(ACallback: TConfirmCallback);
begin
  FConfirmCallback := ACallback;
end;

function AutoApprovePlanCallback(const AToolName, AReason: string;
  out AApproved: Boolean; out AFeedback: string): Boolean;
begin
  AApproved := AToolName = TOOL_PLAN;
  AFeedback := '';
  Result := True;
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
  Result := FQueue.Count;
end;

function TRuntime.AdmitTurnText(const UserText: string): string;
var
  B: IJsonBuilder;
  Item: TQueuedInput;
begin
  RequireBound;
  Result := FSession.NextId('q');
  Item := Default(TQueuedInput);
  Item.QueueId := Result;
  Item.Text := UserText;
  Item.IsMessage := False;
  FQueue.Enqueue(Item);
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
  Item: TQueuedInput;
begin
  RequireBound;
  Result := FSession.NextId('q');
  Item := Default(TQueuedInput);
  Item.QueueId := Result;
  Item.Msg := UserMessage;
  Item.IsMessage := True;
  FQueue.Enqueue(Item);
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
  M: TMessage;
  B: IJsonBuilder;
  Item: TQueuedInput;
begin
  Result := False;
  if not FQueue.DequeueHead(Item) then
    Exit;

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
  I: Integer;
  Evs: array of TEvent;
  Rebuilt: code888.runtime.queue.TQueuedItems;
begin
  RequireBound;
  { 幂等：重建前清空当前队列（重复 restore 不叠加）；纯扫描单源
    code888.runtime.queue.RebuildQueuedInputs（刀 80） }
  FQueue.Clear;
  SetLength(Evs, FSession.EventCount);
  for I := 0 to FSession.EventCount - 1 do
    Evs[I] := FSession.GetEvent(I);
  Rebuilt := RebuildQueuedInputs(Evs);
  for I := 0 to High(Rebuilt) do
    FQueue.Enqueue(Rebuilt[I]);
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
  out ADeltas: specialize TArray<TStreamDelta>; out AThinkMsList: TInt64Array;
  AAbortOnCancel: Boolean = False);
var
  D: TStreamDelta;
  N, Cap: Integer;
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
  Cap := 0;
  while Comp.NextDelta(D) do
  begin
    { 排空打断：取消令牌已置位即抛 ECancelAbort（部分 ADeltas 丢弃不 fold，
      调用方走取消停止；M8 S14 C1 令牌直查式，不读带副作用的状态机） }
    if AAbortOnCancel and (FStateMgr.TurnCancel <> nil) and
      (FStateMgr.TurnCancel.Token <> nil) and
      FStateMgr.TurnCancel.Token.IsCancelled then
      raise ECancelAbort.Create('DrainCompletionObserved: turn cancelled');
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
    { 几何扩容：均摊 O(1) 追加，复用既有数组（无逐 delta 重分配） }
    if N = Cap then
    begin
      if Cap < 16 then
        Cap := 16
      else
        Cap := Cap * 2;
      SetLength(ADeltas, Cap);
    end;
    ADeltas[N] := D;
    Inc(N);
  end;
  SetLength(ADeltas, N);
  { 流尾仍在思考 → 关窗取值 }
  if InWindow then
    CloseWindow;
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
  { C2: provider.rate_per_second / rate_burst / throttle_max_wait_ms（0=禁用） }
  FThrottleRatePerSecond := ACfg.GetFloat('provider.rate_per_second', FThrottleRatePerSecond);
  if ACfg.GetInt('provider.rate_burst', -1) >= 0 then
    FThrottleBurst := Integer(ACfg.GetInt('provider.rate_burst', FThrottleBurst));
  if ACfg.GetInt('provider.throttle_max_wait_ms', -1) >= 0 then
    FThrottleMaxWaitMs := ACfg.GetInt('provider.throttle_max_wait_ms', FThrottleMaxWaitMs);
  { C3: provider.fallback（string array，空=单家） }
  if Length(ACfg.GetStrArray('provider.fallback')) > 0 then
    FFallbackProviders := ACfg.GetStrArray('provider.fallback');
  { C4: provider.hedge_delay_ms（0=off，双倍成本 opt-in） }
  if ACfg.GetInt('provider.hedge_delay_ms', -1) >= 0 then
    FHedgeDelayMs := ACfg.GetInt('provider.hedge_delay_ms', FHedgeDelayMs);

  { hooks.tool_gate / hooks.trusted_sources → 门档配置单源 env 簇 }
  FEnv.ApplyHookConfig(ACfg);

  { S12/D29: 超时 + 沙箱档位 + 可写挂载单源 env 簇 }
  FEnv.ApplySandboxConfig(
    ParseSandboxMode(ACfg.GetStr('tools.sandbox', 'none')) = sbmBwrap,
    ACfg.GetStrArray('tools.sandbox_writable'),
    ACfg.GetInt('tools.exec_timeout_ms', 0));
end;

procedure TRuntime.EnablePhase3Tools(const ACtx: TPermissionContext);
begin
  RegisterPhase3Tools;
  SetTools(ListToolSpecs);
  SetPermissionContext(ACtx);
end;

procedure TRuntime.EnablePhase3ToolsWithProfile(const AProfileStr: string; const ACfg: TConfig);
var
  P: TPermissionProfile;
begin
  P := ParsePermissionProfile(AProfileStr);
  EnablePhase3Tools(BuildDefaultPermissionContext(P, ACfg));
end;

procedure TRuntime.InjectToolContextPerTool;
var
  LCancel: ICancellationToken;
begin
  { S12/D29: per-tool 注入单源 env 簇（超时 + 沙箱规格） }
  LCancel := nil;
  if (FStateMgr.TurnCancel <> nil) and (FStateMgr.TurnCancel.Token <> nil) then
    LCancel := FStateMgr.TurnCancel.Token;
  FEnv.InjectToolContextPerTool(LCancel);
end;

function TRuntime.GetToolLogicalRoot: string;
begin
  Result := FEnv.ToolLogicalRoot;
end;

function TRuntime.GetPermissionCanonicalRoot: string;
begin
  Result := FEnv.PermissionCanonicalRoot;
end;

function TRuntime.GetPermissionGitConfigStatus: TGitConfigStatus;
begin
  Result := FEnv.PermissionGitConfigStatus;
end;

procedure TRuntime.SetHookRegistry(AHooks: THookRegistry);
begin
  FEnv.SetHookRegistry(AHooks);
end;

function TRuntime.FireHook(AType: THookType; const AKind, APayload: string): THookFireResult;
begin
  Result := hfrContinue;
  if FEnv = nil then
    Exit;
  Result := FEnv.FireHook(AType, AKind, APayload);
end;

function TRuntime.CompactionSucceed: Boolean;
var
  Msgs: TMessages;
  Comp: ILLMCompletion;
  Deltas: specialize TArray<TStreamDelta>;
  Asst: TMessage;
  Err: string;
  Summary: string;
  SysMsg: TMessage;
  ThinkMsList: TInt64Array;
begin
  Result := False;
  try
    { 单次分配头插：压缩指令置 [0]，会话消息直填其后（无 O(n) 后移） }
    SysMsg := MakeTextMessage(FSession.NextId('msg'), mrSystem, CCompactionPrompt);
    Msgs := BuildMessagesWithHead(SysMsg);
    Comp := FProvider.ChatCompletion(Msgs, []);
    try
      DrainCompletionObserved(Comp, Deltas, ThinkMsList, True);
    except
      on E: ECancelAbort do
        Exit(False);   { B63：摘要排空中取消——半截不 fold，调用方按 CancelPending 落 asCancelled }
    end;
    if not FoldStreamDeltas(Deltas, FSession.NextId('msg'), Asst, Err) then
      Exit(False);
    { 单次分配拼接：各文本段一次成串（无 O(n²) 累加） }
    Summary := ConcatTextParts(Asst.Parts);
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
    on E: ENextPasError do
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
  Result := nil;
  SetLength(Result, FSession.MessageCount);
  for I := 0 to FSession.MessageCount - 1 do
    Result[I] := FSession.GetMessage(I);
end;

function TRuntime.BuildMessagesWithHead(const AHead: TMessage): TMessages;
var
  I: Integer;
begin
  Result := nil;
  SetLength(Result, FSession.MessageCount + 1);
  Result[0] := AHead;
  for I := 0 to FSession.MessageCount - 1 do
    Result[I + 1] := FSession.GetMessage(I);
end;

function TRuntime.ConcatTextParts(const AParts: array of TPart): string;
var
  I, J, Total, Pos, L: Integer;
begin
  Total := 0;
  for I := 0 to High(AParts) do
    if AParts[I].Kind = pkText then
      Inc(Total, Length(AParts[I].Text));
  SetLength(Result, Total);
  Pos := 1;
  for I := 0 to High(AParts) do
    if AParts[I].Kind = pkText then
    begin
      L := Length(AParts[I].Text);
      for J := 1 to L do
      begin
        Result[Pos] := AParts[I].Text[J];
        Inc(Pos);
      end;
    end;
end;

procedure TRuntime.SetProviderRetryPolicy(AMaxRetries: Integer;
  AInitialDelayMs: Int64; AMaxDelayMs: Int64);
begin
  FRetryMgr.SetPolicy(AMaxRetries, AInitialDelayMs, AMaxDelayMs);
end;

function TRuntime.BuildRetryPolicy: TRetryPolicy;
begin
  Result := FRetryMgr.BuildPolicy;
end;

function TRuntime.ProviderErrorRetryable(const E: ELLMError): Boolean;
begin
  Result := FRetryMgr.ErrorRetryable(E);
end;

function TRuntime.ProviderRetryDelayMs(const E: ELLMError; AAttempt: Integer): Int64;
begin
  Result := FRetryMgr.RetryDelayMs(E, AAttempt);
end;

function TRuntime.BackoffMsForAttempt(AAttempt: Integer): Int64;
begin
  Result := FRetryMgr.BackoffMs(AAttempt);
end;

procedure TRuntime.AppendRetryEvent(const E: ELLMError; AAttempt, AMax: Integer;
  ADelayMs: Int64);
begin
  FRetryMgr.AppendRetryEvent(E, AAttempt, AMax, ADelayMs);
end;

procedure TRuntime.AppendStreamRetryEvent(const AReason: string;
  AAttempt, AMax: Integer; ADelayMs: Int64);
begin
  FRetryMgr.AppendStreamRetryEvent(AReason, AAttempt, AMax, ADelayMs);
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
    { K83：流恢复——重试提示消失（下一帧 delta 前清，避免与流式相位打架） }
    if FRetryMgr.Note <> '' then
      FRetryMgr.ClearNote;
    if CancelPending then
      Exit;
    if FoldStreamDeltas(ADeltas, FSession.NextId('msg'), AAsst, Err, AThinkMsList) then
      Exit(True);
    if (Attempt >= FRetryMgr.MaxRetries) or
       (not StreamDeltasTransportBroken(ADeltas)) then
    begin
      SetState(asFailed);
      raise ERuntimeError.Create('FoldStreamDeltas failed: ' + Err);
    end;
    Inc(Attempt);
    DelayMs := FRetryMgr.BackoffMs(Attempt);
    FRetryMgr.AppendStreamRetryEvent(Err, Attempt, FRetryMgr.MaxRetries, DelayMs);
    if Assigned(FTurnRestartCallback) then
      FTurnRestartCallback();
    { M8 S14 同款：取消优先 + 取消感知退避等待（C10 异步重载） }
    if WaitCancelMs(AsyncTurnCancel(FStateMgr.TurnCancel), DelayMs) then
      Exit;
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
begin
  Attempt := 0;
  AThinkMsList := nil;
  Rebuilt := False;
  while True do
  begin
    try
      { 零拷贝：open array 直传 provider（无逐元复制）；仅压缩重建分配 }
      if Rebuilt then
      begin
        Cur := BuildMessages;
        Comp := FProvider.ChatCompletion(Cur, ATools);
      end
      else
        Comp := FProvider.ChatCompletion(AMessages, ATools);
      try
        DrainCompletionObserved(Comp, ADeltas, AThinkMsList, True);
      except
        on E: ECancelAbort do
          Exit(False);   { 取消停止：令牌仍置位，调用方按 CancelPending 落 asCancelled }
      end;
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
            { B63：摘要排空中取消——取消停止不断言失败（外层按 CancelPending 落 asCancelled） }
            if CancelPending then
              Exit(False);
            SetState(asFailed);
            AppendFailEvent(E.Message);
            raise;
          end;
          Rebuilt := True;
          Continue;
        end;
        if (not FRetryMgr.ErrorRetryable(E)) or (Attempt >= FRetryMgr.MaxRetries) then
        begin
          SetState(asFailed);
          AppendFailEvent(E.Message);
          raise;
        end;
        E2 := E;
        FRetryMgr.AppendRetryEvent(E, Attempt + 1, FRetryMgr.MaxRetries,
          FRetryMgr.RetryDelayMs(E, Attempt + 1));
      end;
      on E: ECore do
      begin
        SetState(asFailed);
        AppendFailEvent(E.Message);
        raise;
      end;
      on E: ENextPasError do
      begin
        SetState(asFailed);
        AppendFailEvent(E.Message);
        raise;
      end;
    end;
    Inc(Attempt);
    { M8 S14: 取消优先——已取消则不再调用 provider (C1: ICancellationSource 锚 Token.IsCancelled) }
    if (FStateMgr.TurnCancel <> nil) and (FStateMgr.TurnCancel.Token <> nil) and FStateMgr.TurnCancel.Token.IsCancelled then
      Exit(False);
    { 等待退避；等待中被取消 → 返回 False 停止（C10 异步重载） }
    DelayMs := FRetryMgr.RetryDelayMs(E2, Attempt);
    if WaitCancelMs(AsyncTurnCancel(FStateMgr.TurnCancel), DelayMs) then
      Exit(False);
  end;
end;

procedure TRuntime.RunTurnMessage(const UserMessage: TMessage);
begin
  RequireBound;
  { M8 ①: admit + promote 队首——队列为空时等价原「立即跑」语义 }
  AdmitTurnMessage(UserMessage);
  RunNextQueued;
end;

procedure TRuntime.RunOneTurn(const UserMessage: TMessage);
{ 刀 82: 444 行主循环已拆至 code888.runtime.turn.TTurnRunner（零拷贝 ITurnHost 委托）。
  本方法仅保留门面校验与薄委托，保持分层与封装，性能零拷贝复用已验证。 }
begin
  RequireBound;
  if FProvider = nil then
    raise ERuntimeError.Create('RunTurn requires SetProvider');

  if not (TAgentState(Ord(FStateMgr.AgentState)) in [asIdle, asCancelled, asFailed, asCompleting]) then
    raise ERuntimeError.Create('illegal turn from state ' + FStateMgr.StateStr);

  if TAgentState(Ord(FStateMgr.AgentState)) = asCompleting then
    SetState(asIdle);

  // 零拷贝薄委托：444 行主循环已拆至 TTurnRunner，门面仅做状态校验与委托
  if FTurnRunner = nil then
    raise ERuntimeError.Create('Turn runner not initialized');
  FTurnRunner.Run(UserMessage);
end;

procedure TRuntime.Cancel;
begin
  { M8 S14: 同步路径（单线程，无并发）——门面薄委托至状态簇（资源/异常路径完整） }
  if FSession = nil then
  begin
    FStateMgr.SetState(seCancelled);
    Exit;
  end;
  FStateMgr.CancelSync;
  if FSession.PersistEnabled then
    FSession.FlushPersist;
end;

procedure TRuntime.RequestCancel;
begin
  FStateMgr.RequestCancel;
end;

function TRuntime.CancelPending: Boolean;
begin
  Result := FStateMgr.CancelPending;
end;

function TRuntime.GetState: TSessionSnapshot;
begin
  RequireBound;
  Result := FSession.SnapshotOf(FStateMgr.StateStr);
  { K83/K88：重试瞬态提示投影（runtime 过程态，单源 FRetryMgr） }
  Result.RetryNote := FRetryMgr.Note;
  if FRetryMgr.Note <> '' then
    Result.RetryRemainMs := FRetryMgr.RemainMs0
  else
    Result.RetryRemainMs := 0;
end;

function TRuntime.AgentState: TAgentState;
begin
  Result := TAgentState(Ord(FStateMgr.AgentState));
end;

end.
