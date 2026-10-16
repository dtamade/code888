program test_syntax;

{ M13 S17a — 语法引擎门测：围栏/工具检测 + 各语言 token 流。}

{$I nextpas.core.settings.inc}

uses
  nextpas.core.test,
  code888.tui.syntax;

var
  T: TTestSuite;

{ 围栏检测 }
procedure TestFence;
begin
  CheckTrue(DetectFenceLanguage('```python') = lgPython, 'py fence');
  CheckTrue(DetectFenceLanguage('```bash') = lgShell, 'bash fence');
  CheckTrue(DetectFenceLanguage('```sh') = lgShell, 'sh fence');
  CheckTrue(DetectFenceLanguage('```json') = lgJSON, 'json fence');
  CheckTrue(DetectFenceLanguage('```diff') = lgDiff, 'diff fence');
  CheckTrue(DetectFenceLanguage('```pascal') = lgPascal, 'pascal fence');
  CheckTrue(DetectFenceLanguage('```toml') = lgToml, 'toml fence');
  CheckTrue(DetectFenceLanguage('no fence here') = lgNone, 'no fence');
  CheckTrue(DetectFenceLanguage('') = lgNone, 'empty');
  CheckTrue(DetectFenceLanguage('```') = lgNone, 'bare fence');
end;

{ 工具/文件名检测 }
procedure TestToolDetect;
begin
  CheckTrue(DetectLanguageByTool('bash', '') = lgShell, 'bash tool');
  CheckTrue(DetectLanguageByTool('read', 'a.json') = lgJSON, 'read json');
  CheckTrue(DetectLanguageByTool('write', 'x.pas') = lgPascal, 'write pascal');
  CheckTrue(DetectLanguageByTool('edit', 'y.py') = lgPython, 'edit python');
  CheckTrue(DetectLanguageByTool('read', 's.sh') = lgShell, 'read shell');
  CheckTrue(DetectLanguageByTool('write', 'c.toml') = lgToml, 'write toml');
  CheckTrue(DetectLanguageByTool('git', '') = lgDiff, 'git tool');
  CheckTrue(DetectLanguageByTool('ls', '') = lgNone, 'unknown tool');
end;

{ python：关键字/注释/字符串/数字 }
procedure TestPython;
var
  F: TTuiTokenArray;
begin
  F := TokenizeLine('def add(a, b):  # sum', lgPython);
  CheckTrue(System.Length(F) >= 5, 'py tokens');
  CheckTrue(F[0].Kind = tkKeyword, 'def keyword');
  CheckEqual('def', System.Copy('def add(a, b):  # sum', F[0].ByteFrom + 1,
    F[0].ByteLen), 'def text');
  CheckTrue(F[High(F)].Kind = tkComment, 'comment tail');
  CheckTrue(F[1].Kind = tkText, 'space text');
end;

{ json：字符串/数字/类型 }
procedure TestJson;
var
  F: TTuiTokenArray;
begin
  F := TokenizeLine('{"name": "code888", "rows": 42}', lgJSON);
  CheckTrue(System.Length(F) >= 6, 'json tokens');
  CheckTrue(F[1].Kind = tkString, 'key string');
  CheckTrue(F[4].Kind = tkString, 'value string');
  CheckTrue(F[9].Kind = tkNumber, 'number');
  F := TokenizeLine('{"ok": true, "no": null}', lgJSON);
  CheckTrue(System.Length(F) >= 8, 'json type tokens');
  CheckTrue(F[4].Kind = tkType, 'true as type');
end;

{ shell：注释/字符串/关键字 }
procedure TestShell;
var
  F: TTuiTokenArray;
begin
  F := TokenizeLine('if [ "$x" = "1" ]; then echo hi; fi', lgShell);
  CheckTrue(System.Length(F) >= 10, 'shell tokens');
  CheckTrue(F[0].Kind = tkKeyword, 'if keyword');
  CheckTrue(F[2].Kind = tkString, 'shell string');
  F := TokenizeLine('# note', lgShell);
  CheckTrue(F[0].Kind = tkComment, 'shell comment');
end;

