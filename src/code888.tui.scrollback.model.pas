unit code888.tui.scrollback.model;

{**
 * 虚拟 scrollback 模型（M13 S4）— Model 薄编排。
 * 自 scrollback.pas 剥离：类型/布局/mermaid/视口/投影由 types/layout/
 * mermaid/viewport/projection 承载；本单元仅做 Model 编排委托。
 * scrollback.pas 转为兼容转发壳（TScrollbackModel 别名 + Create 别名）。
 * 分层：render 经本单元拿模型类型；本单元不引 render（单向，消循环）。
 *
 * M-P2S 留存窗（R-standalone M；拒 codex 覆盖式 compaction、拒 grok 有界
 * journal Full 错、拒 opencode 上下文超限才 compact：本窗只管渲染模型内存，
 * 真源 `events.jsonl` 永不动——窗外块丢弃即忘，恢复走会话真源重建）：
 * `SetRetainBlocks(0)` = 不限（默认，零行为变化）；>0 即最多保留尾部 N 块，
 * 超量从头丢弃（快照/流尾/行追加三入口同语义）；`RetainedDropped` 累计丢弃
 * 块数（可观测窗是否生效）；`IsRetaining` 判窗开否。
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
  code888.tui.scrollback.layout,
  code888.tui.scrollback.mermaid,
  code888.tui.scrollback.projection;

type
  TScrollbackModel = class
  private
    FBlocks: TScrollbackBlockArray;
    FLayout: TScrollbackLayout;
    FGen: Int64;
    { E3-T3 W2a：视口内容修订（每次可能改变视口行的变更 +1；与 Generation
      解耦——尾部追加不增 Generation（滞留映射继续有效），但会改变视口行，
      渲染器视图缓存必须按本值失效）。 }
    FRev: Int64;
    FMermaid: TScrollbackMermaidFacade;
    FStreamThink: string;
    FStreamTail: string;
    { M-P2S 留存窗：0=不限（默认）；>0=最多保留尾部 N 块 }
    FRetainBlocks: Integer;
    { M-P2S 累计丢弃块数（窗生效可观测；真源不动，窗外即忘） }
    FRetainedDropped: Int64;
    { 增量投影缓存收敛到 projection.TScrollbackProjCache（指纹/配置/块数前缀）；
      本类仅持有一个值语义缓存，零堆分配/零间接，前缀命中零拷贝复用。 }
    FProj: TScrollbackProjCache;
    procedure RecomputeBlockRow(ABlock: Integer);
    procedure RecomputeTotal;
    function FindBlockForRow(AViewRow0: Int64; out ABlock, AWithinRow: Integer): Boolean;
    { M-P2S 留存窗整形（快照/追加同语义，超量从头丢弃 + 世代递增） }
    procedure ApplyRetainWindow;
  public
    constructor Create; overload;
    constructor Create(const ASnap: TSessionSnapshot); overload;
    destructor Destroy; override;
    procedure ProjectSnapshot(const ASnap: TSessionSnapshot);
    procedure SetStreamTail(const AThink, AText: string);
    procedure AppendLines(AMessageId: string; const ALines: TAnsiLineArray);
    { M-P2S 留存窗整形（0=不限；>0=只留尾部 N 块；<0 即 0；丢弃累计计数） }
    procedure SetRetainBlocks(ACount: Integer);
    function RetainBlocks: Integer;
    function RetainedDropped: Int64;
    function IsRetaining: Boolean;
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
    { t13p：逻辑行 ↔ 块身份（**成对**，与 t13k 的字节↔列同一纪律：换算必须
      两向都有、且判据一致）。选区按「块号 + 块内行」锚定而不是按全局逻辑行：
      全局行在内容重排后会指向别的内容（实测换会话后同一坐标从 'ELTA' 变成
      'A8'），块内行不会。 }
    function BlockIdentityOfLogicalRow(AGlobalLogicalRow: Int64;
      out ABlockIndex, ARowInBlock: Integer): Boolean;
    function ResolveBlockRow(ABlockIndex, ARowInBlock: Integer;
      out ALogicalRow: Int64): Boolean;
    { S46 世代：全量重排（快照/换宽/mermaid 重投影/折叠键）递增；尾部追加/
      流式文本不增（上方映射不变，滞留继续有效）。 }
    function Generation: Int64;
    { E3-T3 W2a：视口内容修订（加性读口）。任何可能改变 ViewportLinesFold
      输出的变更都递增（快照重投影/尾部追加/换宽/留存窗丢弃）；渲染器以
      (Revision, Row0, Height, 列宽, 折叠指纹, 选区) 为视图缓存键，
      稳态帧零重建、零堆分配。 }
    function Revision: Int64;
  end;

implementation

uses
  code888.version,
  code888.tui.scrollback.viewport;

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
  Inc(FRev);
  FLayout.RecomputeAll(FBlocks);
end;

function TScrollbackModel.Generation: Int64;
begin
  Result := FGen;
end;

function TScrollbackModel.Revision: Int64;
begin
  Result := FRev;
end;

procedure TScrollbackModel.ProjectSnapshot(const ASnap: TSessionSnapshot);
{ 快照装配编排委托：指纹前缀增量复用 + 流尾重建见 projection；
  行度量经 layout，行渲染在 viewport，本单元不做（解耦合）。 }
begin
  ScrollbackBuildSnapshot(ASnap, FBlocks,
    FLayout, FMermaid, FProj, FStreamThink, FStreamTail, FGen);
  { 快照重投影：视口行/流尾块可能整体变化（快路径亦然）→ 视图缓存失效 }
  Inc(FRev);
  ApplyRetainWindow;
end;

{ M-P2S 留存窗整形：三入口同语义（快照/流尾 AppendLines/行追加），
  超量从头丢弃 + 世代递增（丢弃即布局失效，视口按新总量钳制）。 }
procedure TScrollbackModel.ApplyRetainWindow;
var
  LDrop, I: Integer;
begin
  if FRetainBlocks <= 0 then
    Exit;
  if System.Length(FBlocks) <= FRetainBlocks then
    Exit;
  LDrop := System.Length(FBlocks) - FRetainBlocks;
  for I := 0 to System.Length(FBlocks) - LDrop - 1 do
    FBlocks[I] := FBlocks[I + LDrop];
  System.SetLength(FBlocks, FRetainBlocks);
  Inc(FRetainedDropped, LDrop);
  Inc(FGen);
  Inc(FRev);
  FLayout.RecomputeAll(FBlocks);
end;

procedure TScrollbackModel.SetRetainBlocks(ACount: Integer);
begin
  if ACount < 0 then
    ACount := 0;
  if FRetainBlocks = ACount then
    Exit;
  FRetainBlocks := ACount;
  ApplyRetainWindow;
end;

function TScrollbackModel.RetainBlocks: Integer;
begin
  Result := FRetainBlocks;
end;

function TScrollbackModel.RetainedDropped: Int64;
begin
  Result := FRetainedDropped;
end;

function TScrollbackModel.IsRetaining: Boolean;
begin
  Result := FRetainBlocks > 0;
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
  { E3-T3 W2a：尾部追加改变视口行（不动 Generation，滞留映射继续有效） }
  Inc(FRev);
  { M-P2S：行追加同窗（新块把旧块挤出窗即忘；真源重建走 ProjectSnapshot） }
  ApplyRetainWindow;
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

function TScrollbackModel.BlockIdentityOfLogicalRow(
  AGlobalLogicalRow: Int64; out ABlockIndex, ARowInBlock: Integer): Boolean;
var
  LBase: Int64;
begin
  ABlockIndex := -1;
  ARowInBlock := 0;
  if (AGlobalLogicalRow < 0) or
     (AGlobalLogicalRow >= ScrollbackLogicalCount(FBlocks)) then
    Exit(False);
  ABlockIndex := ScrollBackBlockForLogical(FBlocks, AGlobalLogicalRow);
  if (ABlockIndex < 0) or (ABlockIndex >= System.Length(FBlocks)) then
  begin
    ABlockIndex := -1;
    Exit(False);
  end;
  LBase := ScrollbackLogicalBase(FBlocks, ABlockIndex);
  ARowInBlock := AGlobalLogicalRow - LBase;
  Result := True;
end;

function TScrollbackModel.ResolveBlockRow(ABlockIndex, ARowInBlock: Integer;
  out ALogicalRow: Int64): Boolean;
begin
  ALogicalRow := 0;
  Result := False;
  if (ARowInBlock < 0) or (ABlockIndex < 0) or
     (ABlockIndex >= System.Length(FBlocks)) then
    Exit;
  ALogicalRow := ScrollbackLogicalBase(FBlocks, ABlockIndex) + ARowInBlock;
  { **必须再验「解算出来的行仍属本块」**，不能只看全局行数上界：块被折叠后
    行数变少，块内行号会越出本块、落进**后面的块**——只判上界会把选区悄悄
    挪到别的块上，那比「重锚失败、整条清掉」更坏（用户看到高亮画在一段
    完全无关的文字上）。本函数是 `BlockIdentityOfLogicalRow` 的逆，两边
    必须成对且判据一致：那边用 `ScrollBackBlockForLogical` 定位，这边用
    同一个函数反查。 }
  Result := ScrollBackBlockForLogical(FBlocks, ALogicalRow) = ABlockIndex;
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
