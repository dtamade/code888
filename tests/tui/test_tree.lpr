{ M13 S22 门测：消息响应树（TREE.md §1/§2/§6）——TuiBuildTree 归属规则
  （多根/隐式根/工具配对/失败标记）、RootOf 二分、SubtreeOf、Summary；
  树级折叠视口映射（1 行摘要/展开恢复）。模态动作载荷（拷贝/导出）见
  test_session.lpr（session 集成断言）。 }
program test_tree;
{$mode objfpc}{$H+}
uses
  nextpas.core.test,
  nextpas.core.tui.base,
  nextpas.core.tui.buffer,
  nextpas.core.tui.cell,
  nextpas.core.text.conv,
  code888.protocol,
  code888.session,
  code888.tui.scrollback,
  code888.tui.selection,
  code888.tui.tree;

var
  T: TTestSuite;

function Msg(ARole: TMessageRole; AId: string): TMessage;
begin
  Result := Default(TMessage);
  Result.Id := AId;
  Result.Role := ARole;
end;

function MsgFinal(AId: string): TMessage;
begin
  Result := Msg(mrAssistant, AId);
  Result.Phase := mpFinalAnswer;
end;

function MsgWithText(ARole: TMessageRole; AId, AText: string): TMessage;
begin
  Result := Msg(ARole, AId);
  SetLength(Result.Parts, 1);
  Result.Parts[0] := MakeTextPart(AText);
end;

function MsgToolUse(AId: string; ACallId, AName: string): TMessage;
var
  C: TToolCall;
begin
  Result := Msg(mrAssistant, AId);
  C := Default(TToolCall);
  C.Id := ACallId;
  C.Name := AName;
  SetLength(Result.Parts, 1);
  Result.Parts[0] := MakeToolUsePart(C);
end;

function MsgToolResult(AId: string; ACallId: string; AOk: Boolean): TMessage;
var
  R: TToolResult;
begin
  Result := Msg(mrTool, AId);
  R := Default(TToolResult);
  R.Id := ACallId;
  R.Ok := AOk;
  R.BodyKind := trbText;
  R.Text := 'out';
  SetLength(Result.Parts, 1);
  Result.Parts[0] := MakeToolResultPart(R);
end;

function Snap(AMsgs: array of TMessage): TSessionSnapshot;
var
  I: Integer;
begin
  Result := Default(TSessionSnapshot);
  SetLength(Result.Messages, System.Length(AMsgs));
  for I := 0 to System.Length(AMsgs) - 1 do
    Result.Messages[I] := AMsgs[I];
end;

{ 场景：user → commentary → tool_use → tool_result → final }
function FullSnap: TSessionSnapshot;
var
  A: array of TMessage;
begin
  SetLength(A, 5);
  A[0] := MsgWithText(mrUser, 'u1', '请修复 bug');
  A[1] := MsgWithText(mrAssistant, 'a1', '我来看');
  A[2] := MsgToolUse('a2', 'call-1', 'bash');
  A[3] := MsgToolResult('t1', 'call-1', True);
  A[4] := MsgFinal('a3');
  Result := Snap(A);
end;

procedure TestOwnership;
var
  TR: TResponseTree;
begin
  TR := TuiBuildTree(FullSnap);
  CheckEqual(5, TR.NodeCount, 'root+4 resp');
  CheckEqual(1, TR.RootCount, '1 root');
  CheckTrue(TR.Nodes[0].Kind = rkRoot, 'node0 root');
  CheckTrue(TR.Nodes[1].Kind = rkCommentary, 'node1 commentary');
  CheckTrue(TR.Nodes[2].Kind = rkCommentary, 'node2 assistant tooluse');
  CheckTrue(TR.Nodes[3].Kind = rkTool, 'node3 tool result');
  CheckTrue(TR.Nodes[4].Kind = rkFinal, 'node4 final');
  CheckEqual('bash', TR.Nodes[3].ToolName, 'tool paired name');
  CheckTrue(not TR.Nodes[3].Failed, 'ok result not failed');
end;

procedure TestBlockSpans;
var
  TR: TResponseTree;
  I: Integer;
