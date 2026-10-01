program test_mermaid;

{ 刀 24 — mermaid 渲染单元门测：图型判定 / 三图型盒绘输出 / fallback /
  超限 / 空源。盒绘快照断言只锚少数字符串（框角 + 关键行），不锁全图。}

{$I nextpas.core.settings.inc}

uses
  nextpas.core.test,
  nextpas.core.base,
  nextpas.core.text.conv,
  nextpas.core.text.width,
  nextpas.core.process,
  nextpas.core.process.base,
  nextpas.core.time.base,
  code888.tui.mermaid;

var
  T: TTestSuite;

function Dupe(const S: string; N: Integer): string;
var
  I: Integer;
begin
  Result := '';
  for I := 1 to N do
    Result := Result + S;
end;

{ 图型判定（首行语义） }
procedure TestKindOf;
begin
  CheckTrue(TuiMermaidKindOf('graph TD') = mkGraph, 'graph TD → mkGraph');
  CheckTrue(TuiMermaidKindOf('flowchart LR') = mkGraph, 'flowchart → mkGraph');
  CheckTrue(TuiMermaidKindOf('sequenceDiagram') = mkSequence,
    'sequenceDiagram → mkSequence');
  CheckTrue(TuiMermaidKindOf('stateDiagram') = mkState, 'stateDiagram → mkState');
  CheckTrue(TuiMermaidKindOf('stateDiagram-v2') = mkState,
    'stateDiagram-v2 → mkState');
  CheckTrue(TuiMermaidKindOf('classDiagram') = mkClass, 'classDiagram → mkClass');
  CheckTrue(TuiMermaidKindOf('classDiagram-v2') = mkClass,
    'classDiagram-v2 → mkClass');
  CheckTrue(TuiMermaidKindOf('erDiagram') = mkEr, 'erDiagram → mkEr');
  CheckTrue(TuiMermaidKindOf('pie') = mkPie, 'pie → mkPie');
  CheckTrue(TuiMermaidKindOf('pie showData') = mkPie, 'pie showData → mkPie');
  CheckTrue(TuiMermaidKindOf('  pie title 占比') = mkPie, 'pie leading space ok');
  CheckTrue(TuiMermaidKindOf('  graph TD') = mkGraph, 'leading space ok');
  CheckTrue(TuiMermaidKindOf('') = mkOther, 'empty → mkOther');
end;

{ 最小 graph：TD 直连两盒 + 竖线 + 箭头 }
procedure TestMinimalGraph;
var
  A: TMermaidArt;
