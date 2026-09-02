unit code888.tui.scrollback.viewport;

{**
 * Scrollback 视口门面（物理拆分 §4）：虚拟化 + 折叠 + 选区投影
 * 单一职责：视口行生成（定位 O(块数)，渲染 O(视口行)），折叠为渲染层截断。
 * 零拷贝：切片入参，按需写入 out 数组；复用块行前缀与逻辑行基数。
 *}

{$mode objfpc}{$H+}
{$modeswitch advancedrecords}

interface

uses
  code888.tui.scrollback.types,
  code888.tui.scrollback.layout,
  code888.tui.selection;

type
  TScrollbackViewportFacade = record
  public
    class function Build(AViewRow0: Int64; AHeight: Integer;
      const ABlocks: array of TScrollbackBlock;
      const ALayout: TScrollbackLayout;
      const AFold: TScrollbackFoldOptions;
      out ALines: array of TScrollbackViewLine;
      const ASelection: TTextSelection): Integer; static;
  end;

function FoldLimitFor(const ABlock: TScrollbackBlock;
  const AFold: TScrollbackFoldOptions): Integer;
function HasDiffMarkers(const ABlock: TScrollbackBlock): Boolean;
procedure DecorateFirstSegment(const ABlock: TScrollbackBlock;
  var AView: TScrollbackViewLine);

implementation

uses
  nextpas.core.text.conv,
  nextpas.core.tui.base,
  nextpas.core.text.grapheme,
  nextpas.core.text.width;

function LBlockLineCount(const ABlocks: array of TScrollbackBlock;
  ABlockFrom, ACount: Integer): Integer;
var
  I: Integer;
begin
  Result := 0;
  for I := ABlockFrom to ABlockFrom + ACount - 1 do
    if (I >= 0) and (I < System.Length(ABlocks)) then
      Inc(Result, System.Length(ABlocks[I].Lines));
end;

procedure AddSelRunsToLine(const AChars: AnsiString; AColBase, AByteFrom,
  AByteLen: Integer; AGlobalLine: Integer;
  const ASel: TTextSelection; var AView: TScrollbackViewLine);
var
  LI, LCol, LRunFrom: Integer;
  LGR: TGraphemeResult;
  LIn: Boolean;
  LRun: TScrollbackSelRun;
begin
  if not ASel.Active then
    Exit;
  if AByteLen <= 0 then
    Exit;
  LCol := AColBase;
  LI := AByteFrom;
  LRunFrom := -1;
  LIn := False;
  while LI < AByteFrom + AByteLen do
  begin
    LGR := GraphemeNext(PByte(AChars) + LI, System.Length(AChars) - LI);
    if LGR.ByteLen <= 0 then
      LGR.ByteLen := 1;
    if SelContains(ASel, PositionMake(LCol, AGlobalLine)) then
    begin
      if not LIn then
      begin
        LRunFrom := LCol;
        LIn := True;
      end;
    end
    else if LIn then
    begin
      LRun.ColFrom := LRunFrom;
      LRun.ColTo := LCol;
      SetLength(AView.SelRuns, System.Length(AView.SelRuns) + 1);
      AView.SelRuns[High(AView.SelRuns)] := LRun;
      LIn := False;
    end;
    Inc(LCol, LGR.Width);
    Inc(LI, LGR.ByteLen);
  end;
  if LIn then
  begin
    LRun.ColFrom := LRunFrom;
    LRun.ColTo := LCol;
    SetLength(AView.SelRuns, System.Length(AView.SelRuns) + 1);
    AView.SelRuns[High(AView.SelRuns)] := LRun;
  end;
end;

function ThinkFoldSummaryText(const ABlock: TScrollbackBlock): string;
var
  LDur: string;
begin
  LDur := TuiThoughtDurationText(ABlock.ThinkMs);
  if LDur <> '' then
    Result := '… Thought for ' + LDur + '（Enter 展开）'
  else
    Result := '… Thought（Enter 展开）';
end;

function FoldLimitFor(const ABlock: TScrollbackBlock;
  const AFold: TScrollbackFoldOptions): Integer;
begin
  case ABlock.Kind of
    sbToolCall:
      if (ABlock.Title = 'write') or (ABlock.Title = 'edit') or
        (ABlock.Title = 'read') then
        Exit(1);
    sbAgent:
      if ABlock.IsThink then
        Exit(2);
    sbToolResult:
      Exit(AFold.ToolResultRows);
  end;
  Result := 0;
end;

function HasDiffMarkers(const ABlock: TScrollbackBlock): Boolean;
var
  I: Integer;
  LLine: string;
