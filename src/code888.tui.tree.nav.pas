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
function NavTickCell(ATick, ACount: Integer; out ADX, ADY: Integer): Boolean;
function NavTickAt(ADX, ADY, ACount: Integer): Integer;

implementation

{ 钟面分桶（1:1 直映；超限 ceil 均匀分桶，桶态最重者胜） }
function BuildNavTicks(ARootCount: Integer;
  const AStates: array of TReqSpanState): TNavTickArray;
var
  I, J, N, LSize, LFirst, LLast: Integer;
  LState: TReqSpanState;
begin
  Result := nil;
  if ARootCount <= 0 then
    Exit;
  if ARootCount <= kNavMaxTicks then
    N := ARootCount
  else
  begin
    LSize := (ARootCount + kNavMaxTicks - 1) div kNavMaxTicks;
    N := (ARootCount + LSize - 1) div LSize;
  end;
  System.SetLength(Result, N);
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
      if (J >= 0) and (J < System.Length(AStates)) then
        if AStates[J] = rsFailed then
          LState := rsFailed
        else if (AStates[J] = rsActive) and (LState <> rsFailed) then
          LState := rsActive;
    Result[I].FirstPos := LFirst;
    Result[I].LastPos := LLast;
    Result[I].State := LState;
  end;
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
