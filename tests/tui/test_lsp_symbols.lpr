program test_lsp_symbols;

{ T6.3 L7 — documentSymbol → 层级符号树纯解析叶门测
  （`editor.lsp.symbols`，outline + breadcrumb 共用）。
  ① DocumentSymbol 层级：父子、深度、children 下标、selectionRange 起点 /
     range 终点；
  ② SymbolInformation 扁平：location.uri 同文件纳入 / 异文件过滤 /
     containerName 保留；
  ③ 混合数组（两形并存）分流；
  ④ breadcrumb：光标在深层 → 祖先链；光标不在任何符号 → 空；
     同深度取更小范围；
  ⑤ 过滤：空前缀全可见；命中含后代；命中保留祖先；大小写不敏感；
  ⑥ 帽/失败：空/坏 JSON/非数组/error/无 result/超帽 Truncated；
     便捷函数边界。
  失败即 Halt(1)。零 IO/线程/进程。 }

{$I nextpas.core.settings.inc}

uses
  nextpas.core.base,
  nextpas.core.test,
  code888.tui.editor.lsp.symbols;

const
  kUri = 'file:///w/a.pas';

function Wrap(const AArr: string): string;
begin
  Result := '{"result":' + AArr + '}';
end;

{ ── ① DocumentSymbol 层级 ── }

procedure TestDocSymbolTree;
var
  T: TEditorLspSymbolTree;
  LPath: TEditorLspIndexArray;
begin
  CheckTrue(LspParseDocumentSymbols(Wrap('['
    + '{"name":"TFoo","kind":5,'
    + '"range":{"start":{"line":0,"character":0},'
    + '"end":{"line":40,"character":0}},'
    + '"selectionRange":{"start":{"line":0,"character":6},'
    + '"end":{"line":0,"character":10}},'
    + '"children":['
    + '{"name":"Bar","kind":6,'
    + '"range":{"start":{"line":5,"character":0},'
    + '"end":{"line":12,"character":3}},'
    + '"selectionRange":{"start":{"line":5,"character":8},'
    + '"end":{"line":5,"character":11}}},'
    + '{"name":"Baz","kind":6,'
    + '"range":{"start":{"line":15,"character":0},'
    + '"end":{"line":20,"character":3}},'
    + '"selectionRange":{"start":{"line":15,"character":8},'
    + '"end":{"line":15,"character":11}},'
    + '"children":[{"name":"Qux","kind":7,' 
    + '"range":{"start":{"line":16,"character":2},'
    + '"end":{"line":18,"character":4}},'
    + '"selectionRange":{"start":{"line":16,"character":6},'
    + '"end":{"line":16,"character":9}}}]}]}]'), kUri, T),
    'tree parsed');
  CheckEqual(4, T.Count, 'four nodes');
  CheckEqual(1, System.Length(T.Roots), 'one root');
  CheckEqual(0, T.Roots[0], 'root index 0');
  CheckTrue(T.Nodes[0].Name = 'TFoo', 'root name');
  CheckEqual(0, T.Nodes[0].Depth, 'root depth');
  CheckEqual(-1, T.Nodes[0].Parent, 'root parent');
  CheckEqual(2, System.Length(T.Nodes[0].Children), 'root two children');
  CheckEqual(0, T.Nodes[0].Line, 'root range line');
  CheckEqual(6, T.Nodes[0].Character, 'root selection char (identifier)');
  CheckEqual(40, T.Nodes[0].EndLine, 'root end line from range');
  CheckEqual(1, T.Nodes[1].Depth, 'child depth 1');
  CheckEqual(0, T.Nodes[1].Parent, 'child parent 0');
  CheckEqual(8, T.Nodes[1].Character, 'child selection char');
  CheckEqual(12, T.Nodes[1].EndLine, 'child end line');
  CheckEqual(1, T.Nodes[2].Depth, 'Baz depth 1');
  CheckEqual(2, T.Nodes[3].Depth, 'Qux depth 2 (under Baz)');
  CheckEqual(2, T.Nodes[3].Parent, 'Qux parent Baz');
  CheckFalse(T.FlatOnly, 'not flat');
  CheckFalse(T.Truncated, 'not truncated');

  { breadcrumb：光标在 Qux 内（line 17, char 0）→ TFoo.Baz.Qux }
  LPath := EditorLspSymbolPathAt(T, 17, 0);
  CheckEqual(3, System.Length(LPath), 'crumb depth 3');
  CheckEqual(0, LPath[0], 'crumb root');
  CheckEqual(2, LPath[1], 'crumb Baz');
  CheckEqual(3, LPath[2], 'crumb Qux');
  CheckTrue(EditorLspBreadcrumbText(T, LPath, ' > ') = 'TFoo > Baz > Qux',
    'crumb text: ' + EditorLspBreadcrumbText(T, LPath, ' > '));

  { 光标在 Bar 内（line 8）→ TFoo.Bar }
  LPath := EditorLspSymbolPathAt(T, 8, 0);
  CheckEqual(2, System.Length(LPath), 'crumb in Bar depth 2');
  CheckEqual(1, LPath[1], 'crumb Bar');

  { 光标在符号外（line 35，TFoo 内但不在任何子符号）→ TFoo }
  LPath := EditorLspSymbolPathAt(T, 35, 0);
  CheckEqual(1, System.Length(LPath), 'crumb only root');
  CheckEqual(0, LPath[0], 'crumb root only');

  { 光标在文件末尾之外 → 空 }
  LPath := EditorLspSymbolPathAt(T, 100, 0);
  CheckEqual(0, System.Length(LPath), 'crumb empty outside');
