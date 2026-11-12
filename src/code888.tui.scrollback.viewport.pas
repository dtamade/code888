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
  code888.tui.scrollback.projection,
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
{ T3：折叠上限单点求值（FoldLimitFor 的调用点收敛：上限>0 且超限才折叠；
  与行循环内联判据逐分支一致；LFoldThis/LMaxRows 由此落账）。 }
function ViewportFoldBudget(ABlockIdx: Integer;
  const ABlock: TScrollbackBlock;
  const AFold: TScrollbackFoldOptions; out ALimit: Integer): Boolean;
{ S46：请求窗边框纯函数（门测直调）：顶行（header fitting 到 AWidth 显示列，
  恰满）、底行（恰满）、上方边框行计数（命中链扣减）。 }
function ChromeTopText(const ASummary: string; AState: TReqSpanState;
  AWidth: Integer): string;
function ChromeBottomText(AWidth: Integer): string;
function ChromeRowsAbove(const ALines: array of TScrollbackViewLine;
  ACount, ARow: Integer): Integer;

{ G23 display 收敛（锚 grok ScrollbackDisplayConfig 对等项；其余 grok
  项按 defer 表：group_max_visible 存量 GroupMax 已覆盖；
  line_under_last_entry/collapsed_accent/running/group_split/highlight/
  bidi/rtl 走渲染/主题面，不在本刀）。
  缺省：expandable_indicator=True/dim_accent=0.5/selection_buttons=False；
  sticky_headers=True 由存量 StickyHeader 覆盖
  （本刀新增等价门测，不另立开关）。
  R27：tab_width 不再单设——#9 展开为 CODE888_TUI_TAB_WIDTH 列由渲染面
  单源（selection.RowDisplayStep 宽度步进 + render.row 写填充）；本单元
  wrap 切片与选区投影同经该步进，与渲染列口径一致。 }
type
  TScrollbackDisplayOptions = record
    ExpandableIndicator: Boolean;
    DimAccent: Double;
    SelectionButtons: Boolean;
  end;

function ScrollbackDisplayDefaults: TScrollbackDisplayOptions;
function ScrollbackExpandableMark(AFoldable, ACollapsed, ARunning: Boolean;
  const AOpts: TScrollbackDisplayOptions): string;

implementation

uses
  nextpas.core.text.conv,
  nextpas.core.tui.base,
  nextpas.core.text.width,
  { G-34：视口装配分段计时（tui.viewport.find / tui.viewport.rows）。
    关闭态只多一次缓存布尔读；开启态给 T-43 帧预算归因。 }
  code888.diag.profile;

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

{ S46：请求窗边框。边框行是纯视图行（LogicalLine = kChromeLogicalLine），
  不占逻辑行、不进拷贝；命中链凭滞留末帧扣减（ChromeRowsAbove）。 }

function SpanStateGlyph(AState: TReqSpanState): string;
begin
  case AState of
    rsActive: Result := '●';
    rsFailed: Result := '✗';
  else
    Result := '❯';
  end;
end;

function SwapSummaryGlyph(const ASummary: string; AState: TReqSpanState): string;
begin
  { Summary 文式 '❯ …'（TREE §3.1）；换终态字形，缺省前插 }
  if System.Copy(ASummary, 1, 4) = '❯ ' then
    Result := SpanStateGlyph(AState) +
      System.Copy(ASummary, 4, System.Length(ASummary) - 3)
  else
    Result := SpanStateGlyph(AState) + ' ' + ASummary;
end;

function RepeatGlyph(const AGlyph: string; ACount: Integer): string;
var
  LG, I: Integer;
begin
  LG := System.Length(AGlyph);
  if (ACount <= 0) or (LG = 0) then
    Exit('');
  SetLength(Result, LG * ACount);
  for I := 0 to ACount - 1 do
    Move(AGlyph[1], Result[I * LG + 1], LG);
end;

function ChromeTopText(const ASummary: string; AState: TReqSpanState;
  AWidth: Integer): string;
var
  LPrefix, LSuffix, LHead: string;
  LBudget, LFill: Integer;
