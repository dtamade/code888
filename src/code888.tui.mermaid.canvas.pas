unit code888.tui.mermaid.canvas;

{**
 * K4.1 mermaid canvas 簇——掩码盒绘画布（mask + 覆盖字）+ 线段/行产出。
 * 逐字搬移自 code888.tui.mermaid，零逻辑改动。
 *}

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.base,
  nextpas.core.text.width,
  code888.version,
  code888.tui.mermaid.model;

type
  { 盒绘画布：每 cell 一字节线掩码 + 覆盖文本。
    bit0=上连 bit1=下连 bit2=左连 bit3=右连。 }
  TCanvas = record
    W, H: Integer;
    Mask: array of Byte;
    Cells: array of string;
  end;

const
  { 掩码 → 盒绘字型（索引 = bits；锚 grok mask_char 实线子集） }
  kBoxMaskChar: array[0..15] of string = (
    ' ',        { 0 }
    '│',        { U }
    '│',        { D }
    '│',        { U|D }
    '─',        { L }
    '┘',        { U|L }
    '┐',        { D|L }
    '┤',        { U|D|L }
    '─',        { R }
    '└',        { U|R }
    '┌',        { D|R }
    '├',        { U|D|R }
    '─',        { L|R }
    '┴',        { U|L|R }
    '┬',        { D|L|R }
    '┼');       { U|D|L|R }

const
  kbU = CODE888_TUI_MERMAID_BIT_U; kbD = CODE888_TUI_MERMAID_BIT_D; kbL = CODE888_TUI_MERMAID_BIT_L; kbR = CODE888_TUI_MERMAID_BIT_R;

procedure CvInit(var C: TCanvas; AW, AH: Integer);
function CvIdx(const C: TCanvas; AX, AY: Integer): Integer; inline;
procedure CvSet(var C: TCanvas; AX, AY: Integer; const AText: string);
procedure CvBits(var C: TCanvas; AX, AY: Integer; ABits: Byte);
procedure CvLineH(var C: TCanvas; AY, AX0, AX1: Integer);
procedure CvLineV(var C: TCanvas; AX, AY0, AY1: Integer);
function InNodeBox(const G: TMermaidGraph; AX, AY: Integer): Boolean;
procedure CvLineHSkipBoxes(var C: TCanvas; const G: TMermaidGraph;
  AY, AX0, AX1: Integer);
procedure CvLineVSkipBoxes(var C: TCanvas; const G: TMermaidGraph;
  AX, AY0, AY1: Integer);
function CvToLines(var C: TCanvas): TMermaidRows;

implementation

uses
  nextpas.core.text.conv;

{ ── Canvas 掩码盒绘（锚 grok Canvas：位掩码 + 覆盖字符） ───────────── }

procedure CvInit(var C: TCanvas; AW, AH: Integer);
begin
  C.W := AW;
  C.H := AH;
  SetLength(C.Mask, AW * AH);
  SetLength(C.Cells, AW * AH);
end;

function CvIdx(const C: TCanvas; AX, AY: Integer): Integer; inline;
begin
  Result := AY * C.W + AX;
end;

procedure CvSet(var C: TCanvas; AX, AY: Integer; const AText: string);
var
  LRemain: SizeUInt;
  LTxt: string;
begin
  if (AX < 0) or (AX >= C.W) or (AY < 0) or (AY >= C.H) then
    Exit;
  if AText = '' then
    Exit;
  { 文本按显示宽适配画布剩余列，防越界破坏邻 cell }
  LRemain := SizeUInt(C.W - AX);
  LTxt := AText;
  if StringDisplayWidth(LTxt) > LRemain then
    LTxt := TruncateToWidth(LTxt, LRemain);
  if LTxt = '' then
    Exit;
  C.Cells[CvIdx(C, AX, AY)] := LTxt;
end;

procedure CvBits(var C: TCanvas; AX, AY: Integer; ABits: Byte);
begin
  if (AX < 0) or (AX >= C.W) or (AY < 0) or (AY >= C.H) then
    Exit;
  C.Mask[CvIdx(C, AX, AY)] := C.Mask[CvIdx(C, AX, AY)] or ABits;
end;