begin
  for I := 0 to System.Length(ABlock.Lines) - 1 do
  begin
    LLine := ABlock.Lines[I].Chars;
    if (System.Copy(LLine, 1, 3) = '---') or
      (System.Copy(LLine, 1, 3) = '+++') or
      (System.Copy(LLine, 1, 2) = '@@') then
      Exit(True);
  end;
  Result := False;
end;

procedure DecorateFirstSegment(const ABlock: TScrollbackBlock;
  var AView: TScrollbackViewLine);
begin
  case ABlock.Kind of
    sbAgent:
      if ABlock.IsThink then
        if System.Copy(AView.Text, 1, 3) <> '···' then
          AView.Text := '··· ' + AView.Text;
    sbToolCall:
      if (ABlock.Title = 'write') or (ABlock.Title = 'edit') then
        AView.Text := '✎ ' + ABlock.Title
      else if ABlock.Title = 'read' then
        AView.Text := '▸ read';
  end;
end;

class function TScrollbackViewportFacade.Build(AViewRow0: Int64; AHeight: Integer;
  const ABlocks: array of TScrollbackBlock;
  const ALayout: TScrollbackLayout;
  const AFold: TScrollbackFoldOptions;
  out ALines: array of TScrollbackViewLine;
  const ASelection: TTextSelection): Integer;
var
  LBlock, LWithin: Integer;
  LRowsLeft: Integer;
  LRow: Integer;
  LPos, LLen, LSeg: Integer;
  LRowOff: Integer;
  LMaxRows: Integer;
  LGroupRun: Integer;
  LGroupSkip: Integer;
  LRemainBlock: Int64;
  LSpanIdx: Integer;
  LFoldThis: Boolean;
  LFoldLimit: Integer;
  LBlockLineAcc: Integer;
  LSegIdx: Integer;
  LWrapWidth: Integer;
  function LocFindBlock(ARow0: Int64; out AB, AW: Integer): Boolean;
  begin
    Result := ALayout.FindBlockForRow(ARow0, ABlocks, AB, AW);
  end;