begin
  Result := '';
  if AWidth < 12 then
    Exit;
  LPrefix := '╭─ ';
  LSuffix := ' ─╮';
  LBudget := AWidth - Integer(StringDisplayWidth(LPrefix)) -
    Integer(StringDisplayWidth(LSuffix));
  if LBudget < 1 then
    Exit;
  LHead := TruncateToWidth(SwapSummaryGlyph(ASummary, AState),
    SizeUInt(LBudget));
  LFill := AWidth - Integer(StringDisplayWidth(LPrefix + LHead + LSuffix));
  if LFill < 0 then
    LFill := 0;
  Result := LPrefix + LHead + RepeatGlyph('─', LFill) + LSuffix;
end;

function ChromeBottomText(AWidth: Integer): string;
begin
  Result := '';
  if AWidth < 2 then
    Exit;
  if AWidth = 2 then
    Exit('╰╯');
  Result := '╰' + RepeatGlyph('─', AWidth - 2) + '╯';
end;

function FindSpanAt(const ASpans: array of TTreeFoldSpan;
  ABlock: Integer): Integer;
var
  I: Integer;
begin
  Result := -1;
  for I := 0 to System.Length(ASpans) - 1 do
    if (ABlock >= ASpans[I].BlockFrom) and (ABlock <= ASpans[I].BlockTo) then
      Exit(I);
end;

function ChromeRowsAbove(const ALines: array of TScrollbackViewLine;
  ACount, ARow: Integer): Integer;
var
  I, LIM: Integer;
begin
  Result := 0;
  if ARow <= 0 then
    Exit;
  LIM := ARow - 1;
  if LIM >= ACount then
    LIM := ACount - 1;
  for I := 0 to LIM do
    if ALines[I].LogicalLine = kChromeLogicalLine then
      Inc(Result);
end;

function SpanContentRows(const ABlocks: array of TScrollbackBlock;
  AFrom, ATo: Integer): Int64;
var
  I: Integer;
begin
  Result := 0;
  for I := AFrom to ATo do
    if (I >= 0) and (I < System.Length(ABlocks)) then
      Inc(Result, ABlocks[I].RowCount);
end;

procedure AddSelRunsToLine(const AChars: AnsiString; AColBase, AByteFrom,
  AByteLen: Integer; AGlobalLine: Integer;
  const ASel: TTextSelection; var AView: TScrollbackViewLine);
