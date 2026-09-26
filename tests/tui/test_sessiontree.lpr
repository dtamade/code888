{ SESSION-TREE.md §8 门测：短名/截断/状态/排序/过滤/行文纯函数；
  数据源走 ListRecent（调用方），本单元零 I/O；渲染验收对 design5 左 32 列。 }
program test_sessiontree;
{$mode objfpc}{$H+}
uses
  nextpas.core.base,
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
  CheckEqual(0, TreeClampTop(0, 12, 6), 'top fits');
  CheckEqual(6, TreeClampTop(99, 12, 6), 'top beyond max');
  CheckEqual(0, TreeClampTop(-3, 12, 6), 'negative top');
  CheckEqual(0, TreeClampTop(5, 0, 6), 'empty top');
  CheckEqual(0, TreeClampTop(0, 4, 6), 'all visible');
end;

{ 项目分组 + 行模型（design5 y=5-18：项目头 1 行 + 会话 3 行） }
function MkTreeSessions: TTreeSessionArray;
var
  A: TTreeSessionArray;
begin
  { 全局排序序：working → idle → unloaded；c2pas888 3 个、task888 1 个 }
  SetLength(A, 4);
  A[0] := MkSess('w1', '安全合并到 main', '2026-09-24T10:00:00Z', tssWorking);
  A[0].Summary1 := '刚才 turn 空转直接结束';
  A[0].Summary2 := '刚刚 · 12轮 · bash 运行中';
  A[0].ProjectKey := 'k1';
  A[0].ProjectName := 'c2pas888';
  A[1] := MkSess('i1', 'DWD 命名债务选篇', '2026-09-24T09:00:00Z', tssIdle);
  A[1].Summary1 := '6 Important 待改';
  A[1].Summary2 := '18:20 · 8轮 · 等你确认';
  A[1].ProjectKey := 'k1';
  A[1].ProjectName := 'c2pas888';
  A[2] := MkSess('u1', 'auth 401 排查', '2026-09-23T10:00:00Z', tssUnloaded);
  A[2].Summary1 := '常量时间比较待合入';
  A[2].Summary2 := '昨日 · 3轮 · 未加载';
  A[2].ProjectKey := 'k1';
  A[2].ProjectName := 'c2pas888';
  A[3] := MkSess('t1', 'task888 会话', '2026-09-22T10:00:00Z', tssIdle);
  A[3].Summary1 := '队列 dock 接线';
  A[3].Summary2 := '16:05 · 5轮 · 空闲';
  A[3].ProjectKey := 'k2';
  A[3].ProjectName := 'task888';
  Result := A;
end;

procedure TestTreeProjects;
var
  A: TTreeSessionArray;
  P: TTreeProjectArray;
  C: TStringArray;
begin
  C := nil;
  SetLength(C, 1);
  A := MkTreeSessions;
  P := TreeBuildProjects(A, nil);
  CheckEqual(2, System.Length(P), 'two projects');
  CheckEqual('k1', P[0].Key, 'first project key');
  CheckEqual('c2pas888', P[0].ShortName, 'first project name');
  CheckEqual(3, P[0].Count, 'first project count');
  CheckFalse(P[0].Collapsed, 'expanded by default');
  CheckEqual('k2', P[1].Key, 'second project key');
  CheckEqual(1, P[1].Count, 'second project count');
  C[0] := 'k2';
  P := TreeBuildProjects(A, C);
  CheckTrue(P[1].Collapsed, 'collapsed by key');
  CheckFalse(P[0].Collapsed, 'other project stays');
  CheckEqual(3, TreeProjectCount(A, 'k1'), 'project count');
  CheckEqual(0, TreeProjectCount(A, 'nope'), 'unknown key count');
  CheckEqual(1, TreeProjectIndex(A, 'k1', 1), 'project index 1');
  CheckEqual(-1, TreeProjectIndex(A, 'k1', 3), 'project index overflow');
  CheckEqual(-1, TreeProjectIndex(A, 'k1', -1), 'project index negative');
  CheckEqual(2, TreeProjectPos(A, 2), 'pos of third in group');
  CheckEqual(0, TreeProjectPos(A, 3), 'pos in own group');
  CheckEqual(-1, TreeProjectPos(A, 9), 'pos overflow');
