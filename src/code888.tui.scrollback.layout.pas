unit code888.tui.scrollback.layout;

{**
 * Scrollback 布局门面（物理拆分 §2）：wrap/行前缀/总数 + 增量维护
 * 单一职责：宽度度量与定位；无 mermaid/折叠/选区耦合。
 * 性能：K114 前缀二分 O(log n)，增量 ShiftOffsets O(n-offset) 复用。
 *}

{$mode objfpc}{$H+}
{$modeswitch advancedrecords}

interface

uses
  code888.tui.scrollback.types,
  nextpas.core.tui.ansi.parse;

type
  TBlockRowOffsets = array of Int64;

  TScrollbackLayout = record
  private
    FWrapWidth: Integer;
    FTotalRows: Int64;
    FBlockRowOffsets: TBlockRowOffsets;
  public
    procedure Init(AWrapWidth: Integer);
    procedure RecomputeBlockRow(var ABlocks: array of TScrollbackBlock; AIndex: Integer);
    procedure RecomputeAll(var ABlocks: array of TScrollbackBlock);
    function FindBlockForRow(AViewRow0: Int64; const ABlocks: array of TScrollbackBlock; out ABlock, AWithinRow: Integer): Boolean;
    function BlockStartRow(ABlockIndex: Integer; ATotalRows: Int64; ABlockCount: Integer): Int64;
    procedure IncTotal(AAdded: Int64);
    procedure ShiftOffsets(ALBlock: Integer; const ABlocks: array of TScrollbackBlock);
    property WrapWidth: Integer read FWrapWidth write FWrapWidth;
    property TotalRows: Int64 read FTotalRows;
    property BlockRowOffsets: TBlockRowOffsets read FBlockRowOffsets;
  end;

function WrappedRowCount(const ALine: TAnsiLine; AWidth: Integer;
  ANoWrap: Boolean): Integer;
function SliceByWidth(const AStr: PAnsiChar; ALen: Integer;
  AStart: Integer; AWidth: Integer): Integer;
function NoWrapAt(const ABlock: TScrollbackBlock; ALine: Integer): Boolean;

implementation

uses
  nextpas.core.text.grapheme,
  nextpas.core.text.width,
  code888.version;

const
  kDefaultWrapWidth = CODE888_SCROLL_WRAP_DEFAULT;

function NoWrapAt(const ABlock: TScrollbackBlock; ALine: Integer): Boolean;
begin
  Result := (ALine >= 0) and (ALine < System.Length(ABlock.LineHints)) and
    (ABlock.LineHints[ALine] = blhNoWrap);
end;

function SliceByWidth(const AStr: PAnsiChar; ALen: Integer;
  AStart: Integer; AWidth: Integer): Integer;
var
  LCol, LI: Integer;
  LGR: TGraphemeResult;
begin
  Result := 0;
  if AStart >= ALen then
    Exit;
  LCol := 0;
  LI := AStart;
  while LI < ALen do
  begin
    LGR := GraphemeNext(PByte(AStr) + LI, ALen - LI);
    if (LGR.ByteLen <= 0) or (LGR.ByteLen > ALen - LI) then
    begin
      Inc(LI);
      Continue;
    end;
    if (LCol > 0) and (LCol + LGR.Width > AWidth) then
      Break;
    Inc(LCol, LGR.Width);
    Inc(LI, LGR.ByteLen);
    Result := LI - AStart;
  end;
end;

function WrappedRowCount(const ALine: TAnsiLine; AWidth: Integer;
  ANoWrap: Boolean): Integer;
var
  LPos, LLen, LSeg: Integer;
begin
  Result := 0;
  if ANoWrap then
    Exit(1);
  if AWidth <= 0 then
    AWidth := kDefaultWrapWidth;
  LLen := System.Length(ALine.Chars);
  if LLen = 0 then
    Exit(1);
  LPos := 0;
  while LPos < LLen do
  begin
    LSeg := SliceByWidth(PAnsiChar(ALine.Chars), LLen, LPos, AWidth);
    if LSeg <= 0 then
      LSeg := 1;
    Inc(Result);
    Inc(LPos, LSeg);
  end;
end;