end;

{ ── ② SymbolInformation 扁平 ── }

procedure TestSymbolInfo;
var
  T: TEditorLspSymbolTree;
begin
  CheckTrue(LspParseDocumentSymbols(Wrap('[' 
    + '{"name":"same","kind":12,"location":{"uri":"' + kUri + '",'
    + '"range":{"start":{"line":3,"character":2},"end":{"line":3,"character":9}}},'
    + '"containerName":"ModA"},'
    + '{"name":"other","kind":12,"location":{"uri":"file:///w/b.pas",'
    + '"range":{"start":{"line":1,"character":0},"end":{"line":1,"character":5}}}}]'),
    kUri, T), 'symbol info parsed');
  CheckEqual(1, T.Count, 'foreign file filtered out');
  CheckTrue(T.Nodes[0].Name = 'same', 'same file kept');
  CheckTrue(T.Nodes[0].ContainerName = 'ModA', 'container name kept');
  CheckEqual(3, T.Nodes[0].Line, 'location line');
  CheckEqual(2, T.Nodes[0].Character, 'location char');
  CheckTrue(T.FlatOnly, 'flat only flagged');
  CheckEqual(1, System.Length(T.Roots), 'flat has roots');

  { breadcrumb 在扁平节点上仍可命中（零宽退化按行 + 列 ≥ 起点） }
  CheckTrue(LspParseDocumentSymbols(Wrap('[' 
    + '{"name":"f","kind":12,"location":{"uri":"' + kUri + '",'
    + '"range":{"start":{"line":5,"character":4},"end":{"line":5,"character":4}}}}]'),
    kUri, T), 'zero width parsed');
  CheckEqual(1, System.Length(EditorLspSymbolPathAt(T, 5, 4)),
    'zero width hit at exact pos');
  CheckEqual(1, System.Length(EditorLspSymbolPathAt(T, 5, 40)),
    'zero width hit after pos on same line');
  CheckEqual(0, System.Length(EditorLspSymbolPathAt(T, 4, 40)),
    'zero width miss before line');
end;

{ ── ③ 混合数组 ── }

procedure TestMixed;
var
  T: TEditorLspSymbolTree;
