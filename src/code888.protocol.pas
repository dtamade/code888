unit code888.protocol;
{**
 * protocol — agent 域模型门面（兼容重导出，零行为）。
 * 物理拆分：types（底座）+ validate + fold + codec；本单元仅薄转发，
 * 外部 uses code888.protocol 不变；新代码直用子域：域模型/构造/映射直用 protocol.types，
 * 校验直用 protocol.validate，流折叠直用 protocol.fold，编解码直用 protocol.codec
 * （迁移清单见 docs/plans/facade-callers.md）。
 * 透传零拷贝：const/var/out 原位透传，无额外分配；异常语义由子域承载。
 * 删除轮次：本门面无 deprecated 别名，无下线项（REMOVAL_IN n/a）。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.text.view,
  code888.protocol.types,
  code888.protocol.validate,
  code888.protocol.fold,
  code888.protocol.codec;

const
  { R924：坏工具参数原因（types 单源；tools.validate 经本门面消费）。 }
  TOOL_INPUT_INVALID_JSON_REASON =
    code888.protocol.types.TOOL_INPUT_INVALID_JSON_REASON;
  TOOL_INPUT_INCOMPLETE_REASON =
    code888.protocol.types.TOOL_INPUT_INCOMPLETE_REASON;
  TOOL_INPUT_LENGTH_REASON =
    code888.protocol.types.TOOL_INPUT_LENGTH_REASON;
  TURN_CONTENT_FILTER_REASON =
    code888.protocol.types.TURN_CONTENT_FILTER_REASON;
  TURN_CONTENT_FILTER_TEXT =
    code888.protocol.types.TURN_CONTENT_FILTER_TEXT;
  TURN_TRUNCATED_REASON =
    code888.protocol.types.TURN_TRUNCATED_REASON;
  TURN_TRUNCATED_TEXT =
    code888.protocol.types.TURN_TRUNCATED_TEXT;

// —— 类型透传（types）——
type
  TOwnedJson = code888.protocol.types.TOwnedJson;
  TMessageRole = code888.protocol.types.TMessageRole;
  TMessagePhase = code888.protocol.types.TMessagePhase;
  TPartKind = code888.protocol.types.TPartKind;
  TInt64Array = code888.protocol.types.TInt64Array;
  TToolStatus = code888.protocol.types.TToolStatus;
  TToolResultBodyKind = code888.protocol.types.TToolResultBodyKind;
  TErrorStage = code888.protocol.types.TErrorStage;
  TSideEffect = code888.protocol.types.TSideEffect;
  TPermissionClass = code888.protocol.types.TPermissionClass;
  TToolLane = code888.protocol.types.TToolLane;
  TTurnCancelPreference = code888.protocol.types.TTurnCancelPreference;
  TCompactKnobs = code888.protocol.types.TCompactKnobs;
  TToolExposure = code888.protocol.types.TToolExposure;
  TToolCapabilities = code888.protocol.types.TToolCapabilities;
  TFinishReason = code888.protocol.types.TFinishReason;
  TStreamDeltaKind = code888.protocol.types.TStreamDeltaKind;
  TToolCall = code888.protocol.types.TToolCall;
  TFileChangeAction = code888.protocol.types.TFileChangeAction;
  TFileChange = code888.protocol.types.TFileChange;
  TFileChanges = code888.protocol.types.TFileChanges;
  TToolResult = code888.protocol.types.TToolResult;
  TToolSpec = code888.protocol.types.TToolSpec;
  TToolSpecArray = code888.protocol.types.TToolSpecArray;
  TPart = code888.protocol.types.TPart;
  TBudget = code888.protocol.types.TBudget;
  TMessage = code888.protocol.types.TMessage;
  TTokenUsage = code888.protocol.types.TTokenUsage;
  TStreamDelta = code888.protocol.types.TStreamDelta;
  TEvent = code888.protocol.types.TEvent;
  { T-11 流式装载信封视图（零拷贝；字段首次出现生效） }
  TEventEnvelopeView = code888.protocol.codec.TEventEnvelopeView;
  TToolCallArray = code888.protocol.types.TToolCallArray;
  TToolResultArray = code888.protocol.types.TToolResultArray;
  TApprovalEntry = code888.protocol.types.TApprovalEntry;
  TApprovalStore = code888.protocol.types.TApprovalStore;
  TApprovalKeyArray = code888.protocol.types.TApprovalKeyArray;
  TConfirmCallback = code888.protocol.types.TConfirmCallback;

// —— 类型透传（fold 累加器）——
type
  TAssistantBuild = code888.protocol.fold.TAssistantBuild;

// —— 常量透传（types：稳定 kind + 空对象）——
const
  EK_MESSAGE_APPENDED = code888.protocol.types.EK_MESSAGE_APPENDED;
  EK_TOOL_CALL_UPDATED = code888.protocol.types.EK_TOOL_CALL_UPDATED;
  EK_TOOL_RESULT_APPENDED = code888.protocol.types.EK_TOOL_RESULT_APPENDED;
  EK_META_COMPACTED = code888.protocol.types.EK_META_COMPACTED;
  EK_COMPACTION_START = code888.protocol.types.EK_COMPACTION_START;
  EK_COMPACTION_SUMMARY = code888.protocol.types.EK_COMPACTION_SUMMARY;
  EK_COMPACTION_END = code888.protocol.types.EK_COMPACTION_END;
  EK_TURN_OUTCOME = code888.protocol.types.EK_TURN_OUTCOME;
  EK_TOOL_RECEIPT = code888.protocol.types.EK_TOOL_RECEIPT;
  EK_USAGE_UPDATED = code888.protocol.types.EK_USAGE_UPDATED;
  EK_BUDGET_UPDATED = code888.protocol.types.EK_BUDGET_UPDATED;
  EK_BUDGET_WARNING = code888.protocol.types.EK_BUDGET_WARNING;
  EK_TURN_FINISHED = code888.protocol.types.EK_TURN_FINISHED;
  EK_SESSION_STATE = code888.protocol.types.EK_SESSION_STATE;
  EK_SESSION_MOVED = code888.protocol.types.EK_SESSION_MOVED;
  EK_PLAN_APPROVED = code888.protocol.types.EK_PLAN_APPROVED;
  EK_PLAN_DENIED = code888.protocol.types.EK_PLAN_DENIED;
  EK_WORKSPACE_CHANGED = code888.protocol.types.EK_WORKSPACE_CHANGED;
  EK_WORKSPACE_OP_FAILED = code888.protocol.types.EK_WORKSPACE_OP_FAILED;
  EK_USER_MESSAGE_QUEUED = code888.protocol.types.EK_USER_MESSAGE_QUEUED;
  EK_USER_MESSAGE_PROMOTED = code888.protocol.types.EK_USER_MESSAGE_PROMOTED;
  EK_USER_MESSAGE_STEERED = code888.protocol.types.EK_USER_MESSAGE_STEERED;
  EK_JOB_STARTED = code888.protocol.types.EK_JOB_STARTED;
  EK_JOB_FINISHED = code888.protocol.types.EK_JOB_FINISHED;
  EK_USER_MESSAGE_INTERJECTED = code888.protocol.types.EK_USER_MESSAGE_INTERJECTED;
  EK_CHECKPOINT_CREATED = code888.protocol.types.EK_CHECKPOINT_CREATED;
  EK_CHECKPOINT_ROLLED_BACK = code888.protocol.types.EK_CHECKPOINT_ROLLED_BACK;
  EK_MEMORY_RECALLED = code888.protocol.types.EK_MEMORY_RECALLED;
  EK_SCHED_SHED = code888.protocol.types.EK_SCHED_SHED;
  EK_SCHED_PEAK = code888.protocol.types.EK_SCHED_PEAK;
  EK_WORKFLOW_JOURNAL = code888.protocol.types.EK_WORKFLOW_JOURNAL;
  JSON_EMPTY_OBJECT = code888.protocol.types.JSON_EMPTY_OBJECT;
  { P2-88：断点命中前缀透传（server.breakpoint 已有同形透传；门测 test_loop
    经既有 protocol 边拼单源值，零新依赖边）。 }
  kBreakpointHitPrefix = code888.protocol.types.kBreakpointHitPrefix;

// —— 枚举值透传（types；Pascal 枚举标识符不随类型别名透传）——
const
  mrUser = code888.protocol.types.mrUser;
  mrAssistant = code888.protocol.types.mrAssistant;
  mrSystem = code888.protocol.types.mrSystem;
  mrTool = code888.protocol.types.mrTool;
  mpNone = code888.protocol.types.mpNone;
  mpCommentary = code888.protocol.types.mpCommentary;
  mpFinalAnswer = code888.protocol.types.mpFinalAnswer;
  pkText = code888.protocol.types.pkText;
  pkThinking = code888.protocol.types.pkThinking;
  pkToolUse = code888.protocol.types.pkToolUse;
  pkToolResult = code888.protocol.types.pkToolResult;
  pkImage = code888.protocol.types.pkImage;
  tsPending = code888.protocol.types.tsPending;
  tsExecuting = code888.protocol.types.tsExecuting;
  tsCompleted = code888.protocol.types.tsCompleted;
  trbJson = code888.protocol.types.trbJson;
  trbText = code888.protocol.types.trbText;
  trbError = code888.protocol.types.trbError;
  fcaCreate = code888.protocol.types.fcaCreate;
  fcaUpdate = code888.protocol.types.fcaUpdate;
  fcaDelete = code888.protocol.types.fcaDelete;
  esInferring = code888.protocol.types.esInferring;
  esAuthorizing = code888.protocol.types.esAuthorizing;
  esExecuting = code888.protocol.types.esExecuting;
  seNone = code888.protocol.types.seNone;
  seFilesystem = code888.protocol.types.seFilesystem;
  seProcess = code888.protocol.types.seProcess;
  seNetwork = code888.protocol.types.seNetwork;
  seSessionMeta = code888.protocol.types.seSessionMeta;
  pcPure = code888.protocol.types.pcPure;
  pcRead = code888.protocol.types.pcRead;
  pcWrite = code888.protocol.types.pcWrite;
  pcExec = code888.protocol.types.pcExec;
  pcNet = code888.protocol.types.pcNet;
  pcMeta = code888.protocol.types.pcMeta;
  teDirect = code888.protocol.types.teDirect;
  teDeferred = code888.protocol.types.teDeferred;
  teHidden = code888.protocol.types.teHidden;
  frStop = code888.protocol.types.frStop;
  frLength = code888.protocol.types.frLength;
  frToolCalls = code888.protocol.types.frToolCalls;
  frContentFilter = code888.protocol.types.frContentFilter;
  frError = code888.protocol.types.frError;
  frCancelled = code888.protocol.types.frCancelled;
  frUnknown = code888.protocol.types.frUnknown;
  sdkTextDelta = code888.protocol.types.sdkTextDelta;
  sdkThinkingDelta = code888.protocol.types.sdkThinkingDelta;
  sdkToolUseStart = code888.protocol.types.sdkToolUseStart;
  sdkToolUseDelta = code888.protocol.types.sdkToolUseDelta;
  sdkToolUseEnd = code888.protocol.types.sdkToolUseEnd;
  sdkMessageEnd = code888.protocol.types.sdkMessageEnd;
  sdkError = code888.protocol.types.sdkError;
  cpAlwaysStop = code888.protocol.types.cpAlwaysStop;
  cpAlwaysContinue = code888.protocol.types.cpAlwaysContinue;
  cpAsk = code888.protocol.types.cpAsk;

// —— 构造门面（types）——
function MakeTextPart(const AText: string): TPart; inline;
function MakeThinkingPart(const AText: string): TPart; inline;
function MakeImagePart(const AImageRef: string): TPart; inline;
function MakeToolUsePart(const ACall: TToolCall): TPart; inline;
function MakeToolResultPart(const ARes: TToolResult): TPart; inline;
function MakeTextMessage(const AId: string; ARole: TMessageRole;
  const AText: string): TMessage; inline;
function TryMakeTextMessage(const AId, ARole, AText: string;
  out M: TMessage; out Err: string): Boolean; inline;
function MakeMessage(const AId: string; ARole: TMessageRole;
  const AParts: array of TPart): TMessage; inline;
function AppendPart(var M: TMessage; const P: TPart): Integer; inline;
function MakeEvent(const AId, ATs, ASource, AKind: string;
  const APayload: TOwnedJson): TEvent; inline;
function MakeToolCall(const AId, AName: string; const AInput: TOwnedJson;
  AStatus: TToolStatus): TToolCall; inline;
function MakeToolResultOkJson(const AId: string;
  const AOutput: TOwnedJson): TToolResult; inline;
function MakeToolResultOkText(const AId, AText: string): TToolResult; inline;
function MakeToolResultError(const AId: string; AStage: TErrorStage;
  const AMsg: string): TToolResult; inline;
function MakeToolSpec(const AName, ADescription: string;
  const AInputSchema: TOwnedJson; AClass: TPermissionClass;
  ASide: TSideEffect): TToolSpec; inline;
function MakeToolSpecEx(const AName, ADescription: string;
  const AInputSchema: TOwnedJson; AClass: TPermissionClass;
  ASide: TSideEffect; AExposure: TToolExposure): TToolSpec; inline;
function MakeToolSpecCap(const AName, ADescription: string;
  const AInputSchema: TOwnedJson; AClass: TPermissionClass;
  ASide: TSideEffect; AExposure: TToolExposure;
  const ACapabilities: TToolCapabilities): TToolSpec; inline;
function MakeApprovalKey(const AToolName, AInputJson: string): string; inline;
function ApprovalStoreHas(const Store: TApprovalStore;
  const AKey: string; out AApproved: Boolean): Boolean; inline;
function ApprovalStorePut(var Store: TApprovalStore;
  const AKey: string; AApproved: Boolean): Boolean; inline;
{ F-F：always 沉淀转发（4096 有界，满则 False）。 }
function ApprovalStorePutAlways(var Store: TApprovalStore;
  const AKey: string; AApproved: Boolean): Boolean; inline;
function ApprovalStoreAlwaysKeys(const Store: TApprovalStore):
  TApprovalKeyArray; inline;
function ApprovalStoreDelete(var Store: TApprovalStore;
  const AKey: string): Boolean; inline;
function ApprovalStoreClearAlways(var Store: TApprovalStore): Integer; inline;
function ApprovalStoreMirrorAlways(var Store: TApprovalStore;
  const AKeys: array of string): Boolean; inline;
function ApprovalStoreClearAlwaysAt(var Store: TApprovalStore;
  AIndex: Integer): Integer; inline;
function ApprovalStoreClearAlwaysAtEx(var Store: TApprovalStore;
  AIndex: Integer; out AOk: Boolean): Integer; inline;
function ApprovalStoreClearAlwaysAtNamed(var Store: TApprovalStore;
  AIndex: Integer; out AOk: Boolean; out AKey: string): Integer; inline;
function EmptyApprovalStore: TApprovalStore; inline;
function EmptyUsage: TTokenUsage; inline;
function EmptyBudget: TBudget; inline;
function EmptyOwnedJsonObject: TOwnedJson; inline;
function PartKindToStr(K: TPartKind): string; inline;
function TryStrToPartKind(const S: string; out K: TPartKind): Boolean; inline;
function PartKindName(const K: TPartKind): string; inline;
function RoleToStr(R: TMessageRole): string; inline;
function TryStrToRole(const S: string; out R: TMessageRole): Boolean; inline;
function UnknownRoleText(const ARole: string): string; inline;
function PhaseToStr(P: TMessagePhase): string; inline;
function TryStrToPhase(const S: string; out P: TMessagePhase): Boolean; inline;
function StreamDeltaKindToStr(K: TStreamDeltaKind): string; inline;
function TryStrToStreamDeltaKind(const S: string;
  out K: TStreamDeltaKind): Boolean; inline;
function FinishReasonToStr(R: TFinishReason): string; inline;
function TryStrToFinishReason(const S: string; out R: TFinishReason): Boolean; inline;
function StreamDeltasContentFiltered(
  const ADeltas: array of TStreamDelta): Boolean; inline;
function StreamDeltasTruncated(
  const ADeltas: array of TStreamDelta): Boolean; inline;
function StreamDeltasFinalFinish(
  const ADeltas: array of TStreamDelta): TFinishReason; inline;
function ToolStatusToStr(S: TToolStatus): string; inline;
function TryStrToToolStatus(const S: string; out St: TToolStatus): Boolean; inline;
function PermissionClassToStr(C: TPermissionClass): string; inline;
function TryStrToPermissionClass(const S: string;
  out C: TPermissionClass): Boolean; inline;
function ToolResultBodyKindToStr(K: TToolResultBodyKind): string; inline;
function TryStrToToolResultBodyKind(const S: string;
  out K: TToolResultBodyKind): Boolean; inline;
function SideEffectToStr(S: TSideEffect): string; inline;
function TryStrToSideEffect(const S: string; out Se: TSideEffect): Boolean; inline;
function ToolExposureToStr(E: TToolExposure): string; inline;
function TryStrToToolExposure(const S: string; out E: TToolExposure): Boolean; inline;
function DefaultToolCapabilities: TToolCapabilities; inline;
function DefaultCompactKnobs: TCompactKnobs; inline;
function ErrorStagePrefix(Stage: TErrorStage): string; inline;
function ErrorHasStagePrefix(const Err: string): Boolean; inline;
function CollectToolUses(const M: TMessage): TToolCallArray; inline;
function CollectToolResults(const M: TMessage): TToolResultArray; inline;
function PermissionClassAllowsParallel(C: TPermissionClass): Boolean; inline;
function VisibleOutputTokens(const U: TTokenUsage): Int64; inline;
function IsStableEventKind(const Kind: string): Boolean; inline;

// —— 校验门面（validate）——
function IsValidOwnedJson(const S: TOwnedJson): Boolean; inline;
function ValidateOwnedJson(const S: TOwnedJson; out Err: string): Boolean; inline;
function ValidatePart(const P: TPart; out Err: string): Boolean; inline;
function ValidateMessage(const M: TMessage; out Err: string): Boolean; inline;
function ValidateEvent(const E: TEvent; out Err: string): Boolean; inline;
function ValidateToolCall(const C: TToolCall; out Err: string): Boolean; inline;
function ValidateToolResult(const R: TToolResult; out Err: string): Boolean; inline;
function ValidateToolSpec(const S: TToolSpec; out Err: string): Boolean; inline;
function ValidateStreamDelta(const D: TStreamDelta; out Err: string): Boolean; inline;
function ValidateUsageSoft(const U: TTokenUsage; out Warn: string): Boolean; inline;

// —— 折叠门面（fold）——
function InitAssistantBuild: TAssistantBuild; inline;
function ApplyStreamDelta(var B: TAssistantBuild; const D: TStreamDelta;
  out Err: string): Boolean; inline;
function FinishAssistantMessage(const B: TAssistantBuild; const AId: string;
  out M: TMessage; out Err: string): Boolean; inline;
function FoldStreamDeltas(const Deltas: array of TStreamDelta;
  const AId: string; out M: TMessage; out Err: string;
  AThinkMs: Int64 = 0): Boolean; overload; inline;
function FoldStreamDeltas(const Deltas: array of TStreamDelta;
  const AId: string; out M: TMessage; out Err: string;
  const AThinkMsList: TInt64Array): Boolean; overload; inline;
{ R-B82 MC2b：取消半截折叠（安全前缀；见 fold 单元注释）。 }
function FoldStreamDeltasPartial(const Deltas: array of TStreamDelta;
  const AId: string; out M: TMessage; out Err: string): Boolean; inline;
function StreamDeltasTransportBroken(
  const ADeltas: array of TStreamDelta): Boolean; inline;

// —— 编解码门面（codec）——
function ToolCapabilitiesToJSON(const C: TToolCapabilities): string; inline;
function TryToolCapabilitiesFromJSON(const Json: string;
  out C: TToolCapabilities): Boolean; inline;
function MessageToJSON(const M: TMessage): string; inline;
function TryMessageFromJSON(const Json: string; out M: TMessage;
  out Err: string): Boolean; inline;
function PartToJSON(const P: TPart): string; inline;
function TryPartFromJSON(const Json: string; out P: TPart;
  out Err: string): Boolean; inline;
function EventToJSON(const E: TEvent): string; inline;
function TryEventFromJSON(const Json: string; out E: TEvent;
  out Err: string): Boolean; inline;
{ T-11 装载热路视图入口（零中间串）：语义与 *FromJSON 逐字段同，仅解码器
  直吃 view，省去 `TStringView.FromStr` 包装；有界差见 codec 头注。 }
function TryMessageFromView(const Json: TStringView; out M: TMessage;
  out Err: string): Boolean; inline;
function TryEventFromView(const Line: TStringView; out E: TEvent;
  out Err: string): Boolean; inline;
function TryEventEnvelopeFromView(const Line: TStringView;
  out AEnv: TEventEnvelopeView; out Err: string): Boolean; inline;
function StreamDeltaToJSON(const D: TStreamDelta): string; inline;
function TryStreamDeltaFromJSON(const Json: string; out D: TStreamDelta;
  out Err: string): Boolean; inline;
function ToolSpecToJSON(const S: TToolSpec): string; inline;
function TryToolSpecFromJSON(const Json: string; out S: TToolSpec;
  out Err: string): Boolean; inline;
function ToolCallToJSON(const C: TToolCall): string; inline;
function ToolResultToJSON(const R: TToolResult): string; inline;
function MakeMessageAppendedEvent(const AId, ATs, ASource: string;
  const M: TMessage): TEvent; inline;
function MakeSessionStateEvent(const AId, ATs, ASource, AStateJson: string): TEvent; inline;

implementation

function MakeTextPart(const AText: string): TPart;
begin
  Result := code888.protocol.types.MakeTextPart(AText);
end;

function MakeThinkingPart(const AText: string): TPart;
begin
  Result := code888.protocol.types.MakeThinkingPart(AText);
end;

function MakeImagePart(const AImageRef: string): TPart;
begin
  Result := code888.protocol.types.MakeImagePart(AImageRef);
end;

function MakeToolUsePart(const ACall: TToolCall): TPart;
begin
  Result := code888.protocol.types.MakeToolUsePart(ACall);
end;

function MakeToolResultPart(const ARes: TToolResult): TPart;
begin
  Result := code888.protocol.types.MakeToolResultPart(ARes);
end;

function MakeTextMessage(const AId: string; ARole: TMessageRole;
  const AText: string): TMessage;
begin
  Result := code888.protocol.types.MakeTextMessage(AId, ARole, AText);
end;

function TryMakeTextMessage(const AId, ARole, AText: string;
  out M: TMessage; out Err: string): Boolean;
begin
  Result := code888.protocol.types.TryMakeTextMessage(AId, ARole, AText, M, Err);
end;

function MakeMessage(const AId: string; ARole: TMessageRole;
  const AParts: array of TPart): TMessage;
begin
  Result := code888.protocol.types.MakeMessage(AId, ARole, AParts);
end;

function AppendPart(var M: TMessage; const P: TPart): Integer;
begin
  Result := code888.protocol.types.AppendPart(M, P);
end;

function MakeEvent(const AId, ATs, ASource, AKind: string;
  const APayload: TOwnedJson): TEvent;
begin
  Result := code888.protocol.types.MakeEvent(AId, ATs, ASource, AKind, APayload);
end;

function MakeToolCall(const AId, AName: string; const AInput: TOwnedJson;
  AStatus: TToolStatus): TToolCall;
begin
  Result := code888.protocol.types.MakeToolCall(AId, AName, AInput, AStatus);
end;

function MakeToolResultOkJson(const AId: string;
  const AOutput: TOwnedJson): TToolResult;
begin
  Result := code888.protocol.types.MakeToolResultOkJson(AId, AOutput);
end;

function MakeToolResultOkText(const AId, AText: string): TToolResult;
begin
  Result := code888.protocol.types.MakeToolResultOkText(AId, AText);
end;

function MakeToolResultError(const AId: string; AStage: TErrorStage;
  const AMsg: string): TToolResult;
begin
  Result := code888.protocol.types.MakeToolResultError(AId, AStage, AMsg);
end;

function MakeToolSpec(const AName, ADescription: string;
  const AInputSchema: TOwnedJson; AClass: TPermissionClass;
  ASide: TSideEffect): TToolSpec;
begin
  Result := code888.protocol.types.MakeToolSpec(AName, ADescription, AInputSchema, AClass, ASide);
end;

function MakeToolSpecEx(const AName, ADescription: string;
  const AInputSchema: TOwnedJson; AClass: TPermissionClass;
  ASide: TSideEffect; AExposure: TToolExposure): TToolSpec;
begin
  Result := code888.protocol.types.MakeToolSpecEx(AName, ADescription, AInputSchema, AClass, ASide, AExposure);
end;

function MakeToolSpecCap(const AName, ADescription: string;
  const AInputSchema: TOwnedJson; AClass: TPermissionClass;
  ASide: TSideEffect; AExposure: TToolExposure;
  const ACapabilities: TToolCapabilities): TToolSpec;
begin
  Result := code888.protocol.types.MakeToolSpecCap(AName, ADescription, AInputSchema, AClass, ASide, AExposure, ACapabilities);
end;

function MakeApprovalKey(const AToolName, AInputJson: string): string;
begin
  Result := code888.protocol.types.MakeApprovalKey(AToolName, AInputJson);
end;

function ApprovalStoreHas(const Store: TApprovalStore;
  const AKey: string; out AApproved: Boolean): Boolean;
begin
  Result := code888.protocol.types.ApprovalStoreHas(Store, AKey, AApproved);
end;

function ApprovalStorePut(var Store: TApprovalStore;
  const AKey: string; AApproved: Boolean): Boolean;
begin
  Result := code888.protocol.types.ApprovalStorePut(Store, AKey, AApproved);
end;

function ApprovalStorePutAlways(var Store: TApprovalStore;
  const AKey: string; AApproved: Boolean): Boolean;
begin
  Result := code888.protocol.types.ApprovalStorePutAlways(Store, AKey, AApproved);
end;

function ApprovalStoreAlwaysKeys(const Store: TApprovalStore):
  TApprovalKeyArray;
begin
  Result := code888.protocol.types.ApprovalStoreAlwaysKeys(Store);
end;

function ApprovalStoreDelete(var Store: TApprovalStore;
  const AKey: string): Boolean;
begin
  Result := code888.protocol.types.ApprovalStoreDelete(Store, AKey);
end;

function ApprovalStoreClearAlways(var Store: TApprovalStore): Integer;
begin
  Result := code888.protocol.types.ApprovalStoreClearAlways(Store);
end;

function ApprovalStoreMirrorAlways(var Store: TApprovalStore;
  const AKeys: array of string): Boolean;
begin
  Result := code888.protocol.types.ApprovalStoreMirrorAlways(Store, AKeys);
end;

function ApprovalStoreClearAlwaysAt(var Store: TApprovalStore;
  AIndex: Integer): Integer;
begin
  Result := code888.protocol.types.ApprovalStoreClearAlwaysAt(Store, AIndex);
end;

function ApprovalStoreClearAlwaysAtEx(var Store: TApprovalStore;
  AIndex: Integer; out AOk: Boolean): Integer;
begin
  Result := code888.protocol.types.ApprovalStoreClearAlwaysAtEx(Store, AIndex,
    AOk);
end;

function ApprovalStoreClearAlwaysAtNamed(var Store: TApprovalStore;
  AIndex: Integer; out AOk: Boolean; out AKey: string): Integer;
begin
  Result := code888.protocol.types.ApprovalStoreClearAlwaysAtNamed(Store,
    AIndex, AOk, AKey);
end;

function EmptyApprovalStore: TApprovalStore;
begin
  Result := code888.protocol.types.EmptyApprovalStore;
end;

function EmptyUsage: TTokenUsage;
begin
  Result := code888.protocol.types.EmptyUsage;
end;

function EmptyBudget: TBudget;
begin
  Result := code888.protocol.types.EmptyBudget;
end;

function EmptyOwnedJsonObject: TOwnedJson;
begin
  Result := code888.protocol.types.EmptyOwnedJsonObject;
end;

function PartKindToStr(K: TPartKind): string;
begin
  Result := code888.protocol.types.PartKindToStr(K);
end;

function TryStrToPartKind(const S: string; out K: TPartKind): Boolean;
begin
  Result := code888.protocol.types.TryStrToPartKind(S, K);
end;

function PartKindName(const K: TPartKind): string;
begin
  Result := code888.protocol.types.PartKindName(K);
end;

function RoleToStr(R: TMessageRole): string;
begin
  Result := code888.protocol.types.RoleToStr(R);
end;

function TryStrToRole(const S: string; out R: TMessageRole): Boolean;
begin
  Result := code888.protocol.types.TryStrToRole(S, R);
end;

function UnknownRoleText(const ARole: string): string;
begin
  Result := code888.protocol.types.UnknownRoleText(ARole);
end;

function PhaseToStr(P: TMessagePhase): string;
begin
  Result := code888.protocol.types.PhaseToStr(P);
end;

function TryStrToPhase(const S: string; out P: TMessagePhase): Boolean;
begin
  Result := code888.protocol.types.TryStrToPhase(S, P);
end;

function StreamDeltaKindToStr(K: TStreamDeltaKind): string;
begin
  Result := code888.protocol.types.StreamDeltaKindToStr(K);
end;

function TryStrToStreamDeltaKind(const S: string;
  out K: TStreamDeltaKind): Boolean;
begin
  Result := code888.protocol.types.TryStrToStreamDeltaKind(S, K);
end;

function FinishReasonToStr(R: TFinishReason): string;
begin
  Result := code888.protocol.types.FinishReasonToStr(R);
end;

function StreamDeltasContentFiltered(
  const ADeltas: array of TStreamDelta): Boolean;
begin
  Result := code888.protocol.types.StreamDeltasContentFiltered(ADeltas);
end;

function StreamDeltasTruncated(
  const ADeltas: array of TStreamDelta): Boolean;
begin
  Result := code888.protocol.types.StreamDeltasTruncated(ADeltas);
end;

function StreamDeltasFinalFinish(
  const ADeltas: array of TStreamDelta): TFinishReason;
begin
  Result := code888.protocol.types.StreamDeltasFinalFinish(ADeltas);
end;

function TryStrToFinishReason(const S: string; out R: TFinishReason): Boolean;
begin
  Result := code888.protocol.types.TryStrToFinishReason(S, R);
end;

function ToolStatusToStr(S: TToolStatus): string;
begin
  Result := code888.protocol.types.ToolStatusToStr(S);
end;

function TryStrToToolStatus(const S: string; out St: TToolStatus): Boolean;
begin
  Result := code888.protocol.types.TryStrToToolStatus(S, St);
end;

function PermissionClassToStr(C: TPermissionClass): string;
begin
  Result := code888.protocol.types.PermissionClassToStr(C);
end;

function TryStrToPermissionClass(const S: string;
  out C: TPermissionClass): Boolean;
begin
  Result := code888.protocol.types.TryStrToPermissionClass(S, C);
end;

function ToolResultBodyKindToStr(K: TToolResultBodyKind): string;
begin
  Result := code888.protocol.types.ToolResultBodyKindToStr(K);
end;

function TryStrToToolResultBodyKind(const S: string;
  out K: TToolResultBodyKind): Boolean;
begin
  Result := code888.protocol.types.TryStrToToolResultBodyKind(S, K);
end;

function SideEffectToStr(S: TSideEffect): string;
begin
  Result := code888.protocol.types.SideEffectToStr(S);
end;

function TryStrToSideEffect(const S: string; out Se: TSideEffect): Boolean;
begin
  Result := code888.protocol.types.TryStrToSideEffect(S, Se);
end;

function ToolExposureToStr(E: TToolExposure): string;
begin
  Result := code888.protocol.types.ToolExposureToStr(E);
end;

function TryStrToToolExposure(const S: string; out E: TToolExposure): Boolean;
begin
  Result := code888.protocol.types.TryStrToToolExposure(S, E);
end;

function DefaultToolCapabilities: TToolCapabilities;
begin
  Result := code888.protocol.types.DefaultToolCapabilities;
end;

function DefaultCompactKnobs: TCompactKnobs;
begin
  Result := code888.protocol.types.DefaultCompactKnobs;
end;

function ErrorStagePrefix(Stage: TErrorStage): string;
begin
  Result := code888.protocol.types.ErrorStagePrefix(Stage);
end;

function ErrorHasStagePrefix(const Err: string): Boolean;
begin
  Result := code888.protocol.types.ErrorHasStagePrefix(Err);
end;

function CollectToolUses(const M: TMessage): TToolCallArray;
begin
  Result := code888.protocol.types.CollectToolUses(M);
end;

function CollectToolResults(const M: TMessage): TToolResultArray;
begin
  Result := code888.protocol.types.CollectToolResults(M);
end;

function PermissionClassAllowsParallel(C: TPermissionClass): Boolean;
begin
  Result := code888.protocol.types.PermissionClassAllowsParallel(C);
end;

function VisibleOutputTokens(const U: TTokenUsage): Int64;
begin
  Result := code888.protocol.types.VisibleOutputTokens(U);
end;

function IsStableEventKind(const Kind: string): Boolean;
begin
  Result := code888.protocol.types.IsStableEventKind(Kind);
end;

function IsValidOwnedJson(const S: TOwnedJson): Boolean;
begin
  Result := code888.protocol.validate.IsValidOwnedJson(S);
end;

function ValidateOwnedJson(const S: TOwnedJson; out Err: string): Boolean;
begin
  Result := code888.protocol.validate.ValidateOwnedJson(S, Err);
end;

function ValidatePart(const P: TPart; out Err: string): Boolean;
begin
  Result := code888.protocol.validate.ValidatePart(P, Err);
end;

function ValidateMessage(const M: TMessage; out Err: string): Boolean;
begin
  Result := code888.protocol.validate.ValidateMessage(M, Err);
end;

function ValidateEvent(const E: TEvent; out Err: string): Boolean;
begin
  Result := code888.protocol.validate.ValidateEvent(E, Err);
end;

function ValidateToolCall(const C: TToolCall; out Err: string): Boolean;
begin
  Result := code888.protocol.validate.ValidateToolCall(C, Err);
end;

function ValidateToolResult(const R: TToolResult; out Err: string): Boolean;
begin
  Result := code888.protocol.validate.ValidateToolResult(R, Err);
end;

function ValidateToolSpec(const S: TToolSpec; out Err: string): Boolean;
begin
  Result := code888.protocol.validate.ValidateToolSpec(S, Err);
end;

function ValidateStreamDelta(const D: TStreamDelta; out Err: string): Boolean;
begin
  Result := code888.protocol.validate.ValidateStreamDelta(D, Err);
end;

function ValidateUsageSoft(const U: TTokenUsage; out Warn: string): Boolean;
begin
  Result := code888.protocol.validate.ValidateUsageSoft(U, Warn);
end;

function InitAssistantBuild: TAssistantBuild;
begin
  Result := code888.protocol.fold.InitAssistantBuild;
end;

function ApplyStreamDelta(var B: TAssistantBuild; const D: TStreamDelta;
  out Err: string): Boolean;
begin
  Result := code888.protocol.fold.ApplyStreamDelta(B, D, Err);
end;

function FinishAssistantMessage(const B: TAssistantBuild; const AId: string;
  out M: TMessage; out Err: string): Boolean;
begin
  Result := code888.protocol.fold.FinishAssistantMessage(B, AId, M, Err);
end;

function FoldStreamDeltas(const Deltas: array of TStreamDelta;
  const AId: string; out M: TMessage; out Err: string;
  AThinkMs: Int64 = 0): Boolean;
begin
  Result := code888.protocol.fold.FoldStreamDeltas(Deltas, AId, M, Err, AThinkMs);
end;

function FoldStreamDeltas(const Deltas: array of TStreamDelta;
  const AId: string; out M: TMessage; out Err: string;
  const AThinkMsList: TInt64Array): Boolean;
begin
  Result := code888.protocol.fold.FoldStreamDeltas(Deltas, AId, M, Err, AThinkMsList);
end;

function StreamDeltasTransportBroken(
  const ADeltas: array of TStreamDelta): Boolean;
begin
  Result := code888.protocol.fold.StreamDeltasTransportBroken(ADeltas);
end;

{ R-B82：取消半截折叠（安全前缀；工具不入、空白拒绝、Cancelled=True）。 }
function FoldStreamDeltasPartial(const Deltas: array of TStreamDelta;
  const AId: string; out M: TMessage; out Err: string): Boolean;
begin
  Result := code888.protocol.fold.FoldStreamDeltasPartial(Deltas, AId, M, Err);
end;

function ToolCapabilitiesToJSON(const C: TToolCapabilities): string;
begin
  Result := code888.protocol.codec.ToolCapabilitiesToJSON(C);
end;

function TryToolCapabilitiesFromJSON(const Json: string;
  out C: TToolCapabilities): Boolean;
begin
  Result := code888.protocol.codec.TryToolCapabilitiesFromJSON(Json, C);
end;

function MessageToJSON(const M: TMessage): string;
begin
  Result := code888.protocol.codec.MessageToJSON(M);
end;

function TryMessageFromJSON(const Json: string; out M: TMessage;
  out Err: string): Boolean;
begin
  Result := code888.protocol.codec.TryMessageFromJSON(Json, M, Err);
end;

function PartToJSON(const P: TPart): string;
begin
  Result := code888.protocol.codec.PartToJSON(P);
end;

function TryPartFromJSON(const Json: string; out P: TPart;
  out Err: string): Boolean;
begin
  Result := code888.protocol.codec.TryPartFromJSON(Json, P, Err);
end;

function EventToJSON(const E: TEvent): string;
begin
  Result := code888.protocol.codec.EventToJSON(E);
end;

function TryEventFromJSON(const Json: string; out E: TEvent;
  out Err: string): Boolean;
begin
  Result := code888.protocol.codec.TryEventFromJSON(Json, E, Err);
end;

function TryMessageFromView(const Json: TStringView; out M: TMessage;
  out Err: string): Boolean;
begin
  Result := code888.protocol.codec.TryMessageFromView(Json, M, Err);
end;

function TryEventFromView(const Line: TStringView; out E: TEvent;
  out Err: string): Boolean;
begin
  Result := code888.protocol.codec.TryEventFromView(Line, E, Err);
end;

function TryEventEnvelopeFromView(const Line: TStringView;
  out AEnv: TEventEnvelopeView; out Err: string): Boolean;
begin
  Result := code888.protocol.codec.TryEventEnvelopeFromView(Line, AEnv, Err);
end;

function StreamDeltaToJSON(const D: TStreamDelta): string;
begin
  Result := code888.protocol.codec.StreamDeltaToJSON(D);
end;

function TryStreamDeltaFromJSON(const Json: string; out D: TStreamDelta;
  out Err: string): Boolean;
begin
  Result := code888.protocol.codec.TryStreamDeltaFromJSON(Json, D, Err);
end;

function ToolSpecToJSON(const S: TToolSpec): string;
begin
  Result := code888.protocol.codec.ToolSpecToJSON(S);
end;

function TryToolSpecFromJSON(const Json: string; out S: TToolSpec;
  out Err: string): Boolean;
begin
  Result := code888.protocol.codec.TryToolSpecFromJSON(Json, S, Err);
end;

function ToolCallToJSON(const C: TToolCall): string;
begin
  Result := code888.protocol.codec.ToolCallToJSON(C);
end;

function ToolResultToJSON(const R: TToolResult): string;
begin
  Result := code888.protocol.codec.ToolResultToJSON(R);
end;

function MakeMessageAppendedEvent(const AId, ATs, ASource: string;
  const M: TMessage): TEvent;
begin
  Result := code888.protocol.codec.MakeMessageAppendedEvent(AId, ATs, ASource, M);
end;

function MakeSessionStateEvent(const AId, ATs, ASource, AStateJson: string): TEvent;
begin
  Result := code888.protocol.codec.MakeSessionStateEvent(AId, ATs, ASource, AStateJson);
end;

end.
