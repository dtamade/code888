program test_lsp_complete;

{**
 * T6.3 L2 — editor.lsp.complete 纯模型门测（零 IO / 零线程 / 零进程）。
 *
 * 覆盖：
 *   ① 结果两形：CompletionList（items/isIncomplete）与裸 CompletionItem[]；
 *      null = 无结果（非畸形）；非对象非数组 = 畸形 fail-soft；
 *   ② 插入文本优先级：textEdit.newText > insertText > label；
 *   ③ kind 映射：Keyword(14)/Snippet(15) 直映，其余落 eckBuffer；
 *   ④ detail/documentation：detail 优先；documentation 三形取首行；
 *   ⑤ snippet 占位符剥离：dollar-N / dollar-brace-N:name / 选项形 / 转义 /
 *      幂等（非 snippet 文本不变）；
 *   ⑥ 合并去重：LSP 优先、label 大小写不敏感、稳定序不重排、总帽；
 *   ⑦ 触发字符：initialize result 里 completionProvider.triggerCharacters；
 *      大小写敏感；无声明/畸形 → False；
 *   ⑧ 帽与非法条目：超帽计入 DroppedItems、空文本条目丢弃。
 *
 * 失败即 Halt(1)。
 *}

{$mode objfpc}{$H+}

uses
  nextpas.core.base,
  nextpas.core.test,
  code888.tui.editor.complete,
  code888.tui.editor.lsp.complete;

{ ── 辅助 ── }

function Entry(const AText, ADetail: string;
  AKind: TEditorCompletionKind): TEditorCompletionEntry;
begin
  Result.Text := AText;
  Result.Detail := ADetail;
  Result.Kind := AKind;
  Result.Body := '';
  Result.CaretOffset := -1;
end;

function TextsOf(const AEntries: TEditorCompletionEntryArray): string;
var
  LI: Integer;
begin
  Result := '';
  for LI := 0 to System.Length(AEntries) - 1 do
  begin
    if Result <> '' then
      Result := Result + '|';
    Result := Result + AEntries[LI].Text;
  end;
end;

{ ── ① 结果两形 / null / 畸形 ── }

procedure TestParseShapes;
var
  R: TEditorLspCompletionParse;
begin
  { CompletionList 形。 }
  R := EditorLspCompletionParse(
    '{"isIncomplete":true,"items":[{"label":"alpha"},{"label":"beta"}]}');
  CheckFalse(R.Malformed, 'list not malformed');
  CheckTrue(R.IsIncomplete, 'isIncomplete parsed');
  CheckEqual(2, System.Length(R.Items), 'list items count');
  CheckEqual('alpha', R.Items[0].Text, 'first label');
  CheckEqual('beta', R.Items[1].Text, 'second label');
  CheckEqual(0, R.DroppedItems, 'no drops');

  { 裸 CompletionItem[]。 }
  R := EditorLspCompletionParse('[{"label":"gamma"}]');
  CheckFalse(R.Malformed, 'bare array not malformed');
  CheckFalse(R.IsIncomplete, 'bare array incomplete false');
  CheckEqual(1, System.Length(R.Items), 'bare array count');
  CheckEqual('gamma', R.Items[0].Text, 'bare label');

  { null = 无结果（合法，非畸形）。 }
  R := EditorLspCompletionParse('null');
  CheckFalse(R.Malformed, 'null is legal empty');
  CheckEqual(0, System.Length(R.Items), 'null yields no items');

  { 畸形：空串 / 坏 JSON / 标量。 }
  R := EditorLspCompletionParse('');
  CheckTrue(R.Malformed, 'empty is malformed');
  R := EditorLspCompletionParse('{oops');
  CheckTrue(R.Malformed, 'bad json malformed');
  R := EditorLspCompletionParse('42');
  CheckTrue(R.Malformed, 'scalar malformed');
  { 对象但无 items：合法但空（不是畸形）。 }
  R := EditorLspCompletionParse('{"isIncomplete":false}');
  CheckFalse(R.Malformed, 'object without items is legal');
  CheckEqual(0, System.Length(R.Items), 'no items');
end;

{ ── ② 插入文本优先级 + ③ kind 映射 ── }