begin
  CheckTrue(LspParseDocumentSymbols(Wrap('[' 
    + '{"name":"DocSym","kind":5,'
    + '"range":{"start":{"line":0,"character":0},"end":{"line":9,"character":0}},'
    + '"selectionRange":{"start":{"line":0,"character":6},'
    + '"end":{"line":0,"character":12}}},'
    + '{"name":"InfoSym","kind":12,"location":{"uri":"' + kUri + '",'
    + '"range":{"start":{"line":20,"character":0},"end":{"line":20,"character":7}}}}]'),
    kUri, T), 'mixed parsed');
  CheckEqual(2, T.Count, 'both shapes absorbed');
  CheckTrue(T.Nodes[0].Name = 'DocSym', 'doc symbol first');
  CheckTrue(T.Nodes[1].Name = 'InfoSym', 'info symbol second');
  CheckEqual(0, T.Nodes[1].Depth, 'info is flat root');
  { 混合数组里的 DocumentSymbol 无 children → 无层级，FlatOnly 合理 }
  CheckTrue(T.FlatOnly, 'mixed without children is flat');
  CheckEqual(2, System.Length(T.Roots), 'two roots in mixed');
end;

{ ── ④ 同深度取更小范围 ── }

procedure TestSmallestRange;
var
  T: TEditorLspSymbolTree;
  LPath: TEditorLspIndexArray;
begin
  { 两个同深度符号：外层 0..100（SymbolInformation，同 depth 0），
    内层 10..20。光标在 15 → 应取更小的那个。 }
  CheckTrue(LspParseDocumentSymbols(Wrap('[' 
    + '{"name":"wide","kind":12,"location":{"uri":"' + kUri + '",'
    + '"range":{"start":{"line":0,"character":0},"end":{"line":100,"character":0}}}},'
    + '{"name":"narrow","kind":12,"location":{"uri":"' + kUri + '",'
    + '"range":{"start":{"line":10,"character":0},"end":{"line":20,"character":0}}}}]'),
    kUri, T), 'two flat parsed');
  LPath := EditorLspSymbolPathAt(T, 15, 0);
  CheckEqual(1, System.Length(LPath), 'one crumb');
  CheckTrue(T.Nodes[LPath[0]].Name = 'narrow',
    'picked smaller range: ' + T.Nodes[LPath[0]].Name);
end;

{ ── ⑤ 过滤 ── }

procedure TestFilter;
var
  T: TEditorLspSymbolTree;
  LView: TEditorLspIndexArray;
begin
  CheckTrue(LspParseDocumentSymbols(Wrap('[' 
    + '{"name":"Alpha","kind":5,'
    + '"range":{"start":{"line":0,"character":0},"end":{"line":30,"character":0}},'
    + '"selectionRange":{"start":{"line":0,"character":6},"end":{"line":0,"character":11}},'
    + '"children":[{"name":"beta","kind":6,'
    + '"range":{"start":{"line":2,"character":0},"end":{"line":5,"character":0}},'
    + '"selectionRange":{"start":{"line":2,"character":8},"end":{"line":2,"character":12}}}]}]'),
    kUri, T), 'filter tree');

  LView := EditorLspSymbolsFiltered(T, '');
  CheckEqual(2, System.Length(LView), 'empty filter shows all');

  { 大小写不敏感前缀 }
  LView := EditorLspSymbolsFiltered(T, 'al');
  CheckEqual(1, System.Length(LView), 'alpha hit keeps itself (child not matched)');

  LView := EditorLspSymbolsFiltered(T, 'be');
  CheckEqual(2, System.Length(LView), 'beta hit keeps ancestor');
  CheckEqual(0, LView[0], 'ancestor first');
  CheckEqual(1, LView[1], 'child second');

  LView := EditorLspSymbolsFiltered(T, 'zzz');
  CheckEqual(0, System.Length(LView), 'no match');
end;

{ ── ⑥ 帽 / 失败 / 便捷 ── }

