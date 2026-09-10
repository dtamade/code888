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
  code888.workspace,
  code888.workspace.permission,
  code888.workspace.worktree.store;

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
    ccWorktreeList,    { B154: worktree list——cwd 所在仓库的托管树列表 }
    ccWorktreeCreate,  { B154: worktree create <name> [--ref] [--materializer] }
    ccWorktreeRemove,  { B154: worktree remove <id> }
    ccWorktreeApply,   { B172: worktree apply <id> [--mode] }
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
{ D19: session list 纯格式化——plain 多行文本（含 bound_worktree_id；
  B190 增 provider 列，空记录落 '-'）}
function SessionMetaToPlain(const AList: TSessionMetaArray): string;
{ D19: session list 纯格式化——JSON 裸数组（逐条复用 session.MetaToJSON，
  零新 codec）；items 封装由输出层决定（cli 对齐 doctor 的 ("items":[...])）}
function SessionMetaToJSON(const AList: TSessionMetaArray): string;
{ B154: worktree list 纯格式化——plain 多行 `id  path`（对齐 session list 口径；
  空表 → ''，调用方 WriteLn 落空行） }
function WorktreeEntriesToPlain(const AList: TWorktreeEntryArray): string;
{ B154: materializer 词面校验——'' 归一 auto；linked|copy|cow|auto → True；
  其余 → False（M 置 auto）。lifecycle 侧未知值仍 fail-closed 兜底。 }
function ParseWorktreeMaterializer(const S: string; out M: string): Boolean;
{ B172: apply mode 词面校验——'' 归一 commits（CONTRACT L1 为主）；
  commits|patch|dirty|three_way → True（词面单源 TryStrToApplyMode）；
  其余 → False（M 置 commits）。dirty 透传 lifecycle 诚实禁用失败，
  CLI 不复制策略。 }
function ParseWorktreeApplyMode(const S: string; out M: TApplyMode): Boolean;
{ M11 doctor: 运行中二进制存在性判定（CWD 无关；对照 codex 安装检查，拒 opencode 无 doctor 面） }
function DoctorBinaryPresent(const AExePath: string): Boolean;
{ B64 doctor 行装配（M11 自检面；可直测）：运行中二进制 / 供应商密钥存在性 /
  config 层链。刻意不含 core 路径行——core 静态链接，NEXTPAS_CORE 只在构建
  期有意义，运行时恒 fail 是狼来了噪音（删前实测）。调用方传运行期真实
  路径（AExePath=ParamStr(0) 等），测试传固定夹具路径。 }
type
  TDiagItem = record
    Name: string;
    Detail: string;
    Ok: Boolean;
    Severe: Boolean;  { 严重项：fail 时驱动退出码 4；非严重项仅提示 }
  end;
  TDiagItemArray = array of TDiagItem;
function BuildDoctorDiag(const AExePath, AHome, ACwd: string): TDiagItemArray;
{ B77 doctor 行文案（M11 自检面文本分支单源）：Ok → 'ok:'；!Ok 且严重 →
  'fail:'（驱动退出码 4）；!Ok 非严重 → 'warn:'（fake 默认/可选缺失不喊 fail，
  对齐 B64 去狼来了口径）。纯函数可直测。 }
function DoctorRowText(const AItem: TDiagItem): string;
{ M12 S2: server lsp --stdio;AToolsEnabled = --tools(开 server 工具面 S5) }
function RunLspStdioServer(const ACfg: TConfig = nil;
  const AToolsEnabled: Boolean = False): Integer;
{ M12 S11: 端口解析（全数字 → UInt16；非法/越界 → 0）}
function StrToUInt16Safe(const S: string): UInt16;
{ B164: server daemon 选项纯解析——缺省 addr=127.0.0.1/port=0/uds=''；
  重复 --addr/--port/--uds → False（B161 先例，防笔误绑错端口）；
  显式空 --addr/--uds → False（B162 先例，与缺省不可区分是 bug）；
  缺值/未知选项/非法 port → False（词面与分支旧文案逐字对齐）。
  daemon 本体阻塞不可 e2e，纯函数直测；分支侧只剩打印+Exit(1)。 }
function ParseServerDaemonOptions(const ARest: array of string; out AAddr: string;
  out APort: UInt16; out AUds, AErr: string): Boolean;
{ B180: analyze 外域旗标纯判定——--out/--addr/--port/--uds/--ref/
  --materializer/--mode/--stdio 精确词面 → True（各有所属命令；
  其余含 `--` 的自然语言 prompt → False，不误伤）。纯函数可直测。 }
function IsAnalyzeForeignFlag(const A: string): Boolean;
{ B191: bash 补全词表单源（completion 分支与门测共用；新增全局/域内旗标时
  同步此表，`TestCliCompletionWords` 逐词钉住，防 B177/B186 式遗漏）。
  B192: 拆命令/选项双单源（bash 输出 = 二者空格拼接，零变化；zsh 首位置
  命令 spec + 选项 bare optspec 共用同源，防双表漂移）。
  纯函数可直测。 }
function CompletionCommandWords: string;
function CompletionOptionWords: string;
function CompletionBashWords: string;
{ B192: zsh 补全全文纯源（`#compdef` + `_arguments`：首位置命令 spec 沿用旧形；
  选项逐词 bare optspec（手册 zshcompsys 最简 optspec 形 `'-foo'`，无参旗标
  正适用；B191 词表零遗漏）。纯函数可直测，分支只 WriteLn。 }
function CompletionZshText: string;
{ B189: 恢复报告行纯源（ReportExecContext 的可测核：profile/mode/provider
  三者全空 → '' 调用方静默；否则单行三字段。B188 记录的 provider 可见化，
  resume/continue/session-id 三分支共用）。纯函数可直测。 }
function ExecContextReportText(const AProfile, AMode, AProvider: string): string;
{ M12 后置刀：回环地址判定（127/8 + ::1 + localhost；门测直驱 B100，实现见
  implementation 段——仅驱动 daemon 启动提示行；S15 鉴权无 loopback 豁免） }
function IsLoopbackAddress(const AAddr: string): Boolean;
{ M13×D-Deep7 刀 9: server 直跑档位告知（无交互确认渠道，对齐 analyze
  warning 文案；信任档位在 server 工具装配/开工具时直接生效） }
procedure WarnTrustedServerProfile(const ACfg: TConfig);
{ B79 server 信任档位提示文案纯源（WarnTrustedServerProfile 的可测核：
  nil/未启用/read-only/非法值 → ''；workspace/full-access → 警告原文。
  非法值经 PermissionProfileFromConfig fail-closed 到 read-only，故恒静默） }
