unit code888.tui.scrollback;

{**
 * 虚拟 scrollback 编排（M13 S4）— Model 薄编排。
 * 类型/布局/mermaid/视口/投影由 types/layout/mermaid/viewport/projection 承载；
 * 本单元仅做 Model 编排委托（快照装配/视口/逻辑映射均委托），不做行渲染与投影实现。
 * 会话类型经 code888.session 门面（B113 门面唯一入口）。
 * 视口/types 纯函数不经本单元转发（单源见 viewport/types，新代码直用子门面）；
 * 仅 projection 四垫片保留（tree/test 经本单元取单源，deprecated 指路迁移）。
 *}

{$mode objfpc}{$H+}
{$modeswitch advancedrecords}

interface

uses
  nextpas.core.base,
  nextpas.core.tui.base,
  nextpas.core.tui.ansi.parse,
  code888.protocol,
  code888.session,
  code888.tui.selection,
  code888.tui.scrollback.types,
  { 私有编排状态（FLayout/FMermaid 值语义组合，零堆分配/零间接）；
    公开签名仅经 types/protocol/session/selection 窄面，
    图片/视口/版本实现细节收敛到 implementation（消消费者全子树拖入）。 }
  code888.tui.scrollback.layout,
  code888.tui.scrollback.mermaid,
  code888.tui.scrollback.projection;

type
  TScrollbackModel = class
  private
    FBlocks: TScrollbackBlockArray;
    FLayout: TScrollbackLayout;
    FGen: Int64;
    FMermaid: TScrollbackMermaidFacade;
    FStreamThink: string;
    FStreamTail: string;
    { 增量投影缓存收敛到 projection.TScrollbackProjCache（指纹/配置/块数前缀）；
      本类仅持有一个值语义缓存，零堆分配/零间接，前缀命中零拷贝复用。 }
    FProj: TScrollbackProjCache;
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

procedure ProjectMessage(const ASnap: TSessionSnapshot; AIndex: Integer;
  AWrapWidth: Integer;
  var ABlocks: TScrollbackBlockArray; var ACount: Integer;
  AShowAfford: Boolean;
  const AFoldKeys: array of string); deprecated 'use projection.ProjectMessage';
function MessageBlockCount(const AMsg: TMessage): Integer;
  deprecated 'use projection.MessageBlockCount';
{ viewport/types 纯函数单源见子门面（本单元不转发，新代码直用 types/viewport）。 }

{ B18：git 状态字形（表序即 kinds 全集；unknown 回 '?' 沿用旧观感，见测试） }
function StatusGlyph(const AKind: string): Char;
  deprecated 'use projection.StatusGlyph';
function StatusIsChanged(const AKind: string): Boolean;
  deprecated 'use projection.StatusIsChanged';

implementation

uses
  { 实现细节：视口装配/默认宽度仅本层编排直调，
    不经 interface 传播（窄接口，消全子树拖入）。 }
  code888.version,
  code888.tui.scrollback.viewport;

{ 兼容垫片见 projection（单源，零拷贝透传；视口/types 不经本单元转发）。 }

{ Projection helpers 见 projection（零拷贝复用，消重复实现）。 }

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

{ 兼容垫片：单源见 projection（const/var 透传，串引用+1零拷贝；新代码直用 projection）。 }
function MessageBlockCount(const AMsg: TMessage): Integer;
begin
  Result := code888.tui.scrollback.projection.MessageBlockCount(AMsg);
end;

{ 投影实现见 projection（ToolUse 索引/结果物化/指纹，零拷贝复用）。 }

function StatusGlyph(const AKind: string): Char;
begin
  Result := code888.tui.scrollback.projection.StatusGlyph(AKind);
end;

function StatusIsChanged(const AKind: string): Boolean;
begin
  Result := code888.tui.scrollback.projection.StatusIsChanged(AKind);
end;

{ BuildToolResultBody 见 projection（结果物化，摘要恒首行）。 }

{ 单消息投影见 projection（索引二分复用，批内零全量扫描）。 }

procedure ProjectMessage(const ASnap: TSessionSnapshot; AIndex: Integer;
  AWrapWidth: Integer;
  var ABlocks: TScrollbackBlockArray; var ACount: Integer;
  AShowAfford: Boolean;
  const AFoldKeys: array of string);
begin
  code888.tui.scrollback.projection.ProjectMessage(ASnap, AIndex, AWrapWidth,
    ABlocks, ACount, AShowAfford, AFoldKeys);
end;

procedure TScrollbackModel.ProjectSnapshot(const ASnap: TSessionSnapshot);
{ 快照装配编排委托：指纹前缀增量复用 + 流尾重建见 projection；
  行度量经 layout，行渲染在 viewport，本单元不做（解耦合）。 }
begin
  ScrollbackBuildSnapshot(ASnap, FBlocks,
    FLayout, FMermaid, FProj, FStreamThink, FStreamTail, FGen);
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
begin
  Result := ScrollBackBlockForLogical(
    FBlocks, AGlobalLogicalRow);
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
begin
  Result := ScrollBackViewToLogical(
    FBlocks, FLayout, AViewRow0, ARow, AX, ALogicalLine, ACol);
end;

function TScrollbackModel.LogicalLineText(ALogicalLine: Integer): string;
begin
  Result := ScrollBackLogicalText(
    FBlocks, ALogicalLine);
end;

function TScrollbackModel.LogicalLineCount: Integer;
begin
  Result := ScrollBackLogicalCount(FBlocks);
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