procedure TestInsertTextAndKind;
var
  R: TEditorLspCompletionParse;
begin
  { textEdit.newText 优先于 insertText 与 label。 }
  R := EditorLspCompletionParse('[{"label":"show","insertText":"ins",' +
    '"textEdit":{"newText":"edited"}}]');
  CheckEqual(1, System.Length(R.Items), 'one item');
  CheckEqual('show', R.Items[0].Text, 'label is display text');
  CheckEqual('edited', R.Items[0].Body, 'textEdit.newText wins');

  { 无 textEdit 时 insertText 优先于 label。 }
  R := EditorLspCompletionParse('[{"label":"show2","insertText":"ins2"}]');
  CheckEqual('ins2', R.Items[0].Body, 'insertText used');

  { 都无 → label 即插入体。 }
  R := EditorLspCompletionParse('[{"label":"only"}]');
  CheckEqual('only', R.Items[0].Body, 'label fallback body');

  { kind：14=Keyword, 15=Snippet, 其它=Buffer。 }
  R := EditorLspCompletionParse(
    '[{"label":"k","kind":14},{"label":"s","kind":15},{"label":"f","kind":3}]');
  CheckEqual(3, System.Length(R.Items), 'three kinds');
  CheckEqual(Int64(Ord(eckKeyword)), Int64(Ord(R.Items[0].Kind)), 'kind 14 keyword');
  CheckEqual(Int64(Ord(eckSnippet)), Int64(Ord(R.Items[1].Kind)), 'kind 15 snippet');
  CheckEqual(Int64(Ord(eckBuffer)), Int64(Ord(R.Items[2].Kind)), 'kind 3 buffer');
  { 缺 kind：按 buffer（不落未初始化）。 }
  R := EditorLspCompletionParse('[{"label":"nokind"}]');
  CheckEqual(Int64(Ord(eckBuffer)), Int64(Ord(R.Items[0].Kind)),
    'missing kind defaults buffer');
end;

{ ── ④ detail / documentation ── }

procedure TestDetailAndDocumentation;
var
  R: TEditorLspCompletionParse;
begin
  { detail 优先，取首行。 }
  R := EditorLspCompletionParse(
    '[{"label":"a","detail":"sig line1\nline2","documentation":"doc"}]');
  CheckEqual('sig line1', R.Items[0].Detail, 'detail first line wins');

  { 无 detail → documentation string 首行。 }
  R := EditorLspCompletionParse(
    '[{"label":"b","documentation":"第一行\n第二行"}]');
  CheckEqual('第一行', R.Items[0].Detail, 'documentation string first line');

  { documentation 为 MarkupContent 对象。 }
  R := EditorLspCompletionParse(
    '[{"label":"c","documentation":{"kind":"markdown","value":"**粗体**\nmore"}}]');
  CheckEqual('**粗体**', R.Items[0].Detail, 'markup value first line');

  { documentation 为 MarkedString 数组：取首个非空。 }
  R := EditorLspCompletionParse(
    '[{"label":"d","documentation":["",{"value":"第二项"}]}]');
  CheckEqual('第二项', R.Items[0].Detail, 'marked string array first non-empty');

  { 都无 → 空 detail。 }
  R := EditorLspCompletionParse('[{"label":"e"}]');
  CheckEqual('', R.Items[0].Detail, 'no detail empty');
end;

{ ── ⑤ snippet 占位符剥离 ── }

procedure TestSnippetStrip;
var
  R: TEditorLspCompletionParse;
