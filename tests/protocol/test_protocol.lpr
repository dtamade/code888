program test_protocol;
{**
 * protocol 模块门测 — 对齐 docs/protocol/tests/focused-gate.md P0。
 * 框架：nextpas.core.test
 *}

{$I nextpas.core.settings.inc}

uses
  nextpas.core.base,
  nextpas.core.fs,
  nextpas.core.json,
  nextpas.core.test,
  nextpas.core.text.view,
  code888.protocol,
  code888.protocol.types,
  code888.protocol.codec,
  code888.protocol.filechanges;

var
  T: TTestSuite;

procedure AssertOk(Ok: Boolean; const Err, Ctx: string);
begin
  CheckTrue(Ok, Ctx + ': ' + Err);
end;

{ ── COMPILE / 符号存在性（能链接即过） ─────────────────────────────── }

procedure TestCompileSymbols;
var
  R: TMessageRole;
  K: TPartKind;
  D: TStreamDeltaKind;
  C: TPermissionClass;
  S: TToolStatus;
begin
  R := mrUser;
  K := pkText;
  D := sdkTextDelta;
  C := pcPure;
  S := tsPending;
  CheckEqual(Ord(mrTool), 3, 'role four values span');
  CheckEqual(Ord(pkImage), 4, 'part five values span');
  CheckEqual(Ord(sdkError), 6, 'stream delta kinds span');
  CheckEqual(Ord(pcMeta), 5, 'permission class span');
  CheckEqual(Ord(tsCompleted), 2, 'tool status span');
  CheckTrue(Ord(R) + Ord(K) + Ord(D) + Ord(C) + Ord(S) >= 0, 'touch enums');
end;

procedure TestDocStableKinds;
begin
  CheckTrue(IsStableEventKind(EK_MESSAGE_APPENDED), 'message_appended');
  CheckTrue(IsStableEventKind(EK_TOOL_CALL_UPDATED), 'tool_call_updated');
  CheckTrue(IsStableEventKind(EK_TOOL_RESULT_APPENDED), 'tool_result_appended');
  CheckTrue(IsStableEventKind(EK_META_COMPACTED), 'meta_compacted');
  CheckTrue(IsStableEventKind(EK_BUDGET_UPDATED), 'budget_updated');
  CheckTrue(IsStableEventKind(EK_SESSION_STATE), 'session_state');
  CheckTrue(IsStableEventKind(EK_SESSION_MOVED), 'session_moved (K92 move)');
  CheckTrue(IsStableEventKind(EK_WORKSPACE_CHANGED), 'workspace_changed');
  CheckTrue(IsStableEventKind(EK_WORKSPACE_OP_FAILED), 'workspace_op_failed');
  CheckTrue(IsStableEventKind(EK_USER_MESSAGE_QUEUED), 'user_message_queued (M8 queue)');
  CheckTrue(IsStableEventKind(EK_USER_MESSAGE_PROMOTED), 'user_message_promoted (M8 queue)');
  CheckTrue(IsStableEventKind(EK_USER_MESSAGE_STEERED), 'user_message_steered (Wave2 knife5)');
  CheckTrue(IsStableEventKind(EK_JOB_STARTED), 'job_started (Wave2 knife7)');
  CheckTrue(IsStableEventKind(EK_JOB_FINISHED), 'job_finished (Wave2 knife7)');
  CheckTrue(IsStableEventKind(EK_USER_MESSAGE_INTERJECTED), 'user_message_interjected (Wave2 knife8)');
  CheckTrue(IsStableEventKind(EK_CHECKPOINT_CREATED), 'checkpoint_created (Wave3 knife10)');
  CheckTrue(IsStableEventKind(EK_CHECKPOINT_ROLLED_BACK), 'checkpoint_rolled_back (Wave3 knife10)');
  CheckTrue(IsStableEventKind(EK_BUDGET_WARNING), 'budget_warning (M8 ②)');
  CheckTrue(IsStableEventKind(EK_TURN_FINISHED), 'turn_finished (M8 ③)');
  CheckTrue(IsStableEventKind(EK_PLAN_APPROVED), 'plan_approved (review)');
  CheckTrue(IsStableEventKind(EK_PLAN_DENIED), 'plan_denied (review)');
  CheckTrue(IsStableEventKind(EK_MEMORY_RECALLED), 'memory_recalled (K6.2)');
  CheckTrue(IsStableEventKind(EK_WORKFLOW_JOURNAL), 'workflow_journal (E-T7)');
  CheckFalse(IsStableEventKind('narrator_said'), 'unknown kind');
end;

{ ── FUNC ─────────────────────────────────────────────────────────────── }

procedure TestFuncUserMessage;
var
  M: TMessage;
  Err: string;
begin
  M := MakeTextMessage('m1', mrUser, 'hi');
  CheckEqual('m1', M.Id, 'id');
  CheckEqual(Ord(mrUser), Ord(M.Role), 'role');
  CheckEqual(Int64(1), Int64(Length(M.Parts)), 'parts len');
  CheckEqual(Ord(pkText), Ord(M.Parts[0].Kind), 'kind');
  AssertOk(ValidateMessage(M, Err), Err, 'ValidateMessage');
end;

procedure TestFuncFiveParts;
var
  P: TPart;
  Call: TToolCall;
  Res: TToolResult;
  Err: string;
begin
  P := MakeTextPart('t');
  AssertOk(ValidatePart(P, Err), Err, 'text');
  P := MakeThinkingPart('think');
  AssertOk(ValidatePart(P, Err), Err, 'thinking');
  Call := MakeToolCall('c1', 'ReadFile', '{}', tsPending);
  P := MakeToolUsePart(Call);
  AssertOk(ValidatePart(P, Err), Err, 'tool_use');
  Res := MakeToolResultOkText('c1', 'ok');
  P := MakeToolResultPart(Res);
  AssertOk(ValidatePart(P, Err), Err, 'tool_result');
  P := MakeImagePart('data:image/png;base64,xx');
  AssertOk(ValidatePart(P, Err), Err, 'image');
end;

procedure TestFuncToolsOnlyInParts;
var
  M: TMessage;
  ToolUses: TToolCallArray;
  Results: TToolResultArray;
  Parts: array of TPart;
  Json, Err: string;
begin
  SetLength(Parts, 2);
  Parts[0] := MakeToolUsePart(MakeToolCall('c1', 'Read', '{}', tsPending));
  Parts[1] := MakeToolResultPart(MakeToolResultOkText('c1', 'body'));
  M := MakeMessage('m2', mrAssistant, Parts);
  ToolUses := CollectToolUses(M);
  Results := CollectToolResults(M);
  CheckEqual(Int64(1), Int64(Length(ToolUses)), 'collect uses');
  CheckEqual(Int64(1), Int64(Length(Results)), 'collect results');
  CheckEqual('c1', ToolUses[0].Id, 'use id');
  Json := MessageToJSON(M);
  CheckFalse(Pos('"tools"', Json) > 0, 'no tools key in JSON');
  { 带 tools 的 JSON 必须失败 }
  CheckFalse(TryMessageFromJSON(
    '{"id":"x","role":"user","tools":[],"parts":[]}', M, Err),
    'reject tools second source');
  CheckContains(Err, 'tools', 'err mentions tools');
end;

procedure TestFuncParallelHint;
begin
  CheckTrue(PermissionClassAllowsParallel(pcPure), 'pure');
  CheckTrue(PermissionClassAllowsParallel(pcRead), 'read');
  CheckFalse(PermissionClassAllowsParallel(pcWrite), 'write');
  CheckFalse(PermissionClassAllowsParallel(pcExec), 'exec');
  CheckFalse(PermissionClassAllowsParallel(pcNet), 'net');
  CheckFalse(PermissionClassAllowsParallel(pcMeta), 'meta');
end;

procedure TestFuncToolSpec;
var
  S: TToolSpec;
  Err: string;
begin
  S := MakeToolSpec('ReadFile', 'read a file',
    '{"type":"object"}', pcRead, seFilesystem);
  AssertOk(ValidateToolSpec(S, Err), Err, 'spec ok');
  S.Name := '';
  CheckFalse(ValidateToolSpec(S, Err), 'empty name fails');
end;

procedure TestFuncToolCallStatus;
var
  C: TToolCall;
  Err: string;
begin
  C := MakeToolCall('id', 'N', '{}', tsPending);
  AssertOk(ValidateToolCall(C, Err), Err, 'pending');
  C.Status := tsExecuting;
  C.Status := tsCompleted;
  CheckEqual('completed', ToolStatusToStr(C.Status), 'status str');
end;

procedure TestToolCallInitialization;
var C: TToolCall; S: TToolStatus; Err, Json: string;
begin
  for S := Low(TToolStatus) to High(TToolStatus) do
  begin
    C := MakeToolCall('old', 'OldTool', '{}', tsCompleted);
    C.InputError := TOOL_INPUT_INVALID_JSON_REASON;
    C := MakeToolCall('fresh', 'Read', '{"path":"a.txt"}', S);
    CheckEqual('', C.InputError, 'fresh call clears old input error');
    CheckEqual('fresh', C.Id, 'fresh call id');
    CheckEqual('Read', C.Name, 'fresh call name');
    CheckEqual('{"path":"a.txt"}', string(C.Input), 'fresh call input');
    CheckEqual(Ord(S), Ord(C.Status), 'fresh call status');
    AssertOk(ValidateToolCall(C, Err), Err, 'fresh call shape');
    Json := PartToJSON(MakeToolUsePart(C));
    CheckEqual(0, Pos('"input_error"', Json), 'fresh call wire omits input error');
    C.InputError := TOOL_INPUT_INCOMPLETE_REASON;
    C := MakeToolCall('empty', 'Read', '', S);
    CheckEqual('', C.InputError, 'empty input clears old error');
    CheckEqual('{}', string(C.Input), 'empty input remains an object');
  end;
end;

procedure TestToolCallExplicitErrorRoundTrip;
const Reasons: array[0..2] of string = (TOOL_INPUT_INVALID_JSON_REASON,
  TOOL_INPUT_INCOMPLETE_REASON, TOOL_INPUT_LENGTH_REASON);
var C: TToolCall; P: TPart; Err, Json: string; I: Integer;
begin
  for I := Low(Reasons) to High(Reasons) do
  begin
    C := MakeToolCall('bad', 'Read', '{}', tsPending);
    C.InputError := Reasons[I];
    Json := PartToJSON(MakeToolUsePart(C));
    AssertOk(TryPartFromJSON(Json, P, Err), Err, 'explicit input error decodes');
    CheckEqual(Reasons[I], P.ToolUse.InputError, 'explicit error survives codec');
    CheckEqual('{}', string(P.ToolUse.Input), 'error retains normalized input');
    CheckEqual('bad', P.ToolUse.Id, 'error keeps call identity');
  end;
end;

procedure TestFuncToolResult;
var
  R: TToolResult;
  Err: string;
begin
  R := MakeToolResultOkText('c1', 'hello');
  AssertOk(ValidateToolResult(R, Err), Err, 'ok text');
  R := MakeToolResultOkJson('c1', '{"a":1}');
  AssertOk(ValidateToolResult(R, Err), Err, 'ok json');
  R := MakeToolResultError('c1', esExecuting, 'boom');
  AssertOk(ValidateToolResult(R, Err), Err, 'error with stage');
  CheckTrue(Pos('[Executing]', R.Error) = 1, 'exec prefix');
end;

procedure TestTypesClearSingleSource;
var
  C: TToolCall;
  R: TToolResult;
  P: TPart;
begin
  { Audit fix: codec/fold Clear* delegate onto types (single source). }
  C := MakeToolCall('c1', 'Read', '{"a":1}', tsCompleted);
  ClearToolCall(C);
  CheckEqual('', C.Id, 'call id cleared');
  CheckEqual('', C.Name, 'call name cleared');
  CheckEqual('', string(C.Input), 'call input cleared');
  CheckEqual(Ord(tsPending), Ord(C.Status), 'call status reset');
  R := MakeToolResultOkText('c1', 'hello');
  ClearToolResult(R);
  CheckEqual('', R.Id, 'result id cleared');
  CheckFalse(R.Ok, 'result ok cleared');
  CheckEqual('', R.Text, 'result text cleared');
  P := MakeTextPart('t');
  ClearPartPayload(P);
  CheckEqual('', P.Text, 'part text cleared');
  CheckEqual('{}', string(JsonObjOrEmpty('')), 'empty obj');
  CheckEqual('{"a":1}', string(JsonObjOrEmpty('{"a":1}')), 'passthrough');
end;

procedure TestFuncBudget;
var
  M: TMessage;
begin
  M := MakeTextMessage('b1', mrUser, 'x');
  M.Budget.TokensUsed := 10;
  M.Budget.TokensLimit := 100;
  CheckEqual(Int64(10), M.Budget.TokensUsed, 'budget mount');
  { protocol 不扣减 — 仅字段可写 }
  CheckEqual(Int64(10), M.Budget.TokensUsed, 'no auto debit');
end;

procedure TestFuncStreamDeltaLifecycle;
var
  D: TStreamDelta;
  Err: string;
begin
  D.Kind := sdkToolUseStart;
  D.ToolId := 't1';
  D.ToolName := 'Read';
  D.ToolIndex := 0;
  D.BlockId := '';
  D.Text := '';
  D.ToolArgsFrag := '';
  D.ToolInput := '';
  D.FinishReason := frUnknown;
  D.Usage := EmptyUsage;
  D.HasUsage := False;
  D.ErrorCode := '';
  D.ErrorMessage := '';
  D.Done := False;
  AssertOk(ValidateStreamDelta(D, Err), Err, 'start');

  D.Kind := sdkToolUseDelta;
  D.ToolArgsFrag := '{"p';
  AssertOk(ValidateStreamDelta(D, Err), Err, 'delta');

  D.Kind := sdkToolUseEnd;
  D.ToolInput := '{"path":"a"}';
  AssertOk(ValidateStreamDelta(D, Err), Err, 'end');

  D.Kind := sdkMessageEnd;
  D.FinishReason := frStop;
  D.HasUsage := True;
  D.Usage.InputTokens := 3;
  D.Usage.OutputTokens := 5;
  D.Done := True;
  AssertOk(ValidateStreamDelta(D, Err), Err, 'message_end');
end;

procedure TestFuncUsageVisible;
var
  U: TTokenUsage;
begin
  U := EmptyUsage;
  U.OutputTokens := 10;
  U.ReasoningTokens := 3;
  CheckEqual(Int64(7), VisibleOutputTokens(U), 'visible');
  U.ReasoningTokens := 20;
  CheckEqual(Int64(0), VisibleOutputTokens(U), 'clamped');
end;

procedure TestFuncEvent;
var
  E: TEvent;
  Err: string;
begin
  E := MakeEvent('e1', '2026-01-01T00:00:00Z', 'runtime',
    EK_MESSAGE_APPENDED, '{}');
  AssertOk(ValidateEvent(E, Err), Err, 'event ok');
  E.Ts := '';
  CheckFalse(ValidateEvent(E, Err), 'missing ts');
  CheckTrue(IsStableEventKind(EK_MESSAGE_APPENDED), 'stable');
end;

procedure TestFuncPhaseDefault;
var
  M: TMessage;
  Json: string;
begin
  M := MakeTextMessage('p1', mrAssistant, 'ans');
  CheckEqual(Ord(mpNone), Ord(M.Phase), 'default none');
  Json := MessageToJSON(M);
  CheckFalse(Pos('"phase"', Json) > 0, 'phase omitted when none');
  M.Phase := mpFinalAnswer;
  Json := MessageToJSON(M);
  CheckTrue(Pos('final_answer', Json) > 0, 'phase serialized');
end;

{ ── CODEC ────────────────────────────────────────────────────────────── }

procedure TestCodecMessageRoundTrip;
var
  M, M2: TMessage;
  Parts: array of TPart;
  Json, Err: string;
begin
  SetLength(Parts, 3);
  Parts[0] := MakeTextPart('hello');
  Parts[1] := MakeThinkingPart('reason');
  Parts[2] := MakeToolUsePart(MakeToolCall('c9', 'X', '{"n":1}', tsPending));
  M := MakeMessage('rt1', mrAssistant, Parts);
  M.Phase := mpCommentary;
  Json := MessageToJSON(M);
  AssertOk(TryMessageFromJSON(Json, M2, Err), Err, 'from json');
  CheckEqual(M.Id, M2.Id, 'id');
  CheckEqual(Ord(M.Role), Ord(M2.Role), 'role');
  CheckEqual(Ord(M.Phase), Ord(M2.Phase), 'phase');
  CheckEqual(Int64(3), Int64(Length(M2.Parts)), 'parts');
  CheckEqual('hello', M2.Parts[0].Text, 'text');
  CheckEqual('c9', M2.Parts[2].ToolUse.Id, 'tool id');
end;

procedure TestCodecRejectTools;
var
  M: TMessage;
  Err: string;
begin
  CheckFalse(TryMessageFromJSON(
    '{"id":"a","role":"user","tools":[{"id":"1"}],"parts":[{"kind":"text","text":"x"}]}',
    M, Err), 'reject');
  CheckContains(Err, 'tools', 'mention');
end;

procedure TestCodecRejectUnknownRole;
var
  M: TMessage;
  Err: string;
begin
  CheckFalse(TryMessageFromJSON(
    '{"id":"a","role":"narrator","parts":[]}', M, Err), 'reject role');
  CheckContains(Err, 'role', 'mention role');
  CheckEqual(UnknownRoleText('narrator'), Err, 'codec leg equals single-source');
