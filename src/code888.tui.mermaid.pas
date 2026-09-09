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
 *}

{$mode objfpc}{$H+}{$modeswitch advancedrecords}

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

{ 刀 47：布局后收集节点命中 span（每节点盒逐行；空盒跳过）。
  纯函数：仅读 G（X/Y/W/H 为 LayoutFlowchart 产物）。 }
function CollectNodeHits(const G: TMermaidGraph): TNodeHitArray;

{ 主入口：源 → art。OK=False（不识别/解析失败/空）→ 调用方保留原文；
  TooWide=True → art.Rows 为超宽提示框 + 源。 }
function TuiMermaidRender(const ASrc: string): TMermaidArt;

{ 图型判定（块渲染器探测用：首行（去空白）匹配各图型声明） }
function TuiMermaidKindOf(const ALine: string): TMermaidKind;

{ 单遍按行切分（#10 分隔；中间空行保留；末段仅非空收。6 处分行单源） }
function SplitSrcLines(const S: string): TStringArray;

{ 极小 HTML 实体解码（&amp; &lt; &gt; &quot; &#39; &nbsp;，其余原样；
  输出预分配单遍填充） }
function DecodeEntities(const S: string): string;

implementation

uses
  nextpas.core.text.conv,
  nextpas.core.text.width;

type
  TGroups = array of array of Integer;
  TGroupChain = array of Integer;   { 组链（根→叶）；命名类型供 SetLength }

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

{ ── 解析：graph/flowchart ──────────────────────────────────────────── }

function TuiMermaidKindOf(const ALine: string): TMermaidKind;
var
  LW: string;
begin
  LW := LowerStr(TrimStr(ALine));
  if LW = '' then
    Exit(mkOther);
  { graph / flowchart：graph TD/LR 或 graph 或 flowchart ... }
  if (LW = 'graph') or (System.Copy(LW, 1, 6) = 'graph ') then
    Exit(mkGraph);
  if (System.Copy(LW, 1, 9) = 'flowchart') then
    Exit(mkGraph);
  if (LW = 'sequenceDiagram') or
    (System.Copy(LW, 1, 15) = 'sequencediagram') then
    Exit(mkSequence);
  { stateDiagram / stateDiagram-v2 }
  if (LW = 'statediagram') or (System.Copy(LW, 1, 12) = 'statediagram')
    or (LW = 'statediagram-v2') then
    Exit(mkState);
  { 刀 25：classDiagram / classDiagram-v2 / erDiagram }
  if (LW = 'classdiagram') or (System.Copy(LW, 1, 13) = 'classdiagram')
    or (LW = 'classdiagram-v2') then
    Exit(mkClass);
  if (LW = 'erdiagram') or (System.Copy(LW, 1, 9) = 'erdiagram') then
    Exit(mkEr);
  { 刀 60：pie（`pie [showData]`；声明词大小写不敏感，锚 grok 超集） }
  if (LW = 'pie') or (System.Copy(LW, 1, 4) = 'pie ') then
    Exit(mkPie);
  Result := mkOther;
end;

{ 行尾 Token 读出一个字符（含引号包裹） }
function ReadToken(const S: string; var APos: Integer): string;
var
  LQuote: Char;
begin
  Result := '';
  while (APos <= System.Length(S)) and IsSpace(S[APos]) do Inc(APos);
  if APos > System.Length(S) then Exit;
  LQuote := #0;
  if (S[APos] = '"') or (S[APos] = '''') then
  begin
    LQuote := S[APos];
    Inc(APos);
  end;
  while APos <= System.Length(S) do
  begin
    if LQuote <> #0 then
    begin
      if S[APos] = LQuote then
      begin
        Inc(APos);
        Exit;
      end;
      Result := Result + S[APos];
      Inc(APos);
    end
    else
    begin
      if (S[APos] = ' ') or (S[APos] = #9) or (S[APos] = '[') then
        Exit;
      Result := Result + S[APos];
      Inc(APos);
    end;
  end;
end;

{ 节点 id 读入（字母数字 _ -） }
function IsIdChar(C: Char): Boolean; inline;
begin
  Result := ((C >= 'a') and (C <= 'z')) or ((C >= 'A') and (C <= 'Z')) or
    ((C >= '0') and (C <= '9')) or (C = '_') or (C = '-');
end;

function ParseParenLabel(const S: string; var APos: Integer): string;
var
  LDepth: Integer;
  C: Char;
begin
  Result := '';
  LDepth := 1;
  while (APos <= System.Length(S)) and (LDepth > 0) do
  begin
    C := S[APos];
    if C = '(' then Inc(LDepth)
    else if C = ')' then
    begin
      Dec(LDepth);
      if LDepth = 0 then Break;
    end;
    Result := Result + C;
    Inc(APos);
  end;
  Inc(APos);
  Result := DecodeEntities(TrimStr(Result));
end;

{ ShapeType 判定（锚 grok read_shape：([...]) 方/圆角、(...)/((...)) 圆） }
function ShapeOf(const S: string): TMermaidShape;
begin
  if (S = '[(') or (S = '([') or (S = '[') then
    Result := msBox
  else if (S = '((') or (S = '(') or (S = ')') then
    Result := msRound
  else if (S = '{') or (S = '}') then
    Result := msDiamond
  else
    Result := msBox;
end;

{ 节点声明解析：id［label］ / id（label） / id（（label）） / id｛label｝ / id（纯 id）
  返回 (结束位置, 标签, 形状)。未识别标签 → 仅 id（标签=id）。 }
function ParseNodeDecl(const S: string; AStart: Integer;
  out ALabel: string; out AShape: TMermaidShape): Integer;
var
  I: Integer;
  LSym: string;
begin
  I := AStart;
  while (I <= System.Length(S)) and (S[I] <> '[') and (S[I] <> '(') and
    (S[I] <> '{') and (S[I] <> '}') and (S[I] <> ';') and (S[I] <> ':') do
    Inc(I);
  LSym := '';
  if I <= System.Length(S) then
    LSym := S[I] + '';
  if LSym = '[' then
  begin
    Inc(I);
    LSym := '[';
    if (I <= System.Length(S)) and (S[I] = '[') then
    begin
      { [[...]] 子图名——首刀不支持 subgraph，按普通框 }
    end;
    ALabel := '';
    while (I <= System.Length(S)) and (S[I] <> ']') do
    begin
      ALabel := ALabel + S[I];
      Inc(I);
    end;
    Inc(I);
    AShape := msBox;
    Exit(I);
  end
  else if LSym = '{' then
  begin
    Inc(I);
    ALabel := '';
    while (I <= System.Length(S)) and (S[I] <> '}') do
    begin
      ALabel := ALabel + S[I];
      Inc(I);
    end;
    Inc(I);
    AShape := msDiamond;
    Exit(I);
  end
  else if LSym = '(' then
  begin
    Inc(I);
    if (I <= System.Length(S)) and (S[I] = '(') then
    begin
      Inc(I);
      AShape := msRound;
      ALabel := '';
      while (I <= System.Length(S)) and not ((S[I] = ')') and
        (I < System.Length(S)) and (S[I + 1] = ')')) do
      begin
        ALabel := ALabel + S[I];
        Inc(I);
      end;
      Inc(I, 2);
      Exit(I);
    end;
    AShape := msRound;
    ALabel := '';
    while (I <= System.Length(S)) and (S[I] <> ')') do
    begin
      ALabel := ALabel + S[I];
      Inc(I);
    end;
    Inc(I);
    Exit(I);
  end;
  { 无形状：纯 id }
  ALabel := '';
  AShape := msBox;
  Result := I;
end;

function LineKindOf(const SOp: string): TMermaidLineKind;
begin
  if (SOp = '-.') or (SOp = '-.->') then
    Result := mlDashed
  else if (SOp = '==>') or (SOp = '==') then
    Result := mlThick
  else
    Result := mlSolid;
end;

{ 线型是否渲染为点线（flowchart `-.->` 语义即点线；er/class 关系
  用 mlDotted——两值在渲染层等效） }
function IsDotted(const AK: TMermaidLineKind): Boolean; inline;
begin
  Result := (AK = mlDotted) or (AK = mlDashed);
end;

{ 边操作符扫描：`-->` `---` `-.->` `==>` `--text-->` 等。
  返回操作符字符区间（闭区间）。找不到 → False。 }
function FindEdgeOp(const S: string; out AOpFrom, AOpTo: Integer;
  out AKind: TMermaidLineKind; out AHead: TMermaidHead): Boolean;
var
  I: Integer;
begin
  Result := False;
  I := 1;
  while I <= System.Length(S) do
  begin
    if S[I] = '-' then
    begin
      if (I + 3 <= System.Length(S)) and (S[I + 1] = '-') and
        (S[I + 2] = '>') then
      begin
        AOpFrom := I; AOpTo := I + 2;
        AKind := mlSolid; AHead := mhArrow;
        Exit(True);
      end;
      if (I + 4 <= System.Length(S)) and (S[I + 1] = '.') and
        (S[I + 2] = '-') and (S[I + 3] = '>') then
      begin
        AOpFrom := I; AOpTo := I + 3;
        AKind := mlDashed; AHead := mhArrow;
        Exit(True);
      end;
      if (I + 3 <= System.Length(S)) and (S[I + 1] = '-') and (S[I + 2] = '-') then
      begin
        AOpFrom := I; AOpTo := I + 2;
        AKind := mlSolid; AHead := mhNone;
        Exit(True);
      end;
      if (I + 2 <= System.Length(S)) and (S[I + 1] = '.') and
        (I + 2 <= System.Length(S)) then
      begin
        AOpFrom := I; AOpTo := I + 1;
        AKind := mlDashed; AHead := mhNone;
        Exit(True);
      end;
    end
    else if S[I] = '=' then
    begin
      if (I + 2 <= System.Length(S)) and (S[I + 1] = '=') and
        (I + 2 <= System.Length(S)) and (S[I + 2] = '>') then
      begin
        AOpFrom := I; AOpTo := I + 2;
        AKind := mlThick; AHead := mhArrow;
        Exit(True);
      end;
      if (I + 1 <= System.Length(S)) and (S[I + 1] = '=') then
      begin
        AOpFrom := I; AOpTo := I + 1;
        AKind := mlThick; AHead := mhNone;
        Exit(True);
      end;
    end;
    Inc(I);
  end;
end;

{ 标签边：`--text-->`（操作符内嵌文本）——op 两侧各去掉边缘字符
  （前 2 个 '-'-'-'/'-'-'.'/'='-'='' 与尾 '>'），居中即文本 }
function LabelFromOp(const SOp: string): string;
var
  L: string;
begin
  L := SOp;
  if (System.Length(L) >= 3) and (L[1] = '-') and (L[2] = '-') then
    System.Delete(L, 1, 2)
  else if (System.Length(L) >= 3) and (L[1] = '=') and (L[2] = '=') then
    System.Delete(L, 1, 2)
  else if (System.Length(L) >= 3) and (L[1] = '-') and (L[2] = '.') then
    System.Delete(L, 1, 2);
  while (System.Length(L) >= 1) and
    ((L[System.Length(L)] = '>') or (L[System.Length(L)] = '-') or
     (L[System.Length(L)] = '=')) do
    System.Delete(L, System.Length(L), 1);
  Result := DecodeEntities(TrimStr(L));
end;

{ 图节点查询/追加（刀 25：新节点归属 AGroup；-1 = 无 subgraph 组） }
function NodeIndex(var G: TMermaidGraph; const AId: string;
  AGroup: Integer): Integer;
var
  I: Integer;
begin
  for I := 0 to System.Length(G.Nodes) - 1 do
    if G.Nodes[I].Id = AId then
      Exit(I);
  SetLength(G.Nodes, System.Length(G.Nodes) + 1);
  Result := System.Length(G.Nodes) - 1;
  G.Nodes[Result].Id := AId;
  G.Nodes[Result].Caption := AId;
  G.Nodes[Result].Shape := msBox;
  SetLength(G.GroupOf, System.Length(G.GroupOf) + 1);
  G.GroupOf[High(G.GroupOf)] := AGroup;
end;

{ 单条 graph 语句：A-->B / A--text-->B / A --> B: label /
  A［label］ --> B｛label2｝；A 可带形状声明。AGroup = 当前 subgraph 组。 }
procedure ParseGraphStatement(const ST: string; var G: TMermaidGraph;
  AGroup: Integer);
var
  LOpFrom, LOpTo: Integer;
  LKind: TMermaidLineKind;
  LHead: TMermaidHead;
  LFromS, LToS: string;
  LLabel, LLabel2: string;
  LShape: TMermaidShape;
  LFrom, LTo: Integer;
  LColon: Integer;
  LBar: Integer;
  I: Integer;
begin
  if TrimStr(ST) = '' then Exit;
  if not FindEdgeOp(ST, LOpFrom, LOpTo, LKind, LHead) then Exit;
  LFromS := TrimStr(System.Copy(ST, 1, LOpFrom - 1));
  LToS := TrimStr(System.Copy(ST, LOpTo + 1, System.Length(ST) - LOpTo));
  { `-->|label| B`：op 后的管道标签（mermaid 高频边语法） }
  LLabel2 := '';
  if (System.Length(LToS) >= 1) and (LToS[1] = '|') then
  begin
    LBar := System.Pos('|', System.Copy(LToS, 2, System.Length(LToS) - 1));
    if LBar > 0 then
    begin
      LLabel2 := DecodeEntities(TrimStr(System.Copy(LToS, 2, LBar - 1)));
      LToS := TrimStr(System.Copy(LToS, LBar + 2,
        System.Length(LToS) - LBar - 1));
    end;
  end;
  { 尾巴 `: label` 边标签（管道标签已取时不再覆盖） }
  LColon := System.Pos(':', LToS);
  if LColon > 0 then
  begin
    LLabel2 := TrimStr(System.Copy(LToS, LColon + 1, System.Length(LToS) - LColon));
    LToS := TrimStr(System.Copy(LToS, 1, LColon - 1));
  end;
  if LFromS = '' then Exit;
  { 源端带形状声明：id［...］ 或 id（（...）） 或 id｛...｝ }
  I := 1;
  while (I <= System.Length(LFromS)) and IsIdChar(LFromS[I]) do Inc(I);
  if (I <= System.Length(LFromS)) and
    ((LFromS[I] = '[') or (LFromS[I] = '(') or (LFromS[I] = '{')) then
  begin
    LFrom := NodeIndex(G, System.Copy(LFromS, 1, I - 1), AGroup);
    I := ParseNodeDecl(LFromS, I, LLabel, LShape);
    if LLabel <> '' then
    begin
      G.Nodes[LFrom].Caption := DecodeEntities(LLabel);
      G.Nodes[LFrom].Shape := LShape;
    end;
  end
  else
    LFrom := NodeIndex(G, LFromS, AGroup);
  { 目标端同样允许形状声明 }
  if LToS = '' then Exit;
  I := 1;
  while (I <= System.Length(LToS)) and IsIdChar(LToS[I]) do Inc(I);
  if (I <= System.Length(LToS)) and
    ((LToS[I] = '[') or (LToS[I] = '(') or (LToS[I] = '{')) then
  begin
    LTo := NodeIndex(G, System.Copy(LToS, 1, I - 1), AGroup);
    I := ParseNodeDecl(LToS, I, LLabel, LShape);
    if LLabel <> '' then
    begin
      G.Nodes[LTo].Caption := DecodeEntities(LLabel);
      G.Nodes[LTo].Shape := LShape;
    end;
  end
  else
    LTo := NodeIndex(G, LToS, AGroup);
  if LLabel2 = '' then
    LLabel2 := LabelFromOp(System.Copy(ST, LOpFrom, LOpTo - LOpFrom + 1));
  if System.Length(G.Edges) < kMermaidMaxEdges then
  begin
    SetLength(G.Edges, System.Length(G.Edges) + 1);
    G.Edges[High(G.Edges)].From := LFrom;
    G.Edges[High(G.Edges)].Dest := LTo;
    G.Edges[High(G.Edges)].Caption := LLabel2;
    G.Edges[High(G.Edges)].Kind := LKind;
    G.Edges[High(G.Edges)].Head := LHead;
  end;
end;

{ 孤立节点语句：`A` / `A[label]` / `A((label))`——无边时建节点。
  AGroup = 当前 subgraph 组。 }
procedure ParseGraphLoneNode(const ST: string; var G: TMermaidGraph;
  AGroup: Integer);
var
  I: Integer;
  LId: string;
  LLabel: string;
  LShape: TMermaidShape;
begin
  I := 1;
  while (I <= System.Length(ST)) and IsIdChar(ST[I]) do Inc(I);
  LId := System.Copy(ST, 1, I - 1);
  if LId = '' then Exit;
  if NodeIndex(G, LId, AGroup) >= kMermaidMaxNodes then Exit;
  if I <= System.Length(ST) then
  begin
    I := ParseNodeDecl(ST, I, LLabel, LShape);
    if (LLabel <> '') and (NodeIndex(G, LId, AGroup) < System.Length(G.Nodes)) then
    begin
      G.Nodes[NodeIndex(G, LId, AGroup)].Caption := DecodeEntities(LLabel);
      G.Nodes[NodeIndex(G, LId, AGroup)].Shape := LShape;
    end;
  end;
end;

{ 是否含边操作符（探测用；mermaid 语句含 --> 等即边语句） }
function HasEdgeOp(const S: string): Boolean;
var
  L1, L2: Integer;
  LK: TMermaidLineKind;
  LH: TMermaidHead;
begin
  Result := FindEdgeOp(S, L1, L2, LK, LH);
end;

{ 整段 graph 源解析：逐行（`;` 分隔语句）；direction 设布局方向；
  subgraph...end 栈式分组（节点归属 GroupOf）；classDef/style 等跳过。 }
function ParseGraph(const ASrc: string; out G: TMermaidGraph): Boolean;
var
  LLines: array of string;
  LI, LJ: Integer;
  LST: string;
  LW: string;
  LR: string;
  LStmts: array of string;
  LK: Integer;
  LDirW: string;
  LSubStack: array of Integer;
  LCurGroup: Integer;
  LSubId: string;
  LDim: Integer;
  LSubTmp: string;   { FirstWord out 中转（避免 const/out 同变量陷阱） }
begin
  Result := False;
  G := Default(TMermaidGraph);
  G.Dir := mdTD;
  SetLength(G.GroupOf, 0);
  SetLength(LSubStack, 0);
  LCurGroup := -1;
  { 分行 }
  LLines := SplitSrcLines(ASrc);
  for LI := 0 to System.Length(LLines) - 1 do
  begin
    LST := StripComment(LLines[LI]);
    LST := TrimStr(LST);
    if LST = '' then Continue;
    { `;` 拆多条 }
    SetLength(LStmts, 0);
    LJ := 1;
    while LJ <= System.Length(LST) do
    begin
      if LST[LJ] = ';' then
      begin
        SetLength(LStmts, System.Length(LStmts) + 1);
        LStmts[High(LStmts)] := System.Copy(LST, 1, LJ - 1);
        System.Delete(LST, 1, LJ);
        LJ := 1;
        Continue;
      end;
      Inc(LJ);
    end;
    if TrimStr(LST) <> '' then
    begin
      SetLength(LStmts, System.Length(LStmts) + 1);
      LStmts[High(LStmts)] := LST;
    end;
    for LK := 0 to System.Length(LStmts) - 1 do
    begin
      LST := TrimStr(LStmts[LK]);
      if LST = '' then Continue;
      { 先存再传：avoid const/out 同变量（FPC 求值顺序陷阱，out 清零
        先于表达式求值 → FirstWord 会读到空串） }
      LW := LowerStr(FirstWord(LST, LR));
      if (LW = 'graph') or (LW = 'flowchart') then
      begin
        { 首行方向 token：graph LR/RL/BT/TB/TD }
        LDirW := LowerStr(FirstWord(LR, LSubTmp));
        if LDirW = 'lr' then
          G.Dir := mdLR
        else if LDirW = 'rl' then
          G.Dir := mdRL
        else if LDirW = 'bt' then
          G.Dir := mdBT
        else
          G.Dir := mdTD;
        Continue;
      end;
      if LW = '%%' then Continue;
      if LW = 'direction' then
      begin
        { direction LR/RL/TB/TD/BT 精确映射 }
        LDirW := LowerStr(FirstWord(LR, LSubTmp));
        if LDirW = 'lr' then
          G.Dir := mdLR
        else if LDirW = 'rl' then
          G.Dir := mdRL
        else if LDirW = 'bt' then
          G.Dir := mdBT
        else
          G.Dir := mdTD;
        Continue;
      end;
      if LW = 'subgraph' then
      begin
        { subgraph id[标题] / subgraph "标题" / subgraph id（标题=id） }
        LR := TrimStr(LR);
        if (Length(LR) >= 2) and (LR[1] = '"') then
        begin
          LSubId := DecodeEntities(TrimStr(System.Copy(LR, 2,
            System.Length(LR) - 2)));
          SetLength(G.Groups, System.Length(G.Groups) + 1);
          G.Groups[High(G.Groups)].Id := LSubId;
          G.Groups[High(G.Groups)].Caption := LSubId;
          G.Groups[High(G.Groups)].Parent := LCurGroup;
          SetLength(LSubStack, System.Length(LSubStack) + 1);
          LSubStack[High(LSubStack)] := High(G.Groups);
          LCurGroup := High(G.Groups);
        end
        else
        begin
          LDim := 1;
          while (LDim <= System.Length(LR)) and IsIdChar(LR[LDim]) do
            Inc(LDim);
          LSubId := System.Copy(LR, 1, LDim - 1);
          LJ := System.Pos('[', LR);
          LDim := System.Pos(']', LR);
          if (LJ > 0) and (LDim > LJ) then
            LDirW := TrimStr(System.Copy(LR, LJ + 1, LDim - LJ - 1))
          else
            LDirW := '';
          if LSubId = '' then
          begin
            LSubId := TrimStr(LR);
            LDirW := '';
          end;
          if LDirW = '' then
            LDirW := LSubId;
          SetLength(G.Groups, System.Length(G.Groups) + 1);
          G.Groups[High(G.Groups)].Id := LSubId;
          G.Groups[High(G.Groups)].Caption := DecodeEntities(LDirW);
          G.Groups[High(G.Groups)].Parent := LCurGroup;
          SetLength(LSubStack, System.Length(LSubStack) + 1);
          LSubStack[High(LSubStack)] := High(G.Groups);
          LCurGroup := High(G.Groups);
        end;
        Continue;
      end;
      if LW = 'end' then
      begin
        { 弹栈（栈空则留在顶层） }
        if System.Length(LSubStack) > 0 then
        begin
          System.SetLength(LSubStack, System.Length(LSubStack) - 1);
          if System.Length(LSubStack) > 0 then
            LCurGroup := LSubStack[High(LSubStack)]
          else
            LCurGroup := -1;
        end;
        Continue;
      end;
      if (LW = 'classDef') or (LW = 'style') or (LW = 'linkStyle') or
        (LW = 'click') then Continue;
      { 含边操作符 → 边语句；否则孤立节点 }
      if HasEdgeOp(LST) then
        ParseGraphStatement(LST, G, LCurGroup)
      else
        ParseGraphLoneNode(LST, G, LCurGroup);
    end;
  end;
  Result := System.Length(G.Nodes) > 0;
end;

{ ── Canvas 掩码盒绘（锚 grok Canvas：位掩码 + 覆盖字符） ───────────── }

type
  { 盒绘画布：每 cell 一字节线掩码 + 覆盖文本。
    bit0=上连 bit1=下连 bit2=左连 bit3=右连。 }
  TCanvas = record
    W, H: Integer;
    Mask: array of Byte;
    Cells: array of string;
  end;

const
  { 掩码 → 盒绘字型（索引 = bits；锚 grok mask_char 实线子集） }
  kBoxMaskChar: array[0..15] of string = (
    ' ',        { 0 }
    '│',        { U }
    '│',        { D }
    '│',        { U|D }
    '─',        { L }
    '┘',        { U|L }
    '┐',        { D|L }
    '┤',        { U|D|L }
    '─',        { R }
    '└',        { U|R }
    '┌',        { D|R }
    '├',        { U|D|R }
    '─',        { L|R }
    '┴',        { U|L|R }
    '┬',        { D|L|R }
    '┼');       { U|D|L|R }

procedure CvInit(var C: TCanvas; AW, AH: Integer);
begin
  C.W := AW;
  C.H := AH;
  SetLength(C.Mask, AW * AH);
  SetLength(C.Cells, AW * AH);
end;

function CvIdx(const C: TCanvas; AX, AY: Integer): Integer; inline;
begin
  Result := AY * C.W + AX;
end;

procedure CvSet(var C: TCanvas; AX, AY: Integer; const AText: string);
var
  LRemain: SizeUInt;
  LTxt: string;
begin
  if (AX < 0) or (AX >= C.W) or (AY < 0) or (AY >= C.H) then
    Exit;
  if AText = '' then
    Exit;
  { 文本按显示宽适配画布剩余列，防越界破坏邻 cell }
  LRemain := SizeUInt(C.W - AX);
  LTxt := AText;
  if StringDisplayWidth(LTxt) > LRemain then
    LTxt := TruncateToWidth(LTxt, LRemain);
  if LTxt = '' then
    Exit;
  C.Cells[CvIdx(C, AX, AY)] := LTxt;
end;

procedure CvBits(var C: TCanvas; AX, AY: Integer; ABits: Byte);
begin
  if (AX < 0) or (AX >= C.W) or (AY < 0) or (AY >= C.H) then
    Exit;
  C.Mask[CvIdx(C, AX, AY)] := C.Mask[CvIdx(C, AX, AY)] or ABits;
end;

const
  kbU = CODE888_TUI_MERMAID_BIT_U; kbD = CODE888_TUI_MERMAID_BIT_D; kbL = CODE888_TUI_MERMAID_BIT_L; kbR = CODE888_TUI_MERMAID_BIT_R;

procedure DrawBox(var C: TCanvas; const AN: TMermaidNode); forward;

{ 水平线段 [x0,x1] 含端点（掩码 L/R；反向自动交换——线无方向） }
procedure CvLineH(var C: TCanvas; AY, AX0, AX1: Integer);
var
  X, LX0, LX1: Integer;
begin
  if AX0 <= AX1 then
  begin
    LX0 := AX0;
    LX1 := AX1;
  end
  else
  begin
    LX0 := AX1;
    LX1 := AX0;
  end;
  for X := LX0 to LX1 do
  begin
    CvBits(C, X, AY, kbL or kbR);
  end;
end;

{ 垂直线段 [y0,y1] 含端点（掩码 U/D；反向自动交换——线无方向） }
procedure CvLineV(var C: TCanvas; AX, AY0, AY1: Integer);
var
  Y, LY0, LY1: Integer;
begin
  if AY0 <= AY1 then
  begin
    LY0 := AY0;
    LY1 := AY1;
  end
  else
  begin
    LY0 := AY1;
    LY1 := AY0;
  end;
  for Y := LY0 to LY1 do
  begin
    CvBits(C, AX, Y, kbU or kbD);
  end;
end;

{ AX,AY 是否落在任一节点盒（含框线）内——反向边绕行段不得画穿
  兄弟盒（盒先画、边后画，盒内空格格会被掩码 ─ 覆盖成 │─D─│） }
function InNodeBox(const G: TMermaidGraph; AX, AY: Integer): Boolean;
var
  I: Integer;
begin
  for I := 0 to System.Length(G.Nodes) - 1 do
    if (AX >= G.Nodes[I].X) and (AX <= G.Nodes[I].X + G.Nodes[I].W - 1) and
       (AY >= G.Nodes[I].Y) and (AY <= G.Nodes[I].Y + G.Nodes[I].H - 1) then
      Exit(True);
  Result := False;
end;

{ 水平线段逐格画，节点盒内格跳过（反向边母线水平段专用） }
procedure CvLineHSkipBoxes(var C: TCanvas; const G: TMermaidGraph;
  AY, AX0, AX1: Integer);
var
  X, LX0, LX1: Integer;
begin
  if AX0 <= AX1 then
  begin
    LX0 := AX0;
    LX1 := AX1;
  end
  else
  begin
    LX0 := AX1;
    LX1 := AX0;
  end;
  for X := LX0 to LX1 do
    if not InNodeBox(G, X, AY) then
      CvBits(C, X, AY, kbL or kbR);
end;

{ 垂直线段逐格画，节点盒内格跳过（反向边母线垂直段专用） }
procedure CvLineVSkipBoxes(var C: TCanvas; const G: TMermaidGraph;
  AX, AY0, AY1: Integer);
var
  Y, LY0, LY1: Integer;
begin
  if AY0 <= AY1 then
  begin
    LY0 := AY0;
    LY1 := AY1;
  end
  else
  begin
    LY0 := AY1;
    LY1 := AY0;
  end;
  for Y := LY0 to LY1 do
    if not InNodeBox(G, AX, Y) then
      CvBits(C, AX, Y, kbU or kbD);
end;

{ 画布 → 行数组（每 cell 输出其文本或线字型；文本按显示宽占多个 cell） }
function CvToLines(var C: TCanvas): TMermaidRows;
var
  LY, LX, LSkip: Integer;
  LMask: Byte;
  LCellText: string;
begin
  Result := nil;
  SetLength(Result, C.H);
  for LY := 0 to C.H - 1 do
  begin
    Result[LY] := '';
    LX := 0;
    while LX < C.W do
    begin
      LCellText := C.Cells[CvIdx(C, LX, LY)];
      LMask := C.Mask[CvIdx(C, LX, LY)];
      if LCellText <> '' then
      begin
        Result[LY] := Result[LY] + LCellText;
        LSkip := Integer(StringDisplayWidth(LCellText));
        if LSkip < 1 then
          LSkip := 1;
        Inc(LX, LSkip);
      end
      else
      begin
        Result[LY] := Result[LY] + kBoxMaskChar[LMask];
        Inc(LX);
      end;
    end;
  end;
end;

{ ── 标签 wrap（按显示宽；锚 grok wrap_label/MAX_LABEL） ────────────── }

{ 标签截断（按显示宽；锚 grok fit_label）：超宽 TruncateToWidth + '…' }
function WrapCaption(const ACaption: string): TMermaidRows;
var
  LCols: SizeUInt;
begin
  Result := nil;
  LCols := StringDisplayWidth(ACaption);
  if LCols <= kMermaidLabelWidth then
  begin
    SetLength(Result, 1);
    Result[0] := ACaption;
    Exit;
  end;
  SetLength(Result, 2);
  Result[0] := TruncateToWidth(ACaption, kMermaidLabelWidth);
  Result[1] := '…';
end;

{ ── flowchart layout（TD；锚 grok rank/barycenter/place_td 简化） ───── }

{ rank：DFS（环容错）+ 逆拓扑最长路径 }
procedure ComputeRanks(var G: TMermaidGraph);
var
  N, I, E: Integer;
  Color: array of Byte;
  Order: array of Integer;
  OI: Integer;
  U: Integer;

  procedure Dfs(AU: Integer);
  var
    V, LE: Integer;
  begin
    Color[AU] := 1;
    for V := 0 to N - 1 do
      for LE := 0 to System.Length(G.Edges) - 1 do
        if (G.Edges[LE].From = AU) and (G.Edges[LE].Dest = V) then
          if Color[V] = 0 then
            Dfs(V);
    Color[AU] := 2;
    Order[OI] := AU;
    Inc(OI);
  end;

begin
  N := System.Length(G.Nodes);
  if N = 0 then Exit;
  SetLength(Color, N);
  SetLength(Order, N);
  OI := 0;
  for I := 0 to N - 1 do
    if Color[I] = 0 then
      Dfs(I);
  { 逆拓扑：rank[dest] = max(rank[src]+1)（最长路径） }
  for I := N - 1 downto 0 do
  begin
    U := Order[I];
    for E := 0 to System.Length(G.Edges) - 1 do
      if (G.Edges[E].From = U) and (G.Edges[E].Dest <> U) then
        if G.Nodes[G.Edges[E].Dest].Rank < G.Nodes[U].Rank + 1 then
          G.Nodes[G.Edges[E].Dest].Rank := G.Nodes[U].Rank + 1;
  end;
end;

{ barycenter 交换排序：同 rank 行内按「上一层邻居位置均值」相邻对换
  （锚 grok sort_by_barycenter 简化——单趟冒泡，减少边交叉） }
procedure BarycenterSort(const G: TMermaidGraph;
  var AByRank: TGroups);
var
  R, I, J, K: Integer;
  LNeighSum: array of Integer;
  LNeighCnt: array of Integer;
  LValA, LValB: Double;
  LTemp: Integer;
begin
  SetLength(LNeighSum, System.Length(G.Nodes));
  SetLength(LNeighCnt, System.Length(G.Nodes));
  for R := 0 to System.Length(AByRank) - 1 do
  begin
    { 计算每个节点在 rank R-1 中邻居的平均位置 }
    for I := 0 to System.Length(AByRank[R]) - 1 do
    begin
      LNeighSum[AByRank[R][I]] := 0;
      LNeighCnt[AByRank[R][I]] := 0;
      if R > 0 then
        for J := 0 to System.Length(AByRank[R - 1]) - 1 do
          for K := 0 to System.Length(G.Edges) - 1 do
            if (G.Edges[K].Dest = AByRank[R][I]) and
              (G.Edges[K].From = AByRank[R - 1][J]) then
            begin
              LNeighSum[AByRank[R][I]] := LNeighSum[AByRank[R][I]] + J;
              Inc(LNeighCnt[AByRank[R][I]]);
            end;
    end;
    { 相邻对换（单趟；均值大者后移） }
    for I := 0 to System.Length(AByRank[R]) - 2 do
      for J := 0 to System.Length(AByRank[R]) - 2 do
      begin
        if LNeighCnt[AByRank[R][J]] = 0 then
          LValA := 0
        else
          LValA := LNeighSum[AByRank[R][J]] / LNeighCnt[AByRank[R][J]];
        if LNeighCnt[AByRank[R][J + 1]] = 0 then
          LValB := 0
        else
          LValB := LNeighSum[AByRank[R][J + 1]] / LNeighCnt[AByRank[R][J + 1]];
        if LValB < LValA then
        begin
          LTemp := AByRank[R][J];
          AByRank[R][J] := AByRank[R][J + 1];
          AByRank[R][J + 1] := LTemp;
        end;
      end;
  end;
end;

{ ── layout（TD/LR 两轨 + subgraph 组盒 + head glyph + dotted） ──────── }

{ 节点盒尺寸：普通盒 / 菱形 / msCompartment 区格盒（标题 wrap ≤2 行，
  区行截断 kMermaidLabelWidth；锚 grok Compartments/wrap） }
procedure NodeSizes(var G: TMermaidGraph);
var
  N, I, E: Integer;
  LCap: array of string;
  LCapW: Integer;
  LJ, LK: Integer;
  LRowW: Integer;
  LSum: Integer;
begin
  N := System.Length(G.Nodes);
  for I := 0 to N - 1 do
  begin
    LCap := WrapCaption(G.Nodes[I].Caption);
    LCapW := 0;
    for E := 0 to System.Length(LCap) - 1 do
      if Integer(StringDisplayWidth(LCap[E])) > LCapW then
        LCapW := Integer(StringDisplayWidth(LCap[E]));
    if G.Nodes[I].Shape = msDiamond then
    begin
      { 菱形：高 = 2*行数 + 1，宽 = 标签 + 4 }
      G.Nodes[I].W := LCapW + 4;
      G.Nodes[I].H := System.Length(LCap) * 2 + 1;
    end
    else if G.Nodes[I].Shape = msCompartment then
    begin
      { 区格盒：宽 = max(标题/区行) + 4；高 = 顶 + 标题行数
        + (区格数-1) 分隔 + 各区行数 + 底；空区格保底 1 行 }
      LRowW := LCapW;
      LSum := System.Length(LCap);
      for LJ := 1 to System.Length(G.Nodes[I].Chambers) - 1 do
      begin
        for LK := 0 to System.Length(G.Nodes[I].Chambers[LJ]) - 1 do
        begin
          E := Integer(StringDisplayWidth(G.Nodes[I].Chambers[LJ][LK]));
          if E > kMermaidLabelWidth then
            E := kMermaidLabelWidth;
          if E > LRowW then
            LRowW := E;
          Inc(LSum);
        end;
        if System.Length(G.Nodes[I].Chambers[LJ]) = 0 then
          Inc(LSum);
      end;
      G.Nodes[I].W := LRowW + 4;
      G.Nodes[I].H := System.Length(G.Nodes[I].Chambers) + 1 + LSum;
    end
    else
    begin
      G.Nodes[I].W := LCapW + 4;
      G.Nodes[I].H := System.Length(LCap) + 2;
    end;
  end;
end;

{ head 字型（按方向/端）：TD 垂直（▲▼）、LR 水平（◀▶）；BT/RL 为
  反向轨道（rank 序反转）→ 端序对调；三角同向空心；菱形无方向。
  AFromEnd=True → 起点端（源盒侧）。 }
function HeadGlyph(AHead: TMermaidHead; ADir: TMermaidDir;
  AFromEnd: Boolean): string;
var
  LRev: Boolean;
begin
  LRev := (ADir = mdBT) or (ADir = mdRL);
  case AHead of
    mhArrow:
      if (ADir = mdLR) or (ADir = mdRL) then
      begin
        if AFromEnd = LRev then Result := '▶' else Result := '◀';
      end
      else
      begin
        if AFromEnd = LRev then Result := '▼' else Result := '▲';
      end;
    mhTriangle:
      if (ADir = mdLR) or (ADir = mdRL) then
      begin
        if AFromEnd = LRev then Result := '▷' else Result := '◁';
      end
      else
      begin
        if AFromEnd = LRev then Result := '▽' else Result := '△';
      end;
    mhDiamondFill:
      Result := '◆';
    mhDiamondOpen:
      Result := '◇';
    mhOpen:
      Result := '○';
  else
    Result := '';
  end;
end;

{ 组链（根 → 叶；锚 grok group_chain）：从 AGroup 沿 Parent 上溯再反转。
  无组（-1）→ 空链。 }
procedure GroupChain(const G: TMermaidGraph; AGroup: Integer;
  var AChain: TGroupChain);
var
  LCnt, I: Integer;
  LCur: Integer;
begin
  LCnt := 0;
  LCur := AGroup;
  while LCur >= 0 do
  begin
    Inc(LCnt);
    LCur := G.Groups[LCur].Parent;
  end;
  SetLength(AChain, LCnt);
  LCur := AGroup;
  for I := LCnt - 1 downto 0 do
  begin
    AChain[I] := LCur;
    LCur := G.Groups[LCur].Parent;
  end;
end;

{ 边端点锚定组（锚 grok endpoint/scope 分歧语义）：两端组链（根→叶）
  最长公共前缀之外、本侧第一个组——边从该组框缘引出，防穿外层框线。
  公共前缀内（同组内边）或到顶（目标无组）→ -1 = 盒缘直连。
  单层 subgraph 下与 GroupOf 逐点等价（组链 [g] vs [] → 分歧即本组 /
  同组 → 前缀全等 → -1），零回归。 }
function EdgeAnchorGroup(const G: TMermaidGraph; AFrom, ATo: Integer;
  AFromSide: Boolean): Integer;
var
  LCf, LCt: TGroupChain;
  LK: Integer;
begin
  GroupChain(G, G.GroupOf[AFrom], LCf);
  GroupChain(G, G.GroupOf[ATo], LCt);
  LK := 0;
  while (LK < System.Length(LCf)) and (LK < System.Length(LCt)) and
        (LCf[LK] = LCt[LK]) do
    Inc(LK);
  if AFromSide then
  begin
    if LK < System.Length(LCf) then
      Result := LCf[LK]
    else
      Result := -1;
  end
  else
  begin
    if LK < System.Length(LCt) then
      Result := LCt[LK]
    else
      Result := -1;
  end;
end;

{ 反向边端头锚点组（刀 29 语义：端点属组即外扩组缘——端头 ◀/▲ 贴
  节点所属组框缘外 1 列/行；嵌套下分歧锚优先防穿外层框线，同组内
  分歧锚为 -1 → 回退 GroupOf 保刀 29 同组环贴组线行为） }
function BackAnchorGroup(const G: TMermaidGraph; AFrom, ATo: Integer;
  AFromSide: Boolean): Integer;
begin
  Result := EdgeAnchorGroup(G, AFrom, ATo, AFromSide);
  if Result < 0 then
  begin
    if AFromSide then
      Result := G.GroupOf[AFrom]
    else
      Result := G.GroupOf[ATo];
  end;
end;

{ subgraph 组包围盒（已含扩 1 格）：ALeft..ARight 列、ATop..ABottom 行
  （组框行列坐标；空组 → ARight < ALeft / ABottom < ATop）。
  刀 36：递归并入子组框（子组 GroupRect 含其标题行/边距）——父框 =
  直接节点包围盒 ∪ 子组框，嵌套几何包含正确。 }
procedure GroupRect(const G: TMermaidGraph; AGroup: Integer;
  out ALeft, ARight: Integer; out ATop, ABottom: Integer);
var
  I: Integer;
  LFound: Boolean;
  LTop, LBottom: Integer;
  LLeft, LRight: Integer;
  L1, L2, L3, L4: Integer;
begin
  LFound := False;
  ALeft := 0;
  ARight := -1;
  ATop := 0;
  ABottom := -1;
  for I := 0 to System.Length(G.Nodes) - 1 do
    if G.GroupOf[I] = AGroup then
    begin
      { 自环节点盒外绕行区让位组框（刀 51 方向感知：TD 盒下 +LExtra 行、
        BT 盒上 -LExtra 行、LR 右伸 +LExtra 列、RL 左伸 -LExtra 列；
        普通节点扩 1 格不变）——绕行区完整落组框内，不穿底/顶/侧线 }
      LLeft := G.Nodes[I].X - 1;
      LRight := G.Nodes[I].X + G.Nodes[I].W;
      LTop := G.Nodes[I].Y - 1;
      LBottom := G.Nodes[I].Y + G.Nodes[I].H;
      if G.Nodes[I].LExtra > 0 then
        case G.Dir of
          mdBT: Dec(LTop, G.Nodes[I].LExtra);
          mdTD: Inc(LBottom, G.Nodes[I].LExtra);
          mdLR: Inc(LRight, G.Nodes[I].LExtra);
          mdRL: Dec(LLeft, G.Nodes[I].LExtra);
        end;
      { 刀 52：带标签自环标签让位——TD/BT 盒右标签不骑右线
        （右线移到标签尾列外）；LR/RL 盒下标签不骑底线
        （底线移到标签行 Y+H 之下） }
      if G.Nodes[I].SelfLabExt > 0 then
        case G.Dir of
          mdBT, mdTD:
            if G.Nodes[I].X + G.Nodes[I].W +
               G.Nodes[I].SelfLabExt > LRight then
              LRight := G.Nodes[I].X + G.Nodes[I].W +
                G.Nodes[I].SelfLabExt;
          mdLR, mdRL:
            if G.Nodes[I].Y + G.Nodes[I].H +
               G.Nodes[I].SelfLabExt > LBottom then
              LBottom := G.Nodes[I].Y + G.Nodes[I].H +
                G.Nodes[I].SelfLabExt;
        end;
      if not LFound then
      begin
        ALeft := LLeft;
        ARight := LRight;
        ATop := LTop;
        ABottom := LBottom;
        LFound := True;
      end
      else
      begin
        if LLeft < ALeft then
          ALeft := LLeft;
        if LRight > ARight then
          ARight := LRight;
        if LTop < ATop then
          ATop := LTop;
        if LBottom > ABottom then
          ABottom := LBottom;
      end;
    end;
  { 子组框并入（锚 grok child 递归：父框含子组整框）——子组声明在
    父块内（下标恒大于父组），递归计算无环（Parent 链天然无环）。
    子框再外扩 1 格（父框包子框标题行 + 边距；直接节点不扩——单层
    组框 = 直接节点包围盒扩 1 不变，零回归） }
  for I := 0 to System.Length(G.Groups) - 1 do
    if G.Groups[I].Parent = AGroup then
    begin
      GroupRect(G, I, L1, L2, L3, L4);
      if L2 < L1 then
        Continue;   { 空子组不并入 }
      Dec(L1);
      Inc(L2);
      Dec(L3);
      Inc(L4);
      if not LFound then
      begin
        ALeft := L1;
        ARight := L2;
        ATop := L3;
        ABottom := L4;
        LFound := True;
      end
      else
      begin
        if L1 < ALeft then
          ALeft := L1;
        if L2 > ARight then
          ARight := L2;
        if L3 < ATop then
          ATop := L3;
        if L4 > ABottom then
          ABottom := L4;
      end;
    end;
end;

{ 刀 47：布局后收集节点命中 span——每节点盒逐行 → span（行 = 画布行 =
  块内逻辑行；列区间 = 盒宽；Caption = 节点标签；NodeIdx = 节点下标）。
  空盒（W/H < 1）跳过。画布行 1:1 投影为块内行（art 行 blhNoWrap 不折
  行），命中区 = 整盒（点击/hover 目标大且语义一致）。 }
function CollectNodeHits(const G: TMermaidGraph): TNodeHitArray;
var
  L: TNodeHitArray;
  LC: Integer;
  I, K: Integer;
begin
  L := nil;
  LC := 0;
  for I := 0 to System.Length(G.Nodes) - 1 do
    if (G.Nodes[I].W >= 1) and (G.Nodes[I].H >= 1) then
      for K := 0 to G.Nodes[I].H - 1 do
      begin
        if LC >= System.Length(L) then
          System.SetLength(L, LC + 16);
        L[LC].Row := G.Nodes[I].Y + K;
        L[LC].ColFrom := G.Nodes[I].X;
        L[LC].ColTo := G.Nodes[I].X + G.Nodes[I].W;
        L[LC].NodeIdx := I;
        L[LC].Caption := G.Nodes[I].Caption;
        Inc(LC);
      end;
  System.SetLength(L, LC);
  Result := L;
end;

{ 刀 59：聚类重叠消解——组子树刚体平移脱离外来几何。
  全局 rank + 收缩盒布局下，非成员节点盒可能与组框矩形相交（不同组
  同 rank 交错 / 组因下游成员变宽的列跨度侵占）→ 视觉误归属。
  锚 grok build_scope 整簇定位语义的保守后处理近似：不动列分配与
  barycenter 序，只把整簇沿平移轴推离——TD/BT 纵轴下移、LR/RL 横轴
  右移。最深组优先（子组先脱离，父组携带子孙刚体随动）；障碍 =
  非本子树节点盒 ∪ 非本子树的其它组框；迭代至不动点（上限防 pathology）。 }
procedure ResolveClusterOverlaps(var G: TMermaidGraph);
var
  LPasses, LChanged: Integer;
  LG, LG2, I, J, N, LShift: Integer;
  LDepth: array of Integer;
  LOrder: array of Integer;   { 组下标，深度降序 }
  LRl, LRr, LRt, LRb: Integer;
  LOl, LOr, LOt, LOb: Integer;

  function NodeInSubtree(ANode, AGroup: Integer): Boolean;
  var
    K: Integer;
    LC: TGroupChain;
  begin
    Result := True;
    if G.GroupOf[ANode] < 0 then
      Exit(False);
    GroupChain(G, G.GroupOf[ANode], LC);
    for K := 0 to System.Length(LC) - 1 do
      if LC[K] = AGroup then
        Exit(True);
    Result := False;
  end;

  { AFrom 自身或其祖先链含 ATarget }
  function DescendsTo(AFrom, ATarget: Integer): Boolean;
  begin
    Result := False;
    while AFrom >= 0 do
    begin
      if AFrom = ATarget then
        Exit(True);
      AFrom := G.Groups[AFrom].Parent;
    end;
  end;

begin
  N := System.Length(G.Nodes);
  if (N = 0) or (System.Length(G.Groups) = 0) then
    Exit;
  SetLength(LDepth, System.Length(G.Groups));
  SetLength(LOrder, System.Length(G.Groups));
  for LG := 0 to System.Length(G.Groups) - 1 do
  begin
    LDepth[LG] := 0;
    I := LG;
    while G.Groups[I].Parent >= 0 do
    begin
      Inc(LDepth[LG]);
      I := G.Groups[I].Parent;
    end;
    LOrder[LG] := LG;
  end;
  { 插入排序：深度降序（组数小） }
  for I := 1 to System.Length(LOrder) - 1 do
  begin
    J := I;
    while (J > 0) and (LDepth[LOrder[J]] > LDepth[LOrder[J - 1]]) do
    begin
      LG := LOrder[J];
      LOrder[J] := LOrder[J - 1];
      LOrder[J - 1] := LG;
      Dec(J);
    end;
  end;
  LPasses := 0;
  repeat
    Inc(LPasses);
    LChanged := 0;
    for I := 0 to System.Length(LOrder) - 1 do
    begin
      LG := LOrder[I];
      GroupRect(G, LG, LRl, LRr, LRt, LRb);
      if LRr < LRl then
        Continue;
      { 平移需求 = 各障碍推离量最大值 }
      LShift := 0;
      for J := 0 to N - 1 do
      begin
        if NodeInSubtree(J, LG) then
          Continue;
        if ((G.Dir = mdLR) or (G.Dir = mdRL)) then
        begin
          if (G.Nodes[J].Y <= LRb) and
             (G.Nodes[J].Y + G.Nodes[J].H >= LRt) and
             (G.Nodes[J].X <= LRr) and
             (G.Nodes[J].X + G.Nodes[J].W >= LRl) and
             (G.Nodes[J].X + G.Nodes[J].W + 1 - LRl > LShift) then
            LShift := G.Nodes[J].X + G.Nodes[J].W + 1 - LRl;
        end
        else
        begin
          if (G.Nodes[J].X <= LRr) and
             (G.Nodes[J].X + G.Nodes[J].W >= LRl) and
             (G.Nodes[J].Y <= LRb) and
             (G.Nodes[J].Y + G.Nodes[J].H >= LRt) and
             (G.Nodes[J].Y + G.Nodes[J].H + 1 - LRt > LShift) then
            LShift := G.Nodes[J].Y + G.Nodes[J].H + 1 - LRt;
        end;
      end;
      { 异组框障碍（互不隶属才计）——防本簇被推进另一簇框内 }
      for LG2 := 0 to System.Length(G.Groups) - 1 do
      begin
        if (LG2 = LG) or DescendsTo(LG2, LG) or DescendsTo(LG, LG2) then
          Continue;
        GroupRect(G, LG2, LOl, LOr, LOt, LOb);
        if LOr < LOl then
          Continue;
        if (G.Dir = mdLR) or (G.Dir = mdRL) then
        begin
          if (LOt <= LRb) and (LOb >= LRt) and (LOl <= LRr) and
             (LOr >= LRl) and (LOr + 1 - LRl > LShift) then
            LShift := LOr + 1 - LRl;
        end
        else
        begin
          if (LOl <= LRr) and (LOr >= LRl) and (LOt <= LRb) and
             (LOb >= LRt) and (LOb + 1 - LRt > LShift) then
            LShift := LOb + 1 - LRt;
        end;
      end;
      if LShift > 0 then
      begin
        { 刚体平移：LG 子树全体成员沿轴推移 }
        for J := 0 to N - 1 do
          if NodeInSubtree(J, LG) then
            if (G.Dir = mdLR) or (G.Dir = mdRL) then
              Inc(G.Nodes[J].X, LShift)
            else
              Inc(G.Nodes[J].Y, LShift);
        LChanged := 1;
      end;
    end;
  until (LChanged = 0) or (LPasses > 4 * N + 8);
end;

{ subgraph 单层组盒：组内节点包围盒扩 1 格 + 顶行标题（锚 grok 组框；
  平移由调用方在布局坐标上完成） }
procedure DrawGroupBoxes(var C: TCanvas; const G: TMermaidGraph);
var
  LG, X: Integer;
  LMinX, LMaxX, LMinY, LMaxY: Integer;
  LTitle: string;
  LTw: Integer;
  LCx: Integer;
begin
  for LG := 0 to System.Length(G.Groups) - 1 do
  begin
    GroupRect(G, LG, LMinX, LMaxX, LMinY, LMaxY);
    if LMaxX < LMinX then
      Continue;   { 空组不画框 }
    { 顶行：┌─ title ─┐ }
    CvSet(C, LMinX, LMinY, '┌');
    CvSet(C, LMaxX, LMinY, '┐');
    LTitle := TruncateToWidth(G.Groups[LG].Caption, LMaxX - LMinX - 2);
    LTw := Integer(StringDisplayWidth(LTitle));
    LCx := LMinX + 1 + (LMaxX - LMinX - 1 - LTw) div 2;
    for X := LMinX + 1 to LMaxX - 1 do
      CvSet(C, X, LMinY, '─');
    if LTw > 0 then
      CvSet(C, LCx, LMinY, LTitle);
    { 侧线 }
    for X := LMinY + 1 to LMaxY - 1 do
    begin
      CvSet(C, LMinX, X, '│');
      CvSet(C, LMaxX, X, '│');
    end;
    { 底行 }
    CvSet(C, LMinX, LMaxY, '└');
    CvSet(C, LMaxX, LMaxY, '┘');
    for X := LMinX + 1 to LMaxX - 1 do
      CvSet(C, X, LMaxY, '─');
  end;
end;

{ 反向边判定（与 DrawEdgesTd/Lr Anchors OK 含跨组外扩精确一致）：
  True = 反向 → 母线绕行。TD/BT 比行（源组底/顶行、目标组顶/底行）、
  LR/RL 比列（源组右/左缘、目标组左/右缘）；仅 LFG<>LDG 时外扩组缘、
  否则盒缘——Anchors 同规则。刀 36：组缘 = 边端点锚定组（分歧语义，
  嵌套下防穿外层框线；单层与 GroupOf 等价）；**同层（目标锚行 = 源
  锚行，嵌套紧贴场景：外层框顶 = 内层框顶-1，外部节点贴组框）判正向
  直连**——单层相邻 rank gap=2 永不触发，零回归。AssignBackLanes
  染色与绘制共用此判定，杜绝「布局未染色退化 lane 0」类分叉。 }
function IsBackEdge(const G: TMermaidGraph; AFrom, ATo: Integer): Boolean;
var
  LFG, LDG: Integer;
  L1, L2, L3, L4: Integer;
  YA, YB: Integer;
  XA, XB: Integer;
begin
  LFG := EdgeAnchorGroup(G, AFrom, ATo, True);
  LDG := EdgeAnchorGroup(G, AFrom, ATo, False);
  case G.Dir of
    mdTD:
      begin
        YA := G.Nodes[AFrom].Y + G.Nodes[AFrom].H;   { 源盒底行 }
        YB := G.Nodes[ATo].Y;                        { 目标盒顶行 }
        if LFG <> LDG then
        begin
          if LFG >= 0 then
          begin
            GroupRect(G, LFG, L1, L2, L3, L4);
            YA := L4;                                { 源组底行 }
          end;
          if LDG >= 0 then
          begin
            GroupRect(G, LDG, L1, L2, L3, L4);
            YB := L3;                                { 目标组顶行 }
          end;
        end;
        Result := not (YB >= YA);
      end;
    mdBT:
      begin
        YA := G.Nodes[AFrom].Y;                      { 源盒顶行 }
        YB := G.Nodes[ATo].Y + G.Nodes[ATo].H - 1;   { 目标盒底行 }
        if LFG <> LDG then
        begin
          if LFG >= 0 then
          begin
            GroupRect(G, LFG, L1, L2, L3, L4);
            YA := L3;                                { 源组顶行 }
          end;
          if LDG >= 0 then
          begin
            GroupRect(G, LDG, L1, L2, L3, L4);
            YB := L4;                                { 目标组底行 }
          end;
        end;
        Result := not (YA >= YB);
      end;
    mdLR:
      begin
        XA := G.Nodes[AFrom].X + G.Nodes[AFrom].W;   { 源盒右缘 }
        XB := G.Nodes[ATo].X - 1;                    { 目标盒左缘 }
        if LFG <> LDG then
        begin
          if LFG >= 0 then
          begin
            GroupRect(G, LFG, L1, L2, L3, L4);
            XA := L2;                                { 源组右缘 }
          end;
          if LDG >= 0 then
          begin
            GroupRect(G, LDG, L1, L2, L3, L4);
            XB := L1 - 1;                            { 目标组左缘前一列 }
            if XB < 0 then
              XB := L1;                              { 组贴左边界 → 框线上 }
          end;
        end;
        Result := not (XB >= XA);
      end;
    mdRL:
      begin
        XA := G.Nodes[AFrom].X - 1;                  { 源盒左缘 }
        XB := G.Nodes[ATo].X + G.Nodes[ATo].W;       { 目标盒右缘 }
        if LFG <> LDG then
        begin
          if LFG >= 0 then
          begin
            GroupRect(G, LFG, L1, L2, L3, L4);
            XA := L1;                                { 源组左缘 }
          end;
          if LDG >= 0 then
          begin
            GroupRect(G, LDG, L1, L2, L3, L4);
            XB := L2;                                { 目标组右缘 }
          end;
        end;
        Result := not (XA >= XB);
      end;
  end;
end;

{ 自环边（From=Dest，锚 grok route_self）。刀 51 方向感知：
  TD/LR/RL→TD/BT 盒下/盒上环（底框 ┬ 接出 → 下 1 → ╰ → 横走 → ╯ →
  ▲ 头指回盒底；BT = grok 翻面等效盒上环）；
  LR/RL 侧环（mermaid JS 语义）——LR 右侧（├ 右框接出 → ─ → ╮ →
  │ → ╯ → ◀ 头指回盒右缘）、RL 左侧镜像（╭─┤ 出 / ╰─▶ 回）。
  留位：TD/BT 由 LExtra 行 + 盒最窄 7；LR/RL 由盒增高 5 + 列间隙
  （≥ kGapX=3）+ 布局侧伸垫。实线直线段走掩码（CvBits——与跨过的
  正向边合并 ┼），点线 CvSet 字面（╎/╌）；角标 CvSet 圆角（掩码表
  无圆角字型，交叉退化一 cell = 既有 dotted 行为类）。
  标签：TD/BT 盒右侧头行；LR/RL 盒下首行左对齐。 }
procedure DrawSelfLoop(var C: TCanvas; const G: TMermaidGraph;
  E: Integer);
var
  N: Integer;
  LEdge: Integer;   { 出线框边行（BT=顶、其余=底；侧环不用） }
  LExitX, LRetX, LX, LY: Integer;
  LExitY, LRetY, LMidCol, LOutCol: Integer;
  LV, LH: string;
  LCorner1, LCorner2, LHead: string;
  LCap: string;
begin
  N := G.Edges[E].From;
  if IsDotted(G.Edges[E].Kind) then
  begin
    LV := '╎';
    LH := '╌';
  end
  else
  begin
    LV := '│';
    LH := '─';
  end;
  if (G.Dir = mdLR) or (G.Dir = mdRL) then
  begin
    { 侧环：双端点行 Y+1 出 / Y+H-2 回（布局保证 H≥5） }
    LExitY := G.Nodes[N].Y + 1;
    LRetY := G.Nodes[N].Y + G.Nodes[N].H - 2;
    if LRetY <= LExitY then
      Exit;   { 防御：布局未增高 }
    if G.Dir = mdLR then
    begin
      LMidCol := G.Nodes[N].X + G.Nodes[N].W;
      LOutCol := LMidCol + 1;
      CvSet(C, G.Nodes[N].X + G.Nodes[N].W - 1, LExitY, '├');
      if IsDotted(G.Edges[E].Kind) then
        CvSet(C, LMidCol, LExitY, LH)
      else
        CvBits(C, LMidCol, LExitY, kbL or kbR);
      CvSet(C, LOutCol, LExitY, '╮');
      for LY := LExitY + 1 to LRetY - 1 do
        if IsDotted(G.Edges[E].Kind) then
          CvSet(C, LOutCol, LY, LV)
        else
          CvBits(C, LOutCol, LY, kbU or kbD);
      CvSet(C, LOutCol, LRetY, '╯');
      CvSet(C, LMidCol, LRetY, '◀');
    end
    else
    begin
      LMidCol := G.Nodes[N].X - 1;
      LOutCol := LMidCol - 1;
      CvSet(C, G.Nodes[N].X, LExitY, '┤');
      if IsDotted(G.Edges[E].Kind) then
        CvSet(C, LMidCol, LExitY, LH)
      else
        CvBits(C, LMidCol, LExitY, kbL or kbR);
      CvSet(C, LOutCol, LExitY, '╭');
      for LY := LExitY + 1 to LRetY - 1 do
        if IsDotted(G.Edges[E].Kind) then
          CvSet(C, LOutCol, LY, LV)
        else
          CvBits(C, LOutCol, LY, kbU or kbD);
      CvSet(C, LOutCol, LRetY, '╰');
      CvSet(C, LMidCol, LRetY, '▶');
    end;
    { 标签：盒下首行左对齐 }
    if G.Edges[E].Caption <> '' then
    begin
      LCap := TruncateToWidth(G.Edges[E].Caption, kMermaidLabelWidth);
      CvSet(C, G.Nodes[N].X, G.Nodes[N].Y + G.Nodes[N].H, LCap);
    end;
    Exit;
  end;
  LExitX := G.Nodes[N].X + (G.Nodes[N].W div 2) + 1;
  LRetX := G.Nodes[N].X + G.Nodes[N].W - 2;
  if LRetX <= LExitX then
    Exit;   { 盒过窄（布局已保证 ≥7，双保险） }
  if G.Dir = mdBT then
  begin
    LEdge := G.Nodes[N].Y;
    LCorner1 := '╭';   { 下→右 }
    LCorner2 := '╮';   { 左→下 }
    LHead := '▼';
  end
  else
  begin
    LEdge := G.Nodes[N].Y + G.Nodes[N].H - 1;
    LCorner1 := '╰';   { 上→右 }
    LCorner2 := '╯';   { 左→上 }
    LHead := '▲';
  end;
  if G.Dir = mdBT then
  begin
    CvSet(C, LExitX, LEdge, '┴');
    CvSet(C, LExitX, LEdge - 1, LV);
    CvSet(C, LExitX, LEdge - 2, LCorner1);
    for LX := LExitX + 1 to LRetX - 1 do
      CvSet(C, LX, LEdge - 2, LH);
    CvSet(C, LRetX, LEdge - 2, LCorner2);
    CvSet(C, LRetX, LEdge - 1, LHead);
  end
  else
  begin
    CvSet(C, LExitX, LEdge, '┬');
    CvSet(C, LExitX, LEdge + 1, LV);
    CvSet(C, LExitX, LEdge + 2, LCorner1);
    for LX := LExitX + 1 to LRetX - 1 do
      CvSet(C, LX, LEdge + 2, LH);
    CvSet(C, LRetX, LEdge + 2, LCorner2);
    CvSet(C, LRetX, LEdge + 1, LHead);
  end;
  { 自环标签：盒右侧、头行 }
  if G.Edges[E].Caption <> '' then
  begin
    LCap := TruncateToWidth(G.Edges[E].Caption, kMermaidLabelWidth);
    if G.Dir = mdBT then
      CvSet(C, G.Nodes[N].X + G.Nodes[N].W + 1, LEdge - 1, LCap)
    else
      CvSet(C, G.Nodes[N].X + G.Nodes[N].W + 1, LEdge + 1, LCap);
  end;
end;

{ TD 布线：源底 → 通道中点 → 目的顶。两遍：先画线（掩码 + dotted
  文本 + 标签 + 卡度），再统一画两端头 glyph——同源多边共用锚点格
  时，头字符不被后画边的线覆盖。 }
procedure DrawEdgesTd(var C: TCanvas; const G: TMermaidGraph);
var
  E, LRow: Integer;
  LCxS, LCxD, LCyS, LCyD, LMidY, LCX: Integer;
  LH1, LH2: string;
  LFG, LDG: Integer;
  L1, L2, L3, L4: Integer;
  LOK: Boolean;
  LBusX, LSy, LTy: Integer;
  LBusLanes: Integer;   { 反向边母线层数（画布右侧母线区宽） }
  LBusTotal: Integer;   { 反向边母线区总宽（各层间距和） }
  K: Integer;
  LTagN: Integer;   { 同母线同位标签前序计数（错行偏移） }
  LTagRow: Integer;
  LKSy, LKTy: Integer;
  LHeadX: Integer;   { 反向边目标汇入列（组内 → 组右缘外 1 列） }
  LSrcX: Integer;    { 反向边源端头列（组内 → 组右缘外 1 列） }
  LHeadY: Integer;

  { 锚点计算（含跨组外扩：TD From 组底行/Dest 组顶行；BT 镜像
    From 组顶行/Dest 组底行；OK=正常方向，False → 反向母线绕行） }
  procedure Anchors(E: Integer; out XS, YS, XD, YD: Integer;
    out OK: Boolean);
  begin
    XS := G.Nodes[G.Edges[E].From].X +
      (G.Nodes[G.Edges[E].From].W div 2);
    XD := G.Nodes[G.Edges[E].Dest].X +
      (G.Nodes[G.Edges[E].Dest].W div 2);
    if G.Dir = mdBT then
    begin
      { BT：rank0 在底 → 源从顶出、目标从底入（向上） }
      YS := G.Nodes[G.Edges[E].From].Y;
      YD := G.Nodes[G.Edges[E].Dest].Y + G.Nodes[G.Edges[E].Dest].H - 1;
    end
    else
    begin
      YS := G.Nodes[G.Edges[E].From].Y + G.Nodes[G.Edges[E].From].H;
      YD := G.Nodes[G.Edges[E].Dest].Y;
    end;
    LFG := EdgeAnchorGroup(G, G.Edges[E].From, G.Edges[E].Dest, True);
    LDG := EdgeAnchorGroup(G, G.Edges[E].From, G.Edges[E].Dest, False);
    if LFG <> LDG then
    begin
      if LFG >= 0 then
      begin
        GroupRect(G, LFG, L1, L2, L3, L4);
        if G.Dir = mdBT then
          YS := L3
        else
          YS := L4;
      end;
      if LDG >= 0 then
      begin
        GroupRect(G, LDG, L1, L2, L3, L4);
        if G.Dir = mdBT then
          YD := L4
        else
          YD := L3;
      end;
    end;
    { 反向判定统一走 IsBackEdge（含跨组组缘外扩）——与 AssignBackLanes
      染色同一判定源，杜绝跨组反向边未染色退化 }
    OK := not IsBackEdge(G, G.Edges[E].From, G.Edges[E].Dest);
  end;

  { 反向边头 glyph：母线水平进入（右缘 → 目标右缘），两端 ◀ 水平朝左；
    三角 ◁；菱形/空心菱形无方向 }
  function BackGlyph(AHead: TMermaidHead): string;
  begin
    case AHead of
      mhTriangle: Result := '◁';
      mhDiamondFill: Result := '◆';
      mhDiamondOpen: Result := '◇';
      mhOpen: Result := '○';
    else
      Result := '◀';
    end;
  end;

begin
  { 反向边母线层数（画布右侧母线区宽；slot 0 贴内容侧，锚 grok
    lane_base + edge_lane）。单反向边 → 层 1 → 母线列 = C.W-1
    （与既有渲染完全一致）。 }
  LBusLanes := 0;
  for E := 0 to System.Length(G.Edges) - 1 do
    if G.Edges[E].BusSlot + 1 > LBusLanes then
      LBusLanes := G.Edges[E].BusSlot + 1;
  if LBusLanes < 1 then
    LBusLanes := 1;   { 防御：无反向边/槽位越界时钳制 lane 0
                        （刀 29 后染色与绘制同源，正常不触发） }
  { 母线区总宽 = 各层间距和（布局未填充 BusLaneSpans → 退化为层数，
    与原列相邻行为一致） }
  LBusTotal := 0;
  for K := 0 to System.Length(G.BusLaneSpans) - 1 do
    Inc(LBusTotal, G.BusLaneSpans[K]);
  if LBusTotal < LBusLanes then
    LBusTotal := LBusLanes;
  { 第一遍：线 + 标签 }
  for E := 0 to System.Length(G.Edges) - 1 do
  begin
    if G.Edges[E].From = G.Edges[E].Dest then
    begin
      DrawSelfLoop(C, G, E);
      Continue;
    end;
    Anchors(E, LCxS, LCyS, LCxD, LCyD, LOK);
    if LOK then
    begin
      LHeadY := LCyD - 1;
      if G.Dir = mdBT then
        LHeadY := LCyD + 1;
      LMidY := (LCyS + LCyD) div 2;
      if G.Dir = mdBT then
        LMidY := (LCyS + LHeadY) div 2;   { BT：水平段让开头行 }
      if (LCxS = LCxD) then
      begin
        CvLineV(C, LCxS, LCyS, LHeadY);
      end
      else
      begin
        CvLineV(C, LCxS, LCyS, LMidY);
        CvLineH(C, LMidY, LCxS, LCxD);
        CvLineV(C, LCxD, LMidY, LHeadY);
      end;
      { dotted 线文本覆盖 }
      if IsDotted(G.Edges[E].Kind) then
      begin
        if (LCxS = LCxD) then
        begin
          for LRow := LCyS to LHeadY do
            CvSet(C, LCxS, LRow, '┆');
        end
        else
        begin
          for LRow := LCyS to LMidY do
            CvSet(C, LCxS, LRow, '┆');
          for LCX := LCxS to LCxD do
            CvSet(C, LCX, LMidY, '┄');
          for LRow := LMidY to LHeadY do
            CvSet(C, LCxD, LRow, '┆');
        end;
      end;
      { 边标签：水平段行（中点居中；超宽右贴边缘并截断） }
      if G.Edges[E].Caption <> '' then
      begin
        LCX := (LCxS + LCxD) div 2 -
          Integer(StringDisplayWidth(G.Edges[E].Caption)) div 2;
        if LCX < 1 then
          LCX := 1;
        CvSet(C, LCX, LMidY,
          TruncateToWidth(G.Edges[E].Caption, kMermaidLabelWidth));
      end;
    end
    else
    begin
      { 反向边（环闭合/同层）：右母线绕行（锚 grok route_back：
        源右缘 → 母线列 → 目标右缘，头 ◀ 水平进入）。母线列按
        染色槽位累计间距：C.W-Total+CumSum(slot)（slot 0 贴内容侧；
        间距 = 层内最大标签宽+1 → 相邻母线同位标签不重叠） }
      LBusX := C.W - LBusTotal;
      for K := 0 to G.Edges[E].BusSlot - 1 do
        if K < System.Length(G.BusLaneSpans) then
          Inc(LBusX, G.BusLaneSpans[K]);
      if LBusX < C.W - LBusTotal then
        LBusX := C.W - LBusTotal;   { 防御：槽位越界钳制 lane 0 }
      LSy := G.Nodes[G.Edges[E].From].Y +
        (G.Nodes[G.Edges[E].From].H div 2);
      LTy := G.Nodes[G.Edges[E].Dest].Y +
        (G.Nodes[G.Edges[E].Dest].H div 2);
      { 目标汇入列：目标锚定组（分歧语义，嵌套下防穿外层框线）→
        组右缘外 1 列（头 ◀ 贴组框右线）；否则盒右缘 }
      LDG := BackAnchorGroup(G, G.Edges[E].From, G.Edges[E].Dest,
        False);
      LHeadX := G.Nodes[G.Edges[E].Dest].X +
        G.Nodes[G.Edges[E].Dest].W;
      if LDG >= 0 then
      begin
        GroupRect(G, LDG, L1, L2, L3, L4);
        LHeadX := L2 + 1;
      end;
      { 水平段跳过兄弟盒内格（同 rank 并排盒不画穿） }
      CvLineHSkipBoxes(C, G, LSy, G.Nodes[G.Edges[E].From].X +
        G.Nodes[G.Edges[E].From].W, LBusX);
      CvLineV(C, LBusX, LSy, LTy);
      CvLineHSkipBoxes(C, G, LTy, LHeadX, LBusX);
      if IsDotted(G.Edges[E].Kind) then
      begin
        for LCX := G.Nodes[G.Edges[E].From].X +
          G.Nodes[G.Edges[E].From].W to LBusX do
          if not InNodeBox(G, LCX, LSy) then
            CvSet(C, LCX, LSy, '┄');
        if LSy <= LTy then
          for LRow := LSy to LTy do
            CvSet(C, LBusX, LRow, '┆')
        else
          for LRow := LTy to LSy do
            CvSet(C, LBusX, LRow, '┆');
        for LCX := LHeadX to LBusX do
          if not InNodeBox(G, LCX, LTy) then
            CvSet(C, LCX, LTy, '┄');
      end;
      { 反向边标签在第二遍统一画（头后，恒在线上层） }
    end;
  end;
  { 第二遍：两端头 glyph + 反向边标签（最后统一画，覆盖线文本） }
  for E := 0 to System.Length(G.Edges) - 1 do
  begin
    if G.Edges[E].From = G.Edges[E].Dest then
      Continue;   { 自环头已在 DrawSelfLoop 画完 }
    Anchors(E, LCxS, LCyS, LCxD, LCyD, LOK);
    if LOK then
    begin
      LH1 := HeadGlyph(G.Edges[E].Tail, G.Dir, True);
      LH2 := HeadGlyph(G.Edges[E].Head, G.Dir, False);
      if LH1 <> '' then
        CvSet(C, LCxS, LCyS, LH1);
      if LH2 <> '' then
      begin
        LHeadY := LCyD - 1;
        if G.Dir = mdBT then
          LHeadY := LCyD + 1;
        CvSet(C, LCxD, LHeadY, LH2);
      end;
    end
    else
    begin
      LSy := G.Nodes[G.Edges[E].From].Y +
        (G.Nodes[G.Edges[E].From].H div 2);
      LTy := G.Nodes[G.Edges[E].Dest].Y +
        (G.Nodes[G.Edges[E].Dest].H div 2);
      LHeadX := G.Nodes[G.Edges[E].Dest].X +
        G.Nodes[G.Edges[E].Dest].W;
      LFG := BackAnchorGroup(G, G.Edges[E].From, G.Edges[E].Dest, True);
      LDG := BackAnchorGroup(G, G.Edges[E].From, G.Edges[E].Dest, False);
      if LDG >= 0 then
      begin
        GroupRect(G, LDG, L1, L2, L3, L4);
        LHeadX := L2 + 1;
      end;
      { 源端头列：源锚定组 → 组右缘外 1 列（否则骑组右线） }
      LSrcX := G.Nodes[G.Edges[E].From].X +
        G.Nodes[G.Edges[E].From].W;
      if LFG >= 0 then
      begin
        GroupRect(G, LFG, L1, L2, L3, L4);
        LSrcX := L2 + 1;
      end;
      LH1 := BackGlyph(G.Edges[E].Tail);
      LH2 := BackGlyph(G.Edges[E].Head);
      if LH1 <> '' then
        CvSet(C, LSrcX, LSy, LH1);
      if LH2 <> '' then
        CvSet(C, LHeadX, LTy, LH2);
      { 反向边标签：母线列左侧右对齐、中点行。同母线同位（同 slot
        同中点行）标签按 E 序依次下移错行（锚 grok lane_shared_label）；
        候选行落节点盒行 → 回退中点（同位撞掉保底，不覆盖盒/框线） }
      if G.Edges[E].Caption <> '' then
      begin
        LBusX := C.W - LBusTotal;
        for K := 0 to G.Edges[E].BusSlot - 1 do
          if K < System.Length(G.BusLaneSpans) then
            Inc(LBusX, G.BusLaneSpans[K]);
        LTagN := 0;
        for K := 0 to E - 1 do
          if (G.Edges[K].From <> G.Edges[K].Dest) and
             (G.Edges[K].Caption <> '') and
             (G.Edges[K].BusSlot = G.Edges[E].BusSlot) then
          begin
            LKSy := G.Nodes[G.Edges[K].From].Y +
              (G.Nodes[G.Edges[K].From].H div 2);
            LKTy := G.Nodes[G.Edges[K].Dest].Y +
              (G.Nodes[G.Edges[K].Dest].H div 2);
            if (LKSy + LKTy) div 2 = (LSy + LTy) div 2 then
              Inc(LTagN);
          end;
        LTagRow := (LSy + LTy) div 2 + LTagN;
        for K := 0 to System.Length(G.Nodes) - 1 do
          if (LTagRow >= G.Nodes[K].Y) and
             (LTagRow <= G.Nodes[K].Y + G.Nodes[K].H - 1) then
            LTagRow := (LSy + LTy) div 2;   { 落盒行 → 回退中点 }
        LCX := LBusX - Integer(StringDisplayWidth(G.Edges[E].Caption));
        if LCX < 0 then
          LCX := 0;
        CvSet(C, LCX, LTagRow,
          TruncateToWidth(G.Edges[E].Caption, kMermaidLabelWidth));
      end;
    end;
  end;
end;

{ LR 布线：源右 → 通道中点 → 目的左。两遍：线 + 统一头（同 TD）。 }
procedure DrawEdgesLr(var C: TCanvas; const G: TMermaidGraph);
var
  E, LX: Integer;
  LCxS, LCxD, LCyS, LCyD, LMidX, LRow: Integer;
  LH1, LH2: string;
  LFG, LDG: Integer;
  L1, L2, L3, L4: Integer;
  LOK: Boolean;
  LCap: string;
  LCapW: Integer;
  LBusLanes: Integer;   { 反向边母线层数（画布底部母线区高） }
  LBusTotal: Integer;   { 反向边母线区总高（各层间距和） }
  K: Integer;
  LTagCol: Integer;
  LKSx, LKTx: Integer;
  LBusY, LSx, LTx: Integer;
  LHeadY: Integer;   { 反向边目标汇入行（组内 → 组底缘外 1 行） }
  LSrcY: Integer;    { 反向边源端头行（组内 → 组底缘外 1 行） }

  { 锚点计算（含跨组外扩：LR From 组右缘/Dest 组左缘；RL 镜像
    From 组左缘/Dest 组右缘；OK=正常方向，False → 反向母线绕行） }
  procedure Anchors(E: Integer; out XS, YS, XD, YD: Integer;
    out OK: Boolean);
  begin
    if G.Dir = mdRL then
    begin
      { RL：rank0 最右 → 源从左缘出、目标从右缘入（向左） }
      XS := G.Nodes[G.Edges[E].From].X - 1;
      XD := G.Nodes[G.Edges[E].Dest].X + G.Nodes[G.Edges[E].Dest].W;
    end
    else
    begin
      XS := G.Nodes[G.Edges[E].From].X + G.Nodes[G.Edges[E].From].W;
      XD := G.Nodes[G.Edges[E].Dest].X - 1;
    end;
    YS := G.Nodes[G.Edges[E].From].Y +
      (G.Nodes[G.Edges[E].From].H div 2);
    YD := G.Nodes[G.Edges[E].Dest].Y +
      (G.Nodes[G.Edges[E].Dest].H div 2);
    LFG := EdgeAnchorGroup(G, G.Edges[E].From, G.Edges[E].Dest, True);
    LDG := EdgeAnchorGroup(G, G.Edges[E].From, G.Edges[E].Dest, False);
    if LFG <> LDG then
    begin
      if LFG >= 0 then
      begin
        GroupRect(G, LFG, L1, L2, L3, L4);
        if G.Dir = mdRL then
          XS := L1
        else
          XS := L2;
      end;
      if LDG >= 0 then
      begin
        GroupRect(G, LDG, L1, L2, L3, L4);
        if G.Dir = mdRL then
          XD := L2
        else
        begin
          XD := L1 - 1;
          if XD < 0 then
            XD := L1;   { 组贴左边界 → 箭头画在框线上 }
        end;
      end;
    end;
    { 反向判定统一走 IsBackEdge（含跨组组缘外扩）——与 AssignBackLanes
      染色同一判定源，杜绝跨组反向边未染色退化 }
    OK := not IsBackEdge(G, G.Edges[E].From, G.Edges[E].Dest);
  end;

  { 反向边头 glyph：底母线进入（底缘 → 目标底缘），两端 ▲ 垂直朝上；
    三角 △；菱形/空心菱形无方向 }
  function BackGlyphLr(AHead: TMermaidHead): string;
  begin
    case AHead of
      mhTriangle: Result := '△';
      mhDiamondFill: Result := '◆';
      mhDiamondOpen: Result := '◇';
      mhOpen: Result := '○';
    else
      Result := '▲';
    end;
  end;

begin
  { 反向边母线层数（画布底部母线区高；slot 0 贴内容侧）。单反向边
    → 层 1 → 母线行 = C.H-1（与既有渲染完全一致）。 }
  LBusLanes := 0;
  for E := 0 to System.Length(G.Edges) - 1 do
    if G.Edges[E].BusSlot + 1 > LBusLanes then
      LBusLanes := G.Edges[E].BusSlot + 1;
  if LBusLanes < 1 then
    LBusLanes := 1;   { 防御：无反向边/槽位越界时钳制 lane 0
                        （刀 29 后染色与绘制同源，正常不触发） }
  { 母线区总高 = 各层间距和（布局未填充 BusLaneSpans → 退化为层数，
    与原行相邻行为一致） }
  LBusTotal := 0;
  for K := 0 to System.Length(G.BusLaneSpans) - 1 do
    Inc(LBusTotal, G.BusLaneSpans[K]);
  if LBusTotal < LBusLanes then
    LBusTotal := LBusLanes;
  { 第一遍：线 + 标签 }
  for E := 0 to System.Length(G.Edges) - 1 do
  begin
    if G.Edges[E].From = G.Edges[E].Dest then
    begin
      DrawSelfLoop(C, G, E);
      Continue;
    end;
    Anchors(E, LCxS, LCyS, LCxD, LCyD, LOK);
    if LOK then
    begin
      LMidX := (LCxS + LCxD) div 2;
      if (LCyS = LCyD) then
      begin
        CvLineH(C, LCyS, LCxS, LCxD);
      end
      else
      begin
        CvLineH(C, LCyS, LCxS, LMidX);
        CvLineV(C, LMidX, LCyS, LCyD);
        CvLineH(C, LCyD, LMidX, LCxD);
      end;
      if IsDotted(G.Edges[E].Kind) then
      begin
        if (LCyS = LCyD) then
        begin
          for LX := LCxS to LCxD do
            CvSet(C, LX, LCyS, '┄');
        end
        else
        begin
          for LX := LCxS to LMidX do
            CvSet(C, LX, LCyS, '┄');
          { 垂直段：源/目标行高低不定 → 双向扫描（降序 for 会空转） }
          if LCyS <= LCyD then
            for LRow := LCyS to LCyD do
              CvSet(C, LMidX, LRow, '┆')
          else
            for LRow := LCyD to LCyS do
              CvSet(C, LMidX, LRow, '┆');
          for LX := LMidX to LCxD do
            CvSet(C, LX, LCyD, '┄');
        end;
      end;
      { 边标签：水平段中点居中（gap 已按标签宽自适应，见 LayoutFlowchart） }
      if G.Edges[E].Caption <> '' then
      begin
        LCap := TruncateToWidth(G.Edges[E].Caption, kMermaidLabelWidth);
        LCapW := Integer(StringDisplayWidth(LCap));
        LRow := (LCyS + LCyD) div 2;
        if LRow < 0 then
          LRow := 0;
        CvSet(C, LMidX - (LCapW div 2), LRow, LCap);
      end;
    end
    else
    begin
      { 反向边（环闭合/同层）：底母线绕行（锚 grok route_back_lr：
        源底缘 → 母线行 → 目标底缘，头 ▲ 垂直向上）。母线行按
        染色槽位累计间距：C.H-Total+CumSum(slot)（slot 0 贴内容侧；
        间距 = 层内最大标签宽+1 → 相邻母线同位标签不重叠） }
      LBusY := C.H - LBusTotal;
      for K := 0 to G.Edges[E].BusSlot - 1 do
        if K < System.Length(G.BusLaneSpans) then
          Inc(LBusY, G.BusLaneSpans[K]);
      if LBusY < C.H - LBusTotal then
        LBusY := C.H - LBusTotal;   { 防御：槽位越界钳制 lane 0 }
      LSx := G.Nodes[G.Edges[E].From].X +
        (G.Nodes[G.Edges[E].From].W div 2);
      LTx := G.Nodes[G.Edges[E].Dest].X +
        (G.Nodes[G.Edges[E].Dest].W div 2);
      { 目标汇入行：目标锚定组 → 组底缘外 1 行（头 ▲ 贴组框底线）；
        否则盒底缘 }
      LDG := BackAnchorGroup(G, G.Edges[E].From, G.Edges[E].Dest,
        False);
      LHeadY := G.Nodes[G.Edges[E].Dest].Y +
        G.Nodes[G.Edges[E].Dest].H;
      if LDG >= 0 then
      begin
        GroupRect(G, LDG, L1, L2, L3, L4);
        LHeadY := L4 + 1;
      end;
      { 垂直段跳过兄弟盒内格（同列叠放的盒不画穿） }
      CvLineVSkipBoxes(C, G, LSx, G.Nodes[G.Edges[E].From].Y +
        G.Nodes[G.Edges[E].From].H, LBusY);
      CvLineH(C, LBusY, LSx, LTx);
      CvLineVSkipBoxes(C, G, LTx, LHeadY, LBusY);
      if IsDotted(G.Edges[E].Kind) then
      begin
        for LRow := G.Nodes[G.Edges[E].From].Y +
          G.Nodes[G.Edges[E].From].H to LBusY do
          if not InNodeBox(G, LSx, LRow) then
            CvSet(C, LSx, LRow, '┆');
        if LSx <= LTx then
          for LX := LSx to LTx do
            CvSet(C, LX, LBusY, '┄')
        else
          for LX := LTx to LSx do
            CvSet(C, LX, LBusY, '┄');
        for LRow := LHeadY to LBusY do
          if not InNodeBox(G, LTx, LRow) then
            CvSet(C, LTx, LRow, '┆');
      end;
      { 反向边标签在第二遍统一画（头后，恒在线上层） }
    end;
  end;
  { 第二遍：两端头 glyph + 反向边标签（最后统一画） }
  for E := 0 to System.Length(G.Edges) - 1 do
  begin
    if G.Edges[E].From = G.Edges[E].Dest then
      Continue;   { 自环头已在 DrawSelfLoop 画完 }
    Anchors(E, LCxS, LCyS, LCxD, LCyD, LOK);
    if LOK then
    begin
      LH1 := HeadGlyph(G.Edges[E].Tail, G.Dir, True);
      LH2 := HeadGlyph(G.Edges[E].Head, G.Dir, False);
      if LH1 <> '' then
        CvSet(C, LCxS, LCyS, LH1);
      if LH2 <> '' then
        CvSet(C, LCxD, LCyD, LH2);
    end
    else
    begin
      LSx := G.Nodes[G.Edges[E].From].X +
        (G.Nodes[G.Edges[E].From].W div 2);
      LTx := G.Nodes[G.Edges[E].Dest].X +
        (G.Nodes[G.Edges[E].Dest].W div 2);
      LHeadY := G.Nodes[G.Edges[E].Dest].Y +
        G.Nodes[G.Edges[E].Dest].H;
      LFG := BackAnchorGroup(G, G.Edges[E].From, G.Edges[E].Dest, True);
      LDG := BackAnchorGroup(G, G.Edges[E].From, G.Edges[E].Dest, False);
      if LDG >= 0 then
      begin
        GroupRect(G, LDG, L1, L2, L3, L4);
        LHeadY := L4 + 1;
      end;
      { 源端头行：源锚定组 → 组底缘外 1 行（否则骑组底线） }
      LSrcY := G.Nodes[G.Edges[E].From].Y +
        G.Nodes[G.Edges[E].From].H;
      if LFG >= 0 then
      begin
        GroupRect(G, LFG, L1, L2, L3, L4);
        LSrcY := L4 + 1;
      end;
      LH1 := BackGlyphLr(G.Edges[E].Tail);
      LH2 := BackGlyphLr(G.Edges[E].Head);
      if LH1 <> '' then
        CvSet(C, LSx, LSrcY, LH1);
      if LH2 <> '' then
        CvSet(C, LTx, LHeadY, LH2);
      { 反向边标签：底母线中点居中。同母线同位（同 slot 同中点列）
        标签按 E 序依次右移错列，偏移 = 前序同位标签宽 + 1（锚 grok
        lane_shared_label）；候选列落节点盒列 → 回退中点（同位撞掉
        保底，不覆盖盒） }
      if G.Edges[E].Caption <> '' then
      begin
        LBusY := C.H - LBusTotal;
        for K := 0 to G.Edges[E].BusSlot - 1 do
          if K < System.Length(G.BusLaneSpans) then
            Inc(LBusY, G.BusLaneSpans[K]);
        LCap := TruncateToWidth(G.Edges[E].Caption, kMermaidLabelWidth);
        LCapW := Integer(StringDisplayWidth(LCap));
        LTagCol := (LSx + LTx) div 2;
        for K := 0 to E - 1 do
          if (G.Edges[K].From <> G.Edges[K].Dest) and
             (G.Edges[K].Caption <> '') and
             (G.Edges[K].BusSlot = G.Edges[E].BusSlot) then
          begin
            LKSx := G.Nodes[G.Edges[K].From].X +
              (G.Nodes[G.Edges[K].From].W div 2);
            LKTx := G.Nodes[G.Edges[K].Dest].X +
              (G.Nodes[G.Edges[K].Dest].W div 2);
            if (LKSx + LKTx) div 2 = (LSx + LTx) div 2 then
              Inc(LTagCol, Integer(StringDisplayWidth(TruncateToWidth(
                G.Edges[K].Caption, kMermaidLabelWidth))) + 1);
          end;
        CvSet(C, LTagCol - (LCapW div 2), LBusY, LCap);
      end;
    end;
  end;
end;

{ 反向边多母线分层（锚 grok assign_tracks：区间贪心染色 + 同源/
  同目标兼容 + 2 格间隙）。反向边判定公式与 DrawEdgesTd/Lr 的
  Anchors OK 精确一致（BT/RL 镜像）。TD/BT 母线为右侧竖直列、
  span = 母线列上垂直段行区间；LR/RL 母线为底部水平行、
  span = 母线行上水平段列区间。G.Edges[E].BusSlot 写入槽位
  （非反向边 = -1）；返回母线层数（0 = 无反向边）。 }
function AssignBackLanes(var G: TMermaidGraph): Integer;
var
  LSpans: array of TBackSpan;
  LTracks: array of array of Integer;   { 每层：LSpans 下标 }
  LCount: Integer;
  E, I, J, K: Integer;
  LFrom, LTo, LS, LE: Integer;
  LSlot: Integer;
  LCompatible: Boolean;
  LTemp: TBackSpan;
begin
  LCount := 0;
  SetLength(LSpans, System.Length(G.Edges));
  for E := 0 to System.Length(G.Edges) - 1 do
  begin
    G.Edges[E].BusSlot := -1;
    LFrom := G.Edges[E].From;
    LTo := G.Edges[E].Dest;
    if LFrom = LTo then
      Continue;
    { 反向判定统一走 IsBackEdge（含跨组组缘外扩）——与绘制端 Anchors
      OK 同一判定源，跨组反向边亦真实染色 }
    if not IsBackEdge(G, LFrom, LTo) then
      Continue;
    if (G.Dir = mdLR) or (G.Dir = mdRL) then
    begin
      { span = 底母线行上水平段列区间（盒心列） }
      LS := G.Nodes[LFrom].X + (G.Nodes[LFrom].W div 2);
      LE := G.Nodes[LTo].X + (G.Nodes[LTo].W div 2);
    end
    else
    begin
      { span = 右母线列上垂直段行区间（盒中行） }
      LS := G.Nodes[LFrom].Y + (G.Nodes[LFrom].H div 2);
      LE := G.Nodes[LTo].Y + (G.Nodes[LTo].H div 2);
    end;
    if LS > LE then
    begin
      I := LS;
      LS := LE;
      LE := I;
    end;
    LSpans[LCount].S := LS;
    LSpans[LCount].E := LE;
    LSpans[LCount].F := LFrom;
    LSpans[LCount].T := LTo;
    LSpans[LCount].Idx := E;
    Inc(LCount);
  end;
  if LCount = 0 then
    Exit(0);
  SetLength(LSpans, LCount);
  { 按 S 升序插入排序（区间贪心须有序才保证最少层） }
  for I := 1 to LCount - 1 do
  begin
    LTemp := LSpans[I];
    J := I - 1;
    while (J >= 0) and (LSpans[J].S > LTemp.S) do
    begin
      LSpans[J + 1] := LSpans[J];
      Dec(J);
    end;
    LSpans[J + 1] := LTemp;
  end;
  { 贪心：按序取首个全兼容层（锚 grok：区间不相交留 2 格间隙，
    或同源/同目标共用母线——共享出口/入口段，垂直段为公共干线） }
  SetLength(LTracks, 0);
  for I := 0 to LCount - 1 do
  begin
    LSlot := -1;
    for J := 0 to System.Length(LTracks) - 1 do
    begin
      LCompatible := True;
      for K := 0 to System.Length(LTracks[J]) - 1 do
        if not ((LSpans[LTracks[J][K]].E + 2 <= LSpans[I].S) or
                (LSpans[I].E + 2 <= LSpans[LTracks[J][K]].S) or
                (LSpans[LTracks[J][K]].F = LSpans[I].F) or
                (LSpans[LTracks[J][K]].T = LSpans[I].T)) then
        begin
          LCompatible := False;
          Break;
        end;
      if LCompatible then
      begin
        LSlot := J;
        Break;
      end;
    end;
    if LSlot < 0 then
    begin
      SetLength(LTracks, System.Length(LTracks) + 1);
      LSlot := System.Length(LTracks) - 1;
    end;
    SetLength(LTracks[LSlot], System.Length(LTracks[LSlot]) + 1);
    LTracks[LSlot][High(LTracks[LSlot])] := I;
    G.Edges[LSpans[I].Idx].BusSlot := LSlot;
  end;
  Result := System.Length(LTracks);
end;

{ 布局：尺寸 → 坐标（TD 行式 / LR 列式）→ 画布（组盒 + 节点 + 布线）；单源 CODE888_TUI_MERMAID_GAP_* }
function LayoutFlowchart(var G: TMermaidGraph; var C: TCanvas): Boolean;
const
  kGapX = CODE888_TUI_MERMAID_GAP_X;   { 节点列距 }
  kGapY = CODE888_TUI_MERMAID_GAP_Y;   { rank 行距（垂直通道） }
var
  N, I: Integer;
  R: Integer;
  LMaxRank: Integer;
  LByRank: TGroups;
  LX, LY: Integer;
  LRowH: Integer;
  LColW: Integer;
  LTotalW: Integer;
  LTotalH: Integer;
  LHasGroup: Boolean;
  LMaxGap: Integer;
  E: Integer;
  LCapW: Integer;
  LRI: Integer;
  LExtra: array of Integer;   { 自环节点盒外绕行区：盒下（TD/LR/RL）
    或盒上（BT）2 行 }
  LLabExt: array of Integer;  { 自环标签右扩列数（2 + 标签显示宽） }
  K: Integer;
  LBusTotal: Integer;   { 反向边母线区总宽/高（各层间距和） }
  LWmax: array of Integer;   { 每层最大标签显示宽（间距计算源） }
  LG: Integer;   { 组下标（根组框重定画布） }
  LMinX, LMaxX, LMinY, LMaxY: Integer;   { 画布四边（根组框范围） }
  L1, L2, L3, L4: Integer;   { GroupRect 中转 }
  LHasNested: Boolean;   { 存在嵌套组（Parent >= 0）→ 额外边距/行距 }
  LGapY: Integer;   { rank 行距（嵌套 TD/BT = kGapY+1：外部节点进组
                      边头落空行——组框顶/底行 = 标题行/框线，紧贴源盒
                      时头与垂直段无处安放） }
  LEdgeExt: Boolean;   { 刀 51：存在自环节点（LR/RL 侧伸画布余量判定） }
  LSideLab: Boolean;   { 刀 51：LR/RL 带标签自环 → 盒下首行放标签，
                        末 rank 节点下无通道行，画布需补 1 行 }
  LX2, LY2: Integer;   { 刀 59：平移后实际最大右/底缘（画布重算） }
  LG2: Integer;        { 刀 59：根组框扫描 }
  LOl, LOr, LOt, LOb: Integer;   { 刀 59：GroupRect 中转 }
begin
  Result := False;
  N := System.Length(G.Nodes);
  if N = 0 then Exit;
  LHasNested := False;
  for LG := 0 to System.Length(G.Groups) - 1 do
    if G.Groups[LG].Parent >= 0 then
      LHasNested := True;
  LGapY := kGapY;
  if LHasNested and ((G.Dir = mdTD) or (G.Dir = mdBT)) then
    LGapY := kGapY + 1;
  LMaxRank := 0;
  for I := 0 to N - 1 do
    if G.Nodes[I].Rank > LMaxRank then
      LMaxRank := G.Nodes[I].Rank;
  NodeSizes(G);
  { 自环边（From=Dest，锚 grok extra_h/box_w.max(7)/self_label_w）。
    刀 51 方向感知：TD/BT 盒下/盒上绕行——LExtra=2 行 + 盒最窄 7
    （route_self 需 ret_x > exit_x）+ 标签右扩（盒右侧头行）；
    LR/RL 侧环（mermaid JS 语义）——LExtra=2 列（环外伸列数）+
    盒增高至 5（端点行 Y+1 出 / Y+H-2 回），标签盒下首行（无列扩，
    环占列间隙 ≥ kGapX=3 天然容纳外伸 2 列） }
  SetLength(LExtra, N);
  SetLength(LLabExt, N);
  for I := 0 to N - 1 do
  begin
    LExtra[I] := 0;
    LLabExt[I] := 0;
    G.Nodes[I].SelfLabExt := 0;
  end;
  for E := 0 to System.Length(G.Edges) - 1 do
    if G.Edges[E].From = G.Edges[E].Dest then
    begin
      I := G.Edges[E].From;
      LExtra[I] := 2;
      if (G.Dir = mdLR) or (G.Dir = mdRL) then
      begin
        if G.Nodes[I].H < 5 then
          G.Nodes[I].H := 5;
        if G.Edges[E].Caption <> '' then
        begin
          LCapW := Integer(StringDisplayWidth(TruncateToWidth(
            G.Edges[E].Caption, kMermaidLabelWidth)));
          if LCapW + 2 > LLabExt[I] then
            LLabExt[I] := LCapW + 2;   { K117 二阶段：LR 侧环标签宽度自适应，复用 self_label_w 列扩 }
          G.Nodes[I].SelfLabExt := 1;   { 刀 52：盒下标签行组框底扩 }
        end;
      end
      else
      begin
        if G.Nodes[I].W < 7 then
          G.Nodes[I].W := 7;
        if G.Edges[E].Caption <> '' then
        begin
          LCapW := Integer(StringDisplayWidth(TruncateToWidth(
            G.Edges[E].Caption, kMermaidLabelWidth)));
          if LCapW + 2 > LLabExt[I] then
          begin
            LLabExt[I] := LCapW + 2;
            G.Nodes[I].SelfLabExt := LCapW + 2;   { 刀 52：盒右标签组框右扩 }
          end;
        end;
      end;
    end;
  { by_rank 分组 }
  SetLength(LByRank, LMaxRank + 1);
  for I := 0 to LMaxRank do
    SetLength(LByRank[I], 0);
  for I := 0 to N - 1 do
  begin
    SetLength(LByRank[G.Nodes[I].Rank],
      System.Length(LByRank[G.Nodes[I].Rank]) + 1);
    LByRank[G.Nodes[I].Rank][High(LByRank[G.Nodes[I].Rank])] := I;
  end;
  BarycenterSort(G, LByRank);
  if (G.Dir = mdLR) or (G.Dir = mdRL) then
  begin
    { LR/RL：rank → 列；列内 y 累加；x 由列宽推进。
      列间隙按最大边标签显示宽自适应（锚 grok place_lr
      base_gap = max(GAP_X+1, max_label+3)）——标签居中放下不越界。
      RL：rank0 最右（处理序反转）。 }
    LMaxGap := kGapX;
    for E := 0 to System.Length(G.Edges) - 1 do
    begin
      LCapW := Integer(StringDisplayWidth(G.Edges[E].Caption));
      if LCapW + 2 > LMaxGap then
        LMaxGap := LCapW + 2;
    end;
    LX := 0;
    LTotalH := 0;
    for R := 0 to LMaxRank do
    begin
      LRI := R;
      if G.Dir = mdRL then
        LRI := LMaxRank - R;
      LColW := 0;
      LY := 0;
      for I := 0 to System.Length(LByRank[LRI]) - 1 do
      begin
        G.Nodes[LByRank[LRI][I]].X := LX;
        G.Nodes[LByRank[LRI][I]].Y := LY;
        { 刀 51：LExtra = 侧伸列数（非行数），不占纵向 }
        Inc(LY, G.Nodes[LByRank[LRI][I]].H + kGapY);
        if G.Nodes[LByRank[LRI][I]].W + LLabExt[LByRank[LRI][I]] > LColW
          then
          LColW := G.Nodes[LByRank[LRI][I]].W +
            LLabExt[LByRank[LRI][I]];
      end;
      if LY - kGapY > LTotalH then
        LTotalH := LY - kGapY;
      Inc(LX, LColW + LMaxGap);
    end;
    LTotalW := LX - LMaxGap;
    { 刀 51：LR/RL 侧环画布余量——环外伸 2 列。LR 右伸 → 画布右缘
      加宽；RL 左伸 → 全体右移 2（rank0 贴 X=0 时环落负列被裁）。
      LExtra 已改语义为侧伸列数，不占纵向行距 }
    LEdgeExt := False;
    for I := 0 to N - 1 do
      if LExtra[I] > 0 then
        LEdgeExt := True;
    if LEdgeExt then
    begin
      if (G.Dir = mdRL) then
        for I := 0 to N - 1 do
          Inc(G.Nodes[I].X, 2);
      Inc(LTotalW, 2);
    end;
    { 带标签自环：标签画盒下首行（Y+H）。中间 rank 节点下有 kGapY=2
      通道行天然容纳；末 rank 节点下 LTotalH 止于盒底。补行仅在无组时
      执行（见 LHasGroup 判定后）——有组由 GroupRect 底扩承担，
      盲补会在根组重定画布后留下尾空行 }
    LSideLab := False;
    for E := 0 to System.Length(G.Edges) - 1 do
      if (G.Edges[E].From = G.Edges[E].Dest) and
         (G.Edges[E].Caption <> '') then
        LSideLab := True;
    { LR：列内已在节点后含尾 gap（LTotalH 取自 LY-kGapY），不再减 }
  end
  else
  begin
    { TD/BT：rank → 行；行内 x 累加；行间 y 累加。
      BT：rank0 最底（处理序反转）。 }
    LY := 0;
    LTotalW := 0;
    for R := 0 to LMaxRank do
    begin
      LRI := R;
      if G.Dir = mdBT then
        LRI := LMaxRank - R;
      LX := 0;
      LRowH := 0;
      for I := 0 to System.Length(LByRank[LRI]) - 1 do
      begin
        G.Nodes[LByRank[LRI][I]].X := LX;
        G.Nodes[LByRank[LRI][I]].Y := LY;
        if G.Dir = mdBT then
          Inc(G.Nodes[LByRank[LRI][I]].Y,
            LExtra[LByRank[LRI][I]]);   { BT：绕行区放盒上 }
        Inc(LX, G.Nodes[LByRank[LRI][I]].W +
          LLabExt[LByRank[LRI][I]] + kGapX);
        if G.Nodes[LByRank[LRI][I]].H + LExtra[LByRank[LRI][I]] > LRowH
          then
          LRowH := G.Nodes[LByRank[LRI][I]].H +
            LExtra[LByRank[LRI][I]];
      end;
      if LX - kGapX > LTotalW then
        LTotalW := LX - kGapX;
      Inc(LY, LRowH + LGapY);
    end;
    LTotalH := LY;
    { 尾部不留 gap 空行 }
    if LTotalH > LGapY then
      Dec(LTotalH, LGapY);
  end;
  { 自环绕行区写回节点（GroupRect 组框让位、BT 盒上判定用） }
  for I := 0 to N - 1 do
    G.Nodes[I].LExtra := LExtra[I];
  { 有非空 subgraph 组：画布扩边 (1,1)，节点平移 → 组标题行/框缘可见 }
  LHasGroup := False;
  I := 0;
  while (I < N) and (not LHasGroup) do
  begin
    if G.GroupOf[I] >= 0 then
      LHasGroup := True;
    Inc(I);
  end;
  if LHasGroup then
  begin
    for I := 0 to N - 1 do
    begin
      Inc(G.Nodes[I].X);
      Inc(G.Nodes[I].Y);
    end;
    Inc(LTotalW, 2);
    Inc(LTotalH, 2);
    { 组内自环节点绕行区让位组框（GroupRect LExtra 让位）：
      上下各多 2 行；无组内自环 → 2 不变零回归。
      刀 51：LR/RL 侧环为水平外伸——画布余量已由侧伸垫宽 +
      GroupRect 水平扩承担，不再纵向 bump }
    I := 0;
    while (I < N) and ((G.Nodes[I].LExtra = 0) or (G.GroupOf[I] < 0)) do
      Inc(I);
    if (I < N) and ((G.Dir = mdTD) or (G.Dir = mdBT)) then
      Inc(LTotalH, 2);
    { 嵌套 subgraph：组框 = 节点包围盒 + 每层 1 格边距 + 标题行，
      多层累计可越出平移后的画布（单层扩 2 只够 1 层）→ 按根组
      （Parent=-1）框范围整体重定画布四边，节点随平移。
      嵌套外部节点进组边（源盒缘 → 目标组缘不对称锚）：TD/LR/RL
      顶部、BT 底部额外留 1 空行——组框顶/底行 = 标题行/框线，紧贴
      源盒时头与垂直段无处安放（掩码/文本被框线字符吞） }
    LMinX := 0;
    LMaxX := LTotalW - 1;
    LMinY := 0;
    LMaxY := LTotalH - 1;
    for LG := 0 to System.Length(G.Groups) - 1 do
      if G.Groups[LG].Parent < 0 then
      begin
        GroupRect(G, LG, L1, L2, L3, L4);
        if L2 < L1 then
          Continue;   { 空根组不参与 }
        if L1 < LMinX then
          LMinX := L1;
        if L2 > LMaxX then
          LMaxX := L2;
        if L3 < LMinY then
          LMinY := L3;
        if L4 > LMaxY then
          LMaxY := L4;
      end;
    if LHasNested then
    begin
      if G.Dir = mdBT then
        Inc(LMaxY)
      else
        Dec(LMinY);
    end;
    if (LMinX <> 0) or (LMaxX <> LTotalW - 1) or
       (LMinY <> 0) or (LMaxY <> LTotalH - 1) then
    begin
      for I := 0 to N - 1 do
      begin
        Dec(G.Nodes[I].X, LMinX);
        Dec(G.Nodes[I].Y, LMinY);
      end;
      LTotalW := LMaxX - LMinX + 1;
      LTotalH := LMaxY - LMinY + 1;
    end;
    { 刀 59：聚类重叠消解——组子树刚体平移脱离外来节点盒/异组框；
      平移只会加深/加宽画布，按实际最大缘重算（含自环让位扩展） }
    ResolveClusterOverlaps(G);
    LX2 := 0;
    LY2 := 0;
    for I := 0 to N - 1 do
      if (G.Dir = mdLR) or (G.Dir = mdRL) then
      begin
        if G.Nodes[I].X + G.Nodes[I].W +
           G.Nodes[I].LExtra > LX2 then
          LX2 := G.Nodes[I].X + G.Nodes[I].W + G.Nodes[I].LExtra;
        if G.Nodes[I].Y + G.Nodes[I].H +
           G.Nodes[I].SelfLabExt > LY2 then
          LY2 := G.Nodes[I].Y + G.Nodes[I].H + G.Nodes[I].SelfLabExt;
      end
      else
      begin
        if G.Nodes[I].X + G.Nodes[I].W +
           G.Nodes[I].SelfLabExt > LX2 then
          LX2 := G.Nodes[I].X + G.Nodes[I].W + G.Nodes[I].SelfLabExt;
        if G.Nodes[I].Y + G.Nodes[I].H +
           G.Nodes[I].LExtra > LY2 then
          LY2 := G.Nodes[I].Y + G.Nodes[I].H + G.Nodes[I].LExtra;
      end;
    if LX2 > LTotalW then
      LTotalW := LX2;
    if LY2 > LTotalH then
      LTotalH := LY2;
    { 根组框含 +1 边距与标题/框线行列——平移加深后同样并入 }
    for LG2 := 0 to System.Length(G.Groups) - 1 do
      if G.Groups[LG2].Parent < 0 then
      begin
        GroupRect(G, LG2, LOl, LOr, LOt, LOb);
        if LOr < LOl then
          Continue;
        if LOr + 1 > LTotalW then
          LTotalW := LOr + 1;
        if LOb + 1 > LTotalH then
          LTotalH := LOb + 1;
      end;
  end;
  { 无组带标签自环：末 rank 标签行补画布 1 行（有组已由 GroupRect
    底扩进根组框范围） }
  if LSideLab and (not LHasGroup) then
    Inc(LTotalH);
  { 反向边（环闭合/同层：几何上目标不深于源）→ 绕行母线多分层，
    画布扩边 = 各层间距和（TD/BT 右母线列区 / LR/RL 底母线行区）；
    BusSlot 由 AssignBackLanes 染色（锚 grok assign_tracks）。层间距
    = max(1, 右侧层最大标签显示宽 + 1)——母线列/行错开，右层标签
    不覆盖左层母线竖线/同位标签（标签间至少 1 列间隔；锚 grok
    lane_spacing）。最后一层 = max(1, 本层标签宽 + 1)（无右侧层） }
  I := AssignBackLanes(G);
  SetLength(G.BusLaneSpans, I);
  SetLength(LWmax, I);
  for K := 0 to I - 1 do
    LWmax[K] := 0;
  for E := 0 to System.Length(G.Edges) - 1 do
    if (G.Edges[E].BusSlot >= 0) and (G.Edges[E].Caption <> '') then
    begin
      LCapW := Integer(StringDisplayWidth(TruncateToWidth(
        G.Edges[E].Caption, kMermaidLabelWidth)));
      if LCapW > LWmax[G.Edges[E].BusSlot] then
        LWmax[G.Edges[E].BusSlot] := LCapW;
    end;
  for K := 0 to I - 2 do
    G.BusLaneSpans[K] := LWmax[K + 1] + 1;
  if I > 0 then
    G.BusLaneSpans[I - 1] := LWmax[I - 1] + 1;
  LBusTotal := 0;
  for K := 0 to I - 1 do
    Inc(LBusTotal, G.BusLaneSpans[K]);
  if (G.Dir = mdLR) or (G.Dir = mdRL) then
    Inc(LTotalH, LBusTotal)
  else
    Inc(LTotalW, LBusTotal);
  if LTotalW > kMermaidMaxWidth then
    Exit(False);   { TooWide → 调用方 fallback }
  if LTotalW * LTotalH > kMermaidMaxCells then
    Exit(False);
  CvInit(C, LTotalW, LTotalH);
  { 组盒（先画；节点/布线覆盖交点） }
  if LHasGroup then
    DrawGroupBoxes(C, G);
  { 画盒 }
  for I := 0 to N - 1 do
    DrawBox(C, G.Nodes[I]);
  { 布线 }
  if (G.Dir = mdLR) or (G.Dir = mdRL) then
    DrawEdgesLr(C, G)
  else
    DrawEdgesTd(C, G);
  Result := True;
end;

{ 节点盒绘制（锚 grok draw_box：┌─┐│label│└─┘ / ╭─╮ 圆角 / 菱形 /
  区格盒） }
procedure DrawBox(var C: TCanvas; const AN: TMermaidNode);
var
  I: Integer;
  LCap: array of string;
  LY: Integer;
  LJ: Integer;
  LK: Integer;
begin
  LCap := WrapCaption(AN.Caption);
  if AN.Shape = msDiamond then
  begin
    { 菱形简绘：<> 三角对（两行高）——逐标签行画 ◇ 型 }
    CvSet(C, AN.X, AN.Y, '◇');
    CvSet(C, AN.X + AN.W - 1, AN.Y, '◇');
    CvSet(C, AN.X, AN.Y + AN.H - 1, '◇');
    CvSet(C, AN.X + AN.W - 1, AN.Y + AN.H - 1, '◇');
    for I := 0 to System.Length(LCap) - 1 do
      CvSet(C, AN.X + (AN.W - Integer(StringDisplayWidth(LCap[I]))) div 2,
        AN.Y + 1 + I * 2, LCap[I]);
    Exit;
  end;
  if AN.Shape = msCompartment then
  begin
    { 区格盒：顶框 + 标题区（居中）+ ├─┤ 分隔 + 各区行（左 1 空格）
      + 底框；空区格保底 1 空行（与 NodeSizes 的 H 一致） }
    if System.Length(AN.Chambers) < 1 then
      Exit;
    CvSet(C, AN.X, AN.Y, '┌');
    CvSet(C, AN.X + AN.W - 1, AN.Y, '┐');
    for I := AN.X + 1 to AN.X + AN.W - 2 do
      CvSet(C, I, AN.Y, '─');
    { 侧边框（AN.H 由 NodeSizes 定高；分隔行 ├─┤ 后画时覆盖侧线） }
    for I := AN.Y + 1 to AN.Y + AN.H - 2 do
    begin
      CvSet(C, AN.X, I, '│');
      CvSet(C, AN.X + AN.W - 1, I, '│');
    end;
    LY := AN.Y + 1;
    for I := 0 to System.Length(LCap) - 1 do
      CvSet(C, AN.X + (AN.W - Integer(StringDisplayWidth(LCap[I]))) div 2,
        LY + I, LCap[I]);
    Inc(LY, System.Length(LCap));
    for LJ := 1 to System.Length(AN.Chambers) - 1 do
    begin
      CvSet(C, AN.X, LY, '├');
      CvSet(C, AN.X + AN.W - 1, LY, '┤');
      for I := AN.X + 1 to AN.X + AN.W - 2 do
        CvSet(C, I, LY, '─');
      Inc(LY);
      for LK := 0 to System.Length(AN.Chambers[LJ]) - 1 do
        CvSet(C, AN.X + 1, LY + LK,
          PadRightWidth(AN.Chambers[LJ][LK], AN.W - 4));
      Inc(LY, System.Length(AN.Chambers[LJ]));
      if System.Length(AN.Chambers[LJ]) = 0 then
        Inc(LY);   { 空区格保底 1 空行 }
    end;
    CvSet(C, AN.X, LY, '└');
    CvSet(C, AN.X + AN.W - 1, LY, '┘');
    for I := AN.X + 1 to AN.X + AN.W - 2 do
      CvSet(C, I, LY, '─');
    Exit;
  end;
  { 盒顶 / 内容 / 盒底 }
  if AN.Shape = msRound then
  begin
    CvSet(C, AN.X, AN.Y, '╭');
    CvSet(C, AN.X + AN.W - 1, AN.Y, '╮');
    CvSet(C, AN.X, AN.Y + AN.H - 1, '╰');
    CvSet(C, AN.X + AN.W - 1, AN.Y + AN.H - 1, '╯');
  end
  else
  begin
    CvSet(C, AN.X, AN.Y, '┌');
    CvSet(C, AN.X + AN.W - 1, AN.Y, '┐');
    CvSet(C, AN.X, AN.Y + AN.H - 1, '└');
    CvSet(C, AN.X + AN.W - 1, AN.Y + AN.H - 1, '┘');
  end;
  for I := AN.X + 1 to AN.X + AN.W - 2 do
    CvSet(C, I, AN.Y, '─');
  for I := AN.X + 1 to AN.X + AN.W - 2 do
    CvSet(C, I, AN.Y + AN.H - 1, '─');
  for I := AN.Y + 1 to AN.Y + AN.H - 2 do
  begin
    CvSet(C, AN.X, I, '│');
    CvSet(C, AN.X + AN.W - 1, I, '│');
  end;
  { 内容行（居中） }
  for I := 0 to System.Length(LCap) - 1 do
    CvSet(C, AN.X + (AN.W - Integer(StringDisplayWidth(LCap[I]))) div 2,
      AN.Y + 1 + I, LCap[I]);
end;

{ ── classDiagram / erDiagram 解析 ─────────────────────────────────── }

{ 泛型 `~T~` → `<T>`（mermaid class 泛型；只处理第一对） }
function GenericOf(const S: string): string;
var
  I, J: Integer;
begin
  I := System.Pos('~', S);
  if I = 0 then
    Exit(S);
  J := System.Pos('~', System.Copy(S, I + 1, System.Length(S) - I));
  if J = 0 then
    Exit(S);
  Result := System.Copy(S, 1, I - 1) + '<' +
    System.Copy(S, I + 1, J - 1) + '>' +
    System.Copy(S, I + J + 1, System.Length(S) - I - J);
end;

{ 类注解提取：`<<ann>>` / `«ann»`（从名称串中剔出；AAnn=注解文本） }
procedure ExtractAnn(var AName: string; out AAnn: string);
var
  I, J: Integer;
  LO: string;
  LSkip: Integer;
begin
  AAnn := '';
  I := System.Pos('<<', AName);
  LO := '>>';
  LSkip := 2;
  if I = 0 then
  begin
    I := System.Pos('«', AName);
    LO := '»';
    LSkip := 1;
  end;
  if I = 0 then
    Exit;
  { J 相对 (I+1) 起；<<x>> 跳过双楔，«x» 跳过单引号 }
  J := System.Pos(LO, System.Copy(AName, I + 1,
    System.Length(AName) - I));
  if (J = 0) or (J < LSkip) then
    Exit;
  AAnn := TrimStr(System.Copy(AName, I + LSkip, J - LSkip));
  AName := TrimStr(System.Copy(AName, 1, I - 1) +
    System.Copy(AName, I + J + LSkip,
      System.Length(AName) - I - J - LSkip + 1));
end;

{ class 关系操作符（锚 grok CLASS_OPS 14 个）：<|-- --|> <|.. ..|> *--
  --* o-- --o <-- --> <.. ..> -- ..。返回 op 字符区间 + 两端头 + 线型。 }
function FindClassOp(const S: string; out AOpFrom, AOpTo: Integer;
  out AHeadF, AHeadT: TMermaidHead; out AKind: TMermaidLineKind): Boolean;
var
  I: Integer;
begin
  Result := False;
  I := 1;
  while I <= System.Length(S) do
  begin
    case S[I] of
      '<':
        if (I + 3 <= System.Length(S)) and (S[I + 1] = '|') and
          (S[I + 2] = '-') and (S[I + 3] = '-') then
        begin
          AOpFrom := I; AOpTo := I + 3;
          AHeadF := mhTriangle; AHeadT := mhNone; AKind := mlSolid;
          Exit(True);
        end
        else if (I + 3 <= System.Length(S)) and (S[I + 1] = '|') and
          (S[I + 2] = '.') and (S[I + 3] = '.') then
        begin
          AOpFrom := I; AOpTo := I + 3;
          AHeadF := mhTriangle; AHeadT := mhNone; AKind := mlDotted;
          Exit(True);
        end
        else if (I + 2 <= System.Length(S)) and (S[I + 1] = '-') and
          (S[I + 2] = '-') then
        begin
          AOpFrom := I; AOpTo := I + 2;
          AHeadF := mhArrow; AHeadT := mhNone; AKind := mlSolid;
          Exit(True);
        end
        else if (I + 2 <= System.Length(S)) and (S[I + 1] = '.') and
          (S[I + 2] = '.') then
        begin
          AOpFrom := I; AOpTo := I + 2;
          AHeadF := mhArrow; AHeadT := mhNone; AKind := mlDotted;
          Exit(True);
        end;
      '-':
        if (I + 3 <= System.Length(S)) and (S[I + 1] = '-') and
          (S[I + 2] = '|') and (S[I + 3] = '>') then
        begin
          AOpFrom := I; AOpTo := I + 3;
          AHeadF := mhNone; AHeadT := mhTriangle; AKind := mlSolid;
          Exit(True);
        end
        else if (I + 3 <= System.Length(S)) and (S[I + 1] = '-') and
          (S[I + 2] = '*') then
        begin
          AOpFrom := I; AOpTo := I + 2;
          AHeadF := mhNone; AHeadT := mhDiamondFill; AKind := mlSolid;
          Exit(True);
        end
        else if (I + 3 <= System.Length(S)) and (S[I + 1] = '-') and
          (S[I + 2] = 'o') then
        begin
          AOpFrom := I; AOpTo := I + 2;
          AHeadF := mhNone; AHeadT := mhDiamondOpen; AKind := mlSolid;
          Exit(True);
        end
        else if (I + 2 <= System.Length(S)) and (S[I + 1] = '-') and
          (S[I + 2] = '>') then
        begin
          AOpFrom := I; AOpTo := I + 2;
          AHeadF := mhNone; AHeadT := mhArrow; AKind := mlSolid;
          Exit(True);
        end
        else if (I + 1 <= System.Length(S)) and (S[I + 1] = '-') then
        begin
          AOpFrom := I; AOpTo := I + 1;
          AHeadF := mhNone; AHeadT := mhNone; AKind := mlSolid;
          Exit(True);
        end;
      '*':
        if (I + 2 <= System.Length(S)) and (S[I + 1] = '-') and
          (S[I + 2] = '-') then
        begin
          AOpFrom := I; AOpTo := I + 2;
          AHeadF := mhDiamondFill; AHeadT := mhNone; AKind := mlSolid;
          Exit(True);
        end;
      'o':
        if (I + 2 <= System.Length(S)) and (S[I + 1] = '-') and
          (S[I + 2] = '-') then
        begin
          AOpFrom := I; AOpTo := I + 2;
          AHeadF := mhDiamondOpen; AHeadT := mhNone; AKind := mlSolid;
          Exit(True);
        end;
      '.':
        if (I + 3 <= System.Length(S)) and (S[I + 1] = '.') and
          (S[I + 2] = '|') and (S[I + 3] = '>') then
        begin
          AOpFrom := I; AOpTo := I + 3;
          AHeadF := mhNone; AHeadT := mhTriangle; AKind := mlDotted;
          Exit(True);
        end
        else if (I + 2 <= System.Length(S)) and (S[I + 1] = '.') and
          (S[I + 2] = '>') then
        begin
          AOpFrom := I; AOpTo := I + 2;
          AHeadF := mhNone; AHeadT := mhArrow; AKind := mlDotted;
          Exit(True);
        end
        else if (I + 1 <= System.Length(S)) and (S[I + 1] = '.') then
        begin
          AOpFrom := I; AOpTo := I + 1;
          AHeadF := mhNone; AHeadT := mhNone; AKind := mlDotted;
          Exit(True);
        end;
    end;
    Inc(I);
  end;
end;

{ 引号基数去壳：`"1"` / `"*" Order` / `Customer "1"` → 剥离引号段，
  返回基数，S 为剩余 id（空则无效）。 }
function QuotedCardOf(var S: string): string;
var
  I: Integer;
begin
  Result := '';
  S := TrimStr(S);
  if System.Length(S) = 0 then
    Exit;
  { 首部引号段：`"x" rest` }
  if S[1] = '"' then
  begin
    I := System.Pos('"', System.Copy(S, 2, System.Length(S) - 1));
    if I > 0 then
    begin
      Result := System.Copy(S, 2, I - 1);
      S := TrimStr(System.Copy(S, I + 2, System.Length(S) - I - 1));
      Exit;
    end;
  end;
  { 尾部引号段：`rest "x"` }
  if S[System.Length(S)] = '"' then
  begin
    I := System.Length(S) - 1;
    while (I >= 1) and (S[I] <> '"') do
      Dec(I);
    if I >= 1 then
    begin
      Result := System.Copy(S, I + 1, System.Length(S) - I - 1);
      S := TrimStr(System.Copy(S, 1, I - 1));
    end;
  end;
end;

{ er 卡度符号 → 标签（Crow's foot：双竖 一 / o竖、竖o 零或一 /
  括竖、竖括、竖左花 一或多 / o左花、左花o 零或多；左右镜像同表） }
function ErCardOf(const ASym: string): string;
begin
  if ASym = '||' then
    Result := '1'
  else if (ASym = 'o|') or (ASym = '|o') then
    Result := '0..1'
  else if (ASym = '}|') or (ASym = '|}') or (ASym = '|{') then
    Result := '1..*'
  else if (ASym = 'o{') or (ASym = '{o') then
    Result := '0..*'
  else
    Result := '';
end;

{ 卡度/关系标签合成：非空段空格 join（锚 grok parse_class/parse_er
  `[card_from, rel_label, card_to].join(" ")`——卡度不单独画，并入边标签） }
function CardLabel(const A: array of string): string;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to System.Length(A) - 1 do
    if A[I] <> '' then
    begin
      if Result <> '' then
        Result := Result + ' ';
      Result := Result + A[I];
    end;
end;

{ er 关系操作符扫描：`--`（实）或 `..`（虚）居中，两端各 2 字符卡度符号。
  返回 op 位置、两侧卡度符号、线型。 }
function FindErOp(const S: string; out AOpPos: Integer;
  out AFromSym, AToSym: string; out AKind: TMermaidLineKind): Boolean;
var
  L1, L2: Integer;
begin
  L1 := System.Pos('--', S);
  L2 := System.Pos('..', S);
  if (L1 = 0) then
    L1 := L2
  else if (L2 > 0) and (L2 < L1) then
    L1 := L2;
  { 需两端各 ≥2 字符：op 起点 ≥ 3 且 op 起点 + 4 ≤ 长度 }
  if (L1 < 3) or (L1 + 4 > System.Length(S)) then
    Exit(False);
  AOpPos := L1;
  AFromSym := System.Copy(S, L1 - 2, 2);
  AToSym := System.Copy(S, L1 + 2, 2);
  if System.Copy(S, L1, 2) = '--' then
    AKind := mlSolid
  else
    AKind := mlDotted;
  Result := True;
end;

{ er 实体名解析：id / id["显示名"] → id；AName=显示名，无别名 → 空
  （调用方回退 Caption=Id）。 }
function ErEntity(const S: string; out AName: string): string;
var
  LBr, LBr2: Integer;
  LMid: string;
begin
  Result := TrimStr(S);
  LBr := System.Pos('[', Result);
  if LBr = 0 then
  begin
    AName := '';
    Exit;
  end;
  LBr2 := System.Pos(']', System.Copy(Result, LBr + 1,
    System.Length(Result) - LBr));
  if LBr2 = 0 then
  begin
    AName := '';
    Exit;
  end;
  LMid := System.Copy(Result, LBr + 1, LBr2 - 1);
  AName := TrimStr(LMid);
  if (System.Length(AName) >= 2) and (AName[1] = '"') and
    (AName[System.Length(AName)] = '"') then
    AName := DecodeEntities(System.Copy(AName, 2,
      System.Length(AName) - 2));
  Result := TrimStr(System.Copy(Result, 1, LBr - 1));
end;

{ class 成员入区格：块式按 方法→区格2 / 属性→区格1；非块式 → 区格1 }
procedure ClassMember(var G: TMermaidGraph; ANode: Integer;
  const AMember: string; ABlock: Boolean);
var
  LCham: Integer;
begin
  LCham := 1;
  if ABlock and
    ((System.Pos('(', AMember) > 0) or (System.Pos(')', AMember) > 0)) then
    LCham := 2;
  if System.Length(G.Nodes[ANode].Chambers) < LCham + 1 then
    System.SetLength(G.Nodes[ANode].Chambers, LCham + 1);
  System.SetLength(G.Nodes[ANode].Chambers[LCham],
    System.Length(G.Nodes[ANode].Chambers[LCham]) + 1);
  G.Nodes[ANode].Chambers[LCham][
    High(G.Nodes[ANode].Chambers[LCham])] := AMember;
end;

{ classDiagram-v2 解析（锚 grok parse_class 子集）：类块 / «ann» /
  `A : member` / CLASS_OPS 14 关系 / 泛型 ~T~ / 基数引号 / direction。 }
procedure ParseClass(const ASrc: string; out G: TMermaidGraph);
var
  LLines: array of string;
  LI, LColon, LOp1, LOp2: Integer;
  LST, LKW, LRest, LName, LMember: string;
  LAnn: string;
  LHeadF, LHeadT: TMermaidHead;
  LKind: TMermaidLineKind;
  LFromS, LToS: string;
  LCardF, LCardT: string;
  LCur: Integer;
  LN: Integer;
  LSubTmp: string;
  LDirW: string;
begin
  G := Default(TMermaidGraph);
  G.Dir := mdLR;   { classDiagram 默认横向（锚 mermaid 官方） }
  LCur := -1;      { -1 = 块外 }
  { 分行 }
  LLines := SplitSrcLines(ASrc);
  for LI := 0 to System.Length(LLines) - 1 do
  begin
    LST := StripComment(TrimStr(LLines[LI]));
    if LST = '' then Continue;
    LKW := LowerStr(FirstWord(LST, LRest));
    { 首行图型声明 / title 跳过；首行/语句 direction 设方向 }
    if (LKW = 'classdiagram') or (LKW = 'classdiagram-v2') or
      (LKW = 'title') or (LKW = 'direction') then
    begin
      LDirW := LowerStr(FirstWord(LRest, LSubTmp));
      if LDirW = 'lr' then
        G.Dir := mdLR
      else if LDirW = 'rl' then
        G.Dir := mdRL
      else if LDirW = 'bt' then
        G.Dir := mdBT
      else if (LDirW = 'tb') or (LDirW = 'td') then
        G.Dir := mdTD;
      Continue;
    end;
    if (LKW = 'classDef') or (LKW = 'style') or (LKW = 'click') then
      Continue;
    if LKW = 'class' then
    begin
      LST := LRest;   { 去 `class ` 前缀（class X 开块 / 声明） }
      if LST = '' then Continue;
      LKW := FirstWord(LST, LRest);
    end;
    { 块内成员行 }
    if LCur >= 0 then
    begin
      if LST = '}' then
      begin
        LCur := -1;
        Continue;
      end;
      ClassMember(G, LCur, DecodeEntities(LST), True);
      Continue;
    end;
    { 开块：行尾左花括 }
    if LST[System.Length(LST)] = '{' then
    begin
      LName := TrimStr(System.Copy(LST, 1, System.Length(LST) - 1));
      ExtractAnn(LName, LAnn);
      if LName = '' then Continue;
      LN := NodeIndex(G, LName, -1);
      G.Nodes[LN].Shape := msCompartment;
      G.Nodes[LN].Caption := GenericOf(LName);
      if LAnn <> '' then
        G.Nodes[LN].Caption := G.Nodes[LN].Caption + ' «' + LAnn + '»';
      System.SetLength(G.Nodes[LN].Chambers, 1);
      G.Nodes[LN].Chambers[0] := WrapCaption(G.Nodes[LN].Caption);
      LCur := LN;
      Continue;
    end;
    if LST = '}' then Continue;
    { 成员行：`A : member` }
    LColon := System.Pos(':', LST);
    if LColon > 0 then
    begin
      LName := TrimStr(System.Copy(LST, 1, LColon - 1));
      LMember := TrimStr(System.Copy(LST, LColon + 1,
        System.Length(LST) - LColon));
      if LName = '' then Continue;
      ExtractAnn(LName, LAnn);
      if LMember <> '' then
        ExtractAnn(LMember, LAnn);   { `A : <<interface>>` 注解后移 }
      LN := NodeIndex(G, LName, -1);
      G.Nodes[LN].Shape := msCompartment;
      { 未自定义标题才重设（保留类块/既有注解标题） }
      if G.Nodes[LN].Caption = G.Nodes[LN].Id then
        G.Nodes[LN].Caption := GenericOf(LName);
      if LAnn <> '' then
        G.Nodes[LN].Caption := G.Nodes[LN].Caption + ' «' + LAnn + '»';
      { 保留既有区格（块式成员不被清掉） }
      if System.Length(G.Nodes[LN].Chambers) = 0 then
      begin
        System.SetLength(G.Nodes[LN].Chambers, 1);
      end;
      G.Nodes[LN].Chambers[0] := WrapCaption(G.Nodes[LN].Caption);
      if LMember <> '' then
        ClassMember(G, LN, DecodeEntities(LMember), False);
      Continue;
    end;
    { 关系行 }
    if FindClassOp(LST, LOp1, LOp2, LHeadF, LHeadT, LKind) then
    begin
      LFromS := TrimStr(System.Copy(LST, 1, LOp1 - 1));
      LToS := TrimStr(System.Copy(LST, LOp2 + 1,
        System.Length(LST) - LOp2));
      LCardF := QuotedCardOf(LFromS);
      LCardT := QuotedCardOf(LToS);
      if (LFromS = '') or (LToS = '') then Continue;
      LN := NodeIndex(G, LFromS, -1);
      { 仅在未自定义标题时设 Caption（保留类块/注解标题） }
      if G.Nodes[LN].Caption = G.Nodes[LN].Id then
        G.Nodes[LN].Caption := GenericOf(LFromS);
      if System.Length(G.Edges) >= kMermaidMaxEdges then Continue;
      System.SetLength(G.Edges, System.Length(G.Edges) + 1);
      G.Edges[High(G.Edges)].From := LN;
      G.Edges[High(G.Edges)].Dest := NodeIndex(G, LToS, -1);
      if G.Nodes[G.Edges[High(G.Edges)].Dest].Caption =
        G.Nodes[G.Edges[High(G.Edges)].Dest].Id then
        G.Nodes[G.Edges[High(G.Edges)].Dest].Caption := GenericOf(LToS);
      G.Edges[High(G.Edges)].Kind := LKind;
      G.Edges[High(G.Edges)].Head := LHeadT;
      G.Edges[High(G.Edges)].Tail := LHeadF;
      G.Edges[High(G.Edges)].FromCard := LCardF;
      G.Edges[High(G.Edges)].ToCard := LCardT;
      G.Edges[High(G.Edges)].Caption := CardLabel([LCardF, LCardT]);
      Continue;
    end;
    { 纯类声明：`Animal` / `Animal <<interface>>` }
    LName := LST;
    ExtractAnn(LName, LAnn);
    if LName = '' then Continue;
    LN := NodeIndex(G, LName, -1);
    G.Nodes[LN].Shape := msCompartment;
    { 未自定义标题才重设（保留类块/既有注解标题） }
    if G.Nodes[LN].Caption = G.Nodes[LN].Id then
      G.Nodes[LN].Caption := GenericOf(LName);
    if LAnn <> '' then
      G.Nodes[LN].Caption := G.Nodes[LN].Caption + ' «' + LAnn + '»';
    { 保留既有区格（块式成员不被清掉） }
    if System.Length(G.Nodes[LN].Chambers) = 0 then
    begin
      System.SetLength(G.Nodes[LN].Chambers, 1);
    end;
    G.Nodes[LN].Chambers[0] := WrapCaption(G.Nodes[LN].Caption);
  end;
end;

{ erDiagram 解析（锚 grok parse_er 子集）：实体块 / 裸实体 / 别名
  `p[Person]` / 6 字符关系 op 卡度映射 / direction。 }
procedure ParseEr(const ASrc: string; out G: TMermaidGraph);
var
  LLines: array of string;
  LI, LColon, LOpPos: Integer;
  LST, LKW, LRest, LRel: string;
  LFromSym, LToSym: string;
  LKind: TMermaidLineKind;
  LFromS, LToS: string;
  LFromCard, LToCard: string;
  LCur: Integer;
  LN: Integer;
  LName, LShow: string;
  LSubTmp: string;
  LDirW: string;
  LFoundOp: Boolean;
begin
  G := Default(TMermaidGraph);
  G.Dir := mdLR;   { erDiagram 默认横向（锚 mermaid 官方） }
  LCur := -1;
  { 分行 }
  LLines := SplitSrcLines(ASrc);
  for LI := 0 to System.Length(LLines) - 1 do
  begin
    LST := StripComment(TrimStr(LLines[LI]));
    if LST = '' then Continue;
    LKW := LowerStr(FirstWord(LST, LRest));
    { 首行图型声明 / title 跳过；首行/语句 direction 设方向 }
    if (LKW = 'erdiagram') or (LKW = 'title') or
      (LKW = 'direction') then
    begin
      LDirW := LowerStr(FirstWord(LRest, LSubTmp));
      if LDirW = 'lr' then
        G.Dir := mdLR
      else if LDirW = 'rl' then
        G.Dir := mdRL
      else if LDirW = 'bt' then
        G.Dir := mdBT
      else if (LDirW = 'tb') or (LDirW = 'td') then
        G.Dir := mdTD;
      Continue;
    end;
    if LKW = '}' then
    begin
      LCur := -1;
      Continue;
    end;
    { er 关系 op 一次性探测：裸块式 行尾左花括 与关系行（o左花/竖左花）
      同形 → 先探 op，裸块式/关系分支共用，避免重复扫描 }
    LFoundOp := FindErOp(LST, LOpPos, LFromSym, LToSym, LKind);
    if LKW = 'entity' then
    begin
      { entity ID 开块 / entity ID["名"] 开块 }
      LST := TrimStr(LRest);
      if (LST <> '') and (LST[System.Length(LST)] = '{') then
        LST := TrimStr(System.Copy(LST, 1, System.Length(LST) - 1))
      else if LST = '' then Continue;
      LShow := '';
      LName := ErEntity(LST, LShow);
      if LName = '' then Continue;
      LN := NodeIndex(G, LName, -1);
      G.Nodes[LN].Shape := msCompartment;
      if LShow <> '' then
        G.Nodes[LN].Caption := LShow;
      System.SetLength(G.Nodes[LN].Chambers, 1);
      G.Nodes[LN].Chambers[0] := WrapCaption(G.Nodes[LN].Caption);
      LCur := LN;
      Continue;
    end;
    { 裸实体块式：CUSTOMER 左花括 开块（grok parse_er 两种块式均支持；
      关系行尾的左花括已被 LFoundOp 排除） }
    if (LST <> '') and (LST[System.Length(LST)] = '{') and
      (not LFoundOp) then
    begin
      LST := TrimStr(System.Copy(LST, 1, System.Length(LST) - 1));
      LShow := '';
      LName := ErEntity(LST, LShow);
      if LName = '' then Continue;
      LN := NodeIndex(G, LName, -1);
      G.Nodes[LN].Shape := msCompartment;
      if LShow <> '' then
        G.Nodes[LN].Caption := LShow;
      if System.Length(G.Nodes[LN].Chambers) = 0 then
      begin
        System.SetLength(G.Nodes[LN].Chambers, 1);
        G.Nodes[LN].Chambers[0] := WrapCaption(G.Nodes[LN].Caption);
      end;
      LCur := LN;
      Continue;
    end;
    { 实体块内属性行 }
    if LCur >= 0 then
    begin
      if System.Length(G.Nodes[LCur].Chambers) < 2 then
        System.SetLength(G.Nodes[LCur].Chambers, 2);
      System.SetLength(G.Nodes[LCur].Chambers[1],
        System.Length(G.Nodes[LCur].Chambers[1]) + 1);
      G.Nodes[LCur].Chambers[1][
        High(G.Nodes[LCur].Chambers[1])] := DecodeEntities(LST);
      Continue;
    end;
    { 关系行：A 空格 卡度op 空格 B : rel（6 字符 op 见 FindErOp） }
    if LFoundOp then
    begin
      LFromS := TrimStr(System.Copy(LST, 1, LOpPos - 3));
      LToS := TrimStr(System.Copy(LST, LOpPos + 4,
        System.Length(LST) - LOpPos - 3));
      LFromCard := ErCardOf(LFromSym);
      LToCard := ErCardOf(LToSym);
      LRel := '';
      LColon := System.Pos(':', LToS);
      if LColon > 0 then
      begin
        LRel := DecodeEntities(TrimStr(System.Copy(LToS, LColon + 1,
          System.Length(LToS) - LColon)));
        LToS := TrimStr(System.Copy(LToS, 1, LColon - 1));
      end;
      if (LFromS = '') or (LToS = '') then Continue;
      LName := ErEntity(LFromS, LShow);
      LN := NodeIndex(G, LName, -1);
      G.Nodes[LN].Shape := msCompartment;
      if LShow <> '' then
        G.Nodes[LN].Caption := LShow;
      if System.Length(G.Nodes[LN].Chambers) = 0 then
      begin
        System.SetLength(G.Nodes[LN].Chambers, 1);
        G.Nodes[LN].Chambers[0] := WrapCaption(G.Nodes[LN].Caption);
      end;
      if System.Length(G.Edges) >= kMermaidMaxEdges then Continue;
      System.SetLength(G.Edges, System.Length(G.Edges) + 1);
      G.Edges[High(G.Edges)].From := LN;
      LName := ErEntity(LToS, LShow);
      G.Edges[High(G.Edges)].Dest := NodeIndex(G, LName, -1);
      G.Nodes[G.Edges[High(G.Edges)].Dest].Shape := msCompartment;
      if LShow <> '' then
        G.Nodes[G.Edges[High(G.Edges)].Dest].Caption := LShow;
      if System.Length(
        G.Nodes[G.Edges[High(G.Edges)].Dest].Chambers) = 0 then
      begin
        System.SetLength(
          G.Nodes[G.Edges[High(G.Edges)].Dest].Chambers, 1);
        G.Nodes[G.Edges[High(G.Edges)].Dest].Chambers[0] :=
          WrapCaption(G.Nodes[G.Edges[High(G.Edges)].Dest].Caption);
      end;
      G.Edges[High(G.Edges)].Kind := LKind;
      G.Edges[High(G.Edges)].Caption := CardLabel([LFromCard, LRel, LToCard]);
      G.Edges[High(G.Edges)].Head := mhNone;
      G.Edges[High(G.Edges)].Tail := mhNone;
      G.Edges[High(G.Edges)].FromCard := LFromCard;
      G.Edges[High(G.Edges)].ToCard := LToCard;
      Continue;
    end;
    { 裸实体声明：`CUSTOMER` / `CUSTOMER["Customer"]` }
    LName := ErEntity(LST, LShow);
    if LName = '' then Continue;
    LN := NodeIndex(G, LName, -1);
    G.Nodes[LN].Shape := msCompartment;
    if LShow <> '' then
      G.Nodes[LN].Caption := LShow;
    if System.Length(G.Nodes[LN].Chambers) = 0 then
    begin
      System.SetLength(G.Nodes[LN].Chambers, 1);
      G.Nodes[LN].Chambers[0] := WrapCaption(G.Nodes[LN].Caption);
    end;
  end;
end;

{ ── state 解析：`[*] --> A` 迁移语法 → graph ───────────────────────── }

{ state 端点清洗：stateId / "描述" / [*]；返回显示名 }
function StripStateId(const S: string): string;
begin
  Result := TrimStr(S);
  { 引号描述：作为保留名（锚 grok state_desc） }
  if (System.Length(Result) >= 2) and (Result[1] = '"') and
    (Result[System.Length(Result)] = '"') then
    Result := DecodeEntities(System.Copy(Result, 2, System.Length(Result) - 2));
end;

procedure ParseState(const ASrc: string; out G: TMermaidGraph);
var
  LLines: array of string;
  LI: Integer;
  LST: string;
  LFrom, LTo: string;
  LCaption: string;
  LArrow: Integer;
  LColon: Integer;
begin
  G := Default(TMermaidGraph);
  { 分行 }
  LLines := SplitSrcLines(ASrc);
  for LI := 0 to System.Length(LLines) - 1 do
  begin
    LST := StripComment(TrimStr(LLines[LI]));
    if LST = '' then Continue;
    LArrow := System.Pos('-->', LST);
    if LArrow = 0 then Continue;
    LFrom := TrimStr(System.Copy(LST, 1, LArrow - 1));
    LST := TrimStr(System.Copy(LST, LArrow + 3, System.Length(LST) - LArrow - 2));
    LColon := System.Pos(':', LST);
    if LColon > 0 then
    begin
      LTo := TrimStr(System.Copy(LST, 1, LColon - 1));
      LCaption := DecodeEntities(TrimStr(System.Copy(LST, LColon + 1,
        System.Length(LST) - LColon)));
    end
    else
    begin
      LTo := TrimStr(LST);
      LCaption := '';
    end;
    LFrom := StripStateId(LFrom);
    LTo := StripStateId(LTo);
    if (LFrom = '') or (LTo = '') then Continue;
    if System.Length(G.Nodes) >= kMermaidMaxNodes then Exit;
    NodeIndex(G, LFrom, -1);
    NodeIndex(G, LTo, -1);
    G.Nodes[NodeIndex(G, LFrom, -1)].Caption := LFrom;
    G.Nodes[NodeIndex(G, LTo, -1)].Caption := LTo;
    if System.Length(G.Edges) < kMermaidMaxEdges then
    begin
      SetLength(G.Edges, System.Length(G.Edges) + 1);
      G.Edges[High(G.Edges)].From := NodeIndex(G, LFrom, -1);
      G.Edges[High(G.Edges)].Dest := NodeIndex(G, LTo, -1);
      G.Edges[High(G.Edges)].Caption := LCaption;
      G.Edges[High(G.Edges)].Kind := mlSolid;
      G.Edges[High(G.Edges)].Head := mhArrow;
    end;
  end;
end;

{ ── sequence 解析 ──────────────────────────────────────────────────── }

{ sequence 关键词判定（participant/actor/loop/alt/...）——不支持的
  block 关键字整行跳过（首刀只画消息/note/分割线，锚 grok SeqItem 子集） }
function SeqKeyword(const S: string): string;
var
  LR: string;
begin
  Result := LowerStr(FirstWord(S, LR));
end;

function SeqParticipant(var Q: TMermaidSequence; const AId: string;
  const ALabel: string): Integer;
var
  I: Integer;
begin
  for I := 0 to System.Length(Q.Ids) - 1 do
    if Q.Ids[I] = AId then
      Exit(I);
  SetLength(Q.Ids, System.Length(Q.Ids) + 1);
  SetLength(Q.Labels, System.Length(Q.Labels) + 1);
  Q.Ids[High(Q.Ids)] := AId;
  if ALabel <> '' then
    Q.Labels[High(Q.Labels)] := ALabel
  else
    Q.Labels[High(Q.Labels)] := AId;
  Result := System.Length(Q.Ids) - 1;
end;

procedure ParseSequence(const ASrc: string; out Q: TMermaidSequence);
var
  LLines: array of string;
  LI: Integer;
  LST: string;
  LF, LR: string;
  LKW: string;
  LOp: Integer;
  LFrom, LTo: string;
  LText: string;
  LDashed: Boolean;
  LNote: string;
  LAnchor: TMermaidSeqAnchor;
  LId1, LId2: string;
  LP2, LText2: string;
  LPos: Integer;
begin
  { 分行 }
  LLines := SplitSrcLines(ASrc);
  for LI := 0 to System.Length(LLines) - 1 do
  begin
    LST := StripComment(TrimStr(LLines[LI]));
    if LST = '' then Continue;
    LKW := LowerStr(FirstWord(LST, LR));
    { participant/actor 声明 }
    if (LKW = 'participant') or (LKW = 'actor') then
    begin
      LF := FirstWord(LR, LText);
      if LF = '' then Continue;
      { participant A as 标签 / participant "名字"：as 后为标签，否则余下为标签 }
      LP2 := LowerStr(FirstWord(LText, LText2));
      if LP2 = 'as' then
        SeqParticipant(Q, LF, DecodeEntities(TrimStr(LText2)))
      else
        SeqParticipant(Q, LF, DecodeEntities(TrimStr(LText)));
      Continue;
    end;
    if LKW = 'note' then
    begin
      { note over A, B: text / note left of A: text / note right of A: text }
      LNote := TrimStr(System.Copy(LST, 5, System.Length(LST) - 4));
      LPos := 1;
      while (LPos <= System.Length(LNote)) and not IsSpace(LNote[LPos]) do
        Inc(LPos);
      LF := System.Copy(LNote, 1, LPos - 1);
      LNote := TrimStr(System.Copy(LNote, LPos + 1, System.Length(LNote) - LPos));
      LId1 := '';
      LId2 := '';
      if LF = 'over' then
      begin
        LAnchor := msaOver;
        { 读 id1, id2 直到 ':' }
        LPos := System.Pos(':', LNote);
        if LPos = 0 then Continue;
        LId1 := TrimStr(System.Copy(LNote, 1, LPos - 1));
        LText := TrimStr(System.Copy(LNote, LPos + 1, System.Length(LNote) - LPos));
        LOp := System.Pos(',', LId1);
        if LOp > 0 then
        begin
          LId2 := TrimStr(System.Copy(LId1, LOp + 1, System.Length(LId1) - LOp));
          LId1 := TrimStr(System.Copy(LId1, 1, LOp - 1));
        end
        else
          LId2 := LId1;
      end
      else if LF = 'left' then
      begin
        LAnchor := msaLeft;
        LPos := System.Pos(':', LNote);
        if LPos = 0 then Continue;
        LId1 := TrimStr(System.Copy(LNote, 1, LPos - 1));
        LText := TrimStr(System.Copy(LNote, LPos + 1, System.Length(LNote) - LPos));
      end
      else if LF = 'right' then
      begin
        LAnchor := msaRight;
        LPos := System.Pos(':', LNote);
        if LPos = 0 then Continue;
        LId1 := TrimStr(System.Copy(LNote, 1, LPos - 1));
        LText := TrimStr(System.Copy(LNote, LPos + 1, System.Length(LNote) - LPos));
      end
      else
        Continue;
      if LId1 = '' then Continue;
      if System.Length(Q.Items) < kMermaidMaxEdges then
      begin
        SetLength(Q.Items, System.Length(Q.Items) + 1);
        Q.Items[High(Q.Items)].Kind := msiNote;
        Q.Items[High(Q.Items)].From := SeqParticipant(Q, LId1, '');
        Q.Items[High(Q.Items)].Dest := SeqParticipant(Q, LId2, '');
        Q.Items[High(Q.Items)].Anchor := LAnchor;
        Q.Items[High(Q.Items)].Text := DecodeEntities(LText);
      end;
      Continue;
    end;
    if LKW = 'activate' then Continue;
    if LKW = 'deactivate' then Continue;
    if (LKW = 'loop') or (LKW = 'alt') or (LKW = 'opt') or (LKW = 'par') or
      (LKW = 'rect') or (LKW = 'end') or (LKW = 'autonumber') or
      (LKW = 'title') then Continue;
    if LKW = '--' then
    begin
      SetLength(Q.Items, System.Length(Q.Items) + 1);
      Q.Items[High(Q.Items)].Kind := msiDivider;
      Continue;
    end;
    { 消息：A -> B: text / A --> B / A ->> B / A -->> B / A -x B 等——简化
      支持 -> 与 --> 族；先匹配 -->（dashed）再 ->（solid），避免 '-->' 被
      '->' 子串截断 From }
    LDashed := False;
    LOp := System.Pos('-->', LST);
    if LOp > 0 then
      LDashed := True
    else
      LOp := System.Pos('->', LST);
    if LOp = 0 then Continue;
    LFrom := TrimStr(System.Copy(LST, 1, LOp - 1));
    LR := TrimStr(System.Copy(LST, LOp + 2, System.Length(LST) - LOp - 1));
    { 删净前导箭头符号（'-' 与 '>' 任意组合，'-->>'/'->>' 等） }
    while (LR <> '') and ((LR[1] = '-') or (LR[1] = '>')) do
      System.Delete(LR, 1, 1);
    LTo := '';
    LText := '';
    LPos := System.Pos(':', LR);
    if LPos > 0 then
    begin
      LTo := TrimStr(System.Copy(LR, 1, LPos - 1));
      LText := DecodeEntities(TrimStr(System.Copy(LR, LPos + 1,
        System.Length(LR) - LPos)));
    end
    else
      LTo := TrimStr(LR);
    if (LFrom = '') or (LTo = '') then Continue;
    if System.Length(Q.Items) < kMermaidMaxEdges then
    begin
      SetLength(Q.Items, System.Length(Q.Items) + 1);
      Q.Items[High(Q.Items)].Kind := msiMessage;
      Q.Items[High(Q.Items)].From := SeqParticipant(Q, LFrom, '');
      Q.Items[High(Q.Items)].Dest := SeqParticipant(Q, LTo, '');
      Q.Items[High(Q.Items)].Text := LText;
      Q.Items[High(Q.Items)].Dashed := LDashed;
    end;
  end;
end;

{ ── sequence 布局（参与者列 + 消息行；锚 grok layout_sequence 简化） ── }

function LayoutSequence(const Q: TMermaidSequence; var C: TCanvas): Boolean;
const
  kGap = CODE888_TUI_MERMAID_SEQ_GAP;
  kPAD = CODE888_TUI_MERMAID_SEQ_PAD;
var
  N: Integer;
  I: Integer;
  LW: array of Integer;
  LColX: array of Integer;
  LTotalW: Integer;
  LY: Integer;
  LMsgCount: Integer;
  LFrom, LTo: Integer;
  LFromX: Integer;
  LToX: Integer;
  LBoxRow1: Integer;
  LBoxRow2: Integer;
  LTextX: Integer;
  J: Integer;
begin
  Result := False;
  N := System.Length(Q.Ids);
  if N = 0 then Exit;
  { 列宽 = 标签显示宽 + PAD*2 + 边框 2 + gap }
  SetLength(LW, N);
  SetLength(LColX, N);
  LTotalW := 0;
  for I := 0 to N - 1 do
  begin
    LW[I] := Integer(StringDisplayWidth(Q.Labels[I])) + kPAD * 2 + 2;
    LColX[I] := LTotalW;
    Inc(LTotalW, LW[I] + kGap);
  end;
  LMsgCount := System.Length(Q.Items);
  LTotalW := LTotalW - kGap;
  { 总高 = 顶部盒(2) + 生命线 + 每 item 1 行(+note 框) }
  LY := 0;
  LBoxRow1 := LY;
  LBoxRow2 := LY + 1;
  Inc(LY, 3);
  for I := 0 to LMsgCount - 1 do
    Inc(LY);
  if LY > kMermaidMaxWidth * 2 then
    LY := kMermaidMaxWidth * 2;
  { canvas 宽 = 总列宽（宽高反用：序列图横向为主） }
  if LTotalW > kMermaidMaxWidth then
    Exit(False);
  if LTotalW * LY > kMermaidMaxCells then
    Exit(False);
  CvInit(C, LTotalW, LY);
  { 参与者盒顶行 }
  for I := 0 to N - 1 do
  begin
    CvSet(C, LColX[I], LBoxRow1, '┌');
    CvSet(C, LColX[I] + LW[I] - 1, LBoxRow1, '┐');
    CvSet(C, LColX[I], LBoxRow2, '└');
    CvSet(C, LColX[I] + LW[I] - 1, LBoxRow2, '┘');
    for J := LColX[I] + 1 to LColX[I] + LW[I] - 2 do
    begin
      CvSet(C, J, LBoxRow1, '─');
      CvSet(C, J, LBoxRow2, '─');
    end;
    CvSet(C, LColX[I] + (LW[I] - Integer(StringDisplayWidth(Q.Labels[I]))) div 2,
      LBoxRow1, Q.Labels[I]);
  end;
  { 生命线（每列中心） }
  for I := 0 to N - 1 do
    CvLineV(C, LColX[I] + (LW[I] div 2), LBoxRow2 + 1, LY - 1);
  { 消息/note/divider 行 }
  LY := LBoxRow2 + 1;
  for I := 0 to LMsgCount - 1 do
  begin
    case Q.Items[I].Kind of
      msiMessage:
        begin
          LFrom := Q.Items[I].From;
          LTo := Q.Items[I].Dest;
          LFromX := LColX[LFrom] + (LW[LFrom] div 2);
          LToX := LColX[LTo] + (LW[LTo] div 2);
          if LFrom <> LTo then
          begin
            if LFromX < LToX then
            begin
              CvLineH(C, LY, LFromX, LToX);
              CvSet(C, LToX, LY, '▶');
            end
            else
            begin
              CvLineH(C, LY, LToX, LFromX);
              CvSet(C, LFromX, LY, '◀');
            end;
            if Q.Items[I].Text <> '' then
            begin
              LTextX := (LFromX + LToX) div 2 -
                Integer(StringDisplayWidth(Q.Items[I].Text)) div 2;
              if LTextX < 0 then LTextX := 0;
              { 文本与消息线同行（盖线中段） }
              CvSet(C, LTextX, LY, Q.Items[I].Text);
            end;
          end
          else
          begin
            { 自消息：A -> A：小环 }
            if Q.Items[I].Text <> '' then
              CvSet(C, LFromX + 1, LY, '↻ ' + Q.Items[I].Text);
          end;
        end;
      msiNote:
        begin
          LFrom := Q.Items[I].From;
          LTo := Q.Items[I].Dest;
          LFromX := LColX[LFrom] + (LW[LFrom] div 2);
          LToX := LColX[LTo] + (LW[LTo] div 2);
          { note 框：左/右锚建立在参与者列上 }
          if Q.Items[I].Anchor = msaOver then
          begin
            if LToX < LFromX then
            begin
              J := LToX; LToX := LFromX; LFromX := J;
            end;
            CvSet(C, LFromX, LY, '┌');
            CvSet(C, LToX, LY, '┐');
            for J := LFromX + 1 to LToX - 1 do
            begin
              CvSet(C, J, LY, '─');
              CvSet(C, J, LY + 1, '─');
            end;
            { 文本放框顶行中段（盖 '─'） }
            CvSet(C, LFromX + 1, LY, TruncateToWidth(Q.Items[I].Text,
              LToX - LFromX - 1));
            CvSet(C, LFromX, LY + 1, '└');
            CvSet(C, LToX, LY + 1, '┘');
            Inc(LY);
          end
          else
          begin
            { left/right of：画在参与者列外侧（挨着生命线左侧/右侧） }
            CvSet(C, LFromX, LY, TruncateToWidth(Q.Items[I].Text,
              kMermaidLabelWidth));
          end;
        end;
      msiDivider:
        begin
          CvLineH(C, LY, 0, C.W - 1);
        end;
    end;
    Inc(LY);
  end;
  Result := True;
end;

{ ── 解析/渲染：pie ──────────────────────────────────────────────────── }

{ pie 源解析（锚 grok mermaid-to-svg pie_diagram.rs parse 语义子集）：
  首个有效行须为 `pie [showData]`；`title ...` 可选标题；`%%` 整行注释；
  切片 `"Label" : value`（标签引号可选，值走 core TryStrToFloat）。
  宽容侧：声明词/showData/title 大小写不敏感（grok 大小写敏感，此处只把
  落框变成 art，不把 art 变成落框）；负值拒绝（终端条形无法诚实表达）。
  total<=0 / 零切片 / 非法行 / 超解析上限 → False（调用方源码落框）。 }
function ParsePie(const ASrc: string; out P: TMermaidPie): Boolean;
var
  LLines: TStringArray;
  I, J, LC: Integer;
  LLine, LTok, LRest, LLabel, LValStr: string;
  LValue: Double;
begin
  P := Default(TMermaidPie);
  Result := False;
  LLines := SplitSrcLines(ASrc);
  I := 0;
  while I < System.Length(LLines) do
  begin
    LLine := TrimStr(LLines[I]);
    if (LLine <> '') and (System.Copy(LLine, 1, 2) <> '%%') then
      Break;
    Inc(I);
  end;
  if I >= System.Length(LLines) then
    Exit;
  { 声明行首 token 须为 pie }
  J := 1;
  while (J <= System.Length(LLine)) and not IsSpace(LLine[J]) do Inc(J);
  if LowerStr(System.Copy(LLine, 1, J - 1)) <> 'pie' then
    Exit;
  LRest := TrimStr(System.Copy(LLine, J, System.Length(LLine) - J + 1));
  while LRest <> '' do
  begin
    J := 1;
    while (J <= System.Length(LRest)) and not IsSpace(LRest[J]) do Inc(J);
    LTok := LowerStr(System.Copy(LRest, 1, J - 1));
    if LTok = 'showdata' then
      P.ShowData := True;
    LRest := TrimStr(System.Copy(LRest, J, System.Length(LRest) - J + 1));
  end;
  Inc(I);
  while I < System.Length(LLines) do
  begin
    LLine := TrimStr(LLines[I]);
    Inc(I);
    if (LLine = '') or (System.Copy(LLine, 1, 2) = '%%') then
      Continue;
    if LowerStr(System.Copy(LLine, 1, 6)) = 'title ' then
    begin
      LLine := TrimStr(System.Copy(LLine, 7, System.Length(LLine) - 6));
      if LLine <> '' then
        P.Title := LLine;
      Continue;
    end;
    LC := System.Pos(':', LLine);
    if LC <= 0 then
      Exit;
    LLabel := TrimStr(System.Copy(LLine, 1, LC - 1));
    if (System.Length(LLabel) >= 2) and (LLabel[1] = '"') and
      (LLabel[System.Length(LLabel)] = '"') then
      LLabel := System.Copy(LLabel, 2, System.Length(LLabel) - 2);
    LValStr := TrimStr(System.Copy(LLine, LC + 1, System.Length(LLine) - LC));
    if not TryStrToFloat(LValStr, LValue) then
      Exit;
    if LValue < 0 then
      Exit;
    if System.Length(P.Slices) >= kMermaidMaxNodes then
      Exit;
    SetLength(P.Slices, System.Length(P.Slices) + 1);
    P.Slices[System.Length(P.Slices) - 1].Caption := LLabel;
    P.Slices[System.Length(P.Slices) - 1].Value := LValue;
    P.Total := P.Total + LValue;
  end;
  if System.Length(P.Slices) = 0 then
    Exit;
  if P.Total <= 0 then
    Exit;
  Result := True;
end;

{ pie art 行：可选标题 + 每切片一行 `标签  bar  百分比 [值]`（源码序；
  grok 引擎饼片按值降序、图例保序——终端取源码序保可预测，注释见类型）。
  bar 宽 kPieBarMax 按占比四舍五入、>0 切片至少 1 格，余段 ░ 补齐等宽；
  百分比一位小数（整数十分位 tenth 拼串，不引入浮点格式化依赖）。
  任一行超 kMermaidMaxWidth → False（调用方 TooWide 落源）。 }
{ pie 单行组装。 }
function FormatPieRow(const ACap: string; AWidth: Integer; const ABar, APct: string;
  AShowData: Boolean; AValue: Double): string;
var
  ToStr: function(const AValue: Double): string;
begin
  Result := PadRightWidth(ACap, AWidth) + '  ' + ABar + ' ' + APct;
  if AShowData then
  begin
    { 间接调用：core FloatToStr 为 inline，其内嵌 BytesCopy 在直接展开点报 note }
    ToStr := @FloatToStr;
    Result := Result + ' (' + ToStr(AValue) + ')';
  end;
end;

function BuildPieRows(const P: TMermaidPie; out ARows: TStringArray): Boolean;
const
  kPieBarMax = 24;
var
  I, LW, LFull, LTenth: Integer;
  LCap, LBar, LPct, LRow: string;
begin
  Result := False;
  SetLength(ARows, 0);
  if (P.Total <= 0) or (System.Length(P.Slices) = 0) then
    Exit;
  LW := 0;
  for I := 0 to System.Length(P.Slices) - 1 do
  begin
    LCap := TruncateToWidth(P.Slices[I].Caption, kMermaidLabelWidth);
    if Integer(StringDisplayWidth(LCap)) > LW then
      LW := Integer(StringDisplayWidth(LCap));
  end;
  for I := 0 to System.Length(P.Slices) - 1 do
  begin
    LFull := Integer(System.Round(P.Slices[I].Value / P.Total * kPieBarMax));
    if (P.Slices[I].Value > 0) and (LFull <= 0) then
      LFull := 1;
    if LFull > kPieBarMax then
      LFull := kPieBarMax;
    LBar := DupeStr('█', LFull) + DupeStr('░', kPieBarMax - LFull);
    LTenth := Integer(System.Round(P.Slices[I].Value / P.Total * 1000));
    LPct := IntToStr(LTenth div 10) + '.' + IntToStr(LTenth mod 10) + '%';
    LCap := TruncateToWidth(P.Slices[I].Caption, kMermaidLabelWidth);
    LRow := FormatPieRow(LCap, LW, LBar, LPct, P.ShowData, P.Slices[I].Value);
    if Integer(StringDisplayWidth(LRow)) > kMermaidMaxWidth then
      Exit;
    SetLength(ARows, System.Length(ARows) + 1);
    ARows[System.Length(ARows) - 1] := LRow;
  end;
  if P.Title <> '' then
  begin
    SetLength(ARows, System.Length(ARows) + 1);
    for I := System.Length(ARows) - 1 downto 1 do
      ARows[I] := ARows[I - 1];
    ARows[0] := TruncateToWidth(P.Title, kMermaidMaxWidth);
  end;
  Result := True;
end;

{ ── 渲染入口 ───────────────────────────────────────────────────────── }

function TuiMermaidRender(const ASrc: string): TMermaidArt;
var
  LKind: TMermaidKind;
  G: TMermaidGraph;
  Q: TMermaidSequence;
  LPie: TMermaidPie;
  C: TCanvas;
  LLines: array of string;
  I: Integer;
  LFirst: string;
begin
  Result := Default(TMermaidArt);
  G := Default(TMermaidGraph);
  Q := Default(TMermaidSequence);
  { 首行判定图型 }
  LFirst := TrimStr(ASrc);
  I := System.Pos(#10, LFirst);
  if I > 0 then
    LFirst := System.Copy(LFirst, 1, I - 1);
  LKind := TuiMermaidKindOf(LFirst);
  case LKind of
    mkGraph:
      begin
        if not ParseGraph(ASrc, G) then
          Exit(FallbackArt(ASrc, False));
        if System.Length(G.Nodes) = 0 then
          Exit(FallbackArt(ASrc, False));
        ComputeRanks(G);
        C := Default(TCanvas);
        if not LayoutFlowchart(G, C) then
          Exit(FallbackArt(ASrc, True));
        LLines := CvToLines(C);
        Result.OK := True;
        Result.Rows := LLines;
        Result.NodeHits := CollectNodeHits(G);   { 刀 47：节点命中 span }
      end;
    mkState:
      begin
        G := Default(TMermaidGraph);
        ParseState(ASrc, G);
        if System.Length(G.Nodes) = 0 then
          Exit(FallbackArt(ASrc, False));
        ComputeRanks(G);
        C := Default(TCanvas);
        if not LayoutFlowchart(G, C) then
          Exit(FallbackArt(ASrc, True));
        LLines := CvToLines(C);
        Result.OK := True;
        Result.Rows := LLines;
        Result.NodeHits := CollectNodeHits(G);   { 刀 47：节点命中 span }
      end;
    mkClass:
      begin
        G := Default(TMermaidGraph);
        ParseClass(ASrc, G);
        if System.Length(G.Nodes) = 0 then
          Exit(FallbackArt(ASrc, False));
        ComputeRanks(G);
        C := Default(TCanvas);
        if not LayoutFlowchart(G, C) then
          Exit(FallbackArt(ASrc, True));
        LLines := CvToLines(C);
        Result.OK := True;
        Result.Rows := LLines;
        Result.NodeHits := CollectNodeHits(G);   { 刀 47：节点命中 span }
      end;
    mkEr:
      begin
        G := Default(TMermaidGraph);
        ParseEr(ASrc, G);
        if System.Length(G.Nodes) = 0 then
          Exit(FallbackArt(ASrc, False));
        ComputeRanks(G);
        C := Default(TCanvas);
        if not LayoutFlowchart(G, C) then
          Exit(FallbackArt(ASrc, True));
        LLines := CvToLines(C);
        Result.OK := True;
        Result.Rows := LLines;
        Result.NodeHits := CollectNodeHits(G);   { 刀 47：节点命中 span }
      end;
    mkSequence:
      begin
        Q := Default(TMermaidSequence);
        ParseSequence(ASrc, Q);
        if System.Length(Q.Ids) = 0 then
          Exit(FallbackArt(ASrc, False));
        C := Default(TCanvas);
        if not LayoutSequence(Q, C) then
          Exit(FallbackArt(ASrc, True));
        LLines := CvToLines(C);
        Result.OK := True;
        Result.Rows := LLines;
        Result.NodeHits := CollectNodeHits(G);   { 刀 47：节点命中 span }
      end;
    mkPie:
      begin
        LPie := Default(TMermaidPie);
        if not ParsePie(ASrc, LPie) then
          Exit(FallbackArt(ASrc, False));
        if not BuildPieRows(LPie, LLines) then
          Exit(FallbackArt(ASrc, True));
        Result.OK := True;
        Result.Rows := LLines;
        { 命中 span：饼行为聚合文本行，无节点盒 → 空（序列图空 G 同例） }
      end;
    else
      Result := FallbackArt(ASrc, False);
  end;
end;

end.
