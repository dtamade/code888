unit code888.cli.support;
{**
 * CLI 装配单源：config schema + 权限上下文 + doctor 诊断 + 信任档位 + 恢复报告 + lifecycle 装配。
 * 有 IO 仅限只读检查与报告打印；写盘/网络由 handlers 经 runtime/server 门面持有。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  code888.config,
  code888.protocol.types,
  code888.session,
  code888.workspace.core,
  code888.workspace.permission,
  code888.workspace.worktree,
  code888.cli.base;

const
  { R828：cli 会话错误行前缀（唯一文本环：analyze/sessionops 两单元 20 腿
    同词消费 + 门测同词钉住，改词即红）。 }
  kCliSessionNotFoundPrefix = 'error: session not found: ';
  kCliSessionCorruptPrefix = 'error: session corrupt: ';
  kCliSessionErrPrefix = 'error: session: ';

{ 单源错误行文面：前缀 + AMsg（analyze/sessionops 20 腿生产同调）。 }
function CliSessionNotFoundText(const AMsg: string): string;
function CliSessionCorruptText(const AMsg: string): string;
function CliSessionErrText(const AMsg: string): string;
function CliSessionErrText(const E: ESessionError): string; overload;

function BuildCliConfigSchema: TConfigSchema;
{ F01：`code888 permission explain --tool <name> [--class C] [--input S]
  [--profile P] [--mode M]`——纯裁决解释，零执行零落盘。退出 1=用法，0=成功。 }
function CliPermissionExplain(const ARest: array of string;
  ACfg: TConfig; AProfileOverride: TPermissionProfile;
  AHasProfileOverride: Boolean; AAllowClasses, ADenyClasses: TPClassSet): Integer;
function BuildAnalyzePermissionContext(const AAllowCls, ADenyCls: TPClassSet;
  const AProfile: TPermissionProfile; const ACfg: TConfig): TPermissionContext;
function DoctorBinaryPresent(const AExePath: string): Boolean;
function BuildDoctorDiag(const AExePath, AHome, ACwd: string): TDiagItemArray; overload;
{ L6 codeServer888 §5/§5b：hub/执行上限生效值行（ACfg=nil 走缺省；
  越界 Ok=False 由调用方判严重性，见 CliDoctor）。 }
function BuildDoctorDiag(const AExePath, AHome, ACwd: string;
  ACfg: TConfig): TDiagItemArray; overload;
{ F-H（G9）：daemon 启动快照行（与 doctor 第 6 行同源同字面，前缀区分；
  启动期上限可观测，diag 可查）。 }
function BuildDaemonLimitsSnapshotLine(ACfg: TConfig): string;
{ P2-12 本地估算锚点纯面（见 implementation 注）。 }
function DoctorCostDetail: string;
function TrustedServerProfileWarning(const ACfg: TConfig): string;
procedure WarnTrustedServerProfile(const ACfg: TConfig);
function RunLspStdioServer(const ACfg: TConfig = nil;
  const AToolsEnabled: Boolean = False): Integer;
procedure ReportWorkspaceRestore(const Sess: TSession);
procedure ReportExecContext(const Sess: TSession);
function RequireWorktreeLifecycle(out ALC: TWorktreeLifecycle): Boolean;
function RejectIfDuplicate(const ASeen: Boolean; const AMsg: string): Boolean;
{ R185：端点展示脱敏——去掉 userinfo 与 query/fragment（可能含 key），
  只留 scheme://host/path。导入写入配置时仍用原始 URL。 }
function CliSafeEndpoint(const AUrl: string): string;
{ R-B3 刀 3：把 config 层的 provider.* 值注入 provider.assemble 装配点。
  返回 '' = 成功 / 具名错（不打印 key）；fail-closed，缺 key_file 或权限
  不合规即报错，不静默回落（借 codex env_key 语义：配置只存路径）。 }
function ApplyProviderConfig(ACfg: TConfig): string;
{ R197：成功加载/校验后把用户配置留一份 last-good（0600），供
  `config recover` 在坏配置 fail-closed 后回滚；失败静默，不阻塞启动。 }
procedure KeepLastGoodConfig(const APath: string);
{ R-B60：清除 config 层 provider 注入（RunCli 边界前置复位）。
  config 注入是进程级单值，跨 RunCli 调用存活会把上一次的端点/模型
  泄漏给下一次（`test-phase1` 10 条 analyze 红的真实根因）。RunCli
  入口调用本函数，保证每次调用的注入面只由本次 config 决定。 }
procedure ResetProviderInjection;
{ 纯判定：key_file 权限位必须 = 0600（owner rw，group/other 零位）。
  收整数位避免接口段新增 fs 依赖（Stat().Permission 即此形）。 }
function CliProviderKeyFilePermOk(APermBits: Integer): Boolean;

implementation

uses
  nextpas.core.base,
  nextpas.core.exception,
  nextpas.core.fs,
  nextpas.core.os.procinfo,
  nextpas.core.path,
  nextpas.core.process.sandbox,
  nextpas.core.platform.process.spawn,
  nextpas.core.text.conv,
  code888.version,
  code888.runtime,
  code888.runtime.env,
  code888.tools.k8,
  code888.server.facade,
  code888.workspace.restore,
  code888.provider.assemble,
  code888.auth,
  code888.permission.policy,
  code888.cli.format,
  code888.cli.parse,
  code888.secrets,
  { C 刀：doctor 的 daemon 行——探测与投影单源复用既有纯层/拨号层。 }
  code888.cli.daemonstatus,
  code888.server.discover,
  code888.server.udsrpc,
  code888.provider.catalog;

function CliSessionNotFoundText(const AMsg: string): string;
begin
  Result := kCliSessionNotFoundPrefix + AMsg;
end;

function CliSessionCorruptText(const AMsg: string): string;
begin
  Result := kCliSessionCorruptPrefix + AMsg;
end;

function CliSessionErrText(const AMsg: string): string;
begin
  Result := kCliSessionErrPrefix + AMsg;
end;

function CliSessionErrText(const E: ESessionError): string;
begin
  Result := CliSessionErrText(E.Message);
  if (E is ESessionOpFailed) and (ESessionOpFailed(E).RecoveryHint <> '') then
    Result := Result + ' — ' + ESessionOpFailed(E).RecoveryHint;
end;

function BuildCliConfigSchema: TConfigSchema;
var
  R: TConfigRule;
  Keys: array of string;
  Ext: TConfigSchema;
  I, LBase: Integer;
begin
  { C6键收敛：补四缺 tools.review_high_risk(cvBool)/
    agent.budget_warn_threshold(cvInt Min0)/
    runtime.doom_loop_threshold(cvInt Min0)/share(cvStr)；
    D9核定：既有键表 49 键（40 + L6 七键：hub.enabled/hub.url/hub.transport/
    hub.heartbeat_s/hub.backoff_s/tools.exec_mem_limit_mb/
    tools.exec_cpu_limit_s + E-series CPU 配额 tools.exec_cpu_quota_pct
    + F-B 子进程 OOM 分数 tools.exec_oom_score_adj；
    share为cli export中继键，消费见cli.pas:606）；
    T-25：新增 14 键由 code888.config.ExtendedConfigKeySpecs 单源追加
    （provider/context/mcp/workflow/session/tui；规则同表产出）；
    收紧走两阶段（现版告警→下版退出 3，版号见 docs/config/CONTRACT）；
    provider.fallback/render_mermaid 有消费接线，保留不删。 }
  Keys := TStringArray.Create(
    'schema_version',
    'agent.max_rounds', 'agent.token_budget', 'agent.tool_budget',
    'agent.compaction_budget', 'provider.retry_max',
    'provider.retry_initial_delay_ms', 'provider.retry_max_delay_ms',
    'provider.rate_per_second', 'provider.rate_burst',
    'provider.throttle_max_wait_ms', 'provider.fallback',
    'provider.hedge_delay_ms', 'model.small_provider',
    'permission.profile', 'permission.mode', 'permission.rules',
    'agent.compaction_tail_turns', 'agent.compaction_preserve_recent',
    'agent.compaction_prune_tool_results', 'agent.compaction_token_budget',
    'agent.compaction_auto', 'agent.compaction_threshold_percent',
    'tools.exec_timeout_ms',
    'tools.fetch_timeout_ms', 'tools.fetch_max_bytes',
    'tools.exec_allowlist', 'tools.write_allowlist',
    'tools.net_allowed_domains',
    'tools.sandbox', 'tools.sandbox_writable',
    'hooks.tool_gate', 'hooks.trusted_sources',
    'render_mermaid', 'status_line', 'status_line_items',
    'status_line_command', 'status_line_refresh', 'status_line_padding',
    'session.project_roots', 'clipboard',
    'keybinds.cancel', 'keybinds.subview_next',
    'keybinds.scroll_top', 'keybinds.scroll_bottom',
    'keybinds.command_palette', 'keybinds.help',
    'tools.review_high_risk', 'agent.budget_warn_threshold',
    'runtime.doom_loop_threshold', 'share',
    'hub.enabled', 'hub.url', 'hub.transport', 'hub.heartbeat_s',
    'hub.backoff_s', 'tools.exec_mem_limit_mb', 'tools.exec_cpu_limit_s',
    'tools.exec_cpu_quota_pct', 'tools.exec_oom_score_adj');
  { T-25：扩展键只追加，不重排既有键（键表顺序即 config 文档序）。 }
  Ext := code888.config.ExtendedConfigSchema;
  LBase := Length(Keys);
  SetLength(Keys, LBase + Length(Ext));
  for I := 0 to High(Ext) do
    Keys[LBase + I] := Ext[I].Key;
  Result := nil;
  SetLength(Result, Length(Keys));
  for I := 0 to High(Keys) do
  begin
    if code888.config.TryExtendedConfigRule(Keys[I], R) then
    begin
      { T-25：规则由扩展键表单源给出（Kind/Min/Max/Enum 已填）。 }
    end
    else if Keys[I] = 'schema_version' then
    begin
      { LR-44：配置格式版本；0.2.0 只认 1（未来版本由 migrate 拒绝）。 }
      R := SchemaRule(Keys[I], cvInt);
      R.Min := 1;
      R.Max := 1;
    end
    else if Keys[I] = 'permission.profile' then
    begin
      R := SchemaRule(Keys[I], cvStr);
      SetLength(R.Enum, 3);
      R.Enum[0] := 'read-only';
      R.Enum[1] := 'workspace';
      R.Enum[2] := 'full-access';
    end
    else if Keys[I] = 'permission.mode' then
    begin
      R := SchemaRule(Keys[I], cvStr);
      SetLength(R.Enum, 6);
      R.Enum[0] := 'manual';
      R.Enum[1] := 'accept-edits';
      R.Enum[2] := 'plan';
      R.Enum[3] := 'dont-ask';
      R.Enum[4] := 'bypass';
      R.Enum[5] := 'auto';
    end
    else if Keys[I] = 'agent.compaction_tail_turns' then
    begin
      R := SchemaRule(Keys[I], cvInt);
      R.Min := 0;
    end
    else if Keys[I] = 'agent.compaction_preserve_recent' then
    begin
      R := SchemaRule(Keys[I], cvInt);
      R.Min := 0;
    end
    else if Keys[I] = 'agent.compaction_token_budget' then
    begin
      R := SchemaRule(Keys[I], cvInt);
      R.Min := 0;
    end
    else if Keys[I] = 'agent.compaction_threshold_percent' then
    begin
      R := SchemaRule(Keys[I], cvInt);
      R.Min := 1;
      R.Max := 100;
    end
    else if (Keys[I] = 'agent.compaction_prune_tool_results') or
            (Keys[I] = 'agent.compaction_auto') then
    begin
      R := SchemaRule(Keys[I], cvBool);
    end
    else if Keys[I] = 'tools.sandbox' then
    begin
      { K4-3：五档 + 兼容 bwrap（旧档位）；未知值 schema 即拒（退出 3），
        runtime 侧不再收未知（config 装配前已拦）。 }
      R := SchemaRule(Keys[I], cvStr);
      SetLength(R.Enum, 7);
      R.Enum[0] := 'none';
      R.Enum[1] := 'bwrap';
      R.Enum[2] := 'workspace';
      R.Enum[3] := 'devbox';
      R.Enum[4] := 'read-only';
      R.Enum[5] := 'strict';
      R.Enum[6] := 'off';
    end
    else if Keys[I] = 'tools.sandbox_writable' then
    begin
      { E-series T-E6：条目上限 64（空=仅逻辑根；超限 daemon 门 fail-closed，
        纯面见 config SandboxWritableCountOk；schema 只保形状，个数门执行侧守）。 }
      R := SchemaRule(Keys[I], cvStrArray);
    end
    else if Keys[I] = 'hooks.tool_gate' then
    begin
      R := SchemaRule(Keys[I], cvBool);
    end
    else if Keys[I] = 'hooks.trusted_sources' then
    begin
      R := SchemaRule(Keys[I], cvStrArray);
    end
    else if Keys[I] = 'tools.exec_timeout_ms' then
    begin
      R := SchemaRule(Keys[I], cvInt);
      R.Min := 0;
      R.Max := CODE888_TOOL_EXEC_MAX_TIMEOUT_MS;
    end
    else if (Keys[I] = 'tools.fetch_timeout_ms') then
    begin
      R := SchemaRule(Keys[I], cvInt);
      R.Min := 0;
      R.Max := 120000;
    end
    else if (Keys[I] = 'tools.fetch_max_bytes') then
    begin
      R := SchemaRule(Keys[I], cvInt);
      R.Min := 0;
      R.Max := 1048576;
    end
    else if (Keys[I] = 'tools.exec_allowlist') or
            (Keys[I] = 'tools.write_allowlist') or
            (Keys[I] = 'tools.net_allowed_domains') or
            (Keys[I] = 'permission.rules') or
            (Keys[I] = 'session.project_roots') then
    begin
      R := SchemaRule(Keys[I], cvStrArray);
    end
    else if Keys[I] = 'render_mermaid' then
    begin
      R := SchemaRule(Keys[I], cvStr);
      SetLength(R.Enum, 3);
      R.Enum[0] := 'auto';
      R.Enum[1] := 'on';
      R.Enum[2] := 'off';
    end
    else if Keys[I] = 'status_line' then
    begin
      R := SchemaRule(Keys[I], cvStr);
      SetLength(R.Enum, 2);
      R.Enum[0] := 'builtin';
      R.Enum[1] := 'off';
    end
    else if Keys[I] = 'status_line_items' then
    begin
      R := SchemaRule(Keys[I], cvStrArray);
    end
    else if Keys[I] = 'status_line_command' then
    begin
      R := SchemaRule(Keys[I], cvStr);
    end
    else if Keys[I] = 'status_line_refresh' then
    begin
      R := SchemaRule(Keys[I], cvInt);
      R.Min := CODE888_INTERVAL_MIN_SEC;
      R.Max := CODE888_INTERVAL_MAX_SEC;
    end
    else if Keys[I] = 'status_line_padding' then
    begin
      R := SchemaRule(Keys[I], cvInt);
      R.Min := CODE888_STATUS_PADDING_MIN;
      R.Max := CODE888_STATUS_PADDING_MAX;
    end
    else if Keys[I] = 'clipboard' then
    begin
      R := SchemaRule(Keys[I], cvStr);
      SetLength(R.Enum, 4);
      R.Enum[0] := 'auto';
      R.Enum[1] := 'osc52';
      R.Enum[2] := 'external';
      R.Enum[3] := 'off';
    end
    { t13t：`keybinds.<动作>` 六键只登记存在性（cvStr，值不校验）。
      合法键串的词表在 keybinds 单元（ParseKeybindValue），schema 侧复刻一份
      必然漂移；未知动作名由 TrySetKeybind 结构层拒。空串合法 = 显式解绑，
      故这里不能设 Enum（Enum 会把空串拦在启动前）。 }
    else if (Keys[I] = 'keybinds.cancel') or
            (Keys[I] = 'keybinds.subview_next') or
            (Keys[I] = 'keybinds.scroll_top') or
            (Keys[I] = 'keybinds.scroll_bottom') or
            (Keys[I] = 'keybinds.command_palette') or
            (Keys[I] = 'keybinds.help') then
    begin
      R := SchemaRule(Keys[I], cvStr);
    end
    else if Keys[I] = 'provider.rate_per_second' then
    begin
      R := SchemaRule(Keys[I], cvFloat);
      R.Min := 0;
      R.Max := 1000;
    end
    else if Keys[I] = 'provider.rate_burst' then
    begin
      R := SchemaRule(Keys[I], cvInt);
      R.Min := 0;
      R.Max := 1000;
    end
    else if Keys[I] = 'provider.throttle_max_wait_ms' then
    begin
      R := SchemaRule(Keys[I], cvInt);
      R.Min := 0;
      R.Max := 120000;
    end
    else if Keys[I] = 'provider.fallback' then
    begin
      R := SchemaRule(Keys[I], cvStrArray);
    end
    else if Keys[I] = 'provider.hedge_delay_ms' then
    begin
      R := SchemaRule(Keys[I], cvInt);
      R.Min := 0;
      R.Max := 60000;
    end
    { P2（surpass-final §5 刀 12）：small 路提供方名（具名装配；坏名 fail-closed 由装配点拒） }
    else if Keys[I] = 'model.small_provider' then
    begin
      R := SchemaRule(Keys[I], cvStr);
    end
    { C6键收敛四缺接线（收紧走 Validate 自然生效，无新逻辑）：
      tools.review_high_risk 开关布尔；两阈值非负整（Min0，上限不设）；
      share 为 session.export 三态串（manual/auto/disabled），此处只收存在性，
      取值校验由 ResolveShareMode fail-closed 守。 }
    else if Keys[I] = 'tools.review_high_risk' then
    begin
      R := SchemaRule(Keys[I], cvBool);
    end
    else if (Keys[I] = 'agent.budget_warn_threshold') or
            (Keys[I] = 'runtime.doom_loop_threshold') then
    begin
      R := SchemaRule(Keys[I], cvInt);
      R.Min := 0;
    end
    else if Keys[I] = 'share' then
    begin
      R := SchemaRule(Keys[I], cvStr);
    end
    { L6 codeServer888 §5/§5b：hub 五键 + 执行两键（CONTRACT §19；
      缺省与钳制见 config 纯判定 HubTransportNormalize/ClampHubHeartbeatS/
      HubBackoffParse/ExecMemMbResolve/ExecCpuSResolve）。 }
    else if Keys[I] = 'hub.enabled' then
    begin
      R := SchemaRule(Keys[I], cvBool);
    end
    else if Keys[I] = 'hub.url' then
    begin
      R := SchemaRule(Keys[I], cvStr);
    end
    else if Keys[I] = 'hub.transport' then
    begin
      R := SchemaRule(Keys[I], cvStr);
      SetLength(R.Enum, 4);
      R.Enum[0] := 'auto';
      R.Enum[1] := 'wss';
      R.Enum[2] := 'quic';
      R.Enum[3] := 'tcp';
    end
    else if Keys[I] = 'hub.heartbeat_s' then
    begin
      R := SchemaRule(Keys[I], cvInt);
      R.Min := 1;
      R.Max := 120;
    end
    else if Keys[I] = 'hub.backoff_s' then
    begin
      R := SchemaRule(Keys[I], cvStr);
    end
    else if Keys[I] = 'tools.exec_mem_limit_mb' then
    begin
      R := SchemaRule(Keys[I], cvInt);
      R.Min := 0;
      R.Max := 8192;
    end
    else if Keys[I] = 'tools.exec_cpu_limit_s' then
    begin
      R := SchemaRule(Keys[I], cvInt);
      R.Min := 0;
      R.Max := 3600;
    end
    { E-series T-E5：CPU 带宽配额（0=关不布防；显式百分 1..400；
      下界门走 config ExecCpuQuotaPctResolve + daemon 门，schema 只保形状）。 }
    else if Keys[I] = 'tools.exec_cpu_quota_pct' then
    begin
      R := SchemaRule(Keys[I], cvInt);
      R.Min := 0;
      R.Max := 400;
    end
    { F-B：子进程 OOM 分数（0=继承不写；显式 -1000..1000；
      下界门走 config ExecOomScoreAdjResolve + daemon 门，schema 只保形状）。 }
    else if Keys[I] = 'tools.exec_oom_score_adj' then
    begin
      R := SchemaRule(Keys[I], cvInt);
      R.Min := -1000;
      R.Max := 1000;
    end
    else
    begin
      R := SchemaRule(Keys[I], cvInt);
      R.Min := 0;
      if Keys[I] = 'agent.max_rounds' then
      begin
        R.Min := 1;
        R.Max := 1000;
      end;
    end;
    Result[I] := R;
  end;
end;

function ExplainClassName(const S: string; out AClass: TPermissionClass): Boolean;
var
  L: string;
begin
  Result := False;
  L := LowerCase(Trim(S));
  if L = 'pure' then AClass := pcPure
  else if L = 'read' then AClass := pcRead
  else if L = 'write' then AClass := pcWrite
  else if L = 'exec' then AClass := pcExec
  else if L = 'net' then AClass := pcNet
  else if L = 'meta' then AClass := pcMeta
  else Exit;
  Result := True;
end;

function InferToolClass(const AName: string): TPermissionClass;
var
  L: string;
begin
  L := LowerCase(Trim(AName));
  if (L = 'write') or (L = 'edit') or (L = 'patch') or (L = 'multiedit') then
    Result := pcWrite
  else if (L = 'read') or (L = 'glob') or (L = 'grep') or (L = 'list') then
    Result := pcRead
  else if (L = 'bash') or (L = 'exec') or (L = 'shell') then
    Result := pcExec
  else if (L = 'fetchurl') or (L = 'fetch') or (L = 'webfetch') then
    Result := pcNet
  else if (L = 'plan') or (L = 'todo') or (L = 'question') then
    Result := pcMeta
  else
    Result := pcPure;
end;

function CliPermissionExplain(const ARest: array of string;
  ACfg: TConfig; AProfileOverride: TPermissionProfile;
  AHasProfileOverride: Boolean; AAllowClasses, ADenyClasses: TPClassSet): Integer;
var
  I: Integer;
  ToolName, InputS, ClassS, ProfileS, ModeS: string;
  HasTool, HasInput, HasClass, HasProfile, HasMode: Boolean;
  Spec: TToolSpec;
  Ctx: TPermissionContext;
  D: TPermissionDecision;
  AClass: TPermissionClass;
  AProfile: TPermissionProfile;

  procedure Usage(const AMsg: string);
  begin
    WriteLn(StdErr, 'error: permission explain: ', AMsg);
  end;

  function NeedValue(const AFlag: string; out AValue: string): Boolean;
  begin
    AValue := '';
    Result := False;
    if I + 1 > High(ARest) then
    begin
      Usage(AFlag + ' requires a value');
      Exit;
    end;
    AValue := ARest[I + 1];
    if AValue = '' then
    begin
      Usage(AFlag + ' requires a non-empty value');
      Exit;
    end;
    Inc(I);
    Result := True;
  end;

begin
  ToolName := '';
  InputS := '';
  ClassS := '';
  ProfileS := '';
  ModeS := '';
  HasTool := False;
  HasInput := False;
  HasClass := False;
  HasProfile := False;
  HasMode := False;
  Result := 0;
  I := 0;
  while I <= High(ARest) do
  begin
    if ARest[I] = '--tool' then
    begin
      if HasTool then begin Usage('duplicate --tool'); Exit(1); end;
      if not NeedValue('--tool', ToolName) then Exit(1);
      HasTool := True;
    end
    else if ARest[I] = '--input' then
    begin
      if HasInput then begin Usage('duplicate --input'); Exit(1); end;
      if I + 1 > High(ARest) then begin Usage('--input requires a value'); Exit(1); end;
      InputS := ARest[I + 1];
      Inc(I);
      HasInput := True;
    end
    else if ARest[I] = '--class' then
    begin
      if HasClass then begin Usage('duplicate --class'); Exit(1); end;
      if not NeedValue('--class', ClassS) then Exit(1);
      HasClass := True;
    end
    else if ARest[I] = '--profile' then
    begin
      if HasProfile then begin Usage('duplicate --profile'); Exit(1); end;
      if not NeedValue('--profile', ProfileS) then Exit(1);
      HasProfile := True;
    end
    else if ARest[I] = '--mode' then
    begin
      if HasMode then begin Usage('duplicate --mode'); Exit(1); end;
      if not NeedValue('--mode', ModeS) then Exit(1);
      HasMode := True;
    end
    else
    begin
      Usage('unknown option: ' + ARest[I]);
      Exit(1);
    end;
    Inc(I);
  end;
  if not HasTool then
  begin
    Usage('--tool is required');
    Exit(1);
  end;
  if HasClass then
  begin
    if not ExplainClassName(ClassS, AClass) then
    begin
      Usage('invalid --class (pure|read|write|exec|net|meta)');
      Exit(1);
    end;
  end
  else
    AClass := InferToolClass(ToolName);
  AProfile := PermissionProfileFromConfig(ACfg);
  if AHasProfileOverride then
    AProfile := AProfileOverride
  else if HasProfile then
    AProfile := ParsePermissionProfile(ProfileS);
  Ctx := BuildDefaultPermissionContext(AProfile, ACfg);
  if HasMode then
    Ctx.Mode := ParsePermissionMode(ModeS);
  Ctx.LogicalRoot := GetCwd;
  Ctx.CanonicalRoot := '';
  Ctx.CallInput := InputS;
  Ctx.AllowClasses := AAllowClasses;
  Ctx.DenyClasses := ADenyClasses;
  Spec := Default(TToolSpec);
  Spec.Name := ToolName;
  Spec.Class_ := AClass;
  D := Decide(Spec, Ctx);
  WriteLn('tool=', ToolName, ' class=', PermissionClassToStr(AClass),
    ' mode=', PermissionModeToStr(Ctx.Mode),
    ' profile=', PermissionProfileToStr(AProfile));
  WriteLn('allowed=', BoolToStr(D.Allowed, 'true', 'false'),
    ' need_confirm=', BoolToStr(D.NeedConfirm, 'true', 'false'),
    ' trusted=', BoolToStr(D.Trusted, 'true', 'false'));
  if D.Source <> prsUnspecified then
    WriteLn('source=', PermRuleSourceName(D.Rule),
      ' rule="', PermRuleToStr(D.Rule), '"')
  else
    WriteLn('source=builtin rule=""');
  WriteLn('reason=', D.Reason);
end;

function BuildAnalyzePermissionContext(const AAllowCls, ADenyCls: TPClassSet;
  const AProfile: TPermissionProfile; const ACfg: TConfig): TPermissionContext;
begin
  Result := code888.runtime.env.BuildDefaultPermissionContext(AProfile, ACfg);
  Result.AllowClasses := AAllowCls;
  Result.DenyClasses := ADenyCls;
end;

function DoctorBinaryPresent(const AExePath: string): Boolean;
begin
  Result := FileExists(AExePath);
end;

{ C 刀：daemon 探测（与 `code888 daemon status` 同语义同路径；doctor 只
  关心「在不在」，故只填 state/target/结果原文，不做渲染）。 }
function DoctorProbeDaemon(const AHome: string): TDaemonStatusProbe;
var
  Sock, Tok: string;
  Res: TUdsRpcResult;
begin
  Result := Default(TDaemonStatusProbe);
  Result.ElapsedMs := -1;
  Sock := DiscoverDefaultSockPath(AHome);
  if Sock = '' then
  begin
    Result.Target := '(no socket)';
    Result.State := kDaemonStatusUnreachable;
    Result.Failure := 'no daemon socket';
    Exit;
  end;
  Result.Target := Sock;
  Tok := UdsLocalToken(AHome);
  Res := UdsControlStatus(Sock, Tok);
  if not Res.Reached then
  begin
    Result.State := kDaemonStatusUnreachable;
    Result.Failure := 'not reachable';
    Exit;
  end;
  if not Res.Ok then
  begin
    Result.State := kDaemonStatusError;
    Result.Failure := Res.ErrorMessage;
    Result.ErrorCode := Res.ErrorCode;
    Exit;
  end;
  Result.State := kDaemonStatusReachable;
  Result.ResultJson := Res.ResultJson;
end;

function AuthBoolText(const AValue: Boolean): string;
begin
  if AValue then
    Result := 'true'
  else
    Result := 'false';
end;

function BuildDoctorDiag(const AExePath, AHome, ACwd: string): TDiagItemArray; overload;
begin
  Result := BuildDoctorDiag(AExePath, AHome, ACwd, nil);
end;

{ F-H（G9）：hub/执行上限生效值纯构造（doctor 第 6 行与 daemon 启动快照行
  共用单源；nil/未配走缺省，越界 Detail 标 invalid 且 AOk=False）。 }
function ExecLimitsRowDetail(ACfg: TConfig; out AOk: Boolean): string;
var
  LHubEnabled: Boolean;
  LTransportRaw, LTransportEff: string;
  LHeartbeatRaw, LHeartbeatEff: Int64;
  LBackoffRaw: string;
  LBackMin, LBackMax: Int64;
  LMemRaw, LMemEff, LCpuRaw, LCpuEff: Int64;
  LQuotaRaw, LQuotaEff: Int64;
  LOomRaw, LOomEff: Int64;
  LRamBytes, LBudgetMb: Int64;
  LSandboxRaw, LSandboxEff: string;
  LBwrapOk: Boolean;
  LTransportOk, LHeartbeatOk, LBackoffOk, LMemOk, LCpuOk, LQuotaOk, LOomOk: Boolean;
  LBad: string;
begin
  Result := '';
  { L6 codeServer888 §5/§5b：hub/执行上限生效值行（config 纯面单源判定；
    nil/未配走缺省：enabled=false、transport=auto、heartbeat=15s、
    backoff='1,60'、mem=512MB、cpu=60s；越界 Ok=False 报不拦，
    daemon 启动门 fail-closed 见 serverops）。 }
  LHubEnabled := (ACfg <> nil) and ACfg.GetBool('hub.enabled', False);
  if ACfg = nil then
    LTransportRaw := 'auto'
  else
    LTransportRaw := ACfg.GetStr('hub.transport', 'auto');
  LTransportEff := HubTransportNormalize(LTransportRaw);
  LTransportOk := LTransportEff <> '';
  { 生效值：auto→wss 落定经 config HubTransportEffective 单源（U-T3；不经
    relay.link 常驻单元——doctor 面与出站常驻解耦，link 基线漂移不卡
    doctor；未知串保留原值并标 invalid，由 daemon 启动门 fail-closed）。 }
  if LTransportOk then
    LTransportEff := HubTransportEffective(LTransportRaw)
  else
    LTransportEff := LTransportRaw;
  if ACfg = nil then
    LHeartbeatRaw := 15
  else
    LHeartbeatRaw := ACfg.GetInt('hub.heartbeat_s', 15);
  LHeartbeatEff := ClampHubHeartbeatS(LHeartbeatRaw);
  LHeartbeatOk := (LHeartbeatRaw >= 1) and (LHeartbeatRaw <= 120);
  if ACfg = nil then
    LBackoffRaw := '1,60'
  else
    LBackoffRaw := ACfg.GetStr('hub.backoff_s', '1,60');
  LBackoffOk := HubBackoffParse(LBackoffRaw, LBackMin, LBackMax);
  if ACfg = nil then
    LMemRaw := 0
  else
    LMemRaw := ACfg.GetInt('tools.exec_mem_limit_mb', 0);
  LMemEff := ExecMemMbResolve(LMemRaw, LMemOk);
  if ACfg = nil then
    LCpuRaw := 0
  else
    LCpuRaw := ACfg.GetInt('tools.exec_cpu_limit_s', 0);
  LCpuEff := ExecCpuSResolve(LCpuRaw, LCpuOk);
  { E-series T-E5：CPU 配额（0=关；只展示 + 启动拒，不传 core，见 T-E7/E9）。 }
  if ACfg = nil then
    LQuotaRaw := 0
  else
    LQuotaRaw := ACfg.GetInt('tools.exec_cpu_quota_pct', 0);
  LQuotaEff := ExecCpuQuotaPctResolve(LQuotaRaw, LQuotaOk);
  { F-B：子进程 OOM 分数（0=继承；只展示 + 启动拒，不直写 procfs）。 }
  if ACfg = nil then
    LOomRaw := 0
  else
    LOomRaw := ACfg.GetInt('tools.exec_oom_score_adj', 0);
  LOomEff := ExecOomScoreAdjResolve(LOomRaw, LOomOk);
  { E-series T-E5/T-E6：RAM 总量与预算（core os.procinfo 直读复用，
    与既有 kernel 后缀同源；未知标 unknown，由调用方展示）。
    sandbox 有效走 config 纯映射（可用性 1 次同步探测，doctor 路径非热路径）。 }
  LRamBytes := ProcessContainerMemLimitBytes;
  if LRamBytes > 0 then
    LBudgetMb := (LRamBytes div 1048576) * 60 div 100
  else
    LBudgetMb := -1;
  if ACfg = nil then
    LSandboxRaw := 'none'
  else
    LSandboxRaw := ACfg.GetStrWithoutEnv('tools.sandbox', 'none');
  LBwrapOk := BwrapAvailable;
  LSandboxEff := EffectiveSandboxName(LSandboxRaw, LBwrapOk);
  AOk := LTransportOk and LHeartbeatOk and LBackoffOk and
    LMemOk and LCpuOk and LQuotaOk and LOomOk;
  if LHubEnabled then
    Result := 'hub.enabled=true'
  else
    Result := 'hub.enabled=false';
  Result := Result +
    ' hub.transport=' + LTransportEff +
    ' heartbeat=' + IntToStr(LHeartbeatEff) + 's' +
    ' backoff=' + IntToStr(LBackMin) + ',' + IntToStr(LBackMax) + 's' +
    ' exec_mem=' + IntToStr(LMemEff) + 'MB' +
    ' exec_cpu=' + IntToStr(LCpuEff) + 's' +
    ' exec_cpu_quota=' + IntToStr(LQuotaEff) + 'pct' +
    ' exec_oom=' + IntToStr(LOomEff);
  if LRamBytes > 0 then
    Result := Result +
      ' ram=' + IntToStr(LRamBytes div 1048576) + 'MB' +
      ' budget=' + IntToStr(LBudgetMb) + 'MB'
  else
    Result := Result + ' ram=unknown budget=unknown';
  Result := Result +
    ' sandbox=' + LSandboxEff;
  if LBwrapOk then
    Result := Result + ' bwrap=available'
  else
    Result := Result + ' bwrap=missing';
  { E-series T-E5：CPU 内核态占位（core 到达前恒 policy-only，见 T-E7/E9；
    真值形 `kernel=cpu:<rlimit|policy-only>`，内存后缀保持兼容追加）。 }
  { L6 T5：内核态后缀（core `os.procinfo` 同源只读探测，不派生新查询：
    布防宿主 `kernel=rlimit`，否则 `kernel=policy-only`——后者帽只走
    本仓裁决层，见 tools CONTRACT 执行上限节）。 }
  if platform_process_memory_limit_supported then
    Result := Result + ' kernel=rlimit'
  else
    Result := Result + ' kernel=policy-only';
  { E-series T-E9：CPU 内核态真值（platform_process_cpu_limit_supported
    同源探测，不新增查询面；Win Job 真布防报 rlimit，余者 policy-only）。
    内存后缀保持兼容追加。 }
  if platform_process_cpu_limit_supported then
    Result := Result + ' kernel=cpu:rlimit'
  else
    Result := Result + ' kernel=cpu:policy-only';
  if not AOk then
  begin
    { 无 Trim 依赖：逐项拼接，首项无前导空格。 }
    LBad := '';
    if not LTransportOk then LBad := 'transport';
    if not LHeartbeatOk then
    begin
      if LBad <> '' then LBad := LBad + ' ';
      LBad := LBad + 'heartbeat';
    end;
    if not LBackoffOk then
    begin
      if LBad <> '' then LBad := LBad + ' ';
      LBad := LBad + 'backoff';
    end;
    if not LMemOk then
    begin
      if LBad <> '' then LBad := LBad + ' ';
      LBad := LBad + 'exec_mem';
    end;
    if not LCpuOk then
    begin
      if LBad <> '' then LBad := LBad + ' ';
      LBad := LBad + 'exec_cpu';
    end;
    if not LQuotaOk then
    begin
      if LBad <> '' then LBad := LBad + ' ';
      LBad := LBad + 'exec_cpu_quota';
    end;
    if not LOomOk then
    begin
      if LBad <> '' then LBad := LBad + ' ';
      LBad := LBad + 'exec_oom';
    end;
    Result := Result + ' (invalid: ' + LBad + ')';
  end
  else if ACfg = nil then
    Result := Result + ' (defaults)';
end;

{ F-H（G9）：daemon 启动快照行实现（与 doctor 第 6 行同源同字面，前缀区分）。 }
function BuildDaemonLimitsSnapshotLine(ACfg: TConfig): string;
var
  LOk: Boolean;
begin
  Result := 'code888 daemon: limits ' + ExecLimitsRowDetail(ACfg, LOk);
end;

function BuildDoctorDiag(const AExePath, AHome, ACwd: string;
  ACfg: TConfig): TDiagItemArray; overload;
var
  LXHost, LXLan: string;
  LProbe: TDaemonStatusProbe;
  LRow: TDaemonDoctorRow;
  LSecret: TSecrets;
  LKeyFile: string;
  LUserCfgPath: string;
  LUserCfg: TConfig;
  LAuth: TAuthStatus;
  LModel: string;
  LEntry: TCatalogEntry;
begin
  Result := nil;
  SetLength(Result, 6);
  Result[0].Name := 'build binary';
  Result[0].Ok := DoctorBinaryPresent(AExePath);
  Result[0].Severe := True;
  if not Result[0].Ok then
    Result[0].Detail := 'running binary not found: ' + AExePath;
  { R72：doctor 是诊断工具，判据必须和装配层一致——只查环境变量会把
    「init/login 写进 keyring 或 0600 文件」的凭据误报成未配置（实测）。
    StoredProviderKey 就是装配层用的同一条钥匙查找路径。 }
  Result[1].Name := 'openai key';
  Result[1].Ok := (GetEnv('CODE888_OPENAI_API_KEY') <> '') or
    (StoredProviderKey('CODE888_OPENAI_API_KEY') <> '');
  if not Result[1].Ok then
    Result[1].Detail := 'CODE888_OPENAI_API_KEY not set (run `code888 login openai`; fake provider ok)';
  Result[2].Name := 'claude key';
  Result[2].Ok := (GetEnv('CODE888_CLAUDE_API_KEY') <> '') or
    (StoredProviderKey('CODE888_CLAUDE_API_KEY') <> '');
  if not Result[2].Ok then
    Result[2].Detail := 'CODE888_CLAUDE_API_KEY not set (run `code888 login anthropic`; fake provider ok)';
  Result[3].Name := 'user config';
  LUserCfgPath := PathJoinN([AHome, 'config.toml']);
  if not FileExists(LUserCfgPath) then
  begin
    Result[3].Ok := False;
    Result[3].Detail := LUserCfgPath + ' not found (optional)';
  end
  else
  begin
    { R155：doctor 必须真的解析 user config——只查 FileExists 会把坏 TOML
      报成 ok（实测：analyze 已 exit 3，doctor 仍 ok）。 }
    try
      LUserCfg := TConfig.Create(LUserCfgPath);
      try
        Result[3].Ok := True;
      finally
        LUserCfg.Free;
      end;
    except
      on E: Exception do
      begin
        Result[3].Ok := False;
        Result[3].Detail := 'config load failed: ' + E.Message;
      end;
    end;
  end;
  Result[4].Name := 'project config';
  Result[4].Ok := FileExists(PathJoinN([ACwd, '.code888', 'config.toml']));
  if not Result[4].Ok then
    Result[4].Detail := PathJoinN([ACwd, '.code888', 'config.toml']) + ' not found (optional)';
  Result[5].Name := 'hub/exec limits';
  Result[5].Detail := ExecLimitsRowDetail(ACfg, Result[5].Ok);
  { M14-L5-② TCP 局域网探活行（第 7 行，只报不拦：无 socket 依赖的纯装配
    诊断——读 CODE888_TEST_CROSS_HOST / CODE888_TEST_LAN_IP 开关形状，
    报告待拨端点与回环退化位；真拨验证归门测 gated ②，不在 doctor 建连）。 }
  SetLength(Result, 7);
  Result[6].Name := 'lan tcp probe';
  Result[6].Severe := False;
  LXHost := Trim(GetEnv('CODE888_TEST_CROSS_HOST'));
  LXLan := Trim(GetEnv('CODE888_TEST_LAN_IP'));
  if LXHost <> '' then
  begin
    Result[6].Ok := Pos('://', LXHost) > 0;
    Result[6].Detail := 'cross-host endpoint set (' + LXHost + ')';
    if not Result[6].Ok then
      Result[6].Detail := Result[6].Detail + ' (invalid: want scheme://host:port/path)';
  end
  else if LXLan <> '' then
  begin
    Result[6].Ok := not IsLoopbackAddress(LXLan);
    Result[6].Detail := 'lan ip ' + LXLan;
    if Result[6].Ok then
      Result[6].Detail := Result[6].Detail + ' (non-loopback, dial-ready)'
    else
      Result[6].Detail := Result[6].Detail + ' (loopback fallback, set a LAN IP to probe)';
  end
  else
  begin
    Result[6].Ok := True;
    Result[6].Detail := 'no cross-host endpoint (set CODE888_TEST_CROSS_HOST or CODE888_TEST_LAN_IP to probe)';
  end;
  { L1-8 cost 灰显行（第 8 行，只报不拦：caps.Cost 永 False=服务端计费不
    支持，hub 侧已定不做；本地换算现货指 tools BillingToMicroCents；
    行文单源 version CODE888_COST_CAPS_NOTE + 本地示例锚点
    DoctorCostDetail（1k/1k/0 示例腿确定性换算，证换算面可达）；
    非 Severe 不抬退出码）。 }
  SetLength(Result, 8);
  Result[7].Name := 'cost caps';
  Result[7].Ok := True;
  Result[7].Severe := False;
  Result[7].Detail := CODE888_COST_CAPS_NOTE + '; ' + DoctorCostDetail;
  { C 刀：daemon 可达性行（**只报不拦**：daemon 可选项，本地路径可独立
    工作，故 Severe=False；不可达不抬 doctor 退出码 4）。探测与投影复用
    `code888 daemon status` 同一条路径，不新增网络代码。 }
  SetLength(Result, 11);
  Result[8].Name := 'daemon status';
  Result[8].Severe := False;
  LProbe := DoctorProbeDaemon(AHome);
  LRow := DoctorRowFromProbe(LProbe);
  Result[8].Ok := LRow.Ok;
  Result[8].Detail := LRow.Detail;
  { A01: provider credential source/health (non-severe; fake/replay builtin
    are healthy, a missing real key is a normal unconfigured state). }
  Result[9].Name := 'provider auth';
  Result[9].Severe := False;
  LSecret := TSecrets.Create('');
  try
    LKeyFile := '';
    if ACfg <> nil then
      LKeyFile := Trim(ACfg.GetStr(kConfigKeyProviderKeyFile, ''));
    LAuth := AuthStatusFor(LSecret, ConfiguredProviderName, LKeyFile);
    Result[9].Ok := LAuth.Healthy;
    Result[9].Detail := 'provider=' + LAuth.Provider +
      ' source=' + AuthSourceName(LAuth.Source) +
      ' healthy=' + AuthBoolText(LAuth.Healthy);
    if LAuth.Detail <> '' then
      Result[9].Detail := Result[9].Detail + ' detail=' + LAuth.Detail;
  finally
    LSecret.Free;
  end;
  { 配置里的模型名此前完全无人校验：doctor 只看"有没有 key"，于是配置指向
    一个目录外的模型时自检仍报 healthy，用户要跑到 provider 端才吃 400。
    这里补一行显式说明。注意目录命中与否**不判红**——`CatalogResolve` 的契约
    是「未知模型 passthrough，调用方不得拒绝」，passthrough 是受支持的能力，
    不能因为"不在内置表里"就报不健康。此行的价值是把用户看不见的事实说出来：
    这个名字不是内置模型，能否用取决于 provider 端。 }
  Result[10].Name := 'provider model';
  Result[10].Severe := False;
  LModel := '';
  if ACfg <> nil then
    LModel := Trim(ACfg.GetStr(kConfigKeyProviderModel, ''));
  Result[10].Ok := True;
  if LModel = '' then
    Result[10].Detail := 'unset (provider default)'
  else if (Trim(ACfg.GetStr(kConfigKeyProviderBaseURL, '')) <> '') and
    (ConfiguredProviderName = 'fake') and
    (Trim(ACfg.GetStr(kConfigKeyProviderKeyFile, '')) = '') then
  begin
    { 配置了远端端点却没有可用的 provider 凭据：名字会解析成 fake，请求带着
      fake 的装配去打真端点，用户只会在 provider 端吃 400。这里必须说出来，
      否则 doctor 全绿、用户一脸问号。 }
    Result[10].Ok := False;
    Result[10].Detail := 'provider.base_url=' +
      Trim(ACfg.GetStr(kConfigKeyProviderBaseURL, '')) +
      ' but no provider credential resolves (name=fake, key_file unset); ' +
      'set CODE888_PROVIDER + a key, or point provider.key_file at one';
  end
  else if CatalogResolve(ConfiguredProviderName, LModel, LEntry) then
    Result[10].Detail := 'provider=' + ConfiguredProviderName + ' model=' + LModel +
      ' (builtin)'
  else
    Result[10].Detail := 'provider=' + ConfiguredProviderName + ' model=' + LModel +
      ' is not a builtin model; it is passed through to the provider as-is. ' +
      'Run `code888 models` for known names, or set provider.model accordingly';
end;

{ P2-12 本地估算锚点纯面（cli 单模块：示例腿 1k in/1k out/0 cache 经
  tools.k8 BillingToMicroCents 确定性换算，费率 1000µ¢/k-token 三腿同率；
  行文 `local 1k/1k/0 = <N>mc`；N 恒 2000（(1分1k)*1000*2 腿），门测钉住；
  无 IO、无 config 依赖——费率键未立项前用示例锚点证面可达，不臆造键）。 }
function DoctorCostDetail: string;
var
  B: TToolBilling;
begin
  B.InputTokens := 1000;
  B.OutputTokens := 1000;
  B.CacheTokens := 0;
  B.ToolCalls := 0;
  Result := 'local 1k/1k/0 = ' +
    IntToStr(BillingToMicroCents(B, 1000, 1000, 1000)) + 'mc';
end;

function TrustedServerProfileWarning(const ACfg: TConfig): string;
var
  P: TPermissionProfile;
begin
  Result := '';
  if ACfg = nil then
    Exit;
  P := PermissionProfileFromConfig(ACfg);
  if P in [ppWorkspace, ppFullAccess] then
    Result := 'warning: permission.profile=' + PermissionProfileToStr(P) +
      '（信任档位已启用：write/meta 免确认）';
end;

procedure WarnTrustedServerProfile(const ACfg: TConfig);
var
  LWarn: string;
begin
  LWarn := TrustedServerProfileWarning(ACfg);
  if LWarn <> '' then
    WriteLn(StdErr, LWarn);
end;

function RunLspStdioServer(const ACfg: TConfig; const AToolsEnabled: Boolean): Integer;
begin
  Result := code888.server.facade.RunLspStdioServer(ACfg, AToolsEnabled);
end;

procedure ReportWorkspaceRestore(const Sess: TSession);
var
  Ws: TWorkspace;
  Err, Note: string;
begin
  if RestoreSessionWorkspace(Sess, Ws, Err, Note) then
  begin
    if Ws.State = code888.workspace.core.wsBoundWorktree then
      WriteLn('workspace: attached ', Ws.Root, ' (', WorktreeStateToStr(Ws.State),
        ') active=', Ws.ActiveWorktree)
    else
      WriteLn('workspace: attached ', Ws.Root, ' (',
        WorktreeStateToStr(Ws.State), ')');
    if Note <> '' then
      WriteLn('workspace: ', Note);
    Ws.Free;
  end
  else
    WriteLn('workspace: unavailable: ', Err);
end;

procedure ReportExecContext(const Sess: TSession);
var
  Line: string;
begin
  Line := ExecContextReportText(Sess.SandboxProfile, Sess.SandboxMode,
    Sess.ProviderName);
  if Line <> '' then
    WriteLn(Line);
end;

function RequireWorktreeLifecycle(out ALC: TWorktreeLifecycle): Boolean;
var
  Root, Err: string;
begin
  Result := OpenWorktreeLifecycle(GetCwd, ALC, Root, Err);
  if not Result then
    WriteLn(StdErr, 'error: worktree: ', Err);
end;

function RejectIfDuplicate(const ASeen: Boolean; const AMsg: string): Boolean;
begin
  Result := ASeen;
  if Result then
    WriteLn(StdErr, 'error: ', AMsg);
end;

function CliSafeEndpoint(const AUrl: string): string;
var
  SchemePos, PathPos, AtPos, Q, AuthLen: Integer;
begin
  Result := Trim(AUrl);
  SchemePos := Pos('://', Result);
  if SchemePos > 0 then
  begin
    PathPos := Pos('/', Copy(Result, SchemePos + 3, MaxInt));
    if PathPos = 0 then
      AuthLen := Length(Result) - (SchemePos + 2)
    else
      AuthLen := PathPos - 1;
    AtPos := Pos('@', Copy(Result, SchemePos + 3, AuthLen));
    if AtPos > 0 then
      Delete(Result, SchemePos + 3, AtPos);
  end;
  Q := Pos('?', Result);
  if Q > 0 then
    Result := Copy(Result, 1, Q - 1);
  Q := Pos('#', Result);
  if Q > 0 then
    Result := Copy(Result, 1, Q - 1);
end;

{ R-B3 刀 3：config → 装配注入。零打印密钥；任何一步失败具名拒（fail-closed）。
  装配值优先级由 provider.assemble.ConfigEnv 单源裁决（注入非空 > env > 缺省），
  本函数只负责「读配置 + 读 key_file + 调用 setter」，不解释 provider 语义。 }
function CliProviderKeyFilePermOk(APermBits: Integer): Boolean;
var
  OwnerRW: Integer;
begin
  OwnerRW := Integer(PermOwnerRead) or Integer(PermOwnerWrite);
  { 恰好 owner rw，group/other 全零（含 exec 位也拒）。 }
  Result := (APermBits and OwnerRW = OwnerRW) and
            (APermBits and (not OwnerRW) = 0);
end;

function ApplyProviderConfig(ACfg: TConfig): string;
var
  Base, KeyFile, Model, Stream, Key, LKeyError: string;
  EnvName, EnvVal: string;
begin
  Result := '';
  if ACfg = nil then
    Exit;
  Base := Trim(ACfg.GetStr(kConfigKeyProviderBaseURL, ''));
  KeyFile := Trim(ACfg.GetStr(kConfigKeyProviderKeyFile, ''));
  Model := Trim(ACfg.GetStr(kConfigKeyProviderModel, ''));
  Stream := Trim(ACfg.GetStr(kConfigKeyProviderStream, ''));
  Key := '';
  { R128：`provider.key_file` 支持 `{env:VAR}` 形式，直接引用环境变量。

    对手 opencode 早已支持 `{env:VAR}`（配置模板化，CI/容器里很常用）。
    我们此前只能指向一个文件——把配置写进版本库时，文件路径无法跨机器复用，
    而环境变量名可以。

    安全性不变：key 仍然**不落盘**（env 本来就在进程环境里），
    只是多了一种「不写死文件路径」的取值方式。

    形如：
        provider.key_file = "{env:MY_KEY}"
    取不到该变量时报错（而不是静默用空 key），且错误里点名变量名，
    否则用户会看到「缺 key」却不知道是环境变量没传。 }
  if (Length(KeyFile) > 6) and (Copy(KeyFile, 1, 5) = '{env:') and
     (KeyFile[Length(KeyFile)] = '}') then
  begin
    EnvName := Copy(KeyFile, 6, Length(KeyFile) - 6);
    EnvVal := GetEnv(EnvName);
    if EnvVal = '' then
      Exit('config: provider.key_file refers to environment variable "' +
        EnvName + '" but it is empty or unset');
    Key := EnvVal;
    KeyFile := '';   { 已从 env 取到，不再走文件读取 }
  end;
  if KeyFile <> '' then
  begin
    if not SecretFileReadChecked(KeyFile, 'config: provider.key_file', Key, LKeyError) then
      Exit(LKeyError);
  end;
  { 全空 = 未配置，逐字回落 env/装配缺省（旧行为零变）。 }
  if (Base = '') and (Key = '') and (Model = '') and (Stream = '') then
    Exit;
  SetOpenAIProviderConfig(Base, Key, Model, Stream);
  { A04: provider.model is the model fallback for all families; env wins. }
  if Model <> '' then
    SetProviderModelOverride(Model);
end;

procedure ResetProviderInjection;
begin
  ClearOpenAIProviderConfig;
end;


procedure KeepLastGoodConfig(const APath: string);
var
  Data, Old: TBytes;
  Tmp: string;
  Same: Boolean;
  I: Integer;
begin
  try
    if not FileExists(APath) then
      Exit;
    Data := ReadFile(APath);
    Same := False;
    if FileExists(APath + '.last-good.bak') then
    begin
      Old := ReadFile(APath + '.last-good.bak');
      Same := Length(Old) = Length(Data);
      if Same then
        for I := 0 to High(Data) do
          if Old[I] <> Data[I] then
          begin
            Same := False;
            Break;
          end;
    end;
    if Same then
      Exit;
    Tmp := APath + '.last-good.tmp';
    WriteFile(Tmp, Data, TFilePermission($180));
    Rename(Tmp, APath + '.last-good.bak');
  except
    try
      if FileExists(APath + '.last-good.tmp') then
        Remove(APath + '.last-good.tmp');
    except
    end;
  end;
end;

end.