procedure TestCapsAndFailures;
var
  T: TEditorLspSymbolTree;
  LJson: string;
  LI: Integer;
begin
  CheckFalse(LspParseDocumentSymbols('', kUri, T), 'empty');
  CheckEqual(0, T.Count, 'empty cleared');
  CheckFalse(LspParseDocumentSymbols('nope', kUri, T), 'bad json');
  CheckFalse(LspParseDocumentSymbols('{"result":{}}', kUri, T), 'non-array');
  CheckFalse(LspParseDocumentSymbols('{"result":[]}', kUri, T), 'empty array');
  CheckFalse(LspParseDocumentSymbols(
    '{"error":{"code":-32601,"message":"x"}}', kUri, T), 'error payload');
  CheckFalse(LspParseDocumentSymbols('{"result":[{"name":"a"}]}', kUri, T),
    'node without ranges rejected (0 nodes)');
  CheckFalse(EditorLspSymbolsVisible(T), 'invisible');

  { 超帽 }
  LJson := '{"result":[';
  for LI := 1 to kEditorLspSymbolsMax + 5 do
  begin
    if LI > 1 then
      LJson := LJson + ',';
    LJson := LJson + '{"name":"s' + IntToStr(LI) + '","kind":12,'
      + '"location":{"uri":"' + kUri + '","range":{"start":{"line":' +
      IntToStr(LI) + ',"character":0},"end":{"line":' + IntToStr(LI) +
      ',"character":3}}}}';
  end;
  LJson := LJson + ']}';
  CheckTrue(LspParseDocumentSymbols(LJson, kUri, T), 'capped parsed');
  CheckEqual(kEditorLspSymbolsMax, T.Count, 'capped at max');
  CheckTrue(T.Truncated, 'truncation flagged');

  { 便捷函数边界 }
  CheckEqual('', EditorLspSymbolText(T, -1, ' '), 'negative index safe');
  CheckEqual('', EditorLspSymbolText(T, T.Count, ' '), 'oob index safe');
  CheckTrue(EditorLspSymbolsVisible(T), 'visible when nodes');

  { 审计 L0#11：LSP uinteger 是 Int64，旧 Integer(AsInt) 回绕把
    line=2^32→0、2^31→负极大→钳 0，outline/breadcrumb 会把第 4 亿行
    的符号钉到第 0 行。必须饱和钳到非负 Integer 界。 }
  CheckTrue(LspParseDocumentSymbols('{"result":[{"name":"far",'
    + '"kind":12,"range":{"start":{"line":4294967296,"character":0},'
    + '"end":{"line":4294967296,"character":5}}}]}', kUri, T),
    'huge line parsed');
  CheckEqual(1, T.Count, 'huge line one node');
  CheckEqual(MaxInt, T.Nodes[0].Line, 'huge line saturated');
  CheckEqual(MaxInt, T.Nodes[0].EndLine, 'huge end line saturated');
  CheckTrue(LspParseDocumentSymbols('{"result":[{"name":"wrap",'
    + '"kind":12,"range":{"start":{"line":2147483648,"character":0},'
    + '"end":{"line":2147483648,"character":5}}}]}', kUri, T),
    'int32 wrap line parsed');
  CheckEqual(MaxInt, T.Nodes[0].Line, 'wrapped line saturated non-negative');
end;

var
  T: TTestSuite;

begin
  T := TTestSuite.Create('editor.lsp.symbols');
  T.Test('doc symbol tree + breadcrumb (T6.3 L7)', @TestDocSymbolTree);
  T.Test('symbol information flat (T6.3 L7)', @TestSymbolInfo);
  T.Test('mixed shapes (T6.3 L7)', @TestMixed);
  T.Test('smallest range wins (T6.3 L7)', @TestSmallestRange);
  T.Test('filter keeps ancestors (T6.3 L7)', @TestFilter);
  T.Test('caps + failures (T6.3 L7)', @TestCapsAndFailures);
  if not T.Run then
    Halt(1);
end.
