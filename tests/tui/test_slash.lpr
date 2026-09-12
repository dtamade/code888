program test_slash;

{ M13 S18 — slash 元数据/fuzzy 匹配/补全门测（UX §4）。}

{$I nextpas.core.settings.inc}

uses
  nextpas.core.test,
  code888.tui.slash;

var
  T: TTestSuite;

{ 命令表：14 命令、4 组、图标/描述齐全 }
procedure TestTable;
var
  C: TuiCommandMetaArray;
  G: TuiSlashGroup;
  I: Integer;
begin
  C := TuiSlashCommands;
  CheckEqual(14, System.Length(C), 'fourteen commands');
  CheckTrue(C[0].Group = sgSession, 'resume in session');
  CheckTrue(C[3].Group = sgRun, 'optimize in run');
  CheckTrue(C[3].Name = '/optimize', 'optimize name');
  CheckTrue(C[5].Name = '/review', 'review command present');
  CheckTrue(C[5].Group = sgRun, 'review in run');
  CheckTrue(C[6].Group = sgView, 'panels in view');
  CheckTrue(C[11].Group = sgSettings, 'compact in settings');
  CheckTrue(C[8].Name = '/todo', 'todo command present');
  CheckTrue(C[9].Name = '/plan', 'plan command present');
  CheckTrue(C[10].Name = '/mermaid', 'mermaid command present');
  CheckTrue(C[10].Group = sgView, 'mermaid in view');
  CheckTrue(C[13].Group = sgSettings, 'quit in settings');
  for I := 0 to System.Length(C) - 1 do
  begin
    CheckTrue(System.Length(C[I].Name) > 0, 'name present');
    CheckTrue(System.Length(C[I].Icon) > 0, 'icon present');
    CheckTrue(System.Length(C[I].Desc) > 0, 'desc present');
  end;
  for G := Low(TuiSlashGroup) to High(TuiSlashGroup) do
    CheckTrue(System.Length(TuiSlashGroupName(G)) > 0, 'group label');
end;

{ fuzzy：子序列匹配 + 命中区间 + 大小写不敏感 }
procedure TestMatch;
var
  H: array[0..3] of Integer;
begin
  CheckTrue(TuiSlashMatch('', '/panels', H), 'empty filter matches all');
  CheckTrue(TuiSlashMatch('st', '/status', H), 'st subsequence of status');
  CheckTrue(H[0] = 1, 'first hit at s');
  CheckTrue(H[1] = 2, 'second hit at t');
  CheckTrue(TuiSlashMatch('AN', '/panels', H), 'case insensitive');
  CheckTrue(TuiSlashMatch('sm', '/resume', H), 'sm in resume');
  CheckTrue(not TuiSlashMatch('zz', '/resume', H), 'no match');
  CheckTrue(not TuiSlashMatch('resume', '/new', H), 'longer filter no match');
  CheckTrue(TuiSlashMatch('co', '/compact', H), 'co in compact');
  CheckTrue(TuiSlashMatch('on', '/continue', H), 'on subsequence');
end;

{ Tab 补全：选中命令名 → filter }
procedure TestTab;
begin
  CheckEqual('/status', TuiSlashTabComplete('st', '/status'), 'tab fills name');
  CheckEqual('st', TuiSlashTabComplete('st', ''), 'no selection keeps filter');
end;

begin
  T := TTestSuite.Create('tui slash (M13 S18)');
  T.Test('command table', @TestTable);
  T.Test('fuzzy match', @TestMatch);
  T.Test('tab complete', @TestTab);

  if not T.Run then
    Halt(1);
end.
