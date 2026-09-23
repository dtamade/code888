unit code888.tui.mermaid.layout;

{**
 * K4.1 mermaid layout 簇——标签 wrap + rank/barycenter/尺寸/组链/锚点/组框/
 * 交叠消解 + flowchart 总装 + 盒绘制（总装调用 DrawBox）。
 * 逐字搬移自 code888.tui.mermaid，零逻辑改动。
 *}

{$mode objfpc}{$H+}
{$modeswitch advancedrecords}

interface

uses
  nextpas.core.base,
  nextpas.core.text.conv,
  nextpas.core.text.width,
  code888.version,
  code888.tui.mermaid.model,
  code888.tui.mermaid.canvas;

type
  TGroups = array of array of Integer;
  TGroupChain = array of Integer;   { 组链（根→叶）；命名类型供 SetLength }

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
function CollectNodeHits(const G: TMermaidGraph): TNodeHitArray;
procedure ResolveClusterOverlaps(var G: TMermaidGraph);
procedure DrawBox(var C: TCanvas; const AN: TMermaidNode);

implementation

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

end.
