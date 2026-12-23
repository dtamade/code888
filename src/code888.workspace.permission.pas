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
  nextpas.core.json.types,
  nextpas.core.process.sandbox,
  nextpas.core.text.conv,
  nextpas.core.text.compare,
  code888.protocol,
  code888.shared.jsonscalar,
  code888.shared.permissionprofile,
  code888.permission.policy,
  code888.workspace.permission.gitrisk,
  code888.version;

type
  TPClassSet = set of TPermissionClass;

  { D-Deep7: 顶层权限档位（纯数据；TOML `permission.profile` 注入）。
    词面单源已下沉 code888.shared.permissionprofile（T-51b）；本单元保留
    同名别名，公开面与赋值兼容性零变化。
    ppUnspecified（0 值，未启用）：保持旧语义——Trusted 原样、各策略照旧。
    显式档位主导 Ctx.Trusted：read-only→false（一切 need_confirm）；
    workspace/full-access→true（信任免除确认）。见 Decide 分支。 }
  TPermissionProfile = code888.shared.permissionprofile.TPermissionProfile;

const
  { 词面值名 re-export（Pascal 不随类型别名导出枚举值；untyped const 保留
    case 标签/集合/赋值兼容性，T-51b） }
  ppUnspecified = code888.shared.permissionprofile.ppUnspecified;
  ppReadOnly = code888.shared.permissionprofile.ppReadOnly;
  ppWorkspace = code888.shared.permissionprofile.ppWorkspace;
  ppFullAccess = code888.shared.permissionprofile.ppFullAccess;

  { F01：模式/来源词面 re-export（untyped const 保 case 标签兼容）。 }
  pmUnspecified = code888.permission.policy.pmUnspecified;
  pmManual = code888.permission.policy.pmManual;
  pmAcceptEdits = code888.permission.policy.pmAcceptEdits;
  pmPlan = code888.permission.policy.pmPlan;
  pmDontAsk = code888.permission.policy.pmDontAsk;
  pmBypass = code888.permission.policy.pmBypass;
  pmAuto = code888.permission.policy.pmAuto;
  prsUnspecified = code888.permission.policy.prsUnspecified;
  prsSession = code888.permission.policy.prsSession;
  prsProject = code888.permission.policy.prsProject;
  prsUser = code888.permission.policy.prsUser;
  prsManaged = code888.permission.policy.prsManaged;
  prsRequirements = code888.permission.policy.prsRequirements;

type
  { D-Deep8: git 风险类型下沉 gitrisk 叶（本单元仅别名；枚举值透传见下 const 节） }
  TGitCommandRisk = code888.workspace.permission.gitrisk.TGitCommandRisk;
  TGitCommandInfo = code888.workspace.permission.gitrisk.TGitCommandInfo;
  TGitConfigStatus = code888.workspace.permission.gitrisk.TGitConfigStatus;
  TGitTargetStatus = code888.workspace.permission.gitrisk.TGitTargetStatus;
  TGitTargetStatusArray = code888.workspace.permission.gitrisk.TGitTargetStatusArray;
  { 枚举值直用 gitrisk 单源标识（同类型别名穿透；case 标签须全限定
    code888.workspace.permission.gitrisk.gr*，typed const 不可作 case 标签，
    故内部 case 一律全限定；值引用经下述 const 别名） }

const
  grNotGit: TGitCommandRisk = code888.workspace.permission.gitrisk.grNotGit;
  grReadOnly: TGitCommandRisk = code888.workspace.permission.gitrisk.grReadOnly;
  grUnsafe: TGitCommandRisk = code888.workspace.permission.gitrisk.grUnsafe;
  gcsUnknown: TGitConfigStatus = code888.workspace.permission.gitrisk.gcsUnknown;
  gcsClean: TGitConfigStatus = code888.workspace.permission.gitrisk.gcsClean;
  gcsRisky: TGitConfigStatus = code888.workspace.permission.gitrisk.gcsRisky;

type
  { D33: per-tool pattern 规则（借 opencode permission 形状；枚举档位保留作底）。
    Tool: 工具名通配（'' = 任意；大小写不敏感）。
    Match: 裁决主体通配（Exec=命令行，Read/Write=路径，Net=endpoint，
      其余=工具名；'' = 任意；大小写敏感，路径在大小写敏感文件系统上有意义）。
    评估：静态 Rules 在先、Learned 在后拼接，last-match-wins；无命中走旧路径。 }
  TPermRuleDecision = (prdAllow, prdDeny, prdConfirm);
  { F01：模式/来源别名（词面单源 permission.policy）。 }
  TPermissionMode = code888.permission.policy.TPermissionMode;
  TPermRuleSource = code888.permission.policy.TPermRuleSource;

  TPermRule = record
    Tool: string;
    Match: string;
    Decision: TPermRuleDecision;
    { F01：来源（requirements/managed/user/project/session）。旧配置/旧构造
      0 值 = Unspecified，按 user 参与解释与同效果排序，序列化零变化。 }
    Source: TPermRuleSource;
    RuleId: string;  { 可选稳定 id（配置未写即空；explain 回显） }
  end;
  TPermRuleArray = array of TPermRule;

  TPermissionDecision = record
    Allowed: Boolean;
    Reason: string;
    NeedConfirm: Boolean;
    { R-B20：生效档位的信任位（Decide 按 profile 派生后回填；确认门据此
      豁免工具 spec 的 capability NeedsConfirm，契约 §4.7）。
      辅助构造默认 False；Decide 覆盖。 }
    Trusted: Boolean;
    { K1.1: 缺键档位告警（纯标志；Allowed/NeedConfirm/Reason 零变化）。
      True = Ctx.Profile 为 ppUnspecified（兼容旧语义，迁移期满收紧，
      见 PermissionProfileWarning/CODE888_PERMISSION_DEPRECATION_DUE）。 }
    ProfileDeprecated: Boolean;
    { F01：命中规则的来源与原文（无规则命中 = Unspecified / 空）；
      供 `permission explain` 与审计。 }
    Source: TPermRuleSource;
    Rule: TPermRule;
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
    { F01：显式权限模式。pmUnspecified = 保持 0.2.0 profile 行为。 }
    Mode: TPermissionMode;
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
function MakePermRuleSource(const ATool, AMatch: string;
  ADecision: TPermRuleDecision; ASource: TPermRuleSource): TPermRule;
function PermRuleSourceName(const R: TPermRule): string;
function PermRuleDecisionToStr(ADecision: TPermRuleDecision): string;
function PermRuleToStr(const R: TPermRule): string;
{ R-B38：配置文本 `permission.rules` 单行解析（纯函数、零 IO）。
  形如 `allow|deny|confirm <tool> "<match>"`（tool 与 match 均可用
  `'*'`；match 支持引号包裹以便含空格；空 match 写作 `""`）。
  fail-closed：未知决策/缺段/未闭合引号 → False，调用方拒绝整份配置。 }
function TryParsePermRuleText(const ALine: string;
  out ARule: TPermRule): Boolean;
{ 整表解析：空行跳过；任一坏行 → False + 行号（1-based）。 }
function TryParsePermRuleLines(const ALines: TStringArray;
  out ARules: TPermRuleArray; out ABadLine: Integer): Boolean;

{ R-B50：项目层规则分级——把「这条规则是收紧还是放宽」判出来，
  而不是按「谁写的」一刀切禁掉项目层 permission.rules。

  背景：R-B38 把 permission.rules 整键列入项目层禁键，命中即 exit 3。
  结果是带团队约定的仓库在队友机器上**直接不可用**（工具起不来），
  而这类规则里 `deny`/`confirm` 恰恰是安全的收紧。

  分级判据（纯函数）：
    - prdDeny / prdConfirm → **收紧**：立即生效，不需要确认
    - prdAllow            → **放宽**：须用户显式接受（可削弱用户收窄，
                             陌生仓库不该静默放大权限）
  返回：AEffective = 立即生效的规则（收紧 + 已接受的放宽）；
        ANeedAccept = 待用户确认的放宽规则（调用方决定是否弹确认台）；
        两者都保持原表顺序。 }
procedure ClassifyProjectRules(const ARules: TPermRuleArray;
  const AAccepted: TPermRuleArray; out AEffective: TPermRuleArray;
  out ANeedAccept: TPermRuleArray);
{ R-B50：项目层放宽规则的确认文案（单源；复用 PermRuleToStr 行协议，
  形如 `allow Exec "npm publish"`，用户读得出这个项目想放宽什么）。 }
function ProjectRuleAcceptText(const ARule: TPermRule): string;
{ R-B50：项目层配置路径登记（启动装配时调一次；空 = 无项目层）。
  归属裁决层而非 config：config 是 D6 冻结单元（顶层函数受门禁约束），
  且「哪一层算项目层」本来就是权限语义，不是配置格式语义。 }
procedure SetProjectConfigPath(const APath: string);
function ProjectConfigPath: string;
{ R-B50：从合并规则表里剔除「与给定项目层规则逐字相同」的条目（每条
  只剔一次，避免把用户层写了同样一行的情况一起剔掉）。用于「项目层
  放宽未被接受」时重建有效表。 }
function StripProjectRules(const AMerged, AProject: TPermRuleArray):
  TPermRuleArray;
{ R-B50：追加（保持顺序；不排序不合并）。 }
function AppendRules(const ABase, AExtra: TPermRuleArray): TPermRuleArray;
{ glob 通配：'*' 任意串（含空）、'?' 单字符；大小写由 ACaseSensitive 控制 }
function PermWildcardMatch(const Pattern, Text: string;
  ACaseSensitive: Boolean): Boolean;
{ R-B39：路径主体归一单源。把调用里的路径写法收敛成稳定键：
  - 统一 `/` 分隔（反斜杠 → `/`），去重复分隔与技术尾
  - 解析 `.`/`..`（纯词法，不解析符号链接——裁决与执行同用词法根）
  - 落在逻辑根内（含根本身）→ 相对逻辑根的路径；根本身 → `.`
  - 根外或根未知 → 归一后原样（绝对保持绝对，相对保持相对）
  于是 `a.txt` / `./a.txt` / `<root>/a.txt` 三写法同键，规则与 always
  命中不因写法差异漏判。空路径 → ''。纯函数、零 IO。 }
