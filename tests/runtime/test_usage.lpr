program test_usage;

{$I nextpas.core.settings.inc}

uses
  nextpas.core.base,
  nextpas.core.test,
  code888.protocol,
  code888.protocol.types,
  code888.session,
  code888.provider.usage,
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
  CheckEqual(Int64(0), D.BudgetRemainingTools, 'delta budget zero');
  CheckEqual(Int64(180000000000), EstimateCostNanos(1000000, 1000000, 3, 15, True),
    'cost 3+15 USD = 18 USD');
  CheckEqual(Int64(0), EstimateCostNanos(1000, 1000, 0, 0, True), 'zero price');
  CheckEqual(Int64(0), EstimateCostNanos(1000, 1000, 3, 15, False), 'unknown price');
  { A05h：缓存单价感知；0 缓存价按 input 保守回退。 }
  CheckEqual(Int64(3000000000),
    EstimateCostNanosEx(0, 1000000, 0, 0, 3, 0.30, 3.75, 15, True),
    'cache read 1M @0.30 = 0.30 USD');
  CheckEqual(Int64(37500000000),
    EstimateCostNanosEx(0, 0, 1000000, 0, 3, 0.30, 3.75, 15, True),
    'cache write 1M @3.75 = 3.75 USD');
  CheckEqual(Int64(220500000000),
    EstimateCostNanosEx(1000000, 1000000, 1000000, 1000000,
      3, 0.30, 3.75, 15, True),
    'all token kinds 3+0.30+3.75+15 = 22.05 USD');
  CheckEqual(Int64(240000000000),
    EstimateCostNanosEx(1000000, 1000000, 1000000, 1000000,
      3, 0, 0, 15, True),
    'zero cache rates fall back to input');
  CheckEqual(Int64(0),
    EstimateCostNanosEx(1000, 1000, 1000, 1000, 3, 0.3, 3.75, 15, False),
    'cache-aware unknown price');
  CheckEqual(Int64(0),
    EstimateCostNanosEx(1000, 1000, 1000, 1000, 0, 0, 0, 0, True),
    'cache-aware all-zero price');
  CheckTrue(Pos('"input_tokens":200', UsageLedgerToJson(L)) > 0, 'json input');
  CheckTrue(Pos('"unknown":true', UsageLedgerToJson(L)) > 0, 'json unknown');
  CheckTrue(Pos('"cost_source":"provider"', UsageLedgerToJson(L)) > 0,
    'json cost source');
  CheckTrue(Pos('input=200', UsageLedgerToPlain(L)) > 0, 'plain input');
  CheckTrue(Pos('cost_source=provider', UsageLedgerToPlain(L)) > 0,
    'plain cost source');
  CheckTrue(Pos('"budget_known":false', UsageLedgerToJson(L)) > 0,
    'json budget known');
  CheckTrue(Pos('budget_remaining_tokens=0', UsageLedgerToPlain(L)) > 0,
    'plain budget remaining');
  { A05g：已用/上限四字段 additive 输出。 }
  L.BudgetKnown := True;
  L.BudgetTokensUsed := 82;
  L.BudgetToolsUsed := 3;
  L.BudgetTokensLimit := 100;
  L.BudgetToolsLimit := 5;
  L.BudgetRemainingTokens := 18;
  L.BudgetRemainingTools := 2;
  CheckTrue(Pos('"budget_tokens_used":82', UsageLedgerToJson(L)) > 0,
    'json budget used tokens');
  CheckTrue(Pos('"budget_tools_used":3', UsageLedgerToJson(L)) > 0,
    'json budget used tools');
  CheckTrue(Pos('"budget_tokens_limit":100', UsageLedgerToJson(L)) > 0,
    'json budget limit tokens');
  CheckTrue(Pos('"budget_tools_limit":5', UsageLedgerToJson(L)) > 0,
    'json budget limit tools');
  CheckTrue(Pos('budget_tokens_used=82', UsageLedgerToPlain(L)) > 0,
    'plain budget used tokens');
  CheckTrue(Pos('budget_tools_limit=5', UsageLedgerToPlain(L)) > 0,
    'plain budget limit tools');
end;

procedure TestProviderUsageMapping;
var
  U, M: TTokenUsage;
