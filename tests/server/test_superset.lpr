program test_superset;
{$I nextpas.core.settings.inc}

uses
  nextpas.core.test,
  nextpas.core.base,
  nextpas.core.time,
  nextpas.core.text.conv,
  nextpas.core.json,
  nextpas.core.json.value,
  nextpas.core.text.utf8,
  nextpas.core.fs,
  nextpas.core.platform.env,
  code888.version,
  code888.protocol,
  code888.session,
  code888.shared.tokens,
  code888.shared.jsonscalar,
  code888.shared.text,
  code888.shared.shell,
  code888.server.superset,
  code888.server.presence,
  code888.tui.tree,
  test_daemon_fixture;

var
  T: TTestSuite;

{ 测试暂存根：经共享夹具登记（T-4 同族）。本套件此前用 GetTempDir + 固定名，
  既不回收、也给跨运行复用留了门——现在统一走 TestTempHome。 }
function TestTmpRoot(const AName: string): string;
begin
  Result := TestTempHome(AName, GetTempDir);
end;

procedure TestTruncates80_NotSplitUTF8;
var
  S, Trunc: string;
  I: Integer;
  Row: TSupersetRow;
  Child: TChildSummary;
begin
  S := '';
  for I := 1 to 100 do
    S := S + '中';
  Child := Default(TChildSummary);
  Row := BuildSupersetRow('sess-1', S, Child, 0, '', '');
  Trunc := Row.DisplayTitle;
  CheckTrue(UTF8IsValid(PByte(PAnsiChar(Trunc)), SizeUInt(Length(Trunc))), 'ValidUTF8 after 80ch trunc');
  CheckTrue(UTF8Length(Trunc) = 80, '80 chars after trunc');
  CheckTrue(Length(Trunc) <= 80 * 3, 'Length <=240 bytes');
  CheckTrue(Length(Trunc) <= Length(S), 'truncated not longer');
  CheckTrue(Trunc <> S, 'was truncated');
end;

{ S6：presence 标题截断（帽 72 冻结 + 码位安全不劈半 + 超帽 '…' 一字）。 }
procedure TestPresenceTitleTruncate72;
var
  S, Trunc: string;
  I: Integer;
  Arr: TForeignSessionArray;
  Err: string;
begin
  S := 'ok';
  Trunc := TruncateTitleChars(S, 72);
  CheckEqual('ok', Trunc, 'short title unchanged');
  S := '';
  for I := 1 to 100 do
    S := S + 'a';
  Trunc := TruncateTitleChars(S, 72);
  CheckTrue(Length(Trunc) < Length(S), 'long ascii truncated');
  CheckTrue(Pos('…', Trunc) > 0, 'truncated carries ellipsis');
  S := '';
  for I := 1 to 100 do
    S := S + '中';
  Trunc := TruncateTitleChars(S, 72);
  CheckTrue(UTF8IsValid(PByte(PAnsiChar(Trunc)), SizeUInt(Length(Trunc))), 'ValidUTF8 after 72ch trunc');
  CheckTrue(UTF8Length(Trunc) <= 73, '72 chars plus ellipsis at most');
  CheckTrue(Length(Trunc) <= Length(S), 'truncated not longer');
  CheckEqual('', TruncateTitleChars(S, 0), 'non-positive cap empty');
  CheckEqual('', TruncateTitleChars('', 72), 'empty title empty');
  Arr := nil;
  Err := '';
  Arr := TryForeignSessions('', '', '', 0, Err);
  CheckTrue((Err <> '') and (Arr = nil), 'empty home fails closed');
end;

procedure TestChildSummary_Counts;
var
  Child: TChildSummary;
  Row: TSupersetRow;
  J: string;
  Doc: IJsonDocument;
  V: TJsonValue;