begin
  TR := TuiBuildTree(FullSnap);
  { 块序：u1(1) a1(1) a2:use→3(toolcall+agent+toolcall?) } 
  { assistant with 1 tool_use → 3 块；root 覆盖 [0,0]；a2 覆盖 [2,4] }
  CheckEqual(0, TR.Nodes[0].BlockFirst, 'root first');
  CheckEqual(0, TR.Nodes[0].BlockLast, 'root last');
  CheckEqual(2, TR.Nodes[2].BlockFirst, 'tooluse block first');
  CheckEqual(2, TR.Nodes[2].BlockLast, 'tooluse single block');
  CheckEqual(3, TR.Nodes[3].BlockFirst, 'toolresult block first');
  CheckTrue(TR.Nodes[1].BlockFirst = 1, 'commentary block first');
  for I := 0 to TR.NodeCount - 1 do
    if I > 0 then
      CheckTrue(TR.Nodes[I].BlockFirst >= TR.Nodes[I - 1].BlockFirst,
        'block first monotonic');
end;

procedure TestRootOf;
var
  TR: TResponseTree;
  A: array of TMessage;
begin
  TR := TuiBuildTree(FullSnap);
  CheckEqual(0, TR.RootOf(0), 'rootof block0');
  CheckEqual(0, TR.RootOf(4), 'rootof last');
  { 多根：u2 起新根 }
  A := FullSnap.Messages;
  SetLength(A, System.Length(A) + 1);
  A[System.Length(A) - 1] := MsgWithText(mrUser, 'u2', '再来');
  TR := TuiBuildTree(Snap(A));
  CheckEqual(2, TR.RootCount, '2 roots');
  CheckEqual(5, TR.RootOf(9), 'rootof after second root');
end;

procedure TestImplicitRoot;
var
  TR: TResponseTree;
begin
  TR := TuiBuildTree(Snap([MsgWithText(mrAssistant, 'a1', '续跑'), MsgFinal('a2')]));
  CheckEqual(1, TR.RootCount, 'implicit root');
  CheckTrue(TR.Nodes[0].Kind = rkRoot, 'implicit is root');
  CheckEqual('… 续', TR.Nodes[0].ToolName, 'implicit label');
  CheckEqual(0, TR.RootOf(0), 'rootof implicit');
  CheckEqual(3, TR.NodeCount, 'implicit+2');
end;

procedure TestFailed;
var
  TR: TResponseTree;
  A: array of TMessage;
begin
  A := FullSnap.Messages;
  A[3] := MsgToolResult('t1', 'call-1', False);
  TR := TuiBuildTree(Snap(A));
  CheckTrue(TR.Nodes[3].Failed, 'fail result marked');
end;

{ S39：FirstFailedTool——子树首个失败工具（错误路径导航定位目标） }
procedure TestFirstFailedTool;
var
  TR: TResponseTree;
  A: array of TMessage;
begin
  { 无失败：全 ok 子树 → -1 }
  TR := TuiBuildTree(FullSnap);
  CheckEqual(-1, FirstFailedTool(TR, 0), 'ok subtree no fail');
  { 工具失败 → 定位到该节点 }
  A := FullSnap.Messages;
  A[3] := MsgToolResult('t1', 'call-1', False);
  TR := TuiBuildTree(Snap(A));
  CheckEqual(3, FirstFailedTool(TR, 0), 'first failed tool node');
  { 双根：根 1 全 ok → -1；根 2 含失败 → 该节点 }
  SetLength(A, 8);
  A[0] := MsgWithText(mrUser, 'u1', '第一问');
  A[1] := MsgToolUse('a1', 'call-a', 'bash');
  A[2] := MsgToolResult('t1', 'call-a', True);
  A[3] := MsgFinal('a2');
  A[4] := MsgWithText(mrUser, 'u2', '第二问');
  A[5] := MsgToolUse('a3', 'call-b', 'grep');
  A[6] := MsgToolResult('t2', 'call-b', False);
  A[7] := MsgFinal('a4');
  TR := TuiBuildTree(Snap(A));
  CheckEqual(-1, FirstFailedTool(TR, TR.RootIndex[0]), 'root1 no fail');
  CheckEqual(6, FirstFailedTool(TR, TR.RootIndex[1]), 'root2 fail node');
  { 越界/负数 → -1 }
  CheckEqual(-1, FirstFailedTool(TR, -1), 'negative root -1');
  CheckEqual(-1, FirstFailedTool(TR, TR.NodeCount), 'out of range -1');
end;

{ S41 折叠持久化辅助：按树过滤折叠根 Id 集（保留存在根、保序去重、
  剔陈旧/空串；隐式根亦 rkRoot 参与匹配） }
procedure TestFilterExistingRootIds;
var
  TR: TResponseTree;
  LGot, LIn: array of string;
  LEmpty: array of string;
  A: array of TMessage;
