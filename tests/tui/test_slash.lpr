program test_slash;

{ M13 S18 — slash 元数据/fuzzy 匹配/补全门测（UX §4）。}

{$I nextpas.core.settings.inc}

uses
  nextpas.core.test,
  code888.tui.app,
  code888.tui.slash,
  code888.tui.settings;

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

{ 命令表：27 命令、4 组、图标/描述齐全（R-B75 +/palette；R-B37 +/permissions；P3-bptui +/breakpoint；P2-10 +/jobs；
  T-23 +/model；T-24 +/mcps；T-31 +/workflow；T-32 +/rewind；P2-166 +/sessions；
  P2-163 +/doctor） }
procedure TestTable;
var
  C: TuiCommandMetaArray;
  G: TuiSlashGroup;
  I: Integer;
begin
  C := TuiSlashCommands;
  CheckEqual(27, System.Length(C), 'twenty-seven commands');
  CheckTrue(FindCmd('/resume').Group = sgSession, 'resume in session');
  CheckTrue(FindCmd('/new').Group = sgSession, 'new in session');
  CheckTrue(FindCmd('/rewind').Group = sgSession, 'rewind in session');
  CheckTrue(FindCmd('/rewind').Desc = '回滚回合', 'rewind desc present');
  CheckTrue(FindCmd('/optimize').Group = sgRun, 'optimize in run');
  CheckTrue(FindCmd('/review').Group = sgRun, 'review in run');
  CheckTrue(FindCmd('/panels').Group = sgView, 'panels in view');
  CheckTrue(FindCmd('/todo').Group = sgView, 'todo in view');
  CheckTrue(FindCmd('/plan').Group = sgView, 'plan in view');
  CheckTrue(FindCmd('/mermaid').Group = sgView, 'mermaid in view');
  CheckTrue(FindCmd('/compact').Group = sgSettings, 'compact in settings');
  CheckTrue(FindCmd('/memo').Group = sgSettings, 'memo in settings');
  CheckTrue(FindCmd('/breakpoint').Group = sgRun, 'breakpoint in run');
  CheckTrue(FindCmd('/jobs').Group = sgRun, 'jobs in run');
  CheckTrue(FindCmd('/mcps').Group = sgRun, 'mcps in run');
  CheckTrue(FindCmd('/workflow').Group = sgRun, 'workflow in run');
  CheckTrue(FindCmd('/workflow').Desc = '工作流', 'workflow desc present');
  CheckTrue(FindCmd('/model').Group = sgSettings, 'model in settings');
  CheckTrue(FindCmd('/theme').Group = sgSettings, 'theme in settings');
  CheckTrue(FindCmd('/theme').Desc = '主题', 'theme desc present');
  CheckTrue(FindCmd('/sessions').Group = sgSession, 'sessions in session');
  CheckTrue(FindCmd('/sessions').Desc = '会话名册', 'sessions desc present');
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

{ T11 registry-reject-dup：注册/重名拒绝/注销/内置保护（27 内置；R-B75 +/palette；R-B37 +/permissions；P2-10 +/jobs、T-23 +/model、T-24 +/mcps、T-31 +/workflow、T-32 +/rewind、P2-166 +/sessions、P2-163 +/doctor） }
procedure TestRegistryRejectDup;
var
  R: TSlashRegistry;
  M: TuiCommandMeta;
