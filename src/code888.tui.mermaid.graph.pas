unit code888.tui.mermaid.graph;

{**
 * K4.1 mermaid graph 解析簇——节点声明/边语句/全图组装（subgraph 栈）。
 * 逐字搬移自 code888.tui.mermaid，零逻辑改动。
 *}

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.base,
  nextpas.core.text.conv,
  nextpas.core.text.width,
  code888.tui.mermaid.model;

{ 图型判定（块渲染器探测用：首行（去空白）匹配各图型声明） }
function TuiMermaidKindOf(const ALine: string): TMermaidKind;

function IsDotted(const AK: TMermaidLineKind): Boolean; inline;

function NodeIndex(var G: TMermaidGraph; const AId: string;
  AGroup: Integer): Integer;

function ParseGraph(const ASrc: string; out G: TMermaidGraph): Boolean;

implementation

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

{ 节点 id 读入（字母数字 _ -） }
function IsIdChar(C: Char): Boolean; inline;
begin
  Result := ((C >= 'a') and (C <= 'z')) or ((C >= 'A') and (C <= 'Z')) or
    ((C >= '0') and (C <= '9')) or (C = '_') or (C = '-');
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

end.
