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
  code888.session;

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
  public
    constructor Create;
    procedure BindSession(ASession: TSession);
    procedure SetBudgetLimits(ATokensLimit, AToolsLimit: Int64);
    procedure SetBudgetWarnThreshold(AThreshold: Int64);
    procedure SetMaxToolRounds(AMax: Integer);
    procedure SetCompactionBudget(AMax: Integer);
    function CompactionBudget: Integer;
    procedure DecCompactionBudget;
    procedure SetDoomLoopThreshold(AThreshold: Integer);
    { 零拷贝：ADeltas const 数组引用，不复制 deltas }
    function WeightedTokens(const ADeltas: array of TStreamDelta): Int64;
    { 扣减并处理 hit/warn 事件；返回 True=命中耗尽 }
    function Deduct(ATokens, ATools: Int64): Boolean;
    procedure ResetTurn;
    function IsExhausted: Boolean;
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
begin
  inherited Create;
  FMaxToolRounds := 10;
  FCompactionBudget := 1;
  FBudgetHit := False;
  FBudgetWarnThreshold := 0;
  FBudgetWarned := False;
  FDoomLoopThreshold := 0;
  FDoomCount := 0;
  FDoomLastKey := '';
end;

procedure TRuntimeBudget.BindSession(ASession: TSession);
begin
  FSession := ASession;
end;

procedure TRuntimeBudget.SetBudgetLimits(ATokensLimit, AToolsLimit: Int64);
begin
  if FSession = nil then
    raise ECore.Create('SetBudgetLimits requires BindSession first');
  FSession.InitBudget(ATokensLimit, AToolsLimit);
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
begin
  Result := 0;
  for I := 0 to High(ADeltas) do
    if (ADeltas[I].Kind = sdkMessageEnd) and ADeltas[I].HasUsage then
      Inc(Result, ADeltas[I].Usage.OutputTokens * 4 + ADeltas[I].Usage.InputTokens);
end;

function TRuntimeBudget.Deduct(ATokens, ATools: Int64): Boolean;
var
  B: IJsonBuilder;
  Remaining: Int64;
begin
  Result := False;
  if FSession = nil then
    Exit;
  try
    FSession.BudgetDeduct(ATokens, ATools);
  except
    on E: EBudgetExhausted do
    begin
      FBudgetHit := True;
      Result := True;
      Exit;
    end;
  end;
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
