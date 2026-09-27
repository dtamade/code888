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

  { 旧两参实现的显式 Opts 包装（无探测：调用方主动包装才具选项面；
    Default 等效选项转两参形，非 Default 分量即 Err，零静默丢选项；
    下一轮随两参形收紧；REMOVAL_IN next-round）。 }
  TLegacyProviderOptsAdapter = class(TInterfacedObject, TLLMProvider, ILLMProviderOpts)
  strict private
    FInner: TLLMProvider;
  public
    constructor Create(const AInner: TLLMProvider);
    procedure SetAPIKey(const Key: string);
    function APIKey: string;
    procedure SetKeyEnvName(const AName: string);
    function RefreshAPIKey: Boolean;
    procedure SetBaseURL(const URL: string);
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

const
  { Temperature/TopP 未设置哨兵：不上送字段（勿臆造 0/1） }
  CTempUnset = -1.0;
  CTopPUnset = -1.0;
  { frequency/presence penalty 合法约 [-2,2]；哨兵远在区间外 }
  CPenaltyUnset = -999.0;
  { seed 哨兵：极大负数，避免与常见非负 seed 冲突 }
  CSeedUnset = Low(Int64);

function DefaultCompletionOptions: TCompletionOptions;
function CompletionOptions(const AModel: string; ATemperature: Double;
  AMaxTokens: Integer): TCompletionOptions;
{ 单签名判定：全域等于 Default（Model 空 + 哨兵/0/空分量）。 }
function CompletionOptionsIsDefault(const O: TCompletionOptions): Boolean;
function TemperatureIsSet(ATemperature: Double): Boolean;
function TopPIsSet(ATopP: Double): Boolean;
function PenaltyIsSet(APenalty: Double): Boolean;
function SeedIsSet(ASeed: Int64): Boolean;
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
function MapHttpStatusToLLMError(AStatus: Integer; const ABody: string;
  ARetryAfterMs: Int64): ELLMError; overload;
{ K70 活流头前重试：可重试状态分类——429 与整个 5xx；其余 4xx 终结。
  锚 core HttpStatusIsRetryable 语义 / grok-build RetryPolicy::server
  （429+5xx retryable，4xx terminal）；401 走 B8 认证刷新（单次），不进此预算。
  收敛归属：分类/退避/钳帽/延迟纯函数留本单元（分类委托 core，
  钳帽委托 core ClampHintMs，帽单源 CODE888_LLM_RETRY_CAP_MS），不拆 retry 新单元；
  执行循环在适配器/transport，本单元无 sleep/等待。 }
function LLMStatusIsRetryable(AStatus: Integer): Boolean;
{ K70 指数退避：ABaseMs·2^(AAttempt-1)，单次封顶 10s（防服务端长等与
  位移溢出）。锚 codex backoff 指数序 + MAX_CONNECTION_RETRY_DELAY 封顶；
  jitter 防惊群对单用户 agent 价值低，v1 不做 }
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
  code888.provider.sampling;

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
    (O.PresencePenalty = CPenaltyUnset) and (O.TopK = 0);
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

function LLMStatusIsRetryable(AStatus: Integer): Boolean;
begin
  { K86 单源：委托 core HttpStatusIsRetryable（decorator 导出面）——
    消除双实现漂移（原手写 429+5xx 与 core 同语义）。回绕防御：
    越界 Integer 转 THttpStatus(UInt16) 前拦截，负值/大值恒终结 }
  if (AStatus < 0) or (AStatus > High(THttpStatus)) then
    Exit(False);
  Result := HttpStatusIsRetryable(THttpStatus(AStatus));
end;

const
  kLLMRetryCapMs = CODE888_LLM_RETRY_CAP_MS;   { K70/K74 共享封顶：退避与 Retry-After 提示同帽；单源 CODE888_LLM_RETRY_CAP_MS }

function LLMRetryBackoffMs(AAttempt: Integer; ABaseMs: Int64): Int64;
var
  Shift, I: Integer;
begin
  if AAttempt < 1 then
    AAttempt := 1;
  if ABaseMs < 0 then
    ABaseMs := 0;
  Shift := AAttempt - 1;
  if Shift > 20 then
    Shift := 20;   { 防位移溢出；cap 兜底 }
  Result := ABaseMs;
  for I := 1 to Shift do
  begin
    { 循环内钳帽：先溢出后钳会绕回负值（大 ABaseMs 直透负退避） }
    if Result > kLLMRetryCapMs div 2 then
    begin
      Result := kLLMRetryCapMs;
      Exit;
    end;
    Result := Result * 2;
  end;
  if Result > kLLMRetryCapMs then
    Result := kLLMRetryCapMs;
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
  Msg := 'HTTP ' + IntToStr(AStatus);
  if ABody <> '' then
    Msg := Msg + ': ' + ABody;
  if (AStatus = 429) and (ARetryAfterMs >= 0) then
    Msg := Msg + ' [retry_after_ms=' + IntToStr(ARetryAfterMs) + ']';
  if AStatus = 401 then
    Result := ELLMError.CreateEx(lecUnauthorized, Msg)
  else if AStatus = 429 then
  begin
    if ARetryAfterMs >= 0 then
      Result := ELLMError.CreateExRetry(lecRateLimited, Msg, ARetryAfterMs)
    else
      Result := ELLMError.CreateEx(lecRateLimited, Msg);
  end
  else if (AStatus = 400) and (
    (Pos('context', LowerCase(ABody)) > 0) or
    (Pos('context_length', LowerCase(ABody)) > 0) or
    (Pos('token limit', LowerCase(ABody)) > 0) or
    (Pos('too many tokens', LowerCase(ABody)) > 0)) then
    Result := ELLMError.CreateEx(lecContextOverflow, Msg)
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
  if FIndex > High(FDeltas) then
  begin
    Delta := EmptyStreamDelta;
    Exit(False);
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