{ pascal：// 注释 / 字符串 / 关键字 }
procedure TestPascal;
var
  F: TTuiTokenArray;
begin
  F := TokenizeLine('procedure TuiApp.Run; // start', lgPascal);
  CheckTrue(System.Length(F) >= 4, 'pas tokens');
  CheckTrue(F[0].Kind = tkKeyword, 'procedure keyword');
  CheckTrue(F[High(F)].Kind = tkComment, 'pas comment');
  F := TokenizeLine('S := ''hello'';', lgPascal);
  CheckTrue(F[4].Kind = tkString, 'pas string');
end;

{ toml：键前 `=` 判键（镜像 core cdToml）、注释/字符串/数字；yaml 不借该规则 }
procedure TestToml;
var
  F: TTuiTokenArray;
  I, LPos: Integer;
begin
  F := TokenizeLine('name = "code888"  # title', lgToml);
  CheckTrue(F[0].Kind = tkKeyword, 'toml key before =');
  CheckEqual('name', System.Copy('name = "code888"  # title', F[0].ByteFrom + 1,
    F[0].ByteLen), 'toml key text');
  CheckTrue(F[2].Kind = tkOperator, 'toml equals operator');
  CheckTrue(F[4].Kind = tkString, 'toml value string');
  CheckTrue(F[High(F)].Kind = tkComment, 'toml comment tail');
  F := TokenizeLine('port=8080', lgToml);
  CheckTrue(F[0].Kind = tkKeyword, 'toml key no space');
  CheckTrue(F[2].Kind = tkNumber, 'toml number');
  F := TokenizeLine('# table', lgToml);
  CheckTrue(F[0].Kind = tkComment, 'toml comment line');
  { 裁决钉死：yaml 同行不按 toml 键规则染色（'key:' 语义），toml 才是键 }
  F := TokenizeLine('name = "x"', lgYaml);
  CheckTrue(F[0].Kind = tkText, 'yaml keeps first paint (no toml key rule)');
  { 区间无缝覆盖（toml 一行） }
  F := TokenizeLine('name = "x"  # c', lgToml);
  LPos := 0;
  for I := 0 to High(F) do
  begin
    CheckTrue(F[I].ByteFrom = LPos, 'toml token start continues');
    LPos := F[I].ByteFrom + F[I].ByteLen;
  end;
  CheckEqual(System.Length('name = "x"  # c'), LPos, 'toml tokens cover line');
end;

{ 跨行策略首屏侧：TokenizeLine 逐行无状态（pascal 块注释状态不跨行携带；
  同一行在升级面为 tkComment，见 test_editor 跨行块腿） }
procedure TestLineStateless;
var
  F: TTuiTokenArray;
begin
  F := TokenizeLine('still comment', lgPascal);
  CheckTrue(F[0].Kind = tkText, 'first paint carries no cross-line state');
  F := TokenizeLine('} end;', lgPascal);
  CheckTrue(F[1].Kind = tkKeyword, 'end stays keyword on closer line');
end;

{ T7 收敛差分腿：围栏/工具名折叠走 core.text.conv（ASCII-only、locale 无关），
  MiXeD 大小写仍按原语义归类；长 s U+017F 不折成 's'——若被替换为完全
  折叠（ſ→s 使 'bash' 成立，如 UTF8CaseFold）或恒等替换，本腿即红。 }
procedure TestFoldConvergence;
begin
  CheckTrue(DetectFenceLanguage('```PYTHON') = lgPython, 'upper fence folds');
  CheckTrue(DetectFenceLanguage('```PyThOn  ') = lgPython, 'mixed fence folds');
  CheckTrue(DetectLanguageByTool('READ', 'Page.JSON') = lgJSON,
    'mixed tool/file folds');
  CheckTrue(DetectLanguageByTool('BASH', '') = lgShell, 'upper tool folds');
  CheckTrue(DetectFenceLanguage('```ba' + #$C5#$BF + 'h') = lgNone,
    'long s U+017F stays unfolded (ASCII-only, not casefold)');
end;

{ 拼接：token 区间不重叠且覆盖全文 }
procedure TestCoverage;
var
  F: TTuiTokenArray;
  I: Integer;
  LPos: Integer;
begin
  F := TokenizeLine('if (a + b) = 3 then write "x y" # c', lgShell);
  LPos := 0;
  for I := 0 to High(F) do
  begin
    CheckTrue(F[I].ByteFrom = LPos, 'token start continues');
    LPos := F[I].ByteFrom + F[I].ByteLen;
  end;
  CheckEqual(System.Length('if (a + b) = 3 then write "x y" # c'), LPos,
    'tokens cover whole line');
end;

begin
  T := TTestSuite.Create('tui syntax (M13 S17a)');
  T.Test('fence detect', @TestFence);
  T.Test('tool detect', @TestToolDetect);
  T.Test('python tokens', @TestPython);
  T.Test('json tokens', @TestJson);
  T.Test('shell tokens', @TestShell);
  T.Test('pascal tokens', @TestPascal);
  T.Test('toml tokens + yaml rule boundary', @TestToml);
  T.Test('first paint line stateless', @TestLineStateless);
  T.Test('token coverage', @TestCoverage);
  T.Test('fold convergence (T7 ASCII-only)', @TestFoldConvergence);

  if not T.Run then
    Halt(1);
end.