function CanonicalPermPath(const APath, ALogicalRoot: string): string;
{ 裁决主体文本：Exec=命令行，Read/Write=归一后路径（CanonicalPermPath，
  根取 ACallInput 的会话逻辑根），Net=endpoint，其余=工具名。 }
function PermSubjectText(const Spec: TToolSpec; const ACallInput: string): string;
{ R-B39：带显式逻辑根的形态（规则求值与 always 键派生共用同一归一）。 }
function PermSubjectTextRoot(const Spec: TToolSpec; const ACallInput,
  ALogicalRoot: string): string;
function PermCallKey(const Spec: TToolSpec; const ACallInput: string): string;
{ F01：规则评估——deny > confirm(ask) > allow（全局优先级），同效果内
  来源优先级高者胜、同来源后写覆盖（保持旧 last-match 兼容）；无命中=False。 }
function EvalPermRules(const Spec: TToolSpec; const Ctx: TPermissionContext;
  out ADecision: TPermRuleDecision): Boolean;
{ F01 可解释版：额外返回胜出来源/规则（explain/审计）。 }
function EvalPermRulesEx(const Spec: TToolSpec; const Ctx: TPermissionContext;
  out ADecision: TPermRuleDecision; out ASource: TPermRuleSource;
  out ARule: TPermRule): Boolean;
{ 会话内学习：同 Tool+Match 去重覆盖（once=放行不 Learn） }
procedure LearnPermRule(var Ctx: TPermissionContext;
  const ATool, AMatch: string; ADecision: TPermRuleDecision);
procedure LearnPermRuleSource(var Ctx: TPermissionContext;
  const ATool, AMatch: string; ADecision: TPermRuleDecision;
  ASource: TPermRuleSource);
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
const
  { R-B23：默认只读 Exec 白名单（配置键**缺失**时对 workspace/full-access
    生效；显式空表仍 = 全 deny）。只读命令；`git` 走既有 D-Deep8 风险门
    （写/管理子命令仍强制确认）。写操作/构建需用户显式加白名单。 }
  kDefaultExecAllowlist: array[0..8] of string = (
    'ls', 'pwd', 'cat', 'head', 'tail', 'wc', 'grep', 'git', 'stat');

function PermissionProfileToStr(const AProfile: TPermissionProfile): string;
{ K1.1: 缺键档位告警文面单源（纯函数）。显式档位 → ''；
  ppUnspecified → 迁移告警（含 CODE888_PERMISSION_DEPRECATION_DUE 截止）。
  Decide verdict 标志位与 ExportPermRules 审计行共用本函数。 }
function PermissionProfileWarning(const Ctx: TPermissionContext): string;
{ R-B20：确认门语义单源——permission 裁决自身 NeedConfirm（规则/git 风险）
  独立生效；工具 spec 的 capability NeedsConfirm 仅在**非 Trusted** 时要求
  确认（契约 §4.7：workspace/full-access → Trusted=true 信任免除确认）。
  真 LLM 实测：full-access + exec_allowlist 命中仍弹「tool capability
  requires confirmation」= 与契约冲突。纯函数、零 IO、门测直驱。 }
function PermissionNeedsConfirm(ADecisionNeedConfirm, ASpecNeedsConfirm,
  ATrusted: Boolean): Boolean; inline;

{ R-B23：生效 Exec 白名单——配置键存在（即使空表）即用配置值；缺失时
  workspace/full-access 用默认只读集，其余档位保持空=全 deny。
  纯函数、零 IO、门测直驱。 }
function EffectiveExecAllowlist(const AConfigured: TStringArray;
  AConfiguredPresent: Boolean; AProfile: TPermissionProfile): TStringArray;
{ K1.3a: 外发脱敏纯函数（对标 xai-grok-secrets 最小子集）。
  secret 键值 / Bearer token / PEM 私钥整块 → '[redacted]' 系标记；
  纯函数无 IO；输出面专用，不改存储真源。
  单源已下沉 code888.shared.redact（T-51b）：本单元 RedactSecrets 为一行
  薄转发，不再 uses session.export（恢复「纯逻辑、无 IO」声明）；
  终态 core.text.redact 见 bridge §6.6。 }
function RedactSecrets(const S: string): string;
function RedactSecrets(const S: string; out ACount: Integer): string;

{ 策略表驱动；默认六类已注册（Pure…Meta + 未知 deny）。
  同 class 再次 Register 覆盖，不重复追加。 }
procedure RegisterStrategy(const AClass: TPermissionClass;
  const AFunc: TStrategyFunc);

{ 可测 helpers（README 公开入口；Decide 内部复用） }
function CheckPath(const LogicalRoot, APath: string): Boolean;
function CheckPath(const LogicalRoot, CanonicalRoot, APath: string): Boolean;
{ 写白名单根归一：绝对条目原样；相对条目按逻辑根解析（config 写 'src'
  即指根下 src）。公开供门测直钉，不进裁决主干之外的第二套解析。 }
function WriteAllowRoot(const AEntry, ALogicalRoot: string): string;
{ 共享路径包含判断：slash 化拼写等于 ARoot 或以 'ARoot/' 为前缀。
  纯字符串无 IO；worktree 前缀判定复用本原语（P2-2）。
  fail-closed：空根仅空对空；'/' 根仅自等于自身（不展开为全盘覆盖）。
  注：本函数要求输入已 slash 化；需归一比较一律走 PathWithinRoot（core 单源）。 }
function PathStartsWithRoot(const ARoot, APath: string): Boolean;
{ K2.2: 规范化前缀判定 core 单源委托（旧名保留一行转发一版本；
  语义冻结见 core path 门测 TestPathWithinRootK22）。 }
function PathWithinRoot(const ARoot, APath: string): Boolean;
{ R-G24 allowlist 匹配键判决（已定）：principal 精确（StrategyExec 先经
  ExecCommandPrincipal 取主名再调 CheckExecAllowlist 精确比对；全文与
  arity 前缀均非键——'ls -la /tmp' 由 'ls' 命中，'docker compose' 条目不命中
  'docker' 主名，见 ExecAllowlistKeyLocked）。 }
function CheckExecAllowlist(const Command: string;
  const Allowlist: TStringArray): Boolean;
function CheckExecDenylist(const Command: string;
  const Denylist: TStringArray): Boolean;
function CheckNetAllowlist(const CallInput: string;
  const Allowlist: TStringArray): Boolean;
function CheckNetDenylist(const CallInput: string;
  const Denylist: TStringArray): Boolean;
function HasCommandChain(const Input: string): Boolean;
{ R226：引号感知切段（仅全量返回 True 时调用方逐段复核；空段/未闭合引号/
  命令替换/反引号/单 &/重定向出现时整链保持拒）。 }
function TrySplitExecChain(const Input: string; out ASegments: TStringArray): Boolean;
function IsProtectedMetadataPath(const APath: string;
  const ProtectedNames: TStringArray): Boolean;

{ 从 Exec 输入提取命令主名：首 token；含路径时取 base。空输入 → '' }
function ExecCommandPrincipal(const Input: string): string; inline;
{ F-F 审批前缀归一纯面（opencode BashArity 最长前缀胜形，Pascal 纯面）：
  `docker compose up -d` → `docker compose`（arity 表命中），余者 principal；
  链式/空输入 → ''（调用方 fail-closed，不沉淀）。阈值表见实现节唯一出处。 }
function ExecApprovalPrefix(const Input: string): string;
{ F-F always 沉淀键：'exec:<prefix>'（prefix=ExecApprovalPrefix；空 prefix
  即 ''，调用方不沉淀）。精确键仍走 protocol.MakeApprovalKey（缺省保守不变）。
  R-G27 Always-scope（grok 两规则形）：harness-owned decision（前缀键只在同
  批准表内有效，不跨表）+ 同 vein 绑定（'exec:git push' 不覆 'exec:git pull'
  亦不覆 'exec:git'，越界即 miss，见 ExecAllowlistAlwaysBounded）。 }
function ExecAlwaysKey(const Input: string): string;
{ D35 高风险命令判定（纯函数；小写子串匹配，v1 模式集：rm -rf 系 / mkfs /
  dd 落盘 / fork 炸弹 / 关机重启 / drop database / Windows 高危集）。
  命中即须第二模型复核，且不得被 always 前缀免问（见 ExecAlwaysApplies）。 }
function IsHighRiskCommand(const ACmd: string): Boolean;
{ R-B34：always 前缀只覆盖非危险命令。危险命令即使有同前缀授权也必须重新
  经确认卡（危险级隐藏 always、默认拒绝），不得静默放行。 }
function ExecAlwaysApplies(const ACmd: string): Boolean;

{ D35 高风险模式集（纯字面量单源；tools.exec 兼容别名、测试共用）。 }
const
  kExecRiskRmRf = 'rm -rf';
  kExecRiskRmFr = 'rm -fr';
  kExecRiskRmRoot = 'rm -r /';
  kExecRiskRmRecursive = 'rm --recursive';
  kExecRiskMkfs = 'mkfs';
  kExecRiskDd = 'dd ';
  kExecRiskDdOf = 'of=';
  kExecRiskForkBomb = ':(){:|:&};:';
  kExecRiskShutdown = 'shutdown';
  kExecRiskPoweroff = 'poweroff';
  kExecRiskReboot = 'reboot';
  kExecRiskDropDb = 'drop database';
  kExecRiskDelS = 'del /s';
  kExecRiskDelF = 'del /f';
  kExecRiskFormat = 'format ';
  kExecRiskRemoveItem = 'remove-item';
  kExecRiskInvokeExpr = 'invoke-expression';
  kExecRiskIex = 'iex ';
  kExecRiskRdS = 'rd /s';

