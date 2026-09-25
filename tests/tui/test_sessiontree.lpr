{ SESSION-TREE.md §8 门测：短名/截断/状态/排序/过滤/行文纯函数；
  数据源走 ListRecent（调用方），本单元零 I/O；渲染验收对 design5 左 32 列。 }
program test_sessiontree;
{$mode objfpc}{$H+}
uses
  nextpas.core.test,
  nextpas.core.tui.base,
  nextpas.core.tui.buffer,
  nextpas.core.tui.cell,
  nextpas.core.tui.color,
  code888.session.core,
  code888.tui.scrollback.types,
  code888.tui.theme,
  code888.tui.sessiontree,
  code888.tui.sessiontree.view,
  code888.tui.scroll;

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
  CheckEqual('c2pas888 ·4', TreeProjectBody('c2pas888', 4), 'body');
end;

function MkSource(const AId, ATitle, AUpdated: string; ALoaded: Boolean;
  const AFirst, ALast, ATime, ATool: string; ARounds: Integer): TTreeSessionSource;
begin
  Result.Meta := MkMeta(AId, ATitle);
  Result.Meta.UpdatedAt := AUpdated;
  Result.FirstUser := AFirst;
  Result.LastUser := ALast;
  Result.DisplayTime := ATime;
  Result.ToolState := ATool;
  Result.Rounds := ARounds;
  Result.Loaded := ALoaded;
end;

procedure TestBuildSessions;
var
  S: array of TTreeSessionSource;
  R: TTreeSessionArray;
begin
  SetLength(S, 3);
  S[0] := MkSource('w1', '', '2026-09-24T10:00:00Z', True,
    '首条用户长文本', '刚才 turn 空转直接结束', '刚刚', 'bash 运行中', 12);
  S[1] := MkSource('i1', '已命名', '2026-09-24T09:00:00Z', True,
    '', '', '18:20', '等你确认', 8);
  S[2] := MkSource('u1', '', '2026-09-23T10:00:00Z', False,
    '', '', '昨日', '未加载', 3);
  R := TreeBuildSessions('w1', rsActive, S);
  CheckEqual(3, Length(R), 'all built');
  CheckEqual('w1', R[0].Id, 'current working first');
  CheckTrue(R[0].Title <> 'w1', 'first user seed');
  CheckEqual('刚才 turn 空转直接结束', R[0].Summary1, 'last user summary');
  CheckEqual('刚刚 · 12轮 · bash 运行中', R[0].Summary2, 'meta2');
  CheckTrue(R[0].State = tssWorking, 'current run active');
  CheckEqual('已命名', R[1].Title, 'meta title');
  CheckTrue(R[1].State = tssIdle, 'non-current done');
  CheckEqual('u1', R[2].Id, 'unloaded last');
  CheckTrue(R[2].State = tssUnloaded, 'unloaded state');
  CheckEqual('u1', R[2].Title, 'unloaded fallback id');
end;

procedure TestBuildSessionsFailed;
var
  S: array of TTreeSessionSource;
  R: TTreeSessionArray;
begin
  SetLength(S, 1);
  S[0] := MkSource('f1', '失败会话', '2026-09-24T10:00:00Z', True,
    '', '', '刚刚', 'tool 失败', 2);
  R := TreeBuildSessions('f1', rsFailed, S);
  CheckTrue(R[0].State = tssFailed, 'failed maps');
end;

function MkBuf: TBuffer;
begin
  Result := TBuffer.CreateFilled(TRect.Make(0, 0, 40, 24), TCell(CELL_EMPTY));
end;

function RowHead(B: TBuffer; AY, AN: Integer): string;
begin
  Result := Copy(B.RowAsString(AY), 1, AN);
end;

procedure TestPutRowPad;
var
  B: TBuffer;
begin
  B := MkBuf;
  TreePutRow(B, 0, 0, 4, 'ab', ThemeStyleSelection(TuiThemeBuild(ttGrokNight)));
  CheckEqual('ab   ', RowHead(B, 0, 5), 'pad keeps sel block');
  B.Free;
end;

procedure TestPutRowTrunc;
var
  B: TBuffer;
begin
  B := MkBuf;
  TreePutRow(B, 0, 0, 3, 'abcdef', ThemeStyleText(TuiThemeBuild(ttGrokNight)));
  CheckEqual('abcd', RowHead(B, 0, 4), 'width trunc');
  B.Free;
end;

procedure TestGuideRow;
var
  B: TBuffer;
