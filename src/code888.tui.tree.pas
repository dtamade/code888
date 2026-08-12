unit code888.tui.tree;

{**
 * 消息响应树（TREE.md M13·S22）。
 *
 * 一条用户消息 → 其全部响应（思考/工具调用/工具结果/子代理/最终答复）的
 * 父子归属——派生索引结构：纯函数构建，协议/块流零改动。
 *
 * 数据源：TSessionSnapshot（不可变深快照）。节点块范围由
 * TScrollbackModel.MessageBlockCount 派生（分裂规则与块投影一致）。
 *}

{$mode objfpc}{$H+}
{$modeswitch advancedrecords}

interface

uses
  nextpas.core.text.conv,
  code888.protocol,
  code888.session,
  code888.tui.scrollback;

type
  { 折叠根 Id 集（S41：跨快照/会话恢复；与 app.FoldTree 同构） }
  TuiRootIdArray = array of string;

  { 节点角色 }
  TRespKind = (rkRoot, rkCommentary, rkTool, rkFinal);

  TResponseNode = record
    Id: string;                  { 消息 Id }
    Kind: TRespKind;             { 节点角色 }
    FirstLine: string;           { rkRoot：用户消息首行（摘要/模态显示） }
    ToolName: string;            { rkTool：工具名（call id 配对）；隐式根：『… 续』 }
    Failed: Boolean;             { 消息级失败（rkTool：工具结果 !Ok） }
    TokensOut: Int64;            { 消息 token 用度（Budget.TokensUsed） }
    BlockFirst, BlockLast: Integer;  { 块流线性范围 [first, last] }
  end;

  TResponseTree = record
    Nodes: array of TResponseNode;     { 按块序排列（BlockFirst 单调） }
    RootIndex: array of Integer;       { 根节点在 Nodes 的下标（块序） }
    function RootOf(ABlockIndex: Integer): Integer;   { 块 → 根（Nodes 下标；-1 = 无） }
    function SubtreeOf(ARoot: Integer; out V: array of Integer): Integer; { 子树节点下标集 }
    function Summary(ARoot: Integer): string;  { 折叠摘要（1 行，树级折叠文本） }
    function NodeCount: Integer;
    function RootCount: Integer;
  end;

{ 构建（纯函数）：用户消息 → 新根；assistant final → rkFinal；
  其余 assistant → rkCommentary；mrTool → rkTool（call id 配对名字）；
  快照以响应开头（续跑加载）→ 合成隐式根 }
function TuiBuildTree(const ASnap: TSessionSnapshot): TResponseTree;

{ 子树首个失败工具节点（Nodes 下标；TREE.md §3.3 错误路径导航用；
  [ARoot, 下一根) 内第一个 Kind=rkTool 且 Failed 的节点；无 → -1） }
function FirstFailedTool(const ATree: TResponseTree; ARoot: Integer): Integer;

{ S41 折叠恢复辅助：按树过滤折叠根 Id 集（保序去重、剔陈旧/空串；
  隐式根同为 rkRoot 参与匹配） }
function FilterExistingRootIds(const ATree: TResponseTree;
  const AIds: array of string): TuiRootIdArray;

implementation

{ 子树区间内任一节点 Failed（根 + 后代；折叠摘要 ✗ 标记） }
function LSubtreeFailed(const ATree: TResponseTree; ARoot: Integer): Boolean;var
  LI: Integer;
  LEnd: Integer;
begin
  Result := False;
  if (ARoot < 0) or (ARoot >= System.Length(ATree.Nodes)) then
    Exit;
  LEnd := ARoot + 1;
  while (LEnd < System.Length(ATree.Nodes)) and
    (ATree.Nodes[LEnd].Kind <> rkRoot) do
    Inc(LEnd);
  for LI := ARoot to LEnd - 1 do
    if ATree.Nodes[LI].Failed then
      Exit(True);
end;

function LSubtreeTokenSum(const ATree: TResponseTree; ARoot: Integer): Int64;
var
  LI: Integer;
  LEnd: Integer;
begin
  Result := 0;
  if (ARoot < 0) or (ARoot >= System.Length(ATree.Nodes)) then
    Exit;
  LEnd := ARoot + 1;
  while (LEnd < System.Length(ATree.Nodes)) and
    (ATree.Nodes[LEnd].Kind <> rkRoot) do
    Inc(LEnd);
  for LI := ARoot to LEnd - 1 do
    Inc(Result, ATree.Nodes[LI].TokensOut);
end;

{ 工具调用 id → 名字 配对表（assistant pkToolUse 全扫一次） }
type
  TToolCallPair = record
    Id: string;
    Name: string;
  end;

function LCollectToolCalls(const ASnap: TSessionSnapshot;
  out ACalls: array of TToolCallPair): Integer;
var
  LI, LJ: Integer;
  LUse: TToolCallArray;
