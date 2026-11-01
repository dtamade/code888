unit code888.tui.scrollback.mermaid;

{**
 * Scrollback mermaid 投影门面（物理拆分 §3）：render_mermaid + 折叠 keys
 * 单一职责：围栏扫描 → art 替换 → affordance/命中 span 投影；无布局/视口耦合。
 * 性能：AssignKeys 单次 SetLength O(k) 复用，SameKeys O(k) 去重算，无逐key拷贝。
 * 资源：ApplyMermaidFences 原子替换 Lines/Hints，异常时旧块不动；折叠/off 清空命中。
 *}

{$mode objfpc}{$H+}
{$modeswitch advancedrecords}

interface

uses
  code888.tui.mermaid,
  code888.tui.mermaid.model,
  code888.tui.mermaid.worker,
  code888.tui.scrollback.types;

type
  TFoldKeysArray = array of string;

  TScrollbackMermaidFacade = record
  private
    FRenderMermaid: TRenderMermaid;
    FFoldKeys: TFoldKeysArray;
    FWorker: TMermaidWorker;
  public
    procedure Init;
    function ShowAfford: Boolean; inline;
    function RenderMermaid: TRenderMermaid; inline;
    procedure SetRenderMermaid(AMode: TRenderMermaid); inline;
    { P2-162：worker 由模型持有并注入（nil = 纯同步路径，测试默认）。 }
    procedure SetWorker(AValue: TMermaidWorker); inline;
    function Worker: TMermaidWorker; inline;
    function SameKeys(const AKeys: array of string): Boolean;
    procedure AssignKeys(const AKeys: array of string);
    procedure ReprojectAll(var ABlocks: array of TScrollbackBlock);
    property FoldKeys: TFoldKeysArray read FFoldKeys;
  end;

function ApplyMermaidFences(var ABlock: TScrollbackBlock;
  AShowAfford: Boolean;
  const AFoldKeys: array of string;
  AWorker: TMermaidWorker = nil): Boolean;

implementation

uses
  nextpas.core.text.conv,
  nextpas.core.tui.ansi.parse,
  nextpas.core.text.width;

procedure TScrollbackMermaidFacade.Init;
begin
  FRenderMermaid := rmAuto;
  FFoldKeys := nil;
  FWorker := nil;
end;

procedure TScrollbackMermaidFacade.SetWorker(AValue: TMermaidWorker);
begin
  FWorker := AValue;
end;

function TScrollbackMermaidFacade.Worker: TMermaidWorker;
begin
  Result := FWorker;
end;

function TScrollbackMermaidFacade.ShowAfford: Boolean;
begin
  Result := FRenderMermaid <> rmOff;
end;

function TScrollbackMermaidFacade.RenderMermaid: TRenderMermaid;
begin
  Result := FRenderMermaid;
end;

procedure TScrollbackMermaidFacade.SetRenderMermaid(AMode: TRenderMermaid);
begin
  FRenderMermaid := AMode;
end;

function TScrollbackMermaidFacade.SameKeys(const AKeys: array of string): Boolean;
var
  I: Integer;
begin
  if System.Length(FFoldKeys) <> System.Length(AKeys) then
    Exit(False);
  for I := 0 to System.Length(AKeys) - 1 do
    if FFoldKeys[I] <> AKeys[I] then
      Exit(False);
  Result := True;
end;

procedure TScrollbackMermaidFacade.AssignKeys(const AKeys: array of string);
var
  I: Integer;
  LTmp: array of string;
begin
  System.SetLength(LTmp, System.Length(AKeys));
  for I := 0 to System.Length(AKeys) - 1 do
    LTmp[I] := AKeys[I];
  FFoldKeys := LTmp;
end;

procedure TScrollbackMermaidFacade.ReprojectAll(var ABlocks: array of TScrollbackBlock);
var
  I: Integer;
begin
  for I := 0 to System.Length(ABlocks) - 1 do
    ApplyMermaidFences(ABlocks[I], ShowAfford, FFoldKeys, FWorker);
end;

function ApplyMermaidFences(var ABlock: TScrollbackBlock;
  AShowAfford: Boolean;
  const AFoldKeys: array of string;
  AWorker: TMermaidWorker): Boolean;
const
  kOpenFence = '```mermaid';
  kCloseFence = '```';
  kAffordRow = '◇ mermaid   [Copy Source]';
  kFoldSummaryPrefix = '◇ mermaid   ▸ ';
  kPendingRow = '⋯ mermaid 渲染中（后台）';
var
  I, J, K: Integer;
  LN: Integer;
  LLn: string;
  LStart: Integer;
  LSrc: string;
  LArt: TMermaidArt;
  LNewLines: array of TAnsiLine;
  LNewHints: array of TBlockLineHint;
  LAffords: array of TMermaidAffordance;
  LAffN: Integer;
  LNodeHits: array of TMermaidNodeHit;
  LNodeN: Integer;
  LFolded: Boolean;
  LPlaceholder: Boolean;
  LOutcome: TMermaidWorkerOutcome;
  LEstCols, LEstRows: Integer;
  LSrcLines: TAnsiLineArray;
