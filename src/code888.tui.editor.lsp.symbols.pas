unit code888.tui.editor.lsp.symbols;

{**
 * editor.lsp.symbols — T6.3 L7 纯解析叶：`documentSymbol` 响应 → 层级符号树
 * （outline 面板 + 页头 breadcrumb 共用）。
 *
 * 为什么**不复用** `codec.LspParseSymbols`（实测差异，非重复造轮子）：
 *   · codec 的输出是**展平**的 `TLspSymbol{Name,Kind,Uri,Line,Char}`，层级靠
 *     `APrefix + '.' + Name` 拼字符串（实读 `CollectDocSymbols` 460–520 行）——
 *     那是喂 agent 文本的形态；
 *   · outline 需要真树（缩进/折叠/父链），breadcrumb 需要「光标所在的最深
 *     符号路径」。字符串前缀无法可靠还原层级（名字本身含 `.` 就歧义）。
 *   两叶语义不同、消费方不同，故各自独立；本叶不碰 codec 的
 *   `kLspMaxItems=50` 截断（outline 需完整层级，自设 4096 节点帽）。
 *
 * 协议形状（LSP 3.17 子集）：
 *   DocumentSymbol =
 *     { name, detail?, kind, tags?, deprecated?, range, selectionRange
 *       , children?: DocumentSymbol[] }
 *   SymbolInformation =
 *     { name, kind, tags?, deprecated?, location: { uri, range }
 *       , containerName?: string }
 *   两者都可出现在同一数组（服务器混用合法）；本层统一吸收。
 *
 * 归一策略：
 *   · `DocumentSymbol` 用 `selectionRange`（标识符本身）而不是 `range`
 *     （含函数体）——跳转/breadcrumb 要落在名字上；
 *   · `SymbolInformation` 用 `location.range`，`containerName` 作为父名线索
 *     生成**扁平但带容器标注**的节点（不伪造层级）；
 *   · 位置统一 0-based（与 locations/edits 叶同口径）；codec 的 `LspRangePos`
 *     是 1-based，本叶**不经过它**，直接读原始 JSON（避免再减一次的歧义）。
 *}

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.base;

const
  { 节点总帽（outline 不可能列更多；超出置 Truncated，不静默）。 }
  kEditorLspSymbolsMax = 4096;
  { 层级深度帽（防病态嵌套递归爆栈；超出按扁平处理并记 Truncated）。 }
  kEditorLspSymbolsMaxDepth = 32;

type
  { 下标数组（本单元自声明，避免依赖 git/tls 内部同名类型）。 }
  TEditorLspIndexArray = array of Integer;

  { LSP SymbolKind（1..26，见规范）；未识别值保留原数（不丢信息）。 }
  TEditorLspSymbolKind = 1..26;

  { 树节点。Children 为**下标数组**（不持指针，值语义可拷贝/重排）。 }
  TEditorLspSymbol = record
    Name: string;
    Detail: string;
    Kind: Integer;
    ContainerName: string;       { SymbolInformation 的 containerName（可空） }
    Line, Character: Integer;    { 0-based（selectionRange 起点） }
    EndLine, EndCharacter: Integer; { 0-based（range 终点，用于「光标在内」判定） }
    Depth: Integer;              { 0 = 顶层 }
    Parent: Integer;             { -1 = 顶层；否则为祖先下标 }
    Children: array of Integer;  { 直接子节点下标 }
  end;
  TEditorLspSymbolNodeArray = array of TEditorLspSymbol;

  TEditorLspSymbolTree = record
    Nodes: TEditorLspSymbolNodeArray;
    Count: Integer;
    Roots: array of Integer;     { 顶层节点下标（有序，按出现顺序） }
    Truncated: Boolean;
    FlatOnly: Boolean;           { 服务器只给 SymbolInformation（无层级） }
  end;

{ 解析 `documentSymbol` 成功 result JSON（可直接吃 `TEditorLspResult.PayloadJson`）。
  AOpenUri：`SymbolInformation.location.uri` 与当前文档比对（同文件才纳入，
  异文件符号不属于本文件 outline）；`DocumentSymbol` 无 uri，恒纳入。
  返回 False（出参清空）：空串 / 坏 JSON / 非数组 / 空数组 / 顶层 error /
  全部节点被 uri 过滤掉。 }
