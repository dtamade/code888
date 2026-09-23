unit code888.protocol;
{**
 * protocol — agent 域模型（D20 旗舰真源）。
 * 纯数据 + 纯函数：构造 / 校验 / 编解码 / 派生。零 IO、零业务过程。
 *
 * JSON 宿主：nextpas.core.json（Parse + Builder）。
 * 域内「JSON 值」用 TOwnedJson（owned 文本）持有——core 的 TJsonValue 是
 * 借用视图，不能安全长期存在 record 里（比误存指针更正确）。
 * 内部分层单向：types → construct → enum/validate/derive → fold → codec。
 * 校验子域（Validate*）与应用子域（Apply*/Finish/Fold/盖章）单向依赖：
 * 应用入口先经 ValidateStreamDelta 门控，不内嵌校验规则。
 * codec 仅实现节内部复用；新增编解码走 CONTRACT §7 新单元。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.json,
  nextpas.core.json.builder,
  nextpas.core.json.types,
  nextpas.core.json.value,
  nextpas.core.text.view,
  nextpas.core.text.conv;

const
  { P0 稳定 Event kind }
  EK_MESSAGE_APPENDED     = 'message_appended';
  EK_TOOL_CALL_UPDATED    = 'tool_call_updated';
  EK_TOOL_RESULT_APPENDED = 'tool_result_appended';
  EK_META_COMPACTED       = 'meta_compacted';
  EK_BUDGET_UPDATED       = 'budget_updated';
  { M8 ②: 预算低余量前置警告（前置 budget_exhausted） }
  EK_BUDGET_WARNING       = 'budget_warning';
  { M8 ③: turn 强制收尾（max_steps / doom_loop） }
  EK_TURN_FINISHED        = 'turn_finished';
  EK_SESSION_STATE        = 'session_state';
  { K92：会话跨根迁移审计（多根模型 docs/plans/multi-root-migration.md） }
  EK_SESSION_MOVED        = 'session_moved';
  { B68：plan 交互式批准审计（仅用户经确认通道批准落盘；headless 自动
    批准与拒绝不记，保证审计 = 人工批准轨） }
  EK_PLAN_APPROVED        = 'plan_approved';
  { B69：plan 交互式拒绝审计（含用户拒因，与批准轨对称；无回调/headless
    路径不记） }
  EK_PLAN_DENIED          = 'plan_denied';
  EK_WORKSPACE_CHANGED    = 'workspace_changed';
  EK_WORKSPACE_OP_FAILED  = 'workspace_op_failed';
  { M8 ①: 输入队列 —— admit / promote 双阶段事件 }
  EK_USER_MESSAGE_QUEUED  = 'user_message_queued';
  EK_USER_MESSAGE_PROMOTED = 'user_message_promoted';
  { Wave 2 刀 5: steer 意图审计（提交时落轨；消息本体经 RecordMessage 落盘） }
  EK_USER_MESSAGE_STEERED = 'user_message_steered';
  { Wave 2 刀 7: 后台任务生命周期（D32：结果回注事件轨，拒内存态结果） }
  EK_JOB_STARTED  = 'job_started';
  EK_JOB_FINISHED = 'job_finished';
  { Wave 2 刀 8: 插话抢占审计（轮次边界重定向 + 批内中断；本体 RecordMessage） }
  EK_USER_MESSAGE_INTERJECTED = 'user_message_interjected';
  { Wave 3 刀 10: 检查点创建/回滚审计（本体 checkpoints 目录 + JSON 索引；
    回滚 marker 供 Load fold，不改写 events.jsonl） }
  EK_CHECKPOINT_CREATED   = 'checkpoint_created';
  EK_CHECKPOINT_ROLLED_BACK = 'checkpoint_rolled_back';
  { K6.2: 记忆召回决策（chunk_ids + reason；沿 D34 可解释模式） }
  EK_MEMORY_RECALLED      = 'memory_recalled';

  JSON_EMPTY_OBJECT = '{}';

type
  { Owned JSON 文本（对象/数组/标量均可）。空串 = 未设置；赋值即引用持有，须经 IsValidOwnedJson 门控。 }
  TOwnedJson = type string;

  TMessageRole = (mrUser, mrAssistant, mrSystem, mrTool);
  TMessagePhase = (mpNone, mpCommentary, mpFinalAnswer);
  TPartKind = (pkText, pkThinking, pkToolUse, pkToolResult, pkImage);
  { K73：多段思考窗口时长列表（逐窗口墙钟 ms；与 part 序列按序配对） }
  TInt64Array = array of Int64;
  TToolStatus = (tsPending, tsExecuting, tsCompleted);
  TToolResultBodyKind = (trbJson, trbText, trbError);
  TErrorStage = (esInferring, esAuthorizing, esExecuting);
  TSideEffect = (seNone, seFilesystem, seProcess, seNetwork, seSessionMeta);
  TPermissionClass = (pcPure, pcRead, pcWrite, pcExec, pcNet, pcMeta);
  { Wave 2 刀 8：取消三态偏好（对照 grok turn.rs；默认 AlwaysStop=现行语义） }
  TTurnCancelPreference = (cpAlwaysStop, cpAlwaysContinue, cpAsk);
  { Wave 3 刀 9：预算化压缩旋钮（对照 opencode compaction；跨面共享词表） }
  TCompactKnobs = record
    TailTurns: Integer;       { 尾部保留轮次（user 消息 delim；<=0=全可压） }
    PreserveRecent: Integer;  { 尾部保留消息数（与轮次取并；<=0=关） }
    PruneToolResults: Boolean;{ 摘要输入剔除 tool 结果体 }
    TokenBudget: Int64;       { 自动压缩触发预算（估算超限即压；<=0=关） }
    AutoCompact: Boolean;     { 总开关（预算>0 时方生效） }
  end;

  { S6: 工具暴露度（对照 codex ToolExposure） }
  TToolExposure = (teDirect, teDeferred, teHidden);

  { S8: 工具能力声明（超越 grok ToolCapabilities） }
  TToolCapabilities = record
    Parallel: Boolean;      { 可并行执行 }
    Idempotent: Boolean;    { 幂等，安全重试 }
    NeedsConfirm: Boolean;  { 执行前需用户确认 }
    Timeout: Integer;       { 超时毫秒；0=默认 }
    Streamable: Boolean;    { 支持进度流式 }
    IsReadOnly: Boolean;    { 只读，不改变外部状态 }
  end;

  TFinishReason = (
    frStop, frLength, frToolCalls, frContentFilter,
    frError, frCancelled, frUnknown
  );
  TStreamDeltaKind = (
    sdkTextDelta, sdkThinkingDelta,
    sdkToolUseStart, sdkToolUseDelta, sdkToolUseEnd,
    sdkMessageEnd, sdkError
  );

  TToolCall = record
    Id: string;
    Name: string;
    Input: TOwnedJson;   { JSON object text; default empty object }
    Status: TToolStatus;
  end;

  TToolResult = record
    Id: string;
    Ok: Boolean;
    BodyKind: TToolResultBodyKind;
    Output: TOwnedJson;  { trbJson }
    Text: string;        { trbText }
    Error: string;       { Ok=false / trbError；须含阶段前缀 }
  end;

  TToolSpec = record
    Name: string;
    Description: string;
    Input: TOwnedJson;   { JSON Schema 对象 }
    Class_: TPermissionClass;
    SideEffect: TSideEffect;
    Exposure: TToolExposure;  { S6: 默认 teDirect }
    Capabilities: TToolCapabilities;  { S8: 默认 DefaultToolCapabilities }
  end;

  TToolSpecArray = array of TToolSpec;

  TPart = record
    Kind: TPartKind;
    Text: string;
    ToolUse: TToolCall;
    ToolResult: TToolResult;
    ImageRef: string;
    DurationMs: Int64;  { K68：思考窗口时长（仅 pkThinking；0=未知——旧存档/无测量） }
  end;

  TBudget = record
    TokensUsed: Int64;
    TokensLimit: Int64;
    ToolsUsed: Int64;
    ToolsLimit: Int64;
  end;

  TMessage = record
    Id: string;
    Role: TMessageRole;
    Parts: array of TPart;
    Budget: TBudget;
    Phase: TMessagePhase;
  end;

  TTokenUsage = record
    InputTokens: Int64;
    OutputTokens: Int64;
    TotalTokens: Int64;
    NonCachedInputTokens: Int64;
    CacheReadInputTokens: Int64;
    CacheWriteInputTokens: Int64;
    ReasoningTokens: Int64;
  end;

  TStreamDelta = record
    Kind: TStreamDeltaKind;
    BlockId: string;
    Text: string;
    ToolId: string;
    ToolName: string;
    ToolIndex: Integer;
    ToolArgsFrag: string;
    ToolInput: TOwnedJson;
    FinishReason: TFinishReason;
    Usage: TTokenUsage;
    HasUsage: Boolean;
    ErrorCode: string;
    ErrorMessage: string;
    Done: Boolean;
  end;

  TEvent = record
    Id: string;
    Ts: string;
    Source: string;
    Kind: string;
    Payload: TOwnedJson;
  end;

  TToolCallArray = array of TToolCall;
  TToolResultArray = array of TToolResult;

{ ── 构造 ─────────────────────────────────────────────────────────────── }

function MakeTextPart(const AText: string): TPart;
function MakeThinkingPart(const AText: string): TPart;
function MakeImagePart(const AImageRef: string): TPart;
function MakeToolUsePart(const ACall: TToolCall): TPart;
function MakeToolResultPart(const ARes: TToolResult): TPart;

function MakeTextMessage(const AId: string; ARole: TMessageRole;
  const AText: string): TMessage;
{ 字符串 role：非法则 False（不猜测为 user） }
function TryMakeTextMessage(const AId, ARole, AText: string;
  out M: TMessage; out Err: string): Boolean;
function MakeMessage(const AId: string; ARole: TMessageRole;
  const AParts: array of TPart): TMessage;
function AppendPart(var M: TMessage; const P: TPart): Integer;

function MakeEvent(const AId, ATs, ASource, AKind: string;
  const APayload: TOwnedJson): TEvent;
function MakeMessageAppendedEvent(const AId, ATs, ASource: string;
  const M: TMessage): TEvent;
function MakeSessionStateEvent(const AId, ATs, ASource, AStateJson: string): TEvent;

function MakeToolCall(const AId, AName: string; const AInput: TOwnedJson;
  AStatus: TToolStatus): TToolCall;
function MakeToolResultOkJson(const AId: string;
  const AOutput: TOwnedJson): TToolResult;
function MakeToolResultOkText(const AId, AText: string): TToolResult;
function MakeToolResultError(const AId: string; AStage: TErrorStage;
  const AMsg: string): TToolResult;
function MakeToolSpec(const AName, ADescription: string;
  const AInputSchema: TOwnedJson; AClass: TPermissionClass;
  ASide: TSideEffect): TToolSpec;
{ S6: 带 Exposure 的 MakeToolSpec 重载 }
function MakeToolSpecEx(const AName, ADescription: string;
  const AInputSchema: TOwnedJson; AClass: TPermissionClass;
  ASide: TSideEffect; AExposure: TToolExposure): TToolSpec;
{ S8: 带 ToolCapabilities 的 MakeToolSpec 重载 }
function MakeToolSpecCap(const AName, ADescription: string;
  const AInputSchema: TOwnedJson; AClass: TPermissionClass;
  ASide: TSideEffect; AExposure: TToolExposure;
  const ACapabilities: TToolCapabilities): TToolSpec;

{ S10: 审批存储——session 级缓存已批准的决策（对照 codex ApprovalStore） }
type
  TApprovalEntry = record
    Key: string;         { <tool_name>:<raw_input_json> }
    Approved: Boolean;
  end;
  TApprovalStore = record
    Entries: array of TApprovalEntry;
  end;

function MakeApprovalKey(const AToolName, AInputJson: string): string;
function ApprovalStoreHas(const Store: TApprovalStore;
  const AKey: string; out AApproved: Boolean): Boolean;
function ApprovalStorePut(var Store: TApprovalStore;
  const AKey: string; AApproved: Boolean): Boolean;
function EmptyApprovalStore: TApprovalStore;

{ S10: 审批回调——由上层提供，返回用户决策；B69 拒因通道：拒绝附理由
  时经 AFeedback 回传（''=无理由；批准/静默实现恒置 ''） }
type
  TConfirmCallback = function(const AToolName, AReason: string;
    out AApproved: Boolean; out AFeedback: string): Boolean;

function EmptyUsage: TTokenUsage;
function EmptyBudget: TBudget;
function EmptyOwnedJsonObject: TOwnedJson;
function IsValidOwnedJson(const S: TOwnedJson): Boolean;
function ValidateOwnedJson(const S: TOwnedJson; out Err: string): Boolean;

{ ── 名称 / 枚举 ──────────────────────────────────────────────────────── }

function PartKindToStr(K: TPartKind): string;
function TryStrToPartKind(const S: string; out K: TPartKind): Boolean;
function PartKindName(const K: TPartKind): string; { 别名：新代码用 PartKindToStr }

function RoleToStr(R: TMessageRole): string;
function TryStrToRole(const S: string; out R: TMessageRole): Boolean;

function PhaseToStr(P: TMessagePhase): string;
function TryStrToPhase(const S: string; out P: TMessagePhase): Boolean;

function StreamDeltaKindToStr(K: TStreamDeltaKind): string;
function TryStrToStreamDeltaKind(const S: string;
  out K: TStreamDeltaKind): Boolean;

function FinishReasonToStr(R: TFinishReason): string;
function TryStrToFinishReason(const S: string; out R: TFinishReason): Boolean;

function ToolStatusToStr(S: TToolStatus): string;
function TryStrToToolStatus(const S: string; out St: TToolStatus): Boolean;

function PermissionClassToStr(C: TPermissionClass): string;
function TryStrToPermissionClass(const S: string;
  out C: TPermissionClass): Boolean;

function ToolResultBodyKindToStr(K: TToolResultBodyKind): string;
function TryStrToToolResultBodyKind(const S: string;
  out K: TToolResultBodyKind): Boolean;

function SideEffectToStr(S: TSideEffect): string;
function TryStrToSideEffect(const S: string; out Se: TSideEffect): Boolean;

{ S6: ToolExposure 编解码 }
function ToolExposureToStr(E: TToolExposure): string;
function TryStrToToolExposure(const S: string; out E: TToolExposure): Boolean;

{ S8: ToolCapabilities 编解码（JSON 对象） }
function ToolCapabilitiesToJSON(const C: TToolCapabilities): string;
function TryToolCapabilitiesFromJSON(const Json: string;
  out C: TToolCapabilities): Boolean;
function DefaultToolCapabilities: TToolCapabilities;

{ Wave 3 刀 9：压缩旋钮默认 }
function DefaultCompactKnobs: TCompactKnobs;

function ErrorStagePrefix(Stage: TErrorStage): string;
function ErrorHasStagePrefix(const Err: string): Boolean;

{ ── 校验 ─────────────────────────────────────────────────────────────── }

function ValidatePart(const P: TPart; out Err: string): Boolean;
function ValidateMessage(const M: TMessage; out Err: string): Boolean;
function ValidateEvent(const E: TEvent; out Err: string): Boolean;
function ValidateToolCall(const C: TToolCall; out Err: string): Boolean;
function ValidateToolResult(const R: TToolResult; out Err: string): Boolean;
function ValidateToolSpec(const S: TToolSpec; out Err: string): Boolean;
function ValidateStreamDelta(const D: TStreamDelta; out Err: string): Boolean;
{ 软检：False 仅告警，不拒载消息路径。 }
function ValidateUsageSoft(const U: TTokenUsage; out Warn: string): Boolean;

{ ── 派生 ─────────────────────────────────────────────────────────────── }

function CollectToolUses(const M: TMessage): TToolCallArray;
function CollectToolResults(const M: TMessage): TToolResultArray;
function PermissionClassAllowsParallel(C: TPermissionClass): Boolean;
function VisibleOutputTokens(const U: TTokenUsage): Int64;
function IsStableEventKind(const Kind: string): Boolean;

{ ── 流式折叠（ARCH §5 · 正式 API，runtime/mock 共用） ───────────────── }
{
  消费 StreamDelta 序列，组装 assistant Message。
  这是域层纯函数，不是 runtime 状态机；无 IO。
  Fake provider / 门测 / runtime 必须走同一条路径（禁止测试内重实现）。
}
type
  { 累加器：只经 Init/Apply/Finish 操作，不直写字段。 }
  TAssistantBuild = record
    TextAcc: string;
    ThinkAcc: string;
    { 分段累积：delta 只追加分段，Flush 时一次定长拼接（O(total)） }
    TextSegs: array of string;
    TextSegCount: Integer;
    TextTotal: Integer;
    ThinkSegs: array of string;
    ThinkSegCount: Integer;
    ThinkTotal: Integer;
    ToolParts: array of TPart;
    ToolPartCount: Integer; { 有效前缀长；Length = 容量（倍增） }
    { 单 open 镜像（兼容旧读法）；并行 tool 以 OpenTools[] 为准 }
    OpenTool: TToolCall;
    HasOpenTool: Boolean;
    { 多 index 并行 tool_use（OpenAI tool_calls[] 交错 start） }
    OpenTools: array of TToolCall;
    OpenToolCount: Integer; { 有效前缀长；Length = 容量（倍增） }
    FinishReason: TFinishReason;
    Usage: TTokenUsage;
    HasUsage: Boolean;
    Done: Boolean;
    Failed: Boolean;
    ErrorCode: string;
    ErrorMessage: string;
  end;

function InitAssistantBuild: TAssistantBuild;
function ApplyStreamDelta(var B: TAssistantBuild; const D: TStreamDelta;
  out Err: string): Boolean;
function FinishAssistantMessage(const B: TAssistantBuild; const AId: string;
  out M: TMessage; out Err: string): Boolean;
{ K73：多段思考窗口时长列表（逐窗口墙钟 ms；与 part 序列按序配对） }
function FoldStreamDeltas(const Deltas: array of TStreamDelta;
  const AId: string; out M: TMessage; out Err: string;
  AThinkMs: Int64 = 0): Boolean; overload;
{ K73：多段盖章——第 k 个 pkThinking part 盖 AThinkMsList[k]（>0 才盖；
  列表短于 part 数 = 余下不盖，向后兼容旧存档/单值调用） }
function FoldStreamDeltas(const Deltas: array of TStreamDelta;
  const AId: string; out M: TMessage; out Err: string;
  const AThinkMsList: TInt64Array): Boolean; overload;
{ K71：头后流中断判定——deltas 含 transport_error 类 sdkError 即判
  中断（K69 双泵 SynthError 收束的下游指纹）。runtime 整轮重试以此
  为唯一判定源：确定性错误（protocol_malformed 等）绝不重试。
  K82 反哺：同构原语已下沉 core StreamHasError（枚举错误码域）；
  本域为字符串指纹域（存档兼容），保持本地不换用 }
function StreamDeltasTransportBroken(
  const ADeltas: array of TStreamDelta): Boolean;

{ ── 编解码（经 core.json） ───────────────────────────────────────────── }

function MessageToJSON(const M: TMessage): string;
function TryMessageFromJSON(const Json: string; out M: TMessage;
  out Err: string): Boolean;

function PartToJSON(const P: TPart): string;
function TryPartFromJSON(const Json: string; out P: TPart;
  out Err: string): Boolean;

function EventToJSON(const E: TEvent): string;
function TryEventFromJSON(const Json: string; out E: TEvent;
  out Err: string): Boolean;

function StreamDeltaToJSON(const D: TStreamDelta): string;
function TryStreamDeltaFromJSON(const Json: string; out D: TStreamDelta;
  out Err: string): Boolean;

function ToolSpecToJSON(const S: TToolSpec): string;
function TryToolSpecFromJSON(const Json: string; out S: TToolSpec;
  out Err: string): Boolean;

function ToolCallToJSON(const C: TToolCall): string;
function ToolResultToJSON(const R: TToolResult): string;

implementation

{ ── helpers ──────────────────────────────────────────────────────────── }

function EmptyOwnedJsonObject: TOwnedJson;
begin
  Result := JSON_EMPTY_OBJECT;
end;

function EmptyUsage: TTokenUsage;
begin
  Result.InputTokens := 0;
  Result.OutputTokens := 0;
  Result.TotalTokens := 0;
  Result.NonCachedInputTokens := 0;
  Result.CacheReadInputTokens := 0;
  Result.CacheWriteInputTokens := 0;
  Result.ReasoningTokens := 0;
end;

function EmptyBudget: TBudget;
begin
  Result.TokensUsed := 0;
  Result.TokensLimit := 0;
  Result.ToolsUsed := 0;
  Result.ToolsLimit := 0;
end;

function DefaultToolCapabilities: TToolCapabilities;
begin
  Result.Parallel := False;
  Result.Idempotent := False;
  Result.NeedsConfirm := False;
  Result.Timeout := 0;
  Result.Streamable := False;
  Result.IsReadOnly := False;
end;

{ Wave 3 刀 9：压缩旋钮默认（尾 5 轮 + 近 10 条 + 剪枝开；预算关=零行为变化） }
function DefaultCompactKnobs: TCompactKnobs;
begin
  Result.TailTurns := 5;
  Result.PreserveRecent := 10;
  Result.PruneToolResults := True;
  Result.TokenBudget := 0;
  Result.AutoCompact := True;
end;

{ S10: 审批存储 }

function MakeApprovalKey(const AToolName, AInputJson: string): string;
begin
  Result := AToolName + ':' + AInputJson;
end;

function EmptyApprovalStore: TApprovalStore;
begin
  Result := Default(TApprovalStore);
end;

function ApprovalStoreHas(const Store: TApprovalStore;
  const AKey: string; out AApproved: Boolean): Boolean;
var
  I: Integer;
begin
  for I := 0 to High(Store.Entries) do
    if Store.Entries[I].Key = AKey then
    begin
      AApproved := Store.Entries[I].Approved;
      Exit(True);
    end;
  Result := False;
end;

function ApprovalStorePut(var Store: TApprovalStore;
  const AKey: string; AApproved: Boolean): Boolean;
var
  I, N: Integer;
begin
  for I := 0 to High(Store.Entries) do
    if Store.Entries[I].Key = AKey then
    begin
      Store.Entries[I].Approved := AApproved;
      Exit(True);
    end;
  N := Length(Store.Entries);
  SetLength(Store.Entries, N + 1);
  Store.Entries[N].Key := AKey;
  Store.Entries[N].Approved := AApproved;
  Result := True;
end;

procedure ClearToolCall(var C: TToolCall);
begin
  C.Id := '';
  C.Name := '';
  C.Input := '';
  C.Status := tsPending;
end;

procedure ClearToolResult(var R: TToolResult);
begin
  R.Id := '';
  R.Ok := False;
  R.BodyKind := trbJson;
  R.Output := '';
  R.Text := '';
  R.Error := '';
end;

procedure ClearPartPayload(var P: TPart);
begin
  P.Text := '';
  ClearToolCall(P.ToolUse);
  ClearToolResult(P.ToolResult);
  P.ImageRef := '';
  P.DurationMs := 0;
end;

function JsonObjOrEmpty(const S: TOwnedJson): TOwnedJson;
begin
  if S = '' then
    Result := JSON_EMPTY_OBJECT
  else
    Result := S;
end;

function ViewToStr(const V: TStringView): string;
begin
  Result := V.ToString;
end;

function RawOrEmptyObject(const Raw: TOwnedJson): string;
begin
  if Raw = '' then
    Result := JSON_EMPTY_OBJECT
  else
    Result := string(Raw);
end;

{ ── 构造 ─────────────────────────────────────────────────────────────── }

function MakeTextPart(const AText: string): TPart;
begin
  Result := Default(TPart);
  ClearPartPayload(Result);
  Result.Kind := pkText;
  Result.Text := AText;
end;

function MakeThinkingPart(const AText: string): TPart;
begin
  Result := Default(TPart);
  ClearPartPayload(Result);
  Result.Kind := pkThinking;
  Result.Text := AText;
end;

function MakeImagePart(const AImageRef: string): TPart;
begin
  Result := Default(TPart);
  ClearPartPayload(Result);
  Result.Kind := pkImage;
  Result.ImageRef := AImageRef;
end;

function MakeToolUsePart(const ACall: TToolCall): TPart;
begin
  Result := Default(TPart);
  ClearPartPayload(Result);
  Result.Kind := pkToolUse;
  Result.ToolUse := ACall;
  if Result.ToolUse.Input = '' then
    Result.ToolUse.Input := JSON_EMPTY_OBJECT;
end;

function MakeToolResultPart(const ARes: TToolResult): TPart;
begin
  Result := Default(TPart);
  ClearPartPayload(Result);
  Result.Kind := pkToolResult;
  Result.ToolResult := ARes;
end;

function MakeTextMessage(const AId: string; ARole: TMessageRole;
  const AText: string): TMessage;
begin
  Result.Id := AId;
  Result.Role := ARole;
  Result.Phase := mpNone;
  Result.Budget := EmptyBudget;
  SetLength(Result.Parts, 1);
  Result.Parts[0] := MakeTextPart(AText);
end;

function TryMakeTextMessage(const AId, ARole, AText: string;
  out M: TMessage; out Err: string): Boolean;
var
  R: TMessageRole;
begin
  if not TryStrToRole(ARole, R) then
  begin
    M.Id := '';
    M.Role := mrUser;
    SetLength(M.Parts, 0);
    M.Budget := EmptyBudget;
    M.Phase := mpNone;
    Err := 'unknown role: ' + ARole;
    Exit(False);
  end;
  M := MakeTextMessage(AId, R, AText);
  Err := '';
  Result := True;
end;

function MakeMessage(const AId: string; ARole: TMessageRole;
  const AParts: array of TPart): TMessage;
var
  I: Integer;
begin
  Result.Id := AId;
  Result.Role := ARole;
  Result.Phase := mpNone;
  Result.Budget := EmptyBudget;
  SetLength(Result.Parts, Length(AParts));
  for I := 0 to High(AParts) do
    Result.Parts[I] := AParts[I];
end;

function AppendPart(var M: TMessage; const P: TPart): Integer;
var
  N: Integer;
begin
  N := Length(M.Parts);
  SetLength(M.Parts, N + 1);
  M.Parts[N] := P;
  Result := N;
end;

function MakeEvent(const AId, ATs, ASource, AKind: string;
  const APayload: TOwnedJson): TEvent;
begin
  Result.Id := AId;
  Result.Ts := ATs;
  Result.Source := ASource;
  Result.Kind := AKind;
  Result.Payload := APayload;
end;

function IsValidOwnedJson(const S: TOwnedJson): Boolean;
var
  Doc: IJsonDocument;
begin
  if string(S) = '' then
    Exit(True); { empty = unset }
  Doc := JsonParse(string(S));
  Result := not Doc.HasError;
end;

function ValidateOwnedJson(const S: TOwnedJson; out Err: string): Boolean;
begin
  if IsValidOwnedJson(S) then
  begin
    Err := '';
    Exit(True);
  end;
  Err := 'invalid owned JSON text';
  Result := False;
end;

function MakeToolCall(const AId, AName: string; const AInput: TOwnedJson;
  AStatus: TToolStatus): TToolCall;
begin
  Result.Id := AId;
  Result.Name := AName;
  Result.Input := JsonObjOrEmpty(AInput);
  Result.Status := AStatus;
end;

function MakeToolResultOkJson(const AId: string;
  const AOutput: TOwnedJson): TToolResult;
begin
  Result.Id := AId;
  Result.Ok := True;
  Result.BodyKind := trbJson;
  Result.Output := JsonObjOrEmpty(AOutput);
  Result.Text := '';
  Result.Error := '';
end;

function MakeToolResultOkText(const AId, AText: string): TToolResult;
begin
  Result.Id := AId;
  Result.Ok := True;
  Result.BodyKind := trbText;
  Result.Output := '';
  Result.Text := AText;
  Result.Error := '';
end;

function MakeToolResultError(const AId: string; AStage: TErrorStage;
  const AMsg: string): TToolResult;
begin
  Result.Id := AId;
  Result.Ok := False;
  Result.BodyKind := trbError;
  Result.Output := '';
  Result.Text := '';
  Result.Error := ErrorStagePrefix(AStage) + ' ' + AMsg;
end;

function MakeToolSpec(const AName, ADescription: string;
  const AInputSchema: TOwnedJson; AClass: TPermissionClass;
  ASide: TSideEffect): TToolSpec;
begin
  Result.Name := AName;
  Result.Description := ADescription;
  Result.Input := JsonObjOrEmpty(AInputSchema);
  Result.Class_ := AClass;
  Result.SideEffect := ASide;
  Result.Exposure := teDirect;  { S6: 默认直接暴露 }
  Result.Capabilities := DefaultToolCapabilities;  { S8: 默认能力 }
end;

function MakeToolSpecEx(const AName, ADescription: string;
  const AInputSchema: TOwnedJson; AClass: TPermissionClass;
  ASide: TSideEffect; AExposure: TToolExposure): TToolSpec;
begin
  Result := MakeToolSpec(AName, ADescription, AInputSchema, AClass, ASide);
  Result.Exposure := AExposure;
end;

function MakeToolSpecCap(const AName, ADescription: string;
  const AInputSchema: TOwnedJson; AClass: TPermissionClass;
  ASide: TSideEffect; AExposure: TToolExposure;
  const ACapabilities: TToolCapabilities): TToolSpec;
begin
  Result := MakeToolSpecEx(AName, ADescription, AInputSchema, AClass, ASide, AExposure);
  Result.Capabilities := ACapabilities;
end;

{ ── 枚举编解码 ───────────────────────────────────────────────────────── }

function PartKindToStr(K: TPartKind): string;
begin
  case K of
    pkText: Result := 'text';
    pkThinking: Result := 'thinking';
    pkToolUse: Result := 'tool_use';
    pkToolResult: Result := 'tool_result';
    pkImage: Result := 'image';
  end;
end;

function PartKindName(const K: TPartKind): string;
begin
  Result := PartKindToStr(K);
end;

function TryStrToPartKind(const S: string; out K: TPartKind): Boolean;
begin
  Result := True;
  if S = 'text' then K := pkText
  else if S = 'thinking' then K := pkThinking
  else if S = 'tool_use' then K := pkToolUse
  else if S = 'tool_result' then K := pkToolResult
  else if S = 'image' then K := pkImage
  else
  begin
    K := pkText;
    Result := False;
  end;
end;

function RoleToStr(R: TMessageRole): string;
begin
  case R of
    mrUser: Result := 'user';
    mrAssistant: Result := 'assistant';
    mrSystem: Result := 'system';
    mrTool: Result := 'tool';
  end;
end;

function TryStrToRole(const S: string; out R: TMessageRole): Boolean;
begin
  Result := True;
  if S = 'user' then R := mrUser
  else if S = 'assistant' then R := mrAssistant
  else if S = 'system' then R := mrSystem
  else if S = 'tool' then R := mrTool
  else
  begin
    R := mrUser;
    Result := False;
  end;
end;

function PhaseToStr(P: TMessagePhase): string;
begin
  case P of
    mpCommentary: Result := 'commentary';
    mpFinalAnswer: Result := 'final_answer';
  else
    Result := '';
  end;
end;

function TryStrToPhase(const S: string; out P: TMessagePhase): Boolean;
begin
  Result := True;
  if (S = '') or (S = 'none') then P := mpNone
  else if S = 'commentary' then P := mpCommentary
  else if S = 'final_answer' then P := mpFinalAnswer
  else
  begin
    P := mpNone;
    Result := False;
  end;
end;

function StreamDeltaKindToStr(K: TStreamDeltaKind): string;
begin
  case K of
    sdkTextDelta: Result := 'text_delta';
    sdkThinkingDelta: Result := 'thinking_delta';
    sdkToolUseStart: Result := 'tool_use_start';
    sdkToolUseDelta: Result := 'tool_use_delta';
    sdkToolUseEnd: Result := 'tool_use_end';
    sdkMessageEnd: Result := 'message_end';
    sdkError: Result := 'error';
  end;
end;

function TryStrToStreamDeltaKind(const S: string;
  out K: TStreamDeltaKind): Boolean;
begin
  Result := True;
  if S = 'text_delta' then K := sdkTextDelta
  else if S = 'thinking_delta' then K := sdkThinkingDelta
  else if S = 'tool_use_start' then K := sdkToolUseStart
  else if S = 'tool_use_delta' then K := sdkToolUseDelta
  else if S = 'tool_use_end' then K := sdkToolUseEnd
  else if S = 'message_end' then K := sdkMessageEnd
  else if S = 'error' then K := sdkError
  else
  begin
    K := sdkTextDelta;
    Result := False;
  end;
end;

function FinishReasonToStr(R: TFinishReason): string;
begin
  case R of
    frStop: Result := 'stop';
    frLength: Result := 'length';
    frToolCalls: Result := 'tool_calls';
    frContentFilter: Result := 'content_filter';
    frError: Result := 'error';
    frCancelled: Result := 'cancelled';
    frUnknown: Result := 'unknown';
  end;
end;

function TryStrToFinishReason(const S: string; out R: TFinishReason): Boolean;
begin
  Result := True;
  if S = 'stop' then R := frStop
  else if S = 'length' then R := frLength
  else if S = 'tool_calls' then R := frToolCalls
  else if S = 'content_filter' then R := frContentFilter
  else if S = 'error' then R := frError
  else if S = 'cancelled' then R := frCancelled
  else if S = 'unknown' then R := frUnknown
  else
  begin
    R := frUnknown;
    Result := False;
  end;
end;

function ToolStatusToStr(S: TToolStatus): string;
begin
  case S of
    tsPending: Result := 'pending';
    tsExecuting: Result := 'executing';
    tsCompleted: Result := 'completed';
  end;
end;

function TryStrToToolStatus(const S: string; out St: TToolStatus): Boolean;
begin
  Result := True;
  if S = 'pending' then St := tsPending
  else if S = 'executing' then St := tsExecuting
  else if S = 'completed' then St := tsCompleted
  else
  begin
    St := tsPending;
    Result := False;
  end;
end;

function PermissionClassToStr(C: TPermissionClass): string;
begin
  case C of
    pcPure: Result := 'pure';
    pcRead: Result := 'read';
    pcWrite: Result := 'write';
    pcExec: Result := 'exec';
    pcNet: Result := 'net';
    pcMeta: Result := 'meta';
  end;
end;

function TryStrToPermissionClass(const S: string;
  out C: TPermissionClass): Boolean;
begin
  Result := True;
  if S = 'pure' then C := pcPure
  else if S = 'read' then C := pcRead
  else if S = 'write' then C := pcWrite
  else if S = 'exec' then C := pcExec
  else if S = 'net' then C := pcNet
  else if S = 'meta' then C := pcMeta
  else
  begin
    C := pcPure;
    Result := False;
  end;
end;

function ToolResultBodyKindToStr(K: TToolResultBodyKind): string;
begin
  case K of
    trbJson: Result := 'json';
    trbText: Result := 'text';
    trbError: Result := 'error';
  end;
end;

function TryStrToToolResultBodyKind(const S: string;
  out K: TToolResultBodyKind): Boolean;
begin
  Result := True;
  if S = 'json' then K := trbJson
  else if S = 'text' then K := trbText
  else if S = 'error' then K := trbError
  else
  begin
    K := trbJson;
    Result := False;
  end;
end;

function SideEffectToStr(S: TSideEffect): string;
begin
  case S of
    seNone: Result := 'none';
    seFilesystem: Result := 'filesystem';
    seProcess: Result := 'process';
    seNetwork: Result := 'network';
    seSessionMeta: Result := 'session_meta';
  end;
end;

function TryStrToSideEffect(const S: string; out Se: TSideEffect): Boolean;
begin
  Result := True;
  if S = 'none' then Se := seNone
  else if S = 'filesystem' then Se := seFilesystem
  else if S = 'process' then Se := seProcess
  else if S = 'network' then Se := seNetwork
  else if S = 'session_meta' then Se := seSessionMeta
  else
  begin
    Se := seNone;
    Result := False;
  end;
end;

function ToolExposureToStr(E: TToolExposure): string;
begin
  case E of
    teDirect: Result := 'direct';
    teDeferred: Result := 'deferred';
    teHidden: Result := 'hidden';
  end;
end;

function TryStrToToolExposure(const S: string; out E: TToolExposure): Boolean;
begin
  Result := True;
  if S = 'direct' then E := teDirect
  else if S = 'deferred' then E := teDeferred
  else if S = 'hidden' then E := teHidden
  else
  begin
    E := teDirect;
    Result := False;
  end;
end;

function ErrorStagePrefix(Stage: TErrorStage): string;
begin
  case Stage of
    esInferring: Result := '[Inferring]';
    esAuthorizing: Result := '[Authorizing]';
    esExecuting: Result := '[Executing]';
  end;
end;

function ErrorHasStagePrefix(const Err: string): Boolean;
begin
  Result :=
    (Pos('[Inferring]', Err) = 1) or
    (Pos('[Authorizing]', Err) = 1) or
    (Pos('[Executing]', Err) = 1);
end;

{ ── S8: ToolCapabilities 编解码 ────────────────────────────────────────── }

function ToolCapabilitiesToJSON(const C: TToolCapabilities): string;
var
  B: IJsonBuilder;
begin
  B := JsonBuilder(128);
  B.BeginObject;
  B.Key('parallel'); B.Bool(C.Parallel);
  B.Key('idempotent'); B.Bool(C.Idempotent);
  B.Key('needs_confirm'); B.Bool(C.NeedsConfirm);
  B.Key('timeout'); B.Int(C.Timeout);
  B.Key('streamable'); B.Bool(C.Streamable);
  B.Key('is_read_only'); B.Bool(C.IsReadOnly);
  B.EndObject;
  Result := B.ToString;
end;

function TryToolCapabilitiesFromJSON(const Json: string;
  out C: TToolCapabilities): Boolean;
var
  Doc: IJsonDocument;
  V, F: TJsonValue;
begin
  C := DefaultToolCapabilities;
  Doc := JsonParse(Json);
  if Doc.HasError or not Doc.Root.IsObject then
    Exit(False);
  V := Doc.Root;

  F := V.ObjectGet('parallel');
  if F.IsValid and F.IsBool then C.Parallel := F.AsBool;
  F := V.ObjectGet('idempotent');
  if F.IsValid and F.IsBool then C.Idempotent := F.AsBool;
  F := V.ObjectGet('needs_confirm');
  if F.IsValid and F.IsBool then C.NeedsConfirm := F.AsBool;
  F := V.ObjectGet('timeout');
  if F.IsValid and (F.Kind in [jnkInt]) then C.Timeout := F.AsInt;
  F := V.ObjectGet('streamable');
  if F.IsValid and F.IsBool then C.Streamable := F.AsBool;
  F := V.ObjectGet('is_read_only');
  if F.IsValid and F.IsBool then C.IsReadOnly := F.AsBool;

  Result := True;
end;

{ ── 校验 ─────────────────────────────────────────────────────────────── }

function ValidateToolCall(const C: TToolCall; out Err: string): Boolean;
begin
  if C.Id = '' then
  begin
    Err := 'ToolCall.Id empty';
    Exit(False);
  end;
  if C.Name = '' then
  begin
    Err := 'ToolCall.Name empty';
    Exit(False);
  end;
  if (C.Input <> '') and (not IsValidOwnedJson(C.Input)) then
  begin
    Err := 'ToolCall.Input invalid JSON';
    Exit(False);
  end;
  Err := '';
  Result := True;
end;

function ValidateToolResult(const R: TToolResult; out Err: string): Boolean;
begin
  if R.Id = '' then
  begin
    Err := 'ToolResult.Id empty';
    Exit(False);
  end;
  if not R.Ok then
  begin
    if R.Error = '' then
    begin
      Err := 'ToolResult.Error empty when Ok=false';
      Exit(False);
    end;
    if not ErrorHasStagePrefix(R.Error) then
    begin
      Err := 'ToolResult.Error missing stage prefix';
      Exit(False);
    end;
  end;
  Err := '';
  Result := True;
end;

function ValidateToolSpec(const S: TToolSpec; out Err: string): Boolean;
begin
  if S.Name = '' then
  begin
    Err := 'ToolSpec.Name empty';
    Exit(False);
  end;
  if (S.Input <> '') and (not IsValidOwnedJson(S.Input)) then
  begin
    Err := 'ToolSpec.Input invalid JSON schema text';
    Exit(False);
  end;
  Err := '';
  Result := True;
end;

function ValidatePart(const P: TPart; out Err: string): Boolean;
begin
  case P.Kind of
    pkText, pkThinking:
      begin
        if P.ImageRef <> '' then
        begin
          Err := 'text/thinking Part must not carry ImageRef';
          Exit(False);
        end;
        if (P.ToolUse.Id <> '') or (P.ToolUse.Name <> '') then
        begin
          Err := 'text/thinking Part must not carry ToolUse';
          Exit(False);
        end;
        if P.ToolResult.Id <> '' then
        begin
          Err := 'text/thinking Part must not carry ToolResult';
          Exit(False);
        end;
      end;
    pkImage:
      begin
        if P.ImageRef = '' then
        begin
          Err := 'image Part requires ImageRef';
          Exit(False);
        end;
      end;
    pkToolUse:
      begin
        if not ValidateToolCall(P.ToolUse, Err) then
          Exit(False);
      end;
    pkToolResult:
      begin
        if not ValidateToolResult(P.ToolResult, Err) then
          Exit(False);
      end;
  end;
  Err := '';
  Result := True;
end;

function ValidateMessage(const M: TMessage; out Err: string): Boolean;
var
  I: Integer;
begin
  if M.Id = '' then
  begin
    Err := 'Message.Id empty';
    Exit(False);
  end;
  for I := 0 to High(M.Parts) do
    if not ValidatePart(M.Parts[I], Err) then
    begin
      Err := 'Part[' + IntToStr(I) + ']: ' + Err;
      Exit(False);
    end;
  Err := '';
  Result := True;
end;

function ValidateEvent(const E: TEvent; out Err: string): Boolean;
begin
  if E.Id = '' then
  begin
    Err := 'Event.Id empty';
    Exit(False);
  end;
  if E.Ts = '' then
  begin
    Err := 'Event.Ts empty';
    Exit(False);
  end;
  if E.Source = '' then
  begin
    Err := 'Event.Source empty';
    Exit(False);
  end;
  if E.Kind = '' then
  begin
    Err := 'Event.Kind empty';
    Exit(False);
  end;
  Err := '';
  Result := True;
end;

function ValidateStreamDelta(const D: TStreamDelta; out Err: string): Boolean;
begin
  Err := '';
  Result := True;
  case D.Kind of
    sdkToolUseStart:
      if (D.ToolId = '') and (D.ToolName = '') then
      begin
        Err := 'tool_use_start needs ToolId or ToolName';
        Exit(False);
      end;
    sdkToolUseEnd:
      if D.ToolId = '' then
      begin
        Err := 'tool_use_end needs ToolId';
        Exit(False);
      end;
    sdkError:
      if (D.ErrorMessage = '') and (D.ErrorCode = '') then
      begin
        Err := 'error delta needs ErrorCode or ErrorMessage';
        Exit(False);
      end;
    sdkTextDelta, sdkThinkingDelta, sdkToolUseDelta, sdkMessageEnd:
      ; { no extra required fields }
  end;
end;

function ValidateUsageSoft(const U: TTokenUsage; out Warn: string): Boolean;
var
  Sum: Int64;
begin
  Warn := '';
  Result := True;
  if U.ReasoningTokens > U.OutputTokens then
  begin
    Warn := 'ReasoningTokens > OutputTokens';
    Result := False;
  end;
  if (U.NonCachedInputTokens <> 0) or (U.CacheReadInputTokens <> 0) or
     (U.CacheWriteInputTokens <> 0) then
  begin
    Sum := U.NonCachedInputTokens + U.CacheReadInputTokens +
      U.CacheWriteInputTokens;
    if (U.InputTokens <> 0) and (Sum <> U.InputTokens) then
    begin
      if Warn <> '' then
        Warn := Warn + '; ';
      Warn := Warn + 'input breakdown sum != InputTokens';
      Result := False;
    end;
  end;
  if (U.InputTokens < 0) or (U.OutputTokens < 0) or (U.TotalTokens < 0) or
     (U.ReasoningTokens < 0) then
  begin
    if Warn <> '' then
      Warn := Warn + '; ';
    Warn := Warn + 'negative token count';
    Result := False;
  end;
  if (U.TotalTokens <> 0) and
     (U.TotalTokens <> U.InputTokens + U.OutputTokens) then
  begin
    if Warn <> '' then
      Warn := Warn + '; ';
    Warn := Warn + 'total != input+output';
    Result := False;
  end;
end;

{ ── 派生 ─────────────────────────────────────────────────────────────── }

function CollectToolUses(const M: TMessage): TToolCallArray;
var
  I, N: Integer;
begin
  Result := nil;
  N := 0;
  for I := 0 to High(M.Parts) do
    if M.Parts[I].Kind = pkToolUse then
      Inc(N);
  SetLength(Result, N);
  N := 0;
  for I := 0 to High(M.Parts) do
    if M.Parts[I].Kind = pkToolUse then
    begin
      Result[N] := M.Parts[I].ToolUse;
      Inc(N);
    end;
end;

function CollectToolResults(const M: TMessage): TToolResultArray;
var
  I, N: Integer;
begin
  Result := nil;
  N := 0;
  for I := 0 to High(M.Parts) do
    if M.Parts[I].Kind = pkToolResult then
      Inc(N);
  SetLength(Result, N);
  N := 0;
  for I := 0 to High(M.Parts) do
    if M.Parts[I].Kind = pkToolResult then
    begin
      Result[N] := M.Parts[I].ToolResult;
      Inc(N);
    end;
end;

function PermissionClassAllowsParallel(C: TPermissionClass): Boolean;
begin
  Result := C in [pcPure, pcRead];
end;

function VisibleOutputTokens(const U: TTokenUsage): Int64;
begin
  Result := U.OutputTokens - U.ReasoningTokens;
  if Result < 0 then
    Result := 0;
end;

function IsStableEventKind(const Kind: string): Boolean;
begin
  Result :=
    (Kind = EK_MESSAGE_APPENDED) or
    (Kind = EK_TOOL_CALL_UPDATED) or
    (Kind = EK_TOOL_RESULT_APPENDED) or
    (Kind = EK_META_COMPACTED) or
    (Kind = EK_BUDGET_UPDATED) or
    (Kind = EK_BUDGET_WARNING) or
    (Kind = EK_TURN_FINISHED) or
    (Kind = EK_SESSION_STATE) or
    (Kind = EK_SESSION_MOVED) or
    (Kind = EK_WORKSPACE_CHANGED) or
    (Kind = EK_WORKSPACE_OP_FAILED) or
    (Kind = EK_USER_MESSAGE_QUEUED) or
    (Kind = EK_USER_MESSAGE_PROMOTED) or
    (Kind = EK_USER_MESSAGE_STEERED) or
    (Kind = EK_JOB_STARTED) or
    (Kind = EK_JOB_FINISHED) or
    (Kind = EK_USER_MESSAGE_INTERJECTED) or
    (Kind = EK_CHECKPOINT_CREATED) or
    (Kind = EK_CHECKPOINT_ROLLED_BACK) or
    (Kind = EK_MEMORY_RECALLED) or
    (Kind = EK_PLAN_APPROVED) or
    (Kind = EK_PLAN_DENIED);
end;


{ ── 流式折叠 ─────────────────────────────────────────────────────────── }

{ 容量倍增：均摊 O(1) 追加；零拷贝证据=复用已有容量，仅耗尽时 doubling }
function BuildNextCap(AOldCap, ANeed: Integer): Integer;
begin
  Result := AOldCap * 2;
  if Result < 4 then
    Result := 4;
  if Result < ANeed then
    Result := ANeed;
end;

procedure EnsureTextSegCap(var B: TAssistantBuild; ANeed: Integer);
begin
  if Length(B.TextSegs) < ANeed then
    SetLength(B.TextSegs, BuildNextCap(Length(B.TextSegs), ANeed));
end;

procedure EnsureThinkSegCap(var B: TAssistantBuild; ANeed: Integer);
begin
  if Length(B.ThinkSegs) < ANeed then
    SetLength(B.ThinkSegs, BuildNextCap(Length(B.ThinkSegs), ANeed));
end;

procedure EnsurePartCap(var B: TAssistantBuild; ANeed: Integer);
begin
  if Length(B.ToolParts) < ANeed then
    SetLength(B.ToolParts, BuildNextCap(Length(B.ToolParts), ANeed));
end;

procedure EnsureOpenCap(var B: TAssistantBuild; ANeed: Integer);
begin
  if Length(B.OpenTools) < ANeed then
    SetLength(B.OpenTools, BuildNextCap(Length(B.OpenTools), ANeed));
end;

{ 分段追加：delta 文本只存引用，不做全串拷贝 }
procedure AppendTextSeg(var B: TAssistantBuild; const S: string);
begin
  if S = '' then
    Exit;
  EnsureTextSegCap(B, B.TextSegCount + 1);
  B.TextSegs[B.TextSegCount] := S;
  Inc(B.TextSegCount);
  Inc(B.TextTotal, Length(S));
end;

procedure AppendThinkSeg(var B: TAssistantBuild; const S: string);
begin
  if S = '' then
    Exit;
  EnsureThinkSegCap(B, B.ThinkSegCount + 1);
  B.ThinkSegs[B.ThinkSegCount] := S;
  Inc(B.ThinkSegCount);
  Inc(B.ThinkTotal, Length(S));
end;

function HasTextSegs(const B: TAssistantBuild): Boolean;
begin
  Result := (B.TextSegCount > 0) or (B.TextAcc <> '');
end;

function HasThinkSegs(const B: TAssistantBuild): Boolean;
begin
  Result := (B.ThinkSegCount > 0) or (B.ThinkAcc <> '');
end;

{ 一次定长拼接：单次 SetLength + Move（O(total)，无逐 delta 全串拷贝） }
function JoinSegs(const Segs: array of string; ACount, ATotal: Integer;
  const Legacy: string): string;
var
  I, L, Off: Integer;
begin
  if (ACount = 0) and (Legacy = '') then
    Exit('');
  if (ACount = 0) then
    Exit(Legacy);
  if (Legacy <> '') then
  begin
    ATotal := ATotal + Length(Legacy);
  end;
  SetLength(Result, ATotal);
  Off := 0;
  if Legacy <> '' then
  begin
    L := Length(Legacy);
    Move(Legacy[1], Result[Off + 1], L * SizeOf(Char));
    Off := L;
  end;
  for I := 0 to ACount - 1 do
  begin
    L := Length(Segs[I]);
    if L = 0 then
      Continue;
    Move(Segs[I][1], Result[Off + 1], L * SizeOf(Char));
    Inc(Off, L);
  end;
end;

function TakeTextAcc(var B: TAssistantBuild): string;
var
  I: Integer;
begin
  Result := JoinSegs(B.TextSegs, B.TextSegCount, B.TextTotal, B.TextAcc);
  for I := 0 to B.TextSegCount - 1 do
    B.TextSegs[I] := '';
  B.TextSegCount := 0;
  B.TextTotal := 0;
  B.TextAcc := '';
end;

function TakeThinkAcc(var B: TAssistantBuild): string;
var
  I: Integer;
begin
  Result := JoinSegs(B.ThinkSegs, B.ThinkSegCount, B.ThinkTotal, B.ThinkAcc);
  for I := 0 to B.ThinkSegCount - 1 do
    B.ThinkSegs[I] := '';
  B.ThinkSegCount := 0;
  B.ThinkTotal := 0;
  B.ThinkAcc := '';
end;

function PeekTextAcc(const B: TAssistantBuild): string;
begin
  Result := JoinSegs(B.TextSegs, B.TextSegCount, B.TextTotal, B.TextAcc);
end;

function PeekThinkAcc(const B: TAssistantBuild): string;
begin
  Result := JoinSegs(B.ThinkSegs, B.ThinkSegCount, B.ThinkTotal, B.ThinkAcc);
end;

procedure AppendToolPart(var B: TAssistantBuild; const P: TPart);
begin
  EnsurePartCap(B, B.ToolPartCount + 1);
  B.ToolParts[B.ToolPartCount] := P;
  Inc(B.ToolPartCount);
end;

function InitAssistantBuild: TAssistantBuild;
begin
  Result.TextAcc := '';
  Result.ThinkAcc := '';
  SetLength(Result.TextSegs, 0);
  Result.TextSegCount := 0;
  Result.TextTotal := 0;
  SetLength(Result.ThinkSegs, 0);
  Result.ThinkSegCount := 0;
  Result.ThinkTotal := 0;
  SetLength(Result.ToolParts, 0);
  Result.ToolPartCount := 0;
  Result.OpenTool.Id := '';
  Result.OpenTool.Name := '';
  Result.OpenTool.Input := '';
  Result.OpenTool.Status := tsPending;
  Result.HasOpenTool := False;
  SetLength(Result.OpenTools, 0);
  Result.OpenToolCount := 0;
  Result.FinishReason := frUnknown;
  Result.Usage := EmptyUsage;
  Result.HasUsage := False;
  Result.Done := False;
  Result.Failed := False;
  Result.ErrorCode := '';
  Result.ErrorMessage := '';
end;

function FindOpenToolIndex(const B: TAssistantBuild; const AId: string): Integer;
var
  I: Integer;
begin
  Result := -1;
  if AId <> '' then
  begin
    for I := 0 to B.OpenToolCount - 1 do
      if B.OpenTools[I].Id = AId then
        Exit(I);
  end;
  { 无 id 时：仅当恰好一个 open 可消歧 }
  if (AId = '') and (B.OpenToolCount = 1) then
    Result := 0;
end;

procedure SyncOpenToolMirror(var B: TAssistantBuild);
var
  N: Integer;
begin
  N := B.OpenToolCount;
  B.HasOpenTool := N > 0;
  if N > 0 then
    B.OpenTool := B.OpenTools[N - 1]
  else
  begin
    B.OpenTool.Id := '';
    B.OpenTool.Name := '';
    B.OpenTool.Input := '';
    B.OpenTool.Status := tsPending;
  end;
end;

procedure RemoveOpenToolAt(var B: TAssistantBuild; AIndex: Integer);
var
  I, N: Integer;
begin
  N := B.OpenToolCount;
  if (AIndex < 0) or (AIndex >= N) then
    Exit;
  for I := AIndex to N - 2 do
    B.OpenTools[I] := B.OpenTools[I + 1];
  Dec(B.OpenToolCount);
  ClearToolCall(B.OpenTools[B.OpenToolCount]);
  SyncOpenToolMirror(B);
end;

procedure FlushAccums(var B: TAssistantBuild);
var
  S: string;
begin
  if HasThinkSegs(B) then
  begin
    S := TakeThinkAcc(B);
    AppendToolPart(B, MakeThinkingPart(S));
  end;
  if HasTextSegs(B) then
  begin
    S := TakeTextAcc(B);
    AppendToolPart(B, MakeTextPart(S));
  end;
end;

{ ── 应用子域：按 kind 分派的小过程（var/const 原位操作，无拷贝） ── }

function ApplyToolUseStart(var B: TAssistantBuild; const D: TStreamDelta;
  out Err: string): Boolean;
var
  N, I: Integer;
begin
  { 允许多 index 并行 open（同 id 重复 start 仍拒绝） }
  if (D.ToolId <> '') and (FindOpenToolIndex(B, D.ToolId) >= 0) then
  begin
    Err := 'ApplyStreamDelta: duplicate tool_use_start id';
    Exit(False);
  end;
  { P9: 空 id start 同判——FindOpenToolIndex 无 id 时仅在恰好一个 open
    时返回 0（无法消歧），须显式扫描空 id 重复（混合 [t1]+空 id 合法） }
  if D.ToolId = '' then
    for I := 0 to B.OpenToolCount - 1 do
      if B.OpenTools[I].Id = '' then
      begin
        Err := 'ApplyStreamDelta: duplicate tool_use_start id';
        Exit(False);
      end;
  if B.OpenToolCount = 0 then
    FlushAccums(B); { 首个 tool 前冲刷 text/thinking }
  EnsureOpenCap(B, B.OpenToolCount + 1);
  N := B.OpenToolCount;
  Inc(B.OpenToolCount);
  B.OpenTools[N].Id := D.ToolId;
  B.OpenTools[N].Name := D.ToolName;
  B.OpenTools[N].Input := JSON_EMPTY_OBJECT;
  B.OpenTools[N].Status := tsPending;
  SyncOpenToolMirror(B);
  Err := '';
  Result := True;
end;

function ApplyToolUseEnd(var B: TAssistantBuild; const D: TStreamDelta;
  out Err: string): Boolean;
var
  Oi: Integer;
  Call: TToolCall;
begin
  Oi := FindOpenToolIndex(B, D.ToolId);
  Call.Id := D.ToolId;
  if D.ToolName <> '' then
    Call.Name := D.ToolName
  else if Oi >= 0 then
    Call.Name := B.OpenTools[Oi].Name
  else if B.HasOpenTool then
    Call.Name := B.OpenTool.Name
  else
    Call.Name := '';
  if Call.Name = '' then
  begin
    Err := 'ApplyStreamDelta: tool_use_end missing name';
    Exit(False);
  end;
  if D.ToolInput <> '' then
    Call.Input := D.ToolInput
  else
    Call.Input := JSON_EMPTY_OBJECT;
  Call.Status := tsPending;
  if not ValidateToolCall(Call, Err) then
    Exit(False);
  AppendToolPart(B, MakeToolUsePart(Call));
  if Oi >= 0 then
    RemoveOpenToolAt(B, Oi)
  else
  begin
    { end 无匹配 open：仍接受 part（容错）；清空镜像若已空 }
    SyncOpenToolMirror(B);
  end;
  Err := '';
  Result := True;
end;

function ApplyMessageEnd(var B: TAssistantBuild; const D: TStreamDelta;
  out Err: string): Boolean;
begin
  if B.OpenToolCount > 0 then
  begin
    Err := 'ApplyStreamDelta: message_end with open tool_use';
    Exit(False);
  end;
  FlushAccums(B);
  B.FinishReason := D.FinishReason;
  B.HasUsage := D.HasUsage;
  if D.HasUsage then
    B.Usage := D.Usage
  else
    B.Usage := EmptyUsage;
  B.Done := True;
  Err := '';
  Result := True;
end;

function ApplyErrorDelta(var B: TAssistantBuild; const D: TStreamDelta;
  out Err: string): Boolean;
begin
  B.Failed := True;
  B.Done := True;
  B.ErrorCode := D.ErrorCode;
  B.ErrorMessage := D.ErrorMessage;
  if B.ErrorMessage = '' then
    B.ErrorMessage := D.ErrorCode;
  Err := B.ErrorMessage;
  Result := False;
end;

{ 应用子域分发：终端态门控 + 校验门控后按 kind 委派，不含规则细节 }
function ApplyStreamDelta(var B: TAssistantBuild; const D: TStreamDelta;
  out Err: string): Boolean;
var
  Oi: Integer;
begin
  if B.Done or B.Failed then
  begin
    Err := 'ApplyStreamDelta: build already terminal';
    Exit(False);
  end;
  if not ValidateStreamDelta(D, Err) then
    Exit(False);

  case D.Kind of
    sdkTextDelta:
      begin
        { K73：kind 切换即冲刷——think/text 交错流产独立 part 序列
          （此前累积到收尾一次性出列，交错结构被压扁） }
        if HasThinkSegs(B) then
          FlushAccums(B);
        AppendTextSeg(B, D.Text);
      end;
    sdkThinkingDelta:
      begin
        if HasTextSegs(B) then
          FlushAccums(B);
        AppendThinkSeg(B, D.Text);
      end;
    sdkToolUseStart:
      if not ApplyToolUseStart(B, D, Err) then
        Exit(False);
    sdkToolUseDelta:
      begin
        Oi := FindOpenToolIndex(B, D.ToolId);
        if Oi < 0 then
        begin
          if D.ToolId = '' then
          begin
            Err := 'ApplyStreamDelta: tool_use_delta without open tool';
            Exit(False);
          end;
          { orphan with ToolId：容忍，域信任 end.ToolInput }
        end;
        { fragments are provider-private; domain trusts tool_use_end.ToolInput }
      end;
    sdkToolUseEnd:
      if not ApplyToolUseEnd(B, D, Err) then
        Exit(False);
    sdkMessageEnd:
      if not ApplyMessageEnd(B, D, Err) then
        Exit(False);
    sdkError:
      if not ApplyErrorDelta(B, D, Err) then
        Exit(False);
  end;
  Err := '';
  Result := True;
end;

function FinishAssistantMessage(const B: TAssistantBuild; const AId: string;
  out M: TMessage; out Err: string): Boolean;
var
  Parts: array of TPart;
  N, I: Integer;
begin
  M.Id := '';
  M.Role := mrAssistant;
  SetLength(M.Parts, 0);
  M.Budget := EmptyBudget;
  M.Phase := mpNone;

  if B.Failed then
  begin
    Err := 'FinishAssistantMessage: build failed: ' + B.ErrorMessage;
    Exit(False);
  end;
  if not B.Done then
  begin
    Err := 'FinishAssistantMessage: missing message_end';
    Exit(False);
  end;
  if B.HasOpenTool then
  begin
    Err := 'FinishAssistantMessage: open tool_use';
    Exit(False);
  end;
  if AId = '' then
  begin
    Err := 'FinishAssistantMessage: empty id';
    Exit(False);
  end;

  { ToolParts 有效前缀为流式顺序（容量 Length >= 计数 ToolPartCount） }
  SetLength(Parts, B.ToolPartCount);
  for I := 0 to B.ToolPartCount - 1 do
    Parts[I] := B.ToolParts[I];
  { residual accums should be empty after message_end FlushAccums }
  if HasThinkSegs(B) then
  begin
    N := Length(Parts);
    SetLength(Parts, N + 1);
    Parts[N] := MakeThinkingPart(PeekThinkAcc(B));
  end;
  if HasTextSegs(B) then
  begin
    N := Length(Parts);
    SetLength(Parts, N + 1);
    Parts[N] := MakeTextPart(PeekTextAcc(B));
  end;

  M := MakeMessage(AId, mrAssistant, Parts);
  if B.FinishReason = frStop then
    M.Phase := mpFinalAnswer
  else if B.FinishReason = frToolCalls then
    M.Phase := mpCommentary
  else
    M.Phase := mpNone;
  if B.HasUsage then
  begin
    M.Budget.TokensUsed := B.Usage.InputTokens + B.Usage.OutputTokens;
    M.Budget.TokensLimit := 0;
    M.Budget.ToolsUsed := B.ToolPartCount;
    M.Budget.ToolsLimit := 0;
  end;
  if not ValidateMessage(M, Err) then
    Exit(False);
  Result := True;
end;

function FoldStreamDeltas(const Deltas: array of TStreamDelta;
  const AId: string; out M: TMessage; out Err: string;
  AThinkMs: Int64 = 0): Boolean;
var
  L: TInt64Array;
begin
  { K73：单值 = 首窗口（K68 兼容面），委托多段盖章 }
  SetLength(L, 1);
  L[0] := AThinkMs;
  Result := FoldStreamDeltas(Deltas, AId, M, Err, L);
end;

{ K73 盖章子域：Fold/Build 完成后独立步骤，不混入 Apply/Finish }
procedure StampThinkingDurations(var M: TMessage;
  const AThinkMsList: TInt64Array);
var
  I, K: Integer;
begin
  K := 0;
  for I := 0 to High(M.Parts) do
    if M.Parts[I].Kind = pkThinking then
    begin
      if (K <= High(AThinkMsList)) and (AThinkMsList[K] > 0) then
        M.Parts[I].DurationMs := AThinkMsList[K];
      Inc(K);
    end;
end;

function FoldStreamDeltas(const Deltas: array of TStreamDelta;
  const AId: string; out M: TMessage; out Err: string;
  const AThinkMsList: TInt64Array): Boolean;
var
  B: TAssistantBuild;
  I: Integer;
begin
  B := InitAssistantBuild;
  for I := 0 to High(Deltas) do
    if not ApplyStreamDelta(B, Deltas[I], Err) then
      Exit(False);
  Result := FinishAssistantMessage(B, AId, M, Err);
  { K73：多段思考窗口盖章——第 k 个 pkThinking part 盖 List[k]
    （<=0 或越界 = 未测量，不盖） }
  if Result then
    StampThinkingDurations(M, AThinkMsList);
end;

function StreamDeltasTransportBroken(
  const ADeltas: array of TStreamDelta): Boolean;
var
  I: Integer;
begin
  Result := False;
  for I := 0 to High(ADeltas) do
    if (ADeltas[I].Kind = sdkError) and
       (ADeltas[I].ErrorCode = 'transport_error') then
      Exit(True);
end;

{ ── 编解码内部 ───────────────────────────────────────────────────────── }

function BudgetToBuilder(B: IJsonBuilder; const Bud: TBudget): Boolean;
begin
  B.BeginObject;
  B.Key('tokens_used'); B.Int(Bud.TokensUsed);
  B.Key('tokens_limit'); B.Int(Bud.TokensLimit);
  B.Key('tools_used'); B.Int(Bud.ToolsUsed);
  B.Key('tools_limit'); B.Int(Bud.ToolsLimit);
  B.EndObject;
  Result := True;
end;

function UsageToBuilder(B: IJsonBuilder; const U: TTokenUsage): Boolean;
begin
  B.BeginObject;
  B.Key('input_tokens'); B.Int(U.InputTokens);
  B.Key('output_tokens'); B.Int(U.OutputTokens);
  B.Key('total_tokens'); B.Int(U.TotalTokens);
  B.Key('non_cached_input_tokens'); B.Int(U.NonCachedInputTokens);
  B.Key('cache_read_input_tokens'); B.Int(U.CacheReadInputTokens);
  B.Key('cache_write_input_tokens'); B.Int(U.CacheWriteInputTokens);
  B.Key('reasoning_tokens'); B.Int(U.ReasoningTokens);
  B.EndObject;
  Result := True;
end;

{ codec 内部复用：ToolCall 字段发射单点，Part/Call 共用防漂移 }
procedure EmitToolCallFields(B: IJsonBuilder; const C: TToolCall);
begin
  B.Key('id'); B.Str(C.Id);
  B.Key('name'); B.Str(C.Name);
  B.Key('input'); B.RawJson(RawOrEmptyObject(C.Input));
  B.Key('status'); B.Str(ToolStatusToStr(C.Status));
end;

function ToolCallToBuilder(B: IJsonBuilder; const C: TToolCall): Boolean;
begin
  B.BeginObject;
  EmitToolCallFields(B, C);
  B.EndObject;
  Result := True;
end;

function ToolResultToBuilder(B: IJsonBuilder; const R: TToolResult): Boolean;
begin
  B.BeginObject;
  B.Key('id'); B.Str(R.Id);
  B.Key('ok'); B.Bool(R.Ok);
  B.Key('body_kind'); B.Str(ToolResultBodyKindToStr(R.BodyKind));
  case R.BodyKind of
    trbJson:
      begin
        B.Key('output');
        B.RawJson(RawOrEmptyObject(R.Output));
      end;
    trbText:
      begin
        B.Key('text');
        B.Str(R.Text);
      end;
    trbError:
      begin
        { error 统一在下方条件发射（对齐 PartToBuilder，Ok=true+Error 非空不丢） }
      end;
  end;
  if (R.Error <> '') or (R.BodyKind = trbError) then
  begin
    B.Key('error');
    B.Str(R.Error);
  end;
  B.EndObject;
  Result := True;
end;

function PartToBuilder(B: IJsonBuilder; const P: TPart): Boolean;
begin
  B.BeginObject;
  B.Key('kind'); B.Str(PartKindToStr(P.Kind));
  case P.Kind of
    pkText, pkThinking:
      begin
        B.Key('text');
        B.Str(P.Text);
        { K68：思考时长（>0 才发——缺省键 = 旧版读取兼容） }
        if (P.Kind = pkThinking) and (P.DurationMs > 0) then
        begin
          B.Key('duration_ms');
          B.Int(P.DurationMs);
        end;
      end;
    pkImage:
      begin
        B.Key('image_ref');
        B.Str(P.ImageRef);
      end;
    pkToolUse:
      begin
        EmitToolCallFields(B, P.ToolUse);
      end;
    pkToolResult:
      begin
        B.Key('id'); B.Str(P.ToolResult.Id);
        B.Key('ok'); B.Bool(P.ToolResult.Ok);
        B.Key('body_kind');
        B.Str(ToolResultBodyKindToStr(P.ToolResult.BodyKind));
        if P.ToolResult.BodyKind = trbJson then
        begin
          B.Key('output');
          B.RawJson(RawOrEmptyObject(P.ToolResult.Output));
        end;
        if P.ToolResult.BodyKind = trbText then
        begin
          B.Key('text');
          B.Str(P.ToolResult.Text);
        end;
        if (P.ToolResult.Error <> '') or (P.ToolResult.BodyKind = trbError) then
        begin
          B.Key('error');
          B.Str(P.ToolResult.Error);
        end;
      end;
  end;
  B.EndObject;
  Result := True;
end;

function ToolCallToJSON(const C: TToolCall): string;
var
  B: IJsonBuilder;
begin
  B := JsonBuilder(128);
  ToolCallToBuilder(B, C);
  Result := B.ToString;
end;

function ToolResultToJSON(const R: TToolResult): string;
var
  B: IJsonBuilder;
begin
  B := JsonBuilder(128);
  ToolResultToBuilder(B, R);
  Result := B.ToString;
end;

function PartToJSON(const P: TPart): string;
var
  B: IJsonBuilder;
begin
  B := JsonBuilder(128);
  PartToBuilder(B, P);
  Result := B.ToString;
end;

function MessageToJSON(const M: TMessage): string;
var
  B: IJsonBuilder;
  I: Integer;
  Ph: string;
begin
  B := JsonBuilder(256);
  B.BeginObject;
  B.Key('id'); B.Str(M.Id);
  B.Key('role'); B.Str(RoleToStr(M.Role));
  Ph := PhaseToStr(M.Phase);
  if Ph <> '' then
  begin
    B.Key('phase');
    B.Str(Ph);
  end;
  B.Key('budget');
  BudgetToBuilder(B, M.Budget);
  B.Key('parts');
  B.BeginArray;
  for I := 0 to High(M.Parts) do
    PartToBuilder(B, M.Parts[I]);
  B.EndArray;
  B.EndObject;
  Result := B.ToString;
end;

function MakeMessageAppendedEvent(const AId, ATs, ASource: string;
  const M: TMessage): TEvent;
begin
  Result := MakeEvent(AId, ATs, ASource, EK_MESSAGE_APPENDED,
    TOwnedJson(MessageToJSON(M)));
end;

function MakeSessionStateEvent(const AId, ATs, ASource, AStateJson: string): TEvent;
var
  Pay: TOwnedJson;
begin
  if AStateJson = '' then
    Pay := JSON_EMPTY_OBJECT
  else
    Pay := TOwnedJson(AStateJson);
  Result := MakeEvent(AId, ATs, ASource, EK_SESSION_STATE, Pay);
end;

function EventToJSON(const E: TEvent): string;
var
  B: IJsonBuilder;
  Pay: string;
begin
  B := JsonBuilder(128);
  B.BeginObject;
  B.Key('id'); B.Str(E.Id);
  B.Key('ts'); B.Str(E.Ts);
  B.Key('source'); B.Str(E.Source);
  B.Key('kind'); B.Str(E.Kind);
  B.Key('payload');
  Pay := string(E.Payload);
  if Pay = '' then
    B.RawJson(JSON_EMPTY_OBJECT)
  else
    B.RawJson(Pay);
  B.EndObject;
  Result := B.ToString;
end;

function StreamDeltaToJSON(const D: TStreamDelta): string;
var
  B: IJsonBuilder;
begin
  B := JsonBuilder(256);
  B.BeginObject;
  B.Key('kind'); B.Str(StreamDeltaKindToStr(D.Kind));
  if D.BlockId <> '' then
  begin
    B.Key('block_id'); B.Str(D.BlockId);
  end;
  if D.Text <> '' then
  begin
    B.Key('text'); B.Str(D.Text);
  end;
  if D.ToolId <> '' then
  begin
    B.Key('tool_id'); B.Str(D.ToolId);
  end;
  if D.ToolName <> '' then
  begin
    B.Key('tool_name'); B.Str(D.ToolName);
  end;
  B.Key('tool_index'); B.Int(D.ToolIndex);
  if D.ToolArgsFrag <> '' then
  begin
    B.Key('tool_args_frag'); B.Str(D.ToolArgsFrag);
  end;
  if D.Kind = sdkToolUseEnd then
  begin
    B.Key('tool_input');
    B.RawJson(RawOrEmptyObject(D.ToolInput));
  end;
  if D.Kind = sdkMessageEnd then
  begin
    B.Key('finish_reason'); B.Str(FinishReasonToStr(D.FinishReason));
    B.Key('has_usage'); B.Bool(D.HasUsage);
    if D.HasUsage then
    begin
      B.Key('usage');
      UsageToBuilder(B, D.Usage);
    end;
  end;
  if D.Kind = sdkError then
  begin
    B.Key('error_code'); B.Str(D.ErrorCode);
    B.Key('error_message'); B.Str(D.ErrorMessage);
  end;
  B.Key('done'); B.Bool(D.Done);
  B.EndObject;
  Result := B.ToString;
end;

function ToolSpecToJSON(const S: TToolSpec): string;
var
  B: IJsonBuilder;
begin
  B := JsonBuilder(128);
  B.BeginObject;
  B.Key('name'); B.Str(S.Name);
  B.Key('description'); B.Str(S.Description);
  B.Key('input'); B.RawJson(RawOrEmptyObject(S.Input));
  B.Key('class'); B.Str(PermissionClassToStr(S.Class_));
  B.Key('side_effect'); B.Str(SideEffectToStr(S.SideEffect));
  B.Key('exposure'); B.Str(ToolExposureToStr(S.Exposure));
  B.Key('capabilities'); B.RawJson(ToolCapabilitiesToJSON(S.Capabilities));
  B.EndObject;
  Result := B.ToString;
end;

{ ── FromJSON helpers ─────────────────────────────────────────────────── }

function ReadOwnedJsonSubtree(const V: TJsonValue): TOwnedJson;
begin
  if not V.IsValid then
    Exit(TOwnedJson(JSON_EMPTY_OBJECT));
  Result := TOwnedJson(JsonStringify(V));
end;

function ParseBudget(const V: TJsonValue; out Bud: TBudget): Boolean;
var
  F: TJsonValue;
begin
  Bud := EmptyBudget;
  if not V.IsObject then
    Exit(True);
  F := V.ObjectGet('tokens_used');
  if F.IsValid and (F.Kind in [jnkInt, jnkReal]) then
    Bud.TokensUsed := F.AsInt;
  F := V.ObjectGet('tokens_limit');
  if F.IsValid and (F.Kind in [jnkInt, jnkReal]) then
    Bud.TokensLimit := F.AsInt;
  F := V.ObjectGet('tools_used');
  if F.IsValid and (F.Kind in [jnkInt, jnkReal]) then
    Bud.ToolsUsed := F.AsInt;
  F := V.ObjectGet('tools_limit');
  if F.IsValid and (F.Kind in [jnkInt, jnkReal]) then
    Bud.ToolsLimit := F.AsInt;
  Result := True;
end;

function ParseUsage(const V: TJsonValue; out U: TTokenUsage): Boolean;
var
  F: TJsonValue;
begin
  U := EmptyUsage;
  if not V.IsObject then
    Exit(True);
  F := V.ObjectGet('input_tokens');
  if F.IsValid and (F.Kind in [jnkInt, jnkReal]) then
    U.InputTokens := F.AsInt;
  F := V.ObjectGet('output_tokens');
  if F.IsValid and (F.Kind in [jnkInt, jnkReal]) then
    U.OutputTokens := F.AsInt;
  F := V.ObjectGet('total_tokens');
  if F.IsValid and (F.Kind in [jnkInt, jnkReal]) then
    U.TotalTokens := F.AsInt;
  F := V.ObjectGet('non_cached_input_tokens');
  if F.IsValid and (F.Kind in [jnkInt, jnkReal]) then
    U.NonCachedInputTokens := F.AsInt;
  F := V.ObjectGet('cache_read_input_tokens');
  if F.IsValid and (F.Kind in [jnkInt, jnkReal]) then
    U.CacheReadInputTokens := F.AsInt;
  F := V.ObjectGet('cache_write_input_tokens');
  if F.IsValid and (F.Kind in [jnkInt, jnkReal]) then
    U.CacheWriteInputTokens := F.AsInt;
  F := V.ObjectGet('reasoning_tokens');
  if F.IsValid and (F.Kind in [jnkInt, jnkReal]) then
    U.ReasoningTokens := F.AsInt;
  Result := True;
end;

function ParseToolCallFields(const V: TJsonValue; out C: TToolCall;
  out Err: string): Boolean;
var
  St: string;
begin
  ClearToolCall(C);
  if not V.IsObject then
  begin
    Err := 'tool_use not object';
    Exit(False);
  end;
  C.Id := ViewToStr(V.ObjectGet('id').AsStr);
  C.Name := ViewToStr(V.ObjectGet('name').AsStr);
  if V.ObjectHas('input') then
    C.Input := ReadOwnedJsonSubtree(V.ObjectGet('input'))
  else
    C.Input := JSON_EMPTY_OBJECT;
  St := ViewToStr(V.ObjectGet('status').AsStr);
  if St = '' then
    C.Status := tsPending
  else if not TryStrToToolStatus(St, C.Status) then
  begin
    Err := 'bad tool status';
    Exit(False);
  end;
  Err := '';
  Result := True;
end;

function ParseToolResultFields(const V: TJsonValue; out R: TToolResult;
  out Err: string): Boolean;
var
  Bk: string;
begin
  ClearToolResult(R);
  if not V.IsObject then
  begin
    Err := 'tool_result not object';
    Exit(False);
  end;
  R.Id := ViewToStr(V.ObjectGet('id').AsStr);
  { AsBool 缺键/非 bool 一律 False——无须二次判断 }
  R.Ok := V.ObjectGet('ok').AsBool;
  Bk := ViewToStr(V.ObjectGet('body_kind').AsStr);
  if Bk = '' then
  begin
    if V.ObjectHas('error') and (not R.Ok) then
      R.BodyKind := trbError
    else if V.ObjectHas('text') then
      R.BodyKind := trbText
    else
      R.BodyKind := trbJson;
  end
  else if not TryStrToToolResultBodyKind(Bk, R.BodyKind) then
  begin
    Err := 'bad body_kind';
    Exit(False);
  end;
  if V.ObjectHas('output') then
    R.Output := ReadOwnedJsonSubtree(V.ObjectGet('output'));
  R.Text := ViewToStr(V.ObjectGet('text').AsStr);
  R.Error := ViewToStr(V.ObjectGet('error').AsStr);
  Err := '';
  Result := True;
end;

function ParsePartValue(const V: TJsonValue; out P: TPart;
  out Err: string): Boolean;
var
  KindStr: string;
  K: TPartKind;
  Call: TToolCall;
  Res: TToolResult;
begin
  ClearPartPayload(P);
  if not V.IsObject then
  begin
    Err := 'part not object';
    Exit(False);
  end;
  if not V.ObjectHas('kind') then
  begin
    Err := 'part missing kind';
    Exit(False);
  end;
  KindStr := ViewToStr(V.ObjectGet('kind').AsStr);
  if not TryStrToPartKind(KindStr, K) then
  begin
    Err := 'unknown part kind: ' + KindStr;
    Exit(False);
  end;
  P.Kind := K;
  case K of
    pkText, pkThinking:
      begin
        P.Text := ViewToStr(V.ObjectGet('text').AsStr);
        { K68：可选时长（缺省 0 = 旧存档） }
        if (K = pkThinking) and V.ObjectHas('duration_ms') then
          P.DurationMs := V.ObjectGet('duration_ms').AsInt;
      end;
    pkImage:
      begin
        if V.ObjectHas('image_ref') then
          P.ImageRef := ViewToStr(V.ObjectGet('image_ref').AsStr)
        else
          P.ImageRef := ViewToStr(V.ObjectGet('image').AsStr);
      end;
    pkToolUse:
      begin
        if not ParseToolCallFields(V, Call, Err) then
          Exit(False);
        P.ToolUse := Call;
      end;
    pkToolResult:
      begin
        if not ParseToolResultFields(V, Res, Err) then
          Exit(False);
        P.ToolResult := Res;
      end;
  end;
  Err := '';
  Result := True;
end;

function TryPartFromJSON(const Json: string; out P: TPart;
  out Err: string): Boolean;
var
  Doc: IJsonDocument;
begin
  ClearPartPayload(P);
  Doc := JsonParse(Json);
  if Doc.HasError then
  begin
    Err := 'json parse error';
    Exit(False);
  end;
  Result := ParsePartValue(Doc.Root, P, Err);
end;

{ P9: Try*FromJSON 公共前奏——解析 + 根必须为对象（4 处重复样板收敛）。
  ADoc 经 out 交还调用方保持存活——Root 指向 Doc 树，Doc 释放则悬垂。 }
function TryParseRootObject(const Json, AName: string; out ADoc: IJsonDocument;
  out Root: TJsonValue; out Err: string): Boolean;
begin
  ADoc := JsonParse(Json);
  if ADoc.HasError then
  begin
    Err := 'json parse error';
    Exit(False);
  end;
  Root := ADoc.Root;
  if not Root.IsObject then
  begin
    Err := AName + ' root not object';
    Exit(False);
  end;
  Result := True;
end;

function TryMessageFromJSON(const Json: string; out M: TMessage;
  out Err: string): Boolean;
var
  Doc: IJsonDocument;
  Root, Parts, One: TJsonValue;
  RoleStr, PhaseStr: string;
  R: TMessageRole;
  Ph: TMessagePhase;
  I, N: UInt32;
  Part: TPart;
begin
  M.Id := '';
  M.Role := mrUser;
  SetLength(M.Parts, 0);
  M.Budget := EmptyBudget;
  M.Phase := mpNone;

  if not TryParseRootObject(Json, 'message', Doc, Root, Err) then
    Exit(False);
  { 禁止 Message 级 tools[] 第二真源 }
  if Root.ObjectHas('tools') then
  begin
    Err := 'forbidden Message.tools second source';
    Exit(False);
  end;
  M.Id := ViewToStr(Root.ObjectGet('id').AsStr);
  RoleStr := ViewToStr(Root.ObjectGet('role').AsStr);
  if not TryStrToRole(RoleStr, R) then
  begin
    Err := 'unknown role: ' + RoleStr;
    Exit(False);
  end;
  M.Role := R;
  if Root.ObjectHas('phase') then
  begin
    PhaseStr := ViewToStr(Root.ObjectGet('phase').AsStr);
    if not TryStrToPhase(PhaseStr, Ph) then
    begin
      Err := 'unknown phase';
      Exit(False);
    end;
    M.Phase := Ph;
  end;
  if Root.ObjectHas('budget') then
    ParseBudget(Root.ObjectGet('budget'), M.Budget);
  if Root.ObjectHas('parts') then
  begin
    Parts := Root.ObjectGet('parts');
    if not Parts.IsArray then
    begin
      Err := 'parts not array';
      Exit(False);
    end;
    N := Parts.ArrayLen;
    SetLength(M.Parts, Integer(N));
    if N > 0 then
      for I := 0 to N - 1 do
      begin
        One := Parts.ArrayGet(I);
        if not ParsePartValue(One, Part, Err) then
          Exit(False);
        M.Parts[Integer(I)] := Part;
      end;
  end;
  Err := '';
  Result := True;
end;

function TryEventFromJSON(const Json: string; out E: TEvent;
  out Err: string): Boolean;
var
  Doc: IJsonDocument;
  Root: TJsonValue;
begin
  E.Id := '';
  E.Ts := '';
  E.Source := '';
  E.Kind := '';
  E.Payload := '';
  if not TryParseRootObject(Json, 'event', Doc, Root, Err) then
    Exit(False);
  E.Id := ViewToStr(Root.ObjectGet('id').AsStr);
  E.Ts := ViewToStr(Root.ObjectGet('ts').AsStr);
  E.Source := ViewToStr(Root.ObjectGet('source').AsStr);
  E.Kind := ViewToStr(Root.ObjectGet('kind').AsStr);
  if Root.ObjectHas('payload') then
    E.Payload := ReadOwnedJsonSubtree(Root.ObjectGet('payload'))
  else
    E.Payload := JSON_EMPTY_OBJECT;
  Err := '';
  Result := True;
end;

function TryStreamDeltaFromJSON(const Json: string; out D: TStreamDelta;
  out Err: string): Boolean;
var
  Doc: IJsonDocument;
  Root: TJsonValue;
  KindStr, Fr: string;
  K: TStreamDeltaKind;
begin
  D.Kind := sdkTextDelta;
  D.BlockId := '';
  D.Text := '';
  D.ToolId := '';
  D.ToolName := '';
  D.ToolIndex := -1;
  D.ToolArgsFrag := '';
  D.ToolInput := '';
  D.FinishReason := frUnknown;
  D.Usage := EmptyUsage;
  D.HasUsage := False;
  D.ErrorCode := '';
  D.ErrorMessage := '';
  D.Done := False;
  if not TryParseRootObject(Json, 'delta', Doc, Root, Err) then
    Exit(False);
  KindStr := ViewToStr(Root.ObjectGet('kind').AsStr);
  if not TryStrToStreamDeltaKind(KindStr, K) then
  begin
    Err := 'unknown delta kind';
    Exit(False);
  end;
  D.Kind := K;
  D.BlockId := ViewToStr(Root.ObjectGet('block_id').AsStr);
  D.Text := ViewToStr(Root.ObjectGet('text').AsStr);
  D.ToolId := ViewToStr(Root.ObjectGet('tool_id').AsStr);
  D.ToolName := ViewToStr(Root.ObjectGet('tool_name').AsStr);
  if Root.ObjectHas('tool_index') then
    D.ToolIndex := Integer(Root.ObjectGet('tool_index').AsInt)
  else
    D.ToolIndex := -1;
  D.ToolArgsFrag := ViewToStr(Root.ObjectGet('tool_args_frag').AsStr);
  if Root.ObjectHas('tool_input') then
    D.ToolInput := ReadOwnedJsonSubtree(Root.ObjectGet('tool_input'));
  Fr := ViewToStr(Root.ObjectGet('finish_reason').AsStr);
  if Fr <> '' then
  begin
    if not TryStrToFinishReason(Fr, D.FinishReason) then
      D.FinishReason := frUnknown;
  end;
  D.HasUsage := Root.ObjectGet('has_usage').AsBool;
  if Root.ObjectHas('usage') then
    ParseUsage(Root.ObjectGet('usage'), D.Usage);
  D.ErrorCode := ViewToStr(Root.ObjectGet('error_code').AsStr);
  D.ErrorMessage := ViewToStr(Root.ObjectGet('error_message').AsStr);
  D.Done := Root.ObjectGet('done').AsBool;
  Err := '';
  Result := True;
end;

function TryToolSpecFromJSON(const Json: string; out S: TToolSpec;
  out Err: string): Boolean;
var
  Doc: IJsonDocument;
  Root: TJsonValue;
  Cl, Se: string;
begin
  S.Name := '';
  S.Description := '';
  S.Input := '';
  S.Class_ := pcPure;
  S.SideEffect := seNone;
  S.Exposure := teDirect;
  if not TryParseRootObject(Json, 'toolspec', Doc, Root, Err) then
    Exit(False);
  S.Name := ViewToStr(Root.ObjectGet('name').AsStr);
  S.Description := ViewToStr(Root.ObjectGet('description').AsStr);
  if Root.ObjectHas('input') then
    S.Input := ReadOwnedJsonSubtree(Root.ObjectGet('input'))
  else
    S.Input := JSON_EMPTY_OBJECT;
  Cl := ViewToStr(Root.ObjectGet('class').AsStr);
  if Cl = '' then
    S.Class_ := pcPure
  else if not TryStrToPermissionClass(Cl, S.Class_) then
  begin
    Err := 'bad permission class';
    Exit(False);
  end;
  Se := ViewToStr(Root.ObjectGet('side_effect').AsStr);
  if Se = '' then
    S.SideEffect := seNone
  else if not TryStrToSideEffect(Se, S.SideEffect) then
  begin
    Err := 'bad side_effect';
    Exit(False);
  end;
  { S6: exposure（可选字段，缺失默认 teDirect） }
  if Root.ObjectHas('exposure') then
  begin
    if not TryStrToToolExposure(ViewToStr(Root.ObjectGet('exposure').AsStr),
      S.Exposure) then
    begin
      Err := 'bad exposure';
      Exit(False);
    end;
  end;
  { S8: capabilities（可选字段，缺失默认 DefaultToolCapabilities） }
  S.Capabilities := DefaultToolCapabilities;
  if Root.ObjectHas('capabilities') then
  begin
    if not TryToolCapabilitiesFromJSON(
      JsonStringify(Root.ObjectGet('capabilities')), S.Capabilities) then
    begin
      Err := 'bad capabilities';
      Exit(False);
    end;
  end;
  Err := '';
  Result := True;
end;

end.
