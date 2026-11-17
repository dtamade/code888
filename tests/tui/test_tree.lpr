{ M13 S22 门测：消息响应树（TREE.md §1/§2/§6）——TuiBuildTree 归属规则
  （多根/隐式根/工具配对/失败标记）、RootOf 二分、SubtreeOf、Summary；
  树级折叠视口映射（1 行摘要/展开恢复）；S46 请求窗边框（展开顶/底行/
  哨兵/行数/倒置区间/纯函数）。模态动作载荷（拷贝/导出）见
  test_session.lpr（session 集成断言）。 }
program test_tree;
{$mode objfpc}{$H+}
uses
  nextpas.core.test,
  nextpas.core.tui.base,
  nextpas.core.text.conv,
  nextpas.core.text.utf8,
  nextpas.core.text.width,
  code888.protocol,
  code888.session,
  code888.tui.scrollback.model,
  code888.tui.scrollback.types,
  code888.tui.scrollback.projection,
  code888.tui.scrollback.viewport,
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
  LSnap: TSessionSnapshot;
begin
  { t18a 单源：块区间经 projection.MessageBlockCount 派生（tree 仅依赖 projection/types 纯面，不依赖 Model/viewport 实现） }
  LSnap := FullSnap;
  TR := TuiBuildTree(LSnap);
  { 块序：u1(1) a1(1) a2(tool_use 仅 pkToolUse→1) t1(1) a3(空 final→0，倒置) }
  { a3 空 final 无块：BlockFirst=4 > BlockLast=3（倒置区间；S42 统计按 span 计 0） }
  CheckEqual(0, TR.Nodes[0].BlockFirst, 'root first');
  CheckEqual(0, TR.Nodes[0].BlockLast, 'root last');
  CheckEqual(2, TR.Nodes[2].BlockFirst, 'tooluse block first');
  CheckEqual(2, TR.Nodes[2].BlockLast, 'tooluse single block');
  CheckEqual(3, TR.Nodes[3].BlockFirst, 'toolresult block first');
  CheckEqual(4, TR.Nodes[4].BlockFirst, 'a3 inverted first');
  CheckEqual(3, TR.Nodes[4].BlockLast, 'a3 inverted last');
  CheckTrue(TR.Nodes[1].BlockFirst = 1, 'commentary block first');
  { 单源直证：树跨度 = projection 单源逐消息块数累加（u1=1+a1=1+a2=1+t1=1 → a3 首块=4） }
  CheckEqual(MessageBlockCount(LSnap.Messages[0]) +
    MessageBlockCount(LSnap.Messages[1]) +
    MessageBlockCount(LSnap.Messages[2]) +
    MessageBlockCount(LSnap.Messages[3]), TR.Nodes[4].BlockFirst,
    'projection single source');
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
  LEmpty := nil;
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

{ 树级折叠视口映射：FoldTree 派生 TreeSpans → ViewportLinesFold 1 行摘要；
  t18a：经 Model 薄编排 + viewport 单源（TreeSpans 纯面），tree 不直调 Model 实现 }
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
  F.TreeSpans[0].Collapsed := True;
  F.TreeSpans[0].State := rsDone;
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

{ S46 请求窗边框：展开 span → 顶/底边框行 + 内容；折叠/空 spans 行为不变 }
procedure TestReqWindowChrome;
var
  M: TScrollbackModel;
  F: TScrollbackFoldOptions;
  V: array of TScrollbackViewLine;
  N, NPlain, I, LBot: Integer;
begin
  M := TScrollbackModel.Create(FullSnap);
  M.SetWrapWidth(80);
  F := Default(TScrollbackFoldOptions);
  SetLength(F.TreeSpans, 1);
  F.TreeSpans[0].BlockFrom := 0;
  F.TreeSpans[0].BlockTo := 3;
  F.TreeSpans[0].Summary := '❯ 请修复 bug · 4 响应（Enter 展开）';
  F.TreeSpans[0].Collapsed := False;
  F.TreeSpans[0].State := rsFailed;
  SetLength(V, 128);
  N := M.ViewportLinesFold(0, 128, F, V, Default(TTextSelection));
  CheckTrue(N > 3, 'windowed more rows than folded');
  CheckTrue(Pos('╭', V[0].Text) = 1, 'top chrome opens');
  CheckTrue(Pos('✗', V[0].Text) > 0, 'failed glyph swapped');
  CheckEqual(kChromeLogicalLine, V[0].LogicalLine, 'top chrome sentinel');
  CheckEqual(0, V[0].BlockIndex, 'top chrome block');
  LBot := -1;
  for I := 1 to N - 1 do
    if (V[I].LogicalLine = kChromeLogicalLine) and (Pos('╰', V[I].Text) = 1) then
      LBot := I;
  CheckTrue(LBot > 0, 'bottom chrome closes');
  CheckEqual(3, V[LBot].BlockIndex, 'bottom chrome block');
  for I := 1 to N - 1 do
    if I <> LBot then
      CheckTrue(V[I].LogicalLine >= 0, 'non-chrome rows logical');
  { 同内容无 spans → 行数恰少 2（边框零回归） }
  F.TreeSpans := nil;
  NPlain := M.ViewportLinesFold(0, 128, F, V, Default(TTextSelection));
  CheckEqual(NPlain + 2, N, 'chrome adds exactly 2 rows');
  for I := 0 to NPlain - 1 do
    CheckTrue(V[I].LogicalLine >= 0, 'plain rows have no chrome');
  M.Free;
end;

{ S46：倒置区间（零块根）永不展框；边框计数纯函数 }
procedure TestReqWindowEdge;
var
  M: TScrollbackModel;
  F: TScrollbackFoldOptions;
  V: array of TScrollbackViewLine;
  N, I: Integer;
begin
  M := TScrollbackModel.Create(FullSnap);
  M.SetWrapWidth(80);
  F := Default(TScrollbackFoldOptions);
  SetLength(F.TreeSpans, 1);
  F.TreeSpans[0].BlockFrom := 3;
  F.TreeSpans[0].BlockTo := 2;
  F.TreeSpans[0].Summary := '❯ 空';
  F.TreeSpans[0].Collapsed := False;
  F.TreeSpans[0].State := rsDone;
  SetLength(V, 128);
  N := M.ViewportLinesFold(0, 128, F, V, Default(TTextSelection));
  for I := 0 to N - 1 do
    CheckTrue(V[I].LogicalLine <> kChromeLogicalLine, 'inverted span no chrome');
  CheckEqual(80, Integer(StringDisplayWidth(ChromeTopText('❯ t · 1 响应', rsDone, 80))),
    'top chrome exact width');
  CheckEqual(80, Integer(StringDisplayWidth(ChromeBottomText(80))),
    'bottom chrome exact width');
  CheckTrue(Pos('●', ChromeTopText('❯ t', rsActive, 80)) > 0, 'active glyph');
  SetLength(V, 5);
  V[0].LogicalLine := 0;
  V[1].LogicalLine := kChromeLogicalLine;
  V[2].LogicalLine := 3;
  V[3].LogicalLine := kChromeLogicalLine;
  V[4].LogicalLine := 5;
  CheckEqual(0, ChromeRowsAbove(V, 5, 0), 'above row 0');
  CheckEqual(1, ChromeRowsAbove(V, 5, 2), 'above row 2');
  CheckEqual(2, ChromeRowsAbove(V, 5, 4), 'above row 4');
  CheckEqual(2, ChromeRowsAbove(V, 5, 99), 'clamped row');
  M.Free;
end;

{ S46 R1：窗放不下舍顶（小预算从顶进 → 无 ╭ 首行内容行）；
  只关不补顶（从尾块进 → 内容 + ╰，不补 ╭） }