begin
  R := SlashRegistryInit;
  CheckEqual(27, System.Length(R.Entries), 'init loads 27 builtins');
  CheckFalse(R.Open, 'registry closed by default');
  { 非法注册一律拒绝且表不变 }
  M.Name := ''; M.Group := sgView; M.Icon := '*'; M.Desc := 'empty';
  CheckFalse(SlashRegister(R, M), 'empty name rejected');
  M.Name := 'noslash';
  CheckFalse(SlashRegister(R, M), 'missing slash prefix rejected');
  M.Name := '/status';
  CheckFalse(SlashRegister(R, M), 'duplicate builtin rejected');
  CheckEqual(27, System.Length(R.Entries), 'rejections leave table intact');
  { 第三方注册成功 → 可查 → 重注拒绝 → 可注销 }
  M.Name := '/myplug'; M.Group := sgView; M.Icon := '*'; M.Desc := 'third party';
  CheckTrue(SlashRegister(R, M), 'third-party registers');
  CheckEqual(28, System.Length(R.Entries), 'table grows by one');
  CheckEqual(27, SlashLookup(R, '/myplug'), 'lookup hits new entry');
  CheckFalse(SlashRegister(R, M), 're-register same name rejected');
  CheckTrue(SlashUnregister(R, '/myplug'), 'third-party unregisters');
  CheckEqual(-1, SlashLookup(R, '/myplug'), 'lookup misses after unregister');
  CheckEqual(27, System.Length(R.Entries), 'table back to 27');
  { 内置保护 + 未知名 }
  CheckFalse(SlashUnregister(R, '/status'), 'builtin cannot unregister');
  CheckFalse(SlashUnregister(R, '/nosuch'), 'unknown cannot unregister');
  CheckFalse(SlashUnregister(R, '/memo'), 'memo builtin cannot unregister');
  CheckFalse(SlashUnregister(R, '/breakpoint'), 'breakpoint builtin cannot unregister');
  CheckFalse(SlashUnregister(R, '/jobs'), 'jobs builtin cannot unregister');
  CheckFalse(SlashUnregister(R, '/mcps'), 'mcps builtin cannot unregister');
  CheckFalse(SlashUnregister(R, '/workflow'), 'workflow builtin cannot unregister');
  CheckFalse(SlashUnregister(R, '/rewind'), 'rewind builtin cannot unregister');
  CheckEqual(27, System.Length(R.Entries), 'builtin protection keeps table');
  CheckEqual(-1, SlashLookup(R, '/nosuch'), 'lookup misses unknown');
end;

{ U4 设置注册表测 slash 文件是因注册表模式同源（slash T11 重名拒绝/查表同族风格复用） }
procedure TestSettingsRegisterOrder;
var
  R: TSettingsRegistry;
  D: TSettingDef;
  All: TSettingDefArray;
begin
  R := SettingsRegistryInit;
  CheckEqual(0, System.Length(R.Entries), 'settings init empty');
  D.Key := 'theme'; D.Doc := '主题'; D.Owner := soPager; D.Category := scAppearance;
  CheckTrue(SettingsRegister(R, D), 'register theme');
  D.Key := 'theme'; D.Doc := '重复'; D.Owner := soPager; D.Category := scAppearance;
  CheckFalse(SettingsRegister(R, D), 'duplicate key rejected');
  CheckEqual(1, System.Length(R.Entries), 'dup leaves table intact');
  D.Key := ''; D.Doc := '空'; D.Owner := soPager; D.Category := scAppearance;
  CheckFalse(SettingsRegister(R, D), 'empty key rejected');
  D.Key := 'mouse'; D.Doc := '鼠标'; D.Owner := soShared; D.Category := scMouse;
  CheckTrue(SettingsRegister(R, D), 'register mouse');
  D.Key := 'editor'; D.Doc := '编辑器'; D.Owner := soShell; D.Category := scEditor;
  CheckTrue(SettingsRegister(R, D), 'register editor');
  CheckEqual(0, SettingsLookup(R, 'theme'), 'lookup theme idx 0');
  CheckEqual(-1, SettingsLookup(R, 'nosuch'), 'lookup miss -1');
  All := SettingsOrderedAll(R);
  CheckEqual(3, System.Length(All), 'ordered count 3');
  CheckTrue(All[0].Category = scAppearance, 'appearance first');
  CheckTrue(All[1].Category = scMouse, 'mouse second');
  CheckTrue(All[2].Category = scEditor, 'editor third');
  CheckTrue(SettingsUnregister(R, 'mouse'), 'unregister hit');
  CheckEqual(-1, SettingsLookup(R, 'mouse'), 'lookup miss after unregister');
  CheckFalse(SettingsUnregister(R, 'nosuch'), 'unregister miss false');
end;

procedure TestSettingsUndocumentedGate;
var
  R: TSettingsRegistry;
  D: TSettingDef;