{ F-F：从工具输入 JSON 文本取 command/cmd 字段（ToolExec 同语义：
  command 优先，cmd 回退，缺失即 ''；解析失败即 '' fail-closed）。 }
function ExtractExecCommandLine(const AInputJson: string): string;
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
function GitCommandInfo(const ACommand: string): TGitCommandInfo; inline;

{ D-Deep8: git 调用风险分级（纯函数，无 IO）。薄包装 GitCommandInfo.Risk。
  grNotGit：命令主名非 git；grReadOnly：git 只读子命令精确命中 21 表
    + 无 GIT_QUERY_UNSAFE_OPTIONS 危险选项（含唯一缩写前缀 fail-closed）
    + 无任何全局参数重定向（-c/--config-env/--git-dir/--work-tree/-C 解析失败/
    未建模选项）；
  grUnsafe：其余全部（fail-closed）。
  锚 grok exec_risk.rs（SAFE_GIT_SUBCOMMANDS 21 动词 + GIT_QUERY_UNSAFE_OPTIONS
  + git_safe_query_verb_index 全局扫描）+ codex #39524。 }
function GitCommandRisk(const ACommand: string): TGitCommandRisk; inline;

{ D-Deep8: 单条 git 配置条目是否携带执行风险（纯字符串判定，无 IO——供上层
  有 IO 的扫描器逐条调用，锚 grok local_git_config_entry_is_exec）：
  - core.fsmonitor：值非布尔字面量（true/yes/on/1/false/no/off/0）→ 命令路径 → 风险
  - diff.external / diff.<x>.command|textconv|external → 风险
  - alias.<只读动词> 且值以 '!' 开头 → 风险（把只读动词遮蔽成 shell 命令）
  条目名大小写不敏感（git 语义），判定前小写化。 }
function GitConfigEntryIsExecRisk(const AName, AValue: string): Boolean; inline;

implementation

uses
  code888.shared.consent,
  code888.shared.redact;

var
  GStrategyTable: array of TStrategy;

{ ---- profile（词面单源 shared.permissionprofile；本单元保留公开转发） ---- }

function ParsePermissionProfile(const S: string): TPermissionProfile;
begin
  Result := code888.shared.permissionprofile.ParsePermissionProfile(S);
end;

function PermissionProfileToStr(const AProfile: TPermissionProfile): string;
begin
  Result := code888.shared.permissionprofile.PermissionProfileToStr(AProfile);
end;

function PermissionProfileWarning(const Ctx: TPermissionContext): string;
begin
  if Ctx.Profile <> ppUnspecified then
    Exit('');
  Result := 'permission profile unspecified (legacy semantics); ' +
    'set permission.profile explicitly, default tightens to read-only at ' +
    CODE888_PERMISSION_DEPRECATION_DUE;
end;

function PermissionNeedsConfirm(ADecisionNeedConfirm, ASpecNeedsConfirm,
  ATrusted: Boolean): Boolean;
begin
  Result := ADecisionNeedConfirm or (ASpecNeedsConfirm and not ATrusted);
end;

function EffectiveExecAllowlist(const AConfigured: TStringArray;
  AConfiguredPresent: Boolean; AProfile: TPermissionProfile): TStringArray;
var
  I: Integer;
begin
  if AConfiguredPresent then
    Exit(AConfigured);
  if AProfile in [ppWorkspace, ppFullAccess] then
  begin
    SetLength(Result, System.Length(kDefaultExecAllowlist));
    for I := 0 to High(kDefaultExecAllowlist) do
      Result[I] := kDefaultExecAllowlist[I];
  end
  else
    Result := nil;
end;

{ ---- K1.3a 外发脱敏（单源转发，正源见 shared.redact.SanitizeText） ---- }

function RedactSecrets(const S: string; out ACount: Integer): string;
begin
  Result := code888.shared.redact.SanitizeText(S, ACount);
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
begin
  Result := code888.shared.consent.ConsentLegible(ATitle, ABody);
end;

function ConsentCanAccept(AAllowed, ANeedConfirm, ALegiblePainted: Boolean): Boolean;
begin
  Result := code888.shared.consent.ConsentCanAccept(AAllowed, ANeedConfirm, ALegiblePainted);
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
  Result.Trusted := False;
  Result.Reason := 'PermissionDenied tool=' + Spec.Name +
    ' class=' + ClassStr + ': ' + Detail;
  Result.ProfileDeprecated := False;
  Result.Source := prsUnspecified;
  Result.Rule := Default(TPermRule);
end;

function AllowedOk: TPermissionDecision;
begin
  Result.Allowed := True;
  Result.NeedConfirm := False;
  Result.Trusted := False;
  Result.Reason := '';
  Result.ProfileDeprecated := False;
  Result.Source := prsUnspecified;
  Result.Rule := Default(TPermRule);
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

{ 写白名单根归一：绝对条目原样（归一由 CheckPath 内 PathWithinRoot 承担）；
  相对条目按逻辑根解析（config 写 'src' 即指根下 src——与 CheckPath 相对路径
  语义一致）。逻辑根空时相对条目无法锚定，按 CheckPath 无根语义退化为
  相对路径字面比较（PathNormalize 折叠后前缀），不抛异常。 }
function WriteAllowRoot(const AEntry, ALogicalRoot: string): string;
begin
  if Trim(AEntry) = '' then
    Exit('');
  if PathIsAbsolute(Trim(AEntry)) then
    Exit(Trim(AEntry));
  if Trim(ALogicalRoot) = '' then
    Exit(PathNormalize(Trim(AEntry)));
  Result := PathNormalize(PathJoin(PathNormalize(ALogicalRoot), PathNormalize(Trim(AEntry))));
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
  复杂命令统一拒，用户需拆成多次调用或显式批准。
  R226 注：本面保持朴素子串语义供非 full-access 档与 always 判定复用；
  full-access/bypass 的分段裁决走 TrySplitExecChain（引号感知）。 }
function HasCommandChain(const Input: string): Boolean;
begin
  Result := (Pos('&', Input) > 0) or (Pos('|', Input) > 0) or
    (Pos(';', Input) > 0) or
    (Pos('$(', Input) > 0) or (Pos('`', Input) > 0) or
    (Pos('>', Input) > 0);
end;

