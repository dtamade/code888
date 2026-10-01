program test_blockrender;

{ M13 S14a + t05 — 块渲染器体系门测：SubKind 枚举、注册表分发/注入/注销、内置行流。}

{$I nextpas.core.settings.inc}

uses
  nextpas.core.test,
  nextpas.core.tui.style,
  code888.protocol,
  code888.tui.theme,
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
  CheckTrue(SubKindOf(MakeBlock(sbToolCall, 'WriteFile', ['▶ WriteFile'])) = bskTool,
    'WriteFile call → tool');
  CheckTrue(SubKindOf(MakeBlock(sbToolCall, 'ReadFile', ['▶ ReadFile'])) = bskTool,
    'ReadFile call → tool');
  CheckTrue(SubKindOf(MakeBlock(sbToolCall, 'bash', ['▶ bash'])) = bskTool,
    'bash → tool');
  CheckTrue(SubKindOf(MakeBlock(sbAgent, '', ['hello'])) = bskText,
    'agent → text');
  CheckTrue(SubKindOf(MakeBlock(sbAgent, 'thinking', ['reasoning'])) = bskThinking,
    'thinking marker');
  CheckTrue(SubKindOf(MakeBlock(sbToolResult, '', ['--- a/f', '+++ b/f', '@@ -1,2 +1,2 @@'])) = bskDiff,
    'diff markers');
  CheckTrue(SubKindOf(MakeBlock(sbToolResult, '', ['plain output'])) = bskTool,
    'no markers → tool');
  CheckTrue(SubKindOf(MakeBlock(sbUser, '', ['q'])) = bskText,
    'user → text');
  CheckTrue(SubKindOf(MakeBlock(sbImage, '', ['x'])) = bskImage,
    'image kind → image');
  { 枚举转串（调试面；通配 ↔ ''） }
  CheckEqual('tool', BlockSubKindToStr(bskTool), 'toStr tool');
  CheckEqual('text', BlockSubKindToStr(bskText), 'toStr text');
  CheckEqual('thinking', BlockSubKindToStr(bskThinking), 'toStr thinking');
  CheckEqual('diff', BlockSubKindToStr(bskDiff), 'toStr diff');
  CheckEqual('mermaid', BlockSubKindToStr(bskMermaid), 'toStr mermaid');
  CheckEqual('image', BlockSubKindToStr(bskImage), 'toStr image');
  CheckEqual('', BlockSubKindToStr(bskAny), 'toStr any empty');
end;

{ 注册表分发：未命中 → 默认；注册后命中；(Kind,bskAny) 通配 }
function CustomRender(const AB: TScrollbackBlock): TBlockRenderLineArray;
begin
  Result := nil;
  SetLength(Result, 1);
  Result[0].Text := 'custom:' + AB.Title;
  Result[0].Hint := blhHeader;
end;

procedure TestDispatchIsolated;
var
  R: TBlockRegistry;
  D: TBlockDispatch;
begin
  R := CreateBlockRegistry;
  try
    CheckEqual(Int64(0), Int64(R.Count), 'fresh empty');
    D := R.Dispatch(MakeBlock(sbToolCall, 'bash', ['▶ bash']));
    CheckTrue(D.SubKind = bskTool, 'default dispatch subkind');
    CheckEqual('▶ bash', D.Renderer(MakeBlock(sbToolCall, 'bash', ['▶ bash']))[0].Text, 'default dispatch renderer');
    D := R.Dispatch(MakeBlock(sbAgent, '', ['hi']));
    CheckEqual('hi', D.Renderer(MakeBlock(sbAgent, '', ['hi']))[0].Text, 'text default');
    { 自定义注册：精确 (Kind, SubKind) }
    R.Register(sbToolCall, bskTool, @CustomRender);
    CheckEqual(Int64(1), Int64(R.Count), 'one entry');
    D := R.Dispatch(MakeBlock(sbToolCall, 'bash', ['▶ bash']));
    CheckEqual('custom:bash', D.Renderer(MakeBlock(sbToolCall, 'bash', ['▶ bash']))[0].Text, 'registered exact subkind');
    { 通配注册匹配 (Kind, bskAny) }
    R.Register(sbAgent, bskAny, @CustomRender);
    D := R.Dispatch(MakeBlock(sbAgent, '', ['hi']));
    CheckEqual('custom:', D.Renderer(MakeBlock(sbAgent, '', ['hi']))[0].Text, 'registered wildcard');
    { 通配覆盖同 Kind 不同 SubKind（thinking 同命中） }
    D := R.Dispatch(MakeBlock(sbAgent, 'thinking', ['r']));
    CheckTrue(D.SubKind = bskThinking, 'wildcard keeps subkind');
    CheckEqual('custom:thinking', D.Renderer(MakeBlock(sbAgent, 'thinking', ['r']))[0].Text, 'wildcard hits thinking too');
    { 其他 Kind 不受影响 }
    D := R.Dispatch(MakeBlock(sbUser, '', ['q']));
    CheckEqual('q', D.Renderer(MakeBlock(sbUser, '', ['q']))[0].Text,
      'unregistered kind default');
    { 注销：精确条目移除后回落内置 }
    CheckTrue(R.Unregister(sbToolCall, bskTool), 'unregister hit');
    D := R.Dispatch(MakeBlock(sbToolCall, 'bash', ['▶ bash']));
    CheckEqual('▶ bash', D.Renderer(MakeBlock(sbToolCall, 'bash', ['▶ bash']))[0].Text, 'fallback after unregister');
    CheckFalse(R.Unregister(sbToolCall, bskTool), 'unregister miss false');
    R.Clear;
    CheckEqual(Int64(0), Int64(R.Count), 'clear empties');
    D := R.Dispatch(MakeBlock(sbAgent, '', ['hi']));
    CheckEqual('hi', D.Renderer(MakeBlock(sbAgent, '', ['hi']))[0].Text, 'clear restores builtin');
    { 显式注入与内置默认隔离：显式注册不污染内置（nil 即内置，不触单例） }
    R.Register(sbUser, bskText, @CustomRender);
    D := DispatchBlockIn(nil, MakeBlock(sbUser, '', ['q']));
    CheckEqual('q', D.Renderer(MakeBlock(sbUser, '', ['q']))[0].Text,
      'explicit registry isolated from builtin');
  finally
    FreeBlockRegistry(R);
  end;
  CheckTrue(R = nil, 'free nils var');
