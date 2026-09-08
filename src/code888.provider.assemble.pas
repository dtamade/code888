unit code888.provider.assemble;

{**
 * S25 — provider 装配点：环境变量驱动解析默认 provider。
 *
 * 前缀契约（env-secrets-draft.md §1）：供应商 env 统一 `CODE888_<VENDOR>_`。
 * 优先级：
 *   1. CODE888_CLAUDE_API_KEY      → anthropic（模型 CODE888_CLAUDE_MODEL，缺省 claude-sonnet-4）
 *   2. CODE888_OPENAI_API_KEY      → openai_compat（模型 CODE888_OPENAI_MODEL 缺省 gpt-4o-mini；
 *                                    base URL CODE888_OPENAI_BASE_URL 可覆写）
 *   3. 两者皆无                    → fake（零网络默认，TUI 首跑可直接演示）
 *
 * 与 cli/server 的 fake-兜底语义一致；TUI 与后续 CLI 真跑共用此装配点。
 * 禁止 uses FPC SysUtils。
 * 漂移修复 2026-08-16：原读裸 ANTHROPIC_*/OPENAI_*，与 doctor 的 CODE888_* 检查不一致。
 *}

{$mode objfpc}{$H+}

interface

uses
  code888.provider,
  code888.config,
  nextpas.core.base,
  nextpas.core.agent.intf,
  nextpas.core.agent.base,
  code888.version;

function ResolveConfiguredProvider: TLLMProvider;
{ C2-C4: IAgentProvider 韧性链装配（throttle→retry→fallback→hedge 外到内）。
  需 core worktree 在 -Fu。TLLMProvider 旧栈因类型不兼容 BLOCKED，见实现注释 }
function AssembleResilientAgentProvider(const ACfg: TConfig;
  const AChain: array of IAgentProvider
  ): IAgentProvider;

implementation

uses
  nextpas.core.os.env,
  nextpas.core.http.base,
  { client 单元直连（仅 io/net/tls/http 基础接口）；聚合单元 impl.h1
    会拉 server conn 链 → math.scalar（main 在途改动暂不可编译，绕开） }
  nextpas.core.http.impl.h1.client,
  nextpas.core.agent.clock,
  nextpas.core.agent.retry,
  nextpas.core.agent.throttle,
  nextpas.core.agent.fallback,
  nextpas.core.agent.hedge,
  nextpas.core.text.conv,
  code888.provider.transport,
  code888.provider.fake,
  code888.provider.http,
  code888.provider.anthropic,
  code888.provider.openai,
  code888.provider.responses;

{ 刀 56：env 装配的真 provider 注入生产 H1 transport——修复既有缺口
  （此前 env 配 KEY 后 provider 无 transport 必失败，真 HTTP 出站不可达；
  门测走 scripted/canned 不经此）。默认选项 + 30s 超时/10s 连接超时 }
function DefaultLLMTransport: ILLMTransport;
var
  Opts: TH1ClientTransportOptions;
begin
  Opts := Default(TH1ClientTransportOptions);
  Opts.Timeout := 30000;
  Opts.ConnectTimeout := 10000;
  Result := THttpLLMTransport.Create(NewH1ClientTransport(Opts));
end;

function ResolveConfiguredProvider: TLLMProvider;
var
  Key, Model, Base, Want: string;
begin
  Key := GetEnv('CODE888_CLAUDE_API_KEY');
  if Key <> '' then
  begin
    Model := GetEnv('CODE888_CLAUDE_MODEL');
    if Model = '' then
      Model := CODE888_PROVIDER_DEFAULT_CLAUDE_MODEL;
    EnsureAnthropicMessagesRegistered(Model);
    Result := ResolveProvider('anthropic');
    Result.SetAPIKey(Key);
    Result.SetKeyEnvName('CODE888_CLAUDE_API_KEY');
    { transport 注入点在具体类（基类只管 key/baseurl）；装配层类型受控 }
    (Result as TAnthropicMessagesProvider).SetTransport(DefaultLLMTransport);
    Base := GetEnv('CODE888_CLAUDE_BASE_URL');
    if Base <> '' then
      Result.SetBaseURL(Base);
    { K64 真流式开关：CODE888_CLAUDE_STREAM=1 → SSE 活流出站（边读边解） }
    if GetEnv('CODE888_CLAUDE_STREAM') = '1' then
      (Result as TAnthropicMessagesProvider).SetStream(True);
    Exit;
  end;
  Key := GetEnv('CODE888_OPENAI_API_KEY');
  if Key <> '' then
  begin
    Model := GetEnv('CODE888_OPENAI_MODEL');
    if Model = '' then
      Model := CODE888_PROVIDER_DEFAULT_OPENAI_MODEL;
    { Responses 形态显式 opt-in（同套 key/base/model env，无新密钥面） }
    Want := GetEnv('CODE888_PROVIDER');
    if LowerCase(Want) = 'openai_responses' then
    begin
      EnsureResponsesRegistered(Model);
      Result := ResolveProvider('openai_responses');
      Result.SetAPIKey(Key);
      Result.SetKeyEnvName('CODE888_OPENAI_API_KEY');
      (Result as TResponsesProvider).SetTransport(DefaultLLMTransport);
      Base := GetEnv('CODE888_OPENAI_BASE_URL');
      if Base <> '' then
        Result.SetBaseURL(Base);
      Exit;
    end;
    EnsureOpenAICompatRegistered(Model);
    Result := ResolveProvider('openai_compat');
    Result.SetAPIKey(Key);
    Result.SetKeyEnvName('CODE888_OPENAI_API_KEY');
    (Result as TOpenAICompatProvider).SetTransport(DefaultLLMTransport);
    Base := GetEnv('CODE888_OPENAI_BASE_URL');
    if Base <> '' then
      Result.SetBaseURL(Base);
    { K63 真流式开关：CODE888_OPENAI_STREAM=1 → SSE 活流出站（边读边解） }
    if GetEnv('CODE888_OPENAI_STREAM') = '1' then
      (Result as TOpenAICompatProvider).SetStream(True);
    Exit;
  end;
  if ProviderRegistered('fake') then
    Exit(ResolveProvider('fake'));
  EnsureFakeRegistered;
  Result := ResolveProvider('fake');
