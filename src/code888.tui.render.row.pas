unit code888.tui.render.row;

{**
 * 行拼装与装饰（render 行域抽离）：token 分色 + 选区反色 + 列映射。
 * 稳态零分配：AColMap 行间复用、只扩不缩；视图切片直写无 Copy。
 * R27 tab 显示单源：宽度步进走 selection.RowDisplayStep（#9 = 1 字节 4 列）；
 * 含 tab 段按 CODE888_TUI_TAB_WIDTH 空格写 cell（无 tab 行零行为差异）。
 *}

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.tui.buffer,
  nextpas.core.tui.style,
  nextpas.core.tui.color,
  code888.version,
  code888.tui.selection,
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

const
  { tab 展开填充：显示宽 = CODE888_TUI_TAB_WIDTH 空格（与 version 常量同源）。 }
  kTabFill: array[1..CODE888_TUI_TAB_WIDTH] of AnsiChar = '    ';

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
  LStepB, LStepW: Integer;
  LHasTab: Boolean;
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
  { 写入 [AByteFrom, AByteTo) 段：无 tab 行单次直写（热路径零额外扫描）；
    含 tab 行段内按 #9 → CODE888_TUI_TAB_WIDTH 空格，列推进按 AColMap
    （宽字符 2 列由映射保证，与段起点列 ACol 一致）。 }
  procedure WriteSeg(AByteFrom, AByteTo, ACol: Integer; const AStyle: TStyle);
  var
    K, J, LColAt: Integer;
  begin
    if AByteTo <= AByteFrom then
      Exit;
    if not LHasTab then
    begin
      ABuf.SetStringP(ALeftX + ACol, ARow, PAnsiChar(@LText[AByteFrom+1]), AByteTo - AByteFrom, MaxInt, AStyle);
      Exit;
    end;
    K := AByteFrom;
    LColAt := ACol;
    while K < AByteTo do
      if LText[K + 1] = #9 then
      begin
        ABuf.SetStringP(ALeftX + LColAt, ARow, PAnsiChar(@kTabFill[1]), CODE888_TUI_TAB_WIDTH, MaxInt, AStyle);
        Inc(LColAt, CODE888_TUI_TAB_WIDTH);
        Inc(K);
      end
      else
      begin
        J := K + 1;
        while (J < AByteTo) and (LText[J + 1] <> #9) do
          Inc(J);
        ABuf.SetStringP(ALeftX + LColAt, ARow, PAnsiChar(@LText[K+1]), J - K, MaxInt, AStyle);
        Inc(LColAt, AColMap[J] - AColMap[K]);
        K := J;
      end;
  end;
begin
  LText := AView.Text;
  LLen := System.Length(LText);
  if System.Length(AColMap) < LLen + 1 then
    SetLength(AColMap, LLen + 1);
  LPos := 0; LWidth := 0;
  LHasTab := False;
  if LLen >= 0 then AColMap[0] := 0;
  while LPos < LLen do
  begin
    if not RowDisplayStep(PAnsiChar(LText), LLen, LPos, LStepB, LStepW) then
      Break;
    if LText[LPos + 1] = #9 then
      LHasTab := True;
    for I := 1 to LStepB do
      if LPos + I <= LLen then
        AColMap[LPos + I] := LWidth + LStepW;
    Inc(LPos, LStepB);
    Inc(LWidth, LStepW);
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
          WriteSeg(LByteCur, LLen, LCol, ABase);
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
          WriteSeg(LByteCur, LLen, LCol, ABase);
        Break;
      end;
      if LTokFrom > LCol then
      begin
        LByteTo := LTokByteFrom;
        if LByteTo > LByteCur then
          WriteSeg(LByteCur, LByteTo, LCol, ABase);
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
          WriteSeg(LByteCur, LSegEndByte, LCol, LStyle);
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
          WriteSeg(LByteCur, LSegEndByte, LCol, LStyle);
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
        WriteSeg(LByteCur, LByteTo, LCol, ABase);
      LCol := LRun.ColFrom;
      LByteCur := LByteTo;
      if LCol >= LEnd then Break;
    end;
    LColTo := LRun.ColTo;
    if LColTo > LEnd then LColTo := LEnd;
    LByteTo := ColToByte(LColTo);
    if LByteTo > LByteCur then
      WriteSeg(LByteCur, LByteTo, LCol, RenderRowInvertStyle(ABase));
    LCol := LColTo;
    LByteCur := LByteTo;
    if LCol >= LEnd then Break;
  end;
  if LCol < LEnd then
    if LByteCur < LLen then
      WriteSeg(LByteCur, LLen, LCol, ABase);
end;

end.