{ 水平线段 [x0,x1] 含端点（掩码 L/R；反向自动交换——线无方向） }
procedure CvLineH(var C: TCanvas; AY, AX0, AX1: Integer);
var
  X, LX0, LX1: Integer;
begin
  if AX0 <= AX1 then
  begin
    LX0 := AX0;
    LX1 := AX1;
  end
  else
  begin
    LX0 := AX1;
    LX1 := AX0;
  end;
  for X := LX0 to LX1 do
  begin
    CvBits(C, X, AY, kbL or kbR);
  end;
end;

{ 垂直线段 [y0,y1] 含端点（掩码 U/D；反向自动交换——线无方向） }
procedure CvLineV(var C: TCanvas; AX, AY0, AY1: Integer);
var
  Y, LY0, LY1: Integer;
begin
  if AY0 <= AY1 then
  begin
    LY0 := AY0;
    LY1 := AY1;
  end
  else
  begin
    LY0 := AY1;
    LY1 := AY0;
  end;
  for Y := LY0 to LY1 do
  begin
    CvBits(C, AX, Y, kbU or kbD);
  end;
end;

{ AX,AY 是否落在任一节点盒（含框线）内——反向边绕行段不得画穿
  兄弟盒（盒先画、边后画，盒内空格格会被掩码 ─ 覆盖成 │─D─│） }
function InNodeBox(const G: TMermaidGraph; AX, AY: Integer): Boolean;
var
  I: Integer;
begin
  for I := 0 to System.Length(G.Nodes) - 1 do
    if (AX >= G.Nodes[I].X) and (AX <= G.Nodes[I].X + G.Nodes[I].W - 1) and
       (AY >= G.Nodes[I].Y) and (AY <= G.Nodes[I].Y + G.Nodes[I].H - 1) then
      Exit(True);
  Result := False;
end;

{ 水平线段逐格画，节点盒内格跳过（反向边母线水平段专用） }
procedure CvLineHSkipBoxes(var C: TCanvas; const G: TMermaidGraph;
  AY, AX0, AX1: Integer);
var
  X, LX0, LX1: Integer;
begin
  if AX0 <= AX1 then
  begin
    LX0 := AX0;
    LX1 := AX1;
  end
  else
  begin
    LX0 := AX1;
    LX1 := AX0;
  end;
  for X := LX0 to LX1 do
    if not InNodeBox(G, X, AY) then
      CvBits(C, X, AY, kbL or kbR);
end;

{ 垂直线段逐格画，节点盒内格跳过（反向边母线垂直段专用） }
procedure CvLineVSkipBoxes(var C: TCanvas; const G: TMermaidGraph;
  AX, AY0, AY1: Integer);
var
  Y, LY0, LY1: Integer;
begin
  if AY0 <= AY1 then
  begin
    LY0 := AY0;
    LY1 := AY1;
  end
  else
  begin
    LY0 := AY1;
    LY1 := AY0;
  end;
  for Y := LY0 to LY1 do
    if not InNodeBox(G, AX, Y) then
      CvBits(C, AX, Y, kbU or kbD);
end;

{ 画布 → 行数组（每 cell 输出其文本或线字型；文本按显示宽占多个 cell） }
function CvToLines(var C: TCanvas): TMermaidRows;
var
  LY, LX, LSkip: Integer;
  LMask: Byte;
  LCellText: string;
begin
  Result := nil;
  SetLength(Result, C.H);
  for LY := 0 to C.H - 1 do
  begin
    Result[LY] := '';
    LX := 0;
    while LX < C.W do
    begin
      LCellText := C.Cells[CvIdx(C, LX, LY)];
      LMask := C.Mask[CvIdx(C, LX, LY)];
      if LCellText <> '' then
      begin
        Result[LY] := Result[LY] + LCellText;
        LSkip := Integer(StringDisplayWidth(LCellText));
        if LSkip < 1 then
          LSkip := 1;
        Inc(LX, LSkip);
      end
      else
      begin
        Result[LY] := Result[LY] + kBoxMaskChar[LMask];
        Inc(LX);
      end;
    end;
  end;
end;

{ ── 标签 wrap（按显示宽；锚 grok wrap_label/MAX_LABEL） ────────────── }

end.