begin
  { 三根场景：保留/剔陈旧/保序 }
  SetLength(A, 6);
  A[0] := MsgWithText(mrUser, 'u1', '一');
  A[1] := MsgFinal('a1');
  A[2] := MsgWithText(mrUser, 'u2', '二');
  A[3] := MsgFinal('a2');
  A[4] := MsgWithText(mrUser, 'u3', '三');
  A[5] := MsgFinal('a3');
  TR := TuiBuildTree(Snap(A));
  CheckEqual(3, TR.RootCount, 'three roots');
  SetLength(LIn, 5);
  LIn[0] := 'u2';
  LIn[1] := 'nope';
  LIn[2] := 'u1';
  LIn[3] := 'u3';
  LIn[4] := 'nope2';
  LGot := FilterExistingRootIds(TR, LIn);
  CheckEqual(3, System.Length(LGot), 'stale ids dropped');
  CheckEqual('u2', LGot[0], 'input order kept 1');
  CheckEqual('u1', LGot[1], 'input order kept 2');
  CheckEqual('u3', LGot[2], 'input order kept 3');
  { 去重 }
  SetLength(LIn, 3);
  LIn[0] := 'u1';
  LIn[1] := 'u2';
  LIn[2] := 'u1';
  LGot := FilterExistingRootIds(TR, LIn);
  CheckEqual(2, System.Length(LGot), 'dups removed');
  CheckEqual('u1', LGot[0], 'dup first kept');
  CheckEqual('u2', LGot[1], 'dup second kept');
  { 空串剔除 + 空输入 }
  SetLength(LIn, 2);
  LIn[0] := '';
  LIn[1] := 'u1';
  LGot := FilterExistingRootIds(TR, LIn);
  CheckEqual(1, System.Length(LGot), 'empty string dropped');
  LGot := FilterExistingRootIds(TR, LEmpty);
  CheckEqual(0, System.Length(LGot), 'empty input yields empty');
  { 隐式根：仅 assistant 消息 → 合成根 Id = 消息 Id，可被保留 }
  SetLength(A, 1);
  A[0] := MsgWithText(mrAssistant, 'm1', 'hi');
  TR := TuiBuildTree(Snap(A));
  CheckEqual(1, TR.RootCount, 'implicit root built');
  SetLength(LIn, 2);
  LIn[0] := 'm1';
  LIn[1] := 'zzz';
  LGot := FilterExistingRootIds(TR, LIn);
  CheckEqual(1, System.Length(LGot), 'implicit root kept');
  CheckEqual('m1', LGot[0], 'implicit root id matches');
end;

procedure TestSummary;
var
  TR: TResponseTree;
begin
  TR := TuiBuildTree(FullSnap);
  CheckTrue(Pos('❯', TR.Summary(0)) = 1, 'summary prefix');
  CheckTrue(Pos('响应', TR.Summary(0)) > 0, 'summary count');
  CheckTrue(Pos('Enter 展开', TR.Summary(0)) > 0, 'summary hint');
end;

{ 树级折叠视口映射：FoldTree 派生 TreeSpans → ViewportLinesFold 1 行摘要 }
procedure TestTreeFoldViewport;
var
  M: TScrollbackModel;
  F: TScrollbackFoldOptions;
  V: array of TScrollbackViewLine;
  N: Integer;
begin
  M := TScrollbackModel.Create(FullSnap);
  M.SetWrapWidth(80);
  F := Default(TScrollbackFoldOptions);
  SetLength(F.TreeSpans, 1);
  F.TreeSpans[0].BlockFrom := 0;
  F.TreeSpans[0].BlockTo := 6;
  F.TreeSpans[0].Summary := '❯ 请修复 bug · 4 响应（Enter 展开）';
  SetLength(V, 64);
  N := M.ViewportLinesFold(0, 64, F, V, Default(TTextSelection));
  CheckEqual(1, N, 'folded viewport 1 line');
  CheckTrue(Pos('❯', V[0].Text) = 1, 'fold summary line');
  { 展开恢复：无 TreeSpans → 全量行 }
  F.TreeSpans := nil;
  N := M.ViewportLinesFold(0, 64, F, V, Default(TTextSelection));
  CheckTrue(N > 1, 'expanded viewport full');
  M.Free;
end;

begin
  T := TTestSuite.Create('code888.tui.tree');
  T.Test('ownership', @TestOwnership);
  T.Test('block spans', @TestBlockSpans);
  T.Test('rootof', @TestRootOf);
  T.Test('implicit root', @TestImplicitRoot);
  T.Test('failed', @TestFailed);
  T.Test('first failed tool', @TestFirstFailedTool);
  T.Test('filter existing root ids (S41)', @TestFilterExistingRootIds);
  T.Test('summary', @TestSummary);
  T.Test('fold viewport', @TestTreeFoldViewport);
  if not T.Run then
    Halt(1);
end.
