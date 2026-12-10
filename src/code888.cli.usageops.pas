unit code888.cli.usageops;
{**
 * CLI usage/cost 查询（A05）：本地只读，汇总 session 事件 usage_update。
 * 不做网络/provider 调用；成本纳单位（1 USD = 1e10）。
 * 退出码：0 查询成功；1 用法/会话不存在；2 会话损坏。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  code888.config;

{ `usage [--session <id>] [--format plain|json]`（缺省会话 = 当前 workspace
  最近会话；无会话 → 零行 + unknown=true）。 }
function CliUsage(const ARest: array of string; const Fmt: string): Integer;

implementation

uses
  nextpas.core.base,
  nextpas.core.fs,
  nextpas.core.exception,
  nextpas.core.json,
  nextpas.core.json.value,
  nextpas.core.json.types,
  nextpas.core.text.conv,
  code888.protocol,
  code888.protocol.types,
  code888.provider.catalog,
  code888.session,
  code888.runtime.usage;

function UsageEventSum(const AJson: string; var L: TUsageLedger): Boolean;
var
  Doc: IJsonDocument;
  V: TJsonValue;
begin
  Result := False;
  if not TryJsonParse(AJson, Doc) or Doc.HasError then
    Exit;
  V := Doc.Root.ObjectGet('input_tokens');
  if V.IsValid then L.InputTokens := L.InputTokens + V.AsInt;
  V := Doc.Root.ObjectGet('output_tokens');
  if V.IsValid then L.OutputTokens := L.OutputTokens + V.AsInt;
  V := Doc.Root.ObjectGet('total_tokens');
  if V.IsValid then L.TotalTokens := L.TotalTokens + V.AsInt;
  V := Doc.Root.ObjectGet('cache_read_tokens');
  if V.IsValid then L.CacheReadInputTokens := L.CacheReadInputTokens + V.AsInt;
  V := Doc.Root.ObjectGet('cache_write_tokens');
  if V.IsValid then L.CacheWriteInputTokens := L.CacheWriteInputTokens + V.AsInt;
  V := Doc.Root.ObjectGet('reasoning_tokens');
  if V.IsValid then L.ReasoningTokens := L.ReasoningTokens + V.AsInt;
  V := Doc.Root.ObjectGet('cost_nanos');
  if V.IsValid then L.CostNanos := L.CostNanos + V.AsInt;
  V := Doc.Root.ObjectGet('turns');
  if V.IsValid then L.Turns := L.Turns + V.AsInt;
  V := Doc.Root.ObjectGet('unknown');
  if V.IsValid and V.AsBool then L.Unknown := True;
  Result := True;
end;

function UsageBudgetFromEvents(ASession: TSession; var L: TUsageLedger): Boolean;
var
  I: Integer;
  Doc: IJsonDocument;
  V: TJsonValue;
  UsedT, UsedTool, RemT, RemTool: Int64;
  HasT, HasTool: Boolean;
begin
  { A05g：事件快照只作为兼容回落（meta 无持久限额的旧会话）。正常会话的
    limit/used 由 A05d/A05e/A05f 恢复并已在 Load 时对账。 }
  Result := False;
  for I := 0 to ASession.EventCount - 1 do
    if ASession.GetEvent(I).Kind = EK_BUDGET_UPDATED then
    begin
      if not TryJsonParse(string(ASession.GetEvent(I).Payload), Doc) or
        Doc.HasError then
        Continue;
      HasT := Doc.Root.ObjectHas('tokens_used') or
        Doc.Root.ObjectHas('tokens_remaining');
      HasTool := Doc.Root.ObjectHas('tools_used') or
        Doc.Root.ObjectHas('tools_remaining');
      UsedT := 0;
      UsedTool := 0;
      RemT := 0;
      RemTool := 0;
      V := Doc.Root.ObjectGet('tokens_used');
      if V.IsValid then UsedT := V.AsInt;
      V := Doc.Root.ObjectGet('tokens_remaining');
      if V.IsValid then RemT := V.AsInt;
      V := Doc.Root.ObjectGet('tools_used');
      if V.IsValid then UsedTool := V.AsInt;
      V := Doc.Root.ObjectGet('tools_remaining');
      if V.IsValid then RemTool := V.AsInt;
      if not (HasT or HasTool) then
        Continue;
      L.BudgetTokensUsed := UsedT;
      L.BudgetRemainingTokens := RemT;
      if RemT <= High(Int64) - UsedT then
        L.BudgetTokensLimit := UsedT + RemT
      else
        L.BudgetTokensLimit := 0;
      L.BudgetToolsUsed := UsedTool;
      L.BudgetRemainingTools := RemTool;
      if RemTool <= High(Int64) - UsedTool then
        L.BudgetToolsLimit := UsedTool + RemTool
      else
        L.BudgetToolsLimit := 0;
      Result := True;
    end;
end;

{ A05g：会话 budget 是限额/已用/余量的主源（A05d/A05e/A05f 已从 meta
  恢复并对事件对账）。0 限额 = 未配置，不冒充已知。 }
function UsageBudgetFromSession(ASession: TSession; var L: TUsageLedger): Boolean;
var
  B: TSessionBudget;
begin
  B := ASession.Budget;
  Result := (B.TokensLimit > 0) or (B.ToolsLimit > 0);
  if not Result then
    Exit;
  L.BudgetKnown := True;
  L.BudgetTokensUsed := B.TokensUsed;
  L.BudgetToolsUsed := B.ToolsUsed;
  L.BudgetTokensLimit := B.TokensLimit;
  L.BudgetToolsLimit := B.ToolsLimit;
  L.BudgetRemainingTokens := ASession.BudgetRemainingTokens;
  L.BudgetRemainingTools := ASession.BudgetRemainingTools;
end;

function CliUsage(const ARest: array of string; const Fmt: string): Integer;
var
  I: Integer;
  SessId, Err: string;
  HaveSess: Boolean;
  Home, WKey: string;
  S: TSession;
  L: TUsageLedger;
  Found: Boolean;
  Entry: TCatalogEntry;
begin
  SessId := '';
  HaveSess := False;
  I := 0;
  while I <= High(ARest) do
  begin
    if ARest[I] = '--session' then
    begin
      if HaveSess then begin WriteLn(StdErr, 'error: usage: duplicate --session'); Exit(1); end;
      if I + 1 > High(ARest) then begin WriteLn(StdErr, 'error: usage: --session requires a value'); Exit(1); end;
      SessId := ARest[I + 1];
      if SessId = '' then begin WriteLn(StdErr, 'error: usage: --session requires a non-empty value'); Exit(1); end;
      HaveSess := True;
      Inc(I, 2);
    end
    else
    begin
      WriteLn(StdErr, 'error: usage: unknown option: ', ARest[I]);
      Exit(1);
    end;
  end;
  Home := Code888Home;
  WKey := EncodeWorkspaceKey(GetCwd);
  if not HaveSess then
    SessId := FindRecentSessionId(Home, WKey);
  if SessId = '' then
  begin
    L := EmptyUsageLedger;
    L.Unknown := True;
    if Fmt = 'json' then
      WriteLn(UsageLedgerToJson(L))
    else
      WriteLn(UsageLedgerToPlain(L));
    Exit(0);
  end;
  if not IsValidSessionId(SessId) then
  begin
    WriteLn(StdErr, 'error: usage: invalid session id: ', SessId);
    Exit(1);
  end;
  S := nil;
  L := EmptyUsageLedger;
  Found := False;
  try
    try
      S := LoadSessionByIdInWorkspaceReadOnly(Home, WKey, SessId);
    except
      on E: Exception do
      begin
        WriteLn(StdErr, 'error: usage: session not found: ', SessId);
        Exit(1);
      end;
    end;
    for I := 0 to S.EventCount - 1 do
      if S.GetEvent(I).Kind = EK_USAGE_UPDATED then
        if UsageEventSum(string(S.GetEvent(I).Payload), L) then
          Found := True;
    if not Found then
      L.Unknown := True;
    { A05g：会话 budget（A05d/A05e/A05f 恢复并对账）主源；meta 无持久限额的
      旧会话才回落末条 budget_updated 快照（used+remaining 推 limit）。 }
    if not UsageBudgetFromSession(S, L) then
      UsageBudgetFromEvents(S, L);
    { A05b：provider 未给 CostNanos 时，按会话 provider/model 的 catalog
      单价估算；未知价格保持 0/unknown，不伪造。 }
    if L.CostNanos <= 0 then
      if CatalogResolve(S.ProviderName, S.ModelName, Entry) and
        Entry.Price.Known then
      begin
        L.CostNanos := EstimateCostNanosEx(L.InputTokens,
          L.CacheReadInputTokens, L.CacheWriteInputTokens, L.OutputTokens,
          Entry.Price.InputPerMTok, Entry.Price.CacheReadPerMTok,
          Entry.Price.CacheWritePerMTok, Entry.Price.OutputPerMTok, True);
        if L.CostNanos > 0 then
          L.CostSource := ucsEstimated;
      end;
    if Fmt = 'json' then
    begin
      WriteLn('{"schema":"code888.usage.v1","session":"', SessId, '",',
        Copy(UsageLedgerToJson(L), 2, MaxInt));
    end
    else
      WriteLn('session=', SessId, ' ', UsageLedgerToPlain(L));
    Result := 0;
  finally
    S.Free;
  end;
end;

end.
