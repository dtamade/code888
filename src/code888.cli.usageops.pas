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

function UsageBudgetFromEvents(ASession: TSession; out ATokens,
  ATools: Int64): Boolean;
var
  I: Integer;
  Doc: IJsonDocument;
  V: TJsonValue;
begin
  Result := False;
  ATokens := 0;
  ATools := 0;
  for I := 0 to ASession.EventCount - 1 do
    if ASession.GetEvent(I).Kind = EK_BUDGET_UPDATED then
    begin
      if not TryJsonParse(string(ASession.GetEvent(I).Payload), Doc) or
        Doc.HasError then
        Continue;
      V := Doc.Root.ObjectGet('tokens_remaining');
      if V.IsValid then ATokens := V.AsInt;
      V := Doc.Root.ObjectGet('tools_remaining');
      if V.IsValid then ATools := V.AsInt;
      Result := True;
    end;
end;

{ A05d：无 budget_updated 事件时（新会话/事件被裁剪）从 meta 恢复的限额
  计算剩余；事件始终优先（上面的最后快照）。0 限额 = 未配置，不冒充已知。 }
function UsageBudgetFromSession(ASession: TSession; out ATokens,
  ATools: Int64): Boolean;
var
  B: TSessionBudget;
begin
  B := ASession.Budget;
  Result := (B.TokensLimit > 0) or (B.ToolsLimit > 0);
  ATokens := 0;
  ATools := 0;
  if not Result then
    Exit;
  ATokens := ASession.BudgetRemainingTokens;
  ATools := ASession.BudgetRemainingTools;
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
    { A05c：预算余量取最后一条 budget_updated 事件（持久化、跨进程可读；
      不依赖当前进程内 session budget，不发请求）。A05d：没有事件时回落
      meta 限额（InitBudget 已原子落盘），事件仍优先。 }
    if UsageBudgetFromEvents(S, L.BudgetRemainingTokens,
      L.BudgetRemainingTools) then
      L.BudgetKnown := True
    else if UsageBudgetFromSession(S, L.BudgetRemainingTokens,
      L.BudgetRemainingTools) then
      L.BudgetKnown := True;
    { A05b：provider 未给 CostNanos 时，按会话 provider/model 的 catalog
      单价估算；未知价格保持 0/unknown，不伪造。 }
    if L.CostNanos <= 0 then
      if CatalogResolve(S.ProviderName, S.ModelName, Entry) and
        Entry.Price.Known then
      begin
        L.CostNanos := EstimateCostNanos(L.InputTokens, L.OutputTokens,
          Entry.Price.InputPerMTok, Entry.Price.OutputPerMTok, True);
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