begin
  B := MkBuf;
  TreeGuideRow(B, 0, 0, '├─', 'DWD', ThemeStyleText(TuiThemeBuild(ttGrokNight)),
    ThemeStyleLine(TuiThemeBuild(ttGrokNight)));
  CheckTrue(Pos('├', B.RowAsString(0)) = 1, 'guide box char');
  CheckTrue(Pos('DWD', B.RowAsString(0)) > 0, 'guide text');
  B.Free;
end;

procedure TestTitleRow;
begin
  CheckEqual('● 安全合并', TreeTitleRow(tssWorking, '安全合并'), 'working dot');
  CheckEqual('○ bench', TreeTitleRow(tssIdle, 'bench'), 'idle dot');
  CheckEqual('○ auth', TreeTitleRow(tssUnloaded, 'auth'), 'unloaded dot');
end;

procedure TestDot;
begin
  CheckEqual('●', TreeDot(tssWorking), 'working solid');
  CheckEqual('●', TreeDot(tssFailed), 'failed solid');
  CheckEqual('○', TreeDot(tssIdle), 'idle hollow');
  CheckEqual('○', TreeDot(tssUnloaded), 'unloaded hollow');
end;

procedure TestTitleStyle;
var
  Th: TTuiTheme;
begin
  Th := TuiThemeBuild(ttGrokNight);
  CheckTrue(TreeTitleStyle(tssWorking, Th).Bg.Kind = ckRgb, 'working sel bg');
  CheckTrue(TreeTitleStyle(tssFailed, Th).Bg.Kind = ckRgb, 'failed sel bg');
  CheckTrue(TreeTitleStyle(tssIdle, Th).Bg.Kind = ckRgb, 'idle main bg');
  CheckTrue(TreeTitleStyle(tssUnloaded, Th).Bg.Kind = ckRgb, 'unloaded main bg');
end;

procedure TestSummaryStyle;
var
  Th: TTuiTheme;
begin
  Th := TuiThemeBuild(ttGrokNight);
  CheckTrue(TreeSummaryStyle(tssWorking, Th).Bg.Kind = ckRgb, 'working sel bg');
  CheckTrue(TreeSummaryStyle(tssIdle, Th).Bg.Kind = ckRgb, 'idle main bg');
end;

procedure TestDotStyle;
var
  Th: TTuiTheme;
begin
  Th := TuiThemeBuild(ttGrokNight);
  CheckTrue(TreeDotStyle(tssUnloaded, Th).Fg.Kind = ckRgb, 'unloaded border fg');
  CheckTrue(TreeDotStyle(tssIdle, Th).Fg.Kind = ckRgb, 'idle dim fg');
end;

procedure TestArrowStyle;
var
  Th: TTuiTheme;
begin
  Th := TuiThemeBuild(ttGrokNight);
  CheckTrue(TreeArrowStyle(False, Th).Fg.Kind = ckRgb, 'expanded primary fg');
  CheckTrue(TreeArrowStyle(True, Th).Fg.Kind = ckRgb, 'collapsed dim fg');
end;

procedure TestProjectRow;
begin
  CheckEqual('▼ c2pas888 ·4', TreeProjectRow(False, 'c2pas888 ·4'), 'expanded');
  CheckEqual('▶ task888 ·2', TreeProjectRow(True, 'task888 ·2'), 'collapsed');
end;

procedure TestTreeTotal;
begin
  CheckEqual(0, TreeSessionTotalRows(0), 'empty total');
  CheckEqual(0, TreeSessionTotalRows(-2), 'negative total');
  CheckEqual(3, TreeSessionTotalRows(1), 'one session 3 rows');
  CheckEqual(12, TreeSessionTotalRows(4), 'four sessions 12 rows');
end;

procedure TestTreeMove;
begin
  CheckEqual(0, TreeMoveSel(0, 0, 0), 'empty stays 0');
  CheckEqual(1, TreeMoveSel(0, 1, 3), 'step down');
  CheckEqual(2, TreeMoveSel(2, 5, 3), 'clamp bottom');
  CheckEqual(0, TreeMoveSel(0, -5, 3), 'clamp top');
  CheckEqual(2, TreeMoveSel(9, 0, 3), 'stale high clamps');
  CheckEqual(0, TreeMoveSel(-4, 0, 3), 'stale low clamps');
end;

procedure TestTreePage;
begin
  CheckEqual(2, TreePageSel(0, 6, 3), 'page down clamps');
  CheckEqual(0, TreePageSel(2, -6, 3), 'page up clamps');
  CheckEqual(2, TreePageSel(9, 0, 3), 'zero step clamps stale');
end;

