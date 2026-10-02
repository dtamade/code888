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
  code888.server.superset,
  code888.tui.tree;

var
  T: TTestSuite;

{ 测试暂存根：TMPDIR 优先（共享 /tmp 满时门测仍可跑；缺省回 GetTempDir）。 }
function TestTmpRoot(const AName: string): string;
begin
  Result := PathJoin2(GetTempDir, 'code888-' + AName + '-' + IntToStr(GetTickCount64));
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
  Home := PathJoin2(GetTempDir, 'code888-superset-child-test');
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
  Home := PathJoin2(GetTempDir, 'code888-superset-l23');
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

begin
  T := TTestSuite.Create('code888.server.superset');
  T.Test('truncates 80 not split UTF8', @TestTruncates80_NotSplitUTF8);
  T.Test('child summary counts 2/1', @TestChildSummary_Counts);
  T.Test('token summary compact 1.5K', @TestTokenSummary_Compact);
  T.Test('session child summary 2/1 1.5K', @TestSessionChildSummary);
  T.Test('L2-3 local snapshot renders (codeServer888 L2)', @TestL23LocalSnapshotRenders);
  T.Test('L2-3 snapshot plain edges (codeServer888 L2)', @TestL23SnapshotPlainEdges);
  T.Test('L2-4 rules text edges (codeServer888 L2)', @TestL24RulesTextEdges);
  if not T.Run then
    Halt(1);
end.