procedure TScrollbackLayout.Init(AWrapWidth: Integer);
begin
  FWrapWidth := AWrapWidth;
  FTotalRows := 0;
  System.SetLength(FBlockRowOffsets, 1);
  FBlockRowOffsets[0] := 0;
end;

procedure TScrollbackLayout.RecomputeBlockRow(var ABlocks: array of TScrollbackBlock; AIndex: Integer);
var
  I, LAcc: Integer;
begin
  System.SetLength(ABlocks[AIndex].RowOffsets,
    System.Length(ABlocks[AIndex].Lines) + 1);
  LAcc := 0;
  ABlocks[AIndex].RowOffsets[0] := 0;
  for I := 0 to System.Length(ABlocks[AIndex].Lines) - 1 do
  begin
    Inc(LAcc, WrappedRowCount(ABlocks[AIndex].Lines[I], FWrapWidth,
      NoWrapAt(ABlocks[AIndex], I)));
    ABlocks[AIndex].RowOffsets[I + 1] := LAcc;
  end;
  ABlocks[AIndex].RowCount := LAcc;
end;

procedure TScrollbackLayout.RecomputeAll(var ABlocks: array of TScrollbackBlock);
var
  I: Integer;
begin
  FTotalRows := 0;
  for I := 0 to System.Length(ABlocks) - 1 do
  begin
    RecomputeBlockRow(ABlocks, I);
    Inc(FTotalRows, ABlocks[I].RowCount);
  end;
  System.SetLength(FBlockRowOffsets, System.Length(ABlocks) + 1);
  FBlockRowOffsets[0] := 0;
  for I := 0 to System.Length(ABlocks) - 1 do
    FBlockRowOffsets[I + 1] := FBlockRowOffsets[I] + ABlocks[I].RowCount;
end;

function TScrollbackLayout.FindBlockForRow(AViewRow0: Int64;
  const ABlocks: array of TScrollbackBlock; out ABlock, AWithinRow: Integer): Boolean;
var
  LLo, LHi, LMid: Integer;
begin
  Result := False;
  if System.Length(ABlocks) = 0 then
    Exit;
  if AViewRow0 < 0 then
  begin
    ABlock := 0;
    AWithinRow := 0;
    Result := True;
    Exit;
  end;
  if AViewRow0 >= FTotalRows then
  begin
    ABlock := System.Length(ABlocks) - 1;
    AWithinRow := ABlocks[ABlock].RowCount;
    Result := True;
    Exit;
  end;
  LLo := 0;
  LHi := System.Length(ABlocks) - 1;
  while LLo <= LHi do
  begin
    LMid := (LLo + LHi) div 2;
    if FBlockRowOffsets[LMid] <= AViewRow0 then
    begin
      if (LMid = System.Length(ABlocks) - 1) or (FBlockRowOffsets[LMid + 1] > AViewRow0) then
      begin
        ABlock := LMid;
        AWithinRow := Integer(AViewRow0 - FBlockRowOffsets[LMid]);
        Result := True;
        Exit;
      end;
      LLo := LMid + 1;
    end else
      LHi := LMid - 1;
  end;
end;

function TScrollbackLayout.BlockStartRow(ABlockIndex: Integer; ATotalRows: Int64; ABlockCount: Integer): Int64;
begin
  if ABlockIndex <= 0 then
    Exit(0);
  if ABlockIndex >= ABlockCount then
    Exit(ATotalRows);
  if (ABlockIndex >= 0) and (ABlockIndex < System.Length(FBlockRowOffsets)) then
    Result := FBlockRowOffsets[ABlockIndex]
  else
    Result := ATotalRows;
end;

procedure TScrollbackLayout.IncTotal(AAdded: Int64);
begin
  Inc(FTotalRows, AAdded);
end;

procedure TScrollbackLayout.ShiftOffsets(ALBlock: Integer; const ABlocks: array of TScrollbackBlock);
var
  I: Integer;
begin
  if System.Length(FBlockRowOffsets) <> System.Length(ABlocks) + 1 then
    System.SetLength(FBlockRowOffsets, System.Length(ABlocks) + 1);
  for I := ALBlock + 1 to System.Length(ABlocks) do
    FBlockRowOffsets[I] := FBlockRowOffsets[I - 1] + ABlocks[I - 1].RowCount;
end;

end.
