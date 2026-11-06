unit code888.tools;

{**
 * tools — 公开门面仅类型 + 窄转发（facade）
 * 装配单源下沉 code888.tools.assemble.RegisterPhase3ToolsTo；
 * 旧签名桥接单源 code888.tools.converters；本单元无装配逻辑。
 * 保留全部对外 API 零破坏；全局表仅 deprecated 转发，下一轮删除。
 * 零拷贝：truncate 复用同一串视图，Validate 复用 TOwnedJson 文本无额外拷贝；
 * 门面 const/out 透传无额外拷贝。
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
  新代码走实例隔离 CreateToolRegistry/RegisterPhase3ToolsTo/RequireTool*）。
  删除轮次：下一轮删除全局表（Register/Find/List/Clear/RegisterPhase3Tools），
  全量走实例；REMOVAL_IN next-round。 }
function RegisterTool(const AName, ADescription: string;
  const AInputSchema: TOwnedJson; AClass: TPermissionClass;
  ASide: TSideEffect; AInvoke: TToolInvoke): Boolean;
  deprecated 'use RegisterPhase3ToolsTo with CreateToolRegistry instance (global is deprecated forwarding; REMOVAL_IN next-round)';
function RegisterToolCap(const AName, ADescription: string;
  const AInputSchema: TOwnedJson; AClass: TPermissionClass;
  ASide: TSideEffect; AInvoke: TToolInvoke;
  const ACapabilities: TToolCapabilities): Boolean;
  deprecated 'use instance TToolRegistry.RegisterCap via CreateToolRegistry (global is deprecated forwarding; REMOVAL_IN next-round)';
function ValidateToolInput(const ASpec: TToolSpec; const AInput: TJsonValue): string;
{ R924：参数解析+校验单源（空=无参数；坏 JSON/坏 schema 均 fail-closed）。 }
function PrepareToolInput(const ASpec: TToolSpec; const ARaw, AFoldError: string;
  out ADoc: IJsonDocument; out AInput: TJsonValue): string;
function ToolInputErrorText(const AToolName, AReason: string): string;
function FindTool(const AName: string): TToolInvoke;
  deprecated 'use RequireToolInvoke with CreateToolRegistry instance (global is deprecated forwarding; REMOVAL_IN next-round)';
function FindToolSpec(const AName: string; out ASpec: TToolSpec): Boolean;
  deprecated 'use RequireToolSpec with CreateToolRegistry instance (global is deprecated forwarding; REMOVAL_IN next-round)';
function FindToolCapabilities(const AName: string; out ACap: TToolCapabilities): Boolean;
  deprecated 'use RequireToolSpec with CreateToolRegistry instance (global is deprecated forwarding; REMOVAL_IN next-round)';
function ListTools: TStringArray;
  deprecated 'use instance TToolRegistry.ListNames via CreateToolRegistry (global is deprecated forwarding; REMOVAL_IN next-round)';
function ListToolSpecs: TToolSpecArray;
  deprecated 'use instance TToolRegistry.ListSpecs via CreateToolRegistry (global is deprecated forwarding; REMOVAL_IN next-round)';
procedure ClearTools;
  deprecated 'use instance TToolRegistry.Clear via CreateToolRegistry (global is deprecated forwarding; REMOVAL_IN next-round)';

{ p1-toolctx-narrow：胖 TToolContext 直调仅 deprecated 兼容转发一轮，
  新代码走 TExecCtx/TNetCtx 窄切片（经 base ExecCtxFromToolCtx/
  NetCtxFromToolCtx/ToolCtxFromSlices 与 converters 桥接）；
  下一轮删除胖签名，REMOVAL_IN next-round。 }
function ToolReadFile(const ACtx: TToolContext; const AInput: TJsonValue; out AResult: TToolResult): Boolean;
  deprecated 'use ToolReadFile(TExecCtx) narrow slice via ExecCtxFromToolCtx (old TToolContext only via converters compat; REMOVAL_IN next-round)';
function ToolListDir(const ACtx: TToolContext; const AInput: TJsonValue; out AResult: TToolResult): Boolean;
  deprecated 'use ToolListDir(TExecCtx) narrow slice via ExecCtxFromToolCtx (old TToolContext only via converters compat; REMOVAL_IN next-round)';
function ToolGitStatus(const ACtx: TToolContext; const AInput: TJsonValue; out AResult: TToolResult): Boolean;
  deprecated 'use TExecCtx narrow slice via ExecCtxFromToolCtx/ToolCtxFromSlices (old TToolContext only via converters compat; REMOVAL_IN next-round)';
function ToolGitDiff(const ACtx: TToolContext; const AInput: TJsonValue; out AResult: TToolResult): Boolean;
  deprecated 'use TExecCtx narrow slice via ExecCtxFromToolCtx/ToolCtxFromSlices (old TToolContext only via converters compat; REMOVAL_IN next-round)';
function ToolWriteFile(const ACtx: TToolContext; const AInput: TJsonValue; out AResult: TToolResult): Boolean;
  deprecated 'use ToolWriteFile(TExecCtx) narrow slice via ExecCtxFromToolCtx (old TToolContext only via converters compat; REMOVAL_IN next-round)';