begin
  Result := 0;
  if AHeight <= 0 then
    Exit;
  LWrapWidth := ALayout.WrapWidth;
  if not LocFindBlock(AViewRow0, LBlock, LWithin) then
    Exit;
  LRowsLeft := AHeight;
  LGroupRun := 0;
  LGroupSkip := 0;
  LBlockLineAcc := 0;
  while (LBlock < System.Length(ABlocks)) and (LRowsLeft > 0) do
  begin
    LSpanIdx := 0;
    while (LSpanIdx < System.Length(AFold.TreeSpans)) and
      (AFold.TreeSpans[LSpanIdx].BlockTo < LBlock) do
      Inc(LSpanIdx);
    if (LSpanIdx < System.Length(AFold.TreeSpans)) and
      (LBlock >= AFold.TreeSpans[LSpanIdx].BlockFrom) and
      (LBlock <= AFold.TreeSpans[LSpanIdx].BlockTo) and
      not AFold.IsExpanded(LBlock) then
    begin
      LRemainBlock := AFold.TreeSpans[LSpanIdx].BlockTo - LBlock + 1;
      if LWithin = 0 then
      begin
        if (LRowsLeft > 0) and (Result < System.Length(ALines)) then
        begin
          ALines[Result].BlockIndex := LBlock;
          ALines[Result].Text := AFold.TreeSpans[LSpanIdx].Summary;
          ALines[Result].Hint := blhDim;
          ALines[Result].LogicalLine := -1;
          ALines[Result].SegIdx := 0;
          Inc(Result);
          Dec(LRowsLeft);
        end;
        LBlockLineAcc := LBlockLineAcc +
          LBlockLineCount(ABlocks, LBlock, LRemainBlock);
        Inc(LBlock, LRemainBlock);
      end
      else
      begin
        LBlockLineAcc := LBlockLineAcc +
          LBlockLineCount(ABlocks, LBlock, LRemainBlock);
        Inc(LBlock, LRemainBlock);
      end;
      LWithin := 0;
      Continue;
    end;
    LGroupSkip := 0;
    if (AFold.GroupMax > 0) and (LWithin = 0) and
      (ABlocks[LBlock].Kind = sbToolResult) and
      not AFold.IsExpanded(LBlock) then
    begin
      if ABlocks[LBlock].RowCount > 0 then
      begin
        if LGroupRun < AFold.GroupMax then
          Inc(LGroupRun)
        else
        begin
          LRemainBlock := 1;
          while (LBlock + LRemainBlock < System.Length(ABlocks)) and
            (ABlocks[LBlock + LRemainBlock].Kind = sbToolResult) and
            not AFold.IsExpanded(LBlock + LRemainBlock) do
            Inc(LRemainBlock);
          if Result < System.Length(ALines) then
          begin
            ALines[Result].BlockIndex := LBlock;
            ALines[Result].Text := '▸ ' + IntToStr(LRemainBlock) + ' more（Enter 展开）';
          end;
          Inc(Result);
          Dec(LRowsLeft);
          Inc(LBlock, LRemainBlock);
          LBlockLineAcc := LBlockLineAcc + LBlockLineCount(ABlocks,
            LBlock - LRemainBlock, LRemainBlock);
          Continue;
        end;
      end;
    end
    else if (LGroupRun > 0) and (ABlocks[LBlock].Kind <> sbToolResult) then
      LGroupRun := 0;
    LMaxRows := 0;
    LFoldLimit := 0;
    LFoldThis := False;
    if (not AFold.IsExpanded(LBlock)) and
      (FoldLimitFor(ABlocks[LBlock], AFold) > 0) and
      (ABlocks[LBlock].RowCount > FoldLimitFor(ABlocks[LBlock], AFold)) then
    begin
      LFoldLimit := FoldLimitFor(ABlocks[LBlock], AFold);
      LMaxRows := LFoldLimit;
      LFoldThis := True;
    end;
    LRowOff := 0;
    LRow := System.Length(ABlocks[LBlock].Lines) - 1;
    while LRowOff < LRow do
    begin
      LSeg := (LRowOff + LRow) div 2;
      if ABlocks[LBlock].RowOffsets[LSeg + 1] <= LWithin then
        LRowOff := LSeg + 1
      else
        LRow := LSeg;
    end;
    LRow := LRowOff;
    LWithin := 0;
    while (LRow < System.Length(ABlocks[LBlock].Lines)) and (LRowsLeft > 0) do
    begin
      LPos := 0;
      LLen := System.Length(ABlocks[LBlock].Lines[LRow].Chars);
      if LLen = 0 then
      begin
        if Result < System.Length(ALines) then
        begin
          ALines[Result].BlockIndex := LBlock;
          ALines[Result].Text := '';
          ALines[Result].Hint := blhNormal;
          ALines[Result].LogicalLine := LRow;
          ALines[Result].SegIdx := 0;
          AddSelRunsToLine(ABlocks[LBlock].Lines[LRow].Chars, 0, 0, 0,
            LBlockLineAcc + LRow, ASelection, ALines[Result]);
        end;
        Inc(Result);
        Dec(LRowsLeft);
        if LMaxRows > 0 then
          Dec(LMaxRows);
      end
      else
      begin
        LSegIdx := 0;
        while (LRowsLeft > 0) and (LPos < LLen) do
        begin
          if NoWrapAt(ABlocks[LBlock], LRow) then
            LSeg := LLen - LPos
          else
            LSeg := SliceByWidth(PAnsiChar(ABlocks[LBlock].Lines[LRow].Chars),
              LLen, LPos, LWrapWidth);
          if LSeg <= 0 then
            LSeg := 1;
          if Result < System.Length(ALines) then
          begin
            ALines[Result].BlockIndex := LBlock;
            ALines[Result].Text := System.Copy(
              ABlocks[LBlock].Lines[LRow].Chars, LPos + 1, LSeg);
            ALines[Result].Hint := blhNormal;
            ALines[Result].LogicalLine := LRow;
            ALines[Result].SegIdx := LSegIdx;
            if (LSegIdx = 0) and (LRow = 0) then
              DecorateFirstSegment(ABlocks[LBlock], ALines[Result]);
            AddSelRunsToLine(ABlocks[LBlock].Lines[LRow].Chars,
              LSegIdx * LWrapWidth, LPos, LSeg, LBlockLineAcc + LRow,
              ASelection, ALines[Result]);
            Inc(LSegIdx);
          end;
          Inc(Result);
          Inc(LPos, LSeg);
          Dec(LRowsLeft);
          if LMaxRows > 0 then
            Dec(LMaxRows);
        end;
      end;
      Inc(LRow);
      if LFoldThis and (LMaxRows = 0) then
      begin
        if (LRowsLeft > 0) and (Result < System.Length(ALines)) then
        begin
          ALines[Result].BlockIndex := LBlock;
          if ABlocks[LBlock].IsThink then
            ALines[Result].Text := ThinkFoldSummaryText(ABlocks[LBlock])
          else
            ALines[Result].Text := '… ' +
              IntToStr(ABlocks[LBlock].RowCount - LFoldLimit) +
              ' more（Enter 展开）';
          ALines[Result].Hint := blhDim;
          ALines[Result].LogicalLine := -1;
          ALines[Result].SegIdx := 0;
          Inc(Result);
          Dec(LRowsLeft);
        end;
        Break;
      end;
    end;
    LBlockLineAcc := LBlockLineAcc + System.Length(ABlocks[LBlock].Lines);
    Inc(LBlock);
  end;
end;

end.
