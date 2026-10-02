unit code888.runtime.config;
{**
 * runtime config 簇（TOML 编排 setter 单源，零拷贝直调协作件）。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.process.sandbox,
  code888.config,
  code888.runtime.env,
  code888.runtime.budget,
  code888.runtime.retry;

{ 从 TOML 应用编排 setter（nil 配置 no-op） }
procedure ApplyRuntimeConfig(ABudget: TRuntimeBudget; ARetry: TRuntimeRetry;
  AEnv: TRuntimeEnv; const ACfg: TConfig);

implementation

procedure ApplyRuntimeConfig(ABudget: TRuntimeBudget; ARetry: TRuntimeRetry;
  AEnv: TRuntimeEnv; const ACfg: TConfig);
var
  MaxRounds: Int64;
  TokBudget, ToolBudget: Int64;
  WarnTok: Int64;
  DoomT: Int64;
  CompMax: Int64;
  RetryMax: Int64;
  RetryInit, RetryMaxD: Int64;
  RetrySet: Boolean;
  SandboxProfileTmp: TSandboxProfile;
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
  RetryMax := ACfg.GetInt('provider.retry_max', -1);
  RetryInit := ACfg.GetInt('provider.retry_initial_delay_ms', -1);
  RetryMaxD := ACfg.GetInt('provider.retry_max_delay_ms', -1);
  RetrySet := (RetryMax >= 0) or (RetryInit >= 0) or (RetryMaxD >= 0);
  if RetrySet then
  begin
    { C12哨兵统一：三元组各判各设，缺失跳过不补 0（保持协作件缺省；
      旧语义缺失补 0 会把未配维强制归零；迁移：只配任一维时另两维保持
      TRuntimeRetry 缺省 2/2000/30000，不再归零）。 }
    if RetryMax < 0 then
      RetryMax := ARetry.MaxRetries;
    if RetryInit < 0 then
      RetryInit := ARetry.InitialDelayMs;
    if RetryMaxD < 0 then
      RetryMaxD := ARetry.MaxDelayMs;
    ARetry.SetPolicy(Integer(RetryMax), RetryInit, RetryMaxD);
  end;
  AEnv.ApplyHookConfig(ACfg);
  { K4-3 前置：tools.sandbox 五档（none/workspace/devbox/read-only/strict/off；
    未知值 fail-closed 走 off 还是拒绝由 cli schema 守——此处未知→workspace
    保守？不：未知一律 off（不包装最保守为 none；见 ParseSandboxMode 旧语义）。
    bwrap 布尔兼容：'bwrap'=workspace（旧档位），其余走 profile 解析。 }
  { D4 安全门双视图：隔离档位判定走无 env 视图（文件层为准），env 仍经
    allowlist 进合并视图供展示；未知值 fail-closed 走 off 不变。 }
  if ACfg.GetStrWithoutEnv('tools.sandbox', 'none') = 'bwrap' then
    AEnv.SetSandboxProfile(sbpWorkspace)
  else if not TryParseSandboxProfile(ACfg.GetStrWithoutEnv('tools.sandbox', 'none'),
    SandboxProfileTmp) then
    AEnv.SetSandboxProfile(sbpOff)
  else
    AEnv.SetSandboxProfile(SandboxProfileTmp);
  AEnv.ApplySandboxConfig(
    AEnv.SandboxProfile <> sbpOff,
    ACfg.GetStrArray('tools.sandbox_writable'),
    ACfg.GetInt('tools.exec_timeout_ms', 0));
  { K3-3：fetch 配置帽（tools.fetch_timeout_ms/max_bytes；0=未配走内置缺省；
    钳制由工具侧 Resolve* 执行） }
  AEnv.SetFetchTimeout(ACfg.GetInt('tools.fetch_timeout_ms', 0));
  AEnv.SetFetchMaxBytes(ACfg.GetInt('tools.fetch_max_bytes', 0));
  { L6 codeServer888 §5b：执行上限原值直达 env（0=未配走 Resolve 缺省；
    界内/界外判定由 ToolExec 侧 ResolveExecMemCpuLimits + daemon 启动门执行，
    此处存原值不钳制吞错）。 }
  AEnv.SetExecMemLimitMb(ACfg.GetInt('tools.exec_mem_limit_mb', 0));
  AEnv.SetExecCpuLimitS(ACfg.GetInt('tools.exec_cpu_limit_s', 0));
  { Wave 4 刀 14 (D35)：高风险复核总开关（默认开；关=高风险直行，
    仍受 permission/confirm 纵深约束） }
  AEnv.SetReviewHighRisk(ACfg.GetBool('tools.review_high_risk', True));
end;

end.
