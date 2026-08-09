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
  T.Test('summary', @TestSummary);
  T.Test('fold viewport', @TestTreeFoldViewport);
  if not T.Run then
    Halt(1);
end.