procedure TestTreeHomeEnd;
begin
  CheckEqual(0, TreeHomeSel(4), 'home');
  CheckEqual(0, TreeHomeSel(0), 'home empty');
  CheckEqual(3, TreeEndSel(4), 'end');
  CheckEqual(0, TreeEndSel(0), 'end empty');
end;

procedure TestTreeClampTop;
begin
  CheckEqual(0, TreeClampTop(0, 4, 6), 'top fits');
  CheckEqual(6, TreeClampTop(99, 4, 6), 'top beyond max');
  CheckEqual(0, TreeClampTop(-3, 4, 6), 'negative top');
  CheckEqual(0, TreeClampTop(5, 0, 6), 'empty top');
  CheckEqual(0, TreeClampTop(0, 2, 6), 'all visible');
end;

procedure TestTreeFollow;
begin
  { 4 会话 12 行，视口 6 行：首会话占 0-2，尾会话占 9-11 }
  CheckEqual(0, TreeFollowTop(0, 0, 4, 6), 'first visible');
  CheckEqual(0, TreeFollowTop(0, 1, 4, 6), 'second fits');
  CheckEqual(3, TreeFollowTop(0, 2, 4, 6), 'third shifts');
  CheckEqual(6, TreeFollowTop(0, 3, 4, 6), 'last to bottom');
  CheckEqual(0, TreeFollowTop(6, 0, 4, 6), 'scroll back up');
  CheckEqual(6, TreeFollowTop(6, 3, 4, 6), 'stay at bottom');
  CheckEqual(6, TreeFollowTop(0, 9, 4, 6), 'stale sel clamps then follows');
  CheckEqual(0, TreeFollowTop(0, 0, 0, 6), 'empty');
end;

procedure TestTreeCarry;
var
  A: TTreeSessionArray;
begin
  SetLength(A, 3);
  A[0] := MkSess('w1', 'a', '2026-09-24T10:00:00Z', tssWorking);
  A[1] := MkSess('i1', 'b', '2026-09-24T09:00:00Z', tssIdle);
  A[2] := MkSess('u1', 'c', '2026-09-23T10:00:00Z', tssUnloaded);
  CheckEqual(1, TreeFindId(A, 'i1'), 'find id');
  CheckEqual(-1, TreeFindId(A, 'gone'), 'miss id');
  CheckEqual(2, TreeCarrySel(A, 0, 'u1'), 'carry by id');
  CheckEqual(1, TreeCarrySel(A, 1, 'gone'), 'miss keeps clamped sel');
  CheckEqual(2, TreeCarrySel(A, 9, 'gone'), 'miss clamps stale');
  SetLength(A, 0);
  CheckEqual(0, TreeCarrySel(A, 2, 'w1'), 'empty carry');
end;

procedure TestTreeScrollCtrl;
var
  C: TuiScrollCtrl;
  R: TuiScrollRegion;
begin
  { 滚动数学复用控制器：Total=会话行总数，会话侧只组三元组 }
  C := TuiScrollCtrl.Create;
  try
    R.Total := TreeSessionTotalRows(4);
    R.Visible := 6;
    R.Offset := 0;
    CheckTrue(not C.ShouldHide(R), 'overflow shows');
    CheckTrue(C.ThumbSize(R, 6) < 6, 'thumb smaller than track');
    R.Visible := 12;
    CheckTrue(C.ShouldHide(R), 'fit hides');
    R.Visible := 6;
    R.Offset := 99;
    CheckTrue(C.Clamped(R) = 6, 'offset clamps to max');
  finally
    C.Free;
  end;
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
  T.Test('build sessions', @TestBuildSessions);
  T.Test('build sessions failed', @TestBuildSessionsFailed);
  T.Test('put row pad', @TestPutRowPad);
  T.Test('put row trunc', @TestPutRowTrunc);
  T.Test('guide row', @TestGuideRow);
  T.Test('title row', @TestTitleRow);
  T.Test('dot', @TestDot);
  T.Test('title style', @TestTitleStyle);
  T.Test('summary style', @TestSummaryStyle);
  T.Test('dot style', @TestDotStyle);
  T.Test('arrow style', @TestArrowStyle);
  T.Test('project row', @TestProjectRow);
  T.Test('tree total rows', @TestTreeTotal);
  T.Test('tree move sel', @TestTreeMove);
  T.Test('tree page sel', @TestTreePage);
  T.Test('tree home end', @TestTreeHomeEnd);
  T.Test('tree clamp top', @TestTreeClampTop);
  T.Test('tree follow top', @TestTreeFollow);
  T.Test('tree carry sel', @TestTreeCarry);
  T.Test('tree scroll ctrl reuse', @TestTreeScrollCtrl);
  if not T.Run then
    Halt(1);
end.
