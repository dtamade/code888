unit code888.tui.scrollback;

{**
 * 虚拟 scrollback 视图模型（M13 S4）— 物理拆分后门面聚合。
 * 块类型/常量来自 code888.tui.scrollback.types；
 * 布局/投影/视口分别由 layout/mermaid/viewport 独立单元承载。
 * 本单元保留 Model/投影编排，单文件 <800 行，门面已物理拆分。
 *}

{$mode objfpc}{$H+}
{$modeswitch advancedrecords}

interface

uses
  code888.version,
  nextpas.core.base,
  nextpas.core.tui.base,
  nextpas.core.tui.style,
  nextpas.core.tui.ansi.parse,
  code888.protocol,
  code888.session,
  code888.tui.img,
  code888.tui.selection,
  code888.tui.syntax,
  code888.tui.mermaid,
  code888.tui.scrollback.types,
  code888.tui.scrollback.layout,
  code888.tui.scrollback.mermaid,
  code888.tui.scrollback.viewport;

type
  TScrollbackModel = class
  private
    FBlocks: array of TScrollbackBlock;
    FLayout: TScrollbackLayout;
    FGen: Int64;
    FMermaid: TScrollbackMermaidFacade;
    FStreamThink: string;
    FStreamTail: string;
    procedure RecomputeBlockRow(ABlock: Integer);
    procedure RecomputeTotal;
    function FindBlockForRow(AViewRow0: Int64; out ABlock, AWithinRow: Integer): Boolean;
  public
    constructor Create; overload;
    constructor Create(const ASnap: TSessionSnapshot); overload;
    destructor Destroy; override;
    procedure ProjectSnapshot(const ASnap: TSessionSnapshot);
    procedure SetStreamTail(const AThink, AText: string);
    procedure AppendLines(AMessageId: string; const ALines: TAnsiLineArray);
    procedure SetWrapWidth(AWidth: Integer);
    procedure SetRenderMermaid(AMode: TRenderMermaid);
    function RenderMermaid: TRenderMermaid;
    procedure SetMermaidFoldKeys(const AKeys: array of string);
    function ViewportLines(AViewRow0: Int64; AHeight: Integer;
      out ALines: array of TScrollbackViewLine): Integer;
    function ViewportLinesFold(AViewRow0: Int64; AHeight: Integer;
      const AFold: TScrollbackFoldOptions;
      out ALines: array of TScrollbackViewLine;
      const ASelection: TTextSelection): Integer;
    function ViewRowToLogicalPos(AViewRow0: Int64; ARow, AX: Integer;
      out ALogicalLine: Integer; out ACol: Integer): Boolean;
    function LogicalLineText(ALogicalLine: Integer): string;
    function LogicalLineCount: Integer;
    function StickyHeader(AViewRow0: Int64): TScrollbackViewLine;
    function BlockCount: Integer;
    function BlockAt(AIndex: Integer): TScrollbackBlock;
    function TotalRows: Int64;
    function WrapWidth: Integer;
    function BlockStartRow(ABlockIndex: Integer): Int64;
    function RowBlockIndex(AViewRow0: Int64): Integer;
    function BlockIndexForLogicalRow(AGlobalLogicalRow: Int64): Integer;
    { S46 世代：全量重排（快照/换宽/mermaid 重投影/折叠键）递增；尾部追加/
      流式文本不增（上方映射不变，滞留继续有效）。 }
    function Generation: Int64;
  end;

procedure ProjectMessage(const AMsg: TMessage; AWrapWidth: Integer;
  var ABlocks: array of TScrollbackBlock; var ACount: Integer;
  AShowAfford: Boolean;
  const AFoldKeys: array of string);
function MessageBlockCount(const AMsg: TMessage): Integer;
function FoldLimitFor(const ABlock: TScrollbackBlock;
  const AFold: TScrollbackFoldOptions): Integer;
function HasDiffMarkers(const ABlock: TScrollbackBlock): Boolean;
procedure DecorateFirstSegment(const ABlock: TScrollbackBlock;
  var AView: TScrollbackViewLine);
function TuiMermaidAffordHit(const ABlock: TScrollbackBlock;
  ARow, ACol: Integer): Integer;
function TuiMermaidAffordIndexOf(const ABlock: TScrollbackBlock;
  ARow: Integer): Integer;