function ToolExec(const ACtx: TToolContext; const AInput: TJsonValue; out AResult: TToolResult): Boolean;
  deprecated 'use ToolExec(TExecCtx) narrow slice via ExecCtxFromToolCtx (old TToolContext only via converters compat; REMOVAL_IN next-round)';
function ToolRunAgentGuard(const ACtx: TToolContext; const AInput: TJsonValue; out AResult: TToolResult): Boolean;
  deprecated 'use TExecCtx narrow slice via ExecCtxFromToolCtx/ToolCtxFromSlices (old TToolContext only via converters compat; REMOVAL_IN next-round)';
function ToolTodo(const ACtx: TToolContext; const AInput: TJsonValue; out AResult: TToolResult): Boolean;
  deprecated 'use TExecCtx narrow slice via ExecCtxFromToolCtx/ToolCtxFromSlices (old TToolContext only via converters compat; REMOVAL_IN next-round)';
function ToolPlan(const ACtx: TToolContext; const AInput: TJsonValue; out AResult: TToolResult): Boolean;
  deprecated 'use TExecCtx narrow slice via ExecCtxFromToolCtx/ToolCtxFromSlices (old TToolContext only via converters compat; REMOVAL_IN next-round)';
function ToolPlanExit(const ACtx: TToolContext; const AInput: TJsonValue; out AResult: TToolResult): Boolean;
  deprecated 'use TExecCtx narrow slice via ExecCtxFromToolCtx/ToolCtxFromSlices (old TToolContext only via converters compat; REMOVAL_IN next-round)';
function ToolGrep(const ACtx: TToolContext; const AInput: TJsonValue; out AResult: TToolResult): Boolean;
  deprecated 'use ToolGrep(TExecCtx) narrow slice via ExecCtxFromToolCtx (old TToolContext only via converters compat; REMOVAL_IN next-round)';
function ToolGlob(const ACtx: TToolContext; const AInput: TJsonValue; out AResult: TToolResult): Boolean;
  deprecated 'use ToolGlob(TExecCtx) narrow slice via ExecCtxFromToolCtx (old TToolContext only via converters compat; REMOVAL_IN next-round)';
function ToolQuestion(const ACtx: TToolContext; const AInput: TJsonValue; out AResult: TToolResult): Boolean;
  deprecated 'use TExecCtx narrow slice via ExecCtxFromToolCtx/ToolCtxFromSlices (old TToolContext only via converters compat; REMOVAL_IN next-round)';
function ToolApplyPatch(const ACtx: TToolContext; const AInput: TJsonValue; out AResult: TToolResult): Boolean;
  deprecated 'use ToolApplyPatch(TExecCtx) narrow slice via ExecCtxFromToolCtx (old TToolContext only via converters compat; REMOVAL_IN next-round)';
function ToolLsp(const ACtx: TToolContext; const AInput: TJsonValue; out AResult: TToolResult): Boolean;
  deprecated 'use TExecCtx narrow slice via ExecCtxFromToolCtx/ToolCtxFromSlices (old TToolContext only via converters compat; REMOVAL_IN next-round)';
function ToolLspDiagnostics(const ACtx: TToolContext; const AInput: TJsonValue; out AResult: TToolResult): Boolean;
  deprecated 'use TExecCtx narrow slice via ExecCtxFromToolCtx/ToolCtxFromSlices (old TToolContext only via converters compat; REMOVAL_IN next-round)';
function ToolSkill(const ACtx: TToolContext; const AInput: TJsonValue; out AResult: TToolResult): Boolean;
  deprecated 'use TExecCtx narrow slice via ExecCtxFromToolCtx/ToolCtxFromSlices (old TToolContext only via converters compat; REMOVAL_IN next-round)';
function ToolFetchUrl(const ACtx: TToolContext; const AInput: TJsonValue; out AResult: TToolResult): Boolean;
  deprecated 'use ToolFetchUrl(TNetCtx) narrow slice via NetCtxFromToolCtx (old TToolContext only via converters compat; REMOVAL_IN next-round)';
{ K6.9：多媒体生成网关薄转发（fail-closed；语音后继） }
function ToolImageGenerate(const ACtx: TToolContext; const AInput: TJsonValue; out AResult: TToolResult): Boolean;
  deprecated 'use TExecCtx narrow slice via ExecCtxFromToolCtx/ToolCtxFromSlices (old TToolContext only via converters compat; REMOVAL_IN next-round)';
function RegisterPhase3Tools: Boolean;
  deprecated 'use RegisterPhase3ToolsTo with CreateToolRegistry instance (global is deprecated forwarding; REMOVAL_IN next-round)';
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
  code888.tools.assemble,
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

function PrepareToolInput(const ASpec: TToolSpec; const ARaw, AFoldError: string;
  out ADoc: IJsonDocument; out AInput: TJsonValue): string;
begin
  Result := code888.tools.validate.PrepareToolInput(ASpec, ARaw, AFoldError,
    ADoc, AInput);
end;

function ToolInputErrorText(const AToolName, AReason: string): string;
begin
  Result := code888.tools.validate.ToolInputErrorText(AToolName, AReason);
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
begin
  { tools-assemble：装配单源下沉 assemble；门面仅窄转发（const 透传零拷贝；nil 由单源守卫） }
  Result := code888.tools.assemble.RegisterPhase3ToolsTo(AReg);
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