end;

{ R715 未知 role 文案单源（types 一腿 + codec 一腿同词消费；改词即本腿红；
  纯面全串钉住 + 双真路等值；首跑即绿属钉住）。 }
procedure TestUnknownRoleSingleSource;
var
  M: TMessage;
  Err: string;
begin
  CheckEqual('unknown role: narrator', UnknownRoleText('narrator'), 'pure single-source');
  CheckFalse(TryMakeTextMessage('a', 'narrator', 'x', M, Err), 'types leg rejects');
  CheckEqual(UnknownRoleText('narrator'), Err, 'types leg equals single-source');
  CheckFalse(TryMessageFromJSON(
    '{"id":"a","role":"narrator","parts":[]}', M, Err), 'codec leg rejects');
  CheckEqual(UnknownRoleText('narrator'), Err, 'codec leg equals single-source');
end;

procedure TestCodecRejectUnknownPartKind;
var
  M: TMessage;
  Err: string;
begin
  CheckFalse(TryMessageFromJSON(
    '{"id":"a","role":"user","parts":[{"kind":"audio","text":"x"}]}',
    M, Err), 'reject kind');
  CheckContains(Err, 'kind', 'mention kind');
end;

procedure TestCodecEventRoundTrip;
var
  E, E2: TEvent;
  Json, Err: string;
begin
  E := MakeEvent('ev1', 'ts', 'session', EK_SESSION_STATE,
    '{"state":"Idle"}');
  Json := EventToJSON(E);
  AssertOk(TryEventFromJSON(Json, E2, Err), Err, 'event from');
  CheckEqual(E.Id, E2.Id, 'id');
  CheckEqual(E.Kind, E2.Kind, 'kind');
  CheckTrue(Pos('Idle', string(E2.Payload)) > 0, 'payload');
end;

procedure TestCodecEnumStrings;
var
  K: TPartKind;
  R: TMessageRole;
  D: TStreamDeltaKind;
  F: TFinishReason;
  St: TToolStatus;
begin
  CheckTrue(TryStrToPartKind('thinking', K), 'part');
  CheckEqual(Ord(pkThinking), Ord(K), 'thinking');
  CheckTrue(TryStrToRole('system', R), 'role');
  CheckEqual(Ord(mrSystem), Ord(R), 'system');
  CheckTrue(TryStrToStreamDeltaKind('tool_use_end', D), 'delta');
  CheckEqual(Ord(sdkToolUseEnd), Ord(D), 'end');
  CheckTrue(TryStrToFinishReason('tool_calls', F), 'finish');
  CheckEqual(Ord(frToolCalls), Ord(F), 'tc');
  CheckTrue(TryStrToToolStatus('executing', St), 'status');
  CheckEqual('text_delta', StreamDeltaKindToStr(sdkTextDelta), 'delta str');
  CheckEqual('stop', FinishReasonToStr(frStop), 'stop');
end;

{ ── ERR ──────────────────────────────────────────────────────────────── }

procedure TestErrStages;
var
  R: TToolResult;
  Err: string;
begin
  R := MakeToolResultError('x', esInferring, 'a');
  CheckTrue(Pos('[Inferring]', R.Error) = 1, 'inf');
  R := MakeToolResultError('x', esAuthorizing, 'b');
  CheckTrue(Pos('[Authorizing]', R.Error) = 1, 'auth');
  R := MakeToolResultError('x', esExecuting, 'c');
  CheckTrue(Pos('[Executing]', R.Error) = 1, 'exec');
  { R-B34：已带 stage 前缀的错误不重复加壳（危险路径曾双 [Executing]）。 }
  R := MakeToolResultError('x', esExecuting, '[Executing] [Exec] denied: boom');
  CheckEqual('[Executing] [Exec] denied: boom', R.Error,
    'already-staged error kept verbatim');
  R := MakeToolResultError('x', esExecuting, '[Authorizing] denied');
  CheckEqual('[Authorizing] denied', R.Error,
    'foreign stage prefix preserved');
  R.Ok := False;
  R.Error := 'plain failure';
  CheckFalse(ValidateToolResult(R, Err), 'no stage fails');
end;

{ ── INV ──────────────────────────────────────────────────────────────── }

procedure TestInvPartMatrix;
{ CONTRACT §2.3.1：kind 决定有效载荷；越界字段 ValidatePart 失败 }
var
  P: TPart;
  Err: string;
begin
  { pkText must not carry ToolUse }
  P := MakeTextPart('ok');
  P.ToolUse.Id := 'leak';
  P.ToolUse.Name := 'X';
  CheckFalse(ValidatePart(P, Err), '§2.3.1 text+ToolUse invalid');
  CheckContains(Err, 'ToolUse', 'err names ToolUse');

  { pkThinking must not carry ImageRef }
  P := MakeThinkingPart('t');
  P.ImageRef := 'http://x';
  CheckFalse(ValidatePart(P, Err), '§2.3.1 thinking+ImageRef invalid');

  { pkImage requires ImageRef }
  P := MakeImagePart('ok-ref');
  AssertOk(ValidatePart(P, Err), Err, '§2.3.1 image ok');
  P.ImageRef := '';
  CheckFalse(ValidatePart(P, Err), '§2.3.1 image empty ref invalid');
end;

{ R-G11/R-T3：跨载荷杂散一律拒绝（kind 决定有效载荷全集；
  Make* 经 ClearPartPayload 保持干净路径绿） }

procedure TestValidateCrossToolUseText;
var
  P: TPart;
  Err: string;
begin
  P := MakeToolUsePart(MakeToolCall('c1', 'N', '{}', tsPending));
  P.Text := 'stray';
  CheckFalse(ValidatePart(P, Err), 'tool_use+Text invalid');
end;

procedure TestValidateCrossToolUseImageRef;
var
  P: TPart;
  Err: string;
begin
  P := MakeToolUsePart(MakeToolCall('c1', 'N', '{}', tsPending));
  P.ImageRef := 'data:image/png;base64,xx';
  CheckFalse(ValidatePart(P, Err), 'tool_use+ImageRef invalid');
end;

procedure TestValidateCrossToolUseToolResult;
var
  P: TPart;
  Err: string;
begin
  P := MakeToolUsePart(MakeToolCall('c1', 'N', '{}', tsPending));
  P.ToolResult.Id := 'r1';
  CheckFalse(ValidatePart(P, Err), 'tool_use+ToolResult invalid');
end;

procedure TestValidateCrossToolUseDuration;
var
  P: TPart;
  Err: string;
begin
  P := MakeToolUsePart(MakeToolCall('c1', 'N', '{}', tsPending));
  P.DurationMs := 100;
  CheckFalse(ValidatePart(P, Err), 'tool_use+DurationMs invalid');
end;

procedure TestValidateCrossImageToolUse;
var
  P: TPart;
  Err: string;
begin
  P := MakeImagePart('ref-ok');
  P.ToolUse.Id := 'c1';
  P.ToolUse.Name := 'X';
  CheckFalse(ValidatePart(P, Err), 'image+ToolUse invalid');
end;

procedure TestValidateCrossImageText;
var
  P: TPart;
  Err: string;
begin
  P := MakeImagePart('ref-ok');
  P.Text := 'stray';
  CheckFalse(ValidatePart(P, Err), 'image+Text invalid');
end;

procedure TestValidateCrossToolResultText;
var
  P: TPart;
  Err: string;
begin
  P := MakeToolResultPart(MakeToolResultOkText('c1', 'ok'));
  P.Text := 'stray';
  CheckFalse(ValidatePart(P, Err), 'tool_result+Text invalid');
end;

procedure TestValidateCrossTextDuration;
var
  P: TPart;
  Err: string;
begin
  P := MakeTextPart('hi');
  P.DurationMs := 50;
  CheckFalse(ValidatePart(P, Err), 'text+DurationMs invalid');
end;

{ 外种 ToolUse/ToolResult 非默认子字段亦拒绝；
  清零默认（Status=tsPending / Ok=False / BodyKind=trbJson）放行 }
procedure TestValidateCrossForeignToolUseStatus;
var
  P: TPart;
  Err: string;
begin
  P := MakeTextPart('ok');
  AssertOk(ValidatePart(P, Err), Err, 'cleared ToolUse defaults pass');
  P.ToolUse.Status := tsCompleted;
  CheckFalse(ValidatePart(P, Err), 'text+ToolUse.Status invalid');
  CheckContains(Err, 'ToolUse', 'err names ToolUse');
end;

procedure TestValidateCrossForeignToolResultBody;
var
  P: TPart;
  Err: string;
begin
  P := MakeThinkingPart('ok');
  AssertOk(ValidatePart(P, Err), Err, 'cleared ToolResult defaults pass');
  P.ToolResult.Ok := True;
  CheckFalse(ValidatePart(P, Err), 'thinking+ToolResult.Ok invalid');
  CheckContains(Err, 'ToolResult', 'err names ToolResult');
  P.ToolResult.Ok := False;
  P.ToolResult.BodyKind := trbText;
  CheckFalse(ValidatePart(P, Err), 'thinking+ToolResult.BodyKind invalid');
end;

{ thinking DurationMs：>0 允许（K68 测量窗口），<0 拒绝 }
procedure TestValidateThinkingNegativeDuration;
var
  P: TPart;
  Err: string;
begin
  P := MakeThinkingPart('r');
  P.DurationMs := 4200;
  AssertOk(ValidatePart(P, Err), Err, 'positive duration allowed');
  P.DurationMs := -5;
  CheckFalse(ValidatePart(P, Err), 'thinking negative DurationMs invalid');
  P.DurationMs := 0;
  AssertOk(ValidatePart(P, Err), Err, 'zero duration ok');
end;

procedure TestInvNoBusinessSymbols;
var
  M: TMessage;
  Err: string;
  D: TStreamDelta;
  B: TAssistantBuild;
begin
  { 行为：空 fold 失败是域错误，不是 IO 异常 }
  CheckFalse(FoldStreamDeltas([], 'x', M, Err), 'empty fold fails');
  CheckContains(Err, 'message_end', 'domain err');
  { Apply 拒绝缺字段的 tool start }
  B := InitAssistantBuild;
  D.Kind := sdkToolUseStart;
  D.ToolId := '';
  D.ToolName := '';
  D.BlockId := '';
  D.Text := '';
  D.ToolIndex := -1;
  D.ToolArgsFrag := '';
  D.ToolInput := '';
  D.FinishReason := frUnknown;
  D.Usage := EmptyUsage;
  D.HasUsage := False;
  D.ErrorCode := '';
  D.ErrorMessage := '';
  D.Done := False;
  CheckFalse(ApplyStreamDelta(B, D, Err), 'invalid start rejected');
  { Collect 不执行工具 }
  M := MakeTextMessage('m', mrUser, 'hi');
  CheckEqual(Int64(0), Int64(Length(CollectToolUses(M))), 'no phantom tools');
end;

procedure TestEdgeEmptyParts;
var
  M: TMessage;
  Err: string;
begin
  M := MakeMessage('e', mrUser, []);
  CheckEqual(Int64(0), Int64(Length(M.Parts)), 'empty parts');
  AssertOk(ValidateMessage(M, Err), Err, 'empty parts valid shape');
end;

procedure TestEdgeEmptyText;
var
  P: TPart;
  Err: string;
begin
  P := MakeTextPart('');
  AssertOk(ValidatePart(P, Err), Err, 'empty text ok');
end;

procedure TestEdgeEmptyToolInput;
var
  C: TToolCall;
  Err: string;
begin
  C := MakeToolCall('c', 'N', '', tsPending);
  CheckEqual('{}', string(C.Input), 'empty input becomes object');
  AssertOk(ValidateToolCall(C, Err), Err, 'empty input valid shape');
end;

procedure TestEdgeLongImageRef;
var
  LongRef: string;
  P: TPart;
  Err: string;
  I: Integer;
begin
  LongRef := 'data:image/png;base64,';
  for I := 1 to 4000 do
    LongRef := LongRef + 'A';
  P := MakeImagePart(LongRef);
  AssertOk(ValidatePart(P, Err), Err, 'long image held');
  CheckEqual(Int64(Length(LongRef)), Int64(Length(P.ImageRef)), 'no truncate');
end;

procedure TestEdgeMessageEndNoUsage;
var
  D: TStreamDelta;
  Err: string;
begin
  D.Kind := sdkMessageEnd;
  D.BlockId := '';
  D.Text := '';
  D.ToolId := '';
  D.ToolName := '';
  D.ToolIndex := -1;
  D.ToolArgsFrag := '';
  D.ToolInput := '';
  D.FinishReason := frStop;
  D.Usage := EmptyUsage;
  D.HasUsage := False;
  D.ErrorCode := '';
  D.ErrorMessage := '';
  D.Done := True;
  AssertOk(ValidateStreamDelta(D, Err), Err, 'no usage ok');
  CheckFalse(D.HasUsage, 'has_usage false is not zero bill');
  CheckEqual(Int64(0), D.Usage.InputTokens, 'zeros allowed when unreported');
end;

procedure TestEdgeIncompleteToolStream;
var
  D: TStreamDelta;
  Err: string;
begin
  D.Kind := sdkToolUseStart;
  D.ToolId := 't1';
  D.ToolName := 'Read';
  D.ToolIndex := 0;
  D.BlockId := '';
  D.Text := '';
  D.ToolArgsFrag := '';
  D.ToolInput := '';
  D.FinishReason := frUnknown;
  D.Usage := EmptyUsage;
  D.HasUsage := False;
  D.ErrorCode := '';
  D.ErrorMessage := '';
  D.Done := False;
  AssertOk(ValidateStreamDelta(D, Err), Err, 'start alone ok');
  D.Kind := sdkToolUseDelta;
  D.ToolArgsFrag := '{"x';
  AssertOk(ValidateStreamDelta(D, Err), Err, 'delta alone ok');
  { no global state machine in protocol — incomplete stream is representable }
end;

procedure TestErrNoStagePrefix;
var
  R: TToolResult;
  Err: string;
begin
  R.Id := 'c1';
  R.Ok := False;
  R.BodyKind := trbError;
  R.Output := '';
  R.Text := '';
  R.Error := 'something broke';
  CheckFalse(ValidateToolResult(R, Err), 'ERR-002 no stage');
  CheckContains(Err, 'stage', 'mentions stage');
end;

procedure TestInvDecideByClassNotName;
var
  SpecA, SpecB: TToolSpec;
begin
  { same name, different class → parallel hint follows class only }
  SpecA := MakeToolSpec('Shell', 'a', '{}', pcRead, seNone);
  SpecB := MakeToolSpec('Shell', 'b', '{}', pcExec, seProcess);
  CheckTrue(PermissionClassAllowsParallel(SpecA.Class_), 'read parallel');
  CheckFalse(PermissionClassAllowsParallel(SpecB.Class_), 'exec serial');
  CheckEqual(SpecA.Name, SpecB.Name, 'same name different class');
  { same class, different name → same parallel answer }
  SpecB := MakeToolSpec('Other', 'c', '{}', pcRead, seNone);
  CheckEqual(
    PermissionClassAllowsParallel(SpecA.Class_),
    PermissionClassAllowsParallel(SpecB.Class_),
    'class drives parallel not name');
end;

procedure TestUsageSoft;
var
  U: TTokenUsage;
  Warn: string;
begin
  U := EmptyUsage;
  U.OutputTokens := 5;
  U.ReasoningTokens := 10;
  CheckFalse(ValidateUsageSoft(U, Warn), 'reasoning > output soft fail');
  CheckTrue(Length(Warn) > 0, 'warn set');
  U.ReasoningTokens := 2;
  U.InputTokens := 10;
  U.NonCachedInputTokens := 4;
  U.CacheReadInputTokens := 3;
  U.CacheWriteInputTokens := 3;
  CheckTrue(ValidateUsageSoft(U, Warn), 'balanced ok');
end;

procedure TestPartCodecRoundTrip;
var
  P, P2: TPart;
  Json, Err: string;
begin
  P := MakeThinkingPart('r');
  Json := PartToJSON(P);
  AssertOk(TryPartFromJSON(Json, P2, Err), Err, 'part from');
  CheckEqual(Ord(pkThinking), Ord(P2.Kind), 'kind');
  CheckEqual('r', P2.Text, 'text');
end;

{ P6 T-P9: Metadata 不透明透传（空不上送旧兼容；有键子树收纳往返保真）。 }
procedure TestP9MetadataCodec;
var
  P, P2: TPart;
  Json, Err: string;
begin
  P := MakeTextPart('hi');
  CheckTrue(P.Metadata = '', 'metadata defaults empty');
  Json := PartToJSON(P);
  CheckFalse(Pos('metadata', Json) > 0, 'empty metadata omitted');
  AssertOk(TryPartFromJSON(Json, P2, Err), Err, 'nometa part from');
  CheckTrue(P2.Metadata = '', 'absent metadata parses empty');
  P.Metadata := '{"citations":[]}';
  Json := PartToJSON(P);
  CheckTrue(Pos('metadata', Json) > 0, 'nonempty metadata emitted');
  AssertOk(TryPartFromJSON(Json, P2, Err), Err, 'meta part from');
  CheckTrue(Pos('citations', string(P2.Metadata)) > 0, 'metadata round-trip');
end;