end;

procedure TestTreeRowsTotal;
var
  A: TTreeSessionArray;
  P: TTreeProjectArray;
  C: TStringArray;
begin
  C := nil;
  SetLength(C, 1);
  A := MkTreeSessions;
  P := TreeBuildProjects(A, nil);
  CheckEqual(14, TreeRowsTotal(P, A), '2 headers + 4 sessions*3');
  C[0] := 'k2';
  P := TreeBuildProjects(A, C);
  CheckEqual(11, TreeRowsTotal(P, A), 'collapsed second = 1 row');
  SetLength(P, 0);
  CheckEqual(0, TreeRowsTotal(P, A), 'no projects = no rows');
end;

procedure TestTreeRowAt;
var
  A: TTreeSessionArray;
  P: TTreeProjectArray;
  LProj, LSess, LSub: Integer;
  K: TTreeRowKind;
  C: TStringArray;
begin
  C := nil;
  SetLength(C, 1);
  A := MkTreeSessions;
  P := TreeBuildProjects(A, nil);
  { 行 0 = k1 头；1-3 会话 w1；4-6 会话 i1；7-9 会话 u1；10 = k2 头；11-13 会话 t1 }
  K := TreeRowAt(P, A, 0, LProj, LSess, LSub);
  CheckTrue(K = trkProject, 'row 0 project');
  CheckEqual(0, LProj, 'row 0 project idx');
  K := TreeRowAt(P, A, 1, LProj, LSess, LSub);
  CheckTrue(K = trkSession, 'row 1 session');
  CheckEqual(0, LSess, 'row 1 session idx');
  CheckEqual(0, LSub, 'row 1 title');
  K := TreeRowAt(P, A, 3, LProj, LSess, LSub);
  CheckEqual(2, LSub, 'row 3 summary2');
  CheckEqual(0, LSess, 'row 3 session idx');
  K := TreeRowAt(P, A, 4, LProj, LSess, LSub);
  CheckEqual(1, LSess, 'row 4 next session');
  K := TreeRowAt(P, A, 10, LProj, LSess, LSub);
  CheckTrue(K = trkProject, 'row 10 second project');
  CheckEqual(1, LProj, 'row 10 project idx');
  K := TreeRowAt(P, A, 99, LProj, LSess, LSub);
  CheckEqual(-1, LProj, 'row overflow project -1');
  K := TreeRowAt(P, A, -1, LProj, LSess, LSub);
  CheckEqual(-1, LProj, 'row negative project -1');
  { 折叠组：k2 只有头行，11 落到越界 }
  C[0] := 'k2';
  P := TreeBuildProjects(A, C);
  K := TreeRowAt(P, A, 10, LProj, LSess, LSub);
  CheckTrue(K = trkProject, 'collapsed second project row');
  K := TreeRowAt(P, A, 11, LProj, LSess, LSub);
  CheckEqual(-1, LProj, 'collapsed group hides sessions');
end;

procedure TestTreeFirstRow;
var
  A: TTreeSessionArray;
  P: TTreeProjectArray;
  C: TStringArray;
begin
  C := nil;
  SetLength(C, 1);
  A := MkTreeSessions;
  P := TreeBuildProjects(A, nil);
  CheckEqual(1, TreeSessionFirstRow(P, A, 0), 'first session row');
  CheckEqual(4, TreeSessionFirstRow(P, A, 1), 'second session row');
  CheckEqual(7, TreeSessionFirstRow(P, A, 2), 'third session row');
  CheckEqual(11, TreeSessionFirstRow(P, A, 3), 'other project row');
  CheckEqual(-1, TreeSessionFirstRow(P, A, 9), 'overflow');
  C[0] := 'k2';
  P := TreeBuildProjects(A, C);
  CheckEqual(-1, TreeSessionFirstRow(P, A, 3), 'collapsed hides row');
end;

procedure TestTreeFollowRows;
var
  A: TTreeSessionArray;
  P: TTreeProjectArray;