begin
  R := SettingsRegistryInit;
  D.Key := 'a'; D.Doc := '有文档'; D.Owner := soShared; D.Category := scSession;
  CheckTrue(SettingsRegister(R, D), 'register documented');
  CheckEqual(0, SettingsUndocumentedCount(R), 'all documented -> 0');
  D.Key := 'b'; D.Doc := ''; D.Owner := soShared; D.Category := scAdvanced;
  CheckTrue(SettingsRegister(R, D), 'register undocumented');
  CheckEqual(1, SettingsUndocumentedCount(R), 'one missing doc -> 1');
end;

{ U4 默认播种幂等（生产装配每次启动调 EnsureDefaultSettings，不翻倍） }
procedure TestSettingsEnsureDefaultsIdempotent;
var
  R: TSettingsRegistry;
  N1, N2, G1, G2: Integer;
begin
  R := SettingsRegistryInit;
  N1 := SettingsEnsureDefaults(R);
  { E4：注册表 21 个有消费者的键（5 基础 + 16 `tui.editor.*`；无消费者的
    键已撤下；P2-170 追加 `tui.reduced_motion`）。 }
  CheckEqual(21, N1, 'defaults register exactly twenty-one wired keys');
  N2 := SettingsEnsureDefaults(R);
  CheckEqual(N1, N2, 'second ensure adds nothing');
  CheckEqual(N1, System.Length(R.Entries), 'return equals table size');
  G1 := EnsureDefaultSettings;
  G2 := EnsureDefaultSettings;
  CheckEqual(G1, G2, 'global ensure idempotent');
  CheckEqual(21, G1, 'global defaults twenty-one wired keys');
end;

{ U4 默认全文档（launch 文档门正常零输出零噪音的生产前提） }
procedure TestSettingsDefaultsDocumented;
var
  D: TSettingsRegistry;
begin
  EnsureDefaultSettings;
  D := DefaultSettings;
  CheckEqual(21, System.Length(D.Entries), 'twenty-one wired defaults present');
  CheckEqual(0, SettingsUndocumentedCount(D), 'defaults fully documented');
  CheckTrue(SettingsLookup(D, 'tui.theme') >= 0, 'tui.theme registered');
end;

{ U4 展示纯面：行数=表项数，分类序与 OrderedAll 同源，行含键与文档。
  E4：注册表 21 个有消费者的键（5 基础 + 16 编辑器），分类末位为
  [编辑器]（枚举序 外观→鼠标→编辑器）；生效值经 SettingsSetEffective 上屏。 }
procedure TestSettingsHelpRowsOrder;
var
  D: TSettingsRegistry;
  Rows: TSettingsHelpRows;
  I, J: Integer;
  Found: Boolean;
  LRemoved: array[0..4] of string;
