unit code888.tui.mermaid.model;

{**
 * K4.1 mermaid model 簇——类型 + 常量 + 串工具 + 入口小件。
 * 纯函数，无 IO；graph/canvas/layout/draw/render 经本单元取类型与串工具。
 * 逐字搬移自 code888.tui.mermaid（K4.1 首刀拆分），零逻辑改动。
 *}

{$mode objfpc}{$H+}
{$modeswitch advancedrecords}

interface

uses
  nextpas.core.base,
  code888.version;

const
  { art 最大列宽（区块渲染器无视口宽度上下文；超限 → fallback 源码，
    锚 grok max_width → Oversize::Width → fallback；单源 CODE888_MERMAID_*） }
  kMermaidMaxWidth = CODE888_MERMAID_MAX_WIDTH;
  { 节点标签最大显示宽 / 行数（溢出截断 + 省略，锚 grok WRAP_WIDTH/MAX_LINES） }
  kMermaidLabelWidth = CODE888_MERMAID_LABEL_WIDTH;
  kMermaidLabelLines = CODE888_MERMAID_LABEL_LINES;
  { 解析上限（锚 grok MAX_NODES/MAX_EDGES） }
  kMermaidMaxNodes = CODE888_MERMAID_MAX_NODES;
  kMermaidMaxEdges = CODE888_MERMAID_MAX_EDGES;
  { Canvas 上限（锚 grok 1<<21 cells） }
  kMermaidMaxCells = CODE888_MERMAID_MAX_CELLS;

  { fallback 框字符；单源 CODE888_TUI_MERMAID_FRAME_* }
  RM_FRAME_TL = CODE888_TUI_MERMAID_FRAME_TL; RM_FRAME_TR = CODE888_TUI_MERMAID_FRAME_TR;
  RM_FRAME_BL = CODE888_TUI_MERMAID_FRAME_BL; RM_FRAME_BR = CODE888_TUI_MERMAID_FRAME_BR;
  RM_FRAME_H = CODE888_TUI_MERMAID_FRAME_H; RM_FRAME_V = CODE888_TUI_MERMAID_FRAME_V;