procedure TestReqWindowR1Unfit;
var
  M: TScrollbackModel;
  F: TScrollbackFoldOptions;
  V: array of TScrollbackViewLine;
  N, I: Integer;
  LHasTop, LHasBottom: Boolean;
begin
  M := TScrollbackModel.Create(FullSnap);
  M.SetWrapWidth(80);
  F := Default(TScrollbackFoldOptions);
  SetLength(F.TreeSpans, 1);
  F.TreeSpans[0].BlockFrom := 0;
  F.TreeSpans[0].BlockTo := 3;
  F.TreeSpans[0].Summary := '❯ 请修复 bug · 4 响应（Enter 展开）';
  F.TreeSpans[0].Collapsed := False;
  F.TreeSpans[0].State := rsDone;
  { 预算 2 < 内容 + 2 → 舍顶（逐字：内容行 + 2 ≤ 剩余行 不成立） }
  SetLength(V, 2);
  N := M.ViewportLinesFold(0, 2, F, V, Default(TTextSelection));
  CheckEqual(2, N, 'unfit fills budget with content');
  for I := 0 to N - 1 do
    CheckTrue(V[I].LogicalLine >= 0, 'unfit no chrome emitted');
  { 从尾逻辑行进（预算 3）：尾内容 + 关窗，不补顶 }
  SetLength(V, 3);
  N := M.ViewportLinesFold(M.TotalRows - 1, 3, F, V, Default(TTextSelection));
  CheckTrue(N >= 2, 'tail frame has content + bottom');
  CheckTrue(V[0].LogicalLine >= 0, 'tail first row content');
  CheckEqual(kChromeLogicalLine, V[N - 1].LogicalLine, 'tail closes window');
  CheckTrue(Pos('╰', V[N - 1].Text) = 1, 'tail bottom glyph');
  LHasTop := False;
  LHasBottom := False;
  for I := 0 to N - 1 do
  begin
    if Pos('╭', V[I].Text) = 1 then
      LHasTop := True;
    if Pos('╰', V[I].Text) = 1 then
      LHasBottom := True;
  end;
  CheckTrue(not LHasTop, 'severed window never reopens top');
  CheckTrue(LHasBottom, 'severed window still closes');
  M.Free;
end;

{ D3 钟面分桶：1:1 直映；13 根 → ceil 均匀分桶 + 最重状态胜 }
procedure TestNavTicksDirect;
var
  S: array of TReqSpanState;
  V: TNavTickArray;
begin
  SetLength(S, 3);
  S[0] := rsDone;
  S[1] := rsFailed;
  S[2] := rsActive;
  V := BuildNavTicks(3, S);
  CheckEqual(3, System.Length(V), 'direct mapping');
  CheckEqual(0, V[0].FirstPos, 'pos0 first');
  CheckEqual(0, V[0].LastPos, 'pos0 last');
  CheckTrue(V[0].State = rsDone, 'done kept');
  CheckTrue(V[1].State = rsFailed, 'failed kept');
  CheckTrue(V[2].State = rsActive, 'active kept');
  V := BuildNavTicks(0, S);
  CheckEqual(0, System.Length(V), 'zero roots zero ticks');
end;

procedure TestNavBuckets;
var
  S: array of TReqSpanState;
  V: TNavTickArray;
  I: Integer;
begin
  SetLength(S, 13);
  for I := 0 to 12 do
    S[I] := rsDone;
  S[5] := rsFailed;
  S[11] := rsActive;
  V := BuildNavTicks(13, S);
  CheckEqual(7, System.Length(V), 'ceil buckets');
  CheckEqual(0, V[0].FirstPos, 'bucket0 first');
  CheckEqual(1, V[0].LastPos, 'bucket0 last');
  CheckEqual(2, V[1].FirstPos, 'jump lands bucket head');
  CheckEqual(12, V[6].FirstPos, 'tail bucket head');
  CheckEqual(12, V[6].LastPos, 'tail bucket last');
  CheckTrue(V[2].State = rsFailed, 'failed wins bucket');
  CheckTrue(V[5].State = rsActive, 'active wins bucket');
  CheckTrue(V[0].State = rsDone, 'pure done bucket');
end;

{ D3 钟面格：12 位互异、9×5 界内；非法输入 False }
procedure TestNavCells;
var
  DX, DY: Integer;
  I, J: Integer;
  LX: array[0..11] of Integer;
  LY: array[0..11] of Integer;
begin
  for I := 0 to 11 do
  begin
    CheckTrue(NavTickCell(I, 12, DX, DY), 'cell valid');
    CheckTrue((DX >= -4) and (DX <= 4), 'x bound');
    CheckTrue((DY >= -2) and (DY <= 2), 'y bound');
    LX[I] := DX;
    LY[I] := DY;
  end;
  for I := 0 to 11 do
    for J := I + 1 to 11 do
      CheckTrue((LX[I] <> LX[J]) or (LY[I] <> LY[J]), 'cells distinct');
  CheckEqual(0, LX[0], 'top tick x');
  CheckEqual(-2, LY[0], 'top tick y');
  CheckTrue(not NavTickCell(12, 12, DX, DY), 'tick overflow');
  CheckTrue(not NavTickCell(0, 0, DX, DY), 'zero count');
end;

{ D3 命中：精确格直中；近格归最近；远格 -1 }
procedure TestNavHit;
begin
  CheckEqual(0, NavTickAt(0, -2, 12), 'exact top');
  CheckEqual(3, NavTickAt(4, 0, 12), 'exact right');
  CheckEqual(6, NavTickAt(0, 2, 12), 'exact bottom');
  CheckEqual(0, NavTickAt(0, -1, 12), 'near top');
  CheckEqual(4, NavTickAt(3, 2, 12), 'near tie lowest index');
  CheckEqual(-1, NavTickAt(8, 8, 12), 'far miss');
  CheckEqual(-1, NavTickAt(-8, 0, 12), 'far left miss');
  CheckEqual(-1, NavTickAt(0, 0, 0), 'zero count miss');
end;
procedure TestTokensUsedTotal;
var
  M: TMessage;
  E: string;
  D: array of TStreamDelta;
  TR: TResponseTree;
  A: array of TMessage;
begin
  SetLength(D, 2);
  D[0] := Default(TStreamDelta);
  D[0].Kind := sdkTextDelta;
  D[0].Text := '我来看';
  D[1] := Default(TStreamDelta);
  D[1].Kind := sdkMessageEnd;
  D[1].FinishReason := frStop;
  D[1].Done := True;
  D[1].HasUsage := True;
  D[1].Usage.InputTokens := 5000;
  D[1].Usage.OutputTokens := 3200;
  CheckTrue(FoldStreamDeltas(D, 'a1', M, E), 'fold deltas: ' + E);
  CheckEqual(Int64(8200), M.Budget.TokensUsed, 'fold total = in+out');
  SetLength(A, 3);
  A[0] := MsgWithText(mrUser, 'u1', '请修复 bug');
  A[1] := M;
  A[2] := MsgFinal('a3');
  TR := TuiBuildTree(Snap(A));
  CheckEqual(Int64(8200), TR.Nodes[1].TokensUsed, 'node token total');
  CheckEqual(Int64(0), TR.Nodes[0].TokensUsed, 'user no budget');
  CheckTrue(Pos('8.2K tok', TR.Summary(0)) > 0, 'summary total compact');
end;

{ S42：SubtreeStats 单遍聚合——口径：Nodes 含根、BlockCount=子树内非空块数
  （span 求和，倒置区间计 0）、guard 越界全零 }