var
  LI, LCol, LRunFrom: Integer;
  LStepB, LStepW: Integer;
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
    { R27：宽度步进单源（tab 到下一停位），与 render.row 展开列一致；
      此前 #9 按控制符 0 宽走位，选区与绘制错列。 }
    if not RowDisplayStep(PAnsiChar(AChars), System.Length(AChars),
      LI, LCol, LStepB, LStepW) then
      Break;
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
    Inc(LCol, LStepW);
    Inc(LI, LStepB);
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
  else
    ; { 其余块类无行数帽 → 0 }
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
  else
    ; { 其余块类首段无装饰 }
  end;
end;

{ T3：上限只算一次（行循环原三处 FoldLimitFor 调用收敛于此；0=不折叠）。
  注：块无 BlockIndex 字段，调用方传 LBlock（块表下标）作展开判定键。 }
function ViewportFoldBudget(ABlockIdx: Integer;
  const ABlock: TScrollbackBlock;
  const AFold: TScrollbackFoldOptions; out ALimit: Integer): Boolean;
begin
  ALimit := FoldLimitFor(ABlock, AFold);
  Result := (ALimit > 0) and (ABlock.RowCount > ALimit) and
    (not AFold.IsExpanded(ABlockIdx));
end;

{ ── G23 display 收敛 ── }

function ScrollbackDisplayDefaults: TScrollbackDisplayOptions;
begin
  Result.ExpandableIndicator := True;
  Result.DimAccent := 0.5;
  Result.SelectionButtons := False;
end;

function ScrollbackExpandableMark(AFoldable, ACollapsed, ARunning: Boolean;
  const AOpts: TScrollbackDisplayOptions): string;
begin
  Result := '';
  { grok expandable_indicator / _running 对等：不可折叠/指示关即空；
    running 块与 collapsed 同形（running 面动画由 view.anim 负责，此处只出字形）。 }
  if not AOpts.ExpandableIndicator then
    Exit;
  if not AFoldable then
    Exit;
  if ACollapsed or ARunning then
    Result := '›';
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
  LPos, LLen, LSeg, LColBase: Integer;
  LRowOff: Integer;
  LMaxRows: Integer;
  LGroupRun: Integer;
  LRemainBlock: Int64;
  LSpanIdx: Integer;
  LFoldThis: Boolean;
  LFoldLimit: Integer;
  LBlockLineAcc: Integer;
  LSegIdx: Integer;
  LWrapWidth: Integer;
  LClipFirst, LClipCount, LTotalCapped: Integer;
  LSpanRows: Int64;
  LSpanNeed: Integer;
  LPrefixW, LSegW, LSelBase: Integer;
  { G-34：分段计时（关闭态只多一次缓存布尔读）。 }
  LProf: Boolean;
  LProfT0: Int64;
  function LocFindBlock(ARow0: Int64; out AB, AW: Integer): Boolean;
  begin
    Result := ALayout.FindBlockForRow(ARow0, ABlocks, AB, AW);
  end;
begin
  LProf := ProfileActive;
  if LProf then
    LProfT0 := ProfileNowNs;
  Result := 0;
  if AHeight <= 0 then
    Exit;
  if ALayout.TotalRows > Int64(High(Integer)) then
    LTotalCapped := High(Integer)
  else if ALayout.TotalRows < 0 then
    LTotalCapped := 0
  else
    LTotalCapped := Integer(ALayout.TotalRows);
  ScrollbackClipRange(LTotalCapped, AHeight, AViewRow0, LClipFirst, LClipCount);
  if LClipCount = 0 then
    Exit;
  LWrapWidth := ALayout.WrapWidth;
  if not LocFindBlock(AViewRow0, LBlock, LWithin) then
    Exit;
  LRowsLeft := AHeight;
  LGroupRun := 0;
  { 选区行号的**全局基**：从视口首块之前所有块的行数起算，与选区写入侧
    （鼠标命中 `ScrollbackMouseToLogical` 的 `ScrollbackLogicalBase(Blocks,
    Block) + RowOff`）**同一个函数、同一个基**。原来从 0 起算 ⇒ 视口首块不
    是块 0 时（任何滚动之后）渲染侧行号比选区持有的行号少一个固定偏移，
    `SelContains` 全判假 ⇒ **高亮整片消失，而剪贴板内容仍然正确**（导出走
    全局基）。这是「选了但看不见、且不知道该信高亮还是信剪贴板」的根因。
    纯视图行（span 边框 / 分组摘要 / 折叠摘要）不占逻辑行，不进本累加器。 }
  LBlockLineAcc := Integer(ScrollbackLogicalBase(ABlocks, LBlock));
  ProfileStageMark('tui.viewport.find', LProfT0, LProf);
  while (LBlock < System.Length(ABlocks)) and (LRowsLeft > 0) do
  begin
    LPrefixW := ScrollbackFirstPrefixW(ABlocks[LBlock]);
    LSpanIdx := FindSpanAt(AFold.TreeSpans, LBlock);
    if (LSpanIdx >= 0) and AFold.TreeSpans[LSpanIdx].Collapsed and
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
    { 内容+边框高度经 DesiredHeight 单源求和，替代手写 +2 }
    LSpanNeed := 0;
    if (LSpanIdx >= 0) and not AFold.TreeSpans[LSpanIdx].Collapsed and
      (AFold.TreeSpans[LSpanIdx].BlockTo >=
        AFold.TreeSpans[LSpanIdx].BlockFrom) and
      (LBlock = AFold.TreeSpans[LSpanIdx].BlockFrom) and (LWithin = 0) then
    begin
      LSpanRows := SpanContentRows(ABlocks, AFold.TreeSpans[LSpanIdx].BlockFrom,
        AFold.TreeSpans[LSpanIdx].BlockTo);
      if LSpanRows > Int64(High(Integer) - 2) then
        LSpanNeed := High(Integer)
      else
        LSpanNeed := ScrollbackDesiredHeight(Integer(LSpanRows), 2, LWrapWidth);
    end;
    { S46：展开 span 内容可见 → 请求窗边框，均为纯视图行（不占逻辑行、
      不碰 LBlockLineAcc）。顶行：仅 span 顶在视口内（LWithin = 0 进 From）
      且整窗能放下（R1：放不下时舍顶保内容+底，见跟随尾）；底行：span 尾块
      收尾即发射（与顶是否发射无关——切断的窗只关不补顶）。 }
    if (LSpanIdx >= 0) and not AFold.TreeSpans[LSpanIdx].Collapsed and
      (AFold.TreeSpans[LSpanIdx].BlockTo >=
        AFold.TreeSpans[LSpanIdx].BlockFrom) and
      (LBlock = AFold.TreeSpans[LSpanIdx].BlockFrom) and (LWithin = 0) and
      (LWrapWidth >= 12) and
      (LSpanNeed <= LRowsLeft) and
      (LRowsLeft > 0) and (Result < System.Length(ALines)) then
    begin
      ALines[Result].BlockIndex := LBlock;
      ALines[Result].Text := ChromeTopText(
        AFold.TreeSpans[LSpanIdx].Summary,
        AFold.TreeSpans[LSpanIdx].State, LWrapWidth);
      ALines[Result].Hint := blhDim;
      ALines[Result].LogicalLine := kChromeLogicalLine;
      ALines[Result].SegIdx := 0;
      Inc(Result);
      Dec(LRowsLeft);
    end;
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
    if ViewportFoldBudget(LBlock, ABlocks[LBlock], AFold, LFoldLimit) then
    begin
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
        LColBase := 0;
        while (LRowsLeft > 0) and (LPos < LLen) do
        begin
          LSegW := LWrapWidth;
          if (LPos = 0) and (LRow = 0) and (LPrefixW > 0) then
          begin
            LSegW := LWrapWidth - LPrefixW;
            if LSegW < 1 then
              LSegW := 1;
          end;
          if NoWrapAt(ABlocks[LBlock], LRow) then
            LSeg := LLen - LPos
          else
            LSeg := SliceByWidth(PAnsiChar(ABlocks[LBlock].Lines[LRow].Chars),
              LLen, LPos, LSegW, LColBase);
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
            { 段内行首列：首段 thinking 前缀占 4 列，其余段从 0 起。
              旧 LSegIdx*WrapWidth 是逻辑行全局列，渲染按行内列消费会把
              换行段的选区高亮推到屏外。 }
            LSelBase := 0;
            if (LSegIdx = 0) and (LRow = 0) then
              LSelBase := LPrefixW;
            AddSelRunsToLine(ABlocks[LBlock].Lines[LRow].Chars,
              LSelBase, LPos, LSeg, LBlockLineAcc + LRow,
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
    { S46：关窗（span 尾块内容收尾；顶发射与否不问——折叠/裁剪路径
      Continue 到不了此）。 }
    if (LSpanIdx >= 0) and not AFold.TreeSpans[LSpanIdx].Collapsed and
      (AFold.TreeSpans[LSpanIdx].BlockTo >=
        AFold.TreeSpans[LSpanIdx].BlockFrom) and
      (LBlock = AFold.TreeSpans[LSpanIdx].BlockTo) and
      (LRowsLeft > 0) and (Result < System.Length(ALines)) then
    begin
      ALines[Result].BlockIndex := LBlock;
      ALines[Result].Text := ChromeBottomText(LWrapWidth);
      ALines[Result].Hint := blhDim;
      ALines[Result].LogicalLine := kChromeLogicalLine;
      ALines[Result].SegIdx := 0;
      Inc(Result);
      Dec(LRowsLeft);
    end;
    Inc(LBlock);
  end;
  ProfileStageMark('tui.viewport.rows', LProfT0, LProf);
end;

end.
