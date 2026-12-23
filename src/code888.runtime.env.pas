unit code888.runtime.env;
{**
 * runtime 执行环境簇（god-object 拆分：权限/工具上下文 + git-memo + 沙箱 + 钩子触发）。
 * 有 IO 的上下文组装单源（permission 保持纯）；零拷贝委托（记录/数组均为
 * 托管引用计数共享，无逐元复制）。
 * 对照 codex session_env/filter 分层 + opencode permission 装配集中化 +
 * grok-build ToolCallContext 调用期取值：可变上下文调用期解引、扫描失败
 * fail-closed、有界 memo——三家共识，本单元收口。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.time,
  nextpas.core.process.sandbox,
  nextpas.core.platform.env,
  nextpas.core.thread.intf,
  nextpas.core.fs,
  nextpas.core.git,
  nextpas.core.text.conv,
  code888.protocol,
  code888.session,
  code888.tools,
  code888.tools.base,
  code888.tools.exec,
  code888.hooks,
  code888.config,
  code888.permission.policy,
  code888.workspace.permission,
  code888.version;

type
  { 执行环境容器：会话绑定（非拥有）+ 权限/工具上下文 + git-memo 缓存 +
    沙箱档位/超时 + 钩子注册表（非拥有）+ 触发序号 }
  TRuntimeEnv = class
  private
    FSession: TSession;
    FPermCtx: TPermissionContext;
    FToolCtx: TToolContext;
    FReviewKeeper: IInterface;  { D35 复核器保活（方法指针悬垂防线） }
    FGitCfgCache: TGitTargetStatusArray;
    FExecTimeoutMs: Int64;
    { L6 codeServer888 §5b：执行上限原值（tools.exec_mem_limit_mb/cpu_limit_s；
      0=未配走 ToolExec 侧 Resolve 缺省 512MB/60s；钳制由工具侧裁决执行，
      此处存原值；旧 TToolContext 冻结不扩，窄片经 ApplyExecLimits 覆盖） }
    FExecMemLimitMb: Int64;
    FExecCpuLimitS: Int64;
    { E-series T-E5：CPU 配额原值（tools.exec_cpu_quota_pct；0=关；
      存原值不钳制，判定走 config ExecCpuQuotaPctResolve 单源） }
    FExecCpuQuotaPct: Int64;
    { F-B：子进程 OOM 分数原值（tools.exec_oom_score_adj；0=继承不写；
      存原值不钳制，判定走 base OomScoreAdjResolve 单源） }
    FExecOomScoreAdj: Int64;
    { K3-3：fetch 配置帽（tools.fetch_timeout_ms/max_bytes；0=未配走内置缺省） }
    FFetchTimeoutMs: Int64;
    FFetchMaxBytes: Int64;
    { K4-2：沙箱 profile（tools.sandbox 五档；缺省 workspace 语义由装配位定） }
    FSandboxProfile: TSandboxProfile;
    FSandboxProfileSet: Boolean;
    FUseBwrap: Boolean;
    FSandboxWritable: TStringArray;
    FHookRegistry: THookRegistry;
    FHookSeq: Integer;
    function NowTs: string;
  public
    constructor Create;
    procedure BindSession(ASession: TSession);
    procedure SetPermissionContext(const ACtx: TPermissionContext);
    procedure SetToolContext(const ACtx: TToolContext);
    procedure SetLogicalRoot(const ARoot: string);
    procedure SetSandboxBwrap(AUse: Boolean);
    procedure SetSandboxProfile(AProfile: TSandboxProfile);
    procedure SetExecTimeout(AMs: Int64);
    { L6 §5b：执行上限 setter（0=未配；OOR 存原值由 ToolExec pre-spawn 拒，
      daemon 启动门先行 fail-closed，见 serverops） }
    procedure SetExecMemLimitMb(AMb: Int64);
    procedure SetExecCpuLimitS(ASecs: Int64);
    { E-series T-E5：CPU 配额 setter（0=关不布防；OOR 存原值，
      daemon 门 + ToolExec 双执行，见 serverops；本程只存不传 core，见 T-E7/E9） }
    procedure SetExecCpuQuotaPct(APct: Int64);
    { F-B：子进程 OOM 分数 setter（0=继承不写；OOR 存原值，
      ToolExec pre-spawn 拒；本层只存不传 core） }
    procedure SetExecOomScoreAdj(AScore: Int64);
    { L6 §5b：窄片覆盖（存储非零即盖入 AExec；零值保留调用方原值） }
    procedure ApplyExecLimits(var AExec: TExecCtx);
    { L6 T2：生产窄片入口（投影 + ApplyExecLimits 覆盖；旧胖记录冻结不扩，
      此函数为配置→窄片的唯一生产出口；B1 收口） }
    function BuildExecCtx(const AFat: TToolContext): TExecCtx;
    procedure SetFetchTimeout(AMs: Int64);
    procedure SetFetchMaxBytes(AMs: Int64);
    procedure SetSandboxWritable(const AValue: TStringArray);
    { Wave 4 刀 14 (D35)：高风险复核总开关（默认开；关=高风险直行，仍受
      permission/confirm 纵深约束）+ 复核通道注入（keeper 保活） }
    procedure SetReviewHighRisk(AOn: Boolean);
    procedure SetCommandReviewer(const AKeeper: IInterface;
      const AFunc: TCommandReviewFunc);
    procedure ApplySandboxConfig(AUseBwrap: Boolean;
      const AWritable: TStringArray; AExecTimeoutMs: Int64);
    procedure ApplyHookConfig(const ACfg: TConfig);
    procedure InjectToolContextPerTool(const ACancel: ICancellationToken);
    function GitTargetStatusFor(const ALexical: string): TGitConfigStatus;
    function PrepareDecisionContext(const ASpec: TToolSpec;
      const AInput: string): TPermissionContext;
    procedure SetHookRegistry(AHooks: THookRegistry);
    function FireHook(AType: THookType; const AKind,
      APayload: string): THookFireResult;
    function GetPermCtx: TPermissionContext;
    function GetToolCtx: TToolContext;
    function ToolLogicalRoot: string;
    function PermissionCanonicalRoot: string;
    function PermissionGitConfigStatus: TGitConfigStatus;
    property ExecTimeoutMs: Int64 read FExecTimeoutMs;
    { L6 §5b：执行上限读数（0=未配） }
    property ExecMemLimitMb: Int64 read FExecMemLimitMb;
    property ExecCpuLimitS: Int64 read FExecCpuLimitS;
    { E-series T-E9：配额读数（0=关） }
    property ExecCpuQuotaPct: Int64 read FExecCpuQuotaPct;
    property SandboxProfile: TSandboxProfile read FSandboxProfile;
    property SandboxProfileSet: Boolean read FSandboxProfileSet;
    property FetchTimeoutMs: Int64 read FFetchTimeoutMs;
    property FetchMaxBytes: Int64 read FFetchMaxBytes;
    property UseBwrap: Boolean read FUseBwrap;
  end;

function ScanGitRepoConfigStatus(const ARoot: string): TGitConfigStatus;
{ R-B50：AAcceptedProjectAllows = 用户显式接受过的项目层放宽规则
  （Tool+Match 精确）。项目层 permission.rules 里 `deny`/`confirm` 无条件
  生效（收紧永远安全），`allow` 只有出现在本清单里才生效——陌生仓库
  不能静默放大权限，但团队约定的收紧规则照常落地。
  缺省空数组 = 尚未接受任何放宽（首启/无项目层规则时行为不变）。 }
function BuildDefaultPermissionContext(const AProfile: TPermissionProfile;
  const ACfg: TConfig;
  const AAcceptedProjectAllows: TPermRuleArray = nil): TPermissionContext;
function PermissionProfileFromConfig(const ACfg: TConfig): TPermissionProfile;
{ F01：`permission.mode`（无 env 视图，安全键）；坏值 fail-closed manual。 }
function PermissionModeFromConfig(const ACfg: TConfig): TPermissionMode;
function CompareResumeExecContext(const ARecProfile, ARecMode, AReqProfile,
  AReqMode: string; out ARecText, AReqText, ANote: string): Boolean;

implementation

uses
  nextpas.core.exception,
  nextpas.core.git.libgit2;

function ScanGitRepoConfigStatus(const ARoot: string): TGitConfigStatus;
var
  Mgr: IGitManager;
  Repo: IGitRepository;
  Ext: IGitRepositoryExt;
  Entries: TGitConfigEntryArray;
  LRepoPath: string;
  I: Integer;
begin
  if Trim(ARoot) = '' then
    Exit(gcsUnknown);
  try
    Mgr := NewGitManager;
    if not Mgr.Initialize then
      Exit(gcsRisky);
    LRepoPath := Mgr.DiscoverRepository(ARoot);
    if LRepoPath = '' then
      Exit(gcsClean);
    Repo := Mgr.OpenRepository(LRepoPath);
    if Repo = nil then
      Exit(gcsRisky);
    Ext := Repo as IGitRepositoryExt;
    Entries := Ext.ConfigEntries;
    for I := 0 to High(Entries) do
      if GitConfigEntryIsExecRisk(Entries[I].Name, Entries[I].Value) then
        Exit(gcsRisky);
    Result := gcsClean;
  except
    Result := gcsRisky;
  end;
end;

function BuildDefaultPermissionContext(const AProfile: TPermissionProfile;
  const ACfg: TConfig; const AAcceptedProjectAllows: TPermRuleArray): TPermissionContext;
var
  LExecCfg: TStringArray;
  LBadLine: Integer;
  LMerged, LProject, LEff, LNeed: TPermRuleArray;
  LProjectIdx: Integer;
  LProjectPath: string;
begin
  Result := DefaultPermissionContext;
  Result.Profile := AProfile;
  Result.Mode := PermissionModeFromConfig(ACfg);
  if ACfg <> nil then
  begin
    { R-B23：配置数组非空即用配置；缺失/空数组 → workspace/full-access 用
      默认只读集，其余档位空=全 deny。要全拒 Exec 用 read-only 档或 denylist。 }
    LExecCfg := ACfg.GetStrArray('tools.exec_allowlist');
    Result.ExecAllowlist := EffectiveExecAllowlist(
      LExecCfg, System.Length(LExecCfg) > 0, AProfile);
    Result.NetAllowlist := ACfg.GetStrArray('tools.net_allowed_domains');
    { R-B32：workspace 档写白名单（D-Deep7 契约字段）——此前只有
      StrategyWrite 支持、config 从未注入，用户配了也被静默忽略。
      full-access 在 Decide 派生时清空；read-only 整类拒写，字段无副作用。 }
    Result.WriteAllowlist := ACfg.GetStrArray('tools.write_allowlist');
    { R-B38：静态 pattern 规则从配置注入。坏行 = 整份配置拒绝（不放宽
      到“忽略坏行继续执行”——用户写了规则却静默失效是真机痛点）。 }
    if not TryParsePermRuleLines(
      ACfg.GetStrArray('permission.rules'), LMerged, LBadLine) then
      raise ECore.Create('permission.rules: invalid rule at line ' +
        IntToStr(LBadLine));
    Result.Rules := LMerged;
    { R-B50：项目层放宽须显式接受。项目层路径由 CLI 装配时登记
      （config.SetProjectConfigLayer）；未登记 = 无项目层，分级跳过。 }
    LProjectPath := ProjectConfigPath;
    if LProjectPath <> '' then
    begin
      LProjectIdx := ACfg.LayerIndexOf(LProjectPath);
      if LProjectIdx >= 0 then
      begin
        LProject := nil;
        if not TryParsePermRuleLines(
          ACfg.GetStrArrayAt(LProjectIdx, 'permission.rules'), LProject,
          LBadLine) then
          raise ECore.Create('permission.rules: invalid rule at line ' +
            IntToStr(LBadLine));
        if System.Length(LProject) > 0 then
        begin
          ClassifyProjectRules(LProject, AAcceptedProjectAllows, LEff, LNeed);
          if System.Length(LNeed) > 0 then
          begin
            { 有未接受的放宽：合并结果里先去掉所有项目层规则，再把
              收紧（+ 已接受放宽）拼回去——结果顺序为「非项目层规则」
              再「项目层生效规则」，与分层优先级一致（项目层在后 = 覆盖）。 }
            Result.Rules := StripProjectRules(LMerged, LProject);
            Result.Rules := AppendRules(Result.Rules, LEff);
          end;
        end;
      end;
    end;
  end;
end;

function PermissionModeFromConfig(const ACfg: TConfig): TPermissionMode;
begin
  if ACfg = nil then
    Result := pmUnspecified
  else
    Result := ParsePermissionMode(ACfg.GetStrWithoutEnv('permission.mode', ''));
end;

function PermissionProfileFromConfig(const ACfg: TConfig): TPermissionProfile;
begin
  if ACfg = nil then
    Result := ppUnspecified
  else
    { D4 安全门双视图：信任档位判定走无 env 视图（文件层为准）。 }
    Result := ParsePermissionProfile(ACfg.GetStrWithoutEnv('permission.profile', ''));
end;

function ExecContextText(const AProfile, AMode: string): string;
begin
  Result := 'sandbox_profile=' + AProfile + ' sandbox_mode=' + AMode;
end;

function CompareResumeExecContext(const ARecProfile, ARecMode, AReqProfile,
  AReqMode: string; out ARecText, AReqText, ANote: string): Boolean;
begin
  ARecText := ExecContextText(ARecProfile, ARecMode);
  AReqText := ExecContextText(AReqProfile, AReqMode);
  if (ARecProfile = '') and (ARecMode = '') then
  begin
    ANote := '';
    Result := True;
    Exit;
  end;
  Result := (ARecProfile = AReqProfile) and (ARecMode = AReqMode);
  if Result then
    ANote := ''
  else
    ANote := 'session ' + ARecText + '; current config ' + AReqText +
      '; using current (exec context migrated)';
end;

constructor TRuntimeEnv.Create;
begin
  inherited Create;
  FSession := nil;
  FPermCtx := DefaultPermissionContext;
  FToolCtx.LogicalRoot := '';
  FToolCtx.GitRepo := nil;
  FToolCtx.OnProgress := nil;
  FToolCtx.OnStream := nil;
  FToolCtx.ExecTimeoutMs := 0;
  FToolCtx.Sandbox := Default(TSandboxSpec);
  { D35 默认开：生产 env 恒带复核门；测试/按需经 SetReviewHighRisk 关 }
  FToolCtx.ReviewHighRisk := True;
  FToolCtx.OnReviewCommand := nil;
  FReviewKeeper := nil;
  FExecTimeoutMs := 0;
  FFetchTimeoutMs := 0;
  FFetchMaxBytes := 0;
  FUseBwrap := False;
  FSandboxWritable := nil;
  FHookRegistry := nil;
  FHookSeq := 0;
end;

procedure TRuntimeEnv.BindSession(ASession: TSession);
begin
  FSession := ASession;
end;

function TRuntimeEnv.NowTs: string;
begin
  Result := FormatDateTime('%Y-%m-%dT%H:%M:%S', DateTimeNow);
end;

procedure TRuntimeEnv.SetPermissionContext(const ACtx: TPermissionContext);
begin
  FPermCtx := ACtx;
  if (FPermCtx.GitConfigStatus = gcsUnknown) and (FSession <> nil) and
    (Trim(FSession.Root) <> '') then
    FPermCtx.GitConfigStatus := ScanGitRepoConfigStatus(FSession.Root);
end;

procedure TRuntimeEnv.SetToolContext(const ACtx: TToolContext);
begin
  FToolCtx := ACtx;
end;

procedure TRuntimeEnv.SetLogicalRoot(const ARoot: string);
begin
  FPermCtx.LogicalRoot := ARoot;
  FToolCtx.LogicalRoot := ARoot;
  FPermCtx.CanonicalRoot := '';
  try
    FPermCtx.CanonicalRoot := PathRealPath(ARoot);
  except
    on E: ECore do
      FPermCtx.CanonicalRoot := '';
    on E: ENextPasError do
      FPermCtx.CanonicalRoot := '';
  end;
end;

procedure TRuntimeEnv.SetSandboxBwrap(AUse: Boolean);
begin
  { 兼容垫片：bwrap 开=workspace 档，关=off 档；新代码用 SetSandboxProfile }
  FUseBwrap := AUse;
  if AUse then
    FSandboxProfile := sbpWorkspace
  else
    FSandboxProfile := sbpOff;
  FSandboxProfileSet := True;
end;

{ K4-2：profile 直设（config 装配位唯一写者；FUseBwrap 同步作兼容读数） }
procedure TRuntimeEnv.SetSandboxProfile(AProfile: TSandboxProfile);
begin
  FSandboxProfile := AProfile;
  FSandboxProfileSet := True;
  FUseBwrap := AProfile <> sbpOff;
end;

procedure TRuntimeEnv.SetExecTimeout(AMs: Int64);
begin
  FExecTimeoutMs := AMs;
end;

{ L6 §5b：执行上限 setter（0=未配走缺省；OOR 存原值，ToolExec 侧 pre-spawn 拒） }
procedure TRuntimeEnv.SetExecMemLimitMb(AMb: Int64);
begin
  FExecMemLimitMb := AMb;
end;

procedure TRuntimeEnv.SetExecCpuLimitS(ASecs: Int64);
begin
  FExecCpuLimitS := ASecs;
end;

procedure TRuntimeEnv.SetExecCpuQuotaPct(APct: Int64);
begin
  FExecCpuQuotaPct := APct;
end;

{ F-B：0=继承不盖入（调用方缺省 0 同为继承），显式值盖入窄片尾部。 }
procedure TRuntimeEnv.SetExecOomScoreAdj(AScore: Int64);
begin
  FExecOomScoreAdj := AScore;
end;

procedure TRuntimeEnv.ApplyExecLimits(var AExec: TExecCtx);
begin
  { 窄片覆盖：存储非零即盖入；零值保留调用方原值（未配走 Resolve 缺省）。
    E-series T-E9：配额同纪律（0=关不盖入，调用方缺省 0 同为关）。
    F-B：OOM 分数同纪律（0=继承不盖入，调用方缺省 0 同为继承）。 }
  if FExecMemLimitMb <> 0 then
    AExec.ExecMemLimitMb := FExecMemLimitMb;
  if FExecCpuLimitS <> 0 then
    AExec.ExecCpuLimitS := FExecCpuLimitS;
  if FExecCpuQuotaPct <> 0 then
    AExec.ExecCpuQuotaPct := Int32(FExecCpuQuotaPct);
  if FExecOomScoreAdj <> 0 then
    AExec.ExecOomScoreAdj := Int32(FExecOomScoreAdj);
end;

function TRuntimeEnv.BuildExecCtx(const AFat: TToolContext): TExecCtx;
begin
  Result := ExecCtxFromToolCtx(AFat);
  ApplyExecLimits(Result);
  { R226：生产窄片唯一出口盖章链放行位——仅 full-access/bypass 档为 True，
    与 StrategyExec 逐段裁决同源（FPermCtx.Profile/Mode）；其余档恒 False。 }
  Result.AllowExecChain := (FPermCtx.Profile = ppFullAccess) or
    (FPermCtx.Mode = pmBypass);
end;

{ K3-3：fetch 配置帽 setter（0=未配；钳制由工具侧 Resolve* 执行，此处存原值） }
procedure TRuntimeEnv.SetFetchTimeout(AMs: Int64);
begin
  FFetchTimeoutMs := AMs;
end;

procedure TRuntimeEnv.SetFetchMaxBytes(AMs: Int64);
begin
  FFetchMaxBytes := AMs;
end;

procedure TRuntimeEnv.SetSandboxWritable(const AValue: TStringArray);
begin
  FSandboxWritable := AValue;
end;

procedure TRuntimeEnv.SetReviewHighRisk(AOn: Boolean);
begin
  { 模板单源：门禁读 FToolCtx，setter 只写一处 }
  FToolCtx.ReviewHighRisk := AOn;
end;

procedure TRuntimeEnv.SetCommandReviewer(const AKeeper: IInterface;
  const AFunc: TCommandReviewFunc);
begin
  FReviewKeeper := AKeeper;
  FToolCtx.OnReviewCommand := AFunc;
end;

procedure TRuntimeEnv.ApplySandboxConfig(AUseBwrap: Boolean;
  const AWritable: TStringArray; AExecTimeoutMs: Int64);
begin
  FUseBwrap := AUseBwrap;
  FSandboxWritable := AWritable;
  FExecTimeoutMs := AExecTimeoutMs;
end;

procedure TRuntimeEnv.ApplyHookConfig(const ACfg: TConfig);
begin
  if (FHookRegistry <> nil) and (ACfg <> nil) then
    if ACfg.GetBool('hooks.tool_gate', False) then
    begin
      FHookRegistry.SetToolGateEnabled(True);
      FHookRegistry.SetTrustedSources(ACfg.GetStrArray('hooks.trusted_sources'));
    end;
end;

procedure TRuntimeEnv.InjectToolContextPerTool(const ACancel: ICancellationToken);
var
  Pol: TSandboxPolicy;
begin
  FToolCtx.ExecTimeoutMs := FExecTimeoutMs;
  { L6 §5b：CPU 帽并入旧胖上下文超时门（F-G 单源收敛：
    env 侧只调 exec 侧纯面 ExecTimeoutCpuMin，条件唯一出处 exec.pas；
    未配超时（<=0）不动——窄片经 ApplyExecLimits 由 ToolExec 侧合并；
    旧记录冻结不扩；OOR 由 daemon 启动门 fail-closed，见 serverops）。 }
  FToolCtx.ExecTimeoutMs := ExecTimeoutCpuMin(FToolCtx.ExecTimeoutMs,
    FToolCtx.ExecTimeoutMs, FExecCpuLimitS);
  { K3 联网裁决面 + 配置帽直达工具上下文（Decide 上下文盖章进 Invoke 上下文：
    FetchUrl 入口门复用同一 allowlist/denylist/profile 做二次复核；
    超时/字节按“显式 > 配置 > 缺省”解析）。 }
  FToolCtx.NetAllowlist := Copy(FPermCtx.NetAllowlist, 0, Length(FPermCtx.NetAllowlist));
  FToolCtx.NetDenylist := Copy(FPermCtx.NetDenylist, 0, Length(FPermCtx.NetDenylist));
  FToolCtx.NetProfile := FPermCtx.Profile;
  FToolCtx.FetchTimeoutMs := FFetchTimeoutMs;
  FToolCtx.FetchMaxBytes := FFetchMaxBytes;
  { 本 turn 取消令牌直达工具上下文（Exec 取消 Kill 通道；nil = 旧语义） }
  FToolCtx.Cancel := ACancel;
  { K4-2：profile→policy→spec（deny-wins 在 core 内；off/空策略=不包装）。
    未显式配置（FSandboxProfileSet=False）沿用旧 FUseBwrap 语义，零行为漂移。 }
  if not FSandboxProfileSet then
  begin
    if FUseBwrap then
      FSandboxProfile := sbpWorkspace
    else
      FSandboxProfile := sbpOff;
  end;
  if FSandboxProfile = sbpOff then
    FToolCtx.Sandbox := Default(TSandboxSpec)
  else
  begin
    { K1.2: deny-wins 在 core PolicyForProfile 内；用户显式 deny 列经
      FPermCtx.NetDenylist/ExecDenylist 注入（tools.exec/net_allowed 键之外
      的第二道闸，D33 规则层不替此列）。restrict_network 由 profile 派生。 }
    Pol := PolicyForProfile(FSandboxProfile, FToolCtx.LogicalRoot,
      string(platform_env_get_str('HOME')));
    if Length(FSandboxWritable) > 0 then
    begin
      Pol.ReadWrite := Copy(FSandboxWritable, 0, Length(FSandboxWritable));
      Pol.Deny := nil;
    end;
    FToolCtx.Sandbox := SpecFromPolicy(Pol);
  end;
end;

function TRuntimeEnv.GitTargetStatusFor(const ALexical: string): TGitConfigStatus;
var
  I: Integer;
  Base, Root: string;
begin
  for I := 0 to High(FGitCfgCache) do
    if FGitCfgCache[I].Target = ALexical then
      Exit(FGitCfgCache[I].Status);
  Base := FToolCtx.LogicalRoot;
  if (FSession <> nil) and (Trim(Base) = '') then
    Base := FSession.Root;
  if (Length(ALexical) > 0) and (ALexical[1] = '/') then
    Root := ALexical
  else if Trim(Base) <> '' then
    Root := Base + '/' + ALexical
  else
    Root := ALexical;
  Result := ScanGitRepoConfigStatus(Root);
  if Length(FGitCfgCache) >= CODE888_GIT_CFG_CACHE_CAP then
  begin
    for I := 1 to High(FGitCfgCache) do
      FGitCfgCache[I - 1] := FGitCfgCache[I];
    SetLength(FGitCfgCache, CODE888_GIT_CFG_CACHE_CAP);
  end
  else
    SetLength(FGitCfgCache, Length(FGitCfgCache) + 1);
  FGitCfgCache[High(FGitCfgCache)].Target := ALexical;
  FGitCfgCache[High(FGitCfgCache)].Status := Result;
end;

function TRuntimeEnv.PrepareDecisionContext(const ASpec: TToolSpec;
  const AInput: string): TPermissionContext;
var
  Info: TGitCommandInfo;
  Source: string;
begin
  Result := FPermCtx;
  Result.CallInput := AInput;
  Source := ExecInputCandidate(ASpec, Result);
  Info := GitCommandInfo(Source);
  if Info.CTarget <> '' then
  begin
    GitTargetStatusFor(Info.CTarget);
    Result.GitTargetStatuses := FGitCfgCache;
  end;
end;

procedure TRuntimeEnv.SetHookRegistry(AHooks: THookRegistry);
begin
  FHookRegistry := AHooks;
end;

function TRuntimeEnv.FireHook(AType: THookType; const AKind,
  APayload: string): THookFireResult;
var
  Ev: TEvent;
begin
  Result := hfrContinue;
  if FHookRegistry = nil then
    Exit;
  Inc(FHookSeq);
  Ev := MakeEvent('h' + IntToStr(FHookSeq), NowTs, 'runtime', AKind, APayload);
  Result := FHookRegistry.Fire(AType, Ev, FSession);
end;

function TRuntimeEnv.GetPermCtx: TPermissionContext;
begin
  Result := FPermCtx;
end;

function TRuntimeEnv.GetToolCtx: TToolContext;
begin
  Result := FToolCtx;
end;

function TRuntimeEnv.ToolLogicalRoot: string;
begin
  Result := FToolCtx.LogicalRoot;
end;

function TRuntimeEnv.PermissionCanonicalRoot: string;
begin
  Result := FPermCtx.CanonicalRoot;
end;

function TRuntimeEnv.PermissionGitConfigStatus: TGitConfigStatus;
begin
  Result := FPermCtx.GitConfigStatus;
end;

end.