begin
  Child.AssistantLines := 5;
  Child.ToolCount := 2;
  Child.FailedCount := 1;
  Child.TokenSummary := '1.5K';
  Row := BuildSupersetRow('sess-2', 'hello', Child, 1234567890, 'repo/branch', 'idle');
  CheckEqual(2, Row.ChildSummary.ToolCount, 'ToolCount 2');
  CheckEqual(1, Row.ChildSummary.FailedCount, 'FailedCount 1');
  CheckEqual(5, Row.ChildSummary.AssistantLines, 'AssistantLines 5');
  CheckEqual('1.5K', Row.ChildSummary.TokenSummary, 'TokenSummary passthrough');
  CheckEqual('sess-2', Row.Id, 'Id preserved');
  J := SupersetRowToJson(Row);
  Doc := JsonParse(J);
  CheckTrue(not Doc.HasError, 'json valid');
  V := Doc.Root.ObjectGet('childSummary');
  CheckTrue(V.IsValid and V.IsObject, 'childSummary object');
  CheckEqual(Int64(2), JsonIntField(V, 'toolCount', -1), 'json toolCount');
  CheckEqual(Int64(1), JsonIntField(V, 'failedCount', -1), 'json failedCount');
end;

procedure TestTokenSummary_Compact;
begin
  { 阈值单源 pin：version D1-D4（改值即红） }
  CheckEqual(Int64(1000), Int64(CODE888_TUI_TOKENS_D1), 'D1 1000');
  CheckEqual(Int64(1000000), Int64(CODE888_TUI_TOKENS_D2), 'D2 1M');
  CheckEqual(Int64(1000000000), Int64(CODE888_TUI_TOKENS_D3), 'D3 1B');
  CheckEqual(Int64(1000000000000), CODE888_TUI_TOKENS_D4, 'D4 1T');
  { 共享单源直调（S42 half-up）：边界进位钉住 }
  CheckEqual('1.5K', code888.shared.tokens.FormatTokensCompact(1500), '1500 -> 1.5K compact');
  CheckEqual('1.05K', code888.shared.tokens.FormatTokensCompact(1050), '1050 -> 1.05K');
  CheckEqual('1000K', code888.shared.tokens.FormatTokensCompact(999999), '999999 -> 1000K carry');
  CheckEqual('0', code888.shared.tokens.FormatTokensCompact(-5), 'negative clamp');
  CheckEqual('0', code888.shared.tokens.FormatTokensCompact(0), 'zero');
  CheckEqual('1M', code888.shared.tokens.FormatTokensCompact(1000000), '1M');
  CheckEqual('1B', code888.shared.tokens.FormatTokensCompact(1000000000), '1B');
  CheckEqual('1T', code888.shared.tokens.FormatTokensCompact(1000000000000), '1T');
  { G15 删除等价门测：中间层 tree.tokens 已删；外层 tree 薄包装（deprecated
    一轮）与单源 parity，边界全覆盖，驱动真实函数 }
  CheckEqual(code888.shared.tokens.FormatTokensCompact(1500), code888.tui.tree.FormatTokensCompact(1500), 'tui.tree parity 1500');
  CheckEqual(code888.shared.tokens.FormatTokensCompact(1050), code888.tui.tree.FormatTokensCompact(1050), 'tui.tree parity 1050');
  CheckEqual(code888.shared.tokens.FormatTokensCompact(999999), code888.tui.tree.FormatTokensCompact(999999), 'tui.tree parity carry');
  CheckEqual(code888.shared.tokens.FormatTokensCompact(0), code888.tui.tree.FormatTokensCompact(0), 'tui.tree parity zero');
  CheckEqual(code888.shared.tokens.FormatTokensCompact(-5), code888.tui.tree.FormatTokensCompact(-5), 'tui.tree parity negative');
  CheckEqual(code888.shared.tokens.FormatTokensCompact(1000000), code888.tui.tree.FormatTokensCompact(1000000), 'tui.tree parity 1M');
end;

procedure TestSessionChildSummary;
var
  Home, WSKey, SessId: string;
  S: TSession;
  C: TChildSummary;
  Msg: TMessage;
  Res: TToolResult;