begin
  Result := 0;
  for LI := 0 to System.Length(ASnap.Messages) - 1 do
  begin
    LUse := CollectToolUses(ASnap.Messages[LI]);
    for LJ := 0 to System.Length(LUse) - 1 do
      if Result < System.Length(ACalls) then
      begin
        ACalls[Result].Id := LUse[LJ].Id;
        ACalls[Result].Name := LUse[LJ].Name;
        Inc(Result);
      end;
  end;
end;

function TuiBuildTree(const ASnap: TSessionSnapshot): TResponseTree;
var
  LI, LJ: Integer;
  LNode: TResponseNode;
  LBlock: Integer;
  LCur: Integer;
  LCalls: array of TToolCallPair;
  LCallN: Integer;
  LImplicit: Boolean;
  LUse: TToolResultArray;
  LCallId: string;
begin
  Result := Default(TResponseTree);
  LBlock := 0;
  LCur := -1;
  LImplicit := False;
  System.SetLength(LCalls, System.Length(ASnap.Messages) * 8);
  LCallN := LCollectToolCalls(ASnap, LCalls);

  for LI := 0 to System.Length(ASnap.Messages) - 1 do
  begin
    LNode := Default(TResponseNode);
    case ASnap.Messages[LI].Role of
      mrUser:
        LNode.Kind := rkRoot;
      mrAssistant:
        if ASnap.Messages[LI].Phase = mpFinalAnswer then
          LNode.Kind := rkFinal
        else
          LNode.Kind := rkCommentary;
      mrTool:
        begin
          LNode.Kind := rkTool;
          LUse := CollectToolResults(ASnap.Messages[LI]);
          if System.Length(LUse) > 0 then
          begin
            LNode.Failed := not LUse[0].Ok;
            LCallId := LUse[0].Id;
          end;
        end;
      else
        Continue;   { mrSystem 等不进树 }
    end;
    LNode.Id := ASnap.Messages[LI].Id;
    LNode.TokensOut := ASnap.Messages[LI].Budget.TokensUsed;
    if LNode.Kind = rkRoot then
      for LJ := 0 to System.Length(ASnap.Messages[LI].Parts) - 1 do
        if (ASnap.Messages[LI].Parts[LJ].Kind = pkText) and
          (ASnap.Messages[LI].Parts[LJ].Text <> '') then
        begin
          LNode.FirstLine := ASnap.Messages[LI].Parts[LJ].Text;
          if System.Length(LNode.FirstLine) > 40 then
            LNode.FirstLine := System.Copy(LNode.FirstLine, 1, 40) + '…';
          Break;
        end;
    LNode.BlockFirst := LBlock;
    LNode.BlockLast := LBlock + MessageBlockCount(ASnap.Messages[LI]) - 1;
    Inc(LBlock, MessageBlockCount(ASnap.Messages[LI]));

    if LNode.Kind = rkRoot then
      LCur := System.Length(Result.Nodes)
    else if LCur < 0 then
    begin
      { 快照以响应开头 → 合成隐式根（不占块，显示「… 续」） }
      LImplicit := True;
      LCur := System.Length(Result.Nodes);
      System.SetLength(Result.Nodes, LCur + 1);
      Result.Nodes[LCur].Id := LNode.Id;
      Result.Nodes[LCur].Kind := rkRoot;
      Result.Nodes[LCur].ToolName := '… 续';
      Result.Nodes[LCur].BlockFirst := LNode.BlockFirst;
      Result.Nodes[LCur].BlockLast := LNode.BlockFirst - 1;
      System.SetLength(Result.RootIndex, System.Length(Result.RootIndex) + 1);
      Result.RootIndex[System.Length(Result.RootIndex) - 1] := LCur;
    end;

    if LNode.Kind = rkTool then
    begin
      { call id 配对工具名（配对失败 → 显示 call id） }
      for LJ := 0 to LCallN - 1 do
        if LCalls[LJ].Id = LCallId then
        begin
          LNode.ToolName := LCalls[LJ].Name;
          Break;
        end;
      if LNode.ToolName = '' then
        LNode.ToolName := LCallId;
    end;

    if LNode.Kind = rkRoot then
    begin
      System.SetLength(Result.RootIndex, System.Length(Result.RootIndex) + 1);
      Result.RootIndex[System.Length(Result.RootIndex) - 1] :=
        System.Length(Result.Nodes);
    end;
    System.SetLength(Result.Nodes, System.Length(Result.Nodes) + 1);
    Result.Nodes[System.Length(Result.Nodes) - 1] := LNode;
  end;
end;

function TResponseTree.NodeCount: Integer;
begin
  Result := System.Length(Nodes);
end;

{ 子树首个失败工具节点（S39 错误路径导航）：[ARoot, 下一根) 内第一个
  rkTool 且 Failed；无失败/越界 → -1 }
function FirstFailedTool(const ATree: TResponseTree; ARoot: Integer): Integer;
var
  LI, LEnd: Integer;
begin
  Result := -1;
  if (ARoot < 0) or (ARoot >= System.Length(ATree.Nodes)) then
    Exit;
  LEnd := ARoot + 1;
  while (LEnd < System.Length(ATree.Nodes)) and
    (ATree.Nodes[LEnd].Kind <> rkRoot) do
    Inc(LEnd);
  for LI := ARoot + 1 to LEnd - 1 do
    if (ATree.Nodes[LI].Kind = rkTool) and ATree.Nodes[LI].Failed then
      Exit(LI);
