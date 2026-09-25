{ SESSION-TREE.md §8 门测：短名/截断/状态/排序/过滤/行文纯函数；
  数据源走 ListRecent（调用方），本单元零 I/O；渲染验收对 design5 左 32 列。 }
program test_sessiontree;
{$mode objfpc}{$H+}
uses
  nextpas.core.test,
  code888.session.core,
  code888.tui.scrollback.types,
  code888.tui.sessiontree;

function MkMeta(const AId, ATitle: string): TSessionMeta;
begin
  Result := Default(TSessionMeta);
  Result.Id := AId;
  Result.Title := ATitle;
end;

function MkSess(const AId, ATitle, AUpdated: string;
  AState: TTreeSessionState): TTreeSession;
begin
  Result.Id := AId;
  Result.Title := ATitle;
  Result.Summary1 := '';
  Result.Summary2 := '';
  Result.State := AState;
  Result.UpdatedAt := AUpdated;
end;

procedure TestShortName;
begin
  CheckEqual('c2pas888', TreeShortName('/home/u/projects/c2pas888'), 'basename');
  CheckEqual('c2pas888', TreeShortName('/home/u/projects/c2pas888/'), 'trailing slash');
  CheckEqual('c2pas888', TreeShortName('C:\w\c2pas888'), 'backslash');
  CheckEqual('solo', TreeShortName('solo'), 'bare name');
  CheckEqual('', TreeShortName(''), 'empty');
  CheckEqual('', TreeShortName('/'), 'root');
end;