end;

procedure TestGlobalRegistry;
var
  R: TBlockRegistry;
  D: TBlockDispatch;
begin
  { G12 显式注入迁移：旧全局单例委托已 deprecated（REMOVAL_IN 0.2.0），
    本测试改走显式 Registry + DispatchBlockIn；旧串 COMPAT 由下测试单锁。 }
  R := CreateBlockRegistry;
  try
    R.Register(sbUser, bskText, @CustomRender);
    D := DispatchBlockIn(R, MakeBlock(sbUser, '', ['q']));
    CheckEqual('custom:', D.Renderer(MakeBlock(sbUser, '', ['q']))[0].Text, 'explicit exact hit');
    CheckTrue(R.Unregister(sbUser, bskText), 'explicit unregister');
    D := DispatchBlockIn(R, MakeBlock(sbUser, '', ['q']));
    CheckEqual('q', D.Renderer(MakeBlock(sbUser, '', ['q']))[0].Text,
      'explicit fallback after unregister');
    CheckFalse(R.Unregister(sbUser, bskText), 'explicit unregister miss');
  finally
    FreeBlockRegistry(R);
  end;
end;

{ COMPAT 一版：旧串注册转发（下一 Phase 移除）；新代码用枚举 + 显式 Registry + DispatchBlockIn。
  本测试为旧面唯一锁（全局单例 + 串重载 + 全局分发经此一处覆盖，其余测试已迁显式）。 }
procedure TestCompatString;
var
  D: TBlockDispatch;
begin
  RegisterBlockRenderer(sbToolCall, 'tool', @CustomRender); // COMPAT: 旧串一版转发
  try
    D := DispatchBlock(MakeBlock(sbToolCall, 'bash', ['▶ bash']));
    CheckEqual('custom:bash', D.Renderer(MakeBlock(sbToolCall, 'bash', ['▶ bash']))[0].Text, 'compat exact string');
  finally
    CheckTrue(UnregisterBlockRenderer(sbToolCall, bskTool), 'compat cleanup exact');
  end;
  RegisterBlockRenderer(sbAgent, '', @CustomRender); // COMPAT: 旧串通配一版转发
  try
    D := DispatchBlock(MakeBlock(sbAgent, '', ['hi']));
    CheckEqual('custom:', D.Renderer(MakeBlock(sbAgent, '', ['hi']))[0].Text, 'compat wildcard empty');
  finally
    CheckTrue(UnregisterBlockRenderer(sbAgent, bskAny), 'compat cleanup wildcard');
  end;
  RegisterBlockRenderer(sbToolCall, 'file_write', @CustomRender); // COMPAT: 未知旧串收敛通配一版
  try
    D := DispatchBlock(MakeBlock(sbToolCall, 'bash', ['▶ bash']));
    CheckEqual('custom:bash', D.Renderer(MakeBlock(sbToolCall, 'bash', ['▶ bash']))[0].Text, 'compat file_write wildcard matches any');
  finally
    CheckTrue(UnregisterBlockRenderer(sbToolCall, bskAny), 'compat cleanup fallback');
  end;
end;

procedure TestNilAndLifecycle;
var
  R: TBlockRegistry;
  D: TBlockDispatch;
begin
  R := nil;
  FreeBlockRegistry(R);
  CheckTrue(R = nil, 'free nil safe');
  R := CreateBlockRegistry;
  try
    CheckTrue(R <> nil, 'create non-nil');
    R.Clear;
    CheckEqual(Int64(0), Int64(R.Count), 'clear on empty');
    CheckFalse(R.Unregister(sbAgent, bskText), 'unregister empty false');
  finally
    FreeBlockRegistry(R);
  end;
  D := DispatchBlockIn(nil, MakeBlock(sbToolCall, 'bash', ['▶ bash']));
  CheckTrue(D.SubKind = bskTool, 'nil registry builtin subkind');
  CheckEqual('▶ bash', D.Renderer(MakeBlock(sbToolCall, 'bash', ['▶ bash']))[0].Text, 'nil registry builtin renderer');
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

