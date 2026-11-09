program test_lsp_locations;

{ T6.3 L4 — definition/references 跳转目标纯解析叶门测
  （`editor.lsp.locations`，复用 codec `LspParseLocations` 单源）。
  ① Location 单/多 + 0-based 转换（codec 是 1-based）；
  ② LocationLink（targetUri/targetRange）与 `{"result":…}` 包裹；
  ③ URI→路径解码：空格/中文/盘符/畸形转义 fail-soft；
  ④ 同文件分组在前 + 组内位置升序 + 去重（同文件/跨文件分别去重）；
  ⑤ 帽 256 + Truncated；空/null/坏 JSON/无目标 → False；
  ⑥ 便捷取值与显示文（同文件省基名、跨文件带基名、1-based 展示）。
  失败即 Halt(1)。零 IO/线程/进程。 }

{$I nextpas.core.settings.inc}

uses
  nextpas.core.base,
  nextpas.core.test,
  code888.tui.editor.lsp.locations;

const
  kCur = '/w/cur.pas';

{ ── ① Location 基础与 0-based ── }

procedure TestBasicLocation;
var
  S: TEditorLspLocationSet;
begin
  { codec 输出 1-based（line 1 = 第一行）；本层转 0-based。 }
  CheckTrue(LspParseLocationsForJump(
    '[{"uri":"file:///w/cur.pas","range":{"start":{"line":3,"character":5}}}]',
    kCur, S), 'single location parsed');
  CheckEqual(1, S.Count, 'one item');
  CheckEqual(3, S.Items[0].Line, 'line kept 0-based (LSP line:3)');
  CheckEqual(5, S.Items[0].Character, 'char kept 0-based (character:5)');
  CheckTrue(S.Items[0].InCurrentFile, 'marked current file');
  CheckTrue(S.Items[0].Path = kCur, 'path decoded');
  CheckEqual(1, S.CurrentFileCount, 'current file count');
  CheckFalse(S.Truncated, 'not truncated');

  { 多目标 }
  CheckTrue(LspParseLocationsForJump(
    '[{"uri":"file:///w/cur.pas","range":{"start":{"line":1,"character":1}}},'
    + '{"uri":"file:///w/cur.pas","range":{"start":{"line":9,"character":2}}}]',
    kCur, S), 'multi parsed');
  CheckEqual(2, S.Count, 'two items');
  CheckEqual(1, S.Items[0].Line, 'sorted first (line:1)');
  CheckEqual(9, S.Items[1].Line, 'sorted second (line:9)');
end;

{ ── ② LocationLink / result 包裹 ── }

procedure TestLocationLink;
var
  S: TEditorLspLocationSet;
begin
  CheckTrue(LspParseLocationsForJump(
    '[{"targetUri":"file:///w/other.pas","targetRange":'
    + '{"start":{"line":7,"character":3},"end":{"line":7,"character":9}},'
    + '"targetSelectionRange":{"start":{"line":7,"character":3}}}]',
    kCur, S), 'locationlink parsed');
  CheckEqual(1, S.Count, 'link item');
  CheckEqual(7, S.Items[0].Line, 'link line 0-based (line:7)');
  CheckEqual(3, S.Items[0].Character, 'link char 0-based (char:3)');
  CheckFalse(S.Items[0].InCurrentFile, 'link not current file');
  CheckTrue(S.Items[0].Path = '/w/other.pas', 'link path');

  { `{"result": …}` 包裹 }
  CheckTrue(LspParseLocationsForJump(
    '{"result":[{"uri":"file:///w/cur.pas","range":{"start":'
    + '{"line":2,"character":0}}}]}', kCur, S), 'result envelope parsed');
  CheckEqual(1, S.Count, 'envelope item');
end;

{ ── ③ URI→路径解码 ── }

procedure TestUriDecoding;
var
  S: TEditorLspLocationSet;