type
  { 图型判定（入口分支；刀 25 扩 class/er；刀 60 扩 pie） }
  TMermaidKind = (mkGraph, mkSequence, mkState, mkClass, mkEr, mkPie, mkOther);

  { 节点形状（锚 grok Shape + NodeExtra 子集） }
  TMermaidShape = (msBox, msRound, msDiamond, msCompartment);

  { 边线型（锚 grok LineKind：solid/dashed/thick/dotted）/ 箭头头 }
  TMermaidLineKind = (mlSolid, mlDashed, mlThick, mlDotted);
  TMermaidHead = (mhNone, mhArrow, mhOpen, mhTriangle, mhDiamondFill,
    mhDiamondOpen);

  { 布局方向（锚 grok Dir；BT/RL = TD/LR 布局后整画布翻面） }
  TMermaidDir = (mdTD, mdBT, mdLR, mdRL);

  { subgraph 分组（刀 25：单层；顶层组盒 = 组内节点包围盒扩边距 + 标题行。
    刀 36：嵌套——Parent 组链 + GroupRect 递归含子组框，锚 grok
    Group(parent) + group_chain/endpoint 分歧语义） }
  TMermaidGroup = record
    Id: string;
    Caption: string;
    Parent: Integer;   { 父组下标；-1 = 顶层（解析栈 push 时记录） }
  end;

  { 区格内容 = 多行字符串 }
  TMermaidRows = array of string;
  { 多区格盒（class = 标题/attrs/methods；er = 标题/attrs）：区格=行数组 }
  TMermaidChambers = array of TMermaidRows;

  TMermaidNode = record
    Id: string;
    Caption: string;
    Shape: TMermaidShape;
    Chambers: TMermaidChambers;   { Shape=msCompartment 时有效 }
    Rank: Integer;   { 分层（TD 行 / LR 列）；layout 填充 }
    X, Y: Integer;   { 画布坐标（左上）；layout 填充 }
    W, H: Integer;
    LExtra: Integer;   { 自环盒外绕行区（刀 51 方向感知：TD 盒下 /
                          BT 盒上 = 行数；LR 右伸 / RL 左伸 = 列数）；
                          布局填充；GroupRect 组框让位用 }
    SelfLabExt: Integer;   { 刀 52：带标签自环的组框额外让位需求
                            （TD/BT 右扩列数 = 标签宽+2；LR/RL 底扩行数
                            = 1）；0 = 无；布局填充；GroupRect 消费 }
  end;

  TMermaidEdge = record
    From, Dest: Integer;   { 节点索引 }
    Caption: string;
    Kind: TMermaidLineKind;
    Head: TMermaidHead;    { Dest 端头（线末端） }
    Tail: TMermaidHead;    { From 端头（class 继承/聚合；默认 mhNone） }
    FromCard, ToCard: string;   { 基数/卡度标签（class `"1"` / er `||`） }
    BusSlot: Integer;      { 反向边母线槽位（LayoutFlowchart 染色；
                              -1 = 非反向边；详见 AssignBackLanes） }
  end;

  { 反向边母线区间（锚 grok lane_spans/assign_tracks 的 span 记录）：
    S/E = 母线轴上的闭区间（TD/BT 行区间、LR/RL 列区间），
    F/T = 源/目标节点下标，Idx = 边下标 }
  TBackSpan = record
    S, E, F, T, Idx: Integer;
  end;

  TMermaidGraph = record
    Nodes: array of TMermaidNode;
    Edges: array of TMermaidEdge;
    Groups: array of TMermaidGroup;   { subgraph 声明（顺序 = 解析序） }
    GroupOf: array of Integer;        { 节点 → Groups 下标；-1 = 无组 }
    Dir: TMermaidDir;                 { TD 默认；LR 由 direction 语句 }
    Title: string;
    BusLaneSpans: array of Integer;   { 反向边母线层间距（TD/BT 列 /
                                         LR/RL 行）：= max(1, 层内最大
                                        标签显示宽 + 1)；LayoutFlowchart
                                        填充，绘制母线列/行按槽位累计偏移 }
  end;

  { sequenceDiagram 项（锚 grok SeqItem 子集：消息/note/分割线） }
  TMermaidSeqAnchor = (msaOver, msaLeft, msaRight);
  TMermaidSeqItemKind = (msiMessage, msiNote, msiDivider);
  TMermaidSeqItem = record
    Kind: TMermaidSeqItemKind;
    From, Dest: Integer;    { 参与者索引（message/note） }
    Text: string;
    Anchor: TMermaidSeqAnchor;
    Dashed: Boolean;
  end;

  TMermaidSequence = record
    Labels: array of string;   { 参与者显示名 }
    Ids: array of string;
    Items: array of TMermaidSeqItem;
  end;

  { pie 图切片（锚 grok mermaid-to-svg pie_diagram.rs 解析语义子集） }
  TMermaidPieSlice = record
    Caption: string;
    Value: Double;
  end;

  { pie 图：标题 + 切片（源码序；总值 Total） }
  TMermaidPie = record
    Title: string;
    ShowData: Boolean;
    Slices: array of TMermaidPieSlice;
    Total: Double;
  end;

  { 节点命中 span（刀 47）：某节点盒的一行（画布坐标——art 行 1:1 投影为
    块内逻辑行/显示列，故 Row = 块内行、[ColFrom, ColTo) = 盒内列区间）。
    NodeIdx = 图内节点下标；Caption = 节点标签（点击复制载荷）。
    图上交互（节点点击复制 / 节点 hover 高亮）共用同一命中数据。 }
  TMermaidNodeHit = record
    Row: Integer;
    ColFrom, ColTo: Integer;
    NodeIdx: Integer;
    Caption: string;
  end;
  TNodeHitArray = array of TMermaidNodeHit;

  { 渲染产物：行数组 + 状态 }
  TMermaidArt = record
    OK: Boolean;        { False = fallback（源落在 Rows，带框） }
    TooWide: Boolean;   { True 且 OK = 超宽回落源（TooWide 框提示） }
    Rows: array of string;
    NodeHits: TNodeHitArray;   { 刀 47：节点盒逐行命中 span（OK 且非 fallback 时
      由 CollectNodeHits 填充；序列图/失败 → 空） }
  end;