{ R924：坏工具参数不炸整轮 fold；Input 换 {}，InputError 具名。 }
procedure TestR924FoldBadToolInputRecoverable;
var
  Deltas: array of TStreamDelta;
  D: TStreamDelta;
  M: TMessage;
  Err: string;
  Calls: TToolCallArray;
begin
  SetLength(Deltas, 3);
  D := Default(TStreamDelta);
  D.Kind := sdkToolUseStart;
  D.ToolId := 'c924';
  D.ToolName := 'ReadFile';
  D.ToolIndex := 0;
  Deltas[0] := D;
  D := Default(TStreamDelta);
  D.Kind := sdkToolUseEnd;
  D.ToolId := 'c924';
  D.ToolInput := TOwnedJson('{"path":');
  Deltas[1] := D;
  D := Default(TStreamDelta);
  D.Kind := sdkMessageEnd;
  D.FinishReason := frToolCalls;
  D.Done := True;
  Deltas[2] := D;
  AssertOk(FoldStreamDeltas(Deltas, 'm924', M, Err), Err, 'fold tolerant');
  Calls := CollectToolUses(M);
  CheckEqual(1, Length(Calls), 'one call');
  CheckEqual('{}', string(Calls[0].Input), 'input sanitized');
  CheckEqual(TOOL_INPUT_INVALID_JSON_REASON, Calls[0].InputError,
    'reason recorded');
end;

{ R924：坏 tool_input 的 StreamDelta 帧必须仍是合法 JSON（飞行记录/传输
  边界），原文经 tool_input_raw 字符串键往返；合法值保持旧形状。 }
procedure TestR924StreamDeltaBadInputJsonSafe;
var
  D, D2: TStreamDelta;
  Json, Err: string;
  Doc: IJsonDocument;
begin
  D := Default(TStreamDelta);
  D.Kind := sdkToolUseEnd;
  D.ToolInput := TOwnedJson('{"path":');
  Json := StreamDeltaToJSON(D);
  AssertOk(TryJsonParse(Json, Doc), Json, 'bad input frame stays valid JSON');
  CheckTrue(Pos('tool_input_raw', Json) > 0, 'raw key used');
  AssertOk(TryStreamDeltaFromJSON(Json, D2, Err), Err, 'decode raw');
  CheckEqual('{"path":', string(D2.ToolInput), 'raw preserved');
  D.ToolInput := TOwnedJson('{"path":"a"}');
  Json := StreamDeltaToJSON(D);
  CheckFalse(Pos('tool_input_raw', Json) > 0, 'valid input keeps old shape');
  AssertOk(TryStreamDeltaFromJSON(Json, D2, Err), Err, 'decode valid');
  CheckEqual('{"path":"a"}', string(D2.ToolInput), 'valid preserved');
end;

{ R924：InputError 只在非空时上送；往返保真，空值旧存档逐字节兼容。 }
procedure TestR924ToolInputErrorCodec;
var
  P, P2: TPart;
  C: TToolCall;
  Json, Err: string;
begin
  C := Default(TToolCall);
  C.Id := 'c924';
  C.Name := 'ReadFile';
  C.Input := '{}';
  C.Status := tsPending;
  P := MakeToolUsePart(C);
  Json := PartToJSON(P);
  CheckFalse(Pos('input_error', Json) > 0, 'empty input_error omitted');
  AssertOk(TryPartFromJSON(Json, P2, Err), Err, 'noerr part from');
  CheckEqual('', P2.ToolUse.InputError, 'absent parses empty');
  CheckEqual('{}', string(P2.ToolUse.Input), 'input preserved');
  C.InputError := TOOL_INPUT_INVALID_JSON_REASON;
  P := MakeToolUsePart(C);
  Json := PartToJSON(P);
  CheckTrue(Pos('input_error', Json) > 0, 'nonempty input_error emitted');
  AssertOk(TryPartFromJSON(Json, P2, Err), Err, 'err part from');
  CheckEqual(TOOL_INPUT_INVALID_JSON_REASON, P2.ToolUse.InputError,
    'input_error round-trip');
  CheckEqual('{}', string(P2.ToolUse.Input), 'sanitized input round-trip');
end;

{ P6 T-P9: CostNanos 编解码（0=未知不上送缺键即0；>0 往返保真；负值软校验红）。 }
procedure TestP9CostNanosCodec;
var
  D, D2: TStreamDelta;
  Json, Err: string;
  U: TTokenUsage;
  Warn: string;
begin
  D := Default(TStreamDelta);
  D.Kind := sdkMessageEnd;
  D.FinishReason := frStop;
  D.HasUsage := True;
  D.Usage := EmptyUsage;
  D.Usage.InputTokens := 1;
  D.Usage.OutputTokens := 2;
  D.Usage.TotalTokens := 3;
  CheckTrue(D.Usage.CostNanos = 0, 'cost defaults unknown');
  Json := StreamDeltaToJSON(D);
  CheckFalse(Pos('cost_nanos', Json) > 0, 'zero cost omitted');
  AssertOk(TryStreamDeltaFromJSON(Json, D2, Err), Err, 'nocost delta from');
  CheckTrue(D2.Usage.CostNanos = 0, 'absent cost parses zero');
  D.Usage.CostNanos := 20000;
  Json := StreamDeltaToJSON(D);
  CheckTrue(Pos('cost_nanos', Json) > 0, 'nonzero cost emitted');
  AssertOk(TryStreamDeltaFromJSON(Json, D2, Err), Err, 'cost delta from');
  CheckEqual(Int64(20000), D2.Usage.CostNanos, 'cost round-trip');
  U := EmptyUsage;
  U.CostNanos := -1;
  CheckFalse(ValidateUsageSoft(U, Warn), 'negative cost soft fail');
  CheckTrue(Length(Warn) > 0, 'cost warn set');
end;

{ R824：protocol.codec json 解析失败文面单源（TryPartFromJSON 自持解析腿 +
  TryParseRootObject 公共前奏腿两处手写；改词须两改；叶常量唯一文本环，
  门测同词钉住）。 }
procedure TestJsonParseErrorSingleSource;
var
  P: TPart;
  M: TMessage;
  E: TEvent;
  Err: string;
begin
  CheckEqual('json parse error', kJsonParseErrorText, 'text single-source');
  { 腿1：TryPartFromJSON 自持解析腿（坏 JSON 直路） }
  CheckFalse(TryPartFromJSON('{r824', P, Err), 'part bad json fails');
  CheckEqual(kJsonParseErrorText, Err, 'part leg single-source');
  { 腿2：TryParseRootObject 公共前奏腿（经 TryMessageFromJSON 真路） }
  CheckFalse(TryMessageFromJSON('{r824', M, Err), 'message bad json fails');
  CheckEqual(kJsonParseErrorText, Err, 'preamble leg single-source');
  { 腿2 第二消费者：TryEventFromJSON 同前奏同词（防单消费者漂移） }
  CheckFalse(TryEventFromJSON('{r824', E, Err), 'event bad json fails');
  CheckEqual(kJsonParseErrorText, Err, 'preamble leg event consumer');
end;

{ K68：thinking part 时长——缺省 0（未知）→ 编码省略 → 解析回 0；
  >0 编解码往返保真（旧存档/新存档双向兼容） }
procedure TestThinkDurationCodec;
var
  P, P2: TPart;
  Json, Err: string;
begin
  P := MakeThinkingPart('r');
  CheckTrue(P.DurationMs = 0, 'duration defaults to 0');
  Json := PartToJSON(P);
  AssertOk(TryPartFromJSON(Json, P2, Err), Err, 'nodur part from');
  CheckTrue(P2.DurationMs = 0, 'absent duration parses 0');

  P.DurationMs := 4200;
  Json := PartToJSON(P);
  AssertOk(TryPartFromJSON(Json, P2, Err), Err, 'dur part from');
  CheckTrue(P2.DurationMs = 4200, 'duration round-trip');
end;

{ ── MOCK full turn — drives SHIPPED FoldStreamDeltas, not a test reimpl ─ }

function InitDelta: TStreamDelta;
begin
  Result.Kind := sdkTextDelta;
  Result.BlockId := '';
  Result.Text := '';
  Result.ToolId := '';
  Result.ToolName := '';
  Result.ToolIndex := -1;
  Result.ToolArgsFrag := '';
  Result.ToolInput := '';
  Result.FinishReason := frUnknown;
  Result.Usage := EmptyUsage;
  Result.HasUsage := False;
  Result.ErrorCode := '';
  Result.ErrorMessage := '';
  Result.Done := False;
end;

procedure TestMessageInitializationConstructor;
var M: TMessage; R: TMessageRole; Json: string;
begin
  for R := Low(TMessageRole) to High(TMessageRole) do
  begin
    M := Default(TMessage);
    M.Cancelled := True;
    M.Phase := mpCommentary;
    M.Budget.TokensUsed := 99;
    M := MakeMessage('fresh', R, [MakeTextPart('new message')]);
    CheckFalse(M.Cancelled, 'fresh constructor clears cancellation');
    CheckEqual(Ord(mpNone), Ord(M.Phase), 'fresh phase');
    CheckEqual(Int64(0), M.Budget.TokensUsed, 'fresh budget');
    Json := MessageToJSON(M);
    CheckEqual(0, Pos('"cancelled"', Json), 'normal wire omits cancellation');
  end;
end;

procedure SeedCancelledTextMessage(out M: TMessage);
begin
  M := MakeMessage('old', mrAssistant, [MakeTextPart('old'), MakeThinkingPart('old thought')]);
  M.Cancelled := True;
  M.Phase := mpCommentary;
  M.Budget.TokensUsed := 99;
  M.Budget.TokensLimit := 100;
  M.Budget.ToolsUsed := 7;
  M.Budget.ToolsLimit := 8;
end;

procedure CheckFreshTextMessage(const M: TMessage; R: TMessageRole);
begin
  CheckFalse(M.Cancelled, 'fresh text clears cancellation');
  CheckEqual('fresh', M.Id, 'fresh text id');
  CheckEqual(Ord(R), Ord(M.Role), 'fresh text role');
  CheckEqual(1, Length(M.Parts), 'fresh text owns exactly one part');
  CheckEqual(Ord(pkText), Ord(M.Parts[0].Kind), 'fresh text part kind');
  CheckEqual('new text', M.Parts[0].Text, 'fresh text content');
  CheckEqual(Ord(mpNone), Ord(M.Phase), 'fresh text phase');
  CheckEqual(Int64(0), M.Budget.TokensUsed, 'fresh text tokens used');
  CheckEqual(Int64(0), M.Budget.TokensLimit, 'fresh text tokens limit');
  CheckEqual(Int64(0), M.Budget.ToolsUsed, 'fresh text tools used');
  CheckEqual(Int64(0), M.Budget.ToolsLimit, 'fresh text tools limit');
  CheckEqual(0, Pos('"cancelled"', MessageToJSON(M)), 'fresh text wire omits cancellation');
end;

procedure TestTextMessageInitializationConstructor;
var M: TMessage; R: TMessageRole;
begin
  for R := Low(TMessageRole) to High(TMessageRole) do
  begin
    SeedCancelledTextMessage(M);
    M := MakeTextMessage('fresh', R, 'new text');
    CheckFreshTextMessage(M, R);
  end;
end;

procedure TestTextMessageInitializationTrySuccess;
var M: TMessage; R: TMessageRole; Err: string;
begin
  for R := Low(TMessageRole) to High(TMessageRole) do
  begin
    SeedCancelledTextMessage(M);
    AssertOk(TryMakeTextMessage('fresh', RoleToStr(R), 'new text', M, Err), Err,
      'strict text constructor accepts known role');
    CheckFreshTextMessage(M, R);
  end;
end;

procedure TestTextMessageInitializationTryFailure;
var M: TMessage; Err: string;
begin
  SeedCancelledTextMessage(M);
  CheckFalse(TryMakeTextMessage('ignored', 'unknown', 'new text', M, Err),
    'unknown role rejected');
  CheckFalse(M.Cancelled, 'failed text constructor clears cancellation');
  CheckEqual('', M.Id, 'failed text id');
  CheckEqual(Ord(mrUser), Ord(M.Role), 'failed text keeps default role');
  CheckEqual(0, Length(M.Parts), 'failed text clears old parts');
  CheckEqual(Ord(mpNone), Ord(M.Phase), 'failed text default phase');
  CheckEqual(Int64(0), M.Budget.TokensUsed, 'failed text zero budget');
  CheckEqual(UnknownRoleText('unknown'), Err, 'unknown role error stays stable');
end;

procedure TestMessageInitializationCompleteFold;
var D: TStreamDelta; Ds: array of TStreamDelta; M, Decoded: TMessage; Err, Json: string;
begin
  SetLength(Ds, 1);
  D := InitDelta; D.Kind := sdkTextDelta; D.Text := 'cancelled prefix'; Ds[0] := D;
  AssertOk(FoldStreamDeltasPartial(Ds, 'partial', M, Err), Err, 'seed actual partial');
  CheckTrue(M.Cancelled, 'partial owns explicit marker');
  SetLength(Ds, 2);
  Ds[0].Text := 'complete reply';
  D := InitDelta; D.Kind := sdkMessageEnd; D.Done := True; D.FinishReason := frStop; Ds[1] := D;
  AssertOk(FoldStreamDeltas(Ds, 'complete', M, Err), Err, 'reuse complete fold');
  CheckFalse(M.Cancelled, 'full fold clears previous partial marker');
  CheckEqual(Ord(mpFinalAnswer), Ord(M.Phase), 'full fold phase retained');
  Json := MessageToJSON(M);
  CheckEqual(0, Pos('"cancelled"', Json), 'complete wire omits cancellation');
  AssertOk(TryMessageFromJSON(Json, Decoded, Err), Err, 'normal codec roundtrip');
  CheckFalse(Decoded.Cancelled, 'normal codec retains false');
end;

procedure TestMessageInitializationFailure;
var M: TMessage; B: TAssistantBuild; Err: string;
begin
  M := MakeMessage('old', mrAssistant, [MakeTextPart('old')]);
  M.Cancelled := True;
  B := InitAssistantBuild;
  CheckFalse(FinishAssistantMessage(B, 'unfinished', M, Err), 'unfinished fails');
  CheckEqual('', M.Id, 'failed finish clears id');
  CheckFalse(M.Cancelled, 'failed finish clears old cancellation');
end;

procedure TestMessageInitializationEarlyFailure;
var D: TStreamDelta; Ds: array of TStreamDelta; M: TMessage; Err: string;
begin
  M := MakeMessage('old', mrAssistant, [MakeTextPart('old')]);
  M.Cancelled := True;
  SetLength(Ds, 1);
  D := InitDelta; D.Kind := sdkError; D.ErrorCode := 'invalid'; D.ErrorMessage := 'broken'; Ds[0] := D;
  CheckFalse(FoldStreamDeltas(Ds, 'failed', M, Err), 'early error delta fails');
  CheckEqual('', M.Id, 'early fold error clears id');
  CheckEqual(0, Length(M.Parts), 'early fold error clears prior text');
  CheckFalse(M.Cancelled, 'early fold error clears old cancellation');
end;

{ R-B82 MC2b-S1：取消半截折叠（安全前缀规则，对照 deepseek
  assembler.interruptedBlocks：只保留 closed/open 的 text/thinking 公开
  前缀，工具调用一律不入历史——避免伪造结果）。 }
procedure TestFoldPartialOnCancel;
var
  Deltas: array of TStreamDelta;
  D: TStreamDelta;
  M: TMessage;
  Err: string;
  Calls: TToolCallArray;
begin
  { text → tool_use_start/args（未闭合）→ thinking → 取消（无 message_end）。 }
  SetLength(Deltas, 4);
  D := InitDelta;
  D.Kind := sdkTextDelta;
  D.Text := 'partial answer ';
  Deltas[0] := D;
  D := InitDelta;
  D.Kind := sdkToolUseStart;
  D.ToolId := 'c1';
  D.ToolName := 'Exec';
  Deltas[1] := D;
  D := InitDelta;
  D.Kind := sdkToolUseDelta;
  D.ToolId := 'c1';
  D.ToolArgsFrag := '{"cmd":';
  Deltas[2] := D;
  D := InitDelta;
  D.Kind := sdkThinkingDelta;
  D.Text := 'still thinking';
  Deltas[3] := D;
  AssertOk(FoldStreamDeltasPartial(Deltas, 'pc1', M, Err), Err, 'partial fold');
  CheckTrue(M.Cancelled, 'cancelled marker set');
  CheckEqual('pc1', M.Id, 'id carried');
  CheckEqual(Ord(mrAssistant), Ord(M.Role), 'assistant role');
  CheckEqual(Ord(mpCommentary), Ord(M.Phase), 'partial is commentary');
  { 只有公开前缀且保持流顺序：text（先流）→ thinking（后流），工具不入。 }
  CheckEqual(Int64(2), Int64(Length(M.Parts)), 'two public parts');
  CheckEqual(Ord(pkText), Ord(M.Parts[0].Kind), 'text first');
  CheckEqual('partial answer ', M.Parts[0].Text, 'text kept verbatim');
  CheckEqual(Ord(pkThinking), Ord(M.Parts[1].Kind), 'thinking second');
  CheckEqual('still thinking', M.Parts[1].Text, 'thinking kept');
  Calls := CollectToolUses(M);
  CheckEqual(Int64(0), Int64(Length(Calls)), 'no tool parts in partial');
  AssertOk(ValidateMessage(M, Err), Err, 'partial message valid');
  { 完整折叠函数不受影响：同一流走 FoldStreamDeltas 必失败（无 end）。 }
  CheckFalse(FoldStreamDeltas(Deltas, 'px', M, Err), 'full fold still strict');