begin
  CheckTrue(LspParseLocationsForJump(
    '[{"uri":"file:///w/a%20b/c.pas","range":{"start":{"line":1,"character":0}}}]',
    kCur, S), 'escaped path parsed');
  CheckTrue(S.Items[0].Path = '/w/a b/c.pas',
    'percent decoded: ' + S.Items[0].Path);

  CheckTrue(LspParseLocationsForJump(
    '[{"uri":"file:///w/%E4%B8%AD%E6%96%87.go","range":'
    + '{"start":{"line":1,"character":0}}}]', kCur, S), 'utf8 escaped');
  CheckTrue(S.Items[0].Path = '/w/中文.go', 'utf8 decoded: ' + S.Items[0].Path);

  CheckTrue(LspParseLocationsForJump(
    '[{"uri":"file:///C:/x/y.py","range":{"start":{"line":1,"character":0}}}]',
    kCur, S), 'drive letter');
  CheckTrue(S.Items[0].Path = 'C:/x/y.py', 'drive stripped: ' + S.Items[0].Path);

  { 畸形转义：整串保留（fail-soft，不产出半解码） }
  CheckTrue(LspParseLocationsForJump(
    '[{"uri":"file:///w/bad%zz.pas","range":{"start":{"line":1,"character":0}}}]',
    kCur, S), 'malformed escape still目标');
  CheckTrue(S.Items[0].Path = 'file:///w/bad%zz.pas',
    'malformed keeps original: ' + S.Items[0].Path);

  { 审计 L0#9：POSIX 大小写敏感 —— /w/Cur.pas 与 /w/cur.pas 是两个
    不同文件，旧 SamePath 用 LowerCase 会误判同文件并把真目标去重丢掉。 }
  CheckTrue(LspParseLocationsForJump(
    '[{"uri":"file:///w/Cur.pas",'
    + '"range":{"start":{"line":1,"character":0}}},'
    + '{"uri":"file:///w/cur.pas",'
    + '"range":{"start":{"line":1,"character":0}}}]',
    '/w/cur.pas', S), 'case-distinct paths parsed');
  CheckEqual(2, S.Count, 'case-distinct paths are not deduplicated');
  CheckEqual(1, S.CurrentFileCount, 'only exact path is current file');
  CheckTrue(S.Items[0].InCurrentFile, 'exact path is current file first');
  CheckFalse(S.Items[1].InCurrentFile, 'different-case path is not current');

  { 非 file scheme：保留原串 }
  CheckTrue(LspParseLocationsForJump(
    '[{"uri":"untitled:Untitled-1","range":{"start":{"line":1,"character":0}}}]',
    kCur, S), 'non-file scheme');
  CheckTrue(S.Items[0].Path = 'untitled:Untitled-1', 'non-file kept');
end;

{ ── ④ 分组 / 排序 / 去重 ── }

procedure TestGrouping;
var
  S: TEditorLspLocationSet;
begin
  { 跨文件在后，同文件在前；各自组内升序 }
  CheckTrue(LspParseLocationsForJump('[' +
    '{"uri":"file:///w/other.pas","range":{"start":{"line":5,"character":0}}},' +
    '{"uri":"file:///w/cur.pas","range":{"start":{"line":9,"character":0}}},' +
    '{"uri":"file:///w/cur.pas","range":{"start":{"line":2,"character":0}}},' +
    '{"uri":"file:///w/other.pas","range":{"start":{"line":1,"character":0}}}]',
    kCur, S), 'grouped');
  CheckEqual(4, S.Count, 'four items');
  CheckEqual(2, S.CurrentFileCount, 'two current-file');
  CheckTrue(S.Items[0].InCurrentFile and S.Items[1].InCurrentFile,
    'current file group first');
  CheckEqual(2, S.Items[0].Line, 'current group sorted (line:2)');
  CheckEqual(9, S.Items[1].Line, 'current group sorted second (line:9)');
  CheckFalse(S.Items[2].InCurrentFile, 'other group after');
  CheckEqual(1, S.Items[2].Line, 'other group sorted (line:1)');
  CheckEqual(5, S.Items[3].Line, 'other group sorted second (line:5)');

  { 去重：同文件同位置两条只留一 }
  CheckTrue(LspParseLocationsForJump('[' +
    '{"uri":"file:///w/cur.pas","range":{"start":{"line":3,"character":2}}},' +
    '{"uri":"file:///w/cur.pas","range":{"start":{"line":3,"character":2}}}]',
    kCur, S), 'dedup parsed');
  CheckEqual(1, S.Count, 'duplicate removed');

  { 跨文件：同位置不同文件不去重 }
  CheckTrue(LspParseLocationsForJump('[' +
    '{"uri":"file:///w/a.pas","range":{"start":{"line":3,"character":2}}},' +
    '{"uri":"file:///w/b.pas","range":{"start":{"line":3,"character":2}}}]',
    kCur, S), 'cross-file parsed');
  CheckEqual(2, S.Count, 'cross-file same position kept');