begin
  A := MkTreeSessions;
  P := TreeBuildProjects(A, nil);
  { 14 行总高，视口 6 行 }
  CheckEqual(0, TreeFollowTopSession(0, 0, P, A, 6), 'sel first stays');
  CheckEqual(1, TreeFollowTopSession(0, 1, P, A, 6), 'sel second shifts into view');
  CheckEqual(4, TreeFollowTopSession(0, 2, P, A, 6), 'sel third shifts');
  CheckEqual(8, TreeFollowTopSession(0, 3, P, A, 6), 'sel other project to bottom');
  CheckEqual(1, TreeFollowTopSession(4, 0, P, A, 6), 'back to first');
  CheckEqual(8, TreeFollowTopSession(8, 3, P, A, 6), 'stay at bottom');
  CheckEqual(8, TreeFollowTopSession(0, 9, P, A, 6), 'stale sel clamps then follows');
  SetLength(P, 0);
  CheckEqual(0, TreeFollowTopSession(3, 0, P, A, 6), 'no projects clamps to top');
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
  { 滚动数学复用控制器：Total=整列行数，会话侧只组三元组 }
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

{ 整列渲染（design5 左 32 列：y=0 工具栏 / y=2 搜索 / y=4 项目头 /
  y=5-7 会话三行 / 折叠项目 1 行） }
function MkPanelBuf: TBuffer;
begin
  Result := TBuffer.CreateFilled(TRect.Make(0, 0, 32, 16), TCell(CELL_EMPTY));
end;

procedure TestRenderPanel;
var
  B: TBuffer;
  A: TTreeSessionArray;
  P: TTreeProjectArray;
  Th: TTuiTheme;
  R: TRect;
  C: TStringArray;
begin
  C := nil;
  SetLength(C, 1);
  Th := TuiThemeBuild(ttGrokNight);
  A := MkTreeSessions;
  C[0] := 'k2';
  P := TreeBuildProjects(A, C);
  B := MkPanelBuf;
  R := TRect.Make(0, 0, 32, 16);
  TreeRenderPanel(B, R, P, A, '', 0, 0, Th);
  CheckTrue(Pos('Agents', B.RowAsString(0)) > 0, 'toolbar row');
  CheckTrue(ColorEquals(B.CellAt(2, 0)^.Fg, Th.Text), 'toolbar label text');
  CheckTrue(ColorEquals(B.CellAt(28, 0)^.Fg, Th.Dim), 'toolbar bracket dim');
  CheckTrue(ColorEquals(B.CellAt(29, 0)^.Fg, Th.Primary), 'toolbar plus primary');
  CheckTrue(ColorEquals(B.CellAt(30, 0)^.Fg, Th.Dim), 'toolbar bracket dim 2');
  CheckTrue(Pos('搜索会话…', B.RowAsString(2)) > 0, 'search row');
  CheckTrue(Pos('▼ c2pas888 ·3', B.RowAsString(4)) > 0, 'project row');
  CheckTrue(Pos('├─● 安全合并到 main', B.RowAsString(5)) > 0, 'title row');
  CheckTrue(Pos('│   刚才 turn 空转直接结束', B.RowAsString(6)) > 0,
    'summary1 row');
  CheckTrue(Pos('│   刚刚 · 12轮 · bash', B.RowAsString(7)) > 0,
    'summary2 row');
  CheckTrue(Pos('├─○ DWD 命名债务选篇', B.RowAsString(8)) > 0,
    'second session title');
  CheckTrue(Pos('└─○ auth 401 排查', B.RowAsString(11)) > 0,
    'last session uses end guide');
  CheckTrue(Pos('    昨日 · 3轮 · 未加载', B.RowAsString(13)) > 0,
    'last session summary has no bar');
  CheckTrue(Pos('▶ task888 ·1', B.RowAsString(14)) > 0, 'collapsed project row');
  CheckTrue(Pos('task888 会话', B.RowAsString(15)) = 0,
    'collapsed group hides sessions');
  { 工作中会话铺 Selection 底（x=1 起 30 格），光标行树线走 Primary }
  CheckTrue(B.CellAt(10, 5)^.Bg.Kind = ckRgb, 'working row bg is rgb');
  CheckTrue(ColorEquals(B.CellAt(10, 5)^.Bg, Th.Selection),
    'working row bg = selection');
  CheckTrue(ColorEquals(B.CellAt(2, 5)^.Fg, Th.Primary), 'cursor guide primary');
  CheckTrue(ColorEquals(B.CellAt(4, 5)^.Bg, Th.Selection), 'dot keeps selection bg');
  { 中间会话树线 Dim（design5）、末会话树线 Line 更弱 }
  CheckTrue(ColorEquals(B.CellAt(2, 8)^.Fg, Th.Dim), 'mid guide dim');
  CheckTrue(ColorEquals(B.CellAt(2, 11)^.Fg, Th.Line), 'last guide line');
  B.Free;
