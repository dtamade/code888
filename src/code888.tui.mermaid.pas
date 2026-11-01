unit code888.tui.mermaid;

{**
 * 刀 24 — 消息流 mermaid 渲染面：` ```mermaid ` 围栏 → Unicode 盒绘图
 * art（纯函数，无 IO、无状态、禁 RTL）。
 *
 * 图型范围（锚 grok-build xai-grok-markdown mermaid.rs 首版 + 刀 25/刀 60 扩展）：
 *   graph/flowchart、sequenceDiagram、stateDiagram、classDiagram、erDiagram、pie；
 * 不支持的图型 / 解析失败 / 超限 → 源码落框 fallback（锚 grok）。
 * 盒绘图按内部 kMermaidMaxWidth 渲染，超宽 → TooWide（调用方降级）。
 *
 * 数据流：源文本 → 解析器（graph/state/sequence）→ layout（rank +
 * barycenter + 网格布线 / 参与者列）→ Canvas 掩码盒绘 → 行数组。
 *
 * K4.1 首刀拆分：本单元退为薄门面（类型/常量/公开入口 relay + 单元装配），
 * 实现逐字搬移至 model/graph/canvas/layout/draw/render 六簇，零逻辑改动。
 * 门面存续理由：保 128 处测试引用 + 2 消费单元（scrollback.mermaid/types）
 * 零改；类型别名供外部 Tanpa 重写 uses 链。
 *
 * G15：relay 门面保留（书面保留，见 docs/tui/forwarding-ruling.md G15-4）。
 * 测试迁移后删除路径（本刀不动引用，只立计划）：
 * - 现状：tests/tui/test_mermaid.lpr 约 133 处 relay 入口引用 +
 *   tests/tui/test_loop.lpr 约 18 处 mermaid 提及（`grep -c` 实测，remediation
 *   128 为约数）；src 消费 2 单元（scrollback.mermaid/types）。
 * - 分批：B1 测试先迁子单元直引（test_mermaid 按簇分批：model→graph→canvas→
 *   layout→draw→render，一簇一提交）；B2 src 2 消费单元改直引子单元；
 *   B3 门面删 relay 留类型别名一轮（deprecated）；B4 删文件（`ls` 计数 -1，
 *   同步 G16 allowlist 登记）。每批 `make test-tui` 绿 + 双 guard 绿。
 *}

{$mode objfpc}{$H+}{$modeswitch advancedrecords}

interface

uses
  nextpas.core.base,
  code888.version,
  code888.tui.mermaid.model,
  code888.tui.mermaid.graph,
  code888.tui.mermaid.canvas,
  code888.tui.mermaid.layout,
  code888.tui.mermaid.draw,
  code888.tui.mermaid.render;

type
  TMermaidKind = code888.tui.mermaid.model.TMermaidKind;
  TMermaidShape = code888.tui.mermaid.model.TMermaidShape;
  TMermaidLineKind = code888.tui.mermaid.model.TMermaidLineKind;
  TMermaidHead = code888.tui.mermaid.model.TMermaidHead;
  TMermaidDir = code888.tui.mermaid.model.TMermaidDir;
  TMermaidGroup = code888.tui.mermaid.model.TMermaidGroup;
  TMermaidRows = code888.tui.mermaid.model.TMermaidRows;
  TMermaidChambers = code888.tui.mermaid.model.TMermaidChambers;
  TMermaidNode = code888.tui.mermaid.model.TMermaidNode;
  TMermaidEdge = code888.tui.mermaid.model.TMermaidEdge;
  TBackSpan = code888.tui.mermaid.model.TBackSpan;
  TMermaidGraph = code888.tui.mermaid.model.TMermaidGraph;
  TMermaidSeqAnchor = code888.tui.mermaid.model.TMermaidSeqAnchor;
  TMermaidSeqItemKind = code888.tui.mermaid.model.TMermaidSeqItemKind;
  TMermaidSeqItem = code888.tui.mermaid.model.TMermaidSeqItem;
  TMermaidSequence = code888.tui.mermaid.model.TMermaidSequence;
  TMermaidPieSlice = code888.tui.mermaid.model.TMermaidPieSlice;
  TMermaidPie = code888.tui.mermaid.model.TMermaidPie;
  TMermaidNodeHit = code888.tui.mermaid.model.TMermaidNodeHit;
  TNodeHitArray = code888.tui.mermaid.model.TNodeHitArray;
  TMermaidArt = code888.tui.mermaid.model.TMermaidArt;
  TCanvas = code888.tui.mermaid.canvas.TCanvas;
  TGroups = code888.tui.mermaid.layout.TGroups;
  TGroupChain = code888.tui.mermaid.layout.TGroupChain;

const
  kMermaidMaxWidth = CODE888_MERMAID_MAX_WIDTH;
  kMermaidLabelWidth = CODE888_MERMAID_LABEL_WIDTH;
  kMermaidLabelLines = CODE888_MERMAID_LABEL_LINES;
  kMermaidMaxNodes = CODE888_MERMAID_MAX_NODES;
  kMermaidMaxEdges = CODE888_MERMAID_MAX_EDGES;
  kMermaidMaxCells = CODE888_MERMAID_MAX_CELLS;
  RM_FRAME_TL = CODE888_TUI_MERMAID_FRAME_TL; RM_FRAME_TR = CODE888_TUI_MERMAID_FRAME_TR;
  RM_FRAME_BL = CODE888_TUI_MERMAID_FRAME_BL; RM_FRAME_BR = CODE888_TUI_MERMAID_FRAME_BR;
  RM_FRAME_H = CODE888_TUI_MERMAID_FRAME_H; RM_FRAME_V = CODE888_TUI_MERMAID_FRAME_V;
  kbU = CODE888_TUI_MERMAID_BIT_U; kbD = CODE888_TUI_MERMAID_BIT_D;
  kbL = CODE888_TUI_MERMAID_BIT_L; kbR = CODE888_TUI_MERMAID_BIT_R;

const
  { K4.1：枚举值 relay（类型别名不带枚举标识入域；门面逐值常量转出，
    测试与调用方零改；值与 model 单元同源）。 }
  mkGraph = code888.tui.mermaid.model.mkGraph;
  mkSequence = code888.tui.mermaid.model.mkSequence;
  mkState = code888.tui.mermaid.model.mkState;
  mkClass = code888.tui.mermaid.model.mkClass;
  mkEr = code888.tui.mermaid.model.mkEr;
  mkPie = code888.tui.mermaid.model.mkPie;
  mkOther = code888.tui.mermaid.model.mkOther;
  msBox = code888.tui.mermaid.model.msBox;
  msRound = code888.tui.mermaid.model.msRound;
  msDiamond = code888.tui.mermaid.model.msDiamond;
  msCompartment = code888.tui.mermaid.model.msCompartment;
  mlSolid = code888.tui.mermaid.model.mlSolid;
  mlDashed = code888.tui.mermaid.model.mlDashed;
  mlThick = code888.tui.mermaid.model.mlThick;
  mlDotted = code888.tui.mermaid.model.mlDotted;
  mhNone = code888.tui.mermaid.model.mhNone;
  mhArrow = code888.tui.mermaid.model.mhArrow;
  mhOpen = code888.tui.mermaid.model.mhOpen;
  mhTriangle = code888.tui.mermaid.model.mhTriangle;
  mhDiamondFill = code888.tui.mermaid.model.mhDiamondFill;
  mhDiamondOpen = code888.tui.mermaid.model.mhDiamondOpen;
  mdTD = code888.tui.mermaid.model.mdTD;
  mdBT = code888.tui.mermaid.model.mdBT;
  mdLR = code888.tui.mermaid.model.mdLR;
  mdRL = code888.tui.mermaid.model.mdRL;
  msaOver = code888.tui.mermaid.model.msaOver;
  msaLeft = code888.tui.mermaid.model.msaLeft;
  msaRight = code888.tui.mermaid.model.msaRight;
  msiMessage = code888.tui.mermaid.model.msiMessage;
  msiNote = code888.tui.mermaid.model.msiNote;
  msiDivider = code888.tui.mermaid.model.msiDivider;

function CollectNodeHits(const G: TMermaidGraph): TNodeHitArray;
function TuiMermaidRender(const ASrc: string): TMermaidArt;
function TuiMermaidKindOf(const ALine: string): TMermaidKind;
function SplitSrcLines(const S: string): TStringArray;
function DecodeEntities(const S: string): string;
function ParseGraph(const ASrc: string; out G: TMermaidGraph): Boolean;
function IsDotted(const AK: TMermaidLineKind): Boolean; inline;
function NodeIndex(var G: TMermaidGraph; const AId: string;
  AGroup: Integer): Integer;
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
function WrapCaption(const ACaption: string): TMermaidRows;
procedure ComputeRanks(var G: TMermaidGraph);
procedure BarycenterSort(const G: TMermaidGraph;
  var AByRank: TGroups);
procedure NodeSizes(var G: TMermaidGraph);
function HeadGlyph(AHead: TMermaidHead; ADir: TMermaidDir;
  AFromEnd: Boolean): string;
procedure GroupChain(const G: TMermaidGraph; AGroup: Integer;
  var AChain: TGroupChain);
function EdgeAnchorGroup(const G: TMermaidGraph; AFrom, ATo: Integer;
  AFromSide: Boolean): Integer;
function BackAnchorGroup(const G: TMermaidGraph; AFrom, ATo: Integer;
  AFromSide: Boolean): Integer;
procedure GroupRect(const G: TMermaidGraph; AGroup: Integer;
  out ALeft, ARight: Integer; out ATop, ABottom: Integer);
procedure ResolveClusterOverlaps(var G: TMermaidGraph);
procedure DrawBox(var C: TCanvas; const AN: TMermaidNode);
procedure DrawGroupBoxes(var C: TCanvas; const G: TMermaidGraph);
function IsBackEdge(const G: TMermaidGraph; AFrom, ATo: Integer): Boolean;
procedure DrawSelfLoop(var C: TCanvas; const G: TMermaidGraph;
  E: Integer);
procedure DrawEdgesTd(var C: TCanvas; const G: TMermaidGraph);
procedure DrawEdgesLr(var C: TCanvas; const G: TMermaidGraph);
function AssignBackLanes(var G: TMermaidGraph): Integer;
function LayoutFlowchart(var G: TMermaidGraph; var C: TCanvas): Boolean;
procedure ParseClass(const ASrc: string; out G: TMermaidGraph);
procedure ParseEr(const ASrc: string; out G: TMermaidGraph);
function StripStateId(const S: string): string;
procedure ParseState(const ASrc: string; out G: TMermaidGraph);
function SeqParticipant(var Q: TMermaidSequence; const AId: string;
  const ALabel: string): Integer;
procedure ParseSequence(const ASrc: string; out Q: TMermaidSequence);
function LayoutSequence(const Q: TMermaidSequence; var C: TCanvas): Boolean;
function ParsePie(const ASrc: string; out P: TMermaidPie): Boolean;
function FormatPieRow(const ACap: string; AWidth: Integer; const ABar, APct: string;
  AShowData: Boolean; AValue: Double): string;
function BuildPieRows(const P: TMermaidPie; out ARows: TStringArray): Boolean;
function TuiMermaidLimitsOk(ACols, ARows: Integer): Boolean;
function TuiMermaidRowsLimitsOk(const ARows: array of string): Boolean;
{ U2 后台 worker 决策纯面（只读决策，不改执行路径；同步路径保留为回退）。 }
function MermaidWorkerShouldOffload(ACols, ARows: Integer;
  ASrcBytes: Int64): Boolean;
function MermaidWorkerTimeoutMs(ACols, ARows: Integer): Integer;
function MermaidInputRefused(ACols, ARows: Integer): Boolean;
{ G25 执行协议纯面（只冻协议常量，不改执行路径；真 worker 仍书面 defer，
  见 CONTRACT §38 与 docs/tui/mermaid-worker-ruling.md）。 }
function MermaidWorkerExecNewProcessGroup: Boolean;
function MermaidWorkerExecMaxOutputBytes: Int64;
{ 源维度估计（offload 判定与超时档共用的唯一单源）：非空有效行的最大显示宽
  （按 kMermaidMaxWidth 封顶）与有效行数；空源/全注释 = 0/0。 }
procedure MermaidEstimateDims(const ASrc: string; out ACols, ARows: Integer);

implementation

uses
  nextpas.core.text.width;

function CollectNodeHits(const G: TMermaidGraph): TNodeHitArray;
begin
  Result := code888.tui.mermaid.layout.CollectNodeHits(G);
end;

function TuiMermaidRender(const ASrc: string): TMermaidArt;
var
  LEff, LMaxW: Integer;
begin
  if ASrc <> '' then
  begin
    MermaidEstimateDims(ASrc, LMaxW, LEff);
    if (LEff > 0) and (LMaxW > 0) then
      if MermaidWorkerShouldOffload(LMaxW, LEff,
        Int64(System.Length(ASrc))) then
        Exit(code888.tui.mermaid.model.FallbackArt(ASrc, True));
  end;
  Result := code888.tui.mermaid.render.TuiMermaidRender(ASrc);
end;

procedure MermaidEstimateDims(const ASrc: string; out ACols, ARows: Integer);
var
  LLines: TStringArray;
  I, LW: Integer;
begin
  ACols := 0;
  ARows := 0;
  if ASrc = '' then
    Exit;
  { 源行按显示列估计，单行以画布宽封顶：标签截断至 kMermaidLabelWidth，
    源行字节长无法预测列数；注释/空行零画布贡献，跳过以免误伤 }
  LLines := code888.tui.mermaid.model.SplitSrcLines(ASrc);
  for I := 0 to System.Length(LLines) - 1 do
  begin
    if code888.tui.mermaid.model.TrimStr(
      code888.tui.mermaid.model.StripComment(LLines[I])) = '' then
      Continue;
    Inc(ARows);
    LW := Integer(StringDisplayWidth(LLines[I]));
    if LW > kMermaidMaxWidth then
      LW := kMermaidMaxWidth;
    if LW > ACols then
      ACols := LW;
  end;
end;

function TuiMermaidKindOf(const ALine: string): TMermaidKind;
begin
  Result := code888.tui.mermaid.graph.TuiMermaidKindOf(ALine);
end;

function SplitSrcLines(const S: string): TStringArray;
begin
  Result := code888.tui.mermaid.model.SplitSrcLines(S);
end;

function DecodeEntities(const S: string): string;
begin
  Result := code888.tui.mermaid.model.DecodeEntities(S);
end;

function ParseGraph(const ASrc: string; out G: TMermaidGraph): Boolean;
begin
  Result := code888.tui.mermaid.graph.ParseGraph(ASrc, G);
end;

function IsDotted(const AK: TMermaidLineKind): Boolean; inline;
begin
  Result := code888.tui.mermaid.graph.IsDotted(AK);
end;

function NodeIndex(var G: TMermaidGraph; const AId: string;
  AGroup: Integer): Integer;
begin
  Result := code888.tui.mermaid.graph.NodeIndex(G, AId, AGroup);
end;

procedure CvInit(var C: TCanvas; AW, AH: Integer);
begin
  code888.tui.mermaid.canvas.CvInit(C, AW, AH);
end;

function CvIdx(const C: TCanvas; AX, AY: Integer): Integer; inline;
begin
  Result := code888.tui.mermaid.canvas.CvIdx(C, AX, AY);
end;

procedure CvSet(var C: TCanvas; AX, AY: Integer; const AText: string);
begin
  code888.tui.mermaid.canvas.CvSet(C, AX, AY, AText);
end;

procedure CvBits(var C: TCanvas; AX, AY: Integer; ABits: Byte);
begin
  code888.tui.mermaid.canvas.CvBits(C, AX, AY, ABits);
end;

procedure CvLineH(var C: TCanvas; AY, AX0, AX1: Integer);
begin
  code888.tui.mermaid.canvas.CvLineH(C, AY, AX0, AX1);
end;

procedure CvLineV(var C: TCanvas; AX, AY0, AY1: Integer);
begin
  code888.tui.mermaid.canvas.CvLineV(C, AX, AY0, AY1);
end;

function InNodeBox(const G: TMermaidGraph; AX, AY: Integer): Boolean;
begin
  Result := code888.tui.mermaid.canvas.InNodeBox(G, AX, AY);
end;

procedure CvLineHSkipBoxes(var C: TCanvas; const G: TMermaidGraph;
  AY, AX0, AX1: Integer);
begin
  code888.tui.mermaid.canvas.CvLineHSkipBoxes(C, G, AY, AX0, AX1);
end;

procedure CvLineVSkipBoxes(var C: TCanvas; const G: TMermaidGraph;
  AX, AY0, AY1: Integer);
begin
  code888.tui.mermaid.canvas.CvLineVSkipBoxes(C, G, AX, AY0, AY1);
end;

function CvToLines(var C: TCanvas): TMermaidRows;
begin
  Result := code888.tui.mermaid.canvas.CvToLines(C);
end;

function WrapCaption(const ACaption: string): TMermaidRows;
begin
  Result := code888.tui.mermaid.layout.WrapCaption(ACaption);
end;

procedure ComputeRanks(var G: TMermaidGraph);
begin
  code888.tui.mermaid.layout.ComputeRanks(G);
end;

procedure BarycenterSort(const G: TMermaidGraph;
  var AByRank: TGroups);
begin
  code888.tui.mermaid.layout.BarycenterSort(G, AByRank);
end;

procedure NodeSizes(var G: TMermaidGraph);
begin
  code888.tui.mermaid.layout.NodeSizes(G);
end;

function HeadGlyph(AHead: TMermaidHead; ADir: TMermaidDir;
  AFromEnd: Boolean): string;
begin
  Result := code888.tui.mermaid.layout.HeadGlyph(AHead, ADir, AFromEnd);
end;

procedure GroupChain(const G: TMermaidGraph; AGroup: Integer;
  var AChain: TGroupChain);
begin
  code888.tui.mermaid.layout.GroupChain(G, AGroup, AChain);
end;

function EdgeAnchorGroup(const G: TMermaidGraph; AFrom, ATo: Integer;
  AFromSide: Boolean): Integer;
begin
  Result := code888.tui.mermaid.layout.EdgeAnchorGroup(G, AFrom, ATo, AFromSide);
end;

function BackAnchorGroup(const G: TMermaidGraph; AFrom, ATo: Integer;
  AFromSide: Boolean): Integer;
begin
  Result := code888.tui.mermaid.layout.BackAnchorGroup(G, AFrom, ATo, AFromSide);
end;

procedure GroupRect(const G: TMermaidGraph; AGroup: Integer;
  out ALeft, ARight: Integer; out ATop, ABottom: Integer);
begin
  code888.tui.mermaid.layout.GroupRect(G, AGroup, ALeft, ARight, ATop, ABottom);
end;

procedure ResolveClusterOverlaps(var G: TMermaidGraph);
begin
  code888.tui.mermaid.layout.ResolveClusterOverlaps(G);
end;

procedure DrawBox(var C: TCanvas; const AN: TMermaidNode);
begin
  code888.tui.mermaid.layout.DrawBox(C, AN);
end;

procedure DrawGroupBoxes(var C: TCanvas; const G: TMermaidGraph);
begin
  code888.tui.mermaid.draw.DrawGroupBoxes(C, G);
end;

function IsBackEdge(const G: TMermaidGraph; AFrom, ATo: Integer): Boolean;
begin
  Result := code888.tui.mermaid.draw.IsBackEdge(G, AFrom, ATo);
end;

procedure DrawSelfLoop(var C: TCanvas; const G: TMermaidGraph;
  E: Integer);
begin
  code888.tui.mermaid.draw.DrawSelfLoop(C, G, E);
end;

procedure DrawEdgesTd(var C: TCanvas; const G: TMermaidGraph);
begin
  code888.tui.mermaid.draw.DrawEdgesTd(C, G);
end;

procedure DrawEdgesLr(var C: TCanvas; const G: TMermaidGraph);
begin
  code888.tui.mermaid.draw.DrawEdgesLr(C, G);
end;

function AssignBackLanes(var G: TMermaidGraph): Integer;
begin
  Result := code888.tui.mermaid.draw.AssignBackLanes(G);
end;

function LayoutFlowchart(var G: TMermaidGraph; var C: TCanvas): Boolean;
begin
  Result := code888.tui.mermaid.draw.LayoutFlowchart(G, C);
end;

procedure ParseClass(const ASrc: string; out G: TMermaidGraph);
begin
  code888.tui.mermaid.render.ParseClass(ASrc, G);
end;

procedure ParseEr(const ASrc: string; out G: TMermaidGraph);
begin
  code888.tui.mermaid.render.ParseEr(ASrc, G);
end;

function StripStateId(const S: string): string;
begin
  Result := code888.tui.mermaid.render.StripStateId(S);
end;

procedure ParseState(const ASrc: string; out G: TMermaidGraph);
begin
  code888.tui.mermaid.render.ParseState(ASrc, G);
end;

function SeqParticipant(var Q: TMermaidSequence; const AId: string;
  const ALabel: string): Integer;
begin
  Result := code888.tui.mermaid.render.SeqParticipant(Q, AId, ALabel);
end;

procedure ParseSequence(const ASrc: string; out Q: TMermaidSequence);
begin
  code888.tui.mermaid.render.ParseSequence(ASrc, Q);
end;

function LayoutSequence(const Q: TMermaidSequence; var C: TCanvas): Boolean;
begin
  Result := code888.tui.mermaid.render.LayoutSequence(Q, C);
end;

function ParsePie(const ASrc: string; out P: TMermaidPie): Boolean;
begin
  Result := code888.tui.mermaid.render.ParsePie(ASrc, P);
end;

function FormatPieRow(const ACap: string; AWidth: Integer; const ABar, APct: string;
  AShowData: Boolean; AValue: Double): string;
begin
  Result := code888.tui.mermaid.render.FormatPieRow(ACap, AWidth, ABar, APct,
    AShowData, AValue);
end;

function BuildPieRows(const P: TMermaidPie; out ARows: TStringArray): Boolean;
begin
  Result := code888.tui.mermaid.render.BuildPieRows(P, ARows);
end;

function TuiMermaidLimitsOk(ACols, ARows: Integer): Boolean;
begin
  Result := code888.tui.mermaid.render.TuiMermaidLimitsOk(ACols, ARows);
end;

function TuiMermaidRowsLimitsOk(const ARows: array of string): Boolean;
begin
  Result := code888.tui.mermaid.render.TuiMermaidRowsLimitsOk(ARows);
end;

const
  { U2 worker 单源：输入上限 64KiB（锚 grok RenderLimits::default 64*1024）；
    超时三档按像素分级（小档锚 grok RENDER_TIMEOUT 3s，大档锚 OPEN 20s，
    中档为本仓插值；分级阈值与毫秒值皆以此处为准）。 }
  kMermaidWorkerMaxSrcBytes = 64 * 1024;
  kMermaidWorkerTimeoutSmallMs = 3000;
  kMermaidWorkerTimeoutMidMs = 10000;
  kMermaidWorkerTimeoutLargeMs = 20000;
  kMermaidWorkerPixelsSmall = 2000;
  kMermaidWorkerPixelsMid = 8000;

{ 超封顶或源码超 64KiB 即 offload（封顶判据复用 TuiMermaidLimitsOk 单源）。 }
function MermaidWorkerShouldOffload(ACols, ARows: Integer;
  ASrcBytes: Int64): Boolean;
begin
  if ASrcBytes > Int64(kMermaidWorkerMaxSrcBytes) then
    Exit(True);
  Result := not TuiMermaidLimitsOk(ACols, ARows);
end;

{ 按像素档返回超时毫秒（档位单调非减；非法维度按小档预算）。 }
function MermaidWorkerTimeoutMs(ACols, ARows: Integer): Integer;
var
  LPixels: Int64;
begin
  if (ACols <= 0) or (ARows <= 0) then
    Exit(kMermaidWorkerTimeoutSmallMs);
  LPixels := Int64(ACols) * Int64(ARows);
  if LPixels <= Int64(kMermaidWorkerPixelsSmall) then
    Result := kMermaidWorkerTimeoutSmallMs
  else if LPixels <= Int64(kMermaidWorkerPixelsMid) then
    Result := kMermaidWorkerTimeoutMidMs
  else
    Result := kMermaidWorkerTimeoutLargeMs;
end;

{ 上限拒绝判据：与 TuiMermaidLimitsOk 同源（调同一单源，不复制阈值）。 }
function MermaidInputRefused(ACols, ARows: Integer): Boolean;
begin
  Result := not TuiMermaidLimitsOk(ACols, ARows);
end;

{ G25 执行协议：组回收恒开（core 超时走进程杀，析构/WaitGraceful 才走组杀；
  真 worker 子进程链见 ROADMAP P2-162）；输出上限复用 64KiB 输入单源（见上 kMermaidWorker
  MaxSrcBytes；独立子进程输出从不超同步产物上界，故不另起数值）。 }
function MermaidWorkerExecNewProcessGroup: Boolean;
begin
  Result := True;
end;

function MermaidWorkerExecMaxOutputBytes: Int64;
begin
  Result := Int64(kMermaidWorkerMaxSrcBytes);
end;

end.
