unit code888.runtime.budget;
{**
 * runtime budget 簇（God-object 拆分第四片）。
 * 预算扣减 / 加权 token / doom-loop 计数纯逻辑，零 IO 零拷贝。
 * 主 runtime 仅持薄包装委托；重逻辑单源于此，门测可直测。
 * 对照 codex BudgetTracker + opencode budget_warning 同族。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  code888.protocol,
  code888.provider.usage,
  code888.runtime.usage,
  code888.session;

const
  { R826：预算耗尽原因文面（唯一文本环：Subagent/Turn 双宿主 BudgetDeduct
    两腿 + compact 收尾一腿同词消费，门测同词钉住，改词即红）。 }
  kBudgetExhaustedReason = 'budget exhausted';

type
  { 预算状态面（值语义，宿主字段薄代理） }
  TRuntimeBudget = class
  private
    FSession: TSession;
    FBudgetHit: Boolean;
    FBudgetWarnThreshold: Int64;
    FBudgetWarned: Boolean;
    FMaxToolRounds: Integer;
    FCompactionBudget: Integer;
    FDoomLoopThreshold: Integer;
    FDoomCount: Integer;
    FDoomLastKey: string;
    { Wave 3 刀 9：预算化压缩旋钮（默认 DefaultCompactKnobs） }
    FCompactTailTurns: Integer;
    FCompactPreserveRecent: Integer;
    FCompactPrune: Boolean;
    FCompactTokenBudget: Int64;
    FCompactAuto: Boolean;
    { A05：会话级 usage 累计（WeightedTokens 每轮增量落 usage_update 事件）。 }
    FUsageTotals: TUsageLedger;
    { A05c：provider 字段规范化表选择（fake/replay 不伪造 cache/reasoning）。 }
    FUsageProvider: TUsageProvider;
    { 启动期 ApplyRuntimeConfig 可能先于 BindSession 设置预算；暂存到绑定。 }
    FPendingBudgetSet: Boolean;
    FPendingTokensLimit, FPendingToolsLimit: Int64;
    procedure AppendBudgetSnapshot;
  public
    constructor Create;
    procedure BindSession(ASession: TSession);
    procedure SetBudgetLimits(ATokensLimit, AToolsLimit: Int64);
    procedure SetBudgetWarnThreshold(AThreshold: Int64);
    procedure SetMaxToolRounds(AMax: Integer);
    procedure SetCompactionBudget(AMax: Integer);
    function CompactionBudget: Integer;
    procedure DecCompactionBudget;
    { Wave 3 刀 9：压缩旋钮（非法值回落默认；预算<=0=自动压缩关） }
    procedure SetCompactionKnobs(ATailTurns, APreserveRecent: Integer;
      APrune: Boolean);
    procedure SetCompactionTokenBudget(ALimit: Int64);
    procedure SetCompactionAuto(AOn: Boolean);
    function CompactionKnobs: TCompactKnobs;
    procedure SetDoomLoopThreshold(AThreshold: Integer);
    { 零拷贝：ADeltas const 数组引用，不复制 deltas }
    function WeightedTokens(const ADeltas: array of TStreamDelta): Int64;
    { 扣减并处理 hit/warn 事件；返回 True=命中耗尽 }
    function Deduct(ATokens, ATools: Int64): Boolean;
    procedure ResetTurn;
    function IsExhausted: Boolean;
    function UsageTotals: TUsageLedger;
    procedure SetUsageProviderName(const AName: string);
    property BudgetHit: Boolean read FBudgetHit write FBudgetHit;
    property MaxToolRounds: Integer read FMaxToolRounds;
    property DoomThreshold: Integer read FDoomLoopThreshold;
    property DoomCount: Integer read FDoomCount write FDoomCount;
    property DoomLastKey: string read FDoomLastKey write FDoomLastKey;
  end;

implementation

uses
  nextpas.core.time,
  nextpas.core.json,
  nextpas.core.json.builder;

constructor TRuntimeBudget.Create;
var
  K: TCompactKnobs;
begin
  inherited Create;
  FMaxToolRounds := 10;
  FCompactionBudget := 1;
  K := DefaultCompactKnobs;
  FCompactTailTurns := K.TailTurns;
  FCompactPreserveRecent := K.PreserveRecent;
  FCompactPrune := K.PruneToolResults;
  FCompactTokenBudget := K.TokenBudget;
  FCompactAuto := K.AutoCompact;
  FBudgetHit := False;
  FBudgetWarnThreshold := 0;
  FBudgetWarned := False;
  FDoomLoopThreshold := 0;
  FDoomCount := 0;
  FDoomLastKey := '';
  FUsageTotals := EmptyUsageLedger;
  FUsageProvider := upUnknown;
  FPendingBudgetSet := False;
  FPendingTokensLimit := 0;
  FPendingToolsLimit := 0;
end;

procedure TRuntimeBudget.BindSession(ASession: TSession);
begin
  FSession := ASession;
  if (FSession <> nil) and FPendingBudgetSet then
  begin
    { A05e：resume 会话已有持久用量；绑定只换上限，不把账户清零。 }
    FSession.InitBudgetPreserveUsage(FPendingTokensLimit, FPendingToolsLimit);
    FPendingBudgetSet := False;
  end;
end;

procedure TRuntimeBudget.SetBudgetLimits(ATokensLimit, AToolsLimit: Int64);
begin
  if FSession = nil then
  begin
    { 启动期配置先于会话绑定：暂存，BindSession 时生效。 }
    FPendingTokensLimit := ATokensLimit;
    FPendingToolsLimit := AToolsLimit;
    FPendingBudgetSet := True;
    Exit;
  end;
  { A05e：运行中重配限额只换上限，已用与在飞预留保留（预算是累计上限，
    不是每进程账户）。 }
  FSession.InitBudgetPreserveUsage(ATokensLimit, AToolsLimit);
end;

procedure TRuntimeBudget.SetBudgetWarnThreshold(AThreshold: Int64);
begin
  if AThreshold < 0 then
    AThreshold := 0;
  FBudgetWarnThreshold := AThreshold;
  FBudgetWarned := False;
end;

procedure TRuntimeBudget.SetMaxToolRounds(AMax: Integer);
begin
  if AMax < 0 then
    AMax := 0;
  FMaxToolRounds := AMax;
end;

procedure TRuntimeBudget.SetCompactionBudget(AMax: Integer);
begin
  if AMax < 0 then
    AMax := 0;
  FCompactionBudget := AMax;
end;

function TRuntimeBudget.CompactionBudget: Integer;
begin
  Result := FCompactionBudget;
end;

procedure TRuntimeBudget.SetCompactionKnobs(ATailTurns,
  APreserveRecent: Integer; APrune: Boolean);
begin
  if ATailTurns < 0 then
    ATailTurns := 0;
  if APreserveRecent < 0 then
    APreserveRecent := 0;
  FCompactTailTurns := ATailTurns;
  FCompactPreserveRecent := APreserveRecent;
  FCompactPrune := APrune;
end;

procedure TRuntimeBudget.SetCompactionTokenBudget(ALimit: Int64);
begin
  if ALimit < 0 then
    ALimit := 0;
  FCompactTokenBudget := ALimit;
end;

procedure TRuntimeBudget.SetCompactionAuto(AOn: Boolean);
begin
  FCompactAuto := AOn;
end;

function TRuntimeBudget.CompactionKnobs: TCompactKnobs;
begin
  Result.TailTurns := FCompactTailTurns;
  Result.PreserveRecent := FCompactPreserveRecent;
  Result.PruneToolResults := FCompactPrune;
  Result.TokenBudget := FCompactTokenBudget;
  Result.AutoCompact := FCompactAuto;
end;

procedure TRuntimeBudget.DecCompactionBudget;
begin
  if FCompactionBudget > 0 then
    Dec(FCompactionBudget);
end;

procedure TRuntimeBudget.SetDoomLoopThreshold(AThreshold: Integer);
begin
  if AThreshold < 0 then
    AThreshold := 0;
  FDoomLoopThreshold := AThreshold;
  FDoomCount := 0;
  FDoomLastKey := '';
end;

function TRuntimeBudget.WeightedTokens(const ADeltas: array of TStreamDelta): Int64;
var
  I: Integer;
  Before, After, Delta: TUsageLedger;
begin
  Result := 0;
  Before := FUsageTotals;
  for I := 0 to High(ADeltas) do
    if ADeltas[I].Kind = sdkMessageEnd then
    begin
      if ADeltas[I].HasUsage then
      begin
        UsageAccumulate(FUsageTotals,
          CanonicalUsage(FUsageProvider, ADeltas[I].Usage, True), True);
        Inc(Result, ADeltas[I].Usage.OutputTokens * 4 +
          ADeltas[I].Usage.InputTokens);
      end
      else if FSession <> nil then
        UsageAccumulate(FUsageTotals, Default(TTokenUsage), False);
    end;
  After := FUsageTotals;
  Delta := UsageDelta(After, Before);
  { A05：每轮增量落 session 事件（未知 usage 也显式 unknown=true）。 }
  if (FSession <> nil) and ((Delta.Turns > 0) or Delta.Unknown) then
    FSession.AppendEvent(MakeEvent(FSession.NextId('ev'),
      FormatDateTime('%Y-%m-%dT%H:%M:%S', DateTimeNow), 'runtime',
      EK_USAGE_UPDATED, TOwnedJson(UsageLedgerToJson(Delta))));
end;

function TRuntimeBudget.UsageTotals: TUsageLedger;
begin
  Result := FUsageTotals;
end;

procedure TRuntimeBudget.SetUsageProviderName(const AName: string);
begin
  FUsageProvider := UsageProviderOf(AName);
end;

procedure TRuntimeBudget.AppendBudgetSnapshot;
var
  B: IJsonBuilder;
begin
  if FSession = nil then
    Exit;
  if (FSession.Budget.TokensLimit <= 0) and
    (FSession.Budget.ToolsLimit <= 0) then
    Exit;
  B := JsonBuilder(96);
  B.BeginObject;
  B.Key('tokens_used'); B.Int(FSession.Budget.TokensUsed);
  B.Key('tools_used'); B.Int(FSession.Budget.ToolsUsed);
  B.Key('tokens_remaining'); B.Int(FSession.BudgetRemainingTokens);
  B.Key('tools_remaining'); B.Int(FSession.BudgetRemainingTools);
  B.EndObject;
  FSession.AppendEvent(MakeEvent(FSession.NextId('ev'),
    FormatDateTime('%Y-%m-%dT%H:%M:%S', DateTimeNow), 'runtime',
    EK_BUDGET_UPDATED, TOwnedJson(B.ToString)));
end;

function TRuntimeBudget.Deduct(ATokens, ATools: Int64): Boolean;
var
  B: IJsonBuilder;
  Remaining: Int64;
begin
  Result := False;
  if FSession = nil then
    raise ECore.Create('Deduct requires BindSession first');
  try
    FSession.BudgetDeduct(ATokens, ATools);
  except
    on E: EBudgetExhausted do
    begin
      FBudgetHit := True;
      AppendBudgetSnapshot;
      Result := True;
      Exit;
    end;
  end;
  AppendBudgetSnapshot;
  if (FBudgetWarnThreshold > 0) and (not FBudgetWarned) then
  begin
    Remaining := FSession.BudgetRemainingTokens;
    if Remaining <= FBudgetWarnThreshold then
    begin
      FBudgetWarned := True;
      B := JsonBuilder(64);
      B.BeginObject;
      B.Key('remaining'); B.Int(Remaining);
      B.Key('threshold'); B.Int(FBudgetWarnThreshold);
      B.EndObject;
      FSession.AppendEvent(MakeEvent(FSession.NextId('ev'), FormatDateTime('%Y-%m-%dT%H:%M:%S', DateTimeNow), 'runtime',
        EK_BUDGET_WARNING, TOwnedJson(B.ToString)));
    end;
  end;
end;

procedure TRuntimeBudget.ResetTurn;
begin
  FBudgetHit := False;
  FBudgetWarned := False;
end;

function TRuntimeBudget.IsExhausted: Boolean;
begin
  if FSession = nil then
    Result := FBudgetHit
  else
    Result := FBudgetHit or FSession.BudgetIsExhausted;
end;

end.