end;

{ S41 折叠持久化辅助：按树过滤折叠根 Id 集——保留树中 rkRoot 存在的
  Id（含隐式根），保输入序、去重、剔空串/陈旧 Id。恢复时陈旧 Id 因
  跨快照重建不再存在而自动失效；调用方（session.RestoreFoldIds）用
  替换语义落回 FoldTree。 }
function FilterExistingRootIds(const ATree: TResponseTree;
  const AIds: array of string): TuiRootIdArray;
var
  LI, LJ, LN: Integer;
  LFound: Boolean;
begin
  Result := nil;
  LN := 0;
  for LI := 0 to System.Length(AIds) - 1 do
  begin
    if AIds[LI] = '' then
      Continue;
    { 去重（线性；折叠集小）。for 结束后循环变量未定义（FPC），
      显式 found 标志判定。 }
    LFound := False;
    for LJ := 0 to LN - 1 do
      if Result[LJ] = AIds[LI] then
      begin
        LFound := True;
        Break;
      end;
    if LFound then
      Continue;
    { 树中是否有 rkRoot 携带该 Id }
    LFound := False;
    for LJ := 0 to System.Length(ATree.Nodes) - 1 do
      if (ATree.Nodes[LJ].Kind = rkRoot) and
        (ATree.Nodes[LJ].Id = AIds[LI]) then
      begin
        LFound := True;
        Break;
      end;
    if not LFound then
      Continue;
    System.SetLength(Result, LN + 1);
    Result[LN] := AIds[LI];
    Inc(LN);
  end;
end;

function TResponseTree.RootCount: Integer;
begin
  Result := System.Length(RootIndex);
end;

{ 块 → 根节点（Nodes 下标）：RootIndex 内 BlockFirst 单调 → 二分 }
function TResponseTree.RootOf(ABlockIndex: Integer): Integer;
var
  LLo, LHi, LMid: Integer;
begin
  Result := -1;
  if System.Length(RootIndex) = 0 then
    Exit;
  LLo := 0;
  LHi := System.Length(RootIndex) - 1;
  while LLo <= LHi do
  begin
    LMid := (LLo + LHi) div 2;
    if Nodes[RootIndex[LMid]].BlockFirst <= ABlockIndex then
    begin
      Result := RootIndex[LMid];
      LLo := LMid + 1;
    end
    else
      LHi := LMid - 1;
  end;
end;

{ 子树节点下标集（根 + 后代；按块序连续区间 [ARoot, 下一根)） }
function TResponseTree.SubtreeOf(ARoot: Integer;
  out V: array of Integer): Integer;
var
  LI, LEnd, LN: Integer;
begin
  Result := 0;
  if (ARoot < 0) or (ARoot >= System.Length(Nodes)) then
    Exit;
  LEnd := ARoot + 1;
  while (LEnd < System.Length(Nodes)) and (Nodes[LEnd].Kind <> rkRoot) do
    Inc(LEnd);
  LN := 0;
  for LI := ARoot to LEnd - 1 do
  begin
    if LN < System.Length(V) then
      V[LN] := LI;
    Inc(LN);
  end;
  Result := LN;
end;

{ 折叠摘要（1 行）：❯ <用户首行> · N 响应 · tok · ✗（Enter 展开） }
function TResponseTree.Summary(ARoot: Integer): string;
var
  LMsg: string;
  LSub: Integer;
  LToks: Int64;
  LEmpty: array of Integer;
begin
  if (ARoot < 0) or (ARoot >= System.Length(Nodes)) then
    Exit('');
  LMsg := '';
  if Nodes[ARoot].Kind = rkRoot then
    LMsg := Nodes[ARoot].FirstLine;
  if LMsg = '' then
  begin
    LMsg := Nodes[ARoot].Id;
    if Nodes[ARoot].ToolName <> '' then
      LMsg := Nodes[ARoot].ToolName;   { 隐式根：显示「… 续」 }
  end;
  if LMsg = '' then
    LMsg := '…';
  if System.Length(LMsg) > 40 then
    LMsg := System.Copy(LMsg, 1, 40) + '…';
  LSub := 0;
  if (ARoot + 1 < System.Length(Nodes)) and
    (Nodes[ARoot + 1].Kind <> rkRoot) then
  begin
    LEmpty := nil;
    LSub := SubtreeOf(ARoot, LEmpty);
  end;
  Result := '❯ ' + LMsg;
  if LSub > 0 then
    Result := Result + ' · ' + IntToStr(LSub) + ' 响应';
  LToks := LSubtreeTokenSum(Self, ARoot);
  if LToks > 0 then
    Result := Result + ' · ' + IntToStr(LToks) + ' tok';
  if LSubtreeFailed(Self, ARoot) then
    Result := Result + ' · ✗';
  Result := Result + '（Enter 展开）';
end;

end.