procedure TestSubtreeStats;
var
  TR, TRF, TRT, TRD, TR2, TR3: TResponseTree;
  S, SF, ST, SD, S2, S3, S4, S5: TSubtreeStats;
  SFs, STs, SDs: TSessionSnapshot;
begin
  TR := TuiBuildTree(FullSnap);
  S := SubtreeStats(TR, 0);
  CheckEqual(5, S.Nodes, 'nodes');
  CheckEqual(1, S.Tools, 'tools');
  CheckEqual(0, S.FailedTools, 'failed tools');
  CheckEqual(1, S.Finals, 'finals');
  CheckEqual(Int64(0), S.TokensUsed, 'tokens');
  CheckEqual(4, S.BlockCount, 'blocks: u1=1 a1=1 a2=1 t1=1 a3=0');
  { 零块倒置区间在 Nodes[4]（a3 空 final）已由 TestBlockSpans 实证 }
  { 失败变体：t1 Ok=False → FailedTools=1，块数不变 }
  SFs := FullSnap;
  SFs.Messages[3] := MsgToolResult('t1', 'call-1', False);
  TRF := TuiBuildTree(SFs);
  SF := SubtreeStats(TRF, 0);
  CheckEqual(1, SF.FailedTools, 'fail variant failed tools');
  CheckEqual(1, SF.Tools, 'fail variant tools');
  CheckEqual(4, SF.BlockCount, 'fail variant blocks');
  { token 汇总：a1=1000 + a3=9000 → 10000 }
  STs := FullSnap;
  STs.Messages[1].Budget.TokensUsed := 1000;
  STs.Messages[4].Budget.TokensUsed := 9000;
  TRT := TuiBuildTree(STs);
  ST := SubtreeStats(TRT, 0);
  CheckEqual(Int64(10000), ST.TokensUsed, 'token sum');
  { 双根隔离：root1(u2 再来 + a4 空 final) = 2 节点 1 块 1 final }
  SDs := FullSnap;
  SetLength(SDs.Messages, 7);
  SDs.Messages[5] := MsgWithText(mrUser, 'u2', '再来');
  SDs.Messages[6] := MsgFinal('a4');
  TRD := TuiBuildTree(SDs);
  CheckEqual(5, SubtreeStats(TRD, TRD.RootIndex[0]).Nodes, 'root0 nodes');
  CheckEqual(4, SubtreeStats(TRD, TRD.RootIndex[0]).BlockCount, 'root0 blocks');
  SD := SubtreeStats(TRD, TRD.RootIndex[1]);
  CheckEqual(2, SD.Nodes, 'root1 nodes');
  CheckEqual(1, SD.BlockCount, 'root1 blocks');
  CheckEqual(0, SD.Tools, 'root1 tools');
  CheckEqual(1, SD.Finals, 'root1 finals');
  { 隐式根（0 块，[0,-1]）：a1+a2 → 3 节点 1 块 }
  TR2 := TuiBuildTree(Snap([MsgWithText(mrAssistant, 'a1', '续跑'),
    MsgFinal('a2')]));
  S2 := SubtreeStats(TR2, 0);
  CheckEqual(3, S2.Nodes, 'implicit nodes');
  CheckEqual(1, S2.BlockCount, 'implicit blocks');
  CheckEqual(1, S2.Finals, 'implicit finals');
  CheckEqual(0, S2.Tools, 'implicit tools');
  CheckTrue(TR2.Nodes[0].BlockLast = -1, 'implicit inverted');
  { 零块 mrUser 单消息：Nodes=1、BlockCount=0（不用 Snap([MsgFinal])——
    合成隐式根得 2 节点必红） }
  TR3 := TuiBuildTree(Snap([Msg(mrUser, 'u1')]));
  S3 := SubtreeStats(TR3, 0);
  CheckEqual(1, S3.Nodes, 'single nodes');
  CheckEqual(0, S3.BlockCount, 'single zero blocks');
  { 越界 guard：-1 与 NodeCount → 全零 }
  S4 := SubtreeStats(TR, -1);
  CheckEqual(0, S4.Nodes, 'oob -1 nodes');
  CheckEqual(0, S4.BlockCount, 'oob -1 blocks');
  S5 := SubtreeStats(TR, TR.NodeCount);
  CheckEqual(0, S5.Nodes, 'oob high nodes');
  CheckEqual(0, S5.BlockCount, 'oob high blocks');
end;

{ R-B62：turn 级失败必须在对话流里留痕。
  缺陷实证（真 tmux，端点不可达）：失败轮在滚动历史里只剩一条**裸用户
  消息**——无失败标记、无原因、无重试提示，块头还写着「Enter 展开」但
  展开后什么都没有。滚动回看时完全看不出这一轮失败过。
  而原因早已落盘（`session_state` 事件的 `reason` 字段），只是无人消费。
  同产品内两套标准：工具失败有 ✗ 计数 + 「展开看原因」（R-B6/R-B15），
  turn 级失败零痕迹。
  判据：快照带 ErrorText 且 ErrorAtMsgId 指向某 root 时，该 root 的
  Summary 必须出现失败标记；不指向时任何 root 都不得出现（不得 blanket 加串）。 }
procedure TestSummaryTurnFailure;
var
  TR: TResponseTree;
  S: TSessionSnapshot;
begin
  { 失败轮：user 之后什么都没落（无 assistant、无 tool），状态 Failed }
  S := Snap([MsgWithText(mrUser, 'u1', '测试失败面')]);
  S.State := 'Failed';
  S.ErrorText := 'HTTP 0: http transport error: tcp connect failed (111)';
  S.ErrorAtMsgId := 'u1';
  TR := TuiBuildTree(S);
  CheckTrue(Pos('✗', TR.Summary(0)) > 0,
    'turn failure marks the block: ' + TR.Summary(0));
  { 原因必须可读：至少能看出是连接层错，不是「未知错误」 }
  CheckTrue(Pos('connect failed', TR.Summary(0)) > 0,
    'turn failure reason shown: ' + TR.Summary(0));
  { R-B62c：失败根没有可展开内容（失败轮只落 user 消息，其后
    assistant/tool 都不存在）——「（Enter 展开）」是死路提示。 }
  CheckTrue(Pos('Enter 展开', TR.Summary(0)) = 0,
    'failed root has no dead-end expand hint: ' + TR.Summary(0));
  { 超宽裁剪分支同样不得冒出死路尾缀 }
  CheckTrue(Pos('Enter 展开', TR.Summary(0, 40)) = 0,
    'clipped failed root has no hint: ' + TR.Summary(0, 40));

  { 负控 1：成功轮（无 ErrorText）绝不得出现失败标记 }
  S := Snap([MsgWithText(mrUser, 'u1', '测试失败面')]);
  S.State := 'Idle';
  TR := TuiBuildTree(S);
  CheckEqual('❯ 测试失败面（Enter 展开）', TR.Summary(0),
    'no failure no mark: ' + TR.Summary(0));

  { 负控 2：ErrorAtMsgId 不匹配任何 root → 不标记（不得 blanket 加串） }
  S := Snap([MsgWithText(mrUser, 'u1', '第一轮'),
    MsgWithText(mrUser, 'u2', '第二轮')]);
  S.State := 'Failed';
  S.ErrorText := 'boom';
  S.ErrorAtMsgId := 'nonexistent';
  TR := TuiBuildTree(S);
  CheckTrue(Pos('✗', TR.Summary(0)) = 0, 'no anchor no mark (root 0)');
  CheckTrue(Pos('✗', TR.Summary(1)) = 0, 'no anchor no mark (root 1)');

  { 负控 3：只标记锚点那一个 root，不污染其它轮 }
  S := Snap([MsgWithText(mrUser, 'u1', '第一轮'),
    MsgWithText(mrUser, 'u2', '第二轮')]);
  S.State := 'Failed';
  S.ErrorText := 'boom';
  S.ErrorAtMsgId := 'u2';
  TR := TuiBuildTree(S);
  CheckTrue(Pos('✗', TR.Summary(0)) = 0, 'old turn not marked');
  CheckTrue(Pos('✗', TR.Summary(1)) > 0, 'failed turn marked');