begin
  A := TuiMermaidRender('graph TD'#10'  A --> B');
  CheckTrue(A.OK, 'minimal graph ok');
  CheckTrue(not A.TooWide, 'minimal not too wide');
  CheckTrue(System.Length(A.Rows) >= 6, 'minimal rows >= 6');
  if System.Length(A.Rows) > 0 then
    CheckEqual('┌───┐', A.Rows[0], 'first row box top');
  if System.Length(A.Rows) > 5 then
    CheckEqual('┌───┐', A.Rows[5], 'second box top');
end;

{ 刀 47：节点命中 span——布局后每节点盒逐行（行 = 画布行 = 块内行；
  列区间 = 盒宽；Caption = 节点标签；NodeIdx = 节点下标）。
  点击复制 / hover 高亮共用同一命中数据。 }
procedure TestNodeHits;
var
  A: TMermaidArt;
  I: Integer;
  LNodeA, LNodeB: Integer;
  LA: array of Integer;
begin
  A := TuiMermaidRender('graph TD'#10'  A --> B');
  CheckTrue(A.OK, 'node hits ok');
  { 两盒 × 3 行（顶/标签/底）→ ≥6 spans；A 盒行 0..2 列 0..4 }
  CheckTrue(System.Length(A.NodeHits) >= 6, 'two boxes × 3 rows spans');
  LNodeA := -1;
  LNodeB := -1;
  for I := 0 to System.Length(A.NodeHits) - 1 do
  begin
    if A.NodeHits[I].Caption = 'A' then
    begin
      LNodeA := A.NodeHits[I].NodeIdx;
      CheckEqual(0, A.NodeHits[I].ColFrom, 'A col from');
      CheckEqual(5, A.NodeHits[I].ColTo, 'A col to');
      CheckTrue((A.NodeHits[I].Row >= 0) and (A.NodeHits[I].Row <= 2),
        'A row in box');
    end
    else if A.NodeHits[I].Caption = 'B' then
    begin
      LNodeB := A.NodeHits[I].NodeIdx;
      CheckEqual(0, A.NodeHits[I].ColFrom, 'B col from');
      CheckEqual(5, A.NodeHits[I].ColTo, 'B col to');
      CheckTrue((A.NodeHits[I].Row >= 5) and (A.NodeHits[I].Row <= 7),
        'B row in box');
    end;
  end;
  CheckTrue(LNodeA >= 0, 'A node idx found');
  CheckTrue(LNodeB >= 0, 'B node idx found');
  CheckTrue(LNodeA <> LNodeB, 'A/B distinct node idx');
  { 同节点 span 行升序且盒内行连续（逐行投影） }
  LA := nil;
  for I := 0 to System.Length(A.NodeHits) - 1 do
    if A.NodeHits[I].NodeIdx = LNodeA then
    begin
      System.SetLength(LA, System.Length(LA) + 1);
      LA[System.Length(LA) - 1] := A.NodeHits[I].Row;
    end;
  CheckTrue(System.Length(LA) >= 3, 'A box rows >= 3');
  for I := 1 to System.Length(LA) - 1 do
    CheckEqual(LA[I - 1] + 1, LA[I], 'A rows contiguous');
  { 序列图无盒 → 空 }
  A := TuiMermaidRender('sequenceDiagram'#10'  A->>B: hi');
  CheckTrue(A.OK, 'seq ok');
  CheckEqual(0, System.Length(A.NodeHits), 'seq no node hits');
end;

{ flowchart：方块/圆角/菱形 + 管道边标签 |是|（显示宽 1 列字符） }
procedure TestFlowchartShapes;
var
  A: TMermaidArt;
  LJoined: string;
  I: Integer;
begin
  A := TuiMermaidRender(
    'flowchart TD'#10 +
    '  A(开始评估) -->|是| B{需求明确?}'#10 +
    '  B -->|否| C[退回澄清]'#10 +
    '  B -->|是| D["实施 3 刀"]');
  CheckTrue(A.OK, 'flowchart ok');
  LJoined := '';
  for I := 0 to System.Length(A.Rows) - 1 do
    LJoined := LJoined + A.Rows[I] + #10;
  CheckTrue(Pos('╭', LJoined) > 0, 'round box present');
  CheckTrue(Pos('◇', LJoined) > 0, 'diamond present');
  CheckTrue(Pos('┌', LJoined) > 0, 'box present');
  CheckTrue(Pos('▼', LJoined) > 0, 'arrow present（TD 向下）');
  CheckTrue(Pos('是', LJoined) > 0, 'pipe label 是');
  CheckTrue(Pos('否', LJoined) > 0, 'pipe label 否');
  { 刀 27 顺带：dotted 箭头 `-.->` 真正渲染成点线（FindEdgeOp
    字符序修正 + IsDotted 渲染等效） }
  A := TuiMermaidRender('graph TD'#10'  X -.-> Y');
  CheckTrue(A.OK, 'dotted edge ok');
  LJoined := '';
  for I := 0 to System.Length(A.Rows) - 1 do
    LJoined := LJoined + A.Rows[I] + #10;
  CheckTrue(Pos('┆', LJoined) > 0, 'dotted vertical ┆（点线）');
end;

{ sequenceDiagram：参与者盒 + 消息 + note 框 }
procedure TestSequence;
var
  A: TMermaidArt;
  LJoined: string;
  I: Integer;
begin
  A := TuiMermaidRender(
    'sequenceDiagram'#10 +
    '  participant U as 用户'#10 +
    '  U->>M: 提交需求'#10 +
    '  M-->>U: 设计定案'#10 +
    '  Note over U,M: 一次一刀');
  CheckTrue(A.OK, 'sequence ok');
  LJoined := '';
  for I := 0 to System.Length(A.Rows) - 1 do
    LJoined := LJoined + A.Rows[I] + #10;
  CheckTrue(Pos('用户', LJoined) > 0, 'participant label 用户');
  CheckTrue(Pos('提交需求', LJoined) > 0, 'message text');
  CheckTrue(Pos('┌', LJoined) > 0, 'note box');
end;

{ stateDiagram：迁移 + 边标签 }
procedure TestState;
var
  A: TMermaidArt;
  LJoined: string;
  I: Integer;
begin
  A := TuiMermaidRender(
    'stateDiagram-v2'#10 +
    '  [*] --> 待办'#10 +
    '  待办 --> 实施中: 授权推进');
  CheckTrue(A.OK, 'state ok');
  LJoined := '';
  for I := 0 to System.Length(A.Rows) - 1 do
    LJoined := LJoined + A.Rows[I] + #10;
  CheckTrue(Pos('待办', LJoined) > 0, 'state node');
  CheckTrue(Pos('授权推进', LJoined) > 0, 'transition label');
end;

{ 非支持图型（gantt 等） → fallback（OK=False，行=源码+框） }
procedure TestFallbackOther;
var
  A: TMermaidArt;
begin
  A := TuiMermaidRender('gantt'#10'  title 排期'#10'  section 甲'#10'  任务 :a1, 2024-01-01, 1d');
  CheckTrue(not A.OK, 'gantt fallback');
  CheckTrue(System.Length(A.Rows) >= 2, 'fallback rows');
  if System.Length(A.Rows) > 0 then
    CheckEqual('┌', System.Copy(A.Rows[0], 1, 3), 'fallback box top-left');
end;

{ 超宽处理：标签超 24 列 → 截断保图；整图超 100 列 → TooWide 回落 }
procedure TestOversize;
var
  A: TMermaidArt;
  LSrc: string;
  I: Integer;
begin
  { 超长节点标签：按 24 列截断，布局仍成功（锚 grok fit_label） }
  A := TuiMermaidRender('graph TD'#10'  A[' +
    Dupe('超宽节点标签撑满画布宽度上限用于回退', 15) + ']');
  CheckTrue(A.OK, 'long label truncated → layout ok');
  CheckTrue(not A.TooWide, 'long label not too-wide');
  if System.Length(A.Rows) > 0 then
    CheckEqual('┌', System.Copy(A.Rows[0], 1, 3), 'long label box intact');
  { 超长边标签：布局不崩、非空 }
  A := TuiMermaidRender(
    'graph TD'#10 + '  A --> B'#10 +
    '  X --> Y: ' + Dupe('超长边标签用于触发宽度上限回退', 20));
  CheckTrue(A.OK, 'oversize edge layout ok');
  CheckTrue(System.Length(A.Rows) > 0, 'oversize edge non-empty');
  { 整图超 100 列（单行多节点）→ TooWide 源码框 }
  LSrc := 'graph TD';
  for I := 1 to 20 do
    LSrc := LSrc + #10 + '  N' + IntToStr(I);
  A := TuiMermaidRender(LSrc);
  CheckTrue(A.TooWide, 'wide layout → TooWide');
  CheckTrue(not A.OK, 'wide layout → fallback source box');
end;

{ 空源 / 无节点 }
procedure TestEmpty;
var
  A: TMermaidArt;
begin
  A := TuiMermaidRender('');
  CheckTrue(not A.OK, 'empty not ok');
  A := TuiMermaidRender('graph TD');
  CheckTrue(not A.OK, 'empty graph not ok');
  A := TuiMermaidRender('sequenceDiagram');
  CheckTrue(not A.OK, 'empty sequence not ok');
end;

{ 中文标签：盒宽按显示列（多字节不破行）；内容行不超盒宽 }
procedure TestChineseWidth;
var
  A: TMermaidArt;
  LTop, LBody: string;
begin
  A := TuiMermaidRender('graph TD'#10'  A[开始评估] --> B[完毕]');
  CheckTrue(A.OK, 'chinese ok');
  if System.Length(A.Rows) >= 2 then
  begin
    LTop := A.Rows[0];
    LBody := A.Rows[1];
    { 顶行/内容行显示列一致（内容不撑破盒）；内容行起止为侧边框 }
    CheckTrue(StringDisplayWidth(LTop) > 0, 'top line non-empty');
    CheckEqual(Integer(StringDisplayWidth(LTop)),
      Integer(StringDisplayWidth(LBody)),
      'top vs body display-width consistent');
    CheckEqual('│', System.Copy(LBody, 1, 3), 'body starts with side');
    CheckEqual('│', System.Copy(LBody,
      System.Length(LBody) - 2, 3), 'body ends with side');
  end;
end;

{ 刀 25 — classDiagram：区格盒（标题/attrs/methods）+ 注解 + 继承/
  组合/聚合头 glyph + 泛型 + 基数 }
procedure TestClassDesign;
var
  A: TMermaidArt;
  LJoined: string;
  I: Integer;
begin
  A := TuiMermaidRender(
    'classDiagram'#10 +
    '  class Animal {'#10 +
    '    +int age'#10 +
    '    +isMammal()'#10 +
    '  }'#10 +
    '  Animal <<abstract>>'#10 +
    '  Animal <|-- Duck'#10 +
    '  Car *-- Wheel'#10 +
    '  Team o-- Member'#10 +
    '  Box~T~ <|-- Box2');
  CheckTrue(A.OK, 'class ok');
  LJoined := '';
  for I := 0 to System.Length(A.Rows) - 1 do
    LJoined := LJoined + A.Rows[I] + #10;
  CheckTrue(Pos('«abstract»', LJoined) > 0, 'annotation in title');
  CheckTrue(Pos('+int age', LJoined) > 0, 'attribute chamber line');
  CheckTrue(Pos('+isMammal()', LJoined) > 0, 'method chamber line');
  CheckTrue(Pos('├', LJoined) > 0, 'chamber divider');
  CheckTrue(Pos('◁', LJoined) > 0, 'inheritance tail triangle');
  CheckTrue(Pos('◆', LJoined) > 0, 'composition diamond fill');
  CheckTrue(Pos('◇', LJoined) > 0, 'aggregation diamond open');
  CheckTrue(Pos('Box<T>', LJoined) > 0, 'generic ~T~ → <T>');
end;

{ 刀 25 — erDiagram：实体别名 + 卡度标签 + 关系名 + dotted }
procedure TestErDesign;
var
  A: TMermaidArt;
  LJoined: string;
  I: Integer;
begin
  A := TuiMermaidRender(
    'erDiagram'#10 +
    '  CUSTOMER["客户"] ||--o{ ORDER["订单"] : places'#10 +
    '  ORDER }|..|{ PAYMENT : pays'#10 +
    '  AUDIT }|..|{ PAYMENT : logs');
  CheckTrue(A.OK, 'er ok');
  LJoined := '';
  for I := 0 to System.Length(A.Rows) - 1 do
    LJoined := LJoined + A.Rows[I] + #10;
  CheckTrue(Pos('客户', LJoined) > 0, 'entity alias 客户');
  CheckTrue(Pos('订单', LJoined) > 0, 'entity alias 订单');
  CheckTrue(Pos('places', LJoined) > 0, 'relation label');
  CheckTrue(Pos('1..*', LJoined) > 0, 'cardinality one-or-more');
  CheckTrue(Pos('0..*', LJoined) > 0, 'cardinality zero-or-more');
  CheckTrue(Pos('┄', LJoined) > 0, 'dotted relation (..)');
  CheckTrue(Pos('┆', LJoined) > 0, 'dotted vertical (..)');
end;

{ 刀 25 — erDiagram 裸实体块式：CUSTOMER 左花括 属性 标题+属性区格盒 }
procedure TestErBlock;
var
  A: TMermaidArt;
  LJoined: string;
  I: Integer;
begin
  A := TuiMermaidRender(
    'erDiagram'#10 +
    '  CUSTOMER["客户"] {'#10 +
    '    string name'#10 +
    '    int age'#10 +
    '  }'#10 +
    '  ORDER["订单"] {'#10 +
    '    int id'#10 +
    '  }'#10 +
    '  CUSTOMER ||--o{ ORDER : places');
  CheckTrue(A.OK, 'er block ok');
  LJoined := '';
  for I := 0 to System.Length(A.Rows) - 1 do
    LJoined := LJoined + A.Rows[I] + #10;
  CheckTrue(Pos('客户', LJoined) > 0, 'block alias title 客户');
  CheckTrue(Pos('订单', LJoined) > 0, 'block alias title 订单');
  CheckTrue(Pos('string name', LJoined) > 0, 'block attribute 1');
  CheckTrue(Pos('int age', LJoined) > 0, 'block attribute 2');
  CheckTrue(Pos('├', LJoined) > 0, 'chamber separator');
end;

{ 刀 25 — subgraph：组标题行 + 组盒 + 跨组边箭头仍连通 }
procedure TestSubgraph;
var
  A: TMermaidArt;
  LJoined: string;
  I: Integer;
begin
  A := TuiMermaidRender(
    'graph TD'#10 +
    '  subgraph 处理'#10 +
    '    A[输入] --> B[校验]'#10 +
    '  end'#10 +
    '  subgraph 通知'#10 +
    '    C[发信]'#10 +
    '  end'#10 +
    '  B --> C');
  CheckTrue(A.OK, 'subgraph ok');
  LJoined := '';
  for I := 0 to System.Length(A.Rows) - 1 do
    LJoined := LJoined + A.Rows[I] + #10;
  CheckTrue(Pos('处理', LJoined) > 0, 'group title 1');
  CheckTrue(Pos('通知', LJoined) > 0, 'group title 2');
  CheckTrue(Pos('┌', LJoined) > 0, 'group box corner');
  CheckTrue(Pos('▼', LJoined) > 0, 'cross-group arrow (TD ▼)');
  CheckTrue(Pos('校验', LJoined) > 0, 'inner node');
end;

{ 刀 26 — direction：LR/RL 水平、BT 垂直反转语义 }
procedure TestDirection;
var
  A: TMermaidArt;
  LJoined: string;
  I: Integer;
begin
  A := TuiMermaidRender('graph LR'#10'  A --> B');
  CheckTrue(A.OK, 'lr ok');
  if System.Length(A.Rows) > 0 then
    CheckTrue(Integer(StringDisplayWidth(A.Rows[0])) >= 13,
      'lr 首行两盒同行（≥13 列 = 两最小盒 5+5 + 列距 3）');
  LJoined := '';
  for I := 0 to System.Length(A.Rows) - 1 do
    LJoined := LJoined + A.Rows[I] + #10;
  CheckTrue(Pos('▶', LJoined) > 0, 'lr arrow direction ▶');
  A := TuiMermaidRender('flowchart RL'#10'  X --> Y');
  CheckTrue(A.OK, 'rl ok');
  if System.Length(A.Rows) > 0 then
    CheckTrue(Integer(StringDisplayWidth(A.Rows[0])) >= 13,
      'rl 首行两盒同行（≥13 列 = 两最小盒 5+5 + 列距 3）');
  LJoined := '';
  for I := 0 to System.Length(A.Rows) - 1 do
    LJoined := LJoined + A.Rows[I] + #10;
  CheckTrue(Pos('Y', LJoined) > 0, 'rl Y 存在');
  CheckTrue((Pos('X', LJoined) > 0) and
    (Pos('X', LJoined) > Pos('Y', LJoined)),
    'rl X 在右（rank0 最右）');
  A := TuiMermaidRender('graph BT'#10'  A --> B');
  CheckTrue(A.OK, 'bt ok');
  LJoined := '';
  for I := 0 to System.Length(A.Rows) - 1 do
    LJoined := LJoined + A.Rows[I] + #10;
  CheckTrue(Pos('B', LJoined) > 0, 'bt B 存在');
  CheckTrue(System.Length(A.Rows) > 0,
    'bt 非空');
  if System.Length(A.Rows) > 1 then
    CheckTrue(Pos('B', A.Rows[1]) > 0, 'bt B 在顶盒（rank1 顶）');
  if System.Length(A.Rows) > 2 then
    CheckTrue(Pos('A', A.Rows[System.Length(A.Rows) - 2]) > 0,
      'bt A 在底盒（rank0 底）');
  CheckTrue(Pos('▲', LJoined) > 0, 'bt arrow ▲（向上）');
end;

{ 刀 26 — 环反向边：A->B->A 的收尾边绕行母线不丢 }
procedure TestBackEdge;
var
  A: TMermaidArt;
  LJoined: string;
  I: Integer;
begin
  A := TuiMermaidRender('graph TD'#10'  A --> B'#10'  B --> A');
  CheckTrue(A.OK, 'td cycle ok');
  LJoined := '';
  for I := 0 to System.Length(A.Rows) - 1 do
    LJoined := LJoined + A.Rows[I] + #10;
  CheckTrue(Pos('A', LJoined) > 0, 'cycle A');
  CheckTrue(Pos('B', LJoined) > 0, 'cycle B');
  CheckTrue(Pos('◀', LJoined) > 0, 'td back-arrow ◀（右母线进入）');
  A := TuiMermaidRender('graph LR'#10'  A --> B'#10'  B --> A');
  CheckTrue(A.OK, 'lr cycle ok');
  LJoined := '';
  for I := 0 to System.Length(A.Rows) - 1 do
    LJoined := LJoined + A.Rows[I] + #10;
  CheckTrue(Pos('A', LJoined) > 0, 'lcycle A');
  CheckTrue(Pos('B', LJoined) > 0, 'lcycle B');
  CheckTrue(Pos('▲', LJoined) > 0, 'lr back-arrow ▲（底母线进入）');
end;

{ 刀 27 — 自环边：A-->A 盒外绕行（TD/LR/RL 盒下环 / BT 盒上环）不画穿盒 }
procedure TestSelfLoop;
var
  A: TMermaidArt;
  LJoined: string;
  I: Integer;
begin
  A := TuiMermaidRender('graph TD'#10'  A --> A');
  CheckTrue(A.OK, 'td self-loop ok');
  LJoined := '';
  for I := 0 to System.Length(A.Rows) - 1 do
    LJoined := LJoined + A.Rows[I] + #10;
  CheckTrue(Pos('╰', LJoined) > 0, 'td loop corner1 ╰');
  CheckTrue(Pos('╯', LJoined) > 0, 'td loop corner2 ╯');
  CheckTrue(Pos('▲', LJoined) > 0, 'td loop head ▲（指回盒底）');
  CheckTrue(Pos('┬', LJoined) > 0, 'td exit junction ┬（底框接出）');
  A := TuiMermaidRender('graph TD'#10'  A -->|again| A');
  CheckTrue(A.OK, 'td self-loop label ok');
  LJoined := '';
  for I := 0 to System.Length(A.Rows) - 1 do
    LJoined := LJoined + A.Rows[I] + #10;
  CheckTrue(Pos('again', LJoined) > 0, 'td self-loop label again');
  A := TuiMermaidRender('graph TD'#10'  A --> A'#10'  A --> B');
  CheckTrue(A.OK, 'td self-loop + forward ok');
  LJoined := '';
  for I := 0 to System.Length(A.Rows) - 1 do
    LJoined := LJoined + A.Rows[I] + #10;
  CheckTrue(Pos('▲', LJoined) > 0, 'td loop head ▲');
  CheckTrue(Pos('▼', LJoined) > 0, 'td forward head ▼');
  CheckTrue(Pos('B', LJoined) > 0, 'td B box');
  { 共存：正向边不覆盖自环角标（左对齐布局下 XS<>XD 的 Z 形边
    中段连接点本就会出 ┼——既有行为，不在此断言） }
  CheckTrue(Pos('╰', LJoined) > 0, 'td loop corner survives forward edge');
  CheckTrue(Pos('╯', LJoined) > 0, 'td loop corner2 survives forward edge');
  A := TuiMermaidRender('flowchart LR'#10'  A --> A'#10'  A --> B');
  CheckTrue(A.OK, 'lr self-loop ok');
  LJoined := '';
  for I := 0 to System.Length(A.Rows) - 1 do
    LJoined := LJoined + A.Rows[I] + #10;
  { 刀 51 侧化：LR 环从盒下环改为右侧环 }
  CheckTrue(Pos('├─╮', LJoined) > 0, 'lr loop side exit ├─╮');
  CheckTrue(Pos('◀', LJoined) > 0, 'lr loop head ◀（指回盒右缘）');
  CheckTrue(Pos('▶', LJoined) > 0, 'lr forward head ▶');
  A := TuiMermaidRender('flowchart BT'#10'  A --> A'#10'  A --> B');
  CheckTrue(A.OK, 'bt self-loop ok');
  LJoined := '';
  for I := 0 to System.Length(A.Rows) - 1 do
    LJoined := LJoined + A.Rows[I] + #10;
  CheckTrue(Pos('▼', LJoined) > 0, 'bt loop head ▼（盒上环指回盒顶）');
  CheckTrue((Pos('╭', LJoined) > 0) or (Pos('╮', LJoined) > 0),
    'bt loop corners ╭/╮');
  { dotted 自环：`-.->` 渲染 ╎/╌ 点线环（mlDashed ≡ mlDotted 渲染等效） }
  A := TuiMermaidRender('graph TD'#10'  A -.-> A');
  CheckTrue(A.OK, 'td dotted self-loop ok');
  LJoined := '';
  for I := 0 to System.Length(A.Rows) - 1 do
    LJoined := LJoined + A.Rows[I] + #10;
  CheckTrue(Pos('╎', LJoined) > 0, 'td dotted loop vertical ╎');
end;

{ 刀 29 — subgraph 内自环节点：盒外绕行区让位组框（TD/LR/RL 盒下、
  BT 盒上）——绕行区 ╰╯/╭╮ 行完整落组框内，不穿组框底/顶线 }
procedure TestSelfLoopInGroup;
var
  A: TMermaidArt;
  LJoined: string;
  I: Integer;
  LLoopRow, LBoxRow: Integer;
begin
  { TD：盒下环 ╰╯▲ 行在组框底线上方（底行后移让位） }
  A := TuiMermaidRender(
    'graph TD'#10 +
    '  subgraph g'#10 +
    '    A --> A'#10 +
    '  end');
  CheckTrue(A.OK, 'td self-loop in group ok');
  LJoined := '';
  for I := 0 to System.Length(A.Rows) - 1 do
    LJoined := LJoined + A.Rows[I] + #10;
  CheckTrue(Pos('╰', LJoined) > 0, 'td group loop corner ╰');
  CheckTrue(Pos('╯', LJoined) > 0, 'td group loop corner ╯');
  CheckTrue(Pos('▲', LJoined) > 0, 'td group loop head ▲');
  LLoopRow := -1;
  LBoxRow := -1;
  for I := 0 to System.Length(A.Rows) - 1 do
  begin
    if Pos('╰', A.Rows[I]) > 0 then
      LLoopRow := I;
    if Pos('└', A.Rows[I]) > 0 then
      LBoxRow := I;
  end;
  CheckTrue((LLoopRow >= 0) and (LBoxRow >= 0), 'td group loop/box rows found');
  if (LLoopRow >= 0) and (LBoxRow >= 0) then
    CheckTrue(LLoopRow < LBoxRow,
      'td group loop row above box bottom (no ╰ on bottom line)');
  { LR：盒下环同 TD（绕行区在盒下 → 组框下移让位） }
  A := TuiMermaidRender(
    'flowchart LR'#10 +
    '  subgraph g'#10 +
    '    A --> A'#10 +
    '  end');
  CheckTrue(A.OK, 'lr self-loop in group ok');
  LJoined := '';
  for I := 0 to System.Length(A.Rows) - 1 do
    LJoined := LJoined + A.Rows[I] + #10;
  { 刀 51 侧化：组内 LR 环同样在侧 }
  CheckTrue(Pos('├─╮', LJoined) > 0, 'lr group loop side exit ├─╮');
  CheckTrue(Pos('◀', LJoined) > 0, 'lr group loop head ◀');
  { BT：盒上环 ╭╮▼ 行在组框顶线下（顶行上移让位） }
  A := TuiMermaidRender(
    'flowchart BT'#10 +
    '  subgraph g'#10 +
    '    A --> A'#10 +
    '  end');
  CheckTrue(A.OK, 'bt self-loop in group ok');
  LJoined := '';
  for I := 0 to System.Length(A.Rows) - 1 do
    LJoined := LJoined + A.Rows[I] + #10;
  CheckTrue(Pos('╭', LJoined) > 0, 'bt group loop corner ╭');
  CheckTrue(Pos('▼', LJoined) > 0, 'bt group loop head ▼');
  LLoopRow := -1;
  LBoxRow := -1;
  for I := 0 to System.Length(A.Rows) - 1 do
  begin
    if (LBoxRow < 0) and (Pos('┌', A.Rows[I]) > 0) then
      LBoxRow := I;   { 第一个 ┌ = 组框顶行（节点盒顶也有 ┌） }
    if Pos('╭', A.Rows[I]) > 0 then
      LLoopRow := I;
  end;
  CheckTrue((LLoopRow >= 0) and (LBoxRow >= 0), 'bt group loop/box rows found');
  if (LLoopRow >= 0) and (LBoxRow >= 0) then
    CheckTrue(LLoopRow > LBoxRow,
      'bt group loop row below box top (no ╭ on top line)');
end;

{ 刀 51 — LR/RL 自环在侧化（mermaid JS 语义；原统一盒下环 = grok 同款）：
  LR 右侧环（├─╮ / ╯ ◀ 指回盒右缘）、RL 左侧环（╭─┤ / ╰ ▶）。
  盒增高至 5 保证双端点行（Y+1 出 / Y+3 回）；直线段实线走掩码
  （与跨过的正向边合并 ┼）；标签盒下首行左对齐。 }
procedure TestSelfLoopSide;
var
  A: TMermaidArt;
  LJoined: string;
  I: Integer;
  LTop: Integer;
  LBottom: Integer;
begin
  { LR：右侧环——├ 右框线接出、─╮ 外伸、╯ 回折、◀ 头指回盒缘；
    旧盒下环头 ▲ 必须消失 }
  A := TuiMermaidRender('flowchart LR'#10'  A --> A');
  CheckTrue(A.OK, 'lr side self-loop ok');
  LJoined := '';
  for I := 0 to System.Length(A.Rows) - 1 do
    LJoined := LJoined + A.Rows[I] + #10;
  CheckTrue(Pos('├─╮', LJoined) > 0, 'lr side exit ├─╮');
  CheckTrue(Pos('╯', LJoined) > 0, 'lr side return corner ╯');
  CheckTrue(Pos('◀', LJoined) > 0, 'lr side head ◀（指回盒右缘）');
  CheckTrue(Pos('▲', LJoined) = 0, 'lr side no below-loop head ▲');
  { 盒增高：端点行距 2（Y+1 出 / Y+3 回） }
    LTop := -1;
    LBottom := -1;
    for I := 0 to System.Length(A.Rows) - 1 do
    begin
      if (LTop < 0) and (Pos('├─╮', A.Rows[I]) > 0) then
        LTop := I;
      if Pos('◀', A.Rows[I]) > 0 then
        LBottom := I;
    end;
    CheckTrue((LTop >= 0) and (LBottom >= 0), 'lr side stub/head rows found');
    if (LTop >= 0) and (LBottom >= 0) then
      CheckTrue(LBottom - LTop = 2, 'lr side endpoints two rows apart');
  { RL：左侧环镜像——╭─┤ 出、╰▶ 回指盒左缘（角标与头相邻无横线） }
  A := TuiMermaidRender('flowchart RL'#10'  A --> A');
  CheckTrue(A.OK, 'rl side self-loop ok');
  LJoined := '';
  for I := 0 to System.Length(A.Rows) - 1 do
    LJoined := LJoined + A.Rows[I] + #10;
  CheckTrue(Pos('╭─┤', LJoined) > 0, 'rl side exit ╭─┤');
  CheckTrue(Pos('╰▶', LJoined) > 0, 'rl side return ╰▶');
  CheckTrue(Pos('◀', LJoined) = 0, 'rl side no lr head ◀');
  { LR 共存：自环 + 正向边——外伸竖线与正向横线交叉合并 ┼（掩码注册） }
  A := TuiMermaidRender('flowchart LR'#10'  A --> A'#10'  A --> B');
  CheckTrue(A.OK, 'lr side coexist ok');
  LJoined := '';
  for I := 0 to System.Length(A.Rows) - 1 do
    LJoined := LJoined + A.Rows[I] + #10;
  CheckTrue(Pos('┼', LJoined) > 0, 'lr side crossing merged ┼');
  CheckTrue(Pos('B', LJoined) > 0, 'lr side B box present');
  CheckTrue(Pos('▶', LJoined) > 0, 'lr side forward head survives');
  { dotted 侧环：╎ ⌇? —— 点线字面 ╎/╌ }
  A := TuiMermaidRender('flowchart LR'#10'  A -.-> A');
  CheckTrue(A.OK, 'lr dotted side self-loop ok');
  LJoined := '';
  for I := 0 to System.Length(A.Rows) - 1 do
    LJoined := LJoined + A.Rows[I] + #10;
  CheckTrue(Pos('╎', LJoined) > 0, 'lr dotted side vertical ╎');
  CheckTrue(Pos('╌', LJoined) > 0, 'lr dotted side horizontal ╌');
  { 标签：盒下首行左对齐 }
  A := TuiMermaidRender('flowchart LR'#10'  A -->|again| A');
  CheckTrue(A.OK, 'lr side label ok');
  LJoined := '';
  for I := 0 to System.Length(A.Rows) - 1 do
    LJoined := LJoined + A.Rows[I] + #10;
  CheckTrue(Pos('again', LJoined) > 0, 'lr side label again visible');
  { RL 负列安全垫：rank0 最右但单节点 X=0，左伸需整体右移——
    否则 ╭ 落负列被裁剪丢失 }
  A := TuiMermaidRender(
    'flowchart RL'#10'  A --> A'#10'  A --> B');
  CheckTrue(A.OK, 'rl side coexist ok');
  LJoined := '';
  for I := 0 to System.Length(A.Rows) - 1 do
    LJoined := LJoined + A.Rows[I] + #10;
  CheckTrue(Pos('╭─┤', LJoined) > 0, 'rl side loop not clipped at col 0');
end;

{ 刀 52 — 组内带标签自环标签让位：TD/BT 盒右标签不骑组框右线、
  LR/RL 盒下标签不骑组框底线（修复前 CvSet 文本覆写框线字符：
  TD `│▲ │again` 右线断口 = 标签宽 / LR `└again──┘`） }
procedure TestSelfLoopLabelGroup;
var
  A: TMermaidArt;
  LJoined: string;
  I: Integer;
  LCornerCol, LLabRow: Integer;

  function RowWidth(const S: string): Integer;
  var
    T: string;
  begin
    T := S;
    while (System.Length(T) > 0) and (T[System.Length(T)] = ' ') do
      SetLength(T, System.Length(T) - 1);
    Result := Integer(StringDisplayWidth(T));
  end;

  function DisplayCharAt(const S: string; ACol: Integer): string;
  { 显示列 ACol（0-based）处的 UTF-8 字符；越界返回 ''。
    Pos 的字节偏移不可跨行换算显示列（盒绘 3 字节 / ASCII 1 字节混排），
    组框几何断言必须按显示列取字符 }
  var
    K, LW, B: Integer;
  begin
    Result := '';
    LW := 0;
    K := 1;
    while K <= System.Length(S) do
    begin
      B := Ord(S[K]);
      if (B and $C0) <> $80 then
      begin
        if LW = ACol then
        begin
          Result := S[K];
          Inc(K);
          while (K <= System.Length(S)) and
                ((Ord(S[K]) and $C0) = $80) do
          begin
            Result := Result + S[K];
            Inc(K);
          end;
          Exit;
        end;
        Inc(LW);
      end;
      Inc(K);
    end;
  end;

  function TopRightCornerCol: Integer;
  begin
    if System.Length(A.Rows) > 0 then
      Result := RowWidth(A.Rows[0]) - 1
    else
      Result := -1;
  end;

begin
  { TD：盒右标签 → 组框右线在标签行仍为 '│' 且位于标签尾列之外 }
  A := TuiMermaidRender(
    'graph TD'#10 +
    '  subgraph g'#10 +
    '    A -->|again| A'#10 +
    '  end');
  CheckTrue(A.OK, 'td label group ok');
  LCornerCol := TopRightCornerCol;
  CheckTrue(LCornerCol > 0, 'td group top-right corner found');
  LLabRow := -1;
  for I := 0 to System.Length(A.Rows) - 1 do
    if Pos('again', A.Rows[I]) > 0 then
    begin
      LLabRow := I;
      Break;
    end;
  CheckTrue(LLabRow >= 0, 'td label again visible');
  if (LCornerCol > 0) and (LLabRow >= 0) then
  begin
    CheckTrue(DisplayCharAt(A.Rows[LLabRow], LCornerCol) = '│',
      'td group right edge intact at label row');
    CheckTrue(RowWidth(A.Rows[LLabRow]) = LCornerCol + 1,
      'td label row ends at group edge');
  end;
  { BT 同构（盒上环标签同盒右） }
  A := TuiMermaidRender(
    'flowchart BT'#10 +
    '  subgraph g'#10 +
    '    A -->|again| A'#10 +
    '  end');
  CheckTrue(A.OK, 'bt label group ok');
  LCornerCol := TopRightCornerCol;
  CheckTrue(LCornerCol > 0, 'bt group top-right corner found');
  LLabRow := -1;
  for I := 0 to System.Length(A.Rows) - 1 do
    if Pos('again', A.Rows[I]) > 0 then
    begin
      LLabRow := I;
      Break;
    end;
  CheckTrue(LLabRow >= 0, 'bt label again visible');
  if (LCornerCol > 0) and (LLabRow >= 0) then
    CheckTrue(DisplayCharAt(A.Rows[LLabRow], LCornerCol) = '│',
      'bt group right edge intact at label row');
  { LR：盒下标签 → 底线完整（修复前 `└again──┘` 覆写） }
  A := TuiMermaidRender(
    'flowchart LR'#10 +
    '  subgraph g'#10 +
    '    A -->|again| A'#10 +
    '  end');
  CheckTrue(A.OK, 'lr label group ok');
  LJoined := '';
  for I := 0 to System.Length(A.Rows) - 1 do
    LJoined := LJoined + A.Rows[I] + #10;
  CheckTrue(Pos('again', LJoined) > 0, 'lr label again visible');
  CheckTrue(Pos('└again', LJoined) = 0, 'lr bottom edge not overwritten');
  CheckTrue(Pos('─again', LJoined) = 0, 'lr no frame dash before label');
  { 尾行 = 组框底线（有组时不得盲补画布行——根组重定基线后
    盲补退化为尾空行） }
  CheckTrue((System.Length(A.Rows) > 0) and
    (Pos('└', A.Rows[System.Length(A.Rows) - 1]) > 0),
    'lr last row is group bottom edge (no blind pad row)');
  { RL 镜像 }
  A := TuiMermaidRender(
    'flowchart RL'#10 +
    '  subgraph g'#10 +
    '    A -->|again| A'#10 +
    '  end');
  CheckTrue(A.OK, 'rl label group ok');
  LJoined := '';
  for I := 0 to System.Length(A.Rows) - 1 do
    LJoined := LJoined + A.Rows[I] + #10;
  CheckTrue(Pos('again', LJoined) > 0, 'rl label again visible');
  CheckTrue(Pos('└again', LJoined) = 0, 'rl bottom edge not overwritten');
end;

{ 刀 28 — 反向边多母线分层：同 span 反向边分不同母线（TD 异列 /
  LR 异行，锚 grok assign_tracks 区间染色）；同目标/同源双反向边
  共干线（1 条母线，标签同位撞掉）。≥2 字符标签相邻母线同位重叠
  挂账已由刀 31 修复（层间距 = 标签宽+1，见 TestBackEdgeLabelSpacing）。 }
procedure TestMultiBackEdge;
var
  A: TMermaidArt;
  LJoined: string;
  I: Integer;
begin
  { TD 两环（A、C 同 rank2 底行 → 反向边 A→B、C→D 同 span → 2 条母线）：
    标签 '1'/'2' 右贴各自母线列 → 异列可见 }
  A := TuiMermaidRender(
    'graph TD'#10 +
    '  A -->|1| B'#10 + '  B --> A'#10 +
    '  C -->|2| D'#10 + '  D --> C');
  CheckTrue(A.OK, 'td two-cycle ok');
  LJoined := '';
  for I := 0 to System.Length(A.Rows) - 1 do
    LJoined := LJoined + A.Rows[I] + #10;
  CheckTrue(Pos('1', LJoined) > 0, 'td back label 1');
  CheckTrue(Pos('2', LJoined) > 0, 'td back label 2');
  CheckTrue(Pos('1', LJoined) <> Pos('2', LJoined),
    'td two lanes: 1/2 右贴各自母线列（异列）');
  { LR 两环：母线行分层 → 标签落各自母线行（异行） }
  A := TuiMermaidRender(
    'graph LR'#10 +
    '  A -->|1| B'#10 + '  B --> A'#10 +
    '  C -->|2| D'#10 + '  D --> C');
  CheckTrue(A.OK, 'lr two-cycle ok');
  LJoined := '';
  for I := 0 to System.Length(A.Rows) - 1 do
    LJoined := LJoined + A.Rows[I] + #10;
  CheckTrue(Pos('1', LJoined) > 0, 'lr back label 1');
  CheckTrue(Pos('2', LJoined) > 0, 'lr back label 2');
  CheckTrue(Pos('1', LJoined) <> Pos('2', LJoined),
    'lr two lanes: 1/2 落各自母线行（异行）');
  { 同源（都从 A 出）：兼容共干线 → 1 条母线 → 同位标签按 E 序错行/
    错列（刀 32，锚 grok lane_shared_label）→ 1/2 都保留且异位 }
  A := TuiMermaidRender(
    'graph TD'#10 +
    '  A -->|1| B'#10 + '  B --> A'#10 +
    '  A -->|2| C'#10 + '  C --> A');
  CheckTrue(A.OK, 'td same-source ok');
  LJoined := '';
  for I := 0 to System.Length(A.Rows) - 1 do
    LJoined := LJoined + A.Rows[I] + #10;
  CheckTrue(Pos('2', LJoined) > 0, 'same-source: 2 保留');
  CheckTrue(Pos('1', LJoined) > 0, 'same-source: 1 错位保留（刀 32）');
  CheckTrue(Pos('1', LJoined) <> Pos('2', LJoined),
    'same-source: 1/2 异位（同位错行）');
  { 三环：3 条母线列（右端 ┘│││ 签名） }
  A := TuiMermaidRender(
    'graph TD'#10 +
    '  A --> B'#10 + '  B --> A'#10 +
    '  C --> D'#10 + '  D --> C'#10 +
    '  E --> F'#10 + '  F --> E');
  CheckTrue(A.OK, 'td three-cycle ok');
  LJoined := '';
  for I := 0 to System.Length(A.Rows) - 1 do
    LJoined := LJoined + A.Rows[I] + #10;
  CheckTrue(Pos('┘│││', LJoined) > 0,
    'td three lanes: 3 条母线列并存');
end;

{ 刀 31 — 多母线标签碰撞修复：层间距 = max(1, 层内最大标签显示宽+1)，
  母线列（TD/BT 右缘）/行（LR/RL 底缘）按槽位累计偏移错开 →
  相邻母线同位 ≥2 字符标签不重叠（修复前右贴列同位覆盖）；
  无标签层间距 1 = 原相邻行为零回归。 }
function FindLabel(const A: TMermaidArt; const S: string;
  out LRow, LCol: Integer): Boolean;
var
  I: Integer;
begin
  Result := False;
  LRow := -1;
  LCol := -1;
  for I := 0 to System.Length(A.Rows) - 1 do
  begin
    LCol := Pos(S, A.Rows[I]);
    if LCol > 0 then
    begin
      LRow := I;
      Result := True;
      Exit;
    end;
  end;
end;

{ 两标签区间不相交：异行（LR/RL 母线分行）或同行列区间隔开
  （TD/BT 母线列距 = 宽+1）；LCol = Pos 1-based 字节位 }
function LabelsDisjoint(L1Row, L1Col, L1W, L2Row, L2Col, L2W: Integer): Boolean;
begin
  if L1Row <> L2Row then
    Result := True
  else
    Result := (L1Col + L1W <= L2Col) or (L2Col + L2W <= L1Col);
end;

{ K59：字节位（Pos 1-based）→ 显示列（1-based）。画布每字符占 1 格
  （盒绘/ASCII 同宽），UTF-8 续字节（$80..$BF）不计格 }
function CellOfByte(const ARow: string; AByte: Integer): Integer;
var
  I, LC: Integer;
begin
  LC := 0;
  for I := 1 to AByte - 1 do
    if (System.Ord(ARow[I]) and $C0) <> $80 then
      Inc(LC);
  Result := LC + 1;
end;

{ K59：显示列 → 字节位（无该列 → 0） }
function ByteOfCell(const ARow: string; ACell: Integer): Integer;
var
  I, LC: Integer;
begin
  Result := 0;
  LC := 1;
  for I := 1 to System.Length(ARow) do
    if (System.Ord(ARow[I]) and $C0) <> $80 then
    begin
      if LC = ACell then
      begin
        Result := I;
        Exit;
      end;
      Inc(LC);
    end;
end;

function CellCharIs(const ARow: string; ACell: Integer; const ACh: string): Boolean;
var
  LB: Integer;
begin
  LB := ByteOfCell(ARow, ACell);
  Result := (LB > 0) and (System.Copy(ARow, LB, System.Length(ACh)) = ACh);
end;

{ K59：按标题定位组框——标题行 = 框顶行（标题嵌在顶框线），其上最后
  一个 '┌'/后第一个 '┐' = 左右角；底行 = 向下首个左角格位为 '└' 的行。
  返回框行列闭区间 }
function FindFrameByTitle(const A: TMermaidArt; const ATitle: string;
  out ATop, ABottom, ALeftCell, ARightCell: Integer): Boolean;
var
  LRow, LByte, J, LLB, LRB: Integer;
  LLine: string;
const
  kTL = #$E2#$94#$8C;   { ┌ }
  kTR = #$E2#$94#$90;   { ┐ }
  kBL = #$E2#$94#$94;   { └ }
begin
  Result := False;
  ABottom := -1;
  if not FindLabel(A, ATitle, LRow, LByte) then
    Exit;
  LLine := A.Rows[LRow];
  LLB := 0;
  for J := 1 to LByte - 1 do
    if System.Copy(LLine, J, 3) = kTL then
      LLB := J;
  LRB := 0;
  for J := LByte + System.Length(ATitle) to System.Length(LLine) - 2 do
    if System.Copy(LLine, J, 3) = kTR then
    begin
      LRB := J;
      Break;
    end;
  if (LLB <= 0) or (LRB <= 0) then
    Exit;
  ATop := LRow;
  ALeftCell := CellOfByte(LLine, LLB);
  ARightCell := CellOfByte(LLine, LRB);
  for J := LRow + 1 to System.Length(A.Rows) - 1 do
    if CellCharIs(A.Rows[J], ALeftCell, kBL) then
    begin
      ABottom := J;
      Break;
    end;
  Result := ABottom > ATop;
end;

{ K59：聚类重叠消解——外层直连节点不得几何落入内层组包围盒。
  全局 rank + 收缩盒布局下，不同组成员同 rank 交错（或组因下游成员
  变宽）时外来节点盒被画进组框（视觉误归属）；grok 以递归 build_scope
  整簇定位规避，code888 布局后组子树刚体平移消解。两形态各一用例 }
procedure TestClusterOverlap;
var
  A: TMermaidArt;
  LDRow, LDByte, LDCell: Integer;
  LTop, LBot, LLc, LRc: Integer;
  LInside: Boolean;

  procedure CheckNotInside(const ACase: string);
  begin
    CheckTrue(FindFrameByTitle(A, 'inner', LTop, LBot, LLc, LRc),
      ACase + ': inner frame found');
    CheckTrue(FindLabel(A, 'D', LDRow, LDByte) or
              FindLabel(A, 'E', LDRow, LDByte),
      ACase + ': foreign node found');
    LDCell := CellOfByte(A.Rows[LDRow], LDByte);
    LInside := (LDRow > LTop) and (LDRow < LBot) and
      (LDCell > LLc) and (LDCell < LRc);
    CheckFalse(LInside, ACase + ': foreign node not inside inner frame');
  end;

begin
  { 用例 1：barycenter 夹逼（A←L、D←L&R、C←R）使 outer 成员 D 与
    inner 成员 A、C 同 rank 交错相邻 }
  A := TuiMermaidRender(
    'flowchart TD'#10 +
    '  subgraph outer'#10 +
    '    D'#10 +
    '    subgraph inner'#10 +
    '      A'#10 +
    '      C'#10 +
    '    end'#10 +
    '  end'#10 +
    '  L --> A'#10 +
    '  L --> D'#10 +
    '  R --> D'#10 +
    '  R --> C');
  CheckTrue(A.OK, 'k59 case1 ok');
  CheckNotInside('k59 case1');

  { 用例 2：inner 因下游双分支变宽（B/C 在下一 rank 右展列跨度），
    同 rank 紧邻的外组节点 E 被框吞（跨 rank 列跨度侵占形态） }
  A := TuiMermaidRender(
    'flowchart TD'#10 +
    '  subgraph outer'#10 +
    '    E'#10 +
    '    subgraph inner'#10 +
    '      A'#10 +
    '      B' + #10 +
    '      C' + #10 +
    '    end' + #10 +
    '  end' + #10 +
    '  X --> A' + #10 +
    '  Y --> E' + #10 +
    '  A --> B' + #10 +
    '  A --> C');
  CheckTrue(A.OK, 'k59 case2 ok');
  CheckNotInside('k59 case2');
end;

procedure TestBackEdgeLabelSpacing;
var
  A: TMermaidArt;
  LRow1, LCol1, LRow2, LCol2, LRow3, LCol3: Integer;
begin
  { TD 两环 2 字符：同中点行、母线列距 3 → ab/cd 列区间不相交 }
  A := TuiMermaidRender(
    'graph TD'#10 +
    '  A -->|ab| B'#10 + '  B --> A'#10 +
    '  C -->|cd| D'#10 + '  D --> C');
  CheckTrue(A.OK, 'td two-cycle 2ch ok');
  CheckTrue(FindLabel(A, 'ab', LRow1, LCol1), 'td 2ch ab found');
  CheckTrue(FindLabel(A, 'cd', LRow2, LCol2), 'td 2ch cd found');
  if FindLabel(A, 'ab', LRow1, LCol1) and
     FindLabel(A, 'cd', LRow2, LCol2) then
    CheckTrue(LabelsDisjoint(LRow1, LCol1, 2, LRow2, LCol2, 2),
      'td 2ch labels disjoint (no overlap)');
  { BT 两环 2 字符：右母线列区同 TD }
  A := TuiMermaidRender(
    'flowchart BT'#10 +
    '  A -->|ab| B'#10 + '  B --> A'#10 +
    '  C -->|cd| D'#10 + '  D --> C');
  CheckTrue(A.OK, 'bt two-cycle 2ch ok');
  CheckTrue(FindLabel(A, 'ab', LRow1, LCol1), 'bt 2ch ab found');
  CheckTrue(FindLabel(A, 'cd', LRow2, LCol2), 'bt 2ch cd found');
  if FindLabel(A, 'ab', LRow1, LCol1) and
     FindLabel(A, 'cd', LRow2, LCol2) then
    CheckTrue(LabelsDisjoint(LRow1, LCol1, 2, LRow2, LCol2, 2),
      'bt 2ch labels disjoint (no overlap)');
  { LR 两环 2 字符：母线行距 3 → ab/cd 异行 }
  A := TuiMermaidRender(
    'graph LR'#10 +
    '  A -->|ab| B'#10 + '  B --> A'#10 +
    '  C -->|cd| D'#10 + '  D --> C');
  CheckTrue(A.OK, 'lr two-cycle 2ch ok');
  CheckTrue(FindLabel(A, 'ab', LRow1, LCol1), 'lr 2ch ab found');
  CheckTrue(FindLabel(A, 'cd', LRow2, LCol2), 'lr 2ch cd found');
  if FindLabel(A, 'ab', LRow1, LCol1) and
     FindLabel(A, 'cd', LRow2, LCol2) then
    CheckTrue(LabelsDisjoint(LRow1, LCol1, 2, LRow2, LCol2, 2),
      'lr 2ch labels disjoint (ab/cd 异行)');
  { RL 两环 2 字符：底母线行区同 LR }
  A := TuiMermaidRender(
    'flowchart RL'#10 +
    '  A -->|ab| B'#10 + '  B --> A'#10 +
    '  C -->|cd| D'#10 + '  D --> C');
  CheckTrue(A.OK, 'rl two-cycle 2ch ok');
  CheckTrue(FindLabel(A, 'ab', LRow1, LCol1), 'rl 2ch ab found');
  CheckTrue(FindLabel(A, 'cd', LRow2, LCol2), 'rl 2ch cd found');
  if FindLabel(A, 'ab', LRow1, LCol1) and
     FindLabel(A, 'cd', LRow2, LCol2) then
    CheckTrue(LabelsDisjoint(LRow1, LCol1, 2, LRow2, LCol2, 2),
      'rl 2ch labels disjoint (ab/cd 异行)');
  { TD 三环 2 字符：三条母线两两列区间不相交 }
  A := TuiMermaidRender(
    'graph TD'#10 +
    '  A -->|ab| B'#10 + '  B --> A'#10 +
    '  C -->|cd| D'#10 + '  D --> C'#10 +
    '  E -->|ef| F'#10 + '  F --> E');
  CheckTrue(A.OK, 'td three-cycle 2ch ok');
  CheckTrue(FindLabel(A, 'ab', LRow1, LCol1), 'td3 ab found');
  CheckTrue(FindLabel(A, 'cd', LRow2, LCol2), 'td3 cd found');
  CheckTrue(FindLabel(A, 'ef', LRow3, LCol3), 'td3 ef found');
  if FindLabel(A, 'ab', LRow1, LCol1) and
     FindLabel(A, 'cd', LRow2, LCol2) and
     FindLabel(A, 'ef', LRow3, LCol3) then
  begin
    CheckTrue(LabelsDisjoint(LRow1, LCol1, 2, LRow2, LCol2, 2),
      'td3 ab/cd disjoint');
    CheckTrue(LabelsDisjoint(LRow2, LCol2, 2, LRow3, LCol3, 2),
      'td3 cd/ef disjoint');
    CheckTrue(LabelsDisjoint(LRow1, LCol1, 2, LRow3, LCol3, 2),
      'td3 ab/ef disjoint');
  end;
end;

{ 刀 35 — 跨层标签宽度差异：层间距 = 右邻层最大标签宽+1（非本层），
  右层长标签右对齐母线列不覆盖左层同位短标签（修复前 span=本层宽+1，
  右层长标签左探覆盖左层标签/母线竖线）；TD/BT 判别（同位同中点行），
  LR/RL 零回归（母线分行，本无碰撞）。 }
procedure TestAdjacentLaneWidths;
var
  A: TMermaidArt;
  LRow1, LCol1, LRow2, LCol2: Integer;
begin
  { TD 双环 x(1字符)/longlabel(9字符) 相邻母线：两标签都显示且列区间不相交 }
  A := TuiMermaidRender(
    'graph TD'#10 +
    '  A -->|x| B'#10 + '  B --> A'#10 +
    '  C -->|longlabel| D'#10 + '  D --> C');
  CheckTrue(A.OK, 'td width-mix ok');
  CheckTrue(FindLabel(A, 'x', LRow1, LCol1), 'td width-mix x found');
  CheckTrue(FindLabel(A, 'longlabel', LRow2, LCol2),
    'td width-mix longlabel found');
  if FindLabel(A, 'x', LRow1, LCol1) and
     FindLabel(A, 'longlabel', LRow2, LCol2) then
    CheckTrue(LabelsDisjoint(LRow1, LCol1, 1, LRow2, LCol2, 9),
      'td width-mix x/longlabel disjoint');
  { BT 双环 1/9 字符：右母线列区同 TD }
  A := TuiMermaidRender(
    'flowchart BT'#10 +
    '  A -->|x| B'#10 + '  B --> A'#10 +
    '  C -->|longlabel| D'#10 + '  D --> C');
  CheckTrue(A.OK, 'bt width-mix ok');
  CheckTrue(FindLabel(A, 'x', LRow1, LCol1), 'bt width-mix x found');
  CheckTrue(FindLabel(A, 'longlabel', LRow2, LCol2),
    'bt width-mix longlabel found');
  if FindLabel(A, 'x', LRow1, LCol1) and
     FindLabel(A, 'longlabel', LRow2, LCol2) then
    CheckTrue(LabelsDisjoint(LRow1, LCol1, 1, LRow2, LCol2, 9),
      'bt width-mix x/longlabel disjoint');
  { LR 双环 1/9 字符：母线分行，两标签各自可见（零回归） }
  A := TuiMermaidRender(
    'graph LR'#10 +
    '  A -->|x| B'#10 + '  B --> A'#10 +
    '  C -->|longlabel| D'#10 + '  D --> C');
  CheckTrue(A.OK, 'lr width-mix ok');
  CheckTrue(FindLabel(A, 'x', LRow1, LCol1), 'lr width-mix x found');
  CheckTrue(FindLabel(A, 'longlabel', LRow2, LCol2),
    'lr width-mix longlabel found');
  { RL 双环 1/9 字符：底母线行区同 LR }
  A := TuiMermaidRender(
    'flowchart RL'#10 +
    '  A -->|x| B'#10 + '  B --> A'#10 +
    '  C -->|longlabel| D'#10 + '  D --> C');
  CheckTrue(A.OK, 'rl width-mix ok');
  CheckTrue(FindLabel(A, 'x', LRow1, LCol1), 'rl width-mix x found');
  CheckTrue(FindLabel(A, 'longlabel', LRow2, LCol2),
    'rl width-mix longlabel found');
end;

{ 刀 34 — 混合组合回归（subgraph + 自环 + 反向边母线 + 标签共图）：
  组合交互不崩、标签不丢、母线/自环角标齐全；多母线长标签画布
  超限 → TooWide 源码框回落（刀 31 扩边后的边界固化）。 }
procedure TestMixedComposition;
var
  A: TMermaidArt;
  LJoined: string;
  LRow1, LCol1, LRow2, LCol2: Integer;
  LSrc: string;
  I: Integer;
begin
  { 混合图：组内正向边 + 跨组反向边 ×2 + 自环 + 母线标签 }
  A := TuiMermaidRender(
    'graph TD'#10 +
    '  subgraph g1 [处理]'#10 +
    '    A -->|in| B'#10 + '  end'#10 +
    '  B --> A'#10 +
    '  C --> A'#10 +
    '  A -->|out| D'#10 +
    '  D -->|back| A'#10 +
    '  E --> E');
  CheckTrue(A.OK, 'mixed ok');
  LJoined := '';
  for I := 0 to System.Length(A.Rows) - 1 do
    LJoined := LJoined + A.Rows[I] + #10;
  CheckTrue(Pos('处理', LJoined) > 0, 'mixed group title');
  CheckTrue(Pos('in', LJoined) > 0, 'mixed in label');
  CheckTrue(Pos('out', LJoined) > 0, 'mixed out label');
  CheckTrue(Pos('back', LJoined) > 0, 'mixed back label');
  { 刀 35：'in'（母线 lane0 标签）/'back'（lane1 标签）同位同中点行——
    层间距右邻语义下 ≥1 列间隔（修复前 "inback" 紧贴无间隔、不重叠，
    LabelsDisjoint 宽松判不相交不判别 → 严格 +1 列间隔判别） }
  CheckTrue(FindLabel(A, 'in', LRow1, LCol1), 'mixed in label pos');
  CheckTrue(FindLabel(A, 'back', LRow2, LCol2), 'mixed back label pos');
  if FindLabel(A, 'in', LRow1, LCol1) and
     FindLabel(A, 'back', LRow2, LCol2) then
    CheckTrue((LCol1 + 2 + 1 <= LCol2) or (LCol2 + 4 + 1 <= LCol1),
      'mixed in/back ≥1 列间隔（刀 35 lane spacing）');
  CheckTrue(Pos('╰', LJoined) > 0, 'mixed self-loop corner');
  CheckTrue((Pos('◀', LJoined) > 0) or (Pos('┼', LJoined) > 0),
    'mixed back lanes ◀/┼');
  { 多母线长标签：10 环 9 字符标签 → 母线区 100 列 + 内容超限 → TooWide }
  LSrc := 'graph TD';
  for I := 1 to 10 do
    LSrc := LSrc + #10 +
      '  N' + IntToStr(I) + ' -->|L' + Dupe('o', 7) + IntToStr(I) +
      '| M' + IntToStr(I) + #10 +
      '  M' + IntToStr(I) + ' --> N' + IntToStr(I);
  A := TuiMermaidRender(LSrc);
  CheckTrue(A.TooWide, 'multi-lane long labels → TooWide');
  CheckTrue(not A.OK, 'multi-lane long labels → fallback source box');
  CheckTrue(System.Length(A.Rows) > 0, 'TooWide fallback non-empty');
end;

{ 刀 32 — 同母线同位标签错行/错列（锚 grok lane_shared_label）：
  同源/同目标共干线（1 条母线）同位反向边标签按 E 序错位显示——
  TD/BT 下移错行、LR/RL 右移错列（偏移 = 前序同位标签宽 + 1）；
  标签第二遍统一画（头后），共干线第二条重画母线线不覆盖同位标签。
  短 span 落盒候选行回退中点（TD/BT）保底同位。 }
procedure TestSharedLaneLabels;
var
  A: TMermaidArt;
  LRow1, LCol1, LRow2, LCol2: Integer;
begin
  { TD 同源双环（同 rank → 同位）：p1/q2 都显示且异行 }
  A := TuiMermaidRender(
    'graph TD'#10 +
    '  A -->|p1| B'#10 + '  B --> A'#10 +
    '  A -->|q2| C'#10 + '  C --> A');
  CheckTrue(A.OK, 'td shared-lane ok');
  CheckTrue(FindLabel(A, 'p1', LRow1, LCol1), 'td p1 found');
  CheckTrue(FindLabel(A, 'q2', LRow2, LCol2), 'td q2 found');
  if FindLabel(A, 'p1', LRow1, LCol1) and
     FindLabel(A, 'q2', LRow2, LCol2) then
    CheckTrue(LabelsDisjoint(LRow1, LCol1, 2, LRow2, LCol2, 2),
      'td shared-lane p1/q2 异位（错行）');
  { LR 同源双环：p1/q2 都显示且异列（错列，母线行同位右移） }
  A := TuiMermaidRender(
    'graph LR'#10 +
    '  A -->|p1| B'#10 + '  B --> A'#10 +
    '  A -->|q2| C'#10 + '  C --> A');
  CheckTrue(A.OK, 'lr shared-lane ok');
  CheckTrue(FindLabel(A, 'p1', LRow1, LCol1), 'lr p1 found');
  CheckTrue(FindLabel(A, 'q2', LRow2, LCol2), 'lr q2 found');
  if FindLabel(A, 'p1', LRow1, LCol1) and
     FindLabel(A, 'q2', LRow2, LCol2) then
    CheckTrue(LabelsDisjoint(LRow1, LCol1, 2, LRow2, LCol2, 2),
      'lr shared-lane p1/q2 异位（错列）');
  { BT 同源双环：右母线列区同 TD }
  A := TuiMermaidRender(
    'flowchart BT'#10 +
    '  A -->|p1| B'#10 + '  B --> A'#10 +
    '  A -->|q2| C'#10 + '  C --> A');
  CheckTrue(A.OK, 'bt shared-lane ok');
  CheckTrue(FindLabel(A, 'p1', LRow1, LCol1), 'bt p1 found');
  CheckTrue(FindLabel(A, 'q2', LRow2, LCol2), 'bt q2 found');
  if FindLabel(A, 'p1', LRow1, LCol1) and
     FindLabel(A, 'q2', LRow2, LCol2) then
    CheckTrue(LabelsDisjoint(LRow1, LCol1, 2, LRow2, LCol2, 2),
      'bt shared-lane p1/q2 异位（错行）');
  { RL 同源双环：底母线行区同 LR }
  A := TuiMermaidRender(
    'flowchart RL'#10 +
    '  A -->|p1| B'#10 + '  B --> A'#10 +
    '  A -->|q2| C'#10 + '  C --> A');
  CheckTrue(A.OK, 'rl shared-lane ok');
  CheckTrue(FindLabel(A, 'p1', LRow1, LCol1), 'rl p1 found');
  CheckTrue(FindLabel(A, 'q2', LRow2, LCol2), 'rl q2 found');
  if FindLabel(A, 'p1', LRow1, LCol1) and
     FindLabel(A, 'q2', LRow2, LCol2) then
    CheckTrue(LabelsDisjoint(LRow1, LCol1, 2, LRow2, LCol2, 2),
      'rl shared-lane p1/q2 异位（错列）');
end;

{ 刀 29 — 跨组/同组反向边：端头外扩组缘（组右线完整不骑线）+
  反向判定与绘制共用 IsBackEdge（跨组边真实染色） }
procedure TestCrossGroupBackEdge;
var
  A: TMermaidArt;
  LJoined: string;
  I: Integer;
begin
  { TD 跨组单环：B 无组 → A 在 g1。反向边 A→B（A 源在组内）源端头
    外扩组右线+1 → 模式 '││◀'（盒右框│ + 组右线│ + 头◀ 贴框外） }
  A := TuiMermaidRender(
    'graph TD'#10 +
    '  subgraph g1 [g1]'#10 + '  A'#10 + '  end'#10 +
    '  B --> A'#10 + '  A -->|1| B');
  CheckTrue(A.OK, 'td cross-group single ok');
  LJoined := '';
  for I := 0 to System.Length(A.Rows) - 1 do
    LJoined := LJoined + A.Rows[I] + #10;
  CheckTrue(Pos('g1', LJoined) > 0, 'cross-group: 组标题在');
  CheckTrue(Pos('1', LJoined) > 0, 'cross-group: 反向边标签 1');
  CheckTrue(Pos('││◀', LJoined) > 0,
    'cross-group: 源端头贴组右线外（组右线完整不骑线）');
  { TD 跨组双环：两组上下错开 → 反向边各自母线（标签异列）+ 组框完整 }
  A := TuiMermaidRender(
    'graph TD'#10 +
    '  subgraph g1 [g1]'#10 + '  A'#10 + '  end'#10 +
    '  subgraph g2 [g2]'#10 + '  B'#10 + '  end'#10 +
    '  A -->|1| B'#10 + '  B --> A'#10 +
    '  subgraph g3 [g3]'#10 + '  C'#10 + '  end'#10 +
    '  subgraph g4 [g4]'#10 + '  D'#10 + '  end'#10 +
    '  C -->|2| D'#10 + '  D --> C');
  CheckTrue(A.OK, 'td cross-group two ok');
  LJoined := '';
  for I := 0 to System.Length(A.Rows) - 1 do
    LJoined := LJoined + A.Rows[I] + #10;
  CheckTrue(Pos('1', LJoined) <> Pos('2', LJoined),
    'cross-group two lanes: 1/2 异列（各母线）');
  CheckTrue(Pos('││◀', LJoined) > 0,
    'cross-group two: 端头贴组右线外');
  { TD 同组环：A、B 同组 → 反向边端头同样外扩组右线（不骑框） }
  A := TuiMermaidRender(
    'graph TD'#10 +
    '  subgraph g1 [g1]'#10 + '  A -->|1| B'#10 + '  B --> A'#10 + '  end');
  CheckTrue(A.OK, 'td same-group cycle ok');
  LJoined := '';
  for I := 0 to System.Length(A.Rows) - 1 do
    LJoined := LJoined + A.Rows[I] + #10;
  CheckTrue(Pos('││◀', LJoined) > 0,
    'same-group cycle: 反向边端头贴组右线外');
  { LR 跨组双环：底母线双行（标签异列）+ ▲ 反向头 }
  A := TuiMermaidRender(
    'graph LR'#10 +
    '  subgraph g1 [g1]'#10 + '  A'#10 + '  end'#10 +
    '  subgraph g2 [g2]'#10 + '  B'#10 + '  end'#10 +
    '  A -->|1| B'#10 + '  B --> A'#10 +
    '  subgraph g3 [g3]'#10 + '  C'#10 + '  end'#10 +
    '  subgraph g4 [g4]'#10 + '  D'#10 + '  end'#10 +
    '  C -->|2| D'#10 + '  D --> C');
  CheckTrue(A.OK, 'lr cross-group two ok');
  LJoined := '';
  for I := 0 to System.Length(A.Rows) - 1 do
    LJoined := LJoined + A.Rows[I] + #10;
  CheckTrue(Pos('▲', LJoined) > 0, 'lr cross-group: ▲ 反向头');
  CheckTrue(Pos('1', LJoined) <> Pos('2', LJoined),
    'lr cross-group two lanes: 1/2 异列（各母线）');
end;

{ 刀 36 — 嵌套 subgraph（锚 grok group_chain/递归 build_scope）：
  子组框递归并入父框（各扩 1 边框套框）、外部节点进嵌套组边头落空行、
  嵌套下反向边母线/同组环行为保持；TD/BT 行距扩 1（kGapY+1）。 }
procedure TestNestedSubgraph;
var
  A: TMermaidArt;
  LJoined: string;
  I: Integer;
  LRow1, LCol1, LRow2, LCol2, LRow3, LCol3: Integer;
begin
  { TD 嵌套前向 E→A：外层含内层（框套框）、E 在外、头 ▼ 落外框上空行、
    无母线 }
  A := TuiMermaidRender(
    'graph TD'#10 +
    '  subgraph 外层'#10 +
    '    subgraph 内层'#10 +
    '      A'#10 +
    '    end'#10 +
    '  end'#10 +
    '  E --> A');
  CheckTrue(A.OK, 'td nested fwd ok');
  LJoined := '';
  for I := 0 to System.Length(A.Rows) - 1 do
    LJoined := LJoined + A.Rows[I] + #10;
  CheckTrue(Pos('外层', LJoined) > 0, 'nested: 外层标题');
  CheckTrue(Pos('内层', LJoined) > 0, 'nested: 内层标题');
  CheckTrue(Pos('│┌内层', LJoined) > 0, 'nested: 内层框套在外层框内');
  CheckTrue(FindLabel(A, '外层', LRow1, LCol1), 'nested: 外层 pos');
  CheckTrue(FindLabel(A, '内层', LRow2, LCol2), 'nested: 内层 pos');
  if FindLabel(A, '外层', LRow1, LCol1) and
     FindLabel(A, '内层', LRow2, LCol2) then
    CheckTrue(LRow1 < LRow2, 'nested: 外层标题行 < 内层标题行');
  CheckTrue(Pos('▼', LJoined) > 0, 'nested: E→A 头 ▼');
  CheckTrue(Pos('┼', LJoined) = 0, 'nested: 前向无母线 ┼');

  { TD 三层嵌套：一层 ⊃ 二层 ⊃ 三层，标题行递增 }
  A := TuiMermaidRender(
    'graph TD'#10 +
    '  subgraph 一层'#10 +
    '    subgraph 二层'#10 +
    '      subgraph 三层'#10 +
    '        A --> B'#10 +
    '      end'#10 +
    '    end'#10 +
    '  end');
  CheckTrue(A.OK, 'td 3-level ok');
  LJoined := '';
  for I := 0 to System.Length(A.Rows) - 1 do
    LJoined := LJoined + A.Rows[I] + #10;
  CheckTrue(Pos('││┌三层', LJoined) > 0, '3-level: 三层框套两层');
  CheckTrue(FindLabel(A, '一层', LRow1, LCol1), '3-level: 一层 pos');
  CheckTrue(FindLabel(A, '二层', LRow2, LCol2), '3-level: 二层 pos');
  CheckTrue(FindLabel(A, '三层', LRow3, LCol3), '3-level: 三层 pos');
  if FindLabel(A, '一层', LRow1, LCol1) and
     FindLabel(A, '二层', LRow2, LCol2) and
     FindLabel(A, '三层', LRow3, LCol3) then
    CheckTrue((LRow1 < LRow2) and (LRow2 < LRow3),
      '3-level: 一层 < 二层 < 三层');

  { TD 嵌套双向 E↔A：反向边 A→E 走母线（┼/◀），组框完整 }
  A := TuiMermaidRender(
    'graph TD'#10 +
    '  subgraph 外层'#10 +
    '    subgraph 内层'#10 +
    '      A'#10 +
    '    end'#10 +
    '  end'#10 +
    '  E --> A'#10 +
    '  A --> E');
  CheckTrue(A.OK, 'td nested cycle ok');
  LJoined := '';
  for I := 0 to System.Length(A.Rows) - 1 do
    LJoined := LJoined + A.Rows[I] + #10;
  CheckTrue(Pos('┼', LJoined) > 0, 'nested cycle: 母线 ┼');
  CheckTrue(Pos('◀', LJoined) > 0, 'nested cycle: 反向头 ◀');
  CheckTrue(Pos('外层', LJoined) > 0, 'nested cycle: 外层标题');
  CheckTrue(Pos('内层', LJoined) > 0, 'nested cycle: 内层标题');

  { LR 嵌套 E→A：头 ▶ 落外框左间隙列，外/内标题行序 }
  A := TuiMermaidRender(
    'graph LR'#10 +
    '  subgraph 外'#10 +
    '    subgraph 内'#10 +
    '      A'#10 +
    '    end'#10 +
    '  end'#10 +
    '  E --> A');
  CheckTrue(A.OK, 'lr nested ok');
  LJoined := '';
  for I := 0 to System.Length(A.Rows) - 1 do
    LJoined := LJoined + A.Rows[I] + #10;
  CheckTrue(Pos('▶', LJoined) > 0, 'lr nested: E→A 头 ▶');
  CheckTrue(FindLabel(A, '外', LRow1, LCol1), 'lr nested: 外 pos');
  CheckTrue(FindLabel(A, '内', LRow2, LCol2), 'lr nested: 内 pos');
  if FindLabel(A, '外', LRow1, LCol1) and
     FindLabel(A, '内', LRow2, LCol2) then
    CheckTrue(LRow1 < LRow2, 'lr nested: 外标题行 < 内标题行');

  { BT 嵌套 E→A：头 ▲ 落外框底空行（底部边距） }
  A := TuiMermaidRender(
    'flowchart BT'#10 +
    '  subgraph 外层'#10 +
    '    subgraph 内层'#10 +
    '      A'#10 +
    '    end'#10 +
    '  end'#10 +
    '  E --> A');
  CheckTrue(A.OK, 'bt nested ok');
  LJoined := '';
  for I := 0 to System.Length(A.Rows) - 1 do
    LJoined := LJoined + A.Rows[I] + #10;
  CheckTrue(Pos('▲', LJoined) > 0, 'bt nested: E→A 头 ▲');
  CheckTrue(FindLabel(A, '外层', LRow1, LCol1), 'bt nested: 外层 pos');
  CheckTrue(FindLabel(A, '内层', LRow2, LCol2), 'bt nested: 内层 pos');
  if FindLabel(A, '外层', LRow1, LCol1) and
     FindLabel(A, '内层', LRow2, LCol2) then
    CheckTrue(LRow1 < LRow2, 'bt nested: 外层标题行 < 内层标题行');

  { TD 外层直连节点进内层：B(外层)→A(内层) 头 ▼ 落内层上空行、无母线 }
  A := TuiMermaidRender(
    'graph TD'#10 +
    '  subgraph 外层'#10 +
    '    subgraph 内层'#10 +
    '      A'#10 +
    '    end'#10 +
    '    B'#10 +
    '  end'#10 +
    '  B --> A');
  CheckTrue(A.OK, 'td outer-into-inner ok');
  LJoined := '';
  for I := 0 to System.Length(A.Rows) - 1 do
    LJoined := LJoined + A.Rows[I] + #10;
  CheckTrue(Pos('▼', LJoined) > 0, 'outer-into-inner: 头 ▼');
  CheckTrue(Pos('┼', LJoined) = 0, 'outer-into-inner: 无母线');
end;

{ 分行单源：中间空行保留、末换行丢弃、无换行尾收、空串零行 }
procedure TestSplitSrcLines;
var
  L: TStringArray;
begin
  L := SplitSrcLines('');
  CheckEqual(0, Length(L), 'empty → 0 lines');
  L := SplitSrcLines('abc');
  CheckEqual(1, Length(L), 'no newline → 1');
  CheckEqual('abc', L[0], 'tail kept');
  L := SplitSrcLines('a'#10'b'#10);
  CheckEqual(2, Length(L), 'trailing newline dropped');
  CheckEqual('a', L[0], 'first');
  CheckEqual('b', L[1], 'second');
  L := SplitSrcLines('a'#10#10'b');
  CheckEqual(3, Length(L), 'blank middle kept');
  CheckEqual('', L[1], 'blank is empty');
  L := SplitSrcLines('  '#10'x');
  CheckEqual(2, Length(L), 'whitespace-only head kept');
  CheckEqual('  ', L[0], 'head verbatim');
end;

{ 刀 60：pie 饼图终端 art——标题行 + 切片行（标签/bar/百分比/showData 值）；
  非法源（零切片/坏值/零总值/无冒号/负值）→ fallback }
procedure TestPie;
var
  A: TMermaidArt;
begin
  { 基本两切片 1:1 → 各 50.0%，源码序 }
  A := TuiMermaidRender('pie'#10'  "A" : 1'#10'  "B" : 1');
  CheckTrue(A.OK, 'pie ok');
  CheckTrue(not A.TooWide, 'pie not too wide');
  CheckEqual(2, System.Length(A.Rows), 'pie two rows');
  CheckTrue(System.Pos('A', A.Rows[0]) > 0, 'first row label A');
  CheckTrue(System.Pos('50.0%', A.Rows[0]) > 0, 'first row 50.0%');
  CheckTrue(System.Pos('█', A.Rows[0]) > 0, 'first row bar');
  CheckTrue(System.Pos('B', A.Rows[1]) > 0, 'second row label B');
  CheckTrue(System.Pos('50.0%', A.Rows[1]) > 0, 'second row 50.0%');
  { 标题 + showData 值 }
  A := TuiMermaidRender('pie showData'#10'  title 两刀'#10'  "两刀" : 40'#10'  "三刀" : 60');
  CheckTrue(A.OK, 'pie title ok');
  CheckEqual(3, System.Length(A.Rows), 'pie title + two rows');
  CheckEqual('两刀', A.Rows[0], 'pie title row');
  CheckTrue(System.Pos('40.0%', A.Rows[1]) > 0, 'pie 40.0%');
  CheckTrue(System.Pos('(40)', A.Rows[1]) > 0, 'pie showData value');
  CheckTrue(System.Pos('60.0%', A.Rows[2]) > 0, 'pie 60.0%');
  { 非法源 → fallback }
  A := TuiMermaidRender('pie'#10'  title 空图');
  CheckTrue(not A.OK, 'pie no slices fallback');
  A := TuiMermaidRender('pie'#10'  "A" : xx');
  CheckTrue(not A.OK, 'pie bad value fallback');
  A := TuiMermaidRender('pie'#10'  "A" : 0');
  CheckTrue(not A.OK, 'pie zero total fallback');
  A := TuiMermaidRender('pie'#10'  "A" 42');
  CheckTrue(not A.OK, 'pie no colon fallback');
  A := TuiMermaidRender('pie'#10'  "A" : -5'#10'  "B" : 10');
  CheckTrue(not A.OK, 'pie negative fallback');
end;

{ B72 — 组内双反向边行为锁定：同组双环母线沿 K29 端头贴组缘设计，
  同组同行两端头同格叠合为一 ◀（边身份由各自母线标签承载，无碰撞）。
  锁：渲染成功、两标签可见且不相交、组框首尾完整、母线头存在。 }
procedure TestSameGroupTwoCycle;
var
  A: TMermaidArt;
  LRow1, LCol1, LRow2, LCol2: Integer;
  LJoined: string;
  I: Integer;
begin
  A := TuiMermaidRender(
    'graph TD'#10 +
    '  subgraph g'#10 +
    '    A -->|ab| B'#10 + '    B --> A'#10 +
    '    C -->|cd| D'#10 + '    D --> C'#10 +
    '  end');
  CheckTrue(A.OK, 'in-group two-cycle ok');
  CheckTrue(FindLabel(A, 'ab', LRow1, LCol1), 'ab found');
  CheckTrue(FindLabel(A, 'cd', LRow2, LCol2), 'cd found');
  if FindLabel(A, 'ab', LRow1, LCol1) and
     FindLabel(A, 'cd', LRow2, LCol2) then
    CheckTrue(LabelsDisjoint(LRow1, LCol1, 2, LRow2, LCol2, 2),
      'ab/cd disjoint (edge identity kept)');
  LJoined := '';
  for I := 0 to System.Length(A.Rows) - 1 do
    LJoined := LJoined + A.Rows[I] + #10;
  CheckTrue(Pos('◀', LJoined) > 0, 'bus heads present');
  CheckTrue(System.Length(A.Rows) > 0, 'rows non-empty');
  if System.Length(A.Rows) > 0 then
    CheckTrue(Pos('└', A.Rows[System.Length(A.Rows) - 1]) > 0,
      'last row group bottom');
end;

{ B72 — RL 组内自环方向空白补齐（TestSelfLoopInGroup 仅 TD/LR/BT）：
  左侧环 ╭─┤/╰▶ 落组框内，组框完整。 }
procedure TestSelfLoopInGroupRL;
var
  A: TMermaidArt;
  LJoined: string;
  I, LLoopRow, LLast: Integer;
begin
  A := TuiMermaidRender(
    'flowchart RL'#10 +
    '  subgraph g'#10 +
    '    A --> A'#10 +
    '  end');
  CheckTrue(A.OK, 'rl self-loop in group ok');
  LJoined := '';
  for I := 0 to System.Length(A.Rows) - 1 do
    LJoined := LJoined + A.Rows[I] + #10;
  CheckTrue(Pos('╭─┤', LJoined) > 0, 'rl group loop side exit ╭─┤');
  CheckTrue(Pos('╰▶', LJoined) > 0, 'rl group loop head ╰▶');
  LLast := System.Length(A.Rows) - 1;
  CheckTrue(LLast > 0, 'rows non-empty');
  if LLast > 0 then
    CheckTrue(Pos('└', A.Rows[LLast]) > 0, 'last row group bottom');
  LLoopRow := -1;
  for I := 0 to LLast do
    if Pos('╰▶', A.Rows[I]) > 0 then
      LLoopRow := I;
  CheckTrue((LLoopRow > 0) and (LLoopRow < LLast),
    'loop row strictly inside group frame');
  { 组框左线完整：环行首 3 字节仍为组框 │（环严格在框内；
    组框让位中和 → 环覆盖框线，首字节变环字形即红） }
  for I := 0 to LLast do
    if (Pos('╭─┤', A.Rows[I]) > 0) or (Pos('╰▶', A.Rows[I]) > 0) then
      CheckTrue(Copy(A.Rows[I], 1, 3) = '│',
        'loop row starts with group frame │');
end;

{ 实体表：常用集解码、未知原样、空串零长 }
procedure TestDecodeEntities;
begin
  CheckEqual('a&b<c>d"e''f g', DecodeEntities(
    'a&amp;b&lt;c&gt;d&quot;e&#39;f&nbsp;g'), 'full table');
  CheckEqual('&unknown; &', DecodeEntities('&unknown; &'), 'unknown kept');
  CheckEqual('', DecodeEntities(''), 'empty → empty');
  CheckEqual('plain', DecodeEntities('plain'), 'no entity passthrough');
end;

{ U2 worker 决策纯面：超封顶 offload=true；正常小图 false；
  拒绝判据与 LimitsOk 同源一致（同一输入两函数同判）。 }
procedure TestMermaidWorkerOffload;
begin
  CheckTrue(MermaidWorkerShouldOffload(201, 10, 100), 'cols over cap offloads');
  CheckTrue(MermaidWorkerShouldOffload(80, 61, 100), 'rows over cap offloads');
  CheckTrue(not MermaidWorkerShouldOffload(80, 20, 100),
    'small diagram stays sync');
  CheckTrue(MermaidWorkerShouldOffload(80, 20, 65537),
    'src over 64KiB offloads even when small');
  CheckTrue(not MermaidWorkerShouldOffload(80, 20, 65536),
    'src at 64KiB cap stays sync');
  CheckTrue(MermaidInputRefused(201, 10), 'refused over cols cap');
  CheckTrue(not MermaidInputRefused(80, 20), 'small not refused');
  CheckTrue(MermaidInputRefused(201, 10) = (not TuiMermaidLimitsOk(201, 10)),
    'refused agrees with LimitsOk (over)');
  CheckTrue(MermaidInputRefused(80, 20) = (not TuiMermaidLimitsOk(80, 20)),
    'refused agrees with LimitsOk (small)');
  CheckTrue(MermaidInputRefused(0, 20) = (not TuiMermaidLimitsOk(0, 20)),
    'refused agrees with LimitsOk (illegal)');
end;

{ U2 超时档单调性：像素越大超时越大（单调非减）；非法维度回小档。 }
procedure TestMermaidWorkerTimeout;
var
  TSmall, TMid, TLarge: Integer;
begin
  TSmall := MermaidWorkerTimeoutMs(10, 10);
  TMid := MermaidWorkerTimeoutMs(100, 30);
  TLarge := MermaidWorkerTimeoutMs(200, 60);
  CheckTrue(TSmall <= TMid, 'timeout monotonic small<=mid');
  CheckTrue(TMid <= TLarge, 'timeout monotonic mid<=large');
  CheckTrue(TSmall > 0, 'timeout positive');
  CheckTrue(MermaidWorkerTimeoutMs(0, 20) = TSmall,
    'illegal dims fall back to small tier');
  CheckTrue(MermaidWorkerTimeoutMs(10, 10) = MermaidWorkerTimeoutMs(10, 10),
    'same input same timeout (deterministic)');
end;

{ B-wire 门面早期分支：超限大图经 ShouldOffload 直接 TooWide 落源，
  跳过重型 parse/layout（与三重封顶语义一致） }
procedure TestFacadeOffloadFallback;
var
  A: TMermaidArt;
  LSrc: string;
  I: Integer;
begin
  LSrc := 'graph TD';
  for I := 1 to 70 do
    LSrc := LSrc + #10 + '  N' + IntToStr(I) + ' --> M' + IntToStr(I) + ' ' +
      Dupe('x', 280);
  CheckTrue(MermaidWorkerShouldOffload(300, 71,
    Int64(System.Length(LSrc))), 'wired dims refuse');
  A := TuiMermaidRender(LSrc);
  CheckTrue(not A.OK, 'facade offload fallback not ok');
  CheckTrue(A.TooWide, 'facade offload too-wide source box');
  CheckTrue(System.Length(A.Rows) > 0, 'facade offload rows non-empty');
end;

{ G25 执行协议冻结：组回收恒开 + 输出上限复用 64KiB 单源 +
  in-budget 产物上界 60 行×(200 列×4B+1) ≤ 上限（推导式，非同义反复）。 }
procedure TestMermaidWorkerExecSpec;
begin
  CheckTrue(MermaidWorkerExecNewProcessGroup, 'exec freezes new-process-group');
  CheckTrue(MermaidWorkerExecMaxOutputBytes = Int64(64 * 1024),
    'exec output cap 64KiB single-source');
  CheckTrue(Int64(60 * (200 * 4 + 1)) <= MermaidWorkerExecMaxOutputBytes,
    'in-budget product fits cap (derivation)');
end;

{ G25 超限回退端到端：维度预算内（50 行×封顶列）但源码超 64KiB →
  字节路径 offload，直回 TooWide 落源（与三重封顶语义一致）。 }
procedure TestMermaidSrcBytesFallback;
var
  A: TMermaidArt;
  LSrc: string;
  I: Integer;
begin
  LSrc := 'graph TD';
  for I := 1 to 50 do
    LSrc := LSrc + #10 + '  N' + IntToStr(I) + '["' + Dupe('x', 1400) + '"]';
  CheckTrue(System.Length(LSrc) > 65536, 'source exceeds 64KiB');
  CheckTrue(MermaidWorkerShouldOffload(100, 50, Int64(System.Length(LSrc))),
    'bytes path offloads with in-budget dims');
  A := TuiMermaidRender(LSrc);
  CheckTrue(not A.OK, 'src-bytes fallback not ok');
  CheckTrue(A.TooWide, 'src-bytes fallback too-wide source box');
  CheckTrue(System.Length(A.Rows) > 0, 'src-bytes fallback rows non-empty');
end;

{ G25 超时 kill 真进程：sleep 5 经 Timeout(300ms)+组回收链等待 →
  TimedOut 且有界返回（宽松 4s 界，主循环永不 block 的执行侧证据）；
  超时一律映射回退（fail-closed，见回退门测）。 }
procedure TestMermaidWorkerTimeoutKill;
var
  LOut: TProcessOutput;
  LStart, LDone: TInstant;
  LMs: Int64;
begin
  LStart := TInstant.Now;
  LOut := Command('/bin/sleep').Args(['5'])
    .NewProcessGroup(MermaidWorkerExecNewProcessGroup)
    .Timeout(TDuration.FromMilliseconds(300))
    .Output;
  LDone := TInstant.Now;
  LMs := LDone.DurationSince(LStart).AsMilliseconds;
  CheckTrue(LOut.TimedOut, 'sleep killed on timeout');
  CheckTrue((LMs >= 0) and (LMs < 4000), 'bounded wait never blocks loop');
end;

begin
  T := TTestSuite.Create('tui mermaid (k29)');
  T.Test('kind of', @TestKindOf);
  T.Test('minimal graph', @TestMinimalGraph);
  T.Test('node hits', @TestNodeHits);
  T.Test('flowchart shapes', @TestFlowchartShapes);
  T.Test('sequence', @TestSequence);
  T.Test('state', @TestState);
  T.Test('class design', @TestClassDesign);
  T.Test('er design', @TestErDesign);
  T.Test('er block', @TestErBlock);
  T.Test('subgraph', @TestSubgraph);
  T.Test('direction', @TestDirection);
  T.Test('back edge', @TestBackEdge);
  T.Test('multi back edge', @TestMultiBackEdge);
  T.Test('back edge label spacing', @TestBackEdgeLabelSpacing);
  T.Test('adjacent lane widths', @TestAdjacentLaneWidths);
  T.Test('shared lane labels', @TestSharedLaneLabels);
  T.Test('mixed composition', @TestMixedComposition);
  T.Test('cross-group back edge', @TestCrossGroupBackEdge);
  T.Test('nested subgraph', @TestNestedSubgraph);
  T.Test('cluster overlap (K59)', @TestClusterOverlap);
  T.Test('self loop', @TestSelfLoop);
  T.Test('self loop in group', @TestSelfLoopInGroup);
  T.Test('self loop side lr/rl (K51)', @TestSelfLoopSide);
  T.Test('self loop label in group (K52)', @TestSelfLoopLabelGroup);
  T.Test('same-group two-cycle (B72)', @TestSameGroupTwoCycle);
  T.Test('self-loop in group RL (B72)', @TestSelfLoopInGroupRL);
  T.Test('fallback other', @TestFallbackOther);
  T.Test('pie (K60)', @TestPie);
  T.Test('oversize', @TestOversize);
  T.Test('empty', @TestEmpty);
  T.Test('chinese width', @TestChineseWidth);
  T.Test('split lines single-pass', @TestSplitSrcLines);
  T.Test('decode entities table', @TestDecodeEntities);
  T.Test('worker offload/refuse (U2)', @TestMermaidWorkerOffload);
  T.Test('worker timeout tiers (U2)', @TestMermaidWorkerTimeout);
  T.Test('facade offload fallback (B-wire)', @TestFacadeOffloadFallback);
  T.Test('worker exec spec (G25)', @TestMermaidWorkerExecSpec);
  T.Test('src-bytes fallback (G25)', @TestMermaidSrcBytesFallback);
  T.Test('timeout kill (G25)', @TestMermaidWorkerTimeoutKill);

  if not T.Run then
    Halt(1);
end.