end;

{ R-B82：空前缀（纯工具流/空流）不补造空回答——False 且消息为空。 }
procedure TestFoldPartialEmptyPrefix;
var
  Deltas: array of TStreamDelta;
  D: TStreamDelta;
  M: TMessage;
  Err: string;
begin
  SetLength(Deltas, 1);
  D := InitDelta;
  D.Kind := sdkToolUseStart;
  D.ToolId := 'c1';
  D.ToolName := 'Exec';
  Deltas[0] := D;
  CheckFalse(FoldStreamDeltasPartial(Deltas, 'pc2', M, Err),
    'tool-only prefix refuses');
  CheckEqual('', M.Id, 'no message fabricated');
  SetLength(Deltas, 0);
  CheckFalse(FoldStreamDeltasPartial(Deltas, 'pc3', M, Err),
    'empty stream refuses');
  { text 空白段同样拒绝（非空白才保留）。 }
  SetLength(Deltas, 1);
  D := InitDelta;
  D.Kind := sdkTextDelta;
  D.Text := '   ';
  Deltas[0] := D;
  CheckFalse(FoldStreamDeltasPartial(Deltas, 'pc4', M, Err),
    'whitespace-only prefix refuses');
end;

{ R-B82：cancelled 标记编解码——true 才写出（正常消息 wire 逐字节不变）；
  旧 payload 缺键按 False 解析（向后兼容）；false 显式写出也解析回 False。 }
procedure TestCodecCancelledRoundTrip;
var
  M, M2: TMessage;
  Json, Err: string;
begin
  M := MakeTextMessage('cc1', mrAssistant, 'half answer');
  CheckFalse(M.Cancelled, 'default false');
  Json := MessageToJSON(M);
  CheckFalse(Pos('"cancelled"', Json) > 0, 'normal wire has no cancelled key');
  AssertOk(TryMessageFromJSON(Json, M2, Err), Err, 'legacy parse');
  CheckFalse(M2.Cancelled, 'legacy payload defaults false');
  { 显式 true。 }
  M.Cancelled := True;
  Json := MessageToJSON(M);
  CheckTrue(Pos('"cancelled":true', Json) > 0, 'true serialized');
  AssertOk(TryMessageFromJSON(Json, M2, Err), Err, 'cancelled parse');
  CheckTrue(M2.Cancelled, 'cancelled round-trips');
  { 显式 false 键同样解析（防御手改档位）。 }
  Json := '{"id":"cc2","role":"assistant","cancelled":false,' +
    '"parts":[{"kind":"text","text":"x"}]}';
  AssertOk(TryMessageFromJSON(Json, M2, Err), Err, 'explicit false parse');
  CheckFalse(M2.Cancelled, 'explicit false parses false');
  { 非 bool 值拒绝（fail-closed，不静默当 false）。 }
  Json := '{"id":"cc3","role":"assistant","cancelled":"yes",' +
    '"parts":[{"kind":"text","text":"x"}]}';
  CheckFalse(TryMessageFromJSON(Json, M2, Err), 'non-bool cancelled rejected');
end;

procedure TestTryMakeTextMessageStrict;
var
  M: TMessage;
  Err: string;
begin
  CheckFalse(TryMakeTextMessage('x', 'narrator', 'hi', M, Err), 'reject bad role');
  CheckContains(Err, 'role', 'err');
  AssertOk(TryMakeTextMessage('x', 'user', 'hi', M, Err), Err, 'ok role');
  CheckEqual(Ord(mrUser), Ord(M.Role), 'role');
end;

procedure TestOwnedJsonValidate;
var
  Err: string;
  C: TToolCall;
begin
  CheckTrue(IsValidOwnedJson(''), 'empty unset ok');
  CheckTrue(IsValidOwnedJson('{"a":1}'), 'object ok');
  CheckFalse(IsValidOwnedJson('{not-json'), 'broken');
  CheckFalse(ValidateOwnedJson('{broken', Err), 'validate fails');
  C := MakeToolCall('c', 'N', '{bad', tsPending);
  CheckFalse(ValidateToolCall(C, Err), 'tool input bad json');
end;

{ R925：message_end 时仍有 open tool（流在 tool_use_end 前截断 / 输出
  上限）→ 合成带 InputError 的调用，不炸整轮；frLength 给专门文面。 }
procedure TestFoldIncompleteToolRecoverable;
var
  Deltas: array of TStreamDelta;
  D: TStreamDelta;
  M: TMessage;
  Err: string;
  Calls: TToolCallArray;
begin
  SetLength(Deltas, 2);
  D := InitDelta;
  D.Kind := sdkToolUseStart;
  D.ToolId := 't';
  D.ToolName := 'X';
  Deltas[0] := D;
  D := InitDelta;
  D.Kind := sdkMessageEnd;
  D.FinishReason := frLength;
  D.Done := True;
  Deltas[1] := D;
  AssertOk(FoldStreamDeltas(Deltas, 'a1', M, Err), Err, 'truncated tool fold');
  Calls := CollectToolUses(M);
  CheckEqual(1, Length(Calls), 'one incomplete call');
  CheckEqual('{}', string(Calls[0].Input), 'input sanitized');
  CheckEqual(TOOL_INPUT_LENGTH_REASON, Calls[0].InputError, 'length reason');
  Deltas[1].FinishReason := frStop;
  AssertOk(FoldStreamDeltas(Deltas, 'a2', M, Err), Err, 'stop open tool fold');
  Calls := CollectToolUses(M);
  CheckEqual(1, Length(Calls), 'one incomplete call (stop)');
  CheckEqual(TOOL_INPUT_INCOMPLETE_REASON, Calls[0].InputError,
    'incomplete reason');
end;

{ R929：流终态分类单源——长度截断与内容过滤必须可区分；无 message_end
  视为未知（交给既有缺失终态路径），不得被当成 truncated。 }
procedure TestR929StreamFinishClassification;
var
  D: array[0..1] of TStreamDelta;
begin
  D[0] := InitDelta;
  D[0].Kind := sdkTextDelta;
  D[0].Text := 'cut';
  D[1] := InitDelta;
  D[1].Kind := sdkMessageEnd;
  D[1].FinishReason := frLength;
  D[1].Done := True;
  CheckEqual(Ord(frLength), Ord(StreamDeltasFinalFinish(D)), 'final=length');
  CheckTrue(StreamDeltasTruncated(D), 'length truncated');
  CheckFalse(StreamDeltasContentFiltered(D), 'length not filter');
  D[1].FinishReason := frContentFilter;
  CheckTrue(StreamDeltasContentFiltered(D), 'filter detected');
  CheckFalse(StreamDeltasTruncated(D), 'filter not truncated');
  D[1].FinishReason := frStop;
  CheckFalse(StreamDeltasTruncated(D), 'stop not truncated');
  CheckEqual(Ord(frStop), Ord(StreamDeltasFinalFinish(D)), 'final=stop');
  CheckEqual(Ord(frUnknown), Ord(StreamDeltasFinalFinish(D[0..0])),
    'no message_end = unknown');
end;

{ R925：cancel/error 终态不合成——不能把取消/错误伪装成可重试工具错误。 }
procedure TestFoldIncompleteToolCancelHardFails;
var
  Deltas: array of TStreamDelta;
  D: TStreamDelta;
  M: TMessage;
  Err: string;
begin
  SetLength(Deltas, 2);
  D := InitDelta;
  D.Kind := sdkToolUseStart;
  D.ToolId := 't';
  D.ToolName := 'X';
  Deltas[0] := D;
  D := InitDelta;
  D.Kind := sdkMessageEnd;
  D.FinishReason := frCancelled;
  D.Done := True;
  Deltas[1] := D;
  CheckFalse(FoldStreamDeltas(Deltas, 'a3', M, Err), 'cancelled open tool fails');
  CheckContains(Err, 'open tool', 'cancel err');
  Deltas[1].FinishReason := frError;
  CheckFalse(FoldStreamDeltas(Deltas, 'a4', M, Err), 'error open tool fails');
  CheckContains(Err, 'open tool', 'error err');
end;

{ K68：FoldStreamDeltas 可选 AThinkMs 盖章首个 pkThinking part
  （runtime 实时测量首段思考窗口；0=未知不盖章，后续 think part 不盖） }
procedure TestFoldStampsThinkDuration;
var
  Deltas: array of TStreamDelta;
  D: TStreamDelta;
  M: TMessage;
  Err: string;
begin
  SetLength(Deltas, 4);
  D := InitDelta;
  D.Kind := sdkThinkingDelta;
  D.Text := 'ponder';
  Deltas[0] := D;
  D := InitDelta;
  D.Kind := sdkThinkingDelta;
  D.Text := ' more';
  Deltas[1] := D;
  D := InitDelta;
  D.Kind := sdkTextDelta;
  D.Text := 'answer';
  Deltas[2] := D;
  D := InitDelta;
  D.Kind := sdkMessageEnd;
  D.FinishReason := frStop;
  D.Done := True;
  Deltas[3] := D;

  AssertOk(FoldStreamDeltas(Deltas, 'm1', M, Err, 4200), Err, 'fold dur');
  CheckTrue(System.Length(M.Parts) >= 1, 'parts exist');
  CheckEqual(Ord(pkThinking), Ord(M.Parts[0].Kind), 'first part thinking');
  CheckTrue(M.Parts[0].DurationMs = 4200, 'duration stamped');
  CheckTrue(M.Parts[1].DurationMs = 0, 'text part unstamped');

  AssertOk(FoldStreamDeltas(Deltas, 'm2', M, Err), Err, 'fold nodur');
  CheckTrue(M.Parts[0].DurationMs = 0, 'unknown window leaves 0');
end;

{ K73：多段思考窗口逐段盖章——第 k 个 pkThinking part 盖 List[k]；
  列表短于 part 数余下不盖；单值重载仍只盖首窗 }
procedure TestFoldStampsMultipleThinkDurations;
var
  Deltas: array of TStreamDelta;
  D: TStreamDelta;
  M: TMessage;
  Err: string;
  L: TInt64Array;

  procedure AddDelta(AKind: TStreamDeltaKind; const AText: string);
  begin
    SetLength(Deltas, Length(Deltas) + 1);
    D := InitDelta;
    D.Kind := AKind;
    D.Text := AText;
    if AKind = sdkMessageEnd then
    begin
      D.FinishReason := frStop;
      D.Done := True;
    end;
    Deltas[High(Deltas)] := D;
  end;

begin
  { think | text | think | text | think + end → 三个思考 part }
  SetLength(Deltas, 0);
  AddDelta(sdkThinkingDelta, 'w1');
  AddDelta(sdkTextDelta, 'a1');
  AddDelta(sdkThinkingDelta, 'w2');
  AddDelta(sdkTextDelta, 'a2');
  AddDelta(sdkThinkingDelta, 'w3');
  AddDelta(sdkMessageEnd, '');

  SetLength(L, 3);
  L[0] := 1000; L[1] := 2000; L[2] := 3000;
  AssertOk(FoldStreamDeltas(Deltas, 'k73a', M, Err, L), Err, 'fold multi');
  CheckTrue(System.Length(M.Parts) = 5, 'five parts');
  CheckEqual(Ord(pkThinking), Ord(M.Parts[0].Kind), 'p0 think');
  CheckEqual(Ord(pkText), Ord(M.Parts[1].Kind), 'p1 text');
  CheckEqual(Ord(pkThinking), Ord(M.Parts[2].Kind), 'p2 think');
  CheckEqual(Ord(pkThinking), Ord(M.Parts[4].Kind), 'p4 think');
  CheckTrue(M.Parts[0].DurationMs = 1000, 'window1 stamped');
  CheckTrue(M.Parts[2].DurationMs = 2000, 'window2 stamped');
  CheckTrue(M.Parts[4].DurationMs = 3000, 'window3 stamped');
  CheckTrue(M.Parts[1].DurationMs = 0, 'text part unstamped');

  { 列表短于 part 数：余下思考 part 不盖（向后兼容） }
  SetLength(L, 1);
  L[0] := 1500;
  AssertOk(FoldStreamDeltas(Deltas, 'k73b', M, Err, L), Err, 'fold short');
  CheckTrue(M.Parts[0].DurationMs = 1500, 'first stamped only');
  CheckTrue(M.Parts[2].DurationMs = 0, 'second unstamped when list short');
  CheckTrue(M.Parts[4].DurationMs = 0, 'third unstamped when list short');

  { 单值重载 = 首窗（K68 兼容面） }
  AssertOk(FoldStreamDeltas(Deltas, 'k73c', M, Err, 4200), Err, 'fold single');
  CheckTrue(M.Parts[0].DurationMs = 4200, 'single stamps first only');
  CheckTrue(M.Parts[2].DurationMs = 0, 'single leaves second unstamped');
end;

{ K71:deltas 含 transport_error sdkError = 头后传输中断（runtime 整轮
  重试的判定源；其余错误码/纯文本/空序列均不判中断） }
procedure TestStreamBreakDetect;
var
  Ds: array of TStreamDelta;
  D: TStreamDelta;
begin
  SetLength(Ds, 0);
  CheckFalse(StreamDeltasTransportBroken(Ds), 'empty not broken');

  SetLength(Ds, 1);
  Ds[0] := Default(TStreamDelta);
  Ds[0].Kind := sdkTextDelta;
  Ds[0].Text := 'par';
  CheckFalse(StreamDeltasTransportBroken(Ds), 'plain text not broken');

  SetLength(Ds, 2);
  D := Default(TStreamDelta);
  D.Kind := sdkError;
  D.ErrorCode := 'transport_error';
  D.ErrorMessage := 'connection reset by peer';
  Ds[1] := D;
  CheckTrue(StreamDeltasTransportBroken(Ds), 'transport_error detected');

  D.ErrorCode := 'protocol_malformed';
  Ds[1] := D;
  CheckFalse(StreamDeltasTransportBroken(Ds), 'non-transport not broken');
end;

procedure TestMockFullTurn;
var
  User, Asst, ToolMsg, Asst2: TMessage;
  Deltas: array of TStreamDelta;
  D: TStreamDelta;
  ToolUses: TToolCallArray;
  Res: TToolResult;
  EvUser, EvAsst, EvTool, Ev2: TEvent;
  Events: array of TEvent;
  Json, Err: string;
  I: Integer;
  Spec: TToolSpec;
  Build: TAssistantBuild;
