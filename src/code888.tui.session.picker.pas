unit code888.tui.session.picker;

{**
 * picker 分组纯函数（session 剥离）。
 * 日期→天数→相对分组均为纯整数换算；const 参数零拷贝，无资源持有。
 *}

{$mode objfpc}{$H+}

interface

type
  { picker 过滤后下标映射（指向元数组；与会话 FRecentFiltered 同构，
    值语义整体赋回）。 }
  TSessionPickerIndexArray = array of Integer;

{ 'YYYY-MM-DD' → civil 天数；坏串 → 0。 }
function TuiPickerDayNum(const ADatePart: string): Int64;
{ 相对 now 的日差分组：0=today / 1=yesterday / 2=this week / 3=older。 }
function TuiPickerGroupOf(const ANowIso, AUpdatedAt: string): Integer;
{ S26 picker 行命中判定（小写列匹配；空过滤全中；const 参数零拷贝）。 }
function TuiPickerRowMatches(const ALowerId, ALowerTitle, AFilterLower: string): Boolean;
{ S26 过滤映射纯构造（空过滤全量直填；非空按小写列命中；const 零拷贝，
  无资源持有；调用方整体赋回并钳制选中）。 }
function TuiPickerFilteredIndices(const ALowerIds, ALowerTitles: array of string;
  const AFilterLower: string): TSessionPickerIndexArray;

implementation

function TuiPickerDayNum(const ADatePart: string): Int64;
var
  Y, M, D, Era, Yoe, DoY, DoE: Int64;

  function NumAt(AFrom, ALen: Integer): Int64;
  var
    I: Integer;
  begin
    Result := 0;
    for I := AFrom to AFrom + ALen - 1 do
    begin
      if (I > Length(ADatePart)) or (ADatePart[I] < '0') or
        (ADatePart[I] > '9') then
        Exit(-1);
      Result := Result * 10 + (Ord(ADatePart[I]) - Ord('0'));
    end;
  end;

begin
  Result := 0;
  if Length(ADatePart) < 10 then
    Exit;
  Y := NumAt(1, 4);
  M := NumAt(6, 2);
  D := NumAt(9, 2);
  if (Y < 1) or (M < 1) or (M > 12) or (D < 1) or (D > 31) then
    Exit;
  if M <= 2 then
  begin
    Dec(Y);
    Inc(M, 12);
  end;
  Era := Y div 400;
  Yoe := Y - Era * 400;
  DoY := (153 * M + 2) div 5 + D - 1;
  DoE := Yoe * 365 + Yoe div 4 - Yoe div 100 + DoY;
  Result := Era * 146097 + DoE - 719468;
end;

function TuiPickerGroupOf(const ANowIso, AUpdatedAt: string): Integer;
var
  LDiff: Int64;
begin
  LDiff := TuiPickerDayNum(Copy(ANowIso, 1, 10)) -
    TuiPickerDayNum(Copy(AUpdatedAt, 1, 10));
  if TuiPickerDayNum(Copy(AUpdatedAt, 1, 10)) = 0 then
    Exit(3);
  if LDiff <= 0 then
    Result := 0
  else if LDiff = 1 then
    Result := 1
  else if LDiff <= 6 then
    Result := 2
  else
    Result := 3;
end;

function TuiPickerRowMatches(const ALowerId, ALowerTitle, AFilterLower: string): Boolean;
begin
  if AFilterLower = '' then
    Exit(True);
  if Pos(AFilterLower, ALowerId) > 0 then
    Exit(True);
  if (ALowerTitle <> '') and (Pos(AFilterLower, ALowerTitle) > 0) then
    Exit(True);
  Result := False;
end;

function TuiPickerFilteredIndices(const ALowerIds, ALowerTitles: array of string;
  const AFilterLower: string): TSessionPickerIndexArray;
var
  LI, LN: Integer;
begin
  Result := nil;
  if AFilterLower = '' then
  begin
    { 空过滤全量直填（单次分配）。 }
    System.SetLength(Result, System.Length(ALowerIds));
    for LI := 0 to System.Length(ALowerIds) - 1 do
      Result[LI] := LI;
    Exit;
  end;
  { 非空按小写列命中（确切长度两次遍历；会话列表小规模，零复用分配可接受）。 }
  LN := 0;
  for LI := 0 to System.Length(ALowerIds) - 1 do
    if TuiPickerRowMatches(ALowerIds[LI], ALowerTitles[LI], AFilterLower) then
      Inc(LN);
  System.SetLength(Result, LN);
  LN := 0;
  for LI := 0 to System.Length(ALowerIds) - 1 do
    if TuiPickerRowMatches(ALowerIds[LI], ALowerTitles[LI], AFilterLower) then
    begin
      Result[LN] := LI;
      Inc(LN);
    end;
end;

end.