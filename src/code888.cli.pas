unit code888.cli;
{**
 * CLI（D22 / D23）：version/help + 会话旗标 -r/--resume、-c/--continue。
 * 落盘只经 session.LoadSession / FindRecent；不手写 jsonl。
 * 禁止 uses FPC SysUtils。
 *}

{$I nextpas.core.settings.inc}

interface

{ 公开面仅依赖契约类型单元；装配细节下沉 implementation。 }
uses
  code888.config,
  code888.session,
  code888.workspace.permission;

type
  TCliCommand = (
    ccNone,
    ccVersion,
    ccTui,
    ccHelp,
    ccAnalyze,
    ccServerLsp,
    ccServerDaemon,
    ccServerSchema,   { M12 后置刀: server schema [--out file] }
    ccResume,
    ccContinue,
    ccSessionId,   { -s id：有则载，无则建 }
    ccDoctor,      { M11: 环境自检 }
    ccCompletion,  { M11: shell 补全生成 }
    ccSessionList,  { D19: session list——当前 workspace 会话列表（含绑定缓存） }
    ccUnknown
  );

  TCliStringArray = array of string;

  TCliSessionMode = (
    csmNone,
    csmContinue,   { -c：FindRecent + Load }
    csmResume,     { -r id：仅已存在 }
    csmSessionId   { -s id：有则载无则建 }
  );

{ M9 S4: cli 已知配置键 schema（值校验：类型/范围/枚举） }
function BuildCliConfigSchema: TConfigSchema;

function RunCli(const Args: array of string): Integer;
procedure PrintHelp;
function ParseCliCommand(const Args: array of string; out Cmd: TCliCommand;
  out Rest: TCliStringArray; out SessMode: TCliSessionMode;
  out SessId: string): Integer;
{ M11 S2/D-Deep7: 组装 analyze 权限上下文——默认基线 + --allow/--deny 覆写 +
  permission.profile 档位 + config 白名单键（tools.exec_allowlist /
  tools.net_allowed_domains）；纯数据无 IO，可单测。 }
function BuildAnalyzePermissionContext(const AAllowCls, ADenyCls: TPClassSet;
  const AProfile: TPermissionProfile; const ACfg: TConfig): TPermissionContext;
{ D19: session list 纯格式化——plain 多行文本（含 bound_worktree_id）}
function SessionMetaToPlain(const AList: TSessionMetaArray): string;
{ D19: session list 纯格式化——JSON 裸数组（逐条复用 session.MetaToJSON，
  零新 codec）；items 封装由输出层决定（cli 对齐 doctor 的 {"items":[...]}）}
function SessionMetaToJSON(const AList: TSessionMetaArray): string;
{ M11 doctor: 运行中二进制存在性判定（CWD 无关；对照 codex 安装检查，拒 opencode 无 doctor 面） }
function DoctorBinaryPresent(const AExePath: string): Boolean;
{ M12 S2: server lsp --stdio;AToolsEnabled = --tools(开 server 工具面 S5) }
function RunLspStdioServer(const ACfg: TConfig = nil;
  const AToolsEnabled: Boolean = False): Integer;
{ M12 S11: 端口解析（全数字 → UInt16；非法/越界 → 0）}
function StrToUInt16Safe(const S: string): UInt16;
{ M13×D-Deep7 刀 9: server 直跑档位告知（无交互确认渠道，对齐 analyze
  warning 文案；信任档位在 server 工具装配/开工具时直接生效） }
procedure WarnTrustedServerProfile(const ACfg: TConfig);

implementation

{ 装配实现依赖：参数解析/权限/各 surface 装配仅本节可见。
  server 对外经 daemon/auth/schema；rpc/transport/agent/gate 仅 stdio 分支直连用。 }
uses
  nextpas.core.base,
  nextpas.core.errors,
  nextpas.core.fs,
  nextpas.core.path,
  nextpas.core.process.sandbox,
  nextpas.core.text.builder,
  nextpas.core.platform.console,
  code888.version,
  code888.protocol,
  code888.provider,
  code888.provider.fake,
  code888.runtime,
  code888.tools,
  code888.server.rpc,
  code888.server.transport,
  code888.server.agent,
  code888.server.gate,
  code888.server.daemon,
  code888.server.auth,
  code888.server.schema,
  code888.workspace,
  code888.workspace.restore,
  code888.tui.launch,
  code888.tui.facade;

type
  TDiagItem = record
    Name: string;
    Detail: string;
    Ok: Boolean;
    Severe: Boolean;  { 严重项：fail 时驱动退出码 4；非严重项仅提示 }
  end;

{ M12 后置刀: 回环地址判定（IPv4/IPv6 字面量 + localhost；鉴权豁免依据）}
function IsLoopbackAddress(const AAddr: string): Boolean;
begin
  Result := (AAddr = '127.0.0.1') or (AAddr = 'localhost') or (AAddr = '::1');
end;

{ M9 S4: cli 已知配置键 schema（值校验：类型/范围/枚举） }
function BuildCliConfigSchema: TConfigSchema;
var
  R: TConfigRule;
  Keys: array of string;
  I: Integer;
