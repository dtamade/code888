program test_lsp_actions;

{**
 * T6.3 L6a — editor.lsp.actions 纯叶门测（零 IO/线程/进程）。
 *
 * 覆盖：
 *   ① codeAction 三形：CodeAction(edit) 可应用 / Command 不可应用但可见 /
 *      null 与空数组 = 无 action（非畸形）；
 *   ② kind 判定：source.organizeImports 单独标出 + FindOrganizeImports；
 *   ③ 去重：同 title+kind 只留一条；帽 256 截断置 Truncated；
 *   ④ 畸形：坏 JSON / 非数组 → Malformed（调用方不改文）；
 *   ⑤ formatting：TextEdit[] 应用正确（多段/跨行/纯插入）；
 *   ⑥ formatting 边界：null/空 = Ok 且 Changed=False；畸形/越界 = Malformed
 *      且 NewText 保持原样；文本相同 → Changed=False（避免空撤销步）；
 *   ⑦ 共用单源验证：formatting 与 rename 走同一 EditorLspApplyTextEdits。
 *
 * 失败即 Halt(1)。
 *}

{$mode objfpc}{$H+}

uses
  nextpas.core.base,
  nextpas.core.test,
  code888.tui.editor.lsp.edits,
  code888.tui.editor.lsp.actions;

{ ── 辅助 ── }

function Wrap(const AArr: string): string;
begin
  Result := '{"result":' + AArr + '}';
end;

function Edit(const ALine0, ACol0, ALine1, ACol1: Integer;
  const ANewText: string): string;
begin
  Result := '{"range":{"start":{"line":' + IntToStr(ALine0) +
    ',"character":' + IntToStr(ACol0) + '},"end":{"line":' +
    IntToStr(ALine1) + ',"character":' + IntToStr(ACol1) +
    '}},"newText":"' + ANewText + '"}';
end;

{ ── ① codeAction 三形 ── }

procedure TestCodeActionShapes;
var
  L: TEditorLspActionList;
begin
  { CodeAction 带 edit → 可应用，EditJson 保留。 }
  CheckTrue(LspParseCodeActions(Wrap('[' +
    '{"title":"Extract method","kind":"refactor.extract",' +
    '"edit":{"changes":{}},"isPreferred":true}]'), 'file:///w/a.pas', L),
    'edit shape parsed');
  CheckEqual(1, L.Count, 'one action');
  CheckTrue(L.Items[0].CanApply, 'edit shape applicable');
  CheckTrue(L.Items[0].HasEdit, 'has edit');
  CheckTrue(L.Items[0].IsPreferred, 'preferred kept');
  CheckEqual('refactor.extract', L.Items[0].Kind, 'kind kept');
  CheckTrue(Pos('changes', L.Items[0].EditJson) > 0, 'edit JSON kept');
  CheckFalse(L.Malformed, 'not malformed');

  { Command 形 → 不可应用，但**必须可见**（不静默）。 }
  CheckTrue(LspParseCodeActions(Wrap('[' +
    '{"title":"Run linter","command":"lint.run",' +
    '"arguments":[]}]'), 'file:///w/a.pas', L), 'command shape parsed');
  CheckEqual(1, L.Count, 'command action kept visible');
  CheckFalse(L.Items[0].CanApply, 'command not applicable');
  CheckTrue(L.Items[0].CannotApplyReason <> '', 'reason given');
  CheckTrue(Pos('暂不支持', L.Items[0].CannotApplyReason) > 0,
    'reason mentions unsupported');

  { 既无 edit 也无 command。 }
  CheckTrue(LspParseCodeActions(Wrap('[{"title":"Nothing"}]'),
    'file:///w/a.pas', L), 'bare action parsed');
  CheckFalse(L.Items[0].CanApply, 'bare not applicable');
  CheckTrue(L.Items[0].CannotApplyReason <> '', 'bare reason given');

  { null / 空数组 = 无 action（合法，非畸形）。 }
  CheckTrue(LspParseCodeActions('null', '', L), 'null legal');
  CheckEqual(0, L.Count, 'null no actions');
  CheckFalse(L.Malformed, 'null not malformed');
  CheckFalse(EditorLspActionsVisible(L), 'null invisible');
  CheckTrue(LspParseCodeActions(Wrap('[]'), '', L), 'empty array legal');
  CheckEqual(0, L.Count, 'empty no actions');
  CheckFalse(EditorLspActionsVisible(L), 'empty invisible');
