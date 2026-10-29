unit code888.tui.tree.nav;

{**
 * 请求树全局圈导航纯逻辑（D3：钟面分桶 + 参数钟面格 + 最近命中）。
 * 从 code888.tui.tree 拆分：零树依赖，仅读根数与终态序列。
 *}

{$mode objfpc}{$H+}

interface

uses
  code888.tui.scrollback.types;

const
  kNavMaxTicks = 12;
  kNavRadiusX = 4;
  kNavRadiusY = 2;
  kNavWidth = 9;
  kNavHeight = 5;

type
  TNavTick = record
    FirstPos, LastPos: Integer;
    State: TReqSpanState;
  end;
  TNavTickArray = array of TNavTick;

function BuildNavTicks(ARootCount: Integer;
  const AStates: array of TReqSpanState): TNavTickArray;
{ 复用版：把 tick 表写进调用方缓冲（容量不变时同长 SetLength 是 no-op，
  稳态每帧零分配）；返回有效 tick 数。AStates 按根位直取。 }
function BuildNavTicksInto(ARootCount: Integer;
  const AStates: array of TReqSpanState; var ATicks: TNavTickArray): Integer;
{ 复用版（根位 → 节点映射）：AStates 按节点下标，ARootIndex 把根位映射到
  节点（会话环终态缓存按节点数分配的形状）；省掉每帧中间状态数组。 }
function BuildNavTicksMappedInto(ARootCount: Integer;
  const AStates: array of TReqSpanState; const ARootIndex: array of Integer;
  var ATicks: TNavTickArray): Integer;
function NavTickCell(ATick, ACount: Integer; out ADX, ADY: Integer): Boolean;
function NavTickAt(ADX, ADY, ACount: Integer): Integer;

implementation

{ 钟面分桶（1:1 直映；超限 ceil 均匀分桶，桶态最重者胜）。
  根位状态取值：ARootIndex 非空（长度 > 根位）时按映射取节点态，
  否则按根位直取。 }
function NavMappedState(const AStates: array of TReqSpanState;
  const ARootIndex: array of Integer; APos: Integer): TReqSpanState;
var
  LNode: Integer;
begin
  Result := rsDone;
  if System.Length(ARootIndex) > APos then
  begin
    LNode := ARootIndex[APos];
    if (LNode >= 0) and (LNode < System.Length(AStates)) then
      Result := AStates[LNode];
  end
  else if (APos >= 0) and (APos < System.Length(AStates)) then
    Result := AStates[APos];
end;

function BuildNavTicksMappedInto(ARootCount: Integer;
  const AStates: array of TReqSpanState; const ARootIndex: array of Integer;
  var ATicks: TNavTickArray): Integer;
var
  I, J, N, LSize, LFirst, LLast: Integer;
  LState, LRootState: TReqSpanState;
begin
  Result := 0;
  if ARootCount <= 0 then
  begin
    if System.Length(ATicks) <> 0 then
      System.SetLength(ATicks, 0);
    Exit;
  end;
  if ARootCount <= kNavMaxTicks then
    N := ARootCount
  else
  begin
    LSize := (ARootCount + kNavMaxTicks - 1) div kNavMaxTicks;
    N := (ARootCount + LSize - 1) div LSize;
  end;
  if System.Length(ATicks) <> N then
    System.SetLength(ATicks, N);
  for I := 0 to N - 1 do
  begin
    if ARootCount <= kNavMaxTicks then
    begin
      LFirst := I;
      LLast := I;
    end
    else
    begin
      LFirst := I * LSize;
      LLast := LFirst + LSize - 1;
      if LLast >= ARootCount then
        LLast := ARootCount - 1;
    end;
    LState := rsDone;
    for J := LFirst to LLast do
    begin
      LRootState := NavMappedState(AStates, ARootIndex, J);
      if LRootState = rsFailed then
        LState := rsFailed
      else if (LRootState = rsActive) and (LState <> rsFailed) then
        LState := rsActive;
    end;
    ATicks[I].FirstPos := LFirst;
    ATicks[I].LastPos := LLast;
    ATicks[I].State := LState;
  end;
  Result := N;
end;

function BuildNavTicksInto(ARootCount: Integer;
  const AStates: array of TReqSpanState; var ATicks: TNavTickArray): Integer;
var
  LNoMap: array of Integer;
begin
  LNoMap := nil;
  Result := BuildNavTicksMappedInto(ARootCount, AStates, LNoMap, ATicks);
end;

function BuildNavTicks(ARootCount: Integer;
  const AStates: array of TReqSpanState): TNavTickArray;
begin
  BuildNavTicksInto(ARootCount, AStates, Result);
end;

{ 参数钟面格（-90° 起顺时针；Rx=4/Ry=2） }
function NavTickCell(ATick, ACount: Integer; out ADX, ADY: Integer): Boolean;
var
  LAng: Extended;
begin
  Result := False;
  ADX := 0;
  ADY := 0;
  if (ACount <= 0) or (ATick < 0) or (ATick >= ACount) then
    Exit;
  LAng := -Pi / 2 + ATick * Pi / 6;
  ADX := Round(kNavRadiusX * Cos(LAng));
  ADY := Round(kNavRadiusY * Sin(LAng));
  Result := True;
end;

{ 最近命中：精确格优先，否则最近（平方 ≤2），否则 -1 }
function NavTickAt(ADX, ADY, ACount: Integer): Integer;
var
  I, LDX, LDY, LD2, LBest: Integer;
begin
  Result := -1;
  if ACount <= 0 then
    Exit;
  LBest := MaxInt;
  for I := 0 to ACount - 1 do
  begin
    if not NavTickCell(I, ACount, LDX, LDY) then
      Continue;
    if (LDX = ADX) and (LDY = ADY) then
      Exit(I);
    LD2 := (LDX - ADX) * (LDX - ADX) + (LDY - ADY) * (LDY - ADY);
    if LD2 < LBest then
    begin
      LBest := LD2;
      Result := I;
    end;
  end;
  if LBest > 2 then
    Result := -1;
end;

end.
