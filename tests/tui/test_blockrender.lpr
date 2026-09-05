program test_blockrender;

{ M13 S14a — 块渲染器体系门测：SubKind 判定、注册表分发、内置渲染器行流。}

{$I nextpas.core.settings.inc}

uses
  nextpas.core.test,
  nextpas.core.tui.style,
  code888.protocol,
  code888.tui.theme,
  code888.tui.scrollback,
  code888.tui.scrollback.types,
  code888.tui.blockrender;

var
  T: TTestSuite;

function MakeBlock(AKind: TScrollbackKind; const ATitle: string;
  const ALines: array of string): TScrollbackBlock;
var
  I: Integer;
begin
  Result := Default(TScrollbackBlock);
  Result.Kind := AKind;
  Result.Title := ATitle;
  SetLength(Result.Lines, System.Length(ALines));
  for I := 0 to System.Length(ALines) - 1 do
    Result.Lines[I].Chars := ALines[I];
end;

{ SubKind 判定：调用统一 tool；diff 内容特征；thinking }
procedure TestSubKind;
begin
  CheckEqual('tool',
    SubKindOf(MakeBlock(sbToolCall, 'WriteFile', ['▶ WriteFile'])),
    'WriteFile call → tool');
  CheckEqual('tool',
    SubKindOf(MakeBlock(sbToolCall, 'ReadFile', ['▶ ReadFile'])),
    'ReadFile call → tool');
  CheckEqual('tool',
    SubKindOf(MakeBlock(sbToolCall, 'bash', ['▶ bash'])), 'bash → tool');
  CheckEqual('text',
    SubKindOf(MakeBlock(sbAgent, '', ['hello'])), 'agent → text');
  CheckEqual('thinking',
    SubKindOf(MakeBlock(sbAgent, 'thinking', ['reasoning'])), 'thinking marker');
  CheckEqual('diff',
    SubKindOf(MakeBlock(sbToolResult, '', ['--- a/f', '+++ b/f', '@@ -1,2 +1,2 @@'])),
    'diff markers');
  CheckEqual('tool',
    SubKindOf(MakeBlock(sbToolResult, '', ['plain output'])), 'no markers → tool');
  CheckEqual('text',
    SubKindOf(MakeBlock(sbUser, '', ['q'])), 'user → text');
end;

{ 注册表分发：未命中 → 默认；注册后命中；(Kind,'') 通配 }
function CustomRender(const AB: TScrollbackBlock): TBlockRenderLineArray;
begin
  SetLength(Result, 1);
  Result[0].Text := 'custom:' + AB.Title;
  Result[0].Hint := blhHeader;
end;

procedure TestDispatch;
var
  D: TBlockDispatch;
begin
  D := DispatchBlock(MakeBlock(sbToolCall, 'bash', ['▶ bash']));
  CheckEqual('tool', D.SubKind, 'default dispatch subkind');
  CheckEqual('▶ bash', D.Renderer(MakeBlock(sbToolCall, 'bash', ['▶ bash']))[0].Text, 'default dispatch renderer');
  D := DispatchBlock(MakeBlock(sbAgent, '', ['hi']));
  CheckEqual('hi', D.Renderer(MakeBlock(sbAgent, '', ['hi']))[0].Text, 'text default');
  { 自定义注册：精确 (Kind, SubKind) }
  RegisterBlockRenderer(sbToolCall, 'tool', @CustomRender);
  D := DispatchBlock(MakeBlock(sbToolCall, 'bash', ['▶ bash']));
  CheckEqual('custom:bash', D.Renderer(MakeBlock(sbToolCall, 'bash', ['▶ bash']))[0].Text, 'registered exact subkind');
  { 通配注册匹配 (Kind, '') }
  RegisterBlockRenderer(sbAgent, '', @CustomRender);
  D := DispatchBlock(MakeBlock(sbAgent, '', ['hi']));
  CheckEqual('custom:', D.Renderer(MakeBlock(sbAgent, '', ['hi']))[0].Text, 'registered wildcard');
  { 其他 Kind 不受影响 }
  D := DispatchBlock(MakeBlock(sbUser, '', ['q']));
  CheckEqual('q', D.Renderer(MakeBlock(sbUser, '', ['q']))[0].Text,
    'unregistered kind default');
end;

{ 内置渲染器行流：text / tool 头弱化 / thinking 标记+弱化 }
procedure TestRenderers;
var
  F: TBlockRenderLineArray;
  B: TScrollbackBlock;
begin
  B := MakeBlock(sbAgent, '', ['hello', 'world']);
  F := RenderTextBlock(B);
  CheckEqual(2, System.Length(F), 'text two lines');
  CheckTrue(F[1].Hint = blhNormal, 'text hint normal');
  B := MakeBlock(sbToolCall, 'bash', ['▶ bash', 'out']);
  F := RenderToolBlock(B);
  CheckTrue(F[0].Hint = blhDim, 'tool head dim');
  CheckTrue(F[1].Hint = blhNormal, 'tool body normal');
  B := MakeBlock(sbAgent, 'thinking', ['first']);
  F := RenderThinkingBlock(B);
  CheckTrue(Pos('··· first', F[0].Text) > 0, 'thinking marker prefixed');
  CheckTrue(F[0].Hint = blhNote, 'thinking head note');
  B := MakeBlock(sbAgent, 'thinking', ['···', 'deep', 'deep2']);
  F := RenderThinkingBlock(B);
  CheckTrue(F[1].Hint = blhDim, 'thinking body dim');