end;

{ R-B62b：Summary 的宽度预算必须按**显示列**而不是**字节**。
  既有缺陷（R-B62 加失败段后暴露）：`LLimit := AMaxWidth - Length(LSegs)` 与
  `System.Copy(LMsg, 1, LLimit-4)` 都按字节算。中文首行因此被腰斩
  （「第二轮会失败」→「第二轮会」），且整行只占 95 列却按 112 字节判定超宽，
  白白浪费 17 列可读空间。判据：给定宽度预算，产出必须 (a) 显示宽度 ≤ 预算，
  (b) 不裂 UTF-8，(c) 首行在不超宽的前提下尽量多显示。 }
procedure TestSummaryWidthByDisplayColumns;
var
  TR: TResponseTree;
  S: TSessionSnapshot;
  LOut: string;
  I: Integer;
  LLong: string;
begin
  { 纯中文首行：12 个汉字 = 24 列显示宽度、36 字节 }
  S := Snap([MsgWithText(mrUser, 'u1', '第二轮会失败这是一条比较长的中文用户消息')]);
  TR := TuiBuildTree(S);
  { 预算 40 列：必须装得下 16 个汉字（32 列）+ '❯ ' + 尾缀 }
  LOut := TR.Summary(0, 40);
  CheckTrue(Integer(StringDisplayWidth(LOut)) <= 40,
    'width fits budget: ' + IntToStr(Integer(StringDisplayWidth(LOut))) +
    ' / 40 [' + LOut + ']');
  { 关键：不得把汉字切成半个（UTF-8 完整性由 StringDisplayWidth 通过隐含验证，
    这里额外断言首行保留了足够多的汉字） }
  CheckTrue(Pos('第二轮会失败', LOut) > 0,
    'chinese head not chopped: [' + LOut + ']');
  { ★ 必须真的吃满预算。按字节算的旧实现只产出 32 列（46 字节），
    少显示 8 列——上面的「≤ 预算」断言单独看抓不住这种**保守型**缺陷
    （字节算法对中文是偏少不是偏多），故补这条下界断言。 }
  CheckTrue(Integer(StringDisplayWidth(LOut)) >= 38,
    'uses the column budget, got ' +
    IntToStr(Integer(StringDisplayWidth(LOut))) + ' / 40 [' + LOut + ']');

  { 失败段同样按列算：原因不能被字节截断到破坏可读性 }
  S.State := 'Failed';
  S.ErrorText := 'HTTP 0: http transport error: tcp connect failed (111)';
  S.ErrorAtMsgId := 'u1';
  TR := TuiBuildTree(S);
  LOut := TR.Summary(0, 60);
  CheckTrue(Integer(StringDisplayWidth(LOut)) <= 60,
    'fail summary width fits: ' + IntToStr(Integer(StringDisplayWidth(LOut))) +
    ' / 60');
  CheckTrue(Pos('HTTP 0', LOut) > 0, 'fail reason head kept: [' + LOut + ']');

  { 窄窗不裂 UTF-8：逐字节预算扫一遍，产出必须总是合法 UTF-8 }
  LLong := '';
  for I := 1 to 50 do
    LLong := LLong + '中';
  S := Snap([MsgWithText(mrUser, 'u1', LLong)]);
  TR := TuiBuildTree(S);
  for I := 1 to 60 do
  begin
    LOut := TR.Summary(0, I);
    CheckTrue(Integer(StringDisplayWidth(LOut)) <= I,
      'narrow ' + IntToStr(I) + ' fits, got ' +
      IntToStr(Integer(StringDisplayWidth(LOut))));
  end;
end;

{ R-B63：首行的 40 上限也必须按**显示列**。R-B62b 只修了 Summary 里
  预算段的两处（LLimit 计算与首行裁剪），但首行还有**两处**字节度量漏网：
  1) `TuiBuildTree` 填充 FirstLine 时 `System.Copy(..., 1, 40)`——按字节切，
     且**会把多字节字符切成两半**（靠下游 UTF8SafeTruncate 二次截断兜底，
     用户看不到乱码，但白丢字数）；
  2) `Summary` 开头 `UTF8SafeTruncate(LMsg, 40)`——同 40、同为字节。
  纯中文实测：40 字节预算只装 13 个汉字（26 列），白丢 14 列；ASCII 场景
  字节==列故一直是假绿。
  判据：中文首行必须装下 20 个汉字（40 列满预算），且产物始终合法 UTF-8。 }
procedure TestFirstLineWidthByDisplayColumns;
var
  TR: TResponseTree;
  S: TSessionSnapshot;
  LLong, LOut: string;
  I: Integer;
begin
  LLong := '';
  for I := 1 to 60 do
    LLong := LLong + '测';
  S := Snap([MsgWithText(mrUser, 'u1', LLong)]);
  TR := TuiBuildTree(S);

  { ① FirstLine 必须是合法 UTF-8（System.Copy 按字节切会切出半个汉字） }
  CheckTrue(UTF8ValidString(TR.Nodes[0].FirstLine),
    'first line is valid utf8 (no mid-rune cut)');
  { ② FirstLine 吃满 40 列预算：19 个汉字（38 列）+ 省略号 = 39 列。
    按字节旧实现只有 13 个汉字（26 列），故下界取 38。 }
  CheckTrue(Integer(StringDisplayWidth(TR.Nodes[0].FirstLine)) >= 38,
    'first line uses the 40-column budget, got ' +
    IntToStr(Integer(StringDisplayWidth(TR.Nodes[0].FirstLine))) +
    ' [' + TR.Nodes[0].FirstLine + ']');
  { ③ 不得超出 40 列（上界，防反向放宽） }
  CheckTrue(Integer(StringDisplayWidth(TR.Nodes[0].FirstLine)) <= 40,
    'first line capped at 40 cols, got ' +
    IntToStr(Integer(StringDisplayWidth(TR.Nodes[0].FirstLine))));

  { ④ 端到端：Summary 不裁剪时，首行段也吃满足够列（不是 26 列） }
  LOut := TR.Summary(0, 0);
  CheckTrue(Pos('测测测测测测测测测测测测测测测测测测测', LOut) > 0,
    'summary keeps 19 cjk chars: [' + LOut + ']');
  CheckTrue(UTF8ValidString(LOut), 'summary valid utf8');
end;

{ S42：Summary 新格式——『❯ 首行[·N 响应][·K 工具][·F✗][·M tok]（Enter 展开）』
  零值省略、N=Nodes−1、AMaxWidth 预算 ≤0 不裁剪 }
procedure TestSummaryEnriched;
var
  TR: TResponseTree;
  LS: string;
  I: Integer;
  LLong: string;
  A: array of TMessage;
