unit code888.provider.assemble;

{**
 * S25 — provider 装配点：环境变量驱动解析默认 provider。
 *
 * 前缀契约（env-secrets-draft.md §1）：供应商 env 统一 `CODE888_<VENDOR>_`。
 * 优先级（P6 T-P6 书面冻结，改序只改 ConfiguredProviderName 一处）：
 *   1. CODE888_CLAUDE_API_KEY      → anthropic（模型 CODE888_CLAUDE_MODEL，缺省 claude-sonnet-4）
 *   2. CODE888_GEMINI_API_KEY      → gemini（模型 CODE888_GEMINI_MODEL 缺省 gemini-2.5-flash；
 *                                    base URL CODE888_GEMINI_BASE_URL 可覆写；T-P1 原生未落地前
 *                                    经 openai_compat 形代装）
 *   3. CODE888_GROK_API_KEY        → grok（模型 CODE888_GROK_MODEL 缺省 grok-beta；
 *                                    base URL CODE888_GROK_BASE_URL 可覆写）
 *   4. CODE888_OPENAI_API_KEY      → openai_compat（模型 CODE888_OPENAI_MODEL 缺省 gpt-4o-mini；
 *                                    base URL CODE888_OPENAI_BASE_URL 可覆写）
 *   5. 皆无                          → fake（零网络默认，TUI 首跑可直接演示）
 *
 * 与 cli/server 的 fake-兜底语义一致；TUI 与后续 CLI 真跑共用此装配点。
 * 禁止 uses FPC SysUtils。
 * 漂移修复 2026-08-16：原读裸 ANTHROPIC_*/OPENAI_*，与 doctor 的 CODE888_* 检查不一致。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  code888.provider,
  code888.provider.model,
  nextpas.core.base,
  nextpas.core.agent,
  code888.version;
{ R-series T-PR4a 注：TFallbackSwitchHook/TThrottleWaitHook/THedgeFireHook 经
  nextpas.core.agent 聚合门面引用（子单元直引会与 runtime.cluster Impl 侧引用
  Duplicate，且 module-registry 只允聚合面）。 }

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
procedure SetForcedProviderName(const AName: string);
function ForcedProviderName: string;
function ConfiguredProviderName: string;
{ R-B3 刀 1：启动期一次注入 config 层的 provider 值（配置/凭据分离）。
  cli 在 TConfig.Create 之后、任何子命令分发之前调用一次；本单元零 IO
  （key_file 读取归 config/cli 层），只存模块级单值，装配期只读。
  优先级（单源，见实现 ConfigEnv）：注入值 > env > 缺省；注入空串 =
  逐字回落 env/缺省，旧行为零变。仅窄管 openai 系 4 键（用户端点），
  其余 vendor env 原样透传，不引入第二套配置框架。 }
procedure SetOpenAIProviderConfig(const ABaseURL, AAPIKey, AModel,
  AStream: string);
{ R-B60：显式清除注入（复位 GInjected + 四值）。
  与 Set 分开而不复用「传空串」语义：Set 的空串 = 逐字回落 env（部分
  注入靠它），清标志必须另有入口。RunCli 边界用它保证 config 值不跨
  调用存活——旧实现无清除路径，同进程第二次 RunCli 会沿用上一次端点。 }
procedure ClearOpenAIProviderConfig;
{ A04: config `provider.model` applies to every provider family (env still
  wins). CLI injects it once; ResetProviderInjection clears both. }
procedure SetProviderModelOverride(const AModel: string);
{ 门测/排错用：读回最近一次注入的生效值（空 = 未注入）。纯只读。 }
function InjectedOpenAIConfig(out ABaseURL, AAPIKey, AModel,
  AStream: string): Boolean;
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

{ R-series T-PR4a 注：调参适配实现归 runtime.config（TConfigTuning，经 ConfigTuning
  工厂；本单元零 uses code888.config，反向禁入保持）。本单元只声明被消费的
  IResilienceTuning 接口。 }
type
  TAssemblyResilienceHooks = record
    OnSwitch: TFallbackSwitchHook;
    OnWait: TThrottleWaitHook;
    OnHedged: THedgeFireHook;
  end;
function AssemblySilentHooks: TAssemblyResilienceHooks;

function AssembleResilientAgentProvider(const ACfg: IResilienceTuning;
  const AChain: array of IAgentProvider
  ): IAgentProvider;
{ R-series T-PR4b/c/d：钩子入参化重载（nil 钩 = 静默；观测由 runtime 经本口注入，
  assemble 内永不硬编码 runtime 回调——依赖方向保持 provider→runtime 禁入）。 }
function AssembleResilientAgentProvider(const ACfg: IResilienceTuning;
  const AChain: array of IAgentProvider;
  const AHooks: TAssemblyResilienceHooks
  ): IAgentProvider; overload;
{ R-series T-PR4b：生产链构造（旧栈 TLLMProvider 名单 → core 链）。
  AMain 为当前主 provider（单源装配点传入，不在本单元内重判定）；
  ANames 为 `provider.fallback` 名单（空 = 恒直通）；坏名 fail-open 跳过 +
  事件记一笔（经 AOnSkip 回调，不在本单元内写 session——依赖方向保持）。
  零配置（空名单 + 缺省调参）返回 AMain 本体直通（非 core 包装），
  `TestProductionStaysDirect` 谓词保持。 }
type
  TAssemblySkipEvent = reference to procedure(const AName, AReason: string);
function BuildProductionChain(AMain: TLLMProvider; const ANames: array of string;
  const ATuning: IResilienceTuning; const AHooks: TAssemblyResilienceHooks;
  const AOnSkip: TAssemblySkipEvent): TLLMProvider;

const
  { Q-series Q-T3：throttle 等待采样分母单源（首条即时 + 每 16 次汇总 1 条；
    改值门测即红，见 TestThrottleWaitSampled）。 }
  kThrottleWaitSampleN = 16;

{ Q-series Q-T3：hedge 总预算单源（delay<=0 → 0 关闭；否则 30000 冻结值；
  装配侧调用取代字面量，改值门测即红，见 TestHedgeBudgetSingleSource）。 }
function HedgeMaxTotalMs(ADelayMs: Int64): Int64;
{ Q-series Q-T3：OnWait 采样包装状态（堆对象经闭包持有，生命周期随
  ThrottlePolicy——FPC 逃逸闭包语义，与 cluster 捕获 FCRetry 同形；
  首调用与每 N 倍数透传最近一条；nil 内钩即整包装静默）。 }
type
  TSampledWaitState = class(TInterfacedObject)
  private
    FInner: TThrottleWaitHook;
  public
    constructor Create(const AInner: TThrottleWaitHook);
    procedure OnWait(AWaitNo: Integer; ANextRetryAfterMs: Int64);
  end;
{ 采样判定纯函数（可直测：ACount 为本次调用序号（1 起）；True=透传本次）。 }
function SampledWaitFires(ACount: Integer): Boolean;
{ 采样包装器（nil 内钩即返 nil；否则返捕获状态对象的匿名钩，
  状态由闭包持有，调用方无需释放）。 }
function SampledWaitHook(const AInner: TThrottleWaitHook): TThrottleWaitHook;

implementation

uses
  nextpas.core.os.env,
  code888.auth,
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
  code888.provider.agentbridge,
  code888.provider.fake,
  code888.provider.replay,
  code888.provider.http,
  code888.provider.anthropic,
  code888.provider.grok,
  code888.provider.openai,
  code888.provider.responses;

{ R-B3 刀 1：注入值单源（进程级单值、启动期一次写、装配期只读；
  与 R-A5 GDaemonProviderName 同形同生命周期，无运行期写竞争）。 }
var
  GInjectBaseURL: string = '';
  GInjectAPIKey: string = '';
  GInjectModel: string = '';
  GInjectStream: string = '';
  GInjected: Boolean = False;
  GModelOverride: string = '';

procedure SetProviderModelOverride(const AModel: string);
begin
  GModelOverride := Trim(AModel);
end;

function IsModelEnv(const AEnvName: string): Boolean;
begin
  Result := (AEnvName = 'CODE888_CLAUDE_MODEL') or
    (AEnvName = 'CODE888_OPENAI_MODEL') or
    (AEnvName = 'CODE888_GEMINI_MODEL') or
    (AEnvName = 'CODE888_GROK_MODEL');
end;

{ 装配 env 读取唯一入口：注入值（非空）> env > 空。非 OPENAI_* 键原样
  透传 GetEnv（其余 vendor 零影响）。按字段回落而非整体注入标志——
  只注入部分字段时，其余字段仍逐字沿用 env/缺省，旧行为零变。
  所有原 GetEnv 调用点必须走本函数，否则「有 config 无 env」会漏判
  默认装配（ConfiguredProviderName）。 }
function ConfigEnv(const AEnvName: string): string;
var
  V: string;
begin
  if GInjected then
  begin
    V := '';
    if AEnvName = 'CODE888_OPENAI_BASE_URL' then
      V := GInjectBaseURL
    else if AEnvName = 'CODE888_OPENAI_API_KEY' then
      V := GInjectAPIKey
    else if AEnvName = 'CODE888_OPENAI_MODEL' then
      V := GInjectModel
    else if AEnvName = 'CODE888_OPENAI_STREAM' then
      V := GInjectStream;
    if V <> '' then
      Exit(V);
  end;
  Result := GetEnv(AEnvName);
  { A01: env remains explicit-first; login storage is the fallback for the
    four provider API-key env names (API key account, then OAuth token). }
  if Result = '' then
    Result := StoredProviderKey(AEnvName);
  { A04: config provider.model is the fallback for the four model env names. }
  if (Result = '') and (GModelOverride <> '') and IsModelEnv(AEnvName) then
    Result := GModelOverride;
end;

procedure SetOpenAIProviderConfig(const ABaseURL, AAPIKey, AModel,
  AStream: string);
begin
  GInjectBaseURL := ABaseURL;
  GInjectAPIKey := AAPIKey;
  GInjectModel := AModel;
  GInjectStream := AStream;
  GInjected := True;
end;

procedure ClearOpenAIProviderConfig;
begin
  GInjectBaseURL := '';
  GInjectAPIKey := '';
  GInjectModel := '';
  GInjectStream := '';
  GInjected := False;
  GModelOverride := '';
end;

function InjectedOpenAIConfig(out ABaseURL, AAPIKey, AModel,
  AStream: string): Boolean;
begin
  ABaseURL := GInjectBaseURL;
  AAPIKey := GInjectAPIKey;
  AModel := GInjectModel;
  AStream := GInjectStream;
  Result := GInjected;
end;

{ B186 前向：family 装配单源（定义在后，默认与命名装配共用） }
function TryAssembleAnthropic(out AProv: TLLMProvider): Boolean; forward;
function TryAssembleOpenAI(out AProv: TLLMProvider; AResponses: Boolean): Boolean; forward;
{ P6 T-P6：两家装配前向（gemini  Interim 容：原生 T-P1 未落地前经
  openai_compat 形代装，落地后切原生，签名不变） }
function TryAssembleGemini(out AProv: TLLMProvider): Boolean; forward;
function TryAssembleGrok(out AProv: TLLMProvider): Boolean; forward;

{ 刀 56：env 装配的真 provider 注入生产 H1 transport——修复既有缺口
  （此前 env 配 KEY 后 provider 无 transport 必失败，真 HTTP 出站不可达；
  门测走 scripted/canned 不经此）。默认选项 + 30s 超时/10s 连接超时 }
function DefaultLLMTransport: ILLMTransport;
var
  Opts: TH1ClientTransportOptions;
  B: TDialBudget;
begin
  { GW-T4：拨号预算单源消费（初值同现行 10000/30000，行为零变）。 }
  B := DialBudgetFor('');
  Opts := Default(TH1ClientTransportOptions);
  Opts.Timeout := B.TimeoutMs;
  Opts.ConnectTimeout := B.ConnectTimeoutMs;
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
  Key := ConfigEnv('CODE888_CLAUDE_API_KEY');
  if Key = '' then
    Exit(False);
  Model := ConfigEnv('CODE888_CLAUDE_MODEL');
  if Model = '' then
    Model := CODE888_PROVIDER_DEFAULT_CLAUDE_MODEL;
  EnsureAnthropicMessagesRegistered(Model);
  AProv := ResolveProvider('anthropic');
  AProv.SetAPIKey(Key);
  AProv.SetKeyEnvName('CODE888_CLAUDE_API_KEY');
  { transport 注入点在具体类（基类只管 key/baseurl）；装配层类型受控 }
  (AProv as TAnthropicMessagesProvider).SetTransport(DefaultLLMTransport);
  Base := ConfigEnv('CODE888_CLAUDE_BASE_URL');
  if Base <> '' then
    AProv.SetBaseURL(Base);
  { K64 真流式开关：CODE888_CLAUDE_STREAM=1 → SSE 活流出站（边读边解） }
  if ConfigEnv('CODE888_CLAUDE_STREAM') = '1' then
    (AProv as TAnthropicMessagesProvider).SetStream(True);
  Result := True;
end;

{ B186: AResponses=True 强制 responses；False 强制 compat（显式命名压过
  CODE888_PROVIDER opt-in；默认装配仍传 opt-in 判定，行为零变化） }
function TryAssembleOpenAI(out AProv: TLLMProvider; AResponses: Boolean): Boolean;
var
  Key, Model, Base: string;
begin
  Key := ConfigEnv('CODE888_OPENAI_API_KEY');
  if Key = '' then
    Exit(False);
  Model := ConfigEnv('CODE888_OPENAI_MODEL');
  if Model = '' then
    Model := CODE888_PROVIDER_DEFAULT_OPENAI_MODEL;
  if AResponses then
  begin
    EnsureResponsesRegistered(Model);
    AProv := ResolveProvider('openai_responses');
    AProv.SetAPIKey(Key);
    AProv.SetKeyEnvName('CODE888_OPENAI_API_KEY');
    (AProv as TResponsesProvider).SetTransport(DefaultLLMTransport);
    Base := ConfigEnv('CODE888_OPENAI_BASE_URL');
    if Base <> '' then
      AProv.SetBaseURL(Base);
    Exit(True);
  end;
  EnsureOpenAICompatRegistered(Model);
  AProv := ResolveProvider('openai_compat');
  AProv.SetAPIKey(Key);
  AProv.SetKeyEnvName('CODE888_OPENAI_API_KEY');
  (AProv as TOpenAICompatProvider).SetTransport(DefaultLLMTransport);
  Base := ConfigEnv('CODE888_OPENAI_BASE_URL');
  if Base <> '' then
    AProv.SetBaseURL(Base);
  { K63 真流式开关：CODE888_OPENAI_STREAM=1 → SSE 活流出站（边读边解） }
  if ConfigEnv('CODE888_OPENAI_STREAM') = '1' then
    (AProv as TOpenAICompatProvider).SetStream(True);
  Result := True;
end;

{ P6 T-P6: gemini 装配（CODE888_GEMINI_API_KEY 缺席 → False，调用方定
  fail-open/fail-closed）。Interim 容：原生 TGeminiProvider（T-P1）未落地前，
  经 TOpenAICompatProvider 形代装（默认址沿 core CGEMINI_DEFAULT_BASE_URL；
  原生 generateContent 线形落地后切 EnsureGeminiRegistered，调用点零改）。
  缺省模型 gemini-2.5-flash（core 门测同值；T-P7 收口版本单源时迁 version）。 }
function TryAssembleGemini(out AProv: TLLMProvider): Boolean;
var
  Key, Model, Base: string;
  P: TOpenAICompatProvider;
begin
  Key := ConfigEnv('CODE888_GEMINI_API_KEY');
  if Key = '' then
    Exit(False);
  Model := ConfigEnv('CODE888_GEMINI_MODEL');
  if Model = '' then
    Model := CODE888_PROVIDER_DEFAULT_GEMINI_MODEL;
  if not ProviderRegistered('gemini') then
  begin
    P := TOpenAICompatProvider.Create(Model);
    P.SetBaseURL('https://generativelanguage.googleapis.com');
    RegisterProvider('gemini', P);
  end;
  AProv := ResolveProvider('gemini');
  AProv.SetAPIKey(Key);
  AProv.SetKeyEnvName('CODE888_GEMINI_API_KEY');
  (AProv as TOpenAICompatProvider).SetTransport(DefaultLLMTransport);
  Base := ConfigEnv('CODE888_GEMINI_BASE_URL');
  if Base <> '' then
    AProv.SetBaseURL(Base);
  if ConfigEnv('CODE888_GEMINI_STREAM') = '1' then
    (AProv as TOpenAICompatProvider).SetStream(True);
  Result := True;
end;

{ P6 T-P2/T-P6: grok 装配（CODE888_GROK_API_KEY 缺席 → False）。
  实例经 EnsureGrokRegistered（TGrokProvider 薄继承，默认址
  https://api.x.ai/v1 沿 core）；transport + stream 开关与三家同形。 }
function TryAssembleGrok(out AProv: TLLMProvider): Boolean;
var
  Key, Model, Base: string;
begin
  Key := ConfigEnv('CODE888_GROK_API_KEY');
  if Key = '' then
    Exit(False);
  Model := ConfigEnv('CODE888_GROK_MODEL');
  if Model = '' then
    Model := CODE888_PROVIDER_DEFAULT_GROK_MODEL;
  EnsureGrokRegistered(Model);
  AProv := ResolveProvider('grok');
  AProv.SetAPIKey(Key);
  AProv.SetKeyEnvName('CODE888_GROK_API_KEY');
  (AProv as TGrokProvider).SetTransport(DefaultLLMTransport);
  Base := ConfigEnv('CODE888_GROK_BASE_URL');
  if Base <> '' then
    AProv.SetBaseURL(Base);
  if ConfigEnv('CODE888_GROK_STREAM') = '1' then
    (AProv as TGrokProvider).SetStream(True);
  Result := True;
end;

{ B188: 请求名词 → 注册表规范名（B186 别名表单源；纯函数，漂移对比用）。
  T-23：判定表下沉 code888.provider.model（与模型族推断/校验同源），本处薄委托。 }
function CanonicalProviderName(const AName: string): string;
begin
  Result := CanonicalProviderFamily(AName);
end;

{ B193: 判定单源（B194 起为默认装配唯一判定点；优先级书面冻结：
  claude → gemini → grok → openai（responses opt-in） → fake；
  改序只改此一处）；只读 env，不注册不构造。 }
var
  GForcedProviderName: string = '';

procedure SetForcedProviderName(const AName: string);
begin
  GForcedProviderName := Trim(AName);
end;

function ForcedProviderName: string;
begin
  Result := GForcedProviderName;
end;

function ConfiguredProviderName: string;
  { R94：密钥环查询会起子进程（Linux 上是 secret-tool），而**失败**的那几家
    要等一次超时才轮到下一家。实测：只给了 CODE888_OPENAI_API_KEY 时，
    前三家 anthropic/gemini/grok 都要先查一遍 keyring，analyze 因此多花
    1–2 秒（1.4–2.0s vs 8ms）。

    修法：**先扫全部环境变量**（纯内存、零成本），一家都没配时才回退到
    keyring 探测。语义不变——env 本来就优先于存储凭据。 }
begin
  if GForcedProviderName <> '' then
    Exit(GForcedProviderName);

  { 第一遍：只看环境变量与其注入值（纯内存、零子进程），保持既有优先级
    anthropic > gemini > grok > openai（契约 P6 T-P6，不可改序）。 }
  if GetEnv('CODE888_CLAUDE_API_KEY') <> '' then
    Exit('anthropic');
  if GetEnv('CODE888_GEMINI_API_KEY') <> '' then
    Exit('gemini');
  if GetEnv('CODE888_GROK_API_KEY') <> '' then
    Exit('grok');
  if (GInjected and (GInjectAPIKey <> '')) or
    (GetEnv('CODE888_OPENAI_API_KEY') <> '') then
  begin
    if LowerCase(GetEnv('CODE888_PROVIDER')) = 'openai_responses' then
      Exit('openai_responses');
    Exit('openai_compat');
  end;

  { 第二遍：环境变量全空，才按同一顺序去问存储（可能起子进程）。 }
  if ConfigEnv('CODE888_CLAUDE_API_KEY') <> '' then
    Exit('anthropic');
  if ConfigEnv('CODE888_GEMINI_API_KEY') <> '' then
    Exit('gemini');
  if ConfigEnv('CODE888_GROK_API_KEY') <> '' then
    Exit('grok');
  if ConfigEnv('CODE888_OPENAI_API_KEY') <> '' then
  begin
    if LowerCase(ConfigEnv('CODE888_PROVIDER')) = 'openai_responses' then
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
    EnsureReplayRegisteredFromEnv;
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
  { P6 T-P6: 两家命名装配（点名缺 key → fail-closed 点名 env） }
  if Key = 'gemini' then
  begin
    if not TryAssembleGemini(P) then
      raise EInvalidArgument.Create('provider "' + AName +
        '" requires CODE888_GEMINI_API_KEY');
    Exit(P);
  end;
  if Key = 'grok' then
  begin
    if not TryAssembleGrok(P) then
      raise EInvalidArgument.Create('provider "' + AName +
        '" requires CODE888_GROK_API_KEY');
    Exit(P);
  end;
  raise EInvalidArgument.Create('unknown provider "' + AName +
    '" (known: fake|anthropic|gemini|grok|xai|openai|openai_compat|openai_responses|replay)');
end;

{ C2-C4: 韧性链装配 — 最外层 throttle→retry→fallback→hedge（API.md §装饰器组合）。
  每家先 WithRetry，再 Fallback 链（含 OnSwitch 观测），可选 Hedge（双倍成本
  opt-in），最后 Throttle 最外整形。Hedge ThreadPool(2) 由 core 内部生命周期
  托管，无需额外池。
  R-series T-PR4b/c/d：钩子经 AHooks 入参化（nil=静默）；MaxTotalMs 装配侧显式
  30000（core 缺省不动，hedge 总预算有界）；单成员恒直通（零额外分配）。
  Q-series Q-T3 单源实现见接口段（kThrottleWaitSampleN/HedgeMaxTotalMs/
  TSampledWaitState/SampledWaitFires/SampledWaitHook）。 }
function AssembleResilientAgentProvider(const ACfg: IResilienceTuning;
  const AChain: array of IAgentProvider): IAgentProvider;
begin
  Result := AssembleResilientAgentProvider(ACfg, AChain,
    AssemblySilentHooks);
end;

function AssembleResilientAgentProvider(const ACfg: IResilienceTuning;
  const AChain: array of IAgentProvider;
  const AHooks: TAssemblyResilienceHooks): IAgentProvider;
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
  FallbackPolicy := TFallbackPolicy.Default.WithOnSwitch(AHooks.OnSwitch);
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
    HedgePolicy.MaxTotalMs := HedgeMaxTotalMs(HedgeDelayMs); { Q-T3 单源；core 缺省 0=不限不动 }
    HedgePolicy.OnHedged := AHooks.OnHedged;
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
    { Q-T3 采样闭环：assemble 内包装 AHooks.OnWait（首条即时 + 每 16 汇总），
      cluster 零改动；nil 钩仍静默。状态对象经接口由 ThrottlePolicy 持有，
      无悬垂（见 TSampledWaitState 注记）。 }
    ThrottlePolicy := TThrottlePolicy.Default.WithOnWait(
      SampledWaitHook(AHooks.OnWait));
    ThrottlePolicy.MaxWaitMs := MaxWaitMs;
    PThrottled := NewThrottledProvider(PHedged,
      NewTokenBucketGate(Rate, Burst), Clock, ThrottlePolicy);
    Result := PThrottled;
  end
  else
    Result := PHedged;
end;

function AssemblySilentHooks: TAssemblyResilienceHooks;
begin
  Result.OnSwitch := nil;
  Result.OnWait := nil;
  Result.OnHedged := nil;
end;

{ ── Q-T3 采样 + 预算单源实现 ──────────────────────────────────────────── }

function HedgeMaxTotalMs(ADelayMs: Int64): Int64;
begin
  if ADelayMs <= 0 then
    Exit(0);
  Result := 30000;
end;

function SampledWaitFires(ACount: Integer): Boolean;
begin
  { 首调用（1）与每 N 倍数透传；≤0 防御性 False（无 0 号调用）。
    补刀：判定一律用 core 传的 per 等待序列号 AWaitNo（AcquireSlot 内 LWaitNo
    逐等待递增），不用自增 FCount——多请求并发各走各的 LWaitNo 序列，
    全局自增会把后到请求的序列首条误判为“第 N 次”吞掉（首条语义串味）。 }
  if ACount < 1 then
    Exit(False);
  if ACount = 1 then
    Exit(True);
  Result := (ACount mod kThrottleWaitSampleN) = 0;
end;

constructor TSampledWaitState.Create(const AInner: TThrottleWaitHook);
begin
  inherited Create;
  FInner := AInner;
end;

procedure TSampledWaitState.OnWait(AWaitNo: Integer;
  ANextRetryAfterMs: Int64);
begin
  if not Assigned(FInner) then
    Exit;
  { 补刀：采样判定用 core 的 AWaitNo（per 序列），本对象不自持计数——
    多序列并发下自增计数会串味（见 SampledWaitFires 注记），而仓库无原子
    原语可用（grep InterlockedIncrement/AtomicIncrement 零命中），KISS 起见
    直接删计数器（此前 FCount 仅测试断言用，无判定用途）。 }
  if SampledWaitFires(AWaitNo) then
    FInner(AWaitNo, ANextRetryAfterMs);
end;

function SampledWaitHook(const AInner: TThrottleWaitHook): TThrottleWaitHook;
var
  St: TSampledWaitState;
begin
  if not Assigned(AInner) then
    Exit(nil);
  St := TSampledWaitState.Create(AInner);
  { FPC 匿名方法捕获 St 到堆（逃逸闭包语义，与 cluster 侧捕获 FCRetry 同形）：
    St 由闭包持有，随 ThrottlePolicy 常驻，无栈悬垂。 }
  Result :=
    procedure(AWaitNo: Integer; ANextRetryAfterMs: Int64)
    begin
      St.OnWait(AWaitNo, ANextRetryAfterMs);
    end;
end;


{ R-series T-PR4b 生产链：名单逐个 ResolveNamedProvider（坏名/缺 key 跳过 +
  AOnSkip 记一笔）→ Bridge → AssembleResilientAgentProvider（调参 + 钩子）。
  本单元 uses 已有 agentbridge？无——经实现段引用（接口段禁增 uses 防循环；
  agentbridge 接口段只见 provider，单向无环，实现段引用合法）。
  GW-T5 verdict→调度表（书面，执行仍沿名单链，行为零变；终态 message_end
  透传 gateway 值只读，沿 opencode finish 才挂）：
  rotate-egress→切下一家不冷却整 IP（BridgeGatewayShouldSwitch=True）；
  wait-retry→同 IP honor hint（Retry-After 由调用方 honor，不切）；
  to-budget→烧预算（5xx/传输错进重试预算）；
  passthrough→透传不切（400/401，401 走 B8 单次刷新）。 }
function BuildProductionChain(AMain: TLLMProvider; const ANames: array of string;
  const ATuning: IResilienceTuning; const AHooks: TAssemblyResilienceHooks;
  const AOnSkip: TAssemblySkipEvent): TLLMProvider;
var
  Chain: array of IAgentProvider;
  I: Integer;
  P: TLLMProvider;
  Assembled: IAgentProvider;
begin
  { nil 主路恒拒（零配置直通前置——空名单 + nil 主路不得静默返 nil，
    调用方 fail-closed；TestProductionChainValidation 钉住）。 }
  if AMain = nil then
    raise EInvalidArgument.Create('BuildProductionChain: main provider is required');
  { 零配置恒直通：空名单 + 缺省调参（nil tuning 或两键皆缺省）即返本体。
    调参缺省判定：hedge≤0 且 rate≤0（throttle 关闭）——fallback 名单空已确。
    TestProductionStaysDirect 钉住此谓词。 }
  if (Length(ANames) = 0) and ((ATuning = nil) or
    ((ATuning.GetInt('provider.hedge_delay_ms', 0) <= 0) and
     (ATuning.GetFloat('provider.rate_per_second', 0) <= 0))) then
    Exit(AMain);
  SetLength(Chain, 1);
  { 主路恒首位：AMain 经桥直入 }
  Chain[0] := BridgeLLMProvider(AMain, 'main', True);
  for I := 0 to High(ANames) do
  begin
    if ANames[I] = '' then
      Continue;
    try
      P := ResolveNamedProvider(ANames[I]);
    except
      on E: EInvalidArgument do
      begin
        if Assigned(AOnSkip) then
          AOnSkip(ANames[I], E.Message);
        Continue;
      end;
    end;
    SetLength(Chain, Length(Chain) + 1);
    Chain[High(Chain)] := BridgeLLMProvider(P, ANames[I], True);
  end;
  { 链内恒≥1（主路）：真链经 AssembleResilientAgentProvider 构造（core 域，
    调参 + 钩子入参化），再经反向桥 ChainToLLMProvider 回包旧栈 TLLMProvider
    （生产消费面：cluster/hosts 只会旧栈调用）。零配置已上确直通；
    非零配置恒返活链（非 AMain 本体）——T-PR4b 接线点经此拿韧性链。 }
  Assembled := AssembleResilientAgentProvider(ATuning, Chain, AHooks);
  Result := ChainToLLMProvider(Assembled, 'production');
end;

{ R4 桥接说明：TLLMProvider（code888.provider，基于 ILLMCompletion/StreamDelta+core.http）
  与 IAgentProvider（nextpas.core.agent，基于 TCompletionRequest/TMessage+IAgentTransport）
  类型域不兼容，无隐式转换。跨域经 code888.provider.agentbridge 薄封装
  （TLLMProvider → IAgentProvider：请求词表翻译 + delta 逐项转码 + 错误映射 +
  取消直达；门测经 core fallback 兑现切换），再叠 core 韧性装饰器。
  生产接线经 BuildProductionChain 活链（TRuntimeCluster.CreateConfiguredProvider
  消费：快照名单/调参 + 事件进 FCRetry 轨迹；去重/费用语义见 CONTRACT R4 收官注记），
  零配置恒直通由 TestProductionStaysDirect 钉住，OnSwitch/OnWait/OnHedged 经
  TAssemblyResilienceHooks 入参注入（nil=静默）。
  当前 C2 已以 IAgentProvider 新栈实现并可编译；C3/C4 同栈已就绪，旧栈经桥可用。 }

end.