end;

procedure TestRenderPanelScroll;
var
  B: TBuffer;
  A: TTreeSessionArray;
  P: TTreeProjectArray;
  Th: TTuiTheme;
  R: TRect;
  LCell: AnsiString;
begin
  Th := TuiThemeBuild(ttGrokNight);
  A := MkTreeSessions;
  P := TreeBuildProjects(A, nil);   { 全展开 = 14 行 > 视口 12 }
  B := MkPanelBuf;
  R := TRect.Make(0, 0, 32, 16);
  TreeRenderPanel(B, R, P, A, '', 3, 0, Th);
  { 顶=0：内容首行 = k1 项目头 }
  CheckTrue(Pos('▼ c2pas888 ·3', B.RowAsString(4)) > 0, 'first content row');
  CheckTrue(Pos('├─● 安全合并到 main', B.RowAsString(5)) > 0,
    'first session title');
  { 顶=2：内容从 w1 摘要起（w1 块 1-3） }
  TreeRenderPanel(B, R, P, A, '', 3, 2, Th);
  CheckTrue(Pos('│   刚才 turn 空转直接结束', B.RowAsString(4)) > 0,
    'scrolled summary');
  CheckTrue(Pos('│   刚刚 · 12轮 · bash', B.RowAsString(5)) > 0,
    'scrolled summary2');
  CheckTrue(Pos('├─○ DWD 命名债务选篇', B.RowAsString(6)) > 0,
    'scrolled next session title');
  CheckTrue(Pos('▼ task888 ·1', B.RowAsString(12)) > 0, 'scrolled second project');
  CheckTrue(Pos('└─○ task888 会话', B.RowAsString(13)) > 0,
    'scrolled second project session');
  { 溢出：末列画滚动条（轨 │ / 拇指 █），次末列仍是内容 }
  { 滚动条槽 = 内容末列（x=30；宽字续格不参与，按 cell 直读） }
  LCell := CellGlyphAsString(B.CellAt(30, 4)^);
  CheckTrue((LCell = '│') or (LCell = '█'), 'scrollbar column drawn');
  B.Free;
  { 折叠 k2 后 11 行 ≤ 视口 12：不画滚动条，末列还给内容 }
  B := MkPanelBuf;
  P := TreeBuildProjects(A, ['k2']);
  TreeRenderPanel(B, R, P, A, '', 0, 0, Th);
  LCell := CellGlyphAsString(B.CellAt(30, 4)^);
  CheckTrue(LCell = ' ', 'no scrollbar when fits');
  CheckTrue(Pos('▼ c2pas888 ·3', B.RowAsString(4)) > 0, 'fits content row');
  B.Free;
end;

procedure TestRenderPanelFilter;
var
  B: TBuffer;
  A: TTreeSessionArray;
  P: TTreeProjectArray;
  Th: TTuiTheme;
  R: TRect;
begin
  Th := TuiThemeBuild(ttGrokNight);
  A := MkTreeSessions;
  P := TreeBuildProjects(A, nil);
  B := MkPanelBuf;
  R := TRect.Make(0, 0, 32, 16);
  TreeRenderPanel(B, R, P, A, 'auth', 0, 0, Th);
  CheckTrue(Pos('搜索 auth▏', B.RowAsString(2)) > 0, 'filter echo');
  B.Free;
end;

procedure TestRenderPanelDegenerate;
var
  B: TBuffer;
  A: TTreeSessionArray;
  P: TTreeProjectArray;
  Th: TTuiTheme;