begin
  TR := TuiBuildTree(FullSnap);
  CheckEqual('❯ 请修复 bug · 4 响应 · 1 工具（Enter 展开）',
    TR.Summary(0), 'full summary');
  { R-B6 负控：无失败时组头绝不出现 action（防 blanket 加串） }
  CheckTrue(System.Pos('action:', TR.Summary(0)) = 0,
    'no-fail summary has no action');
  { 失败变体：组头常驻「下一步动作」——R-B15 起只给「展开看原因」，
    不再猜测原因（full-access 已设仍被 chain 拒时旧文案是死循环）。 }
  A := FullSnap.Messages;
  A[3] := MsgToolResult('t1', 'call-1', False);
  TR := TuiBuildTree(Snap(A));
  CheckEqual('❯ 请修复 bug · 4 响应 · 1 工具 · 1✗' +
    ' · action: 展开(Enter)看原因（Enter 展开）',
    TR.Summary(0), 'fail summary with next action');
  { token 总量 8200 }
  A := FullSnap.Messages;
  A[4].Budget.TokensUsed := 8200;
  TR := TuiBuildTree(Snap(A));
  CheckEqual('❯ 请修复 bug · 4 响应 · 1 工具 · 8.2K tok（Enter 展开）',
    TR.Summary(0), 'token summary');
  { 单根无响应：Nodes=1 不显响应段 }
  TR := TuiBuildTree(Snap([MsgWithText(mrUser, 'u1', 'hi')]));
  CheckEqual('❯ hi（Enter 展开）', TR.Summary(0), 'single root');
  { AMaxWidth=40：60×'a' 首行 → 整行 40 字节、保 『❯』 与尾缀 }
  LLong := '';
  for I := 1 to 60 do
    LLong := LLong + 'a';
  TR := TuiBuildTree(Snap([MsgWithText(mrUser, 'u1', LLong),
    MsgFinal('a3')]));
  LS := TR.Summary(0, 40);
  { R-B62b：原断言用 System.Length（字节）。该场景是纯 ASCII，字节 == 显示列，
    故一直「碰巧绿」；真实预算单位是**显示列**（中文首行按字节算会被腰斩）。
    改为按列断言，判据（恒保宽 = 正好吃满预算）不变，只把度量单位订正。 }
  CheckEqual(40, Integer(StringDisplayWidth(LS)), 'budget 40 display width');
  CheckTrue(Pos('❯', LS) = 1, 'budget keeps prefix');
  CheckTrue(Pos('（Enter 展开）', LS) > 0, 'budget keeps hint');
  { AMaxWidth≤0 不裁剪 }
  TR := TuiBuildTree(Snap([MsgWithText(mrUser, 'u1', 'hi'),
    MsgFinal('a3')]));
  CheckTrue(System.Length(TR.Summary(0, 0)) = System.Length(TR.Summary(0)),
    'budget <=0 no clip');
  { 补刀：恒保宽 1..4 + UTF-8 有效（窄窗不裂 rune；
    宽容不下首 rune 时回空串，有效性优先于非空）。
    R-B62b：宽度判据用显示列（原 System.Length 在省略号/中文上是字节数，
    与预算单位不符——纯 ASCII 场景碰巧等价，故一直是假绿） }
  TR := TuiBuildTree(FullSnap);
  LS := TR.Summary(0, 1);
  CheckTrue(Integer(StringDisplayWidth(LS)) <= 1, 'narrow 1 width');
  CheckTrue(UTF8ValidString(LS), 'narrow 1 valid utf8');
  LS := TR.Summary(0, 2);
  CheckTrue(Integer(StringDisplayWidth(LS)) <= 2, 'narrow 2 width');
  CheckTrue(UTF8ValidString(LS), 'narrow 2 valid utf8');
  LS := TR.Summary(0, 3);
  CheckTrue(Integer(StringDisplayWidth(LS)) <= 3, 'narrow 3 width');
  CheckTrue(UTF8ValidString(LS), 'narrow 3 valid utf8');
  LS := TR.Summary(0, 4);
  CheckTrue(Integer(StringDisplayWidth(LS)) <= 4, 'narrow 4 width');
  CheckTrue(UTF8ValidString(LS), 'narrow 4 valid utf8');
  { 补刀：CJK 40 宽——R-B62b 起按**显示列**保宽（原按字节：20 个汉字 = 60 字节，
    40 字节预算只能装 13 个字 = 26 列，白丢 14 列可读空间；且旧断言把「字节数
    ≤ 40 列预算」当成正确，是把两种度量混为一谈）。 }
  LLong := '';
  for I := 1 to 20 do
    LLong := LLong + '行';
  TR := TuiBuildTree(Snap([MsgWithText(mrUser, 'u1', LLong),
    MsgFinal('a3')]));
  LS := TR.Summary(0, 40);
  CheckTrue(Integer(StringDisplayWidth(LS)) <= 40, 'cjk 40 width');
  CheckTrue(UTF8ValidString(LS), 'cjk 40 valid utf8');
  CheckTrue(Pos('❯', LS) = 1, 'cjk 40 keeps prefix');
  { 中文应真的吃满预算（≥ 32 列才算没浪费；按字节旧实现只有 26 列） }
  CheckTrue(Integer(StringDisplayWidth(LS)) >= 32,
    'cjk 40 uses budget, got ' +
    IntToStr(Integer(StringDisplayWidth(LS))));
end;

{ S42：FormatTokensCompact——整数 half-up 就近舍入、大写 K/M/B/T、
  999,999 → '1000K' 属预期进位；负值钳 0 }
procedure TestFormatTokensCompact;
  procedure Chk(AV: Int64; AExpect: string);
  begin
    CheckEqual(AExpect, FormatTokensCompact(AV), 'ftc ' + IntToStr(AV));
  end;
begin
  Chk(0, '0');
  Chk(-100, '0');
  Chk(-5, '0');
  Chk(640, '640');
  Chk(999, '999');
  Chk(1000, '1K');
  Chk(1200, '1.2K');
  Chk(1500, '1.5K');
  { 2 位小数路径前导零（closeout issue 1：LDec<10 须左补零） }
  Chk(1005, '1.01K');
  Chk(1050, '1.05K');
  Chk(1094, '1.09K');
  Chk(8200, '8.2K');
  Chk(50000, '50K');
  Chk(63900, '63.9K');
  Chk(99999, '100K');
  Chk(640000, '640K');
  Chk(999500, '1000K');
  Chk(999950, '1000K');
  Chk(999999, '1000K');
  Chk(1000000, '1M');
  Chk(1005000, '1.01M');  { M 段同型带前导零 }
  Chk(1200000, '1.2M');
  Chk(1000000000, '1B');
  Chk(1000000000000, '1T');
end;

{ S43 fixture：双根（u1 请修复 bug… / u2 再试一次） }
function SnapDualRoot: TSessionSnapshot;
var
  A: array of TMessage;
begin
  SetLength(A, 7);
  A[0] := MsgWithText(mrUser, 'u1', '请修复 bug');
  A[1] := MsgWithText(mrAssistant, 'a1', '我来看');
  A[2] := MsgToolUse('a2', 'call-1', 'bash');
  A[3] := MsgToolResult('t1', 'call-1', True);
  A[4] := MsgFinal('a3');
  A[5] := MsgWithText(mrUser, 'u2', '再试一次');
  A[6] := MsgFinal('a4');
  Result := Snap(A);
end;

{ S43 fixture：隐式根（快照以响应开头）——隐式根 SearchText/FirstLine 恒空；
  Nodes[1]=a1续跑(SearchText='续跑')、Nodes[2]=bash(rkCommentary)、Nodes[3]=result(rkTool) }
function SnapImplicitSearch: TSessionSnapshot;
var
  A: array of TMessage;
begin
  SetLength(A, 4);
  A[0] := MsgWithText(mrAssistant, 'a1续跑', '续跑');
  A[1] := MsgToolUse('a2', 'call-1', 'bash');
  A[2] := MsgToolResult('t1', 'call-1', True);
  A[3] := MsgFinal('a3');
  Result := Snap(A);
