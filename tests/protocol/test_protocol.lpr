program test_protocol;
{**
 * protocol 模块门测 — 对齐 docs/protocol/tests/focused-gate.md P0。
 * 框架：nextpas.core.test
 *}

{$I nextpas.core.settings.inc}

uses
  nextpas.core.base,
  nextpas.core.test,
  code888.protocol,
  code888.protocol.types,
  code888.protocol.codec;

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

procedure TestFoldRejectsOpenTool;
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
  D.FinishReason := frStop;
  D.Done := True;
  Deltas[1] := D;
  CheckFalse(FoldStreamDeltas(Deltas, 'a1', M, Err), 'open tool at end');
  CheckContains(Err, 'open tool', 'err');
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
  T.Test('FUNC tool result', @TestFuncToolResult);
  T.Test('FUNC types clear single source', @TestTypesClearSingleSource);
  T.Test('FUNC budget mount', @TestFuncBudget);
  T.Test('FUNC stream delta lifecycle', @TestFuncStreamDeltaLifecycle);
  T.Test('FUNC usage visible', @TestFuncUsageVisible);
  T.Test('FUNC event fields', @TestFuncEvent);
  T.Test('FUNC phase default', @TestFuncPhaseDefault);
  T.Test('CODEC message round-trip', @TestCodecMessageRoundTrip);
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
  T.Test('FUNC fold rejects open tool', @TestFoldRejectsOpenTool);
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
  T.Test('P9 tool-result error round-trip', @TestToolResultErrorRoundTrip);
  T.Test('K68 think duration codec', @TestThinkDurationCodec);
  T.Test('K68 fold stamps think duration', @TestFoldStampsThinkDuration);
  T.Test('K73 fold stamps multi think durations', @TestFoldStampsMultipleThinkDurations);
  T.Test('K71 stream break detect', @TestStreamBreakDetect);
  T.Test('P9 duplicate empty-id start rejected', @TestDuplicateEmptyIdStartRejected);
  T.Test('R-G13 fold orphan end rejected', @TestFoldOrphanEndRejected);
  T.Test('R-G13 fold orphan delta tolerated', @TestFoldOrphanDeltaTolerated);
  T.Test('P6 metadata codec', @TestP9MetadataCodec);
  T.Test('P6 cost nanos codec', @TestP9CostNanosCodec);
  T.Test('R824 json parse error single-source', @TestJsonParseErrorSingleSource);
  if not T.Run then
    Halt(1);
end.