end;

{ C2-C4: 韧性链装配 — 最外层 throttle→retry→fallback→hedge（API.md §装饰器组合）。
  每家先 WithRetry，再 Fallback 链（含 OnSwitch 观测），可选 Hedge（双倍成本
  opt-in），最后 Throttle 最外整形。Hedge ThreadPool(2) 由 core 内部生命周期
  托管，无需额外池。 }
function AssembleResilientAgentProvider(const ACfg: TConfig;
  const AChain: array of IAgentProvider): IAgentProvider;
var
  Clock: IAgentClock;
  RetryPolicy: TRetryPolicy;
  FallbackPolicy: TFallbackPolicy;
  ThrottlePolicy: TThrottlePolicy;
  HedgePolicy: THedgePolicy;
  ChainWithRetry: array of IAgentProvider;
  PFallback, PThrottled, PHedged: IAgentProvider;
  Rate: Double;
  Burst: Double;
  MaxWaitMs: Int64;
  HedgeDelayMs: Int64;
  I: Integer;

begin
  if Length(AChain) = 0 then
    raise EInvalidArgument.Create('AssembleResilientAgentProvider: chain is required');
  Clock := NewSystemClock;
  RetryPolicy := TRetryPolicy.Default;
  SetLength(ChainWithRetry, Length(AChain));
  for I := 0 to High(AChain) do
    ChainWithRetry[I] := WithRetry(AChain[I], RetryPolicy, Clock);
  FallbackPolicy := TFallbackPolicy.Default; { OnSwitch wired to AppendRetryEvent/SetRetryNote in runtime when integrated }
  if Length(ChainWithRetry) = 1 then
    PFallback := ChainWithRetry[0]
  else
    PFallback := NewFallbackProvider(ChainWithRetry, FallbackPolicy);
  HedgeDelayMs := 0;
  if ACfg <> nil then
    HedgeDelayMs := ACfg.GetInt('provider.hedge_delay_ms', 0);
  if HedgeDelayMs > 0 then
  begin
    HedgePolicy := THedgePolicy.Default(HedgeDelayMs);
    PHedged := NewHedgedProvider(PFallback, Clock, HedgePolicy);
  end
  else
    PHedged := PFallback;
  Rate := 0;
  Burst := 1;
  MaxWaitMs := 30000;
  if ACfg <> nil then
  begin
    Rate := ACfg.GetFloat('provider.rate_per_second', 0);
    Burst := ACfg.GetFloat('provider.rate_burst', 1);
    MaxWaitMs := ACfg.GetInt('provider.throttle_max_wait_ms', 30000);
  end;
  if Rate > 0 then
  begin
    ThrottlePolicy := TThrottlePolicy.Default;
    ThrottlePolicy.MaxWaitMs := MaxWaitMs;
    PThrottled := NewThrottledProvider(PHedged,
      NewTokenBucketGate(Rate, Burst), Clock, ThrottlePolicy);
    Result := PThrottled;
  end
  else
    Result := PHedged;
end;

{ BLOCKED 说明：TLLMProvider（code888.provider，基于 ILLMCompletion/StreamDelta+core.http）
  与 IAgentProvider（nextpas.core.agent，基于 TCompletionRequest/TMessage+IAgentTransport）
  类型域不兼容，无隐式转换。直接以 TLLMProvider 调用 NewThrottledProvider/
  NewFallbackProvider/NewHedgedProvider 会在 site 处报
    "Incompatible types: got TLLMProvider expected IAgentProvider"
  替代：新增适配器 code888.provider.agentbridge（TLLMProvider → IAgentProvider 薄封装，
  映射 TMessage/ToolSpec 词表与 Complete/Stream 语义），或迁移 runtime.FProvider 至
  IAgentProvider 后统一走 core 韧性装饰器。
  当前 C2 已以 IAgentProvider 新栈实现并可编译；C3/C4 同栈已就绪，旧栈汇报 BLOCKED。 }

end.