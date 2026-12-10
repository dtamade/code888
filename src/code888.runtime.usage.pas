unit code888.runtime.usage;
{**
 * runtime.usage — A05 usage/cost 记账（纯数据 + JSON 出口）。
 * 输入是 provider 的 TTokenUsage；累计 input/output/cache-read/cache-write/
 * reasoning/total 与成本纳单位（1USD=1e10）。未知 usage 显式 Unknown，
 * 不伪造 0 成本。价格口径：provider 返回 CostNanos >0 优先；否则由
 * 调用方按 catalog 单价估算（EstimateCostNanos）。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.json,
  nextpas.core.json.builder,
  nextpas.core.text.conv,
  code888.protocol.types;

type
  TUsageCostSource = (ucsUnknown, ucsProvider, ucsEstimated);

  TUsageLedger = record
    InputTokens: Int64;
    OutputTokens: Int64;
    TotalTokens: Int64;
    NonCachedInputTokens: Int64;
    CacheReadInputTokens: Int64;
    CacheWriteInputTokens: Int64;
    ReasoningTokens: Int64;
    CostNanos: Int64;   { 0 = 未知/未估算 }
    CostSource: TUsageCostSource; { provider / estimated / unknown }
    Turns: Integer;
    Unknown: Boolean;   { 至少一轮 provider 未给 usage }
    { A05c：会话 budget 余量（只在有限额时 Known；usage 不强制预算） }
    BudgetKnown: Boolean;
    BudgetRemainingTokens: Int64;
    BudgetRemainingTools: Int64;
    { A05g：已用/上限与余量一起输出，避免相同 remaining 的不同账户不可区分。 }
    BudgetTokensUsed: Int64;
    BudgetToolsUsed: Int64;
    BudgetTokensLimit: Int64;
    BudgetToolsLimit: Int64;
  end;

function EmptyUsageLedger: TUsageLedger;
{ 累加一轮 usage（AHasUsage=False → Unknown=True，数值不变）。 }
procedure UsageAccumulate(var L: TUsageLedger; const U: TTokenUsage;
  AHasUsage: Boolean);
{ 单价估算（USD/百万 token；catalog Known=False 或单价<=0 → 0）。 }
function EstimateCostNanos(AInputTokens, AOutputTokens: Int64;
  AInputPerMTok, AOutputPerMTok: Double; AKnown: Boolean): Int64;
{ A05h：缓存感知估算。cache 单价 <=0 = 无独立价，按 input 单价保守回退；
  未知价格/全 0 单价保持 0（不伪造成本）。 }
function EstimateCostNanosEx(AInputTokens, ACacheReadTokens,
  ACacheWriteTokens, AOutputTokens: Int64;
  AInputPerMTok, ACacheReadPerMTok, ACacheWritePerMTok,
  AOutputPerMTok: Double; AKnown: Boolean): Int64;
{ 合并/差值（会话累计 - 已报累计）。 }
function UsageSum(const A, B: TUsageLedger): TUsageLedger;
function UsageDelta(const ATotal, AReported: TUsageLedger): TUsageLedger;
function UsageCostSourceToStr(ASource: TUsageCostSource): string;
function UsageLedgerToJson(const L: TUsageLedger): string;
function UsageLedgerToPlain(const L: TUsageLedger): string;

implementation

function EmptyUsageLedger: TUsageLedger;
begin
  Result := Default(TUsageLedger);
end;

procedure UsageAccumulate(var L: TUsageLedger; const U: TTokenUsage;
  AHasUsage: Boolean);
begin
  if not AHasUsage then
  begin
    L.Unknown := True;
    Exit;
  end;
  Inc(L.InputTokens, U.InputTokens);
  Inc(L.OutputTokens, U.OutputTokens);
  if U.TotalTokens > 0 then
    Inc(L.TotalTokens, U.TotalTokens)
  else
    Inc(L.TotalTokens, U.InputTokens + U.OutputTokens);
  Inc(L.NonCachedInputTokens, U.NonCachedInputTokens);
  Inc(L.CacheReadInputTokens, U.CacheReadInputTokens);
  Inc(L.CacheWriteInputTokens, U.CacheWriteInputTokens);
  Inc(L.ReasoningTokens, U.ReasoningTokens);
  if U.CostNanos > 0 then
  begin
    Inc(L.CostNanos, U.CostNanos);
    L.CostSource := ucsProvider;
  end;
  Inc(L.Turns);
end;

function EstimateCostNanos(AInputTokens, AOutputTokens: Int64;
  AInputPerMTok, AOutputPerMTok: Double; AKnown: Boolean): Int64;
begin
  Result := EstimateCostNanosEx(AInputTokens, 0, 0, AOutputTokens,
    AInputPerMTok, 0, 0, AOutputPerMTok, AKnown);
end;

function EstimateCostNanosEx(AInputTokens, ACacheReadTokens,
  ACacheWriteTokens, AOutputTokens: Int64;
  AInputPerMTok, ACacheReadPerMTok, ACacheWritePerMTok,
  AOutputPerMTok: Double; AKnown: Boolean): Int64;
var
  USD, Nanos: Double;
  LInputRate, LReadRate, LWriteRate: Double;
begin
  Result := 0;
  if not AKnown then
    Exit;
  LInputRate := AInputPerMTok;
  if LInputRate < 0 then
    LInputRate := 0;
  { 0/负 cache 单价 = 无独立价：按 input 价保守回退，不伪造缓存折扣。 }
  LReadRate := ACacheReadPerMTok;
  if LReadRate <= 0 then
    LReadRate := LInputRate;
  LWriteRate := ACacheWritePerMTok;
  if LWriteRate <= 0 then
    LWriteRate := LInputRate;
  if (LInputRate <= 0) and (LReadRate <= 0) and
    (LWriteRate <= 0) and (AOutputPerMTok <= 0) then
    Exit;
  USD := (AInputTokens / 1000000.0) * LInputRate +
    (ACacheReadTokens / 1000000.0) * LReadRate +
    (ACacheWriteTokens / 1000000.0) * LWriteRate +
    (AOutputTokens / 1000000.0) * AOutputPerMTok;
  if USD <= 0 then
    Exit;
  Nanos := USD * 10000000000.0;
  if Nanos >= 9.22e18 then
    Exit(High(Int64));
  Result := Int64(Round(Nanos));
end;

function UsageSum(const A, B: TUsageLedger): TUsageLedger;
begin
  Result.InputTokens := A.InputTokens + B.InputTokens;
  Result.OutputTokens := A.OutputTokens + B.OutputTokens;
  Result.TotalTokens := A.TotalTokens + B.TotalTokens;
  Result.NonCachedInputTokens := A.NonCachedInputTokens + B.NonCachedInputTokens;
  Result.CacheReadInputTokens := A.CacheReadInputTokens + B.CacheReadInputTokens;
  Result.CacheWriteInputTokens := A.CacheWriteInputTokens + B.CacheWriteInputTokens;
  Result.ReasoningTokens := A.ReasoningTokens + B.ReasoningTokens;
  Result.CostNanos := A.CostNanos + B.CostNanos;
  if B.CostSource = ucsProvider then
    Result.CostSource := ucsProvider
  else if A.CostSource = ucsProvider then
    Result.CostSource := ucsProvider
  else if (A.CostSource = ucsEstimated) or (B.CostSource = ucsEstimated) then
    Result.CostSource := ucsEstimated
  else
    Result.CostSource := ucsUnknown;
  Result.Turns := A.Turns + B.Turns;
  Result.Unknown := A.Unknown or B.Unknown;
  { budget 不在 usage 累加域：显式归零，避免 record 局部字段未初始化。 }
  Result.BudgetKnown := False;
  Result.BudgetRemainingTokens := 0;
  Result.BudgetRemainingTools := 0;
  Result.BudgetTokensUsed := 0;
  Result.BudgetToolsUsed := 0;
  Result.BudgetTokensLimit := 0;
  Result.BudgetToolsLimit := 0;
end;

function UsageDelta(const ATotal, AReported: TUsageLedger): TUsageLedger;
begin
  Result.InputTokens := ATotal.InputTokens - AReported.InputTokens;
  Result.OutputTokens := ATotal.OutputTokens - AReported.OutputTokens;
  Result.TotalTokens := ATotal.TotalTokens - AReported.TotalTokens;
  Result.NonCachedInputTokens := ATotal.NonCachedInputTokens -
    AReported.NonCachedInputTokens;
  Result.CacheReadInputTokens := ATotal.CacheReadInputTokens -
    AReported.CacheReadInputTokens;
  Result.CacheWriteInputTokens := ATotal.CacheWriteInputTokens -
    AReported.CacheWriteInputTokens;
  Result.ReasoningTokens := ATotal.ReasoningTokens - AReported.ReasoningTokens;
  Result.CostNanos := ATotal.CostNanos - AReported.CostNanos;
  Result.CostSource := ATotal.CostSource;
  Result.Turns := ATotal.Turns - AReported.Turns;
  Result.Unknown := ATotal.Unknown;
  Result.BudgetKnown := False;
  Result.BudgetRemainingTokens := 0;
  Result.BudgetRemainingTools := 0;
  Result.BudgetTokensUsed := 0;
  Result.BudgetToolsUsed := 0;
  Result.BudgetTokensLimit := 0;
  Result.BudgetToolsLimit := 0;
end;

function UsageCostSourceToStr(ASource: TUsageCostSource): string;
begin
  case ASource of
    ucsProvider: Result := 'provider';
    ucsEstimated: Result := 'estimated';
    else Result := 'unknown';
  end;
end;

function UsageLedgerToJson(const L: TUsageLedger): string;
var
  B: IJsonBuilder;
begin
  B := JsonBuilder(256);
  B.BeginObject;
  B.Key('input_tokens'); B.Int(L.InputTokens);
  B.Key('output_tokens'); B.Int(L.OutputTokens);
  B.Key('total_tokens'); B.Int(L.TotalTokens);
  B.Key('non_cached_input_tokens'); B.Int(L.NonCachedInputTokens);
  B.Key('cache_read_tokens'); B.Int(L.CacheReadInputTokens);
  B.Key('cache_write_tokens'); B.Int(L.CacheWriteInputTokens);
  B.Key('reasoning_tokens'); B.Int(L.ReasoningTokens);
  B.Key('cost_nanos'); B.Int(L.CostNanos);
  B.Key('cost_source'); B.Str(UsageCostSourceToStr(L.CostSource));
  B.Key('turns'); B.Int(L.Turns);
  B.Key('unknown'); B.Bool(L.Unknown);
  B.Key('budget_known'); B.Bool(L.BudgetKnown);
  B.Key('budget_remaining_tokens'); B.Int(L.BudgetRemainingTokens);
  B.Key('budget_remaining_tools'); B.Int(L.BudgetRemainingTools);
  B.Key('budget_tokens_used'); B.Int(L.BudgetTokensUsed);
  B.Key('budget_tools_used'); B.Int(L.BudgetToolsUsed);
  B.Key('budget_tokens_limit'); B.Int(L.BudgetTokensLimit);
  B.Key('budget_tools_limit'); B.Int(L.BudgetToolsLimit);
  B.EndObject;
  Result := B.ToString;
end;

function UsageLedgerToPlain(const L: TUsageLedger): string;
begin
  Result := 'input=' + IntToStr(L.InputTokens) +
    ' output=' + IntToStr(L.OutputTokens) +
    ' total=' + IntToStr(L.TotalTokens) +
    ' cache_read=' + IntToStr(L.CacheReadInputTokens) +
    ' cache_write=' + IntToStr(L.CacheWriteInputTokens) +
    ' reasoning=' + IntToStr(L.ReasoningTokens) +
    ' cost_nanos=' + IntToStr(L.CostNanos) +
    ' cost_source=' + UsageCostSourceToStr(L.CostSource) +
    ' turns=' + IntToStr(L.Turns) +
    ' unknown=' + BoolToStr(L.Unknown, 'true', 'false') +
    ' budget_known=' + BoolToStr(L.BudgetKnown, 'true', 'false') +
    ' budget_remaining_tokens=' + IntToStr(L.BudgetRemainingTokens) +
    ' budget_remaining_tools=' + IntToStr(L.BudgetRemainingTools) +
    ' budget_tokens_used=' + IntToStr(L.BudgetTokensUsed) +
    ' budget_tools_used=' + IntToStr(L.BudgetToolsUsed) +
    ' budget_tokens_limit=' + IntToStr(L.BudgetTokensLimit) +
    ' budget_tools_limit=' + IntToStr(L.BudgetToolsLimit);
end;

end.
