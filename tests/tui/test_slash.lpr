program test_slash;

{ M13 S18 — slash 元数据/fuzzy 匹配/补全门测（UX §4）。}

{$I nextpas.core.settings.inc}

uses
  nextpas.core.test,
  code888.tui.app,
  code888.tui.slash;

var
  T: TTestSuite;

{ 按名查表项（t13j：断言一律按名不按下标——下标断言在表中间插入一条命令后
  会「碰巧还绿」：/animations 插在 compact 与 help 之间，把 C[13] 从 /quit 挪成
  /help，而两者同属 sgSettings，旧断言照样通过。静默失效的断言比没有断言坏。） }
function FindCmd(const AName: string): TuiCommandMeta;
var
  C: TuiCommandMetaArray;
  I: Integer;
begin
  C := TuiSlashCommands;
  for I := 0 to System.Length(C) - 1 do
    if C[I].Name = AName then
      Exit(C[I]);
  Result := Default(TuiCommandMeta);
  Result.Name := '';
end;

{ 命令表：15 命令、4 组、图标/描述齐全 }
procedure TestTable;
var
  C: TuiCommandMetaArray;
  G: TuiSlashGroup;
  I: Integer;
begin
  C := TuiSlashCommands;
  CheckEqual(15, System.Length(C), 'fifteen commands');
  CheckTrue(FindCmd('/resume').Group = sgSession, 'resume in session');
  CheckTrue(FindCmd('/new').Group = sgSession, 'new in session');
  CheckTrue(FindCmd('/optimize').Group = sgRun, 'optimize in run');
  CheckTrue(FindCmd('/review').Group = sgRun, 'review in run');
  CheckTrue(FindCmd('/panels').Group = sgView, 'panels in view');
  CheckTrue(FindCmd('/todo').Group = sgView, 'todo in view');
  CheckTrue(FindCmd('/plan').Group = sgView, 'plan in view');
  CheckTrue(FindCmd('/mermaid').Group = sgView, 'mermaid in view');
  CheckTrue(FindCmd('/compact').Group = sgSettings, 'compact in settings');
  CheckTrue(FindCmd('/quit').Group = sgSettings, 'quit in settings');
  { t13j：/animations 落在设置组，且排在 compact 之后（渲染序 = 分组序） }
  CheckTrue(FindCmd('/animations').Group = sgSettings,
    'animations in settings');
  CheckTrue(FindCmd('/animations').Desc = '动画开关',
    'animations desc present');
  CheckTrue(System.Length(FindCmd('/animations').Icon) > 0,
    'animations icon present');
  for I := 0 to System.Length(C) - 1 do
  begin
    CheckTrue(System.Length(C[I].Name) > 0, 'name present');
    CheckTrue(System.Length(C[I].Icon) > 0, 'icon present');
    CheckTrue(System.Length(C[I].Desc) > 0, 'desc present');
  end;
  for G := Low(TuiSlashGroup) to High(TuiSlashGroup) do
    CheckTrue(System.Length(TuiSlashGroupName(G)) > 0, 'group label');
end;

{ t13j：命令表与 TTuiCommand 枚举**集合相等**——每个枚举成员在表里恰好出现
  一次。表按分组展示、序与枚举（历史追加序）不同，所以不变式是集合不是序列；
  这条门测就是防止「加了枚举没加表项」（命令能解析却不在菜单里）或反之。 }
function CmdBareName(ACmd: TTuiCommand): string;
var
  S: string;
  I: Integer;
begin
  S := TuiCommandName(ACmd);
  I := 1;
  while (I <= System.Length(S)) and (S[I] <> ' ') do
    Inc(I);
  Result := System.Copy(S, 1, I - 1);
end;

procedure TestTableEnumParity;
var
  C: TuiCommandMetaArray;
  Cmd: TTuiCommand;
  I, N: Integer;
begin
  C := TuiSlashCommands;
  for Cmd := Low(TTuiCommand) to High(TTuiCommand) do
  begin
    if Cmd = tcUnknown then
      Continue;
    N := 0;
    for I := 0 to System.Length(C) - 1 do
      if C[I].Name = CmdBareName(Cmd) then
        Inc(N);
    CheckEqual(1, N, 'table lists ' + CmdBareName(Cmd) + ' exactly once');
  end;
  CheckEqual(Ord(High(TTuiCommand)), System.Length(C),
    'no table entry without an enum member');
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

{ T11 registry-reject-dup：注册/重名拒绝/注销/内置保护（15 内置行为不变） }
procedure TestRegistryRejectDup;
var
  R: TSlashRegistry;
  M: TuiCommandMeta;
begin
  R := SlashRegistryInit;
  CheckEqual(15, System.Length(R.Entries), 'init loads 15 builtins');
  CheckFalse(R.Open, 'registry closed by default');
  { 非法注册一律拒绝且表不变 }
  M.Name := ''; M.Group := sgView; M.Icon := '*'; M.Desc := 'empty';
  CheckFalse(SlashRegister(R, M), 'empty name rejected');
  M.Name := 'noslash';
  CheckFalse(SlashRegister(R, M), 'missing slash prefix rejected');
  M.Name := '/status';
  CheckFalse(SlashRegister(R, M), 'duplicate builtin rejected');
  CheckEqual(15, System.Length(R.Entries), 'rejections leave table intact');
  { 第三方注册成功 → 可查 → 重注拒绝 → 可注销 }
  M.Name := '/myplug'; M.Group := sgView; M.Icon := '*'; M.Desc := 'third party';
  CheckTrue(SlashRegister(R, M), 'third-party registers');
  CheckEqual(16, System.Length(R.Entries), 'table grows by one');
  CheckEqual(15, SlashLookup(R, '/myplug'), 'lookup hits new entry');
  CheckFalse(SlashRegister(R, M), 're-register same name rejected');
  CheckTrue(SlashUnregister(R, '/myplug'), 'third-party unregisters');
  CheckEqual(-1, SlashLookup(R, '/myplug'), 'lookup misses after unregister');
  CheckEqual(15, System.Length(R.Entries), 'table back to 15');
  { 内置保护 + 未知名 }
  CheckFalse(SlashUnregister(R, '/status'), 'builtin cannot unregister');
  CheckFalse(SlashUnregister(R, '/nosuch'), 'unknown cannot unregister');
  CheckEqual(15, System.Length(R.Entries), 'builtin protection keeps table');
  CheckEqual(-1, SlashLookup(R, '/nosuch'), 'lookup misses unknown');
end;

begin
  T := TTestSuite.Create('tui slash (M13 S18)');
  T.Test('command table', @TestTable);
  T.Test('table/enum parity (t13j)', @TestTableEnumParity);
  T.Test('fuzzy match', @TestMatch);
  T.Test('tab complete', @TestTab);
  T.Test('registry-reject-dup (T11)', @TestRegistryRejectDup);

  if not T.Run then
    Halt(1);
end.
