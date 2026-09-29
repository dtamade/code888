unit code888.workspace.permission;

{**
 * workspace/permission — 权限裁决（D6/D25/D33）
 * Decide 顺序：M11 class override → D33 规则层（静态 + learned，
 * last-match-wins）→ 档位底线 → class 策略；无 IO；无会话状态（纯函数倾向）。
 * 白名单内容匹配（Exec 命令主名 / Net 主机）是 class 策略内部规则，
 * 不作为裁决主分支；工具名仅出现在 reason 与审计。
 * 中性叶（wstools-explicit-cap）：本单元零 workspace/tools 依赖；
 * tools→本单元仅中性类型例外（wstools_denied 显式允许），值面经 runtime
 * 门面注入（InjectToolContextPerTool 盖章进 TToolContext/TNetCtx），不直调 Decide。
 *}
{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.net.base,
  nextpas.core.path,
  nextpas.core.json,
  nextpas.core.json.value,
  nextpas.core.process.sandbox,
  nextpas.core.text.conv,
  nextpas.core.text.compare,
  code888.protocol,
  code888.shared.jsonscalar,
  code888.version;

type
  TPClassSet = set of TPermissionClass;

  { D-Deep7: 顶层权限档位（纯数据；TOML `permission.profile` 注入）。
    ppUnspecified（0 值，未启用）：保持旧语义——Trusted 原样、各策略照旧。
    显式档位主导 Ctx.Trusted：read-only→false（一切 need_confirm）；
    workspace/full-access→true（信任免除确认）。见 Decide 分支。 }
  TPermissionProfile = (ppUnspecified, ppReadOnly, ppWorkspace, ppFullAccess);

  { D-Deep8: git 调用风险分级（纯函数 GitCommandRisk/GitCommandInfo 输出）。
    grNotGit：非 git 主名——风险门不适用。
    grReadOnly：git 只读子命令（21 表精确命中）+ 无危险选项 + 无全局参数重定向
      ——锚 grok exec_risk.rs SAFE_GIT_SUBCOMMANDS/GIT_QUERY_UNSAFE_OPTIONS。
    grUnsafe：其余一切（写/管理子命令、config 注入 -c/--config-env、仓库重定向
      --git-dir/--work-tree、-C 目标无法静态解析、path-qualified/大小写变体、
      选项缩写）——fail-closed。锚 codex #39524「仓库配置能让只读 git 命令执行
      helper，git 参数不足以建立信任」。-C 本身建模良性（刀 43）：目标由上层
      按命令填充扫描（GitTargetStatuses），解析失败才回落 grUnsafe。 }
  TGitCommandRisk = (grNotGit, grReadOnly, grUnsafe);

  { D-Deep8（刀 43）: git 命令解析结果——风险分级 + -C 目标词法链（顺序 chdir
    语义：绝对操作数重置、相对操作数 '/' 拼接；'' = 无 -C）。CTarget 供上层
    （有 IO 的 runtime）按自己的根解析到绝对路径后扫描目标仓库配置。 }
  TGitCommandInfo = record
    Risk: TGitCommandRisk;
    CTarget: string;
  end;

  { D-Deep8: 环境仓库配置执行风险（上层在**有 IO** 的上下文扫描后填充；
    permission 自己不调 IO——不变量 §5 不变，模式同 D-Deep6 canonical_root）。
    gcsUnknown（0 值）：未扫描——按有风险对待（fail-closed）；
    gcsClean：扫描过且无执行风险（fsmonitor/diff 驱动/alias=!/include 等）；
    gcsRisky：扫描发现执行风险。 }
  TGitConfigStatus = (gcsUnknown, gcsClean, gcsRisky);

  { D-Deep8（刀 43）: -C 目标 → 仓库配置状态（词法 CTarget 为键；上层有 IO
    按命令填充。键与 GitCommandInfo.CTarget 一致——permission 纯查表不解析 IO）。 }
  TGitTargetStatus = record
    Target: string;
    Status: TGitConfigStatus;
  end;
  TGitTargetStatusArray = array of TGitTargetStatus;

  { D33: per-tool pattern 规则（借 opencode permission 形状；枚举档位保留作底）。
    Tool: 工具名通配（'' = 任意；大小写不敏感）。
    Match: 裁决主体通配（Exec=命令行，Read/Write=路径，Net=endpoint，
      其余=工具名；'' = 任意；大小写敏感，路径在大小写敏感文件系统上有意义）。
    评估：静态 Rules 在先、Learned 在后拼接，last-match-wins；无命中走旧路径。 }
  TPermRuleDecision = (prdAllow, prdDeny, prdConfirm);
  TPermRule = record
    Tool: string;
    Match: string;
    Decision: TPermRuleDecision;
  end;
  TPermRuleArray = array of TPermRule;

  TPermissionDecision = record
    Allowed: Boolean;
    Reason: string;
    NeedConfirm: Boolean;
    { K1.1: 缺键档位告警（纯标志；Allowed/NeedConfirm/Reason 零变化）。
      True = Ctx.Profile 为 ppUnspecified（兼容旧语义，迁移期满收紧，
      见 PermissionProfileWarning/CODE888_PERMISSION_DEPRECATION_DUE）。 }
    ProfileDeprecated: Boolean;
  end;

  TPermissionContext = record
    LogicalRoot: string;
    CanonicalRoot: string;
    ExecAllowlist: TStringArray;
    NetAllowlist: TStringArray;
    ExecDenylist: TStringArray;
    NetDenylist: TStringArray;
    ProtectedMetadataNames: TStringArray;
    Trusted: Boolean;
    { D-Deep7: 显式权限档位；ppUnspecified=未启用（兼容旧行为） }
    Profile: TPermissionProfile;
    { D-Deep7: workspace 档写路径白名单（绝对路径前缀；空=根内全量）。
      对照 codex `writable_roots`。full-access 无视此表（根内全量）。 }
    WriteAllowlist: TStringArray;
    CallInput: string;
    { M11: class 级 override（cli --allow/--deny）。deny 优先（fail-closed）。 }
    AllowClasses: TPClassSet;
    DenyClasses: TPClassSet;
    { D-Deep8: 环境仓库配置执行风险（上层扫描填充；0 值 gcsUnknown 未扫描
      = 按有风险对待 fail-closed）。只影响 git 主名的 Exec 裁决。 }
    GitConfigStatus: TGitConfigStatus;
    { D-Deep8（刀 43）: 逐 -C 目标仓库配置状态（词法 CTarget → 状态；上层
      有 IO 按命令填充，runtime PrepareDecisionContext 单点；缺条 = 未验证 →
      fail-closed 按 gcsUnknown）。非 -C git 命令仍用 GitConfigStatus（会话根）。 }
    GitTargetStatuses: TGitTargetStatusArray;
    { D33: 静态 pattern 规则（配置面；last-match-wins 前半段） }
    Rules: TPermRuleArray;
    { D33: 会话内学习规则（always/never；LearnPermRule 追加，排在静态之后，
      用户显式意图优先；once = 放行不 Learn；reject-always = Learn deny） }
    Learned: TPermRuleArray;
    { D33: 越界门（对照 opencode external_directory）：开时根外路径由拒绝
      转为放行待确认；关时保持拒绝（默认关，零行为变化）。 }
    ExternalAsk: Boolean;
    { D33: doom-loop 门（对照 opencode doom_loop）：同一调用重复达阈值 →
      强制确认。0 = 关闭（默认）；计数由 NotePermCall 在调用侧维护。 }
    DoomThreshold: Integer;
    DoomKey: string;
    DoomCount: Integer;
  end;

  TStrategyFunc = function(const Spec: TToolSpec; const Ctx: TPermissionContext): TPermissionDecision;

  TStrategy = record
    Class_: TPermissionClass;
    Func: TStrategyFunc;
  end;

function Decide(const Spec: TToolSpec; const Ctx: TPermissionContext): TPermissionDecision;
function Decide(const Spec: TToolSpec): TPermissionDecision;
function DefaultPermissionContext: TPermissionContext;

{ D33: 规则层纯函数（Decide 内部复用，亦可直测） }
function MakePermRule(const ATool, AMatch: string;
  ADecision: TPermRuleDecision): TPermRule;
function PermRuleDecisionToStr(ADecision: TPermRuleDecision): string;
function PermRuleToStr(const R: TPermRule): string;
{ glob 通配：'*' 任意串（含空）、'?' 单字符；大小写由 ACaseSensitive 控制 }
function PermWildcardMatch(const Pattern, Text: string;
  ACaseSensitive: Boolean): Boolean;
{ 裁决主体文本：Exec=命令行，Read/Write=路径，Net=endpoint，其余=工具名 }
function PermSubjectText(const Spec: TToolSpec; const ACallInput: string): string;
function PermCallKey(const Spec: TToolSpec; const ACallInput: string): string;
{ 静态 + Learned 拼接 last-match-wins；命中=True + 决策，无命中=False }
function EvalPermRules(const Spec: TToolSpec; const Ctx: TPermissionContext;
  out ADecision: TPermRuleDecision): Boolean;
{ 会话内学习：同 Tool+Match 去重覆盖（once=放行不 Learn） }
procedure LearnPermRule(var Ctx: TPermissionContext;
  const ATool, AMatch: string; ADecision: TPermRuleDecision);
procedure ClearPermLearned(var Ctx: TPermissionContext);
{ doom 计数维护：同 key 累加，否则重置为 1 }
procedure NotePermCall(var Ctx: TPermissionContext;
  const Spec: TToolSpec; const ACallInput: string);
{ 规则审计导出（`permission rules` 输出面；纯文本行协议） }
function ExportPermRules(const Ctx: TPermissionContext): string;

{ D-Deep7: 解析 profile 词面——''/空 → ppUnspecified（未启用）；
  'read-only' / 'workspace' / 'full-access'（大小写不敏感）→ 对应档；
  其他 → ppReadOnly（fail-closed 降级，对照 codex 违禁回落 read_only） }
function ParsePermissionProfile(const S: string): TPermissionProfile;
function PermissionProfileToStr(const AProfile: TPermissionProfile): string;
{ K1.1: 缺键档位告警文面单源（纯函数）。显式档位 → ''；
  ppUnspecified → 迁移告警（含 CODE888_PERMISSION_DEPRECATION_DUE 截止）。
  Decide verdict 标志位与 ExportPermRules 审计行共用本函数。 }
function PermissionProfileWarning(const Ctx: TPermissionContext): string;
{ K1.3a: 外发脱敏纯函数（对标 xai-grok-secrets 最小子集）。
  secret 键值 / Bearer token / PEM 私钥整块 → '[redacted]' 系标记；
  纯函数无 IO；输出面专用，不改存储真源。
  单源：正源为 session.export.SanitizeText（超集：转义键形 + PEM 双形 +
  干净零拷贝）；本单元 RedactSecrets 仅薄转发（实现节 uses session.export，
  无本地扫描器副本）；终态 core.text.redact 见 bridge §6.6。 }
function RedactSecrets(const S: string): string;
function RedactSecrets(const S: string; out ACount: Integer): string;

{ 策略表驱动；默认六类已注册（Pure…Meta + 未知 deny）。
  同 class 再次 Register 覆盖，不重复追加。 }
procedure RegisterStrategy(const AClass: TPermissionClass;
  const AFunc: TStrategyFunc);

{ 可测 helpers（README 公开入口；Decide 内部复用） }
function CheckPath(const LogicalRoot, APath: string): Boolean;
function CheckPath(const LogicalRoot, CanonicalRoot, APath: string): Boolean;
{ 共享路径包含判断：slash 化拼写等于 ARoot 或以 'ARoot/' 为前缀。
  纯字符串无 IO；worktree 前缀判定复用本原语（P2-2）。
  fail-closed：空根仅空对空；'/' 根仅自等于自身（不展开为全盘覆盖）。
  注：本函数要求输入已 slash 化；需归一比较一律走 PathWithinRoot（core 单源）。 }
function PathStartsWithRoot(const ARoot, APath: string): Boolean;
{ K2.2: 规范化前缀判定 core 单源委托（旧名保留一行转发一版本；
  语义冻结见 core path 门测 TestPathWithinRootK22）。 }
function PathWithinRoot(const ARoot, APath: string): Boolean;
function CheckExecAllowlist(const Command: string;
  const Allowlist: TStringArray): Boolean;
function CheckExecDenylist(const Command: string;
  const Denylist: TStringArray): Boolean;
function CheckNetAllowlist(const CallInput: string;
  const Allowlist: TStringArray): Boolean;
function CheckNetDenylist(const CallInput: string;
  const Denylist: TStringArray): Boolean;
function HasCommandChain(const Input: string): Boolean;
function IsProtectedMetadataPath(const APath: string;
  const ProtectedNames: TStringArray): Boolean;

{ 从 Exec 输入提取命令主名：首 token；含路径时取 base。空输入 → '' }
function ExecCommandPrincipal(const Input: string): string;
{ 从 CallInput（URL 或 JSON 文本）提取 host；失败 → '' }
function NetHostFromInput(const CallInput: string): string;
{ 从 CallInput 提取 scheme/host/port 三元组；失败 → Host='' }
type
  TNetEndpoint = record
    Scheme: string;
    Host: string;
    Port: string;
  end;
function NetEndpointFromInput(const CallInput: string): TNetEndpoint;
{ K3-1：从裸 URL 文本提取 endpoint（复用 NetEndpointFromInput，不自研解析） }
function FetchHostFromUrl(const AUrl: string): TNetEndpoint;
{ K3-1：fetch 三道闸纯判定——deny 先行 → allowlist（空表即拒，profile=full-access 显式除外）→ profile 底线；与 StrategyNet 同语义 }
function FetchUrlAllowed(const AUrl: string; const Ctx: TPermissionContext): Boolean;
{ K4-1：permission 三档 → core 沙箱五档纯映射（声明见实现节注释） }
function SandboxProfileForPermission(AProfile: TPermissionProfile): TSandboxProfile;
{ K4 extends：自定义档位基线 + extends 链 + restrict_network 显式开关。
  纯记录拼装，无 IO：Base=纯映射单源；Extends 原样携带（core 侧解析，未知档
  core 侧 fail-closed）；RestrictNetwork 缺省按 Base 的 core 策略
  （PolicyForProfile.RestrictNetwork），显式 True/False 覆盖。 }
type
  TSandboxExtends = record
    Base: TPermissionProfile;  { 纯映射基线 }
    Extends: string;          { 自定义档名（空=无；core 侧解析） }
    RestrictNetwork: Boolean; { 显式开关 }
    HasRestrictNetwork: Boolean; { False=缺省跟 Base }
  end;
function SandboxExtendsForPermission(const AExt: TSandboxExtends): TSandboxPolicy;
{ K4 close: deny 查询 + restrict_network 谓词 + consent 门 + hook 写拒锁。
  纯函数无 IO，fail-closed。对照 grok-build xai-grok-sandbox profiles.rs
  （deny 内核列 + restrict_network + extends）/ child_net 命名空间锁 /
  pager consent.rs can_accept（legible 才可接受）。 }
function SandboxDenyHit(const APolicy: TSandboxPolicy; const APath: string): Boolean;
function SandboxPolicyRestrictsNetwork(const APolicy: TSandboxPolicy): Boolean;
function SandboxRestrictNetworkEffective(const AExt: TSandboxExtends): Boolean;
{ consent 可读性门：标题 ≤78 列 / 正文 ≤2000B 且 ≤12 行 / 正文非空。
  列数按字节近似（UTF-8 高估即更严，fail-closed）；空标题拒。 }
function ConsentLegible(const ATitle, ABody: string): Boolean;
function ConsentCanAccept(AAllowed, ANeedConfirm, ALegiblePainted: Boolean): Boolean;
{ hook 写拒：除 full-access(off) 外强制；锁 = 强制且路径命中保护名。
  对照 hook_write_deny profile_enforces_hook_write_deny（Devbox|Off 豁免；
  本仓 devbox 无映射，仅 full-access 豁免）。 }
function HookWriteDenyEnforced(AProfile: TPermissionProfile): Boolean;
function HookWriteDenyLocked(AProfile: TPermissionProfile; const APath: string;
  const AProtectedNames: TStringArray): Boolean;
{ deny 条目匹配：支持 host / host:port / scheme://host[:port] }
function NetEndpointMatchesEntry(const Ep: TNetEndpoint; const Entry: string): Boolean;
{ K12 SSRF 字面量内网门（纯判定，无 DNS、无 IO）：host 为 IPv4/IPv6 字面量
  且落内网/环回/链路本地/未指定/组播/保留段即 True（DNS 名即 False，
  名字走 allowlist 域控，不走本门）。对照 grok-build web_fetch ssrf.rs
  check_ssrf（DNS 解析后拦内网）；本门为解析前字面量快拒，DNS 后验为后继
  （需传输面，见 remediation K12）。 }
function NetHostIsLiteralIntranet(const AHost: string): Boolean;
{ 合并 CallInput / Spec.Input 得到 path 候选；空 schema 对象视为空 }
function PathCandidate(const Spec: TToolSpec; const Ctx: TPermissionContext): string;
{ 合并得到 Exec 命令行候选 }
function ExecInputCandidate(const Spec: TToolSpec; const Ctx: TPermissionContext): string;

{ D-Deep8（刀 43）: git 命令解析（纯函数，无 IO）——风险分级 + -C 目标词法链。
  与 GitCommandRisk 同分类逻辑；额外产出 CTarget：所有子命令前 -C 操作数按
  顺序 chdir 语义拼接（绝对操作数重置、相对操作数 '/' 拼接），供上层有 IO
  的层解析到绝对根后扫描目标仓库配置（GitTargetStatuses）。-C 裸 token 缺值 /
  操作数非静态（含 $/` 展开、'-' 开头）→ grUnsafe（fail-closed，目标无法确定）。
  锚 grok exec_risk.rs git_effective_cwd + is_static_path_operand。 }
function GitCommandInfo(const ACommand: string): TGitCommandInfo;

{ D-Deep8: git 调用风险分级（纯函数，无 IO）。薄包装 GitCommandInfo.Risk。
  grNotGit：命令主名非 git；grReadOnly：git 只读子命令精确命中 21 表
    + 无 GIT_QUERY_UNSAFE_OPTIONS 危险选项（含唯一缩写前缀 fail-closed）
    + 无任何全局参数重定向（-c/--config-env/--git-dir/--work-tree/-C 解析失败/
    未建模选项）；
  grUnsafe：其余全部（fail-closed）。
  锚 grok exec_risk.rs（SAFE_GIT_SUBCOMMANDS 21 动词 + GIT_QUERY_UNSAFE_OPTIONS
  + git_safe_query_verb_index 全局扫描）+ codex #39524。 }
function GitCommandRisk(const ACommand: string): TGitCommandRisk;

{ D-Deep8: 单条 git 配置条目是否携带执行风险（纯字符串判定，无 IO——供上层
  有 IO 的扫描器逐条调用，锚 grok local_git_config_entry_is_exec）：
  - core.fsmonitor：值非布尔字面量（true/yes/on/1/false/no/off/0）→ 命令路径 → 风险
  - diff.external / diff.<x>.command|textconv|external → 风险
  - alias.<只读动词> 且值以 '!' 开头 → 风险（把只读动词遮蔽成 shell 命令）
  条目名大小写不敏感（git 语义），判定前小写化。 }
function GitConfigEntryIsExecRisk(const AName, AValue: string): Boolean;

implementation

uses
  code888.session.export;

var
  GStrategyTable: array of TStrategy;

{ ---- profile ---- }

function ParsePermissionProfile(const S: string): TPermissionProfile;
var
  L: string;
begin
  L := LowerCase(Trim(S));
  if L = '' then
    Result := ppUnspecified
  else if L = 'read-only' then
    Result := ppReadOnly
  else if L = 'workspace' then
    Result := ppWorkspace
  else if L = 'full-access' then
    Result := ppFullAccess
  else
    Result := ppReadOnly;  { fail-closed：非法值降级最严档 }
end;

function PermissionProfileToStr(const AProfile: TPermissionProfile): string;
begin
  case AProfile of
    ppUnspecified: Result := 'unspecified';
    ppReadOnly: Result := 'read-only';
    ppWorkspace: Result := 'workspace';
    ppFullAccess: Result := 'full-access';
  end;
end;

function PermissionProfileWarning(const Ctx: TPermissionContext): string;
begin
  if Ctx.Profile <> ppUnspecified then
    Exit('');
  Result := 'permission profile unspecified (legacy semantics); ' +
    'set permission.profile explicitly, default tightens to read-only at ' +
    CODE888_PERMISSION_DEPRECATION_DUE;
end;

{ ---- K1.3a 外发脱敏（单源转发，正源见 session.export.SanitizeText） ---- }

function RedactSecrets(const S: string; out ACount: Integer): string;
begin
  Result := SanitizeText(S, ACount);
end;

function RedactSecrets(const S: string): string;
var
  N: Integer;
begin
  Result := RedactSecrets(S, N);
end;

{ K4-1：permission 三档 → core 沙箱五档纯映射（无 IO，core.profile 未合入
  main 前本函数按同名语义直配：read-only→sbpReadOnly、workspace→sbpWorkspace、
  full-access→sbpOff（根内全量不包装，与 WriteAllowlist 清空同义）、
  unspecified→sbpWorkspace（默认会话语义）；deny 列覆盖见 TSandboxPolicy，
  沿用 deny-wins。core 合入后改调 PolicyForProfile，映射表不变。 }
function SandboxProfileForPermission(AProfile: TPermissionProfile): TSandboxProfile;
begin
  case AProfile of
    ppReadOnly: Result := sbpReadOnly;
    ppWorkspace: Result := sbpWorkspace;
    ppFullAccess: Result := sbpOff;
  else
    Result := sbpWorkspace;
  end;
end;

function SandboxExtendsForPermission(const AExt: TSandboxExtends): TSandboxPolicy;
var
  LBase: TSandboxProfile;
begin
  LBase := SandboxProfileForPermission(AExt.Base);
  Result := PolicyForProfile(LBase, '', '');
  if AExt.HasRestrictNetwork then
    Result.RestrictNetwork := AExt.RestrictNetwork;
end;

{ K4 close 纯谓词实现：deny 命中即禁网/锁查询，无 IO。 }
function SandboxDenyHit(const APolicy: TSandboxPolicy; const APath: string): Boolean;
var
  I: Integer;
  P: string;
begin
  P := Trim(APath);
  if P = '' then
    Exit(True);
  for I := 0 to High(APolicy.Deny) do
    if (APolicy.Deny[I] <> '') and PathWithinRoot(APolicy.Deny[I], P) then
      Exit(True);
  Result := False;
end;

function SandboxPolicyRestrictsNetwork(const APolicy: TSandboxPolicy): Boolean;
begin
  Result := APolicy.RestrictNetwork;
end;

function SandboxRestrictNetworkEffective(const AExt: TSandboxExtends): Boolean;
begin
  if AExt.HasRestrictNetwork then
    Exit(AExt.RestrictNetwork);
  Result := PolicyForProfile(SandboxProfileForPermission(AExt.Base), '', '').RestrictNetwork;
end;

function ConsentLegible(const ATitle, ABody: string): Boolean;
var
  I, Rows: Integer;
  T: string;
begin
  T := Trim(ATitle);
  if (T = '') or (System.Length(T) > 78) then
    Exit(False);
  if System.Length(ABody) > 2000 then
    Exit(False);
  if Trim(ABody) = '' then
    Exit(False);
  Rows := 1;
  for I := 1 to System.Length(ABody) do
    if ABody[I] = #10 then
      Inc(Rows);
  Result := Rows <= 12;
end;

function ConsentCanAccept(AAllowed, ANeedConfirm, ALegiblePainted: Boolean): Boolean;
begin
  Result := AAllowed and ANeedConfirm and ALegiblePainted;
end;

function HookWriteDenyEnforced(AProfile: TPermissionProfile): Boolean;
begin
  Result := AProfile <> ppFullAccess;
end;

function HookWriteDenyLocked(AProfile: TPermissionProfile; const APath: string;
  const AProtectedNames: TStringArray): Boolean;
begin
  if not HookWriteDenyEnforced(AProfile) then
    Exit(False);
  if Trim(APath) = '' then
    Exit(True);
  Result := IsProtectedMetadataPath(APath, AProtectedNames);
end;

{ MakeToolSpec 空串会归一成空 JSON 对象；裁决侧视为无有效输入 }
function IsBlankPayload(const S: string): Boolean;
var
  T: string;
begin
  T := Trim(S);
  Result := (T = '') or (T = '{}') or (T = JSON_EMPTY_OBJECT);
end;

{ 从 JSON 文本安全提取字符串字段（K2.1 单源委托；旧名保留转发一版本）。
  非 JSON / 字段缺失 / 值非字符串 → 返回 False。 }
function TryJsonStrField(const Json, Field: string; out Value: string): Boolean;
begin
  Result := TryJsonScalarStr(Json, Field, Value);
end;

{ JSON 对象是否含某字段（区分"字段为空"与"字段不存在"） }
function JsonHasField(const Json, Field: string): Boolean;
var
  Doc: IJsonDocument;
begin
  Result := False;
  if (Json = '') or (Field = '') then
    Exit;
  if not TryJsonParse(Json, Doc) then
    Exit;
  if Doc.HasError then
    Exit;
  Result := Doc.Root.ObjectHas(Field);
end;

function EffectivePayload(const Preferred, Fallback: string): string;
begin
  if not IsBlankPayload(Preferred) then
    Result := Trim(Preferred)
  else if not IsBlankPayload(Fallback) then
    Result := Trim(Fallback)
  else
    Result := '';
end;

function PathCandidate(const Spec: TToolSpec; const Ctx: TPermissionContext): string;
var
  Raw, Extracted: string;
begin
  Raw := EffectivePayload(Ctx.CallInput, string(Spec.Input));
  if Raw = '' then
    Exit('');
  { JSON 调用参数优先取 path 字段（经 core.json 解析） }
  if (Pos('{', Raw) = 1) then
  begin
    if TryJsonStrField(Raw, 'path', Extracted) and (Extracted <> '') then
      Exit(Extracted);
    { path 字段存在但值为空 → 空 path }
    if JsonHasField(Raw, 'path') then
      Exit('');
  end;
  Result := Raw;
end;

function ExecInputCandidate(const Spec: TToolSpec; const Ctx: TPermissionContext): string;
var
  Raw, Extracted: string;
begin
  { CallInput 权威（D-Deep2 与 PathCandidate 一致）；Spec.Input 仅 fallback：
    runtime 实参场景 Spec.Input 是 schema（非空），若优先会拿 schema 当命令。
    修复 2026-08-15：原实现 Spec.Input 优先，runtime Exec 裁决恒拿 schema 文本。 }
  Raw := EffectivePayload(Ctx.CallInput, string(Spec.Input));
  if Raw = '' then
    Exit('');
  if Pos('{', Raw) = 1 then
  begin
    if TryJsonStrField(Raw, 'command', Extracted) and (Extracted <> '') then
      Exit(Extracted);
    if TryJsonStrField(Raw, 'cmd', Extracted) and (Extracted <> '') then
      Exit(Extracted);
  end;
  Result := Raw;
end;

function Denied(const Spec: TToolSpec; const ClassStr, Detail: string): TPermissionDecision;
begin
  Result.Allowed := False;
  Result.NeedConfirm := False;
  Result.Reason := 'PermissionDenied tool=' + Spec.Name +
    ' class=' + ClassStr + ': ' + Detail;
  Result.ProfileDeprecated := False;
end;

function AllowedOk: TPermissionDecision;
begin
  Result.Allowed := True;
  Result.NeedConfirm := False;
  Result.Reason := '';
  Result.ProfileDeprecated := False;
end;

{ ---- path ---- }

{ 内部：单次前缀检查（normalized 或 canonical 拼写）。
  退化根 fail-closed：空根仅空对空（此前空根+绝对路径因 R='' 使
  Pos('/', P)=1 而误判根内，各调用点虽自带守卫，仍下沉到原语）；
  '/' 根仅自等于自身（平台修剪保留根斜杠，不展开为全盘覆盖）。
  调用方须先 Normalize+ToSlash（见 PathWithinRoot）；本函数只做斜杠化
  与去尾分隔符，不做 Normalize（归一化由调用方原语统一，保证单源）。 }
function PathStartsWithRoot(const ARoot, APath: string): Boolean;
var
  R, P: string;
begin
  R := ExcludeTrailingPathDelimiter(PathToSlash(ARoot));
  P := PathToSlash(APath);
  if R = '' then
    Exit(P = '');
  if R = '/' then
    Exit(P = '/');
  Result := (P = R) or (Pos(R + '/', P) = 1);
end;

function PathWithinRoot(const ARoot, APath: string): Boolean;
begin
  { K2.2: core 单源委托（语义冻结见 core path 门测 TestPathWithinRootK22；
    本函数保留一行转发一版本） }
  Result := nextpas.core.path.PathWithinRoot(ARoot, APath);
end;

{ 双拼写检查：lexical(normalized) + canonical（若提供）。
  符号链接绕过防护（对照 codex normalized_and_canonical_candidates）：
  - CanonicalRoot 为空时退化为纯 lexical（permission 无 IO 不变量不变）
  - CanonicalRoot 由上层 workspace（有 IO）填充，permission 不自己调 realpath
  - 任一拼写出根 → deny（fail-closed） }
function CheckPath(const LogicalRoot, CanonicalRoot, APath: string): Boolean;
var
  R, P, Raw: string;
begin
  Raw := Trim(APath);
  if Raw = '' then
    Exit(False);
  R := PathNormalize(LogicalRoot);
  if R = '' then
  begin
    { 无根上下文：仅接受相对路径（纯字符串检查，无 IO） }
    Result := not PathIsAbsolute(Raw);
    Exit;
  end;
  { lexical 拼写（PathWithinRoot 单源） }
  if PathIsAbsolute(Raw) then
    P := PathNormalize(Raw)
  else
    P := PathNormalize(PathJoin(R, Raw));
  Result := PathWithinRoot(R, P);
  if not Result then
    Exit;
  { canonical 拼写（若上层提供 CanonicalRoot） }
  if CanonicalRoot <> '' then
  begin
    if PathIsAbsolute(Raw) then
      P := PathNormalize(Raw)
    else
      P := PathNormalize(PathJoin(PathNormalize(CanonicalRoot), Raw));
    Result := PathWithinRoot(PathNormalize(CanonicalRoot), P);
  end;
end;

{ 向后兼容重载：无 CanonicalRoot（纯 lexical） }
function CheckPath(const LogicalRoot, APath: string): Boolean;
begin
  Result := CheckPath(LogicalRoot, '', APath);
end;

{ 检查路径任一段是否命中受保护元数据名（.git/.code888 等）。
  用 '/' 分段逐段比较；纯字符串无 IO。
  示例：.git/config → .git 命中 → True
        sub/.git/hooks → .git 命中（嵌套也拒）→ True
        normal.txt → 不命中 → False }
function IsProtectedMetadataPath(const APath: string;
  const ProtectedNames: TStringArray): Boolean;
var
  SlashPath, Seg: string;
  J, Start, Stop: Integer;
begin
  Result := False;
  if (APath = '') or (Length(ProtectedNames) = 0) then
    Exit;
  SlashPath := PathToSlash(APath);
  Start := 1;
  while Start <= Length(SlashPath) do
  begin
    { 跳过连续 '/' }
    while (Start <= Length(SlashPath)) and (SlashPath[Start] = '/') do
      Inc(Start);
    if Start > Length(SlashPath) then
      Break;
    Stop := Start;
    while (Stop <= Length(SlashPath)) and (SlashPath[Stop] <> '/') do
      Inc(Stop);
    Seg := Copy(SlashPath, Start, Stop - Start);
    for J := 0 to High(ProtectedNames) do
      if Seg = ProtectedNames[J] then
        Exit(True);
    Start := Stop + 1;
  end;
end;

{ ---- Exec ---- }

{ 检测 shell 元字符链；fail-closed：有链即 deny（不拆解每段）。
  覆盖 &（后台执行 A & B 亦链式）、;、|、$()、反引号、重定向 > ——
  单字符腿蕴含 && 与 ||（含 && 必含 &，含 || 必含 |），不再单列双字符腿。
  复杂命令统一拒，用户需拆成多次调用或显式批准。 }
function HasCommandChain(const Input: string): Boolean;
begin
  Result := (Pos('&', Input) > 0) or (Pos('|', Input) > 0) or
    (Pos(';', Input) > 0) or
    (Pos('$(', Input) > 0) or (Pos('`', Input) > 0) or
    (Pos('>', Input) > 0);
end;

function ExecCommandPrincipal(const Input: string): string;
var
  S: string;
  I: Integer;
  InS, InD, SawSpace: Boolean;
  Cur: string;
begin
  { B26：与 ToolExec 的 TokenizeCommandLine 同语义取首 token（引号感知）——
    旧实现按空白硬切，`"git" status` 得主名 `"git"`（执行侧 argv[0] 却是 git），
    裁决与执行分叉（allowlist 误拒合法引用命令）。未闭合引号 → ''（执行侧
    整行非法，两侧一致 fail-closed；须整行扫描——首空格即 Break 会漏看
    后续未闭合引号，`echo "unclosed` 即误判主名 echo）。 }
  S := Trim(Input);
  if S = '' then
    Exit('');
  InS := False;
  InD := False;
  SawSpace := False;
  Cur := '';
  for I := 1 to Length(S) do
  begin
    if InS then
    begin
      if S[I] = '''' then
        InS := False
      else if not SawSpace then
        Cur := Cur + S[I];
    end
    else if InD then
    begin
      if S[I] = '"' then
        InD := False
      else if not SawSpace then
        Cur := Cur + S[I];
    end
    else if S[I] = '''' then
      InS := True
    else if S[I] = '"' then
      InD := True
    else if S[I] in [' ', #9, #10, #13] then
      SawSpace := True
    else if not SawSpace then
      Cur := Cur + S[I];
  end;
  if InS or InD then
    Exit('');
  { 含路径时取 base（/usr/bin/ls → ls；"..." 已在扫描期剥除） }
  if (Pos('/', Cur) > 0) or (Pos('\', Cur) > 0) then
    Result := PathBase(Cur)
  else
    Result := Cur;
end;

{ ---- D-Deep8: git 风险门（锚 grok exec_risk.rs + codex #39524） ---- }

{ grok SAFE_GIT_SUBCOMMANDS 21 个只读查询动词（单一真源；新增只读动词在此登记）：
  status/branch/log/diff/ls-files/show/rev-parse/blame/grep/describe/merge-base/
  check-ignore/check-attr/cat-file/ls-tree/show-ref/for-each-ref/rev-list/name-rev/
  count-objects/shortlog }
const
  kGitSafeSubcommands: array[0..20] of string = (
    'status', 'branch', 'log', 'diff', 'ls-files', 'show', 'rev-parse', 'blame',
    'grep', 'describe', 'merge-base', 'check-ignore', 'check-attr', 'cat-file',
    'ls-tree', 'show-ref', 'for-each-ref', 'rev-list', 'name-rev',
    'count-objects', 'shortlog');

{ grok GIT_QUERY_UNSAFE_OPTIONS：让只读动词执行仓库配置内容驱动/写任意路径的选项。
  --filters/--textconv 跑 filter.*.smudge / diff.*.textconv（smudge 在环境扫描范围外）、
  --ext-diff 跑外部 diff 驱动、--output 写任意文件、--open-files-in-pager 执行 pager。
  每个 SAFE_GIT_SUBCOMMANDS 动词统一适用；git grep 短附加 -O<cmd> 另特判。 }
  kGitQueryUnsafeOptions: array[0..4] of string = (
    '--filters', '--textconv', '--output', '--ext-diff', '--open-files-in-pager');

{ grok git_query_option_is_unsafe：git 接受唯一缩写长选项，任何 `--` 词（`=` 前、
  ≥3 字符）命中表项前缀即 fail-closed——`git grep --text` 与 --textconv 冲突也提示。 }
function GitQueryOptionUnsafe(const W: string): Boolean;
var
  Flag: string;
  EqPos: Integer;
  I: Integer;
begin
  EqPos := Pos('=', W);
  if EqPos > 0 then
    Flag := Copy(W, 1, EqPos - 1)
  else
    Flag := W;
  if Length(Flag) <= 2 then
    Exit(False);
  for I := Low(kGitQueryUnsafeOptions) to High(kGitQueryUnsafeOptions) do
    if Copy(kGitQueryUnsafeOptions[I], 1, Length(Flag)) = Flag then
      Exit(True);
  Result := False;
end;

{ 按空白切分整行 token（无 shell 解析——保守 fail-closed，不建模引号）。 }
procedure SplitWords(const S: string; var Words: TStringArray);
var
  I, N: Integer;
begin
  N := 0;
  I := 1;
  while I <= Length(S) do
  begin
    while (I <= Length(S)) and (S[I] in [' ', #9, #10, #13]) do
      Inc(I);
    if I > Length(S) then
      Break;
    SetLength(Words, N + 1);
    Words[N] := '';
    while (I <= Length(S)) and not (S[I] in [' ', #9, #10, #13]) do
    begin
      Words[N] := Words[N] + S[I];
      Inc(I);
    end;
    Inc(N);
  end;
end;

{ -C 操作数静态性（锚 grok is_static_path_operand）：非空、非 '-'、非 '-' 开头、
  无 $/` 展开——否则目标无法静态确定（fail-closed） }
function GitStaticPathOperand(const P: string): Boolean;
var
  I: Integer;
begin
  Result := False;
  if P = '' then
    Exit;
  if (P = '-') or (P[1] = '-') then
    Exit;
  for I := 1 to Length(P) do
    if (P[I] = '$') or (P[I] = '`') then
      Exit;
  Result := True;
end;

{ -C 目标词法链拼接（锚 grok join_cwd：PathBuf::join 遇绝对路径重置） }
function JoinCTarget(const ABase, AOperand: string): string;
begin
  if (Length(AOperand) > 0) and (AOperand[1] = '/') then
    Result := AOperand
  else if ABase = '' then
    Result := AOperand
  else
    Result := ABase + '/' + AOperand;
end;

function GitCommandInfo(const ACommand: string): TGitCommandInfo;
var
  Words: array of string;
  First, Verb, Attached: string;
  I: Integer;
begin
  Result.Risk := grNotGit;
  Result.CTarget := '';
  SplitWords(Trim(ACommand), Words);
  if Length(Words) = 0 then
    Exit;
  First := Words[0];
  { 命令首 token 必须字面 'git'：path-qualified（/usr/bin/git）→ grUnsafe
    ——锚 grok「path-qualified or case-variant 'git' binaries fail closed——
    a different binary of the same basename must not ride the allowlist」。 }
  if First <> 'git' then
  begin
    if ExecCommandPrincipal(ACommand) = 'git' then
      Result.Risk := grUnsafe;
    Exit;
  end;
  { 全局参数扫描（子命令之前）：-C 建模良性（刀 43：目标提取给上层扫描，
    目标无法静态确定才 fail-closed）；--no-pager/-P 良性；其余选项
    （-c/--config-env/--git-dir/--work-tree/未建模）→ grUnsafe。 }
  I := 1;
  Verb := '';
  while I < Length(Words) do
  begin
    if (Words[I] = '-') or (Words[I] = '--') or
      ((Length(Words[I]) > 0) and (Words[I][1] = '-')) then
    begin
      if (Words[I] = '--no-pager') or (Words[I] = '-P') then
      begin
        Inc(I);
        Continue;
      end;
      if Words[I] = '-C' then
      begin
        { -C <dir>：下一词为目标；缺值/非静态 → fail-closed }
        if I + 1 >= Length(Words) then
        begin
          Result.Risk := grUnsafe;
          Exit;
        end;
        if not GitStaticPathOperand(Words[I + 1]) then
        begin
          Result.Risk := grUnsafe;
          Exit;
        end;
        Result.CTarget := JoinCTarget(Result.CTarget, Words[I + 1]);
        Inc(I, 2);
        Continue;
      end;
      if Copy(Words[I], 1, 2) = '-C' then
      begin
        { -C<dir> 附加形式；非静态 → fail-closed }
        Attached := Copy(Words[I], 3, Length(Words[I]) - 2);
        if not GitStaticPathOperand(Attached) then
        begin
          Result.Risk := grUnsafe;
          Exit;
        end;
        Result.CTarget := JoinCTarget(Result.CTarget, Attached);
        Inc(I);
        Continue;
      end;
      Result.Risk := grUnsafe;
      Exit;
    end;
    Verb := Words[I];
    Break;
  end;
  if Verb = '' then
  begin
    { 无子命令（git 裸跑 / git --version）→ fail-closed }
    Result.Risk := grUnsafe;
    Exit;
  end;
  { 子命令必须精确命中 21 表（git 接受唯一缩写，缩写不在表 → grUnsafe）。 }
  Result.Risk := grUnsafe;
  for I := Low(kGitSafeSubcommands) to High(kGitSafeSubcommands) do
    if Verb = kGitSafeSubcommands[I] then
    begin
      Result.Risk := grReadOnly;
      Break;
    end;
  if Result.Risk <> grReadOnly then
    Exit;
  { 危险选项全词扫描（含子命令后）：--filters/--textconv/--output/--ext-diff/
    --open-files-in-pager + 唯一缩写前缀；git grep 短附加 -O<cmd> 特判。 }
  for I := 1 to High(Words) do
  begin
    if GitQueryOptionUnsafe(Words[I]) then
    begin
      Result.Risk := grUnsafe;
      Exit;
    end;
    if (Verb = 'grep') and (Copy(Words[I], 1, 2) = '-O') then
    begin
      Result.Risk := grUnsafe;
      Exit;
    end;
  end;
end;

function GitCommandRisk(const ACommand: string): TGitCommandRisk;
begin
  Result := GitCommandInfo(ACommand).Risk;
end;

{ git 布尔字面量（git_config parse_bool 同集）：true/yes/on/1/false/no/off/0 }
function GitBoolLiteral(const V: string): Boolean;
begin
  Result := (V = 'true') or (V = 'yes') or (V = 'on') or (V = '1') or
    (V = 'false') or (V = 'no') or (V = 'off') or (V = '0');
end;

function GitVerbIsSafe(const AVerb: string): Boolean;
var
  I: Integer;
begin
  for I := Low(kGitSafeSubcommands) to High(kGitSafeSubcommands) do
    if AVerb = kGitSafeSubcommands[I] then
      Exit(True);
  Result := False;
end;

function GitConfigEntryIsExecRisk(const AName, AValue: string): Boolean;
var
  LName, LRest, V: string;
begin
  Result := False;
  LName := LowerCase(Trim(AName));
  V := Trim(AValue);
  if V = '' then
    Exit;
  if LName = 'core.fsmonitor' then
  begin
    { 布尔字面量 = 内置开启（无风险）；其他非空值 = 命令路径 }
    Result := not GitBoolLiteral(LowerCase(V));
    Exit;
  end;
  if LName = 'diff.external' then
    Exit(True);
  if Copy(LName, 1, 5) = 'diff.' then
  begin
    LRest := Copy(LName, 6, Length(LName) - 5);
    if TextEndsWith(LRest, '.command') or TextEndsWith(LRest, '.textconv') or
      TextEndsWith(LRest, '.external') then
      Exit(True);
  end;
  if Copy(LName, 1, 6) = 'alias.' then
  begin
    LRest := Copy(LName, 7, Length(LName) - 6);
    { 只遮蔽只读动词的 alias=!cmd 才是风险（grok：alias.<safe verb> + ! 前缀）}
    if (Copy(V, 1, 1) = '!') and GitVerbIsSafe(LRest) then
      Exit(True);
  end;
end;

function CheckExecAllowlist(const Command: string;
  const Allowlist: TStringArray): Boolean;
var
  Cmd: string;
  I: Integer;
begin
  Cmd := Trim(Command);
  if Cmd = '' then
    Exit(False);
  for I := 0 to High(Allowlist) do
    if Cmd = Allowlist[I] then
      Exit(True);
  Result := False;
end;

{ deny 优先：命令主名在 denylist → True（拒绝）。nil/空数组 → False。 }
function CheckExecDenylist(const Command: string;
  const Denylist: TStringArray): Boolean;
var
  Cmd: string;
  I: Integer;
begin
  Cmd := Trim(Command);
  if Cmd = '' then
    Exit(False);
  for I := 0 to High(Denylist) do
    if Cmd = Denylist[I] then
      Exit(True);
  Result := False;
end;

{ ---- Net ---- }

{ 从 CallInput 提取 scheme/host/port 三元组。
  支持格式：scheme://host:port/path、host:port、JSON ("url":"...")。
  解析失败 -> Host=''。
  对照 codex HostApprovalKey(host,protocol,port)。 }
function NetEndpointFromInput(const CallInput: string): TNetEndpoint;
var
  S, H, Sch: string;
  I, Start, Stop: Integer;
begin
  Result.Scheme := '';
  Result.Host := '';
  Result.Port := '';
  S := Trim(CallInput);
  if S = '' then
    Exit;
  { 优先找 scheme://host }
  I := Pos('://', S);
  if I > 0 then
  begin
    Sch := Copy(S, 1, I - 1);
    Result.Scheme := LowerCase(Sch);
    Start := I + 3;
  end
  else
  begin
    { 无 scheme：跳过常见 JSON 前缀到第一个字母/数字 }
    Start := 1;
    while (Start <= Length(S)) and not (S[Start] in ['A'..'Z', 'a'..'z', '0'..'9']) do
      Inc(Start);
  end;
  if Start > Length(S) then
    Exit;
  Stop := Start;
  while Stop <= Length(S) do
  begin
    { '@' 不终止 host 段——userinfo user[:pass]@ 须整体吞入，后续统一剥离
      （K3-1：此前 user:pass 中的 ':' 提前截断，host 误判为 'user'）。 }
    if S[Stop] in ['/', '?', '#', '"', '''', ' ', #9, #10, #13, '}', ','] then
      Break;
    { ':' 仅当其后紧跟数字（:port）才终止；user:pass 的冒号吞入段内 }
    if (S[Stop] = ':') and (Stop + 1 <= Length(S)) and
      (S[Stop + 1] in ['0'..'9']) then
      Break;
    Inc(Stop);
  end;
  H := Copy(S, Start, Stop - Start);
  { 去掉 userinfo user[:pass]@host——host 段内最后一个 '@' 之后才是真 host
    （此前取第一个 '@'，user:pass 形态会把 'user' 当 host，见 K3-1 门测）。 }
  I := Length(H);
  while (I > 0) and (H[I] <> '@') do
    Dec(I);
  if I > 0 then
    H := Copy(H, I + 1, MaxInt);
  { 提取 port：host 后紧跟 :port }
  if (Stop <= Length(S)) and (S[Stop] = ':') then
  begin
    I := Stop + 1;
    Stop := I;
    while (Stop <= Length(S)) and (S[Stop] in ['0'..'9']) do
      Inc(Stop);
    if Stop > I then
      Result.Port := Copy(S, I, Stop - I);
  end;
  Result.Host := LowerCase(H);
end;

function NetHostFromInput(const CallInput: string): string;
begin
  Result := NetEndpointFromInput(CallInput).Host;
end;

function HostMatchesAllowEntry(const Host, Entry: string): Boolean;
var
  E: string;
begin
  if (Host = '') or (Entry = '') then
    Exit(False);
  E := LowerCase(Entry);
  { 精确 或 子域后缀（api.example.com 对 example.com） }
  Result := (Host = E) or
    ((Length(Host) > Length(E) + 1) and
      (Copy(Host, Length(Host) - Length(E), Length(E) + 1) = '.' + E));
end;

{ deny 条目匹配：支持 host / host:port / scheme://host[:port]。
  - 条目含 scheme://：要求 scheme+host 都匹配
  - 条目含 :port（无 scheme）：要求 host+port 都匹配
  - 条目仅 host：host 精确或子域（宽松，与 allow 同语义）
  - 条目带路径/查询/片段：仅 host[:port] 参与判定（B101）
  对照 grok allow/deny 异构匹配：deny 精确防 fail-open。 }
function NetEndpointMatchesEntry(const Ep: TNetEndpoint; const Entry: string): Boolean;
var
  E, EHost, EPort, EScheme: string;
  Colon, Slashes: Integer;
begin
  Result := False;
  if (Ep.Host = '') or (Entry = '') then
    Exit;
  E := Trim(Entry);
  { 解析条目 }
  EScheme := '';
  EHost := E;
  EPort := '';
  Slashes := Pos('://', E);
  if Slashes > 0 then
  begin
    EScheme := LowerCase(Copy(E, 1, Slashes - 1));
    EHost := Copy(E, Slashes + 3, MaxInt);
  end;
  { 去路径/查询/片段：条目写成 URL 形态时仅 host[:port] 参与判定（复制粘贴
    URL 常见；此前带路径条目永不命中，deny 侧为 fail-open 方向）。 }
  Colon := Pos('/', EHost);
  if Colon = 0 then
    Colon := Pos('?', EHost);
  if Colon = 0 then
    Colon := Pos('#', EHost);
  if Colon > 0 then
    EHost := Copy(EHost, 1, Colon - 1);
  Colon := Pos(':', EHost);
  if Colon > 0 then
  begin
    EPort := Copy(EHost, Colon + 1, MaxInt);
    EHost := Copy(EHost, 1, Colon - 1);
  end;
  EHost := LowerCase(EHost);
  { host 匹配（精确或子域） }
  if not HostMatchesAllowEntry(Ep.Host, EHost) then
    Exit;
  { scheme 匹配（条目有 scheme 则要求精确；条目无 scheme 则不限制） }
  if (EScheme <> '') and (Ep.Scheme <> EScheme) then
    Exit;
  { port 匹配（条目有 port 则要求精确；条目无 port 则不限制） }
  if (EPort <> '') and (Ep.Port <> EPort) then
    Exit;
  Result := True;
end;

{ K12 SSRF 字面量内网门实现：只认严格字面量（core net.base 单源），
  名字/DNS 一律 False（走域控）；v4 私有 10/8、172.16/12、192.168/16 +
  环回 127/8 + 链路本地 169.254/16 + 未指定 0.0.0.0 + 组播 224/4 +
  保留 240/4 + CGNAT 100.64/10；v6 环回 ::1 + 未指定 :: + 链路本地 fe80::/10 +
  唯一本地 fc00::/7 + 组播 ff00::/8 + 文档 2001:db8::/32。 }
function NetHostIsLiteralIntranet(const AHost: string): Boolean;
var
  H: string;
  Octs: TBytes;
  B: TBytes;
  W0: Word;
begin
  Result := False;
  H := Trim(AHost);
  if H = '' then
    Exit;
  if (H = 'localhost') or (H = 'localhost.') then
    Exit(True);
  if NetTryParseIPv4(H, Octs) then
  begin
    if Length(Octs) <> 4 then
      Exit(True);
    if Octs[0] = 10 then Exit(True);
    if (Octs[0] = 172) and (Octs[1] >= 16) and (Octs[1] <= 31) then Exit(True);
    if (Octs[0] = 192) and (Octs[1] = 168) then Exit(True);
    if Octs[0] = 127 then Exit(True);
    if (Octs[0] = 169) and (Octs[1] = 254) then Exit(True);
    if (Octs[0] = 0) and (Octs[1] = 0) and (Octs[2] = 0) and (Octs[3] = 0) then Exit(True);
    if (Octs[0] >= 224) and (Octs[0] <= 239) then Exit(True);
    if Octs[0] >= 240 then Exit(True);
    if (Octs[0] = 100) and (Octs[1] >= 64) and (Octs[1] <= 127) then Exit(True);
    Exit(False);
  end;
  if not NetIsIPv6Literal(H) then
    Exit(False);
  if not NetTryParseIPv6(H, B) then
    Exit(True);
  if Length(B) <> 16 then
    Exit(True);
  W0 := (Word(B[0]) shl 8) or Word(B[1]);
  if (B[0] = 0) and (B[1] = 0) and (B[2] = 0) and (B[3] = 0) and
     (B[4] = 0) and (B[5] = 0) and (B[6] = 0) and (B[7] = 0) and
     (B[8] = 0) and (B[9] = 0) and (B[10] = 0) and (B[11] = 0) and
     (B[12] = 0) and (B[13] = 0) and (B[14] = 0) and
     ((B[15] = 0) or (B[15] = 1)) then
    Exit(True);
  if (W0 and $FFC0) = $FE80 then Exit(True);
  if (W0 and $FE00) = $FC00 then Exit(True);
  if (B[0] = $FF) then Exit(True);
  if (W0 = $2001) and (B[2] = $0D) and (B[3] = $B8) then Exit(True);
  Result := False;
end;

function CheckNetAllowlist(const CallInput: string;
  const Allowlist: TStringArray): Boolean;
var
  Ep: TNetEndpoint;
  I: Integer;
begin
  Ep := NetEndpointFromInput(CallInput);
  if Ep.Host = '' then
    Exit(False);
  for I := 0 to High(Allowlist) do
    if NetEndpointMatchesEntry(Ep, Allowlist[I]) then
      Exit(True);
  Result := False;
end;

{ deny 优先：endpoint 在 denylist -> True（拒绝）。nil/空数组 -> False。 }
function CheckNetDenylist(const CallInput: string;
  const Denylist: TStringArray): Boolean;
var
  Ep: TNetEndpoint;
  I: Integer;
begin
  Ep := NetEndpointFromInput(CallInput);
  if Ep.Host = '' then
    Exit(False);
  for I := 0 to High(Denylist) do
    if NetEndpointMatchesEntry(Ep, Denylist[I]) then
      Exit(True);
  Result := False;
end;

{ K3-1：fetch 入口纯函数——URL 形态统一走 NetEndpointFromInput；scheme 仅
  接受 http/https（余下一律 Host=''，与 StrategyNet 空 host 拒绝同义）。
  先剥 JSON 信封 {"url":"..."}（StrategyNet 同解析），再剥 userinfo。 }
function FetchHostFromUrl(const AUrl: string): TNetEndpoint;
var
  S, UrlField: string;
begin
  S := Trim(AUrl);
  if (S <> '') and (Pos('{', S) = 1) then
    if TryJsonStrField(S, 'url', UrlField) and (UrlField <> '') then
      S := UrlField;
  Result := NetEndpointFromInput(S);
  if (Result.Scheme <> '') and (Result.Scheme <> 'http') and
    (Result.Scheme <> 'https') then
  begin
    Result.Scheme := '';
    Result.Host := '';
    Result.Port := '';
  end;
end;

{ K3-1：deny 列表先行 → allowlist（空表即拒；full-access 显式放行到档位底线，
  与 D33 allow 不得放宽 read-only 对称）→ read-only 整类拒绝。 }
function FetchUrlAllowed(const AUrl: string; const Ctx: TPermissionContext): Boolean;
var
  Ep: TNetEndpoint;
  I: Integer;
  Hit: Boolean;
begin
  Ep := FetchHostFromUrl(AUrl);
  if Ep.Host = '' then
    Exit(False);
  for I := 0 to High(Ctx.NetDenylist) do
    if NetEndpointMatchesEntry(Ep, Ctx.NetDenylist[I]) then
      Exit(False);
  if Ctx.Profile = ppReadOnly then
    Exit(False);
  if Ctx.Profile = ppFullAccess then
    Exit(True);
  Hit := False;
  for I := 0 to High(Ctx.NetAllowlist) do
    if NetEndpointMatchesEntry(Ep, Ctx.NetAllowlist[I]) then
    begin
      Hit := True;
      Break;
    end;
  Result := Hit;
end;

{ ---- D33: pattern 规则层 ---- }

function MakePermRule(const ATool, AMatch: string;
  ADecision: TPermRuleDecision): TPermRule;
begin
  Result.Tool := ATool;
  Result.Match := AMatch;
  Result.Decision := ADecision;
end;

function PermRuleDecisionToStr(ADecision: TPermRuleDecision): string;
begin
  case ADecision of
    prdAllow: Result := 'allow';
    prdDeny: Result := 'deny';
    prdConfirm: Result := 'confirm';
  end;
end;

function PermRuleToStr(const R: TPermRule): string;
begin
  Result := PermRuleDecisionToStr(R.Decision) + ' ' + R.Tool +
    ' "' + R.Match + '"';
end;

{ 双指针回溯 glob：'*' 记 star 回退点，失配回退到 star+1 并多吞一字符。
  最坏 O(n*m)，规则与主体均为短串，无需备忘。 }
function PermWildcardMatch(const Pattern, Text: string;
  ACaseSensitive: Boolean): Boolean;
var
  P, T: string;
  Pi, Ti, Star, Mark: Integer;
begin
  if ACaseSensitive then
  begin
    P := Pattern;
    T := Text;
  end
  else
  begin
    P := LowerCase(Pattern);
    T := LowerCase(Text);
  end;
  Pi := 1;
  Ti := 1;
  Star := 0;
  Mark := 0;
  while Ti <= Length(T) do
  begin
    if (Pi <= Length(P)) and ((P[Pi] = '?') or (P[Pi] = T[Ti])) then
    begin
      Inc(Pi);
      Inc(Ti);
    end
    else if (Pi <= Length(P)) and (P[Pi] = '*') then
    begin
      Star := Pi;
      Mark := Ti;
      Inc(Pi);
    end
    else if Star <> 0 then
    begin
      Pi := Star + 1;
      Inc(Mark);
      Ti := Mark;
    end
    else
      Exit(False);
  end;
  while (Pi <= Length(P)) and (P[Pi] = '*') do
    Inc(Pi);
  Result := Pi > Length(P);
end;

function NetEndpointToStr(const Ep: TNetEndpoint): string;
begin
  Result := Ep.Host;
  if Ep.Port <> '' then
    Result := Result + ':' + Ep.Port;
  if Ep.Scheme <> '' then
    Result := Ep.Scheme + '://' + Result;
end;

function PermSubjectText(const Spec: TToolSpec; const ACallInput: string): string;
var
  LCtx: TPermissionContext;
begin
  case Spec.Class_ of
    pcExec, pcRead, pcWrite:
      begin
        LCtx := DefaultPermissionContext;
        LCtx.CallInput := ACallInput;
        if Spec.Class_ = pcExec then
          Result := ExecInputCandidate(Spec, LCtx)
        else
          Result := PathCandidate(Spec, LCtx);
      end;
    pcNet:
      Result := NetEndpointToStr(NetEndpointFromInput(ACallInput));
  else
    Result := Spec.Name;
  end;
end;

function PermCallKey(const Spec: TToolSpec; const ACallInput: string): string;
begin
  Result := Spec.Name + '|' + PermSubjectText(Spec, ACallInput);
end;

function RuleMatches(const R: TPermRule; const Spec: TToolSpec;
  const Subject: string): Boolean;
begin
  if (R.Tool <> '') and not PermWildcardMatch(R.Tool, Spec.Name, False) then
    Exit(False);
  if (R.Match <> '') and not PermWildcardMatch(R.Match, Subject, True) then
    Exit(False);
  Result := True;
end;

function EvalPermRules(const Spec: TToolSpec; const Ctx: TPermissionContext;
  out ADecision: TPermRuleDecision): Boolean;
var
  I: Integer;
  Subject: string;
begin
  Result := False;
  ADecision := prdDeny;
  if (Length(Ctx.Rules) = 0) and (Length(Ctx.Learned) = 0) then
    Exit;
  Subject := PermSubjectText(Spec, Ctx.CallInput);
  for I := 0 to High(Ctx.Rules) do
    if RuleMatches(Ctx.Rules[I], Spec, Subject) then
    begin
      ADecision := Ctx.Rules[I].Decision;
      Result := True;
    end;
  for I := 0 to High(Ctx.Learned) do
    if RuleMatches(Ctx.Learned[I], Spec, Subject) then
    begin
      ADecision := Ctx.Learned[I].Decision;
      Result := True;
    end;
end;

procedure LearnPermRule(var Ctx: TPermissionContext;
  const ATool, AMatch: string; ADecision: TPermRuleDecision);
var
  I: Integer;
begin
  for I := 0 to High(Ctx.Learned) do
    if (LowerCase(Ctx.Learned[I].Tool) = LowerCase(ATool)) and
       (Ctx.Learned[I].Match = AMatch) then
    begin
      Ctx.Learned[I].Decision := ADecision;
      Exit;
    end;
  SetLength(Ctx.Learned, Length(Ctx.Learned) + 1);
  Ctx.Learned[High(Ctx.Learned)] := MakePermRule(ATool, AMatch, ADecision);
end;

procedure ClearPermLearned(var Ctx: TPermissionContext);
begin
  Ctx.Learned := nil;
end;

procedure NotePermCall(var Ctx: TPermissionContext;
  const Spec: TToolSpec; const ACallInput: string);
var
  K: string;
begin
  K := PermCallKey(Spec, ACallInput);
  if Ctx.DoomKey = K then
    Inc(Ctx.DoomCount)
  else
  begin
    Ctx.DoomKey := K;
    Ctx.DoomCount := 1;
  end;
end;

function ExportPermRules(const Ctx: TPermissionContext): string;
var
  I: Integer;
begin
  Result := 'profile: ' + PermissionProfileToStr(Ctx.Profile) + #10;
  { K1.1: 档位状态审计行（显式/缺键迁移告警；permission rules 输出面可观测） }
  if Ctx.Profile = ppUnspecified then
    Result := Result + 'profile_status: unspecified-deprecated; ' +
      PermissionProfileWarning(Ctx) + #10
  else
    Result := Result + 'profile_status: explicit' + #10;
  for I := 0 to High(Ctx.Rules) do
    Result := Result + 'rule: ' + PermRuleToStr(Ctx.Rules[I]) + #10;
  for I := 0 to High(Ctx.Learned) do
    Result := Result + 'learned: ' + PermRuleToStr(Ctx.Learned[I]) + #10;
  if Ctx.ExternalAsk then
    Result := Result + 'external_ask: on' + #10
  else
    Result := Result + 'external_ask: off' + #10;
  Result := Result + 'doom_threshold: ' + IntToStr(Ctx.DoomThreshold) + #10;
end;

{ ---- strategies ---- }

function StrategyPure(const Spec: TToolSpec; const Ctx: TPermissionContext): TPermissionDecision;
begin
  Result := AllowedOk;
end;

function ExternalConfirm(const Spec: TToolSpec;
  const ClassStr, Detail: string): TPermissionDecision;
begin
  Result.Allowed := True;
  Result.NeedConfirm := True;
  Result.Reason := 'PermissionConfirm tool=' + Spec.Name +
    ' class=' + ClassStr + ': ' + Detail;
end;

function StrategyRead(const Spec: TToolSpec; const Ctx: TPermissionContext): TPermissionDecision;
var
  P: string;
begin
  P := PathCandidate(Spec, Ctx);
  if P = '' then
    Result := Denied(Spec, 'Read', 'empty path')
  else if not CheckPath(Ctx.LogicalRoot, Ctx.CanonicalRoot, P) then
    { D33 越界门：开时根外由拒绝转为放行待确认（对照 opencode
      external_directory ask）；默认关，零行为变化。 }
    if Ctx.ExternalAsk then
      Result := ExternalConfirm(Spec, 'Read', 'path outside logical_root: ' + P)
    else
      Result := Denied(Spec, 'Read', 'path outside logical_root: ' + P)
  else
  begin
    Result := AllowedOk;
    Result.NeedConfirm := not Ctx.Trusted;
  end;
end;

function StrategyWrite(const Spec: TToolSpec; const Ctx: TPermissionContext): TPermissionDecision;
var
  P: string;
  I: Integer;
begin
  if not Ctx.Trusted then
  begin
    Result := Denied(Spec, 'Write', 'not trusted');
    Exit;
  end;
  P := PathCandidate(Spec, Ctx);
  if P = '' then
    Result := Denied(Spec, 'Write', 'empty path')
  else if not CheckPath(Ctx.LogicalRoot, Ctx.CanonicalRoot, P) then
    { D33 越界门（同 StrategyRead）：开时转确认，默认关。 }
    if Ctx.ExternalAsk then
      Result := ExternalConfirm(Spec, 'Write', 'path outside logical_root: ' + P)
    else
      Result := Denied(Spec, 'Write', 'path outside logical_root: ' + P)
  else if IsProtectedMetadataPath(P, Ctx.ProtectedMetadataNames) then
    Result := Denied(Spec, 'Write', 'protected metadata path: ' + P)
  else if Length(Ctx.WriteAllowlist) > 0 then
  begin
    { D-Deep7: workspace 档写白名单（绝对路径前缀）。命中任一前缀即放行；
      空表=根内全量（未启用 / full-access 语义）。对照 codex writable_roots。 }
    for I := 0 to High(Ctx.WriteAllowlist) do
      if (Ctx.WriteAllowlist[I] <> '') and
         CheckPath(Ctx.WriteAllowlist[I], P) then
      begin
        Result := AllowedOk;
        Exit;
      end;
    Result := Denied(Spec, 'Write', 'path outside write_allowlist: ' + P);
  end
  else
    Result := AllowedOk;
end;

{ 逐 -C 目标状态查表（纯函数，无 IO）：Ctx.GitTargetStatuses 按词法 CTarget
  精确匹配；缺条 → gcsUnknown（未验证 fail-closed——与 0 值同语义） }
function GitTargetStatus(const Ctx: TPermissionContext;
  const ATarget: string): TGitConfigStatus;
var
  I: Integer;
begin
  Result := gcsUnknown;
  for I := 0 to High(Ctx.GitTargetStatuses) do
    if Ctx.GitTargetStatuses[I].Target = ATarget then
      Exit(Ctx.GitTargetStatuses[I].Status);
end;

function StrategyExec(const Spec: TToolSpec; const Ctx: TPermissionContext): TPermissionDecision;
var
  Cmd, Source: string;
  Info: TGitCommandInfo;
begin
  { 命令主名来自 Input/CallInput（D25 工具名恒为 Exec）。
    绝不把 Spec.Name 当白名单键——裁决不看工具名。 }
  Source := ExecInputCandidate(Spec, Ctx);
  { 命令链 fail-closed：含 &/;/|/$()/`/ > → 拒（不拆解每段；& 蕴含 &&） }
  if HasCommandChain(Source) then
    Result := Denied(Spec, 'Exec', 'command chain not allowed: ' + Source)
  else
  begin
    Cmd := ExecCommandPrincipal(Source);
    if Cmd = '' then
      Result := Denied(Spec, 'Exec', 'empty command')
    else if CheckExecDenylist(Cmd, Ctx.ExecDenylist) then
      Result := Denied(Spec, 'Exec', 'command in denylist: ' + Cmd)
    else if not CheckExecAllowlist(Cmd, Ctx.ExecAllowlist) then
      Result := Denied(Spec, 'Exec', 'command not in allowlist: ' + Cmd)
    else
    begin
      { 一般 Exec：白名单即门（原语义不变——不引入确认）。
        仅 git 主名进入 D-Deep8 风险门（下方分支强制/条件 need_confirm）。 }
      Result := AllowedOk;
      { D-Deep8: git 风险门——allowlist 命中后,git 主名再按风险分级:
        grUnsafe（写/管理子命令、config 注入、仓库重定向、-C 目标无法静态解析、
        path-qualified）→ 强制 need_confirm（即使 Trusted——锚 codex #39524
        unless-trusted；显式 --allow exec 整类 override 在前一分支，等同 codex
        显式执行策略规则）；
        grReadOnly 需环境仓库扫描干净（gcsClean）才维持原语义,
        gcsUnknown（未扫描）/gcsRisky → need_confirm（fail-closed）。
        read-only profile 的 Exec 整类拒绝在本策略之前,不受影响。 }
      if Cmd = 'git' then
      begin
        Info := GitCommandInfo(Source);
        case Info.Risk of
          grUnsafe:
            begin
              Result.NeedConfirm := True;
              Result.Reason := 'git command requires confirmation (D-Deep8): ' +
                Source;
            end;
          grReadOnly:
            { 带 -C 目标（刀 43）→ 查逐目标状态表 GitTargetStatuses（上层按命令
              填充；缺条 = 未验证 → gcsUnknown fail-closed——会话根状态不得被
              -C 目标误用）；无 -C → 会话根状态 GitConfigStatus（刀 42 钩子）。 }
            if (Info.CTarget <> '') and
              (GitTargetStatus(Ctx, Info.CTarget) <> gcsClean) then
            begin
              Result.NeedConfirm := True;
              Result.Reason := 'git repo config not scanned clean (D-Deep8): ' +
                Source;
            end
            else if (Info.CTarget = '') and (Ctx.GitConfigStatus <> gcsClean) then
            begin
              Result.NeedConfirm := True;
              Result.Reason := 'git repo config not scanned clean (D-Deep8): ' +
                Source;
            end;
          grNotGit:
            ;
        end;
      end;
    end;
  end;
end;

function StrategyNet(const Spec: TToolSpec; const Ctx: TPermissionContext): TPermissionDecision;
var
  Source, UrlField, EpStr: string;
  Ep: TNetEndpoint;
begin
  Source := EffectivePayload(Ctx.CallInput, string(Spec.Input));
  if (Source <> '') and (Pos('{', Source) = 1) then
  begin
    if TryJsonStrField(Source, 'url', UrlField) and (UrlField <> '') then
      Source := UrlField;
  end;
  { 双门同语义：放行判定复用 FetchUrlAllowed（deny→档位→allowlist，
    http/https 限定 + full-access 显式放行），与工具入口门同一三道闸；
    拒因按同一顺序具名。 }
  Ep := FetchHostFromUrl(Source);
  if Ep.Host = '' then
    Result := Denied(Spec, 'Net', 'empty or unparseable host (http/https only)')
  else
  begin
    EpStr := NetEndpointToStr(Ep);
    if FetchUrlAllowed(Source, Ctx) then
      Result := AllowedOk
    else if CheckNetDenylist(Source, Ctx.NetDenylist) then
      Result := Denied(Spec, 'Net', 'endpoint in denylist: ' + EpStr)
    else if Ctx.Profile = ppReadOnly then
      Result := Denied(Spec, 'Net', 'profile read-only')
    else
      Result := Denied(Spec, 'Net', 'endpoint not in allowlist: ' + EpStr);
  end;
end;

function StrategyMeta(const Spec: TToolSpec; const Ctx: TPermissionContext): TPermissionDecision;
begin
  Result.Allowed := True;
  Result.NeedConfirm := not Ctx.Trusted;
  Result.Reason := '';
end;

procedure InitDefaultStrategies;
begin
  RegisterStrategy(pcPure, @StrategyPure);
  RegisterStrategy(pcRead, @StrategyRead);
  RegisterStrategy(pcWrite, @StrategyWrite);
  RegisterStrategy(pcExec, @StrategyExec);
  RegisterStrategy(pcNet, @StrategyNet);
  RegisterStrategy(pcMeta, @StrategyMeta);
end;

procedure RegisterStrategy(const AClass: TPermissionClass;
  const AFunc: TStrategyFunc);
var
  I: Integer;
begin
  for I := 0 to High(GStrategyTable) do
    if GStrategyTable[I].Class_ = AClass then
    begin
      GStrategyTable[I].Func := AFunc;
      Exit;
    end;
  SetLength(GStrategyTable, Length(GStrategyTable) + 1);
  GStrategyTable[High(GStrategyTable)].Class_ := AClass;
  GStrategyTable[High(GStrategyTable)].Func := AFunc;
end;

function GetStrategy(const AClass: TPermissionClass): TStrategy;
var
  I: Integer;
begin
  for I := 0 to High(GStrategyTable) do
    if GStrategyTable[I].Class_ = AClass then
      Exit(GStrategyTable[I]);
  Result.Class_ := AClass;
  Result.Func := nil;
end;

function Decide(const Spec: TToolSpec; const Ctx: TPermissionContext): TPermissionDecision;
var
  S: TStrategy;
  Bad: Boolean;
  RDec: TPermRuleDecision;
  { D-Deep7: profile 派生后的生效上下文（记录拷贝：profile 主导 Trusted） }
  C: TPermissionContext;
begin
  Result.Allowed := False;
  Result.NeedConfirm := False;
  Result.Reason := '';
  { K1.1: 缺键告警纯标志（裁决零变化；全 Exit 路径携带，全记录覆写点回填） }
  Result.ProfileDeprecated := Ctx.Profile = ppUnspecified;

  { 枚举越界（未知 class）→ deny }
  Bad := (Ord(Spec.Class_) < Ord(Low(TPermissionClass))) or
    (Ord(Spec.Class_) > Ord(High(TPermissionClass)));
  if Bad then
  begin
    Result.Reason := 'PermissionDenied tool=' + Spec.Name +
      ' class=Unknown: unknown class value';
    Exit;
  end;

  C := Ctx;

  { M11: class 级 override（cli --allow/--deny）。deny 优先（fail-closed）。 }
  if Spec.Class_ in C.DenyClasses then
  begin
    Result.Reason := 'PermissionDenied tool=' + Spec.Name +
      ' class=' + PermissionClassToStr(Spec.Class_) + ': class denied by policy';
    Exit;
  end;
  if Spec.Class_ in C.AllowClasses then
  begin
    Result.Allowed := True;
    Result.NeedConfirm := not C.Trusted;
    Result.Reason := '';
    Exit;
  end;

  { D33: 规则层——静态 Rules + Learned 拼接，last-match-wins。
    deny → 拒绝；confirm → 放行待确认；allow → 仍受档位底线约束
    （read-only 档 Write/Exec/Net 不得被规则放宽），过线即放行。
    顺序在 M11 override 之后、档位之前：显式 --allow/--deny 最高，
    规则高于 class 策略，档位是不可放宽的底。 }
  if EvalPermRules(Spec, C, RDec) then
  begin
    case RDec of
      prdDeny:
        begin
          Result := Denied(Spec, PermissionClassToStr(Spec.Class_),
            'matched deny rule');
          Result.ProfileDeprecated := C.Profile = ppUnspecified;
          Exit;
        end;
      prdConfirm:
        begin
          Result.Allowed := True;
          Result.NeedConfirm := True;
          Result.Reason := 'PermissionConfirm tool=' + Spec.Name +
            ': matched confirm rule';
          Exit;
        end;
      prdAllow:
        if (C.Profile = ppReadOnly) and
           (Spec.Class_ in [pcWrite, pcExec, pcNet]) then
        begin
          Result := Denied(Spec, PermissionClassToStr(Spec.Class_),
            'profile read-only');
          Result.ProfileDeprecated := C.Profile = ppUnspecified;
          Exit;
        end
        else
        begin
          Result := AllowedOk;
          Result.ProfileDeprecated := C.Profile = ppUnspecified;
          Exit;
        end;
    end;
  end;

  { D-Deep7: 顶层档位。ppUnspecified=未启用（不进入，旧语义）；
    显式档位主导 C.Trusted；read-only 对 Write/Exec/Net 整类拒绝（不查白名单）。
    位置在 M11 override 之后：用户显式 --allow 仍可放开整类拒绝。 }
  case C.Profile of
    ppReadOnly:
      begin
        C.Trusted := False;
        if Spec.Class_ in [pcWrite, pcExec, pcNet] then
        begin
          Result := Denied(Spec, PermissionClassToStr(Spec.Class_),
            'profile read-only');
          Result.ProfileDeprecated := C.Profile = ppUnspecified;
          Exit;
        end;
      end;
    ppWorkspace, ppFullAccess:
      begin
        C.Trusted := True;
        { full-access: Write 放宽到根内全量——清写白名单；
          受保护元数据检查在 StrategyWrite 内,不豁免 }
        if C.Profile = ppFullAccess then
          C.WriteAllowlist := nil;
      end;
    ppUnspecified:
      ;
  end;

  S := GetStrategy(Spec.Class_);
  if S.Func = nil then
  begin
    Result.Reason := 'PermissionDenied tool=' + Spec.Name +
      ' class=' + PermissionClassToStr(Spec.Class_) + ': unknown class';
    Exit;
  end;

  Result := S.Func(Spec, C);
  { K1.1: 策略函数自建 verdict 记录，回填缺键标志（策略侧不感知迁移） }
  Result.ProfileDeprecated := C.Profile = ppUnspecified;

  { D33: doom-loop 门——同一调用重复达阈值 → 强制确认（即使已放行）。
    计数由 NotePermCall 在调用侧维护；此处只读判定（对照 opencode doom_loop）。
    阈值 0 = 关闭（默认），零行为变化。 }
  if Result.Allowed and (C.DoomThreshold > 0) and
     (C.DoomCount >= C.DoomThreshold) and (C.DoomKey <> '') and
     (PermCallKey(Spec, C.CallInput) = C.DoomKey) then
  begin
    Result.NeedConfirm := True;
    if Result.Reason <> '' then
      Result.Reason := Result.Reason + ' ';
    Result.Reason := Result.Reason +
      'doom-loop guard: repeated call, confirmation required';
  end;
end;

function Decide(const Spec: TToolSpec): TPermissionDecision;
begin
  Result := Decide(Spec, DefaultPermissionContext);
end;

function DefaultPermissionContext: TPermissionContext;
begin
  Result.LogicalRoot := '';
  Result.CanonicalRoot := '';
  Result.ExecAllowlist := nil;
  Result.NetAllowlist := nil;
  Result.ExecDenylist := nil;
  Result.NetDenylist := nil;
  SetLength(Result.ProtectedMetadataNames, 2);
  Result.ProtectedMetadataNames[0] := '.git';
  Result.ProtectedMetadataNames[1] := '.code888';
  Result.Trusted := False;
  Result.Profile := ppUnspecified;
  Result.WriteAllowlist := nil;
  Result.CallInput := '';
  Result.AllowClasses := [];
  Result.DenyClasses := [];
  { D-Deep8: 未扫描 → gcsUnknown（fail-closed：git 只读快路径不生效） }
  Result.GitConfigStatus := gcsUnknown;
  { D-Deep8（刀 43）: 逐 -C 目标状态表空（未填充 = 全部未验证 fail-closed） }
  Result.GitTargetStatuses := nil;
  { D33: 规则层默认全关（零行为变化） }
  Result.Rules := nil;
  Result.Learned := nil;
  Result.ExternalAsk := False;
  Result.DoomThreshold := 0;
  Result.DoomKey := '';
  Result.DoomCount := 0;
end;

initialization
  InitDefaultStrategies;

end.
