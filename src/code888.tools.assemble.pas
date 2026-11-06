unit code888.tools.assemble;

{**
 * tools.assemble — Phase 3 必达集装配单源（tools-reg 装配者）。
 * RegisterPhase3ToolsTo 为唯一装配入口；门面 code888.tools 仅窄转发。
 * 窄槽为主路：Exec 域经 RegisterExecInvoke，Net 域经 RegisterNetInvoke；
 * 胖槽经 RegisterFatBridge 补一轮同语义旧签名（旧调用方直达，REMOVAL_IN t18b 删除）。
 * 零拷贝：const 注册表引用 + TOwnedJson 视图透传；nil 表 fail-closed False。
 * 资源异常路径完整：AReg=nil 即 False；单项失败记 False 继续注册余项。
 * 分层：仅依赖 base/impl/reg + protocol/core；禁回指 tools 门面；
 * 禁引 workspace.*（装配所需 pc*/se* 取 protocol 单源）。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.json,
  code888.protocol.types,
  code888.protocol,
  code888.hooks,
  code888.tools.base,
  code888.tools.registry,
  code888.tools.mcp.store;

function RegisterPhase3ToolsTo(AReg: TToolRegistry): Boolean;

{ W2-T3 MCP dynamic assembly (stdio-first; AStore=nil uses default store). }
function RegisterMcpToolsTo(AReg: TToolRegistry; AStore: TMcpStore = nil): Boolean;
{ T-24: 逐工具注册（`server__tool`；gateway `server__call` 保留兼容）。
  目录为空即零注册；allowlist/disabled 在注册与执行两侧同源裁决。 }
function RegisterMcpToolDefsTo(AReg: TToolRegistry;
  AStore: TMcpStore = nil): Boolean;
function DeclareMcpLanes(AReg: TToolRegistry; AStore: TMcpStore = nil): Boolean;

{ W2-T4 elicitation→Question bridge (reg layer; base cannot depend on
  question impl). Single question {Header:Server, Text:Prompt,
  Options:[{Caption:Key}]} single-select; accept maps to Value=Key +
  not-cancelled, refuse/no-provider/invalid maps to cancelled fail-closed.
  Default not installed (fail-closed holds); install/uninstall mirror
  SetQuestionProvider startup semantics. No new TUI modal. }
function McpElicitBridgeToQuestion(const AReq: TMcpElicitRequest): TMcpElicitResult;
procedure McpInstallQuestionBridge;
procedure McpUninstallQuestionBridge;

{ W2-T6 close→failed + ToolListChanged broadcast via hooks existing fanout
  (htWorkspaceEvent kind 'ToolListChanged'; no new THookType). Composes
  wire close (transport) + store NoteClosed (failed + flight clear). }
function McpCloseAndBroadcast(AStore: TMcpStore; AHooks: THookRegistry;
  const AServer: string): Boolean;

{ D2-T4b：全量显式 lane 声明单源（装配尾部下达；值与 SchedChannelOf
  启发输出 1:1 对齐，任一标错即门测 TestLaneTableAgreement 转红。
  名例外 run_agent→tlAgent、image_generate→tlMedia；seProcess→tlExec；
  seNetwork→tlNet；seFilesystem→tlFile；seSessionMeta/seNone→tlMeta）。 }
function DeclarePhase3Lanes(AReg: TToolRegistry): Boolean;

implementation

uses
  nextpas.core.json.builder,
  nextpas.core.json.types,
  nextpas.core.json.value,
  nextpas.core.text,
  nextpas.core.time,
  code888.version,
  code888.tools.fs,
  code888.tools.git,
  code888.tools.exec,
  code888.tools.meta,
  code888.tools.search,
  code888.tools.question,
  code888.tools.patch,
  code888.tools.lsp,
  code888.tools.skill,
  code888.tools.fetch,
  code888.tools.media,
  code888.tools.mcp,
  code888.tools.mcp.wire,
  code888.tools.truncate,
  code888.tools.errors;

{ 胖实现窄桥接（Exec 域；经 base ToolCtxFromSlices 单源投影，Net 侧取空；
  本组胖实现仅读 LogicalRoot/GitRepo，其余执行侧字段透传）。 }
function AssembleGitStatusExec(const ACtx: TExecCtx; const AInput: TJsonValue; out AResult: TToolResult): Boolean;
var
  LNet: TNetCtx;
  LCtx: TToolContext;
begin
  LNet := Default(TNetCtx);
  LCtx := ToolCtxFromSlices(ACtx, LNet);
  Result := code888.tools.git.ToolGitStatus(LCtx, AInput, AResult);
end;

function AssembleGitDiffExec(const ACtx: TExecCtx; const AInput: TJsonValue; out AResult: TToolResult): Boolean;
var
  LNet: TNetCtx;
  LCtx: TToolContext;
begin
  LNet := Default(TNetCtx);
  LCtx := ToolCtxFromSlices(ACtx, LNet);
  Result := code888.tools.git.ToolGitDiff(LCtx, AInput, AResult);
end;

function AssembleRunAgentExec(const ACtx: TExecCtx; const AInput: TJsonValue; out AResult: TToolResult): Boolean;
var
  LNet: TNetCtx;
  LCtx: TToolContext;
begin
  LNet := Default(TNetCtx);
  LCtx := ToolCtxFromSlices(ACtx, LNet);
  Result := code888.tools.meta.ToolRunAgentGuard(LCtx, AInput, AResult);
end;

function AssembleTodoExec(const ACtx: TExecCtx; const AInput: TJsonValue; out AResult: TToolResult): Boolean;
var
  LNet: TNetCtx;
  LCtx: TToolContext;
begin
  LNet := Default(TNetCtx);
  LCtx := ToolCtxFromSlices(ACtx, LNet);
  Result := code888.tools.meta.ToolTodo(LCtx, AInput, AResult);
end;

function AssemblePlanExec(const ACtx: TExecCtx; const AInput: TJsonValue; out AResult: TToolResult): Boolean;
var
  LNet: TNetCtx;
  LCtx: TToolContext;
begin
  LNet := Default(TNetCtx);
  LCtx := ToolCtxFromSlices(ACtx, LNet);
  Result := code888.tools.meta.ToolPlan(LCtx, AInput, AResult);
end;

function AssemblePlanExitExec(const ACtx: TExecCtx; const AInput: TJsonValue; out AResult: TToolResult): Boolean;
var
  LNet: TNetCtx;
  LCtx: TToolContext;
begin
  LNet := Default(TNetCtx);
  LCtx := ToolCtxFromSlices(ACtx, LNet);
  Result := code888.tools.meta.ToolPlanExit(LCtx, AInput, AResult);
end;

function AssembleQuestionExec(const ACtx: TExecCtx; const AInput: TJsonValue; out AResult: TToolResult): Boolean;
var
  LNet: TNetCtx;
  LCtx: TToolContext;
begin
  LNet := Default(TNetCtx);
  LCtx := ToolCtxFromSlices(ACtx, LNet);
  Result := code888.tools.question.ToolQuestion(LCtx, AInput, AResult);
end;

function AssembleLspExec(const ACtx: TExecCtx; const AInput: TJsonValue; out AResult: TToolResult): Boolean;
var
  LNet: TNetCtx;
  LCtx: TToolContext;
begin
  LNet := Default(TNetCtx);
  LCtx := ToolCtxFromSlices(ACtx, LNet);
  Result := code888.tools.lsp.ToolLsp(LCtx, AInput, AResult);
end;

function AssembleLspDiagnosticsExec(const ACtx: TExecCtx; const AInput: TJsonValue; out AResult: TToolResult): Boolean;
var
  LNet: TNetCtx;
  LCtx: TToolContext;
begin
  LNet := Default(TNetCtx);
  LCtx := ToolCtxFromSlices(ACtx, LNet);
  Result := code888.tools.lsp.ToolLspDiagnostics(LCtx, AInput, AResult);
end;

function AssembleSkillExec(const ACtx: TExecCtx; const AInput: TJsonValue; out AResult: TToolResult): Boolean;
var
  LNet: TNetCtx;
  LCtx: TToolContext;
begin
  LNet := Default(TNetCtx);
  LCtx := ToolCtxFromSlices(ACtx, LNet);
  Result := code888.tools.skill.ToolSkill(LCtx, AInput, AResult);
end;

{ 胖实现窄桥接（Net 域；LogicalRoot/Cancel 取 Net 侧，裁决面取 Net 侧）。 }
function AssembleFetchToolCtx(const ACtx: TToolContext;
  const AInput: TJsonValue; out AResult: TToolResult): Boolean;
var
  LNet: TNetCtx;
begin
  { R931：FetchUrl 是重载函数（TNetCtx/TToolContext 两形）。胖桥若直接
    对 `@ToolFetchUrl` 做 TToolInvoke 强转，FPC 会绑定到先声明的 TNetCtx
    重载，把 TToolContext 内存按 TNetCtx 解读——裁决面读成空 allowlist /
    profile=0，生产路径所有 fetch 都被误拒（门测只走窄签名，长期未暴露）。
    这里显式投影后再调窄重载，注册表只存本适配器。 }
  LNet := NetCtxFromToolCtx(ACtx);
  Result := code888.tools.fetch.ToolFetchUrl(LNet, AInput, AResult);
end;

function AssembleImageGenerateNet(const ACtx: TNetCtx; const AInput: TJsonValue; out AResult: TToolResult): Boolean;
var
  LExec: TExecCtx;
  LCtx: TToolContext;
begin
  LExec := Default(TExecCtx);
  LExec.LogicalRoot := ACtx.LogicalRoot;
  LExec.Cancel := ACtx.Cancel;
  LCtx := ToolCtxFromSlices(LExec, ACtx);
  Result := code888.tools.media.ToolImageGenerate(LCtx, AInput, AResult);
end;

function RegisterPhase3ToolsTo(AReg: TToolRegistry): Boolean;
var
  B: IJsonBuilder;
  ReadCap, ListCap, GitStatusCap, GitDiffCap: TToolCapabilities;
  LspCap: TToolCapabilities;
  WriteCap, ExecCap, AgentCap, TodoCap, PlanCap: TToolCapabilities;
  PlanExitCap, FetchCap: TToolCapabilities;
begin
  if AReg = nil then Exit(False);
  Result := True;
  ReadCap := DefaultToolCapabilities;
  ReadCap.Parallel := True; ReadCap.IsReadOnly := True; ReadCap.Streamable := False; ReadCap.Idempotent := True;
  ListCap := ReadCap;
  { T-22：Git 两工具不并行——core 经 libgit2 后端（workspace.git 显式注册
    libgit2 factory），同一仓库句柄非线程安全；tools CONTRACT §6 既有冻结
    结论与实现此前不一致（cap 误声明 Parallel=True），并行 wave 上线后必须
    按契约 fail-closed，否则同批两 git 调用会并发进 libgit2。 }
  GitStatusCap := ReadCap; GitStatusCap.Parallel := False;
  GitDiffCap := ReadCap; GitDiffCap.Parallel := False;
  { T-22：LSP 管理器持进程内服务器表且无互斥；并行 wave 只收无共享
    可变状态的只读工具，故 LSP 两工具显式不并行（与 lane 同通道不变）。 }
  LspCap := ReadCap; LspCap.Parallel := False;
  WriteCap := DefaultToolCapabilities; WriteCap.Parallel := False; WriteCap.IsReadOnly := False; WriteCap.Idempotent := False;
  ExecCap := DefaultToolCapabilities; ExecCap.Parallel := False; ExecCap.IsReadOnly := False; ExecCap.Idempotent := False; ExecCap.NeedsConfirm := True; ExecCap.Streamable := True;
  AgentCap := DefaultToolCapabilities; AgentCap.Parallel := False; AgentCap.IsReadOnly := True; AgentCap.Idempotent := False; AgentCap.NeedsConfirm := True; AgentCap.Streamable := False;
  B := JsonBuilder(256);
  B.BeginObject; B.Key('type'); B.Str('object'); B.Key('properties'); B.BeginObject;
  B.Key('path'); B.BeginObject; B.Key('type'); B.Str('string'); B.EndObject;
  B.Key('offset'); B.BeginObject; B.Key('type'); B.Str('integer');
  B.Key('description'); B.Str('1-indexed first line (default 1)'); B.EndObject;
  B.Key('limit'); B.BeginObject; B.Key('type'); B.Str('integer');
  B.Key('description'); B.Str('max lines to return (default: to end of file)'); B.EndObject;
  B.EndObject;
  B.Key('required'); B.BeginArray; B.Str('path'); B.EndArray; B.EndObject;
  if not AReg.RegisterExecInvoke(TOOL_READFILE, 'Read a file from the logical root', TOwnedJson(B.ToString), pcRead, seFilesystem, @code888.tools.fs.ToolReadFile, ReadCap) then Result := False;
  B := JsonBuilder(128);
  B.BeginObject; B.Key('type'); B.Str('object'); B.Key('properties'); B.BeginObject;
  B.Key('path'); B.BeginObject; B.Key('type'); B.Str('string'); B.EndObject; B.EndObject; B.EndObject;
  if not AReg.RegisterExecInvoke(TOOL_LISTDIR, 'List directory contents', TOwnedJson(B.ToString), pcRead, seFilesystem, @code888.tools.fs.ToolListDir, ListCap) then Result := False;
  B := JsonBuilder(32);
  B.BeginObject; B.Key('type'); B.Str('object'); B.Key('properties'); B.BeginObject; B.EndObject; B.EndObject;
  if not AReg.RegisterExecInvoke(TOOL_GITSTATUS, 'Show git repository status', TOwnedJson(B.ToString), pcRead, seFilesystem, @AssembleGitStatusExec, GitStatusCap) then Result := False;
  B := JsonBuilder(128);
  B.BeginObject; B.Key('type'); B.Str('object'); B.Key('properties'); B.BeginObject;
  B.Key('ref'); B.BeginObject; B.Key('type'); B.Str('string'); B.EndObject; B.EndObject; B.EndObject;
  if not AReg.RegisterExecInvoke(TOOL_GITDIFF, 'Show git diff', TOwnedJson(B.ToString), pcRead, seFilesystem, @AssembleGitDiffExec, GitDiffCap) then Result := False;
  B := JsonBuilder(128);
  B.BeginObject; B.Key('type'); B.Str('object'); B.Key('properties'); B.BeginObject;
  B.Key('path'); B.BeginObject; B.Key('type'); B.Str('string'); B.EndObject;
  B.Key('content'); B.BeginObject; B.Key('type'); B.Str('string'); B.EndObject; B.EndObject;
  B.Key('required'); B.BeginArray; B.Str('path'); B.Str('content'); B.EndArray; B.EndObject;
  if not AReg.RegisterExecInvoke(TOOL_WRITEFILE, 'Write a file to the logical root', TOwnedJson(B.ToString), pcWrite, seFilesystem, @code888.tools.fs.ToolWriteFile, WriteCap) then Result := False;
  B := JsonBuilder(128);
  B.BeginObject; B.Key('type'); B.Str('object'); B.Key('properties'); B.BeginObject;
  B.Key('command'); B.BeginObject; B.Key('type'); B.Str('string'); B.EndObject;
  B.Key('cmd'); B.BeginObject; B.Key('type'); B.Str('string'); B.EndObject; B.EndObject; B.EndObject;
  if not AReg.RegisterExecInvoke(TOOL_EXEC, 'Execute a shell command', TOwnedJson(B.ToString), pcExec, seProcess, @code888.tools.exec.ToolExec, ExecCap) then Result := False;
  B := JsonBuilder(512);
  B.BeginObject; B.Key('type'); B.Str('object'); B.Key('properties'); B.BeginObject;
  B.Key('op'); B.BeginObject; B.Key('type'); B.Str('string'); B.Key('description'); B.Str('create|write|read|resize|kill|snapshot'); B.EndObject;
  B.Key('id'); B.BeginObject; B.Key('type'); B.Str('string'); B.EndObject;
  B.Key('path'); B.BeginObject; B.Key('type'); B.Str('string'); B.EndObject;
  B.Key('args'); B.BeginObject; B.Key('type'); B.Str('array'); B.EndObject;
  B.Key('cwd'); B.BeginObject; B.Key('type'); B.Str('string'); B.EndObject;
  B.Key('cols'); B.BeginObject; B.Key('type'); B.Str('integer'); B.EndObject;
  B.Key('rows'); B.BeginObject; B.Key('type'); B.Str('integer'); B.EndObject;
  B.Key('data'); B.BeginObject; B.Key('type'); B.Str('string'); B.EndObject;
  B.Key('after'); B.BeginObject; B.Key('type'); B.Str('integer'); B.EndObject;
  B.Key('max_bytes'); B.BeginObject; B.Key('type'); B.Str('integer'); B.EndObject;
  B.EndObject;
  B.Key('required'); B.BeginArray; B.Str('op'); B.Str('id'); B.EndArray; B.EndObject;
  if not AReg.RegisterExecInvoke(code888.tools.exec.TOOL_TERMINAL, 'Run an interactive pseudo-terminal session (create/write/read/resize/kill/snapshot; cursor replay; sandboxed create only)', TOwnedJson(B.ToString), pcExec, seProcess, @code888.tools.exec.ToolTerminal, ExecCap) then Result := False;
  B := JsonBuilder(128);
  B.BeginObject; B.Key('type'); B.Str('object'); B.Key('properties'); B.BeginObject;
  B.Key('prompt'); B.BeginObject; B.Key('type'); B.Str('string'); B.EndObject; B.EndObject;
  B.Key('required'); B.BeginArray; B.Str('prompt'); B.EndArray; B.EndObject;
  if not AReg.RegisterExecInvoke(TOOL_RUN_AGENT, 'Start a subagent that runs an independent task; the result is returned as tool output', TOwnedJson(B.ToString), pcRead, seProcess, @AssembleRunAgentExec, AgentCap) then Result := False;
  B := JsonBuilder(512);
  B.BeginObject; B.Key('type'); B.Str('object'); B.Key('properties'); B.BeginObject;
  B.Key('items'); B.BeginObject; B.Key('type'); B.Str('array'); B.Key('items'); B.BeginObject;
  B.Key('type'); B.Str('object'); B.Key('properties'); B.BeginObject;
  B.Key('content'); B.BeginObject; B.Key('type'); B.Str('string'); B.EndObject;
  B.Key('status'); B.BeginObject; B.Key('type'); B.Str('string'); B.EndObject; B.EndObject;
  B.Key('required'); B.BeginArray; B.Str('content'); B.EndArray; B.EndObject; B.EndObject; B.EndObject;
  B.Key('required'); B.BeginArray; B.Str('items'); B.EndArray; B.EndObject;
  TodoCap := DefaultToolCapabilities; TodoCap.Parallel := False; TodoCap.IsReadOnly := False; TodoCap.Idempotent := True; TodoCap.NeedsConfirm := False;
  if not AReg.RegisterExecInvoke(TOOL_TODO, 'Maintain the explicit task checklist (full replacement of the previous list). items: [{content, status}] with status one of pending|in_progress|completed|cancelled (default pending). Call this to break work into visible steps; the UI shows the checklist with progress.', TOwnedJson(B.ToString), pcPure, seSessionMeta, @AssembleTodoExec, TodoCap) then Result := False;
  B := JsonBuilder(128);
  B.BeginObject; B.Key('type'); B.Str('object'); B.Key('properties'); B.BeginObject;
  B.Key('content'); B.BeginObject; B.Key('type'); B.Str('string'); B.EndObject; B.EndObject;
  B.Key('required'); B.BeginArray; B.Str('content'); B.EndArray; B.EndObject;
  PlanCap := DefaultToolCapabilities; PlanCap.Parallel := False; PlanCap.IsReadOnly := False; PlanCap.Idempotent := True; PlanCap.NeedsConfirm := False;
  { B3b：plan 提案走 policy 确认（pcMeta：默认档 NeedConfirm → TUI 模态批准，
    workspace/full-access 免问；静态 NeedsConfirm 不动，test_tools 静态断言延续） }
  if not AReg.RegisterExecInvoke(TOOL_PLAN, 'Submit the current implementation plan as a single text block (full replacement of the previous plan). The UI shows the latest plan while you work; call it again to revise. Submitting asks the user for approval (y/n); a denied plan is recorded but not shown, revise and submit again.', TOwnedJson(B.ToString), pcMeta, seSessionMeta, @AssemblePlanExec, PlanCap) then Result := False;
  { Wave 4 刀 14：plan_exit——plan 完工问询切 build。静态 NeedsConfirm=True：
    无确认通道（headless 无回调）直接 fail-closed 拒绝；plan 只读模式放行
    （planmode 门）；审计沿 TOOL_PLAN 轨（名区分）。 }
  PlanExitCap := PlanCap;
  PlanExitCap.NeedsConfirm := True;
  B := JsonBuilder(64);
  B.BeginObject; B.Key('type'); B.Str('object'); B.Key('properties'); B.BeginObject; B.EndObject; B.EndObject;
  if not AReg.RegisterExecInvoke(TOOL_PLAN_EXIT, 'Signal the implementation plan is final and ask the user to switch to build mode. The user approves (plan done, start building) or denies (keep planning) via the confirmation channel.', TOwnedJson(B.ToString), pcMeta, seSessionMeta, @AssemblePlanExitExec, PlanExitCap) then Result := False;
  B := JsonBuilder(256);
  B.BeginObject; B.Key('type'); B.Str('object'); B.Key('properties'); B.BeginObject;
  B.Key('pattern'); B.BeginObject; B.Key('type'); B.Str('string');
  B.Key('description'); B.Str('literal substring to find (required)'); B.EndObject;
  B.Key('path'); B.BeginObject; B.Key('type'); B.Str('string');
  B.Key('description'); B.Str('subdirectory scope, default logical root'); B.EndObject;
  B.Key('glob'); B.BeginObject; B.Key('type'); B.Str('string');
  B.Key('description'); B.Str('file filter glob, default *'); B.EndObject;
  B.Key('case_insensitive'); B.BeginObject; B.Key('type'); B.Str('boolean'); B.EndObject;
  B.Key('max_results'); B.BeginObject; B.Key('type'); B.Str('integer'); B.EndObject;
  B.EndObject;
  B.Key('required'); B.BeginArray; B.Str('pattern'); B.EndArray; B.EndObject;
  if not AReg.RegisterExecInvoke(TOOL_GREP, 'Search file contents for a literal substring (recursive, bounded; skips dot dirs, binaries, oversized files)', TOwnedJson(B.ToString), pcRead, seFilesystem, @code888.tools.search.ToolGrep, ReadCap) then Result := False;
  B := JsonBuilder(128);
  B.BeginObject; B.Key('type'); B.Str('object'); B.Key('properties'); B.BeginObject;
  B.Key('pattern'); B.BeginObject; B.Key('type'); B.Str('string');
  B.Key('description'); B.Str('glob pattern, ** crosses directories (required)'); B.EndObject;
  B.Key('path'); B.BeginObject; B.Key('type'); B.Str('string');
  B.Key('description'); B.Str('subdirectory scope, default logical root'); B.EndObject;
  B.Key('max_results'); B.BeginObject; B.Key('type'); B.Str('integer'); B.EndObject;
  B.EndObject;
  B.Key('required'); B.BeginArray; B.Str('pattern'); B.EndArray; B.EndObject;
  if not AReg.RegisterExecInvoke(TOOL_GLOB, 'List files matching a glob pattern (recursive, bounded)', TOwnedJson(B.ToString), pcRead, seFilesystem, @code888.tools.search.ToolGlob, ListCap) then Result := False;
  B := JsonBuilder(512);
  B.BeginObject; B.Key('type'); B.Str('object'); B.Key('properties'); B.BeginObject;
  B.Key('questions'); B.BeginObject; B.Key('type'); B.Str('array');
  B.Key('description'); B.Str('one round of questions (max 8), each {header?, question, options:[label|{label,description}], multi_select?}'); B.EndObject;
  B.EndObject;
  B.Key('required'); B.BeginArray; B.Str('questions'); B.EndArray; B.EndObject;
  { pcMeta: 默认档走 policy 确认（同 TOOL_PLAN 范式）；静态 NeedsConfirm 不动 }
  if not AReg.RegisterExecInvoke(TOOL_QUESTION, 'Ask the user one round of structured questions (headers, options, single/multi select); use when a decision needs human input', TOwnedJson(B.ToString), pcMeta, seSessionMeta, @AssembleQuestionExec, PlanCap) then Result := False;
  B := JsonBuilder(128);
  B.BeginObject; B.Key('type'); B.Str('object'); B.Key('properties'); B.BeginObject;
  B.Key('patch'); B.BeginObject; B.Key('type'); B.Str('string');
  B.Key('description'); B.Str('unified diff text (required)'); B.EndObject;
  B.Key('dry_run'); B.BeginObject; B.Key('type'); B.Str('boolean');
  B.Key('description'); B.Str('validate only, do not write'); B.EndObject;
  B.EndObject;
  B.Key('required'); B.BeginArray; B.Str('patch'); B.EndArray; B.EndObject;
  if not AReg.RegisterExecInvoke(TOOL_APPLYPATCH, 'Apply a unified diff to files under the logical root (exact match, no fuzz; supports create/modify/delete; dry_run validates only)', TOwnedJson(B.ToString), pcWrite, seFilesystem, @code888.tools.patch.ToolApplyPatch, WriteCap) then Result := False;
  B := JsonBuilder(512);
  B.BeginObject; B.Key('type'); B.Str('object'); B.Key('properties'); B.BeginObject;
  B.Key('operation'); B.BeginObject; B.Key('type'); B.Str('string');
  B.Key('description'); B.Str('symbols|workspace_symbols|definition|references|callers/callees (required)'); B.EndObject;
  B.Key('path'); B.BeginObject; B.Key('type'); B.Str('string');
  B.Key('description'); B.Str('file path under the logical root (required; selects the language server)'); B.EndObject;
  B.Key('line'); B.BeginObject; B.Key('type'); B.Str('integer');
  B.Key('description'); B.Str('1-based line (position ops, default 1)'); B.EndObject;
  B.Key('character'); B.BeginObject; B.Key('type'); B.Str('integer');
  B.Key('description'); B.Str('1-based character (position ops, default 1)'); B.EndObject;
  B.Key('query'); B.BeginObject; B.Key('type'); B.Str('string');
  B.Key('description'); B.Str('workspace_symbols filter (default all)'); B.EndObject;
  B.EndObject;
  B.Key('required'); B.BeginArray; B.Str('operation'); B.Str('path'); B.EndArray; B.EndObject;
  if not AReg.RegisterExecInvoke(TOOL_LSP, 'Query a language server (symbols, definitions, references, callers/callees); read-only code intelligence', TOwnedJson(B.ToString), pcRead, seFilesystem, @AssembleLspExec, LspCap) then Result := False;
  B := JsonBuilder(128);
  B.BeginObject; B.Key('type'); B.Str('object'); B.Key('properties'); B.BeginObject;
  B.Key('path'); B.BeginObject; B.Key('type'); B.Str('string');
  B.Key('description'); B.Str('file path under the logical root (required)'); B.EndObject;
  B.EndObject;
  B.Key('required'); B.BeginArray; B.Str('path'); B.EndArray; B.EndObject;
  if not AReg.RegisterExecInvoke(TOOL_LSPDIAGNOSTICS, 'Get language-server diagnostics for a file as a <diagnostics> block for context reinjection', TOwnedJson(B.ToString), pcRead, seFilesystem, @AssembleLspDiagnosticsExec, LspCap) then Result := False;
  { Wave 4 刀 15：skill 按需加载（项目/.code888/skills + 全局；只读；{name}） }
  B := JsonBuilder(128);
  B.BeginObject; B.Key('type'); B.Str('object'); B.Key('properties'); B.BeginObject;
  B.Key('name'); B.BeginObject; B.Key('type'); B.Str('string');
  B.Key('description'); B.Str('skill name (required)'); B.EndObject;
  B.EndObject;
  B.Key('required'); B.BeginArray; B.Str('name'); B.EndArray; B.EndObject;
  if not AReg.RegisterExecInvoke(TOOL_SKILL, 'Load a skill by name and return its SKILL.md body for the current task (discovers project .code888/skills plus global skills; project wins on name clash)', TOwnedJson(B.ToString), pcRead, seFilesystem, @AssembleSkillExec, ReadCap) then Result := False;
  { K3-2: FetchUrl——pcNet 串行只读；裁决经 StrategyNet，传输唯一收敛 fetch 单元 }
  FetchCap := DefaultToolCapabilities; FetchCap.Parallel := False; FetchCap.IsReadOnly := True; FetchCap.Idempotent := True; FetchCap.NeedsConfirm := False; FetchCap.Streamable := False;
  B := JsonBuilder(128);
  B.BeginObject; B.Key('type'); B.Str('object'); B.Key('properties'); B.BeginObject;
  B.Key('url'); B.BeginObject; B.Key('type'); B.Str('string');
  B.Key('description'); B.Str('http(s) URL to fetch (required)'); B.EndObject;
  B.Key('max_bytes'); B.BeginObject; B.Key('type'); B.Str('integer');
  B.Key('description'); B.Str('max body bytes kept (default output cap, max 1MiB)'); B.EndObject;
  B.Key('timeout_ms'); B.BeginObject; B.Key('type'); B.Str('integer');
  B.Key('description'); B.Str('fetch timeout ms (default 30000, max 120000)'); B.EndObject;
  B.EndObject;
  B.Key('required'); B.BeginArray; B.Str('url'); B.EndArray; B.EndObject;
  if not AReg.RegisterNetInvoke(TOOL_FETCHURL, 'Fetch an http(s) URL as text (bounded; allowlist-gated via tools.net_allowed_domains)', TOwnedJson(B.ToString), pcNet, seNetwork, @code888.tools.fetch.ToolFetchUrl, FetchCap) then Result := False;
  { K6.9：多媒体生成网关（pcNet 串行非只读；fail-closed 无提供方；
    语音 kind 明确后继拒绝） }
  B := JsonBuilder(128);
  B.BeginObject; B.Key('type'); B.Str('object'); B.Key('properties'); B.BeginObject;
  B.Key('kind'); B.BeginObject; B.Key('type'); B.Str('string');
  B.Key('description'); B.Str('image only (voice is a successor)'); B.EndObject;
  B.Key('prompt'); B.BeginObject; B.Key('type'); B.Str('string');
  B.Key('description'); B.Str('image description (required, max 2000 chars)'); B.EndObject;
  B.Key('size'); B.BeginObject; B.Key('type'); B.Str('string');
  B.Key('description'); B.Str('1024x1024/1024x1792/1792x1024 (default 1024x1024)'); B.EndObject;
  B.Key('count'); B.BeginObject; B.Key('type'); B.Str('integer');
  B.Key('description'); B.Str('1..4 (default 1)'); B.EndObject;
  B.EndObject;
  B.Key('required'); B.BeginArray; B.Str('prompt'); B.EndArray; B.EndObject;
  if not AReg.RegisterNetInvoke(TOOL_IMAGE_GENERATE, 'Generate images from a text prompt (bounded; fail-closed without an image provider; voice is a successor)', TOwnedJson(B.ToString), pcNet, seNetwork, @AssembleImageGenerateNet, FetchCap) then Result := False;
  { 一轮兼容胖桥：窄槽为主路，胖槽补同语义旧签名（双重载取胖重载；
    单签名即原生胖实现；Assemble* 包装的取被包装胖实现）；
    旧调用方（runtime turn/FindTool）经胖槽直达，REMOVAL_IN t18b 删除。 }
  if not AReg.RegisterFatBridge(TOOL_READFILE, TToolInvoke(@code888.tools.fs.ToolReadFile)) then Result := False;
  if not AReg.RegisterFatBridge(TOOL_LISTDIR, TToolInvoke(@code888.tools.fs.ToolListDir)) then Result := False;
  if not AReg.RegisterFatBridge(TOOL_GITSTATUS, TToolInvoke(@code888.tools.git.ToolGitStatus)) then Result := False;
  if not AReg.RegisterFatBridge(TOOL_GITDIFF, TToolInvoke(@code888.tools.git.ToolGitDiff)) then Result := False;
  if not AReg.RegisterFatBridge(TOOL_WRITEFILE, TToolInvoke(@code888.tools.fs.ToolWriteFile)) then Result := False;
  if not AReg.RegisterFatBridge(TOOL_EXEC, TToolInvoke(@code888.tools.exec.ToolExec)) then Result := False;
  if not AReg.RegisterFatBridge(code888.tools.exec.TOOL_TERMINAL, TToolInvoke(@code888.tools.exec.ToolTerminal)) then Result := False;
  if not AReg.RegisterFatBridge(TOOL_RUN_AGENT, TToolInvoke(@code888.tools.meta.ToolRunAgentGuard)) then Result := False;
  if not AReg.RegisterFatBridge(TOOL_TODO, TToolInvoke(@code888.tools.meta.ToolTodo)) then Result := False;
  if not AReg.RegisterFatBridge(TOOL_PLAN, TToolInvoke(@code888.tools.meta.ToolPlan)) then Result := False;
  if not AReg.RegisterFatBridge(TOOL_PLAN_EXIT, TToolInvoke(@code888.tools.meta.ToolPlanExit)) then Result := False;
  if not AReg.RegisterFatBridge(TOOL_GREP, TToolInvoke(@code888.tools.search.ToolGrep)) then Result := False;
  if not AReg.RegisterFatBridge(TOOL_GLOB, TToolInvoke(@code888.tools.search.ToolGlob)) then Result := False;
  if not AReg.RegisterFatBridge(TOOL_QUESTION, TToolInvoke(@code888.tools.question.ToolQuestion)) then Result := False;
  if not AReg.RegisterFatBridge(TOOL_APPLYPATCH, TToolInvoke(@code888.tools.patch.ToolApplyPatch)) then Result := False;
  if not AReg.RegisterFatBridge(TOOL_LSP, TToolInvoke(@code888.tools.lsp.ToolLsp)) then Result := False;
  if not AReg.RegisterFatBridge(TOOL_LSPDIAGNOSTICS, TToolInvoke(@code888.tools.lsp.ToolLspDiagnostics)) then Result := False;
  if not AReg.RegisterFatBridge(TOOL_SKILL, TToolInvoke(@code888.tools.skill.ToolSkill)) then Result := False;
  if not AReg.RegisterFatBridge(TOOL_FETCHURL, TToolInvoke(@AssembleFetchToolCtx)) then Result := False;
  if not AReg.RegisterFatBridge(TOOL_IMAGE_GENERATE, TToolInvoke(@code888.tools.media.ToolImageGenerate)) then Result := False;
  if not DeclarePhase3Lanes(AReg) then Result := False;
end;

function DeclarePhase3Lanes(AReg: TToolRegistry): Boolean;
begin
  if AReg = nil then Exit(False);
  Result := True;
  if not AReg.SetToolLane(TOOL_READFILE, tlFile) then Result := False;
  if not AReg.SetToolLane(TOOL_LISTDIR, tlFile) then Result := False;
  if not AReg.SetToolLane(TOOL_GITSTATUS, tlFile) then Result := False;
  if not AReg.SetToolLane(TOOL_GITDIFF, tlFile) then Result := False;
  if not AReg.SetToolLane(TOOL_WRITEFILE, tlFile) then Result := False;
  if not AReg.SetToolLane(TOOL_EXEC, tlExec) then Result := False;
  if not AReg.SetToolLane(code888.tools.exec.TOOL_TERMINAL, tlExec) then Result := False;
  if not AReg.SetToolLane(TOOL_RUN_AGENT, tlAgent) then Result := False;
  if not AReg.SetToolLane(TOOL_TODO, tlMeta) then Result := False;
  if not AReg.SetToolLane(TOOL_PLAN, tlMeta) then Result := False;
  if not AReg.SetToolLane(TOOL_PLAN_EXIT, tlMeta) then Result := False;
  if not AReg.SetToolLane(TOOL_GREP, tlFile) then Result := False;
  if not AReg.SetToolLane(TOOL_GLOB, tlFile) then Result := False;
  if not AReg.SetToolLane(TOOL_QUESTION, tlMeta) then Result := False;
  if not AReg.SetToolLane(TOOL_APPLYPATCH, tlFile) then Result := False;
  if not AReg.SetToolLane(TOOL_LSP, tlFile) then Result := False;
  if not AReg.SetToolLane(TOOL_LSPDIAGNOSTICS, tlFile) then Result := False;
  if not AReg.SetToolLane(TOOL_SKILL, tlFile) then Result := False;
  if not AReg.SetToolLane(TOOL_FETCHURL, tlNet) then Result := False;
  if not AReg.SetToolLane(TOOL_IMAGE_GENERATE, tlMedia) then Result := False;
  if not DeclareMcpLanes(AReg) then Result := False;
end;

{ W2-T3 generation claim 已下沉 registry 实例（T-24）：全局缓存会让
  新 registry 误判已注册，故由 TToolRegistry.ClaimGeneration 承载去重。 }

function McpInputStr(const AInput: TJsonValue; const AKey: string): string;
var
  V: TJsonValue;
begin
  Result := '';
  if not AInput.IsObject then Exit;
  V := AInput.ObjectGet(AKey);
  if V.IsValid and (V.Kind = jnkString) then Result := V.AsStr.ToString;
end;

{ T-24: 逐工具执行（`server__tool`）。工具名由 runtime 经
  TExecCtx.ToolName 单源填入；allowlist/disabled 与 gateway 同源。 }
function McpToolExec(const ACtx: TExecCtx;
  const AInput: TJsonValue; out AResult: TToolResult): Boolean;
var
  Srv, Tl: string;
  S: TMcpStore;
  ArgsJson, ResJson, WErr: string;
begin
  AResult := Default(TToolResult);
  Srv := '';
  Tl := '';
  if not code888.tools.mcp.store.McpSplitToolName(ACtx.ToolName, Srv, Tl) then
  begin
    AResult := MakeToolResultError('', esExecuting,
      'mcp tool: missing qualified tool name');
    TruncateToolResult(AResult);
    Exit(False);
  end;
  S := GetMcpStore;
  if S = nil then
  begin
    AResult := MakeToolResultError('', esExecuting,
      'mcp tool: store unavailable');
    TruncateToolResult(AResult);
    Exit(False);
  end;
  if not S.ToolAllowed(Srv, Tl) then
  begin
    AResult := MakeToolResultError('', esExecuting,
      'mcp tool not allowed: ' + Srv + '__' + Tl);
    TruncateToolResult(AResult);
    Exit(False);
  end;
  if S.IsDisabled(Srv, Tl) then
  begin
    AResult := MakeToolResultError('', esExecuting,
      'mcp tool disabled: ' + Srv + '__' + Tl);
    TruncateToolResult(AResult);
    Exit(False);
  end;
  ArgsJson := '{}';
  if AInput.IsValid then
  begin
    try
      ArgsJson := JsonStringify(AInput);
    except
      ArgsJson := '{}';
    end;
    if ArgsJson = '' then
      ArgsJson := '{}';
  end;
  try
    if code888.tools.mcp.wire.McpWireCallTool(S, Srv, Tl, ArgsJson,
      ACtx.ExecTimeoutMs, Int64(GetTickCount64), ACtx.Cancel,
      ResJson, WErr) then
    begin
      if ResJson = '' then
        ResJson := '{}';
      AResult := MakeToolResultOkJson('', TOwnedJson(ResJson));
      TruncateToolResult(AResult);
      Exit(True);
    end;
  except
    AResult := MakeToolResultError('', esExecuting, 'mcp wire: call failed');
    TruncateToolResult(AResult);
    Exit(False);
  end;
  if WErr = '' then
    WErr := 'mcp wire: call failed';
  AResult := MakeToolResultError('', esExecuting, WErr);
  TruncateToolResult(AResult);
  Result := False;
end;

{ W2-T3 MCP gateway (stdio-first; wire fills transport).
  Disabled gate + truncate hold; generation-agnostic fail-closed.
  Registry call path drives McpWireCallTool on the real path. }
function McpGatewayExec(const ACtx: TExecCtx;
  const AInput: TJsonValue; out AResult: TToolResult): Boolean;
var
  Srv, Tl: string;
  S: TMcpStore;
  ArgsJson, ResJson, WErr: string;
  V: TJsonValue;
begin
  AResult := Default(TToolResult);
  Srv := McpInputStr(AInput, 'server');
  Tl := McpInputStr(AInput, 'tool');
  S := GetMcpStore;
  if (S <> nil) and (Srv <> '') and (Tl <> '') and
    (not S.ToolAllowed(Srv, Tl)) then
  begin
    AResult := MakeToolResultError('', esExecuting,
      'mcp tool not allowed: ' + Srv + '__' + Tl);
    TruncateToolResult(AResult);
    Exit(False);
  end;
  if (S <> nil) and (Srv <> '') and (Tl <> '') and S.IsDisabled(Srv, Tl) then
  begin
    AResult := MakeToolResultError('', esExecuting, 'mcp tool disabled: ' + Srv + '__' + Tl);
    TruncateToolResult(AResult);
    Exit(False);
  end;
  if code888.tools.mcp.McpIsDisabled(Srv, Tl) then
  begin
    AResult := MakeToolResultError('', esExecuting, 'mcp tool disabled: ' + Srv + '__' + Tl);
    TruncateToolResult(AResult);
    Exit(False);
  end;
  if (S = nil) or (Srv = '') or (Tl = '') then
  begin
    AResult := MakeToolResultError('', esExecuting, 'mcp wire: call requires store/server/tool');
    TruncateToolResult(AResult);
    Exit(False);
  end;
  ArgsJson := '{}';
  if AInput.IsObject then
  begin
    V := AInput.ObjectGet('args');
    if not V.IsValid then
      V := AInput.ObjectGet('arguments');
    if V.IsValid then
    begin
      try
        ArgsJson := JsonStringify(V);
      except
        ArgsJson := '{}';
      end;
      if ArgsJson = '' then
        ArgsJson := '{}';
    end;
  end;
  try
    if code888.tools.mcp.wire.McpWireCallTool(S, Srv, Tl, ArgsJson,
      ACtx.ExecTimeoutMs, Int64(GetTickCount64), ACtx.Cancel,
      ResJson, WErr) then
    begin
      if ResJson = '' then
        ResJson := '{}';
      AResult := MakeToolResultOkJson('', TOwnedJson(ResJson));
      TruncateToolResult(AResult);
      Exit(True);
    end;
  except
    AResult := MakeToolResultError('', esExecuting, 'mcp wire: call failed');
    TruncateToolResult(AResult);
    Exit(False);
  end;
  if WErr = '' then
    WErr := 'mcp wire: call failed';
  AResult := MakeToolResultError('', esExecuting, WErr);
  TruncateToolResult(AResult);
  Result := False;
end;

{ W2-T4 bridge: elicitation single key via Question single-select.
  No IO here; provider call is synchronous injected function. }
function McpElicitBridgeToQuestion(const AReq: TMcpElicitRequest): TMcpElicitResult;
var
  Qs: TQuestionArray;
  Ans: TQuestionAnswerArray;
  Prov: TQuestionProvider;
  Err: string;
begin
  Result.Value := '';
  Result.Cancelled := True;
  if AReq.Key = '' then
    Exit;
  Prov := GetQuestionProvider;
  if not Assigned(Prov) then
    Exit;
  SetLength(Qs, 1);
  Qs[0].Header := AReq.Server;
  Qs[0].Text := AReq.Prompt;
  Qs[0].Multi := False;
  SetLength(Qs[0].Options, 1);
  Qs[0].Options[0].Caption := AReq.Key;
  Qs[0].Options[0].Description := '';
  try
    Ans := Prov(Qs);
  except
    Exit;
  end;
  if not ValidateAnswers(Qs, Ans, Err) then
    Exit;
  if (Length(Ans) <> 1) or (Length(Ans[0]) <> 1) then
    Exit;
  if Ans[0][0] <> AReq.Key then
    Exit;
  Result.Value := AReq.Key;
  Result.Cancelled := False;
end;

procedure McpInstallQuestionBridge;
begin
  code888.tools.mcp.store.GetMcpStore.SetElicitHandler(
    @McpElicitBridgeToQuestion);
end;

procedure McpUninstallQuestionBridge;
begin
  code888.tools.mcp.store.GetMcpStore.SetElicitHandler(nil);
end;

function McpCloseAndBroadcast(AStore: TMcpStore; AHooks: THookRegistry;
  const AServer: string): Boolean;
var
  Ev: TEvent;
  Payload: string;
begin
  if (AStore = nil) or (AServer = '') then
    Exit(False);
  try
    code888.tools.mcp.wire.McpWireClose(AServer);
  except
  end;
  Result := AStore.NoteClosed(AServer);
  if not Result then
    Exit;
  if AHooks = nil then
    Exit;
  Payload := '{"server":"' + AServer + '"}';
  try
    Ev := MakeEvent('mcp-' + AServer, '', 'mcp', 'ToolListChanged',
      TOwnedJson(Payload));
    AHooks.Fire(htWorkspaceEvent, Ev, nil);
  except
  end;
end;

function RegisterMcpToolsTo(AReg: TToolRegistry; AStore: TMcpStore = nil): Boolean;
var
  Snap: code888.tools.mcp.store.TMcpServerDefArray;
  LSnap: code888.tools.mcp.TMcpServerDefArray;
  I: Integer;
  Q, Tax: string;
  Cls: TPermissionClass;
  Side: TSideEffect;
  Caps: TToolCapabilities;
  S: TMcpStore;
begin
  if AReg = nil then Exit(False);
  Result := True;
  S := AStore;
  if S = nil then S := GetMcpStore;
  if S <> nil then
  begin
    Snap := S.ListServers;
    for I := 0 to High(Snap) do
    begin
      if Snap[I].Name = '' then Continue;
      Q := code888.tools.mcp.store.McpToolName(Snap[I].Name, 'call');
      if Q = '' then Continue;
      if S.IsDisabled(Snap[I].Name, 'call') then Continue;
      if AReg.ClaimGeneration(Snap[I].Name,
        S.InitGeneration(Snap[I].Name)) then Continue;
      if Snap[I].Url <> '' then begin Cls := pcNet; Side := seNetwork; end
      else begin Cls := pcExec; Side := seProcess; end;
      Caps := DefaultToolCapabilities;
      Caps.Parallel := False; Caps.NeedsConfirm := True;
      Caps.IsReadOnly := False; Caps.Streamable := False; Caps.Idempotent := False;
      if not AReg.RegisterExecInvoke(Q, 'MCP gateway ' + Snap[I].Name,
        TOwnedJson('{}'), Cls, Side, @McpGatewayExec, Caps) then
      begin
        Result := False;
        Continue;
      end;
      Tax := 'mcp/' + Snap[I].Name;
      AReg.SetMeta(Q, Tax, '1.0', False);
    end;
  end;
  { T-24：gateway 之后补逐工具注册（目录为空即零注册）。必须在
    `AStore <> nil` 提前返回之前执行——显式 store 是生产/T-24 主路径。 }
  if S <> nil then
    if not RegisterMcpToolDefsTo(AReg, S) then
      Result := False;
  if AStore <> nil then Exit(Result);
  LSnap := code888.tools.mcp.McpListServers;
  for I := 0 to High(LSnap) do
  begin
    if LSnap[I].Name = '' then Continue;
    Q := code888.tools.mcp.store.McpToolName(LSnap[I].Name, 'call');
    if Q = '' then Continue;
    if code888.tools.mcp.McpIsDisabled(LSnap[I].Name, 'call') then Continue;
    if AReg.ClaimGeneration(LSnap[I].Name,
      code888.tools.mcp.McpInitGeneration(LSnap[I].Name)) then Continue;
    if LSnap[I].Url <> '' then begin Cls := pcNet; Side := seNetwork; end
    else begin Cls := pcExec; Side := seProcess; end;
    Caps := DefaultToolCapabilities;
    Caps.Parallel := False; Caps.NeedsConfirm := True;
    Caps.IsReadOnly := False; Caps.Streamable := False; Caps.Idempotent := False;
    if not AReg.RegisterExecInvoke(Q, 'MCP gateway ' + LSnap[I].Name,
      TOwnedJson('{}'), Cls, Side, @McpGatewayExec, Caps) then
    begin
      Result := False;
      Continue;
    end;
    Tax := 'mcp/' + LSnap[I].Name;
    AReg.SetMeta(Q, Tax, '1.0', False);
  end;
end;

function McpSchemaOrEmpty(const AJson: string): string;
var
  D: IJsonDocument;
begin
  if Trim(AJson) = '' then
    Exit('{}');
  D := JsonParse(AJson);
  if D.HasError or (not D.Root.IsObject) then
    Exit('{}');
  Result := AJson;
end;

function RegisterMcpToolDefsTo(AReg: TToolRegistry;
  AStore: TMcpStore = nil): Boolean;
var
  S: TMcpStore;
  Snap: code888.tools.mcp.store.TMcpServerDefArray;
  Tools: code888.tools.mcp.store.TMcpToolInfoArray;
  I, J: Integer;
  Q, Tax, Desc, Schema: string;
  Cls: TPermissionClass;
  Side: TSideEffect;
  Caps: TToolCapabilities;
begin
  if AReg = nil then
    Exit(False);
  Result := True;
  S := AStore;
  if S = nil then
    S := GetMcpStore;
  if S = nil then
    Exit(True);
  Snap := S.ListServers;
  for I := 0 to High(Snap) do
  begin
    if Snap[I].Name = '' then
      Continue;
    Tools := S.GetToolDir(Snap[I].Name);
    { 同代已注册即跳过（server 每请求路径）；目录为空不认领，等目录就绪
      的同代首见仍会注册。重连/重启 InitBegin 递增代际，自动刷新。 }
    if (Length(Tools) > 0) and
      AReg.ClaimGeneration(Snap[I].Name + '__defs',
        S.InitGeneration(Snap[I].Name)) then
      Continue;
    for J := 0 to High(Tools) do
    begin
      { gateway `server__call` 已由 RegisterMcpToolsTo 注册；同名工具走
        gateway 的 tool="call" 入参，不覆盖。 }
      if (Tools[J].Name = '') or (Tools[J].Name = 'call') then
        Continue;
      if S.IsDisabled(Snap[I].Name, Tools[J].Name) then
        Continue;
      if not S.ToolAllowed(Snap[I].Name, Tools[J].Name) then
        Continue;
      Q := code888.tools.mcp.store.McpToolName(Snap[I].Name, Tools[J].Name);
      if Q = '' then
        Continue;
      if Snap[I].Url <> '' then
      begin
        Cls := pcNet;
        Side := seNetwork;
      end
      else
      begin
        Cls := pcExec;
        Side := seProcess;
      end;
      Caps := DefaultToolCapabilities;
      Caps.Parallel := False;
      Caps.NeedsConfirm := True;
      Caps.IsReadOnly := False;
      Caps.Streamable := False;
      Caps.Idempotent := False;
      Desc := Tools[J].Description;
      if Desc = '' then
        Desc := 'MCP tool ' + Snap[I].Name + '/' + Tools[J].Name;
      Schema := McpSchemaOrEmpty(Tools[J].InputSchemaJson);
      if not AReg.RegisterExecInvoke(Q, Desc, TOwnedJson(Schema), Cls, Side,
        @McpToolExec, Caps) then
      begin
        Result := False;
        Continue;
      end;
      Tax := 'mcp/' + Snap[I].Name;
      AReg.SetMeta(Q, Tax, '1.0', False);
    end;
  end;
end;

function DeclareMcpLanes(AReg: TToolRegistry; AStore: TMcpStore = nil): Boolean;
var
  Snap: code888.tools.mcp.store.TMcpServerDefArray;
  LSnap: code888.tools.mcp.TMcpServerDefArray;
  I, J: Integer;
  Q: string;
  Lane: TToolLane;
  S: TMcpStore;
  LTools: code888.tools.mcp.store.TMcpToolInfoArray;
begin
  if AReg = nil then Exit(False);
  Result := True;
  S := AStore;
  if S = nil then S := GetMcpStore;
  if S <> nil then
  begin
    Snap := S.ListServers;
    for I := 0 to High(Snap) do
    begin
      Q := code888.tools.mcp.store.McpToolName(Snap[I].Name, 'call');
      if Q = '' then Continue;
      if S.IsDisabled(Snap[I].Name, 'call') then Continue;
      if Snap[I].Url <> '' then Lane := tlNet else Lane := tlExec;
      if not AReg.SetToolLane(Q, Lane) then Result := False;
      LTools := S.GetToolDir(Snap[I].Name);
      for J := 0 to High(LTools) do
      begin
        if (LTools[J].Name = '') or (LTools[J].Name = 'call') then Continue;
        Q := code888.tools.mcp.store.McpToolName(Snap[I].Name, LTools[J].Name);
        if Q = '' then Continue;
        if not AReg.SetToolLane(Q, Lane) then Result := False;
      end;
    end;
  end;
  if AStore <> nil then Exit(Result);
  LSnap := code888.tools.mcp.McpListServers;
  for I := 0 to High(LSnap) do
  begin
    Q := code888.tools.mcp.store.McpToolName(LSnap[I].Name, 'call');
    if Q = '' then Continue;
    if code888.tools.mcp.McpIsDisabled(LSnap[I].Name, 'call') then Continue;
    if LSnap[I].Url <> '' then Lane := tlNet else Lane := tlExec;
    if not AReg.SetToolLane(Q, Lane) then Result := False;
  end;
end;

end.
