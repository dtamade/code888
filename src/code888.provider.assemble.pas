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
  nextpas.core.base,
  nextpas.core.agent.intf,
  nextpas.core.agent.base,
  code888.version;

function ResolveConfiguredProvider: TLLMProvider;
{ B186: `--provider <name>` 显式命名装配（analyze 唯一消费）。
  已配置 family 直装；未知名 → EInvalidArgument（known 表）；
  真 provider 缺 key → EInvalidArgument（点名缺失 env，不落运行时鉴权失败）；
  fake/replay 零密钥直装。 }
function ResolveNamedProvider(const AName: string): TLLMProvider;
{ B188: 请求名词 → 注册表规范名（小写归一 + 别名折叠；未知名原样小写返回，
  由 ResolveNamedProvider 报 known 表）。纯函数，漂移对比单源。 }
function CanonicalProviderName(const AName: string): string;
{ B193: 当前 env 配置对应的规范 provider 名（默认装配的判定单源：
  anthropic key → openai key（responses opt-in）→ fake；只读 env，
  不构造实例。TUI 记录/漂移对比与默认装配共用此判定，改优先级只改一处。） }
function ConfiguredProviderName: string;
{ B193: 会话记录 vs 当前生效 provider 对比（CompareResumeExecContext 同形：
  未记录 '' → 恒一致不打扰；一致 → True 空 note；漂移 → False + 双值 note，
  warn-and-adopt 由调用方记录/展示）。 }
function CompareResumeProvider(const ARec, AReq: string; out ANote: string): Boolean;
{ router-split 缺省单源（routing 内零字面量；本地目录一次登记的 provider 名
  与尺寸档缺省只在此处，调用方显式传入 routing 显式口；新代码勿在 routing 内回加字面量） }
const
  DefaultRoutingLocalProviderName = 'openai_compat';
  DefaultRoutingLocalSizeName = 'small';
{ C2-C4: IAgentProvider 韧性链装配（throttle→retry→fallback→hedge 外到内）。
  需 core worktree 在 -Fu。TLLMProvider 旧栈因类型不兼容 BLOCKED，见实现注释 }
type
  { 韧性调参抽象（provider→config 反向禁入：高层以适配器注入，本单元零 code888.config 依赖；nil = 关闭 hedge/throttle） }
  IResilienceTuning = interface
    ['{A7C88801-0D22-4F18-9B01-C0DE888F0004}']
    function GetInt(const AKey: string; ADefault: Int64): Int64;
    function GetFloat(const AKey: string; ADefault: Double): Double;
  end;

