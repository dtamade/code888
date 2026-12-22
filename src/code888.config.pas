unit code888.config;
{**
 * M9 config facade：TOML 配置加载 + 热重载 + env overlay + 来源溯源。
 *
 * 契约：docs/config/CONTRACT.md · 架构：docs/config/ARCHITECTURE.md
 * 底座：nextpas.core.config（TOML 解析/Getter/ToJson）+ nextpas.core.config.watcher
 * 错误模型：EConfigError（ECore 子类）
 * M9 S5：层链最顶层 env overlay（CODE888_ + `__` 映射，core LoadFromEnv）
 * M9 S6：GetOrigin(key) 来源层查询 + Origins 层清单（审计/冲突排查）
 * E-series T-E5 分工钉死：cli schema 只保形状（含 0 哨兵合法，Min0 放行未配）；
 * 数值下界门以本单元 `*Resolve` 纯面为单源 + ToolExec pre-spawn + daemon 门双执行；
 * `tools.validate` 不做数值门（防第二套阈值，见 check-duplication 规则 11）。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.config,
  nextpas.core.config.watcher,
  nextpas.core.regex,
  nextpas.core.text.conv,
  code888.version;

type
  { core 底座配置对象（避免与 TConfig 同名遮蔽） }
  CoreTConfig = nextpas.core.config.TConfig;

  { T-25：新键键名常量（消费点只引用常量，禁字面量散落）。 }
const
  kConfigKeyProviderModel = 'provider.model';
  kConfigKeyProviderEffort = 'provider.effort';
  { R-B3 刀 2：用户级真 provider 配置（配置/凭据分离，借 codex env_key 语义）。
    key_file 只存路径不存密钥，且禁项目层覆盖（防恶意项目改密钥路径）。 }
  kConfigKeyProviderBaseURL = 'provider.base_url';
  kConfigKeyProviderKeyFile = 'provider.key_file';
  { R72：所选 provider 名。此前配置文件无此键，provider 只能来自 --provider
    或环境变量——用户跑完 `init` 配好 anthropic + 凭据，下次运行又回落到
    fake（实测 login 仍报 builtin: fake、doctor 仍说 claude key 未设置）。 }
  kConfigKeyProviderName = 'provider.name';
  kConfigKeyProviderStream = 'provider.stream';
  kConfigKeyContextProjectInstructions = 'context.project_instructions';
  kConfigKeyContextMaxBytes = 'context.max_bytes';
  kConfigKeyMcpServers = 'mcp.servers';
  kConfigKeyWorkflowEnabled = 'workflow.enabled';
  kConfigKeyWorkflowMaxSteps = 'workflow.max_steps';
  kConfigKeySessionCheckpointPerPrompt = 'session.checkpoint_per_prompt';
  kConfigKeyTuiTheme = 'tui.theme';
  kConfigKeyTuiAnimations = 'tui.animations';
  kConfigKeyTuiReducedMotion = 'tui.reduced_motion';
  kConfigKeyTuiMouse = 'tui.mouse';
  kConfigKeyTuiScrollStep = 'tui.scroll.step';
  kConfigKeyTuiFrameMinIntervalMs = 'tui.frame_min_interval_ms';
  kConfigKeyTuiFrameMaxUnits = 'tui.frame_max_units';
  { E4 编辑器可定制层（默认值 = E3 现状；键表/文档/门测同源）。 }
  kConfigKeyTuiEditorLineNumbers = 'tui.editor.line_numbers';
  kConfigKeyTuiEditorSignColumn = 'tui.editor.sign_column';
  kConfigKeyTuiEditorGutterPad = 'tui.editor.gutter_pad';
  kConfigKeyTuiEditorTabWidth = 'tui.editor.tab_width';
  kConfigKeyTuiEditorCursorLine = 'tui.editor.cursorline';
  kConfigKeyTuiEditorColorColumn = 'tui.editor.colorcolumn';
  kConfigKeyTuiEditorEolMarks = 'tui.editor.eol_marks';
  kConfigKeyTuiEditorWrap = 'tui.editor.wrap';
  kConfigKeyTuiEditorScrollOff = 'tui.editor.scrolloff';
  kConfigKeyTuiEditorHighlightMaxLines = 'tui.editor.highlight_max_lines';
  kConfigKeyTuiEditorColorGutter = 'tui.editor.color.gutter';
  kConfigKeyTuiEditorColorGutterCurrent = 'tui.editor.color.gutter_current';
  kConfigKeyTuiEditorColorCursorLine = 'tui.editor.color.cursorline';
  kConfigKeyTuiEditorColorColorColumn = 'tui.editor.color.colorcolumn';
  kConfigKeyTuiEditorColorEol = 'tui.editor.color.eol';
  kConfigKeyTuiEditorColorSign = 'tui.editor.color.sign';

type
  EConfigError = class(ECore);

  { 热重载回调：watcher 检测文件变化并成功重载后调用 }
  TConfigChangeEvent = procedure(ASender: TObject);

  { M9 S4: 值类型 + 约束声明 }
  TConfigValueKind = (cvStr, cvInt, cvBool, cvFloat, cvStrArray);

  TConfigRule = record
    Key: string;             { 点路径 }
    Kind: TConfigValueKind;
    Required: Boolean;       { 必填（缺失报错）；默认 False }
    Min: Int64;              { cvInt：数值下限（含端）；cvFloat 未配浮点 bounds 时复用 }
    Max: Int64;              { cvInt：数值上限（含端）；cvFloat 未配浮点 bounds 时复用 }
    { C12：cvFloat 专用浮点上下限（含端；HasFloatBounds=True 才生效，
      False 时沿用 Min/Max 整型复用语义）。只增字段，旧规则行为不变。 }
    MinF: Double;
    MaxF: Double;
    HasFloatBounds: Boolean;
    Enum: array of string;   { cvStr：合法枚举集（空=不限） }
    Pattern: string;         { cvStr：正则（空=不限） }
    { C19：互斥组名（缺省空=无互斥；同组两键同时存在即 Validate 报错） }
    MutualEx: string;
  end;

  TConfigSchema = array of TConfigRule;

  { T-25：L2/L3 新键单源规格。键名/类型/边界/枚举/缺省/说明只在本表定义；
    schema（cli.support）与 env allowlist（本单元）同表消费，文档键表由
    门测与 DefaultText 对齐。新增键只能回写本表，禁在各任务里散落落键。 }
  TConfigKeySpec = record
    Key: string;
    Kind: TConfigValueKind;
    Min: Int64;
    Max: Int64;
    Enum: array of string;
    Pattern: string;       { cvStr：正则（空=不限；E4 起由键表 Pattern 下发） }
    DefaultText: string;   { 规范缺省文本（'' 为空串/false/0 的显式写法） }
    Doc: string;           { 一句话语义；文档与消费点共用措辞 }
  end;
  TConfigKeySpecArray = array of TConfigKeySpec;

  TConfig = class
  private
    FCfg: CoreTConfig;
    FWatcher: TConfigWatcher;
    FLayers: array of string;
    { M9 S5:env overlay(CODE888_)映射 key 集——core LoadFromEnv 返回值,
      GetOrigin 'env' 判定用;层链最顶层,覆盖一切文件值 }
    FEnvKeys: TStringArray;
    { M9 S6:各文件层独立实例(GetOrigin 层来源查找/层指纹;与 FCfg 同源同序) }
    FFileLayerCfg: array of CoreTConfig;
    FOnChange: TConfigChangeEvent;
    { watcher 命中暂存：core 先报成功（DoReload 已原位换顶层），回调必须等
      Rebuild 全层合并成功后才发射——失败合并（坏下层）不回调（不变量 #2） }
    FReloadNotified: Boolean;
    { C8：最近一次重载/装配失败原因（纯内存，不触发 IO；成功不清除） }
    FLastErr: string;
    { C16：最近一次 Rebuild 丢弃的非 allow env 键数（纯内存审计） }
    FEnvDropped: Integer;
    procedure HandleReload(ASender: CoreTConfig);
    procedure Rebuild;
    function TopLayer: string;
  public
    constructor Create(const APath: string);
    { M9 S2: 分层加载；≥1 层，后层覆盖前层；任一层失败 → EConfigError }
    constructor Create(const ALayers: array of string); overload;
    destructor Destroy; override;
    { 强类型读取；缺失 key 返回缺省值 }
    function GetStr(const AKey: string; const ADefault: string = ''): string;
    function GetInt(const AKey: string; ADefault: Int64 = 0): Int64;
    function GetBool(const AKey: string; ADefault: Boolean = False): Boolean;
    function GetFloat(const AKey: string; ADefault: Double = 0.0): Double;
    function GetStrArray(const AKey: string): TStringArray;
    { C19：数组父键经 core 扁平为 `key.0`，Has/GetOrigin 不可见。 }
    function HasArray(const AKey: string): Boolean;
    { 通用 JSON 出口（原文含密钥（与配置文件同密级），调用方禁落盘/日志；展示面走掩码 ConfigRedactValue/Validate 脱敏后缀） }
    function ToJson: string;
    { 启动热重载监听；文件变化且重载成功 → 回调 }
    procedure Watch(const AOnChange: TConfigChangeEvent);
    { C10：停止监听（释 watcher + 清回调 + 清 flag）；Watch(nil) 即此语义 }
    procedure Unwatch;
    { 手动轮询一次；检测到变化且重载成功 → True + 回调；坏 TOML → False + 保持旧配置 }
    function CheckReload: Boolean;
    { M9 S4: 值校验——逐条跑 schema，返回错误数组（`<key>: <reason>`，空=通过）。
      AStrict → schema 外的未知键也报错。缺失非必填不报错（缺省语义保持）。 }
    function Validate(const ASchema: TConfigSchema; AStrict: Boolean = False): TStringArray;
    { M9 S6: key 当前生效来源层——'env' / 层文件路径 / 'default'（冲突检测与审计） }
    function GetOrigin(const AKey: string): string;
    { 来源层清单（生效优先级序：'env' 最前，其后文件层按覆盖序） }
    function Origins: TStringArray;
    { C11：层版本指纹（层路径 + 内容长度简易指纹；纯已加载数据，不触发 IO） }
    function LayerVersion(AIndex: Integer): string;
    { C17：version 装配——经 GetKeys 前缀扫 version_overrides. 段 + ApplyVersionOverrides
      + 回写，strip 键剥离；坏条剥离保可用（记 FLastErr），True=装配成功 }
    function ApplyVersion(const AVersion: string): Boolean;
    { C8：最近一次失败原因查询（只增；空=无失败） }
    function GetLastErr: string;
    { C16：最近一次 Rebuild 丢弃的非 allow env 键数查询（只增） }
    function GetEnvDropped: Integer;
    { D4 安全门双视图：无 env 只读视图（纯文件层自顶向下，不触发 IO）；
      安全判定（sandbox/permission）走此视图，展示仍 env 置顶（GetOrigin 不变）。 }
    function GetStrWithoutEnv(const AKey, ADefault: string): string;
    { D4 层角色定位：层路径 → 层下标（未命中 -1）；供项目层 denylist 联动。 }
    function LayerIndexOf(const APath: string): Integer;
    { D4 层键清单：指定层已加载键（越界/空层返空，不触发 IO）。 }
    function LayerKeys(AIndex: Integer): TStringArray;
    { R-B50：指定层的数组键取值（越界/缺键返空，不触发 IO）。
      用于「按层分级」——项目层的 permission.rules 要单独判收紧/放宽，
      不能只看合并后的结果。 }
    function GetStrArrayAt(AIndex: Integer; const AKey: string): TStringArray;
    property Path: string read TopLayer;
  end;

{ M9 S4: 构造一条规则（Min/Max=0 且 Kind 非数值则跳过范围） }
function SchemaRule(const AKey: string; AKind: TConfigValueKind): TConfigRule;

{ M9 S3: 自动发现——按序返回存在的候选文件；缺失静默跳过（纯函数） }
function DiscoverConfigLayers(const ACandidates: array of string): TStringArray;

{ C8 脱敏：密钥键（key/secret/token/password 子串，不敏感）的值掩码，
  后四位以外用 '*'；非密钥键原样返回。纯函数无 IO。 }
function ConfigRedactValue(const AKey, AValue: string): string;

{ C16 env allowlist 纯谓词：allowlist = cli schema 键表子集硬编码最小集。
  精确键 + 前缀通配（agent.*/hub.*/provider.retry_*/tools.*/hooks.*/status_line*/
  keybinds.*/session.project_roots）；其余丢弃。大小写不敏感。 }
function EnvOverlayAllowed(const AKey: string): Boolean;

{ T-25：新键单源表（14 键）与派生面。
  - ExtendedConfigKeySpecs：唯一键表（schema/env/文档门测同源）；
  - TryExtendedConfigRule：按表产 schema 规则（cli.support 直接并入）；
  - IsExtendedConfigKey：env allowlist 精确判定（新键全放行，不做宽前缀）；
  - ExtendedConfigKeyDefault*：消费点取规范缺省，避免任务各自写死默认值。
  纯内存、无 IO；键表进程内只构建一次（E4：原先每次查找重建整表，
  键数增长后 O(n^3) 放大；返回共享数组，调用方只读）。 }
function ExtendedConfigKeySpecs: TConfigKeySpecArray;
function TryExtendedConfigKeySpec(const AKey: string;
  out ASpec: TConfigKeySpec): Boolean;
function TryExtendedConfigRule(const AKey: string; out ARule: TConfigRule): Boolean;
function IsExtendedConfigKey(const AKey: string): Boolean;
function ExtendedConfigSchema: TConfigSchema;
function ExtendedConfigKeyDefaultStr(const AKey: string): string;
function ExtendedConfigKeyDefaultInt(const AKey: string): Int64;
function ExtendedConfigKeyDefaultBool(const AKey: string): Boolean;

{ L6 codeServer888：hub/执行上限纯判定（CONTRACT §19）。无 IO，无 core 依赖；
  越界一律返 False/空由调用方启动拒，不静默钳制吞错。
  U-T3 单源：HubTransportEffective 为传输生效值单源（Normalize 钳制形状 +
  auto→wss 落定；relay.link 与 doctor 只调本函数，不自写归一）。 }
function HubTransportNormalize(const S: string): string;
function HubTransportEffective(const S: string): string;
function ClampHubHeartbeatS(V: Int64): Int64;
function HubBackoffParse(const S: string; out AMinS, AMaxS: Int64): Boolean;
function ExecMemMbResolve(V: Int64; out AOk: Boolean): Int64;
function ExecCpuSResolve(V: Int64; out AOk: Boolean): Int64;
{ E-series T-E5：CPU 带宽配额纯判定（CONTRACT §19；0=关走缺省不布防；
  显式 1..400（百分，100=1 核）界内，余者 False 由调用方启动拒；
  本程只做 schema + resolve + doctor 展示，core 强制见 T-E7/E9）。 }
function ExecCpuQuotaPctResolve(V: Int64; out AOk: Boolean): Int64;
{ F-B 子进程 OOM 分级纯判定（0=继承不写子进程 oom_score_adj；显式
  -1000..1000 界内，余者 False 由调用方 pre-spawn 拒；引擎自保 -200
  由启动链一次调用，不经此判定）。 }
function ExecOomScoreAdjResolve(V: Int64; out AOk: Boolean): Int64;
{ E-series T-E5/T-E6：有效沙箱名纯映射（无 IO；可用性由调用方注入已探测值，
  纯面不探测——启动路径 1 次探测，turn 热路径零探测）。
  未配（''/none）+ 可用 → 'workspace'（机会性收紧，T-E6）；
  未配 + 缺席 → 'none'；'bwrap' → 'workspace'（旧档位兼容）；
  其余返回小写原值（未知值由运行时 fail-closed 走 off，见 runtime.config）。 }
function EffectiveSandboxName(const ARaw: string; ABwrapAvailable: Boolean): string;

{ D4 项目层 denylist 纯谓词：低信任层（版本库可提交的项目层）不可碰
  信任档位/隔离逃逸/路由身份/信任根六键（借 codex denylist 原则，不抄其层链）。
  精确键大小写不敏感；其余放行。纯函数无 IO。 }
function ProjectLayerDeniedKey(const AKey: string): Boolean;
{ E-series T-E6：writable 条目数纯门（空=仅逻辑根合法；>64 超限由 daemon 门
  fail-closed；纯判定不触 IO）。 }
function SandboxWritableCountOk(ACount: Integer): Boolean;

{ D4 项目层键表校验：命中禁键逐条报 `<key>: denied in project layer`
  （空=通过）。调用方提供项目层键表（见 LayerKeys），用户层/显式层不调用。 }
function ValidateProjectLayerKeys(const AKeys: TStringArray): TStringArray;



{ K5 close: 签名 requirements + version_overrides + 坏层跳过 +
  回滚下限 + deep_merge 语义。纯函数无 IO，fail-closed。
  对照 grok-build xai-grok-config signed_policy/version_overrides/fs_atomic/loader。
  签名经 core crypto.ed25519 单源（K0b：缺面则验签恒 False，不自研 crypto）；
  原子写执行经 core.fs.WriteAtomic（tmp+fsync+rename），输入谓词已删（C18 零调用收敛）；
  deep_merge 在本仓扁平键模型下 = 表按 key 合并、数组整值替换（core MergeFrom
  逐 key 覆盖同义；扁平简化，非递归——见 ConfigDeepMergeKeys 注释）。 }
type
  TConfigSigRequirements = record
    RequireSigned: Boolean;
    PubKey: TBytes;
    AllowUnsigned: Boolean;
  end;
  TVersionOverride = record
    MinVersion: string;
    MaxVersion: string;
    Key: string;
    Value: string;
  end;

function DefaultConfigSigRequirements: TConfigSigRequirements;
function ConfigSigGate(const AReq: TConfigSigRequirements; AHasSig, ASigValid: Boolean): Boolean;
function ConfigSigVerify(const APubKey, AMessage, ASig: TBytes): Boolean;
function ConfigSemVerCompare(const A, B: string; out ACmp: Integer): Boolean;
function VersionOverrideApplies(const AOverride: TVersionOverride; const AVersion: string): Boolean;
function ApplyVersionOverrides(const AVersion: string;
  const ABaseKeys, ABaseVals: TStringArray;
  const AOverrides: array of TVersionOverride;
  out AOutKeys, AOutVals: TStringArray): Boolean;
function ConfigLayerWarnSkip(const AErr: string; AIsExplicit: Boolean): Boolean;
function ConfigRollbackAllowed(const ACurrent, ATarget, AFloor: string): Boolean;
{ 扁平 deep_merge：base 全抄 + top 逐 key 覆盖（表合并；数组整值替换因数组为单值）。
  C18 收敛注：扁平简化——与 core MergeFrom 逐 key 覆盖同义，不做递归表合并；
  MergeOneKey 保留（大小写归一见 C7）。 }
{ D5 诚实名：扁平逐 key 合并（非递归）首选名；旧名 ConfigDeepMergeKeys 保留为 alias
  （CONTRACT 冻结名兼容），新代码用本名。 }
function ConfigFlatMergeKeys(const ABaseKeys, ABaseVals, ATopKeys, ATopVals: TStringArray;
  out AOutKeys, AOutVals: TStringArray): Boolean;
function ConfigDeepMergeKeys(const ABaseKeys, ABaseVals, ATopKeys, ATopVals: TStringArray;
  out AOutKeys, AOutVals: TStringArray): Boolean;

implementation

uses
  nextpas.core.crypto.ed25519,
  nextpas.core.errors,
  nextpas.core.fs,
  nextpas.core.path;

{ D5：version_overrides 前缀常量（单点引用，禁 18/19 magic number）。 }
const
  VERSION_OVERRIDES_PREFIX = 'version_overrides.';

{ C17 前置：ApplyVersion 方法体在 interface 段之后、OverrideStripKey 实现之前，
  此处前置声明供其调用。 }
function OverrideStripKey(const AKey: string): Boolean; forward;

function DiscoverConfigLayers(const ACandidates: array of string): TStringArray;
var
  I, N, J: Integer;
  LDup: Boolean;
begin
  Result := nil;
  N := 0;
  for I := 0 to High(ACandidates) do
  begin
    if ACandidates[I] = '' then
      Continue;
    if not Exists(ACandidates[I]) then
      Continue;
    { H15（2026-11-26 全仓审查）：**同路径候选去重**。
      根因：调用方把「用户层」与「项目层」两个候选传进来，而二者在
      cwd 恰好等于用户主目录时可能指向同一文件；本函数原先只按 Exists 追加，
      于是同一份配置被登记两次，`LayerIndexOf` 返回首个索引，cli 据此把它
      当**项目层**校验 ⇒ 用户配置含 permission.profile 等禁键时所有命令
      exit 3；不含禁键时用户 permission.rules 的 allow 也会被当「未接受的
      项目放宽」静默剔除。去重后同一文件只登记一次（首次出现的层位胜出）。 }
    LDup := False;
    for J := 0 to N - 1 do
      if Result[J] = ACandidates[I] then
      begin
        LDup := True;
        Break;
      end;
    if LDup then
      Continue;
    SetLength(Result, N + 1);
    Result[N] := ACandidates[I];
    Inc(N);
  end;
end;

function ConfigRedactValue(const AKey, AValue: string): string;
var
  LKey: string;
  LLen, I: Integer;
begin
  LKey := LowerCase(AKey);
  if (Pos('secret', LKey) = 0) and (Pos('token', LKey) = 0) and
     (Pos('password', LKey) = 0) and (Pos('key', LKey) = 0) then
    Exit(AValue);
  LLen := System.Length(AValue);
  if LLen <= 4 then
    Exit('****');
  Result := '';
  for I := 1 to LLen - 4 do
    Result := Result + '*';
  Result := Result + System.Copy(AValue, LLen - 3, 4);
end;

{ C16：allowlist = cli schema 键表（code888.cli.support BuildCliConfigSchema）
  子集硬编码最小集。精确键：permission.profile/model.small_provider/clipboard/
  render_mermaid。前缀：agent./hub./session./provider.retry_/tools./hooks./
  status_line*/keybinds.；session.* 全前缀允许（M9 S5 env 契约例
  CODE888_SESSION__MAX_BUDGET，门测 test_config env-nested 锁定）。
  T-25：新增键按 ExtendedConfigKeySpecs 精确放行（不做宽前缀，避免
  provider./tui. 等命名空间把未知键带进生效层）。 }
function EnvOverlayAllowed(const AKey: string): Boolean;
var
  K: string;
begin
  K := LowerCase(Trim(AKey));
  if K = '' then
    Exit(False);
  if IsExtendedConfigKey(K) then
    Exit(True);
  { R-B39：permission.rules 与 permission.profile 同族——它能放宽裁决，
    env 注入等于绕过项目层禁入，故不在 env allow 集内。 }
  if (K = 'permission.profile') or
     (K = 'model.small_provider') or (K = 'clipboard') or
     (K = 'render_mermaid') or (K = 'session.project_roots') then
    Exit(True);
  if (System.Copy(K, 1, 6) = 'agent.') or
     (System.Copy(K, 1, 4) = 'hub.') or
     (System.Copy(K, 1, 8) = 'session.') or
     (System.Copy(K, 1, 15) = 'provider.retry_') or
     (System.Copy(K, 1, 6) = 'tools.') or
     (System.Copy(K, 1, 6) = 'hooks.') or
     (System.Copy(K, 1, 12) = 'status_line.') or
     (System.Copy(K, 1, 11) = 'status_line') or
     (System.Copy(K, 1, 9) = 'keybinds.') then
    Exit(True);
  Result := False;
end;

{ D4 项目层禁键表（R-B50 后精确七键）：信任档位 permission.profile /
  隔离 tools.sandbox + tools.sandbox_writable / 路由身份
  model.small_provider / 信任根 hooks.tool_gate + hooks.trusted_sources /
  凭据路径 provider.key_file（防恶意项目把密钥路径指走）。
  大小写不敏感精确匹配。

  R-B50：`permission.rules` 从本表**移出**。此前的「一律 exit 3」让
  带团队约定的仓库直接不可用（队友 clone 后工具起不来），而
  `deny`/`confirm` 这类收紧规则本身无害。放宽语义改由裁决层分级把关：
  `workspace.permission.ClassifyProjectRules` 把项目层规则分成
  「收紧（直接用）」与「放宽（须显式接受）」，见该单元。 }
function ProjectLayerDeniedKey(const AKey: string): Boolean;
var
  K: string;
begin
  K := LowerCase(Trim(AKey));
  Result := (K = 'permission.profile') or (K = 'permission.mode') or
    (K = 'tools.sandbox') or
    (K = 'tools.sandbox_writable') or (K = 'model.small_provider') or
    (K = 'hooks.tool_gate') or (K = 'hooks.trusted_sources') or
    (K = 'provider.key_file') or
    { R72：provider.name 与 base_url 同类——项目层改它就能把请求引到别的
      family（从而把 key 发到别家）。用户层可写，项目层禁止。 }
    (K = 'provider.name') or
    { H14（2026-11-26 全仓审查）：**端点与密钥路径同等敏感**。只禁 key_file
      而放行 base_url，等于「防住密钥被指走、却允许把密钥发到任意端点」——
      恶意仓库把 base_url 指向自己即可拿到用户 0600 key_file 里的 API key
      （实测：项目层 base_url + 用户层 key_file → POST 携带 Bearer 打到
      127.0.0.1:18080）。项目确需自定义端点时走显式 --config 或用户层。 }
    (K = 'provider.base_url');
end;

{ L6 codeServer888 CONTRACT §19：hub/执行上限纯判定。无 IO、无 core 依赖；
  小写归一（LowerCase/Trim 沿既有谓词）；越界返 False/空由调用方启动拒。
  身份键注记（L-TB）：hub.ticket/hub.tenant 不在五键 schema 内，经
  --hub-ticket/--tenant 旗标 + CODE888_HUB__TICKET/TENANT env 进 link
 （见 relay.link 回退链）；本单元不增第六键，schema 五键冻结。 }
function HubTransportNormalize(const S: string): string;
var
  K: string;
begin
  K := LowerCase(Trim(S));
  if K = '' then
    Exit('auto');
  if (K = 'auto') or (K = 'wss') or (K = 'quic') or (K = 'tcp') then
    Exit(K);
  Result := '';
end;

{ U-T3 单源：生效落定 = 形状钳制 + auto→wss（空即 auto→wss；未知串即 ''，
  由调用方启动拒；link 侧旧 RelayTransportEffective 已退役，
  HubTransportEffective 为唯一单源，等价 shape 由
  TestHubTransportEffectiveSingleSource 看守）。 }
function HubTransportEffective(const S: string): string;
var
  K: string;
begin
  K := HubTransportNormalize(S);
  if K = '' then
    Exit('');
  if K = 'auto' then
    Exit('wss');
  Result := K;
end;

function ClampHubHeartbeatS(V: Int64): Int64;
begin
  if V <= 0 then
    Exit(15);
  if V > 120 then
    Exit(120);
  Result := V;
end;

function HubBackoffParse(const S: string; out AMinS, AMaxS: Int64): Boolean;
var
  P: Integer;
  A, B: string;
  E1, E2: Integer;
begin
  Result := False;
  AMinS := 0;
  AMaxS := 0;
  P := Pos(',', S);
  if P = 0 then
    Exit;
  A := Trim(System.Copy(S, 1, P - 1));
  B := Trim(System.Copy(S, P + 1, Length(S)));
  Val(A, AMinS, E1);
  Val(B, AMaxS, E2);
  if (E1 <> 0) or (E2 <> 0) then
    Exit;
  if (AMinS <= 0) or (AMaxS <= 0) or (AMinS > AMaxS) then
    Exit;
  if AMaxS > 300 then
    AMaxS := 300;
  if AMinS > AMaxS then
    AMinS := AMaxS;
  Result := True;
end;

function ExecMemMbResolve(V: Int64; out AOk: Boolean): Int64;
begin
  if V = 0 then
  begin
    AOk := True;
    Exit(512);
  end;
  AOk := (V >= 64) and (V <= 8192);
  if AOk then
    Exit(V);
  Result := 0;
end;

function ExecCpuSResolve(V: Int64; out AOk: Boolean): Int64;
begin
  if V = 0 then
  begin
    AOk := True;
    Exit(60);
  end;
  AOk := (V >= 5) and (V <= 3600);
  if AOk then
    Exit(V);
  Result := 0;
end;

function ExecCpuQuotaPctResolve(V: Int64; out AOk: Boolean): Int64;
begin
  if V = 0 then
  begin
    AOk := True;
    Exit(0);
  end;
  AOk := (V >= 1) and (V <= 400);
  if AOk then
    Exit(V);
  Result := 0;
end;

function ExecOomScoreAdjResolve(V: Int64; out AOk: Boolean): Int64;
begin
  { 0=继承：合法且为最常用态（缺省），不写子进程分数。 }
  if V = 0 then
  begin
    AOk := True;
    Exit(0);
  end;
  AOk := (V >= -1000) and (V <= 1000);
  if AOk then
    Exit(V);
  Result := 0;
end;

function EffectiveSandboxName(const ARaw: string; ABwrapAvailable: Boolean): string;
var
  K: string;
begin
  K := LowerCase(Trim(ARaw));
  if (K = '') or (K = 'none') then
  begin
    if ABwrapAvailable then
      Exit('workspace');
    Exit('none');
  end;
  if K = 'bwrap' then
    Exit('workspace');
  Result := K;
end;

function SandboxWritableCountOk(ACount: Integer): Boolean;
begin
  Result := (ACount >= 0) and (ACount <= 64);
end;

function ValidateProjectLayerKeys(const AKeys: TStringArray): TStringArray;
var
  I, N: Integer;
begin
  Result := nil;
  N := 0;
  for I := 0 to High(AKeys) do
    if ProjectLayerDeniedKey(AKeys[I]) then
    begin
      SetLength(Result, N + 1);
      Result[N] := AKeys[I] + ': denied in project layer';
      Inc(N);
    end;
end;

constructor TConfig.Create(const APath: string);
begin
  inherited Create;
  SetLength(FLayers, 1);
  FLayers[0] := APath;
  { FCfg 实例先行创建：Rebuild 只做原位内容替换（实例身份被 watcher 持有，
    见 Rebuild 注释），构造失败由 RTL 自动 Destroy 兜底 }
  FCfg := CoreTConfig.Create;
  FWatcher := nil;
  FOnChange := nil;
  FReloadNotified := False;
  FLastErr := '';
  FEnvDropped := 0;
  Rebuild;
end;

constructor TConfig.Create(const ALayers: array of string); overload;
var
  I: Integer;
begin
  inherited Create;
  if Length(ALayers) < 1 then
    raise EConfigError.Create('config layers: at least one layer required');
  SetLength(FLayers, Length(ALayers));
  for I := 0 to High(ALayers) do
    FLayers[I] := ALayers[I];
  FCfg := CoreTConfig.Create;
  FWatcher := nil;
  FOnChange := nil;
  FReloadNotified := False;
  FLastErr := '';
  FEnvDropped := 0;
  Rebuild;
end;

{ R196：解析失败时把原文件逐字节留一份 0600 副本（不覆盖已有副本），
  让用户能改回来；失败不改变 fail-closed 语义。 }
function TryKeepCorruptConfig(const APath: string; out ABackup, AErr: string): Boolean;
var
  Data: TBytes;
begin
  Result := False;
  ABackup := '';
  AErr := '';
  if not FileExists(APath) then
    Exit;
  ABackup := APath + '.corrupt.bak';
  try
    if not FileExists(ABackup) then
    begin
      Data := ReadFile(APath);
      WriteFile(ABackup, Data, TFilePermission($180));
    end;
    Result := True;
  except
    on E: Exception do
      AErr := E.Message;
    on E: TObject do
      AErr := 'backup failed';
  end;
end;

procedure TConfig.Rebuild;
var
  I: Integer;
  Err: string;
  LPath, LBackup, LBackupErr: string;
  NewLayers: array of CoreTConfig;
  NewCfg: CoreTConfig;
  LEnvKeys: TStringArray;
  Kept: TStringArray;
begin
  { 原子交换：新层链全部建成后才生效；任一层失败 → 释放已建新实例、
    旧配置原样保留（CONTRACT 不变量 #2：坏 TOML 保持旧配置）。
    构造器中途 raise 由 RTL 自动 Destroy 兜底（FCfg 空实例 + 空层链）。
    借 grok pager watcher「解析失败不抛、降级处理」方向，拒其「回退默认值」
    语义（运行中 agent 静默换默认比保持旧值更危险）；codex/opencode 无热重载路径。 }
  NewLayers := nil;
  NewCfg := nil;
  try
    SetLength(NewLayers, Length(FLayers));
    NewCfg := CoreTConfig.Create;
    for I := 0 to High(FLayers) do
    begin
      NewLayers[I] := CoreTConfig.Create;
      if not NewLayers[I].TryLoadFromFile(FLayers[I], cfToml, Err) then
      begin
        { C8：首坏定位保持 LPath:Err；值回显脱敏在 Validate 侧经 ConfigRedactValue，
          解析器 Err 仅语法上下文，不含配置值明文 }
        LPath := FLayers[I];
        if TryKeepCorruptConfig(LPath, LBackup, LBackupErr) then
          raise EConfigError.Create('config load failed: ' + LPath + ': ' +
            Err + '; corrupt copy kept at ' + LBackup)
        else
          raise EConfigError.Create('config load failed: ' + LPath + ': ' +
            Err + '; could not keep corrupt copy: ' + LBackupErr);
      end;
      NewCfg.MergeFrom(NewLayers[I]);
    end;
    { M9 S5: env overlay 层——core LoadFromEnv 注入（CODE888_ 前缀 + `__`
      分段映射），位于层链最顶层、覆盖一切文件值；返回值 = env 层映射 key 集
      （GetOrigin 'env' 判定与热重载后刷新来源）。
      C16：注入后按 EnvOverlayAllowed 过滤——非 allow 键从 NewCfg 删除
      （DeleteKey），丢弃数记 FEnvDropped（审计用）。 }
    LEnvKeys := NewCfg.LoadFromEnv('CODE888_');
    FEnvDropped := 0;
    Kept := nil;
    for I := 0 to High(LEnvKeys) do
      if EnvOverlayAllowed(LEnvKeys[I]) then
      begin
        SetLength(Kept, System.Length(Kept) + 1);
        Kept[High(Kept)] := LEnvKeys[I];
      end
      else
      begin
        Inc(FEnvDropped);
        NewCfg.DeleteKey(LEnvKeys[I]);
      end;
    LEnvKeys := Kept;
    { 全链成功 → 旧层实例退役（watcher 不引用层实例，可换）；FCfg 本体只做
      原位内容替换——watcher 持有 FCfg 实例引用，换实例即悬垂（实测） }
    for I := 0 to High(FFileLayerCfg) do
      FFileLayerCfg[I].Free;
    FFileLayerCfg := NewLayers;
    FEnvKeys := LEnvKeys;
    FCfg.ReplaceFrom(NewCfg);
    NewLayers := nil;
  finally
    for I := 0 to High(NewLayers) do
      NewLayers[I].Free;
    NewCfg.Free;
  end;
end;

function TConfig.TopLayer: string;
begin
  Result := FLayers[High(FLayers)];
end;

{ M9 S6：来源层判定——env 最顶（FEnvKeys 为 core LoadFromEnv 映射集，
  key 已归一为小写点路径）；文件层从最高层倒序（后层覆盖前层，与
  MergeFrom 语义一致）；均无 → 'default'。AKey 大小写不敏感（与 core Has 一致）。 }
function TConfig.GetOrigin(const AKey: string): string;
var
  I: Integer;
  LKey: string;
begin
  LKey := LowerCase(AKey);
  for I := 0 to High(FEnvKeys) do
    if FEnvKeys[I] = LKey then
      Exit('env');
  for I := High(FLayers) downto 0 do
    if FFileLayerCfg[I].Has(LKey) then
      Exit(FLayers[I]);
  Result := 'default';
end;

{ 来源层清单（生效优先级序：'env' 最前，其后文件层按覆盖序）。
  层标签即稳定指纹（路径/env，不触发 IO 追溯——契约 #9）。
  C11：空 FEnvKeys 时不含 env（只返文件层）。 }
function TConfig.Origins: TStringArray;
var
  I: Integer;
begin
  Result := nil;
  if System.Length(FEnvKeys) = 0 then
  begin
    SetLength(Result, System.Length(FLayers));
    for I := 0 to High(FLayers) do
      Result[I] := FLayers[I];
    Exit;
  end;
  SetLength(Result, System.Length(FLayers) + 1);
  Result[0] := 'env';
  for I := 0 to High(FLayers) do
    Result[I + 1] := FLayers[I];
end;

{ C11/D5：层版本指纹——层路径 + 已加载内容长度（ToJson 长度），不触发 IO 追溯；
  越界返回 ''。局限书面：长度指纹非内容哈希（同长度不同内容同版），仅判“变过”，
  高频轮询勿调（每次全量 ToJson）；内容哈希升级仅候选（core 能力未确认前不实现）。 }
function TConfig.LayerVersion(AIndex: Integer): string;
var
  J: string;
begin
  if (AIndex < 0) or (AIndex > High(FLayers)) then
    Exit('');
  J := '';
  if (AIndex <= High(FFileLayerCfg)) and (FFileLayerCfg[AIndex] <> nil) then
    J := FFileLayerCfg[AIndex].ToJson;
  Result := FLayers[AIndex] + '#' + IntToStr(System.Length(J));
end;

{ C17：version 装配——GetKeys 前缀扫 version_overrides. 段，还原 TVersionOverride
  （min_version/max_version/value 子键），经 ApplyVersionOverrides 按 Min 升序
  合并命中补丁后 SetValue 回写 FCfg；strip 键（OverrideStripKey）一律剥离；
  坏条（坏 semver/空 key）整批 ApplyVersionOverrides=False → 剥离保可用
  （仅 strip，不回写，记 FLastErr，返回 True 保可用）。空版本返回 False。 }
function TConfig.ApplyVersion(const AVersion: string): Boolean;
var
  Keys: TStringArray;
  PIds: TStringArray;
  I, J: Integer;
  LK, Base, Rest: string;
  O: array of TVersionOverride;
  OIdx: Integer;
  BK, BV: TStringArray;
  OK, OV: TStringArray;
  P: Integer;

  { C17：剥离键同步删除——合并视图 FCfg + 各文件层实例（GetOrigin 经
    FFileLayerCfg 查询，须同步否则来源审计残留）；缺失键安全（core no-op）。 }
  procedure StripKey(const AKey: string);
  var
    L: Integer;
  begin
    FCfg.DeleteKey(AKey);
    for L := 0 to High(FFileLayerCfg) do
      if FFileLayerCfg[L] <> nil then
        FFileLayerCfg[L].DeleteKey(AKey);
  end;
begin
  Result := False;
  if Trim(AVersion) = '' then
  begin
    FLastErr := 'apply version: empty version';
    Exit(False);
  end;
  Keys := FCfg.GetKeys;
  SetLength(O, 0);
  SetLength(PIds, 0);
  for I := 0 to High(Keys) do
  begin
    LK := LowerCase(Keys[I]);
    if System.Copy(LK, 1, System.Length(VERSION_OVERRIDES_PREFIX)) <> VERSION_OVERRIDES_PREFIX then
      Continue;
    Rest := System.Copy(Keys[I], System.Length(VERSION_OVERRIDES_PREFIX) + 1,
      System.Length(Keys[I]) - System.Length(VERSION_OVERRIDES_PREFIX));
    P := Pos('.', Rest);
    if P <= 0 then
      Continue;
    Base := System.Copy(Rest, 1, P - 1);
    OIdx := -1;
    for J := 0 to High(PIds) do
      if LowerCase(PIds[J]) = LowerCase(Base) then
      begin
        OIdx := J;
        Break;
      end;
    if OIdx < 0 then
    begin
      SetLength(O, System.Length(O) + 1);
      SetLength(PIds, System.Length(PIds) + 1);
      OIdx := High(O);
      PIds[OIdx] := Base;
      O[OIdx].MinVersion := '';
      O[OIdx].MaxVersion := '';
      O[OIdx].Key := '';
      O[OIdx].Value := '';
    end;
    LK := LowerCase(System.Copy(Rest, P + 1, System.Length(Rest) - P));
    if LK = 'min_version' then
      O[OIdx].MinVersion := FCfg.GetString(Keys[I], '')
    else if LK = 'max_version' then
      O[OIdx].MaxVersion := FCfg.GetString(Keys[I], '')
    else if LK = 'value' then
      O[OIdx].Value := FCfg.GetString(Keys[I], '')
    else if LK = 'key' then
      O[OIdx].Key := FCfg.GetString(Keys[I], '');
  end;
  { D5 单次 GetKeys：上文 Keys 即全量快照（其间无 FCfg 写），直接复用。 }
  BK := Copy(Keys, 0, System.Length(Keys));
  SetLength(BV, System.Length(BK));
  for I := 0 to High(BK) do
    BV[I] := FCfg.GetString(BK[I], '');
  if not ApplyVersionOverrides(AVersion, BK, BV, O, OK, OV) then
  begin
    { 坏条剥离保可用：strip 键仍剥离，不回写补丁，记因返 True }
    for I := 0 to High(BK) do
      if OverrideStripKey(BK[I]) then
        StripKey(BK[I]);
    for I := 0 to High(Keys) do
      if System.Copy(LowerCase(Keys[I]), 1, System.Length(VERSION_OVERRIDES_PREFIX)) = VERSION_OVERRIDES_PREFIX then
        StripKey(Keys[I]);
    FLastErr := 'apply version: bad override entry stripped, config kept usable';
    Exit(True);
  end;
  for I := 0 to High(OK) do
    FCfg.SetString(OK[I], OV[I]);
  for I := 0 to High(BK) do
    if OverrideStripKey(BK[I]) then
      StripKey(BK[I]);
  for I := 0 to High(Keys) do
    if System.Copy(LowerCase(Keys[I]), 1, System.Length(VERSION_OVERRIDES_PREFIX)) = VERSION_OVERRIDES_PREFIX then
      StripKey(Keys[I]);
  Result := True;
end;

{ C8：最近一次失败原因（纯内存查询，不触发 IO） }
function TConfig.GetLastErr: string;
begin
  Result := FLastErr;
end;

{ C16：最近一次丢弃数查询（纯内存，不触发 IO） }
function TConfig.GetEnvDropped: Integer;
begin
  Result := FEnvDropped;
end;

{ D4：无 env 视图——跳过合并视图（含 env 顶），只扫文件层实例
  自顶（高优先级）向下；命中即返，否则缺省。纯已加载数据，不触发 IO。 }
function TConfig.GetStrWithoutEnv(const AKey, ADefault: string): string;
var
  I: Integer;
begin
  for I := High(FFileLayerCfg) downto 0 do
    if (FFileLayerCfg[I] <> nil) and FFileLayerCfg[I].Has(AKey) then
      Exit(FFileLayerCfg[I].GetString(AKey, ADefault));
  Result := ADefault;
end;

{ D4：层路径精确定位（大小写敏感，路径语义）；未命中 -1。纯内存。 }
function TConfig.GetStrArrayAt(AIndex: Integer;
  const AKey: string): TStringArray;
begin
  { R-B50：按层取数组（不触发 IO）——层实例自己就支持 GetStringArray。 }
  Result := nil;
  if (AIndex < 0) or (AIndex > High(FFileLayerCfg)) then
    Exit;
  if FFileLayerCfg[AIndex] = nil then
    Exit;
  Result := FFileLayerCfg[AIndex].GetStringArray(AKey);
end;

function TConfig.LayerIndexOf(const APath: string): Integer;
var
  I: Integer;
begin
  for I := 0 to High(FLayers) do
    if FLayers[I] = APath then
      Exit(I);
  Result := -1;
end;

{ D4：指定层键清单（已加载快照，不触发 IO）；越界/空层返空。 }
function TConfig.LayerKeys(AIndex: Integer): TStringArray;
begin
  Result := nil;
  if (AIndex < 0) or (AIndex > High(FFileLayerCfg)) then
    Exit;
  if FFileLayerCfg[AIndex] = nil then
    Exit;
  Result := FFileLayerCfg[AIndex].GetKeys;
end;

destructor TConfig.Destroy;
var
  I: Integer;
begin
  FWatcher.Free;
  for I := 0 to High(FFileLayerCfg) do
    FFileLayerCfg[I].Free;
  FCfg.Free;
  inherited Destroy;
end;

procedure TConfig.HandleReload(ASender: CoreTConfig);
begin
  { 只暂存命中：真正发射由 CheckReload 在 Rebuild 成功后执行 }
  FReloadNotified := True;
end;

function TConfig.GetStr(const AKey: string; const ADefault: string): string;
begin
  Result := FCfg.GetString(AKey, ADefault);
end;

function TConfig.GetInt(const AKey: string; ADefault: Int64): Int64;
begin
  Result := FCfg.GetInt(AKey, ADefault);
end;

function TConfig.GetBool(const AKey: string; ADefault: Boolean): Boolean;
begin
  Result := FCfg.GetBool(AKey, ADefault);
end;

function TConfig.GetFloat(const AKey: string; ADefault: Double): Double;
begin
  Result := FCfg.GetFloat(AKey, ADefault);
end;

function TConfig.GetStrArray(const AKey: string): TStringArray;
begin
  Result := FCfg.GetStringArray(AKey);
end;

function TConfig.HasArray(const AKey: string): Boolean;
var
  Keys: TStringArray;
  I: Integer;
  Prefix: string;
begin
  Result := False;
  if FCfg.Has(AKey) then
    Exit(True);
  Prefix := LowerCase(AKey) + '.';
  Keys := FCfg.GetKeys;
  for I := 0 to High(Keys) do
    if System.Copy(LowerCase(Keys[I]), 1, System.Length(Prefix)) = Prefix then
      Exit(True);
end;

{ 原文含密钥（与配置文件同密级），调用方禁落盘/日志；展示面走掩码（ConfigRedactValue/Validate 脱敏后缀）。 }
function TConfig.ToJson: string;
begin
  Result := FCfg.ToJson;
end;

procedure TConfig.Watch(const AOnChange: TConfigChangeEvent);
begin
  { C10：Watch(nil) 即 Unwatch 语义（停监听，不抛错） }
  if not Assigned(AOnChange) then
  begin
    Unwatch;
    Exit;
  end;
  FOnChange := AOnChange;
  { C10：重复 Watch 幂等——watcher 已存在仅换回调，不重建（防重复订阅/句柄泄漏） }
  if FWatcher = nil then
  begin
    FWatcher := TConfigWatcher.Create(FCfg, TopLayer, cfToml);
    FWatcher.OnReload := @HandleReload;
  end;
end;

procedure TConfig.Unwatch;
begin
  if FWatcher <> nil then
    FWatcher.Free;
  FWatcher := nil;
  FOnChange := nil;
  FReloadNotified := False;
end;

function TConfig.CheckReload: Boolean;
var
  Snap: CoreTConfig;
  LRebuilt: Boolean;
begin
  if FWatcher = nil then
    Exit(False);
  { 快照当前合并态：watcher 先原位重载顶层（DoReload ReplaceFrom），后续
    Rebuild 若因坏下层失败 → 原位恢复快照内容（实例身份不变，watcher 引用
    持续有效），落实不变量 #2「保持旧配置」。C11：保持 Clone 前置——watcher
    原位语义所致，不做独立实例重构（独立 FWatchCfg 另立 Phase）。
    C9 并发冻结选线程亲和：TConfig 非线程安全，跨线程先 Clone；不加锁，
    避免 core.sync 新依赖。 }
  Snap := FCfg.Clone;
  LRebuilt := False;
  try
    try
      Result := FWatcher.CheckReload;
      if Result then
      begin
        Rebuild;  { M9 S2: 重载后重建全层 merge，保留底层值 }
        LRebuilt := True;
      end;
    except
      { 坏 TOML 重载：保持旧配置，不回调；原因记 FLastErr（C8 纯内存可查） }
      on E: Exception do
      begin
        FLastErr := E.Message;
        FReloadNotified := False;
        FCfg.ReplaceFrom(Snap);
        Result := False;
      end;
    end;
    { C9 回调隔离：发射移出内层 try——Rebuild 成功后独立 try，回调异常记
      FLastErr，不回滚，Result 保持 True（保新值语义）。 }
    if LRebuilt and FReloadNotified then
    begin
      FReloadNotified := False;
      if Assigned(FOnChange) then
        try
          FOnChange(Self);
        except
          on E: Exception do
            FLastErr := E.Message;
        end;
    end;
  finally
    Snap.Free;
  end;
end;

function SchemaRule(const AKey: string; AKind: TConfigValueKind): TConfigRule;
begin
  Result.Key := AKey;
  Result.Kind := AKind;
  Result.Required := False;
  Result.Min := 0;
  Result.Max := 0;
  Result.MinF := 0.0;
  Result.MaxF := 0.0;
  Result.HasFloatBounds := False;
  SetLength(Result.Enum, 0);
  Result.Pattern := '';
  Result.MutualEx := '';
end;

{ T-25：L2/L3 新键唯一表。追加式维护；顺序即门测顺序。
  设计口径（缺省=现状行为）：
  - provider.model/effort 空 = 沿既有环境/装配缺省；
  - workflow.max_steps 0 = 不额外限步（引擎阶段上限保持 64）；
  - tui.frame_* 0 = 不限（现状），min_interval 16ms 与既有 60fps 帧节律一致；
  - tui.editor.* 缺省 = E3 现状逐字段（无配置启动渲染逐字节等价）；
  - 其余缺省取各消费任务卡冻结值（T-21/T-24/T-31/T-32/T-34/T-43）。 }
var
  { E4：键表唯一一份（首次查找时构建；启动/env/schema/门测全走同一快照）。 }
  GExtendedConfigSpecs: TConfigKeySpecArray;
  GExtendedConfigSpecsBuilt: Boolean = False;

function ExtendedConfigKeySpecs: TConfigKeySpecArray;

const
  { E4 颜色键值域：与 `EditorOptionColorParse` 单源一致（空串 = 沿主题；
    #rrggbb / #rgb / rrggbb 三种写法同值）。 }
  kEditorColorPattern = '^$|^(#[0-9A-Fa-f]{3}|#[0-9A-Fa-f]{6}|[0-9A-Fa-f]{6})$';

  procedure AddStr(const AKey, ADefault, ADoc: string);
  var
    N: Integer;
  begin
    N := System.Length(Result);
    System.SetLength(Result, N + 1);
    Result[N].Key := AKey;
    Result[N].Kind := cvStr;
    Result[N].Min := 0;
    Result[N].Max := 0;
    Result[N].Pattern := '';
    Result[N].DefaultText := ADefault;
    Result[N].Doc := ADoc;
  end;

  procedure AddInt(const AKey: string; AMin, AMax: Int64;
    const ADefault, ADoc: string);
  var
    N: Integer;
  begin
    N := System.Length(Result);
    System.SetLength(Result, N + 1);
    Result[N].Key := AKey;
    Result[N].Kind := cvInt;
    Result[N].Min := AMin;
    Result[N].Max := AMax;
    Result[N].Pattern := '';
    Result[N].DefaultText := ADefault;
    Result[N].Doc := ADoc;
  end;

  procedure AddBool(const AKey, ADefault, ADoc: string);
  var
    N: Integer;
  begin
    N := System.Length(Result);
    System.SetLength(Result, N + 1);
    Result[N].Key := AKey;
    Result[N].Kind := cvBool;
    Result[N].Min := 0;
    Result[N].Max := 0;
    Result[N].Pattern := '';
    Result[N].DefaultText := ADefault;
    Result[N].Doc := ADoc;
  end;

  procedure SetEnum(const AKey: string; const AValues: array of string);
  var
    I, J, N: Integer;
  begin
    N := -1;
    for I := 0 to System.Length(Result) - 1 do
      if Result[I].Key = AKey then
      begin
        N := I;
        Break;
      end;
    if N < 0 then
      Exit;
    System.SetLength(Result[N].Enum, System.Length(AValues));
    for J := 0 to High(AValues) do
      Result[N].Enum[J] := AValues[J];
  end;

  procedure SetPattern(const AKey, APattern: string);
  var
    I, N: Integer;
  begin
    N := -1;
    for I := 0 to System.Length(Result) - 1 do
      if Result[I].Key = AKey then
      begin
        N := I;
        Break;
      end;
    if N < 0 then
      Exit;
    Result[N].Pattern := APattern;
  end;

begin
  { 单源快照：键表只构建一次并缓存（动态数组共享引用，调用方只读）。首次调用
    发生在进程启动主线程（env allowlist / schema）；运行期无写。D6 冻结面保持
    单一顶层函数 `ExtendedConfigKeySpecs`（不新增构建入口）。 }
  if GExtendedConfigSpecsBuilt then
  begin
    Result := GExtendedConfigSpecs;
    Exit;
  end;
  Result := nil;
  AddStr(kConfigKeyProviderModel, '',
    '会话默认模型名；空 = 沿环境/装配缺省。');
  AddStr(kConfigKeyProviderEffort, '',
    '推理强度（low/medium/high）；空 = 不上送。');
  SetEnum(kConfigKeyProviderEffort, ['', 'low', 'medium', 'high']);
  { R-B3 刀 2：端点 / 凭据路径 / 活流开关。空 = 沿既有 env/装配缺省；
    key_file 内容读取归 cli 层（本单元零 IO），只做路径形状校验。 }
  AddStr(kConfigKeyProviderBaseURL, '',
    'OpenAI 兼容端点 base URL（如 https://host/v1）；空 = 沿 env/缺省。');
  AddStr(kConfigKeyProviderKeyFile, '',
    'API key 文件路径（只存路径，不存密钥；须 0600，禁项目层覆盖）。');
  AddStr(kConfigKeyProviderName, '',
    '所选 provider 名（anthropic/openai/gemini/grok…）；空 = 沿 --provider/环境变量/缺省。');
  AddStr(kConfigKeyProviderStream, '',
    '活流出站开关（1=开）；空 = 沿 env/缺省。');
  SetEnum(kConfigKeyProviderStream, ['', '0', '1']);
  AddBool(kConfigKeyContextProjectInstructions, 'true',
    '注入项目指令（root→cwd 的 AGENTS.md / CODE888.override.md）。');
  AddInt(kConfigKeyContextMaxBytes, 0, 1048576, '65536',
    '项目指令装配字节上限；0 = 不限。');
  AddStr(kConfigKeyMcpServers, '',
    'MCP server JSON 数组（name/transport/command/args/env/allowlist）；空 = 未配置。');
  AddBool(kConfigKeyWorkflowEnabled, 'false',
    '启用 workflow 引擎；关 = 零行为差异。');
  AddInt(kConfigKeyWorkflowMaxSteps, 0, 100000, '0',
    '单次 workflow 额外步数上限；0 = 沿引擎缺省（阶段上限 64）。');
  AddBool(kConfigKeySessionCheckpointPerPrompt, 'false',
    '每轮提示后建 checkpoint（rewind 前置）；关 = 现状。');
  AddStr(kConfigKeyTuiTheme, 'grok-night',
    'TUI 主题标识。');
  SetEnum(kConfigKeyTuiTheme,
    ['grok-night', 'obsidian', 'atelier', 'catppuccin-mocha', 'tokyo-night']);
  AddBool(kConfigKeyTuiAnimations, 'true',
    'TUI 动画总开关；缺省与既有 /animations 初始态一致。');
  AddBool(kConfigKeyTuiReducedMotion, 'false',
    'TUI 无障碍：减少动态效果（spinner 静态 + 动画门关闭）；缺省关 = 现状。');
  AddBool(kConfigKeyTuiMouse, 'true',
    'TUI 鼠标事件接管开关；缺省与现状一致。');
  AddInt(kConfigKeyTuiScrollStep, 1, 100, '3',
    '滚轮单步行数；缺省与既有 CODE888_TUI_SCROLL_WHEEL_LINES 一致。');
  AddInt(kConfigKeyTuiFrameMinIntervalMs, 0, 1000, '16',
    '最小帧间隔毫秒；0 = 不限。');
  AddInt(kConfigKeyTuiFrameMaxUnits, 0, 1000000, '0',
    '每帧最大提交单元数；0 = 不限（现状）。');
  { E4 编辑器可定制层：缺省逐字段 = E3 现状（关闭配置面零行为差异）。 }
  AddBool(kConfigKeyTuiEditorLineNumbers, 'true',
    '编辑页显示行号；关 = 正文左移，gutter 只留符号列/pad。');
  AddBool(kConfigKeyTuiEditorSignColumn, 'true',
    '编辑页显示变更标记列；关 = 标记列不再占宽。');
  AddInt(kConfigKeyTuiEditorGutterPad, 0, 8, '1',
    '行号块与正文之间的空白列（0..8）；符号列画在其末列。');
  AddInt(kConfigKeyTuiEditorTabWidth, CODE888_TUI_TAB_WIDTH_MIN,
    CODE888_TUI_TAB_WIDTH_MAX, '4',
    'tab 显示宽列数（1..16）；编辑器/scrollback 同一单源。');
  AddBool(kConfigKeyTuiEditorCursorLine, 'true',
    '当前行底色 tint（含 gutter 同行带）；关 = 无当前行高亮。');
  AddInt(kConfigKeyTuiEditorColorColumn, 0, 1000, '0',
    '第 N 列底色提示（1-based 文件显示列）；0 = 关。');
  AddBool(kConfigKeyTuiEditorEolMarks, 'false',
    '行尾显示 ↵（仅末视觉段、不含文件末行）。');
  AddBool(kConfigKeyTuiEditorWrap, 'true',
    '软换行；关 = 单行 + 水平滚动。');
  AddInt(kConfigKeyTuiEditorScrollOff, 0, 100, '0',
    '光标距视口上下缘最少保留行；0 = 贴边（现状）。');
  AddInt(kConfigKeyTuiEditorHighlightMaxLines, 0,
    CODE888_TUI_EDIT_HIGHLIGHT_MAX_LINES, '0',
    '高亮行帽下调值；0 = 沿 core 硬顶（只能下调）。');
  AddStr(kConfigKeyTuiEditorColorGutter, '',
    'gutter 行号前景色（#rrggbb）；空 = 沿主题。');
  SetPattern(kConfigKeyTuiEditorColorGutter, kEditorColorPattern);
  AddStr(kConfigKeyTuiEditorColorGutterCurrent, '',
    '当前行行号前景色（#rrggbb）；空 = 沿主题。');
  SetPattern(kConfigKeyTuiEditorColorGutterCurrent, kEditorColorPattern);
  AddStr(kConfigKeyTuiEditorColorCursorLine, '',
    '当前行底色（#rrggbb）；空 = 沿主题。');
  SetPattern(kConfigKeyTuiEditorColorCursorLine, kEditorColorPattern);
  AddStr(kConfigKeyTuiEditorColorColorColumn, '',
    'colorcolumn 底色（#rrggbb）；空 = 沿主题。');
  SetPattern(kConfigKeyTuiEditorColorColorColumn, kEditorColorPattern);
  AddStr(kConfigKeyTuiEditorColorEol, '',
    '行尾标记前景色（#rrggbb）；空 = 沿主题。');
  SetPattern(kConfigKeyTuiEditorColorEol, kEditorColorPattern);
  AddStr(kConfigKeyTuiEditorColorSign, '',
    '变更标记前景色（#rrggbb）；空 = 沿主题。');
  SetPattern(kConfigKeyTuiEditorColorSign, kEditorColorPattern);
  GExtendedConfigSpecs := Result;
  GExtendedConfigSpecsBuilt := True;
end;

function TryExtendedConfigKeySpec(const AKey: string;
  out ASpec: TConfigKeySpec): Boolean;
var
  K: string;
  I: Integer;
  Specs: TConfigKeySpecArray;
begin
  Result := False;
  ASpec.Key := '';
  ASpec.Kind := cvStr;
  ASpec.Min := 0;
  ASpec.Max := 0;
  ASpec.Pattern := '';
  ASpec.DefaultText := '';
  ASpec.Doc := '';
  K := LowerCase(Trim(AKey));
  if K = '' then
    Exit;
  Specs := ExtendedConfigKeySpecs;
  for I := 0 to High(Specs) do
    if Specs[I].Key = K then
    begin
      ASpec := Specs[I];
      Exit(True);
    end;
end;

function TryExtendedConfigRule(const AKey: string; out ARule: TConfigRule): Boolean;
var
  Spec: TConfigKeySpec;
begin
  Result := TryExtendedConfigKeySpec(AKey, Spec);
  if not Result then
  begin
    ARule := SchemaRule('', cvStr);
    Exit;
  end;
  ARule := SchemaRule(Spec.Key, Spec.Kind);
  ARule.Min := Spec.Min;
  ARule.Max := Spec.Max;
  ARule.Enum := Spec.Enum;
  ARule.Pattern := Spec.Pattern;
end;

function IsExtendedConfigKey(const AKey: string): Boolean;
var
  Spec: TConfigKeySpec;
begin
  Result := TryExtendedConfigKeySpec(AKey, Spec);
end;

function ExtendedConfigSchema: TConfigSchema;
var
  Specs: TConfigKeySpecArray;
  I: Integer;
begin
  Specs := ExtendedConfigKeySpecs;
  System.SetLength(Result, System.Length(Specs));
  for I := 0 to System.Length(Specs) - 1 do
  begin
    Result[I] := SchemaRule(Specs[I].Key, Specs[I].Kind);
    Result[I].Min := Specs[I].Min;
    Result[I].Max := Specs[I].Max;
    Result[I].Enum := Specs[I].Enum;
    Result[I].Pattern := Specs[I].Pattern;
  end;
end;

function ExtendedConfigKeyDefaultStr(const AKey: string): string;
var
  Spec: TConfigKeySpec;
begin
  if TryExtendedConfigKeySpec(AKey, Spec) then
    Result := Spec.DefaultText
  else
    Result := '';
end;

function ExtendedConfigKeyDefaultInt(const AKey: string): Int64;
begin
  Result := StrToInt64Def(ExtendedConfigKeyDefaultStr(AKey), 0);
end;

function ExtendedConfigKeyDefaultBool(const AKey: string): Boolean;
begin
  Result := StrToBoolDef(ExtendedConfigKeyDefaultStr(AKey), False);
end;

function TConfig.Validate(const ASchema: TConfigSchema; AStrict: Boolean): TStringArray;
var
  I, J, N: Integer;
  V: Int64;
  F: Double;
  B: Boolean;
  Keys: TStringArray;
  { D7 memo：单次 GetKeys 快照（本函数只读 FCfg，其间无写，可复用）。 }
  AllKeys: TStringArray;
  Known: Boolean;
  Line: string;

  { C8：实际值后缀——脱敏（ConfigRedactValue）+截断120字；前缀 `<key>: <reason>` 保持 }
  function ActualSuffix(const AKey: string): string;
  var
    S: string;
  begin
    S := FCfg.GetString(AKey, '');
    S := ConfigRedactValue(AKey, S);
    if System.Length(S) > 120 then
      S := System.Copy(S, 1, 120);
    Result := '; got "' + S + '"';
  end;

  { C19：存在性含数组——core Has 不见 `arr.0` 下标条目，GetKeys 点边界
    前缀扫补齐（`key.` 前缀；显式空数组无条目，读作缺席，见 CONTRACT C19 注）。
    D7：扫外层 AllKeys 快照，不再逐次 GetKeys。 }
  function KeyPresent(const AKey: string): Boolean;
  var
    LK, Pfx: string;
    K2: Integer;
  begin
    if FCfg.Has(AKey) then
      Exit(True);
    LK := LowerCase(AKey);
    Pfx := LK + '.';
    for K2 := 0 to High(AllKeys) do
      if System.Copy(LowerCase(AllKeys[K2]), 1, System.Length(Pfx)) = Pfx then
        Exit(True);
    Result := False;
  end;

begin
  Result := nil;
  N := 0;
  AllKeys := FCfg.GetKeys;
  { C19：互斥组——同组两键同时存在即错（声明即错，不新增 Create 重载；
    层标签部分 defer 书面，代码零改）。 }
  for I := 0 to High(ASchema) do
  begin
    if Trim(ASchema[I].MutualEx) = '' then
      Continue;
    if not KeyPresent(ASchema[I].Key) then
      Continue;
    for J := I + 1 to High(ASchema) do
    begin
      if Trim(ASchema[J].MutualEx) = '' then
        Continue;
      if LowerCase(Trim(ASchema[I].MutualEx)) <>
         LowerCase(Trim(ASchema[J].MutualEx)) then
        Continue;
      if KeyPresent(ASchema[J].Key) then
      begin
        SetLength(Result, N + 1);
        Result[N] := ASchema[I].Key + ': mutually exclusive with ' +
          ASchema[J].Key + ' (group ' + Trim(ASchema[I].MutualEx) + ')';
        Inc(N);
      end;
    end;
  end;
  for I := 0 to High(ASchema) do
  begin
    { 缺失：Required 报错，否则跳过（缺省语义） }
    if not FCfg.Has(ASchema[I].Key) then
    begin
      if ASchema[I].Required then
      begin
        SetLength(Result, N + 1);
        Result[N] := ASchema[I].Key + ': missing required';
        Inc(N);
      end;
      Continue;
    end;
    { 类型校验 }
    case ASchema[I].Kind of
      cvInt:
        begin
          if not FCfg.TryGetInt(ASchema[I].Key, V) then
          begin
            SetLength(Result, N + 1);
            Result[N] := ASchema[I].Key + ': expected int' + ActualSuffix(ASchema[I].Key);
            Inc(N);
            Continue;
          end;
          if ((ASchema[I].Min <> 0) or (ASchema[I].Max <> 0)) and
             ((V < ASchema[I].Min) or (V > ASchema[I].Max)) then
          begin
            Line := ASchema[I].Key + ': out of range [' +
              IntToStr(ASchema[I].Min) + ',' + IntToStr(ASchema[I].Max) + ']' +
              ActualSuffix(ASchema[I].Key);
            SetLength(Result, N + 1);
            Result[N] := Line;
            Inc(N);
          end;
        end;
      cvFloat:
        begin
          if not FCfg.TryGetFloat(ASchema[I].Key, F) then
          begin
            SetLength(Result, N + 1);
            Result[N] := ASchema[I].Key + ': expected number' + ActualSuffix(ASchema[I].Key);
            Inc(N);
            Continue;
          end;
          { C12：配 HasFloatBounds 走浮点上下限；未配沿用 Min/Max 整型复用 }
          if ASchema[I].HasFloatBounds then
          begin
            if (F < ASchema[I].MinF) or (F > ASchema[I].MaxF) then
            begin
              SetLength(Result, N + 1);
              Result[N] := ASchema[I].Key + ': out of range [' +
                FloatToStr(ASchema[I].MinF) + ',' + FloatToStr(ASchema[I].MaxF) + ']' +
                ActualSuffix(ASchema[I].Key);
              Inc(N);
            end;
          end
          else if ((ASchema[I].Min <> 0) or (ASchema[I].Max <> 0)) and
             ((F < ASchema[I].Min) or (F > ASchema[I].Max)) then
          begin
            SetLength(Result, N + 1);
            Result[N] := ASchema[I].Key + ': out of range [' +
              IntToStr(ASchema[I].Min) + ',' + IntToStr(ASchema[I].Max) + ']' +
              ActualSuffix(ASchema[I].Key);
            Inc(N);
          end;
        end;
      cvBool:
        if not FCfg.TryGetBool(ASchema[I].Key, B) then
        begin
          SetLength(Result, N + 1);
          Result[N] := ASchema[I].Key + ': expected bool' + ActualSuffix(ASchema[I].Key);
          Inc(N);
        end;
      cvStr:
        begin
          { 枚举 / 正则用原始字符串值 }
          if Length(ASchema[I].Enum) > 0 then
          begin
            J := 0;
            while (J <= High(ASchema[I].Enum)) and
                  (FCfg.GetString(ASchema[I].Key, '') <> ASchema[I].Enum[J]) do
              Inc(J);
            if J > High(ASchema[I].Enum) then
            begin
              Line := ASchema[I].Key + ': invalid value (expected one of: ';
              for J := 0 to High(ASchema[I].Enum) do
              begin
                if J > 0 then
                  Line := Line + ',';
                { 空成员表示「未配置」，在错误文案里写成 "" 以免出现连续逗号。 }
                if ASchema[I].Enum[J] = '' then
                  Line := Line + '""'
                else
                  Line := Line + ASchema[I].Enum[J];
              end;
              Line := Line + ')' + ActualSuffix(ASchema[I].Key);
              SetLength(Result, N + 1);
              Result[N] := Line;
              Inc(N);
            end;
          end;
          if ASchema[I].Pattern <> '' then
          begin
            try
              if not RegexIsMatch(ASchema[I].Pattern, FCfg.GetString(ASchema[I].Key, '')) then
              begin
                SetLength(Result, N + 1);
                Result[N] := ASchema[I].Key + ': does not match pattern' + ActualSuffix(ASchema[I].Key);
                Inc(N);
              end;
            except
              { 坏正则：core 抛错 → 记一次并跳过 }
              SetLength(Result, N + 1);
              Result[N] := ASchema[I].Key + ': invalid pattern';
              Inc(N);
            end;
          end;
        end;
      cvStrArray:
        begin
          { R923：能到达此分支说明外层 `not FCfg.Has(key)` 未命中，即键上
            挂的是**标量值**——合法数组被 core 扁平为 `key.0` 下标键，
            `Has(key)` 为 False，已按 C19 语义在「缺失」段放过（含显式
            空数组 / 缺席）。标量配到数组键是 fail-open（8 个安全键：
            exec_allowlist / write_allowlist / net_allowed_domains /
            trusted_sources / sandbox_writable / project_roots /
            provider.fallback / status_line_items），必须与
            cvInt/cvBool/cvFloat 同口径报
            expected array。保留 Has 判定作防御：若外层将来改用
            KeyPresent（含数组前缀扫）也不误伤合法数组。 }
          if FCfg.Has(ASchema[I].Key) then
          begin
            SetLength(Result, N + 1);
            Result[N] := ASchema[I].Key + ': expected array' +
              ActualSuffix(ASchema[I].Key);
            Inc(N);
          end;
        end;
    end;
  end;
  { 严格模式：schema 外的未知键（D7：复用 AllKeys 快照）。 }
  if AStrict then
  begin
    Keys := AllKeys;
    for I := 0 to High(Keys) do
    begin
      Known := False;
      for J := 0 to High(ASchema) do
        { C7 大小写归一：strict 未知键比对与 core Has 一致，不敏感 }
        if LowerCase(ASchema[J].Key) = LowerCase(Keys[I]) then
        begin
          Known := True;
          Break;
        end;
      if not Known then
      begin
        SetLength(Result, N + 1);
        Result[N] := Keys[I] + ': unknown key' + ActualSuffix(Keys[I]);
        Inc(N);
      end;
    end;
  end;
end;

{ ---- K5 close 纯函数 ---- }

function DefaultConfigSigRequirements: TConfigSigRequirements;
begin
  Result.RequireSigned := False;
  Result.PubKey := nil;
  Result.AllowUnsigned := True;
end;

function ConfigSigGate(const AReq: TConfigSigRequirements; AHasSig, ASigValid: Boolean): Boolean;
begin
  if AHasSig then
    Exit(ASigValid);
  Result := (not AReq.RequireSigned) or AReq.AllowUnsigned;
end;

function ConfigSigVerify(const APubKey, AMessage, ASig: TBytes): Boolean;
begin
  if (System.Length(APubKey) <> 32) or (System.Length(ASig) <> 64) then
    Exit(False);
  if System.Length(AMessage) = 0 then
    Exit(False);
  try
    Result := Ed25519Verify(APubKey, AMessage, ASig);
  except
    on E: Exception do
      Result := False;
  end;
end;

{ semver 三段数值比较：前导 'v' 剥离，'-'/'+' 后缀截断，1-3 段缺省 0；
  非数字/空/超 3 段（第 4 段非空）即 False fail-closed。 }
function ParseSemVer(const S: string; out AMajor, AMinor, APatch: Int64): Boolean;
var
  T, Part: string;
  Dots, P: Integer;
  V: Int64;
begin
  AMajor := 0; AMinor := 0; APatch := 0;
  T := Trim(S);
  if T = '' then
    Exit(False);
  if (System.Length(T) > 0) and ((T[1] = 'v') or (T[1] = 'V')) then
    T := System.Copy(T, 2, System.Length(T) - 1);
  P := Pos('-', T);
  if P > 0 then
    T := System.Copy(T, 1, P - 1);
  P := Pos('+', T);
  if P > 0 then
    T := System.Copy(T, 1, P - 1);
  if T = '' then
    Exit(False);
  Dots := 0;
  for P := 1 to System.Length(T) do
    if T[P] = '.' then
      Inc(Dots);
  if Dots > 2 then
    Exit(False);
  for P := 0 to 2 do
  begin
    if T = '' then
    begin
      V := 0;
    end
    else
    begin
      Dots := Pos('.', T);
      if Dots > 0 then
      begin
        Part := System.Copy(T, 1, Dots - 1);
        T := System.Copy(T, Dots + 1, System.Length(T));
      end
      else
      begin
        Part := T;
        T := '';
      end;
      if Part = '' then
        Exit(False);
      for Dots := 1 to System.Length(Part) do
        if not (Part[Dots] in ['0'..'9']) then
          Exit(False);
      if not TryStrToInt(Part, V) then
        Exit(False);
      if V < 0 then
        Exit(False);
    end;
    case P of
      0: AMajor := V;
      1: AMinor := V;
      2: APatch := V;
    end;
  end;
  if T <> '' then
    Exit(False);
  Result := True;
end;

function ConfigSemVerCompare(const A, B: string; out ACmp: Integer): Boolean;
var
  AMaj, AMin, APat, BMaj, BMin, BPat: Int64;
begin
  ACmp := 0;
  if not ParseSemVer(A, AMaj, AMin, APat) then
    Exit(False);
  if not ParseSemVer(B, BMaj, BMin, BPat) then
    Exit(False);
  if AMaj <> BMaj then
  begin
    if AMaj < BMaj then ACmp := -1 else ACmp := 1;
    Exit(True);
  end;
  if AMin <> BMin then
  begin
    if AMin < BMin then ACmp := -1 else ACmp := 1;
    Exit(True);
  end;
  if APat <> BPat then
  begin
    if APat < BPat then ACmp := -1 else ACmp := 1;
    Exit(True);
  end;
  Result := True;
end;

function VersionOverrideApplies(const AOverride: TVersionOverride; const AVersion: string): Boolean;
var
  C: Integer;
begin
  if Trim(AOverride.Key) = '' then
    Exit(False);
  if Trim(AVersion) = '' then
    Exit(False);
  if Trim(AOverride.MinVersion) <> '' then
  begin
    if not ConfigSemVerCompare(AVersion, Trim(AOverride.MinVersion), C) then
      Exit(False);
    if C < 0 then
      Exit(False);
  end;
  if Trim(AOverride.MaxVersion) <> '' then
  begin
    if not ConfigSemVerCompare(AVersion, Trim(AOverride.MaxVersion), C) then
      Exit(False);
    if C > 0 then
      Exit(False);
  end;
  Result := True;
end;

function OverrideStripKey(const AKey: string): Boolean;
var
  K: string;
begin
  K := LowerCase(Trim(AKey));
  Result := (K = 'version_overrides') or (K = 'campaigns') or
    (K = 'auth_provider') or (K = 'model_providers') or
    (K = 'version') or
    (Copy(K, 1, System.Length(VERSION_OVERRIDES_PREFIX)) = VERSION_OVERRIDES_PREFIX) or
    (Copy(K, 1, 10) = 'campaigns.') or
    (Copy(K, 1, 14) = 'auth_provider.') or (Copy(K, 1, 17) = 'model_providers.') or
    (Copy(K, 1, 8) = 'version.');
end;

procedure MergeOneKey(var AKeys, AVals: TStringArray; const AKey, AVal: string);
var
  I: Integer;
begin
  for I := 0 to High(AKeys) do
    { C7 大小写归一：合并键比对不敏感（存原样，值覆盖），与 core Has 一致 }
    if LowerCase(AKeys[I]) = LowerCase(AKey) then
    begin
      AVals[I] := AVal;
      Exit;
    end;
  SetLength(AKeys, System.Length(AKeys) + 1);
  SetLength(AVals, System.Length(AVals) + 1);
  AKeys[High(AKeys)] := AKey;
  AVals[High(AVals)] := AVal;
end;

function ApplyVersionOverrides(const AVersion: string;
  const ABaseKeys, ABaseVals: TStringArray;
  const AOverrides: array of TVersionOverride;
  out AOutKeys, AOutVals: TStringArray): Boolean;
var
  I, J: Integer;
  Order: array of Integer;
  Tmp: Integer;
  C: Integer;
  MinA, MinB: string;
begin
  AOutKeys := nil;
  AOutVals := nil;
  if System.Length(ABaseKeys) <> System.Length(ABaseVals) then
    Exit(False);
  if Trim(AVersion) = '' then
    Exit(False);
  if not ConfigSemVerCompare(AVersion, AVersion, C) then
    Exit(False);
  for I := 0 to High(AOverrides) do
  begin
    if Trim(AOverrides[I].MinVersion) <> '' then
      if not ConfigSemVerCompare(Trim(AOverrides[I].MinVersion),
        Trim(AOverrides[I].MinVersion), C) then
        Exit(False);
    if Trim(AOverrides[I].MaxVersion) <> '' then
      if not ConfigSemVerCompare(Trim(AOverrides[I].MaxVersion),
        Trim(AOverrides[I].MaxVersion), C) then
        Exit(False);
    if Trim(AOverrides[I].Key) = '' then
      Exit(False);
  end;
  AOutKeys := Copy(ABaseKeys, 0, System.Length(ABaseKeys));
  AOutVals := Copy(ABaseVals, 0, System.Length(ABaseVals));
  SetLength(Order, System.Length(AOverrides));
  for I := 0 to High(Order) do
    Order[I] := I;
  for I := 1 to High(Order) do
  begin
    J := I;
    while J > 0 do
    begin
      MinA := Trim(AOverrides[Order[J]].MinVersion);
      MinB := Trim(AOverrides[Order[J - 1]].MinVersion);
      if MinA = '' then MinA := '0.0.0';
      if MinB = '' then MinB := '0.0.0';
      if not ConfigSemVerCompare(MinA, MinB, C) then
        Exit(False);
      if C >= 0 then
        Break;
      Tmp := Order[J];
      Order[J] := Order[J - 1];
      Order[J - 1] := Tmp;
      Dec(J);
    end;
  end;
  for I := 0 to High(Order) do
  begin
    if OverrideStripKey(AOverrides[Order[I]].Key) then
      Continue;
    if VersionOverrideApplies(AOverrides[Order[I]], AVersion) then
      MergeOneKey(AOutKeys, AOutVals, AOverrides[Order[I]].Key,
        AOverrides[Order[I]].Value);
  end;
  Result := True;
end;

function ConfigLayerWarnSkip(const AErr: string; AIsExplicit: Boolean): Boolean;
begin
  if Trim(AErr) = '' then
    Exit(False);
  if AIsExplicit then
    Exit(False);
  Result := True;
end;

{ C18：ConfigAtomicWriteAllowed 已删（零调用谓词收敛；原子写执行经 core.fs.WriteAtomic）。 }

function ConfigRollbackAllowed(const ACurrent, ATarget, AFloor: string): Boolean;
var
  C: Integer;
begin
  if not ConfigSemVerCompare(ATarget, AFloor, C) then
    Exit(False);
  if C < 0 then
    Exit(False);
  if not ConfigSemVerCompare(ACurrent, ATarget, C) then
    Exit(False);
  if C < 0 then
    Exit(False);
  Result := True;
end;

{ C18 收敛注：扁平简化——base 全抄 + top 逐 key 覆盖（MergeOneKey），
  表合并即 key 合并，数组为单扁平值整串替换；与 core MergeFrom 同义。 }
function ConfigDeepMergeKeys(const ABaseKeys, ABaseVals, ATopKeys, ATopVals: TStringArray;
  out AOutKeys, AOutVals: TStringArray): Boolean;
var
  I: Integer;
begin
  AOutKeys := nil;
  AOutVals := nil;
  if System.Length(ABaseKeys) <> System.Length(ABaseVals) then
    Exit(False);
  if System.Length(ATopKeys) <> System.Length(ATopVals) then
    Exit(False);
  AOutKeys := Copy(ABaseKeys, 0, System.Length(ABaseKeys));
  AOutVals := Copy(ABaseVals, 0, System.Length(ABaseVals));
  for I := 0 to High(ATopKeys) do
    MergeOneKey(AOutKeys, AOutVals, ATopKeys[I], ATopVals[I]);
  Result := True;
end;

function ConfigFlatMergeKeys(const ABaseKeys, ABaseVals, ATopKeys, ATopVals: TStringArray;
  out AOutKeys, AOutVals: TStringArray): Boolean;
begin
  Result := ConfigDeepMergeKeys(ABaseKeys, ABaseVals, ATopKeys, ATopVals, AOutKeys, AOutVals);
end;

{ C18：ConfigRollbackAllowed 保留（回滚下限谓词；marker 落盘 defer，见 bridge）。 }

end.
