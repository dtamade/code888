unit code888.tui.scrollback.layout;

{**
 * Scrollback 布局门面（物理拆分 §2）：wrap/行前缀/总数 + 增量维护
 * 单一职责：宽度度量与定位；无 mermaid/折叠/选区语义耦合。
 * R27：宽度步进唯一来源 code888.tui.selection.RowDisplayStep
 *（tab=CODE888_TUI_TAB_WIDTH 列；wrap 切片与渲染同口径）。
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

{ R-B29：thinking 预览首行带 '··· ' 前缀（4 显示列）。行数计数与
  viewport 切片必须同源扣减首段宽度，否则首行末尾 4 字符被前缀挤出
  可见区、续行又从 +4 处开始（真 LLM 实测丢字）。 }
function ScrollbackFirstPrefixW(const ABlock: TScrollbackBlock): Integer;
function WrappedRowCount(const ALine: TAnsiLine; AWidth: Integer;
  ANoWrap: Boolean; AFirstPrefixW: Integer = 0): Integer;
function SliceByWidth(const AStr: PAnsiChar; ALen: Integer;
  AStart: Integer; AWidth: Integer; var AColBase: Integer): Integer;
function NoWrapAt(const ABlock: TScrollbackBlock; ALine: Integer): Boolean;
{ U5 渲染抽象收敛：高度期望 O(1) 契约 + 部分可见裁剪（只新增，不改旧语义）。 }
function ScrollbackDesiredHeight(AContentRows, AChromeRows: Integer;
  AWidth: Integer): Integer;
procedure ScrollbackClipRange(ATotal, AViewH: Integer; AFirst: Int64;
  out VFirst, VCount: Integer);

implementation

uses
  code888.version,
  code888.tui.selection;

const
  kDefaultWrapWidth = CODE888_SCROLL_WRAP_DEFAULT;

function NoWrapAt(const ABlock: TScrollbackBlock; ALine: Integer): Boolean;
begin
  Result := (ALine >= 0) and (ALine < System.Length(ABlock.LineHints)) and
    (ABlock.LineHints[ALine] = blhNoWrap);
end;

{ U5 高度期望 O(1)：内容行取 wrap 代际缓存行数，装饰行覆盖 accent 列 +
  padding + vpad 组装，不扫行；宽仅契约对齐，非法回退约定值且不影响高度。 }
function ScrollbackDesiredHeight(AContentRows, AChromeRows: Integer;
  AWidth: Integer): Integer;
var
  LContent, LChrome: Integer;
begin
  if AWidth <= 0 then
    AWidth := kDefaultWrapWidth; { 非法宽回退约定值；高度与宽无关，取值仅防契约空洞 }
  LContent := AContentRows;
  if LContent < 0 then
    LContent := 0;
  LChrome := AChromeRows;
  if LChrome < 0 then
    LChrome := 0;
  Result := LContent + LChrome;
end;

{ U5 部分可见裁剪：视口区间与 [0, ATotal) 求交；零/负视口或完全越界回空。 }
procedure ScrollbackClipRange(ATotal, AViewH: Integer; AFirst: Int64;
  out VFirst, VCount: Integer);
var
  LLo, LHi: Int64;
begin
  VFirst := 0;
  VCount := 0;
  if (ATotal <= 0) or (AViewH <= 0) then
    Exit;
  if AFirst >= Int64(ATotal) then
    Exit;
  LLo := AFirst;
  if LLo < 0 then
    LLo := 0;
  LHi := AFirst + Int64(AViewH);
  if LHi > Int64(ATotal) then
    LHi := Int64(ATotal);
  if LHi <= LLo then
    Exit;
  VFirst := Integer(LLo);
  VCount := Integer(LHi - LLo);
end;

function SliceByWidth(const AStr: PAnsiChar; ALen: Integer;
  AStart: Integer; AWidth: Integer; var AColBase: Integer): Integer;
var
  LCol, LI, LStepB, LStepW: Integer;
begin
  Result := 0;
  if AStart >= ALen then
    Exit;
  LCol := 0;
  LI := AStart;
  while LI < ALen do
  begin
    { R27：与渲染/选区投影同一步进（tab=4 列）——此前裸 GraphemeNext
      把 #9 按控制符 0 宽算，wrap 与渲染列口径不一致。 }
    if not RowDisplayStep(AStr, ALen, LI, LCol, LStepB, LStepW) then
    begin
      Inc(LI);
      Continue;
    end;
    if (LCol > 0) and (LCol + LStepW > AWidth) then
      Break;
    Inc(LCol, LStepW);
    Inc(LI, LStepB);
    Result := LI - AStart;
  end;
  AColBase := LCol;
end;

function ScrollbackFirstPrefixW(const ABlock: TScrollbackBlock): Integer;
begin
  if (ABlock.Kind = sbAgent) and ABlock.IsThink then
    Result := 4
  else
    Result := 0;
end;

function WrappedRowCount(const ALine: TAnsiLine; AWidth: Integer;
  ANoWrap: Boolean; AFirstPrefixW: Integer): Integer;
var
  LPos, LLen, LSeg, LColBase, LSegW: Integer;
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
  LColBase := 0;
  while LPos < LLen do
  begin
    LSegW := AWidth;
    if (LPos = 0) and (AFirstPrefixW > 0) then
    begin
      LSegW := AWidth - AFirstPrefixW;
      if LSegW < 1 then
        LSegW := 1;
    end;
    LSeg := SliceByWidth(PAnsiChar(ALine.Chars), LLen, LPos, LSegW,
      LColBase);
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
  I, LAcc, LPrefixW: Integer;
begin
  System.SetLength(ABlocks[AIndex].RowOffsets,
    System.Length(ABlocks[AIndex].Lines) + 1);
  LAcc := 0;
  ABlocks[AIndex].RowOffsets[0] := 0;
  for I := 0 to System.Length(ABlocks[AIndex].Lines) - 1 do
  begin
    LPrefixW := 0;
    if I = 0 then
      LPrefixW := ScrollbackFirstPrefixW(ABlocks[AIndex]);
    Inc(LAcc, WrappedRowCount(ABlocks[AIndex].Lines[I], FWrapWidth,
      NoWrapAt(ABlocks[AIndex], I), LPrefixW));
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
