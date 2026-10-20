unit code888.provider;
{**
 * TLLMProvider 门面 + 注册表 + 重试纯函数（D18 / D22；provider-stabilize 收敛：
 * 注册表/重试留本单元，不拆 registry/retry 新单元；执行循环在适配器/transport）。
 * 出站：ILLMCompletion → 多次 TStreamDelta。
 * 禁止 uses FPC SysUtils。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.agent.resilience,
  nextpas.core.http.base,
  nextpas.core.http.client.decorator,
  nextpas.core.os.env,
  nextpas.core.text.conv,
  code888.protocol;

type
  TLLMModel = record
    Id: string;
    DisplayName: string;
  end;

  { tool_choice：tckUnset 不上送字段（勿臆造 auto） }
  TToolChoiceKind = (tckUnset, tckAuto, tckNone, tckRequired, tckNamed);
  TToolChoice = record
    Kind: TToolChoiceKind;
    Name: string; { tckNamed 时的工具名 }
  end;

  TStopSequences = array of string;

  { 单次生成控制（CONTRACT §2.1）。Temperature/TopP 哨兵 = CTempUnset 表示不上送。 }
  TCompletionOptions = record
    Model: string;
    Temperature: Double;
    MaxTokens: Integer; { 0 = 默认；Anthropic 适配器可强制默认 max_tokens }
    ToolChoice: TToolChoice;
    TopP: Double; { CTopPUnset = 不上送 }
    Stop: TStopSequences; { 空 = 不上送；OA→stop[]；Anthropic→stop_sequences[] }
    { OpenAI sampling extras；哨兵不上送 }
    Seed: Int64;
    FrequencyPenalty: Double;
    PresencePenalty: Double;
    { Anthropic top_k；0 = 不上送 }
    TopK: Integer;
    { T-P3/T-P9 末尾 additive：ReasoningEffort 原串（''=不上送）；
      ThinkingBudgetTokens（CThinkingBudgetUnset=不上送）；
      ReturnCitations（False=不上送） }
    ReasoningEffort: string;
    ThinkingBudgetTokens: Int64;
    ReturnCitations: Boolean;
  end;

  { LLM 语义错误（映射 401/429/协议坏帧等；非传输层） }
  TLLMErrorCode = (
    lecUnauthorized,
    lecRateLimited,
    lecContextOverflow,
    lecProtocolMalformed,
    lecCancelled,
    lecTransport,
    lecOther
  );

  ELLMError = class(ECore)
  private
    FCode: TLLMErrorCode;
    FRetryAfterMs: Int64; { <0 = 无；429 Retry-After 解析结果，不自动 sleep }
  public
    constructor CreateEx(ACode: TLLMErrorCode; const AMsg: string);
    constructor CreateExRetry(ACode: TLLMErrorCode; const AMsg: string;
      ARetryAfterMs: Int64);
    property Code: TLLMErrorCode read FCode;
    property RetryAfterMs: Int64 read FRetryAfterMs;
  end;

  ILLMCompletion = interface
    ['{A7C88801-0D22-4F18-9B01-C0DE888F0002}']
    function NextDelta(out Delta: TStreamDelta): Boolean;
    procedure Cancel;
  end;

  { -- K70 push seam: the "bytes ready + continue signal" face of the LLM
    -- outbound. Pulling (ILLMCompletion.NextDelta) pins the turn's execution
    -- thread to the pipe read for the whole model response: measured, the
    -- turn pool holds 44 workers on a 44-core box, independent of N, and
    -- that ceiling then caps concurrency (bench-turn-real: N=128 and N=256
    -- both show turn-side 44; wall 397ms vs 645ms).
    --
    -- The push face inverts that: the source reads bytes and decodes frames
    -- on ITS OWN side (the outbound feeder thread, already accounted
    -- separately by C8.1), then
    --   * pushes each decoded delta to the sink (streaming display is
    --     unchanged, zero added latency), and
    --   * pushes exactly one OnStreamEnd at end of stream.
    -- The turn releases its execution thread while waiting and is woken
    -- once when the stream ends.
    --
    -- Anchors: opencode "Transport<Body,Prepared,Frame> + Framing<Frame>"
    -- (bytes->frames split, waiting handed to the runtime, no execution
    -- thread parked); codex "ByteStream -> ResponseStream" bounded channel
    -- (bounded backpressure, unbounded accumulation rejected). Rejected:
    -- grok-build, one OS thread per session running the whole turn.
    --
    -- Frozen semantics:
    --   * OnDelta returns False = turn has stopped (cancelled/terminal);
    --     the source must stop pushing and wind up.
    --   * OnStreamEnd is called EXACTLY once (normal tail, cancel, and
    --     transport error all count), AErr non-empty means the stream ended
    --     in error. The turn resumes from it, so this is a liveness
    --     contract, not a nicety.
    --   * The pushing thread is NOT the turn execution thread; the two must
    --     never block waiting on each other. }
  ILLMDeltaSink = interface
    ['{A7C88804-0E01-4F18-9B01-C0DE888F0700}']
    function OnDelta(const ADelta: TStreamDelta): Boolean;
    function OnStreamEnd(const AErr: string): Boolean;
  end;

  { Push face: StartPush registers the sink and returns IMMEDIATLY without
    waiting on the network. The wait happens on a pump thread (APump), never
    on a turn execution thread. APump = nil means no push capability and the
    caller must fall back to the pull path. }
  { Typed pump entry point. Typed (not TProcedure) so the seam can pass a
    plain `procedure(AData: Pointer)` straight through, matching core's
    TThreadProc without a wrapper. }
  TPumpProc = procedure(AData: Pointer);

  ILLMPumpSubmit = interface
    ['{A7C88804-0E01-4F18-9B01-C0DE888F0702}']
    procedure Submit(AProc: TPumpProc; AData: Pointer);
  end;

  ILLMCompletionPush = interface
    ['{A7C88804-0E01-4F18-9B01-C0DE888F0701}']
    function StartPush(const ASink: ILLMDeltaSink;
      const APump: ILLMPumpSubmit): Boolean;
  end;

  { Where the push pump runs. Declared as a plain submit callback rather than
    a thread pool on purpose: code888.provider is a LOW-LEVEL unit used by
    almost everything, and giving it a nextpas.core.thread dependency pulls
    threading into the unit graph early enough to break cthreads
    initialization order for unrelated suites (measured: test_provider went
    181/0 -> EAccessViolation in TestK65OpenSSELiveArrival at
    platform_thread_create). The seam only needs to say WHERE to post, not
    WHICH pool; the caller adapts its own pool. Same layering as
    codex/opencode: the byte/frame layer does not know the scheduler. }

  TLLMProvider = interface
    ['{A7C88801-0D22-4F18-9B01-C0DE888F0001}']
    procedure SetAPIKey(const Key: string);
    procedure SetBaseURL(const URL: string);
    { S25：装配验收（env 注入后主线程可读回验证） }
    function APIKey: string;
    { B8 401 认证刷新：key 来源 env 名（装配层写入，如 CODE888_OPENAI_API_KEY；
      未配 = 无刷新源）。RefreshAPIKey 重读 env：值变 → 换 key 返 True
      （调用方重建请求重试一次）；无名/无变/空值 → False（终态 401 点名 env）。
      三仓取形：codex handle_unauthorized 单次刷新后重试（OAuth 机制拒收——
      本仓无 OAuth 面，取其单次形）/ grok 重解凭证重试（取其 env 重读义）/
      opencode 具名 UnauthorizedError 上浮（取其终态诚实）。假/回放实现恒 False。 }
    procedure SetKeyEnvName(const AName: string);
    function RefreshAPIKey: Boolean;
    { 旧两参实现面（适配器实现用；调用方一律走 ProviderChatCompletion 三参单入口，
      不直接调本方法；实例默认经 Set* 生效）。 }
    function ChatCompletion(const Messages: array of TMessage;
      const Tools: array of TToolSpec): ILLMCompletion; deprecated
      'use ProviderChatCompletion single entry';
    function GetModels: specialize TArray<TLLMModel>;
  end;

  { 预置 delta 序列的 completion（Fake / 适配器解析结果共用） }
  TStreamDeltaArray = array of TStreamDelta;

  TBufferedCompletion = class(TInterfacedObject, ILLMCompletion)
  private
    FDeltas: TStreamDeltaArray;
    FIndex: Integer;
    FCancelled: Boolean;
    FCancelEmitted: Boolean;
  public
    constructor Create(const ADeltas: array of TStreamDelta);
    function NextDelta(out Delta: TStreamDelta): Boolean;
    procedure Cancel;
  end;

  { R4：具选项 completion 能力面（三真适配器实现；单入口
    ProviderChatCompletion 经显式 `as` 取本面（无 QueryInterface 探测回落），
    缺席时 Default 等效选项走两参形一轮直通、非 Default 分量一律 Err
    （ELLMError lecOther，fail-closed，杜绝静默丢选项）；
    旧实现经 WrapLegacyProvider 显式包装；REMOVAL_IN next-round 收紧为全 Err。 }
  ILLMProviderOpts = interface
    ['{A7C88801-0D22-4F18-9B02-C0DE888F0003}']
    function ChatCompletionOpts(const Messages: array of TMessage;
      const Tools: array of TToolSpec;
      const Options: TCompletionOptions): ILLMCompletion;
  end;

  { T-23 模型/推理强度选择面（可选能力面：真适配器与链实现）。
    缺席 = 不支持切换（fake/replay/自定义 provider）：调用方按 False 处置，
    记录选择但不假装切成功。SetModel 是实例模型的唯一写点——请求构造不再
    另写 Options.Model（避免两处写 model 的漂移面）。SetModel('') = 回落
    装配基线模型；SetReasoningEffort('') = 清空（不上送）。 }
  ILLMSelection = interface
    ['{A7C88801-0D22-4F18-9B03-C0DE888F0004}']
    procedure SetModel(const AModel: string);
    function GetModel: string;
    procedure SetReasoningEffort(const AEffort: string);
    function GetReasoningEffort: string;
  end;

  { 旧两参实现的显式 Opts 包装（无探测：调用方主动包装才具选项面；
    Default 等效选项转两参形，非 Default 分量即 Err，零静默丢选项；
    下一轮随两参形收紧；REMOVAL_IN next-round）。 }
  TLegacyProviderOptsAdapter = class(TInterfacedObject, TLLMProvider, ILLMProviderOpts,
    ILLMSelection)
  strict private
    FInner: TLLMProvider;
  public
    constructor Create(const AInner: TLLMProvider);
    procedure SetAPIKey(const Key: string);
    function APIKey: string;
    procedure SetKeyEnvName(const AName: string);
    function RefreshAPIKey: Boolean;
    procedure SetBaseURL(const URL: string);
    procedure SetModel(const AModel: string);
    function GetModel: string;
    procedure SetReasoningEffort(const AEffort: string);
    function GetReasoningEffort: string;
    function ChatCompletion(const Messages: array of TMessage;
      const Tools: array of TToolSpec): ILLMCompletion;
    function ChatCompletionOpts(const Messages: array of TMessage;
      const Tools: array of TToolSpec;
      const Options: TCompletionOptions): ILLMCompletion;
    function GetModels: specialize TArray<TLLMModel>;
  end;

{ 旧两参实现显式包装为 Opts 面（nil 即 nil，不抛；调用方具名持有）。
  所有权：适配器持有 inner 一份接口引用；以对象持有时经 .Free 释放
  （inner 由调用方原引用续管），以接口持有时按引用计数自动释放。 }
function WrapLegacyProvider(const AInner: TLLMProvider): TLegacyProviderOptsAdapter;

{ T-23 选择面单源：查询/应用均经 ILLMSelection 显式 `as`（无探测回落）。
  缺席返回 False（不抛）——调用方只记录、不伪装切换成功。 }
function TryGetProviderSelection(const AProvider: TLLMProvider;
  out AModel, AEffort: string): Boolean;
function ApplyProviderSelection(const AProvider: TLLMProvider;
  const AModel, AEffort: string): Boolean;

const
  { Temperature/TopP 未设置哨兵：不上送字段（勿臆造 0/1） }
  CTempUnset = -1.0;
  CTopPUnset = -1.0;
  { frequency/presence penalty 合法约 [-2,2]；哨兵远在区间外 }
  CPenaltyUnset = -999.0;
  { seed 哨兵：极大负数，避免与常见非负 seed 冲突 }
  CSeedUnset = Low(Int64);
  { T-P3 thinking 预算哨兵：0 = 不上送；值面等同 core CMaxTokensUnset(0)，
    本单元自立常量以免拉入 agent.base 依赖 }
  CThinkingBudgetUnset = 0;

function DefaultCompletionOptions: TCompletionOptions;
function CompletionOptions(const AModel: string; ATemperature: Double;
  AMaxTokens: Integer): TCompletionOptions;
{ 单签名判定：全域等于 Default（Model 空 + 哨兵/0/空分量）。 }
function CompletionOptionsIsDefault(const O: TCompletionOptions): Boolean;
function TemperatureIsSet(ATemperature: Double): Boolean;
function TopPIsSet(ATopP: Double): Boolean;
function PenaltyIsSet(APenalty: Double): Boolean;
function SeedIsSet(ASeed: Int64): Boolean;
{ T-P3/T-P9 哨兵谓词：不上送判定单源 }
function ReasoningEffortIsSet(const AEffort: string): Boolean;
function ThinkingBudgetIsSet(ABudget: Int64): Boolean;
function ReturnCitationsIsSet(AValue: Boolean): Boolean;
function UnsetToolChoice: TToolChoice;
function ToolChoiceAuto: TToolChoice;
function ToolChoiceNone: TToolChoice;
function ToolChoiceRequired: TToolChoice;
function ToolChoiceNamed(const AName: string): TToolChoice;
function ToolChoiceIsSet(const C: TToolChoice): Boolean;
function MakeStopSequences(const A0: string): TStopSequences; overload;
function MakeStopSequences(const A0, A1: string): TStopSequences; overload;
{ 斜杠安全：Base（可空→DefaultBase）+ PathSuffix（以 / 开头） }
function JoinProviderBaseURL(const ABase, ADefaultBase, APathSuffix: string): string;
function EmptyStreamDelta: TStreamDelta;
function LLMErrorCodeToStr(C: TLLMErrorCode): string;
function MapHttpStatusToLLMError(AStatus: Integer; const ABody: string): ELLMError; overload;
{ ARetryAfterMs < 0 = 无；≥0 写入 ELLMError.RetryAfterMs 并拼进 Message }
{ R-series T-PR5：context 结构化消歧（精确码白名单，裸 `context` 子串退役：
  旧 `Pos('context')` 误伤 "contextual help" 类文本；借 grok size/byte 分流，
  本函数只判 token 溢出，413 字节溢出由调用方走图像剥离提示——本仓对等面为
  T-PR7 remedy 注记，不在本函数内分流）。 }
function LLMBodyIsContextOverflow(const ABody: string): Boolean;
{ R-series T-PR5：终结例外表（provider 侧先拦截再委托 core，不碰 core：
  501/505 未实现、525/526 origin-TLS（借 grok edge_client）、408 超时归终结
  ——旧语义 501 进 lecTransport 必重试浪费、408 落 lecOther 恒终结但码错，
  本刀收敛为终结 + 正确码）。
  GW-T1：Grok should_retry 否决谓词见 LLMGrokStatusRetryable（状态表不分裂；
  0 即一票否决，缺席沿既有状态语义；429 无独立阈值，走通用 429 腿）。 }
function LLMStatusIsTerminalException(AStatus: Integer): Boolean;
function LLMGrokStatusRetryable(AStatus: Integer; AShouldRetryHint: Integer): Boolean;
function MapHttpStatusToLLMError(AStatus: Integer; const ABody: string;
  ARetryAfterMs: Int64): ELLMError; overload;
{ K70 活流头前重试：可重试状态分类——429 与整个 5xx；其余 4xx 终结。
  锚 core HttpStatusIsRetryable 语义 / grok-build RetryPolicy::server
  （429+5xx retryable，4xx terminal）；401 走 B8 认证刷新（单次），不进此预算。
  收敛归属：分类/退避/钳帽/延迟纯函数留本单元（分类委托 core，
  钳帽委托 core ClampHintMs，帽单源 CODE888_LLM_RETRY_CAP_MS），不拆 retry 新单元；
  执行循环在适配器/transport，本单元无 sleep/等待。 }
function LLMStatusIsRetryable(AStatus: Integer): Boolean;
{ R-series T-PR1 退避数学单源：指数 + 确定性 hash 抖动 ±10%（与旧 runtime
  BackoffMs 同构：同输入同输出，可复现；零随机源）。层级帽由调用方传入：
  头前快帽 10s（kLLMRetryCapMs）≤ turn 外帽（runtime 缺省 30s）≤ 总预算
  （core TRetryPolicy.Default.MaxTotalRetryMs 120s），书面见 CONTRACT §2.5。
  本函数为唯一退避实现；LLMRetryBackoffMs / TRuntimeRetry.BackoffMs 皆为薄转发。
  ACapMs ≤ 0 = 不限（上溢饱和 High(Int64)，不回绕）；其余与旧 runtime BackoffMs
  同构（含达半帽即跳帽的早封顶语义）。
  锚 codex backoff 指数序 + opencode ±20% 抖动形（本仓取 ±10% 确定性）。 }
function LLMBackoffCoreMs(AAttempt: Integer; ABaseMs, ACapMs: Int64): Int64;
{ K70 指数退避：薄转发 LLMBackoffCoreMs（快帽 kLLMRetryCapMs=10s；含 ±10%
  确定性抖动，R-series T-PR1 由“无抖动”收敛，缺省数值 10s 不动）。
  锚 codex backoff 指数序 + MAX_CONNECTION_RETRY_DELAY 封顶 }
function LLMRetryBackoffMs(AAttempt: Integer; ABaseMs: Int64): Int64;
{ K75 帽策略单一源：提示值统一钳到 kLLMRetryCapMs（流路径延迟函数与
  runtime 异常路径共用；<0 = 无提示原样通过）。防服务端长窗静默冻结
  （舒适优先：>10s 窗口宁可烧预算不冻结 UI） }
function LLMClampRetryHintMs(ARetryAfterMs: Int64): Int64;
{ K74 头前 Retry-After 尊重：提示 ≥0 优先于指数退避并与退避同帽收敛
  （防服务端长窗静默冻结）；<0 = 无提示回退计算退避。
  锚 codex err.retry_delay().unwrap_or_else(backoff) / opencode 头链 cap }
function LLMStreamRetryDelayMs(AAttempt: Integer; ABaseMs,
  ARetryAfterMs: Int64): Int64;
{ Q-series Q-T4 预算尝试数单源：流式总上限 (A+1)×(R+1)（A=adapter 头前泵缺省 2，
  R=runtime 机缺省 2，缺省 9）、非流式 R+1（缺省 3）；负值钳 0。
  锚 R-series T-PR3 公式书面（CONTRACT §2.5）；本函数为唯一函数载体，
  check-duplication 规则 14 钉死 owner。 }
function BudgetTotalAttempts(AAdapterMax, ARuntimeMax: Integer;
  AStreamed: Boolean): Integer;
{ P2 采样门面：token 粗估经 provider 门面访问（单源仍在 provider.sampling；
  runtime.compact/ops 经此转发，不再直连子单元；const 零拷贝，无堆分配） }
function ProviderEstimateMessageTokens(const AMsgs: array of TMessage): Int64;

{ 单签名收敛入口（P1/Provider-single）：Messages/Tools/Options 三参唯一主路；
  经显式 `as` 取 Opts 面（无 QueryInterface 探测回落）；缺席 Opts 面时
  Default 等效选项走两参形一轮直通（保 compact 摘要等无选项调用回兼容），
  非 Default 分量一律 Err（ELLMError lecOther，fail-closed，杜绝静默丢选项）；
  下一轮收紧为缺席全 Err；REMOVAL_IN next-round。
  收敛：本单元无第二 ProviderChatCompletion 重载、无 registry/retry 新单元；
  两参旧形仅接口 deprecated 方法（外部表面一轮薄转发）。
  哨兵不上送由编码器保证。零拷贝：const 入参 + 接口引用；无堆分配。
  nil Provider 抛 EInvalidArgument。 }
function ProviderChatCompletion(const Provider: TLLMProvider;
  const Messages: array of TMessage; const Tools: array of TToolSpec;
  const Options: TCompletionOptions): ILLMCompletion;

{ B8 401 刷新原语（openai/anthropic 共用单源）：AKeyEnvName 为空 → False；
  重读 env 为空或与 AOldKey 相同 → False；否则出新值返 True。空值不算刷新
  （env 被删 = 凭证消失，重试无意义，终态点名 env 更诚实）。 }
function TryRefreshAPIKey(const AKeyEnvName, AOldKey: string;
  out ANewKey: string): Boolean;

{ 收敛归属：注册表留本单元（GRegistry 数组增/覆/查），不拆 registry 新单元；
  同名覆盖，未注册 Resolve 抛 EInvalidArgument。 }
procedure RegisterProvider(const Name: string; const Provider: TLLMProvider);
function ResolveProvider(const Name: string): TLLMProvider;
function ProviderRegistered(const Name: string): Boolean;
procedure ClearProviderRegistry;
function DrainCompletion(const Comp: ILLMCompletion): specialize TArray<TStreamDelta>;

implementation
uses
  code888.version,
  code888.provider.sampling,
  code888.provider.gateway;

type
  TProviderEntry = record
    Name: string;
    Provider: TLLMProvider;
  end;

var
  GRegistry: array of TProviderEntry;

constructor ELLMError.CreateEx(ACode: TLLMErrorCode; const AMsg: string);
begin
  inherited Create(AMsg);
  FCode := ACode;
  FRetryAfterMs := -1;
end;

constructor ELLMError.CreateExRetry(ACode: TLLMErrorCode; const AMsg: string;
  ARetryAfterMs: Int64);
begin
  inherited Create(AMsg);
  FCode := ACode;
  FRetryAfterMs := ARetryAfterMs;
end;

function DefaultCompletionOptions: TCompletionOptions;
begin
  Result.Model := '';
  Result.Temperature := CTempUnset;
  Result.MaxTokens := 0;
  Result.ToolChoice := UnsetToolChoice;
  Result.TopP := CTopPUnset;
  Result.Stop := nil;
  Result.Seed := CSeedUnset;
  Result.FrequencyPenalty := CPenaltyUnset;
  Result.PresencePenalty := CPenaltyUnset;
  Result.TopK := 0;
  Result.ReasoningEffort := '';
  Result.ThinkingBudgetTokens := CThinkingBudgetUnset;
  Result.ReturnCitations := False;
end;

function CompletionOptions(const AModel: string; ATemperature: Double;
  AMaxTokens: Integer): TCompletionOptions;
begin
  Result := DefaultCompletionOptions;
  Result.Model := AModel;
  Result.Temperature := ATemperature;
  Result.MaxTokens := AMaxTokens;
end;

function CompletionOptionsIsDefault(const O: TCompletionOptions): Boolean;
begin
  Result := (O.Model = '') and (O.Temperature = CTempUnset) and
    (O.MaxTokens = 0) and (O.ToolChoice.Kind = tckUnset) and
    (O.TopP = CTopPUnset) and (Length(O.Stop) = 0) and
    (O.Seed = CSeedUnset) and (O.FrequencyPenalty = CPenaltyUnset) and
    (O.PresencePenalty = CPenaltyUnset) and (O.TopK = 0) and
    (O.ReasoningEffort = '') and
    (O.ThinkingBudgetTokens = CThinkingBudgetUnset) and
    (not O.ReturnCitations);
end;

function ProviderChatCompletion(const Provider: TLLMProvider;
  const Messages: array of TMessage; const Tools: array of TToolSpec;
  const Options: TCompletionOptions): ILLMCompletion;
var
  LOpts: ILLMProviderOpts;
begin
  if Provider = nil then
    raise EInvalidArgument.Create(
      'ProviderChatCompletion: nil provider rejected');
  { 唯一主路：显式取 Opts 面（无探测回落）；缺席时 Default 等效直通两参形
    一轮（compact 摘要等无选项调用回兼容），非 Default 即 Err；
    下一轮收紧为缺席全 Err；REMOVAL_IN next-round。 }
  try
    LOpts := Provider as ILLMProviderOpts;
  except
    LOpts := nil;
  end;
  if Assigned(LOpts) then
    Exit(LOpts.ChatCompletionOpts(Messages, Tools, Options));
  if CompletionOptionsIsDefault(Options) then
    Exit(Provider.ChatCompletion(Messages, Tools));
  raise ELLMError.CreateEx(lecOther,
    'ProviderChatCompletion: provider lacks ILLMProviderOpts ' +
    '(non-default options rejected)');
end;

constructor TLegacyProviderOptsAdapter.Create(const AInner: TLLMProvider);
begin
  inherited Create;
  FInner := AInner;
end;

procedure TLegacyProviderOptsAdapter.SetAPIKey(const Key: string);
begin
  if FInner <> nil then
    FInner.SetAPIKey(Key);
end;

function TLegacyProviderOptsAdapter.APIKey: string;
begin
  if FInner <> nil then
    Result := FInner.APIKey
  else
    Result := '';
end;

procedure TLegacyProviderOptsAdapter.SetKeyEnvName(const AName: string);
begin
  if FInner <> nil then
    FInner.SetKeyEnvName(AName);
end;

function TLegacyProviderOptsAdapter.RefreshAPIKey: Boolean;
begin
  if FInner <> nil then
    Result := FInner.RefreshAPIKey
  else
    Result := False;
end;

procedure TLegacyProviderOptsAdapter.SetBaseURL(const URL: string);
begin
  if FInner <> nil then
    FInner.SetBaseURL(URL);
end;

procedure TLegacyProviderOptsAdapter.SetModel(const AModel: string);
var
  Sel: ILLMSelection;
begin
  if (FInner <> nil) and (FInner.QueryInterface(ILLMSelection, Sel) = 0) then
    Sel.SetModel(AModel);
end;

function TLegacyProviderOptsAdapter.GetModel: string;
var
  Sel: ILLMSelection;
begin
  if (FInner <> nil) and (FInner.QueryInterface(ILLMSelection, Sel) = 0) then
    Result := Sel.GetModel
  else
    Result := '';
end;

procedure TLegacyProviderOptsAdapter.SetReasoningEffort(const AEffort: string);
var
  Sel: ILLMSelection;
begin
  if (FInner <> nil) and (FInner.QueryInterface(ILLMSelection, Sel) = 0) then
    Sel.SetReasoningEffort(AEffort);
end;

function TLegacyProviderOptsAdapter.GetReasoningEffort: string;
var
  Sel: ILLMSelection;
begin
  if (FInner <> nil) and (FInner.QueryInterface(ILLMSelection, Sel) = 0) then
    Result := Sel.GetReasoningEffort
  else
    Result := '';
end;

function TLegacyProviderOptsAdapter.ChatCompletion(
  const Messages: array of TMessage;
  const Tools: array of TToolSpec): ILLMCompletion;
begin
  if FInner = nil then
    raise EInvalidArgument.Create(
      'TLegacyProviderOptsAdapter: nil inner provider rejected');
  Result := FInner.ChatCompletion(Messages, Tools);
end;

function TLegacyProviderOptsAdapter.ChatCompletionOpts(
  const Messages: array of TMessage; const Tools: array of TToolSpec;
  const Options: TCompletionOptions): ILLMCompletion;
begin
  if FInner = nil then
    raise EInvalidArgument.Create(
      'TLegacyProviderOptsAdapter: nil inner provider rejected');
  if CompletionOptionsIsDefault(Options) then
    Exit(FInner.ChatCompletion(Messages, Tools));
  raise ELLMError.CreateEx(lecOther,
    'TLegacyProviderOptsAdapter: non-default options rejected ' +
    '(legacy provider has no options surface)');
end;

function TLegacyProviderOptsAdapter.GetModels: specialize TArray<TLLMModel>;
begin
  if FInner <> nil then
    Result := FInner.GetModels
  else
    Result := nil;
end;

function WrapLegacyProvider(const AInner: TLLMProvider): TLegacyProviderOptsAdapter;
begin
  if AInner = nil then
    Exit(nil);
  Result := TLegacyProviderOptsAdapter.Create(AInner);
end;

function TemperatureIsSet(ATemperature: Double): Boolean;
begin
  { 哨兵视为未设置；合法温度通常 ≥ 0 }
  Result := ATemperature >= 0.0;
end;

function PenaltyIsSet(APenalty: Double): Boolean;
begin
  Result := APenalty > (CPenaltyUnset + 1.0);
end;

function SeedIsSet(ASeed: Int64): Boolean;
begin
  Result := ASeed <> CSeedUnset;
end;

function ReasoningEffortIsSet(const AEffort: string): Boolean;
begin
  Result := AEffort <> '';
end;

function ThinkingBudgetIsSet(ABudget: Int64): Boolean;
begin
  Result := ABudget <> CThinkingBudgetUnset;
end;

function ReturnCitationsIsSet(AValue: Boolean): Boolean;
begin
  Result := AValue;
end;

function TopPIsSet(ATopP: Double): Boolean;
begin
  Result := ATopP >= 0.0;
end;

function MakeStopSequences(const A0: string): TStopSequences;
begin
  Result := nil;
  SetLength(Result, 1);
  Result[0] := A0;
end;

function MakeStopSequences(const A0, A1: string): TStopSequences;
begin
  Result := nil;
  SetLength(Result, 2);
  Result[0] := A0;
  Result[1] := A1;
end;

function JoinProviderBaseURL(const ABase, ADefaultBase, APathSuffix: string): string;
var
  Base, Suffix: string;
begin
  if ABase <> '' then
    Base := ABase
  else
    Base := ADefaultBase;
  while (Length(Base) > 0) and (Base[Length(Base)] = '/') do
    SetLength(Base, Length(Base) - 1);
  Suffix := APathSuffix;
  if (Length(Suffix) = 0) or (Suffix[1] <> '/') then
    Suffix := '/' + Suffix;
  Result := Base + Suffix;
end;

function UnsetToolChoice: TToolChoice;
begin
  Result.Kind := tckUnset;
  Result.Name := '';
end;

function ToolChoiceAuto: TToolChoice;
begin
  Result.Kind := tckAuto;
  Result.Name := '';
end;

function ToolChoiceNone: TToolChoice;
begin
  Result.Kind := tckNone;
  Result.Name := '';
end;

function ToolChoiceRequired: TToolChoice;
begin
  Result.Kind := tckRequired;
  Result.Name := '';
end;

function ToolChoiceNamed(const AName: string): TToolChoice;
begin
  Result.Kind := tckNamed;
  Result.Name := AName;
end;

function ToolChoiceIsSet(const C: TToolChoice): Boolean;
begin
  Result := C.Kind <> tckUnset;
end;

function EmptyStreamDelta: TStreamDelta;
begin
  Result.Kind := sdkTextDelta;
  Result.BlockId := '';
  Result.Text := '';
  Result.ToolId := '';
  Result.ToolName := '';
  Result.ToolIndex := -1;
  Result.ToolArgsFrag := '';
  Result.ToolInput := '';
  Result.FinishReason := frUnknown;
  Result.Usage := EmptyUsage;
  Result.HasUsage := False;
  Result.ErrorCode := '';
  Result.ErrorMessage := '';
  Result.Done := False;
end;

function LLMErrorCodeToStr(C: TLLMErrorCode): string;
begin
  case C of
    lecUnauthorized: Result := 'unauthorized';
    lecRateLimited: Result := 'rate_limited';
    lecContextOverflow: Result := 'context_overflow';
    lecProtocolMalformed: Result := 'protocol_malformed';
    lecCancelled: Result := 'cancelled';
    lecTransport: Result := 'transport';
    lecOther: Result := 'other';
  end;
end;

function MapHttpStatusToLLMError(AStatus: Integer; const ABody: string): ELLMError;
begin
  Result := MapHttpStatusToLLMError(AStatus, ABody, -1);
end;

function LLMStatusIsTerminalException(AStatus: Integer): Boolean;
begin
  Result := (AStatus = 408) or (AStatus = 501) or (AStatus = 505) or
    (AStatus = 525) or (AStatus = 526);
end;

function LLMBodyIsContextOverflow(const ABody: string): Boolean;
var
  L: string;
begin
  L := LowerCase(ABody);
  { bare max_tokens/token-limit retired: param-validation 400s must not map to overflow }
  Result := (Pos('context_length', L) > 0) or
    (Pos('context length', L) > 0) or
    (Pos('context_window', L) > 0) or
    (Pos('context window', L) > 0) or
    (Pos('too many tokens', L) > 0) or
    ((Pos('invalid_request_error', L) > 0) and (Pos('context', L) > 0));
end;

function LLMStatusIsRetryable(AStatus: Integer): Boolean;
begin
  { K86 单源：委托 core HttpStatusIsRetryable（decorator 导出面）——
    消除双实现漂移（原手写 429+5xx 与 core 同语义）。回绕防御：
    越界 Integer 转 THttpStatus(UInt16) 前拦截，负值/大值恒终结。
    R-series T-PR5 例外表 provider 侧先拦截（映射侧同形）：501/505/525/526
    在 core 侧属 5xx 可重试，本仓收敛为终结——泵侧（adaptercommon 头前泵）
    fail-fast 不烧预算；core 链（新栈非生产路径）保持 core 语义。 }
  if (AStatus < 0) or (AStatus > High(THttpStatus)) then
    Exit(False);
  if LLMStatusIsTerminalException(AStatus) then
    Exit(False);
  Result := HttpStatusIsRetryable(THttpStatus(AStatus));
end;

function LLMGrokStatusRetryable(AStatus: Integer; AShouldRetryHint: Integer): Boolean;
begin
  { GW-T1：Grok 否决腿生产载体——ClassifyGrokError 薄转发（0 即一票否决；
    缺席 -1 沿既有状态语义；状态表不分裂，429 无独立阈值）。
    调用方：OpenStreamWithRetry 头前泵经 Grok 适配器覆写谓词（见 adaptercommon）。 }
  Result := ClassifyGrokError(LLMStatusIsRetryable(AStatus), AShouldRetryHint);
end;

const
  kLLMRetryCapMs = CODE888_LLM_RETRY_CAP_MS;   { K70/K74 共享封顶：退避与 Retry-After 提示同帽；单源 CODE888_LLM_RETRY_CAP_MS }

function LLMBackoffCoreMs(AAttempt: Integer; ABaseMs, ACapMs: Int64): Int64;
var
  Delay: Int64;
  I: Integer;
  U: UInt64;
  LFrac: Double;
const
  CTWO_POW_64: Double = 18446744073709551616.0;
  kJitterFrac = 0.1;
begin
  if AAttempt < 1 then
    AAttempt := 1;
  if ABaseMs < 0 then
    ABaseMs := 0;
  if ACapMs < 0 then
    ACapMs := 0;
  Delay := ABaseMs;
  for I := 1 to AAttempt - 1 do
  begin
    { 循环内钳帽：先溢出后钳会绕回负值（大 ABaseMs 直透负退避）；
      达半帽即跳帽（与旧 runtime BackoffMs 同构：早封顶语义） }
    if (ACapMs > 0) and (Delay > ACapMs div 2) then
    begin
      Delay := ACapMs;
      Break;
    end;
    if Delay > High(Int64) div 2 then
    begin
      Delay := High(Int64);
      Break;
    end;
    Delay := Delay * 2;
    if (ACapMs > 0) and (Delay > ACapMs) then
    begin
      Delay := ACapMs;
      Break;
    end;
  end;
  if Delay <= 0 then
    Exit(Delay);
  { 抖动输入饱和：Delay ≤ High 恒成立（循环内已防 doubling 上溢）；
    钳到 High div 2 使 ×1.1 仍在 Int64 内，Round 永不上溢 }
  if Delay > High(Int64) div 2 then
    Delay := High(Int64) div 2;
  { 确定性抖动 ±10%（旧 runtime 构造单源化：attempt×Delay 混合 hash 取分率；
    同输入同输出，门测可复现；零随机源，不触平台 RNG） }
  U := QWord(AAttempt) * 2654435761 xor QWord(Delay) * QWord(6364136223846793005);
  LFrac := (1.0 - kJitterFrac) + (2.0 * kJitterFrac) * (U / CTWO_POW_64);
  Result := Round(Delay * LFrac);
  if Result < 0 then Result := 0;
  if (ACapMs > 0) and (Result > ACapMs) then Result := ACapMs;
end;

function LLMRetryBackoffMs(AAttempt: Integer; ABaseMs: Int64): Int64;
begin
  { R-series T-PR1 薄转发：快帽层唯一入口；抖动 ±10% 由单源给出 }
  Result := LLMBackoffCoreMs(AAttempt, ABaseMs, kLLMRetryCapMs);
end;

function LLMClampRetryHintMs(ARetryAfterMs: Int64): Int64;
begin
  { K82 反哺单点：钳帽语义（负哨兵透传/超帽收敛）下沉 core ClampHintMs }
  Result := ClampHintMs(ARetryAfterMs, kLLMRetryCapMs);
end;

function LLMStreamRetryDelayMs(AAttempt: Integer; ABaseMs,
  ARetryAfterMs: Int64): Int64;
begin
  if ARetryAfterMs < 0 then
    Exit(LLMRetryBackoffMs(AAttempt, ABaseMs));
  Result := LLMClampRetryHintMs(ARetryAfterMs);
end;

function BudgetTotalAttempts(AAdapterMax, ARuntimeMax: Integer;
  AStreamed: Boolean): Integer;
begin
  if AAdapterMax < 0 then
    AAdapterMax := 0;
  if ARuntimeMax < 0 then
    ARuntimeMax := 0;
  if AStreamed then
    Result := (AAdapterMax + 1) * (ARuntimeMax + 1)
  else
    Result := ARuntimeMax + 1;
end;

function ProviderEstimateMessageTokens(const AMsgs: array of TMessage): Int64;
begin
  { P2 门面薄转发：实现零重复，单源 provider.sampling }
  Result := code888.provider.sampling.EstimateMessageTokens(AMsgs);
end;

function TryRefreshAPIKey(const AKeyEnvName, AOldKey: string;
  out ANewKey: string): Boolean;
begin
  ANewKey := AOldKey;
  Result := False;
  if AKeyEnvName = '' then
    Exit;
  ANewKey := GetEnv(AKeyEnvName);
  Result := (ANewKey <> '') and (ANewKey <> AOldKey);
  if not Result then
    ANewKey := AOldKey;
end;

function MapHttpStatusToLLMError(AStatus: Integer; const ABody: string;
  ARetryAfterMs: Int64): ELLMError;
var
  Msg: string;
begin
  { GW-T1 判定序书面：B8(401) → FreeTier(403指纹) → Gemini/Grok(内容/否决) → 通用映射。
    B8 由调用方 AuthRefreshOnce 前置（本函数只见 401 终态）；FreeTier 经
    ClassifyGatewayError + GatewayVerdictToRetryable 单源；Gemini SAFETY 等
    finish/block 词表由解码点经 ClassifyGeminiError 消费（本函数不判 body
    finish 串，不立第二正则）；Grok should_retry 否决由 LLMGrokStatusRetryable
    在重试谓词消费（本函数不吞 hint）。 }
  Msg := 'HTTP ' + IntToStr(AStatus);
  if ABody <> '' then
  begin
    { T-PR5 body 截断（借 opencode BODY_LIMIT 500；本单元此前全文拼 body）；
      429 hint 后缀拼在截断后，hint 不丢。 }
    if Length(ABody) > 500 then
      Msg := Msg + ': ' + Copy(ABody, 1, 500) + '…[truncated]'
    else
      Msg := Msg + ': ' + ABody;
  end;
  if (AStatus = 429) and (ARetryAfterMs >= 0) then
    Msg := Msg + ' [retry_after_ms=' + IntToStr(ARetryAfterMs) + ']';
  if AStatus = 401 then
    Result := ELLMError.CreateEx(lecUnauthorized, Msg)
  else if (AStatus = 403) and GatewayVerdictToRetryable(
    ClassifyGatewayError(AStatus, ABody, ARetryAfterMs).Verdict) then
  begin
    { Q-series Q-T1 网关闭环：403-FreeTier 指纹体经 verdict 单源判为可重试
      即映射为 lecTransport（原文透传 + 轮换后缀，不丢指纹；401 仍走 B8
      前置——401 分支在上，此处只见非 401 的 403；判定走 Classify +
      VerdictToRetryable 单源，不直调 GatewayIsFreeTier，防两处漂移；
      fallback 链按既有可重试语义自动切下一家，轮换执行沿 T-PR4b 名单链；
      core 切换谓词见 fallback.pas ShouldFailover 首错即切，retry 在内层
      各成员独立烧预算，门测如实 pin 尝试数）。 }
    Msg := Msg + ' ' + GatewayRotateHint;
    Result := ELLMError.CreateExRetry(lecTransport, Msg, ARetryAfterMs);
  end
  else if AStatus = 429 then
  begin
    { T-PR5 消歧（借 grok is_context_length_error）：429 + hint 无 size 码
      不判 overflow——先判 size，再判 429。 }
    if LLMBodyIsContextOverflow(ABody) and (ARetryAfterMs < 0) then
      Result := ELLMError.CreateEx(lecContextOverflow, Msg)
    else if ARetryAfterMs >= 0 then
      Result := ELLMError.CreateExRetry(lecRateLimited, Msg, ARetryAfterMs)
    else
      Result := ELLMError.CreateEx(lecRateLimited, Msg);
  end
  else if (AStatus = 400) and LLMBodyIsContextOverflow(ABody) then
    Result := ELLMError.CreateEx(lecContextOverflow, Msg)
  else if LLMStatusIsTerminalException(AStatus) then
  begin
    if AStatus = 408 then
      Result := ELLMError.CreateEx(lecTransport, Msg)
    else
      Result := ELLMError.CreateEx(lecOther, Msg);
  end
  else if AStatus >= 500 then
    Result := ELLMError.CreateEx(lecTransport, Msg)
  else
    Result := ELLMError.CreateEx(lecOther, Msg);
end;

constructor TBufferedCompletion.Create(const ADeltas: array of TStreamDelta);
var
  I: Integer;
begin
  inherited Create;
  FIndex := 0;
  FCancelled := False;
  FCancelEmitted := False;
  SetLength(FDeltas, Length(ADeltas));
  for I := 0 to High(ADeltas) do
    FDeltas[I] := ADeltas[I];
end;

function TBufferedCompletion.NextDelta(out Delta: TStreamDelta): Boolean;
begin
  if FIndex > High(FDeltas) then
  begin
    Delta := EmptyStreamDelta;
    Exit(False);
  end;
  if FCancelled then
  begin
    if FCancelEmitted then
    begin
      Delta := EmptyStreamDelta;
      Exit(False);
    end;
    FCancelEmitted := True;
    Delta := EmptyStreamDelta;
    Delta.Kind := sdkMessageEnd;
    Delta.FinishReason := frCancelled;
    Delta.Done := True;
    Exit(True);
  end;
  Delta := FDeltas[FIndex];
  Inc(FIndex);
  Result := True;
end;

procedure TBufferedCompletion.Cancel;
begin
  FCancelled := True;
end;

procedure RegisterProvider(const Name: string; const Provider: TLLMProvider);
var
  I, N: Integer;
  Key: string;
begin
  if Provider = nil then
    raise EInvalidArgument.Create('RegisterProvider: provider is nil');
  Key := LowerCase(Name);
  for I := 0 to High(GRegistry) do
  begin
    if GRegistry[I].Name = Key then
    begin
      GRegistry[I].Provider := Provider;
      Exit;
    end;
  end;
  N := Length(GRegistry);
  SetLength(GRegistry, N + 1);
  GRegistry[N].Name := Key;
  GRegistry[N].Provider := Provider;
end;

function ResolveProvider(const Name: string): TLLMProvider;
var
  I: Integer;
  Key: string;
begin
  Key := LowerCase(Name);
  for I := 0 to High(GRegistry) do
    if GRegistry[I].Name = Key then
      Exit(GRegistry[I].Provider);
  raise EInvalidArgument.Create('ResolveProvider: unknown provider "' + Name + '"');
end;

function ProviderRegistered(const Name: string): Boolean;
var
  I: Integer;
  Key: string;
begin
  Key := LowerCase(Name);
  Result := False;
  for I := 0 to High(GRegistry) do
    if GRegistry[I].Name = Key then
      Exit(True);
end;

procedure ClearProviderRegistry;
begin
  SetLength(GRegistry, 0);
end;

function TryGetProviderSelection(const AProvider: TLLMProvider;
  out AModel, AEffort: string): Boolean;
var
  Sel: ILLMSelection;
begin
  AModel := '';
  AEffort := '';
  if AProvider = nil then
    Exit(False);
  if AProvider.QueryInterface(ILLMSelection, Sel) <> 0 then
    Exit(False);
  AModel := Sel.GetModel;
  AEffort := Sel.GetReasoningEffort;
  Result := True;
end;

function ApplyProviderSelection(const AProvider: TLLMProvider;
  const AModel, AEffort: string): Boolean;
var
  Sel: ILLMSelection;
begin
  if AProvider = nil then
    Exit(False);
  if AProvider.QueryInterface(ILLMSelection, Sel) <> 0 then
    Exit(False);
  { 空串 = 回落 provider 装配基线（与配置键 '' 同义），非空 = 显式选择。 }
  Sel.SetModel(AModel);
  Sel.SetReasoningEffort(AEffort);
  Result := True;
end;

function DrainCompletion(const Comp: ILLMCompletion): specialize TArray<TStreamDelta>;
var
  D: TStreamDelta;
  N: Integer;
begin
  Result := nil;
  if Comp = nil then
    Exit;
  N := 0;
  while Comp.NextDelta(D) do
  begin
    SetLength(Result, N + 1);
    Result[N] := D;
    Inc(N);
  end;
end;

initialization
  SetLength(GRegistry, 0);

finalization
  ClearProviderRegistry;

end.