begin
  Home := TestTempHome('superset-child-test');
  if Exists(Home) then
    RemoveAll(Home);
  MkdirAll(Home);
  platform_env_set('CODE888_HOME', PAnsiChar(AnsiString(Home)));
  try
    WSKey := EncodeWorkspaceKey(TestTmpRoot('ws-superset-child'));
    SessId := 'sess-child-test-1';
    S := TSession.Create(SessId, TestTmpRoot('ws-superset-child'));
    try
      S.EnablePersist(Home, WSKey);
      Msg := MakeMessage(S.NextId('msg'), mrUser, [MakeTextPart('hello user')]);
      S.RecordMessage(Msg);
      Msg := MakeMessage(S.NextId('msg'), mrAssistant, [MakeTextPart('assistant reply')]);
      Msg.Budget.TokensUsed := 1500;
      S.RecordMessage(Msg);
      Res := MakeToolResultOkText('c1', 'ok');
      Msg := MakeMessage(S.NextId('msg'), mrTool, [MakeToolResultPart(Res)]);
      S.RecordMessage(Msg);
      Res := MakeToolResultError('c2', esExecuting, 'boom');
      Msg := MakeMessage(S.NextId('msg'), mrTool, [MakeToolResultPart(Res)]);
      S.RecordMessage(Msg);
      S.FlushPersist;
    finally
      S.Free;
    end;
    C := SessionChildSummary(SessId);
    CheckEqual(2, C.ToolCount, 'SessionChildSummary ToolCount 2');
    CheckEqual(1, C.FailedCount, 'SessionChildSummary Failed 1');
    CheckEqual('1.5K', C.TokenSummary, 'SessionChildSummary TokenSummary 1.5K');
  finally
    platform_env_unset('CODE888_HOME');
  end;
end;

{ L2-3：本地快照两形（真会话驱动：OpenOrCreate + 两消息落盘 → peek
  meta 全键 JSON 含 id，plain 行三段 msgs=2；与远端列同序）。 }
procedure TestL23LocalSnapshotRenders;
var
  Home, WSKey: string;
  S: TSession;
  Msg: TMessage;
  J, Txt: string;
begin
  Home := TestTempHome('superset-l23');
  if Exists(Home) then
    RemoveAll(Home);
  MkdirAll(Home);
  platform_env_set('CODE888_HOME', PAnsiChar(AnsiString(Home)));
  try
    WSKey := EncodeWorkspaceKey(TestTmpRoot('ws-superset-l23'));
    S := TSession.Create('sess-l23', TestTmpRoot('ws-superset-l23-raw'));
    try
      S.EnablePersist(Home, WSKey);
      Msg := MakeMessage(S.NextId('msg'), mrUser, [MakeTextPart('hi')]);
      S.RecordMessage(Msg);
      Msg := MakeMessage(S.NextId('msg'), mrAssistant, [MakeTextPart('yo')]);
      S.RecordMessage(Msg);
      S.FlushPersist;
    finally
      S.Free;
    end;
    S := LoadSessionById(Home, 'sess-l23');
    try
      J := LocalSnapshotToJson(S.Id, S.WorkspaceKey);
      CheckTrue(Pos('"id":"sess-l23"', J) > 0, 'local json carries id');
      CheckTrue(Pos('"message_count":2', J) > 0, 'local json counts 2');
      Txt := LocalSnapshotToPlain(S.Id, S.WorkspaceKey);
      CheckTrue(Pos('sess-l23 Idle msgs=2 events=', Txt) = 1, 'local plain row head');
    finally
      S.Free;
    end;
  finally
    platform_env_unset('CODE888_HOME');
  end;
end;

{ R898：meta.json 是**可重建缓存**（session CONTRACT §119 权威 = events.jsonl
  重放）。缓存缺失/损坏时快照必须回退真源取真实计数，绝不能谎报 0/0
  （实测缺陷：删 meta 后 `session state` 说 msgs=0 events=0，而同一会话
  `export` 能完整重放出 2 条消息）。 }
procedure TestL23LocalSnapshotMetaRebuild;
var
  Home, WSKey, Dir, MetaP, Txt, J: string;
  S: TSession;
  Msg: TMessage;
