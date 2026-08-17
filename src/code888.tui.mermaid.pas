unit code888.tui.mermaid;

{**
 * 刀 24 — 消息流 mermaid 渲染面：` ```mermaid ` 围栏 → Unicode 盒绘图
 * art（纯函数，无 IO、无状态、禁 RTL）。
 *
 * 图型范围（锚 grok-build xai-grok-markdown mermaid.rs 首版）：
 *   graph/flowchart、sequenceDiagram、stateDiagram；
 * 不支持的图型 / 解析失败 / 超限 → 源码落框 fallback（锚 grok）。
 * 盒绘图按内部 kMermaidMaxWidth 渲染，超宽 → TooWide（调用方降级）。
 *
 * 数据流：源文本 → 解析器（graph/state/sequence）→ layout（rank +
 * barycenter + 网格布线 / 参与者列）→ Canvas 掩码盒绘 → 行数组。
 *}

{$mode objfpc}{$H+}{$modeswitch advancedrecords}

interface

uses
  nextpas.core.base;

const
  { art 最大列宽（区块渲染器无视口宽度上下文；超限 → fallback 源码，
    锚 grok max_width → Oversize::Width → fallback） }
  kMermaidMaxWidth = 100;
  { 节点标签最大显示宽 / 行数（溢出截断 + 省略，锚 grok WRAP_WIDTH/MAX_LINES） }
  kMermaidLabelWidth = 24;
  kMermaidLabelLines = 4;
  { 解析上限（锚 grok MAX_NODES/MAX_EDGES） }
  kMermaidMaxNodes = 128;
  kMermaidMaxEdges = 512;
  { Canvas 上限（锚 grok 1<<21 cells） }
  kMermaidMaxCells = 1 shl 21;

  { fallback 框字符 }
  RM_FRAME_TL = '┌'; RM_FRAME_TR = '┐';
  RM_FRAME_BL = '└'; RM_FRAME_BR = '┘';
  RM_FRAME_H = '─'; RM_FRAME_V = '│';

type
  { 图型判定（入口分支） }
  TMermaidKind = (mkGraph, mkSequence, mkState, mkOther);

  { 节点形状（锚 grok Shape 子集） }
  TMermaidShape = (msBox, msRound, msDiamond);

  { 边线型 / 箭头（锚 grok LineKind/Head 子集） }
  TMermaidLineKind = (mlSolid, mlDashed, mlThick);
  TMermaidHead = (mhNone, mhArrow, mhOpen);

  TMermaidNode = record
    Id: string;
    Caption: string;
    Shape: TMermaidShape;
    Rank: Integer;   { 分层（TD 行）；layout 填充 }
    X, Y: Integer;   { 画布坐标（左上）；layout 填充 }
    W, H: Integer;
  end;

  TMermaidEdge = record
    From, Dest: Integer;   { 节点索引 }
    Caption: string;
    Kind: TMermaidLineKind;
    Head: TMermaidHead;
  end;

  TMermaidGraph = record
    Nodes: array of TMermaidNode;
    Edges: array of TMermaidEdge;
    Title: string;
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

  { 渲染产物：行数组 + 状态 }
  TMermaidArt = record
    OK: Boolean;        { False = fallback（源落在 Rows，带框） }
    TooWide: Boolean;   { True 且 OK = 超宽回落源（TooWide 框提示） }
    Rows: array of string;
  end;

{ 主入口：源 → art。OK=False（不识别/解析失败/空）→ 调用方保留原文；
  TooWide=True → art.Rows 为超宽提示框 + 源。 }
function TuiMermaidRender(const ASrc: string): TMermaidArt;

{ 图型判定（块渲染器探测用：首行（去空白）匹配三种图型声明） }
function TuiMermaidKindOf(const ALine: string): TMermaidKind;

implementation

uses
  nextpas.core.text.conv,
  nextpas.core.text.width;

type
  TMermaidRows = array of string;
  TGroups = array of array of Integer;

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

{ 重复字符串 N 次（框线为多字节 UTF-8 字符，按整串重复） }
function DupeStr(const S: string; N: Integer): string;
var
  I: Integer;
begin
  Result := '';
  for I := 1 to N do
    Result := Result + S;
end;

{ 按显示宽左对齐补空格（多字节安全：超宽截断到 N 列，不足补空格） }
function PadRightWidth(const S: string; N: Integer): string;
var
  LCols: Integer;
  I: Integer;
begin
  LCols := Integer(StringDisplayWidth(S));
  if LCols >= N then
    Result := TruncateToWidth(S, N)
  else
  begin
    Result := S;
    for I := LCols + 1 to N do
      Result := Result + ' ';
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
  常用；其余原样保留（锚 grok decode_html_entities 但只做常用集） }
function DecodeEntities(const S: string): string;
var
  I: Integer;
begin
  Result := '';
  I := 1;
  while I <= System.Length(S) do
  begin
    if S[I] = '&' then
    begin
      if System.Copy(S, I, 5) = '&amp;' then
      begin
        Result := Result + '&'; Inc(I, 5); Continue;
      end
      else if System.Copy(S, I, 4) = '&lt;' then
      begin
        Result := Result + '<'; Inc(I, 4); Continue;
      end
      else if System.Copy(S, I, 4) = '&gt;' then
      begin
        Result := Result + '>'; Inc(I, 4); Continue;
      end
      else if System.Copy(S, I, 6) = '&quot;' then
      begin
        Result := Result + '"'; Inc(I, 6); Continue;
      end
      else if System.Copy(S, I, 5) = '&#39;' then
      begin
        Result := Result + ''''; Inc(I, 5); Continue;
      end
      else if System.Copy(S, I, 6) = '&nbsp;' then
      begin
        Result := Result + ' '; Inc(I, 6); Continue;
      end;
    end;
    Result := Result + S[I];
    Inc(I);
  end;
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
  LSrc: string;
begin
  { 源按行切 }
  LSrc := ASrc;
  SetLength(L, 0);
  I := 1;
  while I <= System.Length(LSrc) do
  begin
    if LSrc[I] = #10 then
    begin
      SetLength(L, System.Length(L) + 1);
      L[High(L)] := System.Copy(LSrc, 1, I - 1);
      System.Delete(LSrc, 1, I);
      I := 1;
      Continue;
    end;
    Inc(I);
  end;
  if TrimStr(LSrc) <> '' then
  begin
    SetLength(L, System.Length(L) + 1);
    L[High(L)] := LSrc;
  end;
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
      if (I + 4 <= System.Length(S)) and (S[I + 1] = '-') and
        (S[I + 2] = '.') and (S[I + 3] = '>') then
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

{ 图节点查询/追加 }
function NodeIndex(var G: TMermaidGraph; const AId: string): Integer;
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
end;

{ 单条 graph 语句：A-->B / A--text-->B / A --> B: label /
  A［label］ --> B｛label2｝；A 可带形状声明。 }
procedure ParseGraphStatement(const ST: string; var G: TMermaidGraph);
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
    LFrom := NodeIndex(G, System.Copy(LFromS, 1, I - 1));
    I := ParseNodeDecl(LFromS, I, LLabel, LShape);
    if LLabel <> '' then
    begin
      G.Nodes[LFrom].Caption := DecodeEntities(LLabel);
      G.Nodes[LFrom].Shape := LShape;
    end;
  end
  else
    LFrom := NodeIndex(G, LFromS);
  { 目标端同样允许形状声明 }
  if LToS = '' then Exit;
  I := 1;
  while (I <= System.Length(LToS)) and IsIdChar(LToS[I]) do Inc(I);
  if (I <= System.Length(LToS)) and
    ((LToS[I] = '[') or (LToS[I] = '(') or (LToS[I] = '{')) then
  begin
    LTo := NodeIndex(G, System.Copy(LToS, 1, I - 1));
    I := ParseNodeDecl(LToS, I, LLabel, LShape);
    if LLabel <> '' then
    begin
      G.Nodes[LTo].Caption := DecodeEntities(LLabel);
      G.Nodes[LTo].Shape := LShape;
    end;
  end
  else
    LTo := NodeIndex(G, LToS);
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

{ 孤立节点语句：`A` / `A[label]` / `A((label))`——无边时建节点 }
procedure ParseGraphLoneNode(const ST: string; var G: TMermaidGraph);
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
  if NodeIndex(G, LId) >= kMermaidMaxNodes then Exit;
  if I <= System.Length(ST) then
  begin
    I := ParseNodeDecl(ST, I, LLabel, LShape);
    if LLabel <> '' then
    begin
      G.Nodes[NodeIndex(G, LId)].Caption := DecodeEntities(LLabel);
      G.Nodes[NodeIndex(G, LId)].Shape := LShape;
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

{ 整段 graph 源解析：逐行（`;` 分隔语句）；跳过方向声明行/classDef/style 等 }
function ParseGraph(const ASrc: string; out G: TMermaidGraph): Boolean;
var
  LLines: array of string;
  LI, LJ: Integer;
  LST: string;
  LW: string;
  LR: string;
  LStmts: array of string;
  LK: Integer;
  LSrc: string;
begin
  Result := False;
  G := Default(TMermaidGraph);
  { 分行 }
  LSrc := ASrc;
  SetLength(LLines, 0);
  LI := 1;
  while LI <= System.Length(LSrc) do
  begin
    if LSrc[LI] = #10 then
    begin
      SetLength(LLines, System.Length(LLines) + 1);
      LLines[High(LLines)] := System.Copy(LSrc, 1, LI - 1);
      System.Delete(LSrc, 1, LI);
      LI := 1;
      Continue;
    end;
    Inc(LI);
  end;
  if TrimStr(LSrc) <> '' then
  begin
    SetLength(LLines, System.Length(LLines) + 1);
    LLines[High(LLines)] := LSrc;
  end;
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
      LW := FirstWord(LST, LR);
      if (LW = 'graph') or (LW = 'flowchart') or (LW = '%%') then Continue;
      if (LW = 'subgraph') or (LW = 'end') or (LW = 'classDef') or
        (LW = 'style') or (LW = 'linkStyle') or (LW = 'direction') or
        (LW = 'click') then Continue;
      { 含边操作符 → 边语句；否则孤立节点 }
      if HasEdgeOp(LST) then
        ParseGraphStatement(LST, G)
      else
        ParseGraphLoneNode(LST, G);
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
  kbU = 1; kbD = 2; kbL = 4; kbR = 8;

procedure DrawBox(var C: TCanvas; const AN: TMermaidNode); forward;

{ 水平线段 [x0,x1] 含端点（掩码 L/R） }
procedure CvLineH(var C: TCanvas; AY, AX0, AX1: Integer);
var
  X: Integer;
begin
  if AX1 < AX0 then Exit;
  for X := AX0 to AX1 do
  begin
    CvBits(C, X, AY, kbL or kbR);
  end;
end;

{ 垂直线段 [y0,y1] 含端点 }
procedure CvLineV(var C: TCanvas; AX, AY0, AY1: Integer);
var
  Y: Integer;
begin
  if AY1 < AY0 then Exit;
  for Y := AY0 to AY1 do
  begin
    CvBits(C, AX, Y, kbU or kbD);
  end;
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

{ 布局：尺寸 → 坐标（TD 行列）→ 画布（盒 + 布线 + 边标签） }
function LayoutFlowchart(const G: TMermaidGraph; var C: TCanvas): Boolean;
const
  kGapX = 3;   { 节点列距 }
  kGapY = 2;   { rank 行距（垂直通道） }
var
  N, I, E: Integer;
  R: Integer;
  LMaxRank: Integer;
  LByRank: TGroups;
  LX, LY: Integer;
  LRowH: Integer;
  LTotalW: Integer;
  LTotalH: Integer;
  LCxS, LCyS, LCxD, LCyD: Integer;
  LCX: Integer;
  LMidY: Integer;
  LCap: array of string;
  LCapW: Integer;
  LCaptionRow: Integer;
begin
  Result := False;
  N := System.Length(G.Nodes);
  if N = 0 then Exit;
  LMaxRank := 0;
  for I := 0 to N - 1 do
    if G.Nodes[I].Rank > LMaxRank then
      LMaxRank := G.Nodes[I].Rank;
  { 节点盒尺寸：宽 = 标签显示宽 + PAD*2 + 边框 2；高 = 3（单行盒） }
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
    else
    begin
      G.Nodes[I].W := LCapW + 4;
      G.Nodes[I].H := System.Length(LCap) + 2;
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
  { 坐标分配：行内 x 累加；行间 y 累加 }
  LY := 0;
  LTotalW := 0;
  for R := 0 to LMaxRank do
  begin
    LX := 0;
    LRowH := 0;
    for I := 0 to System.Length(LByRank[R]) - 1 do
    begin
      G.Nodes[LByRank[R][I]].X := LX;
      G.Nodes[LByRank[R][I]].Y := LY;
      Inc(LX, G.Nodes[LByRank[R][I]].W + kGapX);
      if G.Nodes[LByRank[R][I]].H > LRowH then
        LRowH := G.Nodes[LByRank[R][I]].H;
    end;
    if LX - kGapX > LTotalW then
      LTotalW := LX - kGapX;
    Inc(LY, LRowH + kGapY);
  end;
  LTotalH := LY;
  { 尾部不留 gap 空行 }
  if LTotalH > kGapY then
    Dec(LTotalH, kGapY);
  if LTotalW > kMermaidMaxWidth then
    Exit(False);   { TooWide → 调用方 fallback }
  if LTotalW * LTotalH > kMermaidMaxCells then
    Exit(False);
  CvInit(C, LTotalW, LTotalH);
  { 画盒 }
  for I := 0 to N - 1 do
    DrawBox(C, G.Nodes[I]);
  { 布线（TD 垂直总线：源底 → 通道中点 → 目的顶） }
  for E := 0 to System.Length(G.Edges) - 1 do
  begin
    LCxS := G.Nodes[G.Edges[E].From].X +
      (G.Nodes[G.Edges[E].From].W div 2);
    LCxD := G.Nodes[G.Edges[E].Dest].X +
      (G.Nodes[G.Edges[E].Dest].W div 2);
    LCyS := G.Nodes[G.Edges[E].From].Y + G.Nodes[G.Edges[E].From].H;
    LCyD := G.Nodes[G.Edges[E].Dest].Y;
    if LCyD <= LCyS then
      Continue;   { 同层/反向边：跳过（layout 为 TD 单向） }
    LMidY := (LCyS + LCyD) div 2;
    if (LCxS = LCxD) then
    begin
      { 同列直连：竖线到箭前行（不穿目标盒顶） }
      CvLineV(C, LCxS, LCyS, LCyD - 1);
    end
    else
    begin
      CvLineV(C, LCxS, LCyS, LMidY);
      CvLineH(C, LMidY, LCxS, LCxD);
      CvLineV(C, LCxD, LMidY, LCyD - 1);
    end;
    { 边标签：水平段行（中点居中；超宽右贴边缘并截断） }
    if G.Edges[E].Caption <> '' then
    begin
      LCaptionRow := LMidY;
      LCX := (LCxS + LCxD) div 2 -
        Integer(StringDisplayWidth(G.Edges[E].Caption)) div 2;
      if LCX < 1 then
        LCX := 1;
      CvSet(C, LCX, LCaptionRow,
        TruncateToWidth(G.Edges[E].Caption, kMermaidLabelWidth));
    end;
    { 目的端箭头（盖在目的盒上沿之前一格） }
    if G.Edges[E].Head = mhArrow then
    begin
      CvSet(C, LCxD, LCyD - 1, '►');
    end;
  end;
  Result := True;
end;

{ 节点盒绘制（锚 grok draw_box：┌─┐│label│└─┘ / ╭─╮ 圆角 / 菱形） }
procedure DrawBox(var C: TCanvas; const AN: TMermaidNode);
var
  I: Integer;
  LCap: array of string;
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
  LSrc: string;
begin
  G := Default(TMermaidGraph);
  { 分行 }
  LSrc := ASrc;
  SetLength(LLines, 0);
  LI := 1;
  while LI <= System.Length(LSrc) do
  begin
    if LSrc[LI] = #10 then
    begin
      SetLength(LLines, System.Length(LLines) + 1);
      LLines[High(LLines)] := System.Copy(LSrc, 1, LI - 1);
      System.Delete(LSrc, 1, LI);
      LI := 1;
      Continue;
    end;
    Inc(LI);
  end;
  if TrimStr(LSrc) <> '' then
  begin
    SetLength(LLines, System.Length(LLines) + 1);
    LLines[High(LLines)] := LSrc;
  end;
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
    NodeIndex(G, LFrom);
    NodeIndex(G, LTo);
    G.Nodes[NodeIndex(G, LFrom)].Caption := LFrom;
    G.Nodes[NodeIndex(G, LTo)].Caption := LTo;
    if System.Length(G.Edges) < kMermaidMaxEdges then
    begin
      SetLength(G.Edges, System.Length(G.Edges) + 1);
      G.Edges[High(G.Edges)].From := NodeIndex(G, LFrom);
      G.Edges[High(G.Edges)].Dest := NodeIndex(G, LTo);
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
  LSrc: string;
  LPos: Integer;
begin
  { 分行 }
  LSrc := ASrc;
  SetLength(LLines, 0);
  LI := 1;
  while LI <= System.Length(LSrc) do
  begin
    if LSrc[LI] = #10 then
    begin
      SetLength(LLines, System.Length(LLines) + 1);
      LLines[High(LLines)] := System.Copy(LSrc, 1, LI - 1);
      System.Delete(LSrc, 1, LI);
      LI := 1;
      Continue;
    end;
    Inc(LI);
  end;
  if TrimStr(LSrc) <> '' then
  begin
    SetLength(LLines, System.Length(LLines) + 1);
    LLines[High(LLines)] := LSrc;
  end;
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
  kGap = 2;
  kPAD = 1;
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

{ ── 渲染入口 ───────────────────────────────────────────────────────── }

function TuiMermaidRender(const ASrc: string): TMermaidArt;
var
  LKind: TMermaidKind;
  G: TMermaidGraph;
  Q: TMermaidSequence;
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
      end;
    else
      Result := FallbackArt(ASrc, False);
  end;
end;

end.
