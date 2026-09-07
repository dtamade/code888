unit code888.tui.scrollback;

{**
 * 虚拟 scrollback 视图模型（M13 S4）— 物理拆分后门面聚合。
 * 块类型/常量来自 code888.tui.scrollback.types；
 * 布局/投影/视口分别由 layout/mermaid/viewport 独立单元承载。
 * 本单元保留 Model/投影编排（含 git 状态字形映射）。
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

procedure ProjectMessage(const ASnap: TSessionSnapshot; AIndex: Integer;
  AWrapWidth: Integer;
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

{ B18：git 状态字形（表序即 kinds 全集；unknown 回 '?' 沿用旧观感，见测试） }
function StatusGlyph(const AKind: string): Char;
function StatusIsChanged(const AKind: string): Boolean;

implementation

uses
  nextpas.core.text.width,
  nextpas.core.json,
  nextpas.core.json.value,
  nextpas.core.json.types;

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

{ D5 类型化工具结果：Id 配对 + 摘要前插 + JSON 物化。
  摘要恒首行 → 既有折叠预算（ToolResultRows）天然保留摘要 + 头部原文；
  trbJson 运行空块今日不可见（PushBlock 弃空），物化后顺带对齐
  MessageBlockCount（树 span 既有 1 块假设不再漂移）。
  工具名字面量对照 code888.tools.base 注册表（tui 不依赖 tools 模块）。 }

const
  kToolSummaryWidth = 120;      { 摘要显示列宽上限（CJK 簇边界截断 + …） }
  kToolPreviewMaxLines = 2000;  { 物化预览行上限（对齐工具侧截断量级） }

function FindPairedToolUse(const ASnap: TSessionSnapshot;
  const AResultId: string; out AName: string;
  out AInput: TOwnedJson): Boolean;
var
  I, J: Integer;
begin
  Result := False;
  AName := '';
  AInput := '';
  if AResultId = '' then
    Exit;
  for I := 0 to System.Length(ASnap.Messages) - 1 do
    for J := 0 to System.Length(ASnap.Messages[I].Parts) - 1 do
      if (ASnap.Messages[I].Parts[J].Kind = pkToolUse) and
        (ASnap.Messages[I].Parts[J].ToolUse.Id = AResultId) then
      begin
        AName := ASnap.Messages[I].Parts[J].ToolUse.Name;
        AInput := ASnap.Messages[I].Parts[J].ToolUse.Input;
        Exit(True);
      end;
end;

function ToolInputStr(const AInput: TOwnedJson; const AKey: string): string;
var
  LDoc: IJsonDocument;
  LRoot: TJsonValue;
begin
  Result := '';
  if AInput = '' then
    Exit;
  LDoc := nil;
  if not TryJsonParse(string(AInput), LDoc) then
    Exit;
  if (LDoc = nil) or LDoc.HasError then
    Exit;
  LRoot := LDoc.Root;
  if not LRoot.IsObject then
    Exit;
  Result := JsonStrField(LRoot, AKey, '');
end;

{ 首句 + 列宽封顶（换行/句号截断；超宽 CJK 安全截断 + …） }
function CapSummary(const S: string): string;
var
  LCut: Integer;
begin
  Result := S;
  LCut := System.Pos(#10, Result);
  if LCut > 0 then
    Result := System.Copy(Result, 1, LCut - 1);
  LCut := System.Pos('。', Result);
  if LCut > 0 then
    Result := System.Copy(Result, 1, LCut - 1);
  if Integer(StringDisplayWidth(Result)) > kToolSummaryWidth then
    Result := TruncateToWidth(Result, kToolSummaryWidth) + '…';
end;

type
  TStatusGlyphMap = record
    Kind: string;
    Glyph: Char;
    Changed: Boolean;
  end;

const
  StatusGlyphMap: array[0..7] of TStatusGlyphMap = (
    (Kind: 'none'; Glyph: ' '; Changed: False),
    (Kind: 'new'; Glyph: '?'; Changed: False),
    (Kind: 'modified'; Glyph: 'M'; Changed: True),
    (Kind: 'deleted'; Glyph: 'D'; Changed: True),
    (Kind: 'renamed'; Glyph: 'R'; Changed: True),
    (Kind: 'typechange'; Glyph: 'T'; Changed: True),
    (Kind: 'conflicted'; Glyph: 'U'; Changed: True),
    (Kind: 'ignored'; Glyph: '!'; Changed: False)
  );

function StatusGlyph(const AKind: string): Char;
var
  I: Integer;
begin
  for I := 0 to High(StatusGlyphMap) do
    if StatusGlyphMap[I].Kind = AKind then
      Exit(StatusGlyphMap[I].Glyph);
  Result := '?';
end;

function StatusIsChanged(const AKind: string): Boolean;
var
  I: Integer;
begin
  for I := 0 to High(StatusGlyphMap) do
    if StatusGlyphMap[I].Kind = AKind then
      Exit(StatusGlyphMap[I].Changed);
  Result := False;
end;

{ 结果块正文 + 摘要：body 顺序 = 摘要语义行（物化预览/清单/原文），
  调用方把摘要置 Lines[0]。正文超限统一截尾 + … marker。 }
procedure BuildToolResultBody(const ARes: TToolResult; const AUseName: string;
  const AUseInput: TOwnedJson; out ASummary: string;
  var ABody: TAnsiLineArray);

  procedure AppendLine(const S: string);
  begin
    System.SetLength(ABody, System.Length(ABody) + 1);
    ABody[System.High(ABody)].Chars := S;
  end;

  procedure AppendText(const S: string);
  var
    LTmp: TAnsiLineArray;
    I: Integer;
  begin
    LTmp := nil;
    SplitIntoLines(S, LTmp);
    for I := 0 to System.Length(LTmp) - 1 do
      AppendLine(LTmp[I].Chars);
  end;

  procedure AppendParsed(const S: string);
  var
    LParsed: TAnsiLineArray;
    I: Integer;
  begin
    if S = '' then
      Exit;
    LParsed := ParseAnsiLines(S, TStyle.Default, TAnsiParseOptions.Create);
    for I := 0 to System.Length(LParsed) - 1 do
    begin
      System.SetLength(ABody, System.Length(ABody) + 1);
      ABody[System.High(ABody)] := LParsed[I];
    end;
  end;

  function InputStr(const AKey: string): string;
  begin
    Result := ToolInputStr(AUseInput, AKey);
  end;

  function JsonRoot(out ADoc: IJsonDocument): TJsonValue;
  begin
    Result := Default(TJsonValue);
    ADoc := nil;
    if ARes.Output = '' then
      Exit;
    if not TryJsonParse(string(ARes.Output), ADoc) then
    begin
      ADoc := nil;
      Exit;
    end;
    if (ADoc = nil) or ADoc.HasError then
    begin
      ADoc := nil;
      Exit;
    end;
    Result := ADoc.Root;
  end;

  procedure BuildListDir(const APath: string);
  var
    LDoc: IJsonDocument;
    LRoot, LItem: TJsonValue;
    I, N: Integer;
  begin
    LRoot := JsonRoot(LDoc);
    N := 0;
    if LRoot.IsArray then
    begin
      N := Integer(LRoot.ArrayLen);
      for I := 0 to N - 1 do
      begin
        LItem := LRoot.ArrayGet(I);
        if LItem.AsStr.ToString <> '' then
          AppendLine(LItem.AsStr.ToString);
      end;
    end;
    if APath = '' then
      ASummary := 'List · ' + IntToStr(N) + ' entries'
    else
      ASummary := 'List ' + APath + ' · ' + IntToStr(N) + ' entries';
  end;

  procedure BuildGitStatus;
  var
    LDoc: IJsonDocument;
    LRoot, LEntry: TJsonValue;
    I, N, LMod, LNew: Integer;
    LPath, LIdx, LWd: string;
  begin
    LRoot := JsonRoot(LDoc);
    N := 0;
    LMod := 0;
    LNew := 0;
    if LRoot.IsArray then
    begin
      N := Integer(LRoot.ArrayLen);
      for I := 0 to N - 1 do
      begin
        LEntry := LRoot.ArrayGet(I);
        LPath := JsonStrField(LEntry, 'path', '');
        LIdx := JsonStrField(LEntry, 'index', 'none');
        LWd := JsonStrField(LEntry, 'workdir', 'none');
        if StatusIsChanged(LIdx) or StatusIsChanged(LWd) then
          Inc(LMod);
        if (LIdx = 'new') or (LWd = 'new') then
          Inc(LNew);
        AppendLine(StatusGlyph(LIdx) + StatusGlyph(LWd) + ' ' + LPath);
      end;
    end;
    ASummary := 'Git status · ' + IntToStr(LMod) + ' modified · ' +
      IntToStr(LNew) + ' untracked';
  end;

  procedure BuildGitDiff(const ARef: string);
  var
    LDoc: IJsonDocument;
    LRoot, LHunk, LLine: TJsonValue;
    I, J, H, LAdd, LDel: Integer;
    LS: string;
  begin
    LRoot := JsonRoot(LDoc);
    H := 0;
    LAdd := 0;
    LDel := 0;
    if LRoot.IsArray then
    begin
      H := Integer(LRoot.ArrayLen);
      for I := 0 to H - 1 do
      begin
        LHunk := LRoot.ArrayGet(I);
        LS := JsonStrField(LHunk, 'header', '');
        if LS = '' then
          LS := '@@ -' + IntToStr(JsonIntField(LHunk, 'old_start', 0)) +
            ',' + IntToStr(JsonIntField(LHunk, 'old_count', 0)) + ' +' +
            IntToStr(JsonIntField(LHunk, 'new_start', 0)) + ',' +
            IntToStr(JsonIntField(LHunk, 'new_count', 0)) + ' @@';
        AppendLine(LS);
        LLine := LHunk.ObjectGet('lines');
        if LLine.IsArray then
          for J := 0 to Integer(LLine.ArrayLen) - 1 do
          begin
            LS := LLine.ArrayGet(J).AsStr.ToString;
            if (System.Copy(LS, 1, 1) = '+') and
              (System.Copy(LS, 1, 3) <> '+++') then
              Inc(LAdd)
            else if (System.Copy(LS, 1, 1) = '-') and
              (System.Copy(LS, 1, 3) <> '---') then
              Inc(LDel);
            AppendLine(LS);
          end;
      end;
    end;
    if ARef = '' then
      ASummary := 'Diff · ' + IntToStr(H) + ' hunks · +' +
        IntToStr(LAdd) + '/-' + IntToStr(LDel)
    else
      ASummary := 'Diff ' + ARef + ' · ' + IntToStr(H) + ' hunks · +' +
        IntToStr(LAdd) + '/-' + IntToStr(LDel);
  end;

  procedure BuildTodo(const AInput: TOwnedJson; const ARaw: string);
  var
    LDoc: IJsonDocument;
    LRoot, LItems, LItem: TJsonValue;
    I, N, LDONE: Integer;
    LContent, LStatus: string;
  begin
    LDONE := 0;
    N := 0;
    LDoc := nil;
    if (AInput <> '') and TryJsonParse(string(AInput), LDoc) and
      (LDoc <> nil) and (not LDoc.HasError) then
    begin
      LRoot := LDoc.Root;
      if LRoot.IsObject then
      begin
        LItems := LRoot.ObjectGet('items');
        if LItems.IsArray then
        begin
          N := Integer(LItems.ArrayLen);
          for I := 0 to N - 1 do
          begin
            LItem := LItems.ArrayGet(I);
            LContent := JsonStrField(LItem, 'content', '');
            LStatus := JsonStrField(LItem, 'status', '');
            if LStatus = 'completed' then
            begin
              Inc(LDONE);
              AppendLine('☑ ' + LContent);
            end
            else
              AppendLine('☐ ' + LContent);
          end;
        end;
      end;
    end;
    ASummary := 'Todo ' + IntToStr(LDONE) + '/' + IntToStr(N);
    if ARaw <> '' then
      AppendText(ARaw);
  end;

  procedure BuildPlan(const AInput: TOwnedJson; const ARaw: string);
  var
    LContent: string;
  begin
    LContent := ToolInputStr(AInput, 'content');
    ASummary := 'Plan · ' + IntToStr(System.Length(LContent)) + ' bytes';
    if LContent <> '' then
      AppendText(LContent);
    if ARaw <> '' then
      AppendText(ARaw);
  end;

var
  LCmd, LPath, LFirst: string;
  LTotal, LCut: Integer;
begin
  ABody := nil;
  { 调用块沿旧式（Title 即真名；▶ 首行既有）；结果块未知工具保底原文 }
  if AUseName = '' then
  begin
    ASummary := 'Tool result';
    if not ARes.Ok then
      AppendParsed(ARes.Error)
    else if ARes.Text <> '' then
      AppendParsed(ARes.Text);
    Exit;
  end;
  if not ARes.Ok then
  begin
    { 失败：kind 由调用方置 sbError（样式/回归不动）；摘要 ✖ 首句 }
    LFirst := ARes.Error;
    LCut := System.Pos(#10, LFirst);
    if LCut > 0 then
      LFirst := System.Copy(LFirst, 1, LCut - 1);
    if LFirst = '' then
      ASummary := '✖ ' + AUseName
    else
      ASummary := CapSummary('✖ ' + AUseName + ' · ' + LFirst);
    AppendParsed(ARes.Error);
    Exit;
  end;
  if AUseName = 'ReadFile' then
  begin
    AppendParsed(ARes.Text);
    LPath := InputStr('path');
    if LPath = '' then
      ASummary := 'Read · ' + IntToStr(System.Length(ABody)) + ' lines'
    else
      ASummary := 'Read ' + LPath + ' · ' +
        IntToStr(System.Length(ABody)) + ' lines';
  end
  else if AUseName = 'WriteFile' then
  begin
    AppendParsed(ARes.Text);
    LPath := InputStr('path');
    if ARes.Text = '' then
      ASummary := '✎ Write ' + LPath
    else
      ASummary := '✎ Write ' + LPath + ' · ' + CapSummary(ARes.Text);
  end
  else if AUseName = 'Exec' then
  begin
    AppendParsed(ARes.Text);
    LCmd := InputStr('command');
    if LCmd = '' then
      LCmd := InputStr('cmd');
    if System.Length(ABody) = 0 then
      ASummary := '$ ' + LCmd
    else
      ASummary := '$ ' + LCmd + ' · ' +
        IntToStr(System.Length(ABody)) + ' lines';
    ASummary := CapSummary(ASummary);
  end
  else if AUseName = 'ListDir' then
    BuildListDir(InputStr('path'))
  else if AUseName = 'GitStatus' then
    BuildGitStatus
  else if AUseName = 'GitDiff' then
    BuildGitDiff(InputStr('ref'))
  else if AUseName = 'todo' then
    BuildTodo(AUseInput, ARes.Text)
  else if AUseName = 'plan' then
    BuildPlan(AUseInput, ARes.Text)
  else if AUseName = 'run_agent' then
  begin
    AppendParsed(ARes.Text);
    LFirst := ARes.Text;
    LCut := System.Pos(#10, LFirst);
    if LCut > 0 then
      LFirst := System.Copy(LFirst, 1, LCut - 1);
    if LFirst = '' then
      ASummary := 'Subagent'
    else
      ASummary := CapSummary('Subagent · ' + LFirst);
  end
  else
  begin
    AppendParsed(ARes.Text);
    ASummary := AUseName;
  end;
  { 预览统一截尾（上游文本已截断；JSON 物化/清单此处封顶） }
  LTotal := System.Length(ABody);
  if LTotal > kToolPreviewMaxLines then
  begin
    System.SetLength(ABody, kToolPreviewMaxLines + 1);
    ABody[kToolPreviewMaxLines].Chars :=
      '… ' + IntToStr(LTotal - kToolPreviewMaxLines) + ' more lines';
  end;
end;

procedure ProjectMessage(const ASnap: TSessionSnapshot; AIndex: Integer;
  AWrapWidth: Integer;
  var ABlocks: array of TScrollbackBlock; var ACount: Integer;
  AShowAfford: Boolean;
  const AFoldKeys: array of string);
var
  I: Integer;
  LBlk: TScrollbackBlock;
  LMixed: Boolean;
  LRunThink: Boolean;
  AMsg: TMessage;
  LPairInput: TOwnedJson;      { D5：配对调用输入（摘要/物化用） }
  LSummary: string;            { D5：结果摘要（恒 Lines[0]） }
  LBody: TAnsiLineArray;       { D5：结果正文（物化/原文） }
  LI: Integer;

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
  AMsg := ASnap.Messages[AIndex];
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
            { D5：Id 配对取工具名 + 输入（无配对保底原文）；摘要恒首行 }
            LBlk.Title := AMsg.Parts[I].ToolResult.Id;
            FindPairedToolUse(ASnap, AMsg.Parts[I].ToolResult.Id,
              LBlk.ToolName, LPairInput);
            BuildToolResultBody(AMsg.Parts[I].ToolResult, LBlk.ToolName,
              LPairInput, LSummary, LBody);
            if not AMsg.Parts[I].ToolResult.Ok then
              LBlk.Kind := sbError;
            System.SetLength(LBlk.Lines, System.Length(LBody) + 1);
            LBlk.Lines[0].Chars := LSummary;
            for LI := 0 to System.Length(LBody) - 1 do
              LBlk.Lines[LI + 1] := LBody[LI];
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
    ProjectMessage(ASnap, I, FLayout.WrapWidth, FBlocks, LCount,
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