function LspParseDocumentSymbols(const AResultJson, AOpenUri: string;
  out ATree: TEditorLspSymbolTree): Boolean;

{ 可见性：有节点。 }
function EditorLspSymbolsVisible(const ATree: TEditorLspSymbolTree): Boolean;

{ outline 行文（`name` + 可选 ` detail`；不含缩进——缩进由绘制面按 Depth 加）。
  ASep = 名字与 detail 之间的分隔串（通常 ' ' 或 ' — '）。 }
function EditorLspSymbolText(const ATree: TEditorLspSymbolTree;
  AIndex: Integer; const ASep: string): string;

{ breadcrumb：光标 (ALine, ACharacter)（0-based）所在**最深**符号的祖先链
  （从顶层到最深，含自身）。返回下标数组；空 = 光标不在任何符号内。
  判定用 [Line,Character] ≥ 起点 且 ≤ 终点（末行按 EndCharacter 收口）。 }
function EditorLspSymbolPathAt(const ATree: TEditorLspSymbolTree;
  ALine, ACharacter: Integer): TEditorLspIndexArray;

{ breadcrumb 文本：`A > B > f()`（用 ATree 的名字拼）。 }
function EditorLspBreadcrumbText(const ATree: TEditorLspSymbolTree;
  const APath: TEditorLspIndexArray; const ASep: string): string;

{ 按名字前缀过滤的可见下标视图（outline 过滤框用；大小写不敏感，
  **保留祖先**：命中的节点其全部祖先也可见，否则树会断链）。
  AFilter 为空 = 全部可见（按 Nodes 原序）。 }
function EditorLspSymbolsFiltered(const ATree: TEditorLspSymbolTree;
  const AFilter: string): TEditorLspIndexArray;

implementation

uses
  nextpas.core.json,
  nextpas.core.json.value,
  nextpas.core.text.conv;

function JsonStr(const V: TJsonValue): string;
begin
  if V.IsStr then
    Result := V.AsStr.ToString
  else
    Result := '';
end;

{ LSP uinteger 落在 JSON number（Int64）。Integer(AsInt) 会在 >2^31 时回绕：
  line=2^32→0 会把第 4 亿行的符号钉到第 0 行、2^31→负极大值被钳到 0，
  outline/breadcrumb 全部错定位。饱和钳到 [0, High(Integer)]，负数/畸形
  归 0，纯叶零新依赖。 }
function ClampLspCoord(const AV: TJsonValue): Integer;
var
  L: Int64;
begin
  L := AV.AsInt;
  if L <= 0 then
    Exit(0);
  if L > High(Integer) then
    Exit(High(Integer));
  Result := Integer(L);
end;

procedure ResetTree(out ATree: TEditorLspSymbolTree);
begin
  ATree := Default(TEditorLspSymbolTree);
  ATree.Nodes := nil;
  ATree.Roots := nil;
  ATree.Count := 0;
  ATree.Truncated := False;
  ATree.FlatOnly := True;
end;

{ 读 0-based 位置的 start/end（不接受 1-based 转换——本叶直读原始 JSON）。 }
procedure ReadRange(const ARange: TJsonValue;
  out AStartLine, AStartChar, AEndLine, AEndChar: Integer);
var
  LStart, LEnd: TJsonValue;
begin
  AStartLine := 0;
  AStartChar := 0;
  AEndLine := 0;
  AEndChar := 0;
  if not ARange.IsObject then
    Exit;
  if ARange.ObjectHas('start') then
  begin
    LStart := ARange.ObjectGet('start');
    if LStart.IsObject then
    begin
      if LStart.ObjectHas('line') then
        AStartLine := ClampLspCoord(LStart.ObjectGet('line'));
      if LStart.ObjectHas('character') then
        AStartChar := ClampLspCoord(LStart.ObjectGet('character'));
    end;
  end;
  if ARange.ObjectHas('end') then
  begin
    LEnd := ARange.ObjectGet('end');
    if LEnd.IsObject then
    begin
      if LEnd.ObjectHas('line') then
        AEndLine := ClampLspCoord(LEnd.ObjectGet('line'));
      if LEnd.ObjectHas('character') then
        AEndChar := ClampLspCoord(LEnd.ObjectGet('character'));
    end;
  end;
  if AStartLine < 0 then
    AStartLine := 0;
  if AStartChar < 0 then
    AStartChar := 0;
  if AEndLine < AStartLine then
    AEndLine := AStartLine;
  if (AEndLine = AStartLine) and (AEndChar < AStartChar) then
    AEndChar := AStartChar;
