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
  nextpas.core.json,
  code888.protocol.types,
  code888.protocol,
  code888.tools.base,
  code888.tools.registry;

function RegisterPhase3ToolsTo(AReg: TToolRegistry): Boolean;

{ D2-T4b：全量显式 lane 声明单源（装配尾部下达；值与 SchedChannelOf
  启发输出 1:1 对齐，任一标错即门测 TestLaneTableAgreement 转红。
  名例外 run_agent→tlAgent、image_generate→tlMedia；seProcess→tlExec；
  seNetwork→tlNet；seFilesystem→tlFile；seSessionMeta/seNone→tlMeta）。 }
function DeclarePhase3Lanes(AReg: TToolRegistry): Boolean;

implementation

uses
  nextpas.core.json.builder,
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
  code888.tools.media;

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
  WriteCap, ExecCap, AgentCap, TodoCap, PlanCap: TToolCapabilities;
  PlanExitCap, FetchCap: TToolCapabilities;
begin
  if AReg = nil then Exit(False);
  Result := True;
  ReadCap := DefaultToolCapabilities;
  ReadCap.Parallel := True; ReadCap.IsReadOnly := True; ReadCap.Streamable := False; ReadCap.Idempotent := True;
  ListCap := ReadCap; GitStatusCap := ReadCap; GitDiffCap := ReadCap;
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
  if not AReg.RegisterExecInvoke(TOOL_LSP, 'Query a language server (symbols, definitions, references, callers/callees); read-only code intelligence', TOwnedJson(B.ToString), pcRead, seFilesystem, @AssembleLspExec, ReadCap) then Result := False;
  B := JsonBuilder(128);
  B.BeginObject; B.Key('type'); B.Str('object'); B.Key('properties'); B.BeginObject;
  B.Key('path'); B.BeginObject; B.Key('type'); B.Str('string');
  B.Key('description'); B.Str('file path under the logical root (required)'); B.EndObject;
  B.EndObject;
  B.Key('required'); B.BeginArray; B.Str('path'); B.EndArray; B.EndObject;
  if not AReg.RegisterExecInvoke(TOOL_LSPDIAGNOSTICS, 'Get language-server diagnostics for a file as a <diagnostics> block for context reinjection', TOwnedJson(B.ToString), pcRead, seFilesystem, @AssembleLspDiagnosticsExec, ReadCap) then Result := False;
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
  if not AReg.RegisterFatBridge(TOOL_FETCHURL, TToolInvoke(@code888.tools.fetch.ToolFetchUrl)) then Result := False;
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
end;

end.