begin
  { P8: 两遍法——先列全部键，一次 SetLength 分配，避免逐条扩容 }
  Keys := TStringArray.Create(
    'agent.max_rounds', 'agent.token_budget', 'agent.tool_budget',
    'agent.compaction_budget', 'provider.retry_max',
    'provider.retry_initial_delay_ms', 'provider.retry_max_delay_ms',
    'provider.rate_per_second', 'provider.rate_burst',
    'provider.throttle_max_wait_ms', 'provider.fallback',
    'provider.hedge_delay_ms',
    'permission.profile', 'tools.exec_timeout_ms',
    'tools.exec_allowlist', 'tools.net_allowed_domains',
    'tools.sandbox', 'tools.sandbox_writable',
    'hooks.tool_gate', 'hooks.trusted_sources',
    'render_mermaid', 'status_line', 'status_line_items',
    'status_line_command', 'status_line_refresh', 'status_line_padding',
    'session.project_roots', 'clipboard');
  SetLength(Result, Length(Keys));
  for I := 0 to High(Keys) do
  begin
    if Keys[I] = 'permission.profile' then
    begin
      { D-Deep7: 档位枚举校验；坏值 → 退出码 3（CLI 层提前拦截，
        模块级 ParsePermissionProfile 仍 fail-closed 兜底） }
      R := SchemaRule(Keys[I], cvStr);
      SetLength(R.Enum, 3);
      R.Enum[0] := 'read-only';
      R.Enum[1] := 'workspace';
      R.Enum[2] := 'full-access';
    end
    else if Keys[I] = 'tools.sandbox' then
    begin
      { D29: Exec OS 沙箱档位（缺省 none=不包装；bwrap 需环境可用，校验见后）。
        enum 值经 runtime SandboxModeToStr 单点生成，档位名只在 runtime 出现一次 }
      R := SchemaRule(Keys[I], cvStr);
      SetLength(R.Enum, 2);
      R.Enum[0] := SandboxModeToStr(sbmNone);
      R.Enum[1] := SandboxModeToStr(sbmBwrap);
    end
    else if Keys[I] = 'tools.sandbox_writable' then
    begin
      { D29: 沙箱可写挂载（宿主路径[=沙箱路径]；空=仅逻辑根） }
      R := SchemaRule(Keys[I], cvStrArray);
    end
    else if Keys[I] = 'hooks.tool_gate' then
    begin
      { M10 S5: hooks 门档总开关（bool） }
      R := SchemaRule(Keys[I], cvBool);
    end
    else if Keys[I] = 'hooks.trusted_sources' then
    begin
      { M10 S5: hooks 信任来源白名单（string array） }
      R := SchemaRule(Keys[I], cvStrArray);
    end
    else if Keys[I] = 'tools.exec_timeout_ms' then
    begin
      { S12: Exec 单次执行超时（毫秒；0=内建默认 2min，见 CODE888_TOOL_EXEC_DEFAULT_TIMEOUT_MS） }
      R := SchemaRule(Keys[I], cvInt);
      R.Min := 0;
      R.Max := CODE888_TOOL_EXEC_MAX_TIMEOUT_MS;
    end
    else if (Keys[I] = 'tools.exec_allowlist') or
            (Keys[I] = 'tools.net_allowed_domains') or
            (Keys[I] = 'session.project_roots') then
    begin
      { S12: config 白名单键通道——Exec 命令主名 / Net 域名数组;
        K93: 多根迁移候选目录登记（launch 装配消费） }
      R := SchemaRule(Keys[I], cvStrArray);
    end
    else if Keys[I] = 'render_mermaid' then
    begin
      { 刀 38: mermaid 渲染设置枚举（TUI 消费；坏值 → 退出码 3 CLI 层拦截，
        ParseRenderMermaid 仍 fail-safe 回退 auto 兜底） }
      R := SchemaRule(Keys[I], cvStr);
      SetLength(R.Enum, 3);
      R.Enum[0] := 'auto';
      R.Enum[1] := 'on';
      R.Enum[2] := 'off';
    end
    else if Keys[I] = 'status_line' then
    begin
      { 刀 40: 状态行模式枚举（builtin/off——锚 grok StatusLineType
        builtin/disabled；坏值 → 退出码 3 CLI 层拦截，
        ParseStatusLineMode 仍 fail-safe 回退 builtin 兜底） }
      R := SchemaRule(Keys[I], cvStr);
      SetLength(R.Enum, 2);
      R.Enum[0] := 'builtin';
      R.Enum[1] := 'off';
    end
    else if Keys[I] = 'status_line_items' then
    begin
      { 刀 40: 状态行段清单（数组；元素宽容——未知段名 TUI 层跳过，
        锚 grok lenient items，不 CLI 拦截） }
      R := SchemaRule(Keys[I], cvStrArray);
    end
    else if Keys[I] = 'status_line_command' then
    begin
      { K103：command 型状态行外进程命令（用户自配自担；空=不启用 command 段） }
      R := SchemaRule(Keys[I], cvStr);
    end
    else if Keys[I] = 'status_line_refresh' then
    begin
      { K103：command 段刷新间隔秒（钳 1..86400，缺省 10s 锚 grok；
        CLI 层显式坏值退出 3，TUI 层仍 fail-safe 回退 10） }
      R := SchemaRule(Keys[I], cvInt);
      R.Min := CODE888_INTERVAL_MIN_SEC;
      R.Max := CODE888_INTERVAL_MAX_SEC;
    end
    else if Keys[I] = 'status_line_padding' then
    begin
      { K108：状态行两侧留白 0..16/侧（锚 grok MAX_PADDING_PER_SIDE=16；
        CLI 层显式坏值退出 3，TUI 层仍 fail-safe 钳制） }
      R := SchemaRule(Keys[I], cvInt);
      R.Min := CODE888_STATUS_PADDING_MIN;
      R.Max := CODE888_STATUS_PADDING_MAX;
    end
    else if Keys[I] = 'clipboard' then
    begin
      { 刀 48: 剪贴板通道枚举（auto/osc52/external/off——锚 codex
        clipboard_copy.rs 路由 + core TClipboard Detect；坏值 → 退出码 3
        CLI 层拦截，ParseClipboardSetting 仍 fail-safe 回退 auto 兜底） }
      R := SchemaRule(Keys[I], cvStr);
      SetLength(R.Enum, 4);
      R.Enum[0] := 'auto';
      R.Enum[1] := 'osc52';
      R.Enum[2] := 'external';
      R.Enum[3] := 'off';
    end
    else if Keys[I] = 'provider.rate_per_second' then
    begin
      { C2: 限流速率（float，0=禁用）；范围 0..1000 rps }
      R := SchemaRule(Keys[I], cvFloat);
      R.Min := 0;
      R.Max := 1000;
    end
    else if Keys[I] = 'provider.rate_burst' then
    begin
      { C2: 令牌桶突发（int，默认 1）；范围 0..1000 }
      R := SchemaRule(Keys[I], cvInt);
      R.Min := 0;
      R.Max := 1000;
    end
    else if Keys[I] = 'provider.throttle_max_wait_ms' then
    begin
      { C2: 限流等待上限（ms，默认 30000） }
      R := SchemaRule(Keys[I], cvInt);
      R.Min := 0;
      R.Max := 120000;
    end
    else if Keys[I] = 'provider.fallback' then
    begin
      { C3: 容灾链 provider 名数组（空=单家） }
      R := SchemaRule(Keys[I], cvStrArray);
    end
    else if Keys[I] = 'provider.hedge_delay_ms' then
    begin
      { C4: 对冲延迟（ms，0=off）；范围 0..60000，>0 显式 opt-in 双倍成本 }
      R := SchemaRule(Keys[I], cvInt);
      R.Min := 0;
      R.Max := 60000;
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

procedure PrintHelp;
begin
  WriteLn('Usage: code888 [session-flags] <command> [options]');
  WriteLn;
  WriteLn('Session flags (D23, mutually exclusive):');
  WriteLn('  -r, --resume <id>   Load existing session; missing → exit 1; corrupt → 2');
  WriteLn('  -c, --continue      Resume most recent under workspace-key; empty → 1; corrupt → 2');
  WriteLn('  -s, --session-id <id>  Load existing or create id under workspace-key');
  WriteLn;
  WriteLn('Commands:');
  WriteLn('  version          Print version and exit');
  WriteLn('  help, --help     Show this help');
  WriteLn('  analyze <prompt…>  Run a single analysis turn (uses session store)');
  WriteLn('  doctor           Environment self-check (--format json)');
  WriteLn('  session list     List sessions under the current workspace');
  WriteLn('  completion <shell>  Generate shell completion (bash|zsh)');
  WriteLn('  server lsp       LSP server over stdio (--stdio; --tools enables built-in tool surface)');
  WriteLn('  server daemon    TCP JSON-RPC daemon (--addr [--port] [--uds <path>]);');
  WriteLn('                   auth: CODE888_SERVER_PASSWORD / home server.auth (0600)');
  WriteLn('                   --tools enables built-in tool surface');
  WriteLn('  server schema    Print server JSON-RPC schema (--out <file>)');
  WriteLn;
  WriteLn('Options:');
  WriteLn('  --format plain|json|jsonl  Output format (analyze/doctor/session list)');
  WriteLn('  --allow/--deny <class>     Permission class override (read|write|exec|net|meta|pure)');
  WriteLn('  --profile <p>              Explicit exec identity (read-only|workspace|full-access; analyze only,');
  WriteLn('                             mismatch with session record -> reject)');
  WriteLn('  --sandbox <s>              Explicit sandbox identity (none|bwrap; analyze only, same check)');
  WriteLn;
  WriteLn('Exit codes: 0 ok | 1 usage/missing resume | 2 runtime/corrupt/unimplemented | 3 config error | 4 doctor env problem | 5 completion unsupported');
end;

{ P9: 会话旗标三分支（-r/-c/-s）收敛——冲突检查 + 带值旗标消费统一路径。
  AHasValue=False（-c）：仅冲突检查。返回 False = 非法（调用方置 Result=1）。 }
