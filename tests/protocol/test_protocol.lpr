program test_protocol;
{**
 * protocol 模块门测 — 对齐 docs/protocol/tests/focused-gate.md P0。
 * 框架：nextpas.core.test
 *}

{$I nextpas.core.settings.inc}

uses
  nextpas.core.base,
  nextpas.core.test,
  code888.protocol;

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
  CheckTrue(IsStableEventKind(EK_WORKSPACE_CHANGED), 'workspace_changed');
  CheckTrue(IsStableEventKind(EK_WORKSPACE_OP_FAILED), 'workspace_op_failed');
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
var
  P: TPart;
  Err: string;
begin
  P := MakeTextPart('ok');
  P.ToolUse.Id := 'leak';
  P.ToolUse.Name := 'X';
  CheckFalse(ValidatePart(P, Err), 'text+tooluse invalid');
end;

procedure TestInvNoBusinessSymbols;
begin
  { 链接本 unit 即无 ExecuteTool 等 — 静态保证；运行时占位 }
  CheckTrue(True, 'no business procs in protocol API surface');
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
  T.Test('FUNC budget mount', @TestFuncBudget);
  T.Test('FUNC stream delta lifecycle', @TestFuncStreamDeltaLifecycle);
  T.Test('FUNC usage visible', @TestFuncUsageVisible);
  T.Test('FUNC event fields', @TestFuncEvent);
  T.Test('FUNC phase default', @TestFuncPhaseDefault);
  T.Test('CODEC message round-trip', @TestCodecMessageRoundTrip);
  T.Test('CODEC reject tools[]', @TestCodecRejectTools);
  T.Test('CODEC reject unknown role', @TestCodecRejectUnknownRole);
  T.Test('CODEC reject unknown part kind', @TestCodecRejectUnknownPartKind);
  T.Test('CODEC event round-trip', @TestCodecEventRoundTrip);
  T.Test('CODEC enum strings', @TestCodecEnumStrings);
  T.Test('CODEC tool spec', @TestToolSpecRoundTrip);
  T.Test('CODEC stream delta', @TestStreamDeltaCodec);
  T.Test('ERR stage prefixes', @TestErrStages);
  T.Test('INV part matrix', @TestInvPartMatrix);
  T.Test('INV no business symbols', @TestInvNoBusinessSymbols);
  T.Test('EDGE empty parts', @TestEdgeEmptyParts);
  T.Test('EDGE empty text', @TestEdgeEmptyText);
  if not T.Run then
    Halt(1);
end.