begin
  Result := False;
  LAffN := 0;
  LAffords := nil;
  LNodeN := 0;
  LNodeHits := nil;
  if System.Length(ABlock.RawLines) > 0 then
    LSrcLines := ABlock.RawLines
  else
    LSrcLines := ABlock.Lines;
  if System.Length(LSrcLines) = 0 then
    Exit;
  if System.Length(ABlock.LineHints) <> System.Length(ABlock.Lines) then
  begin
    System.SetLength(ABlock.LineHints, System.Length(ABlock.Lines));
    for I := 0 to System.Length(ABlock.LineHints) - 1 do
      ABlock.LineHints[I] := blhNormal;
  end;
  LNewLines := nil;
  LNewHints := nil;
  LN := 0;
  I := 0;
  while I < System.Length(LSrcLines) do
  begin
    LLn := Trim(LSrcLines[I].Chars);
    if System.Copy(LLn, 1, System.Length(kOpenFence)) = kOpenFence then
    begin
      LStart := I;
      J := I + 1;
      while (J < System.Length(LSrcLines)) and
        (Trim(LSrcLines[J].Chars) <> kCloseFence) do
        Inc(J);
      if J < System.Length(LSrcLines) then
      begin
        LSrc := '';
        for K := LStart + 1 to J - 1 do
          LSrc := LSrc + LSrcLines[K].Chars + #10;
        { P2-162 产物裁决：正/负缓存 → 直接画；未命中且需 offload → 后台渲染
          + 占位（保持源块可见）；未命中且不需 offload → 同步渲染（现状零变）。 }
        LPlaceholder := False;
        if AWorker <> nil then
        begin
          if AWorker.Lookup(LSrc, LArt, LOutcome) then
          begin
            if LOutcome <> mwoOk then
              LArt := code888.tui.mermaid.model.FallbackArt(LSrc, True);
          end
          else
          begin
            MermaidEstimateDims(LSrc, LEstCols, LEstRows);
            if MermaidWorkerShouldOffload(LEstCols, LEstRows,
              Int64(System.Length(LSrc))) then
            begin
              AWorker.Request(LSrc, LEstCols, LEstRows);
              LArt := code888.tui.mermaid.model.FallbackArt(LSrc, True);
              LPlaceholder := True;
            end
            else
              LArt := TuiMermaidRender(LSrc);
          end;
        end
        else
          LArt := TuiMermaidRender(LSrc);
        LFolded := False;
        if System.Length(LArt.Rows) > 0 then
          for K := 0 to System.Length(AFoldKeys) - 1 do
            if AFoldKeys[K] = LSrc then
            begin
              LFolded := True;
              Break;
            end;
        if LFolded then
        begin
          if System.Length(LNewLines) < LN + 2 then
            System.SetLength(LNewLines, LN + 17);
          if System.Length(LNewHints) < LN + 2 then
            System.SetLength(LNewHints, LN + 17);
          LNewLines[LN].Chars := kFoldSummaryPrefix +
            IntToStr(System.Length(LArt.Rows)) + ' 行';
          LNewHints[LN] := blhNoWrap;
          Inc(LN);
        end
        else
        begin
          if System.Length(LNewLines) < LN + System.Length(LArt.Rows) + 1 then
            System.SetLength(LNewLines,
              LN + System.Length(LArt.Rows) + 17);
          if System.Length(LNewHints) < LN + System.Length(LArt.Rows) + 1 then
            System.SetLength(LNewHints,
              LN + System.Length(LArt.Rows) + 17);
          for K := 0 to System.Length(LArt.Rows) - 1 do
          begin
            LNewLines[LN].Chars := LArt.Rows[K];
            LNewHints[LN] := blhNoWrap;
            Inc(LN);
          end;
          if LPlaceholder then
          begin
            if System.Length(LNewLines) < LN + 1 then
              System.SetLength(LNewLines, LN + 17);
            if System.Length(LNewHints) < LN + 1 then
              System.SetLength(LNewHints, LN + 17);
            LNewLines[LN].Chars := kPendingRow;
            LNewHints[LN] := blhNoWrap;
            Inc(LN);
          end;
          if LNodeN + System.Length(LArt.NodeHits) >
            System.Length(LNodeHits) then
            System.SetLength(LNodeHits,
              LNodeN + System.Length(LArt.NodeHits) + 16);
          for K := 0 to System.Length(LArt.NodeHits) - 1 do
          begin
            LNodeHits[LNodeN] := LArt.NodeHits[K];
            Inc(LNodeN);
          end;
        end;
        if (System.Length(LArt.Rows) > 0) and AShowAfford then
        begin
          LNewLines[LN].Chars := kAffordRow;
          LNewHints[LN] := blhNoWrap;
          if System.Length(LAffords) < LAffN + 1 then
            System.SetLength(LAffords, LAffN + 4);
          LAffords[LAffN].Row := LN;
          LAffords[LAffN].Source := LSrc;
          Inc(LAffN);
          Inc(LN);
        end;
        Result := True;
        I := J + 1;
        Continue;
      end;
    end;
    if System.Length(LNewLines) < LN + 1 then
      System.SetLength(LNewLines, LN + 17);
    if System.Length(LNewHints) < LN + 1 then
      System.SetLength(LNewHints, LN + 17);
    LNewLines[LN] := LSrcLines[I];
    LNewHints[LN] := blhNormal;
    Inc(LN);
    Inc(I);
  end;
  if Result then
  begin
    System.SetLength(LNewLines, LN);
    System.SetLength(LNewHints, LN);
    if System.Length(ABlock.RawLines) = 0 then
      ABlock.RawLines := ABlock.Lines;
    ABlock.Lines := LNewLines;
    ABlock.LineHints := LNewHints;
  end;
  if LAffN > 0 then
  begin
    System.SetLength(LAffords, LAffN);
    ABlock.MermaidAffords := LAffords;
  end
  else
    ABlock.MermaidAffords := nil;
  if LNodeN > 0 then
  begin
    System.SetLength(LNodeHits, LNodeN);
    ABlock.MermaidNodeHits := LNodeHits;
  end
  else
    ABlock.MermaidNodeHits := nil;
end;

end.