end;

{ diff 渲染器：头行 + 逐行染色（+/-/@@）；file_* 头行强调 }
procedure TestDiffAndFile;
var
  F: TBlockRenderLineArray;
  B: TScrollbackBlock;
begin
  B := MakeBlock(sbToolResult, '',
    ['--- a/x', '+++ b/x', '@@ -1,2 +1,2 @@', '-old', '+new', ' ctx']);
  F := RenderDiffBlock(B);
  CheckEqual(6, System.Length(F), 'diff 6 lines');
  CheckEqual('--- a/x', F[0].Text, 'first diff line');
  CheckTrue(F[3].Hint = blhDiffDel, 'minus line');
  CheckTrue(F[4].Hint = blhDiffAdd, 'plus line');
  CheckTrue(F[2].Hint = blhDiffInfo, 'hunk info');
  CheckTrue(F[5].Hint = blhNormal, 'context line');
  B := MakeBlock(sbToolCall, 'write', ['▶ write']);
  F := RenderFileWriteBlock(B);
  CheckTrue(Pos('✎ write', F[0].Text) > 0, 'file_write head');
  CheckTrue(F[0].Hint = blhHeader, 'file_write head header hint');
  B := MakeBlock(sbToolCall, 'read', ['▶ read']);
  F := RenderFileReadBlock(B);
  CheckTrue(Pos('▸ read', F[0].Text) > 0, 'file_read head');
end;

{ D5：ToolName 摘要行弱化（结果/diff 首行 Dim；无名沿旧式） }
procedure TestToolNameSummaryDim;
var
  F: TBlockRenderLineArray;
  B: TScrollbackBlock;
begin
  B := MakeBlock(sbToolResult, '', ['Read x · 2 lines', 'l1', 'l2']);
  B.ToolName := 'ReadFile';
  CheckEqual('tool', SubKindOf(B), 'typed result → tool');
  F := RenderToolBlock(B);
  CheckTrue(F[0].Hint = blhDim, 'typed summary dim');
  CheckTrue(F[1].Hint = blhNormal, 'typed body normal');
  B := MakeBlock(sbToolResult, '',
    ['Diff HEAD · 1 hunks · +1/-0', '@@ -1,1 +1,2 @@', '+a']);
  B.ToolName := 'GitDiff';
  CheckEqual('diff', SubKindOf(B), 'typed markers → diff');
  F := RenderDiffBlock(B);
  CheckTrue(F[0].Hint = blhDim, 'diff summary dim');
  CheckTrue(F[1].Hint = blhDiffInfo, 'hunk still colored');
  CheckTrue(F[2].Hint = blhDiffAdd, 'added still colored');
  B := MakeBlock(sbToolResult, '', ['Tool result', 'raw']);
  F := RenderToolBlock(B);
  CheckTrue(F[0].Hint = blhNormal, 'unpaired head undimmed');
end;

{ 空块：空行流（text） }
procedure TestEmpty;
begin
  CheckEqual(0, System.Length(
    RenderTextBlock(MakeBlock(sbAgent, '', []))),
    'empty block no lines');
end;

{ 刀 24 mermaid：围栏 → subkind；渲染器透传模型行 + 保留 blhNoWrap hint }
procedure TestMermaid;
var
  F: TBlockRenderLineArray;
  B: TScrollbackBlock;
begin
  B := MakeBlock(sbAgent, '', ['pre', '```mermaid', 'graph TD',
    '  A --> B', '```', 'post']);
  CheckEqual('mermaid', SubKindOf(B), 'fence → mermaid subkind');
  B := MakeBlock(sbAgent, '', ['no fence here']);
  CheckEqual('text', SubKindOf(B), 'no fence → text');
  B := MakeBlock(sbAgent, 'thinking', ['```mermaid']);
  CheckEqual('thinking', SubKindOf(B), 'thinking takes precedence');
  { 渲染器透传 + hint }
  B := MakeBlock(sbAgent, '', ['ctx', '┌───┐', '│ A │']);
  CheckEqual(3, System.Length(RenderMermaidBlock(B)), 'pass-through rows');
  B := MakeBlock(sbUser, '', ['```mermaid']);
  CheckEqual('text', SubKindOf(B), 'user kind not mermaid');
end;

begin
  T := TTestSuite.Create('tui block render (M13 S14a)');
  T.Test('subkind detect', @TestSubKind);
  T.Test('registry dispatch', @TestDispatch);
  T.Test('builtin renderers', @TestRenderers);
  T.Test('diff + file heads', @TestDiffAndFile);
  T.Test('toolname summary dim (D5)', @TestToolNameSummaryDim);
  T.Test('empty block', @TestEmpty);
  T.Test('mermaid subkind + renderer (K24)', @TestMermaid);

  if not T.Run then
    Halt(1);
end.