begin
  EnsureDefaultSettings;
  D := DefaultSettings;
  CheckEqual(21, System.Length(D.Entries), 'twenty-one wired keys only');
  CheckTrue(SettingsSetEffective(D, 'tui.theme', 'tokyo-night'),
    'effective value written');
  CheckTrue(SettingsSetEffective(D, 'tui.reduced_motion', 'on'),
    'reduced motion effective value written');
  CheckFalse(SettingsSetEffective(D, 'tui.editor.vim', 'on'),
    'removed key not registered');
  Rows := SettingsHelpRows(D);
  CheckEqual(System.Length(D.Entries), System.Length(Rows), 'one row per entry');
  CheckTrue(System.Pos('[外观]', Rows[0]) = 1, 'appearance first');
  CheckTrue(System.Pos('tui.animations', Rows[0]) > 0, 'animations before theme');
  CheckTrue(System.Pos('tui.reduced_motion = on', Rows[1]) > 0,
    'reduced motion row second with effective value');
  CheckTrue(System.Pos('tui.theme', Rows[2]) > 0, 'theme row third');
  CheckTrue(System.Pos('tui.theme = tokyo-night', Rows[2]) > 0,
    'row shows effective theme value');
  CheckTrue(System.Pos('[鼠标]', Rows[3]) = 1, 'mouse block after appearance');
  CheckTrue(System.Pos('[编辑器]', Rows[5]) = 1, 'editor block after mouse');
  CheckTrue(System.Pos('[编辑器]',
    Rows[System.Length(Rows) - 1]) = 1, 'editor last');
  Found := False;
  for I := 0 to System.Length(Rows) - 1 do
  begin
    CheckTrue(System.Pos(' - ', Rows[I]) > 0, 'row carries key and doc');
    if System.Pos('tui.theme', Rows[I]) > 0 then
      Found := True;
  end;
  CheckTrue(Found, 'theme row present');
  { 撤下键零残留（决策表第二去向的唯一可证形态）。 }
  LRemoved[0] := 'tui.editor.vim';
  LRemoved[1] := 'tui.agent.autonomy';
  LRemoved[2] := 'tui.privacy.telemetry';
  LRemoved[3] := 'tui.session.autosave';
  LRemoved[4] := 'tui.advanced.debug';
  for I := 0 to High(LRemoved) do
  begin
    CheckTrue(SettingsLookup(D, LRemoved[I]) < 0, LRemoved[I] + ' removed');
    Found := False;
    for J := 0 to System.Length(Rows) - 1 do
      if System.Pos(LRemoved[I], Rows[J]) > 0 then
        Found := True;
    CheckFalse(Found, LRemoved[I] + ' absent from rows');
  end;
end;

{ launch 警告分支纯判据：默认 Undocumented=0 不告（零噪音），缺文档则告 }
procedure TestSettingsWarningBranch;
var
  D: TSettingsRegistry;
  R: TSettingsRegistry;
  Def: TSettingDef;
begin
  EnsureDefaultSettings;
  D := DefaultSettings;
  CheckFalse(SettingsUndocumentedCount(D) > 0, 'defaults stay silent');
  R := SettingsRegistryInit;
  Def.Key := 'tui.x'; Def.Doc := ''; Def.Owner := soShared;
  Def.Category := scAdvanced;
  CheckTrue(SettingsRegister(R, Def), 'register undocumented');
  CheckTrue(SettingsUndocumentedCount(R) > 0, 'undocumented trips warning');
end;

{ D2 未知命令友好行（TC-EDGE-003）：空 filter 沿旧空态文案；
  非空带原文 + /help 指引；宽零回 ''；窄宽截断不断半。 }
procedure TestUnknownText;
begin
  CheckEqual('no matching commands', TuiSlashUnknownText('', 80),
    'empty filter keeps legacy empty line');
  CheckEqual('', TuiSlashUnknownText('/not-a-cmd', 0),
    'zero width returns empty');
  CheckTrue(Pos('/not-a-cmd', TuiSlashUnknownText('/not-a-cmd', 80)) > 0,
    'unknown echoes filter');
  CheckTrue(Pos('/help', TuiSlashUnknownText('/not-a-cmd', 80)) > 0,
    'unknown points to /help');
  CheckTrue(TuiSlashUnknownText('/not-a-cmd', 80) <>
    TuiSlashEmptyText(80), 'unknown differs from plain empty');
end;

begin
  T := TTestSuite.Create('tui slash (M13 S18)');
  T.Test('command table', @TestTable);
  T.Test('table/enum parity (t13j)', @TestTableEnumParity);
  T.Test('fuzzy match', @TestMatch);
  T.Test('tab complete', @TestTab);
  T.Test('unknown command friendly line (D2)', @TestUnknownText);
  T.Test('registry-reject-dup (T11)', @TestRegistryRejectDup);
  T.Test('settings register/order (U4)', @TestSettingsRegisterOrder);
  T.Test('settings undocumented gate (U4)', @TestSettingsUndocumentedGate);
  T.Test('settings defaults idempotent (U4)', @TestSettingsEnsureDefaultsIdempotent);
  T.Test('settings defaults documented (U4)', @TestSettingsDefaultsDocumented);
  T.Test('settings help rows order (U4)', @TestSettingsHelpRowsOrder);
  T.Test('settings warning branch (U4)', @TestSettingsWarningBranch);

  if not T.Run then
    Halt(1);
end.