end;

{ S43 fixture：大小写折叠（u1 预组合 É… / u2 STRASSE；NodeCount=4） }
function SnapFold: TSessionSnapshot;
var
  A: array of TMessage;
begin
  SetLength(A, 4);
  A[0] := MsgWithText(mrUser, 'u1', 'Échec du déploiement');
  A[1] := MsgWithText(mrAssistant, 'a1', 'Échec du service web');
  A[2] := MsgFinal('a3');
  A[3] := MsgWithText(mrUser, 'u2', 'STRASSE');
  Result := Snap(A);
end;

{ S43：SearchText 构建期全文拼装（part 间 #10、不截断、隐式根空） }
procedure TestSearchTextBuild;
var
  TR: TResponseTree;
  A: array of TMessage;
begin
  TR := TuiBuildTree(FullSnap);
  CheckEqual('请修复 bug', TR.Nodes[0].SearchText, 'root text');
  CheckEqual('我来看', TR.Nodes[1].SearchText, 'commentary text');
  CheckEqual('bash', TR.Nodes[2].SearchText, 'tooluse name');
  CheckEqual('out', TR.Nodes[3].SearchText, 'result ok text');
  CheckEqual('', TR.Nodes[4].SearchText, 'empty final');
  { 60×'a' 不 40 截断（匹配面与显示 FirstLine 分离） }
  A := [MsgWithText(mrUser, 'u1', StringOfChar('a', 60))];
  TR := TuiBuildTree(Snap(A));
  CheckEqual(60, System.Length(TR.Nodes[0].SearchText), 'no 40 trunc');
  { t1 失败 → 拼 Error }
  A := [MsgWithText(mrUser, 'u1', '请修复 bug'), MsgWithText(mrAssistant, 'a1', '我来看'),
    MsgToolResult('t1', 'call-1', False)];
  SetLength(A[2].Parts, 1);
  A[2].Parts[0].ToolResult.Error := 'boom';
  TR := TuiBuildTree(Snap(A));
  CheckEqual('boom', TR.Nodes[2].SearchText, 'result error text');
  { 双 pkText → #10 分隔 }
  A := [MsgWithText(mrUser, 'u1', 'abc')];
  SetLength(A[0].Parts, 2);
  A[0].Parts[1] := MakeTextPart('def');
  TR := TuiBuildTree(Snap(A));
  CheckEqual('abc'#10'def', TR.Nodes[0].SearchText, 'multi part #10 join');
end;

{ S43：TuiSearchTree 命中/大小写/纯子串/块序/双根隔离/写保护 }
procedure TestTuiSearchTree;
var
  TR: TResponseTree;
  H: array of Integer;
  N: Integer;
begin
  TR := TuiBuildTree(SnapDualRoot);
  SetLength(H, 16);
  N := TuiSearchTree(TR, 0, 'bash', H);
  CheckEqual(2, N, 'bash hits');
  CheckEqual(2, H[0], 'bash first');
  CheckEqual(3, H[1], 'bash second (toolname)');
  SetLength(H, 16);
  CheckEqual(2, TuiSearchTree(TR, 0, 'BASH', H), 'case fold');
  SetLength(H, 16);
  CheckEqual(1, TuiSearchTree(TR, 0, '修复', H), 'cjk hit');
  CheckEqual(0, H[0], 'cjk first');
  SetLength(H, 16);
  N := TuiSearchTree(TR, 0, 'b', H);
  CheckEqual(3, N, 'b hits');
  CheckEqual(0, H[0], 'b first');
  CheckEqual(2, H[1], 'b second');
  CheckEqual(3, H[2], 'b third');
  SetLength(H, 16);
  CheckEqual(0, TuiSearchTree(TR, 0, '修复bu', H), 'space breaks substring');
  CheckEqual(0, TuiSearchTree(TR, 0, '', H), 'empty query');
  CheckEqual(0, TuiSearchTree(TR, 0, '  ', H), 'blank query');
  CheckEqual(0, TuiSearchTree(TR, 0, 'zzz', H), 'no hit');
  { 双根隔离：root0 不波及 root5 }
  CheckEqual(0, TuiSearchTree(TR, 0, '再试', H), 'root0 isolated');
  CheckEqual(1, TuiSearchTree(TR, 5, '再试', H), 'root5 hit');
  CheckEqual(5, H[0], 'root5 hit idx');
  CheckEqual(0, TuiSearchTree(TR, 5, 'bash', H), 'root5 no bash');
  { ARoot=-1/越界恒 0（-1 为全局语义文档占位，禁止全树扫描） }
  CheckEqual(0, TuiSearchTree(TR, -1, 'bash', H), '-1 frozen 0');
  CheckEqual(0, TuiSearchTree(TR, 7, 'bash', H), 'beyond count 0');
  { 容量写保护：V 容量 1 → 返回命中总数、只填 1 个 }
  SetLength(H, 1);
  N := TuiSearchTree(TR, 0, 'bash', H);
  CheckEqual(2, N, 'cap returns total');
  CheckEqual(2, H[0], 'cap first filled');
end;

{ S43：边界——空/隐式根/标签不参与匹配 }
procedure TestSearchBoundary;
var
  TR: TResponseTree;
  H: array of Integer;
begin
  TR := TuiBuildTree(FullSnap);
  SetLength(H, 16);
  CheckEqual(0, TuiSearchTree(TR, 0, '', H), 'empty 0');
  CheckEqual(0, TuiSearchTree(TR, 0, 'zzz', H), 'zzz 0');
  CheckEqual(0, TuiSearchTree(TR, -1, 'bash', H), '-1 0');
  CheckEqual(0, TuiSearchTree(TR, TR.NodeCount, 'bash', H), 'count 0');
  { 隐式根：SearchText 空、标签『… 续』不参与匹配 }
  TR := TuiBuildTree(SnapImplicitSearch);
  CheckEqual('… 续', TR.Nodes[0].ToolName, 'implicit label');
  CheckEqual('', TR.Nodes[0].FirstLine, 'implicit firstline empty');
  CheckEqual('', TR.Nodes[0].SearchText, 'implicit searchtext empty');
  SetLength(H, 16);
  CheckEqual(2, TuiSearchTree(TR, 0, 'bash', H), 'implicit bash hits');
  CheckEqual(2, H[0], 'implicit bash first');
  CheckEqual(3, H[1], 'implicit bash second');
  CheckEqual(1, TuiSearchTree(TR, 0, '续', H), 'continuation hit');
  CheckEqual(1, H[0], 'continuation idx');
  CheckEqual(0, TuiSearchTree(TR, 0, '… 续', H), 'label not matchable');
end;

{ S43：Unicode simple lowercase 折叠（é↔É；ß 不折 ss；NFD 不互折） }
procedure TestSearchFold;
var
  TR: TResponseTree;
  H: array of Integer;
begin
  TR := TuiBuildTree(SnapFold);
  CheckEqual(4, TR.NodeCount, 'fold snap nodes');
  SetLength(H, 16);
  CheckEqual(2, TuiSearchTree(TR, 0, 'Échec', H), 'precomposed E');
  CheckEqual(0, H[0], 'fold first');
  CheckEqual(1, H[1], 'fold second');
  CheckEqual(2, TuiSearchTree(TR, 0, 'ÉCHEC', H), 'upper Échec');
  CheckEqual(2, TuiSearchTree(TR, 0, 'échec', H), 'lower échec');
  { u2 子树：STRASSE vs straße（ß 无 simple lowercase 映射，不折 ss） }
  CheckEqual(0, TuiSearchTree(TR, 3, 'straße', H), 'ß no ss fold');
  CheckEqual(1, TuiSearchTree(TR, 3, 'strasse', H), 'strasse hit');
  CheckEqual(3, H[0], 'strasse idx');
  CheckEqual(1, TuiSearchTree(TR, 3, 'STRASSE', H), 'STRASSE hit');
  { NFD 负例：e + U+0301（字节字面量，无需 text.utf8） }
  CheckEqual(0, TuiSearchTree(TR, 0, 'e' + #$CC#$81, H), 'nfd not folded');
  CheckEqual(0, TuiSearchTree(TR, 0, '', H), 'empty 0');
  { FullSnap 回归：ASCII 折叠与块序 }
  TR := TuiBuildTree(FullSnap);
  SetLength(H, 16);
  CheckEqual(1, TuiSearchTree(TR, 0, '修复', H), 'fix hit');
  CheckEqual(0, H[0], 'fix idx');
  CheckEqual(2, TuiSearchTree(TR, 0, 'BASH', H), 'BASH');
  CheckEqual(2, TuiSearchTree(TR, 0, 'bash', H), 'bash ascii');
end;

{ ── S44 子树对比（TuiDiffSubtree）─────────────────────────────────────── }

{ S44 fixture：双根工具序列快照——每工具一对 (tooluse, result ok)，尾部 final；
  左根 u1 下标 0、右根下标 = 2 + 2*左工具数（u1 + 2*n + final 后） }
function MakeDualToolSnap(const ALeft, ARight: array of string): TSessionSnapshot;
var
  A: array of TMessage;
  N, I, K: Integer;
begin
  N := 0;
  SetLength(A, 6 + 2 * (System.Length(ALeft) + System.Length(ARight)));
  A[N] := MsgWithText(mrUser, 'u1', '左'); Inc(N);
  for I := 0 to System.Length(ALeft) - 1 do
  begin
    K := I + 1;
    A[N] := MsgToolUse('a' + IntToStr(K), 'l' + IntToStr(K), ALeft[I]); Inc(N);
    A[N] := MsgToolResult('t' + IntToStr(K), 'l' + IntToStr(K), True); Inc(N);
  end;
  A[N] := MsgFinal('f1'); Inc(N);
  A[N] := MsgWithText(mrUser, 'u2', '右'); Inc(N);
  for I := 0 to System.Length(ARight) - 1 do
  begin
    K := I + 1;
    A[N] := MsgToolUse('a' + IntToStr(K + 100), 'r' + IntToStr(K), ARight[I]); Inc(N);
    A[N] := MsgToolResult('t' + IntToStr(K + 100), 'r' + IntToStr(K), True); Inc(N);
  end;
  A[N] := MsgFinal('f2'); Inc(N);
  SetLength(A, N);
  Result := Snap(A);
end;

{ S44：TuiDiffSubtree 基础——真实映射（tooluse=rkCommentary、result 才是 rkTool）
  与 guard/写保护/自比/双空/隐式根 }
procedure TestTuiDiffSubtree;
var
  TR: TResponseTree;
  V: array of TuiDiffItem;
  ST: TuiDiffStats;
begin
  TR := TuiBuildTree(SnapDualRoot);
  { u1 子树 rkTool=[Nodes3 bash ok]（Nodes2=tooluse 是 rkCommentary 不参与）、u2=[] }
  SetLength(V, 16);
  ST := TuiDiffSubtree(TR, 0, 5, V);
  CheckEqual(1, ST.Total, 'total');
  CheckEqual(1, ST.LeftTools, 'left tools');
  CheckEqual(0, ST.RightTools, 'right tools');
  CheckEqual(0, ST.Kept, 'kept');
  CheckEqual(1, ST.Dropped, 'dropped');
  CheckEqual(0, ST.Added, 'added');
  CheckTrue(V[0].Op = doDrop, 'drop op');
  CheckEqual('bash', V[0].ToolName, 'drop name');
  CheckTrue(V[0].Ok, 'drop ok');
  CheckEqual(3, V[0].Node, 'drop left node 3');
  { 反向 (5,0)：右侧有 1 个 → Added }
  SetLength(V, 16);
  ST := TuiDiffSubtree(TR, 5, 0, V);
  CheckEqual(1, ST.Added, 'rev added');
  CheckTrue(V[0].Op = doAdd, 'rev add op');
  CheckEqual(3, V[0].Node, 'rev add right node 3');
  { 自比 (0,0)：全 keep }
  SetLength(V, 16);
  ST := TuiDiffSubtree(TR, 0, 0, V);
  CheckEqual(1, ST.Kept, 'self kept');
  CheckTrue(V[0].Op = doKeep, 'self keep op');
  CheckEqual(3, V[0].Node, 'self keep node');
  { 双空 (5,5)：全零 }
  SetLength(V, 16);
  ST := TuiDiffSubtree(TR, 5, 5, V);
  CheckEqual(0, ST.Total, 'empty total');
  { guard：负根/越界 → Default 全零且 V 零写入 }
  SetLength(V, 16);
  V[0].Op := doAdd; V[0].Node := 99;
  ST := TuiDiffSubtree(TR, -1, 5, V);
  CheckEqual(0, ST.Total, '-1 total');
  CheckTrue(V[0].Op = doAdd, '-1 V untouched');
  CheckEqual(99, V[0].Node, '-1 node untouched');
  ST := TuiDiffSubtree(TR, 0, 7, V);
  CheckEqual(0, ST.Total, 'beyond total');
  ST := TuiDiffSubtree(TR, -1, -1, V);
  CheckEqual(0, ST.Total, 'both neg total');
  { 容量写保护：V 长 1 → 返回总数、只填 1 个 }
  SetLength(V, 1);
  ST := TuiDiffSubtree(TR, 0, 5, V);
  CheckEqual(1, ST.Total, 'cap total');
  CheckTrue(V[0].Op = doDrop, 'cap first');
  { 双工具：左 [bash ok ×2] vs 右 []：右根=2+2*2=6 }
  TR := TuiBuildTree(MakeDualToolSnap(['bash', 'bash'], []));
  SetLength(V, 16);
  ST := TuiDiffSubtree(TR, 0, 6, V);
  CheckEqual(2, ST.Dropped, 'two drops');
  CheckTrue(V[0].Op = doDrop, 'two first');
  CheckTrue(V[1].Op = doDrop, 'two second');
  CheckEqual(2, V[0].Node, 'two node a');
  CheckEqual(4, V[1].Node, 'two node b');
  { 隐式根自比：rkTool=[result Nodes3] }
  TR := TuiBuildTree(SnapImplicitSearch);
  SetLength(V, 16);
  ST := TuiDiffSubtree(TR, 0, 0, V);
  CheckEqual(1, ST.Kept, 'implicit self kept');
  CheckTrue(V[0].Op = doKeep, 'implicit keep op');
  CheckEqual(3, V[0].Node, 'implicit keep node');
end;

{ S44：LCS 对齐——公共前后缀剥离 + 中缀 LCS 逆序回溯左序输出 }
procedure TestDiffAlignment;
var
  TR: TResponseTree;
  V: array of TuiDiffItem;
  ST: TuiDiffStats;
begin
  { 左 [bash,grep,ls] vs 右 [grep,ls,sed]：LCS=[grep,ls]（右根=2+2*3=8） }
  TR := TuiBuildTree(MakeDualToolSnap(['bash', 'grep', 'ls'], ['grep', 'ls', 'sed']));
  SetLength(V, 16);
  ST := TuiDiffSubtree(TR, 0, 8, V);
  CheckEqual(4, ST.Total, 'aln total');
  CheckEqual(2, ST.Kept, 'aln kept');
  CheckEqual(1, ST.Dropped, 'aln dropped');
  CheckEqual(1, ST.Added, 'aln added');
  CheckEqual(3, ST.LeftTools, 'aln left');
  CheckEqual(3, ST.RightTools, 'aln right');
  CheckTrue(V[0].Op = doDrop, 'aln first drop');
  CheckEqual('bash', V[0].ToolName, 'aln drop name');
  CheckTrue(V[1].Op = doKeep, 'aln second keep');
  CheckEqual('grep', V[1].ToolName, 'aln keep grep');
  CheckTrue(V[2].Op = doKeep, 'aln third keep');
  CheckEqual('ls', V[2].ToolName, 'aln keep ls');
  CheckTrue(V[3].Op = doAdd, 'aln last add');
  CheckEqual('sed', V[3].ToolName, 'aln add sed');
  CheckEqual(2, V[0].Node, 'aln drop node 2');
  { 右 [grep,ls]：后缀剥离 ls、中缀 LCS grep }
  TR := TuiBuildTree(MakeDualToolSnap(['bash', 'grep', 'ls'], ['grep', 'ls']));
  SetLength(V, 16);
  ST := TuiDiffSubtree(TR, 0, 8, V);
  CheckEqual(3, ST.Total, 'suffix total');
  CheckEqual(2, ST.Kept, 'suffix kept');
  CheckEqual(1, ST.Dropped, 'suffix dropped');
  CheckEqual(0, ST.Added, 'suffix added');
  CheckTrue(V[0].Op = doDrop, 'suffix first drop');
  CheckEqual('bash', V[0].ToolName, 'suffix drop bash');
  CheckTrue(V[1].Op = doKeep, 'suffix keep grep');
  CheckEqual('grep', V[1].ToolName, 'suffix keep grep');
  CheckEqual('ls', V[2].ToolName, 'suffix keep ls');
  { 容量写保护：V 长 2 → Total=4 只填 2 }
  TR := TuiBuildTree(MakeDualToolSnap(['bash', 'grep', 'ls'], ['grep', 'ls', 'sed']));
  SetLength(V, 2);
  ST := TuiDiffSubtree(TR, 0, 8, V);
  CheckEqual(4, ST.Total, 'aln cap total');
  CheckTrue(V[0].Op = doDrop, 'cap drop');
  CheckTrue(V[1].Op = doKeep, 'cap keep');
end;

{ S44：大小写敏感（对比无折叠；与 S43 搜索 UTF8ToLower 正交） }
procedure TestDiffCaseSensitive;
var
  TR: TResponseTree;
  V: array of TuiDiffItem;
  H: array of Integer;
  ST: TuiDiffStats;
begin
  { 'Bash' vs 'bash'：精确相等 → 1 删 1 增（右根=2+2*1=4） }
  TR := TuiBuildTree(MakeDualToolSnap(['Bash'], ['bash']));
  SetLength(V, 16);
  ST := TuiDiffSubtree(TR, 0, 4, V);
  CheckEqual(0, ST.Kept, 'no fold kept');
  CheckEqual(1, ST.Dropped, 'no fold dropped');
  CheckEqual(1, ST.Added, 'no fold added');
  CheckEqual(2, ST.Total, 'no fold total');
  CheckEqual('Bash', V[0].ToolName, 'drop original case');
  CheckEqual('bash', V[1].ToolName, 'add right case');
  { 对照：同树搜索折叠命中（搜索=文本语义、对比=结构语义） }
  SetLength(H, 16);
  CheckEqual(2, TuiSearchTree(TR, 0, 'bash', H), 'search folds');
  CheckEqual(2, TuiSearchTree(TR, 0, 'BASH', H), 'search folds upper');
end;

{ S44：中缀 n·m>1e6 降级『左删+右增』零虚假 = }
procedure TestDiffDegrade;
var
  A, BArr: array of string;
  TR: TResponseTree;
  V: array of TuiDiffItem;
  ST: TuiDiffStats;
  I: Integer;
begin
  SetLength(A, 1001);
  SetLength(BArr, 1001);
  for I := 0 to 1000 do
  begin
    A[I] := 't' + IntToStr(I);
    BArr[I] := 'u' + IntToStr(I);
  end;
  TR := TuiBuildTree(MakeDualToolSnap(A, BArr));
  SetLength(V, 16);
  ST := TuiDiffSubtree(TR, 0, 2004, V);   { 右根=2+2*1001=2004 }
  CheckEqual(0, ST.Kept, 'degrade no keep');
  CheckEqual(1001, ST.Dropped, 'degrade dropped');
  CheckEqual(1001, ST.Added, 'degrade added');
  CheckEqual(2002, ST.Total, 'degrade total');
  CheckEqual(1001, ST.LeftTools, 'degrade left');
  CheckEqual(1001, ST.RightTools, 'degrade right');
  CheckTrue(V[0].Op = doDrop, 'degrade first drop');
  CheckTrue(V[1].Op = doDrop, 'degrade second drop');
  CheckEqual(2002, ST.Total, 'degrade record cap = left+right');
end;

{ 补刀：TuiDiffSessionsText 同形降级（1001×1001 全异 → 零 keep/左右各 1001） }
procedure TestDiffDegradeText;
var
  A, BArr: array of string;
  V: array of TuiDiffItem;
  ST: TuiDiffStats;
  I: Integer;
begin
  SetLength(A, 1001);
  SetLength(BArr, 1001);
  for I := 0 to 1000 do
  begin
    A[I] := 't' + IntToStr(I);
    BArr[I] := 'u' + IntToStr(I);
  end;
  SetLength(V, 3000);
  ST := TuiDiffSessionsText(A, BArr, V);
  CheckEqual(0, ST.Kept, 'text degrade no keep');
  CheckEqual(1001, ST.Dropped, 'text degrade dropped');
  CheckEqual(1001, ST.Added, 'text degrade added');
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
  T.Test('request window chrome (S46)', @TestReqWindowChrome);
  T.Test('request window edge (S46)', @TestReqWindowEdge);
  T.Test('request window R1 unfit (S46)', @TestReqWindowR1Unfit);
  T.Test('nav ticks direct (D3)', @TestNavTicksDirect);
  T.Test('nav buckets (D3)', @TestNavBuckets);
  T.Test('nav cells (D3)', @TestNavCells);
  T.Test('nav hit (D3)', @TestNavHit);
  T.Test('tokens used total (S42)', @TestTokensUsedTotal);
  T.Test('subtree stats (S42)', @TestSubtreeStats);
  T.Test('summary enriched (S42)', @TestSummaryEnriched);
  T.Test('R-B62 turn failure leaves a mark', @TestSummaryTurnFailure);
  T.Test('R-B62b summary width by display columns',
    @TestSummaryWidthByDisplayColumns);
  T.Test('R-B63 first line width by display columns',
    @TestFirstLineWidthByDisplayColumns);
  T.Test('format tokens compact (S42)', @TestFormatTokensCompact);
  T.Test('search text build (S43)', @TestSearchTextBuild);
  T.Test('tree search (S43)', @TestTuiSearchTree);
  T.Test('tree search boundary (S43)', @TestSearchBoundary);
  T.Test('subtree search fold (S43)', @TestSearchFold);
  T.Test('subtree diff (S44)', @TestTuiDiffSubtree);
  T.Test('diff alignment (S44)', @TestDiffAlignment);
  T.Test('diff case sensitive (S44)', @TestDiffCaseSensitive);
  T.Test('diff degrade (S44)', @TestDiffDegrade);
  T.Test('diff degrade text (补刀)', @TestDiffDegradeText);
  if not T.Run then
    Halt(1);
end.