end;

function AddNode(var ATree: TEditorLspSymbolTree; const AName, ADetail: string;
  AKind: Integer; ALine, AChar, AEndLine, AEndChar: Integer;
  ADepth, AParent: Integer): Integer;
var
  N: Integer;
begin
  Result := -1;
  if ATree.Count >= kEditorLspSymbolsMax then
  begin
    ATree.Truncated := True;
    Exit;
  end;
  N := ATree.Count;
  System.SetLength(ATree.Nodes, N + 1);
  ATree.Nodes[N] := Default(TEditorLspSymbol);
  ATree.Nodes[N].Name := AName;
  ATree.Nodes[N].Detail := ADetail;
  ATree.Nodes[N].Kind := AKind;
  ATree.Nodes[N].Line := ALine;
  ATree.Nodes[N].Character := AChar;
  ATree.Nodes[N].EndLine := AEndLine;
  ATree.Nodes[N].EndCharacter := AEndChar;
  ATree.Nodes[N].Depth := ADepth;
  ATree.Nodes[N].Parent := AParent;
  ATree.Nodes[N].Children := nil;
  Inc(ATree.Count);
  if AParent >= 0 then
  begin
    N := System.Length(ATree.Nodes[AParent].Children);
    System.SetLength(ATree.Nodes[AParent].Children, N + 1);
    ATree.Nodes[AParent].Children[N] := ATree.Count - 1;
  end;
  Result := ATree.Count - 1;
end;

function SameUri(const A, B: string): Boolean;
begin
  if (A = '') or (B = '') then
    Exit(A = B);
  Result := LowerCase(A) = LowerCase(B);
end;

{ 递归吸收 DocumentSymbol[]（有 children）。 }
procedure CollectDocSymbols(const AArr: TJsonValue; const AOpenUri: string;
  ADepth, AParent: Integer; var ATree: TEditorLspSymbolTree);
var
  N, K: UInt32;
  Item, LCursor, LRange, LSel: TJsonValue;
  LName, LDetail: string;
  LKind: Integer;
  LSL, LSC, LEL, LEC: Integer;
  LIdx: Integer;