end;

{ ── ⑤ 帽 / 失败路径 ── }

procedure TestCapsAndFailures;
var
  S: TEditorLspLocationSet;
  LJson: string;
  LI: Integer;
begin
  LJson := '[';
  for LI := 1 to kEditorLspLocationsMax + 10 do
  begin
    if LI > 1 then
      LJson := LJson + ',';
    LJson := LJson + '{"uri":"file:///w/f' + IntToStr(LI) +
      '.pas","range":{"start":{"line":' + IntToStr(LI) + ',"character":0}}}';
  end;
  LJson := LJson + ']';
  { codec 的 kLspMaxItems=50 先截（单源，不重复实现）；本层的 256 帽在其上，
    故实测只到 50 条且 codec 静默截断——本层无法区分「恰好 50」与「被截」，
    如实断言：条数 = codec 帽，且本层 Truncated 不误报。 }
  CheckTrue(LspParseLocationsForJump(LJson, kCur, S), 'capped parsed');
  CheckEqual(50, S.Count, 'codec cap 50 applies first');
  CheckFalse(S.Truncated, 'layer cap not hit at 50');

  CheckFalse(LspParseLocationsForJump('', kCur, S), 'empty');
  CheckEqual(0, S.Count, 'empty cleared');
  CheckFalse(LspParseLocationsForJump('nope', kCur, S), 'bad json');
  CheckFalse(LspParseLocationsForJump('null', kCur, S), 'null result');
  CheckFalse(LspParseLocationsForJump('[]', kCur, S), 'empty array');
  CheckFalse(EditorLspLocationsVisible(S), 'invisible when none');
end;

{ ── ⑥ 便捷取值 / 显示文 ── }

procedure TestHelpers;
var
  S: TEditorLspLocationSet;
  L: TEditorLspLocation;
begin
  CheckTrue(LspParseLocationsForJump(
    '[{"uri":"file:///w/dir/other.go","range":{"start":{"line":4,"character":1}}}]',
    kCur, S), 'helper parsed');
  L := EditorLspFirstLocation(S);
  CheckTrue(L.Path = '/w/dir/other.go', 'first path');
  CheckEqual('other.go:5:2', EditorLspLocationText(L, kCur),
    'cross-file text is 1-based with basename');

  CheckTrue(LspParseLocationsForJump(
    '[{"uri":"file:///w/cur.pas","range":{"start":{"line":0,"character":0}}}]',
    kCur, S), 'same-file parsed');
  L := EditorLspFirstLocation(S);
  CheckEqual('1:1', EditorLspLocationText(L, kCur),
    'same-file text omits basename');

  L := EditorLspFirstLocation(Default(TEditorLspLocationSet));
  CheckEqual('', L.Path, 'first of empty is safe');
  CheckEqual('', L.Uri, 'first of empty no uri');
end;

var
  T: TTestSuite;

begin
  T := TTestSuite.Create('editor.lsp.locations');
  T.Test('basic location 0-based (T6.3 L4)', @TestBasicLocation);
  T.Test('uri decoding (T6.3 L4)', @TestUriDecoding);
  T.Test('locationlink + envelope (T6.3 L4)', @TestLocationLink);
  T.Test('grouping sort dedup (T6.3 L4)', @TestGrouping);
  T.Test('caps + failures (T6.3 L4)', @TestCapsAndFailures);
  T.Test('helpers (T6.3 L4)', @TestHelpers);
  if not T.Run then
    Halt(1);
end.