function TuiMermaidNodeHit(const ABlock: TScrollbackBlock;
  ARow, ACol: Integer): Integer;
function TuiIsMermaidAffordRow(const ABlock: TScrollbackBlock;
  ARow: Integer): Boolean;
function ParseRenderMermaid(const AValue: string): TRenderMermaid;
function RenderMermaidToStr(AMode: TRenderMermaid): string;
function TuiShowMermaidAfford(AMode: TRenderMermaid): Boolean;
function StreamThinkHeader(const AThink: string): string;
function TuiThoughtDurationText(AMs: Int64): string;

implementation

uses
  nextpas.core.text.width;

{ Forwarded helpers — thin wrappers to .types/.viewport for backward compat }

function FoldLimitFor(const ABlock: TScrollbackBlock;
  const AFold: TScrollbackFoldOptions): Integer;
begin
  Result := code888.tui.scrollback.viewport.FoldLimitFor(ABlock, AFold);
end;

function HasDiffMarkers(const ABlock: TScrollbackBlock): Boolean;
begin
  Result := code888.tui.scrollback.viewport.HasDiffMarkers(ABlock);
end;

procedure DecorateFirstSegment(const ABlock: TScrollbackBlock;
  var AView: TScrollbackViewLine);
begin
  code888.tui.scrollback.viewport.DecorateFirstSegment(ABlock, AView);
end;

function TuiMermaidAffordHit(const ABlock: TScrollbackBlock;
  ARow, ACol: Integer): Integer;
begin
  Result := code888.tui.scrollback.types.TuiMermaidAffordHit(ABlock, ARow, ACol);
end;

function TuiMermaidAffordIndexOf(const ABlock: TScrollbackBlock;
  ARow: Integer): Integer;
begin
  Result := code888.tui.scrollback.types.TuiMermaidAffordIndexOf(ABlock, ARow);
end;

function TuiMermaidNodeHit(const ABlock: TScrollbackBlock;
  ARow, ACol: Integer): Integer;
begin
  Result := code888.tui.scrollback.types.TuiMermaidNodeHit(ABlock, ARow, ACol);
end;

function TuiIsMermaidAffordRow(const ABlock: TScrollbackBlock;
  ARow: Integer): Boolean;
begin
  Result := code888.tui.scrollback.types.TuiIsMermaidAffordRow(ABlock, ARow);
end;

function ParseRenderMermaid(const AValue: string): TRenderMermaid;
begin
  Result := code888.tui.scrollback.types.ParseRenderMermaid(AValue);
end;

function RenderMermaidToStr(AMode: TRenderMermaid): string;
begin
  Result := code888.tui.scrollback.types.RenderMermaidToStr(AMode);
end;

function TuiShowMermaidAfford(AMode: TRenderMermaid): Boolean;
begin
  Result := code888.tui.scrollback.types.TuiShowMermaidAfford(AMode);
end;

function StreamThinkHeader(const AThink: string): string;
begin
  Result := code888.tui.scrollback.types.StreamThinkHeader(AThink);
end;

function TuiThoughtDurationText(AMs: Int64): string;
begin
  Result := code888.tui.scrollback.types.TuiThoughtDurationText(AMs);
end;

{ Helpers retained locally }

procedure SplitIntoLines(const AText: string; var ALines: TAnsiLineArray);
var
  P, Q: Integer;
  LSeg: string;
  LCount, LCap: Integer;
