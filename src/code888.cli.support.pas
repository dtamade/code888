unit code888.cli.support;
{**
 * CLI 装配单源：config schema + 权限上下文 + doctor 诊断 + 信任档位 + 恢复报告 + lifecycle 装配。
 * 有 IO 仅限只读检查与报告打印；写盘/网络由 handlers 经 runtime/server 门面持有。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  code888.config,
  code888.session,
  code888.workspace.core,
  code888.workspace.permission,
  code888.workspace.worktree,
  code888.cli.base;

function BuildCliConfigSchema: TConfigSchema;
function BuildAnalyzePermissionContext(const AAllowCls, ADenyCls: TPClassSet;
  const AProfile: TPermissionProfile; const ACfg: TConfig): TPermissionContext;
function DoctorBinaryPresent(const AExePath: string): Boolean;
function BuildDoctorDiag(const AExePath, AHome, ACwd: string): TDiagItemArray;
function TrustedServerProfileWarning(const ACfg: TConfig): string;
procedure WarnTrustedServerProfile(const ACfg: TConfig);
function RunLspStdioServer(const ACfg: TConfig = nil;
  const AToolsEnabled: Boolean = False): Integer;
procedure ReportWorkspaceRestore(const Sess: TSession);
procedure ReportExecContext(const Sess: TSession);
function RequireWorktreeLifecycle(out ALC: TWorktreeLifecycle): Boolean;
function RejectIfDuplicate(const ASeen: Boolean; const AMsg: string): Boolean;

implementation

uses
  nextpas.core.base,
  nextpas.core.fs,
  nextpas.core.path,
  nextpas.core.process.sandbox,
  code888.version,
  code888.runtime,
  code888.runtime.env,
  code888.server.facade,
  code888.workspace.restore,
  code888.cli.format;

function BuildCliConfigSchema: TConfigSchema;
var
  R: TConfigRule;
  Keys: array of string;
  I: Integer;
begin
  { C6键收敛：补四缺 tools.review_high_risk(cvBool)/
    agent.budget_warn_threshold(cvInt Min0)/
    runtime.doom_loop_threshold(cvInt Min0)/share(cvStr)；
    D9核定：键表共39键（含share；share为cli export中继键，消费见cli.pas:606）；
    收紧走两阶段（现版告警→下版退出 3，版号见 docs/config/CONTRACT）；
    provider.fallback/render_mermaid 有消费接线，保留不删。 }
  Keys := TStringArray.Create(
    'agent.max_rounds', 'agent.token_budget', 'agent.tool_budget',
    'agent.compaction_budget', 'provider.retry_max',
    'provider.retry_initial_delay_ms', 'provider.retry_max_delay_ms',
    'provider.rate_per_second', 'provider.rate_burst',
    'provider.throttle_max_wait_ms', 'provider.fallback',
    'provider.hedge_delay_ms', 'model.small_provider',
    'permission.profile', 'tools.exec_timeout_ms',
    'tools.fetch_timeout_ms', 'tools.fetch_max_bytes',
    'tools.exec_allowlist', 'tools.net_allowed_domains',
    'tools.sandbox', 'tools.sandbox_writable',
    'hooks.tool_gate', 'hooks.trusted_sources',
    'render_mermaid', 'status_line', 'status_line_items',
    'status_line_command', 'status_line_refresh', 'status_line_padding',
    'session.project_roots', 'clipboard',
    'keybinds.cancel', 'keybinds.subview_next',
    'keybinds.scroll_top', 'keybinds.scroll_bottom',
    'tools.review_high_risk', 'agent.budget_warn_threshold',
    'runtime.doom_loop_threshold', 'share',
    'hub.enabled', 'hub.url', 'hub.transport', 'hub.heartbeat_s',
    'hub.backoff_s', 'tools.exec_mem_limit_mb', 'tools.exec_cpu_limit_s');
  Result := nil;
  SetLength(Result, Length(Keys));
  for I := 0 to High(Keys) do
  begin
    if Keys[I] = 'permission.profile' then
    begin
      R := SchemaRule(Keys[I], cvStr);
      SetLength(R.Enum, 3);
      R.Enum[0] := 'read-only';
      R.Enum[1] := 'workspace';
      R.Enum[2] := 'full-access';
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
            (Keys[I] = 'tools.net_allowed_domains') or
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
    { t13t：`keybinds.<动作>` 四键只登记存在性（cvStr，值不校验）。
      合法键串的词表在 keybinds 单元（ParseKeybindValue），schema 侧复刻一份
      必然漂移；未知动作名由 TrySetKeybind 结构层拒。空串合法 = 显式解绑，
      故这里不能设 Enum（Enum 会把空串拦在启动前）。 }
    else if (Keys[I] = 'keybinds.cancel') or
            (Keys[I] = 'keybinds.subview_next') or
            (Keys[I] = 'keybinds.scroll_top') or
            (Keys[I] = 'keybinds.scroll_bottom') then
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

function BuildDoctorDiag(const AExePath, AHome, ACwd: string): TDiagItemArray;
begin
  Result := nil;
  SetLength(Result, 6);
  Result[0].Name := 'build binary';
  Result[0].Ok := DoctorBinaryPresent(AExePath);
  Result[0].Severe := True;
  if not Result[0].Ok then
    Result[0].Detail := 'running binary not found: ' + AExePath;
  Result[1].Name := 'openai key';
  Result[1].Ok := GetEnv('CODE888_OPENAI_API_KEY') <> '';
  if not Result[1].Ok then
    Result[1].Detail := 'CODE888_OPENAI_API_KEY not set (fake provider ok)';
  Result[2].Name := 'claude key';
  Result[2].Ok := GetEnv('CODE888_CLAUDE_API_KEY') <> '';
  if not Result[2].Ok then
    Result[2].Detail := 'CODE888_CLAUDE_API_KEY not set (fake provider ok)';
  Result[3].Name := 'user config';
  Result[3].Ok := FileExists(PathJoinN([AHome, 'config.toml']));
  if not Result[3].Ok then
    Result[3].Detail := PathJoinN([AHome, 'config.toml']) + ' not found (optional)';
  Result[4].Name := 'project config';
  Result[4].Ok := FileExists(PathJoinN([ACwd, '.code888', 'config.toml']));
  if not Result[4].Ok then
    Result[4].Detail := PathJoinN([ACwd, '.code888', 'config.toml']) + ' not found (optional)';
  { L6 codeServer888 §5b：hub/执行上限生效值行（未配显缺省；越界标未强制，
    落地前只报不拦，见 §5b doctor 行）。 }
  Result[5].Name := 'hub/exec limits';
  Result[5].Ok := True;
  Result[5].Detail := 'hub.enabled=false hub.transport=auto heartbeat=15s ' +
    'exec_mem=512MB exec_cpu=60s (defaults; unforced until L6 lands)';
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

end.