begin
  if not AArr.IsArray then
    Exit;
  if ADepth > kEditorLspSymbolsMaxDepth then
  begin
    ATree.Truncated := True;
    Exit;
  end;
  N := AArr.ArrayLen;
  { core 单源：ArrayGet(I) 每步从表头走 → index 循环 O(n^2)；
    ArrayFirst/ArrayNext 每步只走一条兄弟链 → O(n)。4096 节点实测
    2276ms/20 次，换游标后按 #3/#10 同款收敛。 }
  LCursor := AArr.ArrayFirst;
  K := 0;
  while (K < N) and LCursor.IsValid do
  try
    Item := LCursor;
    if ATree.Count >= kEditorLspSymbolsMax then
    begin
      ATree.Truncated := True;
      Exit;
    end;
    if not Item.IsObject then
      Continue;
    { SymbolInformation 形（location）不属本分支。 }
    if Item.ObjectHas('location') and (not Item.ObjectHas('selectionRange')) then
      Continue;
    LName := '';
    LDetail := '';
    LKind := 0;
    if Item.ObjectHas('name') then
      LName := JsonStr(Item.ObjectGet('name'));
    if Item.ObjectHas('detail') then
      LDetail := JsonStr(Item.ObjectGet('detail'));
    if Item.ObjectHas('kind') then
      LKind := ClampLspCoord(Item.ObjectGet('kind'));
    { 起点用 selectionRange（标识符本身），终点用 range（整个符号体）。 }
    LSL := 0;
    LSC := 0;
    LEL := 0;
    LEC := 0;
    { 无任何位置信息（既无 selectionRange 也无 range）的节点不可跳转、
      无法做 breadcrumb 判定，直接丢弃（不生成 0:0 假节点）。 }
    if (not Item.ObjectHas('selectionRange')) and
      (not Item.ObjectHas('range')) then
      Continue;

    { 起点：selectionRange.start（标识符本身）；终点：range.end（整个符号体，
      用于「光标是否在内」判定）。两者缺一时退化到另一者。 }
    if Item.ObjectHas('selectionRange') then
    begin
      LSel := Item.ObjectGet('selectionRange');
      ReadRange(LSel, LSL, LSC, LEL, LEC);
    end;
    if Item.ObjectHas('range') then
    begin
      LRange := Item.ObjectGet('range');
      ReadRange(LRange, LSL, LSC, LEL, LEC);
      if Item.ObjectHas('selectionRange') then
      begin
        { 起点回到 selectionRange（range 起点常含前置注释/attribute）。 }
        LSel := Item.ObjectGet('selectionRange');
        ReadRange(LSel, LSL, LSC, LEL, LEC);
        { 终点保持 range 的 end。 }
        ReadRange(LRange, LSL, LSC, LEL, LEC);
        LSL := 0;
        LSC := 0;
        if LSel.ObjectHas('start') then
        begin
          if LSel.ObjectGet('start').IsObject then
          begin
            if LSel.ObjectGet('start').ObjectHas('line') then
              LSL := ClampLspCoord(LSel.ObjectGet('start').ObjectGet('line'));
            if LSel.ObjectGet('start').ObjectHas('character') then
              LSC := ClampLspCoord(
                LSel.ObjectGet('start').ObjectGet('character'));
          end;
        end;
      end;
    end;

    LIdx := AddNode(ATree, LName, LDetail, LKind, LSL, LSC, LEL, LEC,
      ADepth, AParent);
    if LIdx < 0 then
      Exit;
    if Item.ObjectHas('children') then
      CollectDocSymbols(Item.ObjectGet('children'), AOpenUri, ADepth + 1, LIdx,
        ATree);
  finally
    Inc(K);
    LCursor := LCursor.ArrayNext;
  end;
end;

{ 吸收 SymbolInformation[]（扁平，有 location.uri）。 }
procedure CollectSymbolInfos(const AArr: TJsonValue; const AOpenUri: string;
  var ATree: TEditorLspSymbolTree);
var
  N, K: UInt32;
  Item, LCursor, LLoc, LRange: TJsonValue;
  LName, LUri, LContainer: string;
  LKind, LSL, LSC, LEL, LEC: Integer;
begin
  if not AArr.IsArray then
    Exit;
  N := AArr.ArrayLen;
  { core 单源：ArrayGet(I) 每步从表头走 → index 循环 O(n^2)；
    ArrayFirst/ArrayNext 每步只走一条兄弟链 → O(n)。4096 节点实测
    2276ms/20 次，换游标后按 #3/#10 同款收敛。 }
  LCursor := AArr.ArrayFirst;
  K := 0;
  while (K < N) and LCursor.IsValid do
  try
    Item := LCursor;
    if ATree.Count >= kEditorLspSymbolsMax then
    begin
      ATree.Truncated := True;
      Exit;
    end;
    if not Item.IsObject then
      Continue;
    if not Item.ObjectHas('location') then
      Continue;
    LLoc := Item.ObjectGet('location');
    if not LLoc.IsObject then
      Continue;
    LUri := '';
    if LLoc.ObjectHas('uri') then
      LUri := JsonStr(LLoc.ObjectGet('uri'));
    { 异文件符号不属本文件 outline。 }
    if not SameUri(LUri, AOpenUri) then
      Continue;
    LName := '';
    LContainer := '';
    LKind := 0;
    if Item.ObjectHas('name') then
      LName := JsonStr(Item.ObjectGet('name'));
    if Item.ObjectHas('containerName') then
      LContainer := JsonStr(Item.ObjectGet('containerName'));
    if Item.ObjectHas('kind') then
      LKind := ClampLspCoord(Item.ObjectGet('kind'));
    LSL := 0;
    LSC := 0;
    LEL := 0;
    LEC := 0;
    if LLoc.ObjectHas('range') then
    begin
      LRange := LLoc.ObjectGet('range');
      ReadRange(LRange, LSL, LSC, LEL, LEC);
    end;
    if AddNode(ATree, LName, '', LKind, LSL, LSC, LEL, LEC, 0, -1) >= 0 then
      ATree.Nodes[ATree.Count - 1].ContainerName := LContainer;
  finally
    Inc(K);
    LCursor := LCursor.ArrayNext;
  end;
end;

function LspParseDocumentSymbols(const AResultJson, AOpenUri: string;
  out ATree: TEditorLspSymbolTree): Boolean;
var
  LDoc: IJsonDocument;
  LRoot, LArr: TJsonValue;
  LI, LN: Integer;
begin
  ResetTree(ATree);
  Result := False;
  if AResultJson = '' then
    Exit;
  LDoc := JsonParse(AResultJson);
  { 裸数组（生产路径）与对象（包裹形/错误形）都要放行；只在解析失败或根既
    非数组也非对象时退出。原实现只放行 IsObject，导致裸数组在这里就被拒——
    这正是 `cap-symbols` 端到端实测到的失败点。 }
  if LDoc.HasError then
    Exit;
  if (not LDoc.Root.IsObject) and (not LDoc.Root.IsArray) then
    Exit;
  LRoot := LDoc.Root;
  if LRoot.IsObject and LRoot.ObjectHas('error') then
    Exit;
  { T6.3 L7c 集成缺陷修正：本叶原来只接受 `result` 包裹形，但生产路径经
    `IEditorLspPort.TryTakeResponse` 拿到的是**裸 ResultJson**（bridge 已解包
    信封）。两者都必须支持——否则 outline 在生产路径上永远解析失败（门测
    `cap-symbols` 已实测到此）。裸数组直接吃；包裹形取内层。 }
  if LRoot.IsArray then
    LArr := LRoot
  else if LRoot.IsObject and LRoot.ObjectHas('result') then
  begin
    LArr := LRoot.ObjectGet('result');
    if not LArr.IsArray then
      Exit;
  end
  else
    Exit;
  LN := Integer(LArr.ArrayLen);
  if LN = 0 then
    Exit;

  { 先按 DocumentSymbol 吸（有 selectionRange 的才进）；再按 SymbolInformation
    吸（location 形）。混合数组两遍都跑，天然分流。 }
  CollectDocSymbols(LArr, AOpenUri, 0, -1, ATree);
  CollectSymbolInfos(LArr, AOpenUri, ATree);

  if ATree.Count = 0 then
    Exit;

  { Roots：Depth=0 的下标（按 Nodes 原序 = 出现顺序）。 }
  LN := 0;
  for LI := 0 to ATree.Count - 1 do
    if ATree.Nodes[LI].Depth = 0 then
    begin
      System.SetLength(ATree.Roots, LN + 1);
      ATree.Roots[LN] := LI;
      Inc(LN);
    end;

  { FlatOnly：全部 Depth=0 且无 children → 服务器只给 SymbolInformation。 }
  ATree.FlatOnly := True;
  for LI := 0 to ATree.Count - 1 do
    if (ATree.Nodes[LI].Depth > 0) or
      (System.Length(ATree.Nodes[LI].Children) > 0) then
    begin
      ATree.FlatOnly := False;
      Break;
    end;

  Result := True;
end;

function EditorLspSymbolsVisible(const ATree: TEditorLspSymbolTree): Boolean;
begin
  Result := ATree.Count > 0;
end;

function EditorLspSymbolText(const ATree: TEditorLspSymbolTree;
  AIndex: Integer; const ASep: string): string;
begin
  Result := '';
  if (AIndex < 0) or (AIndex >= ATree.Count) then
    Exit;
  Result := ATree.Nodes[AIndex].Name;
  if ATree.Nodes[AIndex].Detail <> '' then
    Result := Result + ASep + ATree.Nodes[AIndex].Detail;
end;

{ 判断光标是否落在节点区间内。[start, end] 闭区间，跨行按行比较。
  纯 SymbolInformation（EndLine=StartLine 且 EndChar=StartChar 时）退化为
  「同行且列 ≥ 起点」，避免零宽节点永不命中。 }
function ContainsPosition(const ANode: TEditorLspSymbol;
  ALine, ACharacter: Integer): Boolean;
begin
  Result := False;
  if (ALine < ANode.Line) or (ALine > ANode.EndLine) then
    Exit;
  if (ALine = ANode.Line) and (ACharacter < ANode.Character) then
    Exit;
  { 零宽节点（SymbolInformation 常见：range 起点=终点）：只有同行时才可能
    命中，且不再用 EndCharacter 上限（否则恰好落在起点也判 miss）。 }
  if (ANode.EndLine = ANode.Line) and
    (ANode.EndCharacter = ANode.Character) then
  begin
    Result := ALine = ANode.Line;
    Exit;
  end;
  if (ALine = ANode.EndLine) and (ACharacter > ANode.EndCharacter) then
    Exit;
  Result := True;
end;

function EditorLspSymbolPathAt(const ATree: TEditorLspSymbolTree;
  ALine, ACharacter: Integer): TEditorLspIndexArray;
var
  LI, LBest, LDepth, LCur: Integer;
  LPath: TEditorLspIndexArray;
  N: Integer;
begin
  Result := nil;
  if ATree.Count = 0 then
    Exit;
  { 最深命中（Depth 最大；同深度取范围更小者——用行跨度近似）。 }
  LBest := -1;
  LDepth := -1;
  for LI := 0 to ATree.Count - 1 do
    if ContainsPosition(ATree.Nodes[LI], ALine, ACharacter) then
      if (ATree.Nodes[LI].Depth > LDepth) or
        ((ATree.Nodes[LI].Depth = LDepth) and (LBest >= 0) and
         ((ATree.Nodes[LI].EndLine - ATree.Nodes[LI].Line) <
          (ATree.Nodes[LBest].EndLine - ATree.Nodes[LBest].Line))) then
      begin
        LBest := LI;
        LDepth := ATree.Nodes[LI].Depth;
      end;
  if LBest < 0 then
    Exit;

  { 回溯 Parent 链（含自身），再反转成顶层在前。 }
  N := 0;
  LCur := LBest;
  while LCur >= 0 do
  begin
    System.SetLength(LPath, N + 1);
    LPath[N] := LCur;
    Inc(N);
    LCur := ATree.Nodes[LCur].Parent;
  end;
  System.SetLength(Result, N);
  for LI := 0 to N - 1 do
    Result[LI] := LPath[N - 1 - LI];
end;

function EditorLspBreadcrumbText(const ATree: TEditorLspSymbolTree;
  const APath: TEditorLspIndexArray; const ASep: string): string;
var
  LI: Integer;
begin
  Result := '';
  for LI := 0 to System.High(APath) do
  begin
    if LI > 0 then
      Result := Result + ASep;
    Result := Result + EditorLspSymbolText(ATree, APath[LI], ' ');
  end;
end;

function MatchesFilter(const ANode: TEditorLspSymbol; const AFilter: string):
  Boolean;
begin
  if AFilter = '' then
    Exit(True);
  Result := Pos(LowerCase(AFilter), LowerCase(ANode.Name)) = 1;
end;

function EditorLspSymbolsFiltered(const ATree: TEditorLspSymbolTree;
  const AFilter: string): TEditorLspIndexArray;
var
  LI, N: Integer;
  LVisible: array of Boolean;
begin
  Result := nil;
  if ATree.Count = 0 then
    Exit;
  if AFilter = '' then
  begin
    System.SetLength(Result, ATree.Count);
    for LI := 0 to ATree.Count - 1 do
      Result[LI] := LI;
    Exit;
  end;

  { 命中或其任一后代命中 → 可见（保留祖先，树不断链）。 }
  System.SetLength(LVisible, ATree.Count);
  for LI := 0 to ATree.Count - 1 do
    LVisible[LI] := False;
  for LI := 0 to ATree.Count - 1 do
    if MatchesFilter(ATree.Nodes[LI], AFilter) then
    begin
      N := LI;
      while (N >= 0) and (not LVisible[N]) do
      begin
        LVisible[N] := True;
        N := ATree.Nodes[N].Parent;
      end;
    end;

  N := 0;
  for LI := 0 to ATree.Count - 1 do
    if LVisible[LI] then
    begin
      System.SetLength(Result, N + 1);
      Result[N] := LI;
      Inc(N);
    end;
end;

end.
