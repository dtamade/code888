program test_usage;

{$I nextpas.core.settings.inc}

uses
  nextpas.core.base,
  nextpas.core.test,
  code888.protocol,
  code888.protocol.types,
  code888.session,
  code888.runtime.budget,
  code888.runtime.usage;

var
  T: TTestSuite;

procedure TestLedgerPure;
var
  L: TUsageLedger;
  U: TTokenUsage;
  D: TUsageLedger;
begin
  L := EmptyUsageLedger;
  U := Default(TTokenUsage);
  U.InputTokens := 100;
  U.OutputTokens := 20;
  U.TotalTokens := 120;
  U.CacheReadInputTokens := 30;
  U.CacheWriteInputTokens := 5;
  U.ReasoningTokens := 7;
  U.CostNanos := 1234;
  UsageAccumulate(L, U, True);
  CheckEqual(Int64(100), L.InputTokens, 'input');
  CheckEqual(Int64(20), L.OutputTokens, 'output');
  CheckEqual(Int64(120), L.TotalTokens, 'total');
  CheckEqual(Int64(30), L.CacheReadInputTokens, 'cache read');
  CheckEqual(Int64(5), L.CacheWriteInputTokens, 'cache write');
  CheckEqual(Int64(7), L.ReasoningTokens, 'reasoning');
  CheckEqual(Int64(1234), L.CostNanos, 'provider cost');
  CheckEqual(Ord(ucsProvider), Ord(L.CostSource), 'cost source provider');
  CheckEqual(1, L.Turns, 'turns');
  CheckFalse(L.Unknown, 'known');
  UsageAccumulate(L, U, True);
  CheckEqual(Int64(200), L.InputTokens, 'accumulate input');
  CheckEqual(2, L.Turns, 'accumulate turns');
  { 未知 usage：显式 unknown，不伪造数值。 }
  UsageAccumulate(L, Default(TTokenUsage), False);
  CheckTrue(L.Unknown, 'unknown flag');
  CheckEqual(Int64(200), L.InputTokens, 'unknown does not change numbers');
  { 差值。 }
  D := UsageDelta(L, L);
  CheckEqual(Int64(0), D.InputTokens, 'delta zero');
  CheckEqual(Int64(180000000000), EstimateCostNanos(1000000, 1000000, 3, 15, True),
    'cost 3+15 USD = 18 USD');
  CheckEqual(Int64(0), EstimateCostNanos(1000, 1000, 0, 0, True), 'zero price');
  CheckEqual(Int64(0), EstimateCostNanos(1000, 1000, 3, 15, False), 'unknown price');
  CheckTrue(Pos('"input_tokens":200', UsageLedgerToJson(L)) > 0, 'json input');
  CheckTrue(Pos('"unknown":true', UsageLedgerToJson(L)) > 0, 'json unknown');
  CheckTrue(Pos('"cost_source":"provider"', UsageLedgerToJson(L)) > 0,
    'json cost source');
  CheckTrue(Pos('input=200', UsageLedgerToPlain(L)) > 0, 'plain input');
  CheckTrue(Pos('cost_source=provider', UsageLedgerToPlain(L)) > 0,
    'plain cost source');
end;

procedure TestBudgetEmitsUsageEvent;
var
  S: TSession;
  B: TRuntimeBudget;
  Delta: TStreamDelta;
  Arr: specialize TArray<TStreamDelta>;
  I, Hits: Integer;
  P: string;
begin
  S := TSession.Create('usage-budget');
  B := TRuntimeBudget.Create;
  try
    B.BindSession(S);
    Delta := Default(TStreamDelta);
    Delta.Kind := sdkMessageEnd;
    Delta.HasUsage := True;
    Delta.Usage.InputTokens := 11;
    Delta.Usage.OutputTokens := 22;
    Delta.Usage.TotalTokens := 33;
    SetLength(Arr, 1);
    Arr[0] := Delta;
    CheckEqual(Int64(11 + 4 * 22), B.WeightedTokens(Arr), 'weighted');
    CheckEqual(Int64(11), B.UsageTotals.InputTokens, 'budget totals input');
    CheckEqual(Int64(22), B.UsageTotals.OutputTokens, 'budget totals output');
    CheckEqual(1, B.UsageTotals.Turns, 'budget turns');
    Hits := 0;
    for I := 0 to S.EventCount - 1 do
      if S.GetEvent(I).Kind = EK_USAGE_UPDATED then
      begin
        P := string(S.GetEvent(I).Payload);
        CheckTrue(Pos('"input_tokens":11', P) > 0, 'event input');
        CheckTrue(Pos('"output_tokens":22', P) > 0, 'event output');
        CheckTrue(Pos('"turns":1', P) > 0, 'event turns');
        Inc(Hits);
      end;
    CheckEqual(1, Hits, 'one usage event');
  finally
    B.Free;
    S.Free;
  end;
end;

begin
  T := TTestSuite.Create('code888.runtime.usage');
  T.Test('ledger accumulate/delta/estimate/json', @TestLedgerPure);
  T.Test('budget emits usage_update event', @TestBudgetEmitsUsageEvent);
  if not T.Run then
    Halt(1);
end.