begin
  { dollar-N 形。 }
  CheckEqual('if  then', EditorLspStripSnippetPlaceholders('if $1 then'),
    'dollar-N stripped');
  { dollar-brace-N:name 形：保留默认文本。 }
  CheckEqual('for i do', EditorLspStripSnippetPlaceholders('for ${1:i} do'),
    'brace default kept');
  { 选项形：取第一个选项。 }
  CheckEqual('x', EditorLspStripSnippetPlaceholders('${1|x,y|}'),
    'choice takes first');
  { 反斜线转义：反斜线 dollar 变字面 dollar。 }
  CheckEqual('$1', EditorLspStripSnippetPlaceholders('\$1'),
    'escaped dollar literal');
  { 幂等：普通文本不变。 }
  CheckEqual('procedure Foo;', EditorLspStripSnippetPlaceholders('procedure Foo;'),
    'plain text idempotent');
  CheckEqual('', EditorLspStripSnippetPlaceholders(''), 'empty stays empty');
  { 嵌套结束符：多余花括号被消耗。 }
  CheckEqual('abc', EditorLspStripSnippetPlaceholders('a${1:b}c'),
    'nesting closed');
  { snippet item 经解析后 Body 也剥离（InsertTextFormat=2）。 }
  R := EditorLspCompletionParse(
    '[{"label":"snip","insertText":"if $1 then","insertTextFormat":2}]');
  CheckEqual(1, System.Length(R.Items), 'snippet item parsed');
  CheckEqual('if  then', R.Items[0].Body, 'snippet stripped in parse path');
  { label 也带占位符时（insertTextFormat=2 但只有 label）。 }
  R := EditorLspCompletionParse(
    '[{"label":"for $1 do","insertTextFormat":2}]');
  CheckEqual('for  do', R.Items[0].Body, 'label placeholder stripped');
end;

{ ── ⑥ 合并去重 ── }

procedure TestMerge;
var
  LLsp, LLocal, LOut: TEditorCompletionEntryArray;
begin
  { LSP 优先，本地只补未覆盖；大小写不敏感去重。 }
  SetLength(LLsp, 2);
  LLsp[0] := Entry('Alpha', 'lsp', eckBuffer);
  LLsp[1] := Entry('beta', 'lsp', eckBuffer);
  SetLength(LLocal, 3);
  LLocal[0] := Entry('alpha', 'local', eckKeyword);   { 与 LSP Alpha 同键 }
  LLocal[1] := Entry('gamma', 'local', eckKeyword);   { 补充 }
  LLocal[2] := Entry('BETA', 'local', eckKeyword);    { 与 LSP beta 同键 }
  LOut := EditorLspCompletionMerge(LLsp, LLocal, 200);
  CheckEqual(3, System.Length(LOut), 'merge deduped count');
  CheckEqual('Alpha|beta|gamma', TextsOf(LOut), 'lsp first, local fills');
  CheckEqual('lsp', LOut[0].Detail, 'lsp entry kept over local');
  CheckEqual(Int64(Ord(eckBuffer)), Int64(Ord(LOut[0].Kind)),
    'lsp kind kept');

  { LSP 缺席 = 本地原样。 }
  LOut := EditorLspCompletionMerge(nil, LLocal, 200);
  CheckEqual(3, System.Length(LOut), 'local only');
  CheckEqual('alpha|gamma|BETA', TextsOf(LOut), 'local order stable');

  { 本地缺席 = LSP 原样。 }
  LOut := EditorLspCompletionMerge(LLsp, nil, 200);
  CheckEqual(2, System.Length(LOut), 'lsp only');

  { 两侧都空 = 空（调用方据此关弹层）。 }
  LOut := EditorLspCompletionMerge(nil, nil, 200);
  CheckEqual(0, System.Length(LOut), 'both empty');

  { 总帽生效，LSP 优先占满。 }
  LOut := EditorLspCompletionMerge(LLsp, LLocal, 2);
  CheckEqual(2, System.Length(LOut), 'merge cap');
  CheckEqual('Alpha|beta', TextsOf(LOut), 'cap keeps lsp first');

  { 空 label 条目被跳过（不产生空弹层项）。 }
  SetLength(LLsp, 2);
  LLsp[0] := Entry('', 'empty', eckBuffer);
  LLsp[1] := Entry('ok', '', eckBuffer);
  LOut := EditorLspCompletionMerge(LLsp, nil, 200);
  CheckEqual(1, System.Length(LOut), 'empty label dropped');
  CheckEqual('ok', LOut[0].Text, 'kept valid');

  { LSP 内部自身重复也要去重（server 可能重发同 label，大小写不同）；
    只留首次出现者，且不得靠「本地侧去重」兜底。 }
  SetLength(LLsp, 3);
  LLsp[0] := Entry('Dup', 'first', eckBuffer);
  LLsp[1] := Entry('dup', 'second', eckBuffer);
  LLsp[2] := Entry('DUP', 'third', eckBuffer);
  LOut := EditorLspCompletionMerge(LLsp, nil, 200);
  CheckEqual(1, System.Length(LOut), 'lsp-internal dupes collapsed');
  CheckEqual('first', LOut[0].Detail, 'first occurrence wins');
