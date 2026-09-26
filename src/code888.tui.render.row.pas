unit code888.tui.render.row;

{**
 * 行拼装与装饰（render 行域抽离）：token 分色 + 选区反色 + 列映射。
 * 稳态零分配：AColMap 行间复用、只扩不缩；视图切片直写无 Copy。
 *}

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.tui.buffer,
  nextpas.core.tui.style,
  nextpas.core.tui.color,
  nextpas.core.text.grapheme,
  code888.tui.scrollback.types,
  code888.tui.syntax;

{ 列映射复用池类型（具名动态数组：RenderRow 内可 SetLength 扩容，
  开放数组参数不允许）。 }
type
  TColMapArray = array of Integer;

{ 反色：交换前景/背景 }
function RenderRowInvertStyle(const A: TStyle): TStyle;

{ 单行写入：有 token 按 token 分色，无选区走 token 路径，有选区走反色覆盖。
  ALeftX = 主列左缘（左树在场时 = 32，无左树 = 0）：文本列 0 起画在 ALeftX，
  文本列算术仍以 0 为基准（AColMap/选区 run 不变）。 }
procedure RenderRow(ABuf: TBuffer; ARow: Integer;
  const AView: TScrollbackViewLine; const ABase: TStyle;
  const ASyntax: array of TColor; var AColMap: TColMapArray;
  ALeftX: Integer = 0);

implementation

function RenderRowInvertStyle(const A: TStyle): TStyle;
begin
  Result := A;
  Result.Fg := A.Bg;
  Result.Bg := A.Fg;
end;

procedure RenderRow(ABuf: TBuffer; ARow: Integer;
  const AView: TScrollbackViewLine; const ABase: TStyle;
  const ASyntax: array of TColor; var AColMap: TColMapArray;
  ALeftX: Integer);
var
  I, LCol, LColTo, LByteCur, LByteTo: Integer;
  LRun: TScrollbackSelRun;
  LTokI, LTokFrom, LTokTo: Integer;
  LStyle: TStyle;
  LEnd: Integer;
  LText: AnsiString;
  LLen, LPos, LWidth: Integer;
  LGR: TGraphemeResult;
  LTokByteFrom, LTokByteLen, LSegEndByte: Integer;
  function ByteToCol(AB: Integer): Integer; inline;
  begin
    if AB <= 0 then Exit(0);
    if AB >= LLen then Exit(LEnd);
    Result := AColMap[AB];
  end;
  function ColToByte(AC: Integer): Integer; inline;
  var
    Lo, Hi, Mid: Integer;
  begin
    if AC <= 0 then Exit(0);
    if AC >= LEnd then Exit(LLen);
    Lo := 0; Hi := LLen;
    while Lo < Hi do
    begin
      Mid := (Lo + Hi + 1) div 2;
      if AColMap[Mid] <= AC then Lo := Mid else Hi := Mid - 1;
    end;
    Result := Lo;
  end;
