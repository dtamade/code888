{ S45h —— 消息树折叠编排（组合面）：视口首行块折叠切换 / 子树末块 /
  首行根 Id / 根折叠切换 / 持久化 Id 表投影与恢复。

  归属：从 `code888.tui.session` 搬出的 **S41 折叠编排**面（原拆分方案表
    刀 6 的 E 簇）。刀 5（S45g）把有自持态的三块先搬走，本单元是同簇里
    剩下的无自持编排——三处「切完折叠统一作废滞留手」的调用点收在这里，
    是该簇唯一值得独立打开修改的理由。

  持有什么：**什么都不持**。折叠集合的真源在 reducer（`FState.Fold.Tree`），
    响应树在会话侧（每帧整体重投影的 record，故按字段地址借），跟随锚点
    与渲染器都是借用不转移所有权。
  不持有什么：折叠判据（哪些块可折、根↔块的映射、陈旧 Id 有效性过滤）——
    全在 `code888.tui.session.view` 的纯函数与 `code888.tui.tree` 里，本
    单元不复制；reducer 派发窄口由会话侧注入，本单元不自己发消息。

  纯度：本单元只做编排（查当前 → 发动作 → 反相 / 拷贝投影 / 过滤落回），
    三类决策各留原单源——块↔根映射在 `TResponseTree.RootOf`，子树末块扫描
    是本单元唯一的纯扫描（无第二处实现），陈旧 Id 过滤在
    `code888.tui.tree.FilterExistingRootIds`。
}
unit code888.tui.session.fold;

interface

uses
  nextpas.core.base,
  code888.tui.app,
  code888.tui.session.state,
  code888.tui.session.view;

type
  PTuiState = ^TTuiState;
  TSessionResponseTree = code888.tui.session.view.TSessionResponseTree;
  { 响应树是 SetSnapshot 每帧整体重投影的 record——按值拷会永远停在旧树，
    故子单元一律按字段地址借。 }
  PTSessionResponseTree = ^TSessionResponseTree;
  TSessionFollowAnchor = code888.tui.session.state.TSessionFollowAnchor;
  { 跟随锚点同样每帧被 reducer 回写（SessionFollowInvalidate 是写面）——
    借地址，写回落在会话侧那一份。 }
  PTSessionFollowAnchor = ^TSessionFollowAnchor;
  TSessionRootIds = code888.tui.session.view.TSessionRootIds;
  TSessionRenderer = code888.tui.session.view.TSessionRenderer;

  { 视口首行块索引窄口（指针侧/模态侧共用同一单源；折叠入口按它定位块）。 }
  TBlockIndexFn = function: Integer of object;
  { 折叠动作派发窄口（→ 会话侧 ApplyMsg：折叠态真源在 reducer，本单元
    不自己动 `FState.Fold.Tree`，只发消息）。 }
  TDispatchMsgFn = function(const AMsg: TTuiMsg;
    out AEffects: array of TTuiEffect): Integer of object;

  TFoldCtl = class
  public
    constructor Create(AState: PTuiState; ATree: PTSessionResponseTree;
      ARenderer: TSessionRenderer; AFollow: PTSessionFollowAnchor;
      ABlockIndex: TBlockIndexFn; ADispatch: TDispatchMsgFn);
    destructor Destroy; override;

    { 切换视口首行块的折叠状态（S12 展开交互入口） }
    function ToggleFoldAtRow0: Boolean;
    function SubtreeLastBlock(ARoot: Integer): Integer;
    function RootIdAtRow0: string;
    { 返回切换后的折叠态：先查当前 → 动作 → 反相 }
    function FoldRoot(AId: string): Boolean;
    { S41 折叠持久化投影：拷贝 FoldTree（返回新数组；调用方修改不影响 State） }
    function FoldTreeIds: TSessionRootIds;
    { S41 折叠恢复：替换语义（非合并）——按当前树过滤陈旧 Id 后整体落回；
      空输入/全陈旧 → 清空（/new 换绑后旧会话折叠不再残留） }
    procedure RestoreFoldIds(const AIds: array of string);

  private
    FState: PTuiState;
    FTree: PTSessionResponseTree;
    FRenderer: TSessionRenderer;
    PFollow: PTSessionFollowAnchor;
    FBlockIndex: TBlockIndexFn;
    FDispatch: TDispatchMsgFn;

    { S46 P1-1：折叠改请求窗几何 → 滞留手动作废（渲染器 + 跟随锚点）。
      四个切换/恢复动作共用这一个调用点。 }
    procedure InvalidateAfterFold;
  end;

