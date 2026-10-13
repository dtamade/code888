{ SESSION-TREE.md §8 门测：短名/截断/状态/排序/过滤/行文纯函数；
  数据源走 ListRecent（调用方），本单元零 I/O；渲染验收对 design5 左 32 列。 }
program test_sessiontree;
{$mode objfpc}{$H+}
uses
  nextpas.core.base,
  nextpas.core.test,
  nextpas.core.text.utf8,
  nextpas.core.tui.base,
  nextpas.core.tui.buffer,
  nextpas.core.tui.cell,
  nextpas.core.tui.color,
  nextpas.core.tui.modifier,
  code888.session.core,
  code888.tui.app,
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

{ D-T4 CJK Backspace：真路 = TTreeCtl.ApplyMsg(TuiMsgTreeFilterSet(
  UTF8TrimLastChar(Filter)))；ApplyMsg 为 TuiDispatchMsg 直通，
  门测直调 reducer 等价真路，不自实现删逻辑、不判字节中间态 }
procedure TestFilterBackspaceCjk;
var
  S: TTuiState;
  E: array of TTuiEffect;
begin
  S := TuiStateInit;
  S.Tree.Filter := 'abc行';
  SetLength(E, 4);
  TuiDispatchMsg(S, TuiMsgTreeFilterSet(UTF8TrimLastChar(S.Tree.Filter)), E);
  CheckEqual('abc', S.Tree.Filter, 'cjk backspace one codepoint');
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
  TreeRenderPanel(B, R, P, A, '', 0, 0, Default(TTreeHit), False, Th);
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
  TreeRenderPanel(B, R, P, A, '', 3, 0, Default(TTreeHit), False, Th);
  { 顶=0：内容首行 = k1 项目头 }
  CheckTrue(Pos('▼ c2pas888 ·3', B.RowAsString(4)) > 0, 'first content row');
  CheckTrue(Pos('├─● 安全合并到 main', B.RowAsString(5)) > 0,
    'first session title');
  { 顶=2：内容从 w1 摘要起（w1 块 1-3） }
  TreeRenderPanel(B, R, P, A, '', 3, 2, Default(TTreeHit), False, Th);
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
  TreeRenderPanel(B, R, P, A, '', 0, 0, Default(TTreeHit), False, Th);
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
  H: TTreeHit;
begin
  Th := TuiThemeBuild(ttGrokNight);
  A := MkTreeSessions;
  P := TreeBuildProjects(A, nil);
  B := MkPanelBuf;
  R := TRect.Make(0, 0, 32, 16);
  { 未聚焦 + 过滤串：回显过滤串，**不画光标块**（未聚焦不假装可输入）}
  TreeRenderPanel(B, R, P, A, 'auth', 0, 0, Default(TTreeHit), False, Th);
  CheckTrue(Pos('搜索 auth', B.RowAsString(2)) > 0, 'filter echo');
  CheckTrue(Pos('▏', B.RowAsString(2)) = 0, 'no cursor when unfocused');
  CheckTrue(Pos('esc', B.RowAsString(2)) = 0, 'no esc hint when unfocused');
  { 未聚焦 + 空：占位符 }
  TreeRenderPanel(B, R, P, A, '', 0, 0, Default(TTreeHit), False, Th);
  CheckTrue(Pos('搜索会话…', B.RowAsString(2)) > 0, 'placeholder when empty');
  { 聚焦 + 过滤串：光标块落在串后（Primary）+ 右端 esc 提示 }
  TreeRenderPanel(B, R, P, A, 'auth', 0, 0, Default(TTreeHit), True, Th);
  CheckTrue(Pos('▏', B.RowAsString(2)) > 0, 'cursor when focused');
  CheckTrue(Pos('esc', B.RowAsString(2)) > 0, 'esc hint when focused');
  CheckTrue(Pos('搜索 auth▏', B.RowAsString(2)) > 0, 'cursor right after text');
  { 光标块列 = 标签 x4 + 标签宽 5（'搜索 '）+ 串宽 4（'auth'）= x13 }
  CheckTrue(ColorEquals(B.CellAt(13, 2)^.Fg, Th.Primary), 'cursor primary');
  { 聚焦 + 空串：占位符 + 光标（指示可输入）}
  TreeRenderPanel(B, R, P, A, '', 0, 0, Default(TTreeHit), True, Th);
  CheckTrue(Pos('搜索会话…', B.RowAsString(2)) > 0, 'placeholder while focused');
  CheckTrue(Pos('▏', B.RowAsString(2)) > 0, 'cursor on empty filter');
  { 超长过滤串按可见宽截断，光标块落在可见右缘、不越进 esc 区 }
  TreeRenderPanel(B, R, P, A, 'abcdefghijklmnopqrstuvwxyz0123456789', 0, 0,
    Default(TTreeHit), True, Th);
  CheckTrue(Pos('esc', B.RowAsString(2)) > 0, 'esc kept with long filter');
  CheckTrue(Pos('▏', B.RowAsString(2)) > 0, 'cursor kept with long filter');
  { hover 搜索行：文字加下划线（与其他可点面同一 hover 语汇）}
  H := Default(TTreeHit);
  H.Kind := thkSearch;
  TreeRenderPanel(B, R, P, A, 'auth', 0, 0, H, False, Th);
  CheckTrue(mbUnderlined in B.CellAt(4, 2)^.Modifier, 'hot search row');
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
  TreeRenderPanel(B, TRect.Make(0, 0, 32, 16), P, A, '', 0, 0, Default(TTreeHit), False, Th);
  CheckTrue(Pos('Agents', B.RowAsString(0)) > 0, 'empty still chrome');
  TreeRenderPanel(B, TRect.Make(0, 0, 0, 0), P, A, '', 0, 0, Default(TTreeHit), False, Th);
  TreeRenderPanel(B, TRect.Make(0, 0, 32, 3), P, A, '', 0, 0, Default(TTreeHit), False, Th);
  CheckTrue(Pos('搜索会话…', B.RowAsString(2)) > 0, 'short viewport chrome');
  B.Free;