begin
  LCount := System.Length(ALines);
  LCap := LCount;
  P := 1;
  while P <= System.Length(AText) do
  begin
    Q := P;
    while (Q <= System.Length(AText)) and (AText[Q] <> #10) do
      Inc(Q);
    LSeg := System.Copy(AText, P, Q - P);
    if (System.Length(LSeg) > 0) and (LSeg[System.Length(LSeg)] = #13) then
      System.Delete(LSeg, System.Length(LSeg), 1);
    if LCount >= LCap then
    begin
      LCap := LCap * 2 + 16;
      System.SetLength(ALines, LCap);
    end;
    ALines[LCount].Chars := LSeg;
    Inc(LCount);
    P := Q + 1;
  end;
  if LCount = 0 then
  begin
    System.SetLength(ALines, 1);
    ALines[0].Chars := '';
  end
  else
    System.SetLength(ALines, LCount);
end;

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

{ TScrollbackModel }

constructor TScrollbackModel.Create;
begin
  inherited Create;
  FLayout.Init(CODE888_SCROLL_WRAP_DEFAULT);
  FMermaid.Init;
end;

constructor TScrollbackModel.Create(const ASnap: TSessionSnapshot);
begin
  Create;
  ProjectSnapshot(ASnap);
end;

destructor TScrollbackModel.Destroy;
begin
  inherited Destroy;
end;

procedure TScrollbackModel.SetWrapWidth(AWidth: Integer);
begin
  if AWidth <= 0 then
    AWidth := CODE888_SCROLL_WRAP_DEFAULT;
  if AWidth = FLayout.WrapWidth then
    Exit;
  FLayout.WrapWidth := AWidth;
  RecomputeTotal;
end;

procedure TScrollbackModel.SetRenderMermaid(AMode: TRenderMermaid);
begin
  if AMode = FMermaid.RenderMermaid then
    Exit;
  FMermaid.SetRenderMermaid(AMode);
  FMermaid.ReprojectAll(FBlocks);
  RecomputeTotal;
end;

function TScrollbackModel.RenderMermaid: TRenderMermaid;
begin
  Result := FMermaid.RenderMermaid;
end;

procedure TScrollbackModel.SetMermaidFoldKeys(const AKeys: array of string);
begin
  if FMermaid.SameKeys(AKeys) then
    Exit;
  FMermaid.AssignKeys(AKeys);
  FMermaid.ReprojectAll(FBlocks);
  RecomputeTotal;
end;

procedure TScrollbackModel.RecomputeBlockRow(ABlock: Integer);
begin
  FLayout.RecomputeBlockRow(FBlocks, ABlock);
end;

procedure TScrollbackModel.RecomputeTotal;
begin
  Inc(FGen);
  FLayout.RecomputeAll(FBlocks);
end;

function TScrollbackModel.Generation: Int64;
begin
  Result := FGen;
end;

function MessageBlockCount(const AMsg: TMessage): Integer;
var
  I: Integer;
  LSegLines: Integer;
  LHaveRun: Boolean;
  LRunThink: Boolean;
begin
  case AMsg.Role of
    mrAssistant:
      begin
        Result := 0;
        LSegLines := 0;
        LHaveRun := False;
        LRunThink := False;
        for I := 0 to System.Length(AMsg.Parts) - 1 do
          case AMsg.Parts[I].Kind of
            pkToolUse:
              begin
                if LSegLines > 0 then
                  Inc(Result);
                LSegLines := 0;
                LHaveRun := False;
                Inc(Result);
              end;
            pkText, pkThinking:
              begin
                if LHaveRun and
                  ((AMsg.Parts[I].Kind = pkThinking) <> LRunThink) then
                begin
                  if LSegLines > 0 then
                    Inc(Result);
                  LSegLines := 0;
                end;
                LHaveRun := True;
                LRunThink := AMsg.Parts[I].Kind = pkThinking;
                if AMsg.Parts[I].Text <> '' then
                  Inc(LSegLines);
              end;
            pkImage:
              begin
                if LSegLines > 0 then
                  Inc(Result);
                LSegLines := 0;
                LHaveRun := False;
                Inc(Result);
              end;
            else
              ;
          end;
        if LSegLines > 0 then
          Inc(Result);
      end;
    else
      begin
        Result := 0;
        for I := 0 to System.Length(AMsg.Parts) - 1 do
          case AMsg.Parts[I].Kind of
            pkText, pkThinking:
              if AMsg.Parts[I].Text <> '' then
                Result := 1;
            pkImage:
              Result := 1;
            pkToolResult:
              Result := 1;
            else
              ;
          end;
      end;
  end;
end;

procedure ProjectMessage(const AMsg: TMessage; AWrapWidth: Integer;
  var ABlocks: array of TScrollbackBlock; var ACount: Integer;
  AShowAfford: Boolean;
  const AFoldKeys: array of string);
var
  I: Integer;
  LBlk: TScrollbackBlock;
  LMixed: Boolean;
  LRunThink: Boolean;

  procedure PushBlock;
  begin
    if System.Length(LBlk.Lines) = 0 then
      Exit;
    if ACount < System.Length(ABlocks) then
      ABlocks[ACount] := LBlk;
    Inc(ACount);
  end;

procedure PushImageBlock(const AImgRef: string; AKind: TScrollbackKind);
  var
    LImg: TScrollbackImage;
    LRow: Integer;
  begin
    PushBlock;
    LBlk := Default(TScrollbackBlock);
    LBlk.MessageId := AMsg.Id;
    LBlk.Kind := sbImage;
    LImg := Default(TScrollbackImage);
    LImg.Ref := AImgRef;
    if TuiImageFromDataUri(AImgRef, LImg.Meta.Mime, LImg.Bytes, LImg.Meta)
      and LImg.Meta.Valid then
    begin
      TuiFitImageToCells(LImg.Meta.Width, LImg.Meta.Height,
        kTuiImageMaxCols, kTuiImageMaxRows, LImg.FitCols, LImg.FitRows);
      System.SetLength(LBlk.Lines, LImg.FitRows);
      for LRow := 0 to LImg.FitRows - 1 do
        LBlk.Lines[LRow].Chars := '';
    end
    else
    begin
      LImg.FitCols := 0;
      LImg.FitRows := 1;
      System.SetLength(LBlk.Lines, 1);
      LBlk.Lines[0].Chars := '';
    end;
    LBlk.Image := LImg;
    PushBlock;
    LBlk := Default(TScrollbackBlock);
    LBlk.MessageId := AMsg.Id;
    LBlk.Kind := AKind;
  end;

begin
  LBlk := Default(TScrollbackBlock);
  LBlk.MessageId := AMsg.Id;
  LMixed := False;
  LRunThink := False;
  case AMsg.Role of
    mrUser:
      begin
        LBlk.Kind := sbUser;
        for I := 0 to System.Length(AMsg.Parts) - 1 do
          if AMsg.Parts[I].Kind = pkText then
            SplitIntoLines(AMsg.Parts[I].Text, LBlk.Lines)
          else if AMsg.Parts[I].Kind = pkImage then
            PushImageBlock(AMsg.Parts[I].ImageRef, sbUser);
      end;
    mrAssistant:
      begin
        LBlk.Kind := sbAgent;
        for I := 0 to System.Length(AMsg.Parts) - 1 do
        begin
          if AMsg.Parts[I].Kind = pkToolUse then
          begin
            PushBlock;
            LBlk := Default(TScrollbackBlock);
            LBlk.MessageId := AMsg.Id;
            LMixed := False;
            LRunThink := False;
            LBlk.Kind := sbToolCall;
            LBlk.Title := AMsg.Parts[I].ToolUse.Name;
            System.SetLength(LBlk.Lines, 1);
            LBlk.Lines[0].Chars := '▶ ' + AMsg.Parts[I].ToolUse.Name;
            PushBlock;
            LBlk := Default(TScrollbackBlock);
            LBlk.MessageId := AMsg.Id;
            LMixed := False;
            LRunThink := False;
            LBlk.Kind := sbAgent;
          end
          else if AMsg.Parts[I].Kind in [pkText, pkThinking] then
          begin
            if ((AMsg.Parts[I].Kind = pkThinking) <> LRunThink) then
            begin
              PushBlock;
              LBlk := Default(TScrollbackBlock);
              LBlk.MessageId := AMsg.Id;
              LMixed := False;
              LBlk.Kind := sbAgent;
              LRunThink := AMsg.Parts[I].Kind = pkThinking;
            end;
            if AMsg.Parts[I].Kind = pkThinking then
            begin
              LBlk.Title := StreamThinkHeader(AMsg.Parts[I].Text);
              if LBlk.Title = '' then
                LBlk.Title := 'thinking';
              if not LMixed then
              begin
                LBlk.IsThink := True;
                LBlk.ThinkMs := AMsg.Parts[I].DurationMs;
              end;
            end
            else
            begin
              LMixed := True;
              LBlk.IsThink := False;
            end;
            SplitIntoLines(AMsg.Parts[I].Text, LBlk.Lines);
          end
          else if AMsg.Parts[I].Kind = pkImage then
            PushImageBlock(AMsg.Parts[I].ImageRef, sbAgent);
        end;
      end;
    mrSystem:
      begin
        LBlk.Kind := sbSystem;
        for I := 0 to System.Length(AMsg.Parts) - 1 do
          if AMsg.Parts[I].Kind = pkText then
            SplitIntoLines(AMsg.Parts[I].Text, LBlk.Lines);
      end;
    mrTool:
      begin
        LBlk.Kind := sbToolResult;
        for I := 0 to System.Length(AMsg.Parts) - 1 do
        begin
          if AMsg.Parts[I].Kind = pkToolResult then
          begin
            LBlk.Title := AMsg.Parts[I].ToolResult.Id;
            if AMsg.Parts[I].ToolResult.Ok then
              LBlk.Lines := ParseAnsiLines(AMsg.Parts[I].ToolResult.Text,
                TStyle.Default, TAnsiParseOptions.Create)
            else
            begin
              LBlk.Kind := sbError;
              LBlk.Lines := ParseAnsiLines(AMsg.Parts[I].ToolResult.Error,
                TStyle.Default, TAnsiParseOptions.Create);
            end;
          end
          else if AMsg.Parts[I].Kind = pkText then
            LBlk.Lines := ParseAnsiLines(AMsg.Parts[I].Text, TStyle.Default,
              TAnsiParseOptions.Create);
        end;
      end;
  end;
  ApplyMermaidFences(LBlk, AShowAfford, AFoldKeys);
  PushBlock;
end;

procedure TScrollbackModel.ProjectSnapshot(const ASnap: TSessionSnapshot);
var
  I, J, LCount, LAdded: Integer;
  LStreamAll: string;
begin
  FBlocks := nil;
  LCount := 0;
  for I := 0 to System.Length(ASnap.Messages) - 1 do
  begin
    if LCount + 8 >= System.Length(FBlocks) then
      System.SetLength(FBlocks, LCount + 32);
    ProjectMessage(ASnap.Messages[I], FLayout.WrapWidth, FBlocks, LCount,
      FMermaid.ShowAfford, FMermaid.FoldKeys);
  end;
  if (FStreamTail <> '') or (FStreamThink <> '') then
  begin
    if LCount + 8 >= System.Length(FBlocks) then
      System.SetLength(FBlocks, LCount + 32);
    FBlocks[LCount] := Default(TScrollbackBlock);
    FBlocks[LCount].Kind := sbAgent;
    FBlocks[LCount].MessageId := '__stream__';
    if FStreamThink <> '' then
    begin
      FBlocks[LCount].Title := StreamThinkHeader(FStreamThink);
      if FBlocks[LCount].Title = '' then
        FBlocks[LCount].Title := 'thinking';
    end;
    LStreamAll := FStreamThink;
    if (FStreamThink <> '') and (FStreamTail <> '') then
      LStreamAll := LStreamAll + #10#10;
    SplitIntoLines(LStreamAll + FStreamTail + '▌', FBlocks[LCount].Lines);
    System.SetLength(FBlocks[LCount].RowOffsets,
      System.Length(FBlocks[LCount].Lines) + 1);
    FBlocks[LCount].RowOffsets[0] := 0;
    LAdded := 0;
    for J := 0 to System.Length(FBlocks[LCount].Lines) - 1 do
    begin
      FBlocks[LCount].RowOffsets[J + 1] :=
        FBlocks[LCount].RowOffsets[J] +
        WrappedRowCount(FBlocks[LCount].Lines[J], FLayout.WrapWidth, NoWrapAt(FBlocks[LCount], J));
      Inc(LAdded, WrappedRowCount(FBlocks[LCount].Lines[J], FLayout.WrapWidth, NoWrapAt(FBlocks[LCount], J)));
    end;
    FBlocks[LCount].RowCount := LAdded;
    Inc(LCount);
  end;
  System.SetLength(FBlocks, LCount);
  RecomputeTotal;
end;

procedure TScrollbackModel.SetStreamTail(const AThink, AText: string);
begin
  FStreamThink := AThink;
  FStreamTail := AText;
end;

procedure TScrollbackModel.AppendLines(AMessageId: string; const ALines: TAnsiLineArray);
var
  LBlock: Integer;
  I: Integer;
  LAdded: Integer;
begin
  if System.Length(ALines) = 0 then
    Exit;
  LBlock := System.Length(FBlocks) - 1;
  if (LBlock < 0) or (FBlocks[LBlock].MessageId <> AMessageId) then
  begin
    System.SetLength(FBlocks, System.Length(FBlocks) + 1);
    LBlock := System.Length(FBlocks) - 1;
    FBlocks[LBlock] := Default(TScrollbackBlock);
    FBlocks[LBlock].Kind := sbAgent;
    FBlocks[LBlock].MessageId := AMessageId;
    System.SetLength(FBlocks[LBlock].RowOffsets, 1);
    FBlocks[LBlock].RowOffsets[0] := 0;
  end;
  LAdded := 0;
  if System.Length(ALines) > 0 then
  begin
    I := System.Length(FBlocks[LBlock].Lines);
    System.SetLength(FBlocks[LBlock].Lines, I + System.Length(ALines));
    if System.Length(FBlocks[LBlock].RawLines) > 0 then
      System.SetLength(FBlocks[LBlock].RawLines, I + System.Length(ALines));
    System.SetLength(FBlocks[LBlock].LineHints, I + System.Length(ALines));
    for I := 0 to System.Length(ALines) - 1 do
    begin
      FBlocks[LBlock].Lines[System.Length(FBlocks[LBlock].Lines) - System.Length(ALines) + I] := ALines[I];
      if System.Length(FBlocks[LBlock].RawLines) > 0 then
        FBlocks[LBlock].RawLines[System.Length(FBlocks[LBlock].Lines) - System.Length(ALines) + I] := ALines[I];
      FBlocks[LBlock].LineHints[System.Length(FBlocks[LBlock].Lines) - System.Length(ALines) + I] := blhNormal;
      // NoWrapAt 需指向最终 LineHints 的全局下标 oldLen+I（审记 #2）
      Inc(LAdded, WrappedRowCount(ALines[I], FLayout.WrapWidth, False));
    end;
  end;
  if ApplyMermaidFences(FBlocks[LBlock], FMermaid.ShowAfford,
    FMermaid.FoldKeys) then
  begin
    RecomputeBlockRow(LBlock);
    RecomputeTotal;
    Exit;
  end;
  System.SetLength(FBlocks[LBlock].RowOffsets,
    System.Length(FBlocks[LBlock].Lines) + 1);
  for I := System.Length(FBlocks[LBlock].Lines) - System.Length(ALines) + 1 to
    System.Length(FBlocks[LBlock].Lines) do
    FBlocks[LBlock].RowOffsets[I] := FBlocks[LBlock].RowOffsets[I - 1] +
      WrappedRowCount(FBlocks[LBlock].Lines[I - 1], FLayout.WrapWidth,
        NoWrapAt(FBlocks[LBlock], I - 1));
  Inc(FBlocks[LBlock].RowCount, LAdded);
  FLayout.ShiftOffsets(LBlock, FBlocks);
  FLayout.IncTotal(LAdded);
end;

function TScrollbackModel.FindBlockForRow(AViewRow0: Int64;
  out ABlock, AWithinRow: Integer): Boolean;
begin
  Result := FLayout.FindBlockForRow(AViewRow0, FBlocks, ABlock, AWithinRow);
end;

function TScrollbackModel.ViewportLines(AViewRow0: Int64; AHeight: Integer;
  out ALines: array of TScrollbackViewLine): Integer;
begin
  Result := ViewportLinesFold(AViewRow0, AHeight, Default(TScrollbackFoldOptions),
    ALines, Default(TTextSelection));
end;

function TScrollbackModel.ViewportLinesFold(AViewRow0: Int64; AHeight: Integer;
  const AFold: TScrollbackFoldOptions;
  out ALines: array of TScrollbackViewLine;
  const ASelection: TTextSelection): Integer;
begin
  Result := TScrollbackViewportFacade.Build(AViewRow0, AHeight, FBlocks, FLayout, AFold, ALines, ASelection);
end;

function TScrollbackModel.StickyHeader(AViewRow0: Int64): TScrollbackViewLine;
var
  LBlock, LWithin: Integer;
begin
  Result.BlockIndex := -1;
  if not FindBlockForRow(AViewRow0, LBlock, LWithin) then
    Exit;
  if (FBlocks[LBlock].Kind = sbUser) and (LWithin = 0) then
    Exit;
  Dec(LBlock);
  while LBlock >= 0 do
  begin
    if FBlocks[LBlock].Kind = sbUser then
    begin
      Result.BlockIndex := LBlock;
      if System.Length(FBlocks[LBlock].Lines) > 0 then
        Result.Text := FBlocks[LBlock].Lines[0].Chars;
      Exit;
    end;
    Dec(LBlock);
  end;
end;

function TScrollbackModel.BlockCount: Integer;
begin
  Result := System.Length(FBlocks);
end;

function TScrollbackModel.BlockIndexForLogicalRow(
  AGlobalLogicalRow: Int64): Integer;
var
  LLo, LHi, LMid: Integer;
  LAcc: Int64;
begin
  Result := -1;
  if (AGlobalLogicalRow < 0) or
    (AGlobalLogicalRow >= LBlockLineCount(FBlocks, 0, System.Length(FBlocks))) then
    Exit;
  LLo := 0;
  LHi := System.Length(FBlocks) - 1;
  while LLo <= LHi do
  begin
    LMid := (LLo + LHi) div 2;
    LAcc := LBlockLineCount(FBlocks, 0, LMid);
    if LAcc <= AGlobalLogicalRow then
    begin
      Result := LMid;
      LLo := LMid + 1;
    end
    else
      LHi := LMid - 1;
  end;
end;

function TScrollbackModel.RowBlockIndex(AViewRow0: Int64): Integer;
var
  LWithin: Integer;
begin
  if FindBlockForRow(AViewRow0, Result, LWithin) then
    Exit;
  Result := -1;
end;

function TScrollbackModel.BlockStartRow(ABlockIndex: Integer): Int64;
begin
  Result := FLayout.BlockStartRow(ABlockIndex, FLayout.TotalRows, System.Length(FBlocks));
end;

function TScrollbackModel.ViewRowToLogicalPos(AViewRow0: Int64; ARow, AX: Integer;
  out ALogicalLine: Integer; out ACol: Integer): Boolean;
var
  LBlock, LWithin: Integer;
  LRowOff, LRow, LSeg: Integer;
  LAcc: Int64;
  I: Integer;
begin
  Result := False;
  ALogicalLine := -1;
  ACol := 0;
  if ARow < 0 then
    Exit;
  if not FindBlockForRow(AViewRow0 + ARow, LBlock, LWithin) then
    Exit;
  if LWithin >= FBlocks[LBlock].RowCount then
    Exit;
  LRowOff := 0;
  LRow := System.Length(FBlocks[LBlock].Lines) - 1;
  while LRowOff < LRow do
  begin
    LSeg := (LRowOff + LRow) div 2;
    if FBlocks[LBlock].RowOffsets[LSeg + 1] <= LWithin then
      LRowOff := LSeg + 1
    else
      LRow := LSeg;
  end;
  LAcc := 0;
  for I := 0 to LBlock - 1 do
    Inc(LAcc, System.Length(FBlocks[I].Lines));
  ALogicalLine := LAcc + LRowOff;
  ACol := (LWithin - FBlocks[LBlock].RowOffsets[LRowOff]) * FLayout.WrapWidth + AX;
  if ACol < 0 then
    ACol := 0;
  Result := True;
end;

function TScrollbackModel.LogicalLineText(ALogicalLine: Integer): string;
var
  LAcc: Int64;
  I: Integer;
begin
  Result := '';
  if (ALogicalLine < 0) or (System.Length(FBlocks) = 0) then
    Exit;
  LAcc := 0;
  for I := 0 to System.Length(FBlocks) - 1 do
  begin
    if ALogicalLine < LAcc + System.Length(FBlocks[I].Lines) then
    begin
      Result := FBlocks[I].Lines[ALogicalLine - LAcc].Chars;
      Exit;
    end;
    Inc(LAcc, System.Length(FBlocks[I].Lines));
  end;
end;

function TScrollbackModel.LogicalLineCount: Integer;
var
  I: Integer;
begin
  Result := 0;
  for I := 0 to System.Length(FBlocks) - 1 do
    Inc(Result, System.Length(FBlocks[I].Lines));
end;

function TScrollbackModel.BlockAt(AIndex: Integer): TScrollbackBlock;
begin
  Result := FBlocks[AIndex];
end;

function TScrollbackModel.TotalRows: Int64;
begin
  Result := FLayout.TotalRows;
end;

function TScrollbackModel.WrapWidth: Integer;
begin
  Result := FLayout.WrapWidth;
end;

end.