function TrustedServerProfileWarning(const ACfg: TConfig): string;

implementation

{ 装配实现依赖：server 经统一门面进入，不直连子单元。 }
uses
  nextpas.core.base,
  nextpas.core.errors,
  nextpas.core.fs,
  nextpas.core.path,
  nextpas.core.process.sandbox,
  nextpas.core.text.builder,
  nextpas.core.text.conv,
  nextpas.core.text,
  code888.version,
  code888.protocol,
  code888.provider,
  code888.provider.assemble,
  code888.runtime,
  code888.tools,
  code888.server.facade,
  code888.workspace.restore,
  code888.workspace.worktree,
  code888.tui.launch,
  code888.tui.facade;

{ M12 后置刀回环判定实现（B100：127/8 前缀 + 余部非空全数字/点，拒主机名
  与退化前缀；B110：全小写归一（LOCALHOST + ::FFFF: 上缀）+ ::ffff: 映射
  剥缀后复用同一 127/8 检查；调用点提示行语义不变）}
function IsLoopbackAddress(const AAddr: string): Boolean;
var
  I: Integer;
  L: string;
begin
  L := LowerCase(AAddr);
  Result := (L = 'localhost') or (L = '::1');
  if Result then
    Exit;
  if Copy(L, 1, 7) = '::ffff:' then
    L := Copy(L, 8, Length(L) - 7);
  Result := False;
  if Copy(L, 1, 4) <> '127.' then
    Exit;
  if Length(L) <= 4 then
    Exit;
  for I := 5 to Length(L) do
    if not (L[I] in ['0'..'9', '.']) then
      Exit;
  Result := True;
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
  Result := nil;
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
  WriteLn('  worktree list    List managed worktrees under the current repository');
  WriteLn('  worktree create <name> [--ref <ref>] [--materializer linked|copy|cow|auto]');
  WriteLn('                   Create a managed worktree (.code888/worktrees/)');
  WriteLn('  worktree remove <id>  Remove a managed worktree');
  WriteLn('  worktree apply <id> [--mode commits|patch|dirty|three_way]');
  WriteLn('                   Apply a managed worktree (default commits)');
  WriteLn('  completion <shell>  Generate shell completion (bash|zsh)');
  WriteLn('  server lsp       LSP server over stdio (--stdio; --tools enables built-in tool surface)');
  WriteLn('  server daemon    TCP JSON-RPC daemon (--addr [--port] [--uds <path>]; --uds exclusive);');
  WriteLn('                   auth: CODE888_SERVER_PASSWORD / home server.auth (0600)');
  WriteLn('                   --tools enables built-in tool surface');
  WriteLn('  server schema    Print server JSON-RPC schema (--out <file>)');
  WriteLn;
  WriteLn('Options:');
  WriteLn('  --format plain|json|jsonl  Output format (analyze: all three; doctor/session list: plain|json; worktree: plain only)');
  WriteLn('  --allow/--deny <class>     Permission class override (read|write|exec|net|meta|pure)');
  WriteLn('  --profile <p>              Explicit exec identity (read-only|workspace|full-access; analyze only,');
  WriteLn('                             mismatch with session record -> reject)');
  WriteLn('  --sandbox <s>              Explicit sandbox identity (none|bwrap; analyze only, same check)');
  WriteLn('  --provider <name>          Model provider (fake|anthropic|openai|openai_compat|');
  WriteLn('                             openai_responses|replay; analyze only, default fake)');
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
  { B190: provider 列（B188 记录的人眼可见化收官；空记录落 '-'） }
  LProv: string;
begin
  if Length(AList) = 0 then
    Exit('');
  { 按总长预分配：字段和 + 行固定开销 52 + 换行分隔 }
  LCap := 0;
  for I := 0 to High(AList) do
  begin
    if AList[I].BoundWorktreeId = '' then
      LCap := LCap + SizeUInt(Length(AList[I].Id) + Length(AList[I].UpdatedAt) +
        Length(AList[I].Title) + Length(AList[I].ProviderName) + 65)
    else
      LCap := LCap + SizeUInt(Length(AList[I].Id) + Length(AList[I].UpdatedAt) +
        Length(AList[I].BoundWorktreeId) + Length(AList[I].Title) +
        Length(AList[I].ProviderName) + 64);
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
    LProv := AList[I].ProviderName;
    if LProv = '' then
      LProv := '-';
    B.AppendStr(AList[I].Id);
    B.AppendStr('  ');
    B.AppendStr(AList[I].UpdatedAt);
    B.AppendStr('  msgs=');
    B.AppendInt(AList[I].MessageCount);
    B.AppendStr('  events=');
    B.AppendInt(AList[I].EventCount);
    B.AppendStr('  bound=');
    B.AppendStr(LBind);
    B.AppendStr('  provider=');
    B.AppendStr(LProv);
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

function WorktreeEntriesToPlain(const AList: TWorktreeEntryArray): string;
var
  I: Integer;
  B: IStringBuilder;
  LCap: SizeUInt;
