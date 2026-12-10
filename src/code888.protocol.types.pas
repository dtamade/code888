unit code888.protocol.types;
{**
 * protocol.types — 域类型 + 常量 + 纯构造 + 枚举编解码 + 派生投影。
 * 最底层：零 code888 依赖，无 JSON 解析（校验/编解码在兄弟单元）。
 * 外部仍经 code888.protocol 门面消费，本单元为新代码直用落点。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.text.view;

const
  { P0 稳定 Event kind }
  EK_MESSAGE_APPENDED     = 'message_appended';
  EK_TOOL_CALL_UPDATED    = 'tool_call_updated';
  EK_TOOL_RESULT_APPENDED = 'tool_result_appended';
  EK_META_COMPACTED       = 'meta_compacted';
  { F05a：压缩事务三事件（start → summary → end；meta_compacted 仍是终裁决） }
  EK_COMPACTION_START     = 'compaction_start';
  EK_COMPACTION_SUMMARY   = 'compaction_summary';
  EK_COMPACTION_END       = 'compaction_end';
  { F03：回合终态代数事件（reason 保留原收尾词，outcome 为纯函数结果）。 }
  EK_TURN_OUTCOME         = 'turn_outcome';
  { F02：工具授权收据（前置裁决；denial 分类/来源/规则）。 }
  EK_TOOL_RECEIPT         = 'tool_receipt';
  { A05：每轮 usage/cost 增量（预算桶相位；未知 usage 显式 unknown）。 }
  EK_USAGE_UPDATED        = 'usage_update';
  EK_BUDGET_UPDATED       = 'budget_updated';
  { M8 ②: 预算低余量前置警告（仅警告不保证后继 exhausted 落轨；
    budget_exhausted 保持 hook-only，不进稳定集） }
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
  { D 章 T4：调度审计（只审计不恢复；shed/队列满具名拒绝 + 通道峰值刷新；
    append-only 事件轨，重启席位重建、排队位不恢复；
    枚举末尾追加，wire 兼容）。
    载荷形状（调用方经 JsonBuilder 构造，不拼串；键固定）：
    sched_shed = {channel, reason, running, queued, peak, waitMs}；
    sched_peak = {channel, peak, running}。 }
  EK_SCHED_SHED           = 'sched_shed';
  EK_SCHED_PEAK           = 'sched_peak';
  { E-T7：工作流 journal 落轨（调用方经 runtime.workflow
    WorkflowJournalToEventPayload 构造载荷后 AppendEvent；只审计不恢复；
    枚举末尾追加，wire 兼容）。 }
  EK_WORKFLOW_JOURNAL     = 'workflow_journal';

  JSON_EMPTY_OBJECT = '{}';
  { R924：坏工具参数的具名原因（fold 写入 InputError，runtime 拼 tool_input_invalid）。 }
  TOOL_INPUT_INVALID_JSON_REASON = 'arguments are not valid JSON';
  { R925：message_end 时 tool_use 仍未闭合（截断/输出上限）的具名原因。 }
  TOOL_INPUT_INCOMPLETE_REASON =
    'tool call arguments were not completed (stream ended before tool_use_end)';
  TOOL_INPUT_LENGTH_REASON =
    'tool call arguments were not completed before the output token limit; ' +
    'break large payloads into smaller calls';
  { R927：provider 内容过滤终态的具名原因/文面（runtime 主 turn 与
    subagent 共用；三仓均把 content filter 当失败而非正常停止）。 }
  TURN_CONTENT_FILTER_REASON = 'content_filter';
  TURN_CONTENT_FILTER_TEXT =
    'provider blocked the response (content_filter)';
  { R929：输出长度截断终态的具名原因/文面（主 turn/subagent/压缩共用；
    三家均不把 text-only Length 当正常完成：codex 发 stream error、
    grok LengthPolicy 默认 Fail、opencode 继续两次后 output-limit 失败）。 }
  TURN_TRUNCATED_REASON = 'length';
  TURN_TRUNCATED_TEXT =
    'provider output was truncated at the token limit (length)';

type
  { Owned JSON 文本（对象/数组/标量均可）。空串 = 未设置；赋值即引用持有，须经 validate 门控。 }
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

  { D2-T4b：工具 lane 显式声明（protocol 层枚举，调度层 TSchedChannel
    经 ToolLaneToChannel 1:1 翻译；枚举分置避免 protocol→runtime
    依赖倒置，翻译函数单源在 sched）。 }
  TToolLane = (tlInherit, tlAgent, tlFile, tlExec, tlNet, tlMedia, tlMeta);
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
    Streamable: Boolean;    { 支持进度流式（工具进度流，与 MCP 传输 Streamable HTTP 无关，见 X8-G30；禁以本位当传输落地证据） }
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
    { R924：模型参数原文不是合法 JSON 时的具名原因（fold 边界写入，
      Input 已换成 '{}' 以保证会话事件与 provider 请求仍是合法 JSON）。
      空=无错误。provider 请求只读 Input，本字段仅 runtime 消费。 }
    InputError: string;
    Status: TToolStatus;
  end;

  TFileChangeAction = (fcaCreate, fcaUpdate, fcaDelete);
  TFileChange = record
    Path: string;
    Action: TFileChangeAction;
    OldKnown, NewKnown: Boolean;
    OldText, NewText: string;
    Truncated: Boolean;
  end;
  TFileChanges = record
    Files: array of TFileChange;
    Omitted: Integer;
  end;

  TToolResult = record
    Id: string;
    Ok: Boolean;
    BodyKind: TToolResultBodyKind;
    Output: TOwnedJson;  { trbJson }
    Text: string;        { trbText }
    Error: string;       { Ok=false / trbError；须含阶段前缀 }
    FileChanges: TOwnedJson; { Immutable display facts; empty = absent. }
  end;

  TToolSpec = record
    Name: string;
    Description: string;
    Input: TOwnedJson;   { JSON Schema 对象 }
    Class_: TPermissionClass;
    SideEffect: TSideEffect;
    Exposure: TToolExposure;  { S6: 默认 teDirect }
    Capabilities: TToolCapabilities;  { S8: 默认 DefaultToolCapabilities }
    { D2-T4b（2026-10-08）：注册表显式 lane。tlInherit=未声明，
      调度经 SchedChannelOf 启发回落（零行为变化）；其余值=人工 truth，
      调度经 SchedChannelOfSpec 优先采用。记录零初始化即 tlInherit，
      MakeToolSpec 系逐字段赋值，旧构造语义不变；非 wire 字段，
      LLM 规格序列化只读 Name/Description/Input。 }
    Lane: TToolLane;
  end;

  TToolSpecArray = array of TToolSpec;

  TPart = record
    Kind: TPartKind;
    Text: string;
    ToolUse: TToolCall;
    ToolResult: TToolResult;
    ImageRef: string;
    DurationMs: Int64;  { K68：思考窗口时长（仅 pkThinking；0=未知——旧存档/无测量） }
    Metadata: TOwnedJson; { T-P9：不透明元数据（citations/safety/grounding；空=无） }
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
    { R-B82 MC2b：取消半截标记（用户取消/中断时保留的公开前缀消息）。
      additive：旧 payload 缺键按 False 解析；true 才写出（正常消息 wire
      逐字节不变）。标记跟消息走——跨轮次/重启都在，UI 从此读消息标记
      而非瞬态 State。 }
    Cancelled: Boolean;
  end;

  TTokenUsage = record
    InputTokens: Int64;
    OutputTokens: Int64;
    TotalTokens: Int64;
    NonCachedInputTokens: Int64;
    CacheReadInputTokens: Int64;
    CacheWriteInputTokens: Int64;
    ReasoningTokens: Int64;
    CostNanos: Int64; { T-P9：计费纳单位（1USD=1e10；0=未知） }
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

  { T-11 装载折叠的种类判别：折叠 reducer 只关心这几族（其余一律忽略）。
    枚举化让流式装载免去每事件一次 Kind 串分配 + 五次串比较。 }
  TEventKindId = (ekiOther, ekiMessageAppended, ekiMetaCompacted,
    ekiCheckpointRolledBack, ekiSessionState, ekiWorkspaceChanged);

  TToolCallArray = array of TToolCall;
  TToolResultArray = array of TToolResult;

function EventKindIdOf(const AKind: string): TEventKindId;

{ ── 构造 ─────────────────────────────────────────────────────────────── }

procedure ClearToolCall(var C: TToolCall);
procedure ClearToolResult(var R: TToolResult);
procedure ClearPartPayload(var P: TPart);
function JsonObjOrEmpty(const S: TOwnedJson): TOwnedJson;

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
    Key: string;         { <tool_name>:<raw_input_json> 精确键，或 F-F always 前缀键 }
    Approved: Boolean;
    { F-F：always 沉淀标记（True=前缀键，False=精确键；缺省 False，精确匹配
      语义不变；前缀键仅命中 ExecAlwaysKey 派生键）。 }
    Always: Boolean;
  end;
  { R-B37：always 键列表（`/permissions` 驾驶舱；值序即表序）。 }
  TApprovalKeyArray = array of string;
  TApprovalStore = record
    Entries: array of TApprovalEntry;
  end;

function MakeApprovalKey(const AToolName, AInputJson: string): string;
{ P3-bptui：断点命中 ConfirmAsk 名形（此前单源于 server.breakpoint，
  现下沉协议词表单源：turn 侧发射、server 侧分流、TUI 侧渲染/键路
  三方同源；server 侧经别名保持名稳定，零行为差）。 }
const
  kBreakpointHitPrefix = '__breakpoint__:';
{ 断点命中判定（纯；起始保留前缀匹配，CONFIRM 种类单源：TUI 确认框
  双选项/键路吞 a/桥拒 Always 三方同判据；空串 False）。 }
function IsBreakpointHitTool(const ATool: string): Boolean;
{ 断点 Id 提取（纯；前缀后原文，确认框标题单源；非断点即 ''）。 }
function BreakpointHitIdOf(const ATool: string): string;
function ApprovalStoreHas(const Store: TApprovalStore;  const AKey: string; out AApproved: Boolean): Boolean;
function ApprovalStorePut(var Store: TApprovalStore;
  const AKey: string; AApproved: Boolean): Boolean;
{ F-F：always 沉淀 put（Always=True 记前缀键；4096 有界沿 server 审批注册表
  同哲学——满则返回 False，调用方 fail-closed，不静默丢旧决）。 }
function ApprovalStorePutAlways(var Store: TApprovalStore;
  const AKey: string; AApproved: Boolean): Boolean;
{ R-B37：always 键枚举/删除（`/permissions` 驾驶舱；纯函数，稳定序）。
  仅返回 Always=True 的条目（精确键不属 always 域）。 }
function ApprovalStoreAlwaysKeys(const Store: TApprovalStore):
  TApprovalKeyArray;
{ 按键删除（精确/前缀同形；不存在即 no-op）；返回是否删到。 }
function ApprovalStoreDelete(var Store: TApprovalStore;
  const AKey: string): Boolean;
{ 清空全部 always 键（保留精确键）；返回删除条数。 }
function ApprovalStoreClearAlways(var Store: TApprovalStore): Integer;
{ R-B42/R-B45：用给定键集整体替换 always 键（非 always 条目保留）。
  远端驾驶舱镜像语义单源——bridge 与门测共用同一实现，避免测试里
  重写一遍逻辑导致「测的是测试自己的拷贝」。
  **全成或全回滚**：非 always 条目数 + 键集长度超过 4096 时不改动
  Store 并返回 False（此前是写入到满表后静默丢余下键，得到一个既非
  远端也非本地的半镜像）。键集本身含重复时按后写覆盖（与
  ApprovalStorePutAlways 同语义），不额外消耗槽位。 }
function ApprovalStoreMirrorAlways(var Store: TApprovalStore;
  const AKeys: array of string): Boolean;
{ R-B44：按序号删除 always 键（1-based；0 = 全清），返回删除条数。
  序号语义与 `/permissions clear <n>` 一致（序 = ApprovalStoreAlwaysKeys
  的稳定序）。越界/0 以外坏值 → 0（调用方据此判失败）。
  原子面单源：调用方不得再按「读键表 → 删 → 写回」三步做。 }
function ApprovalStoreClearAlwaysAt(var Store: TApprovalStore;
  AIndex: Integer): Integer;
{ R-B46：可判别版本——AOk=False 表示「索引越界/非法」（与「删了 0 条」
  区分开；返回的删除条数在 AOk=True 时可用）。server/UI 需要给用户
  准确回执「没有第 n 条」而不是含糊的「没删掉」。 }
function ApprovalStoreClearAlwaysAtEx(var Store: TApprovalStore;
  AIndex: Integer; out AOk: Boolean): Integer;
{ R-B49：原子删除并带回被删键名——回执文案与实删项必然一致（此前
  「先读键表取名字、再单独删除」是两次锁获取，中间表变动会让文案
  与实际不符）。AIndex=0（全清）时 AKey 为空（无单一键名）。 }
function ApprovalStoreClearAlwaysAtNamed(var Store: TApprovalStore;
  AIndex: Integer; out AOk: Boolean; out AKey: string): Integer;
function EmptyApprovalStore: TApprovalStore;

{ S10: 审批回调——由上层提供，返回用户决策；B69 拒因通道：拒绝附理由
  时经 AFeedback 回传（''=无理由；批准/静默实现恒置 ''）。
  F-F always 通道：AAlways=True = 用户显式选择 always（同形免问沉淀，
  仅批准时有效，拒绝时调用方忽略）；不支持 always 的生产者恒置 False，
  缺省精确键行为不变（不静默升级）。 }
type
  TConfirmCallback = function(const AToolName, AReason: string;
    out AApproved: Boolean; out AFeedback: string;
    out AAlways: Boolean): Boolean;

function EmptyUsage: TTokenUsage;
function EmptyBudget: TBudget;
function EmptyOwnedJsonObject: TOwnedJson;

{ ── 名称 / 枚举 ──────────────────────────────────────────────────────── }

function PartKindToStr(K: TPartKind): string;
function TryStrToPartKind(const S: string; out K: TPartKind): Boolean;
{ T-11 装载热路：枚举名按原文字节切片直判（免每字段一次临时串）。
  字符串版一律转发到视图版——字面量集只有一份，改词单点。 }
function TryPartKindOfView(const S: TStringView; out K: TPartKind): Boolean;
function PartKindName(const K: TPartKind): string; { 别名：新代码用 PartKindToStr }

function RoleToStr(R: TMessageRole): string;
function TryStrToRole(const S: string; out R: TMessageRole): Boolean;
function TryRoleOfView(const S: TStringView; out R: TMessageRole): Boolean;
{ R715 未知 role 文案单源（types 一腿 + codec 一腿共两处手写，改词须两改；
  codec 已 uses types，零新依赖边；此处叶常量唯一文本环 + 纯函数，
  两腿同词消费，门测同词钉住）。 }
const
  kUnknownRolePrefix = 'unknown role: ';
function UnknownRoleText(const ARole: string): string;

function PhaseToStr(P: TMessagePhase): string;
function TryStrToPhase(const S: string; out P: TMessagePhase): Boolean;
function TryPhaseOfView(const S: TStringView; out P: TMessagePhase): Boolean;

function StreamDeltaKindToStr(K: TStreamDeltaKind): string;
function TryStrToStreamDeltaKind(const S: string;
  out K: TStreamDeltaKind): Boolean;

function FinishReasonToStr(R: TFinishReason): string;
function TryStrToFinishReason(const S: string; out R: TFinishReason): Boolean;

{ R927：折叠后流是否以 provider 内容过滤终态收束（最后一次 message_end
  的 FinishReason=frContentFilter）。runtime 主 turn 与 subagent 共用；
  无 message_end 返回 False（交给既有缺失终态路径处理）。 }
function StreamDeltasContentFiltered(
  const ADeltas: array of TStreamDelta): Boolean;
{ R929：最后一次 message_end 的终态（无 message_end = frUnknown）与
  长度截断判定单源；runtime 主 turn/subagent/压缩共用。 }
function StreamDeltasFinalFinish(
  const ADeltas: array of TStreamDelta): TFinishReason;
function StreamDeltasTruncated(
  const ADeltas: array of TStreamDelta): Boolean;

function ToolStatusToStr(S: TToolStatus): string;
function TryStrToToolStatus(const S: string; out St: TToolStatus): Boolean;
function TryToolStatusOfView(const S: TStringView; out St: TToolStatus): Boolean;

function PermissionClassToStr(C: TPermissionClass): string;
function TryStrToPermissionClass(const S: string;
  out C: TPermissionClass): Boolean;

function ToolResultBodyKindToStr(K: TToolResultBodyKind): string;
function TryStrToToolResultBodyKind(const S: string;
  out K: TToolResultBodyKind): Boolean;
function TryToolResultBodyKindOfView(const S: TStringView;
  out K: TToolResultBodyKind): Boolean;

function SideEffectToStr(S: TSideEffect): string;
function TryStrToSideEffect(const S: string; out Se: TSideEffect): Boolean;

{ S6: ToolExposure 编解码 }
function ToolExposureToStr(E: TToolExposure): string;
function TryStrToToolExposure(const S: string; out E: TToolExposure): Boolean;

function DefaultToolCapabilities: TToolCapabilities;

{ Wave 3 刀 9：压缩旋钮默认 }
function DefaultCompactKnobs: TCompactKnobs;

function ErrorStagePrefix(Stage: TErrorStage): string;
function ErrorHasStagePrefix(const Err: string): Boolean;

{ ── 派生 ─────────────────────────────────────────────────────────────── }

function CollectToolUses(const M: TMessage): TToolCallArray;
function CollectToolResults(const M: TMessage): TToolResultArray;
function PermissionClassAllowsParallel(C: TPermissionClass): Boolean;
function VisibleOutputTokens(const U: TTokenUsage): Int64;
function IsStableEventKind(const Kind: string): Boolean;

implementation

function EventKindIdOf(const AKind: string): TEventKindId;
begin
  if AKind = EK_MESSAGE_APPENDED then
    Result := ekiMessageAppended
  else if AKind = EK_META_COMPACTED then
    Result := ekiMetaCompacted
  else if AKind = EK_CHECKPOINT_ROLLED_BACK then
    Result := ekiCheckpointRolledBack
  else if AKind = EK_SESSION_STATE then
    Result := ekiSessionState
  else if AKind = EK_WORKSPACE_CHANGED then
    Result := ekiWorkspaceChanged
  else
    Result := ekiOther;
end;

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
  Result.CostNanos := 0;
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

function IsBreakpointHitTool(const ATool: string): Boolean;
begin
  Result := (ATool <> '') and
    (Copy(ATool, 1, Length(kBreakpointHitPrefix)) =
      kBreakpointHitPrefix);
end;

function BreakpointHitIdOf(const ATool: string): string;
begin
  if not IsBreakpointHitTool(ATool) then
    Exit('');
  Result := Copy(ATool, Length(kBreakpointHitPrefix) + 1,
    Length(ATool));
end;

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
  { 4096 有界 fail-closed：与 ApprovalStorePutAlways 同值同语义（沿 server
    审批注册表满表 shed 哲学）；既有键更新在上已返回，此处仅新键受限。 }
  if Length(Store.Entries) >= 4096 then
    Exit(False);
  N := Length(Store.Entries);
  SetLength(Store.Entries, N + 1);
  Store.Entries[N].Key := AKey;
  Store.Entries[N].Approved := AApproved;
  Store.Entries[N].Always := False;
  Result := True;
end;

{ F-F：always 沉淀（4096 有界；满则 False fail-closed）。 }
function ApprovalStorePutAlways(var Store: TApprovalStore;
  const AKey: string; AApproved: Boolean): Boolean;
var
  I, N: Integer;
begin
  for I := 0 to High(Store.Entries) do
    if (Store.Entries[I].Key = AKey) and Store.Entries[I].Always then
    begin
      Store.Entries[I].Approved := AApproved;
      Exit(True);
    end;
  if Length(Store.Entries) >= 4096 then
    Exit(False);
  N := Length(Store.Entries);
  SetLength(Store.Entries, N + 1);
  Store.Entries[N].Key := AKey;
  Store.Entries[N].Approved := AApproved;
  Store.Entries[N].Always := True;
  Result := True;
end;

function ApprovalStoreAlwaysKeys(const Store: TApprovalStore):
  TApprovalKeyArray;
var
  I, N: Integer;
begin
  Result := nil;
  N := 0;
  for I := 0 to High(Store.Entries) do
    if Store.Entries[I].Always then
    begin
      System.SetLength(Result, N + 1);
      Result[N] := Store.Entries[I].Key;
      Inc(N);
    end;
end;

function ApprovalStoreDelete(var Store: TApprovalStore;
  const AKey: string): Boolean;
var
  I: Integer;
begin
  Result := False;
  if AKey = '' then
    Exit;
  for I := 0 to High(Store.Entries) do
    if Store.Entries[I].Key = AKey then
    begin
      System.Delete(Store.Entries, I, 1);
      Exit(True);
    end;
end;

function ApprovalStoreClearAlways(var Store: TApprovalStore): Integer;
var
  I: Integer;
begin
  Result := 0;
  for I := High(Store.Entries) downto 0 do
    if Store.Entries[I].Always then
    begin
      System.Delete(Store.Entries, I, 1);
      Inc(Result);
    end;
end;

function ApprovalStoreClearAlwaysAtEx(var Store: TApprovalStore;
  AIndex: Integer; out AOk: Boolean): Integer;
var
  LKeys: TApprovalKeyArray;
begin
  Result := 0;
  AOk := False;
  if AIndex = 0 then
  begin
    { 全清：空表也算成功（0 条），语义与 clear all 的幂等性一致。 }
    Result := ApprovalStoreClearAlways(Store);
    AOk := True;
    Exit;
  end;
  if AIndex < 1 then
    Exit;
  LKeys := ApprovalStoreAlwaysKeys(Store);
  if AIndex > System.Length(LKeys) then
    Exit;
  if ApprovalStoreDelete(Store, LKeys[AIndex - 1]) then
  begin
    Result := 1;
    AOk := True;
  end;
end;

function ApprovalStoreClearAlwaysAtNamed(var Store: TApprovalStore;
  AIndex: Integer; out AOk: Boolean; out AKey: string): Integer;
var
  LKeys: TApprovalKeyArray;
begin
  AKey := '';
  Result := 0;
  AOk := False;
  if AIndex = 0 then
  begin
    Result := ApprovalStoreClearAlways(Store);
    AOk := True;
    Exit;
  end;
  if AIndex < 1 then
    Exit;
  LKeys := ApprovalStoreAlwaysKeys(Store);
  if AIndex > System.Length(LKeys) then
    Exit;
  AKey := LKeys[AIndex - 1];
  if ApprovalStoreDelete(Store, AKey) then
  begin
    Result := 1;
    AOk := True;
  end
  else
    AKey := '';
end;

function ApprovalStoreClearAlwaysAt(var Store: TApprovalStore;
  AIndex: Integer): Integer;
var
  LOk: Boolean;
begin
  Result := ApprovalStoreClearAlwaysAtEx(Store, AIndex, LOk);
end;

function ApprovalStoreMirrorAlways(var Store: TApprovalStore;
  const AKeys: array of string): Boolean;
var
  LKeep: TApprovalStore;
  I: Integer;
begin
  Result := False;
  { R-B48：不做「先去重再预算」的 O(n²) 预扫描，改为**先写到副本再判**。
    LKeep 是临时副本，超限时直接丢弃、Store 一字未动（仍是全回滚），
    而重复键由 ApprovalStorePutAlways 的覆盖语义自然去重——预检与写入
    用同一套规则，不会出现「预检说超限但实际不超」的误拒。 }
  LKeep := EmptyApprovalStore;
  for I := 0 to High(Store.Entries) do
    if not Store.Entries[I].Always then
    begin
      System.SetLength(LKeep.Entries, System.Length(LKeep.Entries) + 1);
      LKeep.Entries[System.Length(LKeep.Entries) - 1] := Store.Entries[I];
      if System.Length(LKeep.Entries) > 4096 then
        Exit;   { 精确键本身就超限：丢弃副本，Store 未动 }
    end;
  for I := 0 to High(AKeys) do
    if AKeys[I] <> '' then
    begin
      if not ApprovalStorePutAlways(LKeep, AKeys[I], True) then
        Exit;   { 副本已满（4096）：丢弃副本，Store 未动 }
    end;
  Store := LKeep;
  Result := True;
end;

procedure ClearToolCall(var C: TToolCall);
begin
  C.Id := '';
  C.Name := '';
  C.Input := '';
  C.InputError := '';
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
  R.FileChanges := '';
end;

procedure ClearPartPayload(var P: TPart);
begin
  P.Text := '';
  ClearToolCall(P.ToolUse);
  ClearToolResult(P.ToolResult);
  P.ImageRef := '';
  P.DurationMs := 0;
  P.Metadata := '';
end;

function JsonObjOrEmpty(const S: TOwnedJson): TOwnedJson;
begin
  if S = '' then
    Result := JSON_EMPTY_OBJECT
  else
    Result := S;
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
    Err := UnknownRoleText(ARole);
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
  Result.FileChanges := '';
  Result.Id := AId;
  Result.Ok := True;
  Result.BodyKind := trbJson;
  Result.Output := JsonObjOrEmpty(AOutput);
  Result.Text := '';
  Result.Error := '';
end;

function MakeToolResultOkText(const AId, AText: string): TToolResult;
begin
  Result.FileChanges := '';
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
  Result.FileChanges := '';
  Result.Id := AId;
  Result.Ok := False;
  Result.BodyKind := trbError;
  Result.Output := '';
  Result.Text := '';
  { 已有 stage 前缀的错误不再重复加壳：工具层用 MakeErrResultCtx 产出的
    `[Executing] [Exec] …` 经 runtime 再包装时曾显示成
    `[Executing] [Executing] [Exec] …`（R-B34 真机危险路径暴露）。 }
  if ErrorHasStagePrefix(AMsg) then
    Result.Error := AMsg
  else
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
  { D15：Lane 必须显式初始化——FPC 只初始化结果的托管字段，纯标量
    字段是调用方栈上的残值；漏写会让未显式 SetToolLane 的工具（探针/
    MCP/第三方）落到随机通道（T-22 并行 wave 实测踩中，见 remediation）。 }
  Result.Lane := tlInherit;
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

function TryPartKindOfView(const S: TStringView; out K: TPartKind): Boolean;
begin
  Result := True;
  if S.Equals(TStringView.FromStr('text')) then K := pkText
  else if S.Equals(TStringView.FromStr('thinking')) then K := pkThinking
  else if S.Equals(TStringView.FromStr('tool_use')) then K := pkToolUse
  else if S.Equals(TStringView.FromStr('tool_result')) then K := pkToolResult
  else if S.Equals(TStringView.FromStr('image')) then K := pkImage
  else
  begin
    K := pkText;
    Result := False;
  end;
end;

function TryStrToPartKind(const S: string; out K: TPartKind): Boolean;
begin
  Result := TryPartKindOfView(TStringView.FromStr(S), K);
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

function TryRoleOfView(const S: TStringView; out R: TMessageRole): Boolean;
begin
  Result := True;
  if S.Equals(TStringView.FromStr('user')) then R := mrUser
  else if S.Equals(TStringView.FromStr('assistant')) then R := mrAssistant
  else if S.Equals(TStringView.FromStr('system')) then R := mrSystem
  else if S.Equals(TStringView.FromStr('tool')) then R := mrTool
  else
  begin
    R := mrUser;
    Result := False;
  end;
end;

function TryStrToRole(const S: string; out R: TMessageRole): Boolean;
begin
  Result := TryRoleOfView(TStringView.FromStr(S), R);
end;

{ R715 未知 role 文案单源实现（与 kUnknownRolePrefix 同词；改词即两腿同红）。 }
function UnknownRoleText(const ARole: string): string;
begin
  Result := kUnknownRolePrefix + ARole;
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

function TryPhaseOfView(const S: TStringView; out P: TMessagePhase): Boolean;
begin
  Result := True;
  if S.IsEmpty or S.Equals(TStringView.FromStr('none')) then P := mpNone
  else if S.Equals(TStringView.FromStr('commentary')) then P := mpCommentary
  else if S.Equals(TStringView.FromStr('final_answer')) then P := mpFinalAnswer
  else
  begin
    P := mpNone;
    Result := False;
  end;
end;

function TryStrToPhase(const S: string; out P: TMessagePhase): Boolean;
begin
  Result := TryPhaseOfView(TStringView.FromStr(S), P);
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

function StreamDeltasFinalFinish(
  const ADeltas: array of TStreamDelta): TFinishReason;
var
  I: Integer;
begin
  { 最后一次 message_end 的终态；无 message_end = frUnknown（交给既有
    缺失终态路径，不在这里冒充任何具体终态）。 }
  Result := frUnknown;
  for I := High(ADeltas) downto 0 do
    if ADeltas[I].Kind = sdkMessageEnd then
      Exit(ADeltas[I].FinishReason);
end;

function StreamDeltasContentFiltered(
  const ADeltas: array of TStreamDelta): Boolean;
begin
  Result := StreamDeltasFinalFinish(ADeltas) = frContentFilter;
end;

function StreamDeltasTruncated(
  const ADeltas: array of TStreamDelta): Boolean;
begin
  Result := StreamDeltasFinalFinish(ADeltas) = frLength;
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

function TryToolStatusOfView(const S: TStringView;
  out St: TToolStatus): Boolean;
begin
  Result := True;
  if S.Equals(TStringView.FromStr('pending')) then St := tsPending
  else if S.Equals(TStringView.FromStr('executing')) then St := tsExecuting
  else if S.Equals(TStringView.FromStr('completed')) then St := tsCompleted
  else
  begin
    St := tsPending;
    Result := False;
  end;
end;

function TryStrToToolStatus(const S: string; out St: TToolStatus): Boolean;
begin
  Result := TryToolStatusOfView(TStringView.FromStr(S), St);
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

function TryToolResultBodyKindOfView(const S: TStringView;
  out K: TToolResultBodyKind): Boolean;
begin
  Result := True;
  if S.Equals(TStringView.FromStr('json')) then K := trbJson
  else if S.Equals(TStringView.FromStr('text')) then K := trbText
  else if S.Equals(TStringView.FromStr('error')) then K := trbError
  else
  begin
    K := trbJson;
    Result := False;
  end;
end;

function TryStrToToolResultBodyKind(const S: string;
  out K: TToolResultBodyKind): Boolean;
begin
  Result := TryToolResultBodyKindOfView(TStringView.FromStr(S), K);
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
    (Kind = EK_SCHED_SHED) or
    (Kind = EK_SCHED_PEAK) or
    (Kind = EK_PLAN_APPROVED) or
    (Kind = EK_PLAN_DENIED) or
    (Kind = EK_WORKFLOW_JOURNAL);
end;

end.