procedure TestTruncate;
begin
  CheckEqual('abc', TreeTruncate('abc', 5), 'short passthrough');
  CheckEqual('abc', TreeTruncate('abc', 3), 'exact passthrough');
  CheckEqual('ab…', TreeTruncate('abcdef', 2), 'ascii ellipsis');
  CheckEqual('安…', TreeTruncate('安全合并', 1), 'cjk ellipsis');
  CheckEqual('安全', TreeTruncate('安全', 2), 'cjk exact');
  CheckEqual('', TreeTruncate('abc', 0), 'zero max');
  CheckEqual('', TreeTruncate('', 5), 'empty in');
  CheckTrue(TreeTruncate('a'#228'b', 5) <> '', 'invalid utf8 safe');
end;

procedure TestState;
begin
  CheckTrue(TreeState(True, rsActive) = tssWorking, 'active working');
  CheckTrue(TreeState(True, rsDone) = tssIdle, 'done idle');
  CheckTrue(TreeState(True, rsFailed) = tssFailed, 'failed failed');
  CheckTrue(TreeState(False, rsActive) = tssUnloaded, 'unloaded wins');
  CheckTrue(TreeState(False, rsDone) = tssUnloaded, 'unloaded idle');
end;

procedure TestRank;
begin
  CheckEqual(0, TreeRank(tssWorking), 'working 0');
  CheckEqual(0, TreeRank(tssFailed), 'failed 0');
  CheckEqual(1, TreeRank(tssIdle), 'idle 1');
  CheckEqual(2, TreeRank(tssUnloaded), 'unloaded 2');
end;

procedure TestSort;
var
  A: TTreeSessionArray;
begin
  SetLength(A, 4);
  A[0] := MkSess('u1', 'unloaded', '2026-09-20T10:00:00Z', tssUnloaded);
  A[1] := MkSess('i1', 'idle', '2026-09-24T10:00:00Z', tssIdle);
  A[2] := MkSess('w1', 'working', '2026-09-24T09:00:00Z', tssWorking);
  A[3] := MkSess('f1', 'failed', '2026-09-23T10:00:00Z', tssFailed);
  TreeSort(A);
  CheckEqual('w1', A[0].Id, 'working first');
  CheckEqual('f1', A[1].Id, 'failed with working');
  CheckEqual('i1', A[2].Id, 'idle middle');
  CheckEqual('u1', A[3].Id, 'unloaded last');
end;

procedure TestSortSameRankTime;
var
  A: TTreeSessionArray;
begin
  SetLength(A, 3);
  A[0] := MkSess('old', 'a', '2026-09-20T10:00:00Z', tssIdle);
  A[1] := MkSess('new', 'b', '2026-09-24T10:00:00Z', tssIdle);
  A[2] := MkSess('mid', 'c', '2026-09-22T10:00:00Z', tssIdle);
  TreeSort(A);
  CheckEqual('new', A[0].Id, 'newest first');
  CheckEqual('mid', A[1].Id, 'mid second');
  CheckEqual('old', A[2].Id, 'oldest last');
end;

procedure TestFilter;
var
  A, F: TTreeSessionArray;
begin
  SetLength(A, 3);
  A[0] := MkSess('w1', '安全合并到 main', '2026-09-24T10:00:00Z', tssWorking);
  A[0].Summary1 := '刚才 turn 空转直接结束';
  A[1] := MkSess('i1', 'DWD 命名债务选篇', '2026-09-24T09:00:00Z', tssIdle);
  A[1].Summary1 := '6 Important 待改';
  A[2] := MkSess('u1', 'bench harness 接线', '2026-09-23T10:00:00Z', tssUnloaded);
  F := TreeFilter(A, '');
  CheckEqual(3, Length(F), 'empty query all');
  F := TreeFilter(A, 'DWD');
  CheckEqual(1, Length(F), 'title hit');
  CheckEqual('i1', F[0].Id, 'title hit id');
  F := TreeFilter(A, 'dwd');
  CheckEqual(1, Length(F), 'case insensitive');
  F := TreeFilter(A, '重要');
  CheckEqual(0, Length(F), 'no false cjk');
  F := TreeFilter(A, 'Important');
  CheckEqual(1, Length(F), 'summary hit');
  F := TreeFilter(A, 'nomatchxyz');
  CheckEqual(0, Length(F), 'no match empty');
end;

procedure TestTitle;
var
  M: TSessionMeta;
begin
  M := MkMeta('s1', '已命名标题');
  CheckEqual('已命名标题', TreeTitle(M, '首条用户文本'), 'meta title wins');
  M := MkMeta('s2', '');
  CheckEqual('首条用户文本', TreeTitle(M, '首条用户文本'), 'first user seed');
  M := MkMeta('s3', '');
  CheckEqual('s3', TreeTitle(M, ''), 'fallback id');
  M := MkMeta('s4', '');
  CheckTrue(TreeTitle(M, StringOfChar('x', 100)) <> StringOfChar('x', 100),
    'long seed truncated');
end;

procedure TestSummary2;
begin
  CheckEqual('刚刚 · 12轮 · bash 运行中',
    TreeSummary2('刚刚', 12, 'bash 运行中'), 'meta format');
  CheckEqual('昨日 · 3轮 · 未加载',
    TreeSummary2('昨日', 3, '未加载'), 'unloaded format');
end;

procedure TestHeader;
begin
  CheckEqual('▼ c2pas888 ·4', TreeProjectHeader('c2pas888', 4, False), 'expanded');
  CheckEqual('▶ task888 ·2', TreeProjectHeader('task888', 2, True), 'collapsed');
end;

var
  T: TTestSuite;
begin
  T := TTestSuite.Create('code888 tui sessiontree (SESSION-TREE)');
  T.Test('short name', @TestShortName);
  T.Test('truncate', @TestTruncate);
  T.Test('state mapping', @TestState);
  T.Test('rank', @TestRank);
  T.Test('sort tiers', @TestSort);
  T.Test('sort same rank time', @TestSortSameRankTime);
  T.Test('filter', @TestFilter);
  T.Test('title', @TestTitle);
  T.Test('summary2', @TestSummary2);
  T.Test('header', @TestHeader);
  if not T.Run then
    Halt(1);
end.
