unit code888.tools;

{**
 * tools — 语义工具注册表 + Phase 3 必达集实现（facade）
 * 拆分后：registry / fs / git / exec / meta / search / truncate / validate
 * 为实现单元，本单元仅为公开门面，保留全部对外 API 零破坏。
 * 零拷贝：truncate 复用同一串视图，Validate 复用 TOwnedJson 文本无额外拷贝。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.json,
  nextpas.core.json.types,
  code888.protocol,
  code888.workspace.permission,
  code888.tools.base,
  code888.tools.registry;

type
  TToolProgressKind = code888.tools.base.TToolProgressKind;
  TToolProgress = code888.tools.base.TToolProgress;
  TToolProgressCallback = code888.tools.base.TToolProgressCallback;
  TToolStreamKind = code888.tools.base.TToolStreamKind;
  TToolStreamItem = code888.tools.base.TToolStreamItem;
  TToolStreamCallback = code888.tools.base.TToolStreamCallback;
  TToolContext = code888.tools.base.TToolContext;
  TToolInvoke = code888.tools.base.TToolInvoke;
  TToolEntry = code888.tools.base.TToolEntry;
  TToolRegistry = code888.tools.registry.TToolRegistry;

function CreateToolRegistry: TToolRegistry;
function FreeToolRegistry(var AReg: TToolRegistry): Boolean;
function RegisterPhase3ToolsTo(AReg: TToolRegistry): Boolean;
{ p1-registry-guard：具名守卫实例侧（缺失带工具名与原因；非 deprecated；
  零拷贝 const 引用，错误串仅缺失时分配） }
function RequireToolInvoke(AReg: TToolRegistry; const AName: string;
  out AInvoke: TToolInvoke; out AErr: string): Boolean;
function RequireToolSpec(AReg: TToolRegistry; const AName: string;
  out ASpec: TToolSpec; out AErr: string): Boolean;
function RequireDefaultRegistry(out AErr: string): TToolRegistry;

{ p1-registry-guard：全局仅 deprecated 转发不断行为（nil 守卫由 registry 侧承担；
  新代码走实例隔离 CreateToolRegistry/RegisterPhase3ToolsTo/RequireTool*） }
function RegisterTool(const AName, ADescription: string;
  const AInputSchema: TOwnedJson; AClass: TPermissionClass;
  ASide: TSideEffect; AInvoke: TToolInvoke): Boolean;
  deprecated 'use RegisterPhase3ToolsTo with CreateToolRegistry instance (global is deprecated forwarding)';
function RegisterToolCap(const AName, ADescription: string;
  const AInputSchema: TOwnedJson; AClass: TPermissionClass;
  ASide: TSideEffect; AInvoke: TToolInvoke;
  const ACapabilities: TToolCapabilities): Boolean;
  deprecated 'use instance TToolRegistry.RegisterCap via CreateToolRegistry (global is deprecated forwarding)';
function ValidateToolInput(const ASpec: TToolSpec; const AInput: TJsonValue): string;
function FindTool(const AName: string): TToolInvoke;
  deprecated 'use RequireToolInvoke with CreateToolRegistry instance (global is deprecated forwarding)';
function FindToolSpec(const AName: string; out ASpec: TToolSpec): Boolean;
  deprecated 'use RequireToolSpec with CreateToolRegistry instance (global is deprecated forwarding)';
function FindToolCapabilities(const AName: string; out ACap: TToolCapabilities): Boolean;
  deprecated 'use RequireToolSpec with CreateToolRegistry instance (global is deprecated forwarding)';
function ListTools: TStringArray;
  deprecated 'use instance TToolRegistry.ListNames via CreateToolRegistry (global is deprecated forwarding)';
function ListToolSpecs: TToolSpecArray;
  deprecated 'use instance TToolRegistry.ListSpecs via CreateToolRegistry (global is deprecated forwarding)';
procedure ClearTools;
  deprecated 'use instance TToolRegistry.Clear via CreateToolRegistry (global is deprecated forwarding)';

function ToolReadFile(const ACtx: TToolContext; const AInput: TJsonValue; out AResult: TToolResult): Boolean;
function ToolListDir(const ACtx: TToolContext; const AInput: TJsonValue; out AResult: TToolResult): Boolean;
function ToolGitStatus(const ACtx: TToolContext; const AInput: TJsonValue; out AResult: TToolResult): Boolean;
function ToolGitDiff(const ACtx: TToolContext; const AInput: TJsonValue; out AResult: TToolResult): Boolean;
function ToolWriteFile(const ACtx: TToolContext; const AInput: TJsonValue; out AResult: TToolResult): Boolean;
function ToolExec(const ACtx: TToolContext; const AInput: TJsonValue; out AResult: TToolResult): Boolean;
function ToolRunAgentGuard(const ACtx: TToolContext; const AInput: TJsonValue; out AResult: TToolResult): Boolean;
function ToolTodo(const ACtx: TToolContext; const AInput: TJsonValue; out AResult: TToolResult): Boolean;
function ToolPlan(const ACtx: TToolContext; const AInput: TJsonValue; out AResult: TToolResult): Boolean;
function ToolPlanExit(const ACtx: TToolContext; const AInput: TJsonValue; out AResult: TToolResult): Boolean;
function ToolGrep(const ACtx: TToolContext; const AInput: TJsonValue; out AResult: TToolResult): Boolean;
function ToolGlob(const ACtx: TToolContext; const AInput: TJsonValue; out AResult: TToolResult): Boolean;
function ToolQuestion(const ACtx: TToolContext; const AInput: TJsonValue; out AResult: TToolResult): Boolean;
function ToolApplyPatch(const ACtx: TToolContext; const AInput: TJsonValue; out AResult: TToolResult): Boolean;
function ToolLsp(const ACtx: TToolContext; const AInput: TJsonValue; out AResult: TToolResult): Boolean;
function ToolLspDiagnostics(const ACtx: TToolContext; const AInput: TJsonValue; out AResult: TToolResult): Boolean;
function ToolSkill(const ACtx: TToolContext; const AInput: TJsonValue; out AResult: TToolResult): Boolean;
function ToolFetchUrl(const ACtx: TToolContext; const AInput: TJsonValue; out AResult: TToolResult): Boolean;
{ K6.9：多媒体生成网关薄转发（fail-closed；语音后继） }
function ToolImageGenerate(const ACtx: TToolContext; const AInput: TJsonValue; out AResult: TToolResult): Boolean;
function RegisterPhase3Tools: Boolean;
  deprecated 'use RegisterPhase3ToolsTo with CreateToolRegistry instance (global is deprecated forwarding)';
procedure TruncateToolResult(var AResult: TToolResult);
function TruncationMarker(const AOmitted: Integer): string;
procedure EmitToolProgress(const ACtx: TToolContext; AKind: TToolProgressKind; const AToolName, AMsg: string; APercent: Integer = -1);
procedure EmitStreamChunk(const ACtx: TToolContext; const AItem: TToolStreamItem);
function TokenizeCommandLine(const S: string): TStringArray;
function ResolveExecTimeoutMs(AConfiguredMs: Int64): Int64;
function IsPathSafe(const ALogicalRoot, APath: string): Boolean;

const
  TOOL_READFILE   = code888.tools.base.TOOL_READFILE;
  TOOL_LISTDIR    = code888.tools.base.TOOL_LISTDIR;
  TOOL_GITSTATUS  = code888.tools.base.TOOL_GITSTATUS;
  TOOL_GITDIFF    = code888.tools.base.TOOL_GITDIFF;
  TOOL_WRITEFILE  = code888.tools.base.TOOL_WRITEFILE;
  TOOL_EXEC       = code888.tools.base.TOOL_EXEC;
  TOOL_RUN_AGENT  = code888.tools.base.TOOL_RUN_AGENT;
  TOOL_TODO       = code888.tools.base.TOOL_TODO;
  TOOL_PLAN       = code888.tools.base.TOOL_PLAN;
  TOOL_PLAN_EXIT  = code888.tools.base.TOOL_PLAN_EXIT;
  TOOL_GREP       = code888.tools.base.TOOL_GREP;
  TOOL_GLOB       = code888.tools.base.TOOL_GLOB;
  TOOL_QUESTION   = code888.tools.base.TOOL_QUESTION;
  TOOL_APPLYPATCH = code888.tools.base.TOOL_APPLYPATCH;
  TOOL_FETCHURL   = 'FetchUrl';
  TOOL_IMAGE_GENERATE = 'image_generate';
  MAX_TOOL_OUTPUT_LINES = code888.tools.base.MAX_TOOL_OUTPUT_LINES;
  MAX_TOOL_OUTPUT_BYTES = code888.tools.base.MAX_TOOL_OUTPUT_BYTES;
  MAX_TODO_ITEMS = code888.tools.base.MAX_TODO_ITEMS;
  MAX_PLAN_CONTENT = code888.tools.base.MAX_PLAN_CONTENT;
  tpStarted = code888.tools.base.tpStarted;
  tpProgress = code888.tools.base.tpProgress;
  tpCompleted = code888.tools.base.tpCompleted;
  tskText = code888.tools.base.tskText;
  tskFile = code888.tools.base.tskFile;
  tskProgress = code888.tools.base.tskProgress;
  tskTerminal = code888.tools.base.tskTerminal;

implementation

uses
  nextpas.core.json.builder,
  code888.tools.truncate,
  code888.tools.validate,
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

function CreateToolRegistry: TToolRegistry;
begin
  Result := code888.tools.registry.CreateToolRegistry;
end;

function FreeToolRegistry(var AReg: TToolRegistry): Boolean;
begin
  Result := code888.tools.registry.FreeToolRegistry(AReg);
end;

{ p1-registry-guard：实例侧具名守卫薄转发（非 deprecated；nil/缺失带工具名与原因） }
function RequireToolInvoke(AReg: TToolRegistry; const AName: string;
  out AInvoke: TToolInvoke; out AErr: string): Boolean;
begin
  Result := code888.tools.registry.RequireToolInvoke(AReg, AName, AInvoke, AErr);
end;

function RequireToolSpec(AReg: TToolRegistry; const AName: string;
  out ASpec: TToolSpec; out AErr: string): Boolean;
begin
  Result := code888.tools.registry.RequireToolSpec(AReg, AName, ASpec, AErr);
end;

function RequireDefaultRegistry(out AErr: string): TToolRegistry;
begin
  Result := code888.tools.registry.RequireRegistry(AErr);
end;

function RegisterTool(const AName, ADescription: string;
  const AInputSchema: TOwnedJson; AClass: TPermissionClass;
  ASide: TSideEffect; AInvoke: TToolInvoke): Boolean;
var
  R: TToolRegistry;
  Err: string;
begin
  { 重叠全局经实例转发（直连单 RegisterCap，不经另一 deprecated 全局中转） }
  R := code888.tools.registry.RequireRegistry(Err);
  if R = nil then Exit(False);
  Result := R.RegisterCap(AName, ADescription, AInputSchema, AClass, ASide, AInvoke, DefaultToolCapabilities);
end;

function RegisterToolCap(const AName, ADescription: string;
  const AInputSchema: TOwnedJson; AClass: TPermissionClass;
  ASide: TSideEffect; AInvoke: TToolInvoke;
  const ACapabilities: TToolCapabilities): Boolean;
var
  R: TToolRegistry;
  Err: string;
begin
  { 重叠全局经实例转发（直连单 RegisterCap；nil 守卫不断行为） }
  R := code888.tools.registry.RequireRegistry(Err);
  if R = nil then Exit(False);
  Result := R.RegisterCap(AName, ADescription, AInputSchema, AClass, ASide, AInvoke, ACapabilities);
end;

function ValidateToolInput(const ASpec: TToolSpec; const AInput: TJsonValue): string;
begin
  Result := code888.tools.validate.ValidateToolInput(ASpec, AInput);
end;

function FindTool(const AName: string): TToolInvoke;
var
  R: TToolRegistry;
  Err: string;
begin
  { 重叠全局经实例转发（直连 FindInvoke；nil 注册表返 nil 不断行为） }
  R := code888.tools.registry.RequireRegistry(Err);
  if R = nil then Exit(nil);
  Result := R.FindInvoke(AName);
end;

function FindToolSpec(const AName: string; out ASpec: TToolSpec): Boolean;
var
  R: TToolRegistry;
  Err: string;
begin
  { 重叠全局经实例转发（直连 FindSpec；nil 注册表返 False） }
  R := code888.tools.registry.RequireRegistry(Err);
  if R = nil then
  begin
    ASpec := Default(TToolSpec);
    Exit(False);
  end;
  Result := R.FindSpec(AName, ASpec);
end;

function FindToolCapabilities(const AName: string; out ACap: TToolCapabilities): Boolean;
var
  R: TToolRegistry;
  Err: string;
  Spec: TToolSpec;
begin
  { 重叠全局经实例转发（直连实例 FindSpec，不经另一 deprecated 全局中转） }
  R := code888.tools.registry.RequireRegistry(Err);
  if R = nil then Exit(False);
  if R.FindSpec(AName, Spec) then
  begin
    ACap := Spec.Capabilities;
    Exit(True);
  end;
  Result := False;
end;

function ListTools: TStringArray;
var
  R: TToolRegistry;
  Err: string;
begin
  { 重叠全局经实例转发（直连 ListNames；nil 返 nil） }
  R := code888.tools.registry.RequireRegistry(Err);
  if R = nil then Exit(nil);
  Result := R.ListNames;
end;

function ListToolSpecs: TToolSpecArray;
var
  R: TToolRegistry;
  Err: string;
begin
  { 重叠全局经实例转发（直连 ListSpecs；nil 返 nil） }
  R := code888.tools.registry.RequireRegistry(Err);
  if R = nil then Exit(nil);
  Result := R.ListSpecs;
end;

procedure ClearTools;
var
  R: TToolRegistry;
  Err: string;
begin
  { 重叠全局经实例转发（直连 Clear；nil 即 no-op） }
  R := code888.tools.registry.RequireRegistry(Err);
  if R = nil then Exit;
  R.Clear;
end;

function ToolReadFile(const ACtx: TToolContext; const AInput: TJsonValue; out AResult: TToolResult): Boolean;
begin
  Result := code888.tools.fs.ToolReadFile(ACtx, AInput, AResult);
end;

function ToolListDir(const ACtx: TToolContext; const AInput: TJsonValue; out AResult: TToolResult): Boolean;
begin
  Result := code888.tools.fs.ToolListDir(ACtx, AInput, AResult);
end;

function ToolGitStatus(const ACtx: TToolContext; const AInput: TJsonValue; out AResult: TToolResult): Boolean;
begin
  Result := code888.tools.git.ToolGitStatus(ACtx, AInput, AResult);
end;

function ToolGitDiff(const ACtx: TToolContext; const AInput: TJsonValue; out AResult: TToolResult): Boolean;
begin
  Result := code888.tools.git.ToolGitDiff(ACtx, AInput, AResult);
end;

function ToolWriteFile(const ACtx: TToolContext; const AInput: TJsonValue; out AResult: TToolResult): Boolean;
begin
  Result := code888.tools.fs.ToolWriteFile(ACtx, AInput, AResult);
end;

function ToolExec(const ACtx: TToolContext; const AInput: TJsonValue; out AResult: TToolResult): Boolean;
begin
  Result := code888.tools.exec.ToolExec(ACtx, AInput, AResult);
end;

function ToolRunAgentGuard(const ACtx: TToolContext; const AInput: TJsonValue; out AResult: TToolResult): Boolean;
begin
  Result := code888.tools.meta.ToolRunAgentGuard(ACtx, AInput, AResult);
end;

function ToolTodo(const ACtx: TToolContext; const AInput: TJsonValue; out AResult: TToolResult): Boolean;
begin
  Result := code888.tools.meta.ToolTodo(ACtx, AInput, AResult);
end;

function ToolPlan(const ACtx: TToolContext; const AInput: TJsonValue; out AResult: TToolResult): Boolean;
begin
  Result := code888.tools.meta.ToolPlan(ACtx, AInput, AResult);
end;

function ToolPlanExit(const ACtx: TToolContext; const AInput: TJsonValue; out AResult: TToolResult): Boolean;
begin
  Result := code888.tools.meta.ToolPlanExit(ACtx, AInput, AResult);
end;

function ToolGrep(const ACtx: TToolContext; const AInput: TJsonValue; out AResult: TToolResult): Boolean;
begin
  Result := code888.tools.search.ToolGrep(ACtx, AInput, AResult);
end;

function ToolGlob(const ACtx: TToolContext; const AInput: TJsonValue; out AResult: TToolResult): Boolean;
begin
  Result := code888.tools.search.ToolGlob(ACtx, AInput, AResult);
end;

function ToolQuestion(const ACtx: TToolContext; const AInput: TJsonValue; out AResult: TToolResult): Boolean;
begin
  Result := code888.tools.question.ToolQuestion(ACtx, AInput, AResult);
end;

function ToolApplyPatch(const ACtx: TToolContext; const AInput: TJsonValue; out AResult: TToolResult): Boolean;
begin
  Result := code888.tools.patch.ToolApplyPatch(ACtx, AInput, AResult);
end;

function ToolLsp(const ACtx: TToolContext; const AInput: TJsonValue; out AResult: TToolResult): Boolean;
begin
  Result := code888.tools.lsp.ToolLsp(ACtx, AInput, AResult);
end;

function ToolLspDiagnostics(const ACtx: TToolContext; const AInput: TJsonValue; out AResult: TToolResult): Boolean;
begin
  Result := code888.tools.lsp.ToolLspDiagnostics(ACtx, AInput, AResult);
end;

function ToolSkill(const ACtx: TToolContext; const AInput: TJsonValue; out AResult: TToolResult): Boolean;
begin
  Result := code888.tools.skill.ToolSkill(ACtx, AInput, AResult);
end;

{ K3-2：FetchUrl 薄转发；裁决在 runtime Decide（StrategyNet）+ 本单元门 }
function ToolFetchUrl(const ACtx: TToolContext; const AInput: TJsonValue; out AResult: TToolResult): Boolean;
begin
  Result := code888.tools.fetch.ToolFetchUrl(ACtx, AInput, AResult);
end;

{ K6.9：多媒体生成网关薄转发（fail-closed；语音后继） }
function ToolImageGenerate(const ACtx: TToolContext; const AInput: TJsonValue; out AResult: TToolResult): Boolean;
begin
  Result := code888.tools.media.ToolImageGenerate(ACtx, AInput, AResult);
end;

function TokenizeCommandLine(const S: string): TStringArray;
begin
  Result := code888.tools.exec.TokenizeCommandLine(S);
end;

function ResolveExecTimeoutMs(AConfiguredMs: Int64): Int64;
begin
  Result := code888.tools.exec.ResolveExecTimeoutMs(AConfiguredMs);
end;

function IsPathSafe(const ALogicalRoot, APath: string): Boolean;
begin
  Result := code888.tools.fs.IsPathSafe(ALogicalRoot, APath);
end;

procedure TruncateToolResult(var AResult: TToolResult);
begin
  code888.tools.truncate.TruncateToolResult(AResult);
end;

function TruncationMarker(const AOmitted: Integer): string;
begin
  Result := code888.tools.truncate.TruncationMarker(AOmitted);
end;

procedure EmitToolProgress(const ACtx: TToolContext; AKind: TToolProgressKind; const AToolName, AMsg: string; APercent: Integer);
var
  P: TToolProgress;
begin
  if not Assigned(ACtx.OnProgress) then Exit;
  P.Kind := AKind; P.ToolName := AToolName; P.Message := AMsg; P.Percent := APercent;
  ACtx.OnProgress(P);
end;

procedure EmitStreamChunk(const ACtx: TToolContext; const AItem: TToolStreamItem);
begin
  if not Assigned(ACtx.OnStream) then Exit;
  ACtx.OnStream(AItem);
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
  if not AReg.RegisterCap(TOOL_READFILE, 'Read a file from the logical root', TOwnedJson(B.ToString), pcRead, seFilesystem, @code888.tools.fs.ToolReadFile, ReadCap) then Result := False;
  B := JsonBuilder(128);
  B.BeginObject; B.Key('type'); B.Str('object'); B.Key('properties'); B.BeginObject;
  B.Key('path'); B.BeginObject; B.Key('type'); B.Str('string'); B.EndObject; B.EndObject; B.EndObject;
  if not AReg.RegisterCap(TOOL_LISTDIR, 'List directory contents', TOwnedJson(B.ToString), pcRead, seFilesystem, @code888.tools.fs.ToolListDir, ListCap) then Result := False;
  B := JsonBuilder(32);
  B.BeginObject; B.Key('type'); B.Str('object'); B.Key('properties'); B.BeginObject; B.EndObject; B.EndObject;
  if not AReg.RegisterCap(TOOL_GITSTATUS, 'Show git repository status', TOwnedJson(B.ToString), pcRead, seFilesystem, @code888.tools.git.ToolGitStatus, GitStatusCap) then Result := False;
  B := JsonBuilder(128);
  B.BeginObject; B.Key('type'); B.Str('object'); B.Key('properties'); B.BeginObject;
  B.Key('ref'); B.BeginObject; B.Key('type'); B.Str('string'); B.EndObject; B.EndObject; B.EndObject;
  if not AReg.RegisterCap(TOOL_GITDIFF, 'Show git diff', TOwnedJson(B.ToString), pcRead, seFilesystem, @code888.tools.git.ToolGitDiff, GitDiffCap) then Result := False;
  B := JsonBuilder(128);
  B.BeginObject; B.Key('type'); B.Str('object'); B.Key('properties'); B.BeginObject;
  B.Key('path'); B.BeginObject; B.Key('type'); B.Str('string'); B.EndObject;
  B.Key('content'); B.BeginObject; B.Key('type'); B.Str('string'); B.EndObject; B.EndObject;
  B.Key('required'); B.BeginArray; B.Str('path'); B.Str('content'); B.EndArray; B.EndObject;
  if not AReg.RegisterCap(TOOL_WRITEFILE, 'Write a file to the logical root', TOwnedJson(B.ToString), pcWrite, seFilesystem, @code888.tools.fs.ToolWriteFile, WriteCap) then Result := False;
  B := JsonBuilder(128);
  B.BeginObject; B.Key('type'); B.Str('object'); B.Key('properties'); B.BeginObject;
  B.Key('command'); B.BeginObject; B.Key('type'); B.Str('string'); B.EndObject;
  B.Key('cmd'); B.BeginObject; B.Key('type'); B.Str('string'); B.EndObject; B.EndObject; B.EndObject;
  if not AReg.RegisterCap(TOOL_EXEC, 'Execute a shell command', TOwnedJson(B.ToString), pcExec, seProcess, @code888.tools.exec.ToolExec, ExecCap) then Result := False;
  B := JsonBuilder(128);
  B.BeginObject; B.Key('type'); B.Str('object'); B.Key('properties'); B.BeginObject;
  B.Key('prompt'); B.BeginObject; B.Key('type'); B.Str('string'); B.EndObject; B.EndObject;
  B.Key('required'); B.BeginArray; B.Str('prompt'); B.EndArray; B.EndObject;
  if not AReg.RegisterCap(TOOL_RUN_AGENT, 'Start a subagent that runs an independent task; the result is returned as tool output', TOwnedJson(B.ToString), pcRead, seProcess, @code888.tools.meta.ToolRunAgentGuard, AgentCap) then Result := False;
  B := JsonBuilder(512);
  B.BeginObject; B.Key('type'); B.Str('object'); B.Key('properties'); B.BeginObject;
  B.Key('items'); B.BeginObject; B.Key('type'); B.Str('array'); B.Key('items'); B.BeginObject;
  B.Key('type'); B.Str('object'); B.Key('properties'); B.BeginObject;
  B.Key('content'); B.BeginObject; B.Key('type'); B.Str('string'); B.EndObject;
  B.Key('status'); B.BeginObject; B.Key('type'); B.Str('string'); B.EndObject; B.EndObject;
  B.Key('required'); B.BeginArray; B.Str('content'); B.EndArray; B.EndObject; B.EndObject; B.EndObject;
  B.Key('required'); B.BeginArray; B.Str('items'); B.EndArray; B.EndObject;
  TodoCap := DefaultToolCapabilities; TodoCap.Parallel := False; TodoCap.IsReadOnly := False; TodoCap.Idempotent := True; TodoCap.NeedsConfirm := False;
  if not AReg.RegisterCap(TOOL_TODO, 'Maintain the explicit task checklist (full replacement of the previous list). items: [{content, status}] with status one of pending|in_progress|completed|cancelled (default pending). Call this to break work into visible steps; the UI shows the checklist with progress.', TOwnedJson(B.ToString), pcPure, seSessionMeta, @code888.tools.meta.ToolTodo, TodoCap) then Result := False;
  B := JsonBuilder(128);
  B.BeginObject; B.Key('type'); B.Str('object'); B.Key('properties'); B.BeginObject;
  B.Key('content'); B.BeginObject; B.Key('type'); B.Str('string'); B.EndObject; B.EndObject;
  B.Key('required'); B.BeginArray; B.Str('content'); B.EndArray; B.EndObject;
  PlanCap := DefaultToolCapabilities; PlanCap.Parallel := False; PlanCap.IsReadOnly := False; PlanCap.Idempotent := True; PlanCap.NeedsConfirm := False;
  { B3b：plan 提案走 policy 确认（pcMeta：默认档 NeedConfirm → TUI 模态批准，
    workspace/full-access 免问；静态 NeedsConfirm 不动，test_tools 静态断言延续） }
  if not AReg.RegisterCap(TOOL_PLAN, 'Submit the current implementation plan as a single text block (full replacement of the previous plan). The UI shows the latest plan while you work; call it again to revise. Submitting asks the user for approval (y/n); a denied plan is recorded but not shown, revise and submit again.', TOwnedJson(B.ToString), pcMeta, seSessionMeta, @code888.tools.meta.ToolPlan, PlanCap) then Result := False;
  { Wave 4 刀 14：plan_exit——plan 完工问询切 build。静态 NeedsConfirm=True：
    无确认通道（headless 无回调）直接 fail-closed 拒绝；plan 只读模式放行
    （planmode 门）；审计沿 TOOL_PLAN 轨（名区分）。 }
  PlanExitCap := PlanCap;
  PlanExitCap.NeedsConfirm := True;
  B := JsonBuilder(64);
  B.BeginObject; B.Key('type'); B.Str('object'); B.Key('properties'); B.BeginObject; B.EndObject; B.EndObject;
  if not AReg.RegisterCap(TOOL_PLAN_EXIT, 'Signal the implementation plan is final and ask the user to switch to build mode. The user approves (plan done, start building) or denies (keep planning) via the confirmation channel.', TOwnedJson(B.ToString), pcMeta, seSessionMeta, @code888.tools.meta.ToolPlanExit, PlanExitCap) then Result := False;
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
  if not AReg.RegisterCap(TOOL_GREP, 'Search file contents for a literal substring (recursive, bounded; skips dot dirs, binaries, oversized files)', TOwnedJson(B.ToString), pcRead, seFilesystem, @code888.tools.search.ToolGrep, ReadCap) then Result := False;
  B := JsonBuilder(128);
  B.BeginObject; B.Key('type'); B.Str('object'); B.Key('properties'); B.BeginObject;
  B.Key('pattern'); B.BeginObject; B.Key('type'); B.Str('string');
  B.Key('description'); B.Str('glob pattern, ** crosses directories (required)'); B.EndObject;
  B.Key('path'); B.BeginObject; B.Key('type'); B.Str('string');
  B.Key('description'); B.Str('subdirectory scope, default logical root'); B.EndObject;
  B.Key('max_results'); B.BeginObject; B.Key('type'); B.Str('integer'); B.EndObject;
  B.EndObject;
  B.Key('required'); B.BeginArray; B.Str('pattern'); B.EndArray; B.EndObject;
  if not AReg.RegisterCap(TOOL_GLOB, 'List files matching a glob pattern (recursive, bounded)', TOwnedJson(B.ToString), pcRead, seFilesystem, @code888.tools.search.ToolGlob, ListCap) then Result := False;
  B := JsonBuilder(512);
  B.BeginObject; B.Key('type'); B.Str('object'); B.Key('properties'); B.BeginObject;
  B.Key('questions'); B.BeginObject; B.Key('type'); B.Str('array');
  B.Key('description'); B.Str('one round of questions (max 8), each {header?, question, options:[label|{label,description}], multi_select?}'); B.EndObject;
  B.EndObject;
  B.Key('required'); B.BeginArray; B.Str('questions'); B.EndArray; B.EndObject;
  { pcMeta: 默认档走 policy 确认（同 TOOL_PLAN 范式）；静态 NeedsConfirm 不动 }
  if not AReg.RegisterCap(TOOL_QUESTION, 'Ask the user one round of structured questions (headers, options, single/multi select); use when a decision needs human input', TOwnedJson(B.ToString), pcMeta, seSessionMeta, @code888.tools.question.ToolQuestion, PlanCap) then Result := False;
  B := JsonBuilder(128);
  B.BeginObject; B.Key('type'); B.Str('object'); B.Key('properties'); B.BeginObject;
  B.Key('patch'); B.BeginObject; B.Key('type'); B.Str('string');
  B.Key('description'); B.Str('unified diff text (required)'); B.EndObject;
  B.Key('dry_run'); B.BeginObject; B.Key('type'); B.Str('boolean');
  B.Key('description'); B.Str('validate only, do not write'); B.EndObject;
  B.EndObject;
  B.Key('required'); B.BeginArray; B.Str('patch'); B.EndArray; B.EndObject;
  if not AReg.RegisterCap(TOOL_APPLYPATCH, 'Apply a unified diff to files under the logical root (exact match, no fuzz; supports create/modify/delete; dry_run validates only)', TOwnedJson(B.ToString), pcWrite, seFilesystem, @code888.tools.patch.ToolApplyPatch, WriteCap) then Result := False;
  B := JsonBuilder(512);
  B.BeginObject; B.Key('type'); B.Str('object'); B.Key('properties'); B.BeginObject;
  B.Key('operation'); B.BeginObject; B.Key('type'); B.Str('string');
  B.Key('description'); B.Str('symbols|workspace_symbols|definition|references|callers|callees (required)'); B.EndObject;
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
  if not AReg.RegisterCap(TOOL_LSP, 'Query a language server (symbols, definitions, references, callers/callees); read-only code intelligence', TOwnedJson(B.ToString), pcRead, seFilesystem, @code888.tools.lsp.ToolLsp, ReadCap) then Result := False;
  B := JsonBuilder(128);
  B.BeginObject; B.Key('type'); B.Str('object'); B.Key('properties'); B.BeginObject;
  B.Key('path'); B.BeginObject; B.Key('type'); B.Str('string');
  B.Key('description'); B.Str('file path under the logical root (required)'); B.EndObject;
  B.EndObject;
  B.Key('required'); B.BeginArray; B.Str('path'); B.EndArray; B.EndObject;
  if not AReg.RegisterCap(TOOL_LSPDIAGNOSTICS, 'Get language-server diagnostics for a file as a <diagnostics> block for context reinjection', TOwnedJson(B.ToString), pcRead, seFilesystem, @code888.tools.lsp.ToolLspDiagnostics, ReadCap) then Result := False;
  { Wave 4 刀 15：skill 按需加载（项目/.code888/skills + 全局；只读；{name}） }
  B := JsonBuilder(128);
  B.BeginObject; B.Key('type'); B.Str('object'); B.Key('properties'); B.BeginObject;
  B.Key('name'); B.BeginObject; B.Key('type'); B.Str('string');
  B.Key('description'); B.Str('skill name (required)'); B.EndObject;
  B.EndObject;
  B.Key('required'); B.BeginArray; B.Str('name'); B.EndArray; B.EndObject;
  if not AReg.RegisterCap(TOOL_SKILL, 'Load a skill by name and return its SKILL.md body for the current task (discovers project .code888/skills plus global skills; project wins on name clash)', TOwnedJson(B.ToString), pcRead, seFilesystem, @code888.tools.skill.ToolSkill, ReadCap) then Result := False;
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
  if not AReg.RegisterCap(TOOL_FETCHURL, 'Fetch an http(s) URL as text (bounded; allowlist-gated via tools.net_allowed_domains)', TOwnedJson(B.ToString), pcNet, seNetwork, @code888.tools.fetch.ToolFetchUrl, FetchCap) then Result := False;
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
  if not AReg.RegisterCap(TOOL_IMAGE_GENERATE, 'Generate images from a text prompt (bounded; fail-closed without an image provider; voice is a successor)', TOwnedJson(B.ToString), pcNet, seNetwork, @code888.tools.media.ToolImageGenerate, FetchCap) then Result := False;
end;

function RegisterPhase3Tools: Boolean;
var
  Err: string;
begin
  { p1-registry-guard：经 Require 取默认单例（nil 即 False，不断行为；
    避开 deprecated GetDefaultRegistry 直取） }
  Result := RegisterPhase3ToolsTo(RequireDefaultRegistry(Err));
end;

end.