begin
  Th := TuiThemeBuild(ttGrokNight);
  A := nil;
  P := nil;
  B := MkPanelBuf;
  { 空表 / 空 rect / 视口不足：只画 chrome，不越界不崩 }
  TreeRenderPanel(B, TRect.Make(0, 0, 32, 16), P, A, '', 0, 0, Th);
  CheckTrue(Pos('Agents', B.RowAsString(0)) > 0, 'empty still chrome');
  TreeRenderPanel(B, TRect.Make(0, 0, 0, 0), P, A, '', 0, 0, Th);
  TreeRenderPanel(B, TRect.Make(0, 0, 32, 3), P, A, '', 0, 0, Th);
  CheckTrue(Pos('搜索会话…', B.RowAsString(2)) > 0, 'short viewport chrome');
  B.Free;
end;

{ 显示时间与摘要2（只读面无轮数时省去中段，不编造） }
procedure TestTreeDisplayTime;
begin
  CheckEqual('12:34', TreeDisplayTime('2026-09-24T18:00:00Z',
    '2026-09-24T12:34:00Z'), 'today hh:mm');
  CheckEqual('昨日', TreeDisplayTime('2026-09-25T09:00:00Z',
    '2026-09-24T12:34:00Z'), 'yesterday');
  CheckEqual('09-20', TreeDisplayTime('2026-09-24T18:00:00Z',
    '2026-09-20T12:34:00Z'), 'older mm-dd');
  CheckEqual('', TreeDisplayTime('2026-09-24T18:00:00Z', 'garbage'),
    'bad updated');
  CheckEqual('', TreeDisplayTime('garbage', '2026-09-24T12:34:00Z'),
    'bad now');
  CheckEqual('', TreeDisplayTime('2026-09-24T18:00:00Z', '2026-09-24'),
    'too short');
end;

procedure TestSummary2NoRounds;
begin
  CheckEqual('刚刚 · 空闲', TreeSummary2('刚刚', -1, '空闲'), 'no rounds');
  CheckEqual('未加载', TreeSummary2('', -1, '未加载'), 'no time no rounds');
  CheckEqual('18:20', TreeSummary2('18:20', -1, ''), 'no state');
  CheckEqual('刚刚 · 12轮 · 空闲', TreeSummary2('刚刚', 12, '空闲'),
    'rounds kept');
end;

{ 只读 meta 桥：空会话剔除、标题回退、状态/时间/未加载、过滤 }
function MkMetas: TSessionMetaArray;
var
  A: TSessionMetaArray;
begin
  SetLength(A, 4);
  A[0] := MkMeta('s1', 'c2pas 工作');
  A[0].WorkspaceKey := 'k1';
  A[0].Root := '/home/u/projects/c2pas888';
  A[0].MessageCount := 4;
  A[0].LastUserText := '安全合并到 main 的收尾';
  A[0].Rounds := 12;
  A[0].UpdatedAt := '2026-09-24T12:34:00Z';
  A[1] := MkMeta('s2', 'c2pas 空闲');
  A[1].WorkspaceKey := 'k1';
  A[1].Root := '/home/u/projects/c2pas888';
  A[1].MessageCount := 2;
  A[1].LastUserText := 'bench harness 接线';
  A[1].Rounds := 3;
  A[1].UpdatedAt := '2026-09-23T12:34:00Z';
  A[2] := MkMeta('s3', 'task888 会话');
  A[2].WorkspaceKey := 'k2';
  A[2].Root := '/home/u/projects/task888';
  A[2].MessageCount := 2;
  A[2].UpdatedAt := '2026-09-24T11:00:00Z';
  A[3] := MkMeta('s4', '空会话');
  A[3].WorkspaceKey := 'k2';
  A[3].Root := '/home/u/projects/task888';
  A[3].MessageCount := 0;
  A[3].UpdatedAt := '2026-09-24T10:00:00Z';
  Result := A;
end;

procedure TestBuildFromMetas;
var
  A: TTreeSessionArray;
  M: TSessionMetaArray;
  I: Integer;
  LIdx: Integer;