begin
  Home := TestTempHome('superset-meta-rebuild');
  if Exists(Home) then
    RemoveAll(Home);
  MkdirAll(Home);
  platform_env_set('CODE888_HOME', PAnsiChar(AnsiString(Home)));
  try
    WSKey := EncodeWorkspaceKey(TestTmpRoot('ws-meta-rebuild'));
    S := TSession.Create('sess-meta-rebuild', TestTmpRoot('ws-meta-rebuild-raw'));
    try
      S.EnablePersist(Home, WSKey);
      Msg := MakeMessage(S.NextId('msg'), mrUser, [MakeTextPart('hi')]);
      S.RecordMessage(Msg);
      Msg := MakeMessage(S.NextId('msg'), mrAssistant, [MakeTextPart('yo')]);
      S.RecordMessage(Msg);
      S.FlushPersist;
    finally
      S.Free;
    end;

    Dir := SessionPersistPath(Home, WSKey, 'sess-meta-rebuild');
    MetaP := PathJoin2(Dir, 'meta.json');

    { 基线：缓存在场 }
    Txt := LocalSnapshotToPlain('sess-meta-rebuild', WSKey);
    CheckTrue(Pos('msgs=2', Txt) > 0, 'baseline msgs=2');

    { 缓存删除 → 回退真源重放，仍须真实计数（R898 修复点） }
    if Exists(MetaP) then
      RemoveAll(MetaP);
    Txt := LocalSnapshotToPlain('sess-meta-rebuild', WSKey);
    CheckTrue(Pos('msgs=2', Txt) > 0, 'meta removed -> msgs still 2 (replay)');
    CheckFalse(Pos('msgs=0', Txt) > 0, 'meta removed -> never 0 lie');

    { 缓存损坏（非法 JSON）→ 同样回退真源 }
    WriteFileText(MetaP, '{not json', PermDefault);
    Txt := LocalSnapshotToPlain('sess-meta-rebuild', WSKey);
    CheckTrue(Pos('msgs=2', Txt) > 0, 'meta corrupt -> msgs still 2 (replay)');

    { R898 第二面：**JSON 面同源修复**——meta 不可用时不得输出
      message_count/event_count = 0（与 plain 面同一谎报模式）。 }
    if Exists(MetaP) then
      RemoveAll(MetaP);
    J := LocalSnapshotToJson('sess-meta-rebuild', WSKey);
    CheckTrue(Pos('"message_count":2', J) > 0,
      'json face: meta gone -> message_count 2 (replay)');
    CheckFalse(Pos('"message_count":0', J) > 0,
      'json face: never reports 0 messages');
    { event_count 非零即证重放生效（不钉具体数——事件数随记录路径可能变，
      本腿只锁「不许是 0」这条诚实性）。 }
    CheckFalse(Pos('"event_count":0', J) > 0,
      'json face: event_count rebuilt (not 0)');

    { 真源也坏（两个持久文件都没了）→ 诚实 0/0，不抛 }
    if Exists(MetaP) then
      RemoveAll(MetaP);
    RemoveAll(PathJoin2(Dir, 'events.jsonl'));
    Txt := LocalSnapshotToPlain('sess-meta-rebuild', WSKey);
    CheckEqual('sess-meta-rebuild Idle msgs=0 events=0', Txt,
      'both gone -> honest 0/0 (no throw)');

    { 完全未知的 id → 同样 fail-soft 0/0（快照面不抛） }
    Txt := LocalSnapshotToPlain('sess-absent-xyz', WSKey);
    CheckTrue(Pos('msgs=0 events=0', Txt) > 0, 'absent id stays fail-soft');
  finally
    platform_env_unset('CODE888_HOME');
    RemoveAll(Home);
  end;
end;

{ L2-3：快照 plain 缺键即 False（fail-closed，不编造行）。 }
procedure TestL23SnapshotPlainEdges;
var
  Txt, Err: string;
begin
  CheckFalse(DaemonSnapshotToPlain('{"messages":1,"events":1}', 's', Txt, Err), 'missing state false');
  CheckTrue(Err <> '', 'missing state has reason');
  CheckFalse(DaemonSnapshotToPlain('{"state":"Idle","events":1}', 's', Txt, Err), 'missing messages false');
  CheckFalse(DaemonSnapshotToPlain('not json', 's', Txt, Err), 'bad frame false');
  CheckTrue(DaemonSnapshotToPlain('{"state":"Idle","messages":0,"events":0}', 's0', Txt, Err), 'empty ok');
  CheckEqual('s0 Idle msgs=0 events=0', Txt, 'empty row');
end;

{ L2-4：rules 文本抽取（rules 串即行协议；缺键/非串/坏帧即 False）。 }
procedure TestL24RulesTextEdges;
var
  Txt, Err: string;
