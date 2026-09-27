{ 刀 8（S45j）—— 折叠投影：折叠集合 → 渲染期折行 span。

  持有什么：`TSessionTreeSpanArray`（折叠 span 数组，折叠投影的产物）。折叠集合从形参传入，返回渲染期折行描述。
  不持有什么：消息/树的构建（经 `session.tree` / `session.mermaid` 窄口）、
    视口首行（由 `coord` 提供）。

  纯度：折行 span 的计算是本单元唯一实现；调用方（`frame` 视口渲染）只
    消费不重算。
}
unit code888.tui.session.view.fold;

interface

uses
  code888.session,
  code888.tui.port,
  code888.tui.scrollback.types,
  code888.tui.tree,
  nextpas.core.tui.color;

type

  TSessionTreeSpanArray = array of TTreeFoldSpan;

{ t17b：tree 构造窄口（session 不直引 tree 叶单元实现）。 }
function SessionViewBuildTree(const ASnap: TSessionSnapshot): TResponseTree;

{ t17b：mermaid 设置解析窄口（session 不直引 syntax 叶单元）。 }
function SessionViewParseMermaid(const AValue: string): TRenderMermaid;

{ D3 请求终态窄口（根失败/尾根活跃/其余完成；const 树零拷贝）。 }
function SessionViewRootReqState(const ATree: TResponseTree;
  ARootNode, ALastRoot: Integer; ATurnActive: Boolean): TReqSpanState;

{ S22 尾根查找纯函数（Nodes 末个 rkRoot；无 → -1；const 树零拷贝）。 }
function SessionViewLastRoot(const ATree: TResponseTree): Integer;

{ 折叠选项纯构造（行数/组上限 + 展开集；与 RenderViewport 旧内联逐字节一致）。 }
function SessionViewFoldOptions(const AExpanded: array of Int64): TScrollbackFoldOptions;

function SessionViewTreeFoldSpans(const ATree: TResponseTree;
  const AFoldIds: array of string; const ARootStates: array of TReqSpanState;
  ATurnActive: Boolean; ASummaryWidth: Integer): TSessionTreeSpanArray;

{ 边框行配对计数纯函数（未折叠根 ×2；窄屏缺失属近似，与旧内联一致）。 }
function SessionViewChromeRows(const ASpans: array of TTreeFoldSpan): Integer;

{ S22 折叠成员判定纯函数（id ∈ 折叠集；const 零拷贝）。 }
function SessionViewFoldContains(const AFoldIds: array of string;
  const AId: string): Boolean;

implementation

function SessionViewBuildTree(const ASnap: TSessionSnapshot): TResponseTree;
begin
  Result := TuiBuildTree(ASnap);
end;

function SessionViewParseMermaid(const AValue: string): TRenderMermaid;
begin
  Result := ParseRenderMermaid(AValue);
end;

function SessionViewRootReqState(const ATree: TResponseTree;
  ARootNode, ALastRoot: Integer; ATurnActive: Boolean): TReqSpanState;
begin
  if (ATree.Nodes[ARootNode].Failed) or
    (FirstFailedTool(ATree, ARootNode) >= 0) then
    Exit(rsFailed);
  if (ARootNode = ALastRoot) and ATurnActive then
    Exit(rsActive);
  Result := rsDone;
end;

function SessionViewLastRoot(const ATree: TResponseTree): Integer;
var
  LK: Integer;
begin
  Result := -1;
  for LK := 0 to System.Length(ATree.Nodes) - 1 do
    if ATree.Nodes[LK].Kind = rkRoot then
      Result := LK;
end;

function SessionViewFoldOptions(const AExpanded: array of Int64): TScrollbackFoldOptions;
var
  LI: Integer;
begin
  Result := Default(TScrollbackFoldOptions);
  Result.ToolResultRows := kFoldToolResultRows;
  Result.GroupMax := kFoldGroupMax;
  { 开放数组 → 动态数组逐元拷贝（FPC 开放数组不可整体赋值动态数组）。 }
  System.SetLength(Result.Expanded, System.Length(AExpanded));
  for LI := 0 to System.Length(AExpanded) - 1 do
    Result.Expanded[LI] := AExpanded[LI];
end;

function SessionViewTreeFoldSpans(const ATree: TResponseTree;
  const AFoldIds: array of string; const ARootStates: array of TReqSpanState;
  ATurnActive: Boolean; ASummaryWidth: Integer): TSessionTreeSpanArray;
var
  LK, LLastRoot, LEnd: Integer;
begin
  Result := nil;
  LLastRoot := SessionViewLastRoot(ATree);
  for LK := 0 to System.Length(ATree.Nodes) - 1 do
    if ATree.Nodes[LK].Kind = rkRoot then
    begin
      System.SetLength(Result, System.Length(Result) + 1);
      Result[System.Length(Result) - 1].BlockFrom :=
        ATree.Nodes[LK].BlockFirst;
      { 子树尾块：下一根前一节点 BlockLast（与会话 SubtreeLastBlock 同语义；
        零块根倒置区间 → Collapsed 恒真，永不展框）。 }
      LEnd := LK + 1;
      while (LEnd < System.Length(ATree.Nodes)) and
        (ATree.Nodes[LEnd].Kind <> rkRoot) do
        Inc(LEnd);
      Result[System.Length(Result) - 1].BlockTo :=
        ATree.Nodes[LEnd - 1].BlockLast;
      Result[System.Length(Result) - 1].Summary :=
        ATree.Summary(LK, ASummaryWidth);
      Result[System.Length(Result) - 1].Collapsed :=
        SessionViewFoldContains(AFoldIds, ATree.Nodes[LK].Id) or
        (Result[System.Length(Result) - 1].BlockTo <
          Result[System.Length(Result) - 1].BlockFrom);
      if (LK >= 0) and (LK < System.Length(ARootStates)) then
        Result[System.Length(Result) - 1].State := ARootStates[LK]
      else
        Result[System.Length(Result) - 1].State :=
          SessionViewRootReqState(ATree, LK, LLastRoot, ATurnActive);
    end;
end;

function SessionViewChromeRows(const ASpans: array of TTreeFoldSpan): Integer;
var
  LI: Integer;
begin
  Result := 0;
  for LI := 0 to System.Length(ASpans) - 1 do
    if not ASpans[LI].Collapsed then
      Inc(Result, 2);
end;

function SessionViewFoldContains(const AFoldIds: array of string;
  const AId: string): Boolean;
var
  LI: Integer;
begin
  Result := False;
  for LI := 0 to System.Length(AFoldIds) - 1 do
    if AFoldIds[LI] = AId then
      Exit(True);
end;

end.