begin
  { 1) user message + typed event helper }
  User := MakeTextMessage('u1', mrUser, 'read README and summarize');
  AssertOk(ValidateMessage(User, Err), Err, 'user ok');
  EvUser := MakeMessageAppendedEvent('e1', '2026-07-31T00:00:00Z', 'runtime', User);
  AssertOk(ValidateEvent(EvUser, Err), Err, 'ev user');
  CheckEqual(EK_MESSAGE_APPENDED, EvUser.Kind, 'kind');

  { 2) mock provider StreamDelta sequence }
  SetLength(Deltas, 7);
  D := InitDelta;
  D.Kind := sdkThinkingDelta;
  D.Text := 'need to read file';
  Deltas[0] := D;

  D := InitDelta;
  D.Kind := sdkTextDelta;
  D.Text := 'I will read README. ';
  Deltas[1] := D;

  D := InitDelta;
  D.Kind := sdkToolUseStart;
  D.ToolId := 'call_1';
  D.ToolName := 'ReadFile';
  D.ToolIndex := 0;
  Deltas[2] := D;

  D := InitDelta;
  D.Kind := sdkToolUseDelta;
  D.ToolId := 'call_1';
  D.ToolArgsFrag := '{"path":"READ';
  Deltas[3] := D;

  D := InitDelta;
  D.Kind := sdkToolUseEnd;
  D.ToolId := 'call_1';
  D.ToolName := 'ReadFile';
  D.ToolInput := '{"path":"README.md"}';
  Deltas[4] := D;

  D := InitDelta;
  D.Kind := sdkTextDelta;
  D.Text := 'Then summarize.';
  Deltas[5] := D;

  D := InitDelta;
  D.Kind := sdkMessageEnd;
  D.FinishReason := frToolCalls;
  D.HasUsage := True;
  D.Usage.InputTokens := 100;
  D.Usage.OutputTokens := 40;
  D.Usage.ReasoningTokens := 10;
  D.Usage.TotalTokens := 140;
  D.Done := True;
  Deltas[6] := D;

  { codec rehydrate each delta — wire shape round-trip on real codec }
  for I := 0 to High(Deltas) do
  begin
    Json := StreamDeltaToJSON(Deltas[I]);
    AssertOk(TryStreamDeltaFromJSON(Json, D, Err), Err,
      'delta rt ' + StreamDeltaKindToStr(Deltas[I].Kind));
    Deltas[I] := D;
  end;

  { SHIPPED fold — not a test-local reimplementation }
  AssertOk(FoldStreamDeltas(Deltas, 'asst-1', Asst, Err), Err, 'FoldStreamDeltas');
  CheckEqual(Ord(mrAssistant), Ord(Asst.Role), 'asst role');
  CheckEqual('asst-1', Asst.Id, 'id from fold');
  CheckTrue(Length(Asst.Parts) >= 2, 'has parts');
  CheckEqual(Ord(mpCommentary), Ord(Asst.Phase), 'tool_calls → commentary');
  CheckEqual(Int64(30), VisibleOutputTokens(Deltas[6].Usage), 'visible out');
  CheckEqual(Int64(140), Asst.Budget.TokensUsed, 'budget from usage');

  ToolUses := CollectToolUses(Asst);
  CheckEqual(Int64(1), Int64(Length(ToolUses)), 'one tool use');
  CheckEqual('call_1', ToolUses[0].Id, 'tool id');
  CheckEqual('ReadFile', ToolUses[0].Name, 'tool name');
  CheckTrue(Pos('README', string(ToolUses[0].Input)) > 0, 'tool input path');

  EvAsst := MakeMessageAppendedEvent('e2', '2026-07-31T00:00:01Z', 'runtime', Asst);
  AssertOk(ValidateEvent(EvAsst, Err), Err, 'ev asst');

  { 3) tool result mock }
  Spec := MakeToolSpec('ReadFile', 'read file',
    '{"type":"object"}', pcRead, seFilesystem);
  AssertOk(ValidateToolSpec(Spec, Err), Err, 'spec');
  CheckTrue(PermissionClassAllowsParallel(Spec.Class_), 'read parallel');

  Res := MakeToolResultOkText('call_1', '# code888'#10'flagship agent');
  AssertOk(ValidateToolResult(Res, Err), Err, 'result');
  ToolMsg := MakeMessage('t1', mrTool, [MakeToolResultPart(Res)]);
  AssertOk(ValidateMessage(ToolMsg, Err), Err, 'tool msg');
  CheckEqual(Int64(1), Int64(Length(CollectToolResults(ToolMsg))), 'collect result');

  EvTool := MakeEvent('e3', '2026-07-31T00:00:02Z', 'tools',
    EK_TOOL_RESULT_APPENDED, ToolResultToJSON(Res));
  AssertOk(ValidateEvent(EvTool, Err), Err, 'ev tool');

  { 4) Event track round-trip }
  SetLength(Events, 3);
  Events[0] := EvUser;
  Events[1] := EvAsst;
  Events[2] := EvTool;
  for I := 0 to High(Events) do
  begin
    Json := EventToJSON(Events[I]);
    AssertOk(TryEventFromJSON(Json, Ev2, Err), Err, 'event line ' + Events[I].Id);
    CheckEqual(Events[I].Kind, Ev2.Kind, 'kind preserved');
    CheckTrue(IsStableEventKind(Ev2.Kind), 'stable kind');
  end;

  { 5) Message JSON round-trip }
  Json := MessageToJSON(Asst);
  AssertOk(TryMessageFromJSON(Json, Asst2, Err), Err, 'asst message rt');
  CheckEqual(Asst.Id, Asst2.Id, 'id');
  CheckEqual(Int64(Length(CollectToolUses(Asst2))), Int64(1), 'tools still in parts');
  CheckFalse(Pos('"tools"', Json) > 0, 'still no tools[] key');

  { 6) second completion via ApplyStreamDelta step-by-step (same shipped API) }
  Build := InitAssistantBuild;
  D := InitDelta;
  D.Kind := sdkTextDelta;
  D.Text := 'README is the project entry.';
  AssertOk(ApplyStreamDelta(Build, D, Err), Err, 'apply text');
  D := InitDelta;
  D.Kind := sdkMessageEnd;
  D.FinishReason := frStop;
  D.HasUsage := True;
  D.Usage.InputTokens := 200;
  D.Usage.OutputTokens := 20;
  D.Done := True;
  AssertOk(ApplyStreamDelta(Build, D, Err), Err, 'apply end');
  AssertOk(FinishAssistantMessage(Build, 'asst-2', Asst, Err), Err, 'finish');
  CheckEqual(Ord(mpFinalAnswer), Ord(Asst.Phase), 'stop → final_answer');
  CheckEqual(Int64(0), Int64(Length(CollectToolUses(Asst))), 'no tools in final');
  CheckEqual(Ord(pkText), Ord(Asst.Parts[0].Kind), 'final is text part');
  CheckTrue(Pos('README', Asst.Parts[0].Text) > 0, 'final text');
end;

procedure TestToolSpecRoundTrip;
var
  S, S2: TToolSpec;
  Json, Err: string;
begin
  S := MakeToolSpec('GitStatus', 'git status', '{}', pcRead, seNone);
  Json := ToolSpecToJSON(S);
  AssertOk(TryToolSpecFromJSON(Json, S2, Err), Err, 'spec codec');
  CheckEqual(S.Name, S2.Name, 'name');
  CheckEqual(Ord(S.Class_), Ord(S2.Class_), 'class');
end;

procedure TestToolExposureCodec;
var
  S, S2: TToolSpec;
  Json, Err: string;
begin
  { S6: MakeToolSpec 默认 teDirect }
  S := MakeToolSpec('ToolA', 'a', '{}', pcRead, seNone);
  CheckEqual(Ord(teDirect), Ord(S.Exposure), 'default exposure');

  { MakeToolSpecEx teHidden round-trip }
  S := MakeToolSpecEx('ToolB', 'b', '{}', pcWrite, seFilesystem, teHidden);
  CheckEqual(Ord(teHidden), Ord(S.Exposure), 'hidden exposure');
  Json := ToolSpecToJSON(S);
  AssertOk(TryToolSpecFromJSON(Json, S2, Err), Err, 'hidden spec codec');
  CheckEqual(Ord(teHidden), Ord(S2.Exposure), 'hidden after round-trip');

  { teDeferred round-trip }
  S := MakeToolSpecEx('ToolC', 'c', '{}', pcMeta, seSessionMeta, teDeferred);
  Json := ToolSpecToJSON(S);
  AssertOk(TryToolSpecFromJSON(Json, S2, Err), Err, 'deferred spec codec');
  CheckEqual(Ord(teDeferred), Ord(S2.Exposure), 'deferred after round-trip');

  { 缺失 exposure 字段 → 默认 teDirect }
  Json := '{"name":"ToolD","description":"d","input":{},"class":"pure","side_effect":"none"}';
  AssertOk(TryToolSpecFromJSON(Json, S2, Err), Err, 'missing exposure codec');
  CheckEqual(Ord(teDirect), Ord(S2.Exposure), 'missing exposure defaults direct');
end;

procedure TestStreamDeltaCodec;
var
  D, D2: TStreamDelta;
  Json, Err: string;
begin
  D.Kind := sdkMessageEnd;
  D.BlockId := '';
  D.Text := '';
  D.ToolId := '';
  D.ToolName := '';
  D.ToolIndex := -1;
  D.ToolArgsFrag := '';
  D.ToolInput := '';
  D.FinishReason := frStop;
  D.Usage := EmptyUsage;
  D.Usage.InputTokens := 1;
  D.HasUsage := True;
  D.ErrorCode := '';
  D.ErrorMessage := '';
  D.Done := True;
  Json := StreamDeltaToJSON(D);
  AssertOk(TryStreamDeltaFromJSON(Json, D2, Err), Err, 'delta codec');
  CheckEqual(Ord(sdkMessageEnd), Ord(D2.Kind), 'kind');
  CheckEqual(Ord(frStop), Ord(D2.FinishReason), 'finish');
  CheckTrue(D2.HasUsage, 'has usage');
  CheckEqual(Int64(1), D2.Usage.InputTokens, 'tokens');
  CheckTrue(D2.Done, 'done');
end;

{ ── S8: ToolCapabilities 测试 ──────────────────────────────────────────── }

procedure TestToolCapabilitiesDefault;
var
  C: TToolCapabilities;
begin
  C := DefaultToolCapabilities;
  CheckFalse(C.Parallel, 'default parallel false');
  CheckFalse(C.Idempotent, 'default idempotent false');
  CheckFalse(C.NeedsConfirm, 'default needs_confirm false');
  CheckEqual(0, C.Timeout, 'default timeout 0');
  CheckFalse(C.Streamable, 'default streamable false');
  CheckFalse(C.IsReadOnly, 'default is_readonly false');
end;

procedure TestToolCapabilitiesCodecRoundTrip;
var
  C, C2: TToolCapabilities;
  Json: string;
begin
  C.Parallel := True;
  C.Idempotent := True;
  C.NeedsConfirm := False;
  C.Timeout := 30000;
  C.Streamable := True;
  C.IsReadOnly := True;
  Json := ToolCapabilitiesToJSON(C);
  CheckTrue(TryToolCapabilitiesFromJSON(Json, C2), 'parse ok');
  CheckTrue(C2.Parallel, 'parallel');
  CheckTrue(C2.Idempotent, 'idempotent');
  CheckFalse(C2.NeedsConfirm, 'needs_confirm');
  CheckEqual(30000, C2.Timeout, 'timeout');
  CheckTrue(C2.Streamable, 'streamable');
  CheckTrue(C2.IsReadOnly, 'is_readonly');
  { 审计 L0#2：复用 TryParseRootObject 后行为须逐字等价——坏 JSON / 根非对象
    都返 False 且不抛；合法往返不变。 }
  CheckFalse(TryToolCapabilitiesFromJSON('{bad', C2), 'malformed json false');
  CheckFalse(TryToolCapabilitiesFromJSON('[1,2]', C2), 'root not object false');
  CheckTrue(TryToolCapabilitiesFromJSON('{}', C2), 'empty object ok');
  CheckFalse(C2.Parallel, 'empty object defaults');
end;

procedure TestToolCapabilitiesSpecRoundTrip;
var
  S, S2: TToolSpec;
  Json, Err: string;
  Cap: TToolCapabilities;
begin
  Cap.Parallel := True;
  Cap.Idempotent := False;
  Cap.NeedsConfirm := False;
  Cap.Timeout := 0;
  Cap.Streamable := False;
  Cap.IsReadOnly := True;

  S := MakeToolSpecCap('Reader', 'read', '{}', pcRead, seFilesystem, teDirect, Cap);
  CheckTrue(S.Capabilities.Parallel, 'spec parallel');
  CheckTrue(S.Capabilities.IsReadOnly, 'spec readonly');

  Json := ToolSpecToJSON(S);
  AssertOk(TryToolSpecFromJSON(Json, S2, Err), Err, 'spec codec');
  CheckTrue(S2.Capabilities.Parallel, 'rt parallel');
  CheckTrue(S2.Capabilities.IsReadOnly, 'rt readonly');
  CheckFalse(S2.Capabilities.Idempotent, 'rt idempotent');
end;

procedure TestToolCapabilitiesSpecDefaults;
var
  S: TToolSpec;
  Json, Err: string;
begin
  { MakeToolSpec 默认 Capabilities 全 false }
  S := MakeToolSpec('Def', 'default', '{}', pcRead, seNone);
  CheckFalse(S.Capabilities.Parallel, 'default spec parallel');
  CheckFalse(S.Capabilities.IsReadOnly, 'default spec readonly');
  CheckFalse(S.Capabilities.Streamable, 'default spec streamable');

  { JSON 缺失 capabilities 字段 → 默认全 false }
  Json := '{"name":"NoCap","description":"x","input":{},"class":"pure","side_effect":"none","exposure":"direct"}';
  AssertOk(TryToolSpecFromJSON(Json, S, Err), Err, 'missing cap');
  CheckFalse(S.Capabilities.Parallel, 'missing parallel');
  CheckFalse(S.Capabilities.IsReadOnly, 'missing readonly');
end;

{ S10: 审批存储测试 }
procedure TestApprovalStoreEmpty;
var
  Store: TApprovalStore;
  Approved: Boolean;
begin
  Store := EmptyApprovalStore;
  CheckEqual(0, Length(Store.Entries), 'empty store');
  CheckFalse(ApprovalStoreHas(Store, 'any', Approved), 'not found in empty');
end;

procedure TestApprovalStorePutHas;
var
  Store: TApprovalStore;
  Approved: Boolean;
begin
  Store := EmptyApprovalStore;
  CheckTrue(ApprovalStorePut(Store, 'tool:input', True), 'put ok');
  CheckEqual(1, Length(Store.Entries), '1 entry');
  CheckTrue(ApprovalStoreHas(Store, 'tool:input', Approved), 'found');
  CheckTrue(Approved, 'approved');

  CheckTrue(ApprovalStorePut(Store, 'tool2:input2', False), 'put denied');
  CheckEqual(2, Length(Store.Entries), '2 entries');
  CheckTrue(ApprovalStoreHas(Store, 'tool2:input2', Approved), 'found denied');
  CheckFalse(Approved, 'denied');

  CheckFalse(ApprovalStoreHas(Store, 'unknown:key', Approved), 'unknown not found');
end;

procedure TestApprovalStoreOverwrite;
var
  Store: TApprovalStore;
  Approved: Boolean;
begin
  Store := EmptyApprovalStore;
  ApprovalStorePut(Store, 'tool:x', False);
  CheckTrue(ApprovalStoreHas(Store, 'tool:x', Approved), 'found');
  CheckFalse(Approved, 'originally denied');

  ApprovalStorePut(Store, 'tool:x', True);
  CheckEqual(1, Length(Store.Entries), 'still 1 entry');
  CheckTrue(ApprovalStoreHas(Store, 'tool:x', Approved), 'found after overwrite');
  CheckTrue(Approved, 'now approved');
end;

{ T1：精确键 Put 4096 有界；满表新键 fail-closed（False），既有键更新仍 True。
  与 PutAlways/kApprovalMaxEntries 同值同语义。 }
procedure TestApprovalStorePutBounded4096;
var
  Store: TApprovalStore;
  Approved: Boolean;
  I: Integer;
begin
  Store := EmptyApprovalStore;
  for I := 1 to 4096 do
    CheckTrue(ApprovalStorePut(Store, 'bnd:' + IntToStr(I), True), 'fill ok');
  CheckEqual(4096, Length(Store.Entries), 'full at 4096');
  CheckFalse(ApprovalStorePut(Store, 'bnd:new-key', True), 'shed new key when full');
  CheckEqual(4096, Length(Store.Entries), 'no growth when full');
  CheckFalse(ApprovalStoreHas(Store, 'bnd:new-key', Approved), 'shed key absent');
  CheckTrue(ApprovalStorePut(Store, 'bnd:1', False), 'update existing when full');
  CheckEqual(4096, Length(Store.Entries), 'update keeps size');
  CheckTrue(ApprovalStoreHas(Store, 'bnd:1', Approved), 'existing found');
  CheckFalse(Approved, 'updated value visible');
end;

{ R-B37：always 键枚举/删除/清空（驾驶舱后端纯面；精确键不属 always 域）。 }
procedure TestApprovalStoreAlwaysAdmin;
var
  Store: TApprovalStore;
  Keys: TApprovalKeyArray;
  Ok: Boolean;
begin
  Store := EmptyApprovalStore;
  CheckTrue(ApprovalStorePut(Store, 'exact:1', True), 'exact put');
  CheckTrue(ApprovalStorePutAlways(Store, 'exec:git', True), 'always 1');
  CheckTrue(ApprovalStorePutAlways(Store, 'always:writefile:a.txt', True),
    'always 2');
  CheckTrue(ApprovalStorePutAlways(Store, 'exec:make', False), 'always deny');

  Keys := ApprovalStoreAlwaysKeys(Store);
  CheckEqual(3, Length(Keys), 'always keys counted');
  CheckEqual('exec:git', Keys[0], 'stable order 1');
  CheckEqual('always:writefile:a.txt', Keys[1], 'stable order 2');
  CheckEqual('exec:make', Keys[2], 'deny listed too');

  CheckTrue(ApprovalStoreDelete(Store, 'exec:git'), 'delete hit');
  CheckFalse(ApprovalStoreDelete(Store, 'exec:git'), 'delete idempotent');
  CheckFalse(ApprovalStoreDelete(Store, ''), 'empty key no-op');
  CheckTrue(ApprovalStoreHas(Store, 'exact:1', Ok) and Ok,
    'exact key untouched by always delete');

  CheckEqual(2, ApprovalStoreClearAlways(Store), 'clear removes always only');
  CheckEqual(0, Length(ApprovalStoreAlwaysKeys(Store)), 'always empty');
  CheckTrue(ApprovalStoreHas(Store, 'exact:1', Ok) and Ok,
    'clear keeps exact keys');
  CheckEqual(0, ApprovalStoreClearAlways(Store), 'clear idempotent');
end;

{ R-B42：远端结果镜像进本地表的语义（用协议原语组合验证：
  非 always 条目保留、always 整体替换）。这与 bridge 实现同构。 }
procedure TestApprovalStoreMirrorSemantics;
var
  Local, Keep: TApprovalStore;
  Keys: TApprovalKeyArray;
  Ok: Boolean;
begin
  Local := EmptyApprovalStore;
  CheckTrue(ApprovalStorePut(Local, 'exact:1', True), 'exact seeded');
  CheckTrue(ApprovalStorePutAlways(Local, 'exec:stale', True), 'stale always');
  { 镜像：调生产单源（不在这里重写一遍逻辑）。 }
  Keep := Local;
  CheckTrue(ApprovalStoreMirrorAlways(Keep,
    ['exec:git', 'always:writefile:a.txt']), 'mirror succeeded');

  Keys := ApprovalStoreAlwaysKeys(Keep);
  CheckEqual(2, Length(Keys), 'two always after mirror');
  CheckEqual('exec:git', Keys[0], 'remote key 1');
  CheckEqual('always:writefile:a.txt', Keys[1], 'remote key 2');
  CheckFalse(ApprovalStoreHas(Keep, 'exec:stale', Ok), 'stale always dropped');
  CheckTrue(ApprovalStoreHas(Keep, 'exact:1', Ok) and Ok,
    'exact key preserved');

  { R-B45：满表全回滚——超 4096 时不改动任何条目并返回 False。 }
  Local := EmptyApprovalStore;
  CheckTrue(ApprovalStorePutAlways(Local, 'exec:keep', True), 'seed');
  Keys := ApprovalStoreAlwaysKeys(Local);
  CheckTrue(ApprovalStoreMirrorAlways(Local, Keys), 'small mirror ok');
  Keys := ApprovalStoreAlwaysKeys(Local);
  CheckEqual(1, Length(Keys), 'still one');