begin
  LText := AView.Text;
  LLen := System.Length(LText);
  if System.Length(AColMap) < LLen + 1 then
    SetLength(AColMap, LLen + 1);
  LPos := 0; LWidth := 0;
  if LLen >= 0 then AColMap[0] := 0;
  while LPos < LLen do
  begin
    LGR := GraphemeNext(PByte(LText) + LPos, LLen - LPos);
    if LGR.ByteLen <= 0 then LGR.ByteLen := 1;
    if LGR.Width < 0 then LGR.Width := 0;
    for I := 1 to LGR.ByteLen do
      if LPos + I <= LLen then
        AColMap[LPos + I] := LWidth + LGR.Width;
    Inc(LPos, LGR.ByteLen);
    Inc(LWidth, LGR.Width);
  end;
  LEnd := LWidth;
  if System.Length(AView.SelRuns) = 0 then
  begin
    LByteCur := 0;
    LTokI := 0;
    LCol := 0;
    while LCol < LEnd do
    begin
      while LTokI < System.Length(AView.Tokens) do
      begin
        LTokByteFrom := AView.Tokens[LTokI].ByteFrom;
        LTokByteLen := AView.Tokens[LTokI].ByteLen;
        if LTokByteFrom < 0 then LTokByteFrom := 0;
        if LTokByteFrom > LLen then LTokByteFrom := LLen;
        if LTokByteLen < 0 then LTokByteLen := 0;
        if LTokByteFrom + LTokByteLen > LLen then LTokByteLen := LLen - LTokByteFrom;
        LTokTo := ByteToCol(LTokByteFrom + LTokByteLen);
        if LTokTo > LCol then Break;
        Inc(LTokI);
      end;
      if LTokI >= System.Length(AView.Tokens) then
      begin
        if LByteCur < LLen then
          ABuf.SetStringP(ALeftX + LCol, ARow, PAnsiChar(@LText[LByteCur+1]), LLen - LByteCur, MaxInt, ABase);
        Break;
      end;
      LTokByteFrom := AView.Tokens[LTokI].ByteFrom;
      LTokByteLen := AView.Tokens[LTokI].ByteLen;
      if LTokByteFrom < 0 then LTokByteFrom := 0;
      if LTokByteFrom > LLen then LTokByteFrom := LLen;
      if LTokByteLen < 0 then LTokByteLen := 0;
      if LTokByteFrom + LTokByteLen > LLen then LTokByteLen := LLen - LTokByteFrom;
      LTokFrom := ByteToCol(LTokByteFrom);
      LTokTo := ByteToCol(LTokByteFrom + LTokByteLen);
      if LTokFrom >= LEnd then
      begin
        if LByteCur < LLen then
          ABuf.SetStringP(ALeftX + LCol, ARow, PAnsiChar(@LText[LByteCur+1]), LLen - LByteCur, MaxInt, ABase);
        Break;
      end;
      if LTokFrom > LCol then
      begin
        LByteTo := LTokByteFrom;
        if LByteTo > LByteCur then
          ABuf.SetStringP(ALeftX + LCol, ARow, PAnsiChar(@LText[LByteCur+1]), LByteTo - LByteCur, MaxInt, ABase);
        LCol := LTokFrom;
        LByteCur := LByteTo;
      end;
      if LTokTo > LEnd then LTokTo := LEnd;
      LSegEndByte := LTokByteFrom + LTokByteLen;
      if LSegEndByte > LLen then LSegEndByte := LLen;
      if LTokFrom < LCol then
      begin
        // 续段：已在 token 内，LByteCur 已对齐 LCol
        if LSegEndByte > LByteCur then
        begin
          if AView.Tokens[LTokI].Kind = tkText then LStyle := ABase
          else begin LStyle := ABase; if Ord(AView.Tokens[LTokI].Kind) < System.Length(ASyntax) then LStyle.Fg := ASyntax[Ord(AView.Tokens[LTokI].Kind)]; end;
          ABuf.SetStringP(ALeftX + LCol, ARow, PAnsiChar(@LText[LByteCur+1]), LSegEndByte - LByteCur, MaxInt, LStyle);
        end;
        LCol := LTokTo;
        LByteCur := LSegEndByte;
      end
      else
      begin
        if LSegEndByte > LByteCur then
        begin
          if AView.Tokens[LTokI].Kind = tkText then LStyle := ABase
          else begin LStyle := ABase; if Ord(AView.Tokens[LTokI].Kind) < System.Length(ASyntax) then LStyle.Fg := ASyntax[Ord(AView.Tokens[LTokI].Kind)]; end;
          ABuf.SetStringP(ALeftX + LCol, ARow, PAnsiChar(@LText[LByteCur+1]), LSegEndByte - LByteCur, MaxInt, LStyle);
        end;
        LCol := LTokTo;
        LByteCur := LSegEndByte;
      end;
      Inc(LTokI);
    end;
    Exit;
  end;
  LCol := 0;
  LByteCur := 0;
  for I := 0 to System.Length(AView.SelRuns) - 1 do
  begin
    LRun := AView.SelRuns[I];
    if LRun.ColFrom > LCol then
    begin
      LByteTo := ColToByte(LRun.ColFrom);
      if LByteTo > LByteCur then
        ABuf.SetStringP(ALeftX + LCol, ARow, PAnsiChar(@LText[LByteCur+1]), LByteTo - LByteCur, MaxInt, ABase);
      LCol := LRun.ColFrom;
      LByteCur := LByteTo;
      if LCol >= LEnd then Break;
    end;
    LColTo := LRun.ColTo;
    if LColTo > LEnd then LColTo := LEnd;
    LByteTo := ColToByte(LColTo);
    if LByteTo > LByteCur then
      ABuf.SetStringP(ALeftX + LCol, ARow, PAnsiChar(@LText[LByteCur+1]), LByteTo - LByteCur, MaxInt, RenderRowInvertStyle(ABase));
    LCol := LColTo;
    LByteCur := LByteTo;
    if LCol >= LEnd then Break;
  end;
  if LCol < LEnd then
    if LByteCur < LLen then
      ABuf.SetStringP(ALeftX + LCol, ARow, PAnsiChar(@LText[LByteCur+1]), LLen - LByteCur, MaxInt, ABase);
end;

end.