begin
  CheckTrue(DaemonRulesToText('{"rules":"profile: workspace\n"}', Txt, Err), 'rules ok');
  CheckEqual('profile: workspace' + #10, Txt, 'rules text carried');
  CheckFalse(DaemonRulesToText('{"norules":1}', Txt, Err), 'missing rules false');
  CheckTrue(Err <> '', 'missing rules has reason');
  CheckFalse(DaemonRulesToText('{"rules":7}', Txt, Err), 'non-string rules false');
  CheckFalse(DaemonRulesToText('not json', Txt, Err), 'bad frame false');
end;

{ P2-127：daemon 文面单源直测（十一纯函数，DaemonListSessions 三腿 +
  DaemonSnapshotToPlain 五腿 + DaemonRulesToText 三腿生产同调：纯函数同参确定 +
  字面全串十一钉住 + 真路十一腿等值；改词即十一处生产 + 本腿同红） }
procedure TestDaemonTextSingleSource;
var
  Txt, Err: string;
begin
  CheckEqual(DaemonListNotJsonText, DaemonListNotJsonText,
    'list-not-json wrapper deterministic');
  CheckEqual('daemon list: result is not JSON', DaemonListNotJsonText, 'list-not-json pinned');
  CheckEqual('daemon list: result is not an object', DaemonListNotObjectText, 'list-not-object pinned');
  CheckEqual('daemon list: missing sessions array', DaemonListMissingSessionsText, 'list-missing-sessions pinned');
  CheckEqual('daemon snapshot: result is not JSON', DaemonSnapshotNotJsonText, 'snap-not-json pinned');
  CheckEqual('daemon snapshot: result is not an object', DaemonSnapshotNotObjectText, 'snap-not-object pinned');
  CheckEqual('daemon snapshot: missing state', DaemonSnapshotMissingStateText, 'snap-missing-state pinned');
  CheckEqual('daemon snapshot: missing messages', DaemonSnapshotMissingMessagesText, 'snap-missing-messages pinned');
  CheckEqual('daemon snapshot: missing events', DaemonSnapshotMissingEventsText, 'snap-missing-events pinned');
  CheckEqual('daemon rules: result is not JSON', DaemonRulesNotJsonText, 'rules-not-json pinned');
  CheckEqual('daemon rules: result is not an object', DaemonRulesNotObjectText, 'rules-not-object pinned');
  CheckEqual('daemon rules: missing rules', DaemonRulesMissingRulesText, 'rules-missing-rules pinned');
  CheckFalse(DaemonListToPlain('not json', Txt, Err), 'list bad frame false');
  CheckEqual(DaemonListNotJsonText, Err, 'true-path list-not-json equal');
  CheckFalse(DaemonListToPlain('[1]', Txt, Err), 'list not-object false');
  CheckEqual(DaemonListNotObjectText, Err, 'true-path list-not-object equal');
  CheckFalse(DaemonListToPlain('{"nope":1}', Txt, Err), 'list missing sessions false');
  CheckEqual(DaemonListMissingSessionsText, Err, 'true-path list-missing-sessions equal');
  CheckFalse(DaemonSnapshotToPlain('not json', 's', Txt, Err), 'snap bad frame false');
  CheckEqual(DaemonSnapshotNotJsonText, Err, 'true-path snap-not-json equal');
  CheckFalse(DaemonSnapshotToPlain('[1]', 's', Txt, Err), 'snap not-object false');
  CheckEqual(DaemonSnapshotNotObjectText, Err, 'true-path snap-not-object equal');
  CheckFalse(DaemonSnapshotToPlain('{"messages":1,"events":1}', 's', Txt, Err), 'snap missing state false');
  CheckEqual(DaemonSnapshotMissingStateText, Err, 'true-path snap-missing-state equal');
  CheckFalse(DaemonSnapshotToPlain('{"state":"Idle","events":1}', 's', Txt, Err), 'snap missing messages false');
  CheckEqual(DaemonSnapshotMissingMessagesText, Err, 'true-path snap-missing-messages equal');
  CheckFalse(DaemonSnapshotToPlain('{"state":"Idle","messages":0}', 's', Txt, Err), 'snap missing events false');
  CheckEqual(DaemonSnapshotMissingEventsText, Err, 'true-path snap-missing-events equal');
  CheckFalse(DaemonRulesToText('not json', Txt, Err), 'rules bad frame false');
  CheckEqual(DaemonRulesNotJsonText, Err, 'true-path rules-not-json equal');
  CheckFalse(DaemonRulesToText('[1]', Txt, Err), 'rules not-object false');
  CheckEqual(DaemonRulesNotObjectText, Err, 'true-path rules-not-object equal');
  CheckFalse(DaemonRulesToText('{"norules":1}', Txt, Err), 'rules missing rules false');
  CheckEqual(DaemonRulesMissingRulesText, Err, 'true-path rules-missing-rules equal');
end;

{ D5 纯数据等价覆盖：shared 四单元在既有 test_superset 二进制内补用例（不新增 Makefile 目标；RetryWait 仅测 nil/非正零等待快返，不测时序）。 }
procedure TestSharedTokensExtraBoundaries;
begin
  CheckEqual('999', code888.shared.tokens.FormatTokensCompact(999), '999 passthrough');
  CheckEqual('1K', code888.shared.tokens.FormatTokensCompact(1000), '1000 -> 1K');
  CheckFalse(code888.shared.tokens.RetryWait(nil, 0), 'RetryWait nil/0 absorbs False');
  CheckFalse(code888.shared.tokens.RetryWait(nil, -5), 'RetryWait nil/negative absorbs False');
end;

procedure TestSharedJsonScalarDefaults;
var
  Doc: IJsonDocument;
  V: string;
begin
  Doc := JsonParse('{"name":"a","n":7,"b":true}');
  CheckTrue(not Doc.HasError, 'scalar fixture parses');
  CheckEqual('a', JsonScalarStr(Doc.Root, 'name', 'def'), 'str hit');
  CheckEqual('def', JsonScalarStr(Doc.Root, 'missing', 'def'), 'str missing default');
  CheckEqual('def', JsonScalarStr(Doc.Root, 'n', 'def'), 'str wrong type default');
  CheckEqual(Int64(7), JsonScalarInt(Doc.Root, 'n', -1), 'int hit');
  CheckEqual(Int64(-1), JsonScalarInt(Doc.Root, 'name', -1), 'int wrong type default');
  CheckTrue(JsonScalarBool(Doc.Root, 'b', False), 'bool hit');
  CheckTrue(JsonScalarBool(Doc.Root, 'missing', True), 'bool missing default');
  CheckTrue(TryJsonScalarStr('{"k":"v"}', 'k', V), 'text entry hit');
  CheckEqual('v', V, 'text entry value');
  CheckFalse(TryJsonScalarStr('{"k":7}', 'k', V), 'text entry wrong type false');
  CheckFalse(TryJsonScalarStr('not json', 'k', V), 'text entry bad json false');
  CheckFalse(TryJsonScalarStr('', 'k', V), 'text entry empty false');
end;

procedure TestSharedTextPure;
begin
  CheckEqual('lf', TextDetectLineEnding('a' + #10), 'detect lf');
  CheckEqual('crlf', TextDetectLineEnding('a' + #13 + #10), 'detect crlf');
  CheckEqual('cr', TextDetectLineEnding('a' + #13 + 'b'), 'detect cr');
  CheckEqual('none', TextDetectLineEnding('abc'), 'detect none');
  CheckEqual('a' + #10 + 'b' + #10 + 'c',
    TextNormalizeToLF('a' + #13 + #10 + 'b' + #13 + 'c'), 'normalize CRLF+CR to LF');
  CheckEqual('a' + #13 + #10 + 'b',
    TextConvertBackToEOL('a' + #10 + 'b', 'crlf'), 'convert back crlf');
  CheckEqual('a', StripOneTrailingNewline('a' + #10), 'strip LF');
  CheckEqual('a', StripOneTrailingNewline('a' + #13 + #10), 'strip CRLF');
  CheckTrue(HasUtf8Bom(#$EF + #$BB + #$BF + 'hi'), 'has BOM');
  CheckFalse(HasUtf8Bom('hi'), 'no BOM');
  CheckEqual('hi', StripUtf8Bom(#$EF + #$BB + #$BF + 'hi'), 'strip BOM');
  CheckEqual('ascii', SniffTextKind('hi'), 'sniff ascii');
  CheckEqual('utf8', SniffTextKind(#$C3 + #$A9), 'sniff utf8');
  CheckEqual('binary', SniffTextKind('a' + #0 + 'b'), 'sniff binary on NUL');
end;

procedure TestSharedShellPure;
var
  A: TStringArray;
begin
  CheckEqual('bash', ShellKindNormalize(' Bash '), 'normalize trim+lower');
  CheckTrue(IsKnownShell('bash'), 'known bash');
  CheckFalse(IsKnownShell('fish'), 'unknown fish');
  CheckFalse(IsKnownShell('git-bash'), 'git-bash not in known set');
  CheckEqual('&', ShellChainSeparator('cmd'), 'cmd chains &');
  CheckEqual(';', ShellChainSeparator('bash'), 'posix chains ;');
  CheckEqual(';', ShellChainSeparator('fish'), 'unknown chains ; default');
  CheckTrue(ShellHasUnixUtils('bash', 'linux'), 'bash linux has utils');
  CheckFalse(ShellHasUnixUtils('bash', 'win32'), 'bash win32 no utils');
  CheckTrue(ShellHasUnixUtils('git-bash', 'win32'), 'git-bash win32 has utils');
  CheckFalse(ShellHasUnixUtils('cmd', 'linux'), 'cmd no utils');
  CheckEqual('powershell', DefaultShellForPlatform('win32'), 'win32 default');
  CheckEqual('zsh', DefaultShellForPlatform('darwin'), 'darwin default');
  CheckEqual('sh', DefaultShellForPlatform('linux'), 'linux default');
  CheckEqual('bash', SelectShellCascade('bash', 'sh', 'linux'), 'explicit wins');
  CheckEqual('bash', SelectShellCascade('fish', 'bash', 'linux'), 'detected fallback');
  CheckEqual('sh', SelectShellCascade('fish', 'fish', 'linux'), 'platform default');
  A := SplitPathEnv('/a:/b;;/c');
  CheckEqual(Int64(3), Int64(Length(A)), 'split 3 segs');
  CheckEqual('/a', A[0], 'seg0');
  CheckEqual('/b', A[1], 'seg1');
  CheckEqual('/c', A[2], 'seg2');
  CheckEqual('bash', ShellExeFor('bash'), 'exe bash');
  CheckEqual('', ShellExeFor('fish'), 'exe unknown empty');
  A := PosixShArgv('echo');
  CheckEqual(Int64(3), Int64(Length(A)), 'posix argv 3');
  CheckEqual('/bin/sh', A[0], 'posix sh path');
  CheckEqual('-c', A[1], 'posix -c');
  A := ShellStartArgs('bash', 'echo hi');
  CheckEqual(Int64(2), Int64(Length(A)), 'bash start 2');
  CheckEqual('-c', A[0], 'bash -c');
  A := ShellStartArgs('fish', 'x');
  CheckEqual(Int64(0), Int64(Length(A)), 'unknown start nil');
end;

begin
  T := TTestSuite.Create('code888.server.superset');
  T.Test('truncates 80 not split UTF8', @TestTruncates80_NotSplitUTF8);
  T.Test('presence title truncate 72 (H S6)', @TestPresenceTitleTruncate72);
  T.Test('child summary counts 2/1', @TestChildSummary_Counts);
  T.Test('token summary compact 1.5K', @TestTokenSummary_Compact);
  T.Test('session child summary 2/1 1.5K', @TestSessionChildSummary);
  T.Test('L2-3 local snapshot renders (codeServer888 L2)', @TestL23LocalSnapshotRenders);
  T.Test('L2-3 snapshot plain edges (codeServer888 L2)', @TestL23SnapshotPlainEdges);
  T.Test('L2-3 local snapshot meta rebuild (R898)', @TestL23LocalSnapshotMetaRebuild);
  T.Test('L2-4 rules text edges (codeServer888 L2)', @TestL24RulesTextEdges);
  T.Test('P2-127 daemon text single-source', @TestDaemonTextSingleSource);
  T.Test('shared tokens extra boundaries (D5)', @TestSharedTokensExtraBoundaries);
  T.Test('shared jsonscalar defaults (D5)', @TestSharedJsonScalarDefaults);
  T.Test('shared text pure (D5)', @TestSharedTextPure);
  T.Test('shared shell pure (D5)', @TestSharedShellPure);
  if not T.Run then
  begin
    TestTempCleanup;
    Halt(1);
  end;
  TestTempCleanup;
end.