end;

{ 指针 → 命中面（§6 鼠标段）：行归属复用 TreeRowAt，槽位列与 [+] 右端
  按渲染同一算式；越界/空表一律收敛 thkNone。 }
procedure TestTreeHit;
var
  A: TTreeSessionArray;
  P: TTreeProjectArray;
  H: TTreeHit;
  H2: TTreeHit;
begin
  A := MkTreeSessions;
  P := TreeBuildProjects(A, nil);   { 14 行 = k1 头 + 3 会话 + k2 头 + 1 会话 }
  { 工具栏 y=0：右端 3 格 = [+]（未溢出时 x=29..31） }
  H := TreeHitTest(P, A, 0, 12, 30, 0, 32, False);
  CheckTrue(H.Kind = thkNew, 'toolbar plus hit');
  H := TreeHitTest(P, A, 0, 12, 29, 0, 32, False);
  CheckTrue(H.Kind = thkNew, 'toolbar plus left edge');
  H := TreeHitTest(P, A, 0, 12, 28, 0, 32, False);
  CheckTrue(H.Kind = thkNone, 'left of plus is not a button');
  { chrome：空行与搜索框占位无命中面（诚实不假装可输入） }
  H := TreeHitTest(P, A, 0, 12, 6, 1, 32, False);
  CheckTrue(H.Kind = thkNone, 'chrome blank row');
  H := TreeHitTest(P, A, 0, 12, 6, 2, 32, False);
  CheckTrue(H.Kind = thkSearch, 'search row focuses on click');
  H := TreeHitTest(P, A, 0, 12, 6, 3, 32, False);
  CheckTrue(H.Kind = thkNone, 'chrome gap row');
  { 内容行：y=4 首行（项目头）、y=5-7 会话0 三行、y=8 会话1 标题 }
  H := TreeHitTest(P, A, 0, 12, 6, 4, 32, False);
  CheckTrue(H.Kind = thkProject, 'project header hit');
  CheckEqual(0, H.Project, 'first project index');
  H := TreeHitTest(P, A, 0, 12, 6, 5, 32, False);
  CheckTrue(H.Kind = thkSession, 'title row hits session');
  CheckEqual(0, H.Session, 'first session index');
  CheckEqual(0, H.Sub, 'sub 0 = title');
  H := TreeHitTest(P, A, 0, 12, 6, 6, 32, False);
  CheckTrue(H.Kind = thkSession, 'summary1 row hits session');
  CheckEqual(0, H.Session, 'summary1 same session');
  CheckEqual(1, H.Sub, 'sub 1 = summary1');
  H := TreeHitTest(P, A, 0, 12, 6, 7, 32, False);
  CheckEqual(2, H.Sub, 'sub 2 = summary2');
  H := TreeHitTest(P, A, 0, 12, 6, 8, 32, False);
  CheckEqual(1, H.Session, 'next session index');
  { 第二项目头 y=14（行 10）、其会话 y=15（行 11） }
  H := TreeHitTest(P, A, 0, 12, 6, 14, 32, False);
  CheckTrue(H.Kind = thkProject, 'second project header');
  CheckEqual(1, H.Project, 'second project index');
  H := TreeHitTest(P, A, 0, 12, 6, 15, 32, False);
  CheckTrue(H.Kind = thkSession, 'other project session');
  CheckEqual(3, H.Session, 'other project session index');
  { 视口随 Top 平移：Top=3 时首行是会话0 摘要2（行 3） }
  H := TreeHitTest(P, A, 3, 12, 6, 4, 32, False);
  CheckTrue(H.Kind = thkSession, 'top shifts row mapping');
  CheckEqual(0, H.Session, 'top shifted session');
  CheckEqual(2, H.Sub, 'top shifted sub');
  { 越界：x 出带 / y 出带 / 视口外 }
  H := TreeHitTest(P, A, 0, 12, -1, 5, 32, False);
  CheckTrue(H.Kind = thkNone, 'negative x');
  H := TreeHitTest(P, A, 0, 12, 32, 5, 32, False);
  CheckTrue(H.Kind = thkNone, 'x at width');
  H := TreeHitTest(P, A, 0, 12, 6, -1, 32, False);
  CheckTrue(H.Kind = thkNone, 'negative y');
  H := TreeHitTest(P, A, 0, 12, 6, 4 + 12, 32, False);
  CheckTrue(H.Kind = thkNone, 'row past viewport');
  H := TreeHitTest(P, A, 0, 0, 6, 4, 32, False);
  CheckTrue(H.Kind = thkNone, 'no visible rows');
  { 折叠 k2：其会话行不再可达（y=15 落到空行） }
  P := TreeBuildProjects(A, ['k2']);
  H := TreeHitTest(P, A, 0, 12, 6, 15, 32, False);
  CheckTrue(H.Kind = thkNone, 'collapsed group rows unreachable');
  { 空表：项目头也不命中 }
  A := nil;
  P := nil;
  H := TreeHitTest(P, A, 0, 12, 6, 4, 32, False);
  CheckTrue(H.Kind = thkNone, 'empty tree no hit');
  { 溢出：末列让给槽位（[+] 左移 1 列），槽位带含左邻 1 列容错 }
  A := MkTreeSessions;
  P := TreeBuildProjects(A, nil);
  H := TreeHitTest(P, A, 0, 12, 29, 0, 32, True);
  CheckTrue(H.Kind = thkNew, 'plus shifts left with scrollbar');
  H := TreeHitTest(P, A, 0, 12, 30, 4, 32, True);
  CheckTrue(H.Kind = thkScrollTrack, 'track column hits scrollbar');
  H := TreeHitTest(P, A, 0, 12, 29, 4, 32, True);
  CheckTrue(H.Kind = thkProject, 'one column of slop still content');
  H := TreeHitTest(P, A, 0, 12, 31, 4, 32, True);
  CheckTrue(H.Kind = thkScrollTrack, 'outer column is grab zone');
  { 不溢出：同列归内容（槽位不存在） }
  H := TreeHitTest(P, A, 0, 12, 31, 5, 32, False);
  CheckTrue(H.Kind = thkSession, 'no scrollbar = content to the edge');
  { 相等判定：同块三行互等（指针在块内移动不闪），跨会话不等 }
  H := TreeHitTest(P, A, 0, 12, 6, 5, 32, False);
  H2 := TreeHitTest(P, A, 0, 12, 20, 7, 32, False);
  CheckTrue(TreeHitEq(H, H2), 'same session block = same hover');
  H2 := TreeHitTest(P, A, 0, 12, 6, 8, 32, False);
  CheckTrue(not TreeHitEq(H, H2), 'other session = hover changed');