end;

{ ── ② kind 判定 ── }

procedure TestKindAndFind;
var
  L: TEditorLspActionList;
begin
  CheckTrue(LspParseCodeActions(Wrap('[' +
    '{"title":"Fix spelling","kind":"quickfix","edit":{}},' +
    '{"title":"Organize Imports","kind":"source.organizeImports",' +
    '"edit":{}},' +
    '{"title":"Organize (cmd)","kind":"source.organizeImports",' +
    '"command":"x"}]'), 'file:///w/a.pas', L), 'mixed parsed');
  CheckEqual(3, L.Count, 'three actions');
  CheckFalse(EditorLspActionIsOrganizeImports(L, 0), 'quickfix not organize');
  CheckTrue(EditorLspActionIsOrganizeImports(L, 1), 'organize detected');
  { Find 只返回**可应用**的 organize（第 3 条是 command 形）。 }
  CheckEqual(1, EditorLspFindOrganizeImports(L), 'find returns applicable one');
  CheckTrue(Pos('source.organizeImports', EditorLspActionText(L, 1)) > 0,
    'row text carries kind');

  { 关键区分：只有 command 形的 organize（不可应用）时必须返 -1，
    不能因为 IsOrganizeImports 为真就误返它。 }
  CheckTrue(LspParseCodeActions(Wrap('[' +
    '{"title":"Org (cmd only)","kind":"source.organizeImports",' +
    '"command":"x"}]'), '', L), 'command-only organize parsed');
  CheckEqual(1, L.Count, 'command-only kept');
  CheckTrue(EditorLspActionIsOrganizeImports(L, 0), 'flagged as organize');
  CheckFalse(L.Items[0].CanApply, 'but not applicable');
  CheckEqual(-1, EditorLspFindOrganizeImports(L),
    'find skips non-applicable organize');
end;

{ ── ③ 去重与帽 ── }

procedure TestDedupAndCap;
var
  L: TEditorLspActionList;
  LJson: string;
  LI: Integer;
begin
  { 同 title+kind 重复 → 只留一条。 }
  CheckTrue(LspParseCodeActions(Wrap('[' +
    '{"title":"Dup","kind":"quickfix","edit":{}},' +
    '{"title":"Dup","kind":"quickfix","edit":{}}]'), '', L), 'dup parsed');
  CheckEqual(1, L.Count, 'duplicate collapsed');
  { 同 title 不同 kind → 两条都留（是不同 action）。 }
  CheckTrue(LspParseCodeActions(Wrap('[' +
    '{"title":"Same","kind":"quickfix","edit":{}},' +
    '{"title":"Same","kind":"refactor","edit":{}}]'), '', L), 'same title parsed');
  CheckEqual(2, L.Count, 'different kind kept');

  { 帽 256：造 300 条 → 截断 + Truncated。 }
  LJson := '[';
  for LI := 0 to 299 do
  begin
    if LI > 0 then
      LJson := LJson + ',';
    LJson := LJson + '{"title":"A' + IntToStr(LI) + '","kind":"k' +
      IntToStr(LI) + '","edit":{}}';
  end;
  LJson := LJson + ']';
  CheckTrue(LspParseCodeActions(Wrap(LJson), '', L), 'big list parsed');
  CheckEqual(256, L.Count, 'capped at 256');
  CheckTrue(L.Truncated, 'truncated flagged');
end;

{ ── ④ 畸形 ── }

