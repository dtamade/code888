program test_blockrender;

{ M13 S14a — 块渲染器体系门测：SubKind 判定、注册表分发、内置渲染器行流。}

{$I nextpas.core.settings.inc}

uses
  nextpas.core.test,
  nextpas.core.tui.style,
  code888.protocol,
  code888.tui.theme,
  code888.tui.scrollback,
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

{ SubKind 判定：工具名 → file_* / tool；diff 内容特征；thinking }
procedure TestSubKind;
begin
  CheckEqual('file_write',
    SubKindOf(MakeBlock(sbToolCall, 'write', ['▶ write'])), 'write → file_write');
  CheckEqual('file_edit',
    SubKindOf(MakeBlock(sbToolCall, 'edit', ['▶ edit'])), 'edit → file_edit');
  CheckEqual('file_read',
    SubKindOf(MakeBlock(sbToolCall, 'read', ['▶ read'])), 'read → file_read');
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
function CustomRender(const AB: TScrollbackBlock;
  const ATheme: TTuiTheme): TBlockRenderLineArray;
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
  CheckEqual('▶ bash', D.Renderer(MakeBlock(sbToolCall, 'bash', ['▶ bash']),
    TuiThemeBuild(ttGrokNight))[0].Text, 'default dispatch renderer');
  D := DispatchBlock(MakeBlock(sbAgent, '', ['hi']));
  CheckEqual('hi', D.Renderer(MakeBlock(sbAgent, '', ['hi']),
    TuiThemeBuild(ttGrokNight))[0].Text, 'text default');
  { 自定义注册：精确 (Kind, SubKind) }
  RegisterBlockRenderer(sbToolCall, 'tool', @CustomRender);
  D := DispatchBlock(MakeBlock(sbToolCall, 'bash', ['▶ bash']));
  CheckEqual('custom:bash', D.Renderer(MakeBlock(sbToolCall, 'bash', ['▶ bash']),
    TuiThemeBuild(ttGrokNight))[0].Text, 'registered exact subkind');
  { 通配注册匹配 (Kind, '') }
  RegisterBlockRenderer(sbAgent, '', @CustomRender);
  D := DispatchBlock(MakeBlock(sbAgent, '', ['hi']));
  CheckEqual('custom:', D.Renderer(MakeBlock(sbAgent, '', ['hi']),
    TuiThemeBuild(ttGrokNight))[0].Text, 'registered wildcard');
  { 其他 Kind 不受影响 }
  D := DispatchBlock(MakeBlock(sbUser, '', ['q']));
  CheckEqual('q', D.Renderer(MakeBlock(sbUser, '', ['q']),
    TuiThemeBuild(ttGrokNight))[0].Text, 'unregistered kind default');
end;

{ 内置渲染器行流：text / tool 头弱化 / thinking 标记+弱化 }
procedure TestRenderers;
var
  F: TBlockRenderLineArray;
  B: TScrollbackBlock;
begin
  B := MakeBlock(sbAgent, '', ['hello', 'world']);
  F := RenderTextBlock(B, TuiThemeBuild(ttGrokNight));
  CheckEqual(2, System.Length(F), 'text two lines');
  CheckTrue(F[1].Hint = blhNormal, 'text hint normal');
  B := MakeBlock(sbToolCall, 'bash', ['▶ bash', 'out']);
  F := RenderToolBlock(B, TuiThemeBuild(ttGrokNight));
  CheckTrue(F[0].Hint = blhDim, 'tool head dim');
  CheckTrue(F[1].Hint = blhNormal, 'tool body normal');
  B := MakeBlock(sbAgent, 'thinking', ['first']);
  F := RenderThinkingBlock(B, TuiThemeBuild(ttGrokNight));
  CheckTrue(Pos('··· first', F[0].Text) > 0, 'thinking marker prefixed');
  CheckTrue(F[0].Hint = blhNote, 'thinking head note');
  B := MakeBlock(sbAgent, 'thinking', ['···', 'deep', 'deep2']);
  F := RenderThinkingBlock(B, TuiThemeBuild(ttGrokNight));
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
  F := RenderDiffBlock(B, TuiThemeBuild(ttGrokNight));
  CheckEqual(7, System.Length(F), 'diff head + 6 lines');
  CheckEqual('▶ diff', F[0].Text, 'diff head');
  CheckTrue(F[4].Hint = blhDiffDel, 'minus line');
  CheckTrue(F[5].Hint = blhDiffAdd, 'plus line');
  CheckTrue(F[3].Hint = blhDiffInfo, 'hunk info');
  CheckTrue(F[6].Hint = blhNormal, 'context line');
  B := MakeBlock(sbToolCall, 'write', ['▶ write']);
  F := RenderFileWriteBlock(B, TuiThemeBuild(ttGrokNight));
  CheckTrue(Pos('✎ write', F[0].Text) > 0, 'file_write head');
  CheckTrue(F[0].Hint = blhHeader, 'file_write head header hint');
  B := MakeBlock(sbToolCall, 'read', ['▶ read']);
  F := RenderFileReadBlock(B, TuiThemeBuild(ttGrokNight));
  CheckTrue(Pos('▸ read', F[0].Text) > 0, 'file_read head');
end;

{ 空块：空行流（text） }
procedure TestEmpty;
begin
  CheckEqual(0, System.Length(
    RenderTextBlock(MakeBlock(sbAgent, '', []), TuiThemeBuild(ttGrokNight))),
    'empty block no lines');
end;

begin
  T := TTestSuite.Create('tui block render (M13 S14a)');
  T.Test('subkind detect', @TestSubKind);
  T.Test('registry dispatch', @TestDispatch);
  T.Test('builtin renderers', @TestRenderers);
  T.Test('diff + file heads', @TestDiffAndFile);
  T.Test('empty block', @TestEmpty);

  if not T.Run then
    Halt(1);
end.