implementation

uses
  nextpas.core.text.conv,
  code888.tui.tree;

constructor TFoldCtl.Create(AState: PTuiState; ATree: PTSessionResponseTree;
  ARenderer: TSessionRenderer; AFollow: PTSessionFollowAnchor;
  ABlockIndex: TBlockIndexFn; ADispatch: TDispatchMsgFn);
begin
  inherited Create;
  FState := AState;
  FTree := ATree;
  FRenderer := ARenderer;
  PFollow := AFollow;
  FBlockIndex := ABlockIndex;
  FDispatch := ADispatch;
end;

destructor TFoldCtl.Destroy;
begin
  inherited Destroy;
end;

procedure TFoldCtl.InvalidateAfterFold;
begin
  { S46 P1-1：fold 改请求窗几何 → 滞留手动作废，未重渲前走旧路径回落内容；
    下帧 Render 刷新滞留；锚点重收敛 }
  if FRenderer <> nil then
    FRenderer.InvalidateLastView;
  SessionFollowInvalidate(PFollow^);   { S46 P1-1：几何变更作废（单源见 state） }
end;

function TFoldCtl.ToggleFoldAtRow0: Boolean;
var
  LIdx: Integer;
  Fx: array[0..3] of TTuiEffect;
begin
  LIdx := FBlockIndex();
  Result := LIdx >= 0;
  if Result then
    FDispatch(TuiMsgToggleFold(LIdx), Fx);
  InvalidateAfterFold;
end;

function TFoldCtl.SubtreeLastBlock(ARoot: Integer): Integer;
var
  LEnd: Integer;
begin
  Result := -1;
  if (ARoot < 0) or (ARoot >= System.Length(FTree^.Nodes)) then
    Exit;
  LEnd := ARoot + 1;
  while (LEnd < System.Length(FTree^.Nodes)) and
    (FTree^.Nodes[LEnd].Kind <> rkRoot) do
    Inc(LEnd);
  Result := FTree^.Nodes[LEnd - 1].BlockLast;
end;

function TFoldCtl.RootIdAtRow0: string;
var
  LIdx, LRoot: Integer;
begin
  Result := '';
  LIdx := FBlockIndex();
  if LIdx < 0 then
    Exit;
  LRoot := FTree^.RootOf(LIdx);
  if (LRoot >= 0) and (LRoot < System.Length(FTree^.Nodes)) then
    Result := FTree^.Nodes[LRoot].Id;
end;

function TFoldCtl.FoldRoot(AId: string): Boolean;
var
  LI: Integer;
  Fx: array[0..3] of TTuiEffect;
begin
  { 返回切换后的折叠态：先查当前 → 动作 → 反相 }
  Result := False;
  for LI := 0 to System.Length(FState^.Fold.Tree) - 1 do
    if FState^.Fold.Tree[LI] = AId then
      Result := True;
  FDispatch(TuiMsgToggleTreeFold(AId), Fx);
  Result := not Result;
  InvalidateAfterFold;
end;

function TFoldCtl.FoldTreeIds: TSessionRootIds;
var
  LI: Integer;
begin
  Result := nil;
  System.SetLength(Result, System.Length(FState^.Fold.Tree));
  for LI := 0 to System.Length(FState^.Fold.Tree) - 1 do
    Result[LI] := FState^.Fold.Tree[LI];
end;

procedure TFoldCtl.RestoreFoldIds(const AIds: array of string);
begin
  FState^.Fold.Tree := FilterExistingRootIds(FTree^, AIds);
  InvalidateAfterFold;
end;

end.