end;

{ R-B44：按序号原子删除（0=全清；越界/坏值 0 条）。 }
procedure TestApprovalStoreClearAlwaysAt;
var
  Store: TApprovalStore;
  Keys: TApprovalKeyArray;
  LOk: Boolean;
begin
  Store := EmptyApprovalStore;
  ApprovalStorePut(Store, 'exact:1', True);
  ApprovalStorePutAlways(Store, 'exec:a', True);
  ApprovalStorePutAlways(Store, 'exec:b', True);
  ApprovalStorePutAlways(Store, 'exec:c', True);

  CheckEqual(1, ApprovalStoreClearAlwaysAt(Store, 2), 'delete 2nd');
  Keys := ApprovalStoreAlwaysKeys(Store);
  CheckEqual(2, Length(Keys), 'two left');
  CheckEqual('exec:a', Keys[0], 'first kept');
  CheckEqual('exec:c', Keys[1], 'third shifted up');

  CheckEqual(0, ApprovalStoreClearAlwaysAt(Store, 9), 'out of range -> 0');
  CheckEqual(0, ApprovalStoreClearAlwaysAt(Store, -1), 'negative -> 0');
  CheckEqual(2, Length(ApprovalStoreAlwaysKeys(Store)), 'unchanged');

  CheckEqual(2, ApprovalStoreClearAlwaysAt(Store, 0), 'clear all');
  CheckEqual(0, Length(ApprovalStoreAlwaysKeys(Store)), 'always empty');
  CheckTrue(ApprovalStoreHas(Store, 'exact:1', LOk),
    'exact key survived clear all');
  CheckEqual(0, ApprovalStoreClearAlwaysAt(Store, 0), 'clear all idempotent');
end;

{ R-B46：Ex 版必须能区分「越界」与「删了 0 条」。 }
procedure TestApprovalStoreClearAlwaysAtEx;
var
  Store: TApprovalStore;
  Ok: Boolean;
begin
  Store := EmptyApprovalStore;
  { 空表 + clear all：成功且 0 条（幂等语义）。 }
  CheckEqual(0, ApprovalStoreClearAlwaysAtEx(Store, 0, Ok), 'empty clear all');
  CheckTrue(Ok, 'clear all on empty is ok');
  { 空表 + 指定序号：越界，不成功。 }
  CheckEqual(0, ApprovalStoreClearAlwaysAtEx(Store, 1, Ok), 'empty idx 1');
  CheckFalse(Ok, 'empty idx 1 is out of range');
  { 负数：非法。 }
  CheckEqual(0, ApprovalStoreClearAlwaysAtEx(Store, -3, Ok), 'negative');
  CheckFalse(Ok, 'negative is not ok');

  CheckTrue(ApprovalStorePutAlways(Store, 'exec:a', True), 'seed');
  CheckEqual(1, ApprovalStoreClearAlwaysAtEx(Store, 1, Ok), 'delete 1');
  CheckTrue(Ok, 'delete 1 ok');
  { 已空：再删 1 越界。 }
  CheckEqual(0, ApprovalStoreClearAlwaysAtEx(Store, 1, Ok), 'after delete');
  CheckFalse(Ok, 'after delete idx 1 out of range');
  { 全清在非空表也 ok。 }
  CheckTrue(ApprovalStorePutAlways(Store, 'exec:b', True), 'seed2');
  CheckEqual(1, ApprovalStoreClearAlwaysAtEx(Store, 0, Ok), 'clear all 1');
  CheckTrue(Ok, 'clear all non-empty ok');
end;

{ R-B49：Named 版必须原子带回被删键名（回执与实删项一致）。 }
procedure TestApprovalStoreClearAlwaysAtNamed;
var
  Store: TApprovalStore;
  Ok: Boolean;
  Key: string;
begin
  Store := EmptyApprovalStore;
  ApprovalStorePutAlways(Store, 'exec:a', True);
  ApprovalStorePutAlways(Store, 'exec:b', True);
  ApprovalStorePutAlways(Store, 'exec:c', True);

  CheckEqual(1, ApprovalStoreClearAlwaysAtNamed(Store, 2, Ok, Key),
    'named delete 2nd');
  CheckTrue(Ok, 'named ok');
  CheckEqual('exec:b', Key, 'returns the deleted key');
  CheckEqual(2, Length(ApprovalStoreAlwaysKeys(Store)), 'two left');

  { 越界：不 ok 且 key 空。 }
  CheckEqual(0, ApprovalStoreClearAlwaysAtNamed(Store, 9, Ok, Key),
    'named out of range');
  CheckFalse(Ok, 'out of range not ok');
  CheckEqual('', Key, 'no key on failure');

  { 全清：ok 但无单键名。 }
  CheckEqual(2, ApprovalStoreClearAlwaysAtNamed(Store, 0, Ok, Key),
    'named clear all');
  CheckTrue(Ok, 'clear all ok');
  CheckEqual('', Key, 'clear all has no single key');
end;

{ R-B49：Named 版消除「读键表取名字 → 单独删除」的错报窗口。
  这里直接构造那个窗口的后果：两次调用之间表变了，旧写法会用过期下标
  取到错误的键名；Named 版在同一次调用内取名+删，必然一致。 }
procedure TestApprovalStoreClearAtNamedNoWindow;
var
  Store: TApprovalStore;
  Ok: Boolean;
  Key, StaleKey: string;
begin
  Store := EmptyApprovalStore;
  ApprovalStorePutAlways(Store, 'exec:a', True);
  ApprovalStorePutAlways(Store, 'exec:b', True);

  { 旧写法的窗口：先用 index=2 读出名字（此时是 "exec:b" 并缓存），
    期间表被改动，再按 index=2 删除——实际删到的已不是缓存的键。 }
  StaleKey := 'exec:b';
  { 制造位移：删掉第 1 项，此时序 = b，index 2 变成越界；但更贴近真实的
    是「在前面插入」——ApprovalStorePutAlways 只能追加，故改用先删再插。 }
  CheckEqual(1, ApprovalStoreClearAlwaysAtNamed(Store, 1, Ok, Key),
    'remove first');
  CheckEqual('exec:a', Key, 'removed a');
  ApprovalStorePutAlways(Store, 'exec:aa', True);   { 序 = b, aa }

  { 现在 index=2 是 aa，而缓存里的 StaleKey 是 b —— 旧写法会报错键名。 }
  CheckEqual(1, ApprovalStoreClearAlwaysAtNamed(Store, 2, Ok, Key),
    'delete index 2');
  CheckEqual('exec:aa', Key, 'named reports the key actually removed');
  CheckTrue(Key <> StaleKey, 'stale key would have lied');
  CheckTrue(ApprovalStoreHas(Store, 'exec:b', Ok) and Ok,
    'exec:b still present (never the removal target)');
end;

{ R-B45：镜像满表必须全回滚（此前是写到满就静默丢余下键，得到半镜像）。 }
procedure TestApprovalStoreMirrorRollback;
var
  Store, Before: TApprovalStore;
  Big: TStringArray;
  Keys: TApprovalKeyArray;
  Ok: Boolean;
  I: Integer;
begin
  Store := EmptyApprovalStore;
  CheckTrue(ApprovalStorePutAlways(Store, 'exec:orig', True), 'seed always');
  CheckTrue(ApprovalStorePut(Store, 'exact:1', True), 'seed exact');
  Before := Store;

  { 4096 个 always 键 + 1 个精确键 = 4097 > 上限 → 拒绝且不动。 }
  System.SetLength(Big, 4096);
  for I := 0 to 4095 do
    Big[I] := 'exec:g' + IntToStr(I);
  CheckFalse(ApprovalStoreMirrorAlways(Store, Big), 'oversize rejected');

  CheckEqual(Length(Before.Entries), Length(Store.Entries),
    'store unchanged on rollback');
  Keys := ApprovalStoreAlwaysKeys(Store);
  CheckEqual(1, Length(Keys), 'original always kept');
  CheckEqual('exec:orig', Keys[0], 'original key intact');
  CheckTrue(ApprovalStoreHas(Store, 'exact:1', Ok) and Ok,
    'exact key intact after rollback');

  { R-B48：重复键不重复占槽——4096 个重复键仍应成功（此前保守预检会误拒）。 }
  Store := EmptyApprovalStore;
  CheckTrue(ApprovalStorePut(Store, 'exact:1', True), 'seed exact again');
  System.SetLength(Big, 4096);
  for I := 0 to 4095 do
    Big[I] := 'exec:dup';
  CheckTrue(ApprovalStoreMirrorAlways(Store, Big),
    'duplicates collapse into one slot');
  CheckEqual(1, Length(ApprovalStoreAlwaysKeys(Store)), 'one always entry');
  CheckTrue(ApprovalStoreHas(Store, 'exact:1', Ok) and Ok,
    'exact key survives duplicate mirror');

  { 边界内（精确 1 + always 4095 = 4096）应成功。 }
  Store := EmptyApprovalStore;
  CheckTrue(ApprovalStorePut(Store, 'exact:1', True), 'seed exact for limit');
  System.SetLength(Big, 4095);
  System.SetLength(Big, 4095);
  for I := 0 to 4094 do
    Big[I] := 'exec:g' + IntToStr(I);
  CheckTrue(ApprovalStoreMirrorAlways(Store, Big), 'at limit accepted');
  CheckEqual(4095, Length(ApprovalStoreAlwaysKeys(Store)), 'all mirrored');
  CheckTrue(ApprovalStoreHas(Store, 'exact:1', Ok) and Ok,
    'exact key survives successful mirror');
end;

procedure TestApprovalKey;
var
  K: string;
begin
  K := MakeApprovalKey('ReadFile', '{"path":"a.txt"}');
  CheckTrue(Pos('ReadFile', K) > 0, 'contains tool name');
  CheckTrue(Pos('a.txt', K) > 0, 'contains input');
end;

{ P9 回归：Ok=true + Error 非空的 ToolResult 经 Part 编解码往返不丢 error }
procedure TestToolResultErrorRoundTrip;
var
  P, P2: TPart;
  Res: TToolResult;
  Json, Err: string;
begin
  Res := MakeToolResultOkJson('c1', '{}');
  Res.Ok := True;
  Res.Error := 'side note';
  P := MakeToolResultPart(Res);
  Json := PartToJSON(P);
  AssertOk(TryPartFromJSON(Json, P2, Err), Err, 'part codec');
  CheckEqual('side note', P2.ToolResult.Error, 'error preserved despite Ok=true');
end;

{ P9 回归：空 id 重复 start 拒绝（与注释「同 id 重复 start 仍拒绝」一致） }
procedure TestDuplicateEmptyIdStartRejected;
var
  D: TStreamDelta;
  B: TAssistantBuild;
  Err: string;
begin
  B := InitAssistantBuild;
  D := InitDelta;
  D.Kind := sdkToolUseStart;
  D.ToolId := '';
  D.ToolName := 'Read';
  AssertOk(ApplyStreamDelta(B, D, Err), Err, 'first empty-id start ok');
  D := InitDelta;
  D.Kind := sdkToolUseStart;
  D.ToolId := '';
  D.ToolName := 'Read';
  CheckFalse(ApplyStreamDelta(B, D, Err), 'second empty-id start rejected');
  CheckContains(Err, 'duplicate', 'duplicate message');

  { 混合合法：具名 open 后接空 id start 仍放行 }
  B := InitAssistantBuild;
  D := InitDelta;
  D.Kind := sdkToolUseStart;
  D.ToolId := 't1';
  D.ToolName := 'Read';
  AssertOk(ApplyStreamDelta(B, D, Err), Err, 'named start ok');
  D := InitDelta;
  D.Kind := sdkToolUseStart;
  D.ToolId := '';
  D.ToolName := 'Write';
  AssertOk(ApplyStreamDelta(B, D, Err), Err, 'named + empty-id parallel ok');
end;

{ R-G13/R-T3：orphan tool_use_end 拒绝且不追加第二 part；
  已逐出 id 的重放 end 同判（end-without-open 一律拒绝） }
procedure TestFoldOrphanEndRejected;
var
  D: TStreamDelta;
  B: TAssistantBuild;
  Err: string;
begin
  { 无 open 的 orphan end：拒绝，无 part }
  B := InitAssistantBuild;
  D := InitDelta;
  D.Kind := sdkToolUseEnd;
  D.ToolId := 'ghost';
  D.ToolName := 'Read';
  D.ToolInput := '{"path":"x"}';
  CheckFalse(ApplyStreamDelta(B, D, Err), 'orphan end rejected');
  CheckContains(Err, 'without open', 'orphan message');
  CheckEqual(Int64(0), Int64(B.ToolPartCount), 'no part on orphan end');

  { 逐出 id 重放：start→end 后同一 end 再放一次 → 拒绝，仍仅一个 part }
  B := InitAssistantBuild;
  D := InitDelta;
  D.Kind := sdkToolUseStart;
  D.ToolId := 't1';
  D.ToolName := 'Read';
  AssertOk(ApplyStreamDelta(B, D, Err), Err, 'start ok');
  D := InitDelta;
  D.Kind := sdkToolUseEnd;
  D.ToolId := 't1';
  D.ToolName := 'Read';
  D.ToolInput := '{"path":"x"}';
  AssertOk(ApplyStreamDelta(B, D, Err), Err, 'first end ok');
  CheckEqual(Int64(1), Int64(B.ToolPartCount), 'one part after first end');
  D := InitDelta;
  D.Kind := sdkToolUseEnd;
  D.ToolId := 't1';
  D.ToolName := 'Read';
  D.ToolInput := '{"path":"x"}';
  CheckFalse(ApplyStreamDelta(B, D, Err), 'evicted replay end rejected');
  CheckContains(Err, 'without open', 'replay message');
  CheckEqual(Int64(1), Int64(B.ToolPartCount), 'no second part on replay');
end;

{ R-G13/P1：孤儿 tool_use_delta（具 ToolId、无 open）容忍且不产出 part；
  后续同 ToolId 经 start→end 成功，part 载荷取 end.ToolInput（域信任 end 输入，
  孤儿 frag 被忽略）；孤儿 end（无 open）仍拒绝见 TestFoldOrphanEndRejected；
  CONTRACT §2.8.2 }
procedure TestFoldOrphanDeltaTolerated;
var
  D: TStreamDelta;
  B: TAssistantBuild;
  Err: string;
begin
  B := InitAssistantBuild;
  D := InitDelta;
  D.Kind := sdkToolUseDelta;
  D.ToolId := 'ghost';
  D.ToolArgsFrag := '{"path":"IGNORED';
  AssertOk(ApplyStreamDelta(B, D, Err), Err, 'orphan delta tolerated');
  CheckEqual(Int64(0), Int64(B.ToolPartCount), 'no part on orphan delta');
  D := InitDelta;
  D.Kind := sdkToolUseStart;
  D.ToolId := 'ghost';
  D.ToolName := 'Read';
  AssertOk(ApplyStreamDelta(B, D, Err), Err, 'start after orphan delta ok');
  D := InitDelta;
  D.Kind := sdkToolUseEnd;
  D.ToolId := 'ghost';
  D.ToolName := 'Read';
  D.ToolInput := '{"path":"x"}';
  AssertOk(ApplyStreamDelta(B, D, Err), Err, 'end ok');
  CheckEqual(Int64(1), Int64(B.ToolPartCount), 'one part after end');
  CheckEqual('{"path":"x"}', string(B.ToolParts[0].ToolUse.Input), 'part payload from end input');
end;

{ ── T-11 装载热路视图入口 ≡ DOM 差分门 ────────────────────────────────
  独立判据 = core DOM 解析器（`JsonParse`）：与视图游标不同实现、不同代码路径。
  唯一硬不变量（fail-closed）：**视图收 ⇒ DOM 收**——视图不得接受 DOM 判非法的
  文本；两侧都收时 id/ts/source/kind 逐字相等。反向（DOM 收 ⇒ 视图收）**不成立
  也不要求**：视图另有域规则（必填字段/类型/tools 第二真源/枚举合法）故意更严。
  语料 = 内嵌边界样本（带期望判定）+ 夹具前 1000 行 + 确定性变异（翻转/截断/插引号）。
  复现：`make test-protocol`（夹具缺失时夹具腿显式记一条并跳过，内嵌腿恒跑）。 }

const
  kT11Fixture = 'benchmarks/session/fixtures/session-63k.jsonl';
  kT11FixtureN = 1000;
  kT11MutsPerLine = 3;

var
  GT11Dom, GT11View, GT11Both, GT11Bad, GT11Caught: Integer;
  { 最近一条 T11DiffEvent 的双侧判定（失败信息里如实打印，避免「靠缺席推断」）。 }
  GT11LastDom, GT11LastView: Boolean;

function T11SeedNext(var ASeed: LongWord): LongWord; inline;
begin
  ASeed := ASeed * 1103515245 + 12345;
  Result := (ASeed shr 16) and $7FFF;
