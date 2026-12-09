program test_outcome;

{$I nextpas.core.settings.inc}

uses
  nextpas.core.base,
  nextpas.core.test,
  code888.provider,
  code888.protocol,
  code888.protocol.types,
  code888.runtime.outcome,
  code888.runtime.state,
  code888.session;

var
  T: TTestSuite;

function Inputs(ACompleted, ARetry, ARebuild, ACompact, AOutput,
  ACancel, AHook, AMax, AFailed: Boolean): TTurnOutcomeInputs;
begin
  Result := DefaultTurnOutcomeInputs;
  Result.Completed := ACompleted;
  Result.RetryExhausted := ARetry;
  Result.FullRebuild := ARebuild;
  Result.OverflowCompacted := ACompact;
  Result.OutputLimit := AOutput;
  Result.Cancelled := ACancel;
  Result.HookStop := AHook;
  Result.MaxSteps := AMax;
  Result.Failed := AFailed;
end;

procedure TestOutcomeMatrix;
begin
  CheckTrue(TurnOutcomeOf(Inputs(True, False, False, False, False, False,
    False, False, False)) = toCompleted, 'completed');
  CheckTrue(TurnOutcomeOf(Inputs(False, True, False, False, False, False,
    False, False, False)) = toRetry, 'retry');
  CheckTrue(TurnOutcomeOf(Inputs(False, False, True, False, False, False,
    False, False, False)) = toRecoverFull, 'recover full');
  CheckTrue(TurnOutcomeOf(Inputs(False, False, False, True, False, False,
    False, False, False)) = toCompacted, 'compacted');
  CheckTrue(TurnOutcomeOf(Inputs(False, False, False, False, True, False,
    False, False, False)) = toOutputLimit, 'output limit');
  CheckTrue(TurnOutcomeOf(Inputs(False, False, False, False, False, True,
    False, False, False)) = toFailed, 'cancelled failed');
  CheckTrue(TurnOutcomeOf(Inputs(False, False, False, False, False, False,
    True, False, False)) = toFailed, 'hook stop failed');
  CheckTrue(TurnOutcomeOf(Inputs(False, False, False, False, False, False,
    False, True, False)) = toFailed, 'max steps failed');
  CheckTrue(TurnOutcomeOf(Inputs(False, False, False, False, False, False,
    False, False, True)) = toFailed, 'explicit failed');
  { 优先级：输出上限 > 压缩 > 重建 > 重试 > 失败。 }
  CheckTrue(TurnOutcomeOf(Inputs(True, True, True, True, True, True,
    True, True, True)) = toOutputLimit, 'output limit wins all');
  CheckTrue(TurnOutcomeOf(Inputs(True, True, True, True, False, True,
    True, True, True)) = toCompacted, 'compacted beats rebuild/retry');
  CheckTrue(TurnOutcomeOf(Inputs(True, True, True, False, False, False,
    False, False, False)) = toRecoverFull, 'recover beats retry');
  CheckTrue(TurnOutcomeOf(Inputs(True, True, False, False, False, False,
    False, False, False)) = toRetry, 'retry beats completed');
  { 空输入诚实失败。 }
  CheckTrue(TurnOutcomeOf(DefaultTurnOutcomeInputs) = toFailed,
    'empty inputs failed');
  CheckEqual('output_limit', TurnOutcomeToStr(toOutputLimit), 'to str');
  CheckTrue(TurnOutcomeIsFailure(toRetry), 'retry is failure');
  CheckTrue(TurnOutcomeIsFailure(toFailed), 'failed is failure');
  CheckFalse(TurnOutcomeIsFailure(toCompleted), 'completed not failure');
end;

procedure TestRetryClasses;
var
  E: ELLMError;
begin
  E := ELLMError.CreateEx(lecRateLimited, '429');
  CheckTrue(RetryClassOfError(E) = rcRateLimit, 'rate limit');
  E.Free;
  E := ELLMError.CreateEx(lecTransport, 'net');
  CheckTrue(RetryClassOfError(E) = rcTransport, 'transport');
  E.Free;
  E := ELLMError.CreateEx(lecProtocolMalformed, 'bad');
  CheckTrue(RetryClassOfError(E) = rcProviderInternal, 'protocol internal');
  E.Free;
  E := ELLMError.CreateEx(lecCancelled, 'cancel');
  CheckTrue(RetryClassOfError(E) = rcNone, 'cancel no retry');
  E.Free;
  CheckTrue(RetryClassOfFinishReason(frLength) = rcTruncated, 'length truncated');
  CheckTrue(RetryClassOfFinishReason(frContentFilter) = rcProviderInternal,
    'content filter internal');
  CheckTrue(RetryClassOfFinishReason(frStop) = rcNone, 'stop none');
  CheckTrue(RetryClassTransient(rcRateLimit), 'rate transient');
  CheckTrue(RetryClassTransient(rcTransport), 'transport transient');
  CheckTrue(RetryClassTransient(rcTruncated), 'truncated transient');
  CheckFalse(RetryClassTransient(rcProviderInternal), 'protocol not transient');
  CheckEqual('rate-limit', RetryClassToStr(rcRateLimit), 'class str');
end;

procedure TestOutcomeEvent;
var
  S: TSession;
  St: TRuntimeState;
  I: Integer;
  Found: Boolean;
  P: string;
begin
  S := TSession.Create('outcome-event');
  St := TRuntimeState.Create;
  try
    St.BindSession(S);
    St.AppendTurnFinished('max_steps');
    Found := False;
    for I := 0 to S.EventCount - 1 do
      if S.GetEvent(I).Kind = EK_TURN_OUTCOME then
      begin
        P := string(S.GetEvent(I).Payload);
        CheckTrue(Pos('"outcome":"failed"', P) > 0, 'event outcome failed');
        CheckTrue(Pos('"reason":"max_steps"', P) > 0, 'event reason');
        Found := True;
      end;
    CheckTrue(Found, 'turn outcome event emitted');
  finally
    St.Free;
    S.Free;
  end;
end;

begin
  T := TTestSuite.Create('code888.runtime.outcome');
  T.Test('outcome matrix', @TestOutcomeMatrix);
  T.Test('retry classes', @TestRetryClasses);
  T.Test('turn outcome event', @TestOutcomeEvent);
  if not T.Run then
    Halt(1);
end.