begin
  U := Default(TTokenUsage);
  U.InputTokens := 10;
  U.OutputTokens := 20;
  U.TotalTokens := 30;
  U.CacheReadInputTokens := 7;
  U.CacheWriteInputTokens := 8;
  U.ReasoningTokens := 9;
  M := CanonicalUsage(upOpenAI, U, True);
  CheckEqual(Int64(7), M.CacheReadInputTokens, 'openai cache read');
  CheckEqual(Int64(0), M.CacheWriteInputTokens, 'openai cache write off');
  CheckEqual(Int64(9), M.ReasoningTokens, 'openai reasoning');
  M := CanonicalUsage(upAnthropic, U, True);
  CheckEqual(Int64(7), M.CacheReadInputTokens, 'anthropic cache read');
  CheckEqual(Int64(8), M.CacheWriteInputTokens, 'anthropic cache write');
  CheckEqual(Int64(0), M.ReasoningTokens, 'anthropic reasoning off');
  M := CanonicalUsage(upGemini, U, True);
  CheckEqual(Int64(0), M.CacheWriteInputTokens, 'gemini cache write off');
  CheckEqual(Int64(9), M.ReasoningTokens, 'gemini reasoning');
  M := CanonicalUsage(upGrok, U, True);
  CheckEqual(Int64(0), M.CacheWriteInputTokens, 'grok cache write off');
  CheckEqual(Int64(7), M.CacheReadInputTokens, 'grok cache read');
  M := CanonicalUsage(upFake, U, True);
  CheckEqual(Int64(0), M.CacheReadInputTokens, 'fake cache read off');
  CheckEqual(Int64(0), M.CacheWriteInputTokens, 'fake cache write off');
  CheckEqual(Int64(0), M.ReasoningTokens, 'fake reasoning off');
  CheckEqual(Int64(10), M.InputTokens, 'fake input kept');
  M := CanonicalUsage(upUnknown, U, True);
  CheckEqual(Int64(7), M.CacheReadInputTokens, 'unknown pass-through');
  CheckTrue(UsageProviderOf('xai') = upGrok, 'xai alias grok');
  CheckTrue(UsageProviderOf('openai_compat') = upOpenAI, 'compat alias');
  CheckTrue(UsageProviderOf('nope') = upUnknown, 'unknown provider');
end;

procedure TestBudgetEmitsUsageEvent;
var
  S: TSession;
  B, B2: TRuntimeBudget;
  Delta: TStreamDelta;
  Arr: specialize TArray<TStreamDelta>;
  I, Hits: Integer;
  P: string;
begin
  S := TSession.Create('usage-budget');
  B := TRuntimeBudget.Create;
  try
    B.BindSession(S);
    B.SetBudgetLimits(100, 5);
    { fake 不支持 cache/reasoning：采样必须清零，不伪造。 }
    B.SetUsageProviderName('fake');
    Delta := Default(TStreamDelta);
    Delta.Kind := sdkMessageEnd;
    Delta.HasUsage := True;
    Delta.Usage.InputTokens := 11;
    Delta.Usage.OutputTokens := 22;
    Delta.Usage.TotalTokens := 33;
    Delta.Usage.CacheReadInputTokens := 7;
    Delta.Usage.ReasoningTokens := 9;
    SetLength(Arr, 1);
    Arr[0] := Delta;
    CheckEqual(Int64(11 + 4 * 22), B.WeightedTokens(Arr), 'weighted');
    CheckEqual(Int64(11), B.UsageTotals.InputTokens, 'budget totals input');
    CheckEqual(Int64(22), B.UsageTotals.OutputTokens, 'budget totals output');
    CheckEqual(1, B.UsageTotals.Turns, 'budget turns');
    CheckEqual(Int64(0), B.UsageTotals.CacheReadInputTokens,
      'fake cache read mapped off');
    CheckEqual(Int64(0), B.UsageTotals.ReasoningTokens,
      'fake reasoning mapped off');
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
    { A05e：已用预算跨重绑定保留（resume 不得清零账户）。 }
    B.Deduct(41, 0);
    CheckEqual(Int64(59), S.BudgetRemainingTokens, 'deduct remaining');
    B2 := TRuntimeBudget.Create;
    try
      B2.SetBudgetLimits(100, 5);
      B2.BindSession(S);
      CheckEqual(Int64(41), S.Budget.TokensUsed, 'rebind keeps tokens used');
      CheckEqual(Int64(59), S.BudgetRemainingTokens, 'rebind keeps remaining');
    finally
      B2.Free;
    end;
  finally
    B.Free;
    S.Free;
  end;
end;

begin
  T := TTestSuite.Create('code888.runtime.usage');
  T.Test('ledger accumulate/delta/estimate/json', @TestLedgerPure);
  T.Test('provider usage mapping', @TestProviderUsageMapping);
  T.Test('budget emits usage_update event', @TestBudgetEmitsUsageEvent);
  if not T.Run then
    Halt(1);
end.
