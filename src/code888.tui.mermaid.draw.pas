unit code888.tui.mermaid.draw;

{**
 * K4.1 mermaid draw 簇——组盒绘制/反向边判定/自环/边布线（TD/LR）+ 反向边母线槽位。
 * 逐字搬移自 code888.tui.mermaid，零逻辑改动。
 *}

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.base,
  nextpas.core.text.conv,
  nextpas.core.text.width,
  code888.version,
  code888.tui.mermaid.model,
  code888.tui.mermaid.canvas,
  code888.tui.mermaid.graph,
  code888.tui.mermaid.layout;

procedure DrawGroupBoxes(var C: TCanvas; const G: TMermaidGraph);
function IsBackEdge(const G: TMermaidGraph; AFrom, ATo: Integer): Boolean;
procedure DrawSelfLoop(var C: TCanvas; const G: TMermaidGraph;
  E: Integer);
procedure DrawEdgesTd(var C: TCanvas; const G: TMermaidGraph);
procedure DrawEdgesLr(var C: TCanvas; const G: TMermaidGraph);
function LayoutFlowchart(var G: TMermaidGraph; var C: TCanvas): Boolean;

function AssignBackLanes(var G: TMermaidGraph): Integer;

implementation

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
{ 上界：反向边数 ≤ 边数 ≤ kMermaidMaxEdges = 512（src/code888.version.pas:94；
  解析 add-edge 封顶 src/code888.tui.mermaid.render.pas:723 等，四解析器同形）；
  插入排序 O(L²) + 逐层贪心比对 O(L²)，L≤512 帽内不换算法。 }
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

end.