{ R226：引号感知的链段切分纯面。仅在引号外、以 ; / && / || / | / 换行切段；
  引号内分隔符不切；引号外段内 $(...)、反引号、单 &、> 出现、未闭合引号、
  空段（首尾/连续分隔符）任一命中 → False（整链保持 fail-closed 拒）。
  引号内 $(...) / > / 反引号不触发拒：双引号内的 $( 在 shell 仍展开，但该段
  整体只按 principal 裁决，与单条 `python3 -c "..."` 走单条裁决同语义
  （R226 单测中 `python3 -c "import sys; print(1)"` 已放行；真实模型命令
  多行脚本引号内出现 `$(` 形子串如 `' + '.join(...)` 不得误杀）。
  换行切段：模型验证链常用换行续接（`python3 -c "..."\necho ...`），
  换行在 shell 即命令分隔符，与 ; 同语义，逐段裁决后经壳 -c 跑整链。
  切得的段保留原文（含引号），供 StrategyExec 逐段复核 principal/denylist/
  git 风险门；执行层仍按整链经壳 `-c` 跑，不按段自编排。 }
function TrySplitExecChain(const Input: string; out ASegments: TStringArray): Boolean;
var
  I, N, Count: Integer;
  InS, InD: Boolean;
  Cur: string;
  function PushSeg: Boolean;
  begin
    if Trim(Cur) = '' then
    begin
      ASegments := nil;
      Exit(False);
    end;
    SetLength(ASegments, Count + 1);
    ASegments[Count] := Cur;
    Inc(Count);
    Cur := '';
    Result := True;
  end;
begin
  Result := True;
  ASegments := nil;
  Count := 0;
  InS := False;
  InD := False;
  Cur := '';
  N := Length(Input);
  I := 1;
  while I <= N do
  begin
    if InS then
    begin
      Cur := Cur + Input[I];
      if Input[I] = '''' then
        InS := False;
      Inc(I);
      Continue;
    end;
    if InD then
    begin
      Cur := Cur + Input[I];
      if Input[I] = '"' then
        InD := False;
      Inc(I);
      Continue;
    end;
    { R226b：双引号内 $(...)形子串不触发整链拒——切段器 above 已把双引号内容
      整体吞入 Cur（InD 分支不做 $ 判定），此为注释锚点：下面引号外 $ 判定仅在
      非引号区触发。单引号内 shell 不展开，双引号内展开但段只按 principal 裁决，
      与单条命令同语义（见上注释）。 }
    if Input[I] = '''' then
    begin
      InS := True;
      Cur := Cur + Input[I];
      Inc(I);
      Continue;
    end;
    if Input[I] = '"' then
    begin
      InD := True;
      Cur := Cur + Input[I];
      Inc(I);
      Continue;
    end;
    { 引号外：整链拒类元字符（单 & 与 && 区分见下；$( 与反引号与 > 恒拒）}
    if (Input[I] = '`') or (Input[I] = '>') then
    begin
      ASegments := nil;
      Exit(False);
    end;
    if (Input[I] = '$') and (I < N) and (Input[I + 1] = '(') then
    begin
      ASegments := nil;
      Exit(False);
    end;
    if (Input[I] = ';') or (Input[I] = #10) or (Input[I] = #13) then
    begin
      { R226b：换行与 ; 同为命令分隔符。#13 紧随的 #10（CRLF）由 PushSeg 的
        空段拒吸收？否——CRLF 会因空段整链拒；此处显式吞掉成对的 #13#10。 }
      if not PushSeg then
        Exit(False);
      Inc(I);
      if (Input[I - 1] = #13) and (I <= N) and (Input[I] = #10) then
        Inc(I);
      Continue;
    end;
    if Input[I] = '&' then
    begin
      if (I < N) and (Input[I + 1] = '&') then
      begin
        if not PushSeg then
          Exit(False);
        Inc(I, 2);
        Continue;
      end;
      ASegments := nil;
      Exit(False);
    end;
    if Input[I] = '|' then
    begin
      if (I < N) and (Input[I + 1] = '|') then
      begin
        if not PushSeg then
          Exit(False);
        Inc(I, 2);
      end
      else
      begin
        if not PushSeg then
          Exit(False);
        Inc(I);
      end;
      Continue;
    end;
    Cur := Cur + Input[I];
    Inc(I);
  end;
  if InS or InD then
  begin
    ASegments := nil;
    Exit(False);
  end;
  if not PushSeg then
    Exit(False);
  { Count>1 → True（多段链）；Count=1 → False 但 ASegments 留单段，调用方
    据此识别「分隔符仅在引号内」的单条命令、走单条裁决，不断链拒。 }
  Result := Count > 1;
end;

{ ExecCommandPrincipal 下沉 gitrisk 叶（B26 引号感知；本单元仅 inline 转发） }
function ExecCommandPrincipal(const Input: string): string; inline;
begin
  Result := code888.workspace.permission.gitrisk.ExecCommandPrincipal(Input);
end;

{ F-F：arity 表唯一出处（opencode arity.ts 最长前缀胜；Pascal 纯面）。
  两段式命令的第一段+第二段整体命中才归一（如 'docker compose'≠'docker run'）；
  单段命令（make/go/cargo…）取 principal 本身；未知两段取首段（保守，不误合）。 }
function ExecArityPrefix(const AFirst, ASecond: string): string;
var
  F, S: string;
begin
  F := LowerCase(AFirst);
  S := LowerCase(ASecond);
  if (F = 'docker') and (S = 'compose') then Exit('docker compose');
  if (F = 'git') and ((S = 'clone') or (S = 'push') or (S = 'pull') or
    (S = 'checkout') or (S = 'reset') or (S = 'clean')) then
    Exit('git ' + S);
  if (F = 'kubectl') and ((S = 'exec') or (S = 'delete') or (S = 'apply')) then
    Exit('kubectl ' + S);
  Result := AFirst;
end;

function ExecApprovalPrefix(const Input: string): string;
var
  Toks: TStringArray;
  P1, P2: string;
begin
  Result := '';
  if HasCommandChain(Input) then
    Exit;
  P1 := ExecCommandPrincipal(Input);
  if P1 = '' then
    Exit;
  Toks := code888.workspace.permission.gitrisk.ExecCommandTokens(Input);
  P2 := '';
  if Length(Toks) > 1 then
    P2 := Toks[1];
  Result := ExecArityPrefix(P1, P2);
end;

function ExecAlwaysKey(const Input: string): string;
var
  P: string;
begin
  P := ExecApprovalPrefix(Input);
  if P = '' then
    Exit('');
  Result := 'exec:' + LowerCase(P);
end;

{ ---- D35 高风险命令（单源；tools.exec 薄转发，TUI/runtime 共用） ---- }

{ H5（2026-11-26 全仓审查）：**先按 argv 判，再做子串兜底**。
  根因：本函数是纯子串匹配，而执行侧用 TokenizeCommandLine 得到的 argv 去跑。
  `r''m -rf /` 里 `rm` 被引号拆开 ⇒ 子串匹配不到 `rm -rf`，但 tokenize 后
  得到 [rm][-rf][/] ⇒ 实际执行 `rm -rf /`：第二模型复核被完全绕过。
  设计取舍：不能简单「tokenize 后 join 再跑子串」——那会把
  `echo "rm -rf"` 误判为高危（argv=[echo][rm -rf]，join 后命中）。故改为
  **按 argv 结构判**：只看 argv[0] 的程序名与其参数形态（rm + -rf/-fr/--recursive
  或目标为根、mkfs*、dd + of=、shutdown/poweroff/reboot、Windows 高风险命令）。
  子串兜底保留（覆盖 shell 复合串等 tokenizer 不展开的形态）。 }
{ H5 私有：引号感知的最小 tokenizer（**只在判风险用**，不参与执行）。
  为什么不复用 tools.exec.TokenizeCommandLine：依赖方向是 exec → permission，
  反向会把分层打穿。两处语义必须一致（都按 ' 与 " 去引号、空白切分、
  未闭合引号则整体作废），故此处保持与 exec 同形的实现，并由门测钉住
  两边对同一攻击样本给出同一切分。 }
function H5Tokenize(const S: string): TStringArray;
var
  I, N: Integer;
  C: Char;
  InS, InD: Boolean;
  Cur: string;
  HasToken: Boolean;
  procedure Push;
  begin
    if not HasToken then Exit;
    SetLength(Result, N + 1);
    Result[N] := Cur;
    Inc(N);
    Cur := '';
    HasToken := False;
  end;
begin
  Result := nil; N := 0; InS := False; InD := False; Cur := ''; HasToken := False;
  for I := 1 to Length(S) do
  begin
    C := S[I];
    if InS then
    begin
      if C = '''' then InS := False else begin Cur := Cur + C; HasToken := True; end;
      if not InS then HasToken := True;
    end
    else if InD then
    begin
      if C = '"' then InD := False else begin Cur := Cur + C; HasToken := True; end;
      if not InD then HasToken := True;
    end
    else
      case C of
        ' ', #9, #10, #13: Push;
        '''': begin InS := True; HasToken := True; end;
        '"': begin InD := True; HasToken := True; end;
      else begin Cur := Cur + C; HasToken := True; end;
      end;
  end;
  if InS or InD then begin Result := nil; Exit; end;
  Push;
end;

function IsHighRiskCommand(const ACmd: string): Boolean;
var
  L: string;
  Toks: TStringArray;
  P0: string;
  I: Integer;
  HasRecursive, HasForce, HasRootTarget, HasOf: Boolean;
begin
  L := LowerCase(Trim(ACmd));
  { 第一步：argv 结构判定（引号/转义拆分不影响程序名与参数识别）。 }
  Toks := H5Tokenize(ACmd);
  if Length(Toks) > 0 then
  begin
    P0 := LowerCase(Trim(Toks[0]));
    { 允许 `sudo`/`env` 等前缀：找到第一个非赋值、非 sudo 的 token 作为程序名。 }
    I := 0;
    while (I < Length(Toks)) and
      ((Toks[I] = '') or (Pos('=', Toks[I]) > 0) or
       (LowerCase(Toks[I]) = 'sudo') or (LowerCase(Toks[I]) = 'env')) do
      Inc(I);
    if I < Length(Toks) then
      P0 := LowerCase(Trim(Toks[I]));
    if P0 = 'rm' then
    begin
      HasRecursive := False;
      HasForce := False;
      HasRootTarget := False;
      for I := 1 to High(Toks) do
      begin
        if (Toks[I] = '-rf') or (Toks[I] = '-fr') or (Toks[I] = '-Rf') or
           (Toks[I] = '-rF') then
        begin
          HasRecursive := True;
          HasForce := True;
        end
        else if (Toks[I] = '--recursive') or (Toks[I] = '-r') or (Toks[I] = '-R') then
          HasRecursive := True
        else if (Toks[I] = '--force') or (Toks[I] = '-f') then
          HasForce := True
        else if (Toks[I] = '/') or (Toks[I] = '/*') then
          HasRootTarget := True;
        { 组合短旗标 -rfx 之类：含 r 与 f 即视作递归+强制。 }
        if (Length(Toks[I]) > 1) and (Toks[I][1] = '-') and (Toks[I][2] <> '-') then
        begin
          if (Pos('r', Toks[I]) > 0) or (Pos('R', Toks[I]) > 0) then HasRecursive := True;
          if Pos('f', Toks[I]) > 0 then HasForce := True;
        end;
      end;
      if HasRecursive and (HasForce or HasRootTarget) then
        Exit(True);
    end;
    if (P0 = 'mkfs') or (Pos('mkfs.', P0) = 1) then
      Exit(True);
    if (P0 = 'dd') or (P0 = '/bin/dd') then
    begin
      HasOf := False;
      for I := 1 to High(Toks) do
        if Pos('of=', LowerCase(Toks[I])) = 1 then
          HasOf := True;
      if HasOf then
        Exit(True);
    end;
    if (P0 = 'shutdown') or (P0 = 'poweroff') or (P0 = 'reboot') or
       (P0 = 'halt') or (P0 = 'init') then
      Exit(True);
    if (P0 = 'del') or (P0 = 'erase') then
    begin
      for I := 1 to High(Toks) do
        if Pos('/s', LowerCase(Toks[I])) = 1 then
          Exit(True);
    end;
    if P0 = 'rd' then
    begin
      for I := 1 to High(Toks) do
        if Pos('/s', LowerCase(Toks[I])) = 1 then
          Exit(True);
    end;
    if (P0 = 'format') or (P0 = 'remove-item') or (P0 = 'invoke-expression') or
       (P0 = 'iex') then
      Exit(True);
  end;
  Result :=
    (Pos(kExecRiskRmRf, L) > 0) or (Pos(kExecRiskRmFr, L) > 0) or
    (Pos(kExecRiskRmRoot, L) > 0) or (Pos(kExecRiskRmRecursive, L) > 0) or
    (Pos(kExecRiskMkfs, L) > 0) or
    ((Pos(kExecRiskDd, L) > 0) and (Pos(kExecRiskDdOf, L) > 0)) or
    (Pos(kExecRiskForkBomb, L) > 0) or
    (Pos(kExecRiskShutdown, L) > 0) or (Pos(kExecRiskPoweroff, L) > 0) or
    (Pos(kExecRiskReboot, L) > 0) or
    (Pos(kExecRiskDropDb, L) > 0) or
    { T5 Windows 高危集（fail-closed 方向：命中即复核；旧直通视为漏洞修复） }
    (Pos(kExecRiskDelS, L) > 0) or (Pos(kExecRiskDelF, L) > 0) or
    (Pos(kExecRiskFormat, L) > 0) or
    (Pos(kExecRiskRemoveItem, L) > 0) or
    (Pos(kExecRiskInvokeExpr, L) > 0) or (Pos(kExecRiskIex, L) > 0) or
    (Pos(kExecRiskRdS, L) > 0);
end;

function ExecAlwaysApplies(const ACmd: string): Boolean;
begin
  Result := not IsHighRiskCommand(ACmd);
end;

{ F-F：command/cmd 双键与 ToolExec 一致（exec.pas:444-452 同语义）；
  JSON 解析失败/非对象/空命令即 ''（调用方不沉淀，精确键仍走）。 }
function ExtractExecCommandLine(const AInputJson: string): string;
var
  Doc: IJsonDocument;
  V: TJsonValue;
begin
  Result := '';
  try
    if not TryJsonParse(AInputJson, Doc) then
      Exit;
    if not Assigned(Doc) then
      Exit;
    V := Doc.Root.ObjectGet('command');
    if V.IsValid and (V.Kind = jnkString) then
      Result := V.AsStr.ToString;
    if Result = '' then
    begin
      V := Doc.Root.ObjectGet('cmd');
      if V.IsValid and (V.Kind = jnkString) then
        Result := V.AsStr.ToString;
    end;
  except
    on E: TObject do
      Result := '';
  end;
end;

{ ---- D-Deep8: git 风险门（锚 grok exec_risk.rs + codex #39524） ---- }
{ gitrisk 叶薄转发（实现单源 gitrisk；签名恒同） }
function GitCommandInfo(const ACommand: string): TGitCommandInfo; inline;
begin
  Result := code888.workspace.permission.gitrisk.GitCommandInfo(ACommand);
end;

function GitCommandRisk(const ACommand: string): TGitCommandRisk; inline;
begin
  Result := code888.workspace.permission.gitrisk.GitCommandRisk(ACommand);
end;

function GitConfigEntryIsExecRisk(const AName, AValue: string): Boolean; inline;
begin
  Result := code888.workspace.permission.gitrisk.GitConfigEntryIsExecRisk(AName, AValue);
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

{ 从 CallInput 提取 scheme/host/port 三元组（R932 起只接受显式 scheme 的
  绝对 URL；JSON 信封 {"url":"..."} 先剥）。解析失败 -> Host=''。
  对照 codex HostApprovalKey(host,protocol,port)；authority 语义与 core
  http.base.TUrl.Parse 同形（由 R932 parity 门测钉住）。 }
{ 输入 → URL 原文：优先剥 JSON 信封 {"url":"..."}（fetch/strategynet 同形）。 }
function NetUrlTextFromInput(const AInput: string): string;
var
  S, UrlField: string;
begin
  S := Trim(AInput);
  if (S <> '') and (Pos('{', S) = 1) then
    if TryJsonStrField(S, 'url', UrlField) and (UrlField <> '') then
      S := UrlField;
  Result := S;
end;

{ R932：authority 解析按 RFC 3986 重写，并与传输面 core TUrl.Parse 逐步同形：
  先定位 authority（到首个 / ? #），再取**最后一个** '@' 剥 userinfo，之后才
  拆 host:port（IPv6 走方括号）。旧手写解析先按 ':' + 数字拆端口，把
  `https://allowed.com:443@evil.com/` 判成 host=allowed.com，而传输按 RFC
  连到 evil.com——allowlist 与 DNS 后验被同时借道；数字密码
  `user:123@allowed.com` 反向把 host 误判成 user；`[2001:db8::1]` 的冒号
  被当端口分隔。本单元不能 uses core.http（模块边界），故保留纯实现，
  由门测 `R932 parser matches transport` 对 core TUrl.Parse 做逐 URL 对账，
  任何漂移即红。仅接受显式 scheme 的绝对 URL；无 scheme/坏端口 → 全空。 }
function NetEndpointFromInput(const CallInput: string): TNetEndpoint;
var
  S, Rest, Authority, HostPort, PortStr: string;
  Ep: TNetEndpoint;
  SchemeEnd, Stop, I, AtPos, ColonPos, RB: Integer;
  PortVal: Int64;
begin
  Result := Default(TNetEndpoint);
  S := NetUrlTextFromInput(CallInput);
  if S = '' then
    Exit;
  SchemeEnd := Pos('://', S);
  if SchemeEnd = 0 then
    Exit;
  Ep := Default(TNetEndpoint);
  Ep.Scheme := LowerCase(Copy(S, 1, SchemeEnd - 1));
  Rest := Copy(S, SchemeEnd + 3, MaxInt);
  { authority 到首个 / ? # }
  Stop := 0;
  for I := 1 to Length(Rest) do
    if Rest[I] in ['/', '?', '#'] then
    begin
      Stop := I;
      Break;
    end;
  if Stop > 0 then
    Authority := Copy(Rest, 1, Stop - 1)
  else
    Authority := Rest;
  { RFC 3986：最后一个 '@' 之前是 userinfo }
  AtPos := 0;
  for I := 1 to Length(Authority) do
    if Authority[I] = '@' then
      AtPos := I;
  if AtPos > 0 then
    HostPort := Copy(Authority, AtPos + 1, MaxInt)
  else
    HostPort := Authority;
  if HostPort = '' then
    Exit;
  PortStr := '';
  if HostPort[1] = '[' then
  begin
    RB := Pos(']', HostPort);
    if RB = 0 then
      Exit;
    Ep.Host := LowerCase(Copy(HostPort, 2, RB - 2));
    if RB < Length(HostPort) then
    begin
      if HostPort[RB + 1] <> ':' then
        Exit;
      PortStr := Copy(HostPort, RB + 2, MaxInt);
    end;
  end
  else
  begin
    ColonPos := Pos(':', HostPort);
    if ColonPos > 0 then
    begin
      Ep.Host := LowerCase(Copy(HostPort, 1, ColonPos - 1));
      PortStr := Copy(HostPort, ColonPos + 1, MaxInt);
    end
    else
      Ep.Host := LowerCase(HostPort);
  end;
  if Ep.Host = '' then
    Exit;
  if PortStr <> '' then
  begin
    { 与 core ParseUrlPort 同界：纯数字 0..65535；坏端口整条 URL 不可用。 }
    if Length(PortStr) > 5 then
      Exit;
    PortVal := 0;
    for I := 1 to Length(PortStr) do
    begin
      if not (PortStr[I] in ['0'..'9']) then
        Exit;
      PortVal := PortVal * 10 + (Ord(PortStr[I]) - Ord('0'));
    end;
    if PortVal > 65535 then
      Exit;
    if PortVal > 0 then
      Ep.Port := IntToStr(PortVal);
  end;
  Result := Ep;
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
  Colon, Slashes, J, LastColon, P, PortVal: Integer;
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
  { R932：IPv6 条目支持 `[addr]` / `[addr]:port`（推荐显式方括号）；
    裸 IPv6（多个冒号）按整串 host 处理，端口须用方括号形式。
    旧实现按第一个 ':' 拆端口，`[2001:db8::1]` 会被拆成 host=`[`。 }
  if (EHost <> '') and (EHost[1] = '[') then
  begin
    Colon := Pos(']', EHost);
    if Colon = 0 then
      Exit;
    EPort := '';
    if Colon < Length(EHost) then
    begin
      if EHost[Colon + 1] <> ':' then
        Exit;
      EPort := Copy(EHost, Colon + 2, MaxInt);
      if EPort = '' then
        Exit;
    end;
    EHost := Copy(EHost, 2, Colon - 2);
  end
  else
  begin
    LastColon := 0;
    for J := 1 to Length(EHost) do
      if EHost[J] = ':' then
        LastColon := J;
    if (LastColon > 0) and (LastColon <> Pos(':', EHost)) then
      EPort := ''  { 多个冒号 = 裸 IPv6，整串为 host }
    else if LastColon > 0 then
    begin
      EPort := Copy(EHost, LastColon + 1, MaxInt);
      if EPort = '' then
        Exit;
      EHost := Copy(EHost, 1, LastColon - 1);
    end;
  end;
  { 条目端口必须与 endpoint 同界：1..5 位十进制且 ≤65535；坏端口整条条目不
    参与匹配（不得把 `host:` / `host:abc` 静默降级成 host-only 的宽松匹配）。 }
  if EPort <> '' then
  begin
    if Length(EPort) > 5 then
      Exit;
    PortVal := 0;
    for P := 1 to Length(EPort) do
    begin
      if not (EPort[P] in ['0'..'9']) then
        Exit;
      PortVal := PortVal * 10 + (Ord(EPort[P]) - Ord('0'));
    end;
    if PortVal > 65535 then
      Exit;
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
  { H13（2026-11-26 全仓审查）：**IPv4-mapped IPv6 必须先解映射再判**。
    `::ffff:127.0.0.1` 解析为 00..00 FF FF 7F 00 00 01 —— 下面所有原生分支
    都不命中（不是全 0 环回、不是 fe80/fc00/ff/2001:db8），于是被判成公网放行。
    攻击面：`http://[::ffff:169.254.169.254]/` 直接读云元数据；攻击者域名
    返回 AAAA `::ffff:10.x` 时 DNS 后验同样放行。修法：识别 v4-mapped 前缀
    （B[0..9]=0 且 B[10..11]=$FF）后复用 IPv4 判定，语义与 v4 完全一致。 }
  if (B[0] = 0) and (B[1] = 0) and (B[2] = 0) and (B[3] = 0) and
     (B[4] = 0) and (B[5] = 0) and (B[6] = 0) and (B[7] = 0) and
     (B[8] = 0) and (B[9] = 0) and (B[10] = $FF) and (B[11] = $FF) then
  begin
    { 取出内嵌的 4 字节，走与 IPv4 分支同一判据（单源，不复制规则表）。 }
    Octs := nil;
    SetLength(Octs, 4);
    Octs[0] := B[12];
    Octs[1] := B[13];
    Octs[2] := B[14];
    Octs[3] := B[15];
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
begin
  Result := NetEndpointFromInput(AUrl);
  if (Result.Scheme <> 'http') and (Result.Scheme <> 'https') then
    Result := Default(TNetEndpoint);
end;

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
  Result.Source := prsUnspecified;
  Result.RuleId := '';
end;

function MakePermRuleSource(const ATool, AMatch: string;
  ADecision: TPermRuleDecision; ASource: TPermRuleSource): TPermRule;
begin
  Result := MakePermRule(ATool, AMatch, ADecision);
  Result.Source := ASource;
end;

function PermRuleSourceName(const R: TPermRule): string;
begin
  Result := code888.permission.policy.PermRuleSourceToStr(R.Source);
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

function TryParsePermRuleText(const ALine: string;
  out ARule: TPermRule): Boolean;
var
  L, LDecision, LTool, LRest, LMatch: string;
  LP: Integer;
  LSrc: TPermRuleSource;
begin
  ARule := Default(TPermRule);
  ARule.Source := prsUser;
  L := Trim(ALine);
  if L = '' then
    Exit(False);
  { F01: 可选来源前缀（requirements/managed/user/project/session） }
  LP := Pos(' ', L);
  if LP = 0 then
    Exit(False);
  LSrc := code888.permission.policy.ParsePermRuleSource(Copy(L, 1, LP - 1));
  if LSrc <> prsUnspecified then
  begin
    ARule.Source := LSrc;
    L := Trim(Copy(L, LP + 1, MaxInt));
    LP := Pos(' ', L);
    if LP = 0 then
      Exit(False);
    LDecision := Copy(L, 1, LP - 1);
    L := Trim(Copy(L, LP + 1, MaxInt));
  end
  else
  begin
    LDecision := Copy(L, 1, LP - 1);
    L := Trim(Copy(L, LP + 1, MaxInt));
  end;
  { decision }
  if LDecision = 'allow' then
    ARule.Decision := prdAllow
  else if LDecision = 'deny' then
    ARule.Decision := prdDeny
  else if LDecision = 'confirm' then
    ARule.Decision := prdConfirm
  else
    Exit(False);
  { tool token }
  LP := Pos(' ', L);
  if LP = 0 then
  begin
    LTool := L;
    LRest := '';
  end
  else
  begin
    LTool := Copy(L, 1, LP - 1);
    LRest := Trim(Copy(L, LP + 1, MaxInt));
  end;
  if LTool = '' then
    Exit(False);
  ARule.Tool := LTool;
  { match：可省略（= '*'），可引号包裹 }
  if LRest = '' then
    LMatch := '*'
  else if (Length(LRest) >= 2) and (LRest[1] = '"') and
    (LRest[Length(LRest)] = '"') then
  begin
    LMatch := Copy(LRest, 2, Length(LRest) - 2);
    if Pos('"', LMatch) > 0 then
      Exit(False);
  end
  else if LRest[1] = '"' then
    Exit(False)  { 起始引号但未闭合 }
  else if Pos(' ', LRest) > 0 then
    Exit(False)
  else
    LMatch := LRest;
  ARule.Match := LMatch;
  Result := True;
end;

function StripProjectRules(const AMerged, AProject: TPermRuleArray):
  TPermRuleArray;
var
  I, J: Integer;
  LUsed: array of Boolean;
  LDrop: Boolean;
begin
  Result := nil;
  SetLength(LUsed, System.Length(AProject));
  for I := 0 to High(AMerged) do
  begin
    LDrop := False;
    for J := 0 to High(AProject) do
      if (not LUsed[J]) and (AProject[J].Tool = AMerged[I].Tool) and
        (AProject[J].Match = AMerged[I].Match) and
        (AProject[J].Decision = AMerged[I].Decision) then
      begin
        LUsed[J] := True;
        LDrop := True;
        Break;
      end;
    if not LDrop then
    begin
      System.SetLength(Result, System.Length(Result) + 1);
      Result[System.Length(Result) - 1] := AMerged[I];
    end;
  end;
end;

function AppendRules(const ABase, AExtra: TPermRuleArray): TPermRuleArray;
var
  I: Integer;
begin
  Result := Copy(ABase, 0, System.Length(ABase));
  for I := 0 to High(AExtra) do
  begin
    System.SetLength(Result, System.Length(Result) + 1);
    Result[System.Length(Result) - 1] := AExtra[I];
  end;
end;

function ProjectRuleAcceptText(const ARule: TPermRule): string;
begin
  { 复用 PermRuleToStr 行协议，不另造一套格式。 }
  Result := PermRuleToStr(ARule);
end;

var
  GProjectConfigPath: string = '';

procedure SetProjectConfigPath(const APath: string);
begin
  GProjectConfigPath := APath;
end;

function ProjectConfigPath: string;
begin
  Result := GProjectConfigPath;
end;

procedure ClassifyProjectRules(const ARules: TPermRuleArray;
  const AAccepted: TPermRuleArray; out AEffective: TPermRuleArray;
  out ANeedAccept: TPermRuleArray);
var
  I, J: Integer;
  LAlready: Boolean;
begin
  AEffective := nil;
  ANeedAccept := nil;
  for I := 0 to High(ARules) do
  begin
    if ARules[I].Decision <> prdAllow then
    begin
      { 收紧：无条件生效（来源固定 project，供 explain/审计）。 }
      System.SetLength(AEffective, System.Length(AEffective) + 1);
      AEffective[System.Length(AEffective) - 1] := ARules[I];
      AEffective[System.Length(AEffective) - 1].Source := prsProject;
      Continue;
    end;
    { 放宽：只有用户已接受过同一条（Tool+Match 精确）才生效。 }
    LAlready := False;
    for J := 0 to High(AAccepted) do
      if (AAccepted[J].Tool = ARules[I].Tool) and
        (AAccepted[J].Match = ARules[I].Match) then
      begin
        LAlready := True;
        Break;
      end;
    if LAlready then
    begin
      System.SetLength(AEffective, System.Length(AEffective) + 1);
      AEffective[System.Length(AEffective) - 1] := ARules[I];
      AEffective[System.Length(AEffective) - 1].Source := prsProject;
    end
    else
    begin
      System.SetLength(ANeedAccept, System.Length(ANeedAccept) + 1);
      ANeedAccept[System.Length(ANeedAccept) - 1] := ARules[I];
      ANeedAccept[System.Length(ANeedAccept) - 1].Source := prsProject;
    end;
  end;
end;

function TryParsePermRuleLines(const ALines: TStringArray;
  out ARules: TPermRuleArray; out ABadLine: Integer): Boolean;
var
  I, LN: Integer;
  R: TPermRule;
begin
  ARules := nil;
  ABadLine := 0;
  LN := 0;
  for I := 0 to High(ALines) do
  begin
    if Trim(ALines[I]) = '' then
      Continue;
    LN := LN + 1;
    if not TryParsePermRuleText(ALines[I], R) then
    begin
      ABadLine := I + 1;
      Exit(False);
    end;
    System.SetLength(ARules, System.Length(ARules) + 1);
    ARules[System.Length(ARules) - 1] := R;
  end;
  Result := True;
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

function CanonicalPermPath(const APath, ALogicalRoot: string): string;
var
  LPath, LRoot, LRel: string;
begin
  Result := '';
  LPath := Trim(APath);
  if LPath = '' then
    Exit;
  LPath := PathNormalize(LPath);
  if LPath = '' then
    Exit;
  LRoot := Trim(ALogicalRoot);
  if LRoot <> '' then
  begin
    LRoot := PathNormalize(LRoot);
    if (LRoot <> '') and PathIsAbsolute(LPath) and
      PathWithinRoot(LRoot, LPath) then
    begin
      LRel := PathRelative(LRoot, LPath);
      if LRel = '' then
        Exit('.');
      Exit(LRel);
    end;
  end;
  Result := LPath;
end;

function PermSubjectTextRoot(const Spec: TToolSpec; const ACallInput,
  ALogicalRoot: string): string;
var
  LCtx: TPermissionContext;
  LPath: string;
begin
  case Spec.Class_ of
    pcExec:
      begin
        LCtx := DefaultPermissionContext;
        LCtx.CallInput := ACallInput;
        Result := ExecInputCandidate(Spec, LCtx);
      end;
    pcRead, pcWrite:
      begin
        LCtx := DefaultPermissionContext;
        LCtx.CallInput := ACallInput;
        LPath := PathCandidate(Spec, LCtx);
        Result := CanonicalPermPath(LPath, ALogicalRoot);
      end;
    pcNet:
      Result := NetEndpointToStr(NetEndpointFromInput(ACallInput));
  else
    Result := Spec.Name;
  end;
end;

function PermSubjectText(const Spec: TToolSpec; const ACallInput: string): string;
begin
  Result := PermSubjectTextRoot(Spec, ACallInput, '');
end;

function PermCallKey(const Spec: TToolSpec; const ACallInput: string): string;
begin
  Result := Spec.Name + '|' + PermSubjectText(Spec, ACallInput);
end;

{ R-B39：规则里的绝对路径前缀也要归一——用户写
  `<root>/out.txt` 而调用是 `./out.txt` 时，主体已归一成 `out.txt`，
  规则若原样比较就永远失配。此处把命中的“根+分隔符”前缀裁掉，通配串
  （`/ws/*.txt` → `*.txt`）自然随之对齐。纯字符串前缀裁剪，零 IO。 }
function CanonicalRuleMatch(const AMatch, ALogicalRoot: string): string;
var
  LRoot: string;
begin
  Result := AMatch;
  LRoot := Trim(ALogicalRoot);
  if (LRoot = '') or (AMatch = '') then
    Exit;
  LRoot := PathNormalize(LRoot);
  if LRoot = '' then
    Exit;
  if System.Copy(AMatch, 1, System.Length(LRoot) + 1) = LRoot + '/' then
    Result := System.Copy(AMatch, System.Length(LRoot) + 2, MaxInt);
end;

function RuleMatches(const R: TPermRule; const Spec: TToolSpec;
  const Subject: string): Boolean;
begin
  if (R.Tool <> '') and not PermWildcardMatch(R.Tool, Spec.Name, False) then
    Exit(False);
  if R.Match <> '' then
  begin
    if not PermWildcardMatch(R.Match, Subject, True) then
      Exit(False);
  end;
  Result := True;
end;

function RuleMatchesRoot(const R: TPermRule; const Spec: TToolSpec;
  const Subject, ALogicalRoot: string): Boolean;
var
  LMatch: string;
begin
  if (R.Tool <> '') and not PermWildcardMatch(R.Tool, Spec.Name, False) then
    Exit(False);
  if R.Match = '' then
    Exit(True);
  if PermWildcardMatch(R.Match, Subject, True) then
    Exit(True);
  LMatch := CanonicalRuleMatch(R.Match, ALogicalRoot);
  Result := (LMatch <> R.Match) and PermWildcardMatch(LMatch, Subject, True);
end;

function RuleRank(ADecision: TPermRuleDecision): Integer;
begin
  case ADecision of
    prdDeny: Result := 3;
    prdConfirm: Result := 2;
    prdAllow: Result := 1;
    else Result := 0;
  end;
end;

function EvalPermRulesEx(const Spec: TToolSpec; const Ctx: TPermissionContext;
  out ADecision: TPermRuleDecision; out ASource: TPermRuleSource;
  out ARule: TPermRule): Boolean;
var
  I, LRank, LBest, LPri, LBestPri: Integer;
  Subject: string;

  procedure Consider(const R: TPermRule);
  var
    Rank, Pri: Integer;
  begin
    Rank := RuleRank(R.Decision);
    Pri := code888.permission.policy.PermRuleSourcePriority(R.Source);
    if (not Result) or (Rank > LBest) or
       ((Rank = LBest) and (Pri >= LBestPri)) then
    begin
      Result := True;
      LBest := Rank;
      LBestPri := Pri;
      ADecision := R.Decision;
      ASource := R.Source;
      ARule := R;
    end;
  end;

begin
  Result := False;
  ADecision := prdDeny;
  ASource := prsUnspecified;
  ARule := Default(TPermRule);
  LBest := 0;
  LBestPri := 0;
  if (Length(Ctx.Rules) = 0) and (Length(Ctx.Learned) = 0) then
    Exit;
  Subject := PermSubjectTextRoot(Spec, Ctx.CallInput, Ctx.LogicalRoot);
  for I := 0 to High(Ctx.Rules) do
    if RuleMatchesRoot(Ctx.Rules[I], Spec, Subject, Ctx.LogicalRoot) then
      Consider(Ctx.Rules[I]);
  for I := 0 to High(Ctx.Learned) do
    if RuleMatchesRoot(Ctx.Learned[I], Spec, Subject, Ctx.LogicalRoot) then
      Consider(Ctx.Learned[I]);
end;

function EvalPermRules(const Spec: TToolSpec; const Ctx: TPermissionContext;
  out ADecision: TPermRuleDecision): Boolean;
var
  LSrc: TPermRuleSource;
  LRule: TPermRule;
begin
  Result := EvalPermRulesEx(Spec, Ctx, ADecision, LSrc, LRule);
end;

procedure LearnPermRuleSource(var Ctx: TPermissionContext;
  const ATool, AMatch: string; ADecision: TPermRuleDecision;
  ASource: TPermRuleSource);
var
  I: Integer;
begin
  for I := 0 to High(Ctx.Learned) do
    if (LowerCase(Ctx.Learned[I].Tool) = LowerCase(ATool)) and
       (Ctx.Learned[I].Match = AMatch) then
    begin
      Ctx.Learned[I].Decision := ADecision;
      Ctx.Learned[I].Source := ASource;
      Exit;
    end;
  SetLength(Ctx.Learned, Length(Ctx.Learned) + 1);
  Ctx.Learned[High(Ctx.Learned)] :=
    MakePermRuleSource(ATool, AMatch, ADecision, ASource);
end;

procedure LearnPermRule(var Ctx: TPermissionContext;
  const ATool, AMatch: string; ADecision: TPermRuleDecision);
begin
  LearnPermRuleSource(Ctx, ATool, AMatch, ADecision, prsSession);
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
  P, PAbs: string;
  I: Integer;
begin
  if not Ctx.Trusted then
  begin
    Result := Denied(Spec, 'Write', 'not trusted');
    Exit;
  end;
  P := PathCandidate(Spec, Ctx);
  { R-B32：先把相对目标解析到逻辑根，再做白名单前缀判定。
    旧实现对相对 P 直接 CheckPath(allowRoot, P)，CheckPath 会把 P 再
    拼到 allowRoot 后面 → '/ws/allowed/blocked/bad.txt' 恒命中第一条
    白名单，相对路径写入完全绕过收窄（真 LLM 实测 blocked/bad.txt 落盘）。 }
  PAbs := P;
  if (P <> '') and (Ctx.LogicalRoot <> '') and not PathIsAbsolute(P) then
    PAbs := PathNormalize(PathJoin(PathNormalize(Ctx.LogicalRoot), P));
  if P = '' then
    Result := Denied(Spec, 'Write', 'empty path')
  else if not CheckPath(Ctx.LogicalRoot, Ctx.CanonicalRoot, PAbs) then
    { D33 越界门（同 StrategyRead）：开时转确认，默认关。 }
    if Ctx.ExternalAsk then
      Result := ExternalConfirm(Spec, 'Write', 'path outside logical_root: ' + P)
    else
      Result := Denied(Spec, 'Write', 'path outside logical_root: ' + P)
  else if IsProtectedMetadataPath(PAbs, Ctx.ProtectedMetadataNames) then
    Result := Denied(Spec, 'Write', 'protected metadata path: ' + P)
  else if Length(Ctx.WriteAllowlist) > 0 then
  begin
    { D-Deep7: workspace 档写白名单（绝对路径前缀）。命中任一前缀即放行；
      空表=根内全量（未启用 / full-access 语义）。对照 codex writable_roots。
      白名单条目按相对逻辑根解析：相对条目先接 LogicalRoot 再归一（与 CheckPath
      相对路径语义一致——config 写 'src' 即指根下 src，不因条目相对被 CheckPath
      当 cwd 相对而误拒）。绝对条目原样归一。 }
    for I := 0 to High(Ctx.WriteAllowlist) do
      if (Ctx.WriteAllowlist[I] <> '') and
         CheckPath(WriteAllowRoot(Ctx.WriteAllowlist[I], Ctx.LogicalRoot),
           PAbs) then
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
  { R226：链逐段裁决临时面（full-access/bypass 档专用） }
  LChain: TStringArray;
  LSeg: string;
  LSegPrincipal: string;
  LSegInfo: TGitCommandInfo;
  LI: Integer;
  { R226：单段（分隔符仅在引号内）时跳过朴素子串链拒、走单条裁决 }
  LSingleSeg: Boolean;
begin
  { 命令主名来自 Input/CallInput（D25 工具名恒为 Exec）。
    绝不把 Spec.Name 当白名单键——裁决不看工具名。 }
  Source := ExecInputCandidate(Spec, Ctx);
  { R183：MCP 结构化工具（server__tool）不是 shell 命令；Spec.Input 是
    JSON Schema，不能拿它过 command allowlist。full-access/bypass/trusted
    放行，其余走确认门（Caps.NeedsConfirm 仍在）。 }
  if (Pos('__', Spec.Name) > 0) and
     (Pos('"command"', Source) = 0) and (Pos('"cmd"', Source) = 0) then
  begin
    if (Ctx.Profile = ppFullAccess) or (Ctx.Mode = pmBypass) or Ctx.Trusted then
      Result := AllowedOk
    else
      Result := ExternalConfirm(Spec, 'Exec', 'MCP structured tool');
    Exit;
  end;
  LSingleSeg := False;
  { R226：full-access/bypass 链逐段裁决（用户裁决）。
    仅当切段成功（引号感知；$(/反引号/单&/>/空段/未闭合引号整链拒）时逐段过
    本档既有门：principal 空→拒、denylist 命中→整链拒并具名、git 风险段→
    NeedConfirm（并入整链 verdict；bypass 由 Decide 后处理清确认位，与单条同语义）。
    白名单在本档本就不生效（R202），段内不引入。
    其余档（workspace/read-only/unspecified）保持整链拒，语义不变。 }
  if (Ctx.Profile = ppFullAccess) or (Ctx.Mode = pmBypass) then
  begin
    if TrySplitExecChain(Source, LChain) then
    begin
      Result := AllowedOk;
      for LI := 0 to High(LChain) do
      begin
        LSeg := LChain[LI];
        LSegPrincipal := ExecCommandPrincipal(LSeg);
        if LSegPrincipal = '' then
        begin
          Result := Denied(Spec, 'Exec',
            'command chain segment empty principal: ' + Trim(LSeg));
          Exit;
        end;
        if CheckExecDenylist(LSegPrincipal, Ctx.ExecDenylist) then
        begin
          Result := Denied(Spec, 'Exec',
            'command chain segment in denylist: ' + LSegPrincipal +
            ' in ' + Trim(LSeg));
          Exit;
        end;
        if LSegPrincipal = 'git' then
        begin
          LSegInfo := GitCommandInfo(LSeg);
          case LSegInfo.Risk of
            code888.workspace.permission.gitrisk.grUnsafe:
              begin
                Result.NeedConfirm := True;
                Result.Reason := 'git command requires confirmation (D-Deep8): ' +
                  Trim(LSeg);
              end;
            code888.workspace.permission.gitrisk.grReadOnly:
              if (LSegInfo.CTarget <> '') and
                (GitTargetStatus(Ctx, LSegInfo.CTarget) <> gcsClean) then
              begin
                Result.NeedConfirm := True;
                Result.Reason := 'git repo config not scanned clean (D-Deep8): ' +
                  Trim(LSeg);
              end
              else if (LSegInfo.CTarget = '') and (Ctx.GitConfigStatus <> gcsClean) then
              begin
                Result.NeedConfirm := True;
                Result.Reason := 'git repo config not scanned clean (D-Deep8): ' +
                  Trim(LSeg);
              end;
            code888.workspace.permission.gitrisk.grNotGit:
              ;
          end;
        end;
      end;
      { 链放行（或待确认）：无段级拒绝时整链 AllowedOk（git 风险段的
        NeedConfirm 已并入 Result），执行层凭 AllowExecChain 位经壳跑整链。 }
      Exit;
    end
    else if LChain <> nil then
      { 单段：分隔符仅在引号内（如 python3 -c "...;..."）→ 走下方单条裁决，
        跳过朴素子串链拒。 }
      LSingleSeg := True;
  end;
  { 命令链 fail-closed：含 &/;/|/$()/`/ > → 拒（不拆解每段；& 蕴含 &&） }
  if HasCommandChain(Source) and not LSingleSeg then
    Result := Denied(Spec, 'Exec', 'command chain not allowed: ' + Source)
  else
  begin
    Cmd := ExecCommandPrincipal(Source);
    if Cmd = '' then
      Result := Denied(Spec, 'Exec', 'empty command')
    else if CheckExecDenylist(Cmd, Ctx.ExecDenylist) then
      Result := Denied(Spec, 'Exec', 'command in denylist: ' + Cmd)
    else if (Ctx.Profile <> ppFullAccess) and
      (not CheckExecAllowlist(Cmd, Ctx.ExecAllowlist)) then
      { R202：full-access 是文档定义的“最松档”（full-access + sandbox=none），
        不能再被默认命令白名单挡住；workspace/read-only 语义不变。命令链/
        denylist/git 风险门仍在其前/其后生效。 }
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
          code888.workspace.permission.gitrisk.grUnsafe:
            begin
              Result.NeedConfirm := True;
              Result.Reason := 'git command requires confirmation (D-Deep8): ' +
                Source;
            end;
          code888.workspace.permission.gitrisk.grReadOnly:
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
          code888.workspace.permission.gitrisk.grNotGit:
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

function DecideCore(const Spec: TToolSpec; const Ctx: TPermissionContext): TPermissionDecision;
var
  S: TStrategy;
  Bad: Boolean;
  RDec: TPermRuleDecision;
  RSrc: TPermRuleSource;
  RRule: TPermRule;
  { D-Deep7: profile 派生后的生效上下文（记录拷贝：profile 主导 Trusted） }
  C: TPermissionContext;
begin
  Result.Allowed := False;
  Result.NeedConfirm := False;
  Result.Reason := '';
  Result.Source := prsUnspecified;
  Result.Rule := Default(TPermRule);
  { K1.1: 缺键告警纯标志（裁决零变化；全 Exit 路径携带，全记录覆写点回填） }
  Result.ProfileDeprecated := Ctx.Profile = ppUnspecified;
  Result.Trusted := Ctx.Trusted;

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
  { R-B20：提前派生信任位（仅 Trusted；WriteAllowlist 清空保留在原派生块
    以维持裁决顺序），使 --allow override / 规则层 allow 早退路径也携带
    正确 Trusted（否则 full-access + 规则 allow 早退 → 工具 capability 仍
    要求确认，与契约 §4.7 冲突）。 }
  case C.Profile of
    ppWorkspace, ppFullAccess:
      C.Trusted := True;
    ppReadOnly:
      C.Trusted := False;
    else
      ;
  end;
  Result.Trusted := C.Trusted;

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
    Result.Trusted := C.Trusted;
    Result.Reason := '';
    Exit;
  end;

  { D33: 规则层——静态 Rules + Learned 拼接，last-match-wins。
    deny → 拒绝；confirm → 放行待确认；allow → 仍受档位底线约束
    （read-only 档 Write/Exec/Net 不得被规则放宽），过线即放行。
    顺序在 M11 override 之后、档位之前：显式 --allow/--deny 最高，
    规则高于 class 策略，档位是不可放宽的底。 }
  if EvalPermRulesEx(Spec, C, RDec, RSrc, RRule) then
  begin
    case RDec of
      prdDeny:
        begin
          Result := Denied(Spec, PermissionClassToStr(Spec.Class_),
            'matched deny rule');
          Result.ProfileDeprecated := C.Profile = ppUnspecified;
          Result.Source := RSrc;
          Result.Rule := RRule;
          Exit;
        end;
      prdConfirm:
        begin
          Result.Allowed := True;
          Result.NeedConfirm := True;
          Result.Reason := 'PermissionConfirm tool=' + Spec.Name +
            ': matched confirm rule';
          Result.Source := RSrc;
          Result.Rule := RRule;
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
          Result.Trusted := C.Trusted;
          Result.ProfileDeprecated := C.Profile = ppUnspecified;
          Result.Source := RSrc;
          Result.Rule := RRule;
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
  { R-B20：profile 派生后的信任位回填（ppWorkspace/ppFullAccess → True）。 }
  Result.Trusted := C.Trusted;

  S := GetStrategy(Spec.Class_);
  if S.Func = nil then
  begin
    Result.Reason := 'PermissionDenied tool=' + Spec.Name +
      ' class=' + PermissionClassToStr(Spec.Class_) + ': unknown class';
    Exit;
  end;

  Result := S.Func(Spec, C);
  { R-B20：策略函数自建 verdict（AllowedOk 默认 Trusted=False），此处回填
    生效档位信任位，供确认门豁免工具 capability NeedsConfirm。 }
  Result.Trusted := C.Trusted;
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

{ F01：accept-edits 只自动放行根内、非受保护元数据的写；越界/受保护路径
  仍走原裁决（越界默认拒，受保护恒拒）。 }
function WriteTargetInsideRoot(const Spec: TToolSpec;
  const Ctx: TPermissionContext): Boolean;
var
  P, PAbs: string;
begin
  Result := False;
  P := PathCandidate(Spec, Ctx);
  if P = '' then
    Exit;
  PAbs := P;
  if (Ctx.LogicalRoot <> '') and not PathIsAbsolute(P) then
    PAbs := PathNormalize(PathJoin(PathNormalize(Ctx.LogicalRoot), P));
  Result := CheckPath(Ctx.LogicalRoot, Ctx.CanonicalRoot, PAbs) and
    (not IsProtectedMetadataPath(PAbs, Ctx.ProtectedMetadataNames));
end;

function Decide(const Spec: TToolSpec; const Ctx: TPermissionContext): TPermissionDecision;
var
  C: TPermissionContext;
begin
  C := Ctx;
  { bypass：只保留 deny 规则与策略层硬拒（受保护元数据/越界等），
    其余放行；profile read-only 不构成 bypass 的阻断。 }
  if C.Mode = pmBypass then
  begin
    C.Profile := ppFullAccess;
    C.Trusted := True;
    C.WriteAllowlist := nil;
  end;
  Result := DecideCore(Spec, C);
  case C.Mode of
    pmPlan:
      if Spec.Class_ in [pcWrite, pcExec, pcNet] then
      begin
        Result := Denied(Spec, PermissionClassToStr(Spec.Class_),
          'mode plan');
        Result.ProfileDeprecated := Ctx.Profile = ppUnspecified;
      end;
    pmDontAsk:
      if Result.Allowed and Result.NeedConfirm then
      begin
        Result := Denied(Spec, PermissionClassToStr(Spec.Class_),
          'mode dont-ask refuses confirmation');
        Result.ProfileDeprecated := Ctx.Profile = ppUnspecified;
      end;
    pmAcceptEdits:
      if (Spec.Class_ = pcWrite) and Result.Allowed and Result.NeedConfirm and
         WriteTargetInsideRoot(Spec, Ctx) then
      begin
        Result.NeedConfirm := False;
        Result.Reason := 'PermissionAllow tool=' + Spec.Name +
          ': mode accept-edits (in-root path)';
      end;
    pmBypass:
      if Result.Allowed then
      begin
        Result.NeedConfirm := False;
        Result.Reason := 'PermissionAllow tool=' + Spec.Name + ': mode bypass';
      end;
    pmUnspecified, pmManual, pmAuto:
      ;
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
  Result.Mode := pmUnspecified;
  Result.ExternalAsk := False;
  Result.DoomThreshold := 0;
  Result.DoomKey := '';
  Result.DoomCount := 0;
end;

initialization
  InitDefaultStrategies;

end.