{ 单遍按行切分（#10 分隔；中间空行保留；末段仅非空收。6 处分行单源） }
function FallbackArt(const ASrc: string; ATooWide: Boolean): TMermaidArt;

function IsSpace(C: Char): Boolean; inline;
function TrimStr(const S: string): string;
function DupeStr(const S: string; N: Integer): string;
function PadRightWidth(const S: string; N: Integer): string;
function FirstWord(const S: string; out ARest: string): string;
function LowerStr(const S: string): string;
function StripComment(const S: string): string;
function SplitSrcLines(const S: string): TStringArray;

{ 极小 HTML 实体解码（&amp; &lt; &gt; &quot; &#39; &nbsp;，其余原样；
  输出预分配单遍填充） }
function DecodeEntities(const S: string): string;

implementation

uses
  nextpas.core.text.conv,
  nextpas.core.text.width;

{ ── 小工具 ─────────────────────────────────────────────────────────── }

function IsSpace(C: Char): Boolean; inline;
begin
  Result := (C = ' ') or (C = #9);
end;

function TrimStr(const S: string): string;
var
  L, R: Integer;
begin
  L := 1;
  R := System.Length(S);
  while (L <= R) and IsSpace(S[L]) do Inc(L);
  while (R >= L) and IsSpace(S[R]) do Dec(R);
  if R < L then
    Result := ''
  else
    Result := System.Copy(S, L, R - L + 1);
end;

{ 重复字符串 N 次（框线为多字节 UTF-8 字符，按整串重复；一次预分配 + Move 填充） }
function DupeStr(const S: string; N: Integer): string;
var
  LS, I: Integer;
begin
  LS := System.Length(S);
  if (N <= 0) or (LS = 0) then
    Exit('');
  SetLength(Result, LS * N);
  for I := 0 to N - 1 do
    Move(S[1], Result[I * LS + 1], LS);
end;

{ 按显示宽左对齐补空格（多字节安全：超宽截断到 N 列，不足补空格；一次预分配） }
function PadRightWidth(const S: string; N: Integer): string;
var
  LCols, LPad, LBytes: Integer;
begin
  LCols := Integer(StringDisplayWidth(S));
  if LCols >= N then
    Result := TruncateToWidth(S, N)
  else
  begin
    LPad := N - LCols;
    LBytes := System.Length(S);
    SetLength(Result, LBytes + LPad);
    if LBytes > 0 then
      Move(S[1], Result[1], LBytes);
    FillChar(Result[LBytes + 1], LPad, ' ');
  end;
end;

{ 首词（去空白；返回首 token 与是否吃到行尾） }
function FirstWord(const S: string; out ARest: string): string;
var
  I: Integer;
begin
  I := 1;
  while (I <= System.Length(S)) and not IsSpace(S[I]) do Inc(I);
  Result := System.Copy(S, 1, I - 1);
  ARest := TrimStr(System.Copy(S, I + 1, System.Length(S) - I));
end;

function LowerStr(const S: string): string;
begin
  Result := LowerCase(S);
end;

{ 极小 HTML 实体解码（&amp; &lt; &gt; &quot; &#39; &nbsp;）——mermaid 标签
  常用；其余原样保留（锚 grok decode_html_entities 但只做常用集）。
  输出按输入长一次预分配、下标单遍填充（解码只缩短不增长）。 }
function DecodeEntities(const S: string): string;
var
  I, O, L: Integer;
begin
  L := System.Length(S);
  SetLength(Result, L);
  O := 0;
  I := 1;
  while I <= L do
  begin
    if S[I] = '&' then
    begin
      if System.Copy(S, I, 5) = '&amp;' then
      begin
        Inc(O); Result[O] := '&'; Inc(I, 5); Continue;
      end
      else if System.Copy(S, I, 4) = '&lt;' then
      begin
        Inc(O); Result[O] := '<'; Inc(I, 4); Continue;
      end
      else if System.Copy(S, I, 4) = '&gt;' then
      begin
        Inc(O); Result[O] := '>'; Inc(I, 4); Continue;
      end
      else if System.Copy(S, I, 6) = '&quot;' then
      begin
        Inc(O); Result[O] := '"'; Inc(I, 6); Continue;
      end
      else if System.Copy(S, I, 5) = '&#39;' then
      begin
        Inc(O); Result[O] := ''''; Inc(I, 5); Continue;
      end
      else if System.Copy(S, I, 6) = '&nbsp;' then
      begin
        Inc(O); Result[O] := ' '; Inc(I, 6); Continue;
      end;
    end;
    Inc(O); Result[O] := S[I];
    Inc(I);
  end;
  SetLength(Result, O);
end;

{ 单遍按行切分（#10 分隔；中间空行保留为 ''；末段仅 Trim 非空才收；
  与旧 Copy+Delete 头删逐行语义一致。容量倍增，均摊 O(1)/行） }
function SplitSrcLines(const S: string): TStringArray;
var
  I, Start, N, Cap: Integer;
  Tail: string;
  procedure Push(const ALine: string);
  begin
    if N = Cap then
    begin
      if Cap = 0 then
        Cap := 8
      else
        Cap := Cap * 2;
      SetLength(Result, Cap);
    end;
    Result[N] := ALine;
    Inc(N);
  end;
begin
  Result := nil;
  N := 0;
  Cap := 0;
  Start := 1;
  I := 1;
  while I <= System.Length(S) do
  begin
    if S[I] = #10 then
    begin
      Push(System.Copy(S, Start, I - Start));
      Start := I + 1;
    end;
    Inc(I);
  end;
  Tail := System.Copy(S, Start, System.Length(S) - Start + 1);
  if TrimStr(Tail) <> '' then
    Push(Tail);
  SetLength(Result, N);
end;

{ 队首空白剔除 + 剥行内注释（%% 到行尾——mermaid 注释） }
function StripComment(const S: string): string;
var
  I: Integer;
begin
  I := 1;
  while I <= System.Length(S) do
  begin
    if (S[I] = '%') and (I < System.Length(S)) and (S[I + 1] = '%') then
      Exit(System.Copy(S, 1, I - 1));
    Inc(I);
  end;
  Result := S;
end;

{ ── fallback：源码落框 ─────────────────────────────────────────────── }

function FallbackArt(const ASrc: string; ATooWide: Boolean): TMermaidArt;
var
  L: array of string;
  I, J: Integer;
begin
  { 源按行切 }
  L := SplitSrcLines(ASrc);
  Result.OK := False;
  Result.TooWide := ATooWide;
  if ATooWide then
  begin
    SetLength(Result.Rows, 1);
    Result.Rows[0] := '◇ mermaid 超宽，已回落源码';
    Exit;
  end;
  { 框 + 源行（锚 grok fallback：源码落框；框宽按显示宽——中文/emoji
  按列对齐，PadRightStr 按字节会塌边） }
  J := 0;
  for I := 0 to System.Length(L) - 1 do
    if Integer(StringDisplayWidth(L[I])) > J then
      J := Integer(StringDisplayWidth(L[I]));
  if J > kMermaidMaxWidth - 2 then
    J := kMermaidMaxWidth - 2;
  SetLength(Result.Rows, System.Length(L) + 2);
  Result.Rows[0] := RM_FRAME_TL + DupeStr(RM_FRAME_H, J) + RM_FRAME_TR;
  for I := 0 to System.Length(L) - 1 do
    Result.Rows[I + 1] := RM_FRAME_V + PadRightWidth(L[I], J) + RM_FRAME_V;
  Result.Rows[System.Length(Result.Rows) - 1] :=
    RM_FRAME_BL + DupeStr(RM_FRAME_H, J) + RM_FRAME_BR;
end;

end.