function SetSessionMode(const AMode: TCliSessionMode; const AValue: string;
  const AHasValue: Boolean; var ACurMode: TCliSessionMode; var ASessId: string): Boolean;
begin
  Result := False;
  if ACurMode <> csmNone then
    Exit;
  if AHasValue then
  begin
    if AValue = '' then
      Exit;
    ASessId := AValue;
  end;
  ACurMode := AMode;
  Result := True;
end;

function BuildAnalyzePermissionContext(const AAllowCls, ADenyCls: TPClassSet;
  const AProfile: TPermissionProfile; const ACfg: TConfig): TPermissionContext;
begin
  { 默认基线 + profile + config 白名单键由 runtime 工厂单点提供；
     --allow/--deny 覆写是 cli 旗标概念，在此叠加 }
  Result := BuildDefaultPermissionContext(AProfile, ACfg);
  Result.AllowClasses := AAllowCls;
  Result.DenyClasses := ADenyCls;
end;

function SessionMetaToPlain(const AList: TSessionMetaArray): string;
var
  I: Integer;
  B: IStringBuilder;
  LCap: SizeUInt;
  LBind: string;
begin
  if Length(AList) = 0 then
    Exit('');
  { 按总长预分配：字段和 + 行固定开销 52 + 换行分隔 }
  LCap := 0;
  for I := 0 to High(AList) do
  begin
    if AList[I].BoundWorktreeId = '' then
      LCap := LCap + SizeUInt(Length(AList[I].Id) + Length(AList[I].UpdatedAt) +
        Length(AList[I].Title) + 53)
    else
      LCap := LCap + SizeUInt(Length(AList[I].Id) + Length(AList[I].UpdatedAt) +
        Length(AList[I].BoundWorktreeId) + Length(AList[I].Title) + 52);
  end;
  B := MakeStringBuilder(TBufEstimateWithMin(
    TBufEstimateForJoin(LCap, SizeUInt(Length(AList)), 1)));
  for I := 0 to High(AList) do
  begin
    if I > 0 then
      B.AppendChar(#10);
    LBind := AList[I].BoundWorktreeId;
    if LBind = '' then
      LBind := '-';
    B.AppendStr(AList[I].Id);
    B.AppendStr('  ');
    B.AppendStr(AList[I].UpdatedAt);
    B.AppendStr('  msgs=');
    B.AppendInt(AList[I].MessageCount);
    B.AppendStr('  events=');
    B.AppendInt(AList[I].EventCount);
    B.AppendStr('  bound=');
    B.AppendStr(LBind);
    if AList[I].Title <> '' then
    begin
      B.AppendStr('  ');
      B.AppendStr(AList[I].Title);
    end;
  end;
  Result := B.ToString;
end;

function SessionMetaToJSON(const AList: TSessionMetaArray): string;
var
  I: Integer;
  B: IStringBuilder;
  LCap: SizeUInt;
begin
  if Length(AList) = 0 then
    Exit('[]');
  { 按总长预分配：字段和 + 单条 JSON 键/标点开销 256 + 逗号分隔 + 首尾括号 }
  LCap := 0;
  for I := 0 to High(AList) do
    LCap := LCap + SizeUInt(Length(AList[I].Id) + Length(AList[I].WorkspaceKey) +
      Length(AList[I].Root) + Length(AList[I].Title) + Length(AList[I].UpdatedAt) +
      Length(AList[I].BoundWorktreeId) + Length(AList[I].SandboxProfile) +
      Length(AList[I].SandboxMode) + Length(AList[I].ParentSessionId) +
      Length(AList[I].ProjectId) + 256);
  B := MakeStringBuilder(TBufEstimateWithMin(
    TBufEstimateForJoin(LCap, SizeUInt(Length(AList)), 1) + 2));
  B.AppendChar('[');
  for I := 0 to High(AList) do
  begin
    if I > 0 then
      B.AppendChar(',');
    { 逐条复用 session.MetaToJSON（含 bound_worktree_id；单条 codec 唯一实现） }
    B.AppendStr(MetaToJSON(AList[I]));
  end;
  B.AppendChar(']');
  Result := B.ToString;
end;

function DoctorBinaryPresent(const AExePath: string): Boolean;
begin
  Result := FileExists(AExePath);
end;

{ M7×D19 恢复语义闭环（刀 1+2+3）：恢复报告——成功打印 attached/bound 行（附绑定失效
  提示）；失败打印 unavailable 行。会话本身已恢复，不改变退出码：尽力恢复 +
  显式告知（对照 opencode workspace-unavailable 显式对话框），
  不 fail-closed 判死旧元数据/非 git 目录下的会话。
  （装配服务本体在 code888.workspace.restore，cli/TUI 共用） }
procedure ReportWorkspaceRestore(const Sess: TSession);
var
  Ws: TWorkspace;
  Err, Note: string;
begin
  if RestoreSessionWorkspace(Sess, Ws, Err, Note) then
  begin
    if Ws.State = wsBoundWorktree then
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

{ M7×D19 刀 4：执行上下文报告——记录非空时打印会话上次装配的权限/沙箱档位 }
procedure ReportExecContext(const Sess: TSession);
begin
  if (Sess.SandboxProfile = '') and (Sess.SandboxMode = '') then
    Exit;
  WriteLn('exec_context ', 'sandbox_profile=', Sess.SandboxProfile,
    ' sandbox_mode=', Sess.SandboxMode);
end;

function ParseCliCommand(const Args: array of string; out Cmd: TCliCommand;
  out Rest: TCliStringArray; out SessMode: TCliSessionMode;
  out SessId: string): Integer;
var
  I, N: Integer;
  A: string;
  Positional: TCliStringArray;
  PCount: Integer;
begin
  Cmd := ccNone;
  SetLength(Rest, 0);
  SessMode := csmNone;
  SessId := '';
  Result := 0;
  SetLength(Positional, 0);
  PCount := 0;

  I := 0;
  while I <= High(Args) do
  begin
    A := Args[I];
    if (A = '-r') or (A = '--resume') then
    begin
      if I >= High(Args) then
      begin
        Result := 1;
        Exit;
      end;
      Inc(I);
      if not SetSessionMode(csmResume, Args[I], True, SessMode, SessId) then
      begin
        Result := 1;
        Exit;
      end;
    end
    else if (A = '-c') or (A = '--continue') then
    begin
      if not SetSessionMode(csmContinue, '', False, SessMode, SessId) then
      begin
        Result := 1;
        Exit;
      end;
    end
    else if (A = '-s') or (A = '--session-id') then
    begin
      if I >= High(Args) then
      begin
        Result := 1;
        Exit;
      end;
      Inc(I);
      if not SetSessionMode(csmSessionId, Args[I], True, SessMode, SessId) then
      begin
        Result := 1;
        Exit;
      end;
    end
    else
    begin
      SetLength(Positional, PCount + 1);
      Positional[PCount] := A;
      Inc(PCount);
    end;
    Inc(I);
  end;

  if PCount = 0 then
  begin
    if SessMode = csmResume then
    begin
      Cmd := ccResume;
      Exit;
    end;
    if SessMode = csmContinue then
    begin
      Cmd := ccContinue;
      Exit;
    end;
    if SessMode = csmSessionId then
    begin
      Cmd := ccSessionId;
      Exit;
    end;
    Cmd := ccHelp;
    Exit;
  end;

  A := Positional[0];
  if (A = 'version') or (A = '--version') or (A = '-V') then
  begin
    Cmd := ccVersion;
    Exit;
  end;
  if A = 'tui' then
  begin
    Cmd := ccTui;
    Exit;
  end;
  if (A = 'help') or (A = '--help') or (A = '-h') then
  begin
    Cmd := ccHelp;
    Exit;
  end;
  if A = 'analyze' then
  begin
    Cmd := ccAnalyze;
    N := PCount - 1;
    SetLength(Rest, N);
    for I := 1 to PCount - 1 do
      Rest[I - 1] := Positional[I];
    Exit;
  end;
  if A = 'doctor' then
  begin
    Cmd := ccDoctor;
    N := PCount - 1;
    SetLength(Rest, N);
    for I := 1 to PCount - 1 do
      Rest[I - 1] := Positional[I];
    Exit;
  end;
  if A = 'completion' then
  begin
    Cmd := ccCompletion;
    N := PCount - 1;
    SetLength(Rest, N);
    for I := 1 to PCount - 1 do
      Rest[I - 1] := Positional[I];
    Exit;
  end;
  if A = 'server' then
  begin
    if (PCount >= 2) and (Positional[1] = 'lsp') then
    begin
      Cmd := ccServerLsp;
      N := PCount - 2;
      SetLength(Rest, N);
      for I := 2 to PCount - 1 do
        Rest[I - 2] := Positional[I];
      Exit;
    end;
    if (PCount >= 2) and (Positional[1] = 'daemon') then
    begin
      Cmd := ccServerDaemon;
      N := PCount - 2;
      SetLength(Rest, N);
      for I := 2 to PCount - 1 do
        Rest[I - 2] := Positional[I];
      Exit;
    end;
    if (PCount >= 2) and (Positional[1] = 'schema') then
    begin
      Cmd := ccServerSchema;
      N := PCount - 2;
      SetLength(Rest, N);
      for I := 2 to PCount - 1 do
        Rest[I - 2] := Positional[I];
      Exit;
    end;
    Cmd := ccUnknown;
    Result := 1;
    Exit;
  end;
  if A = 'session' then
  begin
    { D19: session list——当前 workspace-key 会话列表（-c 同桶语义） }
    if (PCount >= 2) and (Positional[1] = 'list') then
    begin
      Cmd := ccSessionList;
      N := PCount - 2;
      SetLength(Rest, N);
      for I := 2 to PCount - 1 do
        Rest[I - 2] := Positional[I];
      Exit;
    end;
    Cmd := ccUnknown;
    Result := 1;
    Exit;
  end;

  { bare -r/-c/-s already handled; unknown positional with session flag → usage }
  if (SessMode = csmResume) or (SessMode = csmContinue) or
    (SessMode = csmSessionId) then
  begin
    Cmd := ccUnknown;
    Result := 1;
    Exit;
  end;

  Cmd := ccUnknown;
  Result := 1;
end;

function RunCli(const Args: array of string): Integer;
var
  Cmd: TCliCommand;
  Rest: TCliStringArray;
  ParseRc: Integer;
  SessMode: TCliSessionMode;
  SessId: string;
  Home, WKey, Recent: string;
  Sess: TSession;
  Cfg: TConfig;
  CfgArgs: array of string;
  I, J: Integer;
  A: string;
  UserCfg, ProjCfg: string;
  Discovered: TCliStringArray;
  { M9 S4: 值校验结果 }
  Err: TStringArray;
  { M11: analyze 真跑 }
  Prompt: string;
  ToolsWanted: Boolean;
  { M12 S2: server lsp 传输旗标 }
  LspStdio: Boolean;
  { M12 S11: server daemon 参数 }
  DAddr: string;
  DPort: UInt16;
  { M12 后置刀: UDS 控制面路径 + 鉴权 token }
  DUds: string;
  DToken: string;
  { M12 后置刀: --uds 父目录权限校验 + server schema --out }
  DDir: string;
  DInfo: TFileInfo;
  SchemaOut: string;
  SchemaText: string;
  Prov: TLLMProvider;
  Rt: TRuntime;
  Msg: TMessage;
  K: Integer;
  List: TSessionMetaArray;  { D19: session list 输出 }
  { M11: --format / --allow / --deny }
  Fmt: string;
  AllowCls, DenyCls: TPClassSet;
  PCls: TPermissionClass;
  { M7×D19 刀 7: 显式身份旗标（--profile/--sandbox 词面；''=未请求） }
  ReqProfile, ReqSandbox: string;
  { M7×D19 刀 7: analyze 生效档位/对比（Effective 值 + 拒绝面输出） }
  EffProfileParsed: TPermissionProfile;
  EffSandboxStr: string;
  MatchOK: Boolean;
  ReqProfileEff, ReqSandboxEff: string;
  RecProfileN, RecModeN, ARecText, AReqText, ANoteText: string;
  RecText, ReqText: string;
  { D-Deep7: config `permission.profile` 提取值（config 校验后即释放，需先落局部） }
  ProfileParsed: TPermissionProfile;
  Shell: string;
  { M11: doctor 诊断 }
  Diag: array of TDiagItem;
  DCount, DIdx: Integer;
  DKey: string;
  Drc: Integer;
begin
  { M11: --config <path> / --tools / --format / --allow / --deny 任意位置提取 }
  Cfg := nil;
  ToolsWanted := False;
  LspStdio := False;
  Fmt := 'plain';
  AllowCls := [];
  DenyCls := [];
  ReqProfile := '';
  ReqSandbox := '';
  SetLength(CfgArgs, 0);
  I := 0;
  while I <= High(Args) do
  begin
    A := Args[I];
    if A = '--tools' then
      ToolsWanted := True
    else if A = '--stdio' then
      LspStdio := True
    else if A = '--format' then
    begin
      if I >= High(Args) then
      begin
        WriteLn(StdErr, 'error: --format requires a value');
        Exit(1);
      end;
      Inc(I);
      Fmt := Args[I];
      if (Fmt <> 'plain') and (Fmt <> 'json') and (Fmt <> 'jsonl') then
      begin
        WriteLn(StdErr, 'error: --format must be plain|json|jsonl');
        Exit(1);
      end;
    end
    else if A = '--allow' then
    begin
      if I >= High(Args) then
      begin
        WriteLn(StdErr, 'error: --allow requires a permission class');
        Exit(1);
      end;
      Inc(I);
      if not TryStrToPermissionClass(Args[I], PCls) then
      begin
        WriteLn(StdErr, 'error: --allow unknown class: ', Args[I]);
        Exit(1);
      end;
      AllowCls := AllowCls + [PCls];
    end
    else if A = '--deny' then
    begin
      if I >= High(Args) then
      begin
        WriteLn(StdErr, 'error: --deny requires a permission class');
        Exit(1);
      end;
      Inc(I);
      if not TryStrToPermissionClass(Args[I], PCls) then
      begin
        WriteLn(StdErr, 'error: --deny unknown class: ', Args[I]);
        Exit(1);
      end;
      DenyCls := DenyCls + [PCls];
    end
    else if A = '--profile' then
    begin
      { M7×D19 刀 7: 显式执行上下文身份（档位）——严格枚举校验
        （不复用 ParsePermissionProfile 的 fail-closed 降级：旗标输错必须显式报错） }
      if I >= High(Args) then
      begin
        WriteLn(StdErr, 'error: --profile requires a value (read-only|workspace|full-access)');
        Exit(1);
      end;
      Inc(I);
      if ReqProfile <> '' then
      begin
        WriteLn(StdErr, 'error: duplicate --profile');
        Exit(1);
      end;
      if (Args[I] <> 'read-only') and (Args[I] <> 'workspace') and
        (Args[I] <> 'full-access') then
      begin
        WriteLn(StdErr, 'error: --profile must be read-only|workspace|full-access');
        Exit(1);
      end;
      ReqProfile := Args[I];
    end
    else if A = '--sandbox' then
    begin
      { M7×D19 刀 7: 显式 Exec 沙箱档位（none/bwrap）——严格枚举校验同上 }
      if I >= High(Args) then
      begin
        WriteLn(StdErr, 'error: --sandbox requires a value (none|bwrap)');
        Exit(1);
      end;
      Inc(I);
      if ReqSandbox <> '' then
      begin
        WriteLn(StdErr, 'error: duplicate --sandbox');
        Exit(1);
      end;
      if (Args[I] <> 'none') and (Args[I] <> 'bwrap') then
      begin
        WriteLn(StdErr, 'error: --sandbox must be none|bwrap');
        Exit(1);
      end;
      ReqSandbox := Args[I];
    end
    else if A = '--config' then
    begin
      if Cfg <> nil then
      begin
        WriteLn(StdErr, 'error: duplicate --config');
        Exit(1);
      end;
      if I >= High(Args) then
      begin
        WriteLn(StdErr, 'error: --config requires a path');
        Exit(1);
      end;
      Inc(I);
      try
        Cfg := TConfig.Create(Args[I]);
      except
        on E: EConfigError do
        begin
          WriteLn(StdErr, 'error: config: ', E.Message);
          Exit(3);
        end;
      end;
    end
    else
    begin
      J := Length(CfgArgs);
      SetLength(CfgArgs, J + 1);
      CfgArgs[J] := A;
    end;
    Inc(I);
  end;

  { M11: 同 class 既 --allow 又 --deny → usage 1（裁决侧 deny 优先，CLI 层提前拒绝） }
  if AllowCls * DenyCls <> [] then
  begin
    WriteLn(StdErr, 'error: --allow/--deny conflict on same permission class');
    Exit(1);
  end;

  { M9 S3: 无 --config 时自动发现 用户级 + 项目级；显式 --config 仍最高优先 }
  if Cfg = nil then
  begin
    UserCfg := PathJoinN([Code888Home, 'config.toml']);
    ProjCfg := PathJoinN([GetCwd, '.code888', 'config.toml']);
    Discovered := DiscoverConfigLayers([UserCfg, ProjCfg]);
    if Length(Discovered) > 0 then
    begin
      try
        Cfg := TConfig.Create(Discovered);
      except
        on E: EConfigError do
        begin
          WriteLn(StdErr, 'error: config: ', E.Message);
          Exit(3);
        end;
      end;
    end;
  end;

  { M9 S4: 值校验——已知键 schema；坏值/越界 → 退出码 3 + 明细 }
  if Cfg <> nil then
  begin
    Err := Cfg.Validate(BuildCliConfigSchema);
    if Length(Err) > 0 then
    begin
      for I := 0 to High(Err) do
        WriteLn(StdErr, 'error: config: ', Err[I]);
      Exit(3);
    end;
  end;

  { D-Deep7: `permission.profile` 提前提取——config 在下方即释放，
    装载到权限上下文在 ccAnalyze --tools 分支；缺省未配置 → ppUnspecified
    （提取单点 = runtime.PermissionProfileFromConfig，cli/TUI 共用） }
  ProfileParsed := PermissionProfileFromConfig(Cfg);

  { D29: tools.sandbox=bwrap 但 bwrap 不可用 → 退出码 3（fail-closed，
    不做静默降级直跑——对照 grok 探测失败落 off 的反例否决） }
  if Cfg <> nil then
    if ParseSandboxMode(Cfg.GetStr('tools.sandbox', 'none')) = sbmBwrap then
      if not BwrapAvailable then
      begin
        WriteLn(StdErr, 'error: config: tools.sandbox=bwrap requires bubblewrap ' +
          '(bwrap not found or sandboxing unavailable in this environment)');
        Exit(3);
      end;

  ParseRc := ParseCliCommand(CfgArgs, Cmd, Rest, SessMode, SessId);
  { config 生命周期：ccAnalyze 分支末尾 Free（该分支 Rt.ApplyConfig 消费）；
    其余分支/Exit 路径不 Free（进程退出回收，与校验失败路径一致） }
  if ParseRc <> 0 then
  begin
    WriteLn(StdErr, 'error: unknown or invalid command / session flags');
    PrintHelp;
    Exit(1);
  end;

  { M7×D19 刀 7: 显式身份旗标仅 analyze 可用——其他命令携带视为误用
    （fail-closed：用户以为生效其实没有，比静默忽略更安全） }
  if (Cmd <> ccAnalyze) and ((ReqProfile <> '') or (ReqSandbox <> '')) then
  begin
    WriteLn(StdErr, 'error: --profile/--sandbox only valid with analyze');
    Exit(1);
  end;

  case Cmd of
    ccNone, ccHelp:
      begin
        PrintHelp;
        Exit(0);
      end;
    ccVersion:
      begin
        WriteLn(Code888VersionLine);
        Exit(0);
      end;
    ccTui:
      begin
        { M13 S23: 真终端主循环入口（装配见 code888.tui.launch）；
          config 生命周期移交 TUI（长生命周期；LaunchTui 末尾释放），
          TUI 内 ApplyConfig + 工具装配与 cli 对齐（M13 装配一致性） }
        Exit(LaunchTui(ttGrokNight, Cfg));
      end;
    ccResume:
      begin
        Home := Code888Home;
        { 跨 workspace 扫描 id，不依赖 cwd 猜对分桶 }
        try
          Sess := LoadSessionById(Home, SessId);
        except
          on E: ESessionNotFound do
          begin
            WriteLn(StdErr, 'error: session not found: ', SessId);
            Exit(1);
          end;
          on E: ESessionCorrupt do
          begin
            WriteLn(StdErr, 'error: session corrupt: ', E.Message);
            Exit(2);
          end;
        end;
        try
          WriteLn('resumed ', Sess.Id, ' messages=', Sess.MessageCount,
            ' events=', Sess.EventCount);
          ReportWorkspaceRestore(Sess);
          ReportExecContext(Sess);
          Exit(0);
        finally
          Sess.Free;
        end;
      end;
    ccContinue:
      begin
        { D23 -c：当前逻辑根（Phase1 用 GetCwd）下 FindRecent → Load }
        Home := Code888Home;
        WKey := EncodeWorkspaceKey(GetCwd);
        Recent := FindRecentSessionId(Home, WKey);
        if Recent = '' then
        begin
          WriteLn(StdErr, 'error: no recent session under workspace');
          Exit(1);
        end;
        try
          Sess := LoadSession(Home, WKey, Recent);
        except
          on E: ESessionNotFound do
          begin
            WriteLn(StdErr, 'error: session not found: ', Recent);
            Exit(1);
          end;
          on E: ESessionCorrupt do
          begin
            WriteLn(StdErr, 'error: session corrupt: ', E.Message);
            Exit(2);
          end;
        end;
        try
          WriteLn('continued ', Sess.Id, ' messages=', Sess.MessageCount,
            ' events=', Sess.EventCount);
          ReportWorkspaceRestore(Sess);
          ReportExecContext(Sess);
          Exit(0);
        finally
          Sess.Free;
        end;
      end;
    ccSessionId:
      begin
        { D23 -s：workspace-key 下有则 Load，无则 Create；坏 → 2 }
        Home := Code888Home;
        WKey := EncodeWorkspaceKey(GetCwd);
        try
          Sess := OpenOrCreateSession(Home, GetCwd, SessId);
        except
          on E: ESessionCorrupt do
          begin
            WriteLn(StdErr, 'error: session corrupt: ', E.Message);
            Exit(2);
          end;
          on E: ESessionError do
          begin
            WriteLn(StdErr, 'error: session: ', E.Message);
            Exit(1);
          end;
        end;
        try
          WriteLn('session ', Sess.Id, ' messages=', Sess.MessageCount,
            ' events=', Sess.EventCount, ' dir=', Sess.PersistDir);
          ReportWorkspaceRestore(Sess);
          ReportExecContext(Sess);
          Exit(0);
        finally
          Sess.Free;
        end;
      end;
    ccAnalyze:
      begin
        { M11: analyze <prompt...> 一次性非交互执行（codex exec / opencode run 模式） }
        if Length(Rest) = 0 then
        begin
          WriteLn(StdErr, 'error: analyze requires a prompt');
          Exit(1);
        end;
        Prompt := '';
        for K := 0 to High(Rest) do
        begin
          if K > 0 then
            Prompt := Prompt + ' ';
          Prompt := Prompt + Rest[K];
        end;
        Home := Code888Home;
        WKey := EncodeWorkspaceKey(GetCwd);
        try
          Sess := OpenOrCreateSession(Home, GetCwd, 'cli-analyze');
        except
          on E: ESessionCorrupt do
          begin
            WriteLn(StdErr, 'error: session corrupt: ', E.Message);
            Exit(2);
          end;
          on E: ESessionError do
          begin
            WriteLn(StdErr, 'error: session: ', E.Message);
            Exit(1);
          end;
        end;
        { provider：注册表有则用；空表 fake 兜底（零网络默认） }
        Prov := nil;
        try
          Prov := ResolveProvider('fake');
        except
          on E: EInvalidArgument do
          begin
            EnsureFakeRegistered('fake-reply');
            Prov := ResolveProvider('fake');
          end;
        end;
        Rt := TRuntime.Create;
        try
          { S12: config → runtime 全链路（agent.*/provider.*/runtime.*/tools.exec_timeout_ms） }
          if Cfg <> nil then
            Rt.ApplyConfig(Cfg);

          { M7×D19 刀 7: 生效档位——显式身份旗标优先于 config
            （同一套 Effective 值驱动权限注入/沙箱注入/记录/对比，单点） }
          EffProfileParsed := ProfileParsed;
          if ReqProfile <> '' then
            EffProfileParsed := ParsePermissionProfile(ReqProfile);
          EffSandboxStr := '';
          if Cfg <> nil then
            EffSandboxStr := SandboxModeToStr(ParseSandboxMode(
              Cfg.GetStr('tools.sandbox')));
          if ReqSandbox <> '' then
            EffSandboxStr := ReqSandbox;
          { D29: 显式 --sandbox bwrap 同 config 前置 fail-closed 校验（不静默降级） }
          if (EffSandboxStr = 'bwrap') and not BwrapAvailable then
          begin
            WriteLn(StdErr, 'error: --sandbox=bwrap requires bubblewrap ' +
              '(bwrap not found or sandboxing unavailable in this environment)');
            Exit(3);
          end;

          { M7×D19 刀 7: 显式身份拒绝面——仅校验显式请求维度
            （omit 维度传记录值自比恒等；双值错误文本含差异维度）。
            语义归一化：记录 sandbox ''=未配置 ≡ 'none'、profile '' ≡
            'unspecified'（词面不同但执行身份等价 → 不误拒）。
            对照 grok resume.rs：persona 仅显式请求校验、拒绝错误含
            requested/source 双值（reference-codebases §3.1） }
          if (ReqProfile <> '') or (ReqSandbox <> '') then
          begin
            { 默认放行；仅当会话已有记录时才对比（无记录=首个显式身份） }
            MatchOK := True;
            if (Sess.SandboxProfile <> '') or (Sess.SandboxMode <> '') then
            begin
              RecProfileN := Sess.SandboxProfile;
              if RecProfileN = '' then
                RecProfileN := 'unspecified';
              RecModeN := Sess.SandboxMode;
              if RecModeN = '' then
                RecModeN := 'none';
              ReqProfileEff := ReqProfile;
              if ReqProfileEff = '' then
                ReqProfileEff := RecProfileN;
              ReqSandboxEff := ReqSandbox;
              if ReqSandboxEff = '' then
                ReqSandboxEff := RecModeN;
              MatchOK := CompareResumeExecContext(
                RecProfileN, RecModeN, ReqProfileEff, ReqSandboxEff,
                ARecText, AReqText, ANoteText);
            end;
            if not MatchOK then
            begin
              WriteLn(StdErr, 'error: exec context mismatch: requested ' + AReqText +
                ' but session ' + Sess.Id + ' recorded ' + ARecText);
              WriteLn(StdErr, 'hint: omit --profile/--sandbox to migrate, ' +
                'or start a fresh session (new workspace / -s)');
              Exit(1);
            end;
          end;

          Rt.BindSession(Sess, False);
          Rt.SetProvider(Prov);
          if ToolsWanted then
          begin
            { M11 S2: --tools 装配内置工具 + 权限上下文（BuildAnalyzePermissionContext
              单点组装：默认基线 + allow/deny + profile + 白名单键） }
            Rt.EnablePhase3Tools(
              BuildAnalyzePermissionContext(AllowCls, DenyCls, EffProfileParsed, Cfg));
            { B3b：非交互 headless plan 自动批准（提案无外部副作用，保持直接
              执行语义；其余需确认工具仍 fail-closed。TUI 走桥模态） }
            Rt.SetConfirmCallback(@AutoApprovePlanCallback);
            { D-Deep7: 显式信任档位需确认意图（防误配放开权限）；
              直跑无交互确认渠道，先打警告；交互确认路径留 TUI/server 层 }
            if EffProfileParsed in [ppWorkspace, ppFullAccess] then
              WriteLn(StdErr, 'warning: permission.profile=' +
                PermissionProfileToStr(EffProfileParsed) +
                '（信任档位已启用：write/meta 免确认）');
          end
          else
            Rt.SetTools([]);
          { M7×D19 刀 7: 显式沙箱档位注入（真实装配 = 显式声明；
            InjectToolContextPerTool 按此注入 Exec 包装） }
          if ReqSandbox <> '' then
            Rt.SetSandboxMode(ParseSandboxMode(ReqSandbox));
          { M7×D19 刀 4/7：执行上下文固化——显式旗标 = 部分更新
            （仅请求维度写入，omit 维度保留会话现值=首创/沿用）；
            无旗标保持每次刷新现状（analyze 续跑语义） }
          if (ReqProfile <> '') or (ReqSandbox <> '') then
          begin
            RecText := Sess.SandboxProfile;
            ReqText := Sess.SandboxMode;
            if ReqProfile <> '' then
              RecText := ReqProfile;
            if ReqSandbox <> '' then
              ReqText := ReqSandbox;
            Sess.RecordExecContext(RecText, ReqText);
          end
          else if Cfg <> nil then
            Sess.RecordExecContext(PermissionProfileToStr(EffProfileParsed),
              EffSandboxStr);
          { M7×D19 刀 5：逻辑根 = 会话根（analyze 以进程 cwd 为逻辑根；
            工具 exec cwd/根内路径校验自此以该根为基准，与现状语义等同） }
          Rt.SetLogicalRoot(GetCwd);
          try
            Rt.RunTurnText(Prompt);
            if Fmt = 'plain' then
            begin
              { 打印最后一条 assistant 消息文本 }
              if Sess.MessageCount > 0 then
              begin
                Msg := Sess.GetMessage(Sess.MessageCount - 1);
                for K := 0 to High(Msg.Parts) do
                  if (Msg.Parts[K].Kind = pkText) then
                    WriteLn(Msg.Parts[K].Text);
              end;
            end
            else
            begin
              { M11: --format json/jsonl 事件流（protocol 编解码；每行可逐条 Decode） }
              if Fmt = 'json' then
                Write('[');
              for K := 0 to Sess.EventCount - 1 do
              begin
                if K > 0 then
                begin
                  if Fmt = 'json' then
                    Write(',')
                  else
                    WriteLn;
                end;
                Write('{"event":', EventToJSON(Sess.GetEvent(K)), '}');
              end;
              if Fmt = 'json' then
                WriteLn(']')
              else
                WriteLn;
            end;
            Exit(0);
          except
            on E: ERuntimeError do
            begin
              WriteLn(StdErr, 'error: turn failed: ', E.Message);
              Exit(1);
            end;
          end;
        finally
          Rt.Free;
          Sess.Free;
          Cfg.Free;   { 分支唯一 config 消费点；Error 分支 Exit 前经此释放 }
        end;
      end;
    ccServerLsp:
      begin
        { M12 S2: stdio 必达路径；daemon 为独立子命令 `server daemon`（M12 S11） }
        if not LspStdio then
        begin
          WriteLn(StdErr, 'error: server lsp requires --stdio (use `server daemon` for TCP)');
          Exit(1);
        end;
        { M13×D-Deep7 刀 9: server 装配 config（档位/白名单键）；config 生命周期
          移交 server 循环，返回后统一释放。M12 S5 刀 13: --tools 开工具面；
          warning 对齐 analyze——只在工具装配（档位生效面）时告知 }
        if ToolsWanted then
          WarnTrustedServerProfile(Cfg);
        Result := RunLspStdioServer(Cfg, ToolsWanted);
        Cfg.Free;
        Exit(Result);
      end;
    ccServerDaemon:
      begin
        { M12 S11: TCP daemon——--addr 默认 127.0.0.1；--port 默认 0（系统分配）。
          M12 后置刀: --uds <path> 切 UDS 控制面（Unix）；鉴权 token 由
          ResolveServerToken 解析（env → home/server.auth → 首启生成 0600）。}
        DAddr := '127.0.0.1';
        DPort := 0;
        DUds := '';
        DToken := '';
        I := 0;
        while I < Length(Rest) do
        begin
          if Rest[I] = '--addr' then
          begin
            if I + 1 >= Length(Rest) then
            begin
              WriteLn(StdErr, 'error: server daemon --addr requires a value');
              Exit(1);
            end;
            Inc(I);
            DAddr := Rest[I];
          end
          else if Rest[I] = '--port' then
          begin
            if I + 1 >= Length(Rest) then
            begin
              WriteLn(StdErr, 'error: server daemon --port requires a value');
              Exit(1);
            end;
            Inc(I);
            DPort := StrToUInt16Safe(Rest[I]);
            if DPort = 0 then
            begin
              WriteLn(StdErr, 'error: server daemon --port invalid');
              Exit(1);
            end;
          end
          else if Rest[I] = '--uds' then
          begin
            if I + 1 >= Length(Rest) then
            begin
              WriteLn(StdErr, 'error: server daemon --uds requires a path');
              Exit(1);
            end;
            Inc(I);
            DUds := Rest[I];
          end
          else
          begin
            WriteLn(StdErr, 'error: server daemon unknown option: ' + Rest[I]);
            Exit(1);
          end;
          Inc(I);
        end;
        { 鉴权 token 解析（env → file → 首启生成）；失败 = 配置错误 → 拒启 }
        try
          DToken := ResolveServerToken(Code888Home);
        except
          on E: Exception do
          begin
            WriteLn(StdErr, 'error: server auth: ' + E.Message);
            Exit(1);
          end;
        end;
        { 服务端运行期总有 token（env/文件/首启生成），非回环网络鉴权天然
          成立（客户端须经 code888/auth）；提示 token 来源便于客户端取用。 }
        if (DUds = '') and (not IsLoopbackAddress(DAddr)) then
          WriteLn(StdErr, 'code888 daemon: listening non-loopback ' + DAddr +
            ': auth token in ' + PathJoinN([Code888Home, 'server.auth']));
        { UDS 权限即访问控制（codex 0700 目录语义）：父目录组/他位越权拒绝 }
        if DUds <> '' then
        begin
          DDir := PathDir(DUds);
          if (DDir <> '') and Exists(DDir) and IsDir(DDir) then
          begin
            DInfo := Stat(DDir);
            if (DInfo.Permission and (PermGroupRead or PermGroupWrite or
              PermGroupExec or PermOtherRead or PermOtherWrite or
              PermOtherExec)) <> 0 then
            begin
              WriteLn(StdErr, 'error: server daemon --uds directory must be ' +
                '0700 (chmod 0700 ' + DDir + ')');
              Exit(1);
            end;
          end;
          { M13×D-Deep7 刀 9: server 装配 config（档位/白名单键）——daemon 阻塞期间
            多连接共享只读 config；返回后统一释放。M12 S5 刀 13: --tools 开
            工具面（warning 对齐 analyze，工具装配时才告知） }
          if ToolsWanted then
            WarnTrustedServerProfile(Cfg);
          RunAgentDaemonUds(Code888Home, DUds, DToken, Cfg, ToolsWanted);
        end
        else
        begin
          if ToolsWanted then
            WarnTrustedServerProfile(Cfg);
          RunAgentDaemon(Code888Home, DAddr, DPort, DToken, Cfg, ToolsWanted);
        end;
        Cfg.Free;
        { case 尾部有 Result := 1 兜底——daemon 正常返回（shutdown 优雅关停）
          必须显式 Exit(0)，否则退出码被覆盖为 1 }
        Exit(0);
      end;
    ccServerSchema:
      begin
        { M12 后置刀: server schema [--out file]——输出 server JSON-RPC 面
          schema（默认 stdout；--out 落盘）。静态生成，无运行时反射。 }
        SchemaOut := '';
        I := 0;
        while I < Length(Rest) do
        begin
          if Rest[I] = '--out' then
          begin
            if I + 1 >= Length(Rest) then
            begin
              WriteLn(StdErr, 'error: server schema --out requires a path');
              Exit(1);
            end;
            Inc(I);
            SchemaOut := Rest[I];
          end
          else
          begin
            WriteLn(StdErr, 'error: server schema unknown option: ' + Rest[I]);
            Exit(1);
          end;
          Inc(I);
        end;
        SchemaText := BuildServerSchema;
        if SchemaOut <> '' then
        begin
          WriteFileText(SchemaOut, SchemaText);
          WriteLn('wrote ' + SchemaOut);
        end
        else
          WriteLn(SchemaText);
        { case 尾部 Result := 1 兜底会覆盖 Result := 0——schema 正常生成显式 Exit(0) }
        Exit(0);
      end;
    ccDoctor:
      begin
        { M11: 环境自检——构建产物 / core 路径 / 密钥存在性 / config 层链；发现问题 → 4 }
        DCount := 0;
        SetLength(Diag, 6);

        { 1. 运行中二进制存在性（CWD 无关；相对路径假阴性修） }
        DIdx := DCount;
        Inc(DCount);
        Diag[DIdx].Name := 'build binary';
        Diag[DIdx].Ok := DoctorBinaryPresent(ParamStr(0));
        Diag[DIdx].Severe := True;
        if not Diag[DIdx].Ok then
          Diag[DIdx].Detail := 'running binary not found: ' + ParamStr(0);

        { 2. core 路径（构建期信息；运行时不强制） }
        DIdx := DCount;
        Inc(DCount);
        Diag[DIdx].Name := 'core path';
        Diag[DIdx].Ok := GetEnv('NEXTPAS_CORE') <> '';
        if not Diag[DIdx].Ok then
          Diag[DIdx].Detail := 'NEXTPAS_CORE not set (build-time only)';

        { 3. 供应商密钥（仅报存在性，不打印值；fake 默认无需） }
        DIdx := DCount;
        Inc(DCount);
        Diag[DIdx].Name := 'openai key';
        Diag[DIdx].Ok := GetEnv('CODE888_OPENAI_API_KEY') <> '';
        if not Diag[DIdx].Ok then
          Diag[DIdx].Detail := 'CODE888_OPENAI_API_KEY not set (fake provider ok)';
        DIdx := DCount;
        Inc(DCount);
        Diag[DIdx].Name := 'claude key';
        Diag[DIdx].Ok := GetEnv('CODE888_CLAUDE_API_KEY') <> '';
        if not Diag[DIdx].Ok then
          Diag[DIdx].Detail := 'CODE888_CLAUDE_API_KEY not set (fake provider ok)';

        { 4. config 层链：用户级 + 项目级存在性（坏 TOML 由 --config 路径的退出码 3 覆盖） }
        DIdx := DCount;
        Inc(DCount);
        Diag[DIdx].Name := 'user config';
        DKey := PathJoinN([Code888Home, 'config.toml']);
        Diag[DIdx].Ok := FileExists(DKey);
        if not Diag[DIdx].Ok then
          Diag[DIdx].Detail := DKey + ' not found (optional)';
        DIdx := DCount;
        Inc(DCount);
        Diag[DIdx].Name := 'project config';
        DKey := PathJoinN([GetCwd, '.code888', 'config.toml']);
        Diag[DIdx].Ok := FileExists(DKey);
        if not Diag[DIdx].Ok then
          Diag[DIdx].Detail := DKey + ' not found (optional)';

        if Fmt = 'json' then
        begin
          Write('{"items":[');
          for DIdx := 0 to DCount - 1 do
          begin
            if DIdx > 0 then
              Write(',');
            if Diag[DIdx].Ok then
              DKey := 'true'
            else
              DKey := 'false';
            if Diag[DIdx].Severe then
              Write('{"name":"', Diag[DIdx].Name, '","ok":', DKey,
                ',"severe":true,"detail":"', Diag[DIdx].Detail, '"}')
            else
              Write('{"name":"', Diag[DIdx].Name, '","ok":', DKey,
                ',"severe":false,"detail":"', Diag[DIdx].Detail, '"}');
          end;
          WriteLn(']}');
        end
        else
        begin
          for DIdx := 0 to DCount - 1 do
          begin
            if Diag[DIdx].Ok then
              Write('ok:   ', Diag[DIdx].Name)
            else
            begin
              Write('fail: ', Diag[DIdx].Name);
              if Diag[DIdx].Detail <> '' then
                Write(' — ', Diag[DIdx].Detail);
            end;
            WriteLn;
          end;
        end;
        Drc := 0;
        for DIdx := 0 to DCount - 1 do
          if (not Diag[DIdx].Ok) and Diag[DIdx].Severe then
            Inc(Drc);
        if Drc > 0 then
          Exit(4);
        Exit(0);
      end;
    ccCompletion:
      begin
        { M11: shell 补全脚本生成（bash/zsh）；不支持 → 5 }
        if Length(Rest) = 0 then
        begin
          WriteLn(StdErr, 'error: completion requires a shell (bash|zsh)');
          Exit(1);
        end;
        Shell := Rest[0];
        if Shell = 'bash' then
        begin
          WriteLn('_code888_completion() {');
          WriteLn('    local cur="${COMP_WORDS[COMP_CWORD]}"');
          WriteLn('    COMPREPLY=( $(compgen -W "version help analyze session tui server doctor completion');
          WriteLn('        -r -c -s --config --tools --format --allow --deny --profile --sandbox" -- "$cur") )');
          WriteLn('}');
          WriteLn('complete -F _code888_completion code888');
          Exit(0);
        end;
        if Shell = 'zsh' then
        begin
          WriteLn('#compdef code888');
          WriteLn('_arguments ''1:command:(version help analyze session tui server doctor completion)''');
          Exit(0);
        end;
        WriteLn(StdErr, 'error: completion unsupported shell: ', Shell);
        Exit(5);
      end;
    ccSessionList:
      begin
        { D19: 当前 workspace-key 会话列表（含绑定缓存 bound_worktree_id；
          --format json 对齐 doctor 的 {"items":[...]} 封装；plain 逐行） }
        Home := Code888Home;
        WKey := EncodeWorkspaceKey(GetCwd);
        List := ListSessions(Home, WKey);
        if Fmt = 'json' then
          WriteLn('{"items":', SessionMetaToJSON(List), '}')
        else
          WriteLn(SessionMetaToPlain(List));
        Exit(0);
      end;
    ccUnknown:
      begin
        WriteLn(StdErr, 'error: unknown command');
        Exit(1);
      end;
  end;
  Result := 1;
end;

{ ── M12 S2: server lsp --stdio ─────────────────────────────────────────── }

{ 端口解析：全数字 → UInt16；非法/越界 → 0 }
function StrToUInt16Safe(const S: string): UInt16;
var
  I, V: Integer;
begin
  Result := 0;
  if S = '' then
    Exit;
  V := 0;
  for I := 1 to Length(S) do
  begin
    if (S[I] < '0') or (S[I] > '9') then
      Exit;
    V := V * 10 + (Ord(S[I]) - Ord('0'));
    if V > 65535 then
      Exit;
  end;
  Result := UInt16(V);
end;

{ 产品传输：fd 0 / fd 1 }
function CliStdinRead(var ABuf; const ACount: SizeUInt): SizeUInt;
begin
  Result := SizeUInt(platform_console_read(0, @ABuf, Integer(ACount)));
  if Result = SizeUInt(Int32(-1)) then
    Result := 0;
end;

function CliStdoutWrite(const ABuf; const ACount: SizeUInt): SizeUInt;
begin
  Result := SizeUInt(platform_console_write(1, @ABuf, Integer(ACount)));
  if Result = SizeUInt(Int32(-1)) then
    Result := 0;
end;

{ M13×D-Deep7 刀 9: server 直跑档位告知——无交互确认渠道，对齐 analyze
  warning 文案；信任档位在 server 工具装配（开工具时）直接生效 }
procedure WarnTrustedServerProfile(const ACfg: TConfig);
var
  P: TPermissionProfile;
begin
  if ACfg = nil then
    Exit;
  P := PermissionProfileFromConfig(ACfg);
  if P in [ppWorkspace, ppFullAccess] then
    WriteLn(StdErr, 'warning: permission.profile=' + PermissionProfileToStr(P) +
      '（信任档位已启用：write/meta 免确认）');
end;

function RunLspStdioServer(const ACfg: TConfig; const AToolsEnabled: Boolean): Integer;
var
  Server: TAgentServer;
  Gates: TSessionGateTable;
begin
  { M12 S3: code888/* 方法 + 标准 LSP 生命周期。
    M12 S13: 进程级门闩表（stdio 单服务器也统一语义） }
  Gates := TSessionGateTable.Create;
  Server := TAgentServer.Create(Code888Home, @CliStdoutWrite, Gates, nil, '', ACfg);
  if AToolsEnabled then
    Server.SetToolsEnabled(True);   { M12 S5: --tools 开 server 工具面 }
  try
    RunJsonRpcLoop(MakeJsonRpcIo(@CliStdinRead, @CliStdoutWrite),
      @AgentHandlerProc, Server);
  finally
    Server.Free;
    Gates.Free;
  end;
  Result := 0;
end;

end.
