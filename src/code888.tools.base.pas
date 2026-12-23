unit code888.tools.base;

{**
 * tools.base — 工具基座类型单源（TToolContext/TExecCtx/TNetCtx + 工具名常量 + TToolProgress；禁第二套上下文）。
 */}


{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.json,
  nextpas.core.json.types,
  nextpas.core.text.conv,
  nextpas.core.process.sandbox,
  nextpas.core.thread.intf,
  code888.version,
  code888.protocol,
  code888.workspace.permission;

type
  TToolProgressKind = (tpStarted, tpProgress, tpCompleted);
  TToolProgress = record
    Kind: TToolProgressKind;
    ToolName: string;
    Message: string;
    Percent: Integer;
  end;
  TToolProgressCallback = procedure(const AProgress: TToolProgress);

  TToolStreamKind = (tskText, tskFile, tskProgress, tskTerminal);
  TToolStreamItem = record
    Kind: TToolStreamKind;
    Text: string;
    FileData: string;
    FileMime: string;
    FileName: string;
    ProgressMsg: string;
    ProgressPct: Integer;
    TerminalOk: Boolean;
    TerminalError: string;
  end;
  TToolStreamCallback = procedure(const AItem: TToolStreamItem);

  { Wave 4 刀 14 (D35)：高风险命令第二模型复核通道。True=复核完成
    （AApproved 为 verdict）；False=通道故障（调用方 fail-closed 拒绝）。
    实现由装配点经 env 注入（provider 复核见 runtime.hosts）。 }
  TCommandReviewFunc = function(const ACmd: string;
    out AApproved: Boolean): Boolean of object;

  { git 端口（tools 拥有；workspace 经适配供给，runtime 门面注入 GitRepo，
    不反向依赖；wstools-explicit-cap 收敛点）。
    T4 裁决（remediation G5/G14）：workspace.git 为语义真源，
    本单元 TToolGit* 为透明别名（书面保留，调用点零改）。
    代码级一行转发不可行：check-modules wstools_denied 禁 tools 向 workspace
    （仅 permission 例外）加 core_denied 禁 tools 向 core.git，
    本单元加 uses workspace.git 或 core.git 即红；反向 ws 向 tools 亦红。
    故保持平行别名：枚举序数与 8 状态串须与 workspace.git 逐字同序，
    由 check-duplication 规则 11 加 test_tools 等价门测守护。 }
  TToolGitStatusKind = (tgskNone, tgskNew, tgskModified, tgskDeleted,
    tgskRenamed, tgskTypeChange, tgskConflicted, tgskIgnored);
  TToolGitStatusEntry = record
    Path: string;
    Index: TToolGitStatusKind;
    Workdir: TToolGitStatusKind;
  end;
  TToolGitStatusEntries = array of TToolGitStatusEntry;
  TToolGitDiffHunk = record
    { T4：字段与 workspace.git.TGitDiffHunk 同形（六字段冻结，
      OldStart/OldCount/NewStart/NewCount/Header/Lines），
      增减字段即 check-duplication 规则 11 红。 }
    OldStart: Integer;
    OldCount: Integer;
    NewStart: Integer;
    NewCount: Integer;
    Header: string;
    Lines: TStringArray;
  end;
  TToolGitDiff = record
    Hunks: array of TToolGitDiffHunk;
  end;
  IToolGitRepository = interface
    ['{7F3A9B1C-4D2E-4A5F-8C6D-1E2F3A4B5C6D}']
    function Status: TToolGitStatusEntries;
    function Diff(const ARef: string): TToolGitDiff;
    { T4 缺能力裁决（书面 defer，不悬空；本轮不增方法，不扩业务）：
      DiffEx（路径过滤加 unified）defer，Log defer，Blame defer，
      IsClean defer，Discover defer；理由加触发条件见 tools CONTRACT 4.4。 }
  end;

  TToolContext = record
    LogicalRoot: string;
    GitRepo: IToolGitRepository;
    OnProgress: TToolProgressCallback;
    OnStream: TToolStreamCallback;
    ExecTimeoutMs: Int64;
    Sandbox: TSandboxSpec;
    { turn 取消令牌（nil = 无取消源，走旧 RunInTimeout 语义；非 nil 时 Exec
      经 TCommand 取消通道，取消即 Kill。对照 opencode shell abort 信号） }
    Cancel: ICancellationToken;
    { Wave 4 刀 14 (D35)：高风险命令先过第二模型复核（False=门禁关闭；
      生产 env 置 True，TOML tools.review_high_risk 可配关） }
    ReviewHighRisk: Boolean;
    { D35 复核通道（nil=无通道；门禁开且高风险时 nil 即 fail-closed 拒绝） }
    OnReviewCommand: TCommandReviewFunc;
    { K3 联网裁决面（runtime 每 turn 经 InjectToolContextPerTool 从
      TPermissionContext + fetch 配置帽盖章；空表=全 deny，零值=未配走内置缺省。
      同层 tools→workspace.permission 仅中性类型例外（wstools_denied 显式允许），
      禁令优先于同层合法；无环：permission 零 workspace/tools 依赖） }
    NetAllowlist: TStringArray;
    NetDenylist: TStringArray;
    NetProfile: TPermissionProfile;
    FetchTimeoutMs: Int64;
    FetchMaxBytes: Int64;
  end deprecated 'use TExecCtx/TNetCtx narrow slices (converters ExecCtxFromToolCtx/NetCtxFromToolCtx/ToolCtxFromSlices)';

  { P1-B2 胖 context 拆窄：Exec 切片（执行/文件域窄记录）。
    字段为 TToolContext 执行侧投影（零拷贝：const 入参引用传递；
    字符串/接口/数组均为引用计数，构造仅 bump，无堆拷贝）。
    Cancel 缺省：nil = 无取消源，走旧 RunInTimeout 语义（与旧 TToolContext.Cancel
    一致）；非 nil 经 TCommand 取消通道，取消即 Kill。 }
  TExecCtx = record
    LogicalRoot: string;
    GitRepo: IToolGitRepository;
    OnProgress: TToolProgressCallback;
    OnStream: TToolStreamCallback;
    ExecTimeoutMs: Int64;
    Sandbox: TSandboxSpec;
    Cancel: ICancellationToken;
    ReviewHighRisk: Boolean;
    OnReviewCommand: TCommandReviewFunc;
    { L6 codeServer888 §5b：执行上限（0=未配走 Resolve 缺省：mem 512MB/cpu 60s；
      由 runtime.config.ApplySandboxConfig 经 config 注入，见 §5b 两键。
      位置固定尾部：record 布局冻结，旧单元 ppu 无需重编——§5b 两键恒零，
      ToolExec 侧经 Resolve 缺省，零行为漂移。
      E-series T-E9：尾部 +1 配额字段（0=关不布防；1..400 界内；判定走 config
      ExecCpuQuotaPctResolve 单源 + ToolExec pre-spawn 双执行；旧 ppu 重编
      以 check-modules 绿为准）。
      F-B 子进程 OOM 分级：尾部 +1 OOM 分数字段（0=继承不写；-1000..1000
      界内显式写子进程 oom_score_adj；判定走 OomScoreAdjResolve 单源，
      界外 pre-spawn 拒；引擎自保 -200 由启动链一次调用，不经此字段）。 }
    ExecMemLimitMb: Int64;
    ExecCpuLimitS: Int64;
    ExecCpuQuotaPct: Int32;
    ExecOomScoreAdj: Int32;
    { T-24：被调工具名（runtime 每调用填 ACall.Name；MCP 逐工具分发读）。
      尾部 additive：旧构造 Default 即空，非 MCP 工具零消费。 }
    ToolName: string;
    { R226：命令链逐段裁决放行位（Default=False=拒链；仅 full-access/bypass
      经 runtime.env 从 FPermCtx 盖章后可为 True，旧胖 TToolContext 无此字段，
      经 ExecCtxFromToolCtx 投影恒 False）。 }
    AllowExecChain: Boolean;
  end;

  { P1-B2 胖 context 拆窄：Net 切片（联网域窄记录）。
    空表缺省：NetAllowlist 空表 = 全 deny（与 FetchUrlAllowed 三道闸同语义，
    无复核面即拒，不存在测试后门）；FetchTimeoutMs/FetchMaxBytes <=0 =
    未配走内置缺省（ResolveFetch* 按“显式 > 配置 > 内置缺省”解析）。
    Cancel 缺省：nil = 无取消源（fetch 同步 Get 无中途 Kill，超时即取消语义）。
    零拷贝：const 入参 + 引用计数数组直接赋值（CoW），转换不 Copy。 }
  TNetCtx = record
    LogicalRoot: string;
    Cancel: ICancellationToken;
    NetAllowlist: TStringArray;
    NetDenylist: TStringArray;
    NetProfile: TPermissionProfile;
    FetchTimeoutMs: Int64;
    FetchMaxBytes: Int64;
  end;

  TToolInvoke = function(const ACtx: TToolContext;
    const AInput: TJsonValue; out AResult: TToolResult): Boolean;

  { 窄签名（新代码优先；注册表 TToolInvoke 保持旧签名一轮，迁移见 ToolCtxFromSlices） }
  TExecToolInvoke = function(const ACtx: TExecCtx;
    const AInput: TJsonValue; out AResult: TToolResult): Boolean;
  TNetToolInvoke = function(const ACtx: TNetCtx;
    const AInput: TJsonValue; out AResult: TToolResult): Boolean;

  TToolEntry = record
    Name: string;
    Spec: TToolSpec;
    { 旧签名槽（兼容保留一轮；新代码走 ExecInvoke/NetInvoke窄槽） }
    Invoke: TToolInvoke;
    { 窄槽（新代码优先；单工具仅一槽非 nil，经 registry RegisterExecInvoke/
      RegisterNetInvoke 注册，调用经 converters 桥接；零拷贝函数指针） }
    ExecInvoke: TExecToolInvoke;
    NetInvoke: TNetToolInvoke;
    { K6.1 三字段（registry taxonomy 最小子集；注册签名不动，缺省空/false） }
    Taxonomy: string;    { 分类（例 'fs'/'net'/'mcp/<server>'；空=未分类） }
    Version: string;     { 工具版本（例 '1.0'；空=未声明） }
    Persisted: Boolean;  { 是否可持久化（跨会话复用；默认 False） }
  end;

{ T4：须与 workspace.git.GitStatusKindToStr 逐字同串（8 串），
  漂移即 check-duplication 规则 11 红；调用点零改。 }
function ToolGitStatusKindToStr(K: TToolGitStatusKind): string;

{ 窄切片转换（单源；零拷贝：const 入参引用 + 引用计数直接赋值，无 Copy/堆分配；
  异常路径无：纯 record 装配不抛）。旧 TToolContext 本轮仅 deprecated 转发，
  下一轮删除，调用方经本组迁移（归属：Exec 侧→TExecCtx，Net 侧→TNetCtx）。
  F-B：窄片尾部三键恒零（旧胖签名冻结不进 §5b 两键 + 配额 + OOM 分数），
  ToolExec 侧经 Resolve 走缺省；逐字段拷贝避免 record 布局假设。 }
function ExecCtxFromToolCtx(const ACtx: TToolContext): TExecCtx;
function NetCtxFromToolCtx(const ACtx: TToolContext): TNetCtx;
function ToolCtxFromSlices(const AExec: TExecCtx; const ANet: TNetCtx): TToolContext;
{ F-B 子进程 OOM 分级纯判定单源（0=继承不写；显式 -1000..1000 界内；
  余者 False 由调用方 pre-spawn 拒；阈值字面唯一出处是 config 侧
  `ExecOomScoreAdjResolve`——本单元一行转发（base→config 朝内），
  调用方经 base 侧收敛）。 }
function OomScoreAdjResolve(V: Int64; out AOk: Boolean): Int64;
{ D2-T5：空设备名单源（/dev/null + dev/null + Windows NUL 大小写不敏感；
  patch.IsDevNull 委托此函数；flock 叶保持内联，等价由 duplication 规则锁）。 }
function IsDevNullName(const APath: string): Boolean;
{ 窄 emit（nil 安全 no-op；与 tools.pas EmitToolProgress/EmitStreamChunk 同语义） }
procedure EmitExecProgress(const ACtx: TExecCtx; AKind: TToolProgressKind;
  const AToolName, AMsg: string; APercent: Integer = -1);
procedure EmitExecStream(const ACtx: TExecCtx; const AItem: TToolStreamItem);

const
  TOOL_READFILE   = 'ReadFile';
  TOOL_LISTDIR    = 'ListDir';
  TOOL_GITSTATUS  = 'GitStatus';
  TOOL_GITDIFF    = 'GitDiff';
  TOOL_WRITEFILE  = 'WriteFile';
  TOOL_EXEC       = 'Exec';
  TOOL_RUN_AGENT  = 'run_agent';
  TOOL_TODO       = 'todo';
  TOOL_PLAN       = 'plan';
  TOOL_PLAN_EXIT  = 'plan_exit';
  TOOL_GREP       = 'Grep';
  TOOL_GLOB       = 'Glob';
  TOOL_QUESTION   = 'Question';
  TOOL_APPLYPATCH = 'ApplyPatch';
  TOOL_FETCHURL   = 'FetchUrl';

  MAX_TOOL_OUTPUT_LINES = CODE888_TOOL_OUTPUT_MAX_LINES;
  MAX_TOOL_OUTPUT_BYTES = CODE888_TOOL_OUTPUT_MAX_BYTES;
  CODE888_TOOL_EXEC_DEFAULT_TIMEOUT_MS = CODE888_TOOL_EXEC_DEFAULT_TIMEOUT_MS;
  CODE888_TOOL_EXEC_MAX_TIMEOUT_MS = CODE888_TOOL_EXEC_MAX_TIMEOUT_MS;
  MAX_TODO_ITEMS = CODE888_TODO_MAX_ITEMS;
  MAX_PLAN_CONTENT = CODE888_PLAN_MAX_CHARS;

{ R-B36：本会话 always 键单源（UI scope 与 runtime 沉淀/命中共用）。
  返回本调用可沉淀的键；'' = 不支持 always（plan/question/断点/取消/
  doom-loop/子代理/危险 Exec/无稳定 scope）。
  - Exec：沿用 F-F `exec:<prefix>`（>1 段与链式见 ExecAlwaysKey）
  - 路径工具：`always:<tool>:<path>`（path/file_path/filePath 首见）
  - FetchUrl：`always:fetchurl:<host>`（url 字段解析，失败退工具名）
  - 其他工具：`always:<tool>:<tool>`（工具名范围）
  纯函数、零 IO；危险判定与 Exec 前缀复用 workspace.permission 单源。 }
function ToolAlwaysKey(const ATool, AInputJson: string): string;
function ToolAlwaysKeyRoot(const ATool, AInputJson, ALogicalRoot: string): string;
{ UI 展示范围（Exec 前缀 / 路径 / host / 工具名）；'' = 不提供 always。 }
function ToolAlwaysScope(const ATool, AInputJson: string): string;
function ToolAlwaysScopeRoot(const ATool, AInputJson,
  ALogicalRoot: string): string;

implementation

uses
  code888.config,
  code888.shared.jsonscalar;

function ToolAlwaysSupported(const ATool: string): Boolean;
begin
  Result := (ATool <> '') and
    (System.Copy(ATool, 1, System.Length(kBreakpointHitPrefix)) <>
      kBreakpointHitPrefix) and
    (ATool <> TOOL_PLAN) and (ATool <> TOOL_PLAN_EXIT) and
    (ATool <> TOOL_QUESTION) and (ATool <> TOOL_RUN_AGENT) and
    (ATool <> '__doom_loop__') and (ATool <> '__cancel__');
end;

function ToolAlwaysPathField(const AInputJson: string): string;
begin
  Result := '';
  if TryJsonScalarStr(AInputJson, 'path', Result) then
    Exit;
  if TryJsonScalarStr(AInputJson, 'file_path', Result) then
    Exit;
  if TryJsonScalarStr(AInputJson, 'filePath', Result) then
    Exit;
  Result := '';
end;

function ToolAlwaysPathScoped(const ATool: string): Boolean;
begin
  Result := (ATool = TOOL_READFILE) or (ATool = TOOL_LISTDIR) or
    (ATool = TOOL_WRITEFILE) or (ATool = TOOL_GREP) or (ATool = TOOL_GLOB);
end;

function ToolAlwaysScopeRoot(const ATool, AInputJson,
  ALogicalRoot: string): string;
var
  LPath, LCmd, LUrl, LHost: string;
begin
  Result := '';
  if not ToolAlwaysSupported(ATool) then
    Exit;
  if ATool = TOOL_EXEC then
  begin
    LCmd := ExtractExecCommandLine(AInputJson);
    if not ExecAlwaysApplies(LCmd) then
      Exit;
    Result := ExecAlwaysKey(LCmd);
    if System.Copy(Result, 1, 5) = 'exec:' then
      Result := System.Copy(Result, 6, MaxInt);
    Exit;
  end;
  if ToolAlwaysPathScoped(ATool) then
  begin
    { R-B39：路径 scope 归一（相对/绝对/./ 同键），与规则主体同一函数。 }
    LPath := CanonicalPermPath(ToolAlwaysPathField(AInputJson), ALogicalRoot);
    if LPath <> '' then
      Exit(LPath);
    { 路径工具没有路径（input 未到/缺字段）→ 不提供 always：
      预览与实际沉淀键必须可对齐，不能拿工具名冒充路径范围。 }
    Exit;
  end;
  if ATool = TOOL_FETCHURL then
  begin
    LHost := '';
    if TryJsonScalarStr(AInputJson, 'url', LUrl) then
      LHost := NetEndpointFromInput(LUrl).Host;
    if LHost <> '' then
      Exit(LHost);
    Exit;
  end;
  Result := ATool;
end;

function ToolAlwaysScope(const ATool, AInputJson: string): string;
begin
  Result := ToolAlwaysScopeRoot(ATool, AInputJson, '');
end;

function ToolAlwaysKeyRoot(const ATool, AInputJson,
  ALogicalRoot: string): string;
var
  LScope, LCmd: string;
begin
  Result := '';
  if not ToolAlwaysSupported(ATool) then
    Exit;
  if ATool = TOOL_EXEC then
  begin
    LCmd := ExtractExecCommandLine(AInputJson);
    if not ExecAlwaysApplies(LCmd) then
      Exit;
    Result := ExecAlwaysKey(LCmd);
    Exit;
  end;
  LScope := ToolAlwaysScopeRoot(ATool, AInputJson, ALogicalRoot);
  if LScope = '' then
    Exit;
  Result := 'always:' + LowerCase(ATool) + ':' + LScope;
end;

function ToolAlwaysKey(const ATool, AInputJson: string): string;
begin
  Result := ToolAlwaysKeyRoot(ATool, AInputJson, '');
end;

function ExecCtxFromToolCtx(const ACtx: TToolContext): TExecCtx;
begin
  { Default 全清零：窄片尾部 §5b 两键恒零（旧胖签名冻结不进），
    ToolExec 侧经 Resolve 走缺省；逐字段拷贝避免 record 布局假设。
    R226：AllowExecChain 旧胖签名无此字段，恒 False（缺省拒链）。 }
  Result := Default(TExecCtx);
  Result.LogicalRoot := ACtx.LogicalRoot;
  Result.GitRepo := ACtx.GitRepo;
  Result.OnProgress := ACtx.OnProgress;
  Result.OnStream := ACtx.OnStream;
  Result.ExecTimeoutMs := ACtx.ExecTimeoutMs;
  Result.Sandbox := ACtx.Sandbox;
  Result.Cancel := ACtx.Cancel;
  Result.ReviewHighRisk := ACtx.ReviewHighRisk;
  Result.OnReviewCommand := ACtx.OnReviewCommand;
  Result.AllowExecChain := False;
end;

function NetCtxFromToolCtx(const ACtx: TToolContext): TNetCtx;
begin
  Result.LogicalRoot := ACtx.LogicalRoot;
  Result.Cancel := ACtx.Cancel;
  Result.NetAllowlist := ACtx.NetAllowlist;
  Result.NetDenylist := ACtx.NetDenylist;
  Result.NetProfile := ACtx.NetProfile;
  Result.FetchTimeoutMs := ACtx.FetchTimeoutMs;
  Result.FetchMaxBytes := ACtx.FetchMaxBytes;
end;

function ToolCtxFromSlices(const AExec: TExecCtx; const ANet: TNetCtx): TToolContext;
begin
  { R226：AllowExecChain 不回落旧胖签名（无此字段）；旧入口经 ExecCtxFromToolCtx
    恒 False，窄片直达才是放行面。 }
  Result := Default(TToolContext);
  Result.LogicalRoot := AExec.LogicalRoot;
  Result.GitRepo := AExec.GitRepo;
  Result.OnProgress := AExec.OnProgress;
  Result.OnStream := AExec.OnStream;
  Result.ExecTimeoutMs := AExec.ExecTimeoutMs;
  Result.Sandbox := AExec.Sandbox;
  Result.Cancel := AExec.Cancel;
  Result.ReviewHighRisk := AExec.ReviewHighRisk;
  Result.OnReviewCommand := AExec.OnReviewCommand;
  { Net 侧：LogicalRoot/Cancel 以 Exec 侧为准（同源快照一致）；裁决面取 Net 侧 }
  Result.NetAllowlist := ANet.NetAllowlist;
  Result.NetDenylist := ANet.NetDenylist;
  Result.NetProfile := ANet.NetProfile;
  Result.FetchTimeoutMs := ANet.FetchTimeoutMs;
  Result.FetchMaxBytes := ANet.FetchMaxBytes;
end;

procedure EmitExecProgress(const ACtx: TExecCtx; AKind: TToolProgressKind;
  const AToolName, AMsg: string; APercent: Integer);
var
  P: TToolProgress;
begin
  if not Assigned(ACtx.OnProgress) then Exit;
  P.Kind := AKind; P.ToolName := AToolName; P.Message := AMsg; P.Percent := APercent;
  ACtx.OnProgress(P);
end;

procedure EmitExecStream(const ACtx: TExecCtx; const AItem: TToolStreamItem);
begin
  if not Assigned(ACtx.OnStream) then Exit;
  ACtx.OnStream(AItem);
end;

function ToolGitStatusKindToStr(K: TToolGitStatusKind): string;
begin
  { T4：8 串与 workspace.git 真源逐字同序，单源守护见规则 11。 }
  case K of
    tgskNone: Result := 'none';
    tgskNew: Result := 'new';
    tgskModified: Result := 'modified';
    tgskDeleted: Result := 'deleted';
    tgskRenamed: Result := 'renamed';
    tgskTypeChange: Result := 'typechange';
    tgskConflicted: Result := 'conflicted';
    tgskIgnored: Result := 'ignored';
  end;
end;

{ F-B：纯判定位——阈值字面唯一出处是 config.ExecOomScoreAdjResolve；
  base 叶一行转发，保持叶内聚且阈值单源（base→config 朝内，见 check-modules）。 }
function OomScoreAdjResolve(V: Int64; out AOk: Boolean): Int64;
begin
  Result := code888.config.ExecOomScoreAdjResolve(V, AOk);
end;

{ D2-T5：空设备名单源实现（patch.IsDevNull 委托此函数；flock 叶保持内联，
  等价由 duplication 规则锁）。 }
function IsDevNullName(const APath: string): Boolean;
begin
  Result := (APath = '/dev/null') or (APath = 'dev/null') or
    (LowerCase(Trim(APath)) = 'nul');
end;

end.