begin
  if Length(AList) = 0 then
    Exit('');
  { 按总长预分配：字段和 + 行固定开销 2（双空格分隔）+ 换行分隔 }
  LCap := 0;
  for I := 0 to High(AList) do
    LCap := LCap + SizeUInt(Length(AList[I].Id) + Length(AList[I].Path) + 2);
  B := MakeStringBuilder(TBufEstimateWithMin(
    TBufEstimateForJoin(LCap, SizeUInt(Length(AList)), 1)));
  for I := 0 to High(AList) do
  begin
    if I > 0 then
      B.AppendChar(#10);
    B.AppendStr(AList[I].Id);
    B.AppendStr('  ');
    B.AppendStr(AList[I].Path);
  end;
  Result := B.ToString;
end;

function ParseWorktreeMaterializer(const S: string; out M: string): Boolean;
begin
  Result := True;
  if (S = '') or (S = 'auto') then
    M := 'auto'
  else if S = 'linked' then
    M := 'linked'
  else if S = 'copy' then
    M := 'copy'
  else if S = 'cow' then
    M := 'cow'
  else
  begin
    M := 'auto';
    Result := False;
  end;
end;

function ParseWorktreeApplyMode(const S: string; out M: TApplyMode): Boolean;
begin
  if S = '' then
  begin
    M := amCommits;
    Exit(True);
  end;
  Result := TryStrToApplyMode(S, M);
  if not Result then
    M := amCommits;
end;

function BuildDoctorDiag(const AExePath, AHome, ACwd: string): TDiagItemArray;
begin
  Result := nil;
  SetLength(Result, 5);
  { 1. 运行中二进制存在性（CWD 无关；相对路径假阴性修） }
  Result[0].Name := 'build binary';
  Result[0].Ok := DoctorBinaryPresent(AExePath);
  Result[0].Severe := True;
  if not Result[0].Ok then
    Result[0].Detail := 'running binary not found: ' + AExePath;
  { 2/3. 供应商密钥（仅报存在性，不打印值；fake 默认无需） }
  Result[1].Name := 'openai key';
  Result[1].Ok := GetEnv('CODE888_OPENAI_API_KEY') <> '';
  if not Result[1].Ok then
    Result[1].Detail := 'CODE888_OPENAI_API_KEY not set (fake provider ok)';
  Result[2].Name := 'claude key';
  Result[2].Ok := GetEnv('CODE888_CLAUDE_API_KEY') <> '';
  if not Result[2].Ok then
    Result[2].Detail := 'CODE888_CLAUDE_API_KEY not set (fake provider ok)';
  { 4/5. config 层链：用户级 + 项目级存在性（坏 TOML 由 --config 路径的退出码 3 覆盖） }
  Result[3].Name := 'user config';
  Result[3].Ok := FileExists(PathJoinN([AHome, 'config.toml']));
  if not Result[3].Ok then
    Result[3].Detail := PathJoinN([AHome, 'config.toml']) + ' not found (optional)';
  Result[4].Name := 'project config';
  Result[4].Ok := FileExists(PathJoinN([ACwd, '.code888', 'config.toml']));
  if not Result[4].Ok then
    Result[4].Detail := PathJoinN([ACwd, '.code888', 'config.toml']) + ' not found (optional)';
end;

function DoctorRowText(const AItem: TDiagItem): string;
begin
  if AItem.Ok then
    Exit('ok:   ' + AItem.Name);
  if AItem.Severe then
    Result := 'fail: ' + AItem.Name
  else
    Result := 'warn: ' + AItem.Name;
  if AItem.Detail <> '' then
    Result := Result + ' — ' + AItem.Detail;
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
{ B189: 恢复报告行纯源实现（见 interface 注释） }
function ExecContextReportText(const AProfile, AMode, AProvider: string): string;
begin
  if (AProfile = '') and (AMode = '') and (AProvider = '') then
    Exit('');
  Result := 'exec_context sandbox_profile=' + AProfile +
    ' sandbox_mode=' + AMode + ' provider=' + AProvider;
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

{ B155: worktree 分支装配单点——cwd 仓库 lifecycle 获取 + 失败面输出。
  成功 → True（调用方 try-finally Free）；失败 → 已打印 `error: worktree: …`，
  返回 False（调用方 Exit(1)）。收敛三分支重复 5 行 + 消灭只写 WtRoot。 }
function RequireWorktreeLifecycle(out ALC: TWorktreeLifecycle): Boolean;
var
  Root, Err: string;
begin
  Result := OpenWorktreeLifecycle(GetCwd, ALC, Root, Err);
  if not Result then
    WriteLn(StdErr, 'error: worktree: ', Err);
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
    { B169: 尾巴透传（定长门在 RunCli 统一判；parser 不丢信息） }
    N := PCount - 1;
    SetLength(Rest, N);
    for I := 1 to PCount - 1 do
      Rest[I - 1] := Positional[I];
    Exit;
  end;
  if A = 'tui' then
  begin
    Cmd := ccTui;
    { B169: 尾巴透传（同上；tui 本体阻塞，门测覆 RunCli 层判） }
    N := PCount - 1;
    SetLength(Rest, N);
    for I := 1 to PCount - 1 do
      Rest[I - 1] := Positional[I];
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
  if A = 'worktree' then
  begin
    { B154: worktree list|create|remove——cwd 所在仓库的托管树（无 --repo 旗标，
      对齐 session list 的 cwd 分桶口径）；参数语义由各分支严格校验 }
    if (PCount >= 2) and (Positional[1] = 'list') then
    begin
      Cmd := ccWorktreeList;
      N := PCount - 2;
      SetLength(Rest, N);
      for I := 2 to PCount - 1 do
        Rest[I - 2] := Positional[I];
      Exit;
    end;
    if (PCount >= 2) and (Positional[1] = 'create') then
    begin
      Cmd := ccWorktreeCreate;
      N := PCount - 2;
      SetLength(Rest, N);
      for I := 2 to PCount - 1 do
        Rest[I - 2] := Positional[I];
      Exit;
    end;
    if (PCount >= 2) and (Positional[1] = 'remove') then
    begin
      Cmd := ccWorktreeRemove;
      N := PCount - 2;
      SetLength(Rest, N);
      for I := 2 to PCount - 1 do
        Rest[I - 2] := Positional[I];
      Exit;
    end;
    if (PCount >= 2) and (Positional[1] = 'apply') then
    begin
      Cmd := ccWorktreeApply;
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
  { B184: 拼装 prompt 空白判定（B162 显式空同族） }
  PromptBlank: Boolean;
  ToolsWanted: Boolean;
  { M12 S2: server lsp 传输旗标 }
  LspStdio: Boolean;
  { M12 S11: server daemon 参数 }
  DAddr: string;
  DPort: UInt16;
  { M12 后置刀: UDS 控制面路径 + 鉴权 token }
  DUds: string;
  DToken: string;
  { B164: daemon 纯解析错误词（分支打印 `error: server daemon ` + 此后缀） }
  DErr: string;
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
  { B154: worktree 分支装配（工厂 lifecycle 短周期持有，分支内 Free） }
  WtLC: TWorktreeLifecycle;
  WtEntries: TWorktreeEntryArray;
  WtEntry: TWorktreeEntry;
  WtFailed: TWorktreeOpFailed;
  WtName, WtRef, WtMat, WtId, WtPath, WtBase: string;
  WI: Integer;
  { B161: worktree create 重复旗标 strict 拒绝（--profile 先例） }
  WtRefSeen, WtMatSeen: Boolean;
  { B172: worktree apply 模式（缺省 commits；strict 同族） }
  WtMode: TApplyMode;
  WtModeSeen: Boolean;
  { B175: 全局 --format 重复 strict 拒绝（--profile/--config/--ref/--mode 同族；
    Fmt 缺省 plain 故必须专用布尔，值比对漏判显式 plain 重复） }
  FmtSeen: Boolean;
  { M11: --format / --allow / --deny }
  Fmt: string;
  AllowCls, DenyCls: TPClassSet;
  { B177: 文档化输出旗标（纯剥离，见提取点注释） }
  OutputLastMessage: Boolean;
  PCls: TPermissionClass;
  { M7×D19 刀 7: 显式身份旗标（--profile/--sandbox 词面；''=未请求） }
  ReqProfile, ReqSandbox: string;
  { B186: 显式模型供应商（--provider 词面；''=缺省 fake 兜底） }
  ReqProvider: string;
  { B188: 生效供应商规范名（显式规范化 / 继承会话记录 / 缺省 fake） }
  EffProviderName: string;
  { B195: 漂移对比弃用 note（CLI 拒绝面自有 mismatch+hint 文案与退出 1，
    只借 CompareResumeProvider 的判定谓词，未记录规则与相等性单源） }
  ProvDriftNote: string;
  { B187: 显式空与缺省不可区分（B162 同族）——ReqProvider 缺省 '' 故必须
    专用布尔守卫（B175 FmtSeen 同例），否则 `--provider ''` 静默按缺省跑 }
  ProvSeen: Boolean;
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
  FmtSeen := False;
  AllowCls := [];
  DenyCls := [];
  OutputLastMessage := False;
  ReqProfile := '';
  ReqSandbox := '';
  ReqProvider := '';
  ProvSeen := False;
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
      { B175: 重复 --format 直接拒绝（last-wins 静默吞首值是 bug，
        --profile/--config 同款 `error: duplicate --x` 文案） }
      if FmtSeen then
      begin
        WriteLn(StdErr, 'error: duplicate --format');
        Exit(1);
      end;
      if I >= High(Args) then
      begin
        WriteLn(StdErr, 'error: --format requires a value');
        Exit(1);
      end;
      Inc(I);
      Fmt := Args[I];
      FmtSeen := True;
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
    { B177: 文档化但零实现——提取即剥离（analyze prompt 不再被污染）。
      承诺语义“只打印末条”恰为 plain 缺省行为，故纯剥离零行为差（K82 不发明
      语义）；布尔幂等，重复无害（--tools/--stdio 同例，无需 Seen）；
      域外由 B176 门拒绝（与 --allow/--deny 同域）。 }
    else if A = '--output-last-message' then
      OutputLastMessage := True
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
    { B186: 显式模型供应商（analyze 唯一消费；--profile/--sandbox 同款
      缺值/重复 strict 拒绝；值合法性由命名装配 fail-closed，见 analyze 分支）。
      B187: 显式空 strict 拒绝（B162 --ref/--materializer 同族：空与缺省不可
      区分，静默按缺省跑是 bug；B175 FmtSeen 同例用专用布尔守卫） }
    else if A = '--provider' then
    begin
      if I >= High(Args) then
      begin
        WriteLn(StdErr, 'error: --provider requires a value');
        Exit(1);
      end;
      Inc(I);
      if ProvSeen then
      begin
        WriteLn(StdErr, 'error: duplicate --provider');
        Exit(1);
      end;
      if Args[I] = '' then
      begin
        WriteLn(StdErr, 'error: --provider requires a non-empty value');
        Exit(1);
      end;
      ReqProvider := Args[I];
      ProvSeen := True;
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

  { B174: --format 承诺域——help --format 行只承诺 analyze（全档）/
    doctor·session list（plain|json）/worktree（仅 plain）；域外命令静默忽略
    是 B154/B166 同类 bug（最锋利一腿：daemon 带被忽略旗标照常起服务，
    监听套接字副作用）。用法错误先于一切副作用，门放分发最前；
    显式 plain 与缺省无观测差，按 B154 口径放行；help 元命令不动。 }
  if (Cmd in [ccVersion, ccTui, ccCompletion, ccServerLsp, ccServerDaemon,
    ccServerSchema, ccResume, ccContinue, ccSessionId]) and
    (Fmt <> 'plain') then
  begin
    WriteLn(StdErr, 'error: --format is only supported by analyze, doctor, session list and worktree');
    Exit(1);
  end;

  { B176: --tools/--allow/--deny 承诺域——permission 装配面（knife-7
    --profile/--sandbox + B174 --format 同族）。AllowCls/DenyCls 唯一消费点是
    analyze 的 BuildAnalyzePermissionContext；ToolsWanted 只被 analyze +
    server lsp/daemon 消费；域外静默忽略是同类 bug（用户以为权限覆写生效
    其实没有；最锋利一腿：daemon 带被忽略权限旗标照常起服务）。
    用法错误先于副作用，与 B174 门相邻。 }
  if ((AllowCls <> []) or (DenyCls <> []) or OutputLastMessage) and
    (Cmd <> ccAnalyze) then
  begin
    WriteLn(StdErr, 'error: --allow/--deny/--output-last-message is only supported by analyze');
    Exit(1);
  end;
  if ToolsWanted and not (Cmd in [ccAnalyze, ccServerLsp, ccServerDaemon]) then
  begin
    WriteLn(StdErr, 'error: --tools is only supported by analyze, server lsp and server daemon');
    Exit(1);
  end;

  { B186: --provider 承诺域——命名装配面（B176 --tools/--allow/--deny 同族）。
    唯一消费点是 analyze 的命名装配；域外静默忽略是同类 bug
    （用户以为指定模型生效其实跑 fake）。用法错误先于副作用。
    B187: 守卫改 ProvSeen（显式空亦属“携带”，B162 同族）。 }
  if ProvSeen and (Cmd <> ccAnalyze) then
  begin
    WriteLn(StdErr, 'error: --provider is only supported by analyze');
    Exit(1);
  end;

  { B179: -r/-c/-s 承诺域——会话旗标面（B178 消费 analyze + B174/B176
    同族）。SessMode 唯一消费点是 analyze 的会话消解（B178）与裸
    -r/-c/-s 自消费分支；version/help/tui 的忽略系契约明示（§6 + tui
    行），其余命令带旗静默吞掉是同类 bug（用户以为会话生效其实没有；
    最锋利一腿：`-s foo server daemon` 带死旗标照常起服务监听）。
    用法错误先于副作用，与 B176 门相邻。 }
  if (SessMode <> csmNone) and not (Cmd in [ccAnalyze, ccResume, ccContinue,
    ccSessionId, ccVersion, ccHelp, ccTui]) then
  begin
    WriteLn(StdErr, 'error: -r/-c/-s is only supported by analyze');
    Exit(1);
  end;

  { B180: analyze 外域旗标门——其他命令的旗标进 analyze：未被全局提取
    循环剥离的（--out/--addr/--port/--uds/--ref/--materializer/--mode）
    原样拼进 prompt 喂模型，被提取的 --stdio 则静默丢弃零效果
    （pain-red.log 真二进制取证，全 rc=0）。精确词面匹配
    （IsAnalyzeForeignFlag 纯函数；合法含 `--` 的自然语言 prompt
    不受影响）。用法错误先于副作用，与 B179 门相邻。 }
  if Cmd = ccAnalyze then
  begin
    { --stdio 被全局提取循环提前剥离（Rest 里见不到），走布尔量同门。 }
    if LspStdio then
    begin
      WriteLn(StdErr, 'error: --out/--addr/--port/--uds/--ref/--materializer/--mode/--stdio is not supported by analyze');
      Exit(1);
    end;
    for I := 0 to High(Rest) do
      if IsAnalyzeForeignFlag(Rest[I]) then
      begin
        WriteLn(StdErr, 'error: --out/--addr/--port/--uds/--ref/--materializer/--mode/--stdio is not supported by analyze');
        Exit(1);
      end;
  end;

  { B154: worktree v1 仅 plain 输出——显式 --format json/jsonl 直接拒绝，
    不静默忽略（fail-closed，与 --profile 误用门同口径） }
  if (Cmd in [ccWorktreeList, ccWorktreeCreate, ccWorktreeRemove,
    ccWorktreeApply]) and
    (Fmt <> 'plain') then
  begin
    WriteLn(StdErr, 'error: worktree only supports --format plain in v1');
    Exit(1);
  end;

  { B166: doctor / session list 无 jsonl 语义（纯格式化只覆 plain/JSON，
    无消费者无规格）——静默打 plain 是 B154 同类 bug，直接拒绝 }
  if (Cmd = ccDoctor) and (Fmt = 'jsonl') then
  begin
    WriteLn(StdErr, 'error: doctor only supports --format plain|json');
    Exit(1);
  end;
  if (Cmd = ccSessionList) and (Fmt = 'jsonl') then
  begin
    WriteLn(StdErr, 'error: session list only supports --format plain|json');
    Exit(1);
  end;

  { B169: 定长命令吞尾巴——无位置参数语义的命令静默忽略多余参数
    （打错的子命令/旗标被吞，服务还照起；fail-closed 同 B161–B166 口径）。
    server lsp/tui 同门但本体阻塞不可 e2e，由同门直测 + 二进制复探覆盖。
    B173: worktree list 同门（B154 切 Rest 从不检查，尾巴静默吞；
    create/remove/apply 消费位置参数，不在门内）。 }
  if (Cmd in [ccVersion, ccTui, ccServerLsp, ccDoctor, ccSessionList,
    ccWorktreeList]) and
    (Length(Rest) > 0) then
  begin
    case Cmd of
      ccVersion: WriteLn(StdErr, 'error: version takes no arguments');
      ccTui: WriteLn(StdErr, 'error: tui takes no arguments');
      ccServerLsp: WriteLn(StdErr, 'error: server lsp takes no arguments');
      ccDoctor: WriteLn(StdErr, 'error: doctor takes no arguments');
      ccWorktreeList: WriteLn(StdErr, 'error: worktree list takes no arguments');
    else
      WriteLn(StdErr, 'error: session list takes no arguments');
    end;
    Exit(1);
  end;
  if (Cmd = ccCompletion) and (Length(Rest) > 1) then
  begin
    WriteLn(StdErr, 'error: completion takes a single shell (bash|zsh)');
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
          { B168 fail-closed: home 不可写等 IO 失败干净退出 2，不抛 backtrace }
          on E: Exception do
          begin
            WriteLn(StdErr, 'error: session: ', E.Message);
            Exit(2);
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
        { B181: 精确单例 --help/-h → 打印帮助（各命令 --help 要么拒绝
          要么直达 help，唯 analyze 把 `"--help"` 当 prompt 跑 turn 烧
          模型调用；B175 同款最后 holdout 收官）。仅精确单例，多词
          （`analyze --help foo`/`help me`）照旧跑 turn，不误伤合法
          prompt；置会话消解前，故无会话副作用，`-s` 组合亦直达 0。 }
        if (Length(Rest) = 1) and ((Rest[0] = '--help') or (Rest[0] = '-h')) then
        begin
          PrintHelp;
          Exit(0);
        end;
        { B182: 精确单例 --version/-V → 打版本（B181 同卵双生：别处
          --version 要么拒绝要么本就是 version，唯 analyze 烧 turn；
          输出复用 ccVersion 同源 Code888VersionLine，不复制词面；
          多词照旧跑 turn，置会话消解前，无会话副作用）。 }
        if (Length(Rest) = 1) and ((Rest[0] = '--version') or (Rest[0] = '-V')) then
        begin
          WriteLn(Code888VersionLine);
          Exit(0);
        end;
        Prompt := '';
        for K := 0 to High(Rest) do
        begin
          if K > 0 then
            Prompt := Prompt + ' ';
          Prompt := Prompt + Rest[K];
        end;
        { B184: 空/全空白 prompt 拒绝（B162 显式空同族）——`analyze`
          缺参数 → 1，但 `analyze ''` 跑完整 turn 烧模型调用（空白串
          同理）。拼装后判空（' ' 及以下控制空白全算空，不引入新
          依赖）；置会话消解前，无会话副作用。 }
        PromptBlank := True;
        for K := 1 to Length(Prompt) do
          if Prompt[K] > ' ' then
            PromptBlank := False;
        if PromptBlank then
        begin
          WriteLn(StdErr, 'error: analyze requires a non-empty prompt');
          Exit(1);
        end;
        Home := Code888Home;
        WKey := EncodeWorkspaceKey(GetCwd);
        { B178: 会话旗标组合（CONTRACT §6 + user-guide 多轮工作流）——
          analyze 按 SessMode 消解会话，缺省照旧 cli-analyze。
          各模式口径与 ccResume/ccContinue/ccSessionId 同源（同码同文案，
          不发明语义；analyze 不打印 resumed/continued 行，输出契约
          只含 turn 结果）。此前 SessMode 被 analyze 分支静默吞掉，
          `-s demo analyze …` 的 turn 全进 cli-analyze（跨会话污染）。 }
        case SessMode of
          csmSessionId:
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
              { B168 fail-closed: home 不可写等 IO 失败干净退出 2 }
              on E: Exception do
              begin
                WriteLn(StdErr, 'error: session: ', E.Message);
                Exit(2);
              end;
            end;
          csmResume:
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
          csmContinue:
            begin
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
            end;
        else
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
            { B168 fail-closed: home 不可写等 IO 失败干净退出 2，不抛 backtrace }
            on E: Exception do
            begin
              WriteLn(StdErr, 'error: session: ', E.Message);
              Exit(2);
            end;
          end;
        end;
        { B188: 生效 provider——显式命名优先（规范化）；omit 则继承会话记录
          （同会话续跑不断模型；未记录会话缺省 fake，零行为差）。
          显式与记录冲突 → fail-closed 拒绝（knife-7 双值拒绝面同族：
          静默切模型烧钱/降质；B186 只记不防的残余）。
          用法错误先于副作用（会话已消解但 turn 未起，无副作用）。 }
        if ProvSeen then
          EffProviderName := CanonicalProviderName(ReqProvider)
        else if Sess.ProviderName <> '' then
          EffProviderName := Sess.ProviderName
        else
          EffProviderName := 'fake';
        { B195: 漂移判定收敛 CompareResumeProvider 单源（B188 内联三条件合一；
          未记录规则与相等性只此一处；CLI 拒绝面文案与退出 1 不变，
          note 弃用——warn-and-adopt 措辞归 TUI 展示面） }
        if ProvSeen and not CompareResumeProvider(Sess.ProviderName,
          EffProviderName, ProvDriftNote) then
        begin
          WriteLn(StdErr, 'error: provider mismatch: requested ' + ReqProvider +
            ' but session ' + Sess.Id + ' recorded ' + Sess.ProviderName);
          WriteLn(StdErr, 'hint: omit --provider to continue on ' +
            Sess.ProviderName + ', or start a fresh session (new workspace / -s)');
          Exit(1);
        end;
        { B186: 显式命名装配——未知名/缺 key fail-closed 退出 1（不喂模型）；
          缺省经同一命名装配走 fake（Ensure 语义，已注册则沿用，零行为差） }
        Prov := nil;
        try
          Prov := ResolveNamedProvider(EffProviderName);
        except
          on E: EInvalidArgument do
          begin
            WriteLn(StdErr, 'error: --provider ', E.Message);
            Exit(1);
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
          { B171 fail-closed：open 之后、turn 之中全部会话盘写共用同一边界——
            RecordExecContext/SaveMeta（身份变化才落盘，平时早退）与
            RunTurnText/AdmitTurnText/AppendEvent（逐 turn 追写 events.jsonl）
            的 IO 失败（ESessionOpFailed 等）干净退出 2，不抛 backtrace
            （B168 只守住 open 点；契约 §5「运行时错误」→ 2；
            ERuntimeError 仍为 turn 失败 → 1） }
          try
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
            { B188: provider 记录（与执行上下文同 try 共 B171 边界：IO 失败 → 2；
              变化才落盘平时早退；omit 继承亦重记等值，早退零 IO） }
            Sess.RecordProvider(EffProviderName);
            { M7×D19 刀 5：逻辑根 = 会话根（analyze 以进程 cwd 为逻辑根；
            工具 exec cwd/根内路径校验自此以该根为基准，与现状语义等同） }
            Rt.SetLogicalRoot(GetCwd);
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
            { B171：turn 内会话盘写 IO（上之两腿）→ 2（B168 open 点同口径；
              ESessionCorrupt 单列以对齐 open 点文案） }
            on E: ESessionCorrupt do
            begin
              WriteLn(StdErr, 'error: session corrupt: ', E.Message);
              Exit(2);
            end;
            on E: ESessionError do
            begin
              WriteLn(StdErr, 'error: session: ', E.Message);
              Exit(2);
            end;
            on E: Exception do
            begin
              WriteLn(StdErr, 'error: session: ', E.Message);
              Exit(2);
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
        { B164: 选项解析收敛到纯函数（重复/显式空 strict；词面逐字对齐旧分支） }
        if not ParseServerDaemonOptions(Rest, DAddr, DPort, DUds, DErr) then
        begin
          WriteLn(StdErr, 'error: server daemon ', DErr);
          Exit(1);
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
            { B163 strict: repeat --out last-wins silently is a bug (B161
              precedent); explicit empty masquerades as stdout default (B162) }
            if SchemaOut <> '' then
            begin
              WriteLn(StdErr, 'error: server schema duplicate --out');
              Exit(1);
            end;
            if I + 1 >= Length(Rest) then
            begin
              WriteLn(StdErr, 'error: server schema --out requires a path');
              Exit(1);
            end;
            Inc(I);
            if Rest[I] = '' then
            begin
              WriteLn(StdErr, 'error: server schema --out requires a non-empty path');
              Exit(1);
            end;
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
          { B165 fail-closed: unwritable path must be a clean error exit,
            not an unhandled core exception + backtrace (daemon auth
            ResolveServerToken branch precedent: `on E: Exception`) }
          try
            WriteFileText(SchemaOut, SchemaText);
          except
            on E: Exception do
            begin
              WriteLn(StdErr, 'error: server schema: ', E.Message);
              Exit(2);
            end;
          end;
          WriteLn('wrote ' + SchemaOut);
        end
        else
          WriteLn(SchemaText);
        { case 尾部 Result := 1 兜底会覆盖 Result := 0——schema 正常生成显式 Exit(0) }
        Exit(0);
      end;
    ccDoctor:
      begin
        { M11: 环境自检——构建产物 / 密钥存在性 / config 层链；发现问题 → 4 }
        Diag := BuildDoctorDiag(ParamStr(0), Code888Home, GetCwd);
        DCount := System.Length(Diag);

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
            WriteLn(DoctorRowText(Diag[DIdx]));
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
          WriteLn('    COMPREPLY=( $(compgen -W "' + CompletionBashWords +
            '" -- "$cur") )');
          WriteLn('}');
          WriteLn('complete -F _code888_completion code888');
          Exit(0);
        end;
        if Shell = 'zsh' then
        begin
          { B192: 全文经 CompletionZshText 单源（命令 spec + 选项 bare optspec） }
          WriteLn(CompletionZshText);
          Exit(0);
        end;
        WriteLn(StdErr, 'error: completion unsupported shell: ', Shell);
        Exit(5);
      end;
    ccSessionList:
      begin
        { D19: 当前 workspace-key 会话列表（含绑定缓存 bound_worktree_id；
          --format json 对齐 doctor 的 ("items":[...]) 封装；plain 逐行） }
        Home := Code888Home;
        WKey := EncodeWorkspaceKey(GetCwd);
        List := ListSessions(Home, WKey);
        if Fmt = 'json' then
          WriteLn('{"items":', SessionMetaToJSON(List), '}')
        else
          WriteLn(SessionMetaToPlain(List));
        Exit(0);
      end;
    ccWorktreeList:
      begin
        { B154: cwd 所在仓库的托管树列表（`id  path` 逐行；空表落空行，
          齐 session list 口径）；非仓库 cwd → 1 }
        if not RequireWorktreeLifecycle(WtLC) then
          Exit(1);
        try
          WtEntries := WtLC.ListWorktrees;
          WriteLn(WorktreeEntriesToPlain(WtEntries));
        finally
          WtLC.Free;
        end;
        Exit(0);
      end;
    ccWorktreeCreate:
      begin
        { B154: `worktree create <name> [--ref <ref>] [--materializer m]`——
          单 name 位置参数（lifecycle 要求非空名，自动命名另议）；
          未知 -- 选项/重复 name/m缺失 → 1；lifecycle 失败 → 2 }
        WtName := '';
        WtRef := '';
        WtMat := 'auto';
        WtRefSeen := False;
        WtMatSeen := False;
        WI := 0;
        while WI < Length(Rest) do
        begin
          if Rest[WI] = '--ref' then
          begin
            if WtRefSeen then
            begin
              WriteLn(StdErr, 'error: worktree create duplicate --ref');
              Exit(1);
            end;
            if WI + 1 >= Length(Rest) then
            begin
              WriteLn(StdErr, 'error: worktree create --ref requires a value');
              Exit(1);
            end;
            Inc(WI);
            if Rest[WI] = '' then
            begin
              WriteLn(StdErr, 'error: worktree create --ref requires a non-empty value');
              Exit(1);
            end;
            WtRef := Rest[WI];
            WtRefSeen := True;
          end
          else if Rest[WI] = '--materializer' then
          begin
            if WtMatSeen then
            begin
              WriteLn(StdErr, 'error: worktree create duplicate --materializer');
              Exit(1);
            end;
            if WI + 1 >= Length(Rest) then
            begin
              WriteLn(StdErr, 'error: worktree create --materializer requires a value (linked|copy|cow|auto)');
              Exit(1);
            end;
            Inc(WI);
            if Rest[WI] = '' then
            begin
              WriteLn(StdErr, 'error: worktree create --materializer requires a non-empty value (linked|copy|cow|auto)');
              Exit(1);
            end;
            if not ParseWorktreeMaterializer(Rest[WI], WtMat) then
            begin
              WriteLn(StdErr, 'error: worktree create --materializer must be linked|copy|cow|auto');
              Exit(1);
            end;
            WtMatSeen := True;
          end
          else if (Length(Rest[WI]) >= 2) and (Copy(Rest[WI], 1, 2) = '--') then
          begin
            WriteLn(StdErr, 'error: worktree create unknown option: ' + Rest[WI]);
            Exit(1);
          end
          else
          begin
            if WtName <> '' then
            begin
              WriteLn(StdErr, 'error: worktree create takes a single name');
              Exit(1);
            end;
            WtName := Rest[WI];
          end;
          Inc(WI);
        end;
        if WtName = '' then
        begin
          WriteLn(StdErr, 'error: worktree create requires a name');
          Exit(1);
        end;
        if not RequireWorktreeLifecycle(WtLC) then
          Exit(1);
        try
          if WtLC.CreateWorktree(WtName, WtRef, WtMat, WtId, WtPath, WtBase,
            WtFailed) then
          begin
            { 碰撞解析后 Id 为实际落定名，原样告知 }
            WriteLn('created ', WtId, ' ', WtPath);
            Exit(0);
          end;
          WriteLn(StdErr, 'error: worktree create: ', WtFailed.Format);
          Exit(2);
        finally
          WtLC.Free;
        end;
      end;
    ccWorktreeRemove:
      begin
        { B154: `worktree remove <id>`——未知 id fail-closed → 1
          （lifecycle 侧未知 id 幂等成功，不可直透，否则误报成功） }
        if Length(Rest) <> 1 then
        begin
          WriteLn(StdErr, 'error: worktree remove requires a worktree id');
          Exit(1);
        end;
        WtName := Rest[0];
        if not RequireWorktreeLifecycle(WtLC) then
          Exit(1);
        try
          if not WtLC.FindWorktree(WtName, WtEntry) then
          begin
            WriteLn(StdErr, 'error: unknown worktree id: ', WtName);
            Exit(1);
          end;
          if WtLC.RemoveWorktree(WtName, WtFailed) then
          begin
            WriteLn('removed ', WtName);
            Exit(0);
          end;
          WriteLn(StdErr, 'error: worktree remove: ', WtFailed.Format);
          Exit(2);
        finally
          WtLC.Free;
        end;
      end;
    ccWorktreeApply:
      begin
        { B172: `worktree apply <id> [--mode m]`——lifecycle 三件套补齐 CLI 面。
          新鲜进程 active 为空，先 Find（未知 id → 1，齐 remove 口径）再
          Bind（注册表恢复 active）后 Apply；缺省 commits（CONTRACT L1 为主）；
          dirty 透传 lifecycle 诚实禁用失败（CLI 不复制策略）；
          未知 -- 选项/重复 --mode/空值/坏词面/缺 id/多 id → 1；
          lifecycle 失败 → 2 }
        WtName := '';
        WtMode := amCommits;
        WtModeSeen := False;
        WI := 0;
        while WI < Length(Rest) do
        begin
          if Rest[WI] = '--mode' then
          begin
            if WtModeSeen then
            begin
              WriteLn(StdErr, 'error: worktree apply duplicate --mode');
              Exit(1);
            end;
            if WI + 1 >= Length(Rest) then
            begin
              WriteLn(StdErr, 'error: worktree apply --mode requires a value (commits|patch|dirty|three_way)');
              Exit(1);
            end;
            Inc(WI);
            if Rest[WI] = '' then
            begin
              WriteLn(StdErr, 'error: worktree apply --mode requires a non-empty value (commits|patch|dirty|three_way)');
              Exit(1);
            end;
            if not ParseWorktreeApplyMode(Rest[WI], WtMode) then
            begin
              WriteLn(StdErr, 'error: worktree apply --mode must be commits|patch|dirty|three_way');
              Exit(1);
            end;
            WtModeSeen := True;
          end
          else if (Length(Rest[WI]) >= 2) and (Copy(Rest[WI], 1, 2) = '--') then
          begin
            WriteLn(StdErr, 'error: worktree apply unknown option: ' + Rest[WI]);
            Exit(1);
          end
          else
          begin
            if WtName <> '' then
            begin
              WriteLn(StdErr, 'error: worktree apply takes a single id');
              Exit(1);
            end;
            WtName := Rest[WI];
          end;
          Inc(WI);
        end;
        if WtName = '' then
        begin
          WriteLn(StdErr, 'error: worktree apply requires a worktree id');
          Exit(1);
        end;
        if not RequireWorktreeLifecycle(WtLC) then
          Exit(1);
        try
          if not WtLC.FindWorktree(WtName, WtEntry) then
          begin
            WriteLn(StdErr, 'error: unknown worktree id: ', WtName);
            Exit(1);
          end;
          if not WtLC.BindWorktree(WtName, WtFailed) then
          begin
            WriteLn(StdErr, 'error: worktree apply: ', WtFailed.Format);
            Exit(2);
          end;
          if WtLC.Apply(WtMode, WtFailed) then
          begin
            WriteLn('applied ', WtName, ' ', ApplyModeToStr(WtMode));
            Exit(0);
          end;
          WriteLn(StdErr, 'error: worktree apply: ', WtFailed.Format);
          Exit(2);
        finally
          WtLC.Free;
        end;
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

{ B164: daemon 选项纯解析实现（分支旧循环逐行搬运 + Seen 守卫；错误词面
  保持分支旧文案 `error: server daemon ` 后缀原样，调用方只加前缀打印） }
function ParseServerDaemonOptions(const ARest: array of string; out AAddr: string;
  out APort: UInt16; out AUds, AErr: string): Boolean;
var
  I, J: Integer;
  AddrSeen, PortSeen, UdsSeen, ZeroOK: Boolean;
begin
  AAddr := '127.0.0.1';
  APort := 0;
  AUds := '';
  AErr := '';
  AddrSeen := False;
  PortSeen := False;
  UdsSeen := False;
  Result := False;
  I := 0;
  while I <= High(ARest) do
  begin
    if ARest[I] = '--addr' then
    begin
      if AddrSeen then
      begin
        AErr := 'duplicate --addr';
        Exit;
      end;
      if I >= High(ARest) then
      begin
        AErr := '--addr requires a value';
        Exit;
      end;
      Inc(I);
      if ARest[I] = '' then
      begin
        AErr := '--addr requires a non-empty value';
        Exit;
      end;
      AAddr := ARest[I];
      AddrSeen := True;
    end
    else if ARest[I] = '--port' then
    begin
      if PortSeen then
      begin
        AErr := 'duplicate --port';
        Exit;
      end;
      if I >= High(ARest) then
      begin
        AErr := '--port requires a value';
        Exit;
      end;
      Inc(I);
      APort := StrToUInt16Safe(ARest[I]);
      { B183: 显式 --port 0 ≡ 缺省 0（B174 explicit==default 放行先例；
        同 parser 显式缺省 --addr 照放）。StrToUInt16Safe 把 '0' 与
        垃圾（空/字母/越界/负号/空格）同归 0，故零值时再看词面：
        非空全 '0' 串即显式零，放行；其余仍 invalid。 }
      if APort = 0 then
      begin
        ZeroOK := ARest[I] <> '';
        for J := 1 to Length(ARest[I]) do
          if ARest[I][J] <> '0' then
            ZeroOK := False;
        if not ZeroOK then
        begin
          AErr := '--port invalid';
          Exit;
        end;
      end;
      PortSeen := True;
    end
    else if ARest[I] = '--uds' then
    begin
      if UdsSeen then
      begin
        AErr := 'duplicate --uds';
        Exit;
      end;
      if I >= High(ARest) then
      begin
        AErr := '--uds requires a path';
        Exit;
      end;
      Inc(I);
      if ARest[I] = '' then
      begin
        AErr := '--uds requires a non-empty path';
        Exit;
      end;
      AUds := ARest[I];
      UdsSeen := True;
    end
    else
    begin
      AErr := 'unknown option: ' + ARest[I];
      Exit;
    end;
    Inc(I);
  end;
  { B167: --uds wins the branch unconditionally, leaving --addr/--port
    silently dead — contradictory combo is a usage error (fail-closed) }
  if (AUds <> '') and (AddrSeen or PortSeen) then
  begin
    AErr := '--uds cannot be combined with --addr/--port';
    Exit;
  end;
  Result := True;
end;

{ B191/B192 补全词表实现（见 interface 注释）：命令与选项各一字面单源 }
function CompletionCommandWords: string;
begin
  Result := 'version help analyze session worktree tui server doctor completion';
end;

function CompletionOptionWords: string;
begin
  Result := '-r -c -s --resume --continue --session-id --config --tools --format ' +
    '--allow --deny --profile --sandbox --provider --output-last-message ' +
    '--stdio --out --addr --port --uds --ref --materializer --mode';
end;

function CompletionBashWords: string;
begin
  Result := CompletionCommandWords + ' ' + CompletionOptionWords;
end;

{ B192: zsh 全文组装（选项词 TextSplit 逐词加单引号 bare optspec；续行末 `\`，
  末行无续行符；行间换行内嵌，尾部换行由调用方 WriteLn 落，与旧两 WriteLn
  同形无尾空行） }
function CompletionZshText: string;
var
  Words: TStringArray;
  B: IStringBuilder;
  I: Integer;
begin
  B := MakeStringBuilder;
  B.AppendStr('#compdef code888');
  B.AppendStr(#10'_arguments ''1:command:(' + CompletionCommandWords + ')'' \');
  Words := TextSplit(CompletionOptionWords, ' ');
  for I := 0 to High(Words) do
  begin
    B.AppendStr(#10'  ''' + Words[I] + '''');
    if I < High(Words) then
      B.AppendStr(' \');
  end;
  Result := B.ToString;
end;

{ B180: 见 interface 段注释——精确词面八旗标；大小写敏感（CLI 词面
  全小写，B161–B164 strict 同族：近似拼写不归一化）。 }
function IsAnalyzeForeignFlag(const A: string): Boolean;
begin
  Result := (A = '--out') or (A = '--addr') or (A = '--port') or
    (A = '--uds') or (A = '--ref') or (A = '--materializer') or
    (A = '--mode') or (A = '--stdio');
end;

{ M13×D-Deep7 刀 9: server 直跑档位告知——无交互确认渠道，对齐 analyze
  warning 文案；信任档位在 server 工具装配（开工具时）直接生效 }
procedure WarnTrustedServerProfile(const ACfg: TConfig);
var
  LWarn: string;
begin
  LWarn := TrustedServerProfileWarning(ACfg);
  if LWarn <> '' then
    WriteLn(StdErr, LWarn);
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

{ server stdio 经统一门面；cli 符号保留作兼容转发。 }
function RunLspStdioServer(const ACfg: TConfig; const AToolsEnabled: Boolean): Integer;
begin
  Result := code888.server.facade.RunLspStdioServer(ACfg, AToolsEnabled);
end;

end.
