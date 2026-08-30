unit code888.tools;

{**
 * tools — 语义工具注册表 + Phase 3 必达集实现
 *
 * 三仓对照：
 *   codex：工具用 interface + class 注册（ICodexTool）
 *   opencode：工具用 record + function pointer 注册
 *   grok-build：工具用 trait + async fn 注册
 *
 * code888 选择：opencode 式 record + function pointer（简洁，无 class 框架）
 * 注册表用 TStringList 存 ToolRecord（O(1) 查找）
 *
 * Phase 3 必达工具：
 *   ReadFile  — 读逻辑根下文件
 *   ListDir   — 列目录
 *   GitStatus — 经 workspace/git 的只读语义
 *   GitDiff   — 经 workspace/git 的只读语义
 *   WriteFile — 写逻辑根下文件（策略串行 D6）
 *   Exec      — 受控例外桩（固定拒绝，走完整 Invoke 裁决路径）
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.exception,
  nextpas.core.fs,
  nextpas.core.git,
  nextpas.core.json,
  nextpas.core.json.builder,
  nextpas.core.json.types,
  nextpas.core.path,
  nextpas.core.process,
  nextpas.core.process.sandbox,
  nextpas.core.time.base,
  code888.protocol,
  code888.version,
  code888.workspace.git,
  code888.workspace.permission;

type
  { S7: 工具进度事件（对照 grok ToolStream Progress） }
  TToolProgressKind = (tpStarted, tpProgress, tpCompleted);
  TToolProgress = record
    Kind: TToolProgressKind;
    ToolName: string;
    Message: string;
    Percent: Integer;  { 0..100；-1 = unknown }
  end;
  TToolProgressCallback = procedure(const AProgress: TToolProgress);

  { S9: 流式输出通道（对照 grok ToolStreamItem） }
  TToolStreamKind = (tskText, tskFile, tskProgress, tskTerminal);
  TToolStreamItem = record
    Kind: TToolStreamKind;
    Text: string;         { tskText }
    FileData: string;     { tskFile: base64 数据 }
    FileMime: string;     { tskFile: MIME 类型 }
    FileName: string;     { tskFile: 可选文件名 }
    ProgressMsg: string;  { tskProgress }
    ProgressPct: Integer; { tskProgress: 0..100；-1=unknown }
    TerminalOk: Boolean;  { tskTerminal: 最终是否成功 }
    TerminalError: string;{ tskTerminal: 失败原因 }
  end;
  TToolStreamCallback = procedure(const AItem: TToolStreamItem);

  { 工具调用上下文（CONTRACT §2） }
  TToolContext = record
    LogicalRoot: string;          { 逻辑根；工具内路径相对此 }
    GitRepo: IGitRepository;      { 已打开的仓库句柄；nil=未附着 }
    OnProgress: TToolProgressCallback;  { S7: 进度回调；nil=无进度 }
    OnStream: TToolStreamCallback;      { S9: 流式输出回调；nil=无流式 }
    { S12: Exec 单次执行超时（毫秒；0=core 默认；config 键 tools.exec_timeout_ms） }
    ExecTimeoutMs: Int64;
    { D29: Exec OS 沙箱规格（config 键 tools.sandbox）；零规格=不包装。
      非空时 ToolExec 把命令包进 bwrap（BuildBwrapCommand 纯组装）。
      与 permission Profile 分离：Profile 决定能否调 Exec，沙箱决定执行时的进程隔离。 }
    Sandbox: TSandboxSpec;
  end;

  { 工具执行函数 }
  TToolInvoke = function(const ACtx: TToolContext;
    const AInput: TJsonValue; out AResult: TToolResult): Boolean;

  { 注册工具记录 }
  TToolEntry = record
    Name: string;
    Spec: TToolSpec;
    Invoke: TToolInvoke;
  end;

  { 刀 81: 工具注册表所有者对象——全局可变态自裸数组收敛为显式类型
    （对照 codex ToolRegistry 实例/opencode DI 服务/grok-build registry 模块：
    三家均无裸全局数组）。装配期写（RegisterPhase3Tools）、运行期只读
    （Find*/List*——S5 并行执行读安全，与既有线程语义一致）；
    单元默认单例经自由函数薄委托暴露，公开 API 零变化 }
  TToolRegistry = class
  private
    FItems: array of TToolEntry;
  public
    function Count: Integer;
    { 注册条目：空名/nil invoke 拒绝、schema 校验失败拒绝；
      同名覆盖已有条目（不追加） }
    function RegisterCap(const AName, ADescription: string;
      const AInputSchema: TOwnedJson; AClass: TPermissionClass;
      ASide: TSideEffect; AInvoke: TToolInvoke;
      const ACapabilities: TToolCapabilities): Boolean;
    function FindInvoke(const AName: string): TToolInvoke;
    function FindSpec(const AName: string; out ASpec: TToolSpec): Boolean;
    function ListNames: TStringArray;
    function ListSpecs: TToolSpecArray;
    procedure Clear;
  end;

{ ── 注册表 ──────────────────────────────────────────────────────────────── }

{ K122: 多实例隔离——显式创建隔离注册表（对齐 grok ToolRegistryBuilder::finalize / opencode Layer）。
  默认单例 GRegObj 仍由自由函数薄委托，公开 API 零破坏；新实例用于 per-session / per-test 隔离，
  消除跨会话污染（全局可变单例→显式所有者）。 }
function CreateToolRegistry: TToolRegistry;
function FreeToolRegistry(var AReg: TToolRegistry): Boolean;
function RegisterPhase3ToolsTo(AReg: TToolRegistry): Boolean;

{ 注册工具（覆盖同 name；返回 False 表示 spec 校验失败） }
function RegisterTool(const AName, ADescription: string;
  const AInputSchema: TOwnedJson; AClass: TPermissionClass;
  ASide: TSideEffect; AInvoke: TToolInvoke): Boolean;

{ S8: 注册工具带 Capabilities }
function RegisterToolCap(const AName, ADescription: string;
  const AInputSchema: TOwnedJson; AClass: TPermissionClass;
  ASide: TSideEffect; AInvoke: TToolInvoke;
  const ACapabilities: TToolCapabilities): Boolean;

{ S11: 调用侧输入 schema 校验——按注册 schema 检查 Input：
  type 顶层、properties 逐字段类型、required 必填；未知字段放行（向后兼容）。
  返回错误描述，空=通过。纯 core.json 无 IO。
  对照 opencode `Tool.make` decode（非法 → ToolFailure 不入 Invoke）。 }
function ValidateToolInput(const ASpec: TToolSpec;
  const AInput: TJsonValue): string;

{ 查找工具；未注册返回 nil }
function FindTool(const AName: string): TToolInvoke;

{ 查找工具 spec；未注册返回 False }
function FindToolSpec(const AName: string; out ASpec: TToolSpec): Boolean;

{ S8: 查找工具 Capabilities；未注册返回 False }
function FindToolCapabilities(const AName: string;
  out ACap: TToolCapabilities): Boolean;

{ 列出所有已注册工具名 }
function ListTools: TStringArray;

{ 列出所有已注册工具 spec（供 runtime.SetTools 注入） }
function ListToolSpecs: TToolSpecArray;

{ 清空注册表（测试用） }
procedure ClearTools;

{ ── Phase 3 工具实现 ────────────────────────────────────────────────────── }

{ ReadFile: 读逻辑根下文件 }
function ToolReadFile(const ACtx: TToolContext;
  const AInput: TJsonValue; out AResult: TToolResult): Boolean;

{ ListDir: 列目录 }
function ToolListDir(const ACtx: TToolContext;
  const AInput: TJsonValue; out AResult: TToolResult): Boolean;

{ GitStatus: 经 workspace/git 的只读状态 }
function ToolGitStatus(const ACtx: TToolContext;
  const AInput: TJsonValue; out AResult: TToolResult): Boolean;

{ GitDiff: 经 workspace/git 的 diff }
function ToolGitDiff(const ACtx: TToolContext;
  const AInput: TJsonValue; out AResult: TToolResult): Boolean;

{ WriteFile: 写逻辑根下文件 }
function ToolWriteFile(const ACtx: TToolContext;
  const AInput: TJsonValue; out AResult: TToolResult): Boolean;

{ Exec: 受控例外桩（固定拒绝，走完整 Invoke 裁决路径） }
function ToolExec(const ACtx: TToolContext;
  const AInput: TJsonValue; out AResult: TToolResult): Boolean;

{ S32: run_agent 占位桩——runtime 特判在 Invoke 前拦截，这里不可达；
  若未来放开（非 runtime 宿主直调）则显式失败，防静默空转 }
function ToolRunAgentStub(const ACtx: TToolContext;
  const AInput: TJsonValue; out AResult: TToolResult): Boolean;

{ 刀 22: todo——全量替换显式待办清单（items: [{content, status}]）：
  会话内声明（pcPure/seSessionMeta），幂等；状态枚举 pending /
  in_progress / completed / cancelled（缺省 pending）。 }
function ToolTodo(const ACtx: TToolContext;
  const AInput: TJsonValue; out AResult: TToolResult): Boolean;

{ 刀 22: plan——提交当前计划全文（content: string）：
  会话内声明式；视图层 TuiPlanFromSnapshot 提取最近一次调用。 }
function ToolPlan(const ACtx: TToolContext;
  const AInput: TJsonValue; out AResult: TToolResult): Boolean;

{ 注册所有 Phase 3 必达工具 }
function RegisterPhase3Tools: Boolean;

{ ── 输出截断（S4，对照 opencode ToolOutputStore MAX_LINES/MAX_BYTES） ────── }
{ 截断工具输出：trbText 行数+字节双重截断；trbJson 字节截断降级为 trbText；
  trbError 不截断。截断时追加 marker 说明省略量。 }
procedure TruncateToolResult(var AResult: TToolResult);

{ P6: 截断标记单点——'...[truncated: N more bytes]'。
  tools 字节截断与 agent 注入截断共用，计数/格式只此一份。 }
function TruncationMarker(const AOmitted: Integer): string;

{ S7: 发出工具进度事件；OnProgress=nil 时静默 no-op }
procedure EmitToolProgress(const ACtx: TToolContext;
  AKind: TToolProgressKind; const AToolName, AMsg: string;
  APercent: Integer = -1);

{ S9: 发出流式输出块；OnStream=nil 时静默 no-op }
procedure EmitStreamChunk(const ACtx: TToolContext;
  const AItem: TToolStreamItem);

{ 工具名常量 }
const
  TOOL_READFILE   = 'ReadFile';
  TOOL_LISTDIR    = 'ListDir';
  TOOL_GITSTATUS  = 'GitStatus';
  TOOL_GITDIFF    = 'GitDiff';
  TOOL_WRITEFILE  = 'WriteFile';
  TOOL_EXEC       = 'Exec';
  { S32: subagent——LLM 可见工具；执行由 runtime 特判（嵌套 turn），
    注册侧只占位 stub（运行时不可达；兜底报错防静默） }
  TOOL_RUN_AGENT  = 'run_agent';
  { 刀 22: plan/todo——会话内声明式状态（pcPure/seSessionMeta）：
    todo=全量替换显式待办清单（agent 拆解任务），plan=当前计划全文
    （声明式；批准/实施 gate 属行为层待需求驱动） }
  TOOL_TODO       = 'todo';
  TOOL_PLAN       = 'plan';

  { 输出截断阈值（对照 opencode ToolOutputStore；单源 CODE888_TOOL_OUTPUT_*） }
  MAX_TOOL_OUTPUT_LINES = CODE888_TOOL_OUTPUT_MAX_LINES;
  MAX_TOOL_OUTPUT_BYTES = CODE888_TOOL_OUTPUT_MAX_BYTES;
  { 刀 22: todo 条目上限 / plan 内容上限（防 agent 请求体爆炸；单源 CODE888_TODO/PLAN_*） }
  MAX_TODO_ITEMS = CODE888_TODO_MAX_ITEMS;
  MAX_PLAN_CONTENT = CODE888_PLAN_MAX_CHARS;

implementation

uses
  nextpas.core.text.utils;
var
  { 刀 81: 默认注册表单例——initialization 创建/finalization 释放；
    全局可变态的单一所有者，自由函数 API 薄委托至此 }
  GRegObj: TToolRegistry;

{ ── 注册表 ──────────────────────────────────────────────────────────────── }

function CreateToolRegistry: TToolRegistry;
begin
  Result := TToolRegistry.Create;
end;

function FreeToolRegistry(var AReg: TToolRegistry): Boolean;
begin
  if AReg = nil then Exit(False);
  AReg.Free;
  AReg := nil;
  Result := True;
end;

function RegisterTool(const AName, ADescription: string;
  const AInputSchema: TOwnedJson; AClass: TPermissionClass;
  ASide: TSideEffect; AInvoke: TToolInvoke): Boolean;
begin
  Result := RegisterToolCap(AName, ADescription, AInputSchema, AClass, ASide,
    AInvoke, DefaultToolCapabilities);
end;

function TToolRegistry.Count: Integer;
begin
  Result := Length(FItems);
end;

function TToolRegistry.RegisterCap(const AName, ADescription: string;
  const AInputSchema: TOwnedJson; AClass: TPermissionClass;
  ASide: TSideEffect; AInvoke: TToolInvoke;
  const ACapabilities: TToolCapabilities): Boolean;
var
  I: Integer;
  Spec: TToolSpec;
  Err: string;
begin
  if AName = '' then
    Exit(False);
  if not Assigned(AInvoke) then
    Exit(False);

  Spec := MakeToolSpecCap(AName, ADescription, AInputSchema, AClass, ASide,
    teDirect, ACapabilities);
  if not ValidateToolSpec(Spec, Err) then
    Exit(False);

  { 覆盖已有 }
  for I := 0 to High(FItems) do
    if FItems[I].Name = AName then
    begin
      FItems[I].Spec := Spec;
      FItems[I].Invoke := AInvoke;
      Exit(True);
    end;

  SetLength(FItems, Length(FItems) + 1);
  FItems[High(FItems)].Name := AName;
  FItems[High(FItems)].Spec := Spec;
  FItems[High(FItems)].Invoke := AInvoke;
  Result := True;
end;

function RegisterToolCap(const AName, ADescription: string;
  const AInputSchema: TOwnedJson; AClass: TPermissionClass;
  ASide: TSideEffect; AInvoke: TToolInvoke;
  const ACapabilities: TToolCapabilities): Boolean;
begin
  Result := GRegObj.RegisterCap(AName, ADescription, AInputSchema, AClass,
    ASide, AInvoke, ACapabilities);
end;

function FindTool(const AName: string): TToolInvoke;
begin
  Result := GRegObj.FindInvoke(AName);
end;

{ S11: 轻量 JSON Schema 子集校验——type=object 顶层、properties{field:type}、
  required[] 必填；未知字段放行（对既有调用宽松，防误伤）。
  类型名集：string/integer/number/boolean/array/object；缺 type 不校验该字段。 }
function ValidateToolInput(const ASpec: TToolSpec;
  const AInput: TJsonValue): string;
var
  SchemaDoc: IJsonDocument;
  Root, Props, Req, FieldVal, PropVal: TJsonValue;
  I: UInt32;
  FieldName: string;
  TypeName: string;
  Matched: Boolean;
begin
  Result := '';
  { 无 schema（空 JSON 对象 / 空串）→ 不校验 }
  if (Trim(string(ASpec.Input)) = '') or (Trim(string(ASpec.Input)) = '{}') then
    Exit;
  if not TryJsonParse(string(ASpec.Input), SchemaDoc) then
    Exit;
  if SchemaDoc.HasError then
    Exit;
  Root := SchemaDoc.Root;
  if not Root.IsObject then
    Exit;
  if not AInput.IsObject then
    Exit('tool_input_invalid: input must be an object');

  { required 数组：字段缺失 → 非法 }
  Req := Root.ObjectGet('required');
  if Req.IsValid and Req.IsArray then
    for I := 0 to Req.ArrayLen - 1 do
    begin
      FieldName := Req.ArrayGet(I).AsStr.ToString;
      if FieldName = '' then
        Continue;
      if not AInput.ObjectHas(FieldName) then
        Exit('tool_input_invalid: missing required "' + FieldName + '"');
    end;

  Props := Root.ObjectGet('properties');
  if not (Props.IsValid and Props.IsObject) then
    Exit;
  for I := 0 to Props.ObjectLen - 1 do
  begin
    FieldName := Props.ObjectKeyAt(I).ToString;
    PropVal := Props.ObjectValueAt(I);
    if not (PropVal.IsValid and PropVal.IsObject) then
      Continue;
    { 字段不在调用里 → 跳过（缺省由 required 管） }
    if not AInput.ObjectHas(FieldName) then
      Continue;
    TypeName := PropVal.ObjectGet('type').AsStr.ToString;
    if TypeName = '' then
      Continue;
    FieldVal := AInput.ObjectGet(FieldName);
    Matched := False;
    case FieldVal.Kind of
      jnkString: Matched := TypeName = 'string';
      jnkInt, jnkReal: Matched := (TypeName = 'integer') or (TypeName = 'number');
      jnkBool: Matched := TypeName = 'boolean';
      jnkArray: Matched := TypeName = 'array';
      jnkObject: Matched := TypeName = 'object';
      jnkNull:
        { null 只允许 "null" 或显式无 type 约束；按宽松放行 }
        Matched := True;
    end;
    if not Matched then
      Exit('tool_input_invalid: "' + FieldName + '" expects ' + TypeName);
  end;
end;

function FindToolSpec(const AName: string; out ASpec: TToolSpec): Boolean;
begin
  Result := GRegObj.FindSpec(AName, ASpec);
end;

function FindToolCapabilities(const AName: string;
  out ACap: TToolCapabilities): Boolean;
var
  Spec: TToolSpec;
begin
  if FindToolSpec(AName, Spec) then
  begin
    ACap := Spec.Capabilities;
    Exit(True);
  end;
  Result := False;
end;

function ListTools: TStringArray;
begin
  Result := GRegObj.ListNames;
end;

function ListToolSpecs: TToolSpecArray;
begin
  Result := GRegObj.ListSpecs;
end;

procedure ClearTools;
begin
  GRegObj.Clear;
end;

{ ── 工具辅助 ────────────────────────────────────────────────────────────── }

function MakeErrResult(const AId: string; const AMsg: string): TToolResult;
begin
  Result := MakeToolResultError(AId, esExecuting, AMsg);
end;

function MakeOkTextResult(const AId, AText: string): TToolResult;
begin
  Result := MakeToolResultOkText(AId, AText);
end;

{ 检查路径是否在逻辑根下（安全隔离）。
  边界检查防前缀误匹配：/repo-evil 不得匹配 /repo。
  实现：归一化后复用 permission.PathStartsWithRoot（唯一前缀判断）。 }
function IsPathSafe(const ALogicalRoot, APath: string): Boolean;
var
  Root, P: string;
begin
  if (ALogicalRoot = '') or (APath = '') then
    Exit(False);
  Root := ExcludeTrailingPathDelimiter(PathToSlash(PathNormalize(ALogicalRoot)));
  if Root = '' then
    Exit(False);
  if PathIsAbsolute(APath) then
    P := PathToSlash(PathNormalize(APath))
  else
    P := PathToSlash(PathNormalize(PathJoinN([ALogicalRoot, APath])));
  Result := PathStartsWithRoot(Root, P);
end;

{ ── ReadFile ────────────────────────────────────────────────────────────── }

function ToolReadFile(const ACtx: TToolContext;
  const AInput: TJsonValue; out AResult: TToolResult): Boolean;
var
  PathVal: TJsonValue;
  RelPath, FullPath, Content: string;
begin
  AResult := Default(TToolResult);
  if not AInput.IsObject then
  begin
    AResult := MakeErrResult('', 'input must be an object');
    Exit(False);
  end;

  PathVal := AInput.ObjectGet('path');
  if (not PathVal.IsValid) or (PathVal.Kind <> jnkString) then
  begin
    AResult := MakeErrResult('', 'missing required field: path');
    Exit(False);
  end;

  RelPath := PathVal.AsStr.ToString;
  if RelPath = '' then
  begin
    AResult := MakeErrResult('', 'path must not be empty');
    Exit(False);
  end;

  if not IsPathSafe(ACtx.LogicalRoot, RelPath) then
  begin
    AResult := MakeErrResult('', 'path outside logical root');
    Exit(False);
  end;

  FullPath := PathNormalize(PathJoinN([ACtx.LogicalRoot, RelPath]));
  if not Exists(FullPath) then
  begin
    AResult := MakeErrResult('', 'file not found: ' + RelPath);
    Exit(False);
  end;

  try
    Content := ReadFileText(FullPath);
    AResult := MakeOkTextResult('', Content);
    Result := True;
  except
    on E: Exception do
    begin
      AResult := MakeErrResult('', 'read failed: ' + E.Message);
      Exit(False);
    end;
  end;
end;

{ ── ListDir ─────────────────────────────────────────────────────────────── }

function ToolListDir(const ACtx: TToolContext;
  const AInput: TJsonValue; out AResult: TToolResult): Boolean;
var
  PathVal: TJsonValue;
  RelPath, FullPath: string;
  Entries: TDirEntryArray;
  I: Integer;
  B: IJsonBuilder;
  Item: string;
begin
  AResult := Default(TToolResult);
  if not AInput.IsObject then
  begin
    AResult := MakeErrResult('', 'input must be an object');
    Exit(False);
  end;

  PathVal := AInput.ObjectGet('path');
  if (PathVal.IsValid) and (PathVal.Kind = jnkString) then
    RelPath := PathVal.AsStr.ToString
  else
    RelPath := '';

  if RelPath = '' then
    FullPath := ACtx.LogicalRoot
  else
  begin
    if not IsPathSafe(ACtx.LogicalRoot, RelPath) then
    begin
      AResult := MakeErrResult('', 'path outside logical root');
      Exit(False);
    end;
    FullPath := PathNormalize(PathJoinN([ACtx.LogicalRoot, RelPath]));
  end;

  if not DirectoryExists(FullPath) then
  begin
    AResult := MakeErrResult('', 'directory not found: ' + RelPath);
    Exit(False);
  end;

  try
    Entries := ReadDir(FullPath);
    B := JsonBuilder(256);
    B.BeginArray;
    for I := 0 to High(Entries) do
    begin
      if Entries[I].IsDir then
        Item := Entries[I].Name + '/'
      else
        Item := Entries[I].Name;
      B.Str(Item);
    end;
    B.EndArray;
    AResult := MakeToolResultOkJson('', TOwnedJson(B.ToString));
    Result := True;
  except
    on E: Exception do
    begin
      AResult := MakeErrResult('', 'listdir failed: ' + E.Message);
      Exit(False);
    end;
  end;
end;

{ ── GitStatus ───────────────────────────────────────────────────────────── }

function ToolGitStatus(const ACtx: TToolContext;
  const AInput: TJsonValue; out AResult: TToolResult): Boolean;
var
  Entries: TGitStatusEntryArray;
  I: Integer;
  B: IJsonBuilder;
begin
  AResult := Default(TToolResult);
  if ACtx.GitRepo = nil then
  begin
    AResult := MakeErrResult('', 'no git repository attached');
    Exit(False);
  end;

  try
    Entries := ACtx.GitRepo.Status;
    B := JsonBuilder(256);
    B.BeginArray;
    for I := 0 to High(Entries) do
    begin
      B.BeginObject;
      B.Key('path'); B.Str(Entries[I].Path);
      B.Key('index'); B.Str(GitStatusKindToStr(Entries[I].Index));
      B.Key('workdir'); B.Str(GitStatusKindToStr(Entries[I].Workdir));
      B.EndObject;
    end;
    B.EndArray;
    AResult := MakeToolResultOkJson('', TOwnedJson(B.ToString));
    Result := True;
  except
    on E: Exception do
    begin
      AResult := MakeErrResult('', 'git status failed: ' + E.Message);
      Exit(False);
    end;
  end;
end;

{ ── GitDiff ─────────────────────────────────────────────────────────────── }

function ToolGitDiff(const ACtx: TToolContext;
  const AInput: TJsonValue; out AResult: TToolResult): Boolean;
var
  RefVal: TJsonValue;
  Ref: string;
  Diff: TGitDiff;
  I, J: Integer;
  B: IJsonBuilder;
begin
  AResult := Default(TToolResult);
  if ACtx.GitRepo = nil then
  begin
    AResult := MakeErrResult('', 'no git repository attached');
    Exit(False);
  end;

  if AInput.IsObject then
  begin
    RefVal := AInput.ObjectGet('ref');
    if (RefVal.IsValid) and (RefVal.Kind = jnkString) then
      Ref := RefVal.AsStr.ToString;
  end;

  try
    Diff := ACtx.GitRepo.Diff(Ref);
    B := JsonBuilder(256);
    B.BeginArray;
    for I := 0 to High(Diff.Hunks) do
    begin
      B.BeginObject;
      B.Key('old_start'); B.Int(Diff.Hunks[I].OldStart);
      B.Key('old_count'); B.Int(Diff.Hunks[I].OldCount);
      B.Key('new_start'); B.Int(Diff.Hunks[I].NewStart);
      B.Key('new_count'); B.Int(Diff.Hunks[I].NewCount);
      B.Key('header'); B.Str(Diff.Hunks[I].Header);
      B.Key('lines');
      B.BeginArray;
      for J := 0 to High(Diff.Hunks[I].Lines) do
        B.Str(Diff.Hunks[I].Lines[J]);
      B.EndArray;
      B.EndObject;
    end;
    B.EndArray;
    AResult := MakeToolResultOkJson('', TOwnedJson(B.ToString));
    Result := True;
  except
    on E: Exception do
    begin
      AResult := MakeErrResult('', 'git diff failed: ' + E.Message);
      Exit(False);
    end;
  end;
end;

{ ── WriteFile ───────────────────────────────────────────────────────────── }

function ToolWriteFile(const ACtx: TToolContext;
  const AInput: TJsonValue; out AResult: TToolResult): Boolean;
var
  PathVal, ContentVal: TJsonValue;
  RelPath, FullPath, Content: string;
begin
  AResult := Default(TToolResult);
  if not AInput.IsObject then
  begin
    AResult := MakeErrResult('', 'input must be an object');
    Exit(False);
  end;

  PathVal := AInput.ObjectGet('path');
  if (not PathVal.IsValid) or (PathVal.Kind <> jnkString) then
  begin
    AResult := MakeErrResult('', 'missing required field: path');
    Exit(False);
  end;

  ContentVal := AInput.ObjectGet('content');
  if (not ContentVal.IsValid) or (ContentVal.Kind <> jnkString) then
  begin
    AResult := MakeErrResult('', 'missing required field: content');
    Exit(False);
  end;

  RelPath := PathVal.AsStr.ToString;
  Content := ContentVal.AsStr.ToString;

  if (RelPath = '') or (Content = '') then
  begin
    AResult := MakeErrResult('', 'path and content must not be empty');
    Exit(False);
  end;

  if not IsPathSafe(ACtx.LogicalRoot, RelPath) then
  begin
    AResult := MakeErrResult('', 'path outside logical root');
    Exit(False);
  end;

  FullPath := PathNormalize(PathJoinN([ACtx.LogicalRoot, RelPath]));

  try
    { 确保父目录存在 }
    MkdirAll(PathDir(FullPath), PermDirDefault);
    WriteFileText(FullPath, Content, PermDefault);
    AResult := MakeOkTextResult('', 'written ' + IntToStr(Length(Content)) + ' bytes');
    Result := True;
  except
    on E: Exception do
    begin
      AResult := MakeErrResult('', 'write failed: ' + E.Message);
      Exit(False);
    end;
  end;
end;

{ ── Exec ────────────────────────────────────────────────────────────────── }

{ 命令行分词：空白分隔 + '…'/“…” 引号组（无转义、无 shell 语义）。
  未闭合引号 → 返回空数组（非法）。首 token = 可执行文件（对齐
  permission.ExecCommandPrincipal 的主名语义：白名单键 = 首 token）。 }
function TokenizeCommandLine(const S: string): TStringArray;
var
  I, N: Integer;
  C: Char;
  InS, InD: Boolean;
  Cur: string;

  procedure Push;
  begin
    if Cur = '' then
      Exit;
    SetLength(Result, N + 1);
    Result[N] := Cur;
    Inc(N);
    Cur := '';
  end;

begin
  Result := nil;
  N := 0;
  InS := False;
  InD := False;
  Cur := '';
  for I := 1 to Length(S) do
  begin
    C := S[I];
    if InS then
    begin
      if C = '''' then
        InS := False
      else
        Cur := Cur + C;
    end
    else if InD then
    begin
      if C = '"' then
        InD := False
      else
        Cur := Cur + C;
    end
    else
      case C of
        ' ', #9, #10, #13:
          Push;
        '''':
          InS := True;
        '"':
          InD := True;
      else
        Cur := Cur + C;
      end;
  end;
  if InS or InD then
  begin
    Result := nil;
    Exit;
  end;
  Push;
end;

function ToolExec(const ACtx: TToolContext;
  const AInput: TJsonValue; out AResult: TToolResult): Boolean;
var
  CmdVal: TJsonValue;
  Cmd, ExePath, ErrOut: string;
  Tokens, Args, WrappedArgs: TStringArray;
  BwrapPath: string;
  I: Integer;
  Out: TProcessOutput;
  Item: TToolStreamItem;
begin
  AResult := Default(TToolResult);
  if not AInput.IsObject then
  begin
    AResult := MakeErrResult('', 'exec: input must be an object');
    Exit(False);
  end;

  Cmd := '';
  CmdVal := AInput.ObjectGet('command');
  if CmdVal.IsValid and (CmdVal.Kind = jnkString) then
    Cmd := CmdVal.AsStr.ToString;
  if Cmd = '' then
  begin
    CmdVal := AInput.ObjectGet('cmd');
    if CmdVal.IsValid and (CmdVal.Kind = jnkString) then
      Cmd := CmdVal.AsStr.ToString;
  end;
  if Cmd = '' then
  begin
    AResult := MakeErrResult('', 'exec: missing command');
    Exit(False);
  end;

  { 防御：命令链 fail-closed——裁决层已查（StrategyExec），直接调用兜底；
    工具层不做白名单（白名单是运行时/配置语境，工具无此语境）。 }
  if HasCommandChain(Cmd) then
  begin
    AResult := MakeErrResult('', 'exec denied: command chain not allowed');
    Exit(False);
  end;

  Tokens := TokenizeCommandLine(Cmd);
  if Length(Tokens) = 0 then
  begin
    AResult := MakeErrResult('', 'exec: invalid command line');
    Exit(False);
  end;
  { 主名必须可解析（空/仅路径 → 拒绝；对齐白名单键语义） }
  if ExecCommandPrincipal(Cmd) = '' then
  begin
    AResult := MakeErrResult('', 'exec: empty command name');
    Exit(False);
  end;

  if not TryLookPath(Tokens[0], ExePath) then
  begin
    AResult := MakeErrResult('', 'exec: command not found: ' + Tokens[0]);
    Exit(False);
  end;
  SetLength(Args, Length(Tokens) - 1);
  for I := 1 to High(Tokens) do
    Args[I - 1] := Tokens[I];

  try
    { cwd = 逻辑根（空 = 继承进程 cwd）；64 MiB 输出上限由 core 兜底。
      S12: ExecTimeoutMs>0 → RunInTimeout（config 键 tools.exec_timeout_ms）；
      0=core 默认（向后兼容）。
      D29: Sandbox 非空 → bwrap 包装（BuildBwrapCommand 纯组装[bwrap, args..., --,
      exe, args]；bwrap 作为 APath 交 RunIn）；spawn/超时/上限复用同一链。
      bwrap 找不到 → fail-closed 拒绝（不做静默降级直跑）。 }
    if not IsEmptySandboxSpec(ACtx.Sandbox) then
    begin
      if not TryLookPath('bwrap', BwrapPath) then
      begin
        AResult := MakeErrResult('', 'exec sandboxed: bwrap unavailable');
        Exit(False);
      end;
      WrappedArgs := BuildBwrapCommand(ACtx.Sandbox, ExePath, Args);
      if ACtx.ExecTimeoutMs > 0 then
        Out := RunInTimeout(BwrapPath, WrappedArgs, ACtx.LogicalRoot,
          TDuration.FromMilliseconds(ACtx.ExecTimeoutMs))
      else
        Out := RunIn(BwrapPath, WrappedArgs, ACtx.LogicalRoot);
    end
    else if ACtx.ExecTimeoutMs > 0 then
      Out := RunInTimeout(ExePath, Args, ACtx.LogicalRoot,
        TDuration.FromMilliseconds(ACtx.ExecTimeoutMs))
    else
      Out := RunIn(ExePath, Args, ACtx.LogicalRoot);
  except
    on E: EProcessError do
    begin
      AResult := MakeErrResult('', 'exec failed: ' + E.Message);
      Exit(False);
    end;
  end;

  { S9 流式通道：执行后整块回投（同步 RunIn 无增量读；逐行流式留异步工具） }
  if Assigned(ACtx.OnStream) and (Out.StdOut <> '') then
  begin
    Item.Kind := tskText;
    Item.Text := Out.StdOut;
    EmitStreamChunk(ACtx, Item);
  end;

  if Out.TimedOut then
  begin
    AResult := MakeErrResult('', 'exec timed out');
    Exit(False);
  end;
  if Out.ExitCode <> 0 then
  begin
    if Out.StdErr <> '' then
      ErrOut := Out.StdErr
    else
      ErrOut := Out.StdOut;
    AResult := MakeErrResult('',
      'exec failed (exit ' + IntToStr(Out.ExitCode) + '): ' + Trim(ErrOut));
    Exit(False);
  end;

  AResult := MakeOkTextResult('', Out.StdOut);
  Result := True;
end;

{ S32: run_agent 占位桩——runtime 特判在 Invoke 前拦截，这里不可达；
  若未来放开（非 runtime 宿主直调）则显式失败，防静默空转 }
function ToolRunAgentStub(const ACtx: TToolContext;
  const AInput: TJsonValue; out AResult: TToolResult): Boolean;
begin
  AResult := MakeErrResult('', TOOL_RUN_AGENT + ': runtime-only tool (stub guard)');
  Exit(False);
end;

{ ── todo / plan（刀 22：会话内声明式状态） ─────────────────────────────── }

{ todo 状态枚举（与 TuiTodoFromSnapshot 解析一致；非法 → 拒绝） }
function ValidTodoStatus(const S: string): Boolean;
begin
  Result := (S = 'pending') or (S = 'in_progress') or
            (S = 'completed') or (S = 'cancelled');
end;

function ToolTodo(const ACtx: TToolContext;
  const AInput: TJsonValue; out AResult: TToolResult): Boolean;
var
  Items: TJsonValue;
  N, I: Integer;
  Item, CV, SV: TJsonValue;
  LContent, LStatus: string;
  LCompleted: Integer;
  B: IJsonBuilder;
begin
  AResult := Default(TToolResult);
  if not AInput.IsObject then
  begin
    AResult := MakeErrResult('', 'input must be an object');
    Exit(False);
  end;
  Items := AInput.ObjectGet('items');
  if (not Items.IsValid) or (Items.Kind <> jnkArray) then
  begin
    AResult := MakeErrResult('', 'missing required field: items');
    Exit(False);
  end;
  N := Integer(Items.ArrayLen);
  if N > MAX_TODO_ITEMS then
  begin
    AResult := MakeErrResult('', 'too many todo items (max ' +
      IntToStr(MAX_TODO_ITEMS) + ')');
    Exit(False);
  end;
  LCompleted := 0;
  for I := 0 to N - 1 do
  begin
    Item := Items.ArrayGet(I);
    if (not Item.IsValid) or (not Item.IsObject) then
    begin
      AResult := MakeErrResult('', 'items[' + IntToStr(I) + '] must be an object');
      Exit(False);
    end;
    CV := Item.ObjectGet('content');
    if (not CV.IsValid) or (CV.Kind <> jnkString) then
    begin
      AResult := MakeErrResult('', 'items[' + IntToStr(I) +
        ']: missing required field: content');
      Exit(False);
    end;
    LContent := CV.AsStr.ToString;
    if LContent = '' then
    begin
      AResult := MakeErrResult('', 'items[' + IntToStr(I) +
        ']: content must not be empty');
      Exit(False);
    end;
    SV := Item.ObjectGet('status');
    if SV.IsValid and (SV.Kind = jnkString) then
      LStatus := SV.AsStr.ToString
    else
      LStatus := 'pending';
    if not ValidTodoStatus(LStatus) then
    begin
      AResult := MakeErrResult('', 'items[' + IntToStr(I) +
        ']: invalid status "' + LStatus + '"');
      Exit(False);
    end;
    if LStatus = 'completed' then
      Inc(LCompleted);
  end;
  { 摘要回填：agent 可见清单计数（全量替换已由视图层解析 tool_use 得到） }
  B := JsonBuilder(64);
  B.BeginObject;
  B.Key('status'); B.Str('ok');
  B.Key('count'); B.Int(N);
  B.Key('completed'); B.Int(LCompleted);
  B.EndObject;
  AResult := MakeOkTextResult('', B.ToString);
  Result := True;
end;

function ToolPlan(const ACtx: TToolContext;
  const AInput: TJsonValue; out AResult: TToolResult): Boolean;
var
  CV: TJsonValue;
  LContent: string;
  B: IJsonBuilder;
begin
  AResult := Default(TToolResult);
  if not AInput.IsObject then
  begin
    AResult := MakeErrResult('', 'input must be an object');
    Exit(False);
  end;
  CV := AInput.ObjectGet('content');
  if (not CV.IsValid) or (CV.Kind <> jnkString) then
  begin
    AResult := MakeErrResult('', 'missing required field: content');
    Exit(False);
  end;
  LContent := CV.AsStr.ToString;
  if LContent = '' then
  begin
    AResult := MakeErrResult('', 'content must not be empty');
    Exit(False);
  end;
  if Length(LContent) > MAX_PLAN_CONTENT then
  begin
    AResult := MakeErrResult('', 'plan too long (max ' +
      IntToStr(MAX_PLAN_CONTENT) + ' chars)');
    Exit(False);
  end;
  B := JsonBuilder(64);
  B.BeginObject;
  B.Key('status'); B.Str('submitted');
  B.Key('content_length'); B.Int(Length(LContent));
  B.EndObject;
  AResult := MakeOkTextResult('', B.ToString);
  Result := True;
end;

{ ── 注册 Phase 3 工具 ──────────────────────────────────────────────────── }

function RegisterPhase3Tools: Boolean;
var
  ReadFileSchema, ListDirSchema, GitStatusSchema,
  GitDiffSchema, WriteFileSchema, ExecSchema: TOwnedJson;
  B: IJsonBuilder;
  ReadCap, ListCap, GitStatusCap, GitDiffCap: TToolCapabilities;
  WriteCap, ExecCap: TToolCapabilities;
  AgentCap: TToolCapabilities;
  TodoCap, PlanCap: TToolCapabilities;
begin
  Result := True;

  { S8: 只读工具 = parallel + read-only }
  ReadCap := DefaultToolCapabilities;
  ReadCap.Parallel := True;
  ReadCap.IsReadOnly := True;
  ReadCap.Streamable := False;
  ReadCap.Idempotent := True;

  ListCap := ReadCap;
  GitStatusCap := ReadCap;
  GitDiffCap := ReadCap;

  { WriteFile = serial（非幂等），非只读 }
  WriteCap := DefaultToolCapabilities;
  WriteCap.Parallel := False;
  WriteCap.IsReadOnly := False;
  WriteCap.Idempotent := False;

  { Exec = serial，非只读，需确认 }
  ExecCap := DefaultToolCapabilities;
  ExecCap.Parallel := False;
  ExecCap.IsReadOnly := False;
  ExecCap.Idempotent := False;
  ExecCap.NeedsConfirm := True;
  ExecCap.Streamable := True;

  { run_agent：runtime 内嵌（嵌套 turn）。注册侧仅 schema/描述可见性；
    执行总走 runtime 特判（stub 不可达）。模型成本高 → 需确认 }
  AgentCap := DefaultToolCapabilities;
  AgentCap.Parallel := False;
  AgentCap.IsReadOnly := True;
  AgentCap.Idempotent := False;
  AgentCap.NeedsConfirm := True;
  AgentCap.Streamable := False;

  { ReadFile schema: {path: string} }
  B := JsonBuilder(128);
  B.BeginObject;
  B.Key('type'); B.Str('object');
  B.Key('properties');
  B.BeginObject;
  B.Key('path'); B.BeginObject; B.Key('type'); B.Str('string'); B.EndObject;
  B.EndObject;
  B.Key('required');
  B.BeginArray; B.Str('path'); B.EndArray;
  B.EndObject;
  ReadFileSchema := TOwnedJson(B.ToString);
  if not RegisterToolCap(TOOL_READFILE, 'Read a file from the logical root',
    ReadFileSchema, pcRead, seFilesystem, @ToolReadFile, ReadCap) then
    Result := False;

  { ListDir schema: {path?: string} }
  B := JsonBuilder(128);
  B.BeginObject;
  B.Key('type'); B.Str('object');
  B.Key('properties');
  B.BeginObject;
  B.Key('path'); B.BeginObject; B.Key('type'); B.Str('string'); B.EndObject;
  B.EndObject;
  B.EndObject;
  ListDirSchema := TOwnedJson(B.ToString);
  if not RegisterToolCap(TOOL_LISTDIR, 'List directory contents',
    ListDirSchema, pcRead, seFilesystem, @ToolListDir, ListCap) then
    Result := False;

  { GitStatus schema: {} }
  B := JsonBuilder(32);
  B.BeginObject;
  B.Key('type'); B.Str('object');
  B.Key('properties');
  B.BeginObject; B.EndObject;
  B.EndObject;
  GitStatusSchema := TOwnedJson(B.ToString);
  if not RegisterToolCap(TOOL_GITSTATUS, 'Show git repository status',
    GitStatusSchema, pcRead, seFilesystem, @ToolGitStatus, GitStatusCap) then
    Result := False;

  { GitDiff schema: {ref?: string} }
  B := JsonBuilder(128);
  B.BeginObject;
  B.Key('type'); B.Str('object');
  B.Key('properties');
  B.BeginObject;
  B.Key('ref'); B.BeginObject; B.Key('type'); B.Str('string'); B.EndObject;
  B.EndObject;
  B.EndObject;
  GitDiffSchema := TOwnedJson(B.ToString);
  if not RegisterToolCap(TOOL_GITDIFF, 'Show git diff',
    GitDiffSchema, pcRead, seFilesystem, @ToolGitDiff, GitDiffCap) then
    Result := False;

  { WriteFile schema: {path: string, content: string} }
  B := JsonBuilder(128);
  B.BeginObject;
  B.Key('type'); B.Str('object');
  B.Key('properties');
  B.BeginObject;
  B.Key('path'); B.BeginObject; B.Key('type'); B.Str('string'); B.EndObject;
  B.Key('content'); B.BeginObject; B.Key('type'); B.Str('string'); B.EndObject;
  B.EndObject;
  B.Key('required');
  B.BeginArray; B.Str('path'); B.Str('content'); B.EndArray;
  B.EndObject;
  WriteFileSchema := TOwnedJson(B.ToString);
  if not RegisterToolCap(TOOL_WRITEFILE, 'Write a file to the logical root',
    WriteFileSchema, pcWrite, seFilesystem, @ToolWriteFile, WriteCap) then
    Result := False;

  { Exec schema: {command: string} / {cmd: string} }
  B := JsonBuilder(128);
  B.BeginObject;
  B.Key('type'); B.Str('object');
  B.Key('properties');
  B.BeginObject;
  B.Key('command'); B.BeginObject; B.Key('type'); B.Str('string'); B.EndObject;
  B.Key('cmd'); B.BeginObject; B.Key('type'); B.Str('string'); B.EndObject;
  B.EndObject;
  B.EndObject;
  ExecSchema := TOwnedJson(B.ToString);
  if not RegisterToolCap(TOOL_EXEC, 'Execute a shell command (stub)',
    ExecSchema, pcExec, seProcess, @ToolExec, ExecCap) then
    Result := False;

  { S32: run_agent——runtime 特判执行；schema {prompt: string} }
  B := JsonBuilder(128);
  B.BeginObject;
  B.Key('type'); B.Str('object');
  B.Key('properties');
  B.BeginObject;
  B.Key('prompt'); B.BeginObject; B.Key('type'); B.Str('string'); B.EndObject;
  B.EndObject;
  B.Key('required');
  B.BeginArray; B.Str('prompt'); B.EndArray;
  B.EndObject;
  if not RegisterToolCap(TOOL_RUN_AGENT,
    'Start a subagent that runs an independent task; the result is returned as tool output',
    TOwnedJson(B.ToString), pcRead, seProcess, @ToolRunAgentStub, AgentCap) then
    Result := False;

  { 刀 22: todo/plan——会话内声明式状态（pcPure/seSessionMeta）。
    TodoCap: serial（全量替换非并行）、幂等（重复调用同清单无副作用）、
    不需确认（不打断 agent 流）。 }

  { Todo schema: {items: [{content: string, status?: string}]} }
  B := JsonBuilder(512);
  B.BeginObject;
  B.Key('type'); B.Str('object');
  B.Key('properties');
  B.BeginObject;
  B.Key('items');
  B.BeginObject;
  B.Key('type'); B.Str('array');
  B.Key('items');
  B.BeginObject;
  B.Key('type'); B.Str('object');
  B.Key('properties');
  B.BeginObject;
  B.Key('content');
  B.BeginObject; B.Key('type'); B.Str('string'); B.EndObject;
  B.Key('status');
  B.BeginObject; B.Key('type'); B.Str('string'); B.EndObject;
  B.EndObject;
  B.Key('required');
  B.BeginArray; B.Str('content'); B.EndArray;
  B.EndObject;
  B.EndObject;
  B.EndObject;
  B.Key('required');
  B.BeginArray; B.Str('items'); B.EndArray;
  B.EndObject;
  TodoCap := DefaultToolCapabilities;
  TodoCap.Parallel := False;
  TodoCap.IsReadOnly := False;
  TodoCap.Idempotent := True;
  TodoCap.NeedsConfirm := False;
  if not RegisterToolCap(TOOL_TODO,
    'Maintain the explicit task checklist (full replacement of the previous ' +
    'list). items: [{content, status}] with status one of ' +
    'pending|in_progress|completed|cancelled (default pending). Call this to ' +
    'break work into visible steps; the UI shows the checklist with progress.',
    TOwnedJson(B.ToString), pcPure, seSessionMeta, @ToolTodo, TodoCap) then
    Result := False;

  { Plan schema: {content: string} }
  B := JsonBuilder(128);
  B.BeginObject;
  B.Key('type'); B.Str('object');
  B.Key('properties');
  B.BeginObject;
  B.Key('content');
  B.BeginObject; B.Key('type'); B.Str('string'); B.EndObject;
  B.EndObject;
  B.Key('required');
  B.BeginArray; B.Str('content'); B.EndArray;
  B.EndObject;
  PlanCap := DefaultToolCapabilities;
  PlanCap.Parallel := False;
  PlanCap.IsReadOnly := False;
  PlanCap.Idempotent := True;
  PlanCap.NeedsConfirm := False;
  if not RegisterToolCap(TOOL_PLAN,
    'Submit the current implementation plan as a single text block (full ' +
    'replacement of the previous plan). The UI shows the latest plan while ' +
    'you work; call it again to revise.',
    TOwnedJson(B.ToString), pcPure, seSessionMeta, @ToolPlan, PlanCap) then
    Result := False;
end;

function RegisterPhase3ToolsTo(AReg: TToolRegistry): Boolean;
var
  B: IJsonBuilder;
  ReadCap, ListCap, GitStatusCap, GitDiffCap: TToolCapabilities;
  WriteCap, ExecCap, AgentCap, TodoCap, PlanCap: TToolCapabilities;
begin
  if AReg = nil then Exit(False);
  Result := True;
  ReadCap := DefaultToolCapabilities;
  ReadCap.Parallel := True; ReadCap.IsReadOnly := True; ReadCap.Streamable := False; ReadCap.Idempotent := True;
  ListCap := ReadCap; GitStatusCap := ReadCap; GitDiffCap := ReadCap;
  WriteCap := DefaultToolCapabilities; WriteCap.Parallel := False; WriteCap.IsReadOnly := False; WriteCap.Idempotent := False;
  ExecCap := DefaultToolCapabilities; ExecCap.Parallel := False; ExecCap.IsReadOnly := False; ExecCap.Idempotent := False; ExecCap.NeedsConfirm := True; ExecCap.Streamable := True;
  AgentCap := DefaultToolCapabilities; AgentCap.Parallel := False; AgentCap.IsReadOnly := True; AgentCap.Idempotent := False; AgentCap.NeedsConfirm := True; AgentCap.Streamable := False;
  B := JsonBuilder(128);
  B.BeginObject; B.Key('type'); B.Str('object'); B.Key('properties'); B.BeginObject;
  B.Key('path'); B.BeginObject; B.Key('type'); B.Str('string'); B.EndObject; B.EndObject;
  B.Key('required'); B.BeginArray; B.Str('path'); B.EndArray; B.EndObject;
  if not AReg.RegisterCap(TOOL_READFILE, 'Read a file from the logical root', TOwnedJson(B.ToString), pcRead, seFilesystem, @ToolReadFile, ReadCap) then Result := False;
  B := JsonBuilder(128);
  B.BeginObject; B.Key('type'); B.Str('object'); B.Key('properties'); B.BeginObject;
  B.Key('path'); B.BeginObject; B.Key('type'); B.Str('string'); B.EndObject; B.EndObject; B.EndObject;
  if not AReg.RegisterCap(TOOL_LISTDIR, 'List directory contents', TOwnedJson(B.ToString), pcRead, seFilesystem, @ToolListDir, ListCap) then Result := False;
  B := JsonBuilder(32);
  B.BeginObject; B.Key('type'); B.Str('object'); B.Key('properties'); B.BeginObject; B.EndObject; B.EndObject;
  if not AReg.RegisterCap(TOOL_GITSTATUS, 'Show git repository status', TOwnedJson(B.ToString), pcRead, seFilesystem, @ToolGitStatus, GitStatusCap) then Result := False;
  B := JsonBuilder(128);
  B.BeginObject; B.Key('type'); B.Str('object'); B.Key('properties'); B.BeginObject;
  B.Key('ref'); B.BeginObject; B.Key('type'); B.Str('string'); B.EndObject; B.EndObject; B.EndObject;
  if not AReg.RegisterCap(TOOL_GITDIFF, 'Show git diff', TOwnedJson(B.ToString), pcRead, seFilesystem, @ToolGitDiff, GitDiffCap) then Result := False;
  B := JsonBuilder(128);
  B.BeginObject; B.Key('type'); B.Str('object'); B.Key('properties'); B.BeginObject;
  B.Key('path'); B.BeginObject; B.Key('type'); B.Str('string'); B.EndObject;
  B.Key('content'); B.BeginObject; B.Key('type'); B.Str('string'); B.EndObject; B.EndObject;
  B.Key('required'); B.BeginArray; B.Str('path'); B.Str('content'); B.EndArray; B.EndObject;
  if not AReg.RegisterCap(TOOL_WRITEFILE, 'Write a file to the logical root', TOwnedJson(B.ToString), pcWrite, seFilesystem, @ToolWriteFile, WriteCap) then Result := False;
  B := JsonBuilder(128);
  B.BeginObject; B.Key('type'); B.Str('object'); B.Key('properties'); B.BeginObject;
  B.Key('command'); B.BeginObject; B.Key('type'); B.Str('string'); B.EndObject;
  B.Key('cmd'); B.BeginObject; B.Key('type'); B.Str('string'); B.EndObject; B.EndObject; B.EndObject;
  if not AReg.RegisterCap(TOOL_EXEC, 'Execute a shell command (stub)', TOwnedJson(B.ToString), pcExec, seProcess, @ToolExec, ExecCap) then Result := False;
  B := JsonBuilder(128);
  B.BeginObject; B.Key('type'); B.Str('object'); B.Key('properties'); B.BeginObject;
  B.Key('prompt'); B.BeginObject; B.Key('type'); B.Str('string'); B.EndObject; B.EndObject;
  B.Key('required'); B.BeginArray; B.Str('prompt'); B.EndArray; B.EndObject;
  if not AReg.RegisterCap(TOOL_RUN_AGENT, 'Start a subagent that runs an independent task; the result is returned as tool output', TOwnedJson(B.ToString), pcRead, seProcess, @ToolRunAgentStub, AgentCap) then Result := False;
  B := JsonBuilder(512);
  B.BeginObject; B.Key('type'); B.Str('object'); B.Key('properties'); B.BeginObject;
  B.Key('items'); B.BeginObject; B.Key('type'); B.Str('array'); B.Key('items'); B.BeginObject;
  B.Key('type'); B.Str('object'); B.Key('properties'); B.BeginObject;
  B.Key('content'); B.BeginObject; B.Key('type'); B.Str('string'); B.EndObject;
  B.Key('status'); B.BeginObject; B.Key('type'); B.Str('string'); B.EndObject; B.EndObject;
  B.Key('required'); B.BeginArray; B.Str('content'); B.EndArray; B.EndObject; B.EndObject; B.EndObject;
  B.Key('required'); B.BeginArray; B.Str('items'); B.EndArray; B.EndObject;
  TodoCap := DefaultToolCapabilities; TodoCap.Parallel := False; TodoCap.IsReadOnly := False; TodoCap.Idempotent := True; TodoCap.NeedsConfirm := False;
  if not AReg.RegisterCap(TOOL_TODO, 'Maintain the explicit task checklist (full replacement of the previous list). items: [{content, status}] with status one of pending|in_progress|completed|cancelled (default pending). Call this to break work into visible steps; the UI shows the checklist with progress.', TOwnedJson(B.ToString), pcPure, seSessionMeta, @ToolTodo, TodoCap) then Result := False;
  B := JsonBuilder(128);
  B.BeginObject; B.Key('type'); B.Str('object'); B.Key('properties'); B.BeginObject;
  B.Key('content'); B.BeginObject; B.Key('type'); B.Str('string'); B.EndObject; B.EndObject;
  B.Key('required'); B.BeginArray; B.Str('content'); B.EndArray; B.EndObject;
  PlanCap := DefaultToolCapabilities; PlanCap.Parallel := False; PlanCap.IsReadOnly := False; PlanCap.Idempotent := True; PlanCap.NeedsConfirm := False;
  if not AReg.RegisterCap(TOOL_PLAN, 'Submit the current implementation plan as a single text block (full replacement of the previous plan). The UI shows the latest plan while you work; call it again to revise.', TOwnedJson(B.ToString), pcPure, seSessionMeta, @ToolPlan, PlanCap) then Result := False;
end;

{ ── 输出截断（S4） ───────────────────────────────────────────────────────── }

{ 计算行数（按 #10 分割；无 #10 则 1 行） }
function CountLines(const S: string): Integer;
var
  I: Integer;
begin
  if S = '' then
    Exit(0);
  Result := 1;
  for I := 1 to Length(S) do
    if S[I] = #10 then
      Inc(Result);
end;

{ 找到第 AMaxLines 行末尾的位置（含 #10）；不够则返回 Length(S) }
function FindLineEnd(const S: string; AMaxLines: Integer): Integer;
var
  I, Lines: Integer;
begin
  if AMaxLines <= 0 then
    Exit(0);
  Lines := 1;
  I := 1;
  while I <= Length(S) do
  begin
    if S[I] = #10 then
    begin
      if Lines >= AMaxLines then
        Exit(I);  { 含 #10 }
      Inc(Lines);
    end;
    Inc(I);
  end;
  Result := Length(S);
end;

{ P6: 截断标记单点——'...[truncated: N more bytes]'。
  tools 字节截断与 agent 注入截断共用，计数/格式只此一份。 }
function TruncationMarker(const AOmitted: Integer): string;
begin
  Result := '...[truncated: ' + IntToStr(AOmitted) + ' more bytes]';
end;

procedure TruncateToolResult(var AResult: TToolResult);
var
  Text, Marker: string;
  TotalLines, CutPos, OmittedLines, OmittedBytes: Integer;
begin
  case AResult.BodyKind of
    trbText:
      begin
        Text := AResult.Text;
        { 行数截断 }
        TotalLines := CountLines(Text);
        if TotalLines > MAX_TOOL_OUTPUT_LINES then
        begin
          CutPos := FindLineEnd(Text, MAX_TOOL_OUTPUT_LINES);
          OmittedLines := TotalLines - MAX_TOOL_OUTPUT_LINES;
          Text := Copy(Text, 1, CutPos);
          Text := Text + '...[truncated: ' + IntToStr(OmittedLines) + ' more lines]' + #10;
        end;
        { 字节截断 }
        if Length(Text) > MAX_TOOL_OUTPUT_BYTES then
        begin
          OmittedBytes := Length(Text) - MAX_TOOL_OUTPUT_BYTES;
          Text := Copy(Text, 1, MAX_TOOL_OUTPUT_BYTES);
          Text := Text + #10 + TruncationMarker(OmittedBytes);
        end;
        AResult.Text := Text;
      end;
    trbJson:
      begin
        Text := string(AResult.Output);
        if Length(Text) > MAX_TOOL_OUTPUT_BYTES then
        begin
          OmittedBytes := Length(Text) - MAX_TOOL_OUTPUT_BYTES;
          { JSON 截断后不合法；降级为 trbText }
          AResult.BodyKind := trbText;
          AResult.Text := Copy(Text, 1, MAX_TOOL_OUTPUT_BYTES) +
            #10 + TruncationMarker(OmittedBytes);
          AResult.Output := '';
        end;
      end;
    trbError:
      ;  { 错误信息不截断 }
  end;
end;

{ ── S7: 工具进度流式 ──────────────────────────────────────────────────────── }

procedure EmitToolProgress(const ACtx: TToolContext;
  AKind: TToolProgressKind; const AToolName, AMsg: string;
  APercent: Integer);
var
  P: TToolProgress;
begin
  if not Assigned(ACtx.OnProgress) then
    Exit;
  P.Kind := AKind;
  P.ToolName := AToolName;
  P.Message := AMsg;
  P.Percent := APercent;
  ACtx.OnProgress(P);
end;

function TToolRegistry.FindInvoke(const AName: string): TToolInvoke;
var
  I: Integer;
begin
  for I := 0 to High(FItems) do
    if FItems[I].Name = AName then
      Exit(FItems[I].Invoke);
  Result := nil;
end;

function TToolRegistry.FindSpec(const AName: string; out ASpec: TToolSpec): Boolean;
var
  I: Integer;
begin
  for I := 0 to High(FItems) do
    if FItems[I].Name = AName then
    begin
      ASpec := FItems[I].Spec;
      Exit(True);
    end;
  Result := False;
end;

function TToolRegistry.ListNames: TStringArray;
var
  I: Integer;
begin
  SetLength(Result, Length(FItems));
  for I := 0 to High(FItems) do
    Result[I] := FItems[I].Name;
end;

function TToolRegistry.ListSpecs: TToolSpecArray;
var
  I: Integer;
begin
  SetLength(Result, Length(FItems));
  for I := 0 to High(FItems) do
    Result[I] := FItems[I].Spec;
end;

procedure TToolRegistry.Clear;
begin
  SetLength(FItems, 0);
end;

{ ── S9: 流式输出通道 ────────────────────────────────────────────────────── }

procedure EmitStreamChunk(const ACtx: TToolContext;
  const AItem: TToolStreamItem);
begin
  if not Assigned(ACtx.OnStream) then
    Exit;
  ACtx.OnStream(AItem);
end;

initialization
  GRegObj := TToolRegistry.Create;

finalization
  GRegObj.Free;
  GRegObj := nil;

end.