procedure TestMalformed;
var
  L: TEditorLspActionList;
begin
  CheckFalse(LspParseCodeActions('', '', L), 'empty → false');
  CheckTrue(L.Malformed, 'empty malformed');
  CheckFalse(LspParseCodeActions('{oops', '', L), 'bad json → false');
  CheckTrue(L.Malformed, 'bad json malformed');
  CheckFalse(LspParseCodeActions('42', '', L), 'scalar → false');
  CheckTrue(L.Malformed, 'scalar malformed');
  CheckFalse(EditorLspActionsVisible(L), 'malformed invisible');
  { 顶层 error 对象：不是数组 → malformed（调用方据此不应用）。 }
  CheckFalse(LspParseCodeActions('{"error":{"code":-1,"message":"x"}}', '',
    L), 'error object → false');
  CheckTrue(L.Malformed, 'error object malformed');
end;

{ ── ⑤ formatting 应用 ── }

procedure TestFormatApply;
var
  R: TEditorLspFormatResult;
  LText: string;
begin
  LText := 'aaa'#10'bbb'#10'ccc'#10;
  { 两段替换：第 0 行整行 + 第 2 行整行（叶按逆序应用以保偏移）。 }
  CheckTrue(LspParseFormatting(Wrap('[' +
    Edit(0, 0, 0, 3, 'AAA') + ',' + Edit(2, 0, 2, 3, 'CCC') + ']'),
    LText, R), 'two edits ok');
  CheckTrue(R.Ok, 'ok flag');
  CheckTrue(R.Changed, 'changed flag');
  CheckEqual(2, R.EditCount, 'two edits counted');
  CheckTrue(Pos('AAA', R.NewText) > 0, 'first applied');
  CheckTrue(Pos('CCC', R.NewText) > 0, 'second applied');
  CheckTrue(Pos('bbb', R.NewText) > 0, 'middle untouched');

  { 跨行 range（第 0 行 0 列 → 第 1 行 3 列）整段替换。 }
  CheckTrue(LspParseFormatting(Wrap('[' +
    Edit(0, 0, 1, 3, 'ZZZ') + ']'), LText, R), 'cross-line ok');
  CheckTrue(Pos('ZZZ', R.NewText) > 0, 'cross-line replaced');
  CheckFalse(Pos('aaa', R.NewText) > 0, 'cross-line source gone');

  { 纯插入（OldLen=0）。 }
  CheckTrue(LspParseFormatting(Wrap('[' +
    Edit(0, 0, 0, 0, '>>') + ']'), LText, R), 'insert ok');
  CheckTrue(System.Copy(R.NewText, 1, 2) = '>>', 'insert at start');
end;

{ ── ⑥ formatting 边界 ── }

procedure TestFormatBoundaries;
var
  R: TEditorLspFormatResult;
  LText: string;