{ diff 渲染器：头行 + 逐行染色（+/-/@@）；file 系头行强调 }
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
  CheckTrue(SubKindOf(B) = bskTool, 'typed result → tool');
  F := RenderToolBlock(B);
  CheckTrue(F[0].Hint = blhDim, 'typed summary dim');
  CheckTrue(F[1].Hint = blhNormal, 'typed body normal');
  B := MakeBlock(sbToolResult, '',
    ['Diff HEAD · 1 hunks · +1/-0', '@@ -1,1 +1,2 @@', '+a']);
  B.ToolName := 'GitDiff';
  CheckTrue(SubKindOf(B) = bskDiff, 'typed markers → diff');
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
  B: TScrollbackBlock;
begin
  B := MakeBlock(sbAgent, '', ['pre', '```mermaid', 'graph TD',
    '  A --> B', '```', 'post']);
  CheckTrue(SubKindOf(B) = bskMermaid, 'fence → mermaid subkind');
  B := MakeBlock(sbAgent, '', ['no fence here']);
  CheckTrue(SubKindOf(B) = bskText, 'no fence → text');
  B := MakeBlock(sbAgent, 'thinking', ['```mermaid']);
  CheckTrue(SubKindOf(B) = bskThinking, 'thinking takes precedence');
  { 渲染器透传 + hint }
  B := MakeBlock(sbAgent, '', ['ctx', '┌───┐', '│ A │']);
  CheckEqual(3, System.Length(RenderMermaidBlock(B)), 'pass-through rows');
  B := MakeBlock(sbUser, '', ['```mermaid']);
  CheckTrue(SubKindOf(B) = bskText, 'user kind not mermaid');
end;

{ U7 fallback/VTE：未知 tool 不炸 + 回显名；SGR 去除 + \r 覆盖 }
procedure TestBlockFallbackUnknown;
var
  S: string;
begin
  S := BlockFallbackText('frobnicate');
  CheckTrue(Pos('frobnicate', S) > 0, 'fallback echoes tool name');
  S := BlockFallbackText('');
  CheckTrue(System.Length(S) > 0, 'empty name still text');
  S := BlockFallbackText('x');
  CheckTrue(System.Length(S) > 0, 'single char no crash');
end;

procedure TestBlockVteSubset;
begin
  CheckEqual('red', BlockVteVisible(#27'[31mred'#27'[0m'), 'sgr stripped');
  CheckEqual('progress 99%', BlockVteVisible('progress 10%'#13'progress 99%'),
    'cr overwrite');
  CheckEqual('XYc', BlockVteVisible('abc'#13'XY'), 'cr partial overwrite');
  CheckEqual('a' + #10 + 'b', BlockVteVisible(#27'[2K' + 'a' + #10 + 'b'),
    'cursor-erase ignored');
end;

{ B-wire RenderToolBlock 接线：空行坏元数据 → fallback 占位行；
  SGR 行经 VTE 可视化后透传，Hint 律不变 }
procedure TestRenderToolBlockWiring;
var
  F: TBlockRenderLineArray;
  B: TScrollbackBlock;
begin
  B := Default(TScrollbackBlock);
  B.Kind := sbToolResult;
  B.ToolName := 'frobnicate';
  SetLength(B.Lines, 0);
  F := RenderToolBlock(B);
  CheckEqual(1, System.Length(F), 'empty meta one fallback row');
  CheckEqual(BlockFallbackText('frobnicate'), F[0].Text, 'fallback text wired');
  B := MakeBlock(sbToolResult, '', ['Read x · 2 lines',
    #27'[31mred'#27'[0m']);
  B.ToolName := 'ReadFile';
  F := RenderToolBlock(B);
  CheckTrue(F[0].Hint = blhDim, 'typed summary still dim');
  CheckEqual('red', F[1].Text, 'vte visible wired on body');
end;

begin
  T := TTestSuite.Create('tui block render (M13 S14a + t05 enum registry)');
  T.Test('subkind detect', @TestSubKind);
  T.Test('registry dispatch isolated', @TestDispatchIsolated);
  T.Test('registry global delegate', @TestGlobalRegistry);
  T.Test('registry compat string', @TestCompatString);
  T.Test('registry nil + lifecycle', @TestNilAndLifecycle);
  T.Test('builtin renderers', @TestRenderers);
  T.Test('diff + file heads', @TestDiffAndFile);
  T.Test('toolname summary dim (D5)', @TestToolNameSummaryDim);
  T.Test('empty block', @TestEmpty);
  T.Test('mermaid subkind + renderer (K24)', @TestMermaid);
  T.Test('fallback unknown tool (U7)', @TestBlockFallbackUnknown);
  T.Test('vte subset (U7)', @TestBlockVteSubset);
  T.Test('toolblock fallback+vte wiring (B-wire)', @TestRenderToolBlockWiring);

  if not T.Run then
    Halt(1);
end.