begin
  M := MkMetas;
  A := TreeBuildFromMetas(M, 's1', rsActive, '2026-09-24T18:00:00Z',
    '运行中', '');
  CheckEqual(3, System.Length(A), 'empty session dropped');
  CheckEqual('s1', A[0].Id, 'active first');
  CheckTrue(A[0].State = tssWorking, 'current running = working');
  CheckTrue(Pos('运行中', A[0].Summary2) > 0, 'current tool state');
  CheckTrue(A[0].Summary2 <> '', 'summary2 has time');
  CheckTrue(Pos('安全合并到 main 的收尾', A[0].Summary1) > 0,
    'summary1 from meta last user text');
  CheckTrue(Pos('12轮', A[0].Summary2) > 0, 'summary2 carries rounds');
  CheckTrue(Pos('安全合并到 main 的收尾', A[1].Summary1) = 0,
    'other row keeps own summary1');
  CheckTrue(A[0].Summary2 <> A[1].Summary2, 'state differs per row');
  CheckTrue(A[1].State = tssUnloaded, 'other sessions unloaded');
  CheckTrue(Pos('未加载', A[1].Summary2) > 0, 'other tool state');
  { 未加载档按 UpdatedAt 降序：s3（09-24）先于 s2（09-23） }
  CheckEqual('s3', A[1].Id, 'unloaded sorted by updated desc');
  LIdx := -1;
  for I := 0 to System.High(A) do
    if A[I].Id = 's2' then
      LIdx := I;
  CheckTrue(LIdx >= 0, 's2 present');
  CheckTrue(A[LIdx].ProjectKey = 'k1', 'project key from meta');
  CheckEqual('c2pas888', A[LIdx].ProjectName, 'project name basename');
  CheckTrue(Pos('bench harness 接线', A[LIdx].Summary1) > 0,
    'summary1 per row from meta');
  CheckTrue(Pos('3轮', A[LIdx].Summary2) > 0, 'rounds per row from meta');
  { 过滤：只留标题命中项 }
  A := TreeBuildFromMetas(M, '', rsDone, '2026-09-24T18:00:00Z', '空闲',
    'task888');
  CheckEqual(1, System.Length(A), 'filter keeps one');
  CheckEqual('s3', A[0].Id, 'filter hit id');
end;

{ 旧档 meta 缺摘要只读键（LastUserText='' / Rounds=-1）→ 摘要1 留白、
  轮数段省去：留白优于编造（SESSION-TREE §3/§4）。 }
procedure TestBuildFromMetasLegacySummary;
var
  A: TTreeSessionArray;
  M: TSessionMetaArray;
begin
  SetLength(M, 1);
  M[0] := MkMeta('sL', '旧档会话');
  M[0].WorkspaceKey := 'k1';
  M[0].Root := '/home/u/projects/legacy';
  M[0].MessageCount := 5;
  M[0].UpdatedAt := '2026-09-24T12:34:00Z';
  M[0].LastUserText := '';
  M[0].Rounds := -1;
  A := TreeBuildFromMetas(M, '', rsDone, '2026-09-24T18:00:00Z', '空闲', '');
  CheckEqual(1, System.Length(A), 'legacy row kept');
  CheckEqual('', A[0].Summary1, 'legacy summary1 blank');
  CheckTrue(Pos('轮', A[0].Summary2) = 0, 'legacy rounds segment omitted');
  CheckTrue(A[0].Summary2 <> '', 'legacy summary2 still has time+state');
end;

var
  T: TTestSuite;
begin
  T := TTestSuite.Create('code888 tui sessiontree (SESSION-TREE)');
  T.Test('build from metas legacy summary (SESSION-TREE)',
    @TestBuildFromMetasLegacySummary);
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
  T.Test('tree follow rows', @TestTreeFollowRows);
  T.Test('tree projects', @TestTreeProjects);
  T.Test('tree rows total', @TestTreeRowsTotal);
  T.Test('tree row at', @TestTreeRowAt);
  T.Test('tree first row', @TestTreeFirstRow);
  T.Test('tree carry sel', @TestTreeCarry);
  T.Test('tree scroll ctrl reuse', @TestTreeScrollCtrl);
  T.Test('render panel', @TestRenderPanel);
  T.Test('render panel scroll', @TestRenderPanelScroll);
  T.Test('render panel filter', @TestRenderPanelFilter);
  T.Test('render panel degenerate', @TestRenderPanelDegenerate);
  T.Test('tree display time', @TestTreeDisplayTime);
  T.Test('summary2 no rounds', @TestSummary2NoRounds);
  T.Test('build from metas', @TestBuildFromMetas);
  if not T.Run then
    Halt(1);
end.