end;

{ 滚轮步长视口封顶（grok list_pane：小视口不一步跨过整屏） }
procedure TestTreeWheelLines;
begin
  CheckEqual(1, TreeWheelLines(3, 1), 'one visible row steps one');
  CheckEqual(1, TreeWheelLines(3, 2), 'two rows step one');
  CheckEqual(2, TreeWheelLines(3, 4), 'four rows step half');
  CheckEqual(3, TreeWheelLines(3, 8), 'eight rows keep three');
  CheckEqual(3, TreeWheelLines(3, 40), 'tall column keeps three');
  CheckEqual(1, TreeWheelLines(0, 8), 'zero lines floor to one');
  CheckEqual(1, TreeWheelLines(-3, 1), 'negative keeps magnitude floor');
end;

{ hover 呈现（§6 鼠标段）：命中面加下划线（不加底——工作中会话的
  Selection 底属状态语义，hover 不与它抢底块）}
procedure TestRenderPanelHover;
var
  B: TBuffer;
  A: TTreeSessionArray;
  P: TTreeProjectArray;
  Th: TTuiTheme;
  R: TRect;
  H: TTreeHit;
  C: AnsiString;
begin
  Th := TuiThemeBuild(ttGrokNight);
  A := MkTreeSessions;
  P := TreeBuildProjects(A, nil);
  B := MkPanelBuf;
  R := TRect.Make(0, 0, 32, 16);
  { 无 hover：不带下划线 }
  TreeRenderPanel(B, R, P, A, '', 0, 0, Default(TTreeHit), False, Th);
  CheckTrue(not (mbUnderlined in B.CellAt(7, 5)^.Modifier), 'no hot idle');
  { 命中会话0：其三行文字全部带下划线（悬停哪行都指向同一条会话）。
    取 x=6 = 文本首格（lead cell）：CJK 宽字符的续格标 Skip 不带样式，
    断言须打在 lead cell 上。}
  H := Default(TTreeHit);
  H.Kind := thkSession;
  H.Session := 0;
  H.Project := 0;
  TreeRenderPanel(B, R, P, A, '', 0, 0, H, False, Th);
  CheckTrue(mbUnderlined in B.CellAt(6, 5)^.Modifier, 'hot session title');
  CheckTrue(mbUnderlined in B.CellAt(6, 6)^.Modifier, 'hot session summary1');
  CheckTrue(mbUnderlined in B.CellAt(6, 7)^.Modifier, 'hot session summary2');
  CheckTrue(not (mbUnderlined in B.CellAt(6, 8)^.Modifier),
    'other session stays cold');
  { 工作中行仍铺 Selection 底（hover 不夺底）}
  CheckTrue(ColorEquals(B.CellAt(10, 5)^.Bg, Th.Selection),
    'hot working row keeps selection bg');
  { 项目头 hover：短名下划线，计数段（' ·3'，x=12 起）保持 Dim 无下划线 }
  H.Kind := thkProject;
  H.Session := -1;
  TreeRenderPanel(B, R, P, A, '', 0, 0, H, False, Th);
  CheckTrue(mbUnderlined in B.CellAt(5, 4)^.Modifier, 'hot project name');
  CheckTrue(not (mbUnderlined in B.CellAt(13, 4)^.Modifier),
    'project count stays cold');
  { '[+]' hover：加号带下划线，括号不带。本夹具 14 行 > 视口 12 → 末列让给
    滚动条，工具栏右端整体左移 1 列（[+]=28，括号 27/29）。}
  H.Kind := thkNew;
  H.Project := -1;
  TreeRenderPanel(B, R, P, A, '', 0, 0, H, False, Th);
  CheckTrue(mbUnderlined in B.CellAt(28, 0)^.Modifier, 'hot plus');
  CheckTrue(not (mbUnderlined in B.CellAt(27, 0)^.Modifier), 'cold bracket');
  { 滚动条 hover：拇指段提亮（可点可拖的 affordance）}
  H.Kind := thkScrollTrack;
  H.Y := 4;
  TreeRenderPanel(B, R, P, A, '', 0, 0, H, False, Th);
  C := CellGlyphAsString(B.CellAt(30, 4)^);
  CheckTrue((C = '│') or (C = '█'), 'track still drawn under hot');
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
  T.Test('filter backspace cjk (D-T4)', @TestFilterBackspaceCjk);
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
  T.Test('tree hit', @TestTreeHit);
  T.Test('tree wheel lines', @TestTreeWheelLines);
  T.Test('render panel hover', @TestRenderPanelHover);
  T.Test('tree display time', @TestTreeDisplayTime);
  T.Test('summary2 no rounds', @TestSummary2NoRounds);
  T.Test('build from metas', @TestBuildFromMetas);
  if not T.Run then
    Halt(1);
end.