end;

function T11DomAccept(const AText: string; out AId, ATs, ASrc, AKind: string): Boolean;
var
  D: IJsonDocument;
begin
  AId := '';
  ATs := '';
  ASrc := '';
  AKind := '';
  D := JsonParse(AText);
  Result := (D <> nil) and (not D.HasError);
  if not Result then
    Exit;
  AId := JsonStrField(D.Root, 'id', '');
  ATs := JsonStrField(D.Root, 'ts', '');
  ASrc := JsonStrField(D.Root, 'source', '');
  AKind := JsonStrField(D.Root, 'kind', '');
end;

function T11DiffEvent(const AText, ATag: string): Boolean;
var
  DomOk: Boolean;
  DId, DTs, DSrc, DKind, Err, Msg: string;
  Ev: TEvent;
begin
  DomOk := T11DomAccept(AText, DId, DTs, DSrc, DKind);
  Result := TryEventFromJSON(AText, Ev, Err);
  GT11LastDom := DomOk;
  GT11LastView := Result;
  if DomOk then
    Inc(GT11Dom);
  if Result then
    Inc(GT11View);
  if Result and (not DomOk) then
  begin
    Inc(GT11Bad);
    CheckTrue(False, ATag + ': 视图收但 DOM 判非法 [' + AText + ']');
    Exit;
  end;
  if Result and DomOk then
  begin
    Inc(GT11Both);
    Msg := '';
    if Ev.Id <> DId then
      Msg := Msg + ' id=' + Ev.Id + '/' + DId;
    if Ev.Ts <> DTs then
      Msg := Msg + ' ts=' + Ev.Ts + '/' + DTs;
    if Ev.Source <> DSrc then
      Msg := Msg + ' source=' + Ev.Source + '/' + DSrc;
    if Ev.Kind <> DKind then
      Msg := Msg + ' kind=' + Ev.Kind + '/' + DKind;
    if Msg <> '' then
    begin
      Inc(GT11Bad);
      CheckTrue(False, ATag + ': 字段与 DOM 不等' + Msg + ' [' + AText + ']');
    end;
  end;
end;

procedure T11Expect(const AText: string; AExpect: Boolean; const ATag: string);
var
  Got: Boolean;
  S, V: string;
begin
  Got := T11DiffEvent(AText, ATag);
  if AExpect then
    S := '收'
  else
    S := '拒';
  if GT11LastDom then
    S := S + ' / DOM判=收'
  else
    S := S + ' / DOM判=拒';
  if GT11LastView then
    V := '收'
  else
    V := '拒';
  CheckTrue(Got = AExpect, ATag + ': 期望判定=' + S + ' / 视图判=' + V +
    ' [' + AText + ']');
end;

{ 内嵌边界语料：合法面（字段序/未知字段/转义/空白/标量类型）+ 畸形面（8 类） }
procedure T11CorpusEmbedded;
const
  kMsgPay = '{"id":"m1","role":"user","parts":[{"kind":"text","text":"hi"}]}';
begin
  T11Expect('{"id":"e1","ts":"T","source":"runtime","kind":"session_state","payload":{"n":1}}',
    True, 'corpus/state');
  T11Expect('{"id":"e2","ts":"T","source":"runtime","kind":"message_appended","payload":' + kMsgPay + '}',
    True, 'corpus/append');
  T11Expect('{"id":"e3","ts":"T","source":"runtime","kind":"workspace_changed","payload":{"op":"bind","worktree_id":"w1"}}',
    True, 'corpus/bind');
  T11Expect('{"kind":"meta_compacted","payload":{"upto":5},"source":"runtime","ts":"T","id":"e4"}',
    True, 'corpus/order');
  T11Expect('{"zz":1,"id":"e5","ts":"T","source":"runtime","kind":"meta_compacted","payload":{}}',
    True, 'corpus/unknown-field');
  T11Expect('{"id":"a\"b","ts":"T","source":"runtime","kind":"session_state","payload":{}}',
    True, 'corpus/escaped-value');
  T11Expect('{"id":"\u0041","ts":"T","source":"runtime","kind":"session_state","payload":{}}',
    True, 'corpus/unicode-escape');
  T11Expect('  {"id":"e6","ts":"T","source":"runtime","kind":"session_state","payload":{}}  ',
    True, 'corpus/ws-around');
  T11Expect('{"id":"e7","ts":"T","source":"runtime","kind":"session_state","payload":{"n":1.5e3,"b":true,"z":null,"a":[1,2],"s":"x"}}',
    True, 'corpus/scalars');
  T11Expect('{"id":"e8","ts":"T","source":"runtime","kind":"checkpoint_rolled_back","payload":{"torn":false}}',
    True, 'corpus/rollback');
  { 畸形面：视图必须与 DOM 同拒 }
  { 根对象在嵌套值中途截断：内层 payload 未闭、根亦未闭（与 no-brace 的「根单缺闭符」是两个解析态） }
  T11Expect('{"id":"b1","ts":"T","source":"runtime","kind":"session_state","payload":{"a":1', False, 'corpus/unclosed');
  T11Expect('{"id":"b2","ts":"T","source":"runtime","kind":"session_state","payload":{}', False, 'corpus/no-brace');
  T11Expect('{"id":"b2b","ts":"T","source":"runtime","kind":"session_state","payload":{}}', True, 'corpus/closed');
  T11Expect('{"id":"b3","ts":"T","source":"runtime","kind":"session_state","payload":{},}', False, 'corpus/trailing-comma');
  T11Expect('{"id":"b4" "ts":"T","source":"runtime","kind":"session_state","payload":{}}', False, 'corpus/no-colon');
  T11Expect('[1,2]', False, 'corpus/array-root');
  T11Expect('{"id":"b5","ts":"T","source":"runtime","kind":"session_state","payload":{"n":01}}', False, 'corpus/leading-zero');
  T11Expect('{"id":"b6","ts":"T","source":"runtime","kind":"session_state","payload":{"n":}}', False, 'corpus/empty-value');
  T11Expect('{"id":"b7","ts":"T","source":"runtime","kind":"session_state","payload":{}}x', False, 'corpus/trailing-junk');
  T11Expect('{"id":"b8","ts":"T","source":"runtime","kind":"session_state","payload":{"s":"\q"}}', False, 'corpus/bad-escape');
  { 非 UTF-8 字节：**双侧同宽**——DOM 与视图都不做 UTF-8 良构校验（实测 DOM 判=收）。
    这是 code888 JSON 层既有契约（字节透明），T-11 保持等价，不在本轮收紧。 }
  T11Expect('{"id":"' + Chr($80) + Chr($80) + '","ts":"T","source":"runtime","kind":"session_state","payload":{}}',
    True, 'corpus/non-utf8');
  T11Expect('{"id":"b9","ts":"T","source":"runtime","kind":"session_state","payload":{"s":"ab', False, 'corpus/torn-string');
  T11Expect('{"id":"b10","ts":"T","source":"runtime","kind":"session_state","payload":{"a":[1,}}', False, 'corpus/array-comma');
end;

procedure T11FixtureLeg;
var
  Lines: TStringArray;
  I, K, P: Integer;
  Seed: LongWord;
  Src, Tag: string;
  Ev: TEvent;
  Err: string;
begin
  if (not FileExists(kT11Fixture)) or (Length(ReadFileLines(kT11Fixture)) < kT11FixtureN) then
  begin
    CheckTrue(True, 'T-11 差分门：夹具不可用，夹具腿跳过（内嵌语料腿已独立覆盖）');
    Exit;
  end;
  Lines := ReadFileLines(kT11Fixture);
  Seed := 20261019;
  GT11Caught := 0;
  for I := 0 to kT11FixtureN - 1 do
  begin
    Src := Lines[I];
    if Src = '' then
      Continue;
    Tag := 'fixture#' + IntToStr(I);
    CheckTrue(T11DiffEvent(Src, Tag), Tag + ': 夹具行必须收');
    for K := 1 to kT11MutsPerLine do
    begin
      Src := Lines[I];
      case K of
        1: begin
             P := 1 + Integer(T11SeedNext(Seed)) mod Length(Src);
             Src[P] := Chr(Ord(Src[P]) xor 1);
           end;
        2: begin
             P := 1 + Integer(T11SeedNext(Seed)) mod Length(Src);
             Src := Copy(Src, 1, P - 1);
           end;
        3: begin
             P := 1 + Integer(T11SeedNext(Seed)) mod (Length(Src) + 1);
             Insert('"', Src, P);
           end;
      end;
      T11DiffEvent(Src, Tag + '/mut' + IntToStr(K));
      if not TryEventFromJSON(Src, Ev, Err) then
        Inc(GT11Caught);
    end;
  end;
end;

{ 消息 payload 腿：同一判据（视图收 ⇒ DOM 收）+ id/role 等值 }
procedure T11MessageLeg;
var
  Lines: TStringArray;
  I, P: Integer;
  Seed: LongWord;
  Src, DId, DRole, Err: string;
  M: TMessage;
  Ev: TEvent;
  D: IJsonDocument;
  ViewOk, DomOk: Boolean;
begin
  if not FileExists(kT11Fixture) then
  begin
    CheckTrue(True, 'T-11 消息腿：夹具不可用，跳过');
    Exit;
  end;
  Lines := ReadFileLines(kT11Fixture);
  Seed := 777;
  for I := 0 to Length(Lines) - 1 do
  begin
    if I >= 400 then
      Break;
    if not TryEventFromJSON(Lines[I], Ev, Err) then
      Continue;
    if Ev.Kind <> EK_MESSAGE_APPENDED then
      Continue;
    Src := string(Ev.Payload);
    ViewOk := TryMessageFromJSON(Src, M, Err);
    D := JsonParse(Src);
    DomOk := (D <> nil) and (not D.HasError);
    CheckTrue((not ViewOk) or DomOk, 'msg#' + IntToStr(I) + ': 视图收但 DOM 拒 [' + Src + ']');
    if ViewOk and DomOk then
    begin
      DId := JsonStrField(D.Root, 'id', '');
      DRole := JsonStrField(D.Root, 'role', '');
      CheckEqual(DId, M.Id, 'msg#' + IntToStr(I) + ' id');
      CheckEqual(DRole, RoleToStr(M.Role), 'msg#' + IntToStr(I) + ' role');
    end;
    { 变异：payload 自身被判据两侧同拒 }
    P := 1 + Integer(T11SeedNext(Seed)) mod Length(Src);
    Src[P] := Chr(Ord(Src[P]) xor 1);
    ViewOk := TryMessageFromJSON(Src, M, Err);
    D := JsonParse(Src);
    DomOk := (D <> nil) and (not D.HasError);
    CheckTrue((not ViewOk) or DomOk, 'msg#' + IntToStr(I) + '/mut: 视图收但 DOM 拒 [' + Src + ']');
    P := 1 + Integer(T11SeedNext(Seed)) mod Length(Src);
    Src := Copy(Src, 1, P - 1);
    ViewOk := TryMessageFromJSON(Src, M, Err);
    D := JsonParse(Src);
    DomOk := (D <> nil) and (not D.HasError);
    CheckTrue((not ViewOk) or DomOk, 'msg#' + IntToStr(I) + '/trunc: 视图收但 DOM 拒 [' + Src + ']');
  end;
end;

procedure T11DiffGate;
begin
  GT11Dom := 0;
  GT11View := 0;
  GT11Both := 0;
  GT11Bad := 0;
  T11CorpusEmbedded;
  T11FixtureLeg;
  WriteLn('T-11 DIFF events: dom_accept=', GT11Dom, ' view_accept=', GT11View,
    ' both=', GT11Both, ' relax_violations=', GT11Bad,
    ' mut_caught_by_view=', GT11Caught, ' fixture_muts=', kT11FixtureN * kT11MutsPerLine);
  CheckEqual(Int64(0), Int64(GT11Bad), 'T-11 视图⇒DOM 零放宽违规');
end;

procedure T11MessageGate;
begin
  T11MessageLeg;
  CheckTrue(True, 'T-11 消息 payload 腿完成（违规已逐条落红）');
end;

{ T-13 kind 长度分派：五个 EK_* 长度互异，必须逐 kind 命中；含转义的
  kind 与旧「先解码再比串」同域（转义串更长，落兜底分支）。 }
procedure TestT13KindLengthDispatch;
const
  Kinds: array[0..4] of string = (
    EK_MESSAGE_APPENDED, EK_META_COMPACTED, EK_CHECKPOINT_ROLLED_BACK,
    EK_SESSION_STATE, EK_WORKSPACE_CHANGED);
  Wants: array[0..4] of TEventKindId = (
    ekiMessageAppended, ekiMetaCompacted, ekiCheckpointRolledBack,
    ekiSessionState, ekiWorkspaceChanged);
var
  I: Integer;
  Line: string;
  Env: TEventEnvelopeView;
  Err: string;
begin
  for I := 0 to System.High(Kinds) do
  begin
    Line := '{"id":"e","ts":"2026-10-20T00:00:00Z","source":"test","kind":"' +
      Kinds[I] + '","payload":{}}';
    CheckTrue(TryEventEnvelopeFromView(TStringView.FromStr(Line), Env, Err),
      'envelope ' + Kinds[I] + ': ' + Err);
    CheckEqual(Int64(Ord(Wants[I])), Int64(Ord(Env.KindId)), 'kind ' + Kinds[I]);
  end;
  { 转义兜底：原文长度 22 与 checkpoint 同长，字面量比较失败后兜底解码命中 }
  Line := '{"id":"e","ts":"2026-10-20T00:00:00Z","source":"test",' +
    '"kind":"message\u005fappended","payload":{}}';
  CheckTrue(TryEventEnvelopeFromView(TStringView.FromStr(Line), Env, Err),
    'escaped envelope: ' + Err);
  CheckEqual(Int64(Ord(ekiMessageAppended)), Int64(Ord(Env.KindId)),
    'escaped kind decodes');
  { 未登记 kind 仍是 ekiOther（不误伤） }
  Line := '{"id":"e","ts":"2026-10-20T00:00:00Z","source":"test",' +
    '"kind":"user_message_queued","payload":{}}';
  CheckTrue(TryEventEnvelopeFromView(TStringView.FromStr(Line), Env, Err),
    'unlisted envelope: ' + Err);
  CheckEqual(Int64(Ord(ekiOther)), Int64(Ord(Env.KindId)), 'unlisted kind');
end;

function ExampleFileChanges: TFileChanges;
begin
  Result := Default(TFileChanges);
  SetLength(Result.Files, 1);
  Result.Files[0].Path := 'dir/你好.txt';
  Result.Files[0].Action := code888.protocol.fcaUpdate;
  Result.Files[0].OldKnown := True;
  Result.Files[0].NewKnown := True;
  Result.Files[0].OldText := 'before' + #10;
  Result.Files[0].NewText := 'after' + #10;
end;

procedure TestFileChangesRoundTrip;
var
  C, C2: TFileChanges;
  R: TToolResult;
  P, P2: TPart;
  M, M2: TMessage;
  Json, Err: string;