begin
  LText := 'abc'#10;
  { null = 无改动。 }
  CheckTrue(LspParseFormatting('null', LText, R), 'null ok');
  CheckTrue(R.Ok, 'null ok flag');
  CheckFalse(R.Changed, 'null not changed');
  CheckEqual(LText, R.NewText, 'null keeps text');
  { 空数组 = 无改动。 }
  CheckTrue(LspParseFormatting(Wrap('[]'), LText, R), 'empty ok');
  CheckFalse(R.Changed, 'empty not changed');
  CheckEqual(LText, R.NewText, 'empty keeps text');
  { 同文本替换 → Changed=False（避免空撤销步）。 }
  CheckTrue(LspParseFormatting(Wrap('[' + Edit(0, 0, 0, 3, 'abc') + ']'),
    LText, R), 'same text ok');
  CheckFalse(R.Changed, 'same text not changed');
  { 畸形 → Malformed + NewText 原样。 }
  CheckFalse(LspParseFormatting('{oops', LText, R), 'bad json false');
  CheckTrue(R.Malformed, 'bad json malformed');
  CheckEqual(LText, R.NewText, 'bad json keeps text');
  CheckFalse(LspParseFormatting('', LText, R), 'empty string false');
  CheckTrue(R.Malformed, 'empty string malformed');
  { 越界 range（列超过行尾）→ 钳制，但绝不越界崩。 }
  CheckTrue(LspParseFormatting(Wrap('[' + Edit(0, 99, 0, 999, 'X') + ']'),
    LText, R), 'out-of-range clamped ok');
  CheckTrue(R.Ok, 'clamped still ok');
  { 行号超文末 → 钳到文末。 }
  CheckTrue(LspParseFormatting(Wrap('[' + Edit(99, 0, 99, 5, 'Y') + ']'),
    LText, R), 'line beyond eof ok');
  CheckTrue(R.Ok, 'beyond eof ok');

  { 审计 L2#24：LSP uinteger 是 Int64，旧 Integer(AsInt) 让 line=2^32
    回绕成 0，格式化编辑会**静默改到文件开头**（高危：格式化直接写回
    buffer）。必须饱和钳到文末，与 line=99 同一语义。 }
  LText := 'aaa'#10'bbb'#10'ccc';
  CheckTrue(LspParseFormatting(
    '{"result":[{"range":{"start":{"line":4294967296,"character":0},'
    + '"end":{"line":4294967296,"character":0}},"newText":"X"}]}',
    LText, R), 'huge line parsed');
  CheckTrue(R.Ok, 'huge line ok');
  CheckEqual('aaa'#10'bbb'#10'cccX', R.NewText,
    'huge line clamps to EOF not file start');
  CheckTrue(LspParseFormatting(
    '{"result":[{"range":{"start":{"line":2147483648,"character":0},'
    + '"end":{"line":2147483648,"character":0}},"newText":"Y"}]}',
    LText, R), 'int32 wrap line parsed');
  CheckEqual('aaa'#10'bbb'#10'cccY', R.NewText,
    'wrapped line clamps to EOF not file start');
end;

{ ── ⑦ 共用单源：edits 叶的 apply 被两处复用 ── }

procedure TestSharedApplySource;
var
  LEdits: TEditorLspTextEditArray;
  LNew: string;
begin
  SetLength(LEdits, 2);
  LEdits[0].StartByte := 0;
  LEdits[0].OldLen := 1;
  LEdits[0].NewText := 'X';
  LEdits[1].StartByte := 2;
  LEdits[1].OldLen := 1;
  LEdits[1].NewText := 'Z';
  CheckTrue(EditorLspApplyTextEdits('abc', LEdits, LNew), 'apply ok');
  CheckEqual('XbZ', LNew, 'reverse order applied');
  { 越界 → False 且原样（零副作用）。 }
  LEdits[1].StartByte := 99;
  CheckFalse(EditorLspApplyTextEdits('abc', LEdits, LNew), 'out of range false');
  CheckEqual('abc', LNew, 'out of range keeps original');
  { 空 edits → True 且原样。 }
  SetLength(LEdits, 0);
  CheckTrue(EditorLspApplyTextEdits('abc', LEdits, LNew), 'empty edits true');
  CheckEqual('abc', LNew, 'empty edits keeps text');
end;

var
  T: TTestSuite;

begin
  T := TTestSuite.Create('tui.editor.lsp.actions');
  T.Test('code action shapes (T6.3 L6a)', @TestCodeActionShapes);
  T.Test('code action kind/find (T6.3 L6a)', @TestKindAndFind);
  T.Test('code action dedup/cap (T6.3 L6a)', @TestDedupAndCap);
  T.Test('code action malformed (T6.3 L6a)', @TestMalformed);
  T.Test('formatting apply (T6.3 L6a)', @TestFormatApply);
  T.Test('formatting boundaries (T6.3 L6a)', @TestFormatBoundaries);
  T.Test('shared apply single source (T6.3 L6a)', @TestSharedApplySource);
  if not T.Run then
    Halt(1);
end.
