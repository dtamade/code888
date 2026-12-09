unit code888.session.phase;

{**
 * session.phase — 会话事件相位分类纯函数（K6 事件轨 kind 冻结配套）。
 *
 * 背景：事件轨 kind 为开放字符串（`TEvent.Kind`，真源见 protocol.types
 * `EK_*` 常量）；调度器/工具契约/可观测需要稳定的粗粒度路由（对照
 * grok-build `SessionEvent{Phase,…}`）。本单元冻结相位枚举 + 全量映射，
 * 未登记 kind 显式归 `sphUnknown`（wire 兼容未来 kind，不断言、不丢弃）。
 *
 * 冻结规则（见 session CONTRACT）：枚举只许追加且 `sphUnknown` 恒居末
 * （禁止在其前插入）——任何成员增删改序都会触发门测红，
 * 必须先修订 CONTRACT 再改本单元。映射表覆盖全部 `EK_*` 常量（门测逐条钉）。
 * D 章 T4：EK_SCHED_SHED/EK_SCHED_PEAK 归 sphSession（与 session_state 同域的
 * 运行态操作信号；只审计不恢复，席位语义见 diag KillRecoveryAction）。
 *
 * 零依赖（除 protocol.types 外无任何 uses）：纯函数，无 IO、无时钟、无全局。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  code888.protocol.types;

type
  { 相位枚举（序冻结，见上；门测钉住全部序数） }
  TSessionEventPhase = (
    sphInput,     { 用户输入轨：queued/promoted/steered/interjected }
    sphInfer,     { 推理产出：message_appended }
    sphTool,      { 工具调用与结果：tool_call_updated/tool_result_appended }
    sphBudget,    { 预算：budget_updated/budget_warning }
    sphCompact,   { 压缩：meta_compacted }
    sphWorkspace, { 工作区：workspace_changed/workspace_op_failed }
    sphSession,   { 会话域：session_state/session_moved/checkpoint_*/plan_approved/plan_denied/memory_recalled/workflow_journal }
    sphJob,       { 后台任务：job_started/job_finished }
    sphTurnEnd,   { 回合收尾：turn_finished }
    sphUnknown    { 未登记 kind（显式未知） }
  );

function SessionEventPhaseToStr(APhase: TSessionEventPhase): string;
function TryStrToSessionEventPhase(const S: string;
  out APhase: TSessionEventPhase): Boolean;
{ kind → 相位全映射（25 个 EK_* 全覆盖；其余 → sphUnknown，不抛） }
function ClassifySessionEventPhase(const AKind: string): TSessionEventPhase;

implementation

function SessionEventPhaseToStr(APhase: TSessionEventPhase): string;
begin
  case APhase of
    sphInput:     Result := 'input';
    sphInfer:     Result := 'infer';
    sphTool:      Result := 'tool';
    sphBudget:    Result := 'budget';
    sphCompact:   Result := 'compact';
    sphWorkspace: Result := 'workspace';
    sphSession:   Result := 'session';
    sphJob:       Result := 'job';
    sphTurnEnd:   Result := 'turn_end';
    sphUnknown:   Result := 'unknown';
  end;
end;

function TryStrToSessionEventPhase(const S: string;
  out APhase: TSessionEventPhase): Boolean;
begin
  if S = 'input' then APhase := sphInput
  else if S = 'infer' then APhase := sphInfer
  else if S = 'tool' then APhase := sphTool
  else if S = 'budget' then APhase := sphBudget
  else if S = 'compact' then APhase := sphCompact
  else if S = 'workspace' then APhase := sphWorkspace
  else if S = 'session' then APhase := sphSession
  else if S = 'job' then APhase := sphJob
  else if S = 'turn_end' then APhase := sphTurnEnd
  else if S = 'unknown' then APhase := sphUnknown
  else Exit(False);
  Result := True;
end;

function ClassifySessionEventPhase(const AKind: string): TSessionEventPhase;
begin
  if (AKind = EK_USER_MESSAGE_QUEUED) or
     (AKind = EK_USER_MESSAGE_PROMOTED) or
     (AKind = EK_USER_MESSAGE_STEERED) or
     (AKind = EK_USER_MESSAGE_INTERJECTED) then
    Exit(sphInput);
  if AKind = EK_MESSAGE_APPENDED then
    Exit(sphInfer);
  if (AKind = EK_TOOL_CALL_UPDATED) or (AKind = EK_TOOL_RESULT_APPENDED) or
     (AKind = EK_TOOL_RECEIPT) then
    Exit(sphTool);
  if (AKind = EK_BUDGET_UPDATED) or (AKind = EK_BUDGET_WARNING) or
     (AKind = EK_USAGE_UPDATED) then
    Exit(sphBudget);
  if (AKind = EK_META_COMPACTED) or (AKind = EK_COMPACTION_START) or
     (AKind = EK_COMPACTION_SUMMARY) or (AKind = EK_COMPACTION_END) then
    Exit(sphCompact);
  if (AKind = EK_WORKSPACE_CHANGED) or
     (AKind = EK_WORKSPACE_OP_FAILED) then
    Exit(sphWorkspace);
  if (AKind = EK_SESSION_STATE) or
     (AKind = EK_SESSION_MOVED) or
     (AKind = EK_CHECKPOINT_CREATED) or
     (AKind = EK_CHECKPOINT_ROLLED_BACK) or
     (AKind = EK_PLAN_APPROVED) or
     (AKind = EK_PLAN_DENIED) or
     (AKind = EK_SCHED_SHED) or
     (AKind = EK_SCHED_PEAK) or
     (AKind = EK_MEMORY_RECALLED) or
     (AKind = EK_WORKFLOW_JOURNAL) then
    Exit(sphSession);
  if (AKind = EK_JOB_STARTED) or
     (AKind = EK_JOB_FINISHED) then
    Exit(sphJob);
  if (AKind = EK_TURN_FINISHED) or (AKind = EK_TURN_OUTCOME) then
    Exit(sphTurnEnd);
  Result := sphUnknown;
end;

end.