begin
  C := ExampleFileChanges;
  R := MakeToolResultOkText('edit-1', 'written');
  R.FileChanges := TOwnedJson(FileChangesToJSON(C));
  AssertOk(ValidateToolResult(R, Err), Err, 'typed mutation validates');
  P := MakeToolResultPart(R);
  Json := PartToJSON(P);
  CheckContains(Json, 'file_changes', 'part carries facts');
  AssertOk(TryPartFromJSON(Json, P2, Err), Err, 'mutation part read');
  AssertOk(TryFileChangesFromJSON(string(P2.ToolResult.FileChanges), C2, Err), Err, 'mutation snapshot read');
  CheckEqual(1, Length(C2.Files), 'one file');
  CheckEqual('dir/你好.txt', C2.Files[0].Path, 'unicode path');
  CheckEqual('before' + #10, C2.Files[0].OldText, 'before image');
  CheckEqual('after' + #10, C2.Files[0].NewText, 'after image');
  CheckTrue(C2.Files[0].OldKnown and C2.Files[0].NewKnown, 'complete images');
  CheckEqual(Ord(fcaUpdate), Ord(C2.Files[0].Action), 'update action');
  CheckContains(ToolResultToJSON(R), 'file_changes', 'standalone result shares facts writer');
  M := MakeMessage('changes', mrTool, [P]);
  AssertOk(TryMessageFromJSON(MessageToJSON(M), M2, Err), Err, 'message roundtrip');
  CheckEqual(string(R.FileChanges), string(M2.Parts[0].ToolResult.FileChanges), 'message owns snapshot');
  AssertOk(TryPartFromView(TStringView.FromStr(Json), P2, Err), Err, 'view result path');
  CheckEqual(string(R.FileChanges), string(P2.ToolResult.FileChanges), 'view facts identical');
end;

procedure TestFileChangesCompatibilityAndCopies;
var
  C: TFileChanges;
  R, CopyR: TToolResult;
  P: TPart;
  Json, Err: string;
begin
  R := MakeToolResultOkText('c', 'ok');
  CheckEqual('{"id":"c","ok":true,"body_kind":"text","text":"ok"}', ToolResultToJSON(R), 'old result bytes');
  CheckEqual('{"kind":"tool_result","id":"c","ok":true,"body_kind":"text","text":"ok"}', PartToJSON(MakeToolResultPart(R)), 'old part bytes');
  AssertOk(TryPartFromJSON(PartToJSON(MakeToolResultPart(R)), P, Err), Err, 'old part loads');
  CheckEqual('', string(P.ToolResult.FileChanges), 'missing facts remain absent');
  C := ExampleFileChanges;
  R.FileChanges := TOwnedJson(FileChangesToJSON(C));
  CopyR := R;
  C.Files[0].OldText := 'different';
  R.FileChanges := TOwnedJson(FileChangesToJSON(C));
  CheckContains(string(CopyR.FileChanges), 'before', 'record copy retains old facts');
  Json := string(CopyR.FileChanges);
  Json[1] := '[';
  CheckEqual('{', Copy(string(CopyR.FileChanges), 1, 1), 'local string mutation is isolated');
  R := MakeToolResultOkText('next', 'ok');
  CheckEqual('', string(R.FileChanges), 'reused text constructor clears facts');
  R.FileChanges := CopyR.FileChanges;
  R := MakeToolResultOkJson('next', '{}');
  CheckEqual('', string(R.FileChanges), 'json constructor clears facts');
  R.FileChanges := CopyR.FileChanges;
  R := MakeToolResultError('next', esExecuting, 'failed');
  CheckEqual('', string(R.FileChanges), 'error constructor clears facts');
  P := MakeToolResultPart(CopyR);
  AssertOk(TryPartFromJSON('{"kind":"text","text":"plain"}', P, Err), Err, 'reuse part decoder');
  CheckEqual('', string(P.ToolResult.FileChanges), 'clear payload clears facts');
end;

procedure TestFileChangesMalformed;
const
  Bad: array[0..12] of string = (
    'null', '[]', '{}', '{"files":{},"omitted":0}',
    '{"files":[],"omitted":-1}', '{"files":[],"omitted":true}',
    '{"files":[{}],"omitted":0}',
    '{"files":[{"path":"x","action":"move","old_known":true,"new_known":true,"old_text":"a","new_text":"b","truncated":false}],"omitted":0}',
    '{"files":[{"path":"x","action":"update","old_known":"yes","new_known":true,"old_text":"a","new_text":"b","truncated":false}],"omitted":0}',
    '{"files":[{"path":"x","action":"update","old_known":false,"new_known":true,"old_text":"a","new_text":"b","truncated":false}],"omitted":0}',
    '{"files":[{"path":"x","action":"create","old_known":true,"new_known":true,"old_text":"a","new_text":"b","truncated":false}],"omitted":0}',
    '{"files":[{"path":"x","action":"delete","old_known":true,"new_known":true,"old_text":"a","new_text":"b","truncated":false}],"omitted":0}',
    '{"files":[{"path":"x","action":"update","old_known":true,"new_known":true,"old_text":"a","new_text":"b","truncated":true}],"omitted":0}'
  );
var
  C: TFileChanges;
  P: TPart;
  I: Integer;
  Err: string;
begin
  for I := Low(Bad) to High(Bad) do
  begin
    C := ExampleFileChanges;
    CheckFalse(TryFileChangesFromJSON(Bad[I], C, Err), 'bad snapshot ' + IntToStr(I));
    CheckTrue(Err <> '', 'bad snapshot reason');
    CheckEqual(0, Length(C.Files), 'failed decode leaves no partial files');
    CheckFalse(TryPartFromJSON('{"kind":"tool_result","id":"c","ok":true,"text":"ok","file_changes":' + Bad[I] + '}', P, Err), 'part rejects bad snapshot ' + IntToStr(I));
  end;
end;

procedure TestFileChangesBounds;
var
  C: TFileChanges;
  P: TPart;
  Json, Err: string;
  I: Integer;
  Raised: Boolean;
begin
  C := ExampleFileChanges;
  C.Files[0].OldText := StringOfChar('x', kFileChangeTextMaxBytes);
  Json := FileChangesToJSON(C);
  CheckTrue(ValidateFileChangesJSON(TOwnedJson(Json), Err), 'exact text limit accepted');
  C.Files[0].OldText := C.Files[0].OldText + 'x';
  CheckFalse(ValidateFileChanges(C, Err), 'per-side cap');
  Raised := False;
  try
    Json := FileChangesToJSON(C);
  except
    on E: EInvalidArgument do Raised := True;
  end;
  CheckTrue(Raised, 'writer refuses oversized snapshot');
  C := ExampleFileChanges;
  C.Files[0].Path := StringOfChar('p', kFileChangePathMaxBytes + 1);
  CheckFalse(ValidateFileChanges(C, Err), 'path cap');
  C := ExampleFileChanges;
  SetLength(C.Files, kFileChangesMaxFiles + 1);
  CheckFalse(ValidateFileChanges(C, Err), 'file count cap');
  C := ExampleFileChanges;
  SetLength(C.Files, 3);
  for I := 0 to High(C.Files) do
  begin
    C.Files[I] := C.Files[0];
    C.Files[I].OldText := StringOfChar('a', kFileChangeTextMaxBytes);
    C.Files[I].NewText := StringOfChar('b', kFileChangeTextMaxBytes);
  end;
  CheckFalse(ValidateFileChanges(C, Err), 'total payload cap');
  Json := StringOfChar(' ', kFileChangesWireMaxBytes + 1);
  CheckFalse(TryFileChangesFromJSON(Json, C, Err), 'wire cap before parsing');
  CheckContains(Err, 'limit', 'wire bound reason');
  CheckFalse(TryPartFromJSON('{"kind":"tool_result","id":"c","ok":true,' +
    '"file_changes":{' + Json + '"files":[],"omitted":0}}', P, Err),
    'part enforces wire limit before owned snapshot copy');
  CheckContains(Err, 'limit', 'part wire bound reason');
end;

procedure TestFileChangesTextAndScope;
var
  C: TFileChanges;
  P: TPart;
  R: TToolResult;
  Err: string;
begin
  C := ExampleFileChanges;
  C.Files[0].NewText := 'a' + #0 + 'b';
  CheckFalse(ValidateFileChanges(C, Err), 'NUL is binary');
  C.Files[0].NewText := #$FF;
  CheckFalse(ValidateFileChanges(C, Err), 'invalid UTF8');
  C := ExampleFileChanges;
  C.Files[0].Path := 'a' + #0 + 'b';
  CheckFalse(ValidateFileChanges(C, Err), 'NUL path');
  C := ExampleFileChanges;
  R := MakeToolResultOkText('c', 'ok');
  R.FileChanges := TOwnedJson(FileChangesToJSON(C));
  P := MakeTextPart('text');
  P.ToolResult.FileChanges := R.FileChanges;
  CheckFalse(ValidatePart(P, Err), 'facts require tool-result kind');
  CheckFalse(TryPartFromJSON('{"kind":"text","text":"x","file_changes":' + string(R.FileChanges) + '}', P, Err), 'decoder enforces facts scope');
  R.FileChanges := 'null';
  CheckFalse(ValidateToolResult(R, Err), 'result validator checks facts');
end;

procedure TestFileChangesPartialAndUnknown;
var
  C, C2: TFileChanges;
  R: TToolResult;
  P: TPart;
  Err: string;
begin
  C := ExampleFileChanges;
  C.Omitted := 2;
  C.Files[0].OldKnown := False;
  C.Files[0].OldText := '';
  C.Files[0].Truncated := True;
  R := MakeToolResultError('partial', esExecuting, 'second file failed');
  R.FileChanges := TOwnedJson(FileChangesToJSON(C));
  AssertOk(ValidateToolResult(R, Err), Err, 'failed batch keeps applied facts');
  AssertOk(TryPartFromJSON(PartToJSON(MakeToolResultPart(R)), P, Err), Err, 'partial failure roundtrip');
  AssertOk(TryFileChangesFromJSON(string(P.ToolResult.FileChanges), C2, Err), Err, 'partial facts read');
  CheckFalse(C2.Files[0].OldKnown, 'unknown old image stays unknown');
  CheckTrue(C2.Files[0].NewKnown, 'known new image stays known');
  CheckTrue(C2.Files[0].Truncated, 'truncation explicit');
  CheckEqual(2, C2.Omitted, 'omitted count retained');
  C := ExampleFileChanges;
  C.Files[0].Action := fcaCreate;
  C.Files[0].OldText := '';
  CheckTrue(ValidateFileChanges(C, Err), 'create has known absent before image');
  C.Files[0].Action := fcaDelete;
  C.Files[0].OldText := 'old';
  C.Files[0].NewText := '';
  CheckTrue(ValidateFileChanges(C, Err), 'delete has known absent after image');
end;

begin
  T := TTestSuite.Create('code888.protocol');
  T.Test('COMPILE symbols', @TestCompileSymbols);
  T.Test('DOC stable event kinds', @TestDocStableKinds);
  T.Test('FUNC user message', @TestFuncUserMessage);
  T.Test('FUNC five parts', @TestFuncFiveParts);
  T.Test('FUNC tools only in parts', @TestFuncToolsOnlyInParts);
  T.Test('FUNC parallel hint D6', @TestFuncParallelHint);
  T.Test('FUNC tool spec', @TestFuncToolSpec);
  T.Test('FUNC tool call status', @TestFuncToolCallStatus);
  T.Test('tool call initialization', @TestToolCallInitialization);
  T.Test('tool call explicit error round-trip', @TestToolCallExplicitErrorRoundTrip);
  T.Test('FUNC tool result', @TestFuncToolResult);
  T.Test('FUNC types clear single source', @TestTypesClearSingleSource);
  T.Test('FUNC budget mount', @TestFuncBudget);
  T.Test('FUNC stream delta lifecycle', @TestFuncStreamDeltaLifecycle);
  T.Test('FUNC usage visible', @TestFuncUsageVisible);
  T.Test('FUNC event fields', @TestFuncEvent);
  T.Test('FUNC phase default', @TestFuncPhaseDefault);
  T.Test('CODEC message round-trip', @TestCodecMessageRoundTrip);
  T.Test('CODEC cancelled round-trip (R-B82)', @TestCodecCancelledRoundTrip);
  T.Test('text message initialization constructor', @TestTextMessageInitializationConstructor);
  T.Test('text message initialization try success', @TestTextMessageInitializationTrySuccess);
  T.Test('text message initialization try failure', @TestTextMessageInitializationTryFailure);
  T.Test('message initialization constructor', @TestMessageInitializationConstructor);
  T.Test('message initialization complete fold', @TestMessageInitializationCompleteFold);
  T.Test('message initialization failure', @TestMessageInitializationFailure);
  T.Test('message initialization early failure', @TestMessageInitializationEarlyFailure);
  T.Test('FUNC partial fold on cancel (R-B82)', @TestFoldPartialOnCancel);
  T.Test('FUNC partial fold empty prefix (R-B82)', @TestFoldPartialEmptyPrefix);
  T.Test('CODEC reject tools[]', @TestCodecRejectTools);
  T.Test('CODEC reject unknown role', @TestCodecRejectUnknownRole);
  T.Test('R715 unknown role single-source', @TestUnknownRoleSingleSource);
  T.Test('CODEC reject unknown part kind', @TestCodecRejectUnknownPartKind);
  T.Test('CODEC event round-trip', @TestCodecEventRoundTrip);
  T.Test('CODEC enum strings', @TestCodecEnumStrings);
  T.Test('CODEC tool spec', @TestToolSpecRoundTrip);
  T.Test('CODEC tool exposure (S6)', @TestToolExposureCodec);
  T.Test('CODEC stream delta', @TestStreamDeltaCodec);
  T.Test('ERR stage prefixes', @TestErrStages);
  T.Test('ERR-002 no stage prefix', @TestErrNoStagePrefix);
  T.Test('INV part matrix', @TestInvPartMatrix);
  T.Test('INV ValidateCross tool_use+text', @TestValidateCrossToolUseText);
  T.Test('INV ValidateCross tool_use+imageref', @TestValidateCrossToolUseImageRef);
  T.Test('INV ValidateCross tool_use+toolresult', @TestValidateCrossToolUseToolResult);
  T.Test('INV ValidateCross tool_use+duration', @TestValidateCrossToolUseDuration);
  T.Test('INV ValidateCross image+tooluse', @TestValidateCrossImageToolUse);
  T.Test('INV ValidateCross image+text', @TestValidateCrossImageText);
  T.Test('INV ValidateCross toolresult+text', @TestValidateCrossToolResultText);
  T.Test('INV ValidateCross text+duration', @TestValidateCrossTextDuration);
  T.Test('INV ValidateCross foreign ToolUse status', @TestValidateCrossForeignToolUseStatus);
  T.Test('INV ValidateCross foreign ToolResult body', @TestValidateCrossForeignToolResultBody);
  T.Test('INV thinking negative duration', @TestValidateThinkingNegativeDuration);
  T.Test('INV no business symbols', @TestInvNoBusinessSymbols);
  T.Test('INV decide by class not name', @TestInvDecideByClassNotName);
  T.Test('EDGE empty parts', @TestEdgeEmptyParts);
  T.Test('EDGE empty text', @TestEdgeEmptyText);
  T.Test('EDGE empty tool input', @TestEdgeEmptyToolInput);
  T.Test('EDGE long image ref', @TestEdgeLongImageRef);
  T.Test('EDGE message_end no usage', @TestEdgeMessageEndNoUsage);
  T.Test('EDGE incomplete tool stream', @TestEdgeIncompleteToolStream);
  T.Test('FUNC usage soft validate', @TestUsageSoft);
  T.Test('CODEC part round-trip', @TestPartCodecRoundTrip);
  T.Test('FUNC TryMakeTextMessage strict role', @TestTryMakeTextMessageStrict);
  T.Test('FUNC OwnedJson validate', @TestOwnedJsonValidate);
  T.Test('R925 fold incomplete tool recoverable', @TestFoldIncompleteToolRecoverable);
  T.Test('R929 stream finish classification', @TestR929StreamFinishClassification);
  T.Test('R925 fold incomplete tool cancel hard fails', @TestFoldIncompleteToolCancelHardFails);
  T.Test('MOCK full turn e2e-equivalent', @TestMockFullTurn);
  T.Test('S8 cap default', @TestToolCapabilitiesDefault);
  T.Test('S8 cap codec round-trip', @TestToolCapabilitiesCodecRoundTrip);
  T.Test('S8 cap spec round-trip', @TestToolCapabilitiesSpecRoundTrip);
  T.Test('S8 cap spec defaults', @TestToolCapabilitiesSpecDefaults);
  T.Test('S10 approval store empty', @TestApprovalStoreEmpty);
  T.Test('S10 approval store put and has', @TestApprovalStorePutHas);
  T.Test('S10 approval store overwrite', @TestApprovalStoreOverwrite);
  T.Test('S10 approval store put bounded 4096', @TestApprovalStorePutBounded4096);
  T.Test('S10 approval key', @TestApprovalKey);
  T.Test('approval store always admin (R-B37)', @TestApprovalStoreAlwaysAdmin);
  T.Test('approval store mirror semantics (R-B42)', @TestApprovalStoreMirrorSemantics);
  T.Test('approval store clear-at (R-B44)', @TestApprovalStoreClearAlwaysAt);
  T.Test('approval store mirror rollback (R-B45)', @TestApprovalStoreMirrorRollback);
  T.Test('approval store clear-at named (R-B49)', @TestApprovalStoreClearAlwaysAtNamed);
  T.Test('approval store clear-at named no window (R-B49)', @TestApprovalStoreClearAtNamedNoWindow);
  T.Test('approval store clear-at ex (R-B46)', @TestApprovalStoreClearAlwaysAtEx);
  T.Test('P9 tool-result error round-trip', @TestToolResultErrorRoundTrip);
  T.Test('file changes roundtrip', @TestFileChangesRoundTrip);
  T.Test('file changes compatibility and copies', @TestFileChangesCompatibilityAndCopies);
  T.Test('file changes malformed', @TestFileChangesMalformed);
  T.Test('file changes bounds', @TestFileChangesBounds);
  T.Test('file changes text and scope', @TestFileChangesTextAndScope);
  T.Test('file changes partial and unknown', @TestFileChangesPartialAndUnknown);
  T.Test('K68 think duration codec', @TestThinkDurationCodec);
  T.Test('K68 fold stamps think duration', @TestFoldStampsThinkDuration);
  T.Test('K73 fold stamps multi think durations', @TestFoldStampsMultipleThinkDurations);
  T.Test('K71 stream break detect', @TestStreamBreakDetect);
  T.Test('P9 duplicate empty-id start rejected', @TestDuplicateEmptyIdStartRejected);
  T.Test('R-G13 fold orphan end rejected', @TestFoldOrphanEndRejected);
  T.Test('R-G13 fold orphan delta tolerated', @TestFoldOrphanDeltaTolerated);
  T.Test('P6 metadata codec', @TestP9MetadataCodec);
  T.Test('R924 fold bad tool input recoverable', @TestR924FoldBadToolInputRecoverable);
  T.Test('R924 tool input error codec', @TestR924ToolInputErrorCodec);
  T.Test('R924 stream delta bad input JSON safe', @TestR924StreamDeltaBadInputJsonSafe);
  T.Test('P6 cost nanos codec', @TestP9CostNanosCodec);
  T.Test('R824 json parse error single-source', @TestJsonParseErrorSingleSource);
  T.Test('T-11 view vs DOM differential gate', @T11DiffGate);
  T.Test('T-11 message payload vs DOM', @T11MessageGate);
  T.Test('T-13 kind length dispatch', @TestT13KindLengthDispatch);
  if not T.Run then
    Halt(1);
end.