end;

{ ── ⑦ 触发字符 ── }

procedure TestTriggerChar;
const
  kInit = '{"capabilities":{"completionProvider":' +
    '{"triggerCharacters":[".",":","("]}}}';
begin
  CheckTrue(EditorLspCompletionIsTriggerChar(kInit, '.'), 'dot trigger');
  CheckTrue(EditorLspCompletionIsTriggerChar(kInit, ':'), 'colon trigger');
  CheckTrue(EditorLspCompletionIsTriggerChar(kInit, '('), 'paren trigger');
  CheckFalse(EditorLspCompletionIsTriggerChar(kInit, 'x'), 'letter not trigger');
  { 大小写敏感：'.' 对 '.' 命中，但 'A' 不因 'a' 存在而命中。 }
  CheckFalse(EditorLspCompletionIsTriggerChar(
    '{"capabilities":{"completionProvider":{"triggerCharacters":["a"]}}}', 'A'),
    'case sensitive');
  { 无声明 / 畸形 / 空。 }
  CheckFalse(EditorLspCompletionIsTriggerChar(
    '{"capabilities":{"hoverProvider":true}}', '.'), 'no completion provider');
  CheckFalse(EditorLspCompletionIsTriggerChar(
    '{"capabilities":{"completionProvider":{}}}', '.'), 'no trigger chars');
  CheckFalse(EditorLspCompletionIsTriggerChar('{oops', '.'), 'malformed init');
  CheckFalse(EditorLspCompletionIsTriggerChar('', '.'), 'empty init');
  { 顶层直接是 capabilities（无 capabilities 包一层）。 }
  CheckTrue(EditorLspCompletionIsTriggerChar(
    '{"completionProvider":{"triggerCharacters":["."]}}', '.'), 'flat shape');
end;

{ ── ⑧ 帽 / 非法条目 ── }

procedure TestCapAndDropped;
var
  R: TEditorLspCompletionParse;
  LJson: string;
  LI: Integer;
begin
  { 超帽：只保留 AMax 条，其余计入 DroppedItems。 }
  LJson := '[';
  for LI := 0 to 4 do
  begin
    if LI > 0 then
      LJson := LJson + ',';
    LJson := LJson + '{"label":"i' + IntToStr(LI) + '"}';
  end;
  LJson := LJson + ']';
  R := EditorLspCompletionParse(LJson, 3);
  CheckEqual(3, System.Length(R.Items), 'cap applied');
  CheckEqual(2, R.DroppedItems, 'over-cap dropped counted');
  CheckEqual('i0', R.Items[0].Text, 'cap keeps first');

  { 非法条目（非对象 / label 全空）被丢弃并计数。 }
  R := EditorLspCompletionParse('[{"label":"ok"},42,{},{"label":""}]', 10);
  CheckEqual(1, System.Length(R.Items), 'only valid item kept');
  CheckEqual(3, R.DroppedItems, 'invalid items dropped');
  CheckEqual('ok', R.Items[0].Text, 'valid kept');
end;

var
  T: TTestSuite;

begin
  T := TTestSuite.Create('tui.editor.lsp.complete');
  T.Test('lsp completion parse shapes (T6.3 L2)', @TestParseShapes);
  T.Test('lsp completion insert text/kind (T6.3 L2)', @TestInsertTextAndKind);
  T.Test('lsp completion detail/documentation (T6.3 L2)',
    @TestDetailAndDocumentation);
  T.Test('lsp completion snippet strip (T6.3 L2)', @TestSnippetStrip);
  T.Test('lsp completion merge dedupe (T6.3 L2)', @TestMerge);
  T.Test('lsp completion trigger char (T6.3 L2)', @TestTriggerChar);
  T.Test('lsp completion cap/dropped (T6.3 L2)', @TestCapAndDropped);
  if not T.Run then
    Halt(1);
end.
