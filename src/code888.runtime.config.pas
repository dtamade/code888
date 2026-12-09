unit code888.runtime.config;
{**
 * runtime config 簇（TOML 编排 setter 单源，零拷贝直调协作件）。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.process.sandbox,
  nextpas.core.platform.process.spawn,
  nextpas.core.text.conv,
  code888.config,
  code888.protocol.types,
  code888.runtime.env,
  code888.runtime.budget,
  code888.runtime.retry,
  code888.provider.catalog,
  code888.provider.assemble; { R-series T-PR4a：IResilienceTuning 接口面 }

{ E-series T-E9：引擎 OOM 自保分（-200：难杀但可杀；-1000 不可杀不用）。
  进程一次（重入幂等；失败静默 fail-soft，不拒启；Linux 外恒 UNSUPPORTED）。 }
const
  cEngineOomProtectScore = -200;

var
  GEngineOomApplied: Boolean = False;
  GEngineOomRc: Int32 = 0;

{ E-series T-E9：引擎保护一次调用（可直测；返回 core 码，调用方不判）。
  首调真写并记码，重入回记码零副作用。 }
function ApplyEngineOomProtection: Int32;

{ R-series T-PR4a：韧性供给缓存（assemble 调参 + 名单 + hedge 的运行时快照；
  独立记录归 runtime.config 所有，cluster 经本函数读写——cluster 不新增方法面，
  无循环依赖。缺省 = 现状直通；缺失键不归零，C12 哨兵同形。） }
type
  TResilienceCache = record
    ThrottleRate: Double;
    ThrottleBurst: Double;
    ThrottleMaxWaitMs: Int64;
    FallbackNames: array of string;
    HedgeDelayMs: Int64;
  end;

function DefaultResilienceCache: TResilienceCache;
{ 从 TOML 直写缓存（nil 配置 no-op；缺失维保持传入缓存值，不归零） }
procedure ApplyResilienceConfig(const ACfg: TConfig; var ACache: TResilienceCache);
{ R-series T-PR4a：TConfig 调参适配（直接持有 TConfig，无不透明分发；
  缺失键回传入缺省；nil 即 EInvalidArgument）。 }
type
  TConfigTuning = class(TInterfacedObject, IResilienceTuning)
  private
    FCfg: TConfig;
  public
    constructor Create(const ACfg: TConfig);
    function GetInt(const AKey: string; ADefault: Int64): Int64;
    function GetFloat(const AKey: string; ADefault: Double): Double;
  end;
function ConfigTuning(const ACfg: TConfig): IResilienceTuning;
{ R-series T-PR4b：缓存快照调参适配（cluster 生产链用：ApplyResilienceConfig
  快照 → IResilienceTuning，无需持有 TConfig；值拷贝快照，调用方持有期负责）。 }
type
  TResilienceCacheTuning = class(TInterfacedObject, IResilienceTuning)
  private
    FCache: TResilienceCache;
  public
    constructor Create(const ACache: TResilienceCache);
    function GetInt(const AKey: string; ADefault: Int64): Int64;
    function GetFloat(const AKey: string; ADefault: Double): Double;
  end;
function ResilienceCacheTuning(const ACache: TResilienceCache): IResilienceTuning;
{ 从 TOML 应用编排 setter（nil 配置 no-op） }
procedure ApplyRuntimeConfig(ABudget: TRuntimeBudget; ARetry: TRuntimeRetry;
  AEnv: TRuntimeEnv; const ACfg: TConfig);
{ E-series T-E6：可用性注入重载（测试注入假值，生产传真探测；
  旧签名转发本函数，可用性=BwrapAvailable）。 }
procedure ApplyRuntimeConfigAvail(ABudget: TRuntimeBudget; ARetry: TRuntimeRetry;
  AEnv: TRuntimeEnv; const ACfg: TConfig; ABwrapAvailable: Boolean);
{ F05a：模型目录阈值（显式百分比且未显式 token_budget 时按 catalog 上下文设预算）。 }
procedure ApplyCompactionModelThreshold(ABudget: TRuntimeBudget;
  const ACfg: TConfig; const AProvider, AModel: string);

implementation

function ApplyEngineOomProtection: Int32;
begin
  if GEngineOomApplied then
    Exit(GEngineOomRc);
  GEngineOomRc := platform_process_set_self_oom_score_adj(
    cEngineOomProtectScore);
  GEngineOomApplied := True;
  Result := GEngineOomRc;
end;

function DefaultResilienceCache: TResilienceCache;
begin
  Result.ThrottleRate := 0;
  Result.ThrottleBurst := 1;
  Result.ThrottleMaxWaitMs := 30000;
  Result.FallbackNames := nil;
  Result.HedgeDelayMs := 0;
end;

procedure ApplyResilienceConfig(const ACfg: TConfig; var ACache: TResilienceCache);
var
  Names: TStringArray;
  I: Integer;
begin
  if ACfg = nil then
    Exit;
  ACache.ThrottleRate := ACfg.GetFloat('provider.rate_per_second', ACache.ThrottleRate);
  ACache.ThrottleBurst := ACfg.GetFloat('provider.rate_burst', ACache.ThrottleBurst);
  ACache.ThrottleMaxWaitMs := ACfg.GetInt('provider.throttle_max_wait_ms', ACache.ThrottleMaxWaitMs);
  { 名单维同样哨兵：缺失键（GetOrigin 缺省档）不碰传入值——GetStrArray 缺失
    返空，直接赋会静默清名单。 }
  if ACfg.GetOrigin('provider.fallback') <> 'default' then
  begin
    Names := ACfg.GetStrArray('provider.fallback');
    SetLength(ACache.FallbackNames, Length(Names));
    for I := 0 to High(Names) do
      ACache.FallbackNames[I] := Names[I];
  end;
  ACache.HedgeDelayMs := ACfg.GetInt('provider.hedge_delay_ms', ACache.HedgeDelayMs);
  if ACache.ThrottleRate < 0 then
    ACache.ThrottleRate := 0;
  if ACache.ThrottleBurst <= 0 then
    ACache.ThrottleBurst := 1;
  if ACache.ThrottleMaxWaitMs < 0 then
    ACache.ThrottleMaxWaitMs := 0;
  if ACache.HedgeDelayMs < 0 then
    ACache.HedgeDelayMs := 0;
end;

constructor TConfigTuning.Create(const ACfg: TConfig);
begin
  inherited Create;
  FCfg := ACfg;
end;

function TConfigTuning.GetInt(const AKey: string; ADefault: Int64): Int64;
begin
  if FCfg = nil then
    Exit(ADefault);
  Result := FCfg.GetInt(AKey, ADefault);
end;

function TConfigTuning.GetFloat(const AKey: string; ADefault: Double): Double;
begin
  if FCfg = nil then
    Exit(ADefault);
  Result := FCfg.GetFloat(AKey, ADefault);
end;

function ConfigTuning(const ACfg: TConfig): IResilienceTuning;
begin
  if ACfg = nil then
    raise EInvalidArgument.Create('ConfigTuning: config is required');
  Result := TConfigTuning.Create(ACfg);
end;

constructor TResilienceCacheTuning.Create(const ACache: TResilienceCache);
begin
  inherited Create;
  FCache := ACache;
end;

function TResilienceCacheTuning.GetInt(const AKey: string; ADefault: Int64): Int64;
begin
  if AKey = 'provider.hedge_delay_ms' then
    Exit(FCache.HedgeDelayMs);
  if AKey = 'provider.throttle_max_wait_ms' then
    Exit(FCache.ThrottleMaxWaitMs);
  Result := ADefault;
end;

function TResilienceCacheTuning.GetFloat(const AKey: string; ADefault: Double): Double;
begin
  if AKey = 'provider.rate_per_second' then
    Exit(FCache.ThrottleRate);
  if AKey = 'provider.rate_burst' then
    Exit(FCache.ThrottleBurst);
  Result := ADefault;
end;

function ResilienceCacheTuning(const ACache: TResilienceCache): IResilienceTuning;
begin
  Result := TResilienceCacheTuning.Create(ACache);
end;

procedure ApplyCompactionModelThreshold(ABudget: TRuntimeBudget;
  const ACfg: TConfig; const AProvider, AModel: string);
var
  Pct: Int64;
  E: TCatalogEntry;
  Tok: Int64;
begin
  if (ABudget = nil) or (ACfg = nil) then
    Exit;
  if ACfg.GetOrigin('agent.compaction_threshold_percent') = 'default' then
    Exit;
  if ACfg.GetOrigin('agent.compaction_token_budget') <> 'default' then
    Exit;
  Pct := ACfg.GetInt('agent.compaction_threshold_percent', 0);
  if (Pct <= 0) or (Pct > 100) then
    Exit;
  if not CatalogResolve(AProvider, AModel, E) then
    Exit;
  if E.ContextTokens <= 0 then
    Exit;
  Tok := (E.ContextTokens * Pct) div 100;
  if Tok > 0 then
    ABudget.SetCompactionTokenBudget(Tok);
end;

procedure ApplyRuntimeConfig(ABudget: TRuntimeBudget; ARetry: TRuntimeRetry;
  AEnv: TRuntimeEnv; const ACfg: TConfig);
begin
  if ACfg = nil then
    Exit;
  ApplyRuntimeConfigAvail(ABudget, ARetry, AEnv, ACfg, BwrapAvailable);
end;

{ E-series T-E6：可用性注入重载（测试注入假值，
  生产传真探测）。 }
procedure ApplyRuntimeConfigAvail(ABudget: TRuntimeBudget; ARetry: TRuntimeRetry;
  AEnv: TRuntimeEnv; const ACfg: TConfig; ABwrapAvailable: Boolean);
var
  MaxRounds: Int64;
  TokBudget, ToolBudget: Int64;
  WarnTok: Int64;
  DoomT: Int64;
  CompMax: Int64;
  CK: TCompactKnobs;
  CAny: Boolean;
  RetryMax: Int64;
  RetryInit, RetryMaxD: Int64;
  RetrySet: Boolean;
  SandboxProfileTmp: TSandboxProfile;
  SandboxRaw: string;
begin
  if ACfg = nil then
    Exit;
  MaxRounds := ACfg.GetInt('agent.max_rounds', -1);
  if MaxRounds >= 0 then
    ABudget.SetMaxToolRounds(Integer(MaxRounds));
  TokBudget := ACfg.GetInt('agent.token_budget', 0);
  ToolBudget := ACfg.GetInt('agent.tool_budget', 0);
  if (TokBudget > 0) or (ToolBudget > 0) then
    ABudget.SetBudgetLimits(TokBudget, ToolBudget);
  WarnTok := ACfg.GetInt('agent.budget_warn_threshold', -1);
  if WarnTok >= 0 then
    ABudget.SetBudgetWarnThreshold(WarnTok);
  DoomT := ACfg.GetInt('runtime.doom_loop_threshold', -1);
  if DoomT >= 0 then
    ABudget.SetDoomLoopThreshold(Integer(DoomT));
  CompMax := ACfg.GetInt('agent.compaction_budget', -1);
  if CompMax >= 0 then
    ABudget.SetCompactionBudget(Integer(CompMax));
  { F05a：压缩旋钮配置注入（仅显式键覆盖默认；token_budget 复用自动触发） }
  CK := ABudget.CompactionKnobs;
  CAny := False;
  if ACfg.GetOrigin('agent.compaction_tail_turns') <> 'default' then
  begin
    CK.TailTurns := Integer(ACfg.GetInt('agent.compaction_tail_turns',
      CK.TailTurns));
    CAny := True;
  end;
  if ACfg.GetOrigin('agent.compaction_preserve_recent') <> 'default' then
  begin
    CK.PreserveRecent := Integer(ACfg.GetInt(
      'agent.compaction_preserve_recent', CK.PreserveRecent));
    CAny := True;
  end;
  if ACfg.GetOrigin('agent.compaction_prune_tool_results') <> 'default' then
  begin
    CK.PruneToolResults := ACfg.GetBool('agent.compaction_prune_tool_results',
      CK.PruneToolResults);
    CAny := True;
  end;
  if ACfg.GetOrigin('agent.compaction_token_budget') <> 'default' then
  begin
    CK.TokenBudget := ACfg.GetInt('agent.compaction_token_budget',
      CK.TokenBudget);
    CAny := True;
  end;
  if ACfg.GetOrigin('agent.compaction_auto') <> 'default' then
  begin
    CK.AutoCompact := ACfg.GetBool('agent.compaction_auto', CK.AutoCompact);
    CAny := True;
  end;
  if CAny then
  begin
    ABudget.SetCompactionKnobs(CK.TailTurns, CK.PreserveRecent,
      CK.PruneToolResults);
    ABudget.SetCompactionTokenBudget(CK.TokenBudget);
    ABudget.SetCompactionAuto(CK.AutoCompact);
  end;
  RetryMax := ACfg.GetInt('provider.retry_max', -1);
  RetryInit := ACfg.GetInt('provider.retry_initial_delay_ms', -1);
  RetryMaxD := ACfg.GetInt('provider.retry_max_delay_ms', -1);
  RetrySet := (RetryMax >= 0) or (RetryInit >= 0) or (RetryMaxD >= 0);
  if RetrySet then
  begin
    if RetryMax < 0 then
      RetryMax := ARetry.MaxRetries;
    if RetryInit < 0 then
      RetryInit := ARetry.InitialDelayMs;
    if RetryMaxD < 0 then
      RetryMaxD := ARetry.MaxDelayMs;
    ARetry.SetPolicy(Integer(RetryMax), RetryInit, RetryMaxD);
  end;
  AEnv.ApplyHookConfig(ACfg);
  SandboxRaw := ACfg.GetStrWithoutEnv('tools.sandbox', 'none');
  if LowerCase(Trim(SandboxRaw)) = 'bwrap' then
    AEnv.SetSandboxProfile(sbpWorkspace)
  else if (LowerCase(Trim(SandboxRaw)) = 'none') or (Trim(SandboxRaw) = '') then
  begin
    if ABwrapAvailable then
      AEnv.SetSandboxProfile(sbpWorkspace)
    else
      AEnv.SetSandboxProfile(sbpOff);
  end
  else if not TryParseSandboxProfile(SandboxRaw, SandboxProfileTmp) then
    AEnv.SetSandboxProfile(sbpOff)
  else
    AEnv.SetSandboxProfile(SandboxProfileTmp);
  AEnv.ApplySandboxConfig(
    AEnv.SandboxProfile <> sbpOff,
    ACfg.GetStrArray('tools.sandbox_writable'),
    ACfg.GetInt('tools.exec_timeout_ms', 0));
  AEnv.SetFetchTimeout(ACfg.GetInt('tools.fetch_timeout_ms', 0));
  AEnv.SetFetchMaxBytes(ACfg.GetInt('tools.fetch_max_bytes', 0));
  AEnv.SetExecMemLimitMb(ACfg.GetInt('tools.exec_mem_limit_mb', 0));
  AEnv.SetExecCpuLimitS(ACfg.GetInt('tools.exec_cpu_limit_s', 0));
  AEnv.SetExecCpuQuotaPct(ACfg.GetInt('tools.exec_cpu_quota_pct', 0));
  { F-B：子进程 OOM 分数装配（0=继承不写；OOR 存原值由 ToolExec pre-spawn 拒）。 }
  AEnv.SetExecOomScoreAdj(ACfg.GetInt('tools.exec_oom_score_adj', 0));
  AEnv.SetReviewHighRisk(ACfg.GetBool('tools.review_high_risk', True));
  { E-series T-E9：启动链引擎自保一次（fail-soft：记码不判，不拒启；
    缺权限/非 Linux 即非零码，doctor kernel 行即明示此语义）。 }
  ApplyEngineOomProtection;
end;

end.