function AssembleResilientAgentProvider(const ACfg: IResilienceTuning;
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
  code888.provider.replay,
  code888.provider.http,
  code888.provider.anthropic,
  code888.provider.openai,
  code888.provider.responses;

{ B186 前向：family 装配单源（定义在后，默认与命名装配共用） }
function TryAssembleAnthropic(out AProv: TLLMProvider): Boolean; forward;
function TryAssembleOpenAI(out AProv: TLLMProvider; AResponses: Boolean): Boolean; forward;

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
begin
  { B194: 判定单源收敛 ConfiguredProviderName（B193 并列谓词合一）——默认装配
    即命名装配按当前配置名直装；命名腿与 TryAssemble* 同块同序（B186），
    改优先级只改 ConfiguredProviderName 一处，不可能再出现“装配 A、记录 B”
    的分叉。逐腿等价：fake（Ensure 幂等，早退分支语义不变）/ anthropic /
    openai_compat / openai_responses（含 CODE888_PROVIDER opt-in 条件逐字同），
    由 TestConfiguredProvider 三腿 + TestConfiguredProviderName 五腿共钉。 }
  Result := ResolveNamedProvider(ConfiguredProviderName);
end;

{ B186: family 装配单源（默认装配与命名装配共用；缺 key → False，
  由调用方定 fail-open（默认）或 fail-closed（命名，点名 env）） }
function TryAssembleAnthropic(out AProv: TLLMProvider): Boolean;
var
  Key, Model, Base: string;
begin
  Key := GetEnv('CODE888_CLAUDE_API_KEY');
  if Key = '' then
    Exit(False);
  Model := GetEnv('CODE888_CLAUDE_MODEL');
  if Model = '' then
    Model := CODE888_PROVIDER_DEFAULT_CLAUDE_MODEL;
  EnsureAnthropicMessagesRegistered(Model);
  AProv := ResolveProvider('anthropic');
  AProv.SetAPIKey(Key);
  AProv.SetKeyEnvName('CODE888_CLAUDE_API_KEY');
  { transport 注入点在具体类（基类只管 key/baseurl）；装配层类型受控 }
  (AProv as TAnthropicMessagesProvider).SetTransport(DefaultLLMTransport);
  Base := GetEnv('CODE888_CLAUDE_BASE_URL');
  if Base <> '' then
    AProv.SetBaseURL(Base);
  { K64 真流式开关：CODE888_CLAUDE_STREAM=1 → SSE 活流出站（边读边解） }
  if GetEnv('CODE888_CLAUDE_STREAM') = '1' then
    (AProv as TAnthropicMessagesProvider).SetStream(True);
  Result := True;
end;

{ B186: AResponses=True 强制 responses；False 强制 compat（显式命名压过
  CODE888_PROVIDER opt-in；默认装配仍传 opt-in 判定，行为零变化） }
function TryAssembleOpenAI(out AProv: TLLMProvider; AResponses: Boolean): Boolean;
var
  Key, Model, Base: string;
begin
  Key := GetEnv('CODE888_OPENAI_API_KEY');
  if Key = '' then
    Exit(False);
  Model := GetEnv('CODE888_OPENAI_MODEL');
  if Model = '' then
    Model := CODE888_PROVIDER_DEFAULT_OPENAI_MODEL;
  if AResponses then
  begin
    EnsureResponsesRegistered(Model);
    AProv := ResolveProvider('openai_responses');
    AProv.SetAPIKey(Key);
    AProv.SetKeyEnvName('CODE888_OPENAI_API_KEY');
    (AProv as TResponsesProvider).SetTransport(DefaultLLMTransport);
    Base := GetEnv('CODE888_OPENAI_BASE_URL');
    if Base <> '' then
      AProv.SetBaseURL(Base);
    Exit(True);
  end;
  EnsureOpenAICompatRegistered(Model);
  AProv := ResolveProvider('openai_compat');
  AProv.SetAPIKey(Key);
  AProv.SetKeyEnvName('CODE888_OPENAI_API_KEY');
  (AProv as TOpenAICompatProvider).SetTransport(DefaultLLMTransport);
  Base := GetEnv('CODE888_OPENAI_BASE_URL');
  if Base <> '' then
    AProv.SetBaseURL(Base);
  { K63 真流式开关：CODE888_OPENAI_STREAM=1 → SSE 活流出站（边读边解） }
  if GetEnv('CODE888_OPENAI_STREAM') = '1' then
    (AProv as TOpenAICompatProvider).SetStream(True);
  Result := True;
end;

{ B188: 请求名词 → 注册表规范名（B186 别名表单源；纯函数，漂移对比用） }
function CanonicalProviderName(const AName: string): string;
begin
  Result := LowerCase(AName);
  if (Result = 'anthropic_messages') or (Result = 'claude') then
    Exit('anthropic');
  if Result = 'openai' then
    Exit('openai_compat');
end;

{ B193: 判定单源（B194 起为默认装配唯一判定点；anthropic key → openai key
  （responses opt-in） → fake）；只读 env，不注册不构造。 }
function ConfiguredProviderName: string;
begin
  if GetEnv('CODE888_CLAUDE_API_KEY') <> '' then
    Exit('anthropic');
  if GetEnv('CODE888_OPENAI_API_KEY') <> '' then
  begin
    if LowerCase(GetEnv('CODE888_PROVIDER')) = 'openai_responses' then
      Exit('openai_responses');
    Exit('openai_compat');
  end;
  Result := 'fake';
end;

{ B193: 未记录 '' 恒一致（向后兼容旧会话）；漂移 note 与执行上下文 note 同形
  （session 双值 + using current + migrated 标记），由调用方拼入展示面。 }
function CompareResumeProvider(const ARec, AReq: string; out ANote: string): Boolean;
begin
  if ARec = '' then
  begin
    ANote := '';
    Result := True;
    Exit;
  end;
  Result := ARec = AReq;
  if Result then
    ANote := ''
  else
    ANote := 'session provider=' + ARec + '; current config provider=' + AReq +
      '; using current (provider migrated)';
end;

function ResolveNamedProvider(const AName: string): TLLMProvider;
var
  Key: string;
  P: TLLMProvider;
begin
  { B188: 别名判定收敛 CanonicalProviderName 单源（原三处并列改一处） }
  Key := CanonicalProviderName(AName);
  { B183 先例：显式缺省值 ≡ 缺省（fake/replay 零密钥直装） }
  if Key = 'fake' then
  begin
    EnsureFakeRegistered;
    Exit(ResolveProvider('fake'));
  end;
  if Key = 'replay' then
  begin
    EnsureReplayRegistered;
    Exit(ResolveProvider('replay'));
  end;
  if Key = 'anthropic' then
  begin
    if not TryAssembleAnthropic(P) then
      raise EInvalidArgument.Create('provider "' + AName +
        '" requires CODE888_CLAUDE_API_KEY');
    Exit(P);
  end;
  if Key = 'openai_compat' then
  begin
    if not TryAssembleOpenAI(P, False) then
      raise EInvalidArgument.Create('provider "' + AName +
        '" requires CODE888_OPENAI_API_KEY');
    Exit(P);
  end;
  if Key = 'openai_responses' then
  begin
    if not TryAssembleOpenAI(P, True) then
      raise EInvalidArgument.Create('provider "' + AName +
        '" requires CODE888_OPENAI_API_KEY');
    Exit(P);
  end;
  raise EInvalidArgument.Create('unknown provider "' + AName +
    '" (known: fake|anthropic|openai|openai_compat|openai_responses|replay)');
end;

{ C2-C4: 韧性链装配 — 最外层 throttle→retry→fallback→hedge（API.md §装饰器组合）。
  每家先 WithRetry，再 Fallback 链（含 OnSwitch 观测），可选 Hedge（双倍成本
  opt-in），最后 Throttle 最外整形。Hedge ThreadPool(2) 由 core 内部生命周期
  托管，无需额外池。 }
function AssembleResilientAgentProvider(const ACfg: IResilienceTuning;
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

{ R4 桥接说明：TLLMProvider（code888.provider，基于 ILLMCompletion/StreamDelta+core.http）
  与 IAgentProvider（nextpas.core.agent，基于 TCompletionRequest/TMessage+IAgentTransport）
  类型域不兼容，无隐式转换。跨域经 code888.provider.agentbridge 薄封装
  （TLLMProvider → IAgentProvider：请求词表翻译 + delta 逐项转码 + 错误映射 +
  取消直达；门测经 core fallback 兑现切换），再叠 core 韧性装饰器。
  运行时装配不动（生产切换待重试去重产品决策，adoption §3），OnSwitch 观测
  按既有注释待集成时接入 AppendRetryEvent/SetRetryNote。
  当前 C2 已以 IAgentProvider 新栈实现并可编译；C3/C4 同栈已就绪，旧栈经桥可用。 }